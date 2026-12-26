import AppKit

// Everything that opens as a sheet over the window (from MainWindow.swift): the ⌘K launcher, New project, the
// project home, Settings, Accounts, Activity and Usage; the box a sheet's content sits in; and the warm-up.

extension MainWindowController {
    // MARK: Launcher (M1: account + folder; the full ⌘K palette is M3)

    /// ⌘K / ⌘N palette (spec 5.1): jump to a session or start one in a project on an account.
    /// `project` preselects a folder (a project row's +); `resume` opens on that project's past sessions.
    /// On paper: `from`, here and below, is the control the sheet grows out of; a click finds it by itself.
    func showLauncher(project: String? = nil, resume: String? = nil, from: NSView? = nil) {
        BenchProbe.mark("launcher.show.begin")
        if !isOpen { present() }
        if OnboardingView.current != nil || TourView.current != nil { NSSound.beep(); return }   // the first run is the window: no sheet lies over it
        if let launcher, project == nil, resume == nil {
            // ⌘K again with nothing typed closes it, like the other palette shortcuts (finding 34).
            if launcher.isQueryEmpty, sheetID == "launcher" { dismissLauncher(focus: true) } else { launcher.focus() }
            return
        }
        let start = CACurrentMediaTime()
        dismissLauncher(focus: false)   // its own sheet, asked for something else
        let data = LiveLauncherData(store: store, sessions: sessions, preferredFolders: [tabs.selected?.cwd].compactMap { $0 })
        // One launcher is kept and reset on each open: building ~40 views per ⌘K cost 25–40 ms.
        let view: LauncherContent
        if let cached = reusableLauncher {
            view = cached
            view.reset(data: data, project: project, resumeProject: resume)
        } else {
            view = makeLauncher(data: data, project: project, resume: resume)
        }
        // V3: the launcher shares the one sheet host (scrim, shape, elevation) with every other pop-up.
        // Its sheet stays in the window between opens, hidden, with everything drawn (`launcherSheet`).
        let box = launcherSheet?.box ?? launcherBox(view)
        launcher = view
        presentInSheet(id: resume.map { "resume:" + $0 } ?? "launcher", content: box, width: LauncherContent.width,
                       title: nil, keep: nil, start: start, stays: true, from: from) { [weak self, weak view] in
            if let view, self?.launcher === view { self?.launcher = nil }
            Hints.paletteClosed()
        }
        view.onPreferredSizeChange = { [weak self] in self?.openSheet?.sheet?.needsLayout = true }
        // The sheet already focused the search field: just put the caret at the end. Focusing it again
        // ended and restarted the field editor (resign, notifications, become) inside ⌘K's frame.
        if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor,
           (editor.delegate as? NSView)?.isDescendant(of: view) == true {
            editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
        } else {
            view.focus()
        }
        BenchProbe.mark("launcher.show.end")
    }

    /// Builds the launcher once, ahead of the first ⌘K (r2 speed: the first open built ~40 views and
    /// measured their text with cold fonts inside the shortcut's frame). Runs after the window is up.
    func prewarmLauncher() {
        guard reusableLauncher == nil, launcher == nil, isOpen else { return }
        let data = LiveLauncherData(store: store, sessions: sessions, preferredFolders: [tabs.selected?.cwd].compactMap { $0 })
        _ = makeLauncher(data: data, project: nil, resume: nil)
    }

    /// r3 speed: with the launcher prebuilt, the first ⌘K still paid 45–85 ms for the first sheet ever
    /// shown (MSheet and friends' classes realised, their layers drawn with cold text) and the first
    /// focus of the search field (field editor). Once, on a quiet turn after launch, the prebuilt
    /// launcher is shown in a sheet in a borderless window far off screen (never key, never on any
    /// display, ignores the mouse), drawn, focused, and taken down again; the main window's field
    /// editor is created too. Nothing appears and no focus moves in the main window.
    ///
    /// r4 kept the launcher's content hidden in the main window between opens and measured ⌘K slower: each open
    /// still put it in a new sheet, and a view given another parent draws everything again. Now the sheet itself
    /// stays (`launcherSheet`), and this ends by putting it there.

