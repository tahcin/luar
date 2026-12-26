import AppKit

// G3 (spec 9c): the Pull request page in the side panel, and PRWatch, which watches a pull request's checks
// for it and for the Ship sheet (G2).
//
// The page shows the selected session's branch's pull request through gh: title, state, review and
// mergeability; its checks (`gh pr checks`), with a failed check's log on demand (`gh run view --log-failed`);
// and the review threads in place (`gh api graphql`), each opening its file at the line in the Preview page.
// **Fix CI** and **Address comments** paste a prompt into the session's Claude input without pressing Return;
// the user sends it. **Merge** always asks first, offering the methods the repository allows; never
// automatic, never --admin, never --delete-branch, and pinned to the head commit the user saw.
//
// Watching (PRWatch): gh runs only while a pull request is open and something shows it. Fast while this page
// is on screen or the Ship sheet watches (10 s while checks run, backing off to a minute, then to five once
// they settle); slow while the page is the panel's page but the panel is closed (a minute, backing off, and
// not at all once checks settle); nothing for a merged or closed pull request, a branch without one, or when
// gh is missing or signed out. G1's header fetches (file events, turn ends) feed the same notifier, so a
// check finishing or a review arriving on a watched pull request notifies (Attention.postGit).

// MARK: - Model

/// One check from `gh pr checks --json`.
struct PRCheck: Equatable {
    static let fields = "name,state,bucket,link,workflow,description,startedAt,completedAt"

    var name: String
    var workflow: String
    /// pass, fail, pending, skipping or cancel.
    var bucket: String
    var state: String
    var link: URL?
    var description: String
    var startedAt: Date?
    var completedAt: Date?

    var id: String { workflow + "\u{0}" + name }
    var failed: Bool { bucket == "fail" }
    var pending: Bool { bucket == "pending" }

    var status: MStatus {
        switch bucket {
        case "pass": return .done
        case "fail": return .color(DT.danger)
        case "pending": return .working
        default: return .idle
        }
    }

    /// The row's detail: what happened and, once done, how long it took. Never a ticking timer.
    var label: String {
        switch bucket {
        case "pass": return duration.map { "Passed in \($0)" } ?? "Passed"
        case "fail": return duration.map { "Failed after \($0)" } ?? "Failed"
        case "pending": return startedAt == nil ? "Queued" : "Running"
        case "skipping": return "Skipped"
        case "cancel": return "Cancelled"
        default: return state.capitalized
        }
    }

    private var duration: String? {
        guard let s = startedAt, let e = completedAt, e > s else { return nil }
        let t = Int(e.timeIntervalSince(s))
        return t < 60 ? "\(t)s" : t < 3600 ? "\(t / 60)m \(t % 60)s" : "\(t / 3600)h \(t / 60 % 60)m"
    }

    /// GitHub Actions run and job ids from the details link (…/actions/runs/<run>/job/<job>), for the log.
    var runAndJob: (run: String, job: String?)? {
        guard let parts = link?.pathComponents, let i = parts.firstIndex(of: "runs"), i + 1 < parts.count else { return nil }
        let run = parts[i + 1]
        guard Int(run) != nil else { return nil }
        let job = parts.firstIndex(of: "job").flatMap { $0 + 1 < parts.count ? parts[$0 + 1] : nil }
        return (run, job)
    }

