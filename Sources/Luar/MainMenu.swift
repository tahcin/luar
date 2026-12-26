import AppKit

/// The app's main menu, only visible while the terminal window is open (Luar is .regular then).
///
/// The Edit menu is not decoration: in Claude Code's kitty keyboard mode SwiftTerm leaves Cmd keys to
/// the menu, so without `copy:`/`paste:` items Cmd+C and Cmd+V do nothing (spikes/swiftterm/compat-notes.md).
/// Shell and View items go up the responder chain to MainWindowController.
///
/// With the new look the menus are built from the list of commands (Commands.swift); without it they are `classic`,
/// as they always were. Both can be made in one run, for the checks (CommandChecks.swift).
enum MainMenu {
    @MainActor static func make() -> NSMenu { Look.paper ? fromCommands() : classic() }

    // MARK: From the list of commands

    /// nil: a line.
    @MainActor static let bar: [(menu: Commands.Menu, items: [Commands.ID?])] = [
        (.app, [.about, nil, .settings, .accounts, .activity, .usage, .firstSteps, nil, .hide, .hideOthers, .showAll, nil, .quit]),
        (.edit, [.undo, .redo, nil, .cut, .copy, .paste, .selectAll]),
        (.session, [.palette, .newSession, .newProject, .newShell, .rename, .reopen, .bringIn, nil,
                    .splitRight, .splitDown, .closePane, nil,
                    .otherAccount, .commit, .commitAndPush, .push, .stop, nil,
                    .close, .closeWindow, nil,
                    .clear, .find, .findNext, .findPrevious]),
        (.view, [.sidebar, .sidebarStyle, .sortProjects, nil,
                 .panel] + Commands.pages.map(\.command) + [nil,
                 .focusSidebar, .focusPanel, .focusTerminal, nil,
                 .equalize, nil,
                 .bigger, .smaller, .actualSize, nil,
                 .fullScreen]),
        (.go, [.back, .home, .project, nil,
               .previousSession, .nextSession, .nextWaiting, .previousPane, .nextPane, nil] + Commands.ID.jumps),
        (.window, [.minimize, .zoom, nil, .bringAllToFront]),
        (.help, [.shortcuts, .reportProblem]),
    ]

    @MainActor static func fromCommands() -> NSMenu {
        let main = NSMenu(), f = Commands.facts()
        for (which, ids) in bar {
            let menu = submenu(in: main, which.title)
            for id in ids {
                guard let id else { menu.addItem(.separator()); continue }
                let c = Commands[id], it = item(Commands.menuTitle(Commands.title(id, f)), action(c), c.key)
                it.identifier = identifier(id)
                if let n = Commands.pages.firstIndex(where: { $0.command == id }) { it.indentationLevel = 1; it.tag = n + 1 }
                if c.choices != nil {
                    // Filled each time it opens (CommandMenus): the accounts and their limits change.
                    let sub = NSMenu(title: it.title)
                    sub.identifier = identifier(id)
                    sub.delegate = CommandMenus.shared
                    it.submenu = sub
                }
                menu.addItem(it)
                // Its other keys: items nobody sees.
                for k in c.also {
                    let twin = item(it.title, action(c), k)
                    twin.identifier = identifier(id, twin: true)
                    twin.isHidden = true
                    twin.allowsKeyEquivalentWhenHidden = true
                    menu.addItem(twin)
                }
            }
            if which == .window { NSApp.windowsMenu = menu }
            // macOS puts its search field on top of this one.
            if which == .help { NSApp.helpMenu = menu }
        }
        return main
    }

    @MainActor private static func action(_ c: Commands.Command) -> Selector {
        if case .native(let s) = c.does { return s }
        return #selector(MainWindowController.runCommand(_:))
    }

    private static func item(_ title: String, _ action: Selector, _ key: Commands.Key?) -> NSMenuItem {
        item(title, action, key?.char ?? "", key?.mods ?? .command)
    }

    private static let mark = "command."
    private static func identifier(_ id: Commands.ID, twin: Bool = false) -> NSUserInterfaceItemIdentifier {
        .init(mark + id.rawValue + (twin ? ".twin" : ""))
    }
    static func command(of item: NSUserInterfaceItemIdentifier?) -> (id: Commands.ID, twin: Bool)? {
        guard let s = item?.rawValue, s.hasPrefix(mark) else { return nil }
        let parts = s.dropFirst(mark.count).split(separator: ".")
        return parts.first.flatMap { Commands.ID(rawValue: String($0)) }.map { ($0, parts.count > 1) }
    }

