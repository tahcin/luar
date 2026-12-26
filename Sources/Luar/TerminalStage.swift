import AppKit

/// Split panes (spec 9a, R8): one to four terminals side by side, each in its own card.
///
/// Spec 6a still holds with several panes: exactly the cores shown in a pane are attached and in the
/// window; every other core is detached and out of the hierarchy. Panes are laid out edge to edge
/// with a gap between them and never overlap (covered-but-attached terminals keep drawing, see
/// spikes/swiftterm/RESULTS.md). Each visible pane gets its own Metal view through
/// SwiftTermCore's attach, which is what the benchmark wants: visible panes must draw.
///
/// Layout: one pane fills the stage. The first split picks the axis (Split Right: columns side by
/// side, Split Down: rows); further splits add along that axis, and a fourth pane turns the stage
/// into a 2×2 grid (reading order). Dividers live in the gaps: drag to resize, double-click to
/// equalize. Nothing animates.
///
/// Selection model: TabsModel.selectedID is always the focused pane's tab. MainWindowController calls
/// `apply(tabs:attached:)` on every tabs change: a selected tab already shown in a pane focuses that
/// pane; any other selected tab replaces the focused pane's tab. Panes whose tab closed go away.
@MainActor
final class TerminalStage: NSView {
    enum Axis: String { case columns, rows }
    /// Where a dragged session lands on a pane (R3): beside it, or in place of its tab.
    enum DropZone: String { case left, right, top, bottom, replace }
    /// The pane under the cursor, what a drop there does, and the rectangle (stage coordinates) to highlight.
    struct DropTarget: Equatable { let pane: Int; let zone: DropZone; let rect: NSRect }

    static let maxPanes = 4
    private static let gap: CGFloat = DT.Space.s12
    private static let minPane: CGFloat = 160

    /// Clicking a pane other than the focused one (or its header). The host selects that tab.
    var onFocusTab: ((UUID) -> Void)?
    /// The × in a pane's header.
    var onClosePane: ((Int) -> Void)?
    /// A pane header's git chip (G1): its tab is focused first, then the host opens the Diff page.
    var onOpenDiff: (() -> Void)?
    /// QA A-6: Resume on an ended Claude session's pane (the tab's id).
    var onResume: ((UUID) -> Void)?
    /// Runs in `apply` after the outgoing cores are detached and before the new ones attach: the host
    /// can change the stage's size there (the session's own side panel width) so the incoming terminal
    /// draws its first frame at its final size, and the outgoing one is never resized on screen.
    var willAttach: (() -> Void)?

    // The new look (PaneStage.swift): columns of stacked panes on the window's paper. Extensions can't hold stored properties.
    /// Where the panes stand. `panes` follows it, in its order.
    var grid = PaneGrid()
    /// Only the pane you are in has room (StageRoom.solo).
    var solo = false, soloTurned = false
    /// What the last `room` said: the header and status bar of each pane go by it.
    var sidebarFolded = false, panelBeside = false
    var paperDividers: [PaneDivider] = []
    var dropTint: PaneDropTint?
    var glides = 0
    var paper: PaneKeeper?
    /// The window says how things stand (`MainWindowController.roomAsk`), and is told of a split, a close or a move made here.
    var roomAsk: (() -> RoomAsk?)?
    var onGridChange: (() -> Void)?
    /// Just before: what was opened by hand gives its room back in the same step, not in a second one after it.
    var onGridWillChange: (() -> Void)?

    var panes: [StagePane] = []
    var focusedIndex = 0
    private(set) var axis: Axis = .columns
    /// Shares along the axis for 1–3 panes; they sum to 1.
    private var fractions: [CGFloat] = [1]
    /// Grid (4 panes): where the column and row splits sit.
    private var gridColumn: CGFloat = 0.5
    private var gridRow: CGFloat = 0.5
    private var dividers: [StageDivider] = []
    private let emptyView: NSView
    private var clickMonitor: Any?
    /// The tabs of the last `apply`, so a drop can ask the host to re-run it when it selects nothing new.
    private(set) weak var lastTabs: TabsModel?
    private let dropHighlight = DropHighlight()
    private var highlighted: DropTarget?

    var isGrid: Bool { panes.count == 4 }
    var canSplit: Bool { panes.count < Self.maxPanes }
    /// Tab shown in each pane, in pane order (nil only for the lone empty pane).
    var shownTabIDs: [UUID?] { panes.map(\.tabID) }
    var focusedTabID: UUID? { panes.indices.contains(focusedIndex) ? panes[focusedIndex].tabID : nil }

    init(emptyView: NSView) {
        self.emptyView = emptyView
        super.init(frame: .zero)
        addPaneView(at: 0, tabID: nil)
        if Look.paper { paper = PaneKeeper(self) }
        registerForDraggedTypes([SessionDrag.type])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // MARK: Model

    /// Brings the panes in line with the tabs: drops panes whose tab closed, follows the selection,
    /// then attaches exactly the shown cores (when `attached`, i.e. the window is open) and detaches
    /// everything else. Focuses the focused pane's terminal when the focus or its tab changed.
    func apply(tabs: TabsModel, attached: Bool) {
        lastTabs = tabs
        let before = (focusedIndex, focusedTabID)
        let ids = Set(tabs.tabs.map(\.id))
        if Look.paper {
            follow(tabs, ids)
            reconcile(tabs: tabs, attached: attached)
            paper?.refresh()
            if attached, before != (focusedIndex, focusedTabID) { focusedCore(tabs)?.focus() }
            if attached { scheduleHiddenSizing() }
            return
        }
        var seen = Set<UUID>()
        for i in panes.indices.reversed() {
            let id = panes[i].tabID
            let gone = id.map { !ids.contains($0) } ?? (panes.count > 1)
            let duplicate = id.map { seen.contains($0) } ?? false
            if let id { seen.insert(id) }
            guard gone || duplicate else { continue }
            if panes.count > 1 { removePane(at: i) } else { panes[i].tabID = nil }
        }
        if let sel = tabs.selectedID {
            if let i = panes.firstIndex(where: { $0.tabID == sel }) { focusedIndex = i }
            else { panes[focusedIndex].tabID = sel }
        } else if panes.count == 1 {
            panes[0].tabID = nil
        }
        reconcile(tabs: tabs, attached: attached)
        if attached, before != (focusedIndex, focusedTabID) { focusedCore(tabs)?.focus() }
        if attached { scheduleHiddenSizing() }
    }

    // MARK: Hidden terminals take the pane's size ahead of time (r3 speed)

    /// A session shown after the pane changed size (window resize, sidebar or side panel, splits) used
    /// to resize on the switch: SwiftTerm reflowed its whole scrollback right after the commit (25–45 ms
    /// with 4,000 lines) and it drew a second first frame. Instead, a second after the layout last
    /// changed and only while Luar's input is quiet, every hidden started terminal is given the size
    /// it would get in the focused pane (where a selected hidden tab lands), one resize per turn.
    private var hiddenSizing: DispatchWorkItem?
    /// LUAR_NO_HIDDEN_SIZING=1: hidden terminals keep their size until shown (A/B).
    private static let sizesHidden = ProcessInfo.processInfo.environment["LUAR_NO_HIDDEN_SIZING"] == nil

    func scheduleHiddenSizing(after delay: TimeInterval = 1) {
        guard Self.sizesHidden else { return }
        hiddenSizing?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.sizeNextHidden() } }
        hiddenSizing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func sizeNextHidden() {
        hiddenSizing = nil
        guard let tabs = lastTabs, let w = window, w.isVisible, !inLiveResize,
              panes.indices.contains(focusedIndex) else { return }
        if !InputActivity.quiet(0.5) { scheduleHiddenSizing(after: 0.5); return }
        let size = panes[focusedIndex].terminalSize
        guard size.width >= 1, size.height >= 1 else { return }
        let shown = Set(panes.compactMap(\.shownTabID))
        for tab in tabs.tabs where !shown.contains(tab.id) {
            // One real resize per turn (each can reflow a long scrollback); cheap no-ops run on.
            if tab.core.prepareHidden(size: size) { scheduleHiddenSizing(after: 0.05); return }
        }
    }

