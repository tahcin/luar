import AppKit

// Accounts. A crest says whose it is, the ring around it how much is used (docs/REDESIGN.md, "Crests everywhere").
// The ten crests are cut like stencils: what is behind shows through the cuts, so they take any ink on any paper.
//
//   CrestView("plum", size: 40)                                    a crest by itself; `printed` for a pass
//   AccountRing("plum", name: "Work", used: 0.38, size: 40)        from 20 pt with its crest, below that the ring alone
//   StampView(.startsHere)                                        "New sessions start here"; `press()` when it is set
//   ring.show(used: 0.8, standing: .early, spoken: "runs out 18 minutes early")

@MainActor enum Crest {
    /// In the order they are given out.
    static let names = all.keys.sorted { place($0) < place($1) }
    private static func place(_ n: String) -> Int { (all[n] as? [String: Any])?["turn"] as? Int ?? 99 }
    static func word(_ name: String) -> String { (all[name] as? [String: Any])?["word"] as? String ?? "" }
    /// The first crest nobody else has.
    static func free(taken: [String]) -> String { names.first { !taken.contains($0) } ?? names[taken.count % names.count] }

    /// One step of a stencil: ink laid down, or a cut through what is there.
    private struct Step { let path: CGPath; let width: CGFloat?; let cut, evenOdd, round, join: Bool }
    private nonisolated(unsafe) static let all = Art.json("crests.json")
    // (a strip with a crest on it is painted on another thread)
    private nonisolated(unsafe) static var cuts: [String: [Step]] = [:]
    private nonisolated static let turn = NSLock()
    private nonisolated static func steps(_ name: String, _ kind: String) -> [Step] {
        turn.lock()
        defer { turn.unlock() }
        let key = "\(name).\(kind)"
        if let s = cuts[key] { return s }
        let list = ((all[name] ?? all["mountain"]) as? [String: Any])?[kind] as? [[String: Any]] ?? []
        let s = list.compactMap { o -> Step? in
            guard let p = (o["d"] as? String).flatMap(Art.path) else { return nil }
            return Step(path: p, width: (o["w"] as? NSNumber).map { CGFloat($0.doubleValue) }, cut: o["x"] != nil, evenOdd: o["e"] != nil, round: o["c"] != nil, join: o["j"] != nil)
        }
        cuts[key] = s
        return s
    }

    /// Three drawings: from 30 pt with its fine cuts, under 30 without them, under 18 the bare sign. `printed` is the
    /// large one on a pass: the edge gives a little and the ink is thin in places.
    nonisolated static func paint(_ name: String, in r: CGRect, tint: CGColor, printed: Bool = false, _ c: CGContext) {
        let z = min(r.width, r.height)
        c.saveGState()
        c.translateBy(x: r.minX, y: r.minY)
        c.scaleBy(x: r.width / 64, y: r.height / 64)
        if printed, let thin = Art.grey("wear.png") {
            // a mask is laid with y going up
            c.translateBy(x: 0, y: 64); c.scaleBy(x: 1, y: -1)
            c.clip(to: CGRect(x: 0, y: 0, width: 64, height: 64), mask: thin)
            c.translateBy(x: 0, y: 64); c.scaleBy(x: 1, y: -1)
        }
        // a pale ink is pale all over, also where two of its shapes overlap
        c.setAlpha(tint.alpha)
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        let full = tint.copy(alpha: 1) ?? tint
        c.setFillColor(full); c.setStrokeColor(full)
        for s in steps(name, printed ? "print" : z < 18 ? "bare" : z < 30 ? "small" : "large") {
            c.setBlendMode(s.cut ? .clear : .normal)
            c.addPath(s.path)
            if let w = s.width {
                c.setLineWidth(w); c.setLineCap(s.round ? .round : .butt); c.setLineJoin(s.join ? .round : .miter); c.setMiterLimit(4)
                c.strokePath()
            } else { c.fillPath(using: s.evenOdd ? .evenOdd : .winding) }
        }
        c.endTransparencyLayer()
        c.restoreGState()
    }
}

