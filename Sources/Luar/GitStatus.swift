import AppKit

// G1 (spec 9c): git in the session header. Branch, ahead/behind, uncommitted count and the branch's pull
// request (open, draft, checks, review requested) next to the session, in the title bar and in split panes'
// headers.
//
// No polling. Local state (`git status --porcelain=v2 --branch`) refreshes when the repo's git dir changes
// (FSEvents on HEAD, index, refs, packed-refs, logs/HEAD), when one of its sessions finishes a turn, and when
// a session in it comes on screen after something went stale. Pull request state (`gh pr view`) is cached
// per repo + branch and fetched only when the branch or HEAD moves or a turn ends, at most every
// `GitStatusCenter.prMinInterval`, backing off on failures (gh missing, signed out, no remote, offline).
// All git and gh work runs on Git.queue; the main thread only reads the cache and filters FSEvents paths.
// Repos of hidden sessions are watched (an idle FSEvents stream costs nothing) but only marked stale; git
// runs for what's on screen.

struct GitHeadState: Equatable {
    /// nil when HEAD is detached (then `oid` names the commit).
    var branch: String?
    var oid: String?
    var upstream: String?
    var ahead = 0
    var behind = 0
    /// Changed, staged, untracked and conflicted entries (not ignored).
    var changes = 0

    var shortOid: String? { oid.map { String($0.prefix(7)) } }
    var displayBranch: String { branch ?? shortOid ?? "HEAD" }

    /// Parses `git status --porcelain=v2 -z --branch` output (headers plus entries).
    static func parse(_ data: Data) -> GitHeadState {
        var h = GitHeadState()
        let status = Git.parseStatus(data)
        h.branch = status.branch
        h.changes = status.changes.count
        for rec in Git.fields(data) where rec.hasPrefix("# ") {
            if rec.hasPrefix("# branch.oid ") {
                let o = String(rec.dropFirst("# branch.oid ".count))
                h.oid = o == "(initial)" ? nil : o
            } else if rec.hasPrefix("# branch.upstream ") {
                h.upstream = String(rec.dropFirst("# branch.upstream ".count))
            } else if rec.hasPrefix("# branch.ab ") {
                for part in rec.dropFirst("# branch.ab ".count).split(separator: " ") {
                    if part.hasPrefix("+") { h.ahead = Int(part.dropFirst()) ?? 0 }
                    if part.hasPrefix("-") { h.behind = Int(part.dropFirst()) ?? 0 }
                }
            }
        }
        return h
    }
}

struct PullRequestState: Equatable {
    enum State: Equatable { case open, draft, merged, closed }
    enum Checks: Equatable { case none, pending, passing, failing }
    var number: Int
    var state: State
    var checks: Checks
    var reviewRequested: Bool
    var approved: Bool
    var changesRequested: Bool
    var url: URL?

    /// Parses `gh pr view --json number,state,isDraft,statusCheckRollup,reviewDecision,reviewRequests,url`.
    static func parse(_ data: Data) -> PullRequestState? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let number = o["number"] as? Int else { return nil }
        let raw = (o["state"] as? String ?? "").uppercased()
        let state: State
        switch raw {
        case "MERGED": state = .merged
        case "CLOSED": state = .closed
        default: state = (o["isDraft"] as? Bool ?? false) ? .draft : .open
        }
        let decision = (o["reviewDecision"] as? String ?? "").uppercased()
        let requests = (o["reviewRequests"] as? [Any])?.count ?? 0
        var url: URL?
        if let s = o["url"] as? String, let u = URL(string: s), u.scheme == "https" { url = u }
        return PullRequestState(number: number, state: state, checks: rollup(o["statusCheckRollup"] as? [[String: Any]] ?? []),
                                reviewRequested: requests > 0, approved: decision == "APPROVED",
                                changesRequested: decision == "CHANGES_REQUESTED", url: url)
    }

    /// One verdict for all checks: any failure fails, else anything still running is pending.
    static func rollup(_ items: [[String: Any]]) -> Checks {
        var any = false, pending = false
        for c in items {
            any = true
            if let st = c["state"] as? String {   // StatusContext
                switch st.uppercased() {
                case "FAILURE", "ERROR": return .failing
                case "PENDING", "EXPECTED": pending = true
                default: break
                }
                continue
            }
            // CheckRun
            if (c["status"] as? String ?? "").uppercased() != "COMPLETED" { pending = true; continue }
            switch (c["conclusion"] as? String ?? "").uppercased() {
            case "FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE": return .failing
            default: break
            }
        }
        return !any ? .none : pending ? .pending : .passing
    }
}

/// What a header shows for one folder.
struct GitChipState: Equatable {
    var head: GitHeadState
    var pr: PullRequestState?
}

// MARK: - gh

enum GitHub {
    /// The gh binary, or nil. Searched on every fetch (a few stats, off the main thread), so installing gh
    /// is picked up. PATH first (a test instance can put a stub there), then Homebrew's usual places.
    static var executable: String? {
        let fm = FileManager.default
        let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        for dir in path + ["/opt/homebrew/bin", "/usr/local/bin"] where fm.isExecutableFile(atPath: dir + "/gh") {
            return dir + "/gh"
        }
        return nil
    }

