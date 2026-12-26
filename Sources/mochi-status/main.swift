import Darwin

// mochi-status: the status line of a Claude session this app started (StatusLine.swift in the app).
//
//   mochi-status <folder>          run by Claude Code, with its status line input on stdin
//
// Claude Code tells its status line how much of the plan is used (`rate_limits`,
// https://code.claude.com/docs/en/statusline). This notes those numbers in <folder> and then BECOMES the person's own
// status line command: same process, same input, same surroundings, so its output, its exit, its timing and being
// cancelled are its own. Without one nothing shows (`nothing`).
//
// It runs often. So: no Foundation, no process of its own, nothing written unless the numbers are new, nothing said on
// stderr. Of the input it keeps two percentages, their reset times, how long Claude has worked, and beside them the
// account's folder and Claude's process id; the session is a hash in the file's name. Paths, prompts, costs and names are
// not kept.

typealias Bytes = [UInt8]

// MARK: - JSON, only as much as needed

/// Finds values in a JSON text without building it up. A text with a mistake anywhere has no values, as for Claude Code.
struct Json {
    let b: Bytes
    private var i = 0

    init(_ bytes: Bytes) {
        // A byte order mark
        b = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? Bytes(bytes.dropFirst(3)) : bytes
    }

    /// Where the value under these keys stands, from the outside in.
    func find(_ path: [String]) -> Range<Int>? {
        var p = self
        p.space()
        let from = p.i
        guard p.value(0) else { return nil }
        var at = from..<p.i
        p.space()
        guard p.i == b.count else { return nil }
        for key in path {
            guard let next = member(Bytes(key.utf8), in: at) else { return nil }
            at = next
        }
        return at
    }

    func string(_ path: [String]) -> Bytes? { find(path).flatMap(text) }

    /// A number as it is written.
    func number(_ path: [String]) -> Bytes? {
        guard let r = find(path), let c = b[r].first, c == UInt8(ascii: "-") || (0x30...0x39).contains(c) else { return nil }
        return Bytes(b[r])
    }

    private func member(_ key: Bytes, in r: Range<Int>) -> Range<Int>? {
        var p = self, found: Range<Int>?
        p.i = r.lowerBound
        guard p.take("{") else { return nil }
        p.space()
        if p.take("}") { return nil }
        while true {
            p.space()
            let k = p.i
            guard p.quoted() else { return nil }
            let name = k..<p.i
            p.space()
            guard p.take(":") else { return nil }
            p.space()
            let v = p.i
            guard p.value(0) else { return nil }
            // The last one counts, as in JavaScript.
            if text(name) == key { found = v..<p.i }
            p.space()
            if p.take(",") { continue }
            return found
        }
    }

    /// A string's own bytes.
    private func text(_ r: Range<Int>) -> Bytes? {
        guard r.count >= 2, b[r.lowerBound] == UInt8(ascii: "\"") else { return nil }
        var out = Bytes(), j = r.lowerBound + 1
        let end = r.upperBound - 1
        out.reserveCapacity(end - j)
        func hex(_ at: Int) -> UInt32? {
            guard at + 4 <= end else { return nil }
            return b[at..<at + 4].reduce(UInt32?(0)) { sum, c in
                guard let sum, let d = Self.digit(c) else { return nil }
                return sum << 4 | d
            }
        }
        while j < end {
            let c = b[j]
            guard c == UInt8(ascii: "\\") else { out.append(c); j += 1; continue }
            guard j + 1 < end else { return nil }
            switch b[j + 1] {
            case UInt8(ascii: "n"): out.append(0x0A)
            case UInt8(ascii: "t"): out.append(0x09)
            case UInt8(ascii: "r"): out.append(0x0D)
            case UInt8(ascii: "b"): out.append(0x08)
            case UInt8(ascii: "f"): out.append(0x0C)
            case UInt8(ascii: "u"):
                guard var u = hex(j + 2) else { return nil }
                j += 4
                if (0xD800..<0xDC00).contains(u), j + 3 < end, b[j + 2] == UInt8(ascii: "\\"), b[j + 3] == UInt8(ascii: "u"),
                   let low = hex(j + 4), (0xDC00..<0xE000).contains(low) {
                    u = 0x10000 + (u - 0xD800) << 10 + (low - 0xDC00)
                    j += 6
                }
                out += Bytes(String(Unicode.Scalar(u) ?? "\u{FFFD}").utf8)
            case let other: out.append(other)
            }
            j += 2
        }
        return out
    }

