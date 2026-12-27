import AppKit

// The sidebar as a column on the desk (docs/redesign/HANDOVER.md, "Sidebar"; `sidebar`, `holdStill`, `focusRow` in the prototype's app.js):
// the top row with New session and Search, the list as Projects or Inbox, and the accounts' shelf. It shows `SideData` and says what was asked for;
// the window does it (WindowDesk.swift).
//
// Nothing in the list moves under a hand: while the pointer is over the sidebar, a row is dragged, a menu is open or the
// keyboard is in the list, rows are only repainted where they are, a closed one leaves a gap, and news waits as "1 new"
// (HeldList). What the person does themselves shows at once.
//
// At rest nothing runs. Ages are looked at again once a minute only while a session on the list works, and when the window
// comes to the front.

@MainActor
final class SideColumn: NSView, MGrounded, MTipSide, MHoverAware {
    var ground: Ground? { .desk }
    /// On the rail, names stand beside what they name.
    var tipSide: TipSide { folded ? .right : .below }

    // MARK: Asked for

    /// `stay`: with the arrow keys, so the keyboard stays in the list.
    var onSelect: ((UUID, _ stay: Bool) -> Void)?
    var onProject: ((String, _ from: NSView, _ stay: Bool) -> Void)?
    /// Whether going along with the arrows may open a project (only once projects have a page).
    var projectsOpenByArrow: (() -> Bool)?
    var onSplit: ((UUID) -> Void)?
    var onClose: ((UUID, _ from: NSView?) -> Void)?
    /// nil: back to Claude's own name.
    var onRenamed: ((UUID, String) -> Void)?
    /// Empty: back to its folder's name. nil: a project can't be renamed here.
    var onProjectRenamed: ((String, String) -> Void)?
    var onNewSession: ((String?, _ from: NSView) -> Void)?
    var onNewProject: ((NSView) -> Void)?
    var onBringIn: ((NSView) -> Void)?
    /// `letters`: typed while the list had the keyboard.
    var onSearch: ((_ letters: String, _ from: NSView?) -> Void)?
    var onAccount: ((SideAccount, NSView) -> Void)?
    var onSettings: ((NSView) -> Void)?
    var onActivity: ((NSView) -> Void)?
    var onLogIn: ((NSView) -> Void)?
    var onFold: (() -> Void)?
    var onStyle: ((SideStyle) -> Void)?
    /// A project was put somewhere else in its own group: the group as it is now, and everything as it was shown.
    var onArrange: ((_ group: [String], _ shown: [String]) -> Void)?
    var onShut: ((Set<String>) -> Void)?
    /// Every finished session that isn't on screen.
    var onClearDone: (([UUID]) -> Void)?
    /// The keyboard goes back to the terminal.
    var onLeave: (() -> Void)?

    /// First steps' own, with made-up sessions (TourWindow.swift): no menu, and nothing to carry about.
    var isSample = false

    // MARK: Shown

    private(set) var data = SideData()
    private(set) var style = SideStyle.projects
    private(set) var shut: Set<String> = []
    private(set) var folded = false

    let top = SideTopRow(frame: .zero), shelf = SideShelf(frame: .zero)
    let list = SideListView(frame: .zero)
    private let scroll = NSScrollView(), fader = NSView(), fade = CAGradientLayer()
    private var fresh: MChip?
    private var freshCount = 0

