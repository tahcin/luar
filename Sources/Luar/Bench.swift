import AppKit
import Darwin
import IOKit

/// `Luar --bench <suite,suite|all> [--json path] [--md path] [--history path] [--repeats n] [--scratch dir]
///                [--recording prefix] [--quick]`
///
/// Spec 9b.1 speed targets and 9b.6 felt performance, measured on the real code paths. The parent (this
/// process) never shows a window: it spawns one Mochi test instance per run (`--bench-child <suite>
/// --debug-control --no-menu-bar`, its own control socket and tabs file under the scratch folder, never
/// the installed app), collects each run's JSON, takes medians, checks budgets, prints PASS/FAIL per
/// metric and exits non-zero on any FAIL. scripts/bench.sh builds release and writes docs/BENCH.md.
///
/// Suites: launch, keystroke, switch, launcher, replay20, idle20 (see BenchSuites.swift), footprint
/// (BenchFootprint.swift).
enum Bench {
    /// Called first thing in Entry.main. True when the process was a bench parent or replayer and is done.
    static func run(_ args: [String]) -> Bool {
        if let i = args.firstIndex(of: "--bench-replayer") {
            BenchReplayer.main(Array(args[(i + 1)...]))
            return true
        }
        if let i = args.firstIndex(of: "--bench-child"), i + 1 < args.count {
            MainActor.assumeIsolated { BenchChild.install(suite: args[i + 1]) }
            return false   // carry on as a normal (test-instance) Mochi
        }
        if args.contains("--bench") {
            exit(BenchParent.main(args))
        }
        return false
    }
}

// MARK: - Replayer (`--bench-replayer <prefix> <index> <count> <token>`)

/// Writes a recorded pty stream to stdout (a Mochi pty) at the recorded pace, looping, phase-shifted by
/// index/count of a loop so the panes aren't in lockstep (as in the M0.5 spike's Replayer).
enum BenchReplayer {
    static func main(_ a: [String]) {
        guard a.count >= 3, let index = Int(a[1]), let count = Int(a[2]) else { exit(2) }
        let prefix = a[0]
        guard let data = FileManager.default.contents(atPath: prefix + ".bin") else { exit(2) }
        let bytes = [UInt8](data)
        var chunks: [(t: Double, range: Range<Int>)] = []
        var t = 0.0, offset = 0, first = true
        let timing = (try? String(contentsOfFile: prefix + ".timing", encoding: .utf8)) ?? ""
        for line in timing.split(separator: "\n") where !line.hasPrefix("#") {
            let p = line.split(separator: " ")
            guard p.count == 2, let d = Double(p[0]), let n = Int(p[1]) else { continue }
            t += first ? 0 : min(d, 2.0)    // silences capped at 2 s, as in M0.5
            first = false
            let end = min(offset + n, bytes.count)
            chunks.append((t, offset..<end))
            offset = end
        }
        guard !chunks.isEmpty else { exit(2) }
        // Raw tty: no echo of the terminal's replies to queries, no output post-processing (the bytes
        // were recorded from a pty master and already carry \r\n).
        var tio = termios()
        if tcgetattr(0, &tio) == 0 { cfmakeraw(&tio); tcsetattr(0, TCSANOW, &tio) }
        // Drain whatever the terminal answers so its writes never block.
        Thread.detachNewThread {
            var buf = [UInt8](repeating: 0, count: 4096)
            while read(0, &buf, buf.count) > 0 {}
        }
        func put(_ r: Range<Int>) {
            bytes.withUnsafeBufferPointer { p in
                var off = r.lowerBound
                while off < r.upperBound {
                    let w = write(1, p.baseAddress! + off, r.upperBound - off)
                    if w <= 0 { exit(0) }    // pty gone: the tab closed
                    off += w
                }
            }
        }
        let loop = chunks.last!.t + 1.0
        let phase = Double(index) / Double(max(count, 1)) * loop
        var i = chunks.firstIndex { $0.t >= phase } ?? 0
        for c in chunks[..<i] { put(c.range) }   // screen state up to the phase
        let start = Date.timeIntervalSinceReferenceDate
        var lap = 0
        while true {
            let due = Double(lap) * loop + chunks[i].t - phase
            let now = Date.timeIntervalSinceReferenceDate - start
            if due > now { Thread.sleep(forTimeInterval: due - now) }
            put(chunks[i].range)
            i += 1
            if i == chunks.count { i = 0; lap += 1 }
        }
    }
}

// MARK: - Parent

enum BenchParent {
    struct Budget {
        let suite: String
        let key: String
        let label: String
        /// Human text of the target, given the display's refresh period in ms.
        let target: (Double) -> String
        /// nil = informational (reported, never fails).
        let pass: ((Double, Double) -> Bool)?
    }

    static func frame(_ r: Double) -> String { String(format: "≤ %.1f ms (1 frame)", r) }

