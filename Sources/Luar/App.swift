import SwiftUI

@main
enum Entry {
    static func main() {
        FileLimit.raise()
        FileMask.read()
        let args = CommandLine.arguments
        func arg(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        }
        if Bench.run(args) { return }
        if FullDiskAccess.runFlags(args) { return }
        if AppIdentity.runFlags(args) { return }
        if TerminalSelfTest.run(args) { return }
        if PreviewKit.run(args) { return }
        if DesignCatalogue.run(args) { return }
        if MainPagePreview.run(args) { return }
        #if DEBUG
        if MainActor.assumeIsolated({ Film.run(args) }) { return }
        if MainActor.assumeIsolated({ PaneChecks.run(args) }) { return }
        if MainActor.assumeIsolated({ EveryCommand.run(args) }) { return }
        #endif
        if let path = arg("--window-png") {
            // Mochi Terminal window to a PNG: --dark/--light, --demo for two sample tabs.
            let dark: Bool? = args.contains("--dark") ? true : args.contains("--light") ? false : nil
            MainActor.assumeIsolated { MainWindowController.snapshot(to: path, dark: dark, demo: args.contains("--demo")) }
            return
        }
        if let path = arg("--render-icon") {
            MainActor.assumeIsolated { IconRenderer.render(to: path) }
            return
        }
        if let path = arg("--mascot-sheet") {
            MainActor.assumeIsolated { IconRenderer.sheet(to: path) }
            return
        }
        if let path = arg("--laptop-closeup") {
            MainActor.assumeIsolated { IconRenderer.closeup(to: path) }
            return
        }
        if let path = arg("--preview") {
            MainActor.assumeIsolated { Preview.render(to: path, dark: args.contains("--dark")) }
            return
        }
        MainActor.assumeIsolated {
            // Two copies would take each other's sessions.
            OneCopy.orLeave()
            // Luar's first start on a Mac with Mochi: before anything of Luar's own is read or written.
            MoveFromMochi.atStart()
            // First ⌘K (spec 9b.6, r3 speed): AppKit adds "Start Dictation…" to any Edit menu, and
            // validating it (on every menu update, so on the first key equivalent) is a blocking call
            // into the dictation service: Edit.update 10–39 ms instead of 0.2 ms, the first ⌘K
            // 20–236 ms instead of 2.6 ms (measured with a bare AppKit app). Registered, not written,
            // so nothing persists. Dictation's keyboard shortcut is handled by the system, not by this
            // item, so only the menu entry goes. "Emoji & Symbols" is cheap and stays.
            UserDefaults.standard.register(defaults: ["NSDisabledDictationMenuItem": true])
            // Launch (spec 9b.1): the accounts are read, and Metal comes up when the window will come
            // back, on background threads while AppKit starts.
            AccountDiscovery.prefetchForLaunch()
            // The preview has no menu bar item to open its window from: the window is what it opens with.
            let showsWindow = TabRestore.windowOpensAtLaunch() || args.contains("--terminal-window") || AppCopy.current == .preview
            if showsWindow && MochiSettings.useMetal { MetalWarmup.start() }
            if showsWindow && ProcessInfo.processInfo.environment["MOCHI_R4_NO_TIUI"] == nil { LaunchWarmup.textInputUI() }
            BenchProbe.mark("launch.peek.end")
            // (r4: NSApplication.init's ~40–60 ms is mostly a WindowServer wait for the menu bar's
            // visibility; starting Metal after it instead of alongside made no difference in 15 A/B launches.)
            let app = NSApplication.shared
            BenchProbe.mark("launch.nsapp.shared")
            let delegate = AppDelegate()
            app.delegate = delegate
            // Always start as a menu bar app: measured, starting as .regular makes finishLaunching ~25 ms
            // slower, more than present()'s switch to .regular costs.
            app.setActivationPolicy(AppCopy.current == .preview && !AppCopy.opensBehind ? .regular : .accessory)
            BenchProbe.mark("launch.nsapp.end")
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var store: Store?
    /// The menu bar item: MenuPanel, or in the new look PopoverPanel.
    private var panel: AnyObject?

    /// Launch order (spec 9b.1): only what the first window frame needs runs here; the rest runs one
    /// task per run-loop turn after that frame (LaunchPhase), and the slow, non-visual work after that.
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            BenchProbe.mark("launch.didFinish.begin")
            InputActivity.install()   // one-time warm-ups wait for Mochi's own input to go quiet
            let args = CommandLine.arguments
            // The account list only; watches, usage and scans start after the first frame.
            let store = Store(deferred: true)
            BenchProbe.mark("launch.store.end")
            self.store = store
            // Settings that other code reads as statics, applied now and on every change.
            GitTrust.isOn = true
            AfterUpdate.look()
            if AppCopy.current != .test { MoveFromMochi.keepWhatTheyHad(); MochiSettings.settleNewcomer() }   // before anything of theirs is on disk
            MochiSettings.applyTheme()
            func applyTerminalSettings() {
                SwiftTermCore.scrollbackLines = MochiSettings.scrollbackLines
                SwiftTermCore.useMetal = MochiSettings.useMetal
            }
            applyTerminalSettings()
            NotificationCenter.default.addObserver(forName: .mochiSettingsChanged, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { applyTerminalSettings() }
            }
            BenchProbe.mark("launch.theme.end")
            MainWindowController.store = store
            if Look.akari { SettingsSheet.install(); Pages.install() }   // Settings; Home and a project's page
            FocusGuard.installIfTestInstance()
            DebugControl.startIfEnabled()
            BenchProbe.mark("launch.debugcontrol.end")
            // Tabs from before a restart or rebuild come back (TabRestore): the selected one now, the
            // rest right after the first frame. Test instances start clean.
            BenchProbe.mark("launch.restore.begin")
            let restoreWindow = TabRestore.restoreAtLaunch()
            BenchProbe.mark("launch.restore.end")
            let showWindow = restoreWindow || args.contains("--terminal-window") || AppCopy.current == .preview
            DT.registerFonts()
            if showWindow { MainWindowController.shared.present() }
            // V15: restored tabs with the window closed: nothing of the window's runs until it's opened.
            else { MainWindowController.existing?.releaseWhileClosed() }
            BenchProbe.mark("launch.present.end")

            // After the first frame, one per turn. The terminal window's main menu comes first (Mochi
            // turns into a regular app while the window is open and back into a menu bar app when it
            // closes); restored tabs were queued before it, so it goes to the front.
            // r4: built in one turn and installed in the next (together they were one 20–30 ms turn right
            // after the first frame). Queued to the front in reverse order: make, then set.
            var mainMenu: NSMenu?
            LaunchPhase.afterFirstFrame("launch.deferred.menu.set", first: true) {
                NSApp.mainMenu = mainMenu ?? MainMenu.make()
                mainMenu = nil
            }
            LaunchPhase.afterFirstFrame("launch.deferred.menu", first: true) {
                mainMenu = MainMenu.make()
            }
            LaunchPhase.afterFirstFrame("launch.deferred.awake") {
                store.awake.start(startOn: args.contains("--keep-awake"))
            }
            LaunchPhase.afterFirstFrame("launch.deferred.watch") { store.startWatching() }
            // Test instances (--no-menu-bar) stay out of the menu bar next to the installed app. The preview's lantern has
            // a mark of its own (StatusLantern).
            if !args.contains("--no-menu-bar"), Look.akari || !AppCopy.isPreviewBundle {
                LaunchPhase.afterFirstFrame("launch.deferred.menubar") { [weak self] in self?.panel = Look.akari ? PopoverPanel(store: store) : MenuPanel(store: store) }
            }
            LaunchPhase.afterFirstFrame("launch.deferred.welcome") { Welcome.atLaunch() }
            LaunchPhase.afterFirstFrame("launch.deferred.permissions") {
                Permissions.atLaunch(force: args.contains("--show-fda-card"))
            }
            #if DEBUG
            EveryCommand.launched()
            #endif
            LaunchPhase.afterFirstFrame("launch.deferred.moved") {
                if args.contains("--open-at-login") { store.launchAtLogin = true }
                MoveFromMochi.afterLaunch()
                SelfPlacement.offerLater()
            }
            LaunchPhase.onSettled {
                BenchProbe.mark("launch.settled")
                // Nobody waits for these at launch: the logins, token totals, Activity's rollups (built
                // in the background, then kept current from file events; not for test instances).
                LaunchPhase.later(1.5) {
                    BenchProbe.mark("launch.later.fetch")
                    store.startFetching()
                    if ActivityIndex.runsHere { ActivityIndex.shared.start() }
                    if !args.contains("--debug-control") { SupportFolder.maintainSoon() }
                    AfterUpdate.start()
                    UpdateNotice.start()
                }
                LaunchPhase.later(3) { AccountDiscovery.endLaunchReuse() }
                // M6: replace an outdated, empty session helper; ask the helper how macOS sees it.
                if Ptyd.available {
                    LaunchPhase.later(4) {
                        TabRestore.adoptStrays()
                        DispatchQueue.global(qos: .utility).async { Ptyd.retireForeignHelpers() }
                        Ptyd.checkAfterLaunch { reply in
                            DispatchQueue.main.async { MainActor.assumeIsolated { Permissions.helperReported(fda: reply.fda) } }
                        }
                    }
                }
            }
        }
    }

