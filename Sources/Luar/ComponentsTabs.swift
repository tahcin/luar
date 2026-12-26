import AppKit

// Tab strip, selection stack and pane header (house rules: Components.swift).

// MARK: - Tab strip (side panel)

/// The side panel's page switcher: icon-only 28 pt tabs, 4 pt apart, the selected one in the selection
/// wash. Titles are tooltips and accessibility labels; a tab can carry a status badge.
final class MTabStrip: NSView {
    struct Item { let id: String; let title: String; let symbol: String }

    private(set) var items: [Item]
    var selectedID: String? {
        didSet {
            tabs.forEach { $0.isSelected = $0.accessibilityIdentifier() == selectedID }
            placeIndicator(animated: selectedID != oldValue && oldValue != nil)
        }
    }
    var onSelect: ((String) -> Void)?
    private var tabs: [MIconButton] = []
    /// The selection wash, sliding between tabs (spec 9b.7, about 160 ms; jumps under Reduce Motion).
    private let indicator = MLayerView(fill: DT.sel, radius: DT.Radius.control)

    init(_ items: [Item], selected: String? = nil, onSelect: ((String) -> Void)? = nil) {
        self.items = items
        self.onSelect = onSelect
        super.init(frame: .zero)
        addSubview(indicator)
        tabs = items.map { item in
            let b = MIconButton(item.symbol, label: item.title, size: .toolbar)
            b.drawsSelection = false
            b.setAccessibilityIdentifier(item.id)
            b.accessibilityRoleValue = .radioButton
            b.onClick = { [weak self] in
                self?.selectedID = item.id
                self?.onSelect?(item.id)
            }
            addSubview(b)
            return b
        }
        defer { selectedID = selected ?? items.first?.id }
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func setBadge(_ color: NSColor?, for id: String) {
        tabs.first { $0.accessibilityIdentifier() == id }?.badge = color
    }

    override var intrinsicContentSize: NSSize {
        let n = CGFloat(tabs.count)
        return NSSize(width: n * DT.Size.iconButton + max(0, n - 1) * DT.Space.s4, height: DT.Size.paneHeader)
    }

    override func layout() {
        super.layout()
        let s = DT.Size.iconButton
        for (i, t) in tabs.enumerated() {
            t.frame = NSRect(x: CGFloat(i) * (s + DT.Space.s4), y: (bounds.height - s) / 2, width: s, height: s)
        }
        placeIndicator(animated: false)
    }

    private func placeIndicator(animated: Bool) {
        guard let tab = tabs.first(where: { $0.accessibilityIdentifier() == selectedID }) else { indicator.isHidden = true; return }
        indicator.isHidden = false
        if animated { MMotion.slide(indicator, to: tab.frame) } else if indicator.frame != tab.frame { indicator.frame = tab.frame }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .tabGroup }
}

/// A row of icon buttons (a horizontal NSStackView) with one selection wash that slides between them,
/// like MTabStrip's (spec 9b.7; jumps under Reduce Motion): the title bar's side-panel page icons. Buttons
/// set `drawsSelection = false` and keep `isSelected` for their ink and accessibility; `selectedView` says
/// which one the wash sits under (nil: none).
final class MSelectionStack: NSStackView {
    private let indicator = MLayerView(fill: DT.sel, radius: DT.Radius.control)

