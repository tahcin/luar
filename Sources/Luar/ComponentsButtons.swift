import AppKit

// Text and icon buttons (house rules: Components.swift).

// MARK: - Button

/// Text buttons. One height (28), one shape (8 pt), body medium. Primary is ink on paper; one primary
/// per surface at most.
///
/// On paper (ui.css `ui-btn`, `ui-pick`): 28 high or `inRow` 24, no outlines. `.primary` is ink, `.secondary` a quiet ground,
/// `.ghost` plain words, `.ask` the red of a question that destroys, `.pick` a choice that opens a menu (its face, words,
/// a chevron). `.danger` opens such a question, so it is quiet: red only appears in the moment it asks.
final class MButton: MInteractiveView {
    enum Style { case primary, secondary, ghost, danger, ask, pick }

    let style: Style
    /// On paper: 24 high, for a button inside a row or a notice.
    var inRow = false { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// On paper: a drawing or an account's ring in front of the words (a `.pick` for a project or an account).
    var lead: NSView? { didSet { oldValue?.removeFromSuperview(); if let lead { addSubview(lead) }; invalidateIntrinsicContentSize(); needsLayout = true } }
    var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true; accessibilityText = title } }
    var symbol: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// A trailing SF Symbol (e.g. chevron.down for MSelect).
    var trailingSymbol: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// A keyboard hint drawn inside the button, e.g. "↵".
    var shortcut: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// On paper: the keys as plain quiet words after the title (`.sh-hint`); as a cap only in ⌘K's footer.
    var plainKeys = false { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    private func keysWidth(_ s: String) -> CGFloat { plainKeys ? MType.width(s, paperFont) : MKeyCap.width(s) }
    /// Content alignment; fields-like buttons (MSelect) read left to right.
    var alignment: NSTextAlignment = .center { didSet { needsDisplay = true } }

    /// For a ghost button at the end of a row or footer: its label, not its invisible padding, sits on the
    /// content edge (review r2 P3-25). The button's frame bleeds past the edge by its side padding; Auto
    /// Layout and stack views align the alignment rect.
    enum EdgeAlignment { case none, leading, trailing }
    var edgeAlignment: EdgeAlignment = .none {
        didSet { if edgeAlignment != oldValue { invalidateIntrinsicContentSize(); superview?.needsLayout = true } }
    }
    override var alignmentRectInsets: NSEdgeInsets {
        switch edgeAlignment {
        case .none: return NSEdgeInsets()
        case .leading: return NSEdgeInsets(top: 0, left: pad, bottom: 0, right: 0)
        case .trailing: return NSEdgeInsets(top: 0, left: 0, bottom: 0, right: pad)
        }
    }

    init(_ title: String, style: Style = .secondary, symbol: String? = nil, shortcut: String? = nil, action: (() -> Void)? = nil) {
        self.style = style
        self.title = title
        self.symbol = symbol
        self.shortcut = shortcut
        super.init(frame: .zero)
        onClick = action
        accessibilityText = title
        setContentHuggingPriority(.required, for: .vertical)
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var font: NSFont { DT.font(.body, .medium) }
    private var pad: CGFloat { Look.paper && (inRow || style == .ghost || style == .pick) ? DT.Space.s8 : DT.Space.s12 }
    private let gap = DT.look(DT.Space.s8, DT.Space.s6)

    /// While an inline confirmation shows (`confirm`): the check and the optional replacement title.
    private var confirmation: (title: String?, symbol: String)?
    private var confirmWork: DispatchWorkItem?
    private var shownTitle: String { confirmation?.title ?? title }
    private var shownSymbol: String? { confirmation?.symbol ?? symbol }

    private func contentWidth(title: String, symbol: String?) -> CGFloat {
        if Look.paper { return paperWidth(title: title, symbol: symbol) }
        var w = pad * 2 + MDraw.size(title, font).width
        if let symbol { w += MDraw.symbolSize(symbol, config: DT.Icon.inline).width + gap }
        if let trailingSymbol { w += MDraw.symbolSize(trailingSymbol, config: DT.Icon.inline).width + gap }
        if let shortcut { w += MKeyCap.width(shortcut) + gap }
        return w
    }

    override var intrinsicContentSize: NSSize {
        var w = contentWidth(title: title, symbol: symbol)
        if confirmation != nil { w = max(w, contentWidth(title: shownTitle, symbol: shownSymbol)) }
        return NSSize(width: ceil(w), height: inRow ? DT.Size.controlInRow : DT.Size.control)
    }

    /// Inline confirmation (spec 9b.7, "Copy, save and similar"): a check mark in the ok colour (and
    /// `title`, if given) for DT.Motion.confirmHold, crossfading in and back. Never a modal. Calling it
    /// again restarts the hold. A replacement title wider than the real one widens the button while it
    /// shows, so prefer none, or one of the same width.
    func confirm(title: String? = nil, symbol: String = "checkmark") {
        confirmWork?.cancel()
        MMotion.crossfade(self, duration: DT.Motion.quick)
        confirmation = (title, symbol)
        invalidateIntrinsicContentSize()
        needsDisplay = true
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            MMotion.crossfade(self)
            self.confirmation = nil
            self.invalidateIntrinsicContentSize()
            self.needsDisplay = true
        }
        confirmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.confirmHold, execute: work)
    }

    override var pressScale: CGFloat { DT.look(1, DT.Motion.pressScale) }
    override var looksLikeMenu: Bool { super.looksLikeMenu || style == .pick || trailingSymbol == "chevron-down" || trailingSymbol == "chevron.down" }
    override var slack: CGFloat { style == .ask || style == .danger ? 0 : super.slack }

    override func hoverChanged() {
        // Only plain words change their ink under the pointer; the wash is a layer.
        if !Look.paper || style == .ghost || style == .pick || !washIsLayer { super.hoverChanged() }
    }

    override func layout() {
        super.layout()
        guard let lead else { return }
        let s = lead.intrinsicContentSize
        lead.frame = NSRect(x: pad, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
        lead.alphaValue = isEnabled ? 1 : DT.disabledAlpha
    }

    override func stateWash() -> DT.Wash? {
        if Look.paper {
            switch style {
            case .primary: return looksPressed ? .primaryPressed : isHovered ? .primaryHover : nil
            case .secondary, .danger: return looksPressed ? .quietPressed : isHovered ? .quietHover : nil
            case .ghost: return looksPressed || isSelected ? .pressed : isHovered ? .hover : nil
            case .pick: return menuIsOpen ? .pressed : isHovered || isSelected ? .hover : nil
            case .ask: return isHovered ? .askHover : nil
            }
        }
        if style == .primary { return isPressed ? .primaryPressed : isHovered ? .primaryHover : nil }
        if isPressed { return .pressed }
        if isHovered, !(style == .ghost && isSelected) { return .hover }
        return nil
    }

    private var contentColor: NSColor {
        switch style {
        case .primary: return DT.primaryFg
        case .secondary, .ghost: return DT.text
        case .danger, .ask: return DT.danger
        case .pick: return DT.text
        }
    }

    // MARK: On paper

    /// The icon in front of the words, and a chevron after them.
    private static let iconSize: CGFloat = 16, chevronSize: CGFloat = 12
    private var paperFont: NSFont { DT.font(.body, style == .pick ? .regular : .medium) }

    private func paperWidth(title: String, symbol: String?) -> CGFloat {
        var parts: [CGFloat] = []
        if let lead { parts.append(lead.intrinsicContentSize.width) }
        if symbol != nil { parts.append(Self.iconSize) }
        if !title.isEmpty { parts.append(MType.width(title, paperFont)) }
        if trailingSymbol != nil { parts.append(Self.chevronSize) }
        if let shortcut { parts.append(keysWidth(shortcut)) }
        return pad * 2 + parts.reduce(0, +) + gap * CGFloat(max(0, parts.count - 1))
    }

    private func paintPaper() {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.saveGState()
        defer { c.restoreGState() }
        shrinkForPress()
        // Off, but always readable: grey words on the quiet ground, whatever the button is. The reason stands beside it.
        let off = !isEnabled && style != .pick
        if !isEnabled, !off { c.setAlpha(DT.disabledAlpha); c.beginTransparencyLayer(auxiliaryInfo: nil) }
        defer { if !isEnabled, !off { c.endTransparencyLayer() } }
        let r = bounds, radius = DT.Radius.control
        if off { MDraw.shape(r, radius: radius, fill: DT.hover); MDraw.outline(r, radius: radius) } else { switch style {
        case .primary: MDraw.shape(r, radius: radius, fill: DT.primaryBg)
        case .ask: MDraw.shape(r, radius: radius, fill: DT.danger)
        case .secondary, .danger: MDraw.shape(r, radius: radius, fill: DT.hover); MDraw.outline(r, radius: radius)
        case .ghost, .pick: break
        } }
        if isEnabled, !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: radius, fill: w.color) }
        let lit = isHovered || isSelected || menuIsOpen
        let ink: NSColor
        if off { ink = DT.ink3 } else { switch style {
        case .primary, .ask: ink = DT.primaryFg
        case .secondary, .danger: ink = DT.ink
        case .ghost, .pick: ink = lit ? DT.ink : DT.ink2
        } }
        let title = shownTitle, content = paperWidth(title: title, symbol: shownSymbol)
        var x = alignment == .left ? pad : pad + max(0, (r.width - content) / 2)
        if let lead { x += lead.intrinsicContentSize.width + gap }
        if let s = shownSymbol {
            MDraw.icon(s, size: Self.iconSize, color: ink, in: NSRect(x: x, y: 0, width: Self.iconSize, height: r.height))
            x += Self.iconSize + gap
        }
        var after: CGFloat = 0
        if trailingSymbol != nil { after += Self.chevronSize + gap }
        if let shortcut { after += keysWidth(shortcut) + gap }
        let room = max(0, r.width - x - pad - after)
        let w = MDraw.words(title, in: NSRect(x: x, y: 0, width: room, height: r.height), font: paperFont, color: ink)
        x = after > 0 && alignment == .left && style != .pick ? r.width - pad - after + gap : x + w.rounded() + gap
        if let t = trailingSymbol {
            MDraw.icon(t, size: Self.chevronSize, color: ink, in: NSRect(x: x, y: 0, width: Self.chevronSize, height: r.height))
            x += Self.chevronSize + gap
        }
        if let shortcut, plainKeys {
            MDraw.words(shortcut, in: NSRect(x: x, y: 0, width: keysWidth(shortcut) + 1, height: r.height), font: paperFont, color: ink.withAlphaComponent(0.7))
        } else if let shortcut {
            let kw = MKeyCap.width(shortcut)
            MKeyCap.draw(shortcut, in: NSRect(x: x, y: (r.height - DT.Size.keyCap) / 2, width: kw, height: DT.Size.keyCap),
                         color: ink.withAlphaComponent(0.8), border: style == .primary || style == .ask ? ink.withAlphaComponent(0.3) : DT.rule)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if Look.paper { paintPaper(); return }
        let r = bounds, radius = DT.Radius.control
        // Disabled primary (review r1 P3-45): the whole button, fill and content, at 40% (DESIGN.md's
        // state model), so it reads as the same button dimmed rather than a flat grey one with white text.
        let fade = style == .primary && !isEnabled ? NSGraphicsContext.current?.cgContext : nil
        if let fade { fade.saveGState(); fade.setAlpha(DT.disabledAlpha); fade.beginTransparencyLayer(auxiliaryInfo: nil) }
        defer { if let fade { fade.endTransparencyLayer(); fade.restoreGState() } }
        switch style {
        case .primary:
            MDraw.shape(r, radius: radius, fill: DT.primaryBg)
        case .secondary, .danger, .ask, .pick:
            MDraw.shape(r, radius: radius, fill: DT.panel, stroke: DT.line2)
        case .ghost:
            if isEnabled, isSelected { MDraw.shape(r, radius: radius, fill: DT.sel) }
        }
        // Hover and press: the wash layer on screen (MInteractiveView.updateWash), drawn here off screen.
        if isEnabled, !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: radius, fill: w.color) }
        // Primary dims as a whole (the transparency layer above); the others dim their content.
        let c = style == .primary ? contentColor : ink(contentColor)

        // Content: [symbol] title [trailing symbol] [keycap]
        let title = shownTitle
        let content = contentWidth(title: title, symbol: shownSymbol) - pad * 2
        var x = alignment == .left ? pad : max(pad, (r.width - content) / 2)
        if let symbol = shownSymbol {
            let s = MDraw.symbolSize(symbol, config: DT.Icon.inline)
            let sc = confirmation != nil && style != .primary ? ink(DT.ok) : c
            MDraw.symbol(symbol, config: DT.Icon.inline, color: sc, in: NSRect(x: x, y: 0, width: s.width, height: r.height))
            x += s.width + gap
        }
        var reserved: CGFloat = 0
        if let trailingSymbol { reserved += MDraw.symbolSize(trailingSymbol, config: DT.Icon.inline).width + gap }
        if let shortcut { reserved += MKeyCap.width(shortcut) + gap }
        let textW = min(MDraw.size(title, font).width, r.width - x - pad - reserved)
        MDraw.text(title, in: NSRect(x: x, y: 0, width: textW, height: r.height), font: font, color: c)
        x += textW + gap
        if alignment == .left { x = r.width - pad - reserved + gap }
        if let trailingSymbol {
            let s = MDraw.symbolSize(trailingSymbol, config: DT.Icon.inline)
            MDraw.symbol(trailingSymbol, config: DT.Icon.inline, color: style == .primary ? c : ink(DT.muted),
                         in: NSRect(x: x, y: 0, width: s.width, height: r.height))
            x += s.width + gap
        }
        if let shortcut {
            let w = MKeyCap.width(shortcut)
            MKeyCap.draw(shortcut, in: NSRect(x: x, y: (r.height - DT.Size.keyCap) / 2, width: w, height: DT.Size.keyCap),
                         color: style == .primary ? c.withAlphaComponent(0.7) : ink(DT.muted),
                         border: style == .primary ? c.withAlphaComponent(0.3) : DT.line2)
        }
        if showsFocus { MDraw.focusRing(r, radius: radius) }
    }
}

