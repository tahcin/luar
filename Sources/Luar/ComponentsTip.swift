import AppKit

/// Which side of a control its tooltip takes. A container says it for everything in it: over the controls along the window's
/// foot and in a sheet, beside those of the folded sidebar. Without room there it goes to the other side. Unsaid: below.
@MainActor protocol MTipSide: NSView { var tipSide: TipSide { get } }
enum TipSide { case below, above, right }

/// Akari's tooltip (ui.css `ui-tip`): ink with the words in paper, 24 high, the keys after them. The first one waits half
/// a second; while one shows, or just has, the next control's comes at once, and the tip slides over to it. There is one
/// for the whole app: a view of the window it shows in, above everything, that takes no clicks. Any click, key or scroll
/// ends it.
///
/// A control only sets `toolTip`: "Split (⌘\)" shows the keys apart. Views of other kinds call `enter`, `leave`.
@MainActor final class MTip: NSView, MStacked {
    var level: OverlayLevel { .tip }
    private static var tip: MTip?
    private weak static var over: NSView?
    private static var pending: DispatchWorkItem?
    private static var left = Date.distantPast
    private static var watching: Any?
    static var isShowing: Bool { tip?.superview != nil && over != nil }

    // MARK: From controls

    static func enter(_ v: NSView) {
        guard Look.akari, v !== over || !isShowing, let words = v.toolTip, !words.isEmpty else { return }
        pending?.cancel()
        if isShowing || Date().timeIntervalSince(left) < DT.Motion.tipStays { show(v); return }
        later(DT.Motion.tipWait) { [weak v] in if let v, v.window != nil { show(v) } }
    }
    /// At once, without the wait: it was pressed and can't be used, and this is why. It stands until the pointer goes, or for a
    /// while when that isn't there.
    static func say(_ v: NSView) {
        guard Look.akari, let words = v.toolTip, !words.isEmpty else { return }
        pending?.cancel()
        show(v)
        if (v as? MInteractiveView)?.isPointedAt != true { later(DT.Motion.tipSaid) { [weak v] in if v == nil || v === over { hide() } } }
    }
    #if DEBUG
    /// What it says now, and about what.
    static var said: (words: String, over: NSView)? { isShowing ? over.flatMap { v in v.toolTip.map { ($0, v) } } : nil }
    #endif
    static func leave(_ v: NSView) {
        guard Look.akari else { return }
        pending?.cancel()
        if isShowing, v === over { later(DT.Motion.tipGap) { hide() } }
    }
    static func changed(_ v: NSView) { if v === over { v.toolTip == nil ? hide() : show(v) } }
    static func gone(_ v: NSView) { if v === over { hide() } }

    static func hide() {
        pending?.cancel(); pending = nil
        guard let t = tip, over != nil else { return }
        over = nil
        left = Date()
        if let w = watching { NSEvent.removeMonitor(w); watching = nil }
        MMotion.disappear(t, duration: DT.Motion.fast) { [weak t] in if over == nil { t?.removeFromSuperview() } }
    }
    private static func later(_ s: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        let w = DispatchWorkItem { MainActor.assumeIsolated { pending = nil; body() } }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }

    // MARK: Showing

    /// "Close (⌘W)" is the words "Close" and the keys "⌘W".
    static func split(_ s: String) -> (words: String, keys: String?) {
        guard s.hasSuffix(")"), let open = s.range(of: " (", options: .backwards) else { return (s, nil) }
        let keys = String(s[open.upperBound...].dropLast())
        guard keys == "Esc" || keys.contains(where: { "⌘⌥⇧⌃↩⌫⇥".contains($0) }) else { return (s, nil) }
        return (String(s[..<open.lowerBound]), keys)
    }