    func prewarmLauncherShow() {
        guard !launcherShowWarmed, let view = reusableLauncher, launcher == nil, !hasOverlay, MSheet.current == nil, isOpen,
              let main = window else { return }
        launcherShowWarmed = true
        // r4 speed: in three turns, not one (it was the worst stall after launch, 25–28 ms with its
        // commit): the window, then the sheet drawn and focused, then teardown. The text-input warm-up
        // (the one-off TIS/ICU query the focus would otherwise pay) has already run in a turn of its own
        // (scheduleIdleWarmups waits for it).
        _ = main.fieldEditor(true, for: nil)
        // Just big enough for the sheet: a window-sized offscreen window cost ~270 ms to order in and draw.
        let size = NSSize(width: LauncherContent.width + DT.Space.s24 * 4, height: min(main.contentLayoutRect.height, 560))
        let far = NSRect(x: -30_000, y: -30_000, width: size.width, height: size.height)
        let w = NSWindow(contentRect: far, styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.ignoresMouseEvents = true
        w.isExcludedFromWindowsMenu = true
        w.collectionBehavior = [.transient, .ignoresCycle]
        w.appearance = main.effectiveAppearance
        w.backgroundColor = DT.bg
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        root.wantsLayer = true
        w.contentView = root
        BenchProbe.mark("warmup.show.window")
        w.orderFrontRegardless()
        BenchProbe.mark("warmup.show.ordered")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self, weak view] in
            MainActor.assumeIsolated {
                // The user opened something in between: just take the window down.
                guard let self, let view, self.launcher == nil, !self.hasOverlay, view.superview == nil else {
                    w.orderOut(nil); w.close(); return
                }
                BenchProbe.mark("warmup.show.present")
                // The sheet, search field and account cards first; the list's rows in the next turn.
                view.setListHiddenForWarmup(true)
                let box = SheetBox(content: view) { [weak view] max in view?.preferredHeight(maxHeight: max) ?? max }
                let sheet = MSheet.present(box, in: w, width: LauncherContent.width)
                BenchProbe.mark("warmup.show.presented")
                w.displayIfNeeded()
                BenchProbe.mark("warmup.show.displayed")
                view.focus()
                BenchProbe.mark("warmup.show.focused")
                @MainActor func teardown() {
                    BenchProbe.mark("warmup.show.teardown")
                    view.setListHiddenForWarmup(false)
                    sheet.dismiss()
                    if view.window === w { view.removeFromSuperview() }
                    w.orderOut(nil)
                    w.close()
                    BenchProbe.mark("warmup.show.closed")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { MainActor.assumeIsolated { self.parkLauncher() } }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                    MainActor.assumeIsolated {
                        guard view.window === w else { view.setListHiddenForWarmup(false); teardown(); return }
                        BenchProbe.mark("warmup.show.rows")
                        view.setListHiddenForWarmup(false)
                        w.displayIfNeeded()
                        // Taken down a turn later, once this turn's commit has drawn the rows' layers.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { MainActor.assumeIsolated { teardown() } }
                    }
                }
            }
        }
    }

    private func makeLauncher(data: LiveLauncherData, project: String?, resume: String?) -> LauncherContent {
        let view = LauncherContent(data: data, project: project, resumeProject: resume)
        view.onStart = { [weak self] account, folder in self?.startSession(account: account, folder: folder) }
        view.onJump = { [weak self] id in self?.select(id) }
        view.onResume = { [weak self] account, sessionId, folder in
            guard let self else { return }
            if Look.paper { self.dismissLauncher(focus: false); BringIn.goOn(sessionId, account, folder, self); return }
            self.startSession(account: account, folder: folder, resume: sessionId)
        }
        view.onCancel = { [weak self] in self?.dismissLauncher(focus: true) }
        view.onNewProject = { [weak self] name in self?.showNewProject(name: name) }
        // 9b.6: a session highlighted in the list gets full priority back before it is picked.
        view.onHighlightSession = { [weak self] id in self?.tabs.prewake(id) }
        view.onChooseFolder = { [weak self, weak view] in
            guard let self, let window = self.window else { return }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.prompt = "Choose"
            panel.message = "Pick a project folder"
            panel.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated {
                    guard let view else { return }
                    if response == .OK, let url = panel.url { view.add(folder: url.path) }
                    view.focus()
                }
            }
        }
        reusableLauncher = view
        return view
    }

    private func launcherBox(_ view: LauncherContent) -> SheetBox {
        SheetBox(content: view) { [weak view] max in view?.preferredHeight(maxHeight: max) ?? max }
    }

    /// Puts the prebuilt launcher's sheet in the window, unseen, so the first ⌘K finds it drawn.
    func parkLauncher() {
        guard launcherSheet == nil, let view = reusableLauncher, view.superview == nil, launcher == nil, !hasOverlay,
              MSheet.current == nil, isOpen, let window else { return }
        let box = launcherBox(view)
        view.isWaiting = true
        launcherSheet = (MSheet.prepare(box, in: window, width: LauncherContent.width, name: "Search and start", place: .palette, atOnce: true) { [weak view] in view?.isWaiting = false }, box)
        if Look.paper { SheetWarmup.begin(self) }
    }

    /// The page of `id` as `presentSheet` would make it, for the warm-up: never shown, nothing in it is started.
    fileprivate func pageToWarm(_ id: String) -> (view: NSView, size: NSSize, keep: AnyObject)? {
        let env = MainPageEnvironment(store: store, sessions: sessions)
        func sized(_ v: NSView, _ p: MainPage & SheetPage) -> (NSView, NSSize, AnyObject) {
            let w = p.sheetWidth
            v.setFrameSize(NSSize(width: w, height: 600))
            return (v, NSSize(width: w, height: p.sheetHeight(720)), p)
        }
        switch id {
        case "settings": let p = SettingsSheet(env: env); return sized(p.viewController.view, p)
        case "accounts": let p = AccountsPage(env: env); return (p as? (any MainPage & SheetPage)).map { sized($0.viewController.view, $0) }
        case "usage": let p = UsagePage(env: env); return sized(p.viewController.view, p)
        case "activity": let p = ActivitySheet(env: env); p.paper.warm(); return sized(p.viewController.view, p)
        default:
            let v = NewProjectPage(world: Pages.world(self))
            return (v, NSSize(width: NewProjectPage.width, height: v.preferredHeight), v)
        }
    }

    func dropLauncher() {
        launcherSheet?.sheet.removeFromSuperview()
        launcherSheet = nil
        reusableLauncher = nil
    }

    func dismissLauncher(focus: Bool) {
        guard launcher != nil else { return }
        if let open = openSheet, open.id == "launcher" || open.id.hasPrefix("resume:") {
            open.sheet?.dismiss()   // its onDismiss clears `launcher`
        }
        self.launcher = nil
        if focus { tabs.selected?.core.focus() }
    }

    /// The open New project sheet's content.
    var newProject: NewProjectContent? {
        sheetID == NewProjectContent.sheetID ? openSheet?.keep as? NewProjectContent : nil
    }

    /// Opens the New project sheet, replacing any other. `name` prefills it (a ⌘K query); `account` is preselected.
    func showNewProject(name: String = "", account: Account? = nil, from: NSView? = nil) {
        if !isOpen { present() }
        if OnboardingView.current != nil || TourView.current != nil { NSSound.beep(); return }
        if Look.paper { showNewProjectPage(name: name, account: account, from: from); return }
        if let open = newProject { open.focus(); return }
        let start = CACurrentMediaTime()
        clearForNext()
        let data = LiveLauncherData(store: Self.store, sessions: sessions, preferredFolders: [tabs.selected?.cwd].compactMap { $0 })
        let content = NewProjectContent(data: data, name: name, account: account)
        content.onStart = { [weak self] account, folder in self?.startSession(account: account, folder: folder) }
        content.onCancel = { [weak self] in self?.dismissSheet() }
        let box = SheetBox(content: content) { [weak content] max in content?.preferredHeight ?? max }
        presentInSheet(id: NewProjectContent.sheetID, content: box, width: NewProjectContent.width, title: "New project",
                       keep: content, start: start, from: from) {}
        sheetReadyAt = CACurrentMediaTime()
        content.focus()
    }

    // MARK: Project home (T3, spec 9c.3)

    /// Opens `project`'s home sheet, replacing any other sheet (the launcher too). Its content is kept between
    /// opens (ProjectHome.prepare), so an open builds no views, like ⌘K.
    func showProjectHome(_ project: String, from: NSView? = nil) {
        BenchProbe.mark("projecthome.show.begin")
        if !isOpen { present() }
        let id = ProjectHome.sheetId(project)
        if sheetID == id, let open = ProjectHome.current { open.focus(); return }
        let start = CACurrentMediaTime()
        clearForNext()
        let content = ProjectHome.prepare(project: project, in: self)
        // MSheet adds its 52 pt title to what the box asks for.
        let box = SheetBox(content: content) { [weak content] max in
            content?.preferredHeight(maxHeight: max - DT.Size.headerBar) ?? max
        }
        presentInSheet(id: id, content: box, width: ProjectHome.width, title: SessionStore.projectName(project),
                       keep: nil, start: start, from: from) { [weak content] in content?.closed() }
        ProjectHome.attached(openSheet?.sheet)
        sheetReadyAt = CACurrentMediaTime()
        content.focus()
        BenchProbe.mark("projecthome.show.end")
    }

    // MARK: Sheets (spec 9b V3)

    /// Opens an option as a centred sheet over the terminals; another sheet open is replaced. Ids:
    /// "settings", "accounts", "activity", "usage", "launcher", "resume:<project path>".
    /// The sidebar's menu calls this. Content is built on open and released on close.
    func presentSheet(_ id: String) { presentSheet(id, filter: nil) }

    /// `filter` applies to Activity (an account's "View activity").
    func presentSheet(_ id: String, filter: ActivityFilter? = nil, from: NSView?) {
        opensFrom = from
        presentSheet(id, filter: filter, inside: openSheet?.sheet.map { from?.isDescendant(of: $0) == true } ?? false)
        opensFrom = nil
    }

    // MARK: The way back
    //
    // A sheet that was opened from inside another one leads back to it: Settings to Accounts, an account's card to Usage or
    // Activity, Usage to Activity, Settings to Bring in. They stand in one row, `sheetRow`, and nowhere else is anything known
    // about it. One that is asked for from the sidebar, by a key or in ⌘K begins anew. Going to a sheet that is in the row
    // already returns to it. ⌘[ and the button go back one; Escape and the ✕ close all of it.

    /// Opens the next sheet; `inside`: from a control on the one that is open.
    private func inRow(_ inside: Bool, _ open: () -> Void) {
        guard Look.paper, inside, let left = openSheet?.step, openSheet?.sheet != nil else { open(); return }
        let row = sheetRow + [left]
        left.leaves(window)
        sheetTurns = true
        open()
        sheetTurns = false
        sheetRow = row
        showWayBack()
    }
    /// One back, or to number `i` of the row.
    func sheetBack(to i: Int? = nil) {
        guard let i = i ?? sheetRow.indices.last, sheetRow.indices.contains(i) else { return }
        let to = sheetRow[i], page = to.page
        sheetRow[(i + 1)...].forEach { $0.letGo() }
        sheetTurns = true
        presentInSheet(id: to.id, content: to.box, width: page.sheetWidth, title: nil, name: page.title, place: page.sheetPlace, keep: page, step: to, start: CACurrentMediaTime()) { [weak page] in
            page?.setVisible(false)
        }
        sheetTurns = false
        sheetRow = Array(sheetRow[..<i])
        page.setVisible(true)
        showWayBack()
        to.returns(in: window)
        sidebar.currentPage = ["settings", "accounts", "activity"].contains(to.id) ? to.id : nil
    }
    private func showWayBack() {
        guard let sheet = openSheet?.sheet else { return }
        let page = openSheet?.keep as? any SheetPage
        guard let to = sheetRow.last else { page?.makesRoom(forBack: 0); return }
        let width = sheet.leadsBack(to: to.page.title, overArt: openSheet?.id == BringIn.sheet) { [weak self] in self?.sheetBack() }
        page?.makesRoom(forBack: width)
    }
    private func dropRow() {
        sheetRow.forEach { $0.letGo() }
        sheetRow = []
    }

    /// Before another sheet: the open ⌘K goes. In the new look the next sheet's paper starts from it, so it is taken
    /// away only then (`MSheet.present`).
    private func clearForNext() { if !Look.paper { dismissLauncher(focus: false) } }

    func presentSheet(_ id: String, filter: ActivityFilter?, inside: Bool = false) {
        let start = CACurrentMediaTime()
        BenchProbe.mark("sheet.present.begin")
        if !isOpen { present() }
        if OnboardingView.current != nil || TourView.current != nil { NSSound.beep(); return }
        if id == "launcher" { showLauncher(from: opensFrom); return }
        if id == "firststeps" { Welcome.show(from: opensFrom); return }
        if id == BringIn.sheet {
            // open already, it keeps what is ticked
            if sheetID == id { openSheet?.sheet?.answer() } else if Look.paper { inRow(inside) { presentBringIn(from: opensFrom) } }
            return
        }
        if id.hasPrefix("resume:") { showLauncher(resume: String(id.dropFirst("resume:".count)), from: opensFrom); return }
        // Already open: bring the filter, keep everything else as it is.
        if sheetID == id {
            if let filter { currentPage?.apply(filter: filter) } else { openSheet?.sheet?.answer() }
            return
        }
        if inside, let i = sheetRow.firstIndex(where: { $0.id == id }) {
            sheetBack(to: i)
            if let filter { currentPage?.apply(filter: filter) }
            return
        }
        inRow(inside) { putSheet(id, filter, start) }
    }
    private func putSheet(_ id: String, _ filter: ActivityFilter?, _ start: CFTimeInterval) {
        clearForNext()
        let spec = SheetSpec.forId(id)
        switch id {
        case "settings", "accounts", "activity",
             "usage" where Look.paper:
            let env = MainPageEnvironment(
                store: store, sessions: sessions,
                openTab: { [weak self] launch, account in
                    Permissions.ensureAccess(to: launch.cwd) {
                        guard let self else { return }
                        let id = self.openTab(launch, account: account)
                        self.select(id)
                    }
                },
                showPage: { [weak self] id, filter in self?.presentSheet(id, filter: filter, inside: true) })
            let page: MainPage
            switch id {
            case "settings": page = Look.paper ? SettingsSheet(env: env) : SettingsPage(env: env)
            case "accounts": page = AccountsPage(env: env)
            case "usage": page = UsagePage(env: env)
            default: page = Look.paper ? ActivitySheet(env: env) : ActivityPage(env: env)
            }
            if let filter { page.apply(filter: filter) }
            if opensFrom != nil || MSheet.current != nil, let v = window?.contentView, MMotion.canAnimate(v), !MMotion.reduceMotion { (page as? SettingsSheet)?.growsOpen = true }
            let own = Look.paper ? page as? SheetPage : nil
            let box = own.map { o in SheetBox(content: page.viewController.view) { [weak o] max in o?.sheetHeight(max) ?? max } }
                ?? SheetBox(content: page.viewController.view, height: spec.height)
            presentInSheet(id: id, content: box, width: own?.sheetWidth ?? spec.width, title: own == nil ? page.title : nil, name: page.title, place: own?.sheetPlace ?? .middle,
                           keep: page, step: own.map { SheetStep(id, $0, box) }, start: start, from: opensFrom) { [weak page] in
                page?.setVisible(false)
            }
            page.setVisible(true)
        case "usage":
            let view = UsageSheetView(store: store)
            presentInSheet(id: id, content: SheetBox(content: view) { [weak view] max in view?.fittingHeight ?? max },
                           width: spec.width, title: "Usage", keep: nil, start: start, from: opensFrom) {}
        default:
            return
        }
        sidebar.currentPage = ["settings", "accounts", "activity"].contains(id) ? id : nil
        sheetReadyAt = CACurrentMediaTime()
    }

    /// Closes whatever sheet is open (the launcher too). Esc, a scrim click and the close button do the same.
    func dismissSheet() {
        openSheet?.sheet?.dismiss()
        openSheet = nil
    }

    /// Kept for callers from before V3: pages are sheets now.
    func showPage(_ id: String, filter: ActivityFilter? = nil) { presentSheet(id, filter: filter) }
    func closePage() { if currentPage != nil { dismissSheet() } }

    /// Puts `content` in the window's one MSheet and remembers it until it closes.
    func presentInSheet(id: String, content: SheetBox, width: CGFloat, title: String?, name: String? = nil, place: MSheet.Place = .middle, keep: AnyObject?, step: SheetStep? = nil,
                                start: CFTimeInterval, stays: Bool = false, from: NSView? = nil, onClose: @escaping () -> Void) {
        guard let window else { return }
        let token = UUID()
        let built = CACurrentMediaTime()
        if !stays { lastSheetBox = content }
        content.onFirstDraw = { [weak self] in
            let drawn = CACurrentMediaTime()
            BenchProbe.mark("sheet.drawn")
            guard let self else { return }
            let ms = { (t: CFTimeInterval) in max(0, (t - start) * 1000) }
            let base = String(format: "%@ build=%.1fms attached=%.1fms ready=%.1fms first_draw=%.1fms", id,
                              ms(built), ms(self.sheetAttachedAt), ms(self.sheetReadyAt), ms(drawn))
            self.lastSheetTiming = base
            // first_draw is the first draw(_:) call, inside the commit that rasterises the sheet; the
            // turn ends only once that commit has drawn everything (r1-perf P2-5). `committed` is then.
            DispatchQueue.main.async { [weak self] in
                self?.lastSheetTiming = base + String(format: " committed=%.1fms", ms(CACurrentMediaTime()))
            }
        }
        let closed: () -> Void = { [weak self] in
            onClose()
            if let self, !self.sheetTurns { self.dropRow() }
            guard let self, self.openSheet?.token == token else { return }
            self.openSheet = nil
            self.sidebar.currentPage = nil
            if !self.hasOverlay, self.window?.firstResponder === self.window { self.tabs.selected?.core.focus() }
        }
        let sheet: MSheet
        if stays, let waiting = launcherSheet, waiting.box === content, waiting.sheet.reopen(in: window, from: from, onDismiss: closed) {
            sheet = waiting.sheet
        } else {
            sheet = MSheet.present(content, in: window, width: width, title: title, name: stays ? "Search and start" : name, place: stays ? .palette : place, from: from, inRow: sheetTurns, atOnce: stays,
                                    stays: stays, onDismiss: closed)
            if stays { launcherSheet = (sheet, content) }
        }
        openSheet = OpenSheet(id: id, token: token, sheet: sheet, keep: keep, step: step)
        sheetAttachedAt = CACurrentMediaTime()
        sheetReadyAt = sheetAttachedAt
        BenchProbe.mark("sheet.present.end")
        Hints.changed()
    }

    struct OpenSheet {
        let id: String
        let token: UUID
        weak var sheet: MSheet?
        /// The page or panel object shown, released with the sheet.
        let keep: AnyObject?
        /// What a sheet opened from inside this one leads back to; nil for one that nothing is opened from.
        var step: SheetStep?
    }

    /// Sheet sizes (review r1 P2-4): one scale, so a sheet's edges don't jump between menu items. Every
    /// page sheet is the same height; widths are 960 (Settings, Accounts) or 1040 (Activity's
    /// wide charts). Small sheets (Usage, the launcher) fit their content. MSheet caps all to the window.
    private struct SheetSpec {
        static let pageWidth: CGFloat = 960
        static let wideWidth: CGFloat = 1040
        static let pageHeight: CGFloat = 680
        static let smallWidth: CGFloat = DT.Space.s32 * 16
        let width: CGFloat
        let height: CGFloat
        static func forId(_ id: String) -> SheetSpec {
            switch id {
            case "settings", "accounts": return SheetSpec(width: pageWidth, height: pageHeight)
            case "activity": return SheetSpec(width: wideWidth, height: pageHeight)
            default: return SheetSpec(width: smallWidth, height: 0)
            }
        }
    }
}

