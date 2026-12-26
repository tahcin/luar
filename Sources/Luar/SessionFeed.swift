import Foundation

// What Claude is doing right now, in a line, read from the end of its transcript: "Reading queue.ts", "Running 38
// tests", and when the turn is over "Edited 4 files, all tests pass".
//
// Cost (spec 6a, 9b.6, 9b.8):
// - Never a whole transcript: the last 64 KB once, then only the bytes added since. If more than 1 MB came in while
//   nobody was looking, it starts again from the last 64 KB. One session's state is a few KB.
// - One file watch (kqueue) per session that is working, and only while a window shows it. The watch sleeps between two
//   reads, so a busy transcript wakes Mochi at most about twice a second and changes the line at most once a second.
// - A window that is closed: one read when a session is first seen and one when its turn ends, because the count of
//   sessions that want you needs to know a turn that stopped from one that finished.
// - The last steps are handed out only while someone asks for them (Overview), subagents' lines too.
// - No timers. Everything is read and parsed on one utility queue.
//
// The transcript's format is described at the top of TranscriptReader.swift.

// MARK: - What a feed says

struct SessionStep: Equatable, Identifiable {
    enum State: String { case running, done, failed, refused }
    let id: String
    var words: StepWords
    var state: State = .running
    var startedAt: Date?
    var endedAt: Date?
    /// "38 passed", "2 failed": what a test run said.
    var note: String?
    /// What an edit changes, for the step that opens.
    var change: StepChange?
    /// The end of what a command said.
    var output: [String] = []
    var line: String { state == .running ? words.doing : words.done }
}

/// Why a turn broke off without Claude finishing it.
enum StopReason: Equatable {
    case usageLimit(until: Date?)
    case loggedOut
    /// No connection, or it was lost half way.
    case connection
    /// Anthropic refused or couldn't answer.
    case service
}

enum TurnEnd: Equatable {
    /// The line that sums the turn up, when there is one.
    case finished(String?)
    case interrupted
    case stopped(StopReason)
}

/// The one call a session waits on. Only when it is the only one open, so that it can't be mistaken for another.
/// An edit in short: how many lines come and go, and the first few of them.
struct StepChange: Equatable {
    struct Line: Equatable { var text: String; var added: Bool }
    var added = 0, removed = 0
    var lines: [Line] = []
    static let shown = 5, most = 300

    static func read(_ name: String, _ input: [String: Any]) -> StepChange? {
        func rows(_ t: String) -> [String] { t.isEmpty ? [] : (t.hasSuffix("\n") ? String(t.dropLast()) : t).components(separatedBy: "\n") }
        var pairs: [(old: [String], new: [String])] = []
        switch name {
        case "Write": pairs = [([], rows(input["content"] as? String ?? ""))]
        case "Edit": pairs = [(rows(input["old_string"] as? String ?? ""), rows(input["new_string"] as? String ?? ""))]
        case "MultiEdit": pairs = (input["edits"] as? [[String: Any]] ?? []).map { (rows($0["old_string"] as? String ?? ""), rows($0["new_string"] as? String ?? "")) }
        default: return nil
        }
        var c = StepChange()
        for (old, new) in pairs {
            // A very long one is only counted: comparing it line by line would take a while.
            guard old.count <= most, new.count <= most else { c.added += new.count; c.removed += old.count; continue }
            let d = new.difference(from: old)
            c.added += d.insertions.count; c.removed += d.removals.count
            // In reading order: what goes, then what comes in its place.
            let moves = d.map { m -> (at: Int, added: Bool, text: String) in
                switch m {
                case .remove(let i, let t, _): return (i, false, t)
                case .insert(let i, let t, _): return (i, true, t)
                }
            }.filter { !$0.text.allSatisfy(\.isWhitespace) }.sorted { ($0.at, $0.added ? 1 : 0) < ($1.at, $1.added ? 1 : 0) }
            for m in moves where c.lines.count < shown { c.lines.append(Line(text: String(m.text.prefix(200)), added: m.added)) }
        }
        guard c.added + c.removed > 0 else { return nil }
        let indent = c.lines.map { $0.text.prefix { $0 == " " || $0 == "\t" }.count }.min() ?? 0
        for i in c.lines.indices { c.lines[i].text = String(c.lines[i].text.dropFirst(indent)) }
        return c
    }
}

