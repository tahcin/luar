// Compiled out of the shipped build, like the other checks.
#if !MOCHI_LEAN
import AppKit

/// What the independent review of the git code found (docs/redesign/review-git.md), done again: each check is its
/// reproduction, by the finding's number, and failed on the code it was written about. Part of `--component-png git
/// <folder> --check`, in either look, because both looks stand on these functions.
@MainActor enum GitPagesSafety {
    private static func check(_ w: String, _ ok: Bool, _ m: @autoclosure () -> String = "") { GitPagesCheck.check(w, ok, m()) }
    private static var base: String { GitPagesCheck.base }
    @discardableResult private static func git(_ r: String, _ a: String...) -> String { GitPagesCheck.git(r, a) }
    private static func write(_ r: String, _ p: String, _ t: String) { GitPagesCheck.write(r, p, t) }
    private static func text(_ r: String, _ p: String) -> String { GitPagesCheck.text(r, p) }
    private static func repo(_ n: String, _ f: [String: String]) -> String { GitPagesCheck.repo("safe-" + n, f) }
    private static func status(_ r: String) -> String { GitPagesCheck.status(r) }
    private static func there(_ r: String, _ p: String) -> Bool { access(r + "/" + p, F_OK) == 0 }
    private static func rm(_ r: String, _ p: String) { try? FileManager.default.removeItem(atPath: r + "/" + p) }
    private static func shown(_ r: String, _ rev: String = "HEAD") -> [String] { git(r, "-c", "core.quotepath=off", "show", "--name-only", "--format=", rev).split(separator: "\n").map(String.init).sorted() }
    private static func script(_ path: String, _ t: String) { write((path as NSString).deletingLastPathComponent, (path as NSString).lastPathComponent, "#!/bin/sh\n" + t); chmod(path, 0o755) }

    static func run() {
        names(); marks(); stopping(); pushing(); chosen(); secrets(); discarding(); outcome(); filters(); accounts(); undoing(); finishing(); daily()
    }

    // MARK: What a day brings (PRE-RELEASE, 26 Dec)

