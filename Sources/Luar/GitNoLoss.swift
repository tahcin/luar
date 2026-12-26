// Compiled out of the shipped build, like the other checks.
#if !MOCHI_LEAN
import AppKit

/// No press may lose somebody's work (ChangesKeeping.swift): each check does what git does when it fails half way, or puts
/// something where git wants to write, and looks at what is left. Part of `--component-png git <folder> --check`.
@MainActor enum GitNoLoss {
    private static func check(_ w: String, _ ok: Bool, _ m: @autoclosure () -> String = "") { GitPagesCheck.check(w, ok, m()) }
    @discardableResult private static func git(_ r: String, _ a: String...) -> String { GitPagesCheck.git(r, a) }
    private static func write(_ r: String, _ p: String, _ t: String) { GitPagesCheck.write(r, p, t) }
    private static func text(_ r: String, _ p: String) -> String { GitPagesCheck.text(r, p) }
    private static func repo(_ n: String, _ f: [String: String]) -> String { GitPagesCheck.repo("loss-" + n, f) }
    private static func rm(_ r: String, _ p: String) { try? FileManager.default.removeItem(atPath: r + "/" + p) }
    private static func there(_ r: String, _ p: String) -> Bool { var st = stat(); return lstat(r + "/" + p, &st) == 0 }
    private static func why(_ o: Git.Output) -> String { String(decoding: o.err, as: UTF8.self) }
    private static let long = (1...30).map { "line \($0)\n" }.joined()

    private static func discard(_ r: String, _ p: String) -> (out: Git.Output, log: UndoLog?) {
        let kept = Locked<UndoLog?>(nil)
        let o = ChangesWork.discard(root: r, path: p, stamp: ChangesWork.size(r + "/" + p), kept: kept)
        return (o, kept.get())
    }
    private static func hunks(_ r: String, _ p: String) -> [Data] { Git.diff(root: r, scope: .unstaged, path: p, origPath: nil).map { Git.parsePatch($0).hunks } ?? [] }
    private static func discardPart(_ r: String, _ p: String, _ n: Int = 0) -> (out: Git.Output, log: UndoLog?, hunk: Data) {
        let kept = Locked<UndoLog?>(nil), h = hunks(r, p)
        guard n < h.count else { return (ChangesWork.no("no such part"), nil, Data()) }
        return (ChangesWork.discardPart(root: r, path: p, hunk: h[n], kept: kept), kept.get(), h[n])
    }
    /// A repository whose filter fails on the way out, as Git LFS does without a network and git-crypt while it is locked.
    private static func locked(_ n: String, _ files: [String: String]) -> String {
        let r = repo(n, files.merging([".gitattributes": "*.txt filter=lock\n"]) { a, _ in a })
        git(r, "config", "filter.lock.clean", "cat"); git(r, "config", "filter.lock.smudge", "exit 1"); git(r, "config", "filter.lock.required", "true")
        return r
    }

    static func run() { failing(); inTheWay(); names(); exact(); copies(); staged(); merges() }

    // MARK: git fails half way

    private static func failing() {
        let mine = long.replacingOccurrences(of: "line 5\n", with: "five\n") + "an hour of work\n"
        let r = locked("filter", ["a.txt": long])
        write(r, "a.txt", mine)
        let d = discard(r, "a.txt")
        check("H5 a filter fails: the file is as it was", !d.out.ok && text(r, "a.txt") == mine && d.log == nil, "\(d.out.ok) \(text(r, "a.txt").count) \(why(d.out))")
        let p = discardPart(r, "a.txt")
        check("M5 the same with one part", !p.out.ok && text(r, "a.txt") == mine, "\(p.out.ok) \(text(r, "a.txt").count) \(why(p.out))")
        // A version git has only the name of: a partial clone without a network.
        let b = repo("blob", ["a": "one\n"]), id = git(b, "rev-parse", "HEAD:a")
        write(b, "a", "mine\n"); chmod(b + "/a", 0o600)
        rm(b, ".git/objects/\(id.prefix(2))/\(id.dropFirst(2))")
        let m = discard(b, "a"); var st = stat(); stat(b + "/a", &st)
        check("H5 a version that can't be had: the file is as it was", !m.out.ok && text(b, "a") == "mine\n" && st.st_mode & 0o777 == 0o600, "\(text(b, "a")) \(String(st.st_mode & 0o777, radix: 8)) \(why(m.out))")
        // It can't even be written back.
        let c = repo("stuck", ["d/a": "one\n"]), full = c + "/d/a"
        write(c, "d/a", "mine\n")
        let o = ChangesWork.keeping(full, stamp: nil, about: "check", kept: Locked(nil)) { unlink(full); chmod(c + "/d", 0o555); return ChangesWork.no("the disk is full") }
        chmod(c + "/d", 0o755)
        let said = why(o), place = said.components(separatedBy: " is kept at ").last.map { String($0.dropLast()) } ?? ""
        check("H5 can't be written back: the copy stays, and it is said where", !o.ok && (try? String(contentsOfFile: (place as NSString).expandingTildeInPath, encoding: .utf8)) == "mine\n", said)
    }