    enum Result { case pr(PullRequestState), noPullRequest, failed, missing }

    /// The environment every gh call gets: no prompts, spinners, colours or update checks, and Homebrew on
    /// PATH (gh runs git; a Finder-launched app's PATH lacks Homebrew).
    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["GH_PROMPT_DISABLED"] = "1"
        env["GH_NO_UPDATE_NOTIFIER"] = "1"
        env["GH_SPINNER_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["PATH"] = (env["PATH"].map { $0 + ":" } ?? "") + "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        return env
    }

    /// Runs gh in `root`. Never call on the main thread. `task` lets the user stop it (the Ship sheet).
    static func run(_ args: [String], in root: String, input: Data? = nil, timeout: TimeInterval = 20, task: ShipTask? = nil) -> Git.Output {
        guard let gh = executable else { return Git.Output(status: -1, out: Data(), err: Data("gh is not installed".utf8), timedOut: false) }
        return ProcRunner.run(gh, args, cwd: root, env: environment, input: input, timeout: timeout, task: task)
    }

    /// The fields `PullRequestState.parse` reads.
    static let stateFields = "number,state,isDraft,statusCheckRollup,reviewDecision,reviewRequests,url"

    /// `gh pr view` for the checked-out branch. Never call on the main thread. Read-only.
    static func pullRequest(root: String) -> Result {
        guard executable != nil else { return .missing }
        let out = run(["pr", "view", "--json", stateFields], in: root)
        if out.ok, let pr = PullRequestState.parse(out.out) { return .pr(pr) }
        return isNoPullRequest(out) ? .noPullRequest : .failed
    }

    static func isNoPullRequest(_ out: Git.Output) -> Bool {
        String(decoding: out.err, as: UTF8.self).lowercased().contains("no pull requests found")
    }

    /// gh is there but has no login (or its token was revoked): what the pull request page says instead of
    /// a bare failure. Not when the repo simply isn't on GitHub: gh's "no known GitHub host" error also
    /// mentions `gh auth login` (QA R-2).
    static func isSignedOut(_ out: Git.Output) -> Bool {
        if isNotGitHub(out) { return false }
        let e = String(decoding: out.err, as: UTF8.self).lowercased()
        return e.contains("gh auth login") || e.contains("not logged in") || e.contains("authentication") || e.contains("http 401")
    }

    /// gh's answer for a repo none of whose remotes is a GitHub host it knows (GitLab, self-hosted, a local
    /// bare repo): "none of the git remotes configured for this repository point to a known GitHub host".
    static func isNotGitHub(_ out: Git.Output) -> Bool {
        let e = String(decoding: out.err, as: UTF8.self).lowercased()
        return e.contains("known github host") || e.contains("none of the git remotes")
    }

    /// The host of a remote URL: https://host/…, ssh://user@host:port/…, user@host:path (scp form). Nil for a
    /// local path or file:// URL.
    static func host(ofRemote url: String) -> String? {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.contains("://") {
            guard !u.hasPrefix("file:"), let h = URL(string: u)?.host, !h.isEmpty else { return nil }
            return h.lowercased()
        }
        // scp form: [user@]host:path, where host has no slash before the colon.
        guard let colon = u.firstIndex(of: ":"), !u[..<colon].contains("/") else { return nil }
        let left = u[..<colon]
        let h = left.split(separator: "@").last.map(String.init) ?? String(left)
        return h.isEmpty ? nil : h.lowercased()
    }

    /// Hosts gh is set up for (its hosts.yml top-level keys; no tokens are read or kept), plus github.com.
    static var knownHosts: Set<String> {
        var hosts: Set<String> = ["github.com"]
        let env = ProcessInfo.processInfo.environment
        let dir = env["GH_CONFIG_DIR"] ?? env["XDG_CONFIG_HOME"].map { $0 + "/gh" } ?? NSHomeDirectory() + "/.config/gh"
        if let text = try? String(contentsOfFile: dir + "/hosts.yml", encoding: .utf8) {
            for line in text.split(separator: "\n") where !line.hasPrefix(" ") && !line.hasPrefix("\t") && line.hasSuffix(":") {
                hosts.insert(line.dropLast().trimmingCharacters(in: .whitespaces).lowercased())
            }
        }
        return hosts
    }

    /// Some remote of the repo is on GitHub (github.com, a GitHub Enterprise host gh knows, or a host named
    /// like one). Never call on the main thread.
    static func hasGitHubRemote(root: String, remote: String? = nil) -> Bool {
        let lines = Git.run(["remote", "-v"], in: root, timeout: 5).text.split(separator: "\n")
        let known = knownHosts
        for line in lines {
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard cols.count >= 2, remote == nil || cols[0] == remote, let h = host(ofRemote: cols[1]) else { continue }
            if known.contains(h) || h.hasPrefix("github.") || h.hasSuffix(".github.com") { return true }
        }
        return false
    }
}

