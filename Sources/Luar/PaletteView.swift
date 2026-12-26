import AppKit

// ⌘K in the new look (docs/redesign/HANDOVER.md, "The sheets"; `defs.command` in docs/redesign/prototype/sheets.js): one
// line to type into, the list, more about the chosen row beside it, and the keys at the foot. By key it is simply there.
//
//   PaletteSource   what the app knows                 PalettePage     what is listed, in which order, and what a row can do
//   PaletteMatch    how typed letters find things      PaletteList     the rows          PalettePreview   the right side
//   PaletteStart    the second step: account, first message, worktree
//
// The order of work after a letter: match, move and fill the rows, draw them; the preview follows on a later turn.
//
// Keys: ↑↓ move (round the end), ↩ opens, ⌘↩ a new session in that project, ⌘1 to ⌘9 the first nine (held ⌘ shows them),
// ⌘R the project's past sessions, ⌘P pins it, ⌘B a new session in a worktree, ⌘C copies the line that resumes a session,
// page keys, ⌘↑ ⌘↓, Esc clears, goes back, closes. In step two: ↑↓ account, ⌘B worktree, ↩ starts, ⌫ in the empty line goes back.

@MainActor final class PaletteView: NSView, NSTextFieldDelegate {
    weak var host: LauncherContent?
    private(set) var source: PaletteSource!
    private(set) var page: PalettePage!
    private(set) var step: PaletteStep?
    /// The list under a project's past sessions, to come back to.
    private var under: (page: PalettePage, query: String)?

    let field = PaletteField()
    private let back = MButton("", style: .secondary), close = MSheet.closeButton()
    let list = PaletteList(), preview = PalettePreview()
    private let foot = PaletteFoot()
    let go = MButton("Open", style: .secondary, shortcut: "↩")
    private var nothing: MEmptyState?, nothingSays: String?
    private var highlighted: UUID?
    private var commandHeld = false
    private var flags: Any?
    /// Uptime (ns) of the first draw, for the show → first-frame measurement.
    private(set) var firstDrawAt: UInt64?
    private var drew = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        for v in [field, back, close, list, preview, foot, go] as [NSView] { addSubview(v) }
        wantsLayer = true
        field.leads = PaletteMeasure.slot - 2
        field.field.delegate = self
        field.onChange = { [weak self] t in self?.typed(t) }
        back.isHidden = true
        back.toolTip = "Back (Esc)"
        back.onClick = { [weak self] in self?.goBack() }
        go.onClick = { [weak self] in self?.activate() }
        list.onPoint = { [weak self] i in self?.choose(i, reveals: false) }
        list.onClick = { [weak self] i in self?.choose(i, reveals: false); self?.activate() }
        list.onMenu = { [weak self] i, v in self?.menu(i, v) }
        preview.onAct = { [weak self] a in self?.answer(a) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Search and commands")
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let flags { NSEvent.removeMonitor(flags) } }
    override var isFlipped: Bool { true }

    // MARK: Opening

    /// A fresh one: today's rows, nothing typed.
    func begin(data: LauncherData, project: String?, resumeProject: String?) {
        dropStep()
        source?.listen(false)
        source?.onChange = nil
        source = (data as? PaletteSource) ?? LivePalette(data)
        source.onChange = { [weak self] in self?.moved() }
        under = nil
        highlighted = nil
        drew = false
        told = nil
        firstDrawAt = nil
        commandHeld = false
        if let resumeProject { show(PalettePage(source: source, scope: .past(resumeProject)), query: "") } else { show(PalettePage(source: source), query: "") }
        if isUp { source.listen(true) }
        needsDisplay = true
        guard let project else { return }
        // The card needs its sheet; the first one is behind it from the start.
        if sheet == nil || !isUp { opens = PaletteStarting(project: project) } else { stepTwo(PaletteStarting(project: project)) }
    }
    private var opens: PaletteStarting?

