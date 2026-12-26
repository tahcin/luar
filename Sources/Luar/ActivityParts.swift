import AppKit

// What the parts of Activity are made of (new look): two columns, in each a name, a line about it, and rows with bars, the
// clock or records. The same columns in every part; no cards and no lines between them, only room.

/// Something that knows how high it wants to be.
@MainActor protocol ActivityBody: NSView { func height(for width: CGFloat) -> CGFloat }

/// A name, what is to be said about it, and its body. Two that stand beside each other begin their bodies on one line.
@MainActor
final class ActivitySection: NSView {
    private let title = MWords("", font: DT.serif(DT.font(.headline).pointSize, .semibold)), line = MWords("", font: DT.font(.footnote), color: DT.ink2)
    let body: any ActivityBody
    let head: ActivityHead

    init(_ head: ActivityHead, _ body: any ActivityBody) {
        self.head = head; self.body = body
        super.init(frame: .zero)
        wantsLayer = true
        title.text = head.title; line.text = head.line; line.isHidden = head.line.isEmpty
        addSubview(title); addSubview(line); addSubview(body)
        title.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel(head.title)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    func headHeight(_ w: CGFloat) -> CGFloat { title.size(within: w).height + (head.line.isEmpty ? 0 : DT.Space.s2 + line.size(within: w).height) + DT.Space.s8 }
    /// How high it is, its head at least `top`; `place` also puts everything there.
    @discardableResult func arrange(_ w: CGFloat, top: CGFloat = 0, place: Bool) -> CGFloat {
        let t = title.size(within: w).height, l = head.line.isEmpty ? 0 : line.size(within: w).height, y = max(top, headHeight(w)), h = body.height(for: w)
        if place {
            title.frame = NSRect(x: 0, y: 0, width: w, height: t)
            line.frame = NSRect(x: 0, y: t + DT.Space.s2, width: w, height: l)
            body.frame = NSRect(x: 0, y: y, width: w, height: h)
        }
        return y + h
    }
}

/// A part of Activity: two columns, and under both what needs the whole width. In a narrow sheet all of it stands in one.
@MainActor
final class PartPage: NSView {
    let left: [ActivitySection], right: [ActivitySection], foot: [ActivitySection]
    static let gap = DT.Space.s48
    init(_ left: [ActivitySection], _ right: [ActivitySection] = [], foot: [ActivitySection] = []) {
        self.left = left; self.right = right; self.foot = foot
        super.init(frame: .zero)
        wantsLayer = true
        (left + right + foot).forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    @discardableResult func arrange(_ w: CGFloat, place: Bool) -> CGFloat {
        let two = w >= 700, air = DT.Space.s24
        func column(_ list: [ActivitySection], x: CGFloat, width: CGFloat, from: CGFloat, top: CGFloat = 0) -> CGFloat {
            var y = from
            for (i, v) in list.enumerated() {
                let h = v.arrange(width, top: i == 0 ? top : 0, place: place)
                if place { v.frame = NSRect(x: x, y: y, width: width, height: h) }
                y += h + air
            }
            return y
        }
        guard two else { return column(left + right + foot, x: 0, width: w, from: 0) - air }
        let cw = ((w - Self.gap) / 2).rounded(.down), top = max(left.first?.headHeight(cw) ?? 0, right.first?.headHeight(cw) ?? 0)
        let y = max(column(left, x: 0, width: cw, from: 0, top: top), column(right, x: w - cw, width: cw, from: 0, top: top))
        return column(foot, x: 0, width: w, from: y) - air
    }
}

// MARK: - Rows

/// A name with its drawing, a bar as long as its part of the longest, and its numbers under each other in columns.
@MainActor
final class PartRow: MInteractiveView {
    struct Cell { var text: String, width: CGFloat; var strong = false }
    let name: String
    private let part: CGFloat, mark: NSView?, cells: [Cell], isSum: Bool
    fileprivate let indent: Bool
    /// The room every name of its list has, so that the bars begin at one place.
    fileprivate var names: CGFloat = 120 { didSet { if names != oldValue { needsDisplay = true } } }
    /// `indent`: room for a mark, also when this one has none. `sum`: the last line, all of the others together.
    init(_ name: String, part: CGFloat, mark: NSView? = nil, indent: Bool = false, sum: Bool = false, cells: [Cell], tip: String? = nil, spoken: String? = nil, onClick: (() -> Void)? = nil) {
        self.name = name; self.part = part; self.mark = mark; self.indent = indent || mark != nil; self.cells = cells; isSum = sum
        super.init(frame: .zero)
        if let mark { addSubview(mark) }
        self.onClick = onClick
        isFocusable = onClick != nil
        toolTip = tip
        accessibilityRoleValue = onClick == nil ? .staticText : .button
        accessibilityText = ([name] + (spoken.map { [$0] } ?? cells.map(\.text).filter { !$0.isEmpty })).joined(separator: ", ")
    }
    required init?(coder: NSCoder) { fatalError() }
    static let side = DT.Space.s8
    var barRoom: CGFloat { bounds.width - Self.side * 3 - (indent ? 28 : 0) - names - DT.Space.s12 - numbers }
    fileprivate var numbers: CGFloat { cells.reduce(0) { $0 + $1.width } }
    fileprivate var wants: CGFloat { MType.width(name, font) + 1 }
    private var font: NSFont { DT.font(.body, isSum ? .semibold : .regular) }
    override func stateWash() -> DT.Wash? { !isActionable ? nil : looksPressed ? .pressed : isHovered ? .hover : nil }
    override func hoverChanged() { if !washIsLayer { super.hoverChanged() } }
    override func layout() {
        super.layout()
        guard let mark else { return }
        let s = mark.intrinsicContentSize
        mark.frame = NSRect(x: Self.side, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
    }
    override func draw(_ dirtyRect: NSRect) {
        if !washIsLayer, let w = stateWash() { MDraw.shape(bounds, radius: DT.Radius.control, fill: w.color) }
        let x = Self.side + (indent ? 20 + DT.Space.s8 : 0), h = bounds.height
        var right = bounds.width - Self.side
        for c in cells.reversed() {
            MDraw.words(c.text, in: NSRect(x: right - c.width, y: 0, width: c.width, height: h), font: DT.tabular(.footnote, isSum ? .semibold : .regular), color: c.strong || isSum ? DT.ink : DT.ink3, align: .right)
            right -= c.width
        }
        let bx = x + names + DT.Space.s12, room = barRoom, bar = room > 24
        MDraw.words(name, in: NSRect(x: x, y: 0, width: bar && !isSum ? names : right - x - DT.Space.s8, height: h), font: font, color: DT.ink, overflow: .fade)
        if bar, part > 0, !isSum { MDraw.shape(NSRect(x: bx, y: (h - DT.Space.s8) / 2, width: max(DT.Space.s2, room * min(1, part)), height: DT.Space.s8), radius: DT.Radius.mark, fill: DT.ink2) }
    }
}

/// Rows under each other: the first few, and the rest when asked for. Over them, small, what the columns are.
@MainActor
final class RowList: NSView, ActivityBody {
    private let rows: [NSView], few: Int
    private(set) var open: Bool
    private var more: MButton?
    /// The list wants another height.
    var onGrow: (() -> Void)?
    private let columns: [PartRow.Cell]
    /// A line of words at its end.
    private let note: MWords?
    init(_ rows: [NSView], few: Int = 8, columns: [PartRow.Cell] = [], note: String? = nil, open: Bool = false) {
        self.rows = rows; self.few = rows.count > few + 1 ? few : rows.count; self.columns = columns; self.open = open
        self.note = note.map { MWords($0, font: DT.font(.caption), color: DT.ink3) }
        super.init(frame: .zero)
        rows.enumerated().forEach { if open || $0.offset < self.few { addSubview($0.element) } }
        if let n = self.note { addSubview(n) }
        if rows.count > self.few {
            let b = MButton(label, style: .ghost)
            b.onClick = { [weak self] in self?.turn() }
            addSubview(b)
            more = b
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    private var label: String { open ? "Fewer" : "All \(rows.count)" }
    private var head: CGFloat { columns.isEmpty ? 0 : 18 }
    private func turn() {
        open.toggle()
        more?.title = label
        for r in rows.dropFirst(few) { if open { addSubview(r); r.wantsLayer = true } else { r.removeFromSuperview() } }
        onGrow?()
        if open { for r in rows.dropFirst(few).prefix(24) { MMotion.appear(r, duration: DT.Motion.slide) } }
    }
    static var step: CGFloat { DT.Size.field }
    func height(for width: CGFloat) -> CGFloat {
        let n = open ? rows.count : few
        return head + CGFloat(n) * Self.step + (more == nil ? 0 : DT.Size.control + DT.Space.s4) + (note.map { DT.Space.s8 + $0.size(within: width).height } ?? 0)
    }
    override func layout() {
        super.layout()
        // as wide as the longest name one sees, as long as a bar has its 44 beside it
        let mine = rows.compactMap { $0.superview === self ? $0 as? PartRow : nil }, taken = (mine.first?.numbers ?? 0) + (mine.contains { $0.indent } ? 28 : 0)
        let names = min(bounds.width - taken - DT.Space.s12 - DT.Space.s8 - 44, max(72, mine.map(\.wants).max() ?? 0))
        var y = head
        // the rows' grounds stand a little out, so that their words line up with everything else
        for r in rows where r.superview === self { (r as? PartRow)?.names = names; r.frame = NSRect(x: -PartRow.side, y: y, width: bounds.width + PartRow.side * 2, height: Self.step); y += Self.step }
        if let more { let s = more.intrinsicContentSize; more.frame = NSRect(x: -PartRow.side, y: y + DT.Space.s4, width: s.width, height: s.height); y = more.frame.maxY }
        if let note { note.frame = NSRect(x: 0, y: y + DT.Space.s8, width: bounds.width, height: note.size(within: bounds.width).height) }
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        var right = bounds.width
        for c in columns.reversed() { MDraw.words(c.text, in: NSRect(x: right - c.width, y: 0, width: c.width, height: 14), font: DT.font(.caption), color: DT.ink3, align: .right); right -= c.width }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

// MARK: - Records

/// "80 days in a row", and when that was. A click shows the day.
@MainActor
final class RecordItem: MInteractiveView {
    let number: BigNumber, when: String
    init(_ parts: [(String, String)], _ word: String, tip: String? = nil, when: String, onClick: (() -> Void)?) {
        number = BigNumber(parts, word); self.when = when
        super.init(frame: .zero)
        number.setAccessibilityElement(false)
        toolTip = tip
        addSubview(number)
        self.onClick = onClick
        isFocusable = onClick != nil
        accessibilityRoleValue = onClick == nil ? .staticText : .button
        accessibilityText = [parts.map { $0.0 + $0.1 }.joined(separator: " ") + " " + word, when].filter { !$0.isEmpty }.joined(separator: ", ")
    }
    required init?(coder: NSCoder) { fatalError() }
    static let height: CGFloat = 70 + DT.Space.s16
    override func stateWash() -> DT.Wash? { !isActionable ? nil : looksPressed ? .pressed : isHovered ? .hover : nil }
    override func hitTest(_ p: NSPoint) -> NSView? { super.hitTest(p) == nil ? nil : self }
    override func layout() { super.layout(); number.frame = NSRect(x: DT.Space.s8, y: DT.Space.s8, width: bounds.width - DT.Space.s16, height: BigNumber.height) }
    override func draw(_ dirtyRect: NSRect) {
        if !washIsLayer, let w = stateWash() { MDraw.shape(bounds, radius: DT.Radius.control, fill: w.color) }
        MDraw.words(when, in: NSRect(x: DT.Space.s8, y: DT.Space.s8 + BigNumber.height + 2, width: bounds.width - DT.Space.s16, height: 16), font: DT.font(.footnote), color: DT.ink2, overflow: .dots)
    }
}

/// Beside each other, as many as there is room for.
@MainActor
final class RecordBoard: NSView, ActivityBody {
    private let items: [RecordItem]
    init(_ i: [RecordItem]) { items = i; super.init(frame: .zero); i.forEach(addSubview) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    private func inRow(_ w: CGFloat) -> Int { w >= 700 ? 4 : w >= 400 ? 2 : 1 }
    func height(for width: CGFloat) -> CGFloat { let n = inRow(width); return CGFloat((items.count + n - 1) / n) * RecordItem.height }
    override func layout() {
        super.layout()
        let n = inRow(bounds.width), w = ((bounds.width + PartPage.gap) / CGFloat(n)).rounded(.down)
        for (i, v) in items.enumerated() { v.frame = NSRect(x: -DT.Space.s8 + CGFloat(i % n) * w, y: CGFloat(i / n) * RecordItem.height, width: w - DT.Space.s16, height: RecordItem.height) }
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
}

// MARK: - The clock

extension HoursView: ActivityBody { func height(for width: CGFloat) -> CGFloat { 188 } }
extension WeekBars: ActivityBody { func height(for width: CGFloat) -> CGFloat { 188 } }

/// Seven bars, Monday or Sunday first as on this Mac.
@MainActor
final class WeekBars: NSView, MHoverAware {
    private let minutes: [Int], order: [Int]
    var onPoint: ((Int?) -> Void)?
    private var lit: Int? { didSet { if lit != oldValue { needsDisplay = true; onPoint?(lit.map { order[$0] }) } } }
    init(_ m: [Int]) {
        minutes = m.count == 7 ? m : [Int](repeating: 0, count: 7)
        order = (0..<7).map { ($0 + Calendar.current.firstWeekday - 1) % 7 }
        super.init(frame: .zero)
        focusRingType = .none
        setAccessibilityElement(true); setAccessibilityRole(.staticText)
        setAccessibilityLabel(order.map { "\(Calendar.current.weekdaySymbols[$0]) \(MonthStory.hours(minutes[$0]))" }.joined(separator: ", "))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    private func column(_ i: Int) -> NSRect { let g = DT.Space.s6, w = (bounds.width - g * 6) / 7; return NSRect(x: CGFloat(i) * (w + g), y: 0, width: w, height: bounds.height) }
    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        let most = CGFloat(max(1, minutes.max() ?? 1)), ground = bounds.height - 20, cal = Calendar.current
        DT.rule.setFill(); NSRect(x: 0, y: ground, width: bounds.width, height: DT.Space.hairline).fill()
        for (i, d) in order.enumerated() {
            let k = column(i), h = (ground - DT.Space.s4) * CGFloat(minutes[d]) / most
            if h > 0 {
                c.saveGState()
                c.addPath(DayBars.roof(NSRect(x: k.minX, y: ground - max(2, h), width: k.width, height: max(2, h)), DT.Radius.mark + 1)); c.clip()
                ActivityInk.fill(lit == nil ? 1 : lit == i ? 0 : 2, NSRect(x: k.minX, y: ground - max(2, h), width: k.width, height: max(2, h)))
                c.restoreGState()
            }
            MDraw.words(cal.shortWeekdaySymbols[d], in: NSRect(x: k.minX - 4, y: bounds.height - 16, width: k.width + 8, height: 16), font: DT.font(.footnote), color: lit == i ? DT.ink : DT.ink3, align: .center, overflow: .fade)
        }
        if window?.firstResponder === self, KeyboardNav.active, let lit { DT.ink.setStroke(); let p = MDraw.rounded(column(lit).insetBy(dx: 0.75, dy: 0.75), DT.Radius.tile); p.lineWidth = 1.5; p.stroke() }
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { point(at: p.flatMap { q in (0..<7).first { column($0).insetBy(dx: -DT.Space.s4, dy: 0).contains(q) } }) }
    func point(at i: Int?) {
        lit = i
        guard let i else { DayTip.hide(); return }
        let d = order[i], h = (bounds.height - 24) * CGFloat(minutes[d]) / CGFloat(max(1, minutes.max() ?? 1)), k = column(i)
        DayTip.show(Calendar.current.weekdaySymbols[d] + "s", minutes[d] > 0 ? MonthStory.hours(minutes[d]) : "Nothing", over: NSRect(x: k.minX, y: bounds.height - 20 - h, width: k.width, height: max(1, h)), of: self)
    }
    override var acceptsFirstResponder: Bool { !KeyboardNav.isMouseDown }
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
    override func becomeFirstResponder() -> Bool { DispatchQueue.main.async { [weak self] in guard let self, self.window?.firstResponder === self, KeyboardNav.active else { return }; self.point(at: self.lit ?? 0) }; return true }
    override func resignFirstResponder() -> Bool { point(at: nil); return true }
    override func keyDown(with e: NSEvent) {
        switch e.specialKey {
        case .leftArrow?: point(at: max(0, (lit ?? 7) - 1))
        case .rightArrow?: point(at: min(6, (lit ?? -1) + 1))
        default: super.keyDown(with: e)
        }
    }
}
