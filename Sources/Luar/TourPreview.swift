import AppKit

// The tour as pictures, and gone through by keyboard and by mouse as a check. Off screen, with nothing real.
//
//   MOCHI_LOOK=akari Luar --component-png tour <folder> --debug-control [--show many,find] [--light] [--size 1440x900] [--at 0.4]
//       shows: those of `TourPreview.states`; --at: that far through the crossing to Home
//   MOCHI_LOOK=akari Luar --component-png tour check --debug-control
#if DEBUG
@MainActor enum TourPreview {
    static let states = ["lanterns", "lanterns-calm", "many", "many-split", "many-inbox", "many-four", "find", "find-typed", "see", "see-files", "see-preview", "see-tasks", "see-wide", "accounts", "accounts-personal", "away", "away-open", "away-answered"]
    static func wait(_ s: Double, _ done: () -> Bool = { false }) { OnboardingPreview.wait(s, done) }

    static func run(to path: String, _ args: [String]) -> Never {
        guard Look.akari, MainWindowController.isTestInstance else { print("needs MOCHI_LOOK=akari and --debug-control"); exit(2) }
        func value(_ f: String) -> String? { args.firstIndex(of: f).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let app = NSApplication.shared, dark = !args.contains("--light")
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        Tour.madeUp = TourFacts(claude: "2.1.358", accounts: 3, projects: 12)
        if path == "check" { TourChecks.run() }
        if path == "live" { TourChecks.live() }
        TourDay.clock = { Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 14, minute: 55))! }
        MOverlayPaint.forceDraw = false
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let z = AkariSidePreview.size(NSSize(width: 1440, height: 900)), names = value("--show").map { $0.split(separator: ",").map(String.init) } ?? states
        for n in names {
            MMotion.enabled = false
            let set = OnbStageSet(z, dark: dark), v = open(in: set, at: stop(n))
            pose(v, n)
            wait(n.hasPrefix("see-preview") ? 0.5 : 0.3)
            if let at = value("--at").flatMap(Double.init) { v.crossingForPicture(CGFloat(at)) }
            set.window.contentView?.layoutSubtreeIfNeeded()
            set.window.displayIfNeeded()
            CATransaction.flush()
            wait(0.35)
            let file = "\(path)/tour-\(n)-\(Int(z.width))x\(Int(z.height))-\(dark ? "dark" : "light").png"
            print(shoot(set.window, file) ? file : "FAILED \(file)")
            v.leave(); OnbHome.current?.end(); set.window.orderOut(nil)
            wait(0.05)
        }
        exit(0)
    }
    static func stop(_ state: String) -> TourStop {
        let s = state.split(separator: "-")[0]
        return TourStop.pages.first { "\($0)" == s } ?? .lanterns
    }
    /// The tour in a window that has a new person's app under it.
    static func open(in set: OnbStageSet, at s: TourStop = .lanterns, fromHome: Bool = false) -> TourView {
        if set.home == nil { StartBox.forget(); set.take(OnbSample.run("everything")); set.window.orderBack(nil) }
        let v = TourView(at: s)
        v.frameBelow = set.frame
        v.goHome = {
            var r = OnbSample.run("everything"); r.lit = [.welcome]
            let h = OnbHome(r, world: OnbSample(), lanterns: TourStop.allCases.map { $0 == .first ? .idle : .working })
            h.onBack = { _ in _ = open(in: set, at: .away, fromHome: true) }
            return set.arrive(h)
        }
        v.open(in: set.window, fromHome: fromHome)
        v.show(Tour.madeUp ?? TourFacts())
        return v
    }
    static func pose(_ v: TourView, _ n: String) {
        let p = v.sceneForChecks.piece, w = p as? TourWindow
        switch n {
        case "lanterns-calm":
            if let l = p as? TourLanterns { _ = l.typed("1"); wait(2.6); _ = l.run(.nextWaiting); l.press(); wait(2.6) }
        case "many-split": _ = w?.day.split()
        case "many-inbox": _ = w?.day.split(); _ = w?.run(.sidebarStyle)
        case "many-four": for _ in 0..<3 { _ = w?.day.split() }
        case "find-typed": w?.find?.type("cal")
        case "see-files": _ = w?.run(.pageFiles)
        case "see-preview": _ = w?.run(.pagePreview)
        case "see-tasks": _ = w?.run(.pageTasks); wait(1.6)
        case "see-wide": w?.widen()
        case "accounts-personal": if let r = p?.stops.last as? TourAccount { r.perform() }
        case "away": (p as? TourAway)?.settle()
        case "away-open": _ = p?.run(.nextWaiting)
        case "away-answered": _ = p?.run(.nextWaiting); _ = p?.typed("1"); wait(0.1); (p as? TourAway)?.reopen()
        default: break
        }
    }
    /// The window server's own picture: shadows, masks and layers are in it.
    static func shoot(_ w: NSWindow, _ file: String) -> Bool {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), let i = unsafeBitCast(f, to: Capture.self)(.null, 8, UInt32(w.windowNumber), 1)?.takeRetainedValue() else { return false }
        return (try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))) != nil
    }
}

