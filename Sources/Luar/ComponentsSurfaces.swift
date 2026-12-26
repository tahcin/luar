import AppKit

// Card, divider, progress bar, empty state and the logo (house rules: Components.swift).

// MARK: - Progress bar

/// A 4 pt pill bar (usage, breakdowns). `.usage` colours by severity: ink under 60%, amber to 85%, red
/// above; `.color` is for per-account or per-project breakdowns.
final class MProgressBar: NSView {
    enum Tone { case usage, accent, color(NSColor) }

    private var isPlan: Bool { if case .usage = tone { return true }; return false }
    var value: Double { didSet { needsDisplay = true } }
    var tone: Tone { didSet { needsDisplay = true } }

    init(_ value: Double, tone: Tone = .usage) {
        self.value = value
        self.tone = tone
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: DT.Size.progress) }

    static func severityColor(_ v: Double) -> NSColor {
        v >= 0.85 ? DT.danger : v >= 0.6 ? DT.working : DT.textSecondary
    }

    override func draw(_ dirtyRect: NSRect) {
        // On paper: ticks, a plan's warmer as it fills. MTickedBar's, and it says how much is used, as everywhere.
        if Look.paper {
            MTickedBar.paint(value, ticks: max(8, Int(bounds.width / 12)), in: NSRect(x: 0, y: (bounds.height - DT.Size.progress) / 2, width: bounds.width, height: DT.Size.progress), ofPlan: isPlan)
            return
        }
        let h = DT.Size.progress
        let track = NSRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
        MDraw.shape(track, radius: DT.Radius.pill(h), fill: DT.wash)
        let v = max(0, min(1, value))
        guard v > 0 else { return }
        let fill = NSRect(x: 0, y: track.minY, width: max(h, track.width * CGFloat(v)), height: h)
        let c: NSColor
        switch tone {
        case .usage: c = Self.severityColor(v)
        case .accent: c = DT.accent
        case .color(let col): c = col
        }
        MDraw.shape(fill, radius: DT.Radius.pill(h), fill: c)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .progressIndicator }
    override func accessibilityValue() -> Any? { Int((value * 100).rounded()) }
}

// MARK: - Card and divider

/// The flat surface: 12 pt corners, a fill (bg-000 by default) and a hairline. Children are added by
/// the caller; content padding is 16 (DT.Space.s16) by convention, 12 in the side panel.
class MCard: NSView, MGrounded {
    var ground: Ground? { .of(fill) }
    var fill: NSColor { didSet { needsDisplay = true } }
    var border: NSColor? { didSet { needsDisplay = true } }

    init(fill: NSColor = DT.panel, border: NSColor? = DT.line) {
        self.fill = fill
        self.border = border
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    // On screen a plain card is layer properties (MSurface); subclasses that draw more keep draw(_:).
    override var wantsUpdateLayer: Bool { MSurface.usesLayer(self, base: MCard.self) }
    /// On paper: a card is a shade of paper without an outline (Increase Contrast brings one back). A border that means
    /// something, like the chosen account's, stays.
    private var edge: NSColor? {
        guard Look.paper, let border, border === DT.line || border === DT.line2 else { return border }
        return HighContrast.on ? DT.outline : nil
    }
    override func updateLayer() {
        MSurface.paint(self, fill: fill, border: edge, borderWidth: DT.Space.hairline, radius: DT.Radius.card)
    }
    override func draw(_ dirtyRect: NSRect) { MDraw.shape(bounds, radius: DT.Radius.card, fill: fill, stroke: edge) }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); needsDisplay = true }
}

/// Big flat surfaces (MCard, BoxView, the terminal pane's card) paint as layer properties on screen:
/// background colour, corner radius and a hairline border, composited by the GPU with no backing store
/// to rasterise (r2 speed: a 732×845 pane card cost ~5 ms per draw in the CA commit). Off-screen renders
/// (`cacheDisplay`, see MOverlayPaint) still use draw(_:), and so does any subclass that overrides
/// draw(_:) to add content of its own.
@MainActor
enum MSurface {
    private static var plainClasses: [ObjectIdentifier: Bool] = [:]

    /// On screen, and `view`'s class draws nothing beyond `base`'s draw(_:).
    static func usesLayer(_ view: NSView, base: AnyClass) -> Bool {
        guard MOverlayPaint.usesLayers(view.window) else { return false }
        let cls: AnyClass = type(of: view)
        let id = ObjectIdentifier(cls)
        if let plain = plainClasses[id] { return plain }
        let sel = #selector(NSView.draw(_:))
        let plain = class_getMethodImplementation(cls, sel) == class_getMethodImplementation(base, sel)
        plainClasses[id] = plain
        return plain
    }

