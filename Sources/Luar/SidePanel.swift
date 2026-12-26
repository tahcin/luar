import AppKit

// The right-hand side panel (spec 9a): one container beside the terminal with a small tab strip.
// Each feature is a page: Details (the inspector), Preview (R1/R1b), Files (R3), Diff (R4),
// Tasks (R7), Pull request (G3, GitPRPage.swift). Pages are created lazily on first show and told when they
// become hidden, so a closed or hidden page does no work at all (spec 6a).
//
// Spec 9b.2 "Side panel": the panel remembers its tab and width per session (keyed by the tab's id,
// falling back to the last tab and width used), opens by itself for previews (OpenRouter.showFile),
// Space gives Quick Look of the selected file (OpenRouter.quickLook), and the Tasks tab carries a badge
// when a background command finishes or fails while you're not looking at it (TaskResultWatcher).

/// One side-panel page as a tab, for whoever draws the tabs (the panel's own strip, or the window's title
/// bar once `embedsTabStrip` is false).
struct SidePanelTab: Equatable {
    let id: String
    let title: String
    /// SF Symbol name.
    let symbol: String
    /// The status dot on the tab (Tasks: a command finished or failed out of sight), nil for none.
    var badge: NSColor?
}

/// What the panel is looking at: the selected session.
struct SidePanelContext {
    var tabId: UUID?
    /// The session's folder (project root for Files/Diff).
    var cwd: String?
    var session: LiveSession?
    var account: Account?
    var core: TerminalCore?
    var isClaude: Bool
}

/// The side panel's one left edge (review r3 P2-2): the tab strip's first button, the page header's content
/// (so its title or dot sits on the 16 pt line of the list text), filter rows, segmented controls and cards
/// all start this far from the panel's hairline.
enum SidePanel {
    static let contentInset: CGFloat = DT.Space.s8
    /// The one right edge (SW-3): everything that doesn't scroll (toolbar rows, cards, footers) ends this far from
    /// the panel's trailing edge, where list rows and washes already end (the knob's band). Header accessories too.
    static let trailingInset: CGFloat = MScroll.reserve
    /// Card pages (Details, Tasks, Pull request) hold their cards this far from both sides (SW-4), and every page
    /// that ends in a card leaves this much under it (SW-7). Cards aren't lists: they take the 12 pt card padding.
    static let cardInset: CGFloat = DT.Space.s12
}

@MainActor
protocol SidePanelPage: AnyObject {
    /// Stable id: "details", "preview", "files", "diff", "tasks", "pr".
    var pageId: String { get }
    var title: String { get }
    /// SF Symbol for the tab strip.
    var symbolName: String { get }
    var view: NSView { get }
    /// True while this page is the one on screen. False: stop watching, timers, screencasts, playback.
    func setVisible(_ visible: Bool)
    /// The selected session changed (or its live data did; called at most ~4×/s).
    func setContext(_ context: SidePanelContext)
}

/// A page with a primary list the keyboard can move into ("Focus Side Panel"; review r5 finding 14).
@MainActor
protocol SidePanelFocusable: AnyObject {
    /// Makes the page's main list first responder; false when there is nothing to focus.
    func focusPrimary() -> Bool
}

/// Anything that wants to show a file or URL routes through here (R2 clickable paths, R3 explorer,
/// R4 diff rows). Web URLs always go to the external browser (spec 9a: never in-app).
@MainActor
enum OpenRouter {
    /// Set by MainWindowController: shows a local file in the Preview page.
    static var showFile: ((URL, _ line: Int?) -> Void)?

    static func open(_ target: OpenTarget) {
        switch target {
        case .web(let url):
            guard SafeOpen.isLink(url) else { return }
            MochiSettings.openWebLink(url)   // the browser chosen in Settings, default browser otherwise
        case .file(let url, let line):
            if let showFile { showFile(url, line) } else { SafeOpen.file(url) }
        }
    }

