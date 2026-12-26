import AppKit
import CryptoKit

// G5 (spec 9c): what Claude changed in its last turn, from Claude Code's own file history, and an Undo for it.
// The Diff page's "This turn" mode (GitDiff.swift) shows it; this file reads the history, diffs it and restores.
//
// Claude Code's file history (mapped from 2.1.30x; read-only, Mochi never writes there):
// - <configDir>/file-history/<sessionId>/<sha16>@v<N> is a full copy of one file at version N.
// - The transcript gets {"type":"file-history-snapshot","messageId":<prompt uuid>,"snapshot":{"trackedFileBackups":
//   {<path>: {"backupFileName": name|null, "version", "backupTime", "realParentDir"}}, "timestamp"}} right after
//   each prompt: every file tracked so far, as it was when that turn started. A null backupFileName means the
//   file didn't exist then.
// - The first edit in a turn of a file the snapshot doesn't track yet writes {"type":"file-history-delta",
//   "snapshotMessageId":<prompt uuid>,"trackingPath", "backup": {...}} with its pre-edit state. Files already
//   tracked get no delta: their snapshot backup is the pre-turn state. (Older versions wrote the same thing as a
//   snapshot entry with "isSnapshotUpdate": true.)
// - Paths are relative to the session's folder (absolute outside it); realParentDir is the parent's realpath.
// - {"type":"system","subtype":"turn_duration"} closes a finished turn.
//
// So the files Claude's own edit tools changed are the turn's deltas plus the tracked files its Edit / Write /
// MultiEdit / NotebookEdit calls named after the prompt, each with its pre-turn backup. Subagents' edits aren't in
// that history: they come from their transcripts (TurnEvidence.swift), and their pre-turn contents from the
// transcript or from Mochi's own copies. Everything else that changed in the folder comes from Mochi's copies
// alone (TurnSnapshots.swift). `fullTurn` puts the three together. Files that ended up as they started are left out.
//
// Two groups (R-1): `.claude` is certain (an edit tool of Claude's or a subagent's), `.also` changed during the
// turn but could be anyone's: a shell command, the person, another session, a dev server. An undo selects the first
// and leaves the second to the person, along with any file somebody else also changed.
//
// Undo restores the files picked only: contents written back in place (a file that wasn't there before goes to
// the Trash, never deleted), plus the empty folders Claude's writes made (`madeFolders`). It always asks first,
// lists every file with what it knows, and skips a file that changed while the user was deciding. What it replaces
// is kept first (`UndoLog`), so "Put back" undoes the undo. Nothing runs while Claude is mid-turn. All disk work
// runs off the main thread.

enum TurnChanges {
    /// One file Claude changed in the turn.
    struct Entry: Equatable {
        /// Absolute path (parent resolved, as Claude Code records it).
        var path: String
        /// The pre-turn copy in file-history; nil when it's elsewhere (`copy`, `text`), or there is none.
        var backup: String?
        /// The file didn't exist before the turn.
        var created: Bool { backup == nil && copy == nil && text == nil && lost == nil }
        /// A created file: when its backup entry was written, and the tool call that wrote it (call and result
        /// times in the transcript). Claude Code makes missing parent folders during that call, right before the
        /// backup entry. Nil when the transcript doesn't have them (a subagent's write, an interrupted call).
        var backedUpAt: Date? = nil
        var call: DateInterval? = nil

        enum Group { case claude, also }
        /// Claude's edit tools for certain, or only seen to change during the turn.
        var group = Group.claude
        /// The pre-turn contents in Mochi's own copies, or read from a subagent's transcript.
        var copy: TurnSnapshots.Copy? = nil
        var text: Data? = nil
        /// Why there are no pre-turn contents to restore.
        var lost: String? = nil
        /// What's known about who changed it.
        var note: String? = nil
        /// Why undoing it might lose somebody else's work, when contents can't settle it.
        var doubt: String? = nil
        /// SHA-256 of the contents Claude's edits alone lead to; nil when they can't be replayed.
        var expected: String? = nil
        /// The file as the turn left it, when Mochi saw the turn end.
        var after: After? = nil

        struct After: Equatable { var path: String; var version: TurnSnapshots.Version? }
    }

    struct Turn: Equatable {
        /// The prompt's uuid (the snapshot's messageId).
        var promptId: String
        var startedAt: Date?
        /// When the turn finished (its turn_duration), else its last entry.
        var endedAt: Date?
        var finished: Bool
        var entries: [Entry]
        /// Bash calls Claude made in the turn (not its subagents').
        var shellCommands = 0
        /// What the list doesn't cover, in words for the page (QA R-1).
        var notes: [String] = []
        /// Mochi compared the folder from the turn's start to its end, so shell changes are in the list.
        var compared = false
        /// Why it didn't, without what follows from it.
        var unwatched: String?

        /// For where the turn is shown.
        var said: [String] { (unwatched.map { ["\($0), so changes made by shell commands don’t show here."] } ?? []) + notes }
        /// For the question before it is undone: what stays as it is, plainly and first. Also when nobody knows why.
        var notUndone: [String] {
            compared ? notes : [unwatched.map { "\($0), so changes made by shell commands aren’t undone." } ?? "Changes made by shell commands aren’t undone."] + notes
        }
    }

    /// An entry as the disk has it now.
    struct FileState: Equatable {
        var entry: Entry
        var exists: Bool
        var added: Int
        var removed: Int
        var binary: Bool
        /// The current file is what it was before the turn: nothing left to show or undo.
        var unchanged: Bool
        /// The pre-turn copy should exist but file-history no longer has it.
        var backupMissing: Bool
        var mtime: Date?
        /// SHA-256 of the current contents when this was read (what the page showed).
        var digest: String?
    }

    // MARK: Reading the transcript

