import AppKit

// An icon that does one small thing when it is chosen (the movements are LiveIconMoves.swift's).
//
//     let icon = LiveIcon("folder")            16 pt, in the middle of its frame
//     icon.set(ink: DT.ink, .plays)            the ink fades over, and it moves once
//     icon.set(ink: DT.ink2, .rests)           the ink fades back; from the middle of a movement it finds its way home
//     icon.set(ink: DT.ink)                    only the ink: a movement goes on
//     icon.turn(into: "inbox", ink: DT.ink)    another icon takes its place, moving
//     icon.turn(into: "pin-filled")            "pin" and "pin-filled" are one thing in two states: it stays, and fills
//
// At rest it is the plain drawing, pixel for pixel, and nothing runs. While it moves the drawing is invisible and the icon's
// parts lie in its place as shape layers. Everything is worked out when the change is made and handed to Core Animation as
// one group per layer, all with one beginning and one end and filling backwards: no frame shows the end first, and it is
// over by itself. Where it stands at a moment is reckoned, not read from the screen, so a change in the middle goes on from
// there. Movement reduced: the ink's crossfade alone.

@MainActor
final class LiveIcon: NSView {
    private(set) var name: String
    private(set) var ink: NSColor
    let size: CGFloat
    private let still = Still()
    private var runs: [Run] = []
    private var layers: [CALayer] = []

