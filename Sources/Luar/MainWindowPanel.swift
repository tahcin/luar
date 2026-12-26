import AppKit

// The window's side of the side panel (from MainWindow.swift): its pages, the session it follows, and the ways in
// (git chip, Ship, a file to show).

extension MainWindowController {
    func updateInspector() {
        followRenderedAnswers()
        guard pane.panelOnScreen, isOpen else { return }
        // on its way out it keeps what it says
        if Look.paper, tabs.selected == nil { return }
        pane.sidePanel.setContext(sidePanelContext())
    }
    /// It is out of sight and there is no session: nothing is kept alive for it.
    func clearPanel() { pane.sidePanel.setContext(sidePanelContext()) }

    /// I1: rendered answers follow the selected session even while the panel is closed (they only read its
    /// transcript; a new one lights the dot on the Preview icon). Same values cost a comparison.
    func followRenderedAnswers() {
        let tab = tabs.selected
        let live = tab.flatMap { sessions.snapshot.session($0.id) }
        RenderedAnswers.shared.follow(tabId: tab?.id, transcript: live?.transcriptPath, cwd: live?.cwd ?? tab?.cwd,
                                      active: isOpen)
    }

    /// The selected session as the side panel sees it.
    private func sidePanelContext() -> SidePanelContext {
        let tab = tabs.selected
        let live = tab.flatMap { sessions.snapshot.session($0.id) }
        let isClaude = live?.isClaude ?? tab?.isClaude ?? false
        return SidePanelContext(tabId: tab?.id, cwd: live?.cwd ?? tab?.cwd, session: live,
                                account: live?.account ?? tab?.account, core: tab?.core, isClaude: isClaude)
    }

    /// Registers the side panel's pages (built on first show) and routes file opens to Preview.
    func setUpSidePanel() {
        let panel = pane.sidePanel
        // R5: the page tabs live in the title bar (HeaderBar), so the panel body starts at the top.
        panel.embedsTabStrip = false
        panel.onCurrentPageChange = { [weak self] _ in self?.refreshPanelTabs() }
        panel.onTabsChange = { [weak self] in self?.refreshPanelTabs() }
        // The side panel's width is remembered per session; it asks for it back when the session changes.
        panel.onWantsWidth = { [weak pane] w in pane?.setSidePanelWidth(w) }
        pane.stage.willAttach = { [weak self] in self?.applyBeforeAttach() }
        if Look.paper { registerPanelPages() } else { registerPages() }
        OpenRouter.showFile = { [weak self] url, line in self?.showInPanel(url, line: line) }
        // G2: the Ship chip in every header (the title bar's and each split pane's) opens the Ship sheet for
        // the session showing that folder.
        GitChips.onShip = { [weak self] cwd in self?.showShip(cwd: cwd) }
        ShipDebug.attach()
        GitPages.install()
    }

    /// Commands.pages has the same order: whoever changes one changes both (CommandChecks looks).
    private func registerPanelPages() {
        let panel = pane.sidePanel
        panel.onClose = { [weak self] in self?.setPanelOpen(false) }
        panel.register(PanelPages.all())
    }

    private func registerPages() {
        let panel = pane.sidePanel
        panel.register("details", title: "Details", symbol: "info.circle") { [weak self] in
            DetailsPage(usage: { self?.store.usage[$0.id] })
        }
        panel.register("preview", title: "Preview", symbol: "eye") { PreviewPage() }
        panel.register("files", title: "Files", symbol: "folder") { FilesPage() }
        panel.register("diff", title: "Diff", symbol: "plus.forwardslash.minus") { DiffPage() }
        panel.register("tasks", title: "Tasks", symbol: "gauge.with.dots.needle.33percent") { TasksPage() }
        // The order is the ⌥⌘ number; MainMenu's View menu lists the same six.
        panel.register("pr", title: "Pull request", symbol: PullRequestPage.symbol) { PullRequestPage() }
    }

    // MARK: Ship and the pull request page (G2, G3)

    /// The session a git header or the Ship button means: the selected one when it's in `cwd` (or no folder
    /// is given), else a session on screen in that folder, else any in it.
    private func gitContext(cwd: String?) -> SidePanelContext? {
        var tab = tabs.selected
        if let cwd, tab?.cwd != cwd {
            let shown = Set(pane.stage.shownTabIDs.compactMap { $0 })
            tab = tabs.tabs.first { $0.cwd == cwd && shown.contains($0.id) } ?? tabs.tabs.first { $0.cwd == cwd }
        }
        guard let tab else { return nil }
        let live = sessions.snapshot.session(tab.id)
        return SidePanelContext(tabId: tab.id, cwd: live?.cwd ?? tab.cwd, session: live, account: live?.account ?? tab.account,
                                core: tab.core, isClaude: live?.isClaude ?? tab.isClaude)
    }

    /// Opens the Ship sheet (G2) for the session in `cwd` (nil: the selected session).
    func showShip(cwd: String?) {
        guard let window, let ctx = gitContext(cwd: cwd) else { return }
        dismissLauncher(focus: false)
        GitShip.present(context: ctx, in: window) { [weak self] in
            if let id = ctx.tabId, self?.tabs.selectedID != id { self?.select(id) }
            self?.openPanelPage("pr")
        }
    }

    /// Before a page is chosen in a panel that isn't there: it learns which session it is about now. Otherwise it hears that
    /// only while it opens, takes it for a change of session, and shows the page that session had last instead of this one.
    func aimPanel() { if Look.paper, !panelOpen, tabs.selected != nil { pane.sidePanel.setContext(sidePanelContext()) } }

    /// Shows a side panel page, opening the panel if needed. Never closes it (unlike the icons' toggle).
    func openPanelPage(_ id: String) {
        aimPanel()
        pane.sidePanel.select(id)
        if !panelOpen { setPanelOpen(true) } else { refreshPanelTabs() }
    }

    /// Debug socket: shows a side panel page, optionally at a width.
    func showPanelPage(_ id: String, width: Double?) {
        aimPanel()
        pane.sidePanel.show(id)
        if !panelOpen { setPanelOpen(true) }
        if let width { pane.setSidePanelWidth(CGFloat(width)) }
        refreshPanelTabs()
        updateInspector()
    }

    /// Shows a file in the side panel's Preview page, opening the panel if it was closed.
    func showInPanel(_ url: URL, line: Int? = nil) {
        aimPanel()
        let page = pane.sidePanel.show("preview") as? PreviewPage
        if !panelOpen { setPanelOpen(true) }
        page?.open(url, line: line)
        refreshPanelTabs()
        updateInspector()
    }
}