    static func parse(_ data: Data) -> [PRCheck]? {
        guard let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        let iso = ISO8601DateFormatter()
        func date(_ v: Any?) -> Date? {
            guard let s = v as? String, !s.hasPrefix("0001") else { return nil }
            return iso.date(from: s)
        }
        return arr.map { o in
            var link: URL?
            if let s = o["link"] as? String, let u = URL(string: s), u.scheme == "https" { link = u }
            return PRCheck(name: o["name"] as? String ?? "", workflow: o["workflow"] as? String ?? "",
                           bucket: (o["bucket"] as? String ?? "").lowercased(), state: o["state"] as? String ?? "",
                           link: link, description: o["description"] as? String ?? "",
                           startedAt: date(o["startedAt"]), completedAt: date(o["completedAt"]))
        }
        // Failures first, then running, then the rest; by name within each.
        .sorted { a, b in
            let ra = a.failed ? 0 : a.pending ? 1 : 2, rb = b.failed ? 0 : b.pending ? 1 : 2
            return ra != rb ? ra < rb : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    static func summary(_ checks: [PRCheck]) -> (passed: Int, failed: Int, pending: Int) {
        (checks.filter { $0.bucket == "pass" }.count, checks.filter(\.failed).count, checks.filter(\.pending).count)
    }

    /// A failed log as Claude and the page show it: the job/step columns, timestamps and colour codes gone,
    /// the last `maxLines` lines (where the error usually is).
    static func cleanLog(_ raw: String, maxLines: Int = 80, maxChars: Int = 8_000) -> String {
        let ansi = try? NSRegularExpression(pattern: "\u{1B}\\[[0-9;]*[A-Za-z]")
        let stamp = try? NSRegularExpression(pattern: "^\\d{4}-\\d\\d-\\d\\dT[0-9:.]+Z ?")
        var lines: [String] = []
        for var l in raw.components(separatedBy: "\n") {
            let cols = l.components(separatedBy: "\t")
            if cols.count >= 3 { l = cols.dropFirst(2).joined(separator: "\t") }
            let ns = l as NSString
            if let ansi { l = ansi.stringByReplacingMatches(in: l, range: NSRange(location: 0, length: ns.length), withTemplate: "") }
            if let stamp { l = stamp.stringByReplacingMatches(in: l, range: NSRange(location: 0, length: (l as NSString).length), withTemplate: "") }
            lines.append(l)
        }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        var out = lines.suffix(maxLines).joined(separator: "\n")
        if out.count > maxChars { out = "…" + String(out.suffix(maxChars)) }
        return out
    }
}

/// `gh pr view --json` with what the page shows (a superset of G1's PullRequestState).
struct PRDetail: Equatable {
    static let fields = "number,title,state,isDraft,url,headRefName,headRefOid,baseRefName,mergeable,mergeStateStatus,"
        + "reviewDecision,reviewRequests,statusCheckRollup,reviews,author,body,createdAt,latestReviews"

    var pr: PullRequestState
    var title: String
    var headRef: String
    var headOid: String
    var baseRef: String
    var author: String
    /// MERGEABLE, CONFLICTING or UNKNOWN.
    var mergeable: String
    /// CLEAN, BLOCKED, BEHIND, DIRTY, UNSTABLE, HAS_HOOKS, DRAFT or UNKNOWN.
    var mergeState: String
    var reviews: Int
    /// What it says, when it was opened, and who was asked or has answered (the new look's page).
    var body = ""
    var createdAt: Date?
    var reviewers: [Reviewer] = []
    struct Reviewer: Equatable {
        enum Said { case asked, approved, wantsChanges, commented }
        var name: String
        var said: Said
    }
    var number: Int { pr.number }
    var url: URL? { pr.url }
    var isOpen: Bool { pr.state == .open || pr.state == .draft }

    static func parse(_ data: Data) -> PRDetail? {
        guard let pr = PullRequestState.parse(data),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        // Someone asked again after answering counts as asked.
        let asked = (o["reviewRequests"] as? [[String: Any]] ?? []).compactMap { ($0["login"] ?? $0["name"] ?? $0["slug"]) as? String }
        var reviewers = asked.map { Reviewer(name: $0, said: .asked) }
        for v in o["latestReviews"] as? [[String: Any]] ?? [] {
            guard let name = (v["author"] as? [String: Any])?["login"] as? String, !asked.contains(name) else { continue }
            switch v["state"] as? String {
            case "APPROVED": reviewers.append(Reviewer(name: name, said: .approved))
            case "CHANGES_REQUESTED": reviewers.append(Reviewer(name: name, said: .wantsChanges))
            case "COMMENTED": reviewers.append(Reviewer(name: name, said: .commented))
            default: break
            }
        }
        return PRDetail(pr: pr, title: o["title"] as? String ?? "", headRef: o["headRefName"] as? String ?? "",
                        headOid: o["headRefOid"] as? String ?? "", baseRef: o["baseRefName"] as? String ?? "",
                        author: (o["author"] as? [String: Any])?["login"] as? String ?? "",
                        mergeable: (o["mergeable"] as? String ?? "UNKNOWN").uppercased(),
                        mergeState: (o["mergeStateStatus"] as? String ?? "UNKNOWN").uppercased(),
                        reviews: (o["reviews"] as? [Any])?.count ?? 0, body: o["body"] as? String ?? "",
                        createdAt: (o["createdAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }, reviewers: reviewers)
    }

    /// One line on whether it can merge.
    var mergeText: String {
        switch pr.state {
        case .merged: return "Merged"
        case .closed: return "Closed without merging"
        case .draft: return "Draft: mark it ready for review on GitHub to merge"
        case .open: break
        }
        if mergeable == "CONFLICTING" || mergeState == "DIRTY" { return "Has conflicts with \(baseRef)" }
        switch mergeState {
        case "CLEAN", "HAS_HOOKS": return "Ready to merge"
        case "UNSTABLE": return "Can merge, but some checks are failing"
        case "BLOCKED": return "Blocked until required reviews or checks pass"
        case "BEHIND": return "Behind \(baseRef): update the branch first"
        default: return "GitHub is still working out mergeability"
        }
    }

    var canMerge: Bool { pr.state == .open && mergeable != "CONFLICTING" && mergeState != "DIRTY" }
}

struct PRComment: Equatable {
    var author: String
    var body: String
}

/// A review thread on a line, or a review's own summary (no path).
struct PRThread: Equatable {
    var path: String?
    var line: Int?
    var resolved = false
    var outdated = false
    var comments: [PRComment]
    /// For a review summary: APPROVED, CHANGES_REQUESTED, COMMENTED.
    var reviewState: String?

    var place: String { path.map { p in line.map { "\(p):\($0)" } ?? p } ?? "Review" }

    static let query = """
    query($owner: String!, $name: String!, $number: Int!) { repository(owner: $owner, name: $name) { pullRequest(number: $number) {
      reviewThreads(first: 60) { nodes { isResolved isOutdated path line originalLine
        comments(first: 30) { nodes { author { login } body } } } }
      reviews(last: 30) { nodes { author { login } state body } } } } }
    """

    static func parse(_ data: Data) -> [PRThread]? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pr = ((o["data"] as? [String: Any])?["repository"] as? [String: Any])?["pullRequest"] as? [String: Any] else { return nil }
        func comments(_ v: Any?) -> [PRComment] {
            ((v as? [String: Any])?["nodes"] as? [[String: Any]] ?? []).map {
                PRComment(author: ($0["author"] as? [String: Any])?["login"] as? String ?? "someone", body: $0["body"] as? String ?? "")
            }
        }
        var out: [PRThread] = []
        for t in (pr["reviewThreads"] as? [String: Any])?["nodes"] as? [[String: Any]] ?? [] {
            let line = (t["line"] as? Int) ?? (t["originalLine"] as? Int)
            out.append(PRThread(path: t["path"] as? String, line: line, resolved: t["isResolved"] as? Bool ?? false,
                                outdated: t["isOutdated"] as? Bool ?? false, comments: comments(t["comments"])))
        }
        for r in (pr["reviews"] as? [String: Any])?["nodes"] as? [[String: Any]] ?? [] {
            let body = (r["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            out.append(PRThread(path: nil, line: nil, comments: [PRComment(author: (r["author"] as? [String: Any])?["login"] as? String ?? "someone", body: body)],
                                reviewState: r["state"] as? String))
        }
        return out
    }

    /// owner and name from https://github.com/<owner>/<name>/pull/<n>.
    static func repo(of url: URL?) -> (owner: String, name: String)? {
        guard let p = url?.pathComponents, p.count >= 3 else { return nil }
        return (p[1], p[2])
    }
}

/// The prompts Fix CI and Address comments put in the session's input (never sent by Mochi).
enum PRPrompts {
    static func fixCI(number: Int, failing: [(check: PRCheck, log: String?)]) -> String {
        var p = "The CI checks on pull request #\(number) are failing: " + failing.map { $0.check.name }.joined(separator: ", ") + "."
        for f in failing {
            if let log = f.log, !log.isEmpty {
                p += "\n\nFailed log of \(f.check.name) (last lines):\n```\n\(log)\n```"
            } else if let link = f.check.link {
                p += "\n\n\(f.check.name): no log available here; details at \(link.absoluteString)"
            }
        }
        return p + "\n\nFind the cause, fix it, and tell me what you changed. Don't commit or push; I'll review first."
    }

    static func address(number: Int, threads: [PRThread]) -> String {
        var p = "Please address these review comments on pull request #\(number):\n"
        for (i, t) in threads.enumerated() {
            guard let first = t.comments.first else { continue }
            p += "\n\(i + 1). \(t.place) (\(first.author)): \(first.body.trimmingCharacters(in: .whitespacesAndNewlines))"
            for reply in t.comments.dropFirst() { p += "\n   Reply from \(reply.author): \(reply.body.trimmingCharacters(in: .whitespacesAndNewlines))" }
        }
        return p + "\n\nMake the changes and tell me how you addressed each one. Don't commit, push or reply on GitHub; I'll review first."
    }
}

// MARK: - Asking GitHub

/// What both looks' pages ask gh for. Never on the main thread.
enum PRWork {
    static func threads(_ d: PRDetail, root: String) -> [PRThread]? {
        guard let repo = PRThread.repo(of: d.url) else { return nil }
        let out = GitHub.run(["api", "graphql", "-f", "query=\(PRThread.query)", "-F", "owner=\(repo.owner)", "-F", "name=\(repo.name)",
                              "-F", "number=\(d.number)"], in: root, timeout: 30)
        return out.ok ? PRThread.parse(out.out) : nil
    }

    /// A failed check's log, cleaned; nil when there is none to be had.
    static func log(_ c: PRCheck, root: String) -> String? {
        guard let ids = c.runAndJob else { return nil }
        let out = GitHub.run(["run", "view", ids.run, "--log-failed"] + (ids.job.map { ["--job", $0] } ?? []), in: root, timeout: 60)
        return out.ok && !out.out.isEmpty ? PRCheck.cleanLog(out.text) : nil
    }

    struct Method: Equatable { let title: String, flag: String, key: String }
    /// The ways the repository allows, its own favourite last (Return picks it in today's dialog).
    static func methods(root: String) -> [Method] {
        let out = GitHub.run(["repo", "view", "--json", "mergeCommitAllowed,squashMergeAllowed,rebaseMergeAllowed,viewerDefaultMergeMethod"], in: root)
        let repo = out.ok ? (try? JSONSerialization.jsonObject(with: out.out)) as? [String: Any] : nil
        var m: [Method] = []
        if repo?["mergeCommitAllowed"] as? Bool ?? true { m.append(Method(title: "Create merge commit", flag: "--merge", key: "MERGE")) }
        if repo?["squashMergeAllowed"] as? Bool ?? true { m.append(Method(title: "Squash and merge", flag: "--squash", key: "SQUASH")) }
        if repo?["rebaseMergeAllowed"] as? Bool ?? true { m.append(Method(title: "Rebase and merge", flag: "--rebase", key: "REBASE")) }
        let preferred = (repo?["viewerDefaultMergeMethod"] as? String ?? "").uppercased()
        if let i = m.firstIndex(where: { $0.key == preferred }) { m.append(m.remove(at: i)) }
        return m
    }

    /// Pinned to the head commit the person saw; never --admin, never --delete-branch.
    static func merge(_ d: PRDetail, flag: String, root: String) -> Git.Output {
        GitHub.run(["pr", "merge", "\(d.number)", flag] + (d.headOid.isEmpty ? [] : ["--match-head-commit", d.headOid]), in: root, timeout: 120)
    }

    static func draft(root: String, base: String?, account: Account?, task: ShipTask) -> ShipClaude.Draft {
        let range = base.map { ["\($0)..HEAD"] } ?? ["-20"]
        let log = Git.run(["log", "--no-color", "--format=%h %s%n%b"] + range, in: root, timeout: 15).text
        let input = draftInput(root: root, base: base, log: log)
        return ShipClaude.draft(prompt: ShipDraft.prPrompt(base: base), input: input, root: root, account: account, task: task)
    }

    /// What Claude reads to write the description: the commits' words and the branch's changes, without what may be secret.
    static func draftInput(root: String, base: String?, log: String) -> String {
        let from = base.flatMap { b in Git.run(["merge-base", b, "HEAD"], in: root, timeout: 10).text.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty } ?? "HEAD~1"
        let d = DraftDiff.make(root: root, args: [from, "HEAD"], base: from)
        return d.words.clean("Commits:\n" + log + "\nDiff stat:\n" + d.stat + "\n" + ShipDraft.cut(d.diff))
    }

    /// `ship`: where the branch was pushed. Through a fork GitHub has to be told whose branch it is.
    static func create(root: String, ship: ShipFacts, branch: String, base: String?, title: String, body: String, draft: Bool, task: ShipTask) -> Git.Output {
        var head = branch
        if let r = ship.remote, r != ship.home {
            let url = Git.run(["remote", "get-url", "--push", r], in: root, timeout: 5).text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let o = owner(ofRemote: url) { head = o + ":" + branch }
        }
        var args = ["pr", "create", "--head", head, "--title", title, "--body-file", "-"]
        if let base { args += ["--base", base] }
        if draft { args.append("--draft") }
        return GitHub.run(args, in: root, input: Data(body.utf8), timeout: 60, task: task)
    }
    /// "me" of https://github.com/me/thing.git and of git@github.com:me/thing.git.
    static func owner(ofRemote url: String) -> String? {
        guard GitHub.host(ofRemote: url) != nil else { return nil }
        let path = url.contains("://") ? URL(string: url)?.path ?? "" : url.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        let p = path.split(separator: "/")
        return p.count >= 2 ? String(p[p.count - 2]) : nil
    }
    /// The address gh prints for a new pull request.
    static func made(_ out: Git.Output) -> URL? { out.text.split(separator: "\n").map(String.init).last { $0.hasPrefix("https://") }.flatMap(URL.init(string:)) }
}

// MARK: - Watching

@MainActor
final class PRWatch {
    static let shared = PRWatch()

    struct Key: Hashable {
        var root: String
        var branch: String
    }

    enum Status: Equatable { case loading, ok, noPullRequest, ghMissing, signedOut, noRemote, notGitHub, failed(String) }

    struct Snapshot: Equatable {
        var status: Status = .loading
        var detail: PRDetail?
        var checks: [PRCheck] = []
        /// gh answered about checks (an empty list then means none are reported).
        var checksLoaded = false
        var fetchedAt: Date?
        /// It wasn't GitHub's answer that is missing but the time: a busy Mac, or a slow line. While it is `.loading`: asked once more.
        var tooSlow = false
        /// The person stopped it: it isn't asked again by itself.
        var stopped = false

        var hasPending: Bool { checks.contains(where: \.pending) || detail?.pr.checks == .pending }
    }

    /// Backoff steps (seconds). Fast: while the page or the Ship sheet shows the pull request.
    static let fastPending: (base: TimeInterval, max: TimeInterval) = (10, 60)
    static let fastSettled: (base: TimeInterval, max: TimeInterval) = (60, 300)
    static let slowPending: (base: TimeInterval, max: TimeInterval) = (60, 600)
    static let failureBase: TimeInterval = 30
    static let failureMax: TimeInterval = 600
    static let growth = 1.5
    /// How long gh may take: the first time, and when it is asked again right away because that wasn't enough. Right after a
    /// start, with sessions coming back, gh alone can need the 20 seconds it had.
    static let patience: (first: TimeInterval, again: TimeInterval) = (30, 60)
    /// What is asked; a check answers by itself.
    nonisolated(unsafe) static var ask: @Sendable (Key, TimeInterval, ShipTask) -> Snapshot = { read($0, patience: $1, task: $2) }
    private var asking: [Key: ShipTask] = [:]
    #if DEBUG
    func keyForChecks(root: String) -> Key? { inFlight.first { $0.root.hasSuffix((root as NSString).lastPathComponent) } }
    #endif
    func isAsking(_ key: Key) -> Bool { inFlight.contains(key) }
    /// "Stop": what runs is ended, and the page says so until somebody looks again.
    func stop(_ key: Key) { again.remove(key); asking[key]?.cancel() }
    private var hurried = Set<Key>()

    private final class Sub {
        weak var owner: AnyObject?
        var fast: Bool
        let fire: (Snapshot) -> Void
        init(owner: AnyObject, fast: Bool, fire: @escaping (Snapshot) -> Void) { self.owner = owner; self.fast = fast; self.fire = fire }
    }

    private var subs: [Key: [ObjectIdentifier: Sub]] = [:]
    private var snaps: [Key: Snapshot] = [:]
    private var timers: [Key: DispatchWorkItem] = [:]
    private var nextAt: [Key: Date] = [:]
    private var intervals: [Key: TimeInterval] = [:]
    private var failures: [Key: Int] = [:]
    private var inFlight = Set<Key>()
    private var again = Set<Key>()
    private(set) var fetchCount = 0

    func snapshot(_ key: Key) -> Snapshot? { snaps[key] }

    // MARK: Subscribers

    /// `owner` watches `key` (one key per owner). It hears the cached snapshot at once and every change after.
    func subscribe(_ owner: AnyObject, key: Key, fast: Bool, fire: @escaping (Snapshot) -> Void) {
        let id = ObjectIdentifier(owner)
        for k in subs.keys where k != key { if subs[k]?.removeValue(forKey: id) != nil { cleanup(k) } }
        let isNew = subs[key]?[id] == nil
        subs[key, default: [:]][id] = Sub(owner: owner, fast: fast, fire: fire)
        if let s = snaps[key] { fire(s) }
        if isNew || fast { intervals[key] = nil }
        // A fresh enough answer is reused; otherwise ask now.
        if let at = snaps[key]?.fetchedAt, Date().timeIntervalSince(at) < Self.fastPending.base { schedule(key) } else { fetch(key) }
    }

    /// The page moved between on screen (fast) and the panel's page while the panel is closed (slow).
    func setFast(_ owner: AnyObject, _ fast: Bool) {
        let id = ObjectIdentifier(owner)
        for (k, list) in subs {
            guard let s = list[id], s.fast != fast else { continue }
            s.fast = fast
            intervals[k] = nil
            if fast, let at = snaps[k]?.fetchedAt, Date().timeIntervalSince(at) > Self.fastPending.base { fetch(k) } else { schedule(k) }
        }
    }

    func unsubscribe(_ owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        for k in Array(subs.keys) where subs[k]?.removeValue(forKey: id) != nil { cleanup(k) }
    }

    /// Fetch now (the page's refresh button, after a merge).
    func refresh(_ key: Key) {
        intervals[key] = nil
        fetch(key)
    }

    private func live(_ key: Key) -> [Sub] {
        let list = (subs[key] ?? [:]).filter { $0.value.owner != nil }
        if list.count != subs[key]?.count { subs[key] = list }
        return Array(list.values)
    }

    private func cleanup(_ key: Key) {
        guard live(key).isEmpty else { schedule(key); return }
        subs[key] = nil
        timers[key]?.cancel()
        timers[key] = nil
        nextAt[key] = nil
        intervals[key] = nil
    }

    // MARK: Fetching

    private func fetch(_ key: Key) {
        if inFlight.contains(key) { again.insert(key); return }
        timers[key]?.cancel()
        timers[key] = nil
        nextAt[key] = nil
        inFlight.insert(key)
        fetchCount += 1
        let patience = hurried.contains(key) ? Self.patience.again : Self.patience.first
        let task = ShipTask()
        asking[key] = task
        // the first answer is waited for
        Git.background(soon: snaps[key]?.fetchedAt == nil || snaps[key]?.tooSlow == true, { Self.ask(key, patience, task) }) { [weak self] snap in
            guard let self else { return }
            self.inFlight.remove(key)
            self.asking[key] = nil
            var snap = snap
            if task.isCancelled, snap.status != .ok { snap.status = .failed("You stopped it."); snap.stopped = true; snap.tooSlow = false }
            // It took too long: once more at once, with more time, before anybody is told that it didn't work.
            if snap.tooSlow, self.hurried.insert(key).inserted, !self.live(key).isEmpty {
                if self.snaps[key]?.detail == nil {
                    let s = Snapshot(status: .loading, tooSlow: true)
                    self.snaps[key] = s
                    self.live(key).forEach { $0.fire(s) }
                }
                self.again.remove(key)
                self.fetch(key)
                return
            }
            self.hurried.remove(key)
            self.landed(key, snap)
            if self.again.remove(key) != nil { self.fetch(key) }
        }
    }

    /// One poll: the pull request, then its checks. Off the main thread.
    nonisolated static func read(_ key: Key, patience: TimeInterval = 30, task: ShipTask? = nil) -> Snapshot {
        var s = Snapshot()
        s.fetchedAt = Date()
        let remotes = Git.run(["remote"], in: key.root, timeout: 5)
        guard remotes.ok, !remotes.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { s.status = .noRemote; return s }
        // A GitLab, self-hosted or local remote: no gh call (it would fail with a sign-in hint, QA R-2).
        guard GitHub.hasGitHubRemote(root: key.root) else { s.status = .notGitHub; return s }
        guard GitHub.executable != nil else { s.status = .ghMissing; return s }
        let view = GitHub.run(["pr", "view", key.branch, "--json", PRDetail.fields], in: key.root, timeout: patience, task: task)
        guard view.ok, let detail = PRDetail.parse(view.out) else {
            s.status = GitHub.isNoPullRequest(view) ? .noPullRequest : GitHub.isNotGitHub(view) ? .notGitHub
                : GitHub.isSignedOut(view) ? .signedOut
                : .failed(ProcRunner.reason(view, fallback: "gh couldn't read the pull request."))
            s.tooSlow = view.timedOut
            s.fetchedAt = Date()    // the wait until the next try begins when this one is over
            return s
        }
        s.detail = detail
        s.status = .ok
        // gh pr checks exits 8 while checks run and 1 when one failed; the JSON is on stdout either way.
        let checks = GitHub.run(["pr", "checks", "\(detail.number)", "--json", PRCheck.fields], in: key.root, timeout: patience, task: task)
        if let list = PRCheck.parse(checks.out) {
            s.checks = list
            s.checksLoaded = true
        } else if String(decoding: checks.err, as: UTF8.self).lowercased().contains("no checks") {
            s.checksLoaded = true
        }
        return s
    }

    private func landed(_ key: Key, _ snap: Snapshot) {
        var snap = snap
        let old = snaps[key]
        // A failed poll keeps what was last known (the page dims nothing; it says so in the header).
        if case .failed = snap.status, let old, old.detail != nil {
            snap.detail = old.detail
            snap.checks = old.checks
            snap.checksLoaded = old.checksLoaded
        }
        if case .failed = snap.status { failures[key, default: 0] += 1 } else { failures[key] = nil }
        let changed = old?.detail != snap.detail || old?.checks != snap.checks || old?.status != snap.status
        snaps[key] = snap
        if changed { intervals[key] = nil }
        if let d = snap.detail {
            GitStatusCenter.shared.adopt(d.pr, root: key.root, branch: key.branch)
            watched.insert(Self.prKey(key.root, d.number))
            saw(d.pr, root: key.root, branch: key.branch, title: d.title, reviews: d.reviews)
        }
        for s in live(key) { s.fire(snap) }
        schedule(key)
    }

    /// Plans the next poll for `key` from its subscribers and what the last answer said; nothing when no one
    /// watches, there's no open pull request, or gh can't answer.
    private func schedule(_ key: Key) {
        timers[key]?.cancel()
        timers[key] = nil
        nextAt[key] = nil
        let list = live(key)
        if list.isEmpty { subs[key] = nil; intervals[key] = nil }
        guard !list.isEmpty, let snap = snaps[key] else { return }
        let fast = list.contains { $0.fast }
        var wait: TimeInterval
        switch snap.status {
        case .ok:
            guard snap.detail?.isOpen == true else { return }
            let step = fast ? (snap.hasPending ? Self.fastPending : Self.fastSettled) : Self.slowPending
            if !fast && !snap.hasPending { return }
            wait = intervals[key].map { min(step.max, $0 * Self.growth) } ?? step.base
            intervals[key] = wait
        case .failed where snap.stopped: return
        case .failed:
            let n = Double(min(failures[key] ?? 1, 8))
            wait = min(Self.failureMax, Self.failureBase * pow(2, max(0, n - 1)))
        case .loading, .noPullRequest, .ghMissing, .signedOut, .noRemote, .notGitHub:
            return
        }
        if let left = snap.fetchedAt.map({ wait - Date().timeIntervalSince($0) }) { wait = max(1, left) }
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.fetch(key) } }
        timers[key] = item
        nextAt[key] = Date().addingTimeInterval(wait)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    // MARK: Notifications

    private struct Seen: Equatable {
        var checks: PullRequestState.Checks
        var approved: Bool
        var changesRequested: Bool
        var reviews: Int?
    }

    private var seen: [String: Seen] = [:]
    /// Pull requests shipped from Mochi (with the session they came from) or shown on the page this run.
    private var tracked: [String: UUID?] = [:]
    private var watched = Set<String>()
    private(set) var debugNotes: [String] = []

    nonisolated static func prKey(_ root: String, _ number: Int) -> String { root + "#\(number)" }

    /// The Ship sheet opened this pull request (or pushed to it): watch it from "no checks yet".
    func track(root: String, branch: String, number: Int, tab: UUID?) {
        let k = Self.prKey(root, number)
        tracked[k] = tab
        if seen[k] == nil { seen[k] = Seen(checks: .none, approved: false, changesRequested: false, reviews: nil) }
    }

    /// A fresh state for a pull request (from here or from G1's header fetch). Notifies on the transitions that
    /// matter for watched ones: checks passed or failed, approved, changes requested, a new review.
    func saw(_ pr: PullRequestState, root: String, branch: String, title: String? = nil, reviews: Int? = nil) {
        let k = Self.prKey(root, pr.number)
        let now = Seen(checks: pr.checks, approved: pr.approved, changesRequested: pr.changesRequested, reviews: reviews ?? seen[k]?.reviews)
        let old = seen[k]
        seen[k] = now
        guard let old, old != now, tracked[k] != nil || watched.contains(k), pr.state == .open || pr.state == .draft else { return }
        var whats: [String] = []
        if now.checks == .failing, old.checks != .failing { whats.append("Checks failed") }
        if now.checks == .passing, old.checks != .passing { whats.append("Checks passed") }
        if now.changesRequested, !old.changesRequested { whats.append("Changes requested") }
        if now.approved, !old.approved { whats.append("Approved") }
        if whats.isEmpty, let a = old.reviews, let b = now.reviews, b > a { whats.append("New review") }
        guard !whats.isEmpty else { return }
        let what = whats.joined(separator: ", ")
        let folder = (root as NSString).lastPathComponent
        let body = [what, title, folder].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let onScreen = NSApp.isActive && (NSApp.keyWindow != nil) && live(Key(root: root, branch: branch)).contains { $0.fast }
        debugNotes.append("\(Fmt.time(Date())) #\(pr.number) \(what)\(onScreen ? " (on screen, not posted)" : "")")
        if debugNotes.count > 20 { debugNotes.removeFirst(debugNotes.count - 20) }
        guard !onScreen else { return }
        MainWindowController.existing?.attention?.postGit(tab: tracked[k] ?? nil, title: "Pull request #\(pr.number)", body: body,
                                                         key: "\(folder)-\(pr.number)")
    }

    func debugState() -> String {
        var lines = ["fetches=\(fetchCount)"]
        for (k, list) in subs {
            let live = list.values.filter { $0.owner != nil }
            let wait = nextAt[k].map { "\(Int($0.timeIntervalSinceNow.rounded()))s" } ?? "none"
            let s = snaps[k]
            lines.append("\((k.root as NSString).lastPathComponent)@\(k.branch) subs=\(live.count) fast=\(live.contains { $0.fast }) "
                         + "status=\(s.map { "\($0.status)" } ?? "-") pending=\(s?.hasPending ?? false) next=\(wait) interval=\(intervals[k].map { "\(Int($0))" } ?? "-")")
        }
        return (lines + debugNotes.map { "note " + $0 }).joined(separator: "\n")
    }
}

// MARK: - The page

/// The Pull request side panel page. See the top of the file.
@MainActor
final class PullRequestPage: SidePanelPage {
    let pageId = "pr"
    let title = "Pull request"
    static let symbol = "tray.and.arrow.down"
    var symbolName: String { Self.symbol }
    let view: NSView

    /// The page on screen (debug socket).
    private(set) static weak var current: PullRequestPage?

    private let header = MPaneHeader("Pull request")
    private let scroll = NSScrollView()
    private let column = NSStackView()
    private let emptyHost = ShipFlippedView()
    private var empty: (key: String, view: NSView)?
    private let skeleton = MListSkeleton()

    // Summary
    private let summaryCard = PRCard(title: nil)
    private let titleLabel = ShipLabel(style: .body, wraps: true)
    private let metaLabel = ShipLabel(style: .footnote)
    private let stateChip = MChip("Open", lead: .symbol(PullRequestPage.symbol))
    private let reviewChip = MChip("")
    private let mergeLabel = ShipLabel(style: .footnote, wraps: true)
    private lazy var mergeButton = MButton("Merge…", style: .secondary, symbol: "arrow.triangle.merge") { [weak self] in self?.askMerge() }
    private lazy var shipButton = MButton("Ship…", style: .ghost, symbol: GitShipChip.symbol) { [weak self] in self?.ship() }

    // Checks
    private let checksCard = PRCard(title: "Checks")
    private lazy var fixButton = MButton("Fix CI", style: .ghost, symbol: "wrench.and.screwdriver") { [weak self] in self?.fixCI() }
    private var checkRows: [String: MRow] = [:]
    private let logCard = PRCard(title: "Failed log")
    private let logText = NSTextView()
    private let logScroll = NSScrollView()
    private let logWell = MCard(fill: DT.deepest, border: DT.line)
    private var logFor: String?
    private var logs: [String: String] = [:]

    // Comments
    private let commentsCard = PRCard(title: "Review comments")
    private lazy var addressButton = MButton("Address comments", style: .ghost, symbol: "text.bubble") { [weak self] in self?.addressComments() }
    private var threads: [PRThread] = []
    private var threadsKey: String?
    private var threadsLoading = false

    private lazy var refreshButton = MIconButton("arrow.clockwise", label: "Refresh", size: .row) { [weak self] in self?.refresh() }
    private lazy var browserButton = MIconButton("arrow.up.right.square", label: "Open on GitHub", size: .row) { [weak self] in
        if let u = self?.snap?.detail?.url { SafeOpen.web(u) }
    }

    private var context = SidePanelContext(isClaude: false)
    private var visible = false
    private var root: String?
    private var rootFor: String?
    private var resolving = false
    private var notRepo = false
    private var waits: GitTrust.Wait?, asksTrust = false
    private var key: PRWatch.Key?
    private var snap: PRWatch.Snapshot?
    private var skeletonWork: DispatchWorkItem?
    /// Test instances only (MOCHI_PR_ASK_ANY=1): Fix CI / Address comments also paste into a shell tab.
    private static let askAnyTab = CommandLine.arguments.contains("--debug-control") && ProcessInfo.processInfo.environment["MOCHI_PR_ASK_ANY"] == "1"

    init() {
        let root = PRRootView()
        view = root
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        MScroll.install(scroll)
        scroll.borderType = .noBorder
        scroll.horizontalScrollElasticity = .none
        scroll.drawsBackground = false
        let doc = ShipFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc
        column.orientation = .vertical
        column.alignment = .width
        column.spacing = DT.Space.s12
        column.detachesHiddenViews = true
        // The knob's band (outside the clip) is the right margin: cards end 12 from the panel edge, clear of the knob.
        column.edgeInsets = NSEdgeInsets(top: DT.Space.s8, left: SidePanel.cardInset, bottom: SidePanel.cardInset, right: MScroll.innerTrailing(SidePanel.cardInset))
        pin(column, in: doc)
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])

        // Summary: title, meta, state and review chips, mergeability, actions.
        titleLabel.font = DT.font(.body, .semibold)
        titleLabel.textColor = DT.text
        titleLabel.maximumNumberOfLines = 3
        mergeLabel.textColor = DT.muted
        let chips = NSStackView(views: [stateChip, reviewChip, NSView()])
        chips.orientation = .horizontal
        chips.spacing = DT.Space.s4
        let actions = NSStackView(views: [mergeButton, shipButton, NSView()])
        actions.orientation = .horizontal
        actions.spacing = DT.Space.s8
        summaryCard.setBody([PRCard.inset(titleLabel), PRCard.inset(metaLabel), PRCard.inset(chips), PRCard.inset(mergeLabel), PRCard.inset(actions, bottom: true)])
        summaryCard.spacing = DT.Space.s8

        checksCard.header?.accessory = fixButton
        commentsCard.header?.accessory = addressButton

        logText.isEditable = false
        logText.isSelectable = true
        logText.focusRingType = .none
        logText.isRichText = false
        logText.drawsBackground = false
        logText.textContainerInset = .zero
        logText.textContainer?.lineFragmentPadding = 0
        logText.textContainer?.widthTracksTextView = true
        logText.isVerticallyResizable = true
        logText.isHorizontallyResizable = false
        logText.autoresizingMask = [.width]
        logText.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        logText.font = DT.font(.monoCaption)
        logText.textColor = DT.text
        logScroll.documentView = logText
        logScroll.hasVerticalScroller = true
        logScroll.autohidesScrollers = true
        MScroll.install(logScroll)
        logScroll.borderType = .noBorder
        logScroll.drawsBackground = false
        // Right: the knob's band is the text's margin (12 from the well's edge), clear of the knob.
        pin(logScroll, in: logWell, insets: NSEdgeInsets(top: DT.Space.s8, left: DT.Space.s8, bottom: DT.Space.s8, right: MScroll.innerTrailing(DT.Space.s8)))
        logWell.heightAnchor.constraint(equalToConstant: DT.Size.row * 7).isActive = true
        logCard.setBody([logWell])
        logCard.header?.accessory = MIconButton("xmark", label: "Hide the log", size: .row) { [weak self] in self?.hideLog() }
        logCard.isHidden = true

        for c in [summaryCard, checksCard, logCard, commentsCard] { column.addArrangedSubview(c) }

        header.contentInset = SidePanel.contentInset
        header.accessories = [refreshButton, browserButton]
        skeleton.isHidden = true
        for v in [header, scroll, emptyHost, skeleton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        for v in [emptyHost, skeleton] {
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: scroll.topAnchor),
                v.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
                v.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            ])
        }
        GitStatusCenter.shared.observe(self) { [weak self] in self?.branchMaybeChanged() }
        ShipDebug.attach()
        render()
    }

    // MARK: SidePanelPage

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        if v {
            Self.current = self
            resolve()
            subscribe()
        } else {
            skeletonWork?.cancel()
            // Still the panel's page with the panel closed: watch slowly. Switched away: stop.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.visible else { return }
                    if self.view.superview != nil { PRWatch.shared.setFast(self, false) } else { PRWatch.shared.unsubscribe(self) }
                }
            }
        }
    }

    func setContext(_ c: SidePanelContext) {
        let old = context
        context = c
        if old.cwd != c.cwd {
            root = nil
            rootFor = nil
            notRepo = false
            if visible { resolve() } else { render() }
        } else if old.isClaude != c.isClaude || old.session?.status != c.session?.status {
            render()
        }
    }

    // MARK: Which pull request

    private func resolve() {
        guard let cwd = context.cwd else { setKey(nil); return }
        if rootFor == cwd, root != nil || notRepo { branchMaybeChanged(); return }
        guard !resolving else { return }
        if !asksTrust {
            asksTrust = true
            GitTrust.observe(self) { [weak self] free in if let self, self.waits != nil, let c = self.context.cwd, free.contains(c) { self.waits = nil; self.notRepo = false; self.rootFor = nil; self.resolve() } }
        }
        resolving = true
        Git.background({ (Git.repo(containing: cwd)?.root, GitTrust.wait(cwd)) }) { [weak self] r, waits in
            guard let self else { return }
            self.resolving = false
            guard self.context.cwd == cwd else { self.resolve(); return }
            self.rootFor = cwd
            self.root = r
            self.notRepo = r == nil
            self.waits = waits
            self.branchMaybeChanged()
        }
    }

    /// The header's git state moved (G1): the branch may be another one now.
    private func branchMaybeChanged() {
        guard visible else { return }
        guard let root, let cwd = context.cwd else { if notRepo || context.cwd == nil { setKey(nil) }; return }
        if let branch = GitStatusCenter.shared.state(forCwd: cwd)?.head.branch {
            setKey(PRWatch.Key(root: root, branch: branch))
        } else if GitStatusCenter.shared.state(forCwd: cwd) != nil {
            setKey(nil)   // detached
        } else {
            // Not read by G1 yet (the header shows another folder): ask git once.
            Git.background({ Git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: root, timeout: 5).text.trimmingCharacters(in: .whitespacesAndNewlines) }) { [weak self] b in
                guard let self, self.root == root else { return }
                self.setKey(b.isEmpty ? nil : PRWatch.Key(root: root, branch: b))
            }
        }
    }

    private func setKey(_ k: PRWatch.Key?) {
        guard k != key else { render(); return }
        key = k
        snap = k.flatMap { PRWatch.shared.snapshot($0) }
        threads = []
        threadsKey = nil
        logFor = nil
        logs = [:]
        hideLog()
        subscribe()
        render()
    }

    private func subscribe() {
        guard visible, let key else { PRWatch.shared.unsubscribe(self); return }
        PRWatch.shared.subscribe(self, key: key, fast: true) { [weak self] s in self?.landed(s) }
    }

    private func landed(_ s: PRWatch.Snapshot) {
        snap = s
        render()
        if let d = s.detail, visible {
            let tk = "\(d.number)-\(d.reviews)"
            if tk != threadsKey { loadThreads(d, key: tk) }
        }
    }

    private func refresh() {
        guard let key else { resolve(); return }
        refreshButton.confirm()
        threadsKey = nil
        PRWatch.shared.refresh(key)
    }

    // MARK: Review threads

    private func loadThreads(_ d: PRDetail, key tk: String) {
        guard !threadsLoading, let root, PRThread.repo(of: d.url) != nil else { return }
        threadsLoading = true
        let n = d.number
        Git.background({ PRWork.threads(d, root: root) }) { [weak self] list in
            guard let self else { return }
            self.threadsLoading = false
            guard self.snap?.detail?.number == n else { return }
            if let list {
                self.threadsKey = tk
                self.threads = list
            }
            self.render()
        }
    }

    // MARK: Render

    private enum Empty: Equatable {
        case noFolder, notRepo, detached, noRemote, notGitHub, ghMissing, signedOut, noPR(String), failed(String)
    }

    private var emptyState: Empty? {
        guard context.cwd != nil else { return .noFolder }
        if notRepo { return .notRepo }
        guard root != nil else { return nil }
        guard let key else { return .detached }
        guard let snap else { return nil }
        switch snap.status {
        case .ok: return nil
        case .loading: return nil
        case .noRemote: return .noRemote
        case .notGitHub: return .notGitHub
        case .ghMissing: return .ghMissing
        case .signedOut: return .signedOut
        case .noPullRequest: return .noPR(key.branch)
        case .failed(let why): return snap.detail == nil ? .failed(why) : nil
        }
    }

    private func render() {
        let e = emptyState
        let detail = snap?.detail
        let waiting = e == nil && detail == nil
        header.subtitle = detail.map { "#\($0.number)" }
        browserButton.isEnabled = detail?.url != nil
        if case .failed = snap?.status, detail != nil { header.subtitle = (header.subtitle ?? "") + " · couldn't refresh" }
        showEmpty(e)
        scroll.isHidden = e != nil || waiting
        // The quiet placeholder only after 150 ms of waiting (spec 9b.7).
        if waiting {
            if skeleton.isHidden, skeletonWork == nil {
                let w = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.skeletonWork = nil
                        if self.emptyState == nil, self.snap?.detail == nil { self.skeleton.isHidden = false }
                    }
                }
                skeletonWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
            }
        } else {
            skeletonWork?.cancel()
            skeletonWork = nil
            skeleton.isHidden = true
        }
        guard let detail, let snap else { return }
        renderSummary(detail)
        renderChecks(snap)
        renderComments(detail)
    }

    private func showEmpty(_ e: Empty?) {
        let k = e.map { "\($0)" }
        guard k != empty?.key else { return }
        empty?.view.removeFromSuperview()
        empty = nil
        guard let e, let k else { emptyHost.isHidden = true; return }
        let v: MEmptyState
        switch e {
        case .noFolder:
            v = MEmptyState(symbol: "folder", title: "No folder", message: "This tab has no working folder.")
        case .notRepo where waits != nil && context.cwd != nil:
            let w = waits!, cwd = context.cwd!
            v = MEmptyState(symbol: "arrow.triangle.branch", title: w.title, message: w.text, action: (GitTrust.Wait.button, { Git.background({ GitTrust.allow(cwd, w) }) {} }))
        case .notRepo:
            v = MEmptyState(symbol: "arrow.triangle.branch", title: "Not a git repository", message: "Pull requests show here for sessions in a GitHub repository.")
        case .detached:
            v = MEmptyState(symbol: "arrow.triangle.branch", title: "Not on a branch", message: "HEAD is detached. Check out a branch to see its pull request.")
        case .noRemote:
            v = MEmptyState(symbol: "network.slash", title: "No remote", message: "This repository has no remote, so it has no pull requests.")
        case .notGitHub:
            v = MEmptyState(symbol: "network.slash", title: "Not on GitHub",
                            message: "This repository's remotes aren't on GitHub, so \(AppName.shown) can't show pull requests for it.")
        case .ghMissing:
            v = MEmptyState(symbol: "wrench.and.screwdriver", title: "GitHub CLI isn't installed",
                            message: "\(AppName.shown) reads pull requests with gh. Install it (brew install gh), sign in with gh auth login, then refresh.",
                            action: ("Get GitHub CLI", { if let u = URL(string: "https://cli.github.com") { OpenRouter.open(.web(u)) } }))
        case .signedOut:
            v = MEmptyState(symbol: "person.crop.circle.badge.exclamationmark", title: "GitHub CLI isn't signed in",
                            message: "Run gh auth login in a terminal, then refresh.", action: ("Refresh", { [weak self] in self?.refresh() }))
        case .noPR(let b):
            let offers = context.cwd.flatMap { GitStatusCenter.shared.state(forCwd: $0) }.map(GitShip.offersShip) ?? false
            v = MEmptyState(symbol: PullRequestPage.symbol, title: "No pull request", message: "\(b) has no pull request yet."
                            + (offers ? " Ship it to commit, push and open one." : ""),
                            action: offers ? ("Ship…", { [weak self] in self?.ship() }) : nil)
        case .failed(let why):
            v = MEmptyState(symbol: "exclamationmark.triangle", title: "Couldn't read the pull request", message: why,
                            action: ("Try again", { [weak self] in self?.refresh() }))
        }
        v.translatesAutoresizingMaskIntoConstraints = false
        pin(v, in: emptyHost)
        emptyHost.isHidden = false
        empty = (k, v)
        MMotion.appear(v)
    }

    private func renderSummary(_ d: PRDetail) {
        if titleLabel.stringValue != d.title { titleLabel.stringValue = d.title }
        var meta = "#\(d.number) · \(d.headRef) → \(d.baseRef)"
        if !d.author.isEmpty { meta += " · \(d.author)" }
        metaLabel.stringValue = meta
        let (word, tone): (String, MChip.Tone) = {
            switch d.pr.state {
            case .open: return ("Open", .neutral)
            case .draft: return ("Draft", .outline)
            case .merged: return ("Merged", .accent)
            case .closed: return ("Closed", .danger)
            }
        }()
        if stateChip.text != word { stateChip.text = word }
        stateChip.tone = tone
        stateChip.lead = .symbol(d.pr.state == .merged ? "arrow.triangle.merge" : PullRequestPage.symbol)
        let review: (String, MChip.Tone)? = d.pr.changesRequested ? ("Changes requested", .danger) : d.pr.approved ? ("Approved", .neutral)
            : d.pr.reviewRequested ? ("Review requested", .outline) : nil
        reviewChip.isHidden = review == nil
        if let review { reviewChip.text = review.0; reviewChip.tone = review.1; reviewChip.lead = .symbol(GitPullChip.reviewSymbol) }
        mergeLabel.stringValue = d.mergeText
        mergeButton.isHidden = !d.isOpen
        mergeButton.isEnabled = d.canMerge
        let offers = context.cwd.flatMap { GitStatusCenter.shared.state(forCwd: $0) }.map(GitShip.offersShip) ?? false
        shipButton.isHidden = !(offers && d.isOpen)
    }

    private func renderChecks(_ s: PRWatch.Snapshot) {
        let checks = s.checks
        let sum = PRCheck.summary(checks)
        checksCard.header?.title = checks.isEmpty ? "Checks" : sum.failed > 0 ? "Checks · \(sum.failed) failed"
            : sum.pending > 0 ? "Checks · \(sum.pending) running" : "Checks · all passed"
        fixButton.isHidden = sum.failed == 0 || !canAsk || s.detail?.isOpen != true
        var rows: [NSView] = []
        var keep: [String: MRow] = [:]
        if checks.isEmpty {
            let r = checkRows["none"] ?? MRow(s.checksLoaded ? "No checks reported" : "Reading checks…", leading: .symbol("checklist"))
            r.title = s.checksLoaded ? "No checks reported" : "Reading checks…"
            r.titleColor = DT.muted
            keep["none"] = r
            rows.append(r)
        }
        for c in checks {
            let r = checkRows[c.id] ?? MRow(c.name, leading: .status(c.status))
            if case .status(let old) = r.leading, old == c.status {} else { r.leading = .status(c.status) }
            r.subtitle = c.workflow.isEmpty || c.workflow == c.name ? nil : c.workflow
            r.detail = c.label
            if c.failed, c.runAndJob != nil {
                // The log opens in place; the row's own click does the same.
                if r.accessories.isEmpty {
                    r.accessories = [MIconButton("text.alignleft", label: "Show the failed log", size: .row) { [weak self] in self?.showLog(c.id) }]
                }
                r.onClick = { [weak self] in self?.showLog(c.id) }
            } else {
                if !r.accessories.isEmpty { r.accessories = [] }
                r.onClick = c.link.map { u in { OpenRouter.open(.web(u)) } }
            }
            r.toolTip = c.failed ? "Show the failed log" : c.link == nil ? nil : "Open the check's details on GitHub"
            keep[c.id] = r
            rows.append(r)
        }
        checkRows = keep
        checksCard.setBody(rows, animated: true)
    }

    private func renderComments(_ d: PRDetail) {
        let open = threads.filter { !$0.resolved && $0.path != nil }
        let reviews = threads.filter { $0.path == nil && $0.reviewState != "APPROVED" }
        let resolved = threads.filter { $0.resolved }.count
        commentsCard.isHidden = threads.isEmpty && !threadsLoading && threadsKey != nil && d.reviews == 0
        addressButton.isHidden = open.isEmpty && reviews.isEmpty || !canAsk || !d.isOpen
        commentsCard.header?.title = open.isEmpty ? "Review comments" : "Review comments · \(open.count) open"
        var views: [NSView] = []
        if threadsKey == nil {
            views.append(Self.note(threadsLoading ? "Reading review comments…" : "No review comments yet."))
        } else if open.isEmpty && reviews.isEmpty {
            views.append(Self.note(resolved > 0 ? "All \(ShipFlow.count(resolved, "thread")) resolved." : "No review comments yet."))
        }
        for t in open + reviews { views.append(threadView(t)) }
        if resolved > 0, !(open.isEmpty && reviews.isEmpty) { views.append(Self.note("\(ShipFlow.count(resolved, "resolved thread")) hidden.")) }
        // Rebuilt only when what it lists changed (the views are made fresh each time).
        commentsCard.setBody(views, key: "\(threadsKey ?? "-")|\(threadsLoading)|\(open.count)|\(reviews.count)|\(resolved)")
    }

    private static func note(_ text: String) -> NSView {
        let l = ShipLabel(style: .footnote, wraps: true)
        l.stringValue = text
        return PRCard.inset(l, bottom: true)
    }

    /// A thread: the place (click opens the file at the line), who wrote it, and the first comment.
    private func threadView(_ t: PRThread) -> NSView {
        let first = t.comments.first
        let replies = t.comments.count - 1
        var sub = first?.author ?? ""
        if t.outdated { sub += " · outdated" }
        if replies > 0 { sub += replies == 1 ? " · 1 reply" : " · \(replies) replies" }
        if let s = t.reviewState { sub += s == "CHANGES_REQUESTED" ? " · changes requested" : "" }
        let action: (() -> Void)? = t.path == nil ? nil : { [weak self] in self?.openFile(t) }
        let row = MRow(t.place, subtitle: sub, leading: .symbol(t.path == nil ? "text.bubble" : "doc.text"), action: action)
        row.toolTip = t.path == nil ? nil : "Open \(t.place)"
        let body = ShipLabel(style: .footnote, wraps: true)
        body.textColor = DT.text
        body.maximumNumberOfLines = 4
        body.lineBreakMode = .byTruncatingTail
        body.stringValue = (first?.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let stack = NSStackView(views: [row, PRCard.inset(body, under: true)])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        return stack
    }

    private func openFile(_ t: PRThread) {
        guard let root, let path = t.path else { return }
        OpenRouter.open(.file(URL(fileURLWithPath: root).appendingPathComponent(path), line: t.line))
    }

    // MARK: Logs

    private func showLog(_ id: String) {
        guard let c = snap?.checks.first(where: { $0.id == id }) else { return }
        logFor = id
        logCard.header?.title = "Failed log · \(c.name)"
        logCard.isHidden = false
        if let cached = logs[id] { logText.string = cached; return }
        logText.string = "Reading the log…"
        fetchLog(c) { [weak self] text in
            guard let self, self.logFor == id else { return }
            self.logText.string = text ?? "No log is available for this check. Open its details on GitHub."
            self.logText.scrollToEndOfDocument(nil)
        }
    }

    private func hideLog() {
        logFor = nil
        logCard.isHidden = true
    }

    private func fetchLog(_ c: PRCheck, done: @escaping @MainActor (String?) -> Void) {
        guard let root, c.runAndJob != nil else { done(nil); return }
        Git.background({ PRWork.log(c, root: root) }) { [weak self] text in
            if let text { self?.logs[c.id] = text }
            done(text)
        }
    }

    // MARK: Asking the session's Claude

    private var canAsk: Bool {
        guard context.core != nil else { return false }
        return (context.isClaude && context.session?.status != .exited) || Self.askAnyTab
    }

    private func paste(_ prompt: String) {
        guard canAsk, let core = context.core else { return }
        core.paste(prompt)
        MFocus.backToTerminal(from: view)
        if let w = view.window {
            let name = context.session.map { SidebarNames.name(for: $0) ?? $0.name } ?? "the session"
            MToast.show("Added to \(name)'s input. Send it when you're ready.", symbol: "text.bubble", in: w)
        }
    }

    /// The failing checks' names and log tails (up to three logs, fetched now) go into the session's input.
    private func fixCI() {
        guard let d = snap?.detail, let checks = snap?.checks.filter(\.failed), !checks.isEmpty else { return }
        fixButton.isEnabled = false
        let picked = Array(checks.prefix(3))
        var logsFound: [String: String] = [:]
        let group = DispatchGroup()
        for c in picked where logs[c.id] == nil && c.runAndJob != nil {
            group.enter()
            fetchLog(c) { text in
                if let text { logsFound[c.id] = text }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fixButton.isEnabled = true
                let failing = checks.map { c -> (check: PRCheck, log: String?) in
                    let log = picked.contains(c) ? (self.logs[c.id] ?? logsFound[c.id]).map { PRCheck.cleanLog($0, maxLines: 60, maxChars: 4_000) } : nil
                    return (c, log)
                }
                self.paste(PRPrompts.fixCI(number: d.number, failing: failing))
            }
        }
    }

    private func addressComments() {
        guard let d = snap?.detail else { return }
        let list = threads.filter { !$0.resolved && $0.path != nil } + threads.filter { $0.path == nil && $0.reviewState != "APPROVED" }
        guard !list.isEmpty else { return }
        paste(PRPrompts.address(number: d.number, threads: list))
    }

    private func ship() { MainWindowController.existing?.showShip(cwd: context.cwd) }

    // MARK: Merge

    /// Asks which way to merge (only the methods the repository allows, its default last so Return picks it),
    /// then merges with gh, pinned to the head commit shown. Never automatic.
    private func askMerge() {
        guard let d = snap?.detail, d.canMerge, let root = key?.root else { return }
        mergeButton.isEnabled = false
        Git.background({ PRWork.methods(root: root) }) { [weak self] methods in
            guard let self else { return }
            self.mergeButton.isEnabled = d.canMerge
            guard !methods.isEmpty else { return }
            let sum = PRCheck.summary(self.snap?.checks ?? [])
            var facts: [String] = []
            if sum.failed > 0 { facts.append("\(ShipFlow.count(sum.failed, "check")) failing") }
            else if sum.pending > 0 { facts.append("\(ShipFlow.count(sum.pending, "check")) still running") }
            else if !(self.snap?.checks.isEmpty ?? true) { facts.append("checks passed") }
            if d.pr.changesRequested { facts.append("changes requested") } else if d.pr.approved { facts.append("approved") }
            let message = "Merge #\(d.number) “\(d.title)” into \(d.baseRef) on GitHub" + (facts.isEmpty ? "." : " (\(facts.joined(separator: ", "))).")
                + " The branch isn't deleted. This can't be undone from \(AppName.shown)."
            let buttons: [(String, MButton.Style)] = [("Cancel", .secondary)] + methods.enumerated().map { i, m in (m.title, i == methods.count - 1 ? .primary : .secondary) }
            PageDialog.present(in: self.view, title: "Merge pull request #\(d.number)?", message: message, buttons: buttons) { [weak self] i, _ in
                guard i > 0, let self else { return }
                self.merge(d, flag: methods[i - 1].flag)
            }
        }
    }

    private func merge(_ d: PRDetail, flag: String) {
        guard let key else { return }
        let root = key.root     // the one on screen; `root` may be the next session's already
        mergeButton.isEnabled = false
        Git.background({ PRWork.merge(d, flag: flag, root: root) }) { [weak self] out in
            guard let self else { return }
            PRWatch.shared.refresh(key)
            if let cwd = self.context.cwd { GitStatusCenter.shared.refresh(cwd: cwd) }
            guard let w = self.view.window else { return }
            if out.ok {
                MToast.show("Merged #\(d.number).", symbol: "checkmark.circle", in: w)
            } else {
                MToast.show("Couldn't merge: " + ProcRunner.reason(out, fallback: "gh pr merge failed."), symbol: "exclamationmark.triangle", in: w, duration: 6)
                self.mergeButton.isEnabled = d.canMerge
            }
        }
    }

    // MARK: Debug

    func debug(_ a: [String]) -> String {
        switch a.first ?? "state" {
        case "state":
            var lines = ["key=\(key.map { "\(($0.root as NSString).lastPathComponent)@\($0.branch)" } ?? "-") visible=\(visible) empty=\(empty?.key ?? "-") skeleton=\(!skeleton.isHidden)"]
            if let d = snap?.detail {
                lines.append("pr #\(d.number) \(d.pr.state) \"\(d.title)\" \(d.headRef)->\(d.baseRef) merge=\(d.mergeText) canMerge=\(d.canMerge)")
                lines.append("chips: \(stateChip.text)" + (reviewChip.isHidden ? "" : " / \(reviewChip.text)"))
            }
            lines.append("checks: " + (snap?.checks.map { "\($0.name)=\($0.bucket)" }.joined(separator: ", ") ?? "-"))
            lines.append("threads: " + threads.map { "\($0.place)\($0.resolved ? "(resolved)" : "") by \($0.comments.first?.author ?? "-")" }.joined(separator: "; "))
            lines.append("buttons: fix=\(!fixButton.isHidden) address=\(!addressButton.isHidden) merge=\(!mergeButton.isHidden)/\(mergeButton.isEnabled) ship=\(!shipButton.isHidden)")
            if !logCard.isHidden { lines.append("log(\(logFor ?? "-")): " + logText.string.replacingOccurrences(of: "\n", with: "\\n")) }
            if let d = ShipDebug.dialog(in: view) { lines.append(ShipDebug.describe(d)) }
            return lines.joined(separator: "\n")
        case "refresh": refresh(); return "ok"
        case "fixci": fixCI(); return "ok"
        case "address": addressComments(); return "ok"
        case "merge": askMerge(); return "ok"
        case "log":
            guard a.count > 1, let c = snap?.checks.first(where: { $0.name == a[1] }) else { return "error: log <check name>" }
            showLog(c.id); return "ok"
        case "comment":
            let open = threads.filter { !$0.resolved && $0.path != nil }
            guard a.count > 1, let i = Int(a[1]), open.indices.contains(i) else { return "error: comment <index>" }
            openFile(open[i]); return "ok \(open[i].place)"
        default: return "error: pr state|refresh|fixci|address|merge|log <name>|comment <n>"
        }
    }
}

