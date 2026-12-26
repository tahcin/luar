import SwiftUI

/// Hand-drawn line helpers: sample a shape into points, nudge each point along its normal with
/// smooth looping noise, then draw a Catmull-Rom curve through them. Changing `seed` redraws the
/// same shape as if inked again — cycling a few seeds gives the "line boil" of hand animation.
enum Hand {
    static func noise(_ u: Double, _ seed: Double) -> Double {
        0.5 * sin(2 * .pi * 2 * u + seed * 12.9898)
            + 0.3 * sin(2 * .pi * 5 * u + seed * 78.233)
            + 0.2 * sin(2 * .pi * 9 * u + seed * 37.719)
    }

    static func closed(_ pts: [CGPoint], amp: CGFloat, seed: Double) -> Path {
        catmull(displace(pts, amp: amp, seed: seed, closed: true), closed: true)
    }

    static func open(_ pts: [CGPoint], amp: CGFloat, seed: Double) -> Path {
        catmull(displace(pts, amp: amp, seed: seed, closed: false), closed: false)
    }

    private static func displace(_ pts: [CGPoint], amp: CGFloat, seed: Double, closed: Bool) -> [CGPoint] {
        let n = pts.count
        guard n > 1, amp > 0 else { return pts }
        return (0..<n).map { i in
            let prev = closed ? pts[(i - 1 + n) % n] : pts[max(i - 1, 0)]
            let next = closed ? pts[(i + 1) % n] : pts[min(i + 1, n - 1)]
            let tx = next.x - prev.x, ty = next.y - prev.y
            let len = max(0.0001, hypot(tx, ty))
            let u = closed ? Double(i) / Double(n) : Double(i) / Double(n - 1) * 0.5
            let k = amp * CGFloat(noise(u, seed))
            return CGPoint(x: pts[i].x + ty / len * k, y: pts[i].y - tx / len * k)
        }
    }

    static func catmull(_ p: [CGPoint], closed: Bool) -> Path {
        var path = Path()
        let n = p.count
        guard n > 1 else { return path }
        path.move(to: p[0])
        for i in 0..<(closed ? n : n - 1) {
            let p0 = closed ? p[(i - 1 + n) % n] : p[max(i - 1, 0)]
            let p1 = p[i]
            let p2 = p[(i + 1) % n]
            let p3 = closed ? p[(i + 2) % n] : p[min(i + 2, n - 1)]
            path.addCurve(to: p2,
                          control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                          control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
        if closed { path.closeSubpath() }
        return path
    }

    static func ellipse(_ r: CGRect, count: Int = 16) -> [CGPoint] {
        (0..<count).map { i in
            let a = Double(i) / Double(count) * 2 * .pi
            return CGPoint(x: r.midX + r.width / 2 * cos(a), y: r.midY + r.height / 2 * sin(a))
        }
    }

    /// A polygon's corners with extra points along each edge, so a hand-drawn line keeps it crisp.
    static func polygon(_ corners: [CGPoint], per: Int) -> [CGPoint] {
        corners.indices.flatMap { i -> [CGPoint] in
            let a = corners[i], b = corners[(i + 1) % corners.count]
            return (0..<per).map { j in
                let t = CGFloat(j) / CGFloat(per)
                return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            }
        }
    }

    /// Points evenly spaced around a rounded rectangle, clockwise from the top-left.
    static func roundedRect(_ r: CGRect, radius: CGFloat, count: Int) -> [CGPoint] {
        let rad = max(0.5, min(radius, min(r.width, r.height) / 2))
        let w = r.width - 2 * rad, h = r.height - 2 * rad, arc = CGFloat.pi / 2 * rad
        let total = 2 * w + 2 * h + 4 * arc
        func corner(_ cx: CGFloat, _ cy: CGFloat, _ a: CGFloat) -> CGPoint { CGPoint(x: cx + rad * cos(a), y: cy + rad * sin(a)) }
        return (0..<count).map { i in
            var d = total * CGFloat(i) / CGFloat(count)
            if d < w { return CGPoint(x: r.minX + rad + d, y: r.minY) }; d -= w
            if d < arc { return corner(r.maxX - rad, r.minY + rad, -.pi / 2 + d / rad) }; d -= arc
            if d < h { return CGPoint(x: r.maxX, y: r.minY + rad + d) }; d -= h
            if d < arc { return corner(r.maxX - rad, r.maxY - rad, d / rad) }; d -= arc
            if d < w { return CGPoint(x: r.maxX - rad - d, y: r.maxY) }; d -= w
            if d < arc { return corner(r.minX + rad, r.maxY - rad, .pi / 2 + d / rad) }; d -= arc
            if d < h { return CGPoint(x: r.minX, y: r.maxY - rad - d) }; d -= h
            return corner(r.minX + rad, r.minY + rad, .pi + d / rad)
        }
    }
}

/// A rounded rectangle that looks inked by hand.
struct HandRect: Shape {
    var radius: CGFloat = 6
    var amp: CGFloat = 0.8
    var seed: Double = 1

    func path(in r: CGRect) -> Path {
        let count = max(20, Int(2 * (r.width + r.height) / 3))
        return Hand.closed(Hand.roundedRect(r, radius: radius, count: count), amp: amp, seed: seed)
    }
}

/// A hand-drawn tick.
struct HandCheck: Shape {
    func path(in r: CGRect) -> Path {
        Hand.open([CGPoint(x: r.minX + r.width * 0.12, y: r.midY + r.height * 0.02),
                   CGPoint(x: r.minX + r.width * 0.4, y: r.maxY - r.height * 0.14),
                   CGPoint(x: r.maxX - r.width * 0.08, y: r.minY + r.height * 0.12)], amp: 0.4, seed: 3)
    }
}
