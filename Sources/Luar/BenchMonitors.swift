import AppKit
import Darwin
import QuartzCore
import SwiftTerm

// Measurement plumbing for `Luar --bench` (Bench.swift): resource counters, the main-thread stall
// detector (spec 9b.6, "felt performance"), a main-thread vsync tracker and the terminal frame log.
// None of this runs in a normal Mochi process.

// MARK: - Resource counters (as in the M0.5 spike, spikes/swiftterm/MochiSpike/Sources/Bench/Metrics.swift)

struct BenchUsage {
    var wallNs: UInt64 = 0
    var cpuNs: Double = 0
    var interruptWakeups: UInt64 = 0
    var idleWakeups: UInt64 = 0
    var instructions: UInt64 = 0
    var footprint: UInt64 = 0
    var energyNj: UInt64 = 0

    private static let timebase: (Double, Double) = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return (Double(tb.numer), Double(tb.denom))
    }()

    static func sample(pid: pid_t = getpid()) -> BenchUsage? {
        var ri = rusage_info_v6()
        let r = withUnsafeMutablePointer(to: &ri) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        guard r == 0 else { return nil }
        var u = BenchUsage()
        u.wallNs = BenchProbe.now()
        // Mach ticks on Apple Silicon (41.67 ns); convert with the timebase.
        u.cpuNs = Double(ri.ri_user_time + ri.ri_system_time) * timebase.0 / timebase.1
        u.interruptWakeups = ri.ri_interrupt_wkups
        u.idleWakeups = ri.ri_pkg_idle_wkups
        u.instructions = ri.ri_instructions
        u.footprint = ri.ri_phys_footprint
        u.energyNj = ri.ri_energy_nj
        return u
    }

    /// CPU %, wakeups/s, M instructions/s, footprint MB (end), CPU energy mW over [self, end].
    func delta(to e: BenchUsage) -> [String: Double] {
        let dt = Double(e.wallNs &- wallNs) / 1e9
        guard dt > 0 else { return [:] }
        return [
            "cpu_pct": (e.cpuNs - cpuNs) / (dt * 1e9) * 100,
            "interrupt_wakeups_per_s": Double(e.interruptWakeups &- interruptWakeups) / dt,
            "idle_wakeups_per_s": Double(e.idleWakeups &- idleWakeups) / dt,
            "instructions_M_per_s": Double(e.instructions &- instructions) / 1e6 / dt,
            "footprint_mb": Double(e.footprint) / 1_048_576,
            "energy_mW": Double(e.energyNj &- energyNj) / 1e6 / dt,
            "duration_s": dt,
        ]
    }
}

// MARK: - Terminal frame log

/// Times at which any SwiftTerm view finished a frame (`TerminalView.onFramePresented`: Metal command
/// buffer completed, or the end of a Core Graphics draw). Only attached views draw, so in Mochi this is
/// the frames of the pane(s) on screen. The glass time is up to one refresh later (scan-out).
enum FrameLog {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var times: [UInt64] = []

    static func install() {
        times.reserveCapacity(1 << 16)
        TerminalView.onFramePresented = {
            let t = BenchProbe.now()
            FrameLog.lock.lock(); FrameLog.times.append(t); FrameLog.lock.unlock()
        }
    }

    static func frames(after t: UInt64, before: UInt64 = .max) -> [UInt64] {
        lock.lock(); defer { lock.unlock() }
        // Recent frames are at the end; search back.
        var out: [UInt64] = []
        for x in times.reversed() {
            if x < t { break }
            if x < before { out.append(x) }
        }
        return out.reversed()
    }

    static func first(after t: UInt64) -> UInt64? {
        lock.lock(); defer { lock.unlock() }
        var best: UInt64?
        for x in times.reversed() {
            if x < t { break }
            best = x
        }
        return best
    }

    static func count() -> Int { lock.lock(); defer { lock.unlock() }; return times.count }
}

// MARK: - Main-thread stall detector

