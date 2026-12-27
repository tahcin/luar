import AppKit

// Keeps the panes of the new window saying what is true (PaneFacts), and does what is clicked in them. It listens to what
// the app already publishes. Two things run only while they show something: a clock, once a second, while a session in view
// works; and otherwise a single wake-up for when "6m ago" becomes "7m ago", in the window you are using.

@MainActor
final class PaneKeeper {
    private unowned let stage: TerminalStage
    private var observers: [NSObjectProtocol] = []
    private var clock: Timer?
    private var wake: DispatchWorkItem?
    private var pending = false
    /// The order sessions had when a pane last changed, for which way its header comes in.
    private var lastShown: [ObjectIdentifier: UUID] = [:]
    /// Pictures and checks: what a session says, whatever it is.
    static var posed: [UUID: PaneFacts] = [:]

    init(_ stage: TerminalStage) {
        self.stage = stage
        let nc = NotificationCenter.default
        func on(_ n: Notification.Name) { observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.soon() } }) }
        for n in [DataSpine.didChange, SessionTurns.didChange, SidebarNames.didChange, ProjectNames.didChange, AccountLogin.didChange, NSWindow.didBecomeKeyNotification,
                  NSWindow.didResignKeyNotification, NSWindow.didChangeOcclusionStateNotification] { on(n) }
        GitStatusCenter.shared.observe(self) { [weak self] in self?.soon() }
        Commands.hooks.split = { [weak stage] axis, from in stage?.choose(axis == .columns ? .right : .below, from: from) }
    }

    private var wc: MainWindowController? { MainWindowController.existing }

    /// Once per turn, however much was said.
    private func soon() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if let self { self.pending = false; self.refresh() } } }
    }

    // MARK: Showing

    func refresh() {
        let tabs = stage.lastTabs
        for (i, p) in stage.panes.enumerated() where stage.onSheet(i) {
            guard let id = p.tabID, let tab = tabs?.tab(id) else { p.chrome.leave(); p.chrome.setShown(false); continue }
            if let live = tabs?.sessions?.snapshot.session(id), p.shownTabID != nil { SessionTurns.shared.look(live, beats: DataSpine.shared?.face(id)?.beats ?? 0) }
            let f = Self.posed[id] ?? facts(tab, focused: i == stage.focusedIndex)
            let key = ObjectIdentifier(p), was = lastShown[key], order = tabs?.tabs.map(\.id) ?? []
            let way = was.flatMap { w in order.firstIndex(of: w).flatMap { a in order.firstIndex(of: id).map { CGFloat(($0 - a).signum()) } } } ?? 0
            lastShown[key] = id
            p.chrome.setShown(true)
            p.chrome.show(f, place(i), way: way)
        }
        if let tabs { SessionTurns.shared.forget(except: Set(tabs.tabs.map(\.id))) }
        tick()
    }

    /// Where each pane stands on the sheet.
    func place() { for (i, p) in stage.panes.enumerated() where stage.onSheet(i) && p.tabID != nil { p.chrome.place(place(i)) } }
    private func place(_ i: Int) -> PaneHead.Place {
        let f = stage.panes[i].view.frame, b = stage.bounds, many = stage.panes.count > 1
        var p = PaneHead.Place(focused: i == stage.focusedIndex, many: many, panelOpen: stage.panelBeside, left: f.minX <= b.minX + 0.5, right: f.maxX >= b.maxX - 0.5, top: f.minY <= b.minY + 0.5)
        p.unfold = stage.sidebarFolded && p.left && p.top
        return p
    }

    private func tick(_ now: Date = Date()) {
        let seen = stage.window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false
        let shown = stage.panes.enumerated().filter { seen && stage.onSheet($0.offset) && $0.element.shownTabID != nil }.map(\.element.chrome.status.facts)
        if shown.contains(where: { $0.clock != nil }) {
            if clock == nil {
                let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.stage.panes.forEach { $0.chrome.status.say() } } }
                t.tolerance = 0.1
                RunLoop.main.add(t, forMode: .common)
                clock = t
            }
        } else { clock?.invalidate(); clock = nil }
        wake?.cancel(); wake = nil
        guard stage.window?.isKeyWindow == true, let next = shown.compactMap({ $0.since.map { PaneFacts.turns($0, now: now) } }).min() else { return }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.wake = nil; self?.refresh() } }
        wake = work
        DispatchQueue.main.asyncAfter(deadline: .now() + next, execute: work)
    }
    var isTicking: Bool { clock != nil }

    // MARK: Finding out. Only from memory.

    func facts(_ tab: TerminalTab, focused: Bool, now: Date = Date()) -> PaneFacts {
        let live = stage.lastTabs?.sessions?.snapshot.session(tab.id), spine = DataSpine.shared
        let face = spine?.face(tab.id) ?? live.map { SessionFace.make($0, title: SidebarNames.name(for: $0), now: now) } ?? Self.face(tab, now)
        let account = live?.account ?? tab.account, forecast = account.flatMap { spine?.forecast($0.id) } ?? .unknown
        let cwd = live?.cwd ?? tab.cwd, git = GitStatusCenter.shared.state(forCwd: cwd)?.head, turn = SessionTurns.shared.reading(tab.id)
        var f = PaneFacts(id: tab.id)
        f.title = tab.shownTitle
        f.isShell = face.isShell
        if f.isShell, f.title == "zsh" || f.title.isEmpty { f.title = "Shell" }
        f.projectPath = cwd.isEmpty ? "" : ProjectHome.project(forCwd: cwd)
        f.project = SessionStore.projectName(f.projectPath)
        f.branch = git?.displayBranch
        f.lantern = LanternState(rawValue: face.state.rawValue) ?? .idle
        f.wantsYou = face.wantsYou
        f.ended = face.ended
        f.beats = face.beats
        (f.voice, f.clock, f.since) = PaneFacts.voice(face, account: account?.displayName, forecast: forecast, now: now)
        f.root = cwd
        f.ahead = git?.ahead ?? 0
        let usage = account.flatMap { MainWindowController.store?.usage[$0.id] }
        if !f.isShell {
            f.files = turn.files; f.counted = turn.counted; f.contextLeft = turn.contextLeft
            if let a = account { f.account = Self.face(a, usage, forecast) }
        }
        var asked = PaneSlip.Asked(notice: tab.notice, isClaude: tab.isClaude, blockedFolder: tab.held == .folderBlocked ? cwd : nil, face: face,
                                   accountName: account?.displayName, loggedOut: account.map { AccountLogin.problem(for: $0) != nil } ?? false, forecast: forecast)
        if let a = account, !f.isShell {
            asked.other = other(than: a)
            let used = usage?.droppingExpired(now: now).session?.percent
            // Once is enough, however many panes that account has.
            if focused, AttentionPolicy.limitShouldShow(percent: used, dismissedUntil: LimitBanner.dismissedUntil[a.id], now: now) { asked.near = used; asked.nearRead = usage?.readWords(now: now) }
        }
        f.slip = PaneSlip.of(asked, now: now)
        return f
    }

    /// Before the session store knows it.
    private static func face(_ tab: TerminalTab, _ now: Date) -> SessionFace {
        let state: SessionFace.State = switch tab.state { case .working: .working; case .waiting: .needs; case .exited: .resting; default: .idle }
        return SessionFace(id: tab.id, title: tab.displayTitle, state: state, line: tab.state == .exited ? "Ended" : "Starting Claude", since: now, subagents: 0, isShell: !tab.isClaude, word: "", ended: tab.state == .exited)
    }

    static func face(_ a: Account, _ usage: Usage?, _ forecast: Forecast) -> PaneFacts.Face {
        var f = PaneFacts.Face(id: a.id, name: a.displayName, crest: MAvatar.crest(of: a))
        f.used = usage?.session.map { CGFloat($0.used) }
        f.tight = UsageWarmth.tight(usage).map { CGFloat($0) }
        switch forecast {
        case .early: f.standing = .early
        case .out: f.standing = .out
        case .loggedOut: f.standing = .loggedOut
        default: break
        }
        let why = forecast == .loggedOut ? nil : UsageWarmth.why(used: usage?.session?.used, tight: f.tight.map { Double($0) })
        f.says = a.displayName + (why.map { ". " + $0 } ?? "") + (forecast.line().map { ". \($0)" } ?? (why == nil ? usage?.session : nil).map { ". " + $0.usedWords + (usage?.readWords().map { ", " + $0 } ?? "") } ?? "")
        return f
    }

    /// Another account that can take a session now, by the rule.
    private func other(than a: Account) -> (id: String, name: String)? {
        guard let store = MainWindowController.store else { return nil }
        let id = StartAccount.other(StartAccount.candidates(store.accounts.filter { $0.id != a.id }, usage: store.usage))
        return store.accounts.first { $0.id == id }.map { ($0.id, $0.displayName) }
    }

    // MARK: Doing

    func tool(_ t: PaneHead.Tool, _ id: UUID, _ from: NSView) {
        let scope = Commands.Scope(session: id, from: from)
        switch t {
        case .unfold: Commands.run(.sidebar)
        case .review: review(id, nil, from)
        case .split:
            if id != stage.focusedTabID { stage.onFocusTab?(id) }
            stage.choose(.right, from: from)
        case .more: Commands.present(Commands.forSession(id, inPane: true, from: from), from: from, alignTrailing: true)
        case .panel: Commands.run(.panel)
        case .close: Commands.run(.closePane, on: scope)
        }
    }
    func project(_ f: PaneFacts, _ from: NSView) { Commands.run(.project, on: .init(session: f.id, project: f.projectPath, from: from)) }

    /// The Changes page, at a file when one was picked. Never closes it.
    func review(_ id: UUID, _ file: String?, _ from: NSView) {
        if id != stage.focusedTabID { stage.onFocusTab?(id) }
        if let file, let root = GitStatusCenter.shared.root(forCwd: stage.lastTabs?.tab(id)?.cwd ?? ""), file.hasPrefix(root + "/") { DiffPage.requestFile = String(file.dropFirst(root.count + 1)) }
        else if let file { DiffPage.requestFile = TurnChanges.display(file, root: stage.lastTabs?.tab(id)?.cwd) }
        wc?.openPanelPage("diff")
    }

    func rename(_ id: UUID, _ name: String) {
        SidebarNames.set(name, tabId: id, claudeSessionId: stage.lastTabs?.sessions?.snapshot.session(id)?.claudeSessionId)
    }

    func accounts(_ id: UUID, _ from: NSView) { Self.accountMenu(id, from: from, trailing: true) }
    /// The side panel's Overview asks for the same menu.
    static func accountMenu(_ id: UUID, from: NSView, trailing: Bool) {
        let scope = Commands.Scope(session: id, from: from), f = Commands.facts(scope)
        // With one account a menu would be nothing but its heading.
        guard let r = Commands.row(.otherAccount, scope, f), !r.choices.isEmpty else { Commands.run(.otherAccount, on: scope); return }
        let rows: [MMenu.Item] = r.choices.map { c in
            let m = MMenuRow(c.title, checked: c.isOn, enabled: c.why == nil) { r.run(c) }
            if let a = c.account { m.leading = .avatar(a) }
            m.detail = c.why
            return .row(m)
        }
        MMenu([.header("New session on another account")] + rows, width: DT.Size.row * 10).present(from: from, alignTrailing: trailing)
    }

    func act(_ a: PaneSlip.Action, _ id: UUID) {
        guard let tab = stage.lastTabs?.tab(id) else { return }
        switch a {
        case .resume: stage.onResume?(id)
        case .unblock(let folder): FolderAccess.explain(folder, afterReset: false) { [weak self] in self?.stage.lastTabs?.retryBlocked() }
        case .newSession(let account):
            guard let a = MainWindowController.store?.accounts.first(where: { $0.id == account }) else { return }
            wc?.startSession(account: a, folder: tab.cwd)
        // In a test copy it only puts the word there: Return would be a real login (docs/PRE-RELEASE.md, package 4).
        case .logIn: type("/login", tab, "Finish or clear what you wrote, then type /login.", sends: AppCopy.isInstalled)
        case .goOn: type("continue", tab, "Finish or clear what you wrote, then send it: Claude goes on from there.")
        }
    }

    /// Writes one line to Claude for the person who clicked, and only into an empty prompt: looked at now, and once more
    /// before Return. Anything else on the screen, and nothing is typed.
    private func type(_ line: String, _ tab: TerminalTab, _ otherwise: String, sends: Bool = true) {
        if tab.id != stage.focusedTabID { stage.onFocusTab?(tab.id) }
        tab.core.focus()
        guard ClaudeScreen.read(tab.core)?.atEmptyPrompt == true else {
            if let w = stage.window { MToast.show(otherwise, symbol: "info.circle", in: w) }
            return
        }
        tab.core.send(line)
        guard sends else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak core = tab.core] in
            MainActor.assumeIsolated { if let core, let s = ClaudeScreen.read(core), s.typed == line { core.send("\r") } }
        }
    }

    func dismiss(_ f: PaneFacts) {
        guard let a = f.account else { return }
        LimitBanner.dismissedUntil[a.id] = MainWindowController.store?.usage[a.id]?.session?.resetsAt ?? Date().addingTimeInterval(AttentionPolicy.limitDismissFallback)
        refresh()
    }
}

