import AppKit

// R3: the Files page of the side panel. A lazily loaded project tree with git status badges and the files
// Claude touched this session (spec 9a), built from the shared components (DESIGN §7.9): MPaneHeader with a
// branch MChip, MSearchField, a "Touched by Claude" MToggleButton, 32 pt MRow rows, MGitBadge, MEmptyState.
//
// Project root: the git top level of the session folder, else the folder itself. Folders are listed only
// when expanded (one readdir each, no stat per file); git ignore rules come from one `git status
// --porcelain=v2 -z --ignored=matching` run, which reports ignored folders like node_modules without
// descending into them, so they show collapsed and dimmed and are never scanned. Badges come from the
// same run.
//
// Search (spec 9b.2): `git ls-files` (or a bounded walk outside git) is read once per root, off the main
// thread, into a FileIndex: one packed lowercase buffer with a character mask per path. Each keystroke
// scores it on the main thread in about a millisecond for 50k files (narrowing to the previous matches
// while the query grows), so results show in the same frame. The index is refreshed in the background
// only after the tree changed, and the old one keeps answering meanwhile.
//
// Reveal: `FilesPage.reveal(path:from:)` shows the Files page and selects a file in the tree (Preview's
// "Reveal in Files"); the header's Reveal button selects the file Preview shows (`noteActiveFile`), else
// the file Claude touched last.
//
// No flash (spec 9b.7): changing the root keeps the old tree on screen until the new root's listing is in
// (resolving the git root and reading the folder happen in one background hop), and a root seen before comes
// from memory at once: its listing, git status (badges, branch chip, changed count), expanded folders and
// Claude's touched files, all updated in place by the first refresh. The skeleton shows only when nothing
// is known and it takes past 150 ms; the "Touched by Claude" count shows a dash until the transcript is read.
//
// Cost (spec 6a): nothing runs while the page is hidden: no FSEvents, no git, no transcript reads. While
// shown, one recursive FSEvents stream on the root (and the git dir when it lives elsewhere) re-lists only
// folders that are expanded and changed, and re-runs `git status` at most once a second. Changes inside
// unexpanded ignored folders (.build, node_modules) are dropped before they cost anything.
//
// Two looks (Look.swift): everything above is the same in both. The new one draws the page with FilesSheet and the
// marks with FileMarks (FilesSheet.swift), counts changed lines after each git status, and opens the folders with
// changed files the first time a project is shown.
//
// "Show Diff" hands over to the Diff page through `DiffPage.show(file:from:)` (see GitDiff.swift).

/// Test hooks for debug instances (no effect unless set):
/// LUAR_FILES_EXPAND="src,src/utils" expands those folders once the tree loads; LUAR_FILES_FILTER=<text>
/// fills the filter; LUAR_FILES_TOUCHED=1 turns "Touched by Claude" on; LUAR_FILES_TRANSCRIPT=<jsonl>
/// stands in for the session's transcript when the tab has none (plain shell tabs);
/// LUAR_FILES_REVEAL=<path> reveals that file once the tree loads; LUAR_FILES_BENCH=<out.txt> times the
/// index, searches, typing and folder listing and writes the numbers there; LUAR_FILES_NOGIT=1 behaves as
/// if git weren't installed; LUAR_DIFF_FILE=<path> preselects a file in the Diff page.
enum FilesDebug {
    private static let env = ProcessInfo.processInfo.environment
    static let expand: [String] = env["LUAR_FILES_EXPAND"].map { $0.split(separator: ",").map(String.init) } ?? []
    static let filter = env["LUAR_FILES_FILTER"]
    static let touched = env["LUAR_FILES_TOUCHED"] == "1"
    static let transcript = env["LUAR_FILES_TRANSCRIPT"]
    static let reveal = env["LUAR_FILES_REVEAL"]
    static let bench = env["LUAR_FILES_BENCH"]
    static let diffFile = env["LUAR_DIFF_FILE"]
}

/// One row in the tree (or in the flat filter results).
final class FileNode {
    let name: String
    /// Path relative to the project root ("" for the root).
    let rel: String
    let isDir: Bool
    weak var parent: FileNode?
    /// nil until the folder is expanded.
    var children: [FileNode]?
    var ignored = false
    /// Deleted in git and gone from disk: shown in red with its "D" badge so the deletion stays visible.
    var phantom = false
    /// A flat filter result: shows its folder after the name.
    var flat = false

    init(name: String, rel: String, isDir: Bool, parent: FileNode?) {
        self.name = name
        self.rel = rel
        self.isDir = isDir
        self.parent = parent
    }
}

@MainActor
final class FilesPage: NSObject, SidePanelPage {
    let pageId = "files"
    let title = "Files"
    let symbolName = "folder"
    let view: NSView

    // MARK: Reveal hooks (for Preview and the integrator)

    /// The file the Preview page shows. Preview calls `noteActiveFile` whenever it shows a file; the
    /// header's Reveal button selects it.
    private(set) static var activeFile: String?
    static func noteActiveFile(_ url: URL?) { activeFile = url?.standardizedFileURL.path }

    /// A file to select the next time a Files page has its tree (consumed once).
    private static var revealRequest: String?

    /// Shows the Files page in the side panel hosting `view` and selects `path` (absolute) in the tree,
    /// expanding its folders and clearing any filter. Preview's "Reveal in Files" calls this.
    static func reveal(path: String, from view: NSView) {
        noteActiveFile(URL(fileURLWithPath: path))
        guard let panel = PanelUI.sidePanel(for: view) else { revealRequest = path; return }
        if let page = (panel.currentId == "files" ? panel.page("files") : nil) as? FilesPage {
            page.reveal(path: path)
        } else {
            revealRequest = path
            panel.show("files")
        }
    }

    // Views
    private lazy var header = MPaneHeader("Files")
    /// Looks like the title bar's branch chip, so it does what that one does: opens the Diff page (SW-21).
    private lazy var branchChip = MChip("", lead: .symbol("arrow.triangle.branch")) { [weak self] in
        guard let self else { return }
        _ = PanelUI.sidePanel(for: self.view)?.show("diff")
    }
    private lazy var revealButton = MIconButton("scope", label: "Reveal the active file", size: .row) { [weak self] in
        self?.revealActive()
    }
    private let search = MSearchField(placeholder: DT.look("Filter files", "Find a file"))
    /// ⌘F while the Files page is hovered or focused (MainWindow routes it here).
    func focusFilter() { search.focus() }
    private lazy var touchedChip = MToggleButton("Touched by Claude", dot: DT.accent) { [weak self] in
        self?.setTouchedOnly(!(self?.touchedOnly ?? false))
    }
    /// A dash over the chip's count until Claude's transcript has been read: unknown, not 0.
    private lazy var touchedUnknown = TouchedUnknownMark(over: touchedChip)
    /// The new look's page; nil in today's.
    private lazy var sheet: FilesSheet? = Look.paper
        ? FilesSheet(search: search, scroll: scroll, outline: outline, empty: emptyHost,
                     touched: MButton("Touched by Claude", style: .ghost) { [weak self] in self?.setTouchedOnly(!(self?.touchedOnly ?? false)) }) : nil
    /// On paper, in a wide panel: the chosen file beside the tree (FilesWide.swift), shown by Preview's own page.
    private var beside: PreviewPage?
    /// For the checks.
    var fileBeside: PreviewPage? { beside }
    private var isWide: Bool { sheet?.isWide == true }
    /// On paper: the file chosen by hand; what stands beside the tree. A row lit only because it is the first result isn't.
    private var chosenRel: String?
    /// The one chosen among results, to be found in the tree when the search is cleared.
    private var chosenResult: String?
    private let late = PanelLate()
    /// Long enough not to load what the arrow keys only pass.
    private static let pause: TimeInterval = 0.12
    private let outline = FilesOutline()
    private let scroll = NSScrollView()
    private let emptyHost = NSView()
    private var emptyKey: String?

    // Context
    private var context = SidePanelContext(isClaude: false)
    private var visible = false
    private var cwd: String?
    private var repo: Git.Repo?
    private var gitMissing = false
    private(set) var root: String?
    private var resolveToken = 0
    private var pendingReveal: String?

    // Tree
    private var rootNode: FileNode?
    private var loadedDirs: [String: FileNode] = [:]

    /// What the tree looked like per root, so switching sessions and back keeps expanded folders, the
    /// selection and the scroll position (review r5 finding 16). In memory only; at most 32 roots.
    private struct TreeMemory { var expanded: [String]; var selected: String?; var scrollY: CGFloat; var chosen: String? }
    // Static: the page is rebuilt whenever the side panel closes and reopens.
    private static var memory: [String: TreeMemory] = [:]
    private static var memoryOrder: [String] = []
    private var memory: [String: TreeMemory] {
        get { Self.memory }
        set { Self.memory = newValue }
    }
    private var memoryOrder: [String] {
        get { Self.memoryOrder }
        set { Self.memoryOrder = newValue }
    }

    /// What a folder resolved to and showed last time: the repo, whether git was installed, the root's
    /// entries and its last git status. Shown again at once; the first refresh updates it in place.
    private struct Known { var repo: Git.Repo?; var entries: [DirList.Entry]; var status: Git.Status?; var lines: [String: FileLines]? }
    private static var known: [String: Known] = [:]
    private static var knownOrder: [String] = []
    private static let knownLimit = 16

    private static func rememberKnown(_ cwd: String, _ update: (inout Known) -> Void) {
        var k = known[cwd] ?? Known(repo: nil, entries: [], status: nil, lines: nil)
        update(&k)
        known[cwd] = k
        knownOrder.removeAll { $0 == cwd }
        knownOrder.append(cwd)
        while knownOrder.count > knownLimit { known[knownOrder.removeFirst()] = nil }
    }

    // Git state (derived from one status run)
    private var status = Git.Status()
    private var byPath: [String: Git.Entry] = [:]
    private var untrackedDirs = Set<String>()
    private var ignoredDirs = Set<String>()
    private var ignoredFiles = Set<String>()
    private var dirDots: [String: NSColor] = [:]
    /// Status entries below each folder, for the folder dot's tooltip.
    private var dirCounts: [String: Int] = [:]
    private var deletedByParent: [String: [String]] = [:]
    private var deletedDirsByParent: [String: [String]] = [:]
    /// On paper: lines added and removed per changed file; nil until they are counted.
    private var lines: [String: FileLines]?
    /// Per folder: the lines of everything below it, and how many files that is.
    private var dirLines: [String: (lines: FileLines, files: Int)] = [:]
    /// The project is shown for the first time: folders with changed files open by themselves, until the person folds
    /// or picks something.
    private var opensChanged = false
    private lazy var statusRun = Coalescer(interval: 1) { [weak self] done in self?.runStatus(done) ?? done() }

    // Claude
    private let touchedFeed = ClaudeTouchedFeed()
    private var touched: [String: FileChange] = [:]
    private var touchedDirs = Set<String>()

    // Filter
    private var filterText = ""
    private var touchedOnly = false
    private var flatResults: [FileNode]?
    private var index: FileIndex?
    private var indexRoot: String?
    private var indexStale = false
    private var indexLoading = false
    private var session: FileSearch?

    private var watcher: RepoWatcher?

    override init() {
        view = NSView()
        super.init()
        build()
        touchedFeed.onChange = { [weak self] in self?.touchedChanged() }
    }

