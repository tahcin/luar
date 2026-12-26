import Darwin
import Foundation

// The dev servers and long-running commands of each project: what it is, its port and address, since when, how much
// memory, who started it; and a server that stopped by itself is remembered, so the project can say so.
//
// Cost (spec 6a): no polling and no timer that repeats. The process table is read (TasksEngine.scan, the processes
// only, no transcripts) when a turn ends, when a background command starts, when a shell's command changes and when a
// project page opens; a server needs a moment to open its port, so a start is looked at twice more, 3 and 12 seconds
// later. From then on each one found has a process-exit source, which sleeps in the kernel until that process ends.
//
// What it can't see: a server that left its session's process tree (`nohup … &` with setsid, docker's).

struct Served: Equatable, Identifiable {
    enum Kind: String {
        /// Listens on a port.
        case server
        /// Runs in the background, or in front of a shell, without a port.
        case command
        /// Listens, but nobody asked for it by name: a test browser left behind, a tool server of Claude's.
        case stray
    }
    enum State: Equatable {
        case up
        case stopped(at: Date, byItself: Bool)
    }
    enum Starter: Equatable { case claude, shell }

    let id: String
    var project: String
    var kind: Kind
    var name: String
    var command: String
    /// The first one it listens on, and all of them.
    var port: UInt16?
    var ports: [UInt16] = []
    /// "localhost:5173".
    var address: String?
    var startedAt: Date
    /// Its whole process tree, when last looked at.
    var memory: UInt64
    var starter: Starter
    var tab: UUID
    var sessionName: String
    /// Claude's id for a background command, and the file its output goes to (follow it with OutputTail).
    var task: String?
    var output: String?
    var state: State = .up
    /// Its port closed while what started it runs on ("app crashed, waiting for changes"): down for good, or restarting.
    var portLostAt: Date?
    /// The process that holds it up, for stopping it and noticing its end.
    var pid: pid_t
    var pidStart: Double

    var url: URL? { address.flatMap { URL(string: "http://" + $0) } }
    var isUp: Bool { state == .up }
    /// A server that went down with nobody stopping it: the project's row and lantern want you.
    var isBroken: Bool { if case .stopped(_, true) = state { return kind == .server }; return false }
    /// Claude's own command can't be started again under Claude (BUILD-PLAN, decision 6).
    var canRestart: Bool { starter == .shell }
}

/// What a session looks like to ServerWatch.
struct ServedInput {
    var task: TaskSessionInput
    var project: String
    /// The command in front of a shell tab and when it started (its last command block).
    var front: (command: String, at: Date)?
}

// MARK: - Making sense of a scan

enum ServedList {
    /// What is asked about a process. The checks answer from a made-up table.
    struct Table {
        var parent: (pid_t) -> pid_t?
        /// The newest process started directly by this one: the command in front of a shell.
        var child: (pid_t) -> pid_t?
        var start: (pid_t) -> Double?
        var command: (pid_t) -> String?
        /// Of it and everything under it.
        var memory: (pid_t) -> UInt64
    }

    /// Run in front of a shell these are the person's own business, however long they stay.
    private static let interactive: Set<String> = ["vim", "nvim", "vi", "nano", "emacs", "hx", "less", "more", "man", "top", "htop", "btop", "ssh", "mosh", "tmux", "screen", "claude", "lazygit", "fzf", "tig", "psql", "mysql", "sqlite3",
                                                   "irb", "python", "python3", "node", "zsh", "bash", "sh", "fish", "su", "sudo", "watch"]
    /// A command in front of a shell counts as long-running after this.
    static let long: TimeInterval = 30

