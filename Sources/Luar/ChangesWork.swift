import AppKit

// What the Changes page knows and does, without the page: reading the work tree, committing what is ticked or staged,
// taking a commit back, and pushing. ChangesMerge.swift settles a merge. Everything here runs git and waits for it, so it
// never runs on the main thread. The page (ChangesPage.swift) asks before anything that can't be taken back.
//
// It stands on today's git code and keeps its rules: writing git runs through `Git` or `ShipGit`, which refuse the real
// account folders in a test copy (AccountGuard.swift); never a force push; nothing outward without a click.

/// One changed file.
struct ChangesFile: Equatable {
    /// As the page shows it: relative to the repository, or with ~.
    var path: String
    var abs: String
    var origPath: String?
    var kind: Git.Kind = .modified
    var added = 0, removed = 0
    var binary = false
    /// Where its uncommitted lines stand. Both can be true.
    var staged = false, unstaged = false
    /// This turn: Claude's for certain, or only seen to change meanwhile.
    var group = TurnChanges.Entry.Group.claude
    /// Why the turn's own changes can't be shown or undone.
    var lost: String?
    var note: String?
    /// A repository of its own inside this one: it can't be thrown away from here, and what changed in it can't be committed.
    var isRepo = false, inRepoOnly = false
    /// It held changes from before this turn as well, which would go along unseen: it starts unticked.
    var earlier = false
    /// Size, time and mode together: changes when the file does. What was on screen, when something is pressed.
    var size = 0
    /// A tick for read is about what was read.
    var stamp: String { "\(added)/\(removed)/\(kind.letter)/\(size)" }
    var name: String { (path as NSString).lastPathComponent }
    var paths: [String] { [path] + (origPath.map { [$0] } ?? []) }
}

struct ChangesCommit: Equatable {
    var sha: String
    var subject: String
    var added = 0, removed = 0
}

/// Everything about the repository the page shows.
struct ChangesFacts: Equatable {
    var root: String
    var gitDir: String
    var ok = false
    var head = GitHeadState()
    var hasHead = true
    var base = "HEAD"
    var files: [ChangesFile] = []
    /// How many parts are staged; once something is, only that is committed.
    var stagedParts = 0
    /// Exactly what is staged (`Git.stagedList`).
    var stagedList = ""
    var conflicts: [ConflictFile] = []
    /// "merge", "rebase"… while one is under way.
    var operation: String?
    /// Which one it is, and where it stands.
    var run: MergeRun?
    /// What each side of it is called.
    var mineName = "this branch", theirsName = "the other side"
    var branch: BranchFacts?
    var ignoredDirs = Set<String>()
}

/// What changes only when HEAD or a remote does.
struct BranchFacts: Equatable {
    var key: String
    var ship: ShipFacts
    var base: Git.BaseRef?
    /// Everything on this branch that its base doesn't have.
    var files: [ChangesFile] = []
    /// Commits the remote doesn't have, newest first.
    var unpushed: [ChangesCommit] = []
}

enum ChangesWork {
    // MARK: Reading

