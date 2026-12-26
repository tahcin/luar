import AppKit

struct TokenCounts: Codable, Equatable {
    var input = 0, output = 0, cacheRead = 0, cacheWrite = 0
    var total: Int { input + output + cacheRead + cacheWrite }

    static func + (a: TokenCounts, b: TokenCounts) -> TokenCounts {
        TokenCounts(input: a.input + b.input, output: a.output + b.output,
                    cacheRead: a.cacheRead + b.cacheRead, cacheWrite: a.cacheWrite + b.cacheWrite)
    }
}

struct AccountTokens: Equatable {
    var today = TokenCounts(), week = TokenCounts(), all = TokenCounts()
}

/// Incrementally sums token usage from Claude Code transcripts (<configDir>/projects/**/*.jsonl).
/// Per-file byte offsets are cached so only new lines are read after the first scan, and files
/// Claude Code later deletes keep counting toward "all time".
final class TokenScanner {
    private struct FileState: Codable {
        var offset: UInt64 = 0
        var recent: [String] = []
        var days: [String: TokenCounts] = [:]
    }

    struct Result { var tokens: [String: AccountTokens]; var recentFolders: [String] }

    private var files: [String: FileState] = [:]
    private let cacheURL = Paths.support.appendingPathComponent("tokens-v1.json")
    private let queue = DispatchQueue(label: "mochi.tokens", qos: .utility)
    private let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private let iso = ISO8601DateFormatter()
    private var dayCache: [String: String] = [:]

    /// Project dir → the real folder it belongs to. A project dir's folder never changes.
    private var cwdCache: [String: String] = [:]
    /// The cache file is ~1 MB of JSON: write it at most this often (and when Mochi quits). Losing
    /// the last few minutes after a crash only means re-reading those lines from the older offsets.
    private static let saveEvery: TimeInterval = 10 * 60
    private var unsaved = false
    private var lastSave = Date()
    private var saveScheduled = false

    init() {
        if let data = try? Data(contentsOf: cacheURL),
           let saved = try? JSONDecoder().decode([String: FileState].self, from: data) {
            files = saved
            // Also when loading (memory): a cache from before the cap is rewritten at the next save.
            if compact() { unsaved = true }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.sync { self?.save() }
        }
    }

    /// `only`: transcript paths that changed (as FSEvents reports them); just those are read.
    /// `nil` walks every account's projects/ tree, for launch and after dropped events.
    func scan(_ accounts: [Account], only: Set<String>? = nil) async -> Result {
        await withCheckedContinuation { cont in
            queue.async { cont.resume(returning: self.scanSync(accounts, only: only)) }
        }
    }

