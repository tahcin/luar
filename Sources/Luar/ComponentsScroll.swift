import AppKit

// The one scroller (DESIGN.md §3 "Scroller", V10). Overlay: no track, no gutter at rest; invisible at rest;
// a rounded knob in the muted ink. Nothing sits under the knob: every scroll view keeps a trailing (and,
// with a horizontal scroller, bottom) content inset of `MScroll.reserve` that its content never enters.
// `MScroll.install(_:)` for every NSScrollView, `MScrollIndicator` for the terminal (SwiftTerm's own
// indicator is masked off; Luar's sits in the terminal's right padding).

@MainActor
enum MScroll {
    nonisolated static let width: CGFloat = 5
    nonisolated static let hoverWidth: CGFloat = 7
    nonisolated static let edgeInset: CGFloat = 3
    nonisolated static let restAlpha: CGFloat = 0.35
    nonisolated static let dragAlpha: CGFloat = 0.55
    nonisolated static let fadeDelay: TimeInterval = 0.8
    nonisolated static let fadeDuration: TimeInterval = DT.Motion.quick
    /// The band along the trailing (and bottom) edge that content never enters, so the knob never covers
    /// text, badges or buttons: the knob's widest (hovered) width, its edge inset, and a 2 pt gap. 12 pt.
    nonisolated static let reserve: CGFloat = hoverWidth + edgeInset + 2

    /// Trailing padding to give content inside a document so it ends `margin` from the scroll view's own
    /// edge: the knob's band (outside the clip) counts toward the margin. Keeps a column with equal side
    /// margins centred when its margin is at least `reserve`.
    nonisolated static func innerTrailing(_ margin: CGFloat) -> CGFloat { max(0, margin - reserve) }

    /// macOS "Show scroll bars: Always": keep the knob visible (still themed).
    static var alwaysShow: Bool { UserDefaults.standard.string(forKey: "AppleShowScrollBars") == "Always" }

    private static let views = NSHashTable<NSScrollView>.weakObjects()
    private static var observing = false

    /// Gives a scroll view Luar's scroller: overlay style even when AppKit would pick legacy (a mouse
    /// plugged in), themed knob, no slot. `endInset` keeps the knob clear of rounded card corners.
    ///
    /// The content keeps clear of the knob: the clip view (an `MClipView`, swapped in here when it is a
    /// plain one) is `MScroll.reserve` narrower than the scroll view (shorter, with a horizontal scroller),
    /// so a document laid out to `contentSize`, the clip's width, or an autoresizing width ends before
    /// the knob's track. Call it before anything holds on to `scroll.contentView` (constraints, bounds
    /// observers). `reserve: false` only for a pannable canvas whose content is the picture itself.
    static func install(_ scroll: NSScrollView, endInset: CGFloat = edgeInset, reserve: Bool = true) {
        if let clip = scroll.contentView as? MClipView {
            clip.reserves = reserve
        } else if reserve {
            let old = scroll.contentView, doc = scroll.documentView
            let clip = MClipView()
            clip.drawsBackground = old.drawsBackground
            clip.backgroundColor = old.backgroundColor
            clip.postsBoundsChangedNotifications = old.postsBoundsChangedNotifications
            scroll.contentView = clip
            if let doc { scroll.documentView = doc }
        }
        if scroll.hasVerticalScroller {
            let s = MScroller(); s.endInset = endInset
            scroll.verticalScroller = s
        }
        if scroll.hasHorizontalScroller {
            let s = MScroller(); s.endInset = endInset
            scroll.horizontalScroller = s
        }
        scroll.autohidesScrollers = true
        apply(scroll)
        views.add(scroll)
        guard !observing else { return }
        observing = true
        // AppKit resets every scroll view to the preferred style when it changes; put ours back after.
        NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { views.allObjects.forEach(apply) } }
        }
    }

    /// True while the scroll view shows overlay scrollers (false with "Always show scroll bars").
    static func isOverlay(_ scroll: NSScrollView) -> Bool { scroll.scrollerStyle == .overlay }

    private static func apply(_ scroll: NSScrollView) {
        let style: NSScroller.Style = alwaysShow ? .legacy : .overlay
        if scroll.scrollerStyle != style { scroll.scrollerStyle = style }
    }

    /// The knob inside a scroller-sized rect: 5 pt (7 hovered) wide, 3 pt from the edge, pill ends.
    static func knobRect(_ knob: NSRect, in bounds: NSRect, vertical: Bool, wide: Bool, endInset: CGFloat) -> NSRect {
        let w = wide ? hoverWidth : width
        if vertical {
            var r = NSRect(x: bounds.maxX - edgeInset - w, y: knob.minY + endInset, width: w, height: knob.height - endInset * 2)
            if r.height < w * 2 { r.size.height = w * 2 }
            return r
        }
        var r = NSRect(x: knob.minX + endInset, y: bounds.maxY - edgeInset - w, width: knob.width - endInset * 2, height: w)
        if r.width < w * 2 { r.size.width = w * 2 }
        return r
    }

    static func drawKnob(_ r: NSRect, dragging: Bool) {
        let radius = min(r.width, r.height) / 2
        DT.muted.withAlphaComponent(dragging ? dragAlpha : restAlpha).setFill()
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
    }
}

