import AppKit

// I1 (spec 9c.4): rendered answers in the side panel.
//
// Mochi reads the selected session's transcript and, for each FINISHED assistant message (the last message of a
// turn: stop_reason end_turn, stop_sequence or max_tokens; main chain only), applies the relevance rule from the
// cc-intelligent-ui spike (`AnswerRelevance.worthDrawing`). A message that qualifies becomes a "rendered answer"
// the Preview page can show with the offline Markdown renderer (plus KaTeX for math).
//
// Never forced, never in Claude's way:
// - Nothing is added to Claude's prompt or session, nothing runs in it, no clipboard access. Mochi only reads
//   the transcript file Claude Code already writes.
// - It never opens the side panel. A new qualifying answer while the panel isn't on Preview lights a quiet dot on
//   the Preview page icon (MainWindow.refreshPanelTabs); a panel already on Preview updates in place.
// - One global switch: Settings › General › Rendered answers (`MochiSettings.renderedAnswers`, on by default).
//
// Cost: only the selected session's transcript is watched (FSWatch on its folder, file events, no polling). Reads
// are incremental (bytes appended since the last read) on a utility queue; the first read of a session looks at
// the transcript's last `firstReadBytes` only. Lines are pre-filtered with memmem before any JSON parsing. At most
// `keep` answers per session are held, each capped at `maxAnswerBytes`, and readers of up to `cachedSessions`
// recent sessions are kept so switching back costs only the new bytes.

// MARK: - Setting

extension MochiSettings {
    static let renderedAnswersKey = "settings.renderedAnswers"

    /// Rendered answers in the side panel's Preview (I1). On by default.
    static var renderedAnswers: Bool {
        get { UserDefaults.standard.object(forKey: renderedAnswersKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: renderedAnswersKey)
            changed(renderedAnswersKey)
        }
    }

    /// For "Reset Mochi settings" (SettingsPage): the key lives outside `Key`, so it's cleared here.
    static func resetRenderedAnswers() {
        UserDefaults.standard.removeObject(forKey: renderedAnswersKey)
        changed(renderedAnswersKey)
    }
}

extension Notification.Name {
    /// RenderedAnswers changed: the followed session, its answers, or the unseen dot. userInfo["arrived"] = true
    /// when a new qualifying answer arrived (not on a session switch or the first read).
    static let mochiRenderedAnswersChanged = Notification.Name("MochiRenderedAnswersChanged")
}

// MARK: - Relevance rule

/// The spike's `worthDrawing` (spikes/intelligent-ui/patches/relevance-gate.diff), ported. An answer is worth
/// drawing when it has a Markdown table, display math, two or more inline LaTeX spans, a local image, or long
/// structured Markdown (3+ headings, or 2 headings over 25 non-empty lines). Plain prose, short replies and
/// code-only replies stay text. `$5` and `$PATH` aren't math. (The spike's Typst branch is left out: Mochi doesn't
/// render Typst, so a typst block counts as code, like a mermaid one.)
enum AnswerRelevance {
    enum Reason: String {
        case table, displayMath = "display math", inlineMath = "inline math", image, structured

        var title: String {
            switch self {
            case .table: "Table"
            case .displayMath, .inlineMath: "Math"
            case .image: "Image"
            case .structured: "Structured"
            }
        }
    }

    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static let fence = re("^( {0,3})(`{3,}|~{3,})\\s*([^\\s`]*)")
    private static let inlineCode = re("`[^`\\n]*`")
    private static let tableRow = re("^\\s*\\|?.*\\|.*\\|?\\s*$")
    private static let tableRule = re("^\\s*\\|?\\s*:?-{3,}:?\\s*(\\|\\s*:?-{3,}:?\\s*)+\\|?\\s*$")
    private static let displayMath = re("\\$\\$[\\s\\S]+?\\$\\$|\\\\\\[[\\s\\S]+?\\\\\\]|\\\\begin\\{(equation|align|matrix|pmatrix|bmatrix|cases)")
    private static let inlineMath = re("(^|[^\\\\$\\w])\\$(?!\\s)([^$\\n]{1,200}?)(?<!\\s)\\$(?![\\w$])")
    private static let texish = re("\\\\[a-zA-Z]+|[\\^_{}]")
    private static let heading = re("^ {0,3}#{1,6}\\s")
    private static let image = re("!\\[([^\\]]*)\\]\\(\\s*<?([^)\\s>]+)>?(?:\\s+\"[^\"]*\")?\\s*\\)")
    private static let scheme = re("^[a-zA-Z][a-zA-Z0-9+.-]*:")