    // MARK: SidePanelPage

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        beside?.setVisible(v && isWide)   // before another file may be shown in it: this one may only be brought up to date
        if v {
            applyContext()
            startWatching()
        } else {
            stopWatching()
            if Look.paper { rememberTree() }   // the page may be built anew the next time
            late.cancel()
        }
    }

    func setContext(_ c: SidePanelContext) {
        // What was looked for was looked for in the other session.
        let another = Look.paper && context.tabId != nil && c.tabId != context.tabId && !filterText.isEmpty
        context = c
        beside?.setContext(c)
        if another { clearFilter() }
        if visible { applyContext() }
    }

    // MARK: Layout

    private func build() {
        let v = view
        search.onChange = { [weak self] text in
            self?.filterText = text
            self?.refilter()
        }
        search.onSubmit = { [weak self] _ in self?.openFirstResult() }
        let column = NSTableColumn(identifier: .init("name"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.backgroundColor = .clear
        outline.rowHeight = DT.Size.row
        outline.intercellSpacing = .zero
        outline.indentationPerLevel = 0
        outline.style = .plain
        outline.selectionHighlightStyle = .regular
        outline.focusRingType = .none
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.autoresizesOutlineColumn = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.doubleAction = #selector(doubleClicked)
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.setDraggingSourceOperationMask(.copy, forLocal: true)
        outline.onKey = { [weak self] key in self?.handleKey(key) ?? false }
        outline.onContextMenu = { [weak self] row in self?.showMenu(row: row) }

        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        // On paper: the rows end 16 from the paper's edge, clear of the knob, which runs down that margin.
        if Look.paper { MScroll.install(scroll, endInset: DT.Space.s4, reserve: false) } else { MScroll.install(scroll) }
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false

        emptyHost.isHidden = true
        // Layers, so the list and the empty states fade in and rows fade as they come and go (MMotion).
        emptyHost.wantsLayer = true
        scroll.wantsLayer = true

        if let sheet {
            outline.inset = SidePanel.rowInset
            outline.measure = SidePanel.measure + (SidePanel.textInset - SidePanel.rowInset) * 2
            scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: DT.Space.s32, right: 0)
            scroll.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: -DT.Space.s32, right: 0)
            sheet.title.onMenu = { [weak self] in self?.showProjectMenu() }
            sheet.makeFile = { [weak self] in self?.makeBeside() ?? NSView() }
            sheet.onWide = { [weak self] in self?.turned(wide: $0) }
            search.onMove = { [weak self] in self?.moveInResults($0) ?? false }
            sheet.frame = v.bounds
            sheet.autoresizingMask = [.width, .height]
            v.addSubview(sheet)
            return
        }
        touchedChip.count = 0
        touchedUnknown.isHidden = touchedFeed.loaded
        for sub in [header, search, touchedChip, scroll, emptyHost] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        let inset = SidePanel.contentInset
        header.contentInset = inset
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: v.topAnchor),
            header.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: v.trailingAnchor),

            search.topAnchor.constraint(equalTo: header.bottomAnchor, constant: inset),
            search.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: inset),
            touchedChip.leadingAnchor.constraint(equalTo: search.trailingAnchor, constant: inset),
            touchedChip.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -SidePanel.trailingInset),
            touchedChip.centerYAnchor.constraint(equalTo: search.centerYAnchor),

            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: inset),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: inset),
            // To the panel edge less what the knob's band doesn't cover: rows end 12 from the edge, clear of the knob.
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -MScroll.innerTrailing(inset)),
            scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor),

            emptyHost.topAnchor.constraint(equalTo: search.bottomAnchor),
            emptyHost.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            emptyHost.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            emptyHost.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
    }

    // MARK: Context → root

    private var asksTrust = false
    private func applyContext() {
        if !asksTrust {
            asksTrust = true
            GitTrust.observe(self) { [weak self] free in if let self, let c = self.cwd, free.contains(c), self.repo == nil { self.cwd = nil; self.applyContext() } }
        }
        touchedFeed.setTranscript(context.session?.transcriptPath ?? FilesDebug.transcript)
        if visible { touchedFeed.start() }
        let newCwd = context.cwd
        guard newCwd != cwd else { return }
        cwd = newCwd
        resolveToken += 1
        let token = resolveToken
        guard let newCwd else { setRoot(nil, repo: nil); return }
        // Seen before: no hop, the tree (and its badges) is there in this frame.
        if let k = Self.known[newCwd] {
            gitMissing = false
            setRoot(k.repo?.root ?? newCwd, repo: k.repo, entries: k.entries, status: k.status, lines: k.lines)
            return
        }
        // The old tree stays up while git's root is resolved and the new folder is read, in one hop.
        Git.background({ () -> (Git.Repo?, Bool, [DirList.Entry], Bool) in
            let repo = Git.repo(containing: newCwd)
            return (repo, Git.isInstalled, DirList.read(repo?.root ?? newCwd), GitTrust.wait(newCwd) != nil)
        }) { [weak self] result in
            guard let self, self.resolveToken == token else { return }
            self.gitMissing = !result.1
            if result.1, !result.3 { Self.rememberKnown(newCwd) { $0.repo = result.0; $0.entries = result.2 } }
            self.setRoot(result.0?.root ?? newCwd, repo: result.0, entries: result.2, status: nil)
        }
    }

    private func setRoot(_ newRoot: String?, repo newRepo: Git.Repo?, entries: [DirList.Entry]? = nil, status seed: Git.Status? = nil, lines counted: [String: FileLines]? = nil) {
        if newRoot == root, newRepo == repo { return }
        rememberTree()
        stopWatching()
        root = newRoot
        repo = newRepo
        status = seed ?? Git.Status()
        lines = counted
        deriveStatus()
        deriveLines()
        chosenRel = nil; chosenResult = nil
        late.cancel()
        opensChanged = Look.paper && newRoot.map { memory[$0] == nil } == true
        loadedDirs = [:]
        flatResults = nil
        stashed = []
        session = nil
        if indexRoot != newRoot { index = nil; indexRoot = nil; indexStale = false }
        var node: FileNode?
        if let newRoot {
            let n = FileNode(name: (newRoot as NSString).lastPathComponent, rel: "", isDir: true, parent: nil)
            rootNode = n
            node = n
            // Listed already (the hop that resolved the root): the tree is built in this turn. Otherwise the
            // folder is read off the main thread and the list stays empty (a delayed skeleton) meanwhile.
            rootPending = entries == nil
        } else {
            rootNode = nil
            rootPending = false
        }
        touchedChanged(reload: false)
        updateHeader()
        if let node, let entries {
            node.children = list(node, entries: entries)
            loadedDirs[""] = node
            finishRoot()
            if visible { startWatching() }
            return
        }
        if filterText.isEmpty && !touchedOnly { outline.reloadData() } else { refilter() }
        updateEmpty()
        if visible { startWatching() }
        guard let node, let newRoot else { finishRoot(); return }
        Git.background({ DirList.read(newRoot) }) { [weak self] entries in
            guard let self, self.root == newRoot, self.rootNode === node else { return }
            node.children = self.list(node, entries: entries)
            self.loadedDirs[""] = node
            self.rootPending = false
            self.finishRoot()
            if let cwd = self.cwd { Self.rememberKnown(cwd) { $0.repo = newRepo; $0.entries = entries } }
        }
    }

    /// True from `setRoot` until the root folder's listing arrives (only when it wasn't read with the root).
    private var rootPending = false
    private var loadingWork: DispatchWorkItem?
    private var loadingDue = false

    /// The tree is ready (or there is none): show it, then the hooks that need it.
    private func finishRoot() {
        if filterText.isEmpty && !touchedOnly { outline.reloadData() } else { refilter() }
        restoreTree()
        openChanged()
        updateEmpty()
        updateAccessories()
        applyDebugHooks()
        var debugReveal: String?
        if !Self.debugRevealDone, let r = FilesDebug.reveal, let root {
            Self.debugRevealDone = true
            debugReveal = RepoPath.isAbsolute(r) ? r : root + "/" + r
        }
        if let p = pendingReveal ?? Self.revealRequest ?? debugReveal {
            pendingReveal = nil
            Self.revealRequest = nil
            reveal(path: p)
        }
        // While results are listed the first of them is on its way there.
        if chosenRel != nil || flatResults?.isEmpty != false { showChosen() }
    }

    private var debugApplied = false
    private static var debugRevealDone = false
    private func applyDebugHooks() {
        guard !debugApplied, rootNode != nil else { return }
        debugApplied = true
        FilesDebug.expand.forEach(expand)
        if FilesDebug.touched { touchedOnly = true; markTouchedOnly() }
        if let f = FilesDebug.filter { search.stringValue = f; filterText = f }
        if FilesDebug.touched || FilesDebug.filter != nil { refilter() }
        if FilesDebug.bench != nil { loadIndex(force: false) }
    }

    /// Opens a folder and the ones it is in.
    private func expand(_ rel: String) {
        guard var node = rootNode else { return }
        for comp in rel.split(separator: "/") {
            guard let next = children(of: node).first(where: { $0.name == comp && $0.isDir }) else { break }
            if !outline.isItemExpanded(next) { outline.expandItem(next) }
            node = next
        }
    }

    /// On paper: folders that hold changed files start open, up to forty of them, the outer ones first. A folder that is
    /// new itself opens too once its files are counted, when they are few.
    private func openChanged() {
        guard opensChanged, status.ok, flatResults == nil, rootNode?.children != nil else { return }
        var dirs = Set((Array(byPath.keys) + untrackedDirs).flatMap(RepoPath.ancestors))
        if lines != nil {
            opensChanged = false
            dirs.formUnion(untrackedDirs.filter { 1...20 ~= dirLines[$0]?.files ?? 0 })
        }
        func depth(_ s: String) -> Int { s.utf8.reduce(0) { $1 == 47 ? $0 + 1 : $0 } }
        dirs.sorted { (depth($0), $0) < (depth($1), $1) }.prefix(40).forEach(expand)
    }

    // MARK: Watching (only while visible)

    private func startWatching() {
        guard visible, let root, watcher == nil else { return }
        let w = RepoWatcher(root: root, gitDir: repo?.gitDir)
        w.isIgnored = { [weak self] rel in self?.dropEvent(rel) ?? true }
        w.onChange = { [weak self] changed, gitState in self?.fsChanged(changed, gitState: gitState) }
        watcher = w
        w.start()
        // Catch up on anything that happened while hidden.
        relist(Array(loadedDirs.values))
        if index != nil { indexStale = true }
        if repo != nil { statusRun.now() }
        touchedFeed.start()
        // Warm the search index now, off the main thread, so the first keystroke has it.
        if index == nil { loadIndex(force: false) }
    }

    private func stopWatching() {
        watcher?.stop()
        watcher = nil
        statusRun.cancel()
        touchedFeed.stop()
    }

    /// FSEvents inside an ignored folder nobody has expanded are not worth anything.
    private func dropEvent(_ rel: String) -> Bool {
        let parent = (rel as NSString).deletingLastPathComponent
        if loadedDirs[parent] != nil { return false }
        if ignoredDirs.contains(rel) { return false }
        return RepoPath.ancestors(rel).contains { ignoredDirs.contains($0) }
    }

    private func fsChanged(_ changed: Set<String>?, gitState: Bool) {
        guard visible else { return }
        indexStale = true
        // A folder that empties or gets its first file switches between the tree and "Empty folder" (QA A-5).
        defer { updateEmpty() }
        guard let changed else {
            relist(Array(loadedDirs.values))
            if repo != nil { statusRun.poke() }
            return
        }
        var dirs: [FileNode] = []
        var seen = Set<String>()
        for rel in changed {
            let parent = (rel as NSString).deletingLastPathComponent
            for key in [parent, rel] where seen.insert(key).inserted {
                if let n = loadedDirs[key] { dirs.append(n) }
            }
        }
        relist(dirs)
        if repo != nil, gitState || !changed.isEmpty { statusRun.poke() }
    }

    // MARK: Tree loading

    /// Lists a folder (once) and returns its children: folders first, then files, natural order.
    private func children(of node: FileNode) -> [FileNode] {
        if let c = node.children { return c }
        let c = list(node)
        node.children = c
        loadedDirs[node.rel] = node
        return c
    }

    private func list(_ node: FileNode, entries preRead: [DirList.Entry]? = nil) -> [FileNode] {
        guard let root else { return [] }
        let dirPath = node.rel.isEmpty ? root : root + "/" + node.rel
        let entries = preRead ?? DirList.read(dirPath)
        var existing: [String: FileNode] = [:]
        for c in node.children ?? [] { existing[c.name] = c }
        var out: [FileNode] = []
        out.reserveCapacity(entries.count)
        var present = Set<String>()
        for e in entries {
            present.insert(e.name)
            let rel = node.rel.isEmpty ? e.name : node.rel + "/" + e.name
            let child: FileNode
            if let x = existing[e.name], x.isDir == e.isDir, !x.phantom {
                child = x
            } else {
                child = FileNode(name: e.name, rel: rel, isDir: e.isDir, parent: node)
            }
            child.ignored = node.ignored || isIgnored(rel, isDir: child.isDir)
            out.append(child)
        }
        for name in deletedDirsByParent[node.rel] ?? [] where !present.contains(name) {
            let rel = node.rel.isEmpty ? name : node.rel + "/" + name
            let n = existing[name].flatMap { $0.phantom && $0.isDir ? $0 : nil } ?? FileNode(name: name, rel: rel, isDir: true, parent: node)
            n.phantom = true
            out.append(n)
        }
        for name in deletedByParent[node.rel] ?? [] where !present.contains(name) {
            let rel = node.rel.isEmpty ? name : node.rel + "/" + name
            let n = existing[name].flatMap { $0.phantom && !$0.isDir ? $0 : nil } ?? FileNode(name: name, rel: rel, isDir: false, parent: node)
            n.phantom = true
            out.append(n)
        }
        let order = DirList.sortedIndices(names: out.map(\.name), isDir: out.map(\.isDir))
        out = order.map { out[$0] }
        // Forget folders that disappeared.
        let kept = Set(out.map { ObjectIdentifier($0) })
        for c in node.children ?? [] where !kept.contains(ObjectIdentifier(c)) { forget(c) }
        return out
    }

    private func forget(_ node: FileNode) {
        guard node.isDir else { return }
        loadedDirs[node.rel] = nil
        for c in node.children ?? [] { forget(c) }
    }

    /// Re-lists loaded folders; reloads the ones whose entries changed. Returns true if any did.
    @discardableResult
    private func relist(_ dirs: [FileNode]) -> Bool {
        var any = false
        for node in dirs where node.children != nil && loadedDirs[node.rel] === node {
            let old = node.children ?? []
            let new = list(node)
            if old.count != new.count || zip(old, new).contains(where: { $0 !== $1 }) {
                node.children = new
                any = true
                if flatResults == nil { reloadChildren(of: node, old: old, new: new) }
            }
        }
        return any
    }

    /// Rows that appeared or went (a file created or deleted, a rename) fade in and out, the rest stay;
    /// anything unusual (a collapsed folder, many changes, Reduce Motion) just reloads.
    private func reloadChildren(of node: FileNode, old: [FileNode], new: [FileNode]) {
        let item: FileNode? = node === rootNode ? nil : node
        let visibleRows = item == nil || outline.row(forItem: node) >= 0
        let expanded = item == nil || outline.isItemExpanded(node)
        let diff = new.difference(from: old) { $0 === $1 }
        defer { keepSelection() }
        let removed = IndexSet(diff.compactMap { if case .remove(let i, _, _) = $0 { return i } else { return nil } })
        let inserted = IndexSet(diff.compactMap { if case .insert(let i, _, _) = $0 { return i } else { return nil } })
        guard visibleRows, expanded, !MMotion.reduceMotion, MMotion.canAnimate(outline),
              removed.count + inserted.count <= 40, removed.count + inserted.count > 0 else {
            outline.reloadItem(item, reloadChildren: true)
            return
        }
        // The row fades run at the motion tokens' pace, not AppKit's default (review v11 #13).
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = DT.Motion.slide
            ctx.timingFunction = DT.Motion.standard
            outline.beginUpdates()
            outline.removeItems(at: removed, inParent: item, withAnimation: .effectFade)
            outline.insertItems(at: inserted, inParent: item, withAnimation: .effectFade)
            outline.endUpdates()
        }
    }

    /// The chosen file came back as another row (deleted and still shown, or written anew): it is still the chosen one.
    private func keepSelection() {
        guard outline.selectedRow < 0, flatResults == nil, let rel = lastSelectedRel, let node = nodeInTree(rel) else { return }
        let row = outline.row(forItem: node)
        if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) }
    }

    private func isIgnored(_ rel: String, isDir: Bool) -> Bool {
        isDir ? (ignoredDirs.contains(rel) || ignoredFiles.contains(rel)) : ignoredFiles.contains(rel)
    }

    // MARK: Git status

    private func runStatus(_ done: @escaping @MainActor () -> Void) {
        guard let repo, visible else { done(); return }
        let root = repo.root
        Git.background({ Git.status(root: root, ignored: true) }) { [weak self] st in
            guard let self, self.repo?.root == root, self.visible, st.ok else { done(); return }
            if let cwd = self.cwd { Self.rememberKnown(cwd) { $0.status = st } }
            if st != self.status {
                self.status = st
                self.deriveStatus()
                self.statusApplied()
            }
            if Look.paper { self.countLines(st, root: root, done) } else { done() }
        }
    }

    /// On paper: the lines each changed file gained and lost, in the same run as the status they belong to.
    private func countLines(_ st: Git.Status, root: String, _ done: @escaping @MainActor () -> Void) {
        Git.background({ FilesCount.read(root: root, status: st) }) { [weak self] counted in
            defer { done() }
            guard let self, self.repo?.root == root else { return }
            if let cwd = self.cwd { Self.rememberKnown(cwd) { $0.lines = counted } }
            guard counted != self.lines else { return }
            self.lines = counted
            self.deriveLines()
            self.openChanged()
            self.redrawRows()
        }
    }

    private func deriveLines() {
        dirLines = [:]
        for (path, l) in lines ?? [:] {
            for a in RepoPath.ancestors(path) {
                let was = dirLines[a] ?? (FileLines(), 0)
                dirLines[a] = (was.lines + l, was.files + 1)
            }
        }
    }

    private func deriveStatus() {
        byPath = [:]; untrackedDirs = []; ignoredDirs = []; ignoredFiles = []; dirDots = [:]; dirCounts = [:]; deletedByParent = [:]
        deletedDirsByParent = [:]
        for e in status.entries {
            let dir = e.isDirectory
            let path = dir ? String(e.path.dropLast()) : e.path
            switch e.kind {
            case .ignored:
                if dir { ignoredDirs.insert(path) } else { ignoredFiles.insert(path) }
                continue
            case .untracked where dir:
                untrackedDirs.insert(path)
            default:
                byPath[path] = e
            }
            if e.kind == .deleted {
                let parent = (path as NSString).deletingLastPathComponent
                deletedByParent[parent, default: []].append((path as NSString).lastPathComponent)
                // Folders that only held deleted files are gone from disk too: keep them as phantoms.
                for a in RepoPath.ancestors(path) {
                    let ap = (a as NSString).deletingLastPathComponent
                    let name = (a as NSString).lastPathComponent
                    if !(deletedDirsByParent[ap]?.contains(name) ?? false) { deletedDirsByParent[ap, default: []].append(name) }
                }
            }
            let color = e.kind == .untracked ? DT.muted : DT.working
            for a in RepoPath.ancestors(path) + (dir ? [path] : []) {
                if dirDots[a] == nil || color != DT.muted { dirDots[a] = color }
                dirCounts[a, default: 0] += 1
            }
        }
    }

    private func statusApplied() {
        // Re-list loaded folders so phantoms (deleted files) and ignore flags follow the new status.
        for node in loadedDirs.values { applyIgnored(node) }
        relist(Array(loadedDirs.values))
        updateHeader()
        openChanged()
        if flatResults != nil { refilter(fresh: false) } else { redrawRows() }
    }

    private func applyIgnored(_ node: FileNode) {
        for c in node.children ?? [] {
            c.ignored = node.ignored || isIgnored(c.rel, isDir: c.isDir)
        }
    }

    /// The badge for a file, or nil.
    func gitKind(_ node: FileNode) -> Git.Kind? {
        if node.phantom { return .deleted }
        if let e = byPath[node.rel] { return e.kind }
        if !untrackedDirs.isEmpty, untrackedDirs.contains(node.rel) || RepoPath.ancestors(node.rel).contains(where: { untrackedDirs.contains($0) }) {
            return .untracked
        }
        return nil
    }

    /// The "something changed below" dot for a folder.
    func dirDot(_ node: FileNode) -> NSColor? { node.isDir ? dirDots[node.rel] : nil }

    /// What a folder's dot means: "3 changed files" (amber) or "2 untracked files" (grey).
    func dirDotTip(_ node: FileNode) -> String? {
        guard let c = dirDot(node) else { return nil }
        let n = max(1, dirCounts[node.rel] ?? 1)
        let noun = n == 1 ? "file" : "files"
        return c == DT.muted ? "\(n) untracked \(noun)" : "\(n) changed \(noun)"
    }

    func isTouched(_ node: FileNode) -> Bool { node.isDir ? touchedDirs.contains(node.rel) : touched[node.rel] != nil }

    /// On paper: what stands at the end of a row. An open folder says nothing: its files do.
    func marks(_ node: FileNode, expanded: Bool) -> FileMarks.Facts {
        var f = FileMarks.Facts(), say: [String] = []
        if node.isDir {
            guard !expanded else { return f }
            if dirDot(node) != nil {
                let sum = dirLines[node.rel], n = max(1, sum?.files ?? dirCounts[node.rel] ?? 1)
                f.added = sum?.lines.added ?? 0
                f.removed = sum?.lines.removed ?? 0
                if lines != nil, f.added + f.removed == 0 { f.word = "\(n) changed" }
                say.append("\(n) changed file\(n == 1 ? "" : "s")")
            }
        } else if let kind = gitKind(node) {
            let l = lines?[node.rel] ?? FileLines()
            if kind != .conflicted { f.added = l.added; f.removed = l.removed }
            switch kind {
            case .added, .untracked: f.word = "new"
            case .deleted: f.word = "deleted"
            case .renamed: f.word = "renamed"
            case .conflicted: f.word = "conflict"
            default: if lines != nil, l == FileLines() { f.word = "changed" }   // a picture, or only its mode
            }
            say.append(kind == .untracked ? "New" : kind.label)
            if l.added > 0 { say.append("\(l.added) added") }
            if l.removed > 0 { say.append("\(l.removed) removed") }
        }
        if isTouched(node) { f.touched = !touchedOnly; say.append(say.isEmpty ? "Touched by Claude" : "touched by Claude") }
        f.spoken = say.isEmpty ? nil : say.joined(separator: ", ")
        return f
    }

    // MARK: Claude touched

    private func touchedChanged(reload: Bool = true) {
        if let root {
            touched = touchedFeed.relativePaths(root: root)
            touchedDirs = Set(touched.keys.flatMap { RepoPath.ancestors($0) })
        } else {
            touched = [:]
            touchedDirs = []
        }
        if sheet == nil {
            touchedChip.count = touched.count
            if touchedUnknown.isHidden != touchedFeed.loaded { MMotion.crossfade(touchedChip) }   // the dash gives way to the count
            touchedUnknown.isHidden = touchedFeed.loaded
        }
        markTouchedOnly()
        updateAccessories()
        guard reload else { return }
        if touchedOnly { refilter(fresh: false) } else { redrawRows() }
    }

    private func setTouchedOnly(_ on: Bool) {
        touchedOnly = on
        markTouchedOnly()
        refilter()
    }

    /// The filter's control says whether it is on; in the new look it is there only when it would show something.
    private func markTouchedOnly() {
        guard let sheet else {
            touchedChip.isSelected = touchedOnly
            touchedUnknown.needsDisplay = true
            return
        }
        let n = touched.count
        sheet.touched.isSelected = touchedOnly
        sheet.touched.toolTip = touchedOnly ? "Show every file" : n == 1 ? "Show only the file Claude changed" : "Show only the \(n) files Claude changed"
        sheet.showsTouched = touchedOnly || n > 0
    }

    // MARK: Search index

    /// Reads every file under the root once, off the main thread. `force` re-reads a stale index (the old
    /// one keeps answering until the new one lands).
    private func loadIndex(force: Bool) {
        guard let root, !indexLoading, index == nil || force else { return }
        indexLoading = true
        let isRepo = repo != nil
        let t0 = CFAbsoluteTimeGetCurrent()
        // User-initiated, not utility: someone is about to type, and on a busy Mac a utility thread can wait
        // seconds for a core.
        DispatchQueue.global(qos: .userInitiated).async {
            let paths = (isRepo ? Git.listFiles(root: root) : nil) ?? Git.walkFiles(root: root)
            let t1 = CFAbsoluteTimeGetCurrent()
            let idx = FileIndex(paths: paths)
            let result = (idx, (t1 - t0) * 1000, (CFAbsoluteTimeGetCurrent() - t1) * 1000)
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.indexLoaded(result, root: root) } }
        }
    }

    private func indexLoaded(_ result: (FileIndex, Double, Double), root: String) {
        do {
            indexLoading = false
            guard self.root == root else { return }
            index = result.0
            indexRoot = root
            indexStale = false
            session = nil
            if !filterText.trimmingCharacters(in: .whitespaces).isEmpty { refilter(fresh: false) }
            if let out = FilesDebug.bench { runBench(out: out, listMs: result.1, packMs: result.2) }
        }
    }

    // MARK: Filter

    /// `fresh`: the person asked for something else, so the list begins at its top with the first row chosen. Otherwise only
    /// what is known about the files changed (git, Claude, the index), and the chosen row and the scroll position stay.
    private func refilter(fresh: Bool = true) {
        guard root != nil else { flatResults = nil; outline.reloadData(); updateEmpty(); return }
        let q = filterText.filter { $0 != " " }
        if q.isEmpty && !touchedOnly {
            flatResults = nil
            session = nil
            let chosen = lastSelectedRel   // the reload says row 0 of the results is chosen, whatever stands there now
            outline.reloadData()
            outline.deselectAll(nil)
            unstash()
            updateEmpty()
            lastSelectedRel = chosen
            if isWide, let r = chosenResult, let root { chosenResult = nil; reveal(path: root + "/" + r) } else { chosenResult = nil; restoreSelection() }
            showChosen()
            return
        }
        var results: [String]
        if touchedOnly {
            let paths = touched.keys.sorted()
            results = q.isEmpty ? paths : FileSearch(index: FileIndex(paths: paths), extra: nil).run(q)
        } else {
            if index == nil { loadIndex(force: false) } else if indexStale, session == nil { loadIndex(force: true) }
            if session == nil || session?.index !== index {
                session = FileSearch(index: index ?? FileIndex(paths: []), extra: extraIndex())
            }
            results = session?.run(q) ?? []
        }
        if Look.paper, flatResults == nil { stashed = openFolders() }
        let before = fresh ? nil : flatResults, chosen = fresh ? nil : node(atRow: outline.selectedRow)?.rel
        let known = Dictionary((before ?? []).map { ($0.rel, $0) }, uniquingKeysWith: { a, _ in a })
        flatResults = results.map { rel in
            let n = known[rel] ?? FileNode(name: (rel as NSString).lastPathComponent, rel: rel, isDir: false, parent: nil)
            n.flat = true
            n.ignored = ignoredFiles.contains(rel) || (!ignoredDirs.isEmpty && RepoPath.ancestors(rel).contains { ignoredDirs.contains($0) })
            n.phantom = byPath[rel]?.kind == .deleted
            return n
        }
        if let before, let now = flatResults, before.count == now.count, zip(before, now).allSatisfy({ $0 === $1 }) {
            redrawRows()   // the same files: nothing moves
            return
        }
        outline.reloadData()
        if let now = flatResults, !now.isEmpty {
            if before?.isEmpty == false {
                let row = chosen.flatMap { c in now.firstIndex { $0.rel == c } }
                if let row { outline.selectRowIndexes([row], byExtendingSelection: false) } else { outline.deselectAll(nil) }
            } else { outline.selectRowIndexes([0], byExtendingSelection: false); outline.scrollRowToVisible(0) }
        }
        updateEmpty()
    }

    /// Files the index can't know: ignored files inside folders the user expanded (node_modules/x.js), and
    /// everything already listed when there's no index yet.
    private func extraIndex() -> FileIndex? {
        var paths: [String] = []
        for node in loadedDirs.values {
            for c in node.children ?? [] where !c.isDir && !c.phantom && (c.ignored || index == nil) { paths.append(c.rel) }
        }
        return paths.isEmpty ? nil : FileIndex(paths: paths)
    }

    private func openFirstResult() {
        if isWide, let n = node(atRow: outline.selectedRow) ?? flatResults?.first, !n.isDir { choose(n); return }
        guard let first = flatResults?.first, !first.phantom, let u = url(first) else { return }
        open(u)
    }

    // MARK: Beside the tree (on paper, a wide panel)

    private func makeBeside() -> NSView {
        let p = PreviewPage(beside: PreviewBeside(
            marks: { [weak self] u in self.flatMap { s in s.at(u).map { s.marks($0, expanded: false) } } ?? FileMarks.Facts() },
            isDeleted: { [weak self] u in self.flatMap { s in s.at(u).flatMap(s.gitKind) } == .deleted },
            isChanged: { [weak self] u in self.flatMap { s in s.at(u).flatMap(s.gitKind) } != nil },
            suggestion: { [weak self] in self?.revealTarget().flatMap { FileManager.default.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil } },
            holds: { [weak self] u in self?.at(u) != nil },
            choose: { [weak self] u in self?.reveal(path: u.path); self?.showChosen() },
            showChanges: { [weak self] u in if let self, let n = self.at(u) { DiffPage.show(file: n.rel, from: self.view) } },
            openAlone: { [weak self] u in self?.open(u) },
            closed: { [weak self] in self?.closeChosen() },
            leave: { [weak self] in if let o = self?.outline { o.window?.makeFirstResponder(o) } }))
        p.setContext(context)
        beside = p
        return p.view
    }
    /// A file of this project, as a row without a tree.
    private func at(_ u: URL) -> FileNode? {
        guard let root, let rel = RepoPath.relative(u.path, to: root), !rel.isEmpty else { return nil }
        let n = FileNode(name: u.lastPathComponent, rel: rel, isDir: false, parent: nil)
        n.phantom = deletedByParent[(rel as NSString).deletingLastPathComponent]?.contains(n.name) == true
        return n
    }

    /// The panel got wide, or narrow again. The tree is the same view in both, so what is open, chosen and scrolled to stays.
    private func turned(wide: Bool) {
        defer { if emptyKey?.hasPrefix("nomatch") == true || emptyKey?.hasPrefix("untouched") == true { updateEmpty() } }
        guard let beside else { return }
        if wide { beside.setVisible(visible); showChosen(); return }
        late.cancel()
        if let w = view.window, let f = w.firstResponder as? NSView, f.isDescendant(of: beside.view) || ((f as? NSTextView)?.delegate as? NSView)?.isDescendant(of: beside.view) == true { w.makeFirstResponder(outline) }
        beside.setVisible(false)
    }
    /// The chosen file, or what to do when there is none.
    private func showChosen() {
        guard isWide, let beside else { return }
        late.cancel()
        guard let root, let r = chosenRel else { beside.clear(); return }
        show(URL(fileURLWithPath: root + "/" + r))
    }
    /// The cross beside the file's name: the tree stays as it is, with nothing chosen in it.
    private func closeChosen() {
        late.cancel()
        chosenRel = nil; chosenResult = nil; lastSelectedRel = nil
        if let w = view.window, let f = w.firstResponder as? NSView, let b = beside, f.isDescendant(of: b.view) { w.makeFirstResponder(outline) }
        outline.deselectAll(nil)
        beside?.clear()
    }
    private func show(_ u: URL) { if beside?.file != u.standardizedFileURL { beside?.open(u, line: nil) } }
    private func choose(_ n: FileNode, after pause: TimeInterval = 0) {
        chosenRel = n.rel
        if n.flat { chosenResult = n.rel }
        passBy(n, after: pause)
    }
    /// Shows a row's file without making it the chosen one.
    private func passBy(_ n: FileNode, after pause: TimeInterval) {
        guard isWide, let u = url(n) else { return }
        late.ask(after: pause) { [weak self] in if let self, self.isWide { self.show(u) } }
    }
    /// ↑ and ↓ in the field go through the results.
    private func moveInResults(_ d: Int) -> Bool {
        guard isWide, let list = flatResults, !list.isEmpty else { return false }
        let row = max(0, min(list.count - 1, outline.selectedRow + d))
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        choose(list[row], after: Self.pause)
        return true
    }

    /// On paper: the outline forgets which folders were open while it lists results, so they are kept here meanwhile.
    private var stashed: [String] = []
    private func openFolders() -> [String] {
        loadedDirs.values.filter { $0 !== rootNode && !$0.flat && outline.isItemExpanded($0) }
            .map(\.rel).sorted { $0.split(separator: "/").count < $1.split(separator: "/").count }
    }
    private func unstash() {
        reopen(stashed)
        stashed = []
        openChanged()
    }
    /// Opens the folders that were open, the outer ones first; one inside a closed folder waits for it.
    private func reopen(_ rels: [String]) {
        guard let rootNode else { return }
        for rel in rels {
            var node = rootNode
            var ok = true
            for comp in rel.split(separator: "/") {
                guard let next = children(of: node).first(where: { $0.name == comp && $0.isDir }) else { ok = false; break }
                node = next
            }
            if ok, node !== rootNode, outline.row(forItem: node) >= 0 { outline.expandItem(node) }
        }
    }

    /// Saves the current root's expanded folders, selection and scroll (before the root changes).
    private func rememberTree() {
        guard let root, rootNode != nil, !rootPending else { return }
        let expanded = Look.paper && flatResults != nil ? stashed : openFolders()
        let m = TreeMemory(expanded: Array(expanded.prefix(64)), selected: lastSelectedRel,
                           scrollY: flatResults == nil ? scroll.contentView.bounds.origin.y : 0, chosen: chosenRel)
        if let cwd, let kids = rootNode?.children, Self.known[cwd] != nil {
            Self.rememberKnown(cwd) { $0.entries = kids.filter { !$0.phantom }.map { DirList.Entry(name: $0.name, isDir: $0.isDir) } }
        }
        memory[root] = m
        memoryOrder.removeAll { $0 == root }
        memoryOrder.append(root)
        if memoryOrder.count > 32 { memory[memoryOrder.removeFirst()] = nil }
    }

    /// Re-applies what `rememberTree` saved for this root, once its listing is in.
    private func restoreTree() {
        guard let root, rootNode != nil, let m = memory[root], flatResults == nil else {
            if Look.paper, let root, let m = memory[root] { stashed = m.expanded; chosenRel = m.chosen }   // for when the search is cleared
            lastSelectedRel = nil
            return
        }
        reopen(m.expanded)
        lastSelectedRel = m.selected
        chosenRel = m.chosen
        if let rel = m.selected, let node = nodeInTree(rel) {
            let row = outline.row(forItem: node)
            if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) }
        }
        outline.layoutSubtreeIfNeeded()
        let maxY = max(0, outline.frame.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(m.scrollY, maxY)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private var lastSelectedRel: String?
    private func restoreSelection() {
        guard let rel = lastSelectedRel, let node = nodeInTree(rel) else { return }
        let row = outline.row(forItem: node)
        if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false); outline.scrollRowToVisible(row) }
    }

    private func nodeInTree(_ rel: String) -> FileNode? {
        guard var node = rootNode else { return nil }
        for comp in rel.split(separator: "/") {
            guard let next = node.children?.first(where: { $0.name == comp }) else { return nil }
            node = next
        }
        return node
    }

    // MARK: Reveal

    /// Selects `path` (absolute, or relative to the root) in the tree: clears the filter, expands its
    /// folders, scrolls it into view. False when it's outside the project.
    @discardableResult
    func reveal(path: String) -> Bool {
        guard let root, let rootNode else { pendingReveal = path; return false }
        let rel = RepoPath.isAbsolute(path) ? RepoPath.relative(path, to: root) : path
        guard let rel, !rel.isEmpty else { return false }
        if flatResults != nil || !filterText.isEmpty || touchedOnly {
            filterText = ""
            search.stringValue = ""
            touchedOnly = false
            markTouchedOnly()
            flatResults = nil
            session = nil
            outline.reloadData()
            unstash()
            updateEmpty()
        }
        var node = rootNode
        let comps = rel.split(separator: "/").map(String.init)
        for (i, comp) in comps.enumerated() {
            guard let next = children(of: node).first(where: { $0.name == comp }) else { break }
            node = next
            if i < comps.count - 1, next.isDir { outline.expandItem(next) }
        }
        let row = outline.row(forItem: node)
        guard row >= 0 else { return false }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        centre(row: row)
        lastSelectedRel = node.rel
        if !node.isDir { choose(node, after: Self.pause) }
        return node.rel == rel
    }

    /// Scrolls so `row` sits in the middle of the list (unless it's already comfortably visible).
    private func centre(row: Int) {
        outline.layoutSubtreeIfNeeded()
        let r = outline.rect(ofRow: row), clip = scroll.contentView
        let visible = clip.documentVisibleRect.insetBy(dx: 0, dy: DT.Size.row * 2)
        guard !visible.contains(r) else { return }
        let y = max(0, min(r.midY - clip.bounds.height / 2, outline.bounds.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    /// The header's Reveal: the file Preview shows if it's in this project, else Claude's latest edit.
    private func revealActive() {
        if let target = revealTarget() { reveal(path: target) }
    }

    private func revealTarget() -> String? {
        guard let root else { return nil }
        if let a = Self.activeFile, RepoPath.relative(a, to: root).map({ !$0.isEmpty }) == true { return a }
        let latest = touched.values.max { ($0.lastAt ?? .distantPast) < ($1.lastAt ?? .distantPast) }
        return latest?.path
    }

    /// The header's trailing controls: the branch chip when in a repo, the reveal button only while there
    /// is a file to reveal (a disabled ghost icon reads as a stray control).
    private func updateAccessories() {
        guard sheet == nil else { return }   // the session's header has the branch; the title's menu has the rest
        var acc: [NSView] = []
        if repo != nil, (status.branch ?? (status.ok ? "detached" : nil)) != nil { acc.append(branchChip) }
        if revealTarget() != nil { acc.append(revealButton) }
        guard acc.map(ObjectIdentifier.init) != header.accessories.map(ObjectIdentifier.init) else { return }
        let arriving = acc.filter { a in !header.accessories.contains { $0 === a } }
        header.accessories = acc
        if header.window != nil { for a in arriving { MMotion.appear(a) } }   // the branch chip, the reveal button
    }

    // MARK: Empty and error states

    private func updateEmpty() {
        var key: String?
        var make: (() -> NSView)?
        let loading = rootPending || (root == nil && cwd != nil)
        if !loading { loadingWork?.cancel(); loadingWork = nil; loadingDue = false }
        if loading {
            // Nothing under ~150 ms (spec 9b.7); then quiet rows in the final shape.
            if loadingDue {
                key = "loading"
                // in the new look with words, in the middle like every page that waits
                make = { DT.look(MListSkeleton(), MEmptyState(art: .scene("waiting"), title: "Reading the folder", message: "A large one, or a drive that was asleep, takes a little longer.")) }
            } else if loadingWork == nil {
                let w = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.loadingWork = nil
                        self.loadingDue = true
                        self.updateEmpty()
                    }
                }
                loadingWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + DT.look(0.15, Waiting.says), execute: w)
            }
        } else if root == nil {
            if cwd == nil {
                key = "nofolder"
                make = { MEmptyState(symbol: "folder", title: "No folder", message: DT.look("This tab has no working folder to show.", "This session has no folder to look into.")) }
            }
        } else if let r = flatResults, r.isEmpty {
            if touchedOnly && filterText.isEmpty {
                key = "untouched"
                make = { [weak self] in
                    MEmptyState(symbol: "sparkles", title: "Nothing touched yet",
                                message: "Claude hasn't changed any files in this project this session.",
                                action: ("Show all files", { self?.setTouchedOnly(false) }))
                }
            } else if !(indexLoading && index == nil) {
                key = "nomatch"
                make = { [weak self] in
                    MEmptyState(symbol: "magnifyingglass", title: "No matching files",
                                message: "Nothing in this project matches \u{201C}\(self?.filterText ?? "")\u{201D}.",
                                action: ("Clear filter", { self?.clearFilter() }))
                }
            }
        } else if flatResults == nil, let kids = rootNode?.children, case let gone = kids.allSatisfy(\.phantom) && root.map({ !FileManager.default.fileExists(atPath: $0) }) ?? false, gone || kids.isEmpty {
            // (with the folder gone only what git calls deleted is left in the list)
            key = gone ? "gone" : "empty"
            make = { [weak self] in
                if gone { return MEmptyState(symbol: "folder", art: .scene("gone"), title: "This folder isn\u{2019}t there any more", message: "It was moved, renamed or deleted.") }
                return MEmptyState(symbol: "folder", title: "This folder is empty", message: "Files you or Claude add here show up as they appear.",
                            action: ("Reveal in Finder", { self?.revealRootInFinder() }))
            }
        }
        // Beside a file the narrow column only says it; alone on the page there is a drawing, as everywhere.
        let quiet = isWide && (key == "nomatch" || key == "untouched")
        if key == "nomatch" { key! += filterText }
        if quiet { key! += "\nquiet" }
        guard key != emptyKey else { return }
        if let sheet {
            sheet.hasFolder = root != nil || cwd != nil
            sheet.hasFiles = key != "empty" && key != "gone"
            // While you type only the words change.
            if key?.hasPrefix("nomatch") == true, emptyKey?.hasPrefix("nomatch") == true, quiet == emptyKey?.hasSuffix("\nquiet") {
                if let line = emptyHost.subviews.first as? FilesQuietLine { line.words.text = noMatchWords } else { (emptyHost.subviews.first as? MEmptyState)?.say(noMatchWords) }
                emptyKey = key
                return
            }
            switch key {
            case let k? where k.hasPrefix("nomatch"):
                make = { [weak self] in
                    let words = self?.noMatchWords ?? ""
                    return quiet ? FilesQuietLine(words) : MEmptyState(art: .scene("nothing-found"), title: "Nothing by that name", message: words)
                }
            case let k? where k.hasPrefix("untouched"):
                make = { [weak self] in
                    quiet ? FilesQuietLine("Claude hasn\u{2019}t changed any files here yet.")
                        : MEmptyState(art: .scene("clean-sheet"), title: "Nothing touched yet", message: "Claude hasn\u{2019}t changed any files here.",
                                      button: MButton("Show every file") { self?.setTouchedOnly(false) })
                }
            case "empty"?:
                make = { [weak self] in
                    MEmptyState(symbol: "folder", art: .scene("empty-folder"), title: "This folder is empty", message: "Files you or Claude add show up here.",
                                action: ("Show in Finder", { self?.revealRootInFinder() }))
                }
            default: break
            }
        }
        emptyKey = key
        emptyHost.subviews.forEach { $0.removeFromSuperview() }
        if let make {
            let e = make()
            e.translatesAutoresizingMaskIntoConstraints = false
            emptyHost.addSubview(e)
            NSLayoutConstraint.activate([
                // On paper: the quiet rows stand where the real ones will.
                e.leadingAnchor.constraint(equalTo: emptyHost.leadingAnchor, constant: sheet != nil && key == "loading" ? DT.Space.s8 : 0),
                e.trailingAnchor.constraint(equalTo: emptyHost.trailingAnchor),
                e.topAnchor.constraint(equalTo: emptyHost.topAnchor),
                e.bottomAnchor.constraint(equalTo: emptyHost.bottomAnchor),
            ])
        }
        // A state (the skeleton, an empty message) fades in over the page; the tree fades back in when it
        // replaces one. One state replacing another crossfades.
        // Fades run after unhiding: a hidden view can't fade (review v11 #3).
        let stateArriving = make != nil && emptyHost.isHidden
        let treeArriving = make == nil && scroll.isHidden && key == nil
        if make != nil, !stateArriving { MMotion.crossfade(emptyHost) }
        emptyHost.isHidden = make == nil
        scroll.isHidden = make != nil
        if stateArriving { MMotion.appear(emptyHost) } else if treeArriving { MMotion.appear(scroll) }
    }

    private var noMatchWords: String { "No file \(touchedOnly ? "Claude touched " : "")has \u{201C}\(filterText.trimmingCharacters(in: .whitespaces))\u{201D} in its name." }

    private func clearFilter() {
        filterText = ""
        search.stringValue = ""
        refilter()
    }

    private func revealRootInFinder() {
        guard let root else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root)])
    }

    private func updateHeader() {
        if let sheet {
            let path = root ?? cwd
            sheet.hasFolder = path != nil
            sheet.title.text = path.map { ($0 as NSString).lastPathComponent } ?? ""
            var tip = path.map { [($0 as NSString).abbreviatingWithTildeInPath] } ?? []
            if repo != nil, status.ok {
                let n = status.changes.count
                tip.append((n == 0 ? "nothing changed" : n == 1 ? "1 change" : "\(n) changes") + (status.branch.map { " on \($0)" } ?? ""))
            } else if gitMissing {
                tip.append("changes don\u{2019}t show because git isn\u{2019}t installed")
            }
            sheet.title.toolTip = tip.isEmpty ? nil : tip.joined(separator: ", ")
            return
        }
        // Title = page name; the folder and the git state are context (review r3 P2-18).
        header.title = "Files"
        let folder = root.map { ($0 as NSString).lastPathComponent } ?? cwd.map { ($0 as NSString).lastPathComponent }
        var context: [String] = folder.map { [$0] } ?? []
        if repo != nil, status.ok {
            let n = status.changes.count
            context.append(n == 0 ? "clean" : "\(n) changed")
        } else if gitMissing {
            context.append("git not installed")
        }
        header.subtitle = context.isEmpty ? nil : context.joined(separator: " · ")
        if repo != nil, let branch = status.branch ?? (status.ok ? "detached" : nil) {
            branchChip.text = branch.count > 24 ? String(branch.prefix(23)) + "…" : branch
            branchChip.toolTip = "Branch \(branch). Open the Diff page"
            branchChip.accessibilityText = "Branch \(branch). Open the Diff page"
        }
        updateAccessories()
    }

    private func redrawRows() {
        outline.enumerateAvailableRowViews { row, r in
            if let cell = row.subviews.first as? FileRow, let node = outline.item(atRow: r) as? FileNode {
                cell.configure(node, page: self, expanded: outline.isItemExpanded(node))
            }
        }
        if isWide { beside?.refreshBeside() }
    }

    // MARK: Actions

    private func url(_ node: FileNode) -> URL? {
        guard let root else { return nil }
        return URL(fileURLWithPath: node.rel.isEmpty ? root : root + "/" + node.rel)
    }

    private func node(atRow row: Int) -> FileNode? {
        guard row >= 0 else { return nil }
        return outline.item(atRow: row) as? FileNode
    }

    /// Opens in the Preview page and remembers it as the active file (what Reveal selects).
    private func open(_ u: URL) {
        Self.noteActiveFile(u)
        OpenRouter.open(.file(u, line: nil))
    }

    @objc private func clicked() {
        guard let node = node(atRow: outline.clickedRow) else { return }
        opensChanged = false
        // The tree takes the keyboard on a click, like Finder: ↑ ↓, Space (Quick Look / fold), Return. No
        // ring: the selection wash shows where you are (finding 14).
        if let w = outline.window, w.firstResponder !== outline { w.makeFirstResponder(outline) }
        if !node.flat { lastSelectedRel = node.rel }
        if node.isDir {
            toggleExpand(node)
            return
        }
        choose(node)
        if isWide { return }   // it stands beside the tree now; a second click comes to `doubleClicked`
        guard !node.phantom, let u = url(node) else { return }
        // Opens at once. That puts Preview where this list was, so the second click of a double click would land on
        // Preview (on a link in it, even): SecondClick takes it and opens the editor instead.
        SecondClick.shared.expect(in: outline.window) { Editor.openPreferred(u) }
        open(u)
    }

    /// Only when the list saw both clicks itself (SecondClick takes the usual second one).
    @objc private func doubleClicked() {
        if let node = node(atRow: outline.clickedRow) { clickedTwice(node) }
    }
    private func clickedTwice(_ node: FileNode) {
        // The second of two quick clicks on a folder comes here instead of to `clicked`: it folds it again.
        if node.isDir { toggleExpand(node); return }
        guard !node.phantom, let u = url(node) else { return }
        Editor.openPreferred(u)
    }

    private func toggleExpand(_ node: FileNode) {
        opensChanged = false
        let open = outline.isItemExpanded(node)
        // The rows below slide open or closed (AppKit's own row animation, on layers); not with Reduce
        // Motion, a hidden window or a filtered (flat) list.
        // A big folder just opens: animating hundreds of rows would cost frames (same 40-row cap as reloads).
        guard flatResults == nil, !MMotion.reduceMotion, MMotion.canAnimate(outline), (node.children?.count ?? 0) <= MMotion.listCap else {
            if open { outline.collapseItem(node) } else { outline.expandItem(node) }
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = DT.Motion.slide
            ctx.timingFunction = DT.Motion.standard
            if open { outline.animator().collapseItem(node) } else { outline.animator().expandItem(node) }
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53, OpenRouter.isQuickLookOpen {   // esc closes Quick Look first
            OpenRouter.quickLook([], from: view)
            return true
        }
        guard let node = node(atRow: outline.selectedRow) else { return false }
        switch event.keyCode {
        case 49: // space: Quick Look a file, expand or collapse a folder
            if node.isDir { toggleExpand(node) } else if !node.phantom, let u = url(node) { OpenRouter.quickLook([u], from: view) }
            return true
        case 36 where isWide && !node.isDir, 76 where isWide && !node.isDir: // it is beside the tree already: the keyboard goes there, Esc comes back
            choose(node)
            beside?.focusDocument()
            return true
        case 36, 76: // return, enter: open in Preview
            if node.isDir { toggleExpand(node) } else if !node.phantom, let u = url(node) { open(u) }
            return true
        default:
            return false
        }
    }

    /// Keeps an open Quick Look panel on the selected file.
    fileprivate func selectionChanged() {
        // Chosen with the arrow keys counts like chosen with a click: it is what comes back after a search.
        if flatResults == nil, let node = node(atRow: outline.selectedRow), !node.flat { lastSelectedRel = node.rel }
        if Look.paper {
            // A folder leaves what is beside the tree where it is.
            guard let node = node(atRow: outline.selectedRow) else { late.cancel(); return }
            if node.isDir { late.cancel() } else if outline.isByKey { choose(node, after: Self.pause) } else { passBy(node, after: flatResults == nil ? Self.pause : Self.pause * 2) }
        }
        guard OpenRouter.isQuickLookOpen, let node = node(atRow: outline.selectedRow), !node.isDir, !node.phantom,
              let u = url(node) else { return }
        OpenRouter.quickLookFollow([u])
    }

    fileprivate func pasteboardItem(for node: FileNode) -> NSPasteboardItem? {
        guard !node.phantom, let u = url(node) else { return nil }
        let item = NSPasteboardItem()
        item.setString(u.absoluteString, forType: .fileURL)
        return item
    }

    /// The row's actions in an MMenu under it (right-click or control-click).
    private func showMenu(row: Int) {
        if row < 0 { if sheet != nil { showProjectMenu() }; return }
        guard let n = node(atRow: row), let u = url(n),
              let anchor = outline.view(atColumn: 0, row: row, makeIfNecessary: false) else { return }
        // (the row is lit for as long as its menu is open; chosen it would be lit afterwards too)
        if !Look.paper { outline.selectRowIndexes([row], byExtendingSelection: false) }
        var items: [MMenu.Item] = []
        let live = !n.phantom
        if !n.isDir {
            items.append(.row(MMenuRow("Open in Preview", symbol: "eye", enabled: live) { [weak self] in self?.open(u) }))
            if let vs = Editor.vscode {
                items.append(.row(MMenuRow("Open in VS Code", symbol: "chevron.left.forwardslash.chevron.right", enabled: live) { Editor.open(u, with: vs) }))
            }
            items.append(.row(MMenuRow(DT.look("Open in Default App", "Open in its own app"), symbol: "arrow.up.forward.app", enabled: live) { Editor.open(u, with: nil) }))
        }
        items.append(.row(MMenuRow(DT.look("Reveal in Finder", "Show in Finder"), symbol: DT.look("folder", "external")) {
            NSWorkspace.shared.activateFileViewerSelecting([n.phantom ? u.deletingLastPathComponent() : u])
        }))
        items.append(.separator)
        items.append(.row(MMenuRow(DT.look("Copy Path", "Copy path"), symbol: "doc.on.doc") { [weak self] in self?.copy(u.path) }))
        items.append(.row(MMenuRow(DT.look("Copy Relative Path", "Copy path in the project")) { [weak self] in self?.copy(n.rel.isEmpty ? "." : n.rel) }))
        items.append(.row(MMenuRow(DT.look("Insert Path into Terminal", "Put path in the terminal"), symbol: "terminal", enabled: context.core != nil && live) { [weak self] in
            self?.context.core?.paste(PtyHost.shellQuote(u.path) + " ")
        }))
        if repo != nil {
            items.append(.separator)
            let changed = n.isDir ? dirDots[n.rel] != nil : gitKind(n) != nil
            let show = MMenuRow(DT.look("Show Diff", "Show changes"), symbol: "plus.forwardslash.minus", enabled: changed) { [weak self] in
                guard let self else { return }
                DiffPage.show(file: n.rel, from: self.view)
            }
            show.disabledReason = changed ? nil : "Nothing changed in it since the last commit"
            items.append(.row(show))
        }
        for case .row(let r) in items where !r.isEnabled && r.disabledReason == nil { r.disabledReason = live ? "No session to send it to" : "It isn’t there any more" }
        MMenu(items).present(from: anchor, of: n)
    }

    /// On paper: what can be done with the folder itself, from its name or from the empty part of the tree. The file Preview
    /// shows is found from here (today's header has a button for it), and Changes opens (today's branch chip).
    private func showProjectMenu() {
        guard let sheet, let root else { return }
        var items: [MMenu.Item] = []
        if let target = revealTarget() {
            items.append(.row(MMenuRow("Go to \((target as NSString).lastPathComponent)", symbol: "file") { [weak self] in self?.reveal(path: target) }))
        }
        if repo != nil {
            items.append(.row(MMenuRow("Show changes", symbol: "diff") { [weak self] in
                guard let self else { return }
                _ = PanelUI.sidePanel(for: self.view)?.show("diff")
            }))
        }
        if !items.isEmpty { items.append(.separator) }
        items.append(.row(MMenuRow("Show in Finder", symbol: "external") { [weak self] in self?.revealRootInFinder() }))
        items.append(.row(MMenuRow("Copy path", symbol: "copy") { [weak self] in self?.copy(root) }))
        MMenu(items).present(from: sheet.title)
    }

    /// Copies and says so briefly (spec 9b.7, "Copy, save": a confirmation, never a modal; the menu that
    /// asked is gone, so a toast; review v11 #15).
    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        if let w = view.window { MToast.show("Copied path", symbol: "checkmark.circle", in: w, duration: 2) }
    }

    // MARK: Bench (LUAR_FILES_BENCH)

    private func runBench(out: String, listMs: Double, packMs: Double) {
        guard let index else { return }
        var lines = ["files bench \(Date())", "root \(root ?? "-")", "paths \(index.count)",
                     String(format: "index: list %.1f ms, pack %.1f ms (off main)", listMs, packMs)]
        func ms(_ block: () -> Void) -> Double {
            let t = CFAbsoluteTimeGetCurrent(); block(); return (CFAbsoluteTimeGetCurrent() - t) * 1000
        }
        for q in ["a", "s", "mod", "view", "viewcon", "pkg12/mod03", "Controller12.swift", "flat/item_2", "zzzq"] {
            var n = 0
            let runs = (0..<5).map { _ in ms { n = FileSearch(index: index, extra: nil).run(q).count } }.sorted()
            lines.append("search " + q.padding(toLength: 20, withPad: " ", startingAt: 0) + String(format: " median %.2f ms  max %.2f ms  (%d shown)", runs[2], runs[4], n))
        }
        // Typing, end to end through the page (search + rows + empty state), one keystroke at a time.
        var keys: [Double] = []
        let word = "viewcontroller12"
        for i in 1...word.count {
            let prefix = String(word.prefix(i))
            keys.append(ms { search.stringValue = prefix; filterText = prefix; refilter(); outline.displayIfNeeded() })
        }
        lines.append(String(format: "typing \"%@\": per key avg %.2f ms, worst %.2f ms", word, keys.reduce(0, +) / Double(keys.count), keys.max() ?? 0))
        lines.append("  keys: " + keys.map { String(format: "%.1f", $0) }.joined(separator: " "))
        clearFilter()
        // Expanding folders: list + sort + rows on screen.
        if let rootNode {
            for dir in children(of: rootNode).filter(\.isDir).sorted(by: { $0.name == "flat" && $1.name != "flat" }).prefix(3) {
                dir.children = nil
                loadedDirs[dir.rel] = nil
                let t = ms { outline.expandItem(dir); outline.displayIfNeeded() }
                lines.append(String(format: "expand %@ (%d entries): %.2f ms", dir.name, dir.children?.count ?? 0, t))
                outline.collapseItem(dir)
            }
        }
        try? (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }
}

