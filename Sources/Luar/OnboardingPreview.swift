import AppKit

// The first run as pictures, in every state the prototype has, and its whole path by keyboard as a check. Off screen, with
// made-up facts; nothing is installed, logged in or asked of macOS.
//
//   MOCHI_LOOK=akari Luar --component-png onboarding <file.png> --debug-control --show <state> [--light] [--size 1440x900] [--at 0.4] [--scale 2]
//       states: those of `OnbSample.states`, and hint-waiting, hint-two, hint-low, hint-search. --at: that far through the crossing
//   MOCHI_LOOK=akari Luar --component-png onboarding check --debug-control
//   MOCHI_LOOK=akari MOCHI_SUPPORT_DIR=<scratch> Luar --component-png onboarding live --debug-control     (OnboardingLive.swift)
#if DEBUG
/// What is made up, and what each stand-in answers.
@MainActor final class OnbSample: OnbWorld {
    static let version = "2.1.358", home = "/demo"
    static let logins = [OnbLogin(id: "personal", name: "Personal", crest: "whirl", email: "me@example.com", plan: "Max 5x"), OnbLogin(id: "work", name: "Work", crest: "plum", email: "work@example.com", plan: "Team"),
                         OnbLogin(id: "studio", name: "Studio", crest: "ginkgo", email: "studio@example.com", plan: "Pro")]
    static let folders: [OnbProject] = BringSample.projects.filter { $0.guarded == nil }
    static let recipes: OnbProject = { var p = BringSample.project("Recipes"); p.mine = true; return p }()
    static let claude = ClaudeCode(path: "/demo/.local/bin/claude", version: version)

    static let states = ["nothing", "name", "name-empty", "name-long", "name-met", "name-hindi", "name-arabic", "everything", "missing", "installing", "installed", "install-failed", "offline", "login", "login-waiting", "login-stopped", "account-1", "account-3", "projects-0", "projects-new", "projects-1", "projects-4", "projects-18", "projects-minor", "projects-inside", "projects-10", "folder-asks",
                         "folder-refused", "careful", "careful-off", "notify-refused", "first", "first-empty", "first-folder", "again", "returning"]

