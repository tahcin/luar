import AppKit
import Combine

// Everything the new screens ask, in one place: how each session stands (SessionFace), how many want you, what each
// account's usage will do (Forecast), the order of projects (ProjectOrderBook) and what runs in them (ServerWatch).
// It listens to what SessionStore and Store already publish and passes it on; it draws nothing.
//
// Nothing here exists until `start` is called, so the old look pays nothing for it. Started and at rest it costs
// nothing either: no repeating timer, no file watch unless a session is working in a window that shows it. The one
// thing it may leave pending is a single wake-up for the moment something changes by itself (usage that comes back, a
// session quiet for a day).

@MainActor
final class DataSpine {
    private(set) static var shared: DataSpine?
    /// Posted on the main queue when a face, the count, a forecast or a server changed. At most about ten a second.
    static let didChange = Notification.Name("LuarDataSpineChanged")

    /// Call once, when the new window or the menu bar needs it.
    @discardableResult
    static func start(sessions: SessionStore, store: Store?, tabs: TabsModel?, settings: UserDefaults = .standard) -> DataSpine {
        if let s = shared { return s }
        let s = DataSpine(sessions: sessions, store: store, tabs: tabs, settings: settings)
        shared = s
        return s
    }

    let feeds = SessionFeeds()
    let servers = ServerWatch()
    let order: ProjectOrderBook
    private let book = ForecastBook()

    /// One per open tab, shells included, in tab order.
    private(set) var faces: [SessionFace] = []
    /// THE count: badge, Home, ⌘K, popover, Dock, menu bar.
    private(set) var wantsYou = 0
    private(set) var forecasts: [String: Forecast] = [:]

    private weak var tabs: TabsModel?
    private var accounts: [Account] = []
    private var usage: [String: Usage] = [:]
    private var live: [LiveSession] = []
    private var bag = Set<AnyCancellable>()
    private var observers: [NSObjectProtocol] = []
    private var pending = false
    /// Something moved that is in no face and no forecast: tell the screens anyway.
    private var stepsMoved = false
    private var wake: DispatchWorkItem?
    private var pins = PinnedProjects.paths