    // MARK: Something stands where git wants to write

    private static func inTheWay() {
        let r = repo("way", ["d/f": "one\n", "k": "one\n"]), fm = FileManager.default
        rm(r, "d"); write(r, "d", "an hour of work\n")
        let f = ChangesFile(path: "d/f", abs: r + "/d/f")
        var o = ChangesWork.bringBack(root: r, f)
        check("M4 a file where its folder was stays", !o.ok && text(r, "d") == "an hour of work\n", why(o))
        rm(r, "d"); write(GitPagesCheck.base, "loss-else/g", "x\n"); try? fm.createSymbolicLink(atPath: r + "/d", withDestinationPath: "../loss-else")
        o = ChangesWork.bringBack(root: r, f)
        check("M4 a link where its folder was stays", !o.ok && (try? fm.destinationOfSymbolicLink(atPath: r + "/d")) == "../loss-else", why(o))
        rm(r, "k"); write(r, "k/w", "work\n")
        let d = discard(r, "k")
        check("M4 a folder where the file was stays", !d.out.ok && text(r, "k/w") == "work\n", why(d.out))
        check("M4 also asked git directly", !Git.discard(root: r, paths: ["k"]).ok && text(r, "k/w") == "work\n")
        rm(r, "d"); rm(r, "k")
        check("M4 with nothing there both come back", ChangesWork.bringBack(root: r, f).ok && ChangesWork.bringBack(root: r, ChangesFile(path: "k", abs: r + "/k")).ok && text(r, "d/f") == "one\n" && text(r, "k") == "one\n")
    }

    // MARK: Names

    private static func names() {
        let odd = ["app/[id]/page.tsx", "with space.txt", "-dash.txt", "new\nline.txt", "tab\there.txt", "quote\"and\\slash.txt", "日本語/ファイル.txt", "naïve café.txt", "*.txt", ":(top)x"]
        let r = repo("names", Dictionary(uniqueKeysWithValues: odd.map { ($0, long) }))
        let mine = long.replacingOccurrences(of: "line 2\n", with: "two\n").replacingOccurrences(of: "line 28\n", with: "mine\n")
        for n in odd { write(r, n, mine) }
        for n in odd {
            let p = discardPart(r, n, 1)
            check("H5 a part of \(n.debugDescription)", p.out.ok && text(r, n) == long.replacingOccurrences(of: "line 2\n", with: "two\n"), why(p.out))
            check("H5 and it comes back", ChangesWork.putPartBack(root: r, path: n, hunk: p.hunk, p.log).ok && text(r, n) == mine)
            let d = discard(r, n)
            check("H5 all of \(n.debugDescription), and nothing else", d.out.ok && text(r, n) == long && odd.filter { $0 != n }.allSatisfy { text(r, $0) == mine }, why(d.out))
            check("H5 comes back too", d.log?.putBack().restored == 1 && text(r, n) == mine)
        }
    }

    // MARK: Put back is what was there, to the byte

