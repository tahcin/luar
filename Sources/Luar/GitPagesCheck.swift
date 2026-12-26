// Compiled out of the shipped build, like the other checks.
#if !MOCHI_LEAN
import AppKit

/// `Luar --component-png git <folder> --check`: the engine under the Changes page, in throwaway repositories made in
/// <folder> and nowhere else. Committing what is ticked or staged, a hook that says no, Stop, taking a commit back,
/// pushing (and being refused), settling merges and rebases to the byte. No network, no Claude, no real repository.
@MainActor enum GitPagesCheck {
    private static var failed = 0, passed = 0
    static func check(_ what: String, _ ok: Bool, _ more: @autoclosure () -> String = "") {
        if ok { passed += 1 } else { failed += 1; print("FAILED  \(what)  \(more())") }
    }
    nonisolated(unsafe) static var base = ""
    nonisolated(unsafe) static var trashed: [String] = []

    @discardableResult static func git(_ root: String, _ args: String...) -> String { git(root, args) }
    @discardableResult static func git(_ root: String, _ args: [String]) -> String {
        let r = ProcRunner.run("/usr/bin/git", ["-C", root, "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"] + args,
                               cwd: root, env: ProcessInfo.processInfo.environment, timeout: 30)
        return r.text.trimmingCharacters(in: .newlines)
    }
    static func write(_ root: String, _ path: String, _ text: String) {
        let full = root + "/" + path
        try? FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: URL(fileURLWithPath: full))
    }
    static func text(_ root: String, _ path: String) -> String { (try? String(contentsOfFile: root + "/" + path, encoding: .utf8)) ?? "(gone)" }
    static func repo(_ name: String, _ files: [String: String] = ["a.txt": "one\ntwo\nthree\n"]) -> String {
        let root = base + "/" + name
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        git(root, "init", "-q", "-b", "main")
        git(root, "config", "user.name", "Test"); git(root, "config", "user.email", "test@example.com"); git(root, "config", "commit.gpgsign", "false")
        for (p, t) in files { write(root, p, t) }
        git(root, "add", "-A"); git(root, "commit", "-qm", "Start")
        return (try? URL(fileURLWithPath: root).resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? root
    }
    private static func read(_ root: String, _ last: BranchFacts? = nil) -> ChangesFacts { ChangesWork.read(root: root, gitDir: root + "/.git", last: last) }
    static func status(_ root: String) -> String { git(root, "status", "--porcelain", "-uall") }
    /// Reads and commits at once, as the page does when nothing happens in between.
    private static func commit(_ r: String, _ branch: String, _ files: [String]?, _ message: String, _ task: ShipTask) -> ChangesWork.Outcome {
        let f = read(r)
        let known = f.files.filter { files?.contains($0.path) == true }, unknown = (files ?? []).filter { n in !known.contains { $0.path == n } }.map { ChangesFile(path: $0, abs: r + "/" + $0) }
        return ChangesWork.commit(root: r, branch: branch, choice: files == nil ? .staged(f.stagedList) : ChangesWork.choice(known + unknown, root: r), message: message, task: task)
    }
    private static func push(_ r: String, _ branch: String) -> String? {
        var f = ShipFacts.read(root: r, lookForPR: false); f.branch = branch
        return ChangesWork.push(root: r, to: f, task: ShipTask())
    }
    private static func finish(_ r: String, _ whole: [String: ConflictParts.Keep]) -> String? {
        let f = read(r)
        guard let run = f.run else { return "Nothing is being merged." }
        let picks = whole.reduce(into: [String: MergeChoice]()) { o, w in o[w.key] = MergeChoice(keep: w.value, stamp: f.conflicts.first { $0.path == w.key }?.stamp) }
        switch ChangesWork.finish(root: r, gitDir: r + "/.git", run: run, seen: f.conflicts, whole: picks, task: ShipTask()) {
        case .done: return nil
        case .no(let why): return why
        case .alsoStaged(let n): return "also staged: \(n)"
        }
    }
    private static func stop(_ r: String) -> String? {
        guard let run = read(r).run else { return "Nothing is being merged." }
        return ChangesWork.abandon(root: r, gitDir: r + "/.git", run: run, named: []).why
    }
    private static func made(_ o: ChangesWork.Outcome) -> ChangesWork.Made? { if case .done(let m) = o { return m }; return nil }

    static func run(_ folder: String) -> Never {
        base = folder + "/repos-\(ProcessInfo.processInfo.processIdentifier)"
        try? FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        // The copies and the Trash are folders here.
        TurnSnapshots.baseOverride = base + "/copies"
        TurnChanges.trash = { p in
            let to = GitPagesCheck.base + "/trash/" + UUID().uuidString
            try FileManager.default.createDirectory(atPath: GitPagesCheck.base + "/trash", withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: p, toPath: to)
            GitPagesCheck.trashed.append(to)
            return to
        }
        // MOCHI_GIT_ONLY=loss,live: only these, for a second look at a busy Mac.
        let only = ProcessInfo.processInfo.environment["MOCHI_GIT_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        func part(_ n: String, _ run: () -> Void) { if only?.contains(n) ?? true { run() } }
        part("engine") { committing(); pushing(); marks(); merging(); rebasing() }
        part("safety") { GitPagesSafety.run() }
        part("loss") { GitNoLoss.run() }
        part("open") { SafeOpenCheck.run() }
        part("trust") { GitTrustCheck.run() }
        part("words") { ActivityPrivacyCheck.run() }
        part("live") { GitPagesLive.run() }
        try? FileManager.default.removeItem(atPath: base)
        print("git pages: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }

    private static func committing() {
        let r = repo("commit", ["a.txt": "one\ntwo\nthree\n", "b.txt": "b\n", "gone.txt": "x\n", "old name.txt": "a long line that stays the same\nand another\n"])
        write(r, "a.txt", "one\nTWO\nthree\n"); write(r, "new/ü file.txt", "n1\nn2"); write(r, "b.txt", "b\nmore\n")
        try? FileManager.default.removeItem(atPath: r + "/gone.txt")
        var f = read(r)
        check("reads four files", f.ok && f.files.count == 4, "\(f.files.map(\.path))")
        check("counts a new file's lines", f.files.first { $0.kind == .untracked }?.added == 2)
        check("counts an edit", f.files.first { $0.path == "a.txt" }.map { $0.added == 1 && $0.removed == 1 } == true)
        check("nothing staged, nothing to push", f.stagedParts == 0 && f.branch?.ship.remote == nil)
        let before = status(r)
        // only what is ticked
        var o = commit(r, "main", ["a.txt", "new/ü file.txt", "gone.txt"], "Three files\n\nWith a body", ShipTask())
        let m = made(o)
        check("commits what is ticked", m?.files == 3 && status(r) == " M b.txt", "\(o) \(status(r))")
        check("keeps the message", git(r, "log", "-1", "--format=%B").hasPrefix("Three files\n\nWith a body"))
        check("counts the commit", m?.commit.subject == "Three files" && m?.commit.added == 3 && m?.commit.removed == 2, "\(String(describing: m))")
        if let m {
            check("takes it back", ChangesWork.takeBack(root: r, m) == nil)
            check("everything as it was", status(r) == before, status(r) + "\n--\n" + before)
            check("not twice", ChangesWork.takeBack(root: r, m) != nil)
        }
        // staged parts win
        git(r, "add", "b.txt"); write(r, "b.txt", "b\nmore\nand more\n")
        f = read(r)
        check("one part staged", f.stagedParts == 1 && f.files.first { $0.path == "b.txt" }.map { $0.staged && $0.unstaged && $0.added == 2 } == true, "\(f.stagedParts)")
        o = commit(r, "main", ["a.txt"], "No", ShipTask())
        if case .moved = o { check("won't mix ticked with staged", git(r, "diff", "--cached", "--name-only") == "b.txt") } else { check("won't mix ticked with staged", false, "\(o)") }
        o = commit(r, "main", nil, "Only the staged part", ShipTask())
        check("commits only what is staged", made(o) != nil && git(r, "show", "HEAD:b.txt") == "b\nmore", "\(o)")
        if let m = made(o) {
            check("takes back a staged one, still staged", ChangesWork.takeBack(root: r, m) == nil && git(r, "diff", "--cached", "--name-only") == "b.txt")
        }
        git(r, "reset", "-q")
        // a hook that says no
        write(r, ".git/hooks/pre-commit", "#!/bin/sh\necho 'Lint: a.txt has a tab' >&2\nexit 1\n"); chmod(r + "/.git/hooks/pre-commit", 0o755)
        let s = status(r)
        o = commit(r, "main", ["a.txt", "new/ü file.txt"], "Refused", ShipTask())
        check("says what the hook said", o == .failed("Lint: a.txt has a tab"), "\(o)")
        check("a refused commit leaves nothing staged", status(r) == s, status(r))
        // Stop
        write(r, ".git/hooks/pre-commit", "#!/bin/sh\nsleep 20\n")
        let task = ShipTask()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) { task.cancel() }
        o = commit(r, "main", ["a.txt"], "Stopped", task)
        check("Stop stops it", o == .stopped, "\(o)")
        check("a stopped commit leaves nothing staged", status(r) == s, status(r))
        try? FileManager.default.removeItem(atPath: r + "/.git/hooks/pre-commit")
        try? FileManager.default.removeItem(atPath: r + "/.git/index.lock")
        o = commit(r, "main", ["not there.txt"], "x", ShipTask())
        if case .moved = o { check("a file that is gone", true) } else { check("a file that is gone", false, "\(o)") }
        o = commit(r, "other", ["a.txt"], "x", ShipTask())
        if case .moved = o { check("another branch meanwhile", true) } else { check("another branch meanwhile", false, "\(o)") }
        // first commit of all
        let e = base + "/empty"; try? FileManager.default.createDirectory(atPath: e, withIntermediateDirectories: true)
        git(e, "init", "-q", "-b", "main"); git(e, "config", "user.name", "Test"); git(e, "config", "user.email", "t@example.com")
        write(e, "first.txt", "1\n")
        check("reads a repository without commits", read(e).ok && read(e).files.count == 1)
        o = commit(e, "main", ["first.txt"], "First", ShipTask())
        check("commits the first", made(o) != nil, "\(o)")
        if let m = made(o) { check("the first can't be taken back", ChangesWork.takeBack(root: e, m) != nil && git(e, "log", "--oneline").hasSuffix("First")) }
        // what Claude is given
        write(r, ".env", "TOKEN=abc123\n")
        let input = ChangesWork.commitInput(root: r, base: "HEAD", files: read(r).files)
        check("the draft sees new and changed files", input.contains("+TWO") && input.contains("+n1"))
        check("the draft never sees secrets", !input.contains("abc123") && input.contains(".env"))
        check("counts parts", ChangesWork.parts(Data("diff --git a/x b/x\n@@ -1 +1 @@\n-a\n+@@ b\n@@ -9 +9 @@\n+c\ndiff --git a/p.png b/p.png\nBinary files differ\n".utf8)) == 3)
    }

    private static func pushing() {
        let r = repo("push"), hub = base + "/hub.git"
        git(base, "init", "-q", "--bare", "-b", "main", hub)
        git(r, "remote", "add", "origin", hub); git(r, "push", "-q", "-u", "origin", "main"); git(r, "remote", "set-head", "origin", "main")
        git(r, "switch", "-q", "-c", "feat/x")
        write(r, "a.txt", "one\n2\nthree\n")
        let o = commit(r, "feat/x", ["a.txt"], "Two", ShipTask())
        var f = read(r)
        check("one to push on a new branch", f.branch?.ship.ahead == 1 && f.branch?.unpushed.map(\.subject) == ["Two"], "\(String(describing: f.branch))")
        check("knows main, and that this isn't GitHub", f.branch?.ship.isMainline == false && f.branch?.ship.onGitHub == false && f.branch?.base?.name == "origin/main")
        check("the branch's own files", f.branch?.files.map(\.path) == ["a.txt"])
        check("pushes", push(r, "feat/x") == nil)
        f = read(r, f.branch)
        check("nothing left to push", f.branch?.ship.ahead == 0 && f.head.upstream == "origin/feat/x", "\(String(describing: f.branch?.ship))")
        if let m = made(o) { check("a pushed commit stays", ChangesWork.takeBack(root: r, m) == "It has been pushed, so it stays.") }
        check("won't push another branch", push(r, "main") != nil)
        // somebody else pushed first
        let other = base + "/other"; git(base, "clone", "-q", "-b", "feat/x", hub, other)
        write(other, "z.txt", "z\n"); git(other, "add", "-A"); git(other, "commit", "-qm", "Theirs"); git(other, "push", "-q")
        write(r, "a.txt", "one\n3\nthree\n"); _ = commit(r, "feat/x", ["a.txt"], "Three", ShipTask())
        let why = push(r, "feat/x") ?? "(pushed)"
        check("a refused push says so and forces nothing", why.contains("refused") && git(hub, "log", "-1", "--format=%s", "feat/x") == "Theirs", why)
    }

    private static func marks() {
        func bytes(_ s: String) -> Data { Data(s.utf8) }
        let f = "top\r\n<<<<<<< HEAD\r\nmine\r\n=======\r\ntheirs 1\r\ntheirs 2\r\n>>>>>>> main\r\nTitle\n=======\nend"
        check("one part, windows endings", ConflictParts.read(bytes(f), swapped: false)?.first.map { $0.mine == ["mine"] && $0.theirs.count == 2 && $0.theirsLabel == "main" } == true)
        check("mine, to the byte", ConflictParts.settle(bytes(f), keep: .mine, swapped: false) == bytes("top\r\nmine\r\nTitle\n=======\nend"))
        check("theirs, to the byte", ConflictParts.settle(bytes(f), keep: .theirs, swapped: false) == bytes("top\r\ntheirs 1\r\ntheirs 2\r\nTitle\n=======\nend"))
        check("both, mine first", ConflictParts.settle(bytes(f), keep: .both, swapped: false) == bytes("top\r\nmine\r\ntheirs 1\r\ntheirs 2\r\nTitle\n=======\nend"))
        check("a rebase turns the sides", ConflictParts.settle(bytes(f), keep: .mine, swapped: true) == bytes("top\r\ntheirs 1\r\ntheirs 2\r\nTitle\n=======\nend"))
        let base3 = "<<<<<<< a\n1\n||||||| base\n0\n=======\n2\n>>>>>>> b\n"
        check("leaves the common version out", ConflictParts.settle(bytes(base3), keep: .both, swapped: false) == bytes("1\n2\n"))
        check("two dividers: no guessing", ConflictParts.read(bytes("<<<<<<< a\nTitle\n=======\nx\n=======\n2\n>>>>>>> b\n"), swapped: false) == nil)
        check("a longer underline is text", ConflictParts.read(bytes("<<<<<<< a\nTitle\n=========\n=======\n2\n>>>>>>> b\n"), swapped: false)?.first?.mine == ["Title", "========="])
        check("an open end: no guessing", ConflictParts.read(bytes("<<<<<<< a\n1\n=======\n2\n"), swapped: false) == nil)
        check("no marks, nothing to settle", ConflictParts.read(bytes("plain\n=======\n"), swapped: false) == [])
        let raw = Data([0x3C, 0x3C, 0x3C, 0x3C, 0x3C, 0x3C, 0x3C, 0x0A, 0xFF, 0xFE, 0x0A] + Array("=======\nb\n>>>>>>>\n".utf8))
        check("bytes that aren't UTF-8 stay", ConflictParts.settle(raw, keep: .mine, swapped: false) == Data([0xFF, 0xFE, 0x0A]))
    }

    static func clash(_ name: String) -> String {
        let r = repo(name, ["a.txt": "one\ntwo\nthree\nfour\nfive\nsix\nseven\n", "kept.txt": "k\n", "pic.bin": "\u{0}base", "free.txt": "f\n"])
        git(r, "switch", "-q", "-c", "feat")
        write(r, "a.txt", "one\nmine\nthree\nfour\nfive\nsix\nseven\n"); write(r, "kept.txt", "k changed\n"); write(r, "pic.bin", "\u{0}mine"); git(r, "commit", "-qam", "Mine")
        git(r, "switch", "-q", "main")
        write(r, "a.txt", "one\ntheirs\nthree\nfour\nfive\nsix\nSEVEN\n"); try? FileManager.default.removeItem(atPath: r + "/kept.txt"); write(r, "pic.bin", "\u{0}theirs")
        git(r, "commit", "-qam", "Theirs"); git(r, "switch", "-q", "feat")
        return r
    }

    private static func merging() {
        let r = clash("merge")
        git(r, "merge", "main")
        var f = read(r)
        check("three files disagree with main", f.conflicts.count == 3 && f.operation == "merge" && f.theirsName == "main" && f.mineName == "feat", "\(f.conflicts.map(\.path)) \(f.theirsName) \(f.mineName)")
        let marked = text(r, "a.txt")
        check("not before all are settled", finish(r, [:]) != nil && Git.operation(gitDir: r + "/.git") == "merge")
        var c = ChangesWork.choose(root: r, path: "a.txt", keep: .mine, swapped: false, last: nil)
        check("keeps mine, and their other line", text(r, "a.txt") == "one\nmine\nthree\nfour\nfive\nsix\nSEVEN\n", text(r, "a.txt"))
        c = ChangesWork.choose(root: r, path: "a.txt", keep: .theirs, swapped: false, last: c.choice)
        check("the choice can change", text(r, "a.txt") == "one\ntheirs\nthree\nfour\nfive\nsix\nSEVEN\n")
        if let ch = c.choice { check("and be taken back", ChangesWork.unchoose(root: r, path: "a.txt", ch) == nil && text(r, "a.txt") == marked) }
        c = ChangesWork.choose(root: r, path: "a.txt", keep: .both, swapped: false, last: nil)
        write(r, "a.txt", "by hand\n")
        check("an edit by hand is never overwritten", ChangesWork.choose(root: r, path: "a.txt", keep: .mine, swapped: false, last: c.choice).why != nil && text(r, "a.txt") == "by hand\n")
        f = read(r)
        check("settled by hand counts", f.conflicts.first { $0.path == "a.txt" }?.state == .settled)
        check("asks about the others", finish(r, ["kept.txt": .mine])?.contains("pic.bin") == true)
        check("and touched nothing meanwhile", read(r).conflicts.count == 3)
        let why = finish(r, ["kept.txt": .mine, "pic.bin": .theirs])
        check("finishes as one merge", why == nil && git(r, "rev-list", "--parents", "-1", "HEAD").split(separator: " ").count == 3 && status(r).isEmpty, "\(why ?? "") \(status(r))")
        check("with what was chosen", text(r, "kept.txt") == "k changed\n" && text(r, "pic.bin") == "\u{0}theirs" && text(r, "a.txt") == "by hand\n")

        let d = clash("drop"); git(d, "merge", "main")
        _ = ChangesWork.choose(root: d, path: "a.txt", keep: .mine, swapped: false, last: nil)
        check("their deletion", finish(d, ["kept.txt": .theirs, "pic.bin": .mine]) == nil && text(d, "kept.txt") == "(gone)" && text(d, "pic.bin") == "\u{0}mine")

        let s = clash("stop"); let was = git(s, "rev-parse", "HEAD"); git(s, "merge", "main")
        _ = ChangesWork.choose(root: s, path: "a.txt", keep: .mine, swapped: false, last: nil)
        check("stopping goes back to before", stop(s) == nil && status(s).isEmpty && git(s, "rev-parse", "HEAD") == was && text(s, "a.txt").contains("mine"))
        check("nothing to stop twice", stop(s) != nil)

        let h = clash("hand"); git(h, "merge", "main"); write(h, "pic.bin", "\u{0}a third one")
        check("a picture put there by hand is the answer", read(h).conflicts.first { $0.path == "pic.bin" }?.state == .settled)
    }

    private static func rebasing() {
        let r = clash("rebase"); git(r, "rebase", "main")
        let f = read(r)
        check("a rebase, seen from this branch", f.operation == "rebase" && f.mineName == "feat", "\(f.operation ?? "-") \(f.mineName) \(f.theirsName)")
        if case .parts(let p)? = f.conflicts.first(where: { $0.path == "a.txt" })?.state { check("mine is mine", p.first?.mine == ["mine"] && p.first?.theirs == ["theirs"], "\(p)") } else { check("mine is mine", false) }
        _ = ChangesWork.choose(root: r, path: "a.txt", keep: .mine, swapped: true, last: nil)
        let why = finish(r, ["kept.txt": .mine, "pic.bin": .mine])
        check("finishes the rebase", why == nil && Git.operation(gitDir: r + "/.git") == nil && status(r).isEmpty, "\(why ?? "") \(status(r))")
        check("with my versions on top", text(r, "a.txt") == "one\nmine\nthree\nfour\nfive\nsix\nSEVEN\n" && text(r, "kept.txt") == "k changed\n" && text(r, "pic.bin") == "\u{0}mine", text(r, "a.txt"))
        check("and my message", git(r, "log", "-1", "--format=%s") == "Mine")
    }
}
#endif
