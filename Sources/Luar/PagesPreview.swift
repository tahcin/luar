import AppKit

// Home, a project's page and New project as pictures, with the prototype's own days in them, and what a picture can't show
// as checks. Off screen; nothing of the person's is read, written or started.
//
//   LUAR_LOOK=paper Luar --component-png pages <file.png> --debug-control [--show home|project|new] [--project harbor] [--size 1440x900]
//       [--light] [--busy] [--you Mira] [--asks [--writes]] [--hour 20] [--state empty|fresh|moved|merged|loading|none] [--open ran|changes|early] [--words "…"] [--issue] [--name "Tide pool"] [--folded] [--scale 1|2]
//       [--pins all|none] [--pin hover|press|focus]
//   LUAR_LOOK=paper Luar --component-png pages check --debug-control
#if DEBUG
@MainActor
final class SampleWorld: PageWorld {
    /// 25 December 2026, 2:55 pm, as in the prototype.
    let now: Date = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 14, minute: 55))!
    var onChange: (() -> Void)?
    var day: SideData, state: String, hour = 14
    var usual: String? = "/demo/harbor"
    private(set) var said: [String] = []
    private(set) var started: [PageStart] = []
    var refuse: String?
    /// What Home calls them, and whether it asks.
    var name: String?, asksName = false
    func call(_ n: String?) { said.append("call " + (n ?? "nobody")); name = n; asksName = false; onChange?() }

    init(busy: Bool, state: String = "") {
        self.state = state
        day = SideSample.make(busy: busy, now: now)
        if state == "empty" || state == "fresh" { day.sessions = state == "empty" ? [] : day.sessions }
        if state == "fresh" { day.projects.append(SideProject(path: "/demo/tidepool", name: "Tidepool", drawing: "p-boat", pinned: false)) }
    }

    private func session(_ s: SideSession) -> PageSession {
        let f = s.face
        return PageSession(id: f.id, title: f.title, state: LanternState(rawValue: f.state.rawValue)!, wantsYou: f.wantsYou, unseen: s.unseen,
                           line: f.state == .working && f.subagents > 0 ? f.line + ", \(f.subagents) subagent\(Say.plural(f.subagents))" : f.line, project: s.projectName, age: f.age(now: now))
    }
    private static let urgency: [SessionFace.State: Int] = [.needs: 0, .stopped: 1, .working: 2, .done: 3, .seen: 3]

    func home() -> HomeFacts {
        var h = HomeFacts()
        h.hour = hour
        h.name = name; h.asksName = asksName
        h.wants = day.sessions.filter(\.face.wantsYou).count
        h.working = day.sessions.filter { $0.face.state == .working }.count
        let place = Dictionary(day.projects.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { a, _ in a })
        let list = day.sessions.enumerated().filter { !$0.element.face.wantsYou }
        h.recent = list.sorted { a, b in
            (Self.urgency[a.element.face.state] ?? 4, place[a.element.project] ?? 9, a.offset) < (Self.urgency[b.element.face.state] ?? 4, place[b.element.project] ?? 9, b.offset)
        }.prefix(3).map { session($0.element) }
        h.today = ProcessInfo.processInfo.environment["LUAR_HOME_TODAY"] ?? "7h 54m with Claude today"
        if state == "news" { h.news = (BringWords.news(BringSample.later, since: now.addingTimeInterval(-4 * 86_400), now), false) }
        h.usage = day.accounts.count > 4 ? "Studio and Nightly jobs run out early." : "Studio runs out 18 minutes before its reset."
        return h
    }

    // MARK: A project

    private func served(_ id: String, _ kind: Served.Kind, _ name: String, _ command: String, port: UInt16? = nil, hours: Double, mb: UInt64, by: Served.Starter, project: String, stopped: Bool = false) -> Served {
        Served(id: id, project: project, kind: kind, name: name, command: command, port: port, ports: port.map { [$0] } ?? [], address: port.map { "localhost:\($0)" }, startedAt: now.addingTimeInterval(-hours * 3600),
               memory: mb << 20, starter: by, tab: day.sessions.first?.face.id ?? UUID(), sessionName: "Queue uploads while offline", state: stopped ? .stopped(at: now.addingTimeInterval(-240), byItself: true) : .up, pid: 1, pidStart: 0)
    }
    private func past(_ title: String, _ days: Double, _ account: String, _ project: String, _ prompt: String) -> PastSession {
        PastSession(sessionId: title, account: account_(account).account, path: "/demo/" + title, cwd: project, modified: now.addingTimeInterval(-days * 86_400), startedAt: now.addingTimeInterval(-days * 86_400 - 2400), sizeBytes: 0, firstPrompt: prompt, title: title)
    }
    private func ran(_ minutes: Double, _ what: String, _ command: String, _ ok: Bool, _ took: Double) -> Ran {
        Ran(id: "\(minutes)\(command)", what: what, command: command, words: CommandWords.read(command), at: now.addingTimeInterval(-minutes * 60), took: took, result: ok ? .passed : .failed(1), source: .claude(session: "s", subagent: false), background: true, output: .none)
    }

    func facts(of p: String) -> ProjectFacts {
        let me = project(p)
        var f = ProjectFacts(path: p, name: me.name, drawing: me.drawing)
        f.pinned = day.projects.first { $0.path == p }?.pinned == true
        f.sessions = day.sessions.enumerated().filter { $0.element.project == p }.sorted { (Self.urgency[$0.element.face.state] ?? 4, $0.offset) < (Self.urgency[$1.element.face.state] ?? 4, $1.offset) }.map { session($0.element) }
        f.past = []
        switch me.name {
        case "Harbor":
            f.servers = [served("dev", .server, "Dev server", "npm run dev", port: 5173, hours: 5, mb: 84, by: .shell, project: p, stopped: state == "broken"), served("watch", .command, "Tests, watching", "npm test -- --watch", hours: 41 / 60, mb: 58, by: .claude, project: p)]
            f.strays = [served("stray", .stray, "Test browser", "chromium --headless, left by the calendar test", port: 9323, hours: 1, mb: 190, by: .claude, project: p)]
            f.past = [past("Let harbour masters move a booking", 2, "studio", p, "Harbour masters need to drag a booking to another berth."), past("Speed up the berth map", 4, "work", p, "The berth map takes two seconds to draw. Make it feel instant."),
                      past("Why do reminder emails arrive twice?", 8, "studio", p, "Some people get every reminder email twice. Why?"), past("Add tide times to the day view", 9, "work", p, "Show high and low tide in the day view."),
                      past("Move the photo picker to the new sheet", 15, "studio", p, "Use the new sheet component for the photo picker.")]
            f.ran = [ran(22, "Calendar test", "npm run test:e2e -- --grep \"berth calendar\"", false, 9), ran(34, "Searched the code", "rg \"send\\(\" src --files-with-matches", true, 0.1), ran(57, "Committed", "Read today from one clock", true, 0),
                     ran(195, "Build", "npm run build", true, 14), ran(353, "Dev server started", "npm run dev", true, 0)]
            f.changes = [.init(path: "src/uploads/queue.ts", added: 48, removed: 6), .init(path: "src/uploads/backoff.ts", added: 17, removed: 0), .init(path: "src/uploads/send.ts", added: 12, removed: 9), .init(path: "test/calendar.spec.ts", added: 9, removed: 4)]
        case "Ledger":
            f.servers = [served("dev", .server, "Dev server", "npm run dev", port: 5174, hours: 2, mb: 91, by: .claude, project: p), served("cmp", .command, "Comparing totals", "npm run compare-totals -- --before main", hours: 0.1, mb: 212, by: .claude, project: p)]
            f.past = [past("Round tax the same way everywhere", 3, "work", p, "Tax is rounded differently on the invoice and the statement."), past("Import last year’s clients", 8, "studio", p, "Import the clients from last year.")]
            f.ran = [ran(5, "Pull request opened", "#248 Export statements as CSV", true, 0), ran(6, "Tests", "npm test -- statements", true, 3), ran(43, "Tests", "npm test -- tax", true, 4)]
            f.changes = (1...6).map { .init(path: "src/file\($0).ts", added: 3, removed: 1) }
        case "Fieldnotes":
            f.past = [past("Make the entry list scroll smoothly", 2, "work", p, "Scrolling a year of entries stutters."), past("Record bird calls in the background", 5, "studio", p, "Keep recording when the screen locks.")]
            f.ran = [ran(18, "Build", "xcodebuild -scheme Fieldnotes build", false, 41), ran(24, "Build", "xcodebuild -scheme Fieldnotes build", false, 39), ran(223, "Read the history", "git log v2.3..HEAD --oneline", true, 0.1)]
            f.changes = (1...3).map { .init(path: "Sources/File\($0).swift", added: 3, removed: 1) }
        case let n where n.hasPrefix("Orchard"):
            f.past = [past("Find rows imported twice", 3, "work", p, "Some rows show up twice since Tuesday."), past("Draw how the data flows", 15, "studio", p, "Draw me how data gets from the import to the report.")]
        default: break
        }
        if ["fresh6", "all"].contains(state), me.name == "Harbor" {
            f.past = BringSample.past("Harbor") { self.account_($0).account }
            f.crests = Dictionary(accounts.map { ($0.account.id, $0.crest) }, uniquingKeysWith: { a, _ in a })
            f.hidden = Array(f.past![9...10]); f.past!.removeSubrange(9...10)
            if state == "fresh6" { f.fresh = Set(f.past!.prefix(6).map(\.sessionId)); f.since = now.addingTimeInterval(-4 * 86_400) }
        }
        f.hidden = (f.past ?? []).filter { away.contains($0.sessionId) } + f.hidden; f.past?.removeAll { away.contains($0.sessionId) }
        for i in (f.past ?? []).indices { if let n = named[f.past![i].sessionId] { f.past![i].title = n } }
        if state == "loading" { f.past = nil; f.ran = []; f.changes = [] }
        if state == "moved" { f.missing = true; f.ran = []; f.changes = [] }
        if state == "merged" { f.merged = [WorktreeInfo(path: "/demo/harbor-worktrees/work-photo-picker", repo: p, branch: "work/photo-picker", ours: true)] }
        f.asking = f.sessions.first(where: \.wantsYou)
        f.lamp = f.asking != nil || f.broken != nil ? .glowing : f.sessions.contains(where: \.working) ? .working : .plain
        return f
    }
    func watch(_ project: String?) { said.append("watch " + (project ?? "nothing")) }

    // MARK: Choices

    var projects: [PageProject] { state == "none" ? [] : day.projects.map { PageProject(path: $0.path, name: $0.name, drawing: $0.drawing) } }
    func project(_ path: String) -> PageProject { projects.first { $0.path == path } ?? PageProject(path: path, name: (path as NSString).lastPathComponent, drawing: "p-boat") }
    private func account_(_ id: String) -> PageAccount { accounts.first { $0.account.name.lowercased().hasPrefix(id) } ?? accounts[0] }
    var accounts: [PageAccount] {
        state == "noaccounts" ? [] : SideSample.make(busy: day.accounts.count > 4).accounts.enumerated().map { i, a in
            PageAccount(account: Account(index: i + 1, name: a.name, dir: URL(fileURLWithPath: "/demo/accounts/" + a.id), isPrimary: i == 0), crest: a.crest, used: a.used.map { CGFloat($0) } ?? AccountRing.unknown, standing: a.standing, words: a.words,
                        why: a.standing == .loggedOut || a.standing == .out ? a.words : nil)
        }
    }
    func account(for p: String) -> PageAccount? {
        guard !accounts.isEmpty else { return nil }
        return account_(["/demo/ledger": "studio", "/demo/fieldnotes": "personal", "/demo/postbox": "spare", "/demo/orchard": "studio"][p] ?? "work")
    }
    func remember(_ account: Account, for project: String) {}
    func branch(of project: String) -> String? { project == "/demo/postbox" ? "ops/new-domain" : "main" }
    func branchNote(of project: String) -> String? { nil }
    func canWorktree(_ project: String) -> Bool { true }
    func ideas(for p: String) -> [PageIdea] {
        switch p {
        case "/demo/harbor": return [.init(icon: "p-bug", text: "Fix whatever makes the calendar test fail"), .init(icon: "p-chat", text: "Explain how a berth booking is saved"), .init(icon: "p-tools", text: "Remove code nothing uses any more")]
        case "/demo/ledger": return [.init(icon: "p-heart", text: "Review pull request #248 before I merge it"), .init(icon: "p-bug", text: "Round tax the same way on every page"), .init(icon: "p-book", text: "Write a help page about exports")]
        default: return PageIdeas.make(name: p, changes: 0, broken: nil, pr: nil, fresh: true)
        }
    }

    // MARK: Deeds, only written down

    func start(_ s: PageStart, done: @escaping (String?) -> Void) { if refuse == nil { started.append(s) }; done(refuse) }
    func open(_ session: UUID) { said.append("open \(session)") }
    func open(_ o: OutsideSession) { said.append("outside \(o.sessionId)") }
    func resume(_ p: PastSession) { said.append("resume " + p.sessionId) }
    private var away: [String] = [], named: [String: String] = [:]
    func hide(_ p: PastSession, _ on: Bool) { if on { away.insert(p.sessionId, at: 0) } else { away.removeAll { $0 == p.sessionId } }; said.append((on ? "hide " : "unhide ") + p.sessionId) }
    func rename(_ p: PastSession, _ name: String) { named[p.sessionId] = name.isEmpty ? nil : name; said.append("rename \(p.sessionId) \(name)") }
    func left(_ project: String) { said.append("left " + project) }
    func pin(_ p: PastSession, in project: String) { said.append("pin " + p.sessionId) }
    func pin(project: String, _ on: Bool) {
        if let i = day.projects.firstIndex(where: { $0.path == project }) { day.projects[i].pinned = on }
        said.append((on ? "pin project " : "unpin project ") + project)
        onChange?()
    }
    func rename(project: String, _ name: String) {
        if let i = day.projects.firstIndex(where: { $0.path == project }) { day.projects[i].name = name.isEmpty ? ProjectNames.folder(project) : name }
        said.append("rename project \(project) \(name)")
        onChange?()
    }
    func shell(in project: String) { said.append("shell " + project) }
    func stop(_ s: Served, done: @escaping (String?) -> Void) { said.append("stop " + s.id); done(nil) }
    func restart(_ s: Served, done: @escaping (String?) -> Void) { said.append("restart " + s.id); done(nil) }
    func dismiss(_ s: Served) { said.append("dismiss " + s.id) }
    func output(of s: Served) -> [String]? { ["VITE v7.2.0  ready in 412 ms", "", "Local:   http://localhost:5173/", "2:23 pm  hmr update /src/uploads/UploadTray.tsx", "2:36 pm  page reload src/uploads/queue.ts"] }
    func show(change: PageChange, of project: String, from: NSView) -> Bool { said.append("change " + change.path); return false }
    func difference(_ c: PageChange, of project: String, done: @escaping ([(text: String, kind: MCodeBlock.Kind)]) -> Void) {
        done([(" export function wait(tries: number) {", .plain), ("-  return 1000", .removed), ("+  return Math.min(60_000, 1000 * 2 ** tries)", .added), (" }", .plain)])
    }
    func locate(_ project: String) { said.append("locate " + project) }
    func sheet(_ id: String, from: NSView) { said.append("sheet " + id) }
}