    /// Adds a pane after the focused one showing `tabID` and focuses it. The caller then selects the
    /// tab, which runs `apply`. The first split sets the axis.
    func insertPane(tabID: UUID, axis: Axis) { insertPane(tabID: tabID, axis: axis, at: focusedIndex + 1) }

    /// The same at a given position (before or after the pane a session was dropped on).
    func insertPane(tabID: UUID, axis: Axis, at index: Int) {
        if Look.paper {
            split(with: tabID, side: axis == .columns ? .right : .below)
            // The caller selects it in this turn; then the window makes room.
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onGridChange?() } }
            return
        }
        guard canSplit else { return }
        if panes.count == 1 { self.axis = axis }
        let at = max(0, min(index, panes.count))
        addPaneView(at: at, tabID: tabID)
        focusedIndex = at
        equalize()
    }

    /// Closes a pane (its tab keeps running, detached) and returns the tab of the pane that gets
    /// focus. Never closes the last pane.
    @discardableResult
    func closePane(at i: Int) -> UUID? {
        guard panes.count > 1, panes.indices.contains(i) else { return nil }
        if Look.paper { return takeOut(at: i) }
        removePane(at: i)
        return focusedTabID
    }

    /// Before `tabID` closes: when another pane would take over, the tab to select so focus moves to
    /// a neighbouring pane rather than TabsModel's next tab replacing the closing pane.
    func tabToSelectBeforeClosing(_ tabID: UUID) -> UUID? {
        guard panes.count > 1, let i = panes.firstIndex(where: { $0.tabID == tabID }), i == focusedIndex else { return nil }
        let next = i + 1 < panes.count ? i + 1 : i - 1
        return panes[next].tabID
    }

    /// The tab `delta` panes away from the focused one, wrapping (⌘⌥← / ⌘⌥→).
    func tabID(focusDelta delta: Int) -> UUID? {
        guard panes.count > 1 else { return nil }
        return panes[(focusedIndex + delta + panes.count) % panes.count].tabID
    }

    /// Takes every core out of the window (the window closed). The panes remember their tabs.
    func detachAll() {
        for p in panes { p.detach() }
        if panes.count == 1 { panes[0].showEmpty(emptyView) }
    }

    /// Divider double-click: equal shares.
    func equalize() {
        if Look.paper { equalizePaper(); return }
        fractions = Array(repeating: 1 / CGFloat(max(1, linearCount)), count: max(1, linearCount))
        gridColumn = 0.5
        gridRow = 0.5
        needsLayout = true
    }

    // MARK: Panes

    private var linearCount: Int { isGrid ? 1 : panes.count }

    func addPaneView(at i: Int, tabID: UUID?) {
        let pane = StagePane()
        pane.tabID = tabID
        pane.onClose = { [weak self, weak pane] in
            guard let self, let pane, let i = self.panes.firstIndex(where: { $0 === pane }) else { return }
            self.onClosePane?(i)
        }
        pane.onHeaderClick = { [weak self, weak pane] in
            guard let id = pane?.tabID else { return }
            self?.onFocusTab?(id)
        }
        pane.onOpenDiff = { [weak self] in self?.onOpenDiff?() }
        pane.onResume = { [weak self, weak pane] in
            guard let id = pane?.tabID else { return }
            self?.onResume?(id)
        }
        panes.insert(pane, at: i)
        addSubview(pane.view)
        if !Look.paper { rebuildDividers() }
        updateClickMonitor()
    }

    private func removePane(at i: Int) {
        let pane = panes.remove(at: i)
        pane.detach()
        pane.view.removeFromSuperview()
        if i < focusedIndex || focusedIndex >= panes.count { focusedIndex = max(0, focusedIndex - 1) }
        // QA B-7: the panes left share the stage equally (giving the closed share to one neighbour left
        // them uneven).
        fractions = Array(repeating: 1 / CGFloat(panes.count), count: panes.count)
        gridColumn = 0.5
        gridRow = 0.5
        rebuildDividers()
        updateClickMonitor()
        needsLayout = true
    }

    /// Two phases so a tab moving between panes is never pulled out of its new card: first every
    /// pane whose core changes lets go of it, then the new cores go in.
    func reconcile(tabs: TabsModel, attached: Bool, announce: Bool = true) {
        let multi = panes.count > 1
        for (i, p) in panes.enumerated() {
            let want = attached && onSheet(i) ? p.tabID : nil
            // A tab restarted in place keeps its id but has a new terminal.
            if p.shownTabID != want || (want != nil && p.shownCore !== want.flatMap { tabs.tab($0)?.core }) { p.detach() }
        }
        if attached, announce { willAttach?() }
        if Look.paper { placePanes() }
        for (i, p) in panes.enumerated() {
            let tab = p.tabID.flatMap { tabs.tab($0) }
            if attached, let tab {
                if p.shownTabID != tab.id, onSheet(i) { p.attach(tab) }
            } else if tab == nil {
                p.showEmpty(i == 0 && !multi ? emptyView : nil)
            }
            p.update(tab, showsHeader: multi, focused: multi && i == focusedIndex)
        }
        needsLayout = true
    }

    private func focusedCore(_ tabs: TabsModel) -> TerminalCore? {
        focusedTabID.flatMap { tabs.tab($0)?.core }
    }

    // MARK: Drop a session (R3, spec 9b.2 "drag a session into a split")

    /// Fraction of a pane's width or height, from each edge, that means "split on that side"; inside it
    /// the drop replaces the pane's tab.
    private static let edgeBand: CGFloat = 0.25

    private func paneIndex(at p: NSPoint) -> Int? {
        let slack = Self.gap / 2
        return panes.firstIndex { $0.view.frame.insetBy(dx: -slack, dy: -slack).contains(p) }
    }

    /// What dropping `tabID` at `p` (stage coordinates) would do, or nil when nothing: outside the panes, or
    /// on the pane that already shows the tab. The edge nearest the cursor splits that side of the pane;
    /// the middle, an empty pane, and any pane of a full stage replace its tab. With several panes the
    /// stage has one axis, so a split on the other axis lands before or after along it (the highlight shows
    /// where).
    func dropTarget(at p: NSPoint, tabID: UUID) -> DropTarget? {
        if Look.paper { return paperTarget(at: p, tabID: tabID)?.target }
        guard let i = paneIndex(at: p), panes[i].tabID != tabID else { return nil }
        let f = panes[i].view.frame
        var zone = DropZone.replace
        if panes[i].tabID != nil, canSplit, f.width > 0, f.height > 0 {
            let rx = (p.x - f.minX) / f.width, ry = (p.y - f.minY) / f.height
            let nearest = [(rx, DropZone.left), (1 - rx, .right), (ry, .top), (1 - ry, .bottom)].min { $0.0 < $1.0 }!
            if nearest.0 < Self.edgeBand { zone = nearest.1 }
        }
        if panes.count > 1 {
            switch (axis, zone) {
            case (.columns, .top): zone = .left
            case (.columns, .bottom): zone = .right
            case (.rows, .left): zone = .top
            case (.rows, .right): zone = .bottom
            default: break
            }
        }
        let r: NSRect
        switch zone {
        case .left: r = NSRect(x: f.minX, y: f.minY, width: f.width / 2, height: f.height)
        case .right: r = NSRect(x: f.midX, y: f.minY, width: f.width / 2, height: f.height)
        case .top: r = NSRect(x: f.minX, y: f.minY, width: f.width, height: f.height / 2)
        case .bottom: r = NSRect(x: f.minX, y: f.midY, width: f.width, height: f.height / 2)
        case .replace: r = f
        }
        return DropTarget(pane: i, zone: zone, rect: r)
    }

    /// Does the drop: a side zone splits the pane with the tab (moving it when another pane shows it, so the
    /// stage never shows a tab twice), the middle shows the tab in that pane (swapping with the pane that
    /// showed it). Then asks the host to select the tab, which attaches it. The panes never exceed four.
    @discardableResult
    func drop(tabID: UUID, on t: DropTarget) -> Bool {
        if Look.paper { return paperDrop(tabID: tabID, on: t) }
        guard panes.indices.contains(t.pane), panes[t.pane].tabID != tabID else { return false }
        let src = panes.firstIndex { $0.tabID == tabID }
        switch t.zone {
        case .replace:
            if let src { panes[src].tabID = panes[t.pane].tabID }
            panes[t.pane].tabID = tabID
            focusedIndex = t.pane
        case .left, .right, .top, .bottom:
            guard canSplit else { return false }
            var at = t.pane
            if let src {
                removePane(at: src)
                if src < at { at -= 1 }
            }
            let after = t.zone == .right || t.zone == .bottom
            insertPane(tabID: tabID, axis: t.zone == .left || t.zone == .right ? .columns : .rows, at: after ? at + 1 : at)
        }
        needsLayout = true
        onFocusTab?(tabID)
        // Selecting the tab that is already selected changes nothing in the model: run the host's sync anyway.
        if let tabs = lastTabs, tabs.selectedID == tabID { tabs.refresh() }
        return true
    }

    private func setHighlight(_ target: DropTarget?) {
        if Look.paper { if target == nil { dropTint?.leave(); dropTint = nil }; return }
        guard target != highlighted else { return }
        highlighted = target
        if let target {
            if dropHighlight.superview !== self || subviews.last !== dropHighlight {
                addSubview(dropHighlight, positioned: .above, relativeTo: nil)
            }
            dropHighlight.frame = bounds
            dropHighlight.zone = target.zone
            dropHighlight.rect = target.rect
            dropHighlight.isHidden = false
        } else {
            dropHighlight.rect = nil
            dropHighlight.isHidden = true
        }
    }

    private func dragOperation(_ sender: NSDraggingInfo) -> NSDragOperation {
        if Look.paper { return paperDrag(sender) }
        guard let id = SessionDrag.tabID(from: sender.draggingPasteboard), lastTabs?.tab(id) != nil,
              let t = dropTarget(at: convert(sender.draggingLocation, from: nil), tabID: id) else {
            setHighlight(nil)
            return []
        }
        setHighlight(t)
        return .move
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dragOperation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dragOperation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { setHighlight(nil) }
    override func draggingEnded(_ sender: NSDraggingInfo) { setHighlight(nil) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { setHighlight(nil) }
        guard let id = SessionDrag.tabID(from: sender.draggingPasteboard),
              let t = dropTarget(at: convert(sender.draggingLocation, from: nil), tabID: id) else { return false }
        return drop(tabID: id, on: t)
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        if Look.paper { layoutPaper(); return }
        let frames = paneFrames(in: bounds)
        var moved = false
        for (p, f) in zip(panes, frames) where p.view.frame != f { p.view.frame = f; moved = true }
        layoutDividers(frames)
        if moved, lastTabs != nil { scheduleHiddenSizing() }
    }

    // MARK: Following a panel or sidebar slide (V11, spec 9b.7 "Panels and sidebar")

    /// Each pane's frame in window coordinates, now (`stage` nil) or as it would be with the stage at `stage`
    /// (window coordinates; only the horizontal edges move in a panel or sidebar slide).
    func paneWindowFrames(stage: NSRect? = nil) -> [NSRect] {
        guard let stage else { return panes.map { $0.view.convert($0.view.bounds, to: nil) } }
        return paneFrames(in: NSRect(origin: .zero, size: NSSize(width: stage.width, height: bounds.height))).map { f in
            let w = convert(f, to: nil)
            return NSRect(x: stage.minX + f.minX, y: w.minY, width: f.width, height: w.height)
        }
    }

    /// Slides and resizes the pane cards horizontally, on layers (position and bounds, no layout and nothing
    /// redrawn; the terminals keep their grid meanwhile, see SwiftTermCore.holdResizes). The layout has the `open`
    /// frames throughout; the cards travel from fraction `from` to `to` of the way to the `closed` ones (0 open,
    /// 1 closed) and hold there when they end closed, until the host applies that layout and calls `endSlide`.
    /// Offsets are additive and keyed by `side`, so the sidebar and the side panel can slide at the same time, and
    /// a new call for a side replaces its run (a reversal starts at the fraction on screen).
    func slidePanes(_ side: String, open: [NSRect], closed: [NSRect], from: CGFloat, to: CGFloat, curve: CAMediaTimingFunction) {
        for (i, p) in panes.enumerated() where open.indices.contains(i) && closed.indices.contains(i) {
            p.slide(side, open: open[i], closed: closed[i], from: from, to: to, curve: curve)
        }
    }

    /// Drops a side's slide animations (the host has applied the layout they ended at).
    func endSlide(_ side: String) { panes.forEach { $0.endSlide(side) } }

    /// Pane rectangles: edge to edge with `gap` between them, never overlapping.
    func paneFrames(in b: NSRect) -> [NSRect] {
        let g = Self.gap
        if isGrid {
            let w0 = ((b.width - g) * gridColumn).rounded(), h0 = ((b.height - g) * gridRow).rounded()
            let x1 = b.minX + w0 + g, y1 = b.minY + h0 + g
            return [NSRect(x: b.minX, y: b.minY, width: w0, height: h0),
                    NSRect(x: x1, y: b.minY, width: b.maxX - x1, height: h0),
                    NSRect(x: b.minX, y: y1, width: w0, height: b.maxY - y1),
                    NSRect(x: x1, y: y1, width: b.maxX - x1, height: b.maxY - y1)]
        }
        let n = panes.count
        if fractions.count != n { fractions = Array(repeating: 1 / CGFloat(n), count: n) }
        let length = axis == .columns ? b.width : b.height
        let avail = max(0, length - g * CGFloat(n - 1))
        var out: [NSRect] = []
        var pos: CGFloat = 0
        for i in 0..<n {
            let end = i == n - 1 ? length : (pos + avail * fractions[i]).rounded()
            let size = max(0, end - pos)
            out.append(axis == .columns ? NSRect(x: b.minX + pos, y: b.minY, width: size, height: b.height)
                                        : NSRect(x: b.minX, y: b.minY + pos, width: b.width, height: size))
            pos = end + g
        }
        return out
    }

    private func rebuildDividers() {
        for d in dividers { d.removeFromSuperview() }
        dividers = []
        let specs: [(StageDivider.Kind, Bool)]
        if isGrid { specs = [(.gridColumn, true), (.gridRow, false)] }
        else { specs = (0..<max(0, panes.count - 1)).map { (.linear($0), axis == .columns) } }
        for (kind, vertical) in specs {
            let d = StageDivider(kind: kind, vertical: vertical)
            d.onDrag = { [weak self] kind, point in self?.drag(kind, to: point) }
            // A divider drag is one resize gesture: main-screen panes reflow once, at mouse-up.
            d.onBegin = { [weak self] in self?.panes.forEach { $0.shownCore?.beginLiveResize() } }
            d.onEnd = { [weak self] in self?.panes.forEach { $0.shownCore?.endLiveResize() } }
            d.onDoubleClick = { [weak self] in self?.equalize() }
            addSubview(d)
            dividers.append(d)
        }
        needsLayout = true
    }

    private func layoutDividers(_ frames: [NSRect]) {
        let g = Self.gap
        for d in dividers {
            let f: NSRect
            switch d.kind {
            case .gridColumn: f = NSRect(x: frames[0].maxX, y: bounds.minY, width: g, height: bounds.height)
            case .gridRow: f = NSRect(x: bounds.minX, y: frames[0].maxY, width: bounds.width, height: g)
            case .linear(let i):
                f = axis == .columns ? NSRect(x: frames[i].maxX, y: bounds.minY, width: g, height: bounds.height)
                                     : NSRect(x: bounds.minX, y: frames[i].maxY, width: bounds.width, height: g)
            }
            if d.frame != f { d.frame = f; window?.invalidateCursorRects(for: d) }
        }
    }

    /// `point` is in stage coordinates: the divider's centre follows it, within the minimum size.
    private func drag(_ kind: StageDivider.Kind, to point: NSPoint) {
        let g = Self.gap
        switch kind {
        case .gridColumn:
            let avail = bounds.width - g
            guard avail > 2 * Self.minPane else { return }
            gridColumn = min(max((point.x - g / 2) / avail, Self.minPane / avail), 1 - Self.minPane / avail)
        case .gridRow:
            let avail = bounds.height - g
            guard avail > 2 * Self.minPane else { return }
            gridRow = min(max((point.y - g / 2) / avail, Self.minPane / avail), 1 - Self.minPane / avail)
        case .linear(let i):
            guard i + 1 < fractions.count else { return }
            let length = axis == .columns ? bounds.width : bounds.height
            let avail = length - g * CGFloat(panes.count - 1)
            guard avail > 0 else { return }
            let p = axis == .columns ? point.x : point.y
            let start = fractions[..<i].reduce(0, +) * avail + CGFloat(i) * g
            let pair = fractions[i] + fractions[i + 1]
            let minShare = min(Self.minPane / avail, pair / 2)
            let share = min(max((p - g / 2 - start) / avail, minShare), pair - minShare)
            fractions[i] = share
            fractions[i + 1] = pair - share
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    // MARK: Click to focus

    /// A click anywhere in an unfocused pane focuses it. The event goes on to the terminal as usual.
    /// The monitor only exists while there is more than one pane.
    func updateClickMonitor() {
        if panes.count > 1, clickMonitor == nil {
            clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.handleClick(event) }
                return event
            }
        } else if panes.count <= 1, let m = clickMonitor {
            NSEvent.removeMonitor(m)
            clickMonitor = nil
        }
    }

    private func handleClick(_ event: NSEvent) {
        guard event.window === window, window != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard let i = panes.firstIndex(where: { $0.view.frame.contains(p) }), i != focusedIndex,
              let id = panes[i].tabID else { return }
        // A click on a pane's own buttons (close ×) is for the button: closing an unfocused pane must not
        // first focus it and then hand focus on again (review r5 finding 25).
        if let root = window?.contentView, let hit = root.hitTest(root.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
           hit is MInteractiveView, hit.isDescendant(of: panes[i].view) { return }
        onFocusTab?(id)
    }

    // MARK: Debug (R8)

    /// One line per pane, then whether any two panes overlap.
    func debugDescription(tabs: TabsModel) -> String {
        layoutSubtreeIfNeeded()
        var lines = panes.enumerated().map { i, p -> String in
            let mark = i == focusedIndex ? "*" : " "
            let f = p.view.frame
            let tab = p.tabID.flatMap { tabs.tab($0) }
            return "\(mark) pane\(i) tab=\(p.tabID.map { String($0.uuidString.prefix(8)) } ?? "-") attached=\(p.shownTabID != nil) "
                + "frame=\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)) \(tab?.displayTitle ?? "")"
        }
        let frames = panes.map(\.view.frame)
        var overlap = false
        for i in frames.indices { for j in frames.indices where j > i && frames[i].intersects(frames[j]) { overlap = true } }
        if Look.paper {
            lines.append("layout=\(grid.columns.map { "\($0.count)" }.joined(separator: "+")) panes=\(panes.count) solo=\(solo) overlap=\(overlap)")
            return lines.joined(separator: "\n")
        }
        lines.append("layout=\(isGrid ? "grid" : axis.rawValue) panes=\(panes.count) overlap=\(overlap)")
        return lines.joined(separator: "\n")
    }
}

// MARK: - One pane

/// A card holding one tab's core and its command-block overlay, with a slim header while the stage
/// shows more than one pane.
@MainActor
final class StagePane {
    let view = NSView()
    var tabID: UUID?
    private(set) var shownTabID: UUID?
    var onClose: (() -> Void)?
    var onHeaderClick: (() -> Void)?
    var onOpenDiff: (() -> Void)?
    var onResume: (() -> Void)?

    let card = PaneCard()
    /// The new look: the header over the terminal, the bar under it, and what floats between them (PaneStage.swift).
    private(set) lazy var chrome = PaneChrome(self)
    /// QA A-6: shown while the pane's Claude session has ended and its shell is still there. Built on first use.
    private var resumeBar: ResumeBar?
    private var resumeBarTop: NSLayoutConstraint?
    private lazy var header = PaneHeader()
    private(set) weak var shownCore: TerminalCore?
    private weak var empty: NSView?
    /// Warp-style command blocks over plain shell tabs (spec 4); draws nothing for Claude tabs.
    let blocksOverlay: CommandBlocksOverlay = {
        let o = CommandBlocksOverlay(frame: .zero)
        o.gutter = DT.Space.s12
        return o
    }()
    /// Room between the card's edge and the terminal grid; painted in the terminal background.
    private let inset = Look.paper
        ? NSEdgeInsets(top: PaneMeasure.head + PaneMeasure.top, left: PaneMeasure.side, bottom: PaneMeasure.status + PaneMeasure.bottom, right: PaneMeasure.side)
        : NSEdgeInsets(top: DT.Space.s12, left: DT.Space.s16, bottom: DT.Space.s12, right: DT.Space.s12)
    private var overlayTop: NSLayoutConstraint?
    /// V11 no-flash: a new or restored session whose process hasn't printed yet shows a quiet line in the
    /// card instead of an empty one, but only after `startingDelay`, so a shell that paints quickly never
    /// flashes it. Hidden at the first output, on detach and when the process exits.
    private let starting = label("Starting…", DT.font(.body), DT.muted)
    private var startingWork: DispatchWorkItem?
    private static let startingDelay: TimeInterval = 0.15

    init() {
        pin(card, in: view)
        // The block overlay stays in the card for the pane's life (r2 speed): a switch only swaps the
        // terminal under it, instead of removing and re-adding a terminal-sized view and its constraints.
        blocksOverlay.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(blocksOverlay)
        let oTop = blocksOverlay.topAnchor.constraint(equalTo: card.topAnchor, constant: inset.top)
        overlayTop = oTop
        NSLayoutConstraint.activate([
            oTop,
            blocksOverlay.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -inset.bottom),
            // The block chrome (sticky strip, separators) is 4 from the card on both sides: the overlay's left edge is
            // 4 in (16 inset minus the 12 pt tick gutter), so its right edge is too (review r3 P3-7). The grid
            // itself keeps its 12 pt right inset.
            blocksOverlay.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -DT.Space.s4),
            blocksOverlay.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: inset.left - blocksOverlay.gutter),
        ])
        if !Look.paper {
        header.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: card.topAnchor),
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: DT.Size.paneHeader),
        ])
        header.isHidden = true
        }
        starting.translatesAutoresizingMaskIntoConstraints = false
        starting.isHidden = true
        starting.setAccessibilityLabel("Starting")
        card.addSubview(starting)
        NSLayoutConstraint.activate([
            starting.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            starting.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
        if Look.paper { chrome.build(in: card); return }
        header.onClose = { [weak self] in self?.onClose?() }
        header.onClick = { [weak self] in self?.onHeaderClick?() }
        header.git.onOpenDiff = { [weak self] in self?.onHeaderClick?(); self?.onOpenDiff?() }
    }

    func attach(_ tab: TerminalTab) {
        BenchProbe.mark("attach.begin")
        detach()
        empty?.removeFromSuperview()
        let term = tab.core.view
        // Placed by frame, not constraints (r2 speed): the terminal has its final frame before
        // setAttached draws its first frame, so no constraint pass later in the turn resizes it and
        // makes it draw a second one, and a switch adds no constraints to the window's engine.
        term.translatesAutoresizingMaskIntoConstraints = true
        term.autoresizingMask = []
        card.terminal = term
        card.terminalInsets = NSEdgeInsets(top: topInset, left: inset.left, bottom: inset.bottom, right: inset.right)
        card.layoutSubtreeIfNeeded()
        card.placeTerminal()
        card.addSubview(term, positioned: .below, relativeTo: blocksOverlay)
        tab.core.setAttached(true)
        blocksOverlay.core = tab.core
        shownCore = tab.core
        shownTabID = tab.id
        armStarting(tab)
        BenchProbe.mark("attach.end")
    }

    /// Shows "Starting…" after `startingDelay` if the shown process still has printed nothing.
    private func armStarting(_ tab: TerminalTab) {
        guard let core = tab.core as? SwiftTermCore, !core.hasOutput, tab.exitCode == nil else { return }
        // The label sits above the terminal (it was added to the card after the block overlay, and the
        // terminal always goes in below that), centred so it never covers the cursor.
        let work = DispatchWorkItem { [weak self, weak core, weak tab] in
            MainActor.assumeIsolated {
                guard let self, let core, self.shownCore === core, !core.hasOutput, tab?.exitCode == nil else { return }
                self.startingWork = nil
                self.starting.isHidden = false
                MMotion.appear(self.starting)
            }
        }
        startingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.startingDelay, execute: work)
        core.whenFirstOutput { [weak self, weak core] in
            guard let self, let core, self.shownCore === core else { return }
            // The first output is on screen: the line fades out under it rather than blinking away.
            self.startingWork?.cancel()
            self.startingWork = nil
            guard !self.starting.isHidden else { return }
            MMotion.disappear(self.starting) { [weak self] in
                // Hidden either way: a newer "Starting…" shows it again after its own delay.
                self?.starting.isHidden = true
            }
        }
    }

    private func hideStarting() {
        startingWork?.cancel()
        startingWork = nil
        starting.isHidden = true
    }

    /// Stops the shown core drawing and takes its view out of the window (spec 6a).
    func detach() {
        hideStarting()
        guard let core = shownCore else { shownTabID = nil; return }
        blocksOverlay.core = nil
        core.setAttached(false)
        core.view.removeFromSuperview()
        card.terminal = nil
        shownCore = nil
        shownTabID = nil
    }

    /// The lone pane with no tab shows the "No session open" view; nil just clears.
    func showEmpty(_ view: NSView?) {
        guard let view else { empty?.removeFromSuperview(); return }
        if view.superview !== card { pin(view, in: card) }
        empty = view
    }

    private var topInset: CGFloat { Look.paper ? inset.top : header.isHidden ? inset.top : DT.Size.paneHeader + DT.Space.s8 }

    // MARK: Slide (V11)

    private static let slideKeys = ["luar.slideX", "luar.slideW"]
    private var slid: [String: [CALayer]] = [:]

    /// Horizontal move and resize of this pane between window-space frames (TerminalStage.slidePanes): the
    /// pane view moves, its card and the terminal's clipping container change width. Everything else in the
    /// card (split header, block chrome) keeps its frame until the layout catches up.
    func slide(_ side: String, open: NSRect, closed: NSRect, from: CGFloat, to: CGFloat, curve: CAMediaTimingFunction) {
        let dw = closed.width - open.width
        guard abs(closed.minX - open.minX) >= 0.5 || abs(dw) >= 0.5 else { return }
        var targets: [(CALayer, dx: CGFloat, dw: CGFloat)] = []
        // The pane view only moves (it draws nothing; its card and container carry the width).
        if let l = view.layer { targets.append((l, closed.minX - open.minX, 0)) }
        if let l = card.layer { targets.append((l, l.anchorPoint.x * dw, dw)) }
        if let l = shownCore?.view.layer { targets.append((l, l.anchorPoint.x * dw, dw)) }
        for (layer, dx, w) in targets {
            // Additive offsets from the open layout.
            if abs(dx) >= 0.5 {
                MMotion.run(layer, "position.x", from: Double(dx * from), to: Double(dx * to), duration: DT.Motion.panel, curve: curve,
                            additive: true, hold: to != 0, key: Self.slideKeys[0] + "." + side)
            }
            if abs(w) >= 0.5 {
                MMotion.run(layer, "bounds.size.width", from: Double(w * from), to: Double(w * to), duration: DT.Motion.panel, curve: curve,
                            additive: true, hold: to != 0, key: Self.slideKeys[1] + "." + side)
            }
            slid[side, default: []].append(layer)
        }
    }

    func endSlide(_ side: String) {
        for l in slid.removeValue(forKey: side) ?? [] { Self.slideKeys.forEach { l.removeAnimation(forKey: $0 + "." + side) } }
    }

    /// The size a terminal shown in this pane is placed at (PaneCard.placeTerminal), shown or not.
    var terminalSize: NSSize {
        let b = view.bounds
        return NSSize(width: max(0, b.width - inset.left - inset.right), height: max(0, b.height - topInset - inset.bottom))
    }

    func update(_ tab: TerminalTab?, showsHeader: Bool, focused: Bool) {
        if Look.paper {
            if tab?.exitCode != nil, !starting.isHidden || startingWork != nil { hideStarting() }
            return
        }
        if header.isHidden == showsHeader {
            header.isHidden = !showsHeader
            card.terminalInsets.top = topInset
            overlayTop?.constant = topInset
        }
        if showsHeader { header.update(tab, focused: focused) }
        if tab?.exitCode != nil, !starting.isHidden || startingWork != nil { hideStarting() }
        card.focused = focused
        updateResumeBar(tab)
    }

    /// The Resume bar sits in the card's top-right corner (over old output, never over the prompt below),
    /// below the split header when there is one. It fades in; a click hides it at once (the tab answers).
    private func updateResumeBar(_ tab: TerminalTab?) {
        guard shownTabID != nil, shownTabID == tab?.id, let tab, let notice = tab.notice else {
            if let bar = resumeBar, !bar.isHidden { bar.isHidden = true }
            return
        }
        let says = ResumeBar.words(notice, claude: tab.isClaudeTab)
        if let b = resumeBar, b.says != says { b.removeFromSuperview(); resumeBar = nil }
        let bar: ResumeBar
        if let b = resumeBar { bar = b } else {
            bar = ResumeBar(says) { [weak self] in self?.onResume?() }
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.isHidden = true
            card.addSubview(bar, positioned: .above, relativeTo: nil)
            let top = bar.topAnchor.constraint(equalTo: card.topAnchor)
            NSLayoutConstraint.activate([top, bar.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: bar.margin - DT.Space.s8)])
            resumeBar = bar
            resumeBarTop = top
        }
        resumeBarTop?.constant = (header.isHidden ? 0 : DT.Size.paneHeader) + DT.Space.s8 - bar.margin
        if bar.isHidden {
            bar.isHidden = false
            MMotion.appear(bar)
        }
    }
}

