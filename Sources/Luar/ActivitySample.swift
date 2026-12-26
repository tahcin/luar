#if DEBUG
import Foundation
import SQLite3

/// A made-up index on disk for pictures and checks: the prototype's year (YearSample) with everything the real one keeps,
/// so that the page is drawn from the real queries.
@MainActor enum ActivitySample {
    struct Shape { var accounts = 4, first = false, big = false }
    private static var made: [String: ActivityIndex] = [:]

    /// `state`: "first" (nothing yet), "day" (one day, half an hour), "week" (nine days), nil: 21 months, "big": five busy years.
    static func index(_ n: Int, _ state: String? = nil) -> ActivityIndex {
        let k = "\(n)|\(state ?? "")"
        if let i = made[k] { return i }
        let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MOCHI_SAMPLE_DIR"] ?? NSTemporaryDirectory()).appendingPathComponent("luar-sample-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(n)-\(state ?? "year").sqlite")
        try? FileManager.default.removeItem(at: url)
        let i = ActivityIndex(db: url, accounts: { [] })
        i.passForChecks()
        if state != "first" { fill(url, n, state) }
        made[k] = i
        return i
    }
    static func path(_ n: Int, _ state: String? = nil) -> String { index(n, state).dbURL.path }

    private static let models = ["claude-opus-5-6", "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-2"]
    private static let titles = ["Queue uploads while offline", "Fix the flaky berth calendar test", "Export statements as CSV", "Draft the 2.4 release notes", "Retire the old button", "Warm up the new sending domain",
                                 "Move every invoice to the 2027 tax rates", "Send every reminder exactly once, even when two workers wake at the same time", "Photos over 20 MB never sync"]

    private static func fill(_ url: URL, _ n: Int, _ state: String?) {
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else { return }
        defer { sqlite3_close(db) }
        func run(_ s: String) { if sqlite3_exec(db, s, nil, nil, nil) != SQLITE_OK { print("sample:", String(cString: sqlite3_errmsg(db)), s.prefix(90)) } }
        var seed: UInt64 = 41
        func rnd() -> Double { seed = (seed &* 1_664_525 &+ 1_013_904_223) & 0xffff_ffff; return Double(seed) / 4_294_967_296 }
        func pick(_ m: Int) -> Int { Int(rnd() * Double(m)) }
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }

