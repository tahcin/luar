#if DEBUG
import AppKit

/// The numbers of Activity against the old page's own queries, on the same index, for every stretch and filter; and the words
/// where a picture can't show them.
@MainActor enum ActivityChecks {
    typealias Check = (_ what: String, _ ok: Bool, _ got: Any) -> Void

    static func history(_ i: ActivityIndex) -> ActivityHistory { if case .counted(let h) = i.history(filter: nil) { return h }; return .init() }

    static func run(_ check: Check) {
        words(check)
        let today = "2026-12-25"
        numbers(ActivitySample.index(4), "made up", [.init(), .init(accountId: "work"), .init(projectPath: YearSample.root + "harbor"), .init(model: "claude-opus-5-6"), .init(accountId: "studio", projectPath: YearSample.root + "ledger", model: "claude-opus-5-5")], today: today, check)
        numbers(ActivitySample.index(7), "seven accounts", [.init(), .init(accountId: "client")], today: today, check)
        numbers(ActivitySample.index(1, "day"), "one day", [.init()], today: today, check)
        if ProcessInfo.processInfo.environment["MOCHI_ACTIVITY_DB"] != nil {
            // the index of this Mac, as a copy: its names stay out of what is printed
            let i = ActivityIndex.shared, o = i.options()
            numbers(i, "real", [.init()] + o.accounts.map { .init(accountId: $0) } + o.projects.prefix(5).map { .init(projectPath: $0) } + o.models.map { .init(model: $0) }, today: ActivityIndex.dayString(Date()), check)
        }
    }

