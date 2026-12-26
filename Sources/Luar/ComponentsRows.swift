import AppKit

// List rows, section headers and settings rows (house rules: Components.swift).

// MARK: - Row

/// The one list row: sidebar, side panel, launcher, menus and settings navigation all use it. 32 pt, a
/// 16 pt leading slot, 8 pt padding, an 8 pt selection wash. Rows sit in a list inset 8 pt from the
/// container's edge, so row content lines up 16 pt in, with section headers and pane headers.
/// Navigation lists (sidebar, panel, menus, launcher) are single line: a second line moves into
/// `subtitle` (inline, muted) or the tooltip. Record lists inside cards (Activity and Accounts sessions,
/// Claude Code config items) may use `.double`: 48 pt, subtitle under the title. Nothing else.
class MRow: MInteractiveView {
    /// On paper: 28, `tall` 36 (a line on a page), 48 with two lines.
    enum Style { case single, tall, double }
    var style: Style = .single { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

    enum Leading {
        case none
        case symbol(String)
        case status(MStatus)
        case avatar(Account)
        case view(NSView)
        /// On paper: painted with the row's words, into the slot. For a long list whose rows are used again and again: such a
        /// row is one view.
        case paint((NSRect) -> Void)
    }

    var leading: Leading {
        didSet {
            // Same kind of glyph, new status: update the dot in place so it crossfades instead of swapping views.
            if case .status = oldValue, case .status(let s) = leading, let dot = leadingView as? MStatusDot {
                dot.setStatus(s, animated: leadingAnimates)
                return
            }
            // Painted before, painted now: there is no view to put anywhere.
            if case .paint = oldValue, case .paint = leading { needsDisplay = true; return }
            if Look.paper, case .status = oldValue, case .status(let s) = leading, MMark.show(s, on: leadingView, animated: leadingAnimates) { return }
            rebuildLeading()
        }
    }
    private var leadingAnimates = true

    /// Sets `leading` without the status crossfade: a pooled or recycled row that now shows a different item
    /// (review v11 #4). The status of the same item changing should use `leading =`, which fades.
    func setLeading(_ l: Leading, animated: Bool) {
        leadingAnimates = animated
        leading = l
        leadingAnimates = true
    }
    var title: String { didSet { needsDisplay = true; accessibilityText = title } }
    /// On paper: grey words right before the title, a file's folder ("src/uploads/"). The name keeps its room; the folder
    /// gives way, from the front.
    var prefix: String? { didSet { if prefix != oldValue { needsDisplay = true } } }
    /// Muted text right after the title ("claudes", "~/Desktop/…").
    var subtitle: String? { didSet { needsDisplay = true } }
    /// Muted text on the right edge ("now", "2 running", a shortcut name).
    var detail: String? { didSet { needsDisplay = true } }
    /// Tree depth: 16 pt per level, before the leading slot.
    var indent = 0 { didSet { if indent != oldValue { needsLayout = true; needsDisplay = true; layoutAccessories() } } }
    /// Greyed (sessions outside Luar): text in muted.
    var isDimmed = false { didSet { needsDisplay = true } }
    /// Views on the right (MIconButton .row, MCounter, MKeyCap, MChip). Laid out right to left.
    var accessories: [NSView] = [] { didSet { oldValue.forEach { v in accessories.contains { $0 === v } ? v.removeFromSuperview() : letGo(v) }; accessories.forEach(addSubview); layoutAccessories() } }
    /// One of them has nothing to do here any more.
    func letGo(_ v: NSView) { v.removeFromSuperview() }
    /// The name has more room now, or less.
    func roomChanged() { needsDisplay = true }
    /// Accessories appear only while hovered or selected (the sidebar's + and ⋯).
    var accessoriesOnHover = false { didSet { layoutAccessories() } }
    /// Menu rows use the selection wash for hover, as macOS menus do.
    var hoverUsesSelection = false
    var titleWeight: NSFont.Weight = .regular { didSet { needsDisplay = true } }
    var titleColor: NSColor? { didSet { needsDisplay = true } }
    /// On paper: grey until you point at it (a suggestion).
    var isQuiet = false { didSet { needsDisplay = true } }
    /// On paper: it stands on Home or a project's page, where every grey is a step darker (`.mw-doc`).
    var onPage = false { didSet { needsDisplay = true } }
    /// On paper: what lies under the selected row is the list's, one piece that goes from row to row (Settings).
    var isOnMark = false
    /// On paper: its menu is open, or one of a button in it, so it stays lit while the pointer is in the menu.
    var holdsHover: Bool { menuIsOpen }
    override var litForParts: Bool { true }
    override var slack: CGFloat { 0 }
    /// On paper: the letters of the title, or of the grey words after it, that were searched for: they stand out and the rest
    /// of the title steps back (⌘K).
    var titleHits: [NSRange] = [] { didSet { if titleHits != oldValue { needsDisplay = true } } }
    var subtitleHits: [NSRange] = [] { didSet { if subtitleHits != oldValue { needsDisplay = true } } }
    /// On paper: the grey words after the title are short and say most (a session's project): the title gives way first.
    var keepsSubtitle = false { didSet { if keepsSubtitle != oldValue { needsDisplay = true } } }
    /// On paper: how a title that is too long ends.
    var overflow = MDraw.Overflow.fade { didSet { needsDisplay = true } }
    /// On paper: words at the end of a row in the accent, for the one thing in the list that wants you.
    var detailWants = false { didSet { needsDisplay = true } }

    /// On paper: the second line in the accent (an account that runs out early).
    var subtitleWants = false { didSet { if subtitleWants != oldValue { needsDisplay = true } } }

    private var leadingView: NSView?
    /// The hairline and shadow of the slip it lies on while it is selected on the desk, outside its own edge. There only
    /// then: at rest a row is one layer, as before.
    private(set) var slipEdge: MGround?
    private var onDesk = false

    init(_ title: String, subtitle: String? = nil, detail: String? = nil, leading: Leading = .none, action: (() -> Void)? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.leading = leading
        super.init(frame: .zero)
        onClick = action
        isFocusable = false
        accessibilityText = title
        rebuildLeading()
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    static var doubleHeight: CGFloat { DT.Size.rowDouble }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: style == .single ? DT.Size.row : style == .tall ? DT.Size.rowTall : Self.doubleHeight)
    }
    /// The slot at the front: 20 on paper, 16 in a menu.
    var leadingSlot: CGFloat { wideSlot ? DT.Size.leadingSlot + DT.Space.s8 : DT.Size.leadingSlot }
    /// Its words line up with rows that carry a lantern of 28 (the side panel's Tasks).
    var wideSlot = false { didSet { if wideSlot != oldValue { needsLayout = true; needsDisplay = true } } }
    /// Keeps the slot free when there is nothing in it, so that the words of a menu line up (on paper).
    var hasSlot = false { didSet { needsDisplay = true } }

