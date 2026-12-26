import AppKit
import SwiftTerm

/// The inside of one bench run: a normal Mochi test instance (`--debug-control --no-menu-bar`, its own
/// socket and tabs file) that drives the real code paths after launch and writes a JSON result to
/// MOCHI_BENCH_OUT. Started by `Luar --bench` (Bench.swift); never by hand.
@MainActor
enum BenchChild {
    static var suite = ""
    static var t0: UInt64 = 0
    static var env: [String: String] { ProcessInfo.processInfo.environment }
    static var scratch: String { env["MOCHI_BENCH_DIR"] ?? NSTemporaryDirectory() }
    static var metrics: [String: Double] = [:]
    static var details: [String: Any] = [:]
    static var notes: [String] = []

    /// Called from Bench.run before NSApplication runs (main thread).
    static func install(suite: String) {
        self.suite = suite
        t0 = env["MOCHI_BENCH_T0"].flatMap { UInt64($0) } ?? BenchProbe.now()
        BenchProbe.recording = true
        BenchProbe.mark("main.entry")
        FrameLog.install()
        let stalls = StallMonitor.shared
        stalls.install(busyFrom: t0)
        if suite == "launch" {
            let profile = env["MOCHI_BENCH_PROFILE"] == "1"
            stalls.start(thresholdNs: 16_666_667, sample: profile, profile: profile, intervalUs: 1000, label: "launch")
            LaunchSuite.watch()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if suite == "launch" { return }
                Task { @MainActor in await runSuite() }
            }
        }
        // A wedged run must not linger: the parent also kills us on its own timeout.
        let limit = Double(env["MOCHI_BENCH_TIMEOUT"] ?? "") ?? 300
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) {
            MainActor.assumeIsolated {
                notes.append("child timed out after \(Int(limit)) s")
                finish()
            }
        }
    }

    static func runSuite() async {
        metrics["refresh_ms"] = refreshMs
        metrics["forced_rendering"] = forced ? 1 : 0
        metrics["display_hz"] = Double(NSScreen.main?.maximumFramesPerSecond ?? 60)
        switch suite {
        case "keystroke": await Keystroke.run()
        case "switch": await Switch.run()
        case "launcher": await LauncherSuite.run()
        case "replay20": await Replay.run()
        case "idle20": await Idle.run()
        case "footprint": await Footprint.run()
        default: notes.append("unknown suite \(suite)")
        }
        finish()
    }

    private static var finished = false
    static func finish() {
        guard !finished else { return }
        finished = true
        metrics["refresh_ms"] = metrics["refresh_ms"] ?? refreshMs
        var result: [String: Any] = ["suite": suite, "metrics": metrics.filter { $0.value.isFinite }, "details": details, "notes": notes]
        result["marks"] = BenchProbe.all().map { ["name": $0.name, "ms": Double(Int64(bitPattern: $0.t &- t0)) / 1e6] as [String: Any] }
        if let path = env["MOCHI_BENCH_OUT"], let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
        // End every pty we started (each tab's process group), then go.
        if let wc = MainWindowController.existing {
            for t in wc.tabs.tabs { t.core.terminate() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { exit(0) }
    }

    // MARK: Helpers

    static var refreshMs: Double { 1000.0 / Double(max(NSScreen.main?.maximumFramesPerSecond ?? 60, 1)) }
    static var refreshNs: UInt64 { UInt64(refreshMs * 1e6) }
    static var wc: MainWindowController { MainWindowController.shared }

    static func ms(_ ns: UInt64) -> Double { Double(ns) / 1e6 }
    static func ms(_ a: UInt64?, _ b: UInt64?) -> Double? {
        guard let a, let b, b >= a else { return nil }
        return Double(b - a) / 1e6
    }

    static func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    static func shellQuoted(_ s: String) -> String { PtyHost.shellQuote(s) }

    static func term(_ tab: TerminalTab?) -> MochiTerminalView? { (tab?.core as? SwiftTermCore)?.terminalView }

    /// Spec 9c.4 I2: MOCHI_BENCH_IMAGES=1 puts terminal pictures on screen in keystroke and switch.
    static var withImages: Bool { env["MOCHI_BENCH_IMAGES"] == "1" }

    /// A file that, `cat` in a tab, shows a picture the way Claude Code sends one: a PNG by path
    /// (`a=T,U=1,t=f`) and rows of placeholder cells. `cols` x `rows` cells at the tab's cell size, a
    /// soft gradient with a grid (compresses like a rendered answer page). Returns the file's path.
    static func pictureScript(for tab: TerminalTab, cols: Int, rows: Int, id: UInt32) -> String? {
        guard let core = tab.core as? SwiftTermCore else { return nil }
        let scale = core.terminalView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let cell = core.interaction.cellSize
        let cw = max(1, Int((cell.width * scale).rounded())), ch = max(1, Int((cell.height * scale).rounded()))
        let w = cols * cw, h = rows * ch
        let png = scratch + "/bench-picture-\(id).png", script = scratch + "/bench-picture-\(id).kitty"
        if !FileManager.default.fileExists(atPath: png) {
            var px = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    let line = x % 48 == 0 || y % 48 == 0
                    px[i] = line ? 60 : UInt8(80 + (x * 120 / max(1, w)))
                    px[i + 1] = line ? 60 : UInt8(90 + (y * 120 / max(1, h)))
                    px[i + 2] = line ? 70 : 200
                }
            }
            guard let provider = CGDataProvider(data: Data(px) as CFData),
                  let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: png) as CFURL, "public.png" as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else { return nil }
        }
        // Row diacritics: the first 64 of the kitty table cover these rows.
        let marks: [UInt32] = [0x0305, 0x030D, 0x030E, 0x0310, 0x0312, 0x033D, 0x033E, 0x033F, 0x0346, 0x034A, 0x034B,
                               0x034C, 0x0350, 0x0351, 0x0352, 0x0357, 0x035B, 0x0363, 0x0364, 0x0365, 0x0366, 0x0367,
                               0x0368, 0x0369, 0x036A, 0x036B, 0x036C, 0x036D, 0x036E, 0x036F, 0x0483, 0x0484, 0x0485,
                               0x0486, 0x0487, 0x0592, 0x0593, 0x0594, 0x0595, 0x0597, 0x0598, 0x0599, 0x059C, 0x059D,
                               0x059E, 0x059F, 0x05A0, 0x05A1, 0x05A8, 0x05A9, 0x05AB, 0x05AC, 0x05AF, 0x05C4, 0x0610,
                               0x0611, 0x0612, 0x0613, 0x0614, 0x0615, 0x0616, 0x0617, 0x0657, 0x0658]
        var out = "\u{1b}_Ga=T,U=1,q=2,f=100,t=f,i=\(id),c=\(cols),r=\(rows);\(Data(png.utf8).base64EncodedString())\u{1b}\\"
        let fg = "\u{1b}[38;2;\((id >> 16) & 0xFF);\((id >> 8) & 0xFF);\(id & 0xFF)m"
        let base = String(UnicodeScalar(0x10EEEE)!)
        for r in 0..<min(rows, marks.count) {
            let mark = String(UnicodeScalar(marks[r])!)
            out += fg + base + mark + String(UnicodeScalar(marks[0])!) + String(repeating: base + mark, count: cols - 1) + "\u{1b}[39m\r\n"
        }
        guard (try? out.write(toFile: script, atomically: true, encoding: .utf8)) != nil else { return nil }
        return script
    }

    /// Decoded picture memory across all tabs (kitty-image-memory stats), MB.
    static func pictureMB() -> Double {
        let bytes = wc.tabs.tabs.compactMap { ($0.core as? SwiftTermCore)?.kittyMemoryStats()?.residentBytes }.reduce(0, +)
        return Double(bytes) / 1_048_576
    }

    /// MOCHI_BENCH_FORCED=1 (the parent sets it while the screen is locked): keep SwiftTerm drawing in
    /// an occluded window, as the M0.5 spike's --forced runs did. Frames are rendered and completed
    /// but WindowServer doesn't put them on a screen, so treat latencies as the app-side share.
    static var forced: Bool { env["MOCHI_BENCH_FORCED"] == "1" }
    static func force() {
        guard forced, let wc = MainWindowController.existing else { return }
        for t in wc.tabs.tabs { term(t)?.suspendsRenderingWhenNotVisible = false }
    }

    /// Waits until the terminal has received output and then stayed quiet for `quiet` seconds.
    static func waitQuiet(_ tv: MochiTerminalView, quiet: Double = 0.7, timeout: Double = 10) async {
        let deadline = Date().addingTimeInterval(timeout)
        var last = tv.diagnostics.bytesFed
        var since = Date()
        while Date() < deadline {
            await sleep(0.1)
            let b = tv.diagnostics.bytesFed
            if b != last { last = b; since = Date() }
            else if b > 0, Date().timeIntervalSince(since) >= quiet { return }
        }
    }

    /// Present the window the real way, keep it above other windows (SwiftTerm stops drawing in an
    /// occluded window), tuck most of it off screen unless MOCHI_BENCH_ONSCREEN=1, and hand focus back
    /// to whatever app the person was using.
    static func openWindow() {
        let prev = NSWorkspace.shared.frontmostApplication
        wc.present()
        place()
        if let prev, prev.processIdentifier != getpid() { prev.activate(options: []) }
    }

    /// After code that calls present() again (startShell, startSession): re-apply placement and wait
    /// until AppKit reports the window visible (SwiftTerm draws nothing in an occluded window).
    static func settle() async {
        place()
        for _ in 0..<50 {
            if wc.window?.occlusionState.contains(.visible) == true { return }
            await sleep(0.02)
        }
        notes.append("window not reported visible after placement (occlusion \(wc.window?.occlusionState.rawValue ?? 0))")
    }

    static func place() {
        guard let w = wc.window else { return }
        w.level = .floating
        // Out of the person's way: no Dock icon or menu bar (a click on "Mochi" in the Dock must reach
        // the real app, not this instance) and no mouse events (the corner left on screen).
        NSApp.setActivationPolicy(.accessory)
        w.ignoresMouseEvents = true
        guard env["MOCHI_BENCH_ONSCREEN"] != "1", let screen = w.screen ?? NSScreen.main else { return }
        // Only the window's top-left corner (sidebar header) stays on screen; the terminal pane is
        // off screen but the window is still "visible" to AppKit, so frames are drawn and presented.
        let vis = screen.visibleFrame   // not under the Dock: a covered strip makes the window occluded
        let f = w.frame
        w.setFrameOrigin(NSPoint(x: vis.maxX - 140, y: vis.minY - f.height + 90))
    }

    static func keyEvent(_ ch: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = [], up: Bool = false) -> NSEvent? {
        NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: flags,
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: wc.window?.windowNumber ?? 0,
                         context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: keyCode)
    }

    /// Times of each output batch a terminal parsed (SwiftTerm's process output handler, IO thread).
    final class OutputLog: @unchecked Sendable {
        private let lock = NSLock()
        private var times: [UInt64] = []
        func record() { let t = BenchProbe.now(); lock.lock(); times.append(t); lock.unlock() }
        func first(after t: UInt64, before: UInt64 = .max) -> UInt64? {
            lock.lock(); defer { lock.unlock() }
            return times.first { $0 >= t && $0 < before }
        }
        func attach(_ tv: MochiTerminalView) { tv.setProcessOutputHandler { [self] in record() } }
    }

    /// Stalls → metrics (worst, count over one refresh) and the top few with their stacks.
    static func reportStalls(_ stalls: [StallMonitor.Stall], prefix: String = "", top: Int = 5) {
        let thr = refreshMs
        let durs = stalls.map { ms($0.durationNs) }
        metrics[prefix + "worst_main_stall_ms"] = durs.max() ?? 0
        metrics[prefix + "main_stalls_over_frame"] = Double(durs.filter { $0 > thr }.count)
        let worst = stalls.sorted { $0.durationNs > $1.durationNs }.prefix(top)
        let addrs = Set(worst.flatMap { $0.samples.flatMap { $0 } })
        let syms = addrs.isEmpty ? [:] : BenchSymbols.symbolicate(addrs)
        details[prefix + "top_stalls"] = worst.map { s -> [String: Any] in
            ["ms": ms(s.durationNs), "at_ms": Double(Int64(bitPattern: s.start &- t0)) / 1e6, "label": s.label,
             "samples": s.samples.count, "stack": summarize(s.samples, syms, limit: 10)]
        }
    }

    /// Frames that say nothing about who is busy (run loop, event dispatch, process entry).
    static let generic = ["CFRunLoop", "__CFRunLoop", "_CFRunLoop", "RunCurrentEventLoop", "ReceiveNextEvent", "_DPS",
                          "NSApplication run", "-[NSApplication run]", "NSApplicationMain", "_BlockUntilNextEvent",
                          "nextEventMatchingMask", "Mochi`main", "Mochi`static Entry", "dyld`start", "start (in dyld)",
                          "__CFNOTIFICATIONCENTER", "_dispatch_main_queue", "_dispatch_client_callout", "__CFRUNLOOP",
                          "_NSAppleEventManager", "DispatchQueue", "_dispatch_call_block", "Mochi`thunk", "Mochi`partial apply",
                          "Mochi`reabstraction", "_dispatch_continuation", "libdyld", "Mochi`merged",
                          "Entry.main", "MainActor.assumeIsolated", "nextEventMatchingEventMask", "runJobInEstablishedExecutorContext",
                          "BenchChild.", "swift_job_run", "_dispatch_lane", "_dispatch_root_queue", "NSApplication(NSEventRouting)"]

    /// The symbols most present across a stall's samples (inclusive %), skipping generic frames.
    static func summarize(_ samples: [[UInt]], _ syms: [UInt: String], limit: Int) -> [String] {
        guard !samples.isEmpty else { return [] }
        var inclusive: [String: Int] = [:]
        var leaf: [String: Int] = [:]
        for s in samples {
            var seen = Set<String>()
            for (i, a) in s.enumerated() {
                let name = syms[a] ?? String(format: "0x%lx", a)
                if i == 0 { leaf[name, default: 0] += 1 }
                if generic.contains(where: { name.contains($0) }) { continue }
                if seen.insert(name).inserted { inclusive[name, default: 0] += 1 }
            }
        }
        let n = Double(samples.count)
        let inc = inclusive.sorted { $0.value > $1.value }.prefix(limit).map { String(format: "%3.0f%%  %@", Double($0.value) / n * 100, $0.key) }
        let lf = leaf.sorted { $0.value > $1.value }.prefix(3).map { String(format: "leaf %3.0f%%  %@", Double($0.value) / n * 100, $0.key) }
        return inc + lf
    }

    /// Runs /usr/bin/sample on this process for a few seconds (outside any measured window) and keeps
    /// the "top of stack" table: where every thread's CPU went, Mochi's own and the frameworks'.
    static func selfSample(_ name: String, seconds: Int = 5) async {
        let path = (scratch as NSString).appendingPathComponent("sample-\(suite)-\(name)-\(getpid()).txt")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = [String(getpid()), String(seconds), "1", "-mayDie", "-file", path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        while p.isRunning { await sleep(0.2) }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        var lines: [String] = []
        var on = false
        for l in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if l.hasPrefix("Sort by top of stack") { on = true; continue }
            if on {
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { if !lines.isEmpty { break } else { continue } }
                lines.append(BenchSymbols.shorten(t))
                if lines.count >= 18 { break }
            }
        }
        details["sample_\(name)_top_of_stack"] = lines
        notes.append("full /usr/bin/sample call tree (\(name)): \(path)")
    }

    static func distribution(_ prefix: String, _ xs: [Double]) {
        guard !xs.isEmpty else { metrics[prefix + "_n"] = 0; return }
        metrics[prefix + "_p50_ms"] = BenchStats.percentile(xs, 50)
        metrics[prefix + "_p95_ms"] = BenchStats.percentile(xs, 95)
        metrics[prefix + "_p99_ms"] = BenchStats.percentile(xs, 99)
        metrics[prefix + "_max_ms"] = xs.max()
        metrics[prefix + "_n"] = Double(xs.count)
    }
}

