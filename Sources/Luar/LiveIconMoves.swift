import CoreGraphics

// What an icon does when it is chosen, once. A movement is a few numbers that are all zero at rest, how they run while it
// plays, and the icon's own shapes for them: at zero exactly the drawing in Resources/Art. LiveIcon plays them
// (ComponentsLiveIcon.swift). A new one: put it into `of`, keep the number and the kind of points of a shape the same for
// every pose, and nothing else has to know.

struct LiveMove {
    /// Its own shapes, going as another one goes.
    func going(as other: LiveMove) -> LiveMove { LiveMove(time: other.time, play: other.play, pieces: pieces) }

    /// One shape in the icon's ink, on its grid of 16, y down.
    struct Piece {
        var path: CGPath, alpha: CGFloat = 1
        /// Not drawn there: where something else passes in front.
        var cut: CGPath?
    }
    let time: Double
    /// 0...1 to the numbers. It ends with zeros; it may begin elsewhere when what it begins with can't be seen.
    let play: (CGFloat) -> [CGFloat]
    let pieces: ([CGFloat]) -> [Piece]

    /// For a drawing's two paths (`Art.Glyph`), nil for one that has no movement or isn't drawn as it was.
    static func of(_ name: String, line: CGPath, dark: CGPath) -> LiveMove? {
        let l = line.contours, d = dark.contours
        switch name {
        case "folder": return l.count == 1 && d.count == 2 ? folder(flap: l[0], back: d) : nil
        case "inbox": return l.count == 4 && d.count == 1 ? tray(lines: l, dip: d[0]) : nil
        case "pin": return pin(line, dark, goesIn: false)
        case "pin-filled": return pin(line, dark, goesIn: true)
        default: return nil
        }
    }

    // MARK: Projects: the folder opens, a sheet looks out of it, and it settles

    /// Numbers: how far the front has tipped, how far the sheet is out.
    private static func folder(flap: CGPath, back: [CGPath]) -> LiveMove {
        let down: CGFloat = 2.2, out: CGFloat = 0.8, edge: CGFloat = 6.5
        return LiveMove(time: 0.34, play: { t in
            [bump(t, up: 0.40, from: 0, to: 1), bump(t, up: 0.36, from: 0.10, to: 0.94)]
        }, pieces: { n in
            let dy = down * n[0], dx = out * n[0]
            // the front keeps its foot; its upper edge comes forward, as thick as it was
            let front = flap.moved { p in
                let k = min(1, max(0, (13 - p.y) / 5.8))
                return CGPoint(x: p.x + dx * k, y: p.y + dy * k)
            }
            // and the back is seen further down behind it
            let behind = CGMutablePath()
            for b in back { behind.addPath(b.moved { p in CGPoint(x: p.x, y: p.y > 5.9 ? p.y + dy : p.y) }) }
            // the sheet is light on the dark back: an opening in it, down to the front's edge
            let foot = edge + dy, h = max(0, 2.9 * n[1])
            return [Piece(path: behind, cut: box(6.3 + dx * 0.5, foot - h, 6.1, h, 0.5)), Piece(path: front)]
        })
    }

    // MARK: Inbox: a sheet drops into the tray, which gives a hair

    /// Numbers: how high the sheet is over the slot, how much of it is there, how far the tray has given.
    private static func tray(lines: [CGPath], dip: CGPath) -> LiveMove {
        let slot: CGFloat = 9, high: CGFloat = 10.4
        return LiveMove(time: 0.34, play: { t in
            let fall = min(1, t / 0.62)
            return [high * (1 - pow(fall, 1.8)), t >= 1 ? 0 : min(1, t / 0.16), bump(t, up: 0.12, from: 0.52, to: 1)]
        }, pieces: { n in
            let give = 0.6 * n[2], top = slot - n[0], sheet = (x: CGFloat(5.3), w: CGFloat(5.4), h: CGFloat(3.8))
            let foot = min(slot + 0.2, top + sheet.h), h = max(0, foot - top)
            func low(_ p: CGPath) -> CGPath { p.moved { CGPoint(x: $0.x, y: $0.y + give) } }
            // it comes down in front of the tray's far edge
            let air = 0.95 * n[1], clear = box(sheet.x - air, top - air, sheet.w + 2 * air, h > 0.3 ? h + 2 * air : 0, 0.8)
            return lines[0...1].map { Piece(path: low($0), cut: clear) } + lines[2...].map { Piece(path: low($0)) }
                + [Piece(path: low(dip)), Piece(path: box(sheet.x, top + give, sheet.w, h, 0.6), alpha: n[1])]
        })
    }