/// The clip view of every Luar scroll view: `MScroll.reserve` short of the trailing edge (and of the
/// bottom, with a horizontal scroller), so nothing in the document reaches the overlay knob's track. The
/// band stays empty (no track, no fill): the knob shows over it while scrolling. Legacy scrollers ("Always
/// show scroll bars") already get a slot from AppKit, so no band then.
class MClipView: NSClipView {
    var reserves = true { didSet { if reserves != oldValue { (superview as? NSScrollView)?.tile() } } }

    /// Width and height cut from the clip for the knob, as the scroll view is set up now.
    var reserved: NSSize {
        guard reserves, let s = superview as? NSScrollView, MScroll.isOverlay(s) else { return .zero }
        return NSSize(width: s.hasVerticalScroller ? MScroll.reserve : 0, height: s.hasHorizontalScroller ? MScroll.reserve : 0)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let r = reserved
        guard r != .zero, let s = superview as? NSScrollView else { super.setFrameSize(newSize); return }
        // Capped against the full area tile() gives, so a repeated set of the current size can't shrink it again.
        let full = NSScrollView.contentSize(forFrameSize: s.frame.size, horizontalScrollerClass: nil, verticalScrollerClass: nil,
                                            borderType: s.borderType, controlSize: .regular, scrollerStyle: .overlay)
        let i = s.contentInsets
        let w = min(newSize.width, full.width - i.left - i.right - r.width)
        let h = min(newSize.height, full.height - i.top - i.bottom - r.height)
        super.setFrameSize(NSSize(width: max(0, w), height: max(0, h)))
    }
}

/// NSScroller drawing only the knob. AppKit keeps doing the overlay show/fade and the dragging.
final class MScroller: NSScroller, MHoverAware {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    var endInset: CGFloat = MScroll.edgeInset
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var dragging = false { didSet { if dragging != oldValue { needsDisplay = true } } }

    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) { drawKnob() }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let k = rect(for: .knob)
        guard !k.isEmpty, knobProportion < 1 else { return }
        let r = MScroll.knobRect(k, in: bounds, vertical: bounds.height >= bounds.width, wide: hovered || dragging, endInset: endInset)
        MScroll.drawKnob(r, dragging: dragging)
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { hovered = p != nil }
    override func mouseDown(with event: NSEvent) {
        dragging = true
        super.mouseDown(with: event)   // AppKit's tracking loop; returns on mouse-up
        dragging = false
    }
}