@MainActor enum TourChecks {
    typealias C = OnboardingChecks
    private static func wait(_ s: Double, _ d: () -> Bool = { false }) { OnboardingPreview.wait(s, d) }

    static func run() -> Never {
        MMotion.movesOffscreen = true
        MOverlayPaint.forceDraw = false
        words(); path(); leaving(); sizes(); room()
        C.finish("tour")
    }
    /// A click where a view is, as the window would deliver it.
    private static func click(_ v: NSView?, _ p: NSPoint? = nil) {
        guard let v, let w = v.window, let content = w.contentView else { C.check("there is something to click", false); return }
        let at = v.convert(p ?? NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
        guard let hit = content.hitTest(content.superview?.convert(at, from: nil) ?? at) else { C.check("something is under the pointer", false, type(of: v)); return }
        KeyboardNav.simulatingMouseDown = true
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let e = NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            if t == .leftMouseDown { hit.mouseDown(with: e) } else { hit.mouseUp(with: e) }
        }
        KeyboardNav.simulatingMouseDown = false
        wait(0.05)
    }
    private static func words() {
        for s in TourStop.pages {
            let w = TourWords.say(s, TourFacts(claude: "2.1.358", accounts: 3, projects: 12))
            C.check("\(s): short", w.title.count < 40 && w.lead.count < 150, w.lead.count)
        }
        let f = TourWords.facts(TourFacts(claude: "2.1.358", accounts: 3, projects: 12)).map(\.words).joined()
        C.check("what is set up", f.hasPrefix("Set up already: Claude Code 2.1.358, three accounts and 12 projects."), f)
        C.check("nothing known, nothing said", TourWords.facts(TourFacts()).isEmpty)
    }