    private static func daily() {
        // Hooks kept in the project, as husky does it, and one that hides what isn't staged while it works, as lint-staged
        // and pre-commit do. They run on the copy of the index.
        let h = repo("husky", ["a": "1\n", "b": "1\n"])
        script(h + "/.husky/pre-commit", """
        set -e
        test -n "$(git diff --cached --name-only)"
        git diff --binary > "$(git rev-parse --git-dir)/aside.patch"
        for f in $(git diff --cached --name-only --diff-filter=AM); do sed s/two/TWO/ "$f" > "$f.t"; mv "$f.t" "$f"; git add "$f"; done
        """)
        git(h, "config", "core.hooksPath", ".husky"); git(h, "add", ".husky"); git(h, "-c", "core.hooksPath=/dev/null", "commit", "-qm", "hooks")
        write(h, "a", "two\n"); write(h, "b", "mine\n")
        var o = Do.commit(h, ["a"])
        check("a hook in the project that rewrites what is staged", o.said.hasPrefix("done") && git(h, "show", "HEAD:a") == "TWO" && shown(h) == ["a"] && status(h) == " M b" && text(h, "b") == "mine\n", "\(o.said) \(shown(h)) \(status(h))")
        check("and that commit can be taken back", Do.takeBack(h, o) == nil && text(h, "a") == "TWO\n" && text(h, "b") == "mine\n", status(h))
        let p = repo("aside", ["a": "1\n", "b": "1\n"])
        script(p + "/.git/hooks/pre-commit", """
        set -e
        P="$(git rev-parse --git-dir)/aside.patch"; git diff --binary > "$P"
        git checkout -- .
        grep -q bad a && exit 1
        test ! -s "$P" || git apply "$P"
        """)
        write(p, "a", "good\n"); write(p, "b", "not chosen\n")
        o = Do.commit(p, ["a"])
        check("a hook that puts the rest aside meanwhile", o.said.hasPrefix("done") && shown(p) == ["a"] && text(p, "b") == "not chosen\n" && status(p) == " M b", "\(o.said) \(status(p)) \(text(p, "b"))")
        // A message hook, and one that says no with many lines
        let n = repo("no", ["a": "1\n"]); script(n + "/.git/hooks/commit-msg", "echo 'subject may not be empty' >&2\nexit 1\n"); write(n, "a", "2\n")
        o = Do.commit(n, ["a"])
        check("a refused message: said, and nothing is left staged", o.said.contains("subject may not be empty") && status(n) == " M a", "\(o.said) \(status(n))")

        // Signed, with a key that asks for nothing
        let s = repo("signed", ["a": "1\n"]), key = base + "/safe-key"
        let make = Process(); make.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen"); make.arguments = ["-q", "-t", "ed25519", "-N", "", "-f", key]; try? make.run(); make.waitUntilExit()
        git(s, "config", "gpg.format", "ssh"); git(s, "config", "user.signingkey", key + ".pub"); git(s, "config", "commit.gpgsign", "true"); write(s, "a", "2\n")
        o = Do.commit(s, ["a"])
        check("a signed commit", o.said.hasPrefix("done") && git(s, "cat-file", "commit", "HEAD").contains("BEGIN SSH SIGNATURE"), o.said)

        // Several commits over, more than one of them in conflict
        let r = repo("many", ["f": "1\n", "g": "1\n", "k": "1\n"])
        git(r, "switch", "-qc", "feat")
        for (x, m) in [("f", "one"), ("k", "between"), ("g", "two")] { write(r, x, "mine \(m)\n"); git(r, "commit", "-qam", m) }
        git(r, "switch", "-q", "main"); write(r, "f", "theirs\n"); write(r, "g", "theirs\n"); git(r, "commit", "-qam", "both"); git(r, "switch", "-q", "feat"); git(r, "rebase", "main")
        /// Chosen and finished, as the page does it. In a rebase the sides change places; the page and this say "mine" for ours.
        func settle(_ r: String, _ p: String, _ k: ConflictParts.Keep) -> String? { Do.choose(r, p, k) ?? Do.finish(r, [p: k]) }
        let first = settle(r, "f", .mine)
        check("the second conflict of a rebase comes up as the next one", Git.operation(gitDir: r + "/.git") == "rebase" && status(r).contains("UU g"), "\(first ?? "") \(status(r))")
        let second = settle(r, "g", .theirs)
        check("and it ends with all of it", second == nil && Git.operation(gitDir: r + "/.git") == nil && text(r, "f") == "mine one\n" && text(r, "k") == "mine between\n" && text(r, "g") == "theirs\n" && status(r).isEmpty, "\(second ?? "") \(status(r))")

        // Picking and reverting
        func two(_ n: String) -> String {
            let r = repo(n, ["f": "1\n", "o": "o\n"])
            write(r, "f", "2\n"); git(r, "commit", "-qam", "second"); write(r, "f", "3\n"); git(r, "commit", "-qam", "third")
            return r
        }
        let v = two("revert"); git(v, "revert", "--no-edit", "HEAD~1")
        check("a revert in conflict is known as one", Git.operation(gitDir: v + "/.git") == "revert", Git.operation(gitDir: v + "/.git") ?? "nothing")
        var why = settle(v, "f", .theirs)
        check("and can be finished", why == nil && text(v, "f") == "1\n" && Git.operation(gitDir: v + "/.git") == nil && git(v, "log", "-1", "--format=%s").hasPrefix("Revert"), "\(why ?? "") \(git(v, "log", "-1", "--format=%s"))")
        let c = two("pick"); git(c, "switch", "-qc", "side", "HEAD~2"); write(c, "f", "side\n"); git(c, "commit", "-qam", "side"); git(c, "cherry-pick", "main")
        why = settle(c, "f", .mine)
        check("a cherry-pick that brings nothing new doesn't lose anything", text(c, "f") == "side\n", "\(why ?? "finished") \(status(c))")
        if Git.operation(gitDir: c + "/.git") != nil { why = Do.stop(c); check("and it can still be stopped", why == nil && Git.operation(gitDir: c + "/.git") == nil && text(c, "f") == "side\n", why ?? "") }

        // A repository inside this one that stands on another commit
        let inner = repo("inner", ["s": "1\n"]), outer = repo("outer", ["a": "1\n"])
        git(outer, "-c", "protocol.file.allow=always", "submodule", "add", "-q", inner, "sub"); git(outer, "commit", "-qam", "sub")
        write(outer, "sub/s", "2\n"); git(outer + "/sub", "commit", "-qam", "inside"); write(outer, "a", "2\n")
        o = Do.commit(outer, ["a", "sub"])
        check("a repository inside this one moves on with the commit", o.said.hasPrefix("done") && Set(shown(outer)) == ["a", "sub"] && status(outer).isEmpty, "\(o.said) \(shown(outer)) \(status(outer))")

        // A large one
        let l = repo("large", ["a": "1\n"])
        for d in 0..<300 { try? FileManager.default.createDirectory(atPath: l + "/d\(d)", withIntermediateDirectories: true); for f in 0..<100 { FileManager.default.createFile(atPath: l + "/d\(d)/f\(f).txt", contents: Data("x\(d) \(f)\n".utf8)) } }
        git(l, "add", "-A"); git(l, "commit", "-qm", "many"); write(l, "a", "2\n"); write(l, "d7/f7.txt", "changed\n")
        // (the best of three: the Mac may be busy with something else)
        var start = Date(), look = 99.0
        for _ in 0..<3 { start = Date(); _ = facts(l); look = min(look, Date().timeIntervalSince(start)) }
        start = Date(); o = Do.commit(l, ["a"]); let took = Date().timeIntervalSince(start)
        check("30,000 files: a look \(String(format: "%.1f", look)) s, a commit \(String(format: "%.1f", took)) s", o.said.hasPrefix("done") && shown(l) == ["a"] && look < 6 && took < 15, o.said)
        try? FileManager.default.removeItem(atPath: l)
    }
    private static func facts(_ r: String) -> ChangesFacts { ChangesWork.read(root: r, gitDir: r + "/.git", last: nil) }

    // MARK: 2. Names are names