// MARK: - launch

extension BenchChild {
    /// Cold launch: the parent spawns us with N saved shell tabs; we only watch milestones.
    @MainActor
    enum LaunchSuite {
        static var firstCommit: UInt64?
        static var sidebar: UInt64?
        static var visible: UInt64?
        static var expectedRows = 1

        static func watch() {
            expectedRows = Int(env["MOCHI_BENCH_TABS"] ?? "") ?? 1
            StallMonitor.shared.everyCommit = { t in
                MainActor.assumeIsolated { check(t) }
            }
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { n in
                MainActor.assumeIsolated {
                    guard visible == nil, let w = n.object as? NSWindow, w === MainWindowController.existing?.window,
                          w.occlusionState.contains(.visible) else { return }
                    visible = BenchProbe.now()
                }
            }
            // Give up waiting for milestones after 20 s.
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { MainActor.assumeIsolated { complete() } }
        }

        static func check(_ t: UInt64) {
            guard let w = MainWindowController.existing?.window, w.isVisible else { return }
            if firstCommit == nil {
                firstCommit = t
                force()
                // Keep the measured instance out of the person's way once its first frame is out.
                DispatchQueue.main.async { MainActor.assumeIsolated { place() } }
            }
            if sidebar == nil, rowCount(w.contentView) >= expectedRows { sidebar = t }
            if sidebar != nil, FrameLog.first(after: BenchChild.t0) != nil, !completing {
                completing = true
                // Keep watching for a second for stalls after the first frame (deferred launch work).
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated { complete() } }
            }
        }
        static var completing = false

