#if !MOCHI_LEAN
import AppKit

/// The side panel off screen, on the window's paper, with a stand-in session: a real folder with a real git repository
/// and a real transcript, written for the picture and thrown away after it.
///
///     MOCHI_LOOK=akari .build/debug/Luar --component-png panel <file.png> [--page details|diff|files|preview|tasks|pr]
///         [--light] [--width 518] [--height 884] [--state working|needs|done|idle|ended|shell] [--busy] [--empty]
///         [--where plain|bare|gone|waits|detached|elsewhere: the folder without git, without files, deleted, not trusted, off its branch, kept on another server]
///         [--file docs/release-2.4.md | --add <picture, film … copied into its docs>] [--answer] [--line 12] [--open <step or folder>] [--find words] [--wide] [--draw]
///
/// The picture is the window server's own (`--draw`: what draw(_:) paints), so shadows, washes and lanterns are in it.
@MainActor enum PanelPreview {
    static func run(to path: String, _ args: [String]) {
        guard Look.akari else { print("run it with MOCHI_LOOK=akari"); exit(2) }
        func value(_ n: String) -> String? { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let page = value("--page") ?? "details", dark = !args.contains("--light")
        let size = NSSize(width: Double(value("--width") ?? "518") ?? 518, height: Double(value("--height") ?? "884") ?? 884)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if !args.contains("--draw") { MOverlayPaint.forceDraw = false }
        let sample = PanelSample(state: value("--state") ?? "working", busy: args.contains("--busy"), empty: args.contains("--empty"))
        defer { sample.remove() }
        if let w = value("--where") { sample.turn(into: w) }

        let gap: CGFloat = 16
        let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: size.width + gap * 2, height: size.height + gap * 2), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = app.appearance
        window.backgroundColor = DT.desk
        let desk = MDesk(frame: NSRect(origin: .zero, size: window.frame.size)), paper = MPaper(lift: .sheet, fill: .sheet)
        window.contentView = desk
        paper.frame = desk.bounds.insetBy(dx: gap, dy: gap)
        desk.addSubview(paper)

        let panel = SidePanelController()
        panel.register(PanelPages.all(changed: { _ in sample.isEmpty ? nil : .number(3) }))
        panel.isWide = args.contains("--wide")
        panel.view.frame = paper.bounds
        paper.addSubview(panel.view)
        OpenRouter.showFile = { url, line in (panel.show("preview") as? PreviewPage)?.open(url, line: line) }
        window.orderFrontRegardless()
        panel.show(page)
        panel.setContext(sample.context)
        panel.setVisible(true)
        panel.show(page)
        if args.contains("--answer"), let t = sample.answerTranscript() { RenderedAnswers.shared.follow(tabId: sample.context.tabId, transcript: t, cwd: sample.root, active: true) }
        if let f = value("--add") {
            let from = URL(fileURLWithPath: f), to = URL(fileURLWithPath: sample.root + "/docs/" + from.lastPathComponent)
            try? FileManager.default.copyItem(at: from, to: to)
            OpenRouter.showFile?(to, nil)
        }
        if let f = value("--file") { OpenRouter.showFile?(URL(fileURLWithPath: sample.root + "/" + f), value("--line").flatMap(Int.init)) }
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        #if DEBUG
        if args.contains("--check-wide") { PanelWideChecks.run(panel, sample, window, wait); print(PanelChecks.failed == 0 ? "all good" : "\(PanelChecks.failed) failed"); sample.remove(); exit(PanelChecks.failed == 0 ? 0 : 1) }
        if args.contains("--check-empty") { PanelEmptyChecks.run(panel, sample, window, wait) }
        #endif
        if args.contains("--check") { PanelChecks.run(panel, sample, window, wait); sample.remove(); exit(PanelChecks.failed == 0 ? 0 : 1) }
        wait(1.6)
        (panel.page(page) as? PanelPosable)?.pose(open: value("--open"), find: value("--find"))
        wait(Double(value("--settle") ?? "1") ?? 1)
        panel.view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        wait(0.3)
        let shot: Data?
        if args.contains("--draw") {
            let rep = desk.bitmapImageRepForCachingDisplay(in: desk.bounds)!
            desk.cacheDisplay(in: desk.bounds, to: rep)
            shot = rep.representation(using: .png, properties: [:])
        } else {
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { print("no capture"); exit(1) }
            shot = unsafeBitCast(f, to: Capture.self)(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue()
                .cropping(to: CGRect(x: 0, y: 0, width: 1e5, height: 1e5)).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        }
        panel.setVisible(false)
        sample.remove()
        guard let shot, (try? shot.write(to: URL(fileURLWithPath: path))) != nil else { print("no picture"); exit(1) }
        print(path)
        exit(0)
    }
}

/// `--check --running`: the panel's own moves with the sample session, in a window nobody sees.
@MainActor enum PanelChecks {
    static var failed = 0
    static func check(_ name: String, _ ok: Bool, _ why: Any = "") { if !ok { failed += 1 }; print(ok ? "ok    \(name)" : "FAIL  \(name) \(why)") }

