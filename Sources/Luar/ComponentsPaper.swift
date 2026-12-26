import AppKit
import CoreText

// Akari's paper: how text is placed, the slip under what is selected, and raised surfaces
// (docs/redesign/prototype/ui.css; tokens in DesignTokensPaper.swift).
//
//   MGround(.slip(14))        the white slip under a selected tab; sliding it draws nothing
//   MPaper(lift: .sheet)      raised paper: the work area, the prompt box; `.floating` for what floats
//   MGrounded                 what a view stands on: on the desk a selection is a slip, on paper it is a wash

// MARK: - Words

/// One line of type, measured once. Lines are kept without a colour, so a row that redraws in another ink reuses them.
@MainActor
enum MType {
    struct Line { let line: CTLine; let width, up, down: CGFloat }
    private struct Key: Hashable { let text: String; let font: NSFont }
    private static let limit = 512
    private static var now: [Key: Line] = [:]
    private static var before: [Key: Line] = [:]

    static func line(_ text: String, _ font: NSFont) -> Line {
        let key = Key(text: text, font: font)
        if let l = now[key] { return l }
        let l = before[key] ?? make(text, font)
        if now.count >= limit { before = now; now = [:]; now.reserveCapacity(limit) }
        now[key] = l
        return l
    }

    static func make(_ text: String, _ font: NSFont) -> Line {
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes(font)))
        return Line(line: l, width: CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)), up: rise(font), down: fall(font))
    }

    /// The browser's whole-point ascent and descent, by measure: it rounds a hair differently from NSFont's numbers at 15
    /// and at 11 pt.
    static func rise(_ font: NSFont) -> CGFloat { (font.ascender - 0.01).rounded() }
    static func fall(_ font: NSFont) -> CGFloat { (-font.descender + 0.19).rounded() }
    /// A line's width in a part that has padding around it: whole points, so that nothing stands between pixels.
    static func width(_ text: String, _ font: NSFont) -> CGFloat { line(text, font).width.rounded() }

    static func attributes(_ font: NSFont) -> [NSAttributedString.Key: Any] {
        // the one display size stands a hair closer (`letter-spacing: -.01em`)
        let all: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
        return font.pointSize == 34 ? all.merging([.kern: -0.34]) { $1 } : all
    }

    /// Where a line's baseline is in a box `height` high that starts at `top`: the browser's rule, so that a part has its
    /// words exactly where the prototype has them.
    static func baseline(_ l: Line, top: CGFloat, height: CGFloat) -> CGFloat {
        top + (height - l.up - l.down) / 2 + l.up
    }

    /// From fully there to gone: the end of a name that is too long.
    static let fade: CGImage? = {
        let n = 24
        var px = (0..<n).map { UInt8((255 * (1 - (Double($0) + 0.5) / Double(n))).rounded()) }
        return CGContext(data: &px, width: n, height: 1, bitsPerComponent: 8, bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(),
                         bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()
    }()
}

extension MDraw {
    /// `front`: the dots stand at the beginning (a folder whose end says most).
    enum Overflow { case dots, middle, fade, front }

