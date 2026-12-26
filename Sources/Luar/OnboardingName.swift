import AppKit

// "What should I call you?" in the first run: a sign hangs from the lantern, and what is written on the paper stands on it
// at once. Return lights the lantern, the sign swings a little, and the page says that it is good to meet them.

/// The sign under the lantern. Its top is the lantern's foot, so that it swings about that.
@MainActor final class OnbSign: NSView {
    var name = "" { didSet { if name != oldValue { fit(); needsDisplay = true } } }
    var isTight = false { didSet { if isTight != oldValue { fit(); needsDisplay = true } } }
    /// No wider than this: what is left beside the words.
    var most: CGFloat = 320 { didSet { if most != oldValue { fit(); needsDisplay = true } } }
    private var lines: [String] = [], size: CGFloat = 34, board: CGFloat = 160
    private var cord: CGFloat { isTight ? 12 : 22 }
    var plate: CGFloat { isTight ? 46 : 72 }
    var height: CGFloat { cord + plate + 4 }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    /// One line as large as it can be, else two.
    private func fit() {
        let room = most - 40, large: [CGFloat] = isTight ? [24, 22, 20, 18, 16] : [34, 32, 30, 28, 26, 24, 22, 20]
        func wide(_ s: String, _ z: CGFloat) -> CGFloat { MType.line(s, DT.serif(z, .semibold)).width }
        lines = [name]; size = large[0]
        if let z = large.first(where: { wide(name, $0) <= room }) { size = z } else {
            size = isTight ? 11 : 14
            for z in isTight ? [15, 14, 13, 12, 11] as [CGFloat] : [18, 17, 16, 15, 14] { let l = Self.halves(name, DT.serif(z, .semibold), room); if l.count <= 2 { size = z; lines = l; break } }
        }
        // it grows by a step now and then, not with every letter
        let w = (lines.map { wide($0, size) }.max() ?? 0) + 40
        board = min(most, max(isTight ? 112 : 160, (w / 24).rounded(.up) * 24))
    }
    /// About equally long, when it has to be two.
    private static func halves(_ s: String, _ f: NSFont, _ room: CGFloat) -> [String] {
        var best = MWords.wrap(s, f, room), w = room
        while best.count == 2, w > room * 0.5 { w -= 8; let l = MWords.wrap(s, f, w); if l.count > 2 { break }; best = l }
        return best
    }
    /// A board whose corners are scooped out.
    private static func board(_ r: NSRect, _ k: CGFloat) -> NSBezierPath {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: r.minX + k, y: r.minY)); p.line(to: NSPoint(x: r.maxX - k, y: r.minY))
        p.appendArc(withCenter: NSPoint(x: r.maxX, y: r.minY), radius: k, startAngle: 180, endAngle: 90, clockwise: true)
        p.line(to: NSPoint(x: r.maxX, y: r.maxY - k))
        p.appendArc(withCenter: NSPoint(x: r.maxX, y: r.maxY), radius: k, startAngle: 270, endAngle: 180, clockwise: true)
        p.line(to: NSPoint(x: r.minX + k, y: r.maxY))
        p.appendArc(withCenter: NSPoint(x: r.minX, y: r.maxY), radius: k, startAngle: 0, endAngle: 270, clockwise: true)
        p.line(to: NSPoint(x: r.minX, y: r.minY + k))
        p.appendArc(withCenter: NSPoint(x: r.minX, y: r.minY), radius: k, startAngle: 90, endAngle: 0, clockwise: true)
        p.close()
        p.lineJoinStyle = .round
        return p
    }
    override func draw(_ dirtyRect: NSRect) {
        let ink = DT.ink, x = bounds.midX, r = NSRect(x: (x - board / 2).rounded(), y: cord, width: board, height: plate)
        let c = NSBezierPath()
        for s in [-1, 1] as [CGFloat] { c.move(to: NSPoint(x: x + s * 5, y: 0)); c.line(to: NSPoint(x: x + s * min(board * 0.32, 60), y: cord + 1)) }
        c.lineWidth = 1.5; c.lineCapStyle = .round
        ink.setStroke(); c.stroke()
        let p = Self.board(r.insetBy(dx: 1, dy: 1), isTight ? 5 : 8)
        DT.pop.setFill(); p.fill()
        p.lineWidth = 2; p.stroke()
        guard !name.isEmpty else {
            // room for a name
            DT.ink4.setFill()
            NSRect(x: x - 32, y: r.midY + 6, width: 64, height: 1.5).fill()
            return
        }
        let font = DT.serif(size, .semibold), h = (size * 1.18).rounded(), top = (r.midY - h * CGFloat(lines.count) / 2).rounded()
        for (i, l) in lines.enumerated() { MDraw.words(l, in: NSRect(x: r.minX + 8, y: top + CGFloat(i) * h, width: r.width - 16, height: h), font: font, color: ink, align: .center, line: h) }
    }

    /// A push, and it comes to rest.
    func swing(_ degrees: CGFloat, over time: Double = 1.2) {
        guard let layer, MMotion.canAnimate(self), !Calm.on else { return }
        let a = CAKeyframeAnimation(keyPath: "transform"), x = bounds.midX, n = 40
        a.values = (0...n).map { i -> CATransform3D in
            let t = CGFloat(i) / CGFloat(n), turn = degrees * .pi / 180 * sin(t * .pi * 4) * pow(1 - t, 2)
            return CATransform3DTranslate(CATransform3DRotate(CATransform3DMakeTranslation(x, 0, 0), turn, 0, 0, 1), -x, 0, 0)
        }
        a.duration = time * OnbClock.slow
        layer.add(a, forKey: "onb.swing")
    }
    #if DEBUG
    var shown: (lines: [String], size: CGFloat, board: CGFloat) { (lines, size, board) }
    #endif
}

extension OnbPlan {
    /// The lantern a little smaller, with the sign under it and air under that.
    var signed: OnbHang {
        let y = sag(middle), room = H - street - y - (tight ? 46 + 12 + 24 : 72 + 22 + 40), z = min(large * 0.86, (room - 10) / Self.stands), cord = max(10, (room - z * Self.stands) * 0.4)
        return OnbHang(x: middle, y: y + cord, z: z, cord: cord)
    }
    /// From its handle to its foot, of its size.
    static let stands: CGFloat = 0.84
}

extension OnbRun {
    /// What stands in the field, as it would be kept.
    var called: String? { You.tidy(name) }
    func sayName(_ me: String) -> OnbSay {
        if met, let n = called {
            return OnbSay(title: You.greeted("Good to meet you", n).all, lead: "This lantern is yours.", paper: .you(name), go: "Continue")
        }
        return OnbSay(title: "What should I call you?", lead: "\(me) greets you with it now and then. It stays on this Mac.", paper: .you(name), go: "Continue", skip: "Rather not")
    }
}
