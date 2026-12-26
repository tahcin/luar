import AppKit
import SwiftTerm

// The ⌘K launcher (spec 5.1, 9b.2, V3).
//
// `LauncherToday` is the whole palette as sheet-ready content: no scrim, shadow or positioning of its
// own. MainWindow presents it through MSheet (`presentSheet("launcher")` / `"resume:<path>"`);
// `LauncherOverlay` is a thin wrapper that hosts the same content on an MPopupSurface over a scrim, for
// callers that haven't switched yet.
//
// Inside, one search field drives a "page": the palette (live sessions, projects, recent past sessions
// across accounts, "Choose folder…") or a project's resume list (ResumeList.swift). Both render into one
// virtualised list of pooled MRow / MSectionHeader views, so a keystroke reconfigures the dozen visible
// rows and nothing else. Past sessions come from a background scan with an in-memory cache
// (LauncherRecents): the launcher opens on the cached list and fills in when the scan lands; nothing heavy
// ever runs on the main thread (9b.6).
//
// v3 (spec 9c): "Run on" carries a "New worktree" toggle (⌘B) with a branch name field for the selected
// project (G4, GitWorktree.swift): the session starts in a fresh worktree on its own branch. A GitHub issue
// link pasted into the search becomes "Start from issue #n" rows for the local folders whose remote is that
// repository (G7, IssueStart.swift); the issue goes into Claude's input once it's ready, for the user to send.

// MARK: - What the window holds

/// ⌘K as the window and its sheet know it: the callbacks, the size, the keyboard. Inside is one of two: today's launcher
/// (`LauncherToday`, below) or Akari's (`PaletteView`, Palette*.swift). It has a preferred size (`fittingSize`,
/// `preferredHeight(maxHeight:)`), focuses its own field, and reports outcomes through the callbacks.
final class LauncherContent: NSView {
    var onStart: ((_ account: Account, _ folder: String) -> Void)? { didSet { today?.onStart = onStart } }
    var onJump: ((_ tabId: UUID) -> Void)? { didSet { today?.onJump = onJump } }
    var onResume: ((_ account: Account, _ sessionId: String, _ folder: String) -> Void)? { didSet { today?.onResume = onResume } }
    var onChooseFolder: (() -> Void)? { didSet { today?.onChooseFolder = onChooseFolder } }
    var onNewProject: ((_ name: String) -> Void)? { didSet { today?.onNewProject = onNewProject } }
    var onCancel: (() -> Void)? { didSet { today?.onCancel = onCancel } }
    /// A live session is highlighted: the host restores its full priority before the jump lands (TabsModel.prewake).
    var onHighlightSession: ((UUID) -> Void)? { didSet { today?.onHighlightSession = onHighlightSession } }
    /// The preferred size changed. Hosts that size from `fittingSize` lay out again.
    var onPreferredSizeChange: (() -> Void)? { didSet { today?.onPreferredSizeChange = onPreferredSizeChange } }

    static let width: CGFloat = DT.look(LauncherToday.width, PaletteMeasure.width)

    let today: LauncherToday?
    let palette: PaletteView?
    private var body: NSView { today ?? palette! }

    /// `project`: today that folder is chosen, in Akari its second step is open. `resumeProject`: that folder's past sessions.
    init(data: LauncherData, project: String? = nil, resumeProject: String? = nil) {
        today = Look.akari ? nil : LauncherToday(data: data, project: project, resumeProject: resumeProject)
        palette = Look.akari ? PaletteView() : nil
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: DT.Space.s32 * 16))
        body.frame = bounds
        body.autoresizingMask = [.width, .height]
        addSubview(body)
        palette?.host = self
        palette?.begin(data: data, project: project, resumeProject: resumeProject)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// Makes this (closed) launcher a fresh one, as `init` would, keeping its views: building them costs more than a frame.
    func reset(data: LauncherData, project: String? = nil, resumeProject: String? = nil) {
        today?.reset(data: data, project: project, resumeProject: resumeProject)
        palette?.begin(data: data, project: project, resumeProject: resumeProject)
    }
    func add(folder: String) { today?.add(folder: folder); palette?.add(folder: folder) }
    func reloadData() { today?.reloadData(); palette?.reload() }
    /// Nothing typed: a second ⌘K closes the launcher instead of refocusing it (review r5 finding 34).
    var isQueryEmpty: Bool { today?.isQueryEmpty ?? palette!.isQueryEmpty }
    /// Letters typed before it was there (in the sidebar's list).
    func type(_ text: String) { today?.type(text); palette?.type(text) }
    func focus() { today?.focus(); palette?.focus() }
    func setListHiddenForWarmup(_ hidden: Bool) { today?.setListHiddenForWarmup(hidden); palette?.list.hidesRows = hidden }
    func preferredHeight(maxHeight: CGFloat) -> CGFloat { today?.preferredHeight(maxHeight: maxHeight) ?? min(PaletteMeasure.height, maxHeight) }
    override var intrinsicContentSize: NSSize { today?.intrinsicContentSize ?? NSSize(width: Self.width, height: PaletteMeasure.height) }
    override var fittingSize: NSSize { intrinsicContentSize }
    /// The host is drawing it ahead of its first opening: in the window, but not open.
    var isWaiting = false { didSet { today?.isWaiting = isWaiting; palette?.isWaiting = isWaiting } }
}