    /// By keyboard to the end and back, using every piece.
    private static func path() {
        let set = OnbStageSet(NSSize(width: 1440, height: 900), dark: false), w = set.window
        _ = TourPreview.open(in: set)
        func v() -> TourView { TourView.current! }
        func key(_ c: UInt16, _ s: String = "", _ m: NSEvent.ModifierFlags = []) { C.key(w, c, s, m) }
        func Return() { key(36, "\r"); wait(0.75) }
        func piece<T>(_ t: T.Type) -> T? { v().sceneForChecks.piece as? T }
        func named() { for s in (v().column?.stops ?? []) + (v().sceneForChecks.piece?.stops ?? []) { C.check("\(v().stop): everything Tab reaches has a name", s.accessibilityLabel()?.isEmpty == false, type(of: s)) } }
        wait(0.6)
        C.check("the first stop is there, its lantern lit", v().stop == .lanterns && v().sceneForChecks.statesForChecks[0] == .working)
        C.check("the keyboard is on Next", w.firstResponder === v().column?.go)
        named()
        guard let l = piece(TourLanterns.self) else { C.check("lanterns", false); return }
        click(l.question, NSPoint(x: 60, y: l.question.bounds.height - 50))
        C.check("Yes, in the question itself: it works", l.states[1] == .working, l.states)
        wait(2.8)
        C.check("then it has finished", l.states[1] == .done, l.states)
        key(0, "a", [.command, .shift]); l.press(); wait(2.8)
        C.check("the torn one by key; now nothing waits, and the words say so", l.isCalm && v().column?.say.lead.hasPrefix("Nothing is orange") == true, l.states)
        wait(0.4)
        C.check("nothing moves then", !v().clockForChecks.isRunning)

        Return()
        guard let win = piece(TourWindow.self) else { C.check("the window", false); return }
        C.check("the second stop", v().stop == .many && win.day.panes.count == 1)
        named()
        key(2, "d", .command); wait(0.4)
        C.check("⌘D asks what to put there, the one that waits first", (MPopover.current?.content as? MMenu) != nil && win.day.panes.count == 1)
        Return(); wait(0.4)
        C.check("the keyboard is the tour's again", v().stop == .many && (w.firstResponder as? NSView)?.isDescendant(of: v()) == true, w.firstResponder ?? "")
        C.check("⌘D splits, and the one that waits comes", win.day.panes.count == 2 && win.day.here?.key == "calendar", win.day.panes.count)
        key(124, "\u{F703}", [.command, .option]); wait(0.1)
        C.check("⌥⌘→ goes to the next pane", win.day.here?.key == "queue", win.day.here?.key ?? "")
        if let row = win.bar.list.rows[SideList.session(win.day.id("csv"))] { click(row) }
        C.check("a click in the sidebar shows it in this pane", win.day.here?.key == "csv" && win.day.panes.count == 2, win.day.here?.key ?? "")
        click(win.bar.top.views, NSPoint(x: win.bar.top.views.bounds.maxX - 14, y: win.bar.top.views.bounds.midY)); wait(0.3)
        C.check("Inbox", win.day.style == .inbox)
        key(13, "w", [.command, .option]); wait(0.4)
        C.check("⌥⌘W closes the pane", win.day.panes.count == 1)
        win.day.answer(win.day.id("calendar")); wait(2.9)
        C.check("a question answered in its terminal", win.day.session(win.day.id("calendar"))?.state == .done && win.day.wantsYou == 0)

        Return(); wait(0.2)
        C.check("search is open and has the keyboard", v().stop == .find && win.find != nil && (w.firstResponder as? NSTextView)?.isFieldEditor == true, w.firstResponder ?? "")
        win.find?.type("tax")
        C.check("typing finds", win.find?.chosen == .session(win.day.id("tax")), win.find?.chosen as Any)
        key(36, "\r"); wait(0.3)
        C.check("Return opens it", win.find == nil && win.day.here?.key == "tax" && v().stop == .find, win.day.here?.key ?? "")
        key(40, "k", .command); wait(0.3)
        win.find?.type("xyzzy"); key(53, "\u{1B}"); wait(0.1)
        C.check("Escape clears what was typed first", win.find != nil && TourView.current != nil)
        win.find?.type("projects"); key(36, "\r"); wait(0.4)
        C.check("a command does it", win.day.style == .projects, win.day.style)

        Return()
        C.check("the panel beside the session", v().stop == .see && win.day.panel)
        named()
        for c in [Commands.ID.pageFiles, .pagePreview, .pageTasks, .pageChanges] { C.check("a page of the panel, \(c)", win.run(c)); wait(0.2) }
        key(34, "i", [.command, .option]); wait(0.4)
        C.check("its key closes it", !win.day.panel)

        Return()
        guard let u = piece(TourUsage.self) else { C.check("accounts", false); return }
        named()
        let before = u.accessibilityValue() as? String
        click(u.stops[1]); wait(0.3)
        C.check("pressing an account says what its ring means", u.chosen == 1 && u.accessibilityValue() as? String != before, u.accessibilityValue() ?? "")

        Return(); wait(0.8)
        guard let a = piece(TourAway.self) else { C.check("away", false); return }
        named()
        C.check("Next is Start a session here", v().column?.go.title == "Start a session")
        key(0, "a", [.command, .shift]); wait(0.4)
        C.check("Open brings up the session", a.isSessionUp && a.isAsking)
        key(18, "1"); wait(0.3)
        C.check("answered there with 1", !a.isAsking)
        key(123); wait(0.8)
        C.check("← goes back", v().stop == .accounts)
        key(124); wait(0.8)
        C.check("→ goes on", v().stop == .away)

        Return(); wait(0.6)
        C.check("Home, with every lantern but the last one lit", TourView.current == nil && OnbHome.current?.isTour == true && OnbHome.current?.string.isHidden == false)
        C.check("and a first message", set.home?.box.box.words == "Look around and tell me what this project does")
        key(53, "\u{1B}"); wait(1)
        C.check("Escape goes back to the last stop", TourView.current?.stop == .away, TourView.current?.stop as Any)
        TourView.current?.leave(); OnbHome.current?.end(); wait(0.3); w.orderOut(nil)
    }