struct AskedCall: Equatable {
    var id: String
    var tool: String
    /// The command exactly as Claude wrote it (Bash only).
    var command: String?
    var words: StepWords
    var at: Date?
}

struct FeedReading: Equatable {
    /// The last thing Claude started, still true or just over: a line that jumped back to "Thinking" between two calls
    /// would flicker all day. nil before the turn's first call.
    var doing: String?
    /// Goes up with every new call: the lantern sways once when it changes.
    var beats = 0
    /// nil while the turn goes on.
    var ended: TurnEnd?
    /// When, by the transcript's own clock.
    var endedAt: Date?
    var asked: AskedCall?
    /// The last command Claude left running in the background: ServerWatch looks whether it is a server.
    var background: String?
    /// `doing` already speaks of the subagents.
    var speaksOfAgents = false
    /// The last nine calls, oldest first. Empty unless asked for.
    var steps: [SessionStep] = []
    /// Claude's own words, while they are the last thing in the transcript. Only with `steps`.
    var said: String?
    /// Nothing was said in this conversation yet: just started, or right after `/clear`.
    var blank = false
    /// When the file was read. A reading from before a status change says nothing about what came after.
    var at = Date.distantPast

    /// The same thing to look at (`at` moves with every read).
    func says(_ o: FeedReading) -> Bool { var a = self; a.at = o.at; return a == o }
}

// MARK: - Parsing

/// Follows one conversation line by line. A value with no clock and no files, so the rules can be tested.
struct FeedParser {
    static let kept = 9
    /// Past this a line is a picture or a huge output: only which call it answers is read from it.
    static let bigLine = 256 << 10

    /// A subagent's own file: its lines are all marked as a side chain.
    let sidechain: Bool
    private struct Open { var name: String; var command: String?; var words: StepWords?; var at: Date?; var file: String? }
    private var open: [String: Open] = [:]
    private var openOrder: [String] = []
    private(set) var steps: [SessionStep] = []
    private var beats = 0
    /// Somebody said something: you or Claude.
    private var begun = false
    private var doing: String?
    private var ended: TurnEnd? { didSet { if ended != nil { endedAt = lineAt } } }
    private var endedAt: Date?, lineAt: Date?
    private var background: String?
    // The turn so far
    /// The turn's beginning was read, so what it changed can be counted.
    private var fromStart: Bool
    private var edited = Set<String>()
    private var tests: (ok: Bool, count: TestCount?)?
    private var landed: String?
    private var lastText: String?
    /// The words nothing has followed yet.
    private(set) var said: String?
    /// How many tests a command ran last time, so the next run can say it: "Running 38 tests".
    private var testTotals: [String: Int] = [:]

    init(sidechain: Bool = false, fromStart: Bool = false) { self.sidechain = sidechain; self.fromStart = fromStart }

    var reading: FeedReading {
        var r = FeedReading(doing: doing, beats: beats, ended: ended, background: background)
        r.blank = !begun
        r.endedAt = ended == nil ? nil : endedAt
        let calls = openOrder.compactMap { id in open[id].map { (id, $0) } }
        if ended == nil, calls.count > 1, calls.allSatisfy({ $0.1.words?.kind == .read }) { r.doing = "Reading \(calls.count) files" }
        if ended == nil, !calls.isEmpty, calls.allSatisfy({ $0.1.name == "Agent" || $0.1.name == "Task" }) {
            r.doing = calls.count == 1 ? "A subagent is working" : "\(calls.count) subagents are working"
            r.speaksOfAgents = true
        }
        if calls.count == 1, let words = calls[0].1.words {
            r.asked = AskedCall(id: calls[0].0, tool: calls[0].1.name, command: calls[0].1.command, words: words, at: calls[0].1.at)
        }
        return r
    }

    // MARK: Lines

