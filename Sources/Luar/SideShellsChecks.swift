import AppKit

#if DEBUG
/// Shells in the sidebar: what a line is called and where it stands, and then real shells in the app's own window, off screen.
///
///   LUAR_LOOK=paper LUAR_SUPPORT_DIR=<scratch> Luar --component-png side shells --debug-control
@MainActor
enum SideShellsChecks {
    static func run() -> Never {
        guard Look.paper, MainWindowController.isTestInstance, !AppCopy.isInstalled else { print("needs LUAR_LOOK=paper and --debug-control"); exit(2) }
        var failed = 0, n = 0
        func check(_ what: String, _ ok: Bool, _ got: Any = "") { n += 1; if !ok { failed += 1; print("FAIL \(what): \(got)") } }
        func wait(_ s: Double, _ done: () -> Bool = { false }) { let end = Date().addingTimeInterval(s); while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }

        // What a command is called
        for (all, short) in [("npm run dev", "npm run dev"), ("cd web && npm run dev", "npm run dev"), ("cd \"my app\"; cd web; make", "make"), ("TOKEN=abc npm start", "npm start"), ("A='one two' B=3 ./run.sh --fast", "run.sh --fast"),
                             ("/usr/bin/python3 -m http.server 80", "python3 -m http.server 80"), ("make test\n  all", "make test   all"), ("a=1", ""), ("\"/My Apps/tool\" x", "\"/My Apps/tool\" x"), ("ls /tmp", "ls /tmp"), ("K=\"open", "")] {
            check("“\(all)”", ShellWords.short(all) == short, ShellWords.short(all))
        }
        let now = Date()
        func ran(_ command: String, _ from: Double, _ to: Double? = nil, _ code: Int32? = 0) -> CommandBlock {
            CommandBlock(id: 1, command: command, cwd: nil, promptRow: 0, outputStartRow: 1, endRow: nil, exitCode: to == nil ? nil : code, startedAt: now.addingTimeInterval(-from), finishedAt: to.map { now.addingTimeInterval(-$0) })
        }
        func line(_ f: ShellWords.Facts) -> SideShell { ShellWords.line(UUID(), project: "/p", f, now: now) }
        check("nothing runs", line(.init()).name == "Shell" && line(.init(number: 2)).name == "Shell 2" && line(.init(folder: "web")).name == "Shell in web")
        check("not in its first second", line(.init(last: ran("npm run dev", 0.5))).name == "Shell")
        check("then it is what runs", line(.init(last: ran("cd web && npm run dev", 5))).name == "npm run dev" && line(.init(last: ran("cd web && npm run dev", 5))).command == "cd web && npm run dev" && line(.init(last: ran("make", 5))).runs)
        check("over and seen: a shell again", line(.init(last: ran("make", 9, 2))).name == "Shell")
        check("over and not seen: still that", line(.init(last: ran("make", 9, 2), news: true)).name == "make" && !line(.init(last: ran("make", 9, 2), news: true)).failed)
        check("it failed", line(.init(last: ran("make", 9, 2, 2), news: true)).end == "Failed" && line(.init(last: ran("make", 9, 2, 130), news: true)).end == "")
        check("its own name wins", line(.init(given: "Logs", last: ran("make", 9))).name == "Logs" && line(.init(given: "Logs", last: ran("make", 9))).runs)
        check("ended", line(.init(last: ran("make", 9), ended: true)).end == "Ended" && line(.init(last: ran("make", 9), ended: true)).name == "Shell")
        check("a title only where no command is told, and none that only says where it is", line(.init(title: "htop")).name == "htop" && ["zsh", "ada@mac: ~/Code", "~/Code", "/tmp"].allSatisfy { line(.init(title: $0)).name == "Shell" })
        check("said in words", SideShell(id: UUID(), project: "", name: "make", news: true, failed: true).spoken == "make. Shell. Failed. New since you looked.", SideShell(id: UUID(), project: "", name: "make", news: true, failed: true).spoken)
        // Whose it is
        let known: Set = ["/c/harbor", "/c/orchard", "/c/harbor/web"]
        check("a known project's folder", ShellWords.home(cwd: "/c/orchard", opened: "/c/harbor", known: known) == "/c/orchard")
        check("inside one: the nearest around it", ShellWords.home(cwd: "/c/harbor/web/src", opened: "/x", known: known) == "/c/harbor/web" && ShellWords.home(cwd: "/c/harbor/src", opened: "/x", known: known) == "/c/harbor")
        check("anywhere else: where it was opened", ShellWords.home(cwd: "/tmp", opened: "/c/harbor", known: known) == "/c/harbor" && ShellWords.home(cwd: "/tmp", opened: "/x", known: known) == "/x")
        // Numbers
        var numbers = ShellNumbers()
        let ids = (0..<3).map { _ in UUID() }
        check("one needs no number", numbers.take([(ids[0], "/p")]) == [ids[0]: 1])
        check("each has its own", numbers.take(ids.map { ($0, "/p") }) == [ids[0]: 1, ids[1]: 2, ids[2]: 3])
        check("and keeps it when another is closed", numbers.take([(ids[1], "/p"), (ids[2], "/p")]) == [ids[1]: 2, ids[2]: 3])
        check("the last one needs none again", numbers.take([(ids[2], "/p")]) == [ids[2]: 1])

        // The list
        var day = SideSample.make(busy: false)
        SidePreview.shells(&day, "many")
        let list = SideList.entries(day, .projects), harbor0 = list.filter { ($0.session?.project ?? $0.shell?.project) == "/demo/harbor" }
        check("after the sessions of their project", harbor0.map { $0.shell == nil } == [true, true, false, false, false, false])
        check("the string goes on to the last shell", harbor0.map { e in switch e.kind { case .session(_, let more, _), .shell(_, let more): more; default: false } } == [true, true, true, true, true, false])
        check("none in the inbox", !SideList.entries(day, .inbox).contains { $0.shell != nil })
        check("none on the rail", zip(list, SideList.places(list, .init(), folded: true).places).allSatisfy { $0.shell == nil || $1 == nil })
        func holds(_ p: String) -> SideEntry.Holds? { SideList.entries(day, .projects, shut: ["/demo/orchard", "/demo/ledger", "/demo/harbor"]).lazy.compactMap { if case .project(let q, _, let h) = $0.kind, q.path == p { return h }; return nil }.first }
        check("a shut project says what is in it, the sessions first", holds("/demo/orchard") == .quiet && holds("/demo/ledger") == .working && holds("/demo/harbor") == .wants)
        day.sessions = []
        check("and that a shell is busy when nothing else is", holds("/demo/ledger") == .shell)

        // Real ones, as somebody has them whose login shell is bash: the shell is zsh all the same, and says what runs in it.
        setenv("LUAR_LOGIN_SHELL", "/bin/bash", 0)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        DT.registerFonts()
        MMotion.movesOffscreen = true
        MOverlayPaint.forceDraw = false
        let base = TurnChanges.normalize(NSTemporaryDirectory() + "luar-shells-\(getpid())"), fm = FileManager.default, before = Set(UserDefaults.standard.dictionaryRepresentation().keys)
        for n in ["harbor/web", "orchard", "account", "elsewhere"] { try? fm.createDirectory(atPath: base + "/" + n, withIntermediateDirectories: true) }
        PtyHost.claudeCommandOverride = "stty raw -echo; cat -v"
        let wc = MainWindowController.shared
        func leave() -> Never {
            for t in wc.tabs.tabs + wc.tabs.parked where t.core.isRunning { t.core.terminate() }
            wait(0.5)
            try? fm.removeItem(atPath: base)
            for k in Set(UserDefaults.standard.dictionaryRepresentation().keys).subtracting(before) where !k.hasPrefix("NS") && !k.hasPrefix("Apple") { UserDefaults.standard.removeObject(forKey: k) }
            print(failed == 0 ? "shells: all \(n) checks passed" : "shells: \(failed) of \(n) failed")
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
        let bar = desk.sidebar, harbor = base + "/harbor", orchard = base + "/orchard"
        let account = Account(index: 1, name: "live", dir: URL(fileURLWithPath: base + "/account"), isPrimary: false)
        func claude(_ p: String) -> UUID {
            let id = wc.openTab(Launch(kind: .claude(resume: nil), cwd: p, configDir: account.dir.path), account: account)
            wc.select(id); wait(8) { wc.tabs.tab(id)?.core.shellPid ?? 0 > 0 }
            return id
        }
        func shell(_ p: String) -> UUID {
            wc.startShell(in: p); wait(8) { wc.tabs.selected?.isClaude == false && wc.tabs.selected?.core.shellPid ?? 0 > 0 }
            let id = wc.tabs.selectedID!
            wait(4) { bar.steps.contains(id) }; wait(1.2)
            return id
        }
        func say(_ id: UUID) -> SideShell? { bar.data.shells.first { $0.id == id } }
        func row(_ id: UUID) -> SideShellRow? { bar.list.rows[SideList.session(id)] as? SideShellRow }
        func send(_ id: UUID, _ s: String) { wc.tabs.tab(id)?.core.send(s + "\r") }
        var lit: [SideRow] { bar.list.rows.values.compactMap { $0 as? SideRow }.filter(\.isSelected) }

        let a = claude(harbor), c = claude(orchard), s = shell(harbor)
        check("a line under its project, named Shell", say(s)?.name == "Shell" && say(s)?.project == harbor && row(s)?.title == "Shell", say(s) ?? "none")
        check("it is the one that is lit", lit.count == 1 && lit.first === row(s), lit.map(\.title))
        check("no number changes, and the arrows stop at it", bar.order.count == 2 && Set(bar.steps) == [a, c, s] && !bar.order.contains(s), bar.steps.count)
        let count = DataSpine.shared?.wantsYou ?? -1
        check("it is in no count", bar.data.wantsYou == count)

        send(s, "sleep 0.3"); var names = Set<String>()
        wait(1.6) { names.insert(row(s)?.title ?? "none"); return false }
        check("a short command never shows", names == ["Shell"], names)
        send(s, "sleep 4"); wait(3) { say(s)?.runs == true }
        check("a long one is its name", row(s)?.title == "sleep 4" && row(s)?.titleWeight == .regular, row(s)?.title ?? "none")
        wc.select(a); wait(6) { say(s)?.news == true }
        check("it ended while nobody looked: strong, and still called that", say(s)?.name == "sleep 4" && say(s)?.runs == false && row(s)?.titleWeight == .semibold, say(s) ?? "none")
        check("still in no count", DataSpine.shared?.wantsYou == count && bar.data.wantsYou == count)
        wc.select(s); wait(2) { say(s)?.news == false }
        check("looked at: a shell again", say(s)?.name == "Shell" && row(s)?.titleWeight == .regular, say(s) ?? "none")
        let again = wc.tabs.tab(s)?.core.lastCommand
        check("and it can be run again", again?.command == "sleep 4" && again.map { wc.tabs.tab(s)?.core.rerun($0) == true } == true, again?.command ?? "none")
        wait(3) { say(s)?.runs == true }; wait(6) { say(s)?.runs == false }
        send(s, "sleep 1.2; false"); wait(0.6); wc.select(a); wait(4) { say(s)?.news == true }
        check("one that went wrong says so", say(s)?.end == "Failed", say(s) ?? "none")
        wc.select(s); wait(0.4)

        // No news
        wc.select(a); wait(1.2)
        w.setFrame(NSRect(x: -4000, y: -4000, width: 1240, height: 760), display: true); wait(2.5)
        w.setFrame(NSRect(x: -4000, y: -4000, width: 1440, height: 900), display: true); wait(1.5)
        check("another size is no news", say(s)?.news == false, say(s) ?? "none")
        wc.select(s); send(s, "for i in 1 2 3 4 5 6 7 8 9 10 11 12; do echo $i; sleep 0.5; done"); wait(1.4); wc.select(a); wait(3) { say(s)?.news == true }
        check("what a command prints meanwhile is", say(s)?.news == true && say(s)?.runs == true, say(s) ?? "none")
        wc.select(s); wait(6) { say(s)?.runs == false }

        // Where it is
        let t = shell(harbor)
        check("two are told apart", say(s)?.name == "Shell" && say(t)?.name == "Shell 2", [say(s)?.name, say(t)?.name])
        send(t, "cd web"); wait(3) { say(t)?.name != "Shell 2" }
        check("by their folder too", say(t)?.name == "Shell 2 in web" && say(t)?.project == harbor, say(t) ?? "none")
        send(t, "cd '\(base)/elsewhere'"); wait(3) { say(t)?.name == "Shell 2 in elsewhere" }
        check("a folder that is no project makes none", say(t)?.project == harbor && !bar.data.projects.contains { $0.path.hasSuffix("elsewhere") }, bar.data.projects.map(\.path))
        send(t, "cd '\(orchard)'"); wait(3) { say(t)?.project == orchard }
        check("in another project's folder it stands there, and the page says the same", say(t)?.project == orchard && say(t)?.name == "Shell" && DataSpine.shared?.faces(in: orchard).contains { $0.id == t } == true, say(t) ?? "none")

        // Named, beside a session, on the rail
        bar.onRenamed?(t, "Logs"); wait(1) { say(t)?.name == "Logs" }
        check("a name of its own", row(t)?.title == "Logs", say(t) ?? "none")
        check("the field in its row", bar.rename(t) && row(t)?.isNamed == true)
        w.makeFirstResponder(bar.list); wait(0.4)
        check("left as it was, it keeps it", say(t)?.name == "Logs")
        wc.select(a); wc.stage.split(with: t, side: .right, of: a); wc.gridChanged(); wait(0.5)
        check("beside a session: one row is lit", wc.stage.panes.count == 2 && lit.count == 1, lit.map(\.title))
        wc.select(t); wait(0.3)
        check("and it goes along", lit.count == 1 && lit.first === row(t), lit.map(\.title))
        wc.setSidebarOpen(false); wait(0.6)
        check("on the rail its project is lit, and it has no cell", lit.map(\.key) == [SideList.project(orchard)] && row(t)?.isHidden == true, lit.map(\.key))
        wc.setSidebarOpen(true); wait(0.6)
        check("and back", lit.first === row(t) && lit.count == 1 && row(t)?.isHidden == false, lit.map(\.key))
        bar.toggle(orchard); wait(0.3); wc.select(a); wait(0.3)
        check("a project that is shut hides it", row(t) == nil && !bar.steps.contains(t))
        wc.select(t); wait(0.4)
        check("and opens for it", row(t)?.isSelected == true)

        check("its menu: another shell here, a name, and closing it", Set([.newShell, .rename, .splitRight, .close]).isSubset(of: Set(Commands.forSession(t).compactMap { $0.row?.id })), Commands.forSession(t).compactMap { $0.row?.id.rawValue })
        Commands.run(.newShell, on: .init(session: t)); wait(6) { bar.data.shells.count == 3 }; wait(0.6)
        check("it opens in the folder that shell is in", wc.tabs.selected?.launch.cwd == orchard && wc.tabs.selectedID.flatMap { say($0) }?.name == "Shell 2", wc.tabs.selected?.launch.cwd ?? "none")
        if let new = wc.tabs.selectedID, new != t { wc.requestClose(new, from: nil); wait(1.5) { say(new) == nil } }

        // The end
        send(t, "exit"); wait(3) { say(t)?.ended == true }
        check("ended by itself, it stays and says so", say(t)?.end == "Ended" && row(t) != nil, say(t) ?? "none")
        wc.requestClose(t, from: nil); wait(1.5) { say(t) == nil }
        check("closed, it is gone", row(t) == nil && say(t) == nil)
        leave()
    }
}
#endif
