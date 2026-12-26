import AppKit

// The lantern: the state mark of a session (docs/REDESIGN.md, "The lantern"), drawn as in the prototype's
// lantern.js. One drawing function takes eight numbers; a state is a set of those numbers, so every change is the
// same thing: going from the numbers it has now to the ones it should have.
//
// Outline means resting, solid means running, orange means you: a working lantern is filled with ink and the flame is
// cut out of it, so whatever is behind shows through.
//
//   let mark = LanternView(.working, size: 16)      LanternView(.working, small: true) for a subagent (12 pt)
//   mark.set(.needs)                                moves once into the state, from whatever is on screen now
//   mark.nudge()                                    the flame sways once: Claude did something new
//   LanternView(.working, size: 30, cord: 15)       the session header's: hung from the pane's top edge
//   LanternString([.done, .working], size: 96)      several on one string; `lanterns` are LanternViews
//   Lantern.menuBarImage(.glowing, dark: true)      the menu bar's
//
// At rest a lantern is one still image that lanterns of the same state share.

enum LanternState: String, CaseIterable {
    case idle, working, needs, stopped, done, seen, resting

    /// What is said aloud, and what a tooltip says.
    var words: String {
        switch self {
        case .idle: return "Ready"
        case .working: return "Working"
        case .needs: return "Needs you"
        case .stopped: return "Stopped"
        case .done, .seen: return "Done"
        case .resting: return "Resting"
        }
    }
    /// How long the change into this state takes.
    var arrives: Double {
        switch self {
        case .idle: return 0.20
        case .working: return 0.24
        case .needs, .done: return 0.32
        case .stopped, .resting: return 0.28
        case .seen: return 0.16
        }
    }
    var numbers: LanternNumbers {
        switch self {
        case .idle: return LanternNumbers(ribs: 1, ink: 0.62)
        case .working: return LanternNumbers(flame: 1)
        case .needs: return LanternNumbers(glow: 1, halo: 1)
        case .stopped: return LanternNumbers(glow: 1, tear: 1)
        case .done: return LanternNumbers(tick: 1)
        case .seen: return LanternNumbers(tick: 1, ink: 0.5)
        case .resting: return LanternNumbers(fold: 1, ribs: 1, ink: 0.55)
        }
    }
}

/// Fold flat, flame, glow, light around it, tear, tick, ribs, strength of the ink; and what only a movement uses:
/// the flame's sway, the lantern's tilt in degrees, and how far a wisp of smoke has risen.
struct LanternNumbers: Equatable {
    var fold: CGFloat = 0, flame: CGFloat = 0, glow: CGFloat = 0, halo: CGFloat = 0, tear: CGFloat = 0, tick: CGFloat = 0, ribs: CGFloat = 0, ink: CGFloat = 1
    var sway: CGFloat = 0, tilt: CGFloat = 0, smoke: CGFloat = 0

    static let parts: [WritableKeyPath<LanternNumbers, CGFloat>] = [\.fold, \.flame, \.glow, \.halo, \.tear, \.tick, \.ribs, \.ink]

    /// A flame still catching, 0 to 1: between ready and working, no state of its own (the first run, while something is
    /// being fetched).
    static func catching(_ f: CGFloat) -> LanternNumbers {
        let a = LanternState.idle.numbers, b = LanternState.working.numbers
        var out = LanternNumbers()
        for k in parts { out[keyPath: k] = a[keyPath: k] + (b[keyPath: k] - a[keyPath: k]) * min(1, max(0, f)) }
        return out
    }

    /// Part of the way (`u`, 0 to 1) to another state. What leaves goes first and what arrives comes after; the
    /// paper itself, its light and its ink take the whole time.
    func toward(_ b: LanternNumbers, _ u: CGFloat) -> LanternNumbers {
        func ease(_ t: CGFloat) -> CGFloat { 1 - pow(1 - min(1, max(0, t)), 3) }
        var out = LanternNumbers()
        for k in Self.parts {
            let from = self[keyPath: k], to = b[keyPath: k]
            let t = k == \.fold || k == \.glow || k == \.ink ? ease(u) : to < from ? ease(u / 0.5) : ease((u - 0.3) / 0.7)
            out[keyPath: k] = from + (to - from) * t
        }
        return out
    }
}

/// One change under way: everything the numbers depend on, so that they can be asked for at any moment.
struct LanternChange {
    var from: LanternNumbers, to: LanternNumbers, began = 0.0, lasts = 0.0
    var tilt: (began: Double, lasts: Double, by: CGFloat, from: CGFloat)?
    var sway: (began: Double, lasts: Double, from: CGFloat)?
    var smoke: Double?
    static let smokeLasts = 0.62