        // day, account, project, minutes
        var work: [(day: String, account: String, project: String, minutes: Int)] = []
        let people = YearSample.ids(n)
        if state == "big" {
            for i in 0..<1826 { let d = ActivityPeriod.day("2026-12-25", moved: -i); for a in people { for _ in 0..<3 { work.append((d, a, "/Users/sample/Code/project-\(1 + pick(40))", 40 + pick(140))) } } }
        } else {
            let h = YearSample.history(n)
            for (d, x) in h.days.sorted(by: { $0.key < $1.key }) {
                if state == "day", d != "2026-12-25" { continue }
                if state == "week", d < "2026-12-17" { continue }
                if state == "autumn", d < "2026-10-07" { continue }
                for (a, m) in x.by.sorted(by: { $0.key < $1.key }) { for (p, part) in YearSample.shares(a) { let v = state == "day" ? 30 : Int(Double(m) * part); if v >= 5, state != "day" || a == people[0] && p == YearSample.shares(a)[0].0 { work.append((d, a, YearSample.root + p, v)) } } }
            }
        }
        run("BEGIN")
        var uid = 0
        for w in work {
            let day = q(w.day), a = q(w.account), p = q(w.project), old = w.day < "2026-06-01"
            // most of it between ten and seven, some at night
            let wd = MonthStory.weekday(w.day) ?? 1, late = w.account == "personal" || rnd() < 0.12
            var b = late ? 238 + pick(24) : 112 + pick(60) + (wd == 3 ? 12 : 0)
            var left = w.minutes / 5, byModel: [String: Int] = [:]
            let sessions = max(1, w.minutes / 70)
            for s in 0..<sessions {
                uid += 1
                let len = s == sessions - 1 ? left : max(1, left / (sessions - s)), model = old ? (rnd() < 0.7 ? models[1] : models[2]) : [models[0], models[0], models[1], models[2], models[3], models[4]][pick(6)], from = b % 288
                guard len > 0 else { continue }
                var last = from
                for i in 0..<len { let at = (from + i + i / 6) % 288; if at < from { break }; last = at; run("INSERT OR IGNORE INTO buckets VALUES(\(day),\(a),\(p),\(q(model)),\(at))") }
                left -= len
                b = last + 2 + pick(14)
                byModel[model, default: 0] += len
                let start = (ActivityIndex.date(ofDay: w.day)?.timeIntervalSince1970 ?? 0) + Double(from) * 300, end = start + Double(last - from + 1) * 300, msgs = len * 9, t = titles[uid % titles.count]
                run("INSERT INTO sessions VALUES('s\(uid)',\(a),\(p),\(p),\(q(t)),\(q(t)),\(start),\(end),0)")
                run("INSERT INTO session_day VALUES(\(day),\(a),'s\(uid)',\(p),',\(model),',\(start),\(end),\(msgs),\(len * 900_000),0)")
                // one in nine goes on the next day
                if uid % 9 == 0, w.day < "2026-12-24" { let next = ActivityPeriod.day(w.day, moved: 1); run("INSERT INTO session_day VALUES(\(q(next)),\(a),'s\(uid)',\(p),',\(model),',\(start + 86_400),\(end + 86_400),4,20000,0)"); run("INSERT INTO rollup(day,account,project,model,src,input,output,messages) VALUES(\(q(next)),\(a),\(p),\(q(model)),0,2000,18000,4) ON CONFLICT DO UPDATE SET input=input+2000, output=output+18000, messages=messages+4") }
            }
            for (model, x) in byModel.sorted(by: { $0.key < $1.key }) {
                let m = q(model), tools = x * 5
                run("INSERT INTO rollup(day,account,project,model,src,input,output,cache_read,cache_write,messages,prompts,lines_added,lines_removed,subagents,tool_calls) VALUES(\(day),\(a),\(p),\(m),0,\(x * 210),\(x * 9_400),\(x * 860_000),\(x * 27_000),\(x * 8),\(x),\(x * 14 + pick(60)),\(x * 4 + pick(20)),\(x / 9),\(tools)) ON CONFLICT DO UPDATE SET input=input+excluded.input, output=output+excluded.output, cache_read=cache_read+excluded.cache_read, cache_write=cache_write+excluded.cache_write, messages=messages+excluded.messages, prompts=prompts+excluded.prompts, lines_added=lines_added+excluded.lines_added, lines_removed=lines_removed+excluded.lines_removed, subagents=subagents+excluded.subagents, tool_calls=tool_calls+excluded.tool_calls")
                func tool(_ kind: String, _ name: String, _ c: Int) { if c > 0 { run("INSERT INTO tools VALUES(\(day),\(a),\(p),\(m),'\(kind)',\(q(name)),\(c)) ON CONFLICT DO UPDATE SET n=n+excluded.n") } }
                for (name, share) in [("Bash", 0.46), ("Read", 0.2), ("Edit", 0.12), ("Grep", 0.07), ("Write", 0.04), ("WebFetch", 0.03), ("Agent", 0.02), ("WebSearch", 0.02), ("Skill", 0.01), ("TodoWrite", 0.01), ("Monitor", 0.005)] { tool("tool", name, Int((Double(tools) * share).rounded())) }
                if uid % 3 == 0 { tool("mcp", "claude_ai_Linear", x / 4); tool("tool", "mcp__claude_ai_Linear", x / 4) }
                if uid % 5 == 0 { tool("mcp", "Claude_Browser", x / 3); tool("tool", "mcp__Claude_Browser", x / 3); tool("skill", "frontend-design", 1); tool("plugin", "frontend-design", 1) }
                if uid % 7 == 0 { tool("skill", "code-review", 2); tool("skill", "release-notes", 1); tool("mcp", "plugin_github_github", x / 6) }
            }
            for f in ["Sources/Queue.swift", "Sources/Berths/Calendar.swift", "Tests/CalendarTests.swift", "README.md", "Sources/App/Main.swift", "Sources/App/Settings.swift", "docs/plan.md", "Sources/Sync/Upload.swift", "Sources/Sync/Retry.swift", "package.json", "Sources/App/Theme.swift"].shuffledBy(uid).prefix(2 + uid % 3) {
                run("INSERT INTO file_edits VALUES(\(day),\(a),\(p),\(q(w.project + "/" + f)),\(1 + pick(5)),\(8 + pick(90)),\(pick(30))) ON CONFLICT DO UPDATE SET edits=edits+excluded.edits, added=added+excluded.added, removed=removed+excluded.removed")
            }
        }
        if state == nil {
            // three days from before the first transcript, as Claude Code's own totals have them
            for (i, d) in ["2025-03-04", "2025-03-05", "2025-03-07"].enumerated() where n > 0 {
                run("INSERT INTO rollup(day,account,project,model,src,unsplit,messages) VALUES('\(d)','work','','claude-3-7-sonnet-20250219',1,\(410_000 + i * 90_000),0)")
                run("INSERT INTO rollup(day,account,project,model,src,messages) VALUES('\(d)','work','','',1,\(120 + i * 30))")
            }
            run("INSERT INTO counters VALUES('work','skill','changelog',14,0),('work','plugin','context7@official',31,0),('work','plugin','mcp@builtin',900,0)")
        }
        run("COMMIT")
    }
}

private extension Array {
    func shuffledBy(_ n: Int) -> [Element] { indices.map { self[($0 * 7 + n) % count] } }
}
#endif
