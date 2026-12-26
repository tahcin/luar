import AppKit

// The window's sliding parts (from MainWindow.swift): folding the sidebar and the side panel, and what the title
// bar's page icons show.

extension MainWindowController {
    @objc func toggleSidebarPane(_ sender: Any?) { setSidebarOpen(!sidebarOpen) }

    func setSidebarOpen(_ open: Bool) {
        if let akari { akari.fold(!open); return }
        guard open != sidebarOpen else { return }
        // Hiding it while the keyboard is inside (the filter, the list, a rename): the terminal takes it, so
        // typing never goes nowhere (finding 8).
        let leaving = !open && window.map { Self.focus(in: $0, isInside: sidebar.view) || $0.firstResponder === $0 } == true
        if leaving, !hasOverlay { tabs.selected?.core.focus() }
        if reverseSlide(.sidebar, opening: open) { return }
        // Plain assignment (never animator(), which lays the window out on every frame); the slide is on layers.
        let apply = { [weak self] in
            guard let self else { return }
            self.sidebarItem.isCollapsed = !open
            self.alignToTrafficLights()
            self.root.view.layoutSubtreeIfNeeded()
        }
        guard slides[.sidebar] == nil, canSlide, let layer = sidebar.view.layer else { applyAtOnce(.sidebar, apply); return }
        SwiftTermCore.holdResizes(true)
        let openFrames: [NSRect], closedFrames: [NSRect], openCrumb: CGFloat, closedCrumb: CGFloat
        if open {
            // The layout goes to its end now; the sidebar slides in from the left edge and the cards and crumb
            // slide from where they were.
            closedFrames = pane.stage.paneWindowFrames()
            closedCrumb = pane.header.crumbWindowX
            apply()
            openFrames = pane.stage.paneWindowFrames()
            openCrumb = pane.header.crumbWindowX
        } else {
            // The sidebar slides out and the cards and crumb go to where the collapsed layout puts them; that
            // layout is applied once they're there.
            let shift = pane.view.convert(pane.view.bounds, to: nil).minX
            let stage = pane.stage.convert(pane.stage.bounds, to: nil)
            openFrames = pane.stage.paneWindowFrames()
            openCrumb = pane.header.crumbWindowX
            closedFrames = pane.stage.paneWindowFrames(stage: NSRect(x: stage.minX - shift, y: stage.minY,
                                                                     width: stage.width + shift, height: stage.height))
            closedCrumb = root.view.convert(sidebarToggle.frame, to: nil).maxX + DT.Space.s12
        }
        startSlide(.sidebar, PaneSlide(opening: open, from: open ? 1 : 0, layer: layer, travel: -sidebar.view.frame.width,
                                       open: openFrames, closed: closedFrames, crumb: closedCrumb - openCrumb,
                                       close: { [weak self] in
            guard let self else { return }
            self.sidebarItem.isCollapsed = true
            self.alignToTrafficLights()
            self.root.view.layoutSubtreeIfNeeded()
        }))
    }

    // MARK: Panel and sidebar slide (V11, spec 9b.7 "Panels and sidebar")
    //
    // During a slide the window always has the open layout, and layers carry the way to the closed one: opening
    // applies it at the start and slides in; closing slides out and applies the closed layout at the end. So a
    // toggle mid-slide only turns the layers round, from the fraction on screen (`PaneSlide.shown`), and lays
    // nothing out. The sidebar and the side panel slide independently (their offsets add up). The terminals keep
    // their grid while any slide runs (`slides` decides: SwiftTermCore.holdResizes(!slides.isEmpty)), so they
    // reflow once, when the last one ends, whatever the order of toggles. Reduce Motion, a hidden window or an
    // off-screen render: instant.

    enum SlideSide: String { case sidebar, panel }
    private static let slideKey = "mochi.panelSlide"

    private var canSlide: Bool { MMotion.canAnimate(pane.stage) && !MMotion.reduceMotion }

