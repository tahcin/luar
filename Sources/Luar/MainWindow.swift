import AppKit
import Combine
import SwiftTerm

/// The Luar Terminal window (spec 4, 5, 7): sidebar of open tabs | header + terminal stage.
///
/// Performance rules from spec 6a shape the structure: no blur or vibrancy, no animations, and only
/// the terminal views shown in the stage's panes (1–4, R8) are ever in the window. Every other core is
/// detached and removed from the hierarchy; it keeps parsing its pty and redraws once when shown again.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    /// Set by the app delegate; recent folders come from here. nil for screenshots.
    static weak var store: Store?
    private static var instance: MainWindowController?
    static var shared: MainWindowController {
        if let instance { return instance }
        let c = MainWindowController()
        instance = c
        return c
    }
    /// The window exists (so it may own sessions), without creating it.
    static var existing: MainWindowController? { instance }


    let tabs = TabsModel()
    /// Live sessions: Luar's tabs joined with every account's sessions/*.json (spec 5.2).
    let sessions = SessionStore()
    let store: Store
    let root = RootViewController()
    private let split = NSSplitViewController()
    let sidebar: SidebarController
    let pane = SessionPaneController()
    let sidebarItem: NSSplitViewItem
    /// What lies on the window's desk, and where (WindowDesk.swift); nil in the old look. `split`, `sidebar`'s view and `pane`'s are then
    /// never used: SheetFrame holds the stage and the side panel itself.
    private(set) var desk: WindowDesk?
    /// The ⌘K launcher's content while its sheet is open (Launcher.swift's sheet-ready LauncherContent).
    var launcher: LauncherContent?
    /// V3: the one open sheet (Settings, Accounts, Activity, Usage, New project, the launcher). The terminals
    /// stay in the window behind it; the sheet and its content are released when it closes.
    var openSheet: OpenSheet?
    /// The sheets the open one leads back to, one inside the other, the last one nearest (SheetHost, "The way back").
    var sheetRow: [SheetStep] = []
    /// One sheet takes the place of another in the row: the row stays.
    var sheetTurns = false
    /// The control the sheet being opened grows out of (`presentSheet(_:from:)`).
    var opensFrom: NSView?
    /// The open sheet's id ("settings", "launcher", "resume:/path", …), nil when none.
    var sheetID: String? { openSheet?.sheet == nil ? nil : openSheet?.id }
    /// The page shown in the open sheet, if it is Settings, Accounts or Activity.
    var currentPage: MainPage? { openSheet?.sheet == nil ? nil : openSheet?.keep as? MainPage }
    /// Present → first draw of the last sheet, for the debug socket's `sheet timing`.
    var lastSheetTiming = "none"
    /// The last sheet's content box, to check it is released on close (debug socket).
    weak var lastSheetBox: SheetBox?
    var lastSheetReleased: Bool { lastSheetBox == nil }
    var sheetAttachedAt: CFTimeInterval = 0
    var sheetReadyAt: CFTimeInterval = 0
    private(set) var attention: AttentionCenter!
    /// True between present() and the window closing. Cores are attached only while this is true.
    var isOpen = false

    private init() {
        BenchProbe.mark("window.init.begin")
        // Screenshots run without the app delegate's Store.
        store = Self.store ?? Store()
        tabs.sessions = sessions
        sidebar = SidebarController(store: store, sessions: sessions, tabs: tabs)
        sidebarItem = NSSplitViewItem(viewController: sidebar)
        BenchProbe.mark("window.init.sidebar")
        let window = LuarWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: true)
        super.init(window: window)
        BenchProbe.mark("window.init.nswindow")

        window.title = AppName.shown
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.backgroundColor = DT.look(DT.bg, DT.desk)
        window.minSize = NSSize(width: 760, height: 480)
        window.delegate = self
        // R5: one 52 pt title bar: the lights centre on the header row's line (LuarWindow).
        window.trafficLightLine = DT.look(DT.Size.headerBar / 2, SideTopRow.line)
        if Look.paper { window.trafficLightX = DT.Space.s12 }

        // A plain item, not `sidebarWithViewController`: sidebar items get a vibrancy material
        // (and on newer macOS a floating glass panel), which spec 6a rules out.
        split.splitView = HairlineSplitView()
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        sidebarItem.minimumThickness = 260
        sidebarItem.maximumThickness = 260
        sidebarItem.canCollapse = true
        sidebarItem.holdingPriority = NSLayoutConstraint.Priority(260)
        let paneItem = NSSplitViewItem(viewController: pane)
        paneItem.minimumThickness = 440
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(paneItem)

        root.view.frame = NSRect(x: 0, y: 0, width: 1280, height: 820)
        if Look.paper { root.addChild(pane.sidePanel) } else { root.embed(split) }
        // R5: the sidebar toggle sits right after the traffic lights, over the sidebar's empty top row or,
        // collapsed, at the start of the header; always on screen so a hidden sidebar has a way back
        // (review r5 finding 15). Positioned in alignToTrafficLights.
        sidebarToggle.onClick = { [weak self] in self?.toggleSidebarPane(nil) }
        if !Look.paper { root.view.addSubview(sidebarToggle) }
        BenchProbe.mark("window.init.views")
        root.onAppearanceChange = { [weak self] in self?.applyTheme() }
        window.contentViewController = root
        BenchProbe.mark("window.init.content")
        window.setContentSize(NSSize(width: 1280, height: 820))
        window.center()
        window.setFrameAutosaveName("LuarWindow")
        BenchProbe.mark("window.init.window")

        // Synchronous on purpose: a selection must attach the new pane in the click's own turn, or the
        // commit shows an empty pane for a frame. TabsModel already throttles status/title changes.
        tabs.onChange = { [weak self] in self?.sync() }
        tabs.onFolderBlocked = { [weak self] folder in self?.restoredFolderBlocked(folder) }
        // V8: tabs shown in split panes count as on screen (never given background priority).
        tabs.visibleTabIDs = { [weak self] in Set(self?.pane.stage.shownTabIDs.compactMap { $0 } ?? []) }
        sidebar.onSelect = { [weak self] id in self?.select(id) }
        // V3: every option in the sidebar's menu opens as a sheet (Esc, the scrim or × closes it).
        sidebar.onOpenSheet = { [weak self] id in self?.presentSheet(id) }
        sidebar.onOpenPage = { [weak self] id in self?.presentSheet(id) }
        sidebar.onClose = { [weak self] id in self?.requestClose(id) }
        // T3: a project row's + (and its menu's "New Claude session") opens that project's home sheet; the
        // "New session ⌘K" row (no project) opens the global launcher.
        sidebar.onNewSession = { [weak self] path in
            if let path { self?.showProjectHome(path) } else { self?.showLauncher() }
        }
        sidebar.onNewProject = { [weak self] in self?.showNewProject() }
        sidebar.onResume = { [weak self] path in self?.showLauncher(resume: path) }
        sidebar.onResumeOutside = { [weak self] o in self?.startSession(account: o.account, folder: o.cwd, resume: o.sessionId) }
        sidebar.onAttachBackground = { [weak self] o in self?.attachBackground(o) }
        sidebar.isBackgroundOpen = { [weak self] job in
            guard let self, let id = self.attachedTabs[job], let t = self.tabs.tab(id) else { return false }
            return t.state != .exited
        }
        sidebar.onNewShell = { [weak self] path in self?.startShell(in: path) }
        sidebar.onRevealInFinder = { path in NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        pane.onNewSession = { [weak self] in self?.showLauncher() }
        pane.header.onPickPanelTab = { [weak self] id in self?.panelTabClicked(id) }
        pane.stage.onFocusTab = { [weak self] id in self?.select(id) }
        pane.stage.onClosePane = { [weak self] i in self?.closePane(at: i) }
        pane.stage.onOpenDiff = { [weak self] in self?.openDiffPage() }
        pane.stage.onResume = { [weak self] id in self?.resumeEnded(id) }
        pane.header.git.onOpenDiff = { [weak self] in self?.openDiffPage() }
        pane.banner.onNewSession = { [weak self] account in
            guard let self, let cwd = self.tabs.selected?.cwd else { return }
            self.startSession(account: account, folder: cwd)
        }

        setUpSidePanel()
        // Settings › terminal font size, and ⌘+/⌘− from anywhere, restyle every tab.
        fontWatch = NotificationCenter.default.addObserver(forName: .terminalFontChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyTheme() }
        }
        // V11 #19: Settings › interface text size restyles the whole window at once, not as things redraw.
        textSizeWatch = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] n in
            guard n.userInfo?["key"] as? String == LuarSettings.Key.uiTextSize.rawValue else { return }
            MainActor.assumeIsolated { self?.applyTextSize() }
        }
        pane.sidePanel.setVisible(pane.panelOnScreen)
        pane.onPanelShownChange = { [weak self] in self?.refreshPanelTabs(); self?.updateInspector() }
        answersWatch = NotificationCenter.default.addObserver(forName: .renderedAnswersChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPanelTabs() }
        }
        // The Settings switch turned rendered answers back on: follow the selected session again.
        answersSettingWatch = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] n in
            guard n.userInfo?["key"] as? String == LuarSettings.renderedAnswersKey else { return }
            MainActor.assumeIsolated { self?.followRenderedAnswers() }
        }
        if Look.paper {
            let a = WindowDesk(self)
            desk = a
            pane.sidePanel.onWiden = { [weak self] in if let self { self.setPanelWide(!self.panelWide) } }
            a.frame.frame = root.view.bounds
            a.frame.autoresizingMask = [.width, .height]
            root.view.addSubview(a.frame, positioned: .below, relativeTo: nil)
        }
        BenchProbe.mark("window.init.panel")
        attention = AttentionCenter(tabs: tabs, sessions: sessions)
        attention.watch(window: window)
        attention.onOpenTab = { [weak self] id in self?.present(); self?.select(id) }
        attention.sidebarOrder = { [weak self] in self?.desk?.sidebar.order ?? self?.sidebar.orderedTabIds ?? [] }
        BenchProbe.mark("window.init.attention")
        // Usage moves the limit banner; Store publishes it rarely (minutes apart).
        usageWatch = store.$usage.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            self.updateBanner()
            self.updateInspector()
            ProjectHome.current?.reloadData(outside: self.sessions.snapshot.outside)
        }
        // The store batches to ≤4/s; the inspector only redraws what changed.
        // Awake.swift: the Mac doesn't fall asleep while one of these sessions works.
        store.awake.auto.follow(sessions)
        sessionWatch = sessions.$snapshot.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            self.updateInspector()
            // Session ids and working state arrive here; the restore file follows them.
            self.scheduleRestoreSave()
            // T3: an open project home keeps "Running now" current (a comparison when nothing it shows moved).
            ProjectHome.current?.reloadData(outside: self.sessions.snapshot.outside)
        }
        BenchProbe.mark("window.init.watch")
        sync()
        BenchProbe.mark("window.init.end")
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Full screen, or on the way there: the window has no lights of its own.
    private(set) var lightsGone = false
    private var titleBarWatch: [NSObjectProtocol] = []
    private var usageWatch: AnyCancellable?
    private var fontWatch: NSObjectProtocol?
    private var answersWatch: NSObjectProtocol?
    private var answersSettingWatch: NSObjectProtocol?
    private var textSizeWatch: NSObjectProtocol?
    /// The UI text scale the window's labels were made at (`applyTextSize`).
    private var textScale = LuarSettings.uiTextSize.scale
    /// Background sessions opened in a tab here (`claude attach`): job id → tab, so a second click selects it.
    private var attachedTabs: [String: UUID] = [:]
    let sidebarToggle = MIconButton("sidebar.left", label: "Sidebar (⌃⌘S)")

    /// A test instance (`--debug-control`): it never activates Luar or takes the key window while
    /// another app is frontmost, so it can't catch keystrokes the person is typing elsewhere.
    static let isTestInstance = CommandLine.arguments.contains("--debug-control")
    private var sessionWatch: AnyCancellable?

    var theme: TerminalTheme {
        DT.terminalTheme(for: window?.effectiveAppearance ?? NSApp.effectiveAppearance)
    }

    // MARK: Showing and hiding

    /// Shows the window with whatever tabs it had (spec 5.5), as a regular app with a dock icon and menu.
    func present() {
        guard let window else { return }
        // r4 speed: already on screen, key, and the app active (a session start from the launcher, a
        // new shell, ⌘N): nothing to show. The ordering and activation calls are WindowServer round
        // trips inside the start's frame, and the caller's tab change syncs the window itself.
        if isOpen, window.isVisible, window.isKeyWindow, NSApp.isActive, !window.isMiniaturized { return }
        MetalWarmup.start()   // safe to repeat; a window first opened after launch warms Metal off-main
        // Rows registered this turn (tab restore) reach the sidebar before the window is ordered in: they're
        // in its first frame, and as a first fill they don't animate.
        sessions.publishPendingStructural()
        isOpen = true
        if Self.isTestInstance || AppCopy.opensBehind, !NSApp.isActive {
            // Behind the person's windows, never key: nothing typed elsewhere can land here.
            if LuarWindow.aside { window.setFrameOrigin(NSPoint(x: -6000, y: -4000)) }
            window.orderBack(nil)
            BenchProbe.mark("window.ordered")
        } else {
            if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
            window.makeKeyAndOrderFront(nil)
            BenchProbe.mark("window.ordered")
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        }
        sync()
        desk?.shown(true)
        alignToTrafficLights()
        if (window as? LuarWindow)?.snapshotMode != true {
            SheetPrewarm.scheduleOnce()
            resumeAfterClosed()
            scheduleIdleWarmups()
            mentionEarlierLogin()
        }
    }

    /// One-time costs that would otherwise land in the first ⌘K's frame (menu validation, the menu
    /// action's one-time setup, building the launcher): each runs in its own turn, starting once the
    /// launch's deferred work has drained and only while Luar's input has been quiet for half a
    /// second, so none lands on a keystroke.
    private var idleWarmupsScheduled = false
    private func scheduleIdleWarmups() {
        guard !idleWarmupsScheduled else { return }
        idleWarmupsScheduled = true
        let steps: [@MainActor (MainWindowController) -> Void] = [
            // The menu action first: AppKit throttles (usleeps ~20 ms in) a menu shortcut that follows
            // another menu item invocation too closely, so it goes as early as possible.
            { _ in BenchProbe.mark("warmup.action"); SheetPrewarm.warmMenuAction() },
            { _ in BenchProbe.mark("warmup.menu"); SheetPrewarm.warmMenuValidation() },
            { BenchProbe.mark("warmup.launcher"); $0.prewarmLauncher() },
            // T3: the project home's content, built once like the launcher's (it shares its classes).
            { wc in if Look.paper { Pages.prepare(wc, project: nil) } else { ProjectHome.prewarm() } },
            { wc in Pages.prepare(wc, project: wc.desk?.sidebar.data.projects.first?.path) },
            { BenchProbe.mark("warmup.show"); $0.prewarmLauncherShow(); BenchProbe.mark("warmup.show.end") },
        ]
        // The launcher show focuses a text field: it waits for the text-input warm-up (SwiftTermCore), so
        // the one-off TIS/ICU query runs alone in its turn and never on top of the sheet's.
        let needsTextInput = steps.count - 1
        var waits = 0
        func run(_ i: Int, after delay: TimeInterval) {
            guard i < steps.count else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !InputActivity.quiet(0.5) { run(i, after: 0.5); return }
                    if i == needsTextInput, !SwiftTermCore.textInputWarm, waits < 40 { waits += 1; run(i, after: 0.1); return }
                    steps[i](self)
                    run(i + 1, after: 0.05)
                }
            }
        }
        // r3 speed: start once the launch's deferred work has drained (LaunchPhase), not at a fixed
        // 2.5 s, and wait only for Luar's own input (InputActivity), not the whole Mac's: a ⌘K in the
        // first seconds found none of this done (67–260 ms). Still one step per turn.
        LaunchPhase.onSettled { run(0, after: 0.1) }
    }

    func windowWillClose(_ notification: Notification) {
        // Closing hides; sessions keep running. Detach so nothing draws, and leave the dock.
        isOpen = false
        desk?.shown(false)
        dismissLauncher(focus: false)
        dismissSheet()
        finishSlides()
        pane.detach()
        // (The preview keeps its Dock icon: with no menu bar item, that is the way back to its window.)
        if (window as? LuarWindow)?.snapshotMode != true, AppCopy.current != .preview { NSApp.setActivationPolicy(.accessory) }
        releaseWhileClosed()
    }

    // MARK: Footprint while closed (V15, spec 9b.8)

    /// Closing the window used to free only the terminals' Metal renderers (SwiftTermCore cools them) and
    /// sheets. What nobody can see goes too, none of it state the user would miss on reopening:
    /// - the side panel stops (its current page's watchers, timers and web views; the other
    ///   built pages are dropped; `present()` turns it back on and its pages show their last state);
    /// - the prebuilt launcher (rebuilt on a quiet turn after the window comes back, before a ⌘K);
    /// - after `spareGrace`, the spare login shell (no process of Luar's waits while it's closed; a
    ///   quick close and reopen keeps it).
    /// Scrollback is never trimmed for this: it's the user's history (the governor trims it only on
    /// critical pressure). Also at launch when tabs come back with the window closed (AppDelegate).
    func releaseWhileClosed() {
        pane.sidePanel.setVisible(false)
        pane.sidePanel.releaseHiddenPages()
        dropLauncher()
        ProjectHome.purge()
        Pages.forget()
        spareRelease?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isOpen else { return }
                self.tabs.spares.purge()
            }
        }
        spareRelease = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.spareGrace, execute: work)
    }

    /// How long a closed window keeps the spare shell (seconds). LUAR_SPARE_GRACE: shorter, for Bench.
    static let spareGrace: TimeInterval = ProcessInfo.processInfo.environment["LUAR_SPARE_GRACE"].flatMap(Double.init) ?? 5 * 60
    private var spareRelease: DispatchWorkItem?

    /// Back from `releaseWhileClosed`: the panel resumes and the spare and launcher come back in idle time.
    private func resumeAfterClosed() {
        spareRelease?.cancel(); spareRelease = nil
        if pane.panelOnScreen, !pane.sidePanel.isVisible { pane.sidePanel.setVisible(true) }
        if NSApp.isRunning { tabs.spares.keepWarm(configDir: nil) }
        guard idleWarmupsScheduled, reusableLauncher == nil else { return }
        // The first open's warm-ups already ran (scheduleIdleWarmups); only the launcher build is redone,
        // on a quiet turn like the first time.
        func build(after delay: TimeInterval) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isOpen else { return }
                    if !InputActivity.quiet(0.5) { build(after: 0.5); return }
                    self.prewarmLauncher()
                    ProjectHome.prewarm()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in MainActor.assumeIsolated { self?.parkLauncher() } }
                }
            }
        }
        build(after: 0.3)
    }

    /// Memory pressure (MemoryGovernor): the launcher's prebuild and the recent-sessions list it shows
    /// go (the next ⌘K rebuilds and rescans), and with the window closed, the spare shell.
    func releaseCaches() {
        if launcher == nil {   // never under an open launcher
            dropLauncher()
            LauncherRecents.shared.purge()
        }
        ProjectHome.purge()   // never under an open project home
        Pages.forget()   // the one on the sheet stays
        if !isOpen { tabs.spares.purge() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // The sidebar refreshes its ages itself on didBecomeKey (no timer, spec 6a).
        if let desk { desk.sidebar.refreshAges(); PinnedProjects.refreshExistence() }
        // Back from another app: the terminal takes the keyboard only if nothing else has it, so a field
        // you were typing in (Files filter, a rename, Preview's find bar) keeps its caret (finding 9).
        guard !hasOverlay, let window else { return }
        let fr = window.firstResponder
        if fr == nil || fr === window || (fr as? NSView)?.isHiddenOrHasHiddenAncestor == true { tabs.selected?.core.focus() }
    }

    func windowDidResignKey(_ notification: Notification) { desk?.sidebar.pointer(false) }
    /// Covered all over, minimised or on another desktop: nothing is watched or timed for it.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let desk, let window, isOpen else { return }
        desk.shown(window.occlusionState.contains(.visible) || Self.isTestInstance)
    }

    // In step with macOS's own movement: from its first moment there are no lights, and on the way back their place is free.
    func windowWillEnterFullScreen(_ notification: Notification) { lightsGone = true; alignToTrafficLights() }
    func windowWillExitFullScreen(_ notification: Notification) { lightsGone = false; watchTitleBar(false); alignToTrafficLights() }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { lightsGone = false; alignToTrafficLights() }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { lightsGone = true; alignToTrafficLights() }

    /// In full screen the lights come down with the menu bar, in a window of macOS's own that lies over ours. What it covers
    /// of the sidebar moves down from under it, and back.
    private func watchTitleBar(_ on: Bool) {
        titleBarWatch.forEach(NotificationCenter.default.removeObserver)
        titleBarWatch = []
        desk?.sidebar.covered = 0
        guard on, desk != nil else { return }
        for n in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeOcclusionStateNotification] {
            titleBarWatch.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let mine = self.window, let bar = mine.standardWindowButton(.closeButton)?.window, bar !== mine, note.object as? NSWindow === bar else { return }
                    let over = bar.isVisible && bar.occlusionState.contains(.visible) ? mine.frame.maxY - bar.frame.minY : 0
                    self.desk?.sidebar.covered = max(0, min(over, 80)).rounded()
                }
            })
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) { lightsGone = true; watchTitleBar(true); alignToTrafficLights() }
    func windowDidExitFullScreen(_ notification: Notification) {
        lightsGone = false
        (window as? LuarWindow)?.layoutTrafficLights()
        alignToTrafficLights()
    }

    /// A sheet or the launcher is in front of the terminals (they stay attached and visible behind it).
    var hasOverlay: Bool { launcher != nil || sheetID != nil || OnboardingView.current != nil || TourView.current != nil }

    func windowDidResize(_ notification: Notification) { alignToTrafficLights() }

    /// What the last sync() pushed to the sidebar, banner and side panel. A session switch or a title
    /// change during output only touches what moved (BENCH.md lead 2: select() used to reload the
    /// sidebar, banner, side panel and window title on every tabs change).
    private struct Synced: Equatable {
        var selection: UUID?
        var tabIDs: [UUID]
        var accountId: String?
        var cwd: String?
        var isClaude: Bool
    }
    private var synced: Synced?
    /// The incoming session's side panel width, applied by the stage's `willAttach` during this sync.
    private var pendingPanelWidth: CGFloat?
    /// The banner still has to follow this sync's selection or account (done in `willAttach` when attached).
    private var pendingBanner = false
    /// The side panel came or went with this sync (R-12): the panes take their new frames before the attach.
    private var pendingRelayout = false

    /// Stage `willAttach`: whatever changes the stage's size for the incoming session goes in now, between
    /// the outgoing terminal's detach and the incoming one's attach.
    func applyBeforeAttach() {
        if let desk { desk.beforeAttach(); return }
        var relayout = pendingRelayout
        pendingRelayout = false
        if let w = pendingPanelWidth {
            pendingPanelWidth = nil
            pane.setSidePanelWidth(w)
            relayout = true
        }
        if pendingBanner {
            pendingBanner = false
            let b = pane.banner, before = (b.isHidden, b.intrinsicContentSize.height)
            updateBanner()
            relayout = relayout || before != (b.isHidden, b.intrinsicContentSize.height)
        }
        // The panes get their new frames now, so the attach places the terminal at its final size.
        if relayout { pane.view.layoutSubtreeIfNeeded() }
    }

    func sync() {
        scheduleRestoreSave()
        if let desk { syncDesk(desk); return }
        let tab = tabs.selected
        let now = Synced(selection: tabs.selectedID, tabIDs: tabs.tabs.map(\.id), accountId: tab?.account?.id,
                         cwd: tab?.cwd, isClaude: tab?.isClaude ?? false)
        let was = synced
        synced = now
        // The sidebar follows SessionStore's snapshot by itself; from the tabs it only reads the selection.
        if was?.selection != now.selection || was?.tabIDs != now.tabIDs { sidebar.reload() }
        // V11 #8: the side panel width is per session. Applied between the old terminal's detach and the
        // new one's attach (stage.willAttach), so the incoming terminal draws its first frame at its final
        // size instead of reflowing right after it.
        if was?.selection != now.selection, let id = now.selection, pane.inspectorShown, isOpen {
            pendingPanelWidth = pane.sidePanel.willSwitch(to: id)
        }
        // V11 #17: the limit banner (above the stage) is decided before the attach too, for the same reason.
        pendingBanner = was?.selection != now.selection || was?.accountId != now.accountId
        // R-12: no side panel without a session; it comes back with the first one, laid out before the attach.
        if pane.hasSession != (tab != nil) {
            pane.hasSession = tab != nil
            pendingRelayout = true
        }
        // Sheets (V3) sit over the terminals, which stay on screen behind the scrim: still attached.
        pane.stage.apply(tabs: tabs, attached: isOpen)
        pendingPanelWidth = nil
        pendingRelayout = false
        pane.header.update(tab, split: pane.stage.panes.count > 1)
        scheduleGitTrack()
        refreshPanelTabs()
        if pendingBanner { pendingBanner = false; updateBanner() }
        if was != now { updateInspector() }
        scheduleTitle()
    }

    /// The new look: the sidebar, the panes' headers and the panel follow the data spine by themselves; from the tabs they
    /// need only which session is selected and what is open.
    private func syncDesk(_ desk: WindowDesk) {
        let tab = tabs.selected
        let now = Synced(selection: tabs.selectedID, tabIDs: tabs.tabs.map(\.id), accountId: tab?.account?.id, cwd: tab?.cwd, isClaude: tab?.isClaude ?? false)
        let was = synced
        synced = now
        if was?.selection != now.selection {
            // A question that stands open was about the other one: however the session changed, it is answered with no.
            MAsk.sessionChanged()
            if let id = now.selection { _ = pane.sidePanel.willSwitch(to: id) }
        }
        desk.beforeSync()
        pane.stage.apply(tabs: tabs, attached: isOpen)
        desk.afterSync()
        scheduleGitTrack()
        if was != now { updateInspector() }
        scheduleTitle()
    }

    /// G1: which repos are on screen and which sessions just finished a turn, after this turn (the header
    /// already showed the cached git state synchronously; git itself runs in the background). One per turn.
    private var gitTrackPending = false
    private func scheduleGitTrack() {
        guard !gitTrackPending else { return }
        gitTrackPending = true
        // After the switch's frame is out, not on the next turn of the same frame (V5: the worst switch was
        // 2–4 ms slower with G1). Tracking only decides which repos to refresh; a moment's delay is unseen.
        DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.quick) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.gitTrackPending = false
                GitStatusCenter.shared.track(tabs: self.tabs.tabs, visible: Set(self.pane.stage.shownTabIDs.compactMap { $0 }))
            }
        }
    }

    /// The restore file (TabRestore) is written off the switch turn: on a select its synchronous file
    /// write was most of an 81 ms stall in the switch bench. Coalesced to one write per 0.3 s.
    private var restoreSavePending = false
    private func scheduleRestoreSave() {
        guard !restoreSavePending else { return }
        restoreSavePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.restoreSavePending = false
                TabRestore.save(self)
            }
        }
    }

    /// The window title (Window menu, Mission Control) costs a Windows-menu rebuild and a CA flush on
    /// every set (BENCH.md: a 79 ms stall while streaming). Set after the frame, at most 4×/s, and only
    /// when it changed.
    private var titlePending = false
    private var titleSetAt: CFTimeInterval = 0
    private func scheduleTitle() {
        guard !titlePending else { return }
        titlePending = true
        let wait = max(0, 0.25 - (CACurrentMediaTime() - titleSetAt))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.titlePending = false
                let title = Look.paper ? self.tabs.selectedID.map { Commands.name($0, self) } ?? self.desk?.page?.title ?? AppName.shown
                    : self.tabs.selected.map { "\($0.shownTitle) — \(AppName.shown)" } ?? AppName.shown
                guard let window = self.window, window.title != title else { return }
                self.titleSetAt = CACurrentMediaTime()
                window.title = title
            }
        }
    }

    /// The traffic lights sit on the header row's line (LuarWindow.trafficLightLine); the sidebar's top
    /// row centres on them, the sidebar toggle follows them, and the header's crumb starts after the toggle
    /// when the sidebar is collapsed.
    func alignToTrafficLights() {
        guard let window else { return }
        (window as? LuarWindow)?.layoutTrafficLights()
        if let desk {
            // In full screen there are none, and what follows them takes their place.
            let end = lightsGone ? nil : window.standardWindowButton(.zoomButton).map { b in root.view.convert(b.bounds, from: b).midX + LuarWindow.lightSize / 2 }
            desk.sidebar.setLights(end: end, animated: true)
            return
        }
        let s = DT.Size.iconButton
        var line = DT.Size.headerBar / 2
        var toggleX = DT.Space.s12
        // In full screen the lights live in the hidden menu-bar strip: the toggle takes their place.
        if !window.styleMask.contains(.fullScreen), let close = window.standardWindowButton(.closeButton),
           let zoom = window.standardWindowButton(.zoomButton), let frameView = close.superview {
            let rect = root.view.convert(close.frame, from: frameView)
            line = root.view.isFlipped ? rect.midY : root.view.bounds.height - rect.midY
            sidebar.alignTopRow(centerFromTop: line)
            toggleX = root.view.convert(zoom.frame, from: frameView).maxX + DT.Space.s8
        }
        let toggle = NSRect(x: toggleX.rounded(), y: (line - s / 2).rounded(), width: s, height: s)
        if sidebarToggle.frame != toggle { sidebarToggle.frame = toggle }
        pane.header.leadingInset = sidebarItem.isCollapsed ? toggle.maxX + DT.Space.s12 : HeaderBar.crumbInset
    }

    func applyTheme() {
        let theme = self.theme
        for tab in tabs.tabs { tab.core.apply(theme) }
    }

    /// Every DT font already reads the scale, but labels keep the font they were made with and drawn views
    /// keep their measured layout. So labels on the type scale get the same style at the new scale, then the
    /// whole window re-measures, lays out and redraws once. Pages and sheets built later use the new scale.
    private func applyTextSize() {
        let new = LuarSettings.uiTextSize.scale, old = textScale
        guard new != old, let root = window?.contentView else { return }
        textScale = new
        let styles: [DT.TextStyle] = [.caption, .footnote, .body, .headline, .title]
        func restyle(_ font: NSFont) -> NSFont? {
            let base = font.pointSize / old
            guard let style = styles.min(by: { abs($0.size - base) < abs($1.size - base) }),
                  abs(style.size - base) < 0.6 else { return nil }
            let size = (style.size * new).rounded()
            return size == font.pointSize ? nil : NSFont(descriptor: font.fontDescriptor, size: size)
        }
        func walk(_ v: NSView) {
            if v is LuarTerminalView { return }   // the terminal has its own size
            if let f = v as? NSTextField, let font = f.font, let next = restyle(font) { f.font = next }
            v.invalidateIntrinsicContentSize()
            v.needsLayout = true
            v.needsDisplay = true
            v.subviews.forEach(walk)
        }
        walk(root)
        if let desk { desk.sidebar.restyle(); return }
        sidebar.reload()
        pane.header.update(tabs.selected, split: pane.stage.panes.count > 1)
        updateBanner()
    }

    // MARK: Sessions

    func select(_ id: UUID) {
        BenchProbe.mark("select.begin")
        if Look.paper { MAsk.sessionChanged() }
        dismissSheet()
        dismissLauncher(focus: false)
        tabs.select(id)
        tabs.selected?.core.focus()
        BenchProbe.mark("select.end")
    }

    /// Starts Claude for an account in a folder (spec 5.1). Missing Full Disk Access shows the setup
    /// card first instead of Claude dying with the misleading file-limit error (spec 6).
    func startSession(account: Account, folder: String, resume: String? = nil) {
        BenchProbe.mark("session.start.begin")
        present()
        dismissLauncher(focus: false)
        dismissSheet()
        Permissions.ensureAccess(to: folder) { [weak self] in
            guard let self else { return }
            LauncherDefaults.setLastAccount(account.id, for: folder)
            let needsLogin = AccountLogin.problem(for: account) != nil
            if needsLogin, resume == nil { FirstPrompt.queueLogin(for: folder) }
            let launch = Launch(kind: .claude(resume: resume), cwd: folder, configDir: account.isPrimary ? nil : account.dir.path)
            let tab = self.tabs.open(launch, account: account, theme: self.theme)
            self.tabs.select(tab.id)
            if needsLogin, resume != nil, let window = self.window {
                MToast.show("\(account.displayName) needs a login. Run /login before your next prompt.", symbol: "exclamationmark.triangle", in: window)
            }
            BenchProbe.mark("session.start.end")
        }
    }

    /// Opens a tab without showing the window or selecting it (tab restore at launch).
    @discardableResult
    func openTab(_ launch: Launch, account: Account?, start: Bool = true, helperSession: String? = nil, id: UUID? = nil,
                 restoring saved: TabRestore.Saved? = nil) -> UUID {
        tabs.open(launch, account: account, theme: theme, start: start, helperSession: helperSession, id: id, restoring: saved).id
    }

    /// A plain login shell, in the current tab's folder. `split` opens it in a new pane beside the
    /// focused one instead of replacing the focused pane's tab.
    func startShell(in folder: String? = nil, split: TerminalStage.Axis? = nil) {
        present()
        dismissLauncher(focus: false)
        dismissSheet()
        // A project's page is where the person is, whatever session was open before it (its button says "New shell here (⌘T)").
        var here: String?
        if Look.paper, case .project(let p)? = desk?.page?.place { here = p }
        let cwd = folder ?? here ?? tabs.selected?.cwd ?? Paths.home.path
        Permissions.ensureAccess(to: cwd) { [weak self] in
            guard let self else { return }
            let tab = self.tabs.open(Launch(kind: .shell, cwd: cwd, configDir: nil), account: nil, theme: self.theme)
            if let split, self.tabs.selected != nil, self.pane.stage.canSplit {
                self.pane.stage.insertPane(tabID: tab.id, axis: split)
            }
            self.tabs.select(tab.id)
            self.tabs.selected?.core.focus()
        }
    }

    /// QA A-6: the Resume bar on an ended Claude session: the same session, in the same tab, on its account.
    func resumeEnded(_ id: UUID) {
        if id != tabs.selectedID { select(id) }
        if restartFromNotice(id) { return }
        if tabs.resume(id) {
            tabs.tab(id)?.core.focus()
        } else if let w = window {
            MToast.show("Something is running in this tab. Resume once it's back at the prompt.",
                        symbol: "exclamationmark.triangle", in: w)
        }
    }

    /// ⌘W: asks first while Claude is mid-turn (working, or stopped on a question) or a command runs in a shell
    /// tab, since closing ends it. CloseCheck decides. `from`: the control it was chosen from; the question stands there.
    func requestClose(_ id: UUID, from view: NSView? = nil, looked: Bool = false) {
        guard let tab = tabs.tab(id), let window else { return }
        // It looks ended because its stream was lost. Its helper is asked first: one that still runs is shown again, and
        // closing it then asks as always.
        if let core = tab.core as? SwiftTermCore, core.cutOff, !looked, let session = core.helperSessionId {
            DispatchQueue.global(qos: .userInitiated).async {
                let found = Ptyd.look(up: session, patience: 4)
                DispatchQueue.main.async { [weak self, weak view] in
                    MainActor.assumeIsolated {
                        guard let self, self.tabs.tab(id) === tab else { return }
                        guard case .value(let info?) = found, info.alive, !info.attached else { return self.requestClose(id, from: view, looked: true) }
                        self.tabs.reattach(id, session: session)
                        self.warn("It was still running, so it is back. Close it again if you want to end it.")
                    }
                }
            }
            return
        }
        if let desk {
            Ask.beforeClosing(tab, from: view, in: window) { [weak desk] in desk?.close([id]) }
            return
        }
        guard LuarSettings.warnBeforeClosingBusy, let busy = CloseCheck.busy(tab) else { close(id); return }
        let alert = NSAlert()
        alert.messageText = "Close “\(tab.displayTitle)”?"
        alert.informativeText = CloseCheck.message(busy)
        alert.addButton(withTitle: "Close Tab")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { self?.close(id) }
        }
    }

    private func close(_ id: UUID) {
        if let tab = tabs.tab(id) { ClosedSessions.note(tab, title: Commands.name(id, self)) }
        // In a split, focus moves to the neighbouring pane and the closing tab's pane goes away
        // (TabsModel's next tab would otherwise take over the closing pane).
        if let next = pane.stage.tabToSelectBeforeClosing(id) { tabs.select(next) }
        tabs.close(id)
    }

    // MARK: Split panes (R8)

    /// The stage of 1–4 panes; TabsModel.selectedID is always its focused pane's tab.
    var stage: TerminalStage { pane.stage }

    /// ⌘D / ⇧⌘D: a new pane after the focused one. It shows the next tab in sidebar order (after the
    /// focused tab, wrapping) that no pane shows yet, or a new shell in the focused tab's folder when
    /// every tab is already on screen.
    func split(_ axis: TerminalStage.Axis) {
        guard isOpen, !hasOverlay, stage.canSplit, let current = tabs.selectedID else { NSSound.beep(); return }
        defer { gridChanged() }
        let shown = Set(stage.shownTabIDs.compactMap { $0 })
        var order = sidebar.orderedTabIds
        for t in tabs.tabs where !order.contains(t.id) { order.append(t.id) }
        let start = order.firstIndex(of: current).map { $0 + 1 } ?? 0
        let rotated = order[start...] + order[..<start]
        // QA B-7: the stage keeps one axis; asking for the other one adds along it, and says so. (The fourth
        // pane makes a grid either way.)
        if stage.panes.count == 2, axis != stage.axis, let w = window {
            MToast.show(stage.axis == .columns ? "Splits stay side by side: added another column."
                                               : "Splits stay stacked: added another row.",
                        symbol: "rectangle.split.3x1", in: w)
        }
        if let next = rotated.first(where: { !shown.contains($0) && tabs.tab($0)?.state != .exited }) {
            stage.insertPane(tabID: next, axis: axis)
            select(next)
        } else {
            startShell(in: tabs.selected?.cwd, split: axis)
        }
    }

    /// ⌥⌘W or a pane's ×: the pane goes, its tab keeps running (detached, still in the sidebar).
    func closePane(at i: Int) {
        guard let next = stage.closePane(at: i) else { return }
        if next == tabs.selectedID { sync() } else { select(next) }
        gridChanged()
    }

    /// Debug socket (R8): every tab's core, whether its view is in the window, and its renderer.
    func debugAttachReport() -> String {
        tabs.tabs.map { t in
            let term = Self.terminalViews(in: t.core.view).first
            return "  tab \(t.id.uuidString.prefix(8)) inWindow=\(t.core.view.window != nil) termInView=\(term != nil) metal=\(term?.isUsingMetalRenderer ?? false)"
        }.joined(separator: "\n")
    }

    /// ⌘⌥← / ⌘⌥→: focus the previous or next pane (wrapping).
    func focusPane(_ delta: Int) {
        if let id = stage.tabID(focusDelta: delta) { select(id) }
    }

    /// Claude sessions that would die with the app. The quit check uses this.
    var workingCount: Int { tabs.tabs.filter(\.isWorking).count }
    /// Working sessions that end if Luar quits: in-process ones (M6 helper sessions keep running).
    var workingInProcessCount: Int { tabs.tabs.filter { $0.isWorking && !TabRestore.inHelper($0, self) }.count }

    // MARK: State of the window's other parts (SheetHost, MainWindowSlides, MainWindowActions)

    var launcherShowWarmed = false
    /// Kept between opens (see showLauncher); released when the window closes and under memory pressure
    /// (`releaseWhileClosed`, `releaseCaches`).
    var reusableLauncher: LauncherContent?
    /// The launcher's sheet, hidden in the window while closed: opening it again draws only what changed. (Taken out
    /// and put back, as until 2026-12-25, its forty views were all drawn again: about half of ⌘K's frame.)
    var launcherSheet: (sheet: MSheet, box: SheetBox)?

    var slides: [SlideSide: PaneSlide] = [:]

    /// Bumped by every focus shortcut, so a pending retry never overrides a later choice.
    var focusAttempt = 0
    /// The near-limit strip over the terminal (edge-cases card 02).
    private func updateBanner() {
        pane.banner.update(account: tabs.selected?.account, store: store)
    }

    // MARK: Background sessions (spec 9c.2 point 3)

    /// A background session (spec 9c.2 point 3) opens fully interactive in a Luar tab running
    /// `claude attach <id>` under its account. Closing the tab only detaches: the session keeps running
    /// (checked: SIGHUP to the attach client leaves the background session working).
    func attachBackground(_ o: OutsideSession) {
        guard let job = o.jobId else { return }
        if let id = attachedTabs[job], let t = tabs.tab(id), t.state != .exited { select(id); return }
        present()
        dismissLauncher(focus: false)
        dismissSheet()
        Permissions.ensureAccess(to: o.cwd) { [weak self] in
            guard let self else { return }
            // A login shell first (so PATH and the account's CLAUDE_CONFIG_DIR are set), then the attach
            // typed into it: when you detach (Ctrl+Z) the tab keeps a prompt in the session's folder.
            let launch = Launch(kind: .shell, cwd: o.cwd, configDir: o.account.isPrimary ? nil : o.account.dir.path)
            // QA B-3: tracked as the background session's Claude tab (its name and account), not a shell.
            let tab = self.tabs.open(launch, account: o.account, theme: self.theme,
                                     attachingClaude: o.name.isEmpty ? o.projectName : o.name)
            tab.core.send("command claude attach \(PtyHost.shellQuote(job))\r")
            self.attachedTabs[job] = tab.id
            self.tabs.select(tab.id)
            self.tabs.selected?.core.focus()
        }
    }

    func sidebarDebugAgentRows() -> String { sidebar.debugAgentRows() }

}

