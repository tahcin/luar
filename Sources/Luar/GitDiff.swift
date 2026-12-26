import AppKit

// R4 + G6: the Diff page of the side panel. Built from the shared components (DESIGN §7.9): MPaneHeader with an
// MDiffStat total and a branch MChip, an MSegmented mode row, 32 pt MRow file rows (MGitBadge, name, folder,
// Claude's dot, an MDiffStat with its proportional bar) under section headers, the diff in an MCard with a
// file bar above it, MEmptyState for every empty and error state with one fix button.
//
// Two modes (spec 9c G6):
// - Changes: the work tree in sections. Conflicts (unmerged paths during a merge, rebase, cherry-pick or
//   revert), Staged (`git diff --cached`) and Changes (`git diff`, plus untracked files). Each hunk header has
//   Stage and Discard (unstaged) or Unstage (staged) buttons; the file bar above the diff does the same for the
//   whole file, section headers have Stage all / Unstage all. Discarding always asks first in a PageDialog that
//   says exactly what goes (the lines, or the whole file to the Trash when git has no copy). A conflicted file
//   shows its ours / theirs (and common ancestor) sections; "Ask Claude to resolve" pastes a prompt into the
//   session's Claude input without pressing Return. Nothing is resolved, staged or committed for the user.
// - This turn (spec 9c G5, QA R-1): every file in the session's folder that changed during Claude's last turn,
//   its contents then against the file now, git or not (non-git folders get this mode only). Two sections: what
//   Claude and its subagents changed for certain (their edit tools), and "Also changed during this turn" for the
//   rest, which may be a shell command of Claude's or anybody else's (TurnChanges.swift has where each comes from).
//   Muted lines under them say what isn't covered. The first section's "Undo turn…" asks first in TurnUndoDialog,
//   which lists every file; it's off, with the reason in the subtitle, while Claude is mid-turn. After an undo a
//   third section offers "Put back". Reloads on show, when a turn ends (the
//   session's status, via setContext) and on file events, never while Claude is working.
// - Pull request: read-only, what a pull request from HEAD contains: the merge base with origin's default
//   branch against HEAD (GitHunks.swift).
// The git plumbing (patches per hunk, the base ref, conflict markers) lives in GitHunks.swift.
//
// The selected file's diff is drawn line by line in SF Mono (only the rows in the dirty rect), with old/new line
// numbers; clicking a line number opens the file at that line in Preview. Diffs over 3,000 lines render the
// first 3,000 with a "Show more" button. Binary files say so. Right-click a file for its git actions, Open in
// Preview / VS Code / default app, Reveal in Files and Copy Path.
//
// No flash (spec 9b.7): the last status of each repo and mode (files, branch, the selected file's diff) is kept
// in memory, so reopening the page, switching modes or coming back to a repo shows it at once and updates it in
// place. Moving to a repo or mode not seen before keeps the previous one on screen until its first status
// lands. With nothing to show, a list skeleton appears after 150 ms. The split is placed up front (from the
// last list size), and the header's open button is always there.
//
// Cost (spec 6a): runs git only while shown: on show, and on FSEvents in the work tree or git's index/HEAD/refs,
// at most once a second, always off the main thread (git actions too). Hidden: no watching, no git.
//
// "Show diff for this file" from elsewhere (the Files page's context menu):
//
//     DiffPage.show(file: "Sources/App.swift", from: someViewInThePanel)
//
// which sets `DiffPage.requestFile` (a path relative to the project root, or a folder to pick its first
// changed file) and switches the side panel to this page. The page consumes the request on its next
// refresh, which showing it triggers. Setting `requestFile` and showing the page by any other route
// works the same way.

@MainActor
final class DiffPage: NSObject, SidePanelPage {
    let pageId = "diff"
    let title = "Diff"
    let symbolName = "plus.forwardslash.minus"
    let view: NSView

    /// A file (relative to the project root) to select the next time the page refreshes. See the header.
    static var requestFile: String?

    /// Sets `requestFile` and switches the side panel that hosts `view` to the Diff page.
    static func show(file: String, from view: NSView) {
        requestFile = file
        if let panel = PanelUI.sidePanel(for: view) {
            if panel.currentId == "diff", let page = panel.page("diff") as? DiffPage {
                page.consumeRequest()
            } else {
                panel.show("diff")
                (panel.page("diff") as? ChangesPage)?.takeRequest()     // the new look's page, when it is there already
            }
        }
    }

    enum Mode: Int {
        case work, base, turn

        /// The segments read Changes, This turn, Pull request.
        static let segments: [Mode] = [.work, .turn, .base]
        var segment: Int { Self.segments.firstIndex(of: self) ?? 0 }
    }

    enum Section: Int {
        case conflicts, staged, unstaged, base, turn, turnAlso, undone

        var title: String {
            switch self {
            case .conflicts: return "Conflicts"
            case .staged: return "Staged"
            case .unstaged: return "Changes"
            case .base: return "In this branch"
            case .turn: return "Claude's last turn"
            case .turnAlso: return "Also changed during this turn"
            case .undone: return "Undone"
            }
        }
    }

    struct FileItem: Equatable {
        var path: String
        var origPath: String?
        var kind: Git.Kind
        var added: Int?
        var removed: Int?
        var binary: Bool
        var section: Section = .unstaged
        /// Porcelain XY (conflicts: what each side did).
        var xy: String = ""
        /// This turn: the file's absolute path (it can sit outside the project).
        var absPath: String? = nil
        /// This turn: shown in place of the counts (no earlier contents to count against).
        var stat: String? = nil
        var untracked: Bool { kind == .untracked }
        var size: Int { (added ?? 0) + (removed ?? 0) }
        /// The same path can be both staged and unstaged: the section is part of a row's identity.
        var key: String { "\(section.rawValue):\(path)" }
    }

    enum ListRow: Equatable {
        case header(Section, Int)
        case file(FileItem)
        /// This turn: what the list doesn't cover.
        case note(String)

        var key: String {
            switch self {
            case .header(let s, _): return "h\(s.rawValue)"
            case .file(let f): return f.key
            case .note(let t): return "n" + t
            }
        }
        var file: FileItem? { if case .file(let f) = self { return f } else { return nil } }
    }

    // Views
    private let header = MPaneHeader("Diff")
    private let totalStat = MDiffStat()
    private lazy var openButton = MIconButton("arrow.up.forward.app", label: "Open in editor", size: .row) { [weak self] in
        self?.openSelectedInEditor()
    }
    private let toolbar = NSView()
    private lazy var modeControl = MSegmented(["Changes", "This turn", "Pull request"], selected: 0) { [weak self] i in
        self?.setMode(Mode.segments[max(0, min(i, Mode.segments.count - 1))])
    }
    /// G2's Ship flow (commit, push, pull request), in git modes only: This turn is about Claude's last turn, not
    /// the branch, and works outside git.
    private lazy var shipButton = GitShip.diffHeaderButton(from: view)
    private var lastBranch: String?
    private let split = DiffSplitView()
    private let listScroll = NSScrollView()
    /// The list and, over it, the skeleton shown when nothing is known yet (after a short delay).
    private let listHost = NSView()
    private let listSkeleton = MListSkeleton()
    private var skeletonWork: DispatchWorkItem?
    private let list = DiffList()
    private let diffScroll = NSScrollView()
    private let canvas = DiffCanvas()
    private let diffBox = MCard(fill: DT.panel, border: DT.line)
    private let fileBar = DiffFileBar()
    /// Holds the diff card at the height of its hunks, top-aligned; the rest of the pane stays empty (review r3 P3-19).
    private let diffHost = DiffHostView()
    private let emptyHost = NSView()
    private var emptyKey: String?

    // State
    private var context = SidePanelContext(isClaude: false)
    private var visible = false
    private var cwd: String?
    private var repo: Git.Repo?
    private var gitMissing = false
    private var statusFailed = false
    /// A refresh has answered (so "No changes" never flashes before the first status run).
    private var refreshedOnce = false
    private var resolved = false
    private var waits: GitTrust.Wait?, asksTrust = false
    private var resolveToken = 0
    private(set) var mode = Mode.work
    private var files: [FileItem] = []
    private var rows: [ListRow] = []
    private var scaleMax = 0
    private var ignoredDirs = Set<String>()
    private var base = "HEAD"
    private var hasHead = true
    private var baseRef: Git.BaseRef?
    /// "merge", "rebase"… while unmerged paths exist.
    private var operation: String?
    private var selectedKey: String?
    /// The selected file per repo and mode, so switching sessions and back keeps it (review r5 finding 16).
    private var selectedByRepo: [String: String] = [:]
    private var diffToken = 0
    private var lastDiffData: Data?
    /// The selected file's hunks as git printed them (what the hunk buttons apply), and whose they are.
    private var patch: Git.FilePatch?
    private var patchKey: String?
    /// A git action is running: further clicks wait for it (and its refresh).
    private var busy = false
    private var watcher: RepoWatcher?
    private var splitPlaced = false
    /// The user dragged the divider: the list stops following its row count until the repo or mode changes.
    private var dividerByUser = false
    /// placeSplit is moving the divider (so the resize isn't taken for a drag).
    private var placingSplit = false
    /// The list width the notes were last wrapped to.
    private var noteWidth: CGFloat = 0
    /// The rows placeSplit last sized the list for.
    private var placedRows = -1
    /// A hairline under the file list while more rows continue below it (DESIGN §3b.2, QA A-3).
    private let listEdge = MScrollEdge(edge: .bottom)
    /// The divider was placed before any file was known (from the last list size): place it again, once,
    /// when the first status lands.
    private var estimatedPlacement = false
    /// Showing the previous repo's (or mode's) files until the new one's first status arrives.
    private var stale = false
    /// The diff rows seeded from memory, so the first refresh doesn't redraw an unchanged diff.
    private var seededRows: [DiffRow]?
    private static var lastListRows = 4

    /// What a repo looked like at its last status in a mode, shown again at once (a Diff page is rebuilt
    /// whenever the side panel closes and reopens).
    private struct Memory {
        var files: [FileItem]
        var branch: String?
        var base: String
        var hasHead: Bool
        var baseRef: Git.BaseRef?
        var operation: String?
        var selected: String?
        var rows: [DiffRow]?
    }
    private static var memory: [String: Memory] = [:]
    private static var memoryOrder: [String] = []
    private static let memoryLimit = 6
    /// The mode the page was last in, so a rebuilt page opens where the user left it.
    private static var lastMode = Mode.work
    /// The mode each tab last showed (QA A-10): a plain shell doesn't inherit another tab's This turn.
    private static var modeByTab: [UUID: Mode] = [:]
    private var modeTab: UUID?

    private static func memoryKey(_ root: String, _ mode: Mode) -> String { "\(mode.rawValue)|\(root)" }

    private static func remember(_ root: String, _ mode: Mode, _ update: (inout Memory) -> Void) {
        let key = memoryKey(root, mode)
        var m = memory[key] ?? Memory(files: [], branch: nil, base: "HEAD", hasHead: true, baseRef: nil, operation: nil, selected: nil, rows: nil)
        update(&m)
        memory[key] = m
        memoryOrder.removeAll { $0 == key }
        memoryOrder.append(key)
        while memoryOrder.count > memoryLimit { memory[memoryOrder.removeFirst()] = nil }
    }
    private lazy var refreshRun = Coalescer(interval: 1) { [weak self] done in self?.runRefresh(done) ?? done() }
    private let touchedFeed = ClaudeTouchedFeed()
    private var touched = Set<String>()

    // This turn (G5)
    /// The session's transcript the turn comes from (nil: not a Claude session).
    private var turnTranscript: String?
    private var turn: TurnChanges.Turn?
    /// The turn's files as the disk had them at the last refresh (unchanged ones included), by absolute path.
    private var turnStates: [String: TurnChanges.FileState] = [:]
    /// The last undo of this turn, while it can be put back.
    private var undone: UndoLog?
    /// The transcript has been read since it was set (so "No changes" never flashes before).
    private var turnRead = false
    /// Folder watch for the turn's files outside a git repository (a repo has its RepoWatcher).
    private var folderWatch: FSWatch?
    /// The transcript, while its last turn hasn't finished and Claude isn't working (its turn_duration can land
    /// just after the status changes, or Claude is waiting on a question mid-turn).
    private var transcriptWatch: FSWatch?
    private var transcriptWatchPath: String?
    private struct TurnMemory { var turn: TurnChanges.Turn?; var states: [String: TurnChanges.FileState]; var undone: UndoLog? = nil }
    private static var turnMemory: [String: TurnMemory] = [:]

    override init() {
        view = NSView()
        super.init()
        mode = Self.lastMode
        build()
        touchedFeed.onChange = { [weak self] in self?.touchedChanged() }
        if Self.requestFile == nil, let f = FilesDebug.diffFile { Self.requestFile = f }
        DiffDebug.attach(self)
    }