@MainActor final class CrestView: ArtView {
    var name: String { didSet { if name != oldValue { needsDisplay = true } } }
    var tint: NSColor { didSet { needsDisplay = true } }
    let size: CGFloat, printed: Bool

    init(_ name: String, size: CGFloat = 40, printed: Bool = false, tint: NSColor? = nil, label: String? = nil) {
        self.name = name; self.size = size; self.printed = printed; self.tint = tint ?? ArtColours.dynamic(\.ink)
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        speak(label)
    }
    /// The crest of a pass whose login expired, under its stamp.
    static let pale = NSColor(name: nil) { NSColor(cgColor: ArtColours.of(dark: $0.isDarkArt).ink.copy(alpha: 0.16)!)! }
    override var artSize: CGSize { CGSize(width: size, height: size) }
    override func still(scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        var ink = ArtColours.of(dark: appearance.isDarkArt).ink
        appearance.performAsCurrentDrawingAppearance { ink = tint.usingColorSpace(.sRGB)?.cgColor ?? ink }
        return ArtCache.shared.image("crest|\(name)|\(size)|\(scale)|\(printed)|\(ArtCache.key(ink))") {
            ArtCanvas.image(artSize, scale: scale) { Crest.paint(name, in: CGRect(origin: .zero, size: artSize), tint: ink, printed: printed, $0) }
        }
    }
}

/// How an account stands. The ring's colour is `UsageWarmth`'s: ink, and warmer the more is used. A notch across its end says
/// it runs out before its reset; used up, it is closed and red. An expired login is quiet ink in
/// dashes: colour only ever speaks of usage.
enum AccountStanding: String, CaseIterable {
    case fine, early, out, loggedOut
    func spoken(used: CGFloat) -> String {
        switch self {
        case .fine where used < 0: return "usage not known yet"
        case .fine: return PlanShare.words(part: used)
        case .early: return "runs out early, " + PlanShare.words(part: used)
        case .out: return "used up until it resets"
        case .loggedOut: return "logged out"
        }
    }
}

@MainActor final class AccountRing: ArtView {
    private(set) var crest: String, name: String, used: CGFloat, standing: AccountStanding
    /// What is used of the tighter of its two windows: the colour goes by it. nil: by `used`.
    private(set) var tight: CGFloat?
    /// For `used`: nobody has said yet. The crest stands alone, without a ring that would say "nothing used".
    static let unknown: CGFloat = -1
    /// Changes where one ring stands in two places (the sidebar's foot and its rail): `glide` takes it there.
    var size: CGFloat { didSet { if size != oldValue { invalidateIntrinsicContentSize(); needsLayout = true; needsDisplay = true } } }
    /// It goes from one size to another in front of the person. The air around it is a part of its size then, so that its
    /// pictures in both sizes lie on each other exactly while one goes over into the other.
    var grows = false { didSet { if grows != oldValue { needsDisplay = true } } }
    /// The forecast in words, said instead of the percentage: "runs out 18 minutes early".
    private(set) var detail: String?

    init(_ crest: String, name: String, used: CGFloat, tight: CGFloat? = nil, standing: AccountStanding = .fine, spoken: String? = nil, size: CGFloat = 20) {
        self.tight = tight; self.crest = crest; self.name = name; self.used = used; self.standing = standing; self.detail = spoken; self.size = size
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        say()
    }
    private func say() {
        let why = standing == .loggedOut ? nil : UsageWarmth.why(used: Double(used), tight: tight.map { Double($0) })
        speak(([name, why, detail ?? (why != nil && standing == .fine ? nil : standing.spoken(used: used))] as [String?]).compactMap { $0 }.joined(separator: ", "))
    }

