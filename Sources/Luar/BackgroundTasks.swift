import AppKit
import Darwin

// R7: the Tasks page of the side panel (spec 9a). Claude's background shells with live output, the
// TCP ports its process tree listens on, a kill button, and each session's process tree with CPU and
// memory so a runaway is easy to spot.
//
// Where the data comes from (Claude Code 2.1.29x–2.1.30x, read from real sessions on this machine):
// - A Bash tool_use with `"run_in_background": true` (or a foreground command the user backgrounds)
//   returns `toolUseResult.backgroundTaskId` (e.g. "b54v2ajco": "b" + 8 chars; agents are "a" + 16 hex)
//   and a text result "… with ID: <id>. Output is being written to: <path>".
// - The output file is `<tmp>/claude-<uid>/<project-key>/<sessionId>/tasks/<id>.output`, where <tmp> is
//   /private/tmp (CLAUDE_CODE_TMPDIR can move it) and <project-key> is the same folder name as the
//   transcript's under projects/. stdout and stderr both go there. Agent tasks are symlinks in the same
//   folder pointing at subagents/agent-<id>.jsonl; those are left to the Details page.
// - When a task ends Claude queues a `<task-notification>` (a `queue-operation` line, later echoed in a
//   user message) with <task-id>, <status> completed|failed|killed and a <summary> ending in
//   "(exit code N)" or "failed with exit code N".
// - The shell is a direct child of the claude process, leads its own process group, and runs
//   `zsh -c "source <snapshot> … && eval '<command>' < /dev/null && pwd -P >| /tmp/claude-…-cwd"` with
//   fd 1 and 2 open on the .output file. So a running task is found by reading the stdout path of
//   claude's descendants (libproc), with no transcript needed, and its process group is what Kill signals.
//
// Cost (spec 6a): nothing at all while the page is hidden. While visible, one 2 s timer (tolerance
// 0.5 s) drives the process sampling: CPU% needs two readings, and processes starting, exiting or
// opening ports produce no file events to wait for. This is the only timer in the side panel and it is
// invalidated in setVisible(false). Each tick takes one process-table snapshot, a few libproc calls per
// process in the shown trees, and a stat of each shown transcript, all on a utility queue. The selected
// task's output is followed with a kqueue (DispatchSource) on that one file, coalesced to 5 updates/s.
// No animations; status colours are static.

// MARK: - Model

struct BgTask: Equatable {
    enum State: Equatable {
        case running
        case done(Int32?)        // exit code when Claude reported it
        case failed(Int32?)
        case killed
        case ended               // gone, and Claude said nothing (yet)
    }

    var id: String
    var command: String
    var label: String?
    var outputPath: String?
    var startedAt: Date?
    var endedAt: Date?
    var state: State
    /// The task's shell (or the process still holding its output open) while running.
    var pid: pid_t?
    var pidStart: Double?
    var tabId: UUID
    var sessionName: String

    var key: String { tabId.uuidString + "|" + id }
    var running: Bool { state == .running }
}

struct TaskPort: Equatable {
    var port: UInt16
    var addresses: [String]
    var pid: pid_t
    var process: String
    var tabId: UUID
    var sessionName: String
}

struct TaskProc: Equatable {
    var pid: pid_t
    var depth: Int
    var name: String
    var cpu: Double?
    var memory: UInt64
    var runaway: Bool
}

struct TaskSessionTree: Equatable {
    var tabId: UUID
    var name: String
    var procs: [TaskProc]
    var cpu: Double
    var memory: UInt64
    var runaway: Bool
}

struct TasksScan: Equatable {
    var tasks: [BgTask] = []
    var ports: [TaskPort] = []
    var trees: [TaskSessionTree] = []
}

/// One session as the engine needs it; built on the main thread from LiveSession.
struct TaskSessionInput {
    var tabId: UUID
    var name: String
    var shellPid: pid_t
    var claudePid: pid_t?
    var transcriptPath: String?
    var isClaude: Bool
}

// MARK: - Transcript scanner

/// Incremental reader of one transcript for background Bash calls and task notifications. Reads only
/// appended bytes; lines are filtered with memmem before any JSON parsing.
final class BgTranscriptScanner {
    struct Launch {
        var id: String
        var command: String
        var label: String?
        var outputPath: String?
        var at: Date?
    }

    struct Note {
        var status: String
        var exit: Int32?
        var outputPath: String?
        var at: Date?
    }

    let path: String
    private var offset: UInt64 = 0
    private var bashCalls: [String: (command: String, label: String?, at: Date?)] = [:]
    private(set) var launches: [Launch] = []
    private var launchIndex: [String: Int] = [:]
    private(set) var notes: [String: Note] = [:]
    /// The tasks folder, from the first output path seen.
    private(set) var tasksDir: String?

    init(path: String) { self.path = path }

    /// Starts at the transcript's current end: only lines written from now on are read (the Tasks badge
    /// cares about new results, not old ones).
    convenience init(path: String, fromEnd: Bool) {
        self.init(path: path)
        if fromEnd, let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber {
            offset = size.uint64Value
        }
    }

    private static let needles = ["\"name\":\"Bash\"", "backgroundTaskId", "in background with ID", "<task-notification>"]