    private static func matches(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// The reason an answer reads better drawn, or nil to leave it as text.
    static func worthDrawing(_ markdown: String) -> Reason? {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var open: String?
        var prose: [String] = []
        for line in lines {
            let ns = line as NSString
            let m = fence.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
            if let o = open {
                if let m {
                    let mark = ns.substring(with: m.range(at: 2))
                    let info = m.range(at: 3).location == NSNotFound ? "" : ns.substring(with: m.range(at: 3))
                    if mark.first == o.first, mark.count >= o.count, info.isEmpty { open = nil }
                }
                continue
            }
            if let m {
                open = ns.substring(with: m.range(at: 2))
                continue
            }
            prose.append(line)
        }
        let joined = prose.joined(separator: "\n")
        let text = inlineCode.stringByReplacingMatches(in: joined, range: NSRange(joined.startIndex..., in: joined), withTemplate: "")
        if prose.count >= 2 {
            for i in 0..<(prose.count - 1) where matches(tableRow, prose[i]) && matches(tableRule, prose[i + 1]) {
                return .table
            }
        }
        if matches(displayMath, text) { return .displayMath }
        let spans = inlineMath.matches(in: text, range: NSRange(text.startIndex..., in: text))
        let ns = text as NSString
        if spans.filter({ matches(texish, ns.substring(with: $0.range)) }).count >= 2 { return .inlineMath }
        if !localImages(markdown).isEmpty { return .image }
        let nonEmpty = prose.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        let headings = prose.filter { matches(heading, $0) }.count
        if headings >= 3 || (headings >= 2 && nonEmpty >= 25) { return .structured }
        return nil
    }

    /// Local image paths Markdown names outside code fences (no scheme, or file:).
    static func localImages(_ markdown: String) -> [String] {
        var found: [String] = []
        var open: (char: Character, len: Int)?
        for line in markdown.components(separatedBy: "\n") {
            let ns = line as NSString
            let m = fence.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
            if let o = open {
                if let m {
                    let mark = ns.substring(with: m.range(at: 2))
                    if mark.first == o.char, mark.count >= o.len, line.trimmingCharacters(in: .whitespaces) == mark { open = nil }
                }
                continue
            }
            if let m {
                let mark = ns.substring(with: m.range(at: 2))
                open = (mark.first ?? "`", mark.count)
                continue
            }
            for r in image.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                let ref = ns.substring(with: r.range(at: 2))
                if !matches(scheme, ref) || ref.lowercased().hasPrefix("file:") { found.append(ref) }
            }
        }
        return found
    }
}

// MARK: - Answers

struct RenderedAnswer: Equatable {
    /// The assistant message id (stable across reads).
    var id: String
    var markdown: String
    var reason: AnswerRelevance.Reason
    var at: Date?

    /// A short label for the picker: the first heading, else the first line of prose.
    var title: String {
        var fenced = false
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { fenced.toggle(); continue }
            if fenced || line.isEmpty || line.hasPrefix("|") || line.hasPrefix("$$") { continue }
            var t = line.drop { $0 == "#" || $0 == " " || $0 == ">" || $0 == "-" || $0 == "*" }
            t = t.prefix(80)
            let s = String(t).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            if !s.isEmpty { return s }
        }
        return reason.title
    }
}

/// Reads one transcript's finished assistant messages, incrementally. Not thread-safe: used only on
/// RenderedAnswers.queue.
final class AnswerTail {
    let path: String
    private(set) var offset: UInt64 = 0
    private(set) var answers: [RenderedAnswer] = []
    /// Text blocks of recent messages by id (a message's blocks are written as separate lines).
    private var texts: [String: String] = [:]
    private var order: [String] = []
    /// Finished messages looked at, with the decision (for the test log).
    private(set) var decisions: [(id: String, reason: String, chars: Int)] = []

    static let firstReadBytes: UInt64 = 4 << 20
    static let keep = 20
    static let maxAnswerBytes = 256 << 10
    private static let maxLine = 8 << 20

    init(path: String) { self.path = path }