    /// Space on a selected file (spec 9b.2): toggles the system Quick Look panel for `urls`, starting at
    /// `index`. A list that moves its selection while the panel is open calls `quickLookFollow` so the panel
    /// follows. Hook for the Files page (and any other list with a file selection):
    ///
    ///     override func keyDown(with e: NSEvent) {
    ///         if e.keyCode == 49, let url = selectedFileURL { OpenRouter.quickLook([url]); return }
    ///         super.keyDown(with: e)
    ///     }
    ///     // after the selection changes:  OpenRouter.quickLookFollow([newURL])
    static func quickLook(_ urls: [URL], index: Int = 0, from view: NSView? = nil) {
        QuickLookBridge.shared.toggle(urls, index: index, window: view?.window ?? NSApp.keyWindow)
    }

    /// Keeps an open Quick Look panel on the list's new selection. Does nothing while the panel is closed.
    static func quickLookFollow(_ urls: [URL], index: Int = 0) {
        QuickLookBridge.shared.follow(urls, index: index)
    }

    /// True while the Quick Look panel is open (a list can let Esc close it first).
    static var isQuickLookOpen: Bool { QuickLookBridge.shared.isOpen }
}

enum OpenTarget: Equatable {
    case web(URL)
    case file(URL, line: Int?)
}

/// Hosts the pages and the tab strip. Owned by SessionPaneController; MainWindowController feeds it
/// the context and routes OpenRouter.showFile to the Preview page.
///
/// Tab model (R5, for the title bar): `tabs`, `currentId`, `select(_:)`, `isVisible`, `onCurrentPageChange`
/// and `onTabsChange` (badges, registration). With `embedsTabStrip = false` the panel draws no strip of its
/// own and its body starts at the top; the window renders the tabs (MTabStrip or icon buttons) from `tabs`.
///
/// Integration hooks (MainWindow):
/// - `onWantsWidth`: called with the width remembered for the session that just became selected; wire it
///   to `SessionPaneController.setSidePanelWidth`. The panel records widths itself from its own layout,
///   so a drag (or any other width change) is remembered for the selected session without more wiring.
/// - The Tasks badge needs nothing: `setContext` feeds TaskResultWatcher, which badges the strip.
@MainActor
final class SidePanelController: NSViewController {
    private var factories: [(id: String, make: () -> SidePanelPage)] = []
    private var items: [MTabStrip.Item] = []
    private var built: [String: SidePanelPage] = [:]
    private(set) var currentId: String?
    private var context = SidePanelContext(isClaude: false)
    private var visible = false
    private var strip = MTabStrip([])
    private let stripHost = NSView()
    private let body = NSView()

    /// The panel wants this width for the newly selected session (see the class comment).
    var onWantsWidth: ((CGFloat) -> Void)?

    // MARK: Tab model (R5)

    /// The pages in tab order, with their badges.
    var tabs: [SidePanelTab] {
        items.map { SidePanelTab(id: $0.id, title: $0.title, symbol: $0.symbol, badge: $0.id == "tasks" ? taskResults.badgeColor : nil) }
    }
    /// Same as `tabs` (the name the title-bar builder asked for).
    var pages: [SidePanelTab] { tabs }
    /// Same as `onCurrentPageChange` (the name the title-bar builder asked for).
    var onCurrentChange: ((String?) -> Void)? {
        get { onCurrentPageChange }
        set { onCurrentPageChange = newValue }
    }
    /// True while the panel is shown (⌥⌘I).
    var isVisible: Bool { visible }
    /// The current page changed (a click on a tab, OpenRouter opening Preview, a session switch restoring
    /// that session's page). Called after the page is on screen.
    var onCurrentPageChange: ((String?) -> Void)?
    /// `tabs` changed: a page registered or a badge came or went.
    var onTabsChange: (() -> Void)?
    /// False: the window draws the tabs (title bar) and the panel body starts at the top. Default true until
    /// the title-bar move lands.
    var embedsTabStrip = true { didSet { if embedsTabStrip != oldValue { applyStripMode() } } }

    /// A tab was picked from outside the panel (the title bar). Same as a click on the panel's own strip:
    /// shows the page, keeps the terminal's keyboard focus.
    func select(_ id: String) { userPicked(id) }