    /// The draw(_:) look of MDraw.shape as layer properties (the stroke sits inside the bounds, as a layer border does).
    static func paint(_ view: NSView, fill: NSColor?, border: NSColor? = nil, borderWidth: CGFloat = DT.Space.hairline, radius: CGFloat = .zero) {
        guard let layer = view.layer else { return }
        layer.contents = nil
        layer.backgroundColor = fill.map { MOverlayPaint.cg($0, for: view) }
        layer.cornerRadius = radius
        layer.cornerCurve = .circular
        layer.borderWidth = border == nil ? 0 : borderWidth
        layer.borderColor = border.map { MOverlayPaint.cg($0, for: view) }
    }
}

/// A 1 pt hairline, horizontal unless `vertical`.
final class MDivider: NSView {
    let vertical: Bool
    /// Inset at both ends of the line (a form card's separators stop at its rows' content edges).
    let inset: CGFloat
    /// Takes its place without drawing (paper's form rows).
    var isBlank = false { didSet { needsDisplay = true } }
    init(vertical: Bool = false, inset: CGFloat = .zero) {
        self.vertical = vertical
        self.inset = inset
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: vertical ? .horizontal : .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize {
        vertical ? NSSize(width: DT.Space.hairline, height: NSView.noIntrinsicMetric) : NSSize(width: NSView.noIntrinsicMetric, height: DT.Space.hairline)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard !isBlank else { return }
        DT.line.setFill()
        (vertical ? bounds.insetBy(dx: 0, dy: inset) : bounds.insetBy(dx: inset, dy: 0)).fill()
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

// MARK: - Empty state

/// What a panel shows with nothing in it: a quiet symbol, a headline, one sentence, at most one button.
final class MEmptyState: NSView {
    override init(frame: NSRect) { super.init(frame: frame) }

    /// On paper: the drawing named by `art`, else the one about the symbol's thing.
    init(symbol: String, art: MEmptyArt? = nil, title: String, message: String, action: (title: String, handler: () -> Void)? = nil) {
        super.init(frame: .zero)
        if Look.paper { build((art ?? MEmptyArt.of(symbol: symbol)).view(), title, message, action.map { MButton($0.title, action: $0.handler) }); return }
        let icon = NSImageView()
        icon.image = DT.Icon.image(symbol, DT.Icon.hero, label: nil)
        icon.contentTintColor = DT.muted
        let t = NSTextField(labelWithString: title)
        t.font = DT.font(.headline, .medium)
        t.textColor = DT.text
        t.alignment = .center
        let m = NSTextField(wrappingLabelWithString: message)
        m.font = DT.font(.body)
        m.textColor = DT.muted
        m.alignment = .center
        m.preferredMaxLayoutWidth = 280
        var views: [NSView] = [icon, t, m]
        if let action { views.append(MButton(action.title, style: .secondary, action: action.handler)) }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = DT.Space.s4
        stack.setCustomSpacing(DT.Space.s12, after: icon)
        stack.setCustomSpacing(DT.Space.s16, after: m)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: DT.Space.s16),
            m.widthAnchor.constraint(lessThanOrEqualToConstant: 280),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Luar's

    private var stack: NSStackView?, art: NSView?, words: MWords?, top: NSLayoutConstraint?
    private var usual: CGFloat = 0
    /// Another sentence under the same drawing.
    func say(_ message: String) { words?.text = message }

    /// Where the drawing begins: as if every state had two lines and no button, in the middle of the panel (`PanelRoom`), read
    /// from its real size at every layout. So it stands in the same place whatever is under it, and going from page to page only
    /// the drawing changes. What doesn't fit that way moves up.
    static func top(in v: NSView, height: CGFloat, usual: CGFloat) -> CGFloat {
        max(DT.Space.s8, min(PanelRoom.middle(in: v) - usual / 2, v.bounds.height - height - DT.Space.s16)).rounded()
    }
    override var isFlipped: Bool { true }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); needsLayout = true }
    override func setFrameOrigin(_ p: NSPoint) { if p != frame.origin { needsLayout = true }; super.setFrameOrigin(p) }

    override func layout() {
        if let stack, let top, bounds.height > 0 {
            var high = stack.fittingSize.height
            if let art {
                if art.isHidden { high += art.intrinsicContentSize.height + DT.Space.s4 + DT.Space.s16 }
                // The drawing goes first when it is tight.
                let tight = high + DT.Space.s16 > bounds.height
                if art.isHidden != tight { art.isHidden = tight; high = stack.fittingSize.height }
            }
            let y = Self.top(in: self, height: high, usual: art?.isHidden == false ? usual : high)
            if top.constant != y { top.constant = y }
        }
        super.layout()
    }
}

/// What stands above an empty state's words: one of the drawings (art.js), all of one size.
@MainActor enum MEmptyArt {
    case scene(String), icon(String), none

    static let width: CGFloat = 200

