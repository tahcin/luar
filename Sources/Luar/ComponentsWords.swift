import AppKit
import CoreText

// Luar's words and quiet facts (docs/redesign/prototype/ui.css): text placed on the prototype's line heights, tags,
// pills, links, counts of changed lines, property rows, ticked bars, code, and the ghost of what will be here.
//
//   MWords("Claude is working 2m 14s", font: DT.voice(), color: DT.ink)      any text; wraps at `maxWidth`
//   MTag("Harbor")   MPill(.waiting)   MLink("localhost:5173") { … }   MChangeCount(added: 48, removed: 6)
//   MPropertyRow("Branch", value: "feat/queue")   MTickedBar(0.62)   MCodeBlock([…])

// MARK: - Text

/// Text that isn't edited: one line that ends in dots or fades, or several at `maxWidth`. A label of AppKit's own places
/// its lines differently; this one puts them where the prototype does.
@MainActor final class MWords: NSView {
    var text: String { didSet { if text != oldValue { changed() } } }
    var font: NSFont { didSet { if font != oldValue { changed() } } }
    var color: NSColor { didSet { if color != oldValue { needsDisplay = true } } }
    var align: NSTextAlignment
    /// The line's height, when it isn't its size's own.
    var line: CGFloat?
    /// Wraps at this width; nil: one line. (Asked for its size it is told the width again and again: only another one counts.)
    var maxWidth: CGFloat? { didSet { if maxWidth != oldValue { changed() } } }
    var maxLines = 0 { didSet { if maxLines != oldValue { changed() } } }
    var overflow: MDraw.Overflow = .dots
    /// Breaks so that the lines are about equally long (the sentence of an empty state).
    let balanced: Bool
    private var broken: (width: CGFloat, lines: [String])?

