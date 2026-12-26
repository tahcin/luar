import SwiftUI

/// The laptop a busy mascot works at, built as a small 3D model and drawn through a perspective
/// camera that looks slightly down. We see it almost side-on, like `__/`: the base runs from the
/// mascot to the hinge with its keyboard showing, and the lid leans back away from the
/// mascot, so we catch its aluminium back with the account's logo. A soft shadow grounds it.
///
/// Laptop space, in units of the canvas size: `w` runs along the hinge (centred), `d` from the hinge
/// toward the mascot, `u` up. The laptop is turned so the hinge points away from us.
struct LaptopDrawing {
    let accent: Color
    let s: CGFloat
    let minimal: Bool
    let amp: CGFloat
    let boil: Double
    let lineWidth: CGFloat

    static let ink = Color(hex: 0x141413)
    static let metalTop = Color(hex: 0xF1EFE9)
    static let metalBottom = Color(hex: 0xD9D5CB)
    static let edge = Color(hex: 0xBDB8AB)
    static let deck = Color(hex: 0xE6E3DA)
    static let keys = Color(hex: 0xCBC7BC)

    // Model
    var width: CGFloat { minimal ? 0.5 : 0.42 }
    var depth: CGFloat { minimal ? 0.42 : 0.34 }
    var lidLength: CGFloat { minimal ? 0.4 : 0.32 }
    let lidThick: CGFloat = 0.028
    let baseThick: CGFloat = 0.026
    let corner: CGFloat = 0.03
    /// The lid leans back, away from the mascot.
    let recline = 0.32
    /// How far the laptop is turned, and how far the camera looks down (radians).
    let yaw = 0.64
    let pitch = 0.4
    /// Camera distance, for the perspective. Smaller is stronger.
    let distance = 2.2
    /// Where the middle of the hinge lands on the canvas.
    var anchor: CGPoint { CGPoint(x: s * (minimal ? 0.74 : 0.7), y: s * (minimal ? 0.9 : 0.88)) }

    /// The middle of the screen on the canvas, where its light comes from.
    var screenCenter: CGPoint { project(lidPoint(0, 0.55, inset: 0.05)) }

    func draw(_ ctx: inout GraphicsContext) {
        let outline = StrokeStyle(lineWidth: lineWidth * (minimal ? 0.7 : 0.72), lineCap: .round, lineJoin: .round)
        let inner = StrokeStyle(lineWidth: lineWidth * (minimal ? 0.5 : 0.45), lineCap: .round, lineJoin: .round)

        // Contact shadow on the ground.
        if !minimal {
            let footprint = rounded(w: width + 0.06, h: depth + 0.04) { x, y in point(x, y - 0.02, -baseThick) }
            var shadow = ctx
            shadow.addFilter(.blur(radius: s * 0.018))
            shadow.fill(Path { $0.addLines(footprint); $0.closeSubpath() }, with: .color(Self.ink.opacity(0.22)))
        }

        // Base: a rounded slab. Fill the outline of its top and bottom together with the edge colour,
        // then lay the top on it, so the near walls show as the slab's thickness.
        let baseTop = rounded(w: width, h: depth) { x, y in point(x, y, 0) }
        let baseBottom = rounded(w: width, h: depth) { x, y in point(x, y, -baseThick) }
        // The deck's own outline is skipped: it hides under the lid and would thicken the hinge line.
        slab(&ctx, top: baseTop, bottom: baseBottom, topFill: .color(Self.deck), outline: outline, inner: nil, seed: 3)

        // The keyboard, set into the deck.
        if !minimal {
            let keys = Hand.roundedRect(CGRect(x: -(width / 2 - 0.04) * s, y: 0.04 * s, width: (width - 0.08) * s, height: depth * 0.5 * s),
                                        radius: 0.015 * s, count: 32).map { point($0.x / s, $0.y / s, 0) }
            ctx.fill(Hand.closed(keys, amp: 0, seed: 0), with: .color(Self.keys))
        }

        // Lid: the same trick, from its screen side to its back panel.
        let back = rounded(w: width, h: lidLength) { x, y in project(lidPoint(x, y / lidLength)) }
        let front = rounded(w: width, h: lidLength) { x, y in project(lidPoint(x, y / lidLength, inset: lidThick)) }
        let top = project(lidPoint(0, 1)), bottom = project(lidPoint(0, 0))
        let metal = GraphicsContext.Shading.linearGradient(Gradient(colors: [Self.metalTop, Self.metalBottom]), startPoint: top, endPoint: bottom)
        slab(&ctx, top: back, bottom: front, topFill: metal, outline: outline, inner: inner, seed: 7)

        // The logo, laid in the lid's plane so it foreshortens with it.
        let r = minimal ? 0.075 : 0.042
        let logo = (0..<16).map { i -> CGPoint in
            let t = Double(i) / 16 * 2 * .pi
            return project(lidPoint(CGFloat(cos(t) * r), 0.52 + CGFloat(sin(t) * r) / lidLength))
        }
        ctx.fill(Path { $0.addLines(logo); $0.closeSubpath() }, with: .color(accent))
    }

