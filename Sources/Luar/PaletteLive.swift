#if DEBUG
import AppKit

/// ⌘K in the app's own window, far off screen, over two plain shells in a made-up folder. It never starts Claude.
/// `MOCHI_LOOK=akari MOCHI_SUPPORT_DIR=<scratch> .build/debug/Luar --term-selftest palette-live --debug-control`
@MainActor enum PaletteLive {
    static func run(_ check: (String, Bool, [String: Any]) -> Void) async -> Bool {
        guard Look.akari, MainWindowController.isTestInstance, !AppCopy.isInstalled else { check("needs MOCHI_LOOK=akari and --debug-control", false, [:]); return false }
        func wait(_ s: Double, _ done: () -> Bool = { false }) async {
            let end = Date().addingTimeInterval(s)
            while !done(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        var ok = true
        func say(_ what: String, _ good: Bool, _ more: [String: Any] = [:]) { ok = ok && good; check(what, good, more) }
        let base = TurnChanges.normalize(NSTemporaryDirectory() + "akari-palette-\(getpid())"), fm = FileManager.default
        defer { try? fm.removeItem(atPath: base) }
        for n in ["harbor", "ledger"] { try? fm.createDirectory(atPath: base + "/" + n, withIntermediateDirectories: true) }
        _ = Git.run(["init", "-q", "-b", "main"], in: base + "/harbor", timeout: 10)
        MOverlayPaint.forceDraw = false
        let clip = NSPasteboard(name: NSPasteboard.Name("akari-palette-live"))
        PaletteView.pasteboard = clip
        defer { clip.releaseGlobally() }
        let wc = MainWindowController.shared
        guard let w = wc.window as? MochiWindow else { return false }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -9000, y: -9000, width: 1440, height: 900), display: false)
        wc.isOpen = true
        w.orderFrontRegardless()
        await wait(0.5)
        let a = wc.openTab(Launch(kind: .shell, cwd: base + "/harbor", configDir: nil), account: nil), b = wc.openTab(Launch(kind: .shell, cwd: base + "/ledger", configDir: nil), account: nil)
        wc.select(a)
        await wait(10) { (wc.tabs.tab(b)?.core as? SwiftTermCore)?.shellPid ?? 0 > 0 }
        await wait(1.5)
        (wc.tabs.tab(a)?.core as? SwiftTermCore)?.focus()
        let terminal = w.firstResponder
        say("palette-terminal-has-the-keyboard", terminal is MochiTerminalView)
        wc.prewarmLauncher()
        wc.parkLauncher()
        await wait(4) { PaletteWarm.isDone }

        var times: [Double] = []
        for _ in 0..<6 {
            let t = CACurrentMediaTime()
            wc.showLauncher()
            w.contentView?.layoutSubtreeIfNeeded()
            w.displayIfNeeded()
            CATransaction.flush()
            times.append((CACurrentMediaTime() - t) * 1000)
            await wait(0.2)
            wc.launcher?.palette?.handle(#selector(NSResponder.cancelOperation(_:)))
            await wait(0.1)
        }
        say("palette-opens", times.dropFirst().allSatisfy { $0 < 50 }, ["ms": times.map { ($0 * 10).rounded() / 10 }])
        say("palette-parked-between", wc.launcher == nil && wc.launcherSheet?.sheet.isHidden == true && w.firstResponder === terminal && wc.launcherSheet?.box.superview != nil)

        func open(_ q: String = "") async -> PaletteView? {
            wc.showLauncher()
            await wait(0.15)
            if !q.isEmpty { wc.launcher?.type(q) }
            await wait(0.15)
            return wc.launcher?.palette
        }
        let enter = #selector(NSResponder.insertNewline(_:)), down = #selector(NSResponder.moveDown(_:))
        guard let v = await open() else { say("palette-there", false); return false }
        say("palette-has-the-caret", (w.firstResponder as? NSTextView)?.delegate === v.field.field)
        let heads = v.page.items.compactMap { i -> String? in if case .header(let t, _) = i { return t }; return nil }
        say("palette-groups", heads.contains("Projects") && heads.contains("Commands"), ["got": heads.joined(separator: ", ")])
        say("palette-every-command-can-be-used", v.page.items.compactMap(\.entry).filter { if case .command = $0.kind { return $0.dimmed }; return false }.isEmpty)
        wc.launcher?.type("ledger")
        await wait(0.2)
        say("palette-finds-the-project", v.page.selectedEntry?.key == "p:" + base + "/ledger", ["got": v.page.selectedKey ?? "none"])
        let shell = v.page.items.firstIndex { if case .session(let s)? = $0.entry?.kind { return s.face.id == b }; return false }
        say("palette-finds-the-shell", shell != nil)
        if let shell {
            v.page.select(shell)
            v.activate()
            await wait(0.4)
            say("palette-goes-to-the-shell", wc.tabs.selectedID == b && wc.launcher == nil && !wc.hasOverlay && w.firstResponder is MochiTerminalView, ["keyboard": String(describing: w.firstResponder)])
        }
        // A command acts, and ⌘K is gone
        let was = wc.sidebarOpen
        if let v = await open(was ? "hide sidebar" : "show sidebar") {
            say("palette-finds-a-command", v.page.selectedEntry?.key == "c:sidebar", ["got": v.page.selectedKey ?? "none"])
            v.handle(enter)
            await wait(0.6)
            say("palette-runs-it", wc.sidebarOpen != was && wc.launcher == nil && w.firstResponder is MochiTerminalView)
        }
        // Another sheet takes its place
        if let v = await open("usage") {
            v.handle(enter)
            await wait(0.5)
            say("palette-into-usage", wc.sheetID == "usage" && wc.launcher == nil, ["sheet": wc.sheetID ?? "none"])
            wc.dismissSheet()
            await wait(0.4)
        }
        // Step two, looked at and left; closed with it up, the next one is the first card
        if let v = await open("harbor") {
            _ = v.shortcut(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
            await wait(0.5)
            say("palette-step-two", v.step?.what.project == base + "/harbor" && MSheet.current?.hasSecondCard == true, ["project": v.step?.what.project ?? "none"])
            say("palette-step-two-has-the-caret", (w.firstResponder as? NSTextView)?.delegate === v.step?.field.field)
            v.step?.setTree(true)
            say("palette-worktree", v.step?.what.worktree == true && v.step?.branchName.hasPrefix(GitWorktree.prefix) == true, ["branch": v.step?.branchName ?? ""])
            wc.dismissSheet()
            await wait(0.4)
            say("palette-closed", wc.launcher == nil && !wc.hasOverlay && !v.isUp && w.firstResponder is MochiTerminalView, ["up": v.isUp])
        }
        if let v = await open() {
            say("palette-starts-over", v.step == nil && MSheet.current?.hasSecondCard == false && v.isQueryEmpty && (w.firstResponder as? NSTextView)?.delegate === v.field.field)
            // ⌘K again closes it
            wc.showLauncher()
            await wait(0.3)
            say("palette-again-closes", wc.launcher == nil)
        }
        // A project's page, past sessions, straight into step two
        wc.showLauncher(resume: base + "/harbor")
        await wait(0.6)
        say("palette-past-sessions", wc.launcher?.palette?.page.scope == .past(base + "/harbor") && wc.launcher?.palette?.page.nothing?.title == "No past sessions yet", ["says": wc.launcher?.palette?.page.nothing?.title ?? "nothing"])
        wc.launcher?.palette?.handle(#selector(NSResponder.cancelOperation(_:)))
        await wait(0.3)
        say("palette-past-sessions-close", wc.launcher == nil)
        wc.showLauncher(project: base + "/ledger")
        await wait(0.5)
        say("palette-asked-for-a-project", wc.launcher?.palette?.step?.what.project == base + "/ledger")
        wc.dismissSheet()
        await wait(0.3)
        if let v = await open("ledger") {
            v.handle(enter)
            await wait(0.6)
            say("palette-opens-the-project", wc.launcher == nil && (wc.sheetID == nil || wc.sheetID?.hasPrefix("project:") == true), ["sheet": wc.sheetID ?? "none"])
            wc.dismissSheet()
        }
        // The real sources, with whatever there is on this Mac: how long the rows take
        if let v = await open() {
            v.handle(down)
            var ms: [Double] = []
            for q in ["s", "se", "ses", "sess", "sessi", "p", "pr", "pro", "a", "th", "the"] {
                let t = CACurrentMediaTime()
                v.field.stringValue = q
                v.field.onChange?(q)
                w.displayIfNeeded()
                CATransaction.flush()
                ms.append((CACurrentMediaTime() - t) * 1000)
                await wait(0.05)
            }
            say("palette-letters-in-the-window", ms.max()! < 1000.0 / 60, ["ms": ms.map { ($0 * 10).rounded() / 10 }])
            wc.dismissSheet()
        }
        await wait(0.3)
        for t in wc.tabs.tabs { t.core.terminate() }
        await wait(0.3)
        return ok
    }
}
#endif
