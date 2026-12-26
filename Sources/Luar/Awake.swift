import AppKit
import Combine
import IOKit.ps
import IOKit.pwr_mgt

// Two separate things keep the Mac awake:
// - AwakeController, the manual switch: `disablesleep`, lid closed too, with a heat cut-off. Always starts off.
// - AutoAwake: while a session in Mochi works, an ordinary idle-sleep assertion. A closed lid still sleeps.

/// Keep-awake mode, carried over from an earlier app: the Mac stays awake with the lid closed so
/// Claude Code sessions keep working. Owns everything that touches the system: pmset
/// through sudo, the IOKit power assertion and the heat cut-off.
///
/// Safety rule: the Mac must never be left with `disablesleep 1` unless the
/// person deliberately switched it on. Every path that ends awake mode
/// (toggle, quit, signal, heat, launch reconcile) goes through `turnOff`.
@MainActor
final class AwakeController: ObservableObject {
    enum Heat { case normal, warm, cutOff }

    @Published private(set) var isOn = false { didSet { display.follow(manual: isOn, auto: auto.isHolding) } }
    @Published private(set) var onSince: Date?
    @Published private(set) var setupNeeded = false
    @Published private(set) var heat: Heat = .normal

    /// The automatic part, for as long as a session works.
    let auto = AutoAwake()
    /// The display too, when Settings says so and one of the two holds the Mac awake.
    private let display = AwakeDisplay()

    /// Posts a user notification (the heat cut-off).
    var notify: (String, String) -> Void = { _, _ in }

    private var assertionID: IOPMAssertionID = 0
    private var hasAssertion = false
    private var watchdog: Process?
    private var thermalObserver: NSObjectProtocol?
    private var pollTask: Task<Void, Never>?
    private var signalSources: [DispatchSourceSignal] = []
    private var didShutDown = false

    private let defaults = UserDefaults.standard
    private let wasOnKey = "keepAwake"

    /// The Mac has one sleep setting, and only the installed app may change it. Every other copy (AppCopy) reads and
    /// writes nothing here: starting one used to switch off the person's Keep awake.
    static var isOwner: Bool { AppCopy.isInstalled && !AppIdentity.isRehearsal }

    // MARK: Lifecycle