    override var artSize: CGSize { CGSize(width: size, height: size) }
    /// Round ends reach a hair past the edge.
    override var artOutset: NSEdgeInsets { let o = air(size); return NSEdgeInsets(top: o, left: o, bottom: o, right: o) }
    static func outset(_ z: CGFloat) -> CGFloat { 1 }
    private func air(_ z: CGFloat) -> CGFloat { grows ? z / 4 : Self.outset(z) }
    override func still(scale: CGFloat, appearance: NSAppearance) -> CGImage? { still(size, scale, appearance) }
    private func still(_ size: CGFloat, _ scale: CGFloat, _ appearance: NSAppearance) -> CGImage? {
        ArtCache.shared.image("ring|\(crest)|\((used * 1000).rounded())|\(((tight ?? used) * 1000).rounded())|\(standing.rawValue)|\(size)|\(air(size))|\(scale)|\(appearance.isDarkArt)|\(OwnColour.name(crest: crest) ?? "")") {
            picture(used, tight, scale, appearance, size)
        }
    }
    /// It has its new size and place already and comes from `z`: one ring all the way, sharp at both ends. Turned round it
    /// goes on from where it is, in size and in how far its picture has gone over into the other.
    func glide(from z: CGFloat, over time: TimeInterval, key: String) {
        guard z != size, grows, mayMove else { return }
        let old = still(z, artScale, effectiveAppearance), lasts = time * 0.6, now = CACurrentMediaTime()
        layoutSubtreeIfNeeded()
        showStill()
        for side in ["width", "height"] { MMotion.shift(art, "bounds.size." + side, by: (z - size) * 1.5, over: time, key: key) }
        let gone = min(1, max(0, (now - changed) / lasts)), start = now - (1 - gone) * lasts
        changed = start
        let f = CABasicAnimation(keyPath: "contents")
        f.fromValue = old
        f.duration = lasts
        if gone < 1 { f.beginTime = art.convertTime(start, from: nil) }
        art.add(f, forKey: "luar.grows")
    }
    /// Its picture in another size is made ahead, so that the fold doesn't wait for it.
    func ready(for z: CGFloat) { _ = still(z, artScale, effectiveAppearance) }
    /// When its picture began to go over into the one it has.
    private var changed: CFTimeInterval = 0
    private func picture(_ used: CGFloat, _ tight: CGFloat?, _ scale: CGFloat, _ a: NSAppearance, _ size: CGFloat) -> CGImage? {
        let o = air(size)
        return ArtCanvas.image(CGSize(width: size + o * 2, height: size + o * 2), scale: scale) { c in
            Self.paint(crest, in: CGRect(x: o, y: o, width: size, height: size), used: used, tight: tight, standing: standing, ArtColours.of(dark: a.isDarkArt), dark: a.isDarkArt, c)
            // ui.css: a small dot in the account's own colour, only while that setting is on
            if let own = OwnColour.name(crest: crest) {
                c.setFillColor(DT.own(own, dark: a.isDarkArt))
                c.fillEllipse(in: CGRect(x: o + size - 6, y: o + size - 6, width: 7, height: 7))
            }
        }
    }

    /// The arc goes to its new length, and its colour along, in 240 ms; a change of standing fades over.
    func show(crest: String? = nil, name: String? = nil, used: CGFloat? = nil, tight: CGFloat? = nil, standing: AccountStanding? = nil, spoken: String? = nil) {
        let was = (self.crest, self.used, self.standing, self.tight), from = art.contents
        self.crest = crest ?? self.crest; self.name = name ?? self.name; self.used = used ?? self.used; self.standing = standing ?? self.standing
        self.tight = tight
        detail = spoken
        say()
        guard was.0 != self.crest || was.1 != self.used || was.2 != self.standing || was.3 != self.tight else { return }
        showStill()
        guard mayMove, from != nil else { art.removeAnimation(forKey: ArtFrames.key); return }
        let lasts = 0.24
        if was.0 == self.crest, was.2 == self.standing, was.1 >= 0, self.used >= 0 {
            let scale = artScale, n = ArtFrames.count(lasts, bytesEach: Int(pow((size + air(size) * 2) * scale, 2)) * 4), a = effectiveAppearance
            ArtFrames.play((1...n).compactMap { let t = 1 - pow(1 - CGFloat($0) / CGFloat(n), 3); let warm = (was.3 ?? was.1) + ((self.tight ?? self.used) - (was.3 ?? was.1)) * t; return picture(was.1 + (self.used - was.1) * t, warm, scale, a, size) }, over: lasts, on: art)
        } else {
            let f = CABasicAnimation(keyPath: "contents")
            f.fromValue = from; f.duration = lasts
            art.add(f, forKey: ArtFrames.key)
        }
    }

