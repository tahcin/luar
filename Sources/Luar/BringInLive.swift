import AppKit
#if DEBUG
/// The whole path in the real window, off screen, on a made-up home folder: found, brought in, undone, brought in again,
/// gone on with, hidden, moved, and one that runs in another terminal. `cat` stands in for Claude. The real home is not read.
///   CFFIXED_USER_HOME=<scratch>/home MOCHI_LOOK=akari MOCHI_SUPPORT_DIR=<scratch>/support … bring live --debug-control
@MainActor enum BringLive {
    static func run(_ args: [String]) -> Never {
        let home = NSHomeDirectory(), fm = FileManager.default
        guard let pw = getpwuid(getuid()), home != String(cString: pw.pointee.pw_dir), ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else { print("needs a made-up home: CFFIXED_USER_HOME"); exit(2) }
        func wait(_ s: Double, _ done: () -> Bool = { false }) { BringPreview.wait(s, done) }
        func check(_ what: String, _ ok: Bool, _ got: Any = "") { BringChecks.check(what, ok, got) }
        func json(_ o: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]), as: UTF8.self) }
        let iso = ISO8601DateFormatter()
        func session(_ id: String, _ folder: String, _ words: String, days: Double) {
            let cwd = home + "/" + folder, dir = home + "/.claude/projects/" + ProjectPaths.encode(cwd), at = iso.string(from: Date().addingTimeInterval(-days * 86_400))
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let l = [json(["type": "user", "cwd": cwd, "sessionId": id, "entrypoint": "cli", "timestamp": at, "message": ["role": "user", "content": words]]),
                     json(["type": "assistant", "cwd": cwd, "sessionId": id, "timestamp": at, "message": ["role": "assistant", "content": [["type": "text", "text": "Done."]]]])]
            try? (l.joined(separator: "\n") + "\n").write(toFile: dir + "/\(id).jsonl", atomically: false, encoding: .utf8)
        }
        for f in ["Code/harbor", "Code/ledger", "Code/kiln"] { try? fm.createDirectory(atPath: home + "/" + f, withIntermediateDirectories: true) }
        for i in 0..<12 { session("harbor-\(i)", "Code/harbor", "mend part \(i) of the harbour", days: Double(i) * 2) }
        for i in 0..<4 { session("ledger-\(i)", "Code/ledger", "count column \(i)", days: Double(i) + 1) }
        for i in 0..<3 { session("moved-\(i)", "Code/moved", "paint wall \(i)", days: Double(i) + 2) }
        session("once", "Code/once", "try this", days: 3)

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        DT.registerFonts()
        MOverlayPaint.forceDraw = false
        PtyHost.claudeCommandOverride = "stty raw -echo; cat -v"
        EarlierBook.shared.change { $0 = .init() }
        Pages.install()
        let wc = MainWindowController.shared
        guard let w = wc.window as? MochiWindow, let akari = wc.akari else { print("no window"); exit(1) }
        func leave() -> Never {
            for t in wc.tabs.tabs + wc.tabs.parked where t.core.isRunning { t.core.terminate() }
            wait(0.5)
            print(BringChecks.failed == 0 ? "bring live: \(BringChecks.n) checks, all right" : "bring live: \(BringChecks.failed) of \(BringChecks.n) FAILED")
            exit(BringChecks.failed == 0 ? 0 : 1)
        }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -4000, y: -4000, width: 1280, height: 800), display: false)
        wc.isOpen = true
        w.orderBack(nil)
        akari.shown(true)
        akari.wirePages()
        Commands.hooks.home?(nil)
        BringIn.begin(wc)
        wait(8) { BringIn.isReady }
        check("read at launch, before anybody asks", BringIn.isReady && EarlierIndex.shared.sessions.count == 20, EarlierIndex.shared.sessions.count)
        wait(0.3)
        check("the empty sidebar offers it", akari.sidebar.data.hasOld)

        // Bring in
        Commands.run(.bringIn); wait(0.5)
        guard let page = (wc.openSheet?.keep as? BringInSheet)?.page else { check("the sheet opens", false); leave() }
        check("it opens finished", page.kind == .many && page.pick.total == 20, (page.kind, page.pick.total))
        check("ticked: what is there and was used", Set(page.pick.chosen.map(\.name)) == ["harbor", "ledger"], page.pick.chosen.map(\.name))
        // ticked as VoiceOver does it: the row says it is a check box, so a press on it ticks
        var projects: [BringProjectRow] = []; HoverWalk.all(BringProjectRow.self, in: page, &projects)
        let moved = projects.first { $0.id == home + "/Code/moved" }
        _ = moved?.accessibilityPerformPress(); wait(0.1)
        check("an accessibility press ticks a project", page.pick.tick(home + "/Code/moved") == .on && moved?.accessibilityValue() as? Int == 1, "\(moved?.accessibilityValue() ?? "no row")")
        var boxes: [MCheckbox] = []; if let moved { HoverWalk.all(MCheckbox.self, in: moved, &boxes) }
        check("the box in the row isn't a second one", !boxes.isEmpty && boxes.allSatisfy { !$0.isAccessibilityElement() })
        page.look(home + "/Code/harbor"); page.sessions.onFlip?("harbor-3")
        page.bring(); wait(0.2)
        check("the sheet is going, the rows are there from the first moment", Set(akari.sidebar.data.projects.map(\.name)) == ["harbor", "ledger", "moved"], akari.sidebar.data.projects.map(\.name))
        wait(1.2)
        check("no sheet, no lantern left over", MSheet.current == nil && !(w.contentView!.subviews.contains { $0 is BringFlight }))
        check("rows at full strength", akari.sidebar.mark(of: home + "/Code/harbor")?.row.layer?.presentation()?.opacity ?? 1 > 0.99)
        check("Home stays", { if case .home? = akari.page?.place { return true }; return false }())
        check("nothing was started", wc.tabs.tabs.isEmpty)
        let toast = all(MButton.self, w.contentView!).first { $0.title == "Undo" }
        check("a notice with Undo", toast != nil)
        toast?.perform(); wait(0.4)
        check("Undo: the sidebar is empty again", akari.sidebar.data.projects.isEmpty, akari.sidebar.data.projects.map(\.name))
        Commands.run(.bringIn); wait(0.4)
        if let again = (wc.openSheet?.keep as? BringInSheet)?.page {
            check("the ticks are as they were", again.pick.tick(home + "/Code/moved") == .on && again.pick.tick(home + "/Code/harbor") == .some, again.pick.on.mapValues(\.count))
            again.bring()
        }
        wait(1.2)
        check("in again", akari.sidebar.data.projects.count == 3)
        check("the one that is gone says so", akari.sidebar.data.projects.first { $0.name == "moved" }?.missing == true)

        // A project's page
        Commands.hooks.project?(home + "/Code/harbor"); wait(0.4)
        guard let pp = akari.page as? ProjectPage else { check("its page", false); leave() }
        check("its sessions stand under Earlier, the one left out is hidden", pp.past.facts.total == 11 && pp.past.facts.hidden.map(\.sessionId) == ["harbor-3"], (pp.past.facts.total, pp.past.facts.hidden.count))
        check("by name", pp.past.facts.past.first?.title == "Mend part 0 of the harbour", pp.past.facts.past.first?.title ?? "")
        session("elsewhere", "Code/harbor", "made in the terminal meanwhile", days: 0)
        wait(25) { pp.past.facts.total == 12 }
        check("a new one from the terminal joins by itself", pp.past.facts.total == 12, (pp.past.facts.total, EarlierIndex.shared.session("elsewhere") != nil, wc.isOpen, EarlierIndex.shared.sessions.count))

        // Going on
        if let p = pp.past.facts.past.first(where: { $0.sessionId == "harbor-1" }) { BringIn.goOn(p, from: nil, wc) }
        wait(8) { wc.tabs.tabs.first?.core.shellPid ?? 0 > 0 }
        check("going on with one opens it here", wc.tabs.tabs.count == 1 && wc.tabs.tabs.first?.cwd == home + "/Code/harbor", wc.tabs.tabs.map(\.cwd))
        if let id = wc.tabs.tabs.first?.id { akari.close([id]) }
        wait(0.5)

        // One whose folder is gone is asked for
        Commands.hooks.project?(home + "/Code/moved"); wait(0.4)
        if let q = akari.page as? ProjectPage {
            check("the page says its folder is gone", q.facts.missing)
            if let p = q.past.facts.past.first { q.past.onOpen?(p, q.past) }
            wait(0.3)
            check("the question stands there, nothing is started", MAsk.current != nil && wc.tabs.tabs.isEmpty)
            MAsk.current?.answer(false); wait(0.3)
            try? fm.createDirectory(atPath: home + "/Archive/moved", withIntermediateDirectories: true)
            BringIn.moved(home + "/Code/moved", to: home + "/Archive/moved", wc); wait(0.5)
            check("found: its place, its sessions", EarlierBook.shared.holds(home + "/Archive/moved") && BringIn.earlier(in: home + "/Archive/moved").past.count == 3, BringIn.earlier(in: home + "/Archive/moved").past.count)
        }

        // One that is open in another terminal: a process of ours stands in for its Claude
        // (started by a shell that is gone at once, so that it isn't a child of this app)
        let sh = Process(), out = Pipe()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh"); sh.arguments = ["-c", "/bin/sleep 90 >/dev/null 2>&1 & echo $!"]; sh.standardOutput = out
        try? sh.run()
        let other = pid_t(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        sh.waitUntilExit()
        let started = ProcTable.snapshot()[other]?.startedAt ?? Date(), ms = Date().timeIntervalSince1970 * 1000
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        try? fm.createDirectory(atPath: home + "/.claude/sessions", withIntermediateDirectories: true)
        let file = home + "/.claude/sessions/\(other).json"
        try? json(["pid": Int(other), "sessionId": "ledger-1", "cwd": home + "/Code/ledger", "startedAt": ms, "procStart": f.string(from: started), "kind": "interactive", "entrypoint": "cli", "status": "idle", "updatedAt": ms]).write(toFile: file, atomically: true, encoding: .utf8)
        wc.sessions.refresh()
        wait(6) { BringIn.runs()["ledger-1"] != nil }
        check("one that is open elsewhere is known", BringIn.runs()["ledger-1"]?.shut == false, BringIn.runs())
        Commands.hooks.project?(home + "/Code/ledger"); wait(0.5)
        if let l = akari.page as? ProjectPage {
            check("it stands with what is alive, not under Earlier", l.facts.outside.map(\.sessionId) == ["ledger-1"] && !l.past.facts.past.contains { $0.sessionId == "ledger-1" })
        }
        let p1 = EarlierIndex.shared.session("ledger-1").flatMap { BringIn.past($0, Dictionary(BringIn.accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })) }
        if let p1 { BringIn.goOn(p1, from: nil, wc) }; wait(0.4)
        check("and never goes on here as well", wc.tabs.tabs.isEmpty, wc.tabs.tabs.map(\.cwd))
        if other > 1 { kill(other, SIGTERM) }
        wait(3) { !ProcTable.isAlive(other) }
        try? fm.removeItem(atPath: file)
        wc.sessions.refresh()
        wait(8) { BringIn.runs()["ledger-1"]?.shut == true }
        check("closed there: it can go on here", BringIn.runs()["ledger-1"]?.shut == true, BringIn.runs())
        if let p1 { BringIn.goOn(p1, from: nil, wc) }; wait(8) { wc.tabs.tabs.count == 1 }
        check("and does", wc.tabs.tabs.count == 1)

        // Another config folder of Claude's, and one that is none
        let other2 = home + "/.config/claude-two", cwd2 = home + "/Code/kiln"
        try? fm.createDirectory(atPath: other2 + "/projects/" + ProjectPaths.encode(cwd2), withIntermediateDirectories: true)
        for i in 0..<2 { try? (json(["type": "user", "cwd": cwd2, "entrypoint": "claude-vscode", "timestamp": iso.string(from: Date()), "message": ["role": "user", "content": "glaze pot \(i)"]]) + "\n").write(toFile: other2 + "/projects/" + ProjectPaths.encode(cwd2) + "/kiln-\(i).jsonl", atomically: false, encoding: .utf8) }
        var there: Bool?
        BringIn.add(folder: home + "/Code", in: w) { there = $0 }; wait(2) { there != nil }
        check("a folder without sessions is refused", there == false && EarlierBook.shared.kept.folders.isEmpty)
        there = nil; BringIn.add(folder: other2, in: w) { there = $0 }; wait(4) { there != nil }
        let kiln = BringIn.missing().first { $0.name == "kiln" }
        check("another folder of Claude's is read as well", there == true && kiln?.sessions.count == 2 && kiln?.sessions.first?.place == .vscode, kiln?.sessions.count ?? -1)
        check("and going on there would use that folder", kiln?.sessions.first.flatMap { BringIn.account($0.account) }?.dir.path == other2)

        // One of that folder's runs in a terminal: the window doesn't follow that folder, and it is asked all the same
        let wasOpen = wc.tabs.tabs.count, sh2 = Process(), out2 = Pipe()
        sh2.executableURL = URL(fileURLWithPath: "/bin/sh"); sh2.arguments = ["-c", "/bin/sleep 60 >/dev/null 2>&1 & echo $!"]; sh2.standardOutput = out2
        try? sh2.run()
        let third = pid_t(String(decoding: out2.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        sh2.waitUntilExit()
        try? fm.createDirectory(atPath: other2 + "/sessions", withIntermediateDirectories: true)
        try? json(["pid": Int(third), "sessionId": "kiln-0", "cwd": cwd2, "startedAt": Date().timeIntervalSince1970 * 1000, "procStart": f.string(from: ProcTable.snapshot()[third]?.startedAt ?? Date()), "kind": "interactive", "entrypoint": "cli", "status": "busy"]).write(toFile: other2 + "/sessions/\(third).json", atomically: true, encoding: .utf8)
        let owner = BringIn.account(other2)
        if let owner { BringIn.goOn("kiln-0", owner, cwd2, wc) }; wait(1)
        check("one that runs from another folder of Claude's isn't taken over either", owner != nil && wc.tabs.tabs.count == wasOpen && all(ToastCard.self, w.contentView!).contains { $0.toast.title.hasPrefix("Still open in") }, wc.tabs.tabs.map(\.cwd))
        if third > 1 { kill(third, SIGTERM) }
        wait(3) { !ProcTable.isAlive(third) }
        if let owner { BringIn.goOn("kiln-0", owner, cwd2, wc); BringIn.goOn("kiln-0", owner, cwd2, wc) }; wait(3) { wc.tabs.tabs.count > wasOpen }; wait(0.5)
        check("its process gone: it goes on here, once", wc.tabs.tabs.count == wasOpen + 1, wc.tabs.tabs.map(\.cwd))

        // ⌘K
        let pal = PalettePage(source: LivePalette(LiveLauncherData(store: wc.store, sessions: wc.sessions)))
        pal.setQuery("import")
        check("import: the command first", { if case .command(let r)? = pal.selectedEntry?.kind { return r.id == .bringIn }; return false }(), pal.selectedEntry?.name ?? "")
        wait(3) { !pal.pastPending }
        pal.setQuery("paint wall")
        check("earlier ones are found by name", pal.items.contains { $0.entry.map { if case .past = $0.kind { return $0.name == "Paint wall 0" }; return false } ?? false })

        // Out of the sidebar again
        BringIn.remove(home + "/Code/harbor", wc); wait(0.4)
        check("taken out of the sidebar", !akari.sidebar.data.projects.contains { $0.name == "harbor" }, akari.sidebar.data.projects.map(\.name))
        check("and it can be brought in again, not ticked", { let p = BringPick(BringIn.missing(), decided: Set(EarlierBook.shared.kept.decided)); return p.project(home + "/Code/harbor") != nil && p.tick(home + "/Code/harbor") == .off }())
        leave()
    }
    private static func all<T: NSView>(_ t: T.Type, _ v: NSView) -> [T] { v.subviews.flatMap { s in ((s as? T).map { [$0] } ?? []) + all(t, s) } }
}
#endif