    private func scanSync(_ accounts: [Account], only: Set<String>?) -> Result {
        let fm = FileManager.default
        var changed = false
        var folderDirs: [(Date, URL)] = []

        func visit(_ url: URL, size: UInt64) {
            var state = files[url.path] ?? FileState()
            if size < state.offset { state = FileState() } // rewritten
            if size > state.offset {
                ingest(url, into: &state)
                files[url.path] = state
                changed = true
            }
        }

        for account in accounts {
            let root = account.dir.appendingPathComponent("projects")
            if let projects = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) {
                for p in projects {
                    let m = (try? p.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    folderDirs.append((m, p))
                }
            }
            if let only {
                // FSEvents reports resolved paths; cache keys use the account's own spelling.
                let rootPath = root.path
                let resolved = (rootPath as NSString).resolvingSymlinksInPath
                for path in only where path.hasSuffix(".jsonl") {
                    let key: String
                    if path.hasPrefix(rootPath + "/") { key = path }
                    else if path.hasPrefix(resolved + "/") { key = rootPath + path.dropFirst(resolved.count) }
                    else { continue }
                    // Gone files keep counting toward "all time".
                    // Plain stat: FileManager's attributes are many times the cost.
                    var st = stat()
                    guard stat(key, &st) == 0 else { continue }
                    visit(URL(fileURLWithPath: key), size: UInt64(max(0, st.st_size)))
                }
                continue
            }
            guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { continue }
            for case let url as URL in walker where url.pathExtension == "jsonl" {
                visit(url, size: UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
            }
        }

        let today = dayFormatter.string(from: Date())
        let weekStart = dayFormatter.string(from: Date().addingTimeInterval(-6 * 86400))
        var tokens: [String: AccountTokens] = [:]
        for account in accounts {
            let prefix = account.dir.appendingPathComponent("projects").path + "/"
            var agg = AccountTokens()
            for (path, state) in files where path.hasPrefix(prefix) {
                for (day, c) in state.days {
                    agg.all = agg.all + c
                    if day >= weekStart { agg.week = agg.week + c }
                    if day == today { agg.today = agg.today + c }
                }
            }
            tokens[account.id] = agg
        }

        if changed { unsaved = true }
        if unsaved {
            let due = lastSave.addingTimeInterval(Self.saveEvery).timeIntervalSinceNow
            if due <= 0 { save() }
            else if !saveScheduled {
                saveScheduled = true
                queue.asyncAfter(deadline: .now() + due) { [weak self] in
                    self?.saveScheduled = false
                    self?.save()
                }
            }
        }
        let folders = folderDirs.sorted { $0.0 > $1.0 }.prefix(12).compactMap { cachedCwd(of: $0.1) }
        var seen = Set<String>()
        return Result(tokens: tokens, recentFolders: folders.filter { seen.insert($0).inserted }.prefix(6).map { $0 })
    }

    /// Runs on `queue`.
    private func save() {
        guard unsaved else { return }
        unsaved = false
        lastSave = Date()
        compact()
        if let data = try? JSONEncoder().encode(files) { try? data.write(to: cacheURL, options: .atomic) }
    }

    /// V15 cap (spec 9b.8): `recent` (the last 50 message keys, ~2 KB a file) only dedupes a message whose
    /// lines straddle the next read, so it's needed only while a transcript is still being written. Files
    /// untouched for `settledAfter` (or gone) keep their offset and day totals and drop the keys: the cache
    /// was ~1.5 MB for 687 transcripts, 1.3 MB of it keys. Lines appended to a settled file later (a resume)
    /// start new messages, so nothing is counted twice. One stat per file with keys, every save (≤ 1 per 10 min).
    private static let settledAfter: TimeInterval = 2 * 86400
    @discardableResult
    private func compact() -> Bool {
        let cutoff = Date().addingTimeInterval(-Self.settledAfter).timeIntervalSince1970
        var dropped = false
        for (path, state) in files where !state.recent.isEmpty {
            var st = stat()
            if stat(path, &st) != 0 || Double(st.st_mtimespec.tv_sec) < cutoff { files[path]?.recent = []; dropped = true }
        }
        return dropped
    }

    private func cachedCwd(of projectDir: URL) -> String? {
        if let c = cwdCache[projectDir.path] {
            if FileManager.default.fileExists(atPath: c) { return c }
            cwdCache[projectDir.path] = nil
        }
        let c = cwd(of: projectDir)
        if let c { cwdCache[projectDir.path] = c }
        return c
    }

    private func ingest(_ url: URL, into state: inout FileState) {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? fh.close() }
        try? fh.seek(toOffset: state.offset)
        var recentSet = Set(state.recent)
        var carry = Data()
        var offset = state.offset

        while true {
            // Drain Foundation temporaries per chunk so the first 1GB+ scan stays flat.
            let more: Bool = autoreleasepool {
            guard let chunk = try? fh.read(upToCount: 2 << 20), !chunk.isEmpty else { return false }
            var buf = carry
            buf.append(chunk)
            var consumed = 0
            buf.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress else { return }
                let n = raw.count
                var start = 0
                while start < n, let nl = memchr(base + start, 0x0A, n - start) {
                    let end = base.distance(to: UnsafeRawPointer(nl))
                    let line = UnsafeRawBufferPointer(start: base + start, count: end - start)
                    if memmem(line.baseAddress, line.count, "\"usage\"", 7) != nil {
                        handle(Data(line), &state, &recentSet)
                    }
                    start = end + 1
                }
                consumed = start
            }
            offset += UInt64(consumed)
            carry = buf.subdata(in: consumed..<buf.count)
            return true
            }
            if !more { break }
        }
        state.offset = offset
        state.recent = Array(state.recent.suffix(50))
    }

    private func handle(_ line: Data, _ state: inout FileState, _ recentSet: inout Set<String>) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              obj["type"] as? String == "assistant",
              let msg = obj["message"] as? [String: Any],
              let u = msg["usage"] as? [String: Any] else { return }
        // Claude Code writes one line per content block, all carrying the same usage: count each message once.
        let key = "\(msg["id"] as? String ?? ""):\(obj["requestId"] as? String ?? "")"
        if key != ":" {
            guard recentSet.insert(key).inserted else { return }
            state.recent.append(key)
        }
        func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
        let c = TokenCounts(input: n("input_tokens"), output: n("output_tokens"),
                            cacheRead: n("cache_read_input_tokens"), cacheWrite: n("cache_creation_input_tokens"))
        let day = dayKey(obj["timestamp"] as? String ?? "")
        state.days[day] = (state.days[day] ?? TokenCounts()) + c
    }

    /// UTC timestamp -> local calendar day, memoised per UTC hour.
    private func dayKey(_ ts: String) -> String {
        guard ts.count >= 13 else { return "unknown" }
        let hour = String(ts.prefix(13))
        if let d = dayCache[hour] { return d }
        let day = iso.date(from: hour + ":00:00Z").map(dayFormatter.string) ?? String(ts.prefix(10))
        dayCache[hour] = day
        return day
    }

    /// The real folder a project dir belongs to, from the "cwd" field near the top of its newest transcript.
    private func cwd(of projectDir: URL) -> String? {
        let fm = FileManager.default
        guard let newest = (try? fm.contentsOfDirectory(at: projectDir, includingPropertiesForKeys: [.contentModificationDateKey]))?
            .filter({ $0.pathExtension == "jsonl" })
            .max(by: {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a < b
            }),
              let fh = try? FileHandle(forReadingFrom: newest),
              let head = try? fh.read(upToCount: 64 << 10) else { return nil }
        try? fh.close()
        let text = String(decoding: head, as: UTF8.self)
        guard let r = text.range(of: #""cwd":"([^"]+)""#, options: .regularExpression) else { return nil }
        let path = String(text[r].dropFirst(7).dropLast())
        return fm.fileExists(atPath: path) ? path : nil
    }
}