/// The terminal's knob, drawn over the pane's right edge. Shown while scrolling or with the pointer near
/// the edge, faded 0.8 s after; draggable itself. Hidden whenever there is nothing scrolled away from
/// (no scrollback, or Claude's full-screen alternate screen).
final class MScrollIndicator: NSView, MHoverAware {
    /// Fraction scrolled (0 top … 1 bottom) and knob size (visible / total), from the terminal.
    private(set) var value: Double = 1
    private(set) var proportion: CGFloat = 1
    private(set) var enabled = false
    /// Scroll to a position (0…1) while the knob is dragged.
    var onScroll: ((Double) -> Void)?

    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true; refreshVisibility() } } }
    private var dragging = false { didSet { if dragging != oldValue { needsDisplay = true; refreshVisibility() } } }
    private var dragOffset: CGFloat = 0
    private var fadeWork: DispatchWorkItem?

    /// Width of the strip it lives in (pointer-near-edge zone).
    static let stripWidth: CGFloat = 16

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        alphaValue = 0
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    func update(value: Double, proportion: CGFloat, enabled: Bool, flash: Bool) {
        let changed = abs(value - self.value) > 0.0001 || abs(proportion - self.proportion) > 0.0001 || enabled != self.enabled
        self.value = max(0, min(1, value))
        self.proportion = max(0, min(1, proportion))
        self.enabled = enabled && proportion < 1
        if changed { needsDisplay = true }
        if flash && self.enabled { show() } else { refreshVisibility() }
    }

    private var knob: NSRect {
        let h = max(MScroll.hoverWidth * 3, bounds.height * proportion)
        let y = (bounds.height - h) * CGFloat(value)
        let k = NSRect(x: 0, y: y, width: bounds.width, height: h)
        return MScroll.knobRect(k, in: bounds, vertical: true, wide: hovered || dragging, endInset: MScroll.edgeInset)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard enabled else { return }
        MScroll.drawKnob(knob, dragging: dragging)
    }

    // Visibility: always with "Always show scroll bars"; else while scrolling, hovered or dragged.
    private func show() {
        fadeWork?.cancel()
        setAlpha(1, animated: false)
        scheduleFade()
    }

    private func refreshVisibility() {
        guard enabled else { fadeWork?.cancel(); setAlpha(0, animated: false); return }
        if MScroll.alwaysShow || hovered || dragging { fadeWork?.cancel(); setAlpha(1, animated: false) }
        else if alphaValue > 0 { scheduleFade() }
    }

    private func scheduleFade() {
        fadeWork?.cancel()
        guard !(MScroll.alwaysShow || hovered || dragging) else { return }
        let w = DispatchWorkItem { [weak self] in self?.setAlpha(0, animated: true) }
        fadeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + MScroll.fadeDelay, execute: w)
    }

    private func setAlpha(_ a: CGFloat, animated: Bool) {
        guard alphaValue != a else { return }
        // A fade is kept under Reduce Motion (it isn't movement); LUAR_MOTION=0 turns it off.
        if animated && MMotion.enabled {
            NSAnimationContext.runAnimationGroup { c in c.duration = MScroll.fadeDuration; c.timingFunction = DT.Motion.exit; animator().alphaValue = a }
        } else {
            alphaValue = a
        }
    }

    // Pointer near the edge shows it; only the knob itself takes clicks.
    var hoverZone: NSRect? { bounds }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { hovered = p != nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard enabled, alphaValue > 0, let sup = superview else { return nil }
        let p = convert(point, from: sup)
        return knob.insetBy(dx: -MScroll.edgeInset, dy: 0).contains(p) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        dragging = true
        dragOffset = p.y - knob.minY
    }
    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let h = knob.height + MScroll.edgeInset * 2
        let travel = bounds.height - h
        guard travel > 0 else { return }
        let v = Double(max(0, min(1, (p.y - dragOffset - MScroll.edgeInset) / travel)))
        value = v
        needsDisplay = true
        onScroll?(v)
    }
    override func mouseUp(with event: NSEvent) { dragging = false }
}