    private static let skipped = ["{\"type\":\"api-request", "{\"type\":\"attachment\"", "{\"type\":\"file-history", "{\"type\":\"queue-operation\"", "{\"type\":\"call-started\""].map { Data($0.utf8) }
    private static let wanted = ["\"type\":\"assistant\"", "\"type\":\"user\"", "\"turn_duration\"", "\"compact_boundary\""].map { Data($0.utf8) }

    mutating func line(_ l: Data) {
        guard !Self.skipped.contains(where: { l.starts(with: $0) }), Self.wanted.contains(where: { l.range(of: $0) != nil }) else { return }
        if l.count > Self.bigLine { big(l); return }
        guard let o = (try? JSONSerialization.jsonObject(with: l)) as? [String: Any], o["isSidechain"] as? Bool ?? false == sidechain else { return }
        // Copies of old messages have no time of their own.
        guard let at = TranscriptReader.date(o["timestamp"]) else { return }
        lineAt = at
        switch o["type"] as? String {
        case "assistant": assistant(o, at)
        case "user": user(o, at)
        case "system" where o["subtype"] as? String == "turn_duration":
            if ended == nil, open.isEmpty { ended = .finished(summary()) }
        // `/compact`: whatever the turn before came to is over. One that Claude makes by itself is in the middle of a turn.
        case "system" where o["subtype"] as? String == "compact_boundary" && (o["compactMetadata"] as? [String: Any])?["trigger"] as? String == "manual":
            dropOpen()
            said = nil
            ended = .finished("Compacted the conversation")
        default: break
        }
    }

    /// `"tool_use_id":"…"` unescaped can only be the line's own: inside a string its quotes carry backslashes.
    private mutating func big(_ l: Data) {
        for id in Self.answeredCalls(in: l) { close(id, state: .done, at: nil) }
    }

    static func answeredCalls(in l: Data) -> [String] {
        let mark = Data("\"tool_use_id\":\"".utf8)
        var out: [String] = [], from = l.startIndex
        while let r = l.range(of: mark, in: from..<l.endIndex), let end = l[r.upperBound...].prefix(200).firstIndex(of: UInt8(ascii: "\"")) {
            let id = String(decoding: l[r.upperBound..<end], as: UTF8.self)
            if !out.contains(id) { out.append(id) }
            from = end
        }
        return out
    }

    private mutating func assistant(_ o: [String: Any], _ at: Date) {
        let msg = o["message"] as? [String: Any]
        let content = msg?["content"] as? [[String: Any]] ?? []
        if o["isApiErrorMessage"] as? Bool == true || o["error"] is String {
            dropOpen()
            ended = .stopped(Self.reason(o, content))
            return
        }
        ended = nil
        begun = true
        var calls = false
        for c in content {
            switch c["type"] as? String {
            case "text": if let t = c["text"] as? String, !t.isEmpty { lastText = t; said = String(t.prefix(6000)) }
            case "tool_use":
                calls = true
                guard let id = c["id"] as? String, let name = c["name"] as? String, open[id] == nil else { continue }
                called(id, name, c["input"] as? [String: Any] ?? [:], at)
            default: break
            }
        }
        let stop = msg?["stop_reason"] as? String
        if !calls, open.isEmpty, stop == "end_turn" || stop == "stop_sequence" { ended = .finished(summary()) }
    }

    private mutating func called(_ id: String, _ name: String, _ input: [String: Any], _ at: Date) {
        var words = StepWords.read(name, input)
        let command = name == "Bash" ? input["command"] as? String : nil
        if let command, words?.command?.kind == .test, let n = testTotals[command], n > 1 { words?.doing = "Running \(n.formatted()) tests" }
        open[id] = Open(name: name, command: command, words: words, at: at, file: (input["file_path"] ?? input["notebook_path"]) as? String)
        openOrder.append(id)
        guard let words else { return }
        beats += 1
        doing = words.doing
        said = nil
        steps.append(SessionStep(id: id, words: words, startedAt: at, change: StepChange.read(name, input)))
        if steps.count > Self.kept { steps.removeFirst(steps.count - Self.kept) }
    }

