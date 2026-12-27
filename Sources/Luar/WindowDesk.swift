import AppKit

// What lies on the window's desk and who gets how much room: the sidebar, the sheet with the panes or a page on it, the side
// panel; and closing with an Undo. MainWindowController stays the one owner of sessions and the way in for menus and keys,
// and hands everything about where things lie to its `WindowDesk` (none in the old look, which is untouched beside it).

@MainActor
final class WindowDesk {
    private unowned let wc: MainWindowController
    let frame: SheetFrame
    let sidebar = SideColumn(frame: NSRect(x: 0, y: 0, width: 284, height: 820))
    /// What stands on the sheet instead of the panes.
    private(set) var page: StagePage?
    /// Where Back goes.
    private var last: (grid: StageGrid, place: StagePlace?)?
    /// Closed a moment ago, newest last: their Undo is still on screen.
    private(set) var closing: [(id: UUID, undo: () -> Void)] = []
    /// The panel was there when the window got small.
    private var hadPanel = false
    private var observers: [NSObjectProtocol] = []
    private var pendingRefresh = false
    /// Pictures and checks leave the person's settings alone.
    private var remembers: Bool {
        #if DEBUG
        if !EveryWorld.home.isEmpty { return true }   // a home and settings of its own
        #endif
        return (wc.window as? LuarWindow)?.snapshotMode != true && !MainWindowController.isTestInstance
    }
    /// Pictures only: shown instead of what there is.
    var sample: SideData? { didSet { refresh() } }

    private enum Key {
        static let folded = "luar.sidebar.folded", sideWidth = "luar.sidebar.width", style = "luar.sidebar.style", panelWidth = "luar.panel.width"
        /// Settings › Appearance: "dawn", "moss" or "dusk"; none when unset.
        static let backdrop = "luar.backdrop"
        /// Both looks have these two.
        static let shut = "sidebarCollapsedProjects", panel = "inspectorShown"
    }