    // MARK: SidePanelPage

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        if v {
            applyContext()
            startWatching()
        } else {
            stopWatching()
        }
    }

    func setContext(_ c: SidePanelContext) {
        let wasMidTurn = claudeMidTurn, wasWorking = claudeWorking
        context = c
        guard visible else { return }
        applyContext()
        guard mode == .turn else { return }
        // Claude stopping (working → idle or waiting) is when this turn's changes are final.
        if claudeWorking != wasWorking {
            syncTranscriptWatch()
            if !claudeWorking { refreshRun.now() }
        }
        guard claudeMidTurn != wasMidTurn || claudeWorking != wasWorking else { return }
        updateHeader(branch: lastBranch)
        updateEmpty()
        reloadSectionHeaders()
    }

    private var claudeWorking: Bool { context.session.map { $0.isClaude && $0.status == .working } ?? false }

    /// Nothing of a turn is running: its end can be noted if Mochi missed it.
    private var claudeIdle: Bool {
        guard let s = context.session, s.isClaude else { return true }
        return s.status == .idle || s.status == .exited || (s.status == .waiting && !s.blockedMidTurn)
    }

    /// Claude is in the middle of a turn: working, or waiting on a question before the turn has finished.
    private var claudeMidTurn: Bool {
        guard let s = context.session, s.isClaude else { return false }
        switch s.status {
        case .working: return true
        case .waiting: return turn.map { !$0.finished } ?? false
        case .idle, .exited: return false
        }
    }

    /// Selects `requestFile` if it's in the list (its unstaged entry first). True when it did.
    @discardableResult
    fileprivate func consumeRequest() -> Bool {
        guard let req = Self.requestFile else { return false }
        let dir = req.hasSuffix("/") ? req : req + "/"
        let match = files.first { $0.path == req && $0.section == .unstaged }
            ?? files.first { $0.path == req }
            ?? files.first { $0.origPath == req }
            ?? files.first { $0.path.hasPrefix(dir) }
        guard let match else { return false }
        Self.requestFile = nil
        select(key: match.key)
        return true
    }

    // MARK: Layout

    private func build() {
        let v = view
        let column = NSTableColumn(identifier: .init("file"))
        column.resizingMask = .autoresizingMask
        list.addTableColumn(column)
        list.headerView = nil
        list.backgroundColor = .clear
        list.rowHeight = DT.Size.row
        list.intercellSpacing = .zero
        list.style = .plain
        list.focusRingType = .none
        list.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        list.dataSource = self
        list.delegate = self
        list.target = self
        list.action = #selector(listClicked)
        list.doubleAction = #selector(listDoubleClicked)
        list.onContextMenu = { [weak self] row in self?.showMenu(row: row) }
        list.onKey = { [weak self] e in self?.handleKey(e) ?? false }

        listScroll.documentView = list
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        MScroll.install(listScroll)
        listScroll.automaticallyAdjustsContentInsets = false

        canvas.onOpenLine = { [weak self] line in self?.openSelected(line: line) }
        canvas.onHunkAction = { [weak self] action, hunk in self?.hunkAction(action, hunk: hunk) }
        diffScroll.documentView = canvas
        diffScroll.drawsBackground = false
        diffScroll.hasVerticalScroller = true
        diffScroll.hasHorizontalScroller = true
        diffScroll.autohidesScrollers = true
        // No band: line washes and hunk headers run to the card's edges. DiffCanvas keeps its own text and buttons
        // clear of the knobs instead (hunk bars MScroll.reserve in, a 24 pt text end margin, a bottom pad while
        // lines scroll sideways).
        MScroll.install(diffScroll, reserve: false)
        diffScroll.automaticallyAdjustsContentInsets = false
        // Scrolling moves the hunk buttons with the visible area (a few frame changes, no redraw).
        diffScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: diffScroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.canvas.placeHunkBars() }
        }

        // The scroll view fills the card inside its 1 pt border; DiffCanvas clips its line washes to the card's
        // rounded interior when it draws, so the first band starts at the card's top edge.
        diffScroll.translatesAutoresizingMaskIntoConstraints = false
        diffBox.addSubview(diffScroll)
        NSLayoutConstraint.activate([
            diffScroll.topAnchor.constraint(equalTo: diffBox.topAnchor, constant: DT.Space.hairline),
            diffScroll.bottomAnchor.constraint(equalTo: diffBox.bottomAnchor, constant: -DT.Space.hairline),
            diffScroll.leadingAnchor.constraint(equalTo: diffBox.leadingAnchor, constant: DT.Space.hairline),
            diffScroll.trailingAnchor.constraint(equalTo: diffBox.trailingAnchor, constant: -DT.Space.hairline),
        ])

        split.isVertical = false
        split.dividerStyle = .thin
        split.delegate = self
        pin(listScroll, in: listHost)
        pin(listSkeleton, in: listHost)
        listSkeleton.isHidden = true
        listEdge.translatesAutoresizingMaskIntoConstraints = false
        listHost.addSubview(listEdge)
        NSLayoutConstraint.activate([
            listEdge.leadingAnchor.constraint(equalTo: listHost.leadingAnchor),
            listEdge.trailingAnchor.constraint(equalTo: listHost.trailingAnchor),
            listEdge.bottomAnchor.constraint(equalTo: listHost.bottomAnchor),
        ])
        listEdge.track(listScroll)
        split.addArrangedSubview(listHost)
        diffHost.card = diffBox
        diffHost.canvas = canvas
        diffHost.bar = fileBar
        diffHost.addSubview(fileBar)
        diffHost.addSubview(diffBox)
        canvas.onContentHeightChange = { [weak self] in self?.diffHost.needsLayout = true }
        split.addArrangedSubview(diffHost)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)

        modeControl.selectedIndex = mode.segment
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        toolbar.addSubview(modeControl)
        NSLayoutConstraint.activate([
            modeControl.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            modeControl.topAnchor.constraint(equalTo: toolbar.topAnchor),
            modeControl.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor),
        ])

        header.accessories = []
        emptyHost.isHidden = true
        toolbar.isHidden = true
        // Layers, so the split and the empty states fade in and the list and the diff crossfade (MMotion).
        emptyHost.wantsLayer = true
        split.wantsLayer = true
        listSkeleton.wantsLayer = true
        diffHost.wantsLayer = true

        for sub in [header, toolbar, split, emptyHost] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        let inset = SidePanel.contentInset
        header.contentInset = inset
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: v.topAnchor),
            header.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            toolbar.topAnchor.constraint(equalTo: header.bottomAnchor, constant: inset),
            toolbar.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: inset),
            toolbar.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -SidePanel.trailingInset),
            split.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: inset),
            split.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: inset),
            // To the panel edge: the file list's clip stops the knob's band short (rows end 12 from the edge) and the
            // diff host leaves the same band at its right, so card, bar and rows share one edge (SW-3).
            split.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -SidePanel.cardInset),
            emptyHost.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            emptyHost.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            emptyHost.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            emptyHost.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
    }

    // MARK: Context

    private func applyContext() {
        if let t = context.tabId, t != modeTab {
            modeTab = t
            if let live = MainWindowController.existing.map({ Set($0.tabs.tabs.map(\.id)) }) {
                Self.modeByTab = Self.modeByTab.filter { live.contains($0.key) || $0.key == t }   // closed tabs
            }
            let want = Self.modeByTab[t] ?? .work
            if want != mode { setMode(want) }
        }
        let transcript = context.session?.transcriptPath ?? FilesDebug.transcript
        touchedFeed.setTranscript(transcript)
        if visible { touchedFeed.start() }
        if transcript != turnTranscript {
            if mode == .turn { rememberSelection() }
            turnTranscript = transcript
            setTurn(from: transcript.flatMap { Self.turnMemory[$0] })
            if mode == .turn {
                showRemembered()
                updateEmpty()
                if visible, resolved { refreshRun.now() }
            }
        }
        let newCwd = context.cwd
        guard newCwd != cwd else { return }
        cwd = newCwd
        if !asksTrust {
            asksTrust = true
            GitTrust.observe(self) { [weak self] free in if let self, let c = self.cwd, free.contains(c), self.waits != nil { self.retryResolve() } }
        }
        resolveToken += 1
        let token = resolveToken
        resolved = false
        guard let newCwd else { setRepo(nil); return }
        Git.background({ (Git.repo(containing: newCwd), Git.isInstalled, GitTrust.wait(newCwd)) }) { [weak self] result in
            guard let self, self.resolveToken == token else { return }
            self.waits = result.2
            self.gitMissing = !result.1
            self.setRepo(result.0)
        }
    }

    /// Re-resolves the folder (after installing git, or `git init` there).
    private func retryResolve() {
        if let cwd { Git.forgetRepo(cwd) }
        cwd = nil
        applyContext()
    }

    private func setRepo(_ r: Git.Repo?) {
        resolved = true
        if r == repo, watcher != nil || folderWatch != nil || !visible { if visible { refreshRun.now() }; updateEmpty(); return }
        stopWatching()
        rememberSelection()
        repo = r
        if mode != .turn { showRemembered() }
        if r == nil, mode != .turn { splitPlaced = false; dividerByUser = false }
        updateEmpty()
        placeSplit()
        if visible { startWatching() }
    }

    /// What the files and selection are remembered under: the repo, or for This turn the session's transcript.
    private var memoryRoot: String? { mode == .turn ? turnTranscript : repo?.root }

    /// The folder file paths are shown relative to: the repo, else the session's folder.
    private var displayRoot: String? { repo?.root ?? cwd }

    private func rememberSelection() {
        if let old = memoryRoot { selectedByRepo[Self.memoryKey(old, mode)] = selectedKey }
    }

    /// Shows the current repo and mode as last seen, or keeps what's on screen until the first status, or
    /// starts empty.
    private func showRemembered() {
        let hadContent = !files.isEmpty || refreshedOnce
        statusFailed = false
        ignoredDirs = []
        // Picked again once the status run lists the files (refresh keeps a selection that still exists).
        selectedKey = memoryRoot.flatMap { selectedByRepo[Self.memoryKey($0, mode)] }
        seededRows = nil
        patch = nil
        patchKey = nil
        if let r = memoryRoot, let mem = Self.memory[Self.memoryKey(r, mode)] {
            // Seen before: show how it was, then update in place.
            if !files.isEmpty { MMotion.crossfade(listHost); MMotion.crossfade(diffHost) }
            stale = false
            files = mem.files
            rows = buildRows()
            scaleMax = files.reduce(0) { max($0, $1.size) }
            base = mem.base
            hasHead = mem.hasHead
            baseRef = mem.baseRef
            operation = mem.operation
            refreshedOnce = true
            if let sel = mem.selected, files.contains(where: { $0.key == sel }) { selectedKey = sel }
            lastDiffData = nil
            seededRows = mem.rows
            configureCanvas()
            canvas.setRows(mem.rows ?? [], total: mem.rows?.count ?? 0)
            list.reloadData()
            if let sel = selectedKey, let i = rowIndex(key: sel) { list.selectRowIndexes([i], byExtendingSelection: false) }
            touchedChanged()
            updateHeader(branch: mem.branch)
            updateFileBar()
            updateOpenButton()
        } else if memoryRoot != nil, hadContent {
            // Not seen yet: the previous content stays on screen (list, diff, header, divider) until the first
            // status arrives, rather than an empty page.
            stale = true
            lastDiffData = nil
            touchedChanged()
        } else {
            stale = false
            files = []
            rows = []
            scaleMax = 0
            refreshedOnce = false
            lastDiffData = nil
            splitPlaced = false
            dividerByUser = false
            baseRef = nil
            operation = nil
            canvas.setRows([], total: 0)
            list.reloadData()
            touchedChanged()
            updateHeader(branch: nil)
            updateFileBar()
        }
    }

    private func setMode(_ m: Mode) {
        guard m != mode else { return }
        rememberSelection()
        mode = m
        Self.lastMode = m
        if let t = context.tabId { Self.modeByTab[t] = m }
        if modeControl.selectedIndex != m.segment { modeControl.selectedIndex = m.segment }
        diffToken += 1
        showRemembered()
        updateEmpty()
        syncFolderWatch()
        if visible, repo != nil || m == .turn { refreshRun.now() }
    }

    // MARK: Watching

    private func startWatching() {
        guard visible, let repo else {
            syncFolderWatch()
            if visible, mode == .turn, resolved { touchedFeed.start(); refreshRun.now() }
            updateEmpty()
            return
        }
        guard watcher == nil else { return }
        let w = RepoWatcher(root: repo.root, gitDir: repo.gitDir)
        w.isIgnored = { [weak self] rel in
            guard let self else { return true }
            return self.ignoredDirs.contains(rel) || RepoPath.ancestors(rel).contains { self.ignoredDirs.contains($0) }
        }
        w.onChange = { [weak self] _, _ in self?.refreshRun.poke() }
        watcher = w
        w.start()
        touchedFeed.start()
        refreshRun.now()
    }

    private func stopWatching() {
        watcher?.stop()
        watcher = nil
        folderWatch?.stop()
        folderWatch = nil
        transcriptWatch?.stop()
        transcriptWatch = nil
        transcriptWatchPath = nil
        refreshRun.cancel()
        touchedFeed.stop()
    }

    /// This turn outside a git repository: FSEvents on the session's folder (the RepoWatcher's job in a repo),
    /// so edits after the turn show up. Only while the page shows that mode.
    private func syncFolderWatch() {
        let want = visible && mode == .turn && repo == nil && resolved ? cwd : nil
        guard want != nil || folderWatch != nil else { return }
        if let want, folderWatch == nil {
            folderWatch = FSWatch(directory: URL(fileURLWithPath: want)) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshRun.poke() }
            }
        } else if want == nil {
            folderWatch?.stop()
            folderWatch = nil
        }
        syncTranscriptWatch()
    }

    private func syncTranscriptWatch() {
        let open = turn.map { !$0.finished } ?? true
        let want = visible && mode == .turn && open && !claudeWorking ? turnTranscript : nil
        guard want != transcriptWatchPath else { return }
        transcriptWatch?.stop()
        transcriptWatch = nil
        transcriptWatchPath = want
        guard let want else { return }
        let resolved = (want as NSString).resolvingSymlinksInPath
        transcriptWatch = FSWatch(directory: URL(fileURLWithPath: want).deletingLastPathComponent()) { [weak self] changed in
            MainActor.assumeIsolated {
                if let changed, !changed.contains(resolved), !changed.contains(want) { return }
                self?.refreshRun.poke()
            }
        }
    }

    // MARK: Refresh

    private struct Snapshot {
        var mode: Mode
        var status: Git.Status
        var base: String
        var staged: [Git.NumStat]?
        var unstaged: [Git.NumStat]?
        var baseRef: Git.BaseRef?
        var commits: [Git.NumStat]?
        var commitKinds: [String: Git.Kind] = [:]
        var operation: String?
        var ok: Bool { status.ok && (mode == .base ? baseRef == nil || commits != nil : staged != nil && unstaged != nil) }
    }

    private func runRefresh(_ done: @escaping @MainActor () -> Void) {
        if mode == .turn { runTurnRefresh(done); return }
        guard visible, let repo else { done(); return }
        let root = repo.root, gitDir = repo.gitDir, mode = self.mode
        Git.background({ () -> Snapshot in
            let st = Git.status(root: root, ignored: true, untrackedAll: mode == .work)
            let base = Git.base(root: root, hasHead: st.hasHead)
            var snap = Snapshot(mode: mode, status: st, base: base)
            guard st.ok else { return snap }
            switch mode {
            case .work:
                snap.staged = Git.numstat(root: root, scope: .staged(base: base))
                snap.unstaged = Git.numstat(root: root, scope: .unstaged)
                if st.entries.contains(where: { $0.kind == .conflicted }) { snap.operation = Git.operation(gitDir: gitDir) ?? "merge" }
            case .base:
                if st.hasHead, let ref = Git.baseRef(root: root) {
                    snap.baseRef = ref
                    let scope = Git.DiffScope.commits(from: ref.mergeBase, to: "HEAD")
                    snap.commits = Git.numstat(root: root, scope: scope)
                    snap.commitKinds = Git.nameStatus(root: root, scope: scope) ?? [:]
                }
            case .turn:
                break
            }
            return snap
        }) { [weak self] snap in
            defer { done() }
            guard let self, self.visible, self.repo?.root == root, self.mode == snap.mode else { return }
            self.apply(snap)
        }
    }

    /// The kind a status letter (porcelain X or Y) stands for.
    private static func kind(_ c: Character?) -> Git.Kind {
        switch c {
        case "A": return .added
        case "D": return .deleted
        case "R", "C": return .renamed
        default: return .modified
        }
    }

    private static func sorted(_ items: [FileItem]) -> [FileItem] {
        items.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func items(from snap: Snapshot) -> [FileItem] {
        var xy: [String: String] = [:]
        var conflicts: [FileItem] = []
        var ignored = Set<String>()
        var untracked: [FileItem] = []
        for e in snap.status.entries {
            switch e.kind {
            case .ignored:
                if e.isDirectory { ignored.insert(String(e.path.dropLast())) }
            case .untracked:
                if !e.isDirectory { untracked.append(FileItem(path: e.path, kind: .untracked, binary: false)) }
            case .conflicted:
                conflicts.append(FileItem(path: e.path, kind: .conflicted, binary: false, section: .conflicts, xy: e.xy))
            default:
                xy[e.path] = e.xy
            }
        }
        ignoredDirs = ignored
        if snap.mode == .base {
            var out: [FileItem] = []
            for n in snap.commits ?? [] {
                var kind = snap.commitKinds[n.path] ?? .modified
                if n.origPath != nil { kind = .renamed }
                out.append(FileItem(path: n.path, origPath: n.origPath, kind: kind, added: n.added, removed: n.removed, binary: n.binary, section: .base))
            }
            return Self.sorted(out)
        }
        let conflicted = Set(conflicts.map(\.path))
        func list(_ stats: [Git.NumStat]?, _ section: Section) -> [FileItem] {
            var out: [FileItem] = []
            for n in stats ?? [] where !conflicted.contains(n.path) {
                let code = xy[n.path].map(Array.init) ?? []
                if section == .unstaged, let x = code.dropFirst().first, "ARC".contains(x) {
                    // New, and git has only its name: a file like the untracked ones. What it was renamed from is gone by itself.
                    out.append(FileItem(path: n.path, kind: .untracked, added: n.added, removed: nil, binary: n.binary, section: section, xy: xy[n.path] ?? ""))
                    if x == "R", let o = n.origPath { out.append(FileItem(path: o, kind: .deleted, binary: false, section: section, xy: ".D")) }
                    continue
                }
                var kind = Self.kind(section == .staged ? code.first : code.dropFirst().first)
                if n.origPath != nil { kind = .renamed }
                out.append(FileItem(path: n.path, origPath: n.origPath, kind: kind, added: n.added, removed: n.removed, binary: n.binary,
                                    section: section, xy: xy[n.path] ?? ""))
            }
            return Self.sorted(out)
        }
        let unstaged = list(snap.unstaged, .unstaged) + Self.sorted(untracked).prefix(1000)
        return Self.sorted(conflicts) + list(snap.staged, .staged) + unstaged
    }

    private func buildRows() -> [ListRow] {
        if mode == .base { return files.map { .file($0) } }
        if mode == .turn {
            guard !files.isEmpty else { return [] }
            var out: [ListRow] = []
            for s in [Section.turn, .turnAlso] {
                let fs = files.filter { $0.section == s }
                if !fs.isEmpty { out.append(.header(s, fs.count)); out += fs.map { .file($0) } }
            }
            if let n = undone?.count { out.append(.header(.undone, n)) }
            return out + (turn?.said ?? []).map { .note($0) }
        }
        var out: [ListRow] = []
        for s in [Section.conflicts, .staged, .unstaged] {
            let fs = files.filter { $0.section == s }
            guard !fs.isEmpty else { continue }
            out.append(.header(s, fs.count))
            out += fs.map { .file($0) }
        }
        return out
    }

    private func rowIndex(key: String) -> Int? { rows.firstIndex { $0.key == key } }

    private func apply(_ snap: Snapshot) {
        statusFailed = !snap.ok
        refreshedOnce = true
        let wasStale = stale
        stale = false
        base = snap.base
        hasHead = snap.status.hasHead
        baseRef = snap.baseRef
        operation = snap.operation
        let items = items(from: snap)
        showItems(items, branch: snap.status.branch, wasStale: wasStale)
        if snap.ok, let root = repo?.root {
            let sel = selectedKey
            Self.remember(root, snap.mode) {
                $0.files = items; $0.branch = snap.status.branch; $0.base = snap.base; $0.hasHead = snap.status.hasHead
                $0.baseRef = snap.baseRef; $0.operation = snap.operation
                if let sel { $0.selected = sel }
            }
        }
        updateEmpty()
        if Self.requestFile != nil, consumeRequest() { return }
        pickSelection()
    }

    /// The list takes the new files: rows that came or went fade, a different repo or mode crossfades.
    private func showItems(_ items: [FileItem], branch: String?, wasStale: Bool) {
        let changed = items != files
        let animate = changed && !wasStale && !files.isEmpty && !items.isEmpty && !listSkeletonShown
        let before = rows
        files = items
        let newRows = buildRows()
        rows = newRows
        scaleMax = files.reduce(0) { max($0, $1.size) }
        updateHeader(branch: branch)
        if changed || before != newRows {
            if animate { updateRows(from: before) }
            else {
                // A different repo or mode (or the first list): the old rows give way with one crossfade.
                if !before.isEmpty { MMotion.crossfade(listHost) }
                list.reloadData()
            }
            // The list follows its rows (a 5th file grows it) until the divider is dragged.
            if (estimatedPlacement && !files.isEmpty) || (!dividerByUser && rows.count != placedRows) { splitPlaced = false }
            placeSplit()
        }
    }

    private func pickSelection() {
        // Keep the selection (or the same file in the other section, after staging it all); else the first file.
        if let sel = selectedKey, let i = rowIndex(key: sel) {
            if list.selectedRow != i { list.selectRowIndexes([i], byExtendingSelection: false) }
            loadDiff(keepScroll: true)
        } else if let sel = selectedKey, let path = sel.split(separator: ":", maxSplits: 1).last.map(String.init),
                  let other = files.first(where: { $0.path == path }) {
            select(key: other.key)
        } else if let first = files.first {
            select(key: first.key)
        } else {
            selectedKey = nil
            lastDiffData = nil
            patch = nil
            patchKey = nil
            canvas.setRows([], total: 0)
            updateFileBar()
        }
    }

    /// Rows that came or went fade in and out; the rest stay put (a refresh after Claude edited, or a
    /// commit). Rows whose counts changed are redrawn in place.
    private func updateRows(from old: [ListRow]) {
        let diff = rows.map(\.key).difference(from: old.map(\.key))
        let removed = IndexSet(diff.compactMap { if case .remove(let i, _, _) = $0 { return i } else { return nil } })
        let inserted = IndexSet(diff.compactMap { if case .insert(let i, _, _) = $0 { return i } else { return nil } })
        guard !MMotion.reduceMotion, MMotion.canAnimate(list), removed.count + inserted.count <= MMotion.listCap else { list.reloadData(); return }
        // The row fades run at the motion tokens' pace, not AppKit's default (review v11 #13).
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = DT.Motion.slide
            ctx.timingFunction = DT.Motion.standard
            list.beginUpdates()
            list.removeRows(at: removed, withAnimation: .effectFade)
            list.insertRows(at: inserted, withAnimation: .effectFade)
            list.endUpdates()
        }
        let oldByKey = Dictionary(old.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var changedRows = IndexSet()
        for (i, r) in rows.enumerated() where oldByKey[r.key].map({ $0 != r }) ?? false { changedRows.insert(i) }
        if !changedRows.isEmpty { list.reloadData(forRowIndexes: changedRows, columnIndexes: IndexSet(integer: 0)) }
    }

    // MARK: This turn

    /// Reads the last turn off the main thread: the transcript's tail, then each file against its pre-turn copy.
    /// While Claude is mid-turn what's on screen stays; the turn's end (setContext) refreshes.
    private func runTurnRefresh(_ done: @escaping @MainActor () -> Void) {
        guard visible, resolved else { done(); return }
        guard let transcript = turnTranscript else { applyTurn(nil, states: [:], transcript: nil); done(); return }
        if claudeWorking, turnRead { done(); return }
        let dirs = configDirs(transcript), folder = cwd, idle = claudeIdle, last = turnStates
        Git.background({ () -> TurnMemory in
            let t = TurnChanges.fullTurn(transcript: transcript, configDirs: dirs, folder: folder, idle: idle)
            var states: [String: TurnChanges.FileState] = [:]
            for e in t?.entries ?? [] { states[e.path] = TurnChanges.state(of: e, last: last[e.path]) }
            return TurnMemory(turn: t, states: states, undone: t.flatMap { UndoLog.last(transcript: transcript, promptId: $0.promptId) })
        }) { [weak self] m in
            defer { done() }
            guard let self, self.visible, self.mode == .turn, self.turnTranscript == transcript else { return }
            self.applyTurn(m.turn, states: m.states, undone: m.undone, transcript: transcript)
        }
    }

    /// Where the session's file-history may live: its account's config folder, else the one holding the
    /// transcript (<config>/projects/<folder>/<session>.jsonl).
    private func configDirs(_ transcript: String) -> [String] {
        var out: [String] = []
        for d in [context.session?.account.dir.path, context.account?.dir.path] { if let d, !out.contains(d) { out.append(d) } }
        var derived = transcript as NSString
        for _ in 0..<3 { derived = derived.deletingLastPathComponent as NSString }
        if !out.contains(derived as String) { out.append(derived as String) }
        return out
    }

    private func setTurn(from m: TurnMemory?) {
        turn = m?.turn
        turnStates = m?.states ?? [:]
        undone = m?.undone
        turnRead = m != nil
    }

    private func applyTurn(_ t: TurnChanges.Turn?, states: [String: TurnChanges.FileState], undone: UndoLog? = nil, transcript: String?) {
        let wasStale = stale
        stale = false
        statusFailed = false
        refreshedOnce = true
        let m = TurnMemory(turn: t, states: states, undone: undone)
        setTurn(from: m)
        if let transcript {
            Self.turnMemory[transcript] = m
            if Self.turnMemory.count > Self.memoryLimit, let old = Self.turnMemory.keys.first(where: { $0 != transcript }) { Self.turnMemory[old] = nil }
        }
        let items = turnItems()
        showItems(items, branch: nil, wasStale: wasStale)
        reloadSectionHeaders()
        syncTranscriptWatch()
        if let transcript {
            let sel = selectedKey
            Self.remember(transcript, .turn) { $0.files = items; if let sel { $0.selected = sel } }
        }
        updateEmpty()
        if Self.requestFile != nil, consumeRequest() { return }
        pickSelection()
    }

    /// The turn's files that still differ from their pre-turn copy, as list rows.
    private func turnItems() -> [FileItem] {
        let root = displayRoot
        let items: [FileItem] = (turn?.entries ?? []).compactMap { e in
            guard let s = turnStates[e.path], !s.unchanged else { return nil }
            let kind: Git.Kind = e.created ? .added : s.exists ? .modified : .deleted
            return FileItem(path: TurnChanges.display(e.path, root: root), kind: kind, added: s.added, removed: s.removed,
                            binary: s.binary, section: e.group == .claude ? .turn : .turnAlso, absPath: e.path,
                            stat: e.lost == nil ? nil : "changed")
        }
        return Self.sorted(items)
    }

    /// Why "Undo turn…" can't run right now, or nil.
    private var undoBlockedReason: String? {
        if claudeMidTurn { return "Claude is working. Undo when the turn ends." }
        if busy { return "Busy with the last action." }
        return nil
    }

    private func reloadSectionHeaders() {
        let headers = IndexSet(rows.indices.filter { if case .header = rows[$0] { return true } else { return false } })
        if !headers.isEmpty { list.reloadData(forRowIndexes: headers, columnIndexes: IndexSet(integer: 0)) }
    }

    /// Re-checks every file (changed since the turn ended?), then asks in TurnUndoDialog. Nothing is touched
    /// before the user confirms, and only the turn's own files are.
    func undoTurn() {
        guard undoBlockedReason == nil, let t = turn else { return }
        let states = files.compactMap { $0.absPath.flatMap { turnStates[$0] } }
        guard !states.isEmpty else { return }
        let ended = t.endedAt, root = displayRoot
        busy = true
        Git.background({ TurnChanges.check(states, endedAt: ended) }) { [weak self] checks in
            guard let self else { return }
            self.busy = false
            guard self.mode == .turn, self.turn == t, self.undoBlockedReason == nil else { return }
            TurnUndoDialog.present(in: self.view, checks: checks, notes: t.notUndone, root: root) { [weak self] picked in
                self?.performUndo(picked, of: t)
            }
        }
    }

    private func performUndo(_ checks: [TurnChanges.Check], of t: TurnChanges.Turn) {
        // Claude may have started another turn while the dialog was open.
        guard undoBlockedReason == nil, turn?.promptId == t.promptId, let transcript = turnTranscript else {
            if let w = view.window { MToast.show("Claude started another turn, so nothing was undone.", symbol: "exclamationmark.triangle", in: w, duration: 4) }
            return
        }
        let allowed = Set(t.entries.map(\.path))
        let picked = checks.filter { allowed.contains($0.state.entry.path) }
        busy = true
        reloadSectionHeaders()
        let turnStart = t.startedAt, gitRoot = repo?.root
        Git.background({ () -> TurnChanges.UndoResult? in
            let inRepo = gitRoot.map { TurnChanges.normalize($0 + "/x").dropLast(1) }
            let paths = picked.map(\.state.entry.path).filter { p in inRepo.map { p.hasPrefix($0) } ?? false }
            // No undo without a way back.
            guard let log = UndoLog(transcript: transcript, promptId: t.promptId, root: gitRoot, paths: paths) else { return nil }
            let seen = Dictionary(picked.map { ($0.state.entry.path, $0.digest) }, uniquingKeysWith: { a, _ in a })
            return TurnChanges.undo(picked.map(\.state.entry), turnStart: turnStart, seen: seen, log: log)
        }) { [weak self] r in
            guard let self else { return }
            self.busy = false
            self.lastDiffData = nil
            self.refreshRun.now()
            self.reloadSectionHeaders()
            guard let r else {
                if let w = self.view.window { MToast.show("\(AppName.shown) couldn't keep copies to put back, so nothing was undone.", symbol: "exclamationmark.triangle", in: w, duration: 4) }
                return
            }
            guard let w = self.view.window else { return }
            let back: (title: String, handler: () -> Void)? = r.restored + r.trashed == 0 ? nil : ("Put back", { [weak self] in self?.putBack() })
            if !r.skipped.isEmpty {
                let names = r.skipped.prefix(3).joined(separator: ", ") + (r.skipped.count > 3 ? " and \(r.skipped.count - 3) more" : "")
                MToast.show("Left alone because \(r.skipped.count == 1 ? "it" : "they") changed just now: " + names, symbol: "exclamationmark.triangle", action: back, in: w, duration: 6)
            } else if r.failed.isEmpty {
                var parts: [String] = []
                if r.restored > 0 { parts.append(r.restored == 1 ? "1 file restored" : "\(r.restored) files restored") }
                if r.trashed > 0 { parts.append(r.trashed == 1 ? "1 moved to the Trash" : "\(r.trashed) moved to the Trash") }
                if r.foldersRemoved > 0 { parts.append(r.foldersRemoved == 1 ? "1 empty folder removed" : "\(r.foldersRemoved) empty folders removed") }
                var text = "Undid Claude's last turn" + (parts.isEmpty ? "" : ": " + parts.joined(separator: ", "))
                if let first = r.foldersLeft.first {
                    text += r.foldersLeft.count == 1 ? ". “\(first)” is empty now but may not be Claude's, so it stays."
                        : ". \(r.foldersLeft.count) folders are empty now but may not be Claude's, so they stay."
                }
                MToast.show(text, symbol: "checkmark.circle", action: back, in: w, duration: 6)
            } else {
                MToast.show(r.refused ?? "Couldn't undo " + r.failed.joined(separator: ", "), symbol: "exclamationmark.triangle", action: back, in: w, duration: 6)
            }
        }
    }

    /// Undoes the last undo of this turn. A file changed since then stays as it is.
    private func putBack() {
        guard undoBlockedReason == nil, let transcript = turnTranscript, let id = turn?.promptId else { return }
        busy = true
        reloadSectionHeaders()
        Git.background({ UndoLog.last(transcript: transcript, promptId: id)?.putBack() }) { [weak self] r in
            guard let self else { return }
            self.busy = false
            self.lastDiffData = nil
            self.refreshRun.now()
            self.reloadSectionHeaders()
            guard let w = self.view.window, let r else { return }
            var text = r.restored == 1 ? "1 file put back" : "\(r.restored) files put back"
            if !r.changed.isEmpty { text += ". Changed since the undo, so left alone: " + r.changed.joined(separator: ", ") }
            if let why = r.refused { text += ". " + why }
            else if !r.failed.isEmpty { text += ". " + r.failure }
            let clean = r.changed.isEmpty && r.failed.isEmpty
            MToast.show(text, symbol: clean ? "checkmark.circle" : "exclamationmark.triangle", in: w, duration: clean ? 3 : 6)
        }
    }

    private var selectedItem: FileItem? { selectedKey.flatMap { k in files.first { $0.key == k } } }

    private func select(key: String) {
        guard let i = rowIndex(key: key) else { return }
        selectedKey = key
        lastDiffData = nil
        if list.selectedRow != i { list.selectRowIndexes([i], byExtendingSelection: false) }
        list.scrollRowToVisible(i)
        updateOpenButton()
        updateFileBar()
        loadDiff(keepScroll: false)
    }

    private struct Loaded {
        var data: Data
        var rows: [DiffRow]
        var patch: Git.FilePatch?
    }

    private func loadDiff(keepScroll: Bool) {
        guard let item = selectedItem, let memRoot = memoryRoot, mode == .turn || repo != nil else { return }
        diffToken += 1
        let token = diffToken
        let root = repo?.root ?? "", base = self.base, ref = baseRef, key = item.key
        let entry = item.absPath.flatMap { turnStates[$0]?.entry }
        Git.background({ () -> Loaded in
            switch item.section {
            case .turn, .turnAlso, .undone:
                guard let entry else { return Loaded(data: Data(), rows: []) }
                if let why = entry.lost {
                    return Loaded(data: Data(why.utf8), rows: [DiffRow(kind: .note, text: "Changed during the turn. Nothing to compare with: \(why).", old: nil, new: nil, anchor: 1)])
                }
                let d = TurnChanges.diff(entry).data
                return Loaded(data: d, rows: DiffParser.parse(d, binaryHint: item.binary).rows)
            case .conflicts:
                let data = DiffPage.readText(root + "/" + item.path) ?? Data()
                if data.prefix(8000).contains(0) {
                    return Loaded(data: data, rows: [DiffRow(kind: .binary, text: "Binary file in conflict (\(Git.conflictLabel(xy: item.xy)))", old: nil, new: nil, anchor: 1)])
                }
                let text = String(decoding: data, as: UTF8.self)
                return Loaded(data: data, rows: ConflictParser.rows(text: text, regions: ConflictParser.regions(in: text), xy: item.xy))
            case .staged, .unstaged, .base:
                var data: Data?
                if item.untracked { data = DiffPage.untrackedDiff(root: root, path: item.path) }
                else {
                    let scope: Git.DiffScope = item.section == .staged ? .staged(base: base)
                        : item.section == .unstaged ? .unstaged : .commits(from: ref?.mergeBase ?? base, to: "HEAD")
                    data = Git.diff(root: root, scope: scope, path: item.path, origPath: item.origPath)
                }
                let d = data ?? Data()
                return Loaded(data: d, rows: DiffParser.parse(d, binaryHint: item.binary).rows, patch: Git.parsePatch(d))
            }
        }) { [weak self] loaded in
            guard let self, self.diffToken == token, self.selectedKey == key else { return }
            self.patch = loaded.patch
            self.patchKey = key
            if keepScroll, loaded.data == self.lastDiffData { return }
            // Seeded from memory and unchanged: leave it as it is.
            if keepScroll, self.lastDiffData == nil, let seeded = self.seededRows, seeded == loaded.rows {
                self.lastDiffData = loaded.data
                return
            }
            self.lastDiffData = loaded.data
            self.seededRows = nil
            let origin = self.diffScroll.contentView.bounds.origin
            // Another file's diff replaces this one with a crossfade; a refresh of the same file doesn't.
            if !keepScroll { MMotion.crossfade(self.diffHost) }
            self.configureCanvas()
            self.canvas.setRows(loaded.rows, total: loaded.rows.count)
            self.canvas.scroll(keepScroll ? origin : .zero)
            if loaded.rows.count <= DiffCanvas.cap { Self.remember(memRoot, self.mode) { $0.rows = loaded.rows; $0.selected = key } }
        }
    }

    /// The hunk buttons the selected file's section offers.
    private func configureCanvas() {
        switch selectedItem?.section {
        case .unstaged?:
            canvas.hunkActions = [.init(title: "Stage", symbol: "plus", action: .stage), .init(title: "Discard…", symbol: "arrow.uturn.backward", action: .discard)]
        case .staged?:
            canvas.hunkActions = [.init(title: "Unstage", symbol: "minus", action: .unstage)]
        default:
            canvas.hunkActions = []
        }
    }

    /// A file's text for the conflict view, at most 4 MB.
    nonisolated static func readText(_ path: String) -> Data? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        return try? fh.read(upToCount: 4 << 20)
    }

    /// A unified diff for an untracked file, built directly (all lines added).
    nonisolated static func untrackedDiff(root: String, path: String) -> Data? {
        let full = root + "/" + path
        // A link is what it points to; what stands there may not even be in the project.
        if let to = try? FileManager.default.destinationOfSymbolicLink(atPath: full) { return Data("new file (untracked)\n@@ -0,0 +1,1 @@\n+\(to)\n".utf8) }
        guard let fh = FileHandle(forReadingAtPath: full) else { return nil }
        defer { try? fh.close() }
        let cap = 4 << 20
        let data = (try? fh.read(upToCount: cap + 1)) ?? Data()
        if data.prefix(8000).contains(0) { return Data("new file (untracked)\nBinary files /dev/null and b/\(path) differ\n".utf8) }
        var out = "new file (untracked)\n"
        let text = String(decoding: data.prefix(cap), as: UTF8.self)
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        out += "@@ -0,0 +1,\(lines.count) @@\n"
        out.reserveCapacity(text.utf8.count + lines.count * 2)
        for l in lines { out += "+" + l + "\n" }
        if data.count > cap { out += "\\ (file truncated at 4 MB)\n" }
        return Data(out.utf8)
    }

    // MARK: Git actions

    /// A hunk button: stage, unstage, or (after a confirm) discard that hunk. New, deleted, binary and untracked
    /// files have no partial form, so their one hunk acts on the whole file.
    func hunkAction(_ action: Git.HunkAction, hunk: Int) {
        guard !busy, let repo, let item = selectedItem, Self.allowed(action, in: item.section), patchKey == item.key, let patch, hunk >= 0 else { return }
        guard item.untracked || patch.wholeFileOnly || hunk < patch.hunks.count else { return }
        if item.untracked || patch.wholeFileOnly {
            fileAction(action)
            return
        }
        let raw = patch.hunks[hunk], root = repo.root, path = item.path
        let run: () -> Void = { [weak self] in
            guard action == .discard else {
                self?.restage(action, root: root, [path]) { Git.apply(root: root, path: path, hunk: raw, action: action) }
                return
            }
            let kept = Locked<UndoLog?>(nil)
            self?.perform("Discarded the change", back: { [weak self] in
                self?.perform("Put back") { ChangesWork.putPartBack(root: root, path: path, hunk: raw, kept.get()) }
            }) { ChangesWork.discardPart(root: root, path: path, hunk: raw, kept: kept) }
        }
        guard action == .discard else { run(); return }
        let s = HunkSummary(raw)
        var message = "\(s.place) of \(path) \(s.single ? "goes" : "go") back to the staged version."
        if !s.lost.isEmpty {
            message += " \(s.added == 1 ? "This added line is" : "These \(s.added) added lines are") deleted. You can put everything back right after:\n"
                + s.lost.map { "+ " + $0 }.joined(separator: "\n")
            if s.added > s.lost.count { message += "\n…and \(s.added - s.lost.count) more" }
        }
        if s.removed > 0 { message += (s.lost.isEmpty ? " " : "\n") + "\(s.removed == 1 ? "1 removed line comes" : "\(s.removed) removed lines come") back." }
        confirm(title: "Discard this change?", message: message, button: "Discard change", run: run)
    }

    /// Stage and discard act on unstaged changes, unstage on staged ones; conflicts and the base comparison
    /// are read-only.
    private static func allowed(_ action: Git.HunkAction, in section: Section) -> Bool {
        switch section {
        case .unstaged: return action != .unstage
        case .staged: return action == .unstage
        case .conflicts, .base, .turn, .turnAlso, .undone: return false
        }
    }

    /// The file bar and menu actions: the whole file.
    func fileAction(_ action: Git.HunkAction) {
        guard !busy, let repo, let item = selectedItem, Self.allowed(action, in: item.section) else { return }
        doFileAction(action, item: item, root: repo.root)
    }

    private func doFileAction(_ action: Git.HunkAction, item: FileItem, root: String) {
        let paths = [item.path] + (item.origPath.map { [$0] } ?? [])
        let hasHead = self.hasHead
        switch action {
        case .stage:
            restage(.stage, root: root, paths) { Git.stage(root: root, paths: paths) }
        case .unstage:
            restage(.unstage, root: root, paths) { Git.unstage(root: root, paths: paths, hasHead: hasHead) }
        case .discard:
            let name = (item.path as NSString).lastPathComponent, stamp = ChangesWork.size(root + "/" + item.path)
            // Answered later: only the file that was asked about.
            func same(_ work: () -> Git.Output) -> Git.Output {
                ChangesWork.size(root + "/" + item.path) == stamp ? work()
                    : Git.Output(status: 1, out: Data(), err: Data("\(name) changed since you were asked, so it stays as it is.".utf8), timedOut: false)
            }
            if item.untracked {
                let lines = item.added.map { " (\($0) lines)" } ?? ""
                confirm(title: "Move “\(name)” to the Trash?",
                        message: "\(item.path) isn't tracked by git, so this is its only copy\(lines). It goes to the Trash, where you can still get it back.",
                        button: "Move to Trash") { [weak self] in
                    self?.perform("Moved to the Trash") {
                        ChangesWork.toTrash(root: root, path: item.path, stamp: stamp)
                    }
                }
            } else if item.kind == .deleted {
                confirm(title: "Restore “\(name)”?", message: "Its deletion is undone: \(item.path) comes back as it is staged. Nothing else changes.",
                        button: "Restore") { [weak self] in
                    self?.perform("Restored") { same { Git.discard(root: root, paths: [item.path]) } }
                }
            } else {
                func lines(_ n: Int, _ what: String) -> String { "\(n) \(what) line\(n == 1 ? "" : "s")" }
                let what = item.binary ? "Its unstaged binary changes go."
                    : "The file goes back to its staged version (the last commit if nothing is staged): \(lines(item.added ?? 0, "added")) \((item.added ?? 0) == 1 ? "is" : "are") removed and \(lines(item.removed ?? 0, "removed")) come\((item.removed ?? 0) == 1 ? "s" : "") back."
                confirm(title: "Discard all unstaged changes to “\(name)”?",
                        message: "\(what) Staged changes to \(item.path) stay. You can put everything back right after.",
                        button: "Discard changes") { [weak self] in
                    let kept = Locked<UndoLog?>(nil)
                    self?.perform("Discarded changes", back: { [weak self] in
                        self?.perform("Put back") {
                            guard let r = kept.get()?.putBack() else { return ChangesWork.no("There is nothing to put back.") }
                            if r.changed.isEmpty, r.failed.isEmpty { return Git.Output(status: 0, out: Data(), err: Data(), timedOut: false) }
                            return ChangesWork.no(r.refused ?? (r.failed.isEmpty ? "\(name) changed since, so it stays as it is." : r.failure))
                        }
                    }) { ChangesWork.discard(root: root, path: item.path, stamp: stamp, kept: kept) }
                }
            }
        }
    }

    /// Stage all (the Changes section) or Unstage all (the Staged section).
    func sectionAction(_ section: Section) {
        guard !busy, let repo else { return }
        let paths = files.filter { $0.section == section }.flatMap { [$0.path] + ($0.origPath.map { [$0] } ?? []) }
        guard !paths.isEmpty else { return }
        let root = repo.root, hasHead = self.hasHead
        switch section {
        case .unstaged: restage(.stage, root: root, paths) { Git.stage(root: root, paths: paths) }
        case .staged: restage(.unstage, root: root, paths) { Git.unstage(root: root, paths: paths, hasHead: hasHead) }
        default: break
        }
    }

    /// Runs a git action off the main thread, then refreshes; a failure says why in a toast.
    /// `back`: what "Put back" does, for as long as the toast stands. `note`: said instead of `done`, known only afterwards.
    private func perform(_ done: String?, back: (() -> Void)? = nil, note: (() -> (text: String, back: () -> Void)?)? = nil, _ work: @escaping () -> Git.Output) {
        busy = true
        Git.background(work) { [weak self] out in
            guard let self else { return }
            self.busy = false
            self.lastDiffData = nil
            self.refreshRun.now()
            guard let w = self.view.window else { return }
            if out.ok {
                if let n = note?() { MToast.show(n.text, symbol: "checkmark.circle", action: ("Put back", n.back), in: w, duration: 6) }
                else if let done { MToast.show(done, symbol: "checkmark.circle", action: back.map { ("Put back", $0) }, in: w, duration: back == nil ? 2 : 6) }
            } else {
                let err = String(decoding: out.err, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? "git failed"
                let why = err.contains("index.lock") ? "git is busy in this repository. Try again in a moment."
                    : err.contains("patch does not apply") ? "The file changed since this diff was shown. It's been refreshed."
                    : err
                MToast.show(why, symbol: "exclamationmark.triangle", in: w, duration: 4)
            }
        }
    }

    /// Stages or unstages. A staged version that is nowhere else by then can be had back.
    private func restage(_ a: Git.HunkAction, root: String, _ paths: [String], _ work: @escaping () -> Git.Output) {
        let kept = Locked<StagedAside?>(nil)
        perform(nil, note: { [weak self] in
            kept.get().map { k in
                ("\(a == .stage ? "Staged over another version" : "Unstaged"): what was staged of \(k.names.prefix(3).joined(separator: ", ")) is nowhere else", { [weak self] in self?.perform("Put back") { k.putBack(root: root) } })
            }
        }) { ChangesWork.restaging(root: root, paths, kept: kept, work) }
    }

    private func confirm(title: String, message: String, button: String, run: @escaping () -> Void) {
        PageDialog.present(in: view, title: title, message: message, buttons: [("Cancel", .secondary), (button, .danger)]) { i, _ in
            if i == 1 { run() }
        }
    }

    /// The prompt for the conflicted files goes into the session's Claude input; the user sends it.
    func askClaude(paths: [String]) {
        guard canAsk, let core = context.core, !paths.isEmpty else { return }
        core.paste(ConflictParser.prompt(paths: paths, operation: operation))
        MFocus.backToTerminal(from: view)
        if let w = view.window {
            let name = context.session.map { SidebarNames.name(for: $0) ?? $0.name } ?? "the session"
            MToast.show("Added to \(name)'s input. Send it when you're ready.", symbol: "text.bubble", in: w)
        }
    }

    private var canAsk: Bool {
        guard context.core != nil else { return false }
        return (context.isClaude && context.session?.status != .exited) || DiffDebug.askAnyTab
    }

    private var conflictPaths: [String] { files.filter { $0.section == .conflicts }.map(\.path) }

    // MARK: UI state

    /// This turn's header tooltip: what the list doesn't cover (QA R-1).
    private var turnTip: String?

    private func updateHeader(branch: String?) {
        lastBranch = branch
        guard repo != nil || mode == .turn, !files.isEmpty || branch != nil || mode != .work else {
            header.title = "Diff"
            header.subtitle = nil
            header.accessories = []
            return
        }
        let acc = headerAccessories()
        if acc.map(ObjectIdentifier.init) != header.accessories.map(ObjectIdentifier.init) { header.accessories = acc }
        // Title = page name; the counts are context (review r3 P2-18).
        header.title = "Diff"
        let n = Set(files.map(\.path)).count
        let count = n == 0 ? "no changes" : n == 1 ? "1 file changed" : "\(n) files changed"
        switch mode {
        case .work:
            let c = conflictPaths.count
            header.subtitle = c == 0 ? count : "\(operation ?? "merge") · \(c) conflict\(c == 1 ? "" : "s")"
        case .base:
            if let ref = baseRef {
                header.subtitle = "\(count) · \(ref.ahead) commit\(ref.ahead == 1 ? "" : "s") ahead of \(ref.name)"
            } else {
                header.subtitle = refreshedOnce ? "no base branch" : nil
            }
        case .turn:
            turnTip = nil
            if claudeMidTurn { header.subtitle = "Claude is working · undo waits for the turn to end" }
            else if turnTranscript == nil || !turnRead || turn == nil { header.subtitle = nil }
            else {
                let mine = files.filter { $0.section == .turn }.count
                let base = n == 0 ? "no changes left from the last turn"
                    : n == mine ? "\(count) by Claude in its last turn"
                    : mine == 0 ? "\(count) during Claude's last turn" : "\(mine) by Claude · \(n - mine) more changed during the turn"
                // Without a copy of the folder from the turn's start, only the edit tools' files are known.
                let partial = turn.map { !$0.compared && $0.shellCommands > 0 } ?? false
                header.subtitle = partial ? "\(base) · shell edits not shown" : base
                turnTip = turn.flatMap { $0.said.isEmpty ? nil : $0.said.joined(separator: "\n") }
            }
        }
        header.toolTip = mode == .turn ? turnTip : nil
        let shown = mode == .base ? files : files.filter { $0.section != .staged }
        totalStat.set(added: shown.reduce(0) { $0 + ($1.added ?? 0) }, removed: shown.reduce(0) { $0 + ($1.removed ?? 0) }, scaleMax: 0)
        updateOpenButton()
    }

    /// The stat, Ship and the open button, with the button always there (dimmed while nothing is selected) so it
    /// doesn't pop in with the first status. No branch chip: it looked like the title bar's branch chip (which opens
    /// this page) but did nothing, and the title bar already names the branch (SW-21).
    private func headerAccessories() -> [NSView] {
        var acc: [NSView] = files.isEmpty ? [] : [totalStat]
        if mode != .turn, repo != nil { acc.append(shipButton) }
        acc.append(openButton)
        return acc
    }

    private func updateOpenButton() {
        let name = Editor.preferred?.name
        openButton.accessibilityText = name.map { "Open in \($0)" } ?? "Open in default app"
        openButton.toolTip = openButton.accessibilityText
        openButton.isEnabled = selectedFileURL() != nil
    }

    /// The bar over the diff: the file, where it stands, and its whole-file actions.
    private func updateFileBar() {
        guard let item = selectedItem else { fileBar.configure(title: nil, note: nil, buttons: []); diffHost.needsLayout = true; return }
        var buttons: [(String, MButton.Style, String?, () -> Void)] = []
        var note: String
        switch item.section {
        case .unstaged:
            note = item.untracked ? "Untracked" : item.kind == .deleted ? "Deleted, not staged" : "Not staged"
            buttons = [(item.kind == .deleted ? "Restore…" : "Discard…", .danger, nil, { [weak self] in self?.fileAction(.discard) }),
                       ("Stage file", .secondary, "plus", { [weak self] in self?.fileAction(.stage) })]
        case .staged:
            note = item.kind == .renamed ? "Staged rename" : item.kind == .added ? "Staged, new file" : item.kind == .deleted ? "Staged deletion" : "Staged"
            buttons = [("Unstage file", .secondary, "minus", { [weak self] in self?.fileAction(.unstage) })]
        case .conflicts:
            note = "Conflict: " + Git.conflictLabel(xy: item.xy)
            if canAsk {
                let path = item.path
                buttons = [("Ask Claude to resolve", .secondary, "text.bubble", { [weak self] in self?.askClaude(paths: [path]) })]
            }
        case .base:
            note = item.kind.label + " in this branch"
        case .turnAlso, .undone:
            let s = item.absPath.flatMap { turnStates[$0] }
            note = item.kind == .added ? "Created during the turn" : item.kind == .deleted ? "Deleted" : "Changed during the turn"
            if let e = s?.entry.note { note = e }
            if let why = s?.entry.lost { note = "Can't be restored: " + why }
        case .turn:
            note = item.kind == .added ? "Created by Claude" : item.kind == .deleted ? "Deleted since the turn" : "Changed by Claude"
            if let s = item.absPath.flatMap({ turnStates[$0] }) {
                if let e = s.entry.note { note = e }
                // The diff is pre-turn against now, so say when it includes edits made after the turn.
                if let m = s.mtime, let end = turn?.endedAt, m.timeIntervalSince(end) > 1, item.kind != .deleted { note += ", edited since" }
                if s.backupMissing { note = s.entry.lost.map { "Can't be restored: " + $0 } ?? "Claude Code no longer has its copy from before the turn" }
            }
        }
        fileBar.configure(title: item.path, note: note, buttons: buttons)
        diffHost.needsLayout = true
    }

    private func updateEmpty() {
        var key: String?
        var make: (() -> MEmptyState)?
        if cwd == nil {
            key = "nofolder"
            make = { MEmptyState(symbol: "folder", title: "No folder", message: "This tab has no working folder to compare.") }
        } else if !resolved {
            key = nil
        } else if mode == .turn, repo != nil || turnTranscript != nil {
            (key, make) = turnEmpty()
        } else if gitMissing {
            key = "nogit"
            make = { [weak self] in
                MEmptyState(symbol: "wrench.and.screwdriver", title: "Git isn't installed",
                            message: "Diffs need git, which comes with Apple's Command Line Tools.",
                            action: ("Install Command Line Tools", { Git.installCommandLineTools(); self?.watchForGit() }))
            }
        } else if repo == nil, let w = waits, let cwd {
            key = "waits:" + w.text
            make = { MEmptyState(symbol: "arrow.triangle.branch", title: w.title, message: w.text, action: (GitTrust.Wait.button, { Git.background({ GitTrust.allow(cwd, w) }) {} })) }
        } else if repo == nil {
            // Outside git a Claude session still has This turn (the switcher stays); say so (QA A-10).
            let hasTurn = turnTranscript != nil
            key = hasTurn ? "norepo:turn" : "norepo"
            make = { [weak self] in
                hasTurn
                    ? MEmptyState(symbol: "arrow.triangle.branch", title: "Not a git folder",
                                  message: "This folder isn't tracked by git, so there are no changes or pull requests to compare. This turn still shows what Claude changed.",
                                  action: ("Show This turn", { self?.setMode(.turn) }))
                    : MEmptyState(symbol: "arrow.triangle.branch", title: "Not a git folder",
                                  message: "This folder isn't tracked by git, so there's nothing to compare.",
                                  action: ("Show folder anyway", { self?.showFiles() }))
            }
        } else if stale {
            // A mode or repo not seen yet: what's on screen stays until its first status.
            key = emptyKey
            make = emptyKey == nil ? nil : emptyMaker
        } else if statusFailed {
            key = "failed"
            make = { [weak self] in
                MEmptyState(symbol: "exclamationmark.triangle", title: "Couldn't read changes",
                            message: "git didn't finish. The repository may be busy or very large.",
                            action: ("Try again", { self?.refreshRun.now() }))
            }
        } else if files.isEmpty, refreshedOnce {
            switch mode {
            case .work:
                key = "clean"
                make = { MEmptyState(symbol: "checkmark.circle", title: "No changes", message: "The working tree matches the last commit.") }
            case .base:
                if let ref = baseRef {
                    key = "nothing:" + ref.name
                    make = { MEmptyState(symbol: "checkmark.circle", title: "Nothing to compare",
                                         message: "This branch has no committed changes that aren't on \(ref.name). Uncommitted work isn't part of a pull request.") }
                } else {
                    key = "nobase"
                    make = { MEmptyState(symbol: "arrow.triangle.branch", title: "No base branch",
                                         message: "There's no origin default branch, origin/main, origin/master, upstream, main or master to compare with.") }
                }
            case .turn:
                break   // turnEmpty() answers before this
            }
        }
        emptyMaker = make
        // The split also stands (empty, then a skeleton) while the folder is still being resolved.
        let resolving = cwd != nil && !resolved && repo == nil
        let turnMode = mode == .turn && cwd != nil
        let known = turnMode ? turnRead : refreshedOnce
        let splitHidden = make != nil || (repo == nil && !resolving && !turnMode)
        let revealSplit = split.isHidden && !splitHidden && (known || !files.isEmpty)
        split.isHidden = splitHidden
        // Outside git the modes still show for a Claude session: This turn works anywhere.
        toolbar.isHidden = repo == nil && turnTranscript == nil
        if revealSplit { MMotion.appear(split) }   // after unhiding: a hidden view can't fade (review v11 #3)
        syncSkeleton(waiting: (repo != nil || resolving || turnMode) && !known && files.isEmpty && make == nil)
        guard key != emptyKey else { return }
        emptyKey = key
        emptyHost.subviews.forEach { $0.removeFromSuperview() }
        if let make {
            let e = make()
            e.translatesAutoresizingMaskIntoConstraints = false
            emptyHost.addSubview(e)
            NSLayoutConstraint.activate([
                e.leadingAnchor.constraint(equalTo: emptyHost.leadingAnchor),
                e.trailingAnchor.constraint(equalTo: emptyHost.trailingAnchor),
                e.topAnchor.constraint(equalTo: emptyHost.topAnchor),
                e.bottomAnchor.constraint(equalTo: emptyHost.bottomAnchor),
            ])
        }
        // A state arriving fades in (once unhidden); one replacing another crossfades.
        let arriving = make != nil && emptyHost.isHidden
        if make != nil, !arriving { MMotion.crossfade(emptyHost) }
        emptyHost.isHidden = make == nil
        if arriving { MMotion.appear(emptyHost) }
    }
    private var emptyMaker: (() -> MEmptyState)?

    /// This turn's empty states: no Claude here, Claude working, no snapshot yet, or nothing changed.
    private func turnEmpty() -> (String?, (() -> MEmptyState)?) {
        if turnTranscript == nil {
            return ("turn:none", { MEmptyState(symbol: "text.bubble", title: "No Claude session",
                                               message: "This turn shows what Claude changed in its last turn. This tab isn't running Claude.") })
        }
        if stale { return (emptyKey, emptyKey == nil ? nil : emptyMaker) }
        guard turnRead, files.isEmpty else { return (nil, nil) }
        if claudeMidTurn {
            return ("turn:working", { MEmptyState(symbol: "hourglass", title: "Claude is working",
                                                  message: "What it changes in this turn shows here when the turn ends.") })
        }
        if turn == nil {
            return ("turn:nohistory", { MEmptyState(symbol: "clock.arrow.circlepath", title: "No turns yet",
                                                    message: "Claude Code hasn't saved a file snapshot for this session yet. Its file history starts with your first prompt.") })
        }
        if undone != nil {
            return ("turn:undone", { [weak self] in
                MEmptyState(symbol: "arrow.uturn.backward", title: "Turn undone",
                            message: "The files are back to how they were before Claude's last turn. What was there is kept for a week.",
                            action: ("Put back", { [weak self] in self?.putBack() }))
            })
        }
        // Honest about what wasn't looked at (QA R-1).
        let notes = turn?.said ?? [], shell = turn?.shellCommands ?? 0
        if turn?.compared != true {
            let ran = shell == 1 ? "Claude also ran 1 shell command in its last turn. " : shell > 1 ? "Claude also ran \(shell) shell commands in its last turn. " : ""
            let why = notes.first ?? "Changes made by shell commands aren't listed here."
            return ("turn:shell\(shell):" + why, { [weak self] in
                MEmptyState(symbol: "terminal", title: "No edits through Claude's edit tools",
                            message: ran + why,
                            action: self?.repo == nil ? nil : ("Show Changes", { [weak self] in self?.setMode(.work) }))
            })
        }
        let more = notes.isEmpty ? "" : " " + notes.joined(separator: " ")
        return ("turn:clean" + more, { MEmptyState(symbol: "checkmark.circle", title: "No changes this turn",
                                                   message: "Nothing in this folder changed during Claude's last turn, or it's back to how it was." + more) })
    }

    /// Quiet list rows, only if nothing is known and it takes past 150 ms (spec 9b.7).
    private var listSkeletonShown: Bool { !listSkeleton.isHidden }

    private func syncSkeleton(waiting: Bool) {
        guard waiting else {
            skeletonWork?.cancel()
            skeletonWork = nil
            if !listSkeleton.isHidden { MMotion.crossfade(listHost) }   // rows replace the skeleton
            listSkeleton.isHidden = true
            return
        }
        guard listSkeleton.isHidden, skeletonWork == nil else { return }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.skeletonWork = nil
                if self.refreshedOnce || !self.files.isEmpty { return }
                self.listSkeleton.isHidden = false
                MMotion.appear(self.listSkeleton)
            }
        }
        skeletonWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
    }

    /// After the installer starts, re-check for git when the app becomes active again.
    private var gitObserver: NSObjectProtocol?
    private func watchForGit() {
        guard gitObserver == nil else { return }
        gitObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Git.isInstalled else { return }
                if let o = self.gitObserver { NotificationCenter.default.removeObserver(o) }
                self.gitObserver = nil
                self.gitMissing = false
                self.retryResolve()
            }
        }
    }

    private func showFiles() {
        PanelUI.sidePanel(for: view)?.show("files")
    }

    private func height(of row: ListRow) -> CGFloat {
        switch row {
        case .header: return DT.Size.sectionHeader
        case .file: return DT.Size.row
        case .note(let t): return DiffNoteCell.height(t, width: list.bounds.width)
        }
    }

    /// The list takes what its rows need, up to 45% of the page; the diff gets the rest. Before any file is
    /// known it takes what the last repo needed, so the divider is where it will be (and moves at most once).
    /// Past the cap the list scrolls and shows a hairline under it while more rows continue (QA A-3).
    private func placeSplit() {
        guard !splitPlaced, repo != nil || mode == .turn, split.bounds.height > 50 else { return }
        splitPlaced = true
        estimatedPlacement = rows.isEmpty
        placedRows = rows.count
        let n = rows.isEmpty ? Self.lastListRows : rows.count
        if !rows.isEmpty { Self.lastListRows = n }
        let want = (rows.isEmpty ? CGFloat(n) * DT.Size.row : rows.reduce(0) { $0 + height(of: $1) }) + DT.Space.s8
        placingSplit = true
        split.setPosition(min(want, max(DT.Size.row * 3, split.bounds.height * 0.45)), ofDividerAt: 0)
        placingSplit = false
        listEdge.refresh(animated: false)
    }

    private func touchedChanged() {
        touched = repo.map { Set(touchedFeed.relativePaths(root: $0.root).keys) } ?? []
        list.enumerateAvailableRowViews { row, r in
            if let cell = row.subviews.first as? DiffFileRow, r < rows.count, let f = rows[r].file {
                cell.configure(f, touched: mode != .turn && isTouched(f.path), scaleMax: scaleMax)
            }
        }
    }

    func isTouched(_ path: String) -> Bool { touched.contains(path) }

    // MARK: Actions

    private func fileURL(_ item: FileItem) -> URL? {
        if let abs = item.absPath { return URL(fileURLWithPath: abs) }
        guard let repo else { return nil }
        return URL(fileURLWithPath: repo.root + "/" + item.path)
    }

    private func selectedFileURL() -> URL? {
        guard let item = selectedItem, item.kind != .deleted else { return nil }
        return fileURL(item)
    }

    private func openSelected(line: Int?) {
        guard let url = selectedFileURL(), FileManager.default.fileExists(atPath: url.path) else { return }
        FilesPage.noteActiveFile(url)
        OpenRouter.open(.file(url, line: line))
    }

    private func openSelectedInEditor() {
        guard let url = selectedFileURL() else { return }
        Editor.openPreferred(url)
    }

    /// Space: Quick Look the selected file (Esc closes it first); Return opens it in Preview.
    private func handleKey(_ e: NSEvent) -> Bool {
        if e.keyCode == 53, OpenRouter.isQuickLookOpen { OpenRouter.quickLook([], from: view); return true }
        guard let url = selectedFileURL() else { return false }
        switch e.keyCode {
        case 49: OpenRouter.quickLook([url], from: view); return true
        case 36, 76: openSelected(line: nil); return true
        default: return false
        }
    }

    /// A click puts the keyboard in the list (↑ ↓, Space for Quick Look, Return to open), like Finder. No
    /// ring: the selection wash shows where you are (review r5 finding 14).
    @objc private func listClicked() {
        if let w = list.window, list.clickedRow >= 0, w.firstResponder !== list { w.makeFirstResponder(list) }
    }

    @objc private func listDoubleClicked() {
        guard list.clickedRow >= 0, list.clickedRow < rows.count, let f = rows[list.clickedRow].file, let url = fileURL(f) else { return }
        if FileManager.default.fileExists(atPath: url.path) { FilesPage.noteActiveFile(url); OpenRouter.open(.file(url, line: nil)) }
    }

    private func showMenu(row: Int) {
        guard row >= 0, row < rows.count, let item = rows[row].file, let u = fileURL(item),
              let anchor = list.view(atColumn: 0, row: row, makeIfNecessary: false) else { return }
        if item.key != selectedKey { select(key: item.key) }
        let live = item.kind != .deleted
        var items: [MMenu.Item] = []
        switch item.section {
        case .unstaged:
            items.append(.row(MMenuRow("Stage File", symbol: "plus") { [weak self] in self?.fileAction(.stage) }))
            items.append(.row(MMenuRow(item.untracked ? "Move to Trash…" : item.kind == .deleted ? "Restore File…" : "Discard Changes…", symbol: "arrow.uturn.backward", destructive: true) { [weak self] in
                self?.fileAction(.discard)
            }))
            items.append(.separator)
        case .staged:
            items.append(.row(MMenuRow("Unstage File", symbol: "minus") { [weak self] in self?.fileAction(.unstage) }))
            items.append(.separator)
        case .conflicts:
            let path = item.path
            items.append(.row(MMenuRow("Ask Claude to Resolve", symbol: "text.bubble", enabled: canAsk) { [weak self] in self?.askClaude(paths: [path]) }))
            items.append(.separator)
        case .base, .turn, .turnAlso, .undone:
            break
        }
        items.append(.row(MMenuRow("Open in Preview", symbol: "eye", enabled: live) { FilesPage.noteActiveFile(u); OpenRouter.open(.file(u, line: nil)) }))
        if let vs = Editor.vscode {
            items.append(.row(MMenuRow("Open in VS Code", symbol: "chevron.left.forwardslash.chevron.right", enabled: live) { Editor.open(u, with: vs) }))
        }
        items.append(.row(MMenuRow("Open in Default App", symbol: "arrow.up.forward.app", enabled: live) { Editor.open(u, with: nil) }))
        items.append(.row(MMenuRow("Reveal in Files", symbol: "scope") { [weak self] in
            guard let self else { return }
            FilesPage.reveal(path: u.path, from: self.view)
        }))
        items.append(.separator)
        items.append(.row(MMenuRow("Copy Path", symbol: "doc.on.doc") { [weak self] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(u.path, forType: .string)
            // A brief confirmation (spec 9b.7); the menu is gone, so a toast (review v11 #15).
            if let w = self?.view.window { MToast.show("Copied path", symbol: "checkmark.circle", in: w, duration: 2) }
        }))
        MMenu(items).present(from: anchor)
    }

    /// A section header's one action: Stage all, Unstage all, Ask Claude for every conflict, or Undo turn (off,
    /// with the reason as its tooltip, while Claude is mid-turn).
    private func sectionButton(_ s: Section) -> DiffSectionCell.Action? {
        switch s {
        case .unstaged: return .init(title: "Stage all", run: { [weak self] in self?.sectionAction(.unstaged) })
        case .staged: return .init(title: "Unstage all", run: { [weak self] in self?.sectionAction(.staged) })
        case .conflicts:
            guard canAsk else { return nil }
            return .init(title: "Ask Claude to resolve", run: { [weak self] in guard let self else { return }; self.askClaude(paths: self.conflictPaths) })
        case .turn, .turnAlso:
            // One button, on the first section there is.
            if s == .turnAlso, files.contains(where: { $0.section == .turn }) { return nil }
            let why = undoBlockedReason
            return .init(title: "Undo turn…", enabled: why == nil,
                         tip: why ?? "Put files back as they were before Claude's last turn (asks first, file by file)",
                         run: { [weak self] in self?.undoTurn() })
        case .undone:
            let why = undoBlockedReason
            return .init(title: "Put back", enabled: why == nil,
                         tip: why ?? "Bring back what the undo replaced; files changed since then stay as they are",
                         run: { [weak self] in self?.putBack() })
        case .base: return nil
        }
    }

    // MARK: Debug (DiffDebug socket)

    func debug(_ a: [String]) -> String {
        let cmd = a.first ?? ""
        let arg = a.count > 1 ? a[1] : ""
        switch cmd {
        case "state":
            var out = ["mode=\(mode) repo=\(repo?.root ?? "-") op=\(operation ?? "-") base=\(baseRef.map { "\($0.name)@\($0.mergeBase.prefix(7)) ahead=\($0.ahead)" } ?? "-") busy=\(busy) stale=\(stale) empty=\(emptyKey ?? "-")",
                       "header=\(header.subtitle ?? "-") canAsk=\(canAsk) selected=\(selectedKey ?? "-") hunks=\(patch?.hunks.count ?? -1) wholeFile=\(patch?.wholeFileOnly ?? false)",
                       "bar=\(fileBar.debugText) hunkBars=\(canvas.debugBars)"]
            for r in rows {
                switch r {
                case .header(let s, let n): out.append("# \(s.title) \(n)")
                case .file(let f): out.append("  \(f.key) \(f.kind.letter) +\(f.added.map(String.init) ?? "-") -\(f.removed.map(String.init) ?? "-")\(f.origPath.map { " <- " + $0 } ?? "") \(f.xy)")
                case .note(let t): out.append("  note: \(t)")
                }
            }
            if let d = DiffDebug.dialog(in: view) { out.append(DiffDebug.describe(d)) }
            return out.joined(separator: "\n")
        case "rows":
            return canvas.debugRows(limit: Int(arg) ?? 80)
        case "mode":
            setMode(arg == "base" ? .base : arg == "turn" ? .turn : .work); return "ok"
        case "turn":
            // This turn: the parsed turn, each file's state, and the undo button.
            guard let t = turn else { return "turn=nil transcript=\(turnTranscript ?? "-") read=\(turnRead) midTurn=\(claudeMidTurn) empty=\(emptyKey ?? "-")" }
            var out = ["prompt=\(t.promptId.prefix(8)) finished=\(t.finished) ended=\(t.endedAt.map { "\($0)" } ?? "-") compared=\(t.compared) undone=\(undone?.count ?? 0) midTurn=\(claudeMidTurn) status=\(context.session?.status.rawValue ?? "-") undo=\(undoBlockedReason ?? "on") header=\(header.subtitle ?? "-") empty=\(emptyKey ?? "-")"]
            for e in t.entries {
                let s = turnStates[e.path]
                out.append("  \(TurnChanges.display(e.path, root: displayRoot)) created=\(e.created) exists=\(s?.exists ?? false) +\(s?.added ?? 0) -\(s?.removed ?? 0) unchanged=\(s?.unchanged ?? false) backupMissing=\(s?.backupMissing ?? false) group=\(e.group) note=\(e.note ?? "-") lost=\(e.lost ?? "-") doubt=\(e.doubt ?? "-")")
            }
            out += t.said.map { "  note: " + $0 }
            return out.joined(separator: "\n")
        case "undo":
            guard undoBlockedReason == nil else { return "blocked: \(undoBlockedReason ?? "")" }
            undoTurn(); return "ok"
        case "put-back":
            guard undone != nil, undoBlockedReason == nil else { return "error: nothing to put back" }
            putBack(); return "ok"
        case "undo-dialog":
            // undo-dialog [toggle <n> | confirm | cancel]
            guard let d = view.subviews.compactMap({ $0 as? TurnUndoDialog }).last else { return "no dialog" }
            if arg == "toggle", a.count > 2, let n = Int(a[2]) { return d.debugToggle(n) ? d.debugText : "error: no such row" }
            if arg == "confirm" || arg == "cancel" { d.debugPress(confirm: arg == "confirm"); return "ok" }
            return d.debugText
        case "select":
            let sec: Section = ["conflicts": .conflicts, "staged": .staged, "base": .base, "turn": .turn, "also": .turnAlso][arg] ?? .unstaged
            let path = a.count > 2 ? a[2] : ""
            guard let f = files.first(where: { $0.section == sec && $0.path == path }) else { return "error: no such file" }
            select(key: f.key); return "ok"
        case "hunk":
            guard let action = Git.HunkAction(rawValue: arg), a.count > 2, let n = Int(a[2]) else { return "error: hunk <stage|unstage|discard> <n>" }
            hunkAction(action, hunk: n); return "ok"
        case "file":
            guard let action = Git.HunkAction(rawValue: arg) else { return "error: file <stage|unstage|discard>" }
            fileAction(action); return "ok"
        case "all":
            sectionAction(arg == "unstage" ? .staged : .unstaged); return "ok"
        case "dialog":
            guard let d = DiffDebug.dialog(in: view) else { return "no dialog" }
            if arg.isEmpty { return DiffDebug.describe(d) }
            if arg == "cancel" { return DiffDebug.press("Cancel", in: d) ? "ok" : "error" }
            let title = DiffDebug.buttonTitles(in: d).last ?? ""
            return DiffDebug.press(title, in: d) ? "ok: \(title)" : "error"
        case "ask":
            askClaude(paths: arg.isEmpty ? conflictPaths : [arg]); return canAsk ? "ok" : "error: not a Claude session"
        case "more":
            canvas.showMore(); return canvas.debugBars
        case "snap":
            // The diff pane alone, rendered with cacheDisplay (layout checks in tests).
            let target: NSView = arg == "canvas" ? canvas : diffHost
            guard let rep = target.bitmapImageRepForCachingDisplay(in: target.bounds), a.count > 2 else { return "error" }
            target.cacheDisplay(in: target.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: a[2]))
            return "ok"
        case "geom":
            return "host=\(diffHost.frame) card=\(diffBox.frame) hidden=\(diffBox.isHidden) scroll=\(diffScroll.frame) clip=\(diffScroll.contentView.bounds) canvas=\(canvas.frame) vis=\(canvas.visibleRect) alpha=\(diffHost.alphaValue)/\(diffHost.layer?.opacity ?? -1) " + canvas.debugBarFrames
        default:
            return "error: state | rows [n] | mode work|base|turn | turn | undo | put-back | undo-dialog [toggle n|confirm|cancel] | select <section> <path> | hunk <action> <n> | file <action> | all stage|unstage | dialog [confirm|cancel] | ask [path] | more"
        }
    }
}

