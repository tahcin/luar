import Accelerate
import AppKit
import IOSurface

// Luar's drawings (docs/REDESIGN.md, "Icons" and "The lantern"). The shapes come from the prototype through
// scripts/export-art.mjs into Resources/Art; this file reads them, gives them their colours and keeps the few
// tinted images that are on screen. Lanterns are in ComponentsLantern, crests and rings in ComponentsCrest, the
// large lantern and the hills in ComponentsScenery, the contact sheets in ComponentsArtSheets.
//
//   ArtIcon("branch", size: 16)                       a view; `name`, `state` and `tint` can change
//   Art.nsImage("branch", size: 16)                   a template image for menus and buttons
//   Art.draw("branch", in: rect, tint: .labelColor)   into the current drawing
//   ArtScene("nothing-changed", width: 200)           an empty state's drawing
//
// Everything is one still image on a layer. Movement (ArtFrames) is a few images drawn beforehand and played by
// Core Animation, so nothing here owns a timer or a display link, and at rest nothing runs.

// Its colours are the design tokens (`ArtColours`, DesignTokensPaper.swift).

/// The serif of stamps and titles: the design tokens' one.
enum ArtFont {
    static func serif(_ size: CGFloat, bold: Bool = true) -> NSFont { DT.iowan(size, bold: bold) }
}

extension NSAppearance {
    var isDarkArt: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

// MARK: - Stillness

/// One test for "keep still", for every drawing that moves: the app's own Movement setting first, then macOS's
/// Reduce Motion (docs/redesign/BUILD-PLAN.md, "Foundations": one `calm` for both).
@MainActor enum Calm {
    enum Movement: String, CaseIterable { case system, full, reduced }
    /// Settings writes this; `system` (nothing stored) follows macOS.
    static let key = "settings.movement"
    #if DEBUG
    static var pretend: Movement?
    #endif
    static var movement: Movement {
        get {
            #if DEBUG
            if let pretend { return pretend }
            #endif
            return UserDefaults.standard.string(forKey: key).flatMap(Movement.init) ?? .system
        }
        set {
            if newValue == .system { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
            LuarSettings.changed(key)
        }
    }
    static var on: Bool {
        if !MMotion.enabled || MMotion.forceReduce { return true }
        switch movement {
        case .reduced: return true
        case .full: return false
        case .system: return MMotion.reduceMotion
        }
    }
}

// MARK: - Shapes

/// How a drawing is meant right now. `needs` lights its dark place in the accent, for the one thing that wants you.
enum ArtState: UInt8, CaseIterable { case normal, selected, disabled, needs }

@MainActor enum Art {
    enum Kind: String { case interface, projects, commands }
    struct Glyph { let line, dark: CGPath?; let grid: CGFloat }

    /// Resources/Art: the app bundle's, else the repo's above a `swift build` binary, else the repo this file was
    /// compiled from (the same search as MarkdownView's).
    static let folder: URL? = {
        var at: [URL] = []
        if let r = Bundle.main.resourceURL { at.append(r) }
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 { at.append(dir.appendingPathComponent("Resources")); dir.deleteLastPathComponent() }
        if Bundle.main.bundleIdentifier == nil {
            at.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources"))
        }
        return at.map { $0.appendingPathComponent("Art", isDirectory: true) }
            .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("interface.json").path) }
    }()