    /// Reads appended bytes. Returns the ids of answers added or changed by this read.
    func update() -> [String] {
        var st = stat()
        guard stat(path, &st) == 0 else { return [] }
        let size = UInt64(st.st_size)
        if size < offset { offset = 0; answers = []; texts = [:]; order = [] }   // rewritten
        guard size > offset, let fh = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? fh.close() }
        var skipPartial = false
        if offset == 0, size > Self.firstReadBytes {
            offset = size - Self.firstReadBytes
            skipPartial = true                          // land on the next whole line
        }
        try? fh.seek(toOffset: offset)
        var carry = Data()
        var pos = offset
        var touched: [String] = []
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
                        if skipPartial { skipPartial = false }
                        else if end > start { handle(UnsafeRawBufferPointer(start: base + start, count: end - start), &touched) }
                        start = end + 1
                    }
                    consumed = start
                }
                pos += UInt64(consumed)
                carry = buf.subdata(in: consumed..<buf.count)
                if carry.count > Self.maxLine { pos += UInt64(carry.count); carry = Data() }   // a runaway line: skip it
                return true
            }
            if !more { break }
        }
        offset = pos
        return touched
    }

    private static let needles = ["\"type\":\"assistant\"", "\"type\":\"text\""]
    private static let finished = ["\"stop_reason\":\"end_turn\"", "\"stop_reason\":\"stop_sequence\"", "\"stop_reason\":\"max_tokens\""]

    private func handle(_ line: UnsafeRawBufferPointer, _ touched: inout [String]) {
        guard let base = line.baseAddress else { return }
        for n in Self.needles where memmem(base, line.count, n, n.utf8.count) == nil { return }
        guard Self.finished.contains(where: { memmem(base, line.count, $0, $0.utf8.count) != nil }),
              let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
              o["type"] as? String == "assistant", o["isSidechain"] as? Bool != true, o["isApiErrorMessage"] as? Bool != true,
              let msg = o["message"] as? [String: Any], let id = msg["id"] as? String,
              msg["model"] as? String != "<synthetic>",
              let content = msg["content"] as? [[String: Any]] else { return }
        let blocks = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        guard !blocks.isEmpty else { return }
        let added = blocks.joined(separator: "\n\n")
        if let prev = texts[id] { texts[id] = prev + "\n\n" + added } else {
            texts[id] = added
            order.append(id)
            if order.count > 64 { texts[order.removeFirst()] = nil }
        }
        guard let text = texts[id] else { return }
        let reason = text.utf8.count <= Self.maxAnswerBytes ? AnswerRelevance.worthDrawing(text) : nil
        if let i = decisions.firstIndex(where: { $0.id == id }) { decisions[i] = (id, reason?.rawValue ?? "text", text.count) }
        else {
            decisions.append((id, reason?.rawValue ?? "text", text.count))
            if decisions.count > 64 { decisions.removeFirst() }
        }
        if let i = answers.firstIndex(where: { $0.id == id }) {
            if let reason { answers[i].markdown = text; answers[i].reason = reason } else { answers.remove(at: i) }
        } else if let reason {
            answers.append(RenderedAnswer(id: id, markdown: text, reason: reason, at: TranscriptReader.date(o["timestamp"])))
            if answers.count > Self.keep { answers.removeFirst(answers.count - Self.keep) }
        } else {
            return
        }
        if !touched.contains(id) { touched.append(id) }
    }
}

// MARK: - The followed session

@MainActor
final class RenderedAnswers {
    static let shared = RenderedAnswers()

    /// The selected session's tab, folder and qualifying answers (oldest first).
    private(set) var tabId: UUID?
    private(set) var cwd: String?
    private(set) var answers: [RenderedAnswer] = []
    var latest: RenderedAnswer? { answers.last }
    /// False from a session switch until that session's transcript has been read once: Preview keeps what it
    /// shows meanwhile instead of flashing an empty state.
    private(set) var loaded = true

    /// A qualifying answer arrived in the selected session that Preview hasn't shown yet.
    var hasUnseen: Bool {
        guard let tabId, let last = answers.last?.id else { return false }
        return seen[tabId] != last
    }

    var enabled: Bool { MochiSettings.renderedAnswers }

    private let queue = DispatchQueue(label: "mochi.answers", qos: .utility)
    private var path: String?
    private var watch: FSWatch?
    private var reading = false
    private var again = false
    /// Readers of recent sessions by transcript path, newest last (touched only on `queue` once handed over).
    private var tails: [String: AnswerTail] = [:]
    private var tailOrder: [String] = []
    /// The answers last read for each cached transcript (main thread copy of the readers' lists).
    private var answersByPath: [String: [RenderedAnswer]] = [:]
    private static let cachedSessions = 4
    /// The last answer Preview showed, per tab (the dot stays off for answers already seen).
    private var seen: [UUID: String] = [:]
    private var settingWatch: NSObjectProtocol?

    private init() {
        settingWatch = NotificationCenter.default.addObserver(forName: .mochiSettingsChanged, object: nil, queue: .main) { [weak self] n in
            guard n.userInfo?["key"] as? String == MochiSettings.renderedAnswersKey else { return }
            MainActor.assumeIsolated { self?.settingChanged() }
        }
    }

