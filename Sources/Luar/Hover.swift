import AppKit

// Where the pointer is: one answer per window, for everything that lights up under it.
//
// A view used to keep its own hover from its own tracking area. When rows scrolled, were used again, folded, covered or
// taken away under a pointer that lay still, or it moved faster than the areas were put back, the "left" never came and
// a row stayed lit beside the next one. So nobody keeps it any more. `Hover` looks at the place: what would a click there
// hit? That view, what it lies in, and what it shows there are "on"; everything else is not. It is asked again when the
// pointer moves and when something under it may have changed: a scroll, a new layout, a row gone or hidden, a menu or
// sheet, another key window, the button let go. Never by a timer, and with the pointer at rest over a still window not at all.

/// A view that looks different under the pointer, or follows it. It has no tracking area for that: it says
/// `Hover.join(self)` in `viewDidMoveToWindow` and is told the rest. An `MInteractiveView` has all of this already.
@MainActor
protocol MHoverAware: NSView {
    /// The pointer is on it, here (its own coordinates); nil: it isn't. Told again while the pointer moves over it, and when
    /// its content moved under a pointer at rest (`Hover.why` tells which).
    func pointerIs(at p: NSPoint?)
    /// For what only wants to know that the pointer is somewhere in there, whatever lies in front (a pane, the sidebar, the
    /// strip of a scroll bar that isn't there yet): that place, in its own coordinates. Overlays still cover it.
    var hoverZone: NSRect? { get }
}
extension MHoverAware { var hoverZone: NSRect? { nil } }

@MainActor
final class Hover: NSResponder {
    enum Why {
        /// The person moved the pointer.
        case moved
        /// The pointer lay still and what is under it is another thing now.
        case changed
        /// Something opened over it or closed, or the window came to the front or went behind.
        case covered
    }
    /// Why the views are being told, while they are.
    private(set) static var why = Why.changed
    /// The change shows at once, without a fade: a list that scrolls must not leave a trail, and of two rows only one is lit.
    private(set) static var atOnce = false

    // MARK: Asking

    /// Something may lie elsewhere now. Asked once, when this turn's layout is done.
    static func stale() {
        guard !due, all.contains(where: \.isLive) else { return }
        due = true
        DispatchQueue.main.async { MainActor.assumeIsolated { due = false; all.forEach { $0.ask(.changed) } } }
    }
    private static var due = false

    /// Right now.
    static func ask(in window: NSWindow?, _ why: Why = .changed) { if let window { of(window).ask(why) } }

    /// A view that came into its window or left it. One that left is not under the pointer, whatever happens next.
    static func join(_ v: any MHoverAware) {
        guard let w = v.window else { v.pointerIs(at: nil); stale(); return }
        let h = of(w)
        if v.hoverZone != nil { h.zones.add(v) }
        stale()
    }

    /// What it is on, outermost first. For checks and for code that has to know.
    static func lit(in window: NSWindow) -> [NSView] { of(window).on.compactMap(\.view) }

    /// The press that is still held opened something: what lies there now lights up under the pointer.
    static func letGo(in window: NSWindow?) {
        guard let window else { return }
        let h = of(window)
        h.held = nil
        h.ask(.covered)
    }

    /// A drag begins: AppKit has the pointer until the drop, and what is being carried over isn't pointed at.
    static func dragBegan(in window: NSWindow?) {
        guard let window else { return }
        let h = of(window)
        h.held = []
        h.ask(.covered)
    }

    // MARK: One per window

    private static var all: [Hover] = []
    private static func of(_ w: NSWindow) -> Hover {
        if let h = all.first(where: { $0.window === w }) { return h }
        all.removeAll { $0.window == nil }
        install()
        let h = Hover(w)
        all.append(h)
        return h
    }

    private struct On { weak var view: NSView? }
    private weak var window: NSWindow?
    private var on: [On] = []
    private let zones = NSHashTable<NSView>.weakObjects()
    private var area: NSTrackingArea?
    private weak var watched: NSView?
    /// Whether the pointer is over this window and not over another one in front of it.
    private var inside = false
    /// While the button is down: what was lit when it went down. Nothing else lights until it is let go.
    private var held: Set<ObjectIdentifier>?