    private static func names() {
        let r = repo("names", ["app/[id]/page.tsx": "1\n", "app/i/page.tsx": "1\n"])
        write(r, "app/[id]/page.tsx", "2\n"); write(r, "app/i/page.tsx", "mine\n")
        _ = Do.discard(r, "app/[id]/page.tsx")
        check("2 discarding [id] leaves its neighbour alone", text(r, "app/[id]/page.tsx") == "1\n" && text(r, "app/i/page.tsx") == "mine\n", text(r, "app/i/page.tsx"))
        write(r, "app/[id]/page.tsx", "3\n"); write(r, "app/i/page.tsx", "mine\n")
        _ = Do.commit(r, ["app/[id]/page.tsx"])
        check("2 committing [id] takes only that", shown(r) == ["app/[id]/page.tsx"], "\(shown(r))")
        for n in ["*", ":!x"] {
            write(r, n, "x\n"); write(r, ".env", "KEY=1\n")
            _ = Do.commit(r, [n])
            check("2 a file called \(n) is that file", shown(r) == [n], "\(shown(r))")
        }
        let m = repo("names-merge", ["app/[id]/p": "1\n", "app/i/p": "keep\n"])
        git(m, "switch", "-qc", "theirs"); rm(m, "app/[id]/p"); git(m, "commit", "-qam", "del"); git(m, "switch", "-q", "main"); write(m, "app/[id]/p", "2\n"); git(m, "commit", "-qam", "ch"); git(m, "merge", "theirs")
        let why = Do.finish(m, ["app/[id]/p": .theirs])
        check("2 a deletion in a merge takes only that file", why == nil && !there(m, "app/[id]/p") && text(m, "app/i/p") == "keep\n", why ?? "")
        // The hooks of the repository are not to be told so: a scanner's own pattern has to go on working.
        let h = repo("names-hook", ["a.txt": "1\n"])
        script(h + "/.git/hooks/pre-commit", "git diff --cached --name-only -- '*.env' | grep -q . && { echo 'no secrets' >&2; exit 1; }\nexit 0\n")
        write(h, "x.env", "KEY=1\n")
        check("2 a hook's own patterns still work", Do.commit(h, ["x.env"]).said == "failed: no secrets", Do.commit(h, ["x.env"]).said)
        let ignored = Git.run(["check-ignore", "-z", "--stdin"], in: h, input: Data("a.log\0".utf8))
        check("2 asking what is ignored still works", ignored.status == 1 && ignored.err.isEmpty, String(decoding: ignored.err, as: UTF8.self))
    }

    // MARK: 3. Settled is settled

    private static func clash(_ n: String, _ f: String, _ attributes: String) -> String {
        let r = repo(n, [".gitattributes": attributes + "\n", f: "one\ntwo\nthree\n"])
        git(r, "switch", "-qc", "theirs"); write(r, f, "one\nTHEIRS\nthree\n"); git(r, "commit", "-qam", "theirs"); git(r, "switch", "-q", "main")
        write(r, f, "one\nMINE\nthree\n"); git(r, "commit", "-qam", "mine"); git(r, "merge", "theirs")
        return r
    }
    private static func marks() {
        for (n, f, a) in [("lock", "yarn.lock", "yarn.lock -merge"), ("svg", "a.svg", "a.svg binary")] {
            let r = clash(n, f, a)
            check("3 \(a): not settled by itself", Do.finish(r, [:]) != nil && Git.operation(gitDir: r + "/.git") == "merge" && text(r, f).contains("MINE"))
            check("3 \(a): theirs can be taken", Do.finish(r, [f: .theirs]) == nil && text(r, f).contains("THEIRS"), text(r, f))
            let h = clash(n + "-hand", f, a)
            write(h, f, "one\nBOTH\nthree\n")
            check("3 \(a): a third version by hand is the answer", Do.finish(h, [:]) == nil && text(h, f).contains("BOTH"))
        }
        let m = clash("long", "doc.rst", "doc.rst conflict-marker-size=32")
        check("3 long marks are marks", Do.finish(m, [:]) != nil && Git.operation(gitDir: m + "/.git") == "merge" && text(m, "doc.rst").contains("<<<<<<<<"), text(m, "doc.rst"))
        check("3 and can be settled", Do.choose(m, "doc.rst", .theirs) == nil && text(m, "doc.rst") == "one\nTHEIRS\nthree\n" && Do.finish(m, [:]) == nil, text(m, "doc.rst"))
        let o = clash("odd", "doc.rst", "x -text")
        write(o, "doc.rst", text(o, "doc.rst").replacingOccurrences(of: "<<<<<<<", with: "<<<<<<<<<").replacingOccurrences(of: ">>>>>>>", with: ">>>>>>>>>"))
        check("3 marks of an unexpected length aren't settled either", Do.finish(o, [:]) != nil && Git.operation(gitDir: o + "/.git") == "merge")
        let l = repo("link", ["t1": "1\n", "t2": "2\n", "t3": "3\n"]), fm = FileManager.default
        func link(_ to: String) { rm(l, "l"); try? fm.createSymbolicLink(atPath: l + "/l", withDestinationPath: to) }
        link("t1"); git(l, "add", "-A"); git(l, "commit", "-qm", "link"); git(l, "switch", "-qc", "theirs"); link("t2"); git(l, "commit", "-qam", "th"); git(l, "switch", "-q", "main"); link("t3"); git(l, "commit", "-qam", "mi"); git(l, "merge", "theirs")
        check("3 a link both sides moved isn't settled by itself", Do.finish(l, [:]) != nil && Git.operation(gitDir: l + "/.git") == "merge")
        check("3 and theirs can be taken", Do.finish(l, ["l": .theirs]) == nil && (try? fm.destinationOfSymbolicLink(atPath: l + "/l")) == "t2")
    }