    /// "Focus Side Panel": the current page's main list takes the keyboard and keyboard navigation starts
    /// (the integrator binds it in MainMenu). False when the panel is hidden or the page has no list.
    @discardableResult
    func focusPrimary() -> Bool {
        guard visible, let page = currentId.flatMap({ built[$0] }) as? SidePanelFocusable else { return false }
        KeyboardNav.begin()
        return page.focusPrimary()
    }

    /// The same without the rings: the panel fills the window, so there is nothing else to type into.
    /// The keyboard to the tabs above the page.
    func focusTabs() -> Bool { visible && sheet?.head.tabs.focusSelected() ?? false }
    func focusPage() { if visible { _ = (currentId.flatMap { built[$0] } as? SidePanelFocusable)?.focusPrimary() } }

    // MARK: The new look (PanelPage.swift)

    private var sheet: PanelSheet?
    private var specs: [PanelPageSpec] = []

    /// The new look's pages, in the order of ⌥⌘1 to 6. Built when first shown, as today.
    func register(_ pages: [PanelPageSpec]) {
        specs = pages
        for p in pages {
            factories.append((p.id, p.make))
            items.append(MTabStrip.Item(id: p.id, title: p.title, symbol: p.icon))
        }
        sheet?.head.setPages(pages, selected: currentId)
        onTabsChange?()
        for name in [SessionTurns.didChange, DataSpine.didChange, PanelReader.didChange, .mochiRenderedAnswersChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.visible == true { self?.refreshCounts() } }
            }
        }
    }
    /// The panel covers the whole sheet. The window sets it before it lays out.
    var isWide = false { didSet { if isWide != oldValue { sheet?.head.isWide = isWide } } }
    /// The head's two buttons.
    var onWiden: (() -> Void)?
    var onClose: (() -> Void)?

    /// Asks every page's count again. The panel does it by itself when the session or the data changes; a page that
    /// knows more (a commit was made) calls it.
    func refreshCounts() {
        guard let head = sheet?.head else { return }
        for p in specs {
            head.setCount(p.count(context), for: p.id)
            head.setNews(visible && currentId == p.id ? nil : p.news(context), for: p.id)
        }
    }

    private var lastArrival = Date.distantPast
    /// A page's content comes in from the side it lies on; another session's from below. The terminal never moves.
    private func arrive(_ view: NSView, dx: CGFloat = 0, dy: CGFloat = 0, over seconds: TimeInterval) {
        guard Look.akari, visible else { return }
        view.superview?.layoutSubtreeIfNeeded()
        MMotion.arriveFrom(view, dx: dx, dy: dy, duration: seconds)
        MMotion.appear(view, duration: seconds)
    }

    /// Badges the Tasks tab when a background command finishes or fails out of sight.
    let taskResults = TaskResultWatcher.shared

    /// Registers a page by id; it's built the first time it's shown.
    func register(_ id: String, title: String, symbol: String, make: @escaping () -> SidePanelPage) {
        factories.append((id, make))
        items.append(MTabStrip.Item(id: id, title: title, symbol: symbol))
        rebuildStrip()
        onTabsChange?()
    }

    override func loadView() {
        if Look.akari {
            let s = PanelSheet()
            sheet = s
            view = s
            s.head.setPages(specs, selected: currentId)
            s.head.isWide = isWide
            s.head.onSelect = { [weak self] in self?.userPicked($0) }
            s.head.expand.onClick = { [weak self] in self?.onWiden?() }
            s.head.close.onClick = { [weak self] in self?.onClose?() }
            taskResults.onChange = { [weak self] in self?.refreshTasksBadge() }
            return
        }
        let v = BoxView(fill: DT.bg)
        view = v
        for sub in [stripHost, body] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        bodyBelowStrip = body.topAnchor.constraint(equalTo: stripHost.bottomAnchor, constant: DT.Space.s8)
        bodyAtTop = body.topAnchor.constraint(equalTo: v.topAnchor)
        NSLayoutConstraint.activate([
            stripHost.topAnchor.constraint(equalTo: v.topAnchor),
            stripHost.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            stripHost.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            stripHost.heightAnchor.constraint(equalToConstant: DT.Size.paneHeader),
            body.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        applyStripMode()
        rebuildStrip()
        taskResults.onChange = { [weak self] in self?.refreshTasksBadge() }
    }

    /// MTabStrip takes its items at init; pages register one by one, so the strip is rebuilt (cheap: a
    /// handful of icon buttons, only at start-up).
    private func rebuildStrip() {
        guard isViewLoaded, !Look.akari else { return }
        strip.removeFromSuperview()
        strip = MTabStrip(items, selected: currentId) { [weak self] id in self?.userPicked(id) }
        strip.translatesAutoresizingMaskIntoConstraints = false
        stripHost.addSubview(strip)
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: stripHost.topAnchor),
            strip.bottomAnchor.constraint(equalTo: stripHost.bottomAnchor),
            strip.leadingAnchor.constraint(equalTo: stripHost.leadingAnchor, constant: SidePanel.contentInset),
        ])
        refreshTasksBadge()
    }

    private var bodyBelowStrip: NSLayoutConstraint?
    private var bodyAtTop: NSLayoutConstraint?

    private func applyStripMode() {
        guard isViewLoaded, !Look.akari, let below = bodyBelowStrip, let top = bodyAtTop else { return }
        stripHost.isHidden = !embedsTabStrip
        below.isActive = embedsTabStrip
        top.isActive = !embedsTabStrip
    }

    private func userPicked(_ id: String) {
        show(id)
        // A tab click never takes the keyboard from the terminal (review r5 findings 3 and note 5).
        MFocus.backToTerminal(from: view)
    }

    /// Shows a page (building it on first use) and hides the previous one.
    @discardableResult
    func show(_ id: String) -> SidePanelPage? {
        _ = view
        guard let factory = factories.first(where: { $0.id == id }) else { return nil }
        remember(page: id)
        if currentId == id, let page = built[id] { return page }
        var focusWasInside = false
        let from = currentId.flatMap { c in factories.firstIndex { $0.id == c } }
        if let old = currentId.flatMap({ built[$0] }) {
            // Leaving a page that had the keyboard (the Files tree, a filter field): the terminal takes it.
            if let w = old.view.window {
                let fr = w.firstResponder
                if let v = fr as? NSView { focusWasInside = v.isDescendant(of: old.view) }
                if let ed = fr as? NSTextView, ed.isFieldEditor, let d = ed.delegate as? NSView { focusWasInside = d.isDescendant(of: old.view) }
            }
            old.setVisible(false)
            old.view.removeFromSuperview()
        }
        let page = built[id] ?? factory.make()
        built[id] = page
        currentId = id
        if let sheet {
            sheet.head.tabs.selectedID = id
            page.view.translatesAutoresizingMaskIntoConstraints = true
            page.view.frame = sheet.body.bounds
            page.view.autoresizingMask = [.width, .height]
            sheet.body.addSubview(page.view)
        } else {
            strip.selectedID = id
            pin(page.view, in: body)
        }
        page.setContext(context)
        if visible { page.setVisible(true) }
        if let from, let to = factories.firstIndex(where: { $0.id == id }), !switching { arrive(page.view, dx: to > from ? DT.Space.s6 : -DT.Space.s6, over: DT.Motion.tip) }
        taskResults.pageShown = visible && id == "tasks"
        if focusWasInside { MFocus.backToTerminal(from: view) }
        if Look.akari { refreshCounts() }
        onCurrentPageChange?(id)
        return page
    }

    func page(_ id: String) -> SidePanelPage? { built[id] }

    /// The panel itself shown or hidden (⌥⌘I). Hidden: the current page stops all work.
    func setVisible(_ v: Bool) {
        // Hidden while the keyboard was inside: the terminal takes it (finding 8).
        if !v, visible { MFocus.leaving(view) }
        visible = v
        if Look.akari { PanelReader.shared.show(v ? context.session : nil); refreshCounts() }
        if v, currentId == nil { show(rememberedPage(for: context.tabId)) }
        currentId.flatMap { built[$0] }?.setVisible(v)
        taskResults.pageShown = v && currentId == "tasks"
        if v { schedulePrewarm() }
    }

    // MARK: Prewarm

    private var prewarmQueued = false

    /// While the panel is open, builds the pages that aren't built yet and lays them out off-screen, one per
    /// run-loop turn, a moment after the panel appeared: the first switch to Files or Tasks then finds its
    /// views and constraints ready instead of paying for them in the click. Hidden pages stay idle (no
    /// watching, no timers); closing the panel still releases them (`releaseHiddenPages`).
    private func schedulePrewarm() {
        guard !prewarmQueued else { return }
        prewarmQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { self?.prewarmNext() }
        }
    }

    private func prewarmNext() {
        prewarmQueued = false
        guard visible, let next = factories.first(where: { built[$0.id] == nil }) else { return }
        let page = next.make()
        built[next.id] = page
        schedulePrewarm()
    }

    func setContext(_ c: SidePanelContext) {
        let switched = c.tabId != context.tabId
        switching = switched
        defer { switching = false }
        context = c
        if Look.akari { if visible { PanelReader.shared.show(c.session) }; refreshCounts() }
        taskResults.observe(c)
        if switched, let tab = c.tabId {
            // Per-session memory (spec 9b.2): this session's tab and width, else the last ones used.
            if visible || currentId != nil { show(rememberedPage(for: tab)) }
            widthTab = tab
            if !Look.akari, let w = memory.width(for: tab), abs(w - view.frame.width) > 0.5 { onWantsWidth?(w) }
        }
        // Only the shown page hears about it; others catch up when shown.
        let page = currentId.flatMap { built[$0] }
        page?.setContext(c)
        if switched, let page {
            // Going through sessions quickly (held down ⌥⌘↓) moves nothing.
            if Date().timeIntervalSince(lastArrival) > 0.2 { arrive(page.view, dy: page.view.superview?.isFlipped == true ? DT.Space.s6 : -DT.Space.s6, over: DT.Motion.fast) }
            lastArrival = Date()
        }
    }

    /// Closing the panel releases everything except the cheap Details page (spec 9a: torn down when closed)
    /// and Preview (V11 #20): its current file and back/forward history are state the user expects back,
    /// and hiding it already releases its heavy parts (Quick Look now, the web view after a grace period).
    func releaseHiddenPages() {
        for (id, page) in built where id != currentId && id != "details" && id != "preview" {
            page.setVisible(false)
            built[id] = nil
        }
    }

    // MARK: Per-session memory

    private let memory = SidePanelMemory()

    private func rememberedPage(for tab: UUID?) -> String {
        let id = tab.flatMap { memory.page(for: $0) } ?? UserDefaults.standard.string(forKey: "sidePanelPage")
        if let id, factories.contains(where: { $0.id == id }) { return id }
        return factories.first?.id ?? ""
    }

    private func remember(page id: String) {
        UserDefaults.standard.set(id, forKey: "sidePanelPage")
        if let tab = context.tabId { memory.set(page: id, for: tab) }
    }

    /// The session whose width the panel shows. Moves ahead of `context` when the window applies the
    /// next session's width before its terminal attaches (`willSwitch`), so that layout isn't recorded
    /// against the session being left.
    private var widthTab: UUID?

    /// V11 #8: a session switch is about to show `tab`. Returns its remembered width when it differs from
    /// the current one; the window applies it before the incoming terminal draws its first frame.
    func willSwitch(to tab: UUID) -> CGFloat? {
        widthTab = tab
        // The new look has one width for all sessions, kept by the window.
        if Look.akari { return nil }
        guard let w = memory.width(for: tab), abs(w - view.frame.width) > 0.5 else { return nil }
        return w
    }

    /// The panel's own width is the session's width: record it whenever layout settles on a new one
    /// (a drag on the handle, a restore through onWantsWidth, a debug `panel <id> <width>`).
    private var switching = false
    /// True while the window narrows the panel below the user's width to keep the terminal's minimum (QA C-1):
    /// that squeezed width isn't the session's choice, so it isn't recorded.
    var widthIsCapped = false

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.frame.width
        guard !Look.akari, visible, !view.isHidden, !widthIsCapped, w >= DT.Size.row * 4, let tab = widthTab ?? context.tabId else { return }
        memory.set(width: w, for: tab)
    }

    // MARK: Tasks badge

    private func refreshTasksBadge() {
        if Look.akari { refreshCounts() } else { strip.setBadge(taskResults.badgeColor, for: "tasks") }
        onTabsChange?()
    }
}