// MARK: - Around one terminal

/// A pane's header and status bar, and what floats between them. Frames only, set with the card's own.
@MainActor
final class PaneChrome {
    private unowned let pane: StagePane
    let head = PaneHead(), status = PaneStatus()
    private weak var card: PaneCard?
    private(set) var slip: PaneSlipView?
    private(set) var edited: EditedCard?
    private(set) var find: PaneFind?
    private var facts: PaneFacts { head.facts }
    private var keys: Any?
    private var tuck: DispatchWorkItem?

    init(_ pane: StagePane) { self.pane = pane }
    private var keeper: PaneKeeper? { (pane.view.superview as? TerminalStage)?.paper }

    func build(in card: PaneCard) {
        self.card = card
        for v in [head, status] as [NSView] { v.isHidden = true; card.addSubview(v) }
        card.onLayout = { [weak self] b in self?.layout(b) }
        card.onPointer = { [weak self] on in self?.head.pointerInside = on }
        head.onTool = { [weak self] t, v in if let self { self.keeper?.tool(t, self.facts.id, v) } }
        head.onProject = { [weak self] in if let self { self.keeper?.project(self.facts, self.head) } }
        head.onBranch = { [weak self] in if let self { Commands.run(.copyBranch, on: .init(session: self.facts.id)) } }
        head.onRename = { [weak self] name in if let self { self.keeper?.rename(self.facts.id, name) } }
        head.onRenameEnded = { [weak self] in self?.pane.shownCore?.focus() }
        status.onEdited = { [weak self] in self?.toggleEdited() }
        status.onReview = { [weak self] in if let self { self.fold(); self.keeper?.review(self.facts.id, nil, self.status) } }
        status.onPush = { [weak self] in if let self { Commands.run(.push, on: .init(session: self.facts.id, from: self.status)) } }
        status.onAccount = { [weak self] v in if let self { self.keeper?.accounts(self.facts.id, v) } }
    }