    private static let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]
    /// Tools that run shell commands (whose edits file history doesn't record).
    private static let shellTools: Set<String> = ["Bash"]

    /// The last turn in a transcript, or nil when it has no file-history snapshot. `configDirs` are candidates
    /// for the session's config folder (the first with a file-history folder for the session wins).
    nonisolated static func lastTurn(transcript: String, configDirs: [String]) -> Turn? {
        guard let lines = tailLines(transcript, from: isTurnSnapshot) else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ v: Any?) -> Date? { (v as? String).flatMap { iso.date(from: $0) } }

        var promptId = ""
        var started: Date?
        var ended: Date?
        var lastTs: Date?
        var finished = false
        var cwd: String?
        // trackingPath → (backupFileName, realParentDir), in order.
        var tracked: [String: (String?, String?)] = [:]
        var added: [(String, String?, String?)] = []
        var backupTimes: [String: Date] = [:]
        // Edit tool calls: id → (path, time), and those that returned, for `Entry.call`.
        var calls: [String: (path: String, at: Date)] = [:]
        var returned: [(path: String, during: DateInterval)] = []
        var touched = Set<String>()
        var shellCommands = 0
        for (i, line) in lines.enumerated() {
            guard let j = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            let type = j["type"] as? String
            if cwd == nil, let c = j["cwd"] as? String { cwd = c }
            if let t = date(j["timestamp"]) { lastTs = t }
            if i == 0 {
                let snap = j["snapshot"] as? [String: Any]
                promptId = j["messageId"] as? String ?? ""
                started = date(snap?["timestamp"])
                for (k, v) in snap?["trackedFileBackups"] as? [String: [String: Any]] ?? [:] {
                    tracked[k] = (v["backupFileName"] as? String, v["realParentDir"] as? String)
                }
                continue
            }
            switch type {
            case "file-history-delta":
                guard j["snapshotMessageId"] as? String == promptId, let k = j["trackingPath"] as? String,
                      tracked[k] == nil, !added.contains(where: { $0.0 == k }) else { break }
                let b = j["backup"] as? [String: Any]
                added.append((k, b?["backupFileName"] as? String, b?["realParentDir"] as? String))
                backupTimes[k] = date(b?["backupTime"])
            case "file-history-snapshot":
                // Older versions: the same snapshot again with the files first edited in this turn.
                guard j["isSnapshotUpdate"] as? Bool == true, j["messageId"] as? String == promptId,
                      let snap = j["snapshot"] as? [String: Any] else { break }
                for (k, v) in snap["trackedFileBackups"] as? [String: [String: Any]] ?? [:]
                where tracked[k] == nil && !added.contains(where: { $0.0 == k }) {
                    added.append((k, v["backupFileName"] as? String, v["realParentDir"] as? String))
                }
            case "assistant":
                let content = (j["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                for c in content where c["type"] as? String == "tool_use" {
                    let name = c["name"] as? String ?? ""
                    if shellTools.contains(name) { shellCommands += 1; continue }
                    guard editTools.contains(name) else { continue }
                    let input = c["input"] as? [String: Any]
                    if let p = (input?["file_path"] ?? input?["notebook_path"]) as? String {
                        let path = normalize(p)
                        touched.insert(path)
                        if let id = c["id"] as? String, let at = date(j["timestamp"]) { calls[id] = (path, at) }
                    }
                }
            case "user":
                guard !calls.isEmpty, let at = date(j["timestamp"]) else { break }
                for c in (j["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [] where c["type"] as? String == "tool_result" {
                    guard let id = c["tool_use_id"] as? String, let call = calls.removeValue(forKey: id), at >= call.at else { continue }
                    returned.append((call.path, DateInterval(start: call.at, end: at)))
                }
            case "system":
                if j["subtype"] as? String == "turn_duration" { finished = true; ended = date(j["timestamp"]) }
            default:
                break
            }
        }

        let sid = ((transcript as NSString).lastPathComponent as NSString).deletingPathExtension
        let fm = FileManager.default
        let historyDir = configDirs.map { $0 + "/file-history/" + sid }.first { fm.fileExists(atPath: $0) }
            ?? (configDirs.first.map { $0 + "/file-history/" + sid } ?? "")
        func absolute(_ key: String, _ parent: String?) -> String {
            if key.hasPrefix("/") { return normalize(key) }
            if let parent { return parent + "/" + (key as NSString).lastPathComponent }
            return normalize((cwd ?? "") + "/" + key)
        }
        func entry(_ key: String, _ backup: String?, _ parent: String?) -> Entry {
            Entry(path: absolute(key, parent), backup: backup.map { historyDir + "/" + $0 })
        }
        var entries = added.map { a -> Entry in
            var e = entry(a.0, a.1, a.2)
            if e.created, let t = backupTimes[a.0] {
                e.backedUpAt = t
                e.call = returned.first { $0.path == e.path && $0.during.contains(t) }?.during
            }
            return e
        }
        for (k, v) in tracked.sorted(by: { $0.key < $1.key }) {
            let e = entry(k, v.0, v.1)
            if touched.contains(e.path) { entries.append(e) }
        }
        var seen = Set<String>()
        entries = entries.filter { seen.insert($0.path).inserted }
        return Turn(promptId: promptId, startedAt: started, endedAt: ended ?? lastTs, finished: finished, entries: entries,
                    shellCommands: shellCommands)
    }

    private static func isTurnSnapshot(_ line: Data) -> Bool {
        guard line.range(of: Data("\"file-history-snapshot\"".utf8)) != nil,
              let j = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return false }
        return j["type"] as? String == "file-history-snapshot" && j["isSnapshotUpdate"] as? Bool != true
    }

    /// The transcript's lines from the last one `match` accepts to the end, reading backwards from the end in
    /// growing chunks (transcripts run to tens of MB; a turn is usually the last few hundred KB). Nil past 64 MB.
    nonisolated static func tailLines(_ path: String, from match: (Data) -> Bool) -> [Data]? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd(), size > 0 else { return nil }
        let cap: UInt64 = 64 << 20
        var chunk: UInt64 = 1 << 20
        while true {
            let start = size > chunk ? size - chunk : 0
            try? fh.seek(toOffset: start)
            guard let data = try? fh.read(upToCount: Int(size - start)) else { return nil }
            var lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true).map { Data($0) }
            if start > 0, !lines.isEmpty { lines.removeFirst() }   // cut mid-line
            if let i = lines.lastIndex(where: match) { return Array(lines[i...]) }
            if start == 0 || chunk >= cap { return nil }
            chunk *= 4
        }
    }

    /// The path with its parent folder's symlinks resolved (/tmp → /private/tmp), as file-history records it.
    nonisolated static func normalize(_ p: String) -> String {
        let dir = (p as NSString).deletingLastPathComponent, name = (p as NSString).lastPathComponent
        guard let r = realpath(dir, nil) else { return p }
        defer { free(r) }
        let parent = String(cString: r)
        return parent == "/" ? "/" + name : parent + "/" + name
    }

    // MARK: Diffing

    /// `diff -u` of the pre-turn copy against the file now (/dev/null for either side that doesn't exist).
    nonisolated static func diff(_ e: Entry) -> (data: Data, status: Int32) {
        let fm = FileManager.default
        var before = e.backup.flatMap { fm.fileExists(atPath: $0) ? $0 : nil } ?? "/dev/null"
        var temps: [String] = []
        defer { temps.forEach { unlink($0) } }
        func file(_ d: Data) -> String? {
            let t = NSTemporaryDirectory() + "mochi-turn-" + UUID().uuidString
            guard fm.createFile(atPath: t, contents: d, attributes: [.posixPermissions: 0o600]) else { return nil }
            temps.append(t)
            return t
        }
        if e.copy != nil || e.text != nil {
            guard let d = preTurn(e), let t = file(d) else { return (Data(), 2) }
            before = t
        }
        var after = fm.fileExists(atPath: e.path) ? e.path : "/dev/null"
        if let to = try? fm.destinationOfSymbolicLink(atPath: e.path) { after = file(Data(to.utf8)) ?? "/dev/null" }
        if before == after { return (Data(), 0) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/diff")
        p.arguments = ["-u", before, after]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (Data(), 2) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (data, p.terminationStatus)
    }

    /// `last`: what an earlier read found, good as long as the file hasn't been touched since.
    nonisolated static func state(of e: Entry, last: FileState? = nil) -> FileState {
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: e.path)
        if let last, last.entry == e, last.exists == exists, last.digest != nil || !exists,
           (try? fm.attributesOfItem(atPath: e.path))?[.modificationDate] as? Date == last.mtime { return last }
        let missing = e.lost != nil || (e.backup.map { !fm.fileExists(atPath: $0) } ?? false)
        if e.lost != nil {
            // Nothing to compare with: only that it changed is known.
            return FileState(entry: e, exists: exists, added: 0, removed: 0, binary: false, unchanged: false, backupMissing: true,
                             mtime: (try? fm.attributesOfItem(atPath: e.path))?[.modificationDate] as? Date, digest: nil)
        }
        let (data, status) = diff(e)
        var added = 0, removed = 0, binary = false, inHunk = false
        Git.forEachLine(data) { bytes in
            guard let c = bytes.first else { return }
            if !inHunk {
                if c == UInt8(ascii: "@") { inHunk = true }
                else if bytes.starts(with: Array("Binary files ".utf8)) { binary = true }
                return
            }
            if c == UInt8(ascii: "+") { added += 1 } else if c == UInt8(ascii: "-") { removed += 1 }
        }
        let attrs = try? fm.attributesOfItem(atPath: e.path)
        return FileState(entry: e, exists: exists, added: added, removed: removed, binary: binary,
                         unchanged: !missing && status == 0 && exists != e.created, backupMissing: missing,
                         mtime: attrs?[.modificationDate] as? Date, digest: digest(e.path))
    }

    /// The file's contents before the turn; nil when there are none (created) or they can't be had.
    nonisolated static func preTurn(_ e: Entry) -> Data? {
        if let b = e.backup { return FileManager.default.contents(atPath: b) }
        return e.text ?? e.copy.flatMap(TurnSnapshots.data)
    }

    nonisolated static func digest(_ path: String) -> String? {
        // A link is what it points to, not what's there.
        if let to = try? FileManager.default.destinationOfSymbolicLink(atPath: path) { return digest(link: to) }
        // Mapped, not read: a created video or archive can be larger than memory.
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
        return digest(of: data)
    }

    nonisolated static func digest(link to: String) -> String { digest(of: Data("link:\(to)".utf8)) }

    nonisolated static func digest(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Undo

    /// A file as the undo confirm sees it.
    struct Check: Equatable {
        var state: FileState
        /// Changed since the turn ended (or since the page read it): undoing loses those edits.
        var changedSince: Bool
        /// Why the file starts unchecked: undoing it may lose work that isn't Claude's.
        var caution: String? = nil
        /// SHA-256 of the contents now: the undo leaves the file alone if they differ by then.
        var digest: String? = nil
        var restorable: Bool { !state.backupMissing }
    }

    /// Re-reads each file just before asking: is it what Claude's edits left, what the turn left, or neither?
    nonisolated static func check(_ states: [FileState], endedAt: Date?) -> [Check] {
        let fm = FileManager.default
        return states.map { s in
            let e = s.entry
            let exists = fm.fileExists(atPath: e.path)
            let now = digest(e.path)
            if e.lost != nil { return Check(state: s, changedSince: false, digest: now) }
            var changed = exists != s.exists || now != s.digest
            if let a = e.after { if !TurnSnapshots.matches(a.path, a.version) { changed = true } }
            else if exists {
                let mtime = (try? fm.attributesOfItem(atPath: e.path))?[.modificationDate] as? Date
                if let mtime, let endedAt, mtime.timeIntervalSince(endedAt) > 1 { changed = true }
            }
            // Exactly what Claude's own edits lead to: nobody else's work is in it, whenever it was written.
            if e.group == .claude, exists, let x = e.expected, x == now { return Check(state: s, changedSince: false, digest: now) }
            var caution: String?
            if changed { caution = "Edited after the turn ended" }
            else if e.group == .also { caution = e.note ?? "Not known to be Claude's" }
            else if exists, e.expected != nil { caution = "Something else changed it during the turn too" }
            else if exists { caution = e.doubt }
            return Check(state: s, changedSince: changed, caution: caution, digest: now)
        }
    }

    struct UndoResult {
        var restored = 0
        var trashed = 0
        var failed: [String] = []
        /// Why some of `failed` weren't even tried (a test copy and the real account folders).
        var refused: String?
        /// Files left alone because they changed while the user was deciding.
        var skipped: [String] = []
        /// Empty folders the turn's writes had made, removed.
        var foldersRemoved = 0
        /// Folders left empty that appeared during the turn, but not provably by one of its writes (Claude's shell
        /// commands or the user may have made them): they stay, and the page says so.
        var foldersLeft: [String] = []
    }

    /// The folders above a file Claude created that weren't there when the turn started, innermost first:
    /// `made` are certainly that write's (born during its tool call, within a second of its backup entry),
    /// `unsure` is the first one that isn't, where the walk stops.
    nonisolated static func madeFolders(for e: Entry, turnStart: Date?) -> (made: [String], unsure: String?) {
        guard e.created, let turnStart else { return ([], nil) }
        var made: [String] = []
        var dir = (e.path as NSString).deletingLastPathComponent
        while dir.count > 1 {
            var st = stat()
            guard lstat(dir, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { break }
            let born = Double(st.st_birthtimespec.tv_sec) + Double(st.st_birthtimespec.tv_nsec) / 1e9
            // A volume that doesn't record birth times can't say.
            if born <= 0 { return (made, dir) }
            if born < turnStart.timeIntervalSince1970 { break }
            // The transcript has milliseconds, the folder nanoseconds.
            guard let call = e.call, let backup = e.backedUpAt, abs(born - backup.timeIntervalSince1970) <= 1,
                  born >= call.start.timeIntervalSince1970 - 0.002, born <= call.end.timeIntervalSince1970 + 0.002 else { return (made, dir) }
            made.append(dir)
            dir = (dir as NSString).deletingLastPathComponent
        }
        return (made, nil)
    }

    /// Puts each file back as it was before the turn: the pre-turn copy written in place (same file, so its
    /// permissions stay), or the Trash for a file that wasn't there. Folders Claude's writes made go too, once they
    /// are empty. Touches nothing else. `seen`: each file's digest when the user was asked (nil: it was gone); a
    /// file that's different now is skipped. `log` keeps what is replaced, before it is.
    nonisolated static func undo(_ entries: [Entry], turnStart: Date?, seen: [String: String?]? = nil, log: UndoLog? = nil) -> UndoResult {
        let fm = FileManager.default
        var r = UndoResult()
        let folders = entries.map { madeFolders(for: $0, turnStart: turnStart) }
        for e in entries {
            let name = (e.path as NSString).lastPathComponent
            if let why = RealData.refusal(.changeFile, at: e.path) { r.refused = why; r.failed.append(name); continue }
            var st = stat()
            let exists = lstat(e.path, &st) == 0
            let isLink = exists && st.st_mode & S_IFMT == S_IFLNK
            if let seen, let was = seen[e.path], was != digest(e.path) { r.skipped.append(name); continue }
            // A folder on the way was swapped for a link: the file would land somewhere else.
            guard staysPut(e.path), !exists || st.st_mode & S_IFMT != S_IFDIR else { r.failed.append(name); continue }
            if e.created {
                guard exists else { continue }
                if let log, !log.willReplace(e.path, leaving: nil, trash: true) { r.failed.append(name); continue }
                do {
                    let at = try trash(e.path)
                    log?.trashed(e.path, at: at)
                    r.trashed += 1
                } catch { log?.cancel(e.path); r.failed.append(name) }
                continue
            }
            guard e.lost == nil, let data = preTurn(e) else { r.failed.append(name); continue }
            let wasLink = e.copy?.version.mode == "120000"
            // A link is replaced, not written through; a file that may hold secrets isn't copied anywhere, so its
            // current version goes to the Trash instead of into the log.
            let aside = exists && (isLink || wasLink || TurnSnapshots.isSecret(e.path) || (log?.isIgnored(e.path) ?? false))
            if let log, !log.willReplace(e.path, leaving: wasLink ? digest(link: String(decoding: data, as: UTF8.self)) : digest(of: data), trash: aside) { r.failed.append(name); continue }
            do {
                if aside {
                    let at = try trash(e.path)
                    log?.trashed(e.path, at: at)
                }
                if wasLink {
                    try fm.createDirectory(atPath: (e.path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    try fm.createSymbolicLink(atPath: e.path, withDestinationPath: String(decoding: data, as: UTF8.self))
                } else {
                    try put(data, at: e.path, mode: aside && !isLink ? st.st_mode & 0o777 : nil)
                    if let m = e.copy?.version.mode, !aside { setExecutable(e.path, m == "100755") }
                }
                r.restored += 1
            } catch {
                log?.rescue(e.path)
                r.failed.append(name)
            }
        }
        log?.close()
        // Innermost first. rmdir only ever removes an empty folder.
        let made = Set(folders.flatMap(\.made)).filter { RealData.refusal(.changeFile, at: $0) == nil }
        for dir in made.sorted(by: { $0.count > $1.count }) where rmdir(dir) == 0 { r.foldersRemoved += 1 }
        for dir in Set(folders.compactMap(\.unsure)).subtracting(made).sorted()
        where (try? fm.contentsOfDirectory(atPath: dir))?.isEmpty == true {
            r.foldersLeft.append((dir as NSString).lastPathComponent)
        }
        return r
    }

    /// Moves a file to the Trash and says where it went. Tests have a Trash of their own.
    nonisolated(unsafe) static var trash: (String) throws -> String? = { path in
        var at: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &at)
        return at?.path
    }

    /// Writes in place, so the file's permissions, tags and open editors keep up; makes missing folders.
    nonisolated static func put(_ data: Data, at path: String, mode: mode_t?) throws {
        if let fh = FileHandle(forWritingAtPath: path) {
            defer { try? fh.close() }
            try fh.truncate(atOffset: 0)
            try fh.write(contentsOf: data)
        } else {
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if let mode {
                // Private from the first byte.
                guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: Int(mode)]) else { throw CocoaError(.fileWriteUnknown) }
            } else { try data.write(to: URL(fileURLWithPath: path)) }
        }
    }

    private nonisolated static func setExecutable(_ path: String, _ on: Bool) {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & 0o100 != 0) != on else { return }
        chmod(path, on ? st.st_mode & 0o777 | 0o111 : st.st_mode & 0o666)
    }

    /// The nearest folder above `path` that exists is where its path says, with no link on the way.
    private nonisolated static func staysPut(_ path: String) -> Bool {
        var dir = (path as NSString).deletingLastPathComponent
        var st = stat()
        while dir.count > 1, lstat(dir, &st) != 0 { dir = (dir as NSString).deletingLastPathComponent }
        guard let r = realpath(dir, nil) else { return false }
        defer { free(r) }
        return String(cString: r) == dir
    }
}

