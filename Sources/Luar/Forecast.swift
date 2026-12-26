import Foundation

// Will an account's 5-hour usage last until it resets? Worked out from what Claude Code says about the plan
// with its answers (StatusLine.swift) and from its own saved copy; nothing here asks for anything or runs on its own.
// A reading is a guide until its window ends: half an hour or an hour later it is still nearly right, and whoever shows it
// says from when it is. Only what it foretold for a moment that has passed is no longer said.
//
// One set of words for every screen: "18m early" in rows, "Studio runs out 18 minutes before its reset" in sentences.

enum Forecast: Equatable {
    /// Nothing to say: no reading, an old one, or a window that has only just begun.
    case unknown
    case lasts(reset: Date)
    case early(minutes: Int, reset: Date)
    /// Used up, 5-hour or weekly.
    case out(until: Date)
    case loggedOut

    struct Sample: Equatable { var at: Date; var percent: Double; var reset: Date }

    static let window: TimeInterval = 5 * 3600
    /// One long answer at the start of a window would make any forecast alarming.
    static let tooSoon: TimeInterval = 10 * 60
    /// Readings are rounded and estimates wobble: this close to the reset counts as lasting...
    static let slack: TimeInterval = 5 * 60
    /// ...and an account already said to run out early has to do better than that to be let off.
    static let slackOnceEarly: TimeInterval = -5 * 60
    /// How far back "lately" goes, and how much of it there has to be.
    static let lately: TimeInterval = 40 * 60
    static let latelyLeast: TimeInterval = 9 * 60

    /// `earlier`: past readings, any order. `last`: what was said before, so that a forecast at the edge doesn't flip
    /// back and forth with every reading.
    static func make(_ usage: Usage?, login: LoginProblem? = nil, earlier: [Sample] = [], last: Forecast = .unknown, now: Date = Date()) -> Forecast {
        if login != nil { return .loggedOut }
        guard let usage else { return .unknown }
        // Used up stays used up until the reset, however old the reading.
        let full = ([usage.session].compactMap { $0 } + usage.weekly.filter { !$0.label.contains(" · ") }).filter { $0.percent >= 99.5 }
        if let until = full.compactMap(\.resetsAt).filter({ $0 > now }).max() { return .out(until: until) }
        guard let s = usage.session, let reset = s.resetsAt, reset > now else { return .unknown }
        let at = usage.fetchedAt, begun = reset.addingTimeInterval(-window), ran = at.timeIntervalSince(begun)
        guard ran >= tooSoon, ran <= window else { return .unknown }
        var rate = s.percent / ran   // percent a second, over the whole window
        // The last half hour says more about the next one than this morning does.
        let near = earlier.filter { abs($0.reset.timeIntervalSince(reset)) < 120 && $0.at < at && at.timeIntervalSince($0.at) <= lately && $0.percent <= s.percent }
        if let first = near.min(by: { $0.at < $1.at }), at.timeIntervalSince(first.at) >= latelyLeast {
            rate = 0.35 * rate + 0.65 * (s.percent - first.percent) / at.timeIntervalSince(first.at)
        }
        guard rate > 0 else { return .lasts(reset: reset) }
        let early = reset.timeIntervalSince(at.addingTimeInterval((100 - s.percent) / rate))
        var edge = slack
        if case .early(_, let r) = last, abs(r.timeIntervalSince(reset)) < 120 { edge = slackOnceEarly }
        guard early >= edge else { return .lasts(reset: reset) }
        // It should have run out by now, and nobody has looked.
        if usage.isOld(now: now), reset.addingTimeInterval(-early) <= now { return .unknown }
        return .early(minutes: max(1, Int((early / 60).rounded())), reset: reset)
    }

    // MARK: Meaning

    /// The accent, and a place in what asks for you: an account that will run out early, an expired login.
    var wantsYou: Bool {
        switch self { case .early, .loggedOut: return true; default: return false }
    }

    /// A session can be started on it.
    var usable: Bool {
        switch self { case .out, .loggedOut: return false; default: return true }
    }

    // MARK: Words

    /// Beside a name in a row: "18m early". nil when there is nothing to say.
    func row(now: Date = Date()) -> String? {
        switch self {
        case .unknown: return nil
        case .lasts: return "Lasts until its reset"
        case .early(let m, _): return Self.short(m) + " early"
        case .out(let until): return "Back " + Self.moment(until, now: now)
        case .loggedOut: return "Logged out"
        }
    }