/// Watches the main run loop. A "busy chunk" runs from the run loop waking (afterWaiting) to it going
/// back to sleep (beforeWaiting, after Core Animation's commit). While a chunk runs nothing new can be
/// committed to the screen, so any chunk longer than one refresh is a visible hitch. Optionally a
/// watchdog thread samples the main thread's stack (frame-pointer walk, no allocation while it is
/// suspended) during long chunks, or continuously in profile mode (launch), for a poor man's profiler.
final class StallMonitor: @unchecked Sendable {
    static let shared = StallMonitor()

    struct Stall {
        var start: UInt64
        var durationNs: UInt64
        var samples: [[UInt]]
        var label: String
    }

    private let lock = NSLock()
    private var busySince: UInt64 = 0
    private var chunk: UInt64 = 0
    private var chunkSamples: [[UInt]] = []
    private var stalls: [Stall] = []
    private var collecting = false
    private(set) var thresholdNs: UInt64 = 16_666_667
    private var profile = false
    /// Every stack sampled in profile mode, with its time.
    private var profileSamples: [(t: UInt64, stack: [UInt])] = []
    private var label = ""

    private var mainThread: thread_act_t = 0
    private var stackLo: UInt = 0
    private var stackHi: UInt = 0
    private var watchdog: Thread?
    private var watchdogRunning = false
    private var sampleIntervalUs: UInt32 = 2000

    /// One-shot callbacks run on the main thread right after the next Core Animation commit.
    private var commitHooks: [(UInt64) -> Void] = []
    /// Persistent per-commit callback (launch milestones).
    var everyCommit: ((UInt64) -> Void)?

