import AppKit

// The top of the sidebar (HANDOVER, "Sidebar, top row"). Level with the window's own three lights: lights, fold and, at the
// other end, what the list shows. Its empty parts move the window. Under it two rows in the list's own columns, New session
// and Search; they stay while the list scrolls. On the rail only the lights stay, and the switch, new and
// search are its first cells (SideList.Rail). Without the lights (full screen) nothing keeps their place: the row begins
// where the headings do, and the rail's first cell stands level with the sheet's own controls.

@MainActor
final class AkariTopRow: NSView {
    static let height: CGFloat = 44, line: CGFloat = 22
    /// The middle of the unfold button, of a session's header and of a page's own controls, from the window's top.
    static var level: CGFloat { RoomAsk.gap + StageCorner.rect.midY }
    private var railTop: CGFloat { lightsEnd == nil ? Self.level - SideList.Rail.cell.height / 2 : Self.height }
    /// How high it is now with the two rows, on the rail with the larger step to the list.
    var high: CGFloat { folded ? railTop + SideList.Rail.step * 3 + SideList.Rail.group : Self.height + DT.Size.field * 2 }

    let fold = MIconButton("sidebar", label: "Hide sidebar")
    let views = MSegmented([.init("Projects", icon: "folder", lives: true), .init("Inbox", icon: "inbox", tip: "Inbox: needs you, working, done", lives: true)])
    let new = SideStartRow("New session", icon: "plus", .newSession), search = SideStartRow("Search", icon: "search", .palette)
    /// One view each, in the sidebar and on the rail.
    var starts: [SideStartRow] { [new, search] }
    let flip = MIconButton("folder", label: "Show inbox")
    let count = MCounter(0, tone: .attention)

    var onFold: (() -> Void)?
    var onStyle: ((SideStyle) -> Void)?
    var onSearch: ((NSView) -> Void)?
    var onNew: ((NSView) -> Void)?
    /// Where the lights end; nil: in full screen there are none.
    var lightsEnd: CGFloat? = 64 { didSet { if lightsEnd != oldValue { needsLayout = true } } }
    private(set) var folded = false
    private var style = SideStyle.projects

    override init(frame: NSRect) {
        super.init(frame: frame)
        fold.onClick = { [weak self] in self?.onFold?() }
        views.onChange = { [weak self] i in self?.onStyle?(i == 1 ? .inbox : .projects) }
        search.onClick = { [weak self] in if let self { self.onSearch?(self.search) } }
        new.onClick = { [weak self] in if let self { self.onNew?(self.new) } }
        flip.onClick = { [weak self] in if let self { self.onStyle?(self.style == .inbox ? .projects : .inbox) } }
        for v in [fold, flip] { v.wantsLayer = true }
        for v in [fold, views, flip, count, new, search] as [NSView] { addSubview(v) }
        flip.livesIn = ["folder", "inbox"]
        flip.isHidden = true
        count.isHidden = true
        fold.toolTip = Commands.key(.sidebar).map { "Hide sidebar (\($0))" }
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Sidebar views")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(style s: SideStyle, wantsYou n: Int) {
        style = s
        let i = s == .inbox ? 1 : 0
        if views.selectedIndex != i { views.selectedIndex = i }
        views.setCount(n, wants: true, at: 1)
        flip.symbol = s == .inbox ? "inbox" : "folder"
        flip.toolTip = s == .inbox ? "Show projects" : "Show inbox"
        flip.accessibilityText = n > 0 ? "\(flip.toolTip!), \(n) need you" : flip.toolTip
        if count.count != n { count.count = n }
        count.isHidden = !folded || n == 0
        needsLayout = true
    }

    /// The text size changed, or the desk got a painting.
    func restyle() { starts.forEach { $0.needsLayout = true; $0.needsDisplay = true }; needsLayout = true }

    func fold(_ on: Bool, animated: Bool) {
        guard on != folded else { return }
        folded = on
        for v in [fold, views] as [NSView] { swap(v, shown: !on, animated) }
        starts.forEach { $0.folded = on }
        needsLayout = true
        swap(flip, shown: on, animated)
        swap(count, shown: on && count.count > 0, animated)
    }
    /// What goes to the rail's middle line and comes from it with the drawings.
    var glides: [NSView] { [flip, count] }
    private func swap(_ v: NSView, shown: Bool, _ animated: Bool) {
        if shown, animated, v === flip || v === count { MMotion.showAfter(v) } else { MMotion.show(v, shown, animated: animated) }
    }

    override func layout() {
        super.layout()
        let z = DT.Size.iconButton, y = Self.line - z / 2
        // without the lights its icon stands in line with the headings
        fold.frame = NSRect(x: lightsEnd.map { $0 + DT.Space.s8 } ?? SideList.Edge.x - (z - fold.iconSize) / 2, y: y, width: z, height: z)
        // it ends where the rows under it do
        let s = views.intrinsicContentSize, side = SideList.Sizes.side
        views.frame = NSRect(x: bounds.width - side - s.width, y: Self.line - s.height / 2, width: s.width, height: s.height)
        for (i, r) in starts.enumerated() {
            r.frame = folded ? SideList.Rail.rect(railTop + SideList.Rail.step * CGFloat(i + 1))
                : NSRect(x: side, y: Self.height + DT.Size.field * CGFloat(i), width: max(0, bounds.width - side * 2), height: DT.Size.field)
        }
        flip.frame = SideList.Rail.rect(railTop).offsetBy(dx: folded ? 0 : -SideList.Edge.toRail, dy: 0)
        // on the shoulder of its drawing
        let c = count.intrinsicContentSize
        count.frame = NSRect(x: flip.frame.midX + DT.Space.s4, y: flip.frame.midY - flip.iconSize / 2 - c.height / 2 - 1, width: c.width, height: c.height)
    }

    // MARK: The empty parts are the window's title bar

    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        // beside the rows and the rail's cells there is nothing to take hold of
        return hit === self && convert(point, from: superview).y > Self.height ? nil : hit
    }
    override func mouseDown(with event: NSEvent) {
        guard let w = window else { return }
        guard event.clickCount == 2 else { w.performDrag(with: event); return }
        // as set in System Settings, Desktop & Dock
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": w.performMiniaturize(nil)
        case "None": break
        default: w.performZoom(nil)
        }
    }
}
