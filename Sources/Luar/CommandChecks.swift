// Part of `--term-selftest guards`, and by itself as `--term-selftest commands` (a dev build only).
#if !MOCHI_LEAN
import AppKit

/// The one list of commands, the two menu bars, and what a test copy must never do to the real accounts. No window,
/// nothing of the person's: every deed is tried in a made-up home folder in $TMPDIR.
@MainActor
enum CommandChecks {
    typealias Check = (String, Bool, [String: Any]) -> Void

    static func run(_ check: Check) async {
        list(check)
        keys(check)
        classicMenu(check)
        newMenu(check)
        availability(check)
        rows(check)
        closed(check)
        places(check)
        accounts(check)
        files(check)
        await worktrees(check)
        sources(check)
        offSaysWhy(check)
    }

    // MARK: In a window

    /// The commands at work in the app's own window, off screen and behind everything (`--debug-control` keeps it from
    /// ever taking the keyboard). Shells in made-up folders, and `cat` in the place of Claude.
    static func runLive(_ check: Check) async -> Bool {
        guard MainWindowController.isTestInstance, !AppCopy.isInstalled else { check("needs --debug-control", false, [:]); return false }
        func wait(_ s: Double, _ done: () -> Bool = { false }) async {
            let end = Date().addingTimeInterval(s)
            while !done(), Date() < end { try? await Task.sleep(nanoseconds: 30_000_000) }
        }
        let base = TurnChanges.normalize(NSTemporaryDirectory() + "akari-live-\(getpid())"), fm = FileManager.default
        defer { try? fm.removeItem(atPath: base) }
        for n in ["harbor", "orchard"] { try? fm.createDirectory(atPath: base + "/" + n, withIntermediateDirectories: true) }
        PtyHost.claudeCommandOverride = "stty raw -echo; cat -v"
        defer { PtyHost.claudeCommandOverride = nil }
        let wc = MainWindowController.shared
        guard let w = wc.window as? MochiWindow else { return false }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -4000, y: -4000, width: 1500, height: 900), display: false)
        wc.isOpen = true
        w.orderBack(nil)
        func why(_ id: Commands.ID) -> String? { Commands.why(id, Commands.facts(.init())) }
        /// About today's sidebar and panes: shells as rows, ⌘D that takes the next session, a closed tab that comes back as
        /// a new one. In the new look `--component-png akari-side live` asks the same of the new ones.
        func today(_ name: String, _ ok: @autoclosure () -> Bool, _ got: @autoclosure () -> [String: Any]) { if !Look.akari { check(name, ok(), got()) } }
        check("live-nothing-open", why(.rename) == "No session is open" && why(.splitRight) != nil && why(.newShell) == nil && why(.close) == nil, [:])

        for n in ["harbor", "harbor", "orchard"] { Commands.run(.newShell, on: .init(project: base + "/" + n)); await wait(0.3) }
        await wait(8) { wc.tabs.tabs.count == 3 && wc.tabs.tabs.allSatisfy { $0.core.shellPid > 0 } && Commands.onScreen(wc).count == 3 }
        check("live-new-shells", wc.tabs.tabs.count == 3 && Set(wc.tabs.tabs.map(\.launch.cwd)) == [base + "/harbor", base + "/orchard"], [:])

        // The menu, checked against the window, the way AppKit does before every ⌘ key.
        let menu = MainMenu.akari()
        for i in items(menu) where i.action == #selector(MainWindowController.runCommand(_:)) { i.target = wc }
        menu.items.forEach { $0.submenu?.update() }
        let silent = items(menu).filter { $0.target === wc && !$0.isEnabled && !$0.isHidden && ($0.toolTip ?? "").isEmpty && $0.identifier?.rawValue.hasSuffix(".twin") == false }.map(\.title)
        check("live-menu-says-why", silent.isEmpty, ["silent": silent])
        let old = MainMenu.classic()
        for i in items(old) where i.action.map({ wc.responds(to: $0) }) == true { i.target = wc }
        func typical(_ m: NSMenu) async -> Double {
            var spent: [Double] = []
            for _ in 0..<20 {
                await wait(0.02)
                let t = CACurrentMediaTime()
                m.items.forEach { $0.submenu?.update() }
                spent.append((CACurrentMediaTime() - t) * 1000)
            }
            return spent.sorted()[10]
        }
        let new = await typical(menu), was = await typical(old)
        check("live-menu-fast", new < 5, ["ms": new, "ms in today's menus": was])

        // ⌘1 to ⌘9 as on screen: a folded project's sessions have no number.
        let order = Commands.onScreen(wc)
        func key(_ k: String) { if let e = press(.init(k)) { _ = menu.performKeyEquivalent(with: e) } }
        for (i, id) in order.enumerated() { key("⌘\(i + 1)"); check("live-jump-\(i + 1)", wc.tabs.selectedID == id, [:]) }
        let harbor = wc.tabs.tabs.filter { $0.launch.cwd.hasSuffix("harbor") }.map(\.id), orchard = wc.tabs.tabs.first { $0.launch.cwd.hasSuffix("orchard") }?.id
        let fold = wc.tabs.tab(harbor[0]).map { wc.sessions.snapshot.session($0.id)?.projectKey ?? $0.cwd } ?? ""
        wc.sidebar.toggleCollapse(fold)
        await wait(0.3)
        key("⌘1")
        today("live-jump-skips-folded", Commands.onScreen(wc) == [orchard].compactMap { $0 } && wc.tabs.selectedID == orchard, [:])
        wc.sidebar.toggleCollapse(fold)
        await wait(0.3)

        // Panes: a row's session comes beside; from the menu the next one does; four is the end of it.
        Commands.run(.splitRight, on: .init(session: harbor[0]))
        await wait(0.3)
        check("live-split-with-a-row", wc.stage.panes.count == 2 && wc.tabs.selectedID == harbor[0] && wc.stage.shownTabIDs.contains(orchard), [:])
        key("⌘D"); await wait(0.5)
        key("⇧⌘D"); await wait(1)
        today("live-four-panes", wc.stage.panes.count == 4 && why(.splitRight) == "Four panes are the most there can be", ["panes": wc.stage.panes.count])
        key("⌥⌘W"); key("⌥⌘W"); key("⌥⌘W")
        await wait(0.3)
        today("live-close-panes", wc.stage.panes.count == 1 && wc.tabs.tabs.count == 4 && why(.closePane) == "There is only one pane", [:])

        // ⌘W and ⇧⌘T.
        wc.select(harbor[1])
        key("⌘W"); await wait(0.5)
        check("live-close", wc.tabs.tab(harbor[1]) == nil && ClosedSessions.last?.saved.cwd == base + "/harbor", [:])
        let before = Set(wc.tabs.tabs.map(\.id))
        key("⇧⌘T"); await wait(10) { wc.tabs.tabs.count > before.count }
        let back = wc.tabs.tabs.first { !before.contains($0.id) }
        today("live-reopen", back?.launch.cwd == base + "/harbor" && back?.id != harbor[1] && wc.tabs.selectedID == back?.id && ClosedSessions.last == nil, [:])

        // A Claude session (cat): its conversation's id comes back, and only once the first one is gone.
        let account = Account(index: 1, name: "live", dir: URL(fileURLWithPath: base + "/account"), isPrimary: false)
        try? fm.createDirectory(at: account.dir, withIntermediateDirectories: true)
        let claude = wc.openTab(Launch(kind: .claude(resume: "11111111-2222-3333-4444-555555555555"), cwd: base + "/orchard", configDir: account.dir.path), account: account)
        wc.select(claude)
        let core = wc.tabs.tab(claude)?.core as? SwiftTermCore
        await wait(8) { core?.shellPid ?? 0 > 0 }
        await wait(2)
        core?.pressEscape()
        await wait(3) { core?.visibleText().contains("^[") == true }
        check("live-escape-arrives", core?.visibleText().contains("^[") == true && core?.visibleText().contains("^[[27u") == false, ["screen": core?.visibleText().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""])
        let pid = core?.shellPid ?? 0, start = core?.shellStartedAt
        let kinds = Commands.forSession(claude).compactMap { $0.row?.id }
        check("live-session-rows", kinds.first == .open && kinds.contains(.fullSpeed) && kinds.last == .close, ["got": kinds.map(\.rawValue)])
        wc.tabs.close(claude)   // without the question: whether `cat` counts as busy isn't the point here
        check("live-close-only-by-hand-is-noted", ClosedSessions.last == nil, [:])
        ClosedSessions.push(.init(title: "Queue uploads", saved: .init(kind: "claude", cwd: base + "/orchard", accountId: account.id, sessionId: "11111111-2222-3333-4444-555555555555", startedAt: nil),
                                  account: account, shell: pid, shellStart: start, helper: nil))
        Commands.run(.reopen)
        var early = false
        await wait(12) {
            let opened = wc.tabs.tabs.contains { $0.launch.configDir == account.dir.path }
            if opened, !PtyHost.members(ofSession: pid, startedAt: start).isEmpty { early = true }
            return opened
        }
        let again = wc.tabs.tabs.first { $0.launch.configDir == account.dir.path }
        check("live-reopen-claude", again?.isClaudeTab == true && again?.account?.id == account.id && !early, ["early": early])

        // A sheet in front: ⌘W closes that, and the terminal's own commands say why they wait.
        wc.showLauncher()
        await wait(0.3)
        let count = wc.tabs.tabs.count
        check("live-overlay", why(.find) == "Close what is open over the window first" && !Commands.forPalette().isEmpty
            && Commands.forPalette().first { $0.id == .find }?.isEnabled == true, [:])
        key("⌘W"); await wait(0.3)
        check("live-close-takes-the-sheet-first", !wc.hasOverlay && wc.tabs.tabs.count == count, [:])
        Commands.run(.sidebarStyle); Commands.run(.sidebarStyle)
        check("live-tooltip", Commands.tip(.newSession) == "New session (⌘N)" && Commands.tip(.sidebar) == "Hide sidebar (⌃⌘S)", [:])

        for t in wc.tabs.tabs { wc.tabs.close(t.id) }
        w.orderOut(nil)
        await wait(1)
        return true
    }

    // MARK: The list

    private static func list(_ check: Check) {
        let all = Commands.all, ids = all.map(\.id)
        let twice = Dictionary(grouping: ids, by: { $0 }).filter { $1.count > 1 }.keys.map(\.rawValue)
        let missing = Set(Commands.ID.allCases).subtracting(ids).map(\.rawValue)
        check("commands-each-once", twice.isEmpty && missing.isEmpty, ["twice": twice, "missing": missing])
        let unnamed = all.filter { $0.name.trimmingCharacters(in: .whitespaces).isEmpty || $0.name.contains("…") }.map(\.id.rawValue)
        check("commands-have-names", unnamed.isEmpty, ["bad": unnamed])
        let names = Dictionary(grouping: all, by: \.name).filter { $1.count > 1 }.keys.sorted()
        check("commands-names-differ", names.isEmpty, ["same": names])
        let noIcon = all.filter { !Art.has($0.icon) || $0.picture.map { !Art.has($0) } ?? false }.map { "\($0.id.rawValue): \($0.icon)" }
        check("commands-have-icons", noIcon.isEmpty, ["bad": noIcon])
        let noDeed = all.filter { c in
            if case .window(let s) = c.does { return !MainWindowController.instancesRespond(to: s) }
            return false
        }.map(\.id.rawValue)
        check("commands-have-actions", noDeed.isEmpty, ["bad": noDeed])
        let agreed: [(Commands.ID, String)] = [
            (.allowOnce, "Allow once"), (.deny, "Deny"), (.open, "Open"), (.splitRight, "Split right"), (.splitDown, "Split down"), (.close, "Close session"),
            (.reopen, "Reopen the last one"), (.commit, "Commit"), (.commitAndPush, "Commit and push"), (.newSession, "New session"), (.newProject, "New project"),
            (.newShell, "New shell"), (.otherAccount, "New session on another account"), (.rename, "Rename"), (.stop, "Stop"), (.settings, "Settings"),
            (.usage, "Usage"), (.activity, "Activity"), (.accounts, "Accounts"),
        ]
        check("commands-agreed-names", agreed.allSatisfy { Commands[$0].name == $1 }, [:])
        // Every one can be found: in the menu bar, or on a row.
        let inBar = MainMenu.bar.flatMap { $0.items.compactMap { $0 } }
        let onRows: Set<Commands.ID> = [.open, .allowOnce, .deny, .resume, .fullSpeed, .markSeen, .copyBranch, .removeWorktree, .showInFinder, .copyPath,
                                        .continueLast, .pastSessions, .pin, .locate, .removeProject, .theme, .keepAwake]
        let nowhere = Set(ids).subtracting(inBar).subtracting(onRows), both = Set(inBar).intersection(onRows), twiceInBar = Dictionary(grouping: inBar, by: { $0 }).filter { $1.count > 1 }.keys
        check("commands-all-placed", Set(inBar).union(onRows) == Set(ids) && both.isEmpty && twiceInBar.isEmpty,
              ["nowhere": nowhere.map(\.rawValue), "in the bar and on rows": both.map(\.rawValue), "twice in the bar": twiceInBar.map(\.rawValue)])
        check("menu-title-capitals", Commands.menuTitle("New session on another account") == "New Session on Another Account"
            && Commands.menuTitle("New session or jump to…") == "New Session or Jump To…" && Commands.menuTitle("Stop") == "Stop", [:])
    }

    private static func keys(_ check: Check) {
        for context in [Commands.Context.window, .palette] {
            let all = Commands.all.filter { $0.context == context }.flatMap { c in ([c.key].compactMap { $0 } + c.also).map { ($0, c.id.rawValue) } }
            let shared = Dictionary(grouping: all, by: \.0).filter { $1.count > 1 }.map { "\($0.label): " + $1.map(\.1).joined(separator: ", ") }
            check("keys-no-two-share-\(context)", shared.isEmpty, ["shared": shared])
        }
        let all = Commands.all.flatMap { [$0.key].compactMap { $0 } + $0.also }
        // No bare key does anything, so none closes a session; and Escape and Delete are nobody's.
        check("keys-all-with-command", all.allSatisfy { $0.mods.contains(.command) }, [:])
        check("keys-never-escape-or-delete", all.allSatisfy { !["\u{1B}", "\u{8}", "\u{7F}", "⌫", "⎋"].contains($0.char) && $0.char.count == 1 }, [:])
        let badly = all.filter { k in
            let signs = k.label.dropLast(1).map(String.init), order = ["⌃", "⌥", "⇧", "⌘"]
            return signs != order.filter(signs.contains) || signs.isEmpty
        }.map(\.label)
        check("keys-written-the-mac-way", badly.isEmpty, ["bad": badly])
    }

    // MARK: Today's shortcuts, one by one

    /// Every key of the menus as they were on 2026-12-25, what it called, and the command it is now.
    private static let today: [(key: String, action: String, now: Commands.ID)] = [
        ("⌘,", "showSettings:", .settings), ("⌘H", "hide:", .hide), ("⌥⌘H", "hideOtherApplications:", .hideOthers), ("⌘Q", "terminate:", .quit),
        ("⌘Z", "undo:", .undo), ("⇧⌘Z", "redo:", .redo), ("⌘X", "cut:", .cut), ("⌘C", "copy:", .copy), ("⌘V", "paste:", .paste), ("⌘A", "selectAll:", .selectAll),
        ("⌘K", "newSession:", .palette), ("⌘N", "newSessionInProject:", .newSession), ("⇧⌘N", "newProject:", .newProject), ("⌘T", "newShellTab:", .newShell),
        ("⇧⌘R", "renameSession:", .rename), ("⌘D", "splitRight:", .splitRight), ("⇧⌘D", "splitDown:", .splitDown), ("⌥⌘W", "closeFocusedPane:", .closePane),
        ("⌘W", "closeTab:", .close), ("⇧⌘W", "performClose:", .closeWindow), ("⌥⌘K", "clearTerminal:", .clear), ("⌘F", "findInTerminal:", .find),
        ("⌘G", "findNext:", .findNext), ("⇧⌘G", "findPrevious:", .findPrevious), ("⌃⌘S", "toggleSidebarPane:", .sidebar), ("⌥⌘I", "toggleInspectorPane:", .panel),
        ("⌥⌘1", "showPanelPage:", .pageOverview), ("⌥⌘2", "showPanelPage:", Look.akari ? .pageChanges : .pagePreview), ("⌥⌘3", "showPanelPage:", .pageFiles),
        ("⌥⌘4", "showPanelPage:", Look.akari ? .pagePreview : .pageChanges), ("⌥⌘5", "showPanelPage:", .pageTasks), ("⌥⌘6", "showPanelPage:", .pagePullRequest),
        ("⌃⌘←", "focusSidebar:", .focusSidebar), ("⌃⌘→", "focusSidePanel:", .focusPanel), ("⌃⌘↓", "focusTerminal:", .focusTerminal),
        ("⌃⌘G", "toggleGrouping:", .sidebarStyle), ("⌃⌘=", "equalizePanes:", .equalize), ("⌘+", "biggerText:", .bigger), ("⌘=", "biggerText:", .bigger),
        ("⌘-", "smallerText:", .smaller), ("⌘0", "actualSizeText:", .actualSize), ("⌃⌘F", "toggleFullScreen:", .fullScreen),
        ("⌥⌘↑", "previousSession:", .previousSession), ("⌥⌘↓", "nextSession:", .nextSession), ("⇧⌘A", "nextWaitingSession:", .nextWaiting),
        ("⌥⌘←", "focusPreviousPane:", .previousPane), ("⌥⌘→", "focusNextPane:", .nextPane), ("⌘M", "performMiniaturize:", .minimize),
        ("⌘1", "jumpToSession:", .jump1), ("⌘2", "jumpToSession:", .jump2), ("⌘3", "jumpToSession:", .jump3), ("⌘4", "jumpToSession:", .jump4),
        ("⌘5", "jumpToSession:", .jump5), ("⌘6", "jumpToSession:", .jump6), ("⌘7", "jumpToSession:", .jump7), ("⌘8", "jumpToSession:", .jump8),
        ("⌘9", "jumpToSession:", .jump9),
    ]
    /// The ones that do a little more than the method they called, by going through it or beside it (CommandList.swift).
    private static let beside: Set<Commands.ID> = Set(Commands.ID.jumps + Commands.pages.map(\.command))
        .union([.nextWaiting, .newSession, .newShell, .rename, .splitRight, .splitDown, .closePane, .close, .sidebarStyle, .clear, .bigger, .smaller, .actualSize])

    private static func items(_ m: NSMenu) -> [NSMenuItem] { m.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
    private static func same(_ i: NSMenuItem, _ k: Commands.Key) -> Bool { i.keyEquivalent == k.char && i.keyEquivalentModifierMask == k.mods }

    /// With the switch off nothing changed.
    private static func classicMenu(_ check: Check) {
        let m = MainMenu.classic(), keyed = items(m).filter { !$0.keyEquivalent.isEmpty }
        check("menu-today-titles", m.items.map(\.title) == [AppName.shown, "Edit", "Shell", "View", "Go", "Window"], ["got": m.items.map(\.title)])
        let wrong = today.filter { t in keyed.filter { same($0, .init(t.key)) }.map { $0.action.map(NSStringFromSelector) } != [t.action] }.map(\.key)
        check("menu-today-every-shortcut", wrong.isEmpty && keyed.count == today.count, ["wrong": wrong, "items": keyed.count, "listed": today.count])
    }

    private static func newMenu(_ check: Check) {
        let m = MainMenu.akari(), all = items(m), keyed = all.filter { !$0.keyEquivalent.isEmpty }
        check("menu-new-titles", m.items.map(\.title) == [AppName.shown, "Edit", "Session", "View", "Go", "Window", "Help"], ["got": m.items.map(\.title)])
        check("menu-new-help-search", NSApp.helpMenu === m.items.last?.submenu && NSApp.windowsMenu?.title == "Window", [:])
        var wrong: [String] = []
        for t in today {
            let found = keyed.filter { same($0, .init(t.key)) }, c = Commands[t.now]
            let ok: Bool
            switch c.does {
            case .native(let s): ok = NSStringFromSelector(s) == t.action && found.first?.action == s
            case .window(let s): ok = NSStringFromSelector(s) == t.action
            case .act: ok = beside.contains(t.now)
            }
            if found.count != 1 || MainMenu.command(of: found[0].identifier)?.id != t.now || !ok { wrong.append(t.key) }
        }
        check("menu-new-every-old-shortcut", wrong.isEmpty, ["wrong": wrong, "checked": today.count])
        let shared = Dictionary(grouping: keyed, by: { "\($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent)" }).filter { $1.count > 1 }
        check("menu-new-no-shared-keys", shared.isEmpty, ["shared": shared.values.map { $0.map(\.title) }])
        let added = keyed.filter { i in !today.contains { same(i, .init($0.key)) } }.compactMap { MainMenu.command(of: $0.identifier)?.id.rawValue }
        check("menu-new-added-keys", Set(added) == ["reopen", "back", "sidebar", "panel", "splitRight", "activity"] && added.count == 6, ["added": added])

        // Pressed for real: AppKit finds the item, with everything available.
        let hand = Hand()
        var f = full()
        f.order = (0..<9).map { (UUID(), "Session \($0)") }
        hand.facts = f
        for i in all where i.action == #selector(MainWindowController.runCommand(_:)) { i.target = hand }
        var missed: [String] = []
        let extra: [(Commands.Key, Commands.ID)] = Commands.all.flatMap { c in c.context == .window ? c.also.map { ($0, c.id) } : [] } + [(.init("⇧⌘T"), .reopen)]
        for (key, id) in today.map({ (Commands.Key($0.key), $0.now) }) + extra where !isNative(id) {
            hand.did = nil
            if let e = press(key) { _ = m.performKeyEquivalent(with: e) }
            if hand.did != id { missed.append(key.label) }
        }
        check("menu-new-keys-pressed", missed.isEmpty, ["missed": missed])
        hand.did = nil
        for k in ["\u{1B}", "\u{7F}", "w", "\r"] { _ = press(char: k, []).map(m.performKeyEquivalent) }
        check("menu-new-bare-keys-pass", hand.did == nil, ["did": hand.did?.rawValue ?? "nothing"])
    }

    private static func isNative(_ id: Commands.ID) -> Bool { if case .native = Commands[id].does { return true }; return false }

    /// Stands where the window would.
    private final class Hand: NSObject, NSMenuItemValidation {
        var did: Commands.ID?
        var facts = Commands.Facts()
        @objc func runCommand(_ i: NSMenuItem) { did = MainMenu.command(of: i.identifier)?.id }
        func validateMenuItem(_ i: NSMenuItem) -> Bool { MainActor.assumeIsolated { MainMenu.validate(i, facts) } }
    }

    /// A key as the keyboard sends it (made here, never posted), on a US layout.
    private static let codes: [String: CGKeyCode] = {
        var m: [String: CGKeyCode] = [:]
        for (c, k) in zip("asdfhgzxcvbqweryt123465=97-80]ou[ip", [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35]) { m[String(c)] = CGKeyCode(k) }
        for (c, k) in zip("ljk\\,nm", [37, 38, 40, 42, 43, 45, 46]) { m[String(c)] = CGKeyCode(k) }
        for (c, k) in zip(["\r", "\u{7F}", "\u{1B}"], [36, 51, 53]) { m[c] = CGKeyCode(k) }
        for (c, k) in zip(["←", "→", "↓", "↑"], [123, 124, 125, 126]) { m[Commands.Key("⌘" + c).char] = CGKeyCode(k) }
        return m
    }()
    static func press(_ k: Commands.Key) -> NSEvent? { k.char == "+" ? press(char: "=", k.mods.union(.shift)) : press(char: k.char, k.mods) }
    private static func press(char: String, _ mods: NSEvent.ModifierFlags) -> NSEvent? {
        guard let code = codes[char], let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) else { return nil }
        var f: CGEventFlags = []
        for (a, b) in [(NSEvent.ModifierFlags.command, CGEventFlags.maskCommand), (.shift, .maskShift), (.option, .maskAlternate), (.control, .maskControl)] where mods.contains(a) { f.insert(b) }
        e.flags = f
        return NSEvent(cgEvent: e)
    }

    // MARK: When, and why not

    private static func account(_ n: Int) -> Account {
        Account(index: n, name: "a\(n)", dir: URL(fileURLWithPath: "/demo/a\(n)"), isPrimary: false)
    }

    /// Everything can be done: Claude is working in a repository with changes, two panes, two accounts.
    private static func full() -> Commands.Facts {
        var f = Commands.Facts()
        f.session = .init(title: "Queue uploads", working: true, cwd: "/demo/harbor", project: "/demo/harbor", account: account(1), branch: "main", changes: 3, ahead: 1)
        f.project = .init(path: "/demo/harbor")
        f.panes = 2
        f.waiting = 1
        f.typeSize = 15
        f.closed = "Tidy up"
        f.accounts = [(account(1), nil), (account(2), nil)]
        f.order = [(f.session!.id, "Queue uploads"), (UUID(), "fix the tests")]
        return f
    }

    private static func availability(_ check: Check) {
        var states: [(String, Commands.Facts)] = [("full", full())]
        func add(_ name: String, _ change: (inout Commands.Facts) -> Void) { var f = full(); change(&f); states.append((name, f)) }
        add("nothing open") { $0.session = nil; $0.project = nil; $0.order = []; $0.panes = 1; $0.waiting = 0; $0.closed = nil }
        add("window closed") { $0.windowOpen = false; $0.session = nil; $0.project = nil; $0.order = [] }
        add("sheet open") { $0.overlay = true }
        add("shell") { $0.session?.isClaude = false; $0.session?.working = false; $0.session?.changes = nil; $0.session?.branch = nil }
        add("four panes") { $0.panes = 4; $0.canSplit = false }
        add("asking") { $0.session?.working = false; $0.session?.asking = true }
        add("asking, certain") { $0.session?.asking = true; $0.session?.asked = "npm test" }
        add("clean") { $0.session?.working = false; $0.session?.changes = 0; $0.session?.ahead = 0 }
        add("one account") { $0.accounts = [($0.session!.account!, nil)] }
        add("no room anywhere") { $0.accounts[1].why = "Out of usage until 7:40 pm" }
        add("test copy") { $0.installed = false }
        let m = MainMenu.akari()
        var silent: [String] = [], long: [String] = []
        for (name, f) in states {
            for c in Commands.all {
                guard c.exists?(f) ?? true, let why = Commands.why(c.id, f) else { continue }
                if why.isEmpty || why.count > 90 || why.hasSuffix(".") { long.append("\(name): \(c.id.rawValue): \(why)") }
            }
            for i in items(m) where i.action == #selector(MainWindowController.runCommand(_:)) {
                guard let (id, twin) = MainMenu.command(of: i.identifier), !twin else { continue }
                let on = MainMenu.validate(i, f)
                if !on, !i.isHidden, (i.toolTip ?? "").isEmpty { silent.append("\(name): \(id.rawValue)") }
                if on, i.toolTip != nil, id != .reopen { silent.append("\(name): \(id.rawValue) says why though it can") }
            }
        }
        check("disabled-commands-say-why", silent.isEmpty, ["bad": silent])
        check("reasons-are-short", long.isEmpty, ["bad": long])
        func why(_ state: String, _ id: Commands.ID) -> String? { Commands.why(id, states.first { $0.0 == state }!.1) }
        let dead = Commands.all.filter { $0.exists?(full()) ?? true && ![.commit, .commitAndPush, .push, .allowOnce, .deny, .resume].contains($0.id) }
            .filter { Commands.why($0.id, full()) != nil }.map(\.id.rawValue)
        check("available-when-they-should", dead.isEmpty, ["dead": dead])
        check("commit-waits-for-claude", why("full", .commit) == "Once Claude is done" && why("clean", .commit) != nil && why("asking", .commit) == "Once Claude is done", [:])
        // The Changes page refuses all three in the middle of a turn, so the commands say it first.
        var rested = full()
        rested.session?.working = false
        check("push-waits-for-claude", why("full", .push) == "Once Claude is done" && Commands.why(.push, rested) == nil && Commands.why(.commit, rested) == nil, [:])
        check("stop-only-while-working", why("full", .stop) == nil && why("asking", .stop) != nil && why("clean", .stop) != nil && why("shell", .stop) != nil, [:])
        check("split-up-to-four", why("full", .splitRight) == nil && why("four panes", .splitRight) != nil && why("four panes", .splitDown) != nil, [:])
        check("other-account-needs-room", why("full", .otherAccount) == nil && why("one account", .otherAccount) != nil && why("no room anywhere", .otherAccount) != nil, [:])
        // Never from a command that isn't certain, and not at all until the part that answers is there.
        check("allow-needs-the-command", why("asking", .allowOnce)?.contains("in full") == true && why("full", .allowOnce) != nil && why("asking, certain", .allowOnce) != nil, [:])
        // ⌘W is never dead while there is a window, and new things can always be started.
        check("close-always-answers", states.allSatisfy { $0.0 == "window closed" || Commands.why(.close, $0.1) == nil }, [:])
        let openers: [Commands.ID] = [.palette, .newSession, .newProject, .newShell, .settings, .accounts, .activity, .usage]
        check("starting-never-off", states.allSatisfy { s in openers.allSatisfy { Commands.why($0, s.1) == nil && Commands[$0].opensWindow } }, [:])

        // ⌘1 to ⌘9 are the sessions in their order, by their own names, and no more of them than there are.
        let jumps = Commands.ID.jumps.compactMap { id in items(m).first { MainMenu.command(of: $0.identifier)?.id == id } }
        for i in jumps { _ = MainMenu.validate(i, full()) }
        check("jumps-follow-the-list", jumps.count == 9 && jumps.prefix(2).map(\.title) == ["Queue uploads", "fix the tests"] && jumps.prefix(2).allSatisfy { !$0.isHidden }
            && jumps.dropFirst(2).allSatisfy(\.isHidden) && jumps[0].state == .on, ["got": jumps.map(\.title)])
    }

    // MARK: Rows

    private static func rows(_ check: Check) {
        func ids(_ e: [Commands.Entry]) -> [Commands.ID] { e.compactMap { $0.row?.id } }
        func tidy(_ e: [Commands.Entry]) -> Bool {
            func line(_ x: Commands.Entry?) -> Bool { if case .separator? = x { return true }; return false }
            return !e.isEmpty && !line(e.first) && !line(e.last) && zip(e, e.dropFirst()).allSatisfy { !(line($0) && line($1)) }
        }
        var f = full()
        let s = Commands.session(.init(session: f.session!.id), f, inPane: false), head = Commands.session(.init(session: f.session!.id), f, inPane: true)
        check("session-menu", tidy(s) && ids(s).first == .open && ids(s).last == .close && ids(s).contains(.stop) && ids(s).contains(.pageChanges)
            && Set(ids(s)).count == ids(s).count, ["got": ids(s).map(\.rawValue)])
        // Whatever leaves a small header's buttons is in its "…" (review finding 28).
        check("header-menu", tidy(head) && !ids(head).contains(.open) && Set([.splitRight, .splitDown, .closePane, .pageChanges]).isSubset(of: Set(ids(head))), [:])
        check("rows-same-words", s.compactMap(\.row).allSatisfy { r in
            r.title.replacingOccurrences(of: "…", with: "") == (Commands[r.id].title?(f) ?? Commands[r.id].name).replacingOccurrences(of: "…", with: "")
                && r.key == Commands.key(r.id) && r.icon == Commands[r.id].icon
        }, [:])
        let p = Commands.project(.init(project: "/demo/harbor"), f, onPage: false)
        check("project-menu", tidy(p) && ids(p) == [.open, .newSession, .continueLast, .pastSessions, .newShell, .pin, .sortProjects, .showInFinder, .copyPath], ["got": ids(p).map(\.rawValue)])
        check("page-menu", tidy(Commands.project(.init(project: "/demo/harbor"), f, onPage: true)) && !ids(Commands.project(.init(project: "/demo/harbor"), f, onPage: true)).contains(.pin), [:])
        f.project?.missing = true
        f.onProject = true
        check("project-menu-missing", ids(Commands.project(.init(project: "/demo/harbor"), f, onPage: false)) == [.locate, .copyPath, .pin]
            && Commands.why(.newSession, f) != nil, [:])
        f.onProject = false
        check("missing-project-never-blocks-the-key", Commands.why(.newSession, f) == nil, [:])
        for state in [full(), Commands.Facts()] {
            let rows = Commands.palette(.init(fromPalette: true), state), off = rows.drop { $0.isEnabled }
            check("palette-rows", !rows.isEmpty && off.allSatisfy { !$0.isEnabled && $0.why?.isEmpty == false } && Set(rows.map(\.id)).count == rows.count
                && [.rename, .close, .commit, .splitRight, .stop, .pageChanges, .sidebar, .reopen, .otherAccount].allSatisfy { id in rows.contains { $0.id == id } }, [:])
        }
        check("palette-start", Commands.paletteStart.allSatisfy { Commands[$0].picture != nil }, [:])
        let choices = Commands[.otherAccount].choices?(full()) ?? []
        check("other-accounts-listed", choices.count == 1 && choices[0].account?.name == "a2", [:])
    }

    private static func closed(_ check: Check) {
        let before = ClosedSessions.list
        defer { while ClosedSessions.pop() != nil {}; before.forEach(ClosedSessions.push) }
        for i in 0..<25 {
            ClosedSessions.push(.init(title: "\(i)", saved: .init(kind: "shell", cwd: "/", accountId: nil, sessionId: nil, startedAt: nil), account: nil,
                                      shell: 0, shellStart: nil, helper: nil))
        }
        check("reopen-last-first", ClosedSessions.list.count == 20 && ClosedSessions.pop()?.title == "24" && ClosedSessions.pop()?.title == "23", [:])
    }

    // MARK: What a test copy may not do

    /// A made-up home with two accounts, a repository of skills, and a settings file kept with the dotfiles.
    private static func inHome(_ body: @MainActor (String) -> Void) {
        let (home, was) = makeHome()
        defer { leaveHome(home, was) }
        body(home)
    }

    private static func leaveHome(_ home: String, _ was: String) {
        RealData.home = was
        try? FileManager.default.removeItem(atPath: home)
    }

    private static func makeHome() -> (home: String, was: String) {
        let fm = FileManager.default, was = RealData.home
        let home = TurnChanges.normalize(NSTemporaryDirectory() + "akari-guard-\(getpid())-\(UInt32.random(in: 0 ... .max))")
        for d in ["/.claude/skills/mine", "/.claude-accounts/work", "/dotfiles", "/Code/harbor", "/.config"] {
            try? fm.createDirectory(atPath: home + d, withIntermediateDirectories: true)
        }
        write("{}", home + "/dotfiles/settings.json")
        write("hello", home + "/.claude/CLAUDE.md")
        try? fm.createSymbolicLink(atPath: home + "/.claude/settings.json", withDestinationPath: home + "/dotfiles/settings.json")
        try? fm.createSymbolicLink(atPath: home + "/Code/accounts", withDestinationPath: home + "/.claude-accounts")
        RealData.home = home
        return (home, was)
    }
    private static func write(_ s: String, _ path: String) { try? Data(s.utf8).write(to: URL(fileURLWithPath: path)) }
    private static func read(_ path: String) -> String? { FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) } }
    private static func there(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    private static func places(_ check: Check) {
        check("this-is-a-test-copy", !AppCopy.isInstalled, [:])
        let oneSentence = RealData.Act.allCases.allSatisfy { $0.why.hasSuffix(".") && $0.why.dropLast().allSatisfy { $0 != "." } }
        check("refusals-one-sentence", oneSentence, [:])
        inHome { home in
            let inside = ["/.claude", "/.claude/CLAUDE.md", "/.claude/new/file", "/.claude.json", "/.claude-accounts/work", "/.claude-accounts/new", "/.CLAUDE/x",
                          "/Code/../.claude/x", "/Code/accounts/work", "/Code/accounts/new", "/dotfiles/settings.json", "/.claude/settings.json"]
            let outside = ["", "/Code/harbor", "/Code/harbor/.claude/settings.json", "/.config", "/dotfiles/zshrc", "/claude", "/Code/.claude-accounts"]
            let wrong = inside.filter { !RealData.holds(home + $0, home: home) } + outside.filter { RealData.holds(home + $0, home: home) }
            check("real-places", wrong.isEmpty, ["wrong": wrong])
            check("installed-app-may", RealData.Act.allCases.allSatisfy { RealData.refusal($0, at: home + "/.claude/x", installed: true, home: home) == nil }, [:])
        }
        let real = [Paths.home.appendingPathComponent(".claude"), Paths.home.appendingPathComponent(".claude.json"), Paths.accountsDir.appendingPathComponent("any")]
        check("real-home-is-guarded", RealData.home == Paths.home.path && real.allSatisfy { RealData.refusal(.changeFile, at: $0.path) != nil }, [:])
    }

    private static func accounts(_ check: Check) {
        inHome { home in
            let root = URL(fileURLWithPath: home + "/.claude-accounts"), work = root.appendingPathComponent("work"), primary = URL(fileURLWithPath: home + "/.claude")
            var trashed: [URL] = []
            let r = AccountRemoval.moveToTrash(work, isPrimary: false, accountsRoot: root, primaryDir: primary) { trashed.append($0); return $0 }
            check("remove-account-refused", r == .failure(.testCopy) && trashed.isEmpty && there(work.path), [:])
            check("remove-account-explains", AccountRemoval.check(work, isPrimary: false, accountsRoot: root, primaryDir: primary)?.description == RealData.Act.removeAccount.why, [:])
            var said = ""
            do { _ = try AccountFolder.make("new", in: root, sharing: primary) } catch { said = error.localizedDescription }
            check("add-account-refused", said == RealData.Act.addAccount.why && !there(home + "/.claude-accounts/new"), ["said": said])
            // The installed app still can, with the shared settings linked in.
            let made = try? AccountFolder.make("new", in: root, sharing: primary, installed: true)
            check("add-account-installed", made.map { there($0.path + "/CLAUDE.md") } == true, [:])
            check("project-inside-accounts-refused", NewProject.make(home + "/.claude-accounts/project", git: true) == .failure(.init(text: RealData.Act.changeFile.why))
                && !there(home + "/.claude-accounts/project") && NewProject.make(home + "/Code/new", git: false) == .success(nil), [:])
        }
        check("claude-add-never-typed", (try? AccountFolder.addCommand("x")) == nil && (try? AccountFolder.addCommand("x", installed: true)) == "claude-add x", [:])
        // The person's own folders, by name only: the Trash here is a list.
        var trashed = 0
        let real = AccountRemoval.moveToTrash(Paths.accountsDir.appendingPathComponent("any"), isPrimary: false) { _ in trashed += 1; return nil }
        check("remove-real-account-refused", real == .failure(.testCopy) && trashed == 0, [:])
    }

    private static let who = ["-c", "user.name=t", "-c", "user.email=t@localhost", "-c", "commit.gpgsign=false"]

    private static func files(_ check: Check) {
        inHome { home in
            let skills = home + "/.claude/skills/mine", harbor = home + "/Code/harbor", dots = home + "/dotfiles"
            // Set up as the person's own git would have.
            RealData.home = "/nowhere"
            for repo in [skills, harbor, dots] {
                write("one\n", repo + "/a.txt")
                _ = Git.run(["init", "-q", "-b", "main"], in: repo)
                _ = Git.run(["add", "-A"], in: repo)
                _ = Git.run(who + ["commit", "-q", "-m", "first"], in: repo)
                write("two\n", repo + "/a.txt")
            }
            write("{\"changed\":1}", dots + "/settings.json")
            RealData.home = home
            let head = Git.run(["rev-parse", "HEAD"], in: skills)
            check("git-reads-in-accounts", head.ok && Git.run(["status", "--porcelain"], in: skills).text.contains("a.txt"), [:])
            let refused = [Git.stage(root: skills, paths: ["a.txt"]), Git.discard(root: skills, paths: ["a.txt"]), ShipGit.run(["add", "-A"], in: skills),
                           ShipGit.run(["commit", "-F", "-"], in: skills, input: Data("x".utf8)), Git.run(["worktree", "add", "-b", "x", home + "/x"], in: skills)]
            check("git-writes-in-accounts-refused", refused.allSatisfy { !$0.ok && String(decoding: $0.err, as: UTF8.self).contains("test copy") }
                && Git.run(["rev-parse", "HEAD"], in: skills).text == head.text && read(skills + "/a.txt") == "two\n" && !there(home + "/x"), [:])
            check("discard-linked-settings-refused", !Git.discard(root: dots, paths: ["settings.json"]).ok && read(dots + "/settings.json") == "{\"changed\":1}"
                && Git.discard(root: dots, paths: ["a.txt"]).ok && read(dots + "/a.txt") == "one\n", [:])
            check("git-elsewhere-as-ever", Git.stage(root: harbor, paths: ["a.txt"]).ok, [:])
            undo(home, check)
        }
        let reads = [["status", "--porcelain=v2"], ["-c", "a=b", "diff"], ["--literal-pathspecs", "ls-files"], ["remote"], ["remote", "-v"], ["config", "--get", "x"],
                     ["config", "status.x"], ["symbolic-ref", "-q", "--short", "HEAD"], ["branch", "--list", "--merged", "main", "x"], ["hash-object", "-t", "tree", "/dev/null"], []]
        let writes = [["add", "-A"], ["commit"], ["push", "origin"], ["checkout", "x"], ["apply"], ["reset"], ["rm"], ["init"], ["worktree", "remove", "x"], ["worktree", "prune"],
                      ["branch", "-D", "x"], ["config", "a", "b"], ["symbolic-ref", "HEAD", "refs/heads/x"], ["remote", "add", "x", "y"], ["-c", "a=b", "clean", "-f"], ["stash"], ["gc"]]
        check("git-knows-reading", reads.allSatisfy(RealData.onlyReads) && !writes.contains(where: RealData.onlyReads), [:])
    }

    /// Undo turn, and putting it back.
    private static func undo(_ home: String, _ check: Check) {
        var trashed: [String] = []
        let was = TurnChanges.trash
        TurnChanges.trash = { trashed.append($0); return nil }
        defer { TurnChanges.trash = was }
        let made = home + "/.claude/skills/made.md", own = home + "/Code/harbor/made.md"
        write("x", made); write("x", own)
        func entry(_ path: String) -> TurnChanges.Entry { TurnChanges.Entry(path: path) }
        let r = TurnChanges.undo([entry(made), entry(own)], turnStart: nil)
        check("undo-in-accounts-refused", trashed == [own] && r.refused == RealData.Act.changeFile.why && r.failed == ["made.md"] && read(made) == "x", ["trashed": trashed])
    }

    private static func worktrees(_ check: Check) async {
        let (home, was) = makeHome()
        defer { leaveHome(home, was) }
        do {
            let repo = home + "/Code/harbor", theirs = home + "/Code/theirs", ours = home + "/Code/ours"
            _ = Git.run(["init", "-q", "-b", "main"], in: repo)
            _ = Git.run(who + ["commit", "-q", "--allow-empty", "-m", "first"], in: repo)
            _ = Git.run(["worktree", "add", "-q", "-b", "theirs", theirs], in: repo)
            _ = Git.run(["worktree", "add", "-q", "-b", "ours", ours], in: repo)
            func info(_ path: String, _ branch: String) -> WorktreeInfo { WorktreeInfo(path: path, repo: repo, branch: branch, base: nil, created: nil, mochi: true) }
            @MainActor func remove(_ i: WorktreeInfo) async -> String? {
                let was = TurnChanges.trash
                TurnChanges.trash = { try FileManager.default.moveItem(atPath: $0, toPath: home + "/trash-\(UUID().uuidString)"); return nil }
                defer { TurnChanges.trash = was }
                return await withCheckedContinuation { c in GitWorktree.offerRemoval(i, ask: { _, yes in yes() }) { c.resume(returning: $0) } }
            }
            let no = await remove(info(theirs, "theirs"))
            check("worktree-of-others-refused", no == RealData.Act.removeWorktree.why && there(theirs) && Git.run(["show-ref", "-q", "refs/heads/theirs"], in: repo).ok, [:])
            GitWorktree.register(info(ours, "ours"))
            // The entry has to be this very one.
            let bent = await remove(WorktreeInfo(path: ours, repo: repo, branch: "main", base: nil, created: nil, mochi: true))
            check("worktree-other-branch-refused", bent == RealData.Act.removeWorktree.why && there(ours), [:])
            let yes = await remove(info(ours, "ours"))
            check("worktree-of-its-own-removed", yes == nil && !there(ours) && !Git.run(["show-ref", "-q", "refs/heads/ours"], in: repo).ok, ["said": yes ?? "removed"])
            // One whose folder went by itself: only its own entry goes, not that of a drive that isn't plugged in.
            _ = Git.run(["worktree", "add", "-q", "-b", "gone", home + "/Code/gone"], in: repo)
            GitWorktree.register(info(home + "/Code/gone", "gone"))
            try? FileManager.default.removeItem(atPath: home + "/Code/gone")
            try? FileManager.default.moveItem(atPath: theirs, toPath: home + "/unplugged")
            let gone = await remove(info(home + "/Code/gone", "gone")), left = Git.run(["worktree", "list", "--porcelain"], in: repo).text
            check("worktree-missing-forgets-only-itself", gone == nil && !left.contains("/Code/gone") && left.contains("/Code/theirs"), [:])
        }
    }

    /// A button that is switched off says why (`disabledReason`): whoever presses it is told at once. Every place that switches
    /// one off has to give the reason beside it; the others are fields, or belong to today's look, and stand here.
    private static func offSaysWhy(_ check: Check) {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path), names.contains("AccountGuard.swift"),
              let find = try? NSRegularExpression(pattern: #"(\w+)(?:\[\w+\])?[?!]?\.isEnabled = (?!true\b)"#) else { return }
        let fine: [String: [String: String]] = [
            "ChangesView.swift": ["area": "a field"], "PullRequestView.swift": ["area": "a field"], "NewProjectPage.swift": ["address": "a field"], "ComponentsFields.swift": ["field": "a field"],
            "CommandBlocks.swift": ["buttons": "given when they are made"], "ComponentsControls.swift": ["s": "the choices of a switch, only used in the catalogue"],
            "BackgroundTasks.swift": ["killButton": "today's look"], "GitDiff.swift": ["openButton": "today's look", "b": "today's look"], "GitPRPage.swift": ["browserButton": "today's look", "mergeButton": "today's look", "fixButton": "today's look"],
            "GitShip.swift": ["titleField": "today's look"], "Launcher.swift": ["primaryButton": "today's look"], "LauncherViews.swift": ["toggle": "today's look"], "ProjectHome.swift": ["primaryButton": "today's look"],
            "NewProject.swift": ["createButton": "today's look", "name": "today's look", "prompt": "today's look", "git": "today's look"], "Preview.swift": ["back": "today's look", "forward": "today's look"],
            "SettingsPage.swift": ["toggleButton": "today's look", "button_": "today's look"], "TurnChanges.swift": ["confirmButton": "today's look"],
            "ComponentsCatalogue.swift": ["d": "a sample", "t": "a sample", "f": "a sample", "r7": "a sample"], "ComponentsParts.swift": ["d": "a sample", "off": "a sample", "no": "a sample", "td": "a sample"],
        ]
        var silent: [String] = [], met = Set<String>()
        for n in names.sorted() where n.hasSuffix(".swift") {
            guard let text = read(dir.path + "/" + n), !isCheck(n, text) else { continue }
            let ns = text as NSString
            for m in find.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let who = ns.substring(with: m.range(at: 1))
                if fine[n]?[who] != nil { met.insert(n + who); continue }
                if text.range(of: "\\b\(who)(\\[\\w+\\])?[?!]?\\.disabledReason = ", options: .regularExpression) == nil { silent.append("\(n):\(ns.substring(to: m.range.location).split(separator: "\n", omittingEmptySubsequences: false).count) \(who)") }
            }
        }
        for (n, l) in fine { for w in l.keys where !met.contains(n + w) { silent.append("\(n) no longer switches \(w): take it off the list") } }
        // How many files changed is said in many places, and Changes lists each new file: a folder of new ones is never one.
        let other = names.filter { n in n.hasSuffix(".swift") && !["Git.swift", "GitTrustCheck.swift", "CommandChecks.swift"].contains(n) && read(dir.path + "/" + n)?.contains("\"--untracked-files=normal\"") == true }
        check("changes-counted-one-way", other.isEmpty, ["counts a new folder as one file": other])
        check("what-is-off-says-why", silent.isEmpty, ["give a reason": silent])
    }
    // Checks and pictures work in folders of their own.
    private static let checks: Set<String> = ["CommandChecks.swift", "TurnSelfTest.swift", "LauncherTests.swift", "TerminalSelfTest.swift", "AkariWindowChecks.swift"]
    private static func isCheck(_ n: String, _ text: String) -> Bool {
        // A file that is left out of the shipped app as a whole says so in its first lines.
        let first = text.split(separator: "\n", omittingEmptySubsequences: true).prefix { $0.hasPrefix("//") || $0.hasPrefix("import ") || $0.hasPrefix("#if") }
        return checks.contains(n) || first.contains("#if DEBUG") || first.contains("#if !MOCHI_LEAN")
    }

    /// New code that throws things away has to come through here: the calls that can are only in files known to ask first.
    private static func sources(_ check: Check) {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent(), fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path), names.contains("AccountGuard.swift") else { return }
        // Each call, the files that may hold it, and why it is all right there.
        let known: [(call: String, files: [String: String])] = [
            ("trashItem(", ["AccountPrefs.swift": "removing an account, asked by name", "TurnChanges.swift": "the one way to the Trash"]),
            ("TurnChanges.trash(", ["ChangesWork.swift": "a new file, asked, and unchanged since", "ChangesMerge.swift": "a hand-edited file whose deletion was chosen", "TurnChanges.swift": "Undo turn, copied first",
                                    "WorktreeRemoval.swift": "a worktree's folder, asked with all that is in it, and unchanged since"]),
            ("TurnChanges.put(", ["ChangesMerge.swift": "a chosen side, only over the marks that were read, copied first", "TurnChanges.swift": "Undo turn and Put back"]),
            ("removeItem(", ["AccountPrefs.swift": "its check's own folder", "Accounts.swift": "the app's own index", "ImageInput.swift": "pictures it wrote itself", "NewProject.swift": "its check's own folder", "SupportFolder.swift": "the app's own folder",
                             "Bench.swift": "its own output", "BenchFootprint.swift": "its own output",
                             "PanelWideChecks.swift": "its made-up project", "StatusLine.swift": "its own small files", "OnboardingWorld.swift": "its made-up home", "UsageLook.swift": "its own output",
                             "SelfPlacement.swift": "its own unfinished copy of the app", "MoveFromMochiFiles.swift": "its own unfinished copy (\".moving\"), never anything of Mochi's",
                             "TurnChanges.swift": "its own copies, after a week", "TurnSnapshots.swift": "its own copies"]),
            (".moveItem(", ["Accounts.swift": "the app's own index", "TurnChanges.swift": "Put back"]),
            ("rmdir(", ["TurnChanges.swift": "Undo turn: folders the turn made, and only empty ones"]),
            ("unlink(", ["DebugControl.swift": "its own socket", "GitShip.swift": "a check's socket", "GitHunks.swift": "its copy of the index, and a check's socket", "PtydClient.swift": "its own socket", "TabRestore.swift": "its own list",
                         "ChangesMerge.swift": "a file in the way of an abort, copied first and named in the question", "StatusLine.swift": "its own small files, once they are old",
                         "EarlierIndex.swift": "its own list, half written", "MoveFromMochiFiles.swift": "its own files, half written, and its own mark", "TurnChanges.swift": "a link replaced by its copy", "TurnSnapshots.swift": "its own copies"]),
            (".recycle(", [:]),
            ("Git.discard(", ["ChangesKeeping.swift": "asked, unchanged since, copied first", "ChangesWork.swift": "a deleted file back, where nothing stands", "ChangesMerge.swift": "before an abort, copied first", "GitDiff.swift": "today's Diff page: a deleted file back"]),
            (".discard)", ["ChangesKeeping.swift": "a part, asked, copied first", "GitDiff.swift": "opens the question"]),
            ("\"checkout\"", ["Git.swift": "only names what may fetch", "GitHunks.swift": "Git.discard", "ChangesMerge.swift": "the side that was chosen"]),
            ("[\"restore\"", [:]), ("[\"switch\"", [:]), ("[\"clean\"", [:]), ("[\"stash\"", [:]), ("[\"gc\"", [:]),
            ("[\"reset\", \"-", ["GitHunks.swift": "unstages files; the folder isn't touched"]), ("--hard", [:]), ("--soft", [:]),
            ("\"rm\",", ["Git.swift": "only names what may fetch", "GitHunks.swift": "unstages before the first commit", "ChangesMerge.swift": "the deletion that was chosen"]),
            ("\"update-ref\"", ["ChangesWork.swift": "takes back its own last commit, and only if the branch still stands there",
                                 "WorktreeRemoval.swift": "a worktree's branch, asked, and only while it stands on the commit that was counted"]),
            ("--abort\"", ["ChangesMerge.swift": "asked; the person's own changes are copied first"]), ("--continue\"", ["ChangesMerge.swift": "Finish"]), ("--no-edit\"", ["ChangesMerge.swift": "Finish"]),
            ("[\"commit\"", ["ChangesWork.swift": "what was chosen, compared first", "ChangesMerge.swift": "Finish", "GitShip.swift": "today's Ship sheet, on its button",
                               "StepWords.swift": "reads what Claude ran"]),
            ("[\"push\"", ["GitShip.swift": "one named commit to one branch, never forced"]), ("\"--force", [:]), ("--force-with-lease\"", [:]), ("\"--admin\"", [:]), ("\"--delete-branch\"", [:]),
            ("\"pr\", \"merge\"", ["GitPRPage.swift": "asked, pinned to the commit on screen"]), ("\"pr\", \"close\"", [:]),
            ("\"branch\", \"-", ["GitWorktree.swift": "only lists", "ChangesWork.swift": "only lists"]),
            ("\"worktree\", \"remove\"", ["WorktreeRemoval.swift": "git's entry, once the folder is in the Trash"]), ("\"worktree\", \"prune\"", [:]),
            ("\"claude-add ", ["AccountGuard.swift": "refused in a test copy"]),
            ("accountsDir", ["Accounts.swift": "lists them", "AccountPrefs.swift": "asks the guard", "AccountsPage.swift": "asks the guard", "AccountGuard.swift": "the guard", "GitTrust.swift": "reads which folders are trusted", "Actions.swift": "reads", "Store.swift": "reads", "MainWindowSnapshot.swift": "reads"]),
        ]
        var new: [String] = [], met = Set<String>()
        for n in names where n.hasSuffix(".swift") {
            guard let text = read(dir.path + "/" + n), !isCheck(n, text) else { continue }
            for k in known where text.contains(k.call) { if k.files[n] == nil { new.append("\(n): \(k.call)") } else { met.insert(k.call + n) } }
        }
        for k in known { for f in k.files.keys where !met.contains(k.call + f) { new.append("\(f) no longer has \(k.call): take it off the list") } }
        check("nothing-new-throws-away", new.isEmpty, ["look at": new])
    }
}
#endif