// MARK: - The cache and its triggers

@MainActor
final class GitStatusCenter {
    static let shared = GitStatusCenter()

    /// Shortest gap between two `gh` calls for one repo + branch, whatever triggers them.
    static let prMinInterval: TimeInterval = 15
    /// Failures back off from this, doubling, up to `prMaxBackoff`.
    static let prBackoff: TimeInterval = 30
    static let prMaxBackoff: TimeInterval = 30 * 60
    /// A session coming on screen re-reads its repo if the last read is older than this (edits outside
    /// Claude don't touch the git dir).
    static let showRefreshAge: TimeInterval = 10
    private let debug = ProcessInfo.processInfo.environment["MOCHI_GIT_DEBUG"] == "1"

    private final class RepoState {
        let repo: Git.Repo
        var watch: FSWatch?
        /// The working tree, only while the repo is on screen (QA A-4: the count followed only the git dir and
        /// turn ends, so edits made outside Claude's turns lagged for minutes).
        var treeWatch: FSWatch?
        var coalescer: Coalescer?
        var head: GitHeadState?
        var readAt = Date.distantPast
        /// Something changed while nothing in this repo was on screen.
        var stale = false
        /// A turn ended or HEAD moved while hidden: fetch the pull request when shown.
        var prStale = false
        init(repo: Git.Repo) { self.repo = repo }
    }

    private struct PRCache {
        var pr: PullRequestState?
        var fetchedAt = Date.distantPast
        var nextAllowed = Date.distantPast
        var failures = 0
        var inFlight = false
        var again = false
        var deferred: DispatchWorkItem?
    }

    /// cwd → repo root (nil: not in a repo). Missing: not resolved yet.
    private var roots: [String: String?] = [:]
    private var resolving = Set<String>()
    private var repos: [String: RepoState] = [:]
    private var prs: [String: PRCache] = [:]
    private var visibleRoots = Set<String>()
    /// The folders on screen at the last `track` (a folder resolving later joins `visibleRoots` then).
    private var shownCwds = Set<String>()
    private var lastStates: [UUID: TerminalTab.State] = [:]
    private var observers: [ObjectIdentifier: (owner: Weak, fire: () -> Void)] = [:]
    private final class Weak { weak var o: AnyObject?; init(_ o: AnyObject) { self.o = o } }

    // MARK: Reading

    /// The last known state for a folder, from memory (never blocks). nil: not a repo, or not read yet.
    func state(forCwd cwd: String) -> GitChipState? {
        guard let entry = roots[cwd], let root = entry, let r = repos[root], let head = r.head else { return nil }
        let pr = head.branch.flatMap { prs[Self.key(root, $0)]?.pr }
        return GitChipState(head: head, pr: pr)
    }

    /// The repository a folder is in, from memory.
    func root(forCwd cwd: String) -> String? { roots[cwd] ?? nil }

    func observe(_ owner: AnyObject, _ fire: @escaping () -> Void) {
        observers[ObjectIdentifier(owner)] = (Weak(owner), fire)
    }

    /// Re-reads a folder's repo now and asks for its pull request (G2: after a commit, push or a new pull
    /// request; G3: a fresher state from the PR page). The pull request fetch still keeps `prMinInterval`.
    func refresh(cwd: String) {
        guard let entry = roots[cwd], let root = entry, let r = repos[root] else { return }
        r.coalescer?.poke()
        if let b = r.head?.branch { requestPR(root: root, branch: b) }
    }

    /// G3: the PR page fetched the same pull request itself; the header takes its state without another gh call.
    func adopt(_ pr: PullRequestState?, root: String, branch: String) {
        let k = Self.key(root, branch)
        var c = prs[k] ?? PRCache()
        guard c.pr != pr else { return }
        c.pr = pr
        c.fetchedAt = Date()
        c.nextAllowed = max(c.nextAllowed, Date().addingTimeInterval(Self.prMinInterval))
        prs[k] = c
        notify()
    }

    private func notify() {
        observers = observers.filter { $0.value.owner.o != nil }
        for o in observers.values { o.fire() }
    }

    // MARK: Triggers

    /// The window's tabs after any change (MainWindow.sync): which folders are on screen, and which sessions
    /// just finished a turn (working → anything else). Cheap: dictionary work only; git runs in the background.
    func track(tabs: [TerminalTab], visible: Set<UUID>) {
        var cwds = Set<String>()
        var shownCwds = Set<String>()
        defer { self.shownCwds = shownCwds }
        var ended: [String] = []
        var seen = Set<UUID>()
        for t in tabs {
            seen.insert(t.id)
            cwds.insert(t.cwd)
            if visible.contains(t.id) { shownCwds.insert(t.cwd) }
            let st = t.state
            if lastStates[t.id] == .working, st != .working { ended.append(t.cwd) }
            lastStates[t.id] = st
        }
        if lastStates.count != seen.count { lastStates = lastStates.filter { seen.contains($0.key) } }
        for c in cwds where roots[c] == nil { resolve(c) }
        // Watch the repos of open tabs only.
        let openRoots = Set(cwds.compactMap { roots[$0] ?? nil })
        let closed = repos.filter { !openRoots.contains($0.key) }
        if !closed.isEmpty {
            for (root, r) in closed {
                r.watch?.stop()
                r.treeWatch?.stop()
                r.coalescer?.cancel()
                repos[root] = nil
            }
            // Folders that led there resolve again if a tab opens in them later (which starts a new watch).
            roots = roots.filter { entry in !(entry.value.map { closed[$0] != nil } ?? false) }
        }
        let shown = Set(shownCwds.compactMap { roots[$0] ?? nil })
        let appeared = shown.subtracting(visibleRoots)
        visibleRoots = shown
        for root in appeared { cameIntoView(root) }
        for c in ended { turnEnded(cwd: c) }
        syncTreeWatches()
    }

