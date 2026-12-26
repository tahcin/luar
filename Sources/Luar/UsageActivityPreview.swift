#if DEBUG
import AppKit

/// Usage and Activity over a window, off every screen, as the window server composes them, with the prototype's day in them
/// (dev builds).
///
///     MOCHI_LOOK=akari .build/debug/Luar --component-png year <file.png> --show usage|activity [--light] [--size 1440x900] [--back <picture of a window>]
///         [--accounts 1|2|4|7]
///         usage:    [--state fine|asof|updating|old|none|start|week|out|empty] [--look <minute>]
///         activity: [--state first|reading|building|failed] [--month 2026-10] [--day 2026-12-17] [--low projects|accounts] [--only <project or account>]
///                   [--hover <day>|bar:<number>] [--real] (the index of MOCHI_ACTIVITY_DB)
///     … --component-png year <folder> --check     the words, the numbers, and the two pages in a window nobody sees
@MainActor enum YearPreview {
    static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 14, minute: 55))!

    static func run(to path: String, _ args: [String]) {
        guard Look.akari else { print("This shows the new look: run it with MOCHI_LOOK=akari."); exit(2) }
        func value(_ n: String) -> String? { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        MOverlayPaint.forceDraw = false
        Calm.pretend = .full
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let dark = !args.contains("--light")
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if args.contains("--check") { YearChecks.run(); return }
        let wh = (value("--size") ?? "1440x900").split(separator: "x").compactMap { Double($0) }
        let stage = OverlaySheet.Stage(size: NSSize(width: wh[0], height: wh[1]), dark: dark, back: value("--back"))
        let n = Int(value("--accounts") ?? "4") ?? 4
        if value("--show") == "activity" {
            let real = args.contains("--real"), state = value("--state")
            let paper = ActivityPaper(real ? .live(MainPageEnvironment(store: Store(), sessions: nil)) : YearSample.activity(n, state: state))
            if let n = value("--name") { UserDefaults.standard.register(defaults: [You.key: n]) }
            if args.contains("--speed") { ActivityChecks.speed(paper, stage); exit(0) }
            present(paper, ActivityPaper.width, stage) { [weak paper] in paper?.fittingHeight($0) ?? $0 }
            paper.appear()
            stage.wait(0.6)
            if let p = value("--part").flatMap({ n in ActivityPaper.Part.allCases.first { "\($0)" == n } }) { paper.show(p); stage.wait(0.3) }
            if let o = value("--only") { for x in o.split(separator: ",").map(String.init) { if x.contains("/") { paper.scope.projectPath = x } else if x.hasPrefix("claude-") { paper.scope.model = x } else { paper.scope.accountId = x } }; stage.wait(0.5) }
            if let p = value("--period") { paper.go(p == "all" ? .all : p.contains("-") ? .month(MonthRef(p)!) : Int(p)! > 1000 ? .year(Int(p)!) : .last(Int(p)!)); stage.wait(0.5) }
            for _ in 0..<(value("--back").flatMap(Int.init) ?? 0) { paper.turn(-1); stage.wait(0.3) }
            if let m = value("--count").flatMap({ n in ActivityMeasure.allCases.first { "\($0)" == n } }) { paper.count(m); stage.wait(0.3) }
            if let d = value("--day") { paper.open(day: d); stage.wait(0.5) }
            if let y = value("--down").flatMap(Double.init) { paper.scroll.documentView?.scroll(NSPoint(x: 0, y: y)); stage.wait(0.2) }
            if let h = value("--hover") { if h.hasPrefix("bar:") { paper.bars.point(at: Int(h.dropFirst(4)).map { $0 - 1 }) } else { paper.year.point(at: h) } }
            if args.contains("--painting") { stage.wait(0.4); try? paper.painting()?.write(to: URL(fileURLWithPath: path)); exit(0) }
            if args.contains("--whole") { stage.wait(0.4); try? paper.picture().write(to: URL(fileURLWithPath: path)); exit(0) }
        } else {
            let paper = UsagePaper(YearSample.usage(n, state: value("--state")))
            present(paper, UsagePaper.width, stage) { [weak paper] in paper?.fittingHeight($0) ?? $0 }
            if let m = value("--look").flatMap(Double.init) { paper.evening?.look(at: UsageEvening.x(CGFloat(m))) }
        }
        stage.wait(0.6)
        stage.capture(path)
        exit(0)
    }

    @discardableResult
    static func present(_ v: NSView, _ width: CGFloat, _ stage: OverlaySheet.Stage, _ height: @escaping (CGFloat) -> CGFloat) -> MSheet {
        MSheet.present(SheetBox(content: v, height: height), in: stage.window, width: width, name: "Page")
    }
}

