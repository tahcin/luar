import Foundation

// Everything Activity can say about a stretch of time (new look): one reading of the index per stretch and filter
// (`ActivityIndex.facts`), off the main thread. No interface here, so that the numbers can be checked against the old page's
// queries and against plain SQL.

/// What the squares and bars count.
enum ActivityMeasure: Int, CaseIterable {
    case time, tokens, sessions, messages
    var name: String { ["Time", "Tokens", "Sessions", "Messages, yours and Claude’s"][rawValue] }
    func of(_ d: ActivityHistory.Day) -> Int { switch self { case .time: return d.minutes; case .tokens: return d.tokens; case .sessions: return d.sessions; case .messages: return d.messages } }
    func by(_ d: ActivityHistory.Day) -> [String: Int] { switch self { case .time: return d.by; case .tokens: return d.tokensBy; case .sessions: return d.sessionsBy; case .messages: return d.messagesBy } }
    func words(_ n: Int) -> String {
        switch self {
        case .time: return MonthStory.hours(n)
        case .tokens: return Fmt.compact(n) + " tokens"
        case .sessions: return ActivityFmt.int(n) + (n == 1 ? " session" : " sessions")
        case .messages: return ActivityFmt.int(n) + (n == 1 ? " message" : " messages")
        }
    }
    /// Along the axis.
    func short(_ n: Int) -> String { self == .time ? (n % 60 == 0 ? "\(n / 60)h" : "\(n)m") : n < 10_000 ? ActivityFmt.int(n) : Fmt.compact(n).replacingOccurrences(of: ".0", with: "") }
}

/// A stretch of time the page is about.
enum ActivityPeriod: Hashable {
    case all, year(Int), month(MonthRef)
    /// So many days (7, 30, 90, 365) up to and with today; `back`: as many before them, once, twice, and so on.
    case last(Int, back: Int = 0)

    static let lasts = [7, 30, 90, 365]
    /// Its first and last day; nil: no end on that side.
    func days(today: String) -> (from: String?, to: String?) {
        switch self {
        case .all: return (nil, nil)
        case .year(let y): return (MonthRef(y, 1).day(1), MonthRef(y, 12).day(31))
        case .month(let m): return (m.day(1), m.day(m.length))
        case .last(let n, back: let back): return (ActivityPeriod.day(today, moved: 1 - n * (back + 1)), back == 0 ? nil : ActivityPeriod.day(today, moved: -n * back))
        }
    }
    func holds(_ day: String, today: String) -> Bool { let d = days(today: today); return (d.from.map { day >= $0 } ?? true) && (d.to.map { day <= $0 } ?? true) }
    static func day(_ d: String, moved n: Int) -> String { number(d).map { string($0 + n) } ?? d }
    /// Days since the first of January 1970, a Thursday: thousands of days are gone through without asking a calendar.
    static func number(_ d: String) -> Int? {
        let u = d.utf8
        guard u.count == 10 else { return nil }
        var n = [0, 0, 0], k = 0
        for c in u { if c == 45 { k += 1; if k > 2 { return nil } } else if c >= 48, c <= 57 { n[k] = n[k] * 10 + Int(c) - 48 } else { return nil } }
        return ActivityIndex.daysFromCivil(n[0], n[1], n[2])
    }
    static func string(_ n: Int) -> String { ActivityIndex.civilString(n) }
    /// 0 is Sunday.
    static func weekday(_ n: Int) -> Int { ((n + 4) % 7 + 7) % 7 }
    static func lastName(_ n: Int) -> String { n == 365 ? "Last 12 months" : "Last \(n) days" }
    /// "Dec 13 to 19", "Nov 26 to Dec 2", with the year where it isn't this one's; day and month in the Mac's own order.
    static func dates(_ from: String, _ to: String, today: String, long: Bool = false) -> String {
        guard let a = ActivityIndex.date(ofDay: from), let b = ActivityIndex.date(ofDay: to) else { return "\(from) to \(to)" }
        let style = Date.FormatStyle.dateTime.day().month(long ? .wide : .abbreviated), x = a.formatted(style), y = b.formatted(style)
        let ya = from.prefix(4), yb = to.prefix(4), now = today.prefix(4)
        guard ya == yb else { return "\(x), \(ya) to \(y)" + (yb == now ? "" : ", \(yb)") }
        // the month only once, wherever it stands
        let da = "\(Int(from.suffix(2)) ?? 0)", db = "\(Int(to.suffix(2)) ?? 0)"
        let both = from.prefix(7) != to.prefix(7) ? "\(x) to \(y)" : x.hasSuffix(da) ? "\(x) to \(db)" : y.hasPrefix(db) ? "\(da) to \(y)" : "\(x) to \(y)"
        return yb == now ? both : "\(both), \(yb)"
    }
}