    var ends: Double {
        max(began + lasts, tilt.map { $0.began + $0.lasts } ?? 0, sway.map { $0.began + $0.lasts } ?? 0, smoke.map { $0 + Self.smokeLasts } ?? 0)
    }
    func numbers(at now: Double) -> LanternNumbers {
        func part(_ t0: Double, _ d: Double) -> CGFloat { d <= 0 ? 1 : CGFloat(min(1, max(0, (now - t0) / d))) }
        var n = from.toward(to, part(began, lasts))
        if let t = tilt { let v = part(t.began, t.lasts); n.tilt = t.by * sin(v * .pi * 2) * pow(1 - v, 1.1) + t.from * pow(1 - v, 3) }
        if let s = sway { let v = part(s.began, s.lasts); n.sway = sin(v * .pi * 2) * (1 - v) + s.from * pow(1 - v, 3) }
        if let s = smoke { n.smoke = part(s, Self.smokeLasts) }
        return n
    }
}

// MARK: - The drawing

enum Lantern {
    /// Five optical sizes on a 16 grid: five drawings, not one scaled. `xl`, the first run's, is the same lantern seen
    /// from close by: its lines do not grow as fast as it does.
    enum Tier: Int, CaseIterable {
        case xs, s, m, l, xl
        static func of(_ size: CGFloat) -> Tier { size <= 13 ? .xs : size <= 18 ? .s : size <= 40 ? .m : size < 200 ? .l : .xl }
    }
    /// line, its swell, cap width and height, half width of the paper, its top and bottom, height when folded, ribs
    /// and their weight, handle, whether the line opens where the light falls, whether a glowing lantern keeps its
    /// outline, the flame's height and width, hoops cut into the solid one, tick weight, points to a curve
    private struct Cut {
        let lw, k, cw, ch, rx, y0, y1, fh: CGFloat, ribs: Int, rw, bail: CGFloat, open, edge: Bool, fl, fw, cut, tw: CGFloat, n: Int
    }
    private static let cuts: [Cut] = [
        Cut(lw: 1.65, k: 0, cw: 5.6, ch: 2, rx: 6.2, y0: 3.7, y1: 12.5, fh: 3.6, ribs: 1, rw: 0.8, bail: 0, open: false, edge: false, fl: 0.66, fw: 1.1, cut: 0, tw: 2.05, n: 8),
        Cut(lw: 1.32, k: 0.06, cw: 5.2, ch: 1.7, rx: 6.3, y0: 3.8, y1: 12.6, fh: 3.9, ribs: 2, rw: 0.64, bail: 1.5, open: false, edge: false, fl: 0.72, fw: 1, cut: 0, tw: 1.75, n: 9),
        Cut(lw: 1.12, k: 0.14, cw: 5, ch: 1.5, rx: 6.4, y0: 4, y1: 12.8, fh: 4, ribs: 3, rw: 0.5, bail: 2.1, open: true, edge: true, fl: 0.7, fw: 1.02, cut: 0, tw: 1.5, n: 14),
        Cut(lw: 0.62, k: 0.24, cw: 4.6, ch: 1.3, rx: 6.2, y0: 4.4, y1: 13, fh: 3.4, ribs: 4, rw: 0.55, bail: 2.6, open: true, edge: true, fl: 0.7, fw: 0.98, cut: 0.17, tw: 1.15, n: 26),
        Cut(lw: 0.44, k: 0.3, cw: 4.6, ch: 1.2, rx: 6.2, y0: 4.4, y1: 13, fh: 3.4, ribs: 5, rw: 0.52, bail: 2.6, open: true, edge: true, fl: 0.7, fw: 0.98, cut: 0.12, tw: 1, n: 44),
    ]
    /// Where the handle's top is, for hanging one on a string.
    static func hook(_ t: Tier) -> CGFloat { let c = cuts[t.rawValue]; return c.y0 - c.ch - c.bail }

    struct Paint {
        var ink, needs, halo: CGColor
        /// One colour only: no accent and no light around it.
        var plain = false
        /// In a picture it covers what is behind it.
        var paper: CGColor?
        /// Hangs on a string: it keeps its handle and folds upwards.
        var hung = false
    }