    /// Jumping, leaving at any moment, three times in a row.
    private static func leaving() {
        let set = OnbStageSet(NSSize(width: 1440, height: 900), dark: true), w = set.window
        for (n, after) in [0.02, 0.2, 0.9].enumerated() {
            let v = TourPreview.open(in: set)
            var left = 0
            v.onLeave = { left += 1 }
            wait(0.05)
            click(v.lampsForChecks[3 + n % 3]); wait(after)
            C.key(w, 53, "\u{1B}"); wait(0.4)
            C.check("left \(after) s after a jump: gone, once", TourView.current == nil && v.superview == nil && left == 1, left)
        }
        let v = TourPreview.open(in: set)
        wait(0.3)
        click(v.lampsForChecks[5]); wait(0.1); click(v.lampsForChecks[1]); wait(0.1); click(v.lampsForChecks[3]); wait(1)
        C.check("jumped about in the middle of it, everything ends in its place", v.stop == .see && v.subviews.compactMap { $0 as? TourColumn }.count == 1 && v.sceneForChecks.hangsForChecks == TourStop.allCases.map { v.sceneForChecks.plan.hang($0.rawValue, at: 3) }, v.stop)
        C.check("a jump lights what lies between", v.sceneForChecks.lit.isSuperset(of: 0...3), v.sceneForChecks.lit)
        for k in ["n", "t", ","] { C.key(w, 45, k, .command) }
        C.check("the app's own keys stay in here", TourView.current === v)
        v.leave(); wait(0.3)
        // the pointer on a lantern: it comes nearer and says its name
        let p = TourPreview.open(in: set), t = p.lampsForChecks[4]
        wait(0.4)
        Film.pointer = t.convert(NSPoint(x: t.bounds.midX, y: t.bounds.midY), to: nil)
        Hover.ask(in: w, .moved); wait(0.3)
        C.check("pointed at, a lantern comes nearer", t.isHovered && p.sceneForChecks.hangsForChecks[4].z > p.sceneForChecks.plan.small, p.sceneForChecks.hangsForChecks[4].z)
        Film.pointer = nil
        Hover.ask(in: w, .moved); wait(0.3)
        // another size and another look in the middle of a step
        p.walk(to: .see); wait(0.12)
        w.setContentSize(NSSize(width: 1000, height: 700)); wait(0.1)
        w.appearance = NSAppearance(named: .aqua); wait(0.9)
        let end = p.sceneForChecks.plan, piece = p.sceneForChecks.piece?.frame ?? .zero
        C.check("the window made smaller halfway: all of it in its new place", end.W == 1000 && p.sceneForChecks.hangsForChecks == TourStop.allCases.map { end.hang($0.rawValue, at: 3) } && end.room.insetBy(dx: -1, dy: -1).contains(piece), piece)
        p.leave(); wait(0.3)
        w.setContentSize(NSSize(width: 1440, height: 900))
        Calm.pretend = .reduced
        let c = TourPreview.open(in: set)
        C.key(w, 36, "\r"); wait(0.3)
        C.check("reduced movement: the stop is simply there", c.stop == .many && !c.clockForChecks.isRunning)
        c.leave(); wait(0.2)
        Calm.pretend = nil
        w.orderOut(nil)
    }

    /// Every stop at every size: nothing overlaps, nothing leaves the window.
    private static func sizes() {
        for z in [NSSize(width: 760, height: 480), NSSize(width: 1000, height: 700), NSSize(width: 1440, height: 900), NSSize(width: 1800, height: 1100), NSSize(width: 2560, height: 1440)] {
            let set = OnbStageSet(z, dark: false)
            var foot: CGFloat?
            for s in TourStop.pages {
                MMotion.enabled = false
                let v = TourPreview.open(in: set, at: s)
                set.window.contentView?.layoutSubtreeIfNeeded()
                let at = "\(s) at \(Int(z.width)) by \(Int(z.height))", p = v.sceneForChecks.plan
                if let c = v.column, let q = v.sceneForChecks.piece {
                    let f = q.convert(q.bounds, to: v)
                    C.check("\(at): the buttons stand where they always do", foot == nil || foot == c.frame.maxY, c.frame)
                    foot = c.frame.maxY
                    C.check("\(at): the words stay under their lanterns", c.frame.minY >= p.top - 1, [c.frame.minY, p.top])
                    C.check("\(at): the piece stays beside them and in the window", f.minX >= c.frame.maxX && f.maxX <= z.width && f.maxY <= z.height - p.street + 1, f)
                    let inside = c.subviews.filter { !$0.isHidden }
                    C.check("\(at): no words overlap", inside.enumerated().allSatisfy { i, a in inside[(i + 1)...].allSatisfy { b in let x = a.frame.intersection(b.frame); return x.isNull || x.width < 8 || x.height < 1 } }, inside.map(\.frame))
                }
                v.leave()
                MMotion.enabled = true
            }
            set.window.orderOut(nil)
        }
    }

    // MARK: In the app's own window

