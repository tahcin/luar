import AppKit

// A quiet look at an account's usage, for one that no session here speaks for: Claude Code is asked itself,
//
//   claude -p "/usage" --safe-mode --no-session-persistence …
//
// `/usage` is one of its own commands (https://code.claude.com/docs/en/commands). Run this way it answers without a turn:
// no message, no tokens, no session, nothing in the history, and a five hour window that hasn't begun doesn't begin
// (measured with 2.1.358, 26 December 2026). Claude Code keeps the numbers in its own .claude.json, where SavedUsage reads
// them; its answer here only proves that it was the command and nothing else. The login stays Claude Code's own.
//
// Safe mode loads no hooks, MCP servers, plugins, skills or CLAUDE.md. The folder it runs in is ours, empty, and checked to
// be empty each time, so there is nothing in it to trust.
//
// A look takes 1 to 4 seconds, half to all of it on one processor, and about 160 MB for that long, so it is rationed (`LookRule`).

/// When an account is looked at. A value without a clock, so the rules can be tested.
enum LookRule {
    /// Without anybody asking, and when Usage or the popover opens.
    static let hourly: TimeInterval = 3600, opened: TimeInterval = 15 * 60
    /// After 1, 2, 3, … looks in a row that brought nothing.
    static let backOff: [TimeInterval] = [5 * 60, 15 * 60, 3600, 4 * 3600]

    /// Seconds until the next look; 0 or less: now. `readAt`: when the number that is shown was new, nil without one.
    /// `tried`: the last look, whatever came of it.
    static func wait(now: Date, readAt: Date?, tried: Date?, failures: Int, isOpened: Bool) -> TimeInterval {
        if failures > 0, let tried { return tried.addingTimeInterval(backOff[min(failures, backOff.count) - 1]).timeIntervalSince(now) }
        let hold = isOpened ? opened : hourly
        // A look that worked but brought no number for the five hours: not again at once.
        guard let latest = [readAt, tried].compactMap({ $0 }).max() else { return 0 }
        return latest.addingTimeInterval(hold).timeIntervalSince(now)
    }
}

/// What stands in a number's place, or beside an old one.
enum UsageNote: Equatable {
    case looking
    /// It can't be read now: why, and what helps. And the same in a few words.
    case cannot(String, String)
}

@MainActor
final class UsageLook {
    static let didChange = Notification.Name("MochiUsageLookChanged")
    private(set) static var shared: UsageLook?