@MainActor
enum PagesPreview {
    static func run(to path: String, _ args: [String]) -> Never {
        guard Look.paper, MainWindowController.isTestInstance else { print("needs LUAR_LOOK=paper and --debug-control"); exit(2) }
        if path == "check" { PagesChecks.run() }
        if path == "live" { PagesLive.run() }
        func value(_ f: String) -> String? { args.firstIndex(of: f).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        let dark = !args.contains("--light"), busy = args.contains("--busy"), show = value("--show") ?? "home", state = value("--state") ?? "", z = SidePreview.size(NSSize(width: 1440, height: 900))
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        DT.registerFonts()
        MMotion.enabled = false
        MOverlayPaint.forceDraw = true
        let world = SampleWorld(busy: busy, state: state)
        world.name = value("--you"); world.asksName = args.contains("--asks"); world.hour = value("--hour").flatMap(Int.init) ?? 14
        You.madeUp = "Mira Vale"
        let w = Off(contentRect: NSRect(x: -5000, y: -5000, width: z.width, height: z.height), styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = app.appearance
        let bar = SideColumn(frame: .zero), f = SheetFrame(sidebar: bar, stage: TerminalStage(emptyView: NSView()), panel: NSView())
        f.state.isPage = true
        f.state.folded = args.contains("--folded")
        f.onRoom = { _, _ in bar.fold(f.isFolded, animated: false) }
        w.contentView = f
        f.frame = NSRect(origin: .zero, size: z)
        SidePreview.pin(&world.day, value("--pins"))
        var d = world.day
        d.selected = nil
        let project = "/demo/" + (value("--project") ?? (state == "fresh" ? "tidepool" : "harbor"))
        if show == "project" { d.page = project }
        bar.show(d)
        bar.fold(f.isFolded, animated: false)
        let page = Pages.make(show == "project" ? .project(project) : .home(project: nil), world)
        f.setPage(page.view)
        w.orderBack(nil)
        page.setVisible(true)
        f.layoutSubtreeIfNeeded()
        _ = page.focusFirst()
        if args.contains("--writes") { (page as? HomePage)?.parts.hello.write() }
        if let t = value("--words") { ((page as? HomePage)?.box ?? (page as? ProjectPage)?.box)?.box.words = t }
        if args.contains("--issue") { ((page as? HomePage)?.box ?? (page as? ProjectPage)?.box)?.box.issue = (212, "Berth calendar shows the wrong day in June") }
        if let o = value("--open"), let p = page as? ProjectPage { p.openForPicture(o) }
        if let how = value("--pin"), let b = (page as? ProjectPage)?.pin {
            switch how { case "hover": b.isHovered = true; case "press": b.isHovered = true; b.isPressed = true; default: b.forceFocusRing = true }
        }
        if show == "new" {
            let s = NewProjectPage(world: world, name: value("--name") ?? "", locations: [NSHomeDirectory() + "/Code"])
            if let t = value("--words") { s.box.words = t }
            MSheet.present(SheetBox(content: s) { _ in s.preferredHeight }, in: w, width: NewProjectPage.width, name: "New project")
            s.focus()
        }
        wait(0.6)
        f.layoutSubtreeIfNeeded()
        (page as? ProjectPage)?.column.again()
        f.display()
        let k = value("--scale").flatMap(Double.init) ?? 1
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(z.width * k), pixelsHigh: Int(z.height * k), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
        rep.size = z
        f.cacheDisplay(in: f.bounds, to: rep)
        let ok = (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
        exit(ok ? 0 : 1)
    }
    /// Off screen, and as if it had the keyboard.
    final class Off: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
        override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
    }
}
#endif
