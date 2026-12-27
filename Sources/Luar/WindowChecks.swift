import AppKit

// The window at work, off screen and behind everything, with `cat` in the place of Claude and made-up folders: what
// folds, what closes, what comes back, and that a terminal changes size once.
//
//   LUAR_LOOK=paper LUAR_SUPPORT_DIR=<scratch> Luar --component-png side live --debug-control [--pictures <folder>]
#if DEBUG
@MainActor
enum WindowChecks {
    private final class Sheet: StagePage {
        let view: NSView = NSView(), title: String
        var place: StagePlace, visible = false
        init(_ p: StagePlace) { place = p; title = "Page" }
        func setVisible(_ v: Bool) { visible = v }
        func show(_ p: StagePlace) { place = p }
        func focusFirst() -> Bool { false }
        var corner = false
        func cornerTaken(_ taken: Bool) { corner = taken }
    }

    static func run() -> Never {
        guard Look.paper, MainWindowController.isTestInstance, !AppCopy.isInstalled else { print("needs LUAR_LOOK=paper and --debug-control"); exit(2) }
        var failed = 0, n = 0
        func check(_ what: String, _ ok: Bool, _ got: Any = "") { n += 1; if !ok { failed += 1; print("FAIL \(what) \(got)") } }
        func wait(_ s: Double, _ done: () -> Bool = { false }) {
            let end = Date().addingTimeInterval(s)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .aqua)
        DT.registerFonts()
        MMotion.movesOffscreen = true
        MOverlayPaint.forceDraw = false
        let base = TurnChanges.normalize(NSTemporaryDirectory() + "luar-window-\(getpid())"), fm = FileManager.default
        func leave(_ code: Int32) -> Never {
            for t in MainWindowController.shared.tabs.tabs + MainWindowController.shared.tabs.parked where t.core.isRunning { t.core.terminate() }
            wait(0.5)
            try? fm.removeItem(atPath: base)
            exit(code)
        }
        for n in ["harbor", "orchard", "account"] { try? fm.createDirectory(atPath: base + "/" + n, withIntermediateDirectories: true) }
        PtyHost.claudeCommandOverride = "stty raw -echo; cat -v"
        let wc = MainWindowController.shared
        guard let w = wc.window as? LuarWindow, let desk = wc.desk else { print("no window"); exit(1) }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -4000, y: -4000, width: 1440, height: 900), display: false)
        wc.isOpen = true
        w.orderBack(nil)
        desk.shown(true)
        wc.sync()
        wait(0.3)
        let frame = desk.frame, bar = desk.sidebar
        check("the window fills itself", frame.frame.size == w.contentView!.bounds.size, frame.frame)

        wc.setSidebarOpen(false); wait(0.4)
        check("an empty window has it too", frame.inside.subviews.contains { $0 is MIconButton && !$0.isHidden })
        wc.setSidebarOpen(true); wait(0.4)

        // Sessions
        let account = Account(index: 1, name: "live", dir: URL(fileURLWithPath: base + "/account"), isPrimary: false)
        func claude(_ project: String) -> UUID {
            let id = wc.openTab(Launch(kind: .claude(resume: nil), cwd: base + "/" + project, configDir: account.dir.path), account: account)
            wc.select(id)
            wait(8) { wc.tabs.tab(id)?.core.shellPid ?? 0 > 0 }
            return id
        }
        let a = claude("harbor"), b = claude("harbor"), c = claude("orchard")
        wait(3) { bar.order.count == 3 }
        check("a row for each", Set(bar.order) == [a, b, c], bar.order.count)
        check("the one you are in lies on paper", (bar.list.rows[SideList.session(c)] as? SideRow)?.isSelected == true)
        check("projects stay in the order they came, the sessions in one are the latest first", bar.data.projects.map(\.name) == ["harbor", "orchard"] && bar.order == [b, a, c], [bar.data.projects.map(\.name), bar.order.map { $0 == a ? "a" : $0 == b ? "b" : "c" }])
        LuarSettings.sort = .recent; wait(0.3)
        check("projects by recency, for who chose that", bar.data.projects.first?.name == "orchard", bar.data.projects.map(\.name))
        LuarSettings.sort = .own; wait(0.3)
        check("and back where they were", bar.data.projects.map(\.name) == ["harbor", "orchard"], bar.data.projects.map(\.name))
        func core(_ id: UUID) -> SwiftTermCore? { wc.tabs.tab(id)?.core as? SwiftTermCore }
        check("the terminal has the keyboard", (w.firstResponder as? NSView).map { v in core(c)?.view.isDescendant(of: v) == true || v.isDescendant(of: core(c)!.view) } ?? false, w.firstResponder ?? "nil")

        // One reflow per fold
        wait(1.5)
        func columns(_ id: UUID) -> Int { core(id)?.terminalView.terminalInputStateSnapshot()?.dimensions.cols ?? 0 }
        func sizes(_ id: UUID, for s: Double, _ act: () -> Void) -> [Int] {
            var seen = [columns(id)]
            act()
            wait(s) { if seen.last != columns(id) { seen.append(columns(id)) }; return false }
            return seen
        }
        let wide = wc.panelOpen
        let folded = sizes(c, for: 1.2) { wc.setSidebarOpen(false) }
        check("folding: one new width for the terminal", folded.count == 2 && folded[1] > folded[0], folded)
        check("folded", !wc.sidebarOpen && bar.folded && frame.work.frame.minX == RoomAsk.rail, frame.work.frame)
        let back = sizes(c, for: 1.2) { wc.setSidebarOpen(true) }
        check("unfolding: one, and the width it had", back.count == 2 && back[1] == folded[0], back)
        let turned = sizes(c, for: 1.2) { wc.setSidebarOpen(false); wait(0.08); wc.setSidebarOpen(true) }
        check("turned round halfway: none at all", turned.count == 1, turned)
        let panel = sizes(c, for: 1.2) { wc.setPanelOpen(!wide) }
        check("the panel: one", panel.count == 2 && wc.panelOpen != wide, panel)
        check("the panel stands beside the sheet", !wc.panelOpen || frame.panelPaper.frame.minX - frame.work.frame.maxX == RoomAsk.gap, frame.panelPaper.frame)
        wc.setPanelOpen(true); wait(0.6)
        wc.setPanelWide(true); wait(0.6)
        check("wide, it covers the sheet and the terminal rests", frame.panelPaper.frame == frame.work.frame.union(frame.panelPaper.frame) && wc.stage.isHidden)
        wc.setPanelWide(false); wait(0.6)
        check("and gives it back", !wc.stage.isHidden && wc.panelOpen)

        // The edges
        func pull(_ e: ResizeEdge, _ steps: [CGFloat], _ look: (Int) -> Void = { _ in }) {
            let at = e.convert(NSPoint(x: e.bounds.midX, y: 300), to: nil)
            func ev(_ t: NSEvent.EventType, _ dx: CGFloat, clicks: Int = 1) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: NSPoint(x: at.x + dx, y: at.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
            }
            e.pointerIs(at: e.convert(at, from: nil))
            e.mouseDown(with: ev(.leftMouseDown, 0))
            for (i, x) in steps.enumerated() { e.mouseDragged(with: ev(.leftMouseDragged, x)); wait(0.03); look(i) }
            e.mouseUp(with: ev(.leftMouseUp, steps.last ?? 0))
            wait(0.5)
        }
        for (e, what) in [(frame.sideEdge, "the sidebar"), (frame.panelEdge, "the panel")] {
            let r = e.convert(e.bounds, to: frame), hit = frame.hitTest(NSPoint(x: r.midX, y: 300))
            check("\(what)'s edge is there for the pointer, 12 wide", r.width == 12 && !e.isHidden && hit === e, [r, hit ?? "nothing"])
            check("and nothing lies over it", hit === e)
        }
        check("each stands on its edge", frame.sideEdge.frame.midX == frame.work.frame.minX && abs(frame.panelEdge.frame.midX - (frame.work.frame.maxX + frame.panelPaper.frame.minX) / 2) < 0.6, frame.sideEdge.frame)
        frame.sideEdge.pointerIs(at: NSPoint(x: 6, y: 300))
        check("over it the pointer shows both ways", ResizeEdge.shown === ResizeEdge.leftRight, ResizeEdge.shown ?? "none")
        check("the grip waits a moment", !frame.sideEdge.isLit); wait(0.2); check("and is there", frame.sideEdge.isLit)
        frame.sideEdge.pointerIs(at: nil)
        check("and gone afterwards", !frame.sideEdge.isLit && ResizeEdge.shown == nil)
        let usual = frame.sideWidth
        var kept = true
        pull(frame.sideEdge, [20, 40]) { _ in kept = kept && ResizeEdge.shown === ResizeEdge.leftRight }
        check("the sidebar follows", frame.sideWidth == usual + 40 && kept, frame.sideWidth)
        var over: CGFloat = 0, one = false
        pull(frame.sideEdge, [100, 400]) { i in if i == 1 { over = frame.sideWidth; one = ResizeEdge.shown === ResizeEdge.left } }
        check("at its widest it gives a little and shows the way that is left", over > RoomAsk.sideMax && over <= RoomAsk.sideMax + 10 && one, over)
        check("and goes back", frame.sideWidth == RoomAsk.sideMax && frame.state.sideWidth == RoomAsk.sideMax, frame.sideWidth)
        let twice = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1)!
        frame.sideEdge.mouseDown(with: twice); wait(0.5)
        check("a double click brings its own width back", frame.sideWidth == usual, frame.sideWidth)
        var shut = false, stays = true
        pull(frame.sideEdge, [-20, -60]) { _ in stays = stays && !frame.isFolded }
        check("pulled a little past its least width it gives, and comes back", stays && !frame.isFolded && frame.sideWidth == RoomAsk.sideMin, frame.sideWidth)
        frame.sideEdge.mouseDown(with: twice); wait(0.5)
        pull(frame.sideEdge, [-60, -150, -150]) { i in if i == 2 { shut = frame.isFolded; one = ResizeEdge.shown === ResizeEdge.right } }
        check("pulled halfway to the rail it folds, still held, and the pointer shows the way back", shut && one, frame.sideWidth)
        check("let go it stays folded and the edge is gone", frame.isFolded && bar.folded && frame.sideEdge.isHidden && ResizeEdge.shown == nil)
        wc.setSidebarOpen(true); wait(0.7)
        check("opened again it is as wide as before", !frame.isFolded && frame.sideWidth == usual && !frame.sideEdge.isHidden && frame.sideEdge.alphaValue == 1, frame.sideWidth)
        pull(frame.sideEdge, [-150, -150, -20]) { i in if i == 1 { shut = frame.isFolded } }
        check("pulled in and out in one go it is open", shut && !frame.isFolded && !bar.folded, frame.sideWidth)
        frame.sideEdge.mouseDown(with: twice); wait(0.5)
        let was = frame.room.panelWidth
        pull(frame.panelEdge, [-30, -60]); check("the panel follows", frame.room.panelWidth == was + 60, frame.room.panelWidth)
        var most: CGFloat = 0
        pull(frame.panelEdge, [200, 600]) { i in if i == 1 { most = frame.panelPaper.frame.width; one = ResizeEdge.shown === ResizeEdge.left } }
        check("at its narrowest it gives a little", most < RoomAsk.panelLeast && most >= RoomAsk.panelLeast - 10 && one && frame.room.panelWidth == RoomAsk.panelLeast, [most, frame.room.panelWidth])
        frame.panelEdge.mouseDown(with: twice); wait(0.5)
        check("and its own width back", frame.room.panelWidth == was, frame.room.panelWidth)
        check("cursor rects are on again", w.areCursorRectsEnabled)

        // Side by side
        bar.onSplit?(a); wait(0.8)
        check("a row's session comes beside", wc.stage.shownTabIDs.compactMap { $0 } == [c, a] && wc.tabs.selectedID == a, wc.stage.shownTabIDs)
        check("and what was opened by hand gives way", !frame.state.panelAsked)
        w.setFrame(NSRect(x: -4000, y: -4000, width: 960, height: 700), display: false); wait(0.5)
        check("a small window: the panel steps aside", !wc.panelOpen && frame.sideWidth == RoomAsk.sideMin, frame.room)
        check("two panes there need the rail", frame.isFolded && frame.room.tuck && !frame.state.folded, frame.room)
        // the smallest there is: opened by hand the panel stands instead of the pane, and gives it back
        w.setFrame(NSRect(x: -4000, y: -4000, width: 760, height: 480), display: false); wait(0.5)
        check("the smallest window has no panel by itself", !wc.panelOpen && !wc.stage.isHidden, frame.room)
        wc.setPanelOpen(true); wait(0.6)
        check("asked for, it is there and can be used", wc.panelOpen && wc.stage.isHidden && frame.panelPaper.frame.width >= RoomAsk.panelLeast && frame.panelPaper.frame.maxX <= 760, [frame.panelPaper.frame, frame.work.frame])
        wc.select(c); wait(0.6)
        check("a session that is chosen is seen", !wc.panelOpen && !wc.stage.isHidden, frame.room)
        wc.setPanelOpen(true); wait(0.6); wc.setPanelOpen(false); wait(0.6)
        check("closed again, the pane is back", !wc.panelOpen && !wc.stage.isHidden, frame.room)
        wc.select(a); wait(0.3)
        w.setFrame(NSRect(x: -4000, y: -4000, width: 1440, height: 900), display: false); wait(0.5)
        check("and all of it is back", !frame.isFolded && wc.stage.panes.count == 2, frame.room)

        // By hand
        func mouse(_ t: NSEvent.EventType, _ v: NSView, _ p: NSPoint, clicks: Int = 1, _ mods: NSEvent.ModifierFlags = []) {
            if let e = NSEvent.mouseEvent(with: t, location: v.convert(p, to: nil), modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: clicks, pressure: 1) {
                // An app that isn't in front swallows a left click: it goes to the view the window finds there itself.
                guard t != .rightMouseDown, let root = w.contentView?.superview, let hit = w.contentView?.hitTest(root.convert(e.locationInWindow, from: nil)) else { w.sendEvent(e); return }
                if t == .leftMouseDown { hit.mouseDown(with: e) } else { hit.mouseUp(with: e) }
            }
        }
        func click(_ v: NSView, _ p: NSPoint, clicks: Int = 1, _ mods: NSEvent.ModifierFlags = []) { mouse(.leftMouseDown, v, p, clicks: clicks, mods); mouse(.leftMouseUp, v, p, clicks: clicks, mods); wait(0.3) }
        func key(_ code: UInt16, _ c: String = "") {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c,
                                        charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) { w.sendEvent(e); wait(0.2) }
        }
        func row(_ id: UUID) -> SideSessionRow { bar.list.rows[SideList.session(id)] as! SideSessionRow }
        func typing(in id: UUID) -> Bool { (w.firstResponder as? NSView).map { v in core(id).map { $0.view.isDescendant(of: v) || v.isDescendant(of: $0.view) } ?? false } ?? false }
        wc.stage.closePane(at: 1); wc.select(c); wait(0.4)
        click(row(b), NSPoint(x: 100, y: 24))
        check("a click opens the session and the terminal has the keyboard", wc.tabs.selectedID == b && typing(in: b), w.firstResponder ?? "nil")
        click(row(c), NSPoint(x: 100, y: 24), .option)
        check("⌥ click puts it beside", wc.stage.panes.count == 2 && wc.tabs.selectedID == c)
        wc.closePane(at: 0); wc.select(c); wait(0.4)
        let harbor = bar.data.projects.first { $0.path.hasSuffix("harbor") }!.path, project = bar.list.rows[SideList.project(harbor)]!
        click(project, (project as? SideProjectRow)?.arrowForChecks ?? .zero)
        check("the arrow folds a project and opens nothing", bar.shut.contains(harbor) && bar.list.rows[SideList.session(b)] == nil && wc.sheetID == nil && typing(in: c), wc.sheetID ?? "")
        check("its sessions have no number then", bar.order == [c])
        wc.select(b); wait(0.4)
        check("going to one opens it again", !bar.shut.contains(harbor) && bar.list.rows[SideList.session(b)] != nil)
        click(row(a), NSPoint(x: 100, y: 12), clicks: 1); click(row(a), NSPoint(x: 100, y: 12), clicks: 2)
        let editor = w.firstResponder as? NSTextView
        check("a double click writes in the row", editor?.isFieldEditor == true && (editor?.delegate as? NSView)?.isDescendant(of: row(a)) == true, w.firstResponder ?? "nil")
        editor?.selectAll(nil); editor?.insertText("Queue uploads", replacementRange: editor!.selectedRange())
        key(36, "\r"); wait(0.4)
        check("Return keeps the name, everywhere", DataSpine.shared?.face(a)?.title == "Queue uploads" && row(a).title == "Queue uploads" && typing(in: a), row(a).title)
        // A long name ends before the buttons that appear on its row, and before a project's arrow, at the narrowest and with the largest text.
        let size = LuarSettings.uiTextSize, long = "Move every invoice to the 2027 tax rules without touching a single old one"
        frame.state.sideWidth = RoomAsk.sideMin
        desk.change(glides: false) { _ in }
        for big in [false, true] {
            if big { LuarSettings.uiTextSize = .large; wait(0.4) }
            for st in [SideStyle.projects, .inbox] {
                bar.setStyle(st, animated: false)
                SidebarNames.set(long, tabId: a, claudeSessionId: wc.sessions.snapshot.session(a)?.claudeSessionId)
                wait(0.4)
                var rows: [SideRow] = [row(a)]
                if st == .projects { rows.append(bar.list.rows[SideList.project(harbor)] as! SideRow) }
                for r in rows {
                    let what = "\(r is SideSessionRow ? "a session" : "a project"), \(st), \(big ? "large" : "usual") text", rest = r.nameEnds
                    func clear(_ how: String) {
                        r.layoutSubtreeIfNeeded()
                        let first = r.accessories.first.map { r.convert($0.bounds, from: $0).minX } ?? 0
                        check("\(how): \(what): the name ends at least 8 before the first button", r.showsActs && r.nameEnds <= first - 8 && r.nameEnds == r.bounds.width - 68 - (r is SideProjectRow ? 20 : 0) && r.nameTail == 16, [r.nameEnds, first])
                    }
                    r.isHovered = true; clear("pointed at"); r.isHovered = false
                    check("\(what): and has its room back", r.nameEnds == rest && !r.showsActs, r.nameEnds)
                    r.menuIsOpen = true; clear("menu open"); r.menuIsOpen = false
                    r.cursor = true; clear("by key"); r.cursor = false
                }
            }
        }
        LuarSettings.uiTextSize = size
        SidebarNames.set("Queue uploads", tabId: a, claudeSessionId: wc.sessions.snapshot.session(a)?.claudeSessionId)
        bar.setStyle(.projects, animated: false)
        frame.state.sideWidth = 0
        desk.change(glides: false) { _ in }
        wait(0.5)

        wc.focusSidebar(nil); wait(0.2)
        check("the sidebar by key", bar.list.isFocused)
        // to the other session of the same project: beyond it stands the next project's row
        let at = bar.order.firstIndex(of: a) ?? 0, other = bar.order.firstIndex(of: b) ?? 0
        key(other > at ? 125 : 126)
        check("arrows look and stay", bar.list.isFocused && wc.tabs.selectedID == b, [at, other])
        let looked = wc.tabs.selectedID
        key(51)
        check("a bare delete closes nothing", wc.tabs.tabs.count == 3 && wc.tabs.parked.isEmpty)
        key(53, "\u{1B}")
        check("Escape goes back to the terminal", looked.map(typing) == true)
        wc.focusSidebar(nil); key(0, "q"); wait(0.4)
        check("letters go to ⌘K", wc.launcher != nil)
        wc.dismissLauncher(focus: true); wait(0.4)
        mouse(.rightMouseDown, row(b), NSPoint(x: 100, y: 24)); wait(0.3)
        let menu = w.contentView!.subviews.compactMap { $0 as? MOverlayHost }.first { !$0.isDismissed }
        check("right click: its menu, and the row stays lit", menu?.content is MMenu && row(b).holdsHover, menu.map { type(of: $0.content) } as Any)
        menu?.dismiss(); wait(0.4)
        check("and is let go with it", !row(b).holdsHover)
        bar.onSplit?(b); wc.select(c); bar.onSplit?(a); wait(0.8)
        if wc.stage.panes.count > 2 || wc.stage.shownTabIDs.compactMap({ $0 }) != [c, a] { wc.stage.putGrid(StageGrid(grid: PaneGrid([[c], [a]]), focused: a)); wc.select(a); wc.tabs.refresh(); wait(0.4) }

        // Closing, and thinking again
        let pid = core(a)?.shellPid ?? 0, start = core(a)?.shellStartedAt, order = wc.tabs.tabs.map(\.id)
        func alive() -> Bool { !PtyHost.members(ofSession: pid, startedAt: start).isEmpty }
        desk.close([a]); wait(0.5)
        check("closed: out of the list and the panes", wc.tabs.tab(a) == nil && !bar.order.contains(a) && wc.stage.panes.count == 1 && wc.tabs.selectedID == c, bar.order.count)
        check("but it still runs", alive() && wc.tabs.parked.count == 1)
        check("⇧⌘T can bring it back", ClosedSessions.last?.tab == a)
        Commands.run(.reopen); wait(0.8)
        check("the very same one, where it was", wc.tabs.tabs.map(\.id) == order && wc.tabs.selectedID == a && wc.stage.shownTabIDs.compactMap { $0 } == [c, a] && alive(), wc.stage.shownTabIDs)
        check("and it is on record as open", ClosedSessions.last == nil && wc.tabs.parked.isEmpty && desk.closing.isEmpty)
        desk.close([a])
        desk.finishClosing()
        wait(5) { !alive() }
        check("quitting in between ends it", !alive() && wc.tabs.parked.isEmpty)
        check("closed for good", wc.tabs.tabs.count == 2)

        // Inbox
        Commands.run(.sidebarStyle); wait(0.3)
        check("the inbox, by its command", bar.style == .inbox && bar.order.count == 2, bar.order.count)
        Commands.run(.sidebarStyle); wait(0.3)
        check("and back", bar.style == .projects)

        // Pages
        check("no pages yet: no Home command", Commands.hooks.home == nil)
        var made: Sheet?
        StagePages.make = { p in made = Sheet(p); return made }
        wc.select(c); wait(0.3)
        Commands.run(.home); wait(0.6)
        check("Home is on the sheet", made?.visible == true && made?.view.superview === frame.inside && made?.view.frame == frame.work.bounds && wc.stage.isHidden, made?.view.frame ?? .zero)
        check("nothing is selected, so ⌘W closes no session", wc.tabs.selectedID == nil && Commands.facts(.init()).session == nil)
        check("Back names the session", Commands.facts(.init()).back != nil)
        func unfold() -> MIconButton? { frame.inside.subviews.compactMap { $0 as? MIconButton }.first }
        check("no way back needed while the sidebar is there", unfold()?.isHidden == true && made?.corner == false)
        wc.setSidebarOpen(false); wait(0.7)
        check("folded, every page has the button that brings it back", unfold()?.isHidden == false && unfold()?.frame == StageCorner.rect && frame.inside.subviews.last === unfold() && made?.corner == true, unfold()?.frame ?? .zero)
        unfold()?.perform(); wait(0.7)
        check("and it does", wc.sidebarOpen && unfold()?.isHidden == true && made?.corner == false, [wc.sidebarOpen, unfold()?.isHidden ?? false, made?.corner ?? true])
        Commands.run(.back); wait(0.6)
        check("and goes to it", wc.tabs.selectedID == c && desk.page == nil && !wc.stage.isHidden && made?.visible == false)
        desk.show(.project(bar.data.projects[0].path)); wait(0.3)
        check("a project's row lies on paper while its page is open", (bar.list.rows[SideList.project(bar.data.projects[0].path)] as? SideRow)?.isSelected == true)
        wc.select(b); wait(0.5)
        check("a session takes the sheet back", desk.page == nil && wc.stage.focusedTabID == b)
        desk.close([b]); wait(0.5)
        check("closing a project's last session shows its page", desk.page?.place == .project(bar.data.projects.first { $0.path.hasSuffix("harbor") }?.path ?? base + "/harbor"), desk.page?.place ?? "none")
        check("and the project is lit, with or without a session", (bar.list.rows.values.compactMap { $0 as? SideProjectRow }.filter(\.isSelected).map(\.title)) == ["harbor"] && !bar.top.new.isSelected, bar.data.page ?? "no page")

        // Pressed by VoiceOver or another helper, through the real interface: it says that it was done
        final class Said: @unchecked Sendable { var out: [String: Int32] = [:], over = false }
        let said = Said(), names = ["orchard", "New session", "New project"]
        Thread.detachNewThread {
            let me = AXUIElementCreateApplication(getpid())
            AXUIElementSetMessagingTimeout(me, 5)
            func value(_ e: AXUIElement, _ k: String) -> Any? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil }
            func find(_ e: AXUIElement, _ name: String, _ deep: Int) -> AXUIElement? {
                if (value(e, kAXDescriptionAttribute) as? String ?? value(e, kAXTitleAttribute) as? String) == name, (value(e, kAXRoleAttribute) as? String) != "AXStaticText" { return e }
                guard deep > 0 else { return nil }
                for c in value(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] { if let f = find(c, name, deep - 1) { return f } }
                return nil
            }
            for n in names { said.out[n] = find(me, n, 12).map { AXUIElementPerformAction($0, kAXPressAction as CFString).rawValue } ?? 1 }
            said.over = true
        }
        wait(30) { said.over }
        if said.out.values.allSatisfy({ $0 == AXError.apiDisabled.rawValue || $0 == 1 }) { print("  (macOS lets no helper in here: \(said.out))") } else { check("pressed by a helper, it says it was done", said.out.values.allSatisfy { $0 == 0 }, said.out) }
        wc.dismissSheet(); wait(0.4)

        // At rest
        desk.finishClosing(); wc.select(c); wait(1.5)
        func moving(_ l: CALayer) -> Int { (l.animationKeys()?.count ?? 0) + (l.sublayers ?? []).reduce(0) { $0 + moving($1) } }
        check("nothing moves at rest", moving(bar.layer!) + moving(frame.work.back.layer!) == 0, moving(bar.layer!))

        print(failed == 0 ? "window: all \(n) checks passed" : "window: \(failed) of \(n) failed")
        leave(failed == 0 ? 0 : 1)
    }
}

