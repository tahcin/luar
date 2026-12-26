import AppKit
import Accelerate

// The two large drawings: the lantern at the top of a project's page, with the project's drawing painted on it, and
// the painted hills behind Home.
//
//   let lamp = ProjectLantern("p-boat", name: "Harbor", size: 168)   lamp.set(.glowing): it swings once and lights up
//   BackdropView("moss")                                             behind the window: dawn, moss, dusk
//   HillsView()                                                      fills its place; keep it at the back of Home

// MARK: - A project's lantern

enum ProjectLanternState: String, CaseIterable {
    /// Nothing works here: paper, in grey ink.
    case plain
    /// A session works. A server that is only up does not light it.
    case working
    /// Something in this project wants you.
    case glowing
    var words: String { self == .plain ? "Nothing working" : self == .working ? "Working" : "Needs you" }
}

/// Hung from the top edge of its page: whatever height it is given above the lantern is cord.
@MainActor final class ProjectLantern: NSView {
    private(set) var state: ProjectLanternState
    var icon: String { didSet { if icon != oldValue { needsDisplay = true } } }
    var name: String { didSet { speak() } }
    /// A project that has no name yet is grey; once it has one, the ink of its plain lantern is black (New project).
    var inked = false { didSet { if inked != oldValue { needsDisplay = true } } }
    /// On a project's page greys are a step darker (`.mw-doc`).
    var onPage = false { didSet { if onPage != oldValue { needsDisplay = true } } }
    /// Its size on a project's page, by the height of the sheet alone, never by how busy the project is.
    static func size(sheet height: CGFloat) -> CGFloat { height >= 820 ? 225 : height >= 700 ? 196 : 168 }
    /// Its width; the lantern is 0.925 of it high. A page with nothing alive hangs a larger one.
    var size: CGFloat { didSet { if size != oldValue { invalidateIntrinsicContentSize(); needsLayout = true; needsDisplay = true } } }
    private let art = CALayer(), cord = CALayer()
    private static var picture: ArtPicture?
    /// The line may swell past the paper's edge.
    static let outset: CGFloat = 4