extension DiffPage: SidePanelFocusable {
    func focusPrimary() -> Bool {
        guard let w = list.window, list.numberOfRows > 0 else { return false }
        return w.makeFirstResponder(list)
    }
}

extension DiffPage: NSTableViewDataSource, NSTableViewDelegate, NSSplitViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < rows.count else { return nil }
        switch rows[row] {
        case .header(let s, let n):
            let id = NSUserInterfaceItemIdentifier("diffSection")
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? DiffSectionCell) ?? {
                let c = DiffSectionCell()
                c.identifier = id
                return c
            }()
            cell.configure(title: "\(s.title) · \(n)", action: sectionButton(s))
            return cell
        case .file(let f):
            let id = NSUserInterfaceItemIdentifier("diffFile")
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? DiffFileRow) ?? {
                let c = DiffFileRow()
                c.identifier = id
                return c
            }()
            cell.reused()
            cell.configure(f, touched: mode != .turn && isTouched(f.path), scaleMax: scaleMax)
            return cell
        case .note(let t):
            let id = NSUserInterfaceItemIdentifier("diffNote")
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? DiffNoteCell) ?? {
                let c = DiffNoteCell()
                c.identifier = id
                return c
            }()
            cell.text = t
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        row < rows.count ? height(of: rows[row]) : DT.Size.row
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { row < rows.count && rows[row].file != nil }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { MListRowView() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let r = list.selectedRow
        guard !stale, r >= 0, r < rows.count, let f = rows[r].file, f.key != selectedKey else { return }
        select(key: f.key)
        if OpenRouter.isQuickLookOpen, let url = selectedFileURL() { OpenRouter.quickLookFollow([url]) }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(proposedMinimumPosition, DT.Size.row + DT.Space.s16)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(proposedMaximumPosition, splitView.bounds.height - DT.Size.row * 2 - DT.Space.s16)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // A drag carries the divider index; placeSplit's own moves don't count.
        if !placingSplit, splitPlaced, notification.userInfo?["NSSplitViewDividerIndex"] != nil { dividerByUser = true }
        if !splitPlaced { placeSplit() }
        // A note wraps to the list's width; the rows follow at once, not animated behind the drag.
        let notes = IndexSet(rows.indices.filter { if case .note = rows[$0] { return true } else { return false } })
        if !notes.isEmpty, list.bounds.width != noteWidth, rows.count == list.numberOfRows {
            noteWidth = list.bounds.width
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = TimeInterval.zero
            list.noteHeightOfRows(withIndexesChanged: notes)
            NSAnimationContext.endGrouping()
        }
        listEdge.refresh()
    }
}

