import AppKit

// The one movement behind everything that opens out of a control and goes back into it (sheets, menus, questions, notices,
// the passes, the menu bar's card; docs/redesign/HANDOVER.md, "Motion as built").
//
// Things move as if on a critically damped spring: they start gently, are fastest in the first third, land softly and
// never swing past. Because the spring is a formula, a movement knows at every moment where each of its numbers is and how
// fast, so it can be turned round, or sent somewhere else, with the speed it has. Core Animation gets the whole way in
// advance, one value per frame of a 120 Hz screen, and carries it while the main thread does something else.

/// Numbers that travel together: where they start and how fast, where they end, how long it takes.
struct Travel {
    var from, speed, to: [Double]
    /// Until it stands. One sees it arrive at three quarters of that (1 % is left then).
    var time: Double
    /// How much sooner than the others a number gets there (1: with them).
    var pace: [Double] = []
    /// From rest, with the softer start (`softly`).
    var soft = false

    /// How far the spring is let run: a thousandth of the way is left then, and is spread over the whole of it.
    private static let reach = 9.0

    init(from: [Double], speed: [Double]? = nil, to: [Double], time: Double) {
        self.from = from; self.speed = speed ?? from.map { _ in 0 }; self.to = to; self.time = max(0.001, time)
    }

    private func pull(_ i: Int) -> (w: Double, a: Double, b: Double, rest: Double) {
        let w = Self.reach / time * (pace.isEmpty ? 1 : pace[i]), a = from[i] - to[i], b = speed[i] + w * a
        return (w, a, b, (a + b * time) * exp(-w * time))
    }
    func at(_ t: Double) -> [Double] {
        if t <= 0 { return from }
        if t >= time { return to }
        if soft { let k = Self.softly(t / time); return from.indices.map { from[$0] + (to[$0] - from[$0]) * k } }
        let u = t / time, part = u * u * (3 - 2 * u)
        return from.indices.map { i in let p = pull(i); return to[i] + (p.a + p.b * t) * exp(-p.w * t) - p.rest * part }
    }
    func speed(at t: Double) -> [Double] {
        if t <= 0 { return speed }
        if t >= time { return to.map { _ in 0 } }
        return from.indices.map { i in let p = pull(i); return (p.b - p.w * (p.a + p.b * t)) * exp(-p.w * t) }
    }
    /// Its numbers at even moments from the start to the end.
    var frames: [[Double]] { let n = max(12, Int((time * 120).rounded(.up))); return (0...n).map { at(time * Double($0) / Double(n)) } }

    /// From 0 to 1 and nothing else.
    static func way(_ time: Double) -> [Double] { Travel(from: [0], to: [1], time: time).frames.map { $0[0] } }
    /// The same movement for a plain animation from one value to another. Two of them added up are one that was turned round.
    static func spring(_ path: String, _ time: Double) -> CASpringAnimation {
        let s = CASpringAnimation(keyPath: path), w = reach / max(0.001, time)
        s.mass = 1; s.stiffness = w * w; s.damping = 2 * w; s.duration = time
        return s
    }

    /// The way of something large, 0 to 1: it is set in motion before it runs, and lands as softly as the spring. A tenth of
    /// the way at a tenth of the time, half at a quarter, nine tenths at half.
    static func softly(_ u: Double) -> Double {
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        func left(_ x: Double) -> Double { (1 + x + x * x / 2) * exp(-x) }
        let reach = 11.0
        return 1 - left(reach * u) + left(reach) * u * u * (3 - 2 * u)
    }
    /// The same for a layer that comes from `d` beside its place, added to what still runs. It starts at rest, so turned
    /// round halfway nothing changes its speed at once.
    static func soft(_ path: String, from d: Double, _ time: Double) -> CAKeyframeAnimation { soft(path, time) { d * $0 } }
    /// Sideways and up or down in one.
    static func soft(from p: NSPoint, _ time: Double) -> CAKeyframeAnimation { soft("position", time) { NSValue(point: NSPoint(x: p.x * $0, y: p.y * $0)) } }
    /// 24 places on the way with a curve through them, never more than a fifth of a percent beside it: many of these go off
    /// at once as the sidebar folds.
    private static let left: [Double] = (0...24).map { 1 - softly(Double($0) / 24) }
    private static func soft(_ path: String, _ time: Double, _ value: (Double) -> Any) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: path)
        a.values = left.map(value)
        a.calculationMode = .cubic
        a.duration = time
        return a
    }

    /// 0 up to `a`, 1 from `b` on, without a corner in between.
    static func ease(_ x: Double, _ a: Double, _ b: Double) -> Double { let u = min(1, max(0, (x - a) / (b - a))); return u * u * (3 - 2 * u) }
}

