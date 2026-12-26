import AppKit

// Pop-up components (docs/DESIGN.md): the one pop-up surface (12 pt, panel fill, line2 border, the single
// shadow) and what is built on it: MSheet (centred overlay, V3), MPopover (anchored), MMenu / MMenuRow,
// MSelect (a button that opens a menu) and MToast. All live inside the window as subviews, never as
// child windows, are created on open and released on close, and dismiss on Esc or an outside click.
//
// Motion (spec 9b.7): pop-ups fade in and rise (sheets and toasts 8 pt, popovers and menus 4 pt away from
// their anchor) over 180 ms with the standard ease-out, the scrim fading with them; they leave over 120 ms
// with the exit curve, from wherever they are (closing mid-open reverses). Dismissing hands back focus,
// the pointer and clicks at once; the view stays only to fade, then is removed and released.

// MARK: - Pop-up surface

/// How pop-ups paint. On screen the scrim and the card are plain layer properties (background colour,
/// corner radius, border, one shadow from a shadow path), composited by the GPU: no backing store, no CPU
/// blur, no 64-bit image conversion on open (docs/BENCH.md: the draw(_:) card cost ~70 ms per ⌘K).
/// `cacheDisplay` (the `--component-png` / `--window-png` screenshot path) only sees draw(_:) content, so
/// windows that are off every screen (those renders) draw the same look in draw(_:) instead.
@MainActor
enum MOverlayPaint {
    /// Force one path (tests; `LUAR_OVERLAY_DRAW=1` for an A/B bench of the old draw(_:) path). nil:
    /// layer properties on screen, draw(_:) for off-screen renders.
    static var forceDraw: Bool? = ProcessInfo.processInfo.environment["LUAR_OVERLAY_DRAW"].map { $0 == "1" }

    static func usesLayers(_ window: NSWindow?) -> Bool {
        if let forceDraw { return !forceDraw }
        guard let window else { return true }
        let f = window.frame
        return NSScreen.screens.contains { $0.frame.intersects(f) }
    }

    /// A dynamic DT colour resolved for `view`'s appearance.
    static func cg(_ color: NSColor, for view: NSView) -> CGColor {
        var out = color.cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance { out = color.cgColor }
        return out
    }
}

/// The pop-up elevation: a 12 pt card with the single shadow. The view is larger than the card by
/// `margin` on every side so the shadow has room; `cardRect` is where content goes. On screen the card is
/// a layer-backed backdrop view (fill, radius, line2 border, shadowPath shadow), so opening a sheet costs
/// no CPU drawing; off-screen renders draw it in draw(_:) (MOverlayPaint).
final class MPopupSurface: NSView, MGrounded {
    var ground: Ground? { .paper }
    let margin: CGFloat
    var cardRect: NSRect { bounds.insetBy(dx: margin, dy: margin) }
    /// Luar's paper, to grow and shrink.
    var paper: PaperBack? { backdrop as? PaperBack }
    private let backdrop: NSView = Look.paper ? PaperBack(lift: .floating, radius: DT.Radius.card) : CardBackdrop()
    /// On paper: 16 for a sheet, 12 for everything else that floats.
    var radius: CGFloat = DT.Radius.card { didSet { (backdrop as? PaperBack)?.skin.radius = radius; needsDisplay = true } }

    init(margin: CGFloat = DT.Elevation.popupMargin) {
        self.margin = margin
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(backdrop)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { MOverlayPaint.usesLayers(window) }
    override func updateLayer() {}

    override func layout() {
        super.layout()
        if backdrop.frame != cardRect { backdrop.frame = cardRect }
        backdrop.isHidden = !wantsUpdateLayer
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        backdrop.isHidden = !wantsUpdateLayer
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Off-screen renders only (see MOverlayPaint); on screen the backdrop's layer is the card.
        if Look.paper {
            MPaperPicture.draw(in: bounds.insetBy(dx: min(0, self.margin - DT.Lift.room), dy: min(0, self.margin - DT.Lift.room))) { c, scale in
                var skin = PaperSkin(fill: .pop, radius: self.radius, hair: .floating, light: true)
                skin.radius = self.radius
                MPaperPicture.raised(self.cardRect, skin: skin, lift: .floating, dark: DT.isDark(self.effectiveAppearance), c, scale: scale)
            }
            return
        }
        let r = cardRect, radius = DT.Radius.card
        NSGraphicsContext.saveGraphicsState()
        DT.Elevation.popupShadow(dark: DT.isDark(effectiveAppearance)).set()
        DT.panel.setFill()
        MDraw.rounded(r, radius).fill()
        NSGraphicsContext.restoreGraphicsState()
        MDraw.shape(r, radius: radius, fill: DT.panel, stroke: DT.line2)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Clicks in the shadow margin fall through to whatever is behind (the overlay host).
        let p = convert(point, from: superview)
        guard cardRect.contains(p) else { return nil }
        let hit = super.hitTest(point)
        return hit === backdrop ? self : hit
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true; backdrop.needsDisplay = true }

    /// The card as layer properties. Unflipped on purpose: a negative shadow offset then points down, as
    /// the NSShadow token does.
    private final class CardBackdrop: NSView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
        }
        required init?(coder: NSCoder) { fatalError() }
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {
            guard let layer else { return }
            let radius = DT.Radius.card
            let dark = DT.isDark(effectiveAppearance)
            let token = DT.Elevation.popupShadow(dark: dark)
            layer.contents = nil
            layer.backgroundColor = MOverlayPaint.cg(DT.panel, for: self)
            layer.cornerRadius = radius
            layer.cornerCurve = .continuous
            layer.borderWidth = DT.Space.hairline
            layer.borderColor = MOverlayPaint.cg(DT.line2, for: self)
            layer.shadowColor = MOverlayPaint.cg(token.shadowColor ?? .black, for: self)
            layer.shadowOpacity = 1
            // NSShadow's blur radius is about twice a CALayer shadow radius for the same softness.
            layer.shadowRadius = token.shadowBlurRadius / 2
            layer.shadowOffset = token.shadowOffset
            layer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        override func setFrameSize(_ newSize: NSSize) {
            let changed = newSize != frame.size
            super.setFrameSize(newSize)
            if changed { needsDisplay = true }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}

// MARK: - Overlay host (shared by sheet, popover, menu)

/// While a sheet or pop-up is open the overlay owns the pointer: arrow by default, I-beam only over its own
/// editable text. Cursor rects underneath (SwiftTerm's I-beam rect, which a covering sibling doesn't
/// stop) are switched off for the window while any overlay is up, and rebuilt when the last one closes.
/// Hover follows the same rule (OverlayHover).
@MainActor
enum OverlayCursor {
    private static var hosts: [ObjectIdentifier: NSWindow] = [:]

    static func covers(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return hosts.values.contains { $0 === window }
    }

    fileprivate static func set(_ host: MOverlayHost, window: NSWindow?) {
        let id = ObjectIdentifier(host)
        let old = hosts[id]
        hosts[id] = window
        if let window, old !== window, window.areCursorRectsEnabled {
            window.disableCursorRects()
            NSCursor.arrow.set()
        }
        if let old, old !== window, !covers(old) {
            old.enableCursorRects()
            func walk(_ v: NSView) { old.invalidateCursorRects(for: v); v.subviews.forEach(walk) }
            if let root = old.contentView { walk(root) }
            old.resetCursorRects()
        }
    }
}

/// A view that lies over everything below it in its superview while it is open: the overlay host (sheets,
/// popovers, menus) and the confirm dialogs inside a page. It calls `OverlayHover.track(self)` whenever its window
/// or its open state changes.
@MainActor
protocol MCoveringView: NSView {
    /// False once it is dismissed, even while it still fades out.
    var isCovering: Bool { get }
}

/// Something a menu can be opened from, or that a button with one stands in.
@MainActor protocol MOpener: NSView {
    var menuIsOpen: Bool { get set }
    var litForParts: Bool { get }
}

/// Nothing under an open overlay reacts to the pointer (DESIGN.md §3 "Hover means clickable": a click there only
/// closes the overlay). `Hover` asks here, and so does whoever shows something for the pointer by itself.
@MainActor
enum OverlayHover {
    private struct Open { weak var view: (any MCoveringView)?; weak var window: NSWindow? }
    private static var covering: [ObjectIdentifier: Open] = [:]

    /// Where the pointer is, in the window; a film has a made-up one.
    static func pointer(in window: NSWindow) -> NSPoint {
        #if DEBUG
        if let p = Film.pointer { return p }
        #endif
        return window.mouseLocationOutsideOfEventStream
    }

    /// True while an open overlay lies over `view`. What is inside the top overlay isn't covered; a sheet's rows
    /// are while a menu is open over the sheet, and are not again once it closes.
    static func covers(_ view: NSView) -> Bool {
        guard !covering.isEmpty, let window = view.window, covering.values.contains(where: { $0.window === window }) else { return false }
        var v = view
        while let parent = v.superview {
            for s in parent.subviews.reversed() {
                if s === v { break }
                if let c = s as? any MCoveringView, c.isCovering { return true }
            }
            v = parent
        }
        return false
    }

    static func track(_ cover: any MCoveringView) {
        let id = ObjectIdentifier(cover)
        let was = covering[id]?.window
        let now = cover.isCovering ? cover.window : nil
        guard was !== now else { return }
        covering[id] = now.map { Open(view: cover, window: $0) }
        covering = covering.filter { $0.value.view != nil }
        if let was { Hover.ask(in: was, .covered) }
        if let now { Hover.ask(in: now, .covered) }
    }
}

/// A transparent (or scrimmed) view over the whole window content. It owns one pop-up surface, eats
/// clicks outside it (dismissing), handles Esc, and restores the previous first responder on close.
@MainActor
class MOverlayHost: NSView, MCoveringView, MStacked {
    var level: OverlayLevel { scrim ? .sheet : .menu }
    let surface: MPopupSurface
    let content: NSView
    var onDismiss: (() -> Void)?
    let scrim: Bool
    private weak var previousResponder: NSResponder?
    private(set) var isDismissed = false
    var isCovering: Bool { !isDismissed }
    /// On screen the scrim is its own layer so it can fade with the card (off-screen renders paint it in
    /// draw(_:)).
    fileprivate let scrimView = MLayerView(fill: DT.look(DT.scrim, DT.veil), radius: 0)
    /// Asked before Escape closes it: true when the content used the key itself (it left a field, went a step back).
    var onEscape: (() -> Bool)?

    init(content: NSView, scrim: Bool) {
        self.content = content
        self.scrim = scrim
        surface = MPopupSurface()
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        if scrim {
            scrimView.drawsOffscreen = false
            scrimView.autoresizingMask = [.width, .height]
            addSubview(scrimView)
        }
        addSubview(surface)
        surface.addSubview(content)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        OverlayCursor.set(self, window: isDismissed ? nil : window)
        OverlayHover.track(self)
    }

    /// Dismissed, it stays in the window, hidden, to open again (`MSheet.reopen`). A view that leaves its window
    /// and comes back draws everything it shows again, whatever its redraw policy; a hidden one keeps its layers.
    fileprivate(set) var staysInWindow = false

    // Cursor rects are off while the overlay is up, so it sets the cursor as the pointer moves: the
    // I-beam over its own editable text, the arrow everywhere else (scrim, card, terminal underneath).
    private var cursorArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorArea { removeTrackingArea(cursorArea) }
        let t = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        cursorArea = t
    }
    override func cursorUpdate(with event: NSEvent) { pickCursor(event) }
    override func mouseMoved(with event: NSEvent) { pickCursor(event); super.mouseMoved(with: event) }

    private func pickCursor(_ event: NSEvent) {
        guard let sup = superview else { return }
        let hit = hitTest(sup.convert(event.locationInWindow, from: nil))
        let text: Bool
        if let tv = hit as? NSTextView { text = tv.isEditable || tv.isSelectable }
        else if let tf = hit as? NSTextField { text = tf.isEditable }
        else { text = false }
        (text ? NSCursor.iBeam : NSCursor.arrow).set()
    }

    /// Where the card goes, in the host's coordinates (subclasses position it).
    func cardFrame() -> NSRect { .zero }
    /// Where the card starts as it fades in and goes as it fades out, on y in host coordinates (flipped:
    /// positive is down). Sheets rise from below; popovers come from their anchor's side.
    var motionOffset: CGFloat { DT.Motion.rise }
    /// Inner padding between card edge and content.
    var contentInset: NSEdgeInsets { NSEdgeInsets() }

    func attach(to window: NSWindow) {
        guard let root = window.contentView else { return }
        frame = root.bounds
        autoresizingMask = [.width, .height]
        unseen(true)
        root.stack(self)
        arrive(in: window)
    }

    /// In the window: sized, focused and faded in.
    private func arrive(in window: NSWindow) {
        arrived = CACurrentMediaTime()
        // A field being edited: remember the field, not the window's shared field editor (which the
        // pop-up's own field takes over).
        var previous = window.firstResponder
        if let ed = previous as? NSTextView, ed.isFieldEditor, let field = ed.delegate as? NSTextField { previous = field }
        // One that stayed in the window may already have its own field ready: that is not where to go back to.
        if (previous as? NSView)?.isDescendant(of: self) != true { previousResponder = previous }
        layoutSubtreeIfNeeded()
        needsLayout = true
        layout()
        if Look.paper { window.makeFirstResponder(self) }   // what has a field to type in puts the caret there itself
        else if let first = firstKeyView(in: content) { window.makeFirstResponder(first) } else { window.makeFirstResponder(self) }
        surface.paper?.displayIfNeeded()
        CATransaction.begin()
        unseen(false)
        moveIn()
        onlyWhileMoving(way.time + 0.03)
        CATransaction.commit()
        if Look.paper { holdKeyboard(in: window) }
    }
    /// Whatever draws the window while a pop-up is still being put together (a field that gets the keyboard, a page that
    /// starts) must not show it: without this it stood there for a frame, whole, before it began to grow.
    private func unseen(_ on: Bool) {
        guard Look.paper, !on || MMotion.canAnimate(window?.contentView ?? self) || window == nil else { return }
        for v in [scrimView, surface] as [NSView] { v.alphaValue = on ? 0 : 1 }
    }

    /// At rest the layers have the finished sheet's values, and what is seen of its movement are animations over them. So that a
    /// movement that begins late, or is dropped, shows nothing instead of the whole sheet, the host itself is transparent
    /// until it has begun; only an animation of this same commit makes it visible. `lands`: seconds until it stands.
    private func onlyWhileMoving(_ lands: TimeInterval, closing: Bool = false) {
        guard Look.paper, let l = layer, MMotion.canAnimate(surface), Self.moves(surface.layer) else { alphaValue = 1; return }
        #if DEBUG
        if Film.careless { alphaValue = 1; return }
        #endif
        let on = CABasicAnimation(keyPath: "opacity")
        on.fromValue = 1; on.toValue = 1
        on.duration = lands
        // (what is seen already, or takes another's place, must not go for a frame either)
        on.fillMode = closing || takesOver || l.animation(forKey: "luar.begun") != nil ? .both : .forwards
        takesOver = false
        on.isRemovedOnCompletion = false
        alphaValue = 0
        l.add(on, forKey: "luar.begun")
        landing += 1
        let mine = landing
        guard !closing else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + lands) { [weak self] in
            MainActor.assumeIsolated { if let self, self.landing == mine { self.lands() } }
        }
    }
    private var landing = 0
    /// It comes in the place of another one that is seen.
    fileprivate var takesOver = false
    /// Its own values count again.
    private func lands() {
        landing += 1
        alphaValue = 1
        layer?.removeAnimation(forKey: "luar.begun")
    }
    private static func moves(_ l: CALayer?) -> Bool {
        guard let l else { return false }
        return ([l] + (l.sublayers ?? [])).contains { $0.animationKeys()?.contains { $0.hasPrefix("luar.") } == true }
    }