// MARK: - Keyboard focus (R5)

extension FilesPage: SidePanelFocusable {
    func focusPrimary() -> Bool {
        guard let w = outline.window, outline.numberOfRows > 0 else { return false }
        if outline.selectedRow < 0 { outline.selectRowIndexes([0], byExtendingSelection: false) }
        return w.makeFirstResponder(outline)
    }
}

// MARK: - Outline data source and delegate

extension FilesPage: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil, let flat = flatResults { return flat.count }
        if item == nil, rootPending { return 0 }
        guard let node = (item as? FileNode) ?? rootNode, node.isDir else { return 0 }
        return children(of: node).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil, let flat = flatResults { return flat[index] }
        let node = (item as? FileNode) ?? rootNode!
        return children(of: node)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? FileNode else { return false }
        return n.isDir && !n.flat
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("fileRow")
        let cell = (outlineView.makeView(withIdentifier: id, owner: nil) as? FileRow) ?? {
            let c = FileRow()
            c.identifier = id
            return c
        }()
        cell.reused()
        if let node = item as? FileNode {
            cell.configure(node, page: self, expanded: outlineView.isItemExpanded(node), level: outlineView.level(forItem: node))
        }
        return cell
    }

    /// Letters go to the next name that begins with them, as in Finder.
    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? { (item as? FileNode)?.name }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { MListRowView() }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let n = item as? FileNode else { return nil }
        return pasteboardItem(for: n)
    }

    /// Must stay true: on this macOS `collapseItem` silently does nothing for rows without an outline cell,
    /// so folders could expand but never collapse (review r5 finding 1). Nothing is drawn for it:
    /// `FilesOutline.frameOfOutlineCell` is `.zero` and the indent is 0; the row draws its own chevron.
    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { true }

    func outlineViewSelectionDidChange(_ notification: Notification) { selectionChanged() }

    func outlineViewItemDidExpand(_ notification: Notification) { chevronChanged(notification) }
    func outlineViewItemDidCollapse(_ notification: Notification) { chevronChanged(notification) }

    private func chevronChanged(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        let row = outline.row(forItem: node)
        guard row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileRow else { return }
        cell.configure(node, page: self, expanded: outline.isItemExpanded(node), turning: true)
    }
}