    func setShown(_ on: Bool) { for v in [head, status] as [NSView] where v.isHidden == on { v.isHidden = !on } }

    func show(_ f: PaneFacts, _ p: PaneHead.Place, way: CGFloat) {
        if facts.id != f.id { fold(animated: false); closeFind(focus: false) }
        else if edited != nil, f.files != facts.files || f.clock != nil { fold() }
        let fresh = facts.id != f.id
        head.show(f, p, from: way)
        status.show(f, besidePanel: p.panelOpen)
        show(f.slip, animated: !fresh)
    }
    func place(_ p: PaneHead.Place) { head.show(facts, p); status.show(facts, besidePanel: p.panelOpen) }

    /// The pane gets narrower or lower: what stands at its right and at its foot goes along with those edges.
    /// `dx`: so far its left edge is from its place.
    func glide(_ dw: CGFloat, _ dh: CGFloat, dx: CGFloat = 0, over time: TimeInterval, key: String) {
        head.glide(dw, riding: dx, over: time, key: key)
        status.glide(dw, over: time, key: key)
        for v in [status as NSView, edited, slip].compactMap({ $0 }) where v !== slip { if let l = v.layer { MMotion.shift(l, "position.y", by: dh, over: time, key: key) } }
        if let l = find?.layer { MMotion.shift(l, "position.x", by: dw, over: time, key: key) }
    }

