import AppKit

#if DEBUG
/// The pages in the app's own window, off screen, with made-up folders and a stand-in for Claude that draws its input box
/// and writes down what is sent to it: what starts, what is sent and what waits, a real server stopped and started again.
///
///   LUAR_LOOK=paper LUAR_SUPPORT_DIR=<scratch> Luar --component-png pages live --debug-control
@MainActor
enum PagesLive {
    /// Draws "❯ " between two rules like Claude Code, takes what is typed and pasted, and notes it down on Return.
    private static let standIn = """
    import os, sys, tty, time
    out = os.environ["LUAR_SENT"]
    tty.setraw(0)
    rule = "\\u2500" * 40
    text = ""
    def draw():
        lines = (text.replace("\\r", "\\n") or "").split("\\n")
        body = "\\u276f " + "\\r\\n  ".join(lines)
        sys.stdout.write("\\x1b[2J\\x1b[H" + rule + "\\r\\n" + body + "\\r\\n" + rule + "\\x1b[%d;%dH" % (1 + len(lines), 3 + len(lines[-1])))
        sys.stdout.flush()
    time.sleep(0.4)
    draw()
    while True:
        b = os.read(0, 65536).decode("utf-8", "ignore")
        if b == "\\r":
            open(out, "a").write("SENT " + os.getcwd() + " " + text.replace("\\n", "|") + "\\n"); text = ""
        elif b.startswith("\\x1b"): continue
        else: text += b.replace("\\r", "\\n")
        open(out + ".box", "w").write(text)
        draw()
    """