    /// The way in and the way out. `moveOut` calls `then` when nothing of it can be seen any more.
    fileprivate func moveIn() {
        if scrim, !skipScrimFade { MMotion.enter(scrimView, offsetY: 0) }
        if Look.paper { open(true) } else { MMotion.enter(surface, offsetY: motionOffset) }
    }
    fileprivate func moveOut(keepScrim: Bool, then: @escaping () -> Void) {
        if scrim {
            if keepScrim { scrimView.isHidden = true } else { MMotion.exit(scrimView, offsetY: 0) {} }
        }
        if Look.paper { open(false, then) } else { MMotion.exit(surface, offsetY: motionOffset, completion: then) }
    }

    /// How far it is open, 0 to 1.
    fileprivate let way = Traveller()
    fileprivate var gone: (() -> Void)?
    /// Luar's menus and questions: out of the control that asked for them and back, from a little smaller. Turned round
    /// on the way it goes back from there. Two of one control that follow each other are one: the new one starts from
    /// where the old one was (`takeOver`).
    private func open(_ on: Bool, _ then: (() -> Void)? = nil) {
        guard MMotion.canAnimate(surface), let l = surface.layer, let p = growPoint else { then?(); return }
        let calm = MMotion.reduceMotion, time = calm ? DT.Motion.quick : on ? DT.Motion.menu : DT.Motion.menuOut
        let done = then.map { t in { [weak self] in if self?.gone != nil { self?.gone = nil; t() } } }
        gone = done
        MOverlayHost.after(time, done) {
            way.go(from: [on ? 0 : 1], given: carried, to: [on ? 1 : 0], over: time, holds: !on, clock: l) { f, s in
                // (layers of flipped views count from the top as they do, whatever `contentsAreFlipped` says: by that menus grew
                // from their far end)
                let q = surface.convert(p, from: self), k = Double(DT.Motion.menuScale)
                l.play("opacity", f.map { Travel.ease($0[0], 0, 0.85) }, s)
                if !calm { l.play("transform", f.map { NSValue(caTransform3D: l.pose(scale: k + (1 - k) * $0[0], about: q)) }, s) }
            }
        }
        carried = nil
    }
    private var carried: (at: [Double], speed: [Double])?
    /// `old` stood here and is on its way out: it goes at once, and this one goes on from there.
    func takeOver(_ old: MOverlayHost?) {
        guard Look.paper, let old, old.isDismissed, old.window != nil, let now = old.way.now else { return }
        carried = now
        takesOver = true
        let g = old.gone
        old.gone = nil
        old.way.stop()
        old.isHidden = true
        if g != nil { old.leave() }
    }
    /// `then` in the turn in which the animations of `body` have ended; a window that stopped drawing never says so.
    fileprivate static func after(_ seconds: TimeInterval, _ then: (() -> Void)?, _ body: () -> Void) {
        guard let then else { body(); return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { then() } }
        body()
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + DT.Motion.quick) { MainActor.assumeIsolated { then() } }
    }

    // MARK: The keyboard stays in here (on paper)

    private var watch: NSKeyValueObservation?
    /// While it is open, the keyboard can't go to what lies behind it (Tab past the last control, a session that opens
    /// by itself): it comes back to the first thing in here. What lies over it may have it.
    private func holdKeyboard(in window: NSWindow) {
        watch = window.observe(\.firstResponder) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.takeBackKeyboard() } }
        }
    }
    private func takeBackKeyboard() {
        guard !isDismissed, let window, window.attachedSheet == nil, !OverlayHover.covers(self) else { return }
        // The control that had it was taken away: the window itself has the keyboard then, and no key does anything.
        if window.firstResponder === window { giveKeyboard(to: inside, in: window); return }
        guard let v = window.firstResponder as? NSView else { return }
        let real = (v as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil } ?? v
        guard real !== self, !real.isDescendant(of: self) else { inside = real; return }
        giveKeyboard(to: inside, in: window)
    }
    /// The last thing in here that had the keyboard.
    private weak var inside: NSView?
    fileprivate func giveKeyboard(to v: NSView?, in window: NSWindow) {
        guard let v, v.window === window, v.isDescendant(of: self), !v.isHiddenOrHasHiddenAncestor else { window.makeFirstResponder(self); return }
        if let f = v.superview as? MTextField { f.focus() } else if !v.acceptsFirstResponder || !window.makeFirstResponder(v) { window.makeFirstResponder(self) }
    }

    /// Where the surface grows from (host coordinates); nil: it fades in and rises.
    var growPoint: NSPoint? { nil }

    /// Puts a host that will be opened later in the window without showing it: drawn once at full transparency,
    /// then hidden, so opening it draws nothing. `then` runs once it is hidden.
    fileprivate func waitInWindow(_ window: NSWindow, then: @escaping () -> Void) {
        guard let root = window.contentView else { return }
        staysInWindow = true
        isDismissed = true
        alphaValue = 0
        frame = root.bounds
        autoresizingMask = [.width, .height]
        root.stack(self)
        layoutSubtreeIfNeeded()
        // Two turns: this one's commit draws the layers.
        DispatchQueue.main.async { DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isDismissed { self.isHidden = true }
                self.alphaValue = 1
                then()
            }
        } }
    }

    /// Opens a host that stayed in the window. False (and out of the window) when it can't: another window, or
    /// something came to lie over it.
    fileprivate func arriveAgain(in window: NSWindow, onDismiss: (() -> Void)?) -> Bool {
        guard isDismissed, staysInWindow, let root = window.contentView, root.subviews.last(where: { (($0 as? any MStacked)?.level ?? .sheet) == .sheet && ($0 === self || ($0 as? MOverlayHost)?.isDismissed != true) }) === self else {
            removeFromSuperview()
            return false
        }
        isDismissed = false
        self.onDismiss = onDismiss
        alphaValue = 1
        scrimView.isHidden = false
        isHidden = false
        unseen(true)
        OverlayCursor.set(self, window: window)
        OverlayHover.track(self)
        needsLayout = true
        arrive(in: window)
        return true
    }

    /// Faded out: gone, or waiting for the next time.
    fileprivate func leave() {
        guard staysInWindow, window != nil else { removeFromSuperview(); return }
        isHidden = true
        if Look.paper { lands() }
        for v in [scrimView, surface] as [NSView] { v.layer?.removeAllAnimations() }
    }

    /// A sheet replacing another one: the scrim is already there, so it neither fades out nor in.
    fileprivate var skipScrimFade = false

    private func firstKeyView(in view: NSView) -> NSView? {
        if let f = view as? MTextField { return f.field }
        if view.acceptsFirstResponder, view !== content, view is NSTextField { return view }
        for v in view.subviews { if let f = firstKeyView(in: v) { return f } }
        return nil
    }

    override func layout() {
        super.layout()
        // Fading out with its content already handed to a new pop-up (a reused launcher): leave it be.
        guard holdsContent else { return }
        let card = cardFrame().integral
        let m = surface.margin
        surface.frame = card.insetBy(dx: -m, dy: -m)
        let i = contentInset
        place(content: NSRect(x: m + i.left, y: m + i.top, width: card.width - i.left - i.right, height: card.height - i.top - i.bottom))
        if scrimView.frame != bounds { scrimView.frame = bounds }
    }

    fileprivate var holdsContent: Bool { content.superview === surface }
    /// `r` in the surface's coordinates.
    fileprivate func place(content r: NSRect) { content.frame = r }

    // On screen the scrim is `scrimView`, a layer colour (no full-window backing store); off-screen renders
    // paint it in draw(_:) (MOverlayPaint).
    override var wantsUpdateLayer: Bool { MOverlayPaint.usesLayers(window) }
    override func updateLayer() { layer?.backgroundColor = nil }

    /// Fading out: clicks go to whatever is underneath already.
    override func hitTest(_ point: NSPoint) -> NSView? { isDismissed ? nil : super.hitTest(point) }

    override func draw(_ dirtyRect: NSRect) {
        if scrim { DT.look(DT.scrim, DT.veil).setFill(); bounds.fill(using: .sourceOver) }
    }

    // A click that nothing on the card wanted climbs up to here just as one beside it does. So where it is decides, never who
    // passed it on: it closes only when it was pressed and let go outside the card.
    private var pressedOutside = false
    fileprivate private(set) var arrived: CFTimeInterval = 0
    /// On the card, its edge included.
    func isOnCard(_ event: NSEvent) -> Bool { cardRect.contains(convert(event.locationInWindow, from: nil)) }
    /// Where the card is, in the host's coordinates. (It may still be growing: what counts is where it will stand.)
    private var cardRect: NSRect { convert(surface.cardRect, from: surface) }
    private func up(_ event: NSEvent) {
        let began = pressedOutside
        pressedOutside = false
        // the second half of a double click on the control that opened it lands here
        if event.clickCount > 1, CACurrentMediaTime() - arrived < NSEvent.doubleClickInterval { return }
        if began, !isOnCard(event) { clickedOutside() }
    }
    /// A click beside it.
    func clickedOutside() { dismiss() }
    /// It is on its way out.
    fileprivate func leaves() {}

    override func mouseDown(with event: NSEvent) { pressedOutside = !isOnCard(event) }
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { up(event) }
    override func rightMouseDown(with event: NSEvent) { pressedOutside = !isOnCard(event) }
    override func rightMouseDragged(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) { up(event) }
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    /// A scroll beside a menu closes it, but only one that somebody makes. A trackpad says "scroll" for less: a second finger
    /// that comes to rest beside the one that presses, and a list that still rolls out while its control is pressed. Those
    /// closed the menu in the moment it opened, and all one saw was the button giving a little.
    override func scrollWheel(with event: NSEvent) {
        guard !scrim, !isOnCard(event) else { return }
        let by = abs(event.scrollingDeltaX) + abs(event.scrollingDeltaY)
        guard Look.paper else { dismiss(); return }
        guard event.momentumPhase.isEmpty else { return }
        if event.phase.isEmpty { if by > 0, CACurrentMediaTime() - arrived > 0.15 { dismiss() }; return }   // a wheel's notch
        if event.phase.contains(.began) { scrolled = 0 }
        guard let was = scrolled else { return }
        scrolled = event.phase.isDisjoint(with: [.ended, .cancelled]) ? was + by : nil
        if was + by >= 10 { dismiss() }
    }
    /// How far the fingers have gone since they began, if they began after it opened.
    private var scrolled: CGFloat?

    override func cancelOperation(_ sender: Any?) { escape() }
    func escape() { if onEscape?() != true { dismiss() } }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { escape() } else { super.keyDown(with: event) }
    }

    /// Esc anywhere inside: the field editor and controls pass cancelOperation up the responder chain to here.
    /// Focus, the pointer and clicks go back at once, exactly as if the view were already gone; the card
    /// then fades out (120 ms) and the host removes itself.
    func dismiss() { dismiss(keepScrim: false) }

    fileprivate func dismiss(keepScrim: Bool) {
        guard !isDismissed else { return }
        isDismissed = true
        watch = nil
        let window = self.window
        OverlayCursor.set(self, window: nil)
        OverlayHover.track(self)
        // What removing the view did to focus inside it, before handing focus back.
        if let w = window, let fr = w.firstResponder as? NSView, fr === self || fr.isDescendant(of: self) { w.makeFirstResponder(nil) }
        restoreFocus(in: window)
        leaves()
        onDismiss?()
        onDismiss = nil
        moveOut(keepScrim: keepScrim) { [weak self] in if self?.isDismissed == true { self?.leave() } }
        if window != nil, !isHidden { onlyWhileMoving(1, closing: true) }
    }

    /// DESIGN.md §3 "After a pop-up closes" (review r5 finding 7): the keyboard goes back to what you were
    /// typing in (a field, else the terminal), never to the button that opened the pop-up. A pop-up opened
    /// from inside another one (a menu in Settings) hands it back to that sheet instead, so Esc still closes it.
    private func restoreFocus(in window: NSWindow?) {
        guard let window else { return }
        if let v = previousResponder as? NSView, v.window === window,
           let outer = (v as? MOverlayHost) ?? MFocus.overlayHost(of: v) as? MOverlayHost, outer !== self, !outer.isDismissed {
            outer.giveKeyboard(to: v, in: window)     // a field takes it only when asked by name
            return
        }
        MFocus.restore(previousResponder, in: window)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

// MARK: - Sheet (V3)

/// A centred overlay sheet with a scrim: Settings, Accounts, Activity, Usage, Resume and the launcher all
/// open this way (spec 9b V3). Created on open, released on close: the host holds the content, the
/// window's view tree holds the host, and nothing else keeps either once it is dismissed.
///
///     MSheet.present(settingsView, in: window, width: 720, title: "Settings")
///
/// Esc, a click on the scrim or the close button dismisses it. One sheet at a time.
///
/// One surface (DESIGN.md §3b): the title is part of the sheet, on the same fill, separated from the body
/// by spacing only. The hairline under it appears only while the body is scrolled under it (MScrollEdge,
/// found automatically: the content's widest scroll view that starts at its top).
@MainActor
final class MSheet: MOverlayHost, MTipSide {
    var tipSide: TipSide { .above }
    private static weak var shown: MSheet?
    /// The open sheet; nil once it is dismissed, even while it fades out.
    static var current: MSheet? { shown.flatMap { $0.isDismissed ? nil : $0 } }

    /// Where every sheet body's content starts and ends horizontally: the title's 24 pt line (review r2
    /// P2-8 / P1-2). Bodies inset their rows, separators and cards by this on both sides.
    static let bodyInset = DT.Space.s24

    private var width: CGFloat
    private let header: SheetHeader?

    // On paper
    /// Where a sheet stands in its window. All keep `margin` clear of its edges.
    enum Place {
        case middle
        /// ⌘K: a tenth of the way down.
        case palette
        /// As if it were this high: its top edge stays where it is when the height changes.
        case steady(CGFloat)
    }
    static let margin = DT.look(DT.Space.s24 * 2, DT.Space.s16)
    private var stands = Place.middle
    /// Opened by key it is there at once, without a movement (⌘K).
    private var atOnce = false
    private var clip: PaperClip?
    /// Where it came out of and goes back into.
    private var home: OriginPlace?
    /// What was on the screen when it took over from another sheet, open or still leaving: it starts from there.
    private weak var before: MSheet?
    private var run = 0

    /// `title` adds a 52 pt header with the title (headline semibold) and a close button; without a title
    /// the content draws its own top (the launcher's search field) and Esc / scrim still dismiss.
    ///
    /// `stays`: the sheet waits hidden in the window once dismissed, for `reopen`; the caller holds it and takes it
    /// out (`removeFromSuperview`) when it is done with it. For a sheet opened over and over (the launcher).
    ///
    /// On paper: `from` is the control it grows out of, the clicked one unless said otherwise; opened by a key it is simply
    /// there. A sheet in the place of another starts from that one's paper, and goes back where the first one came from.
    @discardableResult
    static func present(_ content: NSView, in window: NSWindow, width: CGFloat, title: String? = nil, name: String? = nil, place: Place = .middle, from: NSView? = nil,
                        inRow: Bool = false, atOnce: Bool = false, stays: Bool = false, onDismiss: (() -> Void)? = nil) -> MSheet {
        if Look.paper {
            // From one sheet to the next in a row, or back: the button that was clicked goes with the sheet it is on, so all
            // of them go back into the control the first one came out of.
            let origin = inRow ? nil : source(from, in: window).map(OriginPlace.init), old = replace(in: window)
            let sheet = MSheet(content: content, width: width, title: title, name: name)
            sheet.staysInWindow = stays
            sheet.onDismiss = onDismiss
            sheet.stands = place
            sheet.atOnce = atOnce
            sheet.comes(from: origin, after: old)
            sheet.attach(to: window)
            shown = sheet
            return sheet
        }
        // Sheet to sheet: the scrim stays put (no dip or double darkening) while the cards crossfade.
        let replacing = current != nil && current?.window === window
        current?.dismiss(keepScrim: replacing)
        let sheet = MSheet(content: content, width: width, title: title)
        sheet.staysInWindow = stays
        sheet.onDismiss = onDismiss
        sheet.skipScrimFade = replacing
        sheet.attach(to: window)
        shown = sheet
        return sheet
    }

    /// A sheet that stays, put in the window ahead of its first opening.
    static func prepare(_ content: NSView, in window: NSWindow, width: CGFloat, name: String? = nil, place: Place = .middle, atOnce: Bool = false, then: @escaping () -> Void) -> MSheet {
        let sheet = MSheet(content: content, width: width, title: nil, name: name)
        sheet.stands = place
        sheet.atOnce = atOnce
        sheet.waitInWindow(window, then: then)
        return sheet
    }

    /// Opens a sheet that stayed in the window, as `present` would a new one. False: present a new one.
    func reopen(in window: NSWindow, from: NSView? = nil, onDismiss: (() -> Void)?) -> Bool {
        if Look.paper {
            let origin = Self.source(from, in: window).map(OriginPlace.init), old = Self.replace(in: window)
            standStill()
            comes(from: origin, after: old)
        }
        guard Self.current == nil else { removeFromSuperview(); return false }
        if !Look.paper { skipScrimFade = false }
        guard arriveAgain(in: window, onDismiss: onDismiss) else { return false }
        Self.shown = self
        return true
    }

    private init(content: NSView, width: CGFloat, title: String?, name: String? = nil) {
        self.width = width
        header = title.map { SheetHeader(title: $0) }
        super.init(content: content, scrim: true)
        surface.radius = DT.Radius.sheet
        if let header {
            surface.addSubview(header)
            header.close.onClick = { [weak self] in self?.dismiss() }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.sheet)
        setAccessibilityLabel(title ?? name)
        guard Look.paper else { return }
        setAccessibilityModal(true)
        let c = PaperClip(radius: DT.Radius.sheet, page: true)
        surface.addSubview(c)
        c.page?.addSubview(content)
        if let header { c.page?.addSubview(header) }
        clip = c
    }

    required init?(coder: NSCoder) { fatalError() }

    override var holdsContent: Bool { clip.map { content.superview === $0.page } ?? super.holdsContent }
    override func place(content r: NSRect) {
        guard let clip else { return super.place(content: r) }
        if clip.frame != surface.cardRect { clip.frame = surface.cardRect }
        content.frame = r.offsetBy(dx: -surface.margin, dy: -surface.margin)
    }

    /// The most it may measure in this window.
    var room: NSSize {
        let m = Self.margin
        return NSSize(width: max(120, bounds.width - m * 2), height: max(120, bounds.height - (Look.paper ? top(for: nil) + m : m * 2)))
    }
    /// Where its upper edge stands; nil: at its highest.
    private func top(for height: CGFloat?) -> CGFloat {
        let m = Self.margin, h = bounds.height
        switch stands {
        case .middle: return height.map { max(m, ((h - $0) / 2).rounded(.down)) } ?? m
        case .palette: return min(max(h * 0.11, 28), 110).rounded()
        case .steady(let most): return max(m, ((h - most) / 2).rounded(.down))
        }
    }

    /// The sheet's height: the content's fitting height, capped to the window with 48 pt clear above and below.
    override func cardFrame() -> NSRect {
        let maxH = room.height
        let w = min(width, room.width)
        // The width it will have, so measuring it doesn't resize it back and forth.
        let inner = w - contentInset.left - contentInset.right
        if content.frame.width != inner { content.frame.size.width = inner }
        let fit = content.fittingSize.height
        let h = min(maxH, (fit > 0 ? fit : content.frame.height) + (header == nil ? 0 : DT.Size.headerBar))
        if Look.paper { return NSRect(x: ((bounds.width - w) / 2).rounded(.down), y: top(for: h), width: w, height: h) }
        return NSRect(x: (bounds.width - w) / 2, y: max(DT.Space.s24 * 2, (bounds.height - h) / 2 - DT.Space.s24), width: w, height: h)
    }

    /// QA A-13: the body sits inside the card's 1 pt border, so a body that paints its own fill never
    /// covers the border (the edge used to step in below the title).
    override var contentInset: NSEdgeInsets {
        let b = DT.look(DT.Space.hairline, 0)
        return NSEdgeInsets(top: header == nil ? b : DT.Size.headerBar, left: b, bottom: b, right: b)
    }

    override func layout() {
        let was = follows && !isDismissed && laid == bounds.size ? rest : nil
        super.layout()
        laid = bounds.size
        // What is on it asks for another height by itself (it has read something by now): the paper goes there.
        if let was, was.paper.integral != rest.paper.integral, MMotion.canAnimate(surface), !MMotion.reduceMotion { play(from: was, to: rest, over: way.goes ? DT.Motion.sheet : DT.Motion.resize) }
        if let header {
            let m = clip == nil ? surface.margin : 0
            let b = DT.look(DT.Space.hairline, 0)
            header.frame = NSRect(x: m + b, y: m + b, width: surface.cardRect.width - b * 2, height: DT.Size.headerBar - b)
            if edgeScroll == nil, edgeSearches < 3 { edgeSearches += 1; findScrollEdge() }
            layoutEdge()
        }
        placeBack()
        placeSecond()
    }

    override func attach(to window: NSWindow) {
        super.attach(to: window)
        // Pages often build their scroll view while being shown: look once more on the next turn.
        if header != nil, edgeScroll == nil { DispatchQueue.main.async { [weak self] in self?.findScrollEdge() } }
    }

    // MARK: On paper: out of a control and back into it

    /// It stands or is about to: another height it gets now is seen changing. (⌘K is as high as its list, at once.)
    private var follows = false
    private var laid = NSSize.zero

    private static func source(_ given: NSView?, in window: NSWindow) -> NSView? { given ?? Origin.clicked(in: window) }

    /// Takes the open sheet away for the next one, which starts from where its paper is on the screen. The same for one that
    /// is still leaving.
    private static func replace(in window: NSWindow) -> MSheet? {
        guard let old = shown, old.window === window, !old.isDismissed || old.isLeaving else { current?.dismiss(); return nil }
        old.handsOver = true
        if old.isDismissed { old.moveOut(keepScrim: true) { [weak old] in old?.leave() } } else { old.dismiss(keepScrim: true) }
        return old
    }
    private var handsOver = false
    /// Dismissed and still to be seen.
    private var isLeaving = false

    private func comes(from origin: OriginPlace?, after old: MSheet?) {
        handsOver = false
        goes = false
        // ⌘K by key is there, whatever was open
        let there = atOnce && origin == nil
        skipScrimFade = there && old != nil
        before = there ? nil : old
        takesOver = before != nil
        home = there ? nil : origin ?? old?.home
        if there { old?.finish() }
    }

    /// A sheet on its way: its paper, how large its page is on it, how far it has come from its control (1: all the way), and
    /// how dark it is behind it. All of them travel together.
    private struct Pose {
        var paper: CGRect, scale = 1.0, way = 1.0, veil = 1.0
        /// (the last one: how much stronger it is than its way says, right after it was turned round)
        var numbers: [Double] { [paper.midX, paper.midY, paper.width, paper.height, scale, way, veil, 0] }
        static func paper(_ n: [Double]) -> CGRect { CGRect(x: n[0] - n[2] / 2, y: n[1] - n[3] / 2, width: max(0, n[2]), height: max(0, n[3])) }
    }
    /// Where it stands when it is open. (As laid out: its content may ask for something else by now.)
    private var rest: Pose { Pose(paper: convert(surface.cardRect, from: surface)) }
    /// Where it comes from and goes to: the control's own shape. Asked for by a key it comes from nowhere, a hair lower and
    /// smaller.
    private func away(_ rest: CGRect) -> Pose {
        if MMotion.reduceMotion { return Pose(paper: rest, scale: 1, way: 0, veil: 0) }
        if let r = home?.rect(in: self), let clip = front.clip { return Pose(paper: r, scale: clip.cover(r), way: 0, veil: 0) }
        let k = DT.Motion.keyScale, w = rest.width * k, h = rest.height * k
        return Pose(paper: CGRect(x: rest.midX - w / 2, y: rest.midY - h / 2 + DT.Motion.rise, width: w, height: h), scale: k, way: 0, veil: 0)
    }
    /// How strong the card is so far from its control. It is seen in the very next frame when it comes, and is nearly nothing
    /// when it gets back there, so that nothing solid ever lies on the control. Without a control it is a fade.
    private func strength(_ way: Double, _ goes: Bool) -> Double {
        if home == nil || MMotion.reduceMotion { return Travel.ease(way, 0, 0.8) }
        return goes ? Travel.ease(way, 0, DT.Motion.solid) : Travel.ease(way, -0.08, 0.15)
    }
    private var goes = false
    /// A long way takes a little longer than a short one.
    private func time(_ full: TimeInterval, _ a: CGRect, _ b: CGRect) -> TimeInterval {
        if MMotion.reduceMotion { return DT.Motion.quick }
        if home == nil { return DT.Motion.key }
        let far = max(hypot(a.midX - b.midX, a.midY - b.midY), abs(a.width - b.width), abs(a.height - b.height))
        return full * (0.8 + 0.2 * min(1, far / 800))
    }

    override func moveIn() {
        let was = before
        before = nil
        defer { follows = Look.paper && !atOnce }
        guard MMotion.canAnimate(surface) else { was?.finish(); return }
        let to = rest
        guard let was, let clip else {
            if atOnce, home?.rect(in: self) == nil { return }
            let from = away(to.paper)
            // first it comes away from the control, then it is large; back it is the other way round
            let lead = Double(DT.Motion.lead)
            play(from: from, to: to, over: time(DT.Motion.sheet, from.paper, to.paper), pace: home == nil ? [] : [lead, lead, 1, 1, 1, 1, 1, 2])
            return
        }
        // in the place of another: from that one's paper, with its speed
        var now = was.way.now ?? (was.rest.numbers, [0, 0, 0, 0, 0, 0, 0, 0])
        // (as wide as the paper, both of them: what is written on one goes over into the other between the same two edges)
        let r = Pose.paper(now.at), wide = Double(max(1, clip.bounds.width))
        now.at[4] = r.width / wide
        now.speed[4] = now.speed[2] / wide
        goes = was.goes
        let over = time(DT.Motion.sheet, r, to.paper)
        play(from: to, given: now, to: to, over: over, words: true)
        was.farewell(on: self, given: now, to: to, over: over)
    }

    /// Back into its control from wherever it is, as fast as it is. What is on it goes with it, and all of it is nearly gone
    /// when it gets there; the control has been standing there all the time.
    override func moveOut(keepScrim: Bool, then: @escaping () -> Void) {
        run += 1
        let mine = run
        let done = { [weak self] in
            guard let self, self.run == mine else { return }
            self.standStill()
            then()
        }
        guard MMotion.canAnimate(surface), handsOver || !(atOnce && home == nil) else { done(); return }
        isLeaving = true
        gone = done
        if handsOver { return }     // the next sheet says how (`farewell`) or that it is over (`finish`)
        surface.isHidden = second != nil    // the card behind is not seen going
        let full = rest, to = away(full.paper), now = way.now?.at ?? full.numbers
        let over = time(DT.Motion.sheetOut, Pose.paper(now), to.paper)
        let behind = 1 / Double(DT.Motion.leadOut)
        // From rest it starts with the next frame: begun with the click, the first one that is seen is two frames old, and a
        // large sheet has gone a fifth of its way in it.
        if home != nil, !way.goes { MMotion.begin = CACurrentMediaTime() + 1.0 / 60 }
        defer { MMotion.begin = 0 }
        play(from: full, to: to, over: over, pace: home == nil ? [] : [behind, behind, 1, 1, 1, 1, 1, 2], holds: true, then: done)
        home?.lands(after: over * 0.4)
    }
    private func finish() { gone?() }

    /// Leaves where it stands, not into its control: what was on it goes somewhere by itself.
    func leaveInPlace() { home = nil; dismiss() }

    /// Another sheet's paper takes this one's place: what is written here goes with that paper, and fades under what comes.
    private func farewell(on next: MSheet, given now: (at: [Double], speed: [Double]), to: Pose, over seconds: TimeInterval) {
        guard isLeaving, let clip = front.clip, let gone else { finish(); return }
        let card = front.card, words = clip.layer?.strength ?? 1
        for v in [scrimView, surface.paper, second?.card.paper] as [NSView?] { v?.isHidden = true }
        surface.isHidden = second != nil
        card.layer?.stopPlaying()
        layer?.zPosition = 0.5
        MOverlayHost.after(seconds * 0.6, gone) {
            way.go(from: now.at, given: now, to: to.numbers, over: seconds, holds: true, clock: layer!) { f, s in
                let rects = f.map { card.convert(convert(Pose.paper($0), from: next), from: self) }
                clip.play(rects, scales: rects.map { Double($0.width / max(1, clip.bounds.width)) }, s)
                clip.layer?.play("opacity", Travel.way(seconds).map { words * (1 - Travel.ease($0, 0, 0.45)) }, s)
            }
        }
    }

    /// Paper, page, strength and dimming on their way together. `words`: what is written on it comes on a paper that was
    /// there before, as the other's words go.
    private func play(from: Pose, given: (at: [Double], speed: [Double])? = nil, to: Pose, over seconds: TimeInterval, pace: [Double] = [], holds: Bool = false, words: Bool = false, then: (() -> Void)? = nil) {
        let card = front.card, clip = front.clip
        guard let l = card.layer else { then?(); return }
        var given = given ?? way.now
        if var now = given {
            now.at[7] += strength(now.at[5], goes) - strength(now.at[5], holds)
            given = now
        }
        goes = holds
        MOverlayHost.after(seconds, then) {
            way.go(from: from.numbers, given: given, to: to.numbers, over: seconds, pace: pace, holds: holds, clock: layer!) { f, s in
                let rects = f.map { card.convert(Pose.paper($0), from: self) }
                card.paper?.play(rects, s)
                clip?.play(rects, scales: f.map { $0[4] }, s)
                l.play("opacity", f.map { min(1, max(0, strength($0[5], holds) + $0[7])) }, s)
                scrimView.layer?.play("opacity", f.map { min(1, max(0, $0[6])) }, s)
                if words { clip?.layer?.play("opacity", Travel.way(seconds).map { Travel.ease($0, 0.1, 0.7) }, s) }
            }
        }
        // the page is a picture only while it moves
        plays += 1
        let mine = plays
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.05) { [weak self] in
            MainActor.assumeIsolated { if let self, self.plays == mine, !self.isDismissed { self.front.clip?.page?.isPicture = false } }
        }
    }
    private var plays = 0

    /// Everything where the layout has it.
    private func standStill() {
        run += 1
        isLeaving = false
        follows = false
        gone = nil
        way.stop()
        for v in [scrimView, surface.paper] as [NSView?] { v?.isHidden = false }
        layer?.zPosition = 0
        surface.paper?.stopPlaying()
        clip?.stop()
        surface.layer?.removeAllAnimations()
        scrimView.layer?.removeAllAnimations()
        dropSecond()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, Look.paper { standStill() }
    }

    /// Another width, or a height the content now asks for: the paper goes there from where it is, uncovering or covering
    /// what is on it.
    func resize(width: CGFloat? = nil, over seconds: TimeInterval = DT.Motion.resize) {
        let was = rest
        if let width { self.width = width }
        follows = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        follows = Look.paper && !atOnce
        let to = rest
        guard Look.paper, was.paper != to.paper, !isDismissed, MMotion.canAnimate(surface), !MMotion.reduceMotion else { return }
        // still opening: it lands at the new size, no sooner than it would have
        play(from: was, to: to, over: way.goes ? max(seconds, DT.Motion.sheet) : seconds)
    }

    /// Asked for while it is open already: the ring stands on its paper, so it goes wherever that goes.
    func answer() { MHere.show(around: surface.bounds, in: surface, radius: DT.Radius.sheet, out: -4) }

    // MARK: Leading back

    private var back: MButton?, plate: MPlate?
    /// It was opened from inside another sheet: a quiet button at the top left, level with the ✕, and ⌘[ lead there.
    /// Over a drawing it lies on paper of its own, as the ✕ there does. Answers how far it reaches from the sheet's edge.
    @discardableResult func leadsBack(to name: String, overArt: Bool = false, _ go: @escaping () -> Void) -> CGFloat {
        guard let page = clip?.page else { return 0 }
        back?.removeFromSuperview(); plate?.removeFromSuperview(); plate = nil
        let b = MButton(name, style: .ghost, symbol: "chevron.left", action: go)
        b.toolTip = "Back to \(name) (⌘[)"
        b.accessibilityText = "Back to \(name)"
        if overArt { let p = MPlate(diameter: DT.Size.control); page.addSubview(p, positioned: .above, relativeTo: content); plate = p }
        page.addSubview(b, positioned: .above, relativeTo: plate ?? content)
        back = b
        placeBack()
        return b.frame.maxX
    }
    private func placeBack() { if let back { back.frame = NSRect(origin: NSPoint(x: DT.Space.s8, y: DT.Space.s8), size: back.intrinsicContentSize); plate?.put(on: back.frame) } }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if let back, !isDismissed, second == nil, MPopover.current == nil, e.charactersIgnoringModifiers == "[",
           e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command { back.perform(); return true }
        return super.performKeyEquivalent(with: e)
    }
    #if DEBUG
    var backForChecks: MButton? { back }
    #endif

    /// A close button for a sheet that draws its own top: it closes the sheet it stands in.
    static func closeButton() -> MIconButton {
        let b = MIconButton("close", label: "Close (Esc)", size: .toolbar)
        b.onClick = { [weak b] in (b.flatMap { MFocus.overlayHost(of: $0) } as? MSheet)?.dismiss() }
        return b
    }

    // MARK: A second card (⌘K, step two)

    private var second: (card: MPopupSurface, clip: PaperClip, content: NSView)?
    var hasSecondCard: Bool { second != nil }
    /// Told when Escape or `stepBack` brings the first card back.
    var onStepBack: (() -> Void)?

    /// Lays another card over this one, which tucks itself behind and is out of reach until `stepBack`.
    func step(to content: NSView, back: (() -> Void)? = nil) {
        guard Look.paper, second == nil, let clip else { return }
        onStepBack = back
        let card = MPopupSurface(), c = PaperClip(radius: DT.Radius.sheet)
        card.radius = DT.Radius.sheet
        c.addSubview(content)
        card.addSubview(c)
        addSubview(card, positioned: .above, relativeTo: surface)
        second = (card, c, content)
        placeSecond()
        turn(to: 1)
        if let window {
            beforeStep = (window.firstResponder as? NSTextView)?.delegate as? NSView ?? window.firstResponder as? NSView
            window.makeFirstResponder(self)
        }
    }
    private weak var beforeStep: NSView?
    /// How far the second card is up: 0 to 1.
    private let over = Traveller()
    /// The card on its way back.
    private weak var lowered: MPopupSurface?
    /// The card one sees: the second when there is one. It stands exactly where the first does.
    private var front: (card: MPopupSurface, clip: PaperClip?) { second.map { ($0.card, $0.clip) } ?? (surface, clip) }
    /// The sheet is gone: the next time it opens with its first card, whichever was up. Nothing moves, nobody is told, and
    /// the keyboard stays where it is.
    private func dropSecond() {
        surface.isHidden = false
        lowered?.removeFromSuperview()
        guard let s = second else { return }
        second = nil
        beforeStep = nil
        onStepBack = nil
        over.stop()
        s.card.removeFromSuperview()
        surface.layer?.transform = CATransform3DIdentity
        clip?.isHidden = false
        clip?.alphaValue = 1
    }
    func stepBack() {
        guard second != nil else { return }
        turn(to: 0)
        if let window { giveKeyboard(to: beforeStep, in: window) }
        let told = onStepBack
        onStepBack = nil
        told?()
    }
    /// The two cards of ⌘K change places in one movement: the second comes up from below while the first goes behind it, a
    /// little smaller and higher, and its words go. Turned round at any moment, both go back from where they are.
    private func turn(to end: Double) {
        guard let s = second, let clip, let under = surface.layer, let l = s.card.layer else { return }
        let card = s.card, back = end == 0, calm = MMotion.reduceMotion
        lowered?.removeFromSuperview()      // one that was still going back: this one goes on from there
        lowered = nil
        if back { second = nil; lowered = card }
        let top = CGPoint(x: under.bounds.midX, y: DT.Elevation.popupMargin)
        func tucked(_ k: Double) -> CATransform3D { calm ? CATransform3DIdentity : under.pose(scale: 1 - 0.05 * k, about: top, by: CGPoint(x: 0, y: -14 * k)) }
        under.transform = tucked(end)
        clip.isHidden = false
        clip.alphaValue = back ? 1 : 0
        let done: () -> Void = { [weak self, weak card] in
            guard let self else { return }
            if !back { if self.second != nil { self.clip?.isHidden = true }; return }
            card?.removeFromSuperview()
            guard self.second == nil, self.lowered === card || self.lowered == nil else { return }
            self.over.stop()
            for l in [self.surface.layer, self.clip?.layer] { for k in ["transform", "opacity"] { l?.removeAnimation(forKey: "luar.play." + k) } }
        }
        guard MMotion.canAnimate(card) else { done(); return }
        MOverlayHost.after(calm ? DT.Motion.quick : DT.Motion.step, done) {
            over.go(from: [1 - end], to: [end], over: calm ? DT.Motion.quick : DT.Motion.step, holds: back, clock: layer!) { f, score in
                let k = f.map { $0[0] }, mid = CGPoint(x: l.bounds.midX, y: l.bounds.midY)
                l.play("opacity", k.map { Travel.ease($0, 0.1, 0.65) }, score)
                if !calm { l.play("transform", k.map { NSValue(caTransform3D: l.pose(scale: 0.97 + 0.03 * $0, about: mid, by: CGPoint(x: 0, y: DT.Space.s24 * (1 - $0)))) }, score) }
                under.play("transform", k.map { NSValue(caTransform3D: tucked($0)) }, score)
                clip.layer?.play("opacity", k.map { 1 - Travel.ease($0, 0, 0.4) }, score)
            }
        }
    }
    private func placeSecond() {
        guard let s = second else { return }
        if s.card.frame != surface.frame { s.card.frame = surface.frame }
        s.clip.frame = s.card.cardRect
        s.content.frame = s.clip.bounds
    }
    override func escape() {
        if onEscape?() == true { return }
        if second != nil { stepBack() } else { dismiss() }
    }

    // MARK: Scroll edge under the title

    private weak var edgeScroll: NSScrollView?
    private var edgeSearches = 0

    /// Shows the title's hairline only while `scroll` is scrolled under it (for a scroll view the sheet
    /// can't find by itself). Spans the scroll view's width, so a sidebar beside it stays line-free.
    static func trackScrollEdge(_ scroll: NSScrollView) {
        (MFocus.overlayHost(of: scroll) as? MSheet)?.track(scroll)
    }

    private func track(_ scroll: NSScrollView) {
        guard let header else { return }
        edgeScroll = scroll
        header.edge.track(scroll)
        layoutEdge()
    }

    /// The content's widest visible scroll view whose top is the content's top (right under the title).
    private func findScrollEdge() {
        guard header != nil, edgeScroll == nil else { return }
        var best: NSScrollView?
        func walk(_ v: NSView) {
            for s in v.subviews where !s.isHidden {
                if let sv = s as? NSScrollView {
                    let f = content.convert(sv.bounds, from: sv)
                    if f.minY <= 1, f.height > 0, f.width >= DT.Size.row * 4, f.width > (best?.frame.width ?? 0) { best = sv }
                    continue
                }
                walk(s)
            }
        }
        walk(content)
        if let best { track(best) }
    }

    private func layoutEdge() {
        guard let header else { return }
        var f = NSRect(x: 0, y: header.bounds.height - DT.Space.hairline, width: header.bounds.width, height: DT.Space.hairline)
        if let scroll = edgeScroll, scroll.window != nil {
            let r = header.convert(scroll.bounds, from: scroll)
            f.origin.x = max(0, r.minX)
            f.size.width = max(0, min(header.bounds.width, r.maxX) - f.minX)
        }
        if header.edge.frame != f { header.edge.frame = f }
    }

    /// Title + close button, 52 pt, on the sheet's own fill: no band, no rule. The title starts 24 pt in, on the page bodies' content edge, and the close
    /// glyph's right edge sits 24 pt in on the other side (its 28 pt button bleeds into the inset by the
    /// button's own padding), centred on the title. `edge` is the earned hairline (MScrollEdge).
    final class SheetHeader: NSView {
        let close = MIconButton("xmark", label: "Close (Esc)", size: .toolbar)
        let edge = MScrollEdge()
        let title: String
        init(title: String) {
            self.title = title
            super.init(frame: .zero)
            addSubview(close)
            addSubview(edge)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func layout() {
            super.layout()
            let s = DT.Size.iconButton
            close.frame = NSRect(x: bounds.width - s - DT.Space.s16, y: (bounds.height - s) / 2, width: s, height: s)
        }
        override func draw(_ dirtyRect: NSRect) {
            MDraw.text(title, in: NSRect(x: DT.Space.s24, y: 0, width: max(0, bounds.width - DT.Space.s24 - DT.Space.s16 - DT.Size.iconButton - DT.Space.s8), height: bounds.height),
                       font: DT.font(.headline, .semibold), color: DT.text)
        }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}

// MARK: - Popover

/// A pop-up anchored to a view: below it by default (above when there is no room), 4 pt away, kept 8 pt
/// inside the window. No scrim; an outside click or Esc closes it.
@MainActor
class MPopover: MOverlayHost {
    private static weak var shown: MPopover?
    /// The open popover; nil once it is dismissed, even while it fades out.
    static var current: MPopover? { shown.flatMap { $0.isDismissed ? nil : $0 } }
    /// Opened above its anchor (no room below): it comes down from it instead of up.
    private var placedAbove = false

    private weak var anchor: NSView?
    /// Whether it came out of this very control (not out of a button inside it).
    func cameFrom(_ v: NSView) -> Bool { anchor === v }
    private let width: CGFloat?
    private let inset: CGFloat
    private let alignTrailing: Bool

    /// `of`: the thing in a list it belongs to, when the list may give its row's view to another one meanwhile.
    @discardableResult
    static func present(_ content: NSView, from anchor: NSView, at pointer: NSPoint? = nil, width: CGFloat? = nil, inset: CGFloat = DT.Space.s12,
                        alignTrailing: Bool = false, of item: AnyObject? = nil, onDismiss: (() -> Void)? = nil) -> MPopover? {
        guard let window = anchor.window else { return nil }
        // the same one again before it was gone goes on from where it is
        let again = shown.flatMap { $0.isDismissed && $0.anchor === anchor && $0.pointer == pointer ? $0 : nil }
        current?.dismiss()
        let p = MPopover(content: content, anchor: anchor, width: width, inset: inset, alignTrailing: alignTrailing)
        p.onDismiss = onDismiss
        p.pointer = pointer
        p.takeOver(again)
        p.item = item
        // (before it covers the window: a row's ⋯ is there only while the row is lit, and would be gone with the pointer)
        p.lightOpener()
        p.attach(to: window)
        shown = p
        return p
    }

    // MARK: What it was opened from

    // The one place that knows which control has something open. It looks so from here on and until this goes, whatever closes
    // it and whatever becomes of the control; there is nothing for the pages to set or to put back.
    private var lit: [WeakOpener] = []
    private struct WeakOpener { weak var view: (any MOpener)? }
    private weak var item: AnyObject?

    private func lightOpener() {
        guard Look.paper else { return }
        if let a = anchor as? any MOpener { light(a) }
        var v = anchor?.superview
        while let x = v { if let o = x as? any MOpener, o.litForParts { light(o) }; v = x.superview }
        #if DEBUG
        if let b = anchor as? MInteractiveView, pointer == nil, !b.opensMenu, !(b is MRow) { Self.unmarked.insert("\(type(of: b)) \(b.accessibilityText ?? "")") }
        #endif
    }
    private func light(_ v: any MOpener) {
        if !lit.contains(where: { $0.view === v }) { lit.append(WeakOpener(view: v)) }
        v.menuIsOpen = true
    }
    fileprivate override func leaves() {
        let all = lit
        lit = []
        for o in all { o.view?.menuIsOpen = false }
    }
    /// A list has given `v` to `item`, perhaps the one whose menu is open.
    static func row(_ v: any MOpener, shows item: AnyObject) {
        if let p = current, let i = p.item, i === item { p.light(v); return }
        if let p = current { p.lit.removeAll { $0.view === v } }
        if v.menuIsOpen { v.menuIsOpen = false }
    }
    #if DEBUG
    /// Buttons that opened something and don't say `opensMenu`: for the checks.
    static var unmarked: Set<String> = []
    #endif

    // MARK: The press that opened it, and the next one

    /// Less than this far or this long is a tap: it opened, and that was all of it.
    static let drags: CGFloat = 12, tap: TimeInterval = 0.2

    /// The button that opened it is let go. After a tap, or on the control, it stays. Drawn onto a row, that row is chosen;
    /// drawn away, it closes.
    func letGo(_ event: NSEvent, after press: NSEvent) {
        let a = press.locationInWindow, b = event.locationInWindow
        guard !isDismissed, event.timestamp - press.timestamp >= Self.tap, hypot(a.x - b.x, a.y - b.y) >= Self.drags else { return }
        guard isOnCard(event) else { if !isOnOpener(event) { dismiss() }; return }
        var v = superview.flatMap { hitTest($0.convert(b, from: nil)) }
        while let x = v, x !== self {
            if let r = x as? MInteractiveView, r.isEnabled, r.isActionable { r.perform(); return }
            v = x.superview
        }
    }
    private func isOnOpener(_ event: NSEvent) -> Bool { pointer == nil && anchorRect()?.contains(convert(event.locationInWindow, from: nil)) == true }

    /// Pressed again, the control closes what it opened, on the press as it was opened. (The second half of a double click
    /// doesn't.)
    override func mouseDown(with event: NSEvent) {
        guard Look.paper, isOnOpener(event), !isOnCard(event), (anchor as? MInteractiveView)?.opensMenu != false else { super.mouseDown(with: event); return }
        if event.clickCount > 1, CACurrentMediaTime() - arrived < 0.3 { return }
        let w = window
        dismiss()
        Hover.letGo(in: w)
    }

    init(content: NSView, anchor: NSView, width: CGFloat?, inset: CGFloat, alignTrailing: Bool) {
        self.anchor = anchor
        self.width = width
        self.inset = inset
        self.alignTrailing = alignTrailing
        super.init(content: content, scrim: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var contentInset: NSEdgeInsets { NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset) }

    /// Starts 4 pt toward the anchor and settles away from it.
    override var motionOffset: CGFloat { placedAbove ? DT.Motion.nudge : -DT.Motion.nudge }

    /// On paper: opened at the pointer (window coordinates) instead of at the control.
    fileprivate(set) var pointer: NSPoint?
    /// Where it opens, in the host's coordinates.
    private func anchorRect() -> NSRect? {
        if let pointer { let p = convert(pointer, from: nil); return NSRect(x: p.x, y: p.y - 5, width: 0, height: 0) }
        guard Look.paper else { return anchor.map { convert($0.bounds, from: $0) } }
        // It stays where it opened, though its control may get other words or another place while it is open; only another
        // window size counts.
        if let stood, stood.of == bounds.size { return stood.at }
        guard let anchor, anchor.window === window || window == nil else { return stood?.at }
        let r = convert(anchor.bounds, from: anchor)
        if window != nil { stood = (r, bounds.size) }
        return r
    }
    private var stood: (at: NSRect, of: NSSize)?
    /// The control stays as it looks with its menu open; the window going behind closes the menu.
    private var away: NSObjectProtocol?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let away { NotificationCenter.default.removeObserver(away) }
        away = nil
        guard Look.paper, let window else { return }
        away = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
    }

    override var growPoint: NSPoint? {
        guard let a = anchorRect() else { return nil }
        let card = cardFrame()
        return NSPoint(x: min(max(a.midX, card.minX), card.maxX), y: placedAbove ? card.maxY : card.minY)
    }

    override func cardFrame() -> NSRect {
        guard let a = anchorRect() else { return .zero }
        let fit = content.fittingSize
        let w = (width ?? max(fit.width, content.intrinsicContentSize.width)) + (width == nil ? inset * 2 : 0)
        if width != nil { content.frame.size.width = w - inset * 2 }
        let h = max(content.fittingSize.height, content.intrinsicContentSize.height) + inset * 2
        if Look.paper {
            let (r, above) = Beside.frame(NSSize(width: w, height: h), at: a, in: bounds, trailing: alignTrailing)
            placedAbove = above
            return r
        }
        let edge = DT.Space.s8, gap = DT.Space.s4
        var x = alignTrailing ? a.maxX - w : a.minX
        x = max(edge, min(bounds.width - w - edge, x))
        var y = a.maxY + gap
        placedAbove = false
        if y + h > bounds.height - edge, a.minY - gap - h >= edge { y = a.minY - gap - h; placedAbove = true }
        y = min(y, bounds.height - h - edge)
        return NSRect(x: x, y: y, width: w, height: h)
    }
}

/// Where something that opens from a control goes (app.js, `place`): 5 under it and level with its left edge, with its
/// right edge when there is no room to the right, over it when there is none below, never closer than 8 to the window.
enum Beside {
    static func frame(_ size: NSSize, at a: NSRect, in b: NSRect, trailing: Bool = false) -> (NSRect, above: Bool) {
        let edge: CGFloat = 8, gap: CGFloat = 5
        var x = trailing ? a.maxX - size.width : a.minX, y = a.maxY + gap
        if x + size.width > b.width - edge { x = a.maxX - size.width }
        x = max(edge, min(x, b.width - size.width - edge))
        if y + size.height > b.height - edge { y = a.minY - size.height - gap }
        y = max(edge, min(y, b.height - size.height - edge))
        return (NSRect(origin: NSPoint(x: x, y: y), size: size), a.minY > y)
    }
}

// MARK: - Menu

/// A list of actions in a popover: MMenuRows (32 pt, same as every row), separators and group labels, with
/// 4 pt padding so the 8 pt row washes sit concentric in the 12 pt card. ↑/↓ move, Return picks.
final class MMenu: NSView {
    enum Item {
        case row(MMenuRow)
        case separator
        case header(String)
    }

    private(set) var items: [Item]
    private var rows: [MMenuRow] { items.compactMap { if case .row(let r) = $0 { return r }; return nil } }
    var width: CGFloat
    /// Set while presented, so a picked row closes the menu.
    weak var host: MOverlayHost?

    /// The control it was opened from.
    private weak var anchor: NSView?
    /// On paper: a menu is as wide as its words, from 200 to 340, and no narrower than the choice it belongs to.
    var atLeast: CGFloat = 0
    /// The last choice was made with the keyboard: what opens next has its first row lit.
    private var byKey = false

    /// On paper: 200 to 340 wide.
    init(_ items: [Item], width: CGFloat = 240) {
        self.items = items
        self.width = width
        super.init(frame: .zero)
        for item in items {
            switch item {
            case .row(let r):
                addSubview(r)
                // The pointer takes over from the arrow keys: only one row is ever lit (review r5 finding 11).
                r.onMouseHover = { [weak self] hovered in self?.rows.forEach { if $0 !== hovered { $0.isHovered = false } } }
                r.restsDark = { [weak self] in self?.rows.contains(where: \.isHovered) == true }
                let action = r.onClick
                r.onClick = { [weak self, weak r] in
                    guard Look.paper else { self?.host?.dismiss(); action?(); return }
                    // What it opens comes out of the control the menu came from; its choices open where the row was.
                    let anchor = self?.anchor, at = r?.more == nil ? nil : r.map { $0.convert(NSPoint(x: 0, y: 0), to: nil) }
                    self?.host?.dismiss()
                    if let more = r?.more, let anchor, anchor.window != nil { more().present(from: anchor, at: at, lit: self?.byKey == true); return }
                    Origin.picked(from: anchor) { action?() }
                }
            case .separator: addSubview(MDivider())   // a menu keeps its hairlines
            case .header(let t): addSubview(MSectionHeader(t))
            }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private static let separatorHeight = DT.Space.s8 + 1
    /// A row with a subtitle line (style .double, e.g. "Close session") is 48 pt; others 32.
    private static func height(of r: MMenuRow) -> CGFloat { r.style == .double ? MRow.doubleHeight : DT.look(DT.Size.row, DT.Size.control) }

    override var intrinsicContentSize: NSSize {
        let h = items.reduce(CGFloat(0)) { acc, item in
            switch item {
            case .row(let r): return acc + Self.height(of: r)
            case .separator: return acc + Self.separatorHeight
            case .header: return acc + DT.Size.sectionHeader
            }
        }
        return NSSize(width: width - DT.Space.s4 * 2, height: h)
    }

    override var fittingSize: NSSize { intrinsicContentSize }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        var i = 0
        for item in items {
            let v = subviews[i]; i += 1
            switch item {
            case .row(let r):
                let h = Self.height(of: r)
                v.frame = NSRect(x: 0, y: y, width: bounds.width, height: h); y += h
            case .separator:
                v.frame = NSRect(x: DT.Space.s8, y: y + DT.Space.s4, width: bounds.width - DT.Space.s16, height: 1); y += Self.separatorHeight
            case .header:
                v.frame = NSRect(x: 0, y: y, width: bounds.width, height: DT.Size.sectionHeader); y += DT.Size.sectionHeader
            }
        }
    }

    /// Opens the menu under (or over) `anchor`.
    @discardableResult
    func present(from anchor: NSView, alignTrailing: Bool = false, of item: AnyObject? = nil, onDismiss: (() -> Void)? = nil) -> MPopover? {
        if Look.paper {
            // a right click opens it where the pointer is
            let e = NSApp?.currentEvent, click = e.map { $0.type == .rightMouseDown || $0.type == .leftMouseDown && $0.modifierFlags.contains(.control) } == true
            let at = click && e?.window === anchor.window && ProcessInfo.processInfo.systemUptime - (e?.timestamp ?? 0) < 1 ? e?.locationInWindow : nil
            return present(from: anchor, at: at, lit: at == nil, alignTrailing: alignTrailing, of: item, onDismiss: onDismiss)
        }
        let p = MPopover.present(self, from: anchor, width: width, inset: DT.Space.s4, alignTrailing: alignTrailing, onDismiss: onDismiss)
        host = p
        if let p { p.window?.makeFirstResponder(self) }
        return p
    }

    /// On paper. `at`: its corner, in the window's coordinates. `lit`: one row is lit from the start, the chosen one or the first.
    @discardableResult
    func present(from anchor: NSView, at: NSPoint?, lit: Bool, alignTrailing: Bool = false, of item: AnyObject? = nil, onDismiss: (() -> Void)? = nil) -> MPopover? {
        self.anchor = anchor
        width = min(340, max(200, atLeast, (rows.map(\.wanted).max() ?? 0) + 8))
        let p = MPopover.present(self, from: anchor, at: at, width: width, inset: DT.Space.s4, alignTrailing: alignTrailing, of: item, onDismiss: onDismiss)
        host = p
        p?.setAccessibilityModal(true)
        p?.window?.makeFirstResponder(self)
        if lit { light(rows.filter(\.isEnabled).first(where: \.isChecked) ?? rows.first(where: \.isEnabled)) }
        return p
    }

    private func light(_ row: MMenuRow?) {
        rows.forEach { $0.isHovered = $0 === row }
        if let row { NSAccessibility.post(element: row, notification: .focusedUIElementChanged) }
    }
    override var accessibilityFocusedUIElement: Any? { rows.first(where: \.isHovered) ?? self }

    override func keyDown(with event: NSEvent) {
        let enabled = rows.filter(\.isEnabled)
        guard !enabled.isEmpty else { return super.keyDown(with: event) }
        let current = enabled.firstIndex { $0.isHovered }
        if Look.paper {
            byKey = true
            switch event.keyCode {
            case 115, 116: return light(enabled.first)     // Home, Page Up
            case 119, 121: return light(enabled.last)
            case 124: if let current, enabled[current].more != nil { enabled[current].perform() }; return
            case 48: host?.dismiss(); return
            case 125: return light(enabled[current.map { ($0 + 1) % enabled.count } ?? 0])
            case 126: return light(enabled[((current ?? 0) - 1 + enabled.count) % enabled.count])
            default:
                // a letter goes to the next row that begins with it
                if event.modifierFlags.intersection([.command, .control, .option]).isEmpty, let c = event.charactersIgnoringModifiers?.lowercased(), c.count == 1,
                   c.rangeOfCharacter(from: .alphanumerics) != nil {
                    let from = (current ?? -1) + 1, turned = enabled[min(from, enabled.count)...] + enabled[..<min(from, enabled.count)]
                    if let hit = turned.first(where: { $0.title.lowercased().hasPrefix(c) }) { light(hit) }
                    return
                }
            }
        }
        switch event.keyCode {
        case 125: highlight(enabled, (current.map { $0 + 1 } ?? 0) % enabled.count)
        case 126: highlight(enabled, ((current ?? 0) - 1 + enabled.count) % enabled.count)
        case 36, 76, 49: if let current { enabled[current].perform() }
        case 53: host?.dismiss()
        default: super.keyDown(with: event)
        }
    }

    private func highlight(_ rows: [MMenuRow], _ i: Int) {
        for (j, r) in rows.enumerated() { r.isHovered = j == i }
    }

    override func cancelOperation(_ sender: Any?) { host?.dismiss() }
}

/// One menu action: a 13 pt symbol (or a check), the title, and a trailing shortcut keycap. Hover is the
/// selection wash. `isDestructive` tints it danger.
final class MMenuRow: MRow {
    var isChecked = false { didSet { needsDisplay = true } }
    /// On paper: its choices, opened as a second menu where this row was. A chevron says so.
    var more: (() -> MMenu)? {
        didSet { if more != nil, !isChecked { accessories = [More()]; accessoryInset = DT.Space.s8 } }
    }
    /// The icon of a menu row: the quieter ink, half there when the row can't be used.
    static func picture(_ icon: String, enabled: Bool = true) -> NSView {
        let v = Look.paper ? ArtIcon(icon, size: 16, tint: DT.ink2) : ArtIcon(icon, size: 16)
        if Look.paper, !enabled { v.alphaValue = 0.5 }
        return v
    }
    /// On paper: as wide as its words want, with 8 between the parts and at the ends.
    var wanted: CGFloat {
        // 12 before the note: a name that has exactly its width is already drawn fading ("New worktre").
        let end = detail.map { MType.width($0, DT.font(.footnote)) + 12 } ?? 0, side = accessories.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width + 8 }
        return (8 + 16 + 8 + MType.width(title, DT.font(.body)) + end + side + 8).rounded(.up)
    }
    private final class More: NSView {
        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: 12, height: 16) }
        override func draw(_ dirtyRect: NSRect) { MDraw.icon("chevron-right", size: 12, color: DT.ink, in: bounds) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
    /// On paper: in ink like the rest, because it asks (or can be undone) and red is for the moment it asks.
    var isDestructive = false { didSet { titleColor = isDestructive && !Look.paper ? DT.danger : nil } }

    init(_ title: String, symbol: String? = nil, shortcut: String? = nil, checked: Bool = false, destructive: Bool = false,
         enabled: Bool = true, action: (() -> Void)? = nil) {
        super.init(title, leading: symbol.map { .symbol($0) } ?? .none, action: action)
        isChecked = checked
        isEnabled = enabled
        hoverUsesSelection = true
        accessibilityRoleValue = .menuItem
        if Look.paper {
            // Keys are plain words at the end, and so is the tick of what is chosen.
            detail = shortcut
            if checked { accessories = [Tick()] }
            accessoryInset = DT.Space.s8
            hasSlot = true
            if destructive { isDestructive = true }
            return
        }
        if let shortcut { accessories = [MKeyCap(shortcut)] }
        if destructive { isDestructive = true }
        if checked, symbol == nil { leading = .symbol("checkmark") }
    }

    override var leadingSlot: CGFloat { DT.look(DT.Size.leadingSlot, DT.Size.menuSlot) }
    override var leadingInk: NSColor { DT.ink2 }

    private final class Tick: NSView {
        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: 13, height: 16) }
        override func draw(_ dirtyRect: NSRect) { MDraw.icon("check", size: 13, color: DT.ink, in: bounds) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Select

/// A pop-up button: a secondary MButton with a chevron that opens an MMenu of choices, the current one
/// checked. Replaces NSPopUpButton and the Activity filter chips.
final class MSelect: NSView {
    private let button: MButton
    var options: [String] { didSet { button.title = options.indices.contains(selectedIndex) ? options[selectedIndex] : "" } }
    var selectedIndex: Int { didSet { button.title = options.indices.contains(selectedIndex) ? options[selectedIndex] : "" } }
    var onChange: ((Int) -> Void)?
    /// For previews: draw the button hovered.
    var button_: MButton { button }

    init(_ options: [String], selected: Int = 0, onChange: ((Int) -> Void)? = nil) {
        self.options = options
        selectedIndex = selected
        self.onChange = onChange
        button = MButton(options.indices.contains(selected) ? options[selected] : "", style: DT.look(.secondary, .pick))
        super.init(frame: .zero)
        button.trailingSymbol = "chevron.down"
        button.alignment = .left
        button.onClick = { [weak self] in self?.open() }
        button.accessibilityRoleValue = .popUpButton
        pin(button, in: self)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { button.intrinsicContentSize }

    func open() {
        let rows: [MMenu.Item] = options.enumerated().map { i, t in
            .row(MMenuRow(t, symbol: i == selectedIndex && !Look.paper ? "checkmark" : nil, checked: i == selectedIndex && Look.paper) { [weak self] in
                guard let self else { return }
                self.selectedIndex = i
                self.onChange?(i)
            })
        }
        let menu = MMenu(rows, width: max(bounds.width, 200))
        menu.atLeast = bounds.width
        menu.present(from: Look.paper ? button : self)
    }
}

// MARK: - Toast

/// A short notice at the bottom centre of the window: 40 pt, pop-up surface, a symbol, one line and an
/// optional action. Doesn't block clicks around it; goes away by itself. One at a time.
@MainActor
final class MToast: NSView {
    private static weak var shown: MToast?
    private static let zPosition: CGFloat = 100
    /// The toast on screen; nil once it starts closing.
    static var current: MToast? { shown.flatMap { $0.isClosing ? nil : $0 } }
    private let surface = MPopupSurface()
    let body: ToastBody
    private var timer: Timer?
    private var isClosing = false
    /// Rises from below as it fades in, sinks back as it fades out.
    private var motionOffset: CGFloat { superview?.isFlipped == false ? -DT.Motion.rise : DT.Motion.rise }

    @discardableResult
    static func show(_ text: String, symbol: String? = "checkmark.circle", action: (title: String, handler: () -> Void)? = nil,
                     in window: NSWindow, duration: TimeInterval = 4) -> MToast? {
        if Look.paper { Toasts.old(text, symbol: symbol, action: action, in: window, duration: duration); return nil }
        guard let root = window.contentView else { return nil }
        current?.close()
        let t = MToast(text: text, symbol: symbol, action: action)
        let size = t.fittingSize
        let m = DT.Elevation.popupMargin
        t.frame = NSRect(x: (root.bounds.width - size.width) / 2, y: root.isFlipped ? root.bounds.height - size.height - DT.Space.s24 + m : DT.Space.s24 - m,
                         width: size.width, height: size.height)
        t.autoresizingMask = root.isFlipped ? [.minXMargin, .maxXMargin, .minYMargin] : [.minXMargin, .maxXMargin, .maxYMargin]
        root.addSubview(t, positioned: .above, relativeTo: nil)
        // QA A-14: above whatever is added to the window after it (a sheet, a pane's terminal re-parented by a
        // split or undo): the toast composites on top of its siblings regardless of their order.
        t.layer?.zPosition = Self.zPosition
        shown = t
        MMotion.enter(t, offsetY: t.motionOffset)
        t.timer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak t] _ in
            MainActor.assumeIsolated { t?.close() }
        }
        NSAccessibility.post(element: t, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        return t
    }

    init(text: String, symbol: String?, action: (title: String, handler: () -> Void)?) {
        body = ToastBody(text: text, symbol: symbol, action: action)
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(surface)
        surface.addSubview(body)
        body.onAction = { [weak self] in self?.close() }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(text)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize {
        let m = DT.Elevation.popupMargin
        let b = body.intrinsicContentSize
        return NSSize(width: b.width + m * 2, height: b.height + m * 2)
    }

    override func layout() {
        super.layout()
        surface.frame = bounds
        body.frame = surface.cardRect
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isClosing else { return nil }
        let p = convert(point, from: superview)
        return surface.cardRect.contains(p) ? super.hitTest(point) : nil
    }

    func close() {
        guard !isClosing else { return }
        isClosing = true
        timer?.invalidate()
        timer = nil
        MMotion.exit(self, offsetY: motionOffset) { [weak self] in self?.removeFromSuperview() }
    }

    /// The toast's inside: symbol, text, optional ghost action. Usable on its own in previews.
    final class ToastBody: NSView {
        let text: String
        let symbol: String?
        private var button: MButton?
        var onAction: (() -> Void)?

        init(text: String, symbol: String?, action: (title: String, handler: () -> Void)?) {
            self.text = text
            self.symbol = symbol
            super.init(frame: .zero)
            if let action {
                let b = MButton(action.title, style: .ghost) { [weak self] in action.handler(); self?.onAction?() }
                addSubview(b)
                button = b
            }
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        static let height: CGFloat = 40
        override var intrinsicContentSize: NSSize {
            var w = DT.Space.s16 * 2 + MDraw.size(text, DT.font(.body)).width
            if symbol != nil { w += DT.Size.leadingSlot + DT.Space.s8 }
            if let button { w += button.intrinsicContentSize.width + DT.Space.s8 - DT.Space.s8 }
            return NSSize(width: ceil(w), height: Self.height)
        }
        override func layout() {
            super.layout()
            if let button {
                let s = button.intrinsicContentSize
                button.frame = NSRect(x: bounds.width - s.width - DT.Space.s8, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
            }
        }
        override func draw(_ dirtyRect: NSRect) {
            var x = DT.Space.s16
            if let symbol {
                MDraw.symbol(symbol, config: DT.Icon.row, color: DT.ok, in: NSRect(x: x, y: 0, width: DT.Size.leadingSlot, height: bounds.height))
                x += DT.Size.leadingSlot + DT.Space.s8
            }
            let right = button.map { $0.frame.minX - DT.Space.s8 } ?? bounds.width - DT.Space.s16
            MDraw.text(text, in: NSRect(x: x, y: 0, width: right - x, height: bounds.height), font: DT.font(.body), color: DT.text)
        }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}