    private init(_ w: NSWindow) {
        window = w
        super.init()
        watch()
        lookInside()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func watch() {
        guard let content = window?.contentView, content !== watched else { return }
        if let area { watched?.removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        content.addTrackingArea(a)
        area = a
        watched = content
    }

    private var isLive: Bool {
        #if DEBUG
        if Film.pointer != nil { return true }
        #endif
        return inside || !on.isEmpty
    }

    /// No "entered" comes for a pointer that was there first.
    private func lookInside() {
        guard let window, window.isVisible, window.isKeyWindow else { inside = false; return }
        inside = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
    }

    /// The pointer in the window; nil when it isn't there or the window isn't the one being used.
    private var place: NSPoint? {
        #if DEBUG
        if let p = Film.pointer { return p }
        #endif
        guard let window, inside, window.isKeyWindow else { return nil }
        return window.mouseLocationOutsideOfEventStream
    }

    private var buttonIsDown: Bool {
        #if DEBUG
        if Film.pointer != nil { return Film.buttonIsDown }
        #endif
        return NSEvent.pressedMouseButtons & 1 == 1
    }

    private var asking = false, again = false
    private func ask(_ why: Why) {
        guard !asking else { again = true; return }
        guard let content = window?.contentView else { return }
        watch()
        if held != nil, !buttonIsDown { held = nil }
        let p = place
        var now = p.map { under($0, content) } ?? []
        if let held { now = now.filter { held.contains(ObjectIdentifier($0)) } }
        let old = on.compactMap { $0.view as? any MHoverAware }
        on = now.map { On(view: $0) }
        guard !old.isEmpty || !now.isEmpty else { return }
        asking = true
        Self.why = why
        let isRow = now.contains { $0 is MRow }
        for v in old where !now.contains(where: { $0 === v }) {
            Self.atOnce = why == .changed || isRow && v is MRow
            v.pointerIs(at: nil)
        }
        Self.atOnce = why == .changed
        if let p { for v in now where v.window != nil { v.pointerIs(at: v.convert(p, from: nil)) } }
        Self.atOnce = false
        Self.why = .changed
        asking = false
        if again { again = false; Self.stale() }
    }

    // MARK: What is there

    private func under(_ p: NSPoint, _ content: NSView) -> [any MHoverAware] {
        var out: [any MHoverAware] = []
        if let hit = content.hitTest(content.superview?.convert(p, from: nil) ?? p) {
            var v: NSView? = hit
            while let x = v { if let a = x as? any MHoverAware, a.hoverZone == nil { out.append(a) }; v = x.superview }
            out.reverse()
            // What lies on the one that is hit and lets it have the clicks: a table's cell, the marks at a row's end.
            out += above(hit, p)
        }
        for z in zones.allObjects {
            guard z.window === window, !z.isHiddenOrHasHiddenAncestor, let a = z as? any MHoverAware, let r = a.hoverZone,
                  r.intersection(z.visibleRect).contains(z.convert(p, from: nil)) else { continue }
            out.append(a)
        }
        return out.filter { !OverlayHover.covers($0) }
    }
    /// From the front to the back, and only the first that is there: of two things on one spot one is pointed at.
    private func above(_ v: NSView, _ p: NSPoint) -> [any MHoverAware] {
        if let t = v as? NSTableView {   // a row that fades away still lies there
            let r = t.row(at: t.convert(p, from: nil))
            return r < 0 ? [] : t.rowView(atRow: r, makeIfNecessary: false).map { above($0, p) } ?? []
        }
        guard !v.subviews.isEmpty else { return [] }
        let q = v.convert(p, from: nil)
        for s in v.subviews.reversed() where !s.isHidden && s.alphaValue > 0 && s.frame.contains(q) {
            let deeper = above(s, p)
            if let a = s as? any MHoverAware, a.hoverZone == nil { return [a] + deeper }
            if !deeper.isEmpty { return deeper }
        }
        return []
    }

    // MARK: When to ask

    override func mouseEntered(with event: NSEvent) { inside = true; ask(.moved) }
    override func mouseMoved(with event: NSEvent) { inside = true; ask(.moved) }
    override func mouseExited(with event: NSEvent) { inside = false; ask(.moved) }

    fileprivate func button(_ type: NSEvent.EventType) {
        switch type {
        case .leftMouseDown: held = Set(on.compactMap { $0.view.map(ObjectIdentifier.init) })
        case .leftMouseDragged: ask(.moved)
        default: held = nil; Self.stale()
        }
    }
    #if DEBUG
    /// The films' and checks' button, which no event monitor sees.
    static func button(_ type: NSEvent.EventType, in w: NSWindow) { of(w).button(type) }
    #endif

    private static var monitor: Any?
    private static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { e in
            MainActor.assumeIsolated { if let w = e.window, let h = all.first(where: { $0.window === w }) { h.button(e.type) } }
            return e
        }
        let nc = NotificationCenter.default
        // Every scroll is a new origin of a clip view's bounds, every layout a new frame of something.
        nc.addObserver(Signals.shared, selector: #selector(Signals.moved), name: NSView.boundsDidChangeNotification, object: nil)
        nc.addObserver(Signals.shared, selector: #selector(Signals.moved), name: NSView.frameDidChangeNotification, object: nil)
        nc.addObserver(Signals.shared, selector: #selector(Signals.key), name: NSWindow.didBecomeKeyNotification, object: nil)
        nc.addObserver(Signals.shared, selector: #selector(Signals.key), name: NSWindow.didResignKeyNotification, object: nil)
    }

    private final class Signals: NSObject {
        static let shared = Signals()
        @objc func moved() {
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { if !Hover.due { Hover.stale() } }
        }
        @objc func key(_ n: Notification) {
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated {
                guard let w = n.object as? NSWindow, let h = Hover.all.first(where: { $0.window === w }) else { return }
                h.lookInside()
                h.ask(.covered)
            }
        }
    }
}
