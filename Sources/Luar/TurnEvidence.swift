import CryptoKit
import Foundation

// G5 / R-1: which of a turn's changes are Claude's for certain, read from the transcripts.
//
// - Its edit tools (Edit, Write, MultiEdit, NotebookEdit), in the session's own transcript and in its subagents'
//   (<transcript without .jsonl>/subagents/**/agent-*.jsonl). Claude Code's file history doesn't cover subagents.
// - Replaying those edits on the file's pre-turn contents says whether they explain what's there now. If they do,
//   nobody else changed the file; if they don't, something else did and undoing would lose that too.
// - Newer versions of Claude Code also note which files changed while a shell command ran (`bashEditDiff`, and
//   `subagent_file_changes` for a whole subagent). That's a hint, not proof: anything else running at the time
//   counts too. The page shows it as a hint.

enum TurnEvidence {
    enum Op: Equatable {
        case write(String)
        case edits([Edit])
        /// Known to have changed the file, not how.
        case opaque
    }
    struct Edit: Equatable { var old: String; var new: String; var all: Bool }

    /// One edit tool call that went through.
    struct Touch: Equatable {
        var path: String
        var start: Date
        var end: Date
        var op: Op
        /// What the file held before, when the transcript says.
        var original: Data?
        var created: Bool
        var agent: Bool
    }

    /// A file Claude Code saw change while a command of Claude's ran.
    struct Hint: Equatable { var command: String?; var agent: Bool }

    struct Found {
        var touches: [Touch] = []
        var hints: [String: Hint] = [:]
        /// Shell commands in the main transcript.
        var shellCommands = 0
    }