    private var held = HeldList<String>()
    /// What each key stands for; a gone one keeps what it was while its gap is there.
    private var entries: [String: SideEntry] = [:]
    private var wanted: [SideEntry] = []
    private var shown: [SideEntry] { held.shown.compactMap { entries[$0] } }
    private var pointedAccount: String?
    private var cursor: String?
    private var renaming: (field: MTextField, watch: NSObjectProtocol, keep: (String) -> Void)?
    private var ages: DispatchWorkItem?
    /// The window shows it (nothing is watched or timed otherwise).
    var onScreen = false { didSet { if onScreen != oldValue { onScreen ? repaint() : ages?.cancel() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fader.wantsLayer = true
        fade.actions = ["bounds": NSNull(), "position": NSNull(), "locations": NSNull(), "colors": NSNull()]
        // black is only "here": this is a mask
        fade.colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)]
        fader.layer?.mask = fade
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        // AppKit pushes a scroll view down that reaches under the title bar: this one starts below it by itself.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.verticalScrollElasticity = .automatic
        scroll.horizontalScrollElasticity = .none
        scroll.contentView.drawsBackground = false
        scroll.documentView = list
        // the mask cuts the list; while the sidebar folds its edges are elsewhere than the list's own
        for v in [scroll, scroll.contentView] as [NSView] { v.clipsToBounds = false }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        fader.addSubview(scroll)
        for v in [fader, top, shelf] { addSubview(v) }
        list.owner = self
        list.onKey = { [weak self] e in self?.key(e) ?? false }
        list.onFocus = { [weak self] on in self?.keyboard(on) }
        top.onFold = { [weak self] in self?.onFold?() }
        top.onStyle = { [weak self] s in self?.onStyle?(s) }
        top.onSearch = { [weak self] v in self?.onSearch?("", v) }
        top.onNew = { [weak self] v in self?.onNewSession?(nil, v) }
        shelf.onAccount = { [weak self] a, v in self?.onAccount?(a, v) }
        shelf.onSettings = { [weak self] v in self?.onSettings?(v) }
        shelf.onActivity = { [weak self] v in self?.onActivity?(v) }
        shelf.onLogIn = { [weak self] v in self?.onLogIn?(v) }
        shelf.onPoint = { [weak self] id in self?.point(at: id) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Sidebar")
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    override var isFlipped: Bool { true }

    // MARK: Showing

    /// What there is now. Rows slide to their places unless a hand is on the list.
    /// `mine`: the person did it themselves (closed, undid, began), so it shows at once and whole, wherever the pointer is.
    func show(_ d: SideData, mine: Bool = false) {
        guard d != data || wanted.isEmpty || mine && held.shown != held.wanted else { tick(); return }
        data = d
        refresh(force: mine)
    }

    /// `force`: the person's own change, so at once whatever holds the list.
    private func refresh(force: Bool = false, crossfades: Bool = false, moved: Bool = false) {
        shelf.show(data.accounts)
        wanted = SideList.entries(data, style, shut: shut)
        let keys = wanted.map(\.key), new = Set(keys), old = held.shown
        let moves: Bool
        // Nothing of what is shown is left: there is nothing to hold still for. And the session or the page you are in is never missing.
        let bare = !old.contains(where: new.contains), missing = (data.selected.map(SideList.session) ?? data.page.map(SideList.project)).map { new.contains($0) && !old.contains($0) } ?? false
        let force = force || bare || missing
        if force || held.shown.isEmpty { held.force(keys); moves = true } else { moves = held.want(keys) || moved }
        for e in wanted { entries[e.key] = e }
        if held.mayMove || force { let there = Set(held.shown); entries = entries.filter { there.contains($0.key) } }
        freshCount = SideList.fresh(shown: held.shown.compactMap { k in entries[k].map { e in SideEntry(key: k, kind: e.kind, group: list.group(of: k) ?? e.group) } }, wanted: held.mayMove ? [] : wanted)
        put(moves: moves, crossfades: crossfades)
    }

    private func put(moves: Bool, crossfades: Bool = false) {
        let there = Set(wanted.map(\.key)), gaps = Set(held.shown.filter { !there.contains($0) })
        // the lists lie side by side, as their two buttons do
        if crossfades { MMotion.push(scroll, forward: style == .inbox) }
        _ = list.show(shown, gaps: gaps, style: style, folded: folded, moves: moves && !crossfades)
        syncRows()
        top.show(style: style, wantsYou: data.wantsYou, home: data.atHome)
        syncFresh()
        fit()
        tick()
    }

    /// Rows where they are, painted again.
    private func repaint() { guard !wanted.isEmpty else { return }; put(moves: false) }

    private func syncRows() {
        for case let r as SideRow in list.rows.values {
            if let s = r as? SideSessionRow, let x = s.session {
                s.isSelected = x.id == data.selected
                // never one that wants you
                s.isFaint = pointedAccount != nil && x.account != pointedAccount && !x.face.wantsYou
            } else if let s = r as? SideShellRow, let x = s.shell {
                s.isSelected = x.id == data.selected && !folded
                // it belongs to no account
                s.isFaint = pointedAccount != nil
            } else if let p = r as? SideProjectRow, let path = p.project?.path {
                // on the rail its project stands for the shell you are in
                p.isSelected = path == data.page || folded && data.shells.contains { $0.id == data.selected && $0.project == path }
                p.isFaint = pointedAccount != nil && !data.sessions.contains { $0.project == path && ($0.account == pointedAccount || $0.face.wantsYou) }
            }
            r.cursor = list.isFocused && r.key == cursor
        }
    }

    private func syncFresh() {
        let n = folded ? 0 : freshCount
        guard n > 0 else { fresh?.removeFromSuperview(); fresh = nil; return }
        let text = "\(n) new"
        if fresh == nil {
            // It lies over a row: a click on it brings what it counts.
            let c = MChip(text) { [weak self] in guard let self else { return }; self.refresh(force: true); self.rehold() }
            c.wantsLayer = true
            c.layer?.shadowOpacity = 0
            addSubview(c, positioned: .above, relativeTo: fader)
            fresh = c
            MMotion.appear(c, duration: DT.Motion.fast)
        } else if fresh?.text != text { fresh?.text = text }
        needsLayout = true
    }

    /// Another look at the ages when one reads differently: any of them while the window is in front (the bar under the
    /// terminal goes on counting there, and "now" beside "Finished 3m ago" is a contradiction), else only while one works.
    private func tick() {
        ages?.cancel(); ages = nil
        let now = Date(), front = window?.isKeyWindow == true
        let moving = data.sessions.filter { !$0.face.isShell && (front || $0.face.state == .working && now.timeIntervalSince($0.face.since) < 3600) }
        guard onScreen, let wait = moving.map({ PaneFacts.turns($0.face.since, now: now) }).min() else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.repaint() } }
        ages = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1, wait + 0.1), execute: w)
    }
    /// The window came to the front: ages may be old.
    func refreshAges() { repaint() }

    func setStyle(_ s: SideStyle, animated: Bool = true) {
        guard s != style else { return }
        style = s
        endRename(commit: true)
        held = HeldList(); entries = [:]
        list.forget()
        refresh(force: true, crossfades: animated)
        rehold()
        reveal(animated: false)
    }
    /// The pointer may be over it already, or the keyboard in it.
    private func rehold() {
        if pointerIn { _ = held.hold(.pointer, true) }
        if list.isFocused { _ = held.hold(.keyboard, true) }
    }

    func setShut(_ s: Set<String>) { guard s != shut else { return }; shut = s; if !wanted.isEmpty { refresh(force: true) } }
    func open(_ project: String) { guard shut.contains(project) else { return }; toggle(project) }
    func toggle(_ project: String) {
        if shut.remove(project) == nil { shut.insert(project) }
        refresh(force: true)
        onShut?(shut)
    }

    /// The text size changed.
    func restyle() { shelf.restyle(); top.restyle(); needsLayout = true; guard !wanted.isEmpty else { return }; list.forget(); held = HeldList(); entries = [:]; refresh(force: true); rehold() }

    // MARK: Folding

    /// The paper comes over it. Words fade as it covers them; drawings and lanterns go to the rail's own steps with it.
    func fold(_ on: Bool, animated: Bool) {
        guard on != folded else { return }
        endRename(commit: true)
        layoutSubtreeIfNeeded()
        let softly = animated && MMotion.canAnimate(self)
        func places() -> [String: NSRect] { list.rows.compactMapValues { v in v is SideRow && !v.isHidden || v is SideShellRow ? v.convert(v.bounds, to: self) : nil } }
        /// The same for New session and Search, which keep still while the list scrolls.
        func starts() -> [NSRect] { top.starts.map { $0.convert($0.bounds, to: self) } }
        let was = softly ? places() : [:], stood = starts(), foot = shelf.spots(in: self), switched = top.spots(in: self), began = fader.frame, headings = list.rows.values.filter { !($0 is SideRow) }.map { ($0, $0.convert($0.bounds, to: self).minY) }, heads = Set(list.rows.values.compactMap { $0 as? SideHeading })
        folded = on
        MTip.hide()
        SideRow.foldsSoftly = softly
        top.fold(on, animated: softly)
        shelf.fold(on, animated: softly)
        put(moves: false)
        needsLayout = true
        layoutSubtreeIfNeeded()
        SideRow.foldsSoftly = false
        Hover.stale()   // the rail is narrower than what the pointer may still be on
        guard softly, !MMotion.reduceMotion else { return }
        folds += 1
        let key = "side.fold\(folds)", time = DT.Motion.fold
        MMotion.softly {
            // The list begins further down on the rail and ends higher: the edges it goes under travel there with the rows, so
            // that none is cut at once and none passes over Search. (A layer's y goes up here.)
            let head = fader.frame.minY - began.minY, end = fader.frame.maxY - began.maxY
            MMotion.shift(fade, "bounds.size.height", by: head - end, over: time, key: key)
            MMotion.shift(fade, "position.y", by: end + (head - end) * fade.anchorPoint.y, over: time, key: key)
            shelf.glide(from: foot, in: self, over: time, key: key)
            top.glide(from: switched, in: self, over: time, key: key)
            for (r, (old, now)) in zip(top.starts, zip(stood, starts())) { r.glide(from: old.offsetBy(dx: r.frame.minX - now.minX, dy: r.frame.minY - now.minY), over: time, key: key) }
            // the headings go where they stood
            let by = headings.map { ($0.0, $0.1 - $0.0.convert($0.0.bounds, to: self).minY) }
            for (v, d) in by where on && d != 0 { if let l = v.layer { MMotion.run(l, "position.y", from: Double(d), to: Double(d), duration: DT.Motion.quick, additive: true, hold: true, key: "side.stay") } }
            if !on { for (v, _) in headings { v.layer?.removeAnimation(forKey: "side.stay") } }
            for (k, now) in places() {
                guard let old = was[k], let r = list.rows[k] as? SideRow else { continue }
                r.glide(from: old.offsetBy(dx: r.frame.minX - now.minX, dy: r.frame.minY - now.minY), over: time, key: key)
            }
            // What fades on the way goes along: the paper's left edge is one thing.
            let aside = on ? -SideList.Edge.toRail : SideList.Edge.toRail
            for v in heads.map(\.label) + shelf.glides { if let l = v.layer { MMotion.shift(l, "position.x", by: aside, over: time, key: key) } }
        }
    }
    private var folds = 0

    /// Whether the window's three lights are there; without them nothing keeps their place.
    func setLights(end: CGFloat?, animated: Bool) {
        guard top.lightsEnd != end else { return }
        layoutSubtreeIfNeeded()
        let was = ([fader, top.flip, top.count, top.fold] + top.starts as [NSView]).map { ($0, $0.convert($0.bounds, to: self)) }
        top.lightsEnd = end
        needsLayout = true
        layoutSubtreeIfNeeded()
        guard animated, MMotion.canAnimate(self), !MMotion.reduceMotion else { return }
        folds += 1
        for (v, r) in was where !v.isHidden {
            let now = v.convert(v.bounds, to: self)
            if let l = v.layer { MMotion.shift(l, "position.x", by: r.minX - now.minX, over: DT.Motion.panel, key: "side.lights\(folds)"); MMotion.shift(l, "position.y", by: r.minY - now.minY, over: DT.Motion.panel, key: "side.lights\(folds)") }
        }
    }
    /// How much of its top the menu bar and the lights cover while they are out over a full screen window.
    var covered: CGFloat = 0 { didSet { if covered != oldValue { needsLayout = true } } }

    // MARK: Layout

    override func layout() {
        super.layout()
        let topHeight = covered + top.high
        top.frame = NSRect(x: 0, y: covered, width: bounds.width, height: top.high)
        let h = shelf.high(in: bounds.height)
        shelf.frame = NSRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
        fader.frame = NSRect(x: 0, y: topHeight, width: bounds.width, height: max(0, bounds.height - topHeight - h))
        if scroll.frame != fader.bounds { scroll.frame = fader.bounds }
        fit()
        if let fresh { let z = fresh.intrinsicContentSize; fresh.frame = NSRect(x: ((bounds.width - z.width) / 2).rounded(), y: topHeight + DT.Space.s12, width: z.width, height: z.height) }
    }
    private func fit() {
        list.place(width: folded ? RoomAsk.rail : bounds.width, least: scroll.contentView.bounds.height)
        scrolled()
    }

    /// Rows fade where there is more of them, and only there.
    @objc private func scrolled() {
        let h = fader.bounds.height
        guard h > 0 else { return }
        let y = scroll.contentView.bounds.minY, more = list.frame.height - h - y
        let a = max(0, min(16, y)) / h, b = max(0, min(28, more)) / h
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = NSRect(x: 0, y: 0, width: fader.bounds.width, height: h)   // y goes up here
        // a layer's y goes the way its view's does; this one's view is not flipped
        fade.startPoint = CGPoint(x: 0.5, y: 1); fade.endPoint = CGPoint(x: 0.5, y: 0)
        fade.locations = [0, NSNumber(value: a), NSNumber(value: 1 - b), 1]
        CATransaction.commit()
    }

    /// The session you are in comes into view, with its project's name above it as long as both fit.
    func reveal(animated: Bool = true) {
        layoutSubtreeIfNeeded()
        let key = data.selected.map(SideList.session) ?? data.page.map(SideList.project)
        reveal(key: key.flatMap { list.rows[$0] == nil ? nil : $0 })
    }
    private func reveal(key: String?) {
        guard let key, let row = list.rows[key], row.superview === list else { return }
        let v = scroll.contentView.bounds
        guard v.height > 0 else { return }
        var top = row.frame.minY
        if style == .projects, let home = entries[key]?.session?.project ?? entries[key]?.shell?.project, let p = list.rows[SideList.project(home)], row.frame.maxY - p.frame.minY < v.height - 60 { top = p.frame.minY }
        guard top < v.minY || row.frame.maxY > v.maxY else { return }
        var to = v.minY
        if top < 60 { to = 0 } else if top - 16 < v.minY { to = top - 16 } else { to = row.frame.maxY + 28 - v.height }
        to = max(0, min(to, list.frame.height - v.height))
        scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: to))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    // MARK: Holding still

    private var pointerIn = false
    /// On the rail the sheet lies over the rest of it: a pointer there is in the terminal.
    var hoverZone: NSRect? { NSRect(x: 0, y: 0, width: folded ? RoomAsk.rail : bounds.width, height: bounds.height) }
    func pointerIs(at p: NSPoint?) { pointer(p != nil) }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    /// Also from the window: it went behind, or something lies over it.
    func pointer(_ on: Bool) {
        guard on != pointerIn else { return }
        pointerIn = on
        hold(.pointer, on)
    }
    private func hold(_ why: HeldList<String>.Reason, _ on: Bool) {
        // Letting go already takes what was waiting, so the list has to be told that its rows move, or they would stand elsewhere
        // from one picture to the next.
        let moved = held.hold(why, on)
        if moved || !on && held.mayMove { refresh(moved: moved) }
    }

    /// Resting on an account shows whose sessions are whose.
    private func point(at account: String?) {
        guard account != pointedAccount else { return }
        pointedAccount = account
        syncRows()
    }

    /// Pictures only.
    func pointForPicture(_ account: String) { point(at: account) }

    // MARK: From rows

    fileprivate func make(_ e: SideEntry) -> NSView {
        switch e.kind {
        case .session(let s, _, _):
            return wired(SideSessionRow(s))
        case .shell: return wired(SideShellRow())
        case .project:
            let r = SideProjectRow()
            r.onClick = { [weak self, weak r] in if let r, let p = r.project?.path { self?.onProject?(p, r, false) } }
            if !isSample { r.onMenu = { [weak self] r, from, trailing in self?.menu(r, from: from, trailing: trailing) } }
            r.onToggle = { [weak self] p in self?.toggle(p) }
            if onProjectRenamed != nil { r.onRename = { [weak self] r in self?.rename(r) } }
            r.onNew = { [weak self, weak r] p in if let r { self?.onNewSession?(p, r) } }
            r.onDrag = { [weak self] r, e in self?.carry(r, e) }
            return r
        case .section(let name, _): return SideHeading(name, mark: name == "Pinned" ? "pin-filled" : nil)
        case .group(let id, let name, _):
            guard id == "done" else { return SideHeading(name) }
            let clear = MIconButton("check", label: "Close finished sessions", size: .row) { [weak self] in
                guard let self else { return }
                self.onClearDone?(self.data.sessions.filter { SideList.group(of: $0.face) == "done" }.map(\.id))
            }
            clear.toolTip = "Close finished ones"
            return SideHeading(name, acts: SideActs([clear]))
        case .empty(let box, let old):
            // New session stands over the list: no second button with the same words
            let bring = old ? MButton("Bring in earlier ones", style: .secondary) : nil
            bring?.onClick = { [weak self, weak bring] in if let bring { self?.onBringIn?(bring) } }
            return MEmptyState(art: .scene("no-sessions"), title: "No sessions yet",
                               message: box ? "Write what you want done in the box. Your session will hang here." : "Start one and it will hang here, with what Claude is doing right now.",
                               button: bring)
        }
    }

    private func wired(_ r: SideHungRow) -> SideHungRow {
        r.onClick = { [weak self, weak r] in if let id = r?.hungID { self?.onSelect?(id, false) } }
        r.onMenu = { [weak self] r, from, trailing in self?.menu(r, from: from, trailing: trailing) }
        r.onSplit = { [weak self] id in self?.onSplit?(id) }
        r.onClose = { [weak self] id, v in self?.onClose?(id, v) }
        r.onRename = { [weak self] r in self?.rename(r) }
        r.onDrag = { [weak self] on in self?.hold(.drag, on) }
        return r
    }
    /// Sort and new project, on the one heading that has them now.
    fileprivate func give(_ h: SideHeading, menu: Bool) {
        let menu = menu && !isSample
        guard menu != (h.label.accessory != nil) else { return }
        guard menu else { h.set(acts: nil); return }
        let sort = MIconButton("more", label: "Sort, or bring in earlier sessions", size: .row), new = MIconButton("plus", label: "New project", size: .row)
        new.toolTip = Commands.key(.newProject).map { "New project (\($0))" }
        sort.onClick = { [weak self, weak sort] in if let sort { self?.sortMenu(from: sort) } }
        new.onClick = { [weak self, weak new] in if let new { self?.onNewProject?(new) } }
        h.set(acts: SideActs([sort, new]))
    }

    private func menu(_ r: SideRow, from: NSView, trailing: Bool) {
        if isSample { return }
        let rows: [Commands.Entry]
        if let id = (r as? SideHungRow)?.hungID { rows = Commands.forSession(id, from: from) }
        else if let p = (r as? SideProjectRow)?.project?.path { rows = Commands.forProject(p, from: from) } else { return }
        _ = held.hold(.menu, true)
        let done = { [weak self] in if let self { self.hold(.menu, false) } }
        if !Commands.present(rows, from: from, alignTrailing: trailing, onDismiss: done) { done() }
    }
    private func sortMenu(from v: NSView) {
        if isSample { return }
        guard let row = Commands.row(.sortProjects, .init(from: v), Commands.facts()) else { return }
        let rows: [MMenu.Item] = row.choices.map { c in
            let m = MMenuRow(c.title, checked: c.isOn) { row.run(c) }
            if let i = c.icon { m.leading = .view(ArtIcon(i, size: 16)) }
            return .row(m)
        }
        _ = held.hold(.menu, true)
        var bring: [MMenu.Item] = []
        if let b = Commands.row(.bringIn, .init(from: v), Commands.facts()) {
            let m = MMenuRow(b.title) { b.run() }
            m.leading = .view(ArtIcon(b.icon, size: 16))
            bring = [.separator, .row(m)]
        }
        let p = MMenu([.header("Sort projects")] + rows + bring).present(from: v, alignTrailing: true) { [weak self] in self?.hold(.menu, false) }
        if p == nil { hold(.menu, false) }
    }

    // MARK: A name of your own

    private weak var named: SideRow?
    /// In the row itself: a double click on it.
    private func rename(_ r: SideRow) {
        if let id = (r as? SideHungRow)?.hungID {
            // left as it was, a shell goes on being called by what it does
            write(on: r, empty: r.title) { [weak self, weak r] text in if !(r is SideShellRow && text == r?.title) { self?.onRenamed?(id, text) } }
        } else if let p = (r as? SideProjectRow)?.project, onProjectRenamed != nil {
            write(on: r, empty: ProjectNames.folder(p.path)) { [weak self] text in if text != p.name { self?.onProjectRenamed?(p.path, text) } }
        }
    }
    /// `empty`: what stands there when nothing is written.
    private func write(on r: SideRow, empty: String, keep: @escaping (String) -> Void) {
        endRename(commit: false)
        let f = MTextField(placeholder: empty, text: r.title)
        f.frame = r.fieldFrame
        r.isNamed = true
        named = r
        r.addSubview(f)
        f.onSubmit = { [weak self] _ in self?.endRename(commit: true); self?.onLeave?() }
        f.onCancel = { [weak self] in self?.endRename(commit: false); self?.onLeave?(); return true }
        let w = NotificationCenter.default.addObserver(forName: NSControl.textDidEndEditingNotification, object: f.field, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.endRename(commit: true) }
        }
        renaming = (f, w, keep)
        _ = held.hold(.keyboard, true)
        f.focus()
        f.field.currentEditor()?.selectAll(nil)
    }
    /// The session's row turns into a field; false when it has none on screen.
    func rename(_ id: UUID) -> Bool {
        guard !folded, let r = list.rows[SideList.session(id)] as? SideHungRow, !r.isGap else { return false }
        reveal(key: SideList.session(id))
        rename(r)
        return true
    }
    /// The same for a project's row.
    func rename(project path: String) -> Bool {
        let key = SideList.project(path)
        guard !folded, onProjectRenamed != nil, let r = list.rows[key] as? SideProjectRow, !r.isGap else { return false }
        reveal(key: key)
        rename(r)
        return true
    }
    private func endRename(commit: Bool) {
        guard let r = renaming else { return }
        renaming = nil
        NotificationCenter.default.removeObserver(r.watch)
        let text = r.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        r.field.removeFromSuperview()
        named?.isNamed = false
        if commit { r.keep(text) }
        if !list.isFocused { hold(.keyboard, false) }
    }

    // MARK: Carrying a project

    /// Within its own group: pinned among the pinned. Escape puts it back.
    private func carry(_ row: SideProjectRow, _ start: NSEvent) {
        guard !isSample, style == .projects, !folded, let me = row.project, let window else { return }
        let group = data.projects.filter { $0.pinned == me.pinned }.map(\.path)
        let spans = group.compactMap { p in list.span(of: p, sessions: data.sessions.filter { $0.project == p }.map(\.id) + data.shells.filter { $0.project == p }.map(\.id)).map { (path: p, top: $0.0, bottom: $0.1) } }
        guard spans.count > 1, spans.count == group.count else { return }
        _ = held.hold(.drag, true)
        row.layer?.opacity = 0.35
        let img = row.picture, chip = NSImageView(image: img)
        chip.frame.size = img.size
        chip.wantsLayer = true
        chip.layer?.zPosition = 10
        window.contentView?.addSubview(chip)
        // its drawing over the row's own
        let home = row.convert(NSPoint(x: SideRow.middle(folded: false) - SideRow.chipMiddle + img.size.width / 2, y: row.bounds.midY), to: nil)
        var next: [String]?, cancelled = false
        func follow(_ e: NSEvent) {
            guard let root = window.contentView else { return }
            let p = root.convert(e.locationInWindow, from: nil)
            chip.setFrameOrigin(NSPoint(x: p.x - 4, y: root.isFlipped ? p.y - 6 : p.y + 6 - img.size.height))
            list.autoscroll(with: e)
            // Carried out of the list it has no place there: let go, it goes home.
            guard convert(bounds, to: nil).insetBy(dx: -DT.Space.s24, dy: 0).contains(e.locationInWindow) else { next = nil; list.hideMark(); return }
            let y = list.convert(e.locationInWindow, from: nil).y
            let i = spans.firstIndex { y < ($0.top + $0.bottom) / 2 } ?? spans.count
            var order = group.filter { $0 != me.path }
            order.insert(me.path, at: group[..<i].filter { $0 != me.path }.count)
            next = order == group ? nil : order
            if next == nil { list.hideMark() } else { list.showMark(at: i < spans.count ? spans[i].top - DT.Space.s4 : spans[spans.count - 1].bottom + DT.Space.s2) }
        }
        follow(start)
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) {
            if e.type == .leftMouseUp { break }
            if e.type == .keyDown { if e.keyCode == 53 { cancelled = true; break }; continue }
            follow(e)
        }
        list.hideMark()
        row.layer?.opacity = Float(row.alphaValue)
        if !cancelled, let next {
            chip.removeFromSuperview()
            _ = held.hold(.drag, false)
            onArrange?(next, data.projects.map(\.path))
        } else {
            // refused: it goes home
            if let l = chip.layer, MMotion.canAnimate(chip), !MMotion.reduceMotion, let root = window.contentView {
                let to = root.convert(home, from: nil)
                MMotion.run(l, "position", from: NSValue(point: l.position), to: NSValue(point: NSPoint(x: l.position.x + to.x - chip.frame.midX, y: l.position.y + to.y - chip.frame.midY)), duration: DT.Motion.slide, hold: true)
                MMotion.disappear(chip, duration: DT.Motion.slide) { [weak chip] in chip?.removeFromSuperview() }
            } else { chip.removeFromSuperview() }
            hold(.drag, false)
        }
    }
    /// The person's own order, or another way to sort, shows at once.
    func showNow(_ d: SideData) { data = d; refresh(force: true); rehold() }

    // What a hint hangs on, and where the last lantern of the first run goes.
    func lantern(of id: UUID) -> LanternView? { if case .view(let v)? = (list.rows[SideList.session(id)] as? SideSessionRow)?.leading { return v as? LanternView }; return nil }
    /// Where a project's drawing stands, for its lantern on the way there, and the part of the window its row can be seen in.
    func mark(of project: String) -> (mark: NSView, row: NSView)? {
        guard let r = list.rows[SideList.project(project)] as? SideProjectRow, !r.isGap, case .view(let m) = r.leading else { return nil }
        return (m, r)
    }
    var listInWindow: NSRect { fader.convert(fader.bounds, to: nil) }
    func ring(of account: String) -> NSView? { shelf.ring(of: account) }
    var searchButton: NSView { top.search }
    /// A hint hangs from the drawing, not from the middle of the row.
    var searchMark: NSView { top.search.mark }

    // MARK: Keyboard

    /// "Focus sidebar": arrows look, Return goes in, Escape goes back.
    func focusList() {
        KeyboardNav.begin()
        cursor = data.selected.map(SideList.session) ?? data.page.map(SideList.project)
        if cursor.map({ list.rows[$0] == nil }) ?? true { cursor = shown.first { $0.isRow }?.key }
        window?.makeFirstResponder(list)
        reveal(key: cursor)
    }
    var hasKeyboard: Bool { list.isFocused || renaming != nil }

    #if DEBUG
    var cursorForChecks: String? { cursor }
    var isRenaming: Bool { renaming != nil }
    #endif
    /// An arrow opens the row it comes to, which gives the keyboard to the terminal for a moment: the list still has it, and
    /// must not move meanwhile.
    private var goes = false
    private func keyboard(_ on: Bool) {
        if goes { return }
        if on, cursor.map({ list.rows[$0] == nil }) ?? true { cursor = data.selected.map(SideList.session) }
        hold(.keyboard, on || renaming != nil)
        syncRows()
    }

    private func go(_ step: Int) {
        let there = Set(wanted.map(\.key)), rows = shown.filter { $0.isRow && there.contains($0.key) && !(folded && $0.shell != nil) }
        guard !rows.isEmpty else { return }
        let i = rows.firstIndex { $0.key == cursor } ?? (step > 0 ? -1 : rows.count)
        go(to: rows[max(0, min(rows.count - 1, i + step))])
    }
    private func go(to e: SideEntry) {
        guard e.key != cursor else { return }
        cursor = e.key
        goes = true
        if let id = e.session?.id ?? e.shell?.id { onSelect?(id, true) }
        else if let p = e.project, projectsOpenByArrow?() == true, let row = list.rows[e.key] { onProject?(p.path, row, true) }
        goes = false
        if !list.isFocused { keyboard(false) }
        syncRows()
        reveal(key: cursor)
    }

    private func key(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let at = cursor.flatMap { entries[$0] }
        switch e.keyCode {
        case 125: go(1)
        case 126: go(-1)
        case 36, 76:
            // The arrows open what they come to; the row they begin on may not be open yet.
            if let id = at?.session?.id ?? at?.shell?.id, id != data.selected { onSelect?(id, false) }
            else if let p = at?.project, let row = list.rows[at!.key], p.path != data.page { onProject?(p.path, row, false) }
            else { onLeave?() }
        case 53: onLeave?()
        case 124:
            if case .project(let p, let open, let holds)? = at?.kind { if !open, holds != .none { toggle(p.path) } else { go(1) } }
        case 123:
            if case .project(let p, let open, let holds)? = at?.kind { if open, holds != .none { toggle(p.path) } }
            else if let p = at?.session?.project ?? at?.shell?.project, style == .projects, let up = entries[SideList.project(p)] { go(to: up) }
        case 49: break   // space does nothing here, and doesn't go to the terminal either
        case 51, 117: break   // and nothing is ever closed by a bare key
        default:
            guard let c = e.characters, !c.isEmpty, c.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }) else { return false }
            onSearch?(c, nil)
        }
        return true
    }

    // MARK: Asked by the window

    /// The sessions on screen in the list, top to bottom: what ⌘1 to ⌘9 count.
    /// A shell has no number, so none changes when one is opened.
    var order: [UUID] { shown.compactMap { e in e.session.flatMap { s in wanted.contains { $0.key == e.key } ? s.id : nil } } }
    /// The same with the shells: what ⌥⌘↑ and ⌥⌘↓ go along.
    var steps: [UUID] { shown.compactMap { e in (e.session?.id ?? e.shell?.id).flatMap { id in wanted.contains { $0.key == e.key } ? id : nil } } }
}