    private mutating func user(_ o: [String: Any], _ at: Date) {
        let content = (o["message"] as? [String: Any])?["content"]
        if let blocks = content as? [[String: Any]] {
            var results = false
            for c in blocks where c["type"] as? String == "tool_result" {
                results = true
                if let id = c["tool_use_id"] as? String { answered(id, c, o["toolUseResult"] as? [String: Any], at) }
            }
            if results { return }
        }
        guard let text = TranscriptReader.promptText(content), o["isMeta"] as? Bool != true, o["isCompactSummary"] as? Bool != true else { return }
        if text.hasPrefix("[Request interrupted") { dropOpen(); ended = .interrupted; return }
        if text.hasPrefix("<task-notification>") { ended = nil; return }   // a command of Claude's reported back: it goes on
        guard !text.hasPrefix("<") else { return }
        // A new turn.
        begun = true
        dropOpen()
        fromStart = true
        edited = []; tests = nil; landed = nil; lastText = nil; said = nil; doing = nil; ended = nil
    }

    private mutating func answered(_ id: String, _ c: [String: Any], _ result: [String: Any]?, _ at: Date) {
        guard let call = open[id] else { return }
        let error = c["is_error"] as? Bool == true
        let text = TranscriptReader.resultText(c["content"]) ?? ""
        let refused = error && text.contains("doesn't want to proceed")
        var note: String?
        if !error, let f = call.file, ["Edit", "MultiEdit", "Write", "NotebookEdit"].contains(call.name) {
            edited.insert(f)
            tests = nil   // whatever passed before says nothing about this change
        }
        if call.name == "Bash", let task = result?["backgroundTaskId"] as? String { background = task }
        if call.name == "Bash", !refused, result?["backgroundTaskId"] == nil, let kind = call.words?.command?.kind {
            if kind == .test {
                let run = Self.judge(call.command ?? "", failed: error || result?["hiddenRunFailure"] is String, output: text)
                tests = run
                if let n = run?.count {
                    if let bad = n.failed, bad > 0 { note = "\(bad.formatted()) failed" } else if let good = n.passed { note = "\(good.formatted()) passed" }
                    if let c = call.command { testTotals[c] = (n.passed ?? 0) + (n.failed ?? 0) }
                    if testTotals.count > 32 { testTotals = [:] }
                }
            }
            if !error {
                let op = result?["gitOperation"] as? [String: Any]
                if let pr = op?["pr"] as? [String: Any], pr["action"] as? String == "created", let n = pr["number"] as? Int { landed = "opened #\(n)" }
                else if kind == .commit, landed == nil { landed = "committed" }
            }
        }
        if call.name == "Bash", let i = steps.lastIndex(where: { $0.id == id }) {
            steps[i].output = text.suffix(2000).split(whereSeparator: \.isNewline).suffix(5).map { String($0.prefix(200)) }
        }
        close(id, state: refused ? .refused : error ? .failed : .done, at: at, note: note)
    }

    private mutating func close(_ id: String, state: SessionStep.State, at: Date?, note: String? = nil) {
        guard open.removeValue(forKey: id) != nil else { return }
        openOrder.removeAll { $0 == id }
        if let i = steps.lastIndex(where: { $0.id == id }) { steps[i].state = state; steps[i].endedAt = at; steps[i].note = note }
    }

    /// The turn was cut off: what was still open will never be answered.
    private mutating func dropOpen() {
        for id in openOrder { if let i = steps.lastIndex(where: { $0.id == id }) { steps[i].state = .refused } }
        open = [:]; openOrder = []
    }

    // MARK: Words

    /// A run passed only when it says so: `npm test | tail` succeeds whatever the tests did.
    static func judge(_ command: String, failed: Bool, output: String) -> (ok: Bool, count: TestCount?)? {
        let count = TestCount.read(output)
        if failed || (count?.failed ?? 0) > 0 { return (false, count) }
        if (count?.passed ?? 0) > 0 { return (true, count) }
        return command.contains("|") ? nil : (true, nil)
    }

    /// Whether what was read is enough to say what Claude did or said last.
    var saysSomething: Bool { lastText != nil || !steps.isEmpty }