    func update() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value else { return }
        if size < offset { reset() }
        guard size > offset, let fh = FileHandle(forReadingAtPath: path) else { return }
        defer { try? fh.close() }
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
                        if end > start { line(UnsafeRawBufferPointer(start: base + start, count: end - start)) }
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
        offset = pos
    }

    private func reset() {
        offset = 0
        bashCalls = [:]; launches = []; launchIndex = [:]; notes = [:]; tasksDir = nil
    }

    private func line(_ l: UnsafeRawBufferPointer) {
        guard let base = l.baseAddress,
              Self.needles.contains(where: { memmem(base, l.count, $0, $0.utf8.count) != nil }),
              let o = (try? JSONSerialization.jsonObject(with: Data(l))) as? [String: Any] else { return }
        // Only real conversation lines: api-request-* lines replay old messages without timestamps.
        let type = o["type"] as? String ?? ""
        guard type == "assistant" || type == "user" || type == "queue-operation" else { return }
        let at = TranscriptReader.date(o["timestamp"])
        if let s = o["content"] as? String, s.contains("<task-notification>") { notifications(s, at) }
        guard let msg = o["message"] as? [String: Any] else { return }
        if let s = msg["content"] as? String {
            if s.contains("<task-notification>") { notifications(s, at) }
            return
        }
        guard let content = msg["content"] as? [[String: Any]] else { return }
        for c in content {
            switch c["type"] as? String {
            case "tool_use":
                guard c["name"] as? String == "Bash", let id = c["id"] as? String,
                      let input = c["input"] as? [String: Any], let cmd = input["command"] as? String else { continue }
                if bashCalls[id] == nil { bashCalls[id] = (cmd, input["description"] as? String, at) }
            case "tool_result":
                guard let id = c["tool_use_id"] as? String, let call = bashCalls.removeValue(forKey: id) else { continue }
                let text = TranscriptReader.resultText(c["content"]) ?? ""
                let r = o["toolUseResult"] as? [String: Any]
                var tid = r?["backgroundTaskId"] as? String
                if tid == nil, let m = text.range(of: #"with ID: [A-Za-z0-9_-]+"#, options: .regularExpression) {
                    tid = String(text[m].dropFirst(9))
                }
                guard let tid, !tid.isEmpty else { continue }
                var out: String?
                if let m = text.range(of: #"written to: \S+?\.output"#, options: .regularExpression) {
                    out = String(text[m].dropFirst(12))
                }
                if let out, tasksDir == nil { tasksDir = (out as NSString).deletingLastPathComponent }
                var launch = Launch(id: tid, command: call.command, label: call.label, outputPath: out, at: call.at ?? at)
                if let i = launchIndex[tid] {
                    launch.at = launches[i].at ?? launch.at
                    launch.outputPath = launch.outputPath ?? launches[i].outputPath
                    launches[i] = launch
                } else {
                    launchIndex[tid] = launches.count
                    launches.append(launch)
                }
            case "text":
                if let s = c["text"] as? String, s.contains("<task-notification>") { notifications(s, at) }
            default: break
            }
        }
    }

    private func notifications(_ s: String, _ at: Date?) { Self.notes(in: s, at) { notes[$0] = $1 } }

    /// Every `<task-notification>` in a line's text: the task's id and how it ended. (Also RunLog, ServerWatch.)
    static func notes(in s: String, _ at: Date?, _ found: (String, Note) -> Void) {
        var rest = s[...]
        while let a = rest.range(of: "<task-notification>") {
            let b = rest.range(of: "</task-notification>", range: a.upperBound..<rest.endIndex)
            let body = rest[a.upperBound..<(b?.lowerBound ?? rest.endIndex)]
            rest = rest[(b?.upperBound ?? rest.endIndex)...]
            func tag(_ name: String) -> String? {
                guard let x = body.range(of: "<\(name)>"),
                      let y = body.range(of: "</\(name)>", range: x.upperBound..<body.endIndex) else { return nil }
                return body[x.upperBound..<y.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard let id = tag("task-id"), let status = tag("status") else { continue }
            var exit: Int32?
            if let summary = tag("summary"),
               let m = summary.range(of: #"exit code -?\d+"#, options: [.regularExpression, .backwards]) {
                exit = Int32(summary[m].split(separator: " ").last ?? "")
            }
            found(id, Note(status: status, exit: exit, outputPath: tag("output-file"), at: at))
        }
    }
}

// MARK: - Engine

/// Does every scan for the page on one serial utility queue. Holds the transcript scanners, the CPU
/// sampler and an argv cache, so none of it is redone per tick.
final class TasksEngine: @unchecked Sendable {
    let queue = DispatchQueue(label: "mochi.tasks", qos: .utility)
    private var scanners: [String: BgTranscriptScanner] = [:]
    private var scannerUse: [String] = []
    private let sampler = CPUSampler()
    private var argvCache: [String: [String]] = [:]

    static let maxFinished = 40

    /// Hidden: CPU deltas restart on the next show; caches stay.
    func pause() { queue.async { self.sampler.reset() } }

    /// `processesOnly` (ServerWatch): what runs and listens now, from the process table alone. No transcript is read
    /// and nothing is sampled, so no finished commands, CPU or trees.
    func scan(_ inputs: [TaskSessionInput], processesOnly: Bool = false) -> TasksScan {
        let table = ProcessStats.table()
        let now = Date()
        var out = TasksScan()
        for input in inputs {
            var tree: [(proc: ProcessStats.Proc, depth: Int)] = []
            if input.shellPid > 0 { tree = ProcessStats.tree(input.shellPid, in: table) }
            if let c = input.claudePid, c > 0, !tree.contains(where: { $0.proc.pid == c }) {
                tree += ProcessStats.tree(c, in: table)
            }

            // Running background shells: claude's descendants whose stdout is a tasks/<id>.output file.
            var running: [String: (pid: pid_t, start: Double, path: String)] = [:]
            if let c = input.claudePid, c > 0 {
                for (p, _) in tree where p.pid != c && ProcessStats.isDescendant(p.pid, of: c, in: table) {
                    guard let path = ProcessStats.path(of: 1, pid: p.pid), path.hasSuffix(".output"),
                          path.contains("/tasks/") else { continue }
                    let id = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                    if running[id] == nil { running[id] = (p.pid, p.startTime, path) }   // shallowest first
                }
            }

            if input.isClaude || input.transcriptPath != nil || !running.isEmpty {
                out.tasks += tasks(for: input, running: running, table: table, now: now, processesOnly: processesOnly)
            }

            // Ports. Not Claude's own: every session listens on one for itself, and "claude, localhost:50043" under
            // "Nothing is running" is neither yours nor anything to open.
            for (p, _) in tree where p.pid != input.claudePid {
                let ls = ProcessStats.listeners(p.pid)
                guard !ls.isEmpty else { continue }
                var byPort: [UInt16: [String]] = [:]
                for l in ls where !(byPort[l.port]?.contains(l.address) ?? false) { byPort[l.port, default: []].append(l.address) }
                for (port, addrs) in byPort {
                    out.ports.append(TaskPort(port: port, addresses: addrs, pid: p.pid,
                                              process: shortName(p, claudePid: input.claudePid),
                                              tabId: input.tabId, sessionName: input.name))
                }
            }

            // CPU and memory.
            if processesOnly { continue }
            let readings = sampler.sample(tree.map(\.proc))
            var procs: [TaskProc] = []
            var cpu = 0.0, mem: UInt64 = 0, runaway = false
            for (p, depth) in tree {
                guard let r = readings[p.pid] else { continue }
                procs.append(TaskProc(pid: p.pid, depth: depth, name: displayName(p, claudePid: input.claudePid),
                                      cpu: r.cpu, memory: r.memory, runaway: r.runaway))
                cpu += r.cpu ?? 0
                mem += r.memory
                runaway = runaway || r.runaway
            }
            if !procs.isEmpty {
                out.trees.append(TaskSessionTree(tabId: input.tabId, name: input.name, procs: procs, cpu: cpu,
                                                 memory: mem, runaway: runaway))
            }
        }
        // Forget sessions that aren't shown any more (but keep a few for quick switching).
        let liveKeys = Set(table.values.map { "\($0.pid)|\($0.startTime)" })
        argvCache = argvCache.filter { liveKeys.contains($0.key) }
        out.ports.sort { $0.port < $1.port }
        out.tasks.sort { a, b in
            if a.running != b.running { return a.running }
            return (a.startedAt ?? .distantPast) > (b.startedAt ?? .distantPast)
        }
        let runningCount = out.tasks.filter(\.running).count
        if out.tasks.count > runningCount + Self.maxFinished { out.tasks = Array(out.tasks.prefix(runningCount + Self.maxFinished)) }
        return out
    }

    private func scanner(_ path: String) -> BgTranscriptScanner {
        let s = scanners[path] ?? BgTranscriptScanner(path: path)
        scanners[path] = s
        scannerUse.removeAll { $0 == path }
        scannerUse.insert(path, at: 0)
        while scannerUse.count > 16 { scanners[scannerUse.removeLast()] = nil }
        s.update()
        return s
    }

    private func tasks(for input: TaskSessionInput, running: [String: (pid: pid_t, start: Double, path: String)],
                       table: [pid_t: ProcessStats.Proc], now: Date, processesOnly: Bool = false) -> [BgTask] {
        let sc = processesOnly ? nil : input.transcriptPath.map(scanner)
        var out: [BgTask] = []
        var known = Set<String>()
        let claudeAlive = input.claudePid.map { table[$0] != nil } ?? false
        for l in sc?.launches ?? [] {
            known.insert(l.id)
            var t = BgTask(id: l.id, command: l.command, label: l.label, outputPath: l.outputPath, startedAt: l.at,
                           endedAt: nil, state: .ended, pid: nil, pidStart: nil, tabId: input.tabId, sessionName: input.name)
            if let r = running[l.id] {
                t.state = .running
                t.pid = r.pid; t.pidStart = r.start
                t.outputPath = t.outputPath ?? r.path
            } else if let n = sc?.notes[l.id] {
                switch n.status {
                case "completed": t.state = .done(n.exit)
                case "failed": t.state = .failed(n.exit)
                case "killed", "stopped": t.state = .killed
                default: t.state = .ended
                }
                t.endedAt = n.at
                t.outputPath = t.outputPath ?? n.outputPath
            } else if claudeAlive, let at = l.at, now.timeIntervalSince(at) < 3 {
                t.state = .running   // just launched; the shell may not have opened its output yet
            }
            if t.endedAt == nil, !t.running, let p = t.outputPath { t.endedAt = Self.mtime(p) }
            out.append(t)
        }
        // Running shells the transcript doesn't know (a subagent's, or the transcript lags): from argv.
        for (id, r) in running where !known.contains(id) {
            known.insert(id)
            let cmd = argv(r.pid, r.start).flatMap(ProcessStats.claudeShellCommand) ?? "background command"
            out.append(BgTask(id: id, command: cmd, label: nil, outputPath: r.path,
                              startedAt: Date(timeIntervalSince1970: r.start), endedAt: nil, state: .running,
                              pid: r.pid, pidStart: r.start, tabId: input.tabId, sessionName: input.name))
        }
        if processesOnly { return out }
        // Finished ones the transcript doesn't know (a subagent's): from the tasks folder.
        if let dir = sc?.tasksDir ?? running.values.first.map({ ($0.path as NSString).deletingLastPathComponent })
            ?? input.transcriptPath.flatMap(Self.guessTasksDir),
           let names = try? FileManager.default.contentsOfDirectory(atPath: dir) {
            for name in names where name.hasPrefix("b") && name.hasSuffix(".output") {
                let id = (name as NSString).deletingPathExtension
                guard !known.contains(id) else { continue }
                let path = dir + "/" + name
                guard let a = try? FileManager.default.attributesOfItem(atPath: path),
                      a[.type] as? FileAttributeType == .typeRegular else { continue }
                var t = BgTask(id: id, command: "background command (from a subagent)", label: nil, outputPath: path,
                               startedAt: a[.creationDate] as? Date, endedAt: a[.modificationDate] as? Date,
                               state: .ended, pid: nil, pidStart: nil, tabId: input.tabId, sessionName: input.name)
                if let n = sc?.notes[id] {
                    t.state = n.status == "completed" ? .done(n.exit) : n.status == "failed" ? .failed(n.exit) : .killed
                    t.endedAt = n.at ?? t.endedAt
                }
                out.append(t)
            }
        }
        return out
    }

    /// `<tmp>/claude-<uid>/<project-key>/<sessionId>/tasks`, from the transcript's own path.
    static func guessTasksDir(_ transcript: String) -> String? {
        let url = URL(fileURLWithPath: transcript)
        let sid = url.deletingPathExtension().lastPathComponent
        let key = url.deletingLastPathComponent().lastPathComponent
        guard !sid.isEmpty, key.hasPrefix("-") else { return nil }
        let base = ProcessInfo.processInfo.environment["CLAUDE_CODE_TMPDIR"] ?? "/private/tmp"
        return "\(base)/claude-\(getuid())/\(key)/\(sid)/tasks"
    }

    static func mtime(_ path: String) -> Date? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
    }

    private func argv(_ pid: pid_t, _ start: Double) -> [String]? {
        let key = "\(pid)|\(start)"
        if let a = argvCache[key] { return a }
        let a = ProcessStats.arguments(pid)
        if let a { argvCache[key] = a }
        return a
    }

    private func shortName(_ p: ProcessStats.Proc, claudePid: pid_t?) -> String {
        p.pid == claudePid ? "claude" : p.comm
    }

    /// A readable label: "claude", "$ <command>" for Claude's tool shells, else argv trimmed.
    private func displayName(_ p: ProcessStats.Proc, claudePid: pid_t?) -> String {
        if p.pid == claudePid { return "claude" }
        guard let args = argv(p.pid, p.startTime), !args.isEmpty else { return p.comm }
        if let cmd = ProcessStats.claudeShellCommand(args) { return "$ " + cmd.replacingOccurrences(of: "\n", with: " ") }
        var parts = args
        parts[0] = (parts[0] as NSString).lastPathComponent
        if parts[0].hasPrefix("-") { parts[0].removeFirst() }   // login shell "-zsh"
        let s = parts.joined(separator: " ")
        return s.count > 160 ? String(s.prefix(160)) : s
    }
}