// MARK: - The list

/// The rows, placed by frame. Knows nothing about sessions.
@MainActor
final class SideListView: MDesk {
    fileprivate weak var owner: SideColumn?
    fileprivate var onKey: ((NSEvent) -> Bool)?
    fileprivate var onFocus: ((Bool) -> Void)?
    private(set) var rows: [String: NSView] = [:]
    private var entries: [SideEntry] = []
    private var groups: [String: String] = [:]
    private var folded = false
    private(set) var isFocused = false
    private let mark = MLayerView(fill: DT.ink, radius: DT.Radius.pill(DT.Space.s2))

    static var sizes: SideList.Sizes { .init(project: DT.Size.field, session: DT.Size.rowDouble, heading: DT.Size.sectionHeader, shell: DT.Size.row) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.outline)
        setAccessibilityLabel("Sessions")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The group a row stands in on screen (it may already belong to another).
    fileprivate func group(of key: String) -> String? { groups[key] }

    /// Headings that were taken off a moment ago: asked for again, they come back from wherever they are.
    private var leaving: [String: Leaving] = [:]
    private struct Leaving { weak var view: NSView? }

    fileprivate func forget() { leaving = [:];  rows.values.forEach { $0.removeFromSuperview() }; rows = [:]; entries = []; groups = [:] }

