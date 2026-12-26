import AppKit

// Everything in the window, placed: its ground (docs/redesign/HANDOVER.md, "The window"; `.mw-stage`, `layout` in the prototype): the desk,
// the sidebar on it, one sheet of paper with the work and one with the side panel.
//
// The sidebar keeps its full width always; folded, the sheet lies over all of it but the rail. So folding moves one
// edge and nothing is laid out along the way.
//
// Everything is placed with frames, in one go, at its final size. Then layers glide there from where they were
// (`PaperBack.glide`, `TerminalStage.glide`), added to whatever still moves, so a fold can be turned round halfway.
// Terminals keep their grid until the last glide has ended and then change size once.
//
// Nothing here clips and nothing blurs: a terminal draws straight onto the sheet, and the sheet's shadow is a layer
// behind it.

@MainActor
final class SheetFrame: NSView {
    /// How everything stands. Changed by the window, then `update`.
    struct State: Equatable {
        /// The person's own fold.
        var folded = false
        var sideAsked = false
        /// 0: by the window's width.
        var sideWidth: CGFloat = 0
        var panelWanted = true
        var panelAsked = false
        /// 0: by the window's width.
        var panelWidth: CGFloat = 0
        var wide = false
        /// A page is on the sheet, or no session is.
        var isPage = false
        var isShell = false
        var wantsYou = false
    }
    var state = State()

    let sidebar: NSView
    let stage: TerminalStage
    let panel: NSView
    /// Fills the sheet instead of the panes.
    private(set) var page: NSView?

    let work = MPaper(lift: .sheet, fill: .sheet), panelPaper = MPaper(lift: .sheet, fill: .sheet)
    private var backdrop: BackdropView?
    /// Everything on the sheet. While something glides it is cut at the sheet's moving edge; at rest it clips nothing.
    let inside = SheetInside()
    let sideEdge = ResizeEdge("Sidebar width"), panelEdge = ResizeEdge("Side panel width")
    /// The way back to the sidebar, wherever no pane's header has it: on every page, and on an empty sheet.
    private let unfold = MIconButton("sidebar", label: "Unfold sidebar") { Commands.run(.sidebar) }
    var onCorner: ((Bool) -> Void)?
    private var cornered = false
    private(set) var room = StageRoom()
    /// What `onRoom` last heard: `state` changes before `update` looks at it.
    private var toldFolded = false, toldPage = false
    /// The size the window had the last time everything was placed.
    private var placed = NSSize.zero
    private var runs = 0
    private var ending: DispatchWorkItem?
    /// When the last of what glides stands.
    private var until: CFTimeInterval = 0
    /// How long the movement takes that is being set up.
    private var over = DT.Motion.panel

    /// What fits changed (the sidebar folded or unfolded, the panel came or went), before anything is placed.
    var onRoom: ((_ was: StageRoom, _ now: StageRoom) -> Void)?
    /// A person dragged an edge, or put it back with a double click (0).
    var onSideWidth: ((CGFloat) -> Void)?
    var onPanelWidth: ((CGFloat) -> Void)?
    /// Nothing moves any more.
    var onSettled: (() -> Void)?
    /// The window crossed 1080.
    var onSmall: ((Bool) -> Void)?
    private var wasSmall: Bool?