/// The prototype's accounts and its made-up year (data.js, sheets.js), number for number.
@MainActor enum YearSample {
    private struct A { let id, name, plan, crest: String; let used, week: Double; let resets: (Int, Int); let day: Int; let early: Int; let state: Character }
    private static let all = [
        A(id: "work", name: "Work", plan: "Max 20x", crest: "whirl", used: 0.38, week: 0.29, resets: (16, 40), day: 28, early: 0, state: "o"),
        A(id: "personal", name: "Personal", plan: "Pro", crest: "plum", used: 0.16, week: 0.1, resets: (18, 10), day: 29, early: 0, state: "x"),
        A(id: "studio", name: "Studio", plan: "Max 5x", crest: "ginkgo", used: 0.77, week: 0.52, resets: (17, 25), day: 27, early: 18, state: "o"),
        A(id: "spare", name: "Spare", plan: "Pro", crest: "moon", used: 1, week: 0.65, resets: (21, 0), day: 31, early: 0, state: "l"),
        A(id: "client", name: "Client", plan: "Max 5x", crest: "pine", used: 0.29, week: 0.36, resets: (18, 45), day: 31, early: 0, state: "o"),
        A(id: "nightly", name: "Nightly jobs", plan: "Pro", crest: "feathers", used: 0.88, week: 0.78, resets: (19, 30), day: 26, early: 42, state: "o"),
        A(id: "research", name: "Research and writing", plan: "Max 20x", crest: "fan", used: 0.07, week: 0.12, resets: (19, 55), day: 28, early: 0, state: "o"),
    ]
    static func at(_ h: Int, _ m: Int = 0, day: Int = 25) -> Date { Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))! }

    static func lines(_ n: Int, state: String?) -> [UsageLine] {
        guard state != "empty" else { return [] }
        let now = YearPreview.now
        return all.prefix(n).map { a in
            var kind = a.state, u: Usage? = Usage(session: Limit(id: "session", label: "5-hour", percent: a.used * 100, resetsAt: at(a.resets.0, a.resets.1)),
                                                  weekly: [Limit(id: "weekly", label: "Weekly", percent: a.week * 100, resetsAt: at(9, 0, day: a.day))], fetchedAt: now.addingTimeInterval(-60))
            var early = a.early
            switch state {
            case "fine": kind = "o"; early = 0; if a.used == 1 { u?.session = Limit(id: "s", label: "5-hour", percent: 40, resetsAt: at(a.resets.0, a.resets.1)) }
            case "asof", "updating": u?.fetchedAt = now.addingTimeInterval(-31 * 60)
            case "old": kind = "u"; u?.fetchedAt = now.addingTimeInterval(-2.2 * 3600); if a.id == "studio" { u?.session = nil }
            case "none": kind = "u"; u = nil
            case "start": kind = "u"; u?.session = Limit(id: "s", label: "5-hour", percent: a.id == "studio" ? 3 : 0, resetsAt: a.id == "studio" ? at(19, 50) : nil)
            case "week": if a.id == "work" { kind = "w"; u?.weekly = [Limit(id: "w", label: "Weekly", percent: 100, resetsAt: at(9, 0, day: 28))] }
            case "out": kind = "l"; u?.session = Limit(id: "s", label: "5-hour", percent: 100, resetsAt: at(a.resets.0, a.resets.1))
            default: break
            }
            let reset = at(a.resets.0, a.resets.1)
            let f: Forecast = kind == "x" ? .loggedOut : kind == "l" ? .out(until: reset) : kind == "w" ? .out(until: at(9, 0, day: 28)) : kind == "u" ? .unknown : early > 0 ? .early(minutes: early, reset: reset) : .lasts(reset: reset)
            return UsageLine.make(id: a.id, name: a.name, plan: a.plan, crest: a.crest, usage: u, forecast: f, login: kind == "x" ? .expired : nil, note: state == "updating" ? .looking : nil, now: now)
        }
    }
    static func usage(_ n: Int, state: String?) -> UsageSource {
        var s = UsageSource(read: { _ in lines(n, state: state) })
        s.activity = {}
        s.now = { YearPreview.now }
        return s
    }

    // MARK: The year

    static let root = "/Users/sample/Code/"
    private static let share: [String: [(String, Double)]] = ["work": [("harbor", 0.62), ("kiln", 0.38)], "studio": [("ledger", 0.7), ("orchard", 0.3)], "personal": [("fieldnotes", 1)], "spare": [("postbox", 1)],
                                                              "client": [("harbor", 1)], "nightly": [("orchard-data-pipeline-and-nightly-imports", 1)], "research": [("fieldnotes", 1)]]
    private static func hash(_ s: String) -> Double {
        var h: UInt32 = 2166136261
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        h ^= h >> 13; h = h &* 1540483477
        return Double(h ^ h >> 15) / 4294967296
    }
    static func ids(_ n: Int) -> [String] { all.prefix(n).map(\.id) }
    static func shares(_ a: String) -> [(String, Double)] { share[a] ?? [] }
    static func history(_ n: Int, _ f: ActivityFilter = .init()) -> ActivityHistory {
        let cal = Calendar.current, ids = Set(all.prefix(n).map(\.id))
        var h = ActivityHistory(), seed: UInt64 = 20261225
        func rnd() -> Double { seed = (seed * 1664525 + 1013904223) & 0xffffffff; return Double(seed) / 4294967296 }
        func js(_ v: Double) -> Int { Int((v + 0.5).rounded(.down)) }
        func put(_ day: String, _ m: Int, _ sessions: Int, _ by: [String: Int]) {
            var d = ActivityHistory.Day(), month = h.months[String(day.prefix(7))] ?? .init()
            for (a, v) in by where v > 0 && ids.contains(a) && f.accountId.map({ $0 == a }) ?? true {
                for (i, (p, part)) in share[a]!.enumerated() where f.projectPath.map({ $0 == root + p }) ?? true {
                    let k = share[a]!.count > 1 ? min(0.9, max(0.1, share[a]![0].1 + (hash(day.prefix(7) + a) - 0.5) * 0.5)) : 1, x = Int(Double(v) * (i == 0 ? k : 1 - k)), c = max(1, Int(Double(sessions) * part * Double(v) / Double(max(1, m))))
                    guard x > 0 else { continue }
                    d.minutes += x; d.by[a, default: 0] += x
                    let t = TokenCounts(input: x * 2_100, output: x * 9_400, cacheRead: x * 1_310_000 / 10, cacheWrite: x * 11_000)
                    d.tokens += t.total
                    month.add(t, unsplit: 0)
                    for (path, key) in [(\ActivityHistory.Month.projects, root + p), (\ActivityHistory.Month.accounts, a)] {
                        month[keyPath: path][key, default: .init()].minutes += x
                        month[keyPath: path][key, default: .init()].sessions += c
                        month[keyPath: path][key, default: .init()].tokens += t.total
                    }
                }
            }
            if d.minutes > 0 { d.sessions = max(1, sessions * d.minutes / max(1, m)); d.messages = d.minutes }
            month.sessions += d.sessions
            h.days[day] = d
            h.months[String(day.prefix(7))] = month
        }
        let end = at(12)
        for i in (0...364).reversed() {
            let d = cal.date(byAdding: .day, value: -i, to: end)!, c = cal.dateComponents([.weekday, .month, .day], from: d), week = c.weekday == 1 || c.weekday == 7
            var v = max(0, (rnd() * 300 + 60) * (week ? 0.35 : 1) * (0.45 - Double(i) / 900 + 0.55 + (c.month == 12 ? 0.35 : 0)) - (rnd() < 0.16 ? 400 : 0))
            if c.month == 8, c.day! < 15 { v = 0 }
            var m = js(v), w = Double(m) * (0.4 + rnd() * 0.2)
            var s = (Double(m) - w) * (0.4 + rnd() * 0.3), p = (Double(m) - w - s) * 0.75, r = max(0, Double(m) - w - s - p), sessions = m > 0 ? 1 + js(Double(m) / 55) : 0
            if i == 0 { m = 474; w = 204; s = 156; p = 66; r = 48; sessions = 9 }
            var by = ["work": js(w), "studio": js(s), "personal": js(p), "spare": js(r)]
            if n > 4 { by["client"] = by["spare"]! / 2; by["spare"]! -= by["client"]!; by["nightly"] = by["client"]! / 2; by["client"]! -= by["nightly"]! }
            put(ActivityIndex.dayString(d), m, sessions, by)
        }
        var d = cal.date(from: DateComponents(year: 2025, month: 3, day: 10, hour: 12))!
        while ActivityIndex.dayString(d) < "2025-12-26" {
            let k = ActivityIndex.dayString(d), c = cal.dateComponents([.weekday, .month], from: d), week = c.weekday == 1 || c.weekday == 7
            let m = js(max(0, (hash(k) * 190 + 20) * (week ? 0.3 : 1) * (0.35 + Double(c.month! - 1) / 14) - (hash(k + "x") < 0.24 ? 300 : 0))), M = Double(m)
            put(k, m, m > 0 ? 1 + js(M / 55) : 0, c.month! < 6 ? ["work": js(M * 0.55), "personal": js(M * 0.45)] : ["work": js(M * 0.45), "studio": js(M * 0.3), "personal": js(M * 0.25)])
            d = cal.date(byAdding: .day, value: 1, to: d)!
        }
        h.first = h.days.filter { $0.value.isOn }.keys.min()
        return h
    }

    static func activity(_ n: Int, state: String? = nil) -> ActivitySource {
        for (p, d) in [("harbor", "p-map"), ("ledger", "p-book"), ("fieldnotes", "p-leaf"), ("kiln", "p-paint"), ("postbox", "p-chat"), ("orchard", "p-cloud")] { ProjectFaces.shared.choose(d, for: root + p) }
        let index = ActivitySample.index(n, ["first", "day", "week", "autumn", "big"].contains(state) ? state : nil)
        var s = ActivitySource(people: { all.prefix(n).map { ActivityPerson(id: $0.id, name: $0.name, crest: $0.crest) } },
                               read: { f in
                                   if state == "reading" { Thread.sleep(forTimeInterval: 30) }
                                   return state == "failed" ? .failed : index.history(filter: f)
                               },
                               facts: { index.facts($0, $1, of: $2, today: $3) },
                               day: { d, f in index.sessions(day: d, filter: f).sorted { $0.start < $1.start }.enumerated().map { ($0.element, $0.offset != 3) } })
        s.now = { YearPreview.now }
        s.building = { state == "building" ? 0.42 : nil }
        return s
    }
}

