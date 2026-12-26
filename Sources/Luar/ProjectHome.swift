import AppKit

// T3 (spec 9c.3): the project home sheet.
//
// The `+` on a project row (and ⌘N while in a project) opens this sheet for that one folder instead of the
// global ⌘K launcher. It is the launcher's grammar narrowed to a project: one field, one virtualised list
// (LauncherListView, pooled MRow views), the "Run on" account cards and the footer, on one MSheet surface
// (DESIGN.md §3b) whose title is the project's name.
//
//   project name                                                    ×      MSheet title
//   ~/path/to/project                  ⎇ main ↑1 ±3   #12 ●  pin        path + git (read-only), T5 pin button
//   [ Type a first prompt, paste an issue link, or search past sessions ]
//   + New session “the typed prompt”                                       ↵ starts it
//   ↶ Continue last  title                              3h ago  (acct)     ⌘L
//   Running now                                                            Mochi tabs here, outside ones
//   Past sessions                                                    12    this folder, every account
//   Run on                                         New worktree ( )       cards with 5-hour usage
//   ↑↓ select  ⇥ account  ⌘P pin  ⌘L continue last        [Cancel] [Start on Work ↵]
//
// The field is the first prompt and the filter at once: typing narrows the past sessions, and Return on the
// "New session" row (selected by default) starts Claude with that text queued as the first prompt
// (FirstPrompt: pasted into Claude's input for the user to send, as G7 does). A GitHub issue link in the field
// turns that row into "Start from issue #n". ↑↓ moves, ⇥ cycles the account, Return or a click starts,
// resumes (on the transcript's own account) or jumps; Esc clears the field, then closes.
//
// MainWindow.showProjectHome presents it in the window's one sheet (id "project:<path>"), so ⌘W, Esc, other
// sheets and the overlay checks treat it like every other sheet. "This project" is the sidebar's grouping: the
// folder plus its repository's worktrees (GitWorktree.projectKey); a past session resumes in its own folder.
//
// Remembered per project: the last account (LauncherDefaults, shared with ⌘K), the worktree choice and the
// pinned sessions (UserDefaults `projectHomeWorktree.<path>`, `projectHomePinned.<path>`).
//
// Felt performance (9b.6, 9b.7): one content view is kept and reset per open (like the launcher), so an open
// builds no views; everything on screen at the first frame comes from memory (accounts, usage, live tabs, the
// launcher's cached recents for this folder, GitStatusCenter's cache or this sheet's last git read). The
// folder's full past-session scan and a git read for folders without an open tab run off the main thread and
// fill in place. The sheet's height is chosen once per open, so nothing that lands later moves it.

// MARK: - Entry points

@MainActor
enum ProjectHome {
    /// What the sheet asks its host to do. The sheet is already dismissed when these run.
    struct Actions {
        var start: (_ account: Account, _ folder: String) -> Void
        /// `folder` is the transcript's own folder (a worktree session resumes in its worktree).
        var resume: (_ account: Account, _ sessionId: String, _ folder: String) -> Void
        var jump: (_ tabId: UUID) -> Void
        /// A background session (`--bg`): opened as a `claude attach` tab.
        var attach: ((_ session: OutsideSession) -> Void)?
        /// A live tab is highlighted: restore its full priority before the jump lands (V8, 9b.6).
        var highlight: ((_ tabId: UUID) -> Void)?

        init(start: @escaping (Account, String) -> Void, resume: @escaping (Account, String, String) -> Void,
             jump: @escaping (UUID) -> Void, attach: ((OutsideSession) -> Void)? = nil, highlight: ((UUID) -> Void)? = nil) {
            self.start = start
            self.resume = resume
            self.jump = jump
            self.attach = attach
            self.highlight = highlight
        }
    }

    static var width: CGFloat { DT.Space.s32 * 20 }
    /// The MainWindow sheet id for a folder's home.
    static func sheetId(_ project: String) -> String { "project:" + project }

    private static weak var sheet: MSheet?
    /// One content view, reset on each open (building it per open would cost what the launcher's did).
    private static var kept: ProjectHomeContent?
    /// The open sheet's content; nil once it is dismissed.
    static var current: ProjectHomeContent? {
        guard let sheet, MSheet.current === sheet, let kept, kept.isShowing else { return nil }
        return kept
    }
    static var isOpen: Bool { current != nil }
    /// Last git read per folder for folders GitStatusCenter doesn't watch (no tab open there). nil value: not a repo.
    static var gitCache: [String: GitChipState?] = [:]

    /// The kept content, reset to be `project`'s home. The host puts it in its sheet and calls `attached`.
    static func prepare(project: String, data: LauncherData, outside: [OutsideSession], actions: Actions) -> ProjectHomeContent {
        BenchProbe.mark("projecthome.prepare")
        let content = kept ?? ProjectHomeContent()
        kept = content
        content.reset(project: project, data: data, outside: outside, actions: actions)
        return content
    }

    /// The sheet the host presented `prepare`'s content in.
    static func attached(_ s: MSheet?) { sheet = s }

    /// `prepare` wired to the main window: its live data, starting and resuming through `startSession`,
    /// jumping with `select`, background sessions through `attachBackground`.
    static func prepare(project: String, in wc: MainWindowController) -> ProjectHomeContent {
        let data = LiveLauncherData(store: MainWindowController.store, sessions: wc.sessions, preferredFolders: [project])
        let actions = Actions(
            start: { [weak wc] account, folder in wc?.startSession(account: account, folder: folder) },
            resume: { [weak wc] account, id, folder in wc?.startSession(account: account, folder: folder, resume: id) },
            jump: { [weak wc] id in wc?.select(id) },
            attach: { [weak wc] o in wc?.attachBackground(o) },
            highlight: { [weak wc] id in wc?.tabs.prewake(id) })
        return prepare(project: project, data: data, outside: wc.sessions.snapshot.outside, actions: actions)
    }

    /// The project a session or tab in `cwd` belongs to, as the sidebar groups it (a worktree belongs to its
    /// repository's folder, GitWorktree.projectKey).
    static func project(forCwd cwd: String) -> String { GitWorktree.projectKey(for: cwd) }

    static func dismiss() { sheet?.dismiss() }

    /// Builds the content once ahead of the first open (idle time), so that open builds no views either.
    static func prewarm() {
        guard kept == nil else { return }
        BenchProbe.mark("warmup.projecthome")
        kept = ProjectHomeContent()
    }

    /// Memory pressure, or the window closed: drop the kept view and the git reads (rebuilt on the next open).
    static func purge() {
        guard current == nil else { return }
        kept = nil
        gitCache = [:]
    }
}

// MARK: - Model

/// The sheet's list and choices for one folder, as a launcher page (items, selection, query, primary button).
@MainActor
final class ProjectHomePage: LauncherPage {
    enum Kind {
        case start
        case last(PastSession)
        case tab(LauncherSession)
        case outside(OutsideSession)
        case past(PastSession)
    }

    let folder: String
    /// `folder` standardised, for matching session folders.
    private let key: String
    private let data: LauncherData
    var project: String { SessionStore.projectName(folder) }

    var onStart: ((Account, String) -> Void)?
    var onResume: ((Account, String, String) -> Void)?
    var onJump: ((UUID) -> Void)?
    var onOutside: ((OutsideSession) -> Void)?
    /// A start failed before the session opened (worktree creation).
    var onError: ((String) -> Void)?
    /// `busy` changed: the host refreshes the primary button.
    var onBusyChange: (() -> Void)?
    /// Whether the sheet is still up: a worktree that lands after it closed doesn't start a session.
    var isActive: (() -> Bool)?

    private(set) var accounts: [Account] = []
    private(set) var limits: [Limit?] = []
    /// The account the "New session" row starts on.
    private(set) var startIdx = 0
    private var manualIdx: Int?
    private(set) var tabs: [LauncherSession] = []
    private(set) var outside: [OutsideSession] = []
    /// nil until something is known (cache or scan).
    private(set) var past: [PastSession]?
    private(set) var pastLoaded = false
    private var pastKeys: [String: [FuzzyText]] = [:]
    /// "Past sessions · loading…" shows only once the scan has taken a while (9b.7).
    var showLoading = false { didSet { if showLoading != oldValue { rebuild(keepKey: selectedKey) } } }
    private var kinds: [String: Kind] = [:]
    private(set) var pinned: Set<String>

    // G4: new worktree.
    private(set) var worktreeOn: Bool
    private(set) var branch = ""
    private var branchEdited = false
    private var branchContext = ""
    private(set) var repoAvailable = true
    private(set) var busy: String?

    // G7: an issue link in the field.
    private(set) var issueRef: IssueRef?
    private(set) var issueFetch: IssueStart.Fetch = .loading
    /// The issue's repository isn't this folder's remote.
    private(set) var issueElsewhere = false