    /// The window's selected session (MainWindow calls this whenever it updates the side panel's context, at most
    /// a few times a second; same values cost a comparison). `active` false (window closed, no session) stops
    /// watching.
    #if DEBUG
    var isFollowing: Bool { path != nil }
    #endif
    func follow(tabId: UUID?, transcript: String?, cwd: String?, active: Bool) {
        let want = active && enabled ? transcript : nil
        let tabChanged = tabId != self.tabId
        self.cwd = cwd
        guard tabChanged || want != path else { return }
        self.tabId = tabId
        if want != path {
            watch?.stop()
            watch = nil
            path = want
            if let want {
                let resolved = (want as NSString).resolvingSymlinksInPath
                watch = FSWatch(directory: URL(fileURLWithPath: want).deletingLastPathComponent()) { [weak self] changed in
                    MainActor.assumeIsolated {
                        guard let self, self.path == want else { return }
                        if let changed, !changed.contains(resolved), !changed.contains(want) { return }
                        self.read()
                    }
                }
            }
        }
        // The answers already read for this session (if cached) show at once; the read fills in the rest.
        answers = path.flatMap { answersByPath[$0] } ?? []
        loaded = path == nil || answersByPath[path!] != nil
        post(arrived: false)
        if path != nil { read(first: true) }
    }

    /// Preview showed `id` (the latest, normally): no dot for it.
    func markSeen(_ id: String?) {
        guard let tabId, let id, seen[tabId] != id else { return }
        // Only the latest clears the dot; an older one picked from the list doesn't.
        guard id == answers.last?.id else { return }
        seen[tabId] = id
        if seen.count > 200 { seen.removeAll(); seen[tabId] = id }
        post(arrived: false)
    }

    private func settingChanged() {
        if !enabled {
            watch?.stop()
            watch = nil
            path = nil
            answers = []
            loaded = true
            // Drop the cached readers too: nothing is held while the feature is off.
            tails = [:]
            tailOrder = []
            answersByPath = [:]
            post(arrived: false)
        } else {
            // The window feeds the session again with its next context update; ask for one now.
            post(arrived: false)
        }
    }

    private func tail(for path: String) -> AnswerTail {
        if let t = tails[path] {
            tailOrder.removeAll { $0 == path }
            tailOrder.append(path)
            return t
        }
        let t = AnswerTail(path: path)
        tails[path] = t
        tailOrder.append(path)
        while tailOrder.count > Self.cachedSessions {
            let old = tailOrder.removeFirst()
            tails[old] = nil
            answersByPath[old] = nil
        }
        return t
    }

    /// One read at a time; events during a read run one more after it.
    private func read(first: Bool = false) {
        guard let path else { return }
        if reading { again = true; return }
        reading = true
        let isNew = tails[path] == nil
        let t = tail(for: path)
        let tab = tabId
        queue.async { [weak self] in
            let touched = t.update()
            let list = t.answers
            let log = Self.logLine(t)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.reading = false
                    defer { if self.again { self.again = false; self.read() } }
                    if self.tails[path] === t { self.answersByPath[path] = list }
                    guard self.path == path, self.tabId == tab else { return }
                    if let log { Self.writeLog(log) }
                    // A session read for the first time: what's there is history, not news.
                    if isNew, let tab, let last = list.last?.id, self.seen[tab] == nil { self.seen[tab] = last }
                    let changed = list != self.answers || !self.loaded
                    self.answers = list
                    self.loaded = true
                    if changed || first { self.post(arrived: !isNew && !touched.isEmpty) }
                }
            }
        }
    }

    private func post(arrived: Bool) {
        NotificationCenter.default.post(name: .mochiRenderedAnswersChanged, object: self, userInfo: ["arrived": arrived])
    }

    // MARK: Test log (MOCHI_ANSWERS_LOG=<file>): one line per finished message with the decision.

    private nonisolated static let logPath = ProcessInfo.processInfo.environment["MOCHI_ANSWERS_LOG"]

    private nonisolated static func logLine(_ t: AnswerTail) -> String? {
        guard logPath != nil else { return nil }
        return t.decisions.map { "\($0.id) \($0.reason) chars=\($0.chars)" }.joined(separator: "\n")
    }

    private static func writeLog(_ text: String) {
        guard let p = logPath else { return }
        try? (text + "\n").write(toFile: p, atomically: true, encoding: .utf8)
    }

    var debugSummary: String {
        "answers enabled=\(enabled) tab=\(tabId?.uuidString.prefix(8) ?? "-") watching=\(watch != nil) count=\(answers.count) "
            + "unseen=\(hasUnseen) latest=\(latest.map { "\($0.reason.rawValue):\($0.id.suffix(6))" } ?? "-") cached=\(tails.count)"
    }
}