/// What one project, account or model had of it.
struct ActivityPart: Equatable {
    var name: String
    var minutes = 0, sessions = 0
    var tokens = TokenCounts(), unsplit = 0
    var added = 0, removed = 0, messages = 0
    /// At API prices, of the models whose price is known.
    var cost = 0.0
    var total: Int { tokens.total + unsplit }
}

struct ActivityFacts: Equatable {
    struct Run: Equatable { var days: Int, from: String, to: String }
    /// Work without a gap of more than a quarter of an hour. `at`: minutes after midnight.
    struct Stretch: Equatable { var day: String, at: Int, minutes: Int }
    struct Best: Equatable { var day: String, value: Int }

    var tokens = TokenCounts(), unsplit = 0
    var sessions = 0, messages = 0, prompts = 0, minutes = 0, added = 0, removed = 0, subagents = 0, calls = 0
    var days = 0
    var projects: [ActivityPart] = [], accounts: [ActivityPart] = [], models: [ActivityPart] = []
    /// Minutes by weekday (0 is Sunday) and hour: 168 of them, or none.
    var clock: [Int] = []
    var tools: [ActivityCount] = [], skills: [ActivityCount] = [], plugins: [ActivityCount] = [], servers: [ActivityCount] = []
    /// Skills and plugins only Claude Code itself has counted, over all time.
    var counted: [ActivityCount] = []
    var run: Run?, stretch: Stretch?, busiest: Best?, mostLines: Best?, mostTokens: Best?
    var biggest: ActivitySession?
    /// Of one project only.
    var files: [ActivityFileEdit] = []
    /// The same time as bars.
    var bars = ActivityBars()
    /// The last ones.
    var recent: [ActivitySession] = []

    var total: Int { tokens.total + unsplit }
    var cost: Double { models.reduce(0) { $0 + $1.cost } }
    /// Models with tokens and without a price.
    var unpriced: [ActivityPart] { models.filter { $0.total > 0 && ActivityPrices.price($0.name) == nil } }
    var isEmpty: Bool { minutes == 0 && total == 0 && sessions == 0 && messages == 0 }

    /// What each kind of token would have cost.
    var costs: (input: Double, output: Double, read: Double, write: Double) {
        models.reduce((0, 0, 0, 0)) { a, m in
            guard let p = ActivityPrices.price(m.name) else { return a }
            let k = 1_000_000.0
            return (a.0 + Double(m.tokens.input + m.unsplit) * p.input / k, a.1 + Double(m.tokens.output) * p.output / k, a.2 + Double(m.tokens.cacheRead) * p.cacheRead / k, a.3 + Double(m.tokens.cacheWrite) * p.cacheWrite / k)
        }
    }

    /// The longest run of days, and the one that is going on.
    static func runs(_ active: [String], today: String) -> (longest: Run?, now: Run?) {
        var best: Run?, run: Run?, last = Int.min / 2
        for d in active.sorted() {
            let n = ActivityPeriod.number(d) ?? 0
            defer { last = n }
            if let r = run, last + 1 == n { run = Run(days: r.days + 1, from: r.from, to: d) } else { run = Run(days: 1, from: d, to: d) }
            if let r = run, r.days > best?.days ?? 0 { best = r }
        }
        // today may still be to come
        guard let r = run, r.to >= ActivityPeriod.day(today, moved: -1) else { return (best, nil) }
        return (best, r)
    }
}