    static func run(_ panel: SidePanelController, _ sample: PanelSample, _ window: NSWindow, _ wait: (Double) -> Void) {
        func all<V: NSView>(_ v: NSView, _ t: V.Type) -> [V] { v.subviews.flatMap { all($0, t) + (($0 as? V).map { [$0] } ?? []) } }
        check("the tabs and the keys have one order", PanelPages.all().map(\.id) == Commands.pages.map(\.id))

        let c = StepChange.read("Edit", ["old_string": "    a\n    b\n", "new_string": "    a\n    c\n    d\n"])
        check("an edit in lines", c?.added == 2 && c?.removed == 1 && c?.lines.map(\.text) == ["b", "c", "d"], c as Any)
        func step(_ id: String, _ n: String, _ i: [String: Any]) -> SessionStep { SessionStep(id: id, words: StepWords.read(n, i)!, state: .done) }
        let f = StepView.Facts.of([step("1", "Read", ["file_path": "/p/a.ts"]), step("2", "Agent", ["description": "One"]), step("3", "Agent", ["description": "Two"]), step("4", "Bash", ["command": "ls"])], in: "/p")
        check("subagents in a row are one step, newest first", f.map(\.id) == ["4", "2", "1"] && f[1].thing == "two subagents" && f[2].body.first?.text == "a.ts", f)
        let (short, cut) = PanelProse.set("One **two** `three`.\n\n```\ncode\n```\nMore", most: 600), (whole, no) = PanelProse.set("One **two** `three`.\n\n```\ncode\n```\nMore", most: .max)
        check("Claude's words without Markdown", short.string == "One two three." && cut && whole.string == "One two three.\ncode\nMore" && !no, [short.string, whole.string])

        final class Terminal: NSView { override var acceptsFirstResponder: Bool { true } }
        let terminal = Terminal(frame: .zero)
        window.contentView?.addSubview(terminal)
        window.makeFirstResponder(terminal)

        panel.select("details"); wait(1.5)
        let prose = all(panel.view, StepView.self)
        check("Overview has its steps", prose.count == (CommandLine.arguments.contains("--running") ? 9 : 7), prose.count)   // nine calls, three of them subagents in a row; and two left in the background
        check("only the edit in progress is open", prose.first?.isOpen == (prose.first?.facts.added ?? 0 > 0) && !prose.dropFirst().contains(where: \.isOpen))
        prose[1].onToggle?(true); wait(0.4)
        check("a step opens by hand", prose[1].isOpen && prose[1].frame.height > DT.Size.field)
        sample.write(["type": "assistant", "message": ["id": "said", "role": "assistant", "stop_reason": "tool_use", "content": [["type": "text", "text": "Almost there."]]] as [String: Any]]); wait(3)
        check("Claude's words come in", all(panel.view, PanelProse.self).first?.markdown == "Almost there.", all(panel.view, PanelProse.self).first?.markdown ?? "nothing")
        check("a step opened by hand stays open", prose[1].isOpen && prose[1].window != nil)

        panel.select("tasks"); wait(1)
        guard let cord = all(panel.view, PlanCord.self).first else { return check("a plan", false) }
        let was = cord.lantern.frame.minY
        check("the lantern hangs at the step in hand", cord.lantern.superview === cord && was > 0)
        let todo = cord.steps.enumerated().map { i, s in ["content": s.text, "activeForm": s.text, "status": i < 3 ? "completed" : i == 3 ? "in_progress" : "pending"] }
        sample.write(["type": "assistant", "message": ["id": "p", "role": "assistant", "stop_reason": "tool_use", "content": [["type": "tool_use", "id": "p1", "name": "TodoWrite", "input": ["todos": todo]] as [String: Any]]] as [String: Any]])
        sample.write(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "p1", "content": "ok"]]] as [String: Any]]); wait(3)
        check("the plan advances and the lantern goes down", cord.lantern.frame.minY > was && cord.steps[2].status == .completed, [was, cord.lantern.frame.minY])
        check("the tab counts with it", PlanPage.count(sample.context) == .part(3, of: cord.steps.count))
        check("nothing took the keyboard", window.firstResponder === terminal)

        wait(11)
        let rows = all(panel.view, PageFold.self)
        check("a command and one that failed", rows.count == 2, rows.count)
        check("its address", all(panel.view, MLink.self).contains { $0.text == "localhost:51739" })
        let watch = BackgroundWatch()
        watch.show(sample.context.session); watch.setVisible(true); wait(1.5)
        if let t = watch.scan.tasks.first(where: \.running) {
            var why = ""
            watch.stop(t) { why = $0 }; wait(5)
            check("it stops", !watch.scan.tasks.contains(where: \.running) && !sample.isRunning && why.isEmpty, why)
        } else { check("a running command", false) }
        watch.setVisible(false)

        #if DEBUG
        PanelWideChecks.run(panel, sample, window, wait)
        #endif

        panel.setVisible(false); wait(0.3)
        check("closed, it follows nothing", PanelReader.shared.session == nil && PanelData.feeds?.hasSteps(sample.context.tabId!) == false)
        print(failed == 0 ? "all good" : "\(failed) failed")
    }
}

