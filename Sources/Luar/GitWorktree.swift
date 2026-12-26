import AppKit
import os

// G4 (spec 9c): a session per git worktree, so parallel sessions never collide.
//
// ⌘K's "New worktree" toggle (Launcher.swift) calls `GitWorktree.create`: `git worktree add -b <branch>
// <path>` off the folder's HEAD, on Git.queue. The default path is a sibling of the repository, never inside
// its working tree:
//
//     ~/code/app                       the repository (its main work tree)
//     ~/code/app-worktrees/luar-1021-1432   a worktree on branch luar/1021-1432 ("/" becomes "-")
//
// Worktrees Luar made are kept in a small registry (Application Support/Luar/worktrees.json, or
// LUAR_WORKTREES_FILE) with the commit they started from. Any other worktree is recognised from its `.git`
// file (plain file reads, off the main thread, once per folder). Either way a session in a worktree is grouped
// under its repository in the sidebar and shows the branch (SessionStore.projectKey, Sidebar.swift).
//
// After a Luar worktree's branch is merged (`git branch --merged <default>` against the default branch and
// its remote-tracking ref, or G1's pull request reading "merged"), Luar offers to remove the worktree and the
// branch: a toast when its last tab closes, and "Remove worktree and branch…" on the session's row. It always
// asks first, and refuses while the worktree has uncommitted changes (spec 9c "Git safety rules"). Merge checks
// run when a session in a worktree finishes a turn, when its tab closes and when Luar becomes active, at most
// once a minute per worktree. No polling.

struct WorktreeInfo: Codable, Equatable {
    /// The worktree's top level.
    var path: String
    /// The repository's main work tree.
    var repo: String
    var branch: String
    /// The commit the branch started from (Luar's own worktrees): a branch still there has nothing to merge.
    var base: String?
    var created: Date?
    /// Made by Luar: only these get the clean-up offer.
    var ours = false
}

extension WorktreeInfo {
    private enum CodingKeys: String, CodingKey { case path, repo, branch, base, created, ours }
    /// `ours` had another name up to 0.0.2 (OldNames).
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(path: try c.decode(String.self, forKey: .path), repo: try c.decode(String.self, forKey: .repo), branch: try c.decode(String.self, forKey: .branch),
                  base: try c.decodeIfPresent(String.self, forKey: .base), created: try c.decodeIfPresent(Date.self, forKey: .created),
                  ours: try c.decodeIfPresent(Bool.self, forKey: .ours) ?? OldNames.worktreeIsOurs(d) ?? false)
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path); try c.encode(repo, forKey: .repo); try c.encode(branch, forKey: .branch)
        try c.encodeIfPresent(base, forKey: .base); try c.encodeIfPresent(created, forKey: .created); try c.encode(ours, forKey: .ours)
        try OldNames.note(worktreeIsOurs: ours, e)
    }
}

enum GitWorktree {
    /// The registry or a probe changed, or a merge check landed. Posted on the main thread.
    static let didChange = Notification.Name("luar.worktreesChanged")

    private struct State {
        var loaded = false
        /// Luar's worktrees by path.
        var registry: [String: WorktreeInfo] = [:]
        /// Folder → the worktree it is in (nil: not in one). Missing: not probed yet.
        var probed: [String: WorktreeInfo?] = [:]
        var probing = Set<String>()
        /// Worktree path → merged into the default branch (local check).
        var merged: [String: Bool] = [:]
        var checkedAt: [String: Date] = [:]
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let ioQueue = DispatchQueue(label: "luar.worktrees", qos: .utility)

    static var registryFile: URL {
        if let f = ProcessInfo.processInfo.environment["LUAR_WORKTREES_FILE"], !f.isEmpty { return URL(fileURLWithPath: f) }
        return Paths.support.appendingPathComponent("worktrees.json")
    }

    /// `..` and `.` resolved, nothing else (NSString.standardizingPath can drop a leading /private, which
    /// would no longer match the realpaths git and the shell report).
    nonisolated static func clean(_ path: String) -> String { URL(fileURLWithPath: path).standardized.path }

    // MARK: Lookup (any thread, never blocks)

    /// The worktree `cwd` is in, from memory. An unknown folder is probed in the background and
    /// `didChange` posts when it lands, so the first call for a folder answers nil.
    static func info(forCwd cwd: String) -> WorktreeInfo? {
        guard !cwd.isEmpty else { return nil }
        let s = state.withLock { $0 }
        if !s.loaded { loadRegistry() }
        for (p, i) in s.registry where cwd == p || cwd.hasPrefix(p + "/") { return i }
        if let hit = s.probed[cwd] { return hit }
        probe(cwd)
        return nil
    }

