import AppKit

// Shared git plumbing for the Files (R3) and Diff (R4) side panel pages.
//
// Every call runs /usr/bin/git off the main thread with `--no-optional-locks -C <root>` and
// GIT_OPTIONAL_LOCKS=0, so Mochi never takes index.lock or refreshes the index behind the user's back,
// plus a timeout so a wedged repo (network filesystem, huge untracked folder) can't pile up processes.
// Output is NUL-separated (-z) and parsed byte-wise, so spaces, quotes, newlines and unicode in paths
// come through untouched.

enum Git {
    struct Output {
        var status: Int32
        var out: Data
        var err: Data
        var timedOut: Bool
        var ok: Bool { status == 0 && !timedOut }
        var text: String { String(decoding: out, as: UTF8.self) }
    }

    /// Background queue for git work (concurrent: the two pages may run at the same time).
    static let queue = DispatchQueue(label: "mochi.git", qos: .utility, attributes: .concurrent)

    private static let found = Locked<String?>(nil)

    /// The git to run, or nil when this Mac has none. /usr/bin/git is only a shim until the Command Line
    /// Tools (or Xcode) are installed, and running the shim pops Apple's installer, so it is used only when
    /// the real binary behind it exists. A few stats; once found it's remembered, a miss is re-checked so
    /// installing the tools is picked up without a restart. MOCHI_FILES_NOGIT=1 pretends there is none.
    static var executable: String? {
        if let e = found.get() { return e }
        let env = ProcessInfo.processInfo.environment
        if env["MOCHI_FILES_NOGIT"] == "1" { return nil }
        let fm = FileManager.default
        var devDirs = ["/Library/Developer/CommandLineTools", "/Applications/Xcode.app/Contents/Developer"]
        if let link = try? fm.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link") { devDirs.insert(link, at: 0) }
        if let d = env["DEVELOPER_DIR"] { devDirs.insert(d, at: 0) }
        var pick: String?
        if devDirs.contains(where: { fm.isExecutableFile(atPath: $0 + "/usr/bin/git") }) { pick = "/usr/bin/git" }
        else { pick = ["/opt/homebrew/bin/git", "/usr/local/bin/git"].first { fm.isExecutableFile(atPath: $0) } }
        if let pick { found.set(pick) }
        return pick
    }

    static var isInstalled: Bool { executable != nil }

    /// Opens Apple's "install the Command Line Tools" prompt (the fix button when git is missing).
    static func installCommandLineTools() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["--install"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        if (try? p.run()) == nil, let u = URL(string: "https://developer.apple.com/download/all/?q=command%20line%20tools") {
            NSWorkspace.shared.open(u)
        }
    }

    /// Runs git synchronously. Never call on the main thread. `input` is written to its stdin (a patch for
    /// `git apply`, a pathspec list); otherwise stdin is /dev/null.
    /// `index`: work on this copy of the index instead of the repository's own (`IndexCopy`).
    static func run(_ args: [String], in root: String, timeout: TimeInterval = 10, input: Data? = nil, index: String? = nil) -> Output {
        if let why = RealData.refusal(git: args, in: root) { return Output(status: -1, out: Data(), err: Data(why.utf8), timedOut: false) }
        guard let executable else {
            return Output(status: -1, out: Data(), err: Data("git is not installed".utf8), timedOut: false)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = ["--no-optional-locks", "-C", root, "-c", "core.quotepath=off", "-c", "color.ui=false"] + guarded(args)
        var env = environment(args, index: index)
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["LC_ALL"] = "C"
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: root)
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        let inPipe = input.map { _ in Pipe() }
        p.standardInput = inPipe ?? FileHandle.nullDevice
        do { try p.run() } catch {
            return Output(status: -1, out: Data(), err: Data(error.localizedDescription.utf8), timedOut: false)
        }
        if let inPipe, let input {
            // Fed from another thread so a large patch can't deadlock against a full stdout pipe.
            DispatchQueue.global(qos: .utility).async {
                let h = inPipe.fileHandleForWriting
                // git may exit without reading it all: EPIPE, never a SIGPIPE that would end Mochi.
                _ = fcntl(h.fileDescriptor, F_SETNOSIGPIPE, 1)
                try? h.write(contentsOf: input)
                try? h.close()
            }
        }
        let timedOut = Locked(false)
        let killer = DispatchWorkItem {
            if p.isRunning { timedOut.set(true); p.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)
        // Drain stderr on another thread so a chatty stderr can't block stdout.
        let errData = Locked(Data())
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            errData.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            errDone.signal()
        }
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        errDone.wait()
        p.waitUntilExit()
        killer.cancel()
        return Output(status: p.terminationStatus, out: out, err: errData.get(), timedOut: timedOut.get())
    }