    /// From spec 9b.1 and 9b.6. M0.5 numbers (spikes/swiftterm/bench-notes.md, visonly-metal1) are the
    /// streaming baseline to beat.
    static let budgets: [Budget] = [
        // launch
        Budget(suite: "launch", key: "first_window_frame_ms", label: "Cold launch → first window frame", target: { _ in "< 300 ms" }, pass: { v, _ in v < 300 }),
        Budget(suite: "launch", key: "sidebar_populated_ms", label: "Cold launch → sidebar rows on screen", target: { _ in "< 300 ms" }, pass: { v, _ in v < 300 }),
        Budget(suite: "launch", key: "first_terminal_frame_ms", label: "Cold launch → terminal drawn (usable)", target: { _ in "< 300 ms" }, pass: { v, _ in v < 300 }),
        Budget(suite: "launch", key: "window_visible_ms", label: "Cold launch → window reported visible", target: { _ in "info" }, pass: nil),
        Budget(suite: "launch", key: "launch_first_chunk_ms", label: "Spawn → main thread first idle", target: { _ in "info" }, pass: nil),
        Budget(suite: "launch", key: "worst_stall_after_first_frame_ms", label: "Worst main-thread stall after first frame", target: frame, pass: { v, r in v <= r }),
        // keystroke
        Budget(suite: "keystroke", key: "isolated_p50_ms", label: "Key → glyph frame, isolated keys, p50", target: frame, pass: { v, r in v <= r }),
        Budget(suite: "keystroke", key: "isolated_p95_ms", label: "Key → glyph frame, isolated keys, p95", target: frame, pass: { v, r in v <= r }),
        Budget(suite: "keystroke", key: "isolated_p99_ms", label: "Key → glyph frame, isolated keys, p99", target: { _ in "info" }, pass: nil),
        Budget(suite: "keystroke", key: "isolated_max_ms", label: "Key → glyph frame, isolated keys, worst", target: { r in String(format: "≤ %.1f ms (2 frames)", 2 * r) }, pass: { v, r in v <= 2 * r }),
        Budget(suite: "keystroke", key: "burst_p50_ms", label: "Key → glyph frame, 30 keys/s, p50", target: frame, pass: { v, r in v <= r }),
        Budget(suite: "keystroke", key: "burst_p95_ms", label: "Key → glyph frame, 30 keys/s, p95", target: frame, pass: { v, r in v <= r }),
        Budget(suite: "keystroke", key: "burst_max_ms", label: "Key → glyph frame, 30 keys/s, worst", target: { r in String(format: "≤ %.1f ms (2 frames)", 2 * r) }, pass: { v, r in v <= 2 * r }),
        Budget(suite: "keystroke", key: "worst_main_stall_ms", label: "Worst main-thread stall while typing", target: frame, pass: { v, r in v <= r }),
        // switch
        Budget(suite: "switch", key: "switch_p50_ms", label: "Select session → its terminal frame, p50", target: frame, pass: { v, r in v <= r }),
        Budget(suite: "switch", key: "switch_p95_ms", label: "Select session → its terminal frame, p95", target: frame, pass: { v, r in v <= r }),
        Budget(suite: "switch", key: "switch_max_ms", label: "Select session → its terminal frame, worst", target: { _ in "info" }, pass: nil),
        Budget(suite: "switch", key: "blank_frame_switches", label: "Switches showing an empty pane ≥ 1 frame", target: { _ in "0" }, pass: { v, _ in v == 0 }),
        Budget(suite: "switch", key: "worst_main_stall_ms", label: "Worst main-thread stall while switching", target: frame, pass: { v, r in v <= r }),
        Budget(suite: "switch", key: "vsync_dropped", label: "Main-thread vsyncs missed while switching", target: { _ in "0" }, pass: { v, _ in v == 0 }),
        // launcher
        Budget(suite: "launcher", key: "launcher_open_p95_ms", label: "⌘K → launcher on screen, p95", target: frame, pass: { v, r in v <= r }),
        Budget(suite: "launcher", key: "launcher_first_responder_pct", label: "Launcher has keyboard focus when shown", target: { _ in "100%" }, pass: { v, _ in v >= 100 }),
        Budget(suite: "launcher", key: "start_to_terminal_frame_ms", label: "Start session → new tab drawn", target: frame, pass: { v, r in v <= r }),
        Budget(suite: "launcher", key: "start_to_first_byte_ms", label: "Start session → first pty byte", target: { _ in "info" }, pass: nil),
        Budget(suite: "launcher", key: "start_to_shell_ready_ms", label: "Start session → where `claude` would start", target: { _ in "info" }, pass: nil),
        Budget(suite: "launcher", key: "mochi_share_ms", label: "⌘K → ready prompt, Mochi's share", target: { _ in "< 50 ms" }, pass: { v, _ in v < 50 }),
        Budget(suite: "launcher", key: "worst_main_stall_ms", label: "Worst main-thread stall (launcher flows)", target: frame, pass: { v, r in v <= r }),
        // replay20
        Budget(suite: "replay20", key: "cpu_pct", label: "20 streaming, 1 visible: CPU", target: { _ in "≤ 7.4% (M0.5)" }, pass: { v, _ in v <= 7.4 }),
        Budget(suite: "replay20", key: "instructions_M_per_s", label: "20 streaming: instructions", target: { _ in "≤ 121 M/s (M0.5)" }, pass: { v, _ in v <= 121 }),
        Budget(suite: "replay20", key: "interrupt_wakeups_per_s", label: "20 streaming: wakeups", target: { _ in "≤ 172/s (M0.5)" }, pass: { v, _ in v <= 172 }),
        Budget(suite: "replay20", key: "footprint_mb", label: "20 streaming: memory (phys footprint)", target: { _ in "< 100 MB" }, pass: { v, _ in v < 100 }),
        Budget(suite: "replay20", key: "hidden_frames_per_s", label: "20 streaming: frames drawn by hidden panes", target: { _ in "0" }, pass: { v, _ in v == 0 }),
        Budget(suite: "replay20", key: "visible_frames_per_s", label: "20 streaming: visible pane frames/s", target: { _ in "info (M0.5: 12.5)" }, pass: nil),
        Budget(suite: "replay20", key: "worst_main_stall_ms", label: "Worst main-thread stall while streaming", target: frame, pass: { v, r in v <= r }),
        Budget(suite: "replay20", key: "vsync_dropped_pct", label: "Main-thread vsyncs missed while streaming", target: { _ in "0%" }, pass: { v, _ in v == 0 }),
        // idle20
        Budget(suite: "idle20", key: "hidden_cpu_pct", label: "20 idle, window hidden: CPU", target: { _ in "≤ 0.1%" }, pass: { v, _ in v <= 0.1 }),
        Budget(suite: "idle20", key: "hidden_interrupt_wakeups_per_s", label: "20 idle, hidden: wakeups", target: { _ in "≤ 1/s" }, pass: { v, _ in v <= 1 }),
        Budget(suite: "idle20", key: "hidden_footprint_mb", label: "20 idle, hidden: memory", target: { _ in "< 100 MB" }, pass: { v, _ in v < 100 }),
        Budget(suite: "idle20", key: "hidden_frames", label: "20 idle, hidden: frames drawn", target: { _ in "0" }, pass: { v, _ in v == 0 }),
        Budget(suite: "idle20", key: "visible_cpu_pct", label: "20 idle, window visible: CPU", target: { _ in "≤ 0.1%" }, pass: { v, _ in v <= 0.1 }),
        Budget(suite: "idle20", key: "visible_interrupt_wakeups_per_s", label: "20 idle, visible: wakeups", target: { _ in "≤ 1/s" }, pass: { v, _ in v <= 1 }),
        Budget(suite: "idle20", key: "visible_frames_per_s", label: "20 idle, visible: frames/s", target: { _ in "0" }, pass: { v, _ in v == 0 }),
        // footprint (V15, spec 9b.8; BenchFootprint.swift)
        Budget(suite: "footprint", key: "bundle_mb", label: "App bundle as shipped (stripped)", target: { _ in "≤ 20 MB" }, pass: { v, _ in v <= 20 }),
        Budget(suite: "footprint", key: "closed_fresh_footprint_mb", label: "Memory, idle, window never opened", target: { _ in "≤ 100 MB" }, pass: { v, _ in v <= 100 }),
        Budget(suite: "footprint", key: "closed10_footprint_mb", label: "Memory, window closed, 10 sessions", target: { _ in "≤ 100 MB" }, pass: { v, _ in v <= 100 }),
        Budget(suite: "footprint", key: "open10_idle_mb", label: "Memory, window open, 10 sessions, idle", target: { _ in "≤ 150 MB" }, pass: { v, _ in v <= 150 }),
        Budget(suite: "footprint", key: "open10_active_mb", label: "Memory, window open, 10 sessions just shown (warm renderers)", target: { _ in "info" }, pass: nil),
        Budget(suite: "footprint", key: "support_mb", label: "Support folder on disk", target: { _ in "≤ 25 MB" }, pass: { v, _ in v <= 25 }),
        Budget(suite: "footprint", key: "extra_processes", label: "Processes Mochi keeps besides the tabs' (window closed)", target: { _ in "0" }, pass: { v, _ in v == 0 }),
        // M6 (MOCHI_PTYD=1 runs): the session helper, counted next to Mochi's own memory.
        Budget(suite: "footprint", key: "closed10_helper_mb", label: "mochi-ptyd memory, 10 sessions", target: { _ in "info" }, pass: nil),
        Budget(suite: "footprint", key: "helpers_on_socket", label: "mochi-ptyd processes on the instance's socket", target: { _ in "≤ 1" }, pass: { v, _ in v <= 1 }),
        Budget(suite: "footprint", key: "helpers_after_exit", label: "mochi-ptyd left running after its test instance exited", target: { _ in "0" }, pass: { v, _ in v == 0 }),
        Budget(suite: "footprint", key: "closed10_total_mb", label: "Mochi + mochi-ptyd, window closed, 10 sessions", target: { _ in "≤ 100 MB" }, pass: { v, _ in v <= 100 }),
        Budget(suite: "footprint", key: "closed_fresh_cpu_pct", label: "Idle CPU, window never opened", target: { _ in "≤ 0.1%" }, pass: { v, _ in v <= 0.1 }),
        Budget(suite: "footprint", key: "closed10_cpu_pct", label: "Idle CPU, window closed, 10 sessions", target: { _ in "≤ 0.1%" }, pass: { v, _ in v <= 0.1 }),
        Budget(suite: "footprint", key: "closed10_interrupt_wakeups_per_s", label: "Idle wakeups, window closed, 10 sessions", target: { _ in "≤ 1/s" }, pass: { v, _ in v <= 1 }),
        Budget(suite: "footprint", key: "open10_cpu_pct", label: "Idle CPU, window open, 10 sessions", target: { _ in "≤ 0.1%" }, pass: { v, _ in v <= 0.1 }),
        Budget(suite: "footprint", key: "open10_interrupt_wakeups_per_s", label: "Idle wakeups, window open, 10 sessions", target: { _ in "≤ 1/s" }, pass: { v, _ in v <= 1 }),
    ]

