import AppKit

// What the ⌘K launcher lists (from Launcher.swift): running sessions, projects, recent past sessions.

// MARK: - Data

/// A running Mochi tab, for the "Jump to" section.
struct LauncherSession: Equatable {
    let id: UUID
    var name: String
    var cwd: String
    /// nil for a plain shell.
    var account: Account?
    var status: LiveSession.Status
    var isShell: Bool
    /// When the tab's process started: the row's age ("12m", "2h 5m"), as the sidebar shows it.
    var startedAt: Date? = nil

    var projectName: String { SessionStore.projectName(cwd) }
}

@MainActor
protocol LauncherData: AnyObject {
    var accounts: [Account] { get }
    /// The account's 5-hour limit (percent 0…100), nil when unknown.
    func fiveHour(_ account: Account) -> Limit?
    /// Project folders, most relevant first, de-duplicated.
    var projects: [String] { get }
    var liveSessions: [LauncherSession] { get }
    /// Account id last used to start Claude in `folder`.
    func lastAccount(for folder: String) -> String?
    func setLastAccount(_ accountId: String, for folder: String)
    func pastSessions(forProject folder: String, completion: @escaping ([PastSession]) -> Void)
    /// The open Mochi tab running this Claude session, if any.
    func tabId(forClaudeSession sessionId: String) -> UUID?
    /// Past sessions across every project and account, newest first, from the last scan. Instant; may be empty.
    var cachedRecentSessions: [PastSession] { get }
    /// Rescans off the main thread. Calls back on the main thread, only when the scan ran.
    func loadRecentSessions(completion: @escaping ([PastSession]) -> Void)
    /// Whether `cachedRecentSessions` would be non-empty, without building it.
    var hasCachedRecentSessions: Bool { get }
    /// Whether Claude has past sessions for `folder` (from the last scan); nil when it can't say yet.
    func hasHistory(_ folder: String) -> Bool?
}

extension LauncherData {
    func lastAccount(for folder: String) -> String? { LauncherDefaults.lastAccount(for: folder) }
    func setLastAccount(_ accountId: String, for folder: String) { LauncherDefaults.setLastAccount(accountId, for: folder) }
    var cachedRecentSessions: [PastSession] { [] }
    func loadRecentSessions(completion: @escaping ([PastSession]) -> Void) {}
    var hasCachedRecentSessions: Bool { !cachedRecentSessions.isEmpty }
    func hasHistory(_ folder: String) -> Bool? { nil }
}

/// `launcherLastAccount.<path>` in UserDefaults. Also call it when a session starts some other way
/// (the sidebar's `+`), so the launcher's default follows.
enum LauncherDefaults {
    static let anywhereKey = "terminalLastAccount"
    /// The account used last, whatever the project.
    static var lastAnywhere: String? { UserDefaults.standard.string(forKey: anywhereKey) }
    static func lastAccount(for folder: String) -> String? {
        UserDefaults.standard.string(forKey: "launcherLastAccount." + folder)
    }
    /// `used`: a session starts on it; otherwise it was only picked for this project.
    static func setLastAccount(_ accountId: String, for folder: String, used: Bool = true) {
        UserDefaults.standard.set(accountId, forKey: "launcherLastAccount." + folder)
        if used { UserDefaults.standard.set(accountId, forKey: anywhereKey) }
    }
}

/// The real data: accounts and usage from Store, live tabs and past sessions from SessionStore.
/// Both are optional so the launcher still works before SessionStore is wired in.
@MainActor
final class LiveLauncherData: LauncherData {
    private weak var store: Store?
    private weak var sessions: SessionStore?
    private let preferred: [String]
    private lazy var discovered = AccountDiscovery.discover()

    /// `preferredFolders` go first (e.g. the selected tab's folder).
    init(store: Store?, sessions: SessionStore?, preferredFolders: [String] = []) {
        self.store = store
        self.sessions = sessions
        preferred = preferredFolders
    }

    /// In the order set on the Accounts page.
    var accounts: [Account] {
        if let a = store?.accounts, !a.isEmpty { return AccountPrefs.ordered(a) }
        if let a = sessions?.accounts, !a.isEmpty { return AccountPrefs.ordered(a) }
        return AccountPrefs.ordered(discovered)
    }