    /// `startOn` is only for an explicit hand-over (the installer passes `--keep-awake` when an earlier app
    /// was on), never for restoring state after a quit or crash.
    func start(startOn: Bool = false) {
        guard Self.isOwner else { installSignalHandlers(); return }
        // Never restore awake mode after a restart or crash. Start off and
        // make sure the system agrees.
        if defaults.bool(forKey: wasOnKey) {
            NSLog("Mochi: last session ended while kept awake. Starting off.")
        }
        defaults.set(false, forKey: wasOnKey)
        installSignalHandlers()

        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHeat() }
        }

        auto.onHold = { [weak self] in if let self { self.display.follow(manual: self.isOn, auto: self.auto.isHolding) } }
        checkHeat()
        // The reconcile spawns `sudo pmset` (~60 ms): run it off the main thread (spec 9b.6: no process
        // work on the main thread), then apply the verdict; a switch-on that lands first is re-checked.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let ok = Power.setSleepDisabled(false)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.isOn {
                        // Switched on while the reconcile ran: make sure "on" is what the system has.
                        self.refresh()
                        return
                    }
                    self.setupNeeded = !ok
                    if self.setupNeeded { NSLog("Mochi: sudo rule missing, run build.sh") }
                    if startOn && !self.setupNeeded { self.turnOn() }
                }
            }
        }
    }


    /// Ends awake mode on the way out. Safe to call more than once.
    func shutDown() {
        guard !didShutDown else { return }
        didShutDown = true
        auto.end()
        guard Self.isOwner else { return }
        pollTask?.cancel()
        turnOff()
        // Belt and braces: force the system flag even if we thought we were off.
        _ = Power.setSleepDisabled(false)
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    TabRestore.finish()
                    self?.shutDown()
                    exit(0)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: Awake mode

    func toggle() {
        guard Self.isOwner else { return }
        isOn ? turnOff() : turnOn()
    }

    func turnOn() {
        guard Self.isOwner, !isOn else { return }
        guard Power.setSleepDisabled(true) else {
            setupNeeded = true
            refresh()
            return
        }
        setupNeeded = false
        hasAssertion = Power.holdAssertion(&assertionID)
        isOn = true
        onSince = Date()
        if heat == .cutOff { heat = .normal }
        defaults.set(true, forKey: wasOnKey)
        watchdog = Power.startWatchdog()
        startPoll()
        // The heat notification only fires on a change, so check now in case
        // the Mac is already too hot.
        checkHeat()
    }

    func turnOff() {
        if hasAssertion {
            IOPMAssertionRelease(assertionID)
            hasAssertion = false
        }
        let ok = Power.setSleepDisabled(false)
        if !ok && Power.sleepDisabled() == true { setupNeeded = true }
        watchdog?.terminate()
        watchdog = nil
        pollTask?.cancel()
        pollTask = nil
        isOn = false
        onSince = nil
        defaults.set(false, forKey: wasOnKey)
    }

    /// Backup poll while awake mode is on: heat (in case a thermal notification is missed), plus drift
    /// between what we think and what pmset says. Every 60 s with 10 s tolerance; it spawns `pmset`,
    /// so it never runs while off (spec 6a: no timers at idle). While off, launch, opening the popover
    /// and thermal notifications cover it.
    private func startPoll() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
                guard !Task.isCancelled else { return }
                self?.checkHeat()
                self?.refresh()
            }
        }
    }

    /// Reads the real flag from `pmset -g` and fixes any drift.
    func refresh() {
        guard Self.isOwner, let actual = Power.sleepDisabled() else { return }
        if isOn && !actual {
            // Something reset it behind our back. Try once to put it back.
            if !Power.setSleepDisabled(true) {
                NSLog("Mochi: could not re-apply disablesleep, turning off")
                setupNeeded = true
                turnOff()
            }
        } else if !isOn && actual {
            // Never leave the Mac unable to sleep while keep-awake is off.
            setupNeeded = !Power.setSleepDisabled(false)
        }
    }

    // MARK: Heat cut-off

    private func checkHeat() {
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical:
            if isOn {
                turnOff()
                heat = .cutOff
                notify("Keep awake turned off", "Your Mac got too hot, so it can sleep normally again.")
            } else if heat != .cutOff {
                heat = .warm
            }
        case .fair:
            if heat != .cutOff { heat = .warm }
        default:
            if heat != .cutOff { heat = .normal }
        }
    }

}

// MARK: - Awake while Claude works

/// Which sessions keep the Mac awake, and until when. A value with no clock of its own, so it can be tested.
///
/// Working is Claude in a turn (its own word, `LiveSession.work`; a long tool command is part of the turn) or a
/// subagent still running. A session waiting for the person's answer isn't working. A command left running after the
/// turn counts too, since Claude carries on when it ends, but only for `shellLimit`: a dev server never ends, and
/// would keep the Mac awake for good.
struct AutoAwakePolicy {
    static let shellLimit: TimeInterval = 2 * 3600

    struct Session: Equatable {
        var id: UUID
        var work: LiveSession.Work
        var agents: Bool
    }

    private var shellSince: [UUID: Date] = [:]

    /// `until`: when the answer changes by itself, if only left-behind commands are running.
    mutating func decide(_ sessions: [Session], now: Date) -> (awake: Bool, until: Date?) {
        shellSince = shellSince.filter { id, _ in sessions.contains { $0.id == id && $0.work == .shell } }
        for s in sessions where s.work == .shell && shellSince[s.id] == nil { shellSince[s.id] = now }
        if sessions.contains(where: { $0.work == .turn || $0.agents }) { return (true, nil) }
        guard let end = shellSince.values.max()?.addingTimeInterval(Self.shellLimit), end > now else { return (false, nil) }
        return (true, end)
    }
}

