import Foundation

// What Activity says (new look): the sentence at the top for any stretch of time, and the headline and line over every part
// below it. Only words and numbers, so that they can be checked. A month's sentence is MonthStory's.

struct ActivityStory: Equatable {
    var title = "", line = ""

    /// `who`: what the person is called here, or "You". `scope`: the one account, project or model it is about, by name; `h` and `f` are of the same.
    static func tell(_ h: ActivityHistory, _ f: ActivityFacts, _ p: ActivityPeriod, today: String, who: String = "You", scope: String? = nil, project: (String) -> String) -> ActivityStory {
        let first = h.first ?? today
        switch p {
        case .month(let m):
            let s = MonthStory.tell(h, m, today: today, scope: scope, project: project)
            return .init(title: s.title, line: s.line)
        case .all:
            var said: [String] = []
            if first == today { said.append("It begins today.") } else {
                let named = f.projects.filter { !$0.name.isEmpty }
                said.append("\(count(f.days, "day")) with Claude since \(date(first, today))" + (scope == nil && named.count > 1 ? ", on \(Say.lower(named.count)) projects." : "."))
                said.append(lately(h, today))
            }
            return .init(title: scope ?? "\(who) and Claude", line: said.joined(separator: " "))
        case .year(let y):
            let mine = spent(h) { $0.hasPrefix("\(y)-") }, now = Int(today.prefix(4)) ?? y, current = y == now
            guard mine.on > 0 else { return .init(title: current ? "Nothing in \(y) yet" : "Nothing in \(y)", line: scope.map { "In \($0)." } ?? "") }
            let years = Set(h.days.filter { $0.value.isOn }.keys.compactMap { Int($0.prefix(4)) }), others = years.subtracting([y])
            var title = current ? "\(y) so far" : "\(y)"
            if !others.isEmpty, others.allSatisfy({ o in spent(h) { $0.hasPrefix("\(o)-") }.minutes < mine.minutes }), mine.minutes > 0 { title = current ? "\(y) is the best year yet" : "\(y) was your best year" }
            else if y == years.min(), current == false { title = "\(y) was the first year" }
            var said: [String] = []
            if y == years.min(), !first.hasSuffix("01-01") { said.append("It began on \(MonthStory.date(first)).") }
            else if years.contains(y - 1) {
                // a year that isn't over is held against as much of the last one
                let until = current ? "\(y - 1)" + today.dropFirst(4) : "\(y - 1)-12-31", had = spent(h) { $0.hasPrefix("\(y - 1)-") && $0 <= until }
                if had.minutes > 0 { said.append(against(mine.minutes, had.minutes, current ? "than by \(MonthStory.date(until)) of \(y - 1)" : "than in \(y - 1)")) }
            }
            if let m = mostly(f, scope: scope, project) { said.append(m) }
            return .init(title: title, line: ((scope.map { ["In \($0)."] } ?? []) + said).joined(separator: " "))
        case .last(let n, back: let back):
            let to = ActivityPeriod.day(today, moved: -n * back), from = ActivityPeriod.day(to, moved: 1 - n), before = ActivityPeriod.day(from, moved: -n)
            let mine = spent(h) { $0 >= from && $0 <= to }, had = spent(h) { $0 >= before && $0 < from }, days = n == 365 ? "12 months" : "\(n) days"
            // Further back it goes by its dates, as short as they can be said: the button beside the headline has them in full.
            var what: String, were: String, none: String
            if back == 0 { (what, were, none) = ("The last \(days)", " were ", "Nothing in the last \(days)") }
            else if n == 365 {
                what = back == 1 ? "The year before" : "The year to \(MonthRef(to).map { "\($0.name) \($0.year)" } ?? to)"
                (were, none) = (" was ", "Nothing in the " + what.dropFirst(4))
            } else if from.prefix(4) == to.prefix(4) {
                what = ActivityPeriod.dates(from, to, today: today, long: from.prefix(7) == to.prefix(7))
                (were, none) = (" was ", "Nothing from \(what)")
            } else {
                let begins = ActivityIndex.date(ofDay: from)?.formatted(.dateTime.day().month(.abbreviated)) ?? from
                (what, were, none) = ("\(days) from \(begins)", " were ", "Nothing in \(days) from \(begins)")
            }
            // a line may end before "to", never inside a date
            if back > 0 { func whole(_ s: String) -> String { s.replacingOccurrences(of: "([^ ]+) ([0-9]+)(?= |$)", with: "$1\u{00A0}$2", options: .regularExpression) }; what = whole(what); none = whole(none) }
            guard mine.on > 0 else { return .init(title: none, line: scope.map { "In \($0)." } ?? "") }
            var title = what, said: [String] = []
            // only against as many days, all of which could have had something
            if first <= before, had.minutes > 0 {
                let r = Double(mine.minutes) / Double(had.minutes)
                title = what + were + (r > 1.12 ? "good" : r < 0.55 ? "mostly rest" : r < 0.85 ? "quiet" : "steady")
                said.append(against(mine.minutes, had.minutes, "than in the \(days) before"))
            }
            if let m = mostly(f, scope: scope, project) { said.append(m) }
            return .init(title: title, line: ((scope.map { ["In \($0)."] } ?? []) + said).joined(separator: " "))
        }
    }

