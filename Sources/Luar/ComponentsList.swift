import AppKit

// List pieces shared by the Files and Diff pages: the git status badge, the diff-size stat, and the table
// row and cell that hand table selection to an MRow.

/// The git status letter ("M", "A", "D", "R", "U", "?"): one badge for the Files tree, the Diff list and
/// anywhere else a file's git state shows. Key-cap shaped (16 pt, 4 pt corners: DESIGN §1, letter badges),
/// monoCaption semibold in the kind's colour on its wash. Integrator: belongs in Components.swift.
final class MGitBadge: NSView {
    var kind: Git.Kind? { didSet { if kind != oldValue { needsDisplay = true } } }

    init(_ kind: Git.Kind? = nil) {
        self.kind = kind
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: DT.Size.counter, height: DT.Size.counter) }

    /// On paper: the letter alone, in ink, green or red only for what was added or removed.
    static func draw(_ kind: Git.Kind, in r: NSRect) {
        if Look.paper {
            let colour: NSColor
            switch kind {
            case .added, .untracked: colour = DT.add
            case .deleted, .conflicted: colour = DT.cut
            default: colour = DT.ink3
            }
            MDraw.words(kind.letter, in: r, font: DT.font(.monoCaption, .medium), color: colour, align: .center)
            return
        }
        MDraw.shape(r, radius: DT.Radius.small, fill: kind.wash)
        MDraw.text(kind.letter, in: r, font: DT.font(.monoCaption, .semibold), color: kind.color, align: .center)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let kind else { return }
        let s = DT.Size.counter
        Self.draw(kind, in: NSRect(x: (bounds.width - s) / 2, y: ((bounds.height - s) / 2).rounded(), width: s, height: s))
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { kind != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { kind?.label }
}

/// A file's diff size: "+12 −3" (monoCaption, ok / danger) and a tiny bar. The bar's track is 24 pt; its
/// fill is this file's share of the list's biggest change (log scale, so a 3-line fix still shows), split
/// added | removed. `note` replaces it all ("binary", "new").
final class MDiffStat: NSView {
    var added = 0 { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var removed = 0 { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// The biggest added + removed in the list; 0 hides the bar.
    var scaleMax = 0 { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var note: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(added: Int, removed: Int, scaleMax: Int, note: String? = nil) {
        guard added != self.added || removed != self.removed || scaleMax != self.scaleMax || note != self.note else { return }
        self.added = added; self.removed = removed; self.scaleMax = scaleMax; self.note = note
    }

    override var isFlipped: Bool { true }
    private var font: NSFont { DT.font(.monoCaption) }
    private static let barWidth = DT.Space.s24

    static func compact(_ n: Int) -> String { n >= 10_000 ? "\(n / 1000)k" : "\(n)" }
    // A side with nothing to say is left out ("+12", not "+12 −0"), unless both are zero.
    private var plus: String { added == 0 && removed > 0 ? "" : "+" + Self.compact(added) }
    private var minus: String { removed == 0 && added > 0 ? "" : "−" + Self.compact(removed) }
    private var showsBar: Bool { note == nil && scaleMax > 0 }

    override var intrinsicContentSize: NSSize {
        if Look.paper { return NSSize(width: note.map { ceil(MType.line($0, DT.font(.footnote)).width) } ?? MChangeCount.width(added, removed), height: 16) }
        if let note { return NSSize(width: MDraw.size(note, font).width, height: DT.Size.counter) }
        var w = MDraw.size(plus, font).width + MDraw.size(minus, font).width
        if !plus.isEmpty && !minus.isEmpty { w += DT.Space.s4 }
        if showsBar { w += DT.Space.s8 + Self.barWidth }
        return NSSize(width: ceil(w), height: DT.Size.counter)
    }

    override func draw(_ dirtyRect: NSRect) {
        let h = bounds.height
        if Look.paper {
            if let note { MDraw.words(note, in: bounds, font: DT.font(.footnote), color: DT.ink3) } else { MChangeCount.paint(added, removed, in: bounds) }
            return
        }
        if let note { MDraw.text(note, in: bounds, font: font, color: DT.muted); return }
        var x: CGFloat = 0
        if !plus.isEmpty {
            x += MDraw.text(plus, in: NSRect(x: x, y: 0, width: bounds.width, height: h), font: font, color: DT.ok)
            if !minus.isEmpty { x += DT.Space.s4 }
        }
        x += MDraw.text(minus, in: NSRect(x: x, y: 0, width: bounds.width - x, height: h), font: font, color: DT.danger)
        guard showsBar else { return }
        let ph = DT.Size.progress
        let track = NSRect(x: bounds.width - Self.barWidth, y: ((h - ph) / 2).rounded(), width: Self.barWidth, height: ph)
        MDraw.shape(track, radius: DT.Radius.pill(ph), fill: DT.wash)
        let total = added + removed
        guard total > 0 else { return }
        let share = min(1, log2(Double(total) + 1) / log2(Double(max(scaleMax, total)) + 1))
        let len = max(ph, (track.width * CGFloat(share)).rounded())
        let filled = NSRect(x: track.minX, y: track.minY, width: len, height: ph)
        NSGraphicsContext.saveGraphicsState()
        MDraw.rounded(filled, DT.Radius.pill(ph)).addClip()
        let addW = (len * CGFloat(added) / CGFloat(total)).rounded()
        DT.ok.setFill(); NSRect(x: filled.minX, y: filled.minY, width: addW, height: ph).fill()
        DT.danger.setFill(); NSRect(x: filled.minX + addW, y: filled.minY, width: len - addW, height: ph).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { note ?? "\(added) added, \(removed) removed" }
}

/// The table row behind an MRow cell: draws nothing and hands the table's selection to the MRow, so the
/// row component owns every state (one look for sidebar, panel, launcher and menu rows).
final class MListRowView: NSTableRowView {
    override var isSelected: Bool { didSet { (subviews.first as? MRow)?.isSelected = isSelected } }
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        (subview as? MRow)?.isSelected = isSelected
    }
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {}
    override var isEmphasized: Bool { get { false } set {} }
}

/// An MRow used as a table cell: the table keeps clicks, drags, double-clicks and keyboard selection, the
/// row draws hover and selection. Accessories are swapped only when their set changes.
class MListCell: MRow {
    init() {
        super.init("", action: {})   // an action, so MRow draws its hover wash
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setAccessories(_ views: [NSView]) {
        if views.count == accessories.count, zip(views, accessories).allSatisfy({ $0 === $1 }) { return }
        accessories = views
    }
}

/// A two-state filter button with a count: the secondary button's shape (28 pt, 8 pt corners, panel fill,
/// line2 outline), a leading status dot, the title and a trailing `MCounter`. On = the selection wash and
/// ink text (DESIGN §3, Selected). Used where a filter toggle sits beside a text field (Files: "Touched by
/// Claude"), so the row holds one shape family. Integrator: `MButton(.secondary)` should learn `isSelected`
/// and a trailing counter; this then goes away.
final class MToggleButton: MInteractiveView {
    var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true; accessibilityText = title } }
    /// A dot drawn in the 16 pt leading slot; nil for none.
    var dot: NSColor? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var count: Int { get { counter.count } set { counter.count = newValue; invalidateIntrinsicContentSize(); needsLayout = true } }

    private let counter = MCounter(0)
    private var font: NSFont { DT.font(.body, .medium) }
    private let gap = DT.Space.s8

    init(_ title: String, dot: NSColor? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.dot = dot
        super.init(frame: .zero)
        onClick = action
        accessibilityText = title
        accessibilityRoleValue = .checkBox
        addSubview(counter)
        setContentHuggingPriority(.required, for: .vertical)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        if Look.paper { return NSSize(width: DT.Space.s16 + ceil(MType.line(title, font).width) + DT.Space.s6 + counter.intrinsicContentSize.width, height: DT.Size.control) }
        var w = DT.Space.s12 + MDraw.size(title, font).width + gap + counter.intrinsicContentSize.width + DT.Space.s8
        if dot != nil { w += DT.Size.statusDot + DT.Space.s4 }
        return NSSize(width: ceil(w), height: DT.Size.control)
    }

    override func layout() {
        super.layout()
        let s = counter.intrinsicContentSize
        counter.frame = NSRect(x: bounds.width - DT.Space.s8 - s.width, y: ((bounds.height - s.height) / 2).rounded(),
                               width: s.width, height: s.height)
    }

    override func stateWash() -> DT.Wash? {
        if Look.paper { return isPressed || isSelected ? .pressed : isHovered ? .hover : nil }
        return isPressed ? .pressed : isSelected ? nil : isHovered ? .hover : nil
    }
    override var pressScale: CGFloat { DT.look(1, DT.Motion.pressScale) }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds, radius = DT.Radius.control
        // On paper: a plain word that stays pressed, with its number; no dot, the word says it.
        if Look.paper {
            shrinkForPress()
            if isEnabled, !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: radius, fill: w.color) }
            MDraw.words(title, in: NSRect(x: DT.Space.s8, y: 0, width: max(0, counter.frame.minX - DT.Space.s6 - DT.Space.s8), height: r.height),
                        font: font, color: ink(isSelected || isHovered ? DT.ink : DT.ink2))
            return
        }
        MDraw.shape(r, radius: radius, fill: DT.panel, stroke: DT.line2)
        if isEnabled, isSelected { MDraw.shape(r, radius: radius, fill: DT.sel) }
        if isEnabled, !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: radius, fill: w.color) }
        var x = DT.Space.s12
        if let dot {
            MStatusDot.draw(.color(dot), in: NSRect(x: x - DT.Space.s4, y: (r.height - DT.Size.leadingSlot) / 2,
                                                      width: DT.Size.leadingSlot, height: DT.Size.leadingSlot))
            x += DT.Size.statusDot + DT.Space.s4
        }
        let room = counter.frame.minX - gap - x
        MDraw.text(title, in: NSRect(x: x, y: 0, width: max(0, room), height: r.height), font: font,
                   color: ink(isSelected ? DT.text : DT.textSecondary))
        if showsFocus { MDraw.focusRing(r, radius: radius) }
    }
}

