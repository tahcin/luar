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
        let from = art.contents
        updateLayer()
        guard from != nil, ArtView.mayMove(self) else { return }
        let f = CABasicAnimation(keyPath: "contents")
        f.fromValue = from; f.duration = 0.24; f.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        art.add(f, forKey: ArtFrames.key)
    }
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
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func updateLayer() {
        art.frame = bounds
        art.contentsScale = window?.backingScaleFactor ?? 2
        art.contents = image(art.contentsScale)
    }

    private var ready: (paper: String, size: CGSize, scale: CGFloat, dark: Bool, image: CGImage)?
    private func takePaper(_ scale: CGFloat, _ dark: Bool) -> CGImage? {
        defer { ready = nil }
        return ready.flatMap { $0.paper == paper && $0.size == bounds.size && $0.scale == scale && $0.dark == dark ? $0.image : nil }
    }
    /// What takes longest, painting the paper and reading the drawing, on another thread before it is shown.
    func prepare(_ size: CGSize, scale: CGFloat, dark: Bool, _ done: @escaping @MainActor () -> Void) {
        let name = full, paper = paper
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let read = Strip.read(name)
            let image = paper.flatMap { p in ArtCanvas.image(size, scale: scale, opaque: true) { Strip.paintPaper(p, in: CGRect(origin: .zero, size: size), dark: dark, $0) } }
            DispatchQueue.main.async {
                if let self {
                    if let paper, let image { self.ready = (paper, size, scale, dark, image) }
                    if self.drawing?.0 != name, let read { self.drawing = (name, Strip(read)) }
                }
                done()
            }
        }
    }
    private func image(_ scale: CGFloat) -> CGImage? {
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        if drawing?.0 != full { drawing = Strip.named(full).map { (full, $0) } }
        guard drawing != nil || paper != nil else { return nil }
        let s = drawing?.1
        let dark = effectiveAppearance.isDarkArt
        return ArtCanvas.image(bounds.size, scale: scale, opaque: paper != nil) { c in
            if let paper {
                if let made = takePaper(scale, dark) { c.interpolationQuality = .none; made.drawFlipped(in: CGRect(origin: .zero, size: bounds.size), c); c.interpolationQuality = .default }
                else { Strip.paintPaper(paper, in: CGRect(origin: .zero, size: bounds.size), dark: dark, c) }
            }
            let r = CGRect(x: bounds.width - 704 * share, y: bounds.height - 160 * share, width: 704 * share, height: 160 * share)
            s?.paint(in: share == 1 ? CGRect(origin: .zero, size: bounds.size) : r, now, dark: dark, c)
        }
    }
    /// Only for `cacheDisplay`.
    override func draw(_ dirtyRect: NSRect) {
        image(window?.backingScaleFactor ?? 2)?.drawForPreview(in: bounds)
    }
}

/// One of the drawings, with its colours by day and by night.
@MainActor struct Strip {
    let picture: ArtPicture, night: Bool, fit: String
    /// Colours and two strengths ("glow", "day", "night") by name; strips.json has the same names as art.js.
    typealias Palette = (colours: [String: CGColor], strengths: [String: CGFloat])

    private static var palettes: (day: Palette, night: Palette)?
    /// A drawing as it is in the file, and the colours of all of them: for any thread.
    struct Read { let picture: ArtPicture, night: Bool, fit: String, day: Palette, dark: Palette }
    nonisolated static func read(_ name: String) -> Read? {
        let all = Art.json("strips.json"), c = all["colours"] as? [String: [String: Any]] ?? [:]
        guard var s = all[name] as? [String: Any] else { return nil }
        // one of a family: its beginning and end are written with the first of them
        if let like = (s["like"] as? String).flatMap({ all[$0] as? [String: Any] })?["ops"] as? [[String: Any]], let ops = s["ops"] as? [[String: Any]] {
            s["ops"] = Array(like.prefix(s["head"] as? Int ?? 0)) + ops + Array(like.suffix(s["tail"] as? Int ?? 0))
        }
        return Read(picture: ArtPicture(s), night: s["night"] != nil, fit: s["fit"] as? String ?? "xMaxYMax slice", day: palette(c["day"] ?? [:]), dark: palette(c["night"] ?? [:]))
    }
    static func named(_ name: String) -> Strip? { read(name).map(Strip.init) }
    init(_ r: Read) {
        if Self.palettes == nil { Self.palettes = (r.day, r.dark) }
        self.init(picture: r.picture, night: r.night, fit: r.fit)
    }
    private init(picture: ArtPicture, night: Bool, fit: String) { self.picture = picture; self.night = night; self.fit = fit }
    private nonisolated static func palette(_ d: [String: Any]) -> Palette {
        var out: Palette = ([:], [:])
        for (k, v) in d { if let s = v as? String { out.colours[k] = colour(s) } else if let n = v as? NSNumber { out.strengths[k] = CGFloat(n.doubleValue) } }
        // paper behind which no light is on
        if let a = out.colours["solid"], let b = out.colours["paper"] { out.colours["dim"] = OnbSky.mix(a, b, 0.3) }
        return out
    }
    nonisolated static func colour(_ hex: String) -> CGColor {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    /// Where a drawing of `size` goes in `r`: SVG's preserveAspectRatio.
    nonisolated static func place(_ size: CGSize, _ fit: String, in r: CGRect) -> CGRect {
        let k = fit.hasSuffix("meet") ? min(r.width / size.width, r.height / size.height) : max(r.width / size.width, r.height / size.height)
        let w = size.width * k, h = size.height * k
        return CGRect(x: fit.hasPrefix("xMax") ? r.maxX - w : r.midX - w / 2, y: fit.contains("YMax") ? r.maxY - h : fit.contains("YMin") ? r.minY : r.midY - h / 2, width: w, height: h)
    }

    /// Only some of its pieces: the drawings of the first run move in parts.
    func only(_ keep: (Int, ArtOp) -> Bool) -> Strip { Strip(picture: picture.with(picture.ops.enumerated().filter { keep($0.offset, $0.element) }.map(\.element)), night: night, fit: fit) }
    /// The room its pieces take on the grid they were drawn on.
    var reach: CGRect { picture.ops.reduce(.null) { $0.union($1.reach) } }

    func paint(in r: CGRect, _ now: ArtMoment, dark: Bool, _ c: CGContext) {
        guard let all = Self.palettes else { return }
        let p = ArtColours.of(dark: dark), here = dark || night ? all.night : all.day, there = dark || night ? all.day : all.night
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
    static func hasPaper(_ name: String) -> Bool { !backdrops.contains(name) && Art.json("papers.json")[name] != nil }
    static let backdrops = ["dawn", "moss", "dusk"]
    nonisolated static func paintPaper(_ name: String, in r: CGRect, dark: Bool, _ c: CGContext) {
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