// MARK: - Killing

enum TaskKiller {
    struct Victim { let pid: pid_t; let start: Double }

    /// SIGTERM the task's process group (or, if the group isn't the task's alone, the task's own subtree).
    /// Refuses unless the process is still the same one (pid + start time) and descends from one of the
    /// session's roots (its claude or shell), and never signals a root itself or Mochi's own group.
    static func terminate(pid: pid_t, start: Double, roots: [pid_t]) -> Result<[Victim], TaskKillError> {
        let table = ProcessStats.table()
        guard let p = table[pid], abs(p.startTime - start) < 0.001 else { return .failure(.gone) }
        let roots = roots.filter { $0 > 1 }
        guard !roots.contains(pid), pid != getpid(),
              roots.contains(where: { ProcessStats.isDescendant(pid, of: $0, in: table) }) else { return .failure(.notOurs) }
        func inSession(_ q: ProcessStats.Proc) -> Bool {
            q.pid == pid || (!roots.contains(q.pid) && roots.contains { ProcessStats.isDescendant(q.pid, of: $0, in: table) })
        }
        let protectedGroups = Set(roots.compactMap { table[$0]?.pgid } + [getpgrp()])
        let group = table.values.filter { $0.pgid == p.pgid }
        var victims: [ProcessStats.Proc]
        if p.pgid == pid, !protectedGroups.contains(p.pgid), group.allSatisfy(inSession) {
            victims = group
            guard kill(-p.pgid, SIGTERM) == 0 || errno == ESRCH else { return .failure(.signal(errno)) }
        } else {
            victims = ProcessStats.tree(pid, in: table).map(\.proc)
            for v in victims { kill(v.pid, SIGTERM) }
        }
        return .success(victims.map { Victim(pid: $0.pid, start: $0.startTime) })
    }

    /// The 3 s follow-up: SIGKILL whatever of the original victims is still alive (same pid and start time).
    @discardableResult
    static func finish(_ victims: [Victim]) -> Int {
        let table = ProcessStats.table()
        var n = 0
        for v in victims {
            guard let p = table[v.pid], abs(p.startTime - v.start) < 0.001 else { continue }
            if kill(v.pid, SIGKILL) == 0 { n += 1 }
        }
        return n
    }
}

enum TaskKillError: Error {
    case gone, notOurs, signal(Int32)

    var message: String {
        switch self {
        case .gone: return "It already exited."
        case .notOurs: return "\(AppName.shown) only stops processes started by this session’s Claude or shell, and this one isn’t."
        case .signal(let e): return String(cString: strerror(e))
        }
    }
}

// MARK: - Output tail

/// Follows one output file: reads the last 64 KB on start, then only appended bytes when kqueue says
/// the file grew. Keeps the last 200 lines, ANSI escapes stripped, carriage-return overwrites applied.
@MainActor
final class OutputTail {
    let path: String
    nonisolated static let maxLines = 200
    private static let initialBytes: off_t = 64 << 10
    private var fd: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var offset: off_t = 0
    private var lines: [String] = []
    private var partial = ""
    private var pending = false
    private var pendingBytes = Data()
    private(set) var removed = false
    var onChange: (() -> Void)?

    init(path: String) { self.path = path }
    var text: String { (partial.isEmpty ? lines : lines + [partial]).joined(separator: "\n") }
    var lineCount: Int { lines.count + (partial.isEmpty ? 0 : 1) }

    func start() {
        guard source == nil else { return }
        fd = open(path, O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else { removed = true; return }
        removed = false
        var st = stat()
        if fstat(fd, &st) == 0, st.st_size > offset + Self.initialBytes {
            // First open, or the file ran far ahead while hidden: start near the end, on a line boundary.
            offset = st.st_size - Self.initialBytes
            lines = []; partial = ""
            read(dropFirstLine: true)
        } else {
            read(dropFirstLine: false)
        }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.extend, .write, .delete, .rename],
                                                            queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let s = self.source else { return }
                if !s.data.isDisjoint(with: [.delete, .rename]) {
                    self.read(dropFirstLine: false)
                    self.removed = true
                    self.stop()
                    self.onChange?()
                    return
                }
                self.schedule()
            }
        }
        let f = fd
        src.setCancelHandler { close(f) }
        source = src
        src.resume()
    }

    func stop() {
        source?.cancel()
        source = nil
        fd = -1
        pending = false
    }

    /// Coalesce bursts: at most 5 reads a second however fast the task writes.
    private func schedule() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.pending else { return }
            self.pending = false
            if self.read(dropFirstLine: false) { self.onChange?() }
        }
    }

    @discardableResult
    private func read(dropFirstLine: Bool) -> Bool {
        guard fd >= 0 else { return false }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return false }
        if st.st_size < offset { offset = 0; lines = []; partial = "" }   // truncated
        if st.st_size - offset > 1 << 20 {   // a flood: skip to the tail
            offset = st.st_size - Self.initialBytes
            return read(dropFirstLine: true)
        }
        guard st.st_size > offset else { return false }
        var data = Data(count: Int(st.st_size - offset))
        let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, offset) }
        guard n > 0 else { return false }
        offset += off_t(n)
        data.count = n
        var s = String(decoding: data, as: UTF8.self)
        if dropFirstLine, let nl = s.firstIndex(of: "\n") { s = String(s[s.index(after: nl)...]) }
        append(s)
        return true
    }

    private func append(_ chunk: String) {
        var parts = (partial + chunk).components(separatedBy: "\n")
        partial = Self.clean(parts.removeLast())
        for p in parts { lines.append(Self.clean(p)) }
        if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
    }

    nonisolated private static let ansi = try! NSRegularExpression(pattern: "\u{1B}(\\[[0-?]*[ -/]*[@-~]|\\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\\\)|[@-Z\\\\-_])")

    nonisolated static func clean(_ line: String) -> String {
        var s = line
        if s.contains("\u{1B}") {
            s = ansi.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        if s.contains("\r") {
            // A progress bar redraws with \r: what's left after the last one is what a terminal would show.
            let segs = s.split(separator: "\r", omittingEmptySubsequences: true)
            s = segs.last.map(String.init) ?? ""
        }
        if s.count > 2000 { s = String(s.prefix(2000)) + "…" }
        return s
    }
}