    /// On paper: more room before the slot, and after it (the sidebar hangs its lanterns on a string there).
    var slotInset: CGFloat = 0 { didSet { if slotInset != oldValue { needsLayout = true; needsDisplay = true } } }
    var slotGap: CGFloat = DT.Space.s8 { didSet { if slotGap != oldValue { needsDisplay = true } } }
    /// On paper: accessories this far from the top instead of in the middle (beside the first of two lines).
    var accessoryTop: CGFloat?

    private var leadingX: CGFloat { DT.Space.s8 + CGFloat(indent) * DT.Space.s16 + slotInset }

    private func rebuildLeading() {
        leadingView?.removeFromSuperview()
        leadingView = nil
        switch leading {
        case .status(let s): leadingView = Look.paper ? MMark.make(s) : MStatusDot(s)
        case .avatar(let a): leadingView = MAvatar(a, size: DT.look(DT.Size.avatarSmall, DT.Size.avatar))
        case .view(let v): leadingView = v
        case .none, .symbol, .paint: break
        }
        if let v = leadingView { addSubview(v) }
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if let v = leadingView {
            let s = leadingSlot
            let fit = v.intrinsicContentSize
            let w = fit.width > 0 ? fit.width : s, h = fit.height > 0 ? fit.height : s
            v.frame = NSRect(x: leadingX + (s - w) / 2, y: (bounds.height - h) / 2, width: w, height: h).integral
        }
        slipEdge?.put(on: bounds)
        layoutAccessories()
    }

    override func hoverChanged() {
        // On paper: the wash is a layer and the words keep their ink, so pointing at a row draws nothing.
        if !Look.paper || isQuiet || !washIsLayer { super.hoverChanged() }
        layoutAccessories()
    }
    override func selectionChanged() {
        layoutAccessories()
        guard Look.paper else { return }
        syncSlip()
        // the slip is part of the row's drawing; on paper the wash is a layer and fades by itself
        if onDesk { MMotion.crossfade(self, duration: DT.Motion.fast) }
    }