/// What a hunk changes, for the discard confirm: the work-tree lines it touches, its counts, the first few
/// added lines (what discarding deletes).
struct HunkSummary {
    var added = 0
    var removed = 0
    private var first = Int.max
    private var last = 0
    var lost: [String] = []

    init(_ raw: Data) {
        var header = true
        var line = 1
        Git.forEachLine(raw) { bytes in
            // (CR LF is one Character, so trim by scalars.)
            let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .newlines)
            if header {
                header = false
                // @@ -a,b +c,d @@: work-tree lines start at c.
                let parts = text.split(separator: " ")
                if parts.count >= 3 { line = parts[2].dropFirst().split(separator: ",").first.flatMap { Int($0) } ?? 1 }
                return
            }
            switch text.first {
            case "+":
                added += 1
                first = min(first, line); last = max(last, line)
                if lost.count < 4 {
                    let t = String(text.dropFirst())
                    lost.append(t.count > 80 ? String(t.prefix(79)) + "…" : t)
                }
                line += 1
            case "-":
                removed += 1
                first = min(first, max(1, line)); last = max(last, max(1, line))
            case "\\":
                break
            default:
                line += 1
            }
        }
    }

    var single: Bool { first >= last }
    /// "Line 3" or "Lines 3–5".
    var place: String { first == .max ? "This change" : single ? "Line \(first)" : "Lines \(first)–\(last)" }
}

