import AppKit

// The parts a pass is made of (docs/redesign/HANDOVER.md, "Accounts: the passes"; sheets.css `.sh-pass`). A pass is paper
// cut like an old travel pass: both shoulders clipped, the foot barely rounded. It lies in a tray of desk paper.
//
//   PassPaper()                                   the cut paper with its shadow; `glide` to another width draws nothing
//   DownWords("Studio", font: …)                  words down the length of a slip
//   CrestChoice("plum", …)                        one of the ten crests to choose from
//   PassName(…)                                   the name on the stub, edited where it stands
//   PassFact("Plan", "Max 5x", button: …)         a fact on the back, with what can be done about it at its end

@MainActor final class PassPaper: NSView {
    static let shoulder: CGFloat = 18, foot: CGFloat = 4
    /// What the passes lie on: the only sheet that is desk and not paper. In the dark the desk would be a hole.
    static let tray = NSColor(name: nil) { DT.isDark($0) ? PaperTable.dark.sheet : PaperTable.light.desk }

    /// `drop` has the soft shadow, `face` the hairline of one.
    private let drop = CAShapeLayer(), face = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.masksToBounds = false
        for l in [drop, face] {
            l.actions = ["path": NSNull(), "shadowPath": NSNull(), "position": NSNull(), "bounds": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "shadowColor": NSNull(), "contentsScale": NSNull()]
            layer?.addSublayer(l)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override var wantsUpdateLayer: Bool { MOverlayPaint.usesLayers(window) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    /// y goes down. Always the same eight corners, so that one shape can go over into another.
    static func cut(_ r: CGRect) -> CGPath {
        let s = min(shoulder, max(0, r.width / 2 - 1)), f = min(foot, r.width / 2), k = f * 0.3
        let p = CGMutablePath()
        p.addLines(between: [CGPoint(x: r.minX + s, y: r.minY), CGPoint(x: r.maxX - s, y: r.minY), CGPoint(x: r.maxX, y: r.minY + s), CGPoint(x: r.maxX, y: r.maxY - f),
                             CGPoint(x: r.maxX - k, y: r.maxY - k), CGPoint(x: r.maxX - f, y: r.maxY), CGPoint(x: r.minX + f, y: r.maxY), CGPoint(x: r.minX + k, y: r.maxY - k),
                             CGPoint(x: r.minX, y: r.maxY - f), CGPoint(x: r.minX, y: r.minY + s)])
        p.closeSubpath()
        return p
    }

    override func updateLayer() {
        guard let layer else { return }
        place()
        let dark = DT.isDark(effectiveAppearance), t = dark ? PaperTable.dark : .light, down: CGFloat = layer.contentsAreFlipped() ? 1 : -1
        for l in [drop, face] {
            l.contentsScale = window?.backingScaleFactor ?? 2
            l.fillColor = t.pop.cgColor
        }
        // CSS: drop-shadow(0 0 .5px ink-4) and drop-shadow(0 2px 5px scrim)
        drop.shadowColor = t.scrim.withAlphaComponent(1).cgColor; drop.shadowOpacity = Float(t.scrim.alphaComponent); drop.shadowRadius = 2.5; drop.shadowOffset = CGSize(width: 0, height: 2 * down)
        face.shadowColor = t.ink4.cgColor; face.shadowOpacity = 1; face.shadowRadius = 0.5; face.shadowOffset = .zero
        face.strokeColor = HighContrast.on ? t.ink3.cgColor : nil
        face.lineWidth = 1
    }
    private func place() {
        let p = Self.cut(bounds)
        for l in [drop, face] { l.frame = bounds; l.path = p; l.shadowPath = p }
    }
    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { needsDisplay = true } }

    /// The paper covers `rects` (in its own coordinates) one after the other and ends where it is.
    func glide(_ rects: [CGRect], _ s: Score) {
        place()
        let paths = rects.map(Self.cut)
        for l in [drop, face] { l.play("path", paths, s); l.play("shadowPath", paths, s) }
    }
    func stop() { for l in [drop, face] { l.stopPlaying() } }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.addPath(Self.cut(bounds)); c.setFillColor(DT.pop.cgColor); c.fillPath()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsDisplay = true }
}

