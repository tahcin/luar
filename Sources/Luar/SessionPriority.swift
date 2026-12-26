import AppKit
import Darwin

// V8 (spec 9b.5, 9b.6): sessions the user isn't looking at run at background priority.
//
// setpriority(PRIO_DARWIN_PROCESS, pid, PRIO_DARWIN_BG) puts a whole process (all its threads) in the
// Darwin background band: efficiency cores and low CPU priority, throttled disk I/O, and background-class
// network traffic that yields to foreground traffic. Checked on this Mac (macOS 27, M1): children forked
// and exec'd after the call inherit it (ps shows PRI 4 for them), and clearing it on a parent does NOT
// clear it on children already running, so every change is applied to each process of the tree.
// getpriority(PRIO_DARWIN_PROCESS) always returns 0; proc_pidinfo's pti_priority (4 vs ~31) is what
// shows the state (SessionResources.taskPriority, `v8 report`, `ps -o pri`).
//
// Who stays at full speed (9b.6, conservative):
// - the focused tab and every tab shown in a pane;
// - a tab used in the last 2 minutes (quick back-and-forth never throttles);
// - a tab that just asked for the user (notification, finished, waiting) for 60 s;
// - a tab still working on a turn the user started while looking at it (status working and focused in the
//   last 10 minutes): the user is waiting on that;
// - a tab pinned "Full speed".
// Everything else descending from Mochi's own tab shells goes to background; nothing else is touched
// (only pids found under a TerminalTab's shell, re-checked with their start time before each call).
//
// Main-thread cost: the decision per tab is a few comparisons; the tree walk (one sysctl) and the
// setpriority calls run on a utility queue. Returning to full speed is done first for the tab's shell pid
// on main (one syscall, so a resumed Claude starts at full speed) and then for its tree off main.
// Passes: on every focus change, and every 15 s while some tab is (or should be) in background.

@MainActor
final class SessionPriority {
    private unowned let tabs: TabsModel
    var visibleTabIDs: () -> Set<UUID> = { [] }

    nonisolated static let recentGrace: TimeInterval = 120
    nonisolated static let notifiedGrace: TimeInterval = 60
    nonisolated static let awaitedWindow: TimeInterval = 600

    private var lastFocused: [UUID: Date] = [:]
    private var boostedUntil: [UUID: Date] = [:]
    private var timer: DispatchSourceTimer?
    private var pending = false
    private let queue = DispatchQueue(label: "mochi.v8.priority", qos: .utility)
    /// pid → (start time, background?) for every process this class changed. Queue only.
    nonisolated(unsafe) private var applied: [pid_t: (start: Double, bg: Bool)] = [:]
    /// Main-thread copy of which tabs are in background, for the UI and debug.
    private(set) var backgroundTabs = Set<UUID>()
    private(set) var lastPassMs: Double = 0
    /// The plan last sent to the queue and when, so an unchanged plan skips the process scan.
    private var lastPlanKey = ""
    private var lastScanAt = Date.distantPast
    nonisolated static let rescanEvery: TimeInterval = 120