// MARK: - Parsing

struct DiffRow: Equatable {
    enum Kind: Equatable { case meta, hunk, context, add, del, note, binary, label, ours, theirs, base }
    var kind: Kind
    var text: String
    var old: Int?
    var new: Int?
    /// The new-file line this row sits at (for opening a deleted line in context).
    var anchor: Int
    /// A hunk header's index in the file's diff (what its buttons act on).
    var hunk: Int? = nil
}

enum DiffParser {
    struct Result {
        var rows: [DiffRow]
    }

    static func parse(_ data: Data, binaryHint: Bool) -> Result {
        let text = String(decoding: data, as: UTF8.self)
        var rows: [DiffRow] = []
        var old = 0, new = 0
        var inHunk = false
        var sawBinary = false
        var hunks = 0
        text.enumerateLines { raw, _ in
            var line = raw.contains("\t") ? raw.replacingOccurrences(of: "\t", with: "    ") : raw
            if line.hasSuffix("\r") { line.removeLast() }   // CRLF files: the CR isn't drawn
            if line.hasPrefix("@@") {
                inHunk = true
                // @@ -a,b +c,d @@ context
                let scanner = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
                if scanner.count >= 3 {
                    old = Int(scanner[1].dropFirst().split(separator: ",").first ?? "") ?? 0
                    new = Int(scanner[2].dropFirst().split(separator: ",").first ?? "") ?? 0
                }
                rows.append(DiffRow(kind: .hunk, text: line, old: nil, new: nil, anchor: max(1, new), hunk: hunks))
                hunks += 1
                return
            }
            if line.hasPrefix("diff --git ") {
                inHunk = false
                return
            }
            if !inHunk {
                if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") {
                    sawBinary = true
                    rows.append(DiffRow(kind: .binary, text: "Binary file changed", old: nil, new: nil, anchor: 1))
                } else if line.hasPrefix("new file") || line.hasPrefix("deleted file") || line.hasPrefix("rename from")
                            || line.hasPrefix("rename to") || line.hasPrefix("old mode") || line.hasPrefix("new mode")
                            || line.hasPrefix("similarity index") || line.hasPrefix("copy from") || line.hasPrefix("copy to") {
                    rows.append(DiffRow(kind: .meta, text: line, old: nil, new: nil, anchor: 1))
                }
                return
            }
            guard let first = line.first else {
                // A blank context line some tools emit without the leading space.
                rows.append(DiffRow(kind: .context, text: "", old: old, new: new, anchor: new))
                old += 1; new += 1
                return
            }
            switch first {
            case "+":
                rows.append(DiffRow(kind: .add, text: String(line.dropFirst()), old: nil, new: new, anchor: new))
                new += 1
            case "-":
                rows.append(DiffRow(kind: .del, text: String(line.dropFirst()), old: old, new: nil, anchor: max(1, new)))
                old += 1
            case " ":
                rows.append(DiffRow(kind: .context, text: String(line.dropFirst()), old: old, new: new, anchor: new))
                old += 1; new += 1
            case "\\":
                rows.append(DiffRow(kind: .note, text: String(line.dropFirst(2)), old: nil, new: nil, anchor: max(1, new - 1)))
            default:
                break
            }
        }
        if binaryHint && !sawBinary && !rows.contains(where: { $0.kind == .add || $0.kind == .del }) {
            rows.append(DiffRow(kind: .binary, text: "Binary file changed", old: nil, new: nil, anchor: 1))
        }
        if rows.isEmpty {
            rows.append(DiffRow(kind: .meta, text: "No textual changes (mode or whitespace only).", old: nil, new: nil, anchor: 1))
        }
        return Result(rows: rows)
    }
}


