import Foundation

// What Activity knows (new look): one reading of the index, and what it says about a month. No interface, no clock of
// its own, so that the words can be checked.

/// One project's or account's part of a month.
struct ActivityShare: Equatable {
    var minutes = 0, sessions = 0, tokens = 0
}

/// All of the index at once (`ActivityIndex.history`). Days are "2026-12-25", months "2026-12".
struct ActivityHistory: Equatable {
    struct Day: Equatable {
        /// Minutes with anything going on, and by account; two accounts at once count for both there.
        var minutes = 0
        var by: [String: Int] = [:]
        var sessions = 0, tokens = 0, messages = 0
        /// The same by account; what one of them had none of isn't in there.
        /// Which of the day's 288 five minutes had anything in them.
        var blocks = DayBlocks()
        /// Minutes by project and by model.
        var projects: [String: Int] = [:], models: [String: Int] = [:]
        var tokensBy: [String: Int] = [:], sessionsBy: [String: Int] = [:], messagesBy: [String: Int] = [:]
        mutating func add(tokens t: Int = 0, messages m: Int = 0, sessions s: Int = 0, of account: String) {
            tokens += t; messages += m; sessions += s
            if t > 0 { tokensBy[account, default: 0] += t }
            if m > 0 { messagesBy[account, default: 0] += m }
            if s > 0 { sessionsBy[account, default: 0] += s }
        }
        /// Another day with it. Minutes of two days add up, sessions that ran on both don't.
        mutating func add(_ d: Day, sessions: Bool) {
            minutes += d.minutes
            for (a, m) in d.by { by[a, default: 0] += m }
            tokens += d.tokens; messages += d.messages
            for (a, n) in d.tokensBy { tokensBy[a, default: 0] += n }
            for (a, n) in d.messagesBy { messagesBy[a, default: 0] += n }
            if sessions { self.sessions += d.sessions; for (a, n) in d.sessionsBy { sessionsBy[a, default: 0] += n } }
        }
        init(minutes: Int = 0, by: [String: Int] = [:], sessions: Int = 0, tokens: Int = 0, messages: Int = 0) {
            self.minutes = minutes; self.by = by; self.sessions = sessions; self.tokens = tokens; self.messages = messages
        }
        var isOn: Bool { minutes > 0 || sessions > 0 || messages > 0 || tokens > 0 }
        /// The square's shade, 0 to 4: up to an hour and a half, a bit over three hours, a bit over five, more.
        var level: Int { minutes >= 320 ? 4 : minutes >= 200 ? 3 : minutes >= 90 ? 2 : isOn ? 1 : 0 }
    }
    struct Month: Equatable {
        var sessions = 0
        var tokens = TokenCounts()
        /// Counted by Claude Code itself on days whose transcripts are gone, without saying what kind.
        var unsplit = 0
        var projects: [String: ActivityShare] = [:], accounts: [String: ActivityShare] = [:]
        mutating func add(_ t: TokenCounts, unsplit u: Int) { tokens = tokens + t; unsplit += u }
    }
    var days: [String: Day] = [:]
    var months: [String: Month] = [:]
    /// Every session on every day it ran, in the order of the days; its account and project by their place in `names`.
    struct Ran: Equatable { var day: String, id: Int32, account: Int32, project: Int32, messages: Int32, tokens: Int }
    var ran: [Ran] = [], names: [String] = []

    /// The first day anything happened on.
    var first: String?
}

/// A day's five minutes, one bit each.
struct DayBlocks: Equatable {
    var a: UInt64 = 0, b: UInt64 = 0, c: UInt64 = 0, d: UInt64 = 0, e: UInt64 = 0
    mutating func insert(_ i: Int) {
        let bit = UInt64(1) << UInt64(i & 63)
        switch i >> 6 { case 0: a |= bit; case 1: b |= bit; case 2: c |= bit; case 3: d |= bit; case 4: e |= bit; default: break }
    }
    mutating func add(_ o: DayBlocks) { a |= o.a; b |= o.b; c |= o.c; d |= o.d; e |= o.e }
    func has(_ i: Int) -> Bool { [a, b, c, d, e][i >> 6] >> UInt64(i & 63) & 1 == 1 }
    var count: Int { a.nonzeroBitCount + b.nonzeroBitCount + c.nonzeroBitCount + d.nonzeroBitCount + e.nonzeroBitCount }
    /// Those that are in it, in order.
    func each(_ body: (Int) -> Void) {
        for (k, w) in [a, b, c, d, e].enumerated() { var w = w; while w != 0 { body(k * 64 + w.trailingZeroBitCount); w &= w - 1 } }
    }
}

enum ActivityReading: Equatable {
    case counted(ActivityHistory)
    /// No index yet, or nothing in it for this filter.
    case nothing
    case failed
}

/// A year and a month of it, 1 to 12.
struct MonthRef: Hashable, Comparable {
    var year: Int, month: Int
    init(_ year: Int, _ month: Int) { self.year = year; self.month = month }
    /// Of a day or month key.
    init?(_ key: String) {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count >= 2, (1...12).contains(p[1]) else { return nil }
        self.init(p[0], p[1])
    }
    var key: String { String(format: "%04d-%02d", year, month) }
    func day(_ d: Int) -> String { key + String(format: "-%02d", d) }
    func moved(_ n: Int) -> MonthRef { let i = year * 12 + month - 1 + n; return MonthRef(i / 12, i % 12 + 1) }
    static func < (a: Self, b: Self) -> Bool { (a.year, a.month) < (b.year, b.month) }
    var length: Int {
        let c = Calendar.current
        return c.date(from: DateComponents(year: year, month: month, day: 1)).flatMap { c.range(of: .day, in: .month, for: $0)?.count } ?? 30
    }
    var name: String { Calendar.current.standaloneMonthSymbols[month - 1] }
    var short: String { Calendar.current.shortStandaloneMonthSymbols[month - 1] }
}