    static func read(root: String, gitDir: String, last: BranchFacts?) -> ChangesFacts {
        var f = ChangesFacts(root: root, gitDir: gitDir)
        let out = Git.run(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all", "--ignored=matching"], in: root, timeout: 15)
        guard out.ok else { return f }
        let status = Git.parseStatus(out.out)
        f.head = GitHeadState.parse(out.out)
        f.hasHead = status.hasHead
        f.base = Git.base(root: root, hasHead: status.hasHead)
        f.ignoredDirs = Set(status.entries.filter { $0.kind == .ignored && $0.isDirectory }.map { String($0.path.dropLast()) })
        guard let staged = Git.numstat(root: root, scope: .staged(base: f.base)), let unstaged = Git.numstat(root: root, scope: .unstaged) else { return f }
        f.files = files(status: status, staged: staged, unstaged: unstaged, root: root)
        if f.files.contains(where: \.staged) {
            // Read before the parts are counted: what is staged in between makes the two differ, and then nothing is committed.
            f.stagedList = Git.stagedList(root: root, base: f.base) ?? ""
            f.stagedParts = parts(Git.run(["diff", "--cached", "--no-color", "--no-ext-diff", "--no-textconv", "-M", f.base], in: root, timeout: 20).out)
        }
        f.run = MergeRun.now(gitDir)
        f.operation = f.run?.op
        let clash = status.entries.filter { $0.kind == .conflicted }
        if !clash.isEmpty || f.operation != nil {
            let op = f.operation ?? "merge", swapped = op == "rebase"
            f.operation = op
            f.conflicts = conflicts(root: root, clash, swapped: swapped).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            (f.mineName, f.theirsName) = sides(gitDir: gitDir, operation: op, branch: f.head.branch, conflicts: f.conflicts, swapped: swapped)
        }
        let key = [f.head.oid, f.head.branch, f.head.upstream, "\(f.head.ahead)", "\(f.head.behind)"].map { $0 ?? "-" }.joined(separator: "|")
        f.branch = last?.key == key ? last : branch(root: root, key: key, hasHead: status.hasHead)
        f.ok = true
        return f
    }

    /// One row per file, however its lines are split between staged and not.
    static func files(status: Git.Status, staged: [Git.NumStat], unstaged: [Git.NumStat], root: String) -> [ChangesFile] {
        var out: [String: ChangesFile] = [:]
        for e in status.entries where e.kind != .ignored && e.kind != .conflicted && !e.isDirectory {
            var f = ChangesFile(path: e.path, abs: root + "/" + e.path, origPath: e.origPath, kind: e.kind)
            let xy = Array(e.xy)
            f.isRepo = e.isRepo; f.inRepoOnly = e.isRepo && e.xy.hasPrefix(".") && !e.sub.hasPrefix("SC")
            if f.inRepoOnly { f.note = "Changes inside it are committed in there" }
            if e.isNewUnstaged, e.xy.hasPrefix(".") {
                // Git has its name and nothing else: a new file like any other. Where it came from is gone, by itself.
                f.kind = .untracked; f.origPath = nil; f.unstaged = true; f.size = size(f.abs)
                (f.added, f.binary) = lines(f.abs)
                out[e.path] = f
                if e.xy == ".R", let o = e.origPath { out[o] = ChangesFile(path: o, abs: root + "/" + o, kind: .deleted, unstaged: true, size: size(root + "/" + o)) }
                continue
            }
            f.staged = e.kind != .untracked && xy.first.map { $0 != "." } ?? false
            f.unstaged = e.kind == .untracked || (xy.count > 1 && xy[1] != ".")
            f.size = size(f.abs)
            if e.kind == .untracked { (f.added, f.binary) = lines(f.abs) }
            out[e.path] = f
        }
        for n in staged + unstaged {
            guard var f = out[n.path], f.kind != .untracked else { continue }
            f.added += n.added ?? 0
            f.removed += n.removed ?? 0
            if n.binary { f.binary = true }
            out[n.path] = f
        }
        return sorted(Array(out.values))
    }
    static func sorted(_ f: [ChangesFile]) -> [ChangesFile] { f.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending } }

    static func size(_ path: String) -> Int {
        var st = stat()
        return lstat(path, &st) == 0 ? (Int(st.st_size) &* 31 &+ Int(st.st_mode)) &* 1_000_003 &+ st.st_mtimespec.tv_sec &* 1_000_000_000 &+ st.st_mtimespec.tv_nsec : 0
    }

    /// A new file's lines; none for one that isn't text, or is very long.
    static func lines(_ path: String) -> (Int, Bool) {
        guard let fh = FileHandle(forReadingAtPath: path) else { return (0, false) }
        defer { try? fh.close() }
        let cap = 2 << 20
        guard let d = try? fh.read(upToCount: cap), !d.isEmpty else { return (0, false) }
        if d.prefix(8000).contains(0) { return (0, true) }
        guard d.count < cap else { return (0, false) }
        return (d.reduce(0) { $0 + ($1 == 10 ? 1 : 0) } + (d.last == 10 ? 0 : 1), false)
    }

