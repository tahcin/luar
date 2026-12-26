import Foundation

// Parsing of Claude Code session transcripts (<configDir>/projects/<encoded cwd>/<sessionId>.jsonl)
// for the inspector (spec 8.4 q3) and the resume list (spec 5.3).
//
// What the transcripts hold (Claude Code 2.1.29x–2.1.30x, checked 2026-10-18):
// - One JSON object per line. Conversation lines have `type` user / assistant / attachment / system,
//   plus `uuid`, `parentUuid`, `isSidechain`, `sessionId`, `cwd`, `timestamp` (ISO 8601), `version`.
// - Assistant lines carry `message.{id, model, content[], usage, stop_reason}` and `requestId`. A message
//   with several content blocks is written as several lines with the same id and usage: count it once.
// - Tool calls are `content[]` items `{type: "tool_use", id, name, input}`; their results come back in a
//   later user line as `{type: "tool_result", tool_use_id, is_error?}` with a structured copy in the
//   line's top-level `toolUseResult`.
//     Edit  → toolUseResult.structuredPatch[].lines ("+…" / "-…" / " …")
//     Write → toolUseResult.{type: "create"|"update", structuredPatch}
//     Agent → toolUseResult.{agentId, status: "async_launched"|…, isAsync, resolvedModel}
// - Background agent completion arrives as a user line whose text starts with "<task-notification>"
//   and contains <task-id>…</task-id> and <status>completed|failed|killed|stopped</status>.
// - Metadata lines: {type: "custom-title", customTitle}, {type: "ai-title", aiTitle},
//   {type: "last-prompt", lastPrompt}, {type: "agent-name", agentName},
//   {type: "cost-state", totalCostUSD, totalLinesAdded, totalLinesRemoved, modelUsage, …},
//   {type: "system", subtype: "turn_duration" | "compact_boundary" | …}.
// - Big noise lines (`api-request-blob`, `attachment`, `file-history-snapshot`) are skipped unparsed.
// - Task lists: TodoWrite (input.todos[]), TaskCreate/TaskUpdate (Claude Code task tools) and, in the
//   Claude desktop app, mcp__ccd_turn__update_plan (input.items[] / advance / done / start).

struct TranscriptTask: Equatable {
    enum Status: String { case pending, inProgress = "in_progress", completed }
    var id: String
    var content: String
    var activeForm: String?
    var status: Status

    static func status(_ raw: String?) -> Status {
        switch raw ?? "" {
        case "in_progress", "in-progress", "active", "running": return .inProgress
        case "completed", "done", "complete": return .completed
        default: return .pending
        }
    }
}

struct FileChange: Equatable {
    var path: String
    var edits = 0
    var added = 0
    var removed = 0
    var created = false
    var lastTool = ""
    var lastAt: Date?
}

struct AgentLaunch: Equatable {
    enum State: String { case running, completed, failed, killed }
    var toolUseId: String
    var agentId: String?
    var agentType: String
    var description: String
    var background: Bool
    var model: String?
    var launchedAt: Date?
    var state: State = .running
}

struct TranscriptSummary: Equatable {
    var sessionId: String?
    var cwd: String?
    var version: String?
    var model: String?
    /// Context size now: input + cache read + cache write of the last main-chain assistant message.
    var contextTokens = 0
    /// Every assistant message counted once.
    var totalTokens = TokenCounts()
    var assistantMessages = 0
    var tasks: [TranscriptTask] = []
    /// Which tool the task list came from: "TodoWrite", "TaskCreate", "update_plan".
    var taskSource: String?
    var files: [FileChange] = []
    var linesAdded: Int { files.reduce(0) { $0 + $1.added } }
    var linesRemoved: Int { files.reduce(0) { $0 + $1.removed } }
    var agents: [AgentLaunch] = []
    var customTitle: String?
    var aiTitle: String?
    var title: String? { customTitle ?? aiTitle }
    var firstPrompt: String?
    var lastPrompt: String?
    /// From the latest `cost-state` line, when Claude Code wrote one.
    var costUSD: Double?
    var costLinesAdded: Int?
    var costLinesRemoved: Int?
    var turns = 0
    var compactions = 0
    var lastActivity: Date?
}