/// What a list shows while its first content is being read off the main thread: quiet rows (a 16 pt
/// leading mark and a bar, 32 pt each, on the 8 pt list inset) so the page chrome is there at once and
/// nothing jumps when the real rows arrive. Drawn, not animated.
final class MListSkeleton: NSView {
    private static let bars: [CGFloat] = [0.36, 0.52, 0.28, 0.44, 0.6, 0.32, 0.48, 0.4]

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let h = DT.Size.row, mark = 16 - DT.Space.s4
        var y = DT.Space.s8
        var i = 0
        while y + h <= bounds.height, i < 12 {
            let x = DT.Space.s16
            MDraw.shape(NSRect(x: x, y: y + (h - mark) / 2, width: mark, height: mark), radius: DT.Radius.small, fill: DT.wash)
            let w = (bounds.width - x - DT.Space.s24 - DT.Space.s16) * Self.bars[i % Self.bars.count]
            let bar = DT.Space.s8 + DT.Space.s4
            MDraw.shape(NSRect(x: x + DT.look(16, DT.Size.leadingSlot) + DT.Space.s8, y: y + (h - bar) / 2, width: w, height: bar),
                        radius: DT.Radius.small, fill: DT.wash)
            y += h
            i += 1
        }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .progressIndicator }
    override func accessibilityLabel() -> String? { "Loading" }
}