#if DEBUG
extension FilesPage {
    func menuForChecks(_ row: Int) { showMenu(row: row) }
    /// As the table reports them: one action for the first click, the other for the second.
    func clickForChecks(_ row: Int, twice: Bool) {
        guard let node = outline.item(atRow: row) as? FileNode else { return }
        toggleExpand(node)
        if twice { clickedTwice(node) }
    }
}
#endif

#if !LUAR_LEAN
extension FilesPage: PanelPosable {
    func pose(open: String?, find: String?) {
        #if DEBUG
        FilesCheck.run(self)
        #endif
        // a file is chosen, a folder opened
        open?.split(separator: ",").map(String.init).forEach { p in
            if rootNode != nil, let root, (try? FileManager.default.contentsOfDirectory(atPath: root + "/" + p)) == nil { reveal(path: p) } else { expand(p) }
        }
        guard let find else { return }
        search.stringValue = find
        filterText = find
        refilter()
    }
}
#endif

// MARK: - Touched count placeholder

/// The "–" laid over the Touched by Claude chip's counter while the count isn't known. It paints the chip's
/// own fill under a counter-sized pill, so the 0 below never shows; clicks pass through to the chip.
private final class TouchedUnknownMark: NSView {
    private weak var chip: MToggleButton?

    init(over chip: MToggleButton) {
        self.chip = chip
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(self)
        let w = max(DT.Size.counter, MDraw.size("0", DT.tabular(.caption, .medium)).width + DT.Space.s8 + 2).rounded(.up)
        NSLayoutConstraint.activate([
            trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -DT.Space.s8 + 1),
            centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            widthAnchor.constraint(equalToConstant: w + 2),
            heightAnchor.constraint(equalToConstant: DT.Size.counter + 2),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        DT.panel.setFill()
        bounds.fill()
        if chip?.isSelected == true { DT.sel.setFill(); bounds.fill() }
        let pill = bounds.insetBy(dx: 1, dy: 1)
        MDraw.shape(pill, radius: DT.Radius.pill(pill.height), fill: DT.wash)
        MDraw.text("–", in: pill, font: DT.tabular(.caption, .medium), color: DT.textSecondary, align: .center)
    }
}

// MARK: - Fuzzy search

/// Every file under a root, packed for fuzzy search: one lowercased UTF-8 buffer with offsets, a parallel
/// "word starts here" flag per byte (after / - _ . space, a lower→upper camel hump, a letter→digit step),
/// where each file name starts, and a 64-bit "which characters occur" mask per path that rejects most paths
/// with one AND. Built off the main thread; immutable afterwards.
final class FileIndex: @unchecked Sendable {
    let paths: [String]
    private let bytes: [UInt8]
    private let wordStart: [UInt8]
    private let starts: [Int32]
    private let nameStarts: [Int32]
    private let masks: [UInt64]