    /// In the installed app and the preview. Test copies often run on made-up accounts: only when told to.
    static let runsHere = AppCopy.current != .test && !AppCopy.opensBehind || asked != nil
    /// `MOCHI_USAGE_LOOK=1`: as in the app. `=now`: also on a low battery or short of memory.
    private static let asked = ProcessInfo.processInfo.environment["MOCHI_USAGE_LOOK"].flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }

    private unowned let store: Store
    private var tried: [String: Date] = [:]
    private var failures: [String: Int] = [:]
    private var trouble: [String: LookTrouble] = [:]
    private var queue: [String] = []
    private(set) var looking: String?
    /// Why nobody is looked at now, whoever it is.
    private var held: LookTrouble?
    private var wake: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    init(store: Store) {
        self.store = store
        Self.shared = self
        guard Self.runsHere else { return }
        func on(_ c: NotificationCenter, _ n: Notification.Name, after: TimeInterval = 0) {
            observers.append(c.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + after) { MainActor.assumeIsolated { self?.tick() } }
            })
        }
        let nc = NotificationCenter.default
        on(nc, NSApplication.didBecomeActiveNotification, after: 1)
        on(nc, .NSProcessInfoPowerStateDidChange)
        on(nc, AccountLogin.didChange)
        // The Mac or its display is awake again: somebody is there, and the network needs a moment.
        on(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification, after: 20)
        on(NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification, after: 20)
        observers.append(nc.addObserver(forName: .mochiSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingChanged() }
        })
    }

    private var isOn = MochiSettings.keepUsageFresh
    private func settingChanged() {
        guard isOn != MochiSettings.keepUsageFresh else { return }
        isOn = MochiSettings.keepUsageFresh
        if !isOn { queue = []; wake?.cancel(); wake = nil; trouble = [:]; held = nil }
        changed()
        tick()
    }

    /// What to say about an account whose number is missing or old. nil: nothing special.
    static func note(_ id: String) -> UsageNote? {
        guard let l = shared, runsHere, l.isOn else { return nil }
        if l.looking == id || l.queue.contains(id) { return .looking }
        return (l.trouble[id] ?? l.held).map { .cannot($0.sentence, $0.short) }
    }
    static var isOn: Bool { runsHere && MochiSettings.keepUsageFresh }

    // MARK: When

    /// It will look at this one at launch: its login needs no question of its own then.
    func looksAtLaunch(_ a: Account) -> Bool { isDue(a) && Self.hold(urgent: readAt(a) == nil) == nil }

    func isDue(_ a: Account, opened: Bool = false) -> Bool { mayLook(a) && wait(a, opened: opened) <= 0 }

    private func mayLook(_ a: Account) -> Bool {
        Self.runsHere && isOn && !a.email.isEmpty && AccountLogin.problem(for: a) == nil
    }
    private func readAt(_ a: Account) -> Date? { store.usage[a.id].flatMap { $0.session == nil ? nil : $0.fetchedAt } }
    private func wait(_ a: Account, opened: Bool) -> TimeInterval {
        let now = Date(), w = LookRule.wait(now: now, readAt: readAt(a), tried: tried[a.id], failures: failures[a.id] ?? 0, isOpened: opened)
        // A session here works on it and gives numbers with its answers.
        if w <= 0, !opened, store.sessionsSpeak(for: a) { return 5 * 60 }
        return w
    }

    /// Its five hours have started over: what was read before says nothing any more.
    func startedOver(_ id: String) { if failures[id] ?? 0 == 0 { tried[id] = nil } }

    /// Looks at whoever is due, one after the other. Called by what may change that; the only thing left pending is one
    /// wake-up. `opened`: Usage or the popover was just opened. `atLaunch`: the app was, which counts as using it.
    func tick(opened: Bool = false, atLaunch: Bool = false) {
        guard Self.runsHere, isOn, store.isFetching else { return }
        wake?.cancel(); wake = nil
        guard opened || atLaunch || Self.isInUse(store) else { return }
        let due = store.accounts.filter { isDue($0, opened: opened) && looking != $0.id && !queue.contains($0.id) }
        // On a Mac short of memory the number that is missing may still be asked for, not the one that is only getting old.
        let urgent = opened || due.contains { readAt($0) == nil }
        let was = held
        held = due.isEmpty ? nil : Self.hold(urgent: urgent)
        if held == nil { queue += due.map(\.id) }
        if held != was || held == nil && !due.isEmpty { changed() }
        next()
        plan()
    }

    /// The next moment somebody is due. While the app isn't in use there is none: coming back to it asks.
    private func plan() {
        let next = store.accounts.filter(mayLook).map { max(held == nil ? 1 : 600, wait($0, opened: false)) }.min()
        guard let next, queue.isEmpty, looking == nil else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        wake = w
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + next + 1, execute: w)
    }

    /// The display is on, and the app is used in some way: its window, its popover, or sessions in it.
    static func isInUse(_ store: Store) -> Bool {
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return false }
        let wc = MainWindowController.existing
        return store.popoverOpen || NSApp.isActive || wc?.window?.occlusionState.contains(.visible) == true || wc?.sessions.snapshot.live.isEmpty == false
    }

    private static func hold(urgent: Bool) -> LookTrouble? {
        if asked == "now" { return nil }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return .lowPower }
        if AutoAwake.batteryIsLow { return .battery }
        let p = MacMemory.read().pressure
        return p == .critical || p == .warning && !urgent ? .memory : nil
    }

    // MARK: Looking

    private func next() {
        guard looking == nil, let id = queue.first else { return }
        queue.removeFirst()
        guard let a = store.accounts.first(where: { $0.id == id }), mayLook(a) else { next(); return }
        looking = id
        changed()
        ClaudeAuth.queue.async {
            let r = Self.look(a)
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.done(a, r) } }
        }
    }

    private func done(_ a: Account, _ r: Result<LookAnswer, LookTrouble>) {
        looking = nil
        tried[a.id] = Date()
        switch r {
        case .success(let s):
            failures[a.id] = nil
            trouble[a.id] = nil
            store.looked(a, s)
        case .failure(let why):
            let n = (failures[a.id] ?? 0) + 1
            failures[a.id] = n
            trouble[a.id] = why == .noNumber(nil) ? .noNumber(Date().addingTimeInterval(LookRule.backOff[min(n, LookRule.backOff.count) - 1])) : why
            NSLog("Mochi: no usage from Claude Code for one account (\(why.short))")
            store.lookFailed(a)
        }
        changed()
        next()
        plan()
    }

    private func changed() { NotificationCenter.default.post(name: Self.didChange, object: nil) }

    // MARK: Asking Claude Code

    /// Ours, and empty. The name is what tells every copy of the app, also another one, that a Claude process in it is only
    /// this (`isLook`).
    static let folderName = "usage-look"
    nonisolated static let folder = StatusLine.folder.appendingPathComponent(folderName, isDirectory: true)
    nonisolated static func isLook(cwd: String?) -> Bool { cwd?.hasSuffix("/status/usage-look") == true }

    static let arguments = ["-p", "/usage", "--safe-mode", "--no-session-persistence", "--strict-mcp-config", "--tools", "", "--model", "haiku", "--max-budget-usd", "0.01", "--output-format", "json"]
    /// A hard end. Asked to stop first, so that Claude Code can put its things away.
    static let longest: TimeInterval = 30
    /// The version whose `/usage` wasn't the command we know, or that doesn't know one of the flags: it is not run this way
    /// again.
    private static let refusedKey = "usageLook.notWith"

    private nonisolated static func look(_ a: Account) -> Result<LookAnswer, LookTrouble> {
        guard let claude = ClaudeAuth.installed() else { return .failure(.notFound) }
        guard ClaudeAuth.isNewEnough(claude.version) else { return .failure(.tooOld) }
        guard UserDefaults.standard.string(forKey: refusedKey) != claude.version else { return .failure(.otherVersion) }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            guard try fm.contentsOfDirectory(atPath: folder.path).isEmpty else {
                NSLog("Mochi: \(folder.path) is not empty, so usage is not looked up")
                return .failure(.notEmpty)
            }
        } catch { return .failure(.notEmpty) }

        var env = ClaudeCode.environment(home: NSHomeDirectory(), tool: claude.path)
        // Quiet, but not CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: with that `/usage` doesn't ask and shows what it saved.
        for k in ["DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING", "DISABLE_AUTOUPDATER"] { env[k] = "1" }
        if !a.isPrimary { env["CLAUDE_CONFIG_DIR"] = a.dir.path }
        guard let (code, out, err) = run(claude.path, env, account: a) else { return .failure(.noNumber(nil)) }
        let answer = LookAnswer(out)
        if code != 0, err.contains("unknown option") || answer == nil && err.contains("option") {
            UserDefaults.standard.set(claude.version, forKey: refusedKey)
            return .failure(.otherVersion)
        }
        guard let answer else { return .failure(.noNumber(nil)) }
        guard answer.wasTheCommand else {
            UserDefaults.standard.set(claude.version, forKey: refusedKey)
            NSLog("Mochi: this Claude Code answers /usage in another way, so it isn't asked again")
            return .failure(.otherVersion)
        }
        // What it saved just now, or a moment ago for somebody else. Older, and it had none and showed that again.
        guard let u = SavedUsage.read(a), Date().timeIntervalSince(u.fetchedAt) < 5 * 60 else { return .failure(.noNumber(nil)) }
        var got = answer
        got.usage = u
        return .success(got)
    }

    /// Its output goes to files: an app that ends in the middle of a look then doesn't end the look in the middle.
    private nonisolated static func run(_ claude: String, _ env: [String: String], account: Account) -> (Int32, Data, String)? {
        let fm = FileManager.default
        let files = ["out", "err"].map { StatusLine.folder.appendingPathComponent(".look-\(getpid()).\($0)") }
        defer { files.forEach { try? fm.removeItem(at: $0) } }
        // From an app that ended in the middle of one.
        for n in (try? fm.contentsOfDirectory(atPath: StatusLine.folder.path)) ?? [] where n.hasPrefix(".look-") { try? fm.removeItem(at: StatusLine.folder.appendingPathComponent(n)) }
        for f in files { guard fm.createFile(atPath: f.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return nil } }
        guard let out = try? FileHandle(forWritingTo: files[0]), let err = try? FileHandle(forWritingTo: files[1]) else { return nil }
        let p = Process(), ended = DispatchSemaphore(value: 0)
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = arguments
        p.environment = env
        p.currentDirectoryURL = folder
        p.qualityOfService = .utility
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        p.terminationHandler = { _ in ended.signal() }
        guard (try? p.run()) != nil else { return nil }
        var late = false
        if ended.wait(timeout: .now() + longest) == .timedOut {
            late = true
            p.terminate()
            if ended.wait(timeout: .now() + 10) == .timedOut { kill(p.processIdentifier, SIGKILL); ended.wait() }
        }
        if late || p.terminationReason == .uncaughtSignal { sweep(p.processIdentifier, account) }
        try? out.close(); try? err.close()
        guard !late else { return nil }
        return (p.terminationStatus, (try? Data(contentsOf: files[0])) ?? Data(), String(decoding: (try? Data(contentsOf: files[1])) ?? Data(), as: UTF8.self))
    }

    /// What a Claude Code that was killed couldn't take away itself: its entry among the running sessions. Only that
    /// process's, and only if it is really the one that ran in our folder.
    nonisolated static func sweep(_ pid: pid_t, _ a: Account) {
        guard kill(pid, 0) != 0, let f = SessionFile.read(a.dir.appendingPathComponent("sessions/\(pid).json").path), f.pid == pid, isLook(cwd: f.cwd) else { return }
        let dir = a.dir.appendingPathComponent("sessions"), fm = FileManager.default
        for n in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where n.hasPrefix("\(pid).") { try? fm.removeItem(at: dir.appendingPathComponent(n)) }
        try? fm.removeItem(atPath: "/tmp/cc-socks/\(pid).sock")
    }
}