/// Tab and width per session, in UserDefaults ("sidePanelSessions": [tab uuid: [page, width, t]]).
/// Writes are coalesced to one per half second, off the main thread (each stores the whole dictionary, up to
/// 10 ms, and the first look at a session records its width); the oldest entries go past 200 sessions.
@MainActor
private final class SidePanelMemory {
    private static let key = "sidePanelSessions"
    private static let cap = 200
    private var entries: [String: [String: Any]]
    private var saveQueued = false

    init() {
        entries = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: [String: Any]] ?? [:]
    }

    func page(for tab: UUID) -> String? { entries[tab.uuidString]?["page"] as? String }
    func width(for tab: UUID) -> CGFloat? { (entries[tab.uuidString]?["width"] as? Double).map { CGFloat($0) } }

    func set(page: String, for tab: UUID) { update(tab) { $0["page"] = page } }

    func set(width: CGFloat, for tab: UUID) {
        guard self.width(for: tab).map({ abs($0 - width) > 0.5 }) ?? true else { return }
        update(tab) { $0["width"] = Double(width.rounded()) }
    }

    private func update(_ tab: UUID, _ change: (inout [String: Any]) -> Void) {
        var e = entries[tab.uuidString] ?? [:]
        change(&e)
        e["t"] = Date().timeIntervalSince1970
        entries[tab.uuidString] = e
        guard !saveQueued else { return }
        saveQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { self?.save() }
        }
    }

    private static let writer = DispatchQueue(label: "mochi.sidepanel.memory", qos: .utility)

    private func save() {
        saveQueued = false
        if entries.count > Self.cap {
            let oldest = entries.sorted { ($0.value["t"] as? Double ?? 0) < ($1.value["t"] as? Double ?? 0) }
            for (k, _) in oldest.prefix(entries.count - Self.cap) { entries[k] = nil }
        }
        nonisolated(unsafe) let entries = entries, key = Self.key   // plist values, never changed in place
        Self.writer.async { UserDefaults.standard.set(entries, forKey: key) }
    }
}