/// What a picture can't show.
@MainActor enum YearChecks {
    static func run() {
        var n = 0, bad = 0
        func check(_ what: String, _ ok: Bool, _ got: Any = "") { n += 1; if !ok { bad += 1; print("FAILED \(what): \(got)") } }
        let now = YearPreview.now, at = { (h: Int, m: Int) in YearSample.at(h, m) }
        func limit(_ p: Double, _ r: Date?, _ l: String = "5-hour") -> Limit { Limit(id: l, label: l, percent: p, resetsAt: r) }
        func line(_ u: Usage?, _ f: Forecast, _ login: LoginProblem? = nil, _ name: String = "Work", at t: Date? = nil) -> UsageLine {
            UsageLine.make(id: name, name: name, plan: "Pro", crest: "whirl", usage: u, forecast: f, login: login, now: t ?? now)
        }
        let time = { (d: Date) in UsageLine.time(d) }

        // Usage: the words
        let four = YearSample.lines(4, state: nil), news = UsageNews.make(four, now: now)
        check("the news of the day", news.title == "Studio runs out 18 minutes early", news)
        check("and the others", news.lead == "Work lasts until \(time(at(16, 40))). Spare is out of usage. Personal is logged out.", news.lead)
        check("early, in a sentence", four[2].sentence == "Runs out around \(time(at(17, 7))). Resets at \(time(at(17, 25))).", four[2].sentence)
        check("out, with how long", four[3].sentence == "Out of usage. Back at \(time(at(21, 0))), in 6h 5m." && four[3].used == 100, four[3].sentence)
        check("logged out has no numbers", four[1].used == nil && four[1].week == nil && four[1].wants)
        check("nobody needs you when all is fine", UsageNews.make(YearSample.lines(4, state: "fine"), now: now).title == "Everything will last")
        check("all out", UsageNews.make(YearSample.lines(4, state: "out"), now: now).title == "Nothing can run until \(time(at(16, 40)))", UsageNews.make(YearSample.lines(4, state: "out"), now: now))
        let gone = [line(nil, .loggedOut, .expired)]
        check("only a login that expired", UsageNews.make(gone, now: now).title == "Log in to start")
        let old = Usage(session: limit(38, at(16, 40)), weekly: [limit(29, at(9, 0).addingTimeInterval(3 * 86400), "Weekly")], fetchedAt: now.addingTimeInterval(-7900))
        let o = line(old, .unknown)
        check("an old number says how old", o.standing == .old && o.used == 38 && o.sentence.hasPrefix("Read 2 hours ago.") && o.isOld, o)
        check("and the news does too", UsageNews.make([o], now: now) == .init(title: "Last read 2 hours ago", lead: "New numbers come with Claude’s answers, in sessions started from \(AppName.shown)."))
        check("a forecast holds until its reset", line(old, .lasts(reset: at(16, 40))).standing == .lasts && line(old, .lasts(reset: at(14, 40))).standing != .lasts)
        let half = YearSample.lines(4, state: "asof")
        check("half an hour old, the news is the same", UsageNews.make(half, now: now) == news && half.map(\.standing) == four.map(\.standing) && UsageLine.settle(half, now: now).label == "As of \(time(at(14, 24)))", UsageLine.settle(half, now: now).label ?? "")
        check("and while it is asked again", UsageNews.make(YearSample.lines(4, state: "updating"), now: now) == news && UsageLine.settle(YearSample.lines(4, state: "updating"), now: now).label == "Updating")
        let none = line(nil, .unknown)
        check("nothing known, nothing shown", none.used == nil && none.week == nil && none.short == "No reading yet" && UsageNews.make([none], now: now).title == "No reading yet", none)
        var past = old; past.session = limit(38, at(14, 0))
        check("a number from before the reset isn't shown", line(past, .unknown).used == nil, line(past, .unknown))
        let fresh = Usage(session: limit(0, nil), weekly: [], fetchedAt: now)
        check("not begun", line(fresh, .unknown).standing == .full && UsageNews.make([line(fresh, .unknown)], now: now).title == "Everything will last")
        let begun = Usage(session: limit(3, at(19, 50)), weekly: [], fetchedAt: now)
        check("some just begun, some not used", UsageNews.make(YearSample.lines(4, state: "start"), now: now) == .init(title: "Work, Personal and Spare will last", lead: "Nothing is used on Work, Personal and Spare. It is too early to say for Studio."), UsageNews.make(YearSample.lines(4, state: "start"), now: now))
        check("just begun", line(begun, .unknown).standing == .tooSoon && UsageNews.make([line(begun, .unknown)], now: now).title == "The five hours have just begun")
        var week = begun; week.weekly = [limit(100, YearSample.at(9, 0, day: 28), "Weekly")]
        let w = line(week, .out(until: YearSample.at(9, 0, day: 28)))
        check("the week is used up, not the five hours", w.used == 3 && w.week?.hasPrefix("Week 100% used, resets ") == true && w.sentence.hasPrefix("The week is used up. Back on ") && !w.sentence.contains(", in "), w.sentence)
        var opus = begun; opus.weekly = [limit(30, nil, "Weekly"), limit(60, nil, "Weekly · Opus"), limit(10, nil, "Weekly · Sonnet")]
        check("a model's own week, where more of it is used", line(opus, .unknown).week == "Week 30% used" && line(opus, .unknown).weekTip == "This week also 60% for Opus", line(opus, .unknown).week ?? "")
        check("the forecast's reset has passed", line(begun, .out(until: at(14, 50))).standing == .tooSoon)
        check("many names become a number", UsageNews.make((1...6).map { line(begun, .lasts(reset: at(19, 50)), nil, "A\($0)") }, now: now).lead == "6 accounts last until their resets.")

        // The evening
        let e = four.map { $0.evening(now: now) }
        check("where the evening's strands end", e[0].reset == 105 && e[2].fate == .runsOut(132) && e[3].fate == .atLimit && e[1].fate == .loggedOut, e)
        check("whole hours", UsageEvening.hours(5) == [65, 125, 185, 245, 305, 365, 425] && UsageEvening.hours(55) == [55, 115, 175, 235, 295, 355, 415] && UsageEvening.hours(39.5).first == 99.5, UsageEvening.hours(5))
        check("who can run when", UsageMoment.say(e, at: 0, now: now) == "Now, Work and Studio can run" && UsageMoment.say(e, at: 420, now: now).hasSuffix("Work, Studio and Spare can run"), UsageMoment.say(e, at: 420, now: now))
        check("unknown is never said to run", UsageMoment.say([none.evening(now: now)], at: 0, now: now) == "Now, nothing can run")

        // Activity: the words
        let h = YearSample.history(4), dec = MonthRef(2026, 12), today = "2026-12-25", name = { (p: String) in SessionStore.projectName(p).capitalized }
        func tell(_ h: ActivityHistory, _ m: MonthRef, _ t: String = today, _ s: String? = nil) -> MonthStory { MonthStory.tell(h, m, today: t, scope: s, project: name) }
        let d = tell(h, dec)
        check("December", d.title.hasPrefix("December is ") && d.days == 25 && d.line.contains("Mostly "), d)
        check("compared with as much of November", d.line.contains("than by " + MonthStory.date("2026-11-25")), d.line)
        check("a month that is over", tell(h, MonthRef(2026, 11)).title.hasPrefix("November was ") && tell(h, MonthRef(2026, 11)).line.contains("than in October"), tell(h, MonthRef(2026, 11)))
        check("the first month", tell(h, MonthRef(2025, 3)).title == "March was the first month")
        check("a month without anything", tell(h, MonthRef(2025, 1)).title == "Nothing in January" && tell(h, MonthRef(2025, 1)).line.isEmpty)
        check("a month's first days", tell(h, MonthRef(2027, 1), "2027-01-02").title == "Nothing in January yet")
        var one = ActivityHistory(); one.days["2026-12-25"] = .init(minutes: 30, by: ["work": 30], sessions: 1, tokens: 10, messages: 4); one.months["2026-12"] = .init(sessions: 1); one.first = "2026-12-25"
        check("the very first day", tell(one, dec).title == "December is the first month" && tell(one, dec).streak == 1 && !tell(one, dec).line.contains("busiest"), tell(one, dec))
        check("days without times still show", ActivityHistory.Day(sessions: 2, messages: 9).level == 1 && DayWords.line(.init(sessions: 2)) == "2 sessions" && DayWords.line(nil) == "A day off")
        check("months over a new year", MonthRef(2026, 1).moved(-1) == MonthRef(2025, 12) && MonthRef(2026, 12).moved(1) == MonthRef(2027, 1) && MonthRef(2024, 2).length == 29)
        let seven = ActivityLegend(YearSample.activity(7).people())
        check("seven accounts: three by name and the rest", seven.named.count == 3 && seven.rest.count == 4 && seven.stack(.init(minutes: 9, by: ["work": 5, "client": 2, "someone": 2])).map(\.ink) == [0, 3])

        // The pages
        let stage = OverlaySheet.Stage(size: NSSize(width: 1000, height: 700), dark: true)
        let usage = UsagePaper(YearSample.usage(7, state: nil))
        YearPreview.present(usage, UsagePaper.width, stage) { [weak usage] in usage?.fittingHeight($0) ?? $0 }
        stage.wait(0.5)
        func scrolls(_ v: NSView) -> Bool { v.subviews.compactMap { $0 as? NSScrollView }.contains { ($0.documentView?.frame.height ?? 0) > $0.frame.height + 0.5 } }
        check("seven accounts and the evening fit a small window", !scrolls(usage) && usage.rows.count == 7, usage.frame)
        check("Log in where it is logged out, nowhere else", usage.rows.filter { r in r.subviews.contains { $0 is MButton } }.map(\.line.id) == ["personal"])
        check("every row speaks", usage.rows.allSatisfy { ($0.accessibilityLabel() ?? "").contains($0.line.name) })
        MSheet.current?.dismiss()
        stage.wait(0.5)

        var opened: String?
        var src = YearSample.activity(4); src.open = { opened = $0.sessionId }
        ActivityPaper.forget()
        let paper = ActivityPaper(src)
        let sheet = YearPreview.present(paper, ActivityPaper.width, stage) { [weak paper] in paper?.fittingHeight($0) ?? $0 }
        paper.appear()
        stage.wait(0.8)
        check("it opens with all of it", paper.period == .all && paper.story?.title == "You and Claude" && paper.story?.line.hasPrefix("567 days with Claude since ") == true, paper.story as Any)
        check("it has the keyboard", stage.window.firstResponder === paper, String(describing: stage.window.firstResponder))
        func find<T: NSView>(_ t: T.Type, _ v: NSView) -> [T] { (v as? T).map { [$0] } ?? v.subviews.flatMap { find(t, $0) } }
        func key(_ c: Int, _ code: UInt16) {
            let s = String(UnicodeScalar(UInt32(c))!)
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: stage.window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) { stage.window.sendEvent(e) }
        }
        let high = paper.frame.height
        check("the year and its days without scrolling", (paper.scroll.documentView?.frame.height ?? 0) <= paper.scroll.frame.height + 0.5 || stage.root.bounds.height < 760, paper.scroll.documentView?.frame as Any)
        for p in ActivityPaper.Part.allCases {
            paper.show(p); stage.wait(0.3)
            check("\(p.name): the sheet stays as high, one part is there", paper.frame.height == high && (p == .overview || paper.pages[p]?.isHidden == false) && paper.pages.filter { !$0.value.isHidden }.count <= 1, paper.pages.keys)
            for r in find(PartRow.self, paper) where !r.isHiddenOrHasHiddenAncestor && r.superview != nil { if r.barRoom < 40 { check("\(p.name): a bar beside \(r.name)", false, r.barRoom) } }
            for l in find(RowList.self, paper) where !l.isHiddenOrHasHiddenAncestor { check("\(p.name): a list keeps to its column", l.frame.maxX <= (l.superview?.bounds.width ?? 0) + 0.5, l.frame) }
        }
        KeyboardNav.begin()
        if let row = paper.pages[.hours].flatMap({ find(RecordItem.self, $0).last { $0.isFocusable } }) {
            paper.show(.hours); stage.window.makeFirstResponder(row)
            check("what the keyboard goes to comes into sight", paper.scroll.contentView.bounds.contains(row.convert(row.bounds, to: paper.scroll.documentView)), paper.scroll.contentView.bounds)
        } else { check("records can be reached", false) }
        KeyboardNav.end()
        stage.window.makeFirstResponder(paper); paper.show(.overview); stage.wait(0.2)
        paper.go(.month(dec)); stage.wait(0.4)
        check("another stretch", paper.period == .month(dec) && paper.story?.title.hasPrefix("December") == true, paper.period)
        key(NSLeftArrowFunctionKey, 123); stage.wait(0.4)
        check("← goes to November", paper.period == .month(MonthRef(2026, 11)), paper.period)
        check("the sheet stays as high", paper.frame.height == high)
        key(NSRightArrowFunctionKey, 124); stage.wait(0.4)
        check("→ comes back", paper.period == .month(dec))
        key(NSRightArrowFunctionKey, 124); stage.wait(0.2)
        check("and no further", paper.period == .month(dec))
        for _ in 0..<40 { paper.turn(-1); stage.wait(0.05) }
        stage.wait(0.3)
        check("back to where counting began", paper.period == .month(MonthRef(2025, 3)), paper.period)
        check("a picture to keep", (paper.painting()?.count ?? 0) > 100_000, "")
        paper.go(.last(7)); stage.wait(0.4)
        let arrows = find(MIconButton.self, paper).filter { $0.accessibilityText?.hasPrefix("Earlier") == true || $0.accessibilityText?.hasPrefix("Later") == true }
        check("the arrows say where they go, and why not", arrows.count == 2 && arrows[0].toolTip == ActivityPeriod.dates("2026-12-12", "2026-12-18", today: today) + " (←)" && !arrows[1].isEnabled && arrows[1].toolTip == "That is today", arrows.map { $0.toolTip ?? "" })
        paper.go(.last(365)); stage.wait(0.3); paper.turn(-1); stage.wait(0.3)
        check("the last step back", !arrows[0].isEnabled && arrows[0].toolTip?.hasPrefix("Nothing before March 4, 2025") == true, arrows[0].toolTip ?? "")
        paper.go(.all); stage.wait(0.3)
        check("no arrows over all time", arrows.allSatisfy(\.isHidden))
        paper.go(.last(7)); stage.wait(0.3)
        check("and there again", arrows.allSatisfy { !$0.isHidden })
        paper.turn(1); stage.wait(0.2)
        check("nothing comes after today", paper.period == .last(7))
        paper.turn(-1); stage.wait(0.4)
        check("← goes to the seven days before", paper.period == .last(7, back: 1) && paper.bars.shown.bars.count == 7 && paper.bars.shown.bars.last?.key == "2026-12-18", paper.bars.shown.bars.map(\.key))
        paper.turn(1); stage.wait(0.4)
        check("seven days are seven bars", paper.bars.shown.bars.count == 7 && paper.bars.shown.grain == .day, paper.bars.shown.bars.count)
        paper.go(.all); stage.wait(0.4)
        check("many months are months", paper.bars.shown.grain == .month && paper.bars.shown.bars.count == 22, paper.bars.shown.bars.count)
        paper.count(.sessions)
        check("bars of sessions count each once", paper.bars.shown.bars.last?.day.sessions == paper.source.facts(.init(), .month(dec), ActivityChecks.history(ActivitySample.index(4)), today).sessions, paper.bars.shown.bars.last?.day.sessions as Any)
        paper.count(.time)
        paper.open(day: "2026-12-17"); stage.wait(0.4)
        let lines = find(SessionLine.self, paper), ran = ActivitySample.index(4).sessions(day: "2026-12-17", filter: nil).count
        check("a day shows what ran", paper.day == "2026-12-17" && lines.count == ran, "\(lines.count) of \(ran)")
        check("one Claude no longer has can't be opened, and says why", lines.count < 4 || !lines[3].isEnabled && lines[3].toolTip == "Claude no longer has this conversation")
        lines.first?.perform()
        check("a click opens it", opened != nil)
        check("esc closes the day first", sheet.onEscape?() == true && paper.day == nil && MSheet.current === sheet)
        check("and then the sheet", sheet.onEscape?() == false)
        paper.show(.models); paper.show(.projects); stage.wait(0.2)
        let rows = paper.pages[.projects].map { find(PartRow.self, $0) } ?? []
        check("rows of projects and accounts", rows.count >= 10, rows.count)
        rows.first?.perform(); stage.wait(0.6)
        check("one project alone", paper.scope.projectPath == YearSample.root + "harbor" && paper.story?.title == "harbor" && paper.part == .projects && paper.pages[.projects]?.left.first?.head.title == "Files", paper.story as Any)
        paper.scope.accountId = "work"; stage.wait(0.5)
        check("and one account in it", paper.story?.title == "Work, harbor" && paper.facts?.accounts.map(\.name) == ["work"], paper.story as Any)
        paper.year.point(at: "2026-12-17"); stage.wait(0.1)
        check("a square says its day", find(DayTip.self, stage.root).count == 1)
        paper.year.point(at: nil)
        check("and stops", find(DayTip.self, stage.root).isEmpty)
        check("each bar is a button for VoiceOver", (paper.bars.accessibilityChildren()?.count ?? 0) == paper.bars.shown.bars.count)
        for r in find(PartRow.self, paper) + [] { if (r.accessibilityLabel() ?? "").isEmpty { check("every row speaks", false, r) } }
        stage.wait(0.8)
        func moving(_ l: CALayer) -> Int { (l.animationKeys()?.count ?? 0) + (l.sublayers ?? []).reduce(0) { $0 + moving($1) } }
        check("nothing moves at rest", moving(paper.layer ?? stage.root.layer!) == 0)

        ActivityChecks.run(check)

        if ProcessInfo.processInfo.environment["MOCHI_ACTIVITY_DB"] != nil {
            let t = Date(), r = ActivityIndex.shared.history(filter: nil), ms = Date().timeIntervalSince(t) * 1000
            if case .counted(let h) = r { print(String(format: "index: %d days, %d months, read in %.0f ms", h.days.count, h.months.count, ms)) } else { print("index: \(r)") }
        }
        print(bad == 0 ? "usage and activity: all \(n) checks passed" : "usage and activity: \(bad) of \(n) failed")
        exit(bad == 0 ? 0 : 1)
    }
}
#endif