/// When the animations of one movement run, all of them alike.
struct Score {
    let over: Double
    /// In the layer's time; 0: with the commit that brings it to the screen.
    var begin: CFTimeInterval = 0
    /// The last values stay until the layer goes or moves again.
    var holds = false
}

/// Something that travels: it knows where it is, and goes on from there.
@MainActor final class Traveller {
    private var run: Travel?, score: Score?
    private weak var clock: CALayer?
    private static let mark = "luar.play.clock"

    /// Where its numbers are on the screen now, and how fast they change; nil when it rests.
    var now: (at: [Double], speed: [Double])? {
        guard let run, let score, let clock, let a = clock.animation(forKey: Self.mark) else { return nil }
        // (0 until it is committed)
        let began = score.begin > 0 ? score.begin : a.beginTime, t = began > 0 ? clock.convertTime(CACurrentMediaTime(), from: nil) - began : 0
        if t >= run.time { return score.holds ? (run.to, run.to.map { _ in 0 }) : nil }
        return (run.at(t), run.speed(at: t))
    }
    var goes: Bool { now != nil }
    /// How long what runs now takes in all.
    var time: TimeInterval { run?.time ?? 0 }

    /// Sends it to `to` from where it is, with the speed it has; at rest from `start`. `given`: a start and a speed taken
    /// over from something else that moved. `play` puts the frames on layers. `clock` is a layer that shows it and stays as
    /// long as it moves.
    func go(from start: [Double], given: (at: [Double], speed: [Double])? = nil, to: [Double], over time: Double, pace: [Double] = [], holds: Bool = false, clock: CALayer, _ play: ([[Double]], Score) -> Void) {
        let was = given ?? now
        var t = Travel(from: was?.at ?? start, speed: was?.speed, to: to, time: time)
        t.pace = pace
        // What already moves goes on from this very moment, however long the rest of the turn takes; what stood still
        // starts when it is first seen.
        // (several that move together: `MMotion.onTheMove`)
        let moves = was?.speed.contains { $0 != 0 } == true, at = MMotion.begin > 0 ? MMotion.begin : moves ? CACurrentMediaTime() : 0
        let s = Score(over: time, begin: at > 0 ? clock.convertTime(at, from: nil) : 0, holds: holds)
        run = t; score = s; self.clock = clock
        play(t.frames, s)
        let m = CABasicAnimation(keyPath: "luarClock")
        m.fromValue = 0; m.toValue = 1
        clock.add(m.timed(s), forKey: Self.mark)
    }
    func stop() { run = nil; score = nil; clock?.removeAnimation(forKey: Self.mark); clock = nil }
}

extension CAAnimation {
    /// `both` ways: a frame composed for a moment just before the beginning shows the first value. Without that it shows
    /// what the layer is at rest: a sheet stood there whole, for one frame, before it began to grow (26 Dec).
    @discardableResult func timed(_ s: Score) -> Self {
        duration = s.over
        #if DEBUG
        if Film.careless { isRemovedOnCompletion = !s.holds; fillMode = s.holds ? .forwards : .removed; return self }
        #endif
        if s.begin > 0 { beginTime = s.begin }
        fillMode = s.holds ? .both : .backwards
        isRemovedOnCompletion = !s.holds
        return smooth()
    }
    /// On a screen that can show more, more frames.
    @discardableResult func smooth() -> Self { preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120); return self }
}