/// A window that can sit off screen and look key, for in-process screenshots only.
///
/// R5 title bar: the traffic lights sit on the header row's centre line (`trafficLightLine`), so the lights,
/// the sidebar toggle, the breadcrumb and the side-panel icons share one 52 pt row. AppKit puts the lights
/// at the top of a 28 pt title bar; this makes the title-bar container as tall as the header and centres the
/// buttons in it (what Electron's `trafficLightPosition` does). AppKit lays the title bar out again on
/// resizes, title changes, key changes and full screen; the buttons' frame-change notifications put them back.
final class LuarWindow: NSWindow {
    var snapshotMode = false
    /// LUAR_TEST_ASIDE=1: a test copy's window stands off the screen, not only behind the others.
    static let aside = MainWindowController.isTestInstance && ProcessInfo.processInfo.environment["LUAR_TEST_ASIDE"] != nil
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        snapshotMode || Self.aside ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
    override var isKeyWindow: Bool { snapshotMode || super.isKeyWindow }
    override var isMainWindow: Bool { snapshotMode || super.isMainWindow }

    /// Distance from the window's top to the traffic lights' centre; nil leaves AppKit's placement.
    var trafficLightLine: CGFloat? { didSet { if trafficLightLine != oldValue { watchTrafficLights(); layoutTrafficLights() } } }
    static let lightSize: CGFloat = 12, lightPitch: CGFloat = 20
    /// Where the first light starts, the round itself; nil leaves AppKit's places.
    var trafficLightX: CGFloat? { didSet { if trafficLightX != oldValue { layoutTrafficLights() } } }
    private var lightWatch: [NSObjectProtocol] = []
    private var layingOutLights = false