    private init(sessions: SessionStore, store: Store?, tabs: TabsModel?, settings: UserDefaults) {
        self.tabs = tabs
        order = ProjectOrderBook(store: settings)
        accounts = sessions.accounts
        servers.inputs = { [weak self] in self?.servedInputs() ?? [] }
        servers.shellExit = { [weak self] tab, command, since in
            (self?.tabs?.tab(tab)?.core.commandBlocks.last { $0.command == command && $0.startedAt >= since.addingTimeInterval(-1) })?.exitCode
        }
        servers.onChange = { [weak self] in self?.changed() }
        feeds.onChange = { [weak self] ids in
            guard let self else { return }
            // A step that ended changes no face, only the Overview that shows it.
            if ids.contains(where: self.feeds.hasSteps) { self.stepsMoved = true }
            self.changed()
        }
        live = sessions.snapshot.live
        // What was already open says when it last did something itself.
        order.happened(ProjectOrder.events(from: [], to: live))
        // @Published delivers before the property is set, so the value passed is the one to use.
        sessions.$snapshot.dropFirst().sink { [weak self, weak sessions] snap in
            guard let self else { return }
            self.accounts = sessions?.accounts ?? self.accounts
            self.sessionsChanged(snap.live)
        }.store(in: &bag)
        store?.$usage.sink { [weak self] u in self?.usageChanged(u) }.store(in: &bag)
        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ body: @escaping @MainActor (DataSpine) -> Void) {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self.map(body) } })
        }
        on(AccountLogin.didChange) { $0.changed() }
        on(UsageLook.didChange) { $0.stepsMoved = true; $0.changed() }
        on(SidebarNames.didChange) { $0.changed() }
        on(ProjectNames.didChange) { $0.changed() }
        on(PinnedProjects.didChange) { $0.pinsChanged() }
        // "tomorrow" is today now
        on(.NSCalendarDayChanged) { $0.stepsMoved = true; $0.changed() }
        on(NSApplication.willTerminateNotification) { $0.order.save(); StayBook.shared.save() }
        feeds.sync(live)
        if !live.isEmpty { servers.look() }
        rebuild()
    }

    // MARK: Asking

    func face(_ id: UUID) -> SessionFace? { faces.first { $0.id == id } }
    func faces(in project: String) -> [SessionFace] {
        let known = known, ids = Set(live.filter { self.project(of: $0, known: known) == project }.map(\.id))
        return faces.filter { ids.contains($0.id) }
    }
    func forecast(_ account: String) -> Forecast { forecasts[account] ?? .unknown }

    /// The project's large lantern, and its row: something there wants you, something runs, or neither.
    enum Standing { case wants, on, rest }
    func standing(of project: String) -> Standing {
        let f = faces(in: project)
        if f.contains(where: \.wantsYou) || servers.broken(in: project) != nil { return .wants }
        return f.contains { $0.state == .working } || servers.served(in: project).contains { $0.isUp && $0.kind != .stray } ? .on : .rest
    }

    /// The command of a session's permission question, when it is certain enough to be answered outside the terminal
    /// (AskedCommand). Reads the screen now: ask when the button is about to show, and again before acting on it.
    func askedCommand(_ id: UUID) -> String? {
        guard let s = live.first(where: { $0.id == id }), s.blockedMidTurn, let core = tabs?.tab(id)?.core, let screen = ClaudeScreen.read(core),
              let r = feeds.reading(id), r.at >= s.statusChangedAt ?? .distantPast else { return nil }
        return AskedCommand.exact(r.asked, waitingFor: s.waitingFor, runningAgents: s.runningAgents, screen: screen.lines)
    }

    /// A project's folders for RunLog: its own and its sessions' worktrees.
    func folders(of project: String) -> [String] {
        var out = [project]
        for s in live where s.projectKey == project && !out.contains(s.cwd) { out.append(s.cwd) }
        return out
    }

    // MARK: Being told

    /// The person opened a session: that counts as working on its project.
    func opened(_ id: UUID) {
        if let s = live.first(where: { $0.id == id }) { order.happened(.opened, in: s.projectKey) }
    }

    /// A project page came on screen.
    func pageOpened() { servers.look() }

    /// A shell tab's command started or ended (its CommandBlockObserver).
    func shellCommandChanged(_ tab: UUID) {
        let runs = tabs?.tab(tab)?.core.lastCommand?.isRunning == true
        if runs { servers.lookForStart() } else { servers.look() }
        guard runs else { shellMoved(); return }
        // it has a name in the sidebar once it has run for a moment
        DispatchQueue.main.asyncAfter(deadline: .now() + ShellWords.settles + 0.05) { [weak self] in
            MainActor.assumeIsolated { if self?.tabs?.tab(tab)?.core.lastCommand?.isRunning == true { self?.shellMoved() } }
        }
    }
    /// A shell's line may read differently.
    func shellMoved() { stepsMoved = true; changed() }

    private var numbers = ShellNumbers()
    /// The sidebar's lines for the open shells. `known`: the projects that stand there anyway.
    func shellLines(known: Set<String>, now: Date = Date()) -> [SideShell] {
        let shells = live.filter { !($0.isClaude || $0.kind == .claude) }
        guard !shells.isEmpty else { return [] }
        let homes = shells.map { s in (id: s.id, project: project(of: s, known: known)) }, number = numbers.take(homes)
        return zip(shells, homes).map { s, h in
            let tab = tabs?.tab(s.id), key = s.projectKey
            return ShellWords.line(s.id, project: h.project, .init(given: SidebarNames.name(for: s), title: tab?.title ?? "", last: tab?.core.lastCommand, news: tab?.hasNewOutput == true, ended: s.status == .exited,
                                                                   folder: key == h.project ? nil : SessionStore.projectName(key), number: number[s.id] ?? 1), now: now)
        }
    }
    /// The project a session or shell stands under.
    func project(of s: LiveSession, known: Set<String>) -> String {
        guard !(s.isClaude || s.kind == .claude) else { return s.projectKey }
        return ShellWords.home(cwd: s.projectKey, opened: GitWorktree.projectKey(for: tabs?.tab(s.id)?.launch.cwd ?? s.cwd), known: known)
    }
    /// The projects that stand in the sidebar without a shell.
    var known: Set<String> { Set(PinnedProjects.paths + EarlierBook.shared.paths + StayBook.shared.paths + live.filter { $0.isClaude || $0.kind == .claude }.map(\.projectKey)) }

    /// "Locate…": also noticed by itself for a pinned project.
    func projectMoved(_ old: String, to new: String) {
        order.moved(old, to: new)
        StayBook.shared.moved(old, to: new)
        ProjectFaces.shared.moved(old, to: new)
        ProjectNames.moved(old, to: new)
    }

    private func pinsChanged() {
        let now = PinnedProjects.paths
        // Only Locate… changes one path in its place.
        if now.count == pins.count {
            let moved = zip(pins, now).filter { $0 != $1 }
            if moved.count == 1 { projectMoved(moved[0].0, to: moved[0].1) }
        }
        pins = now
    }

    private func sessionsChanged(_ next: [LiveSession]) {
        let old = live
        live = next
        order.happened(ProjectOrder.events(from: old, to: next))
        let was = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // A turn ended, a session closed, or a command Claude left behind goes on without it: look for servers.
        let turnEnded = next.contains { s in was[s.id].map { $0.work == .turn && s.work != .turn } ?? false }
        if turnEnded || Set(was.keys) != Set(next.map(\.id)) { servers.look() }
        feeds.sync(next)
        changed()
    }

    private func usageChanged(_ u: [String: Usage]) {
        // A number can move without changing any forecast: rings and tooltips still show it.
        if u != usage { stepsMoved = true }
        usage = u
        book.note(u)
        changed()
    }

    // MARK: Putting it together

    private var backgroundStarts: [UUID: String] = [:]

    private func servedInputs() -> [ServedInput] {
        live.filter { $0.status != .exited || !$0.isClaude }.map { s in
            let last = s.isClaude ? nil : tabs?.tab(s.id)?.core.lastCommand
            return ServedInput(task: TaskSessionInput(tabId: s.id, name: SidebarNames.name(for: s) ?? s.name, shellPid: s.shellPid, claudePid: s.claudePid, transcriptPath: s.transcriptPath, isClaude: s.isClaude),
                               project: s.projectKey, front: last.flatMap { $0.isRunning ? ($0.command, $0.startedAt) : nil })
        }
    }

    private func changed() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in MainActor.assumeIsolated { self?.catchUp() } }
    }
    /// What is waiting to be said is said now: the person did something and sees it in the same moment.
    func catchUp() {
        guard pending else { return }
        pending = false
        let steps = stepsMoved
        stepsMoved = false
        if rebuild() || steps { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }

    private var served: [Served] = []

    @discardableResult
    private func rebuild(now: Date = Date()) -> Bool {
        var next: [String: Forecast] = [:]
        var nextWake: Date?
        for a in accounts {
            let f = book.forecast(a, usage: usage[a.id], now: now)
            next[a.id] = f
            // The moment it foretold comes, whether or not anybody has looked since.
            if case .early(let m, let reset) = f, case let at = reset.addingTimeInterval(-Double(m) * 60), at > now { nextWake = min(nextWake ?? at, at) }
        }
        let list = live.map { s -> SessionFace in
            let feed = feeds.reading(s.id)
            // A command it left in the background may be a server.
            if let id = feed?.background, backgroundStarts[s.id] != id { backgroundStarts[s.id] = id; servers.lookForStart() }
            let f = SessionFace.make(s, title: SidebarNames.name(for: s), feed: feed, forecast: next[s.account.id] ?? .unknown,
                                     screen: { [weak self] in self?.tabs?.tab(s.id).flatMap { ClaudeScreen.read($0.core)?.lines } }, now: now)
            if let at = f.changesBy(feed, now: now) { nextWake = min(nextWake ?? at, at) }
            return f
        }
        let any = list != faces || next != forecasts || servers.all != served
        faces = list
        forecasts = next
        served = servers.all
        wantsYou = SessionFace.wantingYou(list)
        backgroundStarts = backgroundStarts.filter { k, _ in live.contains { $0.id == k } }
        sleep(until: nextWake)
        return any
    }

    private func sleep(until at: Date?) {
        wake?.cancel(); wake = nil
        guard let at else { return }
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.changed() } }
        wake = item
        // On the wall clock, so a sleeping Mac doesn't push it back.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(1, at.timeIntervalSinceNow + 1), execute: item)
    }
}
