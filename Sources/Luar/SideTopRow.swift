import AppKit

// The top of the sidebar (HANDOVER, "Sidebar, top row"). Level with the window's own three lights: lights, fold and, at the
// other end, what the list shows. Its empty parts move the window. Under it two rows in the list's own columns, New session
// and Search; they stay while the list scrolls. On the rail only the lights stay, and the switch, new and
// search are its first cells (SideList.Rail). Without the lights (full screen) nothing keeps their place: the row begins
// where the headings do, and the rail's first cell stands level with the sheet's own controls.

@MainActor
final class SideTopRow: NSView {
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
        for v in [fold, flip, count] as [NSView] { v.wantsLayer = true }
        flip.drawsSelection = false   // chosen, it is in full ink, as in the switch
        flip.isSelected = true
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

    /// `home`: it is on the sheet, so New session is where one is.
    func show(style s: SideStyle, wantsYou n: Int, home: Bool = false) {
        style = s
        if new.isSelected != home {
            new.isSelected = home
            #if DEBUG
            // `LUAR_SAY_LIT=1`: when New session is lit and when not, for a look at the launch
            if ProcessInfo.processInfo.environment["LUAR_SAY_LIT"] != nil { print("LIT New session \(home)"); fflush(stdout) }
            #endif
        }
        let i = s == .inbox ? 1 : 0
        if views.selectedIndex != i { views.selectedIndex = i }
        views.setCount(n, wants: true, at: 1)
        flip.symbol = s == .inbox ? "inbox" : "folder"
        flip.toolTip = s == .inbox ? "Show projects" : "Show inbox"
        flip.accessibilityText = n > 0 ? "\(flip.toolTip!), \(n) need you" : flip.toolTip
        if count.count != n { count.count = n }
        count.isHidden = !folded && !travels || n == 0
        needsLayout = true
    }

    /// The text size changed, or the desk got a painting.
    func restyle() { starts.forEach { $0.needsLayout = true; $0.needsDisplay = true }; needsLayout = true }

    func fold(_ on: Bool, animated: Bool) {
        guard on != folded else { return }
        folded = on
        MMotion.show(views, !on, animated: animated)
        starts.forEach { $0.folded = on }
        needsLayout = true
        trips += 1
        travels = animated && !MMotion.reduceMotion
        // the chosen icon and the count are the rail's first cell: they leave the switch and come back to it
        views.lent = travels
        flip.isSelected = !on
        if on || travels { flip.isHidden = false }
        if !on || travels { fold.isHidden = false }
        guard travels else { arrive(); return }
        let trip = trips
        DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.fold) { [weak self] in MainActor.assumeIsolated { if let self, self.trips == trip { self.arrive() } } }
    }
    private func arrive() {
        travels = false
        views.lent = false
        flip.isHidden = !folded
        fold.isHidden = folded   // the sheet has it now
        count.isHidden = !folded || count.count == 0
    }
    private var travels = false, trips = 0
    /// From where the button that folds stands to where the one that unfolds does.
    var toCorner: CGSize {
        let a = lightsEnd.map { $0 + DT.Space.s8 + DT.Size.iconButton / 2 } ?? SideList.Edge.x + fold.iconSize / 2
        return CGSize(width: StageCorner.besideRail.x - a, height: StageCorner.besideRail.y - Self.line)
    }
    /// The middles of the chosen icon and of the count, wherever they stand now.
    func spots(in v: NSView) -> [NSPoint] { layoutSubtreeIfNeeded(); return [flip, count, fold].map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: v) } }
    func glide(from old: [NSPoint], in v: NSView, over time: TimeInterval, key: String) {
        for (x, (a, z)) in zip([flip, count, fold] as [NSView], zip(old, spots(in: v))) {
            guard let l = x.layer else { continue }
            MMotion.shift(l, to: NSPoint(x: a.x - z.x, y: a.y - z.y), over: time, key: key)
        }
    }

    override func layout() {
        super.layout()
        let z = DT.Size.iconButton, y = Self.line - z / 2
        // without the lights its icon stands in line with the headings
        let open = NSRect(x: lightsEnd.map { $0 + DT.Space.s8 } ?? SideList.Edge.x - (z - fold.iconSize) / 2, y: y, width: z, height: z), there = StageCorner.besideRail
        fold.frame = folded ? NSRect(x: there.x - z / 2, y: there.y - z / 2, width: z, height: z) : open
        // it ends where the rows under it do
        let s = views.intrinsicContentSize, side = SideList.Sizes.side
        views.frame = NSRect(x: bounds.width - side - s.width, y: Self.line - s.height / 2, width: s.width, height: s.height)
        for (i, r) in starts.enumerated() {
            r.frame = folded ? SideList.Rail.rect(railTop + SideList.Rail.step * CGFloat(i + 1))
                : NSRect(x: side, y: Self.height + DT.Size.field * CGFloat(i), width: max(0, bounds.width - side * 2), height: DT.Size.field)
        }
        let c = count.intrinsicContentSize, cell = SideList.Rail.cell
        guard folded else {
            // out of sight, where they leave from and come back to
            guard let at = views.spots.map({ (icon: convert($0.icon, from: views), count: convert($0.count, from: views)) }) else { return }
            flip.frame = NSRect(x: at.icon.x - cell.width / 2, y: at.icon.y - cell.height / 2, width: cell.width, height: cell.height)
            count.frame = NSRect(x: at.count.x - c.width / 2, y: at.count.y - c.height / 2, width: c.width, height: c.height)
            return
        }
        flip.frame = SideList.Rail.rect(railTop)
        // on the shoulder of its drawing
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
