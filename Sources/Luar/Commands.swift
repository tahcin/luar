import AppKit

// Every command of the app, once: its name, menu, key, icon, when it can't be used and why, and what it does. The menu
// bar (MainMenu.swift), right-click and "…" menus, ⌘K and the keys in tooltips all read this list, so an action has the
// same word, icon and key wherever it shows.
//
//   Commands.forSession(id)  forProject(path)  forTerminal(id)  forPalette()     rows (CommandRows.swift)
//   Commands.present(rows, from: view)                                           the same rows as a menu
//   Commands.tip(.sidebar)            "Hide sidebar (⌃⌘S)", for a button's tooltip
//   Commands.key(.newSession)         "⌘N", for a key cap
//   Commands.run(.close, on: scope)   do it; when it can't be done, say why and do nothing
//   Commands.hooks                    what the new Home, sidebar, header and panels bring; a command whose screen isn't
//                                     there yet is left out, or does what today's app does
//
// Names are written as in a sentence; the menu bar puts them in its own capitals (`menuTitle`). Escape is no command's
// key (it is Claude's), and every key of the window has ⌘ in it, so nothing typed can close a session.

@MainActor
enum Commands {
    enum ID: String, CaseIterable {
        // The app
        case about, settings, accounts, activity, usage, firstSteps, hide, hideOthers, showAll, quit
        // Edit: answered by whatever has the keyboard, the terminal first
        case undo, redo, cut, copy, paste, selectAll
        // Session
        case palette, newSession, newProject, newShell, rename, reopen, bringIn
        case splitRight, splitDown, closePane
        case otherAccount, commit, commitAndPush, push, stop
        case close, closeWindow, clear, find, findNext, findPrevious
        // View
        case sidebar, sidebarStyle, sortProjects, panel
        case pageOverview, pagePreview, pageFiles, pageChanges, pageTasks, pagePullRequest
        case focusSidebar, focusPanel, focusTerminal, equalize, bigger, smaller, actualSize, fullScreen
        // Go
        case back, home, project, previousSession, nextSession, nextWaiting, previousPane, nextPane
        case jump1, jump2, jump3, jump4, jump5, jump6, jump7, jump8, jump9
        // Window, Help
        case minimize, zoom, bringAllToFront, shortcuts, reportProblem
        // In rows and ⌘K only
        case open, allowOnce, deny, resume, fullSpeed, markSeen, copyBranch, removeWorktree, showInFinder, copyPath
        case continueLast, pastSessions, pin, locate, removeProject, theme, keepAwake

        static let jumps: [ID] = [.jump1, .jump2, .jump3, .jump4, .jump5, .jump6, .jump7, .jump8, .jump9]
        /// 0 for ⌘1.
        var jump: Int? { Self.jumps.firstIndex(of: self) }
        @MainActor var page: String? { Commands.pages.first { $0.command == self }?.id }
    }

    /// The side panel's pages, in the order of their numbers: ⌥⌘1 is the first. The same order as the panel's own tabs
    /// (MainWindowPanel.setUpSidePanel); whoever changes one changes both.
    static let pages: [(command: ID, id: String)] = Look.paper ? [
        (.pageOverview, "details"), (.pageChanges, "diff"), (.pageFiles, "files"), (.pagePreview, "preview"), (.pageTasks, "tasks"), (.pagePullRequest, "pr"),
    ] : [
        (.pageOverview, "details"), (.pagePreview, "preview"), (.pageFiles, "files"), (.pageChanges, "diff"), (.pageTasks, "tasks"), (.pagePullRequest, "pr"),
    ]

    // MARK: Keys

    struct Key: Hashable {
        let char: String
        let mods: NSEvent.ModifierFlags
        /// As the Mac writes it: "⌥⌘W".
        let label: String

        /// From how it is written.
        init(_ label: String) {
            self.label = label
            var m: NSEvent.ModifierFlags = [], rest = label[...]
            let signs: [Character: NSEvent.ModifierFlags] = ["⌃": .control, "⌥": .option, "⇧": .shift, "⌘": .command]
            while let c = rest.first, let f = signs[c], rest.count > 1 { m.insert(f); rest = rest.dropFirst() }
            mods = m
            let arrows = ["←": NSLeftArrowFunctionKey, "→": NSRightArrowFunctionKey, "↑": NSUpArrowFunctionKey, "↓": NSDownArrowFunctionKey]
            let one = String(rest)
            char = arrows[one].flatMap { UnicodeScalar($0).map { String($0) } } ?? (one == "↩" ? "\r" : one.lowercased())
        }