    /// On the desk what is selected lies on a slip of white paper; on paper it is a wash (`stateWash`).
    var onSlip: Bool { isSelected && onDesk }
    private func syncSlip() {
        onDesk = groundBelow == .desk
        guard onSlip else { slipEdge?.removeFromSuperview(); slipEdge = nil; return }
        guard slipEdge == nil else { return }
        let g = MGround(.slipEdge)
        g.put(on: bounds)
        addSubview(g, positioned: .below, relativeTo: nil)
        slipEdge = g
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if Look.paper, window != nil, isSelected { syncSlip(); updateWash(animated: false) } }
    override var focusRadius: CGFloat? { nil }

    private var accessoriesVisible: Bool { !accessoriesOnHover || isHovered || isSelected || menuIsOpen || isEnabled && isPointedAt }

    /// A row with no click action of its own can still reveal hover accessories (a "New session" button)
    /// under the pointer; it just draws no hover wash, since the row itself does nothing (DESIGN.md §3).
    override func pointedAtChanged() { if accessoriesOnHover { layoutAccessories() } }

    /// The list gives this view another item: nothing of the last one's press or open menu stays on it.
    func reused() { cancelPress(); menuIsOpen = false }

    /// Room between the last accessory and the row's right edge. Menu rows use 8, matching their leading
    /// padding and the separators' inset (review r2 P2-12).
    var accessoryInset: CGFloat = DT.Space.s4 { didSet { if accessoryInset != oldValue { layoutAccessories() } } }