    nonisolated static func json(_ file: String) -> [String: Any] {
        guard let url = folder?.appendingPathComponent(file), let d = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o
    }
    nonisolated static func grey(_ file: String) -> CGImage? {
        guard let url = folder?.appendingPathComponent(file), let p = CGDataProvider(url: url as CFURL) else { return nil }
        return CGImage(pngDataProviderSource: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // Read on first use, each file by itself, and turned into paths one drawing at a time.
    private static let interface = json("interface.json") as? [String: [[String]]] ?? [:]
    private static let projects = json("projects.json") as? [String: [[String]]] ?? [:]
    private static let commands = json("commands.json") as? [String: [[String]]] ?? [:]
    private static func table(_ name: String) -> [String: [[String]]] {
        name.hasPrefix("p-") ? projects : name.hasPrefix("cmd-") ? commands : interface
    }
    private static var glyphs: [String: Glyph] = [:]

    static func names(_ kind: Kind) -> [String] {
        (kind == .interface ? interface : kind == .projects ? projects : commands).keys.sorted()
    }
    static func has(_ name: String) -> Bool { table(name)[name] != nil }

    /// The drawing for a size: one up to 18 pt, one up to 32, one above.
    static func glyph(_ name: String, size: CGFloat) -> Glyph? {
        let tier = size <= 18 ? 0 : size <= 32 ? 1 : 2, key = "\(name)#\(tier)"
        if let g = glyphs[key] { return g }
        guard let all = table(name)[name], all.count == 3 else { return nil }
        let g = Glyph(line: path(all[tier][0]), dark: path(all[tier][1]), grid: name.hasPrefix("cmd-") ? 28 : 16)
        glyphs[key] = g
        return g
    }

    /// The exporter's paths: whole numbers in hundredths, M absolute, l c q relative to the point before, z.
    nonisolated static func path(_ s: String) -> CGPath? {
        guard !s.isEmpty else { return nil }
        let out = CGMutablePath(), b = Array(s.utf8)
        var i = 0, cmd: UInt8 = 0, x = 0, y = 0, sx = 0, sy = 0, v = [0, 0, 0, 0, 0, 0]
        func number() -> Int {
            while i < b.count, b[i] == 32 { i += 1 }
            var neg = false, n = 0
            if i < b.count, b[i] == 45 { neg = true; i += 1 }
            while i < b.count, b[i] >= 48, b[i] <= 57 { n = n * 10 + Int(b[i] - 48); i += 1 }
            return neg ? -n : n
        }
        func p(_ a: Int, _ c: Int) -> CGPoint { CGPoint(x: CGFloat(a) / 100, y: CGFloat(c) / 100) }
        while i < b.count {
            if b[i] == 122 { out.closeSubpath(); x = sx; y = sy; i += 1; continue }
            if b[i] >= 65 { cmd = b[i]; i += 1 }
            let n = cmd == 99 ? 6 : cmd == 113 ? 4 : 2, start = i
            for k in 0..<n { v[k] = number() }
            guard i > start else { return nil }
            switch cmd {
            case 77: x = v[0]; y = v[1]; sx = x; sy = y; out.move(to: p(x, y))
            case 108: x += v[0]; y += v[1]; out.addLine(to: p(x, y))
            case 99: out.addCurve(to: p(x + v[4], y + v[5]), control1: p(x + v[0], y + v[1]), control2: p(x + v[2], y + v[3])); x += v[4]; y += v[5]
            case 113: out.addQuadCurve(to: p(x + v[2], y + v[3]), control: p(x + v[0], y + v[1])); x += v[2]; y += v[3]
            default: return nil
            }
        }
        return out
    }

    // MARK: Drawing

    /// Draws with y going down (a flipped view, or `ArtCanvas`). `tint` is the ink.
    static func paint(_ name: String, in r: CGRect, state: ArtState = .normal, tint: CGColor, needs: CGColor, size: CGFloat? = nil, _ c: CGContext) {
        guard let g = glyph(name, size: size ?? min(r.width, r.height)) else { return }
        c.saveGState()
        c.translateBy(x: r.minX, y: r.minY)
        c.scaleBy(x: r.width / g.grid, y: r.height / g.grid)
        if state == .disabled { c.setAlpha(0.38); c.beginTransparencyLayer(auxiliaryInfo: nil) }
        let lit = state == .needs
        for (p, colour) in [(g.dark, lit ? needs : tint), (g.line, lit && g.dark == nil ? needs : tint)] {
            guard let p else { continue }
            c.setFillColor(colour)
            c.addPath(p)
            c.fillPath()
            if state == .selected {                       // a heavier hand
                c.setStrokeColor(tint); c.setLineWidth(0.4 * g.grid / 16); c.setLineJoin(.round)
                c.addPath(p)
                c.strokePath()
            }
        }
        if state == .disabled { c.endTransparencyLayer() }
        c.restoreGState()
    }

    /// Into whatever is being drawn now (a cell, an attachment, a `draw(_:)`), whichever way up it is.
    static func draw(_ name: String, in r: CGRect, state: ArtState = .normal, tint: NSColor = .labelColor) {
        guard let g = NSGraphicsContext.current else { return }
        let c = g.cgContext, dark = NSAppearance.currentDrawing().isDarkArt
        c.saveGState()
        if !g.isFlipped { c.translateBy(x: 0, y: r.minY + r.maxY); c.scaleBy(x: 1, y: -1) }
        paint(name, in: r, state: state, tint: tint.cgColor, needs: ArtColours.of(dark: dark).needs, c)
        c.restoreGState()
    }

    /// A tinted image for a layer, kept while it is in use.
    static func image(_ name: String, size: CGFloat, state: ArtState = .normal, tint: NSColor, scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        let dark = appearance.isDarkArt
        var ink = ArtColours.of(dark: dark).ink
        appearance.performAsCurrentDrawingAppearance { ink = tint.usingColorSpace(.sRGB)?.cgColor ?? ink }
        return ArtCache.shared.image("\(name)|\(size)|\(scale)|\(state.rawValue)|\(dark)|\(ArtCache.key(ink))") {
            ArtCanvas.image(CGSize(width: size, height: size), scale: scale) { c in
                paint(name, in: CGRect(x: 0, y: 0, width: size, height: size), state: state, tint: ink, needs: ArtColours.of(dark: dark).needs, c)
            }
        }
    }

    /// For menus, buttons and anything else of macOS's own: a template image, sharp at 1x and 2x. `state == .needs`
    /// carries its accent, so that one is not a template and is drawn for the appearance it lands in.
    static func nsImage(_ name: String, size: CGFloat, state: ArtState = .normal) -> NSImage {
        let lit = state == .needs, s = NSSize(width: size, height: size)
        let img = NSImage(size: s, flipped: true) { r in
            draw(name, in: r, state: state, tint: lit ? ArtColours.dynamic(\.ink) : .black)
            return true
        }
        img.isTemplate = !lit
        return img
    }
}

// MARK: - Images

/// Off-screen drawing with y going down, one point per unit, in the layout Core Animation takes as it is.
enum ArtCanvas {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func image(_ size: CGSize, scale: CGFloat, opaque: Bool = false, _ body: (CGContext) -> Void) -> CGImage? {
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard w > 0, h > 0 else { return nil }
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipFirst : .premultipliedFirst
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: alpha.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.translateBy(x: 0, y: CGFloat(h))
        c.scaleBy(x: scale, y: -scale)
        body(c)
        return c.makeImage()
    }

    /// The same for something large on a layer, best painted on another thread. An image of ours Core Animation turns into the
    /// screen's colours point by point as it takes it over, on the main thread: 15 to 25 ms for a Settings page's strip, 50
    /// for the hills. A surface it takes as it is, and the window server does the colours.
    static func surface(_ size: CGSize, scale: CGFloat, opaque: Bool = false, _ body: (CGContext) -> Void) -> IOSurface? {
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard w > 0, h > 0, let s = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4, .pixelFormat: 0x42475241 /* BGRA */]) else { return nil }
        s.setAttachment(space.copyPropertyList() as Any, forKey: "IOSurfaceColorSpace")
        s.lock(options: [], seed: nil)
        defer { s.unlock(options: [], seed: nil) }
        memset(s.baseAddress, 0, s.allocationSize)
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipFirst : .premultipliedFirst
        guard let c = CGContext(data: s.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: s.bytesPerRow, space: space, bitmapInfo: alpha.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.translateBy(x: 0, y: CGFloat(h))
        c.scaleBy(x: scale, y: -scale)
        body(c)
        c.flush()
        if opaque {   // the fourth byte is nobody's there
            var b = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: s.bytesPerRow)
            vImageOverwriteChannelsWithScalar_ARGB8888(255, &b, &b, 0x1, vImage_Flags(kvImageNoFlags))
        }
        return s
    }
    /// What a layer shows as an image, whichever of the two it has: for pictures and checks.
    static func image(on layer: CALayer) -> CGImage? {
        guard let x = layer.contents else { return nil }
        if CFGetTypeID(x as CFTypeRef) == CGImage.typeID { return (x as! CGImage) }
        guard let s = x as? IOSurface else { return nil }
        s.lock(options: .readOnly, seed: nil)
        defer { s.unlock(options: .readOnly, seed: nil) }
        return CGContext(data: s.baseAddress, width: s.width, height: s.height, bitsPerComponent: 8, bytesPerRow: s.bytesPerRow, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
    }
}

extension CGImage {
    /// Into a drawing that has y going down.
    func drawFlipped(in r: CGRect, _ c: CGContext) {
        c.saveGState()
        c.translateBy(x: r.minX, y: r.maxY); c.scaleBy(x: 1, y: -1)
        c.draw(self, in: CGRect(origin: .zero, size: r.size))
        c.restoreGState()
    }
    /// Into the y-down drawing of a view that normally shows this on a layer: `cacheDisplay` only sees `draw(_:)`.
    @MainActor func drawForPreview(in r: CGRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.saveGState()
        c.translateBy(x: r.minX, y: r.maxY)
        c.scaleBy(x: 1, y: -1)
        c.draw(self, in: CGRect(origin: .zero, size: r.size))
        c.restoreGState()
    }
}

/// The still images on screen: small, and forgotten in the order they were last asked for. A layer keeps the
/// image it shows, so forgetting one never blanks anything.
@MainActor final class ArtCache {
    static let shared = ArtCache()
    let limit = 1_500_000
    private(set) var bytes = 0
    private(set) var drawn = 0
    private var kept: [String: (image: CGImage, used: Int)] = [:]
    private var clock = 0
    var count: Int { kept.count }

