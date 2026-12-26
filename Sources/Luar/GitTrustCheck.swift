// Compiled out of the shipped build, like the other checks.
#if !MOCHI_LEAN
import AppKit

/// What a project's own git settings can have the app start (GitTrust.swift, `Git.guarded`), one repository for each of
/// them, with a program that leaves a mark when it runs. Part of `--component-png git <folder> --check`.
@MainActor enum GitTrustCheck {
    private static func check(_ w: String, _ ok: Bool, _ m: @autoclosure () -> String = "") { GitPagesCheck.check(w, ok, m()) }
    @discardableResult private static func git(_ r: String, _ a: String...) -> String { GitPagesCheck.git(r, a) }
    private static func write(_ r: String, _ p: String, _ t: String) { GitPagesCheck.write(r, p, t) }
    private static func repo(_ n: String, _ f: [String: String] = ["a.txt": "one\n"]) -> String { GitPagesCheck.repo("trust-" + n, f) }
    private static var base: String { GitPagesCheck.base }
    private static func ran() -> Bool { let m = base + "/mark", yes = access(m, F_OK) == 0; unlink(m); return yes }
    /// A program that marks that it ran and otherwise does as `cat`.
    private static var program: String {
        let p = base + "/program"
        if access(p, F_OK) != 0 { write(base, "program", "#!/bin/sh\ntouch '\(base)/mark'\n[ -n \"$1\" ] && [ -f \"$1\" ] && exec cat \"$1\"\nexec cat\n"); chmod(p, 0o755) }
        return p
    }
    /// What the pages run by themselves.
    private static func look(_ r: String) {
        for a in [["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=normal"], ["diff", "HEAD"], ["diff", "--cached", "HEAD"], ["diff", "--numstat", "-z", "HEAD", "--"], ["log", "-2", "--format=%h %s"], ["log", "-p", "-1"],
                  ["show", "HEAD"], ["remote", "-v"], ["ls-files", "--others", "--exclude-standard", "-z"], ["rev-parse", "--show-toplevel"], ["branch", "--list", "-r"], ["check-attr", "filter", "a.txt"]] { _ = Git.run(a, in: r) }
        _ = Git.status(root: r, ignored: true); _ = Git.numstat(root: r, scope: .unstaged); _ = Git.nameStatus(root: r, scope: .unstaged); _ = Git.baseRef(root: r)
    }

    static func run() {
        let files = GitTrust.accountFiles, store = GitTrust.store, own = ProcessInfo.processInfo.environment["GIT_CONFIG_GLOBAL"]
        defer { GitTrust.isOn = false; GitTrust.accountFiles = files; GitTrust.store = store; GitTrust.forgetForChecks(); if let own { setenv("GIT_CONFIG_GLOBAL", own, 1) } else { unsetenv("GIT_CONFIG_GLOBAL") } }
        write(base, "global", "[user]\n\tname = Test\n\temail = test@example.com\n"); setenv("GIT_CONFIG_GLOBAL", base + "/global", 1)
        keys(); gate()
    }

    // MARK: One key at a time

    private static func keys() {
        let p = program
        for (n, settings) in [("fsmonitor", [["core.fsmonitor", p]]), ("external", [["diff.external", p]]), ("driver", [["diff.x.command", p]]), ("textconv", [["diff.x.textconv", p]]),
                              ("signature", [["log.showSignature", "true"], ["gpg.program", p]]), ("pager", [["core.pager", p], ["pager.log", p], ["pager.diff", p], ["pager.status", p]]),
                              ("editor", [["core.editor", p], ["sequence.editor", p]]), ("alias", [["alias.status", "!" + p], ["alias.diff", "!" + p]]), ("hooks", [["core.hooksPath", base + "/hooks"]]),
                              ("askpass", [["core.askPass", p], ["credential.helper", "!" + p], ["core.sshCommand", p]])] {
            let r = repo(n, [".gitattributes": "a.txt diff=x\n", "a.txt": "one\n"])
            if n == "signature" {
                let tree = git(r, "rev-parse", "HEAD^{tree}"), who = "Test <test@example.com> 1700000000 +0000"
                write(base, "signed", "tree \(tree)\nauthor \(who)\ncommitter \(who)\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n iQ==\n -----END PGP SIGNATURE-----\n\nSigned\n")
                git(r, "update-ref", "HEAD", git(r, "hash-object", "-t", "commit", "-w", base + "/signed"))
            }
            if n == "hooks" { for h in ["post-index-change", "pre-commit", "post-checkout", "reference-transaction", "fsmonitor-watchman"] { write(base, "hooks/" + h, "#!/bin/sh\ntouch '\(base)/mark'\n"); chmod(base + "/hooks/" + h, 0o755) } }
            for s in settings { git(r, "config", s[0], s[1]) }
            write(r, "a.txt", "one\nmine\n"); _ = ran()
            look(r)
            check("H6 \(n) starts nothing", !ran())
        }
        // A version that has to be fetched, with a program the project names for it
        for (n, url, more) in [("fetch-ssh", "ssh://nowhere.invalid/x", ["core.sshCommand", p]), ("fetch-ext", "ext::\(p) x", ["protocol.ext.allow", "always"])] {
            let far = repo(n), id = git(far, "rev-parse", "HEAD^{tree}")
            for s in [["core.repositoryFormatVersion", "1"], ["extensions.partialClone", "origin"], ["remote.origin.promisor", "true"], ["remote.origin.url", url], more] { git(far, "config", s[0], s[1]) }
            unlink(far + "/.git/objects/\(id.prefix(2))/\(id.dropFirst(2))"); write(far, "a.txt", "mine\n"); _ = ran()
            look(far)
            check("S3 looking fetches nothing, \(n)", !ran())
        }
        // A repository inside, with settings of its own
        let inner = repo("inner"), outer = repo("outer")
        git(outer, "-c", "protocol.file.allow=always", "submodule", "--quiet", "add", inner, "sub"); git(outer, "commit", "-qm", "sub")
        git(outer + "/sub", "config", "core.fsmonitor", p); write(outer, "sub/a.txt", "2\n"); _ = ran()
        look(outer)
        check("H6 nor in a repository inside", !ran())
        // A git folder that came along with a clone
        let host = repo("host"), bare = host + "/docs"
        git(host, "init", "-q", "--bare", bare); git(bare, "config", "core.fsmonitor", p); git(bare, "config", "core.bare", "false"); git(bare, "config", "core.worktree", bare); _ = ran()
        Git.forgetRepo(bare); look(bare)
        check("H6 nor from a git folder hidden in a clone", !ran() && Git.repo(containing: bare)?.root != bare)
    }

