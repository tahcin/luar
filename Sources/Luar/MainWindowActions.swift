import AppKit

// What the main menu and its keys do in the window (from MainWindow.swift; the menu itself is MainMenu.swift).

extension MainWindowController {
    // MARK: Menu actions (MainMenu.swift)

    /// Every item of the new menu bar: the command is in its identifier. (The methods below are what most commands do,
    /// and what the items of today's menus call.)
    @objc func runCommand(_ sender: NSMenuItem) {
        if let c = MainMenu.command(of: sender.identifier) { Commands.run(c.id) }
    }

    @objc func newSession(_ sender: Any?) { showLauncher() }
    /// ⌘N (T3): the selected session's project home (a worktree session's is its repository's folder). With
    /// no session selected, the global launcher. Inside an open project home, ⌘N is the sheet's own "start".
    @objc func newSessionInProject(_ sender: Any?) {
        if let launcher { launcher.focus(); return }
        guard let cwd = tabs.selected?.cwd, !cwd.isEmpty else { showLauncher(); return }
        showProjectHome(ProjectHome.project(forCwd: cwd))
    }

    // MARK: New project (NewProject.swift)

    /// ⇧⌘N, the + beside "Projects", "New project…" in ⌘K.
    @objc func newProject(_ sender: Any?) { showNewProject() }