// MARK: - The whole turn

extension TurnChanges {
    /// The last turn with everything that changed in the session's folder: Claude's edits, its subagents', and what
    /// else changed while it ran. `folder` nil: the transcript only. `idle`: Claude isn't working.
    nonisolated static func fullTurn(transcript: String, configDirs: [String], folder: String?, idle: Bool) -> Turn? {
        guard var t = lastTurn(transcript: transcript, configDirs: configDirs) else { return nil }
        guard let started = t.startedAt else { return t }
        let found = TurnEvidence.read(transcript: transcript, since: started)
        t.shellCommands = max(t.shellCommands, found.shellCommands)
        let session = ((transcript as NSString).lastPathComponent as NSString).deletingPathExtension
        let report = folder.map { TurnSnapshots.report(session: session, transcript: transcript, folder: $0, startedAt: started, idle: idle) }
        merge(found, report, into: &t)
        return t
    }

    /// Puts the edit tools' files, the subagents' and the folder's changes together.
    nonisolated static func merge(_ found: TurnEvidence.Found, _ report: TurnSnapshots.Report?, into t: inout Turn) {
        let touches = Dictionary(grouping: found.touches, by: \.path)
        let store = report?.store
        func full(_ rel: String) -> String { (store?.root ?? "") + "/" + rel }
        let changes = Dictionary((report?.changes ?? []).map { (full($0.path), $0) }, uniquingKeysWith: { a, _ in a })
        // Which copies can be read back, asked once for all.
        let copies = store.map { s in
            changes.values.compactMap { c in c.before.flatMap { $0.oid == nil ? nil : TurnSnapshots.Copy(store: s, path: c.path, version: $0) } }
        } ?? []
        let missing = TurnSnapshots.missing(copies)
        /// Takes the file's state at the turn's start from Mochi's copies.
        func fromCopies(_ c: TurnSnapshots.Change, _ e: inout Entry) {
            guard let b = c.before else { return }   // it wasn't there
            if b.oid == nil { e.lost = (b.why ?? .unknown).text }
            else if let why = missing[c.path] { e.lost = why }
            else if let store { e.copy = TurnSnapshots.Copy(store: store, path: c.path, version: b) }
        }
        func after(_ path: String) -> Entry.After? { changes[path].flatMap { report?.ended == true ? .init(path: path, version: $0.after) : nil } }

        var entries = t.entries
        let known = Set(entries.map(\.path))
        for i in entries.indices {
            let path = entries[i].path, mine = touches[path] ?? []
            // A subagent got there before Claude's own first edit: its transcript or the copy goes further back.
            if let first = mine.first, first.agent { entries[i] = agentEntry(path, first, changes[path], fromCopies) }
            else if let b = entries[i].backup, !FileManager.default.fileExists(atPath: b), let c = changes[path], c.before != nil {
                entries[i].backup = nil
                fromCopies(c, &entries[i])
            } else if let b = entries[i].backup, let v = changes[path]?.before, v.oid != nil, !same(b, v) {
                entries[i].note = "Changed by something else earlier in the turn; that part stays"
            }
        }
        for (path, mine) in touches.sorted(by: { $0.key < $1.key }) where !known.contains(path) {
            // The main session's own edits are in its file history; without an entry there, this one has no copy.
            entries.append(agentEntry(path, mine[0], changes[path], fromCopies))
        }
        for i in entries.indices {
            let path = entries[i].path, mine = touches[path] ?? []
            entries[i].after = after(path)
            if entries[i].lost == nil, !mine.isEmpty, mine.contains(where: { $0.op != .opaque }) {
                entries[i].expected = TurnEvidence.replay(mine, on: preTurn(entries[i])).map(digest(of:))
            }
        }

        // The rest of the folder.
        let certain = Set(entries.map(\.path))
        var also: [Entry] = []
        for c in report?.changes ?? [] where !certain.contains(full(c.path)) {
            var e = Entry(path: full(c.path), backup: nil)
            e.group = .also
            fromCopies(c, &e)
            e.after = after(e.path)
            if let h = found.hints[e.path] {
                e.note = h.command.map { "Changed while Claude ran “\(short($0))”" } ?? "Changed while a subagent was running"
            }
            also.append(e)
        }
        // Another session's edits, by its own transcript: named where nothing better is known, and a reason for
        // doubt where contents can't settle it.
        if let started = t.startedAt, !(also.isEmpty && entries.isEmpty) {
            var others = Set<String>()
            for o in (report?.others ?? []).prefix(8) { others.formUnion(TurnEvidence.paths(transcript: o, from: started, to: t.endedAt)) }
            for i in also.indices where others.contains(also[i].path) { also[i].note = "Edited by another Claude session" }
            for i in entries.indices where others.contains(entries[i].path) { entries[i].doubt = "Another Claude session edited it too" }
        }
        t.notes = report?.notes ?? []
        t.unwatched = report?.unwatched
        // Each listed file is compared with its earlier contents, so there's a limit; the likeliest come first.
        if also.count > alsoCap {
            let sure = also.filter { $0.note != nil }, rest = also.filter { $0.note == nil }
            t.notes.insert("\(also.count - alsoCap) more files changed during the turn and aren't listed or undone.", at: 0)
            also = Array((sure + rest).prefix(alsoCap))
        }
        t.entries = entries + also
        t.compared = report?.ended == true
    }