    /// What every git we start is given (ShipGit too).
    ///
    /// - The person's own PATH: a clean filter git can't find is skipped without a word, and then the raw file is staged.
    /// - Names are names: `app/[id]/page.tsx` is that file and not `app/i/page.tsx` as well. Two kinds of command go
    ///   without: `check-ignore`, which refuses to work with it, and those that run the person's hooks, because a hook
    ///   inherits it and a secret scanner that asks for '*.env' would then find nothing. None of those names a file.
    static func environment(_ args: [String], index: String? = nil) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ProcRunner.userPath
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_PAGER"] = "cat"
        for k in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_LITERAL_PATHSPECS", "GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS", "GIT_ICASE_PATHSPECS"] { env.removeValue(forKey: k) }
        if takesNames(args) { env["GIT_LITERAL_PATHSPECS"] = "1" }
        if let index { env["GIT_INDEX_FILE"] = index }
        // Looking never goes to the network: a missing version would be fetched with the program or address the project names
        // for it. What the person presses may need one.
        if !["checkout", "apply", "add", "commit", "push", "merge", "merge-tree", "rebase", "cherry-pick", "revert", "clone", "worktree", "reset", "rm", "ls-remote"].contains(command(args).first ?? "") { env["GIT_NO_LAZY_FETCH"] = "1" }
        return env
    }
    static func takesNames(_ args: [String]) -> Bool { !["check-ignore", "commit", "push", "merge", "rebase", "cherry-pick", "revert", "clone", "worktree"].contains(command(args).first ?? "") }
    /// The arguments from the command's name on.
    private static func command(_ args: [String]) -> ArraySlice<String> {
        var a = args[...]
        while let f = a.first, f.hasPrefix("-") { a = a.dropFirst(f == "-c" || f == "-C" ? 2 : 1) }
        return a
    }

    /// The arguments, with what a repository's own settings could have git start taken out (docs/SECURITY-REVIEW.md, H6):
    /// a program that watches files (`core.fsmonitor`, also in the repositories inside it), one that makes a diff or turns a
    /// file into text, one that checks a signature. And a git folder that lies somewhere in a clone isn't taken for a
    /// repository; commands that run the person's hooks go without that one, because a hook inherits it and may work with
    /// bare repositories of its own. Hooks, `core.sshCommand`, signing and merge drivers are left to what the person
    /// presses; filters are what `GitTrust` is for.
    static func guarded(_ args: [String]) -> [String] {
        let cmd = command(args), name = cmd.first ?? ""
        var out = ["-c", "core.fsmonitor=false", "-c", "log.showSignature=false"]
        if takesNames(args) || name == "check-ignore" || name == "worktree" { out += ["-c", "safe.bareRepository=explicit"] }
        out += args[..<cmd.startIndex]
        guard ["diff", "log", "show"].contains(name) else { return out + cmd }
        return out + [name, "--no-ext-diff", "--no-textconv"] + cmd.dropFirst()
    }

    /// Runs `work` on the git queue and delivers its result on the main actor.
    /// `soon`: somebody looks at an empty page until it is there; the rest gives way to whatever else the Mac does.
    #if DEBUG
    /// A disk, a Mac or a server that takes its time: for checks of what a page says meanwhile.
    nonisolated(unsafe) static var slowness: TimeInterval = 0
    #endif
    static func background<T>(soon: Bool = false, _ work: @escaping () -> T, then done: @escaping @MainActor (T) -> Void) {
        queue.async(qos: soon ? .userInitiated : .utility, flags: soon ? .enforceQoS : []) {
            #if DEBUG
            if slowness > 0 { Thread.sleep(forTimeInterval: slowness) }
            #endif
            let value = work()
            DispatchQueue.main.async { MainActor.assumeIsolated { done(value) } }
        }
    }

    // MARK: Repository

    struct Repo: Equatable {
        /// The work tree's top level (realpath as git prints it).
        var root: String
        /// Absolute git dir (".git" inside root, or elsewhere for worktrees and submodules).
        var gitDir: String
    }

    private static let repoCache = Locked([String: Repo?]())

    /// The repo containing `path`, or nil when it isn't in one (or git isn't installed). Cached per path.
    static func repo(containing path: String) -> Repo? {
        // Not cached: it may be allowed any moment.
        if GitTrust.wait(path) != nil { return nil }
        if let hit = repoCache.get()[path] { return hit }
        guard isInstalled else { return nil }   // not cached: installing git later is picked up
        let r = run(["rev-parse", "--show-toplevel", "--absolute-git-dir"], in: path, timeout: 5)
        var repo: Repo?
        if r.ok {
            let lines = r.text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            if lines.count >= 2 { repo = Repo(root: lines[0], gitDir: lines[1]) }
        }
        var c = repoCache.get()
        c[path] = repo
        repoCache.set(c)
        return repo
    }

    /// Forget a cached lookup (e.g. after `git init` in a folder).
    static func forgetRepo(_ path: String) {
        var c = repoCache.get()
        c[path] = nil
        repoCache.set(c)
    }

    // MARK: Status

    enum Kind: Equatable {
        case modified, added, deleted, renamed, untracked, ignored, conflicted

        var letter: String {
            switch self {
            case .modified: return "M"
            case .added: return "A"
            case .deleted: return "D"
            case .renamed: return "R"
            case .untracked: return "?"
            case .ignored: return "!"
            case .conflicted: return "U"
            }
        }

        var color: NSColor {
            switch self {
            case .modified, .renamed: return DT.working
            case .added: return DT.ok
            case .deleted, .conflicted: return DT.del
            case .untracked, .ignored: return DT.muted
            }
        }

        /// The badge's fill: the kind's colour as a quiet wash.
        var wash: NSColor {
            switch self {
            case .modified, .renamed: return DT.workingWash
            case .added: return DT.okWash
            case .deleted, .conflicted: return DT.dangerWash
            case .untracked, .ignored: return DT.wash
            }
        }

        var label: String {
            switch self {
            case .modified: return "Modified"
            case .added: return "Added"
            case .deleted: return "Deleted"
            case .renamed: return "Renamed"
            case .untracked: return "Untracked"
            case .ignored: return "Ignored"
            case .conflicted: return "Conflicted"
            }
        }
    }

    struct Entry: Equatable {
        /// Path relative to the repo root. Directories (untracked/ignored folders) end in "/".
        var path: String
        var origPath: String?
        var kind: Kind
        /// Porcelain XY: index and work-tree states ("." for unchanged).
        var xy: String
        /// A repository of its own inside this one: porcelain's "S" and whether its commit, its files, or files new in
        /// it changed; "N..." for a file.
        var sub = "N..."
        /// Modes and blob ids as porcelain gives them: HEAD, index, work tree and HEAD, index; for a conflict the three
        /// stages, work tree and the three stages.
        var modes: [String] = [], oids: [String] = []
        var isDirectory: Bool { path.hasSuffix("/") }
        var isRepo: Bool { sub.hasPrefix("S") }
        /// New, and git has only its name (`git add -N`, or a rename seen because of it): there is no other copy.
        var isNewUnstaged: Bool { xy.count == 2 && ["A", "R", "C"].contains(xy.last!) && !(xy == "AA") }
    }

    struct Status: Equatable {
        var branch: String?
        var hasHead = true
        var entries: [Entry] = []
        var ok = false

        /// Changed entries (no ignored ones).
        var changes: [Entry] { entries.filter { $0.kind != .ignored } }
    }

    static func kind(xy: String) -> Kind {
        let c = Array(xy)
        let x = c.first ?? ".", y = c.count > 1 ? c[1] : "."
        if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") { return .conflicted }
        if x == "D" || y == "D" { return .deleted }
        if x == "R" || x == "C" { return .renamed }
        if x == "A" { return .added }
        return .modified
    }

    /// `git status --porcelain=v2 -z --branch` (plus ignored folders/files matching a pattern, without
    /// descending into them, when `ignored` is set).
    /// `untrackedAll` lists every untracked file instead of collapsing new folders to "dir/".
    static func status(root: String, ignored: Bool, untrackedAll: Bool = false) -> Status {
        var args = ["status", "--porcelain=v2", "-z", "--branch", untrackedAll ? "--untracked-files=all" : "--untracked-files=normal"]
        if ignored { args.append("--ignored=matching") }
        let r = run(args, in: root, timeout: 15)
        guard r.ok else { return Status() }
        var s = parseStatus(r.out)
        s.ok = true
        return s
    }

    /// Splits -z output into NUL-terminated fields.
    static func fields(_ data: Data) -> [String] {
        var out: [String] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let n = raw.count
            var start = 0
            while start < n {
                let end = memchr(base + start, 0, n - start).map { UnsafeRawPointer($0) - base } ?? n
                out.append(String(decoding: UnsafeRawBufferPointer(start: base + start, count: end - start), as: UTF8.self))
                start = end + 1
            }
        }
        return out
    }

    /// Parses porcelain v2 -z: headers, ordinary (1), rename/copy (2, followed by the original path as
    /// its own field), unmerged (u), untracked (?) and ignored (!).
    static func parseStatus(_ data: Data) -> Status {
        var s = Status()
        let f = fields(data)
        var i = 0
        while i < f.count {
            let rec = f[i]
            i += 1
            guard let type = rec.first else { continue }
            switch type {
            case "#":
                if rec.hasPrefix("# branch.head ") {
                    let h = String(rec.dropFirst("# branch.head ".count))
                    s.branch = h == "(detached)" ? nil : h
                } else if rec.hasPrefix("# branch.oid ") {
                    s.hasHead = !rec.hasSuffix("(initial)")
                }
            case "1":
                let parts = rec.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                guard parts.count == 9 else { continue }
                let xy = String(parts[1])
                s.entries.append(Entry(path: String(parts[8]), origPath: nil, kind: kind(xy: xy), xy: xy, sub: String(parts[2]), modes: parts[3...5].map(String.init), oids: parts[6...7].map(String.init)))
            case "2":
                let parts = rec.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                let orig = i < f.count ? f[i] : nil
                i += 1
                guard parts.count == 10 else { continue }
                let xy = String(parts[1])
                var k = kind(xy: xy)
                if k == .modified { k = .renamed }
                s.entries.append(Entry(path: String(parts[9]), origPath: orig, kind: k, xy: xy, sub: String(parts[2]), modes: parts[3...5].map(String.init), oids: parts[6...7].map(String.init)))
            case "u":
                let parts = rec.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard parts.count == 11 else { continue }
                s.entries.append(Entry(path: String(parts[10]), origPath: nil, kind: .conflicted, xy: String(parts[1]), sub: String(parts[2]), modes: parts[3...6].map(String.init), oids: parts[7...9].map(String.init)))
            case "?":
                s.entries.append(Entry(path: String(rec.dropFirst(2)), origPath: nil, kind: .untracked, xy: "??"))
            case "!":
                s.entries.append(Entry(path: String(rec.dropFirst(2)), origPath: nil, kind: .ignored, xy: "!!"))
            default:
                continue
            }
        }
        return s
    }

    // MARK: Diff

    struct NumStat: Equatable {
        var path: String
        var origPath: String?
        /// nil for binary files.
        var added: Int?
        var removed: Int?
        var binary: Bool { added == nil }
    }

    /// What `git diff HEAD` compares against: HEAD, or the empty tree in a repo with no commits yet.
    static func base(root: String, hasHead: Bool) -> String {
        if hasHead { return "HEAD" }
        let r = run(["hash-object", "-t", "tree", "/dev/null"], in: root, timeout: 5)
        let h = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.ok && !h.isEmpty ? h : "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
    }

    /// `git diff --numstat -z <base>`: working tree (staged and unstaged) against HEAD.
    static func numstat(root: String, base: String) -> [NumStat]? {
        let r = run(["diff", "--numstat", "-z", "--no-ext-diff", "--no-textconv", "-M", base, "--"], in: root, timeout: 20)
        guard r.ok else { return nil }
        return parseNumstat(r.out)
    }

    /// numstat -z records: "A\tD\tpath\0", or for a rename "A\tD\t\0old\0new\0". Binary: "-\t-\t…".
    static func parseNumstat(_ data: Data) -> [NumStat] {
        let f = fields(data)
        var out: [NumStat] = []
        var i = 0
        while i < f.count {
            let rec = f[i]
            i += 1
            let parts = rec.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let a = Int(parts[0]), d = Int(parts[1])
            var path = String(parts[2]), orig: String?
            if path.isEmpty {
                guard i + 1 < f.count else { break }
                orig = f[i]
                path = f[i + 1]
                i += 2
            }
            out.append(NumStat(path: path, origPath: orig, added: a, removed: d))
        }
        return out
    }

    /// Unified diff text for one path (and its original path for a rename).
    static func diff(root: String, base: String, path: String, origPath: String?) -> Data? {
        var args = ["diff", "--no-ext-diff", "--no-textconv", "-M", "--no-color", base, "--", path]
        if let origPath { args.append(origPath) }
        let r = run(args, in: root, timeout: 20)
        return r.ok ? r.out : nil
    }

    /// Tracked plus untracked-but-not-ignored files (for the explorer's filter).
    static func listFiles(root: String) -> [String]? {
        let r = run(["ls-files", "-z", "--cached", "--others", "--exclude-standard"], in: root, timeout: 20)
        guard r.ok else { return nil }
        // Unmerged paths are listed once per stage; ls-files sorts, so duplicates are adjacent.
        var out: [String] = []
        for f in fields(r.out) where !f.isEmpty && f != out.last { out.append(f) }
        return out
    }

    /// Files under a folder that isn't a git repo (the explorer's search), skipping hidden folders and the
    /// usual dependency and build folders, at most `limit` paths. Never on the main thread.
    static func walkFiles(root: String, limit: Int = 200_000) -> [String] {
        let skip: Set<String> = ["node_modules", ".build", "build", "dist", "DerivedData", "Pods", "target", ".venv", "venv",
                                 "__pycache__", ".git", ".next", ".cache"]
        var out: [String] = []
        var stack = [""]
        while let rel = stack.popLast(), out.count < limit {
            for e in DirList.read(rel.isEmpty ? root : root + "/" + rel) {
                if e.name.hasPrefix(".") && e.isDir { continue }
                let path = rel.isEmpty ? e.name : rel + "/" + e.name
                if e.isDir { if !skip.contains(e.name) { stack.append(path) } } else { out.append(path) }
            }
        }
        return out.sorted()
    }
}