    private static func exact() {
        // A filter that takes keys out: writing one part writes the whole file through it.
        let s = repo("scrub", [".gitattributes": "a.txt filter=scrub\n", "a.txt": long + "KEY=x\n"])
        git(s, "config", "filter.scrub.clean", "sed 's/KEY=.*/KEY=x/'"); git(s, "config", "filter.scrub.smudge", "cat")
        let mine = long.replacingOccurrences(of: "line 5\n", with: "five\n") + "KEY=real\n"
        write(s, "a.txt", mine)
        var p = discardPart(s, "a.txt")
        check("M5 undo brings back what a filter took out", p.out.ok && ChangesWork.putPartBack(root: s, path: "a.txt", hunk: p.hunk, p.log).ok && text(s, "a.txt") == mine, text(s, "a.txt"))
        let c = repo("crlf", ["a.txt": long])
        git(c, "config", "core.autocrlf", "true")
        let mixed = long.replacingOccurrences(of: "line 5\n", with: "five\n").replacingOccurrences(of: "line 9\n", with: "line 9\r\n")
        write(c, "a.txt", mixed)
        p = discardPart(c, "a.txt")
        check("M5 and the line endings", p.out.ok && ChangesWork.putPartBack(root: c, path: "a.txt", hunk: p.hunk, p.log).ok && FileManager.default.contents(atPath: c + "/a.txt") == Data(mixed.utf8), why(p.out))
        var d = discard(c, "a.txt")
        check("H5 also of the whole file", d.out.ok && d.log?.putBack().restored == 1 && FileManager.default.contents(atPath: c + "/a.txt") == Data(mixed.utf8))
        // Edited since: only the part returns.
        let e = repo("since", ["a.txt": long]); write(e, "a.txt", mine)
        p = discardPart(e, "a.txt")
        write(e, "a.txt", text(e, "a.txt").replacingOccurrences(of: "line 25\n", with: "written since\n"))
        check("M5 an edit made since stays", ChangesWork.putPartBack(root: e, path: "a.txt", hunk: p.hunk, p.log).ok && text(e, "a.txt") == mine.replacingOccurrences(of: "line 25\n", with: "written since\n"), text(e, "a.txt"))
        d = discard(e, "a.txt"); write(e, "a.txt", "new work\n")
        check("H5 nor does putting back write over new work", d.log?.putBack().changed == ["a.txt"] && text(e, "a.txt") == "new work\n")
        // Links, permissions, a locked file, a sparse checkout
        let l = repo("link", ["t1": "1\n", "t2": "2\n", "run.sh": "1\n"]), fm = FileManager.default
        try? fm.createSymbolicLink(atPath: l + "/l", withDestinationPath: "t1"); git(l, "add", "-A"); git(l, "commit", "-qm", "l")
        rm(l, "l"); try? fm.createSymbolicLink(atPath: l + "/l", withDestinationPath: "t2")
        d = discard(l, "l")
        check("H5 a link", d.out.ok && (try? fm.destinationOfSymbolicLink(atPath: l + "/l")) == "t1" && d.log?.putBack().restored == 1 && (try? fm.destinationOfSymbolicLink(atPath: l + "/l")) == "t2" && text(l, "t2") == "2\n", why(d.out))
        write(l, "run.sh", "2\n"); chmod(l + "/run.sh", 0o700)
        d = discard(l, "run.sh"); _ = d.log?.putBack(); var st = stat(); stat(l + "/run.sh", &st)
        check("H5 its permissions", text(l, "run.sh") == "2\n" && st.st_mode & 0o777 == 0o700, String(st.st_mode & 0o777, radix: 8))
        chflags(l + "/run.sh", UInt32(UF_IMMUTABLE)); d = discard(l, "run.sh"); chflags(l + "/run.sh", 0)
        check("H5 a locked file stays", !d.out.ok && text(l, "run.sh") == "2\n", why(d.out))
        let z = repo("sparse", ["in/a": "1\n", "out/b": "1\n"]); git(z, "sparse-checkout", "set", "in"); write(z, "in/a", "2\n")
        d = discard(z, "in/a")
        check("H5 a sparse checkout", d.out.ok && text(z, "in/a") == "1\n" && !there(z, "out/b") && d.log?.putBack().restored == 1 && text(z, "in/a") == "2\n", why(d.out))
    }

    // MARK: The copies

