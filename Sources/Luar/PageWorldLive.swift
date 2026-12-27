import AppKit
import Combine

// The app as the pages see it. Memory answers at once; what has to be read (past sessions, git, what ran today) is read
// off the main thread while a project's page is on screen, and `onChange` says when it is there. Nothing repeats: a
// session, a turn's end, the window coming to the front or a file watch of RunLog's says that something may be new.

@MainActor
final class LiveWorld: PageWorld {
    var onChange: (() -> Void)?
    var now: Date { Date() }

    private unowned let wc: MainWindowController
    private var bag = Set<AnyCancellable>()
    private var observers: [NSObjectProtocol] = []
    private var pending = false
    private var watched: Reading?
    private var spine: DataSpine? { DataSpine.shared }

    /// What is read for the project on screen.
    private final class Reading {
        let project: String
        var log: RunLog?
        var past: [PastSession]?, hidden: [PastSession] = [], fresh = Set<String>(), since: Date?
        var branch: String?
        var changes: [PageChange] = []
        var isRepo = false
        var gitWaits: GitTrust.Wait?
        var missing = false
        var reading = false, again = false, askedPast = false
        var working = 0
        var ids = Set<UUID>()
        init(_ p: String) { project = p }
    }

    init(_ wc: MainWindowController) {
        self.wc = wc
        let nc = NotificationCenter.default
        for n in [DataSpine.didChange, PinnedProjects.didChange, ProjectFaces.didChange, AccountPrefs.didChange, GitWorktree.didChange, SidebarNames.didChange, ProjectNames.didChange, You.didChange] {
            observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.moved() } })
        }
        observers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: wc.window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.front() } })
        // more was read, or something about an earlier session was decided
        for n in [EarlierIndex.didChange, EarlierBook.didChange] {
            observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.takePast(); self?.changed() } })
        }
        observers.append(nc.addObserver(forName: SidebarNames.didChange, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.takePast() } })
        wc.sessions.$snapshot.dropFirst().sink { [weak self] _ in self?.changed() }.store(in: &bag)
        GitStatusCenter.shared.observe(self) { [weak self] in self?.readGit(); self?.changed() }
        GitTrust.observe(self) { [weak self] _ in self?.readGit() }
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func changed() {
        guard !pending, onChange != nil else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.pending = false; self?.onChange?() } }
    }

    /// Back from another app: a commit made there, a new day.
    private func front() {
        readGit()
        if onChange != nil { readToday() }
        changed()
    }

    private func moved() {
        if let w = watched {
            let faces = spine?.faces(in: w.project) ?? [], working = faces.filter { $0.state == .working }.count, ids = Set(faces.map(\.id))
            // a turn ended: files may have changed. A session came or went: it may be a past one now
            if working < w.working { readGit() }
            if ids != w.ids { readPast() }
            w.working = working; w.ids = ids
            w.log?.setAlive(alive(w.project))
            w.log?.setShells(blocks(w.project))
        }
        changed()
    }

    // MARK: Home

    func call(_ name: String?) { You.answer(name); changed() }

    func home() -> HomeFacts {
        var h = HomeFacts()
        h.hour = Calendar.current.component(.hour, from: now)
        h.name = You.name
        // a test copy only asks when it was told a name
        h.asksName = h.name == nil && !You.hasAnswered && (AppCopy.current != .test || You.madeUp != nil)
        guard let spine else { return h }
        let listed = spine.faces.filter { $0.isListed(now: now) }
        h.wants = spine.wantsYou
        h.working = listed.filter { $0.state == .working }.count
        let live = Dictionary(wc.sessions.snapshot.live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let order = spine.order.order.latest(Set(live.values.map(\.projectKey)).sorted())
        let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        func rank(_ f: SessionFace) -> (Int, Int, TimeInterval) { (Self.urgency(f), live[f.id].flatMap { place[$0.projectKey] } ?? .max, -f.since.timeIntervalSince1970) }
        h.recent = listed.filter { !$0.wantsYou && !$0.ended }.sorted { rank($0) < rank($1) }.prefix(3).map { session($0, live[$0.id]) }
        h.today = today.map(Self.activity)
        h.usage = usageLine()
        if let n = BringIn.news() { h.news = (BringWords.news(n.projects, since: n.since, now), n.projects.count == 1) }
        return h
    }

    private static func urgency(_ f: SessionFace) -> Int {
        switch f.state { case .needs: return 0; case .stopped: return 1; case .working: return 2; case .done, .seen: return 3; default: return 4 }
    }
    private func session(_ f: SessionFace, _ live: LiveSession?) -> PageSession {
        PageSession(id: f.id, title: f.title, state: LanternState(rawValue: f.state.rawValue) ?? .idle, wantsYou: f.wantsYou, unseen: live?.attention == true && (f.state == .done || f.wantsYou), line: f.line,
                    project: live.map { SessionStore.projectName($0.projectKey) } ?? "", age: f.age(now: now))
    }
    static func spent(_ minutes: Int) -> String { minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h" + (minutes % 60 == 0 ? "" : " \(minutes % 60)m") }

    /// The one thing worth saying about usage: who runs out early, else who is out or logged out, else that all is well.
    private func usageLine() -> String? {
        guard let spine else { return nil }
        let all = AccountPrefs.ordered(wc.store.accounts).map { ($0, spine.forecast($0.id)) }
        func first(_ test: (Forecast) -> Bool) -> String? { all.first { test($0.1) }.flatMap { $0.1.sentence($0.0.displayName, now: now) } }
        let early = all.compactMap { a, f -> (Account, Forecast, Int)? in if case .early(let m, _) = f { return (a, f, m) }; return nil }
        if early.count == 2 { return "\(early[0].0.displayName) and \(early[1].0.displayName) run out early." }
        if early.count > 2 { return "\(Say.number(early.count)) accounts run out early." }
        if let worst = early.first { return worst.1.sentence(worst.0.displayName, now: now) }
        if let s = first({ if case .out = $0 { return true }; return false }) ?? first({ $0 == .loggedOut }) { return s }
        let lasting = all.filter { if case .lasts = $0.1 { return true }; return false }
        if lasting.count == 1, all.count == 1 { return first { _ in true } }
        return lasting.isEmpty || lasting.count < all.count ? nil : "Every account lasts until its reset."
    }

    /// Home's way to Activity: always there, and never about nothing.
    static func activity(_ m: ActivityMinutes) -> String {
        if m.today >= 5 { return spent(m.today) + " with Claude today" }
        if m.week >= 5 { return spent(m.week) + " with Claude in the last 7 days" }
        return m.all >= 5 ? spent(m.all) + " with Claude so far" : "Your activity"
    }
    private var today: ActivityMinutes?, readAt = Date.distantPast
    /// Minutes with Claude today, this week and in all, from the history's own index. At most every five minutes, and only for a page on screen.
    private func readToday() {
        guard now.timeIntervalSince(readAt) > 300 || !Calendar.current.isDate(readAt, inSameDayAs: now) else { return }
        readAt = now
        let day = ActivityIndex.dayString(now)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let m = ActivityIndex.shared.minutes(today: day)
            DispatchQueue.main.async { MainActor.assumeIsolated { guard let self, self.today != m else { return }; self.today = m; self.changed() } }
        }
    }

    // MARK: A project

    func watch(_ project: String?) {
        readToday()
        if watched?.project == project { return }
        watched?.log?.close()
        watched = nil
        guard let project else { return }
        let w = Reading(project)
        watched = w
        let faces = spine?.faces(in: project) ?? []
        w.working = faces.filter { $0.state == .working }.count
        w.ids = Set(faces.map(\.id))
        let log = RunLog(folders: spine?.folders(of: project) ?? [project], accounts: wc.sessions.accounts)
        w.log = log
        log.onChange = { [weak self] in self?.changed() }
        log.open(alive: alive(project))
        log.setShells(blocks(project))
        readPast()
        readGit()
        GitWorktree.refreshMerged(cwds: GitWorktree.made(in: project).map(\.path))
    }

    private func alive(_ project: String) -> Set<String> {
        Set(wc.sessions.snapshot.live.filter { $0.projectKey == project && $0.status != .exited }.compactMap(\.claudeSessionId) + wc.sessions.snapshot.outside.filter { !$0.ended }.map(\.sessionId))
    }
    private func blocks(_ project: String) -> [(tab: UUID, blocks: [CommandBlock])] {
        wc.sessions.snapshot.live.filter { $0.projectKey == project && !$0.isClaude }.compactMap { s in wc.tabs.tab(s.id).map { (s.id, $0.core.commandBlocks) } }
    }

    private var data: LiveLauncherData { LiveLauncherData(store: wc.store, sessions: wc.sessions) }

    /// From the index, in memory.
    private func takePast() {
        guard let w = watched, EarlierIndex.shared.isReady || !EarlierIndex.shared.sessions.isEmpty else { return }
        let e = BringIn.earlier(in: w.project), book = EarlierBook.shared
        w.past = e.past; w.hidden = e.hidden
        w.since = book.kept.seen[w.project]
        w.fresh = w.since.map { s in Set(e.past.filter { $0.modified > s && !book.ranHere($0.sessionId) }.map(\.sessionId)) } ?? []
    }
    private func readPast() {
        guard let w = watched else { return }
        if EarlierIndex.shared.isReady { takePast() }
        BringIn.look { [weak self, weak w] in
            guard let self, let w, self.watched === w else { return }
            self.takePast()
            if w.past == nil { w.past = [] }
            self.changed()
        }
    }

    private func readGit() {
        guard let w = watched else { return }
        if w.reading { w.again = true; return }
        w.reading = true
        let folder = w.project
        Git.background({ () -> (there: Bool, repo: Bool, head: GitHeadState?, changes: [PageChange], waits: GitTrust.Wait?) in
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &dir), dir.boolValue else { return (false, false, nil, [], nil) }
            guard let repo = Git.repo(containing: folder) else { return (true, false, nil, [], GitTrust.wait(folder)) }
            let out = Git.run(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"], in: repo.root, timeout: 15)
            guard out.ok else { return (true, true, nil, [], nil) }
            let status = Git.parseStatus(out.out), counts = Dictionary((status.hasHead ? Git.numstat(root: repo.root, base: "HEAD") ?? [] : []).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            // a project may be one folder of a larger repository
            let real = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path, inside = real.hasPrefix(repo.root + "/") ? String(real.dropFirst(repo.root.count + 1)) + "/" : ""
            let list = status.changes.filter { inside.isEmpty || $0.path.hasPrefix(inside) }.map { PageChange(path: $0.path, added: counts[$0.path]?.added, removed: counts[$0.path]?.removed) }
            return (true, true, GitHeadState.parse(out.out), list, nil)
        }) { [weak self, weak w] r in
            guard let self, let w else { return }
            w.reading = false
            guard self.watched === w else { return }
            if w.again { w.again = false; self.readGit() }
            if r.there, w.gitWaits != r.waits { w.gitWaits = r.waits; self.changed() }
            let was = (w.missing, w.isRepo, w.branch, w.changes)
            (w.missing, w.isRepo, w.changes) = (!r.there, r.repo, r.changes)
            if let h = r.head { w.branch = h.displayBranch; ProjectHome.gitCache[folder] = .some(GitChipState(head: h, pr: nil)) }
            if was != (w.missing, w.isRepo, w.branch, w.changes) { self.changed() }
        }
    }

    func facts(of p: String) -> ProjectFacts {
        let w = watched?.project == p ? watched : nil, face = project(p)
        var f = ProjectFacts(path: p, name: face.name, drawing: face.drawing)
        f.missing = PinnedProjects.isMissing(p) || EarlierFolders.isGone(p) || w?.missing == true
        f.pinned = PinnedProjects.isPinned(p)
        guard let spine else { return f }
        let live = Dictionary(wc.sessions.snapshot.live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), all = spine.faces(in: p)
        let claude = all.filter { !$0.isShell }
        let started = Dictionary(claude.map { ($0.id, live[$0.id]?.startedAt ?? .distantPast) }, uniquingKeysWith: { a, _ in a })
        f.sessions = claude.filter { !$0.isQuiet(now: now) }.sorted { (Self.urgency($0), -started[$0.id]!.timeIntervalSince1970) < (Self.urgency($1), -started[$1.id]!.timeIntervalSince1970) }.map { session($0, live[$0.id]) }
        f.quiet = claude.filter { $0.isQuiet(now: now) }.map { session($0, live[$0.id]) }
        // one that has ended keeps its last words until it is closed
        // one that runs a server is that server's row, whose menu leads to it
        let serving = Set(spine.servers.served(in: p).filter { $0.isUp && $0.kind != .stray && $0.starter == .shell }.map(\.tab))
        f.shells = all.filter { $0.isShell && !serving.contains($0.id) }.map { s in PageShell(id: s.id, title: Commands.name(s.id, wc), line: s.ended ? "Ended" : "Open for " + Self.length(live[s.id]?.startedAt ?? s.since, now)) }
        let served = spine.servers.served(in: p)
        f.servers = served.filter { $0.kind != .stray }
        f.strays = served.filter { $0.kind == .stray && $0.isUp }
        f.asking = f.sessions.first(where: \.wantsYou)
        f.lamp = f.asking != nil || f.broken != nil ? .glowing : f.sessions.contains(where: \.working) ? .working : .plain
        let key = ProjectHomePage.standard(p), stand = BringIn.standing.union([p]), open = Set(wc.sessions.snapshot.live.compactMap(\.claudeSessionId))
        // one that was closed there a moment ago can go on here
        f.outside = wc.sessions.snapshot.outside.filter { !open.contains($0.sessionId) && EarlierBook.shared.home(of: $0.cwd, standing: stand) == p }
        if let w {
            let here = Set(wc.sessions.snapshot.live.filter { $0.status != .exited }.compactMap(\.claudeSessionId) + wc.sessions.snapshot.outside.map(\.sessionId))
            f.pinnedPast = Set(UserDefaults.standard.stringArray(forKey: ProjectHomePage.pinnedKey(key)) ?? [])
            f.past = w.past.map { list in
                let shown = list.filter { !here.contains($0.sessionId) }
                return shown.filter { f.pinnedPast.contains($0.sessionId) } + shown.filter { !f.pinnedPast.contains($0.sessionId) }
            }
            f.hidden = w.hidden.filter { !here.contains($0.sessionId) }
            f.fresh = w.fresh.subtracting(here); f.since = w.since
            let all = BringIn.accounts
            f.crests = Dictionary(all.map { ($0.id, AccountPrefs.crest(for: $0, in: all)) }, uniquingKeysWith: { a, _ in a })
            f.ran = w.log?.entries ?? []
            f.changes = w.changes
            f.gitWaits = w.gitWaits
        }
        f.merged = GitWorktree.made(in: p).filter { GitWorktree.isMerged($0) }
        f.leftOver = GitWorktree.leftOver(in: p)
        return f
    }
    static func length(_ since: Date, _ now: Date) -> String { let s = Say.short(since, now); return s == "now" ? "a moment" : s }

    // MARK: Choices

    var projects: [PageProject] {
        var out: [String] = []
        if let spine {
            let known = StayBook.shared.inOrder(wc.sessions.snapshot.live.map(\.projectKey) + EarlierBook.shared.paths + StayBook.shared.paths.sorted()), a = spine.order.order.arrange(pinned: PinnedProjects.paths, others: known)
            out = a.pinned + a.others
        }
        for p in data.projects.map(ProjectHome.project(forCwd:)) where !out.contains(p) && p != Paths.home.path && !LauncherRecents.isScratch(p) { out.append(p) }
        return out.filter { !PinnedProjects.isMissing($0) && !EarlierFolders.isGone($0) }.map(project)
    }
    func project(_ path: String) -> PageProject { PageProject(path: path, name: SessionStore.projectName(path), drawing: ProjectFaces.shared.drawing(for: path)) }

    private static let usualKey = "luar.home.project"
    var usual: String? {
        get {
            if let cwd = wc.tabs.selected?.cwd, !cwd.isEmpty, cwd != Paths.home.path { return ProjectHome.project(forCwd: cwd) }
            let list = projects.map(\.path)
            return UserDefaults.standard.string(forKey: Self.usualKey).flatMap { list.contains($0) ? $0 : nil } ?? list.first
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.usualKey) }
    }

    var accounts: [PageAccount] {
        let all = data.accounts
        return all.map { a in
            let f = spine?.forecast(a.id) ?? .unknown, used = wc.store.usage[a.id]?.droppingExpired().session?.used
            let standing: AccountStanding
            switch f { case .loggedOut: standing = .loggedOut; case .out: standing = .out; case .early: standing = .early; default: standing = .fine }
            return PageAccount(account: a, crest: AccountPrefs.crest(for: a, in: all), used: used.map { CGFloat($0) } ?? AccountRing.unknown, standing: standing, words: Usage.words(wc.store.usage[a.id], f, note: UsageLook.note(a.id), now: now), limits: f == .loggedOut ? nil : UsageWindow.pair(wc.store.usage[a.id], now: now).map { [$0.five, $0.week].filter { $0.used != nil }.map(\.line).joined(separator: "\n") }.flatMap { $0.isEmpty ? nil : $0 }, why: Commands.unusable(a), left: StartAccount.left(wc.store.usage[a.id], now: now))
        }
    }
    func account(for project: String) -> PageAccount? {
        let all = accounts, list = all.map(\.candidate)
        let id = StartAccount.belongs(list, last: LauncherDefaults.lastAccount(for: project)) ?? StartAccount.pick(list)
        return all.first { $0.id == id }
    }
    func picked(_ a: PageAccount, for project: String) {
        if StartAccount.Rule.now == .last, AccountPrefs.defaultAccountId == nil { LauncherDefaults.setLastAccount(a.id, for: project, used: false) }
    }
    func remember(_ account: Account, for project: String) { LauncherDefaults.setLastAccount(account.id, for: project) }

    func branch(of p: String) -> String? {
        if let w = watched, w.project == p, let b = w.branch { return b }
        return GitStatusCenter.shared.state(forCwd: p)?.head.displayBranch ?? ProjectHome.gitCache[p]??.head.displayBranch
    }
    func branchNote(of p: String) -> String? {
        let git = GitStatusCenter.shared.state(forCwd: p) ?? ProjectHome.gitCache[p] ?? nil
        guard let git else { return nil }
        var out: [String] = []
        if git.head.ahead > 0 { out.append("\(git.head.ahead) commit\(Say.plural(git.head.ahead)) to push") }
        if git.head.behind > 0 { out.append("\(git.head.behind) to pull") }
        if let pr = git.pr { out.append("pull request #\(pr.number)" + (pr.state == .merged ? ", merged" : pr.checks == .failing ? ", a check failed" : "")) }
        return out.isEmpty ? nil : out.joined(separator: ", ")
    }
    func canWorktree(_ p: String) -> Bool {
        if let known = GitWorktree.isRepo(p) { return known }
        GitWorktree.probeRepo(p) { [weak self] is1 in if is1 { self?.changed() } }
        return false
    }
    func ideas(for p: String) -> [PageIdea] {
        let git = GitStatusCenter.shared.state(forCwd: p), seen = !(spine?.faces(in: p).isEmpty ?? true)
        let fresh = !seen && data.hasHistory(p) == false && git?.head.oid == nil
        return PageIdeas.make(name: SessionStore.projectName(p), changes: watched?.project == p ? watched!.changes.count : git?.head.changes ?? 0, broken: spine?.servers.broken(in: p)?.name, pr: git?.pr, fresh: fresh)
    }

    // MARK: Starting

    func start(_ s: PageStart, done: @escaping (String?) -> Void) {
        guard let pr = Self.prompt(s) else { go(s, in: s.project, prompt: nil); done(nil); return }
        launch(s, pr, done)
    }

    /// What goes into Claude's input. Words written here are sent; an issue's text is somebody else's and waits.
    static func prompt(_ s: PageStart) -> FirstPrompt.Pending? {
        guard !s.isEmpty else { return nil }
        let pictures = s.pictures.isEmpty ? nil : s.pictures.map(\.path)
        if let issue = s.issue {
            let words = s.words.isEmpty ? "" : s.words + "\n\n"
            if let got = issue.fetched {
                let p = IssueStart.prompt(for: got)
                return .init(text: words + p.details, label: "Issue #\(issue.ref.number)", lead: p.lead, at: Date(), pictures: pictures)
            }
            return .init(text: words + "Work on this GitHub issue: \(issue.ref.url)", label: "Issue #\(issue.ref.number)", at: Date(), pictures: pictures, send: true)
        }
        return .init(text: s.words, label: "Your first prompt", at: Date(), pictures: pictures, send: true)
    }

    private func launch(_ s: PageStart, _ p: FirstPrompt.Pending?, _ done: @escaping (String?) -> Void) {
        guard s.worktree else { go(s, in: s.project, prompt: p); done(nil); return }
        let named = s.branch.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        let branch = named ?? GitWorktree.defaultBranch(issue: s.issue.flatMap { i in i.fetched.map { (i.ref.number, $0.title) } })
        GitWorktree.create(from: s.project, branch: branch, autoSuffix: named == nil) { [weak self] r in
            switch r {
            case .success(let made): self?.go(s, in: made.cwd, prompt: p); done(nil)
            case .failure(let e): done(e.text)
            }
        }
    }

    private func go(_ s: PageStart, in folder: String, prompt p: FirstPrompt.Pending?) {
        remember(s.account, for: s.project)
        if let p { FirstPrompt.queue(p.text, label: p.label, lead: p.lead, pictures: p.pictures ?? [], send: p.send == true, for: folder) }
        wc.startSession(account: s.account, folder: folder)
    }

    // MARK: Going there

    func open(_ session: UUID) { wc.select(session) }
    func open(_ o: OutsideSession) {
        if o.isBackground { wc.attachBackground(o) } else if let pid = o.hostAppPid { NSRunningApplication(processIdentifier: pid)?.activate() }
    }
    func resume(_ p: PastSession) { resume(p, from: nil) }
    func resume(_ p: PastSession, from: NSView?) { BringIn.goOn(p, from: from, wc) }
    func rename(_ p: PastSession, _ name: String) { SidebarNames.set(name, session: p.sessionId) }
    func hide(_ p: PastSession, _ on: Bool) { if on { EarlierBook.shared.hide([p.sessionId]) } else { EarlierBook.shared.unhide([p.sessionId]) } }
    func left(_ project: String) { if EarlierIndex.shared.isReady { EarlierBook.shared.left(project) } }
    func pin(_ p: PastSession, in project: String) {
        let key = ProjectHomePage.pinnedKey(ProjectHomePage.standard(project))
        var all = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        if all.remove(p.sessionId) == nil { all.insert(p.sessionId) }
        UserDefaults.standard.set(all.sorted(), forKey: key)
        changed()
    }
    func pin(project: String, _ on: Bool) { PinnedProjects.byHand(project, on, wc) }
    func rename(project: String, _ name: String) { ProjectNames.named(name, project) }
    func shell(in project: String) { wc.startShell(in: project) }
    func sheet(_ id: String, from: NSView) { wc.presentSheet(id, from: from) }

    // MARK: Servers

    func stop(_ s: Served, done: @escaping (String?) -> Void) { spine?.servers.stop(s.id) { e in done(e?.message) } }
    func dismiss(_ s: Served) { spine?.servers.dismiss(s.id) }

    /// The same command again in the shell it was typed in, once that is back at its prompt.
    func restart(_ s: Served, done: @escaping (String?) -> Void) {
        guard s.canRestart, let tab = wc.tabs.tab(s.tab) else { done("The shell it ran in is closed."); return }
        func again(_ tries: Int) {
            if let b = tab.core.commandBlocks.last(where: { $0.command == s.command }), tab.core.rerun(b) { spine?.servers.lookForStart(); done(nil); return }
            guard tries > 0 else { done("Its shell is busy with something else."); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { again(tries - 1) }
        }
        guard s.isUp else { again(2); return }
        stop(s) { why in if let why { done(why) } else { again(20) } }
    }

    /// What a command in one of our own shells has printed. (Claude's write to a file: `Served.output`.)
    func output(of s: Served) -> [String]? {
        guard let core = wc.tabs.tab(s.tab)?.core, let b = core.commandBlocks.last(where: { $0.command == s.command }) else { return nil }
        return core.output(of: b).components(separatedBy: "\n").suffix(OutputTail.maxLines).map { $0 }
    }

    // MARK: Files

    /// In the Changes page of a session that works in this very folder; false when there is none.
    func show(change c: PageChange, of project: String, from: NSView) -> Bool {
        guard let id = wc.sessions.snapshot.live.first(where: { $0.isClaude && $0.status != .exited && $0.cwd == project })?.id else { return false }
        wc.select(id)
        DiffPage.requestFile = c.path
        wc.openPanelPage("diff")
        return true
    }
    func difference(_ c: PageChange, of project: String, done: @escaping ([(text: String, kind: MCodeBlock.Kind)]) -> Void) {
        Git.background({ () -> [(text: String, kind: MCodeBlock.Kind)] in
            guard let root = Git.repo(containing: project)?.root else { return [] }
            let r = Git.run(["diff", "--no-ext-diff", "--no-textconv", "HEAD", "--", c.path], in: root, timeout: 10)
            var out: [(text: String, kind: MCodeBlock.Kind)] = []
            for l in r.text.components(separatedBy: "\n").drop(while: { !$0.hasPrefix("@@") }) where !l.hasPrefix("@@") && !l.hasPrefix("\\") {
                out.append((l, l.hasPrefix("+") ? .added : l.hasPrefix("-") ? .removed : .plain))
                if out.count == 400 { break }
            }
            while out.last?.text.isEmpty == true { out.removeLast() }
            if out.isEmpty, c.added == nil {
                let new = root + "/" + c.path
                if c.path.hasSuffix("/") { out = ((try? FileManager.default.contentsOfDirectory(atPath: new)) ?? []).sorted().prefix(40).map { ($0, .plain) } }
                else if let fh = FileHandle(forReadingAtPath: new), let d = try? fh.read(upToCount: 32 << 10), !d.contains(0) {
                    out = String(decoding: d, as: UTF8.self).components(separatedBy: "\n").prefix(200).map { ("+" + $0, .added) }
                }
            }
            return out.isEmpty ? [("There is nothing to show of this file.", .plain)] : out
        }, then: done)
    }

    // MARK: A folder that moved

    func locate(_ project: String) {
        guard let window = wc.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = "Choose"
        panel.message = "Where is “\(SessionStore.projectName(project))” now?"
        panel.directoryURL = PinnedProjects.nearestExisting(project)
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .OK, let url = panel.url else { return }
                let new = PinnedProjects.normalize(url.path)
                // a pin moves in its own place, and takes the drawing and the order with it (DataSpine hears of it)
                BringIn.moved(project, to: new, self.wc)
                Commands.hooks.project?(new)
                Toasts.show(Toast("Folder found", Fmt.shortPath(new), lead: .icon("folder")))
            }
        }
    }
}