    static let allSuites = ["launch", "keystroke", "switch", "launcher", "replay20", "idle20", "footprint"]

    struct SuiteResult {
        var suite: String
        var runs: [[String: Any]] = []
        var median: [String: Double] = [:]
        var worst: [String: Double] = [:]
        var skipped: String?
        var notes: [String] = []
    }

    static var scratch = ""
    static var exe = ""
    static var token = ""
    static var logLines: [String] = []
    static var screenWasLocked = false

    static func log(_ s: String) {
        FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    }

    static func main(_ args: [String]) -> Int32 {
        func arg(_ f: String) -> String? { args.firstIndex(of: f).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let quick = args.contains("--quick")
        var suites = (arg("--bench") ?? "all").split(separator: ",").map(String.init)
        if suites.contains("all") || suites.isEmpty { suites = allSuites }
        if suites == ["report"] { suites = [] }   // only rewrite the report from --merge
        let repeatsOverride = arg("--repeats").flatMap { Int($0) }
        exe = (Bundle.main.executablePath ?? CommandLine.arguments[0] as String)
        token = "mochibench\(getpid())x\(Int(Date().timeIntervalSince1970))"
        scratch = arg("--scratch") ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("mochi-bench-\(getpid())")
        try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        let work = (scratch as NSString).appendingPathComponent("work")
        try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        let recording = arg("--recording") ?? defaultRecording()
        let load0 = loadAverage()
        log("Mochi bench: \(suites.joined(separator: ", ")) · binary \(exe) · scratch \(scratch) · load \(load0)")
        let locked = screenLocked()
        if locked { log("Screen is locked: windows are occluded, so terminals are told to keep drawing (MOCHI_BENCH_FORCED, as the M0.5 --forced runs). Frames complete but don't reach a screen; rerun unlocked for glass-to-glass numbers.") }
        screenWasLocked = locked

        var results: [SuiteResult] = []
        for suite in suites {
            var r = SuiteResult(suite: suite)
            let repeats = repeatsOverride ?? (suite == "launch" ? 5 : suite == "footprint" ? 2 : 3)
            var env: [String: String] = ["MOCHI_BENCH_DIR": work]
            var timeout: Double = 120
            switch suite {
            case "launch":
                env["MOCHI_BENCH_TABS"] = "6"
                timeout = 60
            case "keystroke":
                if quick { env["MOCHI_BENCH_KEYS"] = "40" }
            case "switch":
                if quick { env["MOCHI_BENCH_SWITCHES"] = "16" }
            case "launcher":
                if quick { env["MOCHI_BENCH_OPENS"] = "4"; env["MOCHI_BENCH_STARTS"] = "2" }
            case "replay20":
                guard let recording else { r.skipped = "recording not found (--recording)"; results.append(r); continue }
                env["MOCHI_BENCH_RECORDING"] = recording
                if quick { env["MOCHI_BENCH_DURATION"] = "10"; env["MOCHI_BENCH_FELT"] = "6"; env["MOCHI_BENCH_WARMUP"] = "4" }
                timeout = 180
            case "idle20":
                if quick { env["MOCHI_BENCH_DURATION"] = "15"; env["MOCHI_BENCH_VISIBLE_DURATION"] = "8" }
                timeout = 240
            case "footprint":
                // The app's 30 min renderer TTL and 5 min spare grace, shortened so a run takes ~2 min.
                env["MOCHI_WARM_TTL"] = "15"
                env["MOCHI_SPARE_GRACE"] = "5"
                if quick { env["MOCHI_BENCH_DURATION"] = "8" }
                timeout = 300
            default:
                r.skipped = "unknown suite"; results.append(r); continue
            }
            for i in 0..<repeats {
                log("  \(suite) run \(i + 1)/\(repeats)…")
                if suite == "launch" { writeTabsFile(suite: suite, tabs: 6, cwd: work) }
                if let run = runChild(suite: suite, index: i, env: env, timeout: timeout) { r.runs.append(run) }
            }
            if suite == "launch" {
                // One more cold launch with the main thread sampled every 1 ms: where the time goes.
                log("  launch profile run…")
                writeTabsFile(suite: suite, tabs: 6, cwd: work)
                var penv = env
                penv["MOCHI_BENCH_PROFILE"] = "1"
                if let run = runChild(suite: suite, index: 99, env: penv, timeout: timeout) {
                    r.notes.append("profile run (not in medians): first window frame \(fmt((run["metrics"] as? [String: Double])?["first_window_frame_ms"]))")
                    var d = (r.runs.last?["details"] as? [String: Any]) ?? [:]
                    for (k, v) in (run["details"] as? [String: Any]) ?? [:] { d["profile_run_" + k] = v }
                    if !r.runs.isEmpty { r.runs[r.runs.count - 1]["details"] = d } else { r.runs.append(["metrics": [:], "details": d]) }
                }
            }
            if suite == "footprint" {
                let disk = footprintDiskMetrics(resources: arg("--resources"))
                for i in r.runs.indices {
                    var m = (r.runs[i]["metrics"] as? [String: Double]) ?? [:]
                    for (k, v) in disk { m[k] = v }
                    r.runs[i]["metrics"] = m
                }
            }
            aggregate(&r)
            results.append(r)
            printSuite(r)
        }
        // --merge <bench.json>: keep an earlier run's results for suites not run this time.
        if let path = arg("--merge"), let data = FileManager.default.contents(atPath: path),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let old = obj["suites"] as? [[String: Any]] {
            for o in old {
                guard let name = o["suite"] as? String, !results.contains(where: { $0.suite == name }) else { continue }
                var r = SuiteResult(suite: name)
                r.median = (o["median"] as? [String: Double]) ?? [:]
                r.worst = (o["worst"] as? [String: Double]) ?? [:]
                r.runs = (o["runs"] as? [[String: Any]]) ?? []
                r.notes = ((o["notes"] as? [String]) ?? []) + ["from the earlier run \((obj["date"] as? String) ?? "") (load \((obj["load"] as? String) ?? "?"))"]
                results.append(r)
            }
            results.sort { (allSuites.firstIndex(of: $0.suite) ?? 99) < (allSuites.firstIndex(of: $1.suite) ?? 99) }
        }
        let load1 = loadAverage()
        let (md, failed, csv) = report(results, load: "\(load0) → \(load1)")
        if let p = arg("--md") { try? md.write(toFile: p, atomically: true, encoding: .utf8) }
        if let p = arg("--json") {
            let obj: [String: Any] = ["date": iso(), "machine": machine(), "load": "\(load0) → \(load1)",
                                      "suites": results.map { ["suite": $0.suite, "median": $0.median, "worst": $0.worst,
                                                                "skipped": $0.skipped as Any, "runs": $0.runs, "notes": $0.notes] }]
            if let d = try? JSONSerialization.data(withJSONObject: sanitize(obj), options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: URL(fileURLWithPath: p)) }
        }
        if let p = arg("--history") { appendHistory(p, csv) }
        log(failed > 0 ? "\(failed) metric(s) over budget." : "All budgets met.")
        return failed > 0 ? 1 : 0
    }