extension NSImage {
    /// A template symbol drawn in one colour (legacy pages still draw icons this way; components use
    /// MDraw.symbol).
    func tinted(_ color: NSColor) -> NSImage {
        let out = NSImage(size: size)
        out.lockFocus()
        draw(in: NSRect(origin: .zero, size: size))
        color.set()
        NSRect(origin: .zero, size: size).fill(using: .sourceAtop)
        out.unlockFocus()
        return out
    }
}

/// The Details page: the inspector (context, subagents, tasks, files changed, account usage).
@MainActor
final class DetailsPage: SidePanelPage {
    let pageId = "details"
    let title = "Details"
    let symbolName = "info.circle"
    let inspector = InspectorController()
    private let usage: (Account) -> Usage?
    var view: NSView { inspector.view }

    init(usage: @escaping (Account) -> Usage?) {
        self.usage = usage
        // Cards aren't lists: 12 from both sides and the bottom, like the card padding (SW-4). Their right edge is the
        // knob band's, 12 from the panel edge, as every list's (SW-3).
        let c = SidePanel.cardInset
        inspector.contentInsets = NSEdgeInsets(top: 0, left: c, bottom: c, right: c)
    }

    func setVisible(_ visible: Bool) { inspector.setVisible(visible) }

    func setContext(_ c: SidePanelContext) {
        inspector.show(session: c.session, isShell: !c.isClaude)
        // A plain shell spends no account, so it gets no usage block.
        let account = c.isClaude ? c.account : nil
        inspector.setUsage(account.flatMap(usage), account: account)
    }
}

extension Double {
    /// nil for 0, so `defaults.double(forKey:)` can fall back to a default with `??`.
    var nonZero: Double? { self == 0 ? nil : self }
}
