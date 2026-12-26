import AppKit

// What the Settings pages show besides the settings themselves: accounts, what works right now, what macOS allows, and
// each account's own Claude files. Asked for while the sheet is open, never kept up to date behind it.

@MainActor
struct SettingsFacts {
    enum Awake { case never, working, always }
    struct Work: Equatable {
        var id: UUID, title: String, project: String, age: String
    }
    struct Notice: Equatable {
        var title: String, line: String
        var drawing: String?
        var account: SideAccount?
    }

    var accounts: [SideAccount] = []
    /// How new sessions find their account while no default is chosen.
    var startRule = StartAccount.Rule.most
    /// The default somebody chose; nil: by `startRule`. And where a session would start now.
    var defaultAccount: String?, startsOn: String?
    var opensAtLogin = false
    var sideIsInbox = false
    var awake = Awake.working
    /// macOS lets the app change the Mac's sleep.
    var awakeIsSetUp = true
    var heat = AwakeController.Heat.normal
    /// Something holds the Mac awake right now; since when, for the switch.
    var isAwake = false
    var awakeSince: Date?
    var working: [Work] = []
    /// The sessions there are, for the lanterns over the street.
    var states: [LanternState] = []
    var asking: Notice?
    var finished: Notice?
    var low: Notice?
    var open = 0
    var fullDisk = true
    var probes = ""
    /// Empty until macOS has answered (`Microphone.look`).
    var microphone = "", asksMicrophone = false
    /// Pictures: everything can be used, as in the installed app.
    var isSample = false

    /// One session's kept lines when they are full, at an ordinary width: a terminal cell is one 64-bit value (CellStorage).
    var bytesPerSession: Int { MochiSettings.scrollbackLines * 120 * MemoryLayout<UInt64>.stride }

    // MARK: Asking