    private static func show(_ v: NSView) {
        guard let window = v.window, let root = window.contentView, let words = v.toolTip, !OverlayHover.covers(v) else { return hide() }
        let t = tip ?? MTip()
        tip = t
        let was: NSRect? = t.superview === root ? t.frame : nil
        over = v
        let say = split(words)
        let size = Face.size(say.words, say.keys)
        // below the control and centred on it, above it when there is no room, 8 from the window's edges
        let r = root.convert(v.bounds, from: v), b = root.bounds, flip = root.isFlipped
        var x = r.midX - size.width / 2
        x = max(8, min(x, b.width - size.width - 8)).rounded()
        let below = flip ? r.maxY + 6 : r.minY - 6 - size.height, above = flip ? r.minY - 8 - size.height : r.maxY + 8
        func fits(_ y: CGFloat) -> Bool { y >= 8 && y + size.height <= b.height - 8 }
        var y = fits(below) ? below : above
        var up: NSView? = v
        while let u = up, !(u is any MTipSide) { up = u.superview }
        switch (up as? any MTipSide)?.tipSide {
        case .above? where fits(above): y = above
        case .right? where r.maxX + 8 + size.width <= b.width - 8: x = (r.maxX + 8).rounded(); y = r.midY - size.height / 2
        default: break
        }
        let f = NSRect(x: x, y: y.rounded(), width: size.width, height: size.height)
        if t.superview !== root { root.stack(t) }
        t.put(say.words, say.keys, at: f, from: was)
        if watching == nil {
            watching = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) { e in
                MainActor.assumeIsolated {
                    // a press on what is off is answered by this very tip: it stays
                    if e.type == .leftMouseDown, let v = over as? MInteractiveView, !v.isEnabled, e.window === v.window, v.bounds.contains(v.convert(e.locationInWindow, from: nil)) { return }
                    hide()
                }
                return e
            }
        }
    }

    private let ground = MLayerView(fill: DT.ink, radius: DT.Radius.control)
    private var face = Face()
    #if DEBUG
    var ground0: NSView { ground }
    #endif

    private init() {
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(ground)
        addSubview(face)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func put(_ words: String, _ keys: String?, at f: NSRect, from was: NSRect?) {
        let old = face
        face = Face(words, keys)
        face.frame = NSRect(origin: .zero, size: f.size)
        old.removeFromSuperview()
        addSubview(face)
        frame = f
        guard let was, let root = superview else {
            ground.frame = bounds
            MMotion.appear(self, duration: DT.Motion.fast)
            return
        }
        // One that was already going comes back on the way.
        if (layer?.strength ?? 1) < 1 { MMotion.appear(self, duration: DT.Motion.fast) }
        // It goes along: the ground slides and grows or shrinks, the new words come in from the side it is going to.
        ground.frame = bounds
        MMotion.glide(ground, from: convert(was, from: root), duration: DT.Motion.tip)
        MMotion.appear(face, duration: DT.Motion.tip)
        MMotion.arriveFrom(face, dx: f.minX >= was.minX ? 10 : -10, duration: DT.Motion.tip)
    }

    /// The tip as a still picture: the catalogue's.
    static func still(_ text: String) -> NSView {
        let say = split(text), t = MTip()
        t.face.removeFromSuperview()
        t.face = Face(say.words, say.keys)
        let s = Face.size(say.words, say.keys)
        t.frame = NSRect(origin: .zero, size: s)
        t.ground.frame = t.bounds
        t.face.frame = t.bounds
        t.addSubview(t.face)
        return t
    }
    override var intrinsicContentSize: NSSize { frame.size }

    private final class Face: NSView {
        var words = "", keys: String?
        convenience init(_ words: String, _ keys: String?) { self.init(frame: .zero); self.words = words; self.keys = keys }
        override var isFlipped: Bool { true }
        private static var font: NSFont { DT.font(.footnote, .medium) }
        static func size(_ words: String, _ keys: String?) -> NSSize {
            let k = keys.map { MType.width($0, font) + DT.Space.s8 } ?? 0
            return NSSize(width: min(MType.width(words, font), 420) + k + DT.Space.s16, height: DT.Size.controlInRow)
        }
        override func draw(_ dirtyRect: NSRect) {
            let k = keys.map { MType.width($0, Self.font) } ?? 0
            MDraw.words(words, in: NSRect(x: DT.Space.s8, y: 0, width: bounds.width - DT.Space.s16 - (k > 0 ? k + DT.Space.s8 : 0), height: bounds.height), font: Self.font, color: DT.sheet)
            if let keys { MDraw.words(keys, in: NSRect(x: bounds.width - DT.Space.s8 - k, y: 0, width: k + 1, height: bounds.height), font: Self.font, color: DT.sheet.withAlphaComponent(0.7)) }
        }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}
