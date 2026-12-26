import AppKit
import SQLite3

// The Activity index (spec 9a R13): daily rollups of all Claude Code use, across every account, kept in
// SQLite (system library) at ~/Library/Application Support/Mochi/activity.sqlite (or $MOCHI_ACTIVITY_DB).
//
// Sources, per account (~/.claude and ~/.claude-accounts/*):
// - Transcripts, projects/<encoded cwd>/<session>.jsonl and <session>/subagents/agent-*.jsonl. Lines used:
//   assistant: timestamp, sessionId, cwd, isSidechain, requestId, message.{id, model, usage{input_tokens,
//     output_tokens, cache_read_input_tokens, cache_creation_input_tokens}, content[] tool_use{id, name, input}}.
//     One line per content block, all sharing message.id/requestId and usage: tokens count once per
//     message, tools once per tool_use id. model "<synthetic>" is skipped.
//   user: uuid, isMeta, isSidechain, message.content (prompt text, or tool_result blocks), toolUseResult
//     {filePath, structuredPatch[].lines, type "create"|"update", content, oldString, newString}.
//   custom-title {customTitle}, ai-title {aiTitle}.
//   Subagent files carry the parent's sessionId, so their tokens land on the parent session.
// - stats-cache.json {dailyActivity[{date, messageCount, sessionCount, toolCallCount}],
//   dailyModelTokens[{date, tokensByModel{model: n}}], modelUsage, totalSessions, totalMessages, …}:
//   backfills days that have no transcripts (Claude Code deletes old ones).
// - history.jsonl {display, timestamp (ms), project, sessionId, pastedContents}: prompts and sessions for
//   those same backfilled days.
// - .claude.json {skillUsage{name: {usageCount, lastUsedAt}}, pluginUsage{name: {usageCount, lastUsedAt,
//   lastUsedNumStartups}}}: all-time skill and plugin counters.
//
// Cost: `start()` (call once at launch) does a background build the first time (reads every transcript
// once; ~2 GB here, see the R13 report), then only stats files that FSEvents reports and reads their
// appended bytes. Events are coalesced into at most one pass per 60 s (30 s while the Activity page is
// visible), on a utility-QoS queue. Nothing runs while no transcript changes. Memory: two SQLite
// connections and a small per-file table.
//
// Dedupe: a `seen` table of 64-bit hashes (message id + request id, tool_use ids, user line uuids), so
// re-reads, rewritten files and resumed/forked sessions that copy old lines never count twice.
// Days are local-timezone calendar days.

/// One day's numbers for the heatmap.
struct ActivityDay: Equatable {
    var tokens = TokenCounts()
    /// Tokens from stats-cache backfill, which has no input/output split.
    var unsplit = 0
    var messages = 0
    var sessions = 0
    var totalTokens: Int { tokens.total + unsplit }
}

struct ActivitySession: Equatable {
    var sessionId: String
    var account: String
    var project: String
    /// The session's own working directory (a worktree, say), for `claude --resume`.
    var cwd: String
    var firstPrompt: String?
    var title: String?
    var start: Date
    var end: Date
    var messages: Int
    var tokens: Int
    var models: [String]
}

struct ActivityCount: Equatable {
    var name: String
    var value: Int
    var sub = 0
}

struct ActivitySummary {
    var tokens = TokenCounts()
    var unsplit = 0
    var totalTokens: Int { tokens.total + unsplit }
    var sessions = 0
    var messages = 0
    var prompts = 0
    var activeMinutes = 0
    var currentStreak = 0
    var longestStreak = 0
    var linesAdded = 0
    var linesRemoved = 0
    var subagents = 0
    var toolCalls = 0
    var activeDays = 0
    /// value = tokens, sub = sessions.
    var byProject: [ActivityCount] = []
    var byAccount: [ActivityCount] = []
    var byModel: [(model: String, tokens: TokenCounts, unsplit: Int)] = []
    /// Week start "yyyy-MM-dd" → value = tokens, sub = sessions. Oldest first.
    var byWeek: [ActivityCount] = []
    var tools: [ActivityCount] = []
    var skills: [ActivityCount] = []
    var plugins: [ActivityCount] = []
    var mcpServers: [ActivityCount] = []
    /// .claude.json counters (all time, per account filter only).
    var skillCounters: [ActivityCount] = []
    var pluginCounters: [ActivityCount] = []
    var days: [String: ActivityDay] = [:]
    /// API-equivalent estimate in USD (see ActivityPrices).
    var costEstimate: Double = 0
    var costByModel: [ActivityCount] = []   // value = cents
}

struct ActivityFileEdit: Equatable {
    var path: String
    var edits: Int
    var added: Int
    var removed: Int
}

/// What Anthropic asks for on its API, in dollars per million tokens, by the model's exact version: a newer one is not
/// guessed from its family, its tokens are counted and its price is said to be missing. From
/// platform.claude.com/docs/en/about-claude/pricing on the day in `asOf`; look again when a model comes out.
///
/// Three things the index can't know, all of which make the sum a little too low: caches kept for an hour cost 2 times the
/// input instead of 1.25 (Claude Code uses both), Haiku 5.5 costs more for prompts over 100,000 tokens, and web searches cost
/// a cent each.
enum ActivityPrices {
    struct Price: Equatable { var input: Double; var output: Double; var cacheWrite: Double; var cacheRead: Double
        init(_ input: Double, _ output: Double, read: Double) { self.input = input; self.output = output; cacheWrite = input * 1.25; cacheRead = read }
    }
    static let asOf = "2026-12-26"
    /// By the name people read ("Opus 5.5"), in small letters.
    static let table: [String: Price] = [
        "fable 5.2": Price(8, 40, read: 0.20), "fable 5.1": Price(10, 50, read: 0.25), "fable 5": Price(10, 50, read: 1),
        "mythos 5.2": Price(8, 40, read: 0.20), "mythos 5.1": Price(10, 50, read: 0.25), "mythos 5": Price(10, 50, read: 1),
        "opus 5.6": Price(4, 20, read: 0.20), "opus 5.5": Price(4, 20, read: 0.20), "opus 5": Price(5, 25, read: 0.50),
        "opus 4.8": Price(5, 25, read: 0.50), "opus 4.7": Price(5, 25, read: 0.50), "opus 4.6": Price(5, 25, read: 0.50), "opus 4.5": Price(5, 25, read: 0.50),
        "opus 4.1": Price(15, 75, read: 1.50), "opus 4": Price(15, 75, read: 1.50),
        "sonnet 5.6": Price(2, 10, read: 0.10), "sonnet 5.5": Price(2, 10, read: 0.10), "sonnet 5": Price(2, 10, read: 0.20),
        "sonnet 4.6": Price(3, 15, read: 0.30), "sonnet 4.5": Price(3, 15, read: 0.30), "sonnet 4": Price(3, 15, read: 0.30),
        "haiku 5.5": Price(0.10, 0.50, read: 0.01), "haiku 4.5": Price(1, 5, read: 0.10),
    ]

    static func price(_ model: String) -> Price? {
        // "claude-opus-5-5[1m]", "us.anthropic.claude-opus-4-8": the same model
        var id = model.lowercased()
        if let cut = id.firstIndex(of: "[") { id = String(id[..<cut]) }
        if let r = id.range(of: "claude-") { id = String(id[r.lowerBound...]) }
        if let at = id.firstIndex(of: "@") { id = String(id[..<at]) }
        return table[ActivityFmt.model(id).lowercased()]
    }

    /// Nothing for a model whose price isn't known. Tokens Claude Code only kept a total of go by the input's price.
    static func cost(_ model: String, _ t: TokenCounts, unsplit: Int = 0) -> Double {
        guard let p = price(model) else { return 0 }
        return (Double(t.input + unsplit) * p.input + Double(t.output) * p.output + Double(t.cacheWrite) * p.cacheWrite + Double(t.cacheRead) * p.cacheRead) / 1_000_000
    }
}

final class ActivityIndex: @unchecked Sendable {
    static let shared = ActivityIndex()
    /// Posted on the main queue after every pass (userInfo["changed"]: Bool) and every few seconds during a
    /// big build (changed = true).
    static let didChange = Notification.Name("MochiActivityIndexDidChange")
    private static let schemaVersion: Int32 = 4

    let dbURL: URL
    private let queue = DispatchQueue(label: "mochi.activity.index", qos: .utility)
    private var db: OpaquePointer?            // writer, on `queue` only
    private var reader: OpaquePointer?        // readers, under readLock
    let readLock = NSLock()
    private let stateLock = NSLock()
    private var _progress: Double = 1
    private var _building = false
    private var _lastPass = PassStats()

    struct PassStats {
        var files = 0
        var bytes: Int64 = 0
        var seconds: Double = 0
        var at: Date?
    }