        static func == (a: Key, b: Key) -> Bool { a.char == b.char && a.mods == b.mods }
        func hash(into h: inout Hasher) { h.combine(char); h.combine(mods.rawValue) }
    }

    /// Where a key works. Inside ⌘K its own keys come first, so the same one may mean something else there.
    enum Context { case window, palette }

    // MARK: A command

    enum Menu: String, CaseIterable { case app, edit, session, view, go, window, help
        @MainActor var title: String { self == .app ? AppName.shown : rawValue.capitalized }
    }

    enum Deed {
        /// macOS's own, answered by whatever has the keyboard.
        case native(Selector)
        /// A method of the window (MainWindowActions and the files beside it).
        case window(Selector)
        case act((Run) -> Void)
    }

    /// What has to be there, asked in this order.
    enum Need { case open, clear, session, claude, panes
        /// A session or shell in front, for the side panel to be about.
        case side
    }

    /// What a command is about, unless it is the window: the session or project of the row it was chosen on, else the
    /// selected session and its project.
    struct Scope {
        var session: UUID?
        var project: String?
        /// The control it was chosen from: questions and second menus open there.
        weak var from: NSView?
        /// Chosen in ⌘K, which closes first.
        var fromPalette = false
    }

    struct Run { let wc: MainWindowController; let scope: Scope; let facts: Facts }

    struct Command {
        let id: ID
        let name: String
        let icon: String
        /// The large drawing beside it in ⌘K.
        var picture: String?
        var key: Key?
        /// More keys for the same thing, not shown.
        var also: [Key] = []
        var context = Context.window
        /// It asks for something before it does anything: "…" after the name.
        var asks = false
        /// Other words for it, for ⌘K's search.
        var words = ""
        /// The word most people have for it: typed, it puts the command first.
        var alias: String?
        var needs: [Need] = []
        /// Red, and never the first thing under the pointer.
        var destroys = false
        /// Works with the window closed, by opening it.
        var opensWindow = false
        let does: Deed
        /// Where the name depends on how things stand.
        var title: ((Facts) -> String)?
        /// Why it can't be used now, in a few words; nil when it can.
        var why: ((Facts) -> String?)?
        var isOn: ((Facts) -> Bool)?
        /// False: not shown at all.
        var exists: ((Facts) -> Bool)?
        var choices: ((Facts) -> [Choice])?
        var isNative: Bool { if case .native = does { return true }; return false }
    }

    /// One line of a command's submenu.
    struct Choice {
        var title: String
        var icon: String?
        var isOn = false
        var why: String?
        /// The account to show beside it.
        var account: Account?
        let run: (Run) -> Void
    }

    static subscript(_ id: ID) -> Command { byId[id]! }
    static let byId: [ID: Command] = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    // MARK: Words

    static func key(_ id: ID) -> String? { self[id].key?.label }

    static func title(_ id: ID, _ f: Facts) -> String {
        let c = self[id]
        return (c.title?(f) ?? c.name) + (c.asks ? "…" : "")
    }

    /// A button's tooltip: the command's name now, and its key.
    static func tip(_ id: ID) -> String {
        let name = title(id, facts()), k = key(id)
        return k.map { "\(name) (\($0))" } ?? name
    }

