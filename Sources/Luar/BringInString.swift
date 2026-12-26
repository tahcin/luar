import AppKit

// The strip on top of "Bring in your sessions" (bring.js, `hang`): one string across the whole paper, and on it a lantern for
// every project that can be chosen. Lit it comes along, as paper it stays; orange when macOS said no. A click on a lantern is
// a click on its tick. They keep clear of the words on the left.

@MainActor final class BringString: NSView {
    var onPress: ((String) -> Void)?
    /// They only show: everything is here already.
    var isStill = false
    private let cords = Cords()
    private(set) var hung: [String: Hung] = [:]
    private var order: [String] = []
    /// Where the lanterns may hang.
    var from: CGFloat = 0 { didSet { if from != oldValue { needsLayout = true } } }
    var clear = DT.Space.s32 + DT.Space.s12 { didSet { if clear != oldValue { needsLayout = true } } }

    /// A lantern and what is clicked: it leans a little when it is pointed at.
    final class Hung: MInteractiveView {
        let lamp: ProjectLantern
        init(_ p: BringProject) {
            lamp = ProjectLantern(p.drawing, name: p.name, size: 60)
            super.init(frame: .zero)
            isFocusable = false
            lamp.setAccessibilityElement(false)
            addSubview(lamp)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var focusRadius: CGFloat? { nil }
        override func stateWash() -> DT.Wash? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override var clipsToBounds: Bool { get { false } set {} }
        override func layout() { super.layout(); lamp.size = bounds.width; lamp.frame = bounds }
        override func hoverChanged() {
            super.hoverChanged()
            guard isActionable, let l = lamp.layer?.sublayers?.last, MMotion.canAnimate(self), !Calm.on else { return }
            let to: CGFloat = isHovered ? 3 * .pi / 180 : 0
            l.setValue(to, forKeyPath: "transform.rotation.z")
            MMotion.run(l, "transform.rotation.z", from: isHovered ? 0 : 3 * CGFloat.pi / 180, to: to, duration: DT.Motion.slide)
        }
    }
    private final class Cords: LayerCanvas {
        let string = CAShapeLayer(), cords = CAShapeLayer()
        override init(frame: NSRect) {
            super.init(frame: frame)
            for l in [string, cords] { l.fillColor = nil; l.lineCap = .round; l.actions = ["path": NSNull(), "strokeColor": NSNull()]; layer?.addSublayer(l) }
            string.lineWidth = 2; cords.lineWidth = 1.5
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        override func dress() { for l in [string, cords] { l.strokeColor = inks.ink } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(cords)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { true } set {} }
    override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return v === self ? nil : v }

    static func state(_ p: BringProject, _ pick: BringPick) -> ProjectLanternState { pick.tick(p.id) == .off ? .plain : p.isBarred ? .glowing : .working }

    func show(_ list: [BringProject], _ pick: BringPick) {
        let there = Set(list.map(\.id)), first = hung.isEmpty
        for (id, h) in hung where !there.contains(id) { h.removeFromSuperview(); hung[id] = nil }
        for p in list {
            let h: Hung
            if let was = hung[p.id] { h = was } else {
                h = Hung(p)
                hung[p.id] = h
                addSubview(h)
                if !first { MMotion.appear(h, duration: DT.Motion.slide) }
            }
            if h.lamp.icon != p.drawing { h.lamp.icon = p.drawing }
            h.toolTip = p.name
            h.onClick = isStill ? nil : { [weak self] in self?.onPress?(p.id) }
            h.lamp.set(Self.state(p, pick))
        }
        let ids = list.map(\.id)
        guard ids != order else { return }
        let moves = !first && MMotion.canAnimate(self) && !Calm.on, was = hung.mapValues(\.frame)
        order = ids
        hang()
        if moves { for (id, h) in hung { if let a = was[id], a.width > 1, a != h.frame { MMotion.arriveFrom(h, dx: a.midX - h.frame.midX, dy: a.minY - h.frame.minY, duration: DT.Motion.make) } } }
    }

    override func layout() { super.layout(); hang() }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    private func hang() {
        cords.frame = bounds
        let w = bounds.width, line = CGMutablePath(), down = CGMutablePath()
        guard w > 1 else { return }
        for i in 0...24 { let x = -10 + (w + 20) * CGFloat(i) / 24, p = CGPoint(x: x, y: BringPlan.sag(x, w)); i == 0 ? line.move(to: p) : line.addLine(to: p) }
        let at = BringPlan.spots(order.count, from: from, to: w - clear, in: bounds.size), px = window?.backingScaleFactor ?? 2
        for (id, s) in zip(order, at) {
            guard let h = hung[id] else { continue }
            let z = (s.size * px).rounded() / px
            let f = NSRect(x: ((s.x - z / 2) * px).rounded() / px, y: (s.y * px).rounded() / px, width: z, height: (z * BringPlan.shape).rounded(.up))
            if h.frame != f { h.frame = f; h.needsLayout = true }
            // into the handle, so that no paper shows between them
            down.move(to: CGPoint(x: f.midX, y: s.top)); down.addLine(to: CGPoint(x: f.midX, y: f.maxY - z * BringPlan.shape + z * 0.03))
        }
        cords.quietly { cords.string.path = line; cords.cords.path = down }
        cords.needsDisplay = true
    }
    /// Where each lantern is now, in the window, for their way into the sidebar.
    func places() -> [String: NSRect] { layoutSubtreeIfNeeded(); return hung.mapValues { h in h.convert(NSRect(x: 0, y: h.bounds.height - h.bounds.width * BringPlan.shape, width: h.bounds.width, height: h.bounds.width * BringPlan.shape), to: nil) } }
    /// They have left; the string stays where it is.
    func letGo(_ ids: Set<String>) { for (id, h) in hung where ids.contains(id) { h.isHidden = true }; cords.cords.isHidden = true }
}