extension ActivityIndex {
    /// All of it at once, for Activity in the new look: every day with its five minutes, and each month's projects and
    /// accounts. One read, off the main thread; what a stretch of time had is then mostly added up from it (`facts`). Time is
    /// in the five minutes anything happened in, each counted once however many sessions ran in it. The two long tables are
    /// gone through once each, in the order they lie in, and names are only read where they change.
    func history(filter: ActivityFilter?) -> ActivityReading {
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return .nothing }
        guard readLock.withLock({ openReader() }) != nil else { return isSound ? .nothing : .failed }
        var h = ActivityHistory()
        let w = whereClause(filter), ws = whereClause(filter, modelsLike: true)
        query("""
        SELECT day, account, project, SUM(input), SUM(output), SUM(cache_read), SUM(cache_write), SUM(unsplit), SUM(messages + prompts) FROM rollup\(w.sql) GROUP BY day, account, project
        """, w) { s in
            let t = TokenCounts(input: s.int(3), output: s.int(4), cacheRead: s.int(5), cacheWrite: s.int(6)), all = t.total + s.int(7), day = s.text(0), a = s.text(1), m = String(day.prefix(7))
            h.days[day, default: .init()].add(tokens: all, messages: s.int(8), of: a)
            h.months[m, default: .init()].add(t, unsplit: s.int(7))
            h.months[m]!.projects[s.text(2), default: .init()].tokens += all
            h.months[m]!.accounts[a, default: .init()].tokens += all
        }

        // time
        var was = [ContiguousArray<UInt8>](repeating: [], count: 4), now = ["", "", "", ""], begun = false
        var one = DayBlocks(), whole = DayBlocks(), accounts: [String: DayBlocks] = [:], projects = accounts, models = accounts
        func part() {
            whole.add(one)
            accounts[now[1], default: .init()].add(one); projects[now[2], default: .init()].add(one); models[now[3], default: .init()].add(one)
            one = .init()
        }
        func day() {
            let m = String(now[0].prefix(7))
            var d = h.days[now[0]] ?? .init()
            d.blocks = whole; d.minutes = whole.count * 5
            d.by = accounts.mapValues { $0.count * 5 }; d.projects = projects.mapValues { $0.count * 5 }; d.models = models.mapValues { $0.count * 5 }
            h.days[now[0]] = d
            var month = h.months[m] ?? .init()
            for (p, n) in d.projects { month.projects[p, default: .init()].minutes += n }
            for (a, n) in d.by { month.accounts[a, default: .init()].minutes += n }
            h.months[m] = month
            whole = .init(); accounts = [:]; projects = [:]; models = [:]
        }
        query("SELECT day, account, project, model, b FROM buckets\(w.sql) ORDER BY day, account, project, model", w) { s in
            if !begun || !(s.same(3, was[3]) && s.same(2, was[2]) && s.same(1, was[1]) && s.same(0, was[0])) {
                let next = [s.text(0), s.text(1), s.text(2), s.text(3)]
                if begun { part(); if next[0] != now[0] { day() } }
                now = next; was = next.map { ContiguousArray($0.utf8) }; begun = true
            }
            one.insert(s.int(4))
        }
        if begun { part(); day() }

