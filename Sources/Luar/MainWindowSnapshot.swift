import AppKit
import SwiftTerm

// The window drawn to a PNG (from MainWindow.swift): `--window-png`, `--demo` and its sample output.

extension MainWindowController {
    // MARK: Screenshots (--window-png)

    /// Two fake tabs: plain shells printing Claude-like output, no real Claude.
    func loadDemo() {
        let found = AccountDiscovery.discover()
        let primary = found.first ?? Account(index: 1, name: "nora", dir: Paths.home.appendingPathComponent(".claude"), isPrimary: true)
        let second = found.count > 1 ? found[1]
            : Account(index: 2, name: "claude", dir: Paths.accountsDir.appendingPathComponent("claude"), isPrimary: false)
        let repo = FileManager.default.currentDirectoryPath
        for (i, sample) in DemoOutput.samples.enumerated() {
            let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mochi-demo-\(i).txt")
            try? sample.write(to: file, atomically: true, encoding: .utf8)
            let tab = tabs.open(Launch(kind: .shell, cwd: repo, configDir: nil), account: i == 0 ? second : primary, theme: theme)
            tab.poseAsClaude = true
            tab.core.send("clear; cat '\(file.path)'; read -rs\r")
        }
        tabs.select(tabs.tabs.first?.id)
    }

    /// The demo's titles and states, set last so nothing the shells report overrides them.
    func poseDemo() {
        guard tabs.tabs.count >= 2 else { return }
        tabs.tabs[0].title = "Mochi terminal window"
        tabs.tabs[0].claudeState = .working
        tabs.tabs[1].title = "Garden opening video"
        tabs.tabs[1].attention = true
        sync()
    }

