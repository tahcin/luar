import Combine
import SwiftUI
import UserNotifications
import ServiceManagement

/// Everything the menu bar shows. Event-driven (spec 6a): file-system events for sessions, accounts,
/// transcripts, what the sessions said about usage (StatusLine.swift) and Claude Code's own copy of it, and
/// process-exit events for crashed sessions. No repeating timer: at most one wake-up is pending, for the moment a
/// number gets old or a limit resets.
@MainActor
final class Store: ObservableObject {
    @Published var accounts: [Account] = [] { didSet { scheduleRender() } }
    @Published var usage: [String: Usage] = [:] { didSet { scheduleRender() } }
    @Published var sessions: [String: [RunningSession]] = [:] { didSet { scheduleRender() } }
    @Published var tokens: [String: AccountTokens] = [:]
    @Published var recentFolders: [String] = []
    /// The refresh button's spinner. Only published while the popover is open, so background
    /// refreshes don't re-render the hidden popover.
    @Published var refreshing = false
    /// True during the first transcript scan only ("counting…").
    @Published var scanningTokens = false
    @Published var menuBarImage: NSImage?
    @Published var expanded = Set<String>()
    @Published private(set) var popoverOpen = false
    /// Natural height of the account tiles, so the popover can grow with them up to the screen's height.
    @Published var gridHeight: CGFloat = 0
    /// Claude pids running in one of Mochi's own terminal tabs → that tab (spec 5.5). Followed only
    /// while the popover is open.
    @Published private(set) var mochiTabs: [Int32: UUID] = [:]
    /// Set by MenuPanel.
    var closePopover: () -> Void = {}

    /// Keep the Mac awake, lid closed too.
    let awake = AwakeController()

    /// Built off the main thread (its init decodes a ~1 MB cache) when fetching starts.
    private var scanner: TokenScanner?
    private var bag = Set<AnyCancellable>()
    private var firedAlerts = Set<String>()
    /// Accounts that were at 80% or more, and when that resets: told once it has.
    private var highs: [String: Date] = [:]
    private var menuBarKey = ""
    private var renderScheduled = false
    /// What the sessions started here last said, by configuration folder.
    private var readings: LimitReadings?
    /// Asks for the accounts nobody speaks for.
    private(set) lazy var usageLook = UsageLook(store: self)
    /// The next moment a number changes by itself.
    private var usageWake: DispatchWorkItem?
    /// When `claude auth status` was last asked about an account, and accounts waiting for their next look.
    private var loginLooked: [String: Date] = [:]
    private var loginPending = Set<String>()
    /// Some account was found logged in since launch: so "not logged in" isn't just a keychain Claude can't reach.
    private var loginSeen = false
    /// Who was last logged in to an account's folder.
    private var lastEmail: [String: String] = [:]
    /// Accounts whose transcripts were searched for Claude's last word since launch (AccountLogin).
    private var answersSearched = Set<String>()
    /// Per session: the status change its transcript was last looked at for.
    private var answersReadAt: [Int32: Date] = [:]
    private let canNotify = Bundle.main.bundleIdentifier != nil

    // Watches, per account id.
    private struct Watches { let sessions: FSWatch; let config: PathWatch }
    private var watches: [String: Watches] = [:]
    private var transcriptWatch: TranscriptWatch?
    private var transcriptWatchPaths: [String] = []
    private var accountsWatch: PathWatch?
    private var accountsPending = false
    private var exitWatches: [Int32: DispatchSourceProcess] = [:]
    /// Pids whose exit already fired; never watched again while they stay listed (see watchExits).
    private var exitedPids = Set<Int32>()
    private var observers: [NSObjectProtocol] = []
    private var appearanceWatch: NSKeyValueObservation?
    private var snapshotWatch: AnyCancellable?

    /// Claude Code's saved usage per account, re-read only when its .claude.json changes.
    private var savedUsage: [String: Usage] = [:]
    private var configReadAt: [String: Date] = [:]
    private var configPending = Set<String>()