    // MARK: The pen
    private typealias P = CGPoint
    private static func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    private static func mix(_ a: P, _ b: P, _ t: CGFloat) -> P { P(x: mix(a.x, b.x, t), y: mix(a.y, b.y, t)) }
    private static func poly(_ p: [P]) -> CGPath { let m = CGMutablePath(); m.addLines(between: p); m.closeSubpath(); return m }
    /// a, then n points along the curve
    private static func curve(_ a: P, _ b: P, _ c: P, _ d: P, _ n: Int) -> [P] {
        var out = [a]
        out.reserveCapacity(n + 1)
        for i in 1...n {
            let t = CGFloat(i) / CGFloat(n), u = 1 - t, w0 = u * u * u, w1 = 3 * u * u * t, w2 = 3 * u * t * t, w3 = t * t * t
            out.append(P(x: w0 * a.x + w1 * b.x + w2 * c.x + w3 * d.x, y: w0 * a.y + w1 * b.y + w2 * c.y + w3 * d.y))
        }
        return out
    }
    /// A line of ink: thicker going down than across, thinner at the ends.
    private static func ink(_ p: [P], _ w: CGFloat, _ k: CGFloat, _ taper: CGFloat = 0) -> CGPath? {
        let n = p.count
        guard n > 1 else { return nil }
        var len = [CGFloat](repeating: 0, count: n)
        for i in 1..<n { len[i] = len[i - 1] + hypot(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y) }
        let all = len[n - 1]
        guard all >= 0.02 else { return nil }
        var a: [P] = [], b: [P] = [], first = (CGFloat(0), CGFloat(0)), last = (CGFloat(0), CGFloat(0))
        a.reserveCapacity(n * 2 + 10); b.reserveCapacity(n)
        for i in 0..<n {
            let q = p[max(0, i - 1)], r = p[min(n - 1, i + 1)], t = atan2(r.y - q.y, r.x - q.x)
            let e = min(len[i], all - len[i]), z = min(2.2, all * 0.4)
            let h = w / 2 * (1 + k * cos(2 * (t - 1.3))) * (taper > 0 && e < z ? 1 - taper * pow(1 - e / z, 1.5) : 1)
            var m: CGFloat = 1
            if i > 0, i < n - 1 { let u = atan2(p[i].y - q.y, p[i].x - q.x); m = min(1.5, 1 / max(0.4, abs(cos(t - u)))) }
            let dx = sin(t) * h * m, dy = cos(t) * h * m
            a.append(P(x: p[i].x + dx, y: p[i].y - dy)); b.append(P(x: p[i].x - dx, y: p[i].y + dy))
            if i == 0 { first = (t, h) }
            last = (t, h)
        }
        func cap(_ p: P, _ t: CGFloat, _ h: CGFloat) -> [P] { (1...5).map { let s = t - .pi / 2 + .pi * CGFloat($0) / 6; return P(x: p.x + cos(s) * h, y: p.y + sin(s) * h) } }
        return poly(a + cap(p[n - 1], last.0, last.1) + b.reversed() + cap(p[0], first.0 + .pi, first.1))
    }
    private static func block(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ r: CGFloat) -> CGPath {
        let m = CGMutablePath()
        m.move(to: P(x: x0 + r, y: y0)); m.addLine(to: P(x: x1 - r, y: y0)); m.addQuadCurve(to: P(x: x1, y: y0 + r), control: P(x: x1, y: y0))
        m.addLine(to: P(x: x1, y: y1 - r)); m.addQuadCurve(to: P(x: x1 - r, y: y1), control: P(x: x1, y: y1))
        m.addLine(to: P(x: x0 + r, y: y1)); m.addQuadCurve(to: P(x: x0, y: y1 - r), control: P(x: x0, y: y1))
        m.addLine(to: P(x: x0, y: y0 + r)); m.addQuadCurve(to: P(x: x0 + r, y: y0), control: P(x: x0, y: y0)); m.closeSubpath()
        return m
    }
    /// Torn paper: it comes away from the bottom, lower on the left than on the right, and leaves the hoops bare.
    private static let rip: [(CGFloat, CGFloat)] = [(0.1, 0.7), (0.24, 0.15), (0.43, 1.15), (0.55, 0.45), (0.66, 0.8), (0.84, -0.1)]
    private static let ripRight: CGFloat = 0.42, ripLeft: CGFloat = 0.68

    // MARK: Numbers in, ink out

