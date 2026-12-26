// Compiled out of the shipped build (LUAR_LEAN, set by the release build; V15 footprint): a lean binary
// answers `--term-selftest` with an error instead of starting as a normal Luar.
#if LUAR_LEAN
import Foundation

enum TerminalSelfTest {
    static func run(_ args: [String]) -> Bool {
        guard args.contains("--term-selftest") else { return false }
        print("--term-selftest isn't in this build (LUAR_LEAN): run it from a dev build")
        exit(2)
    }
}
#else
import AppKit
import SwiftTerm

/// Hidden headless checks for the terminal core, run in a GUI session:
///
///     .build/debug/Luar --term-selftest shell
///     .build/debug/Luar --term-selftest claude [--config-dir <dir>]
///     .build/debug/Luar --term-selftest detach
///     .build/debug/Luar --term-selftest blocks        (shell integration + command block overlay)
///     .build/debug/Luar --term-selftest blocks-exec   (the Claude-tab wrapper, with `echo ok` for claude)
///     .build/debug/Luar --term-selftest links         (R2 link detection + Cmd-click routing, R5 paste/drop)
///     .build/debug/Luar --term-selftest links-claude  (R5 against real Claude: ⌘V image → Ctrl+V, image drop;
///                                                       borrows the clipboard for ~5 s and restores it; no prompt sent)
///     .build/debug/Luar --term-selftest images        (spec 9c.4 I2: kitty t=f files, tall pictures, resize;
///                                                       no shell, test pictures in $TMPDIR)
///     .build/debug/Luar --term-selftest widths        (V17 headless: SwiftTerm's cell widths vs Claude Code's,
///                                                       TerminalWidthCheck.swift; no window)
///     .build/debug/Luar --term-selftest turns         (Diff › This turn: the folder's copies, whose change is whose,
///                                                       undo and put back, in throwaway folders; TurnSelfTest.swift; no window)
///     .build/debug/Luar --term-selftest spine         (what the new screens know: faces, feed, forecast, order, what ran,
///                                                       servers; made-up data in $TMPDIR; no window)
///     .build/debug/Luar --term-selftest repowatch [--dir <folder>]  (Git.swift RepoWatcher: created and deleted
///                                                       files in a throwaway repo in $TMPDIR, and in <folder> if given)
///     .build/debug/Luar --term-selftest guards        (what closing a tab would stop, ⌘Z, the trust question,
///                                                       notifications for panes on screen, undo's folders, counts)
///     .build/debug/Luar --term-selftest closing       (what closing a shell would stop, around a stand-in for Claude that
///                                                       comes and goes; closing-no-hooks: with shell integration off)
///     .build/debug/Luar --term-selftest commands      (part of guards: every command and key, both menu bars, and what a
///                                                       test copy refuses; CommandChecks.swift. LUAR_LOOK=paper for ⌘Z
///                                                       under the new menu bar)
///     .build/debug/Luar --term-selftest commands-live --debug-control   (the commands in a real window, far off screen,
///                                                       with shells and a stand-in for Claude in $TMPDIR)
///
/// `--metal` runs any mode on SwiftTerm's Metal renderer (checks still apply; PNGs come out blank
/// because cacheDisplay cannot read the Metal layer).
///
/// Each opens one window without taking focus (orderFrontRegardless), prints every delegate callback
/// and check as JSON lines on stdout, saves PNGs to docs/screens/m1-core-*.png and exits 0 (pass) or
/// 1 (fail). The claude mode spends one tiny Haiku prompt on the chosen account.
enum TerminalSelfTest {
    static func run(_ args: [String]) -> Bool {
        guard let i = args.firstIndex(of: "--term-selftest") else { return false }
        let mode = i + 1 < args.count ? args[i + 1] : "shell"
        let configDir = args.firstIndex(of: "--config-dir").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        setvbuf(stdout, nil, _IOLBF, 0)
        // V17: headless cell-width check against Claude Code's measurement (no window, no app).
        if mode == "widths" { exit(TerminalWidthCheck.run(args) ? 0 : 1) }
        if mode == "turns" { exit(TurnSelfTest.run() ? 0 : 1) }
        if mode == "spine" { MainActor.assumeIsolated { exit(DataSpineSelfTest.run() ? 0 : 1) } }
        if mode == "spine-measure" { MainActor.assumeIsolated { exit(DataSpineSelfTest.measure(i + 2 < args.count ? args[i + 2] : nil) ? 0 : 1) } }
        // Vendored patch metal-shared-renderer: moved rows and shared glyphs draw what a new renderer draws
        // (no window). `metalrows <file>.png` also saves a frame.
        if mode == "metalrows" {
            MainActor.assumeIsolated {
                _ = NSApplication.shared
                let png = i + 2 < args.count ? args[i + 2] : nil
                let r = TerminalView.compareReusedMetalRows(saveLast: png)
                print("metalrows: \(r.differingPixels) of \(r.totalPixels) pixels differ, \(r.nonUniformPixels) drawn\(r.unavailableReason.map { ", unavailable: " + $0 } ?? "")")
                // Frame by frame: all rows first; then a scroll builds the new row, a rewritten screen nothing it showed before.
                print("metalrows: rows built per frame \(r.rowsBuilt)")
                let wrong = TerminalView.checkMetalSurfaceHandover()
                print("metalrows: surface handover \(wrong.isEmpty ? "ok" : wrong.joined(separator: "; "))")
                exit(r.matches && wrong.isEmpty ? 0 : 1)
            }
        }
        if args.contains("--metal") { SwiftTermCore.useMetal = true }
        // images: a 2 s off-screen grace instead of 10 s, so the memory checks stay short. Read once,
        // when SwiftTermCore.kittyGraphics is first used, which is after this.
        if mode == "images", ProcessInfo.processInfo.environment["LUAR_KITTY_GRACE"] == nil { setenv("LUAR_KITTY_GRACE", "2", 1) }
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let harness = SelfTestHarness(mode: mode, configDir: configDir)
            SelfTestHarness.current = harness
            Task { @MainActor in
                let ok = await harness.runMode()
                await harness.finish(ok)
            }
            app.run()
        }
        return true
    }
}

private final class DrawCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

/// The test window never takes the person's focus; `actsKey` lets key equivalents reach its views as if it had.
private final class SelfTestWindow: NSWindow {
    var actsKey = false
    /// LUAR_TEST_ASIDE=1: off the screen, for whoever tests on a Mac somebody works at.
    static let aside = ProcessInfo.processInfo.environment["LUAR_TEST_ASIDE"] != nil
    override var isKeyWindow: Bool { actsKey || super.isKeyWindow }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { Self.aside ? frameRect : super.constrainFrameRect(frameRect, to: screen) }
}

@MainActor
private final class SelfTestHarness: TerminalCoreDelegate {
    static var current: SelfTestHarness?

    let mode: String
    let configDir: String?
    let start = Date()
    var window: NSWindow?
    var core: SwiftTermCore?
    var notifications: [TerminalNotification] = []
    var statuses: [ClaudeStatus] = []
    var rootHistory: [String] = []
    var titles: [String] = []
    var exitCode: Int32??          // nil = not exited; .some(nil) = signalled
    var checks: [String: Bool] = [:]

    init(mode: String, configDir: String?) {
        self.mode = mode
        self.configDir = configDir
    }

    // MARK: Output