    /// Transcripts changed since the last scan; nil means walk everything.
    private var dirtyTranscripts: Set<String>? = nil
    private var tokenScanPending: DispatchWorkItem?
    private var tokenScanRunning = false
    private var lastTokenScan = Date.distantPast
    private var tokenScanDay = ""

    /// `deferred`: the app at launch (spec 9b.1). Init then does only what the first window frame needs
    /// (the account list); the app delegate calls `startWatching()` right after the first frame and
    /// `startFetching()` a moment later. Everyone else (screenshots, previews) gets everything at once.
    init(deferred: Bool = false) {
        accounts = AccountDiscovery.discover()
        awake.notify = { [weak self] in self?.notify($0, $1) }
        awake.objectWillChange
            .sink { [weak self] in
                self?.objectWillChange.send()
                self?.scheduleRender()
            }
            .store(in: &bag)
        guard !deferred else { return }
        startWatching()
        startFetching()
    }

    private var watching = false
    private var fetching = false

    /// File and system watches, sessions, and Claude Code's saved usage (parsed off the main thread).
    func startWatching() {
        guard !watching else { return }
        watching = true
        let list = accounts
        for a in list {
            configReadAt[a.id] = Date()
            if !a.email.isEmpty { lastEmail[a.id] = a.email }
        }
        readings = LimitReadings { [weak self] in self?.heardLimits($0) }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let saved = list.map { ($0.id, SavedUsage.read($0)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for (id, u) in saved where self.savedUsage[id] == nil { self.savedUsage[id] = u }
                    self.applyUsage()
                }
            }
        }
        syncWatches()
        // New or removed account folders. Entries only: the accounts' own trees are watched per account.
        accountsWatch = PathWatch(path: Paths.accountsDir.path) { [weak self] in
            MainActor.assumeIsolated { self?.accountsDirChanged() }
        }
        if let app = NSApp {
            appearanceWatch = app.observe(\.effectiveAppearance) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.scheduleRender() } }
            }
        }
    }

    /// What can wait until the window stands: the logins and the token totals.
    func startFetching() {
        guard !fetching else { return }
        fetching = true
        startWatching()
        // Akari asks only when the person presses the button (NoticePermission).
        if canNotify, !AppCopy.opensBehind, !Look.akari { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        // A look at the usage also says whether the login works: only the others are asked about that.
        let due = Set(accounts.filter { usageLook.looksAtLaunch($0) }.map(\.id))
        lookAtLogins(accounts.filter { !due.contains($0.id) })
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in MainActor.assumeIsolated { self?.usageLook.tick(atLaunch: true) } }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let scanner = TokenScanner()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.scanner = scanner
                    Task { await self.refreshTokens() }
                }
            }
        }
    }

    /// The menu bar image is only drawn while there is a menu bar item (MenuPanel turns this on), so a
    /// `--no-menu-bar` instance and the launch path before it never pay for the SwiftUI snapshot.
    private(set) var menuBarEnabled = false

    func enableMenuBar() {
        guard !menuBarEnabled else { return }
        menuBarEnabled = true
        renderMenuBar()
    }

    func setPopoverOpen(_ open: Bool) {
        guard open != popoverOpen else { return }
        popoverOpen = open
        followMochiTabs(open)
        if open {
            // Cheap, and catches in-place edits the folder watch can't see (e.g. .primary-name).
            rediscoverAccounts()
            awake.refresh()
            // Count now, not later: ask FSEvents for what it's holding, then scan what changed (and
            // re-total on a new day).
            transcriptWatch?.flush()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.popoverOpen else { return }
                    if self.dirtyTranscripts != [] || self.tokenScanDay != Self.today() { Task { await self.refreshTokens() } }
                }
            }
            // An app that stays open for days: is everyone still logged in?
            lookAtLogins(accounts.filter { loginLooked[$0.id].map { $0.timeIntervalSinceNow < -Self.loginsHold } ?? false })
            usageLook.tick(opened: true)
        } else {
            refreshing = false
        }
    }

    /// The refresh button of the old popover: counts the tokens again. Usage numbers come by themselves.
    func refreshAll() {
        refreshing = popoverOpen
        Task { await refreshTokens(); refreshing = false }
    }

    // MARK: watching

    private func syncWatches() {
        let ids = Set(accounts.map(\.id))
        for (id, w) in watches where !ids.contains(id) {
            w.sessions.stop(); w.config.stop()
            watches[id] = nil
            sessions[id] = nil
            savedUsage[id] = nil
            AccountLogin.forget(id)
            usage[id] = nil; highs[id] = nil; loginLooked[id] = nil; lastEmail[id] = nil
        }
        for a in accounts where watches[a.id] == nil {
            let id = a.id
            let sessionsWatch = FSWatch(directory: a.dir.appendingPathComponent("sessions"), latency: 0.5) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadSessions(id) }
            }
            let configWatch = PathWatch(path: a.configFile.path) { [weak self] in
                MainActor.assumeIsolated { self?.configChanged(id) }
            }
            watches[id] = Watches(sessions: sessionsWatch, config: configWatch)
            reloadSessions(id)
        }
        // One stream for every account's transcripts, however many sessions are streaming: fseventsd
        // batches them (in practice one delivery per ~15 s while anything writes, none while idle);
        // scans are coalesced further in scheduleTokenScan.
        let projects = accounts.map { $0.dir.appendingPathComponent("projects").path }
        if transcriptWatchPaths != projects {
            transcriptWatchPaths = projects
            transcriptWatch?.stop()
            transcriptWatch = TranscriptWatch(paths: projects, latency: 60) { [weak self] changed in
                MainActor.assumeIsolated { self?.transcriptsChanged(changed) }
            }
        }
    }

    private func accountsDirChanged() {
        guard !accountsPending else { return }
        accountsPending = true
        // A new account folder fills in over a moment (claude-add); look once it settles.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                self?.accountsPending = false
                self?.rediscoverAccounts()
            }
        }
    }

    private func rediscoverAccounts() {
        let found = AccountDiscovery.discover(fresh: true)
        guard found != accounts else { return }
        let added = Set(found.map(\.id)).subtracting(accounts.map(\.id))
        accounts = found
        syncWatches()
        MainWindowController.existing?.sessions.setAccounts(found)
        if !added.isEmpty {
            for id in added { savedUsage[id] = found.first { $0.id == id }.flatMap(SavedUsage.read) }
            for a in found where added.contains(a.id) && !a.email.isEmpty { lastEmail[a.id] = a.email }
            applyUsage()
            lookAtLogins(found.filter { added.contains($0.id) })
            dirtyTranscripts = nil
            Task { await refreshTokens() }
        }
    }

    // MARK: sessions

    private func reloadSessions(_ id: String) {
        guard let a = accounts.first(where: { $0.id == id }) else { return }
        let list = SessionReader.read(a)
        listenForAnswers(a, list, first: sessions[id] == nil)
        if sessions[id] != list { sessions[id] = list }
        watchExits()
    }

    /// Claude Code removes its sessions file on a clean exit (a file event); a crash leaves it behind,
    /// so also watch each session's process for its exit.
    ///
    /// A process stuck exiting (state E) stays in its sessions file, and a new exit source on it fires at
    /// once: re-watching it after the reload looped at 100% CPU (QA round 1). A pid is watched only once.
    private func watchExits() {
        let pids = Set(sessions.values.flatMap { $0.map(\.pid) })
        for (pid, src) in exitWatches where !pids.contains(pid) { src.cancel(); exitWatches[pid] = nil }
        exitedPids.formIntersection(pids)
        for pid in pids where exitWatches[pid] == nil && !exitedPids.contains(pid) {
            let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            src.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.exitWatches[pid]?.cancel()
                    self.exitWatches[pid] = nil
                    self.exitedPids.insert(pid)
                    for (id, list) in self.sessions where list.contains(where: { $0.pid == pid }) { self.reloadSessions(id) }
                }
            }
            exitWatches[pid] = src
            src.resume()
        }
    }

    /// While the popover is open, follow which sessions run in Mochi's own window so their rows link there.
    private func followMochiTabs(_ on: Bool) {
        snapshotWatch = nil
        guard on, let live = MainWindowController.existing?.sessions else {
            if on, !mochiTabs.isEmpty { mochiTabs = [:] }
            return
        }
        snapshotWatch = live.$snapshot
            .map { snap in
                var map: [Int32: UUID] = [:]
                for s in snap.live { if let pid = s.claudePid { map[pid] = s.id } }
                return map
            }
            .removeDuplicates()
            .sink { [weak self] map in if self?.mochiTabs != map { self?.mochiTabs = map } }
    }

    /// The Mochi tab a session runs in, if any.
    func mochiTab(for session: RunningSession) -> UUID? { mochiTabs[session.pid] }

    // MARK: login (AccountLogin.swift)

    /// A turn ended: did Claude answer, or say that the login expired? One read of the transcript's end per turn, a
    /// moment later so its last line is there. `first`: Mochi just started; only note where each session stands.
    private func listenForAnswers(_ a: Account, _ list: [RunningSession], first: Bool) {
        let pids = Set(list.map(\.pid)).union(sessions.values.flatMap { $0.map(\.pid) })
        answersReadAt = answersReadAt.filter { pids.contains($0.key) }
        for s in list where !s.isBusy && !s.sessionId.isEmpty {
            guard let at = s.statusAt, answersReadAt[s.pid] != at else { continue }
            answersReadAt[s.pid] = at
            if first { continue }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let path = ProjectPaths.transcript(account: a, cwd: s.cwd, sessionId: s.sessionId)?.path,
                      let answer = ClaudeAnswers.last(in: path) else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.heard(answer, for: a.id) } }
            }
        }
    }

    private func heard(_ answer: ClaudeAnswer, for id: String) {
        let had = accounts.first { $0.id == id }.flatMap(AccountLogin.problem) != nil
        AccountLogin.heard(answer, for: id)
        switch answer {
        case .loginExpired: if AccountLogin.isInDoubt(id) { recheckLogin(id) }
        // It works again: a look notes the new login, so that the end of that one is noticed too.
        case .worked: if had { recheckLogin(id) }
        }
    }

    /// Never asked about the same account sooner than this.
    private static let loginsApart: TimeInterval = 65
    /// After this long the popover looks again.
    private static let loginsHold: TimeInterval = 24 * 3600
    /// Test copies run beside the app on the same accounts, often on made-up ones: they ask only when told to.
    private static let asksClaude = AppCopy.current != .test || ProcessInfo.processInfo.environment["MOCHI_CLAUDE_AUTH"] == "1"

    /// Looks at one account now, or as soon as it may be asked again: Claude just said that its login expired, its
    /// settings changed while it was in doubt (/login writes them), or one look alone wouldn't prove anything.
    private func recheckLogin(_ id: String) {
        guard fetching, Self.asksClaude, loginPending.insert(id).inserted else { return }
        let wait = max(0, (loginLooked[id] ?? .distantPast).addingTimeInterval(Self.loginsApart).timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.loginPending.remove(id)
                self.lookAtLogins(self.accounts.filter { $0.id == id })
            }
        }
    }

    /// Asks Claude Code which of these are logged in (ClaudeAuth), one after the other: each account once per launch, and
    /// again only when something says its login may have changed. Judged together.
    private func lookAtLogins(_ list: [Account]) {
        // One that never had a login can't lose it.
        let list = list.filter { !$0.email.isEmpty || AccountLogin.isInDoubt($0.id) }
        guard Self.asksClaude, !list.isEmpty else { return }
        var checks: [(account: Account, check: LoginCheck)] = []
        for a in list {
            loginLooked[a.id] = Date()
            ClaudeAuth.ask(a) { [weak self] check in
                checks.append((a, check))
                if checks.count == list.count { self?.judgeLogins(checks) }
            }
        }
    }

    private func judgeLogins(_ checks: [(account: Account, check: LoginCheck)]) {
        if checks.contains(where: { if case .signedIn = $0.check { return true }; return false }) { loginSeen = true }
        for (a, check) in checks where accounts.contains(where: { $0.id == a.id }) {
            // Claude Code also says "not logged in" when it can't reach the keychain.
            if case .signedOut = check, !loginSeen, !AccountLogin.isInDoubt(a.id) { continue }
            AccountLogin.saw(check, for: a.id)
            if AccountLogin.wantsSecondLook(a.id) { recheckLogin(a.id) }
            // The first time a login is gone or at its end: did Claude already say it expired, before this launch?
            let unusable = switch check { case .signedOut: true; case .signedIn(let ends): ends.map { $0 < Date() } ?? false; case .unknown: false }
            guard unusable, answersSearched.insert(a.id).inserted else { continue }
            DispatchQueue.global(qos: .utility).async {
                guard let answer = ClaudeAnswers.latest(for: a) else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { AccountLogin.heard(answer, for: a.id) } }
            }
        }
    }

    // MARK: Claude Code's saved usage and profile

    /// Claude Code rewrites .claude.json for many reasons; parse it at most every 30 s per account.
    private func configChanged(_ id: String) {
        guard configPending.insert(id).inserted else { return }
        let wait = max(2, (configReadAt[id] ?? .distantPast).addingTimeInterval(30).timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated { self?.readConfig(id) }
        }
    }

    /// Claude rewrites .claude.json on every start, and it can be large: parse it off the main thread
    /// and apply the result in one cheap step (spec 9b.6: no main-thread work longer than a frame).
    private func readConfig(_ id: String) {
        configPending.remove(id)
        configReadAt[id] = Date()
        guard let account = accounts.first(where: { $0.id == id }) else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let json = AccountDiscovery.config(account.configFile)
            let profiled = AccountDiscovery.withProfile(account, config: json)
            let saved = SavedUsage.read(config: json)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let i = self.accounts.firstIndex(where: { $0.id == id }) else { return }
                    if profiled != self.accounts[i] {
                        self.accounts[i] = profiled
                        MainWindowController.existing?.sessions.setAccounts(self.accounts)
                    }
                    self.savedUsage[id] = saved
                    let someoneElse = self.loggedIn(profiled)
                    self.applyUsage()
                    if someoneElse || AccountLogin.isInDoubt(id) { self.recheckLogin(id) }
                }
            }
        }
    }

    /// Is it somebody else than before? The numbers in memory and in the sessions' files are then another plan's.
    private func loggedIn(_ a: Account) -> Bool {
        guard !a.email.isEmpty else { return false }
        defer { lastEmail[a.id] = a.email }
        guard let was = lastEmail[a.id], was != a.email else { return false }
        readings?.forget(LimitReading.key(a.dir.path))
        usage[a.id] = nil
        highs[a.id] = nil
        return true
    }

    // MARK: usage

    var isFetching: Bool { fetching }

    /// Usage came on screen.
    func usageOpened() { usageLook.tick(opened: true) }

    /// A session of this account works here and has given numbers lately: its next answer brings the next ones.
    func sessionsSpeak(for a: Account) -> Bool {
        guard let r = readings?.newest[LimitReading.key(a.dir.path)], r.at.timeIntervalSinceNow > -2 * 3600 else { return false }
        return MainWindowController.existing?.sessions.snapshot.live.contains { $0.account.id == a.id && $0.status == .working } ?? false
    }

    /// A look brought what Claude Code saved (UsageLook). It also means that the login works.
    func looked(_ a: Account, _ answer: LookAnswer) {
        guard accounts.contains(where: { $0.id == a.id }), let u = answer.usage else { return }
        savedUsage[a.id] = u
        loginSeen = true
        loginLooked[a.id] = Date()
        AccountLogin.heard(.worked(u.fetchedAt), for: a.id)
        if let ends = answer.ends { AccountLogin.saw(.signedIn(ends: ends), for: a.id) }
        applyUsage()
    }

    /// It brought nothing: is the account still logged in?
    func lookFailed(_ a: Account) { recheckLogin(a.id) }

    /// A session said how much is used. That also proves that its login works.
    private func heardLimits(_ newest: [String: LimitReading]) {
        for a in accounts { if let r = newest[LimitReading.key(a.dir.path)] { heard(.worked(r.at), for: a.id) } }
        applyUsage()
    }

    /// The newest of what the sessions said and what Claude Code saved, without limits whose window has reset. One
    /// assignment, so observers hear about it once. `again`: tell them even if no number changed, because the time has.
    private func applyUsage(again: Bool = false) {
        let now = Date()
        var next = usage
        for a in accounts {
            for u in [readings?.newest[LimitReading.key(a.dir.path)]?.usage, savedUsage[a.id]].compactMap({ $0 })
            where next[a.id].map({ u.fetchedAt > $0.fetchedAt }) ?? true {
                next[a.id] = u
                noteLimits(a, u, now: now)
            }
        }
        for (id, u) in next {
            var u = u.droppingExpired(now: now)
            // One model's own week is only in Claude Code's copy: it stays beside a session's newer numbers for a while.
            if !u.weekly.contains(where: \.isOneModel), let s = savedUsage[id], now.timeIntervalSince(s.fetchedAt) < 3600 { u.weekly += s.droppingExpired(now: now).weekly.filter(\.isOneModel) }
            if next[id]?.session != nil, u.session == nil { usageLook.startedOver(id) }
            next[id] = u
        }
        tellResets(now)
        if again || next != usage { usage = next }
        sleepUntilChange(now)
        // After a reset there is no number: somebody has to ask.
        if again { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.usageLook.tick() } } }
    }

    private func sleepUntilChange(_ now: Date) {
        usageWake?.cancel(); usageWake = nil
        guard let next = (usage.values.compactMap { $0.changes(after: now) } + highs.values.filter { $0 > now }).min() else { return }
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.applyUsage(again: true) } }
        usageWake = item
        // On the wall clock, so a sleeping Mac doesn't push it back.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + next.timeIntervalSince(now) + 1, execute: item)
    }

    // MARK: tokens

    private func transcriptsChanged(_ changed: Set<String>?) {
        if let changed {
            dirtyTranscripts?.formUnion(changed)
        } else {
            dirtyTranscripts = nil
        }
        scheduleTokenScan()
    }

    /// At most one scan per 120 s while transcripts keep changing (20 s with the popover open).
    private func scheduleTokenScan() {
        guard tokenScanPending == nil else { return }
        let wait = max(3, lastTokenScan.addingTimeInterval(popoverOpen ? 20 : 120).timeIntervalSinceNow)
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tokenScanPending = nil
                Task { await self.refreshTokens() }
            }
        }
        tokenScanPending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    private func refreshTokens() async {
        guard let scanner else { return }   // not built yet: it scans as soon as it is
        tokenScanPending?.cancel()
        tokenScanPending = nil
        guard !tokenScanRunning else { return }
        tokenScanRunning = true
        let first = tokens.isEmpty
        if first { scanningTokens = true }
        let only = dirtyTranscripts
        dirtyTranscripts = []
        lastTokenScan = Date()
        tokenScanDay = Self.today()
        let result = await scanner.scan(accounts, only: only)
        if tokens != result.tokens { tokens = result.tokens }
        if recentFolders != result.recentFolders { recentFolders = result.recentFolders }
        if first { scanningTokens = false }
        tokenScanRunning = false
        if dirtyTranscripts != [] { scheduleTokenScan() }
        // V15: log rotation rides on this pass (at most hourly) rather than a timer of its own.
        if !CommandLine.arguments.contains("--debug-control") { SupportFolder.maintainSoon() }
    }

    private static func today() -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    func toggleExpanded(_ a: Account) {
        if expanded.remove(a.id) == nil { expanded.insert(a.id) }
    }

    // MARK: derived

    func mood(_ a: Account) -> Mood { Mood(usage: usage[a.id], sessions: sessions[a.id] ?? []) }
    /// Some session on the account is doing work right now, not sitting idle.
    func isBusy(_ a: Account) -> Bool { sessions[a.id]?.contains(where: \.isBusy) ?? false }
    /// Share of the 5-hour limit still left, 0...1 — how full the mascot is.
    func level(_ a: Account) -> Double { 1 - min(100, usage[a.id]?.session?.percent ?? 0) / 100 }
    var runningCount: Int { sessions.values.reduce(0) { $0 + $1.count } }
    var busyCount: Int { sessions.values.reduce(0) { $0 + $1.filter(\.isBusy).count } }
    func total(_ key: KeyPath<AccountTokens, TokenCounts>) -> TokenCounts {
        tokens.values.reduce(TokenCounts()) { $0 + $1[keyPath: key] }
    }

    // MARK: alerts

    /// A new reading: warns at 80 and 95%, if it is news, and remembers who is worth telling about at the reset.
    private func noteLimits(_ a: Account, _ u: Usage, now: Date) {
        guard let s = u.session, let reset = s.resetsAt, reset > now else { return }
        // Before its reset time: Anthropic has started the window over.
        if highs[a.id] != nil, s.percent < 20 { highs[a.id] = nil; tellFresh(a) }
        if s.percent >= 80 { highs[a.id] = reset }
        guard MochiSettings.notifyLimitNear, !u.isOld(now: now) else { return }
        let window = Int(reset.timeIntervalSince1970)
        for threshold in [80.0, 95.0] where s.percent >= threshold {
            if firedAlerts.insert("\(a.id)|\(window)|\(threshold)").inserted {
                guard !Look.akari else {
                    // Once per threshold as before; the words are about what is used and how long the rest lasts.
                    var line = "Resets " + Forecast.moment(reset)
                    if let f = DataSpine.shared?.forecast(a.id), case .early = f, let said = f.line() { line = said }
                    notify("\(a.displayName) is running low", "\(s.usedWords). " + line)
                    continue
                }
                notify("\(a.name) is at \(Int(s.percent))%", "5-hour limit · resets \(Fmt.time(reset))")
            }
        }
    }

    /// Limits that were nearly used up and have reset. The time alone says so; it is no news after an hour.
    private func tellResets(_ now: Date) {
        for (id, reset) in highs where reset <= now {
            highs[id] = nil
            if now.timeIntervalSince(reset) < 3600, let a = accounts.first(where: { $0.id == id }) { tellFresh(a) }
        }
    }

    private func tellFresh(_ a: Account) {
        guard MochiSettings.notifyLimitNear else { return }
        if Look.akari { notify("\(a.displayName) is fresh again", "Its 5-hour limit was reset") }
        else { notify("\(a.name) is fresh again ✨", "5-hour window reset") }
    }

    private func notify(_ title: String, _ body: String) {
        guard canNotify else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = MochiSettings.notifySound ? .default : nil
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    // MARK: menu bar

    /// Coalesces bursts (several published changes in one pass) into one render.
    private func scheduleRender() {
        guard menuBarEnabled, !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.renderScheduled = false
                self?.renderMenuBar()
            }
        }
    }

    /// Only redraws when something it shows changed (the key).
    private func renderMenuBar() {
        guard menuBarEnabled else { return }
        let dark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let items = accounts.map { a in (a, usage[a.id]?.session?.percent, mood(a), usage[a.id]?.stale ?? true, isBusy(a)) }
        let awakeOn = awake.isOn
        let key = "\(dark)|\(awakeOn)|" + items.map { "\($0.0.id):\($0.1 ?? -1):\($0.2):\($0.3):\($0.4)" }.joined(separator: ",")
        guard key != menuBarKey else { return }
        menuBarKey = key
        let theme = Theme(dark: dark)
        let view = HStack(spacing: 8) {   // design-lint:allow menu bar status item keeps the popover look
            if awakeOn {
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 12, weight: .semibold))   // design-lint:allow menu bar status item keeps the popover look
                    .foregroundStyle(Color(hex: 0xE8A33D))   // design-lint:allow menu bar status item keeps the popover look
            }
            ForEach(items, id: \.0.id) { a, pct, mood, stale, busy in
                HStack(spacing: 3) {   // design-lint:allow menu bar status item keeps the popover look
                    Mascot(palette: a.palette, mood: mood, level: 1 - min(100, pct ?? 0) / 100, laptop: busy, size: 18, animated: false)
                    Text(pct.map { "\(Int($0))%" } ?? "–")
                        .font(.system(size: 12, weight: .semibold))   // design-lint:allow menu bar status item keeps the popover look
                        .monospacedDigit()
                        .foregroundStyle(stale ? Color.secondary : pct.map { $0 >= 60 ? theme.severity($0) : Color.primary } ?? .secondary)
                }
            }
        }
        .padding(.horizontal, 1)   // design-lint:allow menu bar status item keeps the popover look
        .environment(\.colorScheme, dark ? .dark : .light)
        if let img = Self.snapshot(view, appearance: NSAppearance(named: dark ? .darkAqua : .aqua)) {
            img.isTemplate = false
            menuBarImage = img
        }
    }

    /// A SwiftUI view drawn to a 2x image through an offscreen NSHostingView, not ImageRenderer.
    /// ImageRenderer brings up Metal, and once Metal is up its driver runs a memory-pool timer that
    /// wakes the process every ~3 s for as long as it lives. This path draws with CoreGraphics, so
    /// a Mochi whose popover and window were never opened stays at ~0 wakeups (spec 6a).
    static func snapshot<V: View>(_ view: V, scale: CGFloat = 2, appearance: NSAppearance? = nil) -> NSImage? {
        let host = NSHostingView(rootView: view)
        host.appearance = appearance
        let size = host.fittingSize
        guard size.width > 0, size.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded(.up)),
                                         pixelsHigh: Int((size.height * scale).rounded(.up)), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        host.frame = NSRect(origin: .zero, size: size)
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    // MARK: launch at login

    /// The login item is the installed app's: no other copy offers it (Actions.showAppMenu) or registers itself.
    var launchAtLogin: Bool {
        get { AppCopy.isInstalled && !AppIdentity.isRehearsal && SMAppService.mainApp.status == .enabled }
        set {
            guard AppCopy.isInstalled, !AppIdentity.isRehearsal else { return }
            if newValue { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
            objectWillChange.send()
        }
    }
}