    func fiveHour(_ account: Account) -> Limit? {
        guard let u = store?.usage[account.id]?.droppingExpired(), var s = u.session else { return nil }
        if u.stale { s.readAt = u.fetchedAt }
        return s
    }

    var projects: [String] {
        var out: [String] = []
        var seen = Set<String>()
        let live = (sessions?.snapshot.live ?? []).filter { $0.status != .exited }.map(\.cwd)
        let history = (store?.recentFolders ?? []).filter { !LauncherRecents.isScratch($0) }
        // T5: pinned projects are always offered, even with no session and no recent history.
        for p in preferred + live + PinnedProjects.paths + history where !p.isEmpty && seen.insert(p).inserted {
            out.append(p)
        }
        let home = Paths.home.path
        if out.count > 1 { out.removeAll { $0 == home } }
        return out.isEmpty ? [home] : out
    }

    var liveSessions: [LauncherSession] {
        (sessions?.snapshot.live ?? []).filter { $0.status != .exited }.map { s in
            let shell = s.kind == .shell && !s.isClaude
            return LauncherSession(id: s.id, name: s.name, cwd: s.cwd, account: shell ? nil : s.account,
                                   status: s.status, isShell: shell, startedAt: s.startedAt)
        }
    }

    func pastSessions(forProject folder: String, completion: @escaping ([PastSession]) -> Void) {
        if Look.akari { BringIn.look { [self] in completion(markLive(BringIn.earlier(in: folder).past)) }; return }
        if let sessions { sessions.pastSessions(forProject: folder, completion: completion); return }
        let accounts = self.accounts
        DispatchQueue.global(qos: .userInitiated).async {
            let list = SessionStore.pastSessions(forProject: folder, accounts: accounts)
            DispatchQueue.main.async { completion(list) }
        }
    }

    func tabId(forClaudeSession sessionId: String) -> UUID? {
        sessions?.snapshot.live.first { $0.claudeSessionId == sessionId && $0.status != .exited && $0.isClaude }?.id
    }

    // Akari: one index of all of them (EarlierIndex), with the names and without the hidden ones.
    var cachedRecentSessions: [PastSession] { markLive(Look.akari ? BringIn.recents() : LauncherRecents.shared.cached) }
    var hasCachedRecentSessions: Bool { Look.akari ? EarlierIndex.shared.isReady : !LauncherRecents.shared.cached.isEmpty }
    func hasHistory(_ folder: String) -> Bool? { Look.akari ? EarlierIndex.shared.isReady ? !BringIn.earlier(in: folder).past.isEmpty : nil : LauncherRecents.shared.hasHistory(folder) }

    func loadRecentSessions(completion: @escaping ([PastSession]) -> Void) {
        if Look.akari { BringIn.look { [self] in completion(markLive(BringIn.recents())) }; return }
        LauncherRecents.shared.refresh(accounts: accounts) { [weak self] list in
            completion(self?.markLive(list) ?? list)
        }
    }

    /// Live = some process (a Mochi tab or anything outside) runs that session right now.
    private func markLive(_ list: [PastSession]) -> [PastSession] {
        guard let snap = sessions?.snapshot, !list.isEmpty else { return list }
        var ids = Set(snap.outside.map(\.sessionId))
        for s in snap.live where s.status != .exited && s.isClaude { if let id = s.claudeSessionId { ids.insert(id) } }
        guard !ids.isEmpty else { return list }
        return list.map { var s = $0; s.isLive = ids.contains(s.sessionId); return s }
    }
}

/// Recent past sessions across all projects and accounts, for the launcher. One background scan per open
/// (at most every 15 s): list `<account>/projects/*/*.jsonl` with prefetched mtimes, keep the newest
/// `limit`, read their heads (64 KB from each end, cached by size and mtime), drop sessions whose folder is
/// gone. The last result stays in memory so the next ⌘K opens on it instantly.
final class LauncherRecents: @unchecked Sendable {
    static let shared = LauncherRecents()
    static let limit = 400

    private let queue = DispatchQueue(label: "mochi.launcher.recents", qos: .utility)
    /// Touched only on `queue`.
    private var heads: [String: (stamp: String, head: TranscriptReader.Head)] = [:]
    // Main thread only.
    private(set) var cached: [PastSession] = []
    /// Encoded project folder names (ProjectPaths.encode) holding at least one non-empty transcript, on any account.
    private var projectDirs: Set<String>?
    private var lastScan: Date?
    private var inFlight = false
    private var waiting: [([PastSession]) -> Void] = []