    static func facts(claude: Bool = true, logins: Int = 1, projects: Int = 4) -> OnbFacts {
        OnbFacts(claude: claude ? Self.claude : nil, logins: Array(Self.logins.prefix(logins)), projects: Array(folders.prefix(projects)), usual: logins > 0 ? "personal" : nil)
    }
    static func run(_ state: String) -> OnbRun {
        let none = facts(claude: false, logins: 0, projects: 0), bare = facts(logins: 0, projects: 0), all = facts()
        var r: OnbRun
        switch state {
        case "everything": return OnbRun(all)
        case "name", "name-empty", "name-long", "name-met", "name-hindi", "name-arabic":
            r = OnbRun(none, at: .name)
            r.name = ["name-empty": "", "name-long": "Maximiliana Theodora of the Low Harbour", "name-hindi": "निहारिका", "name-arabic": "نور الهدى"][state] ?? "Mira"
            if state == "name-met" { r.met = true; r.lit.insert(.name) }
        case "again": return OnbRun(OnbFacts(), again: true)
        case "returning": return OnbRun(OnbFacts(), returning: true)
        case "missing", "installing", "installed", "install-failed", "offline":
            r = OnbRun(none, at: .claude)
            r.hasRun = state != "missing"
            if state == "installing" { r.claude = .running; r.reading = .init(got: 107_000_000, of: 214_000_000) }
            if state == "installed" { r.claude = .done; r.facts.claude = claude; r.lit.insert(.claude) }
            if state == "install-failed" { r.claude = InstallerEnd.read(code: 1, lines: ["$", "EACCES: permission denied, open '~/.local/bin/claude'"], online: true) }
            if state == "offline" { r.claude = .offline }
        case "login", "login-waiting", "login-stopped":
            r = OnbRun(bare, at: .account)
            if state == "login-waiting" { r.account = .waiting; r.hasRun = true }
            if state == "login-stopped" { r.account = .stopped }
        case "account-1": r = OnbRun(facts(projects: 0), at: .account); r.lit.insert(.account)
        case "account-3": r = OnbRun(facts(logins: 3), at: .account); r.lit.insert(.account)
        case "projects-0": r = OnbRun(facts(projects: 0), at: .projects)
        case "projects-new": r = OnbRun(facts(projects: 0), at: .projects); r.projects = .naming
        case "projects-4": r = OnbRun(all, at: .projects)
        case "projects-1": r = OnbRun(OnbFacts(claude: claude, logins: Array(logins.prefix(1)), projects: [BringSample.project("Fieldnotes")], usual: "personal"), at: .projects)
        case "projects-18", "projects-minor", "projects-inside":
            r = OnbRun(OnbFacts(claude: claude, logins: Array(logins.prefix(1)), projects: BringSample.projects, usual: "personal"), at: .projects)
            r.moreOpen = state == "projects-minor"
            if state == "projects-inside" { r.inside = BringSample.project("Fieldnotes").id }
        case "projects-10": r = OnbRun(facts(projects: 10), at: .projects)
        case "folder-asks", "folder-refused":
            var f = all; f.projects.insert(recipes, at: 0)
            r = OnbRun(f, at: .projects)
            if state == "folder-refused" { r.projects = .refused(recipes.path); r.pick.change(recipes.id) { $0.refused = true } }
        case "careful", "careful-off", "notify-refused":
            r = OnbRun(all, at: .careful)
            r.asks = state != "careful-off"
            if state == "notify-refused" { r.refusedNotices = true; r.tells = false }
        case "first": r = OnbRun(all, at: .first)
        case "first-empty": r = OnbRun(none, at: .first); r.lit = [.welcome]
        case "first-folder": r = OnbRun(facts(projects: 0), at: .first); r.lit = [.welcome]
        default: r = OnbRun(none)
        }
        r.from = max(0, r.at - 1)
        return r
    }
    static func terminal(_ state: String) -> OnbTerminal? {
        let set = "Setting up Claude Code...\r\n"
        switch state {
        case "installing": return OnbTerminal(ClaudeCode.installer)
        case "installed": let t = OnbTerminal(ClaudeCode.installer); t.say(set + "✔ Claude Code successfully installed!\r\n\u{1b}[90m  Version: \(version)\r\n  Location: ~/.local/bin/claude\u{1b}[39m"); return t
        case "install-failed": let t = OnbTerminal(ClaudeCode.installer); t.say(set + "\u{1b}[31mEACCES: permission denied, open ’~/.local/bin/claude’\u{1b}[39m"); return t
        case "offline": let t = OnbTerminal(ClaudeCode.installer); t.say("\u{1b}[31mcurl: (6) Could not resolve host: claude.ai\u{1b}[39m"); return t
        case "login-waiting": let t = OnbTerminal("claude auth login"); t.say("Opening browser to sign in…\r\n\u{1b}[90mIf it didn’t open, visit: https://claude.ai/oauth/…\u{1b}[39m\r\nPaste code here if prompted "); return t
        default: return nil
        }
    }

    // MARK: Answers

    var asked: [String] = []
    var facts = OnbSample.facts(claude: false, logins: 0, projects: 0)
    /// How each next attempt ends.
    var installs: [OnbRun.Claude] = [.done], loginsWork = true, folderAllowed = true, noticesAllowed = true
    /// Answers wait until the check lets them come.
    var holds = false
    private var held: [() -> Void] = []
    func answer() { let h = held; held = []; h.forEach { $0() } }
    private func soon(_ f: @escaping () -> Void) { if holds { held.append(f) } else { DispatchQueue.main.async { MainActor.assumeIsolated { f() } } } }

