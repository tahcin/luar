import AppKit

// The app's window in small, for three stops: the sidebar, up to four panes, search over them, the side panel beside them.
// The sidebar, the headers, the status bars, the list of ⌘K and the panel's pages are the app's own views, told a made-up
// day (TourDay). One clock moves the papers; the views in them move themselves as they do in the app.

/// What hangs beside the words of a stop.
@MainActor protocol TourPiece: NSView {
    /// The size it would like in this room.
    func wants(_ room: CGSize) -> CGSize
    /// Whether it hangs on two cords from the string, or has cords of its own.
    var hangs: Bool { get }
    /// It is at this stop now. `animated`: the person walked here and the piece was here already.
    func stand(at s: TourStop, animated: Bool)
    /// The person will go to this stop next: what it shows is made now.
    func prepare(for s: TourStop)
    /// The person has arrived, and it is in its place.
    func arrived()
    /// A command's key was pressed. false: nothing here has it.
    func run(_ c: Commands.ID) -> Bool
    /// A letter was typed with the keyboard on the words: a question's number answers it.
    func typed(_ c: String) -> Bool
    /// What Tab reaches in it, after the words.
    var stops: [NSView] { get }
    /// Escape, before the tour takes it.
    func escape() -> Bool
    /// The first stop's words change when nothing waits any more.
    var isCalm: Bool { get }
    var onChange: (() -> Void)? { get set }
    /// Where the string is over each point, for a piece with cords of its own.
    func hang(from string: @escaping (CGFloat) -> CGFloat)
    func close()
}
extension TourPiece {
    var hangs: Bool { true }
    func prepare(for s: TourStop) {}
    func arrived() {}
    func run(_ c: Commands.ID) -> Bool { false }
    func typed(_ c: String) -> Bool { false }
    var stops: [NSView] { [] }
    func escape() -> Bool { false }
    var isCalm: Bool { false }
    func hang(from string: @escaping (CGFloat) -> CGFloat) {}
    func close() {}
}

/// Its corners cut what is in it; the shadow is another view's.
@MainActor final class TourClip: NSView {
    init(_ radius: CGFloat) { super.init(frame: .zero); wantsLayer = true; layer?.cornerRadius = radius; layer?.cornerCurve = .continuous; layer?.masksToBounds = true }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
}

@MainActor final class TourWindow: NSView, TourPiece, MGrounded {
    var ground: Ground? { .desk }
    let day: TourDay
    var onChange: (() -> Void)?
    /// What it shows has a stop of its own.
    var onGo: ((TourStop) -> Void)?
    private let back = PaperBack(lift: .floating, fill: .desk, radius: TourWindow.corner), clip = TourClip(TourWindow.corner)
    let bar = SideColumn(frame: .zero)
    private let work = MPaper(lift: .sheet, fill: .sheet), sheet = TourClip(DT.Radius.sheet)
    private var panes: [UUID: TourPane] = [:], lines: [MLayerView] = []
    private let side = MPaper(lift: .sheet, fill: .sheet), sideClip = TourClip(DT.Radius.sheet)
    private var panel: TourPanel?
    private let veil = TourVeil()
    private(set) var find: TourFind?
    private lazy var clock = OnbClock(self)
    private(set) var stop = TourStop.many
    private var wide = false
    static let corner: CGFloat = 14, gap: CGFloat = 8