    init(_ wc: MainWindowController) {
        self.wc = wc
        frame = SheetFrame(sidebar: sidebar, stage: wc.pane.stage, panel: wc.pane.sidePanel.view)
        DataSpine.start(sessions: wc.sessions, store: wc.store, tabs: wc.tabs)
        let d = UserDefaults.standard
        frame.state.folded = d.bool(forKey: Key.folded)
        frame.state.sideWidth = CGFloat(d.double(forKey: Key.sideWidth))
        frame.state.panelWidth = CGFloat(d.double(forKey: Key.panelWidth))
        frame.state.panelWanted = d.object(forKey: Key.panel) as? Bool ?? true
        sidebar.setShut(Set(d.stringArray(forKey: Key.shut) ?? []))
        sidebar.setStyle(SideStyle(rawValue: d.string(forKey: Key.style) ?? "") ?? .projects, animated: false)
        frame.onRoom = { [weak self] was, now in self?.roomMoved(was, now) }
        frame.onSettled = { [weak self] in self?.settled() }
        frame.onPullShut = { [weak self] shut in self?.fold(shut) }
        frame.onCorner = { [weak self] taken in self?.page?.cornerTaken(taken) }
        frame.onOpenHere = { [weak wc] id in wc?.select(id) }
        frame.onSmall = { [weak self] small in self?.small(small) }
        frame.onSideWidth = { [weak self] w in self?.keep(Double(w), Key.sideWidth) }
        frame.onPanelWidth = { [weak self] w in self?.keep(Double(w), Key.panelWidth) }
        wc.pane.stage.roomAsk = { [weak self] in self?.frame.ask }
        wc.pane.stage.onGridWillChange = { [weak self] in self?.letGo() }
        wc.pane.stage.onGridChange = { [weak wc] in wc?.gridChanged() }
        wireSidebar()
        wireCommands()
        watch()
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func keep(_ v: Any, _ key: String) { if remembers { UserDefaults.standard.set(v, forKey: key) } }

    // MARK: What there is

    private func watch() {
        let nc = NotificationCenter.default
        for n in [DataSpine.didChange, ProjectOrderBook.didChange, ProjectFaces.didChange, ProjectNames.didChange, AccountPrefs.didChange, PinnedProjects.didChange, EarlierBook.didChange] {
            observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshSoon() } })
        }
        observers.append(nc.addObserver(forName: ProjectNames.didChange, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.wc.scheduleTitle() } })
        // another app is in front: what has been quiet for a day may go now
        observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshSoon() } })
        observers.append(nc.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.wc.attention?.badgeMoved(); self?.paint() } })
        paint()
        PinnedProjects.refreshExistence()
        BringIn.begin(wc)
    }

    private func paint() { frame.setBackdrop(UserDefaults.standard.string(forKey: Key.backdrop).flatMap { $0.isEmpty || $0 == "none" ? nil : $0 }) }

    /// One look per turn, however much changed in it.
    private func refreshSoon() {
        guard !pendingRefresh else { return }
        pendingRefresh = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in MainActor.assumeIsolated { self?.pendingRefresh = false; self?.refresh() } }
    }

    /// The person did it: the list has it in the same moment as the sheet, not when the news comes round.
    private func showMine() {
        wc.sessions.publishPendingStructural()
        DataSpine.shared?.catchUp()
        refresh(mine: true)
        sidebar.reveal()
    }

    /// Several steps of one thing the person did: the list waits for the last one.
    private var inOneGo = false

    func refresh(mine: Bool = false) {
        guard !inOneGo else { return }
        let d = sample ?? collect()
        // One that was removed and only looked at goes as one leaves its page, not when the pointer leaves the list.
        let left = sidebar.data.page.map { p in d.page != p && !d.projects.contains { $0.path == p } } ?? false
        sidebar.show(d, mine: mine || left)
        wc.attention?.badgeMoved()
        // A question may take the panel's room in a small window, and give it back.
        let was = (frame.state.isShell, frame.state.wantsYou)
        look()
        if was != (frame.state.isShell, frame.state.wantsYou) { frame.update(glides: wc.isOpen) }
    }

    /// Only from memory: no disk, no git, no waiting.
    private func collect() -> SideData {
        guard let spine = DataSpine.shared else { return SideData() }
        let now = Date(), live = Dictionary(wc.sessions.snapshot.live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let here = Set(wc.stage.shownTabIDs.compactMap { $0 })
        var d = SideData()
        var quiet: [String: Int] = [:], known: [String] = []
        d.shells = spine.shellLines(known: spine.known, now: now)
        let lines = Dictionary(d.shells.map { ($0.id, $0.project) }, uniquingKeysWith: { a, _ in a })
        for f in spine.faces {
            guard let s = live[f.id] else { continue }
            let p = lines[f.id] ?? s.projectKey
            if !known.contains(p) { known.append(p) }
            guard !f.isShell else { continue }
            // one that is quiet for a day waits on its project's page, unless you have it open
            guard f.isListed(now: now) || here.contains(f.id) else { quiet[p, default: 0] += 1; continue }
            d.sessions.append(SideSession(face: f, project: p, projectName: SessionStore.projectName(p), account: s.account.id,
                                          unseen: s.attention && (f.state == .done || f.wantsYou)))
        }
        // The ones brought in stand here with or without a session, the one whose page is on the sheet (the sidebar always
        // shows where one is), and every other one that had a row: closing the last of it doesn't take it away.
        var on: String?
        if case .project(let p)? = page?.place { on = p }
        let rows = StayBook.shared.rows(open: known, page: on, held: EarlierBook.shared.paths, stamps: spine.order.order.stamps, unseen: !NSApp.isActive || !wc.isOpen, now: now)
        let pins = PinnedProjects.paths, all = spine.order.order.arrange(pinned: pins, others: rows)
        ProjectFaces.shared.ensure(all.pinned + all.others)
        let pinned = Set(all.pinned)
        d.projects = (all.pinned + all.others).map { p in
            SideProject(path: p, name: SessionStore.projectName(p), drawing: ProjectFaces.shared.drawing(for: p), pinned: pinned.contains(p),
                        missing: PinnedProjects.isMissing(p) || EarlierFolders.isGone(p), broken: spine.servers.broken(in: p) != nil, quiet: quiet[p] ?? 0)
        }
        // someone new who hasn't logged in has no account yet, whatever folder is waiting for one
        let accounts = OnbHome.current?.hasNobody == true ? [] : AccountPrefs.ordered(wc.store.accounts)
        d.accounts = accounts.map { a in
            let f = spine.forecast(a.id), used = wc.store.usage[a.id]?.session?.used
            let standing: AccountStanding
            switch f {
            case .loggedOut: standing = .loggedOut
            case .out: standing = .out
            case .early: standing = .early
            default: standing = .fine
            }
            return SideAccount(id: a.id, name: a.displayName, crest: AccountPrefs.crest(for: a, in: accounts), used: used, tight: UsageWarmth.tight(wc.store.usage[a.id], now: now), standing: standing, words: Usage.words(wc.store.usage[a.id], f, note: UsageLook.note(a.id), saysWhen: true, now: now),
                               week: f == .loggedOut ? "" : UsageWindow.pair(wc.store.usage[a.id], now: now).flatMap { $0.week.used == nil ? nil : $0.week.line } ?? "")
        }
        d.hasOld = d.projects.isEmpty && BringIn.any
        d.wantsYou = spine.wantsYou
        switch page?.place { case .home?: d.box = .home; case .project?: d.box = .project; case nil: d.box = .none }
        if case .project(let p)? = page?.place { d.page = p } else if let id = wc.tabs.selectedID {
            d.selected = id
        }
        return d
    }

    // MARK: What fits

    /// What the session in the focused pane means for the panel.
    private func look() {
        let id = wc.tabs.selectedID, f = id.flatMap { DataSpine.shared?.face($0) }
        frame.state.isPage = page != nil || id == nil
        frame.state.isShell = id != nil && (f?.isShell ?? (wc.tabs.selected?.isClaude != true))
        frame.state.wantsYou = f?.wantsYou ?? false
        if let sample { frame.state.isShell = false; frame.state.wantsYou = sample.sessions.first { $0.id == id }?.face.wantsYou ?? false }
    }

    /// `select` in the prototype: a question is never covered.
    private func arrived(at id: UUID?) {
        // where the panel stands instead of the panes, a session that is chosen is what one wants to see
        if frame.room.covers { frame.state.panelAsked = false }
        guard let id, DataSpine.shared?.face(id)?.wantsYou == true else { return }
        frame.state.wide = false
        if frame.isSmall { frame.state.panelAsked = false }
    }

    private func small(_ on: Bool) {
        if on {
            hadPanel = frame.state.panelWanted
            frame.state.panelWanted = false
            frame.state.panelAsked = false
        } else {
            if hadPanel { frame.state.panelWanted = true }
            frame.state.sideAsked = false
        }
    }

    private func roomMoved(_ was: StageRoom, _ now: StageRoom) {
        if frame.isFolded != sidebar.folded {
            if frame.isFolded, sidebar.hasKeyboard { wc.focusTerminal(nil) }
            sidebar.fold(frame.isFolded, animated: MMotion.canAnimate(frame))
        }
        let panel = wc.pane.sidePanel, on = now.panel && !frame.state.isPage
        if was.covers != now.covers { panel.isWide = frame.state.wide || now.covers }
        guard wc.pane.deskPanel != on else { return }
        // The keyboard never stays in something that leaves.
        if !on, let w = wc.window, MainWindowController.focus(in: w, isInside: panel.view), !wc.hasOverlay { wc.tabs.selected?.core.focus() }
        wc.pane.deskPanel = on
        // it comes with this session's content, never with the last one's or with none
        if on, wc.isOpen { wc.updateInspector(); panel.setVisible(true) }
        DispatchQueue.main.async { [weak wc] in MainActor.assumeIsolated { wc?.updateInspector() } }
    }
    /// What was opened by hand gives its room back. Without a layout: that comes with what is about to change.
    private func letGo() { frame.state.panelAsked = false; frame.state.sideAsked = false; frame.state.wide = false; wc.pane.sidePanel.isWide = false }
    private func settled() {
        let panel = wc.pane.sidePanel, on = wc.pane.deskPanel && wc.isOpen
        // it kept what it showed until it was out of sight
        if !on, wc.tabs.selected == nil { wc.clearPanel() }
        if panel.isVisible != on { panel.setVisible(on) }
        if !on { panel.releaseHiddenPages() }
        // Filling the window it hides the terminal, which loses the keyboard with that: the page has it meanwhile, and the
        // terminal again as soon as it is back.
        let fills = on && frame.isWide
        guard fills != filled else { return }
        filled = fills
        if !fills, lent, let w = wc.window, (w.firstResponder as? NSView)?.isDescendant(of: panel.view) == true { w.makeFirstResponder(w) }
        lent = false
        guard let w = wc.window, w.firstResponder === w, MSheet.current == nil, MPopover.current == nil else { return }
        if fills { lent = true; panel.focusPage() } else if !frame.state.isPage { wc.focusTerminal(nil) }
    }
    private var filled = false, lent = false

    func change(glides: Bool = true, _ body: (inout SheetFrame.State) -> Void) {
        look()
        body(&frame.state)
        wc.pane.sidePanel.isWide = frame.state.wide || frame.room.covers
        frame.update(glides: glides)
        wc.pane.sidePanel.isWide = frame.state.wide || frame.room.covers
    }

    var isFolded: Bool { frame.isFolded }
    func fold(_ on: Bool) {
        guard on != frame.isFolded else { return }
        change { s in
            if on { s.folded = true; s.sideAsked = false } else {
                // Unfolded by hand it stays, even where the panes had taken its room.
                s.folded = false; s.sideAsked = true
                if s.panelAsked, frame.isSmall { s.panelWanted = false; s.panelAsked = false }
            }
        }
        keep(on, Key.folded)
    }

    var panelOpen: Bool { frame.room.panel && !frame.state.isPage }
    func panel(_ on: Bool) {
        guard wc.tabs.selected != nil else { return }
        // Beside a shell on its own it stands only while it was asked for (PaneRoom): what the sessions have stays as it is.
        let alone = frame.state.isShell && wc.stage.panes.count < 2
        change { s in
            if !alone { s.panelWanted = on }
            s.panelAsked = on
            if on { s.sideAsked = false } else { s.wide = false }
        }
        if !frame.isSmall, !alone { keep(on, Key.panel) }
    }
    var panelWide: Bool { frame.isWide }
    func widen(_ on: Bool) {
        // where both have no room, making it small again is closing it
        if !on, frame.room.covers { panel(false) } else { change { $0.wide = on } }
    }

    // MARK: Following the sessions

    private var selected: UUID?
    /// Before the panes are worked out: a chosen session takes the sheet back from a page.
    func beforeSync() {
        // (a session takes the first Home's place as well: then the set-up is over)
        if wc.tabs.selectedID != nil, page != nil { OnbHome.current?.end(); leavePage() }
        let shell = frame.state.isShell
        look()
        // The panel beside a shell was asked for there; it doesn't come along to the next session, nor to the next shell.
        if wc.tabs.selectedID != selected, shell || frame.state.isShell { frame.state.panelAsked = false }
    }
    func afterSync() {
        let id = wc.tabs.selectedID
        if id != selected {
            selected = id
            // one that has just begun is not known yet: a switch between two that are waits for nothing
            if let id, DataSpine.shared?.face(id) == nil { wc.sessions.publishPendingStructural(); DataSpine.shared?.catchUp() }
            arrived(at: id)
            if let id {
                DataSpine.shared?.opened(id)
                if let p = wc.sessions.snapshot.session(id).map({ s in DataSpine.shared.map { $0.project(of: s, known: $0.known) } ?? s.projectKey }) { sidebar.open(p) }
            }
            refresh()
            sidebar.reveal()
        } else { refreshSoon() }
        // Nothing is open: Home, once there is one.
        if id == nil, page == nil, wc.isOpen, StagePages.make != nil { show(.home(project: nil), remembers: false) }
    }
    /// The stage is about to put a terminal in: everything has its place by then, so that its first frame is its final size.
    func beforeAttach() { look(); arrived(at: wc.tabs.selectedID); frame.update(glides: wc.isOpen) }

    func shown(_ on: Bool) {
        sidebar.onScreen = on
        DataSpine.shared?.feeds.setShown(on)
        if !on { sidebar.pointer(false) }
        page?.setVisible(on)
    }

    // MARK: Pages

    /// Home or a project on the sheet. false: there are no pages yet.
    @discardableResult
    func show(_ place: StagePlace, remembers: Bool = true) -> Bool {
        guard let make = StagePages.make else { return false }
        if page?.place == place { page?.answer(); return true }
        let grid = wc.stage.keepGrid()
        if remembers, !grid.isEmpty || page != nil { last = (grid, page?.place) }
        let same: Bool
        switch (page?.place, place) { case (.home?, .home), (.project?, .project): same = true; default: same = false }
        if same, let page { page.show(place) } else {
            guard let p = make(place) else { return false }
            page?.setVisible(false)
            page = p
            frame.setPage(p.view)
        }
        wc.tabs.select(nil)
        change { _ in }
        page?.setVisible(wc.isOpen)
        DataSpine.shared?.pageOpened()
        refresh()
        sidebar.reveal()
        if !wc.hasOverlay, page?.focusFirst() != true { wc.window?.makeFirstResponder(nil) }
        return true
    }
    /// The first run arrives here: Home made anew, because it says other things then.
    func firstHome(remembers: Bool) -> HomePage? {
        let grid = wc.stage.keepGrid(), was = page?.place
        if page != nil { leavePage() }
        show(.home(project: nil), remembers: false)
        if remembers, !grid.isEmpty || was != nil { last = (grid, was) }
        refresh()
        return page as? HomePage
    }
    /// ⌘N, the row over the list, a project's + and its menu. A project's goes to that project's page; the row over the list
    /// to Home; ⌘N to the box that is on the sheet already, else to Home with the project you are in.
    private func newSession(_ scope: Commands.Scope, beside: String?) {
        wc.present()
        // it is on the sheet of paper, so what lies over that goes
        wc.dismissSheet()
        wc.dismissLauncher(focus: false)
        if let p = scope.project { show(.project(p)); return }
        let top = scope.from === sidebar.top.new
        switch page?.place {
        case .home?: page?.answer()
        case .project? where !top: page?.answer()
        default: show(.home(project: beside))
        }
    }
    private func leavePage() {
        page?.setVisible(false)
        page = nil
        frame.setPage(nil)
    }

    private var backName: String? {
        guard let last else { return nil }
        if case .project(let p)? = last.place { return SessionStore.projectName(p) }
        if case .home? = last.place { return "Home" }
        let id = last.grid.focused ?? last.grid.grid.panes.first
        return id.flatMap { wc.tabs.tab($0) == nil ? nil : Commands.name($0, wc) }
    }
    private func goBack() {
        guard let to = last, backName != nil else { return }
        last = nil
        if let place = to.place { show(place, remembers: false); return }
        guard let id = to.grid.grid.panes.first(where: { $0 == to.grid.focused && wc.tabs.tab($0) != nil }) ?? to.grid.grid.panes.first(where: { wc.tabs.tab($0) != nil }) else { return }
        leavePage()
        wc.stage.putGrid(to.grid)
        wc.select(id)
        wc.gridChanged()
    }

    // MARK: The sidebar asks

    private func wireSidebar() {
        let s = sidebar
        s.onSelect = { [weak self] id, stay in
            guard let self else { return }
            self.wc.select(id)
            if stay { self.wc.window?.makeFirstResponder(self.sidebar.list) }
        }
        s.onProject = { [weak self] p, _, stay in
            guard let self else { return }
            if self.show(.project(p)) { if stay { self.wc.window?.makeFirstResponder(self.sidebar.list) } } else if !stay { self.wc.showProjectHome(p) }
        }
        s.projectsOpenByArrow = { StagePages.make != nil }
        s.onSplit = { [weak self] id in self?.split(with: id) }
        s.onClose = { [weak self] id, from in self?.wc.requestClose(id, from: from) }
        s.onRenamed = { [weak self] id, name in
            guard let live = self?.wc.sessions.snapshot.session(id) else { return }
            SidebarNames.set(name.isEmpty || name == live.name ? nil : name, tabId: id, claudeSessionId: live.claudeSessionId)
        }
        s.onProjectRenamed = { [weak self] p, name in
            ProjectNames.named(name, p)
            // the row has it as the field goes, not a moment later
            self?.arranged()
        }
        s.onNewSession = { p, from in Commands.run(.newSession, on: .init(project: p, from: from)) }
        s.onNewProject = { from in Commands.run(.newProject, on: .init(from: from)) }
        s.onBringIn = { from in Commands.run(.bringIn, on: .init(from: from)) }
        s.onSearch = { [weak self] letters, from in
            if letters.isEmpty { Hints.searchClicked() }
            Commands.run(.palette, on: .init(from: from))
            if !letters.isEmpty { self?.wc.launcher?.type(letters) }
        }
        s.onAccount = { [weak self] a, from in self?.wc.presentSheet(a.standing == .loggedOut ? "accounts" : "usage", filter: ActivityFilter(accountId: a.id), from: from) }
        s.onSettings = { from in Commands.run(.settings, on: .init(from: from)) }
        s.onActivity = { [weak self] from in self?.wc.presentSheet("activity", filter: nil, from: from) }
        s.onLogIn = { [weak self] from in if let home = OnbHome.current { home.logIn() } else { self?.wc.presentSheet("accounts", filter: nil, from: from) } }
        s.onFold = { Commands.run(.sidebar) }
        s.onStyle = { [weak self] st in self?.setStyle(st) }
        s.onShut = { [weak self] shut in self?.keep(Array(shut), Key.shut) }
        s.onArrange = { [weak self] group, shown in self?.arrange(group, shown) }
        s.onClearDone = { [weak self] ids in
            guard let self else { return }
            let here = Set(self.wc.stage.shownTabIDs.compactMap { $0 })
            let gone = ids.filter { !here.contains($0) }
            // what is on screen stays; when that is all there is, it says so instead of doing nothing
            if gone.isEmpty { Toasts.show(Toast("Nothing was closed", ids.count == 1 ? "The finished one is on screen." : "The finished ones are on screen.", lead: .icon("check")), in: self.wc.window) } else { self.close(gone) }
        }
        s.onLeave = { [weak self] in self?.leaveSidebar() }
    }

    private func leaveSidebar() {
        if wc.tabs.selected != nil { wc.focusTerminal(nil) } else if page?.focusFirst() != true { wc.window?.makeFirstResponder(nil) }
    }

    private func setStyle(_ st: SideStyle) {
        sidebar.setStyle(st)
        keep(st.rawValue, Key.style)
    }

    /// Beside the session you are in; that one itself goes beside the next one.
    private func split(with id: UUID) {
        guard wc.isOpen, !wc.hasOverlay else { return }
        guard let here = wc.tabs.selectedID, here != id else { if wc.tabs.selectedID == nil { wc.select(id) } else { Commands.run(.splitRight) }; return }
        wc.stage.split(with: id, side: .right, of: here)
        wc.select(id)
        wc.gridChanged()
    }

    #if DEBUG
    func setStyleForChecks() { setStyle(sidebar.style == .inbox ? .projects : .inbox) }
    #endif
    /// Pinned, unpinned or sorted by hand: it shows at once, although the pointer is on the list.
    func arranged() { sidebar.showNow(collect()) }

    private func arrange(_ group: [String], _ shown: [String]) {
        guard let order = DataSpine.shared?.order else { return }
        let changes = order.sort != .own, before = order.drag(group: group, shown: shown)
        sidebar.showNow(collect())
        Toasts.undo(changes ? "Projects now keep your own order" : "Project moved", changes ? "They no longer sort by most recent." : "", lead: .icon("sort"), key: "luar.order") { [weak self] in
            order.undo(before)
            if let self { self.sidebar.showNow(self.collect()) }
        }
    }

    // MARK: Commands

    private func wireCommands() {
        Commands.hooks.inbox = (isOn: { [weak self] in self?.sidebar.style == .inbox }, flip: { [weak self] in if let self { self.setStyle(self.sidebar.style == .inbox ? .projects : .inbox) } })
        Commands.hooks.order = { [weak self] in self?.sidebar.order ?? [] }
        Commands.hooks.steps = { [weak self] in self?.sidebar.steps ?? [] }
        Commands.hooks.close = { [weak self] id, from in self?.wc.requestClose(id, from: from) }
        Commands.hooks.rename = { [weak self] id in
            guard let self else { return }
            // in the header of its pane, where its name is
            if !self.wc.stage.shownTabIDs.contains(id) { self.wc.select(id) }
            self.wc.stage.beginRename(id)
        }
        Commands.hooks.renameProject = { [weak self] p, from in
            guard let self else { return }
            // On its page the name stands large, and is written there. Elsewhere in its row; where it has none in sight (the
            // rail, the Inbox) on its page all the same.
            let there = self.page?.place == .project(p), onPage = there && (from.map { v in self.page.map { v.isDescendant(of: $0.view) } ?? false } ?? true)
            if !onPage, self.sidebar.rename(project: p) { return }
            if !there { self.show(.project(p)) }
            (self.page as? ProjectPage)?.beginRename()
        }
        Commands.hooks.seen = (isSeen: { [weak self] id in self?.wc.sessions.snapshot.session(id)?.attention != true }, set: { [weak self] id, seen in
            if seen { self?.wc.sessions.clearAttention(tabId: id) } else { self?.wc.sessions.markUnseen(tabId: id) }
        })
        wirePages()
    }
    /// Until there are pages, today's sheets answer for them.
    func wirePages() {
        guard StagePages.make != nil else { return }
        Commands.hooks.home = { [weak self] p in self?.wc.present(); self?.show(.home(project: p)) }
        Commands.hooks.newSession = { [weak self] scope, beside in self?.newSession(scope, beside: beside) }
        Commands.hooks.project = { [weak self] p in self?.wc.present(); self?.show(.project(p)) }
        Commands.hooks.back = (name: { [weak self] in self?.backName }, go: { [weak self] in self?.goBack() })
    }

    // MARK: Closing, with six seconds to think again

    func close(_ ids: [UUID]) {
        let gone = ids.compactMap { id in wc.tabs.tab(id).map { (id: id, title: Commands.name(id, wc), claude: $0.isClaude, tab: $0) } }
        guard !gone.isEmpty else { return }
        let grid = wc.stage.keepGrid(), here = wc.tabs.selectedID, was = Set(gone.map(\.id)), split = wc.stage.panes.count > 1
        var places: [(UUID, Int)] = []
        inOneGo = true
        if split { letGo() }
        for g in gone {
            ClosedSessions.note(g.tab, title: g.title)
            if wc.tabs.selectedID == g.id { wc.tabs.select(next(after: g.id, without: was)) }
            if let i = wc.tabs.park(g.id) { places.append((g.id, i)) }
        }
        if split { wc.gridChanged() }
        inOneGo = false
        showMine()
        let undo = { [weak self] in
            guard let self else { return }
            var back = false
            self.inOneGo = true
            if split { self.letGo() }
            for (id, i) in places.reversed() { back = self.wc.tabs.unpark(id, at: i) || back; ClosedSessions.forget(id) }
            // its pane says how it stands from its first moment
            self.wc.sessions.publishPendingStructural()
            DataSpine.shared?.catchUp()
            self.closing.removeAll { was.contains($0.id) }
            defer { self.inOneGo = false; self.showMine() }
            guard back, let here, was.contains(here) else { return }
            if self.page != nil { self.leavePage() }
            self.wc.stage.putGrid(grid)
            self.wc.select(here)
            if split { self.wc.gridChanged() }
        }
        for g in gone { closing.append((g.id, undo)) }
        // Settings › Sessions: without the six seconds.
        guard LuarSettings.undoAfterClosing else {
            closing.removeAll { was.contains($0.id) }
            was.forEach(wc.tabs.endParked)
            return
        }
        let one = gone.count == 1
        Toasts.undo(one ? (gone[0].claude ? "Session closed" : "Shell closed") : "\(gone.count) sessions closed", one ? gone[0].title : "", lead: .icon("close"), key: key(gone[0].id), undo: undo, kept: { [weak self] in
            guard let self else { return }
            self.closing.removeAll { was.contains($0.id) }
            was.forEach(self.wc.tabs.endParked)
        })
    }
    private func key(_ id: UUID) -> String { "luar.close." + id.uuidString }

    /// ⇧⌘T while it still runs: the same as its Undo.
    func takeBack(_ id: UUID) -> Bool {
        guard let c = closing.last(where: { $0.id == id }) else { return false }
        c.undo()
        Toasts.settle(key(id))
        return true
    }
    /// The app ends: what was closed is ended now.
    func finishClosing() {
        Toasts.settleAll()
        wc.tabs.parked.map(\.id).forEach(wc.tabs.endParked)
        closing = []
    }

    /// Where you are after closing the session you were in: the pane beside it, else its neighbour in the same project,
    /// else its project's page, else whatever is next.
    private func next(after id: UUID, without gone: Set<UUID>) -> UUID? {
        if let n = wc.stage.tabToSelectBeforeClosing(id), !gone.contains(n) { return n }
        let order = sidebar.order, project = wc.sessions.snapshot.session(id)?.projectKey
        func mine(_ i: Int) -> UUID? {
            guard order.indices.contains(i), !gone.contains(order[i]), wc.sessions.snapshot.session(order[i])?.projectKey == project else { return nil }
            return order[i]
        }
        if let i = order.firstIndex(of: id), let n = mine(i + 1) ?? mine(i - 1) { return n }
        if StagePages.make != nil, let project { show(.project(project), remembers: false); return nil }
        let left = wc.tabs.tabs.map(\.id), i = left.firstIndex(of: id) ?? 0
        return left[i...].first { !gone.contains($0) } ?? left[..<i].last { !gone.contains($0) }
    }
}

// MARK: - What the others call

extension MainWindowController {
    /// How everything stands, for the panes' own rules.
    var roomAsk: RoomAsk? { desk?.frame.ask }

    /// The person split, closed, moved or replaced a pane: what they opened by hand before gives its room back.
    func gridChanged() { desk?.change { s in s.panelAsked = false; s.sideAsked = false; s.wide = false } }

    /// A question came or was answered.
    func roomChanged() { desk?.change { _ in } }

    var panelWide: Bool { desk?.panelWide ?? false }
    func setPanelWide(_ on: Bool) { desk?.widen(on) }

    /// The sheet of paper with the work, in the window.
    var workRect: NSRect { desk.map { $0.frame.work.convert($0.frame.work.bounds, to: nil) } ?? pane.view.convert(pane.view.bounds, to: nil) }

    /// Pages were made known after the window was.
    func pagesArrived() { desk?.wirePages(); desk?.sidebar.restyle(); if isOpen { sync() } }

    func takeBack(_ id: UUID) -> Bool { desk?.takeBack(id) ?? false }
    func finishClosing() { desk?.finishClosing() }
}