    /// Draws on a 16 by 16 grid with y going down.
    static func paint(_ p: LanternNumbers, _ tier: Tier, _ paint: Paint, _ c: CGContext) {
        let T = cuts[tier.rawValue], cx: CGFloat = 8, H = T.y1 - T.y0, h = mix(H, T.fh, p.fold)
        let yc = mix((T.y0 + T.y1) / 2, paint.hung ? T.y0 + T.fh / 2 : 8.1, p.fold), y0 = yc - h / 2, y1 = yc + h / 2
        let rx = mix(T.rx, T.rx * 0.98, p.fold), sw = T.cw / 2 - 0.15, x = rx - T.lw / 2, t = p.tear

        c.saveGState()
        defer { c.restoreGState() }
        if p.tilt != 0 { c.translateBy(x: 8, y: 0.5); c.rotate(by: p.tilt * .pi / 180); c.translateBy(x: -8, y: -0.5) }
        let veiled = p.ink < 0.995
        if veiled { c.setAlpha(p.ink); c.beginTransparencyLayer(auxiliaryInfo: nil) }
        defer { if veiled { c.endTransparencyLayer() } }
        func fill(_ path: CGPath?, _ colour: CGColor, _ alpha: CGFloat = 1) {
            guard let path else { return }
            c.setAlpha(min(1, alpha)); c.setFillColor(colour); c.addPath(path); c.fillPath(); c.setAlpha(1)
        }

        // the right edge of the paper, top to bottom
        let c1 = mix(0.74, 0.97, p.fold), c2 = mix(0.225, 0.04, p.fold)
        let edge = curve(P(x: sw, y: y0), P(x: x * c1, y: y0 + h * 0.02), P(x: x, y: y0 + h * c2), P(x: x, y: yc), T.n)
            + curve(P(x: x, y: yc), P(x: x, y: y1 - h * c2), P(x: x * c1, y: y1 - h * 0.02), P(x: sw, y: y1), T.n).dropFirst()
        func at(_ v: CGFloat) -> P { let f = v * CGFloat(edge.count - 1), i = min(edge.count - 2, Int(f)); return mix(edge[i], edge[i + 1], f - CGFloat(i)) }
        func some(_ side: CGFloat, _ v0: CGFloat, _ v1: CGFloat) -> [P] {
            (0...T.n * 2).map { let q = at(mix(v0, v1, CGFloat($0) / CGFloat(T.n * 2))); return P(x: cx + side * q.x, y: q.y) }
        }
        let right = edge.map { P(x: cx + $0.x, y: $0.y) }, left = edge.map { P(x: cx - $0.x, y: $0.y) }
        let vr = mix(1, ripRight, t), vl = mix(1, ripLeft, t), torn = t > 0.01
        let er = P(x: cx + at(vr).x, y: at(vr).y), el = P(x: cx - at(vl).x, y: at(vl).y)
        let tornEdge = torn ? [er] + rip.map { P(x: mix(er.x, el.x, $0.0), y: mix(er.y, el.y, $0.0) + $0.1 * H * 0.2 * t) } + [el] : []

        // light around it
        if p.halo > 0.01, !paint.plain {
            let r = mix(5, tier == .l || tier == .xl ? 7.6 : 8.4, p.halo)
            fill(CGPath(ellipseIn: CGRect(x: 8 - r, y: yc - r, width: r * 2, height: r * 2), transform: nil), paint.halo, p.halo)
        }
        if let paper = paint.paper { fill(poly(right + left.reversed()), paper) }
        // one colour only: the light is a line around it, so asking and running still differ
        if p.halo > 0.01, paint.plain {
            let r = mix(5.5, 8.5, p.halo)
            c.setAlpha(p.halo); c.setStrokeColor(paint.ink); c.setLineWidth(T.lw * (T.edge ? 0.55 : 0.62))
            c.strokeEllipse(in: CGRect(x: 8 - r, y: yc - r, width: r * 2, height: r * 2)); c.setAlpha(1)
        }
        if p.glow > 0.01 {
            let g = T.lw / 2 * (T.edge ? 0.2 : 1)
            func grow(_ q: P) -> P { let dx = q.x - cx, dy = q.y - yc, l = max(hypot(dx, dy), 0.0001); return P(x: q.x + dx / l * g, y: q.y + dy / l * g * 0.4) }
            let shape = torn ? some(1, 0, vr).map(grow) + tornEdge.dropFirst().dropLast() + some(-1, 0, vl).map(grow).reversed()
                             : right.map(grow) + left.map(grow).reversed()
            fill(poly(shape), paint.plain ? paint.ink : paint.needs, p.glow)
        }
        // ribs: bamboo hoops. They show when the paper is unlit, and press together when it folds
        func ribs(_ alpha: CGFloat, _ colour: CGColor, bareOnly: Bool = false) {
            for i in 1...T.ribs {
                let v = CGFloat(i) / CGFloat(T.ribs + 1), y = y0 + h * v
                if bareOnly, v < 0.7 { continue }
                let half = mix(x * sqrt(max(0.05, 1 - pow((v - 0.5) * 1.55, 2))), x, p.fold) - T.lw * 0.2
                let sag = mix(0.095, 0.02, p.fold) * H * (T.edge ? 1 : 0.7), a = cx - half, b = cx + half
                fill(ink(curve(P(x: a, y: y), P(x: mix(a, b, 0.3), y: y + sag), P(x: mix(a, b, 0.7), y: y + sag), P(x: b, y: y), T.n), T.lw * T.rw, 0), colour, alpha)
            }
        }
        if T.edge, p.glow > 0.01, t < 0.5 { ribs(p.glow * (1 - t) * 0.8, paint.plain ? paint.ink : ArtColours.black) }
        let line = T.edge ? 1 : 1 - p.glow
        // the opening is where light falls on a drawn line; as the paper turns to solid ink it closes, or the ink has two steps there
        let shut = T.open ? min(1, max(0, p.flame) / 0.2) : 1
        if torn {
            if T.edge {
                fill(ink(some(-1, 0.1 * (1 - shut), vl), T.lw, T.k, 0.3), paint.ink, line)
                fill(ink(some(1, 0, vr), T.lw, T.k, 0.2), paint.ink, line)
                fill(ink(tornEdge, T.lw * 0.62, 0), paint.ink, t)
            } else if line > 0.01 {
                fill(ink(some(-1, 0, 1), T.lw, T.k), paint.ink, line)
                fill(ink(some(1, 0, 1), T.lw, T.k), paint.ink, line)
            }
            let bare = T.lw * mix(1, T.edge ? 0.5 : 0.62, t)
            fill(ink(some(-1, vl, 1), bare, 0), paint.ink, T.edge ? 1 : t)
            fill(ink(some(1, vr, 1), bare, 0), paint.ink, T.edge ? 1 : t)
        } else if line > 0.01 {
            if shut < 1, p.fold < 0.5 {
                fill(ink(some(-1, mix(0.2, 0.15, shut), 1), T.lw, T.k, 0.55 * (1 - shut)), paint.ink, line)
                fill(ink(some(-1, 0, mix(0.1, 0.15, shut)), T.lw, T.k, 0.6 * (1 - shut)), paint.ink, line)
            } else { fill(ink(left, T.lw, T.k), paint.ink, line) }
            fill(ink(right, T.lw, T.k), paint.ink, line)
        }
        if p.ribs > 0.01 { ribs(p.ribs, paint.ink) }
        if torn, T.edge { ribs(t, paint.ink, bareOnly: true) }

        // running: the paper turns to solid ink, and the flame is a hole in it. Where there is room the hoops are cut
        // too: light on the ink, dark across the flame
        if p.flame > 0.02 {
            let fh = H * T.fl * mix(0.35, 1, p.flame), by = y1 - H * (T.edge ? 0.14 : 0.13), fw = fh * T.fw, k = p.sway
            func q(_ X: CGFloat, _ Y: CGFloat) -> P { P(x: cx + X * fw + k * pow(max(0, -Y), 1.7) * fw * 0.42, y: by + Y * fh) }
            let m = CGMutablePath()
            func to(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat), _ d: (CGFloat, CGFloat)) { m.addCurve(to: q(d.0, d.1), control1: q(a.0, a.1), control2: q(b.0, b.1)) }
            m.addPath(poly(right + left.reversed()))
            if tier != .xs {
                m.move(to: q(0.05, -1))
                to((0.08, -0.74), (0.42, -0.6), (0.42, -0.28)); to((0.42, -0.07), (0.24, 0), (0, 0)); to((-0.26, 0), (-0.42, -0.1), (-0.42, -0.3))
                to((-0.42, -0.46), (-0.33, -0.57), (-0.23, -0.66)); to((-0.21, -0.55), (-0.16, -0.5), (-0.08, -0.48)); to((-0.13, -0.68), (-0.1, -0.87), (0.05, -1))
            } else {
                m.move(to: q(0.03, -1))
                to((0.1, -0.72), (0.43, -0.58), (0.43, -0.3)); to((0.43, -0.08), (0.25, 0), (0, 0)); to((-0.25, 0), (-0.43, -0.08), (-0.43, -0.3)); to((-0.43, -0.58), (-0.06, -0.68), (0.03, -1))
            }
            m.closeSubpath()
            if T.cut > 0 {                                  // hoops, stopping short of the flame
                for i in 1...T.ribs {
                    let v = CGFloat(i) / CGFloat(T.ribs + 1), y = y0 + h * v, half = x * sqrt(max(0.05, 1 - pow((v - 0.5) * 1.55, 2))) - T.lw * 1.1, sag = 0.095 * H, a = cx - half, b = cx + half
                    let line = curve(P(x: a, y: y), P(x: mix(a, b, 0.3), y: y + sag), P(x: mix(a, b, 0.7), y: y + sag), P(x: b, y: y), T.n)
                    let Y = (y + sag * 0.7 - by) / fh, clear = Y > 0.06 || Y < -1.02 ? 0 : fw * (Y > -0.55 ? 0.46 : 0.46 * max(0, (1 + Y) / 0.45)) + 0.42
                    let parts = clear > 0 ? [line.filter { $0.x < cx - clear }, line.filter { $0.x > cx + clear + k * fw * 0.1 }] : [line]
                    for q in parts { if let l = ink(q, T.cut, 0, 0.6) { m.addPath(l) } }
                }
            }
            c.setAlpha(p.flame < 0.6 ? min(1, p.flame * 1.7) : 1); c.setFillColor(paint.ink); c.addPath(m); c.fillPath(using: .evenOdd); c.setAlpha(1)
        }
        // a brushed tick
        if p.tick > 0.02 {
            let a = P(x: 5.1, y: yc + 0.1), b = P(x: 7.2, y: yc + 2.35), d = T.edge ? P(x: 11.2, y: yc - 2.7) : P(x: 11.3, y: yc - 2.5)
            let l1: CGFloat = 0.32, u = p.tick, w = T.tw * (T.edge ? T.lw / 1.12 * 0.95 + 0.25 : 1)
            fill(ink([a, mix(a, b, min(1, u / l1))], w * (T.edge ? 0.86 : 1), 0), paint.ink)
            if u > l1 { let e = mix(b, d, (u - l1) / (1 - l1)); fill(ink([b, mix(b, e, 0.35), mix(b, e, 0.7), e], w, 0, T.edge ? 0.45 : 0), paint.ink) }
        }
        // wood: two caps and a handle. When the paper tears, the lower one hangs crooked
        let cw = T.cw / 2, ch = T.ch
        fill(block(cx - cw, y0 - ch + 0.1, cx + cw, y0 + 0.1, ch * 0.3), paint.ink)
        c.saveGState()
        if t > 0.01 { c.translateBy(x: cx - cw, y: y1); c.rotate(by: 12 * t * .pi / 180); c.translateBy(x: cw - cx, y: -y1) }
        fill(block(cx - cw, y1 - 0.1, cx + cw, y1 + ch - 0.1, ch * 0.3), paint.ink)
        c.restoreGState()
        if T.bail > 0, paint.hung || p.fold < 0.97 {
            let b = T.bail * (paint.hung ? 1 : 1 - p.fold), w = T.cw * 0.34, y = y0 - ch + 0.2
            fill(ink(curve(P(x: cx - w, y: y), P(x: cx - w, y: y - b * 1.3), P(x: cx + w, y: y - b * 1.3), P(x: cx + w, y: y), T.n), T.lw * (T.edge ? 0.8 : 0.72), 0), paint.ink)
        }
        if p.smoke > 0.01, p.smoke < 0.99 {
            let s = p.smoke, y = y0 - ch - T.bail - 0.6 - s * 2.2
            fill(ink(curve(P(x: cx, y: y), P(x: cx - 1.5, y: y - 1.2), P(x: cx + 1.4, y: y - 2), P(x: cx + 0.1, y: y - 3.4), 8), T.lw * 0.75, 0, 0.5), paint.ink, sin(.pi * s) * 0.8)
        }
    }

    // MARK: Images

    /// How far light, a swing and smoke reach outside the 16 grid.
    static func outset(_ size: CGFloat) -> NSEdgeInsets {
        func u(_ n: CGFloat) -> CGFloat { (n * size / 16).rounded(.up) }
        return NSEdgeInsets(top: u(6), left: u(3), bottom: u(2), right: u(3))
    }
    static func image(_ n: LanternNumbers, size: CGFloat, tier: Tier, paint p: Paint, scale: CGFloat) -> CGImage? {
        let o = outset(size)
        return ArtCanvas.image(CGSize(width: size + o.left + o.right, height: size + o.top + o.bottom), scale: scale) { c in
            c.translateBy(x: o.left, y: o.top)
            c.scaleBy(x: size / 16, y: size / 16)
            paint(n, tier, p, c)
        }
    }

    // MARK: The menu bar

    enum MenuBar: String, CaseIterable {
        case idle, lit, glowing
        var state: LanternState { self == .glowing ? .needs : self == .lit ? .working : .idle }
        /// What VoiceOver says for the whole menu bar item.
        func words(count: Int = 0) -> String { count > 0 ? "\(state.words), \(count)" : state.words }
    }
    /// One colour like its neighbours until something needs you: idle and lit are template images, glowing has the
    /// menu bar's ink (`dark` is the menu bar's own appearance) and the accent.
    @MainActor static func menuBarImage(_ kind: MenuBar, size: CGFloat = 18, dark: Bool, count: Int = 0) -> NSImage {
        let colours = ArtColours.of(dark: dark), lit = kind == .glowing
        var n = kind.state.numbers
        n.ink = 1; n.halo = 0
        let ink = lit ? colours.ink : CGColor(gray: 0, alpha: 1), z = CGSize(width: size, height: size), img = NSImage(size: z)
        for scale in [CGFloat(1), 2] {
            guard let cg = ArtCanvas.image(z, scale: scale, { c in
                c.scaleBy(x: size / 16, y: size / 16)
                paint(n, .s, Paint(ink: ink, needs: colours.needs, halo: colours.needsSoft), c)
            }) else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            rep.size = z
            img.addRepresentation(rep)
        }
        img.isTemplate = !lit
        img.accessibilityDescription = kind.words(count: count)
        return img
    }
}