    private static func digit(_ c: UInt8) -> UInt32? {
        switch c {
        case 0x30...0x39: return UInt32(c - 0x30)
        case 0x41...0x46: return UInt32(c - 0x41 + 10)
        case 0x61...0x66: return UInt32(c - 0x61 + 10)
        default: return nil
        }
    }

    // Reading on. Each says whether what stands there is right.

    private mutating func space() { while i < b.count, b[i] == 0x20 || b[i] == 0x0A || b[i] == 0x0D || b[i] == 0x09 { i += 1 } }
    private mutating func take(_ c: Unicode.Scalar) -> Bool {
        guard i < b.count, b[i] == UInt8(ascii: c) else { return false }
        i += 1
        return true
    }
    private mutating func word(_ w: String) -> Bool {
        guard b[i...].starts(with: w.utf8) else { return false }
        i += w.utf8.count
        return true
    }

    private mutating func quoted() -> Bool {
        guard take("\"") else { return false }
        while i < b.count {
            switch b[i] {
            case UInt8(ascii: "\""): i += 1; return true
            case UInt8(ascii: "\\"):
                guard i + 1 < b.count else { return false }
                switch b[i + 1] {
                case UInt8(ascii: "u"):
                    guard i + 6 <= b.count, b[(i + 2)..<(i + 6)].allSatisfy({ Self.digit($0) != nil }) else { return false }
                    i += 6
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"), UInt8(ascii: "b"), UInt8(ascii: "f"), UInt8(ascii: "n"), UInt8(ascii: "r"), UInt8(ascii: "t"): i += 2
                default: return false
                }
            case 0..<0x20: return false
            default: i += 1
            }
        }
        return false
    }

    private mutating func digits() -> Bool {
        let from = i
        while i < b.count, (0x30...0x39).contains(b[i]) { i += 1 }
        return i > from
    }

    private mutating func value(_ depth: Int) -> Bool {
        guard depth < 128, i < b.count else { return false }
        switch b[i] {
        case UInt8(ascii: "\""): return quoted()
        case UInt8(ascii: "t"): return word("true")
        case UInt8(ascii: "f"): return word("false")
        case UInt8(ascii: "n"): return word("null")
        case UInt8(ascii: "{"):
            i += 1
            space()
            if take("}") { return true }
            while true {
                space()
                guard quoted() else { return false }
                space()
                guard take(":") else { return false }
                space()
                guard value(depth + 1) else { return false }
                space()
                if take(",") { continue }
                return take("}")
            }
        case UInt8(ascii: "["):
            i += 1
            space()
            if take("]") { return true }
            while true {
                space()
                guard value(depth + 1) else { return false }
                space()
                if take(",") { continue }
                return take("]")
            }
        default:
            _ = take("-")
            let zero = i < b.count && b[i] == 0x30, from = i
            guard digits(), !zero || i == from + 1 else { return false }
            if take(".") { guard digits() else { return false } }
            if take("e") || take("E") {
                if !take("+") { _ = take("-") }
                guard digits() else { return false }
            }
            return true
        }
    }
}

// MARK: - Files

func readAll(_ fd: Int32, most: Int = 32 << 20) -> Bytes {
    var out = Bytes()
    var buffer = Bytes(repeating: 0, count: 64 << 10)
    while out.count < most {
        let n = read(fd, &buffer, buffer.count)
        if n < 0, errno == EINTR { continue }
        guard n > 0 else { break }
        out.append(contentsOf: buffer[0..<n])
    }
    return out
}

/// A file's bytes. Only an ordinary file: a pipe or a device in a settings file's place would hold everything up.
func contents(_ path: String) -> Bytes? {
    let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
    return readAll(fd, most: 4 << 20)
}

func names(in folder: String) -> [String] {
    guard let d = opendir(folder) else { return [] }
    defer { closedir(d) }
    var out = [String]()
    while let e = readdir(d) {
        let n = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
        if n.hasSuffix(".json"), !n.hasPrefix(".") { out.append(n) }
    }
    return out
}