    init(data: LauncherData, folder: String, outside: [OutsideSession]) {
        self.data = data
        self.folder = folder
        key = Self.standard(folder)
        pinned = Set(UserDefaults.standard.stringArray(forKey: Self.pinnedKey(key)) ?? [])
        worktreeOn = UserDefaults.standard.bool(forKey: Self.worktreeKey(key))
        super.init()
        accounts = data.accounts
        limits = accounts.map { data.fiveHour($0) }
        startIdx = defaultAccount()
        setLive(data.liveSessions, outside: outside)
        // Instant: what the launcher's last scan holds for this project (its worktrees too); the folder's own
        // scan replaces the folder's part. Sessions in this project's worktrees come only from that scan
        // (the newest few hundred across every folder): their transcripts live under each worktree's path.
        let cached = data.cachedRecentSessions.filter { Self.belongs($0.cwd, to: key) }
        worktreePast = cached.filter { Self.standard($0.cwd) != key }
        noHistory = data.hasHistory(folder).map { !$0 } ?? !Self.hasTranscriptFolder(folder, accounts)
        if !cached.isEmpty { setPast(cached, loaded: false) } else if noHistory { setPast([], loaded: true) }
        probeRepo()
        syncBranch()
        rebuild(keepKey: nil)
        data.pastSessions(forProject: folder) { [weak self] list in
            guard let self else { return }
            self.setPast((list + self.worktreePast).sorted { $0.modified > $1.modified }, loaded: true)
            self.rebuild(keepKey: self.selectedKey)
            self.onChange?()
        }
    }

    /// Past sessions from this project's worktrees (from the launcher's cached scan).
    private var worktreePast: [PastSession] = []
    /// Known before any scan: Claude has no transcripts for this folder (the sheet opens at its small size).
    private var noHistory = false

    /// Whether any account has a transcript folder for `folder`: a stat per account, cheap enough for the
    /// open itself, for when the launcher hasn't scanned yet (`hasHistory` answers nil).
    static func hasTranscriptFolder(_ folder: String, _ accounts: [Account]) -> Bool {
        // Both spellings, as LauncherRecents does (standardizing can drop a leading /private).
        let names = Set([ProjectPaths.encode(standard(folder)), ProjectPaths.encode(folder)])
        return accounts.contains { a in
            names.contains { FileManager.default.fileExists(atPath: a.dir.appendingPathComponent("projects").appendingPathComponent($0).path) }
        }
    }

    /// Whether a session in `cwd` is part of the project at `key` (standardised): the folder itself or one
    /// of its repository's worktrees.
    static func belongs(_ cwd: String, to key: String) -> Bool {
        standard(cwd) == key || standard(ProjectHome.project(forCwd: cwd)) == key
    }

    static func standard(_ path: String) -> String { (path as NSString).standardizingPath }
    static func pinnedKey(_ folder: String) -> String { "projectHomePinned." + folder }
    static func worktreeKey(_ folder: String) -> String { "projectHomeWorktree." + folder }

    /// Re-reads accounts, usage and live sessions (the host's snapshot changed while open).
    /// Returns whether anything shown changed (the host then redraws). Called up to a few times a second
    /// while the sheet is open (SessionStore batches), so an unchanged snapshot costs a comparison.
    @discardableResult
    func reload(outside: [OutsideSession]) -> Bool {
        let newAccounts = data.accounts
        let newLimits = newAccounts.map { data.fiveHour($0) }
        let (newTabs, newOutside) = Self.live(data.liveSessions, outside, key)
        guard newAccounts != accounts || newLimits != limits || newTabs != tabs || newOutside != self.outside else { return false }
        accounts = newAccounts
        limits = newLimits
        if !accounts.indices.contains(startIdx) { startIdx = defaultAccount() }
        tabs = newTabs
        self.outside = newOutside
        rebuild(keepKey: selectedKey)
        return true
    }

    private func setLive(_ live: [LauncherSession], outside all: [OutsideSession]) {
        (tabs, outside) = Self.live(live, all, key)
    }

    /// This project's Claude tabs and outside sessions, its worktrees' included.
    private static func live(_ live: [LauncherSession], _ all: [OutsideSession], _ key: String) -> ([LauncherSession], [OutsideSession]) {
        (live.filter { !$0.isShell && belongs($0.cwd, to: key) }, all.filter { !$0.ended && belongs($0.cwd, to: key) })
    }

    private func setPast(_ list: [PastSession], loaded: Bool) {
        past = list
        pastLoaded = loaded
        var keys: [String: [FuzzyText]] = [:]
        for s in list {
            keys[s.path] = [s.title ?? "", s.account.displayName, s.sessionId, s.firstPrompt ?? ""].map { FuzzyText($0) }
        }
        pastKeys = keys
    }

    // MARK: Rows

    private var multiAccount: Bool { accounts.count > 1 }

    /// Past sessions not shown under "Running now" (open in a Mochi tab, or an outside session listed there).
    private var visiblePast: [PastSession] {
        guard let past else { return [] }
        let outsideIds = Set(outside.map(\.sessionId))
        return past.filter { !(($0.isLive && data.tabId(forClaudeSession: $0.sessionId) != nil) || outsideIds.contains($0.sessionId)) }
    }

    /// "Continue last": the newest past session that isn't running anywhere.
    var lastSession: PastSession? { past?.first { !$0.isLive } }

    override func rebuild(keepKey: String?) {
        syncIssue()
        let needle = Fuzzy.prepare(query)
        var out: [LauncherItem] = [.row(startRow())]
        var kinds: [String: Kind] = ["new": .start]

        if needle.isEmpty, issueRef == nil, let last = lastSession {
            out.append(.row(lastRow(last)))
            kinds["last"] = .last(last)
        }

        let shownTabs = needle.isEmpty ? tabs : tabs.filter {
            Fuzzy.score(needle, FuzzyText($0.name)) != nil || Fuzzy.score(needle, FuzzyText($0.account?.displayName ?? "")) != nil
        }
        let shownOutside = needle.isEmpty ? outside : outside.filter {
            Fuzzy.score(needle, FuzzyText($0.name)) != nil || Fuzzy.score(needle, FuzzyText($0.app ?? "")) != nil
        }
        if issueRef == nil, !(shownTabs.isEmpty && shownOutside.isEmpty) {
            out.append(.header("Running now", count: nil))
            for t in shownTabs { let r = tabRow(t); out.append(.row(r)); kinds[r.key] = .tab(t) }
            for o in shownOutside { let r = outsideRow(o); out.append(.row(r)); kinds[r.key] = .outside(o) }
        }

        if issueRef == nil {
            let all = visiblePast
            let shown = filtered(all, needle)
            if past == nil || (!pastLoaded && all.isEmpty) {
                if showLoading { out.append(.header("Past sessions · loading…", count: nil)) }
            } else if all.isEmpty {
                out.append(.header("No past sessions in \(project) yet", count: nil))
            } else if shown.isEmpty {
                out.append(.header("No past sessions match", count: nil))
            } else {
                out.append(.header("Past sessions", count: shown.count))
                for s in shown { let r = pastRow(s); out.append(.row(r)); kinds[r.key] = .past(s) }
            }
        }

        self.kinds = kinds
        let keep = keepKey.flatMap { k in out.firstIndex { $0.key == k } }
        setItems(out, select: keep ?? 0)
    }

    /// Pinned first, then newest; with a query, best match first (newest among equals).
    private func filtered(_ list: [PastSession], _ needle: FuzzyNeedle) -> [PastSession] {
        if needle.isEmpty {
            let p = list.filter { pinned.contains($0.sessionId) }
            return p + list.filter { !pinned.contains($0.sessionId) }
        }
        var hits: [(Int, Int)] = []
        for (i, s) in list.enumerated() {
            guard let k = pastKeys[s.path], !k.isEmpty else { continue }
            var best: Int?
            for t in k.dropLast() { if let v = Fuzzy.score(needle, t) { best = max(best ?? .min, 10_000 + v) } }
            if best == nil, let v = Fuzzy.score(needle, k[k.count - 1], prose: true) { best = v }
            if let best { hits.append((i, best)) }
        }
        hits.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        return hits.map { list[$0.0] }
    }

    private func startRow() -> LauncherRow {
        var r = LauncherRow(key: "new", title: "New session", lead: .symbol("plus"))
        if let ref = issueRef {
            let repo = "\(ref.owner)/\(ref.repo)"
            switch issueFetch {
            case .loading:
                r.title = "Start from issue #\(ref.number)"
                r.subtitle = repo + " · loading…"
                r.lead = .symbol(LauncherPalette.issueSymbol)
            case .failed(let message):
                r.title = "Couldn't load issue #\(ref.number)"
                r.subtitle = message
                r.lead = .symbol("exclamationmark.triangle")
                r.dimmed = true
            case .loaded(let issue):
                r.title = LauncherFormat.clip("Start from issue #\(ref.number): " + LauncherFormat.oneLine(issue.title), 70)
                r.subtitle = issueElsewhere ? repo + " · not this project's repository" : nil
                r.lead = .symbol(LauncherPalette.issueSymbol)
            }
        } else if !query.isEmpty {
            r.subtitle = "“" + LauncherFormat.clip(LauncherFormat.oneLine(query), 60) + "”"
        } else if worktreeOn, repoAvailable {
            r.subtitle = "in a new worktree"
        }
        // Whose session it starts as, beside the row (the cards below say why).
        if multiAccount, accounts.indices.contains(startIdx) { r.avatar = accounts[startIdx] }
        return r
    }

    private func lastRow(_ s: PastSession) -> LauncherRow {
        LauncherRow(key: "last", title: "Continue last", subtitle: LauncherFormat.clip(Self.title(s), 56),
                    time: LauncherFormat.relative(s.modified), lead: .symbol("arrow.uturn.backward"), account: s.account)
    }