    /// How long things take: in a window off screen, so without the window server.
    static func speed(_ paper: ActivityPaper, _ stage: OverlaySheet.Stage) {
        func ms(_ what: String, _ body: () -> Void) { let t = CACurrentMediaTime(); body(); print(String(format: "%6.1f ms  %@", (CACurrentMediaTime() - t) * 1000, what)) }
        let f = ActivityFilter(), today = ActivityIndex.dayString(paper.source.now())
        var h: ActivityHistory?
        for i in 1...2 {
            ms("off the main thread, the days (\(i))") { if case .counted(let x) = paper.source.read(f) { h = x } }
            for p in [ActivityPeriod.all, .year(2026), .month(MonthRef(2026, 12)), .last(7)] { ms("off the main thread, \(p) (\(i))") { _ = paper.source.facts(f, p, h ?? .init(), today) } }
        }
        let busy = Busy()
        let t = CACurrentMediaTime()
        YearPreview.present(paper, ActivityPaper.width, stage) { [weak paper] in paper?.fittingHeight($0) ?? $0 }
        paper.appear()
        while paper.facts == nil { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001)) }
        stage.root.displayIfNeeded()
        print(String(format: "%6.1f ms  opened for the first time, everything there; longest turn of the main thread %.1f ms", (CACurrentMediaTime() - t) * 1000, busy.longest * 1000))
        for p in [ActivityPeriod.month(MonthRef(2026, 12)), .month(MonthRef(2026, 11)), .last(30), .year(2026), .all, .month(MonthRef(2026, 12))] {
            stage.wait(0.4)
            busy.longest = 0
            let t = CACurrentMediaTime()
            paper.go(p)
            while paper.built != p { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.001)) }
            print(String(format: "%6.1f ms  to \(p), longest turn %.1f ms", (CACurrentMediaTime() - t) * 1000, max(busy.longest, 0) * 1000))
        }
        stage.wait(0.4)
        for p in ActivityPaper.Part.allCases.dropFirst() { ms("to \(p)") { paper.show(p); stage.root.layoutSubtreeIfNeeded(); stage.root.displayIfNeeded() } }
        paper.show(.overview)
        for m in [ActivityMeasure.tokens, .time] { ms("to \(m)") { paper.count(m); stage.root.layoutSubtreeIfNeeded(); stage.root.displayIfNeeded() } }
        if let d = h?.days.keys.max() { ms("a day") { paper.open(day: d); stage.root.layoutSubtreeIfNeeded(); stage.root.displayIfNeeded() } }
    }
    /// The longest time the main thread was away.
    private final class Busy {
        var longest: CFTimeInterval = 0
        private var since: CFTimeInterval = 0
        init() {
            let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 0) { [weak self] _, a in
                guard let self else { return }
                let now = CACurrentMediaTime()
                if a == .beforeWaiting { if self.since > 0 { self.longest = max(self.longest, now - self.since) }; self.since = 0 } else if self.since == 0 { self.since = now }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        }
    }

    /// `summary` is what the old page showed.
    private static func numbers(_ index: ActivityIndex, _ name: String, _ filters: [ActivityFilter], today: String, _ check: Check) {
        var n = 0
        for (k, f) in filters.enumerated() {
            guard case .counted(let h) = index.history(filter: f) else { check("\(name) \(k): counted", false, ""); continue }
            let month = MonthRef(today)!
            for p in [ActivityPeriod.all, .year(month.year), .year(month.year - 1), .month(month), .month(month.moved(-1))] + ActivityPeriod.lasts.map({ .last($0) }) + ActivityPeriod.lasts.map({ .last($0, back: 1) }) + [.last(7, back: 3)] {
                let x = index.facts(f, p, of: h, today: today), d = p.days(today: today)
                var g = f
                g.from = d.from.flatMap(ActivityIndex.date(ofDay:)); g.to = d.to.flatMap(ActivityIndex.date(ofDay:))
                let old = index.summary(filter: g)
                func same<T: Equatable>(_ what: String, _ a: T, _ b: T) { n += 1; if a != b { check("\(name), filter \(k), \(p): \(what)", false, "\(a) and the old page \(b)") } }
                same("tokens", x.tokens, old.tokens); same("tokens not told apart", x.unsplit, old.unsplit)
                same("sessions", x.sessions, old.sessions); same("messages", x.messages, old.messages); same("prompts", x.prompts, old.prompts)
                same("minutes", x.minutes, old.activeMinutes); same("days", x.days, old.activeDays); same("the longest run", x.run?.days ?? 0, old.longestStreak)
                same("lines added", x.added, old.linesAdded); same("lines removed", x.removed, old.linesRemoved)
                same("subagents", x.subagents, old.subagents); same("tool calls", x.calls, old.toolCalls)
                same("tokens by account", Dictionary(uniqueKeysWithValues: x.accounts.map { ($0.name, [$0.total, $0.sessions]) }), Dictionary(uniqueKeysWithValues: old.byAccount.filter { $0.value > 0 || $0.sub > 0 || x.accounts.map(\.name).contains($0.name) }.map { ($0.name, [$0.value, $0.sub]) }))
                for q in old.byProject { let mine = x.projects.first { $0.name == q.name }; same("a project", [mine?.total ?? 0, mine?.sessions ?? 0], [q.value, q.sub]) }
                same("models", x.models.map { [$0.total, $0.tokens.output] }, old.byModel.filter { !$0.model.isEmpty }.map { [$0.tokens.total + $0.unsplit, $0.tokens.output] })
                same("cost", (x.cost * 100).rounded(), (old.costEstimate * 100).rounded())
                same("what the four kinds cost together", ((x.costs.input + x.costs.output + x.costs.read + x.costs.write) * 100).rounded(), (x.cost * 100).rounded())
                same("tools", x.tools.map(\.value), old.tools.filter { !$0.name.hasPrefix("mcp__") }.map(\.value))
                same("skills", x.skills.map(\.value), old.skills.map(\.value)); same("plugins", x.plugins.map(\.value), old.plugins.map(\.value)); same("servers", x.servers.map(\.value), old.mcpServers.map(\.value))
                // and with itself
                same("the clock has all the time", x.clock.reduce(0, +), x.minutes)
                let inside = h.days.filter { p.holds($0.key, today: today) }
                same("the days have all the time", inside.reduce(0) { $0 + $1.value.minutes }, x.minutes)
                same("and all the tokens", inside.reduce(0) { $0 + $1.value.tokens }, x.total)
                same("and so have the bars", x.bars.bars.reduce(0) { $0 + $1.day.minutes }, x.minutes)
                if case .month(let m) = p { same("the month's sessions", h.months[m.key]?.sessions ?? 0, x.sessions) }
                if let r = x.busiest { same("the busiest day", r.value, inside.map(\.value.minutes).max() ?? 0) }
                if f.projectPath != nil { same("files", x.files.prefix(15).map { [$0.edits, $0.added, $0.removed] }, index.fileEdits(filter: g).map { [$0.edits, $0.added, $0.removed] }) }
            }
        }
        check("\(name): compared \(n) numbers", n > 0, "")
        print("activity, \(name): \(n) numbers compared with the old page's")
    }

    private static func words(_ check: Check) {
        func same(_ what: String, _ a: String, _ b: String) { check(what, a == b, a) }
        same("the greeting", ActivityStory.tell(.init(), .init(), .all, today: "2026-12-25", who: "Mira", project: { $0 }).title, "Mira and Claude")
        same("a first day", ActivityStory.tell(.init(), .init(), .all, today: "2026-12-25", project: { $0 }).line, "It begins today.")
        same("billions", ActivityHead.big(38_558_002_000), "38.6 billion"); same("a round one", ActivityHead.big(2_000_000), "2 million"); same("few", ActivityHead.big(41_000), ActivityFmt.int(41_000))
        same("never all of it when something is left", ActivityHead.share(999, 1000), "99 in 100"); same("nor none", ActivityHead.share(1, 10_000), "1 in 100"); same("all", ActivityHead.share(5, 5), "all")
        same("money", [0.001, 0.42, 14.6, 1_234, 14_930].map(ActivityHead.money).joined(separator: " "), "under a cent $0.42 $15 $1,230 $14,900")
        same("servers", ["claude_ai_Claude_Docs", "plugin_vercel_vercel", "plugin_a_b", "linear"].map(ActivityName.server).joined(separator: ", "), "Claude Docs, vercel, a b, linear")
        check("a price for a version, not for a family", ActivityPrices.price("claude-opus-5-5[1m]") == ActivityPrices.price("claude-opus-5-5") && ActivityPrices.price("claude-opus-9-1") == nil && ActivityPrices.price("claude-sonnet-4-5-20250929")?.input == 3 && ActivityPrices.price("us.anthropic.claude-haiku-4-5-20251001") != nil, "")
        check("what a million of each costs", ActivityPrices.cost("claude-opus-5-6", .init(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000, cacheWrite: 1_000_000)) == 4 + 20 + 0.2 + 5, "")
        check("a day's number and back", ["1970-01-01", "2024-02-29", "2026-12-31", "2027-01-01"].allSatisfy { ActivityPeriod.number($0).map(ActivityPeriod.string) == $0 } && ActivityPeriod.day("2026-12-31", moved: 1) == "2027-01-01" && MonthStory.weekday("2026-12-25") == 5, MonthStory.weekday("2026-12-25") as Any)
        let en = Locale.current.identifier.hasPrefix("en_US")
        if en { same("dates", [("2026-12-13", "2026-12-19"), ("2026-11-26", "2026-12-02"), ("2025-12-28", "2026-01-03"), ("2025-12-13", "2025-12-19")].map { ActivityPeriod.dates($0.0, $0.1, today: "2026-12-26") }.joined(separator: "; "), "Dec 13 to 19; Nov 26 to Dec 2; Dec 28, 2025 to Jan 3; Dec 13 to 19, 2025") }
        let week = ActivityPeriod.last(7, back: 1).days(today: "2026-12-26"), now = ActivityPeriod.last(7).days(today: "2026-12-26")
        check("seven days, and the seven before them", now.from == "2026-12-20" && now.to == nil && week.from == "2026-12-13" && week.to == "2026-12-19", week)
        // The first year's squares, and the day they turn into calendar years: every day once, none missing.
        for first in ["2026-10-07", "2026-01-01", "2027-03-31", "2028-02-29", "2026-12-31"] {
            let end = MonthRef(first)!.moved(12).day(1), days = [first: ActivityHistory.Day(minutes: 30, by: ["a": 30], sessions: 1)]
            func grid(_ today: String, _ year: Int) -> YearGrid { let g = YearGrid(frame: NSRect(x: 0, y: 0, width: 880, height: 160)); g.show(days, year: year, month: 0, open: nil, first: first, today: today); return g }
            func whole(_ g: YearGrid) -> Bool {
                let n = g.squares.compactMap { ActivityPeriod.number($0.day) }, places = Set(g.squares.map { $0.col * 7 + $0.row })
                return n.count >= 365 && zip(n, n.dropFirst()).allSatisfy { $1 == $0 + 1 } && places.count == n.count && zip(g.squares, g.squares.dropFirst()).allSatisfy { $1.col * 7 + $1.row == $0.col * 7 + $0.row + 1 }
            }
            let last = ActivityPeriod.day(end, moved: -1), y = Int(first.prefix(4))!, now = Int(end.prefix(4))!
            let before = grid(last, Int(last.prefix(4))!), after = (y...now).map { grid(end, $0) }
            check("from \(first): a first year to its last day", before.isFirstYear && whole(before) && before.squares.first?.day == MonthRef(first)!.day(1) && before.squares.last?.day == last, before.squares.last?.day ?? "")
            let all = after.flatMap { $0.squares.map(\.day) }
            check("from \(first): then calendar years, no day lost or twice", after.allSatisfy { !$0.isFirstYear && whole($0) } && Set(all).count == all.count && Set(before.squares.map(\.day)).subtracting(all).isEmpty && all.contains(end), all.count)
        }
        let half = ActivityClock.half([Int](repeating: 0, count: 22) + [10, 10])
        check("half of a night", half?.from == 22 && half?.hours == 1, half as Any)
        let round = ActivityClock.half([10] + [Int](repeating: 0, count: 22) + [10, ])
        check("round midnight", round?.hours == 1, round as Any)
        let runs = ActivityFacts.runs(["2026-12-20", "2026-12-21", "2026-12-22", "2026-12-24"], today: "2026-12-25")
        check("runs", runs.longest == .init(days: 3, from: "2026-12-20", to: "2026-12-22") && runs.now?.days == 1, runs)
        check("round numbers over the bars", [1, 3, 5, 11, 95, 130].map { DayBars.above($0, of: 1) } == [2, 4, 6, 20, 100, 200], [1, 3, 5, 11, 95, 130].map { DayBars.above($0, of: 1) })
    }
}