    /// A file a subagent edited first: what it was before comes from the call's own record, else Mochi's copy.
    private nonisolated static func agentEntry(_ path: String, _ first: TurnEvidence.Touch, _ c: TurnSnapshots.Change?,
                                               _ fromCopies: (TurnSnapshots.Change, inout Entry) -> Void) -> Entry {
        var e = Entry(path: path, backup: nil)
        e.note = first.agent ? "Changed by a subagent" : nil
        if first.created, c?.before?.oid == nil {
            // For `madeFolders`: the write is the call.
            e.call = DateInterval(start: first.start, end: first.end)
            e.backedUpAt = first.end
            return e
        }
        if let o = first.original { e.text = o; return e }
        guard let c else { e.lost = TurnSnapshots.Why.unknown.text; return e }
        fromCopies(c, &e)
        // Mochi's copy is from the turn's start, not from right before the subagent's edit.
        if e.lost == nil { e.doubt = "\(AppName.shown) can't tell whether only the subagent changed it" }
        return e
    }

    private static let alsoCap = 200

    private nonisolated static func same(_ file: String, _ v: TurnSnapshots.Version) -> Bool {
        guard let oid = v.oid, let d = FileManager.default.contents(atPath: file) else { return true }
        return TurnSnapshots.blobId(d, length: oid.count) == oid
    }