    // MARK: 4. Stopping keeps what isn't the merge's

    private static func stopping() {
        let m = clash("stop-merge", "f", "")
        write(m, "helper.txt", "an hour\n"); git(m, "add", "helper.txt"); write(m, ".gitattributes", "edited\n"); git(m, "add", ".gitattributes")
        var why = Do.stop(m)
        check("4 a merge: a new staged file and a staged edit are still there", why == nil && text(m, "helper.txt") == "an hour\n" && text(m, ".gitattributes") == "edited\n" && text(m, "f").contains("MINE") && Git.operation(gitDir: m + "/.git") == nil, why ?? status(m))
        func two(_ n: String) -> String {
            let r = repo(n, ["f": "1\n", "notes": "n\n", "other": "o\n"])
            git(r, "switch", "-qc", "feat"); write(r, "f", "2\n"); git(r, "commit", "-qam", "f"); git(r, "switch", "-q", "main"); write(r, "f", "3\n"); write(r, "other", "o main\n"); git(r, "commit", "-qam", "m")
            return r
        }
        let b = two("stop-rebase"); git(b, "switch", "-q", "feat"); git(b, "rebase", "main")
        write(b, "notes", "n\nan hour of notes\n"); write(b, "other", "o main\nand mine\n")
        why = Do.stop(b)
        check("4 a rebase: notes in another file are still there", why == nil && text(b, "notes") == "n\nan hour of notes\n" && Git.operation(gitDir: b + "/.git") == nil, why ?? text(b, "notes"))
        check("4 a rebase: a file both changed goes back, and its edit is kept", text(b, "other") == "o\n" && Do.putBack() && text(b, "other") == "o main\nand mine\n", text(b, "other"))
        let c = two("stop-pick"); git(c, "cherry-pick", "feat"); write(c, "new", "new\n"); git(c, "add", "new"); write(c, "new", "new\nand more\n"); write(c, "notes", "mine\n")
        why = Do.stop(c)
        check("4 a cherry-pick: a new file, staged and changed again", why == nil && text(c, "new") == "new\nand more\n" && text(c, "notes") == "mine\n" && text(c, "f") == "3\n", (why ?? "") + status(c))
        // Another one than was asked about.
        let d = two("stop-other"); git(d, "merge", "feat")
        why = Do.stop(d) { git(d, "merge", "--abort"); git(d, "cherry-pick", "feat") }
        check("4 only the one that was asked about is stopped", why != nil && Git.operation(gitDir: d + "/.git") == "cherry-pick", why ?? "stopped")
        // A file the abort would write over, that git doesn't know.
        let u = repo("stop-unknown", ["f": "1\n", "gone": "old\n"])
        git(u, "switch", "-qc", "feat"); write(u, "f", "2\n"); git(u, "commit", "-qam", "f"); git(u, "switch", "-q", "main"); write(u, "f", "3\n"); rm(u, "gone"); git(u, "commit", "-qam", "m"); git(u, "switch", "-q", "feat"); git(u, "rebase", "main")
        write(u, "gone", "written since\n")
        why = Do.stop(u)
        check("4 a new file in the place of an old one is kept", why == nil && text(u, "gone") == "old\n" && Do.putBack() && text(u, "gone") == "written since\n", why ?? text(u, "gone"))
    }

    // MARK: 5, 10. Pushing

    private static func hub(_ n: String) -> String { let h = base + "/safe-\(n).git"; git(base, "init", "-q", "--bare", "-b", "main", h); return h }
    private static func pushing() {
        let h = hub("slow"), r = repo("slow", ["a": "1\n"])
        git(r, "remote", "add", "origin", h); git(r, "push", "-q", "-u", "origin", "main"); git(r, "switch", "-qc", "feat"); write(r, "f", "f\n"); git(r, "add", "-A"); git(r, "commit", "-qm", "feat 1"); git(r, "push", "-q", "-u", "origin", "feat"); write(r, "f", "g\n"); git(r, "commit", "-qam", "feat 2")
        git(r, "switch", "-qc", "private"); write(r, "private", "s\n"); git(r, "add", "-A"); git(r, "commit", "-qm", "PRIVATE"); git(r, "switch", "-q", "feat")
        script(base + "/slow-pack", "touch '\(base)/slow-began'\nsleep 1\nexec git receive-pack \"$@\"\n"); git(r, "config", "remote.origin.receivepack", base + "/slow-pack")
        let env = ProcessInfo.processInfo.environment, began = base + "/slow-began"
        DispatchQueue.global().async {
            while access(began, F_OK) != 0 { usleep(20_000) }
            _ = ProcRunner.run("/usr/bin/git", ["-C", r, "switch", "-q", "private"], cwd: r, env: env, timeout: 20)
        }
        let why = Do.push(r)
        check("5 a branch switched while it connects isn't sent", why == nil && git(h, "log", "-1", "--format=%s", "feat") == "feat 2" && git(r, "branch", "--show-current") == "private", (why ?? "") + git(h, "log", "-1", "--format=%s", "feat"))
        // A fork
        let up = hub("up"), fork = hub("fork"), p = repo("fork", ["a": "1\n"])
        git(p, "remote", "add", "origin", up); git(p, "remote", "add", "fork", fork); git(p, "push", "-q", "-u", "origin", "main"); git(p, "push", "-q", "fork", "main"); git(p, "config", "remote.pushDefault", "fork")
        write(p, "a", "2\n"); git(p, "commit", "-qam", "mine")
        check("10 pushes where git push would", Do.push(p) == nil && git(fork, "log", "-1", "--format=%s") == "mine" && git(up, "log", "-1", "--format=%s") == "Start", git(up, "log", "-1", "--format=%s"))
        check("10 and nothing is left to push then", ShipFacts.read(root: p, lookForPR: false).ahead == 0, "\(ShipFacts.read(root: p, lookForPR: false).ahead)")
        git(p, "config", "branch.main.pushRemote", "origin"); write(p, "a", "3\n"); git(p, "commit", "-qam", "for origin")
        check("10 the branch's own setting comes first", Do.push(p) == nil && git(up, "log", "-1", "--format=%s") == "for origin" && git(fork, "log", "-1", "--format=%s") == "mine", git(fork, "log", "-1", "--format=%s"))
    }