    init(_ icon: String, name: String, state: ProjectLanternState = .plain, size: CGFloat = 168) {
        self.icon = icon; self.name = name; self.state = state; self.size = size
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: (size * 0.925).rounded(.up)))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.masksToBounds = false
        for l in [cord, art] {
            l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull(), "backgroundColor": NSNull(), "transform": NSNull()]
            layer?.addSublayer(l)
        }
        setAccessibilityRole(.image)
        speak()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    private func speak() { setAccessibilityElement(true); setAccessibilityLabel("\(name), \(state.words)") }

    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: size, height: (size * 0.925).rounded(.up)) }
    override var wantsUpdateLayer: Bool { true }
    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    override func layout() {
        super.layout()
        let s = scale, h = size * 0.925, x = ((bounds.width - size) / 2 * s).rounded() / s, y = ((bounds.height - h) * s).rounded() / s, o = Self.outset
        // it swings from its handle
        let box = CGRect(x: x - o, y: y - o, width: size + o * 2, height: (h + o * 2).rounded(.up))
        art.anchorPoint = CGPoint(x: 0.5, y: o / box.height)
        art.bounds = CGRect(origin: .zero, size: box.size)
        art.position = CGPoint(x: box.midX, y: y)
        cord.frame = CGRect(x: x + size / 2 - 1, y: 0, width: 2, height: max(0, y + 9 * size / 168))
        cord.isHidden = y < 1
    }
    override func updateLayer() {
        let a = effectiveAppearance
        art.contentsScale = scale
        art.contents = Self.image(icon, state: state, inked: inked, onPage: onPage, size: size, scale: scale, dark: a.isDarkArt)
        cord.backgroundColor = cordInk(a.isDarkArt)
    }
    private func cordInk(_ dark: Bool) -> CGColor { let p = ArtColours.of(dark: dark); return state != .plain || inked ? p.ink : onPage ? p.ink2 : p.ink3 }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsLayout = true; needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let a = effectiveAppearance.isDarkArt, z = art.bounds.size
        if !cord.isHidden { NSColor(cgColor: cordInk(a))?.setFill(); cord.frame.fill() }
        Self.image(icon, state: state, inked: inked, onPage: onPage, size: size, scale: scale, dark: a)?.drawForPreview(in: CGRect(x: art.position.x - z.width / 2, y: art.position.y - Self.outset, width: z.width, height: z.height))
    }

    /// Its paper changes colour in 320 ms, and it swings once when it lights up.
    func set(_ s: ProjectLanternState) {
        guard s != state else { return }
        state = s
        speak()
        let from = art.presentation()?.contents ?? art.contents
        updateLayer()
        guard ArtView.mayMove(self), from != nil else { return }
        let fade = CABasicAnimation(keyPath: "contents")
        fade.fromValue = from; fade.duration = 0.32
        art.add(fade, forKey: "art.fade")
        guard s == .glowing else { return }
        let swing = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        swing.values = [0, 5, -3, 0].map { $0 * Double.pi / 180 }
        swing.timingFunctions = (0..<3).map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
        swing.duration = 0.32
        art.add(swing, forKey: "art.swing")
    }

    static func image(_ icon: String, state: ProjectLanternState, inked: Bool = false, onPage: Bool = false, size: CGFloat, scale: CGFloat, dark: Bool) -> CGImage? {
        ArtCache.shared.large("lamp|\(icon)|\(state)|\(inked)|\(onPage)|\(size)|\(scale)|\(dark)|\(HighContrast.on)") {
            ArtCanvas.image(CGSize(width: size + outset * 2, height: (size * 0.925 + outset * 2).rounded(.up)), scale: scale) { c in
                paint(icon, state: state, inked: inked, onPage: onPage, in: CGRect(x: outset, y: outset, width: size, height: size * 0.925), ArtColours.of(dark: dark), c)
            }
        }
    }
    static func paint(_ icon: String, state: ProjectLanternState, inked: Bool = false, onPage: Bool = false, in r: CGRect, _ p: ArtColours, _ c: CGContext) {
        if picture == nil { picture = ArtPicture.named("lamp") }
        // like the small ones: paper at rest, solid ink with the drawing left in paper while it works, orange when it wants you
        let work = state == .working, ink = state != .plain || inked ? p.ink : onPage ? p.ink2 : p.ink3, on = state == .glowing ? p.onLamp : work ? p.sheet : ink
        let paper = state == .glowing ? p.needs : work ? p.ink : p.sheet2
        let hoops = on.copy(alpha: work ? 0.34 : 0.18)!, tone = on.copy(alpha: work ? 0 : 0.3)!  // solid ink stays clean, as in the design
        picture?.paint(in: r, c, .init(colour: { $0 == "lamp" ? paper : $0 == "lampInk" ? hoops : $0 == "lampDot" ? tone : ink }, needs: p.needs, glow: p.needsSoft))
        let w = r.width * 0.36, box = CGRect(x: r.midX - w / 2, y: r.minY + r.height * 0.586 - w / 2, width: w, height: w)
        Art.paint(icon, in: box, tint: on, needs: p.needs, size: 64, c)
    }
}

// MARK: - The painted hills

@MainActor enum Hills {
    nonisolated static let size = CGSize(width: 1600, height: 1000)

    private struct Land: Sendable { let ridges: [CGPath]; let sun: CGRect; let ember: [CGFloat]; let grain: CGImage? }
    private nonisolated static func land() -> Land? {
        let j = Art.json("hills.json")
        guard let r = j["ridges"] as? [String], let s = (j["sun"] as? [NSNumber])?.map({ CGFloat($0.doubleValue) }), s.count == 3 else { return nil }
        return Land(ridges: r.compactMap(Art.path), sun: CGRect(x: s[0] - s[2], y: s[1] - s[2], width: s[2] * 2, height: s[2] * 2),
                    ember: (j["ember"] as? [NSNumber] ?? []).map { CGFloat($0.doubleValue) }, grain: Art.grey("grain.png"))
    }