    private var lightButtons: [NSButton] {
        [.closeButton, .miniaturizeButton, .zoomButton].compactMap { standardWindowButton($0) }
    }

    private func watchTrafficLights() {
        guard lightWatch.isEmpty, let close = standardWindowButton(.closeButton), let container = close.superview?.superview else { return }
        for v in lightButtons + [container] as [NSView] {
            v.postsFrameChangedNotifications = true
            lightWatch.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: v, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.layoutTrafficLights() }
            })
        }
    }

    /// Puts the lights back on the line. Cheap and idempotent: frames are only set when they differ.
    func layoutTrafficLights() {
        guard !layingOutLights, let line = trafficLightLine, !styleMask.contains(.fullScreen),
              let close = standardWindowButton(.closeButton), let titlebar = close.superview,
              let container = titlebar.superview else { return }
        layingOutLights = true
        defer { layingOutLights = false }
        let height = (line * 2).rounded()
        var f = container.frame
        if abs(f.height - height) > 0.5 || abs(f.maxY - frame.height) > 0.5 {
            f.size.height = height
            f.origin.y = frame.height - height
            container.frame = f
        }
        if abs(titlebar.frame.height - height) > 0.5 { titlebar.frame = container.bounds }
        for (i, b) in lightButtons.enumerated() {
            // each has its own place: AppKit may have put back only some of them
            if let x = trafficLightX.map({ $0 + CGFloat(i) * Self.lightPitch - (b.frame.width - Self.lightSize) / 2 }), abs(b.frame.minX - x) > 0.25 { b.setFrameOrigin(NSPoint(x: x, y: b.frame.minY)) }
            let y = ((height - b.frame.height) / 2).rounded()   // centred: the same either way up
            if abs(b.frame.minY - y) > 0.5 { b.setFrameOrigin(NSPoint(x: b.frame.minX, y: y)) }
        }
    }

    override var title: String {
        didSet { layoutTrafficLights() }
    }
}

/// The 1 pt divider between sidebar and pane, in the hairline colour.
private final class HairlineSplitView: NSSplitView {
    override var dividerColor: NSColor { DT.line }
}

/// Holds the split view (sheets attach above it, V3). Reports appearance changes.
final class RootViewController: NSViewController {
    var onAppearanceChange: (() -> Void)?

    override func loadView() {
        let v = RootView()
        v.onAppearanceChange = { [weak self] in self?.onAppearanceChange?() }
        view = v
    }

    func embed(_ child: NSViewController) {
        addChild(child)
        pin(child.view, in: view)
    }
}

private final class RootView: BoxView {
    var onAppearanceChange: (() -> Void)?
    init() { super.init(fill: DT.bg) }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}