    /// true: rows are on their way to other places.
    @discardableResult
    fileprivate func show(_ list: [SideEntry], gaps: Set<String>, style: SideStyle, folded f: Bool, moves: Bool) -> Bool {
        guard let owner else { return false }
        let old = entries.map(\.key), new = list.map(\.key)
        // Pinned or unpinned, with its sessions: that is what moves, whichever way it goes, and it passes over the others.
        let pins = Dictionary(entries.compactMap { e in e.project.map { ($0.path, $0.pinned) } }, uniquingKeysWith: { a, _ in a })
        let mine = Set(list.compactMap { e in e.project.flatMap { p in pins[p.path].map { $0 != p.pinned } == true ? p.path : nil } })
        if folded != f { folded = f; needsArrange = true }
        func paint() {
            let now = Date()
            for e in list {
                let v = rows[e.key] ?? leaving.removeValue(forKey: e.key)?.view ?? { let v = owner.make(e); v.wantsLayer = true; return v }()   // without a layer it can't fade in
                if rows[e.key] == nil { rows[e.key] = v; if v.superview !== self { addSubview(v) } }
                switch e.kind {
                case .session(let s, let more, let tag): (v as? SideSessionRow)?.show(s, more: more, tag: tag, key: e.key, now: now)
                case .shell(let s, let more): (v as? SideShellRow)?.show(s, more: more, key: e.key)
                case .project(let p, let open, let holds): (v as? SideProjectRow)?.show(p, open: open, holds: holds, key: e.key)
                case .group(_, _, let n): (v as? SideHeading)?.label.count = n
                case .section(_, let menu): if let h = v as? SideHeading { owner.give(h, menu: menu) }
                default: break
                }
                if let r = v as? SideRow { r.folded = f; r.isGap = gaps.contains(e.key) }
                (v as? SideHeading)?.folded = f
            }
        }
        let turned = list.contains { e in rows[e.key].map { $0 is SideShellRow && e.shell == nil || $0 is SideSessionRow && e.session == nil } == true }
        guard old != new || turned else { entries = list; paint(); return false }
        let inbox = style == .inbox
        let change = {
            let keep = Set(new)
            // a shell in which somebody started Claude is a session now, and the other way round
            for e in list { if let v = self.rows[e.key], v is SideShellRow && e.shell == nil || v is SideSessionRow && e.session == nil { v.removeFromSuperview(); self.rows[e.key] = nil } }
            for (k, v) in self.rows where !keep.contains(k) { v.removeFromSuperview(); self.rows[k] = nil; if v is SideHeading { self.leaving[k] = Leaving(view: v) } }
            self.entries = list
            self.groups = Dictionary(list.map { ($0.key, $0.group) }, uniquingKeysWith: { a, _ in a })
            paint()
            self.arrange()
        }
        guard moves, !old.isEmpty, MMotion.canAnimate(self) else { change(); return false }
        // Whatever goes up past the others has paper of its own on the way.
        let was = Dictionary(uniqueKeysWithValues: old.enumerated().map { ($1, $0) }), stays = new.filter { was[$0] != nil }
        var least = Int.max
        var up = Set<String>()
        for k in stays.reversed() { if was[k]! > least { up.insert(k) } else { least = was[k]! } }
        MMotion.list(in: self, moving: inbox ? DT.Motion.make : DT.Motion.move, change)
        // nothing slides then: what is pinned stands in its new place with a fade
        if !mine.isEmpty, MMotion.reduceMotion { MMotion.crossfade(self, duration: DT.Motion.quick) }
        if !mine.isEmpty { up = Set(list.filter { e in (e.project?.path ?? e.session?.project ?? e.shell?.project).map(mine.contains) == true }.map(\.key)) }
        let movers = up.compactMap { rows[$0] as? SideRow }
        guard !movers.isEmpty, !MMotion.reduceMotion else { return true }
        // turned round halfway, or another one sent after it: what is on its way stays on top until it is there
        trips += 1
        let trip = trips
        movers.forEach { $0.travels = true; $0.trip = trip }
        DispatchQueue.main.asyncAfter(deadline: .now() + (inbox ? DT.Motion.make : DT.Motion.move)) { movers.forEach { if $0.trip == trip { $0.travels = false } } }
        return true
    }
    private var trips = 0

