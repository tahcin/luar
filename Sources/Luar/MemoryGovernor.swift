import AppKit
import Darwin

// V8 (spec 9b.5, 9b.6): when the Mac runs short of memory, Mochi gives some back, quietly.
//
// DispatchSource memory-pressure events (and the level at start, from kern.memorystatus_vm_pressure_level)
// drive three steps:
// It never touches a Claude process: no closing, pausing, signalling or restarting a session, ever (the
// person's rule; V8 hibernation was removed). Only Mochi's own memory and work:
// - warning:  again every 60 s while the warning lasts: drop caches: malloc returns
//             free pages to the system (malloc_zone_pressure_relief, off main), the resume-list cache is
//             emptied, and URLCache too.
// - critical: the same, plus: Activity indexing pauses (resumes after
//             2 minutes back at normal) and hidden tabs' scrollback is trimmed to 2,000 lines.
// - normal:   restarts what was paused. Scrollback capacity comes back; trimmed lines don't.
//
// Quiet (9b.6): nothing happens while the user is typing, scrolling or clicking anywhere (it waits until
// input has been idle for 3 s), the heavy parts run off the main thread, and it says so once per launch,
// in one line (a toast in the window when it's open).

@MainActor
final class MemoryGovernor {
    enum Level: String { case normal, warning, critical }

    private unowned let tabs: TabsModel
    private var source: DispatchSourceMemoryPressure?
    private(set) var level: Level = .normal
    private var pendingAct: DispatchSourceTimer?
    private var repeatTimer: DispatchSourceTimer?
    private var pausedActivity = false
    private var resumeActivity: DispatchWorkItem?
    private var trimmed = Set<UUID>()
    private var announced = false
    private(set) var log: [String] = []
    private(set) var lastActMs: Double = 0

    static let inputIdleNeeded: TimeInterval = 3
    static let trimTo = 2_000

    init(tabs: TabsModel) {
        self.tabs = tabs
    }

    private func note(_ s: String) {
        log.append("\(Fmt.time(Date())) \(s)")
        if log.count > 40 { log.removeFirst(log.count - 40) }
    }