        /// Sidebar rows on screen: the visible subviews of the sidebar's list view (its row classes are
        /// private to Sidebar.swift and get renamed, so match the list by class name).
        static func rowCount(_ v: NSView?) -> Int {
            guard let v else { return 0 }
            if String(describing: type(of: v)).contains("SidebarListView") { return v.subviews.filter { !$0.isHidden }.count }
            var n = 0
            for s in v.subviews { n += rowCount(s) }
            return n
        }

        static func complete() {
            StallMonitor.shared.everyCommit = nil
            let rec = StallMonitor.shared.stop()
            func since(_ t: UInt64?) -> Double? { t.map { Double(Int64(bitPattern: $0 &- t0)) / 1e6 } }
            metrics["first_window_frame_ms"] = since(firstCommit) ?? .nan
            metrics["window_visible_ms"] = since(visible) ?? .nan
            metrics["sidebar_populated_ms"] = since(sidebar) ?? .nan
            metrics["first_terminal_frame_ms"] = since(FrameLog.first(after: t0)) ?? .nan
            for (key, name) in [("main_entry_ms", "main.entry"), ("did_finish_launching_ms", "launch.didFinish.begin"),
                                ("store_ready_ms", "launch.store.end"), ("restore_begin_ms", "launch.restore.begin"),
                                ("window_controller_ready_ms", "window.init.end"), ("restore_end_ms", "launch.restore.end"),
                                ("present_end_ms", "launch.present.end")] {
                metrics[key] = since(BenchProbe.first(name, after: 0)) ?? .nan
            }
            // The first chunk runs from spawn to the first time the run loop sleeps.
            let first = rec.stalls.first { $0.start == t0 }
            metrics["launch_first_chunk_ms"] = first.map { ms($0.durationNs) } ?? .nan
            let after = rec.stalls.filter { firstCommit != nil && $0.start >= firstCommit! }
            metrics["worst_stall_after_first_frame_ms"] = after.map { ms($0.durationNs) }.max() ?? 0
            metrics["stalls_after_first_frame"] = Double(after.filter { ms($0.durationNs) > refreshMs }.count)
            reportStalls(rec.stalls, top: 4)
            if !rec.profile.isEmpty {
                // Poor man's time profile of everything before the first window frame.
                let cut = firstCommit ?? .max
                let pre = rec.profile.filter { $0.t < cut }.map(\.stack)
                let post = rec.profile.filter { $0.t >= cut }.map(\.stack)
                let syms = BenchSymbols.symbolicate(Set(rec.profile.flatMap(\.stack)))
                details["profile_before_first_frame"] = summarize(pre, syms, limit: 40)
                details["profile_after_first_frame"] = summarize(post, syms, limit: 20)
                metrics["profile_samples_before_first_frame"] = Double(pre.count)
            }
            finish()
        }
    }
}