/// One directory read with readdir: names and whether each is a folder from the entry's own type, so
/// listing a folder costs no stat per file (symlinks and unknown types are stat'ed). Sub-millisecond for a
/// few thousand entries, which keeps expanding a folder inside one frame.
enum DirList {
    struct Entry { let name: String; let isDir: Bool }

    static func read(_ path: String) -> [Entry] {
        guard let d = opendir(path) else { return [] }
        defer { closedir(d) }
        var out: [Entry] = []
        while let ent = readdir(d) {
            let len = Int(ent.pointee.d_namlen)
            let type = ent.pointee.d_type
            let name: String = withUnsafeBytes(of: &ent.pointee.d_name) { raw in
                String(decoding: UnsafeRawBufferPointer(rebasing: raw.prefix(len)), as: UTF8.self)
            }
            if name == "." || name == ".." || name == ".git" || name == ".DS_Store" { continue }
            var isDir = type == UInt8(DT_DIR)
            if type == UInt8(DT_LNK) || type == UInt8(DT_UNKNOWN) {
                var st = stat()
                if stat(path + "/" + name, &st) == 0 { isDir = (st.st_mode & S_IFMT) == S_IFDIR }
            }
            out.append(Entry(name: name, isDir: isDir))
        }
        return out
    }

    /// Finder-like order without Foundation's locale compare (about a microsecond a pair): folders first,
    /// then case-insensitive with digit runs compared as numbers ("file2" before "file10"). The names are
    /// packed lowercase into one buffer first, so comparing allocates and retains nothing.
    static func sortedIndices(names: [String], isDir: [Bool]) -> [Int] {
        var buf: [UInt8] = [], off: [Int] = [0]
        buf.reserveCapacity(names.count * 24)
        for n in names {
            for c in n.utf8 { buf.append(c >= 65 && c <= 90 ? c + 32 : c) }
            off.append(buf.count)
        }
        return buf.withUnsafeBufferPointer { b in
            off.withUnsafeBufferPointer { o in
                isDir.withUnsafeBufferPointer { d in
                    names.indices.sorted { p, q in
                        if d[p] != d[q] { return d[p] }
                        return naturalLess(b, o[p], o[p + 1], o[q], o[q + 1])
                    }
                }
            }
        }
    }