// MARK: - Sheet warm-up

/// New look: what the first opening of a sheet pays once (its classes, its drawings, type it is the first to use) is paid
/// before anybody asks for it: each sheet's page is made, laid out and drawn into nothing, a few milliseconds at a time, only
/// while nobody types or clicks, nothing is open and the window can be seen. Then it is let go: only the caches stay (small
/// drawings, at most 1.5 MB). First opening before and after, in ms: see HANDOVER, Movement.
@MainActor enum SheetWarmup {
    private static var begun = false
    private static var queue: [@MainActor () -> Void] = []
    /// A turn stops taking more work after this long.
    static let turn = 0.004

    static func begin(_ wc: MainWindowController) {
        guard !begun else { return }
        begun = true
        queue = order.map { id in { [weak wc] in if let wc { take(id, wc) } } }
        next(wc, after: 0.3)
    }
    private static let order = ["newproject", "settings", "accounts", "usage", "activity"]

    private static func next(_ wc: MainWindowController, after: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak wc] in
            MainActor.assumeIsolated {
                guard let wc, !queue.isEmpty else { return }
                guard wc.isOpen, InputActivity.quiet(0.5), !wc.hasOverlay, MSheet.current == nil else { next(wc, after: 0.7); return }
                let t = CACurrentMediaTime()
                repeat { queue.removeFirst()() } while !queue.isEmpty && CACurrentMediaTime() - t < turn
                next(wc, after: 0.02)
            }
        }
    }

    private static func take(_ id: String, _ wc: MainWindowController) {
        guard let p = wc.pageToWarm(id) else { return }
        p.view.appearance = wc.window?.effectiveAppearance
        p.view.setFrameSize(p.size)
        p.view.layoutSubtreeIfNeeded()
        var draws: [@MainActor () -> Void] = []
        func walk(_ v: NSView) {
            guard !v.isHidden, v.bounds.width >= 1, v.bounds.height >= 1 else { return }
            draws.append { _ = p.keep; draw(v) }
            v.subviews.forEach(walk)
        }
        walk(p.view)
        queue.insert(contentsOf: draws, at: 0)
    }
    /// The view's own drawing, without what is in it, to a scrap of paper of the same scale.
    private static func draw(_ v: NSView) {
        if let a = v as? ArtView { _ = a.still(scale: 2, appearance: v.effectiveAppearance); return }
        guard v.frame.width < 1200, v.frame.height < 900, class_getInstanceMethod(type(of: v), #selector(NSView.draw(_:))) != class_getInstanceMethod(NSView.self, #selector(NSView.draw(_:))) else { return }
        guard let c = CGContext(data: nil, width: max(1, Int(v.bounds.width * 2)), height: max(1, Int(v.bounds.height * 2)), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return }
        c.scaleBy(x: 2, y: 2)
        let was = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: v.isFlipped)
        v.effectiveAppearance.performAsCurrentDrawingAppearance { v.draw(v.bounds) }
        NSGraphicsContext.current = was
    }

    #if DEBUG
    /// All of it at once, and how long each piece took: for films and measurements.
    static func now(_ wc: MainWindowController) -> [Double] {
        begun = true
        queue = order.map { id in { [weak wc] in if let wc { take(id, wc) } } }
        var took: [Double] = []
        while !queue.isEmpty { let t = CACurrentMediaTime(); queue.removeFirst()(); took.append((CACurrentMediaTime() - t) * 1000) }
        return took
    }
    #endif
}