    private func layoutAccessories() {
        var x = bounds.width - accessoryInset
        let shown = accessoriesVisible
        for v in accessories.reversed() {
            let s = v.intrinsicContentSize
            let f = NSRect(x: x - s.width, y: accessoryTop ?? ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
            if v.frame != f { v.frame = f }
            if v.isHidden == shown { v.isHidden = !shown }
            x -= s.width + DT.Space.s4
        }
        // The row draws its text only, which ends where the accessories start. Every layout pass comes through
        // here, so redrawing each time redrew every row of a list for nothing.
        let room = (accessoriesWidth, accessoriesOnHover && shown && !accessories.isEmpty)
        if drawnRoom == nil || drawnRoom! != room {
            drawnRoom = room
            roomChanged()
        }
    }
    private var drawnRoom: (width: CGFloat, hidesDetail: Bool)?

    private var accessoriesWidth: CGFloat {
        guard accessoriesVisible, !accessories.isEmpty else { return 0 }
        return accessories.reduce(accessoryInset) { $0 + $1.intrinsicContentSize.width + DT.Space.s4 } + (Look.paper ? max(0, accessoryAir - DT.Space.s4) : 0)
    }
    /// On paper: a name ends this far before what stands at the row's end, never under it, and fades over
    /// `nameTail`: longer while there are buttons, so that it doesn't seem to run into them.
    var accessoryAir: CGFloat { DT.Space.s8 }
    var nameTail: CGFloat { accessoriesOnHover && accessoriesVisible && !accessories.isEmpty ? DT.Space.s16 : DT.Space.s12 }
    /// Where the name's room ends, from the row's left edge: for checks.
    var nameEnds: CGFloat { bounds.width - (accessoriesWidth > 0 ? accessoriesWidth : DT.Space.s8) }

    override func stateWash() -> DT.Wash? {
        if Look.paper {
            if isSelected { return onSlip || isOnMark ? nil : .selected }
            if isPressed { return .pressed }
            if isHovered || holdsHover, onClick != nil || hoverUsesSelection || holdsHover { return hoverUsesSelection ? .selected : .hover }
            return nil
        }
        if isPressed { return .pressed }
        if isHovered, !isSelected, onClick != nil || hoverUsesSelection { return hoverUsesSelection ? .selected : .hover }
        return nil
    }

    // MARK: On paper

    /// Everything about a row in one drawing, once per change.
    private func paintPaper() {
        let r = bounds
        if onSlip { MDraw.shape(r, radius: DT.Radius.control, fill: DT.selected) }
        if isEnabled, !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: DT.Radius.control, fill: w.color) }
        if isSelected, !onSlip { MDraw.outline(r, radius: DT.Radius.control) }
        if showsFocus { MRow.innerRing(r) }
        let slot = leadingSlot
        var x = leadingX
        switch leading {
        case .none: if hasSlot { x += slot + slotGap }
        case .symbol(let s):
            MDraw.icon(s, size: 16, color: isEnabled ? leadingInk : leadingInk.withAlphaComponent(0.5), in: NSRect(x: x, y: 0, width: slot, height: r.height))
            x += slot + slotGap
        case .paint(let draw):
            draw(NSRect(x: x, y: 0, width: slot, height: r.height))
            x += slot + slotGap
        default: x += slot + slotGap
        }
        var right = r.width - (accessoriesWidth > 0 ? accessoriesWidth : DT.Space.s8)
        // Off, a row is grey and still readable.
        let grey = isSelected || onPage ? DT.ink2 : DT.ink3
        if let detail, !detail.isEmpty, !(accessoriesOnHover && accessoriesVisible && !accessories.isEmpty) {
            let f = DT.tabular(.footnote)
            var w = ceil(MType.line(detail, f).width)
            if onPage {   // the name comes first: a long line at the end gives way to it, down to 45% of the row
                let free = right - x, name = ceil(MType.line(title, DT.font(.body, titleWeight)).width)
                w = min(w, max(free * 0.45, free - name - DT.Space.s16))
            }
            MDraw.words(detail, in: NSRect(x: right - w, y: 0, width: w, height: r.height), font: f, color: detailWants && isEnabled ? DT.needs : grey, overflow: overflow)
            right -= w + DT.Space.s8
        }
        let name = !isEnabled ? DT.ink3 : (titleColor ?? (isDimmed ? DT.ink3 : isQuiet && !isHovered && !isSelected ? DT.ink2 : DT.ink))
        let tf = DT.font(.body, titleWeight), sf = DT.font(.footnote)
        let first = DT.line(tf.pointSize), second = DT.Space.s16, room = max(0, right - x)
        if style == .double {
            let top = ((r.height - first - (subtitle == nil ? 0 : second)) / 2).rounded(.down)
            MDraw.words(title, in: NSRect(x: x, y: top, width: room, height: first), font: tf, color: name, overflow: .fade, tail: nameTail)
            if let subtitle { MDraw.words(subtitle, in: NSRect(x: x, y: top + first, width: room, height: second), font: sf, color: subtitleWants ? DT.needs : grey, overflow: .fade) }
            return
        }
        if let prefix, !prefix.isEmpty {
            let pf = DT.font(.body), most = max(0, room - ceil(MType.line(title, tf).width))
            // less than a few letters of it say nothing
            if most >= DT.Space.s24 { x += ceil(MDraw.words(prefix, in: NSRect(x: x, y: 0, width: most, height: r.height), font: pf, color: grey, overflow: .front)) }
        }
        var most = max(0, right - x)
        if keepsSubtitle, let subtitle, !subtitle.isEmpty { most = max(most / 2, most - ceil(MType.line(subtitle, sf).width) - DT.Space.s8) }
        let w = titleHits.isEmpty
            ? MDraw.words(title, in: NSRect(x: x, y: 0, width: most, height: r.height), font: tf, color: name, overflow: overflow, tail: nameTail)
            : MDraw.words(title, marked: titleHits, in: NSRect(x: x, y: 0, width: most, height: r.height), font: tf, strong: DT.font(.body, .semibold), color: DT.ink2, markedColor: name)
        if let subtitle, !subtitle.isEmpty {
            let sx = x + ceil(w) + DT.Space.s8, room = NSRect(x: sx, y: 0, width: max(0, right - sx), height: r.height)
            if subtitleHits.isEmpty { MDraw.words(subtitle, in: room, font: sf, color: grey, overflow: overflow) }
            else { MDraw.words(subtitle, marked: subtitleHits, in: room, font: sf, strong: sf, color: grey, markedColor: DT.ink) }
        }
    }
    var leadingInk: NSColor { onPage ? DT.ink2 : DT.ink3 }

    /// A row's keyboard focus: 1.5 pt of ink at 60%, inside its edge, so that lists don't clip it.
    static func innerRing(_ r: NSRect) {
        DT.ink.withAlphaComponent(0.6).setStroke()
        let p = MDraw.rounded(r.insetBy(dx: 0.75, dy: 0.75), DT.Radius.control - 0.75)
        p.lineWidth = 1.5
        p.stroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        if Look.paper { paintPaper(); return }
        let r = bounds, radius = DT.Radius.control
        if isEnabled {
            if isSelected { MDraw.shape(r, radius: radius, fill: DT.sel) }
            if !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: radius, fill: w.color) }
        }
        var x = leadingX
        let hasLeading: Bool
        switch leading {
        case .none: hasLeading = false
        case .symbol(let s):
            MDraw.symbol(s, config: DT.Icon.row, color: ink(isSelected ? DT.text : DT.muted),
                         in: NSRect(x: x, y: 0, width: DT.Size.leadingSlot, height: r.height))
            hasLeading = true
        default: hasLeading = true
        }
        if hasLeading { x += DT.Size.leadingSlot + DT.Space.s8 }

        var right = r.width - DT.Space.s8 - accessoriesWidth
        if accessoriesWidth > 0 { right = r.width - accessoriesWidth }
        if let detail, !detail.isEmpty, !(accessoriesOnHover && accessoriesVisible && !accessories.isEmpty) {
            // Tabular digits: ages and elapsed times tick without nudging the title (flash hunt #26).
            let df = DT.tabular(.footnote)
            let w = MDraw.size(detail, df).width
            MDraw.text(detail, in: NSRect(x: right - w, y: 0, width: w, height: r.height), font: df, color: ink(DT.muted))
            right -= w + DT.Space.s8
        }
        let titleColor = ink(self.titleColor ?? (isDimmed ? DT.muted : DT.text))
        if style == .double {
            let line = DT.Space.s16 + DT.Space.s4
            let top = (r.height - line * 2) / 2
            MDraw.text(title, in: NSRect(x: x, y: top, width: max(0, right - x), height: line), font: DT.font(.body, titleWeight), color: titleColor)
            if let subtitle {
                MDraw.text(subtitle, in: NSRect(x: x, y: top + line, width: max(0, right - x), height: line), font: DT.font(.footnote), color: ink(DT.muted))
            }
            if showsFocus { MDraw.focusRing(r, radius: radius) }
            return
        }
        let tw = MDraw.text(title, in: NSRect(x: x, y: 0, width: max(0, right - x), height: r.height),
                            font: DT.font(.body, titleWeight), color: titleColor)
        if let subtitle, !subtitle.isEmpty {
            let sx = x + tw + DT.Space.s8
            MDraw.text(subtitle, in: NSRect(x: sx, y: 0, width: max(0, right - sx), height: r.height), font: DT.font(.footnote), color: ink(DT.muted))
        }
        if showsFocus { MDraw.focusRing(r, radius: radius) }
    }

    override func accessibilityValue() -> Any? { [subtitle, detail].compactMap { $0 }.joined(separator: ", ") }
}

