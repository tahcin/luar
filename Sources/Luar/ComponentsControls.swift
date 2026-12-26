import AppKit

// Segmented control, toggle and checkbox (house rules: Components.swift).

// MARK: - Segmented control

/// A few mutually exclusive choices (filters, chart metric, theme). 28 pt track in the quiet wash with an
/// 8 pt shape; the selected segment is a raised thumb, concentric at 6 pt, that slides to a new choice
/// (spec 9b.7; a critically damped spring, about 160 ms; it jumps under Reduce Motion).
///
/// On paper: a segment may be an icon instead of its word, with a count and a tooltip (the sidebar's Projects / Inbox switch).
/// Its title is always what VoiceOver says.
///
///     let views = MSegmented([.init("Projects", icon: "folder"), .init("Inbox", icon: "inbox", tip: "Inbox: needs you, working, done")]) { i in … }
///     views.setCount(2, wants: true, at: 1)
final class MSegmented: NSView {
    struct Part {
        var title: String
        /// In place of the word; `words`: beside it.
        var icon: String?
        var words: Bool
        /// The tooltip; an icon by itself has its title for one.
        var tip: String?
        var count = 0
        /// The count is of what wants you, so it stands in the accent.
        var wants = false
        /// An account's ring or a drawing in front of the word, 20 wide.
        var lead: NSView?
        /// The icon moves once when it is chosen (`LiveIcon`).
        var lives = false
        init(_ title: String, icon: String? = nil, words: Bool? = nil, tip: String? = nil, lives: Bool = false) {
            self.lives = lives; self.title = title; self.icon = icon; self.words = words ?? (icon == nil); self.tip = tip ?? (icon != nil && words != true ? title : nil)
        }
    }
    var items: [String] { get { parts.map(\.title) } set { parts = newValue.map { Part($0) } } }
    var parts: [Part] { didSet { rebuild() } }
    var selectedIndex: Int {
        didSet {
            segments.enumerated().forEach { $0.element.isSelected = $0.offset == selectedIndex }
            placeThumb(animated: selectedIndex != oldValue)
        }
    }
    var onChange: ((Int) -> Void)?
    private var segments: [Segment] = []
    static let inset: CGFloat = 2
    /// The selected segment's raised shape, under the segments' labels.
    private let thumb = MLayerView(fill: DT.panel, border: DT.line, radius: DT.Radius.concentric(DT.Radius.control, inset: MSegmented.inset))
    /// Luar's: a small piece of paper that slides to the new choice, as a tab's ground does.
    private let paper: MGround? = Look.paper ? MGround(.thumb(DT.Radius.tile)) : nil
    private static let gap = DT.look(0, DT.Space.s2)
    /// On paper: a choice that can't be made right now.
    var disabled: Set<Int> = [] { didSet { for (i, s) in segments.enumerated() { s.isEnabled = !disabled.contains(i) } } }

    convenience init(_ items: [String], selected: Int = 0, onChange: ((Int) -> Void)? = nil) {
        self.init(items.map { Part($0) }, selected: selected, onChange: onChange)
    }