/// A month in words and numbers.
struct MonthStory: Equatable {
    var title: String, line: String
    var sessions = 0, minutes = 0, streak = 0, tokens = 0
    /// Days of the month that have been.
    var days = 0

    /// `scope`: the one project it is about, by name; `project`: how a project is called.
    static func tell(_ h: ActivityHistory, _ m: MonthRef, today: String, scope: String? = nil, project: (String) -> String) -> MonthStory {
        let now = MonthRef(today) ?? m, current = m == now
        let dates = Dictionary(grouping: h.days.keys, by: { String($0.prefix(7)) })
        func minutes(_ r: MonthRef) -> Int { (dates[r.key] ?? []).reduce(0) { $0 + (h.days[$1]?.minutes ?? 0) } }
        let len = current ? Int(today.suffix(2)) ?? m.length : m.length, mine = (1...max(1, len)).map { h.days[m.day($0)] ?? .init() }
        let min = minutes(m), info = h.months[m.key] ?? .init(), first = h.first.flatMap { MonthRef($0) }
        var run = 0, best = 0
        for d in mine { run = d.isOn ? run + 1 : 0; best = max(best, run) }
        var s = MonthStory(title: "", line: "", sessions: info.sessions, minutes: min, streak: best, tokens: info.tokens.total + info.unsplit, days: len)

        // Against the other months of the year, by the day, so that a month that isn't over isn't called a quiet one.
        let others = (1...12).map { MonthRef(m.year, $0) }.filter { $0 != m && $0 <= now && $0 != now && minutes($0) > 0 }
        let pace = Double(min) / Double(max(1, len)), usual = others.isEmpty ? 0 : others.reduce(0) { $0 + Double(minutes($1)) / Double($1.length) } / Double(others.count)
        let r = usual > 0 ? pace / usual : 1, was = current ? "is" : "was", n = m.name
        if !mine.contains(where: \.isOn) { s.title = current ? "Nothing in \(n) yet" : "Nothing in \(n)" }
        else if m == first { s.title = "\(n) \(was) the first month" }
        else if current, len < 4 { s.title = "\(n) has just begun" }
        else if min > 0, !others.isEmpty, others.allSatisfy({ minutes($0) < min }) { s.title = "\(n) \(was) \(current ? "the" : "your") best month\(current ? " yet" : "")" }
        else if r > 1.12 { s.title = "\(n) \(was) a good month" }
        else if r < 0.55 { s.title = "\(n) \(was) mostly rest" }
        else if r < 0.85 { s.title = "\(n) \(was) a quiet month" }
        else { s.title = "\(n) \(was) a steady month" }

        // How it compares, and where the time went.
        var said: [String] = []
        let before = m.moved(-1), until = before.day(Swift.min(len, before.length))
        // as much of the last month as there has been of this one
        let had = (dates[before.key] ?? []).reduce(0) { !current || $1 <= until ? $0 + (h.days[$1]?.minutes ?? 0) : $0 }
        if mine.contains(where: \.isOn) {
            if m == first { said.append(current ? "Counting begins here." : "Counting began here.") }
            else if had > 0 { said.append(ActivityStory.against(min, had, current && len < before.length ? "than by \(date(until))" : "than in \(before.name)")) }
            let top = info.projects.filter { !$0.key.isEmpty }.max { ($0.value.minutes, $0.value.tokens, $1.key) < ($1.value.minutes, $1.value.tokens, $0.key) }
            var week = [Int](repeating: 0, count: 7)
            for (i, d) in mine.enumerated() { if let w = weekday(m.day(i + 1)) { week[w] += d.minutes } }
            // A weekday is only busiest once there have been a few of each.
            let busy = mine.filter(\.isOn).count >= 7 && len >= 14 && min > 0 ? week.indices.max { week[$0] < week[$1] }.map { Calendar.current.weekdaySymbols[$0] + "s" } : nil
            let are = current ? "are" : "were"
            if scope == nil, let top, info.projects.count > 1 { said.append("Mostly \(project(top.key))" + (busy.map { ", and \($0) \(are) busiest." } ?? ".")) }
            else if let busy { said.append("\(busy) \(are) busiest.") }
        }
        s.line = ((scope.map { ["In \($0)."] } ?? []) + said).joined(separator: " ")
        return s
    }

    /// 0 is Sunday.
    static func weekday(_ day: String) -> Int? { ActivityPeriod.number(day).map(ActivityPeriod.weekday) }

    /// "7h 54m"
    static func hours(_ minutes: Int) -> String { Forecast.short(minutes) }
    static func sessions(_ n: Int) -> String { "\(n) session\(n == 1 ? "" : "s")" }
    /// "Tuesday, December 25", in the Mac's own order.
    static func long(_ day: String) -> String { ActivityIndex.date(ofDay: day)?.formatted(.dateTime.weekday(.wide).day().month(.wide)) ?? day }
    /// "December 25"
    static func date(_ day: String) -> String { ActivityIndex.date(ofDay: day)?.formatted(.dateTime.day().month(.wide)) ?? day }
}