    @inline(__always)
    static func naturalLess(_ s: UnsafeBufferPointer<UInt8>, _ i0: Int, _ na: Int, _ j0: Int, _ nb: Int) -> Bool {
        var i = i0, j = j0
        while i < na && j < nb {
            let x = s[i], y = s[j]
            if x >= 48 && x <= 57 && y >= 48 && y <= 57 {
                // Digit runs: skip leading zeros, longer run is bigger, else compare digit by digit.
                while i < na && s[i] == 48 { i += 1 }
                while j < nb && s[j] == 48 { j += 1 }
                var ei = i, ej = j
                while ei < na && s[ei] >= 48 && s[ei] <= 57 { ei += 1 }
                while ej < nb && s[ej] >= 48 && s[ej] <= 57 { ej += 1 }
                if ei - i != ej - j { return ei - i < ej - j }
                while i < ei { if s[i] != s[j] { return s[i] < s[j] }; i += 1; j += 1 }
                continue
            }
            if x != y { return x < y }
            i += 1; j += 1
        }
        return na - i < nb - j
    }

    /// Entries sorted folders first, then natural order.
    static func sorted(_ entries: [Entry]) -> [Entry] {
        sortedIndices(names: entries.map(\.name), isDir: entries.map(\.isDir)).map { entries[$0] }
    }
}