// MARK: - Finished / failed badge (spec 9b.2)

/// Watches the selected session's transcript for Claude's `<task-notification>` lines and remembers,
/// per session, that a background command finished (sage) or failed (red) while the Tasks page wasn't
/// on screen. SidePanelController feeds it every context update (at most ~4×/s, and only while the panel
/// is open) and badges the Tasks tab with `badgeColor`; showing the Tasks page clears it.
///
/// Cost: one stat of one transcript per update on a utility queue; when it grew, only the appended bytes
/// are read, memmem-filtered before any JSON (BgTranscriptScanner). A transcript is first read from its
/// end, so old results never badge. No timers.
@MainActor
final class TaskResultWatcher {
    static let shared = TaskResultWatcher()
    /// Posted on every change; `object` is the new `hasUnseen` (NSNumber).
    static let changed = Notification.Name("MochiTaskResultsChanged")

    /// The panel's hook (badge refresh).
    var onChange: (() -> Void)?
    /// The Tasks page is on screen: results are seen as they happen.
    var pageShown = false { didSet { if pageShown { markSeen() } } }

    /// Per session: true when a failure is among the unseen results.
    private var unseen: [UUID: Bool] = [:]
    private var tabId: UUID?
    private let scan = TaskResultScan()
    private var inFlight = false
    private var pending: (UUID, String)?

    var hasUnseen: Bool { tabId.map { unseen[$0] != nil } ?? false }
    var badgeColor: NSColor? {
        guard let t = tabId, let failed = unseen[t] else { return nil }
        return failed ? DT.danger : DT.ok
    }

    func observe(_ c: SidePanelContext) {
        if c.tabId != tabId {
            tabId = c.tabId
            if pageShown { markSeen() }
            notify()
        }
        guard let tab = c.tabId, let path = c.session?.transcriptPath else { return }
        if inFlight { pending = (tab, path); return }
        check(tab, path)
    }

    func markSeen() {
        guard let t = tabId, unseen[t] != nil else { return }
        unseen[t] = nil
        notify()
    }

    private func check(_ tab: UUID, _ path: String) {
        inFlight = true
        let scan = self.scan
        scan.queue.async { [weak self] in
            let results = scan.newResults(path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.inFlight = false
                    if !results.isEmpty, !(self.pageShown && tab == self.tabId) {
                        self.unseen[tab] = (self.unseen[tab] ?? false) || results.contains(true)
                        if tab == self.tabId { self.notify() }
                    }
                    if let next = self.pending {
                        self.pending = nil
                        self.check(next.0, next.1)
                    }
                }
            }
        }
    }

    private func notify() {
        onChange?()
        NotificationCenter.default.post(name: Self.changed, object: NSNumber(value: hasUnseen))
    }
}

/// The watcher's transcript readers, used only on `queue`.
final class TaskResultScan: @unchecked Sendable {
    let queue = DispatchQueue(label: "mochi.tasks.results", qos: .utility)
    private var scanners: [String: (scanner: BgTranscriptScanner, seen: Set<String>)] = [:]
    private var order: [String] = []

    /// New results since the last call, as "failed?" flags. Background agents ("a" + 16 hex) belong to
    /// Details, and a stop the user asked for isn't news.
    func newResults(_ path: String) -> [Bool] {
        order.removeAll { $0 == path }
        order.insert(path, at: 0)
        while order.count > 16 { scanners[order.removeLast()] = nil }
        guard var entry = scanners[path] else {
            scanners[path] = (BgTranscriptScanner(path: path, fromEnd: true), [])
            return []
        }
        entry.scanner.update()
        var out: [Bool] = []
        for (id, note) in entry.scanner.notes where !entry.seen.contains(id) {
            entry.seen.insert(id)
            if id.count == 17, id.hasPrefix("a") { continue }
            switch note.status {
            case "completed": out.append((note.exit ?? 0) != 0)
            case "failed": out.append(true)
            default: break
            }
        }
        scanners[path] = entry
        return out
    }
}

// MARK: - Page

/// The Tasks side panel page. See the top of the file for what it reads and what it costs.
///
/// Built from components (docs/DESIGN.md §7): an MSegmented scope, then MCards with an MSectionHeader
/// and MRows each: background commands (MStatusDot, an MChip for the status, MButton .danger "Kill"),
/// the selected command's output (a well in DT.deepest), listening ports, and the process tree.
/// Rows are kept by key and updated in place, so the 2 s tick and the 5/s output tail redraw only text.
@MainActor
final class TasksPage: SidePanelPage {
    let pageId = "tasks"
    let title = "Tasks"
    let symbolName = "gauge.with.dots.needle.33percent"
    let view: NSView

    /// The sampling period while visible, and how late the timer may fire (lets macOS batch wakeups).
    static let interval: TimeInterval = 2
    static let tolerance: TimeInterval = 0.5
    static let maxProcsPerSession = 40

    /// A background command finished or failed while this page wasn't on screen (the Tasks tab badge).
    /// Cleared when the page is shown.
    var hasUnseenResult: Bool { TaskResultWatcher.shared.hasUnseen }
    /// Called with the new `hasUnseenResult` whenever it changes.
    var onUnseenResultChange: ((Bool) -> Void)?

    private lazy var scope = MSegmented(["This session", "All sessions"], selected: allSessions ? 1 : 0) { [weak self] i in
        self?.scopeChanged(i == 1)
    }
    private let header = MPaneHeader("Tasks")
    private let scroll = NSScrollView()
    private let column = NSStackView()
    private let engine = TasksEngine()

    // Cards
    private let commandsCard = TasksCard(title: "Background commands")
    private let outputCard = TasksCard(title: "Output")
    private let portsCard = TasksCard(title: "Listening ports")
    private let procsCard = TasksCard(title: "Processes")
    private let commandsCount = MCounter(0)
    private let outputCount = MCounter(0)
    private let portsCount = MCounter(0)
    private let procsTotal = TasksReadout()
    private let outputPath = TasksLabel(style: .monoCaption, middle: true)
    private let outputNote = TasksLabel(style: .footnote, wraps: true)
    private let outputWell = MCard(fill: DT.deepest, border: DT.line)
    private let outputScroll = NSScrollView()
    private let outputText = NSTextView()
    private let procsNote = TasksLabel(style: .footnote, wraps: true)
    private var commandsEmpty: (key: String, view: NSView)?
    private var pageEmpty: (key: String, view: NSView)?

    private var taskRows: [String: TaskRow] = [:]
    private var portRows: [String: PortRow] = [:]
    private var procRows: [String: MRow] = [:]

    private var context = SidePanelContext(isClaude: false)
    private var visible = false
    private var timer: Timer?
    private var scanning = false
    /// False until the first scan came back: the page shows its chrome and a skeleton, not empty states.
    private var loaded = false
    private var scanAgain = false
    private var scan = TasksScan()
    /// The last scan per scope (a session, or all), shown again at once when the page returns to it.
    private static var scanCache: [String: TasksScan] = [:]
    private static var scanCacheOrder: [String] = []
    /// Showing the previous scope's scan (dimmed) until the new scope's first scan lands.
    private var staleScan = false
    /// The skeleton waits 150 ms (spec 9b.7); the page is empty, not wrong, until then.
    private var skeletonDue = false
    private var skeletonWork: DispatchWorkItem?
    /// The next showTail scrolls to the end (a different command's output).
    private var tailFresh = false
    private var lastInputs: [TaskSessionInput] = []
    private var selectedKey: String?
    /// Until the user clicks a row the selection follows the best candidate (it may print later).
    private var userPicked = false
    private var tail: OutputTail?
    private var killing = Set<String>()
    private var allSessions: Bool {
        get { UserDefaults.standard.bool(forKey: "tasksAllSessions") }
        set { UserDefaults.standard.set(newValue, forKey: "tasksAllSessions") }
    }