    private func summary() -> String? {
        if fromStart, !edited.isEmpty {
            var s = edited.count == 1 ? "Edited 1 file" : "Edited \(edited.count.formatted()) files"
            if let t = tests {
                let bad = t.count?.failed ?? 0
                s += t.ok ? ", all tests pass" : bad > 0 ? ", \(bad.formatted()) test\(bad == 1 ? " fails" : "s fail")" : ", tests fail"
            } else if let landed { s += ", " + landed }
            return s
        }
        return lastText.flatMap { Self.firstSentence($0) }
    }

    /// The first sentence of Claude's answer without its Markdown, when it fits a line.
    static func firstSentence(_ text: String, limit: Int = 90) -> String? {
        for raw in text.prefix(4000).split(whereSeparator: \.isNewline) {
            var s = raw.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("```") || s.hasPrefix("|") || s.hasPrefix("---") { return nil }
            s = String(s.drop { "#>*- ".contains($0) })
            s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            guard s.contains(where: \.isLetter) else { continue }
            if let end = s.range(of: #"[.!?:](\s|$)"#, options: .regularExpression) { s = String(s[..<end.lowerBound]) + (s[end.lowerBound] == "?" ? "?" : "") }
            return StepWords.clip(s, limit)
        }
        return nil
    }
    /// The line of a finished session as a title over its answer: the whole first sentence, which the one line of a list
    /// cuts, or nil when it is too long for a title (the answer below says it anyway).
    static func title(for line: String, said: String) -> String? {
        guard line.hasSuffix("…"), let whole = firstSentence(said, limit: titleLimit), whole.hasPrefix(line.dropLast().trimmingCharacters(in: .whitespaces)) else { return line }
        return whole.hasSuffix("…") ? nil : whole
    }
    static let titleLimit = 140

    /// The answer without the sentence that already stands above it as a title. All of it when the title says something else.
    static func rest(of text: String, after title: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !title.hasSuffix("…"), firstSentence(t, limit: titleLimit) == title, sentenceEnd(t) == t.endIndex || t[sentenceEnd(t)] != ":", let end = t.range(of: #"[.!?:]?(\s*\n|\s|$)"#, options: .regularExpression, range: sentenceEnd(t)..<t.endIndex) else { return text }
        return String(t[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func sentenceEnd(_ t: String) -> String.Index {
        let line = t.firstIndex(where: \.isNewline) ?? t.endIndex
        return t.range(of: #"[.!?:](\s|$)"#, options: .regularExpression, range: t.startIndex..<line)?.lowerBound ?? line
    }

    private static func reason(_ o: [String: Any], _ content: [[String: Any]]) -> StopReason {
        let text = content.compactMap { $0["text"] as? String }.joined(separator: " ").lowercased()
        switch o["error"] as? String ?? "" {
        case "authentication_failed": return .loggedOut
        case "rate_limit":
            // The same word covers a used-up plan and a busy server.
            guard text.contains("limit") && (text.contains("hit your") || text.contains("reached") || text.contains("resets")) else { return .service }
            let at = ((o["quotaLimits"] as? [String: Any])?["resetsAt"] as? NSNumber)?.doubleValue
            return .usageLimit(until: at.map { Date(timeIntervalSince1970: $0) })
        case "server_error":
            return ["connection", "internet", "timed out", "sleep", "stopped arriving", "can't reach"].contains { text.contains($0) } ? .connection : .service
        default: return .service
        }
    }
}

// MARK: - Reading

/// The end of one transcript. Used from one queue.
final class TranscriptTail {
    static let window: UInt64 = 64 << 10
    /// More than this at once: start again from the end.
    static let most: UInt64 = 1 << 20

    let path: String
    private let sidechain: Bool
    private(set) var parser: FeedParser
    private(set) var offset: UInt64 = 0
    private var seeded = false
    /// Bytes read from the disk so far, for the checks.
    private(set) var bytesRead: UInt64 = 0

    init(path: String, sidechain: Bool = false) {
        self.path = path
        self.sidechain = sidechain
        parser = FeedParser(sidechain: sidechain)
    }

    /// Reads what was added. false when there was nothing new.
    @discardableResult
    func update() -> Bool {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size > 0 else { return false }
        let size = UInt64(st.st_size)
        if !seeded || size < offset || size - offset > Self.most {
            // Claude writes rows of its own of up to 100 KB after its answer. When the end of the file holds neither words
            // nor steps, look further back, at most twice.
            var window = Self.window, found = false
            while true {
                let start = size > window ? size - window : 0
                parser = FeedParser(sidechain: sidechain, fromStart: start == 0)
                seeded = true
                offset = start
                found = read(fd, to: size, cutFirst: start > 0) || found
                if start == 0 || window >= Self.most || parser.saysSomething { return found }
                window *= 4
            }
        }
        guard size > offset else { return false }
        return read(fd, to: size, cutFirst: false)
    }

    private func read(_ fd: Int32, to size: UInt64, cutFirst: Bool) -> Bool {
        var data = Data(count: Int(size - offset))
        let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, off_t(offset)) }
        guard n > 0 else { return false }
        bytesRead += UInt64(n)
        data.count = n
        // A line still being written waits for its end.
        guard let last = data.lastIndex(of: 0x0A) else { return false }
        var from = data.startIndex
        if cutFirst, let nl = data.firstIndex(of: 0x0A) { from = nl + 1 }
        offset += UInt64(last + 1 - data.startIndex)
        guard from <= last else { return true }
        autoreleasepool {
            for l in data[from...last].split(separator: 0x0A, omittingEmptySubsequences: true) { parser.line(l) }
        }
        return true
    }
}

/// A file watch that sleeps after each event until it is told to listen again, so a file that grows a hundred times a
/// second wakes Mochi once. Used from one queue.
final class NapWatch {
    private let source: DispatchSourceFileSystemObject
    private var asleep = false
    private var stopped = false

    init?(path: String, queue: DispatchQueue, onEvent: @escaping (_ gone: Bool) -> Void) {
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.extend, .write, .delete, .rename], queue: queue)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            guard let self, !self.stopped, !self.asleep else { return }
            self.asleep = true
            self.source.suspend()
            onEvent(!self.source.data.isDisjoint(with: [.delete, .rename]))
        }
        source.resume()
    }

    /// Call before reading: what is written after the read is then heard.
    func listen() {
        guard asleep, !stopped else { return }
        asleep = false
        source.resume()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        source.cancel()
        if asleep { source.resume() }   // a suspended source is never let go
    }

    deinit { stop() }
}

/// One transcript being followed: reads now, or on every change while `follow` is on, at most once a second.
/// Everything but `init` runs on `queue`.
final class TranscriptFollower: @unchecked Sendable {
    static let every: TimeInterval = 1