    func image(_ key: String, _ make: () -> CGImage?) -> CGImage? {
        clock += 1
        if let hit = kept[key] { kept[key]!.used = clock; return hit.image }
        guard let img = make() else { return nil }
        drawn += 1
        let cost = img.bytesPerRow * img.height
        guard cost < limit / 4 else { return img }        // a large one belongs to the view that shows it
        kept[key] = (img, clock)
        bytes += cost
        if bytes > limit {
            for (k, v) in kept.sorted(by: { $0.value.used < $1.value.used }) where bytes > limit * 3 / 4 {
                kept[k] = nil
                bytes -= v.image.bytesPerRow * v.image.height
            }
        }
        return img
    }
    func empty() { kept = [:]; bytes = 0; large = [] }

    /// The last few large ones (an empty state's drawing, a project's lantern), for a while: they come back within moments
    /// when something is closed and taken back, in the middle of a movement, and take a few ms each to draw.
    private var large: [(key: String, image: CGImage)] = []
    private var letGo: DispatchWorkItem?
    static let keepsLarge = 3, keepsFor = 60.0
    func large(_ key: String, _ make: () -> CGImage?) -> CGImage? {
        let had = large.first { $0.key == key }?.image
        guard let img = had ?? make() else { return nil }
        if had == nil { drawn += 1 }
        large.removeAll { $0.key == key }
        large.append((key, img))
        if large.count > Self.keepsLarge { large.removeFirst() }
        letGo?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.large = [] } }
        letGo = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keepsFor, execute: w)
        return img
    }

    static func key(_ c: CGColor) -> String {
        (c.components ?? []).map { String(Int(($0 * 255).rounded()), radix: 16) }.joined(separator: ".")
    }
}