    /// Renders the whole window, titlebar buttons included, without Screen Recording permission.
    /// `--launcher` also opens the ⌘N overlay.
    /// SwiftTerm stops drawing while its window isn't visible and cacheDisplay then paints its last
    /// frame (compat-notes.md), so the window is shown off screen with that suspension switched off.
    static func snapshot(to path: String, dark: Bool?, demo: Bool) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if let dark { app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua) }
        app.finishLaunching()
        DT.registerFonts()

        let wc = MainWindowController.shared
        guard let window = wc.window as? MochiWindow else { exit(1) }
        window.snapshotMode = true
        window.setFrameAutosaveName("")
        // --split (R8): the two demo tabs side by side, side panel hidden, wide enough for 80 columns each.
        let split = demo && CommandLine.arguments.contains("--split")
        window.setFrame(NSRect(x: -4000, y: -4000, width: split ? 1680 : 1280, height: split ? 940 : 800), display: false)
        // The new look: `--size 1440x900`, `--sample normal|busy` (the prototype's sidebar), `--inbox`, `--folded`.
        if let akari = wc.akari {
            window.setFrame(NSRect(origin: NSPoint(x: -4000, y: -4000), size: AkariSidePreview.size(NSSize(width: 1440, height: 900))), display: false)
            if let s = AkariSidePreview.value("--sample") { akari.sample = SideSample.make(busy: s == "busy") }
            if CommandLine.arguments.contains("--inbox") { akari.sidebar.setStyle(.inbox, animated: false) }
            if CommandLine.arguments.contains("--folded") { akari.fold(true) }
        }
        if demo { wc.loadDemo() }
        // The new pane (second demo tab) is focused, as after ⌘D. Set up before the window shows: a
        // focus change after the terminals have drawn leaves the off-screen capture with a stale frame.
        if split, wc.tabs.tabs.count >= 2 {
            // Through the pane, so the header's toggle loses its selected wash too (review r1 P2-5).
            wc.pane.setInspectorShown(false, remember: false)
            wc.stage.insertPane(tabID: wc.tabs.tabs[1].id, axis: .columns)
            wc.tabs.select(wc.tabs.tabs[1].id)
        }
        // R5 title-bar shots: `--panel <id|none>` sets the side panel, `--panel-clicks files,files` clicks the
        // title bar's page icons in order, `--sidebar-collapsed` hides the sidebar.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--panel"), i + 1 < args.count {
            if args[i + 1] == "none" { wc.pane.setInspectorShown(false, remember: false) } else {
                wc.pane.sidePanel.show(args[i + 1])
                wc.pane.setInspectorShown(true, remember: false)
            }
        }
        if let i = args.firstIndex(of: "--panel-clicks"), i + 1 < args.count {
            for id in args[i + 1].split(separator: ",") {
                // Felt performance (9b.6): the click's own turn, including layout and drawing the window.
                let t0 = CACurrentMediaTime()
                wc.panelTabClicked(String(id))
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                FileHandle.standardError.write(String(format: "panel click %@ %.1f ms\n", String(id), (CACurrentMediaTime() - t0) * 1000).data(using: .utf8)!)
            }
        }
        if args.contains("--sidebar-collapsed") { if let a = wc.akari { a.fold(true) } else { wc.sidebarItem.isCollapsed = true } }
        wc.isOpen = true
        window.orderFrontRegardless()
        wc.sync()
        wc.alignToTrafficLights()
        for view in terminalViews(in: window.contentView) { view.suspendsRenderingWhenNotVisible = false }
        // ~2 s, longer for a slow login shell: wait until the demo text is on screen (up to 10 s).
        let deadline = Date().addingTimeInterval(30)
        let start = Date()
        repeat {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline && (Date().timeIntervalSince(start) < 2
                 || (demo && !wc.tabs.tabs.allSatisfy { $0.core.visibleText().contains("bypass permissions") }))
        if demo { wc.poseDemo() }
        // `--keys opt+cmd+i,opt+cmd+3`: menu shortcuts through the real main menu (key equivalents and validation).
        if let i = args.firstIndex(of: "--keys"), i + 1 < args.count {
            NSApp.mainMenu = MainMenu.make()
            // Off screen the window is never really key, so nil-targeted items would find no responder chain.
            for top in NSApp.mainMenu?.items ?? [] {
                for item in top.submenu?.items ?? [] where item.action.map({ wc.responds(to: $0) }) == true { item.target = wc }
            }
            for chord in args[i + 1].split(separator: ",") {
                var parts = chord.split(separator: "+").map(String.init)
                let named = ["left": NSLeftArrowFunctionKey, "right": NSRightArrowFunctionKey, "down": NSDownArrowFunctionKey, "up": NSUpArrowFunctionKey]
                let raw = parts.popLast() ?? ""
                let key = named[raw].flatMap { UnicodeScalar($0).map { String(Character($0)) } } ?? (raw == "comma" ? "," : raw)
                var m: NSEvent.ModifierFlags = []
                for p in parts {
                    switch p { case "cmd": m.insert(.command); case "opt": m.insert(.option); case "ctrl": m.insert(.control); case "shift": m.insert(.shift); default: break }
                }
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m, timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0) {
                    let handled = NSApp.mainMenu?.performKeyEquivalent(with: e) ?? false
                    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                    FileHandle.standardError.write("key \(chord) handled=\(handled) panel=\(wc.pane.inspectorShown ? wc.pane.sidePanel.currentId ?? "-" : "closed") sheet=\(wc.sheetID ?? "-") fr=\(window.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")\n".data(using: .utf8)!)
                }
            }
        }
        if CommandLine.arguments.contains("--launcher") { wc.showLauncher() }
        // --sheet <id> (V3): a sheet over the window; pages read their data in the background, so wait a beat.
        if let i = CommandLine.arguments.firstIndex(of: "--sheet"), i + 1 < CommandLine.arguments.count {
            wc.presentSheet(CommandLine.arguments[i + 1])
            RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        }
        window.contentView?.layoutSubtreeIfNeeded()
        // Two redraw rounds: SwiftTerm's frame driver can still be a frame behind after the first.
        for _ in 0..<2 {
            for view in terminalViews(in: window.contentView) { view.requestRedraw(); view.needsDisplay = true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            for view in terminalViews(in: window.contentView) { view.displayIfNeeded() }
        }

        let ok = capture(window, launcher: wc.launcher, to: path)
        for tab in wc.tabs.tabs where tab.core.isRunning { tab.core.terminate() }
        exit(ok ? 0 : 1)
    }

    /// The window as it looks now, to a PNG, without Screen Recording permission. Also used by the
    /// debug control socket on the live window. Sheets, popovers and the launcher (`launcher`, or any
    /// MOverlayHost over the content) are composited last, over the terminals.
    static func capture(_ window: NSWindow, launcher: NSView? = nil, to path: String) -> Bool {
        guard let frameView = window.contentView?.superview ?? window.contentView else { return false }
        var overlays = (window.contentView?.subviews ?? []).filter { ($0 is MOverlayHost || $0 is LauncherOverlay || $0 is ToastStack) && !$0.isHidden }
        if let launcher, launcher.superview === window.contentView, !overlays.contains(launcher) { overlays.append(launcher) }
        // Hiding a view that holds the first responder moves focus: put it back afterwards.
        var responder = window.firstResponder
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSResponder { responder = field }
        for o in overlays { o.isHidden = true }
        defer {
            for o in overlays { o.isHidden = false }
            if let responder, window.firstResponder !== responder { window.makeFirstResponder(responder) }
        }
        // cacheDisplay can't read a Metal layer: draw the visible terminal with CoreGraphics for the
        // shot, then switch it back.
        // SwiftTerm also pauses while the window is covered, leaving a stale frame: lift that too.
        let terms = terminalViews(in: window.contentView)
        let metal = terms.filter(\.isUsingMetalRenderer)
        let paused = terms.filter(\.suspendsRenderingWhenNotVisible)
        for view in metal { try? view.setUseMetal(false) }
        for view in paused { view.suspendsRenderingWhenNotVisible = false }
        for view in terms { view.requestRedraw(); view.needsDisplay = true }
        if !terms.isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }
        for view in terms { view.displayIfNeeded() }
        defer {
            for view in metal { try? view.setUseMetal(true) }
            for view in paused { view.suspendsRenderingWhenNotVisible = true }
        }
        frameView.layoutSubtreeIfNeeded()
        let bounds = frameView.bounds
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: bounds),
              let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return false }
        frameView.cacheDisplay(in: bounds, to: rep)
        // SwiftTerm keeps its background on layers, which cacheDisplay skips: paint each terminal's
        // background (container included) and composite the terminal's own capture over it.
        let scale = CGFloat(rep.pixelsWide) / bounds.width
        func pixels(_ r: NSRect) -> NSRect { NSRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        rep.draw(in: NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        for term in terminalViews(in: window.contentView) where !term.isHiddenOrHasHiddenAncestor {
            let host = term.superview ?? term
            term.nativeBackgroundColor.setFill()
            pixels(host.convert(host.bounds, to: frameView)).fill()
            // A rep with alpha: the view is opaque, so its own cache rep has none and the unpainted
            // strip under the last row would come out black.
            let px = pixels(term.bounds)
            guard px.width >= 1, let termRep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(px.width), pixelsHigh: Int(px.height), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { continue }
            termRep.size = term.bounds.size
            term.cacheDisplay(in: term.bounds, to: termRep)
            termRep.draw(in: pixels(term.convert(term.bounds, to: frameView)), from: .zero, operation: .sourceOver,
                         fraction: 1, respectFlipped: false, hints: nil)
        }
        // Block chrome sits over the terminal; paint it after the terminal's own capture.
        for blocks in subviews(of: CommandBlocksOverlay.self, in: window.contentView) where blocks.superview != nil {
            if let rep = blocks.bitmapImageRepForCachingDisplay(in: blocks.bounds) {
                blocks.cacheDisplay(in: blocks.bounds, to: rep)
                rep.draw(in: pixels(blocks.convert(blocks.bounds, to: frameView)), from: .zero, operation: .sourceOver,
                         fraction: 1, respectFlipped: false, hints: nil)
            }
        }
        // Overlays go on last, over the composited terminals.
        for overlay in overlays {
            overlay.isHidden = false
            overlay.layoutSubtreeIfNeeded()
            if let overlayRep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) {
                overlay.cacheDisplay(in: overlay.bounds, to: overlayRep)
                overlayRep.draw(in: pixels(overlay.convert(overlay.bounds, to: frameView)), from: .zero, operation: .sourceOver,
                                fraction: 1, respectFlipped: false, hints: nil)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return (try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
    }

    private static func subviews<T: NSView>(of type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        if let match = view as? T { return [match] }
        return view.subviews.flatMap { subviews(of: type, in: $0) }
    }

    static func terminalViews(in view: NSView?) -> [TerminalView] {
        guard let view else { return [] }
        if let term = view as? TerminalView { return [term] }
        return view.subviews.flatMap { terminalViews(in: $0) }
    }
}

/// Sample Claude-like output for `--demo` screenshots: printed by a plain shell, no real Claude.
private enum DemoOutput {
    private static let e = "\u{1B}["
    private static func c(_ code: String, _ s: String) -> String { "\(e)\(code)m\(s)\(e)0m" }
    private static let accent = "1;38;2;217;119;87"

    private static func banner(_ account: String, _ cwd: String) -> [String] {
        [c(accent, "✻ Claude Code v2.1.302"), c("90", "  Opus 5.5 · \(account) · Claude Max"), c("90", "  \(cwd)"), ""]
    }

    private static func promptBox(_ placeholder: String) -> [String] {
        let width = 78
        return [c("90", "╭" + String(repeating: "─", count: width) + "╮"),
                c("90", "│") + " " + c("1", "›") + " " + c("90", placeholder) + String(repeating: " ", count: max(0, width - 3 - placeholder.count)) + c("90", "│"),
                c("90", "╰" + String(repeating: "─", count: width) + "╯"),
                c("90", "  ⏵⏵ bypass permissions on (shift+tab to cycle)")]
    }

    static let samples: [String] = [
        (banner("claude", "~/Desktop/Projects/claudes") + [
            c("1", "> build the M1 terminal window from docs/terminal-spec.md"), "",
            c("1", "● Read") + "(docs/terminal-spec.md)", c("90", "  ⎿  Read 330 lines"),
            c("1", "● Write") + "(Sources/Luar/MainWindow.swift)", c("90", "  ⎿  Wrote 1012 lines to Sources/Luar/MainWindow.swift"),
            c("1", "● Update") + "(Sources/Luar/App.swift)", c("90", "  ⎿  Updated Sources/Luar/App.swift with 14 additions and 2 removals"),
            c("31", "      27 -            app.setActivationPolicy(.accessory)"),
            c("32", "      27 +            NSApp.mainMenu = MainMenu.make()"),
            c("32", "      28 +            MainWindowController.store = store"),
            c("35", "● Agent") + "(Check the window against the mock)", c("90", "  ⎿  Running… (4 tool uses)"),
            c("1", "● Bash") + "(swift build)", c("90", "  ⎿  Build complete! (38.4s)"), "",
            c("33", "✻ Taking the dark and light screenshots… (esc to interrupt · 1m 12s)"), "",
        ] + promptBox("Claude is working. Type to queue a message.")).joined(separator: "\r\n"),
        (banner("nora", "~/Desktop/Projects/workshops/garden-2026") + [
            c("1", "> cut the demo to 90 seconds and draft the programme description"), "",
            c("1", "● Bash") + "(ffmpeg -i raw/demo.mov -ss 00:00:04 -t 90 out/demo-90s.mp4)", c("90", "  ⎿  Wrote out/demo-90s.mp4"),
            c("1", "● Write") + "(notes/programme.md)", c("90", "  ⎿  Wrote 64 lines to notes/programme.md"), "",
            "● Done. The 90-second cut is in out/demo-90s.mp4 and the",
            "  programme text is in notes/programme.md. Should I upload",
            "  the video, or will you review it first?", "",
        ] + promptBox("Reply to Claude…")).joined(separator: "\r\n"),
    ]
}