    /// The menu bar's capitals: "Next session that needs you" → "Next Session That Needs You".
    static func menuTitle(_ s: String) -> String {
        if let done = capitals[s] { return done }
        let small: Set<String> = ["a", "an", "the", "and", "or", "to", "on", "in", "of", "for", "at", "by"]
        let words = s.split(separator: " ")
        let done = words.enumerated().map { i, w in
            i > 0 && i < words.count - 1 && small.contains(String(w)) ? String(w) : w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
        capitals[s] = done
        return done
    }
    /// The commands' own names only, so it stays as small as the list. A menu asks for all of them before every ⌘ key.
    private static var capitals: [String: String] = ["Bring in sessions…": "Bring In Sessions…"]

    /// Why a command can't be used now; nil when it can.
    static func why(_ id: ID, _ f: Facts) -> String? {
        let c = self[id]
        // Only what opens the window does anything while nobody sees it. (macOS's own answer for themselves.)
        if !f.windowOpen, !c.opensWindow, !c.isNative { return "The window is closed" }
        if f.firstSteps, !c.isNative { return id == .firstSteps ? "The first steps are open already" : "Finish the first steps, or close them" }
        /// A page in front has no session, however many are open.
        let none = f.sessions == 0 ? "No session is open" : "Go to a session first"
        for n in c.needs {
            switch n {
            case .open where !f.windowOpen: return "The window is closed"
            case .clear where f.overlay: return "Close what is open over the window first"
            case .session where f.session == nil: return none
            case .claude where f.session?.isClaude != true: return f.session == nil ? none : "This is a shell, not a Claude session"
            case .side where f.session == nil: return none
            case .panes where f.panes < 2: return f.panes == 0 ? none : "There is only one pane"
            default: break
            }
        }
        return c.why?(f)
    }

    // MARK: Doing it

    /// Does it, unless it can't be done now: then it says why. (The state is looked at again here: a menu can stay open
    /// while a session ends.)
    static func run(_ id: ID, on scope: Scope = Scope()) {
        let c = self[id]
        guard let wc = MainWindowController.existing ?? (c.opensWindow ? MainWindowController.shared : nil) else { return }
        ready(wc, scope)
        forget()
        let f = facts(scope)
        if let why = why(id, f) { say(why, in: wc); return }
        let run = Run(wc: wc, scope: scope, facts: f)
        // what it opens comes out of the control it was chosen from, whoever delivered the click
        Origin.picked(from: scope.from ?? Origin.menu) {
            switch c.does {
            case .act(let body): body(run)
            case .window(let s): perform(s, run)
            // (with another panel of ours in front nobody answers for the window: then it does itself)
            case .native(let s): if !NSApp.sendAction(s, to: nil, from: nil) { NSApp.sendAction(s, to: wc.window, from: nil) }
            }
        }
        forget()
    }

    static func run(_ choice: Choice, on scope: Scope) {
        guard let wc = MainWindowController.existing else { return }
        ready(wc, scope)
        forget()
        if let why = choice.why { say(why, in: wc); return }
        choice.run(Run(wc: wc, scope: scope, facts: facts(scope)))
        forget()
    }

    private static func ready(_ wc: MainWindowController, _ scope: Scope) {
        guard scope.fromPalette else { return }
        wc.dismissSheet()
        wc.dismissLauncher(focus: true)
    }

    /// The window's methods work on the selected session: one chosen on another row is selected first.
    private static func perform(_ s: Selector, _ run: Run) {
        if let id = run.scope.session, run.wc.tabs.selectedID != id { run.wc.select(id) }
        run.wc.perform(s, with: nil)
    }

    /// Goes to a session. When it is the one in front already, that is said with a ring around it.
    static func go(to id: UUID, _ wc: MainWindowController) {
        let here = wc.isOpen && !wc.hasOverlay && wc.tabs.selectedID == id
        wc.present()
        wc.select(id)
        if here, let v = wc.stage.panes.first(where: { $0.tabID == id })?.view { MHere.show(around: v.bounds, in: v, radius: DT.Radius.sheet, out: -4) }
    }

    /// Done, where nothing on screen shows it.
    static func told(_ text: String, _ symbol: String, _ wc: MainWindowController) {
        guard wc.isOpen, let w = wc.window else { return }
        MToast.show(text, symbol: symbol, in: w, duration: 2.6)
    }

    private static func say(_ text: String, in wc: MainWindowController) {
        guard wc.isOpen, let w = wc.window else { return }
        MToast.show(text, symbol: "info.circle", in: w)
    }

    // MARK: Brought by the new screens

    enum Ship { case commit, commitAndPush, push }

    struct Hooks {
        /// Home, with a project filled in.
        var home: ((_ project: String?) -> Void)?
        /// ⌘N, the +, a project's +: where a session begins (new look).
        var newSession: ((_ scope: Scope, _ beside: String?) -> Void)?
        /// A project's page. Until then its sheet.
        var project: ((_ path: String) -> Void)?
        /// What Back returns to (nil: nothing), and going there.
        var back: (name: () -> String?, go: () -> Void)?
        /// The sidebar as Projects or Inbox. Until then grouping by project or account.
        var inbox: (isOn: () -> Bool, flip: () -> Void)?
        /// The sessions on screen in the sidebar, top to bottom.
        var order: (() -> [UUID])?
        /// The same with the open shells between them: what ⌥⌘↑ and ⌥⌘↓ go along.
        var steps: (() -> [UUID])?
        /// Renaming in the header. Until then in the sidebar.
        var rename: ((UUID) -> Void)?
        /// A project's name: in its row when it was chosen there, else on its page.
        var renameProject: ((_ path: String, _ from: NSView?) -> Void)?
        /// Closing with the question at the control it was chosen from.
        var close: ((UUID, NSView?) -> Void)?
        /// Choosing what goes into a new pane.
        var split: ((TerminalStage.Axis, NSView?) -> Void)?
        /// Commit and push in the Changes page. Until then the Ship sheet.
        var ship: ((UUID?, Ship) -> Void)?
        /// Answering a permission question from outside the terminal: whether to allow it, and the exact command it is
        /// about. Whoever sets this looks at the screen again before typing. Until then the row says to open the session.
        var answer: ((UUID, _ allow: Bool, _ command: String) -> Void)?
        /// Whether a finished session counts as seen, and setting it.
        var seen: (isSeen: (UUID) -> Bool, set: (UUID, Bool) -> Void)?
        var firstSteps: (() -> Void)?
        /// Settings › Shortcuts.
        var shortcuts: (() -> Void)?
        /// Settings › What's new.
        var story: (() -> Void)?
    }
    static var hooks = Hooks()
}

// MARK: - How things stand

extension Commands {
    /// Everything a command's name, mark and availability depend on, as plain values.
    struct Facts {
        struct Session {
            var id = UUID()
            var title = ""
            var isClaude = true
            var working = false
            /// Stopped on a question.
            var asking = false
            /// The command it asks about, when that is certain and can be shown in full.
            var asked: String?
            var ended = false
            var resumable = false
            var cwd = "", project = ""
            var account: Account?
            /// nil: no repository, or not looked at yet.
            var branch: String?
            var changes: Int?
            /// It may be one: git doesn't look before the person trusts the folder (GitTrust).
            var gitWaits = false
            var ahead = 0
            var hasUpstream = true
            var fullSpeed = false
            /// In a pane, and in the focused one.
            var onScreen = true, selected = true
            /// Its worktree is merged and can go.
            var worktree: WorktreeInfo?
        }
        struct Project {
            var path = ""
            var pinned = false
            var missing = false
            /// Brought in, and nothing of it is open: it can be taken out of the sidebar again.
            var removable = false
        }
        var windowOpen = true
        /// The first steps are the window: nothing opens over them.
        var firstSteps = false
        /// Everything that is open, also what isn't in front.
        var sessions = 0
        /// A sheet or ⌘K is in front of the terminals.
        var overlay = false
        var session: Session?
        var project: Project?
        /// It is about that project, not only the selected session's.
        var onProject = false
        /// That project's page is in front.
        var onItsPage = false
        var panes = 1
        var canSplit = true
        /// Every pane has the same share already.
        var evenPanes = false
        /// The terminals' type.
        var typeSize: CGFloat = 13
        var sidebarOpen = true
        var panelOpen = false
        var page: String?
        /// For ⌘1 to ⌘9.
        var order: [(id: UUID, title: String)] = []
        /// How many rows there are to step to, shells included; nil: as many as `order` has.
        var steps: Int?
        var waiting = 0
        /// What Reopen would bring back.
        var closed: String?
        var accounts: [(account: Account, why: String?)] = []
        var byAccount = false
        var inbox: Bool?
        var back: String?
        var sort = ProjectOrder.Sort.recent
        var dark = false
        var awake = false
        var installed = true
        var seen: Bool?
    }

