import AppKit
import os

// Every session Claude Code has kept on this Mac, for "Bring in your sessions", a project's Earlier and ⌘K
// (docs/redesign/HANDOVER.md, "Bringing in sessions").
//
// Claude Code writes the sessions of the terminal, the editors and its desktop app as transcripts under
// <config folder>/projects/<folder>/<session id>.jsonl. They are only ever read here, never copied, moved or changed, and
// of each one only its beginning (where it was, what was typed first) and its end (Claude's title, when it was last used,
// how it ended): 64 KB each, more only when the first words lie further in. What was read is kept by size and time in our
// own support folder, so a file that hasn't changed is never opened again.
//
// Reading is off the main thread, the newest first, and comes in as it is read. Nothing runs at rest: file events mark what
// changed, and it is read when somebody looks or, at most every fifteen seconds, while the window is open.

struct EarlierSession: Codable, Equatable, Identifiable, Sendable {
    /// Where it was started.
    enum Place: String, Codable, Sendable {
        case terminal, desktop, vscode, jetbrains, other
        /// "the terminal", for a sentence.
        var words: String {
            switch self {
            case .terminal: "the terminal"
            case .desktop: "the desktop app"
            case .vscode: "VS Code"
            case .jetbrains: "a JetBrains editor"
            case .other: "other apps"
            }
        }
        static func of(_ entry: String?) -> Place {
            let e = (entry ?? "cli").lowercased()
            if e == "cli" { return .terminal }
            if e.contains("desktop") { return .desktop }
            if e.contains("vscode") { return .vscode }
            if e.contains("jetbrains") { return .jetbrains }
            return .other
        }
    }
    var id: String
    /// Whose it is: the account's config folder.
    var account: String
    var path: String
    /// The folder it was started in: Claude goes on there.
    var cwd: String
    var started: Date?
    /// The last message, not the file's own time: opening one again writes to it.
    var last: Date
    var title: String?
    /// The first words, tidied (SessionNames), and as they were typed, on one line.
    var words: String?
    var prompt: String?
    /// Claude's last words, for the search and the tooltip.
    var ending: String?
    var place = Place.terminal
    /// Somebody typed something. The others are only counted.
    var typed = true

    @MainActor var name: String { SessionNames.name(own: SidebarNames.name(session: id), title: title, words: words) }
}

// MARK: - Reading one

enum EarlierReader {
    static let head = 64 << 10, tail = 64 << 10
    /// Looking for the first words stops here; a picture in the first message can be megabytes.
    static let most = 1 << 20