    init(tabs: TabsModel) {
        self.tabs = tabs
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            // Sessions die with Mochi, but a daemon one of them double-forked must not stay throttled.
            MainActor.assumeIsolated { self?.restoreAllSync() }
        }
    }

    // MARK: hooks

    func focusChanged(from old: UUID?, to new: UUID?) {
        let now = Date()
        if let old { lastFocused[old] = now }
        if let new {
            lastFocused[new] = now
            normalNow(new)
        }
        schedule()
    }

    /// The tab wants the user (or is about to be shown): full speed at once, for a while.
    func boost(_ id: UUID, for seconds: TimeInterval = SessionPriority.notifiedGrace) {
        boostedUntil[id] = Date().addingTimeInterval(seconds)
        if backgroundTabs.contains(id) { normalNow(id) }
        schedule()
    }

    func forget(_ id: UUID) {
        lastFocused[id] = nil
        boostedUntil[id] = nil
        backgroundTabs.remove(id)
    }

    /// Settings or pins changed, or a status changed: re-decide soon.
    func schedule() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.pending = false
                self?.pass()
            }
        }
    }

    // MARK: deciding

    func wantsBackground(_ t: TerminalTab, now: Date = Date()) -> Bool {
        guard MochiSettings.backgroundPriority, t.core.isRunning, t.core.shellPid > 1 else { return false }
        if t.id == tabs.selectedID || t.id == tabs.focusedTabID || visibleTabIDs().contains(t.id) { return false }
        if let until = boostedUntil[t.id], until > now { return false }
        let last = lastFocused[t.id] ?? t.startedAt
        if now.timeIntervalSince(last) < Self.recentGrace { return false }
        if t.state == .working, now.timeIntervalSince(last) < Self.awaitedWindow { return false }
        if t.state == .waiting { return false }
        if SessionPins.isFullSpeed(tabId: t.id, sessionId: t.live?.claudeSessionId) { return false }
        return true
    }

    /// Held while any session is working: keeps Mochi itself out of App Nap, which would otherwise put
    /// it (and every tab shell it spawns while napped) in the background band, so its pty reading could
    /// fall behind a streaming Claude. Released when everything is idle, so an idle Mochi still naps.
    private var napActivity: NSObjectProtocol?

    private func updateAppNap() {
        let working = tabs.tabs.contains { $0.isWorking }
        if working, napActivity == nil {
            napActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                                 reason: "Claude sessions are working")
        } else if !working, let a = napActivity {
            ProcessInfo.processInfo.endActivity(a)
            napActivity = nil
        }
    }

    private func pass() {
        updateAppNap()
        let now = Date()
        var plan: [(id: UUID, shell: pid_t, bg: Bool)] = []
        for t in tabs.tabs where t.core.shellPid > 1 {
            plan.append((t.id, t.core.shellPid, wantsBackground(t, now: now)))
        }
        backgroundTabs = Set(plan.filter(\.bg).map(\.id))
        // Idle (spec 6a): the 15 s timer re-decides, but when the decision is the one already applied
        // there is nothing to scan for. Processes born since inherit their parent's band, so the tree
        // only needs a fresh walk now and then (a daemon reparented out of a tree, a missed child).
        let planKey = plan.map { "\($0.shell):\($0.bg ? 1 : 0)" }.joined(separator: ",")
        if planKey == lastPlanKey, now.timeIntervalSince(lastScanAt) < Self.rescanEvery {
            refreshTimer(anyBackground: tabs.tabs.contains { $0.core.isRunning && $0.id != tabs.selectedID })
            return
        }
        lastPlanKey = planKey
        lastScanAt = now
        let ownPid = getpid()
        queue.async { [weak self] in
            guard let self else { return }
            let t0 = CACurrentMediaTime()
            let table = ProcessStats.table()
            let children = ProcessStats.children(table)
            var desired: [pid_t: (start: Double, bg: Bool)] = [:]
            for item in plan {
                for node in ProcessStats.tree(item.shell, in: table, children: children) where node.proc.pid != ownPid {
                    // A process under two tabs can't happen (trees are disjoint); full speed wins anyway.
                    let bg = item.bg && (desired[node.proc.pid]?.bg ?? true)
                    desired[node.proc.pid] = (node.proc.startTime, bg)
                }
            }
            self.apply(desired, table: table)
            let ms = (CACurrentMediaTime() - t0) * 1000
            DispatchQueue.main.async { MainActor.assumeIsolated { self.lastPassMs = ms } }
        }
        // Grace periods run out with no event to say so: keep passing while any tab is off screen.
        refreshTimer(anyBackground: tabs.tabs.contains { $0.core.isRunning && $0.id != tabs.selectedID })
    }

    /// Queue only. Changes exactly the processes whose wanted state differs from what we last set.
    nonisolated private func apply(_ desired: [pid_t: (start: Double, bg: Bool)], table: [pid_t: ProcessStats.Proc]) {
        for (pid, want) in desired {
            let have = applied[pid]
            if let have, have.start == want.start, have.bg == want.bg { continue }
            // A process we never touched that should run normally: leave it untouched (it inherited
            // normal priority, or a background state someone else chose).
            // …unless it is in background anyway: it was born under a parent we had put there.
            if have == nil, !want.bg, SessionResources.taskPriority(pid).map({ $0 <= 4 }) != true { continue }
            if setpriority(PRIO_DARWIN_PROCESS, id_t(pid), want.bg ? PRIO_DARWIN_BG : 0) == 0 {
                applied[pid] = want
            }
        }
        // Processes we changed that left every tab's tree (reparented daemons) go back to normal.
        for (pid, have) in applied where desired[pid] == nil {
            if have.bg, let p = table[pid], p.startTime == have.start { _ = setpriority(PRIO_DARWIN_PROCESS, id_t(pid), 0) }
            applied[pid] = nil
        }
    }

    /// One syscall on main: the tab's shell back to normal right now (so anything it starts next, such as
    /// a resumed Claude, starts at full speed). Its tree follows off main in the same pass.
    private func normalNow(_ id: UUID) {
        guard let t = tabs.tab(id), t.core.shellPid > 1 else { return }
        // The shell and the claude under it (SessionStore already knows its pid): two syscalls.
        let pids = [t.core.shellPid] + (t.live?.claudePid.map { [$0] } ?? [])
        for pid in pids { _ = setpriority(PRIO_DARWIN_PROCESS, id_t(pid), 0) }
        backgroundTabs.remove(id)
        queue.async { [weak self] in
            guard let self else { return }
            for pid in pids { if var a = self.applied[pid] { a.bg = false; self.applied[pid] = a } }
        }
    }

    nonisolated private func restoreAllLocked() {
        let table = ProcessStats.table()
        for (pid, have) in applied where have.bg {
            if let p = table[pid], p.startTime == have.start { _ = setpriority(PRIO_DARWIN_PROCESS, id_t(pid), 0) }
        }
        applied = [:]
    }

    private func restoreAllSync() { queue.sync { restoreAllLocked() } }

    /// Everything back to normal (setting turned off).
    func restoreAll() {
        backgroundTabs = []
        lastPlanKey = ""
        queue.async { [weak self] in self?.restoreAllLocked() }
    }

    private func refreshTimer(anyBackground: Bool) {
        if !anyBackground { timer?.cancel(); timer = nil; return }
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(5))
        t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.pass() } }
        timer = t
        t.resume()
    }

    func debugState() -> String {
        let now = Date()
        var out = ["priority: enabled=\(MochiSettings.backgroundPriority) appNapHeld=\(napActivity != nil) mochiPri=\(SessionResources.taskPriority(getpid()).map(String.init) ?? "?") lastPass=\(String(format: "%.2f", lastPassMs))ms timer=\(timer != nil)"]
        for t in tabs.tabs {
            let pri = SessionResources.taskPriority(t.core.shellPid).map(String.init) ?? "?"
            out.append("  \(t.id.uuidString.prefix(8)) wantsBG=\(wantsBackground(t, now: now)) shellPri=\(pri) state=\(t.state)")
        }
        return out.joined(separator: "\n")
    }
}