    // MARK: drawing helpers

    /// Draws an extruded shape seen from outside: the hull of both faces in the edge colour, then the
    /// facing side on top. Both outlines are convex, so their hull is the slab's silhouette.
    private func slab(_ ctx: inout GraphicsContext, top: [CGPoint], bottom: [CGPoint], topFill: GraphicsContext.Shading,
                      outline: StrokeStyle, inner: StrokeStyle?, seed: Double) {
        let hull = Hand.closed(dense(Self.hull(top + bottom)), amp: amp * 0.3, seed: boil + seed)
        ctx.fill(hull, with: .color(Self.edge))
        let face = Hand.closed(top, amp: amp * 0.3, seed: boil + seed + 1)
        ctx.fill(face, with: topFill)
        if let inner { ctx.stroke(face, with: .color(Self.ink), style: inner) }
        ctx.stroke(hull, with: .color(Self.ink), style: outline)
    }

    /// Extra points along long straight runs, so the hand-drawn curve through them stays straight.
    private func dense(_ pts: [CGPoint]) -> [CGPoint] {
        let step = s * 0.025
        return pts.indices.flatMap { i -> [CGPoint] in
            let a = pts[i], b = pts[(i + 1) % pts.count]
            let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / step))
            return (0..<n).map { j in
                let t = CGFloat(j) / CGFloat(n)
                return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            }
        }
    }

    /// Points around a rounded rectangle `w` wide and `h` long in some plane, mapped onto the canvas.
    /// x runs -w/2...w/2, y runs 0...h.
    private func rounded(w: CGFloat, h: CGFloat, _ map: (CGFloat, CGFloat) -> CGPoint) -> [CGPoint] {
        // Hand.roundedRect works in points, so round the corners at canvas scale.
        Hand.roundedRect(CGRect(x: -w / 2 * s, y: 0, width: w * s, height: h * s), radius: corner * s, count: minimal ? 24 : 44)
            .map { map($0.x / s, $0.y / s) }
    }

    // MARK: geometry

    /// A point on the base plane at height `u`.
    private func point(_ w: CGFloat, _ d: CGFloat, _ u: CGFloat) -> CGPoint {
        project(world(w, d, u))
    }

    /// A point on the lid: `w` across, `t` from the hinge (0) to the top edge (1). `inset` moves it
    /// through the lid toward the screen side.
    private func lidPoint(_ w: CGFloat, _ t: CGFloat, inset: CGFloat = 0) -> SIMD3<Double> {
        let along = Double(t * lidLength)
        let d = -along * sin(recline) + Double(inset) * cos(recline)
        let u = along * cos(recline) + Double(inset) * sin(recline)
        return world(w, CGFloat(d), CGFloat(u))
    }

    /// Laptop space to world space: x right, y up, z toward the viewer.
    private func world(_ w: CGFloat, _ d: CGFloat, _ u: CGFloat) -> SIMD3<Double> {
        let w = Double(w), d = Double(d)
        return SIMD3(w * cos(yaw) - d * sin(yaw), Double(u), -w * sin(yaw) - d * cos(yaw))
    }

    private func project(_ p: SIMD3<Double>) -> CGPoint {
        let y = p.y * cos(pitch) - p.z * sin(pitch)
        let z = p.z * cos(pitch) + p.y * sin(pitch)
        let f = distance / (distance - z)
        return CGPoint(x: anchor.x + s * CGFloat(p.x * f), y: anchor.y - s * CGFloat(y * f))
    }

    /// Convex hull (monotone chain), clockwise on screen.
    static func hull(_ points: [CGPoint]) -> [CGPoint] {
        let pts = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        guard pts.count > 2 else { return pts }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        var lower: [CGPoint] = [], upper: [CGPoint] = []
        for p in pts {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
            lower.append(p)
        }
        for p in pts.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
            upper.append(p)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }
}
