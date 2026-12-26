import AppKit

// The evening: the drawing at the foot of Usage (the prototype's `evening` in sheets.js). One strand of ink per
// account, as thick as what is left at that minute. Where it goes out there is smoke, where it resets a flame, and
// after that a fresh one, still in outline. Behind it the day ends over Home's hills. It does not move.
//
//   let e = UsageEvening(accounts, nextHour: 5, clock: { minutes in "7:05 pm" })     860 wide, as high as its accounts need
//   e.look(at: minute)                                                  a line at that minute; nil takes it away
//   e.minute(at: x)   UsageEvening.level(account, at: minute)           what the sentence over the line needs

struct EveningAccount: Hashable, Sendable {
    enum Fate: Hashable, Sendable {
        case lasts
        /// Runs out this many minutes from now, before its reset.
        case runsOut(CGFloat)
        case atLimit, loggedOut
        /// All of it is there and nothing has been used: its five hours haven't begun.
        case full
        /// How much is left isn't known, for the reason given. Its reset may be: put it past the evening if it isn't.
        case unknown(String)
    }
    var name: String
    /// What is left now, 0 to 1, and the minutes until its reset, which is also said in words.
    var left: CGFloat, reset: CGFloat, resets: String, fate: Fate
    /// The forecast as a sentence, for VoiceOver.
    var spoken = ""
}

@MainActor final class UsageEvening: ArtView {
    /// The hours ahead, in minutes, and where they lie in the drawing.
    nonisolated static let span: CGFloat = 430, width: CGFloat = 860, from: CGFloat = 144, to: CGFloat = 820
    private(set) var accounts: [EveningAccount]
    private let clock: (CGFloat) -> String
    /// `low`: in a window under 760 high the lanes are closer. `nextHour`: minutes until the next whole hour, so that the
    /// hours along the ground stand where they are.
    private(set) var low: Bool, nextHour: CGFloat
    private let line = CALayer()