    /// Open, or on its way there: what a toggle flips, and what the menu and the title bar's icons show.
    var sidebarOpen: Bool { if let akari { return !akari.isFolded }; return slides[.sidebar]?.opening ?? !sidebarItem.isCollapsed }
    var panelOpen: Bool { if let akari { return akari.panelOpen }; return pane.panelOnScreen && slides[.panel]?.opening != false }

    private func startSlide(_ side: SlideSide, _ slide: PaneSlide) {
        var s = slide
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                // The window is gone: nothing is left to lay out, but terminals elsewhere must not stay held.
                if let self { self.finishSlide(side) } else { SwiftTermCore.holdResizes(false) }
            }
        }
        s.end = work
        s.started = CACurrentMediaTime()
        slides[side] = s
        let curve = s.opening ? DT.Motion.standard : DT.Motion.exit
        pane.stage.slidePanes(side.rawValue, open: s.open, closed: s.closed, from: s.from, to: s.to, curve: curve)
        if side == .sidebar { pane.header.slideCrumb(by: s.crumb, from: s.from, to: s.to, curve: curve) }
        MMotion.run(s.layer, "position.x", from: Double(s.travel * s.from), to: Double(s.travel * s.to), duration: DT.Motion.panel,
                    curve: curve, additive: true, hold: !s.opening, key: Self.slideKey)
        DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.panel, execute: work)
    }

    /// A toggle while `side` still slides: the same layers go back from where they are now. False when nothing
    /// slides, or it can't be reversed (motion switched off, a pane opened or closed meanwhile).
    private func reverseSlide(_ side: SlideSide, opening: Bool) -> Bool {
        guard var s = slides[side], canSlide, s.open.count == pane.stage.panes.count else { return false }
        guard s.opening != opening else { return true }
        s.end?.cancel()
        s.from = s.shown(offset: s.layer.presentation().map { $0.position.x - s.layer.position.x }, at: CACurrentMediaTime())
        s.opening = opening
        startSlide(side, s)
        return true
    }

    /// Ends a slide now: the layout reaches its end state in the same turn the held layers let go, so nothing
    /// jumps; then, with no other slide running, the terminals take their final size.
    private func finishSlide(_ side: SlideSide) {
        guard let s = dropSlide(side) else { return }
        if !s.opening { s.close() }
        SwiftTermCore.holdResizes(!slides.isEmpty)
        removeSlideLayers(side, s)
    }

    func finishSlides() {
        if let akari { akari.frame.finish(); return }
        finishSlide(.sidebar)
        finishSlide(.panel)
    }

    private func dropSlide(_ side: SlideSide) -> PaneSlide? {
        let s = slides.removeValue(forKey: side)
        s?.end?.cancel()
        return s
    }

    private func removeSlideLayers(_ side: SlideSide, _ s: PaneSlide) {
        pane.stage.endSlide(side.rawValue)
        if side == .sidebar { pane.header.endSlide() }
        s.layer.removeAnimation(forKey: Self.slideKey)
    }

    /// The instant path (QA C-6: one reflow here too). It replaces a slide of the same side still running.
    private func applyAtOnce(_ side: SlideSide, _ apply: () -> Void) {
        let s = dropSlide(side)
        SwiftTermCore.holdResizes(true)
        apply()
        SwiftTermCore.holdResizes(!slides.isEmpty)
        if let s { removeSlideLayers(side, s) }
    }

    /// ⌥⌘I: the side panel on its last-used page, or closed.
    @objc func toggleInspectorPane(_ sender: Any?) { setPanelOpen(!panelOpen) }

    /// A click on a title-bar page icon, or ⌥⌘1–6 (like the Claude app's Code tab): closed → open on that
    /// page; another page → switch; the page already showing → close. The icons answer in this turn; opening or
    /// closing slides the panel (setPanelOpen).
    func panelTabClicked(_ id: String) {
        let panel = pane.sidePanel
        if panelOpen, panel.currentId == id { setPanelOpen(false); return }
        aimPanel()
        // Pick the page first, so opening shows it straight away (not the remembered page for a frame).
        panel.select(id)
        if !panelOpen { setPanelOpen(true) } else { refreshPanelTabs() }
    }

    /// The git chip in a header (G1): the Diff page, opening the panel if needed. Never closes it.
    func openDiffPage() { openPanelPage("diff") }

    func setPanelOpen(_ open: Bool) {
        if let akari { akari.panel(open); return }
        let leaving = !open && window.map { Self.focus(in: $0, isInside: pane.sidePanel.view) } == true
        // Screenshots leave the saved choice alone.
        let remember = (window as? MochiWindow)?.snapshotMode != true
        // A sidebar on its way out is about to give the panel its room.
        if open, !pane.panelFits, !sidebarOpen { finishSlide(.sidebar) }
        if open, !pane.panelFits || !pane.hasSession {
            // C-1 / R-12: the choice is kept and the panel shows once there's room (or a session).
            finishSlide(.panel)
            pane.setInspectorShown(true, remember: remember)
            refreshPanelTabs()
            if !pane.panelFits, pane.hasSession, let w = window {
                MToast.show(Self.panelNoRoom, symbol: "arrow.left.and.right", in: w)
            }
            return
        }
        if reverseSlide(.panel, opening: open) {
            refreshPanelTabs()
            if open { updateInspector() } else if leaving, !hasOverlay { tabs.selected?.core.focus() }
            return
        }
        let panelView = pane.sidePanel.view
        guard slides[.panel] == nil, open != pane.inspectorShown, canSlide, let panelLayer = panelView.layer else {
            applyAtOnce(.panel) {
                pane.setInspectorShown(open, remember: remember)
                pane.view.layoutSubtreeIfNeeded()
            }
            refreshPanelTabs()
            updateInspector()
            if leaving, !hasOverlay { tabs.selected?.core.focus() }
            return
        }
        SwiftTermCore.holdResizes(true)
        let openFrames: [NSRect], closedFrames: [NSRect]
        if open {
            // The panel slides in from the window's edge while the cards narrow from where they were.
            closedFrames = pane.stage.paneWindowFrames()
            pane.setInspectorShown(true, remember: remember)
            refreshPanelTabs()
            updateInspector()
            pane.view.layoutSubtreeIfNeeded()
            openFrames = pane.stage.paneWindowFrames()
        } else {
            // The icons and the keyboard answer now; the panel slides out while the cards widen to where the
            // closed layout puts them, and that layout lands when they get there.
            if leaving, !hasOverlay { tabs.selected?.core.focus() }
            let stage = pane.stage.convert(pane.stage.bounds, to: nil)
            let panelRight = panelView.convert(panelView.bounds, to: nil).maxX
            openFrames = pane.stage.paneWindowFrames()
            closedFrames = pane.stage.paneWindowFrames(stage: NSRect(x: stage.minX, y: stage.minY,
                                                                     width: panelRight - stage.minX, height: stage.height))
        }
        startSlide(.panel, PaneSlide(opening: open, from: open ? 1 : 0, layer: panelLayer, travel: panelView.frame.width + DT.Space.s12,
                                     open: openFrames, closed: closedFrames, crumb: 0, close: { [weak self] in
            guard let self else { return }
            self.pane.setInspectorShown(false, remember: remember)
            self.refreshPanelTabs()
            self.updateInspector()
            self.pane.view.layoutSubtreeIfNeeded()
        }))
        if !open { refreshPanelTabs() }   // the icons go out as the panel leaves
    }

    static let panelNoRoom = "The window is too narrow for the side panel. It opens when there’s room."

    /// The title bar's page icons follow the panel: its pages, badges, and the page showing (none when closed).
    func refreshPanelTabs() {
        if Look.akari { return }   // the panel draws its own
        let panel = pane.sidePanel
        let selected = panelOpen ? panel.currentId : nil
        var tabs = panel.tabs
        // I1: a quiet dot on Preview's icon while a new rendered answer waits and Preview isn't on screen.
        if RenderedAnswers.shared.hasUnseen, selected != "preview", let i = tabs.firstIndex(where: { $0.id == "preview" }) {
            tabs[i].badge = DT.accent
        }
        pane.header.setPanelTabs(tabs, selected: selected)
    }
}