    /// The project a session in `cwd` belongs to: the repository's matching folder for a worktree (a session
    /// in `app-worktrees/x/web` is under `app/web`), else `cwd` itself.
    static func projectKey(for cwd: String) -> String {
        guard let i = info(forCwd: cwd) else { return cwd }
        return i.repo + cwd.dropFirst(i.path.count)
    }

    /// The branch's merge state: a local merge into the default branch (last check), or G1's pull request
    /// for the session's folder reading merged.
    @MainActor
    static func isMerged(_ i: WorktreeInfo, cwd: String? = nil) -> Bool {
        if state.withLock({ $0.merged[i.path] }) == true { return true }
        return GitStatusCenter.shared.state(forCwd: cwd ?? i.path)?.pr?.state == .merged
    }

    /// A Luar worktree whose branch is merged: the session row offers to clean it up.
    @MainActor
    static func cleanupCandidate(cwd: String) -> WorktreeInfo? {
        guard let i = info(forCwd: cwd), i.ours, isMerged(i, cwd: cwd) else { return nil }
        return i
    }

    /// The worktrees Luar made for the repository at `repo`, with or without a session in them (a project's page).
    static func made(in repo: String) -> [WorktreeInfo] {
        let s = state.withLock { $0 }
        if !s.loaded { loadRegistry() }
        return s.registry.values.filter { $0.repo == repo && $0.ours }.sorted { $0.path < $1.path }
    }

    // MARK: Registry

    private static func loadRegistry() {
        let first = state.withLock { s -> Bool in
            defer { s.loaded = true }
            return !s.loaded
        }
        guard first else { return }
        ioQueue.async {
            guard let data = try? Data(contentsOf: registryFile),
                  let list = try? JSONDecoder().decode([WorktreeInfo].self, from: data) else { return }
            state.withLock { s in for i in list where s.registry[i.path] == nil { s.registry[i.path] = i } }
            DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
        }
    }

    private static func saveRegistry() {
        let list = state.withLock { Array($0.registry.values) }.sorted { $0.path < $1.path }
        ioQueue.async {
            guard let data = try? JSONEncoder().encode(list) else { return }
            try? FileManager.default.createDirectory(at: registryFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: registryFile, options: .atomic)
        }
    }

    static func register(_ i: WorktreeInfo) {
        state.withLock { s in
            s.registry[i.path] = i
            s.probed = s.probed.filter { $0.key != i.path && !$0.key.hasPrefix(i.path + "/") }
        }
        saveRegistry()
    }

    static func unregister(path: String) {
        state.withLock { s in
            s.registry[path] = nil
            s.merged[path] = nil
            s.checkedAt[path] = nil
            s.probed = s.probed.filter { $0.key != path && !$0.key.hasPrefix(path + "/") }
        }
        saveRegistry()
    }

    // MARK: Probe (file reads only)

