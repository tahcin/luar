import AppKit

// The plainest parts, used on every screen (from MainWindow.swift): a flat fill, a label, pinning to edges.

// MARK: - Small drawn pieces
//
// Everything paints in draw(_:) with dynamic colours rather than layer properties: cacheDisplay (the
// screenshot path) only sees drawRect content, and layer-backed draw(_:) never animates implicitly.

/// A flat fill with optional edge hairlines: window and pane backgrounds. Anything with corners is an
/// MCard (DESIGN.md §3); BoxView no longer takes a radius.
class BoxView: NSView, MGrounded {
    var ground: Ground? { .of(fill) }
    struct Edges: OptionSet {
        let rawValue: Int
        static let top = Edges(rawValue: 1), bottom = Edges(rawValue: 2), right = Edges(rawValue: 4)
    }

    var fill: NSColor? { didSet { needsDisplay = true } }
    private let border: NSColor?
    private let edges: Edges

    init(fill: NSColor?, border: NSColor? = nil, edges: Edges = []) {
        self.fill = fill
        self.border = border
        self.edges = edges
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // On screen a plain fill is the layer's background colour (MSurface): window-sized backgrounds never
    // rasterise a backing store, including on every frame of a live resize.
    override var wantsUpdateLayer: Bool { edges.isEmpty && MSurface.usesLayer(self, base: BoxView.self) }
    override func updateLayer() {
        MSurface.paint(self, fill: fill)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if let fill { fill.setFill(); bounds.fill() }
        guard !edges.isEmpty else { return }
        (border ?? DT.line).setFill()
        let h = DT.Space.hairline
        if edges.contains(.top) { NSRect(x: 0, y: 0, width: bounds.width, height: h).fill() }
        if edges.contains(.bottom) { NSRect(x: 0, y: bounds.height - h, width: bounds.width, height: h).fill() }
        if edges.contains(.right) { NSRect(x: bounds.width - h, y: 0, width: h, height: bounds.height).fill() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// MARK: - Helpers

func label(_ text: String, _ font: NSFont, _ color: NSColor) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = font
    l.textColor = color
    l.lineBreakMode = .byTruncatingTail
    l.maximumNumberOfLines = 1
    return l
}

/// Pins `child` to `parent`'s edges. `bottomFixed: false` lets the child size its own height.
func pin(_ child: NSView, in parent: NSView, insets: NSEdgeInsets = NSEdgeInsets(), bottomFixed: Bool = true) {
    child.translatesAutoresizingMaskIntoConstraints = false
    parent.addSubview(child)
    var constraints = [
        child.topAnchor.constraint(equalTo: parent.topAnchor, constant: insets.top),
        child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: insets.left),
        child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -insets.right),
    ]
    let bottom = child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -insets.bottom)
    if !bottomFixed { bottom.priority = .defaultLow }
    constraints.append(bottom)
    NSLayoutConstraint.activate(constraints)
}

extension Fmt {
    /// "now", "12m", "1h 5m", "14h": the age column in the sidebar.
    static func age(since date: Date) -> String {
        let m = max(0, Int(-date.timeIntervalSinceNow / 60))
        if m < 1 { return "now" }
        if m < 60 { return "\(m)m" }
        let h = m / 60, r = m % 60
        return r == 0 || h >= 10 ? "\(h)h" : "\(h)h \(r)m"
    }
}