// MARK: - Path helpers

enum RepoPath {
    /// `path` relative to `root` ("" for the root itself), resolving /tmp ↔ /private/tmp style symlinks;
    /// nil when it's outside. Works for paths that no longer exist (a deleted file's FSEvents path).
    static func relative(_ path: String, to root: String) -> String? {
        func rel(_ p: String, _ r: String) -> String? {
            if p == r { return "" }
            let prefix = r.hasSuffix("/") ? r : r + "/"
            return p.hasPrefix(prefix) ? String(p.dropFirst(prefix.count)) : nil
        }
        let p = canonical((path as NSString).standardizingPath), r = canonical((root as NSString).standardizingPath)
        if let x = rel(p, r) { return x }
        return rel(canonical(resolved(p)), canonical(resolved(r)))
    }

    /// Drops the /private of /private/tmp, /private/var and /private/etc whether or not the path exists.
    /// Foundation's standardizing and symlink resolving strip it only from paths that still exist, so a
    /// deleted file under /private/tmp kept it while its (existing) repo root lost it, and they didn't match.
    static func canonical(_ p: String) -> String {
        for top in ["/private/tmp", "/private/var", "/private/etc"] where p == top || p.hasPrefix(top + "/") {
            return String(p.dropFirst("/private".count))
        }
        return p
    }