/// FSEvents on every account's projects/ tree, for the token counts. Transcripts change constantly
/// while Claude works, so unlike FSWatch this doesn't ask for NoDefer (no immediate delivery of the
/// first event) and uses a long latency: fseventsd batches everything, so any number of streaming
/// sessions costs one wakeup per batch (measured: fseventsd still hands over every ~15 s when the
/// latency is longer). Nothing at all while no transcript changes. `flush()` delivers whatever is
/// pending right away (opening the popover).
/// FSEvents matches by path, so a projects/ folder that doesn't exist yet is picked up when it appears.
final class TranscriptWatch {
    /// Changed .jsonl paths, or nil when events were dropped and everything should be rescanned.
    typealias Handler = (_ changed: Set<String>?) -> Void

    private var stream: FSEventStreamRef?
    private let handler: Handler

    init(paths: [String], latency: TimeInterval, onChange: @escaping Handler) {
        handler = onChange
        guard !paths.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        let callback: FSEventStreamCallback = { _, info, count, paths, eventFlags, _ in
            guard let info else { return }
            let me = Unmanaged<TranscriptWatch>.fromOpaque(info).takeUnretainedValue()
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            var changed = Set<String>()
            let dropped = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                                                  | kFSEventStreamEventFlagKernelDropped)
            for i in 0..<min(count, list.count) {
                if eventFlags[i] & dropped != 0 { me.handler(nil); return }
                if list[i].hasSuffix(".jsonl") { changed.insert(list[i]) }
            }
            if !changed.isEmpty { me.handler(changed) }
        }
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &ctx, paths as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return }
        FSEventStreamSetDispatchQueue(s, DispatchQueue.main)
        if FSEventStreamStart(s) { stream = s } else { FSEventStreamInvalidate(s); FSEventStreamRelease(s) }
    }

    deinit { stop() }

    func flush() {
        if let stream { FSEventStreamFlushAsync(stream) }
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }
}
