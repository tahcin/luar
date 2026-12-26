import AppKit

// What a pane of the new window says about its session. Three parts, none of which looks at a view:
//
//   SessionTurns   what the last turn changed, and how much context is left: read off the main thread from the end of the
//                  transcript, when a session comes on screen and when it does something. Nothing polls.
//   PaneSlip       the one thing that stands in the way, as a sentence and a button
//   PaneFacts      all of it as a plain value, so a pane can be drawn, compared and pictured without a session

// MARK: - What a turn changed

@MainActor
final class SessionTurns {
    static let shared = SessionTurns()
    /// `object` is the session's UUID. On the main queue.
    static let didChange = Notification.Name("MochiSessionTurnChanged")

    struct File: Equatable {
        /// Absolute.
        var path: String
        var added = 0, removed = 0
    }
    struct Reading: Equatable {
        /// Changed in the last turn and still so, in the order they were touched. While the turn goes on they have no
        /// counts yet.
        var files: [File] = []
        var counted = false
        /// 0 to 1: how much Claude can still keep in mind. nil: not known.
        var contextLeft: Double?
    }

    private struct Mark: Equatable { var transcript: String; var working: Bool; var at: Date?; var beats: Int }
    private struct Known {
        var mark: Mark?, reading = Reading(), states: [String: TurnChanges.FileState] = [:]
        var readAt = Date.distantPast, busy = false, again = false, later: DispatchWorkItem?
    }
    private var known: [UUID: Known] = [:]
    /// While Claude works, no more often than this.
    private static let pace: TimeInterval = 4

    func reading(_ id: UUID) -> Reading { known[id]?.reading ?? Reading() }
    /// How many files the last turn edited: the status bar's number, and the Changes tab's.
    func count(_ id: UUID) -> Int { known[id]?.reading.files.count ?? 0 }

    /// Call when a session is on screen and may have moved on. Cheap when nothing did.
    func look(_ s: LiveSession, beats: Int) {
        guard let path = s.transcriptPath, s.isClaude || s.claudeSessionId != nil else { return }
        let working = s.work == .turn
        let mark = Mark(transcript: path, working: working, at: s.statusChangedAt, beats: working ? beats : 0)
        guard known[s.id]?.mark != mark else { return }
        known[s.id, default: Known()].mark = mark
        read(s)
    }

    /// After an undo, a put back or a commit: the same turn, looked at again.
    func refresh(_ s: LiveSession) {
        guard known[s.id]?.mark != nil else { return }
        read(s)
    }

    func forget(except ids: Set<UUID>) { for id in known.keys where !ids.contains(id) { known.removeValue(forKey: id)?.later?.cancel() } }

    private func read(_ s: LiveSession) {
        guard var k = known[s.id], let mark = k.mark else { return }
        if k.busy { known[s.id]!.again = true; return }
        let wait = mark.working ? k.readAt.addingTimeInterval(Self.pace).timeIntervalSinceNow : 0
        k.later?.cancel(); k.later = nil
        if wait > 0 {
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.known[s.id]?.later = nil; self?.read(s) } }
            k.later = work
            known[s.id] = k
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
            return
        }
        k.busy = true; k.readAt = Date()
        known[s.id] = k
        let path = mark.transcript, working = mark.working, folder = s.cwd, states = k.states, id = s.id
        let dirs = Self.configDirs(s.account.dir.path, path)
        Git.background({ Self.gather(path, dirs, folder, working, states) }) { [weak self] found in
            guard let self, var k = self.known[id] else { return }
            let changed = k.reading != found.reading, again = k.again
            k.busy = false; k.again = false; k.reading = found.reading; k.states = found.states
            self.known[id] = k
            if changed { NotificationCenter.default.post(name: Self.didChange, object: id) }
            if again { self.read(s) }
        }
    }

    private nonisolated static func gather(_ path: String, _ dirs: [String], _ folder: String, _ working: Bool,
                                           _ last: [String: TurnChanges.FileState]) -> (reading: Reading, states: [String: TurnChanges.FileState]) {
        var r = Reading(contextLeft: contextLeft(path))
        if working {
            // The turn isn't over: which files, and no comparing.
            r.files = (TurnChanges.lastTurn(transcript: path, configDirs: dirs)?.entries ?? []).filter { !isPlan($0.path, dirs) }.map { File(path: $0.path) }
            return (r, last)
        }
        var states: [String: TurnChanges.FileState] = [:]
        for e in TurnChanges.fullTurn(transcript: path, configDirs: dirs, folder: folder, idle: true)?.entries ?? [] where !isPlan(e.path, dirs) {
            let f = TurnChanges.state(of: e, last: last[e.path])
            states[e.path] = f
            if !f.unchanged { r.files.append(File(path: e.path, added: f.added, removed: f.removed)) }
        }
        r.counted = true
        return (r, states)
    }

    /// The plan Claude writes down for itself in plan mode is no change of yours to review.
    nonisolated static func isPlan(_ path: String, _ dirs: [String]) -> Bool { dirs.contains { path.hasPrefix($0 + "/plans/") } }

    /// Where the session's file history may live: its account's config folder, else the one that holds the transcript.
    nonisolated static func configDirs(_ account: String, _ transcript: String) -> [String] {
        var up = transcript as NSString
        for _ in 0..<3 { up = up.deletingLastPathComponent as NSString }
        return up as String == account ? [account] : [account, up as String]
    }

    /// From the last answer Claude itself wrote (not a subagent) in the transcript's last half megabyte.
    nonisolated static func contextLeft(_ path: String) -> Double? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0, back = min(end, 512 << 10)
        guard (try? h.seek(toOffset: end - back)) != nil, let data = try? h.readToEnd() else { return nil }
        return contextLeft(in: data)
    }
    nonisolated static func contextLeft(in data: Data) -> Double? {
        let usage = Data("\"cache_read_input_tokens\"".utf8)
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() where line.range(of: usage) != nil {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], o["isSidechain"] as? Bool != true,
                  let m = o["message"] as? [String: Any], let u = m["usage"] as? [String: Any] else { continue }
            func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
            let used = n("input_tokens") + n("cache_read_input_tokens") + n("cache_creation_input_tokens")
            guard used > 0 else { continue }
            return max(0, 1 - Double(used) / Double(InspectorModel.contextWindow(model: m["model"] as? String, contextTokens: used)))
        }
        return nil
    }
}

