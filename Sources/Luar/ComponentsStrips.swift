import AppKit

// The drawings that stand on painted paper across the top of a Settings page, and their smaller relatives in the
// onboarding and on the popover (art.js, "scenes": Art.scene and Art.paper). They show what is set now:
//
//   let top = ArtStrip("general")                          fills its place; the left half stays free for the words
//   top.show { $0.lit = false; $0.crest = "plum" }         fades to it in 240 ms
//
//   general appearance sessions notifications shortcuts awake config performance advanced story   704 x 160, with paper
//   onb-street onb-door-0 to 5 onb-sound               the first run's, drawn piece by piece by OnboardingArt.swift
//   popover                                            372 x 104, on `paper` notifications when something waits, else sessions
//   note, meadow                                       paper alone: Preview's notes, the split card
//   awake-tail                                                                              40 x 24, hung under "awake"

@MainActor final class ArtStrip: NSView {
    let name: String
    private(set) var now = ArtMoment()
    /// notifications: what the lit lantern is about. config: how many other accounts' papers stand rolled up (0 to 3).
    /// popover: nothing to do, so two birds have gone to sleep on the string.
    /// The painted paper it stands on; a Settings page's own by default. A backdrop's name works too.
    var paper: String? { didSet { if paper != oldValue { change() } } }
    var kind: LanternState = .needs { didSet { if kind != oldValue { change() } } }
    var rolls = 3 { didSet { if rolls != oldValue { change() } } }
    /// How large the drawing is, its lower right corner where it was; the paper stays. For a small window.
    var share: CGFloat = 1 { didSet { if share != oldValue { needsDisplay = true } } }
    /// story: how many versions there are, up to nine.
    var many = 9 { didSet { if many != oldValue { change() } } }
    var quiet = false { didSet { if quiet != oldValue { change() } } }
    private let art = CALayer()
    private var drawing: (String, Strip)?

    init(_ name: String, paper: String? = nil, _ set: (inout ArtMoment) -> Void = { _ in }) {
        self.name = name
        self.paper = paper ?? (Strip.hasPaper(name) ? name : nil)
        set(&now)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.masksToBounds = name != "awake-tail"
        art.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull()]
        layer?.addSublayer(art)
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    /// Whether words on it are written for dark paper: the Keep awake page is night in both themes.
    var isNight: Bool { name.hasPrefix("awake") || effectiveAppearance.isDarkArt }