    private static func probe(_ cwd: String) {
        // a list of earlier sessions names many folders: looking into one that macOS guards would make it ask
        if Look.paper, !EarlierFolders.mayLook(cwd) { return }
        guard state.withLock({ $0.probing.insert(cwd).inserted }) else { return }
        ioQueue.async {
            let found = readWorktree(containing: cwd)
            state.withLock { s in
                s.probing.remove(cwd)
                s.probed[cwd] = .some(found)
            }
            if found != nil { DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) } }
        }
    }

    /// Walks up from `folder` to its `.git`. A `.git` *file* pointing at `<common>/worktrees/<name>` (with a
    /// `commondir` there) is a linked worktree; a `.git` directory, a submodule or no repository is not.
    nonisolated static func readWorktree(containing folder: String) -> WorktreeInfo? {
        let fm = FileManager.default
        var dir = GitWorktree.clean(folder)
        while dir.count > 1 {
            let dotGit = dir + "/.git"
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit, isDirectory: &isDir) {
                guard !isDir.boolValue, let text = try? String(contentsOfFile: dotGit, encoding: .utf8),
                      let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
                var gitDir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
                if !gitDir.hasPrefix("/") { gitDir = (dir as NSString).appendingPathComponent(gitDir) }
                gitDir = GitWorktree.clean(gitDir)
                guard let commonRel = try? String(contentsOfFile: gitDir + "/commondir", encoding: .utf8) else { return nil }
                var common = commonRel.trimmingCharacters(in: .whitespacesAndNewlines)
                if !common.hasPrefix("/") { common = (gitDir as NSString).appendingPathComponent(common) }
                common = GitWorktree.clean(common)
                guard (common as NSString).lastPathComponent == ".git" else { return nil }   // bare repositories: no main work tree
                let head = (try? String(contentsOfFile: gitDir + "/HEAD", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let branch = head.hasPrefix("ref: refs/heads/") ? String(head.dropFirst("ref: refs/heads/".count)) : String(head.prefix(7))
                return WorktreeInfo(path: dir, repo: (common as NSString).deletingLastPathComponent, branch: branch)
            }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// Whether `folder` is inside a git work tree (a `.git` above it), from memory; nil until probed.
    /// `probe` reads it in the background and calls back on the main thread.
    private static let repoCache = Locked([String: Bool]())
    @MainActor private static var repoProbing = Set<String>()
    static func isRepo(_ folder: String) -> Bool? { repoCache.get()[folder] }
    /// One probe per folder at a time; a second ask while it runs is dropped (the first caller hears back).
    @MainActor
    static func probeRepo(_ folder: String, done: @escaping @MainActor (Bool) -> Void) {
        if let hit = repoCache.get()[folder] { DispatchQueue.main.async { MainActor.assumeIsolated { done(hit) } }; return }
        guard repoProbing.insert(folder).inserted else { return }
        ioQueue.async {
            let fm = FileManager.default
            var dir = GitWorktree.clean(folder)
            var found = false
            while dir.count > 1 {
                if fm.fileExists(atPath: dir + "/.git") { found = true; break }
                dir = (dir as NSString).deletingLastPathComponent
            }
            var c = repoCache.get()
            c[folder] = found
            repoCache.set(c)
            DispatchQueue.main.async { MainActor.assumeIsolated { repoProbing.remove(folder); done(found) } }
        }
    }

    // MARK: Create

    struct Created: Equatable {
        var path: String
        var branch: String
        /// Where the session starts: the worktree's copy of the chosen folder (a subfolder of the repository
        /// stays a subfolder).
        var cwd: String
    }

    /// New branches carry the app's shown name. Nothing is recognised by it: which worktrees are ours is kept in a list.
    static let prefix = AppName.shown.lowercased() + "/"

    /// `luar/<MMdd-HHmm>` for a plain session, `luar/issue-<n>-<a few words>` for an issue (G7): whole words
    /// up to 40 characters, never ending on a word like "to" or "the" (QA B-12).
    static func defaultBranch(issue: (number: Int, title: String)? = nil, now: Date = Date()) -> String {
        if let issue {
            let words = issue.title.lowercased().split { !($0.isLetter || $0.isNumber) || !$0.isASCII }.map(String.init)
            var kept: [String] = []
            for w in words.prefix(6) {
                let next = (kept + [w]).joined(separator: "-")
                if next.count > slugLimit { if kept.isEmpty { kept = [String(w.prefix(slugLimit))] }; break }
                kept.append(w)
            }
            while kept.count > 1, let last = kept.last, stopWords.contains(last) { kept.removeLast() }
            let slug = kept.joined(separator: "-")
            return prefix + "issue-\(issue.number)" + (slug.isEmpty ? "" : "-" + slug)
        }
        return prefix + stamp.string(from: now)
    }
    private static let slugLimit = 40
    private static let stopWords: Set<String> = ["a", "an", "the", "to", "of", "for", "in", "on", "at", "by", "with",
                                                 "and", "or", "from", "into", "is", "be", "as", "when", "if"]
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMdd-HHmm"
        return f
    }()

    /// The folder for `branch`'s worktree: `<repo's parent>/<repo name>-worktrees/<branch, "/" → "-">`.
    nonisolated static func worktreePath(repo: String, branch: String) -> String {
        let parent = (repo as NSString).deletingLastPathComponent
        let name = (repo as NSString).lastPathComponent
        return parent + "/" + name + "-worktrees/" + branch.replacingOccurrences(of: "/", with: "-")
    }

    /// Creates a worktree for `folder`'s repository on a new branch off the folder's HEAD, registers it and
    /// calls back on the main thread. `autoSuffix` (the prefilled name) adds -2, -3… when the branch or the
    /// folder is taken; a name the user typed fails instead.
    static func create(from folder: String, branch rawBranch: String, autoSuffix: Bool,
                       done: @escaping @MainActor (Result<Created, WorktreeError>) -> Void) {
        let branch = rawBranch.trimmingCharacters(in: .whitespaces)
        Git.background({ () -> Result<Created, WorktreeError> in
            if let why = RealData.refusal(.changeRepository, at: folder) { return .failure(.message(why)) }
            guard Git.isInstalled else { return .failure(.message("git isn't installed.")) }
            // Making one writes files through the project's filters and runs its hook, before Claude has asked about it.
            if GitTrust.wait(folder) != nil { return .failure(.message("Git waits in \(Fmt.shortPath(folder)) until you trust it. Start a session in the folder itself first.")) }
            let top = Git.run(["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"], in: folder, timeout: 10)
            let lines = top.text.split(separator: "\n").map(String.init)
            guard top.ok, lines.count >= 2 else { return .failure(.message("\(Fmt.shortPath(folder)) isn’t in a git repository.")) }
            let toplevel = lines[0], common = clean(lines[1])
            guard (common as NSString).lastPathComponent == ".git" else { return .failure(.message("Bare repositories aren’t supported.")) }
            let repo = (common as NSString).deletingLastPathComponent
            let head = Git.run(["rev-parse", "--verify", "-q", "HEAD"], in: folder, timeout: 10)
            guard head.ok else { return .failure(.message("The repository has no commits yet.")) }
            let base = head.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !branch.isEmpty, Git.run(["check-ref-format", "--branch", branch], in: folder, timeout: 5).ok else {
                return .failure(.message("“\(branch)” isn’t a valid branch name."))
            }
            let fm = FileManager.default
            var name = branch, n = 1
            while true {
                let taken = Git.run(["show-ref", "--verify", "-q", "refs/heads/" + name], in: folder, timeout: 5).ok
                let path = worktreePath(repo: repo, branch: name)
                if !taken && !fm.fileExists(atPath: path) { break }
                guard autoSuffix, n < 20 else {
                    return .failure(.message(taken ? "A branch named “\(name)” already exists." : "\(Fmt.shortPath(path)) already exists."))
                }
                n += 1
                name = branch + "-\(n)"
            }
            let path = worktreePath(repo: repo, branch: name)
            try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let add = Git.run(["worktree", "add", "-b", name, path], in: folder, timeout: 120)
            guard add.ok else {
                let err = String(decoding: add.err, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? "git worktree add failed."
                return .failure(.message(err.replacingOccurrences(of: "fatal: ", with: "")))
            }
            register(WorktreeInfo(path: path, repo: repo, branch: name, base: base, created: Date(), ours: true))
            // The chosen folder's place inside the repository, carried into the worktree.
            let rel = folder.hasPrefix(toplevel + "/") ? String(folder.dropFirst(toplevel.count)) : ""
            let cwd = !rel.isEmpty && fm.fileExists(atPath: path + rel) ? path + rel : path
            return .success(Created(path: path, branch: name, cwd: cwd))
        }, then: { result in
            if case .success = result { NotificationCenter.default.post(name: didChange, object: nil) }
            done(result)
        })
    }

    enum WorktreeError: Error, Equatable {
        case message(String)
        var text: String { if case .message(let m) = self { return m }; return "" }
    }

    // MARK: Merge checks

    /// The default branch refs to test against: origin/HEAD's target, main / master, and their remote-tracking
    /// refs (a pull request merged on GitHub shows there after a fetch, before the local branch is pulled).
    nonisolated static func defaultRefs(repo: String) -> [String] {
        var refs: [String] = []
        let head = Git.run(["symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD"], in: repo, timeout: 5)
        let remoteDefault = head.ok ? head.text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let local = remoteDefault.hasPrefix("origin/") ? String(remoteDefault.dropFirst("origin/".count)) : ""
        for r in [local, remoteDefault, "main", "master", "origin/main", "origin/master"] where !r.isEmpty && !refs.contains(r) {
            let full = r.hasPrefix("origin/") ? "refs/remotes/" + r : "refs/heads/" + r
            if Git.run(["show-ref", "--verify", "-q", full], in: repo, timeout: 5).ok { refs.append(r) }
        }
        return refs
    }

    /// Merged: the branch has commits of its own (it moved from where it started) and `git branch --merged`
    /// lists it for one of the default refs. Off the main thread.
    nonisolated static func checkMerged(_ i: WorktreeInfo) -> Bool {
        let tip = Git.run(["rev-parse", "--verify", "-q", "refs/heads/" + i.branch], in: i.repo, timeout: 5)
        guard tip.ok else { return false }
        let oid = tip.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let base = i.base, base == oid { return false }   // nothing committed yet: trivially "merged"
        for ref in defaultRefs(repo: i.repo) where ref != i.branch {
            let r = Git.run(["branch", "--list", "--merged", ref, i.branch], in: i.repo, timeout: 10)
            if r.ok, !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        }
        return false
    }

    /// Re-checks the Luar worktrees holding these folders, at most once a minute each (`force` skips that),
    /// then calls back on the main thread with the ones that are merged.
    static func refreshMerged(cwds: [String], force: Bool = false, done: (@MainActor ([WorktreeInfo]) -> Void)? = nil) {
        let now = Date()
        let list = state.withLock { s -> [WorktreeInfo] in
            var list: [WorktreeInfo] = []
            for c in cwds {
                guard let i = s.registry.values.first(where: { c == $0.path || c.hasPrefix($0.path + "/") }), !list.contains(i) else { continue }
                if !force, let t = s.checkedAt[i.path], now.timeIntervalSince(t) < 60 { continue }
                s.checkedAt[i.path] = now
                list.append(i)
            }
            return list
        }
        guard !list.isEmpty else { DispatchQueue.main.async { MainActor.assumeIsolated { done?([]) } }; return }
        Git.background({ list.map { ($0, checkMerged($0)) } }, then: { results in
            let changed = state.withLock { s -> Bool in
                var changed = false
                for (i, m) in results where s.merged[i.path] != m { s.merged[i.path] = m; changed = true }
                return changed
            }
            if changed { NotificationCenter.default.post(name: didChange, object: nil) }
            done?(results.filter { r in r.1 || GitStatusCenter.shared.state(forCwd: r.0.path)?.pr?.state == .merged }.map(\.0))
        })
    }

    private static var activeObserver: NSObjectProtocol?
    /// Luar becoming active re-checks the worktrees of open tabs (the user may have merged elsewhere).
    @MainActor
    static func watchActivation(cwds: @escaping @MainActor () -> [String]) {
        guard activeObserver == nil else { return }
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { refreshMerged(cwds: cwds()) }
        }
    }

    // MARK: Clean-up (always asks first)

    /// The window confirmations and toasts go to. TabsModel and the sidebar have no window of their own.
    @MainActor static var hostWindow: () -> NSWindow? = { NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.contentView != nil } }

    /// A tab in a Luar worktree closed: if no other tab is in it and its branch is merged, a toast offers the
    /// clean-up (which asks again before removing anything).
    @MainActor
    static func tabClosed(cwd: String, otherCwds: [String]) {
        guard let i = info(forCwd: cwd), i.ours else { return }
        // Another tab still there: just re-check, so its row can say "merged".
        guard !otherCwds.contains(where: { $0 == i.path || $0.hasPrefix(i.path + "/") }) else { refreshMerged(cwds: [cwd]); return }
        refreshMerged(cwds: [cwd], force: true) { merged in
            guard merged.contains(where: { $0.path == i.path }) || isMerged(i, cwd: cwd), let w = hostWindow() else { return }
            MToast.show("\(i.branch) is merged. Remove its worktree and branch?", symbol: "arrow.triangle.branch",
                        action: ("Clean up…", { offerCleanup(i, cwd: cwd, session: nil) }), in: w, duration: 8)
        }
    }

    /// Asks before removing `i`'s worktree and its branch (WorktreeRemoval.swift has the rules).
    /// `session`: the tab running in it (its row's menu), which closes first, after the yes.
    @MainActor
    static func offerCleanup(_ i: WorktreeInfo, cwd: String? = nil, from view: NSView? = nil, session: (id: UUID?, name: String, close: () -> Void)?) {
        offerRemoval(i, from: view, session: session.map { Closing(id: $0.id, name: $0.name, close: $0.close) })
    }

    /// A test copy only removes the worktrees in its own list (AccountGuard.swift).
    static func removalRefused(_ i: WorktreeInfo) -> String? {
        RealData.refusal(removing: i, listed: state.withLock { $0.registry[i.path] })
    }

    // MARK: Tests

    /// For the self-test: forget everything in memory.
    static func resetForTests() { state.withLock { $0 = State(loaded: true) }; repoCache.set([:]) }
    static func debugMerged(_ path: String) -> Bool? { state.withLock { $0.merged[path] } }
}