    private let tail: TranscriptTail
    private let queue: DispatchQueue
    private let deliver: (FeedReading) -> Void
    private var watch: NapWatch?
    private var following = false
    private var pending: DispatchWorkItem?
    private var lastRead = Date.distantPast
    private var tries = 0
    private(set) var reads = 0

    init(path: String, sidechain: Bool = false, queue: DispatchQueue, deliver: @escaping (FeedReading) -> Void) {
        tail = TranscriptTail(path: path, sidechain: sidechain)
        self.queue = queue
        self.deliver = deliver
    }

    var isWatching: Bool { watch != nil }

    func follow(_ on: Bool) {
        guard on != following else { return }
        following = on
        tries = 0
        if on { arm() } else { watch?.stop(); watch = nil; pending?.cancel(); pending = nil }
    }

    private func arm() {
        guard following, watch == nil else { return }
        watch = NapWatch(path: tail.path, queue: queue) { [weak self] gone in
            guard let self else { return }
            if gone { self.watch?.stop(); self.watch = nil }
            self.readSoon()
        }
        if watch != nil { tries = 0; return }
        // A new session's transcript appears with its first prompt.
        tries += 1
        guard tries <= 5 else { return }
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.following, self.watch == nil else { return }
            self.arm()
            if self.watch != nil { self.read() }
        }
    }

