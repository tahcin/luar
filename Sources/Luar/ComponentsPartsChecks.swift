#if DEBUG
import AppKit

/// `--component-png parts <folder> --check`: what a picture can't show. The parts as layers, in a window off every screen:
/// what a row is made of, that a press, a hover, a selection and the tooltip move and then stop, that Movement and
/// Reduce Motion keep them still, and what drawing one costs. With MOCHI_LOOK=mochi only the cost, to compare.
@MainActor enum PartsChecks {
    private static var failed = 0
    private static func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAILED ") + what); if !ok { failed += 1 } }
    private static func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    private static func layers(_ l: CALayer) -> Int { 1 + (l.sublayers ?? []).reduce(0) { $0 + layers($1) } }
    private static func moving(_ l: CALayer) -> Int { (l.animationKeys()?.count ?? 0) + (l.sublayers ?? []).reduce(0) { $0 + moving($1) } }
    private static func ms(_ n: Int, _ f: () -> Void) -> Double { let t = CACurrentMediaTime(); for _ in 0..<n { f() }; return (CACurrentMediaTime() - t) * 1000 / Double(n) }
    private static func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }

    static func run(_ folder: String) {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        MOverlayPaint.forceDraw = false
        MMotion.movesOffscreen = true
        Calm.pretend = .full
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .aqua)
        final class Root: NSView { override var isFlipped: Bool { true } }
        let root = Root(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        root.wantsLayer = true
        w.contentView = root
        w.orderFrontRegardless()

        // a window nobody can see soon stops hearing that animations ended; ordering it in again wakes it
        func settle(_ s: Double = 0.4) { wait(s); w.orderOut(nil); wait(0.05); w.orderFrontRegardless(); wait(0.2) }
        cost(root)
        guard Look.akari else { exit(0) }

        // a row on the desk
        let desk = MDesk(frame: NSRect(x: 0, y: 0, width: 280, height: 200))
        root.addSubview(desk)
        func row(_ y: CGFloat, _ title: String) -> MRow {
            let r = MRow(title, subtitle: "Reading queue.ts", detail: "2m", leading: .status(.working)) {}
            r.style = .double
            r.frame = NSRect(x: 8, y: y, width: 264, height: 48)
            desk.addSubview(r)
            return r
        }
        let a = row(0, "Queue uploads while offline"), b = row(48, "Export statements as CSV")
        wait(0.3)
        let rest = layers(a.layer!)
        check(rest <= 4, "a row at rest is \(rest) layers, as many as today's")
        check(moving(root.layer!) == 0, "nothing moves at rest")
        let before = layers(a.layer!)
        a.isHovered = true
        wait(0.03)
        check(layers(a.layer!) - before <= 2 && moving(a.layer!) > 0, "pointing at it fades in one wash (\(layers(a.layer!) - before) layers, \(moving(a.layer!)) moving)")
        check(!a.needsDisplay, "and draws nothing")
        settle()
        check(moving(a.layer!) == 0, "the wash is done after its 120 ms")
        a.isHovered = false; a.isSelected = true
        wait(0.4)
        check(a.subviews.contains { $0 is MGround }, "selected on the desk: it has the edge of a slip")
        check(!b.subviews.contains { $0 is MGround }, "and only that one")
        a.isSelected = false; b.isSelected = true
        settle()
        check(!a.subviews.contains { $0 is MGround } && b.subviews.contains { $0 is MGround }, "the slip goes with the selection")
        check(moving(root.layer!) == 0, "and is still")
        picture(root, folder + "/check-row-layers.png")

        // on paper it is a wash
        let paper = MPaper(lift: .floating, radius: 12)
        paper.frame = NSRect(x: 320, y: 20, width: 300, height: 120)
        root.addSubview(paper)
        let c = MRow("On paper", leading: .symbol("folder")) {}
        c.frame = NSRect(x: 8, y: 8, width: 284, height: 28)
        paper.addSubview(c)
        c.isSelected = true
        wait(0.3)
        check(!c.subviews.contains { $0 is MGround }, "selected on paper: a wash, no slip")

        // a press
        let go = MButton("Start", style: .primary) {}
        go.frame = NSRect(x: 20, y: 220, width: 55, height: 28)
        root.addSubview(go)
        wait(0.2)
        go.isPressed = true
        wait(0.15)
        let k = go.layer!.presentation()?.transform.m11 ?? 1
        check(abs(k - 0.97) < 0.002, String(format: "pressed: %.3f of its size", k))
        let p = go.layer!.presentation()!, mid = CGPoint(x: go.bounds.midX, y: go.bounds.midY), at = p.convert(mid, to: root.layer!.presentation())
        check(abs(at.x - go.frame.midX) < 0.6, "about its middle")
        go.isPressed = false
        wait(0.05); go.isPressed = true
        check(go.layer!.animation(forKey: "mochi.press") != nil, "let go and pressed again: carries on from where it is")
        go.isPressed = false
        settle()
        check(go.layer!.presentation()?.transform.m11 ?? 0 == 1 && moving(go.layer!) == 0, "back, and still")

        // keyboard focus
        go.forceFocusRing = true
        check(go.subviews.contains { ($0 as? MLayerView)?.frame == go.bounds.insetBy(dx: -3, dy: -3) }, "the ring lies 1 pt outside")
        go.forceFocusRing = false
        check(!go.subviews.contains { ($0 as? MLayerView)?.borderWidth == 2 }, "and leaves with the focus")

        // tabs
        let tabs = MTabBar([.init("p", "Projects", icon: "folder"), .init("i", "Inbox", icon: "inbox"), .init("s", "Search", icon: "search")], folds: true)
        tabs.frame = NSRect(x: 20, y: 270, width: 240, height: 28)
        root.addSubview(tabs)
        wait(0.3)
        let was = tabs.subviews.first { $0 is MGround }!.frame
        tabs.selectedID = "s"
        let ground = tabs.subviews.first { $0 is MGround }!
        check(ground.frame != was && MMotion.isMoving(ground), "a tab's ground slides to the new choice")
        settle()
        check(moving(tabs.layer!) == 0, "and stops")

        // the tooltip
        let one = MIconButton("split", label: "Split (⌘\\)") {}, two = MIconButton("panel", label: "Side panel (⌥⌘B)") {}
        one.frame = NSRect(x: 320, y: 220, width: 28, height: 28); two.frame = NSRect(x: 350, y: 220, width: 28, height: 28)
        root.addSubview(one); root.addSubview(two)
        MTip.enter(one)
        wait(0.3)
        check(!MTip.isShowing, "the first tooltip waits")
        wait(0.35)
        check(MTip.isShowing, "and comes after half a second")
        MTip.leave(one); MTip.enter(two)
        check(MTip.isShowing, "the next one is there at once")
        let tip = root.subviews.first { $0 is MTip }!
        check(moving(tip.layer!) > 0, "it slides over")
        wait(0.06)
        picture(root, folder + "/check-tip-layers.png")
        settle()
        check(moving(tip.layer!) == 0, "and stops")
        MTip.leave(two)
        wait(0.4)
        check(!MTip.isShowing && tip.superview == nil, "it goes when the pointer does")
        check(MTip.split("Split (⌘\\)").keys == "⌘\\" && MTip.split("Harbor (old)").keys == nil, "keys are told apart from words")
        two.isEnabled = false; two.disabledReason = "Nothing to show yet"
        check(two.toolTip == "Nothing to show yet", "a control that is off says why")
        // and it says so the moment it is pressed, not after half a second, not at all
        func press(_ v: NSView) {
            guard let w = v.window else { return }
            let p = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { v.window?.sendEvent(e) } }
        }
        press(two)
        check(MTip.said?.words == "Nothing to show yet" && MTip.said?.over === two, "pressed, it says why at once")
        press(two); wait(0.2)
        check(MTip.isShowing, "pressed again, it still says so")
        press(one); wait(0.4)
        check(!MTip.isShowing, "a press elsewhere takes it away")
        var refused = 0
        two.onRefused = { refused += 1 }; press(two)
        check(refused == 1 && !MTip.isShowing, "a page with a better answer gives that")
        two.onRefused = nil; two.isEnabled = true; press(two)
        check(refused == 1 && !MTip.isShowing, "on again, it only does what it does")

        // a switch of icons
        var picked = -1
        let views = MSegmented([.init("Projects", icon: "folder"), .init("Inbox", icon: "inbox", tip: "Inbox: needs you, working, done")]) { picked = $0 }
        views.frame = NSRect(origin: NSPoint(x: 320, y: 270), size: views.intrinsicContentSize)
        root.addSubview(views)
        let slim = views.intrinsicContentSize.width
        views.setCount(2, wants: true, at: 1)
        check(slim == 62 && views.intrinsicContentSize.width == 82, "icons are 28 wide, and a count adds 20 (\(slim), \(views.intrinsicContentSize.width))")
        check(views.segment(1).accessibilityLabel() == "Inbox, 2 need you" && views.segment(1).toolTip == "Inbox: needs you, working, done" && views.segment(0).toolTip == "Projects", "each has a name, a count and a tooltip")
        views.segment(1).perform()
        check(picked == 1 && views.selectedIndex == 1, "and chooses")

        // digits
        let digits = Set("0123456789".map { (MType.line(String($0), DT.number()).width * 100).rounded() })
        check(DT.number().fontName == "IowanOldStyle-Bold" && digits.count == 1, "serif digits are all one width")

        // still
        Calm.pretend = .reduced
        go.isPressed = true
        check(go.layer!.animation(forKey: "mochi.press") == nil, "Movement reduced: a press doesn't shrink")
        go.isPressed = false
        tabs.selectedID = "p"
        check(!MMotion.isMoving(tabs.subviews.first { $0 is MGround }!), "and a tab's ground doesn't slide")
        Calm.pretend = .full

        // long names
        let long = MRow("A very long name for a session that cannot possibly fit", detail: "2m", leading: .status(.idle)) {}
        long.frame = NSRect(x: 8, y: 100, width: 200, height: 28)
        desk.addSubview(long)
        wait(0.3)
        check(long.layer!.mask == nil && layers(long.layer!) == rest, "a name that fades has no mask layer")

        settle(0.6)
        check(moving(root.layer!) == 0, "at rest: no animation on any layer")
        wait(0.8)            // the window coming back is work of its own
        let c0 = cpu(); wait(2); let used = (cpu() - c0) / 2 * 100
        check(used < 0.5, String(format: "at rest: %.2f%% processor", used))
        picture(root, folder + "/check-layers.png")
        print(failed == 0 ? "all fine" : "\(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }

    /// Drawing and making today's most common parts.
    private static func cost(_ root: NSView) {
        func rep(_ v: NSView) -> NSBitmapImageRep { v.bitmapImageRepForCachingDisplay(in: v.bounds)! }
        func draw(_ v: NSView, _ size: NSSize) -> Double {
            v.frame = NSRect(origin: .zero, size: size)
            root.addSubview(v)
            v.layoutSubtreeIfNeeded()
            let r = rep(v), g = NSGraphicsContext(bitmapImageRep: r)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: g.cgContext, flipped: true)
            v.draw(v.bounds)
            let t = ms(400) { v.draw(v.bounds) }
            NSGraphicsContext.restoreGraphicsState()
            v.removeFromSuperview()
            return t
        }
        let row = MRow("Queue uploads while offline", subtitle: "claudes", detail: "2m", leading: .status(.working)) {}
        let long = MRow("A very long name for a session that cannot possibly fit in its row", detail: "2m", leading: .status(.working)) {}
        print(String(format: "      drawing: row %.4f ms, long name %.4f, button %.4f, icon button %.4f, chip %.4f, section label %.4f",
                     draw(row, NSSize(width: 264, height: 28)), draw(long, NSSize(width: 264, height: 28)), draw(MButton("Review") {}, NSSize(width: 68, height: 28)),
                     draw(MIconButton("plus", label: "") {}, NSSize(width: 28, height: 28)), draw(MChip("main", lead: .symbol("arrow.triangle.branch")), NSSize(width: 70, height: 22)), draw(MSectionHeader("Projects"), NSSize(width: 264, height: 28))))
        var kept: [NSView] = []
        print(String(format: "      making one: row %.4f ms, button %.4f", ms(200) { kept.append(MRow("Queue uploads", detail: "2m", leading: .status(.working)) {}) }, ms(200) { kept.append(MButton("Review") {}) }))
        let r = MRow("Queue uploads", detail: "2m", leading: .status(.working)) {}
        r.frame = NSRect(x: 0, y: 0, width: 264, height: 28)
        root.addSubview(r)
        wait(0.2)
        print("      layers in a row at rest: \(layers(r.layer!))")
        r.removeFromSuperview()
    }

    /// What Core Animation has, not what draw(_:) would draw.
    private static func picture(_ v: NSView, _ path: String) {
        guard let c = CGContext(data: nil, width: Int(v.bounds.width * 2), height: Int(v.bounds.height * 2), bitsPerComponent: 8, bytesPerRow: 0, space: ArtCanvas.space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let l = v.layer else { return }
        c.setFillColor(MOverlayPaint.cg(DT.desk, for: v)); c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        c.translateBy(x: 0, y: v.bounds.height * 2); c.scaleBy(x: 2, y: -2)
        (l.presentation() ?? l).render(in: c)
        if let i = c.makeImage() { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
    }
}
#endif