    // MARK: The pin: lifted a little and pushed in, or pulled out

    /// Number: how far it stands off its place, along its own needle; below nothing it is in the paper, and only the part
    /// above that moves. The outlined and the filled one move alike, so that one can come out of the other (`LiveIcon.turn`).
    private static func pin(_ line: CGPath, _ dark: CGPath, goesIn: Bool) -> LiveMove {
        // turned by 33 degrees in the drawing, its point down on the left
        let lean: CGFloat = 33 * .pi / 180, up = CGPoint(x: sin(lean), y: -cos(lean)), tip = CGPoint(x: 4.26, y: 13.75), free: CGFloat = 4.6
        return LiveMove(time: goesIn ? 0.34 : 0.28, play: { t in
            goesIn ? [1.3 * bump(t, up: 0.55, from: 0, to: 0.5) - 1.0 * bump(t, up: 0.24, from: 0.36, to: 1)] : [1.5 * bump(t, up: 0.34, from: 0, to: 1)]
        }, pieces: { n in
            func off(_ p: CGPoint) -> CGPoint {
                let along = (p.x - tip.x) * up.x + (p.y - tip.y) * up.y, d = n[0] < 0 ? n[0] * min(1, max(0, along / free)) : n[0]
                return CGPoint(x: p.x + up.x * d, y: p.y + up.y * d)
            }
            return [Piece(path: dark.moved(off)), Piece(path: line.moved(off))]
        })
    }

    // MARK: Curves and shapes

    /// 0 to 1 and back to 0 between `from` and `to`; `up` is the part of that it takes to rise. Quick out, long home.
    static func bump(_ t: CGFloat, up: CGFloat, from: CGFloat, to: CGFloat) -> CGFloat {
        let x = min(1, max(0, (t - from) / (to - from)))
        if x < up { let k = x / up; return k * k * (3 - 2 * k) }
        let k = (x - up) / (1 - up)
        return 1 - k * k * (3 - 2 * k)
    }
    /// A sheet of paper: always the same four corners, also when it has no height.
    static func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
        let p = CGMutablePath(), ry = min(r, h / 2), rx = min(r, w / 2)
        p.move(to: CGPoint(x: x + rx, y: y))
        p.addLine(to: CGPoint(x: x + w - rx, y: y))
        p.addQuadCurve(to: CGPoint(x: x + w, y: y + ry), control: CGPoint(x: x + w, y: y))
        p.addLine(to: CGPoint(x: x + w, y: y + h - ry))
        p.addQuadCurve(to: CGPoint(x: x + w - rx, y: y + h), control: CGPoint(x: x + w, y: y + h))
        p.addLine(to: CGPoint(x: x + rx, y: y + h))
        p.addQuadCurve(to: CGPoint(x: x, y: y + h - ry), control: CGPoint(x: x, y: y + h))
        p.addLine(to: CGPoint(x: x, y: y + ry))
        p.addQuadCurve(to: CGPoint(x: x + rx, y: y), control: CGPoint(x: x, y: y))
        p.closeSubpath()
        return p
    }
}

extension CGPath {
    /// Its closed shapes, one by one.
    var contours: [CGPath] {
        var all: [CGMutablePath] = []
        applyWithBlock { e in
            let p = e.pointee.points
            if e.pointee.type == .moveToPoint || all.isEmpty { all.append(CGMutablePath()) }
            all[all.count - 1].add(e.pointee.type, p) { $0 }
        }
        return all
    }
    /// The same path with every point put elsewhere.
    func moved(_ f: @escaping (CGPoint) -> CGPoint) -> CGPath {
        let out = CGMutablePath()
        applyWithBlock { out.add($0.pointee.type, $0.pointee.points, f) }
        return out
    }
}
private extension CGMutablePath {
    func add(_ t: CGPathElementType, _ p: UnsafeMutablePointer<CGPoint>, _ f: (CGPoint) -> CGPoint) {
        switch t {
        case .moveToPoint: move(to: f(p[0]))
        case .addLineToPoint: addLine(to: f(p[0]))
        case .addQuadCurveToPoint: addQuadCurve(to: f(p[1]), control: f(p[0]))
        case .addCurveToPoint: addCurve(to: f(p[2]), control1: f(p[0]), control2: f(p[1]))
        default: closeSubpath()
        }
    }
}