    /// Heavy build and dependency folders: their churn never changes what the header counts in practice.
    private static let busyDirs: Set<String> = ["node_modules", ".build", "build", "dist", "DerivedData", "target",
                                                ".next", "__pycache__", ".venv", ".gradle", "Pods"]

    /// A working-tree watch for each repo on screen, none for the rest. Events re-read the status through the
    /// repo's 1 s coalescer, so a burst of writes costs one `git status`.
    private func syncTreeWatches() {
        for (root, r) in repos {
            let want = visibleRoots.contains(root)
            if !want, let w = r.treeWatch { w.stop(); r.treeWatch = nil }
            guard want, r.treeWatch == nil else { continue }
            let resolvedRoot = (root as NSString).resolvingSymlinksInPath
            r.treeWatch = FSWatch(directory: URL(fileURLWithPath: root)) { [weak self] changed in
                MainActor.assumeIsolated {
                    guard let self, let r = self.repos[root], self.visibleRoots.contains(root) else { return }
                    if let changed {
                        let hit = changed.contains { p in
                            guard let rel = RepoPath.relative(p, to: resolvedRoot) ?? RepoPath.relative(p, to: root), !rel.isEmpty else { return false }
                            let parts = rel.split(separator: "/").map(String.init)
                            return parts.first != ".git" && !parts.contains { Self.busyDirs.contains($0) }
                        }
                        guard hit else { return }
                    }
                    r.coalescer?.poke()
                }
            }
        }
    }

    private func turnEnded(cwd: String) {
        guard let entry = roots[cwd] else { return }
        guard let root = entry else {
            // Claude may have run `git init` here: look again.
            Git.forgetRepo(cwd)
            roots[cwd] = nil
            resolve(cwd)
            return
        }
        guard let r = repos[root] else { return }
        if visibleRoots.contains(root) {
            r.coalescer?.poke()
            if let b = r.head?.branch { requestPR(root: root, branch: b) }
        } else {
            r.stale = true
            r.prStale = true
        }
    }

    private func cameIntoView(_ root: String) {
        guard let r = repos[root] else { return }
        if r.stale || Date().timeIntervalSince(r.readAt) > Self.showRefreshAge { r.stale = false; r.coalescer?.poke() }
        if r.prStale, let b = r.head?.branch { r.prStale = false; requestPR(root: root, branch: b) }
    }

    #if !MOCHI_LEAN
    func lookForChecks(_ cwd: String) { resolve(cwd) }
    #endif
    private var asksTrust = false
    private func resolve(_ cwd: String) {
        if !asksTrust {
            asksTrust = true
            GitTrust.observe(self) { [weak self] free in
                guard let self else { return }
                for c in free where self.roots[c] != nil || self.resolving.contains(c) { self.roots[c] = nil; self.resolve(c) }
            }
        }
        guard !resolving.contains(cwd) else { return }
        resolving.insert(cwd)
        Git.background({ Git.repo(containing: cwd) }) { [weak self] repo in
            guard let self else { return }
            self.resolving.remove(cwd)
            self.roots[cwd] = .some(repo?.root)
            guard let repo else { return }
            if self.shownCwds.contains(cwd) { self.visibleRoots.insert(repo.root) }
            if self.repos[repo.root] == nil { self.start(repo) } else { self.notify() }
            self.syncTreeWatches()
        }
    }

    private func start(_ repo: Git.Repo) {
        let r = RepoState(repo: repo)
        repos[repo.root] = r
        let root = repo.root
        r.coalescer = Coalescer(interval: 1) { [weak self] done in self?.read(root, done: done) ?? done() }
        let resolvedGit = (repo.gitDir as NSString).resolvingSymlinksInPath
        r.watch = FSWatch(directory: URL(fileURLWithPath: repo.gitDir)) { [weak self] changed in
            MainActor.assumeIsolated { self?.gitDirChanged(root, changed, resolvedGit: resolvedGit, gitDir: repo.gitDir) }
        }
        // First read: whether or not it's on screen yet, so the header can show it as soon as it is.
        r.coalescer?.now()
    }