    // MARK: Children

    static func runChild(suite: String, index: Int, env extra: [String: String], timeout: Double) -> [String: Any]? {
        let out = (scratch as NSString).appendingPathComponent("\(suite)-\(index).json")
        let logPath = (scratch as NSString).appendingPathComponent("\(suite)-\(index).log")
        try? FileManager.default.removeItem(atPath: out)
        FileManager.default.createFile(atPath: logPath, contents: nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        // MOCHI_BENCH_CHILD_ARGS: extra child arguments for experiments, e.g. a setting in the argument
        // domain (`-settings.backgroundPriority <false/>`), never persisted.
        // The side panel opens on the page the last test instance left in the shared "Mochi" defaults
        // domain (a live Tasks page samples every few seconds): pin the app's default page, in the argument
        // domain (never persisted), so runs compare.
        p.arguments = ["--bench-child", suite, "--debug-control", "--no-menu-bar", "-sidePanelPage", "details"]
            + (ProcessInfo.processInfo.environment["MOCHI_BENCH_CHILD_ARGS"].map { $0.split(separator: " ").map(String.init) } ?? [])
        var env = ProcessInfo.processInfo.environment
        for k in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"] { env[k] = nil }
        // As the shipped app runs (Info.plist LSEnvironment, V15); MOCHI_BENCH_MALLOC_LARGE_CACHE=1 to A/B.
        env["MallocLargeCache"] = ProcessInfo.processInfo.environment["MOCHI_BENCH_MALLOC_LARGE_CACHE"] == "1" ? "1" : "0"
        for (k, v) in extra { env[k] = v }
        // Checked per run: the person's screen can lock in the middle of a suite.
        if screenLocked() {
            env["MOCHI_BENCH_FORCED"] = "1"
            screenWasLocked = true
            log("    screen locked: this run keeps terminals drawing while occluded (forced)")
        }
        env["MOCHI_CONTROL_SOCK"] = (scratch as NSString).appendingPathComponent("ctl-\(suite).sock")
        // M6 (MOCHI_PTYD=1): the child's own helper, ended with everything in it once the child is done.
        // A unix socket path must fit in 104 bytes; with a long --scratch the helper could never start and
        // every session would quietly run in-process (no helper numbers at all).
        var ptydSock = (scratch as NSString).appendingPathComponent("ptyd-\(suite).sock")
        if ptydSock.utf8.count >= 100 {
            ptydSock = (NSTemporaryDirectory() as NSString).appendingPathComponent("mochi-bench-\(getpid())-\(suite).sock")
        }
        env["MOCHI_PTYD_SOCK"] = ptydSock
        env["MOCHI_TABS_FILE"] = (scratch as NSString).appendingPathComponent("tabs-\(suite).json")
        env["MOCHI_BENCH_OUT"] = out
        env["MOCHI_BENCH_TOKEN"] = token
        env["MOCHI_BENCH_TIMEOUT"] = String(Int(timeout - 5))
        if let h = FileHandle(forWritingAtPath: logPath) { p.standardOutput = h; p.standardError = h }
        // Spawn time on the shared monotonic clock; the child measures launch milestones from it.
        let t0 = BenchProbe.now()
        env["MOCHI_BENCH_T0"] = String(t0)
        p.environment = env
        do { try p.run() } catch { log("    could not start child: \(error)"); return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning {
            log("    timed out; stopping pid \(p.processIdentifier)")
            p.terminate()
            usleep(1_000_000)
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
        // A test instance's helper ends with it (--parent): give it its 1 s SIGKILL grace, then count what
        // is still serving the child's socket (budget 0) before cleaning up whatever is left.
        var outliving = Ptyd.helperPids(socket: ptydSock)
        let helperDeadline = Date().addingTimeInterval(3)
        while !outliving.isEmpty && Date() < helperDeadline {
            usleep(100_000)
            outliving = Ptyd.helperPids(socket: ptydSock)
        }
        if !outliving.isEmpty { log("    mochi-ptyd outlived its instance: pid \(outliving.map(String.init).joined(separator: ", "))") }
        killStrays()
        Ptyd.forceShutdown(socket: ptydSock)
        usleep(300_000)
        guard let data = FileManager.default.contents(atPath: out),
              var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            log("    no result (see \(logPath))")
            return nil
        }
        if suite == "footprint", var m = obj["metrics"] as? [String: Double] {
            m["helpers_after_exit"] = Double(outliving.count)
            obj["metrics"] = m
        }
        return obj
    }

    /// Replayers carry our run token on their command line; nothing else does.
    static func killStrays() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-f", token]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    static func writeTabsFile(suite: String, tabs: Int, cwd: String) {
        let path = (scratch as NSString).appendingPathComponent("tabs-\(suite).json")
        let state = TabRestore.State(tabs: (0..<tabs).map { _ in TabRestore.Saved(kind: "shell", cwd: cwd, accountId: nil, sessionId: nil) },
                                     selected: 0, windowOpen: true, working: 0)
        if let d = try? JSONEncoder().encode(state) { try? d.write(to: URL(fileURLWithPath: path)) }
    }

    static func defaultRecording() -> String? {
        let candidates = [
            FileManager.default.currentDirectoryPath + "/spikes/swiftterm/recordings/claude-haiku-120x40",
            ((exe as NSString).deletingLastPathComponent as NSString).appendingPathComponent("../../../spikes/swiftterm/recordings/claude-haiku-120x40"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0 + ".bin") }.map { ($0 as NSString).standardizingPath }
    }

    // MARK: Aggregation and reporting

    static func aggregate(_ r: inout SuiteResult) {
        var values: [String: [Double]] = [:]
        for run in r.runs {
            for (k, v) in (run["metrics"] as? [String: Double]) ?? [:] { values[k, default: []].append(v) }
            for n in (run["notes"] as? [String]) ?? [] where !r.notes.contains(n) { r.notes.append(n) }
        }
        for (k, xs) in values {
            r.median[k] = BenchStats.median(xs)
            r.worst[k] = xs.max()
        }
    }

    static func fmt(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "–" }
        if abs(v) >= 100 { return String(format: "%.0f", v) }
        if abs(v) >= 10 { return String(format: "%.1f", v) }
        return String(format: "%.2f", v)
    }