// MARK: - keystroke

extension BenchChild {
    @MainActor
    enum Keystroke {
        static let keys: [(String, UInt16)] = [("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7),
                                               ("c", 8), ("v", 9), ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15),
                                               ("y", 16), ("t", 17), ("o", 31), ("u", 32), ("i", 34), ("p", 35), ("l", 37),
                                               ("j", 38), ("k", 40), ("n", 45), ("m", 46)]

        static func run() async {
            openWindow()
            wc.startShell(in: scratch)
            force()
            await settle()
            guard let tab = wc.tabs.selected, let tv = term(tab), let w = wc.window else { notes.append("no shell tab"); return }
            await waitQuiet(tv)
            // Kernel echo, no shell: the echo path is the tty's own, so what's left is Mochi's.
            // MOCHI_BENCH_IMAGES=1: a picture (Claude Code's kind) stays on screen while typing.
            let picture = withImages ? pictureScript(for: tab, cols: 60, rows: 20, id: 0x0B0001) : nil
            if withImages { metrics["images_on_screen"] = picture == nil ? 0 : 1 }
            tab.core.send((picture.map { "cat \(BenchChild.shellQuoted($0)); " } ?? "") + "stty -icanon echo; exec cat >/dev/null\r")
            await sleep(0.4)
            await waitQuiet(tv, quiet: 0.5)
            let out = OutputLog()
            out.attach(tv)
            w.makeFirstResponder(tv)
            await sleep(0.3)
            StallMonitor.shared.start(thresholdNs: refreshNs, sample: true, label: "typing")
            let n = Int(env["MOCHI_BENCH_KEYS"] ?? "") ?? 150
            // isolated: a key every 200 ms (display link idle → resume path); burst: 30 keys/s (link running).
            for (mode, spacing) in [("isolated", 0.2), ("burst", 0.033)] {
                var sent: [(t0: UInt64, t1: UInt64)] = []
                var direct = false
                for i in 0..<n {
                    let (ch, code) = keys[i % keys.count]
                    guard let down = keyEvent(ch, keyCode: code), let up = keyEvent(ch, keyCode: code, up: true) else { continue }
                    let a = BenchProbe.now()
                    if direct { tv.keyDown(with: down) } else { w.sendEvent(down) }
                    let b = BenchProbe.now()
                    if direct { tv.keyUp(with: up) } else { w.sendEvent(up) }
                    sent.append((a, b))
                    if i == 0 {
                        await sleep(0.1)
                        if out.first(after: a) == nil {
                            // The window didn't route it (not key?): call the view's keyDown directly.
                            direct = true
                            notes.append("\(mode): NSWindow.sendEvent did not reach the terminal; used keyDown(with:) directly")
                        }
                    }
                    await sleep(spacing)
                }
                await sleep(0.4)
                analyze(mode, sent, out)
            }
            let rec = StallMonitor.shared.stop()
            reportStalls(rec.stalls)
        }