    private static var kept: Facts?
    /// A menu asks for every item it holds: the answer is good for that one pass.
    static func facts() -> Facts {
        if let kept { return kept }
        let f = facts(Scope())
        kept = f
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { forget() } }
        return f
    }
    static func forget() { kept = nil }

    /// Only from memory: no disk, no git, no waiting.
    static func facts(_ scope: Scope) -> Facts {
        var f = Facts()
        f.installed = AppCopy.isInstalled
        f.sort = DataSpine.shared?.order.sort ?? LuarSettings.projectSort()
        f.dark = NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        f.closed = ClosedSessions.last?.title
        f.back = hooks.back?.name()
        f.inbox = hooks.inbox?.isOn()
        f.typeSize = DT.terminalFontSize
        guard let wc = MainWindowController.existing else { f.windowOpen = false; return f }
        f.windowOpen = wc.isOpen
        f.firstSteps = OnboardingView.current != nil || TourView.current != nil
        f.sessions = wc.tabs.tabs.count
        f.evenPanes = wc.stage.isEven
        f.overlay = wc.hasOverlay && !scope.fromPalette
        f.panes = wc.stage.panes.count
        f.canSplit = wc.stage.canSplit
        f.sidebarOpen = wc.sidebarOpen
        f.panelOpen = wc.panelOpen
        f.page = wc.panelOpen ? wc.pane.sidePanel.currentId : nil
        f.byAccount = wc.sidebar.grouping == .account
        f.awake = MainWindowController.store?.awake.isOn ?? false
        f.waiting = DataSpine.shared?.wantsYou ?? wc.sessions.snapshot.waitingCount
        f.order = onScreen(wc).prefix(9).map { ($0, name($0, wc)) }
        f.steps = hooks.steps?().count
        f.accounts = AccountPrefs.ordered(wc.sessions.accounts).map { a in (a, unusable(a)) }
        // A page in front (Home, a project's) stands over whatever session was open before it: nothing asked for there is
        // about that session. On a project's page it is about the project.
        let page = wc.desk?.page?.place
        var shown: String?
        if scope.session == nil, case .project(let p)? = page { shown = p }
        if page != nil { f.panes = 0 }      // none is to be seen, so none is closed, stepped to or made larger
        if let id = scope.session ?? (page == nil ? wc.tabs.selectedID : nil), let tab = wc.tabs.tab(id) { f.session = session(tab, wc) }
        f.onItsPage = shown != nil && (scope.project == nil || scope.project == shown)
        if let path = scope.project ?? f.session?.project ?? shown, !path.isEmpty {
            f.project = .init(path: path, pinned: PinnedProjects.isPinned(path), missing: PinnedProjects.isMissing(path) || Look.paper && EarlierFolders.isGone(path))
            if Look.paper { f.project?.removable = (EarlierBook.shared.holds(path) || StayBook.shared.has(path) && !PinnedProjects.isPinned(path)) && !wc.sessions.snapshot.live.contains { $0.projectKey == path } && DataSpine.shared?.faces(in: path).isEmpty != false }
        }
        f.onProject = scope.project != nil || f.onItsPage
        f.seen = f.session.flatMap { s in hooks.seen?.isSeen(s.id) }
        return f
    }