/// Holds off idle sleep while a session in Mochi works: the same assertion as `caffeinate -i`. The display may sleep,
/// and closing the lid or choosing Sleep still sleeps the Mac. macOS drops the assertion with the process, so a crash
/// can't leave it behind. Covers sessions while Mochi runs; those that go on in mochi-ptyd after Mochi quit aren't.
///
/// Event-driven (spec 9b.8): session changes, the setting, and macOS's power notices, which are followed only while
/// something works. The only timers are two one-shots, also only then: the grace and the end of `shellLimit`.
@MainActor
final class AutoAwake {
    /// Kept this long after the last session stops, so it doesn't flap between turns.
    static let grace: TimeInterval = 60
    /// On battery at or below this the Mac may sleep again: a turn can be picked up after a sleep, not after the
    /// battery ran out.
    static let lowBattery = 20

    private(set) var isHolding = false { didSet { if isHolding != oldValue { onHold?() } } }
    var onHold: (() -> Void)?
    private var assertion: IOPMAssertionID = 0
    private var policy = AutoAwakePolicy()
    private var sessions: [AutoAwakePolicy.Session] = []
    private var watch: AnyCancellable?
    private var settingWatch: NSObjectProtocol?
    private var powerSource: CFRunLoopSource?
    private var release: DispatchWorkItem?
    private var recheck: DispatchWorkItem?
    private var ended = false

    /// Mochi's own tabs, for as long as Mochi runs.
    func follow(_ store: SessionStore) {
        guard !ended, AwakeController.isOwner else { return }
        // @Published delivers the new value before it is set: use the one passed in.
        watch = store.$snapshot
            .map { $0.live.map { AutoAwakePolicy.Session(id: $0.id, work: $0.work, agents: $0.status != .exited && $0.runningAgents > 0) } }
            .removeDuplicates()
            .sink { [weak self] list in
                MainActor.assumeIsolated {
                    self?.sessions = list
                    self?.update()
                }
            }
        guard settingWatch == nil else { return }
        settingWatch = NotificationCenter.default.addObserver(forName: .mochiSettingsChanged, object: nil, queue: .main) { [weak self] note in
            guard note.userInfo?["key"] as? String == MochiSettings.Key.awakeWhileWorking.rawValue else { return }
            MainActor.assumeIsolated { self?.update() }
        }
    }

    /// Mochi is quitting.
    func end() {
        ended = true
        watch = nil
        letGo()
    }

    private func update() {
        guard !ended else { return }
        recheck?.cancel(); recheck = nil
        let (working, until) = policy.decide(sessions, now: Date())
        guard MochiSettings.awakeWhileWorking else { letGo(); return }
        if working {
            release?.cancel(); release = nil
            followPower(true)
            if Self.batteryIsLow { drop() } else { hold() }
            if let until {
                recheck = after(until.timeIntervalSinceNow) { $0.update() }
            }
        } else if isHolding, !Self.batteryIsLow {
            if release == nil { release = after(Self.grace) { $0.letGo() } }
        } else {
            letGo()
        }
    }

    private func after(_ seconds: TimeInterval, _ body: @escaping @MainActor (AutoAwake) -> Void) -> DispatchWorkItem {
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if let self { body(self) } } }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, seconds), execute: item)
        return item
    }

    private func hold() {
        guard !isHolding else { return }
        isHolding = Power.holdAssertion(&assertion, name: "Claude is working in \(AppName.shown)")
    }

    private func drop() {
        guard isHolding else { return }
        IOPMAssertionRelease(assertion)
        isHolding = false
    }

    /// Nothing works any more: no assertion, no timers, no power notices.
    private func letGo() {
        release?.cancel(); release = nil
        recheck?.cancel(); recheck = nil
        followPower(false)
        drop()
    }

    // MARK: Battery

    /// macOS's notice that the power source or the charge changed.
    private func followPower(_ on: Bool) {
        if on, powerSource == nil {
            let me = Unmanaged.passUnretained(self).toOpaque()
            let source = IOPSNotificationCreateRunLoopSource({ context in
                guard let context else { return }
                let auto = Unmanaged<AutoAwake>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { auto.update() }
            }, me)?.takeRetainedValue()
            guard let source else { return }
            powerSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        } else if !on, let source = powerSource {
            CFRunLoopSourceInvalidate(source)
            powerSource = nil
        }
    }

    /// Running on a battery that is nearly empty. False on power, on a Mac without a battery, or when it can't be told.
    static var batteryIsLow: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPSBatteryPowerValue,
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let now = d[kIOPSCurrentCapacityKey] as? Int, let full = d[kIOPSMaxCapacityKey] as? Int, full > 0 else { continue }
            return now * 100 <= lowBattery * full
        }
        return false
    }
}