    init(_ text: String, font: NSFont, color: NSColor = DT.ink, align: NSTextAlignment = .left, maxWidth: CGFloat? = nil, line: CGFloat? = nil, balanced: Bool = false) {
        self.text = text; self.font = font; self.color = color; self.align = align; self.maxWidth = maxWidth; self.line = line; self.balanced = balanced
        super.init(frame: .zero)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func changed() { broken = nil; invalidateIntrinsicContentSize(); needsDisplay = true }

    override var isFlipped: Bool { true }
    private var height: CGFloat { line ?? DT.line(font.pointSize) }

    private func lines(_ width: CGFloat) -> [String] {
        if let broken, broken.width == width { return broken.lines }
        var out = Self.wrap(text, font, width)
        if balanced, out.count > 1 {
            // the narrowest width that needs no more lines
            var lo: CGFloat = 0, hi = width
            for _ in 0..<12 { let mid = (lo + hi) / 2, n = Self.wrap(text, font, mid); if n.count > out.count { lo = mid } else { hi = mid } }
            out = Self.wrap(text, font, hi)
        }
        if maxLines > 0, out.count > maxLines { out = Array(out[..<(maxLines - 1)]) + [out[(maxLines - 1)...].joined(separator: " ")] }
        broken = (width, out)
        return out
    }
    static func wrap(_ text: String, _ font: NSFont, _ width: CGFloat) -> [String] {
        let s = NSAttributedString(string: text, attributes: [.font: font]), t = CTTypesetterCreateWithAttributedString(s), ns = text as NSString
        var out: [String] = [], at = 0
        while at < s.length {
            let n = max(1, CTTypesetterSuggestLineBreak(t, at, Double(max(1, width))))
            out.append(ns.substring(with: NSRange(location: at, length: n)).trimmingCharacters(in: .whitespacesAndNewlines))
            at += n
        }
        return out.isEmpty ? [""] : out
    }

    override var intrinsicContentSize: NSSize {
        guard let maxWidth else { return NSSize(width: ceil(MType.line(text, font).width), height: height) }
        let l = lines(maxWidth)
        return NSSize(width: ceil(l.map { MType.line($0, font).width }.max() ?? 0), height: height * CGFloat(l.count))
    }
    /// Its last line as it stands: how wide it is, and where its middle is. For what stands right after it.
    var end: (wide: CGFloat, middle: CGFloat) {
        let l = maxWidth.map(lines) ?? [text], most = maxWidth ?? .infinity
        return (min(most, ceil(MType.line(l.last ?? "", font).width)), height * (CGFloat(l.count) - 0.5))
    }
    /// For a caller that lays out by hand.
    func size(within width: CGFloat) -> NSSize { maxWidth = width; return intrinsicContentSize }

    override func draw(_ dirtyRect: NSRect) {
        let l = maxWidth == nil ? [text] : lines(maxWidth!)
        for (i, s) in l.enumerated() {
            MDraw.words(s, in: NSRect(x: 0, y: CGFloat(i) * height, width: bounds.width, height: height), font: font, color: color, align: align, overflow: overflow, line: height)
        }
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { text }

    /// How things stand, said by Luar itself, in serif. Never a name.
    static func voice(_ text: String) -> MWords { MWords(text, font: DT.voice(), line: 18) }
}

/// A plain word that says what something belongs to: 12 medium, no ground.
@MainActor func MTag(_ text: String) -> MWords { MWords(text, font: DT.font(.footnote, .medium), color: DT.ink2) }

/// A state in words with its small lantern: 20 high. In the accent only when it wants you. (`MChip` draws it, so a chip
/// anywhere is this pill.)
@MainActor func MPill(_ status: MStatus, _ text: String? = nil) -> MChip { MChip(text ?? status.label, lead: .status(status)) }

// MARK: - Link

/// ui.css `ui-link`: ink with a pale line under it, darker under the pointer. `shy`: the line only shows then.
@MainActor final class MLink: MInteractiveView {
    var text: String { didSet { accessibilityText = text; invalidateIntrinsicContentSize(); needsDisplay = true } }
    let font: NSFont, shy: Bool
    /// A shy link among grey words is as grey as they are, until you point at it.
    var rest: NSColor = DT.ink { didSet { needsDisplay = true } }
    init(_ text: String, font: NSFont = DT.font(.body), shy: Bool = false, action: @escaping () -> Void) {
        self.text = text; self.font = font; self.shy = shy
        super.init(frame: .zero)
        onClick = action
        accessibilityText = text
        accessibilityRoleValue = .link
        setContentHuggingPriority(.required, for: .vertical)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(MType.line(text, font).width), height: DT.line(font.pointSize)) }
    override var focusRadius: CGFloat? { DT.Radius.tile }
    override func draw(_ dirtyRect: NSRect) {
        let l = MType.line(text, font), w = min(l.width, bounds.width), base = MType.baseline(l, top: 0, height: bounds.height)
        MDraw.words(text, in: bounds, font: font, color: ink(isPressed ? DT.ink2 : isHovered ? DT.ink : rest), overflow: .fade)
        let under: NSColor? = isHovered || isPressed ? DT.ink : shy ? nil : DT.ink4
        if let under { ink(under).setFill(); NSRect(x: 0, y: base + 3, width: w, height: 1).fill() }
    }
    override func resetCursorRects() { if !isShutAway { addCursorRect(bounds, cursor: .pointingHand) } }
}

// MARK: - Changed lines

/// "+48 −6" in the two colours of code.
@MainActor final class MChangeCount: NSView {
    var added: Int { didSet { changed() } }
    var removed: Int { didSet { changed() } }
    init(added: Int, removed: Int) {
        self.added = added; self.removed = removed
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func changed() { invalidateIntrinsicContentSize(); needsDisplay = true }
    override var isFlipped: Bool { true }
    static func parts(_ a: Int, _ r: Int) -> [(String, NSColor)] {
        [(a, "+\(MDiffStat.compact(a))", DT.add), (r, "−\(MDiffStat.compact(r))", DT.cut)].filter { $0.0 > 0 }.map { ($0.1, $0.2) }
    }
    static func width(_ a: Int, _ r: Int) -> CGFloat {
        let p = parts(a, r)
        return p.reduce(0) { $0 + ceil(MType.line($1.0, DT.tabular(.footnote)).width) } + DT.Space.s6 * CGFloat(max(0, p.count - 1))
    }
    static func paint(_ a: Int, _ r: Int, in rect: NSRect) {
        var x = rect.minX
        for (s, colour) in parts(a, r) {
            x += ceil(MDraw.words(s, in: NSRect(x: x, y: rect.minY, width: rect.maxX - x + 1, height: rect.height), font: DT.tabular(.footnote), color: colour)) + DT.Space.s6
        }
    }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.width(added, removed), height: 16) }
    override func draw(_ dirtyRect: NSRect) { Self.paint(added, removed, in: bounds) }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { "\(added) added, \(removed) removed" }
}