    static func lineWidth(_ z: CGFloat) -> CGFloat { z >= 96 ? 5 : z >= 32 ? 2.5 : z >= 20 ? 1.75 : 2.25 }
    static func crestSize(_ z: CGFloat) -> CGFloat { z < 20 ? 0 : (z * (z < 26 ? 0.8 : z < 36 ? 0.76 : 0.72)).rounded() }

    static func paint(_ crest: String, in r: CGRect, used: CGFloat, tight: CGFloat? = nil, standing: AccountStanding, _ p: ArtColours, dark: Bool, _ c: CGContext) {
        let warm = standing == .out ? 1 : Double(max(used, tight ?? used)), ink = UsageWarmth.colour(warm, dark: dark)
        let z = r.width, thin = lineWidth(z), w = standing == .loggedOut ? thin : thin * CGFloat(UsageWarmth.weight(warm)), mid = CGPoint(x: r.midX, y: r.midY), radius = (z - w) / 2, top = -CGFloat.pi / 2
        c.saveGState()
        c.setLineWidth(w)
        func arc(_ part: CGFloat) {
            // clockwise on screen: y goes down here
            c.addArc(center: mid, radius: radius, startAngle: top, endAngle: top + 2 * .pi * part, clockwise: false)
        }
        /// Dots and dashes as many as fit whole: the last one keeps its distance from the first at every size.
        func dashes(_ on: CGFloat, _ off: CGFloat) {
            let round = 2 * .pi * radius, k = round / max(1, (round / (on + off)).rounded()) / (on + off)
            c.setLineDash(phase: 0, lengths: [on * k, off * k])
        }
        switch standing {
        case .out: c.setStrokeColor(ink); arc(1); c.strokePath()
        case .loggedOut: c.setStrokeColor(p.ink3); dashes(9, 5.4); arc(1); c.strokePath()
        case .fine where used < 0 && z >= 20: break
        case .fine, .early:
            // The week is what is tight: a short arc alone wouldn't show it, so the way under it is tinted too.
            let week = UsageWarmth.isWeek(used: Double(used), tight: warm)
            c.setStrokeColor(week ? ink.copy(alpha: 0.32) ?? p.press : p.press); arc(1); c.strokePath()
            let early = standing == .early, on = min(1, used) - (early ? (z < 32 ? 0.04 : 0.025) : 0)
            if used > 0, on > 0 { c.setStrokeColor(ink); c.setLineCap(.round); arc(on); c.strokePath() }
            if early {
                let t = top + used * 2 * .pi
                func at(_ d: CGFloat) -> CGPoint { CGPoint(x: mid.x + cos(t) * (radius + d), y: mid.y + sin(t) * (radius + d)) }
                c.setStrokeColor(p.ink); c.setLineCap(.butt); c.move(to: at(-w * 1.7)); c.addLine(to: at(w * 0.5)); c.strokePath()
            }
        }
        c.restoreGState()
        let k = crestSize(z)
        if k > 0 { Crest.paint(crest, in: CGRect(x: r.minX + ((z - k) / 2), y: r.minY + ((z - k) / 2), width: k, height: k), tint: p.ink, c) }
    }
}

// MARK: - Stamps

/// Something happened to this account: pressed on its pass by hand, never level, and the ink is thin in places.
@MainActor final class StampView: ArtView {
    enum Kind: Hashable {
        /// Across the perforation of the pass where new sessions start.
        case startsHere
        /// In the accent across a pale crest (`CrestView.pale`).
        case loggedOut
        /// Down a closed pass: "Default", or "Logged out" in the accent. Straight, and pressed evenly.
        case slip(String, wants: Bool)

