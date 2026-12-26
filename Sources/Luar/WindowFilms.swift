import AppKit

// The films of the window itself: its sidebar, sheet, panes, panel and pages (Film.swift says how to run them).
#if DEBUG
@MainActor
enum WindowFilms {
    static let all: [Film.Scene] = sidebar + pages + pins + room + LiveIconFilms.all

    // MARK: The window

    private static var base = "", account: Account!
    static var harbor: String { base + "/harbor" }
    static var orchard: String { base + "/orchard" }

    /// The real window off every screen, with made-up folders and something that prints like Claude in Claude's place.
    static func open() -> (window: NSWindow, close: () -> Void)? {
        base = TurnChanges.normalize(NSTemporaryDirectory() + "akari-film-\(getpid())")
        let fm = FileManager.default, before = Set(UserDefaults.standard.dictionaryRepresentation().keys)
        for n in ["harbor", "orchard", "account"] { try? fm.createDirectory(atPath: base + "/" + n, withIntermediateDirectories: true) }
        try? "hello\n".write(toFile: harbor + "/readme.md", atomically: true, encoding: .utf8)
        let lines = (1...30).map { "  \($0 % 4 == 0 ? "●" : " ") Line \($0) of what Claude has said so far, long enough to see it wrap or move" }.joined(separator: "\\r\\n")
        // The window server can't photograph a Metal layer of a window that is off every screen. When it is timed, it stays on.
        SwiftTermCore.useMetal = SwiftTermCore.useMetal && CommandLine.arguments.contains("--metal")
        PtyHost.claudeCommandOverride = "stty raw -echo; printf '\(lines)\\r\\n'; cat -v"
        account = Account(index: 1, name: "live", dir: URL(fileURLWithPath: base + "/account"), isPrimary: false)
        let wc = MainWindowController.shared
        guard let w = wc.window as? MochiWindow, let akari = wc.akari else { return nil }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -4000, y: -4000, width: 1440, height: 900), display: false)
        wc.isOpen = true
        w.orderBack(nil)
        akari.shown(true)
        Pages.install()
        wc.sync()
        return (w, {
            for t in wc.tabs.tabs + wc.tabs.parked where t.core.isRunning { t.core.terminate() }
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            try? fm.removeItem(atPath: base)
            for k in Set(UserDefaults.standard.dictionaryRepresentation().keys).subtracting(before) where !k.hasPrefix("NS") && !k.hasPrefix("Apple") { UserDefaults.standard.removeObject(forKey: k) }
        })
    }

    @MainActor private struct Stage {
        let f: Film
        var wc: MainWindowController { f.wc }
        var akari: AkariWindow { f.wc.akari! }
        var bar: AkariSidebar { akari.sidebar }
        var frame: AkariFrame { akari.frame }

        @discardableResult func session(_ folder: String, _ name: String) -> UUID {
            let id = wc.openTab(Launch(kind: .claude(resume: nil), cwd: folder, configDir: account.dir.path), account: account)
            wc.select(id)
            f.wait(8) { wc.tabs.tab(id)?.core.shellPid ?? 0 > 0 }
            SidebarNames.set(name, tabId: id, claudeSessionId: nil)
            f.wait(4) { bar.order.contains(id) }
            for v in MainWindowController.terminalViews(in: f.window.contentView) { v.suspendsRenderingWhenNotVisible = false }
            f.wait(6) { wc.tabs.tab(id)?.core.visibleText().contains("Line 30") == true }
            f.wait(0.5)
            return id
        }
        func row(_ id: UUID) -> SideSessionRow? { bar.list.rows[SideList.session(id)] as? SideSessionRow }
        func project(_ path: String) -> SideProjectRow? { bar.list.rows[SideList.project(path)] as? SideProjectRow }
        /// Every row of the list by its name.
        func rows() -> [String: NSView] {
            Dictionary(bar.list.rows.filter { !$0.value.isHidden }.map { k, v in ((v as? SideRow).map { "“\($0.title)”" } ?? (v as? SideHeading).map { "the heading \($0.label.title)" } ?? (v is MEmptyState ? "the empty state" : "the note \(k)"), v) }, uniquingKeysWith: { a, _ in a })
        }
        /// Every drawing and lantern in the sidebar that is there open and folded.
        func drawings() -> [String: NSView] {
            let rows: [SideRow] = bar.top.starts + bar.list.rows.values.compactMap { $0 is SideShellRow ? nil : $0 as? SideRow }
            return Dictionary(rows.compactMap { r -> (String, NSView)? in if case .view(let l) = r.leading { return ("the drawing of " + r.title, l) }; return nil }, uniquingKeysWith: { a, _ in a })
        }
        func sidebarOnly(_ high: CGFloat = 400) { f.crop = NSRect(x: 0, y: 0, width: bar.frame.width, height: high); f.followAll { rows() } }
        func pane(_ id: UUID) -> NSView? { wc.stage.panes.first { $0.tabID == id }?.view }
        func button(_ v: NSView, _ name: String) -> MIconButton? {
            if let b = v as? MIconButton, b.accessibilityText?.hasPrefix(name) == true { return b }
            return v.subviews.lazy.compactMap { button($0, name) }.first
        }
        func followSheet() {
            f.follow("the sheet") { frame.work.back }
            f.follow("the panel", mayLeave: true, changes: true) { frame.panelPaper.isHidden ? nil : frame.panelPaper.back }
        }
        func followHome() {
            f.follow("the greeting", mayLeave: true) { (akari.page as? HomePage)?.parts.hello }
            f.follow("the box", mayLeave: true) { (akari.page as? HomePage)?.box.box }
            f.follow("the hills", mayLeave: true) { (akari.page as? HomePage)?.parts.hills }
        }
    }
    private static func scene(_ name: String, _ says: String, _ run: @escaping @MainActor (Film, Stage) -> Void) -> Film.Scene {
        Film.Scene(name, says, stage: .app) { f in run(f, Stage(f: f)) }
    }

    /// As a click on the switch does it.
    private static func pick(_ s: Stage, _ st: SideStyle) { s.bar.top.views.selectedIndex = st == .inbox ? 1 : 0; s.bar.top.onStyle?(st) }

    // MARK: The sidebar

    private static let sidebar: [Film.Scene] = [
        scene("side-last", "The only session is closed from its row, and taken back") { f, s in
            let a = s.session(harbor, "Queue uploads")
            s.sidebarOnly()
            f.point(at: s.row(a))
            f.settle()
            f.take("closed, the pointer on it", for: 0.5) { if let r = s.row(a), let b = s.button(r, "Close session") { f.click(b) } }
            f.wait(0.6)
            f.expect("the empty state is there", s.rows()["the empty state"] != nil, s.rows().keys.sorted())
            f.take("Undo", for: 0.5) { Commands.run(.reopen) }
            f.wait(0.4)
            f.expect("the row is back", s.row(a)?.isHidden == false && s.rows()["the empty state"] == nil, s.rows().keys.sorted())
            f.take("closed and taken back at once", for: 0.5, at: [(0.09, { Commands.run(.reopen) })]) { s.wc.requestClose(a, from: nil) }
            s.bar.setStyle(.inbox, animated: false); f.point(at: s.row(a)); f.settle()
            f.take("in the inbox", for: 0.5) { s.wc.requestClose(a, from: nil) }
            f.wait(0.5)
            f.expect("the empty state is there in the inbox", s.rows()["the empty state"] != nil, s.rows().keys.sorted())
        },
        scene("side-close", "One of three is closed with the pointer on it") { f, s in
            let a = s.session(harbor, "Queue uploads"), b = s.session(harbor, "Fix the calendar"), c = s.session(orchard, "Load the archive")
            s.wc.select(c); s.sidebarOnly(); f.point(at: s.row(a)); f.settle()
            f.take("the first of two", for: 0.5) { s.wc.requestClose(a, from: nil) }
            f.wait(0.3)
            f.expect("no gap is left", !s.bar.list.rows.values.contains { ($0 as? SideRow)?.isGap == true })
            f.take("Undo", for: 0.5) { Commands.run(.reopen) }
            f.wait(0.3)
            f.take("both, one after the other", for: 0.5, at: [(0.1, { s.wc.requestClose(b, from: nil) })]) { s.wc.requestClose(a, from: nil) }
            f.wait(0.3)
            f.expect("the project went with its last session", s.project(harbor) == nil)
        },
        scene("side-new", "A session arrives in the list") { f, s in
            s.session(orchard, "Load the archive")
            s.sidebarOnly(); f.point(at: s.bar.top.new); f.wait(1); f.settle()
            f.take("in another project, the pointer on the sidebar", for: 0.6) { _ = s.wc.openTab(Launch(kind: .claude(resume: nil), cwd: harbor, configDir: account.dir.path), account: account); s.wc.tabs.select(s.wc.tabs.tabs.last?.id) }
            f.wait(0.5)
            f.expect("the session you are in is in the list", s.wc.tabs.selectedID.flatMap { s.row($0) }?.isSelected == true)
        },
        scene("side-day", "A day in the list: words, lanterns, order, groups") { f, s in
            var d = SideSample.make(busy: true)
            s.akari.sample = d; f.settle(); s.sidebarOnly()
            f.take("Claude does something new and asks", for: 0.6) {
                d.sessions[0].face.line = "Running the tests"; d.sessions[0].face.beats += 1
                d.sessions[2].face.state = .needs; d.sessions[2].face.line = "Wants to change the totals"; d.sessions[2].unseen = true
                s.akari.sample = d
            }
            f.crop = NSRect(x: 0, y: 0, width: s.bar.frame.width, height: 780)
            f.take("a project moves up", for: 0.5) { d.projects.swapAt(2, 4); s.akari.sample = d }
            f.take("turned round halfway", for: 0.5, at: [(0.1, { d.projects.swapAt(2, 4); s.akari.sample = d })]) { d.projects.swapAt(2, 4); s.akari.sample = d }
            f.crop = NSRect(x: 0, y: 0, width: s.bar.frame.width, height: 400)
            f.take("a new name", for: 0.4) { d.sessions[1].face.title = "Calendar"; s.akari.sample = d }
            s.bar.setStyle(.inbox, animated: false); f.settle()
            f.take("inbox: from Working to Needs you", for: 0.6) { d.sessions[9].face.state = .needs; d.sessions[9].face.since = Date(); s.akari.sample = d }
        },
        scene("side-style", "Projects, Inbox and back") { f, s in
            s.akari.sample = SideSample.make(busy: false); f.settle(); s.sidebarOnly()
            f.take("to the inbox", for: 0.4) { pick(s, .inbox) }
            f.take("and back", for: 0.4) { pick(s, .projects) }
            f.take("twice quickly", for: 0.4, at: [(0.05, { pick(s, .projects) })]) { pick(s, .inbox) }
            // the switch from near by, by the key and by ⌘K, and what it is on the rail
            s.wc.setSidebarOpen(true); f.settle()
            f.look(at: s.bar.top.views, by: 6)
            f.take("the switch, by its key", for: 0.4) { Commands.run(.sidebarStyle) }
            f.expect("the key chose the inbox", s.bar.top.views.selectedIndex == 1)
            f.take("and back", for: 0.4) { Commands.run(.sidebarStyle) }
            f.take("turned round halfway", for: 0.4, at: [(0.13, { Commands.run(.sidebarStyle) })]) { Commands.run(.sidebarStyle) }
            s.wc.setSidebarOpen(false); f.settle(); f.wait(0.4)
            f.look(at: s.bar.top.flip, by: 6)
            f.take("on the rail", for: 0.4) { f.click(s.bar.top.flip) }
            f.take("and back", for: 0.4) { f.click(s.bar.top.flip) }
            f.take("turned round halfway", for: 0.4, at: [(0.1, { f.click(s.bar.top.flip) })]) { f.click(s.bar.top.flip) }
        },
        scene("side-fold", "A project is folded and unfolded in the list") { f, s in
            s.akari.sample = SideSample.make(busy: false); f.settle(); s.sidebarOnly()
            let row = s.project("/demo/harbor")
            f.point(at: row, row?.arrowForChecks); f.settle()
            @MainActor func arrow() { if let r = s.project("/demo/harbor") { f.click(r, r.arrowForChecks) } }
            f.take("folded", for: 0.45) { arrow() }
            f.take("unfolded", for: 0.45) { arrow() }
            f.take("turned round halfway", for: 0.45, at: [(0.1, { s.bar.toggle("/demo/harbor") })]) { s.bar.toggle("/demo/harbor") }
        },
        scene("side-pin", "Projects are pinned and unpinned: rows, sessions and headings") { f, s in
            var d = SideSample.make(busy: false)
            let was = d.projects.map(\.path)
            /// As `arranged` shows it: pinned ones first, else in their order.
            @MainActor func pin(_ names: String...) {
                for i in d.projects.indices where names.contains(d.projects[i].name) { d.projects[i].pinned.toggle() }
                let at = { (p: SideProject) in (p.pinned ? 0 : 100) + was.firstIndex(of: p.path)! }
                d.projects.sort { at($0) < at($1) }
                s.akari.sample = d; s.bar.showNow(d)
            }
            s.akari.sample = d; f.settle(); s.sidebarOnly(780)
            f.take("Kiln is pinned", for: 0.5) { pin("Kiln") }
            f.wait(0.3)
            f.expect("Kiln and its session stand under Pinned", s.project("/demo/kiln")!.frame.maxY < s.rows()["the heading Projects"]!.frame.minY)
            f.take("and unpinned", for: 0.5) { pin("Kiln") }
            f.take("turned round halfway", for: 0.5, at: [(0.1, { pin("Kiln") })]) { pin("Kiln") }
            f.take("three, one after the other", for: 0.6, at: [(0.08, { pin("Postbox") }), (0.16, { pin("Fieldnotes") })]) { pin("Kiln") }
            f.wait(0.3)
            f.take("the last one: Projects goes, and its buttons come to Pinned", for: 0.5) { pin("Orchard data pipeline and nightly imports") }
            f.wait(0.3)
            f.expect("one heading, with the buttons", s.rows()["the heading Projects"] == nil && (s.rows()["the heading Pinned"] as? SideHeading)?.label.accessory != nil, s.rows().keys.sorted())
            f.take("one unpinned: Projects is back", for: 0.6) { pin("Ledger") }
            f.wait(0.3)
            f.take("gone and back at once", for: 0.6, at: [(0.05, { pin("Ledger") })]) { pin("Ledger") }
            f.wait(0.3)
            pin(d.projects.filter(\.pinned).map(\.name)[0]); for n in d.projects.filter(\.pinned).map(\.name) { pin(n) }
            f.settle(); f.wait(0.4)
            f.expect("none is pinned", s.rows()["the heading Pinned"] == nil, s.rows().keys.sorted())
            f.take("the first one ever", for: 0.5) { pin("Harbor") }
            f.wait(0.3)
            s.wc.setSidebarOpen(false); f.wait(0.6); f.settle(); f.crop = NSRect(x: 0, y: 0, width: 90, height: 780)
            f.take("on the rail", for: 0.5) { pin("Kiln") }
            s.wc.setSidebarOpen(true); f.wait(0.6)
        },
        scene("side-shells", "A shell comes, is called by what it runs, has news and goes") { f, s in
            let a = s.session(harbor, "Queue uploads")
            s.session(orchard, "Load the archive")
            s.sidebarOnly()
            var id: UUID?
            f.take("opened", for: 0.5) { s.wc.startShell(in: harbor); id = s.wc.tabs.selectedID }
            f.wait(4) { id.map { s.wc.tabs.tab($0)?.core.shellPid ?? 0 > 0 } == true }; f.wait(1.5)
            guard let id else { f.fault("no shell"); return }
            @MainActor func shell() -> SideShellRow? { s.bar.list.rows[SideList.session(id)] as? SideShellRow }
            f.expect("a line under its project", shell()?.title == "Shell")
            f.forget()
            s.wc.tabs.tab(id)?.core.send("sleep 4\r"); f.wait(0.2); s.wc.select(a); f.wait(0.6)   // (the mark beside a running command turns)
            f.take("a command gives it its name after a second", for: 0.8) {}
            f.expect("it is called by it", shell()?.title == "sleep 4", shell()?.title ?? "none")
            f.take("it ends while nobody looks", for: 3) {}
            f.expect("its name is strong", shell()?.titleWeight == .semibold)
            f.take("looked at", for: 0.6) { s.wc.select(id) }
            f.wait(0.3)
            f.followAll { s.rows() }
            f.take("closed", for: 0.5) { s.wc.requestClose(id, from: nil) }
            f.wait(0.4)
            var d = SideSample.make(busy: false)
            AkariSidePreview.shells(&d, "many")
            s.akari.sample = d; s.bar.showNow(d); f.settle(); s.sidebarOnly(900)
            f.take("a project with shells is shut", for: 0.5) { s.bar.toggle("/demo/harbor") }
            f.take("and opened", for: 0.5) { s.bar.toggle("/demo/harbor") }
            f.forget()
            f.crop = NSRect(x: 0, y: 0, width: s.bar.frame.width, height: 900)
            f.take("folded to the rail", for: 0.6) { s.wc.setSidebarOpen(false) }
            f.wait(0.4)
            f.take("and back", for: 0.6) { s.wc.setSidebarOpen(true) }
        },
        scene("side-hand", "Hover, press and choosing") { f, s in
            let d = SideSample.make(busy: false)
            s.akari.sample = d; f.settle(); s.sidebarOnly()
            let one = s.bar.list.rows[SideList.session(d.sessions[1].id)]!, two = s.bar.list.rows[SideList.session(d.sessions[2].id)]!
            f.take("the pointer comes and goes on", for: 0.4, at: [(0.15, { f.point(at: two) })]) { f.point(at: one) }
            f.take("pressed and let go elsewhere", for: 0.35, at: [(0.12, { f.point(at: nil); f.release() })]) { f.press(one) }
            var e = d
            f.take("another one is chosen", for: 0.35) { e.selected = d.sessions[1].id; s.akari.sample = e }
            f.take("quickly down the list", for: 0.35, at: [(0.06, { e.selected = d.sessions[3].id; s.akari.sample = e })]) { e.selected = d.sessions[2].id; s.akari.sample = e }
        },
        scene("side-buttons", "Buttons come to rows with long names, and go") { f, s in
            let d = SideSample.make(busy: true)
            s.akari.sample = d; f.settle(); s.wc.setSidebarOpen(true)
            let one = s.bar.list.rows[SideList.session(d.sessions[2].id)] as! SideRow, project = s.project("/demo/orchard")!
            f.look(at: one, by: 6)
            f.take("a session", for: 0.35) { f.point(at: one) }
            f.take("and away", for: 0.35) { f.point(at: nil) }
            f.take("only passing", for: 0.35, at: [(0.05, { f.point(at: nil) })]) { f.point(at: one) }
            s.bar.setShut(["/demo/orchard"]); f.settle()
            project.scrollToVisible(project.bounds); f.look(at: project, by: 6)
            f.take("a project that is shut, with its arrow", for: 0.35) { f.point(at: project) }
            f.take("and away", for: 0.35) { f.point(at: nil) }
        },
        scene("side-rename", "A session is renamed in its row") { f, s in
            let a = s.session(harbor, "Queue uploads")
            s.sidebarOnly(); f.settle()
            f.take("the field opens", for: 0.35) { _ = s.bar.rename(a) }
            f.take("and closes", for: 0.35) { s.f.window.makeFirstResponder(s.bar.list) }
        },
    ]

    // MARK: For `sample`

    /// Not films: the same thing over and over, to see where the time goes (`sample <pid> 5 1`).
    static let loops: [Film.Scene] = [
        scene("_close", "Closed and taken back forty times") { f, s in
            let a = s.session(harbor, "Queue uploads")
            print("ready \(getpid())"); fflush(stdout); f.wait(1)
            for _ in 0..<40 { s.wc.requestClose(a, from: nil); f.wait(0.08); Commands.run(.reopen); f.wait(0.08) }
        },
        scene("_send", "Home and back forty times") { f, s in
            let a = s.session(harbor, "Queue uploads"); s.wc.setPanelOpen(true)
            print("ready \(getpid())"); fflush(stdout); f.wait(1)
            for _ in 0..<40 { Commands.run(.home); f.wait(0.08); s.wc.select(a); f.wait(0.08) }
        },
    ]

    // MARK: Pages

    private static let pages: [Film.Scene] = [
        scene("home", "From a session to Home and back") { f, s in
            let a = s.session(harbor, "Queue uploads")
            s.wc.setPanelOpen(true); f.wait(1); s.followSheet(); s.followHome()
            f.take("⌘N", for: 0.6) { Commands.run(.newSession) }
            f.wait(1)
            f.expect("the box has the keyboard", (s.akari.page as? HomePage).map { f.window.firstResponder === $0.box.box.text } == true)
            f.take("Back", for: 0.6) { Commands.run(.back) }
            f.wait(1)
            f.take("again, and back halfway", for: 0.6, at: [(0.1, { s.wc.select(a) })]) { Commands.run(.home) }
            f.wait(1)
            f.take("again, once it was there", for: 0.6) { Commands.run(.home) }
        },
        scene("home-plus", "New session while the box is there already") { f, s in
            s.session(harbor, "Queue uploads"); Commands.run(.home); f.wait(1)
            s.followHome()
            f.crop = NSRect(x: 0, y: 0, width: 1440, height: 560)
            f.take("the row over the list", for: 0.6) { f.click(s.bar.top.new) }
            f.expect("it is no place, so it isn't lit", !s.bar.top.new.isSelected)
            f.expect("the box has the keyboard", (s.akari.page as? HomePage).map { f.window.firstResponder === $0.box.box.text } == true)
        },
        scene("home-send", "The first prompt becomes a session") { f, s in
            s.session(orchard, "Load the archive"); Commands.run(.home); f.wait(1)
            guard let home = s.akari.page as? HomePage else { f.fault("no Home"); return }
            home.box.show(harbor)
            home.box.add("Make the harbour map load twice as fast"); f.wait(0.4)
            s.followSheet()
            f.take("sent", for: 0.9) { home.box.sendForFilm() }
            f.wait(1)
            f.expect("a session has the sheet", s.akari.page == nil && s.wc.tabs.selectedID != nil)
        },
        scene("project", "A project's page, from its row and its +") { f, s in
            s.session(orchard, "Load the archive"); let b = s.session(harbor, "Queue uploads"); s.wc.select(b)
            s.wc.setPanelOpen(true); f.wait(1); s.followSheet()
            f.follow("its name", mayLeave: true) { (s.akari.page as? ProjectPage)?.nameForFilm }
            f.follow("its box", mayLeave: true) { (s.akari.page as? ProjectPage)?.box.box }
            f.point(at: s.project(harbor)); f.settle()
            f.take("+ on its row", for: 0.6) { if let r = s.project(harbor), let b = s.button(r, "New session in") { f.click(b) } }
            f.wait(0.6)
            f.expect("its own page is there", s.akari.page?.place == .project(harbor), s.akari.page?.place ?? "none")
            f.expect("its box has the keyboard", (s.akari.page as? ProjectPage).map { f.window.firstResponder === $0.box.box.text } == true)
            f.take("⌘N while it is there", for: 0.6) { Commands.run(.newSession) }
            f.expect("it stays", s.akari.page?.place == .project(harbor))
            f.take("another project", for: 0.6) { if let r = s.project(orchard) { f.click(r) } }
            f.wait(0.6)
            f.take("back to the session", for: 0.6) { s.wc.select(b) }
        },
    ]

    private static let pins: [Film.Scene] = [
        scene("project-pin", "The pin beside a project's name, and its row") { f, s in
            s.session(orchard, "Load the archive"); s.session(harbor, "Queue uploads")
            Commands.hooks.project?(harbor); f.wait(1)
            guard let page = s.akari.page as? ProjectPage else { f.fault("no page"); return }
            f.follow("the pin") { page.pin }
            f.follow("the name") { page.nameForFilm }
            f.followAll { s.rows() }
            f.crop = NSRect(x: 0, y: 40, width: 1000, height: 420)
            f.point(at: page.pin); f.settle(); f.wait(0.7)
            f.take("pinned by a click", for: 0.6) { f.click(page.pin) }
            f.wait(0.3)
            f.expect("it is pinned, says so, and its row is under Pinned", PinnedProjects.isPinned(harbor) && page.pin.symbol == "pin-filled" && page.pin.toolTip == "Unpin" && s.bar.data.projects.first?.pinned == true)
            f.look(at: page.pin, by: 14)
            f.take("near by: unpinned", for: 0.4) { f.click(page.pin) }
            f.wait(0.3)
            f.expect("it stays in the list", s.project(harbor) != nil && !PinnedProjects.isPinned(harbor))
            f.take("pinned", for: 0.45) { f.click(page.pin) }
            f.wait(0.3)
            f.take("turned round halfway", for: 0.5, at: [(0.1, { f.click(page.pin) })]) { f.click(page.pin) }
            f.take("three times quickly", for: 0.5, at: [(0.07, { f.click(page.pin) }), (0.14, { f.click(page.pin) })]) { f.click(page.pin) }
            f.wait(0.3)
            let on = PinnedProjects.isPinned(harbor)
            f.take("from the menu on its row", for: 0.5) { PinnedProjects.byHand(harbor, !on, s.wc) }
            f.wait(0.3)
            f.expect("the page followed", page.pin.symbol == (on ? "pin" : "pin-filled"))
            let calm = Calm.pretend
            Calm.pretend = .reduced; MMotion.forceReduce = true
            f.forget()
            f.crop = NSRect(x: 0, y: 40, width: 540, height: 420)
            f.take("Movement reduced", for: 0.4) { f.click(page.pin) }
            f.wait(0.2)
            if PinnedProjects.isPinned(harbor) { PinnedProjects.byHand(harbor, false, s.wc) }
            Calm.pretend = calm; MMotion.forceReduce = false
        },
    ]

    // MARK: Room

    private static let room: [Film.Scene] = [
        scene("fold", "The sidebar folds to its rail over a session") { f, s in
            s.session(orchard, "Load the archive"); s.session(harbor, "Queue uploads"); s.wc.setPanelOpen(true); f.wait(1); s.followSheet()
            f.followAll { s.drawings() }
            f.take("by its button", for: 0.7) { f.click(s.bar.top.fold) }
            f.wait(0.6)
            f.expect("it is folded", s.frame.isFolded)
            f.take("back, by the button in the header", for: 0.7) { if let p = s.wc.tabs.selectedID.flatMap({ s.pane($0) }), let b = s.button(p, "Unfold sidebar") { f.click(b) } }
            f.wait(0.6)
            f.expect("it is open", !s.frame.isFolded)
            f.take("by the key, turned round halfway", for: 0.8, at: [(0.12, { Commands.run(.sidebar) })]) { Commands.run(.sidebar) }
            f.wait(0.6)
            s.wc.setPanelOpen(false); f.wait(0.8)
            f.take("without the side panel", for: 0.7) { Commands.run(.sidebar) }
            f.wait(0.6)
            f.take("and back", for: 0.7) { Commands.run(.sidebar) }
        },
        scene("fold-list", "Folding a long list, scrolled and not: rows, headings, New session and Search") { f, s in
            s.session(harbor, "Queue uploads")
            s.akari.sample = SideSample.make(busy: true); f.settle(); s.sidebarOnly(900)
            f.crop = NSRect(x: 0, y: 0, width: 300, height: 900)
            f.forget(); f.followAll { s.drawings() }
            f.take("folded", for: 0.7) { s.wc.setSidebarOpen(false) }
            f.wait(0.5)
            f.take("unfolded", for: 0.7) { s.wc.setSidebarOpen(true) }
            f.wait(0.5)
            f.forget()   // what is scrolled away has no place on the rail
            s.bar.list.enclosingScrollView?.contentView.setBoundsOrigin(NSPoint(x: 0, y: 150)); f.settle()
            f.take("scrolled", for: 0.7) { s.wc.setSidebarOpen(false) }
            f.wait(0.5)
            f.take("and back", for: 0.7) { s.wc.setSidebarOpen(true) }
        },
        scene("fold-edge", "The sidebar is pulled shut by its edge, pulled out again, and let go") { f, s in
            s.session(harbor, "Queue uploads"); s.wc.setPanelOpen(false); f.wait(1)
            let e = s.frame.sideEdge, wide = s.frame.sideWidth
            f.press(e, NSPoint(x: 6, y: 400))
            f.follow("the sheet") { s.frame.work.back }
            f.take("pulled in past its least width", for: 1, at: (1...18).map { i in (Double(i) * 0.016, { f.drag(-8) }) }) { f.drag(-8) }
            f.expect("it is folded, the button still down", s.frame.isFolded)
            f.take("pulled out again", for: 1, at: (1...12).map { i in (Double(i) * 0.016, { f.drag(8) }) }) { f.drag(8) }
            f.expect("it is open", !s.frame.isFolded)
            f.take("in once more, and let go", for: 1, at: (1...13).map { i in (Double(i) * 0.016, { f.drag(-8) }) } + [(0.3, { f.release() })]) { f.drag(-8) }
            f.wait(0.4)
            f.expect("it stays folded", s.frame.isFolded && s.frame.sideEdge.isHidden)
            f.take("opened by the key: as wide as it was", for: 0.7) { Commands.run(.sidebar) }
            f.expect("as wide as it was", s.frame.sideWidth == wide, s.frame.sideWidth)
        },
        scene("search-row", "⌘K out of its row and back into it") { f, s in
            s.session(harbor, "Queue uploads"); f.wait(1)
            f.followPaper("the card") { MSheet.current?.surface.paper }
            f.point(at: s.bar.top.search); f.settle()
            f.take("opens", for: 0.6) { f.click(s.bar.top.search) }
            f.expect("it is open", s.wc.launcher != nil)
            f.take("closes", for: 0.6) { s.wc.dismissLauncher(focus: true) }
            f.expect("nothing is lit", !s.bar.top.starts.contains(where: \.isSelected))
        },
        scene("fold-home", "The same with Home on the sheet") { f, s in
            s.session(harbor, "Queue uploads"); Commands.run(.home); f.wait(1.2); s.followSheet(); s.followHome()
            f.take("folded", for: 0.6) { s.wc.setSidebarOpen(false) }
            f.wait(0.6)
            f.take("unfolded", for: 0.6) { s.wc.setSidebarOpen(true) }
            f.wait(0.6)
            f.take("turned round halfway", for: 0.6, at: [(0.09, { s.wc.setSidebarOpen(true) })]) { s.wc.setSidebarOpen(false) }
        },
        scene("panel", "The side panel comes, goes and turns its pages") { f, s in
            s.session(harbor, "Queue uploads"); s.wc.setPanelOpen(false); f.wait(1); s.followSheet()
            f.take("opened", for: 0.6) { s.wc.setPanelOpen(true) }
            f.wait(0.8)
            f.take("Changes", for: 0.4) { s.wc.panelTabClicked("diff") }
            f.wait(0.8)
            f.take("Files", for: 0.4) { s.wc.panelTabClicked("files") }
            f.wait(0.8)
            f.take("closed", for: 0.6) { s.wc.setPanelOpen(false) }
            f.wait(0.6)
            f.take("opened and closed halfway", for: 0.6, at: [(0.1, { s.wc.setPanelOpen(false) })]) { s.wc.setPanelOpen(true) }
        },
        scene("panel-fill", "The side panel fills the window and goes back") { f, s in
            s.session(harbor, "Queue uploads"); s.wc.setPanelOpen(true); f.wait(1); s.followSheet()
            f.take("fills the window", for: 0.7) { s.akari.widen(true) }
            f.wait(0.6)
            f.take("back beside the session", for: 0.7) { s.akari.widen(false) }
            f.wait(0.6)
            f.take("turned round halfway", for: 0.7, at: [(0.1, { s.akari.widen(false) })]) { s.akari.widen(true) }
            f.wait(0.6)
            s.akari.widen(true); f.wait(0.8)
            f.take("closed from there", for: 0.7) { s.wc.setPanelOpen(false) }
        },
        scene("panes", "Beside each other, alone again, moved") { f, s in
            let a = s.session(harbor, "Queue uploads"), b = s.session(orchard, "Load the archive"); s.wc.setPanelOpen(true); f.wait(1); s.followSheet()
            for (id, n) in [(a, "the first pane"), (b, "the second pane")] { f.follow(n, mayLeave: true) { s.pane(id) } }
            f.take("split", for: 0.6) { s.bar.onSplit?(a) }
            f.wait(0.8)
            f.take("one pane closes", for: 0.6) { s.wc.closePane(at: 1) }
            f.wait(0.8)
            s.bar.onSplit?(s.wc.tabs.selectedID == a ? b : a); f.wait(1)
            f.take("its session is closed", for: 0.6) { s.wc.requestClose(s.wc.tabs.selectedID!, from: nil) }
            f.wait(0.6)
            f.take("Undo", for: 0.6) { Commands.run(.reopen) }
        },
        scene("veil", "What lies behind an open sheet: a session at work, two panes, the panel") { f, s in
            let a = s.session(harbor, "Queue uploads"); s.session(orchard, "Load the archive"); s.bar.onSplit?(a); s.wc.setPanelOpen(true); f.wait(1)
            f.followPaper("the paper") { MSheet.current?.surface.paper }
            f.take("Usage comes", for: 0.7) { s.wc.presentSheet("usage", from: s.bar.top.new) }
            f.take("into Settings", for: 0.7) { s.wc.presentSheet("settings") }
            f.take("closes", for: 0.7) { MSheet.current?.dismiss() }
        },
        scene("menus", "Every control that opens a menu, where it stands: Home, Settings, a session, the panel, a right click") { f, s in
            let a = s.session(harbor, "Queue uploads")
            f.followPaper("the menu") { MPopover.current?.surface }
            @MainActor func pickers(_ root: NSView?) -> [MInteractiveView] {
                guard let root, !root.isHidden else { return [] }
                if let b = root as? MInteractiveView, b.isEnabled, [.popUpButton, .menuButton].contains(b.accessibilityRoleValue), b.visibleRect.height > 8 { return [b] }
                return root.subviews.flatMap(pickers)
            }
            /// Opens and closes it; it must lie at its control, and stay there.
            @MainActor func through(_ place: String, _ v: MInteractiveView) {
                let name = "\(place): \(v.accessibilityText ?? (v as? MButton)?.title ?? "a control")"
                v.scrollToVisible(v.bounds); f.wait(0.1)   // half under the paper's edge, its middle would be a click beside the paper
                f.point(at: v); f.settle()
                f.take(name, for: 0.4) { f.click(v) }
                guard let m = MPopover.current else { return f.expect("\(name) opens", false) }
                let r = f.window.contentView!.convert(v.bounds, from: v), c = f.window.contentView!.convert(m.surface.cardRect, from: m.surface)
                f.expect("\(name): beside its control", c.insetBy(dx: -8, dy: -8).intersects(r) && c.minX >= 8 && c.maxX <= f.window.contentView!.bounds.width - 8, "\(c) for \(r)")
                f.wait(0.3)
                f.expect("\(name): stays where it opened", f.window.contentView!.convert(m.surface.cardRect, from: m.surface) == c)
                f.take("\(name), away", for: 0.35) { MPopover.current?.dismiss() }
            }
            Commands.run(.home); f.wait(1)
            let home = pickers(s.akari.page?.view)
            f.expect("Home has pickers", !home.isEmpty)
            home.prefix(3).forEach { through("Home", $0) }
            if home.count > 1 {
                f.click(home[0]); f.wait(0.3); f.forget()
                f.take("from one straight to the next", for: 0.5) { MPopover.current?.dismiss(); f.click(home[1]) }
                MPopover.current?.dismiss(); f.settle(); f.followPaper("the menu") { MPopover.current?.surface }
            }
            s.wc.presentSheet("settings", from: nil); f.wait(0.6)
            pickers(MSheet.current).prefix(2).forEach { through("Settings", $0) }
            MSheet.current?.dismiss(); f.settle()
            s.wc.select(a); s.wc.setPanelOpen(true); f.wait(1)
            for b in [s.pane(a).flatMap { s.button($0, "More") }].compactMap({ $0 }) { through("the pane", b) }
            s.wc.panelTabClicked("preview"); f.wait(0.8)
            pickers(s.frame.panelPaper).prefix(2).forEach { through("Preview", $0) }
            (s.wc.pane.sidePanel.show("preview") as? PreviewPage)?.open(URL(fileURLWithPath: harbor + "/readme.md"), line: nil); f.wait(1.5)
            pickers(s.frame.panelPaper).prefix(3).forEach { through("Preview, over a document", $0) }
            if let r = s.row(a) {
                f.point(at: r); f.settle()
                f.take("a right click on a row", for: 0.4) { if let e = NSEvent.mouseEvent(with: .rightMouseDown, location: Film.pointer!, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: f.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { r.rightMouseDown(with: e) } }
                f.expect("the row's menu opens", MPopover.current != nil)
                f.take("away", for: 0.35) { MPopover.current?.dismiss() }
            }
        },
        scene("switch", "From one session to another") { f, s in
            let a = s.session(harbor, "Queue uploads"), b = s.session(orchard, "Load the archive"); s.wc.setPanelOpen(true); f.wait(1); s.followSheet()
            f.take("the one above", for: 0.4) { s.wc.select(a) }
            f.wait(0.5)
            f.take("there and back quickly", for: 0.4, at: [(0.06, { s.wc.select(a) })]) { s.wc.select(b) }
        },
        scene("edge", "An edge under the pointer, dragged too far, let go") { f, s in
            s.session(harbor, "Queue uploads"); s.wc.setPanelOpen(true); f.wait(1)
            f.crop = NSRect(x: 180, y: 300, width: 330, height: 200)
            let e = s.frame.sideEdge
            f.follow("the edge") { s.frame.work.back }
            f.take("the pointer comes and goes", for: 0.4, at: [(0.4, { f.point(at: nil) })]) { f.point(at: e, NSPoint(x: 6, y: 400)) }
            f.press(e, NSPoint(x: 6, y: 400))
            f.forget()
            f.take("pulled past its end", for: 0.1, at: (1...14).map { i in (Double(i) * 0.016, { f.drag(12) }) }) { f.drag(12) }
            f.follow("the sheet") { s.frame.work.back }
            f.take("let go", for: 0.5) { f.release() }
            f.expect("it is as wide as it may be", s.frame.sideWidth == RoomAsk.sideMax, s.frame.sideWidth)
        },
        scene("lights", "The lights leave for full screen, and come back") { f, s in
            s.akari.sample = SideSample.make(busy: false); f.settle()
            let end = s.bar.top.lightsEnd
            f.crop = NSRect(x: 0, y: 0, width: 330, height: 300)
            f.follow("the first button") { s.bar.top.fold.isHidden ? s.bar.top.flip : s.bar.top.fold }
            f.take("unfolded", for: 0.4) { s.bar.setLights(end: nil, animated: true) }
            f.take("and back", for: 0.4) { s.bar.setLights(end: end, animated: true) }
            s.wc.setSidebarOpen(false); f.wait(0.6); f.forget()
            f.follow("the switch") { s.bar.top.flip }
            f.take("on the rail", for: 0.4) { s.bar.setLights(end: nil, animated: true) }
            f.expect("the first cell is level with the unfold button", s.bar.top.flip.convert(s.bar.top.flip.bounds, to: s.bar).midY == AkariTopRow.level)
            f.take("back", for: 0.4) { s.bar.setLights(end: end, animated: true) }
        },
        scene("panes-drag", "A session is dragged over the sheet") { f, s in
            let a = s.session(harbor, "Queue uploads"); s.session(orchard, "Load the archive"); f.wait(0.5)
            let z = s.wc.stage.bounds
            f.take("onto the right half, then below", for: 0.4, at: [(0.25, { s.wc.stage.tint(for: a, at: NSPoint(x: z.midX, y: z.maxY - 40)) })]) { s.wc.stage.tint(for: a, at: NSPoint(x: z.maxX - 60, y: z.midY)) }
            f.take("and away", for: 0.3) { s.wc.stage.dropTint?.leave(); s.wc.stage.dropTint = nil }
        },
        scene("resize", "The window grows and shrinks") { f, s in
            s.session(harbor, "Queue uploads"); s.wc.setPanelOpen(true); f.wait(1)
            // everything follows the window's edge, so nothing is followed here: only what it costs and how it looks
            func to(_ w: CGFloat) -> @MainActor () -> Void { { f.window.setFrame(NSRect(x: -4000, y: -4000, width: w, height: 900), display: true) } }
            f.take("narrower, past the small window", for: 0.5, at: (1...20).map { i in (Double(i) * 0.016, to(1440 - CGFloat(i) * 24)) }, to(1440))
        },
    ]
}
#endif
