#if DEBUG
import AppKit

// The runner of `--every-command` (EveryCommand.swift): the made-up situations, and every command tried in each of them.
extension EveryCommand {
    /// Each is a process of its own, in a made-up home of its own.
    enum Part: String, CaseIterable {
        case nothing, one, panes, home, project, sheet, bare, closed, working, asking, ways, rows, notices

        var says: String {
            switch self {
            case .nothing: "no session is open"
            case .one: "one Claude session"
            case .panes: "two panes side by side, one of them a shell"
            case .home: "Home in front, sessions behind it"
            case .project: "a project's page in front"
            case .sheet: "Settings open over a session"
            case .bare: "the panel hidden and the sidebar folded"
            case .closed: "the window closed"
            case .working: "Claude is working"
            case .asking: "Claude asks for permission"
            case .ways: "by key, and typed into ⌘K"
            case .notices: "the buttons of the notices"
            case .rows: "from the menus of the sidebar's rows and a session's header"
            }
        }
    }

    // MARK: Starting

    /// `--every-command`: the parts one after another, each in its own process. true: it was asked for.
    static func run(_ args: [String]) -> Bool {
        guard let i = args.firstIndex(of: "--every-command"), ProcessInfo.processInfo.environment[EveryWorld.homeKey] == nil else { return false }
        let what = i + 1 < args.count && !args[i + 1].hasPrefix("--") ? args[i + 1] : "all"
        let sweeps = ["aim", "settings"] + EverySweep.Surface.allCases.map { "press-" + $0.rawValue }
        let rows = EverySweep.Surface.allCases.filter { $0 != .menubar }.map { "rows-" + $0.rawValue }
        let all = Part.allCases.map(\.rawValue) + sweeps + rows
        if what == "list" { Part.allCases.forEach { print("\($0.rawValue.padding(toLength: 12, withPad: " ", startingAt: 0)) \($0.says)") }; sweeps.forEach { print("\($0)") }; exit(0) }
        var names: [String] = what == "all" ? all : []
        if names.isEmpty {
            for n in what.split(separator: ",").map(String.init) {
                switch n {
                case "commands": names += Part.allCases.map(\.rawValue)
                case "rows": names += rows
                case "press": names += sweeps.filter { $0.hasPrefix("press-") }
                default: names += all.filter { $0 == n }
                }
            }
        }
        guard !names.isEmpty, Look.akari else { print("needs MOCHI_LOOK=akari and one of: \(all.joined(separator: " "))"); exit(2) }
        let missing = Commands.ID.allCases.filter { proofs[$0] == nil }.map(\.rawValue)
        var bad = 0
        if !missing.isEmpty { bad += 1; print("FAIL no proof for \(missing.joined(separator: ", ")): say in EveryCommand.proofs how its effect is seen") }
        var held: Set<String> = [], tried = 0
        for n in names {
            let start = Date(), (out, code) = child(n, args)
            print(out, terminator: "")
            for l in out.split(separator: "\n") {
                if l.hasPrefix("HELD ") { held.formUnion(l.dropFirst(5).split(separator: " ").map(String.init)) }
                if l.hasPrefix("TRIED "), let k = Int(l.dropFirst(6)) { tried += k }
            }
            if code != 0 { bad += 1 }
            print("\(n): \(code == 0 ? "fine" : "FAILED (\(code))") in \(Int(Date().timeIntervalSince(start))) s")
            fflush(stdout)
        }
        if Part.allCases.allSatisfy({ names.contains($0.rawValue) }), !args.contains("--only") {
            let never = proofs.filter { $0.value.only == nil && !held.contains($0.key.rawValue) }.keys.map(\.rawValue).sorted()
            if !never.isEmpty { bad += 1; print("FAIL never seen to do anything: \(never.joined(separator: ", "))") }
            for (id, p) in proofs { if let o = p.only { print("only its reason was tried: \(id.rawValue) (\(o))") } }
        }
        print(bad == 0 ? "every command: \(tried) presses, all of them seen" : "every command: \(tried) presses, \(bad) of \(names.count) parts have something wrong")
        exit(bad == 0 ? 0 : 1)
    }

