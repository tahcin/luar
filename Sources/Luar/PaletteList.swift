import AppKit

// ⌘K's list. Only the rows in view exist; a letter typed moves the ones that stay and fills the others again, and every
// row is one view that paints itself, so what a keystroke draws is a dozen lines of text.

@MainActor final class PaletteList: NSView, MHoverAware {
    /// The pointer moved onto a row: it is the chosen one, as if the arrow keys had gone there.
    var onPoint: ((Int) -> Void)?
    var onClick: ((Int) -> Void)?
    var onMenu: ((Int, NSView) -> Void)?

    private var items: [PaletteItem] = [], tops: [CGFloat] = []
    private(set) var contentHeight: CGFloat = 0
    private(set) var scrollY: CGFloat = 0
    private var selected = -1
    private var rowAt: (Int) -> PaletteRow? = { _ in nil }
    private var rows: [PaletteRowView] = [], heads: [MSectionHeader] = []
    private let knob = MScrollIndicator(), above = PaletteFade(down: false), below = PaletteFade(down: true)
    /// Where the pointer lay when the list came or a key was used: until it moves it chooses nothing.
    private var resting: NSPoint? = NSEvent.mouseLocation
    var hidesRows = false { didSet { if hidesRows != oldValue { place() } } }

    static let foot = DT.Space.s12

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        for v in [above, below, knob] { addSubview(v) }
        // Enough for a full list, made now: a letter only fills them.
        for _ in 0..<18 { rows.append(makeRow()) }
        for _ in 0..<7 { heads.append(makeHead()) }
        knob.onScroll = { [weak self] v in guard let self else { return }; self.scroll(to: CGFloat(v) * self.travel) }
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Results")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private static func height(_ it: PaletteItem, first: Bool) -> CGFloat {
        if case .header = it { return DT.Size.sectionHeader + (first ? 0 : DT.Space.s12) }
        return DT.Size.row
    }

    /// `row` is asked only for the ones in view.
    func show(_ new: [PaletteItem], selected s: Int, toTop: Bool = false, row: @escaping (Int) -> PaletteRow?) {
        // News above the chosen row: it stays under the eye (and the pointer), the rest goes around it.
        let stood = !toTop && items.indices.contains(selected) ? (key: items[selected].key, y: tops[selected]) : nil
        items = new
        rowAt = row
        selected = s
        var y: CGFloat = 0
        tops = items.enumerated().map { i, it in defer { y += Self.height(it, first: i == 0) }; return y }
        contentHeight = y + Self.foot
        if toTop { scrollY = 0 } else if let stood, items.indices.contains(s), items[s].key == stood.key, scrollY > 0 { scrollY += tops[s] - stood.y }
        scrollY = max(0, min(scrollY, travel))
        place()
    }
    /// Another row, the same list.
    func select(_ i: Int, reveals: Bool) {
        selected = i
        if reveals { reveal(i) }
        place()
    }
    private var travel: CGFloat { max(0, contentHeight - bounds.height) }

    /// The chosen row with a little of what stands around it; the first one with its heading.
    func reveal(_ i: Int) {
        guard items.indices.contains(i) else { return }
        let was = scrollY, top = tops[i] - DT.Space.s32 - 2, end = tops[i] + DT.Size.row + DT.Space.s12
        if i <= 1 { scrollY = 0 } else if top < scrollY { scrollY = top } else if end > scrollY + bounds.height { scrollY = end - bounds.height }
        scrollY = max(0, min(scrollY, travel))
        if scrollY != was { flash() }
    }
    private func scroll(to y: CGFloat) {
        scrollY = max(0, min(y, travel))
        place()
    }
    private func flash() { knob.update(value: travel > 0 ? Double(scrollY / travel) : 0, proportion: contentHeight > 0 ? min(1, bounds.height / contentHeight) : 1, enabled: travel > 0.5, flash: window != nil) }

    override func scrollWheel(with event: NSEvent) {
        scroll(to: scrollY - (event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * DT.Space.s16))
        flash()
    }
    override func setFrameSize(_ s: NSSize) {
        let new = s != frame.size
        super.setFrameSize(s)
        guard new else { return }
        scrollY = max(0, min(scrollY, travel))
        reveal(selected)
        place()
    }

    private func place() {
        let w = bounds.width, h = bounds.height
        above.frame = NSRect(x: 0, y: 0, width: w, height: 20)
        below.frame = NSRect(x: 0, y: h - 28, width: w, height: 28)
        knob.frame = NSRect(x: w - MScrollIndicator.stripWidth + DT.Space.s8, y: 0, width: MScrollIndicator.stripWidth, height: h)
        above.isHidden = scrollY < 2
        below.isHidden = scrollY + h > contentHeight - 2
        knob.update(value: travel > 0 ? Double(scrollY / travel) : 0, proportion: contentHeight > 0 ? min(1, h / contentHeight) : 1, enabled: travel > 0.5, flash: false)

        var first = 0, last = items.count
        if hidesRows || items.isEmpty { last = 0 } else {
            var lo = 0, hi = items.count - 1
            while lo < hi { let m = (lo + hi + 1) / 2; if tops[m] <= scrollY { lo = m } else { hi = m - 1 } }
            first = lo
            last = lo
            while last < items.count, tops[last] < scrollY + h { last += 1 }
        }
        var inView = Set<String>()
        for i in first..<max(first, last) where items[i].entry != nil { inView.insert(items[i].key) }
        var r = 0, t = 0
        for i in first..<max(first, last) {
            let y = tops[i] - scrollY, high = Self.height(items[i], first: i == 0)
            if case .header(let title, let count) = items[i] {
                if t == heads.count { heads.append(makeHead()) }
                let v = heads[t]
                if v.title != title { v.title = title }
                if v.count != count { v.count = count }
                put(v, NSRect(x: 0, y: y + high - DT.Size.sectionHeader, width: w, height: DT.Size.sectionHeader))
                t += 1
                continue
            }
            guard let row = rowAt(i) else { continue }
            // The view that shows this already, else one whose row has left.
            if let k = rows[r...].firstIndex(where: { $0.row?.key == row.key }) ?? rows[r...].firstIndex(where: { $0.row.map { !inView.contains($0.key) } ?? true }) { rows.swapAt(r, k) } else {
                rows.insert(makeRow(), at: r)
            }
            let v = rows[r]
            v.index = i
            v.show(row, selected: i == selected)
            put(v, NSRect(x: 0, y: y, width: w, height: high))
            r += 1
        }
        for v in rows[r...] where !v.isHidden { v.isHidden = true }
        for v in heads[t...] where !v.isHidden { v.isHidden = true }
    }
    private func makeRow() -> PaletteRowView {
        let v = PaletteRowView()
        v.isHidden = true
        v.onClick = { [weak self, weak v] in if let v { self?.onClick?(v.index) } }
        v.onMenu = { [weak self, weak v] in if let v { self?.onMenu?(v.index, v) } }
        addSubview(v, positioned: .below, relativeTo: above)
        return v
    }
    private func makeHead() -> MSectionHeader {
        let v = MSectionHeader("")
        v.isHidden = true
        addSubview(v, positioned: .below, relativeTo: above)
        return v
    }
    private func put(_ v: NSView, _ f: NSRect) {
        if v.frame != f { v.frame = f }
        if v.isHidden { v.isHidden = false }
    }

    func view(at i: Int) -> PaletteRowView? { rows.first { !$0.isHidden && $0.index == i } }

    // MARK: The pointer

    /// A key was used, or the list came: a pointer that only lies there chooses nothing.
    func rest() { resting = NSEvent.mouseLocation }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    /// Only the hand chooses: a list that moves under a pointer at rest chooses nothing.
    func pointerIs(at p: NSPoint?) {
        guard let p, Hover.why == .moved, NSEvent.mouseLocation != resting else { return }
        resting = nil
        point(at: p)
    }
    func point(at p: NSPoint) {
        guard bounds.contains(p), let v = rows.first(where: { !$0.isHidden && $0.frame.contains(p) }), v.index != selected else { return }
        onPoint?(v.index)
    }

    override func accessibilityChildren() -> [Any]? {
        NSAccessibility.unignoredChildren(from: subviews.filter { !$0.isHidden && ($0 is PaletteRowView || $0 is MSectionHeader) }.sorted { $0.frame.minY < $1.frame.minY })
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); rows.forEach { $0.needsDisplay = true } }
}