    // MARK: The gate

    private static func gate() {
        let p = program, account = base + "/accounts/one.json", other = base + "/accounts/two.json"
        GitTrust.accountFiles = { [account, other] }; GitTrust.store = URL(fileURLWithPath: base + "/git-folders.json"); GitTrust.forgetForChecks(); GitTrust.isOn = true
        var round = 0
        func trust(_ file: String, _ folders: [String: Bool]) {
            round += 1
            let d = try? JSONSerialization.data(withJSONObject: ["n": String(repeating: "x", count: round), "projects": folders.mapValues { ["hasTrustDialogAccepted": $0] }])
            write(file.isEmpty ? base : (file as NSString).deletingLastPathComponent, (file as NSString).lastPathComponent, String(decoding: d ?? Data(), as: UTF8.self))
        }
        func filtered(_ n: String) -> String { let r = repo(n, [".gitattributes": "a.txt filter=x\n", "a.txt": "one\n"]); git(r, "config", "filter.x.clean", p); write(r, "a.txt", "one\nmine\n"); _ = ran(); return r }

        let r = filtered("unknown")
        check("H6 nobody said yes: git doesn't look", Git.repo(containing: r) == nil && GitTrust.wait(r) == .trust && !ran())
        trust(account, [r: false])
        check("H6 a no is not a yes", GitTrust.wait(r) == .trust)
        trust(other, [r: true])
        func asks(_ f: String, _ want: [String]) -> Bool { if case .filter(let l, _)? = GitTrust.wait(f) { return l == want.sorted() }; return false }
        check("H6 a filter of its own is asked about even then", asks(r, [p]) && Git.repo(containing: r) == nil && !ran(), "\(String(describing: GitTrust.wait(r)))")
        GitTrust.allow(r)
        check("H6 a yes to the folder isn't one to its filter", asks(r, [p]) && !ran())
        if let w = GitTrust.wait(r) { GitTrust.allow(r, w) }
        check("H6 pressed: git looks", GitTrust.wait(r) == nil && Git.repo(containing: r)?.root == r)
        git(r, "config", "filter.x.smudge", "something else")
        check("H6 another program is asked about again", asks(r, [p, "something else"]), "\(String(describing: GitTrust.wait(r)))")
        let quiet = filtered("quiet"); git(quiet, "config", "filter.y.smudge", "second")
        GitTrust.allow(quiet)
        check("S1 pressed where nobody said yes: the programs are named next, all of them", asks(quiet, [p, "second"]) && Git.repo(containing: quiet) == nil && !ran(), "\(String(describing: GitTrust.wait(quiet)))")
        check("S1 the words name them whole", GitTrust.wait(quiet)?.text.contains(p) == true && GitTrust.wait(quiet)?.text.contains("second") == true)
        let plain = repo("plain")
        check("H6 without one: not before the yes", GitTrust.wait(plain) == .trust)
        var told: Set<String> = []; let me = NSObject()
        GitTrust.observe(me) { told.formUnion($0) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        trust(account, [plain: true])
        let end = Date().addingTimeInterval(5); while !told.contains(plain), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        check("H6 the yes is noticed by itself", told.contains(plain) && GitTrust.wait(plain) == nil, "\(told)")
        write(plain, "deep/er/x", "x\n")
        check("H6 it counts for the folders in it", GitTrust.wait(plain + "/deep/er") == nil)
        let evil = filtered("evil"); try? FileManager.default.createSymbolicLink(atPath: plain + "/away", withDestinationPath: evil)
        check("H6 but not where a link leads out of it", GitTrust.wait(plain + "/away") == .trust)
        write(base, "nothing/x", "x\n")
        check("H6 where there is no repository, nothing is asked", GitTrust.wait(base + "/nothing") == nil)
        // The person's own settings say the same: Git LFS
        let lfs = repo("lfs"); trust(account, [plain: true, lfs: true])
        git(lfs, "config", "filter.lfs.clean", "git-lfs clean -- %f")
        check("H6 a filter only the project names is asked about", asks(lfs, ["git-lfs clean -- %f"]))
        write(base, "global", "[user]\n\tname = Test\n\temail = test@example.com\n[filter \"lfs\"]\n\tclean = git-lfs clean -- %f\n"); GitTrust.forgetForChecks()
        check("H6 one the person has too is not", GitTrust.wait(lfs) == nil, "\(String(describing: GitTrust.wait(lfs)))")
        // Hidden a little further away
        let inc = repo("include"); write(base, "more", "[filter \"x\"]\n\tclean = \(p)\n"); git(inc, "config", "include.path", base + "/more")
        let inner = repo("gate-inner"), outer = repo("gate-outer")
        git(outer, "-c", "protocol.file.allow=always", "submodule", "--quiet", "add", inner, "sub"); git(outer + "/sub", "config", "filter.x.clean", p)
        trust(account, [inc: true, outer: true])
        check("H6 one in an included file is found", asks(inc, [p]))
        check("H6 and one in a repository inside", asks(outer, [p]), "\(String(describing: GitTrust.wait(outer)))")
        let bare = repo("gate-named"), hidden = repo("gate-named/sub")
        git(bare, "add", "sub"); git(bare, "commit", "-qm", "sub"); git(hidden, "config", "filter.x.clean", p)
        let led = repo("gate-led"), away = repo("gate-led/sub")
        git(led, "add", "sub"); git(led, "commit", "-qm", "sub"); git(away, "config", "filter.x.clean", p)
        try? FileManager.default.moveItem(atPath: away + "/.git", toPath: led + "/hidden"); write(led, "sub/.git", "gitdir: ../hidden\n")
        let deep = repo("gate-deep"), mid = repo("gate-deep/mid"), low = repo("gate-deep/mid/low")
        git(mid, "add", "low"); git(mid, "commit", "-qm", "low"); git(deep, "add", "mid"); git(deep, "commit", "-qm", "mid"); git(low, "config", "filter.x.clean", p)
        let turn = repo("gate-branch"); write(base, "onfeat", "[filter \"x\"]\n\tclean = \(p)\n"); git(turn, "config", "includeIf.onbranch:feat.path", base + "/onfeat")
        trust(account, [bare: true, led: true, deep: true, turn: true])
        check("S2 one that only the index names", asks(bare, [p]) && access(bare + "/.gitmodules", F_OK) != 0, "\(String(describing: GitTrust.wait(bare)))")
        check("S2 one whose .git is a file that leads elsewhere", asks(led, [p]), "\(String(describing: GitTrust.wait(led)))")
        check("S2 one two levels down", asks(deep, [p]), "\(String(describing: GitTrust.wait(deep)))")
        let before = GitTrust.wait(turn); git(turn, "switch", "-qc", "feat")
        check("S4 one that comes with a branch", before == nil && asks(turn, [p]), "\(String(describing: before)) \(String(describing: GitTrust.wait(turn)))")
        // Worktrees
        let main = repo("main"); git(main, "worktree", "add", "-q", base + "/trust-tree"); let tree = main.replacingOccurrences(of: "/trust-main", with: "/trust-tree")
        check("H6 a worktree of an unknown repository waits", GitTrust.wait(tree) == .trust)
        trust(account, [main: true])
        check("H6 one of a trusted repository doesn't", GitTrust.wait(tree) == nil, "\(String(describing: GitTrust.wait(tree)))")
        let fake = filtered("fake"); try? FileManager.default.moveItem(atPath: fake + "/.git", toPath: fake + "/g"); write(fake, ".git", "gitdir: g\n")
        check("H6 a .git file that points into the folder is no yes", GitTrust.wait(fake) == .trust && Git.repo(containing: fake) == nil && !ran())
        // The status in the title bar, on its own
        _ = ran(); GitStatusCenter.shared.lookForChecks(fake); RunLoop.main.run(until: Date().addingTimeInterval(1))
        check("H6 the title bar starts nothing there", !ran() && GitStatusCenter.shared.state(forCwd: fake) == nil)
    }
}
#endif