/// Movement: pictures drawn beforehand, played once by Core Animation over the still one underneath.
@MainActor enum ArtFrames {
    static let key = "art.frames"
    /// How many pictures `seconds` gets: 60 a second, fewer when they are large.
    static func count(_ seconds: Double, bytesEach: Int) -> Int {
        let n = Int((seconds * 60).rounded(.up))
        return max(2, min(n, max(10, 5_000_000 / max(1, bytesEach))))
    }
    static func play(_ frames: [CGImage], over seconds: Double, on layer: CALayer) {
        let a = CAKeyframeAnimation(keyPath: "contents")
        a.values = frames
        a.calculationMode = .discrete
        a.duration = seconds
        layer.add(a, forKey: key)
    }
}

/// A view that shows one still picture, centred on whole pixels. Subclasses say how large it is and draw it.
/// It takes no clicks: the row or button it sits in does.
@MainActor class ArtView: NSView {
    let art = CALayer()
    /// The drawing's own size, and how far its ink may reach outside it (light, a swing, smoke).
    var artSize: CGSize { .zero }
    var artOutset: NSEdgeInsets { .init() }
    /// The still picture for now, covering `artSize` and `artOutset`. y goes down.
    func still(scale: CGFloat, appearance: NSAppearance) -> CGImage? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.masksToBounds = false
        art.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull(), "transform": NSNull()]
        layer?.addSublayer(art)
        setAccessibilityElement(false)
        setAccessibilityRole(.image)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override var intrinsicContentSize: NSSize { artSize }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    var artScale: CGFloat { window?.backingScaleFactor ?? 2 }

    /// A large picture: everything it depends on, and how it is painted, on any thread. Where it is seen that is done beside
    /// the main thread, and only when something of it is another. nil: `still`.
    struct Large { let key: AnyHashable; let paint: @Sendable (CGContext) -> Void }
    func large(dark: Bool) -> Large? { nil }
    private struct Shown: Equatable { let key: AnyHashable, size: CGSize, scale: CGFloat, dark, loud: Bool }
    private var shown: Shown?, asked: Shown?

    /// Where the picture goes, with its outset.
    var artFrame: CGRect {
        let s = artScale, o = artOutset, z = artSize
        let x = ((bounds.width - z.width) / 2 * s).rounded() / s, y = ((bounds.height - z.height) / 2 * s).rounded() / s
        return CGRect(x: x - o.left, y: y - o.top, width: z.width + o.left + o.right, height: z.height + o.top + o.bottom)
    }
    override func updateLayer() { showStill() }
    func showStill() {
        art.contentsScale = artScale
        art.frame = artFrame
        let dark = effectiveAppearance.isDarkArt
        guard let big = large(dark: dark) else { art.contents = still(scale: artScale, appearance: effectiveAppearance); return }
        let want = Shown(key: big.key, size: art.frame.size, scale: artScale, dark: dark, loud: HighContrast.on), was = shown
        guard want != shown else { asked = nil; return }
        // the whole window turns light or dark in one step
        guard MMotion.canAnimate(self), was == nil || was?.dark == dark else {
            shown = want; asked = nil
            art.contents = ArtCanvas.surface(want.size, scale: want.scale, big.paint)
            return
        }
        guard want != asked else { return }
        asked = want
        let paint = big.paint
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let s = ArtCanvas.surface(want.size, scale: want.scale, paint)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.asked == want else { return }
                    let first = self.art.contents == nil
                    self.shown = want; self.asked = nil
                    self.art.contents = s
                    if first, self.mayMove, !self.isShutAway { MMotion.run(self.art, "opacity", from: 0, to: 1, duration: DT.Motion.fast, key: "art.arrive") }
                }
            }
        }
    }
    override func layout() { super.layout(); if art.frame != artFrame { art.frame = artFrame } }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    /// Only for `cacheDisplay` (the PNG previews): on screen the layer has the picture.
    override func draw(_ dirtyRect: NSRect) {
        still(scale: artScale, appearance: effectiveAppearance)?.drawForPreview(in: artFrame)
    }

    /// Whether a change here would be seen, and may move.
    var mayMove: Bool { Self.mayMove(self) }
    static func mayMove(_ v: NSView) -> Bool {
        #if DEBUG
        if movesForChecks { return !Calm.on }
        #endif
        return !Calm.on && MMotion.canAnimate(v)
    }
    #if DEBUG
    static var movesForChecks = false
    var stillForChecks: CGImage? { still(scale: artScale, appearance: effectiveAppearance) }
    #endif
    /// What a person using VoiceOver hears; nil for a drawing beside words that already say it.
    func speak(_ words: String?) {
        setAccessibilityElement(words != nil)
        setAccessibilityLabel(words)
    }
}