// MARK: - The view

@MainActor final class LanternView: ArtView {
    private(set) var state: LanternState
    let size: CGFloat, tier: Lantern.Tier, hung, plain: Bool
    /// How much cord shows above it; the view is that much higher, and its top edge is where the cord hangs from.
    let cord: CGFloat
    private var string: CALayer?
    /// What it is a lantern of, said before the state: "Fix the flaky tests, Needs you".
    var subject: String? { didSet { speak() } }
    private var change: LanternChange?

    init(_ state: LanternState = .idle, size: CGFloat = 16, small: Bool = false, hung: Bool = false, plain: Bool = false, cord: CGFloat = 0) {
        self.state = state
        self.size = small ? 12 : size
        tier = small ? .xs : .of(size)
        self.hung = hung || cord > 0; self.plain = plain; self.cord = cord
        super.init(frame: CGRect(x: 0, y: 0, width: self.size, height: self.size + cord))
        if cord > 0 {
            let l = CALayer()
            l.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
            layer?.insertSublayer(l, below: art)
            string = l
        }
        speak()
    }
    private func speak() { speak([subject, state.words].compactMap { $0 }.joined(separator: ", ")) }

    override var artSize: CGSize { CGSize(width: size, height: size) }
    override var artOutset: NSEdgeInsets { Lantern.outset(size) }
    override var intrinsicContentSize: NSSize { NSSize(width: size, height: size + cord) }
    override var artFrame: CGRect {
        guard cord > 0 else { return super.artFrame }
        let s = artScale, o = artOutset, x = ((bounds.width - size) / 2 * s).rounded() / s
        return CGRect(x: x - o.left, y: cord - o.top, width: size + o.left + o.right, height: size + o.top + o.bottom)
    }
    /// 1.5 wide on whole pixels, into the handle by a fifteenth of the lantern.
    static func cordRect(size: CGFloat, cord: CGFloat, at p: CGPoint, scale: CGFloat) -> CGRect {
        let w = (1.5 * scale).rounded()
        return CGRect(x: ((p.x + size / 2) * scale - w / 2).rounded() / scale, y: p.y, width: w / scale, height: cord + size / 15)
    }
    override func showStill() {
        super.showStill()
        string?.backgroundColor = ArtColours.of(dark: effectiveAppearance.isDarkArt).ink
        string?.frame = Self.cordRect(size: size, cord: cord, at: CGPoint(x: art.frame.minX + artOutset.left, y: 0), scale: artScale)
    }
    override func draw(_ dirtyRect: NSRect) {
        if cord > 0, let c = NSGraphicsContext.current?.cgContext {
            c.setFillColor(ArtColours.of(dark: effectiveAppearance.isDarkArt).ink)
            c.fill(Self.cordRect(size: size, cord: cord, at: CGPoint(x: artFrame.minX + artOutset.left, y: 0), scale: artScale))
        }
        super.draw(dirtyRect)
    }
    override func layout() {
        super.layout()
        string?.frame = Self.cordRect(size: size, cord: cord, at: CGPoint(x: artFrame.minX + artOutset.left, y: 0), scale: artScale)
    }
    private func paint(_ a: NSAppearance) -> Lantern.Paint {
        let c = ArtColours.of(dark: a.isDarkArt)
        return Lantern.Paint(ink: c.ink, needs: c.needs, halo: c.needsSoft, plain: plain, hung: hung)
    }
    override func still(scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        ArtCache.shared.image("lantern|\(state.rawValue)|\(size)|\(tier.rawValue)|\(scale)|\(appearance.isDarkArt)|\(hung)\(plain)") {
            Lantern.image(state.numbers, size: size, tier: tier, paint: paint(appearance), scale: scale)
        }
    }