/// The first open of Settings, Accounts or Activity paid ~27–35 ms of one-time warm-up in its first draw:
/// SF Symbol rasterisation and Core Text font set-up. About a second after the window first shows, this
/// draws the type scale and the sheets' common symbols once into a small offscreen bitmap, a few items per
/// main run-loop turn (each well under a frame), so the work never lands in a sheet's first frame.
@MainActor
enum SheetPrewarm {
    private static var scheduled = false

    /// Settings' section icons, the Accounts and Activity buttons, the sheet close button.
    private static let symbols = [
        "gearshape", "terminal", "bell", "moon.zzz", "doc.text.magnifyingglass", "globe",
        "gauge.with.dots.needle.33percent", "wrench.and.screwdriver", "magnifyingglass", "xmark", "plus",
        "chevron.left", "chevron.right", "chevron.down", "arrow.right", "arrow.left", "trash", "pencil",
        "paintpalette", "folder", "creditcard", "chart.bar", "person.crop.circle.badge.plus",
        "rectangle.portrait.and.arrow.right", "safari", "checkmark", "info.circle",
    ]

    static func scheduleOnce() {
        guard !scheduled else { return }
        scheduled = true
        // r2 speed: the first text-field focus (⌘K's search) dlopened TextInputUI for the insertion-point
        // indicator (~11 ms), and the first menu shortcut dlopened AppPredictionClient to donate the
        // menu item (~40 ms), both on the main thread inside that keystroke's frame. Loading them here
        // in the background leaves the main thread's own dlopen a quick lookup.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
            for path in ["/System/Library/PrivateFrameworks/TextInputUI.framework/TextInputUI",
                         "/System/Library/PrivateFrameworks/AppPredictionClient.framework/AppPredictionClient"] {
                _ = dlopen(path, RTLD_LAZY | RTLD_GLOBAL)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { run(steps()) } }
    }