// MARK: - Property row

/// ui.css `ui-prop`: what it is, in grey, in a column of 112, then the fact. A row without boxes; it lights up under the
/// pointer only when a click does something. 32 high, `small` 28 (⌘K's preview).
@MainActor final class MPropertyRow: MInteractiveView {
    var name: String { didSet { needsDisplay = true; say() } }
    var value: String? { didSet { needsDisplay = true; say() } }
    /// A quiet word after the value ("Lasts").
    var note: String? { didSet { needsDisplay = true; say() } }
    var noteWants = false { didSet { needsDisplay = true } }
    var symbol: String? { didSet { needsDisplay = true } }
    /// A ring, a drawing or a count in front of the value.
    var lead: NSView? { didSet { oldValue?.removeFromSuperview(); if let lead { addSubview(lead) }; needsLayout = true; needsDisplay = true } }
    /// Right after the value: how many lines came and went.
    var after: NSView? { didSet { oldValue?.removeFromSuperview(); if let after { addSubview(after) }; needsLayout = true } }
    /// A branch or a path, in the hand of the terminal.
    var valueFont: NSFont? { didSet { needsLayout = true; needsDisplay = true } }
    let small: Bool

    init(_ name: String, value: String? = nil, note: String? = nil, lead: NSView? = nil, small: Bool = false, action: (() -> Void)? = nil) {
        self.name = name; self.value = value; self.note = note; self.small = small
        super.init(frame: .zero)
        onClick = action
        isFocusable = action != nil
        accessibilityRoleValue = action == nil ? .staticText : .button
        self.lead = lead
        if let lead { addSubview(lead) }     // an initialiser doesn't call its own observers
        say()
        setContentHuggingPriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func say() { accessibilityText = [name, value, note].compactMap { $0 }.joined(separator: ", ") }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: small ? 28 : DT.Size.field) }
    override func stateWash() -> DT.Wash? { looksPressed ? .pressed : isHovered ? .hover : nil }
    override func hoverChanged() { if !washIsLayer { super.hoverChanged() } }
    override var focusRadius: CGFloat? { DT.Radius.control }

    private var valueX: CGFloat { DT.Space.s8 + DT.Size.propertyKey }
    override func layout() {
        super.layout()
        if let after {
            let s = after.intrinsicContentSize, x = valueX + (lead.map { $0.intrinsicContentSize.width + DT.Space.s8 } ?? 0)
            let w = value.map { ceil(MType.line($0, valueFont ?? DT.font(small ? .footnote : .body)).width) + DT.Space.s8 } ?? 0
            after.frame = NSRect(x: x + w, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
        }
        guard let lead else { return }
        let s = lead.intrinsicContentSize
        lead.frame = NSRect(x: valueX, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
    }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds, f = DT.font(small ? .footnote : .body)
        if isEnabled, !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: DT.Radius.control, fill: w.color) }
        var x = DT.Space.s8
        if let symbol { MDraw.icon(symbol, size: 16, color: ink(DT.ink3), in: NSRect(x: x, y: 0, width: 16, height: r.height)); x += 16 + DT.Space.s8 }
        MDraw.words(name, in: NSRect(x: x, y: 0, width: valueX - x, height: r.height), font: f, color: ink(DT.ink3))
        x = valueX + (lead.map { $0.intrinsicContentSize.width + DT.Space.s8 } ?? 0)
        if let value { x += ceil(MDraw.words(value, in: NSRect(x: x, y: 0, width: max(0, r.width - x - DT.Space.s8), height: r.height), font: valueFont ?? f, color: ink(DT.ink), overflow: .fade)) + DT.Space.s8 }
        if let note { MDraw.words(note, in: NSRect(x: x, y: 0, width: max(0, r.width - x - DT.Space.s8), height: r.height), font: DT.font(.footnote), color: ink(noteWants ? DT.needs : DT.ink3), overflow: .fade) }
    }
}