    private func readSoon() {
        guard pending == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending = nil
            self.read()
        }
        pending = item
        queue.asyncAfter(deadline: .now() + max(0.05, Self.every - Date().timeIntervalSince(lastRead)), execute: item)
    }

    func read() {
        pending?.cancel(); pending = nil
        if following, watch == nil { arm() }
        watch?.listen()
        lastRead = Date()
        reads += 1
        tail.update()
        var r = tail.parser.reading
        r.steps = tail.parser.steps
        r.said = tail.parser.said
        r.at = lastRead
        deliver(r)
    }
}

// MARK: - Every session's feed

/// The feeds of the open sessions. DataSpine tells it what is open (`sync`), the window whether it is on screen
/// (`setShown`), and Overview when it wants the steps.
@MainActor
final class SessionFeeds {
    private final class Entry {
        let path: String
        let follower: TranscriptFollower
        var reading: FeedReading?
        /// The status change this session was last read for.
        var readFor: Date??
        var following = false
        init(path: String, follower: TranscriptFollower) { self.path = path; self.follower = follower }
    }

    private let queue = DispatchQueue(label: "mochi.feeds", qos: .utility)
    private var sessions: [UUID: Entry] = [:]
    private var agents: [UUID: [String: Entry]] = [:]
    private var live: [LiveSession] = []
    private var shown = false
    private var stepsFor: [UUID: Int] = [:]
    private var changed = Set<UUID>()
    /// A subagent's own line is worth a watch for this many of a session's running ones.
    static let mostAgents = 8

    /// Sessions whose line or steps changed, a few times a second at most.
    var onChange: ((Set<UUID>) -> Void)?

    // MARK: Asking

    /// What the session's transcript says. `steps` only while asked for (`askSteps`).
    func reading(_ id: UUID) -> FeedReading? {
        guard var r = sessions[id]?.reading else { return nil }
        if stepsFor[id] == nil { r.steps = []; r.said = nil }
        return r
    }

    /// Running subagents' own readings, by agent id. Only while the session's steps are asked for.
    func agentReadings(_ id: UUID) -> [String: FeedReading] { agents[id]?.compactMapValues(\.reading) ?? [:] }

    func hasSteps(_ id: UUID) -> Bool { stepsFor[id] != nil }

    /// Overview is open on this session. Every call needs its `doneWithSteps`.
    func askSteps(_ id: UUID) {
        stepsFor[id, default: 0] += 1
        syncAgents()
        if let e = sessions[id], !e.following { read(e) }
    }

    func doneWithSteps(_ id: UUID) {
        guard let n = stepsFor[id] else { return }
        stepsFor[id] = n > 1 ? n - 1 : nil
        syncAgents()
    }

    /// Some window shows sessions: on screen, not merely open. Off, nothing is watched.
    func setShown(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        sync(live)
    }

    // MARK: Following

    func sync(_ list: [LiveSession]) {
        live = list
        let open = Set(list.map(\.id))
        for (id, e) in sessions where !open.contains(id) { drop(e); sessions[id] = nil; stepsFor[id] = nil }
        for s in list {
            guard let path = s.transcriptPath, s.isClaude || s.kind == .claude else { continue }
            let e: Entry
            if let old = sessions[s.id], old.path == path { e = old } else {
                sessions[s.id].map(drop)
                e = make(path, sidechain: false, session: s.id, agent: nil)
                sessions[s.id] = e
            }
            let follow = shown && s.status != .exited && s.work == .turn
            let was = e.following
            if follow != was {
                e.following = follow
                let f = e.follower
                queue.async { f.follow(follow) }
            }
            if follow, !was { read(e); e.readFor = .some(s.statusChangedAt) }
            // A turn just ended, or this session was never looked at. Its last line may land a moment later.
            else if !follow, s.work != .turn, e.readFor != .some(s.statusChangedAt) {
                e.readFor = .some(s.statusChangedAt)
                read(e)
                let f = e.follower
                queue.asyncAfter(deadline: .now() + 1) { f.read() }
            }
        }
        syncAgents()
    }

