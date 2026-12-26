import Foundation

// What ran today in a project: Claude's shell commands (its subagents' too), the ones it left in the background, and
// the commands typed in the project's shell tabs. For the project page's closing line and the list behind it.
//
// Cost: nothing until the page asks. Then today's part of each transcript is read once, backwards from its end in
// chunks of 256 KB until midnight, on a utility queue; most lines are passed over with a byte search, and an answer is
// only parsed for a shell command. While the list is on screen, FSEvents says which files grew and only what was
// added is read. `close()` stops the watches and forgets everything. Outputs are never kept: an entry says where its
// output is, and `output(of:)` fetches the end of it when a line is opened.

struct Ran: Equatable, Identifiable {
    enum Result: Equatable {
        case running
        case passed
        case failed(Int32?)
        /// Interrupted, killed, or its session ended under it.
        case stopped
    }
    enum Source: Equatable {
        case claude(session: String, subagent: Bool)
        case shell(tab: UUID)
    }
    enum Output: Equatable {
        /// A file of its own: a background command's, or an output too long for the transcript.
        case file(String)
        /// The transcript's line that holds it.
        case transcript(path: String, offset: UInt64, length: Int)
        /// Still on the shell tab's screen.
        case terminal(tab: UUID, block: Int)
        case none
    }

    let id: String
    /// "Tests", "Build", or Claude's own words for it.
    var what: String
    var command: String
    var words: CommandWords
    var at: Date
    var took: TimeInterval?
    var result: Result
    var source: Source
    var background = false
    var output: Output

    var failed: Bool { if case .failed = result { return true }; return false }
    /// Worth its own line. Claude runs dozens of `rg`, `cat` and small scripts in a turn; they stay one click away.
    var isNotable: Bool {
        if background { return true }
        return words.kind == .other ? failed || (took ?? 0) >= 30 : words.kind.notable
    }

    /// "2m 40s", "9s", "0.4s".
    var tookText: String? {
        guard let t = took, t >= 0 else { return nil }
        if t < 10 { return t < 0.95 ? "\((t * 10).rounded() / 10)s".replacingOccurrences(of: "0.0s", with: "0.1s") : "\(Int(t.rounded()))s" }
        let s = Int(t.rounded())
        return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m" + (s % 60 == 0 ? "" : " \(s % 60)s") : "\(s / 3600)h" + (s % 3600 / 60 == 0 ? "" : " \(s % 3600 / 60)m")
    }

    static func name(_ words: CommandWords, _ description: String?, _ command: String) -> String {
        if let d = description, !d.isEmpty { return StepWords.clip(d, 72) }
        if let n = words.name, words.kind != .git, words.kind != .look { return n }
        return StepWords.clip(command, 72)
    }
}

/// One transcript's commands since a moment. Lines may come in any order, so the past can be read backwards and the
/// future forwards into the same thing. Used from one queue.
final class RunLogFile {
    let path: String
    let session: String
    let subagent: Bool
    let since: Date

    private struct Call { var command: String; var words: CommandWords; var what: String; var at: Date; var background: Bool }
    private struct Place { var offset: UInt64; var length: Int; var at: Date? }
    private struct Answer { var at: Date?; var error: Bool; var exit: Int32?; var stopped: Bool; var refused: Bool; var hidden: Bool; var task: String?; var file: String?; var place: Place }
    private var calls: [String: Call] = [:]
    /// Where each answer is. Most belong to other tools; only a shell command's is ever parsed.
    private var places: [String: Place] = [:]
    private var answers: [String: Answer] = [:]
    private var notes: [String: BgTranscriptScanner.Note] = [:]
    private(set) var end: UInt64 = 0
    private(set) var bytesRead: UInt64 = 0

    static let chunk: UInt64 = 256 << 10
    /// A line longer than this (a picture) is passed over; one that is an answer still counts, without its details.
    static let longest = 4 << 20