    func look(_ then: @escaping (OnbFacts) -> Void) { then(facts) }
    func install(in t: OnbTerminal, reading: @escaping (InstallerWatch.Reading) -> Void, then: @escaping (OnbRun.Claude, ClaudeCode?) -> Void) {
        asked.append("install")
        t.say("Setting up Claude Code...\r\n")
        reading(.init(got: 60_000_000, of: 214_000_000))
        let end = installs.isEmpty ? .done : installs.removeFirst()
        soon { then(end, end == .done ? OnbSample.claude : nil) }
    }
    func stopInstalling() { asked.append("stop installing"); held = [] }
    func locate(from window: NSWindow?, then: @escaping (ClaudeCode?) -> Void) { asked.append("locate"); soon { then(OnbSample.claude) } }
    func logIn(console: Bool, another: Bool, in t: OnbTerminal, then: @escaping ([OnbLogin]?) -> Void) {
        asked.append("log in" + (console ? " console" : "") + (another ? " another" : ""))
        let works = loginsWork
        soon { [self] in if works { facts.logins = Array(OnbSample.logins.prefix(facts.logins.count + 1)) }; then(works ? facts.logins : nil) }
    }
    func stopLogin() { held = [] }
    func chooseFolder(from window: NSWindow?, then: @escaping (OnbProject?) -> Void) { asked.append("choose folder"); soon { then(OnbSample.recipes) } }
    func project(at path: String) -> OnbProject? { OnbSample.folders.first { $0.path == path } ?? (path == OnbSample.recipes.path ? OnbSample.recipes : nil) }
    func makeFolder(_ name: String, drawing: String) -> Result<OnbProject, OnbProblem> {
        asked.append("make \(name)")
        return name == "taken" ? .failure(.init(words: "There is already a taken in ~/Code.")) : .success(OnbProject(path: "/demo/" + name, name: "First steps", drawing: drawing, mine: true, fresh: true))
    }
    func askAbout(_ p: OnbProject, then: @escaping (Bool) -> Void) { asked.append("macOS: \(p.name)"); let ok = folderAllowed; soon { then(ok) } }
    func askNotices(_ then: @escaping (Bool) -> Void) { asked.append("macOS: notices"); let ok = noticesAllowed; soon { then(ok) } }
    func noticesAllowed(_ then: @escaping (Bool) -> Void) { then(noticesAllowed) }
    func openFolderSettings() { asked.append("folder settings") }
    func openNoticeSettings() { asked.append("notice settings") }
    func openHelp() { asked.append("help") }
    /// What they said to call them: nil, nothing yet.
    var called: String??
    func call(_ name: String?) { called = .some(name) }
    var settled: OnbRun?
    func settle(_ run: OnbRun) { settled = run }
}

/// The app's window with a new person's day in it: only the projects and accounts they chose, no session.
@MainActor final class OnbStageSet {
    let window: PagesPreview.Off, bar = AkariSidebar(frame: .zero)
    let frame: AkariFrame
    let pages: OnbPageWorld