    /// Main thread only. `busyFrom` is when the current (first) chunk began, e.g. process spawn.
    func install(busyFrom: UInt64) {
        mainThread = mach_thread_self()
        let main = pthread_self()   // install() runs on the main thread
        stackHi = UInt(bitPattern: pthread_get_stackaddr_np(main))
        stackLo = stackHi - UInt(pthread_get_stacksize_np(main))
        busySince = busyFrom
        chunk = 1
        let rl = CFRunLoopGetMain()
        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, Int(Int32.min)) { [unowned self] _, _ in
            let t = BenchProbe.now()
            lock.lock(); busySince = t; chunk += 1; chunkSamples.removeAll(keepingCapacity: true); lock.unlock()
        }
        // After CA's commit observer (order 2,000,000), so "now" is when the frame was handed off.
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                                                       true, 2_100_000) { [unowned self] _, activity in
            let t = BenchProbe.now()
            lock.lock()
            let since = busySince
            var hooks: [(UInt64) -> Void] = []
            if activity == .beforeWaiting {
                if since != 0, collecting, t &- since > thresholdNs {
                    stalls.append(Stall(start: since, durationNs: t &- since, samples: chunkSamples, label: label))
                }
                busySince = 0
                chunk += 1
                chunkSamples.removeAll(keepingCapacity: true)
                hooks = commitHooks
                commitHooks.removeAll()
            }
            let every = everyCommit
            lock.unlock()
            if activity == .beforeWaiting {
                for h in hooks { h(t) }
                every?(t)
            }
        }
        CFRunLoopAddObserver(rl, wake, .commonModes)
        CFRunLoopAddObserver(rl, sleep, .commonModes)
    }

    /// Runs `hook(t)` after the next commit (main thread).
    func afterNextCommit(_ hook: @escaping (UInt64) -> Void) {
        lock.lock(); commitHooks.append(hook); lock.unlock()
    }

    /// Starts recording stalls longer than `thresholdNs`. `sample`: capture stacks during stalls.
    /// `profile`: capture stacks continuously while the main thread is busy.
    func start(thresholdNs: UInt64, sample: Bool, profile: Bool = false, intervalUs: UInt32 = 2000, label: String = "") {
        lock.lock()
        self.thresholdNs = thresholdNs
        self.profile = profile
        self.label = label
        sampleIntervalUs = intervalUs
        collecting = true
        lock.unlock()
        if sample || profile { startWatchdog() }
    }

    func setLabel(_ s: String) { lock.lock(); label = s; lock.unlock() }

    /// Stops and returns what was recorded since `start` (and clears it).
    func stop() -> (stalls: [Stall], profile: [(t: UInt64, stack: [UInt])]) {
        watchdogRunning = false
        lock.lock(); defer { lock.unlock() }
        collecting = false
        let s = stalls, p = profileSamples
        stalls = []; profileSamples = []
        return (s, p)
    }

    /// The chunk running right now, if the main thread is busy (for "longest chunk so far" checks).
    func currentBusyNs() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        return busySince == 0 ? 0 : BenchProbe.now() &- busySince
    }

    private func startWatchdog() {
        guard !watchdogRunning else { return }
        watchdogRunning = true
        let t = Thread { [self] in watch() }
        t.name = "mochi.bench.watchdog"
        t.qualityOfService = .userInteractive
        t.start()
        watchdog = t
    }

    private func watch() {
        let maxFrames = 128
        let buf = UnsafeMutablePointer<UInt>.allocate(capacity: maxFrames)
        defer { buf.deallocate() }
        while watchdogRunning {
            usleep(sampleIntervalUs)
            lock.lock()
            let since = busySince, id = chunk, prof = profile, thr = thresholdNs
            lock.unlock()
            guard since != 0 else { continue }
            let now = BenchProbe.now()
            guard prof || now &- since > thr / 2 else { continue }
            let n = captureMainStack(into: buf, max: maxFrames)
            guard n > 0 else { continue }
            let stack = Array(UnsafeBufferPointer(start: buf, count: n))
            lock.lock()
            if prof { profileSamples.append((now, stack)) }
            if chunk == id, chunkSamples.count < 4000 { chunkSamples.append(stack) }
            lock.unlock()
        }
    }

    /// Suspends the main thread, reads pc + the frame-pointer chain into `buf` (no allocation while
    /// suspended: main may hold the malloc lock), resumes it.
    private func captureMainStack(into buf: UnsafeMutablePointer<UInt>, max: Int) -> Int {
        guard thread_suspend(mainThread) == KERN_SUCCESS else { return 0 }
        defer { thread_resume(mainThread) }
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &state) { p in
            p.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_get_state(mainThread, thread_state_flavor_t(ARM_THREAD_STATE64), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let mask: UInt = 0x0000_000F_FFFF_FFFF   // strip pointer-auth bits (arm64e system frames)
        var n = 0
        buf[n] = UInt(state.__pc) & mask; n += 1
        var fp = UInt(state.__fp)
        while n < max, fp >= stackLo, fp + 16 <= stackHi, fp & 7 == 0 {
            guard let p = UnsafePointer<UInt>(bitPattern: fp) else { break }
            let next = p[0]
            let ret = p[1] & mask
            if ret == 0 { break }
            buf[n] = ret; n += 1
            if next <= fp { break }
            fp = next
        }
        return n
    }
}

// MARK: - Symbols