    /// Painted on a background queue (about as long as a frame), so that Home never waits for it.
    /// `sun` false: the hills by themselves, for the first run, where the sun rises behind them.
    static func paint(dark: Bool, sun: Bool = true, _ done: @escaping @MainActor (IOSurface?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = ArtColours.of(dark: dark), s = land().flatMap { l in ArtCanvas.surface(size, scale: 1, opaque: !isBare(p, sun)) { draw(l, p, sun: sun, $0) } }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(s) } }
        }
    }
    static func image(dark: Bool, sun: Bool = true) -> CGImage? {
        let p = ArtColours.of(dark: dark)
        return land().flatMap { l in ArtCanvas.image(size, scale: 1, opaque: !isBare(p, sun)) { draw(l, p, sun: sun, $0) } }
    }
    /// Only the ridges, on nothing.
    private nonisolated static func isBare(_ p: ArtColours, _ sun: Bool) -> Bool { !sun && p.hillEmber == nil }
    static let sun: CGRect = land()?.sun ?? .zero

    private nonisolated static func draw(_ land: Land, _ p: ArtColours, sun: Bool, _ c: CGContext) {
        let w = Int(size.width), h = Int(size.height), all = CGRect(origin: .zero, size: size)
        if !isBare(p, sun) { c.setFillColor(p.hillSky); c.fill(all) }
        if let ember = p.hillEmber {
            // night: no sun and no sky of its own, only the last glow along the horizon
            if land.ember.count == 5, let g = CGGradient(colorsSpace: ArtCanvas.space, colors: [0.62, 0.24, 0].map { ember.copy(alpha: $0)! } as CFArray, locations: [0, 0.45, 1]) {
                let e = land.ember
                c.saveGState()
                c.clip(to: CGRect(x: 0, y: 300, width: 1600, height: 460))
                c.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: e[3], tx: 0, ty: e[4]))
                c.drawRadialGradient(g, startCenter: CGPoint(x: e[0], y: e[1]), startRadius: 0, endCenter: CGPoint(x: e[0], y: e[1]), endRadius: e[2], options: [])
                c.restoreGState()
            }
        } else if sun { c.setFillColor(p.hillSun); c.fillEllipse(in: land.sun) }
        for (path, colour) in zip(land.ridges, [p.hill1, p.hill2, p.hill3]) {
            guard let edge = softened(path, w, h) else { continue }
            stamp(edge, in: all, c) { c.setFillColor(colour); c.fill(all) }
        }
        if let g = land.grain {
            // the tile holds the grain three times as strong as it is painted
            c.setFillColor(ArtColours.white.copy(alpha: p.hillGrain / 3)!)
            for x in 0...(w / g.width) { for y in 0...(h / g.height) {
                let r = CGRect(x: x * g.width, y: y * g.height, width: g.width, height: g.height)
                stamp(g, in: r, c) { c.fill(r) }
            } }
        }
    }
    /// Draws through a grey picture used as a mask. Masks are laid with y going up.
    nonisolated static func stamp(_ mask: CGImage, in r: CGRect, _ c: CGContext, _ body: () -> Void) {
        c.saveGState()
        c.translateBy(x: 0, y: r.minY + r.maxY); c.scaleBy(x: 1, y: -1)
        c.clip(to: r, mask: mask)
        body()
        c.restoreGState()
    }
    /// A ridge's shape with the soft edge of a wash (a blur of 1.6).
    nonisolated static func softened(_ path: CGPath, _ w: Int, _ h: Int) -> CGImage? {
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let from = c.data, let to = malloc(w * h) else { return nil }
        defer { free(to) }
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
        c.setFillColor(gray: 1, alpha: 1); c.addPath(path); c.fillPath()
        var a = vImage_Buffer(data: from, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
        var b = vImage_Buffer(data: to, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
        vImageTentConvolve_Planar8(&a, &b, nil, 0, 0, 7, 7, 0, vImage_Flags(kvImageEdgeExtend))
        memcpy(from, to, w * h)
        return c.makeImage()
    }
}

/// The hills at the bottom of Home, fading into the sheet. One picture for the theme on screen: painted when it is
/// first seen, let go half a minute after it was last seen.
@MainActor final class HillsView: NSView {
    private let hills = CALayer(), veil = CAGradientLayer()
    /// Round like the paper it lies on: nothing clips a page.
    var corner: CGFloat = 0 { didSet { layer?.cornerRadius = corner } }
    private var painted: Bool?, wanted: Bool?, letGo: DispatchWorkItem?
    /// For the checks: whether the picture is in memory.
    var holdsPicture: Bool { hills.contents != nil }
    static var keepsFor = 30.0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.masksToBounds = true
        hills.contentsGravity = .resizeAspectFill
        hills.masksToBounds = true
        hills.isOpaque = true
        veil.startPoint = CGPoint(x: 0.5, y: 1); veil.endPoint = CGPoint(x: 0.5, y: 0.28)     // clear at the foot, gone at 72%
        for l in [hills, veil] {
            l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "colors": NSNull()]
            l.isHidden = true
            layer?.addSublayer(l)
        }
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }

    override func layout() {
        super.layout()
        hills.frame = bounds; veil.frame = bounds
    }
    /// As wide as the sheet all along its way from `old` to where it is.
    func glide(from old: NSRect, to new: NSRect, over time: TimeInterval, key: String) {
        guard let layer else { return }
        let dx = old.minX - new.minX, dw = old.width - new.width
        MMotion.shift(layer, "position.x", by: dx + layer.anchorPoint.x * dw, over: time, key: key)
        for l in [layer, hills, veil] { MMotion.shift(l, "bounds.size.width", by: dw, over: time, key: key) }
        for l in [hills, veil as CALayer] { MMotion.shift(l, "position.x", by: l.anchorPoint.x * dw, over: time, key: key) }
    }
    override func updateLayer() {
        let p = ArtColours.of(dark: effectiveAppearance.isDarkArt)
        // the same as painting the hills at `hillShow` through a mask, without the extra pass a mask costs; the night
        // fills the whole page and has no veil (app.css, `.mw-home>.bg`)
        veil.colors = [p.sheet.copy(alpha: 1 - p.hillShow)!, p.sheet]
        veil.isHidden = p.hillEmber != nil || hills.isHidden
        see()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); see() }
    override func viewDidHide() { super.viewDidHide(); see() }
    override func viewDidUnhide() { super.viewDidUnhide(); see() }

    /// Only for `cacheDisplay`: painted on the spot.
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDarkArt, p = ArtColours.of(dark: dark), k = max(bounds.width / Hills.size.width, bounds.height / Hills.size.height)
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect: bounds, xRadius: corner, yRadius: corner).addClip()
        Hills.image(dark: dark)?.drawForPreview(in: CGRect(x: bounds.midX - Hills.size.width * k / 2, y: bounds.midY - Hills.size.height * k / 2, width: Hills.size.width * k, height: Hills.size.height * k))
        if p.hillEmber != nil { return }
        let g = CGGradient(colorsSpace: ArtCanvas.space, colors: [p.sheet.copy(alpha: 1 - p.hillShow)!, p.sheet] as CFArray, locations: [0, 1])!
        NSGraphicsContext.current?.cgContext.drawLinearGradient(g, start: CGPoint(x: 0, y: bounds.maxY), end: CGPoint(x: 0, y: bounds.maxY - bounds.height * 0.72), options: [.drawsAfterEndLocation])
    }

    private func see() {
        guard window != nil, !isHiddenOrHasHiddenAncestor else {
            guard letGo == nil, painted != nil || wanted != nil else { return }
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.release() } }
            letGo = w
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.keepsFor, execute: w)
            return
        }
        letGo?.cancel(); letGo = nil
        let dark = effectiveAppearance.isDarkArt
        guard painted != dark, wanted != dark else { return }
        wanted = dark
        Hills.paint(dark: dark) { [weak self] img in
            guard let self, self.wanted == dark, let img else { return }
            let first = self.painted == nil
            self.wanted = nil; self.painted = dark
            self.hills.contents = img
            self.hills.isHidden = false; self.veil.isHidden = dark
            guard first, ArtView.mayMove(self) else { return }
            let f = CABasicAnimation(keyPath: "opacity")
            f.fromValue = 0; f.duration = 0.24
            self.layer?.add(f, forKey: "art.arrive")
        }
    }
    private func release() {
        letGo = nil; painted = nil; wanted = nil
        hills.contents = nil
        hills.isHidden = true; veil.isHidden = true
    }
}

