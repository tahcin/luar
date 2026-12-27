#if DEBUG
import AppKit

// A press must never be silent. Every command is pressed for real in the app as it launches, off screen, in a made-up home
// (EveryCommandWorld.swift): from the menu bar, by its key, from ⌘K and from the rows that have it; once, straight after,
// and again after it was undone; with nothing open, one session, several panes, a page or a sheet in front, the panel hidden,
// the sidebar folded and the window closed. What it promises must be seen: something on screen, in the model or on disk
// changes as its words say (`proofs`). When it can't, it says why, and its menu item is off with that reason.
//
//   LUAR_LOOK=paper Luar --every-command [all|<part>,<part>] [--say] [--only <command>,<command>]
//
// It FAILS for a command without a proof: whoever adds one to CommandList.swift says here how its effect is seen.
// The parts take a minute or less each: see `parts`. Exit 1 when anything failed.
@MainActor
enum EveryCommand {
    /// Everything there is to see, in words: two of these are compared.
    typealias Sight = [String: String]

    struct Proof {
        /// How its effect is seen, for the report.
        let seen: String
        /// Whether that happened between the two looks.
        let holds: @MainActor (_ was: Sight, _ now: Sight) -> Bool
        /// Where "why not" is enough of an answer everywhere in here (it needs a state no part makes).
        var only: String?
        init(_ seen: String, only: String? = nil, _ holds: @escaping @MainActor (Sight, Sight) -> Bool) { self.seen = seen; self.only = only; self.holds = holds }
    }

    /// One key of the look became this.
    private static func becomes(_ key: String, _ value: String, _ seen: String) -> Proof { Proof(seen) { was, now in now[key] == value && (was[key] != value || answered(was, now)) } }
    private static func flips(_ key: String, _ seen: String) -> Proof { Proof(seen) { was, now in was[key] != now[key] } }
    /// Caught on its way out of the app.
    private static func asks(_ words: String, _ seen: String) -> Proof { Proof(seen) { was, now in count(now) > count(was) && now["outside"]!.contains(words) } }
    private static func count(_ l: Sight) -> Int { Int(l["outside.count"] ?? "") ?? 0 }
    /// It was so already, and the app showed where.
    static func answered(_ was: Sight, _ now: Sight) -> Bool { was["here"] != now["here"] || now["toast"] != "" && was["toast"] != now["toast"] }

    /// The project isn't trusted yet: it says so, and offers to look.
    private static func gitWaits(_ was: Sight, _ now: Sight) -> Bool { now["toast"]!.contains(GitTrust.Wait.trust.title) && !GitTrust.Wait.trust.title.isEmpty }