    weak var selectedView: NSView? {
        didSet { if selectedView !== oldValue { place(animated: oldValue != nil && selectedView != nil) } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        indicator.isHidden = true
        addSubview(indicator, positioned: .below, relativeTo: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        place(animated: false)
    }

    private func place(animated: Bool) {
        guard let v = selectedView, v.superview === self, !v.isHidden else { indicator.isHidden = true; return }
        indicator.isHidden = false
        if animated { MMotion.slide(indicator, to: v.frame) } else if indicator.frame != v.frame { indicator.frame = v.frame }
    }
}

// MARK: - Pane header

/// The strip over a terminal pane or a side-panel page: 32 pt, a status glyph, title (footnote semibold),
/// muted subtitle, trailing accessories (chips, row-size icon buttons). Hairline under it.
final class MPaneHeader: NSView {
    var title: String { didSet { needsDisplay = true; if hidesOverflow, title != oldValue { needsLayout = true } } }
    var subtitle: String? { didSet { needsDisplay = true; if hidesOverflow, subtitle != oldValue { needsLayout = true } } }
    /// The subtitle is a path: truncate it in the middle so the folder and the file name both stay.
    var subtitleIsPath = false { didSet { needsDisplay = true } }
    /// A change crossfades over 160 ms (spec 9b.7, "Status changes").
    var status: MStatus? { didSet { if status != oldValue { MMotion.crossfade(self); needsDisplay = true } } }
    var accessories: [NSView] = [] { didSet { oldValue.forEach { $0.removeFromSuperview() }; accessories.forEach(addSubview); needsLayout = true } }
    /// The gap between accessories: 4 (§4 "Trailing accessories"). A header whose accessories are groups of
    /// their own (a terminal pane's git chips | account | close) sets 8, so the groups read apart while the
    /// chips inside a group stay 4 apart.
    var accessorySpacing: CGFloat = DT.Space.s4 { didSet { if accessorySpacing != oldValue { needsLayout = true } } }
    var showsDivider = true { didSet { needsDisplay = true } }
    /// The header of a pane that doesn't have focus (split stage): title in the secondary ink, so the
    /// focused pane's full-ink title is the focus signal, with no ring (review r5 finding 22).
    var isInactive = false { didSet { if isInactive != oldValue { needsDisplay = true } } }
    /// Extra room at both ends, for a header laid on a wider surface (a sheet body's 24 pt line) so its
    /// content lines up with the content below. The divider still spans the full width.
    var contentInset: CGFloat = .zero { didSet { if contentInset != oldValue { needsLayout = true; needsDisplay = true } } }

    init(_ title: String, subtitle: String? = nil, status: MStatus? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.status = status
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: DT.Size.paneHeader) }

    /// The title and subtitle keep at least this much room together (or their whole width when shorter): the accessories give way
    /// first (QA B-4, "name first"). Opt-in (`hidesOverflow`): the owner compacts them in `fitAccessories`, and
    /// whatever still doesn't fit is hidden, leftmost first, so an accessory never covers the title or the
    /// status dot. Owners that hide accessories themselves leave it off.
    var hidesOverflow = false
    var minTitleWidth: CGFloat = DT.Space.s16 * 5
    /// Called in layout with the width the accessories may take; the owner makes them smaller if it can
    /// (an account chip down to its avatar). Must be cheap and give the same result for the same width.
    var fitAccessories: ((CGFloat) -> Void)?
    /// Where the leftmost laid-out accessory starts (the title runs up to it).
    private var accessoriesMinX: CGFloat?

    /// The width the accessories may use beside the status slot and the title's minimum.
    private var accessoryRoom: CGFloat {
        let lead = DT.Space.s8 + contentInset + (status == nil ? 0 : DT.Size.leadingSlot + DT.Space.s4)
        // The name and its subtitle (the folder) keep their room together: chips give way before either truncates (SW-10).
        let named = MDraw.size(title, DT.font(.footnote, .semibold)).width
            + (subtitle.map { DT.Space.s8 + MDraw.size($0, DT.font(.footnote)).width } ?? 0)
        let titleMin = min(named, minTitleWidth)
        return bounds.width - contentInset - DT.Space.s4 - lead - titleMin - DT.Space.s8
    }

    override func layout() {
        super.layout()
        let right = bounds.width - DT.Space.s4 - contentInset
        var limit = -CGFloat.greatestFiniteMagnitude
        if hidesOverflow {
            let room = accessoryRoom
            fitAccessories?(room)
            limit = right - room
        }
        var x = right
        var full = false
        for v in accessories.reversed() {
            let s = v.intrinsicContentSize
            // Right to left: once one doesn't fit, it and everything left of it hide.
            if hidesOverflow {
                full = full || x - s.width < limit
                if v.isHidden != full { v.isHidden = full }
                if full { continue }
            }
            v.frame = NSRect(x: x - s.width, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
            x -= s.width + accessorySpacing
        }
        let edge: CGFloat? = x < right ? x + accessorySpacing : nil
        if edge != accessoriesMinX { accessoriesMinX = edge; needsDisplay = true }
    }

    /// On paper: a header speaks in one of three voices. The pane you are in: its title in ink. Another one: quieter (`isInactive`).
    /// One that waits for you or stopped: warm all over, and in ink again, wherever you are.
    var wantsYou: Bool { status == .waiting || status == .exited }
    private func paintPaper() {
        let r = bounds, warm = wantsYou, quiet = isInactive && !warm
        if warm { DT.needsSoft.setFill(); r.fill() }
        var x = DT.Space.s8 + contentInset
        if let status {
            MStatusDot.draw(status, in: NSRect(x: x, y: 0, width: DT.Size.lantern, height: r.height))
            x += DT.Size.lantern + DT.Space.s8
        }
        let right = (accessoriesMinX ?? r.width - contentInset) - DT.Space.s8
        let w = MDraw.words(title, in: NSRect(x: x, y: 0, width: max(0, right - x), height: r.height), font: DT.font(.body, quiet ? .medium : .semibold), color: quiet ? DT.ink2 : DT.ink, overflow: .fade)
        guard let subtitle else { return }
        let sx = x + ceil(w) + DT.Space.s8
        MDraw.words(subtitle, in: NSRect(x: sx, y: 0, width: max(0, right - sx), height: r.height), font: DT.font(.footnote), color: warm ? DT.ink2 : DT.ink3,
                    overflow: subtitleIsPath ? .middle : .fade)
    }

    override func draw(_ dirtyRect: NSRect) {
        if Look.paper { paintPaper(); return }
        var x = DT.Space.s8 + contentInset
        if let status {
            MStatusDot.draw(status, in: NSRect(x: x, y: (bounds.height - DT.Size.leadingSlot) / 2, width: DT.Size.leadingSlot, height: DT.Size.leadingSlot))
            x += DT.Size.leadingSlot + DT.Space.s4
        } else {
            // Same x as the status slot, so a header reads the same with or without a dot; in the side
            // panel (contentInset 8) that is the 16 pt line of the list text below (review r3 P2-2).
            x = DT.Space.s8 + contentInset
        }
        let right = (accessoriesMinX ?? bounds.width - contentInset) - DT.Space.s8
        let tw = MDraw.text(title, in: NSRect(x: x, y: 0, width: max(0, right - x), height: bounds.height), font: DT.font(.footnote, .semibold), color: isInactive ? DT.muted : DT.text)
        if let subtitle {
            let sx = x + tw + DT.Space.s8
            MDraw.text(subtitle, in: NSRect(x: sx, y: 0, width: max(0, right - sx), height: bounds.height), font: DT.font(.footnote), color: DT.muted,
                       middle: subtitleIsPath)
        }
        if showsDivider { DT.line.setFill(); NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill() }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { [title, subtitle, status?.label].compactMap { $0 }.joined(separator: ", ") }
}

// MARK: - Tab bar (on paper)

/// ui.css `ui-tabs`: tabs as words, 28 high with round ends. `folds`: icons, and only the chosen one says its word (the
/// sidebar's Projects, Inbox, Search; the side panel when it is narrow). The chosen tab's ground is a wash on paper and a
/// slip on the desk; it slides to a new choice in 240 ms, and a word opens in 220.
///
///     let tabs = MTabBar([.init("projects", "Projects", icon: "folder"), .init("inbox", "Inbox", icon: "inbox")], folds: true) { id in … }
///     tabs.setCount(2, wants: true, for: "inbox")
@MainActor final class MTabBar: NSView {
    /// `tip`: what the tooltip says; without one, a folded tab says its title.
    struct Item { let id, title: String; let icon, tip: String?
        init(_ id: String, _ title: String, icon: String? = nil, tip: String? = nil) { self.id = id; self.title = title; self.icon = icon; self.tip = tip }
    }
    var onSelect: ((String) -> Void)?
    /// The keyboard goes to the chosen tab, with its ring.
    func focusSelected() -> Bool {
        guard let t = tabs.first(where: \.isSelected) ?? tabs.first, let w = window else { return false }
        KeyboardNav.begin()
        return w.makeFirstResponder(t)
    }
    /// Whether only the chosen tab has its word. Changing it moves the tabs together.
    var folds: Bool { didSet { if folds != oldValue { tabs.forEach { $0.folds = folds }; arrange(animated: true) } } }
    var selectedID: String? { didSet { if selectedID != oldValue { choose(animated: oldValue != nil) } } }
    let items: [Item]
    private var tabs: [Tab] = []
    private var ground: MGround?
    private var arranged: CGFloat = -1

    init(_ items: [Item], selected: String? = nil, folds: Bool = false, onSelect: ((String) -> Void)? = nil) {
        self.items = items; self.folds = folds; self.onSelect = onSelect
        super.init(frame: .zero)
        tabs = items.map { item in
            let t = Tab(item)
            t.folds = folds
            t.onClick = { [weak self] in self?.selectedID = item.id; self?.onSelect?(item.id) }
            t.onArrow = { [weak self] in self?.step($0) }
            addSubview(t)
            return t
        }
        selectedID = selected ?? items.first?.id
        choose(animated: false)
        setContentHuggingPriority(.required, for: .vertical)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// A number beside a tab's word, in the accent when it counts what wants you.
    func setCount(_ n: Int, wants: Bool = false, for id: String) {
        guard let t = tabs.first(where: { $0.item.id == id }), t.count != n || t.wants != wants else { return }
        t.count = n; t.wants = wants
        arrange(animated: true)
    }
    /// Words beside a tab's own instead of a number ("3/5"). `spoken`: how VoiceOver says them.
    func setNote(_ text: String?, spoken: String? = nil, for id: String) {
        guard let t = tabs.first(where: { $0.item.id == id }), t.note != text || t.spoken != spoken else { return }
        t.spoken = spoken; t.note = text
        arrange(animated: true)
    }
    /// Something new waits behind the tab: a dot after its word, or at the corner of its icon. `spoken`: what; nil: nothing.
    func setNews(_ spoken: String?, for id: String) {
        guard let t = tabs.first(where: { $0.item.id == id }), t.news != spoken else { return }
        t.news = spoken
        arrange(animated: true)
    }
    /// How wide the bar is with every tab's word showing: whoever has less room folds it.
    var wholeWidth: CGFloat { tabs.reduce(CGFloat(0)) { $0 + $1.wholeWidth } + DT.Space.s2 * CGFloat(max(0, tabs.count - 1)) }
    /// For the catalogue, and a tab that can't be opened right now.
    func tab(_ id: String) -> MInteractiveView? { tabs.first { $0.item.id == id } }

    private func step(_ d: Int) {
        guard let i = items.firstIndex(where: { $0.id == selectedID }) else { return }
        let n = max(0, min(items.count - 1, i + d))
        guard n != i else { return }
        selectedID = items[n].id
        onSelect?(items[n].id)
        window?.makeFirstResponder(tabs[n])
    }
    private func choose(animated: Bool) {
        for t in tabs { t.isSelected = t.item.id == selectedID }
        arrange(animated: animated)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: tabs.reduce(CGFloat(0)) { $0 + $1.width } + DT.Space.s2 * CGFloat(max(0, tabs.count - 1)), height: DT.Size.control)
    }
    override func layout() { super.layout(); arrange(animated: false) }

    /// Where every tab goes. Tabs keep their own drawing, so going to a new place is a move of layers; the word that
    /// opens fades in where it will stand.
    private func arrange(animated: Bool) {
        var x: CGFloat = 0
        let h = DT.Size.control, y = max(0, (bounds.height - h) / 2)
        for t in tabs {
            let f = NSRect(x: x, y: y, width: t.width, height: h), was = t.frame
            if was != f {
                t.frame = f
                if animated, !was.isEmpty, was.minX != f.minX { MMotion.arriveFrom(t, dx: was.minX - f.minX, duration: DT.Motion.move) }
            }
            x += f.width + DT.Space.s2
        }
        invalidateIntrinsicContentSize()
        guard let t = tabs.first(where: \.isSelected) else { ground?.removeFromSuperview(); ground = nil; return }
        let desk = groundBelow == .desk
        let skin = desk ? PaperSkin.slip(h / 2) : PaperSkin(fill: .press, radius: h / 2)
        let g = ground ?? MGround(skin)
        g.skin = skin
        if g.superview == nil { addSubview(g, positioned: .below, relativeTo: nil); g.put(on: t.frame) } else { g.put(on: t.frame, over: animated ? DT.Motion.slow : nil) }
        ground = g
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); arrange(animated: false) }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .tabGroup }

    final class Tab: MInteractiveView {
        let item: Item
        var count = 0 { didSet { needsDisplay = true; say() } }
        var wants = false { didSet { needsDisplay = true; say() } }
        var note: String? { didSet { needsDisplay = true; say() } }
        var spoken: String?
        var news: String? { didSet { needsDisplay = true; say() } }
        private var dotRoom: CGFloat { news != nil && showsWord ? 5 + DT.Space.s6 : 0 }
        var folds = false { didSet { if folds != oldValue { wordMoved() } } }
        var onArrow: ((Int) -> Void)?
        init(_ item: Item) {
            self.item = item
            super.init(frame: .zero)
            accessibilityRoleValue = .radioButton
            setAccessibilityIdentifier(item.id)
            say()
        }
        required init?(coder: NSCoder) { fatalError() }
        private func say() {
            accessibilityText = note.map { "\(item.title), \(spoken ?? $0)" } ?? (count > 0 ? "\(item.title), \(count)\(wants ? " need you" : "")" : item.title) + (news.map { ", \($0)" } ?? "")
            toolTip = item.tip ?? (folds && !isSelected ? item.title : nil)
        }

        private var font: NSFont { DT.font(.footnote, .medium) }
        private var showsWord: Bool { !folds || isSelected || item.icon == nil }
        private var showsIcon: Bool { folds && item.icon != nil }
        private var pad: CGFloat { folds && isSelected ? DT.Space.s12 : DT.Space.s8 }
        private var hasCount: Bool { count > 0 || note != nil }
        private var showsCount: Bool { hasCount && (!folds || isSelected || wants) }
        private var number: String { note ?? (count > 99 ? "99+" : "\(count)") }
        private var numberFont: NSFont { wants ? DT.tabular(.caption, .medium) : DT.tabular(.footnote) }
        private var numberWidth: CGFloat { let w = MType.width(number, numberFont); return wants ? max(DT.Size.counter, w + DT.Space.s8) : w }
        var width: CGFloat {
            var parts: [CGFloat] = []
            if showsIcon { parts.append(16) }
            if showsWord { parts.append(MType.width(item.title, font)) }
            if showsCount { parts.append(numberWidth) }
            return pad * 2 + dotRoom + parts.reduce(0, +) + DT.Space.s6 * CGFloat(max(0, parts.count - 1))
        }

        var wholeWidth: CGFloat { DT.Space.s8 * 2 + MType.width(item.title, font) + (hasCount ? DT.Space.s6 + numberWidth : 0) + (news == nil ? 0 : 5 + DT.Space.s6) }

        override var washRadius: CGFloat { DT.Size.control / 2 }
        override var pressScale: CGFloat { DT.Motion.pressScale }
        override func stateWash() -> DT.Wash? { isHovered && !isSelected ? .hover : nil }
        override func selectionChanged() { wordMoved() }
        private func wordMoved() { MMotion.crossfade(self, duration: DT.Motion.slide); needsDisplay = true; say() }
        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 123: onArrow?(-1)
            case 124: onArrow?(1)
            default: super.keyDown(with: event)
            }
        }
        override func draw(_ dirtyRect: NSRect) {
            guard let c = NSGraphicsContext.current?.cgContext else { return }
            c.saveGState()
            defer { c.restoreGState() }
            shrinkForPress()
            let r = bounds, colour = ink(isSelected || isHovered ? DT.ink : DT.ink3)
            if isEnabled, !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: washRadius, fill: w.color) }
            var x = pad
            if showsIcon, let i = item.icon { MDraw.icon(i, size: 16, color: colour, in: NSRect(x: x, y: 0, width: 16, height: r.height)); x += 16 + DT.Space.s6 }
            if showsWord { x += (MDraw.words(item.title, in: NSRect(x: x, y: 0, width: max(0, r.width - x), height: r.height), font: font, color: colour)).rounded() + DT.Space.s6 }
            if news != nil {
                DT.ink.setFill()
                let at = showsWord ? NSRect(x: r.width - pad - 5, y: r.midY - 2.5, width: 5, height: 5) : NSRect(x: pad + 13, y: r.midY - 9, width: 5, height: 5)
                NSBezierPath(ovalIn: at).fill()
            }
            guard showsCount else { return }
            let k = NSRect(x: x, y: (r.height - DT.Size.counter) / 2, width: numberWidth, height: DT.Size.counter)
            if wants { MDraw.shape(k, radius: DT.Size.counter / 2, fill: DT.needsSoft) }
            MDraw.words(number, in: k, font: numberFont, color: ink(wants ? DT.needs : DT.ink3), align: .center, line: DT.Size.counter)
        }
        override func accessibilityValue() -> Any? { isSelected ? 1 : 0 }
    }
}