    init(_ day: TourDay) {
        self.day = day
        super.init(frame: .zero)
        wantsLayer = true
        bar.isSample = true
        for v in [back, clip] as [NSView] { addSubview(v) }
        for v in [bar, work, side, veil] as [NSView] { clip.addSubview(v) }
        work.addSubview(sheet); side.addSubview(sideClip)
        side.isHidden = true
        veil.isHidden = true
        veil.onClick = { [weak self] in self?.search(false) }
        bar.setLights(end: nil, animated: false)
        bar.top.views.setAccessibilityLabel("Projects or Inbox")
        bar.onSelect = { [weak day] id, _ in day?.select(id) }
        bar.onSplit = { [weak self] id in _ = self?.split(id) }
        bar.onClose = { [weak day] id, _ in day?.close(id) }
        bar.onRenamed = { [weak day] id, name in day?.rename(id, name) }
        bar.onNewSession = { [weak day] p, _ in day?.new(in: p.map { ($0 as NSString).lastPathComponent }) }
        bar.onProject = { [weak day] p, _, _ in if let s = day?.sessions.first(where: { "/demo/" + $0.project == p }) { day?.select(s.id) } }
        bar.onSearch = { [weak self] t, _ in self?.search(true, typed: t) }
        bar.onFold = { [weak day] in day?.folded.toggle() }
        bar.onClearDone = { [weak day] ids in ids.forEach { day?.close($0) } }
        bar.onAccount = { [weak self] _, _ in self?.onGo?(.accounts) }
        bar.onSettings = { [weak self] _ in self?.onGo?(.accounts) }
        bar.onStyle = { [weak day] s in day?.style = s }
        day.watch { [weak self] in self?.show(animated: true) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("A small \(AppName.shown) with made-up sessions")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    func wants(_ room: CGSize) -> CGSize { CGSize(width: min(room.width, 1120), height: min(room.height, TourPlan.most)) }

    // MARK: Where everything stands

    private struct Places: Equatable {
        var side = CGFloat(0), work = CGRect.zero, panel: CGRect?, panes: [UUID: CGRect] = [:], order: [UUID] = []
        var lines: [CGRect] = []
    }
    /// Too narrow for two panes beside the whole sidebar: it folds, as the app's own does.
    private var folds: Bool { day.folded || bounds.width < 560 && (day.panes.count > 1 || day.panel) || bounds.width < 760 && day.panes.count > 2 || day.panel && bounds.width < 900 }
    private var sideWidth: CGFloat { bounds.width < 560 ? 196 : bounds.width < 760 ? 216 : 248 }
    private func places() -> Places {
        let g = Self.gap, z = bounds.size
        var p = Places()
        guard z.width > 60, z.height > 60 else { return p }
        p.side = folds ? RoomAsk.rail : sideWidth
        let area = CGRect(x: p.side, y: g, width: z.width - p.side - g, height: z.height - g * 2)
        p.work = area
        if day.panel {
            // too narrow for both, the panel has all of it
            let all = wide || area.width < 560, w = all ? area.width : min(560, max(330, area.width * 0.56))
            p.panel = CGRect(x: area.maxX - w, y: area.minY, width: w, height: area.height)
            p.work.size.width = max(0, area.width - w - g)
        }
        // the panes in columns: side by side, then under each other
        let n = day.panes.count, W = p.work.width, H = p.work.height, beside = W >= 460
        let columns: [[Int]] = n == 1 ? [[0]] : !beside ? [Array(0..<n)] : n == 2 ? [[0], [1]] : n == 3 ? [[0], [1, 2]] : [[0, 2], [1, 3]]
        let shown = W < 120 ? [] : columns
        for (c, col) in shown.enumerated() {
            let x0 = (W * CGFloat(c) / CGFloat(shown.count)).rounded(), x1 = (W * CGFloat(c + 1) / CGFloat(shown.count)).rounded()
            if c > 0 { p.lines.append(CGRect(x: x0, y: 0, width: 1, height: H)) }
            for (r, i) in col.enumerated() {
                let y0 = (H * CGFloat(r) / CGFloat(col.count)).rounded(), y1 = (H * CGFloat(r + 1) / CGFloat(col.count)).rounded(), edge: CGFloat = c > 0 ? 1 : 0, top: CGFloat = r > 0 ? 1 : 0
                if r > 0 { p.lines.append(CGRect(x: x0, y: y0, width: x1 - x0, height: 1)) }
                p.panes[day.panes[i]] = CGRect(x: x0 + edge, y: y0 + top, width: x1 - x0 - edge, height: y1 - y0 - top)
                p.order.append(day.panes[i])
            }
        }
        return p
    }
    private var room: Int { let w = bounds.width - RoomAsk.rail - Self.gap, h = bounds.height - Self.gap * 2; return max(2, (w >= 460 ? 2 : 1) * (h >= 340 ? 2 : 1)) }

    private var now = Places()
    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new, s.width > 60 { clock.stopAll(); if day.most != room { day.fits(room) }; show(animated: false) } }

    /// As the day stands. What moved goes there from where it is.
    private func show(animated: Bool) {
        guard bounds.width > 60 else { return }
        back.frame = bounds
        clip.frame = bounds
        veil.frame = bounds
        let to = places(), from = now, moves = animated && MMotion.canAnimate(self) && !Calm.on && from.work.width > 0
        if day.style != bar.style { bar.setStyle(day.style, animated: animated) }
        bar.frame = NSRect(x: 0, y: 0, width: sideWidth, height: bounds.height)
        let turns = bar.folded != folds
        bar.fold(folds, animated: animated)
        bar.show(day.side, mine: true)
        syncPanel(to, animated: moves)
        // panes that go, and new ones
        for (id, v) in panes where to.panes[id] == nil { panes[id] = nil; if moves { MMotion.disappear(v) { [weak v] in v?.removeFromSuperview() } } else { v.removeFromSuperview() } }
        for id in to.order where panes[id] == nil {
            let v = TourPane()
            v.onTool = { [weak self] t, from in self?.tool(t, id, from) }
            v.onFocus = { [weak self] in if let d = self?.day, let i = d.panes.firstIndex(of: id) { d.focus(i) } }
            v.onAct = { [weak self] a in self?.day.answer(id, yes: a == .yes) }
            v.onReview = { [weak self] in self?.day.panel = true }
            panes[id] = v
            sheet.addSubview(v)
        }
        for (i, id) in to.order.enumerated() {
            guard let s = day.session(id), let v = panes[id] else { continue }
            v.show(day.facts(id), s.text, .init(focused: day.here?.id == id, many: day.panes.count > 1, unfold: i == 0 && folds, panelOpen: day.panel, left: false, right: false, top: false), width: to.panes[id]!.width)
        }
        guard to != from else { return }
        now = to
        guard moves else { put(to, from: to, 1); return }
        if from.lines.count != to.lines.count { setLines(to.lines) }
        // the sidebar folds with its paper as in the app
        clock.run("room", turns ? DT.Motion.fold : DT.Motion.make) { [weak self] t in self?.put(to, from: from, turns ? CGFloat(Travel.softly(Double(t))) : OnbClock.ease(t)) }
    }
    private func setLines(_ r: [CGRect]) {
        while lines.count > r.count { lines.removeLast().removeFromSuperview() }
        while lines.count < r.count { let l = MLayerView(fill: DT.rule, radius: DT.Radius.pill(1)); lines.append(l); sheet.addSubview(l) }
    }
    /// `k` of the way. A pane that wasn't there comes in from the edge it stands at.
    private func put(_ to: Places, from: Places, _ k: CGFloat) {
        func mix(_ a: CGRect, _ b: CGRect) -> CGRect {
            if k >= 1 { return b }
            let x = (a.minX + (b.minX - a.minX) * k).rounded(), y = (a.minY + (b.minY - a.minY) * k).rounded()
            return CGRect(x: x, y: y, width: (a.maxX + (b.maxX - a.maxX) * k).rounded() - x, height: (a.maxY + (b.maxY - a.maxY) * k).rounded() - y)
        }
        work.frame = mix(from.work, to.work); sheet.frame = work.bounds
        for (id, b) in to.panes {
            let below = b.minY > 1, a = from.panes[id] ?? CGRect(x: below ? b.minX : from.work.width, y: below ? to.work.height : b.minY, width: b.width, height: b.height)
            panes[id]?.frame = mix(a, b)
        }
        setLines(to.lines)
        for (l, r) in zip(lines, to.lines) { l.frame = r; l.alphaValue = from.lines == to.lines ? 1 : k }
        let away = CGRect(x: bounds.width, y: Self.gap, width: to.panel?.width ?? from.panel?.width ?? 0, height: bounds.height - Self.gap * 2)
        if to.panel != nil || from.panel != nil { side.frame = mix(from.panel ?? away, to.panel ?? away); sideClip.frame = side.bounds; panel?.frame = CGRect(x: 0, y: 0, width: to.panel?.width ?? side.frame.width, height: side.frame.height) }
        side.isHidden = to.panel == nil && k >= 1
    }

    // MARK: The side panel

    private func syncPanel(_ to: Places, animated: Bool) {
        guard to.panel != nil, panel == nil else { panel?.follow(); return }
        let p = sparePanel ?? makePanel()
        sparePanel = nil
        sideClip.addSubview(p)
        panel = p
        side.isHidden = false
    }
    private func makePanel() -> TourPanel {
        let p = TourPanel(day)
        p.onClose = { [weak self] in self?.wide = false; self?.day.panel = false }
        p.onWide = { [weak self] on in self?.wide = on; self?.show(animated: true) }
        return p
    }
    /// Made while the stop before is read.
    private var spareFind: TourFind?, sparePanel: TourPanel?
    func prepare(for s: TourStop) {
        if s == .find, find == nil, spareFind == nil { let f = makeFind(); f.isShut = true; addSubview(f); place(f); spareFind = f }
        if s == .see, panel == nil, sparePanel == nil { sparePanel = makePanel() }
    }

    // MARK: Search

    /// ⌘K over the window.
    func search(_ on: Bool, typed: String = "", animated: Bool = true) {
        guard on != (find != nil) else { if on { find?.focus() }; return }
        if on {
            let f = spareFind ?? makeFind()
            if spareFind != nil { f.renew(); spareFind = nil }
            f.isShut = false
            find = f
            addSubview(f)
            layoutFind()
            veil.isHidden = false; veil.alphaValue = 1
            if animated, MMotion.canAnimate(self) {
                MMotion.appear(veil, duration: DT.Motion.quick)
                if Calm.on { MMotion.appear(f, duration: DT.Motion.quick) } else { MMotion.enter(f, offsetY: -DT.Space.s8, duration: DT.Motion.slide) }
            }
            if typed.isEmpty { f.focus() } else { f.type(typed) }
            onChange?()
        } else if let f = find {
            find = nil
            f.leaves()
            // the keyboard at once, not when it has faded: Return may already be on its way
            if let w = window, (w.firstResponder as? NSText)?.isFieldEditor == true { w.makeFirstResponder(nil) }
            if animated, MMotion.canAnimate(self) { MMotion.exit(f, offsetY: Calm.on ? 0 : -DT.Space.s4) { [weak f] in f?.removeFromSuperview() }; MMotion.disappear(veil) { [weak self] in if let self, self.find == nil { self.veil.isHidden = true } } } else { f.removeFromSuperview(); veil.isHidden = true }
            onChange?()
        }
    }
    private func makeFind() -> TourFind {
        let f = TourFind(day) { [weak self] row in self?.chose(row) }
        f.onClose = { [weak self] in self?.search(false) }
        return f
    }
    private func layoutFind() { if let find { place(find) } }
    private func place(_ find: TourFind) {
        let w = min(560, bounds.width - 32), h = min(440, bounds.height - 40)
        find.frame = NSRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - h) * 0.36).rounded(), width: w, height: h)
    }
    /// Return in the list does what the row says, here in the small window.
    private func chose(_ row: TourFind.Does) {
        search(false)
        switch row {
        case .session(let id): day.select(id)
        case .project(let p): if let s = day.sessions.first(where: { $0.project == p }) { day.select(s.id) }
        case .command(let c): _ = run(c)
        }
    }

    // MARK: TourPiece

    func stand(at s: TourStop, animated: Bool) {
        stop = s
        if s != .find { search(false, animated: animated) }
        if s == .many { day.folded = false }
        if s != .see { wide = false }
        day.panel = s == .see
        if !animated { show(animated: false) }
    }
    func arrived() { if stop == .find { search(true) } else if stop == .see { panel?.arrived() } }
    private func split(_ id: UUID? = nil) -> Bool { let ok = day.split(id); if !ok { NSSound.beep() }; return true }
    /// The button and its key ask what to put there first, as they do in the app.
    private func askSplit(from: NSView?) -> Bool {
        let free = day.sessions.filter { !day.panes.contains($0.id) }.sorted { $0.wantsYou && !$1.wantsYou }
        guard day.panes.count < day.most, !free.isEmpty, let at = from ?? day.here.flatMap({ panes[$0.id]?.split }), at.window != nil else { NSSound.beep(); return true }
        MMenu([.header("Split right with")] + free.map { s in
            let r = MMenuRow(s.title) { [weak self] in _ = self?.split(s.id) }
            r.leading = .view(LanternView(LanternState(rawValue: s.state.rawValue) ?? .idle, size: 16))
            return .row(r)
        }).present(from: at, alignTrailing: true) { TourView.keepsKeyboard() }
        return true
    }
    func run(_ c: Commands.ID) -> Bool {
        switch c {
        case .splitRight, .splitDown: return askSplit(from: nil)
        case .closePane, .close: if !day.closePane() { NSSound.beep() }
        case .nextPane: day.next(1)
        case .previousPane: day.next(-1)
        case .palette: search(find == nil)
        case .panel: day.panel.toggle()
        case .sidebar: day.folded.toggle()
        case .sidebarStyle: day.style = day.style == .inbox ? .projects : .inbox
        case .newSession: day.new()
        case .nextWaiting: if let s = day.sessions.first(where: { $0.wantsYou && $0.id != day.here?.id }) ?? day.sessions.first(where: \.wantsYou) { day.select(s.id) } else { NSSound.beep() }
        default:
            if let i = c.jump { let o = bar.order; if o.indices.contains(i) { day.select(o[i]) } else { NSSound.beep() }; return true }
            if day.panel, let p = Commands.pages.first(where: { $0.command == c }) { panel?.select(p.id); return true }
            return false
        }
        return true
    }
    func typed(_ c: String) -> Bool { day.here.map { day.typed(c, $0.id) } ?? false }
    private func tool(_ t: PaneHead.Tool, _ id: UUID, _ from: NSView) {
        if let i = day.panes.firstIndex(of: id) { day.focus(i) }
        switch t {
        case .split: _ = askSplit(from: from)
        case .close: _ = day.closePane()
        case .panel, .review: day.panel = true
        case .unfold: day.folded = false
        case .more:
            func row(_ c: Commands.ID, _ on: Bool = true) -> MMenu.Item { .row(MMenuRow(Commands[c].name, symbol: Commands[c].icon, shortcut: Commands.key(c), enabled: on) { [weak self] in _ = self?.run(c) }) }
            MMenu([row(.splitRight, day.panes.count < day.most), row(.closePane, day.panes.count > 1), row(.panel)]).present(from: from, alignTrailing: true) { TourView.keepsKeyboard() }
        }
    }
    func escape() -> Bool { find?.clear() ?? false }
    var stops: [NSView] {
        if let find { return find.stops }
        return day.panel ? panel?.stops ?? [] : [bar.top.views, bar.top.new, bar.top.search].filter { !$0.isHiddenOrHasHiddenAncestor }
    }
    /// The side panel over all of it, as its button does.
    func widen() { panel?.widen() }
    func close() { clock.stopAll(); find?.leaves(); panel?.stop() }

    // Its empty parts are nobody's title bar, and a right click has no menu of the app's to open.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        if let t = NSApp.currentEvent?.type, t == .rightMouseDown || t == .rightMouseUp { return v == nil ? nil : self }
        return v is SideTopRow ? self : v
    }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func layout() { super.layout(); layoutFind(); if let spareFind { place(spareFind) } }
}