    static let proofs: [Commands.ID: Proof] = {
        var p: [Commands.ID: Proof] = [:]
        p[.about] = Proof("Settings is open on What's new") { was, now in now["sheet"] == "settings" && now["settings page"] == "story" && (was != now) }
        p[.settings] = becomes("sheet", "settings", "the Settings sheet is open")
        p[.accounts] = becomes("sheet", "accounts", "the Accounts sheet is open")
        p[.activity] = becomes("sheet", "activity", "the Activity sheet is open")
        p[.usage] = becomes("sheet", "usage", "the Usage sheet is open")
        p[.firstSteps] = Proof("the first steps lie over the window, at their beginning") { _, now in now["steps"] == "0" }
        p[.hide] = asks("hide", "macOS is asked to hide the app")
        p[.hideOthers] = asks("hide others", "macOS is asked to hide the others")
        p[.showAll] = asks("show all", "macOS is asked to show everything")
        p[.quit] = asks("quit", "macOS is asked to end the app")

        p[.undo] = Proof("the text in the field goes back") { was, now in was["field"] != now["field"] }
        p[.redo] = Proof("the text in the field comes again") { was, now in was["field"] != now["field"] }
        p[.cut] = Proof("the chosen text is on the clipboard and out of the field") { was, now in was["field"] != now["field"] && was["clipboard"] != now["clipboard"] }
        p[.copy] = Proof("the chosen text is on the clipboard") { was, now in was["clipboard"] != now["clipboard"] }
        p[.paste] = Proof("the clipboard's text is in the field, or with Claude") { was, now in was["field"] != now["field"] || was["screen"] != now["screen"] }
        p[.selectAll] = Proof("everything in the field is chosen") { was, now in was["chosen"] != now["chosen"] }

        p[.palette] = Proof("⌘K is open with its caret; pressed again it is gone") { was, now in was["palette"] != now["palette"] && (now["palette"] == "" || now["keyboard"]!.contains("field")) }
        p[.newSession] = Proof("a box to write in has the caret") { was, now in now["page"] != "" && now["keyboard"] == "the start box" && (was["page"] != now["page"] || answered(was, now)) }
        p[.newProject] = becomes("sheet", "newproject", "the New project sheet is open")
        p[.newShell] = Proof("one more shell, and it is the one on screen") { was, now in number(now, "tabs") == number(was, "tabs") + 1 && was["selected"] != now["selected"] && now["selected.kind"] == "shell" }
        p[.rename] = Proof("the session's name in its header, or the project's on its page or in its row, is a field with the caret") { _, now in now["renaming"] != "" && (now["keyboard"]!.contains("field") || now["renaming"] == "row" && now["keyboard"] == "the sidebar") }
        p[.reopen] = Proof("the closed one is back and on screen") { was, now in number(now, "tabs") == number(was, "tabs") + 1 && (now["selected"] != "" || was["order"] != now["order"]) }
        p[.splitRight] = Proof("it asks what goes beside, or one more pane stands there") { was, now in was["menu"] != now["menu"] && now["menu"] != "" || number(now, "panes") > number(was, "panes") }
        p[.splitDown] = Proof("it asks what goes below, or one more pane stands there") { was, now in was["menu"] != now["menu"] && now["menu"] != "" || number(now, "panes") > number(was, "panes") }
        p[.closePane] = Proof("one pane less, and its session still there") { was, now in number(now, "panes") == number(was, "panes") - 1 && now["tabs"] == was["tabs"] }
        p[.otherAccount] = Proof("a new session on the other account is on screen") { was, now in number(now, "tabs") == number(was, "tabs") + 1 && now["selected.account"] != was["selected.account"] }
        p[.commit] = Proof("Changes is open on its draft for a commit") { was, now in gitWaits(was, now) || now["panel"] == "diff" && now["commit"] != "" && (was["commit"] != now["commit"] || was["panel"] != "diff" || answered(was, now)) }
        p[.commitAndPush] = Proof("Changes is open on its draft for a commit and a push") { was, now in gitWaits(was, now) || now["panel"] == "diff" && now["commit"] != "" && (was["commit"] != now["commit"] || was["panel"] != "diff" || answered(was, now)) }
        p[.push] = Proof("it asks before it pushes, or the push is on its way") { was, now in gitWaits(was, now) || now["panel"] == "diff" && (was["ask"] != now["ask"] || was["words"] != now["words"] || answered(was, now)) }
        p[.stop] = Proof("Claude got the Escape key and stops") { was, now in was["selected.state"] != now["selected.state"] }
        p[.close] = Proof("it is gone, or the question before that stands there; a sheet goes first and the window last") { was, now in
            if was["sheet"] != "" || was["palette"] != "" { return now["sheet"] == "" && now["palette"] == "" }
            return was["ask"] != now["ask"] || number(now, "tabs") == number(was, "tabs") - 1 || was["window"] == "open" && now["window"] == "closed"
        }
        p[.closeWindow] = becomes("window", "closed", "the window is closed")
        p[.clear] = Proof("the lines above are gone") { was, now in now["scrollback"] == "0" && was["scrollback"] != "0" || was["screen"] != now["screen"] || answered(was, now) }
        p[.find] = Proof("the search slip has the caret") { _, now in now["find"] != "" && now["keyboard"]!.contains("field") }
        p[.findNext] = Proof("it goes to a place, or the slip opens and says") { was, now in now["find"] != "" && now["keyboard"]!.contains("field") || was["match"] != now["match"] || answered(was, now) }
        p[.findPrevious] = Proof("it goes to a place, or the slip opens and says") { was, now in now["find"] != "" && now["keyboard"]!.contains("field") || was["match"] != now["match"] || answered(was, now) }

        p[.sidebar] = Proof("the sidebar folds or comes back, and the command's name turns") { was, now in was["sidebar"] != now["sidebar"] && was["title.sidebar"] != now["title.sidebar"] }
        p[.sidebarStyle] = Proof("the sidebar, in sight, is the inbox or projects, and the name turns") { was, now in was["style"] != now["style"] && was["title.sidebarStyle"] != now["title.sidebarStyle"] && now["sidebar"] == "open" }
        p[.sortProjects] = Proof("the projects' order is the other one, and it is said") { was, now in was["sort"] != now["sort"] && (was["projects"] != now["projects"] || answered(was, now)) }
        p[.panel] = Proof("the side panel comes or goes, and the name turns") { was, now in (was["panel"] == "") != (now["panel"] == "") && was["title.panel"] != now["title.panel"] }
        p[.focusSidebar] = Proof("the sidebar is open and has the keyboard") { _, now in now["sidebar"] == "open" && now["keyboard"] == "the sidebar" }
        p[.focusPanel] = Proof("the panel is open and has the keyboard") { _, now in now["panel"] != "" && now["keyboard"]!.hasPrefix("the panel") }
        p[.focusTerminal] = Proof("the terminal has the keyboard, or the page's box") { _, now in now["keyboard"] == (now["page"] == "" ? "the terminal" : "the start box") }
        p[.equalize] = Proof("the panes are the same size") { was, now in was["pane sizes"] != now["pane sizes"] || answered(was, now) }
        p[.bigger] = Proof("the terminal's type is larger") { was, now in real(now, "type") > real(was, "type") || answered(was, now) }
        p[.smaller] = Proof("the terminal's type is smaller") { was, now in real(now, "type") < real(was, "type") || answered(was, now) }
        p[.actualSize] = Proof("the terminal's type is 13 again") { was, now in now["type"] == "13" && (was["type"] != "13" || answered(was, now)) }
        p[.fullScreen] = asks("full screen", "macOS is asked for full screen")

        p[.back] = Proof("what was there before is there again") { was, now in was["page"] != now["page"] || was["selected"] != now["selected"] }
        p[.home] = Proof("Home is on the sheet, its box has the caret") { was, now in now["page"] == "home" && (was["page"] != "home" || answered(was, now)) }
        p[.project] = Proof("the project's page is on the sheet") { was, now in now["page"]!.hasPrefix("project") && (was["page"] != now["page"] || answered(was, now)) }
        p[.previousSession] = Proof("another session is on screen") { was, now in was["selected"] != now["selected"] || answered(was, now) }
        p[.nextSession] = Proof("another session is on screen") { was, now in was["selected"] != now["selected"] || answered(was, now) }
        p[.nextWaiting] = Proof("the one that asks is on screen") { was, now in now["selected.state"] == "asking" && (was["selected"] != now["selected"] || answered(was, now)) }
        p[.previousPane] = Proof("another pane has the keyboard") { was, now in was["selected"] != now["selected"] }
        p[.nextPane] = Proof("another pane has the keyboard") { was, now in was["selected"] != now["selected"] }

        p[.minimize] = asks("minimize", "macOS is asked to put the window in the Dock")
        p[.zoom] = asks("zoom", "macOS is asked to zoom the window")
        p[.bringAllToFront] = asks("arrange in front", "macOS is asked to bring the windows forward")
        p[.reportProblem] = Proof("a question says what will be sent, before the browser opens") { was, now in was["ask"] != now["ask"] && now["ask"] != "" || now["sheet"] != was["sheet"] }
        p[.shortcuts] = Proof("Settings is open on Shortcuts") { was, now in now["sheet"] == "settings" && now["settings page"] == "shortcuts" && (was != now) }

        p[.open] = Proof("the session or the project's page is on screen") { was, now in was["selected"] != now["selected"] || was["page"] != now["page"] || was["window"] != now["window"] || was["sheet"] != "" && now["sheet"] == "" || answered(was, now) }
        p[.allowOnce] = Proof("the question is answered with yes", only: "nothing answers from outside the terminal yet (Commands.hooks.answer)") { was, now in was["selected.state"] == "asking" && now["selected.state"] != "asking" }
        p[.deny] = Proof("the question is answered with no", only: "nothing answers from outside the terminal yet (Commands.hooks.answer)") { was, now in was["selected.state"] == "asking" && now["selected.state"] != "asking" }
        p[.resume] = Proof("the same conversation runs again in its pane") { was, now in now["selected.state"] == "idle" && was["selected.state"] == "ended" && now["claude"]!.contains("--resume") }
        p[.fullSpeed] = Proof("its tick is on or off, and it is said") { was, now in was["full speed"] != now["full speed"] && answered(was, now) }
        p[.markSeen] = Proof("its mark in the sidebar comes or goes, and the name turns") { was, now in was["unseen"] != now["unseen"] && was["title.markSeen"] != now["title.markSeen"] }
        p[.copyBranch] = Proof("the branch's name is on the clipboard, and it is said") { was, now in gitWaits(was, now) || now["clipboard"] == "main" && now["toast"]!.contains("Branch name copied") }
        p[.removeWorktree] = Proof("it asks before the worktree goes", only: "it needs a worktree of the app's own that is merged: LauncherTests, worktreeRemovals") { was, now in was["ask"] != now["ask"] }
        p[.showInFinder] = asks("finder \(EveryWorld.home)/Code/", "Finder is asked to show its folder")
        p[.copyPath] = Proof("the path is on the clipboard, and it is said") { was, now in now["clipboard"]!.hasPrefix(EveryWorld.home + "/Code/") && now["toast"]!.contains("Path copied") }
        p[.continueLast] = Proof("the newest past conversation runs again, or it says there is none") { was, now in number(now, "tabs") == number(was, "tabs") + 1 && now["claude"]!.contains("--resume") || answered(was, now) }
        p[.pastSessions] = Proof("⌘K is open on the project's past sessions") { was, now in now["palette"]!.hasPrefix("resume:") }
        p[.pin] = Proof("the project is among the pinned ones or not, and the name turns") { was, now in was["pinned"] != now["pinned"] && was["title.pin"] != now["title.pin"] }
        p[.bringIn] = becomes("sheet", "bring", "the sheet with earlier sessions is open")
        p[.removeProject] = Proof("its row is gone, and Undo is offered") { was, now in number(now, "projects") == number(was, "projects") - 1 && now["toast"]!.contains("Removed") }
        p[.locate] = asks("panel Where is", "macOS's panel asks where the folder is now")
        p[.theme] = Proof("the window is light or dark, all of it, and the name turns") { was, now in was["dark"] != now["dark"] && was["title.theme"] != now["title.theme"] && abs(real(was, "light") - real(now, "light")) > 0.15 }
        p[.keepAwake] = Proof("its tick is on", only: "only the installed app keeps the Mac awake") { was, now in was["awake"] != now["awake"] }
        for (n, id) in Commands.ID.jumps.enumerated() {
            p[id] = Proof("session \(n + 1) of the sidebar is on screen", only: n < 2 ? nil : "nine sessions are never open in here; it is the same line of code as the first two") { was, now in now["selected"] == list(was, "order")[safe: n] && (was["selected"] != now["selected"] || answered(was, now)) }
        }
        for (id, page) in Commands.pages {
            p[id] = Proof("the panel is open on \(page); its own key closes it again") { was, now in now["panel"] == page && was["panel"] != page || was["panel"] == page && (now["panel"] == "" || answered(was, now)) }
        }
        return p
    }()