// MARK: - Icon button

/// A square SF Symbol button: 28 pt in toolbars and headers, 24 pt inside rows. 8 pt corners either way.
/// Muted at rest, ink on hover; `isSelected` keeps the selection wash (a toggled tool).
final class MIconButton: MInteractiveView {
    /// `send` (on paper): the round one that sends what you wrote, 32 pt, ink; pale while there is nothing to send.
    enum Size { case toolbar, row, send }

    var symbol: String { didSet { needsDisplay = true; syncLive() } }
    /// Changes only where one button stands in two places (the sidebar's foot and its rail).
    var size: Size { didSet { if size != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true; updateWash(animated: false) } } }
    /// A small status dot in the top-right corner (e.g. a tab whose task finished).
    var badge: NSColor? { didSet { needsDisplay = true } }
    /// False inside MTabStrip, whose sliding indicator is the selection.
    var drawsSelection = true { didSet { needsDisplay = true } }
    /// On paper: 16, or 12 for a small cross at the end of a line.
    var iconSize: CGFloat = 16 { didSet { needsDisplay = true } }
    private var confirmWork: DispatchWorkItem?
    private var restingSymbol: String?

    /// On paper: it stands on a drawing, so it has a round plate of the sheet's paper under it, with a hairline and a small
    /// shadow, and its sign in full ink. Without one it looks as everywhere; the change fades.
    var onArt = false { didSet { if onArt != oldValue { syncPlate() } } }
    private var plate: MPlate?
    private var sign: Sign?
    override var washOver: NSView? { plate }
    /// On a plate the sign lies over it.
    private final class Sign: NSView {
        var paint: ((NSRect) -> Void)?
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { paint?(bounds) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    }
    override var clipsToBounds: Bool { get { plate == nil && super.clipsToBounds } set { super.clipsToBounds = newValue } }
    override var needsDisplay: Bool { didSet { if needsDisplay { sign?.needsDisplay = true } } }
    /// On paper: these icons take each other's place moving (`LiveIcon`), in this order from left to right.
    var livesIn: [String] = [] {
        didSet {
            live?.removeFromSuperview()
            live = nil
            guard Look.paper, livesIn.contains(symbol) else { return }
            let i = LiveIcon(symbol, size: iconSize, ink: signInk)
            i.frame = bounds
            i.autoresizingMask = [.width, .height]
            addSubview(i)
            live = i
        }
    }
    private var live: LiveIcon?
    override func hoverChanged() { super.hoverChanged(); syncLive() }
    override func selectionChanged() { super.selectionChanged(); syncLive() }
    override var isEnabled: Bool { didSet { syncLive() } }
    private func syncLive() {
        guard let live else { return }
        if live.name != symbol { live.turn(into: symbol, ink: signInk, order: livesIn) } else { live.set(ink: signInk, over: DT.Motion.fast) }
    }
    private func syncPlate() {
        guard Look.paper else { return }
        if plate == nil {
            guard onArt else { return }
            let p = MPlate(diameter: side), s = Sign()
            p.put(on: bounds)
            p.alphaValue = 0
            s.frame = bounds
            s.autoresizingMask = [.width, .height]
            s.paint = { [weak self] r in if let self { MDraw.icon(self.symbol, size: self.iconSize, color: self.signInk, in: r) } }
            addSubview(p, positioned: .below, relativeTo: nil)
            addSubview(s)
            (plate, sign) = (p, s)
        }
        let to: CGFloat = onArt ? 1 : 0
        if let p = plate, let l = p.layer {
            let from = MMotion.current(l, "opacity")
            p.alphaValue = to
            if MMotion.canAnimate(self) { MMotion.run(l, "opacity", from: from, to: Float(to), duration: DT.Motion.fast, key: "luar.opacity") }
        }
        updateWash(animated: false)
        needsDisplay = true
    }
    override func layout() { super.layout(); plate?.put(on: bounds) }
    private var signInk: NSColor { ink(onArt || isSelected || isHovered || menuIsOpen || restingSymbol != nil ? DT.ink : DT.ink2) }

    init(_ symbol: String, label: String, size: Size = .toolbar, action: (() -> Void)? = nil) {
        self.symbol = symbol
        self.size = size
        super.init(frame: .zero)
        onClick = action
        accessibilityText = label
        toolTip = label
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var side: CGFloat { size == .toolbar ? DT.Size.iconButton : size == .row ? DT.Size.iconButtonInRow : DT.Size.field }
    private var radius: CGFloat { !Look.paper || size == .toolbar ? DT.Radius.control : size == .row ? DT.Radius.tile : side / 2 }
    override var washRadius: CGFloat { onArt ? side / 2 : radius }
    override var pressScale: CGFloat { DT.look(1, DT.Motion.pressScaleIcon) }
    override var looksLikeMenu: Bool { super.looksLikeMenu || symbol == "more" || symbol == "ellipsis" }
    override var intrinsicContentSize: NSSize { NSSize(width: side, height: side) }

    override func stateWash() -> DT.Wash? {
        if Look.paper {
            if size == .send { return nil }
            return looksPressed || (isSelected && drawsSelection) ? .pressed : isHovered ? .hover : nil
        }
        if isPressed { return .pressed }
        if isHovered, !isSelected { return .hover }
        return nil
    }

    private func paintPaper() {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.saveGState()
        defer { c.restoreGState() }
        shrinkForPress()
        let r = bounds
        let ink: NSColor
        if size == .send {
            MDraw.shape(r, radius: radius, fill: isEnabled ? DT.ink : DT.sheet2)
            if !isEnabled { MDraw.outline(r, radius: radius) }
            ink = isEnabled ? DT.sheet : DT.ink3
        } else {
            if isEnabled, !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: radius, fill: w.color) }
            ink = signInk
        }
        if sign == nil, live == nil { MDraw.icon(symbol, size: iconSize, color: ink, in: r) }
        if let badge {
            badge.setFill()
            NSBezierPath(ovalIn: NSRect(x: r.maxX - 9, y: 3, width: 6, height: 6)).fill()
        }
    }

    /// Inline confirmation (spec 9b.7): the symbol becomes a check in the ok colour for
    /// DT.Motion.confirmHold, crossfading in and back (Copy, Save). Calling it again restarts the hold.
    func confirm(_ symbol: String = "checkmark") {
        confirmWork?.cancel()
        if restingSymbol == nil { restingSymbol = self.symbol }
        MMotion.crossfade(self, duration: DT.Motion.quick)
        self.symbol = symbol
        let work = DispatchWorkItem { [weak self] in
            guard let self, let resting = self.restingSymbol else { return }
            MMotion.crossfade(self)
            self.restingSymbol = nil
            self.symbol = resting
        }
        confirmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.confirmHold, execute: work)
    }

    override func draw(_ dirtyRect: NSRect) {
        if Look.paper { paintPaper(); return }
        let r = bounds, radius = DT.Radius.control
        if isEnabled {
            if isSelected, drawsSelection { MDraw.shape(r, radius: radius, fill: DT.sel) }
            if !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: radius, fill: w.color) }
        }
        let c = restingSymbol != nil ? ink(DT.ok) : ink(isSelected || isHovered || isPressed ? DT.text : DT.muted)
        MDraw.symbol(symbol, config: size == .toolbar ? DT.Icon.toolbar : DT.Icon.row, color: c, in: r)
        if let badge {
            let d = DT.Space.s8 - 2
            let dot = NSRect(x: r.maxX - d - 3, y: 3, width: d, height: d)
            badge.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
        if showsFocus { MDraw.focusRing(r, radius: radius) }
    }
}