/// The Claude Code that runs this, past the shell it may have used for it. 0 when that can't be told.
func claudePid() -> pid_t {
    var pid = getppid()
    for _ in 0..<4 {
        var info = proc_bsdshortinfo()
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdshortinfo>.size)) > 0 else { return 0 }
        let name = withUnsafeBytes(of: info.pbsi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard ["sh", "bash", "zsh", "dash"].contains(name) else { return pid }
        pid = pid_t(info.pbsi_ppid)
    }
    return 0
}

func env(_ name: String) -> String? { getenv(name).map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 } }

// MARK: - The numbers

/// Notes what this input says about the plan: one small file per session, so sessions never wait for each other, and the
/// app takes the newest one of an account.
///
/// Claude Code repeats its last numbers whenever the line is drawn, also hours later. So a file says when they were NEW:
/// it is written only when Claude has worked since, a number changed, or another Claude process brings them (it asks for
/// them when it starts).
func note(_ input: Json, account: String, in folder: String) {
    struct Window { let used: Bytes, resets: Bytes }
    func window(_ name: String) -> Window? {
        guard let used = input.number(["rate_limits", name, "used_percentage"]), let resets = input.number(["rate_limits", name, "resets_at"]) else { return nil }
        return Window(used: used, resets: resets)
    }
    let five = window("five_hour"), week = window("seven_day")
    guard five != nil || week != nil, let session = input.string(["session_id"]), !session.isEmpty else { return }
    let worked = input.number(["cost", "total_api_duration_ms"]) ?? [], claude = Bytes("\(claudePid())".utf8)
    /// A window that is gone from the input has only reset: that is no news.
    func same(_ old: Json) -> Bool {
        func same(_ w: Window?, _ key: String) -> Bool { w.map { old.number([key, "used"]) == $0.used && old.number([key, "resets"]) == $0.resets } ?? true }
        return same(five, "five") && same(week, "week")
    }

    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for c in Bytes(account.utf8) + [0x0A] + session { hash = (hash ^ UInt64(c)) &* 0x100_0000_01b3 }
    let hex = String(hash, radix: 16), name = String(repeating: "0", count: 16 - hex.utf8.count) + hex
    let path = folder + "/" + name + ".json"

    if let old = contents(path).map({ Json($0) }) {
        if old.number(["claude"]) == claude, (old.number(["worked"]) ?? []) == worked, same(old) { return }
    } else if worked == Bytes("0".utf8) {
        // A session without an answer yet: just started, or after /clear in the same Claude. That one has only brought
        // its numbers along from the session before.
        for other in names(in: folder) {
            if let old = contents(folder + "/" + other).map({ Json($0) }), old.number(["claude"]) == claude, old.string(["account"]) == Bytes(account.utf8), same(old) { return }
        }
    }

    var out = Bytes("{\"v\":1,\"account\":\"".utf8)
    for c in account.utf8 {
        switch c {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"): out += [UInt8(ascii: "\\"), c]
        case 0..<0x20: return
        default: out.append(c)
        }
    }
    out += Bytes("\",\"at\":\(time(nil)),\"claude\":".utf8) + claude
    if !worked.isEmpty { out += Bytes(",\"worked\":".utf8) + worked }
    for (key, w) in [("five", five), ("week", week)] {
        if let w { out += Bytes(",\"\(key)\":{\"used\":".utf8) + w.used + Bytes(",\"resets\":".utf8) + w.resets + [UInt8(ascii: "}")] }
    }
    out += Bytes("}\n".utf8)

    let draft = folder + "/." + name + ".\(getpid())"
    let fd = open(draft, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return }
    let whole = write(fd, out, out.count) == out.count
    close(fd)
    if !whole || rename(draft, path) != 0 { unlink(draft) }
}

// MARK: - The person's own status line

/// Their `statusLine` command as Claude Code would have chosen it: this project's local settings, its shared ones, their
/// own (https://code.claude.com/docs/en/settings#settings-precedence). A managed one stands above the command line, so
/// then this helper isn't run at all.
func ownCommand(project: String, account: String) -> String? {
    var files = [String]()
    let root = localRoot(project)
    if root != project { files.append(root + "/.claude/settings.local.json") }
    files += [project + "/.claude/settings.local.json", project + "/.claude/settings.json", account + "/settings.json"]
    for f in files {
        guard let j = contents(f).map({ Json($0) }), let c = j.string(["statusLine", "command"]), !c.isEmpty, !c.contains(0) else { continue }
        return String(decoding: c, as: UTF8.self)
    }
    return nil
}