/// Over the window while search is open; a click on it closes search.
@MainActor final class TourVeil: NSView, MCoveringView {
    var onClick: (() -> Void)?
    var isCovering: Bool { !isHidden }
    init() { super.init(frame: .zero); wantsLayer = true; OverlayHover.track(self) }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidHide() { super.viewDidHide(); OverlayHover.track(self) }
    override func viewDidUnhide() { super.viewDidUnhide(); OverlayHover.track(self) }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); OverlayHover.track(self) }
    override func draw(_ dirtyRect: NSRect) { DT.scrim.setFill(); bounds.fill() }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

/// A pane: the app's header, a terminal, the app's status bar.
@MainActor final class TourPane: NSView, MHoverAware {
    private let ground = MLayerView(fill: DT.sheet, radius: DT.Radius.pill(1)), head = PaneHead(frame: .zero), screen = TourScreen(), status = PaneStatus(frame: .zero)
    var onTool: ((PaneHead.Tool, NSView) -> Void)?
    var split: NSView { head.button(.split) }
    var onFocus: (() -> Void)?, onReview: (() -> Void)?
    var onAct: ((TourLine.Act) -> Void)? { didSet { screen.onAct = onAct } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        // paper of its own: on its way it goes over the others
        for v in [ground, screen, head, status] as [NSView] { addSubview(v) }
        head.onTool = { [weak self] t, v in self?.onTool?(t, v) }
        screen.onClick = { [weak self] in self?.onFocus?() }
        status.onReview = { [weak self] in self?.onFocus?(); self?.onReview?() }
        status.onEdited = { [weak self] in self?.onFocus?(); self?.onReview?() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ f: PaneFacts, _ text: [TourLine], _ p: PaneHead.Place, width: CGFloat) {
        screen.settled = width
        screen.lines = text
        head.show(f, p)
        status.show(f, besidePanel: p.panelOpen, now: TourDay.clock())
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
    private func place() {
        let h = PaneMeasure.head, b = PaneMeasure.status
        ground.frame = bounds
        head.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
        screen.frame = NSRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h - b))
        status.frame = NSRect(x: 0, y: bounds.height - b, width: bounds.width, height: b)
    }
    override func mouseDown(with event: NSEvent) { onFocus?() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    var hoverZone: NSRect? { bounds }
    func pointerIs(at p: NSPoint?) { head.pointerInside = p != nil }
}