    private func tabRow(_ t: LauncherSession) -> LauncherRow {
        var r = LauncherRow(key: "s:" + t.id.uuidString, title: t.name, time: t.startedAt.map { Fmt.age(since: $0) },
                            lead: .status(Self.status(t.status)))
        r.avatar = multiAccount ? t.account : nil
        return r
    }

    private func outsideRow(_ o: OutsideSession) -> LauncherRow {
        var r = LauncherRow(key: "o:\(o.pid)", title: o.name, subtitle: o.isBackground ? "in the background" : "in " + (o.app ?? "another app"),
                            time: Fmt.age(since: o.startedAt), lead: .status(Self.status(o.status)))
        r.avatar = multiAccount ? o.account : nil
        r.dimmed = true
        return r
    }

    private func pastRow(_ s: PastSession) -> LauncherRow {
        let prompt = LauncherFormat.oneLine(s.firstPrompt ?? "")
        let title = s.title.map(LauncherFormat.oneLine) ?? ""
        var r = LauncherRow(key: "r:" + s.path,
                            title: title.isEmpty ? (prompt.isEmpty ? s.sessionId : prompt) : title,
                            subtitle: !title.isEmpty && !prompt.isEmpty && prompt != title ? prompt : nil,
                            detail: Self.length(s), time: LauncherFormat.relative(s.modified),
                            lead: .symbol(pinned.contains(s.sessionId) ? "pin.fill" : "clock.arrow.circlepath"),
                            account: s.account)
        if s.isLive { r.live = whereRunning(s) }
        return r
    }

    static func title(_ s: PastSession) -> String {
        LauncherFormat.oneLine(s.title ?? s.firstPrompt ?? s.sessionId)
    }

    /// How long the session ran, first prompt to last write: "45m", "2h 10m", "3d 4h".
    static func length(_ s: PastSession) -> String? {
        guard let start = s.startedAt else { return nil }
        let m = Int(s.modified.timeIntervalSince(start) / 60)
        guard m >= 1 else { return nil }
        if m < 60 { return "\(m)m" }
        let h = m / 60
        if h >= 24 { return "\(h / 24)d \(h % 24)h" }
        return m % 60 == 0 ? "\(h)h" : "\(h)h \(m % 60)m"
    }

    static func status(_ s: LiveSession.Status) -> MStatus {
        switch s {
        case .working: return .working
        case .waiting: return .waiting
        case .idle: return .idle
        case .exited: return .exited
        }
    }

    /// An outside session Mochi can take you to: a background one opens as a `claude attach` tab, any other
    /// brings the app hosting it to the front (Mochi never attaches to those).
    static func canOpen(_ o: OutsideSession) -> Bool { o.isBackground || o.hostAppPid != nil }
    static func openTitle(_ o: OutsideSession) -> String { o.isBackground ? "Open in a tab" : "Show in \(o.app ?? "its app")" }

    /// Where a live session runs, for its chip and the disabled button: "in Terminal", else "live elsewhere".
    private func whereRunning(_ s: PastSession) -> String {
        if data.tabId(forClaudeSession: s.sessionId) != nil { return "live" }
        if let o = outside.first(where: { $0.sessionId == s.sessionId }) {
            if o.isBackground { return "in the background" }
            if let app = o.app { return "in " + app }
        }
        return "live elsewhere"
    }

    // MARK: Selection

    var selectedKind: Kind? { selectedKey.flatMap { kinds[$0] } }
    var isStartSelected: Bool { if case .start? = selectedKind { return true }; return false }

    /// The past session selected (its own row or "Continue last").
    var selectedPast: PastSession? {
        switch selectedKind {
        case .past(let s)?, .last(let s)?: return s
        default: return nil
        }
    }

    /// The account of the selected row when it isn't the "New session" row (a transcript or tab has its own).
    var selectedOwner: Account? {
        switch selectedKind {
        case .past(let s)?, .last(let s)?: return s.account
        case .tab(let t)?: return t.account
        case .outside(let o)?: return o.account
        default: return nil
        }
    }

    /// The tab of the highlighted row, if it is open in Mochi (restored to full priority before a jump).
    var highlightedTab: UUID? {
        switch selectedKind {
        case .tab(let t)?: return t.id
        case .past(let s)?, .last(let s)?: return s.isLive ? data.tabId(forClaudeSession: s.sessionId) : nil
        default: return nil
        }
    }

    // MARK: Accounts

    func percent(_ i: Int) -> Double? { limits.indices.contains(i) ? limits[i]?.percent : nil }
    func exhausted(_ i: Int) -> Bool { (percent(i) ?? 0) >= 100 }
    func login(_ i: Int) -> LoginProblem? { accounts.indices.contains(i) ? AccountLogin.problem(for: accounts[i]) : nil }
    /// Fit to be picked for the user: not out of usage, and its login works.
    private func usable(_ i: Int) -> Bool { !exhausted(i) && login(i) == nil }

    var lastUsedIdx: Int? {
        guard let id = data.lastAccount(for: folder) else { return nil }
        return accounts.firstIndex { $0.id == id }
    }

    /// The open account with the lowest known 5-hour usage (an account whose usage isn't known yet never wins
    /// over one that is known to have room).
    var headroom: Int? {
        let open = accounts.indices.filter(usable)
        let known = open.filter { percent($0) != nil }
        return (known.isEmpty ? open : known).min { (percent($0) ?? 0) < (percent($1) ?? 0) }
    }

    /// This project's last account, else the default from the Accounts page, else the most 5-hour headroom;
    /// never one that's out of usage or needs a login when another has room.
    func defaultAccount() -> Int {
        if let i = lastUsedIdx, usable(i) { return i }
        if let id = AccountPrefs.defaultAccountId, let i = accounts.firstIndex(where: { $0.id == id }), usable(i) { return i }
        return headroom ?? accounts.indices.first { login($0) == nil } ?? 0
    }

    /// The card that reads as chosen: the selected row's own account, else the one "New session" starts on.
    var chosenIdx: Int {
        if let owner = selectedOwner, let i = accounts.firstIndex(where: { $0.id == owner.id }) { return i }
        return startIdx
    }

    /// The note under a card: why it is (or could be) the choice.
    func tag(_ i: Int) -> String? {
        guard accounts.indices.contains(i), percent(i) != nil else { return nil }
        if exhausted(i) { return "limit reached" }
        if let owner = selectedOwner {
            guard accounts[i].id == owner.id else { return nil }
            if case .past? = selectedKind { return "owns this session" }
            if case .last? = selectedKind { return "owns this session" }
            return "runs this session"
        }
        if i == lastUsedIdx { return "last used here" }
        if multiAccount, let id = AccountPrefs.defaultAccountId, accounts[i].id == id { return "default" }
        if multiAccount, i == headroom { return "most headroom" }
        return nil
    }

    /// A card click or ⇥: the account "New session" starts on. Picking one from another row means starting,
    /// so the selection moves to "New session".
    func chooseAccount(_ i: Int) {
        guard accounts.indices.contains(i) else { return }
        manualIdx = i
        startIdx = i
        rebuild(keepKey: "new")
    }

    /// ⇥ / ⇧⇥: the next or previous account for a new session. From another row (a past session keeps its
    /// own account) it picks "New session" with the account it would start on, then cycles from there.
    override func tab(_ step: Int) -> Bool {
        guard multiAccount else { return true }
        guard isStartSelected else { chooseAccount(startIdx); return true }
        chooseAccount((startIdx + step + accounts.count) % accounts.count)
        return true
    }

    // MARK: Pins

    var isSelectedPinned: Bool { selectedPast.map { pinned.contains($0.sessionId) } ?? false }

    /// ⌘P on a past session: pinned ones stay at the top of the list with a pin mark.
    func togglePin() {
        guard let s = selectedPast else { NSSound.beep(); return }
        if pinned.contains(s.sessionId) { pinned.remove(s.sessionId) } else { pinned.insert(s.sessionId) }
        UserDefaults.standard.set(Array(pinned).sorted(), forKey: Self.pinnedKey(key))
        // Keep the session selected (it moves to its pinned place; "Continue last" stays where it is).
        let keep = selectedKey == "last" ? "last" : "r:" + s.path
        rebuild(keepKey: keep)
    }

    // MARK: Worktree (G4)

    private func probeRepo() {
        if let known = GitWorktree.isRepo(folder) { repoAvailable = known; return }
        GitWorktree.probeRepo(folder) { [weak self] isRepo in
            guard let self, self.repoAvailable != isRepo else { return }
            self.repoAvailable = isRepo
            self.rebuild(keepKey: self.selectedKey)
            self.onChange?()
        }
    }

    /// The toggle is on and usable (off when the folder isn't in a repository, without forgetting the choice).
    var worktreeActive: Bool { worktreeOn && repoAvailable }

    /// ⌘B or the toggle. Remembered for this project.
    func setWorktree(_ on: Bool) {
        guard repoAvailable || !on else { NSSound.beep(); return }
        worktreeOn = on
        UserDefaults.standard.set(on, forKey: Self.worktreeKey(key))
        syncBranch()
        rebuild(keepKey: selectedKey)
    }

    /// The branch field was edited. Back to empty means "use the default" again.
    func setBranch(_ text: String) {
        branch = text.trimmingCharacters(in: .whitespaces)
        branchEdited = !branch.isEmpty
        if !branchEdited { branchContext = ""; syncBranch() }
    }