    // MARK: 6. What was chosen

    private static func chosen() {
        let r = repo("more", ["a": "1\n", "b": "1\n"])
        write(r, "a", "2\n"); git(r, "add", "a")
        var o = Do.commit(r, nil) { write(r, ".env", "secret=1\n"); git(r, "add", ".env") }
        check("6 something staged underneath: nothing is committed", o.said.hasPrefix("moved") && git(r, "log", "-1", "--format=%s") == "Start", o.said)
        check("6 and all of it is still staged", status(r) == "A  .env\nM  a", status(r))
        let f = repo("folder", ["config": "a\n", "b": "b\n"])
        rm(f, "config"); write(f, "config/.env", "KEY=1\n"); write(f, "config/main", "ok\n")
        o = Do.commit(f, ["config"])
        check("6 a folder where a file was doesn't come along", !shown(f).contains("config/.env") && git(f, "diff", "--cached", "--name-only").isEmpty, "\(o.said) \(shown(f))")
        let h = repo("race", ["a": "1\n", "b": "1\n"])
        script(h + "/.git/hooks/pre-commit", "unset GIT_INDEX_FILE\necho KEY=1 > .env; git add .env\n")
        write(h, "a", "2\n"); git(h, "add", "a")
        o = Do.commit(h, nil)
        check("6 staged while git was committing: it stays out, and staged", o.said.hasPrefix("done") && shown(h) == ["a"] && status(h) == "A  .env", "\(o.said) \(shown(h)) \(status(h))")
        let s = repo("race-ticked", ["a": "1\n", "b": "1\n"])
        script(s + "/.git/hooks/pre-commit", "unset GIT_INDEX_FILE\necho 2 > b; git add b\n"); write(s, "a", "2\n")
        o = Do.commit(s, ["a"])
        check("6 the same with ticked files", o.said.hasPrefix("done") && shown(s) == ["a"] && status(s) == "M  b", "\(o.said) \(shown(s)) \(status(s))")
        let e = repo("edited", ["a": "1\n"]); write(e, "a", "2\n")
        o = Do.commit(e, ["a"]) { write(e, "a", "2\nKEY=1\n") }
        check("6 a file edited since it was shown isn't committed", o.said.hasPrefix("moved") && status(e) == " M a", o.said)
        // What a hook changes and stages belongs to the commit, as ever.
        let k = repo("fixer", ["a": "1\n"]); script(k + "/.git/hooks/pre-commit", "echo fixed > a; git add a\n"); write(k, "a", "2\n")
        o = Do.commit(k, ["a"])
        check("6 a hook that tidies up still can", o.said.hasPrefix("done") && git(k, "show", "HEAD:a") == "fixed" && status(k).isEmpty, "\(o.said) \(status(k))")
    }

    // MARK: 7. Secrets