    func view() -> NSView? {
        switch self {
        case .scene(let n): return ArtScene(n, width: Self.width)
        case .icon(let s):
            let v = NSImageView()
            v.image = DT.Icon.image(s, DT.Icon.hero)
            v.contentTintColor = DT.ink3
            return v
        case .none: return nil
        }
    }

    /// For screens that still name an SF Symbol: the drawing about the same thing.
    static func of(symbol: String) -> MEmptyArt {
        switch symbol {
        case "terminal", "text.bubble", "eye": return .scene("no-sessions")
        case "checkmark.circle": return .scene("nothing-changed")
        case "sparkles": return .scene("clean-sheet")
        case "arrow.triangle.branch": return .scene("no-history")
        case "arrow.triangle.pull": return .scene("not-shared")
        case "checklist": return .scene("no-tasks")
        case "gauge.with.dots.needle.33percent", "person.crop.circle.badge.plus": return .scene("no-accounts")
        case "person.crop.circle.badge.exclamationmark": return .scene("signed-out")
        case "folder": return .scene("no-projects")
        case "folder.badge.questionmark", "questionmark.folder": return .scene("gone")
        case "magnifyingglass": return .scene("nothing-found")
        case "wrench.and.screwdriver": return .scene("missing-tool")
        case "network.slash": return .scene("only-here")
        case "exclamationmark.triangle": return .scene("something-broke")
        case "hourglass": return .scene("waiting")
        default: return .icon(symbol)
        }
    }
}

extension MEmptyState {
    /// ui.css `ui-empty`: the drawing, a line in 15 semibold, one sentence, at most one button, and a quiet one under it.
    convenience init(art: MEmptyArt, title: String, message: String, button: MButton? = nil, more: MButton? = nil) {
        self.init(frame: .zero)
        build(art.view(), title, message, button, more)
    }

    fileprivate func build(_ art: NSView?, _ title: String, _ message: String, _ button: MButton?, _ more: MButton? = nil) {
        let t = MWords(title, font: DT.font(.headline, .semibold), color: DT.ink, align: .center)
        let m = MWords(message, font: DT.font(.body), color: DT.ink3, align: .center, balanced: true)
        m.maxWidth = 300
        let views = [art, t, m, button, more].compactMap { $0 }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = DT.Space.s4
        if let art { stack.setCustomSpacing(DT.Space.s4 + DT.Space.s16, after: art) }
        if button != nil { stack.setCustomSpacing(DT.Space.s4 + DT.Space.s12, after: m) }
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let top = stack.topAnchor.constraint(equalTo: topAnchor)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            top,
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: DT.Space.s16),
        ])
        self.stack = stack; self.art = art; self.top = top; words = m
        if let art { usual = Self.usual(art.intrinsicContentSize.height, title: t) }
    }
    /// The drawing, the title and two lines.
    static func usual(_ art: CGFloat, title: MWords) -> CGFloat {
        art + DT.Space.s4 + DT.Space.s16 + title.intrinsicContentSize.height + DT.Space.s4 + DT.line(DT.font(.body).pointSize) * 2
    }
}

// MARK: - Logo

/// The old look's tile: a clay square with the mascot's silhouette and two eyes. Brand art, so its corner
/// follows its own proportions (5/18 of the side), not the radius scale. One copy for the whole app.
final class MLogo: NSView {
    let side: CGFloat
    init(size: CGFloat = DT.Size.avatarLarge) {
        side = size
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: side, height: side) }
    override var isFlipped: Bool { true }

    static func draw(in bounds: NSRect) {
        // Luar's mark is its lantern, lit.
        if Look.paper { MMark.paint(.lantern(.working), in: bounds, size: bounds.width); return }
        let k = bounds.width / 18
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: bounds.minX + x * k, y: bounds.minY + y * k) }
        DT.accent.setFill()
        MDraw.rounded(bounds, 5 * k).fill()
        let body = NSBezierPath()
        body.move(to: p(4.5, 11))
        body.curve(to: p(9.1, 5.4), controlPoint1: p(4.5, 7.6), controlPoint2: p(6.5, 5.4))
        body.curve(to: p(13.5, 10.6), controlPoint1: p(11.7, 5.4), controlPoint2: p(13.5, 7.6))
        body.curve(to: p(9.0, 14.0), controlPoint1: p(13.5, 12.8), controlPoint2: p(11.6, 14.0))
        body.curve(to: p(4.5, 11), controlPoint1: p(6.4, 14.0), controlPoint2: p(4.5, 13.1))
        body.close()
        DT.onColor.setFill()
        body.fill()
        DT.accent.setFill()
        for x in [7.6, 10.6] as [CGFloat] {
            NSBezierPath(ovalIn: NSRect(x: bounds.minX + (x - 0.8) * k, y: bounds.minY + (9.4 - 0.8) * k, width: 1.6 * k, height: 1.6 * k)).fill()
        }
    }

    override func draw(_ dirtyRect: NSRect) { Self.draw(in: bounds) }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { AppName.shown }
}