        static func analyze(_ mode: String, _ sent: [(t0: UInt64, t1: UInt64)], _ out: OutputLog) {
            var lat: [Double] = [], keydown: [Double] = [], echo: [Double] = [], toFrame: [Double] = [], framesPer: [Double] = []
            var missing = 0
            for (i, k) in sent.enumerated() {
                let next = i + 1 < sent.count ? sent[i + 1].t0 : UInt64.max
                // Keyboard input goes from keyDown to the pty within the call (TerminalInputSender → the
                // view's delegate on main → PtyChannel.send), so the end of keyDown is the "handed to
                // the pty" time.
                let tw = k.t1
                guard let to = out.first(after: k.t0, before: next),
                      let tf = FrameLog.first(after: to) else { missing += 1; continue }
                lat.append(ms(tf - k.t0))
                keydown.append(ms(tw - k.t0))
                echo.append(Double(Int64(bitPattern: to &- tw)) / 1e6)
                toFrame.append(ms(tf - to))
                let nextOut = i + 1 < sent.count ? (out.first(after: next) ?? .max) : .max
                framesPer.append(Double(FrameLog.frames(after: to, before: min(nextOut, to + 200_000_000)).count))
            }
            distribution(mode, lat)
            metrics[mode + "_keydown_call_ms"] = BenchStats.median(keydown)
            metrics[mode + "_keydown_end_to_echo_parsed_ms"] = BenchStats.median(echo)
            metrics[mode + "_parsed_to_frame_ms"] = BenchStats.median(toFrame)
            metrics[mode + "_parsed_to_frame_p95_ms"] = BenchStats.percentile(toFrame, 95)
            metrics[mode + "_frames_per_key"] = BenchStats.median(framesPer)
            metrics[mode + "_keys_over_frame"] = Double(lat.filter { $0 > refreshMs }.count)
            metrics[mode + "_missing"] = Double(missing)
        }
    }
}

// MARK: - switch

