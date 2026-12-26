import AppKit

// The small marks (house rules: Components.swift): chip, counter, avatar, status dot, key cap.

// MARK: - Chip

/// A full pill, 22 pt: status, account, tag, filter. Clickable when `onClick` is set (a filter chip
/// shows `isSelected` with the selection wash).
///
/// `targetHeight` makes the view taller than its pill: a chip in a 28 pt toolbar row (the title bar) or a
/// 24 pt pane-header row keeps the 22 pt pill, drawn centred, while its hit area, hover and press cover the
/// row's control height (DESIGN.md §4 "Hit targets"). The git chips (GitStatus.swift) draw with the same
/// pill (`MChip.drawPill`), so every chip in a header is one style.
///
/// On paper (ui.css `ui-pill`): 20 high, 11 semibold on a quiet ground, a small lantern in front; in the accent only when its
/// state wants you.
final class MChip: MInteractiveView {
    enum Lead {
        case none
        case dot(NSColor)
        case status(MStatus)
        case avatar(Account)
        case symbol(String)
    }
    enum Tone { case neutral, accent, danger, outline }

    var text: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true; accessibilityText = text } }
    var lead: Lead {
        didSet {
            // A status change (working → waiting) crossfades its dot (spec 9b.7, "Status changes").
            if case .status(let a) = oldValue, case .status(let b) = lead, a != b { MMotion.crossfade(self) }
            invalidateIntrinsicContentSize(); needsDisplay = true
        }
    }
    var tone: Tone { didSet { needsDisplay = true } }
    /// A trailing count, e.g. "Touched by Claude 3".
    var count: Int? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// The view's height (and an avatar-only chip's width): the pill's 22, or a row's control height.
    var targetHeight: CGFloat = DT.Size.chip {
        didSet { if targetHeight != oldValue { invalidateIntrinsicContentSize(); needsLayout = true; needsDisplay = true } }
    }

    init(_ text: String, lead: Lead = .none, tone: Tone = .neutral, action: (() -> Void)? = nil) {
        self.text = text
        self.lead = lead
        self.tone = tone
        super.init(frame: .zero)
        onClick = action
        isFocusable = action != nil
        accessibilityText = text
        accessibilityRoleValue = action == nil ? .staticText : .checkBox
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Chip text: footnote medium. Counts and numbers: the tabular cut.
    static var font: NSFont { Look.paper ? DT.font(.caption, .semibold) : DT.font(.footnote, .medium) }
    static var digits: NSFont { Look.paper ? DT.tabular(.caption, .semibold) : DT.tabular(.footnote, .medium) }
    /// Lead (dot, avatar, symbol) ↔ label: 4 + 2 optical.
    static let leadGap = DT.look(DT.Space.s4 + DT.Space.hairline * 2, DT.Space.s4)
    /// Side padding inside the pill.
    static let pad = DT.Space.s8

    /// The 22 pt pill inside a chip view of any height, centred; `width` narrower than the view centres it
    /// horizontally too (an avatar-only chip in a 28 pt target).
    static func pillRect(in bounds: NSRect, width: CGFloat? = nil) -> NSRect {
        let h = min(DT.Size.chip, bounds.height), w = min(width ?? bounds.width, bounds.width)
        return NSRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
    }

    /// The chip's pill: fill or outline by tone, the selection wash when selected, and (off screen) the
    /// state wash. The one chip drawing, shared with the git chips.
    static func drawPill(_ r: NSRect, tone: Tone = .neutral, selected: Bool = false, wash: DT.Wash? = nil) {
        let radius = DT.Radius.pill(r.height)
        if Look.paper {
            MDraw.shape(r, radius: radius, fill: tone == .danger ? DT.needsSoft : selected ? DT.press : DT.sheet2)
            MDraw.outline(r, radius: radius)
            if let wash { MDraw.shape(r, radius: radius, fill: wash.color) }
            return
        }
        let fill: NSColor?, stroke: NSColor?
        switch tone {
        case .neutral: fill = DT.wash; stroke = nil
        case .accent: fill = DT.accent.withAlphaComponent(0.14); stroke = nil
        case .danger: fill = DT.danger.withAlphaComponent(0.12); stroke = nil
        case .outline: fill = nil; stroke = DT.line2
        }
        MDraw.shape(r, radius: radius, fill: selected ? DT.sel : fill, stroke: selected ? DT.line2 : stroke)
        if let wash { MDraw.shape(r, radius: radius, fill: wash.color) }
    }

    private var font: NSFont { Self.font }
    private var leadWidth: CGFloat {
        if Look.paper {
            switch lead {
            case .none: return 0
            case .dot: return DT.Size.statusDot
            case .status, .symbol: return DT.Size.lanternSmall
            case .avatar: return DT.Size.avatarSmall
            }
        }
        switch lead {
        case .none: return 0
        case .dot, .status: return DT.Size.statusDot
        case .avatar: return DT.Size.avatarSmall
        case .symbol(let s): return MDraw.symbolSize(s, config: DT.Icon.inline).width
        }
    }
    /// An avatar sits 3 pt in so it reads as concentric with the pill; everything else starts 8 pt in.
    private var leftPad: CGFloat {
        if Look.paper { return avatarOnly ? (DT.Size.chip - DT.Size.avatarSmall) / 2 : lead.isNone ? Self.pad : DT.Space.s6 }
        if case .avatar = lead { return (DT.Size.chip - DT.Size.avatarSmall) / 2 }
        return Self.pad
    }

    override var washRadius: CGFloat { DT.Radius.pill(DT.Size.chip) }
    override func stateWash() -> DT.Wash? {
        guard onClick != nil else { return nil }
        return looksPressed ? .pressed : isHovered ? .hover : nil
    }

    /// An avatar chip with no text is a circle around the avatar (a header's compact account chip, QA A-2/B-4).
    private var avatarOnly: Bool {
        if case .avatar = lead, text.isEmpty, count == nil { return true }
        return false
    }

    private var pill: NSRect { Self.pillRect(in: bounds, width: avatarOnly ? DT.Size.chip : nil) }

    override var intrinsicContentSize: NSSize {
        let h = max(targetHeight, DT.Size.chip)
        if avatarOnly { return NSSize(width: h, height: h) }
        var w = leftPad + Self.pad + MDraw.size(text, font).width
        if !lead.isNone { w += leadWidth + Self.leadGap }
        if Look.paper { w += MType.width(text, font) - MDraw.size(text, font).width }
        if let count { w += Self.leadGap + MDraw.size("\(count)", DT.tabular(Look.paper ? .caption : .footnote)).width }
        return NSSize(width: ceil(w), height: h)
    }

    /// The width a chip with `text` (and an avatar) would have, without making one: headers plan their room.
    /// `target`: the chip's `targetHeight` (an avatar-only chip is that wide).
    static func width(text: String, avatar: Bool, target: CGFloat = DT.Size.chip) -> CGFloat {
        if avatar, text.isEmpty { return max(target, DT.Size.chip) }
        let pad = avatar ? (DT.Size.chip - DT.Size.avatarSmall) / 2 : Self.pad
        var w = pad + Self.pad + MDraw.size(text, font).width
        if avatar { w += DT.Size.avatarSmall + leadGap }
        return ceil(w)
    }

    // The hover wash layer covers the pill, not the taller target around it.
    override func layout() {
        super.layout()
        keepWash(in: pill)
    }
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        keepWash(in: pill)
    }

    /// A status that wants you colours the whole pill; so does `.danger` (a login that expired).
    private var wants: Bool {
        if case .status(.waiting) = lead { return true }
        return tone == .danger
    }
    private func paintPaper() {
        let r = pill, w = leadWidth
        Self.drawPill(r, tone: wants ? .danger : .neutral, selected: isSelected, wash: isEnabled && !washIsLayer ? stateWash() : nil)
        var x = r.minX + leftPad
        let slot = NSRect(x: x, y: r.minY, width: w, height: r.height), fg = wants ? DT.needs : isSelected || isHovered ? DT.ink : DT.ink2
        switch lead {
        case .none: break
        case .dot(let c): MMark.paint(.dot(c), in: slot, size: w)
        case .status(let s): MMark.paint(MMark.kind(s), in: slot, size: w, quiet: true)
        case .avatar(let a): MAvatar.paintFace(a, in: NSRect(x: x, y: r.midY - w / 2, width: w, height: w))
        case .symbol(let s): MDraw.icon(s, size: w, color: ink(fg), in: slot)
        }
        if avatarOnly { return }
        if !lead.isNone { x += w + Self.leadGap }
        let used = MDraw.words(text, in: NSRect(x: x, y: r.minY, width: r.maxX - x - Self.pad, height: r.height), font: font, color: ink(fg))
        if let count { MDraw.words("\(count)", in: NSRect(x: x + ceil(used) + Self.leadGap, y: r.minY, width: r.width, height: r.height), font: DT.tabular(.caption), color: ink(DT.ink3)) }
    }

    override func draw(_ dirtyRect: NSRect) {
        if Look.paper { paintPaper(); return }
        let r = pill, radius = DT.Radius.pill(r.height)
        let fg: NSColor
        switch tone {
        case .neutral: fg = DT.text
        case .accent: fg = DT.accent
        case .danger: fg = DT.danger
        case .outline: fg = DT.textSecondary
        }
        Self.drawPill(r, tone: tone, selected: isSelected, wash: isEnabled && !washIsLayer ? stateWash() : nil)
        var x = r.minX + leftPad
        let lw = leadWidth, midY = r.midY
        switch lead {
        case .none: break
        case .dot(let c):
            c.setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: midY - lw / 2, width: lw, height: lw)).fill()
        case .status(let s):
            MStatusDot.draw(s, in: NSRect(x: x - 4, y: midY - 8, width: 16, height: 16), dot: lw)
        case .avatar(let a):
            MAvatar.draw(initial: MAvatar.initial(a), color: DT.color(for: a), in: NSRect(x: x, y: midY - lw / 2, width: lw, height: lw))
        case .symbol(let s):
            MDraw.symbol(s, config: DT.Icon.inline, color: ink(fg == DT.text ? DT.muted : fg), in: NSRect(x: x, y: r.minY, width: lw, height: r.height))
        }
        if !lead.isNone { x += lw + Self.leadGap }
        if avatarOnly { if showsFocus { MDraw.focusRing(r, radius: radius) }; return }
        let tw = MDraw.text(text, in: NSRect(x: x, y: r.minY, width: r.maxX - x - Self.pad, height: r.height), font: font, color: ink(fg))
        if let count {
            MDraw.text("\(count)", in: NSRect(x: x + tw + Self.leadGap, y: r.minY, width: r.width, height: r.height),
                       font: DT.tabular(.footnote), color: ink(DT.muted))
        }
        if showsFocus { MDraw.focusRing(r, radius: radius) }
    }
}