    private nonisolated static func short(_ command: String) -> String {
        let line = command.split(whereSeparator: \.isNewline).first.map(String.init) ?? command
        return line.count > 40 ? line.prefix(39) + "…" : line
    }
}

// MARK: - Undoing the undo

/// What an undo replaced, kept in ~/Library/Caches/Mochi/turns/undone/<time> so it can be put back: the files'
/// contents (a clone, which takes no space on the same disk) and where the Trash put the rest. The last five, for a
/// week.
final class UndoLog {
    struct Item: Codable, Equatable {
        var path: String
        /// The kept contents' file name; nil when there was no file, or it's only in the Trash.
        var kept: String?
        var trash: String?
        /// SHA-256 of what the undo left in its place; nil when it left nothing.
        var left: String?
        var existed: Bool
        /// The undo failed on it: nothing to put back.
        var cancelled = false
    }
    struct Manifest: Codable { var transcript: String; var promptId: String; var at: Date; var items: [Item]; var putBack = false }

    let dir: String
    private(set) var manifest: Manifest
    private let ignored: Set<String>
    private let shelf: String
    /// Files over this aren't cloned as well when they go to the Trash.
    private static let cloneCap: Int64 = 64 << 20

    static var base: String { TurnSnapshots.base + "/undone" }

    /// Nil when it can't be made: then nothing should be undone.
    init?(transcript: String, promptId: String, root: String?, paths: [String]) {
        shelf = Self.base
        manifest = Manifest(transcript: transcript, promptId: promptId, at: Date(), items: [])
        guard let own = Self.fresh(shelf) else { return nil }
        dir = own
        if let root, !paths.isEmpty {
            let r = Git.run(["check-ignore", "-z", "--stdin"], in: root, input: Data(paths.map { $0 + "\0" }.joined().utf8))
            ignored = Set(Git.fields(r.out))
        } else { ignored = [] }
        Self.prune(shelf)
    }