    /// A sentence of its own, without the account's name: "Runs out 18 minutes before its reset".
    func line(now: Date = Date()) -> String? {
        switch self {
        case .unknown: return nil
        case .lasts(let reset): return "Lasts until its reset " + Self.moment(reset, now: now)
        case .early(let m, _): return "Runs out \(Self.long(m)) before its reset"
        case .out(let until): return "Out of usage until " + Self.clock(until, now: now)
        case .loggedOut: return "Logged out"
        }
    }

    /// "Studio runs out 18 minutes before its reset."
    func sentence(_ name: String, now: Date = Date()) -> String? {
        switch self {
        case .unknown: return nil
        case .lasts(let reset): return "\(name) lasts until its reset \(Self.moment(reset, now: now))."
        case .early(let m, _): return "\(name) runs out \(Self.long(m)) before its reset."
        case .out(let until): return "\(name) is out of usage until \(Self.clock(until, now: now))."
        case .loggedOut: return "\(name) is logged out."
        }
    }

    static func short(_ m: Int) -> String { m < 60 ? "\(m)m" : m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m" }

    static func long(_ m: Int) -> String {
        func n(_ v: Int, _ word: String) -> String { "\(v) \(word)\(v == 1 ? "" : "s")" }
        return m < 60 ? n(m, "minute") : m % 60 == 0 ? n(m / 60, "hour") : n(m / 60, "hour") + " " + n(m % 60, "minute")
    }

    /// "9:00 pm" today, "tomorrow, 9:00 am", "Monday, 9:00 am" within a week, "3 January, 9:00 am" after; the same back
    /// from "yesterday". The Mac's own clock style and time zone, and the one way the whole app says when something is.
    static func clock(_ d: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = d.formatted(date: .omitted, time: .shortened).replacingOccurrences(of: "AM", with: "am").replacingOccurrences(of: "PM", with: "pm")
            .replacingOccurrences(of: "\u{202F}", with: "\u{A0}")   // the system's narrow space looks like none beside a full one
        switch days(to: d, from: now, calendar) {
        case 0: return time
        case 1: return "tomorrow, " + time
        case -1: return "yesterday, " + time
        case -6...6: return d.formatted(.dateTime.weekday(.wide)) + ", " + time
        default: return d.formatted(.dateTime.day().month(.wide)) + ", " + time
        }
    }
    /// Whole days on the calendar: 1 is tomorrow, also at five to twelve.
    private static func days(to d: Date, from now: Date, _ calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day ?? 0
    }

    /// `clock` with its preposition: "at 9:00 pm", "on Monday, 9:00 am"; tomorrow needs none.
    static func moment(_ d: Date, now: Date = Date()) -> String {
        let n = days(to: d, from: now, .current)
        return (n == 0 ? "at " : abs(n) == 1 ? "" : "on ") + clock(d, now: now)
    }
}

/// Remembers each account's last readings and what was said about it. A few numbers per account, in memory.
@MainActor
final class ForecastBook {
    private var samples: [String: [Forecast.Sample]] = [:]
    private var said: [String: Forecast] = [:]
    static let kept = 16
    /// Every answer brings a reading, a busy minute many: only ones this far apart are kept, so that what is kept reaches
    /// back far enough to tell how fast it has been going lately (`Forecast.lately`).
    static let spaced: TimeInterval = 3 * 60

    /// A new set of readings (Store.usage).
    func note(_ usage: [String: Usage]) {
        for (id, u) in usage {
            guard let s = u.session, let reset = s.resetsAt else { continue }
            var list = samples[id] ?? []
            guard list.last.map({ u.fetchedAt > $0.at }) ?? true else { continue }
            if list.count > 1, let last = list.last, last.at.timeIntervalSince(list[list.count - 2].at) < Self.spaced { list.removeLast() }
            list.append(.init(at: u.fetchedAt, percent: s.percent, reset: reset))
            samples[id] = list.suffix(Self.kept)
        }
        for id in samples.keys where usage[id] == nil { samples[id] = nil; said[id] = nil }
    }

    func forecast(_ account: Account, usage: Usage?, now: Date = Date()) -> Forecast {
        let f = Forecast.make(usage, login: AccountLogin.problem(for: account), earlier: samples[account.id] ?? [], last: said[account.id] ?? .unknown, now: now)
        said[account.id] = f
        return f
    }
}