private final class PRRootView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        DT.bg.setFill()
        bounds.fill()
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

/// An MCard with an optional section header and a list under it, 4 pt inside, so header text and row content
/// sit 12 pt from the card's edge (side-panel card padding), rows touching.
private final class PRCard: MCard {
    let header: MSectionHeader?
    private let stack = NSStackView()
    private var bodyKey: String?
    var spacing: CGFloat {
        get { stack.spacing }
        set { stack.spacing = newValue }
    }

    init(title: String?) {
        header = title.map { MSectionHeader($0) }
        super.init(fill: DT.panel, border: DT.line)
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: DT.Space.s4, left: DT.Space.s4, bottom: DT.Space.s4, right: DT.Space.s4)
        if let header {
            header.accessoryInset = DT.Space.s8
            stack.addArrangedSubview(header)
        }
        pin(stack, in: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Replaces the views under the header when the list changed; `key` names a body built fresh each time
    /// so it isn't swapped on every refresh.
    func setBody(_ views: [NSView], key: String? = nil, animated: Bool = false) {
        if let key, key == bodyKey { return }
        bodyKey = key
        let current = Array(stack.arrangedSubviews.dropFirst(header == nil ? 0 : 1))
        guard current.map(ObjectIdentifier.init) != views.map(ObjectIdentifier.init) else { return }
        let swap = {
            current.forEach { $0.removeFromSuperview() }
            views.forEach { self.stack.addArrangedSubview($0) }
        }
        if animated { MMotion.list(in: stack, swap) } else { swap() }
    }

    /// A label or a row of controls on the card's text line (8 in from the 4 pt stack inset = 12 from the edge).
    /// `under`: it sits under a row's title (past the leading slot). `bottom`: a little room below.
    static func inset(_ v: NSView, under: Bool = false, bottom: Bool = false) -> NSView {
        let host = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(v)
        let left = DT.Space.s8 + (under ? DT.Size.leadingSlot + DT.Space.s8 : 0)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: host.topAnchor),
            v.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: bottom || under ? -DT.Space.s8 : 0),
            v.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: left),
            v.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -DT.Space.s8),
        ])
        return host
    }
}