        var lines: [String] {
            switch self {
            case .startsHere: return ["New sessions", "start here"]
            case .loggedOut: return ["Logged out"]
            case .slip(let s, _): return [s]
            }
        }
        var wants: Bool { if case .slip(_, let w) = self { return w }; return self == .loggedOut }
        var turn: CGFloat { self == .startsHere ? -5 : self == .loggedOut ? -12 : 0 }
        fileprivate var isSlip: Bool { if case .slip = self { return true }; return false }
        fileprivate var line: CGFloat { self == .startsHere ? 18 : self == .loggedOut ? 34 : 16 }
        /// Along the words, and across them.
        fileprivate var pad: CGSize { self == .startsHere ? CGSize(width: 12, height: 6) : self == .loggedOut ? CGSize(width: 16, height: 8) : CGSize(width: 8, height: 4) }
        fileprivate var border: CGFloat { isSlip ? 1.5 : 2 }
        fileprivate var font: NSFont {
            if isSlip { return .systemFont(ofSize: 12, weight: .medium) }
            return ArtFont.serif(self == .startsHere ? 15 : 28)
        }
        /// The stamp itself, level.
        var size: CGSize {
            let w = lines.map { StampView.measure($0, font) }.max() ?? 0
            return CGSize(width: w + (pad.width + border) * 2, height: CGFloat(lines.count) * line + (pad.height + border) * 2)
        }
    }
    let kind: Kind
    init(_ kind: Kind) {
        self.kind = kind
        super.init(frame: CGRect(origin: .zero, size: Self.room(kind)))
        speak(kind.lines.joined(separator: " "))
    }
    /// The space it takes as it stands, turned.
    static func room(_ k: Kind) -> CGSize {
        let z = k.size
        if k.isSlip { return CGSize(width: z.height.rounded(.up), height: z.width.rounded(.up)) }
        let r = CGRect(x: -z.width / 2, y: -z.height / 2, width: z.width, height: z.height).applying(CGAffineTransform(rotationAngle: k.turn * .pi / 180))
        return CGSize(width: (r.width / 2 + 1).rounded(.up) * 2, height: (r.height / 2 + 1).rounded(.up) * 2)
    }
    override var artSize: CGSize { Self.room(kind) }
    override func still(scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        ArtCache.shared.image("stamp|\(kind)|\(scale)|\(appearance.isDarkArt)") {
            ArtCanvas.image(artSize, scale: scale) { Self.paint(kind, in: CGRect(origin: .zero, size: artSize), ArtColours.of(dark: appearance.isDarkArt), $0) }
        }
    }
    /// It comes down on the paper, when a default is set.
    func press() {
        guard mayMove else { return }
        let size = CAKeyframeAnimation(keyPath: "transform.scale"), ink = CAKeyframeAnimation(keyPath: "opacity"), both = CAAnimationGroup()
        size.values = [1.5, 0.97, 1]; ink.values = [0, 1, 1]
        for a in [size, ink] { a.keyTimes = [0, 0.7, 1]; a.timingFunctions = [CAMediaTimingFunction(name: .easeIn), CAMediaTimingFunction(name: .easeIn)] }
        both.animations = [size, ink]; both.duration = 0.22
        art.add(both, forKey: ArtFrames.key)
    }