    /// Dock icon or a second launch from Finder: show the terminal window with its tabs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { MainWindowController.shared.present() }
        return false
    }

    /// Quitting ends the sessions that run inside Mochi (spec 7.1), so ask while Claude is mid-turn in one.
    /// Sessions in the mochi-ptyd helper (M6) keep running and don't count. build.sh sends SIGTERM and
    /// doesn't come through here.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            // The preview's helper ends with it, so all of its sessions count.
            let wc = MainWindowController.existing
            let working = (AppCopy.current == .preview ? wc?.workingCount : wc?.workingInProcessCount) ?? 0
            guard working > 0 else { return .terminateNow }
            let alert = NSAlert()
            alert.messageText = working == 1 ? "Claude is working in 1 session" : "Claude is working in \(working) sessions"
            alert.informativeText = "Quitting \(AppName.shown) ends the sessions running inside it."
            alert.addButton(withTitle: "Quit Anyway")
            alert.addButton(withTitle: "Cancel")
            return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
        }
    }

    // Shell menu items still work when another Mochi window (the access card) is key.
    @objc func newSession(_ sender: Any?) { MainActor.assumeIsolated { MainWindowController.shared.showLauncher() } }
    @objc func newShellTab(_ sender: Any?) { MainActor.assumeIsolated { MainWindowController.shared.startShell() } }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            MainWindowController.existing?.finishClosing()
            TabRestore.finish()   // the last 0.3 s may still be unsaved
        }
        // Never leave the Mac unable to sleep once Mochi is gone.
        MainActor.assumeIsolated { store?.awake.shutDown() }
    }
}

/// Renders the popover with live data to a PNG, for design review without clicking around.
enum Preview {
    @MainActor static func render(to path: String, dark: Bool) {
        Glass.enabled = false
        let store = Store()
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline && (store.tokens.isEmpty || store.usage.count < store.accounts.count) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        if let first = store.accounts.first { store.toggleExpanded(first) }
        let view = PopoverView(onSize: { _ in }).environmentObject(store)
            .modifier(ThemeRoot())
            .environment(\.colorScheme, dark ? .dark : .light)
            .background(LinearGradient(colors: dark ? [Color(hex: 0x1F2A3A), Color(hex: 0x2A1F2E)] : [Color(hex: 0xC9DDF0), Color(hex: 0xF3DDD2)],   // design-lint:allow popover look, icon render only
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
        IconRenderer.write(view, scale: 2, to: path)
    }
}
