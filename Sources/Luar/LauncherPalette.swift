import AppKit

// The ⌘K launcher's rows and its palette page (from Launcher.swift): items, query, selection, keys.

// MARK: - List model

/// One row of the launcher list, as plain values; LauncherListView maps it onto a pooled MRow.
struct LauncherRow: Equatable {
    enum Lead: Equatable { case symbol(String), status(MStatus) }
    var key: String
    var title: String
    var subtitle: String?
    /// Muted text on the right edge ("2 running").
    var detail: String?
    /// Relative time ("3h ago") in a fixed 64 pt column, so times line up row to row (review r1 P2-27).
    var time: String?
    var lead: Lead
    /// Account chip on the right.
    var account: Account?
    /// Just the account's avatar (16 pt), trailing, with no name: live session rows (design r3 P2-11).
    var avatar: Account?
    /// "live" / "live elsewhere" chip.
    var live: String?
    /// "Resume ⌘R" ghost button while hovered or selected.
    var resumeAccessory = false
    var dimmed = false
}

enum LauncherItem: Equatable {
    case header(String, count: Int?)
    case row(LauncherRow)

    var height: CGFloat {
        if case .header = self { return DT.Size.sectionHeader }
        return DT.Size.row
    }
    var row: LauncherRow? { if case .row(let r) = self { return r }; return nil }
    var key: String {
        switch self {
        case .header(let t, _): return "h:" + t
        case .row(let r): return r.key
        }
    }
}

/// What the launcher shows: the palette or a resume list. Owns items, query and selection; the
/// content view renders it and routes keys.
@MainActor
class LauncherPage {
    private(set) var items: [LauncherItem] = []
    private(set) var selected = -1
    private(set) var query = ""
    /// Data arrived asynchronously and `items` changed.
    var onChange: (() -> Void)?

    var placeholder: String { "" }
    var showsBack: Bool { false }
    var showsAccounts: Bool { false }
    var hints: [(String, String)] { [] }
    var cancelTitle: String { "Cancel" }
    var primaryTitle: String { "Open" }
    var primaryEnabled: Bool { selectedRow != nil }
    var emptyState: (symbol: String, title: String, message: String)? { nil }
    /// List height the page would like with an empty query (the sheet height is chosen from it once).
    var naturalListHeight: CGFloat { items.reduce(0) { $0 + $1.height } }
    /// The empty-query list's item heights once its data has landed (`isRow` false for headers), for
    /// ending the sheet on a whole row.
    var expectedItemHeights: [(height: CGFloat, isRow: Bool)] { items.map { ($0.height, $0.row != nil) } }

    var selectedRow: LauncherRow? { items.indices.contains(selected) ? items[selected].row : nil }

    func setQuery(_ q: String) {
        query = q.trimmingCharacters(in: .whitespaces)
        rebuild(keepKey: nil)
    }

    /// Subclasses: recompute `items` for `query`, then call `setItems`.
    func rebuild(keepKey: String?) {}

    func setItems(_ new: [LauncherItem], select: Int) {
        items = new
        selected = items.indices.contains(select) && items[select].row != nil ? select : (items.firstIndex { $0.row != nil } ?? -1)
        selectionChanged()
    }

    func select(_ i: Int) {
        guard items.indices.contains(i), items[i].row != nil, i != selected else { return }
        selected = i
        selectionChanged()
    }

    func move(_ step: Int) {
        let rows = items.indices.filter { items[$0].row != nil }
        guard !rows.isEmpty else { return }
        let pos = rows.firstIndex(of: selected) ?? (step > 0 ? -1 : rows.count)
        select(rows[max(0, min(rows.count - 1, pos + step))])
    }

    /// The item index of the nth (1-based) row, for ⌘1–9.
    func nthRow(_ n: Int) -> Int? {
        var k = 0
        for (i, it) in items.enumerated() where it.row != nil {
            k += 1
            if k == n { return i }
        }
        return nil
    }

    var selectedKey: String? { items.indices.contains(selected) ? items[selected].key : nil }

    func selectionChanged() {}
    /// Return, the primary button, a click (clickCount 2 for a double click) or ⌘1–9 (`force`).
    func activate(clickCount: Int, force: Bool = false) {}
    /// "Resume ⌘R" on a row.
    func accessory(_ i: Int) {}
    /// ⇥ / ⇧⇥. Return false to let the field handle it.
    func tab(_ step: Int) -> Bool { true }
    /// Esc with an empty query. Return false to let the host handle it.
    func cancel() -> Bool { false }
}

// MARK: - The palette page