    static func refresh(_ results: [SuiteResult]) -> Double {
        let xs = results.compactMap { $0.median["refresh_ms"] }
        return xs.isEmpty ? 1000.0 / 60 : BenchStats.median(xs)
    }

    static func printSuite(_ r: SuiteResult) {
        let rf = r.median["refresh_ms"] ?? 1000.0 / 60
        log("  \(r.suite): \(r.runs.count) run(s)")
        for b in budgets where b.suite == r.suite {
            let v = r.median[b.key]
            let status = b.pass == nil ? "info" : v == nil ? "FAIL" : (b.pass!(v!, rf) ? "PASS" : "FAIL")
            log(String(format: "    %-4@  %@ = %@ (target %@)", status, b.label, fmt(v), b.target(rf)))
        }
    }

    static func report(_ results: [SuiteResult], load: String) -> (String, Int, [String: String]) {
        let rf = refresh(results)
        let hz = results.compactMap { $0.median["display_hz"] }.first ?? 60
        var failed = 0
        var csv: [String: String] = [:]
        var md = "# Mochi Terminal benchmark (V5)\n\n"
        md += "Generated by `scripts/bench.sh` (`Mochi --bench`), release build, on \(iso()).\n\n"
        md += "- Machine: \(machine())\n"
        md += String(format: "- Display: %.0f Hz, so one frame = %.1f ms. Spec 9b.1 says ≤ 8 ms on 120 Hz, i.e. under one frame; budgets here use this display's frame.\n", hz, rf)
        md += "- Load average during the run: \(load) (the owner runs many agents; CPU numbers are noisy, instructions/s are steadier).\n"
        md += "- Each value is the median of the runs shown; \"worst run\" is the highest of those medians or per-run worsts.\n"
        if screenWasLocked {
            md += "- **The screen was locked for this run.** Windows were occluded, so terminals were told to keep drawing (`suspendsRenderingWhenNotVisible = false`, like the M0.5 `--forced` runs). Frame times are when the app/GPU finished each frame; WindowServer didn't composite them. \"Window visible\" can't be measured; vsync numbers may be missing. Rerun unlocked to confirm.\n"
        }
        md += "- Isolation: every run is its own `Mochi --bench-child … --debug-control --no-menu-bar` with its own control socket and tabs file in a scratch folder. The installed app is never touched.\n\n"
        md += "| Suite | Metric | Target | Result | Worst run | Status |\n|---|---|---|---|---|---|\n"
        for r in results {
            if let s = r.skipped { md += "| \(r.suite) | (skipped: \(s)) | | | | SKIP |\n"; continue }
            for b in budgets where b.suite == r.suite {
                let v = r.median[b.key]
                // A budgeted metric with no data (the flow didn't complete) fails.
                var status = b.pass == nil ? "info" : "**FAIL** (no data)"
                if let v, let pass = b.pass { status = pass(v, rf) ? "PASS" : "**FAIL**" }
                if status.hasPrefix("**FAIL") { failed += 1 }
                md += "| \(r.suite) | \(b.label) | \(b.target(rf)) | \(fmt(v)) | \(fmt(r.worst[b.key])) | \(status) |\n"
                csv["\(r.suite).\(b.key)"] = fmt(v)
            }
        }
        md += "\nAll times in ms. \"Frame\" timestamps are when SwiftTerm finished a frame (Metal command buffer completed / end of the CoreGraphics draw); the glass is up to one refresh later. \"Commit\" is the end of the main run loop turn that handed the window's views to the render server.\n"

        for r in results where r.skipped == nil {
            md += "\n## \(r.suite)\n\n"
            md += "Runs: \(r.runs.count). "
            let forcedRuns = r.runs.filter { (($0["metrics"] as? [String: Double])?["forced_rendering"] ?? 0) > 0 }.count
            if forcedRuns > 0 { md += "**\(forcedRuns) of them ran with the screen locked** (forced rendering: frames completed by the app/GPU, not composited to a screen). " }
            switch r.suite {
            case "launch": md += "Cold start of the release binary with 6 saved shell tabs (scratch MOCHI_TABS_FILE), window restored open. Times from the parent's spawn call.\n\n"
            case "keystroke": md += "A shell tab running `stty -icanon echo; exec cat >/dev/null` (kernel echo, no shell in the loop), keys sent through NSWindow.sendEvent → the terminal's keyDown. Isolated = one key per 200 ms (display link idle), burst = 30 keys/s.\n\n"
            case "switch": md += "8 shell tabs, half with 4,000+ lines of scrollback and a screen of colour; 48 switches through MainWindowController.select (the sidebar click path), 300 ms apart.\n\n"
            case "launcher": md += "⌘K through the main menu's key equivalent, Esc via the overlay's cancel; then 5 session starts from the launcher with `claude` stubbed by a marker (PtyHost.claudeCommandOverride), so only Mochi + zsh -il are timed.\n\n"
            case "replay20": md += "20 real shell tabs each exec a replayer that writes the M0.5 Claude Code recording into its pty at the recorded pace (phase-shifted, looping); tab 0 visible. 30 s measured, then a 15 s felt pass with the stall detector and vsync tracker on.\n\n"
            case "idle20": md += "20 idle login shells; window closed (cores detached) for 60 s, then window open for 20 s.\n\n"
            case "footprint": md += "Spec 9b.8 budgets. Fresh launch with the window never opened; then 10 idle login shells, each shown once, measured right away (warm renderers held) and after the renderer TTL (shortened to 15 s); then the window closed. Idle CPU/wakeups over 20 s in each state. Bundle = the binary after `strip -x` (as build.sh ships it) + Resources + Info.plist + icon; support folder = the real ~/Library/Application Support/Mochi, sizes only. Test instances run without the Activity index and the menu bar popover; docs/MANY-SESSIONS.md \"Footprint\" has their cost. The side panel shows Details (pinned, the app's default page). Sessions run in the child's own mochi-ptyd, counted next to Mochi; the parent checks that one helper serves the socket and that it ends with the child.\n\n"
            default: md += "\n\n"
            }
            let keys = r.median.keys.sorted()
            md += "<details><summary>All metrics (median · worst run)</summary>\n\n| metric | median | worst |\n|---|---|---|\n"
            for k in keys { md += "| \(k) | \(fmt(r.median[k])) | \(fmt(r.worst[k])) |\n" }
            md += "\n</details>\n\n"
            if !r.notes.isEmpty { md += "Notes: " + r.notes.joined(separator: "; ") + "\n\n" }
            let details = (r.runs.last?["details"] as? [String: Any]) ?? [:]
            for key in details.keys.sorted() {
                if let list = details[key] as? [String], !list.isEmpty {
                    md += "**\(key.replacingOccurrences(of: "_", with: " "))** (share of main-thread samples):\n\n```\n" + list.joined(separator: "\n") + "\n```\n\n"
                } else if let stalls = details[key] as? [[String: Any]], !stalls.isEmpty {
                    md += "**\(key.replacingOccurrences(of: "_", with: " "))** (main run loop turns over one frame, last run):\n\n"
                    for s in stalls {
                        md += String(format: "- %.1f ms at +%.0f ms (%@, %d stack samples)\n", (s["ms"] as? Double) ?? 0, (s["at_ms"] as? Double) ?? 0,
                                     (s["label"] as? String) ?? "", (s["samples"] as? Int) ?? 0)
                        if let st = s["stack"] as? [String], !st.isEmpty { md += "  ```\n" + st.map { "  " + $0 }.joined(separator: "\n") + "\n  ```\n" }
                    }
                    md += "\n"
                }
            }
            if r.suite == "launch", let marks = r.runs.first?["marks"] as? [[String: Any]] {
                md += "Launch timeline (first run, ms after spawn):\n\n```\n"
                var seen = Set<String>()
                for m in marks {
                    guard let n = m["name"] as? String, let ms = m["ms"] as? Double, seen.insert(n).inserted, ms < 3000 else { continue }
                    md += String(format: "%8.1f  %@\n", ms, n)
                }
                md += "```\n\n"
            }
        }
        csv["date"] = iso()
        csv["load"] = load
        csv["machine"] = machine()
        return (md, failed, csv)
    }

