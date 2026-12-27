import AppKit

// The list itself (Commands.swift says how it is used), in the order of the menu bar.

extension Commands {
    private static func native(_ id: ID, _ name: String, _ icon: String, _ key: String?, _ s: Selector) -> Command {
        Command(id: id, name: name, icon: icon, key: key.map(Key.init), does: .native(s))
    }

    private static func page(_ id: ID, _ name: String, _ icon: String, _ words: String) -> Command {
        let n = pages.firstIndex { $0.command == id }!, page = pages[n].id
        return Command(id: id, name: name, icon: icon, key: Key("⌥⌘\(n + 1)"), words: words + " side panel", needs: [.open, .clear, .side],
                       // The key and the menu close a page that is showing, like its button; ⌘K and rows only ever open one.
                       does: .act { r in
                           if let s = r.scope.session, r.wc.tabs.selectedID != s { r.wc.select(s) }
                           guard r.scope.fromPalette || r.scope.session != nil else { return r.wc.panelTabClicked(page) }
                           let here = r.facts.page == page, v = r.wc.pane.sidePanel.view
                           r.wc.openPanelPage(page)
                           if here { MHere.show(around: v.bounds, in: v, out: -4) }
                       },
                       isOn: { $0.page == page })
    }

    private static let typing = [Need.clear, .session]

    static let all: [Command] = app + edit + session + view + go + window + rows

    // MARK: The app