/// Incremental reader of one transcript. Not thread-safe: call `update()` from one queue
/// (TranscriptWatcher does it on a private utility queue). Each call reads only bytes appended since
/// the last one; a file that shrinks (rewritten) is read again from the start.
final class TranscriptReader {
    let path: String
    private(set) var summary = TranscriptSummary()
    private(set) var offset: UInt64 = 0

    private var seenMessages = Set<String>()
    private var pendingTools: [String: (name: String, input: [String: Any], at: Date?)] = [:]
    private var fileIndex: [String: Int] = [:]
    private var agentIndex: [String: Int] = [:]      // toolUseId → index
    private var agentById: [String: Int] = [:]       // agentId → index
    private var taskSeq = 0

    init(path: String) { self.path = path }

    /// Reads appended lines. Returns true if the summary changed.
    @discardableResult
    func update() -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value else { return false }
        if size < offset { reset() }
        guard size > offset, let fh = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? fh.close() }
        let before = summary
        try? fh.seek(toOffset: offset)
        var carry = Data()
        var pos = offset
        while true {
            let more: Bool = autoreleasepool {
                guard let chunk = try? fh.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                var buf = carry
                buf.append(chunk)
                var consumed = 0
                buf.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    guard let base = raw.baseAddress else { return }
                    let n = raw.count
                    var start = 0
                    while start < n, let nl = memchr(base + start, 0x0A, n - start) {
                        let end = base.distance(to: UnsafeRawPointer(nl))
                        if end > start { handleLine(UnsafeRawBufferPointer(start: base + start, count: end - start)) }
                        start = end + 1
                    }
                    consumed = start
                }
                pos += UInt64(consumed)
                carry = buf.subdata(in: consumed..<buf.count)
                return true
            }
            if !more { break }
        }
        offset = pos   // a trailing partial line stays unread until its newline arrives
        return summary != before
    }

    private func reset() {
        summary = TranscriptSummary()
        offset = 0
        seenMessages = []; pendingTools = [:]; fileIndex = [:]; agentIndex = [:]; agentById = [:]; taskSeq = 0
    }

    // MARK: line handling

    private static let interesting: [String] = ["\"tool_use\"", "\"tool_result\"", "\"usage\"", "\"cost-state\"",
                                                "\"custom-title\"", "\"ai-title\"", "\"last-prompt\"",
                                                "\"turn_duration\"", "\"compact_boundary\"", "\"type\":\"user\""]
    private static let skipPrefixes: [String] = ["{\"type\":\"api-request", "{\"type\":\"file-history",
                                                 "{\"type\":\"queue-operation\"", "{\"type\":\"atis-latch\"",
                                                 "{\"type\":\"frame-link\"", "{\"type\":\"agent-name\"",
                                                 "{\"type\":\"mode\"", "{\"type\":\"permission-mode\""]

    private func handleLine(_ line: UnsafeRawBufferPointer) {
        guard let base = line.baseAddress else { return }
        for p in Self.skipPrefixes where line.count >= p.utf8.count && memcmp(base, p, p.utf8.count) == 0 { return }
        guard Self.interesting.contains(where: { memmem(base, line.count, $0, $0.utf8.count) != nil }) else { return }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { return }
        handle(obj)
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()
    static func date(_ s: Any?) -> Date? {
        guard let s = s as? String else { return nil }
        return iso.date(from: s) ?? isoPlain.date(from: s)
    }

    private func handle(_ o: [String: Any]) {
        let type = o["type"] as? String ?? ""
        let at = Self.date(o["timestamp"])
        if summary.sessionId == nil, let s = o["sessionId"] as? String { summary.sessionId = s }
        if let c = o["cwd"] as? String, o["isSidechain"] as? Bool != true { summary.cwd = c }
        if let v = o["version"] as? String { summary.version = v }
        switch type {
        case "custom-title": summary.customTitle = o["customTitle"] as? String ?? summary.customTitle
        case "ai-title": summary.aiTitle = o["aiTitle"] as? String ?? summary.aiTitle
        case "last-prompt": summary.lastPrompt = (o["lastPrompt"] as? String).map { Self.clip($0) } ?? summary.lastPrompt
        case "cost-state":
            summary.costUSD = (o["totalCostUSD"] as? NSNumber)?.doubleValue
            summary.costLinesAdded = (o["totalLinesAdded"] as? NSNumber)?.intValue
            summary.costLinesRemoved = (o["totalLinesRemoved"] as? NSNumber)?.intValue
        case "system":
            switch o["subtype"] as? String {
            case "turn_duration": summary.turns += 1
            case "compact_boundary": summary.compactions += 1
            default: break
            }
        case "assistant": handleAssistant(o, at)
        case "user": handleUser(o, at)
        default: break
        }
        if let at, type == "assistant" || type == "user" { summary.lastActivity = max(summary.lastActivity ?? at, at) }
    }

    private func handleAssistant(_ o: [String: Any], _ at: Date?) {
        guard let msg = o["message"] as? [String: Any] else { return }
        let sidechain = o["isSidechain"] as? Bool == true
        let model = msg["model"] as? String
        if let u = msg["usage"] as? [String: Any], model != "<synthetic>" {
            func n(_ k: String) -> Int { (u[k] as? NSNumber)?.intValue ?? 0 }
            let key = "\(msg["id"] as? String ?? ""):\(o["requestId"] as? String ?? "")"
            if key == ":" || seenMessages.insert(key).inserted {
                summary.totalTokens = summary.totalTokens + TokenCounts(
                    input: n("input_tokens"), output: n("output_tokens"),
                    cacheRead: n("cache_read_input_tokens"), cacheWrite: n("cache_creation_input_tokens"))
                summary.assistantMessages += 1
            }
            if !sidechain {
                summary.contextTokens = n("input_tokens") + n("cache_read_input_tokens") + n("cache_creation_input_tokens")
                if let model { summary.model = model }
            }
        }
        guard let content = msg["content"] as? [[String: Any]] else { return }
        for c in content where c["type"] as? String == "tool_use" {
            guard let id = c["id"] as? String, let name = c["name"] as? String else { continue }
            let input = c["input"] as? [String: Any] ?? [:]
            pendingTools[id] = (name, input, at)
            toolCalled(id: id, name: name, input: input, at: at)
        }
    }

    private func handleUser(_ o: [String: Any], _ at: Date?) {
        guard let msg = o["message"] as? [String: Any] else { return }
        let sidechain = o["isSidechain"] as? Bool == true
        if let text = Self.promptText(msg["content"]) {
            if text.hasPrefix("<task-notification>") { taskNotification(text) }
            else if summary.firstPrompt == nil, !sidechain, o["isMeta"] as? Bool != true, !text.hasPrefix("<") {
                summary.firstPrompt = Self.clip(text)
            }
        }
        guard let content = msg["content"] as? [[String: Any]] else { return }
        for c in content where c["type"] as? String == "tool_result" {
            guard let id = c["tool_use_id"] as? String, let call = pendingTools.removeValue(forKey: id) else { continue }
            let isError = c["is_error"] as? Bool == true
            toolReturned(id: id, name: call.name, input: call.input, result: o["toolUseResult"],
                         resultContent: c["content"], isError: isError, at: at ?? call.at)
        }
    }

    // MARK: tools

    private func toolCalled(id: String, name: String, input: [String: Any], at: Date?) {
        switch name {
        case "TodoWrite":
            guard let todos = input["todos"] as? [[String: Any]] else { return }
            summary.taskSource = "TodoWrite"
            summary.tasks = todos.enumerated().map { i, t in
                TranscriptTask(id: t["id"] as? String ?? "\(i + 1)", content: t["content"] as? String ?? "",
                               activeForm: t["activeForm"] as? String, status: TranscriptTask.status(t["status"] as? String))
            }
        case "TaskUpdate":
            guard let tid = (input["taskId"] as? String) ?? (input["taskId"] as? NSNumber)?.stringValue,
                  let i = summary.tasks.firstIndex(where: { $0.id == tid }) else { return }
            if let s = input["status"] as? String {
                if s == "deleted" { summary.tasks.remove(at: i); return }
                summary.tasks[i].status = TranscriptTask.status(s)
            }
            if let s = input["subject"] as? String { summary.tasks[i].content = s }
            if let s = input["activeForm"] as? String { summary.tasks[i].activeForm = s }
        case "mcp__ccd_turn__update_plan":
            summary.taskSource = "update_plan"
            if let items = input["items"] as? [[String: Any]] {
                summary.tasks = items.enumerated().map { i, t in
                    TranscriptTask(id: "\(i + 1)", content: t["content"] as? String ?? "", activeForm: nil,
                                   status: TranscriptTask.status(t["status"] as? String))
                }
            }
            if let done = input["done"] as? [NSNumber] {
                for d in done where d.intValue >= 1 && d.intValue <= summary.tasks.count {
                    summary.tasks[d.intValue - 1].status = .completed
                }
            }
            if input["advance"] as? Bool == true {
                if let i = summary.tasks.firstIndex(where: { $0.status == .inProgress }) { summary.tasks[i].status = .completed }
                if let j = summary.tasks.firstIndex(where: { $0.status == .pending }) { summary.tasks[j].status = .inProgress }
            }
            if let s = (input["start"] as? NSNumber)?.intValue, s >= 1, s <= summary.tasks.count {
                summary.tasks[s - 1].status = .inProgress
            }
        case "Agent", "Task":
            guard input["prompt"] != nil || input["subagent_type"] != nil else { return }
            let a = AgentLaunch(toolUseId: id, agentId: nil,
                                agentType: input["subagent_type"] as? String ?? "general-purpose",
                                description: input["description"] as? String ?? input["name"] as? String ?? "",
                                background: input["run_in_background"] as? Bool ?? false,
                                model: input["model"] as? String, launchedAt: at)
            agentIndex[id] = summary.agents.count
            summary.agents.append(a)
        default: break
        }
    }

    private func toolReturned(id: String, name: String, input: [String: Any], result: Any?, resultContent: Any?,
                              isError: Bool, at: Date?) {
        let r = result as? [String: Any]
        switch name {
        case "Edit", "Write", "MultiEdit", "NotebookEdit":
            guard !isError else { return }
            let path = input["file_path"] as? String ?? input["notebook_path"] as? String ?? r?["filePath"] as? String
            guard let path else { return }
            var added = 0, removed = 0
            if let patch = r?["structuredPatch"] as? [[String: Any]], !patch.isEmpty {
                for hunk in patch {
                    for l in hunk["lines"] as? [String] ?? [] {
                        if l.hasPrefix("+") { added += 1 } else if l.hasPrefix("-") { removed += 1 }
                    }
                }
            } else if name == "Write", let content = input["content"] as? String {
                added = Self.lineCount(content)
            } else if name == "Edit" {
                added = Self.lineCount(input["new_string"] as? String ?? "")
                removed = Self.lineCount(input["old_string"] as? String ?? "")
            } else if name == "MultiEdit", let edits = input["edits"] as? [[String: Any]] {
                for e in edits {
                    added += Self.lineCount(e["new_string"] as? String ?? "")
                    removed += Self.lineCount(e["old_string"] as? String ?? "")
                }
            }
            let i: Int
            if let existing = fileIndex[path] { i = existing } else {
                i = summary.files.count
                fileIndex[path] = i
                summary.files.append(FileChange(path: path))
            }
            summary.files[i].edits += 1
            summary.files[i].added += added
            summary.files[i].removed += removed
            summary.files[i].lastTool = name
            summary.files[i].lastAt = at
            if name == "Write", r?["type"] as? String == "create" { summary.files[i].created = true }
        case "TaskCreate":
            guard !isError else { return }
            taskSeq += 1
            var tid = "\(taskSeq)"
            if let task = r?["task"] as? [String: Any], let v = (task["id"] as? String) ?? (task["id"] as? NSNumber)?.stringValue {
                tid = v
            } else if let v = (r?["id"] as? String) ?? (r?["taskId"] as? String) {
                tid = v
            } else if let text = Self.resultText(resultContent),
                      let m = text.range(of: #"#(\d+)"#, options: .regularExpression) {
                tid = String(text[m].dropFirst())
            }
            summary.taskSource = "TaskCreate"
            summary.tasks.append(TranscriptTask(id: tid, content: input["subject"] as? String ?? input["description"] as? String ?? "",
                                                activeForm: input["activeForm"] as? String, status: .pending))
        case "Agent", "Task":
            guard let i = agentIndex[id] else { return }
            if isError { summary.agents[i].state = .failed; return }
            if let aid = r?["agentId"] as? String {
                summary.agents[i].agentId = aid
                agentById[aid] = i
            }
            if let m = r?["resolvedModel"] as? String { summary.agents[i].model = m }
            if r?["isAsync"] as? Bool == true { summary.agents[i].background = true }
            switch r?["status"] as? String {
            case "completed": summary.agents[i].state = .completed
            case "failed", "error": summary.agents[i].state = .failed
            case "killed", "stopped": summary.agents[i].state = .killed
            case nil where r?["isAsync"] as? Bool != true: summary.agents[i].state = .completed   // foreground agent returned
            default: break
            }
        default: break
        }
    }

    private func taskNotification(_ text: String) {
        func tag(_ name: String) -> String? {
            guard let a = text.range(of: "<\(name)>"), let b = text.range(of: "</\(name)>", range: a.upperBound..<text.endIndex)
            else { return nil }
            return String(text[a.upperBound..<b.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let tid = tag("task-id"), let i = agentById[tid] else { return }
        switch tag("status") {
        case "completed": summary.agents[i].state = .completed
        case "failed": summary.agents[i].state = .failed
        case "killed", "stopped": summary.agents[i].state = .killed
        default: break
        }
    }

    // MARK: helpers

    static func promptText(_ content: Any?) -> String? {
        if let s = content as? String { return s }
        if let arr = content as? [[String: Any]] {
            for c in arr where c["type"] as? String == "text" { return c["text"] as? String }
        }
        return nil
    }

    static func resultText(_ content: Any?) -> String? { promptText(content) }

    static func clip(_ s: String, _ n: Int = 200) -> String {
        let one = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return one.count > n ? String(one.prefix(n - 1)) + "…" : one
    }

    static func lineCount(_ s: String) -> Int {
        guard !s.isEmpty else { return 0 }
        return s.reduce(0) { $1 == "\n" ? $0 + 1 : $0 } + (s.hasSuffix("\n") ? 0 : 1)
    }

    // MARK: cheap head/tail reads for the resume list

    struct Head: Equatable {
        var sessionId: String?
        var cwd: String?
        var firstPrompt: String?
        var title: String?
        var lastPrompt: String?
        var startedAt: Date?
    }

    /// First user prompt and cwd from the top of the file, latest title from its end.
    /// Reads at most `headBytes` + `tailBytes`, never the whole file.
    static func head(of path: String, headBytes: Int = 512 << 10, tailBytes: Int = 128 << 10) -> Head {
        var h = Head()
        guard let fh = FileHandle(forReadingAtPath: path) else { return h }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        try? fh.seek(toOffset: 0)
        let headData = (try? fh.read(upToCount: headBytes)) ?? Data()
        var customTitle: String?, aiTitle: String?
        func scan(_ data: Data, fromHead: Bool) {
            for lineSub in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
                let line = Data(lineSub)
                guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                let type = o["type"] as? String
                switch type {
                case "custom-title": customTitle = o["customTitle"] as? String ?? customTitle
                case "ai-title": aiTitle = o["aiTitle"] as? String ?? aiTitle
                case "last-prompt": h.lastPrompt = (o["lastPrompt"] as? String).map { clip($0) } ?? h.lastPrompt
                case "user" where fromHead:
                    if h.sessionId == nil { h.sessionId = o["sessionId"] as? String }
                    if h.cwd == nil { h.cwd = o["cwd"] as? String }
                    if h.startedAt == nil { h.startedAt = date(o["timestamp"]) }
                    if h.firstPrompt == nil, o["isSidechain"] as? Bool != true, o["isMeta"] as? Bool != true,
                       let text = promptText((o["message"] as? [String: Any])?["content"]), !text.hasPrefix("<"),
                       !text.isEmpty {
                        h.firstPrompt = clip(text)
                    }
                default:
                    if fromHead, h.cwd == nil, let c = o["cwd"] as? String { h.cwd = c }
                    if fromHead, h.sessionId == nil, let s = o["sessionId"] as? String { h.sessionId = s }
                }
            }
        }
        scan(headData, fromHead: true)
        if size > UInt64(headData.count) {
            let start = max(UInt64(headData.count), size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0)
            try? fh.seek(toOffset: start)
            if var tail = try? fh.read(upToCount: Int(size - start)) {
                if start > 0, let nl = tail.firstIndex(of: 0x0A) { tail = tail.subdata(in: (nl + 1)..<tail.endIndex) }
                scan(tail, fromHead: false)
            }
        }
        h.title = customTitle ?? aiTitle
        return h
    }

    // MARK: debug

    /// Structure-only dump (counts and field names, no transcript text) of the newest transcript of
    /// each account, read twice to show the incremental path costs nothing when nothing changed.
    static func debugDump() -> String {
        var out = ["TranscriptReader debug"]
        for account in AccountDiscovery.discover() {
            let root = account.dir.appendingPathComponent("projects")
            let fm = FileManager.default
            var newest: (Date, String)?
            for p in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
                let dir = root.appendingPathComponent(p)
                for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".jsonl") {
                    let fp = dir.appendingPathComponent(f).path
                    let m = ((try? fm.attributesOfItem(atPath: fp))?[.modificationDate] as? Date) ?? .distantPast
                    if newest == nil || m > newest!.0 { newest = (m, fp) }
                }
            }
            guard let path = newest?.1 else { out.append("[\(account.name)] no transcripts"); continue }
            let r = TranscriptReader(path: path)
            let t0 = Date()
            r.update()
            let dt = Date().timeIntervalSince(t0)
            let t1 = Date()
            let again = r.update()
            let dt2 = Date().timeIntervalSince(t1)
            let s = r.summary
            out.append("[\(account.name)] newest transcript: \(r.offset) bytes, first read \(Int(dt * 1000)) ms, "
                       + "re-read changed=\(again) \(Int(dt2 * 1000)) ms")
            out.append("  version=\(s.version ?? "-") model=\(s.model ?? "-") context=\(s.contextTokens) "
                       + "total=\(s.totalTokens.total) assistantMsgs=\(s.assistantMessages) turns=\(s.turns) compactions=\(s.compactions)")
            out.append("  tasks=\(s.tasks.count) source=\(s.taskSource ?? "-") statuses="
                       + Dictionary(grouping: s.tasks, by: \.status.rawValue).mapValues(\.count).description)
            out.append("  files=\(s.files.count) +\(s.linesAdded) -\(s.linesRemoved) created=\(s.files.filter(\.created).count)"
                       + " cost-state lines=\(s.costLinesAdded.map(String.init) ?? "-")/\(s.costLinesRemoved.map(String.init) ?? "-")")
            out.append("  agents=\(s.agents.count) background=\(s.agents.filter(\.background).count) states="
                       + Dictionary(grouping: s.agents, by: \.state.rawValue).mapValues(\.count).description
                       + " withAgentId=\(s.agents.filter { $0.agentId != nil }.count)")
            out.append("  title? \(s.title != nil) firstPrompt chars=\(s.firstPrompt?.count ?? 0) lastPrompt chars=\(s.lastPrompt?.count ?? 0)")
            let h = head(of: path)
            out.append("  head(): sessionId? \(h.sessionId != nil) cwd? \(h.cwd != nil) prompt chars=\(h.firstPrompt?.count ?? 0) title? \(h.title != nil)")
        }
        return out.joined(separator: "\n")
    }
}

