import AppKit

// The stage in the new window: one to four panes on one sheet of paper, in columns that stack. How a terminal is attached,
// detached and sized while hidden is the same code as ever (TerminalStage.swift); this file says where the panes stand,
// what is dragged where, and how they glide. What a pane says is PaneKeeper's (PaneKeeper.swift).
//
//   grid        where the panes stand (PaneGrid, PaneRoom.swift). `panes` follows it, in its order.
//   room(ask)   the window asks before every layout; the answer may show only the pane you are in (`solo`)
//   glide       the layout is final at once; layers travel there from where they were

extension TerminalStage {
    // MARK: What the window asks

    /// The prototype's `fitGrid()` and `room()`: may put three columns into two, then says what fits.
    func room(_ ask: RoomAsk) -> StageRoom {
        let was = grid
        grid.fit(three: ask.fitsThree, stack: ask.fitsStack)
        if grid != was { needsLayout = true }
        let r = StageRoom.decide(ask, columns: max(1, grid.columns.count), panes: max(1, grid.panes.count))
        if r.solo != solo { solo = r.solo; soloTurned = true; needsLayout = true }
        let folded = ask.folded || r.tuck
        if folded != sidebarFolded || r.panel != panelBeside { sidebarFolded = folded; panelBeside = r.panel; paper?.refresh() }
        return r
    }
    /// About a grid that isn't there (yet).
    static func room(_ ask: RoomAsk, columns: Int, panes: Int) -> StageRoom { .decide(ask, columns: columns, panes: panes) }

    /// Whether pane `i` is shown at all.
    func onSheet(_ i: Int) -> Bool { !solo || i == focusedIndex }

    /// Each shown pane, in window coordinates.
    func paneFrames() -> [UUID: NSRect] {
        var out: [UUID: NSRect] = [:]
        for (i, p) in panes.enumerated() where onSheet(i) { if let id = p.tabID { out[id] = p.view.convert(p.view.bounds, to: nil) } }
        return out
    }

    func keepGrid() -> StageGrid { StageGrid(grid: grid, focused: focusedTabID) }
    /// Puts panes back; the ones whose session is gone are left out. The window then selects `focusedTabID`.
    func putGrid(_ g: StageGrid) {
        var next = g.grid
        if let tabs = lastTabs { next.remove(Set(next.panes.filter { tabs.tab($0) == nil })) }
        grid = next
        syncPanes(focus: g.focused)
    }
    func clear() { grid = PaneGrid(); syncPanes(focus: nil) }

    func beginLiveResize() { panes.forEach { $0.shownCore?.beginLiveResize() } }
    func endLiveResize() { panes.forEach { $0.shownCore?.endLiveResize() } }

    // MARK: Following the tabs

    /// Sessions that closed leave their pane; the selected one is in focus, in its own pane or in place of the one you were in.
    func follow(_ tabs: TabsModel, _ ids: Set<UUID>) {
        var focus = focusedTabID
        let at = focusedIndex
        grid.remove(Set(grid.panes.filter { !ids.contains($0) }))
        if let sel = tabs.selectedID {
            if grid.place(of: sel) == nil {
                if let f = focus, grid.place(of: f) != nil { grid.put(sel, inPlaceOf: f) }
                else if grid.panes.isEmpty { grid = PaneGrid([[sel]]) }
                else { grid.put(sel, inPlaceOf: grid.panes[min(at, grid.panes.count - 1)]) }
            }
            focus = sel
        } else {
            // A page is on the sheet, or nothing is open.
            grid = PaneGrid()
            focus = nil
        }
        syncPanes(focus: focus)
    }

    /// Brings `panes` in line with the grid. A session that stays keeps its pane, wherever it goes; one that takes another's
    /// place takes over its pane too, so its header changes instead of appearing.
    func syncPanes(focus: UUID?) {
        let ids = grid.panes
        if panes.map(\.tabID) != (ids.isEmpty ? [nil] : ids.map { $0 }) {
            var next: [StagePane?] = ids.map { id in panes.first { $0.tabID == id } }
            var spare = panes.filter { p in !next.contains { $0 === p } }
            if ids.isEmpty { next = [nil] }
            for i in next.indices where next[i] == nil {
                if spare.isEmpty { addPaneView(at: panes.count, tabID: nil); spare = [panes.last!] }
                let p = spare.removeFirst()
                p.tabID = ids.indices.contains(i) ? ids[i] : nil
                next[i] = p
            }
            for p in spare { p.detach(); p.chrome.leave(); p.view.removeFromSuperview() }
            panes = next.compactMap { $0 }
            updateClickMonitor()
            needsLayout = true
        }
        focusedIndex = focus.flatMap { f in panes.firstIndex { $0.tabID == f } } ?? min(focusedIndex, panes.count - 1)
    }

    // MARK: Changing the grid