/// QA A-6: "Session ended" and a Resume button on the pop-up surface (the toast's body, so it reads as the
/// same kind of notice). Resume types `claude --resume <id>` into the tab's shell; nothing resumes by itself.
/// The same bar says when the session's helper went away, when it belongs to an earlier login, or while a tab
/// waits for word of its session.
private final class ResumeBar: NSView {
    private let surface = MPopupSurface()
    private let body: MToast.ToastBody
    var margin: CGFloat { surface.margin }

    let says: Words

    struct Words: Equatable { var text: String; var action: String? }

    static func words(_ n: TerminalTab.Notice, claude: Bool) -> Words {
        switch n {
        case .ended: Words(text: "Claude session ended", action: "Resume")
        case .left: Words(text: "Claude has ended here", action: "Start again")
        case .helperLost: Words(text: "\(AppName.shown) lost this session", action: claude ? "Resume" : "New shell")
        case .earlierLogin: Words(text: "From before you logged out", action: "Restart…")
        case .reconnecting: Words(text: "Reconnecting to this session…", action: nil)
        case .folderSilent: Words(text: "Waiting for its folder to answer…", action: nil)
        }
    }

    init(_ says: Words, onResume: @escaping () -> Void) {
        self.says = says
        body = MToast.ToastBody(text: says.text, symbol: nil, action: says.action.map { (title: $0, handler: onResume) })
        super.init(frame: .zero)
        addSubview(surface)
        surface.addSubview(body)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(says.text)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        let b = body.intrinsicContentSize
        return NSSize(width: b.width + margin * 2, height: b.height + margin * 2)
    }