extension BenchChild {
    @MainActor
    enum Switch {
        static func run() async {
            openWindow()
            let k = Int(env["MOCHI_BENCH_TABS"] ?? "") ?? 8
            for _ in 0..<k { wc.startShell(in: scratch) }
            force()
            await settle()
            let tabs = wc.tabs.tabs
            for t in tabs { if let tv = term(t) { await waitQuiet(tv, quiet: 0.5, timeout: 8) } }
            // Half the tabs get scrollback and a full screen of colour.
            for (i, t) in tabs.enumerated() where i % 2 == 0 {
                t.core.send("seq 1 4000; ls -laG /usr/bin | head -400\r")
            }
            // MOCHI_BENCH_IMAGES=1: the other half show a Claude-sized picture (spec 9c.4 I2).
            if withImages {
                var shown = 0
                for (i, t) in tabs.enumerated() where i % 2 == 1 {
                    if let p = pictureScript(for: t, cols: 100, rows: 30, id: UInt32(0x0C0001 + i)) {
                        t.core.send("clear; cat \(BenchChild.shellQuoted(p))\r"); shown += 1
                    }
                }
                metrics["image_tabs"] = Double(shown)
            }
            for t in tabs { if let tv = term(t) { await waitQuiet(tv, quiet: 0.5, timeout: 8) } }
            await sleep(0.5)
            let vs = VsyncMonitor()
            if let v = wc.window?.contentView { vs.start(on: v) }
            StallMonitor.shared.start(thresholdNs: refreshNs, sample: true, label: "switch")
            let m = Int(env["MOCHI_BENCH_SWITCHES"] ?? "") ?? 48
            var total: [Double] = [], sync: [Double] = [], commit: [Double] = [], gap: [Double] = [], metal: [Double] = [], attach: [Double] = []
            var blank = 0, noFrame = 0
            final class Box { var t: UInt64 = 0; var work: UInt64 = 0 }
            var work: [Double] = []
            for j in 0..<m {
                let tab = tabs[(j + 1) % tabs.count]
                let box = Box()
                let w0 = BenchProbe.threadInstructions()
                let a = BenchProbe.now()
                StallMonitor.shared.afterNextCommit { box.t = $0; box.work = BenchProbe.threadInstructions() }
                wc.select(tab.id)       // the sidebar's click path
                let b = BenchProbe.now()
                force()                 // (locked screen only) re-attach re-arms SwiftTerm's occlusion pause
                await sleep(0.3)
                sync.append(ms(b - a))
                if box.t > a { commit.append(ms(box.t - a)); work.append(Double(box.work - w0) / 1e6) }
                if let am = BenchProbe.first("attach.begin", after: a), let ae = BenchProbe.first("attach.end", after: am) { attach.append(ms(ae - am)) }
                if let mb = BenchProbe.first("metal.enable.begin", after: a), let me = BenchProbe.first("metal.enable.end", after: mb) { metal.append(ms(me - mb)) }
                guard let f = FrameLog.first(after: a) else { noFrame += 1; continue }
                total.append(ms(f - a))
                if box.t > a {
                    let g = Double(Int64(bitPattern: f &- box.t)) / 1e6
                    gap.append(g)
                    // The new pane's view tree went to the screen before its first terminal frame, by
                    // more than a refresh: the pane showed only its background for at least one frame.
                    if g > refreshMs { blank += 1 }
                }
            }
            let rec = StallMonitor.shared.stop()
            for (key, v) in vs.stop() { metrics[key] = v }
            if withImages { metrics["picture_mb_after_switching"] = pictureMB() }
            distribution("switch", total)
            // Main-thread work of a switch, click to commit, in millions of instructions (steady under load).
            metrics["switch_main_Minstr_p50"] = BenchStats.percentile(work, 50)
            metrics["switch_main_Minstr_p95"] = BenchStats.percentile(work, 95)
            metrics["select_call_ms"] = BenchStats.median(sync)
            metrics["select_call_max_ms"] = sync.max() ?? .nan
            metrics["select_to_commit_ms"] = BenchStats.median(commit)
            metrics["attach_ms"] = BenchStats.median(attach)
            metrics["metal_enable_ms"] = BenchStats.median(metal)
            metrics["metal_enable_max_ms"] = metal.max() ?? .nan
            metrics["commit_to_terminal_frame_ms"] = BenchStats.median(gap)
            metrics["commit_to_terminal_frame_max_ms"] = gap.max() ?? .nan
            metrics["blank_frame_switches"] = Double(blank)
            metrics["switches_without_frame"] = Double(noFrame)
            metrics["switch_frames_over_frame"] = Double(total.filter { $0 > refreshMs }.count)
            reportStalls(rec.stalls)
        }
    }
}

// MARK: - launcher

extension BenchChild {
    @MainActor
    enum LauncherSuite {
        final class Box { var t: UInt64 = 0; var work: UInt64 = 0 }

        static func openViaShortcut() -> Bool {
            guard let ev = keyEvent("k", keyCode: 40, flags: .command) else { return false }
            return NSApp.mainMenu?.performKeyEquivalent(with: ev) ?? false
        }

        static func isFirstResponder(_ l: NSView?) -> Bool {
            guard let l, let r = wc.window?.firstResponder else { return false }
            if r === l { return true }
            return (r as? NSView)?.isDescendant(of: l) ?? false
        }