    @objc func newShellTab(_ sender: Any?) { startShell() }
    @objc func closeTab(_ sender: Any?) {
        if launcher != nil { dismissLauncher(focus: true); return }
        if sheetID != nil { dismissSheet(); return }
        if let id = tabs.selectedID { requestClose(id) } else { window?.performClose(sender) }
    }
    @objc func splitRight(_ sender: Any?) { split(.columns) }
    @objc func splitDown(_ sender: Any?) { split(.rows) }
    @objc func closeFocusedPane(_ sender: Any?) { closePane(at: stage.focusedIndex) }
    @objc func focusPreviousPane(_ sender: Any?) { focusPane(-1) }
    @objc func focusNextPane(_ sender: Any?) { focusPane(1) }
    @objc func equalizePanes(_ sender: Any?) { stage.equalize() }
    @objc func clearTerminal(_ sender: Any?) { tabs.selected?.core.clearScrollback() }
    /// ⌘F / ⌘G / ⇧⌘G go to whatever has the keyboard (findings 26 and 38): a side-panel page that can
    /// find (Preview) when focus is inside it, else the terminal. A real key already went through the page's
    /// own key equivalents before reaching the menu; a click on the menu item is forwarded to it here.
    @objc func findInTerminal(_ sender: Any?) {
        if panelHandlesFind("f", shift: false) { return }
        if Look.akari { stage.showFind(); return }
        tabs.selected?.core.showFind()
    }
    @objc func findNext(_ sender: Any?) {
        if panelHandlesFind("g", shift: false) { return }
        if Look.akari { stage.findStep(1); return }
        terminalFind(.next)
    }
    @objc func findPrevious(_ sender: Any?) {
        if panelHandlesFind("g", shift: true) { return }
        if Look.akari { stage.findStep(-1); return }
        terminalFind(.previous)
    }
    private func panelHandlesFind(_ ch: String, shift: Bool) -> Bool {
        guard pane.panelOnScreen, let w = window else { return false }
        let panel = pane.sidePanel.view
        let hovered = panel.bounds.contains(panel.convert(w.mouseLocationOutsideOfEventStream, from: nil))
        // ⌘F with the Files page hovered or focused puts the caret in its filter (only then: opening the
        // panel never takes the keyboard).
        if ch == "f", !shift, hovered || Self.focus(in: w, isInside: panel),
           pane.sidePanel.currentId == "files", let files = pane.sidePanel.page("files") as? FilesPage {
            files.focusFilter()
            return true
        }
        guard Self.focus(in: w, isInside: panel) || hovered,
              NSApp.currentEvent?.type != .keyDown,
              let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.command, .shift] : .command,
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                       characters: ch, charactersIgnoringModifiers: ch, isARepeat: false,
                                       keyCode: ch == "f" ? 3 : 5) else { return false }
        return pane.sidePanel.view.performKeyEquivalent(with: e)
    }
    private func terminalFind(_ action: NSFindPanelAction) {
        guard let core = tabs.selected?.core, let term = Self.terminalViews(in: core.view).first else { return }
        let item = NSMenuItem()
        item.tag = Int(action.rawValue)
        term.performFindPanelAction(item)
    }

    /// True when the window's keyboard focus (a field being edited counts as its field) is inside `view`.
    static func focus(in window: NSWindow, isInside view: NSView) -> Bool {
        var fr = window.firstResponder
        if let ed = fr as? NSTextView, ed.isFieldEditor, let d = ed.delegate as? NSResponder { fr = d }
        return (fr as? NSView)?.isDescendant(of: view) ?? false
    }

    @objc func showPanelPage(_ sender: NSMenuItem) {
        let tabs = pane.sidePanel.tabs
        guard tabs.indices.contains(sender.tag - 1) else { return }
        panelTabClicked(tabs[sender.tag - 1].id)
    }

    // Keyboard reach between the three areas (finding 14). Each starts keyboard navigation, so the moved
    // focus shows its ring.
    @objc func focusSidebar(_ sender: Any?) {
        focusAttempt += 1
        setSidebarOpen(true)
        if let akari { akari.sidebar.focusList(); return }
        sidebar.focusList()
    }
    @objc func focusSidePanel(_ sender: Any?) {
        if !panelOpen { setPanelOpen(true) }
        focusAttempt += 1
        focusPanelList(tries: 10, attempt: focusAttempt)
    }

    /// A page that just opened may still be filling its list (the Files tree loads off the main thread):
    /// try again every 50 ms for up to half a second, then beep; the keyboard stays with (or goes back to)
    /// the terminal, never nowhere.
    private func focusPanelList(tries: Int, attempt: Int) {
        guard attempt == focusAttempt, pane.panelOnScreen, let window else { return }
        if pane.sidePanel.focusPrimary() { return }
        guard tries > 0, pane.sidePanel.currentId != "details" else {
            // Nothing on the page takes the keyboard: its tabs do, and ← → go through them.
            if Look.akari, pane.sidePanel.focusTabs() { return }
            NSSound.beep()
            if window.firstResponder === window || window.firstResponder == nil { tabs.selected?.core.focus() }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated { self?.focusPanelList(tries: tries - 1, attempt: attempt) }
        }
    }
    @objc func focusTerminal(_ sender: Any?) {
        focusAttempt += 1
        if let page = akari?.page, tabs.selected == nil { _ = page.focusFirst(); return }
        tabs.selected?.core.focus()
    }
    /// Rename Session (finding 17): the selected session's row turns into a field.
    @objc func renameSession(_ sender: Any?) {
        setSidebarOpen(true)
        sidebar.renameSelected()
    }
    @objc func toggleGrouping(_ sender: Any?) { sidebar.toggleGrouping() }
    @objc func biggerText(_ sender: Any?) { MochiSettings.terminalFontSize += 1 }
    @objc func smallerText(_ sender: Any?) { MochiSettings.terminalFontSize -= 1 }
    @objc func actualSizeText(_ sender: Any?) { MochiSettings.terminalFontSize = 13 }

    // Spec 5.4: sessions in sidebar order.
    @objc func jumpToSession(_ sender: NSMenuItem) {
        let order = Look.akari ? Commands.onScreen(self) : sidebar.orderedTabIds
        guard sender.tag >= 1, sender.tag <= order.count else { return }
        select(order[sender.tag - 1])
    }
    @objc func nextSession(_ sender: Any?) { step(1) }
    @objc func previousSession(_ sender: Any?) { step(-1) }
    @objc func nextWaitingSession(_ sender: Any?) {
        if let id = attention.nextWaitingTab(after: tabs.selectedID) { select(id) }
    }
    private func step(_ delta: Int) {
        // With the new look, row by row what is on screen. (The numbers, ⌘1 to ⌘9, count the sessions alone: opening a shell
        // changes none of them.)
        let order = Look.akari ? Commands.hooks.steps?() ?? Commands.onScreen(self) : sidebar.orderedTabIds
        guard !order.isEmpty else { return }
        let i = tabs.selectedID.flatMap { order.firstIndex(of: $0) } ?? (delta > 0 ? -1 : 0)
        select(order[(i + delta + order.count) % order.count])
    }

    @objc func showSettings(_ sender: Any?) { presentSheet("settings") }
    @objc func showAccounts(_ sender: Any?) { presentSheet("accounts") }
    @objc func showActivity(_ sender: Any?) { presentSheet("activity") }
    @objc func showUsage(_ sender: Any?) { presentSheet("usage") }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(runCommand(_:)) { return MainMenu.validate(item, Commands.facts()) }
        switch item.action {
        case #selector(clearTerminal(_:)), #selector(findInTerminal(_:)), #selector(findNext(_:)), #selector(findPrevious(_:)):
            return !hasOverlay && tabs.selected != nil
        case #selector(showPanelPage(_:)):
            let tabs = pane.sidePanel.tabs
            guard tabs.indices.contains(item.tag - 1) else { item.isHidden = true; return false }
            let tab = tabs[item.tag - 1]
            item.title = tab.title
            item.state = panelOpen && pane.sidePanel.currentId == tab.id ? .on : .off
            return !hasOverlay
        case #selector(focusSidebar(_:)), #selector(focusSidePanel(_:)), #selector(focusTerminal(_:)):
            return isOpen && !hasOverlay
        case #selector(renameSession(_:)):
            return isOpen && !hasOverlay && tabs.selected != nil
        case #selector(splitRight(_:)), #selector(splitDown(_:)):
            return isOpen && !hasOverlay && tabs.selected != nil && stage.canSplit
        case #selector(closeFocusedPane(_:)), #selector(focusPreviousPane(_:)), #selector(focusNextPane(_:)),
             #selector(equalizePanes(_:)):
            return isOpen && !hasOverlay && stage.panes.count > 1
        case #selector(toggleGrouping(_:)):
            item.title = sidebar.grouping == .project ? "Group by Account" : "Group by Project"
            return true
        // While a sheet is up its own keys win (the launcher's ⌘1–9 and ⌘R): session navigation is off.
        case #selector(jumpToSession(_:)):
            return !hasOverlay && item.tag <= sidebar.orderedTabIds.count
        case #selector(nextSession(_:)), #selector(previousSession(_:)):
            return !hasOverlay
        case #selector(nextWaitingSession(_:)):
            return !hasOverlay && sessions.snapshot.waitingCount > 0
        case #selector(toggleSidebarPane(_:)):
            item.title = sidebarOpen ? "Hide Sidebar" : "Show Sidebar"
            return true
        case #selector(toggleInspectorPane(_:)):
            item.title = panelOpen ? "Hide Side Panel" : "Show Side Panel"
            return true
        default:
            return true
        }
    }
}
