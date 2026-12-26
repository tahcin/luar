import AppKit

// Removing a worktree the app made, merged or not: the one way there is (its session's menu, the notice when that closes,
// the foot of the project's page). The rules, because this can throw away work (review of 26 Dec, H2 to H4):
//
// - What goes is read right before the question, said in it in plain words, and read again after the yes. Anything new
//   since then asks again. What can't be read isn't removed.
// - The folder goes to the Trash with everything in it, also what git ignores (.env, a local database). When the Trash
//   doesn't take it, nothing else happens.
// - The branch goes only while it stands on the very commit that was counted, whatever "merged" once said; commits that
//   no other branch, tag or remote has are counted and named, also those the folder stands on without a branch.
// - Never while a session, or any other program, works in the folder. A session that has to close first is waited for.
// - The commits of a worktree's submodules live in git's notes on it, not in its folder, and go with them: those never
//   pushed are counted and named one by one.
// - Left alone: a locked worktree, and one git can't read.

/// What goes with a worktree and its branch.
struct WorktreeLoss: Equatable {
    /// Commits no other branch, tag or remote has.
    var commits = 0
    /// Changed or new files that are not committed.
    var files: [String] = []
    /// What git ignores: names only, a folder counts as one.
    var ignored: [String] = []
    /// Submodules with commits that were never pushed, stashed ones included.
    struct Sub: Equatable { var path: String, commits: Int }
    var subs: [Sub] = []
    /// The folder is still there.
    var exists = true
    /// Another folder has the branch open: git keeps it, and so do we.
    var branchStays = false
    /// The branch and what the folder stands on, as they were counted.
    var tip = "", head = ""

    /// The question's words.
    func words(branch: String, merged: Bool = false, closes: String? = nil) -> String {
        func names(_ l: [String]) -> String {
            let short = l.map { ($0 as NSString).lastPathComponent }
            return short.count <= 3 ? short.joined(separator: ", ") : short.prefix(2).joined(separator: ", ") + " and \(l.count - 2) more"
        }
        var out: [String] = []
        if commits > 0 {
            out.append("\(commits == 1 ? "One commit is" : "\(Say.number(commits)) commits are") nowhere else and \(commits == 1 ? "is" : "are") gone for good\(merged ? ", though \(branch) was merged" : "").")
        } else if subs.isEmpty { out.append(merged ? "\(branch) is merged, so no commit is lost." : "No commit is lost: every one is on another branch too.") }
        for s in subs { out.append("\(s.commits == 1 ? "One commit" : "\(Say.number(s.commits)) commits") in the submodule \(s.path) \(s.commits == 1 ? "was never pushed and is" : "were never pushed and are") gone for good.") }
        if exists {
            var more: [String] = []
            if !files.isEmpty { more.append("\(files.count == 1 ? "one file" : "\(Say.lower(files.count)) files") not committed (\(names(files)))") }
            if !ignored.isEmpty { more.append("what git ignores (\(names(ignored)))") }
            out.append("Its folder goes to the Trash" + (more.isEmpty ? "." : ", with " + more.joined(separator: " and ") + "."))
        } else { out.append("Its folder isn’t there any more.") }
        if branchStays { out.append("The branch stays, because another folder has it open.") }
        if let closes { out.append("“\(closes)” closes first; you can continue it later.") }
        return out.joined(separator: " ")
    }
}

extension GitWorktree {
    enum Survey: Equatable { case can(WorktreeLoss), cannot(String) }
    enum Removal: Equatable { case removed(branchStays: Bool), changed, failed(String) }