    private static let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]
    private static let originalCap = 256 << 10

    // MARK: Reading

    /// The last session read: a refresh while nothing was written costs a few stats.
    private static let memo = Locked<(key: String, found: Found)?>(nil)

    private static let pathMemo = Locked<[String: Set<String>]>([:])

    /// Everything Claude is known to have changed since `since`, in a session and its subagents.
    static func read(transcript: String, since: Date) -> Found {
        let files = [transcript] + subagents(of: transcript, since: since)
        var key = "\(since.timeIntervalSince1970)"
        for f in files { var st = stat(); if stat(f, &st) == 0 { key += "|\(f):\(st.st_size)" } }
        if let m = memo.get(), m.key == key { return m.found }
        var out = Found()
        for (i, f) in files.enumerated() {
            parse(i == 0 ? lines(of: f, since: since) : allLines(f), since: since, agent: i > 0, into: &out)
        }
        out.touches.sort { $0.end < $1.end }
        memo.set((key, out))
        return out
    }

    /// Paths another session changed with its edit tools between two times.
    static func paths(transcript: String, from: Date, to: Date?) -> Set<String> {
        var st = stat()
        guard stat(transcript, &st) == 0, Double(st.st_mtimespec.tv_sec) >= from.timeIntervalSince1970 - 1 else { return [] }
        // Asked again on every refresh of the page: once a time span is over, its answer only grows with the file.
        let key = "\(transcript):\(st.st_size):\(from.timeIntervalSince1970):\(to?.timeIntervalSince1970 ?? 0)"
        if let hit = pathMemo.get()[key] { return hit }
        var out = Found()
        parse(lines(of: transcript, since: from), since: from, agent: false, into: &out)
        for f in subagents(of: transcript, since: from) { parse(allLines(f), since: from, agent: true, into: &out) }
        let found = Set(out.touches.filter { t in to.map { t.start <= $0 } ?? true }.map(\.path))
        var all = pathMemo.get()
        if all.count >= 16 { all = [:] }
        all[key] = found
        pathMemo.set(all)
        return found
    }

    private static func subagents(of transcript: String, since: Date) -> [String] {
        let dir = (transcript as NSString).deletingPathExtension + "/subagents"
        guard let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var out: [String] = []
        for case let u as URL in walk where u.pathExtension == "jsonl" {
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantFuture
            if m >= since { out.append(u.path) }
        }
        return out.sorted()
    }

    private static func allLines(_ path: String) -> [Data] {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe), d.count <= 128 << 20 else { return [] }
        return d.split(separator: 10, omittingEmptySubsequences: true)
    }

    private static func lines(of path: String, since: Date) -> [Data] {
        let iso = formatter()
        let limit = Data(iso.string(from: since).utf8)
        let mark = Data("\"timestamp\":\"".utf8)
        /// Every time in the line is before `since` (times are UTC, so they sort as text).
        func older(_ l: Data) -> Bool {
            var at = l.startIndex, any = false
            while let r = l.range(of: mark, in: at..<l.endIndex) {
                any = true
                let t = l[r.upperBound..<min(r.upperBound + limit.count, l.endIndex)]
                if !t.lexicographicallyPrecedes(limit) { return false }
                at = r.upperBound
            }
            return any
        }
        return TurnChanges.tailLines(path, from: older) ?? allLines(path)
    }

    private static func formatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }

    private static func parse(_ lines: [Data], since: Date, agent: Bool, into out: inout Found) {
        let iso = formatter()
        let wanted = ["\"tool_use\"", "\"tool_result\"", "\"subagent_file_changes\""].map { Data($0.utf8) }
        var pending: [String: (name: String, input: [String: Any], at: Date)] = [:]
        func hint(_ d: Any?, _ command: String?) {
            for p in (d as? [String: Any])?["changedFiles"] as? [String] ?? [] {
                let path = TurnChanges.normalize(p)
                if out.hints[path]?.command == nil { out.hints[path] = Hint(command: command, agent: agent || command == nil) }
            }
        }
        for l in lines {
            // Most lines are text and results of other tools; only parse those that can matter.
            guard wanted.contains(where: { l.range(of: $0) != nil }),
                  let j = (try? JSONSerialization.jsonObject(with: l)) as? [String: Any],
                  let at = (j["timestamp"] as? String).flatMap({ iso.date(from: $0) }), at >= since.addingTimeInterval(-1) else { continue }
            if j["subtype"] as? String == "subagent_file_changes" { hint(j["bashEditDiff"], nil); continue }
            let content = (j["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            for c in content {
                switch c["type"] as? String {
                case "tool_use":
                    guard let id = c["id"] as? String, let name = c["name"] as? String, editTools.contains(name) || name == "Bash" else { continue }
                    if name == "Bash", !agent { out.shellCommands += 1 }
                    pending[id] = (name, c["input"] as? [String: Any] ?? [:], at)
                case "tool_result":
                    guard let id = c["tool_use_id"] as? String, let call = pending.removeValue(forKey: id) else { continue }
                    let r = j["toolUseResult"] as? [String: Any]
                    if call.name == "Bash" { hint(r?["bashEditDiff"], call.input["command"] as? String); continue }
                    if c["is_error"] as? Bool == true { continue }
                    guard let p = (call.input["file_path"] ?? call.input["notebook_path"]) as? String else { continue }
                    let original = (r?["originalFile"] as? String).map { Data($0.utf8) }
                    out.touches.append(Touch(path: TurnChanges.normalize(p), start: call.at, end: at, op: op(call.name, call.input),
                                             original: original.flatMap { $0.count <= originalCap ? $0 : nil },
                                             created: r?["type"] as? String == "create", agent: agent))
                default: break
                }
            }
        }
    }

    private static func op(_ name: String, _ i: [String: Any]) -> Op {
        func edit(_ d: [String: Any]) -> Edit? {
            guard let o = d["old_string"] as? String, let n = d["new_string"] as? String else { return nil }
            return Edit(old: o, new: n, all: d["replace_all"] as? Bool ?? false)
        }
        switch name {
        case "Write": return (i["content"] as? String).map { .write($0) } ?? .opaque
        case "Edit": return edit(i).map { .edits([$0]) } ?? .opaque
        case "MultiEdit":
            let all = i["edits"] as? [[String: Any]] ?? []
            let e = all.compactMap(edit)
            return e.count == all.count && !e.isEmpty ? .edits(e) : .opaque
        default: return .opaque
        }
    }

    // MARK: Replaying

    /// The file's contents after these edits on `before`, or nil when that can't be told (an edit that doesn't
    /// apply as written, a notebook, a file that isn't text).
    static func replay(_ touches: [Touch], on before: Data?) -> Data? {
        // Nothing before the last whole-file write matters.
        var rest = touches[...]
        var text: String?
        if let i = touches.lastIndex(where: { if case .write = $0.op { return true } else { return false } }), case .write(let s) = touches[i].op {
            text = s
            rest = touches[(i + 1)...]
        } else if let before { text = String(data: before, encoding: .utf8) } else { text = "" }
        guard var s = text else { return nil }
        for t in rest {
            guard case .edits(let all) = t.op else { return nil }
            for e in all {
                if e.old.isEmpty { guard s.isEmpty else { return nil }; s = e.new; continue }
                guard let r = s.range(of: e.old, options: .literal) else { return nil }
                if e.all { s = s.replacingOccurrences(of: e.old, with: e.new, options: .literal) } else { s.replaceSubrange(r, with: e.new) }
            }
        }
        return Data(s.utf8)
    }
}