#if !MOCHI_LEAN
extension AutoAwakePolicy {
    /// The rules on made-up sessions and times (part of `--accounts-selftest`): nothing is asserted.
    static func selfTest() -> Bool {
        var ok = true
        func expect(_ name: String, _ cond: Bool) { print("\(cond ? "PASS" : "FAIL")  awake: \(name)"); ok = ok && cond }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000), a = UUID(), b = UUID()
        func s(_ id: UUID, _ w: LiveSession.Work, agents: Bool = false) -> Session { Session(id: id, work: w, agents: agents) }
        var p = AutoAwakePolicy()
        expect("nothing open", p.decide([], now: t0) == (false, nil))
        expect("idle and waiting sessions let the Mac sleep", p.decide([s(a, .none), s(b, .none)], now: t0) == (false, nil))
        expect("one session in a turn is enough", p.decide([s(a, .none), s(b, .turn)], now: t0) == (true, nil))
        expect("a running subagent counts after the turn", p.decide([s(a, .none, agents: true)], now: t0) == (true, nil))
        let limit = AutoAwakePolicy.shellLimit
        expect("a background command counts", p.decide([s(a, .shell)], now: t0) == (true, t0.addingTimeInterval(limit)))
        expect("for a limited time", p.decide([s(a, .shell)], now: t0.addingTimeInterval(limit)) == (false, nil))
        expect("a turn starts the time over", p.decide([s(a, .turn)], now: t0.addingTimeInterval(limit + 60)) == (true, nil)
               && p.decide([s(a, .shell)], now: t0.addingTimeInterval(limit + 120)) == (true, t0.addingTimeInterval(limit * 2 + 120)))
        return ok
    }
}
#endif

// MARK: - pmset and IOKit

enum Power {
    /// Runs `sudo -n /usr/bin/pmset -a disablesleep 0|1`. Returns false when
    /// sudo refuses (no sudoers rule) instead of ever prompting.
    static func setSleepDisabled(_ disabled: Bool) -> Bool {
        // The last guard, whoever calls: a test copy never touches the person's setting.
        guard AppCopy.isInstalled else { return false }
        let result = run("/usr/bin/sudo",
                         ["-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"])
        if result.status != 0 {
            NSLog("Mochi: pmset disablesleep %@ failed: %@",
                  disabled ? "1" : "0", result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return result.status == 0
    }

    /// The `SleepDisabled` value from `pmset -g`, or nil if it can't be read.
    static func sleepDisabled() -> Bool? {
        let result = run("/usr/bin/pmset", ["-g"])
        for line in result.output.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 2, parts[0] == "SleepDisabled" {
                return parts[1] == "1"
            }
        }
        return nil
    }

    /// A small shell process that outlives a crash or `kill -9`: once Mochi's
    /// process is gone it sets `disablesleep 0`, since the heat cut-off dies
    /// with the app. Runs only while awake mode is on.
    static func startWatchdog() -> Process? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 2; done; "
                + "exec /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0",
            "mochi-watchdog",
            String(ProcessInfo.processInfo.processIdentifier),
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return process
        } catch {
            NSLog("Mochi: could not start the watchdog: %@", error.localizedDescription)
            return nil
        }
    }

    /// Same as `caffeinate -i`: stops idle system sleep, lets the display sleep.
    /// `name` is what `pmset -g assertions` shows.
    static func holdAssertion(_ id: inout IOPMAssertionID, name: String = "\(AppName.shown) is keeping the Mac awake") -> Bool {
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            name as CFString,
            &id
        )
        return status == kIOReturnSuccess
    }

    static func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