    private static func copies() {
        let r = repo("copies", ["a": "1\n"])
        let logs = (0..<15).compactMap { _ in UndoLog(about: "check") }
        check("Low 11 no two share a folder", logs.count == 15 && Set(logs.map(\.dir)).count == 15, "\(Set(logs.map(\.dir)).count)")
        _ = logs[0].willReplace(r + "/a", leaving: nil, trash: false)
        logs.dropFirst().forEach { $0.close() }
        check("Low 11 closing one leaves the others", FileManager.default.fileExists(atPath: logs[0].dir + "/0"))
        // Undoing a turn failed on a file and it couldn't be written back: it is still offered.
        guard let log = UndoLog(transcript: "t-loss", promptId: "p", root: nil, paths: []) else { return check("a log can be made", false) }
        write(r, "a", "an hour of work\n")
        _ = log.willReplace(r + "/a", leaving: "x", trash: false)
        write(r, "a", "half"); chmod(r + "/a", 0o444)
        log.rescue(r + "/a"); log.close(); chmod(r + "/a", 0o644)
        let back = UndoLog.last(transcript: "t-loss", promptId: "p")?.putBack()
        check("H5 what an undo couldn't rescue can still be put back", back?.restored == 1 && text(r, "a") == "an hour of work\n", "\(String(describing: back)) \(text(r, "a"))")
        guard let two = UndoLog(transcript: "t-loss2", promptId: "p", root: nil, paths: []) else { return }
        _ = two.willReplace(r + "/a", leaving: "x", trash: false); two.rescue(r + "/a"); two.close()
        check("H5 and what was never touched isn't offered", UndoLog.last(transcript: "t-loss2", promptId: "p") == nil && text(r, "a") == "an hour of work\n")
        // A first try fails, the second doesn't.
        guard let again = UndoLog(about: "check") else { return }
        write(r, "a", "work\n"); _ = again.willReplace(r + "/a", leaving: nil, trash: false); write(r, "a", "git's\n"); again.settle(r + "/a"); chmod(r + "/a", 0o444)
        let first = again.putBack(); chmod(r + "/a", 0o644)
        check("H5 putting back can be tried again", first.failed == ["a"] && first.failure.contains(" at ") && again.putBack().restored == 1 && text(r, "a") == "work\n", "\(first)")
    }

    // MARK: Staged and nowhere else

    private static func staged() {
        let r = repo("staged", ["k": "one\n", "h": long])
        write(r, "k", "only staged\n"); git(r, "add", "k"); write(r, "k", "one\nlater\n"); write(r, "n", "new, only staged\n"); git(r, "add", "n"); rm(r, "n")
        let kept = Locked<StagedAside?>(nil)
        var o = ChangesWork.restaging(root: r, ["k", "n"], kept: kept) { Git.unstage(root: r, paths: ["k", "n"], hasHead: true) }
        check("H5 unstaging a version that is nowhere else says so", o.ok && kept.get()?.names.sorted() == ["k", "n"] && git(r, "diff", "--cached", "--name-only").isEmpty, "\(String(describing: kept.get())) \(why(o))")
        o = kept.get()?.putBack(root: r) ?? ChangesWork.no("nothing kept")
        check("H5 and it can be staged again", o.ok && git(r, "show", ":k") == "only staged" && git(r, "show", ":n") == "new, only staged" && text(r, "k") == "one\nlater\n", why(o))
        kept.set(nil); o = ChangesWork.restaging(root: r, ["k"], kept: kept) { Git.stage(root: r, paths: ["k"]) }
        git(r, "add", "k"); write(r, "k", "newer\n"); git(r, "add", "k")
        check("H5 not over something staged since", kept.get() != nil && kept.get()?.putBack(root: r).ok == false && git(r, "show", ":k") == "newer")
        // Staging part by part is no loss, and says nothing.
        write(r, "h", long.replacingOccurrences(of: "line 2\n", with: "two\n").replacingOccurrences(of: "line 28\n", with: "mine\n")); kept.set(nil)
        for _ in 0..<2 { if let h = hunks(r, "h").first { _ = ChangesWork.restaging(root: r, ["h"], kept: kept) { Git.apply(root: r, path: "h", hunk: h, action: .stage) } } }
        check("H5 staging part by part asks nothing", kept.get() == nil && hunks(r, "h").isEmpty && git(r, "diff", "--cached", "--name-only", "--", "h") == "h")
    }

    // MARK: Merges