    private static func secrets() {
        let r = repo("secret", ["a": "a\n", ".env": "KEY=old\n"])
        write(r, ".env", "KEY=sk-live-123\n"); git(r, "add", ".env")
        check("7 a staged secret is only named", !Do.input(r, staged: true).contains("sk-live") && Do.input(r, staged: true).contains(".env"), Do.input(r, staged: true))
        let t = repo("textconv", [".gitattributes": "*.enc diff=dec\n", "db.enc": "1-dlo\n"])
        script(base + "/dec", "rev \"$1\"\n"); git(t, "config", "diff.dec.textconv", base + "/dec"); write(t, "db.enc", "321-drowssap\n")
        check("7 nothing is decrypted for it", !Do.input(t, staged: false).contains("password-123"), Do.input(t, staged: false))
        git(t, "add", "-A"); check("7 nor when staged", !Do.input(t, staged: true).contains("password-123"))
        let long = (1...9).map { "KEY\($0)=value-number-\($0)\n" }.joined()
        let m = repo("moved", [".env": long, "a": "a\n"])
        git(m, "mv", ".env", "settings.conf"); write(m, "settings.conf", long + "KEY10=ten\n"); git(m, "add", "-A")
        check("7 a renamed secret is still one", !Do.input(m, staged: true).contains("KEY10") && !Do.input(m, staged: true).contains("value-number"), Do.input(m, staged: true))
        git(m, "reset", "-q")
        check("7 also renamed by hand", !Do.input(m, staged: false).contains("value-number"), Do.input(m, staged: false))
        let c = repo("copied", ["a.yml": "x: 1\n"]); write(c, ".gitignore", ".env\n"); write(c, ".env", "TOKEN=abc123def456\n"); write(c, "a.yml", "x: 1\ntoken: abc123def456\n")
        check("7 nor its value in another file", !Do.input(c, staged: false).contains("abc123def456") && Do.input(c, staged: false).contains("a.yml"), Do.input(c, staged: false))
        write(base, "outside", "-----BEGIN\nabcdefabcdef\n"); try? FileManager.default.createSymbolicLink(atPath: c + "/link", withDestinationPath: base + "/outside")
        check("7 a link isn't read through", !Do.input(c, staged: false).contains("abcdefabcdef"))
        // The pull request
        git(m, "switch", "-qc", "feat"); git(m, "add", "-A"); write(m, "a", "seen\n"); write(m, ".env", "NEW=brand-new-secret\n"); git(m, "add", "-A"); git(m, "commit", "-qm", "Moved")
        let p = Do.pullRequest(m, "main")
        check("7 a pull request's text neither", p.contains("+seen") && !p.contains("value-number") && !p.contains("brand-new"), p)
    }

    // MARK: 8. Discarding

    private static func discarding() {
        let r = repo("new", ["a": "a\n"]); write(r, "new.txt", "an hour of work\n"); git(r, "add", "-N", "new.txt")
        let k = Do.kind(r, "new.txt")
        check("8 a file git only has the name of counts as new", k == .untracked, "\(String(describing: k))")
        _ = Do.discard(r, "new.txt")
        check("8 and is never emptied", text(r, "new.txt") == "an hour of work\n", text(r, "new.txt"))
        check("8 it goes to the Trash whole", Do.trash(r, "new.txt") && !there(r, "new.txt") && status(r).isEmpty, status(r))
        let inner = repo("inner", ["s": "1\n"]), outer = repo("outer", ["o": "o\n"])
        git(outer, "-c", "protocol.file.allow=always", "submodule", "--quiet", "add", inner, "sub"); git(outer, "commit", "-qm", "sub"); write(outer, "sub/s", "1\nwork\n"); git(outer, "config", "submodule.recurse", "true")
        let out = Do.discard(outer, "sub")
        check("8 a repository inside this one is left alone, and says so", !out.ok && text(outer, "sub/s") == "1\nwork\n", text(outer, "sub/s"))
        let b = repo("back", ["k": "old\n"]); rm(b, "k")
        let back = Do.bringBack(b, "k") { write(b, "k", "rewritten by someone\n") }
        check("8 bringing back never writes over what is there again", !back.ok && text(b, "k") == "rewritten by someone\n", text(b, "k"))
        let d = repo("since", ["k": "old\n"]); write(d, "k", "shown\n")
        let late = Do.discard(d, "k") { write(d, "k", "written while it was asked\n") }
        check("8 a file changed since stays", !late.ok && text(d, "k") == "written while it was asked\n", text(d, "k"))
        check("8 what is discarded can be put back", Do.discard(d, "k").ok && text(d, "k") == "old\n" && Do.putBack() && text(d, "k") == "written while it was asked\n", text(d, "k"))
    }

    // MARK: 9, 14, 15

    private static func outcome() {
        let r = repo("hook-race", ["a": "1\n", "b": "1\n"])
        script(r + "/.git/hooks/pre-commit", "[ -n \"$SKIP\" ] && exit 0\nunset GIT_INDEX_FILE; SKIP=1 git commit -q --allow-empty -m 'somebody elses commit'\necho 'lint: no' >&2; exit 1\n")
        write(r, "a", "2\n")
        let o = Do.commit(r, ["a"])
        check("9 somebody else's commit isn't ours", o.said.hasPrefix("unclear") && o.made == nil, o.said)
        check("9 and stays", git(r, "log", "-1", "--format=%s") == "somebody elses commit" && status(r) == " M a", status(r))
    }