// MARK: - Content (sheet-ready)

/// The launcher as sheet content: search row, list, "Run on" cards (palette only) and footer. It has a
/// preferred size (`fittingSize`, `intrinsicContentSize`, `preferredHeight(maxHeight:)`), focuses its own
/// search field, and reports outcomes through the callbacks. Present it with
/// `MSheet.present(content, in: window, width: LauncherContent.width)` (no title). Today's look only; Akari's is PaletteView.
///
/// Esc clears the query first, then goes back from a resume list opened from the palette, then calls
/// `onCancel` (when nil, Esc travels up the responder chain and the sheet dismisses itself).
final class LauncherToday: NSView, NSTextFieldDelegate {
    var onStart: ((_ account: Account, _ folder: String) -> Void)? { didSet { palette.onStart = onStart } }
    var onJump: ((_ tabId: UUID) -> Void)?
    var onResume: ((_ account: Account, _ sessionId: String, _ folder: String) -> Void)?
    var onChooseFolder: (() -> Void)? { didSet { palette.onChooseFolder = onChooseFolder } }
    var onNewProject: ((_ name: String) -> Void)? { didSet { palette.onNewProject = onNewProject } }
    var onCancel: (() -> Void)?
    /// A live session is highlighted (keyboard selection or hover): the host restores its full priority
    /// before the jump lands (TabsModel.prewake; V8, 9b.6).
    /// Fires once per change of highlighted tab.
    var onHighlightSession: ((UUID) -> Void)?
    /// The preferred size changed (palette ↔ resume list). Hosts that size from `fittingSize` re-layout.
    var onPreferredSizeChange: (() -> Void)?

    static let width: CGFloat = DT.Space.s32 * 20

    private(set) var data: LauncherData
    private(set) var palette: LauncherPalette
    private(set) var resume: ResumePage?
    private var resumeOnly: Bool
    var page: LauncherPage { resume ?? palette }
    private var paletteQuery = ""

    let search = LauncherSearchField()
    private let escCap = MKeyCap("esc")
    private lazy var back = MIconButton("chevron.left", label: "Back", size: .toolbar) { [weak self] in self?.goBack() }
    /// Earned dividers (DESIGN.md §3b): a hairline under the search row only while the list is scrolled
    /// under it, and one over "Run on" only while more of the list continues below (so a row cut off there
    /// reads as scrolled, review r1 P3-29). The footer is set apart by spacing alone.
    private let topDivider = MScrollEdge(edge: .top)
    private let accountsDivider = MScrollEdge(edge: .bottom)
    let list = LauncherListView()
    private let runOn = MSectionHeader("Run on")
    /// G4: "New worktree" and the branch name, on the "Run on" header's trailing edge while a project or
    /// an issue is selected.
    private let worktree = LauncherWorktreeControl()
    private(set) var cards: [LauncherAccountCard] = []
    private let hints = LauncherHints()
    private lazy var cancelButton = MButton("Cancel", style: .secondary) { [weak self] in self?.cancelPressed() }
    private lazy var primaryButton = MButton("Start", style: .primary, shortcut: "↵") { [weak self] in self?.activate(clickCount: 2, force: true) }
    private var flagsMonitor: Any?
    private(set) var commandHeld = false
    private var lastHighlight: UUID?
    private var hoverTab: UUID?
    private var frozenHeight: CGFloat?
    private var loadingShown = false
    private var drewOnce = false
    /// Uptime (ns) of the first draw, for the show → first-frame measurement.
    private(set) var firstDrawAt: UInt64?