    /// The session left the pane, or the pane the sheet.
    func leave() { fold(animated: false); closeFind(focus: false); show(nil, animated: false) }

    private func layout(_ b: NSRect) {
        let h = PaneMeasure.head, side = PaneMeasure.side
        head.frame = NSRect(x: 0, y: 0, width: b.width, height: h)
        status.frame = NSRect(x: 0, y: b.height - PaneMeasure.status, width: b.width, height: PaneMeasure.status)
        slip?.frame = NSRect(x: side, y: h, width: max(0, b.width - side * 2), height: PaneSlipView.height)
        if let edited {
            let k = min(edited.height, max(0, b.height - h - PaneMeasure.status))
            edited.frame = NSRect(x: DT.Space.s8, y: b.height - PaneMeasure.status - k, width: min(EditedCard.widest, b.width - DT.Space.s16), height: k)
        }
        if let find {
            let s = PaneFind.size(in: b.width - side * 2)
            find.frame = NSRect(x: b.width - side - s.width, y: h + (slip == nil ? 0 : PaneSlipView.height + DT.Space.s8), width: s.width, height: s.height)
        }
    }
    private func relayout() { if let card { layout(card.bounds) } }

    // MARK: The slip

    private func show(_ s: PaneSlip?, animated: Bool) {
        guard slip?.slip != s || (s?.sign == .account && slip?.account != facts.account) else { return }
        let old = slip, same = old != nil && s != nil
        slip = nil
        if let s, let card {
            let v = PaneSlipView(s, account: facts.account, act: { [weak self] a, _ in if let self { self.keeper?.act(a, self.facts.id) } },
                                 dismiss: { [weak self] in if let self { self.keeper?.dismiss(self.facts) } })
            // `.below` nothing means under everything: with Find closed the terminal lay over the slip and its button.
            if let find { card.addSubview(v, positioned: .below, relativeTo: find) } else { card.addSubview(v) }
            slip = v
        }
        relayout()
        if animated, !same, let slip { slip.layoutSubtreeIfNeeded(); MMotion.enter(slip, offsetY: -10, duration: DT.Motion.slide) }
        guard let old else { return }
        if animated, !same { MMotion.exit(old, offsetY: -10) { old.removeFromSuperview() } } else { old.removeFromSuperview() }
    }