    private static func merges() {
        func clash(_ n: String, _ attributes: String = "x -text") -> String {
            let r = repo(n, [".gitattributes": attributes + "\n", "f.txt": "one\ntwo\nthree\n", "g": "g\n"])
            git(r, "switch", "-qc", "theirs"); write(r, "f.txt", "one\nTHEIRS\nthree\n"); git(r, "commit", "-qam", "theirs"); git(r, "switch", "-q", "main")
            write(r, "f.txt", "one\nMINE\nthree\n"); git(r, "commit", "-qam", "mine"); git(r, "merge", "theirs")
            return r
        }
        func facts(_ r: String) -> ChangesFacts { ChangesWork.read(root: r, gitDir: r + "/.git", last: nil) }
        func stop(_ r: String) -> ChangesWork.Abandoned? { facts(r).run.map { ChangesWork.abandon(root: r, gitDir: r + "/.git", run: $0, named: []) } }
        let t = clash("take", "*.txt -merge filter=lock")
        git(t, "config", "filter.lock.clean", "cat"); git(t, "config", "filter.lock.smudge", "exit 1"); git(t, "config", "filter.lock.required", "true")
        let was = text(t, "f.txt"), f = facts(t)
        if let run = f.run {
            let end = ChangesWork.finish(root: t, gitDir: t + "/.git", run: run, seen: f.conflicts, whole: ["f.txt": MergeChoice(keep: .theirs, stamp: f.conflicts.first?.stamp)], task: ShipTask())
            check("H5 a side that can't be taken: the file stays, and the merge goes on", end != .done && text(t, "f.txt") == was && Git.operation(gitDir: t + "/.git") == "merge", "\(end) \(text(t, "f.txt"))")
        } else { check("H5 a merge is under way", false) }
        git(t, "config", "filter.lock.clean", "exit 1"); write(t, "f.txt", "one\nBOTH\nthree\n")
        let blind = facts(t), state = blind.conflicts.first?.state
        if case .unreadable? = state { check("H5 when git can't read it, nobody's choice is assumed", true) } else { check("H5 when git can't read it, nobody's choice is assumed", !blind.ok, "\(blind.ok) \(String(describing: state))") }
        // Stopping
        let s = clash("stop-settled"); write(s, "f.txt", "one\nsettled by hand\nthree\n")
        var end = stop(s)
        check("H5 what was settled can be put back after a stop", end?.why == nil && text(s, "f.txt") == "one\nMINE\nthree\n" && end?.aside == ["f.txt"] && end?.log?.putBack().restored == 1 && text(s, "f.txt") == "one\nsettled by hand\nthree\n", "\(String(describing: end?.why)) \(end?.aside ?? [])")
        let a = clash("stop-added"); write(a, "f.txt", "one\nhanded to git\nthree\n"); git(a, "add", "f.txt")
        end = stop(a)
        check("H5 also when git had it already", end?.why == nil && end?.log?.putBack().restored == 1 && text(a, "f.txt").contains("handed to git"), "\(String(describing: end?.why)) \(end?.aside ?? [])")
        let h = clash("stop-half"); write(h, "f.txt", text(h, "f.txt").replacingOccurrences(of: "MINE", with: "half an answer"))
        end = stop(h)
        check("H5 and when it was half done", end?.log?.putBack().restored == 1 && text(h, "f.txt").contains("half an answer"), "\(end?.aside ?? [])")
        let u = clash("stop-untouched"); end = stop(u)
        check("H5 git's own marks are nobody's work", end?.why == nil && end?.aside == [] && end?.log == nil, "\(String(describing: end?.why)) \(end?.aside ?? [])")
        // Choosing for a file that was edited between the marks: what it was is on the disk.
        let c = clash("choose"); write(c, "f.txt", text(c, "f.txt").replacingOccurrences(of: "MINE", with: "edited by hand"))
        _ = ChangesWork.choose(root: c, path: "f.txt", keep: .theirs, swapped: false, last: nil)
        let base = TurnSnapshots.base + "/aside", copies = (FileManager.default.enumerator(atPath: base)?.allObjects as? [String] ?? []).contains { (try? String(contentsOfFile: base + "/" + $0, encoding: .utf8))?.contains("edited by hand") == true }
        check("H5 choosing a side keeps what was between the marks", text(c, "f.txt") == "one\nTHEIRS\nthree\n" && copies, text(c, "f.txt"))
    }
}