/// What came back.
struct LookAnswer: Equatable {
    /// Claude Code ran its own command: no turn, no tokens, no cost.
    var wasTheCommand: Bool
    /// When the login ends.
    var ends: Date?
    var usage: Usage?

    init?(_ data: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["type"] as? String == "result" else { return nil }
        func n(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
        let used = o["usage"] as? [String: Any]
        wasTheCommand = o["local_command"] as? String == "usage" && n(o["num_turns"]) == 0 && n(o["total_cost_usd"]) == 0
            && n(used?["input_tokens"]) + n(used?["output_tokens"]) + n(used?["cache_read_input_tokens"]) + n(used?["cache_creation_input_tokens"]) == 0
        ends = ClaudeDate.parse(o["credential_expires_at"] as? String)
    }
}

/// Why there is no number, in the reader's words, with what helps.
enum LookTrouble: Error, Equatable {
    case notFound, tooOld, otherVersion, notEmpty, lowPower, battery, memory
    /// Claude Code ran but had none: no internet, or Anthropic was busy. When it is asked again.
    case noNumber(Date?)

    /// Fits a row of the Usage sheet.
    var sentence: String {
        switch self {
        case .notFound: return "Claude Code wasn’t found on this Mac."
        case .tooOld: return "Needs a newer Claude Code. Type claude update."
        case .otherVersion: return "This Claude Code can’t say it. A session here can."
        case .notEmpty: return "\(AppName.shown)’s folder for this isn’t empty. See the log."
        case .lowPower: return "Not looked up in Low Power Mode."
        case .battery: return "Not looked up on a low battery. Plug in the Mac."
        case .memory: return "Not looked up while the Mac is short of memory."
        case .noNumber(let again): return "Claude Code had no number." + (again.map { " Asked again \(Forecast.moment($0))." } ?? "")
        }
    }
    var short: String {
        switch self {
        case .notFound: return "Claude Code not found"
        case .tooOld: return "Needs a newer Claude Code"
        case .otherVersion, .notEmpty: return "Comes with a session"
        case .lowPower: return "Not in Low Power Mode"
        case .battery: return "Not on a low battery"
        case .memory: return "Mac is short of memory"
        case .noNumber: return "No number just now"
        }
    }
}