    private var ask: RoomAsk? { roomAsk?() }
    private var fitsThree: Bool { ask?.fitsThree ?? (bounds.width <= 0 || bounds.width >= RoomAsk.need(3)) }
    private var fitsStack: Bool { ask?.fitsStack ?? (bounds.height <= 0 || bounds.height >= RoomAsk.short * 3) }

    /// Puts a session beside another (the one you are in when nil), and the focus on it. The window then selects it and
    /// hears `gridChanged()`. With four panes it takes the other's place.
    func split(with id: UUID, side: PaneGrid.Side, of next: UUID? = nil) {
        guard let next = next ?? focusedTabID, next != id else {
            if grid.panes.isEmpty { grid = PaneGrid([[id]]); syncPanes(focus: id) }
            return
        }
        if !canSplit, grid.place(of: id) == nil { replace(next, with: id); return }
        onGridWillChange?()
        grid = grid.placing(id, side, of: next, three: fitsThree, stack: fitsStack)
        syncPanes(focus: id)
    }
    func replace(_ old: UUID, with id: UUID) {
        onGridWillChange?()
        grid.put(id, inPlaceOf: old)
        syncPanes(focus: id)
    }

    /// The pane goes, its session keeps running. Returns the session that gets the focus.
    func takeOut(at i: Int) -> UUID? {
        onGridWillChange?()
        let gone = panes[i].tabID, next = i == focusedIndex ? panes[i + 1 < panes.count ? i + 1 : i - 1].tabID : focusedTabID
        if let gone { grid.remove([gone]) }
        syncPanes(focus: next)
        return focusedTabID
    }

    /// Equalize would change nothing.
    var isEven: Bool { var g = grid; g.equalize(); return g == grid }