    /// Flows once into the state, from what is on screen now; then holds still.
    func set(_ s: LanternState, animated: Bool = true) {
        guard s != state else { return }
        let was = state, now = CACurrentMediaTime(), live = change.flatMap { $0.ends > now ? $0 : nil }
        let at = live?.numbers(at: now) ?? was.numbers
        state = s
        speak()
        guard animated, mayMove else { change = nil; art.removeAnimation(forKey: ArtFrames.key); showStill(); return }
        var c = LanternChange(from: at, to: s.numbers, began: now, lasts: s.arrives)
        if s == .needs { c.tilt = (now, 0.32, 15, at.tilt) } else if s == .stopped { c.tilt = (now, 0.28, -7, at.tilt) } else { c.tilt = live?.tilt }
        if s == .done, was != .seen { c.smoke = now + 0.09 }
        c.sway = live?.sway
        play(c, now)
    }

    /// The flame sways once. Only while working.
    func nudge() {
        guard state == .working, mayMove else { return }
        let now = CACurrentMediaTime(), n = LanternState.working.numbers
        guard let live = change.flatMap({ $0.ends > now ? $0 : nil }) else {
            // the usual case, many times an hour: from rest the pictures are always the same ones
            let key = "\(size)|\(artScale)|\(effectiveAppearance.isDarkArt)|\(hung)\(plain)\(tier.rawValue)", c = LanternChange(from: n, to: n, sway: (now, 0.42, 0))
            if let same = Self.sways.first(where: { $0.key == key }) { change = c; showStill(); ArtFrames.play(same.frames, over: 0.42, on: art) } else if let made = play(c, now), size <= 40 {
                Self.sways = Array(([(key, made)] + Self.sways).prefix(2))
            }
            return
        }
        var c = live
        c.sway = (now, 0.42, live.sway == nil ? 0 : live.numbers(at: now).sway)
        play(c, now)
    }
    /// The two sizes last seen swaying (a list and a header), about 1 MB at most.
    private static var sways: [(key: String, frames: [CGImage])] = []