    // MARK: Edited files

    /// It lies over Claude's prompt, so it opens only when it is asked for and goes on the first key, after nine seconds
    /// without the pointer, or when Claude starts again.
    func toggleEdited() {
        if edited != nil { fold(); return }
        guard let card, !facts.files.isEmpty else { return }
        let c = EditedCard(facts.files, root: facts.root, counted: facts.counted), id = facts.id
        c.onFile = { [weak self] f in self?.fold(); if let self { self.keeper?.review(id, f, self.status) } }
        c.onMore = { [weak self] in self?.fold(); if let self { self.keeper?.review(id, nil, self.status) } }
        // Under the bar's words, so that its shadow doesn't dim them.
        card.addSubview(c, positioned: .below, relativeTo: status)
        edited = c
        status.edited.setAccessibilityExpanded(true)
        relayout()
        c.layoutSubtreeIfNeeded()
        MMotion.enter(c, offsetY: DT.Space.s24, duration: DT.Motion.slow)
        // The key goes on to where it was going.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in MainActor.assumeIsolated { self?.fold() }; return e }
        tuckLater()
    }
    private func tuckLater() {
        tuck?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let c = self.edited, let win = c.window else { return }
                if c.bounds.contains(c.convert(win.mouseLocationOutsideOfEventStream, from: nil)) { self.tuckLater() } else { self.fold() }
            }
        }
        tuck = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: w)
    }
    func fold(animated: Bool = true) {
        tuck?.cancel(); tuck = nil
        if let keys { NSEvent.removeMonitor(keys); self.keys = nil }
        guard let c = edited else { return }
        edited = nil
        status.edited.setAccessibilityExpanded(false)
        if animated { MMotion.exit(c, offsetY: DT.Space.s12, duration: DT.Motion.menuOut) { c.removeFromSuperview() } } else { c.removeFromSuperview() }
    }

    // MARK: Find

    /// The terminal find was opened on: what it finds is lit there.
    private weak var lit: SwiftTermCore?
    private var term: LuarTerminalView? { (pane.shownCore as? SwiftTermCore)?.terminalView }

    func showFind() {
        guard let card, let term else { return }
        if find == nil {
            let f = PaneFind()
            f.onChange = { [weak self] s in self?.look(s, 0) }
            f.onStep = { [weak self] d in if let self { self.look(self.find?.text ?? "", d) } }
            f.onClose = { [weak self] in self?.closeFind(focus: true) }
            card.addSubview(f)
            find = f
            lit = pane.shownCore as? SwiftTermCore
            lit?.findIsOpen = true
            relayout()
            f.layoutSubtreeIfNeeded()
            MMotion.enter(f, offsetY: -DT.Space.s6, duration: DT.Motion.quick)
            f.text = term.getSelection().flatMap { $0.isEmpty || $0.contains("\n") ? nil : $0 } ?? ""
        }
        find?.focus()
    }
    /// ⌘G and ⇧⌘G: without the slip, on the word last looked for.
    func findStep(_ way: Int) {
        guard let word = find?.text ?? NSPasteboard(name: .find).string(forType: .string), !word.isEmpty else { showFind(); return }
        look(word, way)
    }
    /// `way` 0: a new word. The newest place it stands comes first: what you look for in a session is usually near its end.
    private func look(_ word: String, _ way: Int) {
        guard let term else { return }
        if way == 0 { term.clearSearch() }
        guard !word.isEmpty else { find?.say(""); return }
        let board = NSPasteboard(name: .find)
        board.clearContents()
        board.setString(word, forType: .string)
        let any = way > 0 ? term.findNext(word) : term.findPrevious(word)
        // ⌘G with nothing to go to: the slip opens and says so
        if !any, find == nil { showFind(); find?.text = word }
        guard let find else { return }
        guard any else { find.say("None"); return }
        let at = term.searchMatchSummary(word)
        find.say(at.index > 0 ? "\(at.index) of \(at.total == 1000 ? "1,000+" : String(at.total))" : "\(at.total)")
    }
    func closeFind(focus: Bool) {
        guard let f = find else { return }
        find = nil
        // (the terminal it was opened on: the pane may show another by now)
        lit?.terminalView.clearSearch()
        lit?.findIsOpen = false
        lit = nil
        if focus { pane.shownCore?.focus() }
        MMotion.exit(f, offsetY: -DT.Space.s6) { f.removeFromSuperview() }
    }
}