    func start() {
        guard source == nil else { return }
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        src.setEventHandler { [weak self, weak src] in
            guard let ev = src?.data else { return }
            MainActor.assumeIsolated {
                self?.changed(ev.contains(.critical) ? .critical : ev.contains(.warning) ? .warning : .normal, source: "event")
            }
        }
        source = src
        src.resume()
        // Already under pressure at launch: no event will say so until it changes.
        let now = MacMemory.read().pressure
        if now != .normal {
            // Give launch (and session restore) a minute before doing anything.
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.level == .normal else { return }
                    let p = MacMemory.read().pressure
                    if p != .normal { self.changed(p == .critical ? .critical : .warning, source: "at launch") }
                }
            }
        }
    }

    func stop() {
        source?.cancel(); source = nil
        pendingAct?.cancel(); pendingAct = nil
        repeatTimer?.cancel(); repeatTimer = nil
    }

    /// A pressure change (from the source, or `v8 governor` for tests). `now` skips the input-idle wait.
    func changed(_ new: Level, source: String, now: Bool = false) {
        let old = level
        level = new
        note("level \(old.rawValue) → \(new.rawValue) (\(source))")
        switch new {
        case .normal:
            pendingAct?.cancel(); pendingAct = nil
            repeatTimer?.cancel(); repeatTimer = nil
            relax()
        case .warning, .critical:
            guard MochiSettings.memoryGovernor else { note("governor off in Settings"); return }
            if now { act() } else { actWhenQuiet() }
        }
    }

    /// Seconds since any keyboard, mouse or scroll input on this Mac.
    static var secondsSinceInput: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// Acts once input has been idle for `inputIdleNeeded`. One-shot checks, each timed for the earliest
    /// moment input could have been idle long enough (not a 1 Hz poll: under a lasting warning that woke
    /// Mochi every second for as long as the user kept typing in any app).
    private func actWhenQuiet() {
        guard pendingAct == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.setEventHandler { [weak self, weak t] in
            MainActor.assumeIsolated {
                guard let self, let t else { return }
                let idle = Self.secondsSinceInput
                guard idle >= Self.inputIdleNeeded else {
                    t.schedule(deadline: .now() + max(0.5, Self.inputIdleNeeded - idle), leeway: .milliseconds(250))
                    return
                }
                self.pendingAct?.cancel(); self.pendingAct = nil
                self.act()
            }
        }
        t.schedule(deadline: .now() + max(0.5, Self.inputIdleNeeded - Self.secondsSinceInput), leeway: .milliseconds(250))
        pendingAct = t
        t.resume()
    }

    /// One governor pass. Main-thread part: a few milliseconds per run loop turn at most; the rest is
    /// queued (r1-perf P1-5).
    func act() {
        guard level != .normal else { return }
        let t0 = CACurrentMediaTime()
        let critical = level == .critical
        dropCaches()
        if critical {
            tabs.spares.purge()   // the pre-warmed shell; the next Claude start makes a new one
            pauseActivity()
            trimHiddenScrollback()
        }
        lastActMs = (CACurrentMediaTime() - t0) * 1000
        note("act \(level.rawValue): caches dropped\(critical ? ", activity paused, scrollback trimmed" : "") (main \(String(format: "%.2f", lastActMs)) ms)")
        if !announced, critical {
            announced = true
            announce("Memory is very tight: \(AppName.shown) freed its caches and paused Activity indexing. Your sessions are untouched.")
        }
        // Keep at it while the pressure lasts, once a minute, still only when input is idle.
        if repeatTimer == nil {
            let r = DispatchSource.makeTimerSource(queue: .main)
            r.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(10))
            r.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // The kernel may settle back without an event reaching us (e.g. after "at launch").
                    if MacMemory.read().pressure == .normal { self.changed(.normal, source: "recheck") } else { self.actWhenQuiet() }
                }
            }
            repeatTimer = r
            r.resume()
        }
    }

    /// Main-thread cost: dropping the detached Metal renderers (one per run loop turn).
    /// The cache purges run on a utility queue: URLCache's purge alone took 73 ms on main (r1-perf
    /// P1-5).
    private func dropCaches() {
        SwiftTermCore.releaseWarmRenderers()
        MainWindowController.existing?.releaseCaches()   // V15: launcher prebuild, recent sessions
        if Look.akari { EarlierIndex.shared.purge() }
        DispatchQueue.global(qos: .utility).async {
            PastSessionIndex.shared.purge()
            URLCache.shared.removeAllCachedResponses()
            let before = SessionResources.ownFootprint()
            let freed = malloc_zone_pressure_relief(nil, 0)
            let after = SessionResources.ownFootprint()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.note("malloc relief: \(SessionResources.bytes(UInt64(freed))) released, footprint \(SessionResources.bytes(before)) → \(SessionResources.bytes(after))")
                }
            }
        }
    }

    private func pauseActivity() {
        resumeActivity?.cancel(); resumeActivity = nil
        // Test instances never start it; only pause what the app runs.
        guard !pausedActivity, ActivityIndex.runsHere else { return }
        ActivityIndex.shared.stop()
        pausedActivity = true
    }

    /// Hidden tabs keep 2,000 lines (the spec's floor) until pressure is back to normal. One tab per
    /// main run loop turn (each trim is ~11 ms with a full scrollback; 20 in one turn stalled main
    /// 229 ms, r1-perf P1-5), and the chain stops as soon as the user touches the keyboard or mouse;
    /// the next pass (once a minute while the pressure lasts) carries on.
    private func trimHiddenScrollback() {
        guard SwiftTermCore.scrollbackLines > Self.trimTo else { return }
        let shown = tabs.visibleTabIDs?() ?? []
        let ids = tabs.tabs.map(\.id).filter { $0 != tabs.selectedID && !shown.contains($0) && !trimmed.contains($0) }
        trimNext(ids[...])
    }

    private func trimNext(_ ids: ArraySlice<UUID>) {
        guard let id = ids.first, level == .critical else { return }
        guard Self.secondsSinceInput >= 1 else { note("trim paused: input"); return }
        // Re-checked each turn: the tab may have been shown or closed meanwhile.
        let shown = tabs.visibleTabIDs?() ?? []
        if id != tabs.selectedID, !shown.contains(id), let core = tabs.tab(id)?.core as? SwiftTermCore {
            core.terminalView.changeScrollback(Self.trimTo)
            trimmed.insert(id)
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.trimNext(ids.dropFirst()) }
        }
    }

    private func restoreNext(_ ids: ArraySlice<UUID>) {
        guard let id = ids.first else { return }
        (tabs.tab(id)?.core as? SwiftTermCore)?.terminalView.changeScrollback(SwiftTermCore.scrollbackLines)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.restoreNext(ids.dropFirst()) }
        }
    }

    private func relax() {
        if !trimmed.isEmpty {
            // Capacity back one tab per turn, like the trim.
            restoreNext(Array(trimmed)[...])
            trimmed = []
        }
        if pausedActivity {
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.level == .normal, self.pausedActivity else { return }
                    self.pausedActivity = false
                    ActivityIndex.shared.start()
                    self.note("activity indexing resumed")
                }
            }
            resumeActivity = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: item)
        }
    }

    private func announce(_ text: String) {
        note("told the user: \(text)")
        guard let window = MainWindowController.existing?.window, window.isVisible else { return }
        MToast.show(text, symbol: "moon", in: window, duration: 6)
    }

    func debugState() -> String {
        (["governor: enabled=\(MochiSettings.memoryGovernor) level=\(level.rawValue) mac=\(MacMemory.read().pressure.title) inputIdle=\(String(format: "%.1f", Self.secondsSinceInput))s pausedActivity=\(pausedActivity) trimmed=\(trimmed.count) lastAct=\(String(format: "%.2f", lastActMs))ms"]
         + log.suffix(12).map { "  " + $0 }).joined(separator: "\n")
    }
}