    private static func spent(_ h: ActivityHistory, _ holds: (String) -> Bool) -> (minutes: Int, on: Int) {
        h.days.reduce((0, 0)) { a, d in holds(d.key) && d.value.isOn ? (a.0 + d.value.minutes, a.1 + 1) : a }
    }
    /// "5h today, 16h in the last 7 days, 3 hours less than in the 7 before."
    private static func lately(_ h: ActivityHistory, _ today: String) -> String {
        let from = ActivityPeriod.day(today, moved: -6), before = ActivityPeriod.day(from, moved: -7), now = h.days[today]?.minutes ?? 0
        let week = spent(h) { $0 >= from && $0 <= today }.minutes, had = spent(h) { $0 >= before && $0 < from }.minutes, d = week - had
        guard week > 0 else { return "Nothing in the last 7 days." }
        let first = (now > 0 ? "\(MonthStory.hours(now)) today" : "Nothing yet today") + ", \(MonthStory.hours(week)) in the last 7 days"
        guard had > 0 else { return first + "." }
        return first + (abs(d) < 30 ? ", as in the 7 before." : ", \(round(abs(d))) \(d > 0 ? "more" : "less") than in the 7 before.")
    }
    static func against(_ a: Int, _ b: Int, _ than: String) -> String {
        let d = a - b
        return abs(d) < 30 ? "About as many hours \(than.replacingOccurrences(of: "than ", with: "as "))." : "\(round(abs(d))) \(d > 0 ? "more" : "less") \(than)."
    }
    /// "31 hours", "45 minutes".
    static func round(_ minutes: Int) -> String {
        guard minutes >= 60 else { return count(minutes, "minute") }
        return count(Int((Double(minutes) / 60).rounded()), "hour")
    }
    static func count(_ n: Int, _ word: String) -> String { "\(ActivityFmt.int(n)) \(word)\(n == 1 ? "" : "s")" }
    /// With the year, when it isn't this one's.
    static func date(_ d: String, _ today: String) -> String {
        d.prefix(4) == today.prefix(4) ? MonthStory.date(d) : ActivityIndex.date(ofDay: d)?.formatted(.dateTime.day().month(.wide).year()) ?? d
    }
    private static func mostly(_ f: ActivityFacts, scope: String?, _ project: (String) -> String) -> String? {
        let top = f.projects.first { !$0.name.isEmpty }.map(\.name), day = ActivityClock.busiest(f)
        let days = day.map { "\(Calendar.current.weekdaySymbols[$0])s are busiest" }
        if scope == nil, let top, f.projects.count > 1 { return (ActivityHead.leads(f) ? "Mostly \(project(top))" : "The most went into \(project(top))") + (days.map { ", and \($0)." } ?? ".") }
        return days.map { $0 + "." }
    }
}