/// A row: its mark, its name, what it belongs to, and a time or a key.
@MainActor final class PaletteRowView: MRow {
    var index = -1
    var onMenu: (() -> Void)?
    private(set) var row: PaletteRow?

    init() {
        super.init("")
        overflow = .dots
        accessibilityRoleValue = .button
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ r: PaletteRow, selected s: Bool) {
        if row != r {
            let old = row
            row = r
            if old?.name != r.name { title = r.name }
            let sub = r.sub.isEmpty ? nil : r.sub, end = r.end.isEmpty ? nil : r.end
            if subtitle != sub { subtitle = sub }
            if detail != end { detail = end }
            titleHits = r.nameHits
            subtitleHits = r.subHits
            keepsSubtitle = r.keepsSub
            if isDimmed != r.dimmed { isDimmed = r.dimmed }
            if isQuiet != r.isMore { isQuiet = r.isMore }
            if old?.lead != r.lead { let l = r.lead; leading = .paint { PaletteRowView.paint(l, in: $0) } }
            if old?.spoken != r.spoken || old?.name != r.name { accessibilityText = r.spoken.isEmpty ? r.name : r.spoken }
        }
        if isSelected != s { isSelected = s }
    }

    static func paint(_ l: PaletteRow.Lead, in r: NSRect) {
        switch l {
        case .lantern(let s): lantern(s, r)
        case .sign(let s): MMark.paint(.sign(s), in: r, size: 16)
        case .icon(let n): MDraw.icon(n, size: n.hasPrefix("chevron") ? 12 : 16, color: DT.ink3, in: r)
        case .picture(let n): MDraw.icon(n, size: 22, color: DT.ink3, in: r)
        case .drawing(let n, let own):
            MDraw.icon(n, size: 20, color: DT.ink, in: r)
            guard let own else { return }
            DT.own(own).setFill()
            NSBezierPath(ovalIn: NSRect(x: r.midX + 4, y: r.midY + 4, width: 7, height: 7)).fill()
        }
    }
    /// A lantern is a dozen paths; a list shows the same few states again and again.
    private static var lanterns: [String: CGImage] = [:]
    private static func lantern(_ s: LanternState, _ r: NSRect) {
        guard let g = NSGraphicsContext.current else { return }
        let c = g.cgContext, t = c.userSpaceToDeviceSpaceTransform, k = max(1, max(abs(t.a), abs(t.b)).rounded()), look = NSAppearance.currentDrawing(), z = DT.Size.lantern, room: CGFloat = 2
        let key = "\(s.rawValue)|\(k)|\(look.isDarkArt)|\(HighContrast.on)", side = z + room * 2
        if lanterns[key] == nil {
            lanterns[key] = ArtCanvas.image(CGSize(width: side, height: side), scale: k) { c in
                let was = NSGraphicsContext.current
                NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
                MMark.paint(.lantern(s), in: NSRect(x: room, y: room, width: z, height: z), size: z)
                NSGraphicsContext.current = was
            }
        }
        guard let img = lanterns[key] else { return }
        let x = ((r.midX - side / 2) * k).rounded(.down) / k, y = ((r.midY - side / 2) * k).rounded(.down) / k
        c.saveGState()
        // the row counts downwards, a picture upwards
        c.translateBy(x: x, y: y + side)
        c.scaleBy(x: 1, y: -1)
        c.draw(img, in: CGRect(x: 0, y: 0, width: side, height: side))
        c.restoreGState()
    }