    init(_ z: NSSize, dark: Bool) {
        window = PagesPreview.Off(contentRect: NSRect(x: -5000, y: -5000, width: z.width, height: z.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        frame = AkariFrame(sidebar: bar, stage: TerminalStage(emptyView: NSView()), panel: NSView())
        pages = OnbPageWorld()
        frame.state.isPage = true
        window.contentView = frame
        frame.frame = NSRect(origin: .zero, size: z)
        frame.onRoom = { [weak self] _, _ in if let self { self.bar.fold(self.frame.isFolded, animated: false) } }
    }
    func take(_ r: OnbRun) {
        pages.run = r
        var d = SideData()
        d.projects = r.picked.map { SideProject(path: $0.path, name: $0.name, drawing: $0.drawing, pinned: true) }
        d.accounts = r.facts.logins.map { SideAccount(id: $0.id, name: $0.name, crest: $0.crest, used: nil, standing: .fine, words: "") }
        bar.show(d)
        frame.layoutSubtreeIfNeeded()
    }
    private(set) var home: HomePage?
    func arrive(_ h: OnbHome) -> HomePage? {
        take(h.run)
        let p = HomePage(.home(project: nil), world: pages)
        home = p
        frame.setPage(p.view)
        p.setVisible(true)
        frame.layoutSubtreeIfNeeded()
        return p
    }
}

/// What the first Home asks about, from a run.
@MainActor final class OnbPageWorld: PageWorld {
    var run = OnbRun(OnbFacts())
    let now: Date = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 14, minute: 55))!
    var onChange: (() -> Void)?
    var started: [PageStart] = []
    func home() -> HomeFacts { var h = HomeFacts(); h.hour = 14; h.name = run.called; return h }
    func facts(of p: String) -> ProjectFacts { ProjectFacts(path: p) }
    func watch(_ project: String?) {}
    var projects: [PageProject] { run.picked.map { PageProject(path: $0.path, name: $0.name, drawing: $0.drawing) } }
    func project(_ path: String) -> PageProject { projects.first { $0.path == path } ?? PageProject(path: path, name: path, drawing: "p-folder") }
    var usual: String? { get { projects.first?.path } set {} }
    var accounts: [PageAccount] {
        run.facts.logins.enumerated().map { i, l in PageAccount(account: Account(index: i + 1, name: l.name, dir: URL(fileURLWithPath: "/demo/accounts/" + l.id), isPrimary: i == 0), crest: l.crest, used: 0, standing: .fine, words: nil, why: nil) }
    }
    func account(for project: String) -> PageAccount? { accounts.first { $0.account.dir.lastPathComponent == run.facts.usual } ?? accounts.first }
    func remember(_ account: Account, for project: String) {}
    func branch(of project: String) -> String? { nil }
    func branchNote(of project: String) -> String? { nil }
    func canWorktree(_ project: String) -> Bool { false }
    func ideas(for project: String) -> [PageIdea] { [] }
    func start(_ s: PageStart, done: @escaping (String?) -> Void) { started.append(s); done(nil) }
    func open(_ session: UUID) {}
    func open(_ o: OutsideSession) {}
    func resume(_ p: PastSession) {}
    func pin(_ p: PastSession, in project: String) {}
    func pin(project: String, _ on: Bool) {}
    func shell(in project: String) {}
    func stop(_ s: Served, done: @escaping (String?) -> Void) {}
    func restart(_ s: Served, done: @escaping (String?) -> Void) {}
    func dismiss(_ s: Served) {}
    func output(of s: Served) -> [String]? { nil }
    func show(change: PageChange, of project: String, from: NSView) -> Bool { false }
    func difference(_ c: PageChange, of project: String, done: @escaping ([(text: String, kind: MCodeBlock.Kind)]) -> Void) {}
    func locate(_ project: String) {}
    func sheet(_ id: String, from: NSView) {}
}

@MainActor enum OnboardingPreview {
    static func wait(_ s: Double, _ done: () -> Bool = { false }) { let end = Date().addingTimeInterval(s); while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }

