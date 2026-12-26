import AppKit

// The Luar component set (docs/DESIGN.md, spec 9b.0). Screens build only from these: every role has one
// shape, one height and one set of states, all from DT's scales. This file has the drawing helpers, the focus
// model and the interactive base; the parts are in ComponentsButtons, Chips, Rows, Controls, Fields, Surfaces, Tabs
// and Box; overlays (sheet, popover, menu, select, toast) in ComponentsOverlay.swift; the rendered catalogue is
// ComponentsCatalogue.swift.
//
// House rules, same as the rest of the window (spec 6a): everything paints in draw(_:) with dynamic DT
// colours (cacheDisplay, the screenshot path, only sees drawRect content), no layer shadows (the pop-up
// elevation's one NSShadow is drawn in draw(_:)), flipped coordinates. Motion (spec 9b.7) is the one
// exception to "everything in draw(_:)": hover and press washes, the toggle's knob, the segmented thumb and
// the tab indicator are MLayerViews that fade or slide on Core Animation (ComponentsMotion.swift), with the
// same look drawn in draw(_:) for off-screen renders.

// MARK: - Drawing helpers

@MainActor
enum MDraw {
    static func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }

    /// Fill (and optionally a 1 pt inside stroke) of a rounded rect.
    static func shape(_ rect: NSRect, radius: CGFloat, fill: NSColor?, stroke: NSColor? = nil) {
        if let fill { fill.setFill(); rounded(rect, radius).fill() }
        if let stroke {
            stroke.setStroke()
            let r = max(0, radius - 0.5)
            let p = rounded(rect.insetBy(dx: 0.5, dy: 0.5), r)
            p.lineWidth = DT.Space.hairline
            p.stroke()
        }
    }

    /// The keyboard focus ring: 2 pt of the focus colour, drawn inside the shape so it never clips.
    static func focusRing(_ rect: NSRect, radius: CGFloat) {
        // Luar's ring lies outside the control: MInteractiveView.syncFocus draws it.
        if Look.paper { return }
        let w = DT.Size.focusRing
        DT.focus.setStroke()
        let p = rounded(rect.insetBy(dx: w / 2, dy: w / 2), max(0, radius - w / 2))
        p.lineWidth = w
        p.stroke()
    }

    /// Which corners of a rect are rounded (the rest are square). Named by the rect's own min/max edges, so
    /// it reads the same in flipped and unflipped views.
    struct Corners: OptionSet {
        let rawValue: Int
        static let minXMinY = Corners(rawValue: 1), maxXMinY = Corners(rawValue: 2)
        static let maxXMaxY = Corners(rawValue: 4), minXMaxY = Corners(rawValue: 8)
        static let all: Corners = [.minXMinY, .maxXMinY, .maxXMaxY, .minXMaxY]
    }

    /// A rect with only some corners rounded (a drop zone covering half a card keeps the card's outer corners
    /// and squares the inner ones, so two halves read as one split).
    static func path(_ rect: NSRect, radius: CGFloat, corners: Corners) -> NSBezierPath {
        let a = corners.contains(.minXMinY) ? radius : 0, b = corners.contains(.maxXMinY) ? radius : 0
        let c = corners.contains(.maxXMaxY) ? radius : 0, d = corners.contains(.minXMaxY) ? radius : 0
        let p = NSBezierPath()
        p.move(to: NSPoint(x: rect.minX + a, y: rect.minY))
        p.line(to: NSPoint(x: rect.maxX - b, y: rect.minY))
        if b > 0 { p.appendArc(from: NSPoint(x: rect.maxX, y: rect.minY), to: NSPoint(x: rect.maxX, y: rect.minY + b), radius: b) }
        p.line(to: NSPoint(x: rect.maxX, y: rect.maxY - c))
        if c > 0 { p.appendArc(from: NSPoint(x: rect.maxX, y: rect.maxY), to: NSPoint(x: rect.maxX - c, y: rect.maxY), radius: c) }
        p.line(to: NSPoint(x: rect.minX + d, y: rect.maxY))
        if d > 0 { p.appendArc(from: NSPoint(x: rect.minX, y: rect.maxY), to: NSPoint(x: rect.minX, y: rect.maxY - d), radius: d) }
        p.line(to: NSPoint(x: rect.minX, y: rect.minY + a))
        if a > 0 { p.appendArc(from: NSPoint(x: rect.minX, y: rect.minY), to: NSPoint(x: rect.minX + a, y: rect.minY), radius: a) }
        p.close()
        return p
    }

    /// A 2 pt ring in any colour, drawn inside the shape. The focus ring is this in `DT.focus`; a drop
    /// target is this in `DT.accent` over `DT.accentWash`, so the two states never look alike.
    static func ring(_ rect: NSRect, radius: CGFloat, color: NSColor, fill: NSColor? = nil, corners: Corners = .all) {
        let w = DT.Size.focusRing
        let p = path(rect.insetBy(dx: w / 2, dy: w / 2), radius: max(0, radius - w / 2), corners: corners)
        if let fill { fill.setFill(); p.fill() }
        color.setStroke()
        p.lineWidth = w
        p.stroke()
    }

    static func attrs(_ font: NSFont, _ color: NSColor, middle: Bool = false) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = middle ? .byTruncatingMiddle : .byTruncatingTail
        return [.font: font, .foregroundColor: color, .paragraphStyle: p]
    }

    /// One line's size, rounded up. Cached (r1-perf P2-3): rows, buttons and headers measure their text
    /// on every draw, and NSString measuring was ~20% of a Settings open. Two generations of up to
    /// `sizeCacheLimit` entries each: a hit moves the entry into the current one, and when it fills the
    /// older one is dropped, so the strings in use stay cached (an LRU without per-hit bookkeeping).
    static func size(_ text: String, _ font: NSFont) -> NSSize {
        let key = SizeKey(text: text, font: font)
        if let s = sizeCache[key] { return s }
        if let s = sizeCacheOld[key] { storeSize(s, key); return s }
        let m = (text as NSString).size(withAttributes: [.font: font])
        let s = NSSize(width: ceil(m.width), height: ceil(m.height))
        storeSize(s, key)
        return s
    }

    private struct SizeKey: Hashable {
        let text: String
        let font: NSFont
    }
    private static let sizeCacheLimit = 512
    private static var sizeCache: [SizeKey: NSSize] = [:]
    private static var sizeCacheOld: [SizeKey: NSSize] = [:]

    private static func storeSize(_ s: NSSize, _ key: SizeKey) {
        if sizeCache.count >= sizeCacheLimit {
            sizeCacheOld = sizeCache
            sizeCache = [:]
            sizeCache.reserveCapacity(sizeCacheLimit)
        }
        sizeCache[key] = s
    }

    /// One line of text, vertically centred in `rect`, truncated at its width. Returns the drawn width.
    @discardableResult
    /// `middle`: a path keeps its folder and its file name, the middle goes (review r3 P3-10).
    static func text(_ text: String, in rect: NSRect, font: NSFont, color: NSColor, align: NSTextAlignment = .left, middle: Bool = false) -> CGFloat {
        guard !text.isEmpty, rect.width > 0 else { return 0 }
        if Look.paper { return words(text, in: rect, font: font, color: color, align: align, overflow: middle ? .middle : .dots) }
        let s = size(text, font)
        let w = min(s.width, rect.width)
        let x: CGFloat
        switch align {
        case .center: x = rect.minX + (rect.width - w) / 2
        case .right: x = rect.maxX - w
        default: x = rect.minX
        }
        let r = NSRect(x: x, y: rect.midY - s.height / 2, width: w, height: s.height)
        if s.width <= rect.width {
            // Fits: draw straight, skipping the truncation pass (a justified-line build per string,
            // the larger half of a launcher row's draw).
            (text as NSString).draw(at: r.origin, withAttributes: [.font: font, .foregroundColor: color])
        } else {
            (text as NSString).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs(font, color, middle: middle))
        }
        return w
    }

    /// An SF Symbol tinted `color`, centred (optically: on its own bounds) in `rect`.
    ///
    /// Drawn from a cached, already tinted bitmap (r2 speed): drawing a symbol NSImage (or a
    /// drawing-handler image) makes AppKit rasterise the whole view's backing store on the main thread
    /// in 64-bit half float during the CA commit, where a plain bitmap keeps the view's drawing on the
    /// cheap path. Measured 2.1 → 0.3 ms per redraw of a 1200×800 view with one icon.
    static func symbol(_ name: String, config: NSImage.SymbolConfiguration, color: NSColor, in rect: NSRect) {
        if let d = MIcon.drawn(name) { MIcon.draw(d, size: DT.Icon.points(config), color: color, in: rect); return }
        guard let img = tintedSymbol(name, config, color) else { return }
        let s = img.size
        let r = NSRect(x: (rect.midX - s.width / 2).rounded(), y: (rect.midY - s.height / 2).rounded(), width: s.width, height: s.height)
        img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    static func symbolSize(_ name: String, config: NSImage.SymbolConfiguration) -> NSSize {
        if MIcon.drawn(name) != nil { let z = DT.Icon.points(config); return NSSize(width: z, height: z) }
        return symbolImage(name, config)?.size ?? .zero
    }

    private struct SymbolKey: Hashable {
        let name: String
        let config: NSImage.SymbolConfiguration
    }
    private struct TintKey: Hashable {
        let symbol: SymbolKey
        let rgba: UInt32
        let scale: Int
    }
    private static var symbolImages: [SymbolKey: NSImage] = [:]
    private static var symbolMisses: Set<SymbolKey> = []
    private static var tintedSymbols: [TintKey: NSImage] = [:]

    /// The symbol image for a name and configuration, looked up once.
    static func symbolImage(_ name: String, _ config: NSImage.SymbolConfiguration) -> NSImage? {
        let key = SymbolKey(name: name, config: config)
        if let img = symbolImages[key] { return img }
        if symbolMisses.contains(key) { return nil }
        guard let img = DT.Icon.image(name, config) else { symbolMisses.insert(key); return nil }
        if symbolImages.count > 512 { symbolImages = [:] }
        symbolImages[key] = img
        return img
    }

    /// The symbol tinted with `color` as resolved in the current drawing appearance, as a bitmap at the
    /// current context's scale.
    private static func tintedSymbol(_ name: String, _ config: NSImage.SymbolConfiguration, _ color: NSColor) -> NSImage? {
        guard let img = symbolImage(name, config) else { return nil }
        let ctm = NSGraphicsContext.current?.cgContext.userSpaceToDeviceSpaceTransform
        let scale = max(1, min(4, Int((ctm.map { max(abs($0.a), abs($0.b)) } ?? 2).rounded())))
        guard let rgb = color.usingColorSpace(.sRGB) else { return img }
        func q(_ v: CGFloat) -> UInt32 { UInt32(max(0, min(255, (v * 255).rounded()))) }
        let rgba = q(rgb.redComponent) << 24 | q(rgb.greenComponent) << 16 | q(rgb.blueComponent) << 8 | q(rgb.alphaComponent)
        let key = TintKey(symbol: SymbolKey(name: name, config: config), rgba: rgba, scale: scale)
        if let cached = tintedSymbols[key] { return cached }
        let size = img.size
        let pw = Int((size.width * CGFloat(scale)).rounded(.up)), ph = Int((size.height * CGFloat(scale)).rounded(.up))
        guard pw > 0, ph > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        // Tint with the opaque colour, then scale the whole glyph by the colour's alpha: a translucent `sourceAtop`
        // fill leaves (1 - alpha) of the template's own black showing, so a disabled icon looked darker, not
        // lighter (found in review r3: Preview's dimmed back/forward).
        let solid = NSColor(srgbRed: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent, alpha: 1)
        let fade = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: rgb.alphaComponent)
        let points = NSSize(width: CGFloat(pw) / CGFloat(scale), height: CGFloat(ph) / CGFloat(scale))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        let r = NSRect(x: (points.width - size.width) / 2, y: (points.height - size.height) / 2, width: size.width, height: size.height)
        img.draw(in: r)
        solid.set()
        NSRect(origin: .zero, size: points).fill(using: .sourceAtop)
        if rgb.alphaComponent < 1 { fade.set(); NSRect(origin: .zero, size: points).fill(using: .destinationIn) }
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return img }
        let out = NSImage(cgImage: cg, size: points)
        if tintedSymbols.count > 512 { tintedSymbols = [:] }
        tintedSymbols[key] = out
        return out
    }
}

