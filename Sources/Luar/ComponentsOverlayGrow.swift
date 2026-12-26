import AppKit

// Where a sheet, a menu or a question comes from and goes back to. How it moves: ComponentsTravel.swift.

/// Where a sheet or a question was asked for.
@MainActor enum Origin {
    /// The control whose menu a row was just picked from: what the row opens comes out of it.
    private(set) static weak var menu: NSView?
    static func picked(from anchor: NSView?, _ body: () -> Void) {
        let was = menu
        menu = anchor
        body()
        menu = was
    }

    /// The control that was clicked just now in `window`; nil when it was a key, or nothing with an edge of its own.
    static func clicked(in window: NSWindow) -> NSView? {
        if let menu { return menu.window === window ? menu : nil }
        guard let e = NSApp?.currentEvent, [.leftMouseUp, .leftMouseDown].contains(e.type), e.window === window,
              ProcessInfo.processInfo.systemUptime - e.timestamp < 1, let root = window.contentView else { return nil }
        let hit = root.hitTest(root.superview?.convert(e.locationInWindow, from: nil) ?? e.locationInWindow)
        var v = hit
        while let x = v, x !== root {
            if x is MInteractiveView || x is NSControl || x.accessibilityRole() == .button { return x }
            v = x.superview
        }
        return nil
    }

    /// Where it is in `host` now; nil when it is gone, hidden, scrolled away or has no size.
    static func rect(of v: NSView?, in host: NSView) -> NSRect? {
        guard let v, let w = v.window, w === host.window, !v.isHiddenOrHasHiddenAncestor else { return nil }
        // (visibleRect may be larger than the view itself when nothing clips it)
        let r = host.convert(v.visibleRect.intersection(v.bounds), from: v)
        return r.width >= 4 && r.height >= 4 && host.bounds.intersects(r) ? r : nil
    }

}

/// The place a sheet came out of and goes back into. The control stands where it is all the time and is never hidden, under the paper that leaves it and that comes back, in whatever state it is by then. When it went
/// away meanwhile (a row's buttons are there only while the pointer is), its place in the row counts; without a row, none.
@MainActor struct OriginPlace {
    private weak var control: NSView?
    private weak var holder: NSView?
    private let inHolder: NSRect

    init(_ v: NSView) {
        control = v
        var up = v.superview
        while let x = up, !(x is MRow) { up = x.superview }
        holder = up
        inHolder = up.map { $0.convert(v.bounds, from: v) } ?? .zero
    }
    func rect(in host: NSView) -> NSRect? {
        if let r = Origin.rect(of: control, in: host) { return r }
        guard let holder, let row = Origin.rect(of: holder, in: host) else { return nil }
        let r = host.convert(inHolder, from: holder).intersection(row)
        return r.width >= 4 && r.height >= 4 ? r : row
    }
    /// It gives a little as the paper lands in it, `after` seconds from now, and is itself again.
    func lands(after: TimeInterval) {
        guard let control, control.window != nil, MMotion.canAnimate(control), !MMotion.reduceMotion, let l = control.layer, l.animation(forKey: "mochi.press") == nil, control.bounds.width < 80 else { return }
        let c = CGPoint(x: l.bounds.midX, y: l.bounds.midY), time = DT.Motion.lands, n = 24
        l.play("transform", (0...n).map { i in
            let t = Double(i) / Double(n)
            return NSValue(caTransform3D: l.pose(scale: 1 - (1 - DT.Motion.pressScaleIcon) * Travel.ease(t, 0, 0.35) * (1 - Travel.ease(t, 0.35, 1)), about: c))
        }, Score(over: time, begin: l.convertTime(CACurrentMediaTime(), from: nil) + after))
    }
}

/// Who lies over whom in the window: sheets, then notices, then menus and questions. `subviews` order decides clicks and
/// `zPosition` what is seen, so both are set here and nowhere else.
@MainActor protocol MStacked: NSView { var level: OverlayLevel { get } }
enum OverlayLevel: Int { case sheet = 1, toasts = 100, menu = 150, tip = 200 }

extension NSView {
    /// Adds `v` above everything of its own level and below everything of a higher one.
    func stack(_ v: any MStacked) {
        let over = subviews.first { s in s !== v && ((s as? any MStacked)?.level.rawValue ?? 0) > v.level.rawValue }
        if let over { addSubview(v, positioned: .below, relativeTo: over) } else { addSubview(v, positioned: .above, relativeTo: nil) }
        if v.level != .sheet { v.wantsLayer = true; v.layer?.zPosition = CGFloat(v.level.rawValue) }
    }
}