/// Query, "Jump to" running sessions, "Projects", "Recent sessions" (past sessions on every account),
/// "Choose folder…" and the "Run on" account cards. ↑↓ selects, ⇥/⇧⇥ cycles accounts, ↵ jumps, starts
/// or resumes, ⌘1–9 picks the Nth result, ⌘R opens a project's resume list, esc cancels.
@MainActor
final class LauncherPalette: LauncherPage {
    enum Kind {
        case session(LauncherSession)
        case project(String)
        case past(PastSession)
        case choose
        /// "New project…": the New project sheet, with what was typed as its name.
        case create
        /// G7: start from an issue in `folder` (nil: ask which folder it's cloned in).
        case issue(GitHubIssue, folder: String?)
        /// G7: the issue is loading or couldn't be read (nothing to start).
        case note
    }

    /// One searchable thing, with its search keys precomputed once per data load.
    final class Entry {
        let kind: Kind
        let key: String
        /// Name-like fields: a match here beats any path or prompt match.
        let names: [FuzzyText]
        /// A path (any match) or a prompt (`prose`: only tight matches count).
        let extra: FuzzyText?
        let prose: Bool
        let order: Int
        var running = 0
        private let make: (Entry) -> LauncherRow
        lazy var row: LauncherRow = make(self)
        /// The row again from current state (T5: a project was pinned or unpinned).
        func remake() { row = make(self) }

        init(kind: Kind, key: String, names: [FuzzyText], extra: FuzzyText?, prose: Bool = false, order: Int, make: @escaping (Entry) -> LauncherRow) {
            self.kind = kind
            self.key = key
            self.names = names
            self.extra = extra
            self.prose = prose
            self.order = order
            self.make = make
        }

        func score(_ needle: FuzzyNeedle) -> Int? {
            var best: Int?
            for n in names { if let s = Fuzzy.score(needle, n) { best = max(best ?? .min, s) } }
            if let best { return 10_000 + best }
            guard let extra else { return nil }
            return Fuzzy.score(needle, extra, prose: prose)
        }
    }

    var onStart: ((Account, String) -> Void)?
    var onJump: ((UUID) -> Void)?
    var onResume: ((Account, String, String) -> Void)?
    var onChooseFolder: (() -> Void)?
    var onNewProject: ((_ name: String) -> Void)?
    var onResumeList: ((String) -> Void)?
    /// A start failed before the session opened (worktree creation): the host shows the message.
    var onError: ((String) -> Void)?
    /// `busy` changed (a worktree is being created): the host refreshes the primary button.
    var onBusyChange: (() -> Void)?
    /// Whether the launcher is still up. A worktree that lands after it closed doesn't start a session.
    var isActive: (() -> Bool)?

    static let emptyProjects = 12
    static let emptyRecents = 8
    static let sectionCap = 50

    private weak var data: LauncherData?
    private(set) var accounts: [Account] = []
    private(set) var limits: [Limit?] = []
    private(set) var accountIdx = 0
    private var manualIdx: Int?
    private var preferredProject: String?
    private var extraFolders: [String] = []
    private var sessions: [LauncherSession] = []
    private var recents: [PastSession] = []
    private(set) var recentsLoaded = false
    private var sessionEntries: [Entry] = []
    private var projectEntries: [Entry] = []
    private var pastEntries: [Entry] = []
    private lazy var chooseEntry = Entry(kind: .choose, key: "choose", names: [], extra: nil, order: 0) { _ in
        LauncherRow(key: "choose", title: "Choose folder…", lead: .symbol("folder"))
    }
    /// Its row is remade with the query ("New project “my idea”…").
    private lazy var createEntry = Entry(kind: .create, key: "create", names: [], extra: nil, order: 0) { [weak self] _ in
        let name = self?.newProjectName ?? ""
        return LauncherRow(key: "create", title: name.isEmpty ? "New project…" : "New project “\(LauncherFormat.clip(name, 40))”…", lead: .symbol("plus"))
    }
    /// The query as a project name; empty for a typed path, which "Choose folder…" and the path row cover.
    var newProjectName: String {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.hasPrefix("/") || q.hasPrefix("~") ? "" : q
    }
    private var entryByKey: [String: Entry] = [:]
    private(set) var lastScores: [String: Int] = [:]

    // G4: "New worktree" for the selected project or issue folder.
    private(set) var worktreeOn = false
    private(set) var branch = ""
    private var branchEdited = false
    /// What the prefilled branch name was made for ("p:<folder>", "i:<url>"), so moving the selection renames it.
    private var branchContext = ""
    /// "Creating worktree…" while one is being made; nothing else starts meanwhile.
    private(set) var busy: String?