    /// 0…1 while the first (or a big) build runs; 1 otherwise.
    var progress: Double { stateLock.withLock { _progress } }
    var isBuilding: Bool { stateLock.withLock { _building } }
    var lastPass: PassStats { stateLock.withLock { _lastPass } }
    var dbSizeBytes: Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: dbURL.path)
        let wal = try? FileManager.default.attributesOfItem(atPath: dbURL.path + "-wal")
        return ((attrs?[.size] as? NSNumber)?.int64Value ?? 0) + ((wal?[.size] as? NSNumber)?.int64Value ?? 0)
    }

    // Main-thread state.
    private var watch: TranscriptWatch?
    private var pending = Set<String>()
    private var pendingAll = false
    private var passScheduled = false
    private var passRunning = false
    private var lastPassEnd = Date.distantPast
    private var running = false
    private var interest = 0
    private var lastProgressPost = Date.distantPast

    private let log = ProcessInfo.processInfo.environment["MOCHI_ACTIVITY_LOG"] != nil

    init() {
        if let p = ProcessInfo.processInfo.environment["MOCHI_ACTIVITY_DB"], !p.isEmpty {
            dbURL = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
        } else {
            dbURL = Paths.support.appendingPathComponent("activity.sqlite")
        }
    }
    /// Checks: an index and accounts of their own.
    init(db: URL, accounts: @escaping () -> [Account]) { dbURL = db; whose = accounts }
    private var whose: () -> [Account] = { AccountDiscovery.discover() }

    /// Only the installed app indexes and prunes, or a test given a scratch index to measure it (MOCHI_ACTIVITY_DB).
    /// The preview shows a copy (Paths.support), other test copies what their own folder has.
    static let runsHere = AppCopy.isInstalled || ProcessInfo.processInfo.environment["MOCHI_ACTIVITY_DB"] != nil

    // MARK: - Lifecycle (main thread)

    /// Starts the app-wide watcher and an initial pass (the full build the first time). Idempotent.
    @MainActor
    func start() {
        guard !running else { return }
        running = true
        let accounts = AccountDiscovery.discover()
        let paths = accounts.map { $0.dir.appendingPathComponent("projects").path }
        watch = TranscriptWatch(paths: paths, latency: 20) { [weak self] changed in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let changed { self.pending.formUnion(changed) } else { self.pendingAll = true }
                self.schedulePass()
            }
        }
        pendingAll = true
        lastPassEnd = .distantPast
        schedulePass()
    }

    /// Stops watching. The database stays; `start()` catches up from the stored offsets.
    @MainActor
    func stop() {
        running = false
        watch?.stop()
        watch = nil
    }

    /// The Activity page (or an embedding view) is visible: passes may run every 30 s instead of 60 s,
    /// and pending changes are picked up promptly.
    @MainActor
    func setInterest(_ on: Bool) {
        interest = max(0, interest + (on ? 1 : -1))
        if on { watch?.flush(); schedulePass() }
    }

    @MainActor
    private func schedulePass() {
        guard running, !passScheduled, !passRunning, pendingAll || !pending.isEmpty else { return }
        let interval: TimeInterval = interest > 0 ? 30 : 60
        let wait = max(0.5, lastPassEnd.addingTimeInterval(interval).timeIntervalSinceNow)
        passScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.passScheduled = false
                self.runPassNow()
            }
        }
    }

    @MainActor
    private func runPassNow() {
        guard running, !passRunning else { return }
        let only: Set<String>? = pendingAll ? nil : pending
        pending.removeAll()
        pendingAll = false
        passRunning = true
        queue.async { [weak self] in
            guard let self else { return }
            let changed = self.pass(only: only)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.passRunning = false
                    self.lastPassEnd = Date()
                    // Always posted so status text can update; userInfo["changed"] says whether rollups moved.
                    NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["changed": changed])
                    self.schedulePass()
                }
            }
        }
    }

    // MARK: - Database

    private func openWriter() -> Bool {
        if db != nil { return true }
        try? FileManager.default.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var h: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let h else { return false }
        sqlite3_busy_timeout(h, 3000)
        db = h
        let version: Int32 = {
            let v = SQLStmt(h, "PRAGMA user_version")
            return v.step() ? Int32(v.int(0)) : 0
        }()
        if version != Self.schemaVersion {
            for t in ["meta", "files", "seen", "rollup", "buckets", "tools", "sessions", "session_day", "file_edits", "counters"] {
                exec(h, "DROP TABLE IF EXISTS \(t)")
            }
        }
        exec(h, "PRAGMA secure_delete=ON")   // what is dropped here is also gone from the file
        exec(h, "PRAGMA journal_mode=WAL")
        exec(h, "PRAGMA synchronous=NORMAL")
        // V15: a checkpointed WAL is cut back to 1 MB instead of keeping its high-water size (see maintainDisk).
        exec(h, "PRAGMA journal_size_limit=1048576")
        exec(h, """
        CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT);
        CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY, account TEXT, size INTEGER, mtime REAL, offset INTEGER,
            session TEXT, project TEXT, last_model TEXT, is_sub INTEGER);
        CREATE TABLE IF NOT EXISTS seen(h INTEGER PRIMARY KEY);
        CREATE TABLE IF NOT EXISTS rollup(day TEXT, account TEXT, project TEXT, model TEXT, src INTEGER,
            input INTEGER DEFAULT 0, output INTEGER DEFAULT 0, cache_read INTEGER DEFAULT 0, cache_write INTEGER DEFAULT 0,
            unsplit INTEGER DEFAULT 0, messages INTEGER DEFAULT 0, prompts INTEGER DEFAULT 0, lines_added INTEGER DEFAULT 0,
            lines_removed INTEGER DEFAULT 0, subagents INTEGER DEFAULT 0, tool_calls INTEGER DEFAULT 0,
            PRIMARY KEY(day, account, project, model, src)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS buckets(day TEXT, account TEXT, project TEXT, model TEXT, b INTEGER,
            PRIMARY KEY(day, account, project, model, b)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS tools(day TEXT, account TEXT, project TEXT, model TEXT, kind TEXT, name TEXT, n INTEGER,
            PRIMARY KEY(day, account, project, model, kind, name)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS sessions(session TEXT, account TEXT, project TEXT, cwd TEXT, first_prompt TEXT, title TEXT,
            start REAL, end REAL, src INTEGER, PRIMARY KEY(session, account)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS session_day(day TEXT, account TEXT, session TEXT, project TEXT, models TEXT,
            start REAL, end REAL, messages INTEGER, tokens INTEGER, src INTEGER,
            PRIMARY KEY(day, account, session)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS file_edits(day TEXT, account TEXT, project TEXT, path TEXT, edits INTEGER,
            added INTEGER, removed INTEGER, PRIMARY KEY(day, account, project, path)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS counters(account TEXT, kind TEXT, name TEXT, n INTEGER, last_used REAL,
            PRIMARY KEY(account, kind, name)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS session_day_project ON session_day(project, day);
        """)
        exec(h, "PRAGMA user_version=\(Self.schemaVersion)")
        loadFileStates()
        forgotAt = meta(h, "forgot").flatMap(Double.init) ?? 0
        return true
    }

    /// The read connection, opened lazily. Call under readLock.
    func openReader() -> OpaquePointer? {
        if let reader { return reader }
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return nil }
        var h: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let h else { return nil }
        sqlite3_busy_timeout(h, 2000)
        // Schema may not exist yet if the writer hasn't run: check.
        let ready: Bool = {
            let s = SQLStmt(h, "SELECT count(*) FROM sqlite_master WHERE name='rollup'")
            return s.step() && s.int(0) > 0
        }()
        guard ready else { sqlite3_close(h); return nil }
        reader = h
        return h
    }

    @discardableResult
    private func exec(_ h: OpaquePointer, _ sql: String) -> Bool {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(h, sql, nil, nil, &err)
        if rc != SQLITE_OK, log { activityLog("activity sqlite:", err.map { String(cString: $0) } ?? "\(rc)", sql.prefix(80)) }
        if let err { sqlite3_free(err) }
        return rc == SQLITE_OK
    }

    // MARK: - Indexing (on `queue`)

    private struct FileState {
        var account = ""
        var size: Int64 = 0
        var mtime: Double = 0
        var offset: Int64 = 0
        var session = ""
        var project = ""
        var lastModel = ""
        var isSub = false
        var dirty = false
    }
    private var fileStates: [String: FileState] = [:]

    private func loadFileStates() {
        guard let db else { return }
        let s = SQLStmt(db, "SELECT path, account, size, mtime, offset, session, project, last_model, is_sub FROM files")
        while s.step() {
            fileStates[s.text(0)] = FileState(account: s.text(1), size: Int64(s.int(2)), mtime: s.double(3), offset: Int64(s.int(4)),
                                              session: s.text(5), project: s.text(6), lastModel: s.text(7), isSub: s.int(8) != 0)
        }
    }

    // Batch accumulators.
    private struct RollKey: Hashable { var day: String; var account: String; var project: String; var model: String }
    private struct Roll {
        var t = TokenCounts(), messages = 0, prompts = 0, added = 0, removed = 0, subagents = 0, toolCalls = 0
    }
    private struct BucketKey: Hashable { var k: RollKey; var b: Int }
    private struct ToolKey: Hashable { var k: RollKey; var kind: String; var name: String }
    private struct SDKey: Hashable { var day: String; var account: String; var session: String }
    private struct SD { var project = ""; var models = Set<String>(); var start = Double.infinity; var end = 0.0; var messages = 0; var tokens = 0 }
    private struct SKey: Hashable { var session: String; var account: String }
    private struct SS { var project = ""; var cwd: String?; var firstPrompt: String?; var title: String?; var start = Double.infinity; var end = 0.0 }
    private struct EKey: Hashable { var day: String; var account: String; var project: String; var path: String }
    private struct EE { var edits = 0, added = 0, removed = 0 }

    private var rolls: [RollKey: Roll] = [:]
    private var buckets = Set<BucketKey>()
    private var tools: [ToolKey: Int] = [:]
    private var sessDays: [SDKey: SD] = [:]
    private var sess: [SKey: SS] = [:]
    private var edits: [EKey: EE] = [:]
    private var seenStmt: SQLStmt?
    private var inTransaction = false
    private var batchChanged = false

    /// One pass: returns true when anything was added.
    private func pass(only: Set<String>?) -> Bool {
        guard openWriter(), let db else { return false }
        let t0 = Date()
        let accounts = whose()
        let fm = FileManager.default
        // Test-run projects (temp folders) whose transcripts are gone, deleted or in the Trash, lose their rows.
        let pruned = pruneMissing(db, accounts)

        struct Work { var path: String; var account: String; var size: Int64; var mtime: Double; var isSub: Bool }
        var work: [Work] = []
        for account in accounts {
            let root = account.dir.appendingPathComponent("projects").path
            if let only {
                let resolved = (root as NSString).resolvingSymlinksInPath
                for path in only where path.hasSuffix(".jsonl") {
                    let key: String
                    if path.hasPrefix(root + "/") { key = path }
                    else if path.hasPrefix(resolved + "/") { key = root + path.dropFirst(resolved.count) }
                    else { continue }
                    var st = stat()
                    guard stat(key, &st) == 0 else { continue }
                    work.append(Work(path: key, account: account.id, size: Int64(st.st_size),
                                     mtime: Double(st.st_mtimespec.tv_sec), isSub: key.contains("/subagents/")))
                }
            } else if let walker = fm.enumerator(atPath: root) {
                while let rel = walker.nextObject() as? String {
                    guard rel.hasSuffix(".jsonl") else { continue }
                    let key = root + "/" + rel
                    var st = stat()
                    guard stat(key, &st) == 0 else { continue }
                    work.append(Work(path: key, account: account.id, size: Int64(st.st_size),
                                     mtime: Double(st.st_mtimespec.tv_sec), isSub: rel.contains("/subagents/")))
                }
            }
        }
        // Only files that grew (or were rewritten).
        work = work.filter { w in
            guard let s = fileStates[w.path] else { return w.size > 0 }
            return w.size != s.offset
        }
        // Newest first, so a first build shows recent days early.
        work.sort { $0.mtime > $1.mtime }
        var total: Int64 = 0
        for w in work { total += max(0, w.size - (fileStates[w.path].map { $0.size > w.size ? 0 : $0.offset } ?? 0)) }
        let big = total > 48 << 20
        if big { setProgress(0, building: true) }

        var done: Int64 = 0
        var lastCommit = Date()
        var changed = false
        var bytesSinceCommit: Int64 = 0
        begin(db)
        for w in work {
            var st = fileStates[w.path] ?? FileState()
            st.account = w.account
            st.isSub = w.isSub
            if w.size < st.offset { st.offset = 0 }   // rewritten: the seen table keeps re-read lines from counting twice
            if st.project.isEmpty, w.isSub, let parent = Self.parentTranscript(w.path) {
                st.project = fileStates[parent]?.project ?? Self.headCwd(parent).map(Self.project) ?? ""
            }
            let before = st.offset
            ingest(path: w.path, state: &st)
            st.size = w.size
            st.mtime = w.mtime
            st.dirty = true
            fileStates[w.path] = st
            let read = st.offset - before
            done += read
            bytesSinceCommit += read
            if big { setProgress(total > 0 ? min(1, Double(done) / Double(total)) : 1, building: true) }
            if bytesSinceCommit > 96 << 20 || Date().timeIntervalSince(lastCommit) > 4 {
                if flush(db) { changed = true }
                commit(db)
                begin(db)
                bytesSinceCommit = 0
                lastCommit = Date()
                if big { postProgress() }
            }
        }
        if flush(db) { changed = true }
        if pruned { changed = true }
        if sideSources(db, accounts) { changed = true }
        if dropNames(db, accounts) { changed = true }
        commit(db)
        if big { setProgress(1, building: false) }
        maintainDisk(db)
        let secs = Date().timeIntervalSince(t0)
        stateLock.withLock { _lastPass = PassStats(files: work.count, bytes: done, seconds: secs, at: Date()) }
        if log {
            activityLog(String(format: "activity pass: %d files, %.1f MB, %.3f s, db %.1f MB%@", work.count, Double(done) / 1e6, secs,
                         Double(dbSizeBytes) / 1e6, only == nil ? " (full walk)" : ""))
        }
        return changed
    }

    // MARK: - Pruning test-run projects whose transcripts are gone (on `queue`)

    private static let tempRoots = ["/tmp", "/private/tmp", "/var/folders", "/private/var/folders"]
    /// A project key is the session's cwd, so a test run in a scratch folder is recognisable by its path.
    static func isTempProject(_ project: String) -> Bool {
        tempRoots.contains { project == $0 || project.hasPrefix($0 + "/") }
    }

    /// One stat per known transcript path (the `files` table, held in memory), at the start of every pass,
    /// so also on the first pass after launch. Only projects under a temp folder (test runs) are pruned,
    /// and only when none of their known transcripts exist any more (deleted, or moved to the Trash). Their
    /// rows are deleted by project key from rollup, buckets, tools, file_edits, session_day, sessions and
    /// files, so totals drop by exactly their share. Real projects keep their history after Claude Code
    /// cleans up their transcripts; there is no rebuild. `seen` holds bare line hashes with no project, so
    /// it stays (an entry only stops a transcript that no longer exists from counting twice). A missing
    /// account `projects` folder (unplugged disk) never prunes. Returns true when rows were removed.
    private func pruneMissing(_ db: OpaquePointer, _ accounts: [Account]) -> Bool {
        var rootOK: [String: Bool] = [:]
        for a in accounts {
            var st = stat()
            rootOK[a.id] = stat(a.dir.appendingPathComponent("projects").path, &st) == 0
        }
        var exist: [String: Bool] = [:]     // temp project -> some transcript still exists
        var st = stat()
        for (path, f) in fileStates where !f.project.isEmpty && Self.isTempProject(f.project) {
            let there = stat(path, &st) == 0 || rootOK[f.account] != true || !(errno == ENOENT || errno == ENOTDIR)
            exist[f.project] = (exist[f.project] ?? false) || there
        }
        let gone = exist.filter { !$0.value }.map(\.key)
        guard !gone.isEmpty else { return false }
        if log { activityLog("activity prune: \(gone.count) test-run projects with no transcripts left") }
        let goneSet = Set(gone)
        begin(db)
        for project in gone {
            for t in ["rollup", "buckets", "tools", "file_edits", "session_day", "sessions", "files"] {
                let d = SQLStmt(db, "DELETE FROM \(t) WHERE project=?")
                d.bind(1, project)
                _ = d.step()
            }
        }
        commit(db)
        fileStates = fileStates.filter { !goneSet.contains($0.value.project) }
        return true
    }

    // MARK: - What may be kept of a session's words (on `queue`)

    /// Nothing before this moment is counted or named again (`forget`).
    private var forgotAt = 0.0

    /// A session is named here by its title, or by the start of its first prompt while it has none: that is all Activity
    /// shows. Both go as soon as Claude Code's own file of the session is gone; the counts stay.
    private func dropNames(_ db: OpaquePointer, _ accounts: [Account]) -> Bool {
        var there: [String: Bool] = [:]     // account + session -> its file, or one of them, exists
        var st = stat(), rootOK: [String: Bool] = [:]
        for a in accounts { rootOK[a.id] = stat(a.dir.appendingPathComponent("projects").path, &st) == 0 }
        for (path, f) in fileStates where !f.isSub && !f.session.isEmpty {
            // An account whose folder can't be seen (another disk) says nothing about its files.
            there[f.account + "\0" + f.session, default: false] = there[f.account + "\0" + f.session] == true || rootOK[f.account] == false || stat(path, &st) == 0 || !(errno == ENOENT || errno == ENOTDIR)
        }
        begin(db)
        exec(db, "UPDATE sessions SET first_prompt=NULL WHERE first_prompt IS NOT NULL AND title IS NOT NULL AND title<>''")
        var n = sqlite3_changes(db)
        // Rows from before this rule are cut to the same length.
        exec(db, "UPDATE sessions SET first_prompt=substr(first_prompt, 1, 80) WHERE length(first_prompt) > 80")
        n += sqlite3_changes(db)
        var named: [(String, String)] = []
        let q = SQLStmt(db, "SELECT session, account FROM sessions WHERE first_prompt IS NOT NULL OR title IS NOT NULL")
        while q.step() { named.append((q.text(0), q.text(1))) }
        let u = SQLStmt(db, "UPDATE sessions SET first_prompt=NULL, title=NULL WHERE session=? AND account=?")
        for (s, a) in named where there[a + "\0" + s] != true && rootOK[a] != false {
            u.reset(); u.bind(1, s); u.bind(2, a); _ = u.step(); n += 1
        }
        return n > 0
    }

    /// Everything Activity has counted and named goes, and it starts again from now. The files Claude Code keeps aren't
    /// touched, and aren't read again from the start. `done`: false when it couldn't.
    func forget(_ done: @escaping @MainActor (Bool) -> Void) {
        queue.async { [self] in
            let ok = forgetNow()
            DispatchQueue.main.async { MainActor.assumeIsolated { done(ok); NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["changed": true]) } }
        }
    }
    private func forgetNow() -> Bool {
        guard openWriter(), let db else { return false }
        commit(db)
        let now = Date().timeIntervalSince1970
        var ok = exec(db, "BEGIN")
        for t in ["rollup", "buckets", "tools", "file_edits", "session_day", "sessions", "counters"] { ok = exec(db, "DELETE FROM \(t)") && ok }
        setMeta(db, "forgot", String(now))
        ok = exec(db, ok ? "COMMIT" : "ROLLBACK") && ok
        guard ok else { return false }
        forgotAt = now
        readLock.withLock { exec(db, "VACUUM"); exec(db, "PRAGMA wal_checkpoint(TRUNCATE)") }
        return true
    }

    // MARK: - Disk and memory caps (V15, spec 9b.8; on `queue`)

    /// Past this the oldest detail goes (see `maintainDisk`). The whole index was 2.5 MB after a full
    /// build of ~2 GB of transcripts, so this is years of heavy use.
    private static let capBytes = 16 << 20
    private var lastMaintenance = Date.distantPast

    /// After every pass:
    /// - the WAL is checkpointed into the database and truncated (it had grown to 4.1 MB, never
    ///   checkpointed, next to a 2.5 MB database). Under the read lock so no reader holds an old snapshot;
    ///   a few milliseconds for one pass's pages;
    /// - both connections hand back their page caches (SQLite keeps up to ~2 MB each otherwise).
    /// At most every 6 hours, a VACUUM when over a quarter of the file is free pages, and the cap: past
    /// `capBytes`, per-file edit counts older than 400 days are deleted (everything else stays, so only "files
    /// edited" for ranges reaching back past 400 days loses its oldest part). The five minutes stay too: they
    /// are 4 MB for a year of very full days, and without them the hours of all time would get fewer.
    /// The index is rebuildable, never the user's data.
    private func maintainDisk(_ db: OpaquePointer) {
        readLock.withLock {
            exec(db, "PRAGMA wal_checkpoint(TRUNCATE)")
            if let reader { sqlite3_db_release_memory(reader) }
        }
        sqlite3_db_release_memory(db)
        guard Date().timeIntervalSince(lastMaintenance) > 6 * 3600 else { return }
        lastMaintenance = Date()
        func pragma(_ name: String) -> Int { let s = SQLStmt(db, "PRAGMA \(name)"); return s.step() ? s.int(0) : 0 }
        let pages = pragma("page_count"), free = pragma("freelist_count")
        var vacuum = pages > 256 && free * 4 > pages
        if pages * pragma("page_size") > Self.capBytes {
            let cutoff = Self.dayString(Date().addingTimeInterval(-400 * 86400))
            exec(db, "DELETE FROM file_edits WHERE day < '\(cutoff)'")
            vacuum = true
        }
        guard vacuum else { return }
        readLock.withLock {
            exec(db, "VACUUM")
            exec(db, "PRAGMA wal_checkpoint(TRUNCATE)")
        }
        if log { activityLog(String(format: "activity vacuum: db %.1f MB", Double(dbSizeBytes) / 1e6)) }
    }

    private func setProgress(_ p: Double, building: Bool) {
        stateLock.withLock { _progress = p; _building = building }
    }

    private func postProgress() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["changed": true])
        }
    }

    private func begin(_ db: OpaquePointer) {
        if !inTransaction { exec(db, "BEGIN"); inTransaction = true }
    }

    private func commit(_ db: OpaquePointer) {
        if inTransaction { exec(db, "COMMIT"); inTransaction = false }
    }

    /// True when the hash was new (and is now recorded).
    private func firstSeen(_ key: String) -> Bool {
        guard let db else { return true }
        if seenStmt == nil { seenStmt = SQLStmt(db, "INSERT OR IGNORE INTO seen(h) VALUES(?)") }
        guard let s = seenStmt else { return true }
        var h: UInt64 = 0xcbf29ce484222325
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        s.reset()
        s.bind(1, Int64(bitPattern: h))
        _ = s.step()
        return sqlite3_changes(db) > 0
    }

    // MARK: transcript lines

    private static let skipPrefixes: [String] = ["{\"type\":\"api-request", "{\"type\":\"file-history",
                                                 "{\"type\":\"queue-operation\"", "{\"type\":\"atis-latch\"",
                                                 "{\"type\":\"attachment\"", "{\"type\":\"agent-name\"",
                                                 "{\"type\":\"mode\"", "{\"type\":\"permission-mode\"",
                                                 "{\"type\":\"last-prompt\"", "{\"type\":\"cost-state\""]

    private func ingest(path: String, state: inout FileState) {
        guard let fh = FileHandle(forReadingAtPath: path) else { return }
        defer { try? fh.close() }
        try? fh.seek(toOffset: UInt64(state.offset))
        var carry = Data()
        var offset = state.offset
        while true {
            let more: Bool = autoreleasepool {
                guard let chunk = try? fh.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
                var buf = carry
                buf.append(chunk)
                var consumed = 0
                buf.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    guard let base = raw.baseAddress else { return }
                    let n = raw.count
                    var start = 0
                    while start < n, let nl = memchr(base + start, 0x0A, n - start) {
                        let end = base.distance(to: UnsafeRawPointer(nl))
                        if end > start { line(UnsafeRawBufferPointer(start: base + start, count: end - start), &state) }
                        start = end + 1
                    }
                    consumed = start
                }
                offset += Int64(consumed)
                carry = consumed < buf.count ? buf.subdata(in: consumed..<buf.count) : Data()
                return true
            }
            if !more { break }
        }
        // A partial last line stays unread until its newline arrives.
        state.offset = offset
    }

    private func has(_ line: UnsafeRawBufferPointer, _ s: String) -> Bool {
        memmem(line.baseAddress, line.count, s, s.utf8.count) != nil
    }

    private func line(_ line: UnsafeRawBufferPointer, _ st: inout FileState) {
        guard let base = line.baseAddress else { return }
        for p in Self.skipPrefixes where line.count >= p.utf8.count && memcmp(base, p, p.utf8.count) == 0 { return }
        let isA = has(line, "\"type\":\"assistant\"")
        let isU = has(line, "\"type\":\"user\"")
        if !isA && !isU {
            guard has(line, "\"custom-title\"") || has(line, "\"ai-title\"") else { return }
        }
        // Tool results are big and only matter for edits.
        if isU && !isA && has(line, "\"tool_result\"") && !has(line, "\"structuredPatch\"") { return }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { return }
        if let s = o["sessionId"] as? String, !s.isEmpty, st.session.isEmpty { st.session = s }
        if st.project.isEmpty, let c = o["cwd"] as? String { st.project = Self.project(c) }
        switch o["type"] as? String {
        case "assistant": assistant(o, &st)
        case "user": user(o, &st)
        case "custom-title", "ai-title":
            guard !st.session.isEmpty else { return }
            let t = (o["customTitle"] as? String) ?? (o["aiTitle"] as? String)
            guard let t, !t.isEmpty else { return }
            let key = SKey(session: st.session, account: st.account)
            var s = sess[key] ?? SS()
            // A custom title wins over an AI one.
            if o["type"] as? String == "custom-title" || s.title == nil { s.title = Self.clip(t, 120) }
            sess[key] = s
            batchChanged = true
        default: break
        }
    }

    private func assistant(_ o: [String: Any], _ st: inout FileState) {
        guard let msg = o["message"] as? [String: Any], let model = msg["model"] as? String, model != "<synthetic>" else { return }
        guard let ts = Self.time(o["timestamp"]), ts.epoch >= forgotAt else { return }
        st.lastModel = model
        let session = (o["sessionId"] as? String) ?? st.session
        let project = st.project
        let rk = RollKey(day: ts.day, account: st.account, project: project, model: model)
        var counted = false
        if let u = msg["usage"] as? [String: Any] {
            let key = "m:\(msg["id"] as? String ?? ""):\(o["requestId"] as? String ?? "")"
            if key == "m::" || firstSeen(key) {
                func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
                let t = TokenCounts(input: n("input_tokens"), output: n("output_tokens"),
                                    cacheRead: n("cache_read_input_tokens"), cacheWrite: n("cache_creation_input_tokens"))
                var r = rolls[rk] ?? Roll()
                r.t = r.t + t
                r.messages += 1
                rolls[rk] = r
                counted = true
                touchSession(session, st, project: project, cwd: o["cwd"] as? String, day: ts.day, at: ts.epoch, model: model,
                             messages: 1, tokens: t.total)
            }
        }
        if counted { buckets.insert(BucketKey(k: rk, b: ts.bucket)) }
        guard let content = msg["content"] as? [[String: Any]] else { return }
        for c in content where c["type"] as? String == "tool_use" {
            guard let id = c["id"] as? String, let name = c["name"] as? String, firstSeen("t:" + id) else { continue }
            var r = rolls[rk] ?? Roll()
            r.toolCalls += 1
            if name == "Agent" || name == "Task" { r.subagents += 1 }
            rolls[rk] = r
            batchChanged = true
            if name.hasPrefix("mcp__") {
                let parts = name.dropFirst(5).components(separatedBy: "__")
                let server = parts.first ?? name
                tools[ToolKey(k: rk, kind: "tool", name: "mcp__" + server), default: 0] += 1
                tools[ToolKey(k: rk, kind: "mcp", name: server), default: 0] += 1
                if server.hasPrefix("plugin_") {
                    // mcp__plugin_<plugin>_<server>__tool
                    let rest = server.dropFirst(7)
                    let plugin = rest.split(separator: "_").first.map(String.init) ?? String(rest)
                    tools[ToolKey(k: rk, kind: "plugin", name: plugin), default: 0] += 1
                }
            } else {
                tools[ToolKey(k: rk, kind: "tool", name: name), default: 0] += 1
            }
            if name == "Skill", let skill = (c["input"] as? [String: Any])?["skill"] as? String, !skill.isEmpty {
                tools[ToolKey(k: rk, kind: "skill", name: skill), default: 0] += 1
                if let colon = skill.firstIndex(of: ":") {
                    tools[ToolKey(k: rk, kind: "plugin", name: String(skill[..<colon])), default: 0] += 1
                }
            }
        }
    }

    private func user(_ o: [String: Any], _ st: inout FileState) {
        guard let ts = Self.time(o["timestamp"]), ts.epoch >= forgotAt else { return }
        if let uuid = o["uuid"] as? String, !firstSeen("u:" + uuid) { return }
        let session = (o["sessionId"] as? String) ?? st.session
        let project = st.project
        let rk = RollKey(day: ts.day, account: st.account, project: project, model: st.lastModel)
        if let r = o["toolUseResult"] as? [String: Any], let path = r["filePath"] as? String,
           r["structuredPatch"] != nil || r["type"] as? String == "create" {
            var added = 0, removed = 0
            if let patch = r["structuredPatch"] as? [[String: Any]], !patch.isEmpty {
                for hunk in patch {
                    for l in hunk["lines"] as? [String] ?? [] {
                        if l.hasPrefix("+") { added += 1 } else if l.hasPrefix("-") { removed += 1 }
                    }
                }
            } else if r["type"] as? String == "create", let content = r["content"] as? String {
                added = Self.lineCount(content)
            } else if let new = r["newString"] as? String {
                added = Self.lineCount(new)
                removed = Self.lineCount(r["oldString"] as? String ?? "")
            }
            var roll = rolls[rk] ?? Roll()
            roll.added += added
            roll.removed += removed
            rolls[rk] = roll
            var e = edits[EKey(day: ts.day, account: st.account, project: project, path: path)] ?? EE()
            e.edits += 1
            e.added += added
            e.removed += removed
            edits[EKey(day: ts.day, account: st.account, project: project, path: path)] = e
            batchChanged = true
            return
        }
        guard o["isSidechain"] as? Bool != true, o["isMeta"] as? Bool != true,
              let msg = o["message"] as? [String: Any] else { return }
        let text: String?
        if let s = msg["content"] as? String { text = s }
        else if let arr = msg["content"] as? [[String: Any]] {
            if arr.contains(where: { $0["type"] as? String == "tool_result" }) { return }
            text = arr.first { $0["type"] as? String == "text" }?["text"] as? String
        } else { text = nil }
        guard let text, !text.isEmpty, !text.hasPrefix("<") else { return }
        var roll = rolls[rk] ?? Roll()
        roll.prompts += 1
        rolls[rk] = roll
        buckets.insert(BucketKey(k: rk, b: ts.bucket))
        touchSession(session, st, project: project, cwd: o["cwd"] as? String, day: ts.day, at: ts.epoch, model: nil, messages: 1, tokens: 0,
                     prompt: st.isSub ? nil : text)
    }

    private func touchSession(_ session: String, _ st: FileState, project: String, cwd: String?, day: String, at: Double, model: String?,
                              messages: Int, tokens: Int, prompt: String? = nil) {
        guard !session.isEmpty else { return }
        batchChanged = true
        let dk = SDKey(day: day, account: st.account, session: session)
        var d = sessDays[dk] ?? SD()
        if d.project.isEmpty || !st.isSub { d.project = project }
        if let model { d.models.insert(model) }
        d.start = min(d.start, at)
        d.end = max(d.end, at)
        d.messages += messages
        d.tokens += tokens
        sessDays[dk] = d
        let sk = SKey(session: session, account: st.account)
        var s = sess[sk] ?? SS()
        if s.project.isEmpty || !st.isSub { s.project = project }
        if !st.isSub, let cwd, s.cwd == nil { s.cwd = cwd }
        if s.firstPrompt == nil, let prompt { s.firstPrompt = Self.clip(prompt, 80) }
        s.start = min(s.start, at)
        s.end = max(s.end, at)
        sess[sk] = s
    }

    /// Writes the batch accumulators and file offsets. Returns true when anything changed.
    private func flush(_ db: OpaquePointer) -> Bool {
        let changed = batchChanged || !rolls.isEmpty
        if !rolls.isEmpty {
            let s = SQLStmt(db, """
            INSERT INTO rollup(day, account, project, model, src, input, output, cache_read, cache_write, messages, prompts,
                lines_added, lines_removed, subagents, tool_calls) VALUES(?,?,?,?,0,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(day, account, project, model, src) DO UPDATE SET input=input+excluded.input, output=output+excluded.output,
                cache_read=cache_read+excluded.cache_read, cache_write=cache_write+excluded.cache_write,
                messages=messages+excluded.messages, prompts=prompts+excluded.prompts, lines_added=lines_added+excluded.lines_added,
                lines_removed=lines_removed+excluded.lines_removed, subagents=subagents+excluded.subagents,
                tool_calls=tool_calls+excluded.tool_calls
            """)
            for (k, r) in rolls {
                s.reset()
                s.bind(1, k.day); s.bind(2, k.account); s.bind(3, k.project); s.bind(4, k.model)
                s.bind(5, r.t.input); s.bind(6, r.t.output); s.bind(7, r.t.cacheRead); s.bind(8, r.t.cacheWrite)
                s.bind(9, r.messages); s.bind(10, r.prompts); s.bind(11, r.added); s.bind(12, r.removed)
                s.bind(13, r.subagents); s.bind(14, r.toolCalls)
                _ = s.step()
            }
        }
        if !buckets.isEmpty {
            let s = SQLStmt(db, "INSERT OR IGNORE INTO buckets(day, account, project, model, b) VALUES(?,?,?,?,?)")
            for b in buckets {
                s.reset()
                s.bind(1, b.k.day); s.bind(2, b.k.account); s.bind(3, b.k.project); s.bind(4, b.k.model); s.bind(5, b.b)
                _ = s.step()
            }
        }
        if !tools.isEmpty {
            let s = SQLStmt(db, """
            INSERT INTO tools(day, account, project, model, kind, name, n) VALUES(?,?,?,?,?,?,?)
            ON CONFLICT(day, account, project, model, kind, name) DO UPDATE SET n=n+excluded.n
            """)
            for (k, n) in tools {
                s.reset()
                s.bind(1, k.k.day); s.bind(2, k.k.account); s.bind(3, k.k.project); s.bind(4, k.k.model)
                s.bind(5, k.kind); s.bind(6, k.name); s.bind(7, n)
                _ = s.step()
            }
        }
        if !sessDays.isEmpty {
            let s = SQLStmt(db, """
            INSERT INTO session_day(day, account, session, project, models, start, end, messages, tokens, src)
            VALUES(?,?,?,?,?,?,?,?,?,0)
            ON CONFLICT(day, account, session) DO UPDATE SET
                project=CASE WHEN excluded.project<>'' THEN excluded.project ELSE project END,
                models=CASE WHEN excluded.models='' OR instr(models, excluded.models)>0 THEN models
                            WHEN models='' THEN excluded.models ELSE models || substr(excluded.models, 2) END,
                start=min(start, excluded.start), end=max(end, excluded.end),
                messages=messages+excluded.messages, tokens=tokens+excluded.tokens
            """)
            for (k, d) in sessDays {
                // One row per model so the instr() merge stays exact; counts ride on the first.
                let models = d.models.isEmpty ? [""] : Array(d.models)
                for (i, m) in models.enumerated() {
                    s.reset()
                    s.bind(1, k.day); s.bind(2, k.account); s.bind(3, k.session); s.bind(4, d.project)
                    s.bind(5, m.isEmpty ? "" : ",\(m),")
                    s.bind(6, d.start.isFinite ? d.start : d.end); s.bind(7, d.end)
                    s.bind(8, i == 0 ? d.messages : 0); s.bind(9, i == 0 ? d.tokens : 0)
                    _ = s.step()
                }
            }
        }
        if !sess.isEmpty {
            let s = SQLStmt(db, """
            INSERT INTO sessions(session, account, project, cwd, first_prompt, title, start, end, src) VALUES(?,?,?,?,?,?,?,?,0)
            ON CONFLICT(session, account) DO UPDATE SET
                project=CASE WHEN project='' OR project IS NULL THEN excluded.project ELSE project END,
                cwd=COALESCE(cwd, excluded.cwd),
                first_prompt=COALESCE(first_prompt, excluded.first_prompt), title=COALESCE(excluded.title, title),
                start=min(start, excluded.start), end=max(end, excluded.end), src=0
            """)
            for (k, v) in sess {
                s.reset()
                s.bind(1, k.session); s.bind(2, k.account); s.bind(3, v.project); s.bindOpt(4, v.cwd)
                s.bindOpt(5, v.firstPrompt); s.bindOpt(6, v.title)
                s.bind(7, v.start.isFinite ? v.start : (v.end > 0 ? v.end : 1e12)); s.bind(8, v.end)
                _ = s.step()
            }
        }
        if !edits.isEmpty {
            let s = SQLStmt(db, """
            INSERT INTO file_edits(day, account, project, path, edits, added, removed) VALUES(?,?,?,?,?,?,?)
            ON CONFLICT(day, account, project, path) DO UPDATE SET edits=edits+excluded.edits,
                added=added+excluded.added, removed=removed+excluded.removed
            """)
            for (k, e) in edits {
                s.reset()
                s.bind(1, k.day); s.bind(2, k.account); s.bind(3, k.project); s.bind(4, k.path)
                s.bind(5, e.edits); s.bind(6, e.added); s.bind(7, e.removed)
                _ = s.step()
            }
        }
        let dirty = fileStates.filter { $0.value.dirty }
        if !dirty.isEmpty {
            let s = SQLStmt(db, """
            INSERT OR REPLACE INTO files(path, account, size, mtime, offset, session, project, last_model, is_sub)
            VALUES(?,?,?,?,?,?,?,?,?)
            """)
            for (path, f) in dirty {
                s.reset()
                s.bind(1, path); s.bind(2, f.account); s.bind(3, Int(f.size)); s.bind(4, f.mtime); s.bind(5, Int(f.offset))
                s.bind(6, f.session); s.bind(7, f.project); s.bind(8, f.lastModel); s.bind(9, f.isSub ? 1 : 0)
                _ = s.step()
                fileStates[path]?.dirty = false
            }
        }
        rolls.removeAll(keepingCapacity: true)
        buckets.removeAll(keepingCapacity: true)
        tools.removeAll(keepingCapacity: true)
        sessDays.removeAll(keepingCapacity: true)
        sess.removeAll(keepingCapacity: true)
        edits.removeAll(keepingCapacity: true)
        batchChanged = false
        return changed
    }

    // MARK: side sources: stats-cache.json, history.jsonl, .claude.json

    private func meta(_ db: OpaquePointer, _ k: String) -> String? {
        let s = SQLStmt(db, "SELECT v FROM meta WHERE k=?")
        s.bind(1, k)
        return s.step() ? s.text(0) : nil
    }

    private func setMeta(_ db: OpaquePointer, _ k: String, _ v: String) {
        let s = SQLStmt(db, "INSERT OR REPLACE INTO meta(k, v) VALUES(?, ?)")
        s.bind(1, k); s.bind(2, v)
        _ = s.step()
    }

    private func stamp(_ path: String) -> String {
        var st = stat()
        guard stat(path, &st) == 0 else { return "" }
        return "\(st.st_size):\(st.st_mtimespec.tv_sec)"
    }

    /// Backfill and counters, redone per account only when one of its files changed (or transcript days
    /// were added, which can retire backfilled days).
    private func sideSources(_ db: OpaquePointer, _ accounts: [Account]) -> Bool {
        var changed = false
        for a in accounts {
            let stats = a.dir.appendingPathComponent("stats-cache.json").path
            let history = a.dir.appendingPathComponent("history.jsonl").path
            let dayCount: Int = {
                let s = SQLStmt(db, "SELECT count(DISTINCT day) FROM rollup WHERE account=? AND src=0")
                s.bind(1, a.id)
                return s.step() ? s.int(0) : 0
            }()
            let backfillStamp = stamp(stats) + "|" + stamp(history) + "|\(dayCount)"
            // What Claude Code counted before the person had it forgotten stays forgotten.
            if forgotAt == 0, meta(db, "backfill:" + a.id) != backfillStamp {
                backfill(db, a, stats: stats, history: history)
                setMeta(db, "backfill:" + a.id, backfillStamp)
                changed = true
            }
            let cfg = a.configFile.path
            let cfgStamp = stamp(cfg)
            if meta(db, "counters:" + a.id) != cfgStamp {
                counters(db, a, config: cfg)
                setMeta(db, "counters:" + a.id, cfgStamp)
                changed = true
            }
        }
        return changed
    }

    private func backfill(_ db: OpaquePointer, _ a: Account, stats: String, history: String) {
        var known = Set<String>()
        let q = SQLStmt(db, "SELECT DISTINCT day FROM rollup WHERE account=? AND src=0")
        q.bind(1, a.id)
        while q.step() { known.insert(q.text(0)) }
        for t in ["rollup", "session_day", "sessions"] {
            let d = SQLStmt(db, "DELETE FROM \(t) WHERE account=? AND src=1")
            d.bind(1, a.id)
            _ = d.step()
        }
        let ins = SQLStmt(db, """
        INSERT INTO rollup(day, account, project, model, src, unsplit, messages, prompts) VALUES(?,?,?,?,1,?,?,?)
        ON CONFLICT(day, account, project, model, src) DO UPDATE SET unsplit=unsplit+excluded.unsplit,
            messages=messages+excluded.messages, prompts=prompts+excluded.prompts
        """)
        func add(_ day: String, _ project: String, _ model: String, unsplit: Int, messages: Int, prompts: Int) {
            ins.reset()
            ins.bind(1, day); ins.bind(2, a.id); ins.bind(3, project); ins.bind(4, model)
            ins.bind(5, unsplit); ins.bind(6, messages); ins.bind(7, prompts)
            _ = ins.step()
        }
        // The stats cache's dates are already local days.
        var statsDays = Set<String>()
        if let data = FileManager.default.contents(atPath: stats),
           let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            for d in o["dailyModelTokens"] as? [[String: Any]] ?? [] {
                guard let day = d["date"] as? String, !known.contains(day) else { continue }
                for (model, n) in d["tokensByModel"] as? [String: Any] ?? [:] {
                    add(day, "", model, unsplit: (n as? NSNumber)?.intValue ?? 0, messages: 0, prompts: 0)
                }
            }
            for d in o["dailyActivity"] as? [[String: Any]] ?? [] {
                guard let day = d["date"] as? String, !known.contains(day) else { continue }
                statsDays.insert(day)
                add(day, "", "", unsplit: 0, messages: (d["messageCount"] as? NSNumber)?.intValue ?? 0, prompts: 0)
            }
        }
        guard let fh = FileHandle(forReadingAtPath: history), let data = try? fh.readToEnd() else { return }
        try? fh.close()
        let sd = SQLStmt(db, """
        INSERT INTO session_day(day, account, session, project, models, start, end, messages, tokens, src)
        VALUES(?,?,?,?,'',?,?,1,0,1)
        ON CONFLICT(day, account, session) DO UPDATE SET start=min(start, excluded.start), end=max(end, excluded.end),
            messages=messages+1
        """)
        let ss = SQLStmt(db, """
        INSERT INTO sessions(session, account, project, cwd, first_prompt, title, start, end, src) VALUES(?,?,?,?,?,NULL,?,?,1)
        ON CONFLICT(session, account) DO UPDATE SET start=min(start, excluded.start), end=max(end, excluded.end)
        """)
        let bk = SQLStmt(db, "INSERT OR IGNORE INTO buckets(day, account, project, model, b) VALUES(?,?,?,'',?)")
        for lineSub in data.split(separator: 0x0A) {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(lineSub))) as? [String: Any],
                  let ms = (o["timestamp"] as? NSNumber)?.doubleValue else { continue }
            let t = Self.local(ms / 1000)
            guard !known.contains(t.day) else { continue }
            let project = (o["project"] as? String).map(Self.project) ?? ""
            if Self.isTempProject(project) { continue }   // test runs: pruned from the index, not re-added from history
            if !statsDays.contains(t.day) { add(t.day, project, "", unsplit: 0, messages: 0, prompts: 1) }
            bk.reset(); bk.bind(1, t.day); bk.bind(2, a.id); bk.bind(3, project); bk.bind(4, t.bucket); _ = bk.step()
            guard let session = o["sessionId"] as? String, !session.isEmpty else { continue }
            sd.reset()
            sd.bind(1, t.day); sd.bind(2, a.id); sd.bind(3, session); sd.bind(4, project); sd.bind(5, t.epoch); sd.bind(6, t.epoch)
            _ = sd.step()
            ss.reset()
            ss.bind(1, session); ss.bind(2, a.id); ss.bind(3, project); ss.bindOpt(4, o["project"] as? String)
            ss.bindOpt(5, nil); ss.bind(6, t.epoch); ss.bind(7, t.epoch)     // named by its own file, while there is one
            _ = ss.step()
        }
    }

    private func counters(_ db: OpaquePointer, _ a: Account, config: String) {
        let d = SQLStmt(db, "DELETE FROM counters WHERE account=?")
        d.bind(1, a.id)
        _ = d.step()
        guard let data = FileManager.default.contents(atPath: config),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let s = SQLStmt(db, "INSERT OR REPLACE INTO counters(account, kind, name, n, last_used) VALUES(?,?,?,?,?)")
        for (kind, key) in [("skill", "skillUsage"), ("plugin", "pluginUsage")] {
            for (name, v) in o[key] as? [String: Any] ?? [:] {
                guard let v = v as? [String: Any] else { continue }
                s.reset()
                s.bind(1, a.id); s.bind(2, kind); s.bind(3, name)
                s.bind(4, (v["usageCount"] as? NSNumber)?.intValue ?? 0)
                s.bind(5, ((v["lastUsedAt"] as? NSNumber)?.doubleValue ?? 0) / 1000)
                _ = s.step()
            }
        }
    }

    // MARK: helpers

    /// <dir>/<session>/subagents/agent-x.jsonl → <dir>/<session>.jsonl.
    static func parentTranscript(_ path: String) -> String? {
        guard let r = path.range(of: "/subagents/", options: .backwards) else { return nil }
        return String(path[..<r.lowerBound]) + ".jsonl"
    }

    /// The first "cwd" in a transcript's first 64 KB.
    static func headCwd(_ path: String) -> String? {
        guard let fh = FileHandle(forReadingAtPath: path), let head = try? fh.read(upToCount: 64 << 10) else { return nil }
        try? fh.close()
        let text = String(decoding: head, as: UTF8.self)
        guard let r = text.range(of: #""cwd":"([^"]+)""#, options: .regularExpression) else { return nil }
        return String(text[r].dropFirst(7).dropLast())
    }

    /// Worktrees count toward their repository.
    static func project(_ cwd: String) -> String {
        for marker in ["/.claude/worktrees/", "/.git/worktrees/"] {
            if let r = cwd.range(of: marker) { return String(cwd[..<r.lowerBound]) }
        }
        return cwd
    }

    static func clip(_ s: String, _ n: Int) -> String {
        let one = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return one.count > n ? String(one.prefix(n - 1)) + "…" : one
    }

    static func lineCount(_ s: String) -> Int {
        guard !s.isEmpty else { return 0 }
        var n = 0
        for b in s.utf8 where b == 0x0A { n += 1 }
        return n + (s.utf8.last == 0x0A ? 0 : 1)
    }

    struct LocalTime { var epoch: Double; var day: String; var bucket: Int }

    private static let tzLock = NSLock()
    nonisolated(unsafe) private static var offsetCache: [Int: Int] = [:]
    nonisolated(unsafe) private static var dayNames: [Int: String] = [:]

    /// Epoch seconds → local day and 5-minute bucket.
    static func local(_ epoch: Double) -> LocalTime {
        let hour = Int(floor(epoch / 3600))
        tzLock.lock()
        defer { tzLock.unlock() }
        let off: Int
        if let o = offsetCache[hour] { off = o } else {
            off = TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: epoch))
            offsetCache[hour] = off
        }
        let localSecs = Int(floor(epoch)) + off
        let dayNum = Int(floor(Double(localSecs) / 86400))
        let day: String
        if let d = dayNames[dayNum] { day = d } else {
            day = civilString(dayNum)
            dayNames[dayNum] = day
        }
        let secOfDay = localSecs - dayNum * 86400
        return LocalTime(epoch: epoch, day: day, bucket: secOfDay / 300)
    }

    /// "2026-10-07T13:37:37.920Z" → local time, without a date formatter.
    static func time(_ v: Any?) -> LocalTime? {
        guard let s = v as? String else { return nil }
        let u = Array(s.utf8.prefix(19))
        guard u.count == 19 else { return nil }
        func num(_ a: Int, _ b: Int) -> Int? {
            var n = 0
            for i in a..<b { let c = Int(u[i]) - 48; guard c >= 0, c <= 9 else { return nil }; n = n * 10 + c }
            return n
        }
        guard let y = num(0, 4), let mo = num(5, 7), let d = num(8, 10), let h = num(11, 13), let mi = num(14, 16),
              let se = num(17, 19) else { return nil }
        // Timestamps are UTC ("Z"); anything else falls back to the formatter.
        if !s.hasSuffix("Z") {
            guard let date = ISO8601DateFormatter().date(from: s) else { return nil }
            return local(date.timeIntervalSince1970)
        }
        let days = daysFromCivil(y, mo, d)
        return local(Double(days * 86400 + h * 3600 + mi * 60 + se))
    }

    static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    static func civilString(_ z0: Int) -> String {
        let z = z0 + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// Local "yyyy-MM-dd" for a date.
    static func dayString(_ date: Date) -> String { local(date.timeIntervalSince1970).day }

    /// Local midnight for a "yyyy-MM-dd".
    static func date(ofDay day: String) -> Date? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    // MARK: - Queries (any thread; fast, rollups only)

    struct Where {
        var sql = ""
        var args: [String] = []
    }

    /// `alias.` columns: day, account, project, model (model only when `model` is true).
    func whereClause(_ f: ActivityFilter?, model: Bool = true, modelsLike: Bool = false, defaultFrom: String? = nil,
                             project: Bool = true) -> Where {
        var w = Where()
        var parts: [String] = []
        if let a = f?.accountId { parts.append("account=?"); w.args.append(a) }
        if project, let p = f?.projectPath { parts.append("project=?"); w.args.append(p) }
        if let m = f?.model {
            if modelsLike { parts.append("instr(models, ?)>0"); w.args.append(",\(m),") }
            else if model { parts.append("model=?"); w.args.append(m) }
        }
        if let from = f?.from.map(Self.dayString) ?? defaultFrom { parts.append("day>=?"); w.args.append(from) }
        if let to = f?.to.map(Self.dayString) { parts.append("day<=?"); w.args.append(to) }
        w.sql = parts.isEmpty ? "" : " WHERE " + parts.joined(separator: " AND ")
        return w
    }

    func query(_ sql: String, _ w: Where, _ row: (SQLStmt) -> Void) {
        readLock.lock()
        defer { readLock.unlock() }
        guard let h = openReader() else { return }
        let s = SQLStmt(h, sql)
        for (i, a) in w.args.enumerated() { s.bind(Int32(i + 1), a) }
        while s.step() { row(s) }
    }

    /// Per-day numbers for the heatmap: the last 53 weeks unless the filter has a start.
    func days(filter: ActivityFilter?) -> [String: ActivityDay] {
        let from = Self.dayString(Date().addingTimeInterval(-372 * 86400))
        var out: [String: ActivityDay] = [:]
        let w = whereClause(filter, defaultFrom: from)
        query("""
        SELECT day, SUM(input), SUM(output), SUM(cache_read), SUM(cache_write), SUM(unsplit), SUM(messages + prompts)
        FROM rollup\(w.sql) GROUP BY day
        """, w) { s in
            out[s.text(0)] = ActivityDay(tokens: TokenCounts(input: s.int(1), output: s.int(2), cacheRead: s.int(3), cacheWrite: s.int(4)),
                                         unsplit: s.int(5), messages: s.int(6), sessions: 0)
        }
        let ws = whereClause(filter, modelsLike: true, defaultFrom: from)
        query("SELECT day, COUNT(*) FROM session_day\(ws.sql) GROUP BY day", ws) { s in
            out[s.text(0), default: ActivityDay()].sessions = s.int(1)
        }
        return out
    }

    /// False once SQLite has said that the file is damaged or can't be read.
    var isSound: Bool {
        readLock.withLock {
            guard let h = reader else {
                var probe: OpaquePointer?
                defer { sqlite3_close(probe) }
                guard sqlite3_open_v2(dbURL.path, &probe, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return false }
                return sqlite3_exec(probe, "SELECT count(*) FROM sqlite_master", nil, nil, nil) == SQLITE_OK
            }
            return ![SQLITE_CORRUPT, SQLITE_NOTADB, SQLITE_IOERR].contains(sqlite3_errcode(h) & 0xff)
        }
    }

    /// Everything the overview needs, from rollups.
    func summary(filter: ActivityFilter?) -> ActivitySummary {
        var r = ActivitySummary()
        let w = whereClause(filter)
        query("""
        SELECT SUM(input), SUM(output), SUM(cache_read), SUM(cache_write), SUM(unsplit), SUM(messages), SUM(prompts),
               SUM(lines_added), SUM(lines_removed), SUM(subagents), SUM(tool_calls) FROM rollup\(w.sql)
        """, w) { s in
            r.tokens = TokenCounts(input: s.int(0), output: s.int(1), cacheRead: s.int(2), cacheWrite: s.int(3))
            r.unsplit = s.int(4)
            r.messages = s.int(5) + s.int(6)
            r.prompts = s.int(6)
            r.linesAdded = s.int(7); r.linesRemoved = s.int(8); r.subagents = s.int(9); r.toolCalls = s.int(10)
        }
        let ws = whereClause(filter, modelsLike: true)
        query("SELECT COUNT(DISTINCT account || '/' || session) FROM session_day\(ws.sql)", ws) { r.sessions = $0.int(0) }
        query("SELECT COUNT(*) FROM (SELECT DISTINCT day, b FROM buckets\(w.sql))", w) { r.activeMinutes = $0.int(0) * 5 }

        // Days (whole range of the filter, for streaks and weeks).
        var days: [String: ActivityDay] = [:]
        query("""
        SELECT day, SUM(input), SUM(output), SUM(cache_read), SUM(cache_write), SUM(unsplit), SUM(messages + prompts)
        FROM rollup\(w.sql) GROUP BY day
        """, w) { s in
            days[s.text(0)] = ActivityDay(tokens: TokenCounts(input: s.int(1), output: s.int(2), cacheRead: s.int(3), cacheWrite: s.int(4)),
                                          unsplit: s.int(5), messages: s.int(6), sessions: 0)
        }
        query("SELECT day, COUNT(*) FROM session_day\(ws.sql) GROUP BY day", ws) { s in
            days[s.text(0), default: ActivityDay()].sessions = s.int(1)
        }
        r.days = days
        let active = Set(days.filter { $0.value.messages > 0 || $0.value.totalTokens > 0 }.keys)
        r.activeDays = active.count
        (r.currentStreak, r.longestStreak) = Self.streaks(active)
        r.byWeek = Self.weeks(days, from: filter?.from, to: filter?.to)

        query("""
        SELECT project, SUM(input + output + cache_read + cache_write + unsplit) AS t FROM rollup\(w.sql)
        GROUP BY project ORDER BY t DESC LIMIT 40
        """, w) { s in r.byProject.append(ActivityCount(name: s.text(0), value: s.int(1))) }
        var projSessions: [String: Int] = [:]
        query("SELECT project, COUNT(DISTINCT account || '/' || session) FROM session_day\(ws.sql) GROUP BY project", ws) { s in
            projSessions[s.text(0)] = s.int(1)
        }
        for i in r.byProject.indices { r.byProject[i].sub = projSessions[r.byProject[i].name] ?? 0 }
        r.byProject.removeAll { $0.value == 0 && $0.sub == 0 }

        query("""
        SELECT account, SUM(input + output + cache_read + cache_write + unsplit) AS t FROM rollup\(w.sql)
        GROUP BY account ORDER BY t DESC
        """, w) { s in r.byAccount.append(ActivityCount(name: s.text(0), value: s.int(1))) }
        var accSessions: [String: Int] = [:]
        query("SELECT account, COUNT(DISTINCT session) FROM session_day\(ws.sql) GROUP BY account", ws) { s in
            accSessions[s.text(0)] = s.int(1)
        }
        for i in r.byAccount.indices { r.byAccount[i].sub = accSessions[r.byAccount[i].name] ?? 0 }

        query("""
        SELECT model, SUM(input), SUM(output), SUM(cache_read), SUM(cache_write), SUM(unsplit) FROM rollup\(w.sql)
        GROUP BY model
        """, w) { s in
            let t = TokenCounts(input: s.int(1), output: s.int(2), cacheRead: s.int(3), cacheWrite: s.int(4))
            guard t.total + s.int(5) > 0 else { return }
            r.byModel.append((s.text(0), t, s.int(5)))
        }
        r.byModel.sort { $0.tokens.total + $0.unsplit > $1.tokens.total + $1.unsplit }
        for m in r.byModel {
            let c = ActivityPrices.cost(m.model, m.tokens, unsplit: m.unsplit)
            r.costEstimate += c
            r.costByModel.append(ActivityCount(name: m.model, value: Int((c * 100).rounded())))
        }

        query("SELECT kind, name, SUM(n) AS c FROM tools\(w.sql) GROUP BY kind, name ORDER BY c DESC", w) { s in
            let c = ActivityCount(name: s.text(1), value: s.int(2))
            switch s.text(0) {
            case "tool": r.tools.append(c)
            case "skill": r.skills.append(c)
            case "plugin": r.plugins.append(c)
            case "mcp": r.mcpServers.append(c)
            default: break
            }
        }
        var cw = Where()
        if let a = filter?.accountId { cw.sql = " WHERE account=?"; cw.args = [a] }
        query("SELECT kind, name, SUM(n) AS c FROM counters\(cw.sql) GROUP BY kind, name ORDER BY c DESC", cw) { s in
            let c = ActivityCount(name: s.text(1), value: s.int(2))
            if s.text(0) == "skill" { r.skillCounters.append(c) } else { r.pluginCounters.append(c) }
        }
        return r
    }

    /// Sessions active on one local day, newest first.
    func sessions(day: String, filter: ActivityFilter?) -> [ActivitySession] {
        var f = filter ?? ActivityFilter()
        f.from = nil; f.to = nil
        var w = whereClause(f, modelsLike: true)
        w.sql += (w.sql.isEmpty ? " WHERE " : " AND ") + "day=?"
        w.args.append(day)
        return sessionRows("""
        SELECT d.session, d.account, d.project, s.first_prompt, s.title, d.start, d.end, d.messages, d.tokens, d.models, s.cwd
        FROM (SELECT * FROM session_day\(w.sql)) d LEFT JOIN sessions s ON s.session = d.session AND s.account = d.account
        ORDER BY d.start DESC
        """, w)
    }

    /// Sessions across the filter's range (e.g. one project), newest first, totals summed over days.
    func sessions(filter: ActivityFilter?, limit: Int = 50) -> [ActivitySession] {
        let w = whereClause(filter, modelsLike: true)
        return sessionRows("""
        SELECT d.session, d.account, MAX(d.project), s.first_prompt, s.title, MIN(d.start), MAX(d.end), SUM(d.messages),
               SUM(d.tokens), GROUP_CONCAT(d.models, ''), s.cwd
        FROM (SELECT * FROM session_day\(w.sql)) d LEFT JOIN sessions s ON s.session = d.session AND s.account = d.account
        GROUP BY d.session, d.account ORDER BY MAX(d.end) DESC LIMIT \(limit)
        """, w)
    }

    func sessionRows(_ sql: String, _ w: Where) -> [ActivitySession] {
        var out: [ActivitySession] = []
        query(sql, w) { s in
            var models: [String] = []
            for m in s.text(9).split(separator: ",") where !m.isEmpty && !models.contains(String(m)) { models.append(String(m)) }
            out.append(ActivitySession(sessionId: s.text(0), account: s.text(1), project: s.text(2),
                                       cwd: s.optText(10) ?? s.text(2), firstPrompt: s.optText(3), title: s.optText(4),
                                       start: Date(timeIntervalSince1970: s.double(5)), end: Date(timeIntervalSince1970: s.double(6)),
                                       messages: s.int(7), tokens: s.int(8), models: models))
        }
        return out
    }

    /// Most-edited files (project page).
    func fileEdits(filter: ActivityFilter?, limit: Int = 15) -> [ActivityFileEdit] {
        let w = whereClause(filter, model: false)
        var out: [ActivityFileEdit] = []
        query("""
        SELECT path, SUM(edits) AS e, SUM(added), SUM(removed) FROM file_edits\(w.sql) GROUP BY path ORDER BY e DESC LIMIT \(limit)
        """, w) { s in out.append(ActivityFileEdit(path: s.text(0), edits: s.int(1), added: s.int(2), removed: s.int(3))) }
        return out
    }

    /// Filter choices: accounts, projects (by tokens), models present in the index.
    func options() -> (accounts: [String], projects: [String], models: [String]) {
        var accounts: [String] = [], projects: [String] = [], models: [String] = []
        let none = Where()
        query("SELECT DISTINCT account FROM rollup ORDER BY account", none) { accounts.append($0.text(0)) }
        query("""
        SELECT project, SUM(input + output + cache_read + cache_write + unsplit + messages + prompts) AS t FROM rollup
        WHERE project<>'' GROUP BY project ORDER BY t DESC
        """, none) { projects.append($0.text(0)) }
        query("""
        SELECT model, SUM(input + output + cache_read + cache_write + unsplit) AS t FROM rollup WHERE model<>''
        GROUP BY model ORDER BY t DESC
        """, none) { if $0.int(1) > 0 { models.append($0.text(0)) } }
        return (accounts, projects, models)
    }

    // MARK: derived

    /// (current, longest). Current counts back from today, or from yesterday when today is still empty.
    static func streaks(_ active: Set<String>) -> (Int, Int) {
        guard !active.isEmpty else { return (0, 0) }
        let cal = Calendar.current
        var cur = 0
        var d = cal.startOfDay(for: Date())
        if !active.contains(dayString(d)) { d = cal.date(byAdding: .day, value: -1, to: d) ?? d }
        while active.contains(dayString(d)) {
            cur += 1
            d = cal.date(byAdding: .day, value: -1, to: d) ?? d
        }
        var longest = 0, run = 0
        var prev: Date?
        for day in active.sorted() {
            guard let date = date(ofDay: day) else { continue }
            if let p = prev, let next = cal.date(byAdding: .day, value: 1, to: p), cal.isDate(next, inSameDayAs: date) { run += 1 }
            else { run = 1 }
            longest = max(longest, run)
            prev = date
        }
        return (cur, longest)
    }

    /// Tokens and sessions per week (week starts on the locale's first weekday), oldest first, with empty
    /// weeks filled in between the first and last active ones.
    static func weeks(_ days: [String: ActivityDay], from: Date? = nil, to: Date? = nil) -> [ActivityCount] {
        let cal = Calendar.current
        var map: [String: ActivityCount] = [:]
        for (day, v) in days {
            guard let d = date(ofDay: day), let start = cal.dateInterval(of: .weekOfYear, for: d)?.start else { continue }
            let key = dayString(start)
            var c = map[key] ?? ActivityCount(name: key, value: 0)
            c.value += v.totalTokens
            c.sub += v.sessions
            map[key] = c
        }
        // From the range start (or the first active week, but at least 12 weeks back) to this week.
        let thisWeek = cal.dateInterval(of: .weekOfYear, for: to ?? Date())?.start ?? Date()
        let minStart = cal.date(byAdding: .weekOfYear, value: -11, to: thisWeek) ?? thisWeek
        var first = map.keys.min().flatMap(date(ofDay:)) ?? minStart
        if let from, let f = cal.dateInterval(of: .weekOfYear, for: from)?.start { first = f }
        first = min(first, minStart)
        let last = max(thisWeek, map.keys.max().flatMap(date(ofDay:)) ?? thisWeek)
        var out: [ActivityCount] = []
        var d = first
        while d <= last {
            let key = dayString(d)
            out.append(map[key] ?? ActivityCount(name: key, value: 0))
            guard let n = cal.date(byAdding: .weekOfYear, value: 1, to: d) else { break }
            d = n
        }
        return out
    }
}