/// One line that runs down, its feet to the left, like the title on a book's back. As wide as its line is high.
@MainActor final class DownWords: NSView {
    var text: String { didSet { if text != oldValue { needsDisplay = true } } }
    var color: NSColor { didSet { needsDisplay = true } }
    let font: NSFont, line: CGFloat
    init(_ text: String, font: NSFont, color: NSColor = DT.ink) {
        self.text = text; self.font = font; self.color = color; line = DT.line(font.pointSize)
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    var length: CGFloat { ceil(MType.line(text, font).width) }
    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.saveGState()
        c.translateBy(x: bounds.width, y: 0)
        c.rotate(by: .pi / 2)
        MDraw.words(text, in: NSRect(x: 0, y: 0, width: bounds.height, height: bounds.width), font: font, color: color, overflow: .fade, line: line)
        c.restoreGState()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
}

/// One of the crests on the back of a pass: 40 round, the chosen one cut out of ink, one that somebody else has only a trace.
@MainActor final class CrestChoice: MInteractiveView {
    let crest: String
    private let picture: CrestView

    init(_ crest: String, chosen: Bool, takenBy: String?, action: @escaping () -> Void) {
        self.crest = crest
        picture = CrestView(crest, size: 32, tint: chosen ? DT.pop : DT.ink)
        super.init(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        addSubview(picture)
        onClick = action
        isSelected = chosen
        isEnabled = takenBy == nil || chosen
        picture.alphaValue = isEnabled ? 1 : 0.22
        accessibilityRoleValue = .radioButton
        accessibilityText = Crest.word(crest)
        toolTip = Crest.word(crest)
        if let takenBy, !chosen { disabledReason = "\(Crest.word(crest)), used by \(takenBy)" }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); picture.frame = NSRect(x: bounds.midX - 16, y: bounds.midY - 16, width: 32, height: 32) }
    override var washRadius: CGFloat { 20 }
    override func stateWash() -> DT.Wash? { isSelected ? nil : looksPressed ? .pressed : isHovered ? .hover : nil }
    override func draw(_ dirtyRect: NSRect) {
        guard isSelected else { return }
        DT.ink.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
    // the group has one place in the Tab order: the chosen one
    override var acceptsFirstResponder: Bool { super.acceptsFirstResponder && isSelected }
    override func accessibilityValue() -> Any? { isSelected }
    override func accessibilityHelp() -> String? { isEnabled ? nil : disabledReason }
}

/// A colour of one's own on the back of a pass, while that setting is on.
@MainActor final class OwnChoice: MInteractiveView {
    let own: String
    init(_ own: String, chosen: Bool, action: @escaping () -> Void) {
        self.own = own
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        onClick = action
        isSelected = chosen
        accessibilityRoleValue = .radioButton
        accessibilityText = own.capitalized
        toolTip = own.capitalized
    }
    required init?(coder: NSCoder) { fatalError() }
    override var washRadius: CGFloat { 12 }
    override func stateWash() -> DT.Wash? { looksPressed ? .pressed : isHovered ? .hover : nil }
    override func draw(_ dirtyRect: NSRect) {
        DT.own(own).setFill()
        NSBezierPath(ovalIn: NSRect(x: bounds.midX - 6, y: bounds.midY - 6, width: 12, height: 12)).fill()
        guard isSelected else { return }
        DT.ink.setStroke()
        let p = NSBezierPath(ovalIn: NSRect(x: bounds.midX - 9, y: bounds.midY - 9, width: 18, height: 18))
        p.lineWidth = 1.5
        p.stroke()
    }
    override var acceptsFirstResponder: Bool { super.acceptsFirstResponder && isSelected }
    override func accessibilityValue() -> Any? { isSelected }
}

/// The name on the stub: serif, 34, and 28 for a long one. A quiet ground under the pointer says that it can be changed.
@MainActor final class PassName: NSView, NSTextFieldDelegate, MHoverAware {
    static let most = 24
    let field: NSTextField = MInkField()
    /// Told when it is left with other words in it, or with Return.
    var onKeep: ((String) -> Void)?
    var onChange: ((String) -> Void)?
    /// Return, and Escape, after the words are kept or put back.
    var onDone: (() -> Void)?
    private(set) var kept: String
    private let hint: String
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }

