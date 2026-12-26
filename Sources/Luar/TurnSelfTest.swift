// Compiled out of the shipped build, like the other self-tests (TerminalSelfTest.swift).
#if !MOCHI_LEAN
import Foundation

/// Headless checks for Diff › This turn (TurnSnapshots, TurnEvidence, TurnChanges, UndoLog):
///
///     .build/debug/Luar --term-selftest turns
///
/// Everything happens in throwaway folders under $MOCHI_TURN_TEST_DIR (else $TMPDIR), with a Trash and a copies
/// folder of their own: nothing reaches the person's Trash, caches or repositories.
enum TurnSelfTest {
    nonisolated(unsafe) private static var failed = 0
    nonisolated(unsafe) private static var dir = ""
    private static let fm = FileManager.default

    private static func check(_ name: String, _ ok: Bool, _ info: Any? = nil) {
        if !ok { failed += 1 }
        print("{\"check\":\"\(name)\",\"ok\":\(ok)" + (ok || info == nil ? "" : ",\"got\":\"\(String(describing: info!).replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\n", with: " | "))\"") + "}")
    }

    static func run() -> Bool {
        let under = ProcessInfo.processInfo.environment["MOCHI_TURN_TEST_DIR"] ?? NSTemporaryDirectory()
        dir = TurnChanges.normalize(under + "/mochi-turns-\(getpid())")
        try? fm.createDirectory(atPath: dir + "/trash", withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: dir) }
        TurnSnapshots.baseOverride = dir + "/copies"
        TurnChanges.trash = { p in
            let to = dir + "/trash/" + UUID().uuidString
            try fm.moveItem(atPath: p, toPath: to)
            return to
        }
        shellEdits()
        sharedFolder()
        races()
        certainty()
        bytes()
        repositories()
        limits()
        plainFolder()
        safety()
        print("{\"failed\":\(failed)}")
        return failed == 0
    }

    // MARK: Helpers

    /// One throwaway folder with a session in it.
    private final class Folder {
        let root: String
        let session: String
        var transcript: String { root + ".log/" + session + ".jsonl" }
        private(set) var started = Date()
        private var log: [[String: Any]] = []
        private var agent: [[String: Any]] = []
        private var tools = 0

        init(_ name: String, git: Bool = true, session: String = "s1", root: String? = nil) {
            self.root = root ?? TurnSelfTest.dir + "/" + name
            self.session = session
            try? fm.createDirectory(atPath: self.root, withIntermediateDirectories: true)
            try? fm.createDirectory(atPath: self.root + ".log", withIntermediateDirectories: true)
            if git, root == nil { self.git("init", "-q", "-b", "main") }
        }

        @discardableResult
        func git(_ args: String...) -> Git.Output { Git.run(["-c", "user.name=t", "-c", "user.email=t@localhost", "-c", "commit.gpgsign=false"] + args, in: root) }
        func commit() { git("add", "-A"); git("commit", "-q", "-m", "x") }

        func write(_ rel: String, _ text: String) { write(rel, Data(text.utf8)) }
        func write(_ rel: String, _ data: Data) {
            let p = root + "/" + rel
            try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if let fh = FileHandle(forWritingAtPath: p) { try? fh.truncate(atOffset: 0); try? fh.write(contentsOf: data); try? fh.close() }
            else { fm.createFile(atPath: p, contents: data) }
        }
        func read(_ rel: String) -> String? { fm.contents(atPath: root + "/" + rel).map { String(decoding: $0, as: UTF8.self) } }
        func exists(_ rel: String) -> Bool { access(root + "/" + rel, F_OK) == 0 }
        func remove(_ rel: String) { try? fm.removeItem(atPath: root + "/" + rel) }

        private func iso(_ d: Date) -> String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.string(from: d)
        }

        /// The prompt, and (unless `unseen`) Mochi's step.
        func start(unseen: Bool = false) {
            Thread.sleep(forTimeInterval: 0.02)
            started = Date()
            log = [["type": "file-history-snapshot", "messageId": "p-\(Int(started.timeIntervalSince1970 * 1000))", "cwd": root,
                    "snapshot": ["timestamp": iso(started), "trackedFileBackups": [String: Any]()]]]
            agent = []
            save()
            if !unseen { _ = TurnSnapshots.stepNow(root, marks: [.init(session: session, transcript: transcript, start: true, at: started.timeIntervalSince1970)]) }
            Thread.sleep(forTimeInterval: 0.02)
        }

        func end() {
            Thread.sleep(forTimeInterval: 0.02)
            log.append(["type": "system", "subtype": "turn_duration", "timestamp": iso(Date())])
            save()
            _ = TurnSnapshots.stepNow(root, marks: [.init(session: session, transcript: transcript, start: false, at: Date().timeIntervalSince1970)])
        }

        /// An edit tool's call, made for real, as the transcript has it. The main session's also gets its history entry.
        func tool(_ name: String, _ rel: String, _ input: [String: Any], agent sub: Bool = false, result: [String: Any]? = nil) {
            tools += 1
            let id = "t\(tools)", path = root + "/" + rel, from = Date()
            var full = input
            full["file_path"] = path
            let before = fm.contents(atPath: path)
            var lines: [[String: Any]] = [["type": "assistant", "timestamp": iso(from),
                                           "message": ["content": [["type": "tool_use", "id": id, "name": name, "input": full]]]]]
            if !sub, !log.contains(where: { $0["trackingPath"] as? String == rel }) {
                var backup: Any = NSNull()
                if let before {
                    let history = root + ".log/file-history/" + session
                    try? fm.createDirectory(atPath: history, withIntermediateDirectories: true)
                    fm.createFile(atPath: history + "/\(id)@v1", contents: before)
                    backup = "\(id)@v1"
                }
                lines.append(["type": "file-history-delta", "snapshotMessageId": log[0]["messageId"]!, "trackingPath": rel, "timestamp": iso(Date()),
                              "backup": ["backupFileName": backup, "version": 1, "backupTime": iso(Date()), "realParentDir": (path as NSString).deletingLastPathComponent]])
            }
            if name == "Write" { write(rel, input["content"] as! String) }
            else if let old = input["old_string"] as? String, let now = read(rel) { write(rel, now.replacingOccurrences(of: old, with: input["new_string"] as! String)) }
            var done: [String: Any] = ["type": "user", "timestamp": iso(Date()), "message": ["content": [["type": "tool_result", "tool_use_id": id, "content": "ok"]]]]
            if let result { done["toolUseResult"] = result }
            lines.append(done)
            if sub { agent += lines } else { log += lines }
            save()
        }

        /// A shell command of Claude's that Claude Code saw change `files`.
        func shell(_ command: String, changed files: [String], _ work: () -> Void) {
            tools += 1
            log.append(["type": "assistant", "timestamp": iso(Date()), "message": ["content": [["type": "tool_use", "id": "t\(tools)", "name": "Bash", "input": ["command": command]]]]])
            work()
            log.append(["type": "user", "timestamp": iso(Date()), "message": ["content": [["type": "tool_result", "tool_use_id": "t\(tools)", "content": ""]]],
                        "toolUseResult": ["stdout": "", "bashEditDiff": ["changedFiles": files.map { root + "/" + $0 }]]])
            save()
        }

        private func save() {
            func text(_ l: [[String: Any]]) -> Data { l.reduce(into: Data()) { $0 += (try? JSONSerialization.data(withJSONObject: $1)) ?? Data(); $0.append(10) } }
            try? text(log).write(to: URL(fileURLWithPath: transcript))
            let subs = root + ".log/" + session + "/subagents"
            try? fm.removeItem(atPath: subs)
            guard !agent.isEmpty else { return }
            try? fm.createDirectory(atPath: subs, withIntermediateDirectories: true)
            try? text(agent).write(to: URL(fileURLWithPath: subs + "/agent-a1.jsonl"))
        }

        func turn(idle: Bool = true) -> TurnChanges.Turn {
            TurnChanges.fullTurn(transcript: transcript, configDirs: [root + ".log"], folder: root, idle: idle)
                ?? TurnChanges.Turn(promptId: "none", finished: false, entries: [])
        }

        /// What the dialog would show: relative path → check.
        func checks(_ t: TurnChanges.Turn) -> [String: TurnChanges.Check] {
            let states = t.entries.map { TurnChanges.state(of: $0) }.filter { !$0.unchanged }
            return Dictionary(TurnChanges.check(states, endedAt: t.endedAt).map { (String($0.state.entry.path.dropFirst(root.count + 1)), $0) }, uniquingKeysWith: { a, _ in a })
        }

        func undo(_ picked: [TurnChanges.Check], _ t: TurnChanges.Turn) -> TurnChanges.UndoResult {
            let log = UndoLog(transcript: transcript, promptId: t.promptId, root: Git.repo(containing: root)?.root, paths: picked.map(\.state.entry.path))
            return TurnChanges.undo(picked.map(\.state.entry), turnStart: t.startedAt, seen: Dictionary(picked.map { ($0.state.entry.path, $0.digest) }, uniquingKeysWith: { a, _ in a }), log: log)
        }

        func putBack(_ t: TurnChanges.Turn) -> UndoLog.Result? { UndoLog.last(transcript: transcript, promptId: t.promptId)?.putBack() }

        /// Every file in .git with its size, time and digest: Mochi must not change any.
        func gitState() -> [String: String] {
            var out: [String: String] = [:]
            for case let p as String in fm.enumerator(atPath: root + "/.git") ?? FileManager.DirectoryEnumerator() {
                let full = root + "/.git/" + p
                let a = try? fm.attributesOfItem(atPath: full)
                out[p] = "\(a?[.size] ?? 0) \(a?[.modificationDate] ?? 0) \(TurnChanges.digest(full) ?? "-")"
            }
            return out
        }
    }

    // MARK: Checks

    private static func shellEdits() {
        let f = Folder("shell")
        f.write("a.txt", "one\ntwo\n"); f.write("gone.txt", "keep me\n"); f.write("dirty.txt", "committed\n"); f.write("same.txt", "x\n"); f.write("run.sh", "#!/bin/sh\n")
        chmod(f.root + "/run.sh", 0o755)
        f.write(".gitignore", "node_modules/\n*.log\n.env\n")
        f.commit()
        f.write("dirty.txt", "the owner's unsaved-to-git work\n")   // before the turn
        f.write("untracked.txt", "never added\n")
        f.write(".env", "KEY=1\n"); f.write("out.log", "1\n"); f.write("node_modules/m.js", "1")
        let repo = f.gitState()
        f.start()
        f.shell("sed -i '' s/two/2/ a.txt", changed: ["a.txt"]) { f.write("a.txt", "one\n2\n") }
        f.remove("gone.txt"); f.remove("untracked.txt"); f.remove("run.sh")
        f.write("dirty.txt", "ruined\n"); f.write("sub/new file é.txt", "new\n"); f.write("empty", "")
        f.write(".env", "KEY=22\n"); f.write("out.log", "22\n"); f.write("node_modules/m.js", "2"); f.write("prod.pem", "secret\n")
        f.end()
        check("repo-untouched", f.gitState() == repo, Set(f.gitState().map { "\($0)" }).symmetricDifference(repo.map { "\($0)" }))
        let t = f.turn(), c = f.checks(t)
        check("shell-lists-all", Set(c.keys) == ["a.txt", "gone.txt", "untracked.txt", "run.sh", "dirty.txt", "sub/new file é.txt", "empty", ".env", "out.log", "prod.pem"], c.keys.sorted())
        check("shell-compared", t.compared && t.said.isEmpty && t.notUndone.isEmpty, t.notUndone)
        check("shell-none-selected", c.values.allSatisfy { $0.state.entry.group == .also && ($0.caution != nil || !$0.restorable) })
        check("shell-names-command", c["a.txt"]?.caution?.contains("sed -i") == true, c["a.txt"]?.caution)
        check("secret-listed-not-restorable", c[".env"]?.restorable == false && c["out.log"]?.restorable == false, c[".env"]?.state.entry.lost)
        let secretSeen = (fm.enumerator(atPath: dir + "/copies")?.allObjects as? [String] ?? []).contains { p in
            ["KEY=1\n", "KEY=22\n", "secret\n"].contains { p.hasSuffix(TurnSnapshots.blobId(Data($0.utf8), length: 40).dropFirst(2)) }
        }
        check("secret-never-copied", !secretSeen)
        let pick = c.values.filter(\.restorable)
        let r = f.undo(pick, t)
        check("undo-all", r.failed.isEmpty && r.skipped.isEmpty && r.restored == 5 && r.trashed == 3, r)
        check("undo-contents", f.read("a.txt") == "one\ntwo\n" && f.read("gone.txt") == "keep me\n" && f.read("untracked.txt") == "never added\n"
            && f.read("dirty.txt") == "the owner's unsaved-to-git work\n" && !f.exists("sub/new file é.txt") && !f.exists("prod.pem") && f.read(".env") == "KEY=22\n")
        check("undo-keeps-executable", access(f.root + "/run.sh", X_OK) == 0)
        check("undone-turn-empty", Set(f.checks(f.turn()).keys) == [".env", "out.log"], f.checks(f.turn()).keys.sorted())
        check("repo-untouched-by-undo", f.gitState() == repo)
        f.write("untracked.txt", "edited after the undo\n")
        let b = f.putBack(t)
        check("put-back", b?.failed.isEmpty == true && b?.changed == ["untracked.txt"] && f.read("a.txt") == "one\n2\n" && !f.exists("gone.txt")
            && f.read("dirty.txt") == "ruined\n" && f.read("sub/new file é.txt") == "new\n" && f.read("prod.pem") == "secret\n" && f.read("untracked.txt") == "edited after the undo\n", b)
        check("put-back-once", f.putBack(t) == nil)
        // The next turn starts from here.
        f.start(); f.write("a.txt", "three\n"); f.end()
        check("next-turn-alone", Set(f.checks(f.turn()).keys) == ["a.txt"], f.checks(f.turn()).keys.sorted())
        // Between turns is nobody's turn.
        f.write("a.txt", "the owner\n")
        f.start(); f.write("b.txt", "b"); f.end()
        check("between-turns-left-out", Set(f.checks(f.turn()).keys) == ["b.txt"], f.checks(f.turn()).keys.sorted())
        check("private-folder", ((try? fm.attributesOfItem(atPath: dir + "/copies"))?[.posixPermissions] as? Int) == 0o700)
    }

    private static func sharedFolder() {
        let a = Folder("shared"), b = Folder("shared", session: "s2", root: a.root)
        a.write("x.txt", "x\n"); a.write("y.txt", "y\n"); a.write("z.txt", "z\n"); a.commit()
        a.start()
        a.write("x.txt", "x by a\n")
        b.start()                       // a second session starts in the middle of the first one's turn
        b.tool("Write", "y.txt", ["content": "y by b\n"])
        b.end()
        a.write("z.txt", "z by a\n")
        a.end()
        let c = a.checks(a.turn())
        check("shared-whole-turn", Set(c.keys) == ["x.txt", "y.txt", "z.txt"], c.keys.sorted())
        check("shared-names-other-session", c["y.txt"]?.caution == "Edited by another Claude session", c["y.txt"]?.caution)
        check("shared-other-turn", Set(b.checks(b.turn()).keys) == ["y.txt"], b.checks(b.turn()).keys.sorted())
        // Changed again after the turn: said, and never undone against a stale look.
        a.write("x.txt", "later\n")
        let t = a.turn(), later = a.checks(t)
        check("after-turn-said", later["x.txt"]?.caution == "Edited after the turn ended", later["x.txt"]?.caution)
        a.write("x.txt", "later still\n")
        let r = a.undo([later["x.txt"]!], t)
        check("undo-skips-moving-file", r.skipped == ["x.txt"] && a.read("x.txt") == "later still\n", r)
    }

    private static func races() {
        let f = Folder("race")
        f.write("a.txt", "a\n"); f.write("b.txt", "b\n"); f.commit()
        f.start(); f.end()
        // Changed after the prompt but before Mochi's step.
        f.start(unseen: true)
        f.write("a.txt", "too soon\n")
        _ = TurnSnapshots.stepNow(f.root, marks: [.init(session: "s1", transcript: f.transcript, start: true, at: f.started.timeIntervalSince1970)])
        f.write("b.txt", "in time\n")
        f.end()
        var c = f.checks(f.turn())
        check("race-listed", c["a.txt"]?.restorable == false && c["b.txt"]?.restorable == true, c)
        // No step at the start.
        f.start(unseen: true); f.write("a.txt", "unseen\n"); f.end()
        let t = f.turn()
        check("no-start-said", !t.compared && t.entries.isEmpty && t.said == ["\(AppName.shown) wasn’t watching when this turn began, so changes made by shell commands don’t show here."], t.said)
        check("no-start-undo-says", t.notUndone == ["\(AppName.shown) wasn’t watching when this turn began, so changes made by shell commands aren’t undone."], t.notUndone)
        // Mochi was away when the turn ended.
        f.start(); f.write("a.txt", "a2\n")
        let late = f.turn()
        c = f.checks(late)
        check("late-end", late.compared && c["a.txt"] != nil && late.notes.contains { $0.contains("see this turn end") }, late.notes)
        // While Claude works nothing is noted.
        f.start(); f.write("a.txt", "a3\n")
        check("mid-turn-no-step", !f.turn(idle: false).compared)
    }

    private static func certainty() {
        let f = Folder("certain")
        for n in ["m", "g", "h", "mix", "late", "fmt"] { f.write(n + ".txt", "one\ntwo\nthree\n") }
        f.commit()
        f.start()
        f.tool("Edit", "m.txt", ["old_string": "two", "new_string": "2"])
        f.tool("Edit", "g.txt", ["old_string": "two", "new_string": "2"], agent: true)
        f.tool("Write", "made/by-agent.txt", ["content": "hi\n"], agent: true, result: ["type": "create", "originalFile": NSNull()])
        f.tool("Write", "quiet.txt", ["content": "hi\n"], agent: true)
        f.tool("Edit", "h.txt", ["old_string": "two", "new_string": "2"], agent: true, result: ["originalFile": "one\ntwo\nthree\n"])
        f.write("mix.txt", "one\ntwo\nthree\nthe owner's line\n")
        f.tool("Edit", "mix.txt", ["old_string": "two", "new_string": "2"], agent: true)
        f.write("fmt.txt", "one\ntwo\nthree\nearlier\n")
        f.tool("Edit", "fmt.txt", ["old_string": "two", "new_string": "2"])
        f.tool("Edit", "late.txt", ["old_string": "two", "new_string": "2"])
        f.write("late.txt", "one\n2\nthree\nsomebody else\n")
        f.end()
        let t = f.turn(), c = f.checks(t)
        check("certain-all-claude", c.count == 8 && c.values.allSatisfy { $0.state.entry.group == .claude }, c.mapValues(\.caution))
        check("certain-selected", Set(c.filter { $0.value.caution == nil }.keys) == ["m.txt", "g.txt", "made/by-agent.txt", "quiet.txt", "h.txt", "fmt.txt"], c.mapValues(\.caution))
        check("mixed-not-selected", c["mix.txt"]?.caution != nil && c["late.txt"]?.caution != nil)
        check("earlier-part-said", c["fmt.txt"]?.state.entry.note?.contains("that part stays") == true, c["fmt.txt"]?.state.entry.note)
        let r = f.undo(c.values.filter { $0.caution == nil }, t)
        check("certain-undo", r.failed.isEmpty && r.skipped.isEmpty && f.read("m.txt") == "one\ntwo\nthree\n" && f.read("g.txt") == "one\ntwo\nthree\n"
            && !f.exists("made/by-agent.txt") && !f.exists("quiet.txt") && f.read("fmt.txt") == "one\ntwo\nthree\nearlier\n" && f.read("mix.txt")?.contains("owner's") == true, r)
        // Without any copy of the folder, subagents' edits still show; one with no earlier contents says so.
        let g = Folder("nosteps")
        g.write("a.txt", "a\n"); g.commit()
        g.start(unseen: true)
        g.tool("Edit", "a.txt", ["old_string": "a", "new_string": "b"], agent: true)
        let d = g.checks(g.turn())
        check("agent-without-copy", d["a.txt"]?.state.entry.group == .claude && d["a.txt"]?.restorable == false, d)
    }

    private static func bytes() {
        let f = Folder("bytes")
        f.git("config", "core.autocrlf", "true")
        f.write(".gitattributes", "*.lfs filter=fake\n")
        f.git("config", "filter.fake.clean", "echo pointer"); f.git("config", "filter.fake.smudge", "echo smudged")
        let crlf = Data("a\r\nb\r\n".utf8), bin = Data([0, 255, 13, 10, 0, 200])
        f.write("w.txt", crlf); f.write("b.bin", bin); f.write("big.lfs", "real contents\n"); f.write("mixed.txt", Data("a\r\nb\n".utf8))
        symlink("w.txt", f.root + "/link")
        Thread.sleep(forTimeInterval: 1.1)   // written in the same second as the index, git reads them again and Mochi gets a copy
        f.commit()
        f.start()
        f.write("w.txt", "x"); f.write("b.bin", "x"); f.write("big.lfs", "x\n"); f.write("mixed.txt", "x"); f.write("line\nbreak.txt", "x")
        unlink(f.root + "/link"); symlink("b.bin", f.root + "/link")
        f.end()
        let t = f.turn(), c = f.checks(t)
        check("filtered-refused", c["big.lfs"]?.restorable == false, c["big.lfs"]?.state.entry.lost)
        let r = f.undo(c.values.filter(\.restorable), t)
        check("bytes-exact", fm.contents(atPath: f.root + "/w.txt") == crlf && fm.contents(atPath: f.root + "/b.bin") == bin, r)
        // Git can't say what these bytes were; better refused than nearly right.
        check("mixed-endings-refused", r.failed == ["mixed.txt"] && f.read("mixed.txt") == "x", r.failed)
        check("link-restored", (try? fm.destinationOfSymbolicLink(atPath: f.root + "/link")) == "w.txt")
    }

    private static func repositories() {
        // No commits, nothing staged.
        let e = Folder("empty")
        e.write("a.txt", "a\n"); e.start(); e.write("a.txt", "b\n"); e.end()
        let t = e.turn(), c = e.checks(t)
        _ = e.undo(Array(c.values), t)
        check("repo-without-commits", c.count == 1 && e.read("a.txt") == "a\n", c)

        // Committing and switching branches during the turn; a nested repository; a file that becomes a folder.
        let f = Folder("moves")
        f.write("a.txt", "a\n"); f.write("p", "file\n"); f.write("inner/x", "x"); _ = Git.run(["init", "-q"], in: f.root + "/inner"); f.write("inner/y", "y")
        f.git("add", "a.txt", "p"); f.git("commit", "-q", "-m", "x")
        f.start()
        f.git("checkout", "-q", "-b", "other"); f.write("a.txt", "a2\n"); f.git("commit", "-q", "-am", "y")
        f.remove("p"); f.write("p/q.txt", "q\n")
        f.end()
        let u = f.turn(), d = f.checks(u)
        check("committed-change-listed", Set(d.keys) == ["a.txt", "p", "p/q.txt"], d.keys.sorted())
        check("branch-and-nested-said", u.notes.contains { $0.contains("main to other") } && u.notes.contains { $0.contains("inside inner") }, u.notes)

        // A linked worktree has its index elsewhere.
        let w = f.root + "-wt"
        f.git("worktree", "add", "-q", w, "main")
        let l = Folder("moves-wt", root: w)
        l.start(); l.write("a.txt", "wt\n"); l.end()
        let v = l.turn(), k = l.checks(v)
        _ = l.undo(Array(k.values), v)
        check("linked-worktree", Set(k.keys) == ["a.txt"] && l.read("a.txt") == "a\n", k)

        // In the middle of a merge conflict.
        let m = Folder("conflict")
        m.write("a.txt", "base\n"); m.commit()
        m.git("checkout", "-q", "-b", "x"); m.write("a.txt", "x\n"); m.commit()
        m.git("checkout", "-q", "main"); m.write("a.txt", "y\n"); m.commit(); m.git("merge", "x")
        let marked = m.read("a.txt")
        m.start(); m.write("a.txt", "resolved\n"); m.end()
        let n = m.turn(), o = m.checks(n)
        _ = m.undo(Array(o.values), n)
        check("mid-conflict", marked?.contains("<<<<") == true && m.read("a.txt") == marked, o)

        // A file that becomes ignored during the turn stops being copied.
        let i = Folder("ignore")
        i.write("notes.txt", "1\n"); i.write("k.txt", "k\n"); i.git("add", "k.txt"); i.git("commit", "-q", "-m", "x")
        i.start(); i.write(".gitignore", "notes.txt\nk.txt\n"); i.end()
        i.start(); i.write("notes.txt", "2\n"); i.write("k.txt", "k2\n"); i.end()
        let q = i.checks(i.turn())
        check("newly-ignored", q["notes.txt"]?.restorable == false && q["k.txt"]?.restorable == true, q.mapValues(\.state.entry.lost))
    }

    private static func limits() {
        let f = Folder("limits")
        f.write("a.txt", "a\n"); f.commit()
        f.write("big.bin", Data(count: Int(TurnSnapshots.perFile) + 1))
        f.start(); f.write("big.bin", Data(repeating: 1, count: Int(TurnSnapshots.perFile) + 1)); f.end()
        var c = f.checks(f.turn())
        check("big-listed-not-copied", c["big.bin"]?.restorable == false, c)

        TurnSnapshots.maxChanges = 20
        defer { TurnSnapshots.maxChanges = 4000 }
        f.start(); for i in 0..<40 { f.write("many/\(i).txt", "\(i)") }; f.end()
        let t = f.turn()
        check("overflow-said", t.notes.contains { $0.contains("files changed at once") }, t.notes)
        TurnSnapshots.maxChanges = 4000
        f.start(); f.write("a.txt", "after\n"); f.end()
        c = f.checks(f.turn())
        check("works-after-overflow", c["a.txt"]?.restorable == true && c.count == 1, c.keys.sorted())

        // Copies never pass the folder's share of the disk; older turns' go first.
        let g = Folder("space")
        g.write("a.txt", "a\n"); g.commit()
        for n in 0..<12 {
            g.start()
            var noise = Data(count: 3 << 20)
            noise.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            g.write("noise.bin", noise)
            g.write("a.txt", "\(n)\n")
            g.end()
        }
        let used = SupportFolder.sizeBytes(URL(fileURLWithPath: TurnSnapshots.store(for: g.root).store!.dir))
        c = g.checks(g.turn())
        check("space-capped", used <= TurnSnapshots.perRoot + (2 << 20), used)
        check("space-latest-kept", c["a.txt"]?.restorable == true && c["noise.bin"]?.restorable == true, c.mapValues(\.state.entry.lost))
    }

    private static func plainFolder() {
        let f = Folder("plain", git: false)
        f.write("a.txt", "a\n"); f.write("node_modules/x.js", "1"); f.write(".env", "K=1\n")
        f.start(); f.write("a.txt", "b\n"); f.write("new.txt", "n\n"); f.write("node_modules/x.js", "2"); f.write(".env", "K=2\n"); f.end()
        let t = f.turn(), c = f.checks(t)
        check("plain-folder", Set(c.keys) == ["a.txt", "new.txt", ".env"] && c[".env"]?.restorable == false, c.keys.sorted())
        _ = f.undo(c.values.filter(\.restorable), t)
        check("plain-undo", f.read("a.txt") == "a\n" && !f.exists("new.txt") && !f.exists(".git"))
        let g = Folder("plain-large", git: false)
        for i in 0..<2100 { g.write("d\(i % 20)/\(i)", "") }
        g.start(); g.write("d1/1", "x"); g.end()
        let u = g.turn()
        check("plain-large-said", !u.compared && u.said == ["This folder is too large to watch, so changes made by shell commands don’t show here."], u.said)
        check("plain-large-undo-says", u.notUndone == ["This folder is too large to watch, so changes made by shell commands aren’t undone."], u.notUndone)
        var nobody = u; nobody.unwatched = nil
        check("no-reason-undo-says", nobody.said.isEmpty && nobody.notUndone == ["Changes made by shell commands aren’t undone."], nobody.notUndone)
        check("broad-refused", TurnSnapshots.store(for: Paths.home.path).store == nil && TurnSnapshots.store(for: "/").store == nil)
    }

    private static func safety() {
        // A folder on the way swapped for a link: nothing may be written through it.
        let f = Folder("safety")
        f.write("d/a.txt", "a\n"); f.commit()
        f.start(); f.write("d/a.txt", "b\n"); f.end()
        let t = f.turn(), c = f.checks(t)
        let elsewhere = dir + "/elsewhere"
        try? fm.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
        fm.createFile(atPath: elsewhere + "/a.txt", contents: Data("b\n".utf8))
        f.remove("d"); symlink(elsewhere, f.root + "/d")
        let r = f.undo(Array(c.values), t)
        check("no-writing-through-links", r.failed == ["a.txt"] && fm.contents(atPath: elsewhere + "/a.txt") == Data("b\n".utf8), r)

        // Claude's own edit of a secret file is undone from its history, without another copy anywhere.
        let g = Folder("secret")
        g.write(".gitignore", ".env\n"); g.commit(); g.write(".env", "K=1\n"); chmod(g.root + "/.env", 0o600)
        g.start(); g.tool("Edit", ".env", ["old_string": "K=1", "new_string": "K=2"]); g.end()
        let u = g.turn(), d = g.checks(u)
        let s = g.undo(Array(d.values), u)
        let mode = ((try? fm.attributesOfItem(atPath: g.root + "/.env"))?[.posixPermissions] as? Int) ?? 0
        let kept = (fm.enumerator(atPath: UndoLog.base)?.allObjects as? [String] ?? []).contains { fm.contents(atPath: UndoLog.base + "/" + $0) == Data("K=2\n".utf8) }
        check("secret-undo", d[".env"]?.caution == nil && s.restored == 1 && g.read(".env") == "K=1\n" && mode == 0o600 && !kept, [s, mode, kept] as [Any])
        let b = g.putBack(u)
        check("secret-put-back", b?.restored == 1 && g.read(".env") == "K=2\n", b)
    }
}
#endif