/// An interface icon, project drawing or command icon.
@MainActor final class ArtIcon: ArtView {
    var name: String { didSet { if name != oldValue { needsDisplay = true } } }
    var state: ArtState { didSet { if state != oldValue { needsDisplay = true } } }
    var tint: NSColor { didSet { if tint != oldValue { needsDisplay = true } } }
    var size: CGFloat { didSet { if size != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }

    init(_ name: String, size: CGFloat = 16, state: ArtState = .normal, tint: NSColor? = nil, label: String? = nil) {
        self.name = name; self.size = size; self.state = state; self.tint = tint ?? ArtColours.dynamic(\.ink)
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        speak(label)
    }
    override var artSize: CGSize { CGSize(width: size, height: size) }
    override func still(scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        Art.image(name, size: size, state: state, tint: tint, scale: scale, appearance: appearance)
    }
}

// MARK: - Pictures made of paths

/// What a drawing shows of the moment: the light on or off, whose crest, which lanterns, what is written on it.
struct ArtMoment: Equatable {
    var lit = true, sound = true
    var crest = "mountain"
    /// For a drawing with a lantern for each session; empty keeps the ones it was drawn with.
    var states: [LanternState] = []
    /// Lines of text that take the place of the drawn ones.
    var lines: [String] = []
}

/// One piece of a picture. Colours are named by what they are for.
struct ArtOp {
    enum Shape {
        case path(CGPath, less: CGPath?, evenOdd: Bool)
        /// A turned grid of dots: pitch, radius, angle.
        case tone(CGPath, less: CGPath?, [CGFloat])
        case weave(CGPath, cell: CGPath, size: CGSize, turn: CGFloat, line: CGFloat, alpha: CGFloat)
        /// A place for a lantern, a crest or a line of text, which the app draws itself.
        case lantern(LanternState, Lantern.Tier, CGAffineTransform, paper: String?)
        case crest(CGFloat, CGAffineTransform)
        case text(String, CGAffineTransform, CGPoint, size: CGFloat, bold: Bool, face: String, middle: Bool)
    }
    let shape: Shape, within: CGPath?
    let fill, stroke: String?
    let width, alpha: CGFloat
    let roundCap, roundJoin, halo: Bool
    let dash: [CGFloat], when: [String]
    /// Which of several lanterns it belongs to.
    let at: Int?