    private func syncBranch() {
        guard worktreeOn else { return }
        var context = "p"
        var issue: (Int, String)?
        if let ref = issueRef, case .loaded(let i) = issueFetch { context = "i:" + ref.url; issue = (ref.number, i.title) }
        guard !branchEdited, context != branchContext else { return }
        branchContext = context
        branch = GitWorktree.defaultBranch(issue: issue)
    }

    // MARK: Issue (G7)

    private func syncIssue() {
        guard let ref = IssueStart.parse(query) else {
            if issueRef != nil { issueRef = nil; syncBranch() }
            return
        }
        guard ref != issueRef else { return }
        issueRef = ref
        issueFetch = .loading
        issueElsewhere = false
        IssueStart.fetch(ref) { [weak self] r in
            guard let self, self.issueRef == ref else { return }
            self.issueFetch = r
            self.syncBranch()
            self.rebuild(keepKey: self.selectedKey)
            self.onChange?()
        }
        IssueStart.folders(for: ref.slug, among: [folder]) { [weak self] found in
            guard let self, self.issueRef == ref else { return }
            self.issueElsewhere = found.isEmpty
            self.rebuild(keepKey: self.selectedKey)
            self.onChange?()
        }
    }

    // MARK: Actions

    override var placeholder: String { "Type a first prompt, paste an issue link, or search past sessions" }

    override var hints: [(String, String)] {
        var h: [(String, String)] = [("↑↓", "select")]
        if multiAccount { h.append(("⇥", "account")) }
        if selectedPast != nil { h.append(("⌘P", isSelectedPinned ? "unpin" : "pin")) }
        if lastSession != nil { h.append(("⌘L", "continue last")) }
        if repoAvailable { h.append(("⌘B", "worktree")) }
        return h
    }

    override var primaryTitle: String {
        switch selectedKind {
        case .start?, nil:
            if let busy { return busy }
            if accounts.isEmpty { return "No Claude accounts" }
            if let ref = issueRef { return worktreeActive ? "Start #\(ref.number) in new worktree" : "Start from issue #\(ref.number)" }
            if worktreeActive { return "Start in new worktree" }
            if login(startIdx) != nil { return "Log in on \(LauncherFormat.clip(accounts[startIdx].displayName, 16))" }
            if multiAccount, accounts.indices.contains(startIdx) { return "Start on \(LauncherFormat.clip(accounts[startIdx].displayName, 16))" }
            return "Start session"
        case .last(let s)?, .past(let s)?:
            if s.isLive {
                if data.tabId(forClaudeSession: s.sessionId) != nil { return "Jump to tab" }
                if let o = outside.first(where: { $0.sessionId == s.sessionId }), Self.canOpen(o) { return Self.openTitle(o) }
                return "Running " + whereRunning(s).replacingOccurrences(of: "live ", with: "")
            }
            return "Resume on \(LauncherFormat.clip(s.account.displayName, 16))"
        case .tab?: return "Jump to tab"
        case .outside(let o)?: return Self.canOpen(o) ? Self.openTitle(o) : "Running in \(o.app ?? "another app")"
        }
    }

    override var primaryEnabled: Bool {
        switch selectedKind {
        case .start?, nil:
            guard busy == nil, !accounts.isEmpty else { return false }
            guard issueRef != nil else { return true }
            if case .loaded = issueFetch { return true }
            return false
        case .last(let s)?, .past(let s)?:
            guard s.isLive else { return true }
            if data.tabId(forClaudeSession: s.sessionId) != nil { return true }
            return outside.first(where: { $0.sessionId == s.sessionId }).map(Self.canOpen) ?? false
        case .tab?: return true
        case .outside(let o)?: return Self.canOpen(o)
        }
    }

    /// Return, the primary button, a click, ⌘1–9 or ⌘L. A click acts at once here (spec 9c.3: "Enter or click
    /// resumes it", "one click to jump").
    override func activate(clickCount: Int, force: Bool = false) {
        guard let kind = selectedKind, primaryEnabled else { NSSound.beep(); return }
        switch kind {
        case .start: start()
        case .last(let s), .past(let s): resumeOrJump(s)
        case .tab(let t): onJump?(t.id)
        case .outside(let o): onOutside?(o)
        }
    }

    /// ⌘L: resume the newest past session in this folder.
    func continueLast() {
        guard lastSession != nil, let i = items.firstIndex(where: { $0.key == "last" }) else {
            if let s = lastSession { resumeOrJump(s) } else { NSSound.beep() }
            return
        }
        select(i)
        activate(clickCount: 2, force: true)
    }

    private func resumeOrJump(_ s: PastSession) {
        if s.isLive {
            if let tab = data.tabId(forClaudeSession: s.sessionId) { onJump?(tab); return }
            if let o = outside.first(where: { $0.sessionId == s.sessionId }), Self.canOpen(o) { onOutside?(o); return }
            NSSound.beep()
            return
        }
        data.setLastAccount(s.account.id, for: folder)
        // In the transcript's own folder: Claude finds a session by the folder it ran in (a worktree's).
        onResume?(s.account, s.sessionId, s.cwd)
    }

    /// Starts Claude here on the chosen account, in a new worktree when the toggle is on (created off the main
    /// thread; the sheet stays up meanwhile and shows any error). A typed prompt or the issue is queued first.
    private func start() {
        guard accounts.indices.contains(startIdx), busy == nil else { return }
        let account = accounts[startIdx]
        data.setLastAccount(account.id, for: folder)
        var prompt: (lead: String?, text: String, label: String)?
        if let ref = issueRef, case .loaded(let issue) = issueFetch {
            let p = IssueStart.prompt(for: issue)
            prompt = (p.lead, p.details, "Issue #\(ref.number)")
        } else if !query.isEmpty {
            prompt = (nil, query, "Your first prompt")
        }
        guard worktreeActive else {
            if let prompt { FirstPrompt.queue(prompt.text, label: prompt.label, lead: prompt.lead, for: folder) }
            onStart?(account, folder)
            return
        }
        busy = "Creating worktree…"
        onBusyChange?()
        let edited = branchEdited
        GitWorktree.create(from: folder, branch: branch.isEmpty ? GitWorktree.defaultBranch() : branch, autoSuffix: !edited) { [weak self] result in
            guard let self else { return }
            self.busy = nil
            self.onBusyChange?()
            switch result {
            case .success(let made):
                guard self.isActive?() ?? true else { return }
                if let prompt { FirstPrompt.queue(prompt.text, label: prompt.label, lead: prompt.lead, for: made.cwd) }
                self.data.setLastAccount(account.id, for: made.cwd)
                self.onStart?(account, made.cwd)
            case .failure(let e):
                self.onError?(e.text)
            }
        }
    }

    // MARK: Size

    /// Past sessions expected for this folder before its scan lands: the cached ones, none when the last scan
    /// found no history, else nil (assume a full list so the sheet doesn't grow under the user).
    private var expectedPast: Int? {
        if pastLoaded || past != nil { return visiblePast.count }
        return noHistory ? 0 : nil
    }

    override var expectedItemHeights: [(height: CGFloat, isRow: Bool)] {
        var out: [(height: CGFloat, isRow: Bool)] = [(DT.Size.row, true)]
        let n = expectedPast ?? ProjectHomeContent.maxListRows
        if n > 0 { out.append((DT.Size.row, true)) }   // "Continue last"
        let running = tabs.count + outside.count
        if running > 0 {
            out.append((DT.Size.sectionHeader, false))
            for _ in 0..<running { out.append((DT.Size.row, true)) }
        }
        out.append((DT.Size.sectionHeader, false))
        for _ in 0..<n { out.append((DT.Size.row, true)) }
        return out
    }

    override var naturalListHeight: CGFloat { expectedItemHeights.reduce(0) { $0 + $1.height } }
}

// MARK: - Content (sheet-ready)

/// The sheet's body under the MSheet title: path and git, the field, the list, "Run on" and the footer.
final class ProjectHomeContent: NSView, NSTextFieldDelegate {
    static let minListRows = 4
    static let maxListRows = 11

    private(set) var project = ""
    private var data: LauncherData?
    private var actions: ProjectHome.Actions?
    private(set) var page: ProjectHomePage?
    /// Between `reset` and `closed`: the content is some sheet's body.
    private(set) var isShowing = false