    var count: Int { paths.count }

    init(paths: [String]) {
        self.paths = paths
        var bytes: [UInt8] = [], ws: [UInt8] = []
        bytes.reserveCapacity(paths.count * 48)
        ws.reserveCapacity(paths.count * 48)
        var starts: [Int32] = [], nameStarts: [Int32] = [], masks: [UInt64] = []
        starts.reserveCapacity(paths.count + 1)
        nameStarts.reserveCapacity(paths.count)
        masks.reserveCapacity(paths.count)
        for p in paths {
            let s = bytes.count
            var name = s, m: UInt64 = 0, prev: UInt8 = 47
            for c in p.utf8 {
                let l = Self.lower(c)
                if l == 47 { name = bytes.count + 1 }   // "/"
                let isUpper = c >= 65 && c <= 90
                let prevLower = prev >= 97 && prev <= 122
                let isDigit = c >= 48 && c <= 57, prevDigit = prev >= 48 && prev <= 57
                let boundary = Self.isSep(prev) || (isUpper && prevLower) || (isDigit && !prevDigit)
                bytes.append(l)
                ws.append(boundary ? 1 : 0)
                m |= Self.bit(l)
                prev = c
            }
            starts.append(Int32(s))
            nameStarts.append(Int32(name))
            masks.append(m)
        }
        starts.append(Int32(bytes.count))
        self.bytes = bytes
        self.wordStart = ws
        self.starts = starts
        self.nameStarts = nameStarts
        self.masks = masks
    }