    private static func undoing() {
        let r = repo("undo-branch", ["a": "1\n"]); write(r, "a", "2\n")
        var o = Do.commit(r, ["a"]); git(r, "switch", "-qc", "other")
        check("14 not from another branch", Do.takeBack(r, o) != nil && git(r, "log", "-1", "--format=%s", "other") == "msg" && git(r, "log", "-1", "--format=%s", "main") == "msg")
        let s = repo("undo-staged", ["a": "1\n", "b": "1\n"]); write(s, "a", "2\n"); write(s, "b", "2\n")
        o = Do.commit(s, ["a", "b"]); write(s, "a", "staged only\n"); git(s, "add", "a"); write(s, "a", "later\n")
        check("14 what was staged since stays staged", Do.takeBack(s, o) == nil && git(s, "show", ":a") == "staged only" && text(s, "a") == "later\n" && status(s) == "MM a\n M b", status(s))
        let h = hub("single"), u = repo("undo-single", ["a": "1\n"]); git(u, "push", "-q", h, "main")
        let c = base + "/safe-single-clone"; git(base, "clone", "-q", "--single-branch", "-b", "main", h, c); git(c, "config", "user.name", "Test"); git(c, "config", "user.email", "t@example.com")
        git(c, "switch", "-qc", "feat"); write(c, "a", "2\n"); o = Do.commit(c, ["a"]); git(c, "push", "-q", "origin", "feat")
        check("14 pushed from a clone that doesn't follow the branch: it stays", Do.takeBack(c, o) != nil && git(c, "log", "-1", "--format=%s") == "msg")
        write(c, "a", "3\n"); o = Do.commit(c, ["a"])
        check("14 one that wasn't pushed can go", Do.takeBack(c, o) == nil && git(c, "rev-list", "--count", "HEAD") == "2", git(c, "log", "--oneline"))
        let m = repo("undo-merge", ["a": "1\n"]); git(m, "switch", "-qc", "t"); write(m, "t", "t\n"); git(m, "add", "-A"); git(m, "commit", "-qm", "t"); git(m, "switch", "-q", "main"); write(m, "m", "m\n"); git(m, "add", "-A"); git(m, "commit", "-qm", "m")
        write(m, "a", "2\n"); git(m, "add", "a")
        o = Do.commit(m, nil) { git(m, "stash", "-q"); git(m, "merge", "-q", "--no-commit", "t") }
        let two = git(m, "log", "-1", "--format=%p").split(separator: " ").count
        check("14 a merge is never undone as if it were a commit", (two < 2 && o.made == nil) || Do.takeBack(m, o) != nil, "\(o.said) \(two)")
    }

    private static func finishing() {
        func gone(_ n: String) -> String {
            let r = repo(n, ["k": "1\n"])
            git(r, "switch", "-qc", "theirs"); rm(r, "k"); git(r, "commit", "-qam", "del"); git(r, "switch", "-q", "main"); write(r, "k", "2\n"); git(r, "commit", "-qam", "ch"); git(r, "merge", "theirs")
            return r
        }
        let r = gone("hand-delete")
        let why = Do.finish(r, ["k": .theirs]) { write(r, "k", "2\nan hour of new work\n") }
        check("15 a file edited after \"deleted\" was chosen stays", why != nil && text(r, "k") == "2\nan hour of new work\n", why ?? "deleted")
        check("15 chosen again, it goes to the Trash first", Do.finish(r, ["k": .theirs]) == nil && !there(r, "k") && Do.lastTrashed()?.contains("an hour") == true)
        let s = gone("extra")
        write(s, "extra.txt", "x\n"); git(s, "add", "extra.txt")
        let more = Do.finish(s, ["k": .mine])
        check("6 what else is staged is named before a merge is finished", more == "also: extra.txt" && Git.operation(gitDir: s + "/.git") == "merge", more ?? "finished")
    }

    // MARK: 11, 13

    private static func filters() {
        let r = repo("filter", [".gitattributes": "c.txt filter=scrub\n", "c.txt": "x\n"]), bin = NSHomeDirectory()
        git(r, "config", "filter.scrub.clean", "safe-scrub-\(ProcessInfo.processInfo.processIdentifier)")
        write(r, "c.txt", "key sk-live-123\n")
        let o = Do.commit(r, ["c.txt"])
        check("11 a filter that can't run stops it", !o.said.hasPrefix("done") && !git(r, "show", "HEAD:c.txt").contains("sk-live") && status(r) == " M c.txt", o.said)
        _ = Git.stage(root: r, paths: ["c.txt"])
        check("11 staging too", !git(r, "show", ":c.txt").contains("sk-live"), git(r, "show", ":c.txt"))
        // The app's own PATH is short; the person's tools are found all the same.
        let own = ProcessInfo.processInfo.environment["PATH"] ?? ""
        setenv("PATH", "/usr/bin:/bin", 1)
        let p = Git.run(["-c", "alias.path=!echo $PATH", "path"], in: r).text
        setenv("PATH", own, 1)
        check("11 git gets the person's own PATH", p.contains("/opt/homebrew/bin") && p.contains(bin + "/.local/bin"), p)
    }

    private static func accounts() {
        let was = RealData.home, home = base + "/safe-home"
        defer { RealData.home = was }
        write(home, ".claude/x", "x")
        func link(_ r: String) { let at = home + "/.claude/settings.json"; unlink(at); try? FileManager.default.createSymbolicLink(atPath: at, withDestinationPath: r + "/settings.json") }
        let d = repo("dots", ["settings.json": "1\n"])
        git(d, "switch", "-qc", "theirs"); rm(d, "settings.json"); git(d, "commit", "-qam", "del"); git(d, "switch", "-q", "main"); write(d, "settings.json", "2\n"); git(d, "commit", "-qam", "ch"); git(d, "merge", "theirs")
        link(d); RealData.home = home
        check("13 finishing deletes no account's file", Do.finish(d, ["settings.json": .theirs]) == RealData.Act.changeFile.why && text(d, "settings.json") == "2\n")
        RealData.home = was
        let b = repo("dots-rebase", ["settings.json": "1\n"])
        git(b, "switch", "-qc", "feat"); write(b, "settings.json", "2\n"); git(b, "commit", "-qam", "f"); git(b, "switch", "-q", "main"); write(b, "settings.json", "3\n"); git(b, "commit", "-qam", "m"); git(b, "switch", "-q", "feat"); git(b, "rebase", "main")
        let marked = text(b, "settings.json"); link(b); RealData.home = home
        check("13 stopping rewrites none", Do.stop(b) == RealData.Act.changeFile.why && text(b, "settings.json") == marked && Git.operation(gitDir: b + "/.git") == "rebase")
        write(b, "settings.json", "4\n")
        check("13 nor does going on", Do.finish(b, [:]) == RealData.Act.changeFile.why && Git.operation(gitDir: b + "/.git") == "rebase")
    }
}