    /// Draws the rest of the change and hands it to Core Animation.
    @discardableResult private func play(_ c: LanternChange, _ now: Double) -> [CGImage]? {
        change = c
        showStill()
        let lasts = c.ends - now, scale = artScale, o = artOutset, p = paint(effectiveAppearance)
        let n = ArtFrames.count(lasts, bytesEach: Int((size + o.left + o.right) * (size + o.top + o.bottom) * scale * scale) * 4)
        let frames = (1...n).compactMap { Lantern.image(c.numbers(at: now + lasts * Double($0) / Double(n)), size: size, tier: tier, paint: p, scale: scale) }
        guard frames.count == n else { return nil }
        ArtFrames.play(frames, over: lasts, on: art)
        return frames
    }
    override func viewDidChangeEffectiveAppearance() { art.removeAnimation(forKey: ArtFrames.key); super.viewDidChangeEffectiveAppearance() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { art.removeAnimation(forKey: ArtFrames.key) } }
}

/// Several lanterns on one string, each a LanternView, so `set` and `nudge` work on them one by one.
@MainActor final class LanternString: NSView {
    let lanterns: [LanternView]
    private let string = CAShapeLayer(), size, gap, sag: CGFloat
    private var top: CGFloat { size * 0.12 }

    init(_ states: [LanternState], size: CGFloat = 20, gap: CGFloat? = nil, sag: CGFloat? = nil) {
        self.size = size; self.gap = gap ?? size * 0.7; self.sag = sag ?? size * 0.16
        lanterns = states.map { LanternView($0, size: size, hung: true) }
        super.init(frame: .zero)
        frame.size = intrinsicContentSize
        wantsLayer = true
        layer?.masksToBounds = false
        string.fillColor = nil; string.lineCap = .round
        layer?.addSublayer(string)
        lanterns.forEach(addSubview)
        setAccessibilityRole(.group)
        setAccessibilityLabel(states.count == 1 ? "1 session" : "\(states.count) sessions")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override var intrinsicContentSize: NSSize {
        NSSize(width: CGFloat(lanterns.count) * (size + gap) + gap, height: size + sag + top + 1)
    }
    /// The string's height under each lantern, and where each hangs (its 16 grid's corner).
    static func places(_ n: Int, size: CGFloat, gap: CGFloat, sag: CGFloat) -> [CGPoint] {
        let step = size + gap, w = CGFloat(n) * step + gap, top = size * 0.12, hook = Lantern.hook(.of(size)) * size / 16 * 0.92
        return (0..<n).map { let x = gap + CGFloat($0) * step, u = (x + size / 2) / w; return CGPoint(x: x, y: top + 4 * sag * u * (1 - u) - hook) }
    }
    static func stringPath(width w: CGFloat, size: CGFloat, sag: CGFloat) -> CGPath {
        let p = CGMutablePath(), top = size * 0.12
        p.move(to: CGPoint(x: 0, y: top)); p.addQuadCurve(to: CGPoint(x: w, y: top), control: CGPoint(x: w / 2, y: top + sag * 2))
        return p
    }
    static func stringWidth(_ size: CGFloat) -> CGFloat { max(1, size * 0.035) }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        string.path = Self.stringPath(width: intrinsicContentSize.width, size: size, sag: sag)
        string.lineWidth = Self.stringWidth(size)
        CATransaction.commit()
        let s = window?.backingScaleFactor ?? 2
        for (v, p) in zip(lanterns, Self.places(lanterns.count, size: size, gap: gap, sag: sag)) {
            v.frame = CGRect(x: (p.x * s).rounded() / s, y: (p.y * s).rounded() / s, width: size, height: size)
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override var wantsUpdateLayer: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext, let p = string.path else { return }
        c.addPath(p); c.setStrokeColor(ArtColours.of(dark: effectiveAppearance.isDarkArt).ink.copy(alpha: 0.45)!); c.setLineWidth(string.lineWidth); c.setLineCap(.round); c.strokePath()
    }
    override func updateLayer() {
        string.strokeColor = ArtColours.of(dark: effectiveAppearance.isDarkArt).ink.copy(alpha: 0.45)
    }
}

#if DEBUG
extension Lantern {
    /// By how many points the left side of the paper's outline is nearer to its middle, or further from it, than the right
    /// one, where that is most: along rays between the two caps.
    static func uneven(_ n: LanternNumbers, size: CGFloat, paint p: Paint, scale: CGFloat) -> CGFloat {
        guard let i = image(n, size: size, tier: .of(size), paint: p, scale: scale) else { return .infinity }
        let w = i.width, h = i.height, o = outset(size)
        var a = [UInt8](repeating: 0, count: w * h)
        a.withUnsafeMutableBytes { b in
            let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
            c?.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let t = cuts[Tier.of(size).rawValue], k = size / 16 * scale, cx = (o.left * scale) + 8 * k, cy = (o.top * scale) + (t.y0 + t.y1) / 2 * k
        func edge(_ dx: CGFloat, _ dy: CGFloat) -> CGFloat {
            var r = 9 * k
            while r > 0 {
                let x = Int((cx + dx * r).rounded(.down)), y = Int((cy + dy * r).rounded(.down))
                if x >= 0, y >= 0, x < w, y < h, a[y * w + x] > 127 { return r }
                r -= 0.25
            }
            return 0
        }
        return stride(from: -52.0, through: 52, by: 0.5).map { g in let v = CGFloat(g) * .pi / 180; return abs(edge(-cos(v), sin(v)) - edge(cos(v), sin(v))) }.max()! / scale
    }
}
#endif