    // G7: an issue link in the query.
    private(set) var issueRef: IssueRef?
    private(set) var issueFetch: IssueStart.Fetch = .loading
    /// Local folders whose remote is the issue's repository; nil until matched.
    private(set) var issueFolders: [String]?
    /// "Choose the folder…" was picked for this issue: the folder that comes back (add(folder:)) starts it.
    private var pendingIssuePick: GitHubIssue?
    static let issueSymbol = "smallcircle.filled.circle"

    init(data: LauncherData, project: String?) {
        self.data = data
        preferredProject = project
        super.init()
        reload()
        data.loadRecentSessions { [weak self] list in
            guard let self else { return }
            self.recents = list
            self.recentsLoaded = true
            self.buildEntries()
            self.rebuild(keepKey: self.selectedKey)
            self.onChange?()
        }
    }

    override var placeholder: String { "Search projects and sessions, or start Claude in…" }
    override var showsAccounts: Bool { !accounts.isEmpty }
    override var hints: [(String, String)] {
        // Holding ⌘ shows the ⌘1–9 caps anyway; while the worktree toggle is there, its key takes that slot.
        var h = worktreeOffer != nil ? [("↑↓", "select"), ("⇥", "account"), ("⌘B", "worktree"), ("⌘R", "resume")]
            : [("↑↓", "select"), ("⇥", "account"), ("⌘1–9", "pick"), ("⌘R", "resume")]
        // T5: a project can be pinned to the sidebar from here (shown when it fits).
        if case .project(let p)? = selectedKind { h.append(("⌘P", PinnedProjects.isPinned(p) ? "unpin" : "pin")) }
        return h
    }

    /// Re-reads the data (the live snapshot changed while open). Keeps query and selection.
    func reload() {
        guard let data else { return }
        accounts = data.accounts
        limits = accounts.map { data.fiveHour($0) }
        sessions = data.liveSessions
        if recents.isEmpty { recents = data.cachedRecentSessions }
        buildEntries()
        rebuild(keepKey: selectedKey)
    }

    /// The folder an issue is cloned in ("choose the folder it's cloned in" came back): start there.
    func startPendingIssue(in folder: String) -> Bool {
        guard let i = pendingIssuePick, issueRef == i.ref else { return false }
        pendingIssuePick = nil
        startIssue(i, in: folder)
        return true
    }

    func add(folder: String) {
        extraFolders.removeAll { $0 == folder }
        extraFolders.insert(folder, at: 0)
        preferredProject = folder
        buildEntries()
        setQuery("")
    }

    /// The list height with no query: the sheet is sized from it once. While the first scan of past
    /// sessions is still out, assume they'll fill the list so the sheet doesn't grow under the user.
    override var naturalListHeight: CGFloat {
        let h = super.naturalListHeight
        guard pastPending || (!recentsLoaded && pastEntries.isEmpty && !(data?.hasCachedRecentSessions ?? false)) else { return h }
        return h + DT.Size.sectionHeader + CGFloat(Self.emptyRecents) * DT.Size.row
    }

    override var expectedItemHeights: [(height: CGFloat, isRow: Bool)] {
        let now = super.expectedItemHeights
        guard pastPending || (!recentsLoaded && pastEntries.isEmpty && !(data?.hasCachedRecentSessions ?? false)), !now.isEmpty else { return now }
        // Recent sessions will land between the projects and "New project…" / "Choose folder…".
        let actions = min(2, now.count)
        var out: [(height: CGFloat, isRow: Bool)] = Array(now.dropLast(actions))
        out.append((DT.Size.sectionHeader, false))
        for _ in 0..<Self.emptyRecents { out.append((DT.Size.row, true)) }
        out += now.suffix(actions)
        return out
    }

    // MARK: entries