/// The moon at the end of Home's greeting. Only in the dark; by day the sun is in the hills.
@MainActor final class MoonView: ArtView {
    private lazy var picture = ArtPicture.named("moon")
    override init(frame: NSRect = .zero) { super.init(frame: CGRect(x: 0, y: 0, width: 40, height: 40)) }
    override var artSize: CGSize { CGSize(width: 40, height: 40) }
    override func still(scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        guard appearance.isDarkArt else { return nil }
        return ArtCache.shared.image("moon|\(scale)") {
            ArtCanvas.image(artSize, scale: scale) { Self.paint(picture, in: CGRect(origin: .zero, size: artSize), $0) }
        }
    }
    static func paint(_ m: ArtPicture?, in r: CGRect, _ c: CGContext) { m?.paint(in: r, c, .init(colour: { $0 == "moon" ? ArtColours.moon : ArtColours.moonSeas }, needs: ArtColours.moon, glow: ArtColours.moon)) }
}

/// One of the three painted papers a person may put behind the window (Settings, Appearance), under a veil of the
/// desk's colour so that the sidebar's words stay readable. Kept only while it is on screen.
@MainActor final class BackdropView: NSView {
    var name: String { didSet { if name != oldValue { shown = nil; needsDisplay = true } } }
    private var shown: (name: String, dark: Bool)?
    private let paper = CALayer(), veil = CALayer()
    static let veilStrength: CGFloat = 0.28