    /// Claude Code's own ids are UUIDs. The name of a file ends up in a command line (`--resume <id>`), so nothing else
    /// than letters, digits and dashes is taken for one, and never what reads as an option. "agent-…" are subagents.
    static func isId(_ s: some StringProtocol) -> Bool {
        (1...64).contains(s.utf8.count) && s.utf8.first != 0x2D && !s.hasPrefix("agent-")
            && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D || $0 == 0x5F }
    }

    /// nil: there is nothing in it that says where it ran. Throws when it can't be read now.
    static func read(_ path: String, account: String) throws -> EarlierSession? {
        // never through a link, never waiting for something that isn't a file
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size > 0 else { return nil }
        let size = Int(st.st_size), mtime = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
        func part(_ from: Int, _ n: Int) -> Data {
            var d = Data(count: n), got = 0
            d.withUnsafeMutableBytes { b in
                while got < n { let r = pread(fd, b.baseAddress! + got, n - got, off_t(from + got)); if r <= 0 { break }; got += r }
            }
            return got == n ? d : d.prefix(got)
        }

        var s = EarlierSession(id: ((path as NSString).lastPathComponent as NSString).deletingPathExtension, account: account, path: path, cwd: "", last: mtime)
        var first = First()
        var end = min(size, head), buf = part(0, end)
        // The beginning, a piece at a time until the first words are found
        var from = 0
        while true {
            from = lines(buf, from) { l in !first.take(l) } ?? buf.count
            if first.isDone || end >= size { break }
            if end >= most {
                // one line longer than all of that: a pasted picture. What was written beside it still says something.
                if from < buf.count { first.half(buf[(buf.startIndex + from)...]) }
                break
            }
            let more = min(size - end, end)   // twice as much each time
            buf.append(part(end, more))
            end += more
        }
        if end >= size, !first.isDone, from < buf.count { _ = first.take(buf[(buf.startIndex + from)...]) }   // a last line without its end
        s.started = first.started
        s.place = .of(first.entry)
        s.title = first.title
        s.typed = first.typed
        // the first words that say something, else a greeting or a path, else what Claude answered
        s.words = first.words ?? first.weak ?? (first.picture ? nil : first.answer ?? SessionNames.nothing)
        s.prompt = first.prompt

        // The end
        var last = Last()
        var n = min(size, tail), d = Data()
        while true {
            d = part(size - n, n)
            last = Last()
            backwards(d, whole: n == size) { l in !last.take(l) }
            if last.title != nil || n >= min(size, 256 << 10) { break }
            // Claude writes the title again every few turns: seldom further back than this, and then it hasn't one
            n = min(size, 256 << 10)
        }
        // Claude Code writes the folder behind the message, so after a first line of megabytes it is only found further on
        guard let cwd = first.cwd ?? value("cwd", d), isFolder(cwd) else { return nil }
        s.cwd = cwd
        s.title = SessionNames.title(last.custom) ?? SessionNames.title(last.title) ?? SessionNames.title(first.title)
        // a time that lies after the file's own, or before there was a Claude Code, was a wrong clock
        if let at = last.at, at <= mtime.addingTimeInterval(86_400), at > Date(timeIntervalSince1970: 1_700_000_000) { s.last = at }
        s.ending = last.said
        return s
    }
    /// A whole path, as Claude Code writes it. One that goes up again could lead somewhere else than it says.
    static func isFolder(_ p: String) -> Bool {
        p.hasPrefix("/") && p.utf8.count < Int(PATH_MAX) && !p.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } && !p.split(separator: "/").contains { $0 == ".." || $0 == "." }
    }

    /// Whole lines from `from` on; returns where the first unread one begins, nil when `body` had enough.
    private static func lines(_ d: Data, _ from: Int, _ body: (Data) -> Bool) -> Int? {
        var at = from
        return d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int? in
            guard let base = raw.baseAddress else { return 0 }
            while at < raw.count, let nl = memchr(base + at, 0x0A, raw.count - at) {
                let e = base.distance(to: UnsafeRawPointer(nl))
                if e > at, !body(d[(d.startIndex + at)..<(d.startIndex + e)]) { return nil }
                at = e + 1
            }
            return at
        }
    }
    private static func backwards(_ d: Data, whole: Bool, _ body: (Data) -> Bool) {
        var end = d.endIndex
        while end > d.startIndex {
            let nl = d[d.startIndex..<end].lastIndex(of: 0x0A)
            let from = nl.map { $0 + 1 } ?? d.startIndex
            if from < end, nl != nil || whole { if !body(d[from..<end]) { return } }
            guard let nl else { return }
            end = nl
        }
    }
    static func has(_ l: Data, _ s: StaticString) -> Bool {
        l.withUnsafeBytes { b in b.count >= s.utf8CodeUnitCount && memmem(b.baseAddress!, b.count, s.utf8Start, s.utf8CodeUnitCount) != nil }
    }
    /// The first text under `key`, read from bytes that may be cut off anywhere.
    static func value(_ key: String, _ l: Data) -> String? {
        guard let a = l.range(of: Data("\"\(key)\":\"".utf8)) else { return nil }
        var i = a.upperBound
        while i < l.endIndex, l[i] != 0x22 { i += l[i] == 0x5C ? 2 : 1 }
        guard i < l.endIndex, let s = try? JSONSerialization.jsonObject(with: Data("[\"".utf8) + l[a.upperBound..<i] + Data("\"]".utf8)) as? [String] else { return nil }
        return s.first
    }
    static func json(_ l: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: l)) as? [String: Any] }

    /// What a user's line says a person typed. nil: nobody typed it (a tool's result, a notice, something Claude Code added).
    static func typed(_ o: [String: Any]) -> (text: String, picture: Bool)? {
        guard o["type"] as? String == "user", o["isMeta"] as? Bool != true, o["isSidechain"] as? Bool != true, o["isCompactSummary"] as? Bool != true,
              o["isVisibleInTranscriptOnly"] as? Bool != true, o["toolUseResult"] == nil else { return nil }
        if let kind = (o["origin"] as? [String: Any])?["kind"] as? String, kind != "human" { return nil }
        let c = (o["message"] as? [String: Any])?["content"]
        if let s = c as? String { return (s, false) }
        guard let parts = c as? [[String: Any]], !parts.contains(where: { $0["type"] as? String == "tool_result" }) else { return nil }
        return (parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: " "), parts.contains { ["image", "document"].contains($0["type"] as? String ?? "") })
    }
    /// Only commands of Claude Code itself, or what they printed: nothing was said to Claude.
    static func isCommand(_ t: String) -> Bool {
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s.hasPrefix("[Request interrupted") || s.hasPrefix("Caveat:") { return true }
        guard s.hasPrefix("<") else { return false }
        return SessionNames.plain(s).isEmpty
    }

    private struct First {
        var cwd: String?, entry: String?, started: Date?, title: String?, words: String?, prompt: String?, typed = false
        /// Words that say little, whether there was a picture, and what Claude said first.
        var weak: String?, picture = false, answer: String?
        /// The first message that says something was found.
        var isDone: Bool { words != nil && cwd != nil }

        /// true: enough.
        mutating func take(_ l: Data) -> Bool {
            let user = has(l, "\"type\":\"user\"")
            if typed, words == nil, answer == nil, !user, has(l, "\"type\":\"assistant\""), let parts = (json(l)?["message"] as? [String: Any])?["content"] as? [[String: Any]],
               let t = parts.first(where: { $0["type"] as? String == "text" })?["text"] as? String {
                let say = SessionNames.tidy(t)
                if SessionNames.isTelling(t, say) { answer = say }
            }
            guard user || cwd == nil && has(l, "\"cwd\"") || has(l, "\"type\":\"summary\"") else { return false }
            guard let o = json(l) else { return false }
            if cwd == nil, let c = o["cwd"] as? String, !c.isEmpty { cwd = c; entry = o["entrypoint"] as? String; started = TranscriptReader.date(o["timestamp"]) }
            // older versions wrote what a session was about into another one
            if o["type"] as? String == "summary", title == nil { title = o["summary"] as? String }
            guard user, let t = EarlierReader.typed(o) else { return false }
            note(t.text, picture: t.picture)
            return isDone
        }
        private mutating func note(_ text: String, picture p: Bool) {
            guard p || !isCommand(text) else { return }
            typed = true
            if p { picture = true }
            let tidy = SessionNames.tidy(text), tells = SessionNames.isTelling(text, tidy), plain = TranscriptReader.clip(SessionNames.plain(text))
            if !plain.isEmpty, prompt == nil || tells { prompt = plain }
            if tells { words = tidy; return }
            // "hi" is still a name when nothing better comes; dots and a single letter aren't
            let bare = tidy.isEmpty ? plain : tidy
            if weak == nil, bare.unicodeScalars.filter({ CharacterSet.alphanumerics.contains($0) }).count > 1 { weak = bare.prefix(1).uppercased() + String(bare.dropFirst().prefix(SessionNames.most)) }
        }
        /// The beginning of a line that is too long to read: the words stand before the picture.
        mutating func half(_ l: Data) {
            // (a tool's result can be as long, and nobody typed it)
            guard !has(l, "\"tool_use_id\""), !has(l, "\"isSidechain\":true"), !has(l, "\"isMeta\":true") else { return }
            guard has(l, "\"type\":\"user\"") || has(l, "\"role\":\"user\""), has(l, "\"type\":\"image\"") || has(l, "\"type\":\"document\"") || has(l, "\"base64\"") else { return }
            if cwd == nil { cwd = EarlierReader.value("cwd", l) }
            typed = true
            if let t = EarlierReader.value("text", l), !isCommand(t) { note(t, picture: true) }
        }
    }
    private struct Last {
        var title: String?, custom: String?, at: Date?, said: String?
        mutating func take(_ l: Data) -> Bool {
            // a name somebody gave it in Claude Code goes before Claude's own, whichever was written last
            if custom == nil, has(l, "\"type\":\"custom-title\"") { custom = json(l)?["customTitle"] as? String }
            else if title == nil, has(l, "\"type\":\"ai-title\"") { title = json(l)?["aiTitle"] as? String }
            else if at == nil || said == nil, has(l, "\"type\":\"assistant\"") || at == nil && has(l, "\"type\":\"user\""), let o = json(l) {
                if at == nil, let t = TranscriptReader.date(o["timestamp"]) { at = t }
                if said == nil, o["type"] as? String == "assistant", o["isSidechain"] as? Bool != true, let parts = (o["message"] as? [String: Any])?["content"] as? [[String: Any]],
                   let t = parts.last(where: { $0["type"] as? String == "text" })?["text"] as? String {
                    let line = TranscriptReader.clip(SessionNames.plain(String(t.prefix(1200))), 140)
                    if !line.isEmpty { said = line }
                }
            }
            return custom != nil && at != nil && said != nil
        }
    }
}