    init(_ parts: [Part], selected: Int = 0, onChange: ((Int) -> Void)? = nil) {
        self.parts = parts
        selectedIndex = selected
        self.onChange = onChange
        super.init(frame: .zero)
        addSubview(paper ?? thumb)
        rebuild()
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func rebuild() {
        segments.forEach { $0.removeFromSuperview() }
        segments = parts.enumerated().map { i, t in
            let s = Segment(t)
            s.isSelected = i == selectedIndex
            s.isEnabled = !disabled.contains(i)
            s.onClick = { [weak self] in self?.select(i) }
            s.onArrow = { [weak self] d in
                guard let self else { return }
                let n = max(0, min(self.parts.count - 1, self.selectedIndex + d))
                self.select(n)
                self.window?.makeFirstResponder(self.segments[n])
            }
            addSubview(s)
            return s
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func select(_ i: Int) {
        guard i != selectedIndex else { return }
        selectedIndex = i
        onChange?(i)
    }

    /// Changes one count in place: the segment keeps its focus and its hover, and only its width follows.
    func setCount(_ n: Int, wants: Bool = false, at i: Int) {
        guard segments.indices.contains(i), segments[i].part.count != n || segments[i].part.wants != wants else { return }
        segments[i].part.count = n
        segments[i].part.wants = wants
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// For previews.
    func segment(_ i: Int) -> MInteractiveView { segments[i] }

    /// The middle of the chosen icon, and of the count there is: they are the rail's switch as well, and travel to it.
    var spots: (icon: NSPoint, count: NSPoint)? {
        layoutSubtreeIfNeeded()
        guard segments.indices.contains(selectedIndex) else { return nil }
        let s = segments[selectedIndex], n = segments.first { $0.part.count > 0 } ?? s
        return (convert(s.iconSpot, from: s), convert(n.countSpot, from: n))
    }
    /// They are on their way there or back: here is only what they stand on.
    var lent = false { didSet { if lent != oldValue { for (i, s) in segments.enumerated() { s.lends = (lent && i == selectedIndex, lent) } } } }

    override var intrinsicContentSize: NSSize {
        NSSize(width: segments.reduce(Self.inset * 2) { $0 + $1.intrinsicContentSize.width } + Self.gap * CGFloat(max(0, segments.count - 1)), height: DT.Size.control)
    }

    override func layout() {
        super.layout()
        var x = Self.inset
        for s in segments {
            let w = s.intrinsicContentSize.width
            s.frame = NSRect(x: x, y: Self.inset, width: w, height: bounds.height - Self.inset * 2)
            x += w + Self.gap
        }
        placeThumb(animated: false)
    }

    private func placeThumb(animated: Bool) {
        if let paper {
            guard segments.indices.contains(selectedIndex) else { paper.isHidden = true; return }
            paper.isHidden = false
            guard paper.frame != paper.frame(on: segments[selectedIndex].frame) else { return }
            paper.put(on: segments[selectedIndex].frame, over: animated ? DT.Motion.turn : nil)
            return
        }
        guard segments.indices.contains(selectedIndex) else { thumb.isHidden = true; return }
        thumb.isHidden = false
        let f = segments[selectedIndex].frame
        if animated { MMotion.slide(thumb, to: f) } else if thumb.frame != f { thumb.frame = f }
    }

    override func draw(_ dirtyRect: NSRect) {
        MDraw.shape(bounds, radius: DT.Radius.control, fill: DT.look(DT.wash, DT.hover))
        MDraw.outline(bounds, radius: DT.Radius.control)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioGroup }

    private final class Segment: MInteractiveView {
        var part: Part { didSet { needsDisplay = true; say() } }
        var title: String { part.title }
        var onArrow: ((Int) -> Void)?
        init(_ part: Part) {
            self.part = part
            super.init(frame: .zero)
            accessibilityRoleValue = .radioButton
            say()
            if let lead = part.lead { lead.setAccessibilityElement(false); addSubview(lead) }
            if Look.paper, part.lives, let name = part.icon { let i = LiveIcon(name, ink: iconInk); live = i; addSubview(i) }
        }
        private var live: LiveIcon?
        var lends = (icon: false, count: false) { didSet { live?.isHidden = lends.icon; needsDisplay = true } }
        var iconSpot: NSPoint { NSPoint(x: pad + 8, y: bounds.midY) }
        var countSpot: NSPoint { NSPoint(x: bounds.maxX - pad - numberWidth / 2, y: bounds.midY) }
        private var iconInk: NSColor { ink(isSelected || isHovered ? DT.ink : DT.ink2) }
        override func selectionChanged() { super.selectionChanged(); live?.set(ink: iconInk, isSelected ? .plays : .rests) }
        override func hoverChanged() { super.hoverChanged(); live?.set(ink: iconInk, over: DT.Motion.fast) }
        override var isEnabled: Bool { didSet { live?.set(ink: iconInk, over: DT.Motion.fast) } }
        override func layout() {
            super.layout()
            live?.frame = NSRect(x: pad + (part.lead.map { $0.intrinsicContentSize.width + gap } ?? 0), y: 0, width: 16, height: bounds.height)
            guard let lead = part.lead else { return }
            let s = lead.intrinsicContentSize
            lead.frame = NSRect(x: pad, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
        }
        private func say() {
            accessibilityText = part.count > 0 ? "\(title), \(part.count)\(part.wants ? " need you" : "")" : title
            if let tip = part.tip { toolTip = tip }
        }
        // On paper: 8 at the sides around a word, 6 around an icon
        private var showsWord: Bool { part.words || part.icon == nil }
        private var pad: CGFloat { showsWord ? DT.Space.s8 : DT.Space.s6 }
        private var gap: CGFloat { showsWord ? DT.Space.s6 : DT.Space.s4 }
        private var number: String { part.count > 99 ? "99+" : "\(part.count)" }
        private var numberFont: NSFont { part.wants ? DT.tabular(.caption, .medium) : DT.tabular(.footnote) }
        private var numberWidth: CGFloat { let w = MType.width(number, numberFont); return part.wants ? max(DT.Size.counter, w + DT.Space.s8) : w }
        private var paperWidth: CGFloat {
            var w: [CGFloat] = []
            if let lead = part.lead { w.append(lead.intrinsicContentSize.width) }
            if part.icon != nil { w.append(16) }
            if showsWord { w.append(MType.width(title, DT.font(.footnote, .medium))) }
            if part.count > 0 { w.append(numberWidth) }
            return pad * 2 + w.reduce(0, +) + gap * CGFloat(max(0, w.count - 1))
        }
        private func paintPaper() {
            let colour = iconInk, h = bounds.height
            var x = pad
            if let lead = part.lead { x += lead.intrinsicContentSize.width + gap }
            if let icon = part.icon { if live == nil { MDraw.icon(icon, size: 16, color: colour, in: NSRect(x: x, y: 0, width: 16, height: h)) }; x += 16 + gap }
            if showsWord {
                x += MDraw.words(title, in: NSRect(x: x, y: 0, width: max(0, bounds.width - x), height: h), font: DT.font(.footnote, .medium), color: colour).rounded() + gap
            }
            guard part.count > 0, !lends.count else { return }
            let k = NSRect(x: x, y: (h - DT.Size.counter) / 2, width: numberWidth, height: DT.Size.counter)
            if part.wants { MDraw.shape(k, radius: DT.Size.counter / 2, fill: DT.needsSoft) }
            MDraw.words(number, in: k, font: numberFont, color: ink(part.wants ? DT.needs : DT.ink3), align: .center, line: DT.Size.counter)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize {
            if Look.paper { return NSSize(width: paperWidth, height: DT.Size.control - MSegmented.inset * 2) }
            return NSSize(width: MDraw.size(title, DT.font(.body, .medium)).width + DT.Space.s12 * 2, height: DT.Size.control - MSegmented.inset * 2)
        }
        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 123: onArrow?(-1)
            case 124: onArrow?(1)
            default: super.keyDown(with: event)
            }
        }
        override var washRadius: CGFloat { DT.Radius.concentric(DT.Radius.control, inset: MSegmented.inset) }
        override func stateWash() -> DT.Wash? { isSelected || Look.paper ? nil : looksPressed ? .pressed : isHovered ? .hover : nil }
        override func draw(_ dirtyRect: NSRect) {
            // The selected look is MSegmented's sliding thumb, under this label.
            if Look.paper { paintPaper(); return }
            let radius = washRadius
            if isEnabled, !washIsLayer, let w = stateWash() { MDraw.shape(bounds, radius: radius, fill: w.color) }
            MDraw.text(title, in: bounds, font: DT.font(.body, .medium), color: ink(isSelected ? DT.text : DT.muted), align: .center)
            if showsFocus { MDraw.focusRing(bounds, radius: radius) }
        }
        override func accessibilityValue() -> Any? { isSelected ? 1 : 0 }
    }
}

// MARK: - Toggle

/// An on/off switch: 32 × 18 pill. Off is the pressed wash (line2 on hover), on is clay; a white knob that
/// slides across (spec 9b.7: a critically damped spring, about 160 ms) while the clay fades in under it.
/// Tracks, knob and focus ring are MLayerViews, so the motion is pure compositing; Reduce Motion keeps the
/// colour fade and the knob jumps.
final class MToggle: MInteractiveView {
    var isOn: Bool { didSet { if isOn != oldValue { syncParts(animated: true) } } }
    var onChange: ((Bool) -> Void)?

    private let offTrack = MLayerView()
    private let onTrack = MLayerView(fill: DT.accent)
    private let knob = MLayerView(border: DT.look(DT.line, nil))
    private let ring = RingView()

    init(isOn: Bool = false, label: String, onChange: ((Bool) -> Void)? = nil) {
        self.isOn = isOn
        self.onChange = onChange
        super.init(frame: .zero)
        accessibilityText = label
        accessibilityRoleValue = .checkBox
        for v in [offTrack, onTrack, knob] { v.round = true; addSubview(v) }
        knob.borderWidth = 0.5
        ring.owner = self
        addSubview(ring)
        syncParts(animated: false)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: DT.Size.toggleWidth, height: DT.Size.toggleHeight) }

    override var isActionable: Bool { true }

    override func perform() {
        isOn.toggle()
        onChange?(isOn)
        onClick?()
    }

    override var isEnabled: Bool { didSet { if isEnabled != oldValue { syncColours() } } }
    override var isPressed: Bool { didSet { if Look.paper, isPressed != oldValue, !bounds.isEmpty { MMotion.slide(knob, to: knobFrame, duration: DT.Motion.press) } } }
    override var focusRadius: CGFloat? { bounds.height / 2 }
    override func hoverChanged() {
        super.hoverChanged()
        if Look.paper { MMotion.crossfade(isOn ? onTrack : offTrack, duration: DT.Motion.slide); syncColours(); return }
        MMotion.crossfade(offTrack, duration: isHovered ? DT.Motion.fast : DT.Motion.quick)
        syncColours()
    }
    // The ring view draws the focus state; anything that asks this control to redraw asks it too.
    override var needsDisplay: Bool { didSet { if needsDisplay { ring.needsDisplay = true } } }

    private var knobFrame: NSRect {
        let r = bounds, k = r.height - 4
        // On paper: it gives a little under the finger, towards the middle.
        if Look.paper, isPressed { return NSRect(x: isOn ? r.maxX - k - 5 : 2, y: 2, width: k + 3, height: k) }
        return NSRect(x: isOn ? r.maxX - k - 2 : 2, y: 2, width: k, height: k)
    }

    override func layout() {
        super.layout()
        for v in [offTrack, onTrack, ring] as [NSView] where v.frame != bounds { v.frame = bounds }
        if knob.frame != knobFrame { knob.frame = knobFrame }
    }

    private func syncColours() {
        if Look.paper {
            func dim(_ c: NSColor) -> NSColor { isEnabled ? c : c.withAlphaComponent(DT.disabledAlpha) }
            offTrack.fill = dim(isHovered && !isOn ? DT.ink3 : DT.ink4)
            onTrack.fill = dim(isHovered && isOn ? DT.ink2 : DT.ink)
            knob.fill = DT.sheet
            // one ground at a time when it is see-through
            offTrack.isHidden = !isEnabled && isOn
            return
        }
        let off: NSColor = isHovered ? DT.line2 : DT.pressed
        offTrack.fill = isEnabled ? off : off.withAlphaComponent(DT.disabledAlpha * 0.6)
        onTrack.fill = isEnabled ? DT.accent : DT.accent.withAlphaComponent(DT.disabledAlpha * 0.6)
        knob.fill = isEnabled ? DT.knob : DT.knob.withAlphaComponent(0.7)
    }

    private func syncParts(animated: Bool) {
        syncColours()
        let go = animated && MMotion.canAnimate(self)
        if go { MMotion.slide(knob, to: knobFrame) } else if !bounds.isEmpty { knob.frame = knobFrame }
        guard let layer = onTrack.layer, go else {
            onTrack.layer?.removeAnimation(forKey: "luar.track")
            onTrack.isHidden = !isOn
            return
        }
        // A hidden track is settled off, whatever its model opacity says.
        let from: Any = onTrack.isHidden ? Float(0) : MMotion.current(layer, "opacity") ?? Float(isOn ? 0 : 1)
        onTrack.isHidden = false
        let on = isOn
        MMotion.run(layer, "opacity", from: from, to: Float(on ? 1 : 0), duration: DT.Motion.slide, hold: !on,
                    key: "luar.track") { [weak self] in
            // Off and settled: hide the clay track, so off-screen renders (which ignore opacity) match.
            guard let self, !self.isOn else { return }
            self.onTrack.isHidden = true
            self.onTrack.layer?.removeAnimation(forKey: "luar.track")
        }
    }

    /// The 2 pt focus ring, above the tracks and knob, only while navigating by keyboard.
    private final class RingView: NSView {
        weak var owner: MInteractiveView?
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            guard owner?.showsFocus == true else { return }
            MDraw.focusRing(bounds, radius: DT.Radius.pill(bounds.height))
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    override func accessibilityValue() -> Any? { isOn ? 1 : 0 }
}

// MARK: - Checkbox

/// A 16 pt box with 4 pt corners: task lists and settings. Checked is ink with a paper tick.
final class MCheckbox: MInteractiveView {
    var isChecked: Bool { didSet { if isChecked != oldValue, Look.paper { MMotion.crossfade(self, duration: DT.Motion.fast) }; needsDisplay = true } }
    /// On paper: some of what it stands for is ticked: a bar in place of the check.
    var isMixed = false { didSet { if isMixed != oldValue, Look.paper { MMotion.crossfade(self, duration: DT.Motion.fast) }; needsDisplay = true } }
    var onChange: ((Bool) -> Void)?

    init(isChecked: Bool = false, label: String, onChange: ((Bool) -> Void)? = nil) {
        self.isChecked = isChecked
        self.onChange = onChange
        super.init(frame: .zero)
        accessibilityText = label
        accessibilityRoleValue = .checkBox
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: DT.Size.checkbox, height: DT.Size.checkbox) }
    override var focusRadius: CGFloat? { DT.Radius.small }

    override var isActionable: Bool { true }

    override func perform() {
        isChecked.toggle()
        onChange?(isChecked)
        onClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds, radius = DT.Radius.small
        if Look.paper { Self.paint(in: r, isChecked: isChecked, isMixed: isMixed, isHovered: isHovered, ink: ink); return }
        if isChecked {
            MDraw.shape(r, radius: radius, fill: ink(DT.primaryBg))
            MDraw.symbol("checkmark", config: NSImage.SymbolConfiguration(pointSize: 9, weight: .bold), color: DT.primaryFg, in: r)
        } else {
            MDraw.shape(r, radius: radius, fill: isHovered ? DT.hover : DT.panel, stroke: ink(DT.line2))
        }
        if showsFocus { MDraw.focusRing(r, radius: radius) }
    }

    /// On paper: also for a row that paints its own (a session in a long list).
    static func paint(in r: NSRect, isChecked: Bool, isMixed: Bool = false, isHovered: Bool = false, ink: (NSColor) -> NSColor = { $0 }) {
        let radius = DT.Radius.small
        if isChecked || isMixed {
            MDraw.shape(r, radius: radius, fill: ink(DT.tick))
            if isMixed { ink(DT.ink).setFill(); MDraw.rounded(NSRect(x: r.midX - 4, y: r.midY - 0.75, width: 8, height: 1.5), 0.75).fill() }
            else { MDraw.icon("check", size: 11, color: ink(DT.ink), in: r) }
            MDraw.outline(r, radius: radius)
        } else {
            if isHovered { MDraw.shape(r, radius: radius, fill: DT.hover) }
            ink(DT.ink3).setStroke()
            let p = MDraw.rounded(r.insetBy(dx: 0.625, dy: 0.625), radius - 0.625)
            p.lineWidth = 1.25
            p.stroke()
        }
    }

    override func accessibilityValue() -> Any? { isMixed ? 2 : isChecked ? 1 : 0 }
}