    private var width: CGFloat = 0, least: CGFloat = 0
    fileprivate func place(width w: CGFloat, least h: CGFloat) {
        guard w != width || h != least || needsArrange else { return }
        width = w; least = h
        arrange()
    }
    private var needsArrange = true

    private func arrange() {
        needsArrange = false
        let (places, high) = SideList.places(entries, Self.sizes, folded: folded, room: least)
        var under: CGFloat = 0   // on the rail, where a shell goes and comes from: right after what stands above it
        for (e, p) in zip(entries, places) {
            guard let v = rows[e.key] else { continue }
            if let p { under = p.y + p.height }
            // on the rail there are no words between the rows
            guard let p else {
                // a shell goes along with the others while it fades
                if folded, v is SideShellRow {
                    v.frame = NSRect(x: SideList.Rail.rect(0).minX, y: under, width: max(0, (owner?.bounds.width ?? width) - SideList.Sizes.side * 2), height: Self.sizes.shell)
                    under += Self.sizes.shell
                }
                MMotion.show(v, false, animated: SideRow.foldsSoftly)
                continue
            }
            if let s = v as? SideShellRow {
                // the rows under it have to get out of its way first: never words over words
                if s.isHidden, !s.isGap, SideRow.foldsSoftly, let l = s.layer {
                    s.isHidden = false
                    if MMotion.canAnimate(s) { MMotion.run(l, "opacity", from: 0, to: l.opacity, duration: DT.Motion.slide, key: MMotion.opacityKey, after: DT.Motion.quick) }
                } else if !s.isGap { MMotion.show(s, true, animated: SideRow.foldsSoftly) }
            } else if !(v is SideRow) { MMotion.show(v, true, animated: SideRow.foldsSoftly) }
            let f = folded ? SideList.Rail.rect(p.y) : NSRect(x: SideList.Sizes.side, y: p.y, width: max(0, width - SideList.Sizes.side * 2), height: p.height)
            if v.frame != f { v.frame = f }
        }
        let z = NSSize(width: max(width, owner?.bounds.width ?? width), height: max(high, least))
        if frame.size != z { setFrameSize(z) }
    }

    /// A project with its sessions, top and bottom.
    fileprivate func span(of project: String, sessions: [UUID]) -> (CGFloat, CGFloat)? {
        guard let p = rows[SideList.project(project)] else { return nil }
        return (p.frame.minY, sessions.compactMap { rows[SideList.session($0)] }.map(\.frame.maxY).max() ?? p.frame.maxY)
    }
    fileprivate func showMark(at y: CGFloat) {
        if mark.superview == nil { addSubview(mark) }
        mark.layer?.zPosition = 4
        mark.frame = NSRect(x: SideList.Edge.x, y: y - 1, width: width - SideList.Edge.x * 2, height: 2)
        mark.isHidden = false
    }
    fileprivate func hideMark() { mark.isHidden = true }

    // MARK: Keyboard

    override var acceptsFirstResponder: Bool { !KeyboardNav.isMouseDown }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }
    override func becomeFirstResponder() -> Bool { isFocused = true; onFocus?(true); return true }
    override func resignFirstResponder() -> Bool { isFocused = false; onFocus?(false); return true }
    override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
}