    @inline(__always) static func lower(_ c: UInt8) -> UInt8 { c >= 65 && c <= 90 ? c + 32 : c }
    @inline(__always) static func isSep(_ c: UInt8) -> Bool { c == 47 || c == 45 || c == 95 || c == 46 || c == 32 }

    @inline(__always) static func bit(_ c: UInt8) -> UInt64 {
        switch c {
        case 97...122: return 1 << UInt64(c - 97)          // a-z
        case 48...57: return 1 << UInt64(26 + c - 48)      // 0-9
        default: return 1 << UInt64(36 + Int(c) % 28)
        }
    }

    static func needle(_ query: String) -> [UInt8] { query.utf8.filter { $0 != 32 }.map(lower) }

    static func mask(_ needle: [UInt8]) -> UInt64 { needle.reduce(0) { $0 | bit($1) } }

    /// Matches of `needle` among all paths (or `subset`): parallel arrays of path index and score.
    func matches(_ needle: [UInt8], in subset: [Int32]?) -> (idx: [Int32], score: [Int32]) {
        let n = needle.count
        guard n > 0 else { return ([], []) }
        let nm = Self.mask(needle)
        let total = subset?.count ?? masks.count
        var outI = [Int32](repeating: 0, count: total), outS = [Int32](repeating: 0, count: total)
        var found = 0
        bytes.withUnsafeBufferPointer { b in
        wordStart.withUnsafeBufferPointer { w in
        starts.withUnsafeBufferPointer { st in
        nameStarts.withUnsafeBufferPointer { ns in
        masks.withUnsafeBufferPointer { mk in
        needle.withUnsafeBufferPointer { nd in
        outI.withUnsafeMutableBufferPointer { oi in
        outS.withUnsafeMutableBufferPointer { os in
            @inline(__always) func test(_ i: Int) {
                if mk[i] & nm != nm { return }
                let sc = Self.score(b, w, Int(st[i]), Int(st[i + 1]), Int(ns[i]), nd, n)
                if sc != Int32.min { oi[found] = Int32(i); os[found] = sc; found += 1 }
            }
            if let subset {
                subset.withUnsafeBufferPointer { sub in for k in 0..<total { test(Int(sub[k])) } }
            } else {
                for i in 0..<total { test(i) }
            }
        }}}}}}}}
        outI.removeLast(total - found)
        outS.removeLast(total - found)
        return (outI, outS)
    }