    init(sidebar: NSView, stage: TerminalStage, panel: NSView) {
        self.sidebar = sidebar
        self.stage = stage
        self.panel = panel
        super.init(frame: NSRect(x: 0, y: 0, width: 1280, height: 820))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        for v in [sidebar, work, panelPaper, sideEdge, panelEdge] { addSubview(v) }
        for v in [sidebar, stage, panel] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = true; v.autoresizingMask = [] }
        inside.autoresizingMask = [.width, .height]
        work.addSubview(inside)
        inside.addSubview(stage)
        unfold.toolTip = Commands.key(.sidebar).map { "Unfold sidebar (\($0))" }
        unfold.isHidden = true
        inside.addSubview(unfold)
        panelPaper.addSubview(panel)
        panelPaper.isHidden = true
        panelEdge.isHidden = true
        setUpEdges()
        registerForDraggedTypes([SessionDrag.type])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { MOverlayPaint.usesLayers(window) }
    override func updateLayer() { layer?.backgroundColor = MOverlayPaint.cg(DT.desk, for: self) }
    override func draw(_ dirtyRect: NSRect) { DT.desk.setFill(); bounds.fill() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    // MARK: The desk's painting

    /// Settings › Appearance › Backdrop: a painting under everything, or none.
    func setBackdrop(_ name: String?) {
        guard name != backdrop?.name else { return }
        if SideInk.painted != (name != nil) { SideInk.painted = name != nil; (sidebar as? SideColumn)?.restyle() }
        guard let name else { backdrop?.removeFromSuperview(); backdrop = nil; return }
        if let backdrop { backdrop.name = name; return }
        let b = BackdropView(name)
        b.frame = bounds
        b.autoresizingMask = [.width, .height]
        addSubview(b, positioned: .below, relativeTo: sidebar)
        backdrop = b
        MMotion.appear(b, duration: DT.Motion.slow)
    }

    // MARK: What fits

    var isSmall: Bool { bounds.width < RoomAsk.smallWindow }
    var sideWidth: CGFloat { state.sideWidth > 0 ? state.sideWidth : isSmall ? RoomAsk.sideMin : 284 }
    private var panelWidth: CGFloat { state.panelWidth > 0 ? state.panelWidth : bounds.width >= 1600 ? 560 : bounds.width >= 1360 ? 518 : RoomAsk.panelLeast }

    var ask: RoomAsk {
        RoomAsk(window: bounds.size, folded: state.folded, sideAsked: state.sideAsked, sideWidth: sideWidth, panelWanted: (state.panelWanted || state.panelAsked) && !state.isPage,
                panelAsked: state.panelAsked, panelWidth: panelWidth, isShell: state.isShell, wantsYou: state.wantsYou)
    }
    /// On its rail, by hand or for lack of room.
    var isFolded: Bool { state.folded || room.tuck }

    // MARK: Placing

    /// Works out what fits and puts everything there. `glides`: from where it is on screen now.
    func update(glides: Bool) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        // turned round on the way: all of it goes on from this one moment
        if ending != nil { MMotion.begin = CACurrentMediaTime() }
        defer { MMotion.begin = 0; over = DT.Motion.panel }
        let may = MMotion.canAnimate(self) && !MMotion.reduceMotion && placed.width > 0, stood = may ? shot() : nil
        let next = state.isPage ? pageRoom() : stage.room(ask), was = room
        // While the window is dragged everything simply follows; only what has to come or go for it does so with a movement.
        let turns = next.panel != was.panel || next.tuck != was.tuck || next.solo != was.solo
        let before = placed == bounds.size ? (glides ? stood : nil) : (turns ? stood : nil)
        // Held before anything gets its new frame: terminals change size once, when the last glide ends.
        let moves = before != nil
        if moves { SwiftTermCore.holdResizes(true) }
        room = next
        // The sidebar folds or unfolds: everything that goes along with it takes the same time.
        let folds = toldFolded != isFolded
        if folds {
            over = DT.Motion.fold
            StageCorner.trip = before == nil ? nil : (sidebar as? SideColumn).map { ($0.top.toCorner, isFolded) }
        }
        defer { StageCorner.trip = nil }
        var glided = false
        MMotion.softly(folds) {
            if was != next || folds || toldPage != state.isPage { toldFolded = isFolded; toldPage = state.isPage; onRoom?(was, next) }
            place()
            glided = before.map { glide(from: $0) } ?? false
        }
        defer { pageStood = page }
        guard glided else {
            guard ending == nil else { return }
            if moves { SwiftTermCore.holdResizes(false) }
            settle()
            return
        }
        endLater()
    }
    private func endLater() {
        ending?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if let self { self.finish() } else { SwiftTermCore.holdResizes(false) } } }
        // (what began before this and takes longer is seen to its end)
        let now = CACurrentMediaTime()
        until = max(ending == nil ? 0 : until, now + over)
        ending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + until - now, execute: work)
    }

    /// Ends what still glides, now (the window closes; a picture is taken).
    func finish() {
        ending?.cancel(); ending = nil
        SwiftTermCore.holdResizes(false)
        settle()
    }

    /// A page has no panes: the sheet has the whole width.
    private func pageRoom() -> StageRoom { StageRoom(panelWidth: panelWidth) }

    private var sheet: NSRect { state.isPage ? NSRect(x: bounds.width - RoomAsk.gap - ask.inner(folded: state.folded), y: RoomAsk.gap, width: max(0, ask.inner(folded: state.folded)), height: max(0, ask.height)) : room.sheet(ask) }
    private var panelShows: Bool { room.panel && !state.isPage }
    /// The panel stands where the panes are: it was told to fill the window, or there is no room for both.
    var isWide: Bool { (state.wide || room.covers) && panelShows }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        placed = bounds.size
        let side = NSRect(x: 0, y: 0, width: sideWidth, height: bounds.height)
        if sidebar.frame != side { sidebar.frame = side }
        var sheet = self.sheet
        if panelShows, !isWide { sheet.size.width -= panelGives }
        if work.frame != sheet { work.frame = sheet }
        if inside.frame != work.bounds { inside.frame = work.bounds }
        for v in [stage, page].compactMap({ $0 }) where v.frame != work.bounds { v.frame = work.bounds }
        let right = bounds.width - RoomAsk.gap
        // away, it stands just outside the window, so that it can slide out and in
        let p = panelShows ? (isWide ? NSRect(x: sheet.minX, y: sheet.minY, width: right - sheet.minX, height: sheet.height)
                                     : NSRect(x: right - room.panelWidth - panelGives, y: sheet.minY, width: room.panelWidth + panelGives, height: sheet.height))
                           : NSRect(x: right + RoomAsk.gap * 2, y: sheet.minY, width: panelPaper.frame.width > 1 && !panelPaper.isHidden ? panelPaper.frame.width : room.panelWidth, height: sheet.height)
        if panelShows { panelPaper.isHidden = false }
        // On its way out it stays, for AppKit, where it was seen: a view outside the window loses what it had drawn, and the
        // panel left empty. What is on screen goes by `panelAt`, held away by `away`.
        let leaves = !panelShows && !panelPaper.isHidden && panelPaper.frame.width > 1 && MMotion.canAnimate(self) && !MMotion.reduceMotion
        let stays = leaves ? NSRect(x: panelPaper.frame.minX, y: p.minY, width: p.width, height: p.height) : p
        if panelPaper.frame != stays { panelPaper.frame = stays }
        panelAt = p
        hold(away: p.minX - stays.minX)
        if panel.frame != panelPaper.bounds { panel.frame = panelPaper.bounds }
        // covered all over, a terminal has nothing to draw for
        if !isWide, stage.isHidden != (page != nil) { stage.isHidden = page != nil }
        layoutSubtreeIfNeeded()
        unfold.frame = StageCorner.rect
        let corner = isFolded && state.isPage
        if cornered != corner {
            cornered = corner
            // (going from a page to a session, the header has its own at the same place)
            if StageCorner.trip != nil { unfold.isHidden = false } else { MMotion.show(unfold, corner, animated: MMotion.canAnimate(self) && corner) }
            onCorner?(corner)
        }
        placeEdges()
    }

    /// Where the panel is for everything that moves with it.
    private var panelAt = NSRect.zero
    private var away: CGFloat = 0
    private func hold(away d: CGFloat) {
        guard d != away, let l = panelPaper.layer else { return }
        away = d
        guard d != 0 else { l.removeAnimation(forKey: "luar.away"); return }
        MMotion.run(l, "position.x", from: Double(d), to: Double(d), duration: over, additive: true, hold: true, key: "luar.away")
    }

    /// What only holds once nothing moves any more.
    private func settle() {
        if panelPaper.isHidden == panelShows { panelPaper.isHidden = !panelShows }
        if !panelShows, panelPaper.frame != panelAt { panelPaper.frame = panelAt }
        hold(away: 0)
        let hidden = page != nil || isWide
        if stage.isHidden != hidden { stage.isHidden = hidden }
        inside.clipsToBounds = false
        stage.glided()
        // (the terminals' new width is a turn of its own: 10 ms with the rest of this)
        if isFolded, pulls { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if let self, self.isFolded { self.pulls = false } } } }
        for e in [sideEdge, panelEdge] { e.look() }
        onSettled?()
    }

    // MARK: Gliding

    private struct Shot { let work, panel: NSRect; let panelThere: Bool; let panes: [UUID: NSRect]; let page: NSView? }
    private func shot() -> Shot { Shot(work: work.frame, panel: panelAt, panelThere: !panelPaper.isHidden, panes: stage.paneFrames(), page: pageStood) }
    /// The page that was there before this change; one that has just come is in its place already.
    private var pageStood: NSView?

    /// false: nothing moved.
    private func glide(from old: Shot) -> Bool {
        let time = over
        var any = false
        runs += 1
        let key = "luar.glide\(runs)"
        if old.work != work.frame {
            any = true
            // the sheet's own layer stays where it is: its back and the panes come along by themselves
            work.back.glide(from: old.work.offsetBy(dx: -work.frame.minX, dy: -work.frame.minY), over: time, key: key)
            inside.glide(from: old.work, to: work.frame, over: time, key: key)
            if let page, page === old.page { (page as? GlidesOnSheet)?.glide(from: old.work, to: work.frame, over: time, key: key) }
            // (what lies on the sheet keeps its place in the window while the edge moves over it)
            if !unfold.isHidden { StageCorner.travel(unfold, riding: 0, sheet: old.work.minX - work.frame.minX, over: time, key: key) { [weak self] in if let self { self.unfold.isHidden = !self.cornered } } }
        }
        let panes = stage.paneFrames()
        if page == nil, panes != old.panes { any = true; stage.glide(from: old.panes, over: time) }
        var was = old.panel
        if !old.panelThere { was = NSRect(x: bounds.width + RoomAsk.gap, y: panelAt.minY, width: panelAt.width, height: panelAt.height) }
        if was != panelAt, panelShows || old.panelThere {
            any = true
            panelPaper.isHidden = false
            let dx = was.minX - panelAt.minX
            if let l = panelPaper.layer { MMotion.run(l, "position.x", from: Double(dx), to: 0, duration: time, additive: true, key: key) }
            // moved with its left edge, only the width is left to follow
            if was.width != panelAt.width {
                panelPaper.back.glide(from: NSRect(x: 0, y: 0, width: was.width, height: was.height), over: time, key: key)
                (panel as? GlidesOnSheet)?.glide(from: was, to: panelAt, over: time, key: key)
            }
        }
        return any
    }

    override func setFrameSize(_ s: NSSize) {
        let new = s != frame.size
        super.setFrameSize(s)
        guard new else { return }
        if s.width > 0, wasSmall != isSmall { let first = wasSmall == nil; wasSmall = isSmall; if !first || isSmall { onSmall?(isSmall) } }
        update(glides: false)
    }

    // MARK: A page on the sheet

    private var isPlaced: Bool { placed.width > 0 }

    func setPage(_ view: NSView?) {
        guard view !== page else { return }
        // Page to page, the old one goes out while the new one comes; under a session there is nothing to see it by.
        if let page { if view != nil, isPlaced { MMotion.fadeAway(page, duration: DT.Motion.fast) } else { page.removeFromSuperview() } }
        page = view
        guard let view else { pageStood = nil; return }
        view.translatesAutoresizingMaskIntoConstraints = true
        view.autoresizingMask = []
        view.wantsLayer = true
        view.layer?.removeAnimation(forKey: "luar.opacity")
        view.frame = work.bounds
        view.isHidden = false
        inside.addSubview(view, positioned: .below, relativeTo: unfold)
        if isPlaced { MMotion.appear(view, duration: DT.Motion.slide) }
        onCorner?(cornered)
    }

    // MARK: A session dropped on a page

    /// The panes take what is dropped on them themselves; with a page on the sheet they aren't there.
    var onOpenHere: ((UUID) -> Void)?
    private var tint: PaneDropTint?

    private func overPage(_ info: NSDraggingInfo) -> UUID? {
        guard page != nil, work.frame.contains(convert(info.draggingLocation, from: nil)) else { return nil }
        return SessionDrag.tabID(from: info.draggingPasteboard)
    }
    private func aim(_ info: NSDraggingInfo) -> NSDragOperation {
        guard overPage(info) != nil else { tint?.leave(); tint = nil; return [] }
        if tint == nil {
            let t = PaneDropTint()
            t.frame = bounds
            addSubview(t, positioned: .above, relativeTo: nil)
            tint = t
        }
        tint?.show(work.frame, "Open here")
        return .move
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { aim(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { aim(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { tint?.leave(); tint = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { tint?.leave(); tint = nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let id = overPage(sender) else { return false }
        onOpenHere?(id)
        return true
    }

    // MARK: Edges you can drag

    /// What the edge had when it was taken hold of.
    private var held: CGFloat = 0
    /// The person pulled the sidebar shut by its edge (or open again, with the button still down).
    var onPullShut: ((Bool) -> Void)?
    /// Pulled further in than this, halfway from the least width to the rail, the sidebar folds; back out, a little later.
    static let shuts = (RoomAsk.sideMin + RoomAsk.rail) / 2, opens = shuts + 24
    /// What `state.sideWidth` was then: it opens at that width again.
    private var kept: CGFloat = 0
    /// Terminals wait for the end of the drag. Once it is shut there is nothing left to drag, and they take their width when
    /// the sheet has arrived.
    private var pulls = false {
        didSet { if pulls != oldValue { pulls ? stage.beginLiveResize() : stage.endLiveResize() } }
    }

    private func setUpEdges() {
        // the grip stands in the gutter, not on the paper
        sideEdge.gripOffset = -RoomAsk.gap / 2
        sideEdge.onBegin = { [weak self] in if let self { self.held = self.sideWidth; self.kept = self.state.sideWidth; self.pulls = true } }
        sideEdge.onDrag = { [weak self] dx, _ in
            guard let self else { return }
            let want = self.held + dx, least = RoomAsk.sideMin, most = self.sideMost
            if self.isFolded {
                self.sideEdge.room = .more
                guard want > Self.opens else { return }
                self.pulls = true
                self.state.sideWidth = ResizeEdge.soft(want, least, most).rounded()
                self.onPullShut?(false)
                return
            }
            if want < Self.shuts, self.onPullShut != nil {
                self.state.sideWidth = self.kept
                self.sideEdge.room = .more
                self.onPullShut?(true)
                return
            }
            self.state.sideWidth = ResizeEdge.soft(want, least, most).rounded()
            self.sideEdge.room = want >= most ? .less : want <= least ? .more : .both
            self.update(glides: false)
        }
        sideEdge.onEnd = { [weak self] in
            guard let self else { return }
            guard !self.isFolded else {
                // (let go before the sheet has arrived: `settle` does it)
                if self.ending == nil { self.pulls = false }
                self.placeEdges()
                return
            }
            let w = min(self.sideMost, max(RoomAsk.sideMin, self.state.sideWidth)).rounded(), back = w != self.state.sideWidth
            self.state.sideWidth = w
            // back in place first, then the terminals take their size: one reflow, not two
            if back { self.update(glides: true) }
            self.pulls = false
            self.onSideWidth?(w)
        }
        sideEdge.onReset = { [weak self] in self?.state.sideWidth = 0; self?.update(glides: true); self?.onSideWidth?(0) }

        panelEdge.onBegin = { [weak self] in if let self { self.held = self.room.panelWidth; self.stage.beginLiveResize() } }
        panelEdge.onDrag = { [weak self] dx, _ in
            guard let self else { return }
            let want = self.held - dx, least = RoomAsk.panelLeast, most = self.panelMost
            self.panelGives = ResizeEdge.soft(want, least, most) - min(most, max(least, want))
            self.state.panelWidth = max(least, min(most, want))
            self.panelEdge.room = want >= most ? .more : want <= least ? .less : .both
            self.update(glides: false)
        }
        panelEdge.onEnd = { [weak self] in
            guard let self else { return }
            let back = self.panelGives != 0
            if back { let was = self.shot(); self.panelGives = 0; self.state.panelWidth = self.state.panelWidth.rounded(); self.settleBack(from: was) }
            self.stage.endLiveResize()
            self.onPanelWidth?(self.state.panelWidth)
        }
        panelEdge.onReset = { [weak self] in self?.state.panelWidth = 0; self?.update(glides: true); self?.onPanelWidth?(0) }
    }
    private var sideMost: CGFloat { RoomAsk.sideMax }
    /// It stops where the panes would get narrower than they may be.
    private var panelMost: CGFloat {
        let columns = room.solo ? 1 : max(1, stage.grid.columns.count)
        return max(RoomAsk.panelLeast, ask.inner(folded: isFolded) - RoomAsk.gap - RoomAsk.need(columns))
    }
    /// How far the panel's edge is pulled past its end.
    private var panelGives: CGFloat = 0
    private func settleBack(from was: Shot) {
        SwiftTermCore.holdResizes(true)
        place()
        guard MMotion.canAnimate(self), !MMotion.reduceMotion, glide(from: was) else { SwiftTermCore.holdResizes(false); settle(); return }
        endLater()
    }

    private func placeEdges() {
        let r = ResizeEdge.reach
        // taken hold of it stays, unseen: the hand may pull the sidebar out again
        sideEdge.isHidden = isFolded && !sideEdge.isDragging
        sideEdge.alphaValue = isFolded ? 0 : 1
        let side = NSRect(x: sheet.minX - r, y: 0, width: r * 2, height: bounds.height)
        panelEdge.isHidden = !panelShows || isWide
        let panel = NSRect(x: panelPaper.frame.minX - RoomAsk.gap / 2 - r, y: sheet.minY, width: r * 2, height: sheet.height)
        for (e, f) in [(sideEdge, side), (panelEdge, panel)] where e.frame != f { e.frame = f; window?.invalidateCursorRects(for: e) }
    }
}

/// What stands on the sheet, cut at the sheet's own edge while that moves. The layout is final at once, so nothing in it is
/// laid out along the way: this only opens and closes over it.
@MainActor
final class SheetInside: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.cornerRadius = DT.Radius.sheet; layer?.cornerCurve = .continuous }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { cuts } set { cuts = newValue; layer?.masksToBounds = newValue } }
    private var cuts = false
    override func isAccessibilityElement() -> Bool { false }

    func glide(from old: NSRect, to new: NSRect, over time: TimeInterval, key: String) {
        guard let layer else { return }
        clipsToBounds = true
        let dx = old.minX - new.minX, dw = old.width - new.width
        MMotion.shift(layer, "position.x", by: dx + layer.anchorPoint.x * dw, over: time, key: key)
        MMotion.shift(layer, "bounds.size.width", by: dw, over: time, key: key)
        // its left edge moves, what is in it doesn't
        MMotion.shift(layer, "bounds.origin.x", by: dx, over: time, key: key)
    }
}

/// A page that says how it goes from one width of the sheet to another. Its layout is final; these are additions on layers.
@MainActor
protocol GlidesOnSheet: NSView { func glide(from old: NSRect, to new: NSRect, over: TimeInterval, key: String) }