    /// One line of text centred on `rect` by its line height, drawn as the new look does. What doesn't fit ends in dots,
    /// or fades over its last 12 pt (names in rows and headers): only then is anything clipped. Returns the width used.
    @discardableResult
    static func words(_ text: String, in rect: NSRect, font: NSFont, color: NSColor, align: NSTextAlignment = .left,
                      overflow: Overflow = .dots, line height: CGFloat? = nil, tail end: CGFloat = DT.Space.s12) -> CGFloat {
        guard !text.isEmpty, rect.width > 0, let g = NSGraphicsContext.current else { return 0 }
        let c = g.cgContext
        var l = MType.line(text, font)
        let long = l.width > rect.width + 0.5
        if long, overflow != .fade {
            let dots = MType.line("…", font).line
            if let cut = CTLineCreateTruncatedLine(l.line, Double(rect.width), overflow == .middle ? .middle : overflow == .front ? .start : .end, dots) {
                l = MType.Line(line: cut, width: CGFloat(CTLineGetTypographicBounds(cut, nil, nil, nil)), up: l.up, down: l.down)
            }
        }
        let w = min(l.width, rect.width)
        let x = align == .center ? rect.minX + (rect.width - w) / 2 : align == .right ? rect.maxX - w : rect.minX
        let h = height ?? DT.line(font.pointSize)
        // on a pixel of whatever this is drawn into
        let t = c.userSpaceToDeviceSpaceTransform, px = max(1, max(abs(t.a), abs(t.b)).rounded())
        let base = (MType.baseline(l, top: rect.midY - h / 2, height: h) * px).rounded() / px
        func put() {
            c.textMatrix = g.isFlipped ? CGAffineTransform(scaleX: 1, y: -1) : .identity
            c.textPosition = CGPoint(x: x, y: g.isFlipped ? base : rect.minY + rect.maxY - base)
            CTLineDraw(l.line, c)
        }
        c.saveGState()
        // The prototype's words are drawn without macOS's extra weight (`-webkit-font-smoothing: antialiased`).
        c.setShouldSmoothFonts(false)
        color.setFill()
        if long, overflow == .fade, let mask = MType.fade {
            let tail = min(end, rect.width), band = NSRect(x: rect.maxX - tail, y: rect.minY - 4, width: tail, height: rect.height + 8)
            c.saveGState()
            c.clip(to: NSRect(x: rect.minX - 2, y: band.minY, width: rect.width - tail + 2, height: band.height))
            put()
            c.restoreGState()
            c.clip(to: band, mask: mask)
            put()
        } else { put() }
        c.restoreGState()
        return w
    }

    /// One line with some of its letters standing out: what was searched for. Ends in dots. Returns the width used.
    @discardableResult
    static func words(_ text: String, marked: [NSRange], in rect: NSRect, font: NSFont, strong: NSFont, color: NSColor, markedColor: NSColor) -> CGFloat {
        guard !text.isEmpty, rect.width > 0, let g = NSGraphicsContext.current else { return 0 }
        let c = g.cgContext, colour = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let s = NSMutableAttributedString(string: text, attributes: [.font: font, colour: color.cgColor])
        for r in marked where NSMaxRange(r) <= s.length { s.addAttributes([.font: strong, colour: markedColor.cgColor], range: r) }
        var line = CTLineCreateWithAttributedString(s), w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        if w > rect.width + 0.5 {
            let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [.font: font, colour: color.cgColor]))
            if let cut = CTLineCreateTruncatedLine(line, Double(rect.width), .end, dots) { line = cut; w = CGFloat(CTLineGetTypographicBounds(cut, nil, nil, nil)) }
        }
        let l = MType.Line(line: line, width: w, up: MType.rise(font), down: MType.fall(font)), h = DT.line(font.pointSize)
        let t = c.userSpaceToDeviceSpaceTransform, px = max(1, max(abs(t.a), abs(t.b)).rounded())
        let base = (MType.baseline(l, top: rect.midY - h / 2, height: h) * px).rounded() / px
        c.saveGState()
        c.setShouldSmoothFonts(false)
        c.textMatrix = g.isFlipped ? CGAffineTransform(scaleX: 1, y: -1) : .identity
        c.textPosition = CGPoint(x: rect.minX, y: g.isFlipped ? base : rect.minY + rect.maxY - base)
        CTLineDraw(line, c)
        c.restoreGState()
        return min(w, rect.width)
    }

    /// Increase Contrast: an outline around a surface that is otherwise only a shade. Draws nothing without it.
    static func outline(_ rect: NSRect, radius: CGFloat) {
        guard Look.akari, HighContrast.on else { return }
        shape(rect, radius: radius, fill: nil, stroke: DT.outline)
    }
}

// MARK: - What a view stands on

/// Selection shows differently on the desk (a slip of white paper) and on paper (a wash). A container says which it is;
/// what is inside asks the nearest one that knows (`nil`: it doesn't, ask further out). Nobody knows: paper.
enum Ground { case desk, paper }

@MainActor protocol MGrounded: NSView { var ground: Ground? { get } }

/// A container that says "desk" for what is inside it. The sidebar's lists sit in one.
class MDesk: NSView, MGrounded {
    var ground: Ground? { .desk }
    override var isFlipped: Bool { true }
}