    /// Parts in a diff: its hunks, and one for a file that has none (a rename, a picture).
    static func parts(_ diff: Data) -> Int {
        var n = 0, here = 0, inFile = false
        Git.forEachLine(diff) { l in
            if l.starts(with: "diff --git ".utf8) { if inFile { n += max(1, here) }; inFile = true; here = 0 }
            else if l.starts(with: "@@ ".utf8) { here += 1 }
        }
        return n + (inFile ? max(1, here) : 0)
    }

    static func branch(root: String, key: String, hasHead: Bool) -> BranchFacts {
        var b = BranchFacts(key: key, ship: ShipFacts.read(root: root, lookForPR: false))
        guard hasHead else { return b }
        if let ref = Git.baseRef(root: root) {
            b.base = ref
            let scope = Git.DiffScope.commits(from: ref.mergeBase, to: "HEAD")
            if ref.ahead > 0, let stats = Git.numstat(root: root, scope: scope) {
                let kinds = Git.nameStatus(root: root, scope: scope) ?? [:]
                b.files = sorted(stats.map { n in
                    ChangesFile(path: n.path, abs: root + "/" + n.path, origPath: n.origPath, kind: n.origPath != nil ? .renamed : kinds[n.path] ?? .modified,
                                added: n.added ?? 0, removed: n.removed ?? 0, binary: n.binary)
                })
            }
        }
        if b.ship.ahead > 0, b.ship.remote != nil {
            b.unpushed = commits(Git.run(["log", "-8", "--format=%x01%h%x02%s", "--shortstat"] + b.ship.unpushed, in: root, timeout: 10).text)
        }
        return b
    }