    init() {
        let root = TasksRootView()
        view = root

        scroll.wantsLayer = true   // fades in when the first scan replaces the skeleton (MMotion)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        MScroll.install(scroll)
        scroll.borderType = .noBorder
        scroll.horizontalScrollElasticity = .none
        scroll.drawsBackground = false
        let doc = TasksDocumentView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc
        column.orientation = .vertical
        column.alignment = .width
        column.spacing = DT.Space.s12
        column.detachesHiddenViews = true
        // The knob's band (outside the clip) is the right margin: cards end 12 from the panel edge, clear of the knob.
        column.edgeInsets = NSEdgeInsets(top: 0, left: SidePanel.cardInset, bottom: SidePanel.cardInset, right: MScroll.innerTrailing(SidePanel.cardInset))
        pin(column, in: doc)
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])

        commandsCard.header.accessory = commandsCount
        outputCard.header.accessory = outputCount
        portsCard.header.accessory = portsCount
        procsCard.header.accessory = procsTotal
        for c in [commandsCard, outputCard, portsCard, procsCard] { column.addArrangedSubview(c) }

        // Output: path, then the text well (a fixed seven rows tall), or a one-line note.
        outputText.isEditable = false
        outputText.focusRingType = .none
        outputText.isSelectable = true
        outputText.isRichText = false
        outputText.drawsBackground = false
        outputText.textContainerInset = .zero
        outputText.textContainer?.lineFragmentPadding = 0
        outputText.textContainer?.widthTracksTextView = true
        outputText.isVerticallyResizable = true
        outputText.isHorizontallyResizable = false
        outputText.autoresizingMask = [.width]
        outputText.minSize = .zero
        outputText.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        outputText.font = DT.font(.monoCaption)
        outputText.textColor = DT.text
        outputScroll.documentView = outputText
        outputScroll.hasVerticalScroller = true
        outputScroll.autohidesScrollers = true
        MScroll.install(outputScroll)
        outputScroll.borderType = .noBorder
        outputScroll.drawsBackground = false
        // Right: the knob's band is the text's margin (12 from the well's edge), clear of the knob.
        pin(outputScroll, in: outputWell, insets: NSEdgeInsets(top: DT.Space.s8, left: DT.Space.s8, bottom: DT.Space.s8, right: MScroll.innerTrailing(DT.Space.s8)))
        outputWell.heightAnchor.constraint(equalToConstant: DT.Size.row * 7).isActive = true
        outputCard.setBody([TasksCard.inset(outputPath), outputWell, TasksCard.inset(outputNote)])
        procsNote.stringValue = "Sampled every 2 s. Red: over 80% CPU for 10 s."

        header.contentInset = SidePanel.contentInset
        for v in [header, scope, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scope.topAnchor.constraint(equalTo: header.bottomAnchor, constant: DT.Space.s8),
            scope.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: SidePanel.cardInset),   // lines up with the cards (SW-4)
            scroll.topAnchor.constraint(equalTo: scope.bottomAnchor, constant: DT.Space.s8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        installDebugHook()
        NotificationCenter.default.addObserver(forName: TaskResultWatcher.changed, object: nil, queue: .main) { [weak self] n in
            let on = (n.object as? NSNumber)?.boolValue ?? false
            MainActor.assumeIsolated { self?.onUnseenResultChange?(on) }
        }
        render()
    }

    // MARK: SidePanelPage

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        if v {
            TaskResultWatcher.shared.markSeen()
            cadence = LiveCadence.observe { [weak self] active in
                self?.startTimer()
                if active { self?.refresh() }
            }
            startTimer()
            refresh()
            if let tail { tail.start(); showTail() }
        } else {
            cadence.forEach(NotificationCenter.default.removeObserver)
            cadence = []
            timer?.invalidate()
            timer = nil
            tail?.stop()
            engine.pause()
        }
    }

    private var cadence: [NSObjectProtocol] = []

    /// Every `interval` while Mochi is in front; LiveCadence's slower period while another app is.
    private func startTimer() {
        timer?.invalidate()
        let active = NSApp.isActive
        let t = Timer(timeInterval: active ? Self.interval : LiveCadence.background, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = active ? Self.tolerance : LiveCadence.leeway
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func setContext(_ c: SidePanelContext) {
        let old = context
        context = c
        // Called up to 4×/s: only rescan when what the page shows could have changed.
        let changed = old.tabId != c.tabId || old.session?.claudePid != c.session?.claudePid
            || old.session?.transcriptPath != c.session?.transcriptPath || old.isClaude != c.isClaude
            || old.session?.shellPid != c.session?.shellPid
        if changed { scopeSwitched(); render(); refresh() }
    }

    /// The key of what the page shows: all sessions, or the selected session's tab.
    private var scopeKey: String { allSessions ? "all" : (context.tabId?.uuidString ?? "none") }

    /// The session or scope changed: a scope seen before shows its last scan now; a new one keeps the
    /// previous scan (dimmed) until its first scan answers, never the old scan as if it were the new one's.
    private func scopeSwitched() {
        if let c = Self.scanCache[scopeKey] {
            staleScan = false
            applyScan(c)
        } else if loaded {
            staleScan = true
        }
    }

    // MARK: scanning

    private func inputs() -> [TaskSessionInput] {
        func input(_ s: LiveSession) -> TaskSessionInput {
            TaskSessionInput(tabId: s.id, name: s.name.isEmpty ? s.projectName : s.name, shellPid: s.shellPid,
                             claudePid: s.claudePid, transcriptPath: s.transcriptPath, isClaude: s.isClaude)
        }
        if allSessions, let all = MainWindowController.existing?.sessions.snapshot.live, !all.isEmpty {
            return all.filter { $0.status != .exited || $0.isClaude }.map(input)
        }
        return context.session.map { [input($0)] } ?? []
    }

    private func refresh() {
        guard visible else { return }
        if scanning { scanAgain = true; return }
        scanning = true
        let ins = inputs()
        lastInputs = ins
        let engine = self.engine
        let key = scopeKey
        engine.queue.async { [weak self] in
            let result = engine.scan(ins)
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanning = false
                self.apply(result, key: key)
                if self.scanAgain { self.scanAgain = false; self.refresh() }
            }
        }
    }

    private func apply(_ s: TasksScan, key: String) {
        Self.scanCache[key] = s
        Self.scanCacheOrder.removeAll { $0 == key }
        Self.scanCacheOrder.append(key)
        while Self.scanCacheOrder.count > 8 { Self.scanCache[Self.scanCacheOrder.removeFirst()] = nil }
        // A scan for a scope the page has left is only remembered.
        guard key == scopeKey else { return }
        // Nothing changed (the usual idle tick): the page already shows it; rebuilding its cards every
        // sample was most of an open window's idle CPU. A running command's row shows its duration, so
        // that keeps ticking.
        if loaded, !staleScan, s == scan, !s.tasks.contains(where: \.running) { return }
        staleScan = false
        applyScan(s)
    }

    private func applyScan(_ s: TasksScan) {
        scan = s
        loaded = true
        if !userPicked || !s.tasks.contains(where: { $0.key == selectedKey }) {
            if !s.tasks.contains(where: { $0.key == selectedKey }) { userPicked = false }
            // A running command that has printed something, else any running one, else the newest.
            func hasOutput(_ t: BgTask) -> Bool {
                var st = stat()
                return t.outputPath.map { stat($0, &st) == 0 && st.st_size > 0 } ?? false
            }
            let running = s.tasks.filter(\.running)
            selectedKey = (running.first(where: hasOutput) ?? running.first ?? s.tasks.first)?.key
        }
        updateTail()
        render()
    }

    private var selectedTask: BgTask? { scan.tasks.first { $0.key == selectedKey } }

    private func updateTail() {
        let path = selectedTask?.outputPath
        guard tail?.path != path else { return }
        tail?.stop()
        tail = nil
        // The old text stays until the new command's tail replaces it in this turn (it is read when
        // started); it is cleared only when there is no output file at all.
        guard let path else { outputText.string = ""; return }
        tailFresh = true
        let t = OutputTail(path: path)
        t.onChange = { [weak self, weak t] in
            guard let self, let t, t === self.tail else { return }
            self.showTail()
            self.renderOutput()
        }
        tail = t
        if visible { t.start(); showTail() }
    }

    private func showTail() {
        guard let tail else { return }
        let clip = outputScroll.contentView
        let atBottom = tailFresh || clip.bounds.maxY >= outputText.frame.height - DT.Space.s4
        tailFresh = false
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byCharWrapping
        let attrs: [NSAttributedString.Key: Any] = [.font: DT.font(.monoCaption), .foregroundColor: DT.text, .paragraphStyle: p]
        outputText.textStorage?.setAttributedString(NSAttributedString(string: tail.text, attributes: attrs))
        guard atBottom, let lm = outputText.layoutManager, let tc = outputText.textContainer else { return }
        // Scroll only the tail's own clip view: scrollToEndOfDocument would also scroll the page.
        lm.ensureLayout(for: tc)
        outputText.sizeToFit()
        let y = max(0, outputText.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: y))
        outputScroll.reflectScrolledClipView(clip)
    }

    // MARK: rendering

    private enum Mode { case empty, shell, claude }

    private var mode: Mode {
        if allSessions { return lastInputs.isEmpty && context.session == nil ? .empty : .claude }
        guard context.session != nil else { return .empty }
        return context.isClaude || !scan.tasks.isEmpty ? .claude : .shell
    }

    private func render() {
        let mode = self.mode
        // No session at all: one empty state for the page, with the one useful fix.
        if mode == .empty {
            let all = allSessions, symbol = symbolName
            setPageEmpty(all ? "none" : "pick") { [weak self] in
                MEmptyState(symbol: symbol, title: all ? "No sessions running" : "No session selected",
                            message: all ? "Start a session, and its background commands, ports and processes show up here."
                                : "Pick a session in the sidebar to see its background commands, ports and processes.",
                            action: all ? nil : ("Show all sessions", { self?.scopeChanged(true) }))
            }
            scroll.isHidden = true
            return
        }
        // First open: the chrome is up at once, the scan (processes, ports, transcripts) runs off the main
        // thread, and a skeleton stands in until it answers.
        if !loaded {
            if skeletonDue {
                setPageEmpty("loading") { MListSkeleton() }
            } else if skeletonWork == nil {
                let w = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.skeletonWork = nil
                        self.skeletonDue = true
                        if !self.loaded { self.render() }
                    }
                }
                skeletonWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
            }
            scroll.isHidden = true
            return
        }
        skeletonWork?.cancel()
        skeletonWork = nil
        let hadPageState = pageEmpty != nil
        setPageEmpty(nil, nil)
        let reveal = scroll.isHidden && hadPageState
        scroll.isHidden = false
        scroll.alphaValue = staleScan ? 1 - DT.disabledAlpha : 1
        if reveal { MMotion.appear(scroll) }   // after unhiding: a hidden view can't fade (review v11 #3)
        renderCommands(mode)
        renderOutput()
        renderPorts()
        renderProcesses()
        pinCardWidths()
    }

    private var widthPins: [ObjectIdentifier: NSLayoutConstraint] = [:]

    /// NSStackView's `.width` alignment only equalises the cards; a card whose content is narrow (the
    /// Processes note) would shrink to it and sit against the trailing edge. Every card is held to the
    /// column's width. A card the stack detached while hidden loses its constraint, so it is re-added here.
    private func pinCardWidths() {
        let inset = column.edgeInsets.left + column.edgeInsets.right
        for card in [commandsCard, outputCard, portsCard, procsCard] where card.superview === column {
            let id = ObjectIdentifier(card)
            if widthPins[id]?.isActive == true { continue }
            let c = card.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -inset)
            c.isActive = true
            widthPins[id] = c
        }
    }

    /// The empty state inside a card (no button): the same component as "Background commands", shorter.
    private static func compactEmpty(symbol: String, title: String, message: String) -> MEmptyState {
        sized(MEmptyState(symbol: symbol, title: title, message: message))
    }

    /// An empty state in a card is as tall as its content plus 12 above and below, with or without a button,
    /// so every card's empty state has the same air.
    private static func sized(_ v: MEmptyState) -> MEmptyState {
        let content = v.subviews.first?.fittingSize.height ?? 0
        v.heightAnchor.constraint(equalToConstant: ceil(content) + DT.Space.s12 * 2).isActive = true
        return v
    }

    private func setPageEmpty(_ key: String?, _ make: (() -> NSView)?) {
        guard pageEmpty?.key != key else { return }
        pageEmpty?.view.removeFromSuperview()
        pageEmpty = nil
        guard let key, let make else { return }
        let v = make()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.wantsLayer = true
        view.addSubview(v)
        MMotion.appear(v)   // the skeleton or an empty state fades in
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: scope.bottomAnchor, constant: DT.Space.s8),
            v.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            v.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        pageEmpty = (key, v)
    }

    private func renderCommands(_ mode: Mode) {
        let running = scan.tasks.filter(\.running).count
        commandsCount.count = running > 0 ? running : scan.tasks.count
        if scan.tasks.isEmpty {
            let key = mode == .shell ? (allSessions ? "shell-all" : "shell") : (allSessions ? "none-all" : "none")
            if commandsEmpty?.key != key {
                let v: MEmptyState
                if mode == .shell {
                    v = MEmptyState(symbol: "terminal", title: "Claude isn't running here",
                                    message: "Start Claude in this tab, and the commands it runs in the background show up here.",
                                    action: allSessions ? nil : ("Show all sessions", { [weak self] in self?.scopeChanged(true) }))
                } else {
                    v = MEmptyState(symbol: "terminal", title: "No background commands",
                                    message: allSessions ? "No session has a command running in the background."
                                        : "When Claude runs a command in the background, it shows up here with its live output.")
                }
                _ = Self.sized(v)
                commandsEmpty = (key, v)
                commandsCard.setBody([v], animated: true)
                taskRows = [:]
            }
            return
        }
        if commandsEmpty != nil { commandsEmpty = nil; commandsCard.setBody([], animated: true) }
        var order: [NSView] = []
        var keep: [String: TaskRow] = [:]
        for t in scan.tasks {
            let r = taskRows[t.key] ?? TaskRow { [weak self] key, action in self?.taskAction(key, action) }
            r.update(t, selected: t.key == selectedKey, killing: killing.contains(t.key), allSessions: allSessions, now: Date())
            keep[t.key] = r
            order.append(r.row)
        }
        taskRows = keep
        commandsCard.setBody(order, animated: true)
    }

    private func renderOutput() {
        guard let t = selectedTask else { outputCard.isHidden = true; return }
        outputCard.isHidden = false
        outputCard.header.title = "Output · \(t.id)"
        outputCount.count = tail?.lineCount ?? 0
        outputPath.stringValue = t.outputPath.map { $0.replacingOccurrences(of: NSHomeDirectory(), with: "~") } ?? ""
        outputPath.superview?.isHidden = t.outputPath == nil
        let missing = t.outputPath == nil || ((tail?.removed ?? true) && (tail?.lineCount ?? 0) == 0)
        outputWell.isHidden = missing
        outputNote.superview?.isHidden = !missing
        outputNote.stringValue = t.outputPath == nil ? "Claude didn’t say where this command’s output goes."
            : "The output file is gone (Claude’s temporary folder was cleared)."
    }

    private func renderPorts() {
        portsCount.count = scan.ports.count
        guard !scan.ports.isEmpty else {
            portRows = [:]
            portsCard.setBody([Self.compactEmpty(symbol: "network", title: "No listening ports",
                                                 message: allSessions ? "Nothing in any session is listening on a TCP port."
                                                     : "Nothing here is listening on a TCP port.")],
                              key: "empty-\(allSessions)", animated: true)
            return
        }
        var order: [NSView] = []
        var keep: [String: PortRow] = [:]
        for p in scan.ports {
            let key = "\(p.port)|\(p.pid)|\(p.tabId)"
            let r = portRows[key] ?? PortRow { [weak self] port, open in self?.portAction(port, open: open) }
            r.update(p, allSessions: allSessions)
            keep[key] = r
            order.append(r.row)
        }
        portRows = keep
        portsCard.setBody(order, animated: true)
    }

    private func renderProcesses() {
        let cpu = scan.trees.reduce(0) { $0 + $1.cpu }, mem = scan.trees.reduce(0) { $0 + $1.memory }
        let hot = scan.trees.contains(where: \.runaway)
        procsTotal.set(scan.trees.isEmpty ? "" : "\(TaskFmt.cpuShort(cpu)) · \(TaskFmt.bytes(mem))", color: hot ? DT.danger : DT.muted)
        procsCard.header.needsLayout = true
        procsCard.header.needsDisplay = true
        guard !scan.trees.isEmpty else {
            procRows = [:]
            procsCard.setBody([Self.compactEmpty(symbol: "cpu", title: "No processes", message: "Nothing is running in this tab yet.")],
                              key: "empty")
            return
        }
        var order: [NSView] = []
        var keep: [String: MRow] = [:]
        for tree in scan.trees {
            if allSessions {
                let key = "s|\(tree.tabId)"
                let h = procRows[key] ?? MRow(tree.name)
                h.title = tree.name
                h.titleWeight = .medium
                h.detail = "\(TaskFmt.cpu(tree.cpu)) · \(TaskFmt.bytes(tree.memory))"
                h.titleColor = tree.runaway ? DT.danger : nil
                keep[key] = h
                order.append(h)
            }
            for p in tree.procs.prefix(Self.maxProcsPerSession) {
                let key = "p|\(p.pid)"
                let r = procRows[key] ?? TaskProcRow(p.name)
                r.title = p.runaway ? "runaway · " + p.name : p.name
                r.indent = min(p.depth, 3) + (allSessions ? 1 : 0)
                r.detail = "\(TaskFmt.cpu(p.cpu)) · \(TaskFmt.bytes(p.memory))"
                r.titleColor = p.runaway ? DT.danger : nil
                (r as? TaskProcRow)?.alert = p.runaway
                r.toolTip = p.name
                keep[key] = r
                order.append(r)
            }
            if tree.procs.count > Self.maxProcsPerSession {
                let key = "m|\(tree.tabId)"
                let m = procRows[key] ?? MRow("")
                m.title = "+\(tree.procs.count - Self.maxProcsPerSession) more"
                m.isDimmed = true
                keep[key] = m
                order.append(m)
            }
        }
        procRows = keep
        procsCard.setBody(order + [TasksCard.inset(procsNote)])
    }

    // MARK: actions

    private func scopeChanged(_ all: Bool) {
        guard all != allSessions else { return }
        allSessions = all
        scope.selectedIndex = all ? 1 : 0
        scopeSwitched()
        render()
        refresh()
    }

    fileprivate enum TaskAction { case select, kill }

    private func taskAction(_ key: String, _ action: TaskAction) {
        switch action {
        case .select:
            userPicked = true
            guard key != selectedKey else { return }
            selectedKey = key
            updateTail()
            render()
        case .kill:
            guard let t = scan.tasks.first(where: { $0.key == key }) else { return }
            confirmKill(t)
        }
    }

    private func portAction(_ port: UInt16, open: Bool) {
        if open {
            if let url = URL(string: "http://localhost:\(port)") { OpenRouter.open(.web(url)) }
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("http://localhost:\(port)", forType: .string)
        portRows.values.first { $0.port == port }?.confirmCopy()   // a check mark for a second, no re-render
    }

    /// Test instances only (`--debug-control`): drive the page without clicking, through the same code
    /// paths as the buttons. `select <task id>`, `kill <task id>` (skips the confirmation), `copy`, `dump`.
    ///   DistributedNotificationCenter post "mochi.tasks.debug" object "<pid>:<command>"
    private func installDebugHook() {
        guard CommandLine.arguments.contains("--debug-control") else { return }
        let me = "\(getpid()):"
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("mochi.tasks.debug"), object: nil,
                                                            queue: .main) { [weak self] n in
            guard let obj = n.object as? String, obj.hasPrefix(me) else { return }
            let parts = obj.dropFirst(me.count).split(separator: " ", maxSplits: 1).map(String.init)
            MainActor.assumeIsolated {
                guard let self, let cmd = parts.first else { return }
                let task = parts.count > 1 ? self.scan.tasks.first { $0.id == parts[1] } : nil
                switch cmd {
                case "select": if let task { self.taskAction(task.key, .select) }
                case "kill": if let task { self.kill(task) }
                case "confirm": if let task { self.confirmKill(task) }
                case "copy": if let p = self.scan.ports.first { self.portAction(p.port, open: false) }
                case "dump":
                    let lines = self.scan.tasks.map { "\($0.id) \($0.state) pid=\($0.pid ?? 0) \($0.command)" }
                        + self.scan.ports.map { "port \($0.port) pid=\($0.pid) \($0.process)" }
                        + ["tail \(self.tail?.path ?? "-") lines=\(self.tail?.lineCount ?? 0)",
                           "timer=\(self.timer != nil) visible=\(self.visible) unseen=\(self.hasUnseenResult)",
                           "column \(self.column.frame) cards " + self.column.arrangedSubviews.map { "\($0.frame)" }.joined(separator: " ")]
                    try? lines.joined(separator: "\n").write(toFile: NSTemporaryDirectory() + "mochi-tasks-dump.txt",
                                                              atomically: true, encoding: .utf8)
                default: break
                }
            }
        }
    }

    private func confirmKill(_ t: BgTask) {
        guard let window = view.window else { kill(t); return }
        let cmd = t.command.count > 300 ? String(t.command.prefix(300)) + "…" : t.command
        var sheet: MSheet?
        let content = KillConfirmView(command: cmd, onCancel: { sheet?.dismiss() }, onStop: { [weak self] in
            sheet?.dismiss()
            self?.kill(t)
        })
        sheet = MSheet.present(content, in: window, width: KillConfirmView.width, title: "Stop this background command?")
    }

    private func kill(_ t: BgTask) {
        guard let pid = t.pid, let start = t.pidStart,
              let s = lastInputs.first(where: { $0.tabId == t.tabId }) else { return }
        let roots = [s.claudePid ?? 0, s.shellPid].filter { $0 > 1 }
        let key = t.key
        killing.insert(key)
        render()
        let engine = self.engine
        engine.queue.async { [weak self] in
            let r = TaskKiller.terminate(pid: pid, start: start, roots: roots)
            switch r {
            case .failure(let e):
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.killing.remove(key)
                    self.render()
                    if case .gone = e { self.refresh(); return }
                    if let w = self.view.window {
                        MToast.show("Couldn’t stop it. \(e.message)", symbol: "exclamationmark.triangle", in: w, duration: 6)
                    }
                }
            case .success(let victims):
                DispatchQueue.main.async { self?.refresh() }
                engine.queue.asyncAfter(deadline: .now() + 3) {
                    TaskKiller.finish(victims)
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.killing.remove(key)
                        self.refresh()
                    }
                }
            }
        }
    }
}