// MARK: - All of them

@MainActor final class EarlierIndex {
    static let shared = EarlierIndex()
    /// Posted on the main thread: more was read, or something changed.
    static let didChange = Notification.Name("MochiEarlierSessionsChanged")

    /// The ones somebody typed something in, the last used first.
    private(set) var sessions: [EarlierSession] = []
    /// Opened and closed without a word.
    private(set) var empties = 0
    /// Accounts whose folder is there and can't be read.
    private(set) var unreadable: Set<String> = []
    /// Another number whenever the list is another one.
    private(set) var turn = 0
    /// Everything was read at least once.
    private(set) var isReady = false
    private(set) var isReading = false
    /// The last whole reading: files, bytes read, seconds. For measuring.
    private(set) var cost = (files: 0, read: 0, seconds: 0.0)

    private var accounts: [Account] = []
    private var watches: [String: FSWatch] = [:]
    private var dirty = Set<String>(), wants = false
    private var flush: DispatchWorkItem?
    private var waiting: [@MainActor () -> Void] = []
    private let queue = DispatchQueue(label: "mochi.earlier", qos: .userInitiated)
    private let store: Store

    /// What was read, by path. Only touched on `queue`.
    fileprivate final class Store: @unchecked Sendable {
        struct Entry: Codable { var size: UInt64; var at: Double; var session: EarlierSession? }
        struct File: Codable { var version: Int; var entries: [String: Entry] }
        /// Another one when what is read or how it is tidied changes.
        static let version = 3
        let url: URL?
        var entries: [String: Entry] = [:], loaded = false, changed = false
        private var saved = -1e9
        init(_ url: URL?) { self.url = url }
        func load() {
            guard !loaded else { return }
            loaded = true
            guard let url, let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: d), f.version == Self.version else { return }
            entries = f.entries
        }
        /// While sessions work, something changes every few seconds. What is lost by waiting is only read once more.
        func save(now: Bool) {
            guard changed, let url, now || CACurrentMediaTime() - saved > 300 else { return }
            guard let d = try? JSONEncoder().encode(File(version: Self.version, entries: entries)) else { return }
            // names of what somebody worked on: nobody else's to read, not for a moment
            let new = url.path + ".new"
            unlink(new)
            guard FileManager.default.createFile(atPath: new, contents: d, attributes: [.posixPermissions: 0o600]), Darwin.rename(new, url.path) == 0 else { unlink(new); return }
            changed = false; saved = CACurrentMediaTime()
        }
    }

    init(file: URL? = Paths.support.appendingPathComponent("earlier.json")) { store = Store(file) }

    // MARK: Asking

    /// Reads what is new since the last time. `then`: when all of it is there. Folders of accounts are watched from now on.
    func look(_ list: [Account], then: (@MainActor () -> Void)? = nil) {
        let ids = list.map(\.id)
        let same = ids == accounts.map(\.id)
        accounts = list
        if let then { waiting.append(then) }
        guard !isReading else { if !same { wants = true }; return }
        if isReady, same, dirty.isEmpty { answer(); return }
        let only = isReady && same && !dirty.contains("*") ? dirty : nil
        dirty = []
        start(only)
    }
    /// What file events have said is read now, if there is any: a page or a list that shows them opens.
    func freshen() { if isReady, !dirty.isEmpty { look(accounts) } }

    /// The sessions as they are known now, or all of them at once for a check.
    func session(_ id: String) -> EarlierSession? { sessions.first { $0.id == id } }

    private func answer() { let w = waiting; waiting = []; w.forEach { $0() } }

    private func start(_ only: Set<String>?) {
        isReading = true
        flush?.cancel(); flush = nil
        let list = accounts, store = store, new = list.contains { watches[$0.id] == nil }
        // the folders are followed before they are read: what is written meanwhile is heard of, and read after it
        watch()
        let read = { [weak self] in
            let t0 = CACurrentMediaTime()
            store.load()
            let r = Self.scan(list, store, only: only) { some in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(some, whole: false) } }
            }
            store.save(now: only == nil)
            let took = CACurrentMediaTime() - t0
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                self.isReading = false
                self.isReady = true
                self.cost = (r.files, r.read, took)
                self.unreadable = r.unreadable
                self.show(r.sessions, whole: true, empties: r.empties)
                self.answer()
                if self.wants { self.wants = false; self.dirty.insert("*"); self.look(self.accounts) } else if !self.dirty.isEmpty { self.later() }
            } }
        }
        // (a new one begins to follow in the next turn of the main thread)
        if new { DispatchQueue.main.async { [queue] in queue.async(execute: read) } } else { queue.async(execute: read) }
    }
    private func show(_ s: [EarlierSession], whole: Bool, empties n: Int? = nil) {
        guard whole || !isReady else { return }
        let same = s == sessions && (n ?? empties) == empties
        sessions = s
        if !same { turn += 1 }
        if let n { empties = n }
        if !same || whole && !told { told = whole; NotificationCenter.default.post(name: Self.didChange, object: self) }
    }
    private var told = false

    // MARK: Following

    private func watch() {
        let ids = Set(accounts.map(\.id))
        for (id, w) in watches where !ids.contains(id) { w.stop(); watches[id] = nil }
        for a in accounts where watches[a.id] == nil {
            watches[a.id] = FSWatch(directory: a.dir.appendingPathComponent("projects"), latency: 3) { [weak self] changed in
                MainActor.assumeIsolated { self?.moved(changed) }
            }
        }
    }
    private func moved(_ changed: Set<String>?) {
        if let changed {
            // <project>/<session>.jsonl, not what lies in a session's own folder
            let mine = changed.filter { $0.hasSuffix(".jsonl") && !$0.contains("/subagents/") }
            guard !mine.isEmpty else { return }
            dirty.formUnion(mine)
        } else { dirty.insert("*") }
        later()
    }
    private func later() {
        guard flush == nil else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated {
            guard let self else { return }
            self.flush = nil
            guard MainWindowController.existing?.isOpen == true || self.dirty.count > 400 else { return }
            self.freshen()
        } }
        flush = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: w)
    }

    // MARK: Reading them

    private nonisolated static func scan(_ list: [Account], _ store: Store, only: Set<String>?, some: @escaping @Sendable ([EarlierSession]) -> Void)
        -> (sessions: [EarlierSession], empties: Int, unreadable: Set<String>, files: Int, read: Int) {
        let fm = FileManager.default
        struct Found { var path: String; var account: String; var size: UInt64; var at: Double }
        var found: [Found] = [], unreadable = Set<String>(), dead: [String] = []
        func look(_ path: String, _ account: String) {
            var st = stat()
            guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { dead.append(path); return }
            found.append(Found(path: path, account: account, size: UInt64(st.st_size), at: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9))
        }
        if let only {
            // the events name it by its real path, which an account's folder may not be written as; "/private" comes and goes
            func bare(_ s: String) -> String { s.hasPrefix("/private/") ? String(s.dropFirst(8)) : s }
            let roots = list.flatMap { a in Set([bare(a.dir.path), bare(a.dir.resolvingSymlinksInPath().path)]).map { (a, $0) } }
            for full in only {
                let p = bare(full)
                guard let (a, root) = roots.first(where: { p.hasPrefix($0.1 + "/") }) else { continue }
                let path = a.dir.path + p.dropFirst(root.count)
                guard EarlierReader.isId(((path as NSString).lastPathComponent as NSString).deletingPathExtension) else { continue }
                guard (path as NSString).deletingLastPathComponent.count > a.dir.path.count + 10, path.components(separatedBy: "/").count == a.dir.path.components(separatedBy: "/").count + 3 else { continue }
                look(path, a.id)
            }
            for p in dead { if store.entries.removeValue(forKey: p) != nil { store.changed = true } }
        } else {
            for a in list {
                let root = a.dir.path + "/projects"
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: root, isDirectory: &isDir) else {
                    // an account's folder that is there but closed to us looks the same as one without sessions, unless asked
                    if access(a.dir.path, F_OK) == 0, access(a.dir.path, R_OK | X_OK) != 0 { unreadable.insert(a.id) }
                    continue
                }
                guard let dirs = try? fm.contentsOfDirectory(atPath: root) else { unreadable.insert(a.id); continue }
                for d in dirs {
                    // a link into Documents would make macOS ask before anybody chose anything
                    if let to = try? fm.destinationOfSymbolicLink(atPath: root + "/" + d) {
                        let real = URL(fileURLWithPath: to.hasPrefix("/") ? to : root + "/" + to).standardized.path
                        if EarlierFolders.mayLook(a.dir.path), !EarlierFolders.mayLook(real) { continue }
                    }
                    guard let names = try? fm.contentsOfDirectory(atPath: root + "/" + d) else { continue }
                    for n in names where n.hasSuffix(".jsonl") && EarlierReader.isId(n.dropLast(6)) { look(root + "/" + d + "/" + n, a.id) }
                }
            }
            let there = Set(found.map(\.path))
            for k in store.entries.keys where !there.contains(k) && !unreadable.contains(where: { k.hasPrefix($0 + "/") }) { store.entries[k] = nil; store.changed = true }
        }
        let new = found.filter { f in store.entries[f.path].map { $0.size != f.size || $0.at != f.at } ?? true }.sorted { $0.at > $1.at }
        // A few at a time: it is the disk and the parsing that take, and nobody should notice either.
        var done = 0, told = CACurrentMediaTime(), pause = 0.12
        let step = 32
        while done < new.count {
            let part = Array(new[done..<min(new.count, done + step)]), got = OSAllocatedUnfairLock(initialState: [(Int, EarlierSession?)]())
            DispatchQueue.concurrentPerform(iterations: min(3, part.count)) { w in
                for i in stride(from: w, to: part.count, by: 3) {
                    // one that can't be read now is tried again the next time
                    do {
                        let s = try autoreleasepool { try EarlierReader.read(part[i].path, account: part[i].account) }
                        got.withLock { $0.append((i, s)) }
                    } catch {}
                }
            }
            for (i, s) in got.withLock({ $0 }) { store.entries[part[i].path] = .init(size: part[i].size, at: part[i].at, session: s) }
            store.changed = true
            done += part.count
            // soon the first time, then less and less often: putting thousands in order costs more than reading some
            if done < new.count, CACurrentMediaTime() - told > pause { some(result(store).0); told = CACurrentMediaTime(); pause *= 1.7 }
        }
        let r = result(store)
        return (r.0, r.1, unreadable, found.count, new.reduce(0) { $0 + min(Int($1.size), EarlierReader.head + EarlierReader.tail) })
    }
    private nonisolated static func result(_ store: Store) -> ([EarlierSession], Int) {
        var out: [EarlierSession] = [], empty = 0, at: [String: Int] = [:]
        out.reserveCapacity(store.entries.count)
        for e in store.entries.values {
            guard let s = e.session, !UsageLook.isLook(cwd: s.cwd) else { continue }
            guard s.typed else { empty += 1; continue }
            // the same session in two folders (an account's folder that was copied): the one that went on
            if let i = at[s.id] { if out[i].last < s.last { out[i] = s }; continue }
            at[s.id] = out.count
            out.append(s)
        }
        return (out.sorted { $0.last != $1.last ? $0.last > $1.last : $0.id < $1.id }, empty)
    }

    #if DEBUG
    /// What was read is on disk now.
    func keepNow() { queue.sync { store.save(now: true) } }
    #endif

    /// Memory pressure: what is on disk is read again when it is needed. The list itself is small and stays.
    func purge() { let store = store; queue.async { store.save(now: true); if !store.changed, store.url != nil { store.entries = [:]; store.loaded = false } } }
}