        // sessions
        var names: [String: Int32] = [:], ids: [String: Int32] = [:]
        func place(_ s: String) -> Int32 { if let i = names[s] { return i }; let i = Int32(h.names.count); names[s] = i; h.names.append(s); return i }
        query("SELECT day, account, session, project, messages, tokens FROM session_day\(ws.sql) ORDER BY day, account, session", ws) { s in
            let a = s.text(1), key = a + "/" + s.text(2), id = ids[key] ?? Int32(ids.count)
            ids[key] = id
            h.ran.append(.init(day: s.text(0), id: id, account: place(a), project: place(s.text(3)), messages: Int32(clamping: s.int(4)), tokens: s.int(5)))
        }
        var at = "", inMonth = Set<Int32>(), inProject = Set<Int64>()
        for r in h.ran {
            let m = String(r.day.prefix(7)), a = h.names[Int(r.account)], p = h.names[Int(r.project)]
            if m != at { at = m; inMonth = []; inProject = [] }
            h.days[r.day, default: .init()].add(sessions: 1, of: a)
            if inMonth.insert(r.id).inserted { h.months[m, default: .init()].sessions += 1; h.months[m]!.accounts[a, default: .init()].sessions += 1 }
            if inProject.insert(Int64(r.project) << 32 | Int64(r.id)).inserted { h.months[m]!.projects[p, default: .init()].sessions += 1 }
        }
        guard isSound else { return .failed }
        h.first = h.days.lazy.filter { $0.value.isOn }.map(\.key).min()
        return h.days.isEmpty ? .nothing : .counted(h)
    }

    /// One stretch of time. `f`'s own days are left out of account; the period says which. `h` is the history of the same filter.
    func facts(_ f: ActivityFilter, _ period: ActivityPeriod, of h: ActivityHistory, today: String) -> ActivityFacts {
        var f = f, r = ActivityFacts()
        let span = period.days(today: today)
        f.from = span.from.flatMap(Self.date(ofDay:)); f.to = span.to.flatMap(Self.date(ofDay:))
        let w = whereClause(f), ws = whereClause(f, modelsLike: true)
        var projects: [String: ActivityPart] = [:], accounts = projects, models = projects

        // Counts add up, so one reading does for the whole and for every part.
        query("""
        SELECT account, project, model, SUM(input), SUM(output), SUM(cache_read), SUM(cache_write), SUM(unsplit), SUM(messages), SUM(prompts),
               SUM(lines_added), SUM(lines_removed), SUM(subagents), SUM(tool_calls) FROM rollup\(w.sql) GROUP BY account, project, model
        """, w) { s in
            let t = TokenCounts(input: s.int(3), output: s.int(4), cacheRead: s.int(5), cacheWrite: s.int(6)), rest = s.int(7), said = s.int(8) + s.int(9)
            r.tokens = r.tokens + t; r.unsplit += rest
            r.messages += said; r.prompts += s.int(9)
            r.added += s.int(10); r.removed += s.int(11); r.subagents += s.int(12); r.calls += s.int(13)
            let cost = ActivityPrices.cost(s.text(2), t, unsplit: rest)
            func put(_ d: inout [String: ActivityPart], _ k: String) {
                var p = d[k] ?? ActivityPart(name: k)
                p.tokens = p.tokens + t; p.unsplit += rest; p.messages += said; p.added += s.int(10); p.removed += s.int(11); p.cost += cost
                d[k] = p
            }
            put(&accounts, s.text(0)); put(&projects, s.text(1)); put(&models, s.text(2))
        }

        // Time doesn't: two projects at once are one hour of the person's. Every day has it for itself already.
        let lower = span.from ?? "", upper = span.to ?? "9999"
        let days = h.days.filter { $0.key >= lower && $0.key <= upper }.sorted { $0.key < $1.key }
        var clock = [Int](repeating: 0, count: 168), start = (day: "", at: 0), last = -1_000, best = (day: "", at: 0, blocks: 0), from = 0, on: [String] = []
        for (day, d) in days {
            if d.tokens > 0 || d.messages > 0 { on.append(day) }
            if d.tokens > r.mostTokens?.value ?? 0 { r.mostTokens = .init(day: day, value: d.tokens) }
            guard d.minutes > 0 else { continue }
            r.minutes += d.minutes
            for (p, n) in d.projects { projects[p, default: .init(name: p)].minutes += n }
            for (a, n) in d.by { accounts[a, default: .init(name: a)].minutes += n }
            for (m, n) in d.models { models[m, default: .init(name: m)].minutes += n }
            if d.minutes > r.busiest?.value ?? 0 { r.busiest = .init(day: day, value: d.minutes) }
            let number = ActivityPeriod.number(day) ?? 0, week = ActivityPeriod.weekday(number)
            d.blocks.each { b in
                let t = number * 288 + b
                clock[week * 24 + b / 12] += 5
                if t - last > 4 { start = (day, b); from = t }       // a quarter of an hour between two of them
                last = t
                if t - from + 1 > best.blocks { best = (start.day, start.at, t - from + 1) }
            }
        }
        r.clock = r.minutes > 0 ? clock : []
        if best.blocks > 0 { r.stretch = .init(day: best.day, at: best.at * 5, minutes: best.blocks * 5) }
        r.days = on.count
        r.run = ActivityFacts.runs(on, today: today).longest

        // Nor do sessions: one that ran on three days is one.
        let grain = ActivityBars.grain(ActivityBars.span(period, first: h.first, today: today))
        struct Whole { var messages = 0, account: Int32 = 0 }
        var inBars: [String: [String: Int]] = [:], all: [Int32: Whole] = [:], seen = Set<Int64>(), inBar = Set<Int64>(), keys: [String: (key: String, n: Int64)] = [:], numbers: [String: Int64] = [:]
        for x in h.ran where x.day >= lower && x.day <= upper {
            all[x.id, default: Whole(account: x.account)].messages += Int(x.messages)
            if seen.insert(Int64(x.project) << 32 | Int64(x.id)).inserted { projects[h.names[Int(x.project)], default: .init(name: h.names[Int(x.project)])].sessions += 1 }
            guard grain != .day else { continue }
            let k: (key: String, n: Int64)
            if let had = keys[x.day] { k = had } else {
                let key = ActivityBars.key(x.day, grain), n = numbers[key] ?? Int64(numbers.count)
                numbers[key] = n
                k = (key, n)
                keys[x.day] = k
            }
            if inBar.insert(k.n << 32 | Int64(x.id)).inserted { inBars[k.key, default: [:]][h.names[Int(x.account)], default: 0] += 1 }
        }
        r.sessions = all.count
        r.bars = ActivityBars.make(h, period, today: today, sessions: inBars)
        for s in all.values { accounts[h.names[Int(s.account)], default: .init(name: h.names[Int(s.account)])].sessions += 1 }

        func order(_ d: [String: ActivityPart]) -> [ActivityPart] {
            d.values.filter { $0.minutes > 0 || $0.sessions > 0 || $0.total > 0 || $0.messages > 0 }.sorted { ($0.minutes, $0.total, $0.sessions, $1.name) > ($1.minutes, $1.total, $1.sessions, $0.name) }
        }
        r.projects = order(projects); r.accounts = order(accounts)
        r.models = models.values.filter { $0.total > 0 && !$0.name.isEmpty }.sorted { ($0.total, $1.name) > ($1.total, $0.name) }

        query("SELECT day, SUM(lines_added) AS n FROM rollup\(w.sql) GROUP BY day ORDER BY n DESC, day LIMIT 1", w) { if $0.int(1) > 0 { r.mostLines = .init(day: $0.text(0), value: $0.int(1)) } }
        query("SELECT kind, name, SUM(n) AS c FROM tools\(w.sql) GROUP BY kind, name ORDER BY c DESC, name", w) { s in
            let c = ActivityCount(name: s.text(1), value: s.int(2))
            switch s.text(0) {
            // a server's tools stand under the server
            case "tool": if !c.name.hasPrefix("mcp__") { r.tools.append(c) }
            case "skill": r.skills.append(c)
            case "plugin": r.plugins.append(c)
            case "mcp": r.servers.append(c)
            default: break
            }
        }
        if period == .all, f.projectPath == nil, f.model == nil {
            var cw = Where()
            if let a = f.accountId { cw.sql = " WHERE account=?"; cw.args = [a] }
            let known = Set((r.skills + r.plugins).map(\.name))
            query("SELECT name, SUM(n) AS c FROM counters\(cw.sql) GROUP BY kind, name ORDER BY c DESC, name", cw) { s in
                if s.int(1) > 0, !known.contains(s.text(0)), !s.text(0).hasSuffix("@builtin") { r.counted.append(.init(name: s.text(0), value: s.int(1))) }
            }
        }
        func sessions(_ order: String, _ n: Int) -> [ActivitySession] {
            sessionRows("""
            SELECT d.session, d.account, d.project, s.first_prompt, s.title, d.a, d.e, d.m, d.t, d.models, s.cwd
            FROM (SELECT session, account, MAX(project) AS project, MIN(start) AS a, MAX(end) AS e, SUM(messages) AS m, SUM(tokens) AS t, GROUP_CONCAT(models, '') AS models
                  FROM session_day\(ws.sql) GROUP BY session, account ORDER BY \(order) DESC LIMIT \(n)) d
            LEFT JOIN sessions s ON s.session = d.session AND s.account = d.account
            """, ws)
        }
        r.biggest = sessions("m", 1).first
        r.recent = sessions("e", 40)
        if f.projectPath != nil { r.files = fileEdits(filter: f, limit: 40) }
        return r
    }
}