    func show(_ set: (inout ArtMoment) -> Void) {
        let was = now
        set(&now)
        if was != now { change() }
    }
    private func change() {
        fades = art.contents != nil && ArtView.mayMove(self)
        updateLayer()
    }
    private var fades = false, atOnce = false
    private var full: String {
        switch name {
        case "sessions": return "sessions-\(min(6, max(1, now.states.count)))"
        case "notifications": return "notifications-\([.needs, .done].contains(kind) ? kind.rawValue : "idle")"
        case "config": return "config-\(min(3, max(0, rolls)))"
        case "story": return "story-\(min(9, max(1, many)))"
        case "popover": return quiet ? "popover-quiet" : "popover"
        default: return name
        }
    }
    override func layout() { super.layout(); if art.frame != bounds { needsDisplay = true } }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); atOnce = shown != nil; needsDisplay = true }   // the whole window turns in one step
    override func updateLayer() {
        let scale = window?.backingScaleFactor ?? 2
        art.frame = bounds
        art.contentsScale = scale
        let want = look(bounds.size, scale, dark: effectiveAppearance.isDarkArt)
        guard want != shown else { asked = nil; fades = false; return }
        if let r = ready, r.0 == want { ready = nil; return put(r.1, want) }
        guard bounds.width > 1, bounds.height > 1 else { return }
        // Seen, and it may still be on its way here: the paper is painted beside, and is there a frame or two later. Unseen
        // (a picture, a check) it is there at once.
        guard !atOnce, MMotion.canAnimate(self) else { atOnce = false; return put(want.paint(&drawing), want) }
        if asked?.look != want { ask(want) { [weak self] s in self?.put(s, want) } }
    }
    private func put(_ s: IOSurface?, _ look: Look) {
        let from = art.contents
        shown = look; asked = nil
        art.contents = s
        guard fades, from != nil else { return }
        fades = false
        let f = CABasicAnimation(keyPath: "contents")
        f.fromValue = from; f.duration = 0.24; f.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        art.add(f, forKey: ArtFrames.key)
    }

    /// Everything the picture depends on, and all that is needed to paint it on any thread.
    private struct Look: Equatable, Sendable {
        let file: String, paper: String?, now: ArtMoment, size: CGSize, scale: CGFloat, share: CGFloat, dark, loud: Bool

        func paint(_ drawing: inout (String, Strip)?) -> IOSurface? {
            if drawing?.0 != file { drawing = Strip.named(file).map { (file, $0) } }
            let s = drawing?.1
            guard s != nil || paper != nil else { return nil }
            return ArtCanvas.surface(size, scale: scale, opaque: paper != nil) { draw(s, $0) }
        }
        func draw(_ s: Strip?, _ c: CGContext) {
            let all = CGRect(origin: .zero, size: size)
            if let paper { Strip.paintPaper(paper, in: all, dark: dark, c) }
            s?.paint(in: share == 1 ? all : CGRect(x: size.width - 704 * share, y: size.height - 160 * share, width: 704 * share, height: 160 * share), now, dark: dark, c)
        }
    }
    private func look(_ size: CGSize, _ scale: CGFloat, dark: Bool) -> Look { Look(file: full, paper: paper, now: now, size: size, scale: scale, share: share, dark: dark, loud: HighContrast.on) }
    private var shown: Look?, ready: (Look, IOSurface?)?
    /// What is being painted beside. Another wish, or none any more, and it isn't begun.
    private final class Asked: @unchecked Sendable {
        let look: Look
        private let lock = NSLock()
        private var off = false
        init(_ l: Look) { look = l }
        var isOff: Bool { get { lock.withLock { off } } set { lock.withLock { off = newValue } } }
    }
    private var asked: Asked? { didSet { if asked !== oldValue { oldValue?.isOff = true } } }
    private func ask(_ l: Look, _ then: @escaping @MainActor (IOSurface?) -> Void) {
        let a = Asked(l), had = drawing
        asked = a
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard !a.isOff else { return }
            var d = had
            let s = l.paint(&d)
            DispatchQueue.main.async { [d] in
                MainActor.assumeIsolated { if let self, self.asked === a { self.drawing = d; self.asked = nil; then(s) } }
            }
        }
    }
    /// All of it on another thread before it is shown: for a page made ahead of the click.
    func prepare(_ size: CGSize, scale: CGFloat, dark: Bool, _ done: @escaping @MainActor () -> Void) {
        let l = look(size, scale, dark: dark)
        guard l != shown, ready?.0 != l else { return done() }
        ask(l) { [weak self] s in self?.ready = (l, s); done() }
    }
    /// Only for `cacheDisplay`.
    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        if drawing?.0 != full { drawing = Strip.named(full).map { (full, $0) } }
        let s = window?.backingScaleFactor ?? 2, l = look(bounds.size, s, dark: effectiveAppearance.isDarkArt), d = drawing?.1
        guard d != nil || paper != nil else { return }
        ArtCanvas.image(bounds.size, scale: s, opaque: paper != nil) { l.draw(d, $0) }?.drawForPreview(in: bounds)
    }
}

/// One of the drawings, with its colours by day and by night.
struct Strip {
    let picture: ArtPicture, night: Bool, fit: String
    /// Colours and two strengths ("glow", "day", "night") by name; strips.json has the same names as art.js.
    typealias Palette = (colours: [String: CGColor], strengths: [String: CGFloat])