    static func run(to path: String, _ args: [String]) -> Never {
        guard Look.akari, MainWindowController.isTestInstance else { print("needs MOCHI_LOOK=akari and --debug-control"); exit(2) }
        func value(_ f: String) -> String? { args.firstIndex(of: f).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let dark = !args.contains("--light")
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        DT.registerFonts()
        if path == "check" { OnboardingChecks.run() }
        if path == "live" { OnboardingLive.run() }
        MMotion.enabled = false
        MOverlayPaint.forceDraw = true
        let z = AkariSidePreview.size(NSSize(width: 1440, height: 900))
        // `--show a,b,c`: <path> is a folder, and every state gets a file of its own
        let names = (value("--show") ?? "nothing").split(separator: ",").map(String.init), many = names.count > 1
        for name in names {
            let file = many ? "\(path)/\(name)-\(dark ? "dark" : "light")-\(Int(z.width))x\(Int(z.height)).png" : path
            let ok = name.hasPrefix("hint-") ? hint(String(name.dropFirst(5)), z, dark, file, value("--scale")) : picture(name, z, dark, file, value("--scale"), at: value("--at").flatMap(Double.init))
            if !ok { print("FAILED \(file)"); exit(1) }
        }
        exit(0)
    }

    private static func picture(_ state: String, _ z: NSSize, _ dark: Bool, _ file: String, _ scale: String?, at: Double?) -> Bool {
        let set = OnbStageSet(z, dark: dark), world = OnbSample(), r = OnbSample.run(state)
        StartBox.forget()
        set.take(r)
        set.window.orderBack(nil)
        var view: OnboardingView?
        if state.hasPrefix("first") {
            let h = OnbHome(r, world: world)
            let p = set.arrive(h)
            h.hangs = true
            _ = p?.focusFirst()
        } else {
            var r = r
            if r.here == .welcome { r.lit.insert(.welcome) }
            let v = OnboardingView(r, world: world)
            v.terminalForPicture = OnbSample.terminal(state)
            v.frameBelow = set.frame
            v.open(in: set.window)
            view = v
        }
        wait(0.4)
        if let at, let view { view.crossingForPicture(CGFloat(at)) { set.arrive($0) } }
        let ok = shoot(set.window, z, file, scale)
        view?.close()
        OnbHome.current?.end()
        set.window.orderOut(nil)
        return ok
    }

    static func shoot(_ w: NSWindow, _ z: NSSize, _ file: String, _ scale: String?) -> Bool {
        guard let v = w.contentView else { return false }
        v.layoutSubtreeIfNeeded()
        let terms = MainWindowController.terminalViews(in: v)
        for t in terms { try? t.setUseMetal(false); t.suspendsRenderingWhenNotVisible = false; t.requestRedraw(); t.needsDisplay = true }
        if !terms.isEmpty { wait(0.5) }
        let k = scale.flatMap(Double.init) ?? 1
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(z.width * k), pixelsHigh: Int(z.height * k), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return false }
        rep.size = z
        v.cacheDisplay(in: v.bounds, to: rep)
        // a terminal's ground is a layer, and it paints upside down into its parent's picture: its own goes over it
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for t in terms {
            let r = v.convert(t.bounds, from: t), at = v.isFlipped ? NSRect(x: r.minX, y: v.bounds.height - r.maxY, width: r.width, height: r.height) : r
            // what of it shows on its paper
            if let h = sequence(first: t.superview, next: { $0?.superview }).lazy.compactMap({ $0 as? OnbTerminal }).first {
                let q = v.convert(h.bounds, from: h)
                NSGraphicsContext.current?.cgContext.resetClip()
                (v.isFlipped ? NSRect(x: q.minX, y: v.bounds.height - q.maxY, width: q.width, height: q.height) : q).clip()
            }
            t.nativeBackgroundColor.setFill(); at.fill()
            guard let own = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(r.width * k), pixelsHigh: Int(r.height * k), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            own.size = r.size
            t.cacheDisplay(in: t.bounds, to: own)
            own.draw(in: at, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        return (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))) != nil
    }

    /// One hint on the prototype's own day.
    private static func hint(_ kind: String, _ z: NSSize, _ dark: Bool, _ file: String, _ scale: String?) -> Bool {
        guard let k = HintKind(rawValue: kind) else { return false }
        let set = OnbStageSet(z, dark: dark), day = SideSample.make(busy: false)
        var d = day
        let about: String?
        switch k {
        case .waiting: about = d.sessions.first { $0.face.wantsYou }?.face.id.uuidString
        case .two: about = d.sessions.last { $0.face.state == .working }?.face.id.uuidString
        case .low: about = d.accounts.first { $0.standing == .early }?.id
        case .search: about = nil
        }
        d.selected = nil
        set.bar.show(d)
        let page = HomePage(.home(project: nil), world: SampleWorld(busy: false))
        set.frame.setPage(page.view)
        set.window.orderBack(nil)
        page.setVisible(true)
        set.frame.layoutSubtreeIfNeeded()
        Hints.sampleHost = (set.frame, set.bar)
        Hints.sample = ("Studio", " at 4:40 pm")
        wait(0.3)
        Hints.show(k, about, always: true)
        let there = Hints.now != nil
        wait(0.2)
        let ok = shoot(set.window, z, file, scale)
        Hints.hide()
        set.window.orderOut(nil)
        return ok && there
    }
}
#endif