// MARK: - Section header

/// A list's group label: 28 pt, footnote medium muted, sentence case (no capitals, no tracking). Text sits
/// 8 pt in, so inside a list (inset 8) it lines up with row content. One optional trailing accessory.
final class MSectionHeader: NSView {
    var title: String { didSet { needsDisplay = true } }
    var accessory: NSView? {
        didSet { if oldValue?.superview === self { oldValue?.removeFromSuperview() }; if let accessory { addSubview(accessory) }; needsLayout = true }
    }
    /// Room between the accessory and the trailing edge. 4 in a list (accessories sit 4 from a row's edge);
    /// inside a card, where the title is already on the card padding, set the same padding here so a counter
    /// ends where the text and bars below end (review r3 P3-3).
    var accessoryInset: CGFloat = DT.Space.s4 { didSet { if accessoryInset != oldValue { needsLayout = true; needsDisplay = true } } }

    /// On paper: a darker grey where it stands on a painting.
    var tone = DT.ink3 { didSet { needsDisplay = true } }
    /// On paper: how many there are, after the words.
    var count: Int? { didSet { if count != oldValue { needsDisplay = true } } }
    /// On paper: a small drawing after the words, in their ink.
    var mark: String? { didSet { if mark != oldValue { needsDisplay = true } } }