    private func buildEntries() {
        let liveCount = Dictionary(sessions.filter { !$0.isShell }.map { ($0.cwd, 1) }, uniquingKeysWith: +)
        let multiAccount = accounts.count > 1
        sessionEntries = sessions.enumerated().map { i, s in
            Entry(kind: .session(s), key: "s:" + s.id.uuidString,
                  names: [FuzzyText(s.name), FuzzyText(s.projectName), FuzzyText(s.account?.displayName ?? "")],
                  extra: FuzzyText(Fmt.shortPath(s.cwd)), order: i) { _ in
                let status: MStatus = s.isShell ? .shell : {
                    switch s.status {
                    case .working: return .working
                    case .waiting: return .waiting
                    case .idle: return .idle
                    case .exited: return .exited
                    }
                }()
                // Design r3 (P2-11): the age column (as in the sidebar) tells same-named rows apart ("zsh"
                // twice), and a trailing 16 pt avatar, without the name, shows whose session it is when
                // there is more than one account.
                var row = LauncherRow(key: "s:" + s.id.uuidString, title: s.name,
                                      subtitle: s.projectName, time: s.startedAt.map { Fmt.age(since: $0) },
                                      lead: .status(status))
                row.avatar = multiAccount ? s.account : nil
                return row
            }
        }

        // Projects, recent first: extra (chosen) folders, the data's order, live folders, then the folders
        // of recent past sessions.
        var seen = Set<String>()
        var folders: [String] = []
        for p in extraFolders + (data?.projects ?? []) + sessions.map(\.cwd) + recents.map(\.cwd) where !p.isEmpty && seen.insert(p).inserted {
            folders.append(p)
        }
        if let p = preferredProject, seen.insert(p).inserted { folders.insert(p, at: 0) }
        projectEntries = folders.enumerated().map { i, p in
            let resumable = data?.hasHistory(p) != false
            let e = Entry(kind: .project(p), key: "p:" + p, names: [FuzzyText(SessionStore.projectName(p))],
                          extra: FuzzyText(Fmt.shortPath(p)), order: i) { e in
                LauncherRow(key: "p:" + p, title: SessionStore.projectName(p), subtitle: LauncherFormat.clipMiddle(Fmt.shortPath(p), 44),
                            detail: Self.projectDetail(p, running: e.running), lead: .symbol("folder"),
                            resumeAccessory: resumable)
            }
            e.running = liveCount[p] ?? 0
            return e
        }

        indexEntries()
        loadPastEntries()
    }

    /// "pinned · 2 running": a project row's muted right-hand text (T5 adds "pinned").
    static func projectDetail(_ folder: String, running: Int) -> String? {
        let parts = [PinnedProjects.isPinned(folder) ? "pinned" : nil, running > 0 ? "\(running) running" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// T5: ⌘P (or a project row's right-click menu) pins the selected project to the sidebar, or unpins it.
    /// nil when the selection isn't a project. Only that row is rebuilt.
    @discardableResult
    func togglePin() -> Bool? {
        guard case .project(let p)? = selectedKind else { return nil }
        let on = PinnedProjects.toggle(p)
        entryByKey["p:" + p]?.remake()
        rebuild(keepKey: selectedKey)
        return on
    }

    private func indexEntries() {
        entryByKey = [:]
        for e in sessionEntries + projectEntries + pastEntries + [createEntry, chooseEntry] { entryByKey[e.key] = e }
    }

    /// Past sessions' search keys (hundreds of prompts) are built off the main thread and cached across
    /// opens by the list's fingerprint, so opening the launcher never pays for them twice, and never on
    /// the main thread (9b.6). The palette shows live sessions and projects first; past sessions join
    /// the results the moment their entries land (well under a frame later on a warm cache).
    private static var pastCache: (key: String, entries: [Entry])?
    private static let entryQueue = DispatchQueue(label: "mochi.launcher.entries", qos: .userInitiated)
    private(set) var pastPending = false
    private var pastToken = 0

    private func loadPastEntries() {
        // The ones open in a Mochi tab are already under "Jump to".
        let inTabs = Set(recents.filter { $0.isLive && data?.tabId(forClaudeSession: $0.sessionId) != nil }.map(\.path))
        let list = recents
        let key = "\(list.count)|\(list.first?.path ?? "")|\(list.first?.modified.timeIntervalSince1970 ?? 0)|"
            + "\(list.last?.path ?? "")|\(list.filter(\.isLive).map(\.path).joined(separator: ","))|\(inTabs.sorted().joined(separator: ","))"
        pastToken += 1
        if let c = Self.pastCache, c.key == key {
            pastEntries = c.entries
            pastPending = false
            indexEntries()
            return
        }
        if list.isEmpty { pastEntries = []; pastPending = false; return }
        pastPending = true
        let token = pastToken
        Self.entryQueue.async {
            let entries = Self.makePastEntries(list, excluding: inTabs)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    Self.pastCache = (key, entries)
                    guard let self, token == self.pastToken else { return }
                    self.pastEntries = entries
                    self.pastPending = false
                    self.indexEntries()
                    self.rebuild(keepKey: self.selectedKey)
                    self.onChange?()
                }
            }
        }
    }