    /// An item's title, tick and whether it can be used, as things stand. The reason it can't is its tooltip.
    @MainActor static func validate(_ item: NSMenuItem, _ f: Commands.Facts) -> Bool {
        guard let (id, twin) = command(of: item.identifier) else { return true }
        let c = Commands[id], there = c.exists?(f) ?? true, why = there ? Commands.why(id, f) : nil
        // With no session in front ⌘W closes the window, which has an item of its own: the key goes on working, the words
        // don't stand there twice.
        if id == .close, !twin, !f.overlay, f.session == nil {
            item.allowsKeyEquivalentWhenHidden = true
            if !item.isHidden { item.isHidden = true }
            return why == nil
        }
        if !twin {
            let title = Commands.title(id, f)
            // A session's own name stays as it is.
            let shown = id.jump != nil ? title : Commands.menuTitle(title)
            if item.title != shown { item.title = shown }
            if item.isHidden == there { item.isHidden = !there }
            let state: NSControl.StateValue = c.isOn?(f) == true ? .on : .off, tip = why ?? (id == .reopen ? f.closed : nil)
            if item.state != state { item.state = state }
            if item.toolTip != tip { item.toolTip = tip }
        }
        return there && why == nil
    }

    // MARK: Today's

    @MainActor static func classic() -> NSMenu {
        let main = NSMenu()

        let app = submenu(in: main, AppName.shown)
        app.addItem(item("About \(AppName.shown)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        app.addItem(.separator())
        app.addItem(item("Settings…", #selector(MainWindowController.showSettings(_:)), ","))
        app.addItem(item("Accounts", #selector(MainWindowController.showAccounts(_:))))
        app.addItem(item("Activity", #selector(MainWindowController.showActivity(_:))))
        // V3: these open as sheets over the terminals, like everything in the sidebar's menu.
        app.addItem(item("Usage", #selector(MainWindowController.showUsage(_:))))
        app.addItem(.separator())
        app.addItem(item("Hide \(AppName.shown)", #selector(NSApplication.hide(_:)), "h"))
        app.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        app.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        app.addItem(.separator())
        app.addItem(item("Quit \(AppName.shown)", #selector(NSApplication.terminate(_:)), "q"))

        let edit = submenu(in: main, "Edit")
        // Text fields and editors answer these through their window's undo manager; the terminal never does and
        // keeps the keys for its program (LuarTerminalView).
        edit.addItem(item("Undo", Selector(("undo:")), "z"))
        edit.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))

        let shell = submenu(in: main, "Shell")
        // ⌘K is the palette, as in the mock and most modern apps; Clear moves to ⌥⌘K. ⌘N is no longer a
        // duplicate of it (review r5 finding 37): it opens the selected session's project home (T3).
        shell.addItem(item("New Session or Jump To…", #selector(MainWindowController.newSession(_:)), "k"))
        shell.addItem(item("New Session in This Project…", #selector(MainWindowController.newSessionInProject(_:)), "n"))
        shell.addItem(item("New Project…", #selector(MainWindowController.newProject(_:)), "n", [.command, .shift]))
        shell.addItem(item("New Shell Tab", #selector(MainWindowController.newShellTab(_:)), "t"))
        shell.addItem(item("Rename Session…", #selector(MainWindowController.renameSession(_:)), "r", [.command, .shift]))
        shell.addItem(.separator())
        // R8 split panes. A split shows the next tab not on screen, or a new shell in the same folder.
        shell.addItem(item("Split Right", #selector(MainWindowController.splitRight(_:)), "d"))
        shell.addItem(item("Split Down", #selector(MainWindowController.splitDown(_:)), "d", [.command, .shift]))
        shell.addItem(item("Close Pane", #selector(MainWindowController.closeFocusedPane(_:)), "w", [.command, .option]))
        shell.addItem(.separator())
        shell.addItem(item("Close Tab", #selector(MainWindowController.closeTab(_:)), "w"))
        shell.addItem(item("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]))
        shell.addItem(.separator())
        shell.addItem(item("Clear Scrollback", #selector(MainWindowController.clearTerminal(_:)), "k", [.command, .option]))
        // Find goes to what has the keyboard: Preview's find bar when focus is in it, else the terminal.
        shell.addItem(item("Find…", #selector(MainWindowController.findInTerminal(_:)), "f"))
        shell.addItem(item("Find Next", #selector(MainWindowController.findNext(_:)), "g"))
        shell.addItem(item("Find Previous", #selector(MainWindowController.findPrevious(_:)), "g", [.command, .shift]))

        let view = submenu(in: main, "View")
        view.addItem(item("Hide Sidebar", #selector(MainWindowController.toggleSidebarPane(_:)), "s", [.command, .control]))
        // ⌥⌘I opens the side panel on its last page or closes it; ⌥⌘1–6 act like the title bar's page icons
        // (open on that page, switch, or close when it is already showing). Titles come from the panel.
        view.addItem(item("Show Side Panel", #selector(MainWindowController.toggleInspectorPane(_:)), "i", [.command, .option]))
        for (n, title) in ["Details", "Preview", "Files", "Diff", "Tasks", "Pull request"].enumerated() {
            let page = item(title, #selector(MainWindowController.showPanelPage(_:)), "\(n + 1)", [.command, .option])
            page.tag = n + 1
            page.indentationLevel = 1
            view.addItem(page)
        }
        view.addItem(.separator())
        // Keyboard reach between the three areas (review r5 finding 14).
        view.addItem(item("Focus Sidebar", #selector(MainWindowController.focusSidebar(_:)),
                          String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command, .control]))
        view.addItem(item("Focus Side Panel", #selector(MainWindowController.focusSidePanel(_:)),
                          String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command, .control]))
        view.addItem(item("Focus Terminal", #selector(MainWindowController.focusTerminal(_:)),
                          String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .control]))
        view.addItem(.separator())
        // ⇧⌘G is Find Previous (the macOS convention), so grouping moves to ⌃⌘G.
        view.addItem(item("Group by Account", #selector(MainWindowController.toggleGrouping(_:)), "g", [.command, .control]))
        view.addItem(item("Equalize Panes", #selector(MainWindowController.equalizePanes(_:)), "=", [.command, .control]))
        view.addItem(.separator())
        view.addItem(item("Bigger", #selector(MainWindowController.biggerText(_:)), "+"))
        view.addItem(item("Bigger", #selector(MainWindowController.biggerText(_:)), "="))
        view.items.last?.isHidden = true           // ⌘= too, without needing Shift
        view.items.last?.allowsKeyEquivalentWhenHidden = true
        view.addItem(item("Smaller", #selector(MainWindowController.smallerText(_:)), "-"))
        view.addItem(item("Actual Size", #selector(MainWindowController.actualSizeText(_:)), "0"))
        view.addItem(.separator())
        view.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))

        // Spec 5.4: sessions in sidebar order.
        let go = submenu(in: main, "Go")
        go.addItem(item("Previous Session", #selector(MainWindowController.previousSession(_:)),
                        String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command, .option]))
        go.addItem(item("Next Session", #selector(MainWindowController.nextSession(_:)),
                        String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .option]))
        go.addItem(item("Next Session Waiting for You", #selector(MainWindowController.nextWaitingSession(_:)), "a", [.command, .shift]))
        go.addItem(item("Previous Pane", #selector(MainWindowController.focusPreviousPane(_:)),
                        String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command, .option]))
        go.addItem(item("Next Pane", #selector(MainWindowController.focusNextPane(_:)),
                        String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command, .option]))
        go.addItem(.separator())
        for n in 1...9 {
            let jump = item("Session \(n)", #selector(MainWindowController.jumpToSession(_:)), "\(n)")
            jump.tag = n
            go.addItem(jump)
        }

        let window = submenu(in: main, "Window")
        window.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        window.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        window.addItem(.separator())
        window.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        NSApp.windowsMenu = window

        return main
    }

    private static func submenu(in main: NSMenu, _ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = menu
        main.addItem(holder)
        return menu
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        return item
    }
}

/// The submenus of the menu bar (New Session on Another Account, Sort Projects), filled as they open.
@MainActor
private final class CommandMenus: NSObject, NSMenuDelegate, NSMenuItemValidation {
    static let shared = CommandMenus()

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let (id, _) = MainMenu.command(of: menu.identifier) else { return }
        menu.removeAllItems()
        for c in Commands[id].choices?(Commands.facts()) ?? [] {
            let it = NSMenuItem(title: c.title, action: #selector(choose(_:)), keyEquivalent: "")
            it.target = self
            it.state = c.isOn ? .on : .off
            it.toolTip = c.why
            it.representedObject = c
            menu.addItem(it)
        }
    }

    /// Nothing in there has a key, so looking for one needn't fill them.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool { false }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { (item.representedObject as? Commands.Choice)?.why == nil }

    @objc private func choose(_ item: NSMenuItem) {
        if let c = item.representedObject as? Commands.Choice { Commands.run(c, on: .init()) }
    }
}

// With the window closed or another one in front (the access card), the menu bar still answers: what can open the
// window does, the rest says why not.
extension AppDelegate: NSMenuItemValidation {
    @objc func runCommand(_ sender: NSMenuItem) {
        MainActor.assumeIsolated { if let c = MainMenu.command(of: sender.identifier) { Commands.run(c.id) } }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        MainActor.assumeIsolated { MainMenu.validate(item, Commands.facts()) }
    }
}