    // MARK: Drawing
    private nonisolated static func setLine(_ s: String, _ f: NSFont) -> CTLine { CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: f])) }
    fileprivate nonisolated static func measure(_ s: String, _ f: NSFont) -> CGFloat { CGFloat(CTLineGetTypographicBounds(setLine(s, f), nil, nil, nil)) }

    static func paint(_ k: Kind, in r: CGRect, _ p: ArtColours, _ c: CGContext) {
        let z = k.size, f = k.font
        c.saveGState()
        c.translateBy(x: r.midX, y: r.midY)
        c.rotate(by: k.isSlip ? .pi / 2 : k.turn * .pi / 180)
        c.translateBy(x: -z.width / 2, y: -z.height / 2)
        // the frame and the words as one shape, so that one hand presses both
        let shape = CGMutablePath(), b = k.border, radius: CGFloat = 6
        shape.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: z), cornerWidth: radius, cornerHeight: radius, transform: nil))
        let inner = CGMutablePath()
        inner.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: z).insetBy(dx: b, dy: b), cornerWidth: radius - b, cornerHeight: radius - b, transform: nil))
        let words = CGMutablePath()
        for (i, s) in k.lines.enumerated() {
            let line = setLine(s, f), w = measure(s, f)
            // CSS centres a line's ascent and descent in its height
            let base = b + k.pad.height + CGFloat(i) * k.line + (k.line - (f.ascender.rounded() - f.descender.rounded())) / 2 + f.ascender.rounded()
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let n = CTRunGetGlyphCount(run), font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
                var g = [CGGlyph](repeating: 0, count: n), at = [CGPoint](repeating: .zero, count: n)
                CTRunGetGlyphs(run, CFRange(), &g); CTRunGetPositions(run, CFRange(), &at)
                for j in 0..<n {
                    guard let q = CTFontCreatePathForGlyph(font, g[j], nil) else { continue }
                    words.addPath(q, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: (z.width - w) / 2 + at[j].x, ty: base - at[j].y))
                }
            }
        }
        let hand = k.isSlip ? nil : Hand.shared
        if let thin = hand?.thin {
            let area = CGRect(x: 0, y: 0, width: 240, height: 80)
            c.translateBy(x: 0, y: 80); c.scaleBy(x: 1, y: -1)
            c.clip(to: area, mask: thin)
            c.translateBy(x: 0, y: 80); c.scaleBy(x: 1, y: -1)
        }
        c.setFillColor(k.wants ? p.accentText : p.ink2)
        let frame = CGMutablePath()
        frame.addPath(hand?.bend(shape) ?? shape); frame.addPath(hand?.bend(inner) ?? inner)
        c.addPath(frame); c.fillPath(using: .evenOdd)
        c.addPath(hand?.bend(words) ?? words); c.fillPath()
        c.restoreGState()
    }

    /// How a stamp's edge gives and where its ink is thin.
    @MainActor private struct Hand {
        let step: CGFloat, columns: Int, give: [CGFloat], thin: CGImage?
        static let shared: Hand? = {
            let j = Art.json("stamp.json")
            guard let s = j["step"] as? NSNumber, let n = j["columns"] as? Int, let g = j["give"] as? [NSNumber] else { return nil }
            return Hand(step: CGFloat(s.doubleValue), columns: n, give: g.map { CGFloat($0.doubleValue) / 100 }, thin: Art.grey("stamp.png"))
        }()
        private func at(_ p: CGPoint) -> CGPoint {
            let rows = give.count / columns, x = min(max(0, p.x / step), CGFloat(columns) - 1.001), y = min(max(0, p.y / step), CGFloat(rows) - 1.001)
            let i = Int(x), j = Int(y), u = x - CGFloat(i), v = y - CGFloat(j)
            func g(_ a: Int, _ b: Int) -> CGFloat { give[(j + b) * columns + i + a] }
            let d = (g(0, 0) * (1 - u) + g(1, 0) * u) * (1 - v) + (g(0, 1) * (1 - u) + g(1, 1) * u) * v
            return CGPoint(x: p.x + d, y: p.y + d)
        }
        func bend(_ p: CGPath) -> CGPath {
            let out = CGMutablePath()
            var last = CGPoint.zero, start = CGPoint.zero
            func line(_ to: CGPoint) {                     // long straight sides wobble too
                let n = max(1, Int((hypot(to.x - last.x, to.y - last.y) / 4).rounded(.up)))
                for i in 1...n { let t = CGFloat(i) / CGFloat(n); out.addLine(to: at(CGPoint(x: last.x + (to.x - last.x) * t, y: last.y + (to.y - last.y) * t))) }
                last = to
            }
            p.applyWithBlock { e in
                let q = e.pointee.points
                switch e.pointee.type {
                case .moveToPoint: out.move(to: at(q[0])); last = q[0]; start = last
                case .addLineToPoint: line(q[0])
                case .addQuadCurveToPoint: out.addQuadCurve(to: at(q[1]), control: at(q[0])); last = q[1]
                case .addCurveToPoint: out.addCurve(to: at(q[2]), control1: at(q[0]), control2: at(q[1])); last = q[2]
                case .closeSubpath: line(start); out.closeSubpath()
                @unknown default: break
                }
            }
            return out
        }
    }
}