// MARK: - Page pieces

private enum TaskFmt {
    static func duration(_ t: TimeInterval) -> String {
        let s = Int(max(0, t))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return String(format: "%dm %02ds", s / 60, s % 60) }
        if s < 86400 { return String(format: "%dh %02dm", s / 3600, (s % 3600) / 60) }
        return "\(s / 86400)d \((s % 86400) / 3600)h"
    }

    static func bytes(_ b: UInt64) -> String {
        let mb = Double(b) / 1_048_576
        if mb < 10 { return String(format: "%.1f MB", mb) }
        if mb < 1024 { return String(format: "%.0f MB", mb) }
        return String(format: "%.1f GB", mb / 1024)
    }

    /// "0%", "3.4%", "120%": no trailing ".0" (the header readout is short).
    static func cpuShort(_ c: Double) -> String {
        c < 0.05 ? "0%" : c >= 100 ? String(format: "%.0f%%", c) : String(format: "%.1f%%", c)
    }

    /// The same format as `cpuShort`: a process row and the card total read alike (not yet measured counts as 0%,
    /// like the total does).
    static func cpu(_ c: Double?) -> String { cpuShort(c ?? 0) }
}

private final class TasksRootView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        DT.bg.setFill()
        bounds.fill()
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

private final class TasksDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// An MCard holding a section header and a list: 4 pt inside, so header text and row content sit 12 pt
/// from the card's edge (side-panel card padding), rows touching (no gaps).
private final class TasksCard: MCard {
    let header: MSectionHeader
    private let stack = NSStackView()
    private var bodyKey: String?