    static func list(_ l: Sight, _ key: String) -> [String] { (l[key] ?? "").split(separator: ",").map(String.init) }
    static func number(_ l: Sight, _ key: String) -> Int { list(l, key).count }
    static func real(_ l: Sight, _ key: String) -> Double { Double(l[key] ?? "") ?? 0 }

    // MARK: Looking

    static var wc: MainWindowController { MainWindowController.shared }
    static var window: LuarWindow { wc.window as! LuarWindow }

    /// `on`: what a command is about when it was chosen on a row; its names are those.
    static func look(pixels: Bool = false, on scope: Commands.Scope = .init()) -> Sight {
        var l: Sight = [:]
        let wc = wc, w = window, f = Commands.facts(.init()), about = Commands.facts(scope)
        l["window"] = wc.isOpen ? "open" : "closed"
        l["sheet"] = wc.launcher == nil ? wc.sheetID ?? "" : ""
        l["palette"] = wc.launcher == nil ? "" : wc.sheetID ?? "launcher"
        l["steps"] = TourView.current.map { "\($0.stop.rawValue)" } ?? OnboardingView.current.map { "set-up \($0.run.at)" } ?? ""
        l["settings page"] = (wc.currentPage as? SettingsSheet)?.tab.rawValue ?? ""
        switch wc.desk?.page?.place { case .home?: l["page"] = "home"; case .project(let p)?: l["page"] = "project " + p; case nil: l["page"] = "" }
        l["tabs"] = wc.tabs.tabs.map(\.id.uuidString).joined(separator: ",")
        l["order"] = (Commands.hooks.order?() ?? []).map(\.uuidString).joined(separator: ",")
        l["selected"] = wc.tabs.selectedID?.uuidString ?? ""
        let s = f.session
        l["selected.kind"] = s.map { $0.isClaude ? "claude" : "shell" } ?? ""
        l["selected.account"] = s?.account?.name ?? ""
        l["selected.state"] = s.map { $0.ended || $0.resumable ? "ended" : $0.asking ? "asking" : $0.working ? "working" : "idle" } ?? ""
        l["panes"] = wc.stage.panes.compactMap { $0.tabID?.uuidString }.joined(separator: ",")
        l["pane sizes"] = wc.stage.panes.map { "\(Int($0.view.frame.width))x\(Int($0.view.frame.height))" }.joined(separator: ",")
        l["panel"] = wc.panelOpen ? wc.pane.sidePanel.currentId ?? "?" : ""
        l["panel wide"] = wc.panelWide ? "wide" : ""
        l["sidebar"] = wc.sidebarOpen ? "open" : "folded"
        l["style"] = wc.desk?.sidebar.style.rawValue
        l["projects"] = wc.desk?.sidebar.data.projects.map(\.name).joined(separator: ",")
        l["pinned"] = PinnedProjects.paths.joined(separator: ",")
        l["sort"] = LuarSettings.sort.rawValue
        l["unseen"] = wc.sessions.snapshot.live.filter(\.attention).map(\.id.uuidString).sorted().joined(separator: ",")
        l["full speed"] = about.session?.fullSpeed == true ? "on" : ""
        l["awake"] = f.awake ? "on" : ""
        l["dark"] = w.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? "dark" : "light"
        let core = (scope.session.flatMap { wc.tabs.tab($0) } ?? wc.tabs.selected)?.core as? SwiftTermCore
        l["type"] = core.map { String(format: "%g", $0.terminalView.font.pointSize) } ?? String(format: "%g", DT.terminalFontSize)
        l["screen"] = core?.visibleText() ?? ""
        l["scrollback"] = core.map { $0.debugScroll(nil).contains("knob=true") ? "some" : "0" } ?? "0"
        let chrome = wc.stage.panes.indices.contains(wc.stage.focusedIndex) ? wc.stage.panes[wc.stage.focusedIndex].chrome : nil
        l["renaming"] = wc.stage.panes.filter(\.chrome.head.isRenaming).compactMap { $0.tabID?.uuidString }.joined(separator: ",")
            + ((wc.desk?.page as? ProjectPage)?.isRenaming == true ? "page" : "") + (wc.desk?.sidebar.isRenaming == true ? "row" : "")
        l["find"] = chrome?.find.map { "open " + $0.text } ?? ""
        l["match"] = core?.terminalView.searchMatchSummary(chrome?.find?.text ?? "Line").index.description ?? ""
        l["toast"] = Toasts.debug(press: false) == "none" ? "" : Toasts.debug(press: false)
        l["here"] = String(MHere.count)
        l["ask"] = MAsk.current.map { $0.question.title } ?? dialog ?? w.attachedSheet.map { "\(type(of: $0))" } ?? ""
        l["menu"] = (MPopover.current?.content as? MMenu).map { m in m.items.compactMap { i in switch i { case .row(let r): return r.title; case .header(let t): return "[\(t)]"; case .separator: return nil } }.joined(separator: " | ") } ?? (MPopover.current == nil ? "" : "popover")
        l["commit"] = ChangesPage.current?.commitForChecks ?? ""
        l["words"] = wc.panelOpen ? words(wc.pane.sidePanel.view).joined(separator: "¶") : ""
        l["clipboard"] = EveryHands.shared.board.string(forType: .string) ?? ""
        l["outside"] = EveryHands.shared.log.last ?? ""
        l["outside.count"] = String(EveryHands.shared.log.count)
        l["claude"] = EveryWorld.claudeLog.split(separator: "\n").last.map(String.init) ?? ""
        l["keyboard"] = keyboard
        if let t = w.firstResponder as? NSTextView { l["field"] = t.string; l["chosen"] = "\(t.selectedRange())" } else { l["field"] = ""; l["chosen"] = "" }
        for id in Commands.ID.allCases { l["title." + id.rawValue] = Commands.title(id, about) }
        if pixels { l["light"] = String(format: "%.3f", brightness()) }
        return l
    }
    /// PageDialog (the commit's and worktree's questions).
    private static var dialog: String? { window.contentView.flatMap { HoverWalk.find(PageDialog.self, in: $0) }.map { words($0).first ?? "dialog" } }
    static var keyboard: String {
        var r: NSResponder? = window.firstResponder
        guard r !== window, r != nil else { return "nobody" }
        let field = (r as? NSTextView)?.isFieldEditor == true
        if field { r = (r as? NSTextView)?.delegate as? NSResponder }
        guard let v = r as? NSView else { return "\(type(of: r!))" }
        if v is LuarTerminalView { return "the terminal" }
        var up: NSView? = v
        while let u = up {
            if u is StartBox { return "the start box" }
            if u === wc.pane.sidePanel.view { return "the panel" + (field ? ", a field" : "") }
            if u === wc.desk?.sidebar { return "the sidebar" }
            up = u.superview
        }
        return field || v is NSTextView || v is NSTextField ? "a field of \(type(of: v))" : "\(type(of: v))"
    }
    /// All words a person can read in there.
    static func words(_ v: NSView) -> [String] {
        guard !v.isHidden, (v as? MOverlayHost)?.isDismissed != true else { return [] }
        var out: [String] = []
        if let t = v as? MWords { out.append(t.text) } else if let t = v as? NSTextField { out.append(t.stringValue) } else if let t = v as? NSTextView { out.append(t.string) }
        else if let t = v as? PageSentence { out.append(t.pieces.map(\.words).joined()) }
        else if let r = v as? MRow { out.append([r.title, r.detail ?? ""].joined(separator: " ")) } else if let i = v as? MInteractiveView, let a = i.accessibilityText { out.append(a) }
        if let i = v as? MInteractiveView { out.append((i.isSelected ? "●" : "") + (i.isEnabled ? "" : "○") + ((i as? MToggle).map { $0.isOn ? "on" : "off" } ?? "")) }
        for s in v.subviews { out += words(s) }
        return out.filter { !$0.isEmpty }
    }
    /// How light the whole window is, 0 to 1.
    static func brightness() -> Double {
        guard let v = window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return 0 }
        v.cacheDisplay(in: v.bounds, to: rep)
        var sum = 0.0, n = 0.0
        for x in stride(from: 5, to: rep.pixelsWide, by: rep.pixelsWide / 24) {
            for y in stride(from: 5, to: rep.pixelsHigh, by: rep.pixelsHigh / 16) { if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.alphaComponent > 0.5 { sum += c.brightnessComponent; n += 1 } }
        }
        return n == 0 ? 0 : sum / n
    }

    // MARK: The report

    static var tried = 0, failed = 0
    static var held: Set<Commands.ID> = [], refused: [Commands.ID: Set<String>] = [:]
    static let says = CommandLine.arguments.contains("--say")
    static func check(_ what: String, _ ok: Bool, _ got: @autoclosure () -> String = "") {
        tried += 1
        if !ok { failed += 1; print("FAIL \(what)  \(got())") } else if says { print("ok   \(what)") }
        fflush(stdout)
    }
    static func diff(_ a: Sight, _ b: Sight) -> String {
        let d = Set(a.keys).union(b.keys).filter { a[$0] != b[$0] && !$0.hasPrefix("title.") && $0 != "claude" }.sorted()
        return d.isEmpty ? "nothing changed" : d.map { "\($0): \((a[$0] ?? "").suffix(60)) → \((b[$0] ?? "").suffix(60))" }.joined(separator: "; ").replacingOccurrences(of: "\n", with: "⏎")
    }
    static func wait(_ s: Double, _ done: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(s)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    /// The menu bar as it stands now: nothing twice in one menu (two sessions may share a name).
    static func menus(_ part: String) {
        Commands.forget()
        for t in bar.items {
            guard let m = t.submenu else { continue }
            m.update()
            let seen = m.items.filter { !$0.isHidden && !$0.isSeparatorItem && MainMenu.command(of: $0.identifier)?.id.jump == nil }.map(\.title)
            let twice = Dictionary(grouping: seen, by: { $0 }).filter { $1.count > 1 }.keys.sorted()
            check("\(part): nothing stands twice in the menu \(t.title)", twice.isEmpty, twice.joined(separator: ", "))
            if says { print("     \(t.title): " + m.items.filter { !$0.isHidden && !$0.isSeparatorItem }.map { $0.title + ($0.isEnabled ? "" : " (\($0.toolTip ?? "off"))") }.joined(separator: " | ")) }
        }
    }

    // MARK: Pressing

    /// How a command is reached.
    enum Way: String { case menu = "the menu bar", key = "its key", palette = "⌘K", row = "a row's menu" }
    static let bar: NSMenu = {
        let m = MainMenu.fromCommands()
        func all(_ m: NSMenu) -> [NSMenuItem] { m.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
        for i in all(m) where i.action == #selector(MainWindowController.runCommand(_:)) { i.target = MainWindowController.shared }
        return m
    }()
    static func item(_ id: Commands.ID) -> (NSMenu, Int)? {
        for t in bar.items { if let m = t.submenu, let i = m.items.firstIndex(where: { MainMenu.command(of: $0.identifier).map { $0.id == id && !$0.twin } ?? false }) { return (m, i) } }
        return nil
    }

    /// Presses it; false: it isn't offered that way now.
    @discardableResult static func press(_ id: Commands.ID, _ way: Way, on scope: Commands.Scope = .init()) -> Bool {
        switch way {
        case .menu:
            guard let (m, i) = item(id) else { Commands.run(id, on: scope); return true }
            Commands.forget()
            m.update()
            // AppKit asks a window that is key about its own items; this one never is.
            if case .native(let s) = Commands[id].does { return target(s).map { NSApp.sendAction(s, to: $0, from: m.items[i]) } ?? false }
            guard m.items[i].isEnabled, !m.items[i].isHidden || m.items[i].allowsKeyEquivalentWhenHidden else { return false }
            m.performActionForItem(at: i)
            return true
        case .key:
            guard let k = Commands[id].key, let e = CommandChecks.press(k) else { return false }
            Commands.forget()
            return bar.performKeyEquivalent(with: e)
        case .palette, .row:
            Commands.run(id, on: scope)
            return true
        }
    }
    /// Who answers one of macOS's own actions: the keyboard's holder and what it lies in, the window, the app. (A window off
    /// screen is never key, so AppKit itself would look nowhere.)
    static func target(_ s: Selector) -> Any? {
        var r: NSResponder? = window.firstResponder
        while let x = r { if x.responds(to: s) { return x }; r = x.nextResponder }
        if window.responds(to: s) { return window }
        return NSApp.responds(to: s) ? NSApp : nil
    }
}

private extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
#endif