// MARK: - Focus model (R5)

/// Whether the user is navigating by keyboard right now (docs/DESIGN.md §3, "Focus"). The design system's
/// focus ring shows only while this is on, so a mouse click never leaves a ring behind.
///
/// - On: Tab / ⇧Tab while focus is anywhere but the terminal; ↑ ↓ ← → Space Return while focus is in
///   chrome that navigates (a control, a list, a table), never while typing into the terminal or a field.
///   Focus shortcuts (Focus Sidebar…) call `begin()`.
/// - Off: any mouse button press anywhere in the app.
///
/// Installed lazily by the first interactive component (one local event monitor, no timers). Views that
/// draw a keyboard-only state of their own (the sidebar cursor row, a split pane) observe `didChange`.
@MainActor
enum KeyboardNav {
    static let didChange = Notification.Name("LuarKeyboardNavChanged")
    private(set) static var active = false
    /// Set by an in-process event harness while it delivers a synthesised mouse-down straight to a view
    /// (the window's own routing needs an active app). Real clicks are seen through `NSApp.currentEvent`.
    static var simulatingMouseDown = false
    private static var monitor: Any?
    /// Views showing a keyboard-only ring of their own (`MInteractiveView.keyboardFocusRing`).
    fileprivate static let ringViews = NSHashTable<NSView>.weakObjects()

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { e in
            MainActor.assumeIsolated { observe(e) }
            return e
        }
    }

    /// A keyboard focus move started (Tab, a focus shortcut): rings may show.
    static func begin() { set(true) }
    /// The pointer took over: rings hide.
    static func end() { set(false) }

    /// True while a mouse button press is being delivered: a click must not move keyboard focus to a
    /// control (DESIGN.md §3; review r5 finding 3).
    static var isMouseDown: Bool {
        if simulatingMouseDown { return true }
        switch NSApp.currentEvent?.type {
        case .leftMouseDown?, .rightMouseDown?, .otherMouseDown?: return true
        default: return false
        }
    }

    static func observe(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            end()
        case .keyDown:
            let fr = e.window?.firstResponder
            // The terminal (a text input view that isn't the field editor) owns every key, Tab included.
            let inTerminal = fr is NSTextInputClient && !(fr is NSText)
            let inText = fr is NSTextInputClient
            let mods = e.modifierFlags.intersection([.command, .control, .option])
            guard mods.isEmpty else { return }
            if e.keyCode == 48 { if !inTerminal { begin() } }                                   // Tab, ⇧Tab
            else if [123, 124, 125, 126, 49, 36, 76].contains(e.keyCode), !inText { begin() }   // arrows, Space, Return
        default: break
        }
    }

    private static func set(_ on: Bool) {
        guard on != active else { return }
        active = on
        for w in NSApp.windows {
            (w.firstResponder as? NSView)?.needsDisplay = true
            (w.firstResponder as? MInteractiveView)?.syncFocus()
            // A field being edited: the field editor is first responder, the MTextField draws the state.
            if let ed = w.firstResponder as? NSTextView, ed.isFieldEditor, let f = ed.delegate as? NSView { f.superview?.needsDisplay = true }
        }
        for v in ringViews.allObjects { v.needsDisplay = true; (v as? MInteractiveView)?.syncFocus() }
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// Where keyboard focus goes after a pop-up closes (sheet, popover, menu, launcher). DESIGN.md §3: back to
/// the terminal, or to the text field that had it; never to the button that opened the pop-up.
///
/// The window sets `returnToTerminal`; `MOverlayHost.dismiss` (and any other closer) calls `restore`.
@MainActor
enum MFocus {
    /// Focuses the selected terminal of that window. The default asks the main window controller; the
    /// window may replace it.
    static var returnToTerminal: ((NSWindow) -> Void)? = { w in
        guard let wc = MainWindowController.existing, wc.window === w else { return }
        wc.tabs.selected?.core.focus()
    }

    /// Restores `previous` when it was a text field, field editor or the terminal (something you type
    /// into) and is still in the window; otherwise hands focus to the terminal.
    static func restore(_ previous: NSResponder?, in window: NSWindow?) {
        guard let window else { return }
        if let previous, isTypingTarget(previous), (previous as? NSView)?.window === window {
            // a field only takes the keyboard when it is asked by name
            if let f = (previous as? NSView)?.superview as? MTextField { f.focus(); return }
            window.makeFirstResponder(previous)
            return
        }
        if let cb = returnToTerminal { cb(window) } else if let previous, previous === window || (previous as? NSView)?.window === window {
            window.makeFirstResponder(previous)
        }
    }

    /// After a click action that leaves no pop-up open (panel toggles, tabs): the terminal keeps typing.
    static func backToTerminal(from view: NSView?) {
        guard let w = view?.window, MSheet.current == nil, MPopover.current == nil else { return }
        if let fr = w.firstResponder, isTypingTarget(fr), (fr as? NSView)?.isHiddenOrHasHiddenAncestor != true { return }
        returnToTerminal?(w)
    }

    /// The keyboard was inside `container` and `container` is going away or being hidden: the terminal
    /// takes it, so typing never goes nowhere (review r5 finding 8).
    static func leaving(_ container: NSView) {
        guard let w = container.window else { return }
        let fr = w.firstResponder
        var inside = fr === w
        if let v = fr as? NSView { inside = v.isDescendant(of: container) }
        if let ed = fr as? NSTextView, ed.isFieldEditor, let d = ed.delegate as? NSView { inside = d.isDescendant(of: container) }
        if inside { backToTerminal(from: container) }
    }

    /// The pop-up (sheet or popover host) `view` sits in, if any: the responder Esc must reach when a page
    /// inside it gives up the keyboard (review r5 finding 6). Nil outside pop-ups.
    static func overlayHost(of view: NSView) -> NSView? {
        var v = view.superview
        while let x = v {
            if x is MOverlayHost { return x }
            v = x.superview
        }
        return nil
    }

    static func isTypingTarget(_ r: NSResponder) -> Bool {
        if r is NSTextInputClient { return true }       // the terminal, a field editor, a text view
        if let f = r as? NSTextField, f.isEditable { return true }
        return false
    }
}

// MARK: - Over the edge

/// A row with buttons whose words end at its edge, so that their ground hangs over it (`MButton.edgeAlignment`). AppKit asks
/// nobody outside a view's own bounds: such a button lit up as a whole and was dead in its last 8 points. The row says in
/// `hitTest`: `super.hitTest(point) ?? overEdge(point)`.
@MainActor protocol MOverhang: NSView {}
extension MOverhang {
    func overEdge(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let p = convert(point, from: superview)
        return subviews.reversed().lazy.compactMap { v -> NSView? in (v is MButton || v is any MOverhang) && !v.isHidden ? v.hitTest(p) : nil }.first
    }
}

// MARK: - Interactive base

/// What is in the window and not to be used, with all that is in it.
@MainActor protocol MShut: NSView { var isShut: Bool { get } }
extension NSView {
    /// It is in such a thing (a page of Settings made ahead of the click): no key gets there, and it doesn't change the pointer.
    var isShutAway: Bool { sequence(first: superview, next: { $0?.superview }).contains { ($0 as? MShut)?.isShut == true } }
    /// It has been opened, or shut: the pointer's shape over what is in it is another now.
    func cursorsAgain() { window?.invalidateCursorRects(for: self); subviews.forEach { $0.cursorsAgain() } }
}

/// Hover, pressed, selected, disabled and keyboard focus for every clickable component. Clicks fire on
/// mouse-up inside; Space and Return fire when focused (Full Keyboard Access or an explicit key loop).
@MainActor
class MInteractiveView: NSView, MHoverAware, MOpener {
    var onClick: (() -> Void)? { didSet { if isPointedAt { light() } } }
    /// Lit. `Hover` says when; only a menu's arrow keys and pictures set it themselves.
    var isHovered = false { didSet { if isHovered != oldValue { hoverChanged(); updateWash() } } }
    var isPressed = false { didSet { if isPressed != oldValue { if !Look.paper || !washIsLayer { needsDisplay = true }; updateWash(); if Look.paper { pressMoved() } } } }
    /// What it opened stands: it looks pressed (a row: hovered) from the moment that comes until it goes, and fades with it.
    /// `MPopover` says so, and nobody else.
    var menuIsOpen = false { didSet { if menuIsOpen != oldValue { hoverChanged(); updateWash(fade: menuIsOpen ? nil : DT.Motion.menuOut) } } }
    /// Also when what was opened came out of a button inside it.
    var litForParts: Bool { false }
    var looksPressed: Bool { isPressed || menuIsOpen }
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true; selectionChanged(); updateWash() } } }
    var isEnabled = true { didSet { if isEnabled != oldValue { if Look.paper { MMotion.crossfade(self, duration: DT.Motion.fast) }; needsDisplay = true; updateWash(animated: false); if isPointedAt { light() } } } }
    /// Draws the focus ring regardless of first responder or input mode (catalogue and tests).
    var forceFocusRing = false { didSet { needsDisplay = true; syncFocus() } }
    /// A keyboard cursor owned by a list (the sidebar's cursor row): shows the ring only while the user
    /// navigates by keyboard (KeyboardNav), never after a click.
    var keyboardFocusRing = false {
        didSet {
            guard keyboardFocusRing != oldValue else { return }
            if keyboardFocusRing { KeyboardNav.ringViews.add(self) } else { KeyboardNav.ringViews.remove(self) }
            needsDisplay = true
            syncFocus()
        }
    }
    /// Whether Tab can reach this control. Rows inside a list usually leave it off: the list owns arrows.
    var isFocusable = true
    var accessibilityRoleValue: NSAccessibility.Role = .button
    var accessibilityText: String? { didSet { toolTipIfNeeded() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        focusRingType = .none
        KeyboardNav.install()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// A press on a control in the title-bar zone is a click, never a window drag (review r5 note 5).
    override var mouseDownCanMoveWindow: Bool { false }

    /// The design system's focus state: only while navigating by keyboard (DESIGN.md §3, review r5 finding 2).
    var showsFocus: Bool {
        if forceFocusRing { return true }
        guard KeyboardNav.active, window?.isKeyWindow == true else { return false }
        return keyboardFocusRing || window?.firstResponder === self
    }

    /// Hover and pressed states only appear on things that do something when clicked (DESIGN.md §3).
    /// A row or label with no action stays static under the pointer.
    var isActionable: Bool { onClick != nil }

    func hoverChanged() { needsDisplay = true }
    func selectionChanged() {}
    func toolTipIfNeeded() {}

    // MARK: State wash (DESIGN.md "Motion")

    /// The transient wash for the current hover / press state, or nil. Components that animate it override
    /// this and paint it in draw(_:) only while `washIsLayer` is false. On screen an MLayerView under the
    /// content (above the control's own drawing, below its subviews) fades between states, 80 ms in and
    /// 120 ms out, so a hover costs one opacity animation instead of redrawing the control per frame.
    /// Subclasses that draw their own hover (and don't override this) are left alone.
    func stateWash() -> DT.Wash? { nil }
    /// The wash's corners: the control's own shape.
    var washRadius: CGFloat { DT.Radius.control }
    /// A subview that is the control's ground: the wash lies on it.
    var washOver: NSView? { nil }
    /// The wash layer paints hover and press (on screen); false in off-screen renders, where draw(_:) does.
    var washIsLayer: Bool { wash.isLayer }

    private lazy var wash = MHoverWash(self)

    func updateWash(animated: Bool = true, fade: TimeInterval? = nil) {
        wash.radius = washRadius
        wash.over = washOver
        wash.show(isEnabled ? stateWash() : nil, animated: animated && !Hover.atOnce, over: fade)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelPress(); MTip.gone(self) }
        Hover.join(self)
        updateWash(animated: false)
    }
    override func viewDidHide() { super.viewDidHide(); cancelPress(); pointerIs(at: nil); Hover.stale() }
    override func viewDidUnhide() { super.viewDidUnhide(); Hover.stale() }

    // MARK: On paper: focus, press, tooltip

    /// The ring's corners, when they are not the wash's; `nil` for a view that draws its own (rows).
    var focusRadius: CGFloat? { washRadius }
    private var focusRing: MLayerView?

    /// Luar's focus ring: 2 pt of ink, 1 pt outside the shape. It is there only while it shows, so a control at rest
    /// is one layer, as before. Today's look draws its ring in draw(_:).
    func syncFocus() {
        guard Look.paper else { return }
        guard showsFocus, let radius = focusRadius else { focusRing?.removeFromSuperview(); focusRing = nil; return }
        let out = DT.Size.focusRing + 1
        let ring = focusRing ?? MLayerView(border: DT.focus)
        ring.borderWidth = DT.Size.focusRing
        ring.radius = min(radius, min(bounds.width, bounds.height) / 2) + out
        ring.frame = bounds.insetBy(dx: -out, dy: -out)
        ring.autoresizingMask = [.width, .height]
        if ring.superview == nil { addSubview(ring) }
        focusRing = ring
    }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        if focusRing != nil { syncFocus() }
    }
    /// The window has its new first responder only once this turn is over.
    private func focusSoon() {
        guard Look.paper else { return }
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.syncFocus() } }
    }

    /// How much the control shrinks under the finger (on paper); 1 for what doesn't.
    var pressScale: CGFloat { 1 }
    private func pressMoved() {
        guard pressScale != 1, !opensMenu else { return }
        MMotion.press(self, down: isPressed, scale: pressScale)
    }
    /// Off-screen renders: the same in draw(_:). On screen Core Animation has the scale.
    func shrinkForPress() {
        guard Look.paper, isPressed, !washIsLayer, pressScale != 1, !opensMenu, let c = NSGraphicsContext.current?.cgContext else { return }
        c.translateBy(x: bounds.midX, y: bounds.midY)
        let k = MMotion.pressed(bounds.size, pressScale)
        c.scaleBy(x: k, y: k)
        c.translateBy(x: -bounds.midX, y: -bounds.midY)
    }

    /// Luar has its own tooltip (MTip): it waits once, then goes along with the pointer from control to control.
    /// Setting `toolTip` is all a control does for it. "Close (⌘W)" shows the keys apart from the words.
    private var tip: String?
    /// Why it can't be used right now ("Waiting for browser tests"): the tooltip while it is disabled. Where there is room
    /// the page says it beside the control instead.
    var disabledReason: String? { didSet { if Look.paper { MTip.changed(self) } } }
    /// Pressed although it can't be used, where the page has a better answer than the reason as a tip: the caret in the field
    /// that is missing, the line that says it.
    var onRefused: (() -> Void)?
    /// A press on what is off is never met with silence: its reason, at once.
    func refuse() {
        guard Look.paper, !isEnabled else { return }
        if let onRefused { onRefused(); return }
        guard let why = toolTip, !why.isEmpty else { return }
        // (it goes with the pointer, also when that came before there was anything to say)
        if isPointedAt { tipAsked = true }
        MTip.say(self)
        if NSWorkspace.shared.isVoiceOverEnabled, let window { NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: why, .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
    }
    override var toolTip: String? {
        get { Look.paper ? isEnabled ? tip : disabledReason ?? tip : super.toolTip }
        set { if Look.paper { tip = newValue; MTip.changed(self) } else { super.toolTip = newValue } }
    }

    /// Called when the pointer (not a key loop) hovers this control: lists that also highlight rows from the
    /// keyboard clear their keyboard row here, so only one row is ever lit (review r5 finding 11).
    var onMouseHover: ((MInteractiveView) -> Void)?

    /// Whether the pointer is on it, also when it can't be used and doesn't light. From `Hover`, which knows it for the whole
    /// window; what must happen then goes into `hoverChanged` (lit or not) or `pointedAtChanged` (there or not).
    private(set) var isPointedAt = false
    private var tipAsked = false
    func pointedAtChanged() {}
    /// True for a row that stays dark while the pointer only lies there: a menu's, while the arrow keys have another one lit.
    var restsDark: (() -> Bool)?
    /// False for a row whose list says itself which one is lit.
    var lightsUp: Bool { true }

    func pointerIs(at p: NSPoint?) {
        let there = p != nil
        if there != isPointedAt { isPointedAt = there; pointedAtChanged() }
        if there {
            // A list that scrolls under a still pointer shows no tips.
            if Look.paper, !tipAsked, Hover.why == .moved, toolTip != nil { tipAsked = true; MTip.enter(self) }
            light()
        } else {
            isHovered = false
            isPressed = false
            if Look.paper, tipAsked { MTip.leave(self) }
            tipAsked = false
        }
    }
    private func light() {
        guard isPointedAt, isEnabled, isActionable, lightsUp else { isHovered = false; return }
        guard !isHovered, Hover.why == .moved || restsDark?() != true else { return }
        isHovered = true
        onMouseHover?(self)
    }

    /// The button went down on it and it is still the same thing: what was taken away, hidden or given to another item of
    /// the list in between does nothing when the button is let go.
    private var isDown = false
    func cancelPress() { isDown = false; isPressed = false; opening = nil }

    /// It opens a menu or a list. Then it does so when the button goes down, as everywhere on the Mac, and nothing has to
    /// come of the release; it doesn't shrink, because what comes out of it is the answer. Known by its look (a choice, ⋯, a
    /// chevron down); what looks like an ordinary button says it.
    var opensMenu: Bool { get { Look.paper && (saysMenu ?? looksLikeMenu) } set { saysMenu = newValue } }
    private var saysMenu: Bool?
    var looksLikeMenu: Bool { accessibilityRoleValue == .popUpButton }
    /// The press that opened it, until the button is let go.
    private var opening: NSEvent?
    /// The click that brings the window to the front opens it too.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { opensMenu || super.acceptsFirstMouse(for: event) }

    /// A finger on a trackpad slips as it lifts: let go this far beside a small control still counts. In a list the next row
    /// begins there.
    var slack: CGFloat { Look.paper && min(bounds.width, bounds.height) <= DT.Size.control ? DT.Space.s4 : 0 }
    private func isOn(_ event: NSEvent) -> Bool { bounds.insetBy(dx: -slack, dy: -slack).contains(convert(event.locationInWindow, from: nil)) }

    override func mouseDown(with event: NSEvent) {
        if Look.paper { guard isEnabled else { refuse(); return }; MTip.hide() }
        guard isEnabled, isActionable else { return }
        guard !opensMenu else {
            opening = event
            perform()
            // (what has to be read first comes later: until then it looks pressed as any other)
            if MPopover.current == nil { isPressed = opening != nil } else { Hover.letGo(in: window) }
            return
        }
        isDown = true
        isPressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDown, isEnabled, isActionable else { return }
        isPressed = isOn(event)
    }

    override func mouseUp(with event: NSEvent) {
        let was = isDown, opened = opening
        cancelPress()
        if let opened { MPopover.current?.letGo(event, after: opened); return }
        guard was, isEnabled else { return }
        if isOn(event) { perform() }
    }

    func perform() { onClick?() }

    /// Tab (Full Keyboard Access) can focus a control; a click never does, so the terminal keeps the
    /// keyboard and Space can't re-fire the button (review r5 finding 3).
    override var acceptsFirstResponder: Bool { isEnabled && isFocusable && !KeyboardNav.isMouseDown && !isShutAway }
    override var canBecomeKeyView: Bool { isEnabled && isFocusable && NSApp.isFullKeyboardAccessEnabled && !isShutAway }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; focusSoon(); return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; focusSoon(); return true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        // space, return, enter. Held down, it is still pressed once
        case 49, 36, 76: if !Look.paper || !event.isARepeat { perform() }
        default: super.keyDown(with: event)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        updateWash(animated: false)
    }

    /// Content colour after the disabled rule.
    func ink(_ c: NSColor) -> NSColor { isEnabled ? c : c.withAlphaComponent(DT.disabledAlpha) }

    // Accessibility
    /// Every control is one, unless it was said not to be (a box that a whole row stands for).
    override func isAccessibilityElement() -> Bool { !leftOut }
    override func setAccessibilityElement(_ on: Bool) { leftOut = !on }
    private var leftOut = false
    override func accessibilityRole() -> NSAccessibility.Role? { accessibilityRoleValue }
    override func accessibilityLabel() -> String? { accessibilityText }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func accessibilityHelp() -> String? { isEnabled ? super.accessibilityHelp() : disabledReason ?? super.accessibilityHelp() }
    override func isAccessibilitySelected() -> Bool { isSelected }
    /// Answered at once and done in the next turn: what a press opens or replaces while the system waits for the answer turned
    /// it into "failed", and VoiceOver and Voice Control said so although it had worked.
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { 
            guard let self, self.isEnabled, self.window != nil else { return }
            // pressed again, the button of an open menu closes it, as with the mouse
            if self.opensMenu, let open = MPopover.current, open.cameFrom(self) { open.dismiss() } else { self.perform() }
        } }
        return true
    }
}