/// `SafeOpen`: what a link or a double click on somebody else's file may do. In the same run.
@MainActor enum SafeOpenCheck {
    static func run() {
        func check(_ w: String, _ ok: Bool, _ m: @autoclosure () -> String = "") { GitPagesCheck.check(w, ok, m()) }
        let base = GitPagesCheck.base + "/open", fm = FileManager.default, was = SafeOpen.finder
        defer { SafeOpen.finder = was }
        var done: [(String, Bool)] = []
        SafeOpen.finder = { done.append(($0.isFileURL ? $0.lastPathComponent : $0.absoluteString, $1)) }
        func file(_ n: String, _ t: String = "x\n", mode: mode_t = 0o644) { GitPagesCheck.write(base, n, t); chmod(base + "/" + n, mode) }
        file("Foo.app/Contents/MacOS/Foo", "#!/bin/sh\n", mode: 0o755); file("Foo.app/Contents/Info.plist"); file("Bare/Contents/MacOS/x"); file("Flow.workflow/Contents/document.wflow")
        file("go.command", "#!/bin/sh\n"); file("tool", "#!/bin/sh\n", mode: 0o755); file("x.terminal"); file("setup.pkg"); file("disk.dmg"); file("site.webloc"); file("a.inetloc"); file("a.fileloc"); file("s.scpt"); file("s.sh"); file("p.mobileconfig")
        file("README.md"); file("notes.txt"); file("src/a.swift"); file("data.json"); file("page.html")
        for (n, to) in [("README", "Foo.app"), ("docs", "src"), ("start.txt", "go.command"), ("two", "README")] { try? fm.createSymbolicLink(atPath: base + "/" + n, withDestinationPath: to) }
        if let d = try? URL(fileURLWithPath: base + "/Foo.app").bookmarkData(options: .suitableForBookmarkFile) { try? URL.writeBookmarkData(d, to: URL(fileURLWithPath: base + "/alias")) }
        let shown = ["Foo.app", "Bare", "Flow.workflow", "go.command", "tool", "x.terminal", "setup.pkg", "disk.dmg", "site.webloc", "a.inetloc", "a.fileloc", "s.scpt", "s.sh", "p.mobileconfig", "README", "start.txt", "two", "alias", "gone"]
        for n in shown { done = []; SafeOpen.file(URL(fileURLWithPath: base + "/" + n)); check("H7 \(n) is only shown in Finder", done.count == 1 && done[0].1, "\(done)") }
        for n in ["README.md", "notes.txt", "src", "docs", "src/a.swift", "data.json", "page.html"] { done = []; SafeOpen.file(URL(fileURLWithPath: base + "/" + n)); check("H7 \(n) still opens", done.count == 1 && !done[0].1, "\(done)") }
        done = []; Editor.open(URL(fileURLWithPath: base + "/go.command"), with: nil)
        check("M6 the default app never runs a file", done.count == 1 && done[0].1, "\(done)")
        done = []
        for s in ["file:///Applications/Calculator.app", "x-apple.systempreferences:", "ssh://h", "vscode://x", "javascript:1", "smb://h/x"] { if let u = URL(string: s) { SafeOpen.web(u); MochiSettings.openWebLink(u) } }
        check("H7 links go to the web and to mail only", done.isEmpty, "\(done)")
        SafeOpen.web(URL(string: "https://example.com")!)
        check("H7 and those do", done.count == 1 && !done[0].1)
        // What a printed link leads to in the terminal
        let core = SwiftTermCore(theme: DT.terminalTheme(dark: true))
        for (n, reveal) in [("Foo.app", true), ("README", true), ("src", false)] {
            let u = URL(fileURLWithPath: base + "/" + n)
            done = []
            if let t = SwiftTermCore.target(forLink: u.absoluteString, cwd: nil) { core.interaction.open(.init(target: t, isDirectory: true, explicit: true, spans: []), reveal: false) }
            check("H7 ⌘-click on a printed link to \(n)", done.count == 1 && done[0].1 == reveal, "\(done)")
        }
    }
}
#endif