    init(_ title: String, accessory: NSView? = nil) {
        self.title = title
        super.init(frame: .zero)
        defer { self.accessory = accessory }
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: DT.Size.sectionHeader) }

    override func layout() {
        super.layout()
        guard let a = accessory else { return }
        let s = a.intrinsicContentSize
        a.frame = NSRect(x: bounds.width - s.width - accessoryInset, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let right = accessory.map { bounds.width - $0.intrinsicContentSize.width - accessoryInset - DT.Space.s4 } ?? bounds.width - DT.Space.s8
        if Look.paper {
            let w = MDraw.words(title, in: NSRect(x: DT.Space.s8, y: 0, width: right - DT.Space.s8, height: bounds.height), font: DT.font(.caption, .medium), color: tone)
            if let count, count > 0 {
                MDraw.words("\(count)", in: NSRect(x: DT.Space.s8 + ceil(w) + DT.Space.s6, y: 0, width: 40, height: bounds.height), font: DT.tabular(.footnote), color: tone)
            }
            if let mark { MDraw.icon(mark, size: 12, color: tone, in: NSRect(x: DT.Space.s8 + ceil(w) + DT.Space.s4, y: 0, width: 12, height: bounds.height)) }
            return
        }
        MDraw.text(title, in: NSRect(x: DT.Space.s8, y: 0, width: right - DT.Space.s8, height: bounds.height),
                   font: DT.font(.footnote, .medium), color: DT.muted)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { title }
}

// MARK: - Form row (settings)

/// A setting inside a card: title (body) and an optional description (footnote, muted, wraps) on the
/// left, one control on the right (MToggle, MSelect, MSegmented, MButton). 16 pt padding; rows in a card
/// are separated by MDividers inset 16.
final class MFormRow: NSView {
    /// The hairline between two rows in a card: full-bleed to the card's borders, like every other card
    /// divider (Accounts footer, launcher, Resume). One rule everywhere (review r3, r2 P3-27).
    /// Rows on paper are set apart by space alone, so the line isn't drawn.
    static func separator() -> MDivider { let d = MDivider(); d.isBlank = Look.paper; return d }

    private var column = NSStackView()
    private var texts: [NSView] = []
    private var topPad: NSLayoutConstraint!
    private var bottomPad: NSLayoutConstraint!

    /// Text block height plus the 12 / 12 padding is rarely a multiple of 4 (59, 74, 119): the row grows to the next
    /// multiple, the extra shared above and below the text, so frames are integral and a centred 28 pt control or 22 pt
    /// chip lands on a whole point (§4, SW-14).
    override func layout() {
        super.layout()
        guard !texts.isEmpty else { return }
        let block = texts.reduce(CGFloat(0)) { $0 + $1.frame.height } + DT.Space.s4 * CGFloat(texts.count - 1)
        let natural = ceil(block) + DT.Space.s24
        let extra = max(DT.Size.row + DT.Space.s16, ceil(natural / DT.Space.s4) * DT.Space.s4) - natural
        let above = (extra / 2).rounded(.down)
        let top = DT.Space.s12 + above, bottom = -(DT.Space.s12 + extra - above)
        if topPad.constant != top || bottomPad.constant != bottom {
            topPad.constant = top
            bottomPad.constant = bottom
        }
    }

    init(title: String, detail: String? = nil, control: NSView?) {
        super.init(frame: .zero)
        let t = NSTextField(labelWithString: title)
        t.font = DT.font(.body)
        t.textColor = DT.text
        var texts: [NSView] = [t]
        if let detail {
            let d = NSTextField(wrappingLabelWithString: detail)
            d.font = DT.font(.footnote)
            d.textColor = DT.muted
            texts.append(d)
        }
        let column = NSStackView(views: texts)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = DT.Space.s4
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        self.column = column
        self.texts = texts
        topPad = column.topAnchor.constraint(equalTo: topAnchor, constant: DT.Space.s12)
        bottomPad = column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DT.Space.s12)
        var cs = [
            topPad!,
            bottomPad!,
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DT.Space.s16),
            heightAnchor.constraint(greaterThanOrEqualToConstant: DT.Size.row + DT.Space.s16),
        ]
        if let control {
            control.translatesAutoresizingMaskIntoConstraints = false
            addSubview(control)
            cs += [
                control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DT.Space.s16),
                control.centerYAnchor.constraint(equalTo: centerYAnchor),
                column.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -DT.Space.s24),
            ]
        } else {
            cs.append(column.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -DT.Space.s16))
        }
        NSLayoutConstraint.activate(cs)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
}