    // The list says which row the pointer is on: two lit rows would be one too many.
    override var lightsUp: Bool { false }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { onMenu?(); return }
        super.mouseDown(with: event)
    }
    override func rightMouseDown(with event: NSEvent) { onMenu?() }
    override func accessibilityValue() -> Any? { row?.spoken.isEmpty == false ? [subtitle].compactMap { $0 }.joined() : super.accessibilityValue() }
}

/// The first time a drawing or an icon is needed it is worked out from its paths, a third of a millisecond each: too much
/// for a letter that brings a screenful of new rows. So they are drawn once ahead, one a turn, after ⌘K was first made.
@MainActor enum PaletteWarm {
    private static var left: [PaletteRow.Lead]?
    static var isDone: Bool { left?.isEmpty == true }

    static func begin(_ leads: [PaletteRow.Lead], in view: NSView) {
        guard left == nil, let scale = view.window?.backingScaleFactor else { return }
        left = leads
        // The strong letters of what was found, and the signs around words: a font costs most the first time.
        paint(scale, view.effectiveAppearance) {
            let all = "abcdefghijklmnopqrstuvwxyz ABCDEFGHIJKLMNOPQRSTUVWXYZ 0123456789 “”‘’…/~-_.#⌘⇧⌥⌃↩"
            for f in [DT.font(.body), DT.font(.footnote)] {
                MDraw.words(all, marked: [NSRange(location: 0, length: all.utf16.count / 2)], in: NSRect(x: 0, y: 0, width: 2000, height: 24), font: f, strong: DT.font(.body, .semibold), color: DT.ink2, markedColor: DT.ink)
            }
            MDraw.words(all, in: NSRect(x: 0, y: 0, width: 2000, height: 24), font: DT.tabular(.footnote), color: DT.ink3)
        }
        DispatchQueue.main.async { [look = view.effectiveAppearance] in MainActor.assumeIsolated { next(scale, look) } }
    }
    private static func paint(_ scale: CGFloat, _ look: NSAppearance, _ body: () -> Void) {
        look.performAsCurrentDrawingAppearance {
            _ = ArtCanvas.image(CGSize(width: 24, height: 24), scale: scale) { c in
                let was = NSGraphicsContext.current
                NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
                body()
                NSGraphicsContext.current = was
            }
        }
    }
    private static func next(_ scale: CGFloat, _ look: NSAppearance) {
        guard let l = left?.popLast() else { return }
        paint(scale, look) { PaletteRowView.paint(l, in: NSRect(x: 0, y: 0, width: 24, height: 24)) }
        DispatchQueue.main.async { MainActor.assumeIsolated { next(scale, look) } }
    }
}

/// The list goes on past its edge.
@MainActor final class PaletteFade: NSView {
    private let down: Bool
    init(down: Bool) { self.down = down; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { DT.rising(DT.pop)?.draw(in: bounds, angle: down ? 90 : -90) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}
