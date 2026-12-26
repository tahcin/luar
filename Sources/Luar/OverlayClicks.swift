#if DEBUG
import AppKit

/// Clicks on empty places, in the app's own window off screen: a grid of points on every sheet, every page of Settings, both
/// cards of ⌘K, a question, a menu and a notice. Left, right, twice, a scroll, a press that wanders out or in. Nothing of it
/// may close them; one click beside them does.
///
///     MOCHI_LOOK=akari MOCHI_SUPPORT_DIR=<scratch> Luar --component-png overlays <folder> --clicks --debug-control
///
/// What takes a click itself (a button, a field, a row) is left out: it would do what it is for.
@MainActor enum OverlayClicks {
    private static var failed = 0
    private static func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAILED ") + what); if !ok { failed += 1 } }

    /// Waits, so that another process can press things through the accessibility API, as VoiceOver does.
    private static func held(_ w: NSWindow, _ wait: (Double, () -> Bool) -> Void) {
        NSApplication.shared.finishLaunching()
        print("ax    pid \(getpid())"); fflush(stdout)
        // AppKit swallows what is thrown during a press and answers "failed"
        if let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_setExceptionPreprocessor") {
            typealias Look = @convention(c) (AnyObject) -> AnyObject
            typealias Set = @convention(c) (Look) -> UnsafeRawPointer?
            _ = unsafeBitCast(p, to: Set.self)({ e in
                print("thrown: \((e as? NSException).map { "\($0.name.rawValue) \($0.reason ?? "")" } ?? "\(e)")")
                Thread.callStackSymbols.prefix(30).forEach { print("   " + $0) }
                fflush(stdout)
                return e
            })
        }
        let end = Date().addingTimeInterval(25)
        while Date() < end {
            if let e = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
        }
        exit(0)
    }

    static func run(_ folder: String) -> Never {
        guard Look.akari, MainWindowController.isTestInstance, !AppCopy.isInstalled else { print("needs MOCHI_LOOK=akari and --debug-control"); exit(2) }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        func wait(_ s: Double, _ done: () -> Bool = { false }) {
            let end = Date().addingTimeInterval(s)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        DT.registerFonts()
        NSApplication.shared.appearance = NSAppearance(named: .aqua)
        MMotion.movesOffscreen = true
        MOverlayPaint.forceDraw = false
        let base = TurnChanges.normalize(NSTemporaryDirectory() + "akari-clicks-\(getpid())"), fm = FileManager.default
        try? fm.createDirectory(atPath: base + "/harbor", withIntermediateDirectories: true)
        let wc = MainWindowController.shared
        guard let w = wc.window as? MochiWindow, let root = w.contentView else { print("no window"); exit(1) }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -4000, y: -4000, width: 1440, height: 900), display: false)
        wc.isOpen = true
        w.orderBack(nil)
        wc.akari?.shown(true)
        wc.sync()
        wait(0.4)

        func event(_ t: NSEvent.EventType, _ p: NSPoint, _ n: Int = 1) -> NSEvent? {
            NSEvent.mouseEvent(with: t, location: root.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1)
        }
        func hit(_ p: NSPoint) -> NSView? { root.hitTest(root.superview!.convert(root.convert(p, to: nil), from: nil)) }
        /// Pressed at one place and let go at another, as the window delivers it: the view that was pressed is told both.
        func press(_ a: NSPoint, _ b: NSPoint? = nil, right: Bool = false, times: Int = 1) {
            for n in 1...times {
                guard let v = hit(a), let d = event(right ? .rightMouseDown : .leftMouseDown, a, n), let u = event(right ? .rightMouseUp : .leftMouseUp, b ?? a, n) else { return }
                if right { v.rightMouseDown(with: d); v.rightMouseUp(with: u) } else { v.mouseDown(with: d); v.mouseUp(with: u) }
            }
        }
        func scroll(_ p: NSPoint) {
            guard let c = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 0, wheel2: 0, wheel3: 0) else { return }
            c.location = w.convertPoint(toScreen: root.convert(p, to: nil))
            // one without a window: its place is on the screen. What matters is that the view under it passes it on.
            if let e = NSEvent(cgEvent: c) { hit(p)?.scrollWheel(with: e) }
        }
        func own(_ v: NSView, _ s: Selector) -> Bool { class_getInstanceMethod(type(of: v), s) != class_getInstanceMethod(NSView.self, s) }
        /// Nothing between here and the sheet does something with a click.
        func empty(_ p: NSPoint, in host: MOverlayHost, right: Bool) -> Bool {
            var v = hit(p)
            guard v?.isDescendant(of: host) == true else { return false }
            while let x = v, x !== host {
                if !(x is NSScrollView || x is NSClipView || x is MPopupSurface), own(x, right ? #selector(NSView.rightMouseDown(with:)) : #selector(NSView.mouseDown(with:))) || !right && own(x, #selector(NSView.mouseUp(with:))) || x is NSText { return false }
                v = x.superview
            }
            return true
        }
        func try_(_ name: String, _ host: @autoclosure () -> MOverlayHost?, _ open: () -> Void) {
            open(); wait(0.45)
            guard let h = host() else { check(false, "\(name): didn't open"); return }
            let card = h.cardFrame()
            var points: [NSPoint] = [], clicks = 0, closedAt: [String] = []
            for y in stride(from: card.minY + 3, to: card.maxY - 1, by: 34) { for x in stride(from: card.minX + 3, to: card.maxX - 1, by: 38) { points.append(root.convert(NSPoint(x: x, y: y), from: h)) } }
            let out = root.convert(NSPoint(x: max(4, card.minX - 40), y: card.midY), from: h)
            func still(_ what: String, _ p: NSPoint) {
                clicks += 1
                guard h.isDismissed else { return }
                if closedAt.count < 4 { closedAt.append("\(what) at \(Int(p.x)) \(Int(p.y)) on \(hit(p).map { "\(type(of: $0))" } ?? "nothing")") }
                wait(0.3); open(); wait(0.3)
            }
            for p in points where !h.isDismissed {
                if empty(p, in: h, right: false) {
                    press(p); still("click", p)
                    if !h.isDismissed { press(p, times: 2); still("double click", p) }
                    if !h.isDismissed { press(p, out); still("press in, up out", p) }
                    if !h.isDismissed, hit(out)?.isDescendant(of: h) == true { press(out, p); still("press out, up in", p) }
                }
                if !h.isDismissed, empty(p, in: h, right: true) { press(p, right: true); still("right click", p) }
            }
            if !h.isDismissed, h.scrim { scroll(points[points.count / 2]); still("scroll", points[points.count / 2]) }
            check(closedAt.isEmpty && clicks > 0, "\(name): \(clicks) clicks on empty places of \(points.count), still open \(closedAt.joined(separator: "; "))")
            guard !h.isDismissed else { return }
            press(out)
            check(h.isDismissed, "\(name): a click beside it closes it")
            wait(0.35)
            open(); wait(0.35)
            if let again = host() { press(out, right: true); check(again.isDismissed, "\(name): a right click beside it too") }
            wait(0.35)
        }

        if CommandLine.arguments.contains("--ax") { wc.akari?.sample = SideSample.make(busy: false); held(w, wait) }
        for id in ["usage", "activity", "accounts"] { try_(id, MSheet.current) { wc.presentSheet(id) } }
        for t in SettingsTab.allCases { try_("settings, \(t.rawValue)", MSheet.current) { wc.showSettings(t) } }
        try_("new project", MSheet.current) { wc.showNewProject() }
        try_("project home", MSheet.current) { wc.showProjectHome(base + "/harbor") }
        try_("⌘K", MSheet.current) { wc.showLauncher() }
        try_("⌘K, step two", MSheet.current) { wc.showLauncher(project: base + "/harbor") }
        try_("past sessions", MSheet.current) { wc.showLauncher(resume: base + "/harbor") }
        let from = MButton("Open", style: .secondary) {}
        from.frame = NSRect(x: 600, y: 300, width: 60, height: 28)
        root.addSubview(from)
        try_("a question", MAsk.current) { Ask.show(Ask.closing(.claudeWorking), from: from, onYes: { _ in }) }
        try_("a menu", MPopover.current) { OverlaySheet.Demo.menu().present(from: from, at: nil, lit: true) }

        // A notice over a sheet
        wc.presentSheet("usage"); wait(0.4)
        check(MSheet.current != nil, "Usage is open for the notice (\(wc.sheetID ?? "none"), \(root.subviews.compactMap { $0 as? MOverlayHost }.map { "\(type(of: $0)) \($0.isDismissed)" }))")
        Toasts.show(Toast("Copied path", "Somewhere"), in: w); wait(0.3)
        if let s = Toasts.stack(in: root), let c = s.cards.first {
            let r = root.convert(c.bounds, from: c)
            check(MSheet.current != nil, "the notice came, the sheet is still there: \(r), \(hit(NSPoint(x: r.minX + 4, y: r.midY)).map { "\(type(of: $0))" } ?? "nothing"), \(hit(NSPoint(x: r.midX, y: r.minY + 4)).map { "\(type(of: $0))" } ?? "nothing")")
            for x in stride(from: r.minX + 4, to: r.maxX, by: 40) { for right in [false, true] {
                let p = NSPoint(x: x, y: right ? r.minY + 4 : r.midY), was = MSheet.current != nil
                press(p, right: right)
                if was, MSheet.current == nil { check(false, "\(right ? "right " : "")click at \(p) on \(hit(p).map { "\(type(of: $0))" } ?? "nothing") closed the sheet") }
            } }
            check(MSheet.current != nil && s.cards.count == 1, "clicks on a notice close neither it (\(s.cards.count)) nor the sheet under it (\(MSheet.current != nil))")
        } else { check(false, "a notice over a sheet") }
        print(failed == 0 ? "all fine" : "\(failed) failed")
        wc.dismissSheet()
        try? fm.removeItem(atPath: base)
        exit(failed == 0 ? 0 : 1)
    }
}
#endif