    @MainActor
    func refresh(accounts: [Account], maxAge: TimeInterval = 15, completion: @escaping ([PastSession]) -> Void) {
        if !inFlight, let lastScan, Date().timeIntervalSince(lastScan) < maxAge { return }
        waiting.append(completion)
        guard !inFlight else { return }
        inFlight = true
        queue.async { [self] in
            let (list, dirs) = scan(accounts)
            DispatchQueue.main.async { [self] in
                MainActor.assumeIsolated {
                    cached = list
                    projectDirs = dirs
                    lastScan = Date()
                    inFlight = false
                    let w = waiting
                    waiting = []
                    for c in w { c(list) }
                }
            }
        }
    }

    /// V8 memory governor: drop the cached heads and list (the next ⌘K rescans).
    /// QA A-9: "Resume ⌘R" only on projects with something to resume. nil before the first scan, and for paths
    /// long enough that Claude shortens their folder name (it can't be told from here).
    @MainActor
    func hasHistory(_ folder: String) -> Bool? {
        guard let projectDirs else { return nil }
        let name = ProjectPaths.encode((folder as NSString).standardizingPath)
        guard name.count < 200 else { return nil }
        return projectDirs.contains(name) || projectDirs.contains(ProjectPaths.encode(folder))
    }

    @MainActor
    func purge() {
        projectDirs = nil
        cached = []
        lastScan = nil
        queue.async { [self] in heads = [:] }
    }

    /// Temporary folders (/tmp, /private/tmp, $TMPDIR): test and scratch runs leave transcripts there that
    /// shouldn't crowd ⌘K's projects and recents (QA decision 13). A live session there still shows.
    static func isScratch(_ path: String) -> Bool {
        scratchRoots.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
    private static let scratchRoots: [String] = {
        let tmp = (NSTemporaryDirectory() as NSString).standardizingPath
        var roots = ["/tmp", "/private/tmp", tmp]
        if tmp.hasPrefix("/private/") { roots.append(String(tmp.dropFirst(8))) } else { roots.append("/private" + tmp) }
        return roots
    }()

    private func scan(_ accounts: [Account]) -> ([PastSession], Set<String>) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        var files: [(url: URL, account: Account, mtime: Date, size: UInt64)] = []
        var dirsWithHistory = Set<String>()
        for a in accounts {
            let root = a.dir.appendingPathComponent("projects")
            guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for d in dirs {
                guard let names = try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { continue }
                for u in names where u.pathExtension == "jsonl" {
                    let v = try? u.resourceValues(forKeys: Set(keys))
                    files.append((u, a, v?.contentModificationDate ?? .distantPast, UInt64(v?.fileSize ?? 0)))
                    if (v?.fileSize ?? 0) > 0 { dirsWithHistory.insert(d.lastPathComponent) }
                }
            }
        }
        files.sort { $0.mtime > $1.mtime }
        var out: [PastSession] = []
        var exists: [String: Bool] = [:]
        var keep = Set<String>()
        for f in files where out.count < Self.limit {
            let path = f.url.path
            keep.insert(path)
            let stamp = "\(f.size)|\(f.mtime.timeIntervalSince1970)"
            let head: TranscriptReader.Head
            if let hit = heads[path], hit.stamp == stamp { head = hit.head } else {
                head = autoreleasepool { TranscriptReader.head(of: path, headBytes: 64 << 10, tailBytes: 64 << 10) }
                heads[path] = (stamp, head)
            }
            guard let cwd = head.cwd, head.firstPrompt != nil || head.title != nil, !Self.isScratch(cwd) else { continue }
            if exists[cwd] == nil { exists[cwd] = fm.fileExists(atPath: cwd) }
            guard exists[cwd] == true else { continue }
            out.append(PastSession(sessionId: head.sessionId ?? f.url.deletingPathExtension().lastPathComponent, account: f.account,
                                   path: path, cwd: cwd, modified: f.mtime, startedAt: head.startedAt, sizeBytes: f.size,
                                   firstPrompt: head.firstPrompt, title: head.title, lastPrompt: head.lastPrompt))
        }
        heads = heads.filter { keep.contains($0.key) }
        return (out, dirsWithHistory)
    }
}