    /// Symlinks resolved; for a path that's gone, its nearest existing ancestor is resolved and the rest kept.
    private static func resolved(_ p: String) -> String {
        if p == "/" || FileManager.default.fileExists(atPath: p) { return (p as NSString).resolvingSymlinksInPath }
        let parent = (p as NSString).deletingLastPathComponent
        guard parent != p, !parent.isEmpty else { return p }
        return (resolved(parent) as NSString).appendingPathComponent((p as NSString).lastPathComponent)
    }

    static func isAbsolute(_ p: String) -> Bool { p.hasPrefix("/") || p.hasPrefix("~") }

    /// "a/b/c.txt" → ["a", "a/b"].
    static func ancestors(_ rel: String) -> [String] {
        var out: [String] = []
        var cur = ""
        let comps = rel.split(separator: "/", omittingEmptySubsequences: true)
        for c in comps.dropLast() {
            cur = cur.isEmpty ? String(c) : cur + "/" + c
            out.append(cur)
        }
        return out
    }
}

// MARK: - Coalescing

/// Runs an async job at most once per `interval`, never two at once. `poke()` while a run is in flight
/// queues exactly one more. `cancel()` drops anything pending (used when a page hides).
@MainActor
final class Coalescer {
    private let interval: TimeInterval
    private let job: @MainActor (@escaping @MainActor () -> Void) -> Void
    private var running = false
    private var pending = false
    private var lastStart = Date.distantPast
    private var scheduled: DispatchWorkItem?
    private var generation = 0