    /// Subsequence match, scored: runs of consecutive characters and matches at word starts score higher,
    /// more so inside the file name; a contiguous hit in the name wins outright (more at its start); long
    /// paths lose a little. Int32.min when it doesn't match.
    @inline(__always)
    private static func score(_ b: UnsafeBufferPointer<UInt8>, _ w: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ ns: Int,
                              _ nd: UnsafeBufferPointer<UInt8>, _ n: Int) -> Int32 {
        // Whole path, greedy from the left.
        var ni = 0, score = 0, prev = -2, p = s
        var c = nd[0]
        while p < e {
            if b[p] == c {
                score += 1
                if p == prev + 1 { score += 4 }
                if w[p] != 0 { score += 3 }
                prev = p
                ni += 1
                if ni == n { break }
                c = nd[ni]
            }
            p += 1
        }
        if ni < n { return Int32.min }
        // The file name alone: a contiguous hit, or a subsequence scored on its word starts.
        let nameLen = e - ns
        if n <= nameLen {
            var hit = -1, q = ns
            let first = nd[0]
            while q + n <= e {
                if b[q] == first {
                    var k = 1
                    while k < n && b[q + k] == nd[k] { k += 1 }
                    if k == n { hit = q; break }
                }
                q += 1
            }
            if hit >= 0 {
                score += hit == ns ? 40 : (w[hit] != 0 ? 32 : 24)
            } else {
                var k = 0, r = ns, nameScore = 0, pr = -2
                while r < e && k < n {
                    if b[r] == nd[k] {
                        nameScore += 2
                        if r == pr + 1 { nameScore += 3 }
                        if w[r] != 0 { nameScore += 5 }
                        pr = r
                        k += 1
                    }
                    r += 1
                }
                if k == n { score += 4 + nameScore }
            }
        }
        return Int32(score - (e - s) / 16)
    }