extension Ground {
    /// What a plain fill makes of the place: the sidebar's colour is the desk, any other surface is paper.
    static func of(_ fill: NSColor?) -> Ground? { fill.map { $0 === DT.sidebar || $0 === DT.desk ? .desk : .paper } }
}

extension NSView {
    var groundBelow: Ground {
        var v = superview
        while let x = v { if let g = (x as? MGrounded)?.ground { return g }; v = x.superview }
        return .paper
    }
}

// MARK: - Pieces of paper

/// How a small piece of paper looks: its colour, corners, hairline, a shadow of a hair, light along its top edge.
struct PaperSkin: Hashable {
    /// `none`: only what lies outside the shape (a row draws its own slip, and this is its edge).
    enum Fill: Hashable { case none, pop, sheet, selected, desk, press }
    enum Hair: Hashable { case none, slip, sheet, floating }
    var fill: Fill, radius: CGFloat, hair: Hair = .none, drop = false, light = false

    /// Under a selected row or tab on the desk.
    static func slip(_ radius: CGFloat) -> PaperSkin { PaperSkin(fill: .selected, radius: radius, hair: .slip, drop: true) }
    static let slipEdge = PaperSkin(fill: .none, radius: DT.Radius.control, hair: .slip, drop: true)
    /// The chosen part of a segmented choice.
    static func thumb(_ radius: CGFloat) -> PaperSkin { PaperSkin(fill: .pop, radius: radius, hair: .slip, drop: true) }

    var colour: NSColor {
        switch fill {
        case .pop, .none: return DT.pop
        case .sheet: return DT.sheet
        case .selected: return DT.selected
        case .desk: return DT.desk
        case .press: return DT.press
        }
    }
    /// How far the hairline and the small shadow reach outside.
    var out: CGFloat { drop ? 4 : hair == .none ? 0 : 1 }

    /// y goes down. Colours are resolved in the current drawing appearance.
    @MainActor func paint(in r: CGRect, _ c: CGContext, scale: CGFloat) {
        let shape = CGPath(roundedRect: r, cornerWidth: min(radius, r.height / 2, r.width / 2), cornerHeight: min(radius, r.height / 2, r.width / 2), transform: nil)
        if drop {
            c.saveGState()
            if fill == .none { c.addRect(r.insetBy(dx: -20, dy: -20)); c.addPath(shape); c.clip(using: .evenOdd) }
            // the shadow's offset and softness are in pixels, whatever the scale
            c.setShadow(offset: CGSize(width: 0, height: -1 * scale), blur: 2 * scale, color: DT.rule.cgColor)
            c.addPath(shape); c.setFillColor(colour.cgColor); c.fillPath()
            c.restoreGState()
        }
        if hair != .none {
            let w: CGFloat = HighContrast.on ? 1 : 0.5, k = min(radius, r.height / 2, r.width / 2) + w
            c.addPath(CGPath(roundedRect: r.insetBy(dx: -w, dy: -w), cornerWidth: k, cornerHeight: k, transform: nil)); c.addPath(shape)
            c.setFillColor((hair == .slip ? DT.slipHair : hair == .sheet ? DT.hair : DT.hairFloating).cgColor)
            c.fillPath(using: .evenOdd)
        }
        if fill != .none { c.addPath(shape); c.setFillColor(colour.cgColor); c.fillPath() }
        if light {
            c.saveGState()
            c.addPath(shape); c.clip()
            c.addRect(r.insetBy(dx: -2, dy: -2)); c.addPath(CGPath(roundedRect: r.offsetBy(dx: 0, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil))
            c.setFillColor(DT.edge.cgColor); c.fillPath(using: .evenOdd)
            c.restoreGState()
        }
    }

    private struct Key: Hashable { let skin: PaperSkin; let scale: CGFloat; let dark, loud: Bool }
    @MainActor private static var kept: [Key: CGImage] = [:]

    /// The skin as a small picture whose middle stretches: a layer of any size shows it without drawing anything.
    /// `contentsCenter` for it is `stretch`.
    @MainActor func picture(scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        let key = Key(skin: self, scale: scale, dark: DT.isDark(appearance), loud: HighContrast.on)
        if let i = Self.kept[key] { return i }
        var img: CGImage?
        appearance.performAsCurrentDrawingAppearance {
            let side = self.side
            img = ArtCanvas.image(CGSize(width: side, height: side), scale: scale) { c in
                paint(in: CGRect(x: out, y: out, width: side - out * 2, height: side - out * 2), c, scale: scale)
            }
        }
        Self.kept[key] = img
        return img
    }
    private var side: CGFloat { (out + radius.rounded(.up) + (drop ? 3 : 1)) * 2 + 1 }
    var stretch: CGRect { let k = side; return CGRect(x: ((k - 1) / 2) / k, y: ((k - 1) / 2) / k, width: 1 / k, height: 1 / k) }

    /// Puts the picture on a layer.
    @MainActor func dress(_ layer: CALayer, scale: CGFloat, appearance: NSAppearance) {
        layer.contentsScale = scale
        layer.contentsGravity = .resize
        layer.contentsCenter = stretch
        layer.contents = picture(scale: scale, appearance: appearance)
    }
}

/// A piece of paper that slides, resizes and fades without drawing: the slip under a selection, a tab's ground, the
/// chosen segment. Its frame is the paper plus the room its shadow needs: place it with `put(on:)`.
@MainActor final class MGround: NSView {
    var skin: PaperSkin { didSet { if skin != oldValue { needsDisplay = true } } }