/// Turns sampled addresses into "image`symbol" strings: dladdr for system images, `atos` for Mochi's
/// own (non-exported) functions. Run after measuring.
enum BenchSymbols {
    static func symbolicate(_ addrs: Set<UInt>) -> [UInt: String] {
        var out: [UInt: String] = [:]
        var mine: [UInt] = []
        var exeBase: UInt = 0
        let exe = (Bundle.main.executablePath ?? CommandLine.arguments[0])
        let exeReal = (exe as NSString).resolvingSymlinksInPath
        for a in addrs {
            var info = Dl_info()
            // Return addresses point after the call; look up a - 1.
            guard dladdr(UnsafeRawPointer(bitPattern: max(a, 1) - 1), &info) != 0 else { out[a] = String(format: "0x%lx", a); continue }
            let image = info.dli_fname.map { String(cString: $0) } ?? "?"
            let base = UInt(bitPattern: info.dli_fbase)
            if (image as NSString).resolvingSymlinksInPath == exeReal {
                exeBase = base
                mine.append(a)
                continue
            }
            let short = (image as NSString).lastPathComponent
            let sym = info.dli_sname.map { String(cString: $0) } ?? String(format: "+0x%lx", a - base)
            out[a] = "\(short)`\(demangle(sym))"
        }
        if !mine.isEmpty {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/atos")
            p.arguments = ["-o", exeReal, "-l", String(format: "0x%lx", exeBase)] + mine.map { String(format: "0x%lx", $0 - 1) }
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
                for (i, a) in mine.enumerated() {
                    var s = i < lines.count ? String(lines[i]) : String(format: "0x%lx", a)
                    // "symbol (in Mochi) (File.swift:12)" → "Mochi`symbol (File.swift:12)"
                    s = s.replacingOccurrences(of: " (in Mochi)", with: "")
                    out[a] = "Mochi`" + shorten(s)
                }
            }
        }
        return out
    }

    private static func demangle(_ s: String) -> String { shorten(s) }

    /// Trims Swift's verbose signatures to something readable in a table.
    static func shorten(_ s: String) -> String {
        var r = s
        for noise in ["Swift.", "__C.", "Foundation.", "AppKit."] { r = r.replacingOccurrences(of: noise, with: "") }
        r = r.replacingOccurrences(of: "closure #1 in ", with: "{} in ")
        if r.count > 160 { r = String(r.prefix(157)) + "…" }
        return r
    }
}

// MARK: - Main-thread vsync tracker

/// A display link on the main run loop for the length of a measured flow. Each callback's timestamp
/// is a vsync; a gap of more than ~1.5 refresh periods between callbacks means the main thread missed
/// a frame (a hitch the user can see in anything that animates or updates). Costs one main-thread
/// wakeup per frame, so it is only on during "felt" passes, never during CPU/wakeup measurements.
@MainActor
final class VsyncMonitor: NSObject {
    private var link: CADisplayLink?
    private(set) var stamps: [CFTimeInterval] = []
    private(set) var period: CFTimeInterval = 1.0 / 60

    func start(on view: NSView) {
        stamps.removeAll(keepingCapacity: true)
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        stamps.append(l.timestamp)
        let d = l.duration
        if d > 0 { period = d }
    }

    /// frames seen, dropped vsyncs, worst gap (ms), gaps over one refresh (hitches).
    func stop() -> [String: Double] {
        link?.invalidate()
        link = nil
        guard stamps.count > 2 else { return ["vsync_frames": Double(stamps.count)] }
        var dropped = 0, hitches = 0
        var worst = 0.0
        for i in 1..<stamps.count {
            let gap = stamps[i] - stamps[i - 1]
            worst = max(worst, gap)
            let missed = Int((gap / period).rounded()) - 1
            if missed > 0 { dropped += missed; hitches += 1 }
        }
        let expected = Double(stamps.count - 1 + dropped)
        return [
            "vsync_frames": Double(stamps.count),
            "vsync_dropped": Double(dropped),
            "vsync_dropped_pct": expected > 0 ? Double(dropped) / expected * 100 : 0,
            "vsync_hitches": Double(hitches),
            "vsync_worst_gap_ms": worst * 1000,
            "refresh_ms": period * 1000,
        ]
    }
}

// MARK: - Small statistics

enum BenchStats {
    static func percentile(_ xs: [Double], _ p: Double) -> Double {
        guard !xs.isEmpty else { return .nan }
        let s = xs.sorted()
        let r = p / 100 * Double(s.count - 1)
        let lo = Int(r.rounded(.down)), hi = Int(r.rounded(.up))
        return s[lo] + (s[hi] - s[lo]) * (r - Double(lo))
    }
    static func median(_ xs: [Double]) -> Double { percentile(xs, 50) }
}