        static func run() async {
            openWindow()
            wc.startShell(in: scratch)
            force()
            await settle()
            if let tv = term(wc.tabs.selected) { await waitQuiet(tv) }
            let vs = VsyncMonitor()
            if let v = wc.window?.contentView { vs.start(on: v) }
            StallMonitor.shared.start(thresholdNs: refreshNs, sample: true, label: "launcher")
            var open: [Double] = [], call: [Double] = [], work: [Double] = []
            var frOK = 0, viaMenu = 0
            let opens = Int(env["MOCHI_BENCH_OPENS"] ?? "") ?? 12
            for _ in 0..<opens {
                let box = Box()
                let w0 = BenchProbe.threadInstructions()
                let a = BenchProbe.now()
                StallMonitor.shared.afterNextCommit { box.t = $0; box.work = BenchProbe.threadInstructions() }
                if openViaShortcut() { viaMenu += 1 }
                if wc.launcher == nil { wc.showLauncher() }
                let b = BenchProbe.now()
                await sleep(0.25)
                call.append(ms(b - a))
                if box.t > a { open.append(ms(box.t - a)); work.append(Double(box.work - w0) / 1e6) }
                if isFirstResponder(wc.launcher) { frOK += 1 }
                wc.launcher?.onCancel?()
                await sleep(0.25)
            }
            distribution("launcher_open", open)
            // Main-thread work of an open, shortcut to commit, in millions of instructions (steady under load).
            metrics["launcher_open_main_Minstr_p50"] = BenchStats.percentile(work, 50)
            metrics["launcher_open_main_Minstr_p95"] = BenchStats.percentile(work, 95)
            metrics["launcher_open_call_ms"] = BenchStats.median(call)
            metrics["launcher_first_responder_pct"] = Double(frOK) / Double(max(opens, 1)) * 100
            if viaMenu < opens { notes.append("⌘K reached the menu \(viaMenu)/\(opens) times; the rest called showLauncher() directly") }

            // Start a "Claude" session from the launcher with Claude itself stubbed out: the marker is
            // printed exactly where `claude` would start (after zsh -il and the user's dotfiles).
            guard let account = AccountDiscovery.discover().first else { notes.append("no Claude account: start-session skipped"); finishFelt(vs); return }
            PtyHost.claudeCommandOverride = "printf 'MOCHI_BENCH_%s\\n' READY"
            var toAttach: [Double] = [], toFirstByte: [Double] = [], toReady: [Double] = [], startCall: [Double] = [], toFrame: [Double] = []
            let starts = Int(env["MOCHI_BENCH_STARTS"] ?? "") ?? 5
            for _ in 0..<starts {
                if wc.launcher == nil { _ = openViaShortcut(); if wc.launcher == nil { wc.showLauncher() } }
                await sleep(0.25)
                guard let launcher = wc.launcher else { continue }
                let box = Box()
                let a = BenchProbe.now()
                StallMonitor.shared.afterNextCommit { box.t = $0 }
                launcher.onStart?(account, scratch)    // what Return on a project row does
                let b = BenchProbe.now()
                force()
                place()
                guard let tab = wc.tabs.selected, let tv = term(tab) else { continue }
                let out = OutputLog()
                out.attach(tv)
                startCall.append(ms(b - a))
                var ready: UInt64?
                let deadline = Date().addingTimeInterval(15)
                while Date() < deadline {
                    if tab.core.visibleText().contains("MOCHI_BENCH_READY") { ready = BenchProbe.now(); break }
                    await sleep(0.002)
                }
                if box.t > a { toAttach.append(ms(box.t - a)) }
                if let f = FrameLog.first(after: a) { toFrame.append(ms(f - a)) }
                if let fb = out.first(after: a) { toFirstByte.append(ms(fb - a)) }
                if let ready { toReady.append(ms(ready - a)) } else { notes.append("start-session: marker not seen in 15 s") }
                wc.requestClose(tab.id)
                await sleep(0.6)
            }
            PtyHost.claudeCommandOverride = nil
            metrics["start_call_ms"] = BenchStats.median(startCall)
            metrics["start_to_tab_commit_ms"] = BenchStats.median(toAttach)
            metrics["start_to_terminal_frame_ms"] = BenchStats.median(toFrame)
            metrics["start_to_first_byte_ms"] = BenchStats.median(toFirstByte)
            metrics["start_to_shell_ready_ms"] = BenchStats.median(toReady)
            metrics["start_to_shell_ready_max_ms"] = toReady.max() ?? .nan
            if let o = metrics["launcher_open_p50_ms"], let r = metrics["start_to_shell_ready_ms"] {
                metrics["mochi_share_ms"] = o + r
            }
            finishFelt(vs)
        }

        static func finishFelt(_ vs: VsyncMonitor) {
            let rec = StallMonitor.shared.stop()
            for (key, v) in vs.stop() { metrics[key] = v }
            reportStalls(rec.stalls)
        }
    }
}

// MARK: - replay20