/// Activity in the app's window: another month, a day, longer lists, other weekdays. With MOCHI_ACTIVITY_DB, or there is nothing
/// to see.
@MainActor enum ActivityFilms {
    static let all = [Film.Scene("activity", "Activity: months, a day, its parts and the clock", stage: .app) { f in
        f.wc.presentSheet("activity"); f.wait(1.2)
        guard let paper = f.wc.currentPage.flatMap({ $0 as? ActivitySheet })?.paper, paper.facts != nil else { return f.fault("no Activity, or nothing in it") }
        func find<T: NSView>(_ t: T.Type) -> [T] { func go(_ v: NSView) -> [T] { (v as? T).map { [$0] } ?? v.subviews.flatMap(go) }; return go(paper) }
        f.look(at: paper)
        f.take("all time to this month", for: 0.4) { paper.go(.month(MonthRef(ActivityIndex.dayString(Date()))!)) }
        f.settle()
        f.take("the month before", for: 0.4) { paper.turn(-1) }
        f.settle()
        f.take("counted in tokens", for: 0.4) { paper.count(.tokens) }
        f.settle(); paper.count(.time); paper.go(.all); f.settle(); f.wait(0.3)
        if let d = paper.facts?.busiest?.day {
            f.take("a day", for: 0.4) { paper.open(day: d) }
            f.settle()
            f.take("and back", for: 0.4) { paper.go(paper.period) }
            f.settle()
        }
        for p in [ActivityPaper.Part.projects, .models, .tools, .hours] { f.take("to \(p.name)", for: 0.4) { paper.show(p) }; f.settle() }
        if let week = find(WeekBars.self).first {
            f.take("Saturday", for: 0.4) { week.point(at: 6) }
            f.take("Sunday, before it is there", for: 0.4, at: [(0.08, { week.point(at: 0) })]) { week.point(at: 3) }
            week.point(at: nil); f.settle()
        }
        f.take("two parts further before it is there", for: 0.45, at: [(0.06, { paper.show(.models) })]) { paper.show(.overview) }
        f.settle()
        MSheet.current?.dismiss()
    }]
}
#endif