    /// `project` preselects a folder (the sidebar's `+`). `resumeProject` opens straight on that folder's
    /// resume list (the sidebar's "Resume…"); Esc there cancels.
    init(data: LauncherData, project: String? = nil, resumeProject: String? = nil) {
        self.data = data
        palette = LauncherPalette(data: data, project: project ?? resumeProject)
        resumeOnly = resumeProject != nil
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: DT.Space.s32 * 16))
        search.field.delegate = self
        search.onChange = { [weak self] q in self?.queryChanged(q) }
        for v: NSView in [search, escCap, back, topDivider, list, accountsDivider, runOn, hints, cancelButton, primaryButton] { addSubview(v) }
        // The control ends where the account cards end (16 from the sheet's edge).
        runOn.accessoryInset = DT.Space.s8
        worktree.onToggle = { [weak self] on in
            guard let self else { return }
            self.palette.setWorktree(on)
            self.sync(scroll: false)
            // A click on the toggle leaves the caret in the search field (QA B-5): ↓, Return and typing keep
            // working. Only the branch field, when the user put the caret there, keeps its focus.
            let inSearch = self.search.field.currentEditor().map { self.window?.firstResponder === $0 } ?? false
            if !inSearch, !self.worktree.field.isFocused { self.focus() }
        }
        worktree.onBranch = { [weak self] text in self?.palette.setBranch(text) }
        worktree.onSubmit = { [weak self] in self?.activate(clickCount: 2, force: true) }
        worktree.onCancel = { [weak self] in self?.focus() }
        list.onScrollEdges = { [weak self] above, below in
            self?.topDivider.setVisible(above)
            self?.accountsDivider.setVisible(below)
        }
        list.onClickRow = { [weak self] i, clicks in self?.rowClicked(i, clickCount: clicks) }
        list.onAccessory = { [weak self] i in self?.page.accessory(i); self?.sync() }
        NotificationCenter.default.addObserver(self, selector: #selector(loginsChanged), name: AccountLogin.didChange, object: nil)
        list.onHoverRow = { [weak self] i in self?.rowHovered(i) }
        list.onContextRow = { [weak self] i, anchor in self?.showContextMenu(row: i, anchor: anchor) }
        wirePalette()
        wantsLayer = true
        buildCards()
        if let resumeProject { showResume(for: resumeProject) } else { applyPage() }
    }

    private func wirePalette() {
        palette.onStart = onStart
        palette.onChooseFolder = onChooseFolder
        palette.onNewProject = onNewProject
        palette.onJump = { [weak self] id in self?.onJump?(id) }
        palette.onResume = { [weak self] a, id, f in self?.onResume?(a, id, f) }
        palette.onResumeList = { [weak self] folder in self?.showResume(for: folder) }
        palette.onChange = { [weak self] in self?.pageDataChanged() }
        palette.onBusyChange = { [weak self] in self?.sync(scroll: false) }
        palette.isActive = { [weak self] in self?.isUp ?? false }
        palette.onError = { [weak self] message in
            guard let window = self?.window else { return }
            MToast.show(message, symbol: "exclamationmark.triangle", in: window, duration: 5)
        }
    }

    /// Makes this (closed) launcher a fresh one, as `init` would, keeping its views. A host that keeps
    /// the content between opens and calls this instead of building a new one skips creating ~40 views
    /// and re-drawing the rows, cards and buttons whose content didn't change: each of those has its own
    /// CPU backing store, so a reused launcher's first frame costs a fraction of a new one's. Callbacks
    /// stay as they were set.
    func reset(data: LauncherData, project: String? = nil, resumeProject: String? = nil) {
        self.data = data
        palette = LauncherPalette(data: data, project: project ?? resumeProject)
        resumeOnly = resumeProject != nil
        resume = nil
        paletteQuery = ""
        search.stringValue = ""
        frozenHeight = nil
        loadingShown = false
        drewOnce = false
        firstDrawAt = nil
        lastHighlight = nil
        hoverTab = nil
        setCommandHeld(false)
        wirePalette()
        buildCards()
        list.resetScroll()
        if let resumeProject { showResume(for: resumeProject) } else { applyPage() }
        needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) } }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    // MARK: API

    /// Adds a folder from "Choose folder…" (NSOpenPanel) and selects it.
    func add(folder: String) {
        if resume != nil { goBack(force: true) }
        // An issue waiting for its folder starts there (G7).
        if palette.startPendingIssue(in: folder) { sync(); return }
        search.stringValue = ""
        palette.add(folder: folder)
        sync()
        focus()
    }

    /// Re-reads the data (the live snapshot changed while open). Keeps query and selection.
    func reloadData() {
        palette.reload()
        buildCards()
        sync()
    }

    /// An account's login expired or works again: the cards and the button say so. The choice stays the user's.
    @objc private func loginsChanged() { if isUp { sync(scroll: false) } }

    /// Opens the resume list for `folder` (⌘R, "Resume ⌘R" on a row).
    func showResume(for folder: String) {
        if resume == nil { paletteQuery = search.stringValue }
        let r = ResumePage(data: data, folder: folder)
        r.onResume = { [weak self] a, id, f in
            self?.data.setLastAccount(a.id, for: f)
            self?.onResume?(a, id, f)
        }
        r.onJump = { [weak self] id in self?.onJump?(id) }
        r.onBack = { [weak self] in self?.goBack() }
        r.onChange = { [weak self] in self?.pageDataChanged() }
        resume = r
        search.stringValue = ""
        applyPage()
        scheduleLoadingState()
        focus()
    }

    /// Nothing typed: a second ⌘K closes the launcher instead of refocusing it (review r5 finding 34).
    var isQueryEmpty: Bool { search.stringValue.isEmpty }

    /// Puts the caret in the search field.
    /// Letters typed before it was there (in the sidebar's list).
    func type(_ text: String) {
        focus()
        search.field.currentEditor()?.insertText(text)
    }

    func focus() {
        guard window != nil else { return }
        search.focus()
        search.field.currentEditor()?.selectedRange = NSRange(location: search.field.stringValue.utf16.count, length: 0)
    }

    /// The height this content wants in a host at most `maxHeight` tall. Chosen once (and again only when
    /// the page changes in a way that must resize), so data arriving later never makes the sheet jump.
    /// The idle-time warm-up (MainWindowController.prewarmLauncherShow) draws the sheet in two turns:
    /// first without the list, then the list's rows.
    func setListHiddenForWarmup(_ hidden: Bool) { list.isHidden = hidden }

    func preferredHeight(maxHeight: CGFloat) -> CGFloat {
        if let frozenHeight { return min(frozenHeight, maxHeight) }
        let minList = DT.Size.row * 6, maxList = DT.Size.row * 12
        var natural = page.naturalListHeight
        // A resume-only sheet opens before its list is read. Size it from the sessions the last ⌘K scan already
        // holds for this folder (instant, no disk) and keep that size: waiting for the real count made the sheet
        // jump from 8 rows to 6–12 and recentre when the list landed.
        if resumeOnly, let r = resume, r.isLoading, let n = cachedResumeCount(for: r.folder) {
            natural = DT.Size.sectionHeader + CGFloat(max(2, n)) * DT.Size.row
        }
        let list = snapped(max(minList, min(maxList, natural)), min: minList)
        let h = chromeHeight + list
        if !(resume?.isLoading ?? false) || resumeOnly { frozenHeight = h }
        return min(h, maxHeight)
    }

    /// How many past sessions the cached recents hold for `folder`; nil when it can't say.
    private func cachedResumeCount(for folder: String) -> Int? {
        guard data.hasCachedRecentSessions else { return nil }
        let want = (folder as NSString).standardizingPath
        let n = data.cachedRecentSessions.reduce(0) { $0 + (($1.cwd as NSString).standardizingPath == want ? 1 : 0) }
        return n > 0 ? n : nil   // none in the newest 400 says nothing about an older project
    }

    /// When the list is taller than `target`, end it on the last whole row that fits (never right after a
    /// section header), so the sheet doesn't open on a sliver of a cut-off row.
    private func snapped(_ target: CGFloat, min minimum: CGFloat) -> CGFloat {
        let items = page.expectedItemHeights
        guard items.reduce(0, { $0 + $1.height }) > target else { return target }
        var y: CGFloat = 0, best: CGFloat = 0
        for it in items {
            y += it.height
            if y > target { break }
            if it.isRow { best = y }
        }
        return best >= minimum ? best : target
    }

    override var intrinsicContentSize: NSSize { NSSize(width: Self.width, height: preferredHeight(maxHeight: availableHeight)) }
    override var fittingSize: NSSize { intrinsicContentSize }

    private var availableHeight: CGFloat {
        (window?.contentView?.bounds.height ?? DT.Space.s32 * 25) - DT.Space.s24 * 4
    }

    // MARK: geometry

    private var searchH: CGFloat { DT.Size.headerBar }
    private var footerH: CGFloat { DT.Size.headerBar }
    private var cardH: CGFloat { DT.Space.s12 * 2 + DT.Size.avatar + DT.Space.s8 * 2 + DT.Size.progress + DT.Space.s16 }
    private var columns: Int { cards.count == 4 ? 2 : max(1, min(cards.count, 3)) }
    private var cardRows: Int { max(1, (cards.count + columns - 1) / columns) }
    /// The "Run on" block: hairline, 4, header 28, cards, 16. The hairline closes the scrolling list, so a
    /// row cut off at its bottom reads as scrolled rather than misplaced (review r1 P3-29).
    private var accountsH: CGFloat {
        guard page.showsAccounts else { return 0 }
        return DT.Space.hairline + DT.Space.s4 + DT.Size.sectionHeader + CGFloat(cardRows) * cardH + CGFloat(cardRows - 1) * DT.Space.s8 + DT.Space.s16
    }
    private var chromeHeight: CGFloat {
        searchH + DT.Space.hairline + DT.Space.s8 * 2 + accountsH + DT.Space.hairline + footerH
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let pad = DT.Space.s8
        var x = pad
        back.isHidden = !page.showsBack
        if page.showsBack {
            let s = DT.Size.iconButton
            back.frame = NSRect(x: x, y: (searchH - s) / 2, width: s, height: s)
            x += s + DT.Space.s4
        }
        let cap = escCap.intrinsicContentSize
        escCap.frame = NSRect(x: w - DT.Space.s16 - cap.width, y: ((searchH - cap.height) / 2).rounded(), width: cap.width, height: cap.height)
        let fh = DT.Size.control
        search.frame = NSRect(x: x, y: (searchH - fh) / 2, width: escCap.frame.minX - DT.Space.s8 - x, height: fh)
        topDivider.frame = NSRect(x: 0, y: searchH, width: w, height: DT.Space.hairline)

        let footerTop = h - footerH
        let accTop = footerTop - DT.Space.hairline - accountsH
        let listTop = searchH + DT.Space.hairline + pad
        let listBottom = accTop - pad
        // The list runs to the sheet's edge (its knob runs there); its rows stop `pad` short of it, so they
        // keep the 8 pt list inset and their content ends 16 in, with the esc cap and the cards.
        list.trailingGutter = pad
        list.frame = NSRect(x: pad, y: listTop, width: w - pad, height: max(0, listBottom - listTop))

        runOn.isHidden = !page.showsAccounts
        accountsDivider.isHidden = !page.showsAccounts
        cards.forEach { $0.isHidden = !page.showsAccounts }
        if page.showsAccounts {
            accountsDivider.frame = NSRect(x: 0, y: accTop, width: w, height: DT.Space.hairline)
            let headerTop = accTop + DT.Space.hairline + DT.Space.s4
            runOn.frame = NSRect(x: pad, y: headerTop, width: w - pad * 2, height: DT.Size.sectionHeader)
            let cols = columns
            let side = DT.Space.s16
            let cw = ((w - side * 2 - CGFloat(cols - 1) * DT.Space.s8) / CGFloat(cols)).rounded(.down)
            for (i, c) in cards.enumerated() {
                let r = i / cols, col = i % cols
                c.frame = NSRect(x: side + CGFloat(col) * (cw + DT.Space.s8), y: headerTop + DT.Size.sectionHeader + CGFloat(r) * (cardH + DT.Space.s8),
                                 width: cw, height: cardH)
            }
        }
        layoutFooter()
    }

    private func layoutFooter() {
        let w = bounds.width, top = bounds.height - footerH
        let ch = DT.Size.control
        let y = top + (footerH - ch) / 2
        let pw = min(primaryButton.intrinsicContentSize.width, w / 2)
        primaryButton.frame = NSRect(x: w - DT.Space.s16 - pw, y: y, width: pw, height: ch)
        let cw = cancelButton.intrinsicContentSize.width
        cancelButton.frame = NSRect(x: primaryButton.frame.minX - DT.Space.s8 - cw, y: y, width: cw, height: ch)
        let hintsEnd = cancelButton.isHidden ? primaryButton.frame.minX : cancelButton.frame.minX
        hints.frame = NSRect(x: DT.Space.s16, y: top, width: max(0, hintsEnd - DT.Space.s16 * 2), height: footerH)
    }

    // MARK: state → views

    private func buildCards() {
        let accounts = palette.accounts
        if cards.map(\.account.id) != accounts.map(\.id) {
            cards.forEach { $0.removeFromSuperview() }
            cards = accounts.enumerated().map { i, a in
                let c = LauncherAccountCard(account: a)
                c.onClick = { [weak self] in
                    self?.palette.chooseAccount(i)
                    self?.sync()
                    self?.focus()
                }
                addSubview(c)
                return c
            }
            needsLayout = true
        }
    }

    /// The page changed (palette ↔ resume): placeholder, back button, size.
    private func applyPage() {
        search.field.placeholderAttributedString = NSAttributedString(string: page.placeholder,
                                                                      attributes: [.font: DT.font(.body), .foregroundColor: DT.muted])
        search.field.setAccessibilityLabel(page.placeholder)
        // The height stays frozen across palette ↔ resume (no jump); only a resume-only list that was
        // still loading settles once its count is known (preferredHeight doesn't freeze while loading).
        sync()
        needsLayout = true
        invalidateIntrinsicContentSize()
        var v = superview
        while let s = v { s.needsLayout = true; v = s.superview }
        onPreferredSizeChange?()
    }

    /// Pushes page state into the views. Called after every key, click and data change; it touches only
    /// the visible rows, the footer and the cards.
    func sync(scroll: Bool = true) {
        let p = page
        var shortcuts: [Int: Int] = [:]
        if commandHeld { for n in 1...9 { if let i = p.nthRow(n) { shortcuts[i] = n } } }
        list.emptyState = (resume?.isLoading == true && !loadingShown) ? nil : p.emptyState
        // Review r3 P3-23: a resume list's account chips start at a fixed leading edge.
        list.accountSlotLeading = p is ResumePage
        list.update(items: p.items, selected: p.selected, shortcuts: shortcuts)
        if scroll { list.ensureVisible(p.selected) }
        if primaryButton.title != p.primaryTitle { primaryButton.title = p.primaryTitle }
        primaryButton.isEnabled = p.primaryEnabled
        if cancelButton.title != p.cancelTitle { cancelButton.title = p.cancelTitle }
        // Review r3 P3-23: a resume list has the back arrow and Esc at the top; the footer doesn't repeat them.
        let hideCancel = p is ResumePage
        if cancelButton.isHidden != hideCancel { cancelButton.isHidden = hideCancel; needsLayout = true }
        hints.items = p.hints
        syncWorktree()
        if p.showsAccounts {
            for (i, c) in cards.enumerated() {
                c.limit = palette.limits.indices.contains(i) ? palette.limits[i] : nil
                c.note = palette.tag(i)
                c.isChosen = i == palette.accountIdx
                c.isExhausted = palette.exhausted(i)
                c.login = palette.login(i)
            }
        }
        layoutFooter()
        reportHighlight()
    }

    /// The worktree control follows the palette's selection (shown for projects and issues only).
    private func syncWorktree() {
        if resume == nil, let offer = palette.worktreeOffer {
            worktree.apply(on: palette.worktreeOn, available: offer.available, branch: palette.branch)
            if runOn.accessory !== worktree { runOn.accessory = worktree }
        } else if runOn.accessory != nil {
            runOn.accessory = nil
        }
        if worktree.widthChanged { worktree.widthChanged = false; runOn.needsLayout = true; runOn.needsDisplay = true }
    }

    private func reportHighlight() {
        let tab = hoverTab ?? (resume == nil ? palette.highlightedTab : nil)
        guard tab != lastHighlight else { return }
        lastHighlight = tab
        if let tab { onHighlightSession?(tab) }
    }

    private func pageDataChanged() {
        if resume != nil, frozenHeight == nil, resumeOnly {
            // The resume list sized itself while loading; settle once, now that the count is known.
            applyPage()
        } else {
            sync()
        }
    }

    private func scheduleLoadingState() {
        loadingShown = false
        // No spinners for things under ~100 ms (9b.6): the loading state appears only if the list is still empty then.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.resume?.isLoading == true else { return }
            self.loadingShown = true
            self.sync(scroll: false)
        }
    }

    // MARK: input

    /// A key is about to act on the lit row: when the pointer lights it, it becomes the selection first.
    /// True when that changed the selection.
    @discardableResult
    private func adoptPointerRow() -> Bool {
        guard let i = list.litByPointer else { list.keyUsed(); return false }
        page.select(i)
        list.keyUsed()
        sync(scroll: false)
        return true
    }

    private func queryChanged(_ q: String) {
        list.keyUsed()
        page.setQuery(q)
        sync()
    }

    private func activate(clickCount: Int, force: Bool = false) {
        page.activate(clickCount: clickCount, force: force)
        sync()
    }

    private func rowClicked(_ i: Int, clickCount: Int) {
        page.select(i)
        sync(scroll: false)
        page.activate(clickCount: clickCount)
        focus()
    }

    private func rowHovered(_ i: Int?) {
        var tab: UUID?
        if let i, resume == nil, page.items.indices.contains(i), let key = page.items[i].row?.key, key.hasPrefix("s:") {
            tab = UUID(uuidString: String(key.dropFirst(2)))
        }
        hoverTab = tab
        reportHighlight()
    }

    private func cancelPressed() {
        if resume != nil, !resumeOnly { goBack(); return }
        if let onCancel { onCancel() } else { search.field.currentEditor()?.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }
    }

    private func goBack(force: Bool = false) {
        guard resume != nil else { return }
        if resumeOnly && !force { onCancel?(); return }
        resume = nil
        search.stringValue = paletteQuery
        palette.setQuery(paletteQuery)
        applyPage()
        focus()
    }

    func controlTextDidChange(_ obj: Notification) {
        // MSearchField updates its clear button and calls onChange → queryChanged.
        search.controlTextDidChange(obj)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        handle(sel)
    }

    /// The list's keys, whether they come from the field editor or the self-test.
    @discardableResult
    func handle(_ sel: Selector) -> Bool {
        let p = page
        switch sel {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)), #selector(NSResponder.scrollPageDown(_:)),
             #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)):
            adoptPointerRow()
        case #selector(NSResponder.insertNewline(_:)):
            // Return on a row the pointer lights is a click on it: a project is picked (its accounts show), not
            // started sight unseen.
            if let i = list.litByPointer { list.keyUsed(); rowClicked(i, clickCount: 1); return true }
        default: list.keyUsed()
        }
        switch sel {
        case #selector(NSResponder.moveDown(_:)): p.move(1)
        case #selector(NSResponder.moveUp(_:)): p.move(-1)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): p.move(8)
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): p.move(-8)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)): p.move(-p.items.count)
        case #selector(NSResponder.moveToEndOfDocument(_:)): p.move(p.items.count)
        case #selector(NSResponder.insertTab(_:)): guard p.tab(1) else { return false }
        case #selector(NSResponder.insertBacktab(_:)): guard p.tab(-1) else { return false }
        case #selector(NSResponder.insertNewline(_:)): activate(clickCount: 2, force: true); return true
        case #selector(NSResponder.cancelOperation(_:)):
            if !search.stringValue.isEmpty {
                search.stringValue = ""
                queryChanged("")
                return true
            }
            if resume != nil, !resumeOnly { goBack(); return true }
            if resume == nil || resumeOnly, let onCancel { onCancel(); return true }
            return resume == nil ? false : p.cancel()
        default: return false
        }
        sync()
        return true
    }

    /// ⌘R and ⌘1–9 while the launcher has the keyboard. Window key equivalents run before the main menu's,
    /// so these win over the sidebar's ⌘1–9 while the sheet is up.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let window, let first = window.firstResponder as? NSView, first.isDescendant(of: self) else {
            return super.performKeyEquivalent(with: event)
        }
        return handleShortcut(event) || super.performKeyEquivalent(with: event)
    }

    func handleShortcut(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods == .command, let ch = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if ch == "r" {
            guard resume == nil else { return true }
            adoptPointerRow()
            palette.openResumeForSelection()
            return true
        }
        if ch == "p" {
            // T5: pin the selected project to the sidebar (or unpin it).
            guard resume == nil else { return false }
            adoptPointerRow()
            togglePin()
            return true
        }
        if ch == "b" {
            // G4: New worktree on / off for the selected project or issue.
            guard resume == nil else { NSSound.beep(); return true }
            palette.setWorktree(!palette.worktreeOn)
            sync(scroll: false)
            return true
        }
        if let n = Int(ch), (1...9).contains(n) {
            guard let i = page.nthRow(n) else { NSSound.beep(); return true }
            page.select(i)
            setCommandHeld(false)
            activate(clickCount: 2, force: true)
            return true
        }
        return false
    }

    func setCommandHeld(_ held: Bool) {
        guard held != commandHeld else { return }
        commandHeld = held
        sync(scroll: false)
    }

    // MARK: Pin (T5)

    /// Pins or unpins the selected project, with a one-line confirmation. Beeps when the selection isn't one.
    func togglePin() {
        guard let on = palette.togglePin() else { NSSound.beep(); return }
        sync(scroll: false)
        if let w = window { MToast.show(on ? "Pinned to the sidebar" : "Unpinned", symbol: on ? "pin" : "pin.slash", in: w) }
    }

    /// A project row's right-click menu: Pin / Unpin, and Resume… when it has past sessions. Selects the row first.
    func contextItems(forRow i: Int) -> [MMenuRow] {
        guard resume == nil, page === palette, palette.items.indices.contains(i),
              let r = palette.items[i].row, r.key.hasPrefix("p:") else { return [] }
        palette.select(i)
        sync(scroll: false)
        guard case .project(let p)? = palette.selectedKind else { return [] }
        let pinned = PinnedProjects.isPinned(p)
        var rows = [MMenuRow(pinned ? "Unpin project" : "Pin project", symbol: pinned ? "pin.slash" : "pin", shortcut: "⌘P") { [weak self] in
            self?.togglePin()
        }]
        if r.resumeAccessory {
            rows.append(MMenuRow("Resume…", symbol: "clock.arrow.circlepath", shortcut: "⌘R") { [weak self] in self?.palette.openResumeForSelection() })
        }
        return rows
    }

    private func showContextMenu(row i: Int, anchor: NSView) {
        let rows = contextItems(forRow: i)
        guard !rows.isEmpty else { return }
        MMenu(rows.map { .row($0) }, width: DT.Size.row * 7).present(from: anchor)
    }

    /// Open: in a window, and not inside a sheet that waits there hidden (MSheet `stays`).
    private(set) var isUp = false
    /// The host is drawing it ahead of its first opening: in the window, but not open.
    var isWaiting = false { didSet { upChanged() } }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); upChanged() }
    override func viewDidHide() { super.viewDidHide(); upChanged() }
    override func viewDidUnhide() { super.viewDidUnhide(); upChanged() }

    private func upChanged() {
        let up = window != nil && !isHiddenOrHasHiddenAncestor && !isWaiting
        guard up != isUp else { return }
        isUp = up
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor); self.flagsMonitor = nil }
        scriptTimer?.invalidate()
        scriptTimer = nil
        guard up else { return }
        if let file = Self.scriptFile {
            scriptTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.runScript(file) }
            }
        }
        // Holding ⌘ shows ⌘1…⌘9 on the first nine results.
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
            MainActor.assumeIsolated { self?.setCommandHeld(mods == .command) }
            return e
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isUp, let window = self.window else { return }
            if !((window.firstResponder as? NSView)?.isDescendant(of: self) ?? false) { self.focus() }
        }
    }

    // MARK: test-instance script

    /// Test instances only (`--debug-control` with MOCHI_LAUNCHER_SCRIPT=<file>): while the launcher is up, lines
    /// written to the file drive it as the keyboard would — `type <text>`, `cmd <key>`, `enter`, `esc`, `down`,
    /// `branch <name>`, `account <index>`, `state` (appends the palette's state to <file>.out). A test instance is never activated, so
    /// synthesised key events can't reach the search field.
    private static let scriptFile: String? = {
        guard CommandLine.arguments.contains("--debug-control") else { return nil }
        return ProcessInfo.processInfo.environment["MOCHI_LAUNCHER_SCRIPT"]
    }()
    private var scriptTimer: Timer?

    private func runScript(_ file: String) {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8), !text.isEmpty else { return }
        try? "".write(toFile: file, atomically: false, encoding: .utf8)
        for line in text.split(separator: "\n").map(String.init) {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let arg = parts.count > 1 ? parts[1] : ""
            switch parts.first {
            case "type": search.stringValue = arg; queryChanged(arg)
            case "enter": handle(#selector(NSResponder.insertNewline(_:)))
            case "esc": handle(#selector(NSResponder.cancelOperation(_:)))
            case "down": handle(#selector(NSResponder.moveDown(_:)))
            case "branch": palette.setBranch(arg); sync(scroll: false)
            case "context":
                // T5: `context <row n>` lists a row's right-click menu into <file>.out; `context <n> <title>` picks an item.
                let words = arg.split(separator: " ", maxSplits: 1).map(String.init)
                guard let n = words.first.flatMap(Int.init), let i = palette.nthRow(n) else { break }
                let items = contextItems(forRow: i)
                if words.count > 1, let hit = items.first(where: { $0.title == words[1] }) { hit.onClick?() }
                let out = "context row \(n): " + items.map(\.title).joined(separator: " | ") + "\n"
                if let h = FileHandle(forWritingAtPath: file + ".out") ?? { FileManager.default.createFile(atPath: file + ".out", contents: nil); return FileHandle(forWritingAtPath: file + ".out") }() {
                    h.seekToEndOfFile(); h.write(Data(out.utf8)); try? h.close()
                }
            case "account": palette.chooseAccount(Int(arg) ?? 0); sync(scroll: false)
            case "cmd":
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                                            characters: arg, charactersIgnoringModifiers: arg, isARepeat: false, keyCode: 0) { _ = handleShortcut(e) }
            case "state":
                let p = palette
                let rows = p.items.compactMap(\.row).map { "\($0.title) — \($0.subtitle ?? "")" + ($0.detail.map { " [\($0)]" } ?? "") }.joined(separator: "\n  ")
                let acct = p.accounts.indices.contains(p.accountIdx) ? p.accounts[p.accountIdx].name + (p.accounts[p.accountIdx].isPrimary ? "(primary)" : "") : "-"
                let out = "account=\(acct) primary=\(p.primaryTitle) enabled=\(p.primaryEnabled) worktree=\(p.worktreeOn) branch=\(p.branch) "
                    + "toggleShown=\(runOn.accessory === worktree) hints=\(p.hints.map(\.1))\n  \(rows)\n"
                if let h = FileHandle(forWritingAtPath: file + ".out") ?? { FileManager.default.createFile(atPath: file + ".out", contents: nil); return FileHandle(forWritingAtPath: file + ".out") }() {
                    h.seekToEndOfFile(); h.write(Data(out.utf8)); try? h.close()
                }
            default: break
            }
        }
    }

    // Clicks on the content's own background stay inside the sheet (the default would pass them up to
    // the host, which dismisses on outside clicks).
    override func mouseDown(with event: NSEvent) { focus() }
    override func rightMouseDown(with event: NSEvent) {}

    // Nothing to paint (the sheet's surface is the background), so no backing store: updateLayer only
    // marks the first frame for the show → first-frame measurement.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        guard !drewOnce else { return }
        drewOnce = true
        firstDrawAt = BenchProbe.now()
        BenchProbe.mark("launcher.firstDraw")
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { resume == nil ? "Launcher" : "Resume a session" }
}