/// When in the week and the day.
enum ActivityClock {
    /// The weekday with most of it, 0 is Sunday; only once there have been enough days for it to mean something.
    static func busiest(_ f: ActivityFacts) -> Int? {
        guard f.days >= 14, f.clock.count == 168 else { return nil }
        let w = week(f)
        return w.indices.max { w[$0] < w[$1] }
    }
    static func week(_ f: ActivityFacts) -> [Int] { f.clock.count == 168 ? (0..<7).map { d in f.clock[d * 24..<d * 24 + 24].reduce(0, +) } : [] }
    /// By hour, of every day or of one weekday.
    static func hours(_ f: ActivityFacts, weekday: Int? = nil) -> [Int] {
        guard f.clock.count == 168 else { return [Int](repeating: 0, count: 24) }
        return (0..<24).map { h in weekday.map { f.clock[$0 * 24 + h] } ?? (0..<7).reduce(0) { $0 + f.clock[$1 * 24 + h] } }
    }
    /// The fullest hour, weighed with its neighbours: one that was full by chance is no habit.
    static func peak(_ hours: [Int]) -> Int? {
        let near = hours.indices.map { h in hours[(h + 23) % 24] + 2 * hours[h] + hours[(h + 1) % 24] }
        return near.indices.max { near[$0] < near[$1] }.flatMap { near[$0] > 0 ? $0 : nil }
    }
    /// The shortest stretch of the clock with half of all the time in it: from this hour, for so many.
    static func half(_ hours: [Int]) -> (from: Int, hours: Int)? {
        let all = hours.reduce(0, +)
        guard all > 0 else { return nil }
        for n in 1...24 {
            let best = (0..<24).map { s in (s, (0..<n).reduce(0) { $0 + hours[(s + $1) % 24] }) }.max { ($0.1, -$0.0) < ($1.1, -$1.0) }!
            if best.1 * 2 >= all { return (best.0, n) }
        }
        return nil
    }
    /// "2 pm", "14:00", as the Mac writes it; noon and midnight by name where it says am and pm.
    static func name(_ hour: Int) -> String {
        let s = Calendar.current.date(bySettingHour: hour % 24, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_000_000_000)).map(UsageLine.hour) ?? "\(hour)"
        return s.hasSuffix("m") && hour % 12 == 0 ? hour % 24 == 0 ? "midnight" : "noon" : s
    }
    static func moment(_ minutes: Int) -> String {
        Calendar.current.date(bySettingHour: minutes / 60 % 24, minute: minutes % 60, second: 0, of: Date(timeIntervalSince1970: 1_000_000_000)).map(UsageLine.time) ?? ""
    }
}

/// What a table or drawing is, and what is to be said about it.
struct ActivityHead: Equatable {
    var title: String, line = ""

    /// One project had enough of the time to stand for all of it.
    static func leads(_ f: ActivityFacts) -> Bool {
        let named = f.projects.filter { !$0.name.isEmpty }
        return (named.first?.minutes ?? 0) * 10 >= max(1, named.reduce(0) { $0 + $1.minutes }) * 4
    }
    static func projects(_ f: ActivityFacts) -> ActivityHead {
        let named = f.projects.filter { !$0.name.isEmpty }
        guard !named.isEmpty else { return .init(title: "Projects", line: "Days only a total is left of have no project.") }
        return .init(title: "Projects", line: named.count == 1 ? "All of it went into one." : "\(Say.number(named.count)) in all." + twice(f.projects, f))
    }
    static func accounts(_ f: ActivityFacts) -> ActivityHead { .init(title: "Accounts", line: "\(Say.number(f.accounts.count)) in all." + twice(f.accounts, f)) }
    /// Their times add up to more than there was.
    private static func twice(_ p: [ActivityPart], _ f: ActivityFacts) -> String { p.reduce(0) { $0 + $1.minutes } > f.minutes ? " Where two ran side by side, the time counts for both." : "" }
    static func files(_ f: ActivityFacts) -> ActivityHead { .init(title: "Files", line: "\(ActivityFmt.int(f.added)) lines written, \(ActivityFmt.int(f.removed)) taken out. The ones edited most:") }
    static func models(_ f: ActivityFacts) -> ActivityHead {
        let out = f.models.max { $0.tokens.output < $1.tokens.output }
        return .init(title: "Models", line: f.models.count == 1 ? "All with one." : out.map { "\(ActivityFmt.model($0.name)) wrote \(share($0.tokens.output, f.tokens.output)) of the tokens Claude wrote." } ?? "")
    }
    static func tokens(_ f: ActivityFacts) -> ActivityHead {
        let t = f.tokens, s = share(t.cacheRead, f.total)
        return .init(title: "Tokens", line: t.cacheRead * 2 > f.total ? "\(s.prefix(1).uppercased() + s.dropFirst()) were read from the cache, which costs least." : "\(big(f.total)) in all.")
    }
    static func tools(_ f: ActivityFacts) -> ActivityHead {
        .init(title: "Tools", line: "\(ActivityFmt.int(f.calls)) \(f.calls == 1 ? "call" : "calls")" + (f.tools.first.map { ", \(share($0.value, f.calls)) of them \($0.name)." } ?? ".") + (f.subagents > 0 ? " \(ActivityFmt.int(f.subagents)) \(f.subagents == 1 ? "subagent was" : "subagents were") sent out." : ""))
    }
    static func day(_ f: ActivityFacts) -> ActivityHead {
        let hours = ActivityClock.hours(f), half = ActivityClock.half(hours)
        return .init(title: "Time of day", line: (ActivityClock.peak(hours).map { "Fullest around \(ActivityClock.name($0)). " } ?? "") + (half.map { "Half of it lies between \(ActivityClock.name($0.from)) and \(ActivityClock.name($0.from + $0.hours))." } ?? ""))
    }
    static func week(_ f: ActivityFacts) -> ActivityHead { .init(title: "Weekdays", line: ActivityClock.busiest(f).map { "\(Calendar.current.weekdaySymbols[$0])s are fullest." } ?? "") }
    /// Under the prices: what they are and what they aren't.
    static func price(_ f: ActivityFacts, today: String) -> String {
        let missing = f.unpriced.map { ActivityFmt.model($0.name) }
        return "What it would have cost at Anthropic’s API prices of \(ActivityStory.date(ActivityPrices.asOf, today).replacingOccurrences(of: " ", with: "\u{00A0}")). An estimate, not a bill." + (missing.isEmpty ? "" : " Without \(list(missing)), whose price isn’t known here.")
    }