// MARK: - A few words for other pages

/// Minutes with Claude, for Home.
struct ActivityMinutes: Equatable { var today = 0, week = 0, all = 0 }

extension ActivityIndex {
    func minutes(today: String) -> ActivityMinutes {
        var m = ActivityMinutes()
        let w = Where(sql: "", args: [today, ActivityPeriod.day(today, moved: -6)])
        query("SELECT SUM(n) FILTER (WHERE day=?1), SUM(n) FILTER (WHERE day>=?2 AND day<=?1), SUM(n) FROM (SELECT day, COUNT(DISTINCT b) AS n FROM buckets GROUP BY day)", w) { m = .init(today: $0.int(0) * 5, week: $0.int(1) * 5, all: $0.int(2) * 5) }
        return m
    }
    /// Tokens of every account today and in the last seven days, today with it.
    func lately(today: String) -> [String: (today: Int, week: Int)] {
        var out: [String: (today: Int, week: Int)] = [:]
        let t = "input + output + cache_read + cache_write + unsplit"
        query("SELECT account, SUM(CASE WHEN day=?1 THEN \(t) ELSE 0 END), SUM(\(t)) FROM rollup WHERE day>=?2 AND day<=?1 GROUP BY account", Where(sql: "", args: [today, ActivityPeriod.day(today, moved: -6)])) { out[$0.text(0)] = ($0.int(1), $0.int(2)) }
        return out
    }
}

/// What every account did lately, in a line on the back of its pass.
@MainActor enum ActivityLately {
    private(set) static var words: [String: String] = [:]
    private static var at = Date.distantPast
    /// Read again at most once a minute; `changed` when it says something else now.
    static func look(_ changed: @escaping @MainActor () -> Void) {
        guard Date().timeIntervalSince(at) > 60 else { return }
        at = Date()
        let day = ActivityIndex.dayString(Date())
        DispatchQueue.global(qos: .userInitiated).async {
            let l = ActivityIndex.shared.lately(today: day)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                let new = l.mapValues(say)
                guard new != words else { return }
                words = new
                changed()
            } }
        }
    }
    nonisolated static func say(_ n: (today: Int, week: Int)) -> String {
        n.week == 0 ? "Nothing in the last 7 days" : (n.today > 0 ? Fmt.compact(n.today) + " tokens today, " + Fmt.compact(n.week) : "Nothing today, " + Fmt.compact(n.week) + " tokens") + " in 7 days"
    }
}