// MARK: - Ticked bar

/// ui.css `ui-bar`: a share, in ticks: 12 high, 4 for a footnote. Of a plan it is what is used, of a
/// session's context what is left: `word` says which. A plan's goes by `UsageWarmth`. `wants`: a context that is nearly full.
@MainActor final class MTickedBar: NSView {
    var part: CGFloat { didSet { needsDisplay = true } }
    let word: String
    var wants: Bool { didSet { needsDisplay = true } }
    let ticks: Int, height: CGFloat
    init(_ part: CGFloat, word: String = "used", ticks: Int = 14, wants: Bool = false, height: CGFloat = 12) {
        self.part = part; self.word = word; self.ticks = ticks; self.wants = wants; self.height = height
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }

    static func paint(_ part: CGFloat, ticks n: Int, in r: NSRect, wants: Bool = false, ofPlan: Bool = false) {
        guard n > 0 else { return }
        let gap = DT.Space.s2, w = (r.width - gap * CGFloat(n - 1)) / CGFloat(n), on = Int((min(1, max(0, part)) * CGFloat(n)).rounded())
        let ink = ofPlan ? UsageWarmth.ink(Double(part)) : wants ? DT.needsDot : DT.ink2
        for i in 0..<n {
            (i < on ? ink : DT.press).setFill()
            NSBezierPath(roundedRect: NSRect(x: r.minX + CGFloat(i) * (w + gap), y: r.minY, width: w, height: r.height), xRadius: 1, yRadius: 1).fill()
        }
    }
    override func draw(_ dirtyRect: NSRect) { Self.paint(part, ticks: ticks, in: bounds, wants: wants, ofPlan: word == "used") }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .progressIndicator }
    override func accessibilityLabel() -> String? { "\(Int((part * 100).rounded()))% \(word)" }
}

// MARK: - Code

/// ui.css `ui-code`: mono 12 on a quiet ground, green and red only behind changed lines. Long lines wrap; the text can be
/// selected and copied.
@MainActor final class MCodeBlock: NSView {
    enum Kind { case plain, added, removed }
    var lines: [(text: String, kind: Kind)] { didSet { fill() } }
    private let text = Text()
    static let line: CGFloat = 18
    /// What it lies in: on a quiet ground of its own (⌘K's preview) it is the paper above it.
    var ground = DT.sheet2 { didSet { needsDisplay = true } }
    /// Off where clicking it must not take the keyboard.
    var canSelect = true { didSet { text.isSelectable = canSelect } }
    /// Off for a command to be read: it goes on in the next line after a word.
    var breaksWords = true { didSet { fill() } }