/// A picture of the whole window with the prototype's day in it: the real frame, sidebar, panes and panel, real terminals showing a
/// sample, a made-up repository for the panel. Off screen; nothing of the person's.
///
///   LUAR_LOOK=paper Luar --component-png side whole --debug-control --samples <json> --to <file.png> [--light] [--busy] [--size 1440x900] [--folded] [--inbox] [--panel] [--page files] [--home | --project]
@MainActor
enum WholeWindowPicture {
    private struct Sample: Decodable {
        struct File: Decodable { var path: String; var add: Int; var del: Int }
        struct Ring: Decodable { var name: String; var crest: String; var used: Double; var standing: String }
        var key: String, title: String, project: String, branch: String?, lantern: String, wants: Bool, voice: String, elapsed: Double?, files: [File], ahead: Int, context: Double?, account: Ring?, text: String
    }

    static func run() -> Never {
        let args = CommandLine.arguments, busy = args.contains("--busy"), light = args.contains("--light")
        guard Look.paper, MainWindowController.isTestInstance, let to = SidePreview.value("--to"), let file = SidePreview.value("--samples"), let data = FileManager.default.contents(atPath: file),
              let all = try? JSONDecoder().decode([Sample].self, from: data) else { print("needs LUAR_LOOK=paper, --debug-control, --samples and --to"); exit(2) }
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        app.finishLaunching()
        DT.registerFonts()
        MMotion.enabled = false
        let panel = PanelSample(state: "working", busy: busy, empty: false)
        let wc = MainWindowController.shared
        guard let w = wc.window as? LuarWindow, let desk = wc.desk else { exit(1) }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(origin: NSPoint(x: -5000, y: -5000), size: SidePreview.size(NSSize(width: 1440, height: 900))), display: false)
        var day = SideSample.make(busy: busy), ids: [UUID] = []
        for key in busy ? ["p0", "p1", "p2", "p3"] : ["s-queue"] {
            guard let s = all.first(where: { $0.key == key }) else { continue }
            let tab = wc.tabs.open(Launch(kind: .shell, cwd: NSTemporaryDirectory(), configDir: nil), account: nil, theme: wc.theme)
            tab.poseAsClaude = true
            let f = NSTemporaryDirectory() + "luar-whole-\(tab.id.uuidString.prefix(8)).txt"
            try? s.text.write(toFile: f, atomically: true, encoding: .utf8)
            tab.core.send("clear; cat '\(f)'; rm -f '\(f)'; read -rs\r")
            var facts = PaneFacts(id: tab.id, title: s.title, project: s.project, projectPath: "/tmp", branch: s.branch, lantern: LanternState(rawValue: s.lantern) ?? .idle, isShell: false, wantsYou: s.wants, voice: s.voice)
            facts.clock = s.elapsed.map { Date().addingTimeInterval(-$0) }
            facts.files = s.files.map { .init(path: $0.path, added: $0.add, removed: $0.del) }
            facts.counted = true; facts.ahead = s.ahead; facts.contextLeft = s.context
            facts.account = s.account.map { .init(id: $0.name, name: $0.name, crest: $0.crest, used: CGFloat($0.used), standing: AccountStanding(rawValue: $0.standing) ?? .fine, says: $0.name) }
            PaneKeeper.posed[tab.id] = facts
            ids.append(tab.id)
            // the same one in the sidebar
            if let i = day.sessions.firstIndex(where: { $0.face.title == s.title }) {
                let o = day.sessions[i].face
                var n = SessionFace(id: tab.id, title: o.title, state: o.state, line: o.line, since: o.since, subagents: o.subagents, word: o.word)
                n.beats = o.beats
                day.sessions[i].face = n
            }
        }
        day.selected = ids[0]
        desk.sample = day
        if args.contains("--inbox") { desk.sidebar.setStyle(.inbox, animated: false) }
        wc.isOpen = true
        w.orderFrontRegardless()
        wc.tabs.select(ids[0])
        if ids.count == 4 {
            wc.stage.putGrid(StageGrid(grid: PaneGrid([[ids[0], ids[2]], [ids[1], ids[3]]]), focused: ids[0]))
            wc.tabs.refresh()
        }
        desk.change(glides: false) { s in
            s.panelWanted = !desk.frame.isSmall || args.contains("--panel")
            s.panelAsked = args.contains("--panel")
            s.folded = args.contains("--folded")
        }
        if args.contains("--home") || args.contains("--project") {
            Pages.install()
            desk.show(args.contains("--home") ? .home(project: nil) : .project(panel.root))
        }
        wc.sync()
        wait(3.5)
        wc.pane.sidePanel.setContext(panel.context)
        for p in wc.stage.panes { p.blocksOverlay.isHidden = true }
        if let page = SidePreview.value("--page") { wc.pane.sidePanel.show(page) }
        // the window hands it the real session every time something changes
        for _ in 0..<20 { wc.pane.sidePanel.setContext(panel.context); wait(0.15) }
        for v in MainWindowController.terminalViews(in: w.contentView) { v.suspendsRenderingWhenNotVisible = false }
        wait(0.5)
        desk.sidebar.reveal()
        wc.pane.sidePanel.setContext(panel.context)
        w.contentView?.layoutSubtreeIfNeeded()
        let ok = MainWindowController.capture(w, to: to)
        print(desk.frame.room, wc.stage.debugDescription(tabs: wc.tabs))
        for t in wc.tabs.tabs { t.core.terminate() }
        wait(0.3)
        panel.remove()
        exit(ok ? 0 : 1)
    }
}
#endif