    let header = ProjectHomeHeader()
    let search = MSearchField(placeholder: "")
    /// Earned dividers (DESIGN.md §3b): under the field while the list is scrolled under it, over "Run on" while
    /// more of the list continues below.
    private let topEdge = MScrollEdge(edge: .top)
    private let bottomEdge = MScrollEdge(edge: .bottom)
    let list = LauncherListView()
    private let runOn = MSectionHeader("Run on")
    let worktree = LauncherWorktreeControl()
    private(set) var cards: [LauncherAccountCard] = []
    private let hints = LauncherHints()
    private lazy var cancelButton = MButton("Cancel", style: .secondary) { [weak self] in self?.close() }
    private lazy var primaryButton = MButton("Start", style: .primary, shortcut: "↵") { [weak self] in self?.activate() }
    private var frozenHeight: CGFloat?
    private var flagsMonitor: Any?
    private(set) var commandHeld = false
    private var lastHighlight: UUID?
    private var hoverTab: UUID?
    private var openToken = 0

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: ProjectHome.width, height: DT.Space.s32 * 16))
        wantsLayer = true
        search.field.delegate = self
        search.onChange = { [weak self] q in self?.queryChanged(q) }
        for v: NSView in [header, search, topEdge, list, bottomEdge, runOn, hints, cancelButton, primaryButton] { addSubview(v) }
        runOn.accessoryInset = DT.Space.s8
        runOn.accessory = worktree
        worktree.onToggle = { [weak self] on in
            guard let self else { return }
            self.page?.setWorktree(on)
            self.sync(scroll: false)
            // The caret stays in the field (QA B-5): only the branch field keeps a caret the user put there.
            if !self.worktree.field.isFocused { self.focus() }
        }
        worktree.onBranch = { [weak self] text in self?.page?.setBranch(text) }
        worktree.onSubmit = { [weak self] in self?.activate() }
        worktree.onCancel = { [weak self] in self?.focus() }
        list.onScrollEdges = { [weak self] above, below in
            self?.topEdge.setVisible(above)
            self?.bottomEdge.setVisible(below)
        }
        list.onClickRow = { [weak self] i, clicks in self?.rowClicked(i, clickCount: clicks) }
        list.onHoverRow = { [weak self] i in self?.rowHovered(i) }
        GitStatusCenter.shared.observe(self) { [weak self] in self?.refreshGit(animated: true) }
        NotificationCenter.default.addObserver(self, selector: #selector(loginsChanged), name: AccountLogin.didChange, object: nil)
    }

    /// An account's login expired or works again: the cards and the button say so. The choice stays the user's.
    @objc private func loginsChanged() { if isShowing, window != nil { sync(scroll: false) } }

    required init?(coder: NSCoder) { fatalError() }

    deinit { if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) } }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    // MARK: API

    /// Makes this (closed) content the home of `project`, keeping its views.
    func reset(project: String, data: LauncherData, outside: [OutsideSession], actions: ProjectHome.Actions) {
        openToken += 1
        isShowing = true
        self.project = project
        self.data = data
        self.actions = actions
        let p = ProjectHomePage(data: data, folder: project, outside: outside)
        page = p
        wire(p)
        search.stringValue = ""
        search.field.placeholderAttributedString = NSAttributedString(string: p.placeholder, attributes: [.font: DT.font(.body), .foregroundColor: DT.muted])
        search.field.setAccessibilityLabel(p.placeholder)
        header.path = project
        refreshGit(animated: false)
        loadGit()
        frozenHeight = nil
        lastHighlight = nil
        hoverTab = nil
        commandHeld = false
        buildCards()
        list.resetScroll()
        scheduleLoadingState()
        sync()
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    /// The host's live snapshot changed while open (sessions started or ended, usage moved).
    func reloadData(outside: [OutsideSession]) {
        guard isShowing, page?.reload(outside: outside) == true else { return }
        buildCards()
        sync(scroll: false)
    }

    /// The caret at the end of the field. When the field is already being edited (the sheet focused it on
    /// open) only the caret moves: focusing again would end and restart the field editor.
    func focus() {
        guard let window else { return }
        let end = NSRange(location: search.field.stringValue.utf16.count, length: 0)
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, editor.delegate as? NSTextField === search.field {
            editor.selectedRange = end
            return
        }
        search.focus()
        search.field.currentEditor()?.selectedRange = end
    }

    /// The sheet went away (any route).
    func closed() {
        openToken += 1
        isShowing = false
    }

    func close() { ProjectHome.dismiss() }

    private func wire(_ p: ProjectHomePage) {
        p.onChange = { [weak self] in self?.sync(scroll: false) }
        p.onBusyChange = { [weak self] in self?.sync(scroll: false) }
        p.isActive = { [weak self] in self?.window != nil }
        p.onError = { [weak self] message in
            guard let window = self?.window else { return }
            MToast.show(message, symbol: "exclamationmark.triangle", in: window, duration: 5)
        }
        // Each outcome closes the sheet first, so focus goes back where it was and the new tab takes it.
        p.onStart = { [weak self] account, folder in
            let a = self?.actions
            ProjectHome.dismiss()
            a?.start(account, folder)
        }
        p.onResume = { [weak self] account, id, folder in
            let a = self?.actions
            ProjectHome.dismiss()
            a?.resume(account, id, folder)
        }
        p.onJump = { [weak self] id in
            let a = self?.actions
            ProjectHome.dismiss()
            a?.jump(id)
        }
        p.onOutside = { [weak self] o in
            let a = self?.actions
            ProjectHome.dismiss()
            // A background session opens as a `claude attach` tab; Mochi never attaches to any other outside
            // session: it brings the app that hosts it to the front.
            if o.isBackground { a?.attach?(o); return }
            if let pid = o.hostAppPid { NSRunningApplication(processIdentifier: pid)?.activate() }
        }
    }

    // MARK: Git (read-only)

    private func refreshGit(animated: Bool) {
        guard !project.isEmpty else { return }
        let center = GitStatusCenter.shared.state(forCwd: project) ?? GitStatusCenter.shared.state(forCwd: ProjectHomePage.standard(project))
        if let center { header.show(center, animated: animated); return }
        if let hit = ProjectHome.gitCache[project] { header.show(hit, animated: animated) } else if !animated { header.show(nil, animated: false) }
    }

    /// A folder with no tab open isn't watched by GitStatusCenter: read its status once, off the main thread.
    private func loadGit() {
        let folder = project
        if GitStatusCenter.shared.state(forCwd: folder) != nil { return }
        Git.background({ () -> GitHeadState? in
            guard Git.repo(containing: folder) != nil else { return nil }
            let out = Git.run(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"], in: folder, timeout: 15)
            return out.ok ? GitHeadState.parse(out.out) : nil
        }) { [weak self] head in
            let state = head.map { GitChipState(head: $0, pr: nil) }
            ProjectHome.gitCache[folder] = .some(state)
            guard let self, self.project == folder else { return }
            self.refreshGit(animated: true)
        }
    }

    // MARK: Size

    /// Chosen once per open, so data landing later never moves the sheet.
    func preferredHeight(maxHeight: CGFloat) -> CGFloat {
        if let frozenHeight { return min(frozenHeight, maxHeight) }
        let minList = DT.Size.row * CGFloat(Self.minListRows), maxList = DT.Size.row * CGFloat(Self.maxListRows)
        let natural = page?.naturalListHeight ?? maxList
        let h = chromeHeight + snapped(max(minList, min(maxList, natural)), min: minList)
        frozenHeight = h
        return min(h, maxHeight)
    }

    /// End a tall list on its last whole row, never right after a section header.
    private func snapped(_ target: CGFloat, min minimum: CGFloat) -> CGFloat {
        guard let items = page?.expectedItemHeights, items.reduce(0, { $0 + $1.height }) > target else { return target }
        var y: CGFloat = 0, best: CGFloat = 0
        for it in items {
            y += it.height
            if y > target { break }
            if it.isRow { best = y }
        }
        return best >= minimum ? best : target
    }

    // MARK: Geometry

    private var inset: CGFloat { MSheet.bodyInset }
    private var metaH: CGFloat { DT.Size.sectionHeader }
    private var footerH: CGFloat { DT.Size.headerBar }
    private var cardH: CGFloat { DT.Space.s12 * 2 + DT.Size.avatar + DT.Space.s8 * 2 + DT.Size.progress + DT.Space.s16 }
    private var columns: Int { cards.count == 4 ? 2 : max(1, min(cards.count, 3)) }
    private var cardRows: Int { max(1, (cards.count + columns - 1) / columns) }
    private var showsAccounts: Bool { !cards.isEmpty }
    /// "Run on": hairline, 4, header 28, cards, 16.
    private var accountsH: CGFloat {
        guard showsAccounts else { return 0 }
        return DT.Space.hairline + DT.Space.s4 + DT.Size.sectionHeader + CGFloat(cardRows) * cardH + CGFloat(cardRows - 1) * DT.Space.s8 + DT.Space.s16
    }
    private var chromeHeight: CGFloat {
        metaH + DT.Space.s12 + DT.Size.control + DT.Space.s8 * 2 + accountsH + footerH
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        header.frame = NSRect(x: inset, y: 0, width: w - inset * 2, height: metaH)
        let fieldTop = metaH + DT.Space.s12
        search.frame = NSRect(x: inset, y: fieldTop, width: w - inset * 2, height: DT.Size.control)
        // Rows put their icons 16 + 8 in: on the title's 24 pt line.
        let listX = inset - DT.Space.s8
        let listTop = fieldTop + DT.Size.control + DT.Space.s8
        topEdge.frame = NSRect(x: 0, y: listTop - DT.Space.hairline, width: w, height: DT.Space.hairline)
        let footerTop = h - footerH
        let accTop = footerTop - accountsH
        // The list runs to the sheet's edge, where its knob runs; rows stop `listX` short of it, so their
        // washes keep the 8 pt list inset and their content ends on the 24 pt line (scroller rule).
        list.trailingGutter = listX
        list.frame = NSRect(x: listX, y: listTop, width: w - listX, height: max(0, accTop - DT.Space.s8 - listTop))

        runOn.isHidden = !showsAccounts
        bottomEdge.isHidden = !showsAccounts
        if showsAccounts {
            bottomEdge.frame = NSRect(x: 0, y: accTop, width: w, height: DT.Space.hairline)
            let headerTop = accTop + DT.Space.hairline + DT.Space.s4
            runOn.frame = NSRect(x: listX, y: headerTop, width: w - listX * 2, height: DT.Size.sectionHeader)
            let cols = columns
            let cw = ((w - inset * 2 - CGFloat(cols - 1) * DT.Space.s8) / CGFloat(cols)).rounded(.down)
            for (i, c) in cards.enumerated() {
                let r = i / cols, col = i % cols
                c.frame = NSRect(x: inset + CGFloat(col) * (cw + DT.Space.s8), y: headerTop + DT.Size.sectionHeader + CGFloat(r) * (cardH + DT.Space.s8),
                                 width: cw, height: cardH)
            }
        }
        layoutFooter()
    }

    private func layoutFooter() {
        let w = bounds.width, top = bounds.height - footerH
        let ch = DT.Size.control
        let y = top + (footerH - ch) / 2
        let pw = min(primaryButton.intrinsicContentSize.width, w / 2)
        primaryButton.frame = NSRect(x: w - inset - pw, y: y, width: pw, height: ch)
        let cw = cancelButton.intrinsicContentSize.width
        cancelButton.frame = NSRect(x: primaryButton.frame.minX - DT.Space.s8 - cw, y: y, width: cw, height: ch)
        hints.frame = NSRect(x: inset, y: top, width: max(0, cancelButton.frame.minX - DT.Space.s16 - inset), height: footerH)
    }

    // MARK: State → views

    private func buildCards() {
        let accounts = page?.accounts ?? []
        guard cards.map(\.account.id) != accounts.map(\.id) else { return }
        cards.forEach { $0.removeFromSuperview() }
        cards = accounts.enumerated().map { i, a in
            let c = LauncherAccountCard(account: a)
            c.onClick = { [weak self] in
                self?.page?.chooseAccount(i)
                self?.sync()
                self?.focus()
            }
            addSubview(c)
            return c
        }
        needsLayout = true
    }

    /// Pushes the page into the views: the visible rows, the footer, the cards. After every key, click and data change.
    func sync(scroll: Bool = true) {
        guard let p = page else { return }
        var shortcuts: [Int: Int] = [:]
        if commandHeld { for n in 1...9 { if let i = p.nthRow(n) { shortcuts[i] = n } } }
        list.emptyState = nil
        list.update(items: p.items, selected: p.selected, shortcuts: shortcuts)
        if scroll { list.ensureVisible(p.selected) }
        if primaryButton.title != p.primaryTitle { primaryButton.title = p.primaryTitle }
        primaryButton.isEnabled = p.primaryEnabled
        hints.items = p.hints
        worktree.apply(on: p.worktreeActive, available: p.repoAvailable, branch: p.branch)
        if worktree.widthChanged { worktree.widthChanged = false; runOn.needsLayout = true; runOn.needsDisplay = true }
        let chosen = p.chosenIdx
        for (i, c) in cards.enumerated() {
            c.limit = p.limits.indices.contains(i) ? p.limits[i] : nil
            c.note = p.tag(i)
            c.isChosen = i == chosen
            c.isExhausted = p.exhausted(i)
            c.login = p.login(i)
        }
        layoutFooter()
        reportHighlight()
    }

    private func reportHighlight() {
        let tab = hoverTab ?? page?.highlightedTab
        guard tab != lastHighlight else { return }
        lastHighlight = tab
        if let tab { actions?.highlight?(tab) }
    }

    /// "Past sessions · loading…" only if the folder's scan is still out after ~150 ms (9b.7).
    private func scheduleLoadingState() {
        let token = openToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.openToken == token, let p = self.page, p.past == nil || !p.pastLoaded else { return }
            p.showLoading = true
            self.sync(scroll: false)
        }
    }

    // MARK: Input

    private func queryChanged(_ q: String) {
        list.keyUsed()
        page?.setQuery(q)
        sync()
    }

    func activate() {
        page?.activate(clickCount: 2, force: true)
        if window != nil { sync(scroll: false) }
    }

    private func rowClicked(_ i: Int, clickCount: Int) {
        guard let p = page else { return }
        p.select(i)
        sync(scroll: false)
        p.activate(clickCount: clickCount)
        if window != nil { focus() }
    }

    private func rowHovered(_ i: Int?) {
        var tab: UUID?
        if let i, let p = page, p.items.indices.contains(i), let key = p.items[i].row?.key, key.hasPrefix("s:") {
            tab = UUID(uuidString: String(key.dropFirst(2)))
        }
        hoverTab = tab
        reportHighlight()
    }

    func controlTextDidChange(_ obj: Notification) {
        // MSearchField keeps its clear button in step and calls onChange → queryChanged.
        search.controlTextDidChange(obj)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        handle(sel)
    }

    /// The list's keys, from the field editor or the debug socket.
    @discardableResult
    func handle(_ sel: Selector) -> Bool {
        guard let p = page else { return false }
        // Keys act on the lit row, and only one is lit (LauncherListView.litByPointer).
        let lit = list.litByPointer
        list.keyUsed()
        switch sel {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)), #selector(NSResponder.scrollPageDown(_:)),
             #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)):
            if let lit { p.select(lit) }
        case #selector(NSResponder.insertNewline(_:)):
            if let lit { rowClicked(lit, clickCount: 1); return true }
        default: break
        }
        switch sel {
        case #selector(NSResponder.moveDown(_:)): p.move(1)
        case #selector(NSResponder.moveUp(_:)): p.move(-1)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): p.move(8)
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): p.move(-8)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)): p.move(-p.items.count)
        case #selector(NSResponder.moveToEndOfDocument(_:)): p.move(p.items.count)
        case #selector(NSResponder.insertTab(_:)): _ = p.tab(1)
        case #selector(NSResponder.insertBacktab(_:)): _ = p.tab(-1)
        case #selector(NSResponder.insertNewline(_:)): activate(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            // Esc clears the field first, then closes.
            if !search.stringValue.isEmpty {
                search.stringValue = ""
                queryChanged("")
                return true
            }
            close()
            return true
        default: return false
        }
        sync()
        return true
    }

    /// ⌘L, ⌘B, ⌘P, ⌘N and ⌘1–9 while the sheet has the keyboard (window key equivalents run before the main
    /// menu's, so these win over the sidebar's ⌘1–9 while the sheet is up).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let window, let first = window.firstResponder as? NSView, first.isDescendant(of: self) else {
            return super.performKeyEquivalent(with: event)
        }
        return handleShortcut(event) || super.performKeyEquivalent(with: event)
    }

    func handleShortcut(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods == .command, let ch = event.charactersIgnoringModifiers?.lowercased() else { return false }
        return shortcut(ch)
    }

    /// One ⌘ shortcut by its key ("l", "b", "p", "n", "1"…"9").
    @discardableResult
    func shortcut(_ ch: String) -> Bool {
        guard let p = page else { return false }
        switch ch {
        case "l": p.continueLast(); if window != nil { sync() }
        case "b": p.setWorktree(!p.worktreeOn); sync(scroll: false)
        case "p": p.togglePin(); sync()
        case "n":
            // ⌘N again: start the new session (the field's text is its first prompt).
            if let i = p.items.firstIndex(where: { $0.key == "new" }) { p.select(i) }
            activate()
        default:
            guard let n = Int(ch), (1...9).contains(n) else { return false }
            guard let i = p.nthRow(n) else { NSSound.beep(); return true }
            p.select(i)
            setCommandHeld(false)
            activate()
        }
        return true
    }

    private func setCommandHeld(_ held: Bool) {
        guard held != commandHeld else { return }
        commandHeld = held
        sync(scroll: false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor); self.flagsMonitor = nil }
        guard window != nil else { return }
        // Holding ⌘ shows ⌘1…⌘9 on the first nine rows, as in ⌘K.
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
            MainActor.assumeIsolated { self?.setCommandHeld(mods == .command) }
            return e
        }
    }

    // Clicks on the content's own background stay inside the sheet (the host dismisses on outside clicks).
    override func mouseDown(with event: NSEvent) { focus() }
    override func rightMouseDown(with event: NSEvent) {}

    // Nothing to paint: the sheet's surface is the background.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Project home: \(SessionStore.projectName(project))" }

    /// One line per list row, then the footer and the cards (debug socket `projecthome state`).
    var debugState: String {
        guard let p = page else { return "closed" }
        var lines: [String] = []
        lines.append("project=\(project) open=\(ProjectHome.isOpen) height=\(frozenHeight.map { "\(Int($0))" } ?? "-") past=\(p.past.map { "\($0.count)" } ?? "nil") loaded=\(p.pastLoaded)")
        lines.append("primary=\"\(p.primaryTitle)\" enabled=\(p.primaryEnabled) start_account=\(p.accounts.indices.contains(p.startIdx) ? p.accounts[p.startIdx].displayName : "-") worktree=\(p.worktreeActive) branch=\(p.branch) repo=\(p.repoAvailable)")
        lines.append("git=\(header.debugText) hints=\(p.hints.map { $0.0 + " " + $0.1 }.joined(separator: ", "))")
        lines.append("cards=" + cards.enumerated().map { i, c in "\(c.account.displayName)\(i == p.chosenIdx ? "*" : "")[\(p.tag(i) ?? "")]" }.joined(separator: " "))
        for (i, it) in p.items.enumerated() {
            switch it {
            case .header(let t, let n): lines.append("  -- \(t)\(n.map { " (\($0))" } ?? "")")
            case .row(let r):
                let extras = [r.subtitle, r.detail, r.time, r.account?.displayName, r.live].compactMap { $0 }.joined(separator: " | ")
                lines.append("\(i == p.selected ? "> " : "  ")\(r.title)\(extras.isEmpty ? "" : "  [\(extras)]")")
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Header (path and git)

/// The line under the title: the folder's path (mono, muted, cut in the middle) and, when it is a repository,
/// its branch with ahead/behind and changes, and the branch's pull request when GitStatusCenter knows it. The
/// branch chip is display only here (no click, so no hover: DESIGN.md §3); the pull request chip opens it.
/// The line's height is fixed, so git arriving later never moves the rows below.
final class ProjectHomeHeader: NSView {
    var path = "" { didSet { if path != oldValue { needsDisplay = true; syncPin() } } }
    /// T5: pins this folder to the sidebar (or unpins it), at the line's trailing end after the git chips. The
    /// only control on the line; filled while pinned.
    private(set) lazy var pinButton: MIconButton = {
        let b = MIconButton("pin", label: "Pin project to the sidebar", size: .row) { [weak self] in self?.togglePin() }
        b.isFocusable = false
        return b
    }()
    private var pinObserver: NSObjectProtocol?
    private let branch: GitBranchChip = {
        let c = GitBranchChip {}
        c.onClick = nil
        c.isFocusable = false
        return c
    }()
    private lazy var pull = GitPullChip { [weak self] in
        if let u = self?.shown?.pr?.url { SafeOpen.web(u) }
    }
    private(set) var shown: GitChipState?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(branch)
        addSubview(pull)
        addSubview(pinButton)
        branch.isHidden = true
        pull.isHidden = true
        // Pinned or unpinned from the sidebar or ⌘K while the sheet is open: the button follows.
        pinObserver = NotificationCenter.default.addObserver(forName: PinnedProjects.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncPin() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { if let pinObserver { NotificationCenter.default.removeObserver(pinObserver) } }

    override var isFlipped: Bool { true }

    private func togglePin() {
        guard !path.isEmpty else { return }
        let pinned = PinnedProjects.toggle(path)
        syncPin()
        if let w = window { MToast.show(pinned ? "Pinned to the sidebar" : "Unpinned", symbol: pinned ? "pin" : "pin.slash", in: w) }
    }

    private func syncPin() {
        let pinned = !path.isEmpty && PinnedProjects.isPinned(path)
        let symbol = pinned ? "pin.fill" : "pin"
        if pinButton.symbol != symbol { pinButton.symbol = symbol }
        let label = pinned ? "Unpin project from the sidebar" : "Pin project to the sidebar"
        if pinButton.accessibilityText != label { pinButton.accessibilityText = label; pinButton.toolTip = label }
        pinButton.isSelected = false
    }

    func show(_ state: GitChipState?, animated: Bool) {
        guard state != shown else { return }
        let appearing = shown == nil && state != nil
        if animated, !appearing, state != nil { MMotion.crossfade(self) }
        shown = state
        if let state {
            branch.state = state.head
            // Read-only here: the chip's own description ends with "Open the Diff page".
            branch.accessibilityText = GitBranchChip.describe(state.head).replacingOccurrences(of: ". Open the Diff page", with: "")
            pull.pr = state.pr
        }
        branch.isHidden = state == nil
        pull.isHidden = state?.pr == nil
        needsLayout = true
        needsDisplay = true
        if animated, appearing {
            MMotion.appear(branch)
            if !pull.isHidden { MMotion.appear(pull) }
        }
    }

    /// The pin's 24 pt button is wider than its glyph by this much on each side.
    private var pinPad: CGFloat { ((DT.Size.iconButtonInRow - DT.Size.leadingSlot) / 2).rounded() }
    /// Where the git chips end: 8 pt before the pin's glyph, whose right edge is the body's 24 pt line (its
    /// button bleeds past the line by its own padding, like the sheet's close button above it).
    private var chipsMaxX: CGFloat { bounds.width - DT.Size.leadingSlot - DT.Space.s8 }

    private var chipsMinX: CGFloat {
        var x = chipsMaxX
        if !pull.isHidden { x -= pull.intrinsicContentSize.width + DT.Space.s4 }
        if !branch.isHidden { x -= branch.intrinsicContentSize.width }
        return x
    }

    override func layout() {
        super.layout()
        let y = ((bounds.height - DT.Size.chip) / 2).rounded()
        let s = DT.Size.iconButtonInRow
        pinButton.frame = NSRect(x: bounds.width - s + pinPad, y: ((bounds.height - s) / 2).rounded(), width: s, height: s)
        var x = chipsMaxX
        if !pull.isHidden {
            let w = pull.intrinsicContentSize.width
            x -= w
            pull.frame = NSRect(x: x, y: y, width: w, height: DT.Size.chip)
            x -= DT.Space.s4
        }
        let bw = min(branch.intrinsicContentSize.width, max(0, x - bounds.width / 3))
        branch.frame = NSRect(x: x - bw, y: y, width: bw, height: DT.Size.chip)
    }

    override func draw(_ dirtyRect: NSRect) {
        let right = (branch.isHidden ? pinButton.frame.minX + pinPad : branch.frame.minX) - DT.Space.s12
        MDraw.text(Fmt.shortPath(path), in: NSRect(x: 0, y: 0, width: max(0, right), height: bounds.height),
                   font: DT.font(.mono), color: DT.muted, middle: true)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { Fmt.shortPath(path) }

    var debugText: String {
        guard let s = shown else { return "none" }
        var t = s.head.displayBranch + " +\(s.head.ahead) -\(s.head.behind) changes=\(s.head.changes)"
        if let pr = s.pr { t += " pr=#\(pr.number)" }
        return t
    }
}

// MARK: - Debug socket

extension ProjectHome {
    /// projecthome <path> | open <path>: opens the sheet for that folder, as the project row's + will.
    /// projecthome pins …: the sidebar's pinned projects (T5, SidebarController.debugPins); `pin` toggles the open
    /// sheet's project pin (its header button).
    /// projecthome state | timing | close | type <text> | key <down|up|enter|esc|tab|backtab> | cmd <l|b|p|n|1-9>
    ///   | account <index> | row <n>: drives an open sheet (test instances are never activated, so real key
    /// events can't reach its field).
    static func debug(_ args: [String], _ wc: MainWindowController) -> String {
        let joined = args.joined(separator: " ")
        let first = args.first ?? "state"
        let rest = args.count > 1 ? args[1...].joined(separator: " ") : ""
        func path(_ s: String) -> String { (s as NSString).expandingTildeInPath }
        if first.hasPrefix("/") || first.hasPrefix("~") {
            wc.showProjectHome(path(joined))
            return current?.debugState ?? "error: not open"
        }
        switch first {
        case "open":
            guard !rest.isEmpty else { return "error: projecthome open <path>" }
            wc.showProjectHome(path(rest))
            return current?.debugState ?? "error: not open"
        case "newinproject":
            // What ⌘N does (the menu item's action), for the selected tab.
            wc.newSessionInProject(nil)
            return current?.debugState ?? "launcher=\(wc.sheetID ?? "none")"
        case "close": dismiss(); return "ok"
        case "pins":
            // T5: the sidebar's pinned projects (SidebarController.debugPins).
            guard let sidebar = SidebarController.main else { return "error: no sidebar" }
            return sidebar.debugPins(Array(args.dropFirst()))
        case "timing": return wc.lastSheetTiming
        case "state": return current?.debugState ?? "closed"
        default: break
        }
        guard let c = current else { return "error: not open" }
        switch first {
        case "type":
            c.search.stringValue = rest
            c.search.onChange?(rest)
        case "key":
            let sel: Selector
            switch rest {
            case "down": sel = #selector(NSResponder.moveDown(_:))
            case "up": sel = #selector(NSResponder.moveUp(_:))
            case "enter": sel = #selector(NSResponder.insertNewline(_:))
            case "esc": sel = #selector(NSResponder.cancelOperation(_:))
            case "tab": sel = #selector(NSResponder.insertTab(_:))
            case "backtab": sel = #selector(NSResponder.insertBacktab(_:))
            default: return "error: key <down|up|enter|esc|tab|backtab>"
            }
            c.handle(sel)
        case "cmd":
            guard c.shortcut(rest.lowercased()) else { return "error: cmd <l|b|p|n|1-9>" }
        case "pin":
            c.header.pinButton.perform()
            return "pinned=\(PinnedProjects.isPinned(c.project)) button=\(c.header.pinButton.accessibilityText ?? "")\n" + (current?.debugState ?? "closed")
        case "account":
            guard let i = Int(rest) else { return "error: account <index>" }
            c.page?.chooseAccount(i)
            c.sync()
        case "row":
            guard let n = Int(rest), let p = c.page, let i = p.nthRow(n) else { return "error: row <n>" }
            p.select(i)
            c.sync()
        default:
            return "error: projecthome <path> | open <path> | state | timing | close | type | key | cmd | account | row"
        }
        return current?.debugState ?? "closed"
    }
}

// MARK: - Self-test (part of `--component-png launcher <path> --selftest`)

#if !MOCHI_LEAN
/// Demo data with one more past session that is live outside Mochi's tabs (it must never resume).
@MainActor
private final class ProjectHomeTestData: LauncherData {
    let demo = DemoLauncherData()
    var accounts: [Account] { demo.accounts }
    func fiveHour(_ account: Account) -> Limit? { demo.fiveHour(account) }
    var projects: [String] { demo.projects }
    var liveSessions: [LauncherSession] { demo.liveSessions }
    private var last: [String: String] = [:]
    func lastAccount(for folder: String) -> String? { last[folder] }
    func setLastAccount(_ accountId: String, for folder: String) { last[folder] = accountId }
    func pastSessions(forProject folder: String, completion: @escaping ([PastSession]) -> Void) {
        demo.pastSessions(forProject: folder) { list in
            var out = list
            out.insert(PastSession(sessionId: "elsewhere", account: self.demo.accounts[0], path: "/tmp/elsewhere.jsonl", cwd: folder,
                                   modified: Date().addingTimeInterval(-60), startedAt: Date().addingTimeInterval(-3600), sizeBytes: 0,
                                   firstPrompt: "Running in another terminal", title: "Elsewhere", lastPrompt: nil, isLive: true), at: 1)
            completion(out)
        }
    }
    func tabId(forClaudeSession sessionId: String) -> UUID? { demo.tabId(forClaudeSession: sessionId) }
    var cachedRecentSessions: [PastSession] { [] }
    func hasHistory(_ folder: String) -> Bool? { true }
}

extension ProjectHome {
    static func selfTest(_ check: (Bool, String) -> Void) -> Bool {
        var ok = true
        func expect(_ c: Bool, _ what: String) { check(c, "project home: " + what); ok = ok && c }
        func spin(_ t: Double) {
            let end = Date().addingTimeInterval(t)
            while Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
        }
        let data = ProjectHomeTestData()
        let folder = DemoLauncherData.base + "/claudes"
        let key = ProjectHomePage.standard(folder)
        defer {
            UserDefaults.standard.removeObject(forKey: ProjectHomePage.pinnedKey(key))
            UserDefaults.standard.removeObject(forKey: ProjectHomePage.worktreeKey(key))
        }
        UserDefaults.standard.removeObject(forKey: ProjectHomePage.pinnedKey(key))
        var started: (String, String)?, resumed: (String, String, String)?, jumped: UUID?
        let actions = Actions(start: { a, f in started = (a.name, f) }, resume: { a, id, f in resumed = (a.name, id, f) },
                              jump: { jumped = $0 })
        let content = prepare(project: folder, data: data, outside: [], actions: actions)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1280, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        window.contentView = host
        content.frame = NSRect(x: 320, y: 100, width: width, height: content.preferredHeight(maxHeight: 640))
        host.addSubview(content)
        content.layoutSubtreeIfNeeded()
        guard let p = content.page else { expect(false, "page"); return false }
        func cmd(_ s: Selector) { content.handle(s) }
        func type(_ q: String) { content.search.stringValue = q; content.search.onChange?(q) }
        func rowTitles() -> [String] { p.items.compactMap(\.row).map(\.title) }

        expect(p.isStartSelected, "opens on New session")
        expect(p.primaryTitle == "Start on claude", "no last account here → most headroom (claude): \(p.primaryTitle)")
        expect(p.items.contains { $0 == .header("Running now", count: nil) } && rowTitles().contains("Mochi stable signing"),
               "Running now lists this project's tab")
        let h0 = content.preferredHeight(maxHeight: 640)
        spin(0.05)
        expect(content.preferredHeight(maxHeight: 640) == h0, "the sheet's height doesn't move when past sessions land")
        expect(p.items.contains { $0 == .header("Past sessions", count: 9) }, "past sessions: 9 (the one open in a tab is under Running now)")
        expect(p.items.compactMap(\.row).first { $0.key == "last" }?.subtitle == "Terminal window M1", "Continue last = newest not running")

        // Running elsewhere: says where, never resumes.
        type("elsewhere")
        cmd(#selector(NSResponder.moveDown(_:)))
        expect(p.selectedPast?.sessionId == "elsewhere", "search finds the live session")
        expect(!p.primaryEnabled && p.primaryTitle == "Running elsewhere", "a session running elsewhere can't be resumed: \(p.primaryTitle)")
        expect(p.items.compactMap(\.row).first { $0.key == "r:/tmp/elsewhere.jsonl" }?.live == "live elsewhere", "its row says where it runs")
        resumed = nil
        cmd(#selector(NSResponder.insertNewline(_:)))
        expect(resumed == nil, "enter does nothing on it")

        // Search and resume on the session's own account, in its own folder.
        type("lid closed")
        expect(!rowTitles().contains("Continue last"), "Continue last hides while searching")
        cmd(#selector(NSResponder.moveDown(_:)))
        expect(p.primaryTitle == "Resume on claude", "search → resume on its account: \(p.primaryTitle)")
        cmd(#selector(NSResponder.insertNewline(_:)))
        expect(resumed?.0 == "claude" && resumed?.1 == "a6" && resumed?.2 == folder, "enter resumes a6 on claude in its folder")
        expect(data.lastAccount(for: folder) == data.accounts[1].id, "resuming remembers the account for this project")

        // Esc clears the field first.
        cmd(#selector(NSResponder.cancelOperation(_:)))
        expect(content.search.stringValue.isEmpty && rowTitles().contains("Continue last"), "esc clears the search first")

        // ⌘L: continue last.
        resumed = nil
        expect(content.shortcut("l"), "⌘L handled")
        expect(resumed?.0 == "nora" && resumed?.1 == "a2", "⌘L resumes the newest past session on its account")

        // Pins: remembered per project, pinned first with a pin mark.
        type("backoff")
        cmd(#selector(NSResponder.moveDown(_:)))
        expect(p.selectedPast?.sessionId == "a5", "selected a5")
        content.shortcut("p")
        type("")
        let pastRows = p.items.compactMap(\.row).filter { $0.key.hasPrefix("r:") }
        expect(pastRows.first?.title == "Usage backoff on 429" && pastRows.first?.lead == .symbol("pin.fill"), "a pinned session leads Past sessions")
        expect(UserDefaults.standard.stringArray(forKey: ProjectHomePage.pinnedKey(key)) == ["a5"], "pins are saved per project")

        // ⇥ picks the account for a new session (from any row it moves to New session first).
        cmd(#selector(NSResponder.moveToEndOfDocument(_:)))
        cmd(#selector(NSResponder.insertTab(_:)))
        expect(p.isStartSelected && p.primaryTitle == "Start on claude", "⇥ from a past row → New session, on the account it would start on")
        cmd(#selector(NSResponder.insertTab(_:)))
        expect(p.primaryTitle == "Start on nora", "⇥ cycles the account")
        cmd(#selector(NSResponder.insertBacktab(_:)))
        cmd(#selector(NSResponder.insertBacktab(_:)))
        expect(p.primaryTitle == "Start on nora", "⇧⇥ cycles back (wrapping)")
        type("fix the flaky test")
        cmd(#selector(NSResponder.insertNewline(_:)))
        expect(started?.0 == "nora" && started?.1 == folder, "enter starts here on the chosen account")
        expect(data.lastAccount(for: folder) == data.accounts[0].id, "starting remembers the account")
        _ = FirstPrompt.take(for: Launch(kind: .claude(resume: nil), cwd: folder, configDir: nil))

        // Worktree choice: remembered per project (unavailable outside a repository, without forgetting it).
        p.setWorktree(true)
        expect(UserDefaults.standard.bool(forKey: ProjectHomePage.worktreeKey(key)) == p.repoAvailable, "the worktree choice is saved per project")

        // A reopen defaults to the account last used here.
        let again = prepare(project: folder, data: data, outside: [], actions: actions)
        guard let p2 = again.page else { expect(false, "reopened page"); return false }
        expect(p2.accounts[p2.startIdx].name == "nora" && p2.tag(0) == "last used here", "reopen → last used account")
        expect(p2.worktreeOn == p.repoAvailable, "reopen → the worktree choice")
        AccountLogin.staged[p2.accounts[p2.startIdx].id] = .expired
        expect(p2.accounts[p2.defaultAccount()].name == "claude", "a last-used account that needs a login isn't the automatic choice")
        AccountLogin.staged = [:]

        // Jump: one row, one action.
        if let i = p2.items.firstIndex(where: { $0.row?.key.hasPrefix("s:") == true }) { p2.select(i) }
        again.handle(#selector(NSResponder.insertNewline(_:)))
        expect(jumped == data.demo.t4, "enter on a running row jumps to its tab")

        // Scroller rule: row content ends at least 12 pt before the list's edge.
        again.sync()
        again.layoutSubtreeIfNeeded()
        let list = again.list
        let rows = (0..<p2.items.count).compactMap { list.rowView(at: $0) }
        let clear = rows.allSatisfy { list.bounds.width - ($0.frame.maxX - LauncherListView.contentInset) >= LauncherListView.knobClearance }
        expect(!rows.isEmpty && clear, "row content clears the knob (\(rows.first.map { Int(list.bounds.width - $0.frame.maxX + LauncherListView.contentInset) } ?? -1) pt)")
        again.closed()
        return ok
    }
}
#endif