enum Fmt {
    /// The one compact count format (QA R-11): 850, 4.2K, 96.0K, 266M, 1.0B: capital K/M/B, one decimal under 100.
    /// Every token count in the app goes through here, so a number reads the same on every page.
    static func compact(_ n: Int) -> String {
        if n < 1000 { return "\(n)" }
        var v = Double(n)
        var unit = ""
        for u in ["K", "M", "B"] {
            v /= 1000
            unit = u
            // Rounding up into the next unit ("1000K") moves on: 999,950 is "1.0M".
            if (v < 100 ? (v * 10).rounded() / 10 : v.rounded()) < 1000 || u == "B" { break }
        }
        return (v < 99.95 ? String(format: "%.1f", v) : String(Int(v.rounded()))) + unit
    }

    static func until(_ date: Date) -> String {
        let s = Int(date.timeIntervalSinceNow)
        if s < 60 { return "now" }
        let h = s / 3600, m = (s % 3600) / 60
        if h >= 24 { return "\(h / 24)d \(h % 24)h" }
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    static func ago(_ date: Date) -> String {
        let s = Int(-date.timeIntervalSinceNow)
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86400 { return "\(s / 3600)h ago" }
        return "\(s / 86400)d ago"
    }

    static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    /// "12:59 PM" today, otherwise the weekday.
    static func short(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated))
    }

    static func breakdown(_ c: TokenCounts) -> String {
        "input \(compact(c.input)) · output \(compact(c.output)) · cache read \(compact(c.cacheRead)) · cache write \(compact(c.cacheWrite))"
    }

    static func shortPath(_ p: String) -> String {
        let home = Paths.home.path   // only at its beginning: a copy of the home folder on another disk has the same letters further in
        return p == home || p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }
}