/// Harbor, as in the prototype's data.js.
@MainActor final class PanelSample {
    let root: String, isEmpty: Bool
    private let base: String
    private(set) var context: SidePanelContext
    /// For the check: Claude goes on.
    func write(_ o: [String: Any]) {
        guard let path = context.session?.transcriptPath, let h = FileHandle(forWritingAtPath: path) else { return }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var o = o; o["timestamp"] = f.string(from: Date()); o["isSidechain"] = false; o["uuid"] = UUID().uuidString
        h.seekToEndOfFile(); h.write(try! JSONSerialization.data(withJSONObject: o) + Data("\n".utf8)); try? h.close()
    }
    private var live: LiveSession
    private var children: [Process] = []

    /// The same session in a folder something is odd about.
    func turn(into how: String) {
        let fm = FileManager.default
        func git(_ a: String...) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["-C", root] + a
            p.standardError = FileHandle.nullDevice; try? p.run(); p.waitUntilExit()
        }
        switch how {
        case "plain": try? fm.removeItem(atPath: root + "/.git")
        case "bare": for f in (try? fm.contentsOfDirectory(atPath: root)) ?? [] { try? fm.removeItem(atPath: root + "/" + f) }
        case "gone": try? fm.removeItem(atPath: root)
        case "waits": GitTrust.isOn = true
        case "detached": git("checkout", "-q", "--detach"); git("remote", "add", "origin", "https://github.com/sample/harbor.git")
        case "elsewhere": git("remote", "add", "origin", "https://git.example.com/sample/harbor.git")
        default: break
        }
    }

    init(state: String, busy: Bool, empty: Bool) {
        isEmpty = empty
        // the folder's real name, which is what file events speak of
        base = (NSTemporaryDirectory().hasPrefix("/var/") ? "/private" : "") + NSTemporaryDirectory() + "akari-panel-\(getpid())"
        root = base + "/harbor"
        let fm = FileManager.default, id = UUID(), now = Date()
        func put(_ path: String, _ text: String) {
            let u = URL(fileURLWithPath: path)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? text.write(to: u, atomically: true, encoding: .utf8)
        }
        for f in Self.files { put(root + "/" + f, Self.text(f)) }
        for a in [["init", "-q", "-b", "feat/offline-queue"], ["add", "-A"], ["-c", "user.name=Sample", "-c", "user.email=sample@example.com", "commit", "-qm", "Start"]] {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["-C", root] + a
            try? p.run(); p.waitUntilExit()
        }
        if !empty {
            put(root + "/src/uploads/queue.ts", Self.queueNew)
            put(root + "/src/uploads/backoff.ts", "/** Wait a little longer after every failure, and never all at once. */\nexport function backoff(tries: number): number {\n  const step = Math.min(60_000, 1_000 * 2 ** tries)\n  return step / 2 + Math.random() * (step / 2)\n}\n")
            put(root + "/src/uploads/send.ts", Self.text("src/uploads/send.ts") + "\nexport const offline = () => !navigator.onLine\n")
        }

        // The transcript.
        let transcript = base + "/projects/harbor/session.jsonl", stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var lines: [String] = [], agentCalls: [String] = [], clock = now.addingTimeInterval(-134), n = 0
        func add(_ o: [String: Any], to list: inout [String]) {
            var o = o
            clock.addTimeInterval(4)
            o["timestamp"] = stamp.string(from: min(clock, now.addingTimeInterval(-1))); o["uuid"] = UUID().uuidString; o["isSidechain"] = o["isSidechain"] ?? false
            list.append(String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]), as: UTF8.self))
        }
        func says(_ t: String) -> [String: Any] { ["type": "text", "text": t] }
        func assistant(_ c: [[String: Any]], stop: String = "tool_use") {
            n += 1
            add(["type": "assistant", "message": ["id": "m\(n)", "role": "assistant", "model": "claude-opus-4-1", "stop_reason": stop, "content": c,
                                                  "usage": ["input_tokens": 1200, "cache_read_input_tokens": 74_000, "cache_creation_input_tokens": 900, "output_tokens": 240]] as [String: Any]], to: &lines)
        }
        func call(_ name: String, _ input: [String: Any], result: String? = "ok", error: Bool = false) {
            n += 1
            let c = "t\(n)"
            if name == "Agent" { agentCalls.append(c) }
            assistant([["type": "tool_use", "id": c, "name": name, "input": input]])
            if let result { add(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": c, "content": result, "is_error": error] as [String: Any]]]], to: &lines) }
        }
        let steps = ["Find every place that uploads directly", "Keep waiting uploads on the device", "Send again with growing gaps", "Tell people what is waiting", "Test going offline and back"]
            + (busy ? ["Move the photos that were already waiting into the new store without sending any of them twice", "Write down how it works for the next person", "Remove the old in-memory queue"] : [])
        func plan(_ done: Int, now working: Bool) {
            call("TodoWrite", ["todos": steps.enumerated().map { i, t in ["content": t, "activeForm": t, "status": i < done ? "completed" : i == done && working ? "in_progress" : "pending"] }])
        }
        add(["type": "user", "message": ["role": "user", "content": "Uploads fail when the marina wifi drops. Queue them on the device and send them when it is back."]], to: &lines)
        if !empty {
            assistant([says("I’ll look at how uploads work today before changing anything.")])
            if state == "planned" { plan(0, now: false) } else { plan(1, now: true) }
            call("Read", ["file_path": root + "/src/uploads/queue.ts"], result: "27 lines")
            call("Read", ["file_path": root + "/src/uploads/send.ts"], result: "19 lines")
            call("Bash", ["command": "rg \"send\\(\" src --files-with-matches", "description": "Find direct uploads"], result: "src/uploads/queue.ts\nsrc/photos/PhotoPicker.tsx\nsrc/logbook/attach.ts")
            call("Agent", ["description": "Find direct upload calls", "prompt": "Look", "subagent_type": "Explore"], result: state == "done" ? "Done" : nil)
            if busy {
                call("Agent", ["description": "Check how the photo picker holds on to pictures while the phone sleeps", "prompt": "Look", "subagent_type": "Explore"], result: state == "done" ? "Done" : nil)
                call("Agent", ["description": "Read the logbook’s attachments", "prompt": "Look", "subagent_type": "Explore"], result: "Done")
            }
            if state != "planned" { plan(2, now: true) }
            call("Write", ["file_path": root + "/src/uploads/backoff.ts", "content": Self.files.isEmpty ? "" : "export function backoff(tries: number): number {\n  const step = Math.min(60_000, 1_000 * 2 ** tries)\n  return step / 2 + Math.random() * (step / 2)\n}\n"])
            call("Bash", ["command": "npm test", "description": "Run the tests"], result: busy ? "Tests  2 failed | 36 passed (38)" : "Tests  38 passed (38)", error: busy)
            if CommandLine.arguments.contains("--running") {
                // two commands left in the background: one is up and listens, one has ended
                let tasks = base + "/tasks"
                put(tasks + "/b1.output", "")
                put(tasks + "/b2.output", "Tests  2 failed | 36 passed (38)\n")
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                p.arguments = ["-u", "-c", "print('  VITE v5.4  ready in 312 ms\\n\\n  Local:   http://localhost:51739/')\nimport http.server\nhttp.server.HTTPServer(('127.0.0.1',51739),http.server.SimpleHTTPRequestHandler).serve_forever()"]
                p.standardOutput = FileHandle(forWritingAtPath: tasks + "/b1.output"); p.standardError = FileHandle.nullDevice
                try? p.run()
                children.append(p)
                call("Bash", ["command": "npm run dev", "description": "Start the dev server", "run_in_background": true], result: "Command running in background with ID: b1. Output is being written to: \(tasks)/b1.output")
                call("Bash", ["command": "npx playwright test --project=webkit", "run_in_background": true], result: "Command running in background with ID: b2. Output is being written to: \(tasks)/b2.output")
                add(["type": "user", "message": ["role": "user", "content": "<task-notification>\n<task-id>b2</task-id>\n<status>failed</status>\n<summary>Background command \"npx playwright test\" failed with exit code 1</summary>\n</task-notification>"]], to: &lines)
            }
            if state == "done" {
                plan(steps.count, now: false)
                call("Edit", ["file_path": root + "/src/uploads/queue.ts", "old_string": "  await send(upload)\n", "new_string": "  await this.store.put({ ...upload, tries: 0 })\n  void this.drain()\n"])
                assistant([says("Uploads now wait on the device and go out by themselves when the wifi is back.\n\nThe queue lives in the device store, so a reload no longer loses anything. After a failure it waits **a little longer each time**, up to a minute, in `backoff.ts`. All 38 tests pass.")], stop: "end_turn")
                add(["type": "system", "subtype": "turn_duration", "durationMs": 134_000], to: &lines)
            } else {
                call("Edit", ["file_path": root + "/src/uploads/queue.ts", "old_string": "  await send(upload)\n", "new_string": "  await this.store.put({ ...upload, tries: 0 })\n  void this.drain()\n"], result: nil)
            }
        }
        put(transcript, lines.joined(separator: "\n") + "\n")
        var agents: [SubagentInfo] = []
        if !empty {
            let names = busy ? ["Find direct upload calls", "Check how the photo picker holds on to pictures while the phone sleeps", "Read the logbook’s attachments"] : ["Find direct upload calls"]
            for (i, name) in names.enumerated() {
                let running = i < 2 && state != "done"
                var sub: [String] = []
                add(["type": "user", "isSidechain": true, "message": ["role": "user", "content": "Look"]], to: &sub)
                for k in 0..<3 { add(["type": "assistant", "isSidechain": true, "message": ["id": "s\(i)\(k)", "role": "assistant", "stop_reason": "tool_use", "content": [["type": "tool_use", "id": "r\(i)\(k)", "name": "Read", "input": ["file_path": root + "/src/photos/PhotoPicker.tsx"]] as [String: Any]]] as [String: Any]], to: &sub) }
                put(base + "/projects/harbor/session/subagents/agent-a\(i).jsonl", sub.joined(separator: "\n") + "\n")
                agents.append(SubagentInfo(id: "a\(i)", agentType: "Explore", description: name, model: nil, background: nil, spawnDepth: 1, parentAgentId: nil, toolUseId: agentCalls.dropFirst(i).first, running: running, stoppedByUser: false, startedAt: now.addingTimeInterval(-90), updatedAt: now))
            }
        }

        let account = Account(index: 1, name: "Work", dir: URL(fileURLWithPath: base + "/account"), isPrimary: true)
        let isShell = state == "shell", ended = state == "ended", working = state == "working" || state == "planned"
        live = LiveSession(id: id, account: account, cwd: root, kind: isShell ? .shell : .claude, shellPid: getpid(), claudePid: isShell || ended ? nil : getpid(), claudeSessionId: isShell ? nil : "s", name: "Queue uploads while offline",
                           status: working ? .working : ended ? .exited : state == "needs" ? .waiting : .idle, attention: state == "done" || state == "needs", startedAt: now.addingTimeInterval(-41 * 60),
                           isClaude: !isShell && !ended, claudeStartedAt: now.addingTimeInterval(-41 * 60), statusChangedAt: now.addingTimeInterval(-134), version: nil, transcriptPath: isShell ? nil : transcript, agents: agents,
                           work: working ? .turn : .none)
        if state == "needs" { live.blockedMidTurn = true; live.waitingFor = "permission prompt" }
        context = SidePanelContext(tabId: id, cwd: root, session: live, account: account, core: nil, isClaude: !isShell && !ended)

        let feeds = SessionFeeds(), made = live
        let usage = Usage(session: Limit(id: "s", label: "5-hour", percent: 38, resetsAt: now.addingTimeInterval(2 * 3600)), weekly: [], fetchedAt: now)
        let forecast: Forecast = busy ? .early(minutes: 18, reset: now.addingTimeInterval(7200)) : .lasts(reset: now.addingTimeInterval(7200))
        PanelData.standIn = .init(feeds: feeds, face: { _ in SessionFace.make(made, title: made.name, feed: feeds.reading(id), forecast: forecast) }, forecast: forecast, usage: usage)
        feeds.setShown(true)
        feeds.sync([live])
        feeds.onChange = { _ in NotificationCenter.default.post(name: DataSpine.didChange, object: nil) }
    }

    /// Two answers worth drawing (tables), as a transcript of their own.
    func answerTranscript() -> String? {
        let path = base + "/projects/harbor/answers.jsonl", f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let texts = ["## Where uploads start\n\n| File | Calls |\n|---|---:|\n| `queue.ts` | 1 |\n| `PhotoPicker.tsx` | 2 |\n",
                     "## How the three ways compare\n\nI’d take **the device store**. It is the only one that survives a restart, and ==nothing is sent twice==.\n\n| Way | Survives a restart | Work |\n|---|---|---:|\n| In memory | No | 1 hour |\n| Device store | Yes | 3 hours |\n| Service worker | Yes | 2 days |\n\nThe wait after $n$ failures is $\\min(60, 2^n)$ seconds, halved at random:\n\n$$t = \\tfrac{1}{2}\\min(60, 2^n)(1 + r)$$\n\n> [!tip]\n> Start with uploads and let the logbook follow later.\n"]
        var out = ""
        for (i, t) in texts.enumerated() {
            let line: [String: Any] = ["type": "assistant", "uuid": "a\(i)", "isSidechain": false, "timestamp": f.string(from: Date().addingTimeInterval(Double(i - 2) * 600)),
                                       "message": ["id": "answer-\(i)", "role": "assistant", "stop_reason": "end_turn", "content": [["type": "text", "text": t]]] as [String: Any]]
            guard let d = try? JSONSerialization.data(withJSONObject: line, options: [.withoutEscapingSlashes]) else { return nil }
            out += String(decoding: d, as: UTF8.self) + "\n"
        }
        return (try? out.write(toFile: path, atomically: true, encoding: .utf8)) == nil ? nil : path
    }

    var isRunning: Bool { children.contains(where: \.isRunning) }
    func remove() { children.forEach { $0.terminate() }; children = []; try? FileManager.default.removeItem(atPath: base) }

    static let files = ["docs/offline-uploads.md", "docs/release-2.4.md", "src/berths/BerthCalendar.tsx", "src/berths/booking.ts", "src/logbook/attach.ts", "src/photos/PhotoPicker.tsx", "src/storage/store.ts",
                        "src/uploads/UploadTray.tsx", "src/uploads/queue.test.ts", "src/uploads/queue.ts", "src/uploads/send.ts", "src/uploads/types.ts", "test/calendar.spec.ts", "package.json", "README.md"]
    static let queueOld = """
    import { send } from './send'
    import type { Upload } from './types'

    // Uploads wait here until the network is back.
    export class UploadQueue {
      private waiting: Upload[] = []

      async add(upload: Upload) {
        this.waiting.push(upload)
        await send(upload)
      }

      get size() {
        return this.waiting.length
      }
    }

    """
    static let queueNew = """
    import { backoff } from './backoff'
    import { send } from './send'
    import type { Store } from '../storage/store'
    import type { Upload } from './types'

    // Uploads wait here until the network is back.
    export class UploadQueue {
      private draining = false

      constructor(private store: Store) {}

      async add(upload: Upload) {
        await this.store.put({ ...upload, tries: 0 })
        void this.drain()
      }

      private async drain() {
        if (this.draining) return
        this.draining = true
        for (const upload of await this.store.waiting('uploads')) {
          await send(upload).catch(() => backoff(upload.tries + 1))
        }
        this.draining = false
      }
    }

    """
    static func text(_ f: String) -> String {
        switch f {
        case "README.md": return "# Harbor\n\nBerth booking for small marinas.\n\n## Start\n\n```sh\nnpm install\nnpm run dev\n```\n\nThen open [localhost:5173](http://localhost:5173).\n"
        case "src/uploads/queue.ts": return queueOld
        case "src/uploads/send.ts": return "import type { Upload } from './types'\n\nexport async function send(upload: Upload) {\n  const res = await fetch('/api/uploads', { method: 'POST', body: upload.file })\n  if (!res.ok) throw new Error(`Upload failed: ${res.status}`)\n  return res.json()\n}\n"
        case "docs/release-2.4.md": return release
        case "package.json": return "{\n  \"name\": \"harbor\",\n  \"scripts\": { \"dev\": \"vite\", \"test\": \"vitest run\" }\n}\n"
        default: return f.hasSuffix(".md") ? "# Offline uploads\n\nUploads wait on the device.\n" : "// \(f)\nexport {}\n"
        }
    }
    static let release = """
    # Quieter mornings

    Fieldnotes 2.4 is about the first ten minutes of a walk, when your hands are cold and there is no signal.

    > [!note] Before you send this
    > Two screenshots still show the old map. The rest is ready.

    ## What's new

    **Entries save as you type.** No button, no spinner, and no signal needed. When you are back in range, ==everything catches up by itself==.

    **Bird calls keep playing.** Start a recording, then write while you listen. See [how sounds work](offline-uploads.md) for the details.

    **The map remembers.** It opens where you last left it, at the same zoom.

    > A quote stands on its own, set in the serif.

    ## Smaller things

    - [x] Photos load twice as fast in long entries
    - [x] Dates follow your phone's language
    - [ ] Photos over 20 MB sync again

    ## Who gets it when

    | Group | Date | Share |
    |---|---|---|
    | Testers | 28 December | 5% |
    | Early readers | 4 January | 25% |
    | Everyone | 11 January | 100% |

    ## For the curious

    The new save works like a notebook: every change is a line, and lines are only ever added.

    ```swift
    journal.append(.edit(entry, at: .now))
    await sync.wake()
    ```

    Thank you for writing in. Most of this release started as a letter from one of you.

    """
}
#endif