    init(_ accounts: [EveningAccount], low: Bool = false, nextHour: CGFloat = 5, clock: @escaping (CGFloat) -> String) {
        self.accounts = accounts; self.low = low; self.nextHour = nextHour; self.clock = clock
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: Self.width, height: Self.height(accounts.count, low: low))))
        line.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull()]
        line.opacity = 0
        layer?.addSublayer(line)
        speak(accounts.map { $0.name + ": " + $0.spoken }.joined(separator: " "))
    }
    override var artSize: CGSize { CGSize(width: Self.width, height: Self.height(accounts.count, low: low)) }
    override func still(scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        ArtCanvas.image(artSize, scale: scale) { Self.paint(accounts, low: low, nextHour: nextHour, clock: clock, dark: appearance.isDarkArt, $0) }
    }
    private struct Key: Hashable { let accounts: [EveningAccount], low: Bool, hours: [CGFloat: String] }
    override func large(dark: Bool) -> Large? {
        let a = accounts, l = low, n = nextHour, said = Dictionary(uniqueKeysWithValues: Self.hours(n).map { ($0, clock($0)) })
        return Large(key: Key(accounts: a, low: l, hours: said)) { Self.paint(a, low: l, nextHour: n, clock: { said[$0] ?? "" }, dark: dark, $0) }
    }
    /// Until its own picture is there it shows that of the one it takes the place of.
    func takeOver(_ e: UsageEvening) { art.contents = e.art.contents }
    func show(_ a: [EveningAccount], low l: Bool? = nil, nextHour n: CGFloat? = nil) {
        guard a != accounts || l ?? low != low || n ?? nextHour != nextHour else { return }
        accounts = a; low = l ?? low; nextHour = n ?? nextHour
        invalidateIntrinsicContentSize()
        speak(a.map { $0.name + ": " + $0.spoken }.joined(separator: " "))
        needsDisplay = true
    }

    /// Pointing: a line at that minute.
    func look(at minute: CGFloat?) {
        guard let minute else { line.opacity = 0; return }
        line.backgroundColor = ArtColours.of(dark: effectiveAppearance.isDarkArt).ink
        line.frame = CGRect(x: Self.x(minute) - 0.75, y: 8, width: 1.5, height: artSize.height - 42)
        line.opacity = 1
    }
    /// The minute under a point of the view, nil outside the hours.
    func minute(at x: CGFloat) -> CGFloat? {
        let f = (x - artFrame.minX - Self.from) / (Self.to - Self.from)
        return f >= 0 && f <= 1 ? f * Self.span : nil
    }

    // MARK: What it shows

    /// How much of an account is left at a minute from now, 0 to 1.
    nonisolated static func level(_ a: EveningAccount, at m: CGFloat) -> CGFloat {
        if m >= a.reset { return 1 }
        switch a.fate {
        case .atLimit, .loggedOut, .unknown: return 0
        case .full: return 1
        case .runsOut(let lasts): return a.left * max(0, 1 - m / max(1, lasts))
        case .lasts: return max(0.06, a.left - (1 - a.left) / max(30, 300 - a.reset) * m)
        }
    }
    nonisolated static func x(_ m: CGFloat) -> CGFloat { from + min(max(0, m), span * 1.12) / span * (to - from) }

    private nonisolated static func measures(_ n: Int, low: Bool) -> (lane: CGFloat, top: CGFloat, floor: CGFloat, many: Bool) {
        let many = n > 4
        return (many ? low ? 21 : 23 : low ? 30 : 36, low ? 32 : 40, low ? 56 : many ? 62 : 84, many)
    }
    nonisolated static func height(_ n: Int, low: Bool) -> CGFloat { let m = measures(n, low: low); return m.top + CGFloat(n) * m.lane + m.floor }

    private struct Still { let ridges: [CGPath], flame, smoke: CGPath }
    private nonisolated static func parts() -> Still? {
        let j = Art.json("evening.json")
        guard let r = (j["ridges"] as? [String])?.compactMap({ Art.path($0) }), r.count == 2, let f = (j["flame"] as? String).flatMap(Art.path), let s = (j["smoke"] as? String).flatMap(Art.path) else { return nil }
        return Still(ridges: r, flame: f, smoke: s)
    }

    /// Whole hours far enough from "Now" to have room beside it, up to the last that still fits.
    nonisolated static func hours(_ next: CGFloat) -> [CGFloat] { stride(from: next < 40 ? next + 60 : next, through: span, by: 60).map { $0 } }

    nonisolated static func paint(_ A: [EveningAccount], low: Bool, nextHour: CGFloat = 5, clock: (CGFloat) -> String, dark: Bool, _ c: CGContext) {
        guard let still = parts() else { return }
        let p = ArtColours.of(dark: dark), k = measures(A.count, low: low), H = height(A.count, low: low), g = H - k.floor, all = CGRect(x: 0, y: 0, width: width, height: H)
        // the evening darkens to the right, and towards the ground
        let tone = mix(p.duskHill3, p.ink3, 0.28)
        func night(_ strength: CGFloat) {
            c.saveGState()
            c.setAlpha(strength)
            c.beginTransparencyLayer(in: all, auxiliaryInfo: nil)
            c.drawLinearGradient(CGGradient(colorsSpace: ArtCanvas.space, colors: [tone.copy(alpha: 0)!, tone.copy(alpha: 0.42)!] as CFArray, locations: [0.25, 1])!, start: .zero, end: CGPoint(x: width, y: 0), options: [.drawsAfterEndLocation])
            c.setBlendMode(.destinationIn)
            // a mask's black to white, as a browser weighs it
            let steps = 24, stops = (0...steps).map { CGFloat($0) / CGFloat(steps) }
            c.drawLinearGradient(CGGradient(colorsSpace: ArtCanvas.space, colors: stops.map { CGColor(gray: 0, alpha: $0) } as CFArray, locations: stops)!, start: .zero, end: CGPoint(x: 0, y: H * 0.55), options: [.drawsAfterEndLocation])
            c.endTransparencyLayer()
            c.restoreGState()
        }
        night(1)
        c.setFillColor(p.duskSun); c.fillEllipse(in: CGRect(x: x(66) - 34, y: g + 17 - 34, width: 68, height: 68))
        for (path, colour) in zip(still.ridges, [p.duskHill1, p.duskHill3]) {
            c.saveGState(); c.clip(to: all); c.translateBy(x: 0, y: g); c.setFillColor(colour); c.addPath(path); c.fillPath(); c.restoreGState()
        }
        night(0.6)

        func wobble(_ x: CGFloat, _ s: CGFloat) -> CGFloat { sin(x * 0.043 + s * 2.1) * 0.5 + sin(x * 0.017 + s) * 0.6 }
        func strand(_ a: EveningAccount, _ i: Int, _ f: CGFloat, _ t: CGFloat, _ y: CGFloat) -> CGPath {
            var xs = Array(stride(from: x(f), to: x(t), by: 6)); xs.append(x(t))
            let half = xs.map { v -> CGFloat in
                let m = (v - from) / (to - from) * span, l = level(a, at: f > 0 ? max(m, f) : min(m, t - 0.01))
                return l <= 0.001 ? 0 : 0.6 + l * (k.many ? 2.8 : 4)
            }
            let s = CGFloat(i), up = zip(xs, half).map { CGPoint(x: $0, y: y + wobble($0, s) - $1) }, down = zip(xs, half).map { CGPoint(x: $0, y: y + wobble($0 + 90, s + 3) * 0.7 + $1) }.reversed()
            let path = CGMutablePath(); path.addLines(between: up + down); path.closeSubpath()
            return path
        }
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ colour: CGColor, _ side: CGFloat = 0, on paper: CGColor? = nil) {
            var at: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size), NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour]
            func set() {
                let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: at)), w = CTLineGetTypographicBounds(l, nil, nil, nil)
                c.textPosition = CGPoint(x: x - w * side, y: 0)
                CTLineDraw(l, c)
            }
            c.saveGState()
            c.setShouldSmoothFonts(false)
            c.translateBy(x: 0, y: y); c.scaleBy(x: 1, y: -1); c.textMatrix = .identity
            if let paper {                                    // clears a place for itself
                c.setStrokeColor(paper); c.setLineWidth(12); c.setLineJoin(.round)
                at[NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)] = true
                at[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = nil
                c.setTextDrawingMode(.stroke); set(); c.setTextDrawingMode(.fill); c.setFillColor(colour)
            }
            set()
            c.restoreGState()
        }
        func gap(_ x0: CGFloat, _ x1: CGFloat, _ y: CGFloat, early: Bool = false) {
            guard x1 > x0 else { return }
            c.saveGState()
            c.setStrokeColor(early ? p.needs : p.ink3); c.setLineWidth(early ? 2 : 1.5); c.setLineCap(.round); c.setLineDash(phase: 0, lengths: [0.1, 6])
            c.move(to: CGPoint(x: x0, y: y)); c.addLine(to: CGPoint(x: x1, y: y)); c.strokePath()
            c.restoreGState()
        }
        for (i, a) in A.enumerated() {
            let y = k.top + (CGFloat(i) + 0.5) * k.lane, end = x(a.reset)
            text(a.name.count > 13 ? a.name.prefix(12) + "…" : a.name, 40, y + 4.5, 13, p.ink)
            if a.fate == .loggedOut { gap(from, to, y); text("Log in to see this", from, y + 4.5, 12, p.ink2, on: p.pop); continue }
            if a.fate == .atLimit { gap(from, end, y) }
            if case .unknown(let why) = a.fate {
                gap(from, a.reset < span ? end : to, y)
                // short of its flame there is no room for words
                if end - from > 150 { text(why, from, y + 4.5, 12, p.ink2, on: p.pop) }
            }
            if a.fate == .full {
                let all = strand(a, i, 0, span * 1.12, y)
                // open at both ends: it comes from before now
                c.saveGState(); defer { c.restoreGState() }
                c.clip(to: CGRect(x: from + 1, y: 0, width: width, height: H))
                c.addPath(all); c.setFillColor(p.pop.copy(alpha: 0.6)!); c.fillPath()
                c.addPath(all); c.setStrokeColor(p.ink3.copy(alpha: 0.6)!); c.setLineWidth(1); c.strokePath()
                continue
            }
            if a.reset < span {
                let fresh = strand(a, i, a.reset, span * 1.12, y)
                c.addPath(fresh); c.setFillColor(p.pop.copy(alpha: 0.6)!); c.fillPath()
                c.addPath(fresh); c.setStrokeColor(p.ink3.copy(alpha: 0.6)!); c.setLineWidth(1); c.strokePath()
            }
            if case .runsOut(let lasts) = a.fate {
                c.addPath(strand(a, i, 0, lasts, y)); c.setFillColor(p.ink); c.fillPath()
                gap(x(lasts) + 5, end - 4, y, early: true)
                c.saveGState(); c.translateBy(x: x(lasts) + 2, y: y - 2); c.addPath(still.smoke); c.setStrokeColor(p.needs); c.setLineWidth(1.75); c.setLineCap(.round); c.strokePath(); c.restoreGState()
            } else if a.fate == .lasts { c.addPath(strand(a, i, 0, a.reset, y)); c.setFillColor(p.ink); c.fillPath() }
            if a.reset < span {
                c.saveGState()
                c.translateBy(x: end, y: y + (k.many ? 4 : 5)); let z: CGFloat = k.many ? 0.72 : 1; c.scaleBy(x: z, y: z)
                c.setFillColor(p.duskSun); c.fillEllipse(in: CGRect(x: -15, y: -24, width: 30, height: 30))
                c.addPath(still.flame); c.setFillColor(p.ink); c.fillPath()
                c.restoreGState()
                text(a.resets, end + 19, y - (k.many ? 6.5 : 9), 12, p.ink2)
            }
        }
        text("Now", x(0), H - 16, 12, p.ink)
        for m in hours(nextHour) { text(clock(m), x(m), H - 16, 12, p.ink, m > span - 20 ? 1 : 0.5) }
    }
    private nonisolated static func mix(_ a: CGColor, _ b: CGColor, _ t: CGFloat) -> CGColor {
        let u = a.components ?? [0, 0, 0, 1], v = b.components ?? [0, 0, 0, 1]
        return CGColor(srgbRed: u[0] + (v[0] - u[0]) * t, green: u[1] + (v[1] - u[1]) * t, blue: u[2] + (v[2] - u[2]) * t, alpha: 1)
    }
}