    private static func steps() -> [() -> Void] {
        var out: [() -> Void] = []
        let styles: [DT.TextStyle] = [.caption, .footnote, .body, .headline, .title, .mono, .monoCaption]
        for style in styles {
            out.append { draw { _ in
                for w in [NSFont.Weight.regular, .medium, .semibold] {
                    MDraw.text("Settings Accounts Activity 0123456789 · %", in: NSRect(x: 0, y: 0, width: 64, height: 32),
                               font: DT.font(style, w), color: DT.text)
                }
            } }
        }
        out.append { draw { _ in
            MDraw.text("Settings Accounts Activity", in: NSRect(x: 0, y: 0, width: 64, height: 32), font: DT.titleSerif(), color: DT.text)
        } }
        // QA C-5: the first sheets under load stalled up to 71 ms on first font use. Also the tabular-digit
        // variants (Usage, Activity, Accounts) and every letter, one style per turn.
        let glyphs = "abcdefghijklmnopqrstuvwxyz ABCDEFGHIJKLMNOPQRSTUVWXYZ 0123456789 %·…–—()/:,."
        for style in [DT.TextStyle.caption, .footnote, .body, .headline] {
            out.append { draw { _ in
                for w in [NSFont.Weight.regular, .medium, .semibold] {
                    let r = NSRect(x: 0, y: 0, width: 64, height: 32)
                    MDraw.text(glyphs, in: r, font: DT.font(style, w), color: DT.text)
                    MDraw.text("0123456789 % resets in 5h 12m 1.2K 3.4M", in: r, font: DT.tabular(style, w), color: DT.text)
                }
            } }
        }
        out.append { draw { _ in
            for w in [NSFont.Weight.regular, .medium, .semibold] {
                MDraw.text(glyphs, in: NSRect(x: 0, y: 0, width: 64, height: 32), font: DT.titleSerif(w), color: DT.text)
            }
        } }
        let configs = [DT.Icon.row, DT.Icon.toolbar, DT.Icon.inline, DT.Icon.hero]
        // One symbol per turn: each tinted bitmap is rendered once and cached (MDraw.symbol), ~1 ms apiece.
        for chunk in symbols.map({ [$0] }) {
            out.append { draw { _ in
                for name in chunk {
                    for c in configs { MDraw.symbol(name, config: c, color: DT.muted, in: NSRect(x: 0, y: 0, width: 32, height: 32)) }
                }
            } }
        }
        return out
    }