    init?(_ o: [String: Any]) {
        func num(_ k: String, _ o: [String: Any]) -> CGFloat? { (o[k] as? NSNumber).map { CGFloat($0.doubleValue) } }
        func list(_ k: String) -> [CGFloat] { (o[k] as? [NSNumber] ?? []).map { CGFloat($0.doubleValue) } }
        func path(_ k: String) -> CGPath? { (o[k] as? String).flatMap(Art.path) }
        let m = list("m"), t = m.count == 6 ? CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5]) : .identity
        if let s = (o["lantern"] as? String).flatMap(LanternState.init) {
            shape = .lantern(s, ["xs": .xs, "s": .s, "m": .m][o["tier"] as? String ?? ""] ?? .l, t, paper: o["paper"] as? String)
        } else if let z = num("crest", o) { shape = .crest(z, t)
        } else if let s = o["text"] as? String {
            shape = .text(s, t, CGPoint(x: num("x", o) ?? 0, y: num("y", o) ?? 0), size: num("size", o) ?? 12, bold: o["bold"] != nil, face: o["face"] as? String ?? "sans", middle: o["middle"] != nil)
        } else if let d = path("d") {
            let tone = list("tone")
            if tone.count == 3 { shape = .tone(d, less: path("less"), tone)
            } else if let w = o["weave"] as? [String: Any], let cell = (w["d"] as? String).flatMap(Art.path) {
                shape = .weave(d, cell: cell, size: CGSize(width: num("w", w) ?? 5, height: num("h", w) ?? 5), turn: num("turn", w) ?? 0, line: num("line", w) ?? 1, alpha: num("o", w) ?? 1)
            } else { shape = .path(d, less: path("less"), evenOdd: o["e"] != nil) }
        } else { return nil }
        within = path("in"); fill = o["f"] as? String; stroke = o["s"] as? String; width = num("w", o) ?? 1; alpha = num("o", o) ?? 1
        roundCap = o["c"] != nil; roundJoin = o["j"] != nil; halo = o["halo"] != nil; dash = list("dash")
        when = (o["k"] as? String)?.split(separator: " ").map(String.init) ?? []; at = o["at"] as? Int
    }

    /// The room a drawn piece takes; places for a lantern, a crest or words have none of their own.
    var reach: CGRect { if case .path(let d, _, _) = shape { return d.boundingBox.insetBy(dx: -width / 2, dy: -width / 2) }; return .null }

    /// What the piece needs to know: colours, how strongly its kind shows now, and the moment.
    struct Ways {
        var colour: (String) -> CGColor
        var needs: CGColor, glow: CGColor
        var shows: ([String], Bool) -> CGFloat = { _, _ in 1 }
        var now = ArtMoment()
    }
    /// A plain shape, on whatever thread.
    func paintPath(_ c: CGContext, _ colour: (String) -> CGColor) {
        guard case .path(let d, _, let evenOdd) = shape else { return }
        if let fill { c.addPath(d); c.setFillColor(colour(fill)); c.fillPath(using: evenOdd ? .evenOdd : .winding) }
        if let stroke {
            c.setStrokeColor(colour(stroke)); c.setLineWidth(width)
            c.setLineCap(roundCap ? .round : .butt); c.setLineJoin(roundJoin ? .round : .miter); c.setMiterLimit(4)
            if !dash.isEmpty { c.setLineDash(phase: 0, lengths: dash) }
            c.addPath(d); c.strokePath()
        }
    }
    func paint(_ c: CGContext, _ w: Ways, line: inout Int) {
        let state = at.flatMap { $0 < w.now.states.count ? w.now.states[$0] : nil }
        if halo, let state, state != .working { return }
        let a = alpha * w.shows(when, halo)
        guard a > 0.001 else { return }
        c.saveGState()
        defer { c.restoreGState() }
        if when.contains("door"), !w.now.lit { c.translateBy(x: -89, y: 0) }
        if let within { c.addPath(within); c.clip() }
        c.setAlpha(a)
        let ink = w.colour(fill ?? "ink")
        switch shape {
        case .path: paintPath(c, w.colour)
        case .tone(let d, let less, let t):
            c.addPath(d); c.clip()
            if let less { c.addRect(CGRect(x: -500, y: -500, width: 2000, height: 2000)); c.addPath(less); c.clip(using: .evenOdd) }
            c.addPath(Self.dots(over: d.boundingBox, pitch: t[0], radius: t[1], turn: t[2])); c.setFillColor(ink); c.fillPath()
        case .weave(let d, let cell, let size, let turn, let line, let strength):
            c.addPath(d); c.clip()
            c.setAlpha(a * strength); c.setStrokeColor(ink); c.setLineWidth(line)
            // in small lots: one path of all its threads took 130 ms (no thread lies over another, so it looks the same)
            var n = 0
            Self.cells(over: d.boundingBox, size, turn: turn) { t in
                c.addPath(Self.at(cell, t)); n += 1
                if n % 24 == 0 { c.strokePath() }
            }
            c.strokePath()
        case .lantern(let drawn, let tier, let m, let paper):
            let s = state ?? drawn, lamp = at != nil && s != .working        // a quiet one among lit ones is ordinary ink on paper
            var n = s.numbers
            n.ink = 1
            c.concatenate(m)
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            Lantern.paint(n, tier, Lantern.Paint(ink: lamp ? w.colour("ink") : ink, needs: w.needs, halo: w.glow, paper: lamp ? w.colour("paper") : paper.map(w.colour)), c)
            c.endTransparencyLayer()
        case .crest(let z, let m):
            c.concatenate(m)
            Crest.paint(w.now.crest, in: CGRect(x: 0, y: 0, width: z, height: z), tint: ink, c)
        case .text(let drawn, let m, let p, let size, let bold, let face, let middle):
            let s = w.now.lines.isEmpty || middle ? drawn : line < w.now.lines.count ? w.now.lines[line] : ""
            if !middle { line += 1 }
            let font = face == "serif" ? ArtFont.serif(size, bold: bold) : face == "mono" ? NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular) : .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink]))
            c.concatenate(m)
            c.translateBy(x: p.x - (middle ? CTLineGetTypographicBounds(l, nil, nil, nil) / 2 : 0), y: p.y); c.scaleBy(x: 1, y: -1)
            c.setShouldSmoothFonts(false)
            c.textMatrix = .identity; c.textPosition = .zero
            CTLineDraw(l, c)
        }
    }
    /// The cells of a turned grid that cover `r`.
    private static func cells(over r: CGRect, _ size: CGSize, turn: CGFloat, _ each: (CGAffineTransform) -> Void) {
        let t = CGAffineTransform(rotationAngle: turn * .pi / 180), b = r.applying(t.inverted()).insetBy(dx: -size.width, dy: -size.height)
        for i in Int((b.minX / size.width).rounded(.down))...Int((b.maxX / size.width).rounded(.up)) {
            for j in Int((b.minY / size.height).rounded(.down))...Int((b.maxY / size.height).rounded(.up)) {
                each(CGAffineTransform(translationX: CGFloat(i) * size.width, y: CGFloat(j) * size.height).concatenating(t))
            }
        }
    }
    static func dots(over r: CGRect, pitch: CGFloat, radius: CGFloat, turn: CGFloat) -> CGPath {
        let out = CGMutablePath(), near = r.insetBy(dx: -radius, dy: -radius)
        cells(over: r, CGSize(width: pitch, height: pitch), turn: turn) { t in
            let p = CGPoint(x: pitch / 2, y: pitch / 2).applying(t)
            if near.contains(p) { out.addEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)) }
        }
        return out
    }
    private static func at(_ p: CGPath, _ t: CGAffineTransform) -> CGPath { withUnsafePointer(to: t) { p.copy(using: $0) } ?? p }
    static func tiled(_ cell: CGPath, _ size: CGSize, turn: CGFloat, over r: CGRect) -> CGPath {
        let out = CGMutablePath()
        cells(over: r, size, turn: turn) { out.addPath(cell, transform: $0) }
        return out
    }
}