extension BenchChild {
    /// 20 real shell tabs, each exec'ing a `Luar --bench-replayer` that writes the M0.5 recording into
    /// its pty at the recorded pace (phase-shifted, looping): the real pty → parse → draw path.
    @MainActor
    enum Replay {
        static func run() async {
            guard let rec = env["MOCHI_BENCH_RECORDING"], let exe = Bundle.main.executablePath, let token = env["MOCHI_BENCH_TOKEN"] else {
                notes.append("no recording"); return
            }
            openWindow()
            let n = Int(env["MOCHI_BENCH_PANES"] ?? "") ?? 20
            wc.startShell(in: scratch)
            for _ in 1..<n { wc.openTab(Launch(kind: .shell, cwd: scratch, configDir: nil), account: nil) }
            force()
            await settle()
            let tabs = wc.tabs.tabs
            if let first = tabs.first { wc.select(first.id) }
            for t in tabs { if let tv = term(t) { await waitQuiet(tv, quiet: 0.4, timeout: 8) } }
            for (i, t) in tabs.enumerated() {
                t.core.send("exec \(PtyHost.shellQuote(exe)) --bench-replayer \(PtyHost.shellQuote(rec)) \(i) \(n) \(token)\r")
            }
            await sleep(Double(env["MOCHI_BENCH_WARMUP"] ?? "") ?? 6)
            let tvs = tabs.compactMap { term($0) }
            for tv in tvs { tv.resetDiagnostics() }
            let duration = Double(env["MOCHI_BENCH_DURATION"] ?? "") ?? 30
            guard let u0 = BenchUsage.sample() else { return }
            await sleep(duration)
            guard let u1 = BenchUsage.sample() else { return }
            for (k, v) in u0.delta(to: u1) { metrics[k] = v }
            let dt = Double(u1.wallNs - u0.wallNs) / 1e9
            let d0 = tvs.first?.diagnostics
            metrics["visible_frames_per_s"] = Double(d0?.frames ?? 0) / dt
            metrics["visible_renders_per_s"] = Double(d0?.renders ?? 0) / dt
            metrics["hidden_frames_per_s"] = Double(tvs.dropFirst().map { $0.diagnostics.renders }.reduce(0, +)) / dt
            metrics["bytes_per_s"] = Double(tvs.map { $0.diagnostics.bytesFed }.reduce(0, +)) / dt
            metrics["metal_visible"] = (tvs.first?.isUsingMetalRenderer ?? false) ? 1 : 0

            // Felt pass: the same stream with the stall detector and a main-thread vsync tracker on.
            let felt = Double(env["MOCHI_BENCH_FELT"] ?? "") ?? 15
            let vs = VsyncMonitor()
            if let v = wc.window?.contentView { vs.start(on: v) }
            StallMonitor.shared.start(thresholdNs: refreshNs, sample: true, label: "streaming")
            let f0 = FrameLog.count()
            let fa = BenchProbe.now()
            await sleep(felt)
            let frames = FrameLog.frames(after: fa)
            let r = StallMonitor.shared.stop()
            for (k, v) in vs.stop() { metrics[k] = v }
            reportStalls(r.stalls)
            // Gaps between terminal frames shorter than 100 ms (longer ones are pauses in the output).
            let gaps = zip(frames.dropFirst(), frames).map { ms($0 - $1) }.filter { $0 < 100 }
            metrics["terminal_frame_gap_p99_ms"] = gaps.isEmpty ? .nan : BenchStats.percentile(gaps, 99)
            metrics["terminal_frames_felt_pass"] = Double(FrameLog.count() - f0)
            await selfSample("streaming")
        }
    }
}

// MARK: - idle20

extension BenchChild {
    @MainActor
    enum Idle {
        static func run() async {
            openWindow()
            let n = Int(env["MOCHI_BENCH_PANES"] ?? "") ?? 20
            wc.startShell(in: scratch)
            for _ in 1..<n { wc.openTab(Launch(kind: .shell, cwd: scratch, configDir: nil), account: nil) }
            for t in wc.tabs.tabs { if let tv = term(t) { await waitQuiet(tv, quiet: 0.5, timeout: 10) } }
            await sleep(2)
            wc.window?.performClose(nil)     // hides; sessions keep running, every core detached
            await sleep(Double(env["MOCHI_BENCH_SETTLE"] ?? "") ?? 5)
            let hidden = Double(env["MOCHI_BENCH_DURATION"] ?? "") ?? 60
            guard let u0 = BenchUsage.sample() else { return }
            let f0 = FrameLog.count()
            await sleep(hidden)
            guard let u1 = BenchUsage.sample() else { return }
            for (k, v) in u0.delta(to: u1) { metrics["hidden_" + k] = v }
            metrics["hidden_frames"] = Double(FrameLog.count() - f0)
            await selfSample("idle_hidden", seconds: 6)

            openWindow()
            await sleep(4)
            let visible = Double(env["MOCHI_BENCH_VISIBLE_DURATION"] ?? "") ?? 20
            guard let u2 = BenchUsage.sample() else { return }
            let f2 = FrameLog.count()
            await sleep(visible)
            guard let u3 = BenchUsage.sample() else { return }
            for (k, v) in u2.delta(to: u3) { metrics["visible_" + k] = v }
            metrics["visible_frames_per_s"] = Double(FrameLog.count() - f2) / visible
            metrics["window_key"] = (wc.window?.isKeyWindow ?? false) ? 1 : 0
        }
    }
}