// MARK: - Views

/// The changed-files list: right-click asks the page for its menu.
final class DiffList: NSTableView {
    var onContextMenu: ((Int) -> Void)?
    var onKey: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let r = row(at: convert(event.locationInWindow, from: nil))
        if r >= 0 { onContextMenu?(r) }
        return nil
    }

    override func drawBackground(inClipRect clipRect: NSRect) {}
}

/// A section of the file list: "Staged · 2" with its one action (Stage all, Unstage all, Ask Claude, Undo turn).
final class DiffSectionCell: NSView {
    struct Action {
        var title: String
        var enabled = true
        var tip: String? = nil
        var run: () -> Void
    }
    private let header = MSectionHeader("")
    private var actionTitle: String?

    init() {
        super.init(frame: .zero)
        header.frame = bounds
        header.autoresizingMask = [.width, .height]
        addSubview(header)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, action: Action?) {
        if header.title != title { header.title = title }
        guard let action else { header.accessory = nil; actionTitle = nil; return }
        let b: MButton
        if actionTitle == action.title, let old = header.accessory as? MButton { b = old; b.onClick = action.run }
        else {
            actionTitle = action.title
            b = MButton(action.title, style: .ghost, action: action.run)
            header.accessory = b
        }
        b.isEnabled = action.enabled
        b.toolTip = action.tip
    }
}