    /// The best `k` matches, best first (ties: shorter path, then index order). Linear: buckets by score.
    func top(_ m: (idx: [Int32], score: [Int32]), k: Int) -> [Int32] {
        guard !m.idx.isEmpty else { return [] }
        var lo = Int32.max, hi = Int32.min
        for s in m.score { lo = min(lo, s); hi = max(hi, s) }
        var counts = [Int](repeating: 0, count: Int(hi - lo) + 1)
        for s in m.score { counts[Int(s - lo)] += 1 }
        var threshold = hi, taken = 0
        while threshold > lo && taken + counts[Int(threshold - lo)] < k { taken += counts[Int(threshold - lo)]; threshold -= 1 }
        var picked: [(Int32, Int32, Int32)] = []   // index, score, length
        picked.reserveCapacity(k)
        var atThreshold = 0
        for j in 0..<m.idx.count {
            let s = m.score[j]
            if s < threshold { continue }
            if s == threshold { if taken + atThreshold >= k { continue }; atThreshold += 1 }
            let i = m.idx[j]
            picked.append((i, s, starts[Int(i) + 1] - starts[Int(i)]))
        }
        picked.sort { $0.1 != $1.1 ? $0.1 > $1.1 : ($0.2 != $1.2 ? $0.2 < $1.2 : $0.0 < $1.0) }
        return picked.prefix(k).map(\.0)
    }
}

/// One filter session over an index (and a few extra paths): remembers the previous query's matches so
/// each added character only rescans those.
@MainActor
final class FileSearch {
    let index: FileIndex
    let extra: FileIndex?
    static let limit = 300
    private var last: [UInt8] = []
    private var lastMain: [Int32]?
    private var lastExtra: [Int32]?

    init(index: FileIndex, extra: FileIndex?) {
        self.index = index
        self.extra = extra
    }

    func run(_ query: String) -> [String] {
        let needle = FileIndex.needle(query)
        guard !needle.isEmpty else { return [] }
        let narrow = !last.isEmpty && needle.starts(with: last)
        let m = index.matches(needle, in: narrow ? lastMain : nil)
        let x: (idx: [Int32], score: [Int32]) = extra?.matches(needle, in: narrow ? lastExtra : nil) ?? (idx: [], score: [])
        last = needle
        lastMain = m.idx
        lastExtra = x.idx
        let best = index.top(m, k: Self.limit)
        guard let extra, !x.idx.isEmpty else { return best.map { index.paths[Int($0)] } }
        // Merge the two short lists by score.
        let mScore = Dictionary(zip(m.idx, m.score), uniquingKeysWith: { a, _ in a })
        let xScore = Dictionary(zip(x.idx, x.score), uniquingKeysWith: { a, _ in a })
        let merged = best.map { (index.paths[Int($0)], mScore[$0] ?? 0) } + extra.top(x, k: Self.limit).map { (extra.paths[Int($0)], xScore[$0] ?? 0) }
        return merged.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.count < $1.0.count }.prefix(Self.limit).map(\.0)
    }
}

// MARK: - Second click

/// The second click of a double click whose first one already changed what is under the pointer (a file opened in
/// Preview, over the list). For the double-click interval it watches this app's clicks: the second click (the
/// system counts them) runs `action` and goes no further, so nothing in the new page is pressed. Any other click
/// passes and ends the watch.
@MainActor
final class SecondClick {
    static let shared = SecondClick()
    private var monitor: Any?
    private var expiry: DispatchWorkItem?
    private weak var window: NSWindow?
    private var action: (() -> Void)?
    private var taken = false

    func expect(in window: NSWindow?, _ action: @escaping () -> Void) {
        cancel()
        guard let window else { return }
        self.window = window
        self.action = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { event in
            MainActor.assumeIsolated { SecondClick.shared.handle(event) } ? event : nil
        }
        armExpiry()
    }

    func cancel() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        expiry?.cancel()
        expiry = nil
        action = nil
        taken = false
    }

    private func armExpiry() {
        expiry?.cancel()
        let w = DispatchWorkItem { MainActor.assumeIsolated { SecondClick.shared.cancel() } }
        expiry = w
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: w)
    }

    /// Whether the event goes on to the app.
    func handle(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown else { return !taken }   // the release (or drag) of the click taken
        guard event.window === window, event.clickCount >= 2 else { cancel(); return true }
        let run = action   // nil from the third click on
        action = nil
        taken = true
        armExpiry()
        run?()
        return false
    }
}

// MARK: - Views

/// On paper: one quiet line where the tree would begin ("No file has “x” in its name.").
@MainActor final class FilesQuietLine: NSView {
    let words: MWords
    init(_ text: String) {
        words = MWords(text, font: DT.font(.body), color: DT.ink3)
        super.init(frame: .zero)
        addSubview(words)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        words.frame = NSRect(x: SidePanel.textInset, y: DT.Space.s4, width: max(0, bounds.width - SidePanel.textInset * 2), height: words.intrinsicContentSize.height)
    }
}

/// The outline: Return/Space go to the page, right-click asks the page for its menu, and rows span the full
/// width (the tree's indent and chevrons are the row's own, so no disclosure cell or indentation here).
final class FilesOutline: NSOutlineView {
    var onKey: ((NSEvent) -> Bool)?
    var onContextMenu: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        isByKey = true
        defer { isByKey = false }
        super.keyDown(with: event)
    }
    /// The selection changes because of a key the person pressed here.
    private(set) var isByKey = false

    /// On paper: rows stand this far from the edges and are never wider than `measure`; the knob has the margin.
    var inset: CGFloat = 0
    /// At the right, when it is another one there.
    var endInset: CGFloat? { didSet { if endInset != oldValue { needsLayout = true; tile() } } }
    var measure = CGFloat.greatestFiniteMagnitude

    /// The page decides what a click beside the rows (-1) does.
    override func beginDraggingSession(with items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource) -> NSDraggingSession {
        defer { Hover.dragBegan(in: window) }
        return super.beginDraggingSession(with: items, event: event, source: source)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenu?(isBeside(event) ? -1 : row(at: convert(event.locationInWindow, from: nil)))
        return nil
    }
    override func mouseDown(with event: NSEvent) { if !isBeside(event) { super.mouseDown(with: event) } }
    /// In the margin, or right of the rows in a wide panel: not on a row.
    private func isBeside(_ event: NSEvent) -> Bool {
        let x = convert(event.locationInWindow, from: nil).x
        return inset > 0 && (x < inset || x > inset + cellWidth)
    }
    private var cellWidth: CGFloat { max(0, min(measure, bounds.width - inset - (endInset ?? inset))) }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        let r = rect(ofRow: row)
        return NSRect(x: inset, y: r.minY, width: cellWidth, height: r.height)
    }

    override func drawBackground(inClipRect clipRect: NSRect) {}
}

/// One tree or result row: an MRow with the tree indent, a chevron (folders) or document (files), the name
/// (with its folder in flat results), and trailing marks: Claude's touch dot, then the git badge (files) or
/// the "changed below" dot (folders).
final class FileRow: MListCell {
    private let badge = MGitBadge()
    private let touchedDot = MStatusDot(.color(DT.accent))
    private let changedDot = MStatusDot(.color(DT.working))

    private var level = 0

    // On paper: indent lines, the arrow, a folder or a page, the name (after its folder in results), then the marks.
    private lazy var fold = MFoldMark()
    private lazy var marks = FileMarks()
    private var isIgnored = false
    private static let foldSlot = DT.Size.fold + DT.Space.s8

    /// The list's row for a folder is chosen by a click, as every row is: that is where the arrow keys go on from. It looks so
    /// only for those keys. With the mouse a folder is opened and closed, and nothing about it stays lit.
    override var isSelected: Bool {
        get { super.isSelected }
        set { isChosen = newValue; super.isSelected = newValue && (!isFolder || KeyboardNav.active) }
    }
    private var isChosen = false
    private var isFolder = false { didSet { if isFolder != oldValue { isSelected = isChosen } } }
    override init() {
        super.init()
        if Look.paper { NotificationCenter.default.addObserver(self, selector: #selector(keysChanged), name: KeyboardNav.didChange, object: nil) }
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func keysChanged() { if isFolder, isChosen { isSelected = true } }

    private func dress(_ node: FileNode, page: FilesPage, expanded: Bool, turning: Bool) {
        isFolder = node.isDir
        slotInset = Self.foldSlot
        accessoryInset = DT.Space.s8
        let icon = node.isDir ? "folder" : "file"
        if case .symbol(let s) = leading, s == icon {} else { leading = .symbol(icon) }
        if title != node.name { title = node.name }
        let dir = node.flat ? (node.rel as NSString).deletingLastPathComponent : ""
        prefix = dir.isEmpty ? nil : dir + "/"
        isIgnored = node.ignored
        let faint = node.ignored || node.phantom
        if isDimmed != faint { isDimmed = faint }
        toolTip = node.flat && !dir.isEmpty ? node.rel : nil
        if node.isDir {
            if fold.superview == nil { addSubview(fold) }
            fold.isHidden = false
            fold.set(open: expanded, animated: turning)
        } else if fold.superview != nil { fold.isHidden = true }
        marks.facts = page.marks(node, expanded: expanded)
        setAccessories(marks.facts.isEmpty ? [] : [marks])
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        guard Look.paper, fold.superview === self else { return }
        let s = DT.Size.fold
        fold.frame = NSRect(x: DT.Space.s8 + CGFloat(indent) * DT.Space.s16, y: ((bounds.height - s) / 2).rounded(), width: s, height: s)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard Look.paper, indent > 0 else { return }
        DT.rule.setFill()
        // one under the middle of each arrow above
        for i in 0..<indent { NSRect(x: DT.Space.s16 * CGFloat(i + 1) - DT.Space.hairline, y: 0, width: DT.Space.hairline, height: bounds.height).fill() }
    }

    override func accessibilityValue() -> Any? {
        guard Look.paper else { return super.accessibilityValue() }
        return [prefix, isIgnored ? "ignored by git" : nil, marks.facts.spoken].compactMap { $0 }.joined(separator: ", ")
    }

    func configure(_ node: FileNode, page: FilesPage, expanded: Bool, level: Int? = nil, turning: Bool = false) {
        if let level { self.level = level }
        MPopover.row(self, shows: node)
        indent = node.flat ? 0 : self.level
        if Look.paper { dress(node, page: page, expanded: expanded, turning: turning); return }
        let symbol = node.isDir ? (expanded ? "chevron.down" : "chevron.right") : "doc"
        if case .symbol(let s) = leading, s == symbol {} else { leading = .symbol(symbol) }
        if title != node.name { title = node.name }
        let dir = node.flat ? (node.rel as NSString).deletingLastPathComponent : ""
        subtitle = dir.isEmpty ? nil : dir
        isDimmed = node.ignored
        titleColor = node.phantom ? DT.danger : nil
        toolTip = node.flat ? node.rel : nil
        var acc: [NSView] = []
        if page.isTouched(node) { touchedDot.toolTip = "Touched by Claude"; acc.append(touchedDot) }
        if node.isDir {
            if let c = page.dirDot(node) {
                changedDot.status = .color(c)
                changedDot.toolTip = page.dirDotTip(node)
                acc.append(changedDot)
            }
        } else if let k = page.gitKind(node) {
            badge.kind = k
            badge.toolTip = k.label
            acc.append(badge)
        }
        setAccessories(acc)
    }
}