extension MInteractiveView {
    /// Keeps the hover / press wash layer (the control's one MLayerView subview, added on first hover) to
    /// `rect`: a chip whose view is taller than its pill (`MChip.targetHeight`) washes only the pill.
    func keepWash(in rect: NSRect) {
        for v in subviews where v is MLayerView && v.frame != rect {
            v.frame = rect
            v.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        }
    }
}

private extension MChip.Lead {
    var isNone: Bool { if case .none = self { return true }; return false }
}

// MARK: - Counter

/// A count badge: full pill, 16 pt high, caption medium. Neutral counts sit quietly; `attention` is the
/// waiting blue (sessions waiting for you), `danger` is failures.
final class MCounter: NSView {
    enum Tone { case neutral, attention, danger }

    var count: Int { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var tone: Tone { didSet { needsDisplay = true } }

    init(_ count: Int, tone: Tone = .neutral) {
        self.count = count
        self.tone = tone
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    private var text: String { count > 99 ? "99+" : "\(count)" }
    /// Tabular digits, so a ticking count doesn't jitter (flash hunt #26).
    private var font: NSFont { DT.tabular(.caption, .medium) }

    override var intrinsicContentSize: NSSize {
        // On paper: a count is a plain number; only one that wants you has a ground.
        if Look.paper {
            if tone == .neutral { return NSSize(width: MType.width(text, DT.tabular(.footnote)), height: DT.Size.counter) }
            return NSSize(width: max(DT.Size.counter, MType.width(text, font) + DT.Space.s8), height: DT.Size.counter)
        }
        return NSSize(width: max(DT.Size.counter, MDraw.size(text, font).width + DT.Space.s8 + 2), height: DT.Size.counter)
    }

    override func draw(_ dirtyRect: NSRect) {
        if Look.paper {
            if tone == .neutral { MDraw.words(text, in: bounds, font: DT.tabular(.footnote), color: DT.ink3); return }
            MDraw.shape(bounds, radius: DT.Radius.pill(bounds.height), fill: DT.needsSoft)
            MDraw.words(text, in: bounds, font: font, color: DT.needs, align: .center, line: DT.Size.counter)
            return
        }
        let fill: NSColor, fg: NSColor
        switch tone {
        case .neutral: fill = DT.wash; fg = DT.textSecondary
        case .attention: fill = DT.waiting; fg = DT.knob
        case .danger: fill = DT.danger; fg = DT.knob
        }
        MDraw.shape(bounds, radius: DT.Radius.pill(bounds.height), fill: fill)
        MDraw.text(text, in: bounds, font: font, color: fg, align: .center)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { "\(count)" }
}

// MARK: - Avatar

/// The account's colour with its initial, always a circle. `ring` (0…1) adds the thin usage ring of the
/// collapsed account menu (V2): a 2 pt track with a severity-coloured arc, 1 pt clear of the avatar.
final class MAvatar: NSView {
    private var initialText: String
    private var color: NSColor
    let diameter: CGFloat
    var ring: Double? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    private let name: String
    private let account: Account?

    /// On paper: an account's face is its crest in a ring of what is used (`AccountRing`), never an initial. This says how it
    /// stands; the window sets it once, and without an answer the crest stands alone.
    static var standing: ((Account) -> (used: CGFloat, standing: AccountStanding)?)?
    static func crest(of a: Account) -> String { AccountPrefs.crest(for: a, in: [a]) }

    /// The face at any size: from 20 up the ring with its crest, below that the crest alone.
    static func paintFace(_ a: Account, in r: NSRect, used: Double? = nil) {
        guard let g = NSGraphicsContext.current else { return }
        let c = g.cgContext, p = ArtColours.of(dark: NSAppearance.currentDrawing().isDarkArt)
        let how = standing?(a) ?? used.map { (used: CGFloat(min(1, $0)), standing: $0 >= 1 ? .out : .fine) }
        c.saveGState()
        if !g.isFlipped { c.translateBy(x: 0, y: r.minY + r.maxY); c.scaleBy(x: 1, y: -1) }
        if let how, r.width >= DT.Size.avatar { AccountRing.paint(crest(of: a), in: r, used: how.used, standing: how.standing, p, dark: NSAppearance.currentDrawing().isDarkArt, c) }
        else { Crest.paint(crest(of: a), in: r, tint: p.ink, c) }
        c.restoreGState()
    }

    static let ringWidth: CGFloat = 2
    static let ringGap: CGFloat = 1

    init(_ account: Account, size: CGFloat = DT.Size.avatar, ring: Double? = nil) {
        initialText = Self.initial(account)
        color = DT.color(for: account)
        diameter = size
        self.ring = ring
        name = account.displayName
        self.account = account
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    /// For previews and places without an Account.
    init(initial: String, color: NSColor, size: CGFloat = DT.Size.avatar, ring: Double? = nil) {
        initialText = String(initial.prefix(1)).uppercased()
        self.color = color
        diameter = size
        self.ring = ring
        name = initial
        account = nil
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func initial(_ a: Account) -> String { String(a.displayName.prefix(1)).uppercased() }

    override var isFlipped: Bool { true }
    private var outset: CGFloat { ring == nil ? 0 : Self.ringWidth + Self.ringGap }
    override var intrinsicContentSize: NSSize { NSSize(width: diameter + outset * 2, height: diameter + outset * 2) }

    /// Initials use the type scale: caption for 16 and 20, headline for 28 and up.
    static func initialFont(for d: CGFloat) -> NSFont {
        d >= DT.Size.avatarLarge ? DT.font(.headline, .semibold) : d > DT.Size.avatarSmall ? DT.font(.caption, .semibold) : DT.font(.caption, .semibold)
    }

    static func draw(initial: String, color: NSColor, in r: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: r).fill()
        let font = r.width <= DT.Size.avatarSmall ? NSFont.systemFont(ofSize: (r.width * 0.6).rounded(), weight: .semibold) : initialFont(for: r.width)
        MDraw.text(initial, in: r, font: font, color: DT.onColor, align: .center)
    }

    override func draw(_ dirtyRect: NSRect) {
        if Look.paper, let account { Self.paintFace(account, in: NSRect(x: (bounds.width - diameter) / 2, y: (bounds.height - diameter) / 2, width: diameter, height: diameter), used: ring); return }
        let o = outset
        let r = NSRect(x: (bounds.width - diameter) / 2, y: (bounds.height - diameter) / 2, width: diameter, height: diameter)
        Self.draw(initial: initialText, color: color, in: r)
        guard let ring else { return }
        let rr = r.insetBy(dx: -(o - Self.ringWidth / 2), dy: -(o - Self.ringWidth / 2))
        let track = NSBezierPath(ovalIn: rr)
        track.lineWidth = Self.ringWidth
        DT.line2.setStroke()
        track.stroke()
        let v = max(0, min(1, ring))
        guard v > 0 else { return }
        let arc = NSBezierPath()
        let c = NSPoint(x: rr.midX, y: rr.midY)
        // Flipped view: clockwise from 12 o'clock.
        arc.appendArc(withCenter: c, radius: rr.width / 2, startAngle: -90, endAngle: -90 + 360 * CGFloat(v), clockwise: false)
        arc.lineWidth = Self.ringWidth
        arc.lineCapStyle = .round
        MProgressBar.severityColor(v).setStroke()
        arc.stroke()
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? {
        ring.map { "\(name), \(Int(($0 * 100).rounded()))% of the 5-hour limit used" } ?? name
    }
}

// MARK: - Status dot

/// Session status (spec 4.2) as a glyph. Static colours, no pulsing.
enum MStatus: Equatable {
    case working, waiting, idle, shell, exited, done
    case color(NSColor)

    init(_ s: TerminalTab.State?) {
        switch s {
        case .working: self = .working
        case .waiting: self = .waiting
        case .shell: self = .shell
        case .exited: self = .exited
        case .idle, nil: self = .idle
        }
    }

    var label: String {
        if Look.paper {
            switch self {
            case .waiting: return "Needs you"
            case .exited: return "Stopped"
            default: break
            }
        }
        switch self {
        case .working: return "Working"
        case .waiting: return "Waiting for you"
        case .idle: return "Idle"
        case .shell: return "Shell"
        case .exited: return "Exited"
        case .done: return "Done"
        case .color: return ""
        }
    }
}

/// An 8 pt status glyph centred in the 16 pt leading slot: working and waiting get a soft halo, idle is a
/// hollow ring, a shell a small square, exited a red ring, done a sage dot.
final class MStatusDot: NSView {
    /// A change crossfades the glyph over 160 ms (spec 9b.7, "Status changes"); no pulsing, no loop.
    var status: MStatus { didSet { if status != oldValue { if animatesChange { MMotion.crossfade(self) }; needsDisplay = true } } }
    private var animatesChange = true

    /// A status that isn't a change of the same thing (a recycled row now showing another session): no fade.
    func setStatus(_ s: MStatus, animated: Bool) {
        animatesChange = animated
        status = s
        animatesChange = true
    }

    init(_ status: MStatus) {
        self.status = status
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: DT.Size.leadingSlot, height: DT.Size.leadingSlot) }

    /// On paper: the lantern of a session, or a sign (MMark). A row puts the LanternView itself in its slot, so that a change
    /// moves; this drawing is for places that paint their own.
    static func draw(_ status: MStatus, in rect: NSRect, dot size: CGFloat = DT.Size.statusDot) {
        if Look.paper { MMark.paint(MMark.kind(status), in: rect, size: rect.height < DT.Size.lantern ? DT.Size.lanternSmall : DT.Size.lantern); return }
        let dot = NSRect(x: rect.midX - size / 2, y: rect.midY - size / 2, width: size, height: size)
        func halo(_ c: NSColor) {
            c.withAlphaComponent(0.22).setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -3, dy: -3)).fill()
            c.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
        func ring(_ c: NSColor) {
            c.setStroke()
            let p = NSBezierPath(ovalIn: dot.insetBy(dx: 0.75, dy: 0.75))
            p.lineWidth = 1.5
            p.stroke()
        }
        switch status {
        case .working: halo(DT.working)
        case .waiting: halo(DT.waiting)
        case .idle: ring(DT.muted)
        case .exited: ring(DT.danger)
        case .done: DT.ok.setFill(); NSBezierPath(ovalIn: dot).fill()
        case .shell: DT.muted.setFill(); MDraw.rounded(dot.insetBy(dx: 0.5, dy: 0.5), DT.Radius.mark).fill()
        case .color(let c): c.setFill(); NSBezierPath(ovalIn: dot).fill()
        }
    }

    override func draw(_ dirtyRect: NSRect) { Self.draw(status, in: bounds) }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { status.label }
}

// MARK: - Key cap

/// A keyboard hint ("⌘K", "esc", "↵"): 18 pt, 4 pt corners, hairline outline, caption muted.
final class MKeyCap: NSView {
    var keys: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

    init(_ keys: String) {
        self.keys = keys
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    static var font: NSFont { DT.font(.caption, .medium) }
    static func width(_ keys: String) -> CGFloat { Look.paper ? max(DT.Size.keyCap, MType.width(keys, font) + DT.Space.s8) : max(DT.Size.keyCap, MDraw.size(keys, font).width + DT.Space.s8 + 2) }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.width(keys), height: DT.Size.keyCap) }

    static func draw(_ keys: String, in r: NSRect, color: NSColor = DT.muted, border: NSColor = DT.look(DT.line2, DT.rule)) {
        MDraw.shape(r, radius: DT.Radius.small, fill: nil, stroke: border)
        MDraw.text(keys, in: r, font: font, color: color, align: .center)
    }

    override func draw(_ dirtyRect: NSRect) { Self.draw(keys, in: bounds) }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { "Shortcut \(keys)" }
}