    init(title: String) {
        header = MSectionHeader(title)
        super.init(fill: DT.panel, border: DT.line)
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: DT.Space.s4, left: DT.Space.s4, bottom: DT.Space.s4, right: DT.Space.s4)
        // The title is on the card padding (12); the counter or readout ends on it too, with the row details
        // and notes below (review r3 P3-3, r2 P2-8).
        header.accessoryInset = DT.Space.s8
        stack.addArrangedSubview(header)
        pin(stack, in: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Replaces the views under the header, touching the view tree only when the list itself changed.
    /// `key` identifies a body built fresh each time (an empty-line row) so it isn't swapped every tick.
    /// `animated`: rows that came, went or moved fade and slide (MMotion.list); for lists whose set changes
    /// rarely (commands, ports), not for ones that reorder with every scan (processes).
    func setBody(_ views: [NSView], key: String? = nil, animated: Bool = false) {
        if let key, key == bodyKey { return }
        bodyKey = key
        let current = Array(stack.arrangedSubviews.dropFirst())
        guard current.map(ObjectIdentifier.init) != views.map(ObjectIdentifier.init) else { return }
        let change = {
            for v in current { self.stack.removeArrangedSubview(v); v.removeFromSuperview() }
            for v in views {
                self.stack.addArrangedSubview(v)
                // `.width` alignment alone lets a view with a narrow fitting width (the Processes note) shrink to it and
                // float against the trailing edge: every row is held to the card's inner width.
                v.widthAnchor.constraint(equalTo: self.stack.widthAnchor, constant: -(self.stack.edgeInsets.left + self.stack.edgeInsets.right)).isActive = true
            }
        }
        if animated { MMotion.list(in: stack, change) } else { change() }
    }

    /// A label or other free view, indented to line up with row text (8 pt) and given a little air.
    static func inset(_ v: NSView) -> NSView {
        let box = NSView()
        pin(v, in: box, insets: NSEdgeInsets(top: DT.Space.s4, left: DT.Space.s8, bottom: DT.Space.s8, right: DT.Space.s8))
        return box
    }
}

/// A short mono readout for a section header's accessory: drawn, and sized from the text it draws, so it
/// can never be laid out narrower than its text (an NSTextField accessory was truncated).
private final class TasksReadout: NSView {
    private var text = ""
    private var color = DT.muted
    private var font: NSFont { DT.font(.footnote) }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        NSSize(width: text.isEmpty ? 0 : ceil(MDraw.size(text, font).width) + 1, height: DT.Size.counter)
    }