    nonisolated private static func makePastEntries(_ list: [PastSession], excluding: Set<String>) -> [Entry] {
        var out: [Entry] = []
        out.reserveCapacity(list.count)
        for (i, s) in list.enumerated() where !excluding.contains(s.path) {
            let title = LauncherFormat.oneLine(s.title ?? s.firstPrompt ?? s.sessionId)
            let project = SessionStore.projectName(s.cwd)
            // An untitled session's prompt is prose (tight matches only), never a name.
            let names = (s.title == nil ? [] : [FuzzyText(title)]) + [FuzzyText(project), FuzzyText(s.account.displayName)]
            out.append(Entry(kind: .past(s), key: "r:" + s.path, names: names,
                             extra: s.firstPrompt.map { FuzzyText($0) }, prose: true, order: i) { _ in
                LauncherRow(key: "r:" + s.path, title: title, subtitle: project, time: LauncherFormat.relative(s.modified),
                            lead: .symbol("clock.arrow.circlepath"), account: s.account,
                            live: s.isLive ? "live elsewhere" : nil)
            })
        }
        return out
    }

    // MARK: rows

    override func rebuild(keepKey: String?) {
        if let ref = IssueStart.parse(query) { rebuildIssue(ref, keepKey: keepKey); return }
        issueRef = nil
        pendingIssuePick = nil
        let needle = Fuzzy.prepare(query)
        var jump: [(Entry, Int)], projs: [(Entry, Int)], pasts: [(Entry, Int)]
        var scores: [String: Int] = [:]

        if needle.isEmpty {
            jump = sessionEntries.map { ($0, 0) }
            var p = Array(projectEntries.prefix(Self.emptyProjects))
            if let pref = preferredProject, !p.contains(where: { $0.key == "p:" + pref }), let e = entryByKey["p:" + pref] { p.insert(e, at: 0) }
            projs = p.map { ($0, 0) }
            pasts = pastEntries.prefix(Self.emptyRecents).map { ($0, 0) }
        } else {
            func ranked(_ list: [Entry]) -> [(Entry, Int)] {
                var out: [(Entry, Int)] = []
                for e in list { if let s = e.score(needle) { out.append((e, s)) } }
                out.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.order < $1.0.order }
                return Array(out.prefix(Self.sectionCap))
            }
            jump = ranked(sessionEntries)
            projs = ranked(projectEntries)
            pasts = ranked(pastEntries)
            // A typed path to a real folder becomes a project of its own, on top.
            if query.hasPrefix("/") || query.hasPrefix("~") {
                let expanded = (query as NSString).expandingTildeInPath
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
                    projs.removeAll { $0.0.key == "p:" + expanded }
                    let resumable = data?.hasHistory(expanded) != false
                    let e = entryByKey["p:" + expanded] ?? Entry(kind: .project(expanded), key: "p:" + expanded,
                                                                 names: [], extra: nil, order: -1) { _ in
                        LauncherRow(key: "p:" + expanded, title: SessionStore.projectName(expanded),
                                    subtitle: Fmt.shortPath(expanded), lead: .symbol("folder"), resumeAccessory: resumable)
                    }
                    entryByKey[e.key] = e
                    projs.insert((e, 20_000), at: 0)
                }
            }
            for (e, s) in jump + projs + pasts { scores[e.key] = max(scores[e.key] ?? .min, s) }
        }
        lastScores = scores

        var out: [LauncherItem] = []
        if !jump.isEmpty { out.append(.header("Jump to", count: nil)); out += jump.map { .row($0.0.row) } }
        if !projs.isEmpty { out.append(.header("Projects", count: nil)); out += projs.map { .row($0.0.row) } }
        if !pasts.isEmpty { out.append(.header("Recent sessions", count: nil)); out += pasts.map { .row($0.0.row) } }
        createEntry.remake()
        out.append(.row(createEntry.row))
        out.append(.row(chooseEntry.row))

        var sel = -1
        if let keepKey, let i = out.firstIndex(where: { $0.key == keepKey }), needle.isEmpty || scores[keepKey] != nil {
            sel = i
        } else if needle.isEmpty {
            let pref = preferredProject.flatMap { p in out.firstIndex { $0.key == "p:" + p } }
            sel = pref ?? out.firstIndex { $0.key.hasPrefix("p:") } ?? -1
        } else {
            // Best score wins; on a tie a project beats a live session beats a past one (the palette starts things).
            var best = Int.min
            for (i, it) in out.enumerated() {
                guard let s = scores[it.key] else { continue }
                let bonus = it.key.hasPrefix("p:") ? 2 : it.key.hasPrefix("s:") ? 1 : 0
                let adj = s * 4 + bonus
                if adj > best { best = adj; sel = i }
            }
        }
        setItems(out, select: sel)
    }

    private var selectedEntry: Entry? { selectedRow.flatMap { entryByKey[$0.key] } }

    var selectedKind: Kind? { selectedEntry?.kind }

    var selectedProject: String? {
        if case .project(let p)? = selectedKind { return p }
        if case .issue(_, let f?)? = selectedKind { return f }
        return nil
    }

    override func selectionChanged() {
        switch selectedKind {
        case .project(let p)?: accountIdx = manualIdx ?? defaultAccount(for: p)
        case .past(let s)?: if let i = accounts.firstIndex(where: { $0.id == s.account.id }) { accountIdx = i }
        case .issue(_, let f?)?: accountIdx = manualIdx ?? defaultAccount(for: f)
        default: if let manualIdx { accountIdx = manualIdx }
        }
        syncBranch()
    }

    // MARK: worktree (G4)

    /// The selected row can start in a new worktree: a project, or an issue (its folder may be chosen later).
    /// `available` is false only once its folder is known not to be in a git repository.
    var worktreeOffer: (folder: String?, available: Bool)? {
        switch selectedKind {
        case .project(let p)?: return (p, GitWorktree.isRepo(p) ?? true)
        case .issue(_, let f)?: return (f, f.map { GitWorktree.isRepo($0) ?? true } ?? true)
        default: return nil
        }
    }

    /// ⌘B or the toggle.
    func setWorktree(_ on: Bool) {
        guard let offer = worktreeOffer, offer.available || !on else { NSSound.beep(); return }
        worktreeOn = on
        syncBranch()
    }

    /// The branch field was edited. Back to empty means "use the default" again.
    func setBranch(_ text: String) {
        branch = text.trimmingCharacters(in: .whitespaces)
        branchEdited = !branch.isEmpty
        if !branchEdited { branchContext = ""; syncBranch() }
    }

    /// Prefills the branch for the selection (unless the user typed one) and checks, off the main thread, that
    /// the selected folder is in a repository (the toggle disables itself if not).
    private func syncBranch() {
        guard let offer = worktreeOffer else { return }
        if !offer.available { worktreeOn = false }
        if let f = offer.folder, GitWorktree.isRepo(f) == nil {
            GitWorktree.probeRepo(f) { [weak self] isRepo in
                guard let self, !isRepo, self.worktreeOffer?.folder == f else { return }
                self.worktreeOn = false
                self.onChange?()
            }
        }
        // The name is only shown (and made) while the toggle is on: nothing extra per keystroke otherwise.
        guard worktreeOn else { return }
        var context = "p:" + (offer.folder ?? "")
        var issue: (Int, String)?
        if case .issue(let i, _)? = selectedKind { context = "i:" + i.ref.url; issue = (i.ref.number, i.title) }
        guard !branchEdited, context != branchContext else { return }
        branchContext = context
        branch = GitWorktree.defaultBranch(issue: issue)
    }

    /// Starts Claude in `folder`, or in a new worktree of it when the toggle is on (created off the main
    /// thread; the launcher stays up meanwhile and shows any error). `prompt` is queued as the first prompt (G7).
    private func start(in folder: String, account: Account, prompt: (lead: String, text: String, label: String)?) {
        data?.setLastAccount(account.id, for: folder)
        guard worktreeOn else {
            if let prompt { FirstPrompt.queue(prompt.text, label: prompt.label, lead: prompt.lead, for: folder) }
            onStart?(account, folder)
            return
        }
        guard busy == nil else { return }
        busy = "Creating worktree…"
        onBusyChange?()
        GitWorktree.create(from: folder, branch: branch.isEmpty ? GitWorktree.defaultBranch() : branch, autoSuffix: !branchEdited) { [weak self] result in
            guard let self else { return }
            self.busy = nil
            self.onBusyChange?()
            switch result {
            case .success(let made):
                guard self.isActive?() ?? true else { return }
                if let prompt { FirstPrompt.queue(prompt.text, label: prompt.label, lead: prompt.lead, for: made.cwd) }
                self.data?.setLastAccount(account.id, for: made.cwd)
                self.onStart?(account, made.cwd)
            case .failure(let e):
                self.onError?(e.text)
            }
        }
    }

    // MARK: issue (G7)

    /// The palette for a pasted issue link: the issue (loading, failed, or one row per local folder of its
    /// repository, else one that asks for the folder), then "Choose folder…".
    private func rebuildIssue(_ ref: IssueRef, keepKey: String?) {
        if ref != issueRef {
            issueRef = ref
            issueFetch = .loading
            issueFolders = nil
            pendingIssuePick = nil
            IssueStart.fetch(ref) { [weak self] r in
                guard let self, self.issueRef == ref else { return }
                self.issueFetch = r
                self.rebuild(keepKey: self.selectedKey)
                self.onChange?()
            }
            var candidates: [String] = []
            for e in projectEntries { if case .project(let p) = e.kind { candidates.append(p) } }
            IssueStart.folders(for: ref.slug, among: candidates) { [weak self] found in
                guard let self, self.issueRef == ref else { return }
                self.issueFolders = found
                self.rebuild(keepKey: self.selectedKey)
                self.onChange?()
            }
        }
        let repo = "\(ref.owner)/\(ref.repo)"
        var out: [LauncherItem] = [.header("GitHub issue", count: nil)]
        func add(_ key: String, _ kind: Kind, _ row: LauncherRow) {
            entryByKey[key] = Entry(kind: kind, key: key, names: [], extra: nil, order: 0) { _ in row }
            out.append(.row(row))
        }
        switch issueFetch {
        case .loading:
            add("i:note", .note, LauncherRow(key: "i:note", title: "Issue #\(ref.number)", subtitle: repo + " · loading…",
                                             lead: .symbol(Self.issueSymbol), dimmed: true))
        case .failed(let message):
            add("i:note", .note, LauncherRow(key: "i:note", title: "Couldn't load issue #\(ref.number)", subtitle: message,
                                             lead: .symbol("exclamationmark.triangle"), dimmed: true))
        case .loaded(let issue):
            let title = LauncherFormat.clip("Start from issue #\(ref.number): " + LauncherFormat.oneLine(issue.title), 70)
            if let folders = issueFolders, !folders.isEmpty {
                for f in folders.prefix(3) {
                    add("i:" + f, .issue(issue, folder: f), LauncherRow(key: "i:" + f, title: title,
                                                                        subtitle: SessionStore.projectName(f) + " · " + LauncherFormat.clipMiddle(Fmt.shortPath(f), 36),
                                                                        lead: .symbol(Self.issueSymbol)))
                }
            } else {
                // Not matched yet (a few file reads) or not cloned in a recent project: the row asks for the folder.
                add("i:choose", .issue(issue, folder: nil), LauncherRow(key: "i:choose", title: title,
                                                                         subtitle: repo + (issueFolders == nil ? "" : " · choose the folder it’s cloned in"),
                                                                         lead: .symbol(Self.issueSymbol)))
            }
        }
        entryByKey[chooseEntry.key] = chooseEntry
        out.append(.row(chooseEntry.row))
        lastScores = [:]
        let keep = keepKey.flatMap { k in out.firstIndex { $0.key == k } }
        setItems(out, select: keep ?? 1)
    }

    private func startIssue(_ issue: GitHubIssue, in folder: String) {
        guard accounts.indices.contains(accountIdx) else { return }
        let p = IssueStart.prompt(for: issue)
        start(in: folder, account: accounts[accountIdx], prompt: (p.lead, p.details, "Issue #\(issue.ref.number)"))
    }

    // MARK: accounts

    func percent(_ i: Int) -> Double? { limits.indices.contains(i) ? limits[i]?.percent : nil }
    func exhausted(_ i: Int) -> Bool { (percent(i) ?? 0) >= 100 }
    func login(_ i: Int) -> LoginProblem? { accounts.indices.contains(i) ? AccountLogin.problem(for: accounts[i]) : nil }
    /// Fit to be picked for the user: not out of usage, and its login works.
    private func usable(_ i: Int) -> Bool { !exhausted(i) && login(i) == nil }

    func lastUsed(for folder: String?) -> Int? {
        guard let folder, let id = data?.lastAccount(for: folder) else { return nil }
        return accounts.firstIndex { $0.id == id }
    }

    var headroom: Int? {
        let open = accounts.indices.filter(usable)
        return open.min { (percent($0) ?? 0) < (percent($1) ?? 0) }
    }

    /// The project's last-used account, else the default set on the Accounts page, else the one with
    /// the most 5-hour headroom; never one that's out of usage or needs a login while another account works.
    func defaultAccount(for folder: String) -> Int {
        if let i = lastUsed(for: folder), usable(i) { return i }
        if let id = AccountPrefs.defaultAccountId, let i = accounts.firstIndex(where: { $0.id == id }), usable(i) { return i }
        return headroom ?? accounts.indices.first { login($0) == nil } ?? 0
    }

    /// The tag under an account card: why it is (or could be) the choice.
    func tag(_ i: Int) -> String? {
        // Review r3 P3-9: no claim about an account whose usage isn't known yet.
        guard accounts.indices.contains(i), percent(i) != nil else { return nil }
        if exhausted(i) { return "limit reached" }
        if case .past(let s)? = selectedKind { return accounts[i].id == s.account.id ? "owns this session" : nil }
        if i == lastUsed(for: selectedProject) { return "last used" }
        if accounts.count > 1, let id = AccountPrefs.defaultAccountId, accounts[i].id == id { return "default" }
        if accounts.count > 1, i == headroom { return "most headroom" }
        return nil
    }

    func chooseAccount(_ i: Int) {
        guard accounts.indices.contains(i) else { return }
        if case .past? = selectedKind { NSSound.beep(); return }   // a transcript resumes on its own account
        manualIdx = i
        accountIdx = i
    }

    override func tab(_ step: Int) -> Bool {
        guard !accounts.isEmpty else { return true }
        chooseAccount((accountIdx + step + accounts.count) % accounts.count)
        return true
    }

    // MARK: actions

    override var primaryTitle: String {
        switch selectedKind {
        case .session(let s)?: return "Jump to \(LauncherFormat.clip(s.name, 26))"
        case .project(let p)?:
            if let busy { return busy }
            if worktreeOn { return "Start in new worktree" }
            // QA R-10: with several accounts the button names the one it starts on (the project is the selected row).
            if login(accountIdx) != nil { return "Log in on \(LauncherFormat.clip(accounts[accountIdx].displayName, 16))" }
            if accounts.count > 1, accounts.indices.contains(accountIdx) {
                return "Start on \(LauncherFormat.clip(accounts[accountIdx].displayName, 16))"
            }
            return "Start in \(LauncherFormat.clip(SessionStore.projectName(p), 26))"
        case .past(let s)?:
            if s.isLive { return "Running outside \(AppName.shown)" }
            return "Resume on \(LauncherFormat.clip(s.account.displayName, 16))"
        case .choose?: return "Choose folder…"
        case .create?: return "New project…"
        case .issue(let i, _)?: return worktreeOn ? "Start #\(i.ref.number) in new worktree" : "Start from issue #\(i.ref.number)"
        case .note?, nil: return "Start"
        }
    }

    override var primaryEnabled: Bool {
        if busy != nil { return false }
        if case .past(let s)? = selectedKind, s.isLive { return false }
        if case .note? = selectedKind { return false }
        return selectedRow != nil
    }

    override var emptyState: (symbol: String, title: String, message: String)? {
        guard !query.isEmpty, items.allSatisfy({ $0.key == "create" || $0.key == "choose" }) else { return nil }
        return ("magnifyingglass", "No matches", "Nothing matches “\(query)”. Make it a new project, or choose a folder.")
    }

    override func activate(clickCount: Int, force: Bool = false) {
        guard let kind = selectedKind, busy == nil else { return }
        switch kind {
        case .session(let s): onJump?(s.id)
        case .project(let p):
            // A single click picks the project (so an account can be chosen); a double click, ↵ or ⌘N starts.
            guard clickCount != 1 || force else { return }
            guard accounts.indices.contains(accountIdx) else { return }
            start(in: p, account: accounts[accountIdx], prompt: nil)
        case .past(let s):
            // Same rule as projects (review r5 finding 33): a click picks the row, a double click or ↵
            // resumes, so a stray click never starts Claude on an account.
            guard clickCount != 1 || force else { return }
            if s.isLive { NSSound.beep(); return }
            data?.setLastAccount(s.account.id, for: s.cwd)
            onResume?(s.account, s.sessionId, s.cwd)
        case .choose: onChooseFolder?()
        case .create: onNewProject?(newProjectName)
        case .issue(let i, let folder):
            guard clickCount != 1 || force else { return }
            if let folder { startIssue(i, in: folder) } else { pendingIssuePick = i; onChooseFolder?() }
        case .note: NSSound.beep()
        }
    }

    override func accessory(_ i: Int) {
        select(i)
        openResumeForSelection()
    }

    /// ⌘R: the resume list for the selected project, or for the selected session's folder.
    func openResumeForSelection() {
        switch selectedKind {
        case .project(let p)?: onResumeList?(p)
        case .session(let s)?: onResumeList?(s.cwd)
        case .past(let s)?: onResumeList?(s.cwd)
        default: NSSound.beep()
        }
    }

    /// The tab id of the highlighted live session, for restoring its priority ahead of a jump (V8).
    var highlightedTab: UUID? {
        if case .session(let s)? = selectedKind { return s.id }
        return nil
    }

}