// MARK: - Per-session switch

/// "Full speed": the session's tree never goes to background priority. Stored by Claude session id, so it
/// survives restarts and resumes; a tab without a session id yet is pinned by tab id (in memory).
@MainActor
enum SessionPins {
    static let didChange = Notification.Name("MochiSessionPinsChanged")
    private static var fullTabs = Set<UUID>()
    private static let fullKey = MochiSettings.Key.fullSpeedSessions.rawValue

    /// Read from defaults once, then kept in step by `setFullSpeed` (the 15 s priority pass asks per tab).
    private static var cachedIds: Set<String>?
    private static func ids() -> Set<String> {
        if let c = cachedIds { return c }
        let s = Set(UserDefaults.standard.stringArray(forKey: fullKey) ?? [])
        cachedIds = s
        return s
    }

    static func isFullSpeed(tabId: UUID, sessionId: String?) -> Bool {
        fullTabs.contains(tabId) || sessionId.map { ids().contains($0) } == true
    }

    static func setFullSpeed(_ on: Bool, tabId: UUID, sessionId: String?) {
        if on { fullTabs.insert(tabId) } else { fullTabs.remove(tabId) }
        if let sessionId {
            var s = ids()
            if on { s.insert(sessionId) } else { s.remove(sessionId) }
            // Keep the list short: the newest 200 pins.
            let kept = Array(s.sorted().suffix(200))
            UserDefaults.standard.set(kept, forKey: fullKey)
            cachedIds = Set(kept)
            MochiSettings.changed(fullKey)
        }
        NotificationCenter.default.post(name: didChange, object: nil, userInfo: ["tab": tabId])
    }
}