    func equalizePaper() {
        let from = paneFrames(), was = grid
        grid.equalize()
        guard grid != was else { return }
        SwiftTermCore.holdResizes(true)
        layoutPaper()
        glide(from: from, over: DT.Motion.panel)
        let work = { SwiftTermCore.holdResizes(false) }
        if MMotion.canAnimate(self), !MMotion.reduceMotion { DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.panel) { MainActor.assumeIsolated(work) } } else { work() }
    }

    /// Renames in the pane's own header.
    func beginRename(_ id: UUID) { panes.first { $0.tabID == id }?.chrome.head.beginRename() }

    // MARK: Layout

    /// The panes' frames, in stage coordinates. One that isn't shown keeps the frame it had.
    private func paperFrames() -> [NSRect] {
        if grid.panes.isEmpty { return [bounds] }
        if solo { return panes.enumerated().map { onSheet($0.offset) ? bounds : $0.element.view.frame } }
        return grid.frames(in: bounds)
    }

    /// Frames only: also before a terminal goes in, so that its first frame has its final size.
    @discardableResult func placePanes() -> Bool {
        var moved = false
        for (i, (p, f)) in zip(panes, paperFrames()).enumerated() {
            if p.view.isHidden == onSheet(i) { p.view.isHidden = !onSheet(i) }
            if p.view.frame != f { p.view.frame = f; moved = true }
        }
        return moved
    }

    func layoutPaper() {
        let moved = placePanes()
        let lines = solo ? [] : grid.dividers(in: bounds)
        if paperDividers.count != lines.count {
            paperDividers.forEach { $0.removeFromSuperview() }
            paperDividers = lines.map { _ in
                let d = PaneDivider()
                d.edge.onBegin = { [weak self] in self?.beginLiveResize() }
                d.edge.onEnd = { [weak self] in self?.endLiveResize() }
                d.edge.onReset = { [weak self] in self?.equalize() }
                d.edge.onDrag = { [weak self, weak d] _, _ in
                    guard let self, let d, let at = d.at, let w = self.window else { return }
                    let p = self.convert(w.currentEvent?.locationInWindow ?? AppPointer.location(in: w), from: nil), was = self.grid
                    self.grid.drag(at.column, at.index, to: p, in: self.bounds)
                    // it stood still though the pointer went on: only the other way is left
                    if self.grid == was, d.last != nil {
                        let on = d.edge.way == .sideways ? p.x - d.frame.midX : p.y - d.frame.midY
                        if abs(on) > 2 { d.edge.room = on > 0 ? .less : .more }
                    } else { d.edge.room = .both }
                    d.last = p
                    self.needsLayout = true
                    self.layoutSubtreeIfNeeded()
                }
                addSubview(d)
                return d
            }
        }
        for (d, l) in zip(paperDividers, lines) { d.place(l) }
        paper?.place()
        if moved, lastTabs != nil { scheduleHiddenSizing() }
        if soloTurned {
            soloTurned = false
            // The others came back, or went: only what is shown is attached.
            if let tabs = lastTabs, panes.contains(where: { $0.shownTabID != nil }) { reconcile(tabs: tabs, attached: true, announce: false); paper?.refresh() }
        }
    }

    // MARK: Gliding

    /// The layout is final: layers come from `old` (window coordinates) to where they are now. The offsets add up, so a
    /// change of mind halfway is just another call. The caller holds the terminals' grid meanwhile.
    func glide(from old: [UUID: NSRect], over duration: TimeInterval) {
        guard MMotion.canAnimate(self), !MMotion.reduceMotion else { return }
        glides += 1
        let key = "luar.pane\(glides)", now = paneFrames()
        for p in panes {
            guard let id = p.tabID, let to = now[id], let l = p.view.layer else { continue }
            guard let from = old[id] else { MMotion.appear(p.view, duration: duration); continue }
            guard from != to else { continue }
            func add(_ path: String, _ by: CGFloat) {
                if abs(by) >= 0.5 { MMotion.run(l, path, from: Double(by), to: 0, duration: duration, curve: DT.Motion.standard, additive: true, key: key + path) }
            }
            // Window coordinates go up, the stage's down. The pane's own layer clips what it doesn't show yet.
            let dw = from.width - to.width, dh = from.height - to.height
            add("position.x", from.minX - to.minX + l.anchorPoint.x * dw)
            add("position.y", to.maxY - from.maxY + l.anchorPoint.y * dh)
            add("bounds.size.width", dw)
            add("bounds.size.height", dh)
            p.view.clipsToBounds = true
            // The terminal keeps its grid and its width until the end: what gets narrower is covered by the edge that moves,
            // never cut in the middle of a word by the width it will have.
            p.shownCore?.view.clipsToBounds = dw <= 0.5 && dh <= 0.5
            p.chrome.glide(dw, dh, dx: from.minX - to.minX, over: duration, key: key)
        }
        for d in paperDividers { MMotion.appear(d, duration: duration) }
        let run = glides
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.02) { [weak self] in
            MainActor.assumeIsolated { if let self, self.glides == run { self.glided() } }
        }
    }
    /// Nothing moves any more: the terminals have their size.
    func glided() { for p in panes { p.view.clipsToBounds = false; p.shownCore?.view.clipsToBounds = true } }

    // MARK: Dragging a session onto the sheet

    struct PaperTarget { var target: DropTarget; var label: String; var grid: PaneGrid }

    /// Where dropping it at `p` would put it, asked of the same rules that will place it: the rectangle is the one it gets,
    /// after everything that must has stepped aside.
    func paperTarget(at p: NSPoint, tabID id: UUID) -> PaperTarget? {
        guard bounds.contains(p) else { return nil }
        guard !grid.panes.isEmpty else {
            return PaperTarget(target: DropTarget(pane: 0, zone: .replace, rect: bounds), label: "Open here", grid: PaneGrid([[id]]))
        }
        let i = panes.indices.first { onSheet($0) && panes[$0].view.frame.contains(p) } ?? focusedIndex
        guard let next = panes[i].tabID, next != id else { return nil }
        let f = panes[i].view.frame
        if !canSplit, grid.place(of: id) == nil {
            var g = grid
            g.put(id, inPlaceOf: next)
            let name = panes[i].chrome.head.facts.title
            return PaperTarget(target: DropTarget(pane: i, zone: .replace, rect: f), label: "Replace “\(name.count > 24 ? name.prefix(23).trimmingCharacters(in: .whitespaces) + "…" : name)”", grid: g)
        }
        let u = (p.x - f.minX) / max(1, f.width), v = (p.y - f.minY) / max(1, f.height)
        let near: [(CGFloat, DropZone, PaneGrid.Side, String)] = [(u, .left, .left, "Split left"), (1 - u, .right, .right, "Split right"), (v * 0.8, .top, .above, "Split up"), ((1 - v) * 0.8, .bottom, .below, "Split down")]
        let side = near.min { $0.0 < $1.0 }!
        var g = grid.placing(id, side.2, of: next, three: fitsThree, stack: fitsStack)
        g.fit(three: fitsThree, stack: fitsStack)
        guard let n = g.panes.firstIndex(of: id) else { return nil }
        var rect = g.frames(in: bounds)[n]
        if var a = ask, let content = window?.contentView {
            a.panelAsked = false; a.sideAsked = false
            let mine = convert(bounds, to: nil), top = content.bounds.height - mine.maxY
            rect = g.frames(in: Self.room(a, columns: g.columns.count, panes: g.panes.count).sheet(a))[n].offsetBy(dx: -mine.minX, dy: -top)
            // What the sidebar gives up is still under it.
            if rect.minX < 0 { rect.size.width += rect.minX; rect.origin.x = 0 }
        }
        return PaperTarget(target: DropTarget(pane: i, zone: side.1, rect: rect), label: side.3, grid: g)
    }

    func paperDrag(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let id = SessionDrag.tabID(from: sender.draggingPasteboard), lastTabs?.tab(id) != nil else { return [] }
        return tint(for: id, at: convert(sender.draggingLocation, from: nil)) ? .move : []
    }
    @discardableResult func tint(for id: UUID, at p: NSPoint) -> Bool {
        guard let t = paperTarget(at: p, tabID: id), let host = window?.contentView else { dropTint?.leave(); dropTint = nil; return false }
        let tint = dropTint ?? PaneDropTint()
        if tint.superview !== host { tint.frame = host.bounds; host.addSubview(tint) }
        dropTint = tint
        tint.show(convert(t.target.rect, to: tint), t.label)
        return true
    }

    func paperDrop(tabID id: UUID, on t: DropTarget) -> Bool {
        guard panes.indices.contains(t.pane) else { return false }
        if grid.panes.isEmpty { grid = PaneGrid([[id]]); syncPanes(focus: id) }
        else {
            guard let next = panes[t.pane].tabID, next != id else { return false }
            switch t.zone {
            case .replace: replace(next, with: id)
            case .left: split(with: id, side: .left, of: next)
            case .right: split(with: id, side: .right, of: next)
            case .top: split(with: id, side: .above, of: next)
            case .bottom: split(with: id, side: .below, of: next)
            }
        }
        onFocusTab?(id)
        if let tabs = lastTabs, tabs.selectedID == id { tabs.refresh() }
        onGridChange?()
        return true
    }
}