/// A muted line under the files saying what they don't cover (This turn).
final class DiffNoteCell: NSView {
    var text = "" { didSet { if text != oldValue { needsDisplay = true; toolTip = text } } }
    private static var font: NSFont { DT.font(.footnote) }

    /// Tall enough for the text at this width, 4 above and below.
    static func height(_ text: String, width: CGFloat) -> CGFloat {
        let w = max(DT.Size.row * 3, width - DT.Space.s8 * 2)
        let r = (text as NSString).boundingRect(with: NSSize(width: w, height: .greatestFiniteMagnitude),
                                                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return ceil(r.height) + DT.Space.s8
    }

    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        (text as NSString).draw(with: bounds.insetBy(dx: DT.Space.s8, dy: DT.Space.s4), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                attributes: [.font: Self.font, .foregroundColor: DT.muted])
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { text }
}

/// One changed file: git badge in the leading slot, name and folder (or "← old name"), Claude's dot and the
/// +/− stat with its bar on the right.
final class DiffFileRow: MListCell {
    private let badge = MGitBadge()
    private let touchedDot = MStatusDot(.color(DT.accent))
    private let stat = MDiffStat()

    override init() {
        super.init()
        leading = .view(badge)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ item: DiffPage.FileItem, touched: Bool, scaleMax: Int) {
        badge.kind = item.kind
        let name = (item.path as NSString).lastPathComponent
        if title != name { title = name }
        let dir = (item.path as NSString).deletingLastPathComponent
        subtitle = item.origPath.map { "← " + $0 } ?? (dir.isEmpty ? nil : dir)
        titleColor = item.kind == .deleted ? DT.danger : nil
        toolTip = item.origPath.map { "\($0) → \(item.path)" } ?? item.path
        if item.section == .conflicts { stat.set(added: 0, removed: 0, scaleMax: 0, note: Git.conflictLabel(xy: item.xy)) }
        else if let s = item.stat { stat.set(added: 0, removed: 0, scaleMax: 0, note: s) }
        else if item.binary { stat.set(added: 0, removed: 0, scaleMax: 0, note: "binary") }
        else if item.untracked { stat.set(added: 0, removed: 0, scaleMax: 0, note: "new") }
        else { stat.set(added: item.added ?? 0, removed: item.removed ?? 0, scaleMax: scaleMax) }
        setAccessories(touched ? [touchedDot, stat] : [stat])
    }
}

/// The bar over the diff card: the file's path, where it stands (staged, conflict…) and its whole-file buttons,
/// right-aligned 8 apart.
final class DiffFileBar: NSView {
    private let titleLabel = label("", DT.font(.footnote, .semibold), DT.text)
    private let noteLabel = label("", DT.font(.footnote), DT.muted)
    private var buttons: [MButton] = []
    private(set) var isEmpty = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        for l in [titleLabel, noteLabel] {
            l.lineBreakMode = .byTruncatingMiddle
            l.cell?.truncatesLastVisibleLine = true
            addSubview(l)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func configure(title: String?, note: String?, buttons specs: [(String, MButton.Style, String?, () -> Void)]) {
        isEmpty = title == nil
        titleLabel.stringValue = title ?? ""
        titleLabel.toolTip = title
        noteLabel.stringValue = note ?? ""
        let same = specs.count == buttons.count && zip(specs, buttons).allSatisfy { $0.0 == $1.title }
        if same {
            for (s, b) in zip(specs, buttons) { b.onClick = s.3 }
        } else {
            buttons.forEach { $0.removeFromSuperview() }
            buttons = specs.map { MButton($0.0, style: $0.1, symbol: $0.2, action: $0.3) }
            buttons.forEach { addSubview($0) }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var x = bounds.width
        for b in buttons.reversed() {
            let s = b.intrinsicContentSize
            x -= s.width
            b.frame = NSRect(x: x, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
            x -= DT.Space.s8
        }
        let textX = DT.Space.s8
        let avail = max(0, x - textX)
        // The path first; the note takes what's left.
        let titleW = min(ceil(MDraw.size(titleLabel.stringValue, titleLabel.font ?? DT.font(.footnote)).width) + DT.Space.s4, avail)
        let noteW = min(ceil(MDraw.size(noteLabel.stringValue, noteLabel.font ?? DT.font(.footnote)).width) + DT.Space.s4, max(0, avail - titleW - DT.Space.s8))
        let th = titleLabel.intrinsicContentSize.height
        titleLabel.frame = NSRect(x: textX, y: ((bounds.height - th) / 2).rounded(), width: titleW, height: th)
        noteLabel.frame = NSRect(x: textX + titleW + DT.Space.s8, y: ((bounds.height - th) / 2).rounded(), width: noteW, height: th)
    }

    var debugText: String { isEmpty ? "-" : "\(titleLabel.stringValue) (\(noteLabel.stringValue)) [" + buttons.map(\.title).joined(separator: ", ") + "]" }
}

/// The file list / diff card splitter: draggable, but drawn as an 8 pt gap, not the system's 1 pt line (which
/// ran straight across the top of the card, above its rounded corners).
final class DiffSplitView: NSSplitView {
    override var dividerColor: NSColor { .clear }
    override var dividerThickness: CGFloat { DT.Space.s8 }
}

/// The unified diff: rows drawn only where dirty. Gutter: old and new line numbers. Hunk headers that have
/// actions are a row tall (32) and carry their buttons, pinned to the visible right edge; the buttons are pooled
/// and placed only for the hunks on screen.
final class DiffCanvas: NSView, MHoverAware {
    static let cap = 3000

    struct HunkButton { var title: String; var symbol: String; var action: Git.HunkAction }

    var onOpenLine: ((Int?) -> Void)?
    var onHunkAction: ((Git.HunkAction, Int) -> Void)?
    /// The buttons every hunk header gets (none: read-only).
    var hunkActions: [HunkButton] = [] {
        didSet {
            guard hunkActions.map(\.title) != oldValue.map(\.title) else { return }
            pool.forEach { $0.removeFromSuperview() }
            pool = []
        }
    }
    private var all: [DiffRow] = []
    private var rows: [DiffRow] = []
    private var truncated: Bool { rows.count < all.count }
    /// Each row's top (one more entry: the end).
    private var ys: [CGFloat] = [0]
    private var pool: [HunkBar] = []
    private lazy var showMoreButton = MButton("Show more", style: .ghost) { [weak self] in self?.showMore() }

    private let font = DT.font(.mono)
    private let numFont = DT.font(.monoCaption)
    private lazy var lineH: CGFloat = max(DT.Space.s16, PanelUI.lineHeight(font)) + DT.Space.s4
    private lazy var charW: CGFloat = ("0" as NSString).size(withAttributes: [.font: font]).width
    private lazy var numCharW: CGFloat = ("0" as NSString).size(withAttributes: [.font: numFont]).width
    private var numW: CGFloat = DT.Space.s32
    private var gutterW: CGFloat { numW * 2 + DT.Space.s8 }
    /// The first row sits flush with the card's top edge (no gap above the band); a little room under the last.
    private let topPad: CGFloat = 0
    /// Under the last line; while lines scroll sideways, room for the horizontal knob (MScroll.reserve).
    private var bottomPad: CGFloat { scrollsSideways ? max(DT.Space.s4, MScroll.reserve) : DT.Space.s4 }
    private var scrollsSideways = false
    private var footerH: CGFloat { truncated ? DT.Size.control + DT.Space.s16 : 0 }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    func setRows(_ r: [DiffRow], total: Int) {
        all = r
        rows = r.count > Self.cap ? Array(r.prefix(Self.cap)) : r
        relayout()
    }

    /// The next 3,000 lines of a long diff.
    func showMore() {
        guard truncated else { return }
        rows = Array(all.prefix(rows.count + Self.cap))
        relayout()
    }

    private var hasNumbers = false

    /// The row whose number cell is under the pointer: the gutter is a click (opens the file at that line), so it
    /// shows the hover wash and inks the numbers like any other control (SW-18). Only rows with a number click.
    private var hoverRow: Int? {
        didSet {
            guard hoverRow != oldValue else { return }
            for r in [oldValue, hoverRow].compactMap({ $0 }) where r < rows.count {
                setNeedsDisplay(NSRect(x: 0, y: topPad + ys[r], width: gutterW, height: ys[r + 1] - ys[r]))
            }
        }
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }

    private func numberedRow(at p: NSPoint) -> Int? {
        guard p.x >= 0, p.x < gutterW, !rows.isEmpty, p.y >= topPad, p.y < topPad + (ys.last ?? 0) else { return nil }
        let i = row(atY: p.y)
        return rows[i].old != nil || rows[i].new != nil ? i : nil
    }

    func pointerIs(at p: NSPoint?) { hoverRow = p.flatMap { numberedRow(at: $0) } }

    private func height(_ r: DiffRow) -> CGFloat { r.kind == .hunk && r.hunk != nil && !hunkActions.isEmpty ? DT.Size.row : lineH }

    /// The height the rows need (what the card around the canvas should be), 0 with nothing to show.
    var contentHeight: CGFloat { rows.isEmpty ? 0 : topPad + bottomPad + (ys.last ?? 0) + footerH }
    var onContentHeightChange: (() -> Void)?

    /// The row at a y in the canvas (clamped to the rows).
    private func row(atY y: CGFloat) -> Int {
        var lo = 0, hi = rows.count - 1
        let t = y - topPad
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if ys[mid] <= t { lo = mid } else { hi = mid - 1 }
        }
        return max(0, lo)
    }

    private func relayout() {
        hoverRow = nil
        hasNumbers = rows.contains { $0.old != nil || $0.new != nil }
        let maxNum = rows.reduce(0) { max($0, $1.old ?? 0, $1.new ?? 0) }
        numW = CGFloat(max(3, String(maxNum).count)) * numCharW + DT.Space.s12
        var y: CGFloat = 0
        ys = [0]
        ys.reserveCapacity(rows.count + 1)
        for r in rows { y += height(r); ys.append(y) }
        let maxChars = rows.reduce(0) { max($0, min($1.text.utf16.count, 2000)) }
        let contentW = gutterW + DT.Space.s16 + CGFloat(maxChars) * charW + DT.Space.s24
        let visibleW = enclosingScrollView?.contentSize.width ?? frame.width
        let visibleH = enclosingScrollView?.contentSize.height ?? 0
        scrollsSideways = contentW > visibleW + 0.5
        let h = topPad + bottomPad + y + footerH
        setFrameSize(NSSize(width: max(visibleW, contentW), height: max(h, visibleH)))
        if truncated {
            showMoreButton.title = "Show more · \((all.count - rows.count).formatted()) lines left"
            if showMoreButton.superview == nil { addSubview(showMoreButton) }
            let s = showMoreButton.intrinsicContentSize
            showMoreButton.frame = NSRect(x: gutterW + DT.Space.s8, y: topPad + y + DT.Space.s8, width: s.width, height: s.height)
        } else {
            showMoreButton.removeFromSuperview()
        }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        placeHunkBars()
        onContentHeightChange?()
    }

    /// Puts a button bar on each hunk header in view, at the visible right edge.
    func placeHunkBars() {
        var used = 0
        if !hunkActions.isEmpty, !rows.isEmpty {
            let vis = visibleRect
            let first = row(atY: vis.minY), last = row(atY: vis.maxY)
            if first <= last {
                for i in first...last {
                    guard rows[i].kind == .hunk, let h = rows[i].hunk else { continue }
                    let bar: HunkBar
                    if used < pool.count { bar = pool[used] } else {
                        bar = HunkBar(hunkActions) { [weak self] action, hunk in self?.onHunkAction?(action, hunk) }
                        pool.append(bar)
                        addSubview(bar)
                    }
                    used += 1
                    bar.hunk = h
                    let s = bar.size
                    let rowH = ys[i + 1] - ys[i]
                    // MScroll.reserve from the visible edge: the bar ends clear of the knob's track.
                    bar.frame = NSRect(x: max(gutterW, vis.maxX - MScroll.reserve - s.width), y: topPad + ys[i] + ((rowH - s.height) / 2).rounded(),
                                       width: s.width, height: s.height)
                    bar.isHidden = false
                }
            }
        }
        for j in used..<pool.count { pool[j].isHidden = true }
    }

    override func viewDidEndLiveResize() { super.viewDidEndLiveResize(); relayout() }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        relayout()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !rows.isEmpty else { return }
        let first = row(atY: dirtyRect.minY)
        let last = row(atY: dirtyRect.maxY)
        guard first <= last else { return }
        let width = bounds.width
        let codeX = gutterW + DT.Space.s16
        // Everything below is clipped to the card's rounded interior (the card radius inside its 1 pt border),
        // in the visible window, so washes follow the corners instead of poking past them.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let inner = DT.Radius.concentric(DT.Radius.card, inset: DT.Space.hairline)
        MDraw.rounded(visibleRect.intersection(bounds), inner).addClip()
        let textH = PanelUI.lineHeight(font)
        let numH = PanelUI.lineHeight(numFont)
        let textAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: DT.text]
        let mutedAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: DT.muted]
        let numAttrs: [NSAttributedString.Key: Any] = [.font: numFont, .foregroundColor: DT.muted]