    override func layout() {
        super.layout()
        surface.frame = bounds
        body.frame = surface.cardRect
    }

    /// The shadow margin lets clicks through to the terminal.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        return surface.cardRect.contains(p) ? super.hitTest(point) : nil
    }
}

/// The pane's card, drawn like MCard(fill: DT.termBg): 12 pt, hairline. With more than one pane the
/// focused one is quietly marked: its hairline is the stronger `DT.line2` and its header title is in full
/// ink while the others are muted. No blue ring: the person read the old 2 pt `DT.focus` border as "the ugly
/// focus ring when I switch" (review r5 finding 22; DESIGN.md §3 focus model). Painted in draw(_:) so
/// screenshots see it and nothing animates.
final class PaneCard: NSView, MHoverAware {
    /// The new look: what stands around the terminal, laid out with it. The card itself is clear: it is the window's paper.
    var onLayout: ((NSRect) -> Void)?
    /// The pointer came over the pane, or left it.
    var onPointer: ((Bool) -> Void)?
    private var pointed = false
    var hoverZone: NSRect? { bounds }
    func pointerIs(at p: NSPoint?) { if pointed != (p != nil) { pointed = p != nil; onPointer?(pointed) } }
    var focused = false { didSet { if focused != oldValue { needsDisplay = true } } }
    /// The attached terminal, laid out by frame inside `terminalInsets`.
    weak var terminal: NSView?
    var terminalInsets = NSEdgeInsets() { didSet { needsLayout = true } }

