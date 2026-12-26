import AppKit

// What "Bring in your sessions" and Earlier must keep to: naming, days, reading transcripts that are broken, half written
// or strange, putting folders together, ticking, undoing, what runs elsewhere, keys, and that nothing lies over anything
// else at any size of the window (`--component-png bring check`).
#if DEBUG
@MainActor enum BringChecks {
    private(set) static var failed = 0, n = 0
    static func check(_ what: String, _ ok: Bool, _ got: Any = "") { n += 1; if !ok { failed += 1; print("FAIL \(what) \(got)") } }
    private static func wait(_ s: Double, _ done: () -> Bool = { false }) { BringPreview.wait(s, done) }

    static func run(_ args: [String]) -> Never {
        MMotion.enabled = false
        names(); days(); reading(); folders(); ticking(); book(); earlier(); sheet(); sizes()
        print(failed == 0 ? "bring: \(n) checks, all right" : "bring: \(failed) of \(n) FAILED")
        exit(failed == 0 ? 0 : 1)
    }

    // MARK: Names and days

    private static func names() {
        let t = SessionNames.tidy
        for (typed, want) in [("hey, can you please look at why the berth map is so slow. It takes ages.", "Look at why the berth map is so slow"),
                              ("/clear", ""), ("please", ""), ("hi!", ""), ("<command-name>/review</command-name><command-message>review</command-message><command-args>the login page</command-args>", "The login page"),
                              ("[Image #1] make this button blue", "Make this button blue"), ("[Pasted text #1 +40 lines]", ""), ("open /Users/somebody/Code/harbor/src/uploads/queue.ts and fix it", "Open queue.ts and fix it"),
                              ("# Heading\n\nI want you to rewrite **everything**", "Heading I want you to rewrite everything"), ("what is 2.5 plus 2? tell me", "What is 2.5 plus 2?"),
                              ("ship it", "Ship it"), ("<system-reminder>do not show</system-reminder>fix the tests", "Fix the tests"), ("समुद्र के बारे में बताओ", "समुद्र के बारे में बताओ"),
                              ("look at https://www.example.com/a/very/long/address?x=1 please", "Look at example.com please"), ("...", "")] {
            check("“\(typed.prefix(40))” is called “\(want)”", t(typed) == want, t(typed))
        }
        let long = t("this one goes on and on about a great many things that somebody wanted to say in a single breath without ever stopping")
        check("a long one ends at a word, at most 72", long.count <= 73 && long.hasSuffix("…") && !long.hasSuffix(" …"), long)
        let n = SessionNames.name
        check("the person's name goes first, then Claude's title, then the first words, then a picture", n("Mine", "Title", "Words") == "Mine" && n(nil, "Title", "Words") == "Title" && n("", nil, "Words") == "Words" && n(nil, nil, nil) == "Began with a picture")
        let t0 = CACurrentMediaTime()
        _ = t(String(repeating: "a/b/c.d ", count: 200_000))
        check("a pasted wall of text costs nothing", CACurrentMediaTime() - t0 < 0.05, CACurrentMediaTime() - t0)
        let t1 = CACurrentMediaTime()
        _ = SessionNames.plain(String(repeating: "<br>line <i ", count: 80_000)); _ = SessionNames.plain(String(repeating: "<a></a>", count: 140_000)); _ = SessionNames.plain("<pre>" + String(repeating: "/x/y <b>", count: 100_000))
        check("nor does somebody's web page", CACurrentMediaTime() - t1 < 1, CACurrentMediaTime() - t1)
        check("a long notice before the words is passed over", t("<system-reminder>" + String(repeating: "not this ", count: 2000) + "</system-reminder>\nmend the net") == "Mend the net")
        check("a title is one line, without signs that can't be seen", SessionNames.title(" Fix\n\nthe \u{202E}net\u{7} ") == "Fix the net" && SessionNames.title("\n ") == nil && SessionNames.title(String(repeating: "word ", count: 500_000))?.count == 200, SessionNames.title(" Fix\n\nthe \u{202E}net\u{7} ") ?? "nil")
    }
    private static func days() {
        check("months have the names they are given, whatever calendar the Mac has", SessionDays.calendar.identifier == .gregorian && SessionDays.calendar.firstWeekday == 2)
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; c.firstWeekday = 2
        let now = c.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 15))!   // a Friday
        func at(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }
        check("ago", [0, 1, 6, 8, 400].map { SessionDays.ago(at($0), now, c) } == ["Today", "Yesterday", "6 days ago", "17 Dec", "Nov 2025"], [0, 1, 6, 8, 400].map { SessionDays.ago(at($0), now, c) })
        let s = [0, 4, 5, 11, 12, 30, 60, 100, 400].map { SessionDays.span(at($0), now, c) }
        check("headings", s == ["This week", "This week", "Last week", "Last week", "Earlier in December", "November", "October", "Earlier in 2026", "2025"], s)
        let jan = c.date(from: DateComponents(year: 2027, month: 1, day: 20, hour: 9))!
        check("over New Year a month keeps its name", SessionDays.span(jan.addingTimeInterval(-30 * 86_400), jan, c) == "December 2026", SessionDays.span(jan.addingTimeInterval(-30 * 86_400), jan, c))
        check("just before midnight is yesterday", SessionDays.ago(now.addingTimeInterval(-16 * 3600), now, c) == "Yesterday")
        check("since", [3, 60, 400].map { SessionDays.since(at($0), now, c) } == ["22 December", "October", "November 2025"], [3, 60, 400].map { SessionDays.since(at($0), now, c) })
    }

    // MARK: Reading

    private struct Made {
        let root: String, account: Account
        static var next = 0
        init(_ name: String = "account") {
            Self.next += 1
            root = TurnChanges.normalize(NSTemporaryDirectory() + "bring-\(getpid())-\(Self.next)")
            account = Account(index: 1, name: name, dir: URL(fileURLWithPath: root + "/" + name), isPrimary: false)
            try? FileManager.default.createDirectory(atPath: root + "/" + name + "/projects", withIntermediateDirectories: true)
        }
        func gone() { try? FileManager.default.removeItem(atPath: root) }
        static func json(_ o: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]), as: UTF8.self) }
        static func user(_ text: Any, cwd: String, at: String = "2026-12-20T10:00:00.000Z", _ more: [String: Any] = [:]) -> String {
            json(["type": "user", "cwd": cwd, "entrypoint": "cli", "timestamp": at, "message": ["role": "user", "content": text]].merging(more) { _, b in b })
        }
        static func says(_ text: String, cwd: String, at: String = "2026-12-20T10:05:00.000Z") -> String {
            json(["type": "assistant", "cwd": cwd, "timestamp": at, "message": ["role": "assistant", "content": [["type": "text", "text": text]]]])
        }
        @discardableResult func write(_ id: String, _ lines: [String], cwd: String = "/w/harbor", end: String = "\n") -> String {
            let dir = account.dir.path + "/projects/" + ProjectPaths.encode(cwd)
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let p = dir + "/" + id + ".jsonl"
            try? (lines.joined(separator: "\n") + end).write(toFile: p, atomically: false, encoding: .utf8)
            return p
        }
    }

    private static func reading() {
        let m = Made(), w = "/w/harbor"
        defer { m.gone() }
        func read(_ id: String, _ lines: [String], end: String = "\n") -> EarlierSession? { (try? EarlierReader.read(m.write(id, lines, end: end), account: "a")) ?? nil }
        let plain = read("plain", [Made.user("can you fix the tide table", cwd: w), Made.says("Done. The table is right again.", cwd: w)])
        check("the first words, where, and when the last message was", plain?.name == "Fix the tide table" && plain?.cwd == w && plain?.ending == "Done. The table is right again." && plain?.last == TranscriptReader.date("2026-12-20T10:05:00.000Z") && plain?.place == .terminal, plain ?? "nil")
        let titled = read("titled", [Made.user("x y z", cwd: w), Made.json(["type": "ai-title", "aiTitle": "Old title"]), Made.says("ok", cwd: w), Made.json(["type": "ai-title", "aiTitle": "Tide table"])])
        check("Claude's latest title", titled?.name == "Tide table", titled?.name ?? "nil")
        let named = read("named", [Made.user("x y z", cwd: w), Made.json(["type": "custom-title", "customTitle": "Mine"]), Made.json(["type": "ai-title", "aiTitle": "Claude's"])])
        check("a name given in Claude Code goes before Claude's own", named?.name == "Mine", named?.name ?? "nil")
        check("broken, unknown and half written lines are stepped over", read("broken", ["{\"type\":\"user\",\"cw", "not json at all", "\u{0}\u{1}", Made.json(["type": "from-the-future", "x": [1, 2]]), Made.user("mend the net", cwd: w), "{\"type\":\"assistant\",\"mess"], end: "")?.name == "Mend the net")
        check("a last line without its end still counts", read("cut", [Made.user("mend the net", cwd: w)], end: "")?.name == "Mend the net")
        check("nothing but commands: nobody typed anything", read("commands", [Made.user("<command-name>/clear</command-name><command-message>clear</command-message><command-args></command-args>", cwd: w), Made.user("<local-command-stdout>ok</local-command-stdout>", cwd: w)])?.typed == false)
        check("notices, tool results and added lines are nobody's words", read("notices", [Made.user("<task-notification><status>done</status></task-notification>", cwd: w, ["origin": ["kind": "task-notification"]]), Made.user([["type": "tool_result", "content": "x"]], cwd: w), Made.user("internal", cwd: w, ["isMeta": true]), Made.user("the real one", cwd: w, ["origin": ["kind": "human"]])])?.name == "The real one")
        check("only a greeting: the next message", read("hello", [Made.user("hey", cwd: w), Made.user("draw the harbour", cwd: w)])?.name == "Draw the harbour")
        check("nothing but a greeting: that", read("hi", [Made.user("hi", cwd: w)])?.name == "Hi", read("hi", [Made.user("hi", cwd: w)])?.name ?? "nil")
        for (i, few) in ["..", "...", "?!", "x", "/Users/somebody/Code/harbor/queue.ts", "👍"].enumerated() {
            check("“\(few)” says nothing: the next useful words", read("few\(i)", [Made.user(few, cwd: w), Made.says("What would you like?", cwd: w), Made.user("mend the net", cwd: w)])?.name == "Mend the net", read("few\(i)", [Made.user(few, cwd: w), Made.user("mend the net", cwd: w)])?.name ?? "nil")
        }
        check("only dots: what Claude answered first", read("dots", [Made.user("..", cwd: w), Made.says("The harbour has two gates. Shall I draw them?", cwd: w)])?.name == "The harbour has two gates", read("dots", [Made.user("..", cwd: w), Made.says("The harbour has two gates. Shall I draw them?", cwd: w)])?.name ?? "nil")
        check("only dots and no answer: New session", read("alone", [Made.user("..", cwd: w)])?.name == "New session" && read("alone2", [Made.user("..", cwd: w)])?.typed == true)
        check("nothing but a path: its last part, not a sign", read("path", [Made.user("/w/harbor/queue.ts", cwd: w)])?.name == "Queue.ts", read("path", [Made.user("/w/harbor/queue.ts", cwd: w)])?.name ?? "nil")
        check("a picture and no words", read("picture", [Made.user([["type": "image", "source": ["data": "AAAA"]]], cwd: w)])?.name == "Began with a picture")
        let big = String(repeating: "A", count: 3_000_000)
        let huge = read("huge", ["{\"isSidechain\":false,\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"what is on this \\\"map\\\"?\"},{\"type\":\"image\",\"source\":{\"type\":\"base64\",\"data\":\"\(big)\"}}]},\"timestamp\":\"2026-12-20T10:00:00.000Z\",\"cwd\":\"\(w)\"}"])
        check("a picture of three megabytes: the words beside it, and the folder behind it", huge?.name == "What is on this \"map\"?" && huge?.cwd == w, huge?.name ?? "nil")
        let deep = read("deep", (0..<1500).map { Made.json(["type": "attachment", "n": $0, "x": String(repeating: "y", count: 200)]) } + [Made.user("found further in", cwd: w)] + (0..<900).map { Made.says("line \($0) " + String(repeating: "z", count: 200), cwd: w) })
        check("the first words lie behind 300 KB of something else", deep?.name == "Found further in", deep?.name ?? "nil")
        check("an empty file is none", read("empty", [], end: "") == nil)
        check("a folder that is no whole path is none", ["../../x", "C:\\work", "/w/../etc", "/w/a\rb", ""].allSatisfy { read("odd", [Made.user("do it", cwd: $0)]) == nil } && read("odd", [Made.user("do it", cwd: "/w/a..b/.c")]) != nil)
        check("a clock that was wrong: the file's own time", read("clock", [Made.user("do it", cwd: w, at: "9999-01-01T00:00:00.000Z")]).map { abs($0.last.timeIntervalSinceNow) < 60 } == true)
        let output = read("output", ["{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"tool_use_id\":\"t\",\"type\":\"tool_result\",\"content\":[{\"type\":\"image\",\"source\":{\"type\":\"base64\",\"data\":\"\(big)\"}}]}]},\"cwd\":\"\(w)\"}"])
        check("a tool's picture is nobody's words", output?.typed == false, output ?? "nil")
        let deepest = read("nested", [Made.user("do it", cwd: w), String(repeating: "[", count: 900_000)])
        check("a line that is broken breaks nothing", deepest?.name == "Do it")
        let link = m.root + "/link.jsonl"
        symlink(m.write("aim", [Made.user("do it", cwd: w)]), link)
        check("a link is not followed", (try? EarlierReader.read(link, account: "a")) == nil)
        check("only an id is one", ["5f0c1d2e-aaaa-4bbb-8ccc-0123456789ab", "harbor-1"].allSatisfy(EarlierReader.isId) && !["", "-p", "--dangerously", "a b", "a;b", "$(x)", "agent-12", "a/b", "é", String(repeating: "a", count: 65)].contains(where: EarlierReader.isId))
        check("where it was started", EarlierSession.Place.of("claude-desktop") == .desktop && EarlierSession.Place.of("claude-vscode") == .vscode && EarlierSession.Place.of("sdk-py") == .other && EarlierSession.Place.of(nil) == .terminal)

        // The index: only what changed is read again
        let i = Made(), file = URL(fileURLWithPath: i.root + "/kept.json")
        defer { i.gone() }
        for k in 0..<40 { i.write("s\(k)", [Made.user("do thing number \(k)", cwd: w, at: "2026-12-\(String(format: "%02d", 1 + k % 20))T10:00:00.000Z")]) }
        for odd in ["-p", "a;b", "agent-7", "x y"] { i.write(odd, [Made.user("not this one", cwd: w)]) }
        i.write("void", [Made.user("<command-name>/model</command-name>", cwd: w)])
        try? FileManager.default.createDirectory(atPath: i.account.dir.path + "/projects/\(ProjectPaths.encode(w))/s1/subagents", withIntermediateDirectories: true)
        try? Made.user("a subagent's", cwd: w).write(toFile: i.account.dir.path + "/projects/\(ProjectPaths.encode(w))/s1/subagents/agent-1.jsonl", atomically: false, encoding: .utf8)
        let before = tree(i.account.dir.path)
        let index = EarlierIndex(file: file)
        var done = false
        func look() { done = false; index.look([i.account]) { done = true }; wait(5) { done } }
        look()
        check("forty, one without a word, no subagents", index.sessions.count == 40 && index.empties == 1, (index.sessions.count, index.empties))
        check("the last used first", zip(index.sessions, index.sessions.dropFirst()).allSatisfy { $0.last >= $1.last })
        check("nothing of Claude's was changed, nothing was added", tree(i.account.dir.path) == before)
        i.write("s3", [Made.user("do thing number 3", cwd: w), Made.json(["type": "ai-title", "aiTitle": "Third"])])
        i.write("new", [Made.user("one more", cwd: w, at: "2026-12-24T10:00:00.000Z")])
        try? FileManager.default.removeItem(atPath: i.account.dir.path + "/projects/\(ProjectPaths.encode(w))/s5.jsonl")
        // (All three: macOS may tell of them one after the other.)
        wait(12) { index.session("new") != nil && index.session("s3")?.name == "Third" && index.session("s5") == nil || { index.freshen(); return false }() }
        check("what is written while we look comes in, what goes away goes", index.session("new")?.name == "One more" && index.session("s3")?.name == "Third" && index.session("s5") == nil && index.sessions.count == 40, index.sessions.count)
        index.keepNow()
        let again = EarlierIndex(file: file)
        done = false; again.look([i.account]) { done = true }; wait(5) { done }
        check("the next launch opens none of them again", again.cost.read == 0 && again.sessions == index.sessions, again.cost.read)
        check("our own file is for this user alone", (try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) == 0o600)
        chmod(i.account.dir.path + "/projects", 0)
        let shut = EarlierIndex(file: nil)
        done = false; shut.look([i.account]) { done = true }; wait(5) { done }
        check("a folder that can't be read is said, and nothing breaks", shut.unreadable == [i.account.id] && shut.sessions.isEmpty, shut.unreadable)
        chmod(i.account.dir.path + "/projects", 0o755)
        let none = EarlierIndex(file: nil), nobody = Account(index: 2, name: "x", dir: URL(fileURLWithPath: i.root + "/nobody"), isPrimary: false)
        done = false; none.look([nobody]) { done = true }; wait(5) { done }
        check("an account that never ran is no trouble", none.unreadable.isEmpty && none.isReady)
    }
    /// Every file with its size and time.
    private static func tree(_ p: String) -> [String] {
        (FileManager.default.enumerator(atPath: p)?.allObjects as? [String] ?? []).sorted().map { f in let a = try? FileManager.default.attributesOfItem(atPath: p + "/" + f); return "\(f) \(a?[.size] ?? 0) \((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)" }
    }

    // MARK: Folders

    private static func folders() {
        let m = Made(), fm = FileManager.default, home = m.root + "/home"
        defer { m.gone() }
        func dir(_ p: String) -> String { try? fm.createDirectory(atPath: home + "/" + p, withIntermediateDirectories: true); return home + "/" + p }
        let harbor = dir("Code/harbor"); _ = dir("Code/harbor/.git/worktrees/offline"); let web = dir("Code/harbor/web"), off = dir("Code/harbor-offline"), notes = dir("notes"), guardedPath = home + "/Documents/recipes"
        try? "gitdir: \(harbor)/.git/worktrees/offline\n".write(toFile: off + "/.git", atomically: true, encoding: .utf8)
        try? "../..\n".write(toFile: harbor + "/.git/worktrees/offline/commondir", atomically: true, encoding: .utf8)
        try? "ref: refs/heads/offline\n".write(toFile: harbor + "/.git/worktrees/offline/HEAD", atomically: true, encoding: .utf8)
        func s(_ id: String, _ cwd: String, _ days: Double = 1) -> EarlierSession { EarlierSession(id: id, account: "a", path: "/x/\(id)", cwd: cwd, last: Date().addingTimeInterval(-days * 86_400), words: id) }
        let all = [s("1", harbor), s("2", harbor), s("3", web), s("4", off), s("5", harbor + "/.claude/worktrees/x"), s("6", notes), s("7", home + "/Code/gone"), s("8", guardedPath), s("9", home + "/Downloads/zip"), s("10", "/private/tmp/scratch-1"), s("11", home)]
        EarlierFolders.look(Set(all.map(\.cwd)), home: home)
        let p = BringIn.projects(all, home: home) { _ in nil }
        func at(_ path: String) -> BringProject? { p.first { $0.path == path } }
        check("a repository, its worktree and a folder inside it are one project", at(harbor)?.sessions.count == 5 && at(harbor)?.more.contains(off) == true, p.map { "\($0.path.replacingOccurrences(of: home, with: "~")) \($0.sessions.count)" })
        check("one that is gone is known by its path", at(home + "/Code/gone")?.gone == true && at(notes)?.gone == false)
        check("a guarded one is not looked at", EarlierFolders.fact(guardedPath)?.gone == nil || FolderPlace.of(guardedPath) == nil, EarlierFolders.fact(guardedPath) ?? "nil")
        check("and says where it is", at(guardedPath)?.guarded == "Documents")
        check("places nobody means to keep", at(home + "/Downloads/zip")?.temporary == true && at("/private/tmp/scratch-1")?.temporary == true && at(harbor)?.temporary == false)
        check("the home folder is never ticked by itself", at(home)?.quiet == true)
        let real = NSHomeDirectory()
        EarlierFolders.mayLook(into: [])
        EarlierFolders.look([real + "/Documents/surely-not-there-\(getpid())"])
        check("places macOS asks about, however they are written", FolderPlace.of(real + "/documents/a") == "Documents" && FolderPlace.of(real + "/Documentsold/a") == nil && FolderPlace.of(real + "/Library/CloudStorage/GoogleDrive-somebody@example.com/a") == "Google Drive" && FolderPlace.of(real + "/Library/CloudStorage/Dropbox/a") == "Dropbox")
        check("nobody opens Documents to draw a list", EarlierFolders.fact(real + "/Documents/surely-not-there-\(getpid())")?.gone == nil && !EarlierFolders.mayLook(real + "/Desktop/x") && EarlierFolders.mayLook(real + "/Code/x"))
        check("Claude's own worktrees belong to the project, and ours", EarlierFolders.plain("/w/a/.claude/worktrees/b/c") == "/w/a" && EarlierFolders.plain("/w/a-worktrees/luar-1226") == "/w/a" && EarlierFolders.plain("/w/a-worktrees/luar-1226/web") == "/w/a/web" && EarlierFolders.plain("/w/a-worktrees") == "/w/a-worktrees")
        let removed = home + "/Code/harbor-worktrees/luar-1"
        EarlierFolders.look([removed], home: home)
        check("also once the worktree is removed", EarlierFolders.key(removed) == harbor, EarlierFolders.key(removed))
    }

    // MARK: Ticks

    private static func ticking() {
        let now = BringSample.now
        var p = BringPick(BringSample.projects, now: now)
        check("224 sessions in 18 projects", p.total == 224 && p.all.count == 18, p.total)
        check("used in the last month, more than once, still there", p.chosen.map(\.name) == ["Harbor", "Nightbus", "Fieldnotes", "Ledger", "Kiln", "Postbox", "Recipes"] && p.count == 201, (p.chosen.map(\.name), p.count))
        check("nine apart", p.minor.count == 9 && p.minorWords == "9 more, tried once or temporary" && p.minor.last?.temporary == true, p.minorWords)
        let id = BringSample.project("Fieldnotes").id, s = BringSample.project("Fieldnotes").sessions
        p.flip(id, session: s[2].id)
        check("one left out: some of them", p.tick(id) == .some && p.count(id) == 40 && BringWords.how(p.project(id)!, p) == "40 of 41 sessions")
        check("and it doesn't come along", p.taken.first { $0.id == id }?.sessions.contains { $0.id == s[2].id } == false)
        p.flip(id); check("a click on a bar takes all away", p.tick(id) == .off)
        p.flip(id); check("and the next brings all", p.tick(id) == .on)
        p.all(true); check("all of the list, not the small ones", p.isAll && p.chosen.count == 9 && p.shown.count == 9)
        p.set(p.minor[0].id, true); check("a small one hangs on the string once it is ticked", p.shown.count == 10)
        p.all(false); p.set(p.minor[0].id, false); check("nothing", p.chosen.isEmpty && p.count == 0)
        let left = BringPick(BringSample.later + BringSample.projects, decided: Set(BringSample.projects.map(\.id)), now: now)
        check("left out once, not ticked again; new ones stand above", left.chosen.map(\.name) == ["Lighthouse", "Ferry plan"] && left.main.first?.name == "Lighthouse", left.chosen.map(\.name))
        var more = BringPick(Array(BringSample.projects.prefix(3)), now: now)
        more.set(BringSample.projects[1].id, false)
        more.renew(BringSample.projects)
        check("more is read: what was unticked stays so", more.tick(BringSample.projects[1].id) == .off && more.tick(BringSample.projects[0].id) == .on && more.all.count == 18)
        check("words", BringWords.sources(BringSample.projects).hasSuffix("from VS Code") && BringWords.list(["a", "b", "c"]) == "a, b and c" && BringWords.sources([BringSample.projects[6]]).isEmpty == false)
        check("a question of macOS's is for ticked ones only", BringPick(BringSample.projects, now: now).asking?.name == "Recipes" && more.asking?.name == "Recipes")
    }

    // MARK: What is decided, and undone

    private static func book() {
        let name = "bring-check-\(getpid())", d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        let b = EarlierBook(store: d)
        b.add([.init(path: "/w/a", also: ["/w/a-old"]), .init(path: "/w/b")])
        check("kept over a restart", EarlierBook(store: d).paths == ["/w/a", "/w/b"])
        let was = try? JSONDecoder().decode(EarlierBook.Kept.self, from: Data(#"{"projects":[{"path":"/w/a"}],"hidden":["1"],"decided":7,"later":true}"#.utf8))
        check("what another version wrote costs nobody the rest", was?.projects == [.init(path: "/w/a")] && was?.hidden == ["1"] && was?.decided == [], was ?? .init())
        check("another folder of it stands with it", b.home(of: "/w/a-old", standing: ["/w/a", "/w/b"]) == "/w/a" && b.home(of: "/w/c", standing: ["/w/a"]) == "/w/c")
        b.hide(["1", "2"]); b.unhide(["1"])
        check("hidden and back", b.isHidden("2") && !b.isHidden("1"))
        b.moved("/w/a", to: "/v/a")
        check("a project that moved keeps its place and its old sessions", b.paths == ["/v/a", "/w/b"] && b.home(of: "/w/a", standing: ["/v/a"]) == "/v/a" && b.home(of: "/w/a-old", standing: ["/v/a"]) == "/v/a", b.kept.projects)
        b.ran(["x", "y"]); b.ran(["x"])
        check("what ran here is no news", b.ranHere("x") && b.kept.mine.count == 2)

        // Bringing in and Undo, on the shared book of this test copy
        let own = EarlierBook.shared
        own.change { $0 = .init() }
        var pick = BringPick(BringSample.projects, now: BringSample.now)
        let f = BringSample.project("Fieldnotes"), out = [f.sessions[2].id, f.sessions[3].id]
        out.forEach { pick.flip(f.id, session: $0) }
        let undo = BringIn.bring(pick.taken, of: pick)
        check("seven projects stand in the sidebar", own.paths.count == 7 && own.holds(f.path), own.paths.count)
        check("what was left out is hidden there, and can come back", Set(own.kept.hidden) == Set(out))
        check("what wasn't chosen isn't ticked the next time", own.kept.decided.count == 11, own.kept.decided.count)
        undo()
        check("Undo takes all of it back", own.paths.isEmpty && own.kept.hidden.isEmpty && own.kept.decided.isEmpty)
        check("and the sheet opens with the ticks there were", BringPick(BringSample.projects, kept: BringIn.kept, now: BringSample.now).on == pick.on)
        BringIn.kept = [:]
        own.change { $0 = .init() }
    }

    // MARK: Earlier

    private static func key(_ v: NSView, _ code: UInt16, _ c: String = "", _ m: NSEvent.ModifierFlags = []) {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m, timestamp: 0, windowNumber: v.window?.windowNumber ?? 0, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) else { return }
        if m.contains(.command) { _ = v.window?.performKeyEquivalent(with: e) } else { (v.window?.firstResponder ?? v).keyDown(with: e) }
    }
    private static func earlier() {
        let (set, world) = BringPreview.stage("earlier", NSSize(width: 1000, height: 700), true)
        guard let page = BringPreview.kept as? ProjectPage else { check("the page", false); return }
        let e = page.past
        wait(0.1)
        check("shut: two, and how many there are", e.rowsForChecks.count == 2 && e.head.more.title == "Show all \(e.facts.total)" && e.facts.total == 60 && e.facts.hidden.count == 2, (e.rowsForChecks.count, e.head.more.title, e.facts.total))
        e.head.more.perform(); wait(0.2)
        check("open: headings of time, a search, only the rows in sight", e.isOpen && !e.find.isHidden && e.items.contains(.label("This week")) && e.rowsForChecks.count < 40 && e.items.count > 60, (e.rowsForChecks.count, e.items.count))
        check("the keyboard is in the search", (set.window.firstResponder as? NSTextView)?.delegate === e.find || e.find.field.currentEditor() != nil)
        let clip = page.column.scroll.contentView
        page.column.scroll(to: 1500); wait(0.1)
        let top = e.head.convert(NSPoint(x: 0, y: e.head.above), to: page.view).y
        check("the heading stays at the top while the list goes by", e.head.isStuck && abs(e.head.convert(NSPoint.zero, to: page.view).y) < 1 || top < 60, (top, clip.bounds.minY))
        check("rows further down are there now", e.rowsForChecks.allSatisfy { r in r.frame.maxY > 0 } && !e.rowsForChecks.isEmpty)
        e.find.stringValue = "map november"; e.find.onChange?("map november"); wait(0.1)
        let found = e.items.compactMap { i -> PastSession? in if case .past(let p) = i { return p }; return nil }
        check("every word is found, a month too", !found.isEmpty && found.allSatisfy { SessionDays.words($0.modified, world.now).contains("November") && ("\($0.title ?? "") \($0.firstPrompt ?? "")").lowercased().contains("map") }, found.map { $0.title ?? "" })
        e.find.onSubmit?(""); wait(0.05)
        check("Return goes on with the first", world.said.last == "resume " + (found.first?.sessionId ?? "?"), world.said.last ?? "")
        _ = e.find.onCancel?(); wait(0.05)
        check("Escape empties the search first", e.query.isEmpty && e.isOpen)
        _ = e.find.onMove?(1); wait(0.05)
        check("↓ goes into the rows", set.window.firstResponder === e && e.cursor != nil)
        let first = e.rowsForChecks.first?.past
        key(e, 51); wait(0.1)
        check("⌫ hides it", e.facts.hidden.first?.sessionId == first?.sessionId && e.facts.total == 59 && world.said.last == "hide " + (first?.sessionId ?? ""), (e.facts.total, world.said.last ?? ""))
        check("and the keyboard is on the next one", set.window.firstResponder === e && e.cursor != nil)
        e.showHiddenForPicture(); wait(0.1)
        if let h = e.facts.hidden.first { e.onBack?(h) }; wait(0.1)
        check("Bring back brings it back", e.facts.total == 60 && e.facts.hidden.count == 2, e.facts.total)
        page.column.scroll(to: 0); wait(0.1)
        e.renameForPicture(0); wait(0.05)
        let field = e.subviews.compactMap { $0 as? EarlierRow }.flatMap(\.subviews).compactMap { $0 as? MTextField }.first
        field?.stringValue = "My own name"; field?.onSubmit?("My own name"); wait(0.1)
        check("renamed where it stands", world.said.contains { $0.hasPrefix("rename ") && $0.hasSuffix("My own name") } && e.facts.past.contains { $0.title == "My own name" }, world.said.last ?? "")
        key(e, 53); wait(0.1)
        check("Escape folds the list", !e.isOpen && e.rowsForChecks.count == 2, e.rowsForChecks.count)
        var f = EarlierFacts(past: Array(e.facts.past.prefix(9)))
        f.fresh = Set(f.past.prefix(6).map(\.sessionId)); f.since = world.now.addingTimeInterval(-4 * 86_400)
        check("six new since Monday", f.news(world.now)?.hasPrefix("Six new from ") == true && f.news(world.now)?.hasSuffix("since Monday") == true, f.news(world.now) ?? "nil")
        check("found letters", EarlierSection.hits("map the", "Speed up the berth map") == [NSRange(location: 9, length: 3), NSRange(location: 19, length: 3)], EarlierSection.hits("map the", "Speed up the berth map"))
        page.setVisible(false)
        check("leaving the page: what was new has been seen", world.said.contains("left /demo/harbor"))
        set.window.orderOut(nil)
    }

    // MARK: The sheet

    private static func sheet() {
        let (set, _) = BringPreview.stage("many", NSSize(width: 1280, height: 800), true)
        let (v, sheet) = BringPreview.open(BringSample.facts("many"), "many", in: set.window)
        wait(0.1)
        check("the keyboard is in the list, on the first one", set.window.firstResponder === v.list && v.at == BringSample.projects[0].id)
        key(v, 125); wait(0.02); check("↓ walks and shows", v.at == v.pick.main[1].id)
        key(v, 49, " "); check("Space ticks", v.pick.tick(v.at!) == .off && v.yes.title == "Bring in 6 projects", v.yes.title)
        check("its lantern goes out", v.string.hung[v.at!]?.lamp.state == .plain)
        key(v, 49, " ")
        key(v, 40, "k"); check("a letter jumps", v.at.flatMap(v.pick.project)?.name == "Kiln", v.at ?? "")
        key(v, 124); wait(0.02); check("→ goes into the sessions", set.window.firstResponder === v.sessions && v.sessions.litSession != nil)
        key(v, 125); key(v, 49, " "); check("Space leaves one out", v.pick.count(v.at!) == 20 && v.pick.tick(v.at!) == .some, v.pick.count(v.at!))
        check("Escape comes back first", v.escape() && set.window.firstResponder === v.list && !v.escape())
        key(v, 0, "a", .command); check("⌘A: all", v.pick.isAll)
        key(v, 0, "a", .command); check("⌘A again: none", v.pick.chosen.isEmpty && !v.yes.isEnabled && v.yes.title == "Nothing chosen")
        v.string.onPress?(BringSample.projects[0].id); check("a lantern is its tick", v.pick.chosen.count == 1 && v.at == BringSample.projects[0].id)
        key(v, 119); key(v, 124); wait(0.02); check("→ opens the small ones", v.minorOpen)
        var got: ([BringProject], [BringFlight.Lamp])?
        v.onBring = { t, _, l in got = (t, l) }
        key(v, 0, "a", .command); wait(0.02)
        key(v, 126); key(v, 36, "\r"); wait(0.3) { got != nil }
        check("Return brings in, macOS asked before", got?.0.count == 10 || got?.0.count == 9, got?.0.count ?? -1)
        check("every one with its lantern", got.map { $0.0.count == $0.1.count && $0.1.allSatisfy { $0.from.width > 20 } } == true)

        // One is closed in VS Code while the sheet is open
        var f = BringSample.facts("running")
        let p = f.projects.firstIndex { $0.name == "Harbor" }!, r = f.projects[p].sessions.firstIndex { $0.run != nil }!
        let (v2, s2) = BringPreview.open(f, "many", in: set.window)
        wait(0.05)
        check("one runs elsewhere: Go to it, and nothing else", v2.sessions.items.contains { if case .run(let s) = $0 { return s.run?.shut == false }; return false })
        f.projects[p].sessions[r].run?.shut = true
        v2.renew(f); wait(0.05)
        check("closed there: it comes in with the others", v2.sessions.items.contains(.say("It comes in with the others.")) && v2.pick.tick(f.projects[p].id) == .on)
        v2.located("/demo/Work/contact-sheet", "/demo/Archive/contact-sheet")
        check("a folder that was found: ticked, and at its new place", v2.pick.tick("/demo/Work/contact-sheet") == .on && v2.pick.project("/demo/Work/contact-sheet")?.isMissing == false)
        v2.answered("Documents", false)
        check("macOS said no: said there, orange on the string", v2.pick.project("/demo/Documents/recipes").map { BringString.state($0, v2.pick) == .glowing && BringWords.tail($0, BringSample.now).words == "Not allowed" } == true)
        check("and it can still be brought in, to read", v2.pick.asking == nil && v2.pick.taken.contains { $0.name == "Recipes" })
        for (state, title) in [("nothing", "No sessions here yet"), ("here", "Everything is here"), ("reading", "Reading your sessions"), ("one", "41 sessions in Fieldnotes"), ("later", "8 new sessions in 2 projects")] {
            let x = BringPreview.open(BringSample.facts(state), state, in: set.window).0
            check("\(state): \(title)", all(MWords.self, x).contains { $0.text == title }, all(MWords.self, x).map(\.text).prefix(3))
        }
        // read a moment later
        let slow = BringPreview.open(BringSample.facts("reading"), "reading", in: set.window).0
        slow.renew(BringSample.facts("many")); wait(0.05)
        check("read a moment later: it is simply there", slow.kind == .many && slow.at != nil && slow.yes.isEnabled)
        _ = (sheet, s2)
        MSheet.current?.dismiss()
        set.window.orderOut(nil)
    }
    private static func all<T: NSView>(_ t: T.Type, _ v: NSView) -> [T] { v.subviews.flatMap { s in ((s as? T).map { [$0] } ?? []) + all(t, s) } }

    /// At every size: the words clear of the lanterns, the foot clear of its buttons, nothing outside its place.
    private static func sizes() {
        for z in [NSSize(width: 760, height: 480), NSSize(width: 800, height: 600), NSSize(width: 1000, height: 700), NSSize(width: 1280, height: 800), NSSize(width: 1800, height: 1100)] {
            for state in BringSample.states {
                let (set, _) = BringPreview.stage(state, z, true), v = BringPreview.open(BringSample.facts(state), state, in: set.window).0
                wait(0.02)
                v.layoutSubtreeIfNeeded()
                let here = "\(state) \(Int(z.width))x\(Int(z.height))"
                func at(_ x: NSView) -> NSRect { x.convert(x.bounds, to: v) }
                let words = all(MWords.self, v).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.text.isEmpty }
                let strip = words.filter { at($0).maxY < 175 && $0.superview?.superview === v.string.superview }
                for h in v.string.hung.values { let r = at(h); check("\(here): no words under a lantern", !strip.contains { at($0).insetBy(dx: 0, dy: 2).intersects(r) }, r); check("\(here): a lantern is whole", r.minX > 0 && r.maxX < v.bounds.width && r.maxY < BringInView.strip(z.height - 32, v.kind) + 1, r) }
                for w in strip { check("\(here): the words are on the strip", at(w).minY >= 0 && at(w).maxY <= BringInView.strip(z.height - 32, v.kind) + 1, (w.text, at(w))) }
                let foot = words.filter { $0.superview === v && at($0).minY >= v.bounds.height - BringInView.footHeight - 1 }
                for w in foot { check("\(here): the foot is one of two lines, inside, beside the buttons", at(w).maxY <= v.bounds.height - 4 && at(w).maxX <= at(v.no).minX && w.intrinsicContentSize.height <= 33, (w.text, at(w))) }
                check("\(here): the buttons are inside", at(v.yes).maxX <= v.bounds.width && (v.yes.isHidden || !at(v.yes).intersects(at(v.no))))
                for r in v.list.rowsForChecks where v.kind == .many { check("\(here): a name has room", r.nameEnds - 60 > 60, r.nameEnds) }
                if state == "closed" { check("\(here): the account that can't be read is said", v.saysWho) }
                if v.kind == .many, state != "minor" { check("\(here): the one looked at is in sight", v.list.rowsForChecks.contains { $0.id == v.at && $0.convert($0.bounds, to: v.list).minY > -1 && $0.convert($0.bounds, to: v.list).maxY < v.list.bounds.height + 1 }) }
                if v.kind == .many || v.kind == .one { check("\(here): rows to see", v.sessions.frame.height > 150 && (v.kind == .one || v.list.frame.height > 150), v.sessions.frame) }
                MSheet.current?.dismiss()
                set.window.orderOut(nil)
            }
        }
    }
}
#endif