    /// Git's own notes on this worktree, `<repo>/.git/worktrees/<name>`, found by the folder they point at.
    nonisolated private static func notes(_ i: WorktreeInfo) -> String? {
        let all = i.repo + "/.git/worktrees"
        return (try? FileManager.default.contentsOfDirectory(atPath: all))?.map { all + "/" + $0 }.first { dir in
            guard let at = (try? String(contentsOfFile: dir + "/gitdir", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return clean(at) == clean(i.path) + "/.git"
        }
    }
    nonisolated private static func line(_ args: [String], _ at: String) -> String? {
        let r = Git.run(args, in: at, timeout: 30)
        return r.ok ? r.text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    /// Off the main thread.
    nonisolated static func survey(_ i: WorktreeInfo) -> Survey {
        let fm = FileManager.default, unread = Survey.cannot("Git couldn’t read this worktree, so it was left alone")
        guard let notes = notes(i) else { return .cannot("Git doesn’t know this worktree any more. Nothing was removed") }
        if fm.fileExists(atPath: notes + "/locked") { return .cannot("It is locked. Unlock it with “git worktree unlock” first") }
        var l = WorktreeLoss()
        l.exists = fm.fileExists(atPath: i.path)
        // A drive that isn't plugged in is not a folder that is gone.
        if !l.exists, i.path.hasPrefix("/Volumes/"), !fm.fileExists(atPath: i.path.split(separator: "/").prefix(2).reduce("") { $0 + "/" + $1 }) { return .cannot("Its drive isn’t connected") }
        guard let head = line(["rev-parse", "--verify", "-q", "worktrees/\((notes as NSString).lastPathComponent)/HEAD"], i.repo),
              let tip = line(["rev-parse", "--verify", "-q", "refs/heads/" + i.branch], i.repo),
              let list = line(["worktree", "list", "--porcelain"], i.repo) else { return unread }
        l.head = head; l.tip = tip
        l.branchStays = list.components(separatedBy: "\n\n").contains { block in
            let rows = block.split(separator: "\n").map(String.init)
            return rows.contains("branch refs/heads/" + i.branch) && !rows.contains { $0.hasPrefix("worktree ") && clean(String($0.dropFirst(9))) == clean(i.path) }
        }
        let others = ["--not"] + (l.branchStays ? [] : ["--exclude=" + i.branch]) + ["--branches", "--tags", "--remotes"]
        guard let c = line(["rev-list", "--count", tip, head] + others, i.repo).flatMap({ Int($0) }) else { return unread }
        l.commits = c
        // Every submodule's own repository, also one that was taken out of the folder again.
        for dir in repositories(under: notes + "/modules") {
            guard let c = line(["--git-dir=" + dir, "--work-tree=/", "rev-list", "--count", "--all", "--not", "--remotes"], i.repo).flatMap({ Int($0) }) else { return unread }
            if c > 0 { l.subs.append(.init(path: String(dir.dropFirst(notes.count + 9)).replacingOccurrences(of: "/modules/", with: "/"), commits: c)) }
        }
        if l.exists {
            guard let own = status(i.path), let subs = submodules(i.path) else { return unread }
            l.files = own.files; l.ignored = own.ignored
            for sub in subs {
                guard let s = status(i.path + "/" + sub) else { return unread }
                // "lib" is changed because of what is in it: that is what gets named.
                if !s.files.isEmpty || l.subs.contains(where: { $0.path == sub }) { l.files.removeAll { $0 == sub } }
                l.files += s.files.map { sub + "/" + $0 }; l.ignored += s.ignored.map { sub + "/" + $0 }
            }
        }
        return .can(l)
    }

    /// Said outright, whatever the person's git settings leave out of a status. nil: git can't read it.
    nonisolated private static func status(_ at: String) -> (files: [String], ignored: [String])? {
        let s = Git.run(["status", "--porcelain", "-z", "--no-renames", "--untracked-files=all", "--ignored=matching", "--ignore-submodules=none"], in: at, timeout: 60)
        guard s.ok else { return nil }
        let rows: [String] = s.text.split(separator: "\0").map { String($0) }.filter { $0.count > 3 }
        return (rows.filter { !$0.hasPrefix("!! ") }.map { String($0.dropFirst(3)) }, rows.filter { $0.hasPrefix("!! ") }.map { String($0.dropFirst(3)) })
    }

    /// The submodules that are checked out in the folder, those inside another one included.
    nonisolated private static func submodules(_ at: String) -> [String]? {
        let r = Git.run(["submodule", "status", "--recursive"], in: at, timeout: 60)
        guard r.ok else { return nil }
        // " <commit> path (name)"; one that was never checked out starts with "-"
        return r.text.split(separator: "\n").filter { !$0.hasPrefix("-") }.compactMap { row in
            guard let gap = row.dropFirst().firstIndex(of: " ") else { return nil }
            let rest = row[row.index(after: gap)...]
            return String(rest.range(of: " (", options: .backwards).map { rest[..<$0.lowerBound] } ?? rest)
        }
    }

    nonisolated private static func repositories(under dir: String) -> [String] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted().flatMap { n -> [String] in
            let at = dir + "/" + n
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: at, isDirectory: &isDir), isDir.boolValue else { return [] }
            // A submodule's name may have slashes in it: then this is only a folder on the way.
            guard fm.fileExists(atPath: at + "/HEAD"), fm.fileExists(atPath: at + "/objects") else { return repositories(under: at) }
            return [at] + repositories(under: at + "/modules")
        }
    }

    /// A program of this user's that works in the folder: its name.
    nonisolated static func program(in path: String) -> String? {
        ProcessStats.table().values.first { p in
            var v = proc_vnodepathinfo()
            let n = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            guard proc_pidinfo(p.pid, PROC_PIDVNODEPATHINFO, 0, &v, n) == n else { return false }
            let cwd = withUnsafeBytes(of: &v.pvi_cdir.vip_path) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
            return cwd == path || cwd.hasPrefix(path + "/")
        }?.comm
    }

    /// A session, here (also one closed a moment ago) or in another app, works in the worktree. `besides`: not counting this one.
    @MainActor static func isInUse(_ i: WorktreeInfo, besides: UUID? = nil) -> Bool {
        guard let wc = MainWindowController.existing else { return false }
        let snap = wc.sessions.snapshot, tabs = (wc.tabs.tabs + wc.tabs.parked).filter { $0.id != besides && $0.state != .exited }
        let cwds = tabs.map(\.cwd) + snap.live.filter { $0.id != besides && $0.status != .exited }.map(\.cwd) + snap.outside.filter { !$0.ended }.map(\.cwd)
        return cwds.contains { $0 == i.path || $0.hasPrefix(i.path + "/") }
    }

    /// The ones for a project's page: made here, not merged, still on disk, and nobody in them.
    @MainActor static func leftOver(in project: String) -> [WorktreeInfo] {
        made(in: project).filter { !isMerged($0) && !isInUse($0) && FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The session a removal was asked from: it has to close first.
    struct Closing {
        let id: UUID?
        let name: String
        let close: () -> Void
        init(id: UUID?, name: String, close: @escaping () -> Void) { self.id = id; self.name = name; self.close = close }
    }
    /// How long that may take: its Undo, a question of its own, and Claude's end.
    static let closingTakes: TimeInterval = 30

    /// Asks, and removes after a yes. `ask`, `inUse` and `done` are the checks' way in.
    @MainActor
    static func offerRemoval(_ i: WorktreeInfo, from view: NSView? = nil, session: Closing? = nil, ask: ((Question, @escaping @MainActor () -> Void) -> Void)? = nil,
                             inUse: @escaping @MainActor (WorktreeInfo, UUID?) -> Bool = { isInUse($0, besides: $1) }, waits: TimeInterval = closingTakes,
                             done: @escaping @MainActor (String?) -> Void = said) {
        if let why = removalRefused(i) { done(why); return }
        guard !inUse(i, session?.id) else { done("Another session is open in it. Close that one first"); return }
        let merged = isMerged(i)
        Git.background({ (survey(i), session == nil ? program(in: i.path) : nil) }, then: { s, busy in
            if let busy { done("“\(busy)” is still running in it. Stop it first"); return }
            guard case .can(let l) = s else {
                // Neither a folder nor git's notes: nothing left to offer again.
                if !FileManager.default.fileExists(atPath: i.path), notes(i) == nil { unregister(path: i.path) }
                if case .cannot(let why) = s { done(why) }
                return
            }
            let q = Question(title: "Remove \(i.branch)?", message: l.words(branch: i.branch, merged: merged, closes: session?.name), yes: "Remove")
            @MainActor func go() {
                removeAgreed(i, l, inUse: { inUse(i, nil) }) { r in
                    switch r {
                    case .changed: offerRemoval(i, from: view, ask: ask, inUse: inUse, waits: waits, done: done)
                    case .failed(let why): done(why)
                    case .removed: done(nil)
                    }
                }
            }
            let yes: @MainActor () -> Void = {
                guard let session else { go(); return }
                session.close()
                // Closing may ask a question of its own, and can be undone for a few seconds. Until it is really over, nothing is touched.
                waitUntilFree(until: Date().addingTimeInterval(waits), { !inUse(i, nil) && program(in: i.path) == nil }) { free in free ? go() : done("“\(session.name)” is still open") }
            }
            if let ask { ask(q, yes) } else if Look.akari { Ask.show(q, from: view, in: hostWindow()) { _ in yes() } } else if let host = hostWindow()?.contentView {
                PageDialog.present(in: host, title: q.title, message: q.message, buttons: [("Cancel", .secondary), ("Remove", .danger)]) { b, _ in if b == 1 { yes() } }
            }
        })
    }

    @MainActor private static func waitUntilFree(until end: Date, _ free: @escaping @MainActor () -> Bool, _ then: @escaping @MainActor (Bool) -> Void) {
        if free() { then(true); return }
        guard Date() < end else { then(false); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { waitUntilFree(until: end, free, then) } }
    }

    @MainActor static func said(_ error: String?) {
        if Look.akari {
            if let error { Toasts.failed("Not removed", error) } else { Toasts.show(Toast("Worktree removed", "Its folder is in the Trash", lead: .icon("worktree"))) }
        } else if let w = hostWindow() { MToast.show(error.map { "Not removed. " + $0 } ?? "Removed the worktree. Its folder is in the Trash.", symbol: error == nil ? "checkmark.circle" : "exclamationmark.triangle", in: w, duration: 6) }
    }

    /// `agreed` is what the person said yes to. Anything else there by now: nothing happens, and it is asked again.
    @MainActor
    static func removeAgreed(_ i: WorktreeInfo, _ agreed: WorktreeLoss, inUse: @escaping @MainActor () -> Bool = { false }, done: @escaping @MainActor (Removal) -> Void) {
        if let why = removalRefused(i) { done(.failed(why)); return }
        guard !inUse() else { done(.failed("A session is open in it")); return }
        Git.background({ () -> Removal in
            if let p = program(in: i.path) { return .failed("“\(p)” is still running in it. Stop it first") }
            switch survey(i) {
            case .cannot(let why): return .failed(why)
            case .can(let now): guard now == agreed else { return .changed }
            }
            guard let notes = notes(i) else { return .changed }
            if agreed.exists { do { _ = try TurnChanges.trash(i.path) } catch { return .failed("Its folder couldn’t be moved to the Trash: \(error.localizedDescription)") } }
            // Something was committed in the last moment: git's notes and the branch stay, and with them the commit.
            let name = (notes as NSString).lastPathComponent
            guard line(["rev-parse", "--verify", "-q", "worktrees/\(name)/HEAD"], i.repo) == agreed.head else { return .failed("Something was committed just now. The folder is in the Trash, the commits stayed") }
            // This one's entry only: `prune` would also forget worktrees on a drive that isn't plugged in now.
            guard Git.run(["worktree", "remove", i.path], in: i.repo, timeout: 30).ok else { return .failed("Its folder is in the Trash, but git still lists it") }
            if agreed.branchStays { return .removed(branchStays: true) }
            // Only while it still is the commit that was counted; git checks that as it deletes.
            guard Git.run(["update-ref", "-d", "refs/heads/" + i.branch, agreed.tip], in: i.repo, timeout: 10).ok else { return .failed("Its folder is in the Trash, but the branch stayed") }
            _ = Git.run(["config", "--remove-section", "branch." + i.branch], in: i.repo, timeout: 5)
            return .removed(branchStays: false)
        }, then: { r in
            if case .removed = r { unregister(path: i.path) }
            NotificationCenter.default.post(name: didChange, object: nil)
            done(r)
        })
    }
}