/// The deeds, as the page does them: it looks, somebody else does something (`meanwhile`), and then it is pressed.
@MainActor private enum Do {
    struct Outcome { var said: String; var made: ChangesWork.Made? }
    private static var log: UndoLog?
    private static func facts(_ r: String) -> ChangesFacts { ChangesWork.read(root: r, gitDir: r + "/.git", last: nil) }
    private static func file(_ r: String, _ p: String) -> ChangesFile { facts(r).files.first { $0.path == p } ?? ChangesFile(path: p, abs: r + "/" + p, size: ChangesWork.size(r + "/" + p)) }

    static func commit(_ r: String, _ files: [String]?, meanwhile: () -> Void = {}) -> Outcome {
        let f = facts(r), choice = files.map { n in ChangesWork.choice(f.files.filter { n.contains($0.path) }, root: r) } ?? .staged(f.stagedList)
        meanwhile()
        switch ChangesWork.commit(root: r, branch: f.head.branch, choice: choice, message: "msg", task: ShipTask()) {
        case .done(let m): return Outcome(said: "done", made: m)
        case .moved(let w): return Outcome(said: "moved: " + w)
        case .failed(let w): return Outcome(said: "failed: " + w)
        case .unclear(let w): return Outcome(said: "unclear: " + w)
        case .stopped: return Outcome(said: "stopped")
        }
    }
    static func takeBack(_ r: String, _ o: Outcome) -> String? { o.made.map { ChangesWork.takeBack(root: r, $0) } ?? "nothing was made" }
    static func push(_ r: String) -> String? { ChangesWork.push(root: r, to: ShipFacts.read(root: r, lookForPR: false), task: ShipTask()) }
    static func discard(_ r: String, _ p: String, meanwhile: () -> Void = {}) -> Git.Output {
        let f = file(r, p), kept = Locked<UndoLog?>(nil)
        meanwhile()
        let o = ChangesWork.discard(root: r, f, kept: kept)
        log = kept.get()
        return o
    }
    static func bringBack(_ r: String, _ p: String, meanwhile: () -> Void) -> Git.Output { let f = file(r, p); meanwhile(); return ChangesWork.bringBack(root: r, f) }
    static func trash(_ r: String, _ p: String) -> Bool { ChangesWork.toTrash(root: r, path: p, stamp: file(r, p).size).ok }
    static func kind(_ r: String, _ p: String) -> Git.Kind? { file(r, p).kind }
    /// Puts back what the last deed kept aside.
    static func putBack() -> Bool { log.map { let x = $0.putBack(); return x.restored > 0 && x.changed.isEmpty && x.failed.isEmpty } ?? false }
    static func lastTrashed() -> String? { GitPagesCheck.trashed.last.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } }

    static func choose(_ r: String, _ p: String, _ k: ConflictParts.Keep) -> String? { ChangesWork.choose(root: r, path: p, keep: k, swapped: Git.operation(gitDir: r + "/.git") == "rebase", last: nil).why }
    static func finish(_ r: String, _ whole: [String: ConflictParts.Keep], meanwhile: () -> Void = {}) -> String? {
        let f = facts(r)
        guard let run = f.run else { return "nothing is under way" }
        let picks = whole.reduce(into: [String: MergeChoice]()) { out, w in out[w.key] = MergeChoice(keep: w.value, stamp: f.conflicts.first { $0.path == w.key }?.stamp) }
        meanwhile()
        switch ChangesWork.finish(root: r, gitDir: r + "/.git", run: run, seen: f.conflicts, whole: picks, task: ShipTask()) {
        case .done: return nil
        case .no(let w): return w
        case .alsoStaged(let n): return "also: " + n.joined(separator: ", ")
        }
    }
    static func stop(_ r: String, meanwhile: () -> Void = {}) -> String? {
        guard let run = facts(r).run else { return "nothing is under way" }
        let go = ChangesWork.strays(root: r, gitDir: r + "/.git", run: run)?.own.filter { !$0.stays }.map(\.path) ?? []
        meanwhile()
        let end = ChangesWork.abandon(root: r, gitDir: r + "/.git", run: run, named: Set(go))
        log = end.log
        return end.why
    }
    static func input(_ r: String, staged: Bool) -> String { let f = facts(r); return ChangesWork.commitInput(root: r, base: f.base, files: staged ? nil : f.files) }
    static func pullRequest(_ r: String, _ base: String) -> String { PRWork.draftInput(root: r, base: base, log: "") }
}
#endif