    /// r2 speed: the first menu shortcut (⌘K) validated every menu item, Dictation's with a synchronous
    /// XPC round trip (~25 ms), and donated the item to App Prediction behind a one-time setup: 40–90 ms
    /// in that keystroke's frame. Each half runs once here, in its own turn; the window calls these only
    /// once input has been quiet (MainWindowController.scheduleIdleWarmups), because the validation
    /// itself still blocks for a frame or two.
    static func warmMenuValidation() {
        for item in NSApp.mainMenu?.items ?? [] { item.submenu?.update() }
    }

    static func warmMenuAction() {
        let menu = NSMenu()
        let item = NSMenuItem(title: "", action: #selector(PrewarmTarget.noop(_:)), keyEquivalent: "")
        item.target = PrewarmTarget.shared
        menu.addItem(item)
        menu.performActionForItem(at: 0)
    }

    private final class PrewarmTarget: NSObject {
        static let shared = PrewarmTarget()
        @objc func noop(_ sender: Any?) {}
    }

    /// One step per turn; `DispatchQueue.main.async` lets input and frames run in between.
    private static func run(_ steps: [() -> Void]) {
        guard let first = steps.first else { return }
        first()
        let rest = Array(steps.dropFirst())
        DispatchQueue.main.async { MainActor.assumeIsolated { run(rest) } }
    }

    private static func draw(_ body: (NSRect) -> Void) {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 64, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = NSSize(width: 64, height: 32)   // 2 px per point, like the window
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        body(NSRect(x: 0, y: 0, width: 64, height: 32))
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Sheet content (V3)

/// Holds one sheet's content at the height it wants. MSheet sizes its card from `fittingSize`, which this
/// answers from a fixed height (pages) or a closure (the launcher's preferredHeight, Usage) instead of Auto Layout. Also
/// reports the first time the sheet draws, for the felt-performance check (spec 9b.6).
final class SheetBox: NSView {
    let content: NSView
    private let wanted: (CGFloat) -> CGFloat
    var onFirstDraw: (() -> Void)? { didSet { if onFirstDraw != nil { needsDisplay = true } } }

    init(content: NSView, height: CGFloat) {
        self.content = content
        wanted = { min(height, $0) }
        super.init(frame: .zero)
        embed()
    }

    init(content: NSView, height: @escaping (_ maxHeight: CGFloat) -> CGFloat) {
        self.content = content
        wanted = height
        // Starts at the content's size: kept content (the launcher) isn't squashed to zero and laid out
        // again, which would resize, and so redraw, every row.
        super.init(frame: NSRect(origin: .zero, size: content.frame.size))
        embed()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func embed() {
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    override var isFlipped: Bool { true }

    /// The tallest the sheet may be in this window (MSheet keeps 48 pt clear above and below, 16 in the new look).
    private var maxHeight: CGFloat { if Look.paper, let s = MFocus.overlayHost(of: self) as? MSheet { return s.room.height }; return max(120, (window?.contentView?.bounds.height ?? 800) - DT.Space.s24 * 4) }

    override var fittingSize: NSSize { NSSize(width: frame.width, height: wanted(maxHeight).rounded()) }

    override func draw(_ dirtyRect: NSRect) {
        guard let report = onFirstDraw else { return }
        onFirstDraw = nil
        report()
    }
}