    /// `job` must call its completion handler on the main actor when finished.
    init(interval: TimeInterval = 1, job: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void) {
        self.interval = interval
        self.job = job
    }

    func poke() {
        if running { pending = true; return }
        guard scheduled == nil else { return }
        let wait = interval - Date().timeIntervalSince(lastStart)
        if wait <= 0 { start(); return }
        let gen = generation
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen else { return }
                self.scheduled = nil
                self.start()
            }
        }
        scheduled = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    /// Runs now (still never concurrently).
    func now() {
        scheduled?.cancel()
        scheduled = nil
        if running { pending = true; return }
        start()
    }

    func cancel() {
        generation += 1
        scheduled?.cancel()
        scheduled = nil
        pending = false
    }

    private func start() {
        running = true
        pending = false
        lastStart = Date()
        let gen = generation
        job { [weak self] in
            guard let self else { return }
            self.running = false
            if self.pending, self.generation == gen { self.pending = false; self.poke() }
        }
    }
}

// MARK: - Repo watcher

/// FSEvents on the project tree (and the git dir when it lives outside it), only while started.
/// Reports work-tree paths that changed (relative to root, or nil = rescan) and whether git's own
/// state (index, HEAD, refs) moved. Paths inside ignored folders are dropped by `isIgnored`.
@MainActor
final class RepoWatcher {
    let root: String
    let gitDir: String?
    var isIgnored: (String) -> Bool = { _ in false }
    var onChange: ((_ changed: Set<String>?, _ gitState: Bool) -> Void)?
    private var tree: FSWatch?
    private var external: FSWatch?
    private let resolvedRoot: String
    private let resolvedGit: String?

    init(root: String, gitDir: String?) {
        self.root = root
        self.gitDir = gitDir
        resolvedRoot = (root as NSString).resolvingSymlinksInPath
        resolvedGit = gitDir.map { ($0 as NSString).resolvingSymlinksInPath }
    }

    var isRunning: Bool { tree != nil }

    func start() {
        guard tree == nil else { return }
        tree = FSWatch(directory: URL(fileURLWithPath: root)) { [weak self] changed in
            MainActor.assumeIsolated { self?.handle(changed) }
        }
        if let g = gitDir, RepoPath.relative(g, to: root) == nil {
            external = FSWatch(directory: URL(fileURLWithPath: g)) { [weak self] changed in
                MainActor.assumeIsolated { self?.handle(changed) }
            }
        }
    }

    func stop() {
        tree?.stop(); tree = nil
        external?.stop(); external = nil
    }

    private func handle(_ changed: Set<String>?) {
        guard let changed else { onChange?(nil, true); return }
        var paths = Set<String>()
        var gitState = false
        for p in changed {
            if let g = resolvedGit ?? gitDir, let inGit = RepoPath.relative(p, to: g) {
                if Self.isGitStateFile(inGit) { gitState = true }
                continue
            }
            guard let rel = RepoPath.relative(p, to: resolvedRoot) ?? RepoPath.relative(p, to: root), !rel.isEmpty else { continue }
            if rel == ".git" || rel.hasPrefix(".git/") {
                if Self.isGitStateFile(String(rel.dropFirst(min(5, rel.count)))) { gitState = true }
                continue
            }
            if isIgnored(rel) { continue }
            paths.insert(rel)
        }
        if !paths.isEmpty || gitState { onChange?(paths.isEmpty ? [] : paths, gitState) }
    }

    /// The git dir files whose change means `git status` may say something new.
    static func isGitStateFile(_ rel: String) -> Bool {
        if rel.hasSuffix(".lock") { return false }
        return rel == "index" || rel == "HEAD" || rel == "MERGE_HEAD" || rel == "packed-refs"
            || rel.hasPrefix("refs/heads/") || rel == "info/exclude"
            // G6: the base-branch comparison follows fetches; the conflict view follows other operations.
            || rel.hasPrefix("refs/remotes/") || rel == "CHERRY_PICK_HEAD" || rel == "REVERT_HEAD"
    }
}

// MARK: - Files Claude changed this session