/// Unbuffered log line on stderr (MOCHI_ACTIVITY_LOG=1).
func activityLog(_ items: Any...) {
    FileHandle.standardError.write((items.map { "\($0)" }.joined(separator: " ") + "\n").data(using: .utf8)!)
}

// MARK: - A tiny SQLite statement wrapper

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class SQLStmt {
    private var s: OpaquePointer?

    init(_ db: OpaquePointer, _ sql: String) {
        if sqlite3_prepare_v2(db, sql, -1, &s, nil) != SQLITE_OK {
            if ProcessInfo.processInfo.environment["MOCHI_ACTIVITY_LOG"] != nil {
                activityLog("activity sqlite prepare:", String(cString: sqlite3_errmsg(db)), sql.prefix(120))
            }
            s = nil
        }
    }

    deinit { sqlite3_finalize(s) }

    func reset() {
        sqlite3_reset(s)
        sqlite3_clear_bindings(s)
    }

    func bind(_ i: Int32, _ v: String) { sqlite3_bind_text(s, i, v, -1, sqliteTransient) }
    func bind(_ i: Int32, _ v: Int) { sqlite3_bind_int64(s, i, Int64(v)) }
    func bind(_ i: Int32, _ v: Int64) { sqlite3_bind_int64(s, i, v) }
    func bind(_ i: Int32, _ v: Double) { sqlite3_bind_double(s, i, v) }
    func bindOpt(_ i: Int32, _ v: String?) {
        if let v { bind(i, v) } else { sqlite3_bind_null(s, i) }
    }

    func step() -> Bool { s != nil && sqlite3_step(s) == SQLITE_ROW }

    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
    /// Whether a column has the same words as `was`, without making a string of them.
    func same(_ i: Int32, _ was: ContiguousArray<UInt8>) -> Bool {
        let n = Int(sqlite3_column_bytes(s, i))
        guard n == was.count, let p = sqlite3_column_text(s, i) else { return n == was.count && n == 0 }
        return was.withUnsafeBufferPointer { memcmp($0.baseAddress!, p, n) == 0 }
    }
    func double(_ i: Int32) -> Double { sqlite3_column_double(s, i) }
    func text(_ i: Int32) -> String {
        guard let c = sqlite3_column_text(s, i) else { return "" }
        return String(cString: c)
    }
    func optText(_ i: Int32) -> String? {
        guard sqlite3_column_type(s, i) != SQLITE_NULL, let c = sqlite3_column_text(s, i) else { return nil }
        return String(cString: c)
    }
}

#if !MOCHI_LEAN
extension ActivityIndex {
    /// One pass, here and now.
    func passForChecks() { queue.sync { _ = pass(only: nil) } }
    func forgetForChecks() -> Bool { queue.sync { forgetNow() } }
}
#endif