    private static func session(_ tab: TerminalTab, _ wc: MainWindowController) -> Facts.Session {
        let live = wc.sessions.snapshot.session(tab.id), cwd = live?.cwd ?? tab.cwd
        let git = GitStatusCenter.shared.state(forCwd: cwd)?.head
        var s = Facts.Session(id: tab.id, title: name(tab.id, wc), isClaude: live?.isClaude ?? false || tab.isClaude)
        s.ended = tab.state == .exited
        s.working = !s.ended && (live.map { $0.work == .turn } ?? false || tab.isWorking)
        s.asking = !s.ended && live?.blockedMidTurn == true
        if s.asking { s.asked = DataSpine.shared?.askedCommand(tab.id) }
        s.resumable = tab.notice == .ended
        s.cwd = cwd
        s.project = cwd.isEmpty ? "" : ProjectHome.project(forCwd: cwd)
        s.account = live?.account ?? tab.account
        s.branch = git?.branch
        s.changes = git?.changes
        s.gitWaits = git == nil && GitTrust.isWaiting(cwd)
        s.ahead = git?.ahead ?? 0
        s.hasUpstream = git?.upstream != nil
        s.fullSpeed = SessionPins.isFullSpeed(tabId: tab.id, sessionId: live?.claudeSessionId)
        s.onScreen = wc.stage.shownTabIDs.contains(tab.id)
        s.selected = wc.tabs.selectedID == tab.id
        s.worktree = GitWorktree.cleanupCandidate(cwd: cwd)
        return s
    }

    static func name(_ id: UUID, _ wc: MainWindowController) -> String {
        // a shell is called what the sidebar calls it: its command, its folder or its number
        if Look.paper, let spine = DataSpine.shared, wc.tabs.tab(id)?.isClaude == false, let s = spine.shellLines(known: spine.known).first(where: { $0.id == id }) { return s.name }
        return wc.sessions.snapshot.session(id).flatMap { SidebarNames.name(for: $0) } ?? wc.tabs.tab(id)?.displayTitle ?? ""
    }

    /// The sidebar's sessions as they stand on screen, top to bottom: none that a folded project hides, so the number
    /// is the one you count to.
    static func onScreen(_ wc: MainWindowController) -> [UUID] {
        if let order = hooks.order { return order() }
        let rows = wc.sidebar.list.entries.compactMap { $0.key.hasPrefix("s|") ? UUID(uuidString: String($0.key.dropFirst(2))) : nil }
        return wc.sidebar.list.entries.isEmpty ? wc.sidebar.orderedTabIds : rows
    }

    /// Why a session can't be started on an account now.
    static func unusable(_ a: Account, now: Date = Date()) -> String? {
        if AccountLogin.problem(for: a) != nil { return "Logged out" }
        let f = DataSpine.shared?.forecast(a.id) ?? .make(MainWindowController.store?.usage[a.id], now: now)
        if case .out(let until) = f { return "Out of usage until " + Forecast.clock(until, now: now) }
        return nil
    }
}