    init(_ name: String, hint: String = "") {
        kept = name; self.hint = hint
        super.init(frame: .zero)
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.contentType = .URL     // keeps AppKit's AutoFill off it (see MTextField)
        field.textColor = DT.ink
        field.cell?.isScrollable = true; field.cell?.wraps = false
        field.lineBreakMode = .byTruncatingTail
        field.delegate = self
        field.stringValue = name
        field.setAccessibilityLabel("Name")
        addSubview(field)
        dress()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    var isEditing: Bool { field.currentEditor() != nil }
    /// New words from elsewhere; not while somebody is writing here.
    func show(_ name: String) {
        guard name != kept || !isEditing && field.stringValue != name else { return }
        kept = name
        if !isEditing { field.stringValue = name; dress() }
    }
    func edit() { window?.makeFirstResponder(field); field.currentEditor()?.selectAll(nil) }
    /// Escape: as it was.
    func putBack() { field.abortEditing(); field.stringValue = kept; dress(); needsDisplay = true }

    private func dress() {
        let f = field.stringValue.count > 11 ? DT.verdict() : DT.display()
        guard field.font != f else { return }
        field.font = f
        if !hint.isEmpty { field.placeholderAttributedString = NSAttributedString(string: hint, attributes: [.font: f, .foregroundColor: DT.ink3]) }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        // the field keeps 2 pt at each side
        let h = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: DT.Space.s8 - 2, y: ((bounds.height - h) / 2).rounded(), width: max(0, bounds.width - DT.Space.s16 + 4), height: h)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard hovered || isEditing else { return }
        MDraw.shape(bounds, radius: DT.Radius.control, fill: isEditing ? DT.press : DT.hoverInk)
    }

    func controlTextDidBeginEditing(_ obj: Notification) { needsDisplay = true }
    func controlTextDidChange(_ obj: Notification) {
        if let e = field.currentEditor() as? NSTextView, !e.hasMarkedText(), field.stringValue.count > Self.most { field.stringValue = String(field.stringValue.prefix(Self.most)) }
        dress()
        onChange?(field.stringValue)
    }
    func controlTextDidEndEditing(_ obj: Notification) { keep(); needsDisplay = true }
    private func keep() {
        let new = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if new.isEmpty, hint.isEmpty { field.stringValue = kept; dress(); return }
        guard new != kept else { return }
        kept = new
        onKeep?(new)
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)): keep(); onDone?(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            // A new pass has no older name to go back to: Escape only leaves the field.
            if hint.isEmpty { putBack() } else { keep() }
            onDone?(); return true
        default: return false
        }
    }
    override func mouseDown(with event: NSEvent) { if !isEditing { edit() } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { hovered = p != nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// ui.css `ui-prop` on the back of a pass: what it is, the fact, and a quiet button at the end.
@MainActor final class PassFact: NSView {
    static let height: CGFloat = 32
    private let key: MWords, value: NSView
    let button: MButton?

    init(_ name: String, _ words: String, mono: Bool = false, wants: Bool = false, button: MButton? = nil) {
        key = MWords(name, font: DT.font(.body), color: DT.ink3)
        let v = MWords(words, font: mono ? DT.font(.mono) : DT.font(.body), color: wants ? DT.needs : DT.ink)
        v.overflow = mono ? .front : .fade
        value = v
        self.button = button
        super.init(frame: .zero)
        [key, value, button].compactMap { $0 }.forEach(addSubview)
        button?.inRow = true
    }
    init(_ name: String, view: NSView) {
        key = MWords(name, font: DT.font(.body), color: DT.ink3)
        value = view
        button = nil
        super.init(frame: .zero)
        addSubview(key); addSubview(view)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let h = bounds.height, x = DT.Space.s8 + DT.Size.propertyKey
        key.frame = NSRect(x: DT.Space.s8, y: ((h - 18) / 2).rounded(), width: DT.Size.propertyKey, height: 18)
        var end = bounds.width - DT.Space.s8
        if let button {
            let s = button.intrinsicContentSize
            button.frame = NSRect(x: bounds.width - s.width, y: ((h - s.height) / 2).rounded(), width: s.width, height: s.height)
            end = button.frame.minX - DT.Space.s8
        }
        let vh = value is MWords ? value.intrinsicContentSize.height : value.frame.height
        value.frame = NSRect(x: x, y: ((h - vh) / 2).rounded(), width: max(0, end - x), height: vh)
    }
}