    /// The git dir files that move the header: the index (staging), HEAD and refs (branch, commits, fetch
    /// and push results), and the reflog (commits in a linked worktree, whose refs live elsewhere).
    static func isHeaderFile(_ rel: String) -> Bool {
        if rel.hasSuffix(".lock") { return false }
        return RepoWatcher.isGitStateFile(rel) || rel.hasPrefix("refs/remotes/") || rel == "logs/HEAD"
    }

    private func gitDirChanged(_ root: String, _ changed: Set<String>?, resolvedGit: String, gitDir: String) {
        guard let r = repos[root] else { return }
        if let changed {
            let hit = changed.contains { p in
                guard let rel = RepoPath.relative(p, to: resolvedGit) ?? RepoPath.relative(p, to: gitDir) else { return false }
                return Self.isHeaderFile(rel)
            }
            guard hit else { return }
        }
        if visibleRoots.contains(root) { r.coalescer?.poke() } else { r.stale = true }
    }

    private func read(_ root: String, done: @escaping @MainActor () -> Void) {
        Git.background({ () -> GitHeadState? in
            let out = Git.run(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"], in: root, timeout: 15)
            return out.ok ? GitHeadState.parse(out.out) : nil
        }) { [weak self] head in
            defer { done() }
            guard let self, let r = self.repos[root], let head else { return }
            r.readAt = Date()
            let old = r.head
            guard head != old else { return }
            r.head = head
            if self.debug { FileHandle.standardError.write(Data("G1 git \(root) \(head)\n".utf8)) }
            self.notify()
            // A new branch or commit: the pull request (or its checks) may be different.
            if let b = head.branch, old?.branch != head.branch || old?.oid != head.oid {
                if self.visibleRoots.contains(root) { self.requestPR(root: root, branch: b) } else { r.prStale = true }
            }
        }
    }

    // MARK: Pull requests

    private static func key(_ root: String, _ branch: String) -> String { root + "\u{0}" + branch }

    private func requestPR(root: String, branch: String) {
        let k = Self.key(root, branch)
        var c = prs[k] ?? PRCache()
        defer { prs[k] = c }
        if c.inFlight { c.again = true; return }
        let wait = c.nextAllowed.timeIntervalSinceNow
        if wait > 0 {
            // One deferred fetch at the end of the wait; more triggers meanwhile fold into it.
            guard c.deferred == nil else { return }
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.prs[k]?.deferred = nil
                    // Its sessions closed meanwhile, or it moved to another branch: nothing to fetch.
                    guard self.repos[root]?.head?.branch == branch else { return }
                    self.requestPR(root: root, branch: branch)
                }
            }
            c.deferred = item
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
            return
        }
        c.inFlight = true
        Git.background({ () -> GitHub.Result in
            // Repos without a remote can't have a pull request: skip gh entirely.
            let remotes = Git.run(["remote"], in: root, timeout: 5)
            guard remotes.ok, !remotes.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .noPullRequest }
            return GitHub.pullRequest(root: root)
        }) { [weak self] result in
            guard let self, var c = self.prs[k] else { return }
            c.inFlight = false
            let now = Date()
            let before = c.pr
            switch result {
            case .pr(let pr):
                c.pr = pr; c.failures = 0; c.fetchedAt = now
                c.nextAllowed = now.addingTimeInterval(Self.prMinInterval)
            case .noPullRequest:
                c.pr = nil; c.failures = 0; c.fetchedAt = now
                c.nextAllowed = now.addingTimeInterval(Self.prMinInterval)
            case .failed, .missing:
                // Keep what we last knew; try again later, less and less often.
                c.failures += 1
                let backoff = min(Self.prMaxBackoff, Self.prBackoff * pow(2, Double(min(c.failures, 8) - 1)))
                c.nextAllowed = now.addingTimeInterval(result == .missing ? Self.prMaxBackoff : backoff)
            }
            let again = c.again
            c.again = false
            self.prs[k] = c
            if self.debug { FileHandle.standardError.write(Data("G1 pr \(branch) \(result) next=\(Int(c.nextAllowed.timeIntervalSinceNow))s\n".utf8)) }
            if before != c.pr { self.notify() }
            // G2/G3: a check finishing or a review arriving on a pull request Mochi is watching notifies.
            if case .pr(let pr) = result { PRWatch.shared.saw(pr, root: root, branch: branch) }
            if again { self.requestPR(root: root, branch: branch) }
        }
    }
}

extension GitHub.Result: Equatable {
    static func == (a: GitHub.Result, b: GitHub.Result) -> Bool {
        switch (a, b) {
        case (.pr(let x), .pr(let y)): return x == y
        case (.noPullRequest, .noPullRequest), (.failed, .failed), (.missing, .missing): return true
        default: return false
        }
    }
}

// MARK: - The header chips