    init(_ name: String, size: CGFloat = 16, ink: NSColor = DT.ink2) {
        self.name = name; self.size = size; self.ink = ink
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        layer?.masksToBounds = false
        still.icon = self
        still.wantsLayer = true
        still.frame = bounds
        still.autoresizingMask = [.width, .height]
        addSubview(still)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); stop() }
    override func viewDidHide() { super.viewDidHide(); stop() }
    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { stop() } }

    enum Act { case goesOn, plays, rests }

    /// Another ink: over `time` when it can be seen, else at once; and what the icon itself does.
    func set(ink to: NSColor, _ act: Act = .goesOn, over time: TimeInterval = DT.Motion.turn) {
        guard to != ink || act != .goesOn else { return }
        let was = colour(ink)
        ink = to
        still.needsDisplay = true
        change { now in
            let old = self.runs.last { $0.name == self.name }
            var r = Run(name: self.name, begins: now, fades: MMotion.reduceMotion ? min(time, DT.Motion.quick) : time)
            r.ink = (old?.shade(now) ?? was, self.colour(to))
            r.strength = (old?.strong(now) ?? 1, 1)
            r.aside = old?.aside ?? 0
            self.move(&r, after: old, now, act)
            return self.runs.filter { $0.name != self.name } + [r]
        }
    }

    /// `other` comes in its place, moving, while this one goes; from the right when it stands later in `order`, as the lists do.
    func turn(into other: String, ink to: NSColor? = nil, order: [String] = []) {
        guard other != name else { return }
        let was = colour(ink), old = name
        name = other
        ink = to ?? ink
        still.needsDisplay = true
        if other == old + Self.filled || old == other + Self.filled { fill(other, from: old, was); return }
        change { now in
            let calm = MMotion.reduceMotion
            let going = self.runs.last { $0.name == old }, back = self.runs.last { $0.name == other }
            let way: CGFloat = calm ? 0 : (order.firstIndex(of: other) ?? 1) > (order.firstIndex(of: old) ?? 0) ? 1 : -1
            let shade = going?.shade(now) ?? was
            var a = Run(name: old, begins: now, fades: DT.Motion.press)
            a.ink = (shade, shade)
            a.strength = (going?.strong(now) ?? 1, 0)
            a.aside = -way * Self.beside
            self.move(&a, after: going, now, .rests)
            var b = Run(name: other, begins: now, fades: DT.Motion.quick)
            b.ink = (back?.shade(now) ?? shade, self.colour(self.ink))
            b.strength = (back?.strong(now) ?? 0, 1)
            b.aside = way * Self.beside
            self.move(&b, after: back, now, .plays)
            return [a, b]
        }
    }
    private static let filled = "-filled"
    /// The outlined one is there all the time, and the filled one comes or goes over it; both move as the new one does.
    private func fill(_ new: String, from old: String, _ was: CGColor) {
        change { now in
            let on = new.hasSuffix(Self.filled), thin = on ? old : new, full = on ? new : old
            let seen = self.runs.last { $0.name == old }, shade = seen?.shade(now) ?? was, here = self.runs.last { $0.name == full }
            var both = [Run(name: thin, begins: now, fades: DT.Motion.quick), Run(name: full, begins: now, fades: DT.Motion.quick)]
            for i in both.indices {
                both[i].ink = (shade, self.colour(self.ink))
                self.move(&both[i], after: self.runs.last { $0.name == both[i].name } ?? seen, now, .plays, as: new)
            }
            // where it was going if it is on its way, else where it stood
            both[1].strength = (here?.strong(now) ?? (on ? 0 : 1), on ? 1 : 0)
            return both
        }
    }
    /// How far beside its place an icon comes from.
    private static let beside: CGFloat = 4

    // MARK: One movement

    /// One icon from now until it is at rest.
    private struct Run {
        let name: String
        /// When the ink and the strength begin to change, and for how long they do.
        var begins: CFTimeInterval
        let fades: Double
        var ink: (from: CGColor, to: CGColor) = (.black, .black)
        var strength: (from: CGFloat, to: CGFloat) = (1, 1)
        /// Where it is while it has no strength.
        var aside: CGFloat = 0
        var move: LiveMove?
        /// When that began: earlier, when only the ink has changed since.
        var moves: CFTimeInterval = 0
        var plays = false
        /// What the numbers were when it began, beyond what the movement begins with.
        var off: [CGFloat] = []

        init(name: String, begins: CFTimeInterval, fades: Double) { self.name = name; self.begins = begins; self.fades = fades }
        var ends: CFTimeInterval { max(begins + fades, move.map { moves + $0.time } ?? 0) }
        private func faded(_ now: CFTimeInterval) -> CGFloat { let k = CGFloat(min(1, max(0, (now - begins) / fades))); return k * k * (3 - 2 * k) }
        func numbers(_ now: CFTimeInterval) -> [CGFloat]? {
            guard let move else { return nil }
            let k = CGFloat(min(1, max(0, (now - moves) / move.time))), home = pow(1 - k, 3) * (1 + 3 * k)
            return zip(move.play(plays ? k : 1), off).map { $0 + $1 * home }
        }
        func shade(_ now: CFTimeInterval) -> CGColor {
            let k = faded(now), a = ink.from.components ?? [], b = ink.to.components ?? []
            guard a.count == 4, b.count == 4 else { return ink.to }
            return CGColor(colorSpace: ArtCanvas.space, components: zip(a, b).map { $0 + ($1 - $0) * k }) ?? ink.to
        }
        func strong(_ now: CFTimeInterval) -> CGFloat { strength.from + (strength.to - strength.from) * faded(now) }
    }

    private static var moves: [String: LiveMove?] = [:]
    private static func move(_ name: String, _ size: CGFloat) -> LiveMove? {
        guard size <= 18 else { return nil }
        if let m = moves[name] { return m }
        let g = Art.glyph(name, size: size), m = g.flatMap { g in g.line.flatMap { l in g.dark.flatMap { LiveMove.of(name, line: l, dark: $0) } } }
        moves[name] = .some(m)
        return m
    }

    private func move(_ r: inout Run, after old: Run?, _ now: CFTimeInterval, _ act: Act, as other: String? = nil) {
        guard !MMotion.reduceMotion, var m = Self.move(r.name, size) else { return }
        if let other, other != r.name, let o = Self.move(other, size) { m = m.going(as: o) }
        let n = old?.numbers(now), moves = n?.contains { abs($0) > 0.001 } ?? false
        if act == .goesOn {
            guard let old, old.move != nil, old.moves + m.time > now else { return }
            (r.move, r.moves, r.plays, r.off) = (old.move, old.moves, old.plays, old.off)
            return
        }
        guard act == .plays || moves else { return }
        (r.move, r.moves, r.plays) = (m, now, act == .plays)
        let first = m.play(act == .plays ? 0 : 1)
        // from rest it begins as it says (what begins elsewhere can't be seen there), from the middle where it is
        r.off = moves ? zip(n!, first).map { $0 - $1 } : first.map { _ in 0 }
    }

    private func change(_ make: (CFTimeInterval) -> [Run]) {
        let now = CACurrentMediaTime()
        // Core Animation began when it was handed the change, not when it was worked out
        if !runs.isEmpty, let l = still.layer, let a = l.animation(forKey: Self.key), a.beginTime > 0 {
            let late = l.convertTime(a.beginTime, to: nil) - asked
            if late > 0 { for i in runs.indices { runs[i].begins += late; runs[i].moves += late }; asked += late }
        }
        runs.removeAll { $0.ends <= now }
        guard MMotion.canAnimate(self), colour(ink).components?.count == 4 else { stop(); return }
        runs = make(now)
        asked = now
        play(now)
    }
    /// When the running groups were made.
    private var asked: CFTimeInterval = 0

    /// At once as it is at rest.
    private func stop(redraws: Bool = true) {
        runs = []
        layers.forEach { $0.removeFromSuperlayer() }
        layers = []
        still.layer?.removeAnimation(forKey: Self.key)
        if redraws { still.needsDisplay = true }
    }

    // MARK: Layers

    static let key = "live.icon"
    private static let whole: CGPath = CGPath(rect: CGRect(x: -16, y: -16, width: 48, height: 48), transform: nil)

    private func play(_ now: CFTimeInterval) {
        guard let host = layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // they can't be seen any more by then; only so that nothing is kept
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { if let self, self.asked == now { self.stop(redraws: false) } } }
        defer { CATransaction.commit() }
        layers.forEach { $0.removeFromSuperlayer() }
        layers = []
        let all = (runs.map(\.ends).max() ?? now) - now, steps = max(2, Int((all * 75).rounded(.up)))
        let times = (0...steps).map { Double($0) / Double(steps) }
        // where MIcon.draw puts it
        let k = window?.backingScaleFactor ?? 2, at = CGPoint(x: ((bounds.midX - size / 2) * k).rounded(.down) / k, y: ((bounds.midY - size / 2) * k).rounded(.down) / k)
        func track(_ path: String, _ v: [Any]) -> CAKeyframeAnimation {
            let a = CAKeyframeAnimation(keyPath: path)
            a.values = v; a.keyTimes = times.map { NSNumber(value: $0) }; a.duration = all
            return a
        }
        func add(_ l: CALayer, _ list: [CAAnimation]) {
            let g = CAAnimationGroup()
            g.animations = list
            g.duration = all
            g.fillMode = .backwards
            l.add(g, forKey: Self.key)
        }
        for r in runs {
            let moments = times.map { now + $0 * all }
            let poses = r.move == nil ? [pieces(r, now)] : moments.map { pieces(r, $0) }
            guard let last = poses.last, !last.isEmpty else { continue }
            let icon = CALayer()
            icon.frame = CGRect(origin: at, size: CGSize(width: size, height: size))
            // invisible at rest: only the movement shows it
            icon.opacity = 0
            host.addSublayer(icon)
            layers.append(icon)
            var whole = [track("opacity", moments.map { NSNumber(value: Double(r.strong($0))) })]
            if r.aside != 0 { whole.append(track("position.x", moments.map { NSNumber(value: Double(icon.position.x + r.aside * (1 - r.strong($0)))) })) }
            add(icon, whole)
            let shades = moments.map { r.shade($0) }
            for i in last.indices {
                let l = shape(last[i].path)
                l.fillColor = shades.last
                icon.addSublayer(l)
                var list = [track("fillColor", shades)]
                if r.move != nil { list.append(track("path", poses.map { $0[i].path })) }
                if poses.contains(where: { $0[i].alpha != 1 }) { list.append(track("opacity", poses.map { NSNumber(value: Double($0[i].alpha)) })) }
                if last[i].cut != nil {
                    let holes = poses.map { p -> CGPath in let c = CGMutablePath(); c.addPath(Self.whole); if let h = p[i].cut { c.addPath(h) }; return c }
                    let m = shape(holes.last!)
                    m.fillRule = .evenOdd
                    l.mask = m
                    add(m, [track("path", holes)])
                }
                add(l, list)
            }
        }
        if let l = still.layer { add(l, [track("opacity", times.map { _ in NSNumber(value: 0) })]) }
    }
    private func shape(_ p: CGPath) -> CAShapeLayer {
        let l = CAShapeLayer()
        l.contentsScale = window?.backingScaleFactor ?? 2
        l.anchorPoint = .zero
        l.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
        l.position = .zero
        l.path = p
        return l
    }
    /// Its parts at a moment, `size` large.
    private func pieces(_ r: Run, _ s: CFTimeInterval) -> [LiveMove.Piece] {
        guard let move = r.move, let n = r.numbers(s) else {
            guard let g = Art.glyph(r.name, size: size) else { return [] }
            return [g.dark, g.line].compactMap { $0.map { LiveMove.Piece(path: scaled($0, g.grid)) } }
        }
        return move.pieces(n).map { LiveMove.Piece(path: scaled($0.path, 16), alpha: $0.alpha, cut: $0.cut.map { scaled($0, 16) }) }
    }
    private func scaled(_ p: CGPath, _ grid: CGFloat) -> CGPath {
        var t = CGAffineTransform(scaleX: size / grid, y: size / grid)
        return size == grid ? p : p.copy(using: &t) ?? p
    }
    private func colour(_ c: NSColor) -> CGColor {
        let out = MOverlayPaint.cg(c, for: self)
        return out.converted(to: ArtCanvas.space, intent: .defaultIntent, options: nil) ?? out
    }

    /// The plain drawing.
    private final class Still: NSView {
        weak var icon: LiveIcon?
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { if let icon { MDraw.icon(icon.name, size: icon.size, color: icon.ink, in: bounds) } }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}