    static let historyColumns = ["date", "machine", "load",
                                 "launch.first_window_frame_ms", "launch.sidebar_populated_ms", "launch.first_terminal_frame_ms",
                                 "keystroke.isolated_p50_ms", "keystroke.isolated_p95_ms", "keystroke.burst_p95_ms", "keystroke.worst_main_stall_ms",
                                 "switch.switch_p50_ms", "switch.switch_p95_ms", "switch.blank_frame_switches", "switch.worst_main_stall_ms",
                                 "launcher.launcher_open_p95_ms", "launcher.mochi_share_ms", "launcher.worst_main_stall_ms",
                                 "replay20.cpu_pct", "replay20.instructions_M_per_s", "replay20.footprint_mb", "replay20.worst_main_stall_ms",
                                 "idle20.hidden_cpu_pct", "idle20.hidden_interrupt_wakeups_per_s", "idle20.hidden_footprint_mb", "idle20.visible_cpu_pct",
                                 "footprint.bundle_mb", "footprint.closed_fresh_footprint_mb", "footprint.closed10_footprint_mb",
                                 "footprint.open10_idle_mb", "footprint.open10_active_mb", "footprint.support_mb"]

    static func appendHistory(_ path: String, _ row: [String: String]) {
        var text = ""
        if !FileManager.default.fileExists(atPath: path) { text += historyColumns.joined(separator: ",") + "\n" }
        text += historyColumns.map { c in
            let v = row[c] ?? ""
            return v.contains(",") || v.contains(" ") ? "\"\(v.replacingOccurrences(of: "\"", with: "'"))\"" : v
        }.joined(separator: ",") + "\n"
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(text.data(using: .utf8)!); h.closeFile()
        } else {
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    // MARK: Environment

    static func iso() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: Date())
    }

    static func sysctlString(_ name: String) -> String {
        var size = 0
        sysctlbyname(name, nil, &size, nil, 0)
        guard size > 0 else { return "?" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname(name, &buf, &size, nil, 0)
        return String(cString: buf)
    }

    static func machine() -> String {
        let mem = ProcessInfo.processInfo.physicalMemory / 1_073_741_824
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "\(sysctlString("hw.model")), \(sysctlString("machdep.cpu.brand_string")), \(ProcessInfo.processInfo.processorCount) cores, \(mem) GB, macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    static func loadAverage() -> String {
        var l = [Double](repeating: 0, count: 3)
        getloadavg(&l, 3)
        return String(format: "%.2f %.2f %.2f", l[0], l[1], l[2])
    }

    /// While the screen is locked windows are occluded and SwiftTerm draws nothing (by design).
    static func screenLocked() -> Bool {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        guard let cf = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let users = cf as? [[String: Any]] else { return false }
        return users.contains { ($0["CGSSessionScreenIsLocked"] as? Bool) == true }
    }

    /// JSON can't hold NaN/inf.
    static func sanitize(_ x: Any) -> Any {
        if let d = x as? Double { return d.isFinite ? d : NSNull() }
        if let a = x as? [Any] { return a.map(sanitize) }
        if let m = x as? [String: Any] { return m.mapValues(sanitize) }
        return x
    }
}