    func log(_ kind: String, _ fields: [String: Any] = [:]) {
        var o = fields
        o["t"] = (Date().timeIntervalSince(start) * 1000).rounded() / 1000
        o["ev"] = kind
        if let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) {
            print(String(decoding: d, as: UTF8.self))
        }
    }

    func check(_ name: String, _ ok: Bool, _ extra: [String: Any] = [:]) {
        checks[name] = ok
        var f = extra
        f["name"] = name
        f["pass"] = ok
        log("check", f)
    }

    // MARK: Delegate

    func terminal(_ core: TerminalCore, titleChanged title: String) {
        titles.append(title)
        log("title", ["title": title])
    }
    func terminal(_ core: TerminalCore, directoryChanged path: String) {
        cwds.append(path)
        log("cwd", ["path": path])
    }
    func terminal(_ core: TerminalCore, statusChanged status: ClaudeStatus) {
        statuses.append(status)
        let root = status.root?.state.rawValue ?? "none"
        if rootHistory.last != root { rootHistory.append(root) }
        log("status", ["root": root,
                       "records": status.records.map { ["id": $0.id, "state": $0.state.rawValue,
                                                        "title": $0.title ?? "", "message": $0.message ?? ""] }])
    }
    func terminal(_ core: TerminalCore, notification: TerminalNotification) {
        notifications.append(notification)
        log("notification", ["source": notification.source.rawValue,
                             "title": notification.title ?? NSNull(), "body": notification.body ?? NSNull()])
    }
    func terminal(_ core: TerminalCore, exited code: Int32?) {
        exitCode = .some(code)
        log("exited", ["code": code.map { Int($0) } ?? NSNull()])
    }
    var cwds: [String] = []
    var opens: [OpenTarget] = []
    func terminal(_ core: TerminalCore, open target: OpenTarget) {
        opens.append(target)
        switch target {
        case .web(let u): log("open", ["web": u.absoluteString])
        case .file(let u, let line): log("open", ["file": u.path, "line": line ?? NSNull()])
        }
    }
    var blockEvents = 0
    func terminal(_ core: TerminalCore, blocksChanged blocks: [CommandBlock]) {
        blockEvents += 1
        if let b = blocks.last {
            log("blocks", ["count": blocks.count, "last": ["id": b.id, "cmd": b.command, "prompt": b.promptRow,
                                                          "out": b.outputStartRow, "end": b.endRow ?? NSNull(),
                                                          "exit": b.exitCode.map { Int($0) } ?? NSNull()]])
        } else {
            log("blocks", ["count": 0])
        }
    }

    // MARK: Helpers

    func sleep(_ s: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(s * 1e9))
    }

    @discardableResult
    func waitUntil(_ timeout: Double, _ cond: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if cond() { return true }
            await sleep(0.1)
        }
        return cond()
    }

    /// The shell's pid once the off-main spawn has produced it (`start` returns before the fork, so
    /// `shellPid` is 0 right after it; in luar-ptyd the pid arrives with the helper's spawn reply).
    func spawnedPid(_ core: SwiftTermCore) async -> pid_t {
        await waitUntil(10) { !core.spawning && core.shellPid > 0 }
        return core.shellPid
    }

    func lines(_ core: SwiftTermCore) -> [String] {
        core.visibleText().split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// Waits for the shell's first prompt: some text, unchanged for 0.8 s.
    func waitForQuietScreen(_ core: SwiftTermCore, timeout: Double = 20) async -> Bool {
        var last = ""
        var stableSince = Date()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let now = core.visibleText()
            if now != last { last = now; stableSince = Date() }
            if !now.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               Date().timeIntervalSince(stableSince) > 0.8 { return true }
            await sleep(0.1)
        }
        return false
    }

    /// Types text a character at a time (no paste heuristics in the program).
    func type(_ core: SwiftTermCore, _ text: String) async {
        for ch in text {
            core.send(String(ch))
            await sleep(0.02)
        }
    }

    static var screensDir: String {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let dir = ProcessInfo.processInfo.environment["LUAR_SCREENS_DIR"]
            ?? repo.appendingPathComponent("docs/screens").path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    func makeCore() -> SwiftTermCore {
        let core = SwiftTermCore(theme: Self.theme)
        core.delegate = self
        let rect = NSRect(x: SelfTestWindow.aside ? -6000 : 160, y: SelfTestWindow.aside ? -4000 : 160, width: 1000, height: 640)
        let w = SelfTestWindow(contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                               backing: .buffered, defer: false)
        w.actsKey = mode == "guards" || mode == "commands"
        w.title = "Luar terminal self-test (\(mode))"
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces]
        w.backgroundColor = Self.theme.background
        let content = NSView(frame: NSRect(origin: .zero, size: rect.size))
        w.contentView = content
        core.view.frame = content.bounds
        core.view.autoresizingMask = [.width, .height]
        content.addSubview(core.view)
        core.setAttached(true)
        w.orderFrontRegardless()   // never activate: don't steal the user's focus
        core.focus()
        window = w
        self.core = core
        return core
    }

    /// PNG of the terminal as it is now. SwiftTerm pauses frames while the window is occluded and
    /// cacheDisplay paints the last frame, so lift the pause briefly, let a frame land, then capture.
    @discardableResult
    func snapshot(_ core: SwiftTermCore, _ name: String) async -> String? {
        let term = core.terminalView
        let prev = term.suspendsRenderingWhenNotVisible
        term.suspendsRenderingWhenNotVisible = false
        term.requestRedraw()
        term.needsDisplay = true
        await sleep(0.5)
        term.displayIfNeeded()
        defer { term.suspendsRenderingWhenNotVisible = prev }
        let rect = term.bounds
        guard rect.width > 0, let rep = term.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        term.cacheDisplay(in: rect, to: rep)
        // The background lives on SwiftTerm's layer, which cacheDisplay skips: composite onto it.
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        let full = NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh)
        term.nativeBackgroundColor.setFill()
        full.fill()
        rep.draw(in: full, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        let path = Self.screensDir + "/m1-core-\(name).png"
        guard let png = out.representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: path))) != nil else { return nil }
        log("png", ["path": path, "px": "\(rep.pixelsWide)x\(rep.pixelsHigh)"])
        return path
    }

    func caretAnimating(_ core: SwiftTermCore) -> Bool {
        core.terminalView.subviews
            .filter { String(describing: Swift.type(of: $0)).contains("Caret") }
            .contains { !($0.layer?.animationKeys() ?? []).isEmpty }
    }

    func terminateAndWait(_ core: SwiftTermCore) async -> Bool {
        guard exitCode == nil else { return true }
        core.terminate()
        let ok = await waitUntil(8) { self.exitCode != nil }
        check("terminated", ok, ["exit": exitCode.map { $0.map { Int($0) } ?? -1 } ?? NSNull()])
        return ok
    }

    func finish(_ ok: Bool) async {
        if let core, exitCode == nil, core.shellPid > 0 { _ = await terminateAndWait(core) }
        let failed = checks.filter { !$0.value }.map(\.key).sorted()
        log("result", ["mode": mode, "pass": ok && failed.isEmpty, "failed": failed])
        exit(ok && failed.isEmpty ? 0 : 1)
    }

    // MARK: Modes

    func runMode() async -> Bool {
        // Watchdog: never hang, never leave children behind.
        let limit: Double = mode == "claude" ? 300 : ["links-claude", "blocks"].contains(mode) ? 150 : 90
        Task { @MainActor in
            await self.sleep(limit)
            self.log("timeout", ["seconds": limit])
            self.checks["timeout"] = false
            await self.finish(false)
        }
        switch mode {
        case "shell": return await runShell()
        case "claude": return await runClaude()
        case "detach": return await runDetach()
        case "blocks": return await runBlocks()
        case "blocks-exec": return await runBlocksExec()
        case "links": return await runLinks()
        case "links-claude": return await runLinksClaude()
        case "images": return await runImages()
        case "repowatch": return await runRepoWatch()
        case "guards": return await runGuards()
        case "closing", "closing-no-hooks":
            let hooks = mode == "closing"
            if !hooks { await checkForegroundCommand(hooks: false) }   // with them it is part of guards
            await checkClosing(hooks: hooks)
            return true
        case "commands": return await runCommands()
        case "commands-live": return await CommandChecks.runLive { check($0, $1, $2) }
        #if DEBUG
        case "overlays-live": return await OverlayLive.run { check($0, $1, $2) }
        case "palette-live": return await PaletteLive.run { check($0, $1, $2) }
        #endif
        default:
            log("error", ["message": "unknown mode \(mode); use shell, claude or detach"])
            return false
        }
    }

    // MARK: Guards

    func runGuards() async -> Bool {
        checkCounts()
        checkAttention()
        checkTrustScreens()
        checkUndoFolders()
        await checkDeclinedPrompt()
        checkMarkedWords()
        await checkForegroundCommand(hooks: true)
        await checkUndoKeys()
        await InterfaceChecks.run { check($0, $1) }
        await CommandChecks.run { check($0, $1, $2) }
        return true
    }

    /// The list of commands and its menus, what a test copy may not do, and ⌘Z in the terminal.
    func runCommands() async -> Bool {
        await CommandChecks.run { check($0, $1, $2) }
        await checkForegroundCommand(hooks: true)
        await checkUndoKeys()
        return true
    }

    private func checkCounts() {
        let all = [0, 999, 1000, 4_200, 99_960, 999_950, 1_000_000, 266_400_000, 1_000_000_000, 1_004_000_000, 12_340_000_000]
        check("counts-one-format", all.allSatisfy { Fmt.compact($0) == ActivityFmt.tokens($0) && Fmt.compact($0) == InspectorModel.formatTokens($0) })
        let got = all.map(Fmt.compact)
        check("counts", got == ["0", "999", "1.0K", "4.2K", "100K", "1.0M", "1.0M", "266M", "1.0B", "1.0B", "12.3B"], ["got": got])
    }

    private func checkAttention() {
        let a = UUID(), b = UUID(), now = Date()
        func d(_ tab: UUID, focused: UUID?, onScreen: Bool) -> AttentionPolicy.Decision {
            AttentionPolicy.decide(tab: tab, focusedTab: focused, onScreen: onScreen, lastPosted: nil, now: now, isClaude: true, reason: .finished, hasText: false)
        }
        check("attention-focused-skips", d(a, focused: a, onScreen: true) == .skip)
        check("attention-other-pane-skips", d(b, focused: a, onScreen: true) == .skip)
        check("attention-hidden-tab-posts", d(b, focused: a, onScreen: false) == .post)
        check("attention-luar-behind-posts", d(a, focused: nil, onScreen: false) == .post)
    }

    private func checkTrustScreens() {
        let rule = String(repeating: "─", count: 60)
        let old = ["╭" + rule + "╮", "│ Do you trust the files in this folder?   │", "│ /tmp/new    │", "│ ❯ 1. Yes, proceed   │", "│   2. No, exit  │", "╰" + rule + "╯"]
        let new = [rule, " Accessing workspace:", " /tmp/new", " Quick safety check: is this a project you created or", " one you trust?", "",
                   " ❯ 1. Yes, I trust this folder", "   2. No, exit", " Enter to confirm · Esc to cancel"]
        var no = new; no[6] = "   1. Yes, I trust this folder"; no[7] = " ❯ 2. No, exit"
        check("trust-old-wording", ClaudeScreen.asksTrust(old))
        check("trust-new-wording", ClaudeScreen.asksTrust(new))
        check("trust-on-no", ClaudeScreen.asksTrust(no))
        check("trust-not-permission", !ClaudeScreen.asksTrust(["Bash command", "  rm -r build", "Do you want to proceed?", "❯ 1. Yes", "  2. No"]))
        check("trust-not-prose", !ClaudeScreen.asksTrust(["● Do you trust the files in this folder? is what Claude asks.", rule, "❯ ", rule]))
        let prompt = ClaudeScreen(lines: new + [rule, "❯", rule], cursor: (2, new.count + 1), promptRow: new.count + 1, typed: "")
        check("trust-gone-at-prompt", prompt.atEmptyPrompt && !prompt.asksTrust)
    }

    /// What is selected, and what find has found, can be read on both grounds.
    private func checkMarkedWords() {
        for dark in [true, false] {
            let theme = DT.terminalTheme(dark: dark), core = SwiftTermCore(theme: theme), t = core.terminalView
            core.apply(theme)
            /// The WCAG ratio between the letters and what they stand on.
            func ratio() -> Double {
                func light(_ c: NSColor) -> Double {
                    let c = c.usingColorSpace(.sRGB)!, f = { (v: CGFloat) -> Double in v <= 0.03928 ? Double(v) / 12.92 : pow((Double(v) + 0.055) / 1.055, 2.4) }
                    return 0.2126 * f(c.redComponent) + 0.7152 * f(c.greenComponent) + 0.0722 * f(c.blueComponent)
                }
                let wash = t.selectedTextBackgroundColor.usingColorSpace(.sRGB)!, under = theme.background.blended(withFraction: wash.alphaComponent, of: wash) ?? wash
                let a = light(t.selectedTextForegroundColor), b = light(under)
                return (max(a, b) + 0.05) / (min(a, b) + 0.05)
            }
            let chosen = ratio(), wash = t.selectedTextBackgroundColor
            core.findIsOpen = true
            let found = ratio(), lit = t.selectedTextBackgroundColor
            core.findIsOpen = false
            check("marked-words-\(dark ? "dark" : "light")", chosen >= 4.5 && found >= 7 && lit != wash && t.selectedTextBackgroundColor == wash, ["selected": chosen, "found": found])
        }
    }

    /// A first prompt queued for a new folder waits at the trust question (no polling) and lands on the clipboard
    /// (a private one here) when the answer is no. `read` stands in for Claude.
    private func checkDeclinedPrompt() async {
        let dir = GitWorktree.clean(NSTemporaryDirectory()) + "/luar-trust-\(getpid())"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let pb = NSPasteboard(name: NSPasteboard.Name("luar.selftest.trust.\(getpid())"))
        FirstPrompt.pasteboard = pb
        PtyHost.claudeCommandOverride = "print 'Quick safety check: is this a project you created or one you trust?'; print ' ❯ 2. No, exit'; read -k1"
        defer {
            FirstPrompt.pasteboard = .general
            PtyHost.claudeCommandOverride = nil
            pb.releaseGlobally()
            try? FileManager.default.removeItem(atPath: dir)
        }
        let tabs = TabsModel()
        FirstPrompt.queue("Set up a small web app", label: "Your prompt", for: dir)
        let tab = tabs.open(Launch(kind: .claude(resume: nil), cwd: dir, configDir: nil), account: nil, theme: Self.theme)
        check("prompt-waits-at-trust", await waitUntil(15) { FirstPrompt.isParked(tab.id) })
        await sleep(1)
        check("prompt-still-waiting", FirstPrompt.isParked(tab.id) && tab.watchesStart)
        tab.core.send("x")
        check("prompt-declined-to-clipboard", await waitUntil(15) { pb.string(forType: .string) == "Set up a small web app" })
        check("prompt-watch-over", !tab.watchesStart && !FirstPrompt.isParked(tab.id))
        tabs.close(tab.id)
        // Claude left before there was a conversation: the session has ended, it isn't "starting" for ever, and it can be started again.
        let store = SessionStore(accounts: [Account(index: 2, name: "test", dir: URL(fileURLWithPath: dir + "/.none"), isPrimary: false)])
        let model = TabsModel()
        model.sessions = store
        let t = model.open(Launch(kind: .claude(resume: nil), cwd: dir, configDir: nil), account: store.accounts.first, theme: Self.theme)
        func line() -> String { t.live.map { let f = SessionFace.make($0); return "\(f.line), ended \(f.ended)" } ?? "no session" }
        check("left-asks-first", await waitUntil(15) { t.live?.asksTrust == true }, ["now": line()])
        t.core.send("x")
        check("left-before-it-began-is-ended", await waitUntil(8) { t.state == .exited && t.notice == .left } && line() == "Ended, ended true", ["now": line(), "notice": "\(String(describing: t.notice))"])
        await sleep(1)
        check("left-can-start-again", model.startAgain(t.id) && t.notice == nil, ["now": line()])
        check("left-asks-again", await waitUntil(15) { t.live?.asksTrust == true }, ["now": line()])
        t.core.send("x")
        check("left-again-is-ended-again", await waitUntil(8) { t.notice == .left }, ["now": line()])
        model.close(t.id)
        await sleep(0.3)
    }

    /// TurnChanges.undo removes the empty folders a turn's own writes made, and no other.
    private func checkUndoFolders() {
        let fm = FileManager.default
        let base = TurnChanges.normalize(NSTemporaryDirectory() + "luar-undo-\(getpid())")
        defer { try? fm.removeItem(atPath: base) }
        try? fm.createDirectory(atPath: base + "/old", withIntermediateDirectories: true)
        Thread.sleep(forTimeInterval: 0.05)
        let turnStart = Date()
        Thread.sleep(forTimeInterval: 0.05)
        /// What Claude Code's Write does: missing parents, backup entry, file. `call` false: no record of the call.
        func write(_ rel: String, record: Bool = true) -> TurnChanges.Entry {
            let path = base + "/" + rel, from = Date()
            try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let backup = Date()
            fm.createFile(atPath: path, contents: Data("x".utf8))
            return TurnChanges.Entry(path: path, backup: nil, backedUpAt: backup, call: record ? DateInterval(start: from, end: Date()) : nil)
        }
        func isDir(_ rel: String) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: base + "/" + rel, isDirectory: &d) && d.boolValue }
        // Files the test makes are deleted here rather than sent to the person's Trash: undo skips a created file that is gone.
        func undo(_ e: [TurnChanges.Entry]) -> TurnChanges.UndoResult {
            for x in e { unlink(x.path) }
            return TurnChanges.undo(e, turnStart: turnStart)
        }
        var r = undo([write("new/deep/a.txt"), write("new/b.txt")])
        check("undo-removes-made-folders", !isDir("new") && r.foldersRemoved == 2 && r.foldersLeft.isEmpty, ["removed": r.foldersRemoved, "left": r.foldersLeft])
        r = undo([write("old/c.txt")])
        check("undo-keeps-older-folder", isDir("old") && r.foldersRemoved == 0 && r.foldersLeft.isEmpty)
        let kept = write("mixed/d.txt")
        fm.createFile(atPath: base + "/mixed/users.txt", contents: Data("mine".utf8))
        r = undo([kept])
        check("undo-keeps-folder-with-files", fm.fileExists(atPath: base + "/mixed/users.txt") && r.foldersRemoved == 0 && r.foldersLeft.isEmpty)
        r = undo([write("unknown/e.txt", record: false)])
        check("undo-keeps-unproven-folder", isDir("unknown") && r.foldersRemoved == 0 && r.foldersLeft == ["unknown"], ["left": r.foldersLeft])
        // Made by hand (or by a shell command) earlier in the turn, then Claude wrote into it.
        try? fm.createDirectory(atPath: base + "/byhand", withIntermediateDirectories: true)
        Thread.sleep(forTimeInterval: 0.1)
        r = undo([write("byhand/f.txt")])
        check("undo-keeps-folder-made-before-the-write", isDir("byhand") && r.foldersRemoved == 0 && r.foldersLeft == ["byhand"], ["left": r.foldersLeft])

        // The same evidence read from a transcript.
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let t0 = Date(), from = Date()
        let file = base + "/fromlog/g.txt"
        Thread.sleep(forTimeInterval: 0.01)
        try? fm.createDirectory(atPath: base + "/fromlog", withIntermediateDirectories: true)
        let backup = iso.string(from: Date())
        fm.createFile(atPath: file, contents: Data("x".utf8))
        Thread.sleep(forTimeInterval: 0.01)
        let done = iso.string(from: Date())
        let lines: [[String: Any]] = [
            ["type": "file-history-snapshot", "messageId": "p1", "snapshot": ["timestamp": iso.string(from: t0), "trackedFileBackups": [String: Any]()]],
            ["type": "assistant", "cwd": base, "timestamp": iso.string(from: from),
             "message": ["content": [["type": "tool_use", "id": "w1", "name": "Write", "input": ["file_path": file]]]]],
            ["type": "file-history-delta", "snapshotMessageId": "p1", "trackingPath": "fromlog/g.txt", "timestamp": backup,
             "backup": ["backupFileName": NSNull(), "version": 1, "backupTime": backup, "realParentDir": base + "/fromlog"]],
            ["type": "user", "timestamp": done, "message": ["content": [["type": "tool_result", "tool_use_id": "w1", "content": "ok"]]]],
            ["type": "system", "subtype": "turn_duration", "timestamp": done],
        ]
        let log = base + "/session.jsonl"
        let text = lines.compactMap { try? JSONSerialization.data(withJSONObject: $0) }.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n"
        try? text.write(toFile: log, atomically: true, encoding: .utf8)
        let turn = TurnChanges.lastTurn(transcript: log, configDirs: [base])
        check("undo-reads-the-call", turn?.entries.count == 1 && turn?.entries.first?.call != nil && turn?.entries.first?.backedUpAt != nil)
        unlink(file)
        r = TurnChanges.undo(turn?.entries ?? [], turnStart: turn?.startedAt)
        check("undo-from-transcript", !isDir("fromlog") && r.foldersRemoved == 1, ["removed": r.foldersRemoved, "left": r.foldersLeft])
    }

    /// A shell for the checks below, with Luar's hooks or as it is when they are switched off (or were lost: `exec bash`).
    private func startShell(hooks: Bool, _ launch: Launch) async -> SwiftTermCore? {
        if hooks { unsetenv("LUAR_NO_SHELL_INTEGRATION") } else { setenv("LUAR_NO_SHELL_INTEGRATION", "1", 1) }
        let core = makeCore()
        core.start(launch)
        unsetenv("LUAR_NO_SHELL_INTEGRATION")
        _ = await spawnedPid(core)
        return core
    }

    /// SwiftTermCore.foregroundCommand in a real shell. Without the hooks nobody says what was typed: then it is the program's name.
    private func checkForegroundCommand(hooks: Bool) async {
        let p = hooks ? "running-" : "running-no-hooks-"
        guard let core = await startShell(hooks: hooks, Launch(kind: .shell, cwd: NSTemporaryDirectory(), configDir: nil)) else { return }
        func now() -> String { core.foregroundCommand ?? "nil" }
        // The start files may run for seconds: nothing was asked of this shell yet, so nothing is lost.
        check(p + "starting-nil", now() == "nil", ["got": now()])
        guard await waitForQuietScreen(core) else { check(p + "shell-ready", false); return }
        func run(_ name: String, _ line: String, bare: String? = nil, stop: String) async {
            let expect = hooks ? line : bare ?? line
            core.send(line + "\r")
            check(p + name, await waitUntil(5) { now() == expect }, ["got": now(), "expected": expect])
            await sleep(0.3)   // the program may still be starting: a ^C then is lost
            check(p + name + "-still", now() == expect, ["got": now()])
            core.send(stop)
            check(p + name + "-over", await waitUntil(5) { now() == "nil" }, ["got": now()])
        }
        check(p + "prompt-nil", now() == "nil", ["got": now()])
        core.send("half typed")
        await sleep(0.3)
        check(p + "half-typed-nil", now() == "nil", ["got": now()])
        core.send("\u{15}")
        await run("sleep", "sleep 30", bare: "sleep", stop: "\u{03}")
        await run("pipeline", "sleep 31 | cat", bare: "sleep", stop: "\u{03}")
        await run("builtin", "read -r x", bare: "A command", stop: "\r")
        await run("one-key", "read -k1 x", bare: "A command", stop: "x")
        await run("loop", "while :; do :; done", bare: "A command", stop: "\u{03}")
        await run("script", "/bin/bash -c 'sleep 32; true'", bare: "bash", stop: "\u{03}")
        await run("raw-program", "less /etc/hosts", bare: "less", stop: "q")
        // A script with a full-screen program in it stands there like a shell at its prompt, but it isn't one.
        await run("raw-program-in-a-script", "/bin/bash -c 'less /etc/hosts; true'", bare: "bash", stop: "q")
        core.send("sleep 33 &\r")
        await sleep(0.8)
        check(p + "background-job-nil", now() == "nil", ["got": now()])
        core.send("kill %1\r")
        await sleep(0.3)
        core.send("/bin/bash --norc -i\r")
        await sleep(1)
        check(p + "nested-prompt-nil", now() == "nil", ["got": now()])
        core.send("sleep 34\r")
        check(p + "in-nested", await waitUntil(5) { now() == "sleep" }, ["got": now()])
        core.send("\u{03}")
        await sleep(0.3)
        core.send("exit\r")
        await sleep(0.5)
        if !hooks { core.terminate() }   // with them, guards goes on in it
    }

    /// What closing a tab would stop, as the question is asked (CloseCheck.busy), around a Claude that comes and goes. The stand-in
    /// is a program called claude that prints Claude's marks, reads keys as it does, and ends at any key.
    private func checkClosing(hooks: Bool) async {
        let p = hooks ? "close-" : "close-no-hooks-", fm = FileManager.default
        let dir = GitWorktree.clean(NSTemporaryDirectory()) + "/luar-close-\(getpid())"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: dir) }
        for name in ["claude", "remote"] { try? fm.createSymbolicLink(atPath: dir + "/" + name, withDestinationPath: "/bin/dash") }
        try? "printf '\\033]7501;state=idle:app=claude-code\\007'; stty raw -echo; printf 'READY\\r\\n'; head -c 1 >/dev/null; stty sane; echo GONE\n".write(toFile: dir + "/session", atomically: true, encoding: .utf8)
        let pb = NSPasteboard(name: NSPasteboard.Name("luar.selftest.close.\(getpid())"))
        defer { pb.releaseGlobally() }
        let img = NSImage(size: NSSize(width: 4, height: 4))
        img.lockFocus(); NSColor.systemPink.setFill(); NSRect(x: 0, y: 0, width: 4, height: 4).fill(); img.unlockFocus()   // design-lint:allow self-test fixture
        pb.clearContents(); pb.setData(img.tiffRepresentation, forType: .tiff)

        for kind in ["typed", "launched"] {
            let q = p + kind + "-", launch: Launch
            if kind == "typed" { launch = Launch(kind: .shell, cwd: dir, configDir: nil) } else {
                PtyHost.claudeCommandOverride = "'\(dir)/claude' '\(dir)/session'"
                launch = Launch(kind: .claude(resume: nil), cwd: dir, configDir: nil)
            }
            let started = await startShell(hooks: hooks, launch)
            PtyHost.claudeCommandOverride = nil
            guard let core = started else { return }
            let tab = TerminalTab(core: core, launch: launch, account: nil)
            func busy() -> String { CloseCheck.busy(tab).map { if case .command(let c) = $0 { c } else { "\($0)" } } ?? "nil" }
            func ready(_ n: Int) -> Bool { lines(core).filter { $0.hasPrefix("READY") }.count >= n }
            check(q + "starting-asks-nothing", busy() == "nil", ["got": busy()])
            if kind == "typed" {
                guard await waitForQuietScreen(core) else { check(q + "shell-ready", false); return }
                core.send("./claude session\r")
            }
            check(q + "claude-is-there", await waitUntil(15) { ready(1) && core.claudeActive }, ["screen": core.visibleText()])
            check(q + "claude-between-turns-asks-nothing", busy() == "nil", ["got": busy()])
            check(q + "image-goes-to-claude", ImageInput.pasteAction(pb, claude: core.claudeActive) == .controlV)
            // It ends, and at once something else runs: typed ahead, before the prompt was there.
            core.send("x")
            await sleep(0.02)
            core.send("sleep 41\r")
            check(q + "right-after-claude-a-command-asks", await waitUntil(8) { busy().hasPrefix("sleep") }, ["got": busy()])
            check(q + "right-after-claude-an-image-is-text", !core.claudeActive && !core.interaction.paste(from: pb), ["claudeActive": core.claudeActive])
            core.send("\u{03}")
            check(q + "and-then-nothing", await waitUntil(5) { busy() == "nil" && !core.claudeActive }, ["got": busy(), "claudeActive": core.claudeActive])
            core.send("while :; do :; done\r")
            check(q + "a-loop-asks", await waitUntil(5) { busy() != "nil" }, ["got": busy()])
            core.send("\u{03}")
            _ = await waitUntil(5) { busy() == "nil" }
            core.send("less /etc/hosts\r")
            check(q + "a-pager-asks", await waitUntil(5) { busy().hasPrefix("less") } && !core.claudeActive, ["got": busy(), "claudeActive": core.claudeActive])
            core.send("q")
            check(q + "a-pager-over", await waitUntil(5) { busy() == "nil" }, ["got": busy()])
            // `claude -p "…"`: Claude, but no session between turns. It leaves the terminal in line mode.
            core.send("./claude -c 'sleep 42; true'\r")
            check(q + "claude-with-one-job-asks", await waitUntil(5) { busy().contains("claude") }, ["got": busy()])
            core.send("\u{03}")
            _ = await waitUntil(5) { busy() == "nil" }
            // Claude on another computer: its marks come through, the program in front is the connection.
            core.send("clear\r"); await sleep(0.4)
            core.send("./remote session\r")
            check(q + "claude-elsewhere-takes-images", await waitUntil(8) { ready(1) && core.claudeActive }, ["claudeActive": core.claudeActive])
            check(q + "claude-elsewhere-asks", busy() != "nil", ["got": busy()])
            core.send("x")
            check(q + "claude-elsewhere-over", await waitUntil(5) { busy() == "nil" && !core.claudeActive }, ["got": busy(), "claudeActive": core.claudeActive])
            // In a shell inside the shell: no hooks there in either case.
            core.send("clear\r"); await sleep(0.4)
            core.send("/bin/bash --norc -i\r"); await sleep(0.8)
            core.send("./claude session\r")
            check(q + "claude-in-a-shell-inside", await waitUntil(8) { ready(1) && core.claudeActive } && busy() == "nil", ["got": busy()])
            core.send("x")
            check(q + "claude-in-a-shell-inside-over", await waitUntil(5) { busy() == "nil" && !core.claudeActive }, ["got": busy(), "claudeActive": core.claudeActive])
            core.send("sleep 43\r")
            check(q + "a-command-in-a-shell-inside-asks", await waitUntil(5) { busy() == "sleep" }, ["got": busy()])
            core.terminate()
            await sleep(0.3)
        }
    }

    /// ⌘Z with the terminal focused does what it did before Edit had Undo and Redo: the same bytes reach the
    /// program and the menu does nothing. AppKit's order for a ⌘ key: the views, the main menu, then keyDown.
    private func checkUndoKeys() async {
        guard let core, let w = window else { return }
        let term = core.terminalView
        w.makeFirstResponder(term)
        let saved = NSApp.mainMenu
        defer { NSApp.mainMenu = saved }
        // The control round goes without Luar's handling too: SwiftTerm as it was, the menu without the items.
        let owns = term.shouldSendCommandKeyToTerminal
        var control = false
        func menu(undo: Bool) -> NSMenu {
            control = !undo
            term.shouldSendCommandKeyToTerminal = undo ? owns : nil
            let m = MainMenu.make()
            let edit = m.items.compactMap(\.submenu).first { $0.title == "Edit" }
            for i in edit?.items ?? [] where i.action == Selector(("undo:")) || i.action == Selector(("redo:")) {
                // A test window is never key, so the item is pointed at what the responder chain would find.
                if undo { i.target = term } else { edit?.removeItem(i) }
            }
            return m
        }
        func press(_ shift: Bool) {
            let ch = shift ? "Z" : "z"
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.command, .shift] : .command, timestamp: 0, windowNumber: w.windowNumber,
                                           context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: 6) else { return }
            let views = control ? term.performKeyEquivalent(with: e) : w.performKeyEquivalent(with: e)
            if views || NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return }
            term.keyDown(with: e)
        }
        /// What `cat -v` in raw mode prints for ⌘Z, ⇧⌘Z and a letter.
        var round = 0
        func received(kitty: Bool, undo: Bool) async -> String {
            NSApp.mainMenu = menu(undo: undo)
            round += 1
            core.send("\u{15}clear; " + (kitty ? "printf '\\e[>1u'; " : "") + "stty raw -echo; echo READY\(round); head -c \(kitty ? 17 : 1) | cat -v; stty sane; printf '\\e[<u'; echo; echo DONE\(round)\r")
            guard await waitUntil(10, { lines(core).contains { $0.trimmingCharacters(in: .whitespaces) == "READY\(round)" } }) else { return "not ready" }
            await sleep(0.2)
            press(false); press(true)
            await sleep(0.2)
            if !kitty { core.send("x") }   // nothing is expected before it
            guard await waitUntil(4, { lines(core).contains { $0.hasPrefix("DONE\(round)") } }) else {
                return "nothing read: " + lines(core).filter { !$0.isEmpty }.joined(separator: " / ")
            }
            return lines(core).map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix("^[") || $0.hasPrefix("x") } ?? "none"
        }
        let k0 = await received(kitty: true, undo: false), k1 = await received(kitty: true, undo: true)
        check("undo-key-kitty-same", k0 == k1 && k0.contains("122;9u"), ["before": k0, "after": k1])
        let l0 = await received(kitty: false, undo: false), l1 = await received(kitty: false, undo: true)
        check("undo-key-legacy-same", l0 == l1 && l0.hasPrefix("x"), ["before": l0, "after": l1])
        let items = menu(undo: true).items.compactMap(\.submenu).first { $0.title == "Edit" }?.items.filter { $0.target === term } ?? []
        check("undo-menu-off-in-terminal", items.count == 2 && items.allSatisfy { !term.validateUserInterfaceItem($0) })
        // Luar's text fields (their field editor) and an editor set up like Ship's undo and redo through the window.
        let field = MTextField(placeholder: "Name", text: "")
        let area = NSTextView(frame: NSRect(x: 0, y: 40, width: 200, height: 80))
        area.allowsUndo = true
        for (name, v) in [("text-field", field), ("text-editor", area)] as [(String, NSView)] {
            if v === field { v.frame = NSRect(x: 0, y: 0, width: 200, height: 28) }
            w.contentView?.addSubview(v)
            if v === field { _ = field.focus() } else { w.makeFirstResponder(v) }
            let editor = v === field ? field.field.currentEditor() as? NSTextView : area
            editor?.insertText("hello", replacementRange: NSRange(location: NSNotFound, length: 0))
            await sleep(0.1)
            let typed = editor?.string ?? "?"
            let undid = editor?.tryToPerform(Selector(("undo:")), with: nil) ?? false
            let after = editor?.string ?? "?"
            _ = editor?.tryToPerform(Selector(("redo:")), with: nil)
            check("undo-in-" + name, undid && typed == "hello" && after.isEmpty && editor?.string == "hello",
                  ["typed": typed, "after": after, "redone": editor?.string ?? "?"])
            v.removeFromSuperview()
        }
    }

    /// Git.swift: RepoWatcher reports created and deleted files of a repo under /private (TMPDIR is under
    /// /private/var; `--dir` can add one under /private/tmp). Foundation drops /private only from paths that
    /// still exist, so before the fix a deleted file's FSEvents path didn't match the root and was lost, and
    /// Files and Diff kept showing it. Throwaway repos only; each is removed at the end.
    func runRepoWatch() async -> Bool {
        let args = CommandLine.arguments
        var bases = [(NSTemporaryDirectory() as NSString).resolvingSymlinksInPath]
        if let i = args.firstIndex(of: "--dir"), i + 1 < args.count { bases.append(args[i + 1]) }
        // Pure path checks first: a deleted path keeps /private, an existing root loses it.
        check("relative-deleted-private-tmp", RepoPath.relative("/private/tmp/luar-gone-\(getpid())/a.txt", to: "/tmp/luar-gone-\(getpid())") == "a.txt")
        check("relative-deleted-private-var", RepoPath.relative("/private/var/folders/x/gone/b/c.txt", to: "/var/folders/x/gone") == "b/c.txt")
        check("relative-outside", RepoPath.relative("/private/tmp/other/a.txt", to: "/tmp/luar") == nil)
        check("relative-not-a-prefix-word", RepoPath.relative("/private/tmpx/a.txt", to: "/tmpx") == nil)
        var ok = true
        for (n, base) in bases.enumerated() {
            let dir = (base as NSString).appendingPathComponent("luar-repowatch-\(getpid())-\(n)")
            try? FileManager.default.removeItem(atPath: dir)
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: dir) }
            FileManager.default.createFile(atPath: dir + "/keep.txt", contents: Data("keep\n".utf8))
            FileManager.default.createFile(atPath: dir + "/gone.txt", contents: Data("gone\n".utf8))
            let git = ["-c", "user.name=Luar Test", "-c", "user.email=test@luar.invalid", "-c", "commit.gpgsign=false"]
            _ = Git.run(["init", "-q"], in: dir)
            _ = Git.run(["add", "-A"], in: dir)
            _ = Git.run(git + ["commit", "-q", "-m", "init"], in: dir)
            guard let repo = Git.repo(containing: dir) else { check("repo-\(n)", false, ["dir": dir]); ok = false; continue }
            log("repo", ["dir": dir, "root": repo.root, "gitDir": repo.gitDir])
            let watcher = RepoWatcher(root: repo.root, gitDir: repo.gitDir)
            var seen = Set<String>()
            var gitMoved = false
            watcher.onChange = { changed, gitState in
                seen.formUnion(changed ?? ["<rescan>"]); if gitState { gitMoved = true }
            }
            watcher.start()
            await sleep(0.6)
            FileManager.default.createFile(atPath: dir + "/new.txt", contents: Data("new\n".utf8))
            check("created-\(n)", await waitUntil(5) { seen.contains("new.txt") }, ["seen": Array(seen)])
            seen.removeAll()
            try? FileManager.default.removeItem(atPath: dir + "/gone.txt")
            check("deleted-\(n)", await waitUntil(5) { seen.contains("gone.txt") }, ["seen": Array(seen)])
            seen.removeAll()
            _ = Git.run(["rm", "-q", "--cached", "gone.txt"], in: dir)
            check("index-\(n)", await waitUntil(5) { gitMoved }, ["seen": Array(seen)])
            watcher.stop()
        }
        return ok
    }

    func runShell() async -> Bool {
        let core = makeCore()
        let launch = Launch(kind: .shell, cwd: "/tmp")
        let spawn = PtyHost.spawn(for: launch)
        log("spawn", ["exe": spawn.executable, "argv0": spawn.execName, "args": spawn.args, "cwd": spawn.cwd,
                      "env": spawn.environment.filter { !$0.hasPrefix("HOME=") }])
        core.start(launch)
        log("started", ["shellPid": Int(await spawnedPid(core))])
        check("prompt", await waitForQuietScreen(core))

        core.send("echo luar-ok; printf '\\e]9;hello from osc9\\a'; printf '\\e]777;notify;T;B\\a'; printf '\\a'\r")
        let done = await waitUntil(10) {
            self.lines(core).contains("luar-ok")
                && self.notifications.contains { $0.source == .osc9 }
                && self.notifications.contains { $0.source == .osc777 }
                && self.notifications.contains { $0.source == .bell }
        }
        await sleep(0.3)
        log("visible", ["text": core.visibleText()])
        check("echo", lines(core).contains("luar-ok"))
        check("osc9", notifications.contains { $0.source == .osc9 && $0.body == "hello from osc9" })
        check("osc777", notifications.contains { $0.source == .osc777 && $0.title == "T" && $0.body == "B" })
        check("bell", notifications.contains { $0.source == .bell })
        check("png", await snapshot(core, "shell") != nil)
        _ = await terminateAndWait(core)
        return done
    }

    func runClaude() async -> Bool {
        let stamp: String = { let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; return f.string(from: Date()) }()
        let scratch = "/private/tmp/claude-502/m1-core/claude-\(stamp)"
        try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        PtyHost.extraClaudeArgs = ["--model", "haiku"]
        let core = makeCore()
        let launch = Launch(kind: .claude(resume: nil), cwd: scratch, configDir: configDir)
        let spawn = PtyHost.spawn(for: launch)
        log("spawn", ["args": spawn.args, "cwd": spawn.cwd, "configDir": configDir ?? "~/.claude (primary)"])
        core.start(launch)
        let shellPid = await spawnedPid(core)
        log("started", ["shellPid": Int(shellPid), "host": core.terminalView.channel is HelperPtyChannel ? "helper" : "local"])

        // Startup: the folder-trust dialog for the new scratch folder, then the input box. The dialog's
        // option order differs between Claude builds ("Yes" first or "No, exit" first), so move the ❯
        // selector onto the "Yes" line before pressing Enter; a blind Enter could pick "No, exit".
        var ready = false
        var trustAnswered = false
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            let text = core.visibleText()
            if rootHistory.contains("idle") || text.contains("for shortcuts") { ready = true; break }
            if !trustAnswered, text.contains("No, exit"), text.localizedCaseInsensitiveContains("trust") {
                let rows = text.split(separator: "\n").map(String.init)
                if let sel = rows.firstIndex(where: { $0.contains("❯") && ($0.contains("Yes") || $0.contains("No")) }),
                   let yes = rows.firstIndex(where: { $0.contains("Yes") }) {
                    if sel == yes {
                        await sleep(0.3)
                        core.send("\r")
                        trustAnswered = true
                        log("trust-dialog", ["answered": rows[yes].trimmingCharacters(in: .whitespaces)])
                    } else {
                        core.send(yes > sel ? "\u{1b}[B" : "\u{1b}[A")   // Down / Up
                        await sleep(0.4)
                        continue
                    }
                }
            }
            await sleep(0.2)
        }
        check("claude-ready", ready)
        if !ready { log("visible", ["text": core.visibleText()]); return false }
        await sleep(1.0)

        await type(core, "reply with the word pong")
        await sleep(0.4)
        core.send("\r")
        let sawWorking = await waitUntil(60) { self.rootHistory.contains("working") }
        let finished = await waitUntil(120) {
            guard let w = self.rootHistory.lastIndex(of: "working") else { return false }
            return self.rootHistory[(w + 1)...].contains { $0 == "done" || $0 == "idle" }
        }
        await sleep(1.0)
        log("status-history", ["root": rootHistory])
        check("status-working", sawWorking)
        check("status-done", finished)
        let text = core.visibleText()
        log("visible", ["text": text])
        check("pong", text.range(of: "pong", options: .caseInsensitive) != nil)

        let cpid = PtyHost.claudePid(underShell: shellPid)
        check("claude-pid", cpid != nil, ["pid": cpid.map { Int($0) } ?? NSNull(),
                                          "argv": cpid.flatMap(PtyHost.arguments) ?? []])
        if let cpid {
            let dir = configDir ?? (NSHomeDirectory() + "/.claude")
            let file = "\(dir)/sessions/\(cpid).json"
            let exists = FileManager.default.fileExists(atPath: file)
            var info: [String: Any] = ["path": file]
            if let d = FileManager.default.contents(atPath: file),
               let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                for k in ["sessionId", "status", "name", "cwd", "pid"] { if let v = j[k] { info[k] = v } }
            }
            check("sessions-file", exists, info)
        }
        check("png", await snapshot(core, "claude") != nil)

        // /exit → the tab must drop to an interactive zsh in the same pty (same shell pid via exec).
        await type(core, "/exit")
        await sleep(0.6)
        core.send("\r")
        let claudeGone = await waitUntil(30) { PtyHost.claudePid(underShell: shellPid) == nil }
        check("claude-exited", claudeGone)
        _ = await waitForQuietScreen(core, timeout: 15)
        core.send("echo luar-shell-$((40+2))\r")
        let shellOK = await waitUntil(15) { self.lines(core).contains { $0.hasSuffix("luar-shell-42") && !$0.contains("$((") } }
        log("visible", ["text": core.visibleText()])
        check("dropped-to-shell", shellOK && core.isRunning && core.shellPid == shellPid && exitCode == nil,
              ["shellPid": Int(core.shellPid), "running": core.isRunning])
        check("png-after-exit", await snapshot(core, "claude-after-exit") != nil)
        _ = await terminateAndWait(core)
        return ready && finished
    }

    func runDetach() async -> Bool {
        let core = makeCore()
        let term = core.terminalView
        core.start(Launch(kind: .shell, cwd: "/tmp"))
        log("started", ["shellPid": Int(await spawnedPid(core)), "metal": term.isUsingMetalRenderer])
        check("prompt", await waitForQuietScreen(core))

        // Count real draws (CoreGraphics draw(_:) and Metal presents both call this hook). Lift the
        // occlusion pause so "attached" means drawing even if the window is covered.
        let counter = DrawCounter()
        TerminalView.onFramePresented = { counter.bump() }
        term.suspendsRenderingWhenNotVisible = false
        defer { TerminalView.onFramePresented = nil }

        core.send("echo before-detach\r")
        await waitUntil(5) { self.lines(core).contains("before-detach") }
        await sleep(0.8)
        let attachedDraws = counter.value
        check("draws-while-attached", attachedDraws > 0, ["draws": attachedDraws])
        log("caret", ["attached": true, "animating": caretAnimating(core), "hasFocus": term.hasFocus,
                      "windowKey": window?.isKeyWindow ?? false])

        core.setAttached(false)
        let d0 = counter.value
        let diag0 = term.diagnostics
        check("detached-out-of-window", term.window == nil && term.superview == nil)
        check("caret-still-while-detached", !caretAnimating(core))

        core.send("for i in $(seq 1 300); do echo detached-line-$i; done; printf '\\e]9;while detached\\a'\r")
        let parsed = await waitUntil(10) { self.lines(core).contains("detached-line-300") }
        await sleep(1.0)
        let d1 = counter.value
        let diag1 = term.diagnostics
        check("parsed-while-detached", parsed, ["bytesFed": diag1.bytesFed - diag0.bytesFed])
        check("notification-while-detached", notifications.contains { $0.body == "while detached" })
        check("no-draws-while-detached", d1 == d0, ["draws": d1 - d0, "frames": diag1.frames - diag0.frames,
                                                     "ticks": diag1.ticks - diag0.ticks])

        core.setAttached(true)
        await sleep(0.8)
        let d2 = counter.value
        check("redraw-on-attach", d2 > d1, ["draws": d2 - d1])
        check("text-after-attach", lines(core).contains("detached-line-300"))
        check("png", await snapshot(core, "detach-reattached") != nil)

        // Visible and idle: zero frames (spec 6a).
        await sleep(1.0)
        let i0 = counter.value
        await sleep(2.0)
        check("idle-zero-draws", counter.value == i0, ["draws": counter.value - i0])

        // ⌘K: scrollback gone, prompt kept at the top, nothing sent to the pty.
        core.clearScrollback()
        await sleep(0.5)
        let hist = term.terminalContentSnapshot(region: .history(maximumScrollbackRows: 100_000))
        let rows = term.terminalInputStateSnapshot()?.dimensions.rows ?? 0
        let visible = lines(core)
        check("clear-scrollback", (hist?.rows.count ?? -1) == rows && !visible.contains { $0.hasPrefix("detached-line-") },
              ["historyRows": hist?.rows.count ?? -1, "screenRows": rows,
               "firstLine": visible.first ?? ""])
        // The shell's cursor followed its prompt to the top: the next command lands on row 0.
        core.send("echo after-clear\r")
        await waitUntil(5) { self.lines(core).contains("after-clear") }
        let after = lines(core)
        check("cursor-after-clear", after.count > 1 && after[0].hasSuffix("echo after-clear") && after[1] == "after-clear",
              ["top": Array(after.prefix(3))])
        check("png-clear", await snapshot(core, "detach-cleared") != nil)
        _ = await terminateAndWait(core)
        return parsed
    }

    // MARK: Blocks (shell integration + overlay)

    var overlay: CommandBlocksOverlay?
    static let gutter: CGFloat = 10

    /// A window laid out like the app's terminal card: the core view inset, the overlay over it
    /// reaching `gutter` points into the left inset.
    func makeBlocksWindow(dark: Bool) -> SwiftTermCore {
        DT.registerFonts()
        let theme = DT.terminalTheme(dark: dark)
        let core = SwiftTermCore(theme: theme)
        core.delegate = self
        let rect = NSRect(x: SelfTestWindow.aside ? -6000 : 160, y: SelfTestWindow.aside ? -4000 : 160, width: 900, height: 600)
        let w = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Luar blocks self-test"
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces]
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        w.backgroundColor = theme.background
        let content = NSView(frame: NSRect(origin: .zero, size: rect.size))
        w.contentView = content
        core.view.frame = NSRect(x: 16, y: 10, width: rect.width - 28, height: rect.height - 22)
        core.view.autoresizingMask = [.width, .height]
        content.addSubview(core.view)
        let ov = CommandBlocksOverlay(frame: core.view.frame.insetBy(dx: 0, dy: 0).offsetBy(dx: -Self.gutter, dy: 0))
        ov.frame.size.width += Self.gutter
        ov.autoresizingMask = [.width, .height]
        ov.gutter = Self.gutter
        ov.pasteboard = NSPasteboard(name: NSPasteboard.Name("luar.selftest.\(getpid())"))
        content.addSubview(ov, positioned: .above, relativeTo: core.view)
        ov.core = core
        overlay = ov
        core.setAttached(true)
        w.orderFrontRegardless()
        core.focus()
        window = w
        self.core = core
        return core
    }

    /// The window's content (terminal + overlay) as a PNG. The terminal is captured like snapshot();
    /// the overlay's own cache goes on top at its frame.
    @discardableResult
    func snapshotBlocks(_ core: SwiftTermCore, to path: String) async -> Bool {
        guard let content = window?.contentView, let ov = overlay else { return false }
        let term = core.terminalView
        let prevMetal = term.isUsingMetalRenderer
        if prevMetal { try? term.setUseMetal(false) }
        let prev = term.suspendsRenderingWhenNotVisible
        term.suspendsRenderingWhenNotVisible = false
        term.requestRedraw()
        term.needsDisplay = true
        await sleep(0.5)
        term.displayIfNeeded()
        ov.displayIfNeeded()
        defer {
            term.suspendsRenderingWhenNotVisible = prev
            if prevMetal { try? term.setUseMetal(true) }
        }
        let bounds = content.bounds
        guard let rep = content.bitmapImageRepForCachingDisplay(in: bounds) else { return false }
        let scale = CGFloat(rep.pixelsWide) / bounds.width
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return false }
        func px(_ r: NSRect) -> NSRect { NSRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale) }
        func cache(_ v: NSView) -> NSBitmapImageRep? {
            guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
            v.cacheDisplay(in: v.bounds, to: r)
            return r
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        term.nativeBackgroundColor.setFill()
        NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh).fill()
        if let t = cache(term) {
            t.draw(in: px(term.convert(term.bounds, to: content)), from: .zero, operation: .sourceOver,
                   fraction: 1, respectFlipped: false, hints: nil)
        }
        if let o = cache(ov) {
            o.draw(in: px(ov.frame), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = out.representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: path))) != nil else { return false }
        log("png", ["path": path, "px": "\(out.pixelsWide)x\(out.pixelsHigh)"])
        return true
    }

    func run(_ core: SwiftTermCore, _ command: String, wait: Double = 8) async -> CommandBlock? {
        let before = core.commandBlocks.last?.id ?? 0
        core.send(command + "\r")
        _ = await waitUntil(wait) { (core.commandBlocks.last.map { $0.id > before && !$0.isRunning }) ?? false }
        await sleep(0.25)
        return core.commandBlocks.last.flatMap { $0.id > before ? $0 : nil }
    }

    func rowText(_ core: SwiftTermCore, _ row: Int) -> String { core.text(ofRows: row..<(row + 1)) }

    func runBlocks() async -> Bool {
        let dark = !CommandLine.arguments.contains("--light")
        let stamp: String = { let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; return f.string(from: Date()) }()
        let scratch = "/private/tmp/claude-502/m6-blocks/\(stamp)"
        let fm = FileManager.default
        try? fm.createDirectory(atPath: scratch + "/src", withIntermediateDirectories: true)
        for f in ["README.md", "Package.swift", "notes.txt"] { fm.createFile(atPath: scratch + "/" + f, contents: Data("x\n".utf8)) }
        let core = makeBlocksWindow(dark: dark)
        let spawn = PtyHost.spawn(for: Launch(kind: .shell, cwd: scratch))
        let zdotdir = spawn.environment.first { $0.hasPrefix("ZDOTDIR=") }
        check("zdotdir-set", zdotdir != nil, ["env": zdotdir ?? ""])
        core.start(Launch(kind: .shell, cwd: scratch))
        check("prompt", await waitForQuietScreen(core))
        await sleep(0.3)
        let firstScreen = core.visibleText()
        check("invisible", !firstScreen.contains("6973") && !firstScreen.contains("133;") && !firstScreen.contains("]7;"),
              ["screen": firstScreen])

        // Environment inside the integrated shell: the user's ZDOTDIR and history are untouched.
        let envCheck = await run(core, "echo zd=${ZDOTDIR-unset} hf=$HISTFILE")
        let envOut = envCheck.map { core.output(of: $0) } ?? ""
        check("user-zdotdir-restored", envOut.contains("zd=unset") && envOut.contains("hf=\(NSHomeDirectory())/.zsh_history"),
              ["out": envOut])

        let ls = await run(core, "ls")
        let f = await run(core, "false")
        let echo = await run(core, "echo hi")
        let cd = await run(core, "cd src")
        let pwd = await run(core, "pwd")
        let blocks = core.commandBlocks
        log("block-list", ["blocks": blocks.map { ["id": $0.id, "cmd": $0.command, "prompt": $0.promptRow, "out": $0.outputStartRow,
                                                    "end": $0.endRow ?? -1, "exit": Int($0.exitCode ?? -99), "cwd": $0.cwd ?? ""] }])
        check("block-count", blocks.count == 6, ["count": blocks.count])
        check("commands", blocks.map(\.command) == ["echo zd=${ZDOTDIR-unset} hf=$HISTFILE", "ls", "false", "echo hi", "cd src", "pwd"])
        check("exit-codes", ls?.exitCode == 0 && f?.exitCode == 1 && echo?.exitCode == 0 && cd?.exitCode == 0,
              ["false": Int(f?.exitCode ?? -99)])
        var rowsOK = true
        for b in blocks {
            let promptLine = rowText(core, b.promptRow)
            let ok = promptLine.hasSuffix(b.command) && b.outputStartRow == b.promptRow + 1 && (b.endRow ?? 0) >= b.outputStartRow
            if !ok { rowsOK = false; log("row-mismatch", ["cmd": b.command, "promptLine": promptLine]) }
        }
        check("prompt-rows", rowsOK)
        check("contiguous", zip(blocks, blocks.dropFirst()).allSatisfy { $0.endRow == $1.promptRow })
        let lsOut = ls.map { core.output(of: $0) } ?? ""
        check("ls-output", lsOut.contains("README.md") && lsOut.contains("notes.txt") && lsOut.contains("src"), ["out": lsOut])
        check("false-output-empty", f.map { core.output(of: $0) } == "")
        check("echo-output", echo.map { core.output(of: $0) } == "hi")
        check("cwd-osc7", cwds.last == scratch + "/src" && pwd?.cwd == scratch + "/src",
              ["last": cwds.last ?? "", "pwdBlockCwd": pwd?.cwd ?? ""])
        check("pwd-output", pwd.map { core.output(of: $0) } == scratch + "/src")

        // Overlay geometry: hairlines between blocks, one tick per block, nothing sticky yet.
        guard let ov = overlay, let echo, let vp = core.blockViewport() else { return false }
        ov.refresh(force: true)
        log("overlay", ["separators": ov.separatorCount, "ticks": ov.tickCount, "sticky": ov.stickyBlockID ?? NSNull(),
                        "viewport": ["top": vp.topRow, "rows": vp.rows, "cell": vp.cellHeight, "cursor": vp.cursorRow]])
        // Luar's paper is quiet (CommandBlocks.swift): no lines between commands and no bar beside each, only a mark at the one
        // that failed. What a command offers comes with the pointer, on a paper of its own.
        check("overlay-ticks", ov.tickCount == (Look.paper ? 1 : 6), ["ticks": ov.tickCount])
        check("overlay-separators", Look.paper ? ov.separatorCount == 0 : ov.separatorCount >= 6, ["separators": ov.separatorCount])
        // Hover the echo block: toolbar at its top-right; hitTest passes everything else through.
        ov.setHover(blockID: echo.id)
        let buttons = ov.toolbarButtons
        check("toolbar", buttons.count == 3, ["rects": buttons.map { NSStringFromRect($0.rect) }])
        if let first = buttons.first {
            let inSuper = ov.convert(NSPoint(x: first.rect.midX, y: first.rect.midY), to: ov.superview)
            let outside = ov.convert(NSPoint(x: 40, y: 40), to: ov.superview)
            // Luar: real buttons, on the overlay; before, the overlay itself had the click.
            ov.layoutSubtreeIfNeeded()   // as the window does before its next frame
            let hit = ov.hitTest(inSuper)
            check("hit-test", (Look.paper ? hit is MIconButton : hit === ov) && hit?.isDescendant(of: ov) == true && ov.hitTest(outside) == nil,
                  ["hit": hit.map { "\(Swift.type(of: $0))" } ?? "nothing"])
            if Look.paper, let b = hit as? MIconButton {
                _ = b.accessibilityPerformPress()
                _ = await waitUntil(1) { ov.pasteboard.string(forType: .string) == "echo hi" }   // done in the next turn
                check("hit-test-does-it", ov.pasteboard.string(forType: .string) == "echo hi", ["copied": ov.pasteboard.string(forType: .string) ?? "nothing"])
            }
            let rowTop = vp.gridTop + CGFloat(echo.promptRow - vp.topRow) * vp.cellHeight
            check("toolbar-on-block", abs(first.rect.midY - (rowTop + vp.cellHeight / 2)) <= vp.cellHeight,
                  ["toolbarMidY": first.rect.midY, "rowTop": rowTop])
        }
        check("png-dark-or-light", await snapshotBlocks(core, to: Self.screensDir + "/m6-blocks-\(dark ? "dark" : "light").png"))

        // Toolbar actions (private pasteboard, not the user's clipboard).
        ov.copyCommand(echo)
        check("copy-command", ov.pasteboard.string(forType: .string) == "echo hi")
        ov.copyOutput(echo)
        check("copy-output", ov.pasteboard.string(forType: .string) == "hi")
        let lsBlock = blocks[1]
        ov.copyOutput(lsBlock)
        check("copy-output-ls", (ov.pasteboard.string(forType: .string) ?? "").contains("README.md"))
        let beforeRerun = core.commandBlocks.count
        ov.perform(.rerun, blockID: echo.id)
        _ = await waitUntil(6) { core.commandBlocks.count == beforeRerun + 1 && !(core.commandBlocks.last?.isRunning ?? true) }
        let rerun = core.commandBlocks.last
        check("rerun", rerun?.command == "echo hi" && rerun?.exitCode == 0 && rerun.map { core.output(of: $0) } == "hi")

        // Scroll: 120 lines push the earlier blocks into the scrollback; rows stay exact.
        let seq = await run(core, "seq 1 120")
        let seqOut = seq.map { core.output(of: $0) } ?? ""
        check("seq-output", seqOut == (1...120).map(String.init).joined(separator: "\n"),
              ["lines": seqOut.split(separator: "\n").count, "head": String(seqOut.prefix(20))])
        check("echo-still-exact", core.output(of: echo) == "hi" && rowText(core, echo.promptRow).hasSuffix("echo hi"))
        ov.refresh(force: true)
        check("sticky-header", ov.stickyBlockID == seq?.id, ["sticky": ov.stickyBlockID ?? NSNull()])
        if let seq { ov.setHover(blockID: seq.id) }
        await snapshotBlocks(core, to: Self.screensDir + "/m6-blocks-sticky-\(dark ? "dark" : "light").png")
        ov.setHover(blockID: nil)

        // Idle: the overlay draws nothing more.
        await sleep(0.6)
        let d0 = CommandBlocksOverlay.drawCount
        await sleep(1.5)
        check("overlay-idle-zero-draws", CommandBlocksOverlay.drawCount == d0, ["draws": CommandBlocksOverlay.drawCount - d0])

        // Streaming with the prompt scrolled away: the picture doesn't change, so (almost) no draws.
        core.send("for i in $(seq 1 400); do echo stream-$i; sleep 0.005; done\r")
        _ = await waitUntil(3) { core.commandBlocks.last?.isRunning ?? false }
        await sleep(0.8)
        let s0 = CommandBlocksOverlay.drawCount
        // 400 `sleep`s are 400 new processes: on a busy Mac far more than their two seconds. What comes next waits for the end.
        check("stream-ends", await waitUntil(60) { !(core.commandBlocks.last?.isRunning ?? true) })
        let streamDraws = CommandBlocksOverlay.drawCount - s0
        check("overlay-streaming-draws", streamDraws <= 4, ["draws": streamDraws])

        // Alternate screen: no chrome.
        core.send("printf '\\e[?1049h'; sleep 1.2; printf '\\e[?1049l'\r")
        let alt = await waitUntil(4) { core.blockViewport()?.isAlternateScreen ?? false }
        await sleep(0.2)
        ov.setHover(blockID: core.commandBlocks.last?.id)
        ov.refresh(force: true)
        check("alt-screen-hides", alt && ov.tickCount == 0 && ov.separatorCount == 0 && ov.stickyBlockID == nil && ov.toolbarButtons.isEmpty)
        _ = await waitUntil(5) { !(core.commandBlocks.last?.isRunning ?? true) }
        await sleep(0.3)
        ov.refresh(force: true)
        // Back from it: the marks beside the commands, and in Luar what the one under the pointer offers (no command failed here).
        check("alt-screen-back", !(core.blockViewport()?.isAlternateScreen ?? true) && (Look.paper ? ov.toolbarButtons.count == 3 : ov.tickCount > 0),
              ["ticks": ov.tickCount, "buttons": ov.toolbarButtons.count])
        ov.setHover(blockID: nil)

        // Reflow: narrower window, the anchored rows follow the text.
        window?.setContentSize(NSSize(width: 600, height: 600))
        await sleep(0.8)
        let reflowed = core.commandBlocks.first { $0.id == echo.id }
        check("reflow-anchors", reflowed.map { core.output(of: $0) == "hi" && rowText(core, $0.promptRow).hasSuffix("echo hi") } ?? false,
              ["prompt": reflowed.map { rowText(core, $0.promptRow) } ?? "missing"])
        let lsAfter = core.commandBlocks.first { $0.id == lsBlock.id }
        check("reflow-ls", lsAfter.map { core.output(of: $0).contains("README.md") } ?? false)

        // `clear` wipes screen and scrollback: the old blocks go with it.
        _ = await run(core, "clear")
        await sleep(0.3)
        check("clear-drops-blocks", core.commandBlocks.count <= 1, ["count": core.commandBlocks.count])
        let after = await run(core, "echo after-clear")
        check("after-clear", after.map { core.output(of: $0) == "after-clear" && rowText(core, $0.promptRow).hasSuffix("echo after-clear") } ?? false)
        _ = await terminateAndWait(core)
        return true
    }

    /// The hooks in the zsh of somebody who sets options that change what a line of zsh means: the shell lives, prints nothing of
    /// ours, runs their own hooks, and its marks say exactly what was typed and how it ended.
    private func checkHooksUnderOptions() async {
        let dir = GitWorktree.clean(NSTemporaryDirectory()) + "/luar-options-\(getpid())", fm = FileManager.default
        defer { try? fm.removeItem(atPath: dir) }
        for options in ["nounset", "err_exit", "ksh_arrays", "sh_word_split", "warn_create_global no_unset", "glob_subst", "err_return"] {
            let home = dir + "/" + options.replacingOccurrences(of: " ", with: "-"), name = "hooks-" + (home as NSString).lastPathComponent
            try? fm.createDirectory(atPath: home, withIntermediateDirectories: true)
            // Hooks of their own only here: zsh makes the lists when somebody first uses them, and without them they are unset.
            let own = options == "ksh_arrays" ? "one() { print HOOK-ONE }\ntwo() { print HOOK-TWO }\npreexec_functions=(one two)\n" : ""
            try? (own + "PS1='mine> '\nsetopt \(options)\n").write(toFile: home + "/.zshrc", atomically: true, encoding: .utf8)
            guard let core = await startShell(hooks: true, Launch(kind: .shell, cwd: dir, configDir: nil)), await waitForQuietScreen(core), let hooks = ShellIntegration.prepareZsh() else { check(name + "-ready", false); return }
            core.send("clear; HOME=\(PtyHost.shellQuote(home)) ZDOTDIR=\(PtyHost.shellQuote(hooks)) exec \(PtyHost.shell) -il\r")
            let there = await waitUntil(8) { lines(core).contains { $0.hasPrefix("mine>") } }
            await sleep(0.5)
            check(name + "-lives", there && core.isRunning, ["screen": core.visibleText().trimmingCharacters(in: .whitespacesAndNewlines)])
            guard there, core.isRunning else { continue }
            let said = await run(core, "echo  one   two", wait: 3), wrong = await run(core, "! true", wait: 3)
            check(name + "-says-what-was-typed", said?.command == "echo  one   two" && said?.exitCode == 0, ["got": said?.command ?? "nothing", "exit": Int(said?.exitCode ?? -99)])
            check(name + "-says-how-it-ended", wrong?.command == "! true" && wrong?.exitCode == 1, ["got": wrong?.command ?? "nothing", "exit": Int(wrong?.exitCode ?? -99)])
            let text = core.visibleText()
            check(name + "-prints-nothing", !text.contains("_luar_si") && !text.contains("created globally"), ["screen": text.trimmingCharacters(in: .whitespacesAndNewlines)])
            if !own.isEmpty { check(name + "-runs-their-own", text.contains("HOOK-ONE") && text.contains("HOOK-TWO"), ["screen": text.trimmingCharacters(in: .whitespacesAndNewlines)]) }
            core.terminate()
            await sleep(0.2)
        }
    }

    /// The Claude-tab wrapper (`zsh -il -c '<claude>; exec zsh -il'`) with `echo ok` for Claude: the
    /// -c part behaves, and the shell left behind is integrated.
    func runBlocksExec() async -> Bool {
        PtyHost.claudeCommandOverride = "echo ok-from-claude-stand-in"
        let core = makeBlocksWindow(dark: true)
        let launch = Launch(kind: .claude(resume: nil), cwd: "/tmp")
        log("spawn", ["args": PtyHost.spawn(for: launch).args])
        core.start(launch)
        check("prompt", await waitForQuietScreen(core))
        let shellPid = core.shellPid   // after the prompt: the fork runs off main, the pid comes with it
        check("ran-command", lines(core).contains("ok-from-claude-stand-in"))
        let b = await run(core, "echo after")
        check("integrated-after-exec", b.map { core.output(of: $0) == "after" && $0.exitCode == 0 } ?? false)
        let env = await run(core, "echo zd=${ZDOTDIR-unset}")
        check("zdotdir-restored", env.map { core.output(of: $0) == "zd=unset" } ?? false)
        check("same-shell-pid", core.shellPid == shellPid)
        log("visible", ["text": core.visibleText()])
        _ = await terminateAndWait(core)
        await checkHooksUnderOptions()
        return true
    }

    // MARK: Links (R2) and image paste / drop (R5)

    func runLinks() async -> Bool {
        let root = "/private/tmp/claude-502/links-selftest"
        let proj = root + "/proj"
        let fm = FileManager.default
        try? fm.removeItem(atPath: root)
        for d in ["src", "docs", "with space"] { try? fm.createDirectory(atPath: proj + "/" + d, withIntermediateDirectories: true) }
        for f in ["src/foo.swift", "README.md", "docs/plan.md", "Makefile", "with space/a.txt", "src/__init__.py"] {
            fm.createFile(atPath: proj + "/" + f, contents: Data("x\n".utf8))
        }
        let foo = proj + "/src/foo.swift", readme = proj + "/README.md", plan = proj + "/docs/plan.md"

        // 1. Pure detection.
        var d = LinkDetector()
        d.cwd = proj
        d.home = proj
        typealias T = LinkDetector.Target
        func file(_ p: String, _ line: Int? = nil, _ col: Int? = nil, dir: Bool = false) -> T {
            .file(path: p, line: line, column: col, isDirectory: dir)
        }
        func web(_ s: String) -> T { .web(URL(string: s)!) }
        let cases: [(String, String, T?)] = [
            // (line, text the click lands on, expected)
            ("see src/foo.swift:42 and", "foo", file(foo, 42)),
            ("error at src/foo.swift:42:7, fix it", "swift", file(foo, 42, 7)),
            ("⏺ Update(src/foo.swift)", "foo", file(foo)),
            ("  ⎿  Read src/foo.swift (12 lines)", "src", file(foo)),
            ("│ ./README.md │", "README", file(readme)),
            ("Wrote **README.md** and `docs/plan.md`.", "plan", file(plan)),
            ("Wrote **README.md** and `docs/plan.md`.", "READ", file(readme)),
            ("see (https://en.wikipedia.org/wiki/A_(b)).", "wiki", web("https://en.wikipedia.org/wiki/A_(b)")),
            ("[docs](https://example.com/docs)", "example", web("https://example.com/docs")),
            ("visit www.example.com.", "www", web("https://www.example.com")),
            ("mail mailto:me@example.com now", "mailto", web("mailto:me@example.com")),
            ("nope/missing.swift:3", "missing", nil),
            ("the src folder", "src", nil),
            ("in src/ there", "src", file(proj + "/src", dir: true)),
            ("run Makefile now", "Make", file(proj + "/Makefile")),
            ("~/README.md", "README", file(readme)),
            ("open \(foo):3", "foo", file(foo, 3)),
            ("  File \"src/foo.swift\", line 12, in <module>", "foo", file(foo, 12)),
            ("--- a/src/foo.swift", "foo", file(foo)),
            ("src/foo.swift:10-20", "foo", file(foo, 10)),
            ("e.g. this", "e.g", nil),
            ("--file=src/foo.swift", "foo", file(foo)),
            ("@src/foo.swift", "foo", file(foo)),
            ("file://\(foo)", "foo", file(foo)),
            ("http://", "http", nil),
            ("edit src/__init__.py:3", "init", file(proj + "/src/__init__.py", 3)),
        ]
        var pureFails: [String] = []
        for (line, needle, want) in cases {
            guard let r = line.range(of: needle) else { pureFails.append("bad case \(line)"); continue }
            let col = line.distance(from: line.startIndex, to: r.lowerBound)
            let got = d.match(line: line, col: col)?.target
            if got != want { pureFails.append("\(line) @\(needle): got \(String(describing: got))") }
        }
        // Soft-wrapped rows.
        let wrapped = [LinkDetector.Row("xx docs/pl"), LinkDetector.Row("an.md yy", wrapped: true)]
        let w = d.match(rows: wrapped, row: 1, col: 1)
        if w?.target != file(plan) || w?.spans != [.init(row: 0, cols: 3..<10), .init(row: 1, cols: 0..<5)] {
            pureFails.append("soft-wrap: \(String(describing: w))")
        }
        // Hard-wrapped inside a box (Ink).
        let boxed = [LinkDetector.Row("│ see docs/pl │"), LinkDetector.Row("│ an.md       │")]
        if d.match(rows: boxed, row: 0, col: 8)?.target != file(plan) { pureFails.append("box-wrap row0") }
        if d.match(rows: boxed, row: 1, col: 3)?.target != file(plan) { pureFails.append("box-wrap row1") }
        // Wide characters: columns map through the 2-cell glyph.
        var wide = LinkDetector.Row("")
        wide.cells = [.init(ch: "日", width: 2), .init(ch: " ", width: 0), .init(ch: " ", width: 1)]
            + "README.md".map { LinkDetector.Cell(ch: $0, width: 1) }
        let wm = d.match(rows: [wide], row: 0, col: 5)
        if wm?.target != file(readme) || wm?.spans != [.init(row: 0, cols: 3..<12)] { pureFails.append("wide: \(String(describing: wm))") }
        if d.match(rows: [wide], row: 0, col: 1) != nil { pureFails.append("wide-cont") }
        check("detector", pureFails.isEmpty, ["cases": cases.count + 4, "fails": pureFails])

        // Shell escaping and temp images.
        check("shell-escape", ImageInput.shellEscape("/a b/it's (1).png") == "/a\\ b/it\\'s\\ \\(1\\).png")
        let pruneDir = URL(fileURLWithPath: root + "/prune")
        try? fm.createDirectory(at: pruneDir, withIntermediateDirectories: true)
        let old = pruneDir.appendingPathComponent("image-old.png"), fresh = pruneDir.appendingPathComponent("image-new.png")
        fm.createFile(atPath: old.path, contents: Data([1]))
        fm.createFile(atPath: fresh.path, contents: Data([1]))
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 86400)], ofItemAtPath: old.path)
        ImageInput.pruneOld(in: pruneDir)
        check("prune-old-images", !fm.fileExists(atPath: old.path) && fm.fileExists(atPath: fresh.path))

        // 2. Routing through a live core: Cmd-click → delegate, Cmd+Shift-click → Finder hook.
        let core = makeCore()
        var revealed: [(String, Bool)] = []
        core.interaction.finder = { url, reveal in revealed.append((url.path, reveal)) }
        core.start(Launch(kind: .shell, cwd: proj))
        check("prompt", await waitForQuietScreen(core))
        let cols = core.terminalView.terminalInputStateSnapshot()?.dimensions.cols ?? 80
        let script = """
        printf 'see src/foo.swift:42 and https://example.com/x.\\n'
        printf '\\033]8;;https://example.com/osc8\\033\\\\OSCLINK\\033]8;;\\033\\\\\\n'
        printf '\\342\\224\\202 ./README.md \\342\\224\\202\\n'
        printf 'nope/missing.swift\\n'
        printf '%\(cols - 6)s%s\\n' '' 'docs/plan.md'
        """
        try? script.write(toFile: proj + "/show.sh", atomically: true, encoding: .utf8)
        core.send("sh show.sh\r")
        await waitUntil(5) { self.lines(core).contains { $0.contains("nope/missing.swift") } }
        await sleep(0.4)
        log("visible", ["text": core.visibleText()])

        func locate(_ needle: String, offset: Int = 0) -> Position? {
            for (r, l) in lines(core).enumerated() where !l.hasPrefix("%") && !l.contains("sh show.sh") {
                if let rg = l.range(of: needle) { return Position(col: l.distance(from: l.startIndex, to: rg.lowerBound) + offset, row: r) }
            }
            return nil
        }
        func click(_ p: Position, _ flags: NSEvent.ModifierFlags) {
            let term = core.terminalView
            let size = core.interaction.cellSize
            let local = NSPoint(x: (CGFloat(p.col) + 0.5) * size.width, y: term.bounds.height - (CGFloat(p.row) + 0.5) * size.height)
            let win = term.convert(local, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let e = NSEvent.mouseEvent(with: type, location: win, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: term.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                                                 clickCount: 1, pressure: 1) else { continue }
                if type == .leftMouseDown { term.mouseDown(with: e) } else { term.mouseUp(with: e) }
            }
        }
        func clickExpect(_ name: String, _ needle: String, offset: Int = 2, _ flags: NSEvent.ModifierFlags, _ want: OpenTarget?) {
            opens.removeAll()
            guard let p = locate(needle, offset: offset) else { check(name, false, ["error": "not on screen"]); return }
            click(p, flags)
            let ok = want.map { opens == [$0] } ?? opens.isEmpty
            check(name, ok, ["row": p.row, "col": p.col, "opens": opens.map { "\($0)" }])
        }
        let fooURL = URL(fileURLWithPath: foo)
        clickExpect("cmd-click-path-line", "src/foo.swift", [.command], .file(fooURL, line: 42))
        clickExpect("cmd-click-url", "https://example.com/x", offset: 9, [.command], .web(URL(string: "https://example.com/x")!))
        clickExpect("cmd-click-osc8", "OSCLINK", [.command], .web(URL(string: "https://example.com/osc8")!))
        clickExpect("cmd-click-boxed", "README", [.command], .file(URL(fileURLWithPath: readme), line: nil))
        clickExpect("cmd-click-missing", "missing", [.command], nil)
        clickExpect("plain-click-ignored", "src/foo.swift", [], nil)
        // The wrapped half of the soft-wrapped path.
        if let r = lines(core).lastIndex(where: { $0.hasPrefix("lan.md") }) {
            opens.removeAll()
            click(Position(col: 2, row: r), [.command])
            check("cmd-click-soft-wrapped", opens == [.file(URL(fileURLWithPath: plan), line: nil)], ["opens": opens.map { "\($0)" }])
            if let hit = core.interaction.lookup(row: r, col: 2) {
                check("hover-spans-wrapped", hit.spans.count == 2 && hit.spans.last?.cols == 0..<6, ["spans": hit.spans.map { "\($0.row):\($0.cols)" }])
            } else { check("hover-spans-wrapped", false) }
        } else { check("cmd-click-soft-wrapped", false, ["error": "not on screen"]) }
        opens.removeAll()
        if let p = locate("src/foo.swift", offset: 2) {
            click(p, [.command, .shift])
            check("cmd-shift-click-reveals", opens.isEmpty && revealed.count == 1 && revealed[0] == (foo, true))
            let hit = core.interaction.lookup(row: p.row, col: p.col)
            check("hover-spans", hit?.spans == [.init(row: p.row, cols: (p.col - 2)..<(p.col - 2 + "src/foo.swift:42".count))],
                  ["spans": hit?.spans.map { "\($0.row):\($0.cols)" } ?? []])
        }

        // Cmd-hover draws an underline overlay over the path, and drops it on release.
        if let p = locate("src/foo.swift", offset: 2) {
            let size = core.interaction.cellSize
            let term = core.terminalView
            core.interaction.simulateCommandHover(at: NSPoint(x: (CGFloat(p.col) + 0.5) * size.width,
                                                             y: term.bounds.height - (CGFloat(p.row) + 0.5) * size.height))
            check("hover-overlay-shown", core.interaction.hover != nil && core.interaction.overlayVisible)
            if let content = window?.contentView, let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                term.suspendsRenderingWhenNotVisible = false
                term.needsDisplay = true
                await sleep(0.4)
                content.cacheDisplay(in: content.bounds, to: rep)
                let path = Self.screensDir + "/r2-links-hover.png"
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                log("png", ["path": path])
            }
            core.interaction.reset()
            check("hover-overlay-cleared", core.interaction.hover == nil && !core.interaction.overlayVisible)
        }

        // 3. Paste: an image on a private pasteboard. A shell gets the normal (text) paste.
        let pb = NSPasteboard(name: NSPasteboard.Name("luar-links-selftest-\(getpid())"))
        defer { pb.releaseGlobally() }
        let img = NSImage(size: NSSize(width: 4, height: 4))
        img.lockFocus(); NSColor.systemPink.setFill(); NSRect(x: 0, y: 0, width: 4, height: 4).fill(); img.unlockFocus()   // design-lint:allow self-test fixture
        pb.clearContents()
        pb.setData(img.tiffRepresentation, forType: .tiff)
        check("paste-image-shell-is-text", !core.claudeActive && ImageInput.pasteAction(pb, claude: false) == .text)
        check("paste-image-claude-ctrl-v", ImageInput.pasteAction(pb, claude: true) == .controlV)
        // While a program reports OSC 7501, ⌘V of an image sends Ctrl+V (0x16) to it.
        // One program, as Claude is: what is in front of the shell counts, not the mark alone.
        try? "printf '\\033]7501;state=idle:app=claude-code\\007'; stty -icanon -echo -iexten; head -c 1 | od -An -tx1; stty sane\n".write(toFile: proj + "/marks.sh", atomically: true, encoding: .utf8)
        core.send("sh marks.sh\r")
        await waitUntil(5) { core.claudeActive }
        await sleep(0.3)
        let handled = core.interaction.paste(from: pb)
        let gotByte = await waitUntil(5) { self.lines(core).contains { $0.trimmingCharacters(in: .whitespaces) == "16" } }
        check("paste-image-sends-ctrl-v", handled && gotByte, ["claudeActive": core.claudeActive])
        await waitUntil(5) { !core.claudeActive }   // its program is gone
        check("claude-active-cleared-at-prompt", !core.claudeActive)
        check("paste-image-after-claude-is-text", !core.interaction.paste(from: pb), ["claudeActive": core.claudeActive])
        pb.clearContents()
        pb.setString("plain text", forType: .string)
        check("paste-text-unchanged", ImageInput.pasteAction(pb, claude: true) == .text)

        // 4. Drops: files → escaped paths; image data → a PNG in Caches/Luar/dropped.
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: foo) as NSURL, URL(fileURLWithPath: proj + "/with space/a.txt") as NSURL])
        let filesText = ImageInput.dropText(pb)
        check("drop-files", filesText == "\(foo) \(proj)/with\\ space/a.txt ", ["text": filesText ?? "nil"])
        _ = core.interaction.drop(pb)
        let typed = await waitUntil(3) { self.lines(core).last(where: { !$0.isEmpty })?.contains("with\\ space/a.txt") ?? false }
        check("drop-pastes-into-pty", typed)
        core.send("\u{15}")   // clear the prompt line
        pb.clearContents()
        pb.setData(img.tiffRepresentation, forType: .tiff)
        let imgText = ImageInput.dropText(pb) ?? ""
        let imgPath = imgText.trimmingCharacters(in: .whitespaces)
        let dropDir = ImageInput.cacheRoot.appendingPathComponent("dropped").path
        let isPNG = (try? Data(contentsOf: URL(fileURLWithPath: imgPath)).prefix(4)) == Data([0x89, 0x50, 0x4E, 0x47])
        check("drop-image-saves-png", imgPath.hasPrefix(dropDir) && isPNG, ["path": imgPath])
        try? fm.removeItem(atPath: imgPath)
        check("drop-accepts-types", ImageInput.canDrop(pb))

        _ = await terminateAndWait(core)
        return true
    }

    /// Claude Code receives a pasted clipboard image (via Ctrl+V) and a dropped image (via its path).
    /// Runs in a scratch folder (answering the trust dialog like `claude` mode). Sends no prompt.
    func runLinksClaude() async -> Bool {
        PtyHost.extraClaudeArgs = ["--model", "haiku"]
        let scratch = ProcessInfo.processInfo.environment["LUAR_LINKS_CWD"] ?? "/private/tmp/claude-502/links-claude"
        try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        let core = makeCore()
        core.start(Launch(kind: .claude(resume: nil), cwd: scratch, configDir: configDir))
        var ready = false
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            let text = core.visibleText()
            if rootHistory.contains("idle") || text.contains("for shortcuts") { ready = true; break }
            if text.contains("No, exit"), text.localizedCaseInsensitiveContains("trust") {
                // Move the ❯ selector onto "Yes" before Enter (the option order varies by build).
                let rows = text.split(separator: "\n").map(String.init)
                if let sel = rows.firstIndex(where: { $0.contains("❯") && ($0.contains("Yes") || $0.contains("No")) }),
                   let yes = rows.firstIndex(where: { $0.contains("Yes") }) {
                    core.send(sel == yes ? "\r" : yes > sel ? "\u{1b}[B" : "\u{1b}[A")
                    await sleep(0.6)
                    continue
                }
            }
            await sleep(0.2)
        }
        check("claude-ready", ready)
        guard ready else { log("visible", ["text": core.visibleText()]); return false }
        await sleep(1.5)
        check("claude-active", core.claudeActive)

        let img = NSImage(size: NSSize(width: 24, height: 24))
        img.lockFocus(); NSColor.systemTeal.setFill(); NSRect(x: 0, y: 0, width: 24, height: 24).fill(); img.unlockFocus()   // design-lint:allow self-test fixture

        // ⌘V with an image on the clipboard. Claude reads the real clipboard itself, so borrow it:
        // save every item, put the image there, restore as soon as Claude has it (or after 6 s).
        let general = NSPasteboard.general
        let saved: [NSPasteboardItem] = (general.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
        let savedCount = general.changeCount
        general.clearContents()
        // Like a ⌃⇧⌘4 screenshot: PNG and TIFF, no text.
        let tiff = img.tiffRepresentation
        general.setData(tiff.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }, forType: .png)
        general.setData(tiff, forType: .tiff)
        let handled = core.interaction.paste(from: general)
        let gotImage = await waitUntil(6) { core.visibleText().contains("[Image #1]") }
        general.clearContents()
        if !saved.isEmpty { general.writeObjects(saved) }
        log("clipboard-restored", ["items": saved.count, "changeCountBefore": savedCount])
        check("paste-image-into-claude", handled && gotImage)

        // Drop image data: saved as a PNG and its path pasted; Claude attaches it.
        let pb = NSPasteboard(name: NSPasteboard.Name("luar-links-claude-\(getpid())"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setData(img.tiffRepresentation, forType: .tiff)
        let dropped = core.interaction.drop(pb)
        let gotDrop = await waitUntil(6) { core.visibleText().contains("[Image #2]") }
        check("drop-image-into-claude", dropped && gotDrop)
        log("visible", ["text": core.visibleText()])
        check("png", await snapshot(core, "links-claude") != nil)

        // Clear the input and leave: Ctrl+U, then /exit.
        core.send("\u{15}")
        await sleep(0.3)
        await type(core, "/exit")
        await sleep(0.6)
        core.send("\r")
        _ = await waitUntil(20) { !core.claudeActive }
        _ = await terminateAndWait(core)
        return true
    }

    // MARK: Images (spec 9c.4 I2: kitty graphics, Unicode placeholders as Claude Code sends them)

    /// Kitty placeholder row/column diacritics (the first 128 of the protocol's table).
    static let kittyDiacritics: [UInt32] = [
        0x0305, 0x030D, 0x030E, 0x0310, 0x0312, 0x033D, 0x033E, 0x033F, 0x0346, 0x034A, 0x034B, 0x034C,
        0x0350, 0x0351, 0x0352, 0x0357, 0x035B, 0x0363, 0x0364, 0x0365, 0x0366, 0x0367, 0x0368, 0x0369,
        0x036A, 0x036B, 0x036C, 0x036D, 0x036E, 0x036F, 0x0483, 0x0484, 0x0485, 0x0486, 0x0487, 0x0592,
        0x0593, 0x0594, 0x0595, 0x0597, 0x0598, 0x0599, 0x059C, 0x059D, 0x059E, 0x059F, 0x05A0, 0x05A1,
        0x05A8, 0x05A9, 0x05AB, 0x05AC, 0x05AF, 0x05C4, 0x0610, 0x0611, 0x0612, 0x0613, 0x0614, 0x0615,
        0x0616, 0x0617, 0x0657, 0x0658, 0x0659, 0x065A, 0x065B, 0x065D, 0x065E, 0x06D6, 0x06D7, 0x06D8,
        0x06D9, 0x06DA, 0x06DB, 0x06DC, 0x06DF, 0x06E0, 0x06E1, 0x06E2, 0x06E4, 0x06E7, 0x06E8, 0x06EB,
        0x06EC, 0x0730, 0x0732, 0x0733, 0x0735, 0x0736, 0x073A, 0x073D, 0x073F, 0x0740, 0x0741, 0x0743,
        0x0745, 0x0747, 0x0749, 0x074A, 0x07EB, 0x07EC, 0x07ED, 0x07EE, 0x07EF, 0x07F0, 0x07F1, 0x07F3,
        0x0816, 0x0817, 0x0818, 0x0819, 0x081B, 0x081C, 0x081D, 0x081E, 0x081F, 0x0820, 0x0821, 0x0822,
        0x0823, 0x0825, 0x0826, 0x0827, 0x0829, 0x082A, 0x082B, 0x082C,
    ]

    /// The colour of image cell (row, col) in the test pictures: R and G carry row and column mod 8,
    /// B carries row / 8 mod 4 and is always ≥ 128, so "picture or background" is B alone.
    nonisolated static func imageCode(_ row: Int, _ col: Int) -> (UInt8, UInt8, UInt8) {
        (UInt8(24 + (row % 8) * 32), UInt8(24 + (col % 8) * 32), UInt8(144 + ((row / 8) % 4) * 32))
    }

    /// The 256 test colours as this renderer draws them (colour management shifts them a little),
    /// measured from a palette picture; index `paletteIndex(row, col)`.
    var measuredPalette: [(Int, Int, Int)] = []

    static func paletteIndex(_ row: Int, _ col: Int) -> Int { (row % 8) * 32 + (col % 8) * 4 + (row / 8) % 4 }

    /// The palette picture: 32 x 8 cells, cell (r, c) in the colour of palette index r * 32 + c.
    nonisolated static func paletteCode(_ r: Int, _ c: Int) -> (UInt8, UInt8, UInt8) {
        (UInt8(24 + r * 32), UInt8(24 + (c / 4) * 32), UInt8(144 + (c % 4) * 32))
    }

    /// True when the cell shows picture cell (row, col): its colour is nearest to that palette entry.
    func cellShows(_ got: (Int, Int, Int)?, row: Int, col: Int) -> Bool {
        guard let got, measuredPalette.count == 256 else { return false }
        var best = -1, bestD = Int.max
        for (k, p) in measuredPalette.enumerated() {
            let d = (p.0 - got.0) * (p.0 - got.0) + (p.1 - got.1) * (p.1 - got.1) + (p.2 - got.2) * (p.2 - got.2)
            if d < bestD { bestD = d; best = k }
        }
        return best == Self.paletteIndex(row, col) && bestD < 300
    }

    /// A picture of `cols` x `rows` cells of `cw` x `ch` pixels, one solid colour per cell, as PNG or JPEG.
    @discardableResult
    func writeTestImage(_ path: String, cols: Int, rows: Int, cw: Int, ch: Int, jpeg: Bool = false,
                        code: (Int, Int) -> (UInt8, UInt8, UInt8) = SelfTestHarness.imageCode) -> Bool {
        let w = cols * cw, h = rows * ch
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let c = code(y / ch, x / cw)
                let i = (y * w + x) * 4
                px[i] = c.0; px[i + 1] = c.1; px[i + 2] = c.2
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                         (jpeg ? "public.jpeg" : "public.png") as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(dest, image, (jpeg ? [kCGImageDestinationLossyCompressionQuality: 1.0] : [:]) as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    /// What Claude Code sends for a picture: one `a=T,U=1,t=f` command, then `rows` lines of U+10EEEE
    /// cells with the image id in the foreground colour, row (and column 0) diacritics on the first cell.
    static func kittyPicture(id: UInt32, path: String, cols: Int, rows: Int, quiet: Int = 2) -> String {
        let b64 = Data(path.utf8).base64EncodedString()
        var s = "\u{1b}_Ga=T,U=1,q=\(quiet),f=100,t=f,i=\(id),c=\(cols),r=\(rows);\(b64)\u{1b}\\"
        let fg = "\u{1b}[38;2;\((id >> 16) & 0xFF);\((id >> 8) & 0xFF);\(id & 0xFF)m"
        let base = String(UnicodeScalar(0x10EEEE)!)
        for r in 0..<rows {
            let mark = String(UnicodeScalar(kittyDiacritics[r])!)
            var line = fg + base + mark + String(UnicodeScalar(kittyDiacritics[0])!)
            for _ in 1..<cols { line += base + mark }
            s += line + "\u{1b}[39m\r\n"
        }
        return s
    }

    /// The terminal drawn with CoreGraphics into a bitmap (row 0 at the top), also saved as a PNG.
    func captureTerminal(_ core: SwiftTermCore, _ name: String) async -> NSBitmapImageRep? {
        let term = core.terminalView
        let wasMetal = term.isUsingMetalRenderer
        if wasMetal { try? term.setUseMetal(false) }
        defer { if wasMetal { try? term.setUseMetal(true) } }
        let prev = term.suspendsRenderingWhenNotVisible
        term.suspendsRenderingWhenNotVisible = false
        defer { term.suspendsRenderingWhenNotVisible = prev }
        term.requestRedraw()
        term.needsDisplay = true
        await sleep(0.35)
        term.displayIfNeeded()
        let rect = term.bounds
        guard rect.width > 0, let raw = term.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        term.cacheDisplay(in: rect, to: raw)
        // The background lives on SwiftTerm's layer, which cacheDisplay skips: composite onto it.
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: raw.pixelsWide, pixelsHigh: raw.pixelsHigh,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let full = NSRect(x: 0, y: 0, width: raw.pixelsWide, height: raw.pixelsHigh)
        term.nativeBackgroundColor.setFill()
        full.fill()
        raw.draw(in: full, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: Self.screensDir + "/i2-\(name).png"))
        }
        return rep
    }

    struct CellGrid { var cw: CGFloat; var ch: CGFloat; var scale: CGFloat }

    func cellGrid(_ core: SwiftTermCore, _ rep: NSBitmapImageRep) -> CellGrid {
        let size = core.interaction.cellSize
        return CellGrid(cw: size.width, ch: size.height, scale: CGFloat(rep.pixelsWide) / max(1, core.terminalView.bounds.width))
    }

    /// The colour at the centre of a screen cell.
    func cellColor(_ rep: NSBitmapImageRep, _ g: CellGrid, row: Int, col: Int) -> (Int, Int, Int)? {
        let x = Int(((CGFloat(col) + 0.5) * g.cw * g.scale).rounded(.down))
        let y = Int(((CGFloat(row) + 0.5) * g.ch * g.scale).rounded(.down))
        guard x >= 0, y >= 0, x < rep.pixelsWide, y < rep.pixelsHigh, let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return nil }
        return (Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }

    /// Cells of a picture that show the wrong slice (or nothing). `rowAt(screenRow)` gives the picture
    /// row a screen row should show, or nil for rows outside the picture.
    func pictureMismatches(_ rep: NSBitmapImageRep, _ g: CellGrid, screenRows: Int, cols: Int,
                           rowAt: (Int) -> Int?) -> (bad: Int, total: Int, firstBad: [String]) {
        var bad = 0, total = 0, first: [String] = []
        for s in 0..<screenRows {
            guard let ir = rowAt(s) else { continue }
            for c in 0..<cols {
                total += 1
                guard cellShows(cellColor(rep, g, row: s, col: c), row: ir, col: c) else {
                    bad += 1
                    if first.count < 6 {
                        let got = cellColor(rep, g, row: s, col: c)
                        first.append("s\(s)/r\(ir)/c\(c) got \(got.map { "\($0.0),\($0.1),\($0.2)" } ?? "-")")
                    }
                    continue
                }
            }
        }
        return (bad, total, first)
    }

    /// Screen cells in `rows` x `cols` that show any picture (blue channel of the test colours).
    func pictureCells(_ rep: NSBitmapImageRep, _ g: CellGrid, rows: Range<Int>, cols: Range<Int>) -> Int {
        var n = 0
        for s in rows { for c in cols { if let got = cellColor(rep, g, row: s, col: c), got.2 >= 100 { n += 1 } } }
        return n
    }

    struct TermState { var cols: Int; var rows: Int; var yDisp: Int; var cursorAbs: Int }

    func termState(_ t: Terminal) -> TermState {
        t.terminalLock.withLock {
            // Only read while the view is at the bottom (right after output), where yDisp is yBase.
            TermState(cols: t.cols, rows: t.rows, yDisp: t.buffer.yDisp, cursorAbs: t.buffer.yDisp + t.buffer.y)
        }
    }

    func runImages() async -> Bool {
        let core = makeCore()
        let term = core.terminalView
        await sleep(0.8)
        guard let t = term.marks.terminal else { check("terminal", false); return false }
        let dir = NSTemporaryDirectory() + "luar-i2-selftest-\(getpid())"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        guard let cellPx = term.cellSizeInPixels(source: t) else { check("cell-size", false); return false }
        let cw = cellPx.width, ch = cellPx.height
        var st = termState(t)
        log("grid", ["cols": st.cols, "rows": st.rows, "cellPx": "\(cw)x\(ch)", "metal": term.isUsingMetalRenderer])
        func feed(_ s: String) async { term.feed(text: s); await sleep(0.05) }

        // 0. Measure the 256 test colours as drawn.
        await feed("\u{1b}[H\u{1b}[2J\u{1b}[3J")
        writeTestImage(dir + "/palette.png", cols: 32, rows: 8, cw: cw, ch: ch, code: Self.paletteCode)
        await feed(Self.kittyPicture(id: 0x090001, path: dir + "/palette.png", cols: 32, rows: 8))
        guard let rep0 = await captureTerminal(core, "palette") else { check("capture", false); return false }
        let g0 = cellGrid(core, rep0)
        measuredPalette = (0..<256).compactMap { k in cellColor(rep0, g0, row: k / 32, col: k % 32) }
        check("palette", measuredPalette.count == 256 && measuredPalette.allSatisfy { $0.2 >= 100 },
              ["first": measuredPalette.prefix(3).map { "\($0.0),\($0.1),\($0.2)" }])

        // 1. t=f: a PNG and a JPEG show; refused files never block and never show.
        await feed("\u{1b}[H\u{1b}[2J\u{1b}[3J")
        writeTestImage(dir + "/small.png", cols: 10, rows: 4, cw: cw, ch: ch)
        writeTestImage(dir + "/small.jpg", cols: 10, rows: 4, cw: cw, ch: ch, jpeg: true)
        await feed(Self.kittyPicture(id: 0x0A0001, path: dir + "/small.png", cols: 10, rows: 4))
        await feed(Self.kittyPicture(id: 0x0A0002, path: dir + "/small.jpg", cols: 10, rows: 4))
        // Refused: text named .png, a directory, a FIFO (must not block), a device, a symlink to a
        // device, a PNG over 20 MB, a relative path, and raw pixels by file.
        try? "not a picture".write(toFile: dir + "/text.png", atomically: true, encoding: .utf8)
        mkfifo(dir + "/fifo.png", 0o600)
        try? FileManager.default.createSymbolicLink(atPath: dir + "/zero.png", withDestinationPath: "/dev/zero")
        if let big = FileHandle(forWritingAtPath: { FileManager.default.createFile(atPath: dir + "/big.png", contents: try? Data(contentsOf: URL(fileURLWithPath: dir + "/small.png"))); return dir + "/big.png" }()) {
            big.truncateFile(atOffset: 21 * 1024 * 1024); big.closeFile()
        }
        try? Data(repeating: 200, count: cw * ch * 4 * 10).write(to: URL(fileURLWithPath: dir + "/raw.rgba"))
        let refused: [(String, String)] = [("text", dir + "/text.png"), ("dir", dir), ("fifo", dir + "/fifo.png"),
                                           ("dev", "/dev/zero"), ("symlink-dev", dir + "/zero.png"),
                                           ("big", dir + "/big.png"), ("relative", "small.png")]
        let t0 = Date()
        for (i, r) in refused.enumerated() {
            await feed(Self.kittyPicture(id: UInt32(0x0B0001 + i), path: r.1, cols: 10, rows: 1))
        }
        let rawB64 = Data((dir + "/raw.rgba").utf8).base64EncodedString()
        await feed("\u{1b}_Ga=T,U=1,q=2,f=32,s=\(10 * cw),v=\(ch),t=f,i=\(0x0B0010),c=10,r=1;\(rawB64)\u{1b}\\")
        await feed(Self.kittyPicture(id: 0x0B0010, path: "", cols: 10, rows: 1).components(separatedBy: "\u{1b}\\").last ?? "")
        let refuseSeconds = Date().timeIntervalSince(t0)
        await feed("after-refusals\r\n")
        guard let rep1 = await captureTerminal(core, "tfile") else { check("capture", false); return false }
        let g = cellGrid(core, rep1)
        let png = pictureMismatches(rep1, g, screenRows: 4, cols: 10) { $0 }
        let jpg = pictureMismatches(rep1, g, screenRows: 8, cols: 10) { $0 >= 4 ? $0 - 4 : nil }
        check("tfile-png", png.bad == 0, ["bad": png.bad, "of": png.total, "first": png.firstBad])
        check("tfile-jpeg", jpg.bad == 0, ["bad": jpg.bad, "of": jpg.total, "first": jpg.firstBad])
        let refusedShown = pictureCells(rep1, g, rows: 8..<(8 + refused.count + 1), cols: 0..<10)
        check("tfile-refused", refusedShown == 0 && refuseSeconds < 3 && lines(core).contains("after-refusals"),
              ["cellsShown": refusedShown, "seconds": (refuseSeconds * 1000).rounded() / 1000])

        // 2. A tall picture (100 rows: rows 54+ carry Arabic and Syriac diacritics) draws unmirrored
        //    and without a seam, at the bottom of the screen and scrolled to its top.
        await feed("\u{1b}[H\u{1b}[2J\u{1b}[3J")
        st = termState(t)
        let tallCols = min(st.cols - 4, 60), tallRows = 100
        writeTestImage(dir + "/tall.png", cols: tallCols, rows: tallRows, cw: cw, ch: ch)
        let tallStart = termState(t).cursorAbs
        await feed(Self.kittyPicture(id: 0x0C0001, path: dir + "/tall.png", cols: tallCols, rows: tallRows))
        await feed("below-the-picture\r\n")
        st = termState(t)
        log("tall", ["start": tallStart, "yDisp": st.yDisp, "cursorAbs": st.cursorAbs, "cols": tallCols])
        guard let rep2 = await captureTerminal(core, "tall-bottom") else { check("capture", false); return false }
        let yDispBottom = st.yDisp
        let tallBottom = pictureMismatches(rep2, cellGrid(core, rep2), screenRows: st.rows, cols: tallCols) { s in
            let ir = yDispBottom + s - tallStart; return ir >= 0 && ir < tallRows ? ir : nil
        }
        term.scrollTo(row: tallStart)
        await sleep(0.2)
        let yDispTop = termState(t).yDisp
        guard let rep3 = await captureTerminal(core, "tall-top") else { check("capture", false); return false }
        let tallTop = pictureMismatches(rep3, cellGrid(core, rep3), screenRows: st.rows, cols: tallCols) { s in
            let ir = yDispTop + s - tallStart; return ir >= 0 && ir < tallRows ? ir : nil
        }
        term.scrollTo(row: tallStart + 40)
        await sleep(0.2)
        let yDispMid = termState(t).yDisp
        guard let rep4 = await captureTerminal(core, "tall-middle") else { check("capture", false); return false }
        let tallMid = pictureMismatches(rep4, cellGrid(core, rep4), screenRows: st.rows, cols: tallCols) { s in
            let ir = yDispMid + s - tallStart; return ir >= 0 && ir < tallRows ? ir : nil
        }
        check("tall-unmirrored", tallBottom.bad == 0 && tallTop.bad == 0 && tallMid.bad == 0,
              ["bottom": "\(tallBottom.bad)/\(tallBottom.total)", "top": "\(tallTop.bad)/\(tallTop.total)",
               "middle": "\(tallMid.bad)/\(tallMid.total)",
               "first": tallBottom.firstBad + tallMid.firstBad + tallTop.firstBad])
        term.scroll(toPosition: 1)
        await sleep(0.2)

        // 2b. Pixel-exact: a line drawing (1 px lines, a diagonal) 80 rows tall, one image pixel per
        //     device pixel. Any seam, shift or mirrored slice shows as mismatched pixels.
        let pxCols = min(st.cols - 4, 60), pxRows = 80
        let wpx = pxCols * cw, hpx = pxRows * ch
        func ink(_ x: Int, _ y: Int) -> Bool { x % 37 == 0 || y % 23 == 0 || (x + 2 * y) % 101 == 0 || x == wpx - 1 || y == hpx - 1 }
        do {
            var raw = [UInt8](repeating: 255, count: wpx * hpx * 4)
            for y in 0..<hpx { for x in 0..<wpx where ink(x, y) { let i = (y * wpx + x) * 4; raw[i] = 0; raw[i + 1] = 0; raw[i + 2] = 0 } }
            if let provider = CGDataProvider(data: Data(raw) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
               let image = CGImage(width: wpx, height: hpx, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: wpx * 4, space: space,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                                   decode: nil, shouldInterpolate: false, intent: .defaultIntent),
               let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir + "/lines.png") as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, image, nil)
                CGImageDestinationFinalize(dest)
            }
        }
        await feed("\u{1b}[H\u{1b}[2J\u{1b}[3J")
        let linesStart = termState(t).cursorAbs
        await feed(Self.kittyPicture(id: 0x0C0002, path: dir + "/lines.png", cols: pxCols, rows: pxRows))
        await feed("below-the-lines\r\n")
        var pixelBad = 0, pixelTotal = 0, badRows = Set<Int>()
        for (name, target) in [("bottom", nil), ("top", linesStart), ("middle", linesStart + 30)] as [(String, Int?)] {
            if let target { term.scrollTo(row: target) } else { term.scroll(toPosition: 1) }
            await sleep(0.2)
            let yd = t.terminalLock.withLock { t.buffer.yDisp }
            guard let rep = await captureTerminal(core, "lines-\(name)"), rep.pixelsWide >= wpx else { check("capture", false); return false }
            let g = cellGrid(core, rep)
            let rowPx = Int((g.ch * g.scale).rounded()), colPx = Int((g.cw * g.scale).rounded())
            guard rowPx == ch, colPx == cw else { check("pixel-grid", false, ["rowPx": rowPx, "colPx": colPx]); break }
            for sRow in 0..<st.rows {
                let ir = yd + sRow - linesStart
                guard ir >= 0, ir < pxRows else { continue }
                for dy in 0..<ch {
                    let y = ir * ch + dy, py = sRow * ch + dy
                    guard py < rep.pixelsHigh else { continue }
                    for x in 0..<wpx {
                        guard let c = rep.colorAt(x: x, y: py) else { continue }
                        pixelTotal += 1
                        if (c.brightnessComponent < 0.5) != ink(x, y) { pixelBad += 1; badRows.insert(ir) }
                    }
                }
            }
        }
        check("tall-pixel-exact", pixelBad == 0 && pixelTotal > 0,
              ["bad": pixelBad, "of": pixelTotal, "rows": badRows.sorted().prefix(12).map { $0 }])
        term.scroll(toPosition: 1)
        await sleep(0.2)
        await feed("\u{1b}[H\u{1b}[2J\u{1b}[3J")
        await feed(Self.kittyPicture(id: 0x0C0001, path: dir + "/tall.png", cols: tallCols, rows: tallRows))
        await feed("below-the-picture\r\n")

        // 3. Resize: narrower than the picture, then back. Placeholder rows are cut at the edge, never
        //    wrapped into duplicate slices; the text below keeps its place.
        guard let w = window else { return false }
        let wide = w.frame
        w.setFrame(NSRect(x: wide.minX, y: wide.minY, width: wide.width * 0.35, height: wide.height), display: true)
        await sleep(0.6)
        st = termState(t)
        let narrowCols = min(tallCols, st.cols)
        guard let rep5 = await captureTerminal(core, "resize-narrow") else { check("capture", false); return false }
        let yDispNarrow = st.yDisp
        let narrow = pictureMismatches(rep5, cellGrid(core, rep5), screenRows: st.rows, cols: min(tallCols, st.cols)) { s in
            let ir = yDispNarrow + s - tallStart; return ir >= 0 && ir < tallRows ? ir : nil
        }
        let belowNarrow = lines(core).firstIndex(of: "below-the-picture")
        check("resize-narrow", narrow.bad == 0 && belowNarrow == tallStart + tallRows - yDispNarrow,
              ["cols": st.cols, "bad": narrow.bad, "of": narrow.total, "first": narrow.firstBad,
               "belowRow": belowNarrow ?? -1, "expected": tallStart + tallRows - yDispNarrow])
        w.setFrame(wide, display: true)
        await sleep(0.6)
        st = termState(t)
        guard let rep6 = await captureTerminal(core, "resize-wide") else { check("capture", false); return false }
        let yDispWide = st.yDisp
        let g6 = cellGrid(core, rep6)
        let back = pictureMismatches(rep6, g6, screenRows: st.rows, cols: narrowCols) { s in
            let ir = yDispWide + s - tallStart; return ir >= 0 && ir < tallRows ? ir : nil
        }
        // Rows cut while narrow stay cut: no stale or duplicated slices beyond the cut.
        var strays = 0
        for s in 0..<st.rows {
            let ir = yDispWide + s - tallStart
            guard ir >= 0, ir < tallRows else { continue }
            for c in narrowCols..<st.cols {
                guard let got = cellColor(rep6, g6, row: s, col: c), got.2 >= 100 else { continue }
                if !cellShows(got, row: ir, col: c) { strays += 1 }
            }
        }
        check("resize-wide", back.bad == 0 && strays == 0 && lines(core).contains("below-the-picture"),
              ["bad": back.bad, "of": back.total, "strays": strays, "first": back.firstBad])

        // 4. A direct (non-placeholder) placement follows its line when the text above it re-wraps.
        await feed("\u{1b}[H\u{1b}[2J\u{1b}[3J")
        let long = String(repeating: "wrap-me ", count: 13)   // 104 columns: one line wide, three narrow
        await feed(long + "\r\n" + long + "\r\n" + long + "\r\nanchor-above\r\n")
        await feed("\u{1b}_Ga=T,q=2,f=100,t=f,i=\(0x0D0001),c=10,r=4;\(Data((dir + "/small.png").utf8).base64EncodedString())\u{1b}\\")
        await feed("\r\nafter-direct\r\n")
        func directCheck(_ name: String) async -> (bad: Int, total: Int, first: [String], anchor: Int) {
            guard let rep = await captureTerminal(core, name) else { return (-1, 0, [], -1) }
            let anchor = lines(core).firstIndex(of: "anchor-above") ?? -10
            let r = pictureMismatches(rep, cellGrid(core, rep), screenRows: termState(t).rows, cols: 10) { s in
                s > anchor && s <= anchor + 4 ? s - anchor - 1 : nil
            }
            return (r.bad, r.total, r.firstBad, anchor)
        }
        let d0 = await directCheck("direct-wide")
        w.setFrame(NSRect(x: wide.minX, y: wide.minY, width: wide.width * 0.35, height: wide.height), display: true)
        await sleep(0.6)
        let d1 = await directCheck("direct-narrow")
        w.setFrame(wide, display: true)
        await sleep(0.6)
        let d2 = await directCheck("direct-wide-again")
        check("resize-direct", d0.bad == 0 && d1.bad == 0 && d2.bad == 0 && d0.total == 40 && d1.total == 40 && d2.total == 40
              && d1.anchor == d0.anchor + 6,
              ["wide": "\(d0.bad)/\(d0.total)@\(d0.anchor)", "narrow": "\(d1.bad)/\(d1.total)@\(d1.anchor)",
               "again": "\(d2.bad)/\(d2.total)@\(d2.anchor)", "first": d0.first + d1.first + d2.first])

        // 5. Memory (kitty-image-memory).
        func stats() -> KittyGraphicsMemoryStats? { core.kittyMemoryStats() }
        func statsDict(_ s: KittyGraphicsMemoryStats?) -> [String: Any] {
            guard let s else { return [:] }
            return ["images": s.images, "resident": s.residentImages, "residentMB": Double(s.residentBytes / 10_000) / 100,
                    "released": s.releasedImages, "unavailable": s.unavailableImages, "encodedKB": s.encodedSourceBytes / 1024]
        }
        await feed("\u{1b}[H\u{1b}[2J\u{1b}[3J")
        // 5a. A 4x picture placed in 20 x 6 cells is decoded at the cells' size, not its own.
        writeTestImage(dir + "/big4x.png", cols: 20 * 4, rows: 6 * 4, cw: cw, ch: ch)
        let residentBefore = stats()?.residentBytes ?? 0
        await feed(Self.kittyPicture(id: 0x0E0001, path: dir + "/big4x.png", cols: 20, rows: 6))
        let s5a = stats()
        let added = (s5a?.residentBytes ?? 0) - residentBefore
        let fullBytes = 20 * 4 * cw * 6 * 4 * ch * 4, placedBytes = 20 * cw * 6 * ch * 4
        check("memory-downscale", added > 0 && added <= placedBytes * 11 / 10,
              statsDict(s5a).merging(["fullMB": fullBytes / 1_000_000, "placedMB": Double(placedBytes / 10_000) / 100,
                                      "addedMB": Double(added / 10_000) / 100]) { a, _ in a })
        // 5b. Off screen for the grace period: pixels released, nothing deleted.
        writeTestImage(dir + "/away.png", cols: 30, rows: 8, cw: cw, ch: ch)
        await feed("\u{1b}[H\u{1b}[2J\u{1b}[3J")
        let awayStart = termState(t).cursorAbs
        await feed(Self.kittyPicture(id: 0x0E0002, path: dir + "/away.png", cols: 30, rows: 8))
        _ = await captureTerminal(core, "away-shown")
        await feed(String(repeating: "scrolling the picture away\r\n", count: st.rows + 10))
        _ = await captureTerminal(core, "away-gone")
        // Every picture is off screen now (clearing keeps virtual placements, so the earlier ones
        // are still stored): after the grace period none holds pixels, and none was deleted.
        let storedBefore = stats()?.images ?? 0
        let graceOK = await waitUntil(8) { (stats()?.residentImages ?? 1) == 0 }
        let s5b = stats()
        check("memory-offscreen-release", graceOK && s5b?.images == storedBefore && s5b?.residentBytes == 0, statsDict(s5b))
        // 5c. Scrolled back: decoded again in the background, drawn correctly.
        term.scrollTo(row: awayStart)
        _ = await captureTerminal(core, "away-back-first")
        let redecoded = await waitUntil(5) { (stats()?.residentImages ?? 0) >= 1 }
        await sleep(0.3)
        let yBack = t.terminalLock.withLock { t.buffer.yDisp }
        guard let rep7 = await captureTerminal(core, "away-back") else { check("capture", false); return false }
        let back7 = pictureMismatches(rep7, cellGrid(core, rep7), screenRows: st.rows, cols: 30) { s in
            let ir = yBack + s - awayStart; return ir >= 0 && ir < 8 ? ir : nil
        }
        check("memory-redecode", redecoded && back7.bad == 0 && back7.total == 240,
              statsDict(stats()).merging(["bad": back7.bad, "of": back7.total, "first": back7.firstBad]) { a, _ in a })
        term.scroll(toPosition: 1)
        await sleep(0.2)
        // 5d. Released, then the file changes: never the wrong picture, a placeholder instead.
        let releasedNow = core.releaseKittyImageMemory(all: true)
        writeTestImage(dir + "/away.png", cols: 30, rows: 8, cw: cw, ch: ch, code: { _, _ in (250, 20, 20) })
        term.scrollTo(row: awayStart)
        _ = await captureTerminal(core, "away-changed-first")
        _ = await waitUntil(5) { (stats()?.unavailableImages ?? 0) >= 1 }
        await sleep(0.3)
        guard let rep8 = await captureTerminal(core, "away-changed") else { check("capture", false); return false }
        let g8 = cellGrid(core, rep8)
        let yChanged = t.terminalLock.withLock { t.buffer.yDisp }
        var redCells = 0, codeCells = 0, greyCells = 0, oldSamples: [String] = []
        for sRow in 0..<st.rows where (yChanged + sRow - awayStart) >= 0 && (yChanged + sRow - awayStart) < 8 {
            for c in 0..<30 {
                guard let got = cellColor(rep8, g8, row: sRow, col: c) else { continue }
                if got.0 > 180 && got.1 < 90 { redCells += 1 }
                let neutral = max(got.0, got.1, got.2) - min(got.0, got.1, got.2) <= 12
                if neutral && got.0 > 20 { greyCells += 1 }
                if !neutral, cellShows(got, row: yChanged + sRow - awayStart, col: c) {
                    codeCells += 1
                    if oldSamples.count < 4 { oldSamples.append("s\(sRow)c\(c):\(got.0),\(got.1),\(got.2)") }
                }
            }
        }
        let s5d = stats()
        check("memory-changed-file-placeholder", releasedNow > 0 && (s5d?.unavailableImages ?? 0) >= 1 && redCells == 0 && codeCells == 0 && greyCells > 200,
              statsDict(s5d).merging(["redCells": redCells, "oldCells": codeCells, "old": oldSamples, "placeholderCells": greyCells, "releasedBytes": releasedNow]) { a, _ in a })
        term.scroll(toPosition: 1)
        await sleep(0.2)
        // 5e. Many pictures: the decoded total stays under the 32 MB cap and none is lost.
        await feed("\u{1b}[H\u{1b}[2J\u{1b}[3J")
        let imagesBeforeMany = stats()?.images ?? 0
        let manyCols = min(st.cols - 4, 60), manyRows = 24
        var manyStarts: [Int] = []
        for i in 0..<12 {
            writeTestImage(dir + "/many\(i).png", cols: manyCols, rows: manyRows, cw: cw, ch: ch)
            manyStarts.append(termState(t).cursorAbs)
            await feed(Self.kittyPicture(id: UInt32(0x0F0001 + i), path: dir + "/many\(i).png", cols: manyCols, rows: manyRows))
        }
        await feed("after-many\r\n")
        _ = await captureTerminal(core, "many-bottom")
        let s5e = stats()
        let capOK = (s5e?.residentBytes ?? .max) <= 32_000_000 + manyCols * cw * manyRows * ch * 4
        // Scroll to the first one: it comes back intact.
        term.scrollTo(row: manyStarts[0])
        _ = await captureTerminal(core, "many-first-loading")
        await sleep(0.8)
        let yMany = t.terminalLock.withLock { t.buffer.yDisp }
        guard let rep9 = await captureTerminal(core, "many-first") else { check("capture", false); return false }
        let first9 = pictureMismatches(rep9, cellGrid(core, rep9), screenRows: st.rows, cols: manyCols) { s in
            let ir = yMany + s - manyStarts[0]; return ir >= 0 && ir < manyRows ? ir : nil
        }
        check("memory-cap-many", capOK && s5e?.images == imagesBeforeMany + 12 && first9.bad == 0 && first9.total > 0,
              statsDict(s5e).merging(["bad": first9.bad, "of": first9.total, "first": first9.firstBad,
                                      "afterScroll": statsDict(stats())]) { a, _ in a })
        term.scroll(toPosition: 1)
        return true
    }

    // MARK: Theme for the tests (the app builds its own from DesignTokens)

    static let theme: TerminalTheme = {
        func hex(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,   // design-lint:allow self-test fixture
                    blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)   // design-lint:allow self-test fixture
        let ansi: [UInt32] = [0x1C1C1F, 0xF0616D, 0x4FCB8B, 0xE8B34B, 0x5B9DF5, 0xC17BF0, 0x47C6D6, 0xC9C9CF,
                              0x55555C, 0xFF7A85, 0x6EE3A4, 0xFFCB66, 0x7DB3FF, 0xD69BFF, 0x6EDCEA, 0xF4F4F6]
        return TerminalTheme(font: font, background: hex(0x0B0B0C), foreground: hex(0xEDEDEF),
                             cursor: hex(0xEDEDEF), selection: hex(0x2B3A55), ansi: ansi.map(hex))
    }()
}
#endif