// MARK: - What stands in the way

/// One slip over the top of a pane, under its header: a sentence and at most one button. Claude's own screen, its prompt
/// and its questions included, is never moved for it.
struct PaneSlip: Equatable {
    enum Action: Equatable {
        /// `MainWindowController.resumeEnded`: resume, a new shell, or the question before a restart.
        case resume
        case unblock(folder: String)
        case logIn
        case newSession(account: String)
        /// Asks Claude to go on.
        case goOn
    }
    enum Sign: Equatable { case none, account, stopped }
    var text: String
    var button: String?
    var action: Action?
    var sign = Sign.none
    /// It can be put away until the account's reset: a warning, not a wall.
    var dismissible = false
    /// Said instead in a pane too narrow for `text`; the account's ring stands beside it.
    var short: String?

    /// Everything it depends on.
    struct Asked {
        var notice: TerminalTab.Notice?
        var isClaude = true
        var blockedFolder: String?
        var face: SessionFace?
        var accountName: String?
        var loggedOut = false
        var forecast = Forecast.unknown
        /// Another account that can take a session now.
        var other: (id: String, name: String)?
        /// Percent used of the 5 hours, when the warning is due and wasn't put away.
        var near: Double?
        /// "read at 2:40 pm", when that number isn't fresh.
        var nearRead: String?
    }

    static func of(_ a: Asked, now: Date = Date()) -> PaneSlip? {
        switch a.notice {
        case .reconnecting: return PaneSlip(text: "Reconnecting to this session…")
        case .folderSilent: return PaneSlip(text: "Waiting for its folder to answer…")
        case .helperLost: return PaneSlip(text: "\(AppName.shown) lost this session.", button: a.isClaude ? "Resume" : "New shell", action: .resume)
        case .earlierLogin: return PaneSlip(text: "From before you logged out. It can’t reach your logins or browser.", button: "Restart…", action: .resume)
        case .ended: return PaneSlip(text: "Claude has ended here.", button: "Resume", action: .resume)
        case .left: return PaneSlip(text: "Claude has ended here.", button: "Start again", action: .resume)
        case nil: break
        }
        if let folder = a.blockedFolder {
            return PaneSlip(text: "macOS is blocking \((folder as NSString).lastPathComponent).", button: "Allow…", action: .unblock(folder: folder))
        }
        guard a.isClaude, let name = a.accountName else { return nil }
        let loggedOut = PaneSlip(text: "\(name) is logged out.", button: "Log in to \(name)", action: .logIn, sign: .account, short: "Logged out")
        if a.loggedOut { return loggedOut }
        // A question comes first: the slip would only stand beside it.
        guard let f = a.face, !f.ended, f.state != .needs else { return nil }
        func start(_ text: String, short: String, dismissible: Bool) -> PaneSlip {
            PaneSlip(text: text, button: a.other.map { "New session on \($0.name)" }, action: a.other.map { .newSession(account: $0.id) }, sign: .account, dismissible: dismissible, short: short)
        }
        if f.word == "Out of usage" {
            if case .out(let until) = a.forecast { return start("\(name) is out of usage, back \(Forecast.moment(until, now: now)).", short: "Back " + Forecast.moment(until, now: now), dismissible: false) }
            return start("\(name) is out of usage.", short: "Out of usage", dismissible: false)
        }
        if f.state == .stopped {
            if f.line.contains("logged out") { return loggedOut }
            let why = f.line.hasPrefix("Stopped: ") ? String(f.line.dropFirst(9)) : f.line
            return PaneSlip(text: why.prefix(1).uppercased() + why.dropFirst() + ".", button: why.hasPrefix("Usage is back") ? "Go on" : "Try again", action: .goOn, sign: .stopped)
        }
        if let near = a.near {
            let used = "\(name) \(a.nearRead == nil ? "has" : "had") used \(PlanShare.whole(near))%" + (a.nearRead.map { ", " + $0 } ?? "")
            if case .early(let m, _) = a.forecast { return start("\(used) and runs out \(Forecast.long(m)) early.", short: "Out \(Forecast.short(m)) early", dismissible: true) }
            return start(used + ".", short: "\(PlanShare.whole(near))% used", dismissible: true)
        }
        return nil
    }
}