extension CALayer {
    /// Values at even moments, straight from one to the next.
    func play(_ path: String, _ values: [Any], _ s: Score) {
        let a = CAKeyframeAnimation(keyPath: path)
        a.values = values
        a.calculationMode = .linear
        a.timingFunction = CAMediaTimingFunction(name: .linear)
        add(a.timed(s), forKey: "luar.play." + path)
    }
    /// How strong it is on the screen right now.
    var strength: Double { Double(presentation()?.opacity ?? opacity) }
    func stopPlaying() { for k in animationKeys() ?? [] where k.hasPrefix("luar.play.") { removeAnimation(forKey: k) } }

    /// A view's own layer covers `rects` (in its superview, y down) one after the other. `still`: what is inside keeps its
    /// place on the screen, and only more or less of it is seen.
    func play(rects: [CGRect], from model: CGRect, still: Bool = false, _ s: Score) {
        let p = position, ap = anchorPoint
        play("position", rects.map { r in
            NSValue(point: CGPoint(x: p.x + r.minX - model.minX + ap.x * (r.width - model.width), y: p.y + r.minY - model.minY + ap.y * (r.height - model.height)))
        }, s)
        play("bounds", rects.map { r in
            NSValue(rect: CGRect(x: still ? r.minX - model.minX : 0, y: still ? r.minY - model.minY : 0, width: r.width, height: r.height))
        }, s)
    }
    /// `k` times as large about `q` (in its own coordinates), and moved by `d`.
    func pose(scale k: Double, about q: CGPoint, by d: CGPoint = .zero) -> CATransform3D {
        let b = bounds, x = q.x - (b.minX + anchorPoint.x * b.width), y = q.y - (b.minY + anchorPoint.y * b.height)
        return CATransform3DScale(CATransform3DMakeTranslation(d.x + x * (1 - k), d.y + y * (1 - k), 0), k, k, 1)
    }
}

/// What a paper's content is seen through: the shape of the paper. It never takes part in layout.
@MainActor final class PaperClip: NSView {
    var radius: CGFloat { didSet { layer?.cornerRadius = radius } }
    /// What moves with the paper as one picture lies on this; nil: the content only gets uncovered.
    let page: PaperPage?

    init(radius: CGFloat, page: Bool = false) {
        self.radius = radius
        self.page = page ? PaperPage() : nil
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = radius
        if let p = self.page { p.autoresizingMask = [.width, .height]; addSubview(p) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { true } set {} }
    override func isAccessibilityElement() -> Bool { false }

    /// The shape follows `rects` (in its superview). `scales`: how large the page is on it at each of them, its upper edge at
    /// the paper's and its middle in the paper's; without them the content keeps its place.
    func play(_ rects: [CGRect], scales: [Double]? = nil, _ s: Score) {
        guard let layer else { return }
        layer.play(rects: rects, from: frame, still: scales == nil, s)
        layer.play("cornerRadius", rects.map { min(radius, $0.width / 2, $0.height / 2) }, s)
        guard let scales, let page, let l = page.layer else { return }
        let w = Double(bounds.width)
        l.play("transform", zip(rects, scales).map { r, k in NSValue(caTransform3D: l.pose(scale: k, about: .zero, by: CGPoint(x: (Double(r.width) - w * k) / 2, y: 0))) }, s)
        page.isPicture = true
    }
    func stop() {
        layer?.stopPlaying()
        page?.layer?.stopPlaying()
        page?.isPicture = false
    }
    /// How large the page has to be to cover `r`.
    func cover(_ r: CGRect) -> Double { bounds.width > 0 && bounds.height > 0 ? Double(max(r.width / bounds.width, r.height / bounds.height)) : 1 }
}

/// A sheet's content while the sheet moves: the window server keeps one picture of it, made from the live layers and made
/// again when one of them changes, and shows that larger or smaller. So nothing is drawn here, words typed meanwhile are
/// seen, there is no picture to take before a click is answered nor one to swap for the real thing at the end, and the
/// memory (four bytes a pixel, 10 MB for Settings) is given back when it stands.
@MainActor final class PaperPage: NSView {
    init() { super.init(frame: .zero); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }
    var isPicture = false {
        didSet {
            guard isPicture != oldValue, let layer else { return }
            layer.rasterizationScale = window?.backingScaleFactor ?? 2
            layer.minificationFilter = isPicture ? .trilinear : .linear
            layer.shouldRasterize = isPicture
        }
    }
}