/// Where a project's settings.local.json is kept: at the root of its repository, of the main one for a worktree. In the
/// project itself outside a repository, or where the root is the home folder or somebody else's.
func localRoot(_ project: String) -> String {
    var dir = project, st = stat()
    for _ in 0..<64 {
        guard dir.hasPrefix("/"), dir != "/" else { return project }
        if lstat(dir + "/.git", &st) == 0 {
            var root = dir
            if st.st_mode & S_IFMT == S_IFREG, let link = contents(dir + "/.git") {
                // "gitdir: /main/.git/worktrees/name"
                var line = String(decoding: link.prefix { $0 != 0x0A && $0 != 0x0D }, as: UTF8.self)
                if line.hasPrefix("gitdir: ") {
                    line.removeFirst(8)
                    if !line.hasPrefix("/") { line = dir + "/" + line }
                    let parts = line.split(separator: "/", omittingEmptySubsequences: false)
                    if let i = parts.lastIndex(of: "worktrees"), i > 1, parts[i - 1] == ".git" { root = parts[0..<(i - 1)].joined(separator: "/") }
                }
            }
            for p in [root, root + "/.git", root + "/.claude"] where lstat(p, &st) == 0 && st.st_uid != getuid() { return project }
            return root == env("HOME") ? project : root
        }
        dir = String(dir[..<(dir.lastIndex(of: "/") ?? dir.startIndex)])
    }
    return project
}

/// Gives the input to whoever runs next in this process. nil when that isn't possible.
func hand(_ input: Bytes) -> Int32? {
    func fill(_ fd: Int32) -> Bool {
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var sent = 0
        while sent < input.count {
            let n = input.withUnsafeBytes { write(fd, $0.baseAddress! + sent, input.count - sent) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return false }
            sent += n
        }
        return true
    }
    // The input is a few thousand bytes: a pipe holds that by itself, without anybody writing from the other side.
    var ends: [Int32] = [0, 0]
    guard pipe(&ends) == 0 else { return nil }
    if fill(ends[1]) { close(ends[1]); return ends[0] }
    close(ends[0]); close(ends[1])
    // More than a pipe holds: a socket pair made wide enough.
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { return nil }
    var room = Int32(min(input.count * 2, 7 << 20))
    setsockopt(ends[1], SOL_SOCKET, SO_SNDBUF, &room, socklen_t(MemoryLayout<Int32>.size))
    setsockopt(ends[0], SOL_SOCKET, SO_RCVBUF, &room, socklen_t(MemoryLayout<Int32>.size))
    guard fill(ends[1]) else { close(ends[0]); close(ends[1]); return nil }
    close(ends[1])
    return ends[0]
}

// MARK: - Go

/// They have no status line, and shall not see one. Claude Code (seen in 2.1.358) keeps an empty row for a status line that
/// prints nothing or fails, and none for one that only resets the colour.
func nothing() -> Never {
    let reset = Bytes("\u{1B}[0m".utf8)
    _ = write(1, reset, reset.count)
    exit(0)
}

// Their command is this helper (settings copied from a session's): don't go round in circles.
guard env("MOCHI_STATUS") == nil else { nothing() }

let raw = readAll(0)
let input = Json(raw)
// The session's own configuration folder says which account it is.
let account = env("CLAUDE_CONFIG_DIR") ?? (env("HOME") ?? "") + "/.claude"

if CommandLine.arguments.count > 1 { note(input, account: account, in: CommandLine.arguments[1]) }

let project = (input.string(["workspace", "project_dir"]) ?? input.string(["cwd"])).map { String(decoding: $0, as: UTF8.self) }
    ?? getcwd(nil, 0).map { String(cString: $0) } ?? "/"
guard let command = ownCommand(project: project, account: account), let stdin = hand(raw) else { nothing() }

dup2(stdin, 0)
if stdin != 0 { close(stdin) }
setenv("MOCHI_STATUS", "1", 1)
var argv: [UnsafeMutablePointer<CChar>?] = [strdup("sh"), strdup("-c"), strdup(command), nil]
execv("/bin/sh", &argv)
exit(127)