// MARK: - All of it

struct PaneFacts: Equatable {
    struct Face: Equatable {
        var id: String, name: String, crest: String
        /// nil: nothing is known about its usage, so the crest stands alone.
        /// What is used of the account's five hours, 0 to 1.
        var used: CGFloat?
        /// The same of the tighter of its two windows.
        var tight: CGFloat?
        var standing = AccountStanding.fine
        /// "Work. Lasts until 4:40 pm"
        var says = ""
    }
    var id = UUID()
    var title = ""
    var project = "", projectPath = ""
    var branch: String?
    var lantern = LanternState.idle
    var isShell = false
    var wantsYou = false
    var ended = false
    /// The status bar's sentence, without its clock.
    var voice = ""
    /// Claude works since then: the sentence goes on with a running clock.
    var clock: Date?
    /// The sentence was made of a time ("Finished 6m ago"): it is said again as that gets older.
    var since: Date?
    /// The folder file names are shown from.
    var root = ""
    var files: [SessionTurns.File] = []
    var counted = false
    var ahead = 0
    var contextLeft: Double?
    var account: Face?
    var slip: PaneSlip?
    var beats = 0

    var added: Int { files.reduce(0) { $0 + $1.added } }
    var removed: Int { files.reduce(0) { $0 + $1.removed } }

    /// The app's sentence about a session.
    static func voice(_ f: SessionFace, account: String?, forecast: Forecast, now: Date = Date()) -> (words: String, clock: Date?, since: Date?) {
        func ago(_ word: String) -> (String, Date?, Date?) {
            let a = f.age(now: now)
            return (a == "now" ? "\(word) just now" : "\(word) \(a) ago", nil, f.since)
        }
        if f.isShell {
            if f.ended { return ("The shell has ended", nil, nil) }
            let a = f.age(now: now)
            return (a == "now" ? "Open for a moment" : "Open for \(a)", nil, f.since)
        }
        if f.ended { return ("Claude has ended", nil, nil) }
        switch f.state {
        case .working: return (f.line.hasPrefix("Waiting for a command") ? "Waiting for a command" : "Claude is working", f.since, nil)
        case .needs: return (f.line.hasPrefix("Asks if you trust") ? f.line : f.line.hasPrefix("Needs Claude") ? "Waiting for its first setup" : "Waiting for your answer", nil, nil)
        case .stopped: return ago("Stopped")
        case .done, .seen: return ago(f.line == SessionFace.stoppedByYou ? f.line : "Finished")
        case .idle: return (f.line == "Starting Claude" ? "Claude is starting" : "Ready for your next message", nil, nil)
        case .resting:
            guard f.word == "Out of usage" else { return ("Ready for your next message", nil, nil) }
            if case .out(let until) = forecast, let account { return ("\(account) resets \(Forecast.moment(until, now: now))", nil, nil) }
            return ("Out of usage", nil, nil)
        }
    }

    /// When a sentence made of a time reads differently: at the next full minute, hour or day of its age.
    static func turns(_ since: Date, now: Date = Date()) -> TimeInterval {
        let s = max(0, now.timeIntervalSince(since)), step: Double = s < 3600 ? 60 : s < 86_400 ? 3600 : 86_400
        return step - s.truncatingRemainder(dividingBy: step) + 0.5
    }
}