    init(_ skin: PaperSkin) {
        self.skin = skin
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The frame for paper covering `r`.
    func frame(on r: NSRect) -> NSRect { r.insetBy(dx: -skin.out, dy: -skin.out) }
    func put(on r: NSRect, over seconds: TimeInterval? = nil) {
        let f = frame(on: r)
        if let seconds { MMotion.slide(self, to: f, duration: seconds) } else if frame != f { frame = f }
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { MOverlayPaint.usesLayers(window) }
    override func updateLayer() { if let layer { skin.dress(layer, scale: window?.backingScaleFactor ?? 2, appearance: effectiveAppearance) } }
    override func draw(_ dirtyRect: NSRect) { MPaperPicture.draw(in: bounds) { c, scale in self.skin.paint(in: self.bounds.insetBy(dx: self.skin.out, dy: self.skin.out), c, scale: scale) } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsDisplay = true }
    override func isAccessibilityElement() -> Bool { false }
}

/// A round piece of paper, drawn once: a button on a drawing lies on it. (`MGround`'s picture stretches in its middle, and a
/// circle has no middle to spare.)
@MainActor final class MPlate: NSView {
    private let skin: PaperSkin
    init(diameter: CGFloat) {
        skin = .thumb(diameter / 2)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    required init?(coder: NSCoder) { fatalError() }
    func put(on r: NSRect) { let f = r.insetBy(dx: -skin.out, dy: -skin.out); if frame != f { frame = f; needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { MPaperPicture.draw(in: bounds) { c, scale in self.skin.paint(in: self.bounds.insetBy(dx: self.skin.out, dy: self.skin.out), c, scale: scale) } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsDisplay = true }
    override func isAccessibilityElement() -> Bool { false }
}

/// Off-screen renders only: draws through a picture of its own, because a shadow's size is in the pixels of whatever
/// it is drawn into.
@MainActor enum MPaperPicture {
    static func draw(in r: NSRect, _ body: (CGContext, CGFloat) -> Void) {
        guard let g = NSGraphicsContext.current else { return }
        let t = g.cgContext.userSpaceToDeviceSpaceTransform, scale = max(1, max(abs(t.a), abs(t.b)).rounded())
        guard let img = ArtCanvas.image(r.size, scale: scale, { c in c.translateBy(x: -r.minX, y: -r.minY); body(c, scale) }) else { return }
        NSImage(cgImage: img, size: r.size).draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// A raised sheet of paper with its shadows, y going down.
    static func raised(_ r: CGRect, skin: PaperSkin, lift: DT.Lift, dark: Bool, _ c: CGContext, scale: CGFloat) {
        let shape = CGPath(roundedRect: r, cornerWidth: skin.radius, cornerHeight: skin.radius, transform: nil)
        for s in lift.shadows(dark: dark).reversed() {
            c.saveGState()
            // only outside the paper, as in CSS
            c.addRect(r.insetBy(dx: -400, dy: -400)); c.addPath(shape); c.clip(using: .evenOdd)
            // the shape that casts it stands far to the side, so that none of its own ink shows along the edge
            let aside: CGFloat = 4000
            c.setShadow(offset: CGSize(width: -aside * scale, height: -s.y * scale), blur: s.blur * scale, color: s.color.cgColor)
            c.addPath(CGPath(roundedRect: r.offsetBy(dx: aside, dy: 0), cornerWidth: skin.radius, cornerHeight: skin.radius, transform: nil))
            c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fillPath()
            c.restoreGState()
        }
        skin.paint(in: r, c, scale: scale)
    }
}

// MARK: - Raised paper

/// The back of anything raised: the paper with its hairline (a small stretched picture) and its two soft shadows (two
/// layers with a shadow path). The window server composes them; opening, moving or resizing one draws nothing.
@MainActor final class PaperBack: NSView {
    var lift: DT.Lift { didSet { needsDisplay = true } }
    var skin: PaperSkin { didSet { if skin != oldValue { needsDisplay = true } } }
    private let face = CALayer()

    init(lift: DT.Lift, fill: PaperSkin.Fill = .pop, radius: CGFloat) {
        self.lift = lift
        skin = PaperSkin(fill: fill, radius: radius, hair: .sheet, light: true)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.masksToBounds = false
        face.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "shadowPath": NSNull(), "shadowColor": NSNull(), "contentsScale": NSNull()]
        layer?.addSublayer(face)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override var wantsUpdateLayer: Bool { MOverlayPaint.usesLayers(window) }

    override func updateLayer() {
        guard let layer else { return }
        face.isHidden = false
        place()
        skin.dress(face, scale: window?.backingScaleFactor ?? 2, appearance: effectiveAppearance)
        let s = lift.shadows(dark: DT.isDark(effectiveAppearance)), down: CGFloat = layer.contentsAreFlipped() ? 1 : -1
        for (l, k) in [(face, s[0]), (layer, s[1])] {
            l.shadowColor = k.color.withAlphaComponent(1).cgColor
            l.shadowOpacity = Float(k.color.alphaComponent)
            // a CSS blur is twice the standard deviation, which is what a layer's radius is
            l.shadowRadius = k.blur / 2
            l.shadowOffset = CGSize(width: 0, height: k.y * down)
        }
    }

    private func place() {
        let o = skin.out, r = skin.radius
        guard bounds.width > 0, bounds.height > 0, let layer else { return }
        face.frame = bounds.insetBy(dx: -o, dy: -o)
        let k = min(r, bounds.width / 2, bounds.height / 2)
        layer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: k, cornerHeight: k, transform: nil)
        face.shadowPath = CGPath(roundedRect: CGRect(x: o, y: o, width: bounds.width, height: bounds.height), cornerWidth: k, cornerHeight: k, transform: nil)
    }
    override func layout() { super.layout(); if wantsUpdateLayer { place() } }

    /// It has its new frame already: its edges come from `old` (in the same coordinates) to where they are now, added to
    /// any glide still running, so that turning back halfway is only another call. Sideways only. Draws nothing.
    func glide(from old: NSRect, over seconds: TimeInterval, key: String) {
        guard let layer, wantsUpdateLayer else { return }
        place()
        let dx = old.minX - frame.minX, dw = old.width - frame.width
        func add(_ l: CALayer, _ path: String, _ by: CGFloat) { MMotion.shift(l, path, by: by, over: seconds, key: key) }
        add(layer, "position.x", dx + layer.anchorPoint.x * dw)
        add(layer, "bounds.size.width", dw)
        let now = CACurrentMediaTime()
        widths = widths.filter { now - $0.at < $0.run.time }
        guard abs(dw) >= 0.25 || !widths.isEmpty else { return }
        add(face, "position.x", face.anchorPoint.x * dw)
        add(face, "bounds.size.width", dw)
        var run = Travel(from: [Double(dw)], to: [0], time: seconds)
        run.soft = MMotion.soft
        widths.append((run, now))
        // a path can't be added up as the edges are: the shadow gets the sum of what still runs
        let n = max(12, Int(seconds * 120)), all = (0...n).map { i in bounds.width + CGFloat(widths.reduce(0) { $0 + $1.run.at(now - $1.at + seconds * Double(i) / Double(n))[0] }) }
        for l in [layer, face] {
            l.play("shadowPath", all.map { shape(CGRect(x: 0, y: 0, width: $0, height: bounds.height), l === face ? skin.out : 0) }, Score(over: seconds, begin: MMotion.begin))
        }
    }
    /// How much wider it was seen at each change that still runs.
    private var widths: [(run: Travel, at: CFTimeInterval)] = []
    private func shape(_ r: CGRect, _ x: CGFloat) -> CGPath {
        // never quite 0, or the path has other pieces and can't go over into the next
        let k = max(0.5, min(skin.radius, r.width / 2, r.height / 2) - 0.01)
        return CGPath(roundedRect: CGRect(x: x, y: x, width: max(1.1, r.width), height: max(1.1, r.height)), cornerWidth: k, cornerHeight: k, transform: nil)
    }
    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { needsLayout = true; if !wantsUpdateLayer { needsDisplay = true } } }

    /// The paper covers `rects` (in its superview) one after the other, corners, hairline and shadows with it, and ends where
    /// it is. Its picture stretches in the middle only, so nothing is drawn and no corner is scaled; a paper lower or
    /// narrower than its two corners has rounder ends.
    func play(_ rects: [CGRect], _ s: Score) {
        guard let layer, wantsUpdateLayer, !rects.isEmpty else { return }
        if needsLayout || needsDisplay { layoutSubtreeIfNeeded(); displayIfNeeded() }
        let o = skin.out
        layer.play(rects: rects, from: frame, s)
        layer.play("shadowPath", rects.map { shape($0, 0) }, s)
        face.play("position", rects.map { NSValue(point: CGPoint(x: $0.width / 2, y: $0.height / 2)) }, s)
        face.play("bounds", rects.map { NSValue(rect: CGRect(x: 0, y: 0, width: $0.width + o * 2, height: $0.height + o * 2)) }, s)
        face.play("shadowPath", rects.map { shape($0, o) }, s)
    }
    func stopPlaying() { layer?.stopPlaying(); face.stopPlaying() }

    override func draw(_ dirtyRect: NSRect) {
        face.isHidden = true
        let room = DT.Lift.room
        MPaperPicture.draw(in: bounds.insetBy(dx: -room, dy: -room)) { c, scale in
            MPaperPicture.raised(self.bounds, skin: self.skin, lift: self.lift, dark: DT.isDark(self.effectiveAppearance), c, scale: scale)
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsDisplay = true }
    override func isAccessibilityElement() -> Bool { false }
}

/// Raised paper to put things on: the work area, the prompt box (`.sheet`), anything that floats (`.floating`). New look
/// only. It clips nothing, so a terminal on it keeps its own fast path; keep content clear of the corners instead.
@MainActor class MPaper: NSView, MGrounded {
    var ground: Ground? { .paper }
    let back: PaperBack

    init(lift: DT.Lift = .sheet, fill: PaperSkin.Fill = .pop, radius: CGFloat = DT.Radius.sheet) {
        back = PaperBack(lift: lift, fill: fill, radius: radius)
        super.init(frame: .zero)
        wantsLayer = true
        back.autoresizingMask = [.width, .height]
        addSubview(back)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
}

#if DEBUG
extension PaperBack {
    /// Where the paper is on the screen right now, in its superview: for checks. (What moves it knows by itself: `Traveller`.)
    var shown: CGRect {
        guard let layer, let p = layer.presentation() else { return frame }
        let ap = layer.anchorPoint
        return CGRect(x: frame.minX + p.position.x - layer.position.x - ap.x * (p.bounds.width - layer.bounds.width),
                      y: frame.minY + p.position.y - layer.position.y - ap.y * (p.bounds.height - layer.bounds.height), width: p.bounds.width, height: p.bounds.height)
    }
}
#endif