    /// `quick`: only what is known already.
    static func collect(_ env: MainPageEnvironment, quick: Bool = false) -> SettingsFacts {
        var f = SettingsFacts()
        let store = env.store, all = store.accounts, spine = DataSpine.shared, now = Date()
        let ordered = AccountPrefs.ordered(all)
        f.accounts = ordered.map { a in
            let c = spine?.forecast(a.id) ?? .unknown, used = store.usage[a.id]?.session?.used
            let standing: AccountStanding
            switch c { case .loggedOut: standing = .loggedOut; case .out: standing = .out; case .early: standing = .early; default: standing = .fine }
            return SideAccount(id: a.id, name: a.displayName, crest: AccountPrefs.crest(for: a, in: ordered),
                               used: used, tight: UsageWarmth.tight(store.usage[a.id], now: now), standing: standing, words: Usage.words(store.usage[a.id], c, note: UsageLook.note(a.id), now: now))
        }
        f.defaultAccount = AccountPrefs.defaultAccountId.flatMap { id in all.contains { $0.id == id } ? id : nil }
        f.startsOn = StartAccount.now(store)?.id
        f.startRule = .now
        f.sideIsInbox = MochiSettings.sidebarIsInbox
        f.awake = store.awake.isOn ? .always : MochiSettings.awakeWhileWorking ? .working : .never
        f.awakeIsSetUp = !store.awake.setupNeeded
        f.heat = store.awake.heat
        f.isAwake = store.awake.isOn || store.awake.auto.isHolding
        f.awakeSince = store.awake.onSince
        let live = Dictionary((env.sessions?.snapshot.live ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let faces = (spine?.faces ?? []).filter { !$0.isShell && live[$0.id] != nil }
        func path(_ s: SessionFace) -> String { live[s.id]?.projectKey ?? "" }
        func notice(_ s: SessionFace, _ title: String) -> Notice { Notice(title: title, line: s.line, drawing: ProjectFaces.shared.drawing(for: path(s))) }
        f.working = faces.filter { $0.state == .working }.map { Work(id: $0.id, title: $0.title, project: SessionStore.projectName(path($0)), age: $0.age(now: now)) }
        f.states = faces.compactMap { LanternState(rawValue: $0.state.rawValue) }
        f.asking = faces.first { $0.state == .needs }.map { notice($0, "\(SessionStore.projectName(path($0))) needs you") }
        f.finished = faces.first { $0.state == .done }.map { notice($0, $0.title) }
        f.low = f.accounts.first { $0.standing == .early }.map { Notice(title: $0.name, line: $0.words, account: $0) }
        f.open = live.count
        guard !quick else { return f }
        let s = System.ask(store)
        (f.opensAtLogin, f.fullDisk, f.probes) = (s.login, s.disk, s.probes)
        f.microphone = Microphone.known.map(Microphone.label) ?? ""
        f.asksMicrophone = Microphone.known == .notDetermined
        return f
    }

    /// What macOS has to be asked for: the login item, the protected folders. Each takes milliseconds, so
    /// the answers are good for a few seconds, and ⌘K, which opens within a frame, does without them.
    @MainActor private enum System {
        static var last: (at: CFTimeInterval, login: Bool, disk: Bool, probes: String)?
        static func ask(_ store: Store) -> (at: CFTimeInterval, login: Bool, disk: Bool, probes: String) {
            if let last, CACurrentMediaTime() - last.at < 5 { return last }
            let now = (CACurrentMediaTime(), store.launchAtLogin, FullDiskAccess.granted, FullDiskAccess.report.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
            last = now
            return now
        }
    }
    /// One of them was just changed, or may have been in System Settings.
    static func askAgain() { System.last = nil }

    // MARK: Said on the strips

    /// Why the Mac is up or may sleep, and whether the lantern beside the cat is lit.
    var awakeLine: (text: String, lit: Bool) {
        if !AppCopy.isInstalled, !isSample { return ("Only the installed app keeps the Mac awake. This is a test copy.", false) }
        let n = working.count, few = ["", "One session is", "Two sessions are", "Three sessions are", "Four sessions are", "Five sessions are"]
        switch awake {
        case .always: return (awakeSince.map { "On since \(Fmt.time($0)), until you turn it off." } ?? "On until you turn it off.", true)
        case .never: return ("Off now. Long tasks stop when the Mac goes to sleep.", false)
        case .working where n == 0: return ("Nothing is working, so the Mac may sleep.", false)
        case .working where !isAwake: return ("The battery is nearly empty, so the Mac may sleep.", false)
        case .working: return ("\(n < few.count ? few[n] : "\(n) sessions are") working, so the Mac stays up.", true)
        }
    }

    /// The first thing you asked to be told about, as you would be told.
    var notice: (kind: LanternState, slip: Notice?) {
        if MochiSettings.notifyWaiting, let asking { return (.needs, asking) }
        if MochiSettings.notifyFinished, let finished { return (.done, finished) }
        if MochiSettings.notifyLimitNear, let low { return (.needs, low) }
        return (.idle, nil)
    }
    var crest: String { accounts.first { $0.id == (startsOn ?? defaultAccount) }?.crest ?? "mountain" }

    /// Changes that need other rows, not only other values in them.
    var shape: String { "\(awakeIsSetUp)|\(accounts.map(\.id).joined())" }
    /// The same for the one page that lists the sessions at work. On every other page they would shut what is open there.
    var held: String { "\(working.map { $0.id.uuidString + $0.title }.prefix(3).joined())|\(working.isEmpty)" }
}

// MARK: - An account's own Claude files

/// One account's files as the Claude Code config page shows them: ClaudeConfig's own reading, of only that account. Read
/// in the background when asked for, and again only when one of the files changed. Nothing here writes.
@MainActor
enum AccountFiles {
    struct Reading: Sendable {
        var report: ClaudeConfigReport
        /// The global CLAUDE.md, its length and how it begins.
        var memory: (path: String, lines: Int)?
        var opening: [String] = []
        var settings: (path: String, changed: Date)?
        var skillsFolder: String?
    }
    private static var kept: [String: (stamp: [String: Double], reading: Reading)] = [:]
    /// Pictures.
    static var sample: ((String) -> Reading)?

    static func last(_ id: String) -> Reading? { sample?(id) ?? kept[id]?.reading }

    /// `done` is told whether it says anything new.
    static func load(_ account: Account, _ done: @escaping @MainActor (Bool) -> Void) {
        let was = kept[account.id], name = [account.dir.path: account.displayName]
        DispatchQueue.global(qos: .userInitiated).async {
            if let was, ClaudeConfig.fingerprint(was.reading.report.watched) == was.stamp {
                // (read again, nothing new: it is as of now all the same)
                DispatchQueue.main.async { MainActor.assumeIsolated { kept[account.id]?.reading.report.readAt = Date(); done(false) } }
                return
            }
            var r = Reading(report: ClaudeConfig.scan(accounts: [account], names: name))
            let fm = FileManager.default
            func at(_ n: String) -> String? { let p = account.dir.appendingPathComponent(n).path; return fm.fileExists(atPath: p) ? p : nil }
            if let p = at("CLAUDE.md"), let d = fm.contents(atPath: p) {
                let text = String(decoding: d, as: UTF8.self)
                r.memory = (p, text.split(separator: "\n", omittingEmptySubsequences: false).count - (text.hasSuffix("\n") ? 1 : 0))
                r.opening = opening(text)
            }
            if let p = at("settings.json") {
                let real = URL(fileURLWithPath: p).resolvingSymlinksInPath().path
                r.settings = (p, ((try? fm.attributesOfItem(atPath: real))?[.modificationDate] as? Date) ?? Date())
            }
            r.skillsFolder = at("skills")
            let stamp = ClaudeConfig.fingerprint(r.report.watched), out = r
            DispatchQueue.main.async { MainActor.assumeIsolated { kept[account.id] = (stamp, out); done(true) } }
        }
    }

    /// The first words, broken to what the scroll holds: four lines of about twenty letters.
    nonisolated static func opening(_ text: String, width: Int = 20, count: Int = 4) -> [String] {
        func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }
        var out: [String] = []
        for raw in text.split(separator: "\n") {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard line.contains(where: \.isLetter), !["<!--", "```", "---"].contains(where: { line.hasPrefix($0) }) else { continue }
            if line.hasPrefix("#") {
                // a heading is one line; the text wraps
                if out.isEmpty { out.append(clip("# " + line.drop { $0 == "#" || $0 == " " }, width - 1)) }
                continue
            }
            line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            if line.hasPrefix("- ") || line.hasPrefix("* ") { line = String(line.dropFirst(2)) }
            if out.isEmpty { out.append("# CLAUDE.md") }
            var now = ""
            for w in line.split(separator: " ") {
                if now.isEmpty { now = clip(String(w), width) } else if now.count + 1 + w.count <= width { now += " " + w } else {
                    out.append(now)
                    if out.count == count { return out }
                    now = clip(String(w), width)
                }
            }
            if !now.isEmpty { out.append(now) }
            if out.count >= count { break }
        }
        return Array(out.prefix(count))
    }
}