    func set(_ text: String, color: NSColor) {
        guard text != self.text || color != self.color else { return }
        self.text = text
        self.color = color
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        _ = MDraw.text(text, in: NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height), font: font, color: color)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { !text.isEmpty }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { text }
}

/// One line of text on the type scale.
private final class TasksLabel: NSTextField {
    init(style: DT.TextStyle, middle: Bool = false, wraps: Bool = false) {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        font = DT.font(style)
        textColor = DT.muted
        lineBreakMode = wraps ? .byWordWrapping : middle ? .byTruncatingMiddle : .byTruncatingTail
        usesSingleLineMode = !wraps
        cell?.wraps = wraps
        maximumNumberOfLines = wraps ? 0 : 1
        // Width comes from the card, never from the text (a wrapped label asking for its one-line width
        // squeezed or shoved the card).
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        alignment = .left
        baseWritingDirection = .leftToRight
        if wraps { setContentCompressionResistancePriority(.required, for: .vertical) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        if maximumNumberOfLines == 0, abs(preferredMaxLayoutWidth - bounds.width) > 0.5 {
            preferredMaxLayoutWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }
}

/// A background command: status dot, the command, "1m 02s · label" under it, a status chip, and Kill
/// while it runs.
@MainActor
private final class TaskRow {
    let row = MRow("")
    private let chip = MChip("")
    private lazy var killButton = MButton("Kill", style: .danger) { [weak self] in
        guard let self, let key = self.key else { return }
        self.onAction(key, .kill)
    }
    private var key: String?
    private var wasRunning: Bool?
    private let onAction: (String, TasksPage.TaskAction) -> Void

    init(onAction: @escaping (String, TasksPage.TaskAction) -> Void) {
        self.onAction = onAction
        row.style = .double
        row.onClick = { [weak self] in
            guard let self, let key = self.key else { return }
            self.onAction(key, .select)
        }
    }

    func update(_ t: BgTask, selected: Bool, killing: Bool, allSessions: Bool, now: Date) {
        key = t.key
        // A command that finished while you watch gets one short highlight that settles.
        if wasRunning == true, !t.running { MMotion.highlight(row) }
        wasRunning = t.running
        let (status, label, tone) = Self.status(t)
        if case .status(let s) = row.leading, s == status {} else { row.leading = .status(status) }
        row.title = t.command.replacingOccurrences(of: "\n", with: " ⏎ ")
        let end = t.running ? now : (t.endedAt ?? now)
        var detail: [String] = []
        if let s = t.startedAt { detail.append(TaskFmt.duration(end.timeIntervalSince(s))) }
        if allSessions { detail.append(t.sessionName) }
        detail.append(t.label ?? t.id)
        row.subtitle = detail.joined(separator: " · ")
        row.isSelected = selected
        row.toolTip = t.command
        chip.text = label
        chip.tone = tone
        killButton.title = killing ? "Stopping…" : "Kill"
        killButton.isEnabled = !killing
        let acc: [NSView] = t.running && (t.pid != nil || killing) ? [chip, killButton] : [chip]
        if acc.map(ObjectIdentifier.init) != row.accessories.map(ObjectIdentifier.init) { row.accessories = acc }
    }

    private static func status(_ t: BgTask) -> (MStatus, String, MChip.Tone) {
        switch t.state {
        case .running: return (.working, "running", .neutral)
        case .done(let c):
            if let c, c != 0 { return (.exited, "exit \(c)", .danger) }
            return (.done, "done", .neutral)
        case .failed(let c): return (.exited, c.map { "exit \($0)" } ?? "failed", .danger)
        case .killed: return (.idle, "stopped", .outline)
        case .ended: return (.idle, "ended", .outline)
        }
    }
}

/// A listening port: "localhost:3000" in link blue, who listens, Copy URL and Open.
@MainActor
private final class PortRow {
    let row = MRow("")
    private(set) var port: UInt16 = 0
    private lazy var copy = MIconButton("doc.on.doc", label: "Copy URL", size: .row) { [weak self] in
        guard let self else { return }
        self.onAction(self.port, false)
    }
    private lazy var open = MButton("Open", style: .secondary) { [weak self] in
        guard let self else { return }
        self.onAction(self.port, true)
    }
    private let onAction: (UInt16, Bool) -> Void

    init(onAction: @escaping (UInt16, Bool) -> Void) {
        self.onAction = onAction
        row.titleColor = DT.link
        row.accessories = [copy, open]
    }

    func confirmCopy() { copy.confirm() }

    func update(_ p: TaskPort, allSessions: Bool) {
        port = p.port
        row.title = "localhost:\(p.port)"
        var who = "\(p.process) · pid \(p.pid)"
        if allSessions { who += " · \(p.sessionName)" }
        row.subtitle = who
        row.toolTip = "\(p.process) · pid \(p.pid) · \(p.addresses.joined(separator: ", "))"
    }
}

/// A process row; a runaway one (above 80% CPU for 10 s) sits on the danger wash.
private final class TaskProcRow: MRow {
    var alert = false { didSet { if alert != oldValue { needsDisplay = true } } }

    override func draw(_ dirtyRect: NSRect) {
        if alert { MDraw.shape(bounds, radius: DT.Radius.control, fill: DT.dangerWash) }
        super.draw(dirtyRect)
    }
}

/// The kill confirmation sheet's body: what happens, the command, Cancel and Stop.
private final class KillConfirmView: NSView {
    static let width: CGFloat = DT.Size.row * 14

    init(command: String, onCancel: @escaping () -> Void, onStop: @escaping () -> Void) {
        super.init(frame: .zero)
        let textWidth = Self.width - DT.Space.s16 * 2
        let message = NSTextField(wrappingLabelWithString:
            "\(AppName.shown) sends SIGTERM to its process group, then SIGKILL after 3 seconds if anything is still running. Claude is told the command was stopped.")
        message.font = DT.font(.body)
        message.textColor = DT.textSecondary
        message.preferredMaxLayoutWidth = textWidth
        let well = MCard(fill: DT.deepest, border: DT.line)
        let cmd = NSTextField(wrappingLabelWithString: command)
        cmd.font = DT.font(.mono)
        cmd.textColor = DT.text
        cmd.preferredMaxLayoutWidth = textWidth - DT.Space.s12 * 2
        pin(cmd, in: well, insets: NSEdgeInsets(top: DT.Space.s8, left: DT.Space.s12, bottom: DT.Space.s8, right: DT.Space.s12))
        let cancel = MButton("Cancel", style: .secondary, action: onCancel)
        let stop = MButton("Stop", style: .danger, shortcut: "↵", action: onStop)
        let buttons = NSStackView(views: [NSView(), cancel, stop])
        buttons.orientation = .horizontal
        buttons.spacing = DT.Space.s8
        let column = NSStackView(views: [message, well, buttons])
        column.orientation = .vertical
        column.alignment = .width
        column.spacing = DT.Space.s16
        column.edgeInsets = NSEdgeInsets(top: DT.Space.s16, left: DT.Space.s16, bottom: DT.Space.s16, right: DT.Space.s16)
        pin(column, in: self)
        onReturn = onStop
        onEscape = onCancel
    }

    private var onReturn: (() -> Void)?
    private var onEscape: (() -> Void)?
    /// Esc is Cancel here even if the sheet host never sees it (review r5 finding 35).
    override func cancelOperation(_ sender: Any?) { onEscape?() }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { onReturn?() } else { super.keyDown(with: event) }
    }
}