/// The git part of a header: a branch chip (branch, ↑ahead ↓behind, uncommitted count; click opens the Diff
/// page) and, when the branch has one, a pull request chip (number, draft/merged/closed, checks dot, review
/// requested; click opens it in the browser) and, while there is something to ship, the Ship chip (G2: commit,
/// push and open a pull request, GitShip.swift). One group, 4 pt apart. All are MChip's pill (22 pt, the
/// neutral fill, `MChip.drawPill`), with hover only because all are clickable; `targetHeight` gives them the
/// row's hit height (28 in the title bar, 24 in a pane header), as the account chip beside them. No content
/// for folders that aren't repos or haven't been read yet; the headers keep their other
/// parts trailing-anchored, so this filling in moves nothing else.
@MainActor
final class GitChips: NSView {
    var onOpenDiff: (() -> Void)?
    /// What it shows changed (content or none, width). The owner shows or hides it (`hasContent`) and
    /// relayouts; pane headers lay their accessories out by hand.
    var onResize: (() -> Void)?
    private(set) var shown: GitChipState?
    private var cwd: String?
    private lazy var branch = GitBranchChip { [weak self] in self?.onOpenDiff?() }
    private lazy var pull = GitPullChip { [weak self] in
        if let u = self?.shown?.pr?.url { SafeOpen.web(u) }
    }
    /// G2: the Ship chip's click, with the folder this header shows. Set once by MainWindow for every header
    /// (the title bar's and each split pane's).
    static var onShip: ((String) -> Void)?
    private lazy var ship = GitShipChip { [weak self] in
        if let cwd = self?.cwd { GitChips.onShip?(cwd) }
    }
    /// The chips' hit height (the pill stays 22 pt): the header row's control height.
    var targetHeight: CGFloat = DT.Size.chip {
        didSet {
            guard targetHeight != oldValue else { return }
            for c in [branch, pull, ship] as [GitChipBase] { c.targetHeight = targetHeight }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    init() {
        super.init(frame: .zero)
        addSubview(branch)
        addSubview(pull)
        addSubview(ship)
        clipsToBounds = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow - 3, for: .horizontal)
        GitStatusCenter.shared.observe(self) { [weak self] in self?.refresh(animated: true) }
        // A text-size change resizes the chips: measure again.
        NotificationCenter.default.addObserver(forName: .mochiSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidateIntrinsicContentSize(); self?.onResize?() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    var hasContent: Bool { shown != nil }
    /// The Ship chip is showing (debug socket).
    var showsShip: Bool { shown != nil && !ship.isHidden }
    var shownCwd: String? { cwd }

    /// Shows the folder's git state. A different folder (a session switch) swaps at once from the cache;
    /// the same folder updating crossfades.
    func show(cwd: String?) {
        let switching = cwd != self.cwd
        self.cwd = cwd
        refresh(animated: !switching)
    }

    private func refresh(animated: Bool) {
        let next = cwd.flatMap { GitStatusCenter.shared.state(forCwd: $0) }
        guard next != shown else { return }
        let appearing = shown == nil && next != nil
        if animated, !appearing, next != nil { MMotion.crossfade(self) }
        shown = next
        if let next {
            branch.state = next.head
            pull.pr = next.pr
            pull.isHidden = next.pr == nil
            ship.isHidden = !GitShip.offersShip(next)
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
        onResize?()
        if animated, appearing, !isHidden { MMotion.appear(self) }
    }

    /// Measured once per change of what's shown (refresh), not on every header layout pass.
    private var cachedSize: NSSize?
    override func invalidateIntrinsicContentSize() { cachedSize = nil; super.invalidateIntrinsicContentSize() }

    override var intrinsicContentSize: NSSize {
        if let cachedSize { return cachedSize }
        let size = measuredSize
        cachedSize = size
        return size
    }

    private var measuredSize: NSSize {
        guard shown != nil else { return NSSize(width: 0, height: targetHeight) }
        var w = branch.intrinsicContentSize.width
        if !pull.isHidden { w += DT.Space.s4 + pull.intrinsicContentSize.width }
        if !ship.isHidden { w += DT.Space.s4 + ship.intrinsicContentSize.width }
        return NSSize(width: w, height: targetHeight)
    }

    override func layout() {
        super.layout()
        let h = targetHeight, y = ((bounds.height - h) / 2).rounded()
        let gap = DT.Space.s4
        let bw = branch.intrinsicContentSize.width
        var pw = pull.isHidden ? 0 : pull.intrinsicContentSize.width
        var sw = ship.isHidden ? 0 : ship.intrinsicContentSize.width
        // Squeezed: the branch name gives way first, down to a chip's height (its icon); then the Ship
        // chip goes, then the pull request chip. Nothing is ever laid out past the bounds (they used to
        // spill over the header's neighbours when squeezed to zero width).
        let minBranch = min(bw, DT.Size.chip * 2)
        func others() -> CGFloat { (pw > 0 ? pw + gap : 0) + (sw > 0 ? sw + gap : 0) }
        if bounds.width - others() < minBranch { sw = 0 }
        if bounds.width - others() < minBranch { pw = 0 }
        let avail = max(0, bounds.width - others())
        branch.frame = NSRect(x: 0, y: y, width: min(bw, avail), height: h)
        pull.frame = NSRect(x: branch.frame.maxX + gap, y: y, width: pw, height: h)
        let sx = (pw > 0 ? pull.frame.maxX : branch.frame.maxX) + gap
        // A dropped chip gets a zero-width frame: nothing drawn, nothing to click.
        ship.frame = NSRect(x: sx, y: y, width: sw, height: h)
    }
}

/// Shared drawing for the git chips: MChip's pill (`MChip.drawPill`, neutral tone), padding, gap and type,
/// so a git chip and the account chip beside it are one style.
@MainActor
class GitChipBase: MInteractiveView {
    /// Icon ↔ label inside a chip: 4 + 2 optical, as MChip.
    static let gap = MChip.leadGap
    var font: NSFont { MChip.font }
    var digits: NSFont { MChip.digits }
    /// The view's height: the 22 pt pill, or the header row's hit height around it (MChip.targetHeight).
    var targetHeight: CGFloat = DT.Size.chip {
        didSet { if targetHeight != oldValue { invalidateIntrinsicContentSize(); needsLayout = true; needsDisplay = true } }
    }
    /// The pill inside the target.
    var pill: NSRect { MChip.pillRect(in: bounds) }

    init(action: @escaping () -> Void) {
        super.init(frame: .zero)
        onClick = action
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var washRadius: CGFloat { DT.Radius.pill(DT.Size.chip) }
    override func stateWash() -> DT.Wash? { looksPressed ? .pressed : isHovered ? .hover : nil }
    override func layout() { super.layout(); keepWash(in: pill) }
    override func didAddSubview(_ subview: NSView) { super.didAddSubview(subview); keepWash(in: pill) }
    func drawFocus() { if showsFocus { MDraw.focusRing(pill, radius: DT.Radius.pill(pill.height)) } }

    /// Symbol widths are measured once per symbol and text size: building the symbol image on every size
    /// query cost a few ms on the session-switch turn (V5 A/B, 2026-10-21).
    private static var symbolWidths: [String: CGFloat] = [:]
    func symbolWidth(_ s: String) -> CGFloat {
        let key = "\(s)|\(DT.font(.footnote).pointSize)"
        if let w = Self.symbolWidths[key] { return w }
        let w = MDraw.symbolSize(s, config: DT.Icon.inline).width
        Self.symbolWidths[key] = w
        return w
    }

    func drawPill() { MChip.drawPill(pill, wash: washIsLayer ? nil : stateWash()) }

    func drawSymbol(_ s: String, at x: CGFloat, color: NSColor = DT.muted) -> CGFloat {
        let w = symbolWidth(s)
        MDraw.symbol(s, config: DT.Icon.inline, color: ink(color), in: NSRect(x: x, y: 0, width: w, height: bounds.height))
        return x + w
    }

    func drawText(_ t: String, at x: CGFloat, font: NSFont, color: NSColor, maxWidth: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        let w = min(MDraw.size(t, font).width, maxWidth, max(0, bounds.width - DT.Space.s8 - x))
        MDraw.text(t, in: NSRect(x: x, y: 0, width: w, height: bounds.height), font: font, color: ink(color), middle: true)
        return x + w
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

@MainActor
final class GitBranchChip: GitChipBase {
    /// Long branch names are cut in the middle past this (prefix and ticket number both stay readable).
    static let maxBranch = DT.Space.s32 * 5
    static let branchSymbol = "arrow.triangle.branch"
    /// The Diff page's own icon: these are the changes it lists.
    static let changesSymbol = "plus.forwardslash.minus"

    var state = GitHeadState() {
        didSet {
            guard state != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
            accessibilityText = Self.describe(state)
        }
    }

    override init(action: @escaping () -> Void) {
        super.init(action: action)
        accessibilityText = Self.describe(state)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var parts: [String] {
        var p: [String] = []
        if state.ahead > 0 { p.append("↑\(state.ahead)") }
        if state.behind > 0 { p.append("↓\(state.behind)") }
        return p
    }

    override var intrinsicContentSize: NSSize {
        var w = DT.Space.s8 + symbolWidth(Self.branchSymbol) + Self.gap
        w += min(MDraw.size(state.displayBranch, font).width, Self.maxBranch)
        for p in parts { w += Self.gap + MDraw.size(p, digits).width }
        if state.changes > 0 { w += Self.gap + symbolWidth(Self.changesSymbol) + DT.Space.s4 + MDraw.size("\(state.changes)", digits).width }
        return NSSize(width: ceil(w + DT.Space.s8), height: max(targetHeight, DT.Size.chip))
    }

    override func draw(_ dirtyRect: NSRect) {
        drawPill()
        var x = drawSymbol(Self.branchSymbol, at: DT.Space.s8) + Self.gap
        // Trailing counts keep their room; the name truncates.
        var tail: CGFloat = 0
        for p in parts { tail += Self.gap + MDraw.size(p, digits).width }
        if state.changes > 0 { tail += Self.gap + symbolWidth(Self.changesSymbol) + DT.Space.s4 + MDraw.size("\(state.changes)", digits).width }
        let room = bounds.width - DT.Space.s8 - tail - x
        x = drawText(state.displayBranch, at: x, font: font, color: state.branch == nil ? DT.muted : DT.text, maxWidth: min(Self.maxBranch, room))
        for p in parts { x = drawText(p, at: x + Self.gap, font: digits, color: DT.muted) }
        if state.changes > 0 {
            x = drawSymbol(Self.changesSymbol, at: x + Self.gap) + DT.Space.s4
            x = drawText("\(state.changes)", at: x, font: digits, color: DT.muted)
        }
        drawFocus()
    }

    static func describe(_ s: GitHeadState) -> String {
        var t = s.branch.map { "Branch \($0)" } ?? "Detached at \(s.shortOid ?? "HEAD")"
        if s.ahead > 0 || s.behind > 0 { t += ", \(s.ahead) ahead, \(s.behind) behind" + (s.upstream.map { " \($0)" } ?? "") }
        t += s.changes == 0 ? ", no changes" : s.changes == 1 ? ", 1 uncommitted change" : ", \(s.changes) uncommitted changes"
        return t + ". Open the Diff page"
    }

    override func toolTipIfNeeded() { toolTip = accessibilityText }
}

@MainActor
final class GitPullChip: GitChipBase {
    /// Waiting on a reviewer (not "eye": that is the Preview page's icon in the same row).
    static let reviewSymbol = "person.badge.clock"

    var pr: PullRequestState? {
        didSet {
            guard pr != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
            accessibilityText = pr.map(Self.describe)
        }
    }

    private var symbol: String { pr?.state == .merged ? "arrow.triangle.merge" : "tray.and.arrow.down" }
    private var number: String { pr.map { "#\($0.number)" } ?? "" }
    private var word: String? {
        switch pr?.state {
        case .draft: return "Draft"
        case .merged: return "Merged"
        case .closed: return "Closed"
        default: return nil
        }
    }
    private var checks: MStatus? {
        guard let pr, pr.state == .open || pr.state == .draft else { return nil }
        switch pr.checks {
        case .none: return nil
        case .pending: return .working
        case .passing: return .done
        case .failing: return .color(DT.danger)
        }
    }
    private var showsReview: Bool { (pr?.reviewRequested ?? false) && (pr?.state == .open || pr?.state == .draft) }

    override var intrinsicContentSize: NSSize {
        guard pr != nil else { return NSSize(width: 0, height: max(targetHeight, DT.Size.chip)) }
        var w = DT.Space.s8 + symbolWidth(symbol) + Self.gap + MDraw.size(number, digits).width
        if let word { w += Self.gap + MDraw.size(word, font).width }
        if checks != nil { w += Self.gap + DT.Size.statusDot }
        if showsReview { w += Self.gap + symbolWidth(Self.reviewSymbol) }
        return NSSize(width: ceil(w + DT.Space.s8), height: max(targetHeight, DT.Size.chip))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard pr != nil else { return }
        drawPill()
        var x = drawSymbol(symbol, at: DT.Space.s8) + Self.gap
        x = drawText(number, at: x, font: digits, color: DT.text)
        if let word { x = drawText(word, at: x + Self.gap, font: font, color: DT.muted) }
        if let checks {
            x += Self.gap
            let slot = DT.Size.leadingSlot
            MStatusDot.draw(checks, in: NSRect(x: x - (slot - DT.Size.statusDot) / 2, y: (bounds.height - slot) / 2, width: slot, height: slot))
            x += DT.Size.statusDot
        }
        if showsReview { _ = drawSymbol(Self.reviewSymbol, at: x + Self.gap) }
        drawFocus()
    }

    static func describe(_ p: PullRequestState) -> String {
        var t = "Pull request #\(p.number)"
        switch p.state {
        case .open: t += ", open"
        case .draft: t += ", draft"
        case .merged: t += ", merged"
        case .closed: t += ", closed"
        }
        switch p.checks {
        case .none: break
        case .pending: t += ", checks running"
        case .passing: t += ", checks passing"
        case .failing: t += ", checks failing"
        }
        if p.changesRequested { t += ", changes requested" } else if p.approved { t += ", approved" } else if p.reviewRequested { t += ", review requested" }
        return t + ". Open in the browser"
    }

    override func toolTipIfNeeded() { toolTip = accessibilityText }
}

/// G2: the Ship chip, shown while the branch has something to ship (changes, unpushed commits, or a branch
/// never pushed). A paper plane in a pill; the click opens the Ship sheet for this header's session.
@MainActor
final class GitShipChip: GitChipBase {
    static let symbol = "paperplane"

    override init(action: @escaping () -> Void) {
        super.init(action: action)
        accessibilityText = "Ship: commit, push and open a pull request"
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(DT.Space.s8 * 2 + symbolWidth(Self.symbol)), height: max(targetHeight, DT.Size.chip))
    }

    override func draw(_ dirtyRect: NSRect) {
        drawPill()
        _ = drawSymbol(Self.symbol, at: ((bounds.width - symbolWidth(Self.symbol)) / 2).rounded())
        drawFocus()
    }

    override func toolTipIfNeeded() { toolTip = accessibilityText }
}