    private func show(_ p: PalettePage, query: String) {
        page = p
        p.onChange = { [weak self, weak p] in if let self, self.page === p { self.sync(reveals: false) } }
        if case .past(let folder) = p.scope {
            field.placeholder = "Search its past sessions"
            back.title = SessionStore.projectName(folder)
            back.accessibilityText = "Back, \(back.title)"
            back.lead = PaletteBack(source.drawing(folder))
            back.isHidden = false
            field.leads = 0
            // A wait under a tenth of a second needs no words.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak p] in
                guard let self, let p, p.all == nil else { return }
                p.saysLoading = true
                if self.page === p { self.sync(reveals: false) }
            }
        } else {
            field.placeholder = "Go to a session, project or command"
            back.isHidden = true
            field.leads = PaletteMeasure.slot - 2
        }
        field.stringValue = query
        p.setQuery(query)
        list.rest()
        needsLayout = true
        sync(reveals: false, toTop: true)
    }

    private var sheet: MSheet? { MFocus.overlayHost(of: self) as? MSheet }
    var isQueryEmpty: Bool { step.map { $0.field.stringValue.isEmpty } ?? field.stringValue.isEmpty }
    func focus() {
        if let step { step.focus(); return }
        guard window != nil else { return }
        field.focusAtEnd()
    }
    func type(_ text: String) {
        focus()
        (step?.field ?? field).field.currentEditor()?.insertText(text)
    }
    func add(folder: String) {
        if under != nil { goBack() }
        page.add(folder: folder)
        let issue = waitingIssue
        waitingIssue = nil
        stepTwo(PaletteStarting(project: folder, issue: issue))
    }
    private var waitingIssue: GitHubIssue?

    /// Something in the app changed while it is open. Many changes in one turn are one.
    func reload() { moved() }
    private var stale = false
    private func moved() {
        guard !stale, isUp else { return }
        stale = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated {
            guard let self else { return }
            self.stale = false
            guard self.isUp else { return }
            self.page.reload()
            self.sync(reveals: false)
            self.step?.reload()
        } }
    }

    // MARK: Showing

    private func typed(_ q: String) {
        list.rest()
        page.setQuery(q)
        sync(reveals: false, toTop: true)
    }

    func sync(reveals: Bool, toTop: Bool = false) {
        list.show(page.items, selected: page.selected, toTop: toTop) { [unowned self] i in self.row(i) }
        if reveals { list.select(page.selected, reveals: true) }
        let says = page.nothing
        if says?.title != nothingSays {
            nothing?.removeFromSuperview()
            nothing = says.map { MEmptyState(art: $0.art, title: $0.title, message: $0.message) }
            nothingSays = says?.title
            if let nothing { nothing.frame = list.frame; addSubview(nothing) }
        }
        chosenChanged()
    }
    private func row(_ i: Int) -> PaletteRow? {
        guard commandHeld else { return page.row(i) }
        var n = 0
        for k in 0...i where page.items[k].entry != nil { n += 1 }
        return page.row(i, number: n <= 9 ? n : nil)
    }

    private func choose(_ i: Int, reveals: Bool) {
        guard i != page.selected else { return }
        page.select(i)
        list.select(page.selected, reveals: reveals)
        chosenChanged()
    }
    private func move(_ n: Int, wraps: Bool = true) {
        list.rest()
        page.move(n, wraps: wraps)
        list.select(page.selected, reveals: true)
        chosenChanged()
    }

    /// The foot at once; the preview once the rows are on screen.
    private func chosenChanged() {
        let e = page.selectedEntry
        if go.title != page.verb { go.title = page.verb; layFoot() }
        if go.isEnabled != page.canGo { go.isEnabled = page.canGo }
        go.disabledReason = page.whyNot
        go.isHidden = e == nil
        sayKeys()
        previewSoon()
        var tab: UUID?
        if case .session(let s)? = e?.kind { tab = s.face.id }
        guard tab != highlighted else { return }
        highlighted = tab
        if let tab, isUp { host?.onHighlightSession?(tab) }
    }
    private func sayKeys() {
        var keys: [([String], String)] = [(["↑", "↓"], "Move")]
        if case .session(let s)? = page.selectedEntry?.kind, mayAnswer(s) { keys.append((["⌘", "↩"], "Allow once")) }
        else if let p = page.project { keys.append((["⌘", "↩"], "New session in \(LauncherFormat.clip(SessionStore.projectName(p), 18))")) }
        if page.command != nil { keys.append((["⌘", "C"], "Copy command")) }
        else if case .project? = page.selectedEntry?.kind { keys.append((["⌘", "R"], "Past sessions")) }
        foot.show(keys)
    }
    private func mayAnswer(_ s: PaletteSession) -> Bool { s.face.state == .needs && Commands.hooks.answer != nil && preview.showsWholeCommand && source.facts(s.face.id).asked != nil }

    private var previewDue = false
    private func previewSoon() {
        guard !previewDue, isUp else { return }
        previewDue = true
        // Two turns on: the first one ends with the rows drawn.
        DispatchQueue.main.async { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.fillPreview() } } }
    }
    func fillPreview() {
        previewDue = false
        guard isUp else { return }
        announce()
        guard !preview.isHidden, let e = page.selectedEntry else { source.attend(nil); preview.show([]); return }
        if case .session(let s) = e.kind, !s.face.isShell { source.attend(s.face.id) } else { source.attend(nil) }
        preview.show(PaletteSays.about(e, source, small: preview.bounds.height < 440))
        sayKeys()
    }

    /// The keyboard stays in the line, so VoiceOver has to be told which row is chosen.
    private var told: String?
    private func announce() {
        guard NSWorkspace.shared.isVoiceOverEnabled, let window, let r = page.selected >= 0 ? page.row(page.selected) : nil else { return }
        let words = r.spoken.isEmpty ? [r.name, r.sub, r.end].filter { !$0.isEmpty }.joined(separator: ", ") : r.spoken
        guard words != told else { return }
        told = words
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Doing

    func activate() {
        guard page.canGo, let e = page.selectedEntry, let host else { if page.selectedEntry != nil { go.refuse() }; return }
        switch e.kind {
        case .session(let s): host.onJump?(s.face.id)
        case .project(let p): leave { self.open(p) }
        case .served(let s): leave { self.open(s.project) }
        case .past(let s):
            if let tab = page.openTab(s) { host.onJump?(tab); return }
            source.data.setLastAccount(s.account.id, for: s.cwd)
            host.onResume?(s.account, s.sessionId, s.cwd)
        case .outside(let o): goTo(o)
        case .command(let r): run(r)
        case .setting(let s): s.open()
        case .ask(let t, let p): stepTwo(PaletteStarting(project: p, prompt: t))
        case .issue(let i, let folder):
            if let folder { stepTwo(PaletteStarting(project: folder, issue: i)) } else { waitingIssue = i; host.onChooseFolder?() }
        case .create(let name): host.onNewProject?(name)
        case .choose: waitingIssue = nil; host.onChooseFolder?()
        case .more(let g): page.open(group: g); sync(reveals: false)
        case .note: break
        }
    }
    /// Away first, so that the keyboard goes to where the person goes. (Jumping and starting close it themselves.)
    private func leave(_ then: () -> Void) {
        host?.onCancel?()
        then()
    }
    private func open(_ project: String) {
        if let wc = MainWindowController.existing { Commands.openProject(project, wc) } else { opened?(project) }
    }
    /// For checks, where there is no window.
    var opened: ((String) -> Void)?

    private func run(_ r: Commands.Row) {
        // Several to choose from: they open where the row is.
        if r.choices.count > 1, let v = list.view(at: page.selected), case .row(let m)? = Commands.items([.row(r)], from: v).first, let more = m.more {
            more().present(from: v)
            return
        }
        // Another sheet takes the place of this one and grows out of its paper; anything else closes it first.
        if [.settings, .usage, .activity, .accounts, .newProject, .bringIn].contains(r.id) { Commands.run(r.id) } else { r.run() }
    }
    private func goTo(_ o: OutsideSession) {
        if o.isBackground { MainWindowController.existing?.attachBackground(o); return }
        if o.ended { host?.onResume?(o.account, o.sessionId, o.cwd); return }
        leave { if let pid = o.hostAppPid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated { app.activate(options: [.activateAllWindows]) } }
    }
    private func answer(_ a: PalettePreview.Act) {
        guard case .session(let s)? = page.selectedEntry?.kind else { return }
        switch a {
        case .open: activate()
        // The screen is read again by whoever answers; the command must still be this one.
        case .allow, .deny: if let c = source.facts(s.face.id).asked { Commands.hooks.answer?(s.face.id, a == .allow, c) }
        }
        focus()
    }

    /// ⌘↩: a new session in the row's project.
    private func startThere(worktree: Bool = false) {
        if !worktree, case .session(let s)? = page.selectedEntry?.kind, mayAnswer(s) { answer(.allow); return }
        if case .ask(let t, let p)? = page.selectedEntry?.kind { stepTwo(PaletteStarting(project: p, prompt: t, worktree: worktree)); return }
        guard let p = page.project else { NSSound.beep(); return }
        stepTwo(PaletteStarting(project: p, worktree: worktree))
    }
    private func pastSessions() {
        guard case .all = page.scope else { return }
        guard let p = page.project else { NSSound.beep(); return }
        under = (page, field.stringValue)
        show(PalettePage(source: source, scope: .past(p)), query: "")
        focus()
    }
    private func goBack() {
        guard let u = under else { host?.onCancel?(); return }
        under = nil
        let key = u.page.selectedKey
        u.page.reload()     // what happened meanwhile
        show(u.page, query: u.query)
        if let i = u.page.items.firstIndex(where: { $0.key == key }) { u.page.select(i); list.select(i, reveals: true); chosenChanged() }
        focus()
    }
    private func pin() {
        guard case .project(let p)? = page.selectedEntry?.kind else { NSSound.beep(); return }
        let on = !PinnedProjects.isPinned(p)
        PinnedProjects.byHand(p, on, .existing)
        if let window { MToast.show(on ? "Pinned to the top" : "Unpinned", symbol: on ? "pin" : "pin.slash", in: window) }
    }
    private func copyCommand() -> Bool {
        guard let c = page.command else { return false }
        copy(c, page.scope == .all && c.hasPrefix("claude attach") ? "Attach command copied" : "Resume command copied")
        return true
    }
    /// A check has one of its own: the person's clipboard is theirs.
    static var pasteboard = NSPasteboard.general
    private func copy(_ s: String, _ said: String) {
        Self.pasteboard.clearContents()
        Self.pasteboard.setString(s, forType: .string)
        if let window { MToast.show(said, symbol: "checkmark.circle", in: window) }
    }

    /// Right click: what can be done with the thing itself, the same rows as in the sidebar.
    private func menu(_ i: Int, _ v: NSView) {
        choose(i, reveals: false)
        guard let e = page.selectedEntry else { return }
        let reveal = { (path: String) in NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        switch e.kind {
        case .session(let s): Commands.present(inFront(Commands.forSession(s.face.id, from: v)), from: v)
        case .project(let p): Commands.present(inFront(Commands.forProject(p, from: v)), from: v)
        case .past(let s):
            MMenu([.row(MMenuRow(page.openTab(s) != nil ? "Open" : "Continue", symbol: "play", shortcut: "↩", enabled: page.canGo) { [weak self] in self?.activate() }),
                   .row(MMenuRow("New session in this project", symbol: "plus", shortcut: "⌘↩") { [weak self] in self?.startThere() }), .separator,
                   .row(MMenuRow("Copy resume command", symbol: "copy", shortcut: "⌘C") { [weak self] in _ = self?.copyCommand() }),
                   .row(MMenuRow("Show in Finder", symbol: "folder") { reveal(s.cwd) })]).present(from: v)
        case .outside(let o):
            var rows: [MMenu.Item] = []
            if page.canGo { rows += [.row(MMenuRow(page.verb, symbol: "external", shortcut: "↩") { [weak self] in self?.activate() }), .separator] }
            rows += [.row(MMenuRow(o.isBackground ? "Copy attach command" : "Copy resume command", symbol: "copy", shortcut: "⌘C") { [weak self] in _ = self?.copyCommand() }),
                     .row(MMenuRow("Show in Finder", symbol: "folder") { reveal(o.cwd) })]
            MMenu(rows).present(from: v)
        default: break
        }
    }
    /// Chosen here, a command closes ⌘K before it acts.
    private func inFront(_ e: [Commands.Entry]) -> [Commands.Entry] {
        e.map { x in
            guard let r = x.row else { return x }
            var s = r.scope
            s.fromPalette = true
            return Commands.row(r.id, s, Commands.facts(s), detail: r.detail).map { .row($0) } ?? x
        }
    }

    // MARK: Step two

    func stepTwo(_ what: PaletteStarting) {
        guard step == nil, let sheet else { return }
        let s = PaletteStep(what, source: source)
        s.onBack = { [weak self] in self?.sheet?.stepBack() }
        s.onStart = { [weak self] a, folder in self?.host?.onStart?(a, folder) }
        // The first card is hidden already, so only this one hears that the sheet has gone.
        s.onGone = { [weak self] in self?.upChanged() }
        step = s
        source.attend(nil)
        sheet.step(to: s) { [weak self] in
            self?.step = nil
            self?.focus()
            self?.previewSoon()
        }
        s.focus()
    }
    /// The next opening begins with the first card, whichever was up (MSheet takes the second one away by itself).
    private func dropStep() {
        opens = nil
        if step != nil, let sheet, !sheet.isDismissed { sheet.stepBack() }
        step = nil
    }

    // MARK: Keys

    func controlTextDidChange(_ obj: Notification) { field.controlTextDidChange(obj) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool { handle(sel) }

    /// The list's keys, whether they come from the field or from a check.
    @discardableResult func handle(_ sel: Selector) -> Bool {
        if let step { return step.handle(sel) }
        switch sel {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): move(8, wraps: false)
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): move(-8, wraps: false)
        case #selector(NSResponder.moveToEndOfDocument(_:)), #selector(NSResponder.scrollToEndOfDocument(_:)): move(page.items.count, wraps: false)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)), #selector(NSResponder.scrollToBeginningOfDocument(_:)): move(-page.items.count, wraps: false)
        case #selector(NSResponder.insertNewline(_:)): activate()
        case #selector(NSResponder.deleteBackward(_:)) where field.stringValue.isEmpty && under != nil: if NSApp.currentEvent?.isARepeat != true { goBack() }     // held down to clear the words, it stops there
        case #selector(NSResponder.cancelOperation(_:)):
            if !field.stringValue.isEmpty { field.stringValue = ""; typed("") } else { goBack() }
        default: return false
        }
        return true
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard step == nil, let window, let first = window.firstResponder as? NSView, first.isDescendant(of: self) else { return super.performKeyEquivalent(with: e) }
        return shortcut(e) || super.performKeyEquivalent(with: e)
    }
    func shortcut(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods == .command, let ch = e.charactersIgnoringModifiers?.lowercased() else { return false }
        switch ch {
        case "\r", "\u{3}": startThere()
        case "r": pastSessions()
        case "p": pin()
        case "b": startThere(worktree: true)
        case "c":
            // Words chosen in the line are copied as anywhere.
            if let ed = field.field.currentEditor(), ed.selectedRange.length > 0 { return false }
            return copyCommand()
        default:
            guard let n = Int(ch), (1...9).contains(n) else { return false }
            guard let i = page.nth(n) else { NSSound.beep(); return true }
            hold(false)
            page.select(i)
            list.select(i, reveals: true)
            chosenChanged()
            activate()
        }
        return true
    }
    func hold(_ on: Bool) {
        guard on != commandHeld else { return }
        commandHeld = on
        list.select(page.selected, reveals: false)
    }

    // MARK: Up and down

    private var away: NSObjectProtocol?

    private(set) var isUp = false
    var isWaiting = false { didSet { upChanged() } }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        upChanged()
        if window != nil { DispatchQueue.main.async { [weak self] in if let self, let page = self.page { PaletteWarm.begin(page.pictures, in: self) } } }
    }
    override func viewDidHide() { super.viewDidHide(); upChanged() }
    override func viewDidUnhide() { super.viewDidUnhide(); upChanged() }

    private func upChanged() {
        // Tucked behind step two the content is hidden as well; the sheet itself says whether it is there.
        let behind = step != nil && sheet?.isHidden == false && sheet?.isDismissed == false
        let up = window != nil && (!isHiddenOrHasHiddenAncestor || behind) && !isWaiting
        guard up != isUp else { return }
        isUp = up
        source?.listen(up)
        if !up { source?.attend(nil) }
        if let flags { NSEvent.removeMonitor(flags); self.flags = nil }
        if let away { NotificationCenter.default.removeObserver(away); self.away = nil }
        guard up else { return }
        list.rest()
        // ⌘ let go in another app is never heard of here
        away = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.hold(false) } }
        flags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
            MainActor.assumeIsolated { self?.hold(mods == .command) }
            return e
        }
        previewSoon()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isUp, let window = self.window else { return }
            if let o = self.opens { self.opens = nil; self.stepTwo(o); return }
            if self.step == nil, !((window.firstResponder as? NSView)?.isDescendant(of: self) ?? false) { self.focus() }
        }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let m = PaletteMeasure(bounds, window)
        close.frame = m.close
        var x = PaletteMeasure.ink
        if !back.isHidden {
            back.frame = m.back(bounds, back.intrinsicContentSize)
            x = back.frame.maxX + DT.Space.s12 - 2
        }
        field.frame = NSRect(x: x, y: 0, width: close.frame.minX - DT.Space.s8 - x, height: m.top)
        list.frame = m.list
        nothing?.frame = m.list
        if preview.isHidden != (m.preview == nil) { preview.isHidden = m.preview == nil }
        preview.frame = m.preview ?? .zero
        layFoot()
    }
    private func layFoot() { (go.frame, foot.frame) = PaletteMeasure(bounds, window).feet(bounds, go.intrinsicContentSize) }

    // Nothing to paint; the first pass is when it is on its way to the screen.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        guard !drew else { return }
        drew = true
        firstDrawAt = BenchProbe.now()
        BenchProbe.mark("launcher.firstDraw")
    }
    // Clicks beside the rows stay in here: the host closes on a click outside.
    override func mouseDown(with event: NSEvent) { focus() }
    override func rightMouseDown(with event: NSEvent) {}
}
