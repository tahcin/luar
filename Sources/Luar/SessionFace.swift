import Foundation

// How a session stands, said once. The sidebar, header, status bar, Home, ⌘K, the project page, toasts, notifications,
// the popover, the Dock and the menu bar all show this and nothing of their own, so no two places can disagree.
//
// It puts together what is already known: SessionStore (is Claude working, waiting, ended), the end of the transcript
// (SessionFeed), the account's forecast and login. A plain value: nothing here reads, watches or waits.

struct SessionFace: Equatable, Identifiable {
    /// The lantern's states (REDESIGN, "The lantern").
    enum State: String, CaseIterable { case idle, working, needs, stopped, done, seen, resting }

    let id: UUID
    var title: String
    var state: State
    /// The row's second line.
    var line: String
    /// When it came to stand like this.
    var since: Date
    /// Running right now.
    var subagents: Int
    /// A plain shell: it has no lantern and is in no count. Its line in the sidebar is a `SideShell`.
    var isShell = false
    /// The state's word, where a word stands beside the lantern.
    var word: String
    /// Claude has ended in this tab.
    var ended = false
    /// Goes up when Claude does something new: the lantern sways once.
    var beats = 0
    /// The last time anything moved, continuing it included: what keeps an old conversation in the list the day it is
    /// opened again. nil: `since`.
    var stirred: Date?

    /// THE test behind every "needs you" count and every accent on a session: a question, or a stop.
    var wantsYou: Bool { !isShell && (state == .needs || state == .stopped) }

    /// The one count, for the sidebar's badge, Home, ⌘K, the popover, the Dock and the menu bar.
    static func wantingYou(_ faces: some Sequence<SessionFace>) -> Int { faces.reduce(0) { $0 + ($1.wantsYou ? 1 : 0) } }

    // MARK: Making one

    /// `screen`: Claude's own screen, read only when a question of its is open that the transcript can't name.
    static func make(_ s: LiveSession, title: String? = nil, feed: FeedReading? = nil, forecast: Forecast = .unknown, screen: () -> [String]? = { nil }, now: Date = Date()) -> SessionFace {
        var f = standing(s, title, feed, forecast, screen, now)
        f.beats = feed?.beats ?? 0
        f.stirred = max(f.since, min(now, s.statusChangedAt ?? s.claudeStartedAt ?? s.startedAt))
        // Quiet for a day: the lantern is folded away.
        if f.state == .idle || f.state == .seen, f.isQuiet(now: now) { f.state = .resting; f.word = "Resting" }
        return f
    }

    private static func standing(_ s: LiveSession, _ title: String?, _ feed: FeedReading?, _ forecast: Forecast, _ screen: () -> [String]?, _ now: Date) -> SessionFace {
        let agents = s.runningAgents
        var since = s.statusChangedAt ?? s.claudeStartedAt ?? s.startedAt
        func face(_ state: State, _ line: String, _ word: String, ended: Bool = false) -> SessionFace {
            SessionFace(id: s.id, title: title ?? s.name, state: state, line: line, since: min(since, now), subagents: s.status == .exited ? 0 : agents, word: word, ended: ended)
        }
        guard s.isClaude || s.kind == .claude else {
            since = s.startedAt
            var f = face(s.status == .exited ? .resting : .idle, s.status == .exited ? "Ended" : "Shell", s.status == .exited ? "Ended" : "Shell", ended: s.status == .exited)
            f.isShell = true
            return f
        }
        if s.status == .exited { return face(.resting, "Ended", "Ended", ended: true) }

        // What only you can answer comes before anything else.
        if s.asksTrust { return face(.needs, "Asks if you trust this folder", "Needs you") }
        if s.needsSetup { return face(.needs, "Needs Claude’s first setup on this account", "Needs you") }
        // A reading from before the last change of status is about something else.
        let fresh = feed.flatMap { r in s.statusChangedAt.map { r.at >= $0 } ?? true ? r : nil }
        if s.blockedMidTurn { return face(.needs, asking(s, fresh, screen), "Needs you") }

        if s.work == .shell { return face(.working, "Waiting for a command it started", "Working") }
        if s.work == .turn || s.status == .working {
            var line = feed?.doing ?? "Thinking"
            // Until the first read of this turn the feed still holds the last one's words.
            // A command of Claude's own (/compact) writes nothing while it runs: an end from before this turn is the last one's.
            if let feed, feed.ended != nil, fresh == nil || (feed.endedAt ?? .distantFuture) < (s.statusChangedAt ?? .distantPast) { line = "Thinking" }
            if agents > 0, feed?.speaksOfAgents != true { line += ", \(agents) subagent\(agents == 1 ? "" : "s")" }
            return face(.working, line, "Working")
        }

        // As old as its last turn, by the transcript's own clock. Continuing it, or starting the app again, ends no turn.
        if let at = fresh?.endedAt { since = min(since, at) }
        switch fresh?.ended {
        case .stopped(.usageLimit(let told)):
            var until = told
            if case .out(let u) = forecast { until = u }
            if let until, until <= now {
                since = max(since, until)
                return face(.stopped, "Usage is back, ready to go on", "Stopped")
            }
            // Nothing you can do about it, so it doesn't ask for you.
            return face(.resting, until.map { "Out of usage until " + Forecast.clock($0, now: now) } ?? "Out of usage", "Out of usage")
        case .stopped(let why): return face(.stopped, stopped(why), "Stopped")
        case .interrupted: return face(s.attention ? .done : .seen, stoppedByYou, "Done")
        case .finished(let line): return face(s.attention ? .done : .seen, line ?? "Finished", "Done")
        case nil:
            // Finished while you were away, and its transcript hasn't been read yet.
            if s.attention, fresh?.blank != true { return face(.done, "Finished", "Done") }
            return face(.idle, s.claudePid == nil ? "Starting Claude" : "Ready for your next message", "Idle")
        }
    }