    private static func child(_ part: String, _ args: [String]) -> (String, Int32) {
        let home = TurnChanges.normalize(NSTemporaryDirectory() + "luar-every-\(getpid())-\(part)")
        let kept = args.firstIndex(of: "--keep") != nil
        EveryWorld.make(home)
        let one = start(part, args, home)
        guard part == "settings", one.1 < 90 else { if !kept { try? FileManager.default.removeItem(atPath: home) }; return one }
        // the same home once more: what was set must still be so
        defer { if !kept { try? FileManager.default.removeItem(atPath: home) } }
        let two = start("settings-after", args, home)
        return (one.0 + two.0, max(one.1, two.1))
    }
    private static func start(_ part: String, _ args: [String], _ home: String) -> (String, Int32) {
        let p = Process(), out = Pipe()
        p.executableURL = Bundle.main.executableURL
        p.arguments = ["--every-command", part, "--debug-control", "--no-menu-bar"] + args.filter { ["--say", "--keep"].contains($0) }
            + (args.firstIndex(of: "--only").map { Array(args[$0...].prefix(2)) } ?? []) + (args.firstIndex(of: "--shots").map { Array(args[$0...].prefix(2)) } ?? [])
        p.environment = [EveryWorld.homeKey: home, "HOME": home, "CFFIXED_USER_HOME": home, "MOCHI_LOOK": "akari", "MOCHI_SUPPORT_DIR": home + "/support", "MOCHI_CONTROL_SOCK": home + "/c.sock",
                         "PATH": home + "/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": home + "/tmp/", "LANG": "en_US.UTF-8", "USER": NSUserName(), "GIT_CONFIG_NOSYSTEM": "1", "MOCHI_SHIP_MODEL": "stand-in", "MOCHI_PTYD": "0"]
        p.standardOutput = out; p.standardError = FileHandle(forWritingAtPath: home + "/stderr") ?? { FileManager.default.createFile(atPath: home + "/stderr", contents: nil); return FileHandle(forWritingAtPath: home + "/stderr") }()
        guard (try? p.run()) != nil else { return ("could not start\n", 99) }
        let late = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + (part == "aim" ? 900 : 240), execute: late)
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        late.cancel()
        var s = String(decoding: d, as: UTF8.self)
        if p.terminationReason == .uncaughtSignal { s += "died of signal \(p.terminationStatus)\n" + String(EveryWorld.read(home + "/stderr").suffix(1500)) + "\n" }
        return (s, p.terminationReason == .uncaughtSignal ? 100 + p.terminationStatus : p.terminationStatus)
    }

    /// The child: the app has launched as it always does, and begins here once its first turns are done.
    static func launched() {
        guard ProcessInfo.processInfo.environment[EveryWorld.homeKey] != nil, let i = CommandLine.arguments.firstIndex(of: "--every-command") else { return }
        let part = CommandLine.arguments[i + 1]
        guard TurnChanges.normalize(Paths.home.path) == TurnChanges.normalize(EveryWorld.home), !AppCopy.isInstalled else { print("not in the made-up home: \(Paths.home.path)"); exit(3) }
        EveryHands.shared.install()
        // What earlier parts chose is kept under this program's name, whatever the home: begin from nothing. (The settings are
        // looked for once more after a restart.)
        if part != "settings-after" { UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName) }
        PublicHome.staged = "example/luar"   // where "Report a problem" goes; empty until there is a public address
        // The window is made here, so that it is off every screen before it is ever shown.
        let w = MainWindowController.shared.window as! MochiWindow
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -6000, y: -4000, width: 1440, height: 900), display: false)
        Film.pointer = NSPoint(x: -100, y: -100)
        MMotion.movesOffscreen = false
        MOverlayPaint.forceDraw = false
        SwiftTermCore.useMetal = false
        // From a timer: what is waited for in there may use the main queue.
        let t = Timer(timeInterval: 1.2, repeats: false) { _ in MainActor.assumeIsolated { go(part) } }
        RunLoop.main.add(t, forMode: .common)
    }

    private static func go(_ name: String) {
        wc.present()
        window.setFrame(NSRect(x: -6000, y: -4000, width: 1440, height: 900), display: true)
        wait(6) { Commands.hooks.firstSteps != nil && !wc.store.accounts.isEmpty }
        wait(0.5)
        if name == "aim" { EveryAim.play() } else if name == "settings" { EverySettings.play() } else if name == "settings-after" { EverySettings.after() } else if let p = Part(rawValue: name) { play(p) } else if name.hasPrefix("rows-"), let s = EverySweep.Surface(rawValue: String(name.dropFirst(5))) { EverySweep.rows(s) } else if let s = EverySweep.Surface(rawValue: name.replacingOccurrences(of: "press-", with: "")) { EverySweep.play(s) } else { exit(4) }
        end()
    }
    static func end() -> Never {
        print("HELD \(held.map(\.rawValue).sorted().joined(separator: " "))")
        print("TRIED \(tried)")
        if says { for (id, w) in refused.sorted(by: { $0.key.rawValue < $1.key.rawValue }) { print("     \(id.rawValue) said no: \(w.sorted().joined(separator: " / "))") } }
        fflush(stdout)
        for t in wc.tabs.tabs + wc.tabs.parked where t.core.isRunning { t.core.terminate() }
        wait(0.5)
        exit(failed == 0 ? 0 : 1)
    }

    // MARK: Situations

    static var a: UUID?, b: UUID?, shell: UUID?
    static func account(_ work: Bool) -> Account { AccountDiscovery.discover().first { $0.isPrimary != work }! }
    static func claudePid(_ id: UUID) -> pid_t? { wc.sessions.snapshot.session(id)?.claudePid }
    /// "busy", "waiting permission prompt", "idle", "end": what the stand-in for Claude does now.
    static func tell(_ id: UUID?, _ state: String) {
        guard let id else { return }
        wait(4) { claudePid(id) != nil }
        guard let pid = claudePid(id) else { return }
        try? state.write(toFile: EveryWorld.home + "/say/\(pid)", atomically: true, encoding: .utf8)
    }
    static func state(_ id: UUID) -> String {
        guard let s = Commands.facts(.init(session: id)).session else { return "gone" }
        return s.ended || s.resumable ? "ended" : s.asking ? "asking" : s.working ? "working" : "idle"
    }
    static func open(_ folder: String, work: Bool = false) -> UUID {
        let was = Set(wc.tabs.tabs.map(\.id))
        wc.startSession(account: account(work), folder: folder)
        wait(6) { wc.tabs.tabs.contains { !was.contains($0.id) } }
        let id = wc.tabs.tabs.first { !was.contains($0.id) }!.id
        wait(10) { claudePid(id) != nil && (wc.tabs.tab(id)?.core.visibleText().contains("❯") ?? false) }
        return id
    }
    static func openShell(_ folder: String) -> UUID {
        let was = Set(wc.tabs.tabs.map(\.id))
        wc.startShell(in: folder)
        wait(6) { wc.tabs.tabs.contains { !was.contains($0.id) } }
        let id = wc.tabs.tabs.first { !was.contains($0.id) }!.id
        wait(8) { wc.tabs.tab(id)?.core.shellPid ?? 0 > 0 }
        wait(1.5) { wc.tabs.tab(id)?.core.visibleText().contains("%") ?? false }
        wc.tabs.tab(id)?.core.send("for i in $(seq 1 120); do echo Line $i; done\r")
        wait(2) { wc.tabs.tab(id)?.core.visibleText().contains("Line 120") ?? false }
        return id
    }
    static func lives(_ id: UUID?) -> Bool { id.flatMap { wc.tabs.tab($0) }.map { $0.state != .exited && $0.notice == nil } ?? false }

    /// Nothing open over it, everything as at the start.
    static func calm() {
        if let v = TourView.current { v.leave(); wait(0.05) }
        if let v = OnboardingView.current { v.close(); wait(0.05) }
        OnbHome.current?.end()
        MPopover.current?.dismiss()
        MAsk.current?.answer(false)
        if let d = window.contentView.flatMap({ HoverWalk.find(PageDialog.self, in: $0) }) { d.removeFromSuperview() }
        if let s = window.attachedSheet { window.endSheet(s) }
        if !wc.isOpen { wc.present(); window.setFrame(NSRect(x: -6000, y: -4000, width: 1440, height: 900), display: false) }
        wc.dismissSheet()
        wc.dismissLauncher(focus: false)
        Toasts.settleAll()
        for p in wc.stage.panes { p.chrome.closeFind(focus: false) }
        if PinnedProjects.isPinned(EveryWorld.gone) { PinnedProjects.unpin(EveryWorld.gone) }
        if MochiSettings.theme != .light { MochiSettings.theme = .light }
        if MochiSettings.sidebarIsInbox { MochiSettings.sidebarIsInbox = false }
        if MochiSettings.sort != .recent { MochiSettings.sort = .recent }
        if DT.terminalFontSize != 13 { MochiSettings.terminalFontSize = 13 }
        if !wc.sidebarOpen { wc.setSidebarOpen(true) }
        if wc.panelWide { wc.setPanelWide(false) }
        EveryHands.shared.board.clearContents()
        EveryHands.shared.chosen = nil
    }
    static func onePane(_ id: UUID?) {
        while wc.stage.panes.count > 1 { wc.closePane(at: wc.stage.panes.count - 1) }
        if let id { wc.select(id) }
    }
    static func ensure(_ part: Part) {
        if part == .nothing { return }
        if !lives(a) { if let a, wc.tabs.tab(a) != nil { wc.tabs.close(a) }; a = open(EveryWorld.harbor) }
        if part == .one { return }
        if !lives(b) { if let b, wc.tabs.tab(b) != nil { wc.tabs.close(b) }; b = open(EveryWorld.harbor, work: true) }
        if !lives(shell) { shell = openShell(EveryWorld.orchard) }
    }
    static func put(_ part: Part) {
        calm()
        ensure(part)
        // Whatever a command opened goes again.
        let ours = Set([a, b, shell].compactMap { $0 })
        for t in wc.tabs.tabs where !ours.contains(t.id) { wc.tabs.close(t.id) }
        if let a, state(a) != "idle", part != .working, part != .asking { tell(a, "idle"); wait(3) { state(a) == "idle" } }
        for f in ["readme.md"] { try? "# Harbor\n\nChanged \(Int.random(in: 0..<9999)).\n".write(toFile: EveryWorld.harbor + "/" + f, atomically: true, encoding: .utf8) }
        guard part != .nothing else {
            if wc.akari?.page?.place != .home(project: nil) { wc.akari?.show(.home(project: nil), remembers: false) }
            wait(0.1); return
        }
        onePane(a)
        if !wc.panelOpen, part != .bare { wc.setPanelOpen(true) }
        if wc.pane.sidePanel.currentId != "details" { wc.pane.sidePanel.select("details") }
        switch part {
        case .panes, .ways, .rows, .notices:
            if let shell { wc.stage.insertPane(tabID: shell, axis: .columns); wc.select(shell); if part != .panes { wc.select(a!) } }
        case .home: Commands.hooks.home?(nil)
        case .project: Commands.hooks.project?(EveryWorld.harbor)
        case .sheet: wc.showSettings(nil)
        case .bare: wc.setPanelOpen(false); wc.setSidebarOpen(false)
        case .closed: window.performClose(nil)
        case .working: if state(a!) != "working" { tell(a, "busy"); wait(4) { state(a!) == "working" } }
        case .asking: if state(a!) != "asking" { tell(a, "waiting permission prompt"); wait(4) { state(a!) == "asking" } }
        default: break
        }
        if ![.home, .project, .sheet, .closed].contains(part) { wc.focusTerminal(nil) }
        wait(0.08)
    }

    /// What a command needs to have something to do, on top of the situation.
    static func ready(_ id: Commands.ID, _ part: Part) {
        switch id {
        case .undo, .redo, .cut, .copy, .paste, .selectAll:
            if part == .closed || part == .sheet { return }
            Commands.hooks.home?(nil); wait(0.05)
            guard let t = window.firstResponder as? NSTextView else { return }
            t.string = ""; t.undoManager?.removeAllActions()
            t.insertText("a few words", replacementRange: NSRange(location: 0, length: 0)); t.breakUndoCoalescing()
            if id == .redo { t.undoManager?.undo() }
            if id == .cut || id == .copy { t.setSelectedRange(NSRange(location: 0, length: 5)) }
            if id == .paste { EveryHands.shared.board.clearContents(); EveryHands.shared.board.setString("pasted", forType: .string) }
        case .reopen where part != .nothing && part != .closed:
            if let b { wc.requestClose(b); wait(0.1) }
        case .equalize where wc.stage.panes.count > 1:
            tilt()
        case .stop where part != .nothing && part != .closed && part != .home && part != .project && part != .sheet:
            tell(a, "busy"); if let a { wc.select(a); wait(4) { state(a) == "working" } }
        case .nextWaiting where part != .nothing && part != .closed && part != .one:
            tell(b, "waiting permission prompt"); if let b { wait(4) { state(b) == "asking" && DataSpine.shared?.face(b)?.wantsYou == true } }
        case .resume where part == .one || part == .panes:
            tell(a, "end"); if let a { wc.select(a); wait(5) { state(a) == "ended" } }
        case .clear where part == .panes || part == .rows: if let shell { wc.tabs.tab(shell)?.core.send("for i in $(seq 1 120); do echo Line $i; done\r"); wait(1.5) { wc.tabs.tab(shell)?.core.visibleText().contains("Line 120") ?? false }; wait(0.2) }
        case .back where part != .nothing && part != .closed && part != .sheet: Commands.hooks.home?(nil); wait(0.05)
        case .locate: PinnedProjects.pin(EveryWorld.gone); PinnedProjects.refreshExistence(); wait(2) { PinnedProjects.isMissing(EveryWorld.gone) }
        case .removeProject: EarlierBook.shared.change { k in if !k.projects.contains(where: { $0.path == EveryWorld.ledger }) { k.projects.append(.init(path: EveryWorld.ledger)) } }; wc.akari?.refresh(mine: true); wait(0.1)
        case .actualSize: MochiSettings.terminalFontSize = 15; wait(0.05)
        case .push where part == .one:
            // one commit that isn't pushed; it only asks, because main is where it would go
            if GitStatusCenter.shared.state(forCwd: EveryWorld.harbor)?.head.ahead ?? 0 == 0 { EveryWorld.git(EveryWorld.home, EveryWorld.harbor, "commit", "-q", "--allow-empty", "-m", "more") }
            wait(5) { GitStatusCenter.shared.state(forCwd: EveryWorld.harbor)?.head.ahead ?? 0 > 0 }
        case .commit, .commitAndPush, .push: if part != .nothing, part != .closed { wait(4) { GitStatusCenter.shared.state(forCwd: EveryWorld.harbor)?.head.changes ?? 0 > 0 } }
        default: break
        }
    }
    /// Two panes of different widths, as the divider between them would leave them.
    private static func tilt() {
        let s = wc.stage
        guard let d = s.grid.dividers(in: s.bounds).first else { return }
        s.grid.drag(d.column, d.index, to: CGPoint(x: s.bounds.width * 0.4, y: s.bounds.height * 0.4), in: s.bounds)
        s.layoutPaper()
        wait(0.05)
    }
    /// What it is about when it is chosen on a row.
    static func scope(_ id: Commands.ID) -> Commands.Scope {
        switch id {
        case .open, .resume, .fullSpeed, .markSeen, .copyBranch, .removeWorktree, .allowOnce, .deny: .init(session: a)
        case .removeProject: .init(project: EveryWorld.ledger)
        case .locate: .init(project: EveryWorld.gone)
        case .continueLast, .pastSessions, .pin, .showInFinder, .copyPath: .init(project: a == nil ? nil : EveryWorld.harbor)
        default: .init()
        }
    }
    static func patience(_ id: Commands.ID) -> Double {
        switch id {
        case .newShell, .reopen, .otherAccount, .continueLast, .resume, .stop, .commit, .commitAndPush, .push, .splitRight, .splitDown: 6
        default: 1
        }
    }

    private static let edits: Set<Commands.ID> = [.undo, .redo, .cut, .copy, .paste, .selectAll]

    // MARK: Trying

    enum Said { case held, no(String), absent }

    /// Presses it once, however it stands.
    @discardableResult static func trial(_ id: Commands.ID, _ what: String, _ way: Way = .menu, on scope: Commands.Scope? = nil, _ go: (() -> Void)? = nil) -> Said {
        let on = scope ?? self.scope(id), proof = proofs[id]!
        Commands.forget()
        let f = Commands.facts(on), c = Commands[id], name = "\(id.rawValue), \(what)"
        guard c.exists?(f) ?? true else {
            if let (m, i) = item(id) { m.update(); check("\(name): not offered, so not in the menu", m.items[i].isHidden) }
            return .absent
        }
        let was = look(pixels: id == .theme, on: on)
        if let why = Commands.why(id, f) {
            refused[id, default: []].insert(why)
            if let (m, i) = item(id), on.session == nil, on.project == nil {
                Commands.forget(); m.update()
                check("\(name): the menu is off and says why", !m.items[i].isEnabled && (m.items[i].isHidden || m.items[i].toolTip == why), "\(m.items[i].isEnabled) \(m.items[i].toolTip ?? "no tooltip")")
            }
            guard wc.isOpen else { return .no(why) }
            if let go { go() } else { Commands.run(id, on: on) }
            wait(0.4) { look()["toast"] != was["toast"] }
            let now = look(on: on)
            // (⌘K says it in the command's own line and stays open)
            let inRow = wc.launcher != nil && window.contentView.map { words($0).contains { $0.contains(why.prefix(28)) } } == true
                || wc.launcher?.palette?.page.items.contains { $0.entry?.key == "c:" + id.rawValue && $0.entry?.sub.contains(why) == true } == true   // its line is further down
            check("\(name): it says why not", inRow || now["toast"] != was["toast"] && now["toast"] != "", "should say “\(why)”; \(diff(was, now)); \(wc.launcher == nil ? "" : words(wc.launcher!).filter { !$0.isEmpty }.joined(separator: "¶").suffix(500))")
            Toasts.settleAll()
            return .no(why)
        }
        if id == .closeWindow, !wc.isOpen { return .absent }   // macOS greys it, and the app has no menu bar then
        // Nothing in there takes text: macOS greys its own editing items by itself.
        if edits.contains(id), case .native(let s) = c.does, target(s) == nil || wc.hasOverlay || !wc.isOpen { return .absent }
        if let go { go() } else if !press(id, way, on: on) {
            check("\(name): the menu has it, and it can be pressed", false, way.rawValue)
            return .absent
        }
        var now = was
        wait(patience(id)) { now = look(pixels: id == .theme, on: on); return proof.holds(was, now) }
        let ok = proof.holds(was, now)
        // (an offer to look into the folder is an answer, but not yet the deed)
        if ok { if !now["toast"]!.contains(GitTrust.Wait.trust.title) { held.insert(id) } } else if way == .palette, id == .sortProjects, now["menu"] != "" { return .held }   // its choices open
        check("\(name): \(proof.seen)", ok, diff(was, now))
        return .held
    }

    static func play(_ part: Part) {
        let only = CommandLine.arguments.firstIndex(of: "--only").map { CommandLine.arguments[$0 + 1].split(separator: ",").map(String.init) }
        let ids = Commands.all.map(\.id).filter { only?.contains($0.rawValue) ?? true }
        switch part {
        case .ways: put(.ways); menus("two panes"); ways(ids)
        case .rows: rows()
        case .notices: notices()
        default:
            put(part); menus(part.rawValue)
            for id in ids {
                put(part); ready(id, part)
                guard case .held = trial(id, "\(part.rawValue), once") else { continue }
                // straight after: a switch goes back, the rest says where it is or does it once more. (With the window closed, or
                // a field that has what it asked for, macOS greys its own.)
                wait(0.05)
                if edits.contains(id) || !wc.isOpen && Commands[id].isNative { continue }
                // the menu it opened is still there, which is as good as opening it
                if [.splitRight, .splitDown].contains(id), MPopover.current != nil { continue }
                if [.close, .reportProblem].contains(id), MAsk.current != nil { continue }
                trial(id, "\(part.rawValue), straight after")
                put(part); ready(id, part)
                trial(id, "\(part.rawValue), again after it was undone")
            }
        }
    }

    // MARK: Notices

    /// The front notice's button, after something that brings one up: it does what its word says.
    private static func notices() {
        func press(_ what: String, _ bring: () -> Void, _ ready: @escaping () -> Bool, _ holds: @escaping (Sight, Sight) -> Bool) {
            put(.notices)
            let first = look()
            bring()
            wait(6) { look()["toast"] != "" && ready() }
            guard look()["toast"] != "" else { check("\(what): a notice comes up", false, diff(first, look())); return }
            let was = look()
            _ = Toasts.debug(press: true)
            var now = was
            wait(6) { now = look(); return holds(was, now) }
            check(what, holds(was, now), diff(was, now))
        }
        press("Session closed › Undo brings it back", { wc.requestClose(b!) }, { wc.tabs.tab(b!) == nil }) { was, now in number(now, "tabs") == number(was, "tabs") + 1 }
        // (done comes first: right after a question it isn't worth a second notice)
        press("is done › Open goes to the session", { tell(b, "busy"); wait(3) { state(b!) == "working" }; Toasts.settleAll(); tell(b, "idle") }, { state(b!) == "idle" }) { _, now in now["selected"] == b!.uuidString }
        press("needs you › Open goes to the session", { tell(b, "busy"); wait(3) { state(b!) == "working" }; tell(b, "waiting permission prompt") }, { state(b!) == "asking" }) { _, now in now["selected"] == b!.uuidString }
        press("Git waits here › Look now lets git look", { wc.select(shell!); wait(3) { GitTrust.isWaiting(EveryWorld.orchard) }; Commands.run(.push) }, { look()["toast"]!.contains("Git waits here") }) { _, _ in
            GitStatusCenter.shared.state(forCwd: EveryWorld.orchard)?.head.branch == "main"
        }
        press("Removed from the sidebar › Undo puts it back", { ready(.removeProject, .notices); Commands.run(.removeProject, on: scope(.removeProject)) }, { true }) { was, now in number(now, "projects") == number(was, "projects") + 1 }
    }

    // MARK: Other ways to the same command

    private static func ways(_ ids: [Commands.ID]) {
        let part = Part.ways
        for id in ids where Commands[id].context == .window {
            if Commands[id].key != nil, item(id) != nil {
                put(part); ready(id, part)
                if case .native = Commands[id].does {} else { trial(id, "by \(Commands[id].key!.label)", .key) }
            }
            for k in Commands[id].also {
                put(part); ready(id, part)
                trial(id, "by \(k.label)", .key) { if let e = CommandChecks.press(k) { Commands.forget(); _ = bar.performKeyEquivalent(with: e) } }
            }
            put(part); ready(id, part)
            guard let row = Commands.forPalette().first(where: { $0.id == id }) else { continue }
            var there = true
            trial(id, "typed into ⌘K", .palette, on: row.scope) {
                wc.showLauncher(); wait(0.1)
                wc.launcher?.type(row.title.replacingOccurrences(of: "…", with: "")); wait(0.15)
                guard let v = wc.launcher?.palette, let n = v.page.items.firstIndex(where: { $0.entry?.key == "c:" + id.rawValue }) else { there = false; wc.dismissLauncher(focus: true); return }
                v.page.select(n)
                v.handle(#selector(NSResponder.insertNewline(_:)))
            }
            if !there { check("\(id.rawValue): ⌘K finds it by its name", false, row.title) }
        }
    }

    /// The menus as they open, each of their lines clicked.
    private static func rows() {
        func menu(_ name: String, _ entries: @escaping () -> [Commands.Entry], _ from: @escaping () -> NSView?) {
            put(.rows)
            for id in entries().compactMap({ $0.row?.id }) {
                if case .native = Commands[id].does { continue }   // the clipboard's two are tried in a field
                put(.rows); ready(id, .rows)
                guard let row = entries().compactMap(\.row).first(where: { $0.id == id }), let v = from() else { continue }
                trial(id, "in the menu of \(name)", .row, on: row.scope) {
                    Commands.present(entries(), from: v)
                    wait(0.05)
                    guard let m = MPopover.current?.content as? MMenu else { check("the menu of \(name) opens", false); return }
                    for case .row(let r) in m.items where r.title == row.title {
                        if !r.isEnabled { Commands.run(id, on: row.scope) } else if row.choices.isEmpty { r.perform() } else {
                            // its choices open as a second menu
                            r.perform(); wait(0.05)
                            if let m = MPopover.current?.content as? MMenu, let r = m.items.lazy.compactMap({ i -> MMenuRow? in if case .row(let r) = i, r.isEnabled, !r.isChecked { return r }; return nil }).first { r.perform() }
                        }
                        return
                    }
                    check("\(row.title) is in the menu of \(name)", false)
                }
            }
        }
        menu("a session's row", { Commands.forSession(a!) }, { wc.akari?.sidebar.list.rows[SideList.session(a!)] })
        menu("a project's row", { Commands.forProject(EveryWorld.harbor) }, { wc.akari?.sidebar.list.rows[SideList.project(EveryWorld.harbor)] })
        menu("a session's header", { Commands.forSession(a!, inPane: true) }, { wc.stage.panes.first { $0.tabID == a }?.chrome.head })
        menu("the terminal", { Commands.forTerminal(shell!) }, { wc.stage.panes.first { $0.tabID == shell }?.view })
    }
}
#endif