    init(_ lines: [(text: String, kind: Kind)]) {
        self.lines = lines
        super.init(frame: .zero)
        addSubview(text)
        fill()
        setContentHuggingPriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func fill() {
        let f = DT.font(.mono), p = NSMutableParagraphStyle()
        p.minimumLineHeight = Self.line; p.maximumLineHeight = Self.line; p.lineBreakMode = breaksWords ? .byCharWrapping : .byWordWrapping
        let out = NSMutableAttributedString()
        for (i, l) in lines.enumerated() {
            out.append(NSAttributedString(string: l.text + (i == lines.count - 1 ? "" : "\n"),
                                          attributes: [.font: f, .foregroundColor: l.kind == .plain ? DT.ink2 : DT.ink, .paragraphStyle: p, .baselineOffset: Self.lift(f), Text.kind: l.kind == .added ? 1 : l.kind == .removed ? 2 : 0]))
        }
        text.textStorage?.setAttributedString(out)
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }
    /// A paragraph of fixed line height keeps its words at the bottom; the prototype centres them.
    static func lift(_ f: NSFont, _ line: CGFloat = line) -> CGFloat {
        let up = MType.rise(f), down = MType.fall(f)
        return max(0, line - (line - up - down) / 2 - up + f.descender)
    }
    override var intrinsicContentSize: NSSize {
        let w = lines.map { ceil(MType.line($0.text, DT.font(.mono)).width) }.max() ?? 0
        return NSSize(width: w + DT.Space.s24, height: height(within: bounds.width > 0 ? bounds.width : w + DT.Space.s24))
    }
    func height(within width: CGFloat) -> CGFloat {
        if !breaksWords, let s = text.textStorage {
            return ceil(s.boundingRect(with: NSSize(width: width - DT.Space.s24, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height / Self.line - 0.1) * Self.line + DT.Space.s16
        }
        let one = MType.line("0", DT.font(.mono)).width, fit = max(1, Int((width - DT.Space.s24 + 0.5) / one))
        return lines.reduce(0) { $0 + CGFloat(max(1, Int(ceil(Double($1.text.count) / Double(fit))))) } * Self.line + DT.Space.s16
    }
    override func setFrameSize(_ s: NSSize) { let new = s.width != frame.width; super.setFrameSize(s); if new { invalidateIntrinsicContentSize() } }
    override func layout() { super.layout(); text.frame = NSRect(x: 0, y: DT.Space.s8, width: bounds.width, height: max(0, bounds.height - DT.Space.s16)) }
    override func draw(_ dirtyRect: NSRect) { MDraw.shape(bounds, radius: DT.Radius.control, fill: ground); MDraw.outline(bounds, radius: DT.Radius.control) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; text.needsDisplay = true }

    private final class Text: NSTextView {
        static let kind = NSAttributedString.Key("luar.code.kind")
        convenience init() {
            let s = NSTextStorage(), l = NSLayoutManager(), c = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
            s.addLayoutManager(l); l.addTextContainer(c)
            c.widthTracksTextView = true; c.lineFragmentPadding = DT.Space.s12
            self.init(frame: .zero, textContainer: c)
            isEditable = false; isSelectable = true; drawsBackground = false; textContainerInset = .zero; focusRingType = .none
            isVerticallyResizable = false
            selectedTextAttributes = [.backgroundColor: DT.press]
            owned = s
        }
        // A click that selects nothing gives the keyboard back to the terminal.
        override func mouseDown(with event: NSEvent) { super.mouseDown(with: event); if selectedRange().length == 0 { MFocus.backToTerminal(from: self) } }
        private var owned: NSTextStorage?
        // the grounds of changed lines, edge to edge
        override func draw(_ dirtyRect: NSRect) {
            if let l = layoutManager, let s = textStorage {
                s.enumerateAttribute(Text.kind, in: NSRange(location: 0, length: s.length)) { v, range, _ in
                    guard let k = v as? Int, k > 0 else { return }
                    (k == 1 ? DT.addSoft : DT.cutSoft).setFill()
                    l.enumerateLineFragments(forGlyphRange: l.glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { r, _, _, _, _ in
                        NSRect(x: 0, y: r.minY, width: self.bounds.width, height: r.height).fill()
                    }
                }
            }
            super.draw(dirtyRect)
        }
    }
}