    /// What is thrown away outside a turn (Discard, stopping a merge): kept the same way, on a shelf of its own, so it
    /// pushes no undone turn out. Nil when it can't be made: then nothing should be thrown away.
    init?(about: String) {
        shelf = TurnSnapshots.base + "/aside"
        manifest = Manifest(transcript: about, promptId: "", at: Date(), items: [])
        ignored = []
        guard let own = Self.fresh(shelf) else { return nil }
        dir = own
        Self.prune(shelf)
    }
    /// A folder of its own, named after the time. Two made in the same millisecond never share one: closing the first would
    /// take the other's copies along.
    private static func fresh(_ shelf: String) -> String? {
        guard (try? FileManager.default.createDirectory(atPath: shelf, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        var name = Int(Date().timeIntervalSince1970 * 1000)
        for _ in 0..<1000 {
            if mkdir(shelf + "/\(name)", 0o700) == 0 { return shelf + "/\(name)" }
            guard errno == EEXIST else { return nil }
            name += 1
        }
        return nil
    }
    /// It is done: only a file still as it was left then can be put back. The copy of a file that may hold secrets doesn't
    /// stay here; it goes to the Trash.
    func settle(_ path: String) {
        guard let i = manifest.items.lastIndex(where: { $0.path == path }) else { return }
        manifest.items[i].left = TurnChanges.digest(path)
        if TurnSnapshots.isSecret(path), let kept = manifest.items[i].kept {
            let fm = FileManager.default, own = dir + "/" + kept + "-/" + (path as NSString).lastPathComponent
            if (try? fm.createDirectory(atPath: (own as NSString).deletingLastPathComponent, withIntermediateDirectories: true)) != nil,
               (try? fm.moveItem(atPath: dir + "/" + kept, toPath: own)) != nil {
                if let at = try? TurnChanges.trash(own) { manifest.items[i].kept = nil; manifest.items[i].trash = at }
                else { manifest.items[i].kept = kept + "-/" + (path as NSString).lastPathComponent }      // no Trash there: it stays where it is now
            }
        }
        save()
    }
    /// What was to be done to it failed. If the file isn't exactly what it was, it is brought back. False: it couldn't be,
    /// and its copy stays, ready to be put back (`place`).
    func restore(_ path: String) -> Bool {
        guard manifest.items.contains(where: { $0.path == path }) else { return true }
        if stands(path) { drop(path); return true }
        if bringBack(path) { return true }
        settle(path)
        return false
    }
    /// Whether what stands there is what was kept. In doubt it isn't.
    private func stands(_ path: String) -> Bool {
        guard let item = manifest.items.last(where: { $0.path == path }) else { return false }
        var st = stat()
        guard lstat(path, &st) == 0 else { return !item.existed }
        guard let kept = item.kept, let now = TurnChanges.digest(path) else { return false }
        return now == TurnChanges.digest(dir + "/" + kept)
    }
    /// Where a person finds the copy.
    func place(_ path: String) -> String {
        guard let kept = manifest.items.last(where: { $0.path == path })?.kept else { return "in the Trash" }
        return "at " + (dir + "/" + kept as NSString).abbreviatingWithTildeInPath
    }
    /// Its copy goes. Only for a file that is known to be there as it was, or that nothing was done to.
    func drop(_ path: String) {
        guard let i = manifest.items.lastIndex(where: { $0.path == path }) else { return }
        if let kept = manifest.items[i].kept { try? FileManager.default.removeItem(atPath: dir + "/" + kept) }
        manifest.items.remove(at: i)
        save()
    }
    /// The digest of what was kept.
    func keptDigest(_ path: String) -> String? { manifest.items.last { $0.path == path }?.kept.flatMap { TurnChanges.digest(dir + "/" + $0) } }
    /// Puts one file back at once, whatever stands there now. False: it couldn't be, and its copy stays. The copy goes only
    /// when the file has been read again and is the same.
    func bringBack(_ path: String) -> Bool {
        guard let i = manifest.items.lastIndex(where: { $0.path == path }), let kept = manifest.items[i].kept else { return false }
        let fm = FileManager.default, from = dir + "/" + kept
        var st = stat()
        do {
            if lstat(path, &st) != 0 {      // with its permissions, tags and all
                try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try fm.copyItem(atPath: from, toPath: path)
            } else if let to = try? fm.destinationOfSymbolicLink(atPath: from) {
                unlink(path)
                try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: path, withDestinationPath: to)
            } else {
                if (try? fm.destinationOfSymbolicLink(atPath: path)) != nil { unlink(path) }
                try TurnChanges.put(try Data(contentsOf: URL(fileURLWithPath: from), options: .mappedIfSafe), at: path, mode: nil)
                if let m = (try? fm.attributesOfItem(atPath: from))?[.posixPermissions] { try? fm.setAttributes([.posixPermissions: m], ofItemAtPath: path) }
            }
        } catch { return false }
        // A folder has no digest; it was copied whole or not at all.
        var dirs: ObjCBool = false
        guard stands(path) || (fm.fileExists(atPath: from, isDirectory: &dirs) && dirs.boolValue && fm.fileExists(atPath: path)) else { return false }
        drop(path)
        return true
    }

    private init?(dir: String) {
        self.dir = dir
        shelf = Self.base
        ignored = []
        guard let d = FileManager.default.contents(atPath: dir + "/manifest.json"),
              let m = try? JSONDecoder().decode(Manifest.self, from: d) else { return nil }
        manifest = m
    }

    func isIgnored(_ path: String) -> Bool { ignored.contains(path) }

    /// Before a file is replaced: its contents are kept and the note is on disk. False: they couldn't be, so leave it.
    func willReplace(_ path: String, leaving: String?, trash: Bool) -> Bool {
        let fm = FileManager.default
        var st = stat()
        let exists = lstat(path, &st) == 0
        var item = Item(path: path, kept: nil, trash: nil, left: leaving, existed: exists)
        let secret = TurnSnapshots.isSecret(path) || isIgnored(path)
        if exists, !(trash && (secret || Int64(st.st_size) > Self.cloneCap)) {
            let name = String((manifest.items.compactMap { $0.kept.flatMap(Int.init) }.max() ?? manifest.items.count - 1) + 1)
            guard (try? fm.copyItem(atPath: path, toPath: dir + "/" + name)) != nil else { return false }
            item.kept = name
        }
        manifest.items.append(item)
        return save()
    }

    func trashed(_ path: String, at: String?) {
        guard let i = manifest.items.lastIndex(where: { $0.path == path }) else { return }
        manifest.items[i].trash = at
        save()
    }

    func cancel(_ path: String) {
        guard let i = manifest.items.lastIndex(where: { $0.path == path }) else { return }
        manifest.items[i].cancelled = true
        save()
    }

    /// Writing the earlier contents failed (a full disk): the file gets its own back.
    func rescue(_ path: String) {
        guard let item = manifest.items.last(where: { $0.path == path }) else { return }
        let fm = FileManager.default
        var st = stat()
        var back = false
        if let trash = item.trash { back = lstat(path, &st) != 0 && (try? fm.moveItem(atPath: trash, toPath: path)) != nil }
        else if item.kept == nil { back = lstat(path, &st) == 0 || !item.existed }      // it never got as far as the Trash
        else {
            if !stands(path), let kept = item.kept, let d = fm.contents(atPath: dir + "/" + kept) { try? TurnChanges.put(d, at: path, mode: nil) }
            back = stands(path)
        }
        // Else "Put back" goes on offering it: what stands there now is only what the failure left.
        if back { cancel(path) } else { left(path) }
    }

    /// What stands there now is what we left there.
    private func left(_ path: String) {
        guard let i = manifest.items.lastIndex(where: { $0.path == path }) else { return }
        manifest.items[i].left = TurnChanges.digest(path)
        save()
    }

    func close() {
        if manifest.items.isEmpty { try? FileManager.default.removeItem(atPath: dir) }
    }

    @discardableResult
    private func save() -> Bool {
        guard let d = try? JSONEncoder().encode(manifest) else { return false }
        return (try? d.write(to: URL(fileURLWithPath: dir + "/manifest.json"), options: .atomic)) != nil
    }

    private static func all(_ shelf: String = base) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: shelf)) ?? []).filter { Int($0) != nil }.sorted { Int($0)! > Int($1)! }
    }

    private static func prune(_ shelf: String) {
        for (i, n) in all(shelf).enumerated() where i >= (shelf == base ? 5 : 20) || Double(Int(n)!) / 1000 < Date().timeIntervalSince1970 - 7 * 86400 {
            try? FileManager.default.removeItem(atPath: shelf + "/" + n)
        }
    }

    /// The last undo of this turn that can still be put back.
    static func last(transcript: String, promptId: String) -> UndoLog? {
        for n in all() {
            guard let l = UndoLog(dir: base + "/" + n), l.manifest.transcript == transcript, l.manifest.promptId == promptId else { continue }
            return l.manifest.putBack || l.manifest.items.allSatisfy(\.cancelled) ? nil : l
        }
        return nil
    }

    var count: Int { manifest.items.filter { !$0.cancelled }.count }

    struct Result {
        var restored = 0; var changed: [String] = []; var failed: [String] = []; var refused: String?
        /// Where the copies of `failed` are.
        var places: [String] = []
        /// What to say about `failed`.
        var failure: String {
            let n = failed.prefix(3).joined(separator: ", ") + (failed.count > 3 ? " and \(failed.count - 3) more" : "")
            return places.first.map { "Couldn’t write \(n). \(failed.count == 1 ? "The copy is" : "The copies stay; the first is") \($0)." } ?? "Couldn’t write \(n)."
        }
    }

    /// Puts everything back as it was before the undo. A file changed since the undo is left alone.
    func putBack() -> Result {
        let fm = FileManager.default
        var r = Result(), back: [String] = []
        for item in manifest.items.reversed() where !item.cancelled {
            let name = (item.path as NSString).lastPathComponent
            func failed() { r.failed.append(name); r.places.append(place(item.path)) }
            if let why = RealData.refusal(.changeFile, at: item.path) { r.refused = why; failed(); continue }
            var st = stat()
            let exists = lstat(item.path, &st) == 0
            let now = exists ? TurnChanges.digest(item.path) ?? "unreadable" : nil
            if now != item.left { r.changed.append(name); continue }
            do {
                if let kept = item.kept {
                    let from = dir + "/" + kept
                    if let to = try? fm.destinationOfSymbolicLink(atPath: from) {
                        if exists { _ = try TurnChanges.trash(item.path) }
                        try fm.createSymbolicLink(atPath: item.path, withDestinationPath: to)
                    } else if exists {
                        try TurnChanges.put(try Data(contentsOf: URL(fileURLWithPath: from), options: .mappedIfSafe), at: item.path, mode: nil)
                        if let m = (try? fm.attributesOfItem(atPath: from))?[.posixPermissions] { try? fm.setAttributes([.posixPermissions: m], ofItemAtPath: item.path) }
                    } else {
                        try fm.createDirectory(atPath: (item.path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                        try fm.copyItem(atPath: from, toPath: item.path)
                    }
                } else if !item.existed {
                    if exists { _ = try TurnChanges.trash(item.path) }
                } else if let trash = item.trash, access(trash, F_OK) == 0 {
                    if exists { _ = try TurnChanges.trash(item.path) }
                    try fm.createDirectory(atPath: (item.path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    try fm.moveItem(atPath: trash, toPath: item.path)
                } else { failed(); continue }
                r.restored += 1
                back.append(item.path)
            } catch { failed(); left(item.path) }      // half written, by us: the next try may go over it
        }
        // Once all of it is back there is nothing more to offer; what failed can be tried again.
        if r.failed.isEmpty { if r.restored > 0 { manifest.putBack = true; save() } } else { back.forEach(cancel) }
        return r
    }
}

// MARK: - The undo confirm

/// "Undo Claude's last turn?": every file of the turn with what undoing does to it and a checkbox, in two groups.
/// Claude's own edits start checked, except where the file also holds somebody else's (it changed after the turn,
/// or its contents aren't what Claude's edits lead to). What else changed during the turn starts unchecked, with
/// what's known about who changed it and one button to check them all. Files whose earlier contents can't be had
/// can't be picked. The confirm button counts the checked files and is off at zero. A pop-up surface over the page
/// on a scrim, like PageDialog: Esc or a scrim click cancels, Return confirms.
@MainActor
final class TurnUndoDialog: NSView, MCoveringView {
    private let surface = MPopupSurface()
    private let stack = NSStackView()
    private var checks: [TurnChanges.Check] = []
    private var boxes: [MCheckbox?] = []
    private lazy var confirmButton = MButton("", style: .danger) { [weak self] in self?.finish(confirmed: true) }
    private let onConfirm: ([TurnChanges.Check]) -> Void

    @discardableResult
    static func present(in host: NSView, checks: [TurnChanges.Check], notes: [String], root: String?,
                        onConfirm: @escaping ([TurnChanges.Check]) -> Void) -> TurnUndoDialog {
        host.subviews.compactMap { $0 as? TurnUndoDialog }.forEach { $0.removeFromSuperview() }
        let d = TurnUndoDialog(checks: checks, notes: notes, root: root, width: min(DT.Size.row * 12, host.bounds.width - DT.Space.s32), onConfirm: onConfirm)
        d.frame = host.bounds
        d.autoresizingMask = [.width, .height]
        host.addSubview(d, positioned: .above, relativeTo: nil)
        d.layoutSubtreeIfNeeded()
        host.window?.makeFirstResponder(d)
        return d
    }

    private init(checks all: [TurnChanges.Check], notes: [String], root: String?, width: CGFloat, onConfirm: @escaping ([TurnChanges.Check]) -> Void) {
        let mine = all.filter { $0.state.entry.group == .claude }, also = all.filter { $0.state.entry.group == .also }
        checks = mine + also
        self.onConfirm = onConfirm
        super.init(frame: .zero)
        let inner = width - DT.Space.s24 * 2
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = DT.Space.s8
        stack.translatesAutoresizingMaskIntoConstraints = false

        let title = label("Undo Claude's last turn?", DT.font(.headline, .semibold), DT.text)
        stack.addArrangedSubview(title)
        var message = "The checked files go back to how they were before the turn; files that weren't there go to the Trash. Nothing else is touched, and you can put everything back afterwards."
        let held = mine.filter { $0.restorable && $0.caution != nil }.count
        if held > 0 { message += held == 1 ? " One of Claude's files also holds other changes, so it's unchecked." : " \(held) of Claude's files also hold other changes, so they're unchecked." }
        if !also.isEmpty { message += " Files under “\(Self.alsoTitle)” may be your work or another program's: check only the ones you want undone." }
        stack.addArrangedSubview(wrapping(message, DT.font(.body), DT.muted, width: inner))

        // The file rows, scrolling past eight.
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 0
        list.translatesAutoresizingMaskIntoConstraints = false
        var rows: [NSView] = []
        for (i, c) in checks.enumerated() {
            // Titles only where there's something to tell apart.
            if i == 0, !also.isEmpty, !mine.isEmpty { rows.append(MSectionHeader("Changed by Claude")) }
            if i == mine.count {
                rows.append(MSectionHeader(Self.alsoTitle, accessory: also.contains(where: \.restorable)
                    ? MButton("Check all", style: .ghost) { [weak self] in self?.checkAll(from: mine.count) } : nil))
            }
            rows.append(makeRow(c, index: i, root: root))
        }
        for row in rows {
            row.translatesAutoresizingMaskIntoConstraints = false
            list.addArrangedSubview(row)
            // As wide as the list, which follows the clip: MScroll.reserve short of the knob.
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        MScroll.install(scroll)
        let doc = TurnListDoc()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(list)
        scroll.documentView = doc
        let listH = CGFloat(checks.count) * MRow.doubleHeight + CGFloat(rows.count - checks.count) * DT.Size.sectionHeader
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: doc.topAnchor),
            list.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            scroll.widthAnchor.constraint(equalToConstant: inner),
            scroll.heightAnchor.constraint(equalToConstant: min(listH, MRow.doubleHeight * 8)),
        ])
        stack.addArrangedSubview(scroll)
        stack.setCustomSpacing(DT.Space.s12, after: stack.arrangedSubviews[1])
        var last: NSView = scroll
        if !notes.isEmpty {
            let l = wrapping(notes.joined(separator: " "), DT.font(.footnote), DT.muted, width: inner)
            stack.addArrangedSubview(l)
            stack.setCustomSpacing(DT.Space.s12, after: scroll)
            last = l
        }

        let cancel = MButton("Cancel", style: .secondary) { [weak self] in self?.finish(confirmed: false) }
        let buttons = NSStackView(views: [NSView(), cancel, confirmButton])
        buttons.orientation = .horizontal
        buttons.spacing = DT.Space.s8
        stack.addArrangedSubview(buttons)
        buttons.widthAnchor.constraint(equalToConstant: inner).isActive = true
        stack.setCustomSpacing(DT.Space.s24, after: last)
        updateConfirm()

        addSubview(surface)
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        let m = surface.margin
        NSLayoutConstraint.activate([
            surface.centerXAnchor.constraint(equalTo: centerXAnchor),
            surface.centerYAnchor.constraint(equalTo: centerYAnchor),
            surface.widthAnchor.constraint(equalToConstant: width + m * 2),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: m + DT.Space.s24),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -(m + DT.Space.s24)),
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: m + DT.Space.s24),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -(m + DT.Space.s24)),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.sheet)
        setAccessibilityLabel("Undo Claude's last turn?")
    }

    required init?(coder: NSCoder) { fatalError() }

    private func makeRow(_ c: TurnChanges.Check, index i: Int, root: String?) -> MRow {
        let e = c.state.entry
        let shown = TurnChanges.display(e.path, root: root)
        let what: String
        if !c.restorable { what = "Can't be restored: " + (e.lost ?? "Claude Code no longer has its earlier copy") }
        else {
            let does = e.created ? (c.state.exists ? "Wasn't there before: moves to the Trash" : "Wasn't there before, already gone")
                : c.state.exists ? "Goes back to before the turn" : "Deleted: comes back"
            what = (c.caution ?? e.note).map { $0 + ". " + does } ?? does
        }
        guard c.restorable else {
            boxes.append(nil)
            let row = MRow(shown, subtitle: what, leading: .symbol("exclamationmark.triangle"))
            row.style = .double
            row.isDimmed = true
            return row
        }
        let box = MCheckbox(isChecked: c.caution == nil, label: shown)
        box.onChange = { [weak self] _ in self?.updateConfirm() }
        boxes.append(box)
        let row = MRow(shown, subtitle: what, leading: .view(box)) { [weak self, weak box] in
            box?.isChecked.toggle()
            self?.updateConfirm()
        }
        row.style = .double
        row.toolTip = e.path + "\n" + what
        return row
    }

    private static let alsoTitle = "Also changed during this turn"

    private var picked: [TurnChanges.Check] {
        zip(checks, boxes).compactMap { c, b in (b?.isChecked ?? false) ? c : nil }
    }

    /// Checks the second group, or unchecks it when everything in it is checked.
    private func checkAll(from first: Int) {
        let all = boxes[first...].compactMap { $0 }
        let on = !all.allSatisfy(\.isChecked)
        all.forEach { $0.isChecked = on }
        updateConfirm()
    }

    private func updateConfirm() {
        let n = picked.count
        confirmButton.title = n == 1 ? "Undo 1 file" : "Undo \(n) files"
        confirmButton.isEnabled = n > 0
    }

    private func finish(confirmed: Bool) {
        let chosen = picked
        let w = window
        let host = MFocus.overlayHost(of: self)
        removeFromSuperview()
        if let w, w.firstResponder == nil || w.firstResponder === w { w.makeFirstResponder(host) }
        if confirmed, !chosen.isEmpty { onConfirm(chosen) }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    let isCovering = true
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); OverlayHover.track(self) }
    override func draw(_ dirtyRect: NSRect) { DT.scrim.setFill(); bounds.fill() }
    override func mouseDown(with event: NSEvent) {
        if !surface.frame.contains(convert(event.locationInWindow, from: nil)) { finish(confirmed: false) }
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: finish(confirmed: false)
        case 36, 76: if confirmButton.isEnabled { finish(confirmed: true) }
        default: super.keyDown(with: event)
        }
    }
    override func cancelOperation(_ sender: Any?) { finish(confirmed: false) }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    // Debug socket (DiffDebug): describe, toggle a row, press a button.
    var debugText: String {
        "turn-undo: " + zip(checks, boxes).map { c, b in
            "\(b.map { $0.isChecked ? "[x]" : "[ ]" } ?? "[-]") \((c.state.entry.path as NSString).lastPathComponent)\(c.changedSince ? " (changed since)" : "")\(c.state.entry.created ? " (created)" : "")\(c.state.entry.group == .also ? " (also)" : "")\(c.caution.map { " <\($0)>" } ?? "")"
        }.joined(separator: ", ") + " | [\(confirmButton.title)\(confirmButton.isEnabled ? "" : ", off")]"
    }

    func debugToggle(_ i: Int) -> Bool {
        guard i >= 0, i < boxes.count, let b = boxes[i] else { return false }
        b.isChecked.toggle()
        updateConfirm()
        return true
    }

    func debugPress(confirm: Bool) { if !confirm || confirmButton.isEnabled { finish(confirmed: confirm) } }
}

extension TurnChanges {
    /// A path for the list: relative to the project root when inside it, else with ~.
    nonisolated static func display(_ path: String, root: String?) -> String {
        if let root {
            let r = normalize(root + "/x").dropLast(2)
            if path.hasPrefix(r + "/") { return String(path.dropFirst(r.count + 1)) }
            if path.hasPrefix(root + "/") { return String(path.dropFirst(root.count + 1)) }
        }
        return (path as NSString).abbreviatingWithTildeInPath
    }
}

private final class TurnListDoc: NSView {
    override var isFlipped: Bool { true }
}