/// The selected session's TranscriptSummary.files as paths, read incrementally on a utility queue and
/// watched with FSWatch only while started (the pages start it when shown, stop it when hidden).
@MainActor
final class ClaudeTouchedFeed {
    private(set) var path: String?
    private var reader: TranscriptReader?
    private var watch: FSWatch?
    private var reading = false
    private var again = false
    private static let queue = DispatchQueue(label: "mochi.touched", qos: .utility)
    /// Absolute paths Claude edited or wrote, with their line counts.
    private(set) var files: [FileChange] = []
    var onChange: (() -> Void)?
    /// False from the moment a transcript is set until it has been read (or its last read is remembered):
    /// `files` is then unknown, not empty, and a count of it should show a dash, not 0.
    private(set) var loaded = true
    /// The last read of each transcript, so a page opened again starts from it (no 0 before the read).
    private static var lastRead: [String: [FileChange]] = [:]
    private static var lastReadOrder: [String] = []

    /// Switches transcripts (nil = none). Keeps the reader (and its offset) when the path is unchanged.
    func setTranscript(_ p: String?) {
        guard p != path else { return }
        let wasRunning = watch != nil
        stop()
        path = p
        reader = p.map { TranscriptReader(path: $0) }
        let remembered = p.flatMap { Self.lastRead[$0] }
        loaded = p == nil || remembered != nil
        let seed = remembered ?? []
        if files != seed { files = seed; onChange?() }
        if wasRunning { start() }
    }

    func start() {
        guard watch == nil, let path else { return }
        let resolved = (path as NSString).resolvingSymlinksInPath
        watch = FSWatch(directory: URL(fileURLWithPath: path).deletingLastPathComponent()) { [weak self] changed in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let changed, !changed.contains(resolved), !changed.contains(path) { return }
                self.refresh()
            }
        }
        refresh()
    }

    func stop() { watch?.stop(); watch = nil }

    private func refresh() {
        guard let reader else { return }
        if reading { again = true; return }
        reading = true
        Self.queue.async { [weak self] in
            reader.update()
            let files = reader.summary.files
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.reader === reader else { return }
                    self.reading = false
                    let first = !self.loaded
                    self.loaded = true
                    if let p = self.path {
                        Self.lastRead[p] = files
                        Self.lastReadOrder.removeAll { $0 == p }
                        Self.lastReadOrder.append(p)
                        while Self.lastReadOrder.count > 8 { Self.lastRead[Self.lastReadOrder.removeFirst()] = nil }
                    }
                    if files != self.files {
                        self.files = files
                        self.onChange?()
                    } else if first {
                        self.onChange?()
                    }
                    if self.again { self.again = false; if self.watch != nil { self.refresh() } }
                }
            }
        }
    }

    /// The touched files as paths relative to `root` (outside ones dropped).
    func relativePaths(root: String) -> [String: FileChange] {
        var out: [String: FileChange] = [:]
        for f in files {
            if let r = RepoPath.relative(f.path, to: root), !r.isEmpty { out[r] = f }
        }
        return out
    }
}

/// Open in an editor. "Open in VS Code" appears when it's installed; otherwise (and for "Open in Default
/// App") the file's default app. The preferred editor is VS Code when present; the defaults key
/// `editorBundleID` overrides it (a Settings row can set it later).
@MainActor
enum Editor {
    static let vscodeID = "com.microsoft.VSCode"

    static var vscode: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: vscodeID) }

    /// The app double-click opens files with, or nil for the default app.
    static var preferred: (name: String, url: URL)? {
        let id = UserDefaults.standard.string(forKey: "editorBundleID") ?? vscodeID
        guard let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return (FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: ""), u)
    }

    static func open(_ file: URL, with app: URL?) {
        guard let app else { SafeOpen.file(file); return }
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    static func openPreferred(_ file: URL) { open(file, with: preferred?.url) }
}

enum PanelUI {
    static let lm = NSLayoutManager()
    static func lineHeight(_ f: NSFont) -> CGFloat { ceil(lm.defaultLineHeight(for: f)) }

    /// Walks up to the side panel that hosts `view` (its controller is the root view's next responder).
    @MainActor
    static func sidePanel(for view: NSView) -> SidePanelController? {
        var v: NSView? = view
        while let cur = v {
            if let c = cur.nextResponder as? SidePanelController { return c }
            v = cur.superview
        }
        return nil
    }
}