    private let day: Palette, dark: Palette
    /// A drawing as it is in the file, and the colours of all of them. For any thread, like all of it.
    static func named(_ name: String) -> Strip? {
        let all = Art.json("strips.json"), c = all["colours"] as? [String: [String: Any]] ?? [:]
        guard var s = all[name] as? [String: Any] else { return nil }
        // one of a family: its beginning and end are written with the first of them
        if let like = (s["like"] as? String).flatMap({ all[$0] as? [String: Any] })?["ops"] as? [[String: Any]], let ops = s["ops"] as? [[String: Any]] {
            s["ops"] = Array(like.prefix(s["head"] as? Int ?? 0)) + ops + Array(like.suffix(s["tail"] as? Int ?? 0))
        }
        return Strip(picture: ArtPicture(s), night: s["night"] != nil, fit: s["fit"] as? String ?? "xMaxYMax slice", day: palette(c["day"] ?? [:]), dark: palette(c["night"] ?? [:]))
    }
    private init(picture: ArtPicture, night: Bool, fit: String, day: Palette, dark: Palette) { self.picture = picture; self.night = night; self.fit = fit; self.day = day; self.dark = dark }
    private static func palette(_ d: [String: Any]) -> Palette {
        var out: Palette = ([:], [:])
        for (k, v) in d { if let s = v as? String { out.colours[k] = colour(s) } else if let n = v as? NSNumber { out.strengths[k] = CGFloat(n.doubleValue) } }
        // paper behind which no light is on
        if let a = out.colours["solid"], let b = out.colours["paper"] { out.colours["dim"] = OnbSky.mix(a, b, 0.3) }
        return out
    }
    static func colour(_ hex: String) -> CGColor {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    /// Where a drawing of `size` goes in `r`: SVG's preserveAspectRatio.
    static func place(_ size: CGSize, _ fit: String, in r: CGRect) -> CGRect {
        let k = fit.hasSuffix("meet") ? min(r.width / size.width, r.height / size.height) : max(r.width / size.width, r.height / size.height)
        let w = size.width * k, h = size.height * k
        return CGRect(x: fit.hasPrefix("xMax") ? r.maxX - w : r.midX - w / 2, y: fit.contains("YMax") ? r.maxY - h : fit.contains("YMin") ? r.minY : r.midY - h / 2, width: w, height: h)
    }

    /// Only some of its pieces: the drawings of the first run move in parts.
    func only(_ keep: (Int, ArtOp) -> Bool) -> Strip { Strip(picture: picture.with(picture.ops.enumerated().filter { keep($0.offset, $0.element) }.map(\.element)), night: night, fit: fit, day: day, dark: self.dark) }
    /// The room its pieces take on the grid they were drawn on.
    var reach: CGRect { picture.ops.reduce(.null) { $0.union($1.reach) } }

    func paint(in r: CGRect, _ now: ArtMoment, dark: Bool, _ c: CGContext) {
        let p = ArtColours.of(dark: dark), here = dark || night ? self.dark : day, there = dark || night ? day : self.dark
        // the evening on both sides of the Appearance drawing: the far half has the other theme's colours
        func ways(_ q: Palette, day: Bool) -> ArtOp.Ways {
            ArtOp.Ways(colour: { $0.hasPrefix("#") ? Self.colour($0) : q.colours[$0] ?? ($0 == "ink" ? (day ? ArtColours.black : p.ink) : ArtPicture.ways(p).colour($0)) }, needs: p.needs, glow: p.needsSoft, shows: { when, halo in
                var a: CGFloat = halo ? q.strengths["glow"] ?? 0 : 1
                for w in when {
                    switch w {
                    case "lit": a *= now.lit ? 1 : 0
                    case "out": a *= now.lit ? 0 : 1
                    case "sound": a *= now.sound ? 1 : 0
                    case "by-day": a *= q.strengths["day"] ?? 1
                    case "by-night": a *= q.strengths["night"] ?? 0
                    default: break
                    }
                }
                return a
            }, now: now)
        }
        let a = ways(here, day: !(dark || night)), b = ways(there, day: dark || night), box = Self.place(picture.size, fit, in: r)
        c.saveGState()
        c.translateBy(x: box.minX, y: box.minY)
        c.scaleBy(x: box.width / picture.size.width, y: box.height / picture.size.height)
        c.translateBy(x: -picture.origin.x, y: -picture.origin.y)
        var line = 0
        for o in picture.ops { o.paint(c, o.when.contains("there") ? b : a, line: &line) }
        c.restoreGState()
    }

    // MARK: The painted paper

    /// Whether a drawing has a painted paper of its own name.
    static func hasPaper(_ name: String) -> Bool { papers.contains(name) }
    private static let papers = Set(Art.json("papers.json").keys).subtracting(backdrops)
    static let backdrops = ["dawn", "moss", "dusk"]
    static func paintPaper(_ name: String, in r: CGRect, dark: Bool, _ c: CGContext) {
        guard let both = Art.json("papers.json")[name] as? [String: Any], let day = both["light"] as? [String: Any], let q = (dark ? both["dark"] as? [String: Any] : day),
              let sky = (q["sky"] as? [String])?.map(colour), sky.count >= 2 else { return }
        func num(_ v: Any?) -> CGFloat { (v as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0 }
        /// "=" is the day's
        func shape(_ v: Any?, _ day: Any?) -> CGPath? { (v as? String).flatMap { Art.path($0 == "=" ? day as? String ?? "" : $0) } }
        let z = (q["size"] as? [NSNumber])?.map { CGFloat($0.doubleValue) }, size = z.map { CGSize(width: $0[0], height: $0[1]) } ?? CGSize(width: 704, height: 160)
        let box = place(size, q["fit"] as? String ?? "xMaxYMax slice", in: r), all = CGRect(origin: .zero, size: size), wide = z != nil
        c.saveGState()
        defer { c.restoreGState() }
        c.clip(to: r)
        c.translateBy(x: box.minX, y: box.minY)
        c.scaleBy(x: box.width / size.width, y: box.height / size.height)
        c.drawLinearGradient(CGGradient(colorsSpace: ArtCanvas.space, colors: sky as CFArray, locations: nil)!, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        if let d = q["disc"] as? [Any], d.count == 4 {
            c.setFillColor(colour(d[3] as? String ?? "#000000")); c.fillEllipse(in: CGRect(x: num(d[0]) - num(d[2]), y: num(d[1]) - num(d[2]), width: num(d[2]) * 2, height: num(d[2]) * 2))
        }
        for (i, h) in (q["hills"] as? [[String]] ?? []).enumerated() {
            let was = day["hills"] as? [[String]] ?? []
            guard let d = shape(h[0], i < was.count ? was[i][0] : nil) else { continue }
            c.setFillColor(colour(h[1]))
            if wide, let soft = Hills.softened(d, Int(size.width), Int(size.height)) { Hills.stamp(soft, in: all, c) { c.fill(all) } } else { c.addPath(d); c.fillPath() }
        }
        if let l = q["lines"] as? [Any], l.count == 4, let d = shape(l[3], (day["lines"] as? [Any])?.last) {      // fibres
            c.saveGState(); c.setStrokeColor(colour(l[0] as? String ?? "#000000")); c.setLineWidth(num(l[1])); c.setAlpha(num(l[2])); c.setLineCap(.round); c.addPath(d); c.strokePath(); c.restoreGState()
        }
        if let f = q["flecks"] as? [Any], f.count == 3, let d = shape(f[2], (day["flecks"] as? [Any])?.last) {
            c.saveGState(); c.setFillColor(colour(f[0] as? String ?? "#000000")); c.setAlpha(num(f[1])); c.addPath(d); c.fillPath(); c.restoreGState()
        }
        if let l = q["laid"] as? [Any], l.count == 6, let d = shape(l[5], (day["laid"] as? [Any])?.last) {       // the lines of a paper mould
            c.saveGState(); c.setStrokeColor(colour(l[0] as? String ?? "#000000")); c.setLineWidth(num(l[1])); c.setAlpha(num(l[2]))
            c.clip(to: all); c.addPath(ArtOp.tiled(d, CGSize(width: num(l[3]), height: num(l[4])), turn: 0, over: all)); c.strokePath(); c.restoreGState()
        }
        if let over = q["over"] as? [[String: Any]] { for o in over.compactMap(ArtOp.init) { c.saveGState(); c.setAlpha(o.alpha); o.paintPath(c, colour); c.restoreGState() } }
        if var g = Art.grey(wide ? "grain.png" : "grain-strip.png") {
            let one = CGSize(width: g.width, height: g.height)
            // as large as it is seen, once: every clip to the file itself reads and enlarges it again
            let k = c.userSpaceToDeviceSpaceTransform, dots = CGSize(width: (one.width * abs(k.a)).rounded(), height: (one.height * abs(k.d)).rounded())
            if !wide, let b = CGContext(data: nil, width: Int(dots.width), height: Int(dots.height), bitsPerComponent: 8, bytesPerRow: 0, space: g.colorSpace ?? CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                b.draw(g, in: CGRect(origin: .zero, size: dots))
                g = b.makeImage() ?? g
            }
            c.setFillColor(ArtColours.white.copy(alpha: num(q["grain"]) / 3)!)
            for x in 0...Int(size.width / one.width) { for y in 0...Int(size.height / one.height) {
                let t = CGRect(x: CGFloat(x) * one.width, y: CGFloat(y) * one.height, width: one.width, height: one.height)
                c.saveGState(); c.translateBy(x: 0, y: t.minY + t.maxY); c.scaleBy(x: 1, y: -1); c.clip(to: t, mask: g); c.fill(t); c.restoreGState()
            } }
        }
    }
}