/// A drawing on its own grid. Read when a view asks for it and forgotten with the view.
struct ArtPicture {
    let size: CGSize, alt: String, ops: [ArtOp]
    /// Where its corner is on the grid it was drawn on (the cat's tail is a cutting from the strip above it).
    let origin: CGPoint

    init(_ s: [String: Any]) {
        origin = CGPoint(x: (s["x"] as? NSNumber)?.doubleValue ?? 0, y: (s["y"] as? NSNumber)?.doubleValue ?? 0)
        func num(_ k: String) -> CGFloat { (s[k] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 1 }
        size = CGSize(width: num("w"), height: num("h")); alt = s["alt"] as? String ?? ""
        ops = (s["ops"] as? [[String: Any]] ?? []).compactMap(ArtOp.init)
    }
    private init(size: CGSize, alt: String, origin: CGPoint, ops: [ArtOp]) { self.size = size; self.alt = alt; self.origin = origin; self.ops = ops }
    /// The same picture with other pieces.
    func with(_ ops: [ArtOp]) -> ArtPicture { ArtPicture(size: size, alt: alt, origin: origin, ops: ops) }
    /// The exporter writes a picture a line, so only the one that is asked for is read.
    @MainActor static func named(_ name: String) -> ArtPicture? {
        guard let url = Art.folder?.appendingPathComponent("scenes.json"), let all = try? Data(contentsOf: url), let at = all.range(of: Data("\n\"\(name)\":".utf8)) else { return nil }
        var line = all[at.upperBound..<(all[at.upperBound...].firstIndex(of: 10) ?? all.endIndex)]
        if line.last == UInt8(ascii: ",") { line = line.dropLast() }
        return (try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]).map(ArtPicture.init)
    }