    init(path: String, session: String, subagent: Bool, since: Date) {
        self.path = path; self.session = session; self.subagent = subagent; self.since = since
        stamp = Array(Self.iso.string(from: since).utf8)
    }

    // MARK: Reading

    /// Everything since `since`, from the end backwards.
    func readBack() {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size > 0 else { return }
        // A line still being written is read when it is whole.
        end = Self.lastLineEnd(fd, UInt64(st.st_size), &bytesRead)
        var top = end                 // everything from here on has been read
        var rest: [Data] = []         // the end of a line that begins further up, last piece first
        var restLength = 0
        while top > 0 {
            let start = top > Self.chunk ? top - Self.chunk : 0
            var data = Data(count: Int(top - start))
            let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(start)) }
            guard n == data.count else { break }
            bytesRead += UInt64(n)
            // The first line of the piece begins further up, unless this is the top of the file.
            var from = 0
            if start > 0 { from = data.withUnsafeBytes { raw in memchr(raw.baseAddress!, 0x0A, raw.count).map { raw.baseAddress!.distance(to: UnsafeRawPointer($0)) + 1 } } ?? data.count }
            let head = data.prefix(from)
            if from < data.count || start == 0 {
                for r in rest.reversed() { data.append(r) }
                rest = []; restLength = 0
                if takeBack(data, from: from, at: start) { break }
            }
            // Requests are logged in lines of many MB; past the longest that matters only its end is remembered.
            if restLength + head.count > Self.longest { rest = [Data([0x0A])]; restLength = 1 } else { rest.append(Data(head)); restLength += head.count }
            top = start
        }
        settle(fd)
    }

    /// The whole lines in `data` from `from` on, last first. true: one was from before `since`.
    private func takeBack(_ data: Data, from: Int, at start: UInt64) -> Bool {
        autoreleasepool {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return false }
                // memchr only looks forward: find the lines, then take them from the last.
                var starts: [Int] = [], at = from
                while at < raw.count, let nl = memchr(base + at, 0x0A, raw.count - at) { starts.append(at); at = base.distance(to: UnsafeRawPointer(nl)) + 1 }
                for i in starts.indices.reversed() {
                    let lo = starts[i], end = (i + 1 < starts.count ? starts[i + 1] : at) - 1
                    if end > lo, take(UnsafeRawBufferPointer(start: base + lo, count: end - lo), at: start + UInt64(lo)) { return true }
                }
                return false
            }
        }
    }

    /// Just past the file's last newline.
    private static func lastLineEnd(_ fd: Int32, _ size: UInt64, _ bytes: inout UInt64) -> UInt64 {
        var top = size
        while top > 0 {
            let start = top > 4096 ? top - 4096 : 0
            var data = Data(count: Int(top - start))
            guard data.withUnsafeMutableBytes({ pread(fd, $0.baseAddress, $0.count, off_t(start)) }) == data.count else { return 0 }
            bytes += UInt64(data.count)
            if let nl = data.lastIndex(of: 0x0A) { return start + UInt64(nl) + 1 }
            top = start
        }
        return 0
    }

    /// What was added since the last read. false when nothing was, or the file was rewritten (read it anew then).
    func readOn() -> Bool {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, UInt64(st.st_size) > end else { return false }
        var any = false
        while end < UInt64(st.st_size) {
            var want = min(UInt64(st.st_size) - end, 1 << 20)
            var data = Data(), n = 0
            while true {
                data = Data(count: Int(want))
                n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(end)) }
                guard n > 0 else { return any }
                bytesRead += UInt64(n)
                data = data.prefix(n)
                if data.contains(0x0A) || end + UInt64(n) >= UInt64(st.st_size) { break }
                want *= 4   // a line longer than the piece
            }
            guard let last = data.lastIndex(of: 0x0A) else { break }
            autoreleasepool {
                data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    var lo = 0
                    while lo <= last, let nl = memchr(base + lo, 0x0A, last + 1 - lo) {
                        let at = base.distance(to: UnsafeRawPointer(nl))
                        if at > lo { _ = take(UnsafeRawBufferPointer(start: base + lo, count: at - lo), at: end + UInt64(lo)) }
                        lo = at + 1
                    }
                }
            }
            end += UInt64(last + 1 - data.startIndex)
            any = true
        }
        if any { settle(fd) }
        return any
    }

    // MARK: Lines

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private let stamp: [UInt8]
    private static let time = "\"timestamp\":\"", bash = "\"name\":\"Bash\"", answer = "\"tool_use_id\":\"", note = "<task-notification>"
    private static let skipped = ["{\"type\":\"api-request", "{\"type\":\"attachment\"", "{\"type\":\"file-history", "{\"type\":\"call-started\""]
    private static let said = ["\"type\":\"user\"", "\"type\":\"assistant\""]

    /// memmem: Data's own search is many times slower, and most of a transcript is only searched.
    private static func find(_ s: String, in l: UnsafeRawBufferPointer, from: Int = 0) -> Int? {
        guard let base = l.baseAddress, from < l.count, let p = memmem(base + from, l.count - from, s, s.utf8.count) else { return nil }
        return base.distance(to: UnsafeRawPointer(p))
    }

    /// The line's own time: the last one in it (snapshots inside hold others).
    private func isBefore(_ l: UnsafeRawBufferPointer) -> Bool {
        var at: Int?, from = 0
        while let i = Self.find(Self.time, in: l, from: from) { at = i + Self.time.utf8.count; from = at! }
        guard let at, at + stamp.count <= l.count, let base = l.baseAddress else { return false }
        // Times are UTC in one format, so they compare as text.
        return stamp.withUnsafeBytes { memcmp(base + at, $0.baseAddress!, $0.count) } < 0
    }

    /// true: this line is from before `since`, and so is everything above it.
    private func take(_ l: UnsafeRawBufferPointer, at offset: UInt64) -> Bool {
        guard let base = l.baseAddress, !Self.skipped.contains(where: { l.count >= $0.utf8.count && memcmp(base, $0, $0.utf8.count) == 0 }) else { return false }
        // Only a line of the conversation says how far back it is.
        if isBefore(l) { return Self.said.contains { Self.find($0, in: l) != nil } }
        var from = 0
        while let i = Self.find(Self.answer, in: l, from: from) {
            let start = i + Self.answer.utf8.count
            var stop = start
            while stop < l.count, stop - start < 200, l[stop] != UInt8(ascii: "\"") { stop += 1 }
            let id = String(decoding: UnsafeRawBufferPointer(rebasing: l[start..<stop]), as: UTF8.self)
            if places[id] == nil { places[id] = Place(offset: offset, length: l.count, at: nil) }
            from = stop
        }
        let calls = Self.find(Self.bash, in: l) != nil, notes = Self.find(Self.note, in: l) != nil
        guard calls || notes, l.count <= Self.longest, let o = (try? JSONSerialization.jsonObject(with: Data(l))) as? [String: Any],
              let at = TranscriptReader.date(o["timestamp"]) else { return false }
        let message = o["message"] as? [String: Any]
        if notes, o["type"] as? String == "user" || o["type"] as? String == "queue-operation" {
            let texts = [o["content"] as? String, message?["content"] as? String].compactMap { $0 } + (message?["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
            for s in texts { BgTranscriptScanner.notes(in: s, at) { id, n in
                // The same end is written when it is queued and again when Claude hears of it: the first is when it ended.
                if self.notes[id].map({ ($0.at ?? at) > at }) ?? true { self.notes[id] = n }
            } }
        }
        if calls, o["type"] as? String == "assistant" {
            for c in message?["content"] as? [[String: Any]] ?? [] where c["type"] as? String == "tool_use" && c["name"] as? String == "Bash" {
                guard let id = c["id"] as? String, let input = c["input"] as? [String: Any], let command = input["command"] as? String else { continue }
                let words = CommandWords.read(command)
                self.calls[id] = Call(command: command, words: words, what: Ran.name(words, input["description"] as? String, command), at: at, background: input["run_in_background"] as? Bool == true)
            }
        }
        return false
    }

    /// Parses the answers of the commands found, and lets go of everyone else's.
    private func settle(_ fd: Int32) {
        for (id, place) in places where calls[id] != nil && answers[id] == nil {
            guard place.length <= Self.longest else {
                answers[id] = Answer(at: nil, error: false, exit: nil, stopped: false, refused: false, hidden: false, task: nil, file: nil, place: place)
                continue
            }
            autoreleasepool {
                var data = Data(count: place.length)
                let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(place.offset)) }
                bytesRead += UInt64(max(0, n))
                guard n == place.length, let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let c = ((o["message"] as? [String: Any])?["content"] as? [[String: Any]])?.first(where: { $0["tool_use_id"] as? String == id }) else { return }
                answers[id] = Self.read(o, c, place)
            }
        }
        places = [:]   // a call always stands above its answer
    }

    private static func read(_ o: [String: Any], _ c: [String: Any], _ place: Place) -> Answer {
        let r = o["toolUseResult"] as? [String: Any]
        let text = String((TranscriptReader.resultText(c["content"]) ?? "").prefix(4000))
        let error = c["is_error"] as? Bool == true
        var exit: Int32?
        if error, let m = text.prefix(200).range(of: #"[Ee]xit code -?\d+"#, options: .regularExpression) { exit = Int32(text[m].split(separator: " ").last ?? "") }
        var task = r?["backgroundTaskId"] as? String, file = (r?["persistedOutputPath"] ?? r?["backgroundOutputPath"]) as? String
        if task == nil, let m = text.range(of: #"in background with ID: [A-Za-z0-9_-]+"#, options: .regularExpression) { task = String(text[m].dropFirst(23)) }
        if task != nil, file == nil, let m = text.range(of: #"written to: \S+?\.output"#, options: .regularExpression) { file = String(text[m].dropFirst(12)) }
        return Answer(at: TranscriptReader.date(o["timestamp"]), error: error, exit: exit, stopped: r?["interrupted"] as? Bool == true || text.contains("Command was aborted"),
                      refused: error && text.contains("doesn't want to proceed"), hidden: r?["hiddenRunFailure"] is String, task: task, file: file, place: place)
    }

    // MARK: Entries

    /// `alive`: the session still runs, so a command without an answer is running rather than lost.
    func entries(alive: Bool) -> [Ran] {
        calls.compactMap { id, c in
            var e = Ran(id: id, what: c.what, command: c.command, words: c.words, at: c.at, took: nil, result: alive ? .running : .stopped,
                        source: .claude(session: session, subagent: subagent), background: c.background, output: .none)
            guard let a = answers[id] else { return e }
            if a.refused { return nil }   // it never ran
            e.output = a.file.map { .file($0) } ?? .transcript(path: path, offset: a.place.offset, length: a.place.length)
            if let task = a.task {
                e.background = true
                guard let n = notes[task] else { return e }
                e.took = n.at.map { $0.timeIntervalSince(c.at) }
                if let f = n.outputPath { e.output = .file(f) }
                switch n.status {
                case "completed": e.result = (n.exit ?? 0) == 0 ? .passed : .failed(n.exit)
                // Ended by a signal: somebody stopped it, most often with our own Stop (Claude reports 144 for that).
                case "failed": e.result = [129, 130, 137, 143, 144].contains(n.exit ?? 0) ? .stopped : .failed(n.exit)
                default: e.result = .stopped
                }
                return e
            }
            e.took = a.at.map { $0.timeIntervalSince(c.at) }
            e.result = a.stopped ? .stopped : a.error || a.hidden ? .failed(a.exit) : .passed
            return e
        }
    }
}

/// A project's list. Make one when the page opens; it reads on `open()` and forgets on `close()`.
@MainActor
final class RunLog {
    /// Newest first.
    private(set) var entries: [Ran] = []
    /// The first read is done: an empty list means nothing ran.
    private(set) var isRead = false
    var onChange: (() -> Void)?

    private let folders: [String]
    private let accounts: [Account]
    private let now: () -> Date
    private var watches: [FSWatch] = []
    private var worker: Worker?
    private var alive = Set<String>()
    private var shells: [Ran] = []
    private var claude: [Ran] = []
    /// A long day of a busy project; past this only the newest are kept.
    static let most = 5000

    /// `folders`: the project's folder and those of its worktrees with sessions in them (`LiveSession.cwd`).
    init(folders: [String], accounts: [Account], now: @escaping () -> Date = Date.init) {
        self.folders = folders
        self.accounts = accounts
        self.now = now
    }

    /// Reads today and follows it. `alive`: ids of the Claude sessions running now.
    func open(alive: Set<String>) {
        guard worker == nil else { return }
        self.alive = alive
        let dirs = accounts.flatMap { a in folders.map { a.dir.appendingPathComponent("projects/" + ProjectPaths.encode($0)) } }
        let w = Worker(dirs: dirs.map(\.path), since: Calendar.current.startOfDay(for: now()))
        worker = w
        run(nil)
        // One stream per folder that exists or may appear; FSEvents sleeps in the kernel between changes.
        watches = dirs.filter { FileManager.default.fileExists(atPath: $0.path) }.map { dir in
            FSWatch(directory: dir, latency: 1) { [weak self] changed in MainActor.assumeIsolated { self?.run(changed) } }
        }
    }

    func close() {
        watches.forEach { $0.stop() }
        watches = []
        worker = nil
        entries = []; claude = []; shells = []
        isRead = false
    }

    /// The Claude sessions running now changed.
    func setAlive(_ ids: Set<String>) {
        guard ids != alive else { return }
        alive = ids
        run([])
    }

    /// The project's shell tabs, whenever their command blocks change.
    func setShells(_ list: [(tab: UUID, blocks: [CommandBlock])]) {
        let start = Calendar.current.startOfDay(for: now())
        let next = list.flatMap { Self.shell($0.blocks, tab: $0.tab, since: start) }
        guard next != shells else { return }
        shells = next
        merge()
    }

    private func run(_ changed: Set<String>?) {
        guard let worker else { return }
        let alive = self.alive
        Worker.queue.async { [weak self] in
            func tell(_ list: [Ran], all: Bool) {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.worker === worker else { return }
                        self.isRead = self.isRead || all
                        self.claude = list
                        self.merge()
                    }
                }
            }
            tell(worker.read(changed, alive: alive) { tell($0, all: false) }, all: true)
        }
    }

    private func merge() {
        entries = Array((claude + shells).sorted { $0.at > $1.at }.prefix(Self.most))
        onChange?()
    }

    nonisolated static func shell(_ blocks: [CommandBlock], tab: UUID, since: Date) -> [Ran] {
        blocks.compactMap { b in
            let command = b.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty, b.startedAt >= since else { return nil }
            let words = CommandWords.read(command)
            // 130 and 143: ⌃C and a plain kill. Someone stopped it; it didn't fail.
            let result: Ran.Result = b.isRunning ? .running : b.exitCode == 130 || b.exitCode == 143 ? .stopped : b.failed ? .failed(b.exitCode) : .passed
            return Ran(id: "\(tab.uuidString)#\(b.id)", what: Ran.name(words, nil, command), command: command, words: words, at: b.startedAt,
                       took: b.finishedAt.map { $0.timeIntervalSince(b.startedAt) }, result: result, source: .shell(tab: tab), output: .terminal(tab: tab, block: b.id))
        }
    }

    /// The end of a command's output, off the main thread: at most 200 lines. A running background command is better
    /// followed with OutputTail on its file. nil for a shell's (the terminal has it) and for one that is gone.
    nonisolated static func output(of ran: Ran) async -> [String]? {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: readOutput(ran.output)) }
        }
    }

    nonisolated static func readOutput(_ o: Ran.Output) -> [String]? {
        var text: String?
        switch o {
        case .file(let path):
            guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? fh.close() }
            let size = (try? fh.seekToEnd()) ?? 0
            try? fh.seek(toOffset: size > 64 << 10 ? size - (64 << 10) : 0)
            text = (try? fh.readToEnd()).map { String(decoding: $0, as: UTF8.self) } ?? ""
        case .transcript(let path, let offset, let length):
            guard length <= RunLogFile.longest, let fh = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? fh.close() }
            try? fh.seek(toOffset: offset)
            guard let data = try? fh.read(upToCount: length), let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            let parts = ((j["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "tool_result" }
            text = parts.compactMap { TranscriptReader.resultText($0["content"]) }.joined(separator: "\n")
        case .terminal, .none: return nil
        }
        return text.map { $0.components(separatedBy: "\n").suffix(OutputTail.maxLines).map(OutputTail.clean) }
    }

    /// Finds the day's transcripts and keeps each one's commands. Used from `queue`.
    final class Worker: @unchecked Sendable {
        static let queue = DispatchQueue(label: "mochi.runlog", qos: .utility)
        private let dirs: [String]
        private let since: Date
        private var files: [String: RunLogFile] = [:]
        var bytesRead: UInt64 { files.values.reduce(0) { $0 + $1.bytesRead } }

        init(dirs: [String], since: Date) {
            // As FSEvents reports them.
            self.dirs = dirs.map { ($0 as NSString).resolvingSymlinksInPath }
            self.since = since
        }

        /// `changed`: files that grew; nil looks through the folders again.
        /// `sofar`: twice a second while a long day is being read, the transcripts written to last first.
        func read(_ changed: Set<String>?, alive: Set<String>, sofar: (([Ran]) -> Void)? = nil) -> [Ran] {
            let paths: [String]
            if let changed { paths = changed.filter { $0.hasSuffix(".jsonl") } } else { paths = dirs.flatMap(today) }
            var told = Date()
            for p in paths {
                if let sofar, Date().timeIntervalSince(told) > 0.5 { sofar(list(alive)); told = Date() }
                if let f = files[p] {
                    var st = stat()
                    if stat(p, &st) == 0, UInt64(st.st_size) >= f.end { _ = f.readOn(); continue }
                }
                guard let id = Self.session(of: p) else { continue }
                let f = RunLogFile(path: p, session: id.session, subagent: id.subagent, since: since)
                f.readBack()
                files[p] = f
            }
            return list(alive)
        }

        private func list(_ alive: Set<String>) -> [Ran] {
            // A forked session's transcript begins with a copy of the one it came from.
            var seen = Set<String>()
            return files.values.sorted { $0.path < $1.path }.flatMap { $0.entries(alive: alive.contains($0.session)) }.filter { seen.insert($0.id).inserted }
        }

        /// Transcripts written to since midnight, subagents' included.
        private func today(_ dir: String) -> [String] {
            guard let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
            var out: [(path: String, at: Date)] = []
            for case let u as URL in walk where u.pathExtension == "jsonl" {
                let at = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if at >= since { out.append((u.path, at)) }
            }
            return out.sorted { $0.at > $1.at }.map(\.path)
        }

        /// "…/<session>.jsonl", or "…/<session>/subagents/…/agent-<id>.jsonl".
        static func session(of path: String) -> (session: String, subagent: Bool)? {
            let c = path.split(separator: "/")
            if let i = c.lastIndex(of: "subagents"), i > 0 { return (String(c[i - 1]), true) }
            return c.last.map { (String($0.dropLast(6)), false) }
        }
    }
}