    private static let app: [Command] = [
        Command(id: .about, name: "About \(AppName.shown)", icon: "sparkle", opensWindow: true, does: .act { _ in hooks.story?() }, exists: { _ in hooks.story != nil }),
        Command(id: .settings, name: "Settings", icon: "settings", picture: "cmd-settings", key: Key("⌘,"), asks: true, words: "preferences options",
                opensWindow: true, does: .window(#selector(MainWindowController.showSettings(_:)))),
        Command(id: .accounts, name: "Accounts", icon: "people", picture: "cmd-accounts", words: "log in login crest plan",
                opensWindow: true, does: .window(#selector(MainWindowController.showAccounts(_:)))),
        Command(id: .activity, name: "Activity", icon: "chart", picture: "cmd-activity", key: Key("⌘Y"), words: "history heatmap hours statistics stats analytics profile tokens cost year records",
                opensWindow: true, does: .window(#selector(MainWindowController.showActivity(_:)))),
        Command(id: .usage, name: "Usage", icon: "gauge", picture: "cmd-usage", words: "limit left reset",
                opensWindow: true, does: .window(#selector(MainWindowController.showUsage(_:)))),
        Command(id: .firstSteps, name: "First steps", icon: "sparkle", picture: "cmd-resume", words: "welcome help tour",
                does: .act { _ in hooks.firstSteps?() }, exists: { _ in hooks.firstSteps != nil }),
        native(.hide, "Hide \(AppName.shown)", "collapse", "⌘H", #selector(NSApplication.hide(_:))),
        native(.hideOthers, "Hide others", "collapse", "⌥⌘H", #selector(NSApplication.hideOtherApplications(_:))),
        native(.showAll, "Show all", "expand", nil, #selector(NSApplication.unhideAllApplications(_:))),
        native(.quit, "Quit \(AppName.shown)", "cross", "⌘Q", #selector(NSApplication.terminate(_:))),
    ]

    // MARK: Edit

    /// Text fields and editors answer these through their window's undo manager; the terminal never does and keeps the
    /// keys for its program (LuarTerminalView), which gets them before this menu is asked.
    private static let edit: [Command] = [
        native(.undo, "Undo", "undo", "⌘Z", Selector(("undo:"))),
        native(.redo, "Redo", "restart", "⇧⌘Z", Selector(("redo:"))),
        native(.cut, "Cut", "copy", "⌘X", #selector(NSText.cut(_:))),
        native(.copy, "Copy", "copy", "⌘C", #selector(NSText.copy(_:))),
        native(.paste, "Paste", "copy", "⌘V", #selector(NSText.paste(_:))),
        native(.selectAll, "Select all", "file", "⌘A", #selector(NSText.selectAll(_:))),
    ]

    // MARK: Session

    private static let session: [Command] = [
        Command(id: .palette, name: "New session or jump to", icon: "search", key: Key("⌘K"), asks: true, words: "search find command palette",
                opensWindow: true, does: .window(#selector(MainWindowController.newSession(_:)))),
        Command(id: .newSession, name: "New session", icon: "plus", picture: "cmd-new-session", key: Key("⌘N"), words: "start claude ask",
                opensWindow: true,
                does: .act { r in
                    if let new = hooks.newSession { new(r.scope, r.facts.session?.project) }
                    else if let home = hooks.home { home(r.scope.project ?? r.facts.session?.project) }
                    else if let p = r.scope.project { r.wc.showProjectHome(p) }
                    else { r.wc.newSessionInProject(nil) }
                },
                why: gone),
        Command(id: .newProject, name: "New project", icon: "folder", picture: "cmd-new-project", key: Key("⇧⌘N"), asks: true, words: "folder repository create",
                opensWindow: true, does: .window(#selector(MainWindowController.newProject(_:)))),
        Command(id: .newShell, name: "New shell", icon: "terminal", key: Key("⌘T"), words: "terminal command line zsh tab",
                opensWindow: true, does: .act { $0.wc.startShell(in: $0.scope.project ?? ($0.scope.session == nil ? nil : $0.facts.session?.cwd)) },
                why: gone),
        Command(id: .rename, name: "Rename", icon: "pencil", key: Key("⇧⌘R"), asks: true, words: "name title session project", needs: [.open, .clear],
                does: .act { r in
                    // chosen on a project, or with its page in front
                    if r.scope.session == nil, r.facts.onProject, let p = r.facts.project?.path { hooks.renameProject?(p, r.scope.from); return }
                    guard let id = r.facts.session?.id else { return }
                    if let rename = hooks.rename { rename(id); return }
                    if r.wc.tabs.selectedID != id { r.wc.select(id) }
                    r.wc.renameSession(nil)
                },
                why: { f in f.session != nil || f.onProject ? nil : f.sessions == 0 ? "No session is open" : "Go to a session or a project first" }),
        Command(id: .reopen, name: "Reopen the last one", icon: "back", key: Key("⇧⌘T"), words: "undo close restore closed session", needs: [.clear],
                opensWindow: true, does: .act { ClosedSessions.reopen(in: $0.wc) },
                why: { $0.closed == nil ? "Nothing was closed since \(AppName.shown) was opened" : nil }),
        Command(id: .bringIn, name: "Bring in sessions", icon: "arrow-right", picture: "cmd-resume", asks: true,
                words: "import previous history terminal earlier old sessions claude code editor desktop", alias: "import", needs: [], opensWindow: true,
                does: .act { r in r.wc.presentSheet(BringIn.sheet, from: r.scope.from) }, exists: { _ in Look.paper }),
        split(.splitRight, "Split right", "⌘D", [Key("⌘\\")], .columns, #selector(MainWindowController.splitRight(_:)), "pane side beside"),
        split(.splitDown, "Split down", "⇧⌘D", [], .rows, #selector(MainWindowController.splitDown(_:)), "pane below under"),
        Command(id: .closePane, name: "Close pane", icon: "close", key: Key("⌥⌘W"), words: "unsplit", needs: [.open, .clear, .panes],
                does: .act { r in
                    if let id = r.scope.session, let i = r.wc.stage.shownTabIDs.firstIndex(of: id) { r.wc.closePane(at: i) } else { r.wc.closeFocusedPane(nil) }
                }),
        Command(id: .otherAccount, name: "New session on another account", icon: "user", words: "switch move account", needs: [.open, .clear, .claude],
                does: .act { r in
                    // From a key or ⌘K: the first other account with room, as its row would.
                    guard let c = others(r.facts).first(where: { $0.why == nil }) else { return }
                    c.run(r)
                },
                why: { f in
                    let all = others(f)
                    if all.isEmpty { return "There is only one account" }
                    return all.contains { $0.why == nil } ? nil : "No other account has room now"
                },
                choices: others),
        Command(id: .commit, name: "Commit", icon: "commit", asks: true, words: "git save", needs: [.open, .clear, .session],
                does: .act { ship($0, .commit) }, why: cantCommit),
        Command(id: .commitAndPush, name: "Commit and push", icon: "arrow-up", asks: true, words: "git save send ship", needs: [.open, .clear, .session],
                does: .act { ship($0, .commitAndPush) }, why: cantCommit),
        Command(id: .push, name: "Push", icon: "arrow-up", words: "git send ship", needs: [.open, .clear, .session],
                does: .act { ship($0, .push) },
                why: { f in
                    guard let s = f.session, s.changes != nil else { return noGit(f) }
                    if s.working || s.asking { return "Once Claude is done" }
                    return s.ahead == 0 && s.hasUpstream ? "Everything is pushed already" : nil
                }),
        Command(id: .stop, name: "Stop", icon: "stop", words: "interrupt cancel esc claude", needs: [.open, .clear, .claude],
                does: .act { r in
                    guard let id = r.facts.session?.id, let core = r.wc.tabs.tab(id)?.core as? SwiftTermCore else { return }
                    core.pressEscape()
                },
                why: { $0.session?.working == true && $0.session?.asking != true ? nil : "Claude isn't working" }),
        Command(id: .close, name: "Close session", icon: "close", key: Key("⌘W"), words: "end quit",
                does: .act { r in
                    guard !r.facts.overlay, let id = r.facts.session?.id else { r.wc.closeTab(nil); return }
                    if let close = hooks.close { close(id, r.scope.from) } else { r.wc.requestClose(id) }
                },
                // As it always was: ⌘W closes what is in front, a sheet first and the window last.
                title: { f in
                    if f.overlay { return "Close" }
                    guard let s = f.session else { return "Close window" }
                    return (s.isClaude ? "Close session" : "Close shell") + (s.working || s.asking ? "…" : "")
                },
                why: { $0.windowOpen ? nil : "The window is closed" }),
        native(.closeWindow, "Close window", "close", "⇧⌘W", #selector(NSWindow.performClose(_:))),
        Command(id: .clear, name: "Clear scrollback", icon: "trash", key: Key("⌥⌘K"), words: "terminal empty", needs: typing,
                does: .act { r in
                    guard let id = r.facts.session?.id, let core = r.wc.tabs.tab(id)?.core as? SwiftTermCore else { return }
                    guard core.hasSomethingToClear else { return told("There is nothing to clear", "trash", r.wc) }
                    core.clearScrollback()
                }),
        Command(id: .find, name: "Find", icon: "search", key: Key("⌘F"), asks: true, words: "search terminal", needs: typing,
                does: .window(#selector(MainWindowController.findInTerminal(_:)))),
        Command(id: .findNext, name: "Find next", icon: "arrow-down", key: Key("⌘G"), needs: typing, does: .window(#selector(MainWindowController.findNext(_:)))),
        Command(id: .findPrevious, name: "Find previous", icon: "arrow-up", key: Key("⇧⌘G"), needs: typing,
                does: .window(#selector(MainWindowController.findPrevious(_:)))),
    ]

    private static func gone(_ f: Facts) -> String? { f.onProject && f.project?.missing == true ? "Its folder isn’t there any more" : nil }

    private static func split(_ id: ID, _ name: String, _ key: String, _ also: [Key], _ axis: TerminalStage.Axis, _ s: Selector, _ words: String) -> Command {
        Command(id: id, name: name, icon: axis == .rows ? "split-down" : "split", picture: axis == .rows ? "cmd-split-down" : "cmd-split", key: Key(key), also: also, words: words, needs: [.open, .clear, .session],
                does: .act { r in
                    // A session that isn't on screen comes beside the one that is.
                    if let id = r.scope.session, r.facts.session?.onScreen == false {
                        r.wc.stage.insertPane(tabID: id, axis: axis)
                        r.wc.select(id)
                        return
                    }
                    if let id = r.scope.session, r.wc.tabs.selectedID != id { r.wc.select(id) }
                    if let split = hooks.split { split(axis, r.scope.from) } else { r.wc.perform(s, with: nil) }
                },
                why: { $0.canSplit ? nil : "Four panes are the most there can be" })
    }

    /// No repository. Where git only waits for the person the command can be pressed, and offers to look (`gitWaits`).
    private static func noGit(_ f: Facts) -> String? { f.session?.gitWaits == true ? nil : "This folder isn't a git repository" }

    /// The same words and the same button as on the Changes page. false: git has looked here, the command goes on.
    private static func gitWaits(_ r: Run) -> Bool {
        guard let s = r.facts.session, s.gitWaits else { return false }
        let cwd = s.cwd, window = r.wc.window
        // which of the two it is, with the program's name: read from the project's own settings, nothing is started
        Git.background({ GitTrust.wait(cwd) }) { w in
            guard let w else { return Toasts.show(Toast("Git has looked meanwhile", "Try it once more.", lead: .icon("branch")), in: window) }
            var t = Toast(w.title, w.text, lead: .icon("branch"))
            t.key = "git.waits"
            t.seconds = 12
            t.action = (GitTrust.Wait.button, { Git.background({ GitTrust.allow(cwd) }) {} })
            Toasts.show(t, in: window)
        }
        return true
    }
    private static func cantCommit(_ f: Facts) -> String? {
        guard let s = f.session, let changes = s.changes else { return noGit(f) }
        if s.working || s.asking { return "Once Claude is done" }
        return changes == 0 ? "Nothing changed since the last commit" : nil
    }

    private static func ship(_ r: Run, _ what: Ship) {
        if gitWaits(r) { return }
        if let ship = hooks.ship { ship(r.facts.session?.id, what) } else { r.wc.showShip(cwd: r.facts.session?.cwd) }
    }

    /// The accounts a session isn't on. One that can't start anything says why.
    private static func others(_ f: Facts) -> [Choice] {
        guard let s = f.session else { return [] }
        return f.accounts.filter { $0.account.id != s.account?.id }.map { a, why in
            Choice(title: a.displayName, why: why, account: a) { r in r.wc.startSession(account: a, folder: s.cwd) }
        }
    }

    // MARK: View

    private static let view: [Command] = [
        Command(id: .sidebar, name: "Hide sidebar", icon: "sidebar", key: Key("⌃⌘S"), also: [Key("⌘B")], words: "fold show projects",
                does: .window(#selector(MainWindowController.toggleSidebarPane(_:))),
                title: { $0.sidebarOpen ? "Hide sidebar" : "Show sidebar" }, why: { $0.windowOpen ? nil : "The window is closed" }),
        Command(id: .sidebarStyle, name: "Show inbox", icon: "inbox", key: Key("⌃⌘G"), words: "group projects account inbox sidebar",
                does: .act { r in
                    // folded it would change where nobody sees it
                    if !r.facts.sidebarOpen { r.wc.setSidebarOpen(true) }
                    if let i = hooks.inbox { i.flip() } else { r.wc.toggleGrouping(nil) }
                },
                title: { f in
                    if let inbox = f.inbox { return inbox ? "Show projects" : "Show inbox" }
                    return f.byAccount ? "Group by project" : "Group by account"
                },
                why: { $0.windowOpen ? nil : "The window is closed" }),
        Command(id: .sortProjects, name: "Sort projects", icon: "sort", words: "order recent own", needs: [.open],
                does: .act { r in sort(r.facts.sort == .recent ? .own : .recent, r.wc) },
                choices: { f in [
                    Choice(title: "Most recent", icon: "clock", isOn: f.sort == .recent) { r in sort(.recent, r.wc) },
                    Choice(title: "My own order", icon: "sort", isOn: f.sort == .own) { r in sort(.own, r.wc) },
                ] }),
        Command(id: .panel, name: "Show side panel", icon: "panel", key: Key("⌥⌘I"), also: [Key("⌘J")], words: "inspector hide", needs: [.open, .side],
                does: .window(#selector(MainWindowController.toggleInspectorPane(_:))),
                title: { $0.panelOpen ? "Hide side panel" : "Show side panel" }),
        page(.pageOverview, "Overview", "home", "details context"),
        page(.pagePreview, "Preview", "file", "markdown document answer"),
        page(.pageFiles, "Files", "folder", "explorer"),
        page(.pageChanges, "Changes", "diff", "diff edits review git"),
        page(.pageTasks, "Tasks", "checks", "plan todo background"),
        page(.pagePullRequest, "Pull request", "pull-request", "pr github merge checks"),
        Command(id: .focusSidebar, name: "Focus sidebar", icon: "sidebar", key: Key("⌃⌘←"), words: "keyboard", needs: [.open, .clear],
                does: .window(#selector(MainWindowController.focusSidebar(_:)))),
        Command(id: .focusPanel, name: "Focus side panel", icon: "panel", key: Key("⌃⌘→"), words: "keyboard", needs: [.open, .clear, .side],
                does: .window(#selector(MainWindowController.focusSidePanel(_:)))),
        Command(id: .focusTerminal, name: "Focus terminal", icon: "terminal", key: Key("⌃⌘↓"), words: "keyboard", needs: [.open, .clear],
                does: .window(#selector(MainWindowController.focusTerminal(_:)))),
        Command(id: .equalize, name: "Equalize panes", icon: "split", key: Key("⌃⌘="), words: "same size split", needs: [.open, .clear, .panes],
                does: .window(#selector(MainWindowController.equalizePanes(_:))), why: { $0.evenPanes ? "The panes are the same size already" : nil }),
        Command(id: .bigger, name: "Bigger", icon: "plus", key: Key("⌘+"), also: [Key("⌘=")], words: "zoom text size terminal",
                does: .act { r in type(r.facts.typeSize + 1, r) }, why: { $0.typeSize >= DT.terminalFontSizes.upperBound ? "The terminal’s text can’t get any larger" : nil }),
        Command(id: .smaller, name: "Smaller", icon: "collapse", key: Key("⌘-"), words: "zoom text size terminal",
                does: .act { r in type(r.facts.typeSize - 1, r) }, why: { $0.typeSize <= DT.terminalFontSizes.lowerBound ? "The terminal’s text can’t get any smaller" : nil }),
        Command(id: .actualSize, name: "Actual size", icon: "file", key: Key("⌘0"), words: "zoom text reset",
                does: .act { r in type(13, r) }, why: { $0.typeSize == 13 ? "The terminal’s text has its actual size already" : nil }),
        native(.fullScreen, "Enter full screen", "expand", "⌃⌘F", #selector(NSWindow.toggleFullScreen(_:))),
    ]

    /// The terminals' type. With none in sight it is said how large it is now.
    private static func type(_ size: CGFloat, _ r: Run) {
        LuarSettings.terminalFontSize = size
        if r.facts.session == nil || r.facts.overlay { told("Text in the terminal: \(Int(DT.terminalFontSize)) pt", "terminal", r.wc) }
    }

    private static func sort(_ s: ProjectOrder.Sort, _ wc: MainWindowController) {
        LuarSettings.sort = s
        wc.desk?.arranged()
        // your own order begins as they stand, so nothing moves
        told(s == .recent ? "Projects now sort by most recent" : "Projects now keep your own order", "sort", wc)
    }

    // MARK: Go

    private static let go: [Command] = [
        Command(id: .back, name: "Back", icon: "back", key: Key("⌘["), needs: [.open, .clear], does: .act { _ in hooks.back?.go() },
                why: { $0.back == nil ? "There is nothing to go back to" : nil }, exists: { _ in hooks.back != nil }),
        Command(id: .home, name: "Home", icon: "home", needs: [.clear], opensWindow: true, does: .act { _ in hooks.home?(nil) },
                exists: { _ in hooks.home != nil }),
        Command(id: .project, name: "This project", icon: "folder", words: "page servers past sessions", needs: [.open, .clear],
                does: .act { r in if let p = r.facts.project?.path { openProject(p, r.wc) } },
                why: { $0.onItsPage ? "This is its page" : $0.project == nil ? "No session is open" : nil }),
        Command(id: .previousSession, name: "Previous session", icon: "arrow-up", key: Key("⌥⌘↑"), needs: [.clear],
                does: .window(#selector(MainWindowController.previousSession(_:))), why: alone),
        Command(id: .nextSession, name: "Next session", icon: "arrow-down", key: Key("⌥⌘↓"), needs: [.clear],
                does: .window(#selector(MainWindowController.nextSession(_:))), why: alone),
        Command(id: .nextWaiting, name: "Next session that needs you", icon: "bell", key: Key("⇧⌘A"), words: "question waiting stopped", needs: [.clear],
                does: .act { r in
                    // The same ones the count is about, stops included, in the order on screen; then any a folded project hides.
                    guard let spine = DataSpine.shared else { r.wc.nextWaitingSession(nil); return }
                    let shown = onScreen(r.wc), all = shown + r.wc.tabs.tabs.map(\.id).filter { !shown.contains($0) }
                    let from = r.wc.tabs.selectedID.flatMap(all.firstIndex).map { $0 + 1 } ?? 0
                    if let next = (all[from...] + all[..<from]).first(where: { spine.face($0)?.wantsYou == true }) { go(to: next, r.wc) }
                }, why: { $0.waiting == 0 ? "Nothing needs you" : nil }),
        Command(id: .previousPane, name: "Previous pane", icon: "back", key: Key("⌥⌘←"), needs: [.open, .clear, .panes],
                does: .window(#selector(MainWindowController.focusPreviousPane(_:)))),
        Command(id: .nextPane, name: "Next pane", icon: "arrow-right", key: Key("⌥⌘→"), needs: [.open, .clear, .panes],
                does: .window(#selector(MainWindowController.focusNextPane(_:)))),
    ] + ID.jumps.enumerated().map { n, id in
        Command(id: id, name: "Session \(n + 1)", icon: "terminal", key: Key("⌘\(n + 1)"), needs: [.clear],
                does: .act { r in if r.facts.order.indices.contains(n) { go(to: r.facts.order[n].id, r.wc) } },
                title: { f in f.order.indices.contains(n) && !f.order[n].title.isEmpty ? LauncherFormat.clipMiddle(f.order[n].title, 34) : "Session \(n + 1)" },
                isOn: { f in f.order.indices.contains(n) && f.session?.id == f.order[n].id },
                exists: { $0.order.count > n })
    }

    /// Nowhere to step to.
    private static func alone(_ f: Facts) -> String? {
        if let n = f.steps, n > f.order.count { return n == 1 && f.session != nil ? "There is only this one" : nil }
        if f.order.isEmpty { return f.sessions == 0 ? "No session is open" : "No session is in the sidebar" }
        return f.order.count == 1 && f.order[0].id == f.session?.id ? "There is only this session" : nil
    }

    static func openProject(_ path: String, _ wc: MainWindowController) {
        if let page = hooks.project { page(path) } else { wc.showProjectHome(path) }
    }

    // MARK: Window and Help

    private static let window: [Command] = [
        native(.minimize, "Minimize", "collapse", "⌘M", #selector(NSWindow.performMiniaturize(_:))),
        native(.zoom, "Zoom", "expand", nil, #selector(NSWindow.performZoom(_:))),
        native(.bringAllToFront, "Bring all to front", "arrow-up", nil, #selector(NSApplication.arrangeInFront(_:))),
        Command(id: .shortcuts, name: "Keyboard shortcuts", icon: "keyboard", words: "keys", opensWindow: true, does: .act { _ in hooks.shortcuts?() },
                exists: { _ in hooks.shortcuts != nil }),
        Command(id: .reportProblem, name: "Report a problem", icon: "warning", asks: true, words: "bug issue feedback help github", opensWindow: true,
                does: .act { _ in ReportProblem.ask() }, exists: { _ in ReportProblem.isPossible }),
    ]

    // MARK: Rows only

    private static let rows: [Command] = [
        Command(id: .open, name: "Open", icon: "terminal", words: "show go", opensWindow: true,
                does: .act { r in
                    if let id = r.scope.session { go(to: id, r.wc) } else if let p = r.scope.project { openProject(p, r.wc) }
                },
                why: { $0.session == nil && $0.project == nil ? "No session is open" : nil }),
        Command(id: .allowOnce, name: "Allow once", icon: "check", key: Key("⌘↩"), context: .palette, words: "yes answer permission", needs: [.claude],
                does: .act { r in if let s = r.facts.session, let c = s.asked { hooks.answer?(s.id, true, c) } }, why: cantAnswer, exists: { _ in hooks.answer != nil }),
        Command(id: .deny, name: "Deny", icon: "cross", words: "no answer permission", needs: [.claude],
                does: .act { r in if let s = r.facts.session, let c = s.asked { hooks.answer?(s.id, false, c) } }, why: cantAnswer, exists: { _ in hooks.answer != nil }),
        Command(id: .resume, name: "Resume", icon: "play", words: "continue restart ended", needs: [.claude],
                does: .act { r in if let id = r.facts.session?.id { r.wc.resumeEnded(id) } },
                why: { $0.session?.resumable == true ? nil : "This session hasn’t ended" }),
        Command(id: .fullSpeed, name: "Full speed", icon: "bolt", words: "priority background fast", needs: [.session],
                does: .act { r in
                    guard let s = r.facts.session else { return }
                    SessionPins.setFullSpeed(!s.fullSpeed, tabId: s.id, sessionId: r.wc.sessions.snapshot.session(s.id)?.claudeSessionId)
                    told(s.fullSpeed ? "It slows down again while you look at others" : "It runs at full speed, also while you look at others", "bolt", r.wc)
                },
                isOn: { $0.session?.fullSpeed == true }),
        Command(id: .markSeen, name: "Mark as seen", icon: "check", needs: [.claude],
                does: .act { r in if let s = r.facts.session, let seen = r.facts.seen { hooks.seen?.set(s.id, !seen) } },
                title: { $0.seen == true ? "Mark as not seen" : "Mark as seen" }, exists: { $0.seen != nil }),
        Command(id: .copyBranch, name: "Copy branch name", icon: "branch", words: "git", needs: [.session],
                does: .act { r in if !gitWaits(r), let b = r.facts.session?.branch { copy(b, "Branch name copied", r.wc) } },
                why: { f in f.session?.branch != nil || f.session?.gitWaits == true ? nil : "This folder isn’t on a branch" }),
        Command(id: .removeWorktree, name: "Remove worktree and branch", icon: "worktree", asks: true, words: "clean up merged", needs: [.session], destroys: true,
                does: .act { r in
                    guard let s = r.facts.session, let w = s.worktree else { return }
                    GitWorktree.offerCleanup(w, cwd: s.cwd, session: (s.id, s.title, { [weak wc = r.wc] in wc?.requestClose(s.id) }))
                },
                why: { $0.session?.worktree.flatMap(GitWorktree.removalRefused) }, exists: { $0.session?.worktree != nil }),
        Command(id: .showInFinder, name: "Show in Finder", icon: "external", words: "folder reveal",
                does: .act { r in if let p = folder(r.facts, r.scope) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) } },
                why: { f in f.project == nil ? "No session is open" : f.project?.missing == true ? "Its folder isn’t there any more" : nil }),
        Command(id: .copyPath, name: "Copy path", icon: "copy", words: "folder",
                does: .act { r in if let p = folder(r.facts, r.scope) { copy(p, "Path copied", r.wc) } },
                why: { $0.project == nil ? "No session is open" : nil }),
        Command(id: .continueLast, name: "Continue last", icon: "return", words: "resume past session", needs: [.clear],
                does: .act { r in if let p = r.facts.project?.path { ClosedSessions.continueLast(in: p, r.wc) } },
                why: { f in f.project == nil ? "No project is open" : f.project?.missing == true ? "Its folder isn’t there any more" : nil }),
        Command(id: .pastSessions, name: "Past sessions", icon: "clock", words: "resume earlier history", needs: [.clear],
                does: .act { r in if let p = r.facts.project?.path { r.wc.showLauncher(resume: p) } },
                why: { $0.project == nil ? "No project is open" : nil }),
        Command(id: .pin, name: "Pin to the top", icon: "pin", words: "sidebar unpin keep",
                does: .act { r in
                    guard let p = r.facts.project else { return }
                    PinnedProjects.byHand(p.path, !p.pinned, r.wc)
                    told(p.pinned ? "“\(SessionStore.projectName(p.path))” isn’t pinned any more" : "“\(SessionStore.projectName(p.path))” is pinned to the top", "pin", r.wc)
                },
                title: { $0.project?.pinned == true ? "Unpin" : "Pin to the top" }, why: { $0.project == nil ? "No project is open" : nil }),
        Command(id: .locate, name: "Locate", icon: "search", asks: true, words: "folder moved find", needs: [.open],
                does: .act { r in if let p = r.facts.project?.path { locate(p, r.wc) } }, exists: { $0.project?.missing == true }),
        Command(id: .removeProject, name: "Remove from sidebar", icon: "close", words: "take out hide project",
                does: .act { r in if let p = r.facts.project?.path { BringIn.remove(p, r.wc) } }, exists: { $0.project?.removable == true }),
        Command(id: .theme, name: "Switch to dark", icon: "sun", picture: "cmd-theme", words: "theme appearance dark light mode",
                does: .act { r in LuarSettings.theme = r.facts.dark ? .light : .dark },
                title: { $0.dark ? "Switch to light" : "Switch to dark" }),
        Command(id: .keepAwake, name: "Keep the Mac awake", icon: "moon", words: "sleep lid",
                does: .act { r in
                    guard let a = MainWindowController.store?.awake else { return }
                    let was = a.isOn
                    a.toggle()
                    guard a.isOn == was else { return told(a.isOn ? "The Mac stays awake until you switch it off" : "The Mac may go to sleep again", "moon", r.wc) }
                    // macOS refused: Settings has the reason and what to do about it
                    r.wc.showSettings(.awake, row: "awake")
                    told("The Mac can’t be kept awake yet", "warning", r.wc)
                },
                why: { $0.installed ? nil : "Only the installed app keeps the Mac awake; this is a test copy" }, isOn: { $0.awake }),
    ]

    private static func cantAnswer(_ f: Facts) -> String? {
        guard f.session?.asking == true else { return "It isn’t asking for anything" }
        if f.session?.asked == nil { return "The command can’t be shown in full here: open the session to answer" }
        return hooks.answer == nil ? "Open the session to answer" : nil
    }

    /// The row's own folder: a session's (its worktree), a project's.
    private static func folder(_ f: Facts, _ scope: Scope) -> String? {
        scope.session == nil && scope.project != nil ? scope.project : f.session?.cwd ?? f.project?.path
    }

    private static func copy(_ s: String, _ done: String, _ wc: MainWindowController) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        if let w = wc.window { MToast.show(done, symbol: "checkmark.circle", in: w, duration: 2.6) }
    }

    private static func locate(_ path: String, _ wc: MainWindowController) {
        guard let window = wc.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Where is “\(SessionStore.projectName(path))” now?"
        panel.directoryURL = PinnedProjects.nearestExisting(path)
        panel.beginSheetModal(for: window) { [weak wc] response in
            MainActor.assumeIsolated {
                if response == .OK, let url = panel.url { if Look.paper, let wc { BringIn.moved(path, to: url.path, wc) } else { wc?.sidebar.relocatePin(path, to: url.path) } }
            }
        }
    }
}

extension SwiftTermCore {
    /// The Escape key, for a session whether or not it is on screen: as the terminal itself would send it.
    func pressEscape() {
        let kitty = terminalView.marks.terminal.map { t in t.terminalLock.withLock { !t.keyboardEnhancementFlags.isEmpty } } ?? false
        send(kitty ? "\u{1B}[27u" : "\u{1B}")
    }
}
