// Compiled out of the shipped build, like the other self-tests (TerminalSelfTest.swift).
#if !LUAR_LEAN
import Darwin
import Foundation

/// Headless checks for what the new screens know (StepWords, SessionFeed, SessionFace, Forecast, ProjectOrder,
/// ProjectFaces, RunLog, ServerWatch):
///
///     .build/debug/Luar --term-selftest spine
///
/// Everything is made up: transcripts are written here, into a throwaway folder under $TMPDIR, and settings go to a
/// throwaway domain; the one server is this test's own `nc`. No session, account, process or file of the person's is
/// looked at (only `spine-measure` does, on request, and it prints nothing but numbers).
enum DataSpineSelfTest {
    nonisolated(unsafe) private static var failed = 0
    nonisolated(unsafe) private static var passed = 0
    private static let fm = FileManager.default

    fileprivate static func check(_ name: String, _ ok: Bool, _ info: Any? = nil) {
        if ok { passed += 1 } else { failed += 1 }
        print("{\"check\":\"\(name)\",\"ok\":\(ok)" + (ok || info == nil ? "" : ",\"got\":\"\(String(describing: info!).replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\n", with: " | "))\"") + "}")
    }
    fileprivate static func same<T: Equatable>(_ name: String, _ got: T, _ want: T) { check(name, got == want, got) }

    @MainActor
    static func run() -> Bool {
        let dir = NSTemporaryDirectory() + "luar-spine-\(getpid())"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: dir) }
        commands()
        steps()
        feed()
        tail(dir)
        follower(dir)
        asked()
        faces()
        forecast()
        start()
        limits(dir)
        order()
        held()
        stays()
        choices()
        runLog(dir)
        servers()
        endings(dir)
        whole(dir)
        realServer()
        idle(dir)
        print("{\"passed\":\(passed),\"failed\":\(failed)}")
        return failed == 0
    }

    // MARK: Made-up transcripts

    fileprivate static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    fileprivate static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()

    fileprivate struct Script {
        var lines: [[String: Any]] = []
        var at: Date
        var side = false
        init(_ at: Date = t0, side: Bool = false) { self.at = at; self.side = side }

        mutating func row(_ type: String, _ content: Any, _ more: [String: Any] = [:], after s: Double = 1) {
            at.addTimeInterval(s)
            var o: [String: Any] = ["type": type, "timestamp": iso.string(from: at), "isSidechain": side, "message": ["role": type, "content": content]]
            if type == "assistant" { o["message"] = ["role": type, "model": "claude-x", "content": content, "stop_reason": more["stop_reason"] ?? NSNull()] }
            for (k, v) in more where k != "stop_reason" { o[k] = v }
            lines.append(o)
        }
        mutating func you(_ s: String) { row("user", s) }
        mutating func says(_ s: String, end: Bool = true) { row("assistant", [["type": "text", "text": s]], ["stop_reason": end ? "end_turn" : NSNull() as Any]) }
        mutating func call(_ id: String, _ name: String, _ input: [String: Any], after s: Double = 1) { row("assistant", [["type": "tool_use", "id": id, "name": name, "input": input]], ["stop_reason": "tool_use"], after: s) }
        mutating func result(_ id: String, _ text: String = "ok", error: Bool = false, _ r: [String: Any]? = nil, after s: Double = 1) {
            var c: [String: Any] = ["type": "tool_result", "tool_use_id": id, "content": text]
            if error { c["is_error"] = true }
            row("user", [c], r.map { ["toolUseResult": $0] } ?? [:], after: s)
        }
        mutating func note(_ task: String, _ status: String, _ summary: String, queued: Bool = true, after s: Double = 1) {
            let text = "<task-notification>\n<task-id>\(task)</task-id>\n<status>\(status)</status>\n<summary>\(summary)</summary>\n</task-notification>"
            at.addTimeInterval(s)
            if queued { lines.append(["type": "queue-operation", "operation": "enqueue", "timestamp": iso.string(from: at), "content": text]) } else { row("user", text, after: 0) }
        }
        mutating func fails(_ error: String, _ text: String, _ more: [String: Any] = [:]) {
            row("assistant", [["type": "text", "text": text]], ["isApiErrorMessage": true, "error": error].merging(more) { $1 })
        }
        static func data(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])) ?? Data() }
        var data: Data { lines.reduce(into: Data()) { $0.append(Self.data($1)); $0.append(0x0A) } }
        func parsed(fromStart: Bool = true) -> FeedParser {
            var p = FeedParser(sidechain: side, fromStart: fromStart)
            for l in lines { p.line(Self.data(l)) }
            return p
        }
        var reading: FeedReading { parsed().reading }
    }

    // MARK: Words

    private static func commands() {
        func kind(_ c: String) -> CommandWords.Kind { CommandWords.read(c).kind }
        let want: [(String, CommandWords.Kind)] = [
            ("npm run dev", .server), ("cd web && PORT=3000 npm run dev -- --host", .server), ("npx vite", .server), ("npx vite build", .build), ("python3 -m http.server 8000", .server),
            ("npm run storybook", .server), ("docker compose up", .server), ("npm test -- uploads", .test), ("npm test -- --watch", .watch), ("npm run test:e2e -- --grep \"berth calendar\"", .test),
            ("timeout 60 npx vitest run", .test), ("swift test 2>&1 | tail -5", .test), ("xcodebuild -scheme Fieldnotes build", .build), ("xcodebuild -scheme Fieldnotes test", .test), ("./scripts/test.sh", .test),
            ("./build.sh --stage-only out", .build), ("cargo build --release", .build), ("pnpm install", .install), ("yarn", .install), ("git -C repo commit -m 'fix: npm run dev'", .commit),
            ("git add -A && git commit -m x && git push", .commit), ("git push origin main", .push), ("gh pr create --fill", .pullRequest), ("gh pr view 3", .other), ("git log --oneline", .git),
            ("rg \"send\\(\" src --files-with-matches", .search), ("ls -la && cat README.md", .look), ("echo 'npm test'", .look), ("dig TXT mail.example.com", .other), ("", .other), ("npm run worker", .other),
        ]
        for (c, k) in want { same("command: \(c.prefix(40).replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "\\", with: ""))", kind(c), k) }
        same("command: quotes keep separators together", CommandWords.parts("a 'b && c' \"d;e\" && f").count, 2)
        same("command: name", CommandWords.read("npm run storybook").name, "Storybook")
        check("command: looking around is not notable", !CommandWords.read("cat a | head").kind.notable && CommandWords.read("npm test").kind.notable)
        same("tests: vitest", TestCount.read("Test files  4 passed (4)\n     Tests  38 passed (38)\n  Duration  2.91s"), TestCount(passed: 38, failed: nil))
        same("tests: xctest", TestCount.read("Executed 12 tests, with 2 failures (0 unexpected) in 0.1 seconds"), TestCount(passed: 10, failed: 2))
        same("tests: cargo", TestCount.read("test result: FAILED. 1,204 passed; 3 failed; 0 ignored"), TestCount(passed: 1204, failed: 3))
        same("tests: mocha", TestCount.read("  7 passing (20ms)\n  1 failing"), TestCount(passed: nil, failed: 1))
        same("tests: no summary, no guess", TestCount.read("all good"), nil)
    }

    private static func steps() {
        func words(_ n: String, _ i: [String: Any]) -> StepWords? { StepWords.read(n, i) }
        let read = words("Read", ["file_path": "/a/src/queue.ts"])
        check("step: read", read?.doing == "Reading queue.ts" && read?.done == "Read queue.ts" && read?.wants == "Wants to read queue.ts", read as Any)
        let run = words("Bash", ["command": "npm run test:e2e", "description": "Run the browser tests"])
        check("step: its own description", run?.doing == "Running the browser tests" && run?.done == "Ran the browser tests" && run?.wants == "Wants to run the browser tests", run as Any)
        same("step: a verb that isn't known falls back", words("Bash", ["command": "npm test", "description": "Browser tests please"])?.doing, "Running tests")
        same("step: write", words("Write", ["file_path": "/a/backoff.ts"])?.doing, "Writing backoff.ts")
        same("step: web page", words("WebFetch", ["url": "https://docs.example.com/a?b=c"])?.done, "Read docs.example.com")
        same("step: a tool of a server", words("mcp__Claude_Browser__read_page", [:])?.doing, "Using Claude Browser")
        same("step: question", words("AskUserQuestion", ["questions": [["question": "Keep iOS 17?"]]])?.wants, "Keep iOS 17?")
        check("step: bookkeeping is no step", words("TodoWrite", [:]) == nil && words("ToolSearch", [:]) == nil)
        same("step: one clean line", StepWords.clip("  a\u{1B}[31m\nb\u{202E}c   d ", 40), "a[31m bc d")
        same("step: clipped", StepWords.clip("abcdef", 3), "abc…")
        let forms = ["Commit the change", "Verify it", "Copy files", "Stop the server", "Find callers", "Compare totals"].map { Verb.turn($0).map { "\($0.doing)/\($0.done)" } ?? "-" }
        same("step: verb forms", forms, ["Committing the change/Committed the change", "Verifying it/Verified it", "Copying files/Copied files", "Stopping the server/Stopped the server", "Finding callers/Found callers", "Comparing totals/Compared totals"])
    }

    // MARK: Feed

    private static func feed() {
        var s = Script()
        s.you("Queue uploads")
        same("feed: before the first call", s.reading.doing, nil)
        s.call("a", "Read", ["file_path": "/p/queue.ts"])
        same("feed: reading", s.reading.doing, "Reading queue.ts")
        s.call("b", "Read", ["file_path": "/p/send.ts"], after: 0.2)
        same("feed: several at once", s.reading.doing, "Reading 2 files")
        check("feed: two open calls are nobody's question", s.reading.asked == nil)
        s.result("a"); s.result("b")
        s.call("c", "Edit", ["file_path": "/p/queue.ts"]); s.result("c")
        s.call("d", "Write", ["file_path": "/p/backoff.ts"]); s.result("d")
        s.call("t1", "Bash", ["command": "npm test"]); s.result("t1", "Tests  38 passed (38)")
        let beats = s.reading.beats
        s.call("t2", "Bash", ["command": "npm test"])
        same("feed: remembers how many tests", s.reading.doing, "Running 38 tests")
        same("feed: every call is a beat", s.reading.beats, beats + 1)
        s.result("t2", "Tests  38 passed (38)")
        check("feed: goes on", s.reading.ended == nil)
        s.says("Uploads now **wait** on the device. More below.")
        same("feed: summary", s.reading.ended, .finished("Edited 2 files, all tests pass"))
        same("feed: steps", s.parsed().steps.map(\.line), ["Read queue.ts", "Read send.ts", "Edited queue.ts", "Wrote backoff.ts", "Ran the tests", "Ran the tests"])
        same("feed: a step's note", s.parsed().steps.last?.note, "38 passed")
        same("feed: without the turn's start no count", s.parsedLate().reading.ended, .finished("Uploads now wait on the device"))

        var e = s
        e.you("And the tray"); e.call("x", "Edit", ["file_path": "/p/tray.ts"]); e.result("x")
        e.says("Done.")
        same("feed: tests before an edit don't count for it", e.reading.ended, .finished("Edited 1 file"))
        e.you("Test it"); e.call("y", "Edit", ["file_path": "/p/tray.ts"]); e.result("y")
        e.call("z", "Bash", ["command": "npm test | tail -3"]); e.result("z", "Tests  2 failed | 36 passed (38)")
        e.says("Two fail.")
        same("feed: a hidden failure is seen", e.reading.ended, .finished("Edited 1 file, 2 tests fail"))
        same("feed: a pipe without a summary says nothing", FeedParser.judge("npm test | tail", failed: false, output: "ok")?.ok, nil)

        var q = Script()
        q.you("x"); q.call("p", "Bash", ["command": "npm run test:e2e", "description": "Run the browser tests"])
        same("feed: the call being asked about", q.reading.asked?.command, "npm run test:e2e")
        var refused = q
        refused.result("p", "The user doesn't want to proceed with this tool use.", error: true)
        same("feed: refused", refused.parsed().steps.last?.state, .refused)
        refused.row("user", [["type": "text", "text": "[Request interrupted by user for tool use]"]])
        same("feed: interrupted", refused.reading.ended, .interrupted)
        var compacted = refused
        compacted.row("system", "", ["subtype": "compact_boundary", "compactMetadata": ["trigger": "manual"]])
        same("feed: compacted", compacted.reading.ended, .finished("Compacted the conversation"))
        refused.you("Go on")
        check("feed: a new prompt starts over", refused.reading.ended == nil && refused.reading.doing == nil)

        var x = Script()
        x.you("x"); x.fails("rate_limit", "You've hit your session limit · resets 9pm", ["quotaLimits": ["resetsAt": 1_800_003_600]])
        same("feed: out of usage", x.reading.ended, .stopped(.usageLimit(until: Date(timeIntervalSince1970: 1_800_003_600))))
        x.fails("rate_limit", "API Error: Server is temporarily limiting requests")
        x.you("x"); x.fails("authentication_failed", "Login expired · Please run /login")
        same("feed: logged out", x.reading.ended, .stopped(.loggedOut))
        x.you("x"); x.fails("server_error", "API Error: Connection lost mid-response")
        same("feed: connection", x.reading.ended, .stopped(.connection))
        x.says("Back.")
        same("feed: an answer clears it", x.reading.ended, .finished("Back"))

        var b = Script()
        b.you("x"); b.call("s", "Bash", ["command": "npm run dev", "run_in_background": true])
        b.result("s", "Command running in background with ID: b12345678.", ["backgroundTaskId": "b12345678"])
        same("feed: a command left in the background", b.reading.background, "b12345678")
        b.says("Up."); b.note("b12345678", "completed", "done (exit code 0)", queued: false)
        check("feed: its report wakes Claude", b.reading.ended == nil)

        var g = Script()
        g.you("x"); g.call("ag", "Agent", ["prompt": "p", "description": "Find calls"])
        check("feed: waiting for a subagent", g.reading.doing == "A subagent is working" && g.reading.speaksOfAgents, g.reading)
        var side = Script(side: true)
        side.you("p"); side.call("r", "Grep", ["pattern": "send("])
        same("feed: a subagent's own file", side.reading.doing, "Searching for “send(”")
        var mixed = FeedParser()
        for l in side.lines { mixed.line(Script.data(l)) }
        check("feed: side chains don't speak for the session", mixed.reading.doing == nil)

        var p = FeedParser(fromStart: true)
        p.line(Data("{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"id\":\"q\",\"name\":\"Read\",\"input\":{}}]}}".utf8))
        p.line(Data("not json \"type\":\"assistant\"".utf8)); p.line(Data())
        check("feed: undated copies and rubbish are passed over", p.reading.says(FeedReading(blank: true)))
        let big = Script.data(["type": "user", "timestamp": iso.string(from: t0), "message": ["content": [["type": "tool_result", "tool_use_id": "big", "content": String(repeating: "x", count: FeedParser.bigLine)]]]])
        var h = FeedParser(fromStart: true)
        h.line(Script.data(["type": "assistant", "timestamp": iso.string(from: t0), "message": ["content": [["type": "tool_use", "id": "big", "name": "Read", "input": ["file_path": "/a.png"]]]]]))
        h.line(big)
        check("feed: a huge answer still closes its call", h.reading.asked == nil && h.steps.last?.state == .done)
        same("feed: ids in quoted text aren't answers", FeedParser.answeredCalls(in: Script.data(["content": "\"tool_use_id\":\"fake\"", "tool_use_id": "real"])), ["real"])
        same("feed: first sentence", FeedParser.firstSentence("## Done\n\nmore"), "Done")
        same("feed: first sentence without Markdown", FeedParser.firstSentence("The draft is in `docs/a.md`. I led with [this](http://x)."), "The draft is in docs/a.md")
        let long = "The reader reports that the draft holds only its opening words and nothing more than that, sadly"
        same("feed: a cut line is whole as a title", FeedParser.title(for: FeedParser.firstSentence(long + ". Then more.") ?? "", said: long + ". Then more."), long)
        same("feed: and isn't said again below it", FeedParser.rest(of: long + ". Then more.", after: long), "Then more.")
        same("feed: too long for a title", FeedParser.title(for: FeedParser.firstSentence(long + " " + long) ?? "", said: long + " " + long), nil)
        same("feed: a title that isn't cut stays", FeedParser.title(for: "Edited 2 files", said: long), "Edited 2 files")
        same("feed: no sentence in a table", FeedParser.firstSentence("| a | b |"), nil)
        same("feed: the title is not said twice", FeedParser.rest(of: "I added `free(a, b)` to b.js. It keeps the order.\n\nNo test yet.", after: "I added free(a, b) to b.js"), "It keeps the order.\n\nNo test yet.")
        same("feed: a heading is not said twice", FeedParser.rest(of: "## Done\n\nAll of it.", after: "Done"), "All of it.")
        same("feed: a whole answer in the title", FeedParser.rest(of: "It works.", after: "It works"), "")
        same("feed: a colon belongs to what follows", FeedParser.rest(of: "It exports two: a and b.", after: "It exports two"), "It exports two: a and b.")
        same("feed: another title leaves the answer whole", FeedParser.rest(of: "It works. Really.", after: "Edited 2 files"), "It works. Really.")
    }

    private static func tail(_ dir: String) {
        let path = dir + "/tail.jsonl"
        var s = Script()
        s.you("start"); s.call("e", "Edit", ["file_path": "/p/a.ts"]); s.result("e")
        for i in 0..<400 { s.call("r\(i)", "Read", ["file_path": "/p/f\(i).ts"]); s.result("r\(i)", String(repeating: "line ", count: 200)) }
        fm.createFile(atPath: path, contents: s.data)
        let size = s.data.count
        let t = TranscriptTail(path: path)
        t.update()
        check("tail: only the end is read", size > 400_000 && t.bytesRead <= TranscriptTail.window, "\(t.bytesRead) of \(size)")
        same("tail: the last call", t.parser.steps.last?.line, "Read f399.ts")
        check("tail: nothing new, nothing read", !t.update() && t.bytesRead <= TranscriptTail.window)
        func append(_ d: Data) { if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(d); try? h.close() } }
        var more = Script(s.at)
        more.call("n", "Grep", ["pattern": "x"])
        let line = more.data, before = t.bytesRead
        append(line.prefix(40)); t.update()
        check("tail: half a line waits", t.parser.reading.doing == "Reading f399.ts")
        append(line.dropFirst(40)); t.update()
        same("tail: and is read once whole", t.parser.reading.doing, "Searching for “x”")
        check("tail: only what was added", t.bytesRead - before <= UInt64(line.count + 40), t.bytesRead - before)
        append(Data(repeating: UInt8(ascii: "z"), count: 3 << 20) + Data([0x0A]) + s.data.suffix(2000))
        let jump = t.bytesRead
        t.update()
        check("tail: a flood is skipped to its end", t.bytesRead - jump <= TranscriptTail.window, t.bytesRead - jump)
        fm.createFile(atPath: path, contents: more.data)
        t.update()
        same("tail: a rewritten file starts over", t.parser.reading.doing, "Searching for “x”")
        check("tail: no file, no trouble", !TranscriptTail(path: dir + "/none.jsonl").update())
        // Claude 2.1.35x writes attachments of up to 100 KB after its answer.
        var big = Script()
        for i in 0..<60 { big.you("question \(i)"); big.says(String(repeating: "word ", count: 2000)) }
        big.you("hello"); big.says("Ready when you are. What next?")
        big.lines.append(["type": "attachment", "attachment": ["text": String(repeating: "x", count: 95_000)]])
        big.lines.append(["type": "system", "subtype": "turn_duration", "timestamp": iso.string(from: big.at)])
        let far = dir + "/far.jsonl"
        fm.createFile(atPath: far, contents: big.data)
        let f = TranscriptTail(path: far)
        f.update()
        check("tail: words behind a big attachment are found", f.parser.reading.ended == .finished("Ready when you are"), "\(String(describing: f.parser.reading.ended))")
        check("tail: without reading all of it", f.bytesRead <= 5 * TranscriptTail.window && big.data.count > 600_000, "\(f.bytesRead) of \(big.data.count)")
    }

    /// The watch itself, on a real file: at most one read a second however often it is written to, and none when still.
    private static func follower(_ dir: String) {
        let path = dir + "/live.jsonl", queue = DispatchQueue(label: "spine.test")
        fm.createFile(atPath: path, contents: Data())
        let got = Locked<[FeedReading]>([])
        let f = TranscriptFollower(path: path, queue: queue) { r in got.set(got.get() + [r]) }
        queue.sync { f.follow(true); f.read() }
        var s = Script(); s.you("x")
        let h = FileHandle(forWritingAtPath: path)!
        h.write(s.data)
        for i in 0..<120 { var c = Script(s.at); c.call("c\(i)", "Read", ["file_path": "/p/\(i).ts"]); c.result("c\(i)"); h.write(c.data); usleep(20_000) }   // 2.4 s of writing
        Thread.sleep(forTimeInterval: 2.5)
        let reads = queue.sync { f.reads }
        check("follower: at most one read a second", reads >= 3 && reads <= 7, reads)
        same("follower: ends on the last call", got.get().last?.beats, 120)
        Thread.sleep(forTimeInterval: 1.5)
        same("follower: still file, no reads", queue.sync { f.reads }, reads)
        queue.sync { f.follow(false) }
        h.write(Data("{}\n".utf8)); Thread.sleep(forTimeInterval: 1.3)
        check("follower: let go, no watch and no reads", queue.sync { f.reads } == reads && !queue.sync { f.isWatching })
        try? h.close()
        // A file that comes later, and one that is taken away.
        let late = dir + "/late.jsonl"
        let g = TranscriptFollower(path: late, queue: queue) { _ in }
        queue.sync { g.follow(true) }
        fm.createFile(atPath: late, contents: s.data)
        Thread.sleep(forTimeInterval: 1.4)
        check("follower: waits for a new session's file", queue.sync { g.isWatching })
        try? fm.removeItem(atPath: late)
        Thread.sleep(forTimeInterval: 0.3)
        check("follower: a file taken away is let go", !queue.sync { g.isWatching })
        queue.sync { g.follow(false) }
    }

    private static func asked() {
        func call(_ c: String) -> AskedCall { AskedCall(id: "1", tool: "Bash", command: c, words: StepWords.read("Bash", ["command": c])!, at: nil) }
        let c = "npm run test:e2e -- --grep \"berth calendar\" --repeat-each 10"
        let screen = ["╭──────────────────╮", "│ Bash command                     │", "│   npm run test:e2e -- --grep \"berth    │", "│   calendar\" --repeat-each 10     │", "│   Run the calendar test          │", "❯ 1. Yes"]
        func exact(_ c: AskedCall?, _ w: String? = "permission prompt", _ agents: Int = 0, _ s: [String]? = nil) -> String? { AskedCommand.exact(c, waitingFor: w, runningAgents: agents, screen: s ?? screen) }
        same("allow: the exact command", exact(call(c)), c)
        check("allow: not without Claude saying it asks", exact(call(c), "input needed") == nil && exact(call(c), nil) == nil)
        check("allow: not with a subagent running", exact(call(c), "permission prompt", 1) == nil)
        check("allow: not when the call isn't certain", exact(nil) == nil)
        check("allow: not when the screen shows another", exact(call("rm -rf build")) == nil)
        check("allow: not when the screen shows more", exact(call("npm run test:e2e")) == nil && exact(call("ls"), "permission prompt", 0, ["  ls; rm -rf ~"]) == nil)
        check("allow: not with invisible characters", exact(call("ls\u{200B}"), "permission prompt", 0, ["ls\u{200B}"]) == nil && exact(call("ls \u{202E}x"), "permission prompt", 0, ["ls \u{202E}x"]) == nil)
    }

    // MARK: Faces

    private static let account = Account(index: 1, name: "test", dir: URL(fileURLWithPath: "/nowhere/test"), isPrimary: true)
    fileprivate static func session(_ status: LiveSession.Status, work: LiveSession.Work = .none, attention: Bool = false, changed: Date? = t0, kind: LiveSession.Kind = .claude, claude: Bool = true, id: UUID = UUID(),
                                cwd: String = "/nowhere/harbor", started: Date = t0.addingTimeInterval(-600)) -> LiveSession {
        LiveSession(id: id, account: account, cwd: cwd, kind: kind, shellPid: 0, claudePid: claude ? 10 : nil, claudeSessionId: nil, name: "Queue uploads", status: status, attention: attention, startedAt: started,
                    isClaude: claude, claudeStartedAt: nil, statusChangedAt: changed, version: nil, transcriptPath: nil, agents: [], work: work)
    }
    private static func agent(_ id: String) -> SubagentInfo {
        SubagentInfo(id: id, agentType: "a", description: "d", model: nil, background: nil, spawnDepth: 1, parentAgentId: nil, toolUseId: nil, running: true, stoppedByUser: false, startedAt: nil, updatedAt: t0)
    }

    private static func refusedOnce() -> Script { var s = Script(); s.you("x"); return s }
    private static func faces() {
        let now = t0.addingTimeInterval(134)
        func read(_ end: TurnEnd?, doing: String? = nil, at: Date = t0.addingTimeInterval(1)) -> FeedReading { FeedReading(doing: doing, ended: end, at: at) }
        func face(_ s: LiveSession, _ f: FeedReading? = nil, _ c: Forecast = .unknown, now n: Date? = nil) -> SessionFace { SessionFace.make(s, feed: f, forecast: c, now: n ?? now) }

        var w = session(.working, work: .turn)
        var f = face(w, read(nil, doing: "Writing backoff.ts"))
        check("face: working", f.state == .working && f.line == "Writing backoff.ts" && f.elapsed(now: now) == "2m 14s" && f.age(now: now) == "2m" && !f.wantsYou, f)
        w.agents = [agent("1"), agent("2")]
        same("face: with subagents", face(w, read(nil, doing: "Writing backoff.ts")).line, "Writing backoff.ts, 2 subagents")
        same("face: a new turn doesn't show the last one's end", face(w, read(.finished("Edited 2 files"), doing: "Editing a.ts", at: t0.addingTimeInterval(-5))).line, "Thinking, 2 subagents")
        var old = read(.interrupted, doing: "Checking the port"); old.endedAt = t0.addingTimeInterval(-60)
        same("face: /compact doesn't show the last turn's step", face(session(.working, work: .turn), old).line, "Thinking")
        same("face: a command goes on without Claude", face(session(.working, work: .shell)).line, "Waiting for a command it started")

        var q = session(.waiting, attention: true)
        q.blockedMidTurn = true; q.waitingFor = "permission prompt"
        var ask = read(nil)
        ask.asked = AskedCall(id: "1", tool: "Bash", command: "npm run e2e", words: StepWords.read("Bash", ["command": "npm run e2e", "description": "Run the browser tests"])!, at: t0)
        f = face(q, ask)
        check("face: needs you", f.state == .needs && f.line == "Wants to run the browser tests" && f.wantsYou && f.word == "Needs you", f)
        same("face: spoken", f.spoken(now: now), "Queue uploads. Needs you. Wants to run the browser tests. 2 minutes ago.")
        q.agents = [agent("1")]
        same("face: a subagent might be the one asking", face(q, ask).line, "Wants your permission")
        q.agents = []
        let edit = ["  Update(sum.js)", "────────────", " Edit file", " src/sum.js", "╌╌╌╌╌╌", " 1  export", "╌╌╌╌╌╌", " Do you want to make this edit to sum.js?", " ❯ 1. Yes", "   2. No"]
        same("face: named from the screen when the transcript can't", SessionFace.make(q, feed: read(nil), screen: { edit }, now: now).line, "Wants to edit sum.js")
        same("face: the transcript comes first", SessionFace.make(q, feed: ask, screen: { edit }, now: now).line, "Wants to run the browser tests")
        same("screen: a command, by Claude's words for it", ClaudeScreen.asksLeave(["────", " Bash command", " Run the tests", "╌╌╌", " npm test", "╌╌╌", " Do you want to proceed?", " ❯ 1. Yes"]), "Wants to run the tests")
        same("screen: a subagent's", ClaudeScreen.asksLeave(["────", " Bash command · from the general-purpose agent      1 of 2", " Create empty file a1.txt", "╌╌╌", " touch a1.txt", "╌╌╌", " Do you want to proceed?", " ❯ 1. Yes"]), "A subagent wants to create empty file a1.txt")
        same("screen: a plan", ClaudeScreen.asksLeave(["  Ready to code?", "  1. Do it", "  ────────", "   Would you like to proceed?", "", "   ❯ 1. Yes, and use auto mode", "     2. Yes, manually approve edits", "     3. Tell Claude what to change"]), "Has a plan for you to read")
        check("a plan is not an edited file", SessionTurns.isPlan("/a/.claude/plans/x.md", ["/a/.claude"]) && !SessionTurns.isPlan("/a/work/plans/x.md", ["/a/.claude"]))
        same("screen: a new file longer than the window", ClaudeScreen.asksLeave([" 48 if x:", " 49     main()", "╌╌╌", " Do you want to create merge.py?", " ❯ 1. Yes", "   3. No", "", " ↑ 19 more lines", "──── a name ─"]), StepWords.read("Write", ["file_path": "merge.py"])?.wants)
        check("screen: nothing it doesn't know", ClaudeScreen.asksLeave(["────", " Something new", " x", "╌╌╌", " ❯ 1. Yes"]) == nil && ClaudeScreen.asksLeave(["────", "❯ hello", "────"]) == nil)
        check("a background command is not a subagent", ReportedAgent(id: "bruw214xi", name: "", running: true).isCommand && !ReportedAgent(id: "a8a2386ff8e641b8c", name: "", running: true).isCommand)
        q.waitingFor = "input needed"
        same("face: a question", face(q).line, "Asks you a question")
        var trust = session(.waiting); trust.asksTrust = true
        check("face: trust question", face(trust).wantsYou && face(trust).line == "Asks if you trust this folder")
        var setup = session(.idle, claude: false); setup.needsSetup = true
        check("face: first setup", face(setup).state == .needs)

        f = face(session(.waiting, attention: true), read(.finished("Edited 4 files, all tests pass")))
        check("face: done, not seen", f.state == .done && f.line == "Edited 4 files, all tests pass" && !f.wantsYou, f)
        same("face: done before its transcript was read", face(session(.waiting, attention: true)).state, .done)
        // Continued from ⌘K two days later, or the app started again: no turn ended, so nothing is "just now".
        var late = read(.finished("Edited 4 files")); late.endedAt = t0.addingTimeInterval(-2 * 86_400)
        let again = face(session(.idle), late, now: t0.addingTimeInterval(5))
        check("face: continuing is not finishing", again.age(now: t0.addingTimeInterval(5)) == "2d" && again.state == .seen, again)
        check("face: but it stays in the list that day", again.isListed(now: t0.addingTimeInterval(5)) && !again.isListed(now: t0.addingTimeInterval(86_401)), again)
        same("face: and the bar says the same", PaneFacts.voice(again, account: nil, forecast: .unknown, now: t0.addingTimeInterval(5)).words, "Finished 2d ago")
        var blank = read(nil); blank.blank = true
        same("face: /clear leaves nothing finished", face(session(.waiting, attention: true), blank).line, "Ready for your next message")
        same("feed: blank until somebody speaks", [Script().reading.blank, refusedOnce().reading.blank], [true, false])
        same("face: seen", face(session(.idle), read(.finished("Edited 4 files"))).state, .seen)
        same("face: idle", face(session(.idle), read(nil)).line, "Ready for your next message")
        same("face: you stopped it", face(session(.idle), read(.interrupted)).line, "You stopped it")
        f = face(session(.idle), read(.stopped(.connection)))
        check("face: stopped", f.state == .stopped && f.wantsYou && f.line == "Stopped: the connection was lost", f)
        same("face: stopped, spoken once", f.spoken(now: t0), "Queue uploads. Stopped, the connection was lost.")
        same("face: an old stop is forgotten once it worked again", face(session(.idle), read(.stopped(.connection), at: t0.addingTimeInterval(-1))).state, .idle)

        let back = t0.addingTimeInterval(3600)
        let out = read(.stopped(.usageLimit(until: back)))
        f = face(session(.idle), out)
        check("face: out of usage rests", f.state == .resting && !f.wantsYou && f.line.hasPrefix("Out of usage until "), f)
        same("face: and changes by itself at the reset", f.changesBy(out, now: now), back)
        f = face(session(.idle), out, now: back.addingTimeInterval(60))
        check("face: then it wants you", f.wantsYou && f.line == "Usage is back, ready to go on" && f.age(now: back.addingTimeInterval(60)) == "1m", f)

        let day = t0.addingTimeInterval(86_400 + 5)
        f = face(session(.idle), read(.finished("x")), now: day)
        check("face: quiet for a day", f.state == .resting && f.isQuiet(now: day) && !f.isListed(now: day), f)
        f = face(session(.waiting, attention: true), read(.finished("x")), now: day)
        check("face: never something you haven't seen", f.state == .done && f.isListed(now: day))
        f = face(session(.idle), read(.stopped(.service)), now: day)
        check("face: never something that wants you", f.isListed(now: day))
        check("face: ended", face(session(.exited)).ended && face(session(.exited)).state == .resting)

        let shell = face(session(.waiting, attention: true, kind: .shell, claude: false))
        check("face: a shell is in no count and no row", shell.isShell && !shell.wantsYou && !shell.isListed(now: now))
        let all = [face(q), face(session(.idle), read(.stopped(.loggedOut))), shell, face(session(.waiting, attention: true)), face(w), face(session(.idle), out)]
        same("face: the one count", SessionFace.wantingYou(all), 2)
        check("face: a clock set back shows no nonsense", face(session(.idle, changed: now.addingTimeInterval(500))).age(now: now) == "now")
    }

    // MARK: Forecast

    private static func forecast() {
        let reset = t0.addingTimeInterval(2 * 3600)   // 3 h into the window
        func usage(_ pct: Double, at: Date = t0, reset r: Date? = reset, week: Limit? = nil) -> Usage {
            Usage(session: Limit(id: "session", label: "5-hour", percent: pct, resetsAt: r), weekly: week.map { [$0] } ?? [], fetchedAt: at)
        }
        func make(_ u: Usage?, _ earlier: [Forecast.Sample] = [], last: Forecast = .unknown, now: Date = t0, login: LoginProblem? = nil) -> Forecast { Forecast.make(u, login: login, earlier: earlier, last: last, now: now) }
        same("forecast: lasts", make(usage(30)), .lasts(reset: reset))
        // 66.67% in 180 min runs out after 270 of 300.
        same("forecast: early", make(usage(200.0 / 3)), .early(minutes: 30, reset: reset))
        same("forecast: a few minutes are not early", make(usage(60.9)), .lasts(reset: reset))
        same("forecast: but don't clear a warning", make(usage(60.9), last: .early(minutes: 9, reset: reset)), .early(minutes: 4, reset: reset))
        same("forecast: used up", make(usage(100)), .out(until: reset))
        same("forecast: used up holds in an old reading", make(usage(100, at: t0.addingTimeInterval(-7200))), .out(until: reset))
        same("forecast: the week is used up", make(usage(10, week: Limit(id: "w", label: "Weekly", percent: 100, resetsAt: reset.addingTimeInterval(86_400)))), .out(until: reset.addingTimeInterval(86_400)))
        same("forecast: one model's week doesn't count", make(usage(10, week: Limit(id: "w", label: "Weekly · Opus", percent: 100, resetsAt: reset.addingTimeInterval(86_400)))), .lasts(reset: reset))
        same("forecast: an hour old it still holds", make(usage(30), now: t0.addingTimeInterval(3600)), .lasts(reset: reset))
        // 80% after 3 of 5 hours: used up after 3 h 45 min.
        same("forecast: also that it runs out", make(usage(80), now: t0.addingTimeInterval(30 * 60)), .early(minutes: 75, reset: reset))
        same("forecast: but not once it should have", make(usage(80), now: t0.addingTimeInterval(50 * 60)), .unknown)
        same("forecast: nor after its reset", make(usage(30), now: t0.addingTimeInterval(7201)), .unknown)
        same("forecast: nor a window just begun", make(usage(20, reset: t0.addingTimeInterval(5 * 3600 - 300))), .unknown)
        same("forecast: nor no window", make(usage(0, reset: nil)), .unknown)
        same("forecast: nor none at all", make(nil), .unknown)
        same("forecast: logged out comes first", make(usage(30), login: .expired), .loggedOut)
        func sample(_ min: Double, _ pct: Double, _ r: Date = reset) -> Forecast.Sample { .init(at: t0.addingTimeInterval(-min * 60), percent: pct, reset: r) }
        same("forecast: a busy morning, quiet now", make(usage(200.0 / 3), [sample(30, 200.0 / 3), sample(15, 200.0 / 3)]), .lasts(reset: reset))
        if case .early(let m, _) = make(usage(40), [sample(30, 10)]) { check("forecast: a quiet morning, busy now", m > 25, m) } else { check("forecast: a quiet morning, busy now", false) }
        same("forecast: the last window's readings don't count", make(usage(30), [sample(20, 5, reset.addingTimeInterval(-5 * 3600))]), .lasts(reset: reset))

        let e = Forecast.early(minutes: 18, reset: reset)
        check("words: one set", e.row() == "18m early" && e.line() == "Runs out 18 minutes before its reset" && e.sentence("Studio") == "Studio runs out 18 minutes before its reset.")
        check("words: longer", Forecast.early(minutes: 61, reset: reset).row() == "1h 1m early" && Forecast.long(61) == "1 hour 1 minute" && Forecast.long(1) == "1 minute" && Forecast.long(120) == "2 hours")
        check("words: the accent", e.wantsYou && Forecast.loggedOut.wantsYou && !Forecast.out(until: reset).wantsYou && !Forecast.lasts(reset: reset).wantsYou)
        check("words: nothing to say", Forecast.unknown.row() == nil && Forecast.unknown.sentence("x") == nil && Forecast.unknown.usable && !Forecast.out(until: reset).usable)
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: t0)!
        check("words: today and another day", Forecast.moment(noon.addingTimeInterval(3600), now: noon).hasPrefix("at ") && Forecast.moment(noon.addingTimeInterval(3 * 86_400), now: noon).hasPrefix("on "))
        func at(_ days: Int, _ h: Int, _ m: Int) -> Date { Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: noon)!)! }
        check("words: tomorrow, also from late in the evening, and yesterday", Forecast.clock(at(1, 5, 30), now: noon).hasPrefix("tomorrow, 5") && Forecast.clock(at(1, 0, 5), now: at(0, 23, 55)).hasPrefix("tomorrow, ") && Forecast.moment(at(1, 5, 30), now: noon).hasPrefix("tomorrow, ")
              && Forecast.clock(at(-1, 14, 40), now: noon).hasPrefix("yesterday, "), Forecast.clock(at(1, 5, 30), now: noon))
        check("words: a weekday up to six days on, then the date", Forecast.clock(at(6, 5, 30), now: noon).hasPrefix(at(6, 5, 30).formatted(.dateTime.weekday(.wide))) && Forecast.clock(at(7, 5, 30), now: noon).hasPrefix(at(7, 5, 30).formatted(.dateTime.day().month(.wide))), Forecast.clock(at(7, 5, 30), now: noon))
    }

    // MARK: What the sessions say about the plan (StatusLine, LimitReading, SavedUsage, ClaudeAuth)

    @MainActor
    private static func limits(_ dir: String) {
        let now = t0, sec = Int(now.timeIntervalSince1970)
        func text(_ account: String = "/x/.claude", at: Int = 0, five: String? = nil, week: String? = nil) -> Data {
            var t: String = "{\"v\":1,\"account\":\"\(account)\",\"at\":\(sec + at),\"worked\":7"
            if let five { t += ",\"five\":\(five)" }
            if let week { t += ",\"week\":\(week)" }
            return Data((t + "}").utf8)
        }
        func w(_ used: String, _ resets: Int) -> String { "{\"used\":\(used),\"resets\":\(sec + resets)}" }
        let r = LimitReading(text(at: -60, five: w("23.5", 7200), week: w("41", 300_000)), now: now)
        check("limits: a reading", r?.usage == Usage(session: Limit(id: "session", label: "5-hour", percent: 23.5, resetsAt: now.addingTimeInterval(7200)),
                                                     weekly: [Limit(id: "weekly", label: "Weekly", percent: 41, resetsAt: now.addingTimeInterval(300_000))], fetchedAt: now.addingTimeInterval(-60)), r)
        check("limits: only the week", LimitReading(text(week: w("41", 300_000)), now: now)?.usage.session == nil && LimitReading(text(week: w("41", 300_000)), now: now)?.week != nil)
        check("limits: nonsense is no reading", [text(), text("rel", five: w("1", 60)), text(five: "{\"used\":null,\"resets\":1}"), text(five: w("20", 40 * 3600)), text(five: w("20", -5)), text(five: w("-3", 60)), Data("{".utf8)].allSatisfy { LimitReading($0, now: now) == nil })
        check("limits: never from the future, never over 100", LimitReading(text(at: 900, five: w("104", 7200)), now: now).map { $0.at == now && $0.five?.used == 100 } == true)

        let folder = URL(fileURLWithPath: dir + "/limits"), real = Date(), t = Int(real.timeIntervalSince1970) - sec
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let files: [(String, Data, Double)] = [
            ("a.json", text(at: t - 500, five: w("10", t + 7200)), 500),
            ("b.json", text(at: t - 20, five: w("30", t + 7200)), 20),
            ("c.json", text("/x/two", at: t - 90, five: w("5", t + 900)), 90),
            ("old.json", text("/x/three", at: t - 777_600, week: w("5", t - 432_000)), 777_600),
            (".d.12", Data("{".utf8), 7200), (".e.13", Data("{".utf8), 5), ("bad.json", Data("{".utf8), 5)]
        for (name, data, age) in files {
            let f = folder.appendingPathComponent(name)
            try? data.write(to: f)
            try? fm.setAttributes([.modificationDate: real.addingTimeInterval(-age)], ofItemAtPath: f.path)
        }
        let seen = LimitReadings.look(in: folder, now: real)
        check("limits: the newest of each account", seen.count == 2 && seen["/x/.claude"]?.five?.used == 30 && seen["/x/two"]?.five?.used == 5, seen)
        same("limits: old files and forgotten drafts go", Set((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []), ["a.json", "b.json", "c.json", ".e.13", "bad.json"])

        let j = (try? JSONSerialization.jsonObject(with: StatusLine.settingsText(helper: "/a b/luar-status", limits: "/it's", followsWindow: false))) as? [String: [String: String]]
        let themed = (try? JSONSerialization.jsonObject(with: StatusLine.settingsText(helper: "/h", limits: "/l"))) as? [String: Any]
        check("limits: and the theme that follows the window", themed?["theme"] as? String == "auto" && themed?.count == 2, themed)
        let own = folder.appendingPathComponent("config"); try? fm.createDirectory(at: own, withIntermediateDirectories: true)
        func follows(_ theme: String?) -> Bool {
            try? Data(theme.map { "{\"theme\":\"\($0)\"}" }?.utf8 ?? "{}".utf8).write(to: own.appendingPathComponent("settings.json"))
            return StatusLine.followsWindow(config: own.path)
        }
        same("limits: a theme chosen for its own sake stays", [nil, "dark", "light", "auto", "dark-daltonized", "light-ansi"].map(follows), [true, true, true, true, false, false])
        try? fm.removeItem(at: own)
        check("limits: a session's settings hold the command and nothing else", j == ["statusLine": ["type": "command", "command": "'/a b/luar-status' '/it'\\''s'"]], j)
        check("limits: the helper is there", StatusLine.bundled != nil)

        // Claude Code's own copy
        let saved: [String: Any] = ["cachedUsageUtilization": ["fetchedAtMs": Double(sec) * 1000, "utilization": ["five_hour": ["utilization": 12, "resets_at": "2027-01-15T10:00:00.123456+00:00"], "seven_day": [:] as [String: Any]]]]
        let u = SavedUsage.read(config: saved)
        check("limits: Claude Code's copy, with its age", u?.session?.percent == 12 && u?.weekly.isEmpty == true && u.map { $0.fetchedAt <= t0 } == true, u)
        check("limits: a copy without a time is none", SavedUsage.read(config: ["cachedUsageUtilization": ["utilization": ["five_hour": ["utilization": 12]]]]) == nil && SavedUsage.read(config: [:]) == nil)

        // Old and unknown
        var use = Usage(session: Limit(id: "session", label: "5-hour", percent: 30, resetsAt: t0.addingTimeInterval(7200)), fetchedAt: t0.addingTimeInterval(-3600))
        check("limits: old says when it was read", Usage.words(use, .unknown, now: t0) == "Read " + Forecast.moment(use.fetchedAt, now: t0) && use.readWords(now: use.fetchedAt.addingTimeInterval(60)) == nil, Usage.words(use, .unknown, now: t0))
        same("limits: gone with its window", Usage.words(use, .unknown, now: t0.addingTimeInterval(7300)), "Usage not known yet")
        same("limits: never read", Usage.words(nil, .unknown, now: t0), "Usage not known yet")
        same("limits: it changes by itself when it gets old", use.changes(after: use.fetchedAt), use.fetchedAt.addingTimeInterval(Usage.freshFor))
        same("limits: and at its reset", use.changes(after: t0), t0.addingTimeInterval(7200))
        same("limits: a weekday only for this week", Forecast.clock(t0.addingTimeInterval(-9 * 86_400), now: t0).contains(","), true)

        // Many readings a minute, then none: the rate still comes from the last half hour
        let book = ForecastBook(), a = Account(index: 1, name: "made up", dir: URL(fileURLWithPath: "/x/\(UUID().uuidString)"), isPrimary: false), reset = t0.addingTimeInterval(2 * 3600)
        for i in 0...180 {
            use = Usage(session: Limit(id: "session", label: "5-hour", percent: 20 + Double(i) / 6, resetsAt: reset), fetchedAt: t0.addingTimeInterval(Double(i - 180) * 10))
            book.note([a.id: use])
        }
        if case .early(let m, _) = book.forecast(a, usage: use, now: t0) { check("limits: a busy half hour is seen in many readings", m > 25, m) } else { check("limits: a busy half hour is seen in many readings", false, book.forecast(a, usage: use, now: t0)) }
        check("limits: and it holds while nobody looks", { if case .early = book.forecast(a, usage: use, now: t0.addingTimeInterval(20 * 60)) { return true }; return false }())

        // One way to count
        check("share: used, once and for all", PlanShare.words(11.4) == "11% used" && PlanShare.words(part: 0.114) == "11% used" && PlanShare.whole(140) == 100 && PlanShare.whole(-3) == 0 && PlanShare.part(38) == 0.38)
        func line(_ p: Double, _ min: Double, _ note: UsageNote? = nil, _ f: Forecast = .lasts(reset: t0.addingTimeInterval(7200))) -> UsageLine {
            UsageLine.make(id: "a", name: "Work", plan: "Pro", crest: "plum", usage: Usage(session: Limit(id: "session", label: "5-hour", percent: p, resetsAt: t0.addingTimeInterval(7200)), weekly: [Limit(id: "weekly", label: "Weekly", percent: 36, resetsAt: t0.addingTimeInterval(9e4))], fetchedAt: t0.addingTimeInterval(-min * 60)), forecast: f, note: note, now: t0)
        }
        let l = line(11, 1)
        check("share: the sheet's row says used, for both", l.used == 11 && l.week?.hasPrefix("Week 36% used, resets ") == true && l.spoken.contains("11% used") && l.evening(now: t0).left == 0.89, l)
        let half = line(11, 31), asOf = "as of " + Forecast.clock(t0.addingTimeInterval(-31 * 60), now: t0)
        check("share: a new number says no time, an older one does, and keeps its verdict", l.asOf == nil && line(11, 4).asOf != nil && half.asOf == asOf && half.standing == .lasts && half.sentence.hasPrefix("Lasts until its reset") && !half.isOld, half)
        check("share: the sheet says it once", UsageLine.settle([half, line(20, 33)], now: t0).label?.hasPrefix("As of ") == true && UsageLine.settle([half, line(20, 33)], now: t0).lines.allSatisfy { $0.asOf == nil } && UsageLine.settle([l], now: t0).label == nil)
        check("share: numbers of different times say it themselves", UsageLine.settle([half, line(20, 1)], now: t0).label == nil && UsageLine.settle([half, line(20, 1)], now: t0).lines[0].asOf == asOf)
        check("share: while it looks the numbers stand", UsageLine.settle([line(11, 31, .looking), line(20, 1)], now: t0).label == "Updating" && UsageNews.make([line(11, 31, .looking)], asks: true, now: t0).title == "Everything will last" && line(11, 31, .looking).evening(now: t0).fate == .lasts)
        check("share: no guide any more says so", line(80, 90, nil, .unknown).standing == .old && line(80, 90, nil, .unknown).sentence.hasPrefix("Read 1 hour ago."), line(80, 90, nil, .unknown))
        check("share: every other place", Usage(session: Limit(id: "session", label: "5-hour", percent: 11, resetsAt: nil), fetchedAt: t0).session?.usedWords == "11% used" && AccountStanding.fine.spoken(used: 0.11) == "11% used" && PageAccount(account: a, crest: "plum", used: AccountRing.unknown, standing: .fine).roomLeft == nil && PageAccount(account: a, crest: "plum", used: 0.38, standing: .fine).roomLeft == 62)

        check("share: in ⌘K, on a project and at the start", PaletteAccount(account: a, crest: "plum", used: 0.38).note == "38% used" && PaletteAccount(account: a, crest: "plum", used: 0.38, read: "read at 2:40 pm").note == "38% used, read at 2:40 pm" && PaletteAccount(account: a, crest: "plum", used: 1, standing: .out, words: "Out").note == "Out")

        // Both windows, in every state
        func pair(_ five: (Double, Double?)?, _ week: (Double, Double?)?, read: Double = 1, _ n: UsageNote? = nil) -> (five: UsageWindow, week: UsageWindow)? {
            func lim(_ v: (Double, Double?)?, _ label: String) -> Limit? { v.map { Limit(id: label, label: label, percent: $0.0, resetsAt: $0.1.map { t0.addingTimeInterval($0 * 3600) }) } }
            return UsageWindow.pair(Usage(session: lim(five, "5-hour"), weekly: [lim(week, "Weekly")].compactMap { $0 }, fetchedAt: t0.addingTimeInterval(-read * 60)).droppingExpired(now: t0), note: n, now: t0)
        }
        let both = pair((38, 2), (29, 50)), fresh = pair((0, nil), (5, 50)), begun = pair((0, 5), (0, 50)), over = pair((62, -0.5), (29, 50), read: 40), up = pair((100, 2), (65, 50)), alone = pair((38, 2), nil)
        check("windows: both", both?.five.line == "5 hours 38% used, resets " + Forecast.clock(t0.addingTimeInterval(7200), now: t0) && both?.week.line.hasPrefix("Week 29% used, resets ") == true, both as Any)
        check("windows: not begun has no time", fresh?.five.state == .notStarted && fresh?.five.words == "begins with your next message" && fresh?.five.used == 0)
        check("windows: nothing used but running has one", begun?.five.state == .running && begun?.five.words.hasPrefix("resets ") == true)
        check("windows: an old percent goes with its reset", over?.five.used == nil && over?.five.state == .startedOver && over?.week.used == 29 && pair((62, -0.5), nil, read: 40, .looking)?.five.words == "looking", over as Any)
        check("windows: also minutes after it was read", pair((62, -0.01), (29, 50), read: 2)?.five.state == .startedOver)
        check("windows: used up says when it is back", up?.five.state == .usedUp && up?.five.words.hasPrefix("resets ") == true)
        check("windows: the week may be missing", alone?.week.used == nil && alone?.week.words == "not known yet" && alone?.five.used == 38)
        check("windows: nothing known, nothing said", UsageWindow.pair(nil, now: t0) == nil)

        // A quiet look
        func wait(_ read: Double?, _ tried: Double? = nil, _ fails: Int = 0, opened: Bool = false) -> Double { LookRule.wait(now: t0, readAt: read.map { t0.addingTimeInterval(-$0 * 60) }, tried: tried.map { t0.addingTimeInterval(-$0 * 60) }, failures: fails, isOpened: opened) / 60 }
        check("look: at once without a number", wait(nil) <= 0 && wait(nil, nil, opened: true) <= 0)
        check("look: hourly, and from a quarter of an hour on when somebody opens it", wait(30) == 30 && wait(61) < 0 && wait(14, opened: true) == 1 && wait(16, opened: true) < 0)
        check("look: one that worked but gave nothing isn't repeated at once", wait(nil, 10) == 50 && wait(nil, 10, opened: true) == 5)
        check("look: failures wait longer each time, whoever opens it", wait(nil, 1, 1) == 4 && wait(nil, 1, 2, opened: true) == 14 && wait(nil, 1, 3) == 59 && wait(nil, 1, 9) == 239)
        let good = #"{"type":"result","local_command":"usage","num_turns":0,"total_cost_usd":0,"usage":{"input_tokens":0,"output_tokens":0},"credential_expires_at":"2027-01-10T23:20:20.806Z"}"#
        check("look: only Claude Code's own command counts", LookAnswer(Data(good.utf8)).map { $0.wasTheCommand && $0.ends != nil } == true)
        for (n, bad) in [("a turn", good.replacingOccurrences(of: "\"num_turns\":0", with: "\"num_turns\":1")), ("tokens", good.replacingOccurrences(of: "\"output_tokens\":0", with: "\"output_tokens\":9")), ("a prompt", good.replacingOccurrences(of: "\"local_command\":\"usage\",", with: ""))] {
            check("look: \(n) means never again", LookAnswer(Data(bad.utf8))?.wasTheCommand == false)
        }
        check("look: no answer is none", LookAnswer(Data("Unknown".utf8)) == nil)
        check("look: safe mode, no session, no tools", ["--safe-mode", "--no-session-persistence", "--strict-mcp-config", "--tools"].allSatisfy(UsageLook.arguments.contains) && UsageLook.arguments.prefix(2) == ["-p", "/usage"])
        check("look: it is no session, in any copy of the app", UsageLook.isLook(cwd: UsageLook.folder.path) && UsageLook.isLook(cwd: "/Users/x/Library/Application Support/Luar/status/usage-look") && !UsageLook.isLook(cwd: "/Users/x/usage-look") && !UsageLook.isLook(cwd: nil))
        check("look: off in a self-test", !UsageLook.runsHere && UsageLook.note("a") == nil)
        let blank = UsageLine.make(id: "a", name: "Work", plan: "Pro", crest: "plum", usage: nil, forecast: .unknown, note: .looking, now: t0)
        check("look: says so, and why it can't", blank.short == "Looking" && UsageNews.make([blank], asks: true, now: t0).title == "Looking" && line(80, 90, .looking, .unknown).sentence == "Read 1 hour ago. Looking again."
              && UsageLine.make(id: "a", name: "Work", plan: "Pro", crest: "plum", usage: nil, forecast: .unknown, note: .cannot(LookTrouble.battery.sentence, LookTrouble.battery.short), now: t0).sentence.contains("Plug in"))
        same("look: also in a tooltip", Usage.words(nil, .unknown, note: .looking, now: t0), "Looking")

        // claude auth status
        func auth(_ s: String, plan: Bool = true) -> LoginCheck { ClaudeAuth.read(Data(s.utf8), isOnAPlan: plan) }
        same("login: in, and until when", auth(#"{"loggedIn":true,"authMethod":"claude.ai","loginExpiresAt":"2027-01-10T23:20:20.806Z","email":"x"}"#), .signedIn(ends: ClaudeDate.parse("2027-01-10T23:20:20Z")))
        same("login: in, no date", auth(#"{"loggedIn":true,"authMethod":"claude.ai","loginExpiresAt":null}"#), .signedIn(ends: nil))
        same("login: out", auth(#"{"loggedIn":false,"authMethod":"none"}"#), .signedOut(certain: true))
        same("login: never was in", auth(#"{"loggedIn":false,"authMethod":"none"}"#, plan: false), .signedOut(certain: false))
        check("login: by a key, or no answer", auth(#"{"loggedIn":true,"authMethod":"api_key"}"#) == .unknown && auth("Error: x") == .unknown && auth("") == .unknown)
        check("login: only a Claude Code that can be asked safely", ClaudeAuth.isNewEnough("2.1.358") && ClaudeAuth.isNewEnough("2.1.325") && ClaudeAuth.isNewEnough("2.2.0") && !ClaudeAuth.isNewEnough("2.1.99") && !ClaudeAuth.isNewEnough("1.0.400") && !ClaudeAuth.isNewEnough(nil))
    }

    // MARK: Where a new session starts

    @MainActor
    private static func start() {
        typealias C = StartAccount.Candidate
        func use(_ five: (Double, Double?)?, _ week: Double?, opus: Double? = nil, weekEnds: Double = 50) -> Usage {
            var w = week.map { [Limit(id: "w", label: "Weekly", percent: $0, resetsAt: t0.addingTimeInterval(weekEnds * 3600))] } ?? []
            if let opus { w.append(Limit(id: "o", label: "Weekly · Opus", percent: opus, resetsAt: t0.addingTimeInterval(180_000))) }
            return Usage(session: five.map { f in Limit(id: "s", label: "5-hour", percent: f.0, resetsAt: f.1.map { t0.addingTimeInterval($0 * 3600) }) }, weekly: w, fetchedAt: t0.addingTimeInterval(-600))
        }
        same("start: what is left is the tighter of the two", [use((38, 2), 29), use((10, 2), 80), use((0, nil), 5)].map { StartAccount.left($0, now: t0) }, [62, 20, 95])
        same("start: one model's week doesn't count", StartAccount.left(use((10, 2), 20, opus: 90), now: t0), 80)
        same("start: five hours that ended are new ones", [use((90, -1), 30), use((90, -1), nil), use((40, 2), 90, weekEnds: -1)].map { StartAccount.left($0, now: t0) }, [70, 100, 60])
        same("start: nothing read, nothing known", [StartAccount.left(nil, now: t0), StartAccount.left(use(nil, nil), now: t0)], [nil, nil])

        let work = C(id: "work", left: 40), studio = C(id: "studio", left: 71), spare = C(id: "spare", canStart: false, left: 0), out = C(id: "gone", canStart: false, isLoggedOut: true, left: 99), new = C(id: "new")
        same("start: nobody chose, most left", StartAccount.pick([work, studio, spare, out, new], chosen: nil, last: nil), "studio")
        same("start: whatever the project used last", StartAccount.pick([work, studio], chosen: nil, last: "work"), "studio")
        same("start: equal ones go by the sidebar's order", [StartAccount.pick([work, C(id: "b", left: 40)], chosen: nil), StartAccount.pick([C(id: "b", left: 40), work], chosen: nil)], ["work", "b"])
        same("start: an unknown one comes last", [StartAccount.pick([new, C(id: "c", left: 1)], chosen: nil), StartAccount.pick([spare, new], chosen: nil), StartAccount.pick([new, C(id: "d")], chosen: nil)], ["c", "new", "new"])
        same("start: a chosen default wins", StartAccount.pick([work, studio], chosen: "work"), "work")
        same("start: with it the project's last account", StartAccount.pick([work, studio, new], chosen: "work", last: "new"), "new")
        same("start: neither while it can't start", [StartAccount.pick([work, studio, spare], chosen: "work", last: "spare"), StartAccount.pick([work, studio, spare], chosen: "spare"), StartAccount.pick([work, out], chosen: "gone")], ["work", "studio", "work"])
        same("start: a default that is gone is none", StartAccount.pick([work, studio], chosen: "removed", last: "work"), "studio")
        same("start: when none can, one that is logged in", [StartAccount.pick([out, spare], chosen: nil), StartAccount.pick([out], chosen: nil), StartAccount.pick([], chosen: nil)], ["spare", "gone", nil])
        check("start: where it belongs is only said of a chosen default", StartAccount.belongs([work, spare], chosen: nil, last: "spare") == nil && StartAccount.belongs([work, spare], chosen: "work", last: "spare") == "spare" && StartAccount.belongs([work, spare], chosen: "work", last: "removed") == "work")

        // The project's last account (for somebody new; a choice in Settings for everybody)
        func by(_ all: [C], last: String? = nil, anywhere: String? = nil) -> String? { StartAccount.pick(all, chosen: nil, last: last, rule: .last, anywhere: anywhere) }
        same("start, last: the project's own, however little is left", by([work, studio, new], last: "work", anywhere: "studio"), "work")
        same("start, last: a project without one goes where the last session was", by([work, studio], anywhere: "studio"), "studio")
        same("start, last: nothing used yet, the first that can", [by([work, studio]), by([out, spare, studio])], ["work", "studio"])
        same("start, last: only one account", [by([work]), by([work], last: "gone"), by([out])], ["work", "work", "gone"])
        same("start, last: used up or logged out, the next is offered", [by([work, spare], last: "spare"), by([work, out, studio], last: "gone", anywhere: "studio")], ["work", "studio"])
        same("start, last: and the box knows which one it belongs on", ([("spare", nil), ("gone", "studio"), (nil, "spare"), ("removed", nil)] as [(String?, String?)]).map { StartAccount.belongs([work, studio, spare, out], chosen: nil, last: $0.0, rule: .last, anywhere: $0.1) }, ["spare", "gone", "spare", nil])
        same("start, last: a chosen default is still a default", StartAccount.pick([work, studio], chosen: "work", last: nil, rule: .last, anywhere: "studio"), "work")
        same("start, last: when none can, one that is logged in", by([out, spare], last: "gone"), "spare")

        // Who gets which without choosing
        let d = UserDefaults.standard, newcomer = "luar.newcomer", starts = "luar.startsOnLast", traces = ["sidebarPinnedProjects", LauncherDefaults.anywhereKey, "fullDiskAccessCardShown", LuarSettings.Key.skipPermissions.rawValue, LuarSettings.Key.defaultAccount.rawValue, LuarSettings.Key.theme.rawValue]
        let had = ([newcomer, starts, LuarSettings.Key.startRule.rawValue] + traces).map { ($0, d.object(forKey: $0)) }
        defer { for (k, v) in had { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } } }
        func begins(_ about: [String: Any]) -> StartAccount.Rule {
            for (k, _) in had { d.removeObject(forKey: k) }
            for (k, v) in about { d.set(v, forKey: k) }
            LuarSettings.settleNewcomer()
            return LuarSettings.startRule
        }
        if FileManager.default.fileExists(atPath: Paths.support.appendingPathComponent("tabs.json").path) { print("      start: this folder has been used, so nobody is new in it") } else {
            same("start: somebody new, the project's last", begins([:]), .last)
            d.set("work", forKey: LauncherDefaults.anywhereKey); LuarSettings.settleNewcomer()
            same("start: and it stays that after they have used it", LuarSettings.startRule, .last)
            LuarSettings.startRule = .most
            same("start: until they choose otherwise", LuarSettings.startRule, .most)
        }
        same("start: came from the app before, most usage left", begins([newcomer: false]), .most)
        same("start: began before there was a choice, most usage left", begins([newcomer: true]), .most)
        same("start: used without it being written down, most usage left", begins(["sidebarPinnedProjects": ["/demo"]]), .most)
        for (k, _) in had { d.removeObject(forKey: k) }
        LauncherDefaults.setLastAccount("a", for: "/demo/one"); LauncherDefaults.setLastAccount("b", for: "/demo/two", used: false)
        same("start: a pick holds for its project and for no other", [LauncherDefaults.lastAccount(for: "/demo/two"), LauncherDefaults.lastAnywhere], ["b", "a"])
        for p in ["/demo/one", "/demo/two"] { d.removeObject(forKey: "launcherLastAccount." + p) }

        // The box keeps what it was given
        let was = AccountPrefs.defaultAccountId
        defer { AccountPrefs.defaultAccountId = was }
        AccountPrefs.defaultAccountId = nil
        func page(_ n: String, _ left: Int?) -> PageAccount {
            PageAccount(account: Account(index: 1, name: n, dir: URL(fileURLWithPath: "/demo/accounts/" + n), isPrimary: false), crest: "plum", used: AccountRing.unknown, standing: .fine, left: left)
        }
        func rule(_ all: [PageAccount]) -> () -> PageAccount? { { let id = StartAccount.pick(all.map(\.candidate), chosen: AccountPrefs.defaultAccountId); return all.first { $0.id == id } } }
        var h = StartHold()
        let none = [page("a", nil), page("b", nil)], then = [page("a", 20), page("b", 80)], later = [page("a", 90), page("b", 10)]
        same("start: before any number the first", h.account(none, at: "p", rule(none))?.account.name, "a")
        same("start: the first numbers still decide", h.account(then, at: "p", rule(then))?.account.name, "b")
        same("start: and then it stays under the hands", h.account(later, at: "p", rule(later))?.account.name, "b")
        same("start: another project asks again", h.account(later, at: "q", rule(later))?.account.name, "a")
        _ = h.account(then, at: "p", rule(then)); h.letGo()
        same("start: so does a new box", h.account(later, at: "p", rule(later))?.account.name, "a")
        AccountPrefs.defaultAccountId = page("b", nil).id
        same("start: and a default chosen meanwhile", h.account(later, at: "p", rule(later))?.account.name, "b")
    }

    // MARK: Order

    @MainActor
    private static func order() {
        var o = ProjectOrder(own: ["c", "a"])
        same("order: nothing known, the owner's own", o.arrange(["a", "b", "c"]), ["c", "a", "b"])
        o.stamp("a", .sent, at: t0); o.stamp("b", .asked, at: t0.addingTimeInterval(60))
        same("order: most recent first", o.arrange(["a", "b", "c"]), ["b", "a", "c"])
        check("order: an older event changes nothing", !o.stamp("b", .opened, at: t0))
        let split = o.arrange(pinned: ["c", "a"], others: ["a", "b", "d"])
        check("order: pinned are a group of their own", split.pinned == ["a", "c"] && split.others == ["b", "d"], split)
        check("order: output isn't an event", !ProjectOrder.Event.allCases.map(\.rawValue).contains("output"))
        var m = o
        m.moved("b", to: "/new/b")
        same("order: a moved project keeps its place", m.arrange(["a", "/new/b", "c"]), ["/new/b", "a", "c"])
        m = o; m.moved("a", to: "z")
        same("order: and its place in the own order", m.own, ["c", "z"])
        o.drag(group: ["a", "b", "d"], shown: ["c", "b", "a", "d"])
        check("order: a drag starts the own order from what was shown", o.sort == .own && o.arrange(["a", "b", "c", "d"]) == ["c", "a", "b", "d"], o.own)
        o.stamp("d", .sent, at: t0.addingTimeInterval(900))
        same("order: which events don't move", o.arrange(["a", "b", "c", "d"]), ["c", "a", "b", "d"])
        for i in 0..<400 { o.stamp("p\(i)", .sent, at: t0.addingTimeInterval(1000 + Double(i))) }
        check("order: bounded, newest kept", o.stamps.count <= ProjectOrder.mostStamps && o.stamps["p399"] != nil && o.stamps["a"] == nil)

        let id = UUID(), a = session(.idle, id: id)
        func events(_ x: LiveSession?, _ y: LiveSession) -> [ProjectOrder.Event] { ProjectOrder.events(from: x.map { [$0] } ?? [], to: [y]).map(\.event) }
        let working = session(.working, work: .turn, changed: t0.addingTimeInterval(5), id: id)
        same("events: sent", events(a, working), [.sent])
        same("events: finished", events(working, a), [.finished])
        var asks = a; asks.blockedMidTurn = true
        same("events: asked", events(working, asks), [.asked])
        same("events: answered", events(asks, working), [.answered])
        var talk = working; talk.name = "Another title"; talk.agents = [agent("1")]
        same("events: titles, agents and output are none", events(working, talk), [])
        let restored = ProjectOrder.events(from: [], to: [session(.idle, changed: nil, id: id, started: t0.addingTimeInterval(-90_000))])
        check("events: a restored session keeps its own time", restored.count == 1 && restored[0].at == t0.addingTimeInterval(-90_000))

        let domain = "luar.spine.\(getpid())", store = UserDefaults(suiteName: domain)!
        defer { store.removePersistentDomain(forName: domain) }
        store.set(["a": 1.0, "b": 3.0, "c": 2.0], forKey: "projects.recency"); store.set(["a"], forKey: "sidebarProjectOrder")
        var still = ProjectOrderBook(store: store)
        check("book: projects that moved until now stay as they stood", still.sort == .own && still.order.arrange(["a", "b", "c"]) == ["b", "c", "a"], still.order)
        still.happened(.sent, in: "a", at: t0); still.save()
        same("book: and work in one moves none", still.order.arrange(["a", "b", "c", "new"]), ["b", "c", "a", "new"])
        still = ProjectOrderBook(store: store)
        same("book: nor does the next start", still.order.arrange(["a", "b", "c"]), ["b", "c", "a"])
        same("book: a short choice still begins with the latest", still.order.latest(["b", "c", "a"]), ["a", "b", "c"])
        still.sort = .recent
        check("book: who wants the latest first chooses it, for good", ProjectOrderBook(store: store).order.arrange(["a", "b", "c"]) == ["a", "b", "c"], still.order)
        store.removePersistentDomain(forName: domain)
        LuarSettings.setProjectSort(.recent, store)
        let book = ProjectOrderBook(store: store)
        book.happened(.sent, in: "a", at: t0); book.happened(.sent, in: "b", at: t0.addingTimeInterval(1))
        let before = book.drag(group: ["a", "b"], shown: ["b", "a"])
        check("book: dragging switches to the own order", book.sort == .own && book.order.arrange(["a", "b"]) == ["a", "b"])
        book.save()
        let again = ProjectOrderBook(store: store)
        check("book: kept", again.order == book.order, again.order)
        book.undo(before)
        check("book: undone", book.sort == .recent && book.order.arrange(["a", "b"]) == ["b", "a"])
        book.happened(.sent, in: "a", at: Date().addingTimeInterval(1e6))
        check("book: nothing from the future", book.order.stamps["a"]! <= Date().timeIntervalSince1970)
    }

    /// Which projects keep their row (ProjectStays.swift).
    @MainActor private static func stays() {
        let day = ProjectStays.day, t = 2_000_000_000.0
        var s = ProjectStays()
        same("stays: open ones, then the ones brought in", s.rows(open: ["b", "a"], page: nil, held: ["k"], now: t), ["b", "a", "k"])
        same("stays: the last of it closed, its row stays where it was", s.rows(open: ["a"], page: nil, held: ["k"], now: t + 10), ["b", "a", "k"])
        same("stays: all of them closed", s.rows(open: [], page: nil, held: ["k"], now: t + 20), ["b", "a", "k"])
        same("stays: started again, still there", s.rows(open: ["b"], page: nil, held: ["k"], now: t + 30), ["b", "a", "k"])
        same("stays: a page that was only looked at", s.rows(open: [], page: "p", held: ["k"], now: t + 40), ["b", "a", "k", "p"])
        same("stays: and left", s.rows(open: [], page: nil, held: ["k"], now: t + 50), ["b", "a", "k", "p"])
        var u = s
        u.sweep(open: [], stamps: [:], now: t + day - 1); check("stays: not before a day", u.last.count == 3, u.last)
        u.sweep(open: ["b"], stamps: ["p": t + day], now: t + day + 60)
        check("stays: then it goes, but not what is open or in which something happened", Set(u.last.keys) == ["b", "p"], u.last)
        same("stays: the ones brought in never go by themselves", u.rows(open: [], page: nil, held: ["k"], now: t + day + 61), ["b", "k", "p"])
        u = s; u.sweep(open: [], stamps: [:], now: t - 5 * day); check("stays: a clock set back takes nothing", u.last.count == 3)
        u = s; u.remove("a")
        same("stays: removed by hand", u.rows(open: [], page: nil, held: ["k"], now: t + 60), ["b", "k", "p"])
        same("stays: it has a row while one looks at its page", u.rows(open: [], page: "a", held: ["k"], now: t + 70), ["b", "k", "p", "a"])
        same("stays: and none after that", u.rows(open: [], page: nil, held: ["k"], now: t + 80), ["b", "k", "p"])
        var v = u; v.putBack("a", as: s)
        same("stays: Undo, in its place", v.rows(open: [], page: nil, held: ["k"], now: t + 90), ["b", "a", "k", "p"])
        same("stays: something new in it brings it back", u.rows(open: ["a"], page: nil, held: ["k"], now: t + 90), ["b", "k", "p", "a"])
        same("stays: for good", u.rows(open: [], page: nil, held: ["k"], now: t + 95), ["b", "k", "p", "a"])
        v = s; v.moved("a", to: "/new/a"); same("stays: moved, in its place", v.rows(open: [], page: nil, held: ["k"], now: t + 60), ["b", "/new/a", "k", "p"])
        v = s; _ = v.rows(open: ["a"], page: nil, held: [], now: t + 60); check("stays: a project brought in and undone is gone", !v.order.contains("k") && !v.has("k"), v.order)

        let domain = "luar.stays.\(getpid())", store = UserDefaults(suiteName: domain)!, now = Date()
        defer { store.removePersistentDomain(forName: domain) }
        func rows(_ b: StayBook, _ open: [String], unseen: Bool = false, _ after: TimeInterval = 0, stamps: [String: Double] = [:]) -> [String] { b.rows(open: open, page: nil, held: [], stamps: stamps, unseen: unseen, now: now.addingTimeInterval(after)) }
        var book = StayBook(store: store)
        _ = rows(book, ["a", "b"], -3 * day); _ = rows(book, ["b"], -2 * day); book.save()
        book = StayBook(store: store)
        same("stays: kept over a restart", rows(book, ["b"]), ["a", "b"])
        same("stays: never while the window is in front, whatever the clock says", rows(book, ["b"], 5 * day), ["a", "b"])
        same("stays: when nobody looks", rows(book, ["b"], unseen: true, 5 * day + 1), ["b"])
        same("stays: closed after days of rest, its day begins now", rows(book, [], unseen: true, 9 * day), ["b"])
        same("stays: and ends", rows(book, [], unseen: true, 10 * day + 1), [])
        _ = rows(book, ["c"]); _ = book.remove("c"); book.save()
        book = StayBook(store: store)
        same("stays: removed, also after a restart", rows(book, []), [])
        same("stays: a stamp alone gives nobody a row", rows(book, [], stamps: ["z": now.timeIntervalSince1970]), [])
    }

    private static func held() {
        var l = HeldList(["a", "b"])
        check("list: moves when nobody touches it", l.want(["b", "a"]) && l.shown == ["b", "a"])
        check("list: says when nothing changed", !l.want(["b", "a"]))
        _ = l.hold(.pointer, true)
        check("list: held under the pointer", !l.want(["a", "c"]) && l.shown == ["b", "a"] && l.fresh == 1 && l.isGone("b") && !l.isGone("a"))
        _ = l.hold(.menu, true)
        check("list: held until everyone let go", !l.hold(.pointer, false) && l.shown == ["b", "a"])
        check("list: then it moves", l.hold(.menu, false) && l.shown == ["a", "c"] && l.fresh == 0)
        for r in [HeldList<String>.Reason.pointer, .drag, .menu, .keyboard] { var x = HeldList(["a"]); _ = x.hold(r, true); check("list: held by \(r)", !x.want(["b"]) && x.shown == ["a"]) }
        _ = l.hold(.drag, true); l.force(["c", "a"])
        check("list: the owner's own drop shows at once", l.shown == ["c", "a"] && !l.hold(.drag, false))
    }

    // MARK: Faces of projects and accounts

    @MainActor
    private static func choices() {
        check("faces: thirty and ten, all different", Set(Faces.drawings).count == 30 && Set(Faces.crests).count == 10)
        let keys = (0..<30).map { "/code/project\($0)" }
        let first = Faces.fill([:], keys: keys, names: Faces.drawings, seat: Faces.seat)
        same("faces: all different while there are enough", Set(first.values).count, 30)
        let more = Faces.fill(first, keys: keys + ["/code/extra"], names: Faces.drawings, seat: Faces.seat)
        check("faces: a new one shuffles nobody", keys.allSatisfy { more[$0] == first[$0] } && more["/code/extra"] != nil)
        var used = Faces.fill([:], keys: (0..<30).map { "/gone/\($0)" }, names: Faces.drawings, seat: Faces.seat)
        used = Faces.fill(used, keys: ["/now/a", "/now/b", "/now/c"], names: Faces.drawings, seat: { _ in 0 })
        same("faces: those shown together differ first", Set(["/now/a", "/now/b", "/now/c"].map { used[$0]! }).count, 3)
        same("faces: the same name starts in the same place", Faces.seat("Harbor"), Faces.seat("harbor"))
        // A made-up folder, taken out again: these names live in the app's own settings.
        let kites = "/nowhere/Paper-Kites-test", ebb = "/nowhere/Ebb"
        ProjectNames.named("  Paper  Kites ", kites)
        same("names: shown as typed", SessionStore.projectName(kites), "Paper Kites")
        ProjectNames.moved(kites, to: ebb)
        same("names: follow the folder", [SessionStore.projectName(kites), SessionStore.projectName(ebb)], ["Paper-Kites-test", "Paper Kites"])
        ProjectNames.named("Ebb", ebb)
        same("names: the folder's own needs none", ProjectNames.name(ebb), nil)
        same("faces: crests in order", Faces.fill([:], keys: ["1", "2", "3"], names: Faces.crests, seat: { _ in 0 }), ["1": "mountain", "2": "plum", "3": "ginkgo"])
        same("faces: a name that no longer exists is replaced", Faces.fill(["1": "dragon"], keys: ["1"], names: Faces.crests, seat: { _ in 0 }), ["1": "mountain"])

        same("faces: what the name hints at", ["harbor", "clearvoice", "FieldNotes", "docker-capital", "tax-2027", "zed"].map { Faces.hinted(by: $0).first ?? "-" }, ["p-boat", "p-mic", "p-leaf", "-", "p-receipt", "-"])
        let two = Faces.fill(["/b": "p-boat"], keys: ["/a/harbor", "/b"], names: Faces.drawings, seat: { _ in 0 }, hints: { _ in ["p-boat", "p-map"] })
        check("faces: the next hint when the first is taken, and nobody's changes", two["/a/harbor"] == "p-map" && two["/b"] == "p-boat")

        let domain = "luar.spine.faces.\(getpid())", store = UserDefaults(suiteName: domain)!
        defer { store.removePersistentDomain(forName: domain) }
        let f = ProjectFaces(store: store)
        f.ensure(["/a/harbor", "/a/ledger"])
        let harbor = f.drawing(for: "/a/harbor")
        check("faces: kept", ProjectFaces(store: store).drawing(for: "/a/harbor") == harbor && f.drawing(for: "/a/ledger") != harbor)
        f.moved("/a/harbor", to: "/b/harbor")
        same("faces: follows Locate…", f.drawing(for: "/b/harbor"), harbor)
        f.choose("p-star", for: "/b/harbor"); f.choose("nonsense", for: "/b/harbor")
        same("faces: chosen", ProjectFaces(store: store).drawing(for: "/b/harbor"), "p-star")
        check("faces: New project is offered one nobody has", ![f.drawing(for: "/b/harbor"), f.drawing(for: "/a/ledger")].contains(f.suggestion(for: "new")))
    }

    // MARK: What ran

    @MainActor
    private static func runLog(_ dir: String) {
        let midnight = t0, path = dir + "/s1.jsonl"
        var s = Script(midnight.addingTimeInterval(-3600))
        s.you("yesterday"); s.call("old", "Bash", ["command": "npm run old"]); s.result("old")
        for i in 0..<300 { s.call("o\(i)", "Read", ["file_path": "/x"]); s.result("o\(i)", String(repeating: "y", count: 4000), after: 0.1) }
        s.at = midnight.addingTimeInterval(60)
        s.you("today")
        s.call("t", "Bash", ["command": "npm test -- statements", "description": "Run the statement tests"]); s.result("t", "Tests  21 passed (21)", ["stdout": "", "interrupted": false], after: 3)
        s.call("f", "Bash", ["command": "xcodebuild -scheme Fieldnotes build"]); s.result("f", "Exit code 65\n** BUILD FAILED **", error: true, after: 41)
        s.call("big", "Read", ["file_path": "/img.png"]); s.result("big", String(repeating: "z", count: 900_000))
        s.call("no", "Bash", ["command": "rm -rf build"]); s.result("no", "The user doesn't want to proceed with this tool use.", error: true)
        s.call("hid", "Bash", ["command": "npm test | tail -1"]); s.result("hid", "1 failed", ["hiddenRunFailure": "tests"])
        s.call("bg", "Bash", ["command": "npm run compare-totals", "run_in_background": true, "description": "Compare totals"])
        s.result("bg", "Command running in background with ID: b11111111. Output is being written to: /tmp/x/tasks/b11111111.output", ["backgroundTaskId": "b11111111"])
        s.note("b11111111", "failed", "\"Compare totals\" failed with exit code 3", after: 120)
        s.note("b11111111", "failed", "\"Compare totals\" failed with exit code 3", queued: false, after: 30)
        s.call("dev", "Bash", ["command": "npm run dev", "run_in_background": true]); s.result("dev", "Command running in background with ID: b22222222.", ["backgroundTaskId": "b22222222"])
        s.call("cut", "Bash", ["command": "npm run compare-again", "run_in_background": true]); s.result("cut", "Command running in background with ID: b33333333.", ["backgroundTaskId": "b33333333"])
        s.note("b33333333", "failed", "\"Compare again\" failed with exit code 144")
        s.call("long", "Bash", ["command": "rg foo", "description": "Search for foo"]); s.result("long", "Output too large", ["persistedOutputPath": "/tmp/x/tool-results/a.txt"])
        s.call("now", "Bash", ["command": "sleep 100"])
        fm.createFile(atPath: path, contents: s.data)

        let f = RunLogFile(path: path, session: "s1", subagent: false, since: midnight)
        f.readBack()
        func get(_ id: String, alive: Bool = true) -> Ran? { f.entries(alive: alive).first { $0.id == id } }
        same("ran: ended by a plain kill is stopped, not failed", get("cut")?.result, .stopped)
        same("ran: today's commands, not the refused one or yesterday's", Set(f.entries(alive: true).map(\.id)), ["t", "f", "hid", "bg", "cut", "dev", "long", "now"])
        let size = UInt64(s.data.count)
        check("ran: stops at midnight", size > 2_000_000 && f.bytesRead < size - 700_000, "\(f.bytesRead) of \(size)")
        check("ran: passed", get("t")?.result == .passed && get("t")?.what == "Run the statement tests" && get("t")?.tookText == "3s", get("t") as Any)
        check("ran: failed", get("f")?.result == .failed(65) && get("f")?.what == "Build" && get("f")?.tookText == "41s", get("f") as Any)
        same("ran: a failure a pipe hid", get("hid")?.result, .failed(nil))
        check("ran: in the background, when it ended", get("bg")?.result == .failed(3) && get("bg")?.background == true && (get("bg")?.took ?? 0) == 121 && get("bg")?.output == .file("/tmp/x/tasks/b11111111.output"), get("bg") as Any)
        same("ran: still running", get("dev")?.result, .running)
        same("ran: unless its session is over", get("now", alive: false)?.result, .stopped)
        check("ran: which are worth a line", get("t")!.isNotable && get("dev")!.isNotable && !get("long")!.isNotable && !get("now")!.isNotable)
        same("ran: a long output's own file", get("long")?.output, .file("/tmp/x/tool-results/a.txt"))
        same("ran: its output on demand", RunLog.readOutput(get("f")!.output), ["Exit code 65", "** BUILD FAILED **"])

        // The same from any chunk border: a file whose lines are all odd lengths, read forwards in pieces.
        let grown = dir + "/s2.jsonl"
        fm.createFile(atPath: grown, contents: Data())
        let g = RunLogFile(path: grown, session: "s1", subagent: false, since: midnight)
        g.readBack()
        let all = s.data
        var at = 0, step = 1
        let h = FileHandle(forWritingAtPath: grown)!
        while at < all.count { let to = min(all.count, at + step); h.write(all[at..<to]); _ = g.readOn(); at = to; step = min(step * 3 + 7, 300_000) }
        try? h.close()
        func strip(_ r: [Ran]) -> [Ran] { r.map { var x = $0; if case .transcript(_, let o, let l) = x.output { x.output = .transcript(path: "", offset: o, length: l) }; return x }.sorted { $0.id < $1.id } }
        check("ran: reading on gives what reading back gives", strip(g.entries(alive: true)) == strip(f.entries(alive: true)))

        // A project folder: two sessions, one forked from the other, and a subagent.
        let root = dir + "/project"
        try? fm.createDirectory(atPath: root + "/s1/subagents", withIntermediateDirectories: true)
        fm.createFile(atPath: root + "/s1.jsonl", contents: s.data); fm.createFile(atPath: root + "/s9.jsonl", contents: s.data)
        var sub = Script(midnight.addingTimeInterval(500), side: true)
        sub.call("sub", "Bash", ["command": "cargo test"]); sub.result("sub", "test result: ok. 4 passed; 0 failed")
        fm.createFile(atPath: root + "/s1/subagents/agent-a1.jsonl", contents: sub.data)
        fm.createFile(atPath: root + "/s0.jsonl", contents: Data("not from today\n".utf8))
        for f in ["/s1.jsonl", "/s9.jsonl", "/s1/subagents/agent-a1.jsonl"] { try? fm.setAttributes([.modificationDate: midnight.addingTimeInterval(900)], ofItemAtPath: root + f) }
        let w = RunLog.Worker(dirs: [root], since: midnight)
        let list = w.read(nil, alive: ["s1"])
        check("ran: a fork's copies count once", list.count == 9, list.count)
        same("ran: subagents' commands are the session's", list.first { $0.id == "sub" }?.source, .claude(session: "s1", subagent: true))

        let tab = UUID()
        func block(_ id: Int, _ c: String, exit: Int32?, done: Bool = true) -> CommandBlock {
            CommandBlock(id: id, command: c, cwd: nil, promptRow: 0, outputStartRow: 0, endRow: nil, exitCode: exit, startedAt: t0.addingTimeInterval(10), finishedAt: done ? t0.addingTimeInterval(12.4) : nil)
        }
        let sh = RunLog.shell([block(1, "make", exit: 2), block(2, "npm run dev", exit: 130), block(3, "npm run dev", exit: nil, done: false), block(4, " ", exit: 0)], tab: tab, since: midnight)
        check("ran: shells", sh.map(\.result) == [.failed(2), .stopped, .running] && sh[0].what == "Build" && sh[0].tookText == "2s" && sh[0].output == .terminal(tab: tab, block: 1), sh)
        check("ran: not yesterday's", RunLog.shell([block(1, "make", exit: 0)], tab: tab, since: t0.addingTimeInterval(60)).isEmpty)
    }

    // MARK: Servers

    private static func servers() {
        let tab = UUID(), sh = UUID()
        func input(_ t: UUID, claude: pid_t?, shell: pid_t, front: (String, Date)? = nil) -> ServedInput {
            ServedInput(task: TaskSessionInput(tabId: t, name: "s", shellPid: shell, claudePid: claude, transcriptPath: nil, isClaude: claude != nil), project: "/p", front: front.map { ($0.0, $0.1) })
        }
        // claude 10 → shell 20 → npm 21 → node 22 (5173) · shell 30 → sleep · mcp 40 (9000) ; zsh 50 → npm 51 → node 52 (5174, 24678)
        let parents: [pid_t: pid_t] = [10: 5, 20: 10, 21: 20, 22: 21, 30: 10, 31: 30, 40: 10, 50: 5, 51: 50, 52: 51]
        let table = ServedList.Table(parent: { parents[$0] }, child: { p in parents.filter { $0.value == p }.map(\.key).max() }, start: { Double($0) }, command: { "tool-server --\($0)" }, memory: { UInt64($0) * 1000 })
        func port(_ n: UInt16, _ pid: pid_t, _ t: UUID, _ a: [String] = ["127.0.0.1"]) -> TaskPort { TaskPort(port: n, addresses: a, pid: pid, process: "node", tabId: t, sessionName: "s") }
        func task(_ id: String, _ c: String, _ pid: pid_t) -> BgTask { BgTask(id: id, command: c, label: nil, outputPath: "/tmp/\(id).output", startedAt: t0, endedAt: nil, state: .running, pid: pid, pidStart: Double(pid), tabId: tab, sessionName: "s") }
        let scan = TasksScan(tasks: [task("b1", "npm run dev", 20), task("b2", "npm run worker", 30)], ports: [port(5173, 22, tab), port(9000, 40, tab), port(5174, 52, sh, ["::1"]), port(24678, 52, sh)])
        let list = ServedList.read(scan, inputs: [input(tab, claude: 10, shell: 5), input(sh, claude: nil, shell: 50, front: ("npm run storybook", t0))], table: table, now: t0)
        let dev = list.first { $0.task == "b1" }, worker = list.first { $0.task == "b2" }, stray = list.first { $0.kind == .stray }, story = list.first { $0.tab == sh }
        same("servers: all four", list.count, 4)
        check("servers: Claude's", dev?.kind == .server && dev?.name == "Dev server" && dev?.address == "localhost:5173" && dev?.pid == 22 && dev?.memory == 20_000 && dev?.starter == .claude && dev?.canRestart == false && dev?.output == "/tmp/b1.output", dev as Any)
        check("servers: a command without a port", worker?.kind == .command && worker?.name == "Worker" && worker?.address == nil && worker?.pid == 30, worker as Any)
        check("servers: a tool server nobody asked for", stray?.port == 9000 && stray?.pid == 40 && stray?.isBroken == false, stray as Any)
        check("servers: one in a shell", story?.name == "Storybook" && story?.ports == [5174, 24678] && story?.starter == .shell && story?.startedAt == t0 && story?.canRestart == true, story as Any)
        func front(_ c: String, _ ago: Double) -> Int { ServedList.read(TasksScan(), inputs: [input(sh, claude: nil, shell: 50, front: (c, t0.addingTimeInterval(-ago)))], table: table, now: t0).count }
        check("servers: a long command in a shell, not an editor", front("npm run worker", 60) == 1 && front("npm run worker", 5) == 0 && front("vim a", 6000) == 0 && front("npm run dev", 1) == 1)
        let test = ServedList.read(TasksScan(tasks: [task("b3", "npx playwright test", 20)], ports: [port(9323, 22, tab)]), inputs: [input(tab, claude: 10, shell: 5)], table: table, now: t0)
        check("servers: a test run with a port is not a server", test.count == 1 && test[0].kind == .command && test[0].port == 9323)
        var early = table
        early.command = { $0 == 10 ? "claude --settings x" : "tool-server --\($0)" }
        let first = ServedList.read(TasksScan(ports: [port(60000, 10, tab), port(9000, 40, tab), port(5174, 52, sh)]), inputs: [input(tab, claude: nil, shell: 5), input(sh, claude: nil, shell: 50)], table: early, now: t0)
        check("servers: Claude's own ports before it is known to be Claude", first.count == 1 && first[0].tab == sh, first)
        check("servers: addresses", ServedList.address(port(80, 1, tab, ["192.168.1.4"])) == "192.168.1.4:80" && ServedList.address(port(80, 1, tab, ["fe80::1"])) == "[fe80::1]:80" && ServedList.address(port(80, 1, tab, ["all interfaces"])) == "localhost:80")
    }

    private static func endings(_ dir: String) {
        func judge(_ f: (inout ServedList.Ending) -> Void) -> Bool { var e = ServedList.Ending(); f(&e); return ServedList.byItself(e) }
        check("ending: by itself", judge { _ in } && judge { $0.exit = 1 } && judge { $0.note = "failed"; $0.noteExit = 1 } && judge { $0.note = "failed" })
        check("ending: by you", !judge { $0.asked = true } && !judge { $0.tabGone = true } && !judge { $0.exit = 130 } && !judge { $0.exit = 0 })
        check("ending: by Claude, or simply over", !judge { $0.note = "killed" } && !judge { $0.note = "completed"; $0.noteExit = 0 } && !judge { $0.note = "failed"; $0.noteExit = 143 } && !judge { $0.note = "failed"; $0.noteExit = 144 })
        func served(_ id: String, _ pid: pid_t) -> Served { Served(id: id, project: "/p", kind: .server, name: "Dev server", command: "npm run dev", port: 5173, startedAt: t0, memory: 5, starter: .claude, tab: UUID(), sessionName: "s", pid: pid, pidStart: 1) }
        let up = served("a", 9)
        var down = ServedList.merge([up], [], ending: { _ in .init() }, now: t0)
        check("ending: a server that stopped is remembered", down.count == 1 && down[0].isBroken && down[0].state == .stopped(at: t0, byItself: true) && down[0].memory == 0)
        same("ending: still, after another look", ServedList.merge(down, [], ending: { _ in .init() }, now: t0.addingTimeInterval(60)).count, 1)
        same("ending: until its tab is closed", ServedList.merge(down, [], ending: { _ in .init(tabGone: true) }, now: t0.addingTimeInterval(60)).count, 0)
        var shut = up; shut.kind = .command; shut.port = nil
        let lost = ServedList.merge([up], [shut], ending: { _ in .init() }, now: t0)
        check("ending: a port that closed may open again", lost.count == 1 && lost[0].isUp && lost[0].kind == .server && lost[0].portLostAt == t0, lost)
        check("ending: or not", ServedList.merge(lost, [shut], ending: { _ in .init() }, now: t0.addingTimeInterval(6))[0].isBroken && ServedList.merge(lost, [up], ending: { _ in .init() }, now: t0.addingTimeInterval(6)) == [up])
        same("ending: not for ever", ServedList.merge(down, [], ending: { _ in .init() }, now: t0.addingTimeInterval(90_000)).count, 0)
        var again = served("b", 11)
        down = ServedList.merge(down, [again], ending: { _ in .init() }, now: t0)
        check("ending: started again, forgotten", down == [again])
        again.command = "vite"; again.name = "x"
        check("ending: or the same port is back", ServedList.merge([up], [again], ending: { _ in .init() }, now: t0) == [again])
        same("ending: one you stopped just goes", ServedList.merge([up], [], ending: { _ in .init(asked: true) }, now: t0).count, 0)
        var cmd = up; cmd.kind = .command
        same("ending: a command that ends is in What ran", ServedList.merge([cmd], [], ending: { _ in .init() }, now: t0).count, 0)

        var s = Script(); s.note("b1", "killed", "stopped"); s.note("b2", "failed", "x failed with exit code 7")
        let path = dir + "/notes.jsonl"
        fm.createFile(atPath: path, contents: s.data)
        check("ending: Claude's word on it", ServerWatch.note("b1", in: path)?.status == "killed" && ServerWatch.note("b2", in: path)?.exit == 7 && ServerWatch.note("b3", in: path) == nil)
    }
}

// MARK: - For real

extension DataSpineSelfTest {
    /// Runs the main queue until `done`, or for `seconds`.
    @MainActor
    fileprivate static func wait(_ seconds: Double, until done: () -> Bool = { false }) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if done() { return true }; RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return done()
    }

    /// Everything together: a made-up account folder, a `sleep` standing in for Claude, and Claude's own files written
    /// step by step, as SessionStore and DataSpine would see them.
    @MainActor
    fileprivate static func whole(_ dir: String) {
        let root = dir + "/account", project = "/nowhere/harbor", id = "11111111-2222-3333-4444-555555555555"
        let folder = root + "/projects/" + ProjectPaths.encode(project)
        for d in [root + "/sessions", folder] { try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
        try? Data("{\"hasCompletedOnboarding\":true}".utf8).write(to: URL(fileURLWithPath: root + "/.claude.json"))
        TurnSnapshots.baseOverride = dir + "/copies"
        let domain = "luar.spine.whole.\(getpid())", settings = UserDefaults(suiteName: domain)!
        defer { settings.removePersistentDomain(forName: domain) }
        let claude = Process()
        claude.executableURL = URL(fileURLWithPath: "/bin/sleep"); claude.arguments = ["120"]
        try? claude.run()
        defer { claude.terminate() }
        let pid = claude.processIdentifier
        func status(_ s: String, _ waiting: String? = nil, ago: Double = 0) {
            let now = (Date().timeIntervalSince1970 - ago) * 1000
            var o: [String: Any] = ["pid": pid, "sessionId": id, "cwd": project, "startedAt": now - 5000, "status": s, "updatedAt": now, "statusUpdatedAt": now, "name": "Queue uploads", "nameSource": "user"]
            o["waitingFor"] = waiting
            try? Script.data(o).write(to: URL(fileURLWithPath: root + "/sessions/\(pid).json"), options: .atomic)
        }
        var s = Script(Date())
        let transcript = folder + "/\(id).jsonl"
        func write() { try? s.data.write(to: URL(fileURLWithPath: transcript)) }

        let store = SessionStore(accounts: [Account(index: 2, name: "test", dir: URL(fileURLWithPath: root), isPrimary: false)])
        let spine = DataSpine.start(sessions: store, store: nil, tabs: nil, settings: settings)
        check("whole: nothing open, nothing wanted", spine.faces.isEmpty && spine.wantsYou == 0)
        _ = wait(1.5)   // its watch on the sessions folder starts off the main thread
        let tab = UUID()
        store.register(tabId: tab, shellPid: pid, account: store.accounts[0], cwd: project, kind: .claude)
        spine.feeds.setShown(true)
        s.you("Queue uploads"); s.call("a", "Read", ["file_path": "/p/queue.ts"]); write(); status("busy")
        check("whole: working, with its line", wait(6) { spine.face(tab)?.state == .working && spine.face(tab)?.line == "Reading queue.ts" }, spine.faces)
        same("whole: one watch", spine.feeds.watching(), 1)
        let h = FileHandle(forWritingAtPath: transcript)!
        h.seekToEndOfFile()
        var more = Script(Date())
        more.result("a"); more.call("b", "Edit", ["file_path": "/p/queue.ts"]); more.result("b"); more.call("c", "Bash", ["command": "npm run e2e", "description": "Run the browser tests"])
        h.write(more.data); try? h.close()
        check("whole: follows what is added", wait(3) { spine.face(tab)?.line == "Running the browser tests" }, spine.faces)
        status("waiting", "permission prompt")
        check("whole: needs you, with the command's words", wait(5) { spine.face(tab)?.state == .needs && spine.face(tab)?.line == "Wants to run the browser tests" } && spine.wantsYou == 1, spine.faces)
        same("whole: and is no longer watched", spine.feeds.watching(), 0)
        check("whole: the project's lantern", spine.standing(of: project) == .wants)
        check("whole: no Allow without the screen", spine.askedCommand(tab) == nil)
        status("busy")   // you said yes, in the terminal
        check("whole: answered", wait(4) { spine.face(tab)?.state == .working && spine.wantsYou == 0 }, spine.faces)
        s.lines += more.lines; s.at = Date(); s.result("c", "9 passed"); s.says("It passes."); write(); status("idle")
        check("whole: done while you were away", wait(5) { spine.face(tab)?.state == .done && spine.face(tab)?.line == "Edited 1 file, all tests pass" } && spine.wantsYou == 0, spine.faces)
        store.setFocusedTab(tab)
        check("whole: seen", wait(3) { spine.face(tab)?.state == .seen }, spine.faces)
        check("whole: its project was worked on", abs((spine.order.order.stamps[project] ?? 0) - Date().timeIntervalSince1970) < 30)
        store.setFocusedTab(nil)
        s.at = Date(); s.you("Go on"); s.fails("server_error", "API Error: Connection lost mid-response"); write(); status("busy")
        _ = wait(1); status("idle")
        check("whole: stopped", wait(5) { spine.face(tab)?.state == .stopped } && spine.wantsYou == 1, spine.faces)
        store.unregister(tabId: tab)
        check("whole: closed", wait(3) { spine.faces.isEmpty } && spine.wantsYou == 0 && spine.feeds.watching() == 0)

        // The app was started again: a session at rest is as old as its end, not as its start.
        s.at = Date().addingTimeInterval(-601); s.you("Say hi"); s.says("Hi."); write(); status("idle", ago: 600)
        _ = wait(1)
        let back = UUID()
        store.register(tabId: back, shellPid: pid, account: store.accounts[0], cwd: project, kind: .claude)
        func age() -> Double { spine.face(back).map { Date().timeIntervalSince($0.since) } ?? -1 }
        check("whole: after a restart, as old as its end", wait(5) { abs(age() - 600) < 15 }, age())
        // /model and the like: a dialog over a session at rest is no news, neither open nor closed again.
        status("waiting", "dialog open"); _ = wait(1.5)
        let open = age()
        status("idle"); _ = wait(1.5)
        check("whole: a dialog doesn't make it younger", abs(open - 600) < 20 && abs(age() - 600) < 20 && spine.wantsYou == 0, [open, age()])
        // A question that the terminal itself reported first, answered with Esc: something happened, and it was read again.
        s.at = Date(); s.you("Run it"); s.call("q", "Bash", ["command": "touch a", "description": "Create a"]); write(); status("busy")
        _ = wait(1); store.noteStatus(tabId: back, state: .waiting)
        check("whole: asked", wait(4) { spine.face(back)?.state == .needs }, spine.faces)
        s.at = Date(); s.result("q", "The user doesn't want to proceed with this tool use.", error: true); s.row("user", [["type": "text", "text": "[Request interrupted by user for tool use]"]], after: 0); write()
        status("idle")
        check("whole: refused is not finished", wait(5) { spine.face(back)?.line == SessionFace.stoppedByYou } && age() < 15, spine.faces)
        store.unregister(tabId: back)
    }

    /// A listener of this test's own (`nc` under `sh`): found, its end noticed without looking again, and stopped.
    @MainActor
    fileprivate static func realServer() {
        func start(_ port: Int) -> Process {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            // The shell, a command in front of it, and that command's listener. The command outlives its listener.
            p.arguments = ["-c", "/bin/sh -c '/usr/bin/nc -l 127.0.0.1 \(port); /bin/sleep 60; exit 0'; /bin/sleep 90"]
            p.standardError = FileHandle.nullDevice
            p.standardInput = Pipe()
            try? p.run()
            return p
        }
        let port = 40_000 + Int(getpid() % 9000), tab = UUID(), first = start(port)
        var shell = first
        defer { for p in [first, shell] where p.isRunning { for c in ProcessStats.tree(p.processIdentifier, in: ProcessStats.table()) { kill(c.proc.pid, SIGKILL) } } }
        let w = ServerWatch()
        var front = true
        w.inputs = { [ServedInput(task: TaskSessionInput(tabId: tab, name: "s", shellPid: shell.processIdentifier, claudePid: nil, transcriptPath: nil, isClaude: false), project: "/p", front: front ? ("npm run dev", Date()) : nil)] }
        w.lookForStart()
        check("real: found on its port", wait(6) { w.all.first?.address == "localhost:\(port)" }, w.all)
        let engine = TasksEngine(), listener = ProcessStats.tree(shell.processIdentifier, in: ProcessStats.table()).map(\.proc.pid).first { !ProcessStats.listeners($0).isEmpty }
        func ports(_ claude: pid_t?) -> Int { engine.queue.sync { engine.scan([TaskSessionInput(tabId: tab, name: "s", shellPid: shell.processIdentifier, claudePid: claude, transcriptPath: nil, isClaude: false)]) }.ports.count }
        check("real: Claude's own port is not a server", ports(nil) == 1 && ports(listener) == 0, [ports(nil), ports(listener)])
        check("real: with its memory", (w.all.first?.memory ?? 0) > 100_000, w.all.first?.memory as Any)
        _ = wait(13)   // the two later looks pass
        let looks = w.looks
        _ = wait(3)
        check("real: no looking while it runs", w.looks == looks && w.waitingOn == 1, w.looks - looks)
        if let pid = w.all.first?.pid { kill(pid, SIGTERM) }
        _ = wait(3)
        check("real: it may be restarting itself", w.broken(in: "/p") == nil && w.all.first?.portLostAt != nil, w.all)
        check("real: its end is noticed", wait(10) { w.broken(in: "/p") != nil }, w.all)
        check("real: and nothing is waited on any more", w.waitingOn == 0)
        shell = start(port + 1)
        w.look()
        check("real: started again, no longer broken", wait(8) { if w.all.first?.port != UInt16(port + 1) { w.look() }; return w.all.first?.port == UInt16(port + 1) } && w.broken(in: "/p") == nil, w.all)
        var error: TaskKillError?, answered = false
        if let id = w.all.first?.id { w.stop(id) { error = $0; answered = true; front = false } }
        check("real: stopped by you, not broken", wait(8) { answered && w.all.isEmpty } && error == nil && w.broken(in: "/p") == nil, w.all)
    }

    /// Twenty sessions said to be working in a window on screen, their files still: what it costs to watch them.
    @MainActor
    fileprivate static func idle(_ dir: String) {
        let feeds = SessionFeeds()
        var s = Script(); s.you("x"); s.call("a", "Read", ["file_path": "/p/a.ts"])
        let list = (0..<20).map { i -> LiveSession in
            let path = dir + "/idle\(i).jsonl"
            FileManager.default.createFile(atPath: path, contents: s.data)
            var l = session(.working, work: .turn)
            l.transcriptPath = path
            return l
        }
        func used() -> (cpu: Double, wakes: UInt64) {
            var info = rusage_info_v2()
            _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0) } }
            var r = rusage(); getrusage(RUSAGE_SELF, &r)
            func sec(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
            return (sec(r.ru_utime) + sec(r.ru_stime), info.ri_pkg_idle_wkups + info.ri_interrupt_wkups)
        }
        feeds.sync(list)
        check("idle: closed, nothing is watched", wait(3) { feeds.reading(list[19].id) != nil || true } && feeds.watching() == 0)
        feeds.setShown(true)
        check("idle: shown, every working session is", wait(3) { feeds.reading(list[19].id)?.doing == "Reading a.ts" } && feeds.watching() == 20, feeds.watching())
        check("idle: no steps unless asked", feeds.reading(list[0].id)?.steps.isEmpty == true)
        feeds.askSteps(list[0].id)
        check("idle: steps when asked", feeds.reading(list[0].id)?.steps.count == 1)
        feeds.doneWithSteps(list[0].id)
        var told = 0
        feeds.onChange = { _ in told += 1 }
        Thread.sleep(forTimeInterval: 2)
        let a = used()
        Thread.sleep(forTimeInterval: 10)   // the main thread sleeps; whatever runs is ours
        let b = used()
        let cpu = (b.cpu - a.cpu) * 1000, wakes = b.wakes - a.wakes
        print("{\"measure\":\"idle, 20 watched, 10 s\",\"cpuMs\":\((cpu * 100).rounded() / 100),\"wakeups\":\(wakes)}")
        check("idle: costs nothing", cpu < 5 && wakes < 20 && told == 0, "\(cpu) ms, \(wakes) wakeups")
        var still = list
        for i in still.indices { still[i].status = .idle; still[i].work = .none; still[i].statusChangedAt = Date() }
        feeds.sync(still)
        check("idle: turns over, nothing is watched", feeds.watching() == 0)
        feeds.setShown(false)
        _ = wait(1.5)
    }

    /// `--term-selftest spine-measure [project folder]`: how long the readers take on this Mac's own transcripts and
    /// processes. Reads only, and prints numbers only: no names, paths, commands or text.
    @MainActor
    static func measure(_ project: String?) -> Bool {
        func ms(_ body: () -> Void) -> Double { let t = DispatchTime.now().uptimeNanoseconds; body(); return (Double(DispatchTime.now().uptimeNanoseconds - t) / 1e4).rounded() / 100 }
        let accounts = AccountDiscovery.discover()
        let week = Date().addingTimeInterval(-7 * 86_400)
        var files: [(String, Int)] = []
        for a in accounts {
            guard let walk = FileManager.default.enumerator(at: a.dir.appendingPathComponent("projects"), includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { continue }
            for case let u as URL in walk where u.pathExtension == "jsonl" && !u.path.contains("/subagents/") {
                guard let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]), v.contentModificationDate ?? .distantPast > week else { continue }
                files.append((u.path, v.fileSize ?? 0))
            }
        }
        var times: [Double] = [], ends: [String: Int] = [:], read: UInt64 = 0
        for (p, _) in files {
            let t = TranscriptTail(path: p)
            times.append(ms { t.update() })
            read = max(read, t.bytesRead)
            let r = t.parser.reading
            let end: String = switch r.ended { case .finished(let s): s == nil ? "finished, no line" : "finished"; case .interrupted: "interrupted"; case .stopped: "stopped"; case nil: r.doing == nil ? "nothing known" : "under way" }
            ends[end, default: 0] += 1
        }
        times.sort()
        print("tails: \(files.count) transcripts, \(files.reduce(0) { $0 + $1.1 } >> 20) MB in all; median \(times.isEmpty ? 0 : times[times.count / 2]) ms, worst \(times.last ?? 0) ms, most read \(read >> 10) KB; \(ends.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")

        if let project {
            let dirs = accounts.map { $0.dir.appendingPathComponent("projects/" + ProjectPaths.encode(project)).path }
            let w = RunLog.Worker(dirs: dirs, since: Calendar.current.startOfDay(for: Date()))
            var list: [Ran] = []
            let cold = ms { list = w.read(nil, alive: []) }
            let bytes = w.bytesRead, warm = ms { list = w.read(nil, alive: []) }
            let by = Dictionary(grouping: list) { r -> String in switch r.result { case .running: "running"; case .passed: "passed"; case .failed: "failed"; case .stopped: "stopped" } }.mapValues(\.count)
            print("what ran today: \(list.count) commands, \(list.filter(\.isNotable).count) worth a line, \(by.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")); first read \(cold) ms for \(bytes >> 20) MB, again \(warm) ms")
        }

        var inputs: [TaskSessionInput] = []
        for a in accounts { for s in SessionReader.read(a) { inputs.append(TaskSessionInput(tabId: UUID(), name: "", shellPid: 0, claudePid: s.pid, transcriptPath: nil, isClaude: true)) } }
        let engine = TasksEngine()
        var scan = TasksScan()
        let look = ms { scan = engine.scan(inputs, processesOnly: true) }
        print("servers: one look at \(inputs.count) sessions \(look) ms; \(scan.tasks.count) commands in the background, \(scan.ports.count) ports")
        return true
    }
}

private extension DataSpineSelfTest.Script {
    /// Read from the middle of the turn.
    func parsedLate() -> FeedParser {
        var p = FeedParser(sidechain: side, fromStart: false)
        for l in lines.dropFirst(3) { p.line(Self.data(l)) }
        return p
    }
}
#endif