    /// From every entry, three times in a row, with a shell and with Home under it, and a draft on Home.
    static func live() -> Never {
        MMotion.movesOffscreen = true
        MOverlayPaint.forceDraw = false
        let wc = MainWindowController.shared
        guard let w = wc.window as? MochiWindow, let akari = wc.akari else { print("no window"); exit(1) }
        func leave() -> Never {
            for t in wc.tabs.tabs + wc.tabs.parked where t.core.isRunning { t.core.terminate() }
            wait(0.4)
            C.finish("tour live")
        }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -4000, y: -4000, width: 1440, height: 900), display: false)
        wc.isOpen = true
        w.orderBack(nil)
        akari.shown(true)
        Pages.install()
        Welcome.atLaunch()
        wc.sync()
        wait(0.4)
        func esc() { C.key(w, 53, "\u{1B}"); wait(0.45) }
        func v() -> TourView? { TourView.current }
        Commands.run(.newShell); wait(1.2)
        let shell = wc.tabs.selectedID
        C.check("a shell is there", shell != nil)
        let entries: [(String, () -> Void)] = [("the menu", { Commands.run(.firstSteps) }), ("a sheet's name", { wc.presentSheet("firststeps", filter: nil, from: nil) }),
                                               ("⌘K", { wc.showLauncher(); wait(0.5); Commands.run(.firstSteps, on: .init(fromPalette: true)) })]
        for (name, go) in entries {
            for n in 1...3 {
                go(); wait(0.5)
                C.check("\(name), time \(n): it opens at its beginning", v()?.stop == .lanterns && wc.launcher == nil, v()?.stop as Any)
                if n == 2 { v()?.walk(to: .see); wait(0.2) }
                esc()
                C.check("\(name), time \(n): and the shell has the keyboard again", v() == nil && wc.tabs.selectedID == shell && (w.firstResponder as? NSView)?.isDescendant(of: wc.stage) == true, w.firstResponder ?? "")
            }
        }
        // the app's own keys don't reach the app
        Commands.run(.firstSteps); wait(0.5)
        let panes = wc.stage.panes.count, tabs = wc.tabs.tabs.count
        for (c, k) in [(UInt16(2), "d"), (17, "t"), (13, "w"), (45, "n"), (43, ",")] { C.key(w, c, k, .command) }
        C.check("nothing of it happened in the app", wc.stage.panes.count == panes && wc.tabs.tabs.count == tabs && wc.sheetID == nil && v() != nil)
        v()?.walk(to: .away); wait(0.9); C.key(w, 36, "\r"); wait(1.2)
        C.check("Start a session: Home, with every lantern", v() == nil && akari.page is HomePage && OnbHome.current?.isTour == true)
        Commands.run(.firstSteps); wait(1.2)
        C.check("again from there", v()?.stop == .lanterns, v()?.stop as Any)
        esc(); wait(0.3)
        C.check("Close: the shell again", OnbHome.current == nil && akari.page == nil && wc.tabs.selectedID == shell)
        // what was written on Home stays the person's
        Commands.run(.home); wait(0.5)
        guard let home = akari.page as? HomePage else { C.check("Home", false); leave() }
        C.check("Home has nothing of the tour's in its box", home.box.box.words.isEmpty, home.box.box.words)
        home.box.replace("My own words")
        Commands.run(.firstSteps); wait(0.5); v()?.walk(to: .away); wait(0.9); C.key(w, 36, "\r"); wait(1.2)
        Commands.run(.firstSteps); wait(1.2); esc(); wait(0.3)
        Commands.run(.home); wait(0.4)
        C.check("the draft is there again", (akari.page as? HomePage)?.box.box.words == "My own words", (akari.page as? HomePage)?.box.box.words ?? "none")
        // the links lead out of it
        Commands.run(.firstSteps); wait(0.5); v()?.pressed(.link("careful")); wait(0.9)
        C.check("a link closes it and opens Settings", v() == nil && wc.sheetID == "settings", wc.sheetID ?? "none")
        wc.dismissSheet(); wait(0.4)
        leave()
    }

    /// Quick to open, and gone from memory when it is closed.
    private static func room() {
        let set = OnbStageSet(NSSize(width: 1440, height: 900), dark: true)
        weak var gone: TourView?, piece: NSView?
        var times: [Double] = []
        for _ in 0..<3 {
            autoreleasepool {
                let t = CACurrentMediaTime(), v = TourPreview.open(in: set)
                set.window.contentView?.layoutSubtreeIfNeeded(); set.window.displayIfNeeded(); CATransaction.flush()
                times.append((CACurrentMediaTime() - t) * 1000)
                wait(0.5); v.walk(to: .see); wait(0.8); v.walk(to: .away); wait(0.8)
                gone = v; piece = v.sceneForChecks.piece
                v.leave()
            }
            wait(0.6)
        }
        print("opens in " + times.map { String(format: "%.0f ms", $0) }.joined(separator: ", ") + " (debug)")
        C.check("closed, it is gone", gone == nil && piece == nil)
        set.window.orderOut(nil)
    }
}
#endif