    func paint(in r: CGRect, _ c: CGContext, _ w: ArtOp.Ways) {
        c.saveGState()
        c.translateBy(x: r.minX, y: r.minY)
        c.scaleBy(x: r.width / size.width, y: r.height / size.height)
        var line = 0
        for o in ops { o.paint(c, w, line: &line) }
        c.restoreGState()
    }
    /// The usual colours of a scene, on the sheet.
    static func ways(_ p: ArtColours) -> ArtOp.Ways {
        ArtOp.Ways(colour: { role in
            switch role {
            case _ where role.hasPrefix("#"): return Strip.colour(role)
            case "paper": return p.sheet
            case "desk": return p.desk
            case "needs": return p.needs
            case "glow": return p.needsSoft
            case "ink3": return p.ink3
            case "ink4": return p.ink4
            case "black": return ArtColours.black
            case "white": return ArtColours.white
            default: return p.ink
            }
        }, needs: p.needs, glow: p.needsSoft)
    }
}

/// The drawing of an empty state: no-sessions, no-projects, nothing-changed, all-done, no-tasks, no-pull-request,
/// something-broke, welcome, waiting, clean-sheet, empty-folder, not-shared, no-history, nothing-found, git-waits, only-here,
/// off-branch, elsewhere, missing-tool, signed-out, gone, cant-show, no-accounts, and whatever art.js gains. 3 wide by 2 high unless it says otherwise.
@MainActor final class ArtScene: ArtView {
    /// Every scene the prototype has, by name; the project page's lantern is ProjectLantern's.
    static var names: [String] { Art.json("scenes.json").keys.filter { $0 != "lamp" && $0 != "moon" }.sorted() }
    let name: String, width: CGFloat
    private lazy var picture = ArtPicture.named(name)

    init(_ name: String, width: CGFloat = 200) {
        self.name = name; self.width = width
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: width))
        frame.size = artSize
        speak(picture?.alt)
        assert(picture != nil, "no scene called \(name)")
    }
    override var artSize: CGSize { CGSize(width: width, height: (width * (picture.map { $0.size.height / $0.size.width } ?? 2 / 3)).rounded()) }
    override func still(scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        guard let picture else { return nil }
        let p = ArtColours.of(dark: appearance.isDarkArt), z = artSize
        return ArtCache.shared.large("scene|\(name)|\(width)|\(scale)|\(appearance.isDarkArt)|\(HighContrast.on)") {
            ArtCanvas.image(z, scale: scale) { c in picture.paint(in: CGRect(origin: .zero, size: z), c, ArtPicture.ways(p)) }
        }
    }
}