    static func run() -> Never {
        guard Look.paper, MainWindowController.isTestInstance, !AppCopy.isInstalled else { print("needs LUAR_LOOK=paper and --debug-control"); exit(2) }
        var failed = 0, n = 0
        func check(_ what: String, _ ok: Bool, _ got: Any = "") { n += 1; if !ok { failed += 1; print("FAIL \(what): \(got)") } }
        func wait(_ s: Double, _ done: () -> Bool = { false }) { let end = Date().addingTimeInterval(s); while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .aqua)
        DT.registerFonts()
        let before = Set(UserDefaults.standard.dictionaryRepresentation().keys)
        MMotion.movesOffscreen = true
        MOverlayPaint.forceDraw = false
        let base = TurnChanges.normalize(NSTemporaryDirectory() + "luar-pages-live-\(getpid())"), fm = FileManager.default, sent = base + "/sent.txt"
        try? fm.createDirectory(atPath: base + "/harbor", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: base + "/account", withIntermediateDirectories: true)
        try? standIn.write(toFile: base + "/claude.py", atomically: true, encoding: .utf8)
        try? "hello\n".write(toFile: base + "/harbor/readme.md", atomically: true, encoding: .utf8)
        let harbor = base + "/harbor"
        for a in [["init", "-q", "-b", "main"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "first"]] { _ = Git.run(a, in: harbor) }
        PtyHost.claudeCommandOverride = "LUAR_SENT='\(sent)' /usr/bin/python3 '\(base)/claude.py'"
        let wc = MainWindowController.shared
        func leave() -> Never {
            for t in wc.tabs.tabs + wc.tabs.parked where t.core.isRunning { t.core.terminate() }
            wait(0.6)
            try? fm.removeItem(atPath: base)
            for k in Set(UserDefaults.standard.dictionaryRepresentation().keys).subtracting(before) where !k.hasPrefix("NS") && !k.hasPrefix("Apple") { UserDefaults.standard.removeObject(forKey: k) }
            print(failed == 0 ? "pages live: all \(n) checks passed" : "pages live: \(failed) of \(n) failed")
            exit(failed == 0 ? 0 : 1)
        }
        guard let w = wc.window as? LuarWindow, let desk = wc.desk else { print("no window"); exit(1) }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -4000, y: -4000, width: 1440, height: 900), display: false)
        wc.isOpen = true
        w.orderBack(nil)
        desk.shown(true)
        Pages.install()
        wc.sync()
        wait(0.4)
        check("with nothing open there is Home", desk.page is HomePage)
        check("and its box has the keyboard", (w.firstResponder as? NSView).map { v in (desk.page as? HomePage).map { v === $0.box.box.text } ?? false } ?? false, w.firstResponder ?? "none")

        let world = Pages.world(wc), who = Account(index: 1, name: "live", dir: URL(fileURLWithPath: base + "/account"), isPrimary: false)
        func log() -> String { (try? String(contentsOfFile: sent, encoding: .utf8)) ?? "" }
        func box() -> String { (try? String(contentsOfFile: sent + ".box", encoding: .utf8)) ?? "" }
        var why: String?
        world.start(PageStart(project: harbor, account: who, words: "Say hello\nand then stop")) { why = $0 }
        wait(12) { log().contains("SENT") }
        check("your words are sent, once, as you wrote them", log() == "SENT \(harbor) Say hello|and then stop\n", log() + (why ?? ""))
        check("the session has the sheet", desk.page == nil && wc.tabs.selected?.cwd == harbor)
        wait(1)
        check("and only once", log().components(separatedBy: "SENT").count == 2, log())

        let ref = IssueRef(owner: "example", repo: "harbor", number: 212)
        world.start(PageStart(project: harbor, account: who, issue: (ref, GitHubIssue(ref: ref, title: "Wrong day", body: "In June.", labels: [], comments: [])))) { why = $0 }
        wait(12) { box().contains("In June.") }
        wait(2)
        check("an issue stands in the box and waits", box().contains("#212") && box().contains("In June.") && log().components(separatedBy: "SENT").count == 2, box())

        world.start(PageStart(project: harbor, account: who, words: "Elsewhere", worktree: true, branch: "try/this")) { why = $0 }
        wait(15) { log().contains("Elsewhere") }
        check("a worktree on the branch you named", log().contains("SENT \(base)/harbor-worktrees/try-this Elsewhere"), log() + (why ?? ""))
        check("grouped with its project", wc.sessions.snapshot.live.allSatisfy { $0.projectKey == harbor }, wc.sessions.snapshot.live.map(\.projectKey))

        // The project's page
        try? "more\n".write(toFile: harbor + "/readme.md", atomically: true, encoding: .utf8)
        Commands.hooks.project?(harbor); wait(0.8)
        guard let page = desk.page as? ProjectPage else { check("the project has a page", false, desk.page ?? "none"); leave() }
        func find(_ v: NSView, _ name: String) -> NSView? { (v as? MIconButton)?.accessibilityText == name ? v : v.subviews.lazy.compactMap { find($0, name) }.first }
        let more = find(page.view, "More").map { $0.convert($0.bounds, to: page.view) } ?? .zero, sheet = page.view.convert(page.column.sheet.bounds, from: page.column.sheet)
        check("its buttons stand on the unfold button's line", more.midY == StageCorner.rect.midY && sheet.minY == 0, "\(more) \(sheet)")
        check("its three sessions", page.facts.sessions.count == 3, page.facts.sessions.map(\.title))
        wait(5) { !page.facts.changes.isEmpty }
        check("what isn't committed", page.facts.changes == [PageChange(path: "readme.md", added: 1, removed: 1)] && world.branch(of: harbor) == "main", page.facts.changes)
        check("Back goes to the session", Commands.facts(.init()).back != nil)

        // A server in one of our own shells
        let port = 40_000 + Int(getpid()) % 9000
        wc.startShell(in: harbor); wait(8) { wc.tabs.selected?.core.shellPid ?? 0 > 0 }; wait(1.5)
        let shell = wc.tabs.selected!
        shell.core.send("/usr/bin/python3 -m http.server \(port) --bind 127.0.0.1\r")
        wait(3)
        Commands.hooks.project?(harbor)
        DataSpine.shared?.servers.lookForStart()
        func server() -> Served? { world.facts(of: harbor).servers.first { $0.port == UInt16(port) } }
        wait(20) { server()?.isUp == true }
        if let s = server(), s.canRestart {
            check("a server and its address", s.address == "localhost:\(port)", s.address ?? "")
            let pid = s.pid
            var said: String?? = nil
            world.restart(s) { said = $0 }
            wait(20) { said != nil }
            wait(20) { server().map { $0.isUp && $0.pid != pid } ?? false }
            check("Restart: the same command, a new process", said == .some(nil) && server()?.pid != pid && server()?.isUp == true, "\(String(describing: said)) \(String(describing: server()?.state))")
            if let now = server() { said = nil; world.stop(now) { said = $0 }; wait(15) { server() == nil } }
            check("Stop: gone, and not remembered as broken", server() == nil && world.facts(of: harbor).broken == nil, server()?.state ?? "")
        } else { check("a server of ours is found, and can be restarted", false, shell.core.commandBlocks.map(\.command)) }

        Commands.run(.back); wait(0.5)
        check("Back", desk.page == nil && wc.tabs.selectedID != nil)

        // A project that is only pinned: unpinned it goes under Projects, and stays
        let kiln = base + "/kiln"
        try? fm.createDirectory(atPath: kiln, withIntermediateDirectories: true)
        func there() -> SideProject? { desk.sidebar.data.projects.first { $0.path == kiln } }
        desk.sidebar.pointer(true)
        PinnedProjects.byHand(kiln, true, wc)
        check("pinned: there at once, with the pointer on the list", there()?.pinned == true && desk.sidebar.list.rows[SideList.project(kiln)] != nil)
        PinnedProjects.byHand(kiln, false, wc)
        check("unpinned: under Projects", there()?.pinned == false && desk.sidebar.list.rows[SideList.project(kiln)] != nil)
        check("and it can be removed", Commands.facts(.init(project: kiln)).project?.removable == true)
        BringIn.remove(kiln, wc); wait(0.2)
        check("then it is gone", there() == nil)
        PinnedProjects.byHand(kiln, true, wc)
        try? fm.removeItem(atPath: kiln)
        PinnedProjects.refreshExistence(); wait(3) { there()?.missing == true }
        PinnedProjects.byHand(kiln, false, wc)
        check("one whose folder is gone stands under Projects when it is unpinned, and says so", there()?.missing == true && there()?.pinned == false && !EarlierBook.shared.holds(kiln))
        check("and that one can be removed", Commands.facts(.init(project: kiln)).project?.removable == true)
        BringIn.remove(kiln, wc); wait(0.2)
        check("which takes it away", there() == nil)
        desk.sidebar.pointer(false)
        leave()
    }
}
#endif
