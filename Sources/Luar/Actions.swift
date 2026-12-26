import AppKit

/// Starting sessions from the menu bar. They open in Mochi's own terminal window (spec 5.1); the
/// Terminal.app path stays as a fallback (spec 8.4): hold Option, or turn on "Open sessions in
/// Terminal" in the … menu. Terminal commands run through `zsh -i` so the `claude` picker function
/// from ~/.claude-switch.zsh is loaded (it adds --dangerously-skip-permissions).
enum Actions {
    private static let terminalKey = "sessionsInTerminal"

    /// "Open sessions in Terminal", for the popover's menu.
    static var inTerminal: Bool {
        get { UserDefaults.standard.bool(forKey: terminalKey) }
        set { UserDefaults.standard.set(newValue, forKey: terminalKey) }
    }

    /// It runs `claude -a <account>`, a function of the person's own shell. Without that it could only fail, so it is
    /// offered to nobody else; whoever has it switched on can always switch it off.
    static var offersTerminal: Bool { inTerminal || FileManager.default.fileExists(atPath: Paths.home.appendingPathComponent(".claude-switch.zsh").path) }

    static var usesTerminalApp: Bool {
        (NSEvent.modifierFlags.contains(.option) && offersTerminal) || inTerminal
    }

    static func newSession(_ account: Account, in folder: String) {
        if usesTerminalApp { newSessionInTerminal(account, in: folder); return }
        MainActor.assumeIsolated { MainWindowController.shared.startSession(account: account, folder: folder) }
    }

    /// Terminal.app is the app macOS checks here, not Mochi, so Mochi's Full Disk Access doesn't
    /// help; runInTerminal's folder check covers it. Sessions Mochi hosts use Permissions.ensureAccess.
    static func newSessionInTerminal(_ account: Account, in folder: String) {
        runInTerminal("claude -a \(quote(account.name))", cwd: folder)
    }

    static func openTerminalWindow() {
        MainActor.assumeIsolated { MainWindowController.shared.present() }
    }

    static func newSessionChoosingFolder(_ account: Account) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Start Claude here"
        panel.message = "Pick a project folder for \(account.name)"
        if panel.runModal() == .OK, let url = panel.url { newSession(account, in: url.path) }
    }

    /// Recent project folders plus "Other…", popped up under the mouse.
    static func showFolderMenu(_ account: Account, recent: [String]) {
        let menu = NSMenu()
        for folder in recent {
            menu.addItem(ClosureMenuItem(Fmt.shortPath(folder)) { newSession(account, in: folder) })
        }
        if !recent.isEmpty { menu.addItem(.separator()) }
        menu.addItem(ClosureMenuItem("Other folder…") { newSessionChoosingFolder(account) })
        menu.addItem(ClosureMenuItem("New project…") {
            MainActor.assumeIsolated { MainWindowController.shared.showNewProject(account: account) }
        })
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// The rarely used actions, out of the way behind "…".
    @MainActor static func showAppMenu(_ store: Store) {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem("Open \(AppName.shown) Terminal") { openTerminalWindow() })
        let viaTerminal = ClosureMenuItem("Open sessions in Terminal") {
            UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: terminalKey), forKey: terminalKey)
        }
        viaTerminal.state = UserDefaults.standard.bool(forKey: terminalKey) ? .on : .off
        menu.addItem(viaTerminal)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Add account…") { addAccount() })
        let login = ClosureMenuItem("Open at login") { store.launchAtLogin.toggle() }
        login.state = store.launchAtLogin ? .on : .off
        if AppCopy.isInstalled { menu.addItem(login) }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Quit \(AppName.shown)") { NSApp.terminate(nil) })
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    static func addAccount() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        if let why = RealData.refusal(.addAccount, at: Paths.accountsDir.path) {
            alert.messageText = "Can't add an account here"
            alert.informativeText = why
            alert.runModal()
            return
        }
        alert.messageText = "Add a Claude account"
        alert.informativeText = "Give it a short name. A Terminal window opens — run /login there and sign in with that account."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.placeholderString = "e.g. work"
        field.focusRingType = .none
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !name.isEmpty else { return }
        guard let command = try? AccountFolder.addCommand(quote(name)) else { return }
        runInTerminal(command, cwd: Paths.home.path)
    }

    static func revealInFinder(_ path: String) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
    }

    /// A self-deleting .command file opens a fresh Terminal window without needing Automation permission.
    ///
    /// macOS privacy settings can stop Terminal reading Desktop, Documents, Downloads or iCloud
    /// folders. `cd` still works there, but Claude Code then dies at startup with a misleading
    /// "low max file descriptors" error, so check first and say what is actually wrong.
    private static func runInTerminal(_ command: String, cwd: String) {
        let script = """
        #!/bin/zsh -i
        rm -f -- "$0"
        cd -- \(quote(cwd)) || exit 1
        clear
        if /bin/ls -- . >/dev/null 2>&1; then
          \(command)
        else
          print -P "%F{red}Terminal isn't allowed to read this folder.%f"
          echo "macOS privacy settings are blocking it, so Claude Code can't start here."
          echo "Turn on Terminal under System Settings > Privacy & Security > Files and Folders"
          echo "(or Full Disk Access), then start the session again from \(AppName.shown)."
          open 'x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders'
        fi
        exec zsh -i
        """
        let url = Paths.support.appendingPathComponent("launch-\(UUID().uuidString.prefix(8)).command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        } catch { return }
        NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    private static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}