// MARK: - Between two panes

/// A hairline, and the edge over it that is dragged (ResizeEdge). A double click makes everything equal.
@MainActor final class PaneDivider: NSView {
    private(set) var at: (column: Int?, index: Int)?
    let edge = ResizeEdge("Between two panes")
    fileprivate var last: NSPoint?
    private var flat: Bool { at?.column != nil }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(edge)
    }
    required init?(coder: NSCoder) { fatalError() }
    func place(_ d: PaneGrid.Divider) {
        at = (d.column, d.index)
        edge.way = flat ? .upDown : .sideways
        let r = ResizeEdge.reach, f = d.column == nil ? d.rect.insetBy(dx: -r, dy: 0) : d.rect.insetBy(dx: 0, dy: -r)
        if frame != f { frame = f; edge.frame = bounds; needsDisplay = true; window?.invalidateCursorRects(for: edge) }
    }
    override var isFlipped: Bool { true }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        DT.rule.setFill()
        (flat ? NSRect(x: 0, y: ResizeEdge.reach, width: bounds.width, height: 1) : NSRect(x: ResizeEdge.reach, y: 0, width: 1, height: bounds.height)).fill()
    }
}

// MARK: - The drop tint

/// The place a dragged session will get, with a word for it. It lies over the whole window, because that place may reach
/// under the side panel that will have stepped aside.
@MainActor final class PaneDropTint: NSView {
    // layers without a drawing, so that they can go from one size to the next
    private let ground = MLayerView(fill: DT.dropTint, border: DT.ink, radius: DT.Radius.card)
    private let slip = MPaper(lift: .sheet, radius: DT.Radius.pill(DT.Size.row + 2)), word = MWords("", font: DT.font(.body, .semibold))
    private var fresh = true
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    init() {
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        ground.borderWidth = 1.5
        addSubview(ground)
        addSubview(slip)
        slip.addSubview(word)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ r: NSRect, _ label: String) {
        let f = r.insetBy(dx: DT.Space.s6, dy: DT.Space.s6)
        if word.text != label { if !fresh { MMotion.crossfade(word, duration: DT.Motion.fast) }; word.text = label }
        let w = word.intrinsicContentSize, z = NSSize(width: w.width + DT.Space.s24, height: w.height + DT.Space.s12)
        let at = NSRect(x: (f.midX - z.width / 2).rounded(), y: (f.midY - z.height / 2).rounded(), width: z.width, height: z.height)
        word.frame = NSRect(x: DT.Space.s12, y: DT.Space.s6, width: w.width, height: w.height)
        guard !fresh else { fresh = false; ground.frame = f; slip.frame = at; MMotion.appear(self, duration: DT.Motion.quick); return }
        guard ground.frame != f else { return }
        let was = slip.layer?.presentation().map { NSPoint(x: slip.frame.minX + $0.position.x - (slip.layer?.position.x ?? 0), y: slip.frame.minY + $0.position.y - (slip.layer?.position.y ?? 0)) } ?? slip.frame.origin
        MMotion.slide(ground, to: f, duration: DT.Motion.move)
        slip.frame = at
        MMotion.arriveFrom(slip, dx: was.x - at.minX, dy: was.y - at.minY, duration: DT.Motion.move)
    }
    func leave() { MMotion.disappear(self) { [weak self] in self?.removeFromSuperview() } }
}