    /// A click beside the terminal's text is meant for the terminal too.
    override func mouseDown(with event: NSEvent) {
        if let terminal, let window, (window.firstResponder as? NSView)?.isDescendant(of: terminal) != true { window.makeFirstResponder(terminal) }
        super.mouseDown(with: event)
    }

    func placeTerminal() {
        guard let terminal else { return }
        let i = terminalInsets
        let f = NSRect(x: i.left, y: i.top, width: max(0, bounds.width - i.left - i.right),
                       height: max(0, bounds.height - i.top - i.bottom))
        if terminal.frame != f { terminal.frame = f }
    }

    override func layout() {
        super.layout()
        placeTerminal()
        onLayout?(bounds)
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    // On screen: layer properties (MSurface), the same hairline the drawn path strokes.
    override var wantsUpdateLayer: Bool { MOverlayPaint.usesLayers(window) }
    override func updateLayer() {
        if Look.paper { return }
        MSurface.paint(self, fill: DT.termBg, border: focused ? DT.line2 : DT.line, borderWidth: DT.Space.hairline, radius: DT.Radius.card)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        Hover.join(self)
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        if Look.paper { return }
        MDraw.shape(bounds, radius: DT.Radius.card, fill: DT.termBg, stroke: focused ? DT.line2 : DT.line)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// MPaneHeader with the session's status, name and folder, its git chips (G1), the account chip and a
/// close-pane button. Shown only with 2+ panes. A click on the strip (not its buttons) focuses the pane.
///
/// Same grouping as the title bar (HeaderBar): git + Ship | account | close, the chips inside the git group
/// 4 apart, the groups 8 apart (the row scale). Every accessory has the row's 24 pt hit height, like the
/// close button: the chips keep their 22 pt pill (MChip.targetHeight).
private final class PaneHeader: NSView {
    var onClose: (() -> Void)?
    var onClick: (() -> Void)?
    let git = GitChips()

    private let strip = MPaneHeader("")
    private let account: MChip = {
        let c = MChip("")
        c.targetHeight = DT.Size.iconButtonInRow
        return c
    }()
    private var accountId: String??
    private var accountShown = false
    private lazy var close = MIconButton("xmark", label: "Close pane (⌥⌘W). The session keeps running.", size: .row) { [weak self] in
        self?.onClose?()
    }

    init() {
        super.init(frame: .zero)
        strip.frame = bounds
        strip.autoresizingMask = [.width, .height]
        addSubview(strip)
        strip.accessories = [close]
        strip.accessorySpacing = DT.Space.s8
        git.targetHeight = DT.Size.iconButtonInRow
        // QA B-4: the name keeps its room; the account chip shrinks to its avatar, then the git chips go.
        strip.hidesOverflow = true
        strip.fitAccessories = { [weak self] room in self?.fit(room) }
        git.onResize = { [weak self] in self?.setAccessories() }
    }

    private var accountName = ""
    private var accountCompact = false

    /// The account chip shows only its avatar when the accessories at full width don't fit `room`.
    private func fit(_ room: CGFloat) {
        var compact = false
        if accountShown {
            let views: [CGFloat] = (git.hasContent ? [git.intrinsicContentSize.width] : [])
                + [MChip.width(text: accountName, avatar: true, target: account.targetHeight), close.intrinsicContentSize.width]
            compact = views.reduce(0, +) + strip.accessorySpacing * CGFloat(views.count - 1) > room
        }
        guard compact != accountCompact else { return }
        accountCompact = compact
        account.text = compact ? "" : accountName
        account.toolTip = compact ? accountName : nil
    }

    /// Git, account, close; rebuilt only when one comes or goes. A git width change just relayouts (the
    /// accessories are right-aligned, so only the title's room changes).
    private func setAccessories() {
        let views: [NSView] = (git.hasContent ? [git] : []) + (accountShown ? [account] : []) + [close]
        if strip.accessories.map(ObjectIdentifier.init) != views.map(ObjectIdentifier.init) { strip.accessories = views }
        else { strip.needsLayout = true; strip.needsDisplay = true }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func update(_ tab: TerminalTab?, focused: Bool) {
        strip.isInactive = !focused
        let title = tab.map { $0.title.isEmpty ? ($0.isClaude ? "Claude" : "zsh") : $0.title } ?? ""
        if strip.title != title { strip.title = title }
        let folder = tab?.folderName
        if strip.subtitle != folder { strip.subtitle = folder }
        let status = tab.map { MStatus($0.state) }
        if strip.status != status { strip.status = status }
        let a = tab.flatMap { $0.isClaude ? $0.account : nil }
        if accountId != .some(a?.id) {
            accountId = .some(a?.id)
            if let a {
                accountName = a.displayName
                account.text = accountCompact ? "" : accountName
                account.lead = .avatar(a)
            }
            accountShown = a != nil
            setAccessories()
        }
        git.show(cwd: tab?.cwd)
    }

    // MPaneHeader doesn't take clicks, so they come up the responder chain to here.
    override func mouseDown(with event: NSEvent) { onClick?() }
}

// MARK: - Divider

/// The gap between two panes. Draws nothing; drag resizes, double-click equalizes.
private final class StageDivider: NSView {
    enum Kind: Equatable { case linear(Int), gridColumn, gridRow }
    let kind: Kind
    let vertical: Bool
    var onDrag: ((Kind, NSPoint) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onBegin: (() -> Void)?
    var onEnd: (() -> Void)?

    init(kind: Kind, vertical: Bool) {
        self.kind = kind
        self.vertical = vertical
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() } else { onBegin?() }
    }

    override func mouseUp(with event: NSEvent) { onEnd?() }

    override func mouseDragged(with event: NSEvent) {
        guard let stage = superview else { return }
        onDrag?(kind, stage.convert(event.locationInWindow, from: nil))
    }
}

// MARK: - Drag a session (R3)

/// The sidebar's session rows are drag sources and the stage is the drop target: a private pasteboard type
/// carrying the tab id, so nothing else (Finder, a text field) can accept the drag.
enum SessionDrag {
    static let type = NSPasteboard.PasteboardType("app.luar.session-tab")

    static func tabID(from pasteboard: NSPasteboard) -> UUID? {
        pasteboard.string(forType: type).flatMap(UUID.init(uuidString:))
    }
}

/// The drop zone while a session is dragged over the stage: a flat accent wash with the 2 pt focus outline,
/// drawn over the panes. Static: no animation, no hit testing.
private final class DropHighlight: NSView {
    var rect: NSRect? { didSet { if rect != oldValue { needsDisplay = true } } }
    var zone = TerminalStage.DropZone.replace { didSet { if zone != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let rect else { return }
        // A drop target is the accent (clay) ring on a clay wash, never the blue focus ring (review r3 P2-6).
        // It sits on the card's edge. A half-zone keeps the card's outer corners and ends 4 short of the
        // middle with square inner corners, so two halves read as a split.
        var r = rect
        let inner = DT.Space.s4
        var corners = MDraw.Corners.all
        switch zone {
        case .replace: break
        case .left: r.size.width -= inner; corners = [.minXMinY, .minXMaxY]
        case .right: r.origin.x += inner; r.size.width -= inner; corners = [.maxXMinY, .maxXMaxY]
        case .top: r.size.height -= inner; corners = [.minXMinY, .maxXMinY]
        case .bottom: r.origin.y += inner; r.size.height -= inner; corners = [.minXMaxY, .maxXMaxY]
        }
        MDraw.ring(r, radius: DT.Radius.card, color: DT.accent, fill: DT.accentWash, corners: corners)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

extension TerminalStage {
    /// R3 debug (`r3 drag|drop <tab> <pane> <zone>`): the same code a real drag runs, at the point inside
    /// the pane's zone that a cursor would choose it from. `drag` shows the highlight and leaves it up
    /// (`r3 end` clears it); `drop` does the drop.
    func debugDrop(tabID: UUID, pane: Int, zone: DropZone, commit: Bool) -> String {
        layoutSubtreeIfNeeded()
        guard panes.indices.contains(pane) else { return "error: no pane \(pane)" }
        let f = panes[pane].view.frame
        let p: NSPoint
        switch zone {
        case .left: p = NSPoint(x: f.minX + f.width * 0.1, y: f.midY)
        case .right: p = NSPoint(x: f.maxX - f.width * 0.1, y: f.midY)
        case .top: p = NSPoint(x: f.midX, y: f.minY + f.height * 0.1)
        case .bottom: p = NSPoint(x: f.midX, y: f.maxY - f.height * 0.1)
        case .replace: p = NSPoint(x: f.midX, y: f.midY)
        }
        guard let t = dropTarget(at: p, tabID: tabID) else { setHighlight(nil); return "no target (nothing would happen)" }
        if !commit {
            if Look.paper { tint(for: tabID, at: p) } else { setHighlight(t) }
            return "highlight pane=\(t.pane) zone=\(t.zone.rawValue) rect=\(Int(t.rect.minX)),\(Int(t.rect.minY)) \(Int(t.rect.width))x\(Int(t.rect.height))"
        }
        setHighlight(nil)
        return drop(tabID: tabID, on: t) ? "dropped zone=\(t.zone.rawValue)" : "refused"
    }

    func debugClearHighlight() { setHighlight(nil) }
}