    static func read(_ scan: TasksScan, inputs: [ServedInput], table t: Table, now: Date = Date()) -> [Served] {
        let (parent, start, command, memory) = (t.parent, t.start, t.command, t.memory)
        let byTab = Dictionary(inputs.map { ($0.task.tabId, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Served] = []
        var claimed = Set<String>()
        func under(_ pid: pid_t, _ root: pid_t) -> Bool {
            var p = pid, hops = 0
            while p > 1, hops < 64 { if p == root { return true }; p = parent(p) ?? 0; hops += 1 }
            return false
        }
        // Right after a launch it isn't known yet that Claude runs in a tab: its own port, or a tool's of its, is not a server
        // somebody started in a shell, and would count as stopped at the next look.
        func ofClaude(_ pid: pid_t, _ shell: pid_t) -> Bool {
            var p = pid, hops = 0
            while p > 1, p != shell, hops < 64 {
                if let c = command(p), (String(c.prefix { $0 != " " }) as NSString).lastPathComponent == "claude" { return true }
                p = parent(p) ?? 0; hops += 1
            }
            return false
        }
        func key(_ p: TaskPort) -> String { "\(p.tabId)|\(p.pid)|\(p.port)" }
        func make(_ i: ServedInput, id: String, kind: Served.Kind, command: String, label: String?, ports: [TaskPort], at: Date, by: Served.Starter, root: pid_t, rootStart: Double, task: BgTask? = nil) -> Served {
            let words = CommandWords.read(command)
            let all = Array(Set(ports.map(\.port))).sorted(), first = ports.min { $0.port < $1.port }
            // A server's end is its listener's end; the wrapper around it (npm, a shell) can linger.
            let kind = kind == .server && [.test, .watch, .build].contains(words.kind) ? .command : kind   // a test run that opens a port is still a test run
            let holder = kind == .command ? (root, rootStart) : first.map { ($0.pid, start($0.pid) ?? rootStart) } ?? (root, rootStart)
            return Served(id: id, project: i.project, kind: kind, name: name(words, label, command, kind), command: command, port: first?.port, ports: all, address: first.map(address), startedAt: at,
                          memory: memory(root), starter: by, tab: i.task.tabId, sessionName: i.task.name, task: task?.id, output: task?.outputPath, pid: holder.0, pidStart: holder.1)
        }
        // Claude's background commands, with the ports their processes listen on.
        for t in scan.tasks where t.running {
            guard let i = byTab[t.tabId], let pid = t.pid, let begun = t.pidStart else { continue }
            let mine = scan.ports.filter { $0.tabId == t.tabId && under($0.pid, pid) }
            mine.forEach { claimed.insert(key($0)) }
            out.append(make(i, id: "\(t.tabId)|\(t.id)", kind: mine.isEmpty ? .command : .server, command: t.command, label: t.label, ports: mine, at: t.startedAt ?? Date(timeIntervalSince1970: begun),
                            by: .claude, root: pid, rootStart: begun, task: t))
        }
        for i in inputs {
            let known = (i.task.claudePid ?? 0) > 0
            let ports = scan.ports.filter { $0.tabId == i.task.tabId && !claimed.contains(key($0)) && $0.pid != i.task.claudePid && $0.pid != i.task.shellPid && (known || !ofClaude($0.pid, i.task.shellPid)) }
            if let claude = i.task.claudePid, claude > 0 {
                // One entry for each process of Claude's that listens without having been asked for.
                for (pid, list) in Dictionary(grouping: ports, by: \.pid).sorted(by: { $0.key < $1.key }) where under(pid, claude) {
                    let c = command(pid) ?? list[0].process
                    out.append(make(i, id: "\(i.task.tabId)|p\(pid)", kind: .stray, command: c, label: nil, ports: list, at: Date(timeIntervalSince1970: start(pid) ?? 0), by: .claude, root: pid, rootStart: start(pid) ?? 0))
                }
            } else if let front = i.front {
                guard let holder = ports.min(by: { $0.port < $1.port }) else {
                    let words = CommandWords.read(front.command)
                    guard [.watch, .server].contains(words.kind) || (now.timeIntervalSince(front.at) >= long && !interactive.contains(words.program) && words.kind != .look && words.kind != .git) else { continue }
                    guard let child = t.child(i.task.shellPid) else { continue }
                    out.append(make(i, id: "\(i.task.tabId)|front", kind: .command, command: front.command, label: nil, ports: [], at: front.at, by: .shell, root: child, rootStart: start(child) ?? 0))
                    continue
                }
                var root = holder.pid
                while let p = parent(root), p > 1, p != i.task.shellPid { root = p }
                out.append(make(i, id: "\(i.task.tabId)|front", kind: .server, command: front.command, label: nil, ports: ports, at: front.at, by: .shell, root: root, rootStart: start(root) ?? 0))
            } else if let holder = ports.min(by: { $0.port < $1.port }) {
                // `npm run dev &`, or a shell without Mochi's integration.
                let c = command(holder.pid) ?? holder.process
                out.append(make(i, id: "\(i.task.tabId)|p\(holder.pid)", kind: .server, command: c, label: nil, ports: ports, at: Date(timeIntervalSince1970: start(holder.pid) ?? 0), by: .shell, root: holder.pid, rootStart: start(holder.pid) ?? 0))
            }
        }
        return out
    }

    static func name(_ words: CommandWords, _ label: String?, _ command: String, _ kind: Served.Kind) -> String {
        if kind != .stray {
            if words.kind == .server || words.kind == .watch, let n = words.name { return n }
            if let label, !label.isEmpty { return StepWords.clip(label, 48) }
            if words.kind != .look, words.kind != .git, let n = words.name { return n }
        }
        let first = CommandWords.parts(command).first ?? []
        let program = ((first.first ?? command) as NSString).lastPathComponent
        // "npm run worker" is the worker.
        if ["npm", "pnpm", "yarn", "bun"].contains(program), let script = first.dropFirst().first(where: { $0 != "run" && !$0.hasPrefix("-") }) { return StepWords.cap(StepWords.clip(script, 48)) }
        return StepWords.clip(program, 48)
    }

    static func address(_ p: TaskPort) -> String {
        let local = p.addresses.isEmpty || p.addresses.contains { $0 == "127.0.0.1" || $0 == "::1" || $0 == "all interfaces" || $0 == "localhost" }
        guard !local, let a = p.addresses.first else { return "localhost:\(p.port)" }
        return a.contains(":") ? "[\(a)]:\(p.port)" : "\(a):\(p.port)"
    }

    // MARK: Endings

    /// How something that is no longer there went.
    struct Ending: Equatable {
        /// Mochi's own Stop.
        var asked = false
        /// Its tab was closed, or the Claude that started it has ended.
        var tabGone = false
        /// Claude's word on a background command: "completed", "failed", "killed".
        var note: String?
        var noteExit: Int32?
        /// The shell's word: the exit code of the command block.
        var exit: Int32?
    }

    /// true when nobody stopped it.
    static func byItself(_ e: Ending) -> Bool {
        if e.asked || e.tabGone { return false }
        switch e.note {
        case "killed", "stopped": return false
        case "completed", "failed": return ![0, 130, 143, 144].contains(e.noteExit ?? (e.note == "failed" ? 1 : 0))   // 144: what Claude says of a plain kill
        default: break
        }
        // ⌃C is 130, a plain kill 143; a tool that catches ⌃C itself leaves with 0.
        if let x = e.exit { return ![0, 130, 143].contains(x) }
        return true
    }

    /// A server that restarts itself has this long to open its port again.
    static let restarts: TimeInterval = 5

    /// The list after a scan. What stopped by itself stays, once, until it runs again; the rest goes.
    static func merge(_ old: [Served], _ found: [Served], ending: (Served) -> Ending, now: Date) -> [Served] {
        let servers = Dictionary(old.filter { $0.kind == .server }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = found.compactMap { s -> Served? in
            guard s.port == nil, let was = servers[s.id] else { return s }
            if ending(was).asked { return nil }   // on its way out
            var k = was
            let lost = was.portLostAt ?? now
            (k.pid, k.pidStart, k.memory, k.portLostAt) = (s.pid, s.pidStart, s.memory, lost)
            if k.isUp, now.timeIntervalSince(lost) >= restarts { k.state = .stopped(at: lost, byItself: true) }
            return k
        }
        let ids = Set(found.map(\.id))
        for s in old where !ids.contains(s.id) {
            // The same thing under a new process: a server that restarts itself, or that was started again.
            let again = found.contains { $0.project == s.project && ($0.command == s.command || ($0.port != nil && $0.port == s.port)) }
            if again || s.kind != .server { continue }
            // Also for one that stopped a while ago: ⌃C on what was left of it, or its tab closed, ends the matter.
            guard byItself(ending(s)) else { continue }
            if case .stopped(let at, _) = s.state {
                if now.timeIntervalSince(at) < 86_400 { out.append(s) }
                continue
            }
            var gone = s
            gone.state = .stopped(at: now, byItself: true)
            gone.memory = 0
            // Two of the same that both fell over are one thing to look at.
            if !out.contains(where: { $0.isBroken && $0.project == s.project && $0.command == s.command }) { out.append(gone) }
        }
        return out.sorted { ($0.kind == .stray ? 1 : 0, $0.port ?? .max, $0.startedAt) < ($1.kind == .stray ? 1 : 0, $1.port ?? .max, $1.startedAt) }
    }
}

// MARK: - Watching

@MainActor
final class ServerWatch {
    private(set) var all: [Served] = []
    var onChange: (() -> Void)?
    /// The open sessions, asked for right before each look.
    var inputs: () -> [ServedInput] = { [] }
    /// A shell tab's finished command: its exit code, once it has ended after `since`.
    var shellExit: (_ tab: UUID, _ command: String, _ since: Date) -> Int32? = { _, _, _ in nil }

    private let engine = TasksEngine()
    private var exits: [pid_t: DispatchSourceProcess] = [:]
    /// Exits already heard: a process stuck on its way out would report its end again and again.
    private var heard = Set<String>()
    private var asked = Set<String>()
    private var looking = false
    private var again = false
    private var soon: DispatchWorkItem?
    /// Looks taken since launch, for the idle check.
    private(set) var looks = 0

    func served(in project: String) -> [Served] { all.filter { $0.project == project } }
    /// A server of the project's stopped by itself: its row gets the "wants you" mark.
    func broken(in project: String) -> Served? { all.first { $0.project == project && $0.isBroken } }

    /// Something may have started or ended. Calls in one go share one look.
    func look() {
        guard soon == nil else { return }
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.soon = nil; self?.scan() } }
        soon = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    /// A command that may be a server just started: now, and twice more while it opens its port.
    func lookForStart() {
        look()
        for wait in [3.0, 12.0] { DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in MainActor.assumeIsolated { self?.look() } } }
    }

    /// The person has seen that it stopped, or doesn't care.
    func dismiss(_ id: String) {
        let next = all.filter { $0.id != id || $0.isUp }
        if next != all { all = next; onChange?() }
    }

    private func scan() {
        if looking { again = true; return }
        let list = inputs()
        // No sessions, nothing remembered: not even the process table.
        guard !list.isEmpty || !all.isEmpty else { return }
        looking = true
        looks += 1
        let engine = self.engine
        engine.queue.async { [weak self] in
            let scan = engine.scan(list.map(\.task), processesOnly: true)
            let found = Self.make(scan, list)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.found(found, list) } }
        }
    }

    nonisolated private static func make(_ scan: TasksScan, _ list: [ServedInput]) -> [Served] {
        let table = ProcessStats.table(), children = ProcessStats.children(table)
        return ServedList.read(scan, inputs: list, table: .init(
            parent: { table[$0]?.ppid },
            child: { shell in children[shell]?.max { $0.startTime < $1.startTime }?.pid },
            start: { table[$0]?.startTime },
            command: { pid in ProcessStats.arguments(pid).map { a in ([((a.first ?? "") as NSString).lastPathComponent] + a.dropFirst()).joined(separator: " ") } },
            memory: { root in ProcessStats.tree(root, in: table, children: children).reduce(0) { $0 + (ProcessStats.usage($1.proc.pid)?.footprint ?? 0) } }))
    }

    private func found(_ found: [Served], _ list: [ServedInput]) {
        let ids = Set(found.map(\.id)), tabs = Dictionary(list.map { ($0.task.tabId, $0.task) }, uniquingKeysWith: { a, _ in a })
        let gone = all.filter { $0.isUp && $0.kind == .server && !ids.contains($0.id) }
        let tasks = gone.compactMap { s in s.task.flatMap { t in tabs[s.tab]?.transcriptPath.map { (s.id, t, $0) } } }
        // Claude's word on background commands that are gone: the end of their session's transcript.
        guard !tasks.isEmpty else { settle(found, tabs: tabs, notes: [:]); return }
        engine.queue.async { [weak self] in
            var notes: [String: BgTranscriptScanner.Note] = [:]
            for (id, task, path) in tasks { notes[id] = Self.note(task, in: path) }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.settle(found, tabs: tabs, notes: notes) } }
        }
    }

    /// From the transcript's last 64 KB.
    nonisolated static func note(_ task: String, in path: String) -> BgTranscriptScanner.Note? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        try? fh.seek(toOffset: size > TranscriptTail.window ? size - TranscriptTail.window : 0)
        guard let data = try? fh.readToEnd() else { return nil }
        let mark = Data("<task-id>\(task)<".utf8)
        var out: BgTranscriptScanner.Note?
        for l in data.split(separator: 0x0A) where l.range(of: mark) != nil {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(l))) as? [String: Any] else { continue }
            let c = (o["message"] as? [String: Any])?["content"]
            for s in [o["content"] as? String, c as? String].compactMap({ $0 }) + (c as? [[String: Any]] ?? []).compactMap({ $0["text"] as? String }) {
                BgTranscriptScanner.notes(in: s, nil) { id, n in if id == task { out = n } }
            }
        }
        return out
    }

    private func settle(_ found: [Served], tabs: [UUID: TaskSessionInput], notes: [String: BgTranscriptScanner.Note]) {
        let next = ServedList.merge(all, found, ending: { s in
            ServedList.Ending(asked: asked.contains(s.id), tabGone: s.starter == .claude ? tabs[s.tab]?.claudePid == nil : tabs[s.tab] == nil, note: notes[s.id]?.status, noteExit: notes[s.id]?.exit,
                              exit: s.starter == .shell ? shellExit(s.tab, s.command, s.startedAt) : nil)
        }, now: Date())
        asked = asked.filter { id in next.contains { $0.id == id } }
        watchExits(next)
        looking = false
        if next != all { all = next; onChange?() }
        if again { again = false; look() }
        if next.contains(where: { $0.portLostAt != nil && $0.isUp }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + ServedList.restarts + 0.5) { [weak self] in MainActor.assumeIsolated { self?.look() } }
        }
    }

    private func watchExits(_ list: [Served]) {
        let up = list.filter { $0.isUp && $0.pid > 1 }
        let pids = Set(up.map(\.pid))
        for (pid, src) in exits where !pids.contains(pid) { src.cancel(); exits[pid] = nil }
        heard = heard.filter { k in up.contains { "\($0.pid)|\($0.pidStart)" == k } }
        for s in up where exits[s.pid] == nil && !heard.contains("\(s.pid)|\(s.pidStart)") {
            let pid = s.pid, k = "\(s.pid)|\(s.pidStart)"
            let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            src.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.exits[pid]?.cancel()
                    self.exits[pid] = nil
                    self.heard.insert(k)
                    // A moment for it to restart itself, and for Claude or the shell to say how it ended.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in MainActor.assumeIsolated { self?.look() } }
                }
            }
            exits[pid] = src
            src.resume()
        }
    }

    /// How many processes are being waited on, for the idle check.
    var waitingOn: Int { exits.count }

    // MARK: Stopping

    /// Stops one the person pointed at: TaskKiller's rules (only the same process, only under its session, a second
    /// signal after three seconds). It is not remembered as broken.
    func stop(_ id: String, done: @escaping (TaskKillError?) -> Void) {
        guard let s = all.first(where: { $0.id == id && $0.isUp }), let i = inputs().first(where: { $0.task.tabId == s.tab }) else { done(.gone); return }
        asked.insert(id)
        let roots = [i.task.claudePid ?? 0, i.task.shellPid]
        engine.queue.async { [weak self] in
            // The command's own process where there is one, so its wrapper goes with it.
            let table = ProcessStats.table()
            var pid = s.pid
            while let p = table[pid]?.ppid, p > 1, !roots.contains(p), table[p] != nil { pid = p }
            let result = TaskKiller.terminate(pid: pid, start: table[pid]?.startTime ?? s.pidStart, roots: roots)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch result {
                    case .failure(let e): self?.asked.remove(id); self?.look(); done(e)
                    case .success(let victims):
                        done(nil)
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
                            TaskKiller.finish(victims)
                            DispatchQueue.main.async { MainActor.assumeIsolated { self?.look() } }
                        }
                    }
                }
            }
        }
    }
}