    static let rather = "Rather too low than too high: caches kept for an hour, web searches and long prompts to Haiku cost more than is counted here."

    static func list(_ s: [String]) -> String { s.count < 2 ? s.first ?? "" : s.dropLast().joined(separator: ", ") + " and " + s.last! }
    /// "38.6 billion"
    static func big(_ n: Int) -> String {
        for (v, word) in [(1e9, "billion"), (1e6, "million")] where Double(n) >= v * 0.9995 {
            let x = Double(n) / v
            return (x < 99.95 ? String(format: "%.1f", x).replacingOccurrences(of: ".0", with: "") : ActivityFmt.int(Int(x.rounded()))) + " " + word
        }
        return ActivityFmt.int(n)
    }
    /// "half", "three in four", "97 in 100"; never rounded up to all or down to none.
    static func share(_ a: Int, _ b: Int) -> String {
        guard b > 0 else { return "none" }
        if a >= b { return "all" }
        let p = min(99, max(1, Int((Double(a) / Double(b) * 100).rounded())))
        return p == 50 ? "half" : "\(p) in 100"
    }
    /// "$15", "$14,900", "$0.42": as exact as an estimate can be.
    static func money(_ v: Double) -> String {
        if v < 0.005 { return v > 0 ? "under a cent" : "$0" }
        if v < 10 { return String(format: "$%.2f", v) }
        let step = v < 1000 ? 1.0 : v < 10_000 ? 10 : 100
        return "$" + ActivityFmt.int(Int((v / step).rounded() * step))
    }
}


/// A name from the index as people read it.
enum ActivityName {
    /// "claude_ai_Claude_Docs" is "Claude Docs", "plugin_vercel_vercel" is "vercel".
    static func server(_ s: String) -> String {
        var n = s
        for p in ["claude_ai_", "plugin_"] where n.hasPrefix(p) { n = String(n.dropFirst(p.count)) }
        let parts = n.split(separator: "_")
        if s.hasPrefix("plugin_"), parts.count == 2, parts[0] == parts[1] { n = String(parts[0]) }
        return n.replacingOccurrences(of: "_", with: " ")
    }
    /// "vercel:deploy" is "deploy".
    static func skill(_ s: String) -> String { s.split(separator: ":").last.map(String.init) ?? s }
    /// "frontend-design@official" is "frontend-design".
    static func plugin(_ s: String) -> String { s.split(separator: "@").first.map(String.init) ?? s }
}