extension TerminalStage {
    func showFind() { if panes.indices.contains(focusedIndex) { panes[focusedIndex].chrome.showFind() } }
    func findStep(_ way: Int) { if panes.indices.contains(focusedIndex) { panes[focusedIndex].chrome.findStep(way) } }

    // MARK: What goes beside it

    /// Asks what to put in the new pane: sessions that aren't on screen, those of this project first, or a new shell. With
    /// four panes, what takes this one's place.
    func choose(_ side: PaneGrid.Side, from: NSView?) {
        guard let tabs = lastTabs, let wc = MainWindowController.existing, let here = focusedTabID, panes.indices.contains(focusedIndex) else { return }
        let head = panes[focusedIndex].chrome.head, at = from ?? head.button(.split), full = !canSplit
        let mine = tabs.sessions?.snapshot.session(here)?.projectKey
        func rank(_ t: TerminalTab) -> (Int, Int) {
            let s = tabs.sessions?.snapshot.session(t.id), f = DataSpine.shared?.face(t.id)
            return (s?.projectKey == mine ? 0 : 1, f?.wantsYou == true ? 0 : f?.state == .working ? 1 : f?.state == .done ? 2 : 3)
        }
        let others = tabs.tabs.filter { grid.place(of: $0.id) == nil && $0.state != .exited }.sorted { rank($0) < rank($1) }.prefix(6)
        func put(_ id: UUID) {
            if full { self.replace(here, with: id) } else { self.split(with: id, side: side, of: here) }
            wc.select(id)
            self.onGridChange?()
        }
        let name = head.facts.title
        var items: [MMenu.Item] = [.header(full ? "Replace “\(name.count > 24 ? name.prefix(23) + "…" : name)” with" : side == .below ? "Split down with" : "Split right with")]
        for t in others {
            let row = MMenuRow(Commands.name(t.id, wc)) { put(t.id) }
            // of another project: which (two shells are both called "Shell")
            if let s = tabs.sessions?.snapshot.session(t.id), s.projectKey != mine { row.detail = LauncherFormat.clip(SessionStore.projectName(s.projectKey), 24) }
            let face = DataSpine.shared?.face(t.id)
            if let face, !face.isShell { row.leading = .view(LanternView(LanternState(rawValue: face.state.rawValue) ?? .idle, size: 16)) } else { row.leading = .view(ArtIcon("terminal", size: 16)) }
            items.append(.row(row))
        }
        if !others.isEmpty { items.append(.separator) }
        let shell = MMenuRow("New shell") {
            if full { wc.startShell(in: tabs.tab(here)?.cwd) } else { wc.startShell(in: tabs.tab(here)?.cwd, split: side == .below ? .rows : .columns) }
            self.onGridChange?()
        }
        shell.leading = .view(ArtIcon("terminal", size: 16))
        items.append(.row(shell))
        if side != .below, !full {
            let down = MMenuRow("Split down…", shortcut: Commands.key(.splitDown)) { [weak self] in self?.choose(.below, from: at) }
            down.leading = .view(ArtIcon("split-down", size: 16))
            items.append(.row(down))
        }
        MMenu(items, width: DT.Size.row * 10).present(from: at, alignTrailing: true)
    }
}
