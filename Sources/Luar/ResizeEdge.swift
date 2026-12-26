import AppKit

// An edge you can drag: the sidebar's, the side panel's, and between two panes. Three things say so. The pointer turns
// into the two arrows over a strip of 12 centred on the edge, a short grip comes up at the pointer's height, and after a
// while a tooltip says it in words. At the smallest and largest size the edge gives a little and comes back, and the
// pointer shows the one way that is left.
//
// The pointer is set here on every move, not left to cursor rects alone: those stay off while anything lies over the window,
// and the terminal beside the strip sets its own as the pointer crosses it.

@MainActor
class ResizeEdge: NSView, MTipSide, MHoverAware {
    /// Between columns, or between two panes on each other.
    enum Way { case sideways, upDown }
    var way = Way.sideways { didSet { if way != oldValue { window?.invalidateCursorRects(for: self) } } }
    /// Where it can still go.
    enum Room { case both, less, more }
    var room = Room.both { didSet { if room != oldValue, isLit || isDragging { point() } } }
    /// Where the grip stands across the strip, from its middle.
    var gripOffset: CGFloat = 0

    /// `from`: the pointer when the button went down, in the window.
    var onBegin: (() -> Void)?
    var onDrag: ((_ dx: CGFloat, _ dy: CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    var onReset: (() -> Void)?

    static let reach: CGFloat = 6
    private static let grip = NSSize(width: 4, height: 36)
    private static let wait: TimeInterval = 0.1

    /// The tip stands beside the grip, not at the end of an edge as tall as the window; and it is ours, not macOS's own.
    private final class Grip: MLayerView, MTipSide {
        private var says: String?
        override var toolTip: String? { get { says } set { says = newValue } }
        var tipSide: TipSide { .right }
    }
    private let mark = Grip(fill: DT.ink4, radius: DT.Radius.pill(4))
    private var from: NSPoint?
    private(set) var isDragging = false
    private(set) var isLit = false
    private var lighting: DispatchWorkItem?
    private var area: NSTrackingArea?

    init(_ name: String) {
        super.init(frame: .zero)
        wantsLayer = true
        mark.alphaValue = 0
        addSubview(mark)
        toolTip = nil
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(name)
        setAccessibilityHelp("Drag to resize, double click to reset")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var tipSide: TipSide { .below }

    // MARK: The pointer

    var cursor: NSCursor {
        switch (way, room) {
        case (.sideways, .both): return Self.leftRight
        case (.sideways, .less): return Self.left
        case (.sideways, .more): return Self.right
        case (.upDown, .both): return Self.upDown
        case (.upDown, .less): return Self.up
        case (.upDown, .more): return Self.down
        }
    }
    // macOS makes a new one each time it is asked
    static let leftRight = NSCursor.resizeLeftRight, left = NSCursor.resizeLeft, right = NSCursor.resizeRight
    static let upDown = NSCursor.resizeUpDown, up = NSCursor.resizeUp, down = NSCursor.resizeDown
    /// What was set last, for the checks.
    private(set) static var shown: NSCursor?
    private func point() { let c = cursor; c.set(); Self.shown = c }

    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let t = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(t)
        area = t
    }
    override func cursorUpdate(with event: NSEvent) { if !isHidden, !OverlayHover.covers(self) { point() } else { super.cursorUpdate(with: event) } }
    func pointerIs(at p: NSPoint?) {
        if let p { follow(p) } else if !isDragging, isLit || lighting != nil || Self.shown != nil { rest() }
    }

    /// The layout changed under a pointer that didn't move.
    func look() {
        guard let window, !isDragging else { return }
        window.invalidateCursorRects(for: self)
        Hover.stale()
    }

    private func follow(_ p: NSPoint) {
        point()
        place(at: p)
        guard !isLit, lighting == nil else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if let self { self.lighting = nil; self.light(true) } } }
        lighting = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.wait, execute: w)
        mark.toolTip = "Drag to resize, double click to reset"
        MTip.enter(mark)
    }
    private func rest() {
        lighting?.cancel(); lighting = nil
        MTip.leave(mark)
        light(false)
        // whatever is there now sets its own as the pointer reaches it; until then the usual one
        NSCursor.arrow.set(); Self.shown = nil
    }

    // MARK: The grip

    private func place(at p: NSPoint) {
        let g = Self.grip, b = bounds
        let f: NSRect
        if way == .sideways {
            f = NSRect(x: b.midX + gripOffset - g.width / 2, y: max(DT.Space.s12, min(b.height - g.height - DT.Space.s12, p.y - g.height / 2)), width: g.width, height: g.height)
        } else {
            f = NSRect(x: max(DT.Space.s12, min(b.width - g.height - DT.Space.s12, p.x - g.height / 2)), y: b.midY + gripOffset - g.width / 2, width: g.height, height: g.width)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mark.frame = backingAlignedRect(f, options: .alignAllEdgesNearest)
        CATransaction.commit()
    }
    private func light(_ on: Bool) {
        guard on != isLit, let l = mark.layer else { return }
        let was = MMotion.current(l, "opacity")
        isLit = on
        mark.alphaValue = on ? 1 : 0
        if MMotion.canAnimate(self) { MMotion.run(l, "opacity", from: was, to: Float(on ? 1 : 0), duration: DT.Motion.fast, key: "mochi.opacity") }
    }
    private func dark(_ on: Bool) { MMotion.crossfade(mark, duration: DT.Motion.fast); mark.fill = on ? DT.ink2 : DT.ink4 }

    // MARK: Dragging

    override func mouseDown(with event: NSEvent) {
        MTip.hide()
        if event.clickCount == 2 { onReset?(); return }
        from = event.locationInWindow
        // from here on the pointer is this one's, wherever it runs
        window?.disableCursorRects()
        point()
        lighting?.cancel(); lighting = nil
        place(at: convert(event.locationInWindow, from: nil))
        light(true)
        dark(true)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let from else { return }
        if !isDragging { isDragging = true; onBegin?() }
        let p = event.locationInWindow
        onDrag?(p.x - from.x, from.y - p.y)
        place(at: convert(p, from: nil))
        point()
    }
    override func mouseUp(with event: NSEvent) {
        guard from != nil else { return }
        from = nil
        window?.enableCursorRects()
        window?.invalidateCursorRects(for: self)
        dark(false)
        let was = isDragging
        isDragging = false
        room = .both
        if was { onEnd?() }
        if !bounds.contains(convert(event.locationInWindow, from: nil)) { rest() } else { point() }
    }

    /// Past the end it still follows, less and less, and never further than 10.
    static func soft(_ x: CGFloat, _ least: CGFloat, _ most: CGFloat) -> CGFloat {
        func give(_ over: CGFloat) -> CGFloat { 10 * (1 - 1 / (over / 40 + 1)) }
        if MMotion.reduceMotion { return min(most, max(least, x)) }
        return x > most ? most + give(x - most) : x < least ? least - give(least - x) : x
    }
}

/// Where the pointer is, in a window. The films have one of their own.
@MainActor
enum AppPointer {
    static func location(in w: NSWindow) -> NSPoint {
        #if DEBUG
        if let p = Film.pointer { return p }
        #endif
        return w.mouseLocationOutsideOfEventStream
    }
}