    init(_ name: String) {
        self.name = name
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.masksToBounds = true
        paper.contentsGravity = .resizeAspectFill; paper.masksToBounds = true; paper.isOpaque = true
        for l in [paper, veil] { l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]; layer?.addSublayer(l) }
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    override func layout() { super.layout(); paper.frame = bounds; veil.frame = bounds }
    override func updateLayer() {
        let dark = effectiveAppearance.isDarkArt
        veil.backgroundColor = ArtColours.of(dark: dark).desk.copy(alpha: Self.veilStrength)
        guard window != nil, shown?.name != name || shown?.dark != dark else { return }
        shown = (name, dark)
        paper.contents = Self.image(name, dark: dark)
    }
    nonisolated static func image(_ name: String, dark: Bool, size: CGSize = Hills.size, scale: CGFloat = 1) -> CGImage? {
        ArtCanvas.image(size, scale: scale, opaque: true) { Strip.paintPaper(name, in: CGRect(origin: .zero, size: size), dark: dark, $0) }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { shown = nil; paper.contents = nil } else { needsDisplay = true }
    }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.isDarkArt
        Self.image(name, dark: dark, size: bounds.size)?.drawForPreview(in: bounds)
        NSColor(cgColor: ArtColours.of(dark: dark).desk.copy(alpha: Self.veilStrength)!)?.setFill(); bounds.fill(using: .sourceOver)
    }
}