    private func syncAgents() {
        for (id, list) in agents where stepsFor[id] == nil || sessions[id] == nil { list.values.forEach(drop); agents[id] = nil }
        for id in stepsFor.keys {
            guard let s = live.first(where: { $0.id == id }), let main = sessions[id] else { continue }
            let running = shown ? s.agents.filter(\.running).suffix(Self.mostAgents) : []
            let ids = Set(running.map(\.id))
            for (a, e) in agents[id] ?? [:] where !ids.contains(a) { drop(e); agents[id]?[a] = nil }
            for a in running where agents[id]?[a.id] == nil {
                let path = (main.path as NSString).deletingPathExtension + "/subagents/agent-\(a.id).jsonl"
                let e = make(path, sidechain: true, session: id, agent: a.id)
                e.following = true
                agents[id, default: [:]][a.id] = e
                let f = e.follower
                queue.async { f.follow(true); f.read() }
            }
        }
    }

    private func make(_ path: String, sidechain: Bool, session: UUID, agent: String?) -> Entry {
        Entry(path: path, follower: TranscriptFollower(path: path, sidechain: sidechain, queue: queue) { [weak self] r in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.got(r, path: path, session: session, agent: agent) } }
        })
    }

    private func read(_ e: Entry) { let f = e.follower; queue.async { f.read() } }
    private func drop(_ e: Entry) { let f = e.follower; queue.async { f.follow(false) } }

    private func got(_ r: FeedReading, path: String, session: UUID, agent: String?) {
        guard let e = agent.map({ agents[session]?[$0] }) ?? sessions[session], e.path == path else { return }
        // Nothing to see: keep the time of the read, tell nobody. (A new time matters once: when the old reading was
        // from before the session's last status change.)
        let old = e.reading
        e.reading = r
        if let old, old.says(r) {
            let since = live.first { $0.id == session }?.statusChangedAt ?? .distantPast
            if agent != nil || old.at >= since { return }
        }
        if changed.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let ids = self.changed
                    self.changed = []
                    self.onChange?(ids)
                }
            }
        }
        changed.insert(session)
    }

    /// For the idle check: how many files are being watched right now.
    func watching() -> Int { sessions.values.filter(\.following).count + agents.values.reduce(0) { $0 + $1.count } }
}

// MARK: - The command in a permission question

/// Whether a permission question may be answered outside the terminal (BUILD-PLAN, section 4: "Allow once" only when
/// the exact command is known, else "Open").
///
/// The transcript has the call before you answer, but doesn't say which call the question is about, and a hook of the
/// person's may have changed it. So it takes all of: Claude itself says it waits for permission; one open call and no
/// running subagent (theirs are in other files); a shell command; and the whole command readable on Claude's own screen.
/// Whoever sends the answer must ask again right before sending, on a fresh screen.
enum AskedCommand {
    static func exact(_ asked: AskedCall?, waitingFor: String?, runningAgents: Int, screen: [String]) -> String? {
        guard waitingFor == "permission prompt", runningAgents == 0, let command = asked?.command, !command.isEmpty, command.count <= 2000 else { return nil }
        // Nothing in it may be invisible or reorder what is shown.
        let hidden = command.unicodeScalars.contains { c in
            c != "\n" && c != "\t" && [.control, .format, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator].contains(c.properties.generalCategory)
        }
        guard !hidden else { return nil }
        func squeezed(_ s: String) -> String { String(s.filter { !$0.isWhitespace && !$0.isNewline }) }
        let frame = CharacterSet(charactersIn: " │|╭╮╰╯─┃")
        let rows = screen.map { squeezed($0.trimmingCharacters(in: frame)) }, wanted = squeezed(command)
        // Whole rows, nothing before or after it: a longer command that merely contains this one is another command.
        for i in rows.indices where !rows[i].isEmpty && wanted.hasPrefix(rows[i]) {
            var seen = ""
            for row in rows[i...] {
                seen += row
                if seen == wanted { return command }
                if !wanted.hasPrefix(seen) { break }
            }
        }
        return nil
    }
}