/// Keeps a TranscriptReader current while a transcript is being written: FSWatch on the transcript's
/// folder, filtered to the one file, reads on a utility queue, summary delivered on the main queue.
final class TranscriptWatcher {
    let path: String
    private let reader: TranscriptReader
    private let queue = DispatchQueue(label: "mochi.transcript", qos: .utility)
    private var watch: FSWatch?
    private var reading = false
    private var again = false
    var onChange: ((TranscriptSummary) -> Void)?
    private(set) var summary = TranscriptSummary()

    init(path: String, onChange: ((TranscriptSummary) -> Void)? = nil) {
        self.path = path
        self.reader = TranscriptReader(path: path)
        self.onChange = onChange
        let resolved = (path as NSString).resolvingSymlinksInPath
        watch = FSWatch(directory: URL(fileURLWithPath: path).deletingLastPathComponent()) { [weak self] changed in
            guard let self else { return }
            if let changed, !changed.contains(resolved) && !changed.contains(path) { return }
            self.refresh()
        }
        refresh()
    }

    func stop() { watch?.stop(); watch = nil }

    func refresh() {
        if reading { again = true; return }
        reading = true
        queue.async { [weak self] in
            guard let self else { return }
            let changed = self.reader.update()
            let s = self.reader.summary
            DispatchQueue.main.async {
                self.reading = false
                if changed || self.summary != s {
                    self.summary = s
                    self.onChange?(s)
                }
                if self.again { self.again = false; self.refresh() }
            }
        }
    }
}