    /// Esc, or a no to what Claude asked. The status bar says it with the same words.
    static let stoppedByYou = "You stopped it"

    private static func asking(_ s: LiveSession, _ feed: FeedReading?, _ screen: () -> [String]?) -> String {
        // From the transcript only when a single call is open, and none of the subagents could be the one asking.
        if let a = feed?.asked, a.words.kind == .ask || a.words.kind == .plan || (s.waitingFor == "permission prompt" && s.runningAgents == 0) { return a.words.wants }
        switch s.waitingFor {
        case "permission prompt": return screen().flatMap(ClaudeScreen.asksLeave) ?? "Wants your permission"
        case "sandbox request": return "Wants to go outside its sandbox"
        case "worker request": return "A subagent wants your permission"
        // Claude's file says a moment later what it waits for; until then its screen does.
        default: return screen().flatMap(ClaudeScreen.asksLeave) ?? "Asks you a question"
        }
    }

    private static func stopped(_ why: StopReason) -> String {
        switch why {
        case .usageLimit: return "Out of usage"
        case .loggedOut: return "Stopped: the account is logged out"
        case .connection: return "Stopped: the connection was lost"
        case .service: return "Stopped: Anthropic couldn’t answer"
        }
    }

    // MARK: Time

    /// "now", "3m", "2h", "1d": how long it has stood like this.
    func age(now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(since)))
        return s < 60 ? "now" : s < 3600 ? "\(s / 60)m" : s < 86_400 ? "\(s / 3600)h" : "\(s / 86_400)d"
    }

    /// "2m 14s": the running clock of a working session.
    func elapsed(now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(since)))
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m \(two(s % 60))s" : "\(s / 3600)h \(s % 3600 / 60)m"
    }

    static let quietAfter: TimeInterval = 86_400

    /// Quiet for a day: it leaves the sidebar and waits on the project page. Never one that works, wants you, or
    /// finished something you haven't seen.
    func isQuiet(now: Date = Date()) -> Bool {
        [.idle, .seen, .resting].contains(state) && now.timeIntervalSince(stirred ?? since) >= Self.quietAfter
    }

    /// Has a row in the sidebar as a session.
    func isListed(now: Date = Date()) -> Bool { !isShell && !isQuiet(now: now) }

    /// When this could look different with nothing happening: `isQuiet`, or usage that comes back.
    func changesBy(_ feed: FeedReading?, now: Date = Date()) -> Date? {
        var at: [Date] = []
        if [.idle, .seen, .resting].contains(state), !isShell { at.append((stirred ?? since).addingTimeInterval(Self.quietAfter)) }
        if case .stopped(.usageLimit(let u?))? = feed?.ended { at.append(u) }
        return at.filter { $0 > now }.min()
    }

    // MARK: Spoken

    /// For VoiceOver: "Queue uploads while offline. Needs you. Wants to run the browser tests. 3 minutes."
    func spoken(now: Date = Date()) -> String {
        var parts = [title]
        if isShell { parts.append(line); return parts.joined(separator: ". ") + "." }
        parts.append(state == .done ? "Done, not seen yet" : state == .working ? "Claude is working" : word)
        if line != word, !(state == .stopped && line.hasPrefix("Stopped: ")) { parts.append(line) }
        else if line.hasPrefix("Stopped: ") { parts[1] = line.replacingOccurrences(of: "Stopped: ", with: "Stopped, ") }
        let s = max(0, Int(now.timeIntervalSince(since)))
        if s >= 60 {
            let (n, unit) = s < 3600 ? (s / 60, "minute") : s < 86_400 ? (s / 3600, "hour") : (s / 86_400, "day")
            parts.append((state == .working ? "For " : "") + "\(n) \(unit)\(n == 1 ? "" : "s")" + (state == .working ? "" : " ago"))
        }
        return parts.joined(separator: ". ") + "."
    }
}