    /// `git log --format=%x01%h%x02%s --shortstat`.
    static func commits(_ log: String) -> [ChangesCommit] {
        log.split(separator: "\u{01}").compactMap { rec in
            let lines = rec.split(separator: "\n").map(String.init)
            guard let head = lines.first?.components(separatedBy: "\u{02}"), head.count == 2 else { return nil }
            var c = ChangesCommit(sha: head[0], subject: head[1])
            guard lines.count > 1, let stat = lines.last else { return c }
            for part in stat.components(separatedBy: ",") {
                let n = Int(part.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }) ?? 0
                if part.contains("insertion") { c.added = n } else if part.contains("deletion") { c.removed = n }
            }
            return c
        }
    }

    // MARK: Committing

    /// What the person chose, as the page showed it when they pressed.
    enum Choice {
        /// These files, whole.
        case files([File])
        /// What is staged, and nothing else: the list as it was read (`ChangesFacts.stagedList`).
        case staged(String)
        struct File { var path: String; var stamp: Int }
    }
    static func choice(_ f: [ChangesFile], root: String) -> Choice {
        .files(f.flatMap { f in [Choice.File(path: f.path, stamp: f.size)] + (f.origPath.map { [Choice.File(path: $0, stamp: 0)] } ?? []) })
    }

    enum Outcome: Equatable {
        case done(Made)
        /// Something moved since the page was drawn: nothing was done.
        case moved(String)
        case failed(String)
        case stopped
        /// The branch moved while git worked, and whether that was this commit can't be told, or it went elsewhere.
        case unclear(String)
    }
    struct Made: Equatable {
        var commit: ChangesCommit
        var files: Int
        var full: String
        var branch: String?
        /// What HEAD was, and the files that were staged only for this commit: what taking it back needs. No `before`: it
        /// can't be taken back.
        var before: String?
        var stagedHere: [String]?
    }

    static func headId(_ root: String) -> String? {
        let r = Git.run(["rev-parse", "--verify", "-q", "HEAD"], in: root, timeout: 5)
        return r.ok ? r.text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }
    static func branchNow(_ root: String) -> String? { Git.run(["symbolic-ref", "-q", "--short", "HEAD"], in: root, timeout: 5).text.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
    /// The commit's parents; nil when there is no such commit.
    private static func parents(_ root: String, _ id: String) -> [String]? {
        let r = Git.run(["rev-list", "--parents", "-n", "1", id], in: root, timeout: 5)
        return r.ok ? Array(r.text.split(whereSeparator: \.isWhitespace).map(String.init).dropFirst()) : nil
    }
    private static func tree(_ root: String, _ id: String) -> String? {
        let r = Git.run(["rev-parse", "--verify", "-q", id + "^{tree}"], in: root, timeout: 5)
        return r.ok ? r.text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }
    private static func name(_ p: String) -> String { (p as NSString).lastPathComponent }

    /// Commits exactly what was chosen, on `branch`, or nothing.
    ///
    /// It is made in a copy of the index: what goes in is put there, looked at, and only then committed from there, so
    /// nothing staged meanwhile can slip in, and a commit that doesn't happen (a hook says no, Stop) leaves no trace.
    static func commit(root: String, branch: String?, choice: Choice, message: String, task: ShipTask) -> Outcome {
        if let why = RealData.refusal(git: ["commit"], in: root) { return .failed(why) }
        guard let index = Git.IndexCopy(root: root) else { return .failed("git didn’t answer. The repository may be busy.") }
        let now = Git.status(root: root, ignored: false, untrackedAll: true)
        guard now.ok else { return .failed("git didn’t answer. The repository may be busy.") }
        guard now.branch == branch else { return .moved("The branch changed just now, so nothing was committed.") }
        guard !now.entries.contains(where: { $0.kind == .conflicted }) else { return .moved("There are conflicts now. Settle them first.") }
        if let op = Git.operation(gitDir: index.gitDir) { return .moved("A \(op) is under way now. Finish it first.") }
        let before = headId(root), base = before ?? Git.base(root: root, hasHead: false)
        guard let start = Git.stagedList(root: root, base: base, index: index.path) else { return .failed("git didn’t answer. The repository may be busy.") }
        var list = start, chosen: [String]?
        switch choice {
        case .staged(let seen):
            guard !start.isEmpty else { return .moved("Nothing is staged any more. Look again.") }
            guard start == seen else { return .moved("What is staged changed just now, so nothing was committed. Look again.") }
        case .files(let files):
            guard start.isEmpty else { return .moved("Something was staged just now, so nothing was committed. Look again.") }
            let there = Set(now.entries.flatMap { [$0.path] + ($0.origPath.map { [$0] } ?? []) }), paths = files.map(\.path)
            guard !files.isEmpty, paths.allSatisfy(there.contains) else { return .moved("The files changed just now, so nothing was committed. Look again.") }
            let add = Git.add(root: root, paths: paths, index: index.path)
            guard add.ok else { return .failed(ProcRunner.reason(add, fallback: "git couldn’t stage the files.")) }
            guard let l = Git.stagedList(root: root, base: base, index: index.path) else { return .failed("git didn’t answer. The repository may be busy.") }
            let names = Git.stagedFiles(l)
            // A folder can stand where a file was, and git would take all of it.
            if let more = names.keys.sorted().first(where: { !paths.contains($0) }) { return .moved("\(more) would have gone in as well, so nothing was committed. Look again.") }
            guard !names.isEmpty else { return .failed("git finds nothing in there to commit.") }
            // Looked at after they were taken: what was taken is what was on the page.
            if let f = files.first(where: { size(root + "/" + $0.path) != $0.stamp }) { return .moved("\(name(f.path)) changed just now, so nothing was committed. Look again.") }
            list = l; chosen = Array(names.keys)
        }
        guard !task.isCancelled else { return .stopped }
        let out = ShipGit.run(["commit", "-F", "-"], in: root, input: Data((message + "\n").utf8), timeout: 120, task: task, index: index.path)
        let after = headId(root), said = ProcRunner.reason(out, fallback: "git commit failed.")
        guard let after, after != before else {
            if out.ok { return .unclear("Git says it committed, but the branch is where it was. Look at its history before you try again.") }
            return task.isCancelled ? .stopped : .failed(said)
        }
        // The branch moved. By this commit? Its parent is where the branch stood, and it holds what the copy holds (which
        // a hook may have changed since).
        let mine = parents(root, after) == (before.map { [$0] } ?? []), there = branchNow(root)
        let written = Git.run(["write-tree"], in: root, timeout: 20, index: index.path)
        let same = written.ok && written.text.trimmingCharacters(in: .whitespacesAndNewlines) == tree(root, after)
        guard out.ok else {
            return .unclear("It didn’t go through (\(said)), but a commit was made here at the same moment. Look at the history before you try again.")
        }
        let sure = mine && same && there == branch
        settle(index, root: root, base: base, was: start, before: before, after: after, sure: sure)
        guard sure else {
            if there != branch { return .unclear("It was committed, but the branch changed at the same moment and it may be on \(there.map { "“\($0)”" } ?? "no branch"). Look at the history before you go on.") }
            return .unclear("It was committed, but something else changed the branch at the same moment. Look at the history before you go on.")
        }
        let c = commits(Git.run(["log", "-1", "--format=%x01%h%x02%s", "--shortstat", after], in: root, timeout: 10).text).first
        return .done(Made(commit: c ?? ChangesCommit(sha: String(after.prefix(7)), subject: message.components(separatedBy: "\n")[0]),
                          files: Git.stagedFiles(list).count, full: after, branch: branch, before: before, stagedHere: chosen))
    }

    /// The repository's own index after a commit from the copy: the copy takes its place. If somebody staged something
    /// meanwhile it stays, and only the committed files are brought up to date.
    private static func settle(_ index: Git.IndexCopy, root: String, base: String, was: String, before: String?, after: String, sure: Bool) {
        if sure, index.adopt() { return }
        let then = Git.stagedFiles(was), now = Git.stagedFiles(Git.stagedList(root: root, base: base) ?? "")
        let mine = Git.fields(Git.run(["diff", "--name-only", "--no-renames", "-z", base, after], in: root, timeout: 20).out).filter { then[$0] == now[$0] }
        if !mine.isEmpty { _ = Git.unstage(root: root, paths: mine, hasHead: true) }
    }

    /// Takes a commit back while it is still the last one and nobody else has it. The files aren't touched: their changes
    /// are uncommitted again, staged or not as they were. nil when it went well, else why not.
    static func takeBack(root: String, _ made: Made) -> String? {
        guard let before = made.before, let branch = made.branch else { return "The first commit can’t be taken back here." }
        guard branchNow(root) == branch else { return "You are on another branch now, so it stays." }
        guard headId(root) == made.full else { return "There is a newer commit on top, so it stays." }
        guard parents(root, made.full) == [before] else { return "It joins two branches, so it stays." }
        if let why = wentOut(root: root, made.full, branch: branch) { return why }
        guard let list = Git.stagedList(root: root, base: made.full) else { return "git didn’t answer. The repository may be busy." }
        // Only this branch, and only from this commit: git refuses if it has moved on by now.
        let out = Git.run(["update-ref", "-m", "reset: taking back \(made.commit.sha)", "refs/heads/" + branch, before, made.full], in: root, timeout: 20)
        guard out.ok else { return ProcRunner.reason(out, fallback: "git couldn’t take it back.") }
        // What was staged again since the commit stays staged.
        let again = Git.stagedFiles(list)
        if let files = made.stagedHere?.filter({ again[$0] == nil }), !files.isEmpty { _ = Git.unstage(root: root, paths: files, hasHead: true) }
        return nil
    }

    /// Why a commit counts as pushed; nil when it certainly isn't. A clone that follows only some branches doesn't notice
    /// its own pushes to the others, so there the remote itself is asked.
    private static func wentOut(root: String, _ id: String, branch: String) -> String? {
        let known = Git.run(["branch", "--list", "-r", "--contains", id], in: root, timeout: 10)
        guard known.ok, known.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "It has been pushed, so it stays." }
        for r in Git.run(["remote"], in: root, timeout: 5).text.split(separator: "\n").map(String.init) {
            let follows = Git.run(["config", "--get-all", "remote.\(r).fetch"], in: root, timeout: 5).text.split(separator: "\n").contains { covers(String($0), "refs/heads/" + branch) }
            if follows { continue }
            let there = Git.run(["ls-remote", "--heads", r, "refs/heads/" + branch], in: root, timeout: 15)
            guard there.ok else { return "Whether it has been pushed can’t be told right now, so it stays." }
            guard let tip = there.text.split(whereSeparator: \.isWhitespace).first.map(String.init) else { continue }
            if tip == id { return "It has been pushed, so it stays." }
            let below = Git.run(["merge-base", "--is-ancestor", id, tip], in: root, timeout: 10)
            if below.status != 1 { return below.ok ? "It has been pushed, so it stays." : "Whether it has been pushed can’t be told, so it stays." }
        }
        return nil
    }
    /// Whether a fetch setting ("+refs/heads/*:refs/remotes/origin/*") keeps track of this branch.
    static func covers(_ spec: String, _ ref: String) -> Bool {
        let p = spec.drop { $0 == "+" }.split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 2, !p[1].isEmpty else { return false }
        let star = p[0].split(separator: "*", omittingEmptySubsequences: false)
        return star.count == 2 ? ref.hasPrefix(star[0]) && ref.hasSuffix(star[1]) && ref.count >= star[0].count + star[1].count : p[0] == ref
    }

    // MARK: Pushing

    /// nil when it went through, else why not. `to`: the facts that were on screen when it was pressed. They are read
    /// again: another branch, another place to push to or a newer commit, and nothing goes out. `tip`: the commit to send
    /// when it is newer than those facts, because it was made since, from here.
    static func push(root: String, to ship: ShipFacts, tip: String? = nil, task: ShipTask) -> String? {
        guard let branch = ship.branch else { return "You are not on a branch, so there is nothing to push." }
        guard let remote = ship.remote else { return "This repository has no remote to push to." }
        let f = ShipFacts.read(root: root, lookForPR: false)
        guard f.branch == branch else { return "The branch changed just now, so nothing was pushed." }
        guard f.remote == remote else { return "This branch is pushed to \(f.remote ?? "nowhere") now, so nothing was pushed. Look again." }
        guard let id = tip ?? ship.tip, f.tip == id else { return "There is a newer commit on \(branch) now, so nothing was pushed. Look again." }
        let out = ShipGit.push(root: root, branch: branch, tip: id, remote: remote, setUpstream: f.setsUpstream, task: task)
        if out.ok { return nil }
        if task.isCancelled || out.timedOut { return "The push was \(out.timedOut ? "taking too long and was " : "")stopped. It may have gone through already: look at \(remote)/\(branch) before you rely on it." }
        return ShipGit.wasRefused(out) ? "\(remote)/\(branch) has commits you don’t have yet, so the push was refused. Pull first: \(AppName.shown) never overwrites them."
            : ProcRunner.reason(out, fallback: "git push failed.")
    }

    // MARK: Throwing away

    /// A deleted file, back again. If something stands there by now, that stays.
    static func bringBack(root: String, _ f: ChangesFile) -> Git.Output {
        if let why = RealData.refusal(.changeFile, at: root + "/" + f.path) { return no(why) }
        guard size(root + "/" + f.path) == 0 else { return no("\(f.name) is there again, so it stays as it is.") }
        return Git.discard(root: root, paths: [f.path])
    }
    /// A new file. `stamp`: what it was on the page.
    static func toTrash(root: String, path: String, stamp: Int?) -> Git.Output {
        let full = root + "/" + path
        if let why = RealData.refusal(.changeFile, at: full) { return no(why) }
        if let stamp, size(full) != stamp { return no(name(path) + since) }
        do { _ = try TurnChanges.trash(full) } catch { return no(error.localizedDescription) }
        // Git may have been told its name (`git add -N`); it would now miss it.
        let st = Git.run(["status", "--porcelain=v2", "-z", "--untracked-files=no", "--no-renames", "--", path], in: root, timeout: 10)
        if Git.parseStatus(st.out).entries.contains(where: { $0.path == path && $0.xy == ".D" }), !Git.run(["rev-parse", "--verify", "-q", "HEAD:" + path], in: root, timeout: 5).ok {
            _ = Git.unstage(root: root, paths: [path], hasHead: headId(root) != nil)
        }
        return Git.Output(status: 0, out: Data(), err: Data(), timedOut: false)
    }
    // MARK: This turn

    /// The files that held uncommitted changes when the turn began: committing one whole takes those along, and the page
    /// shows only the turn's. One whose earlier contents aren't known counts as well.
    static func earlier(root: String, _ entries: [TurnChanges.Entry]) -> Set<String> {
        var by: [String: TurnChanges.Entry] = [:]
        for e in entries { let p = TurnChanges.display(e.path, root: root); if !p.hasPrefix("/"), !p.hasPrefix("~") { by[p] = e } }
        guard !by.isEmpty else { return [] }
        let r = Git.run(["ls-tree", "-r", "-z", "--full-tree", "HEAD", "--"] + by.keys.prefix(1000), in: root, timeout: 15)
        var blobs: [String: String] = [:]
        for l in Git.fields(r.out) {
            let p = l.split(separator: "\t", maxSplits: 1).map(String.init)
            if p.count == 2 { blobs[p[1]] = p[0].split(separator: " ").last.map(String.init) }
        }
        return Set(by.compactMap { p, e -> String? in
            if e.created { return blobs[p] == nil ? nil : e.path }
            guard e.lost == nil, let was = TurnChanges.preTurn(e), let blob = blobs[p] else { return e.path }
            if TurnSnapshots.blobId(was, length: blob.count) == blob { return nil }
            // Line endings and filters: the file can be the committed one and still not be its bytes.
            let h = Git.run(["hash-object", "--stdin", "--path=" + p], in: root, timeout: 10, input: was)
            return h.ok && h.text.trimmingCharacters(in: .whitespacesAndNewlines) == blob ? nil : e.path
        })
    }

    // MARK: Drafting

    /// What Claude reads to write the message. `files` nil: what is staged. New files are shown as added lines; one that
    /// may hold secrets is only named (DraftDiff.swift).
    static func commitInput(root: String, base: String, files: [ChangesFile]?) -> String {
        guard let files else {
            let d = DraftDiff.make(root: root, args: ["--cached", base], base: base)
            return d.words.clean(d.stat + "\n" + ShipDraft.cut(d.diff))
        }
        let old = files.filter { $0.kind != .untracked }, new = files.filter { $0.kind == .untracked }
        var d = DraftDiff.make(root: root, args: [base], base: base, only: Set(old.flatMap(\.paths)))
        for f in new where !TurnSnapshots.isSecret(f.path) {
            d.stat += " \(f.path) | new file, \(f.added) lines\n"
            guard d.diff.utf8.count < ShipDraft.diffCap, let t = DiffPage.untrackedDiff(root: root, path: f.path) else { continue }
            d.diff += "diff --git a/\(f.path) b/\(f.path)\n" + ShipDraft.cut(String(decoding: t, as: UTF8.self), cap: 8_000) + "\n"
        }
        for f in new where TurnSnapshots.isSecret(f.path) { d.stat += " \(f.path) | contents left out\n" }
        return d.words.clean(d.stat + "\n" + ShipDraft.cut(d.diff))
    }

    static func draftMessage(root: String, base: String, files: [ChangesFile]?, account: Account?, task: ShipTask) -> ShipClaude.Draft {
        let subjects = Git.run(["log", "-8", "--format=%s"], in: root, timeout: 10).text.split(separator: "\n").map(String.init)
        return ShipClaude.draft(prompt: ShipDraft.commitPrompt(subjects: subjects), input: commitInput(root: root, base: base, files: files),
                                root: root, account: account, task: task)
    }
}