/// "Jump to latest ↓" with a count of new lines: shown while you're scrolled up into scrollback and
/// output keeps arriving. Click (or End) returns to the bottom.
final class MJumpPill: MInteractiveView {
    var newLines = 0 { didSet { if newLines != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true; updateLabel() } } }
    private var text: String { newLines > 0 ? "Jump to latest ↓  \(newLines > 999 ? "999+" : String(newLines)) new" : "Jump to latest ↓" }
    private var font: NSFont { DT.font(.footnote, .medium) }

    init(action: @escaping () -> Void) {
        super.init(frame: .zero)
        onClick = action
        isFocusable = false
        updateLabel()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func updateLabel() { accessibilityText = Look.paper ? paperText : text; words?.needsDisplay = true }
    private weak var words: NSView?
    override var isPressed: Bool { didSet { words?.needsDisplay = true } }
    override func hoverChanged() { super.hoverChanged(); words?.needsDisplay = true }

    override var intrinsicContentSize: NSSize {
        // On paper (.mw-jump): a raised slip with an arrow down, 28 high.
        if Look.paper { return NSSize(width: ceil(MType.line(paperText, font).width) + 16 + DT.Space.s6 + DT.Space.s12 * 2, height: DT.Size.control) }
        return NSSize(width: ceil(MDraw.size(text, font).width) + DT.Space.s12 * 2, height: DT.Size.control - DT.Space.s4)
    }

    override var washRadius: CGFloat { DT.look(DT.Radius.pill(bounds.height), DT.Radius.control) }
    // On paper: its paper is a layer above a wash, so the words' view draws hover and press.
    override func stateWash() -> DT.Wash? { Look.paper ? nil : looksPressed ? .pressed : isHovered ? .hover : nil }
    override var pressScale: CGFloat { DT.look(1, DT.Motion.pressScale) }

    private var paperText: String { newLines > 0 ? "Jump to latest, \(newLines > 999 ? "999+" : String(newLines)) new" : "Jump to latest" }
    private var back: PaperBack?
    override func viewWillMove(toSuperview v: NSView?) {
        super.viewWillMove(toSuperview: v)
        guard Look.paper, back == nil, v != nil else { return }
        // under the words: they are in a view of their own, above the paper
        let b = PaperBack(lift: .sheet, radius: DT.Radius.control)
        b.autoresizingMask = [.width, .height]
        b.frame = bounds
        addSubview(b)
        let w = Words(owner: self)
        w.autoresizingMask = [.width, .height]
        w.frame = bounds
        addSubview(w)
        words = w
        back = b
    }
    private final class Words: NSView {
        weak var owner: MJumpPill?
        init(owner: MJumpPill) { self.owner = owner; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
        override func draw(_ dirtyRect: NSRect) {
            guard let owner else { return }
            if owner.isHovered || owner.isPressed { MDraw.shape(bounds, radius: DT.Radius.control, fill: owner.isPressed ? DT.pressed : DT.hover) }
            MDraw.icon("arrow-down", size: 16, color: DT.ink, in: NSRect(x: DT.Space.s12, y: 0, width: 16, height: bounds.height))
            MDraw.words(owner.paperText, in: NSRect(x: DT.Space.s12 + 16 + DT.Space.s6, y: 0, width: bounds.width, height: bounds.height), font: owner.font, color: DT.ink)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if Look.paper { return }
        let radius = DT.Radius.pill(bounds.height)
        MDraw.shape(bounds.insetBy(dx: 0.5, dy: 0.5), radius: radius, fill: DT.panel, stroke: DT.line2)
        if !washIsLayer, let w = stateWash() { MDraw.shape(bounds, radius: radius, fill: w.color) }
        MDraw.text(text, in: bounds, font: font, color: DT.text, align: .center)
    }
}

// MARK: - Scroll edge

/// A divider that is earned (DESIGN.md §3b, "One surface"): a hairline at the top (or bottom) edge of a
/// scrolling region that shows only while content is scrolled under that edge, and fades out when it
/// isn't (in 80 ms, out 120 ms). Everywhere else a sheet or pop-up separates its parts by spacing alone.
///
///     let edge = MScrollEdge()          // add it, lay it out where the old divider was (1 pt tall)
///     edge.track(scroll)                // follows the scroll view by itself
///     edge.setVisible(list.scrollY > 0) // or drive it from a custom list
///
/// MSheet gives its title area one automatically when the content's main scroll view starts right under
/// the title (MSheet.trackScrollEdge(_:) for one it can't find).
final class MScrollEdge: NSView {
    enum Edge { case top, bottom }
    let edge: Edge
    private let line = MLayerView(fill: DT.line, radius: 0)
    private(set) var isShowing = false
    private weak var scroll: NSScrollView?

    init(edge: Edge = .top) {
        self.edge = edge
        super.init(frame: .zero)
        line.autoresizingMask = [.width, .height]
        line.isHidden = true
        addSubview(line)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: DT.Space.hairline) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); if line.frame != bounds { line.frame = bounds } }

    /// Follows `scroll`: shown while its content is scrolled past this edge. Cheap: one comparison per
    /// scroll step, an animation only when the answer changes.
    func track(_ scroll: NSScrollView) {
        guard self.scroll !== scroll else { return }
        if let old = self.scroll {
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: old.contentView)
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: old.documentView)
        }
        self.scroll = scroll
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        if let doc = scroll.documentView {
            doc.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.frameDidChangeNotification, object: doc)
        }
        refresh(animated: false)
    }

    @objc private func scrolled() { refresh() }

    /// Re-reads the tracked scroll view.
    func refresh(animated: Bool = true) {
        guard let scroll, let doc = scroll.documentView else { setVisible(false, animated: animated); return }
        let clip = scroll.contentView.bounds
        let above = doc.isFlipped ? clip.minY - doc.frame.minY : doc.frame.maxY - clip.maxY
        let below = doc.isFlipped ? doc.frame.maxY - clip.maxY : clip.minY - doc.frame.minY
        setVisible((edge == .top ? above : below) > 0.5, animated: animated)
    }

    func setVisible(_ on: Bool, animated: Bool = true) {
        guard on != isShowing else { return }
        isShowing = on
        let go = animated && MMotion.canAnimate(self)
        if on {
            line.isHidden = false
            if go { MMotion.appear(line, duration: DT.Motion.fast) }
        } else if go {
            MMotion.disappear(line) { [weak self] in if self?.isShowing == false { self?.line.isHidden = true } }
        } else {
            line.layer?.removeAllAnimations()
            line.isHidden = true
        }
    }
}