        for i in first...last {
            let y = topPad + ys[i]
            let h = ys[i + 1] - ys[i]
            let rowRect = NSRect(x: 0, y: y, width: width, height: h)
            let gutter = NSRect(x: 0, y: y, width: gutterW, height: h)
            let row = rows[i]
            let ty = y + (h - textH) / 2
            // The gutter rule runs only beside rows that have a gutter: note, label, meta and binary rows span the
            // card and would be cut in two by it (SW-8). Hunk headers hide it under their fill. The first and last
            // rows carry it through the card's top and bottom padding.
            if hasNumbers {
                switch row.kind {
                case .meta, .binary, .note, .label, .hunk: break
                default:
                    let top = i == 0 ? 0 : y, bottom = i == rows.count - 1 ? bounds.height : y + h
                    DT.line.setFill()
                    NSRect(x: gutterW, y: top, width: DT.Space.hairline, height: bottom - top).fill()
                }
            }
            switch row.kind {
            case .add, .ours:
                DT.okWash.setFill(); rowRect.fill()
                DT.wash.setFill(); gutter.fill(using: .sourceOver)
            case .del:
                DT.dangerWash.setFill(); rowRect.fill()
                DT.wash.setFill(); gutter.fill(using: .sourceOver)
            case .theirs:
                DT.workingWash.setFill(); rowRect.fill()
                DT.wash.setFill(); gutter.fill(using: .sourceOver)
            case .base:
                DT.wash.setFill(); rowRect.fill()
            case .hunk:
                DT.raised.setFill(); rowRect.fill()
            default:
                break
            }
            let ny = y + (h - numH) / 2
            var nums = numAttrs
            if hoverRow == i {
                DT.hover.setFill()
                gutter.fill(using: .sourceOver)
                nums[.foregroundColor] = DT.text
            }
            if let o = row.old { drawNum(o, x: 0, y: ny, attrs: nums) }
            if let n = row.new { drawNum(n, x: numW, y: ny, attrs: nums) }
            switch row.kind {
            case .add, .del:
                let sign = NSAttributedString(string: row.kind == .add ? "+" : "−", attributes: [.font: font, .foregroundColor: row.kind == .add ? DT.ok : DT.danger])
                sign.draw(at: NSPoint(x: gutterW + DT.Space.s4, y: ty))
                NSAttributedString(string: clip(row.text), attributes: textAttrs).draw(at: NSPoint(x: codeX, y: ty))
            case .context, .ours, .theirs, .base:
                NSAttributedString(string: clip(row.text), attributes: textAttrs).draw(at: NSPoint(x: codeX, y: ty))
            case .hunk, .note:
                NSAttributedString(string: clip(row.text), attributes: mutedAttrs).draw(at: NSPoint(x: row.kind == .hunk ? DT.Space.s8 : codeX, y: ty))
            case .label:
                MDraw.text(row.text, in: NSRect(x: codeX, y: y, width: max(0, width - codeX - DT.Space.s8), height: h), font: DT.font(.footnote, .semibold), color: DT.muted)
            case .meta:
                MDraw.text(row.text, in: NSRect(x: DT.Space.s8, y: y, width: width - DT.Space.s16, height: h), font: DT.font(.footnote), color: DT.muted)
            case .binary:
                MDraw.text(row.text, in: NSRect(x: DT.Space.s8, y: y, width: width - DT.Space.s16, height: h), font: DT.font(.body, .medium), color: DT.text)
            }
        }
    }

    private func clip(_ s: String) -> String { s.utf16.count > 2000 ? String(s.prefix(2000)) + "…" : s }

    private func drawNum(_ n: Int, x: CGFloat, y: CGFloat, attrs: [NSAttributedString.Key: Any]) {
        let s = NSAttributedString(string: String(n), attributes: attrs)
        let w = s.size().width
        s.draw(at: NSPoint(x: x + numW - DT.Space.s4 - w, y: y))
    }

    override func resetCursorRects() {
        // The pointing hand only over number cells that click (rows with a line number), not note or meta rows.
        guard !rows.isEmpty else { return }
        let visible = visibleRect
        for i in row(atY: visible.minY)...row(atY: visible.maxY) where rows[i].old != nil || rows[i].new != nil {
            addCursorRect(NSRect(x: 0, y: topPad + ys[i], width: gutterW, height: ys[i + 1] - ys[i]), cursor: .pointingHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let hit = numberedRow(at: p) else { super.mouseDown(with: event); return }
        let row = rows[hit]
        // The old column of a deleted line still opens the current file where that line used to be.
        let line = row.new ?? row.anchor
        onOpenLine?(max(1, line))
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    var debugBars: String {
        let shown = pool.filter { !$0.isHidden }
        return "rows=\(rows.count)/\(all.count) bars=\(shown.count)[" + shown.map { String($0.hunk) }.joined(separator: ",") + "]"
    }

    var debugBarFrames: String { pool.filter { !$0.isHidden }.map { "\($0.hunk):\($0.frame)" }.joined(separator: " ") }

    func debugRows(limit: Int) -> String {
        rows.prefix(limit).map { r in
            let n = [r.old.map(String.init) ?? "", r.new.map(String.init) ?? ""].joined(separator: ":")
            return "\(r.kind) \(n) \(r.hunk.map { "h\($0) " } ?? "")\(r.text)"
        }.joined(separator: "\n")
    }
}

/// One hunk header's buttons (Stage + Discard, or Unstage), on the header's own fill so long header text
/// runs under them cleanly.
private final class HunkBar: NSView {
    var hunk = 0
    private(set) var size = NSSize.zero

    init(_ specs: [DiffCanvas.HunkButton], onAction: @escaping (Git.HunkAction, Int) -> Void) {
        var made: [MButton] = []
        super.init(frame: .zero)
        for s in specs {
            let b = MButton(s.title, style: .ghost, symbol: s.symbol)
            b.onClick = { [weak self] in guard let self else { return }; onAction(s.action, self.hunk) }
            made.append(b)
            addSubview(b)
        }
        var x: CGFloat = 0
        for b in made {
            let sz = b.intrinsicContentSize
            b.frame = NSRect(x: x, y: 0, width: sz.width, height: sz.height)
            x += sz.width + DT.Space.s4
        }
        size = NSSize(width: max(0, x - DT.Space.s4), height: DT.Size.control)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    // Views don't clip on macOS 14+: the dirty rect can reach past the bar, so fill only the bar.
    override func draw(_ dirtyRect: NSRect) { DT.raised.setFill(); dirtyRect.intersection(bounds).fill() }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

/// The split's lower pane: the file bar, then the diff card at the height of its content (at most the pane), so
/// no gutter line or card fill runs on below the last hunk.
private final class DiffHostView: NSView {
    weak var card: MCard?
    weak var canvas: DiffCanvas?
    weak var bar: DiffFileBar?
    /// The knob's band along the right, so the bar and the card end on the panel's one right edge.
    private let trailing = SidePanel.trailingInset
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        guard let card, let canvas else { return }
        var top: CGFloat = 0
        if let bar {
            bar.isHidden = bar.isEmpty
            if !bar.isEmpty {
                bar.frame = NSRect(x: 0, y: 0, width: max(0, bounds.width - trailing), height: DT.Size.row)
                top = DT.Size.row + DT.Space.s4
            }
        }
        let h = min(max(0, bounds.height - top), ceil(canvas.contentHeight) + DT.Space.hairline * 2)
        card.isHidden = canvas.contentHeight == 0
        card.frame = NSRect(x: 0, y: top, width: max(0, bounds.width - trailing), height: h)
    }
}
