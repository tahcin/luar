import AppKit
import Darwin

// G6 (spec 9c): the git plumbing behind the Diff page's better diff.
//
// Hunks. A file's diff is split into its hunks byte for byte (CR before LF, "\ No newline at end of file",
// tabs and non-UTF-8 bytes stay exactly as git printed them). Staging one is `git apply --cached` of a patch
// made of a fresh header for that path plus the hunk, unstaging is the same with -R against the staged diff,
// and discarding is -R against the work tree (what `git add -p` / `git checkout -p` do). The header names the
// destination path on both sides with no index or mode lines, so a hunk of a staged rename unstages into the
// renamed file without undoing the rename, and a mode change stays as it is. New, deleted, binary and
// untracked files have no partial form: their hunk buttons act on the whole file (`git add -A`,
// `git reset` / `git rm --cached` before the first commit, `git checkout` for the work tree, the Trash for
// an untracked file). git applies the patch only if the text it expects is still there, so an action on a
// diff that changed underneath fails cleanly instead of touching other lines.
//
// Base. "What the pull request will contain": the merge base of HEAD and origin's default branch
// (refs/remotes/origin/HEAD, else origin/main, origin/master, the upstream, main, master) against HEAD.
//
// Conflicts. Unmerged paths come from status; the conflict view reads the file's markers (merge and diff3
// styles) into ours / base / theirs sections. Nothing here resolves anything.

extension Git {
    /// Which two states a diff compares.
    enum DiffScope: Equatable {
        /// Index → work tree (what isn't staged yet).
        case unstaged
        /// `base` (HEAD, or the empty tree before the first commit) → index.
        case staged(base: String)
        /// One commit → another (the base-branch comparison).
        case commits(from: String, to: String)

        var args: [String] {
            switch self {
            case .unstaged: return []
            case .staged(let base): return ["--cached", base]
            case .commits(let from, let to): return [from, to]
            }
        }
    }

    static func numstat(root: String, scope: DiffScope) -> [NumStat]? {
        let r = run(["diff", "--numstat", "-z", "--no-ext-diff", "--no-textconv", "-M"] + scope.args + ["--"], in: root, timeout: 20)
        guard r.ok else { return nil }
        return parseNumstat(r.out)
    }

    static func diff(root: String, scope: DiffScope, path: String, origPath: String?) -> Data? {
        var args = ["diff", "--no-ext-diff", "--no-textconv", "-M", "--no-color"] + scope.args + ["--", path]
        if let origPath { args.append(origPath) }
        let r = run(args, in: root, timeout: 20)
        return r.ok ? r.out : nil
    }

    /// `git diff --name-status -z`: each path's kind (renames and copies under their new path).
    static func nameStatus(root: String, scope: DiffScope) -> [String: Kind]? {
        let r = run(["diff", "--name-status", "-z", "--no-ext-diff", "-M"] + scope.args + ["--"], in: root, timeout: 20)
        guard r.ok else { return nil }
        let f = fields(r.out)
        var out: [String: Kind] = [:]
        var i = 0
        while i < f.count {
            let code = f[i].first
            i += 1
            let paths = code == "R" || code == "C" ? 2 : 1
            guard i + paths <= f.count else { break }
            let path = f[i + paths - 1]
            i += paths
            switch code {
            case "A": out[path] = .added
            case "D": out[path] = .deleted
            case "R", "C": out[path] = .renamed
            default: out[path] = .modified
            }
        }
        return out
    }

    // MARK: Hunks

    /// One file's diff split for patching.
    struct FilePatch: Equatable {
        var isNew = false
        var isDeleted = false
        var isBinary = false
        /// Each hunk's raw bytes, from its "@@" line to the line before the next one, every line ending in LF.
        var hunks: [Data] = []
        /// Hunks can't be applied one by one (new, deleted or binary file): they act on the whole file.
        var wholeFileOnly: Bool { isNew || isDeleted || isBinary }
    }

    /// Splits `git diff` output for one path into hunks, without decoding it.
    static func parsePatch(_ data: Data) -> FilePatch {
        var p = FilePatch()
        var current: Data?
        func starts(_ line: Data, _ prefix: String) -> Bool { line.starts(with: prefix.utf8) }
        forEachLine(data) { line in
            if starts(line, "@@") {
                if let c = current { p.hunks.append(c) }
                current = line
            } else if starts(line, "diff --git ") {
                if let c = current { p.hunks.append(c) }
                current = nil
            } else if current != nil {
                current?.append(line)
            } else if starts(line, "new file") {
                p.isNew = true
            } else if starts(line, "deleted file") {
                p.isDeleted = true
            } else if starts(line, "Binary files ") || starts(line, "GIT binary patch") {
                p.isBinary = true
            }
        }
        if let c = current { p.hunks.append(c) }
        return p
    }

    /// Calls `body` with each line including its LF (the last one gets an LF if it had none).
    static func forEachLine(_ data: Data, _ body: (Data) -> Void) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let n = raw.count
            var start = 0
            while start < n {
                let end = memchr(base + start, 0x0A, n - start).map { UnsafeRawPointer($0) - base } ?? n
                var line = Data(bytes: base + start, count: min(end + 1, n) - start)
                if end == n { line.append(0x0A) }
                body(line)
                start = end + 1
            }
        }
    }

    /// A patch that changes only `hunk` of `path` (both sides named after the path as it is now).
    static func hunkPatch(path: String, hunk: Data) -> Data {
        let a = quotePath("a/" + path), b = quotePath("b/" + path)
        // Like git: a tab after a name with a space, so the name's end is unambiguous.
        let tabA = a.contains(" ") ? "\t" : "", tabB = b.contains(" ") ? "\t" : ""
        var out = Data("diff --git \(a) \(b)\n--- \(a)\(tabA)\n+++ \(b)\(tabB)\n".utf8)
        out.append(hunk)
        return out
    }

    /// git's C-style quoting for a path in a patch header (with core.quotepath=off: only quotes, backslashes
    /// and control characters need it).
    static func quotePath(_ s: String) -> String {
        let bytes = Array(s.utf8)
        guard bytes.contains(where: { $0 < 0x20 || $0 == 0x22 || $0 == 0x5C || $0 == 0x7F }) else { return s }
        var out = "\""
        for c in bytes {
            switch c {
            case 0x07: out += "\\a"
            case 0x08: out += "\\b"
            case 0x09: out += "\\t"
            case 0x0A: out += "\\n"
            case 0x0B: out += "\\v"
            case 0x0C: out += "\\f"
            case 0x0D: out += "\\r"
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0..<0x20, 0x7F: out += "\\" + String(c, radix: 8).leftPadded(3)
            default: out.unicodeScalars.append(Unicode.Scalar(c))
            }
        }
        // Multi-byte UTF-8 went in as Latin-1 scalars above; rebuild those bytes properly.
        let fixed = out.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }
        return String(decoding: fixed, as: UTF8.self) + "\""
    }

    enum HunkAction: String { case stage, unstage, discard }

    /// Applies one hunk: stage (index), unstage (index, reversed) or discard (work tree, reversed).
    static func apply(root: String, path: String, hunk: Data, action: HunkAction) -> Output {
        if action == .discard, let why = RealData.refusal(.changeFile, at: root + "/" + path) { return refused(why) }
        var args = ["apply", "--whitespace=nowarn"]
        switch action {
        case .stage: args.append("--cached")
        case .unstage: args += ["--cached", "-R"]
        case .discard: args.append("-R")
        }
        args.append("-")
        return run(args, in: root, timeout: 20, input: hunkPatch(path: path, hunk: hunk))
    }

    /// NUL-separated pathspecs for `--pathspec-from-file=-` (any number of paths, any characters).
    private static func pathspecs(_ paths: [String]) -> Data {
        var d = Data()
        for p in paths { d.append(contentsOf: Array(p.utf8)); d.append(0) }
        return d
    }

    /// Stages whole files (additions, edits and deletions alike). It happens in a copy of the index first, so that a
    /// filter that didn't run (see `add`) leaves nothing behind.
    static func stage(root: String, paths: [String]) -> Output {
        if let why = RealData.refusal(git: ["add"], in: root) { return refused(why) }
        guard let copy = IndexCopy(root: root) else { return refused("git’s list of staged files couldn’t be read.") }
        let r = add(root: root, paths: paths, index: copy.path)
        return !r.ok || copy.adopt() ? r : refused("index.lock: git is at work in this repository.")
    }

    /// `git add` into a copy of the index. A filter that can't be run is no error to git, which then takes the file as
    /// it is: with a filter that takes keys out, the keys would go in.
    static func add(root: String, paths: [String], index: String) -> Output {
        var r = run(["add", "-A", "--pathspec-from-file=-", "--pathspec-file-nul"], in: root, timeout: 60, input: pathspecs(paths), index: index)
        if r.ok, let l = String(decoding: r.err, as: UTF8.self).split(separator: "\n").first(where: { $0.contains("external filter") }) {
            let name = l.components(separatedBy: "'").dropFirst().first.map { "“\($0)”" } ?? "of this repository"
            r = refused("The filter \(name) didn’t run, so nothing was staged: the file would have gone in unfiltered.")
        }
        return r
    }

    /// What is staged, exactly: a line for each file with its modes and blobs. Two that are equal are the same commit.
    static func stagedList(root: String, base: String, index: String? = nil) -> String? {
        let r = run(["diff", "--cached", "--raw", "--no-abbrev", "-z", "--no-renames", "--no-ext-diff", "--ignore-submodules=none", base], in: root, timeout: 20, index: index)
        return r.ok ? r.text : nil
    }
    /// The files in such a list, each with its line.
    static func stagedFiles(_ list: String) -> [String: String] {
        let f = list.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        return Dictionary(stride(from: 0, to: f.count - 1, by: 2).map { (f[$0 + 1], f[$0]) }, uniquingKeysWith: { a, _ in a })
    }

    /// Unstages whole files back to HEAD (out of the index entirely before the first commit). The work tree
    /// is untouched.
    static func unstage(root: String, paths: [String], hasHead: Bool) -> Output {
        let args = hasHead ? ["reset", "-q", "--pathspec-from-file=-", "--pathspec-file-nul"]
                           : ["rm", "--cached", "-r", "-q", "--ignore-unmatch", "--pathspec-from-file=-", "--pathspec-file-nul"]
        return run(args, in: root, timeout: 30, input: pathspecs(paths))
    }

    /// Puts a tracked file's work-tree copy back to its staged (index) version. Destructive: callers confirm. Refuses
    /// where that isn't what would happen: a new file git has only the name of would be emptied, and a repository inside
    /// this one stays as it is, or loses everything in it (submodule.recurse).
    static func discard(root: String, paths: [String]) -> Output {
        if let why = paths.lazy.compactMap({ RealData.refusal(.changeFile, at: root + "/" + $0) }).first { return refused(why) }
        let now = run(["status", "--porcelain=v2", "-z", "--untracked-files=no", "--no-renames", "--"] + paths, in: root, timeout: 15)
        guard now.ok else { return now }
        for e in parseStatus(now.out).entries {
            let name = (e.path as NSString).lastPathComponent
            if e.isRepo { return refused("\(name) is a repository of its own. Its changes can only be discarded in there.") }
            if e.isNewUnstaged { return refused("\(name) is new, so there is no earlier version to go back to.") }
        }
        if let why = paths.lazy.compactMap({ inTheWay(root: root, $0) }).first { return refused(why) }
        return run(["-c", "submodule.recurse=false", "checkout", "-q", "--pathspec-from-file=-", "--pathspec-file-nul"], in: root, timeout: 30, input: pathspecs(paths))
    }

    /// git clears away whatever stands where it wants to write: a folder in the file's place with everything in it, or a
    /// file or a link where one of its folders was. Why it can't write there, then; nil when nothing is lost.
    static func inTheWay(root: String, _ path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        var st = stat(), at = root
        for part in path.split(separator: "/").dropLast() {
            at += "/" + part
            guard lstat(at, &st) == 0 else { return nil }
            if st.st_mode & S_IFMT != S_IFDIR { return "“\(part)” stands where the folder of \(name) was, and would be lost. Move it away first." }
        }
        return lstat(root + "/" + path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR ? "\(name) is a folder now, and what is in it would be lost. Move it away first." : nil
    }

    private static func refused(_ why: String) -> Output { Output(status: -1, out: Data(), err: Data(why.utf8), timedOut: false) }

    /// A repository's index, copied beside it, to work on without anyone seeing half of it. `adopt` puts it in place the
    /// way git does: under git's own lock, and only if nobody changed the real one meanwhile.
    final class IndexCopy {
        let gitDir: String, path: String
        private let real: String, was: String
        private let hadOne: Bool

        init?(root: String) {
            let r = Git.run(["rev-parse", "--absolute-git-dir"], in: root, timeout: 5)
            let dir = r.text.trimmingCharacters(in: .newlines)
            guard r.ok, !dir.isEmpty else { return nil }
            gitDir = dir
            real = dir + "/index"
            path = real + ".akari-" + UUID().uuidString
            was = path + ".was"
            let fm = FileManager.default
            hadOne = fm.fileExists(atPath: real)
            // The copies keep the file's date: git tells by it which files it has to read again.
            if hadOne {
                guard (try? fm.copyItem(atPath: real, toPath: was)) != nil, (try? fm.copyItem(atPath: was, toPath: path)) != nil else { leave(); return nil }
            }
        }
        deinit { leave() }
        private func leave() { for p in [path, was, path + ".lock"] { unlink(p) } }

        /// False: the real one was changed or is locked, and stays as it is.
        func adopt() -> Bool {
            let lock = real + ".lock", fd = open(lock, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            guard fd >= 0 else { return false }
            close(fd)
            defer { unlink(lock) }
            let fm = FileManager.default
            guard hadOne ? fm.contentsEqual(atPath: real, andPath: was) : !fm.fileExists(atPath: real) else { return false }
            return !fm.fileExists(atPath: path) || rename(path, real) == 0
        }
    }

    // MARK: Base branch

    struct BaseRef: Equatable {
        /// The ref compared against, e.g. "origin/main".
        var name: String
        var mergeBase: String
        /// Commits on HEAD since the merge base.
        var ahead: Int
    }

    /// The branch a pull request from HEAD would go into, and where HEAD left it. nil without one.
    static func baseRef(root: String) -> BaseRef? {
        func verify(_ ref: String) -> Bool { run(["rev-parse", "--verify", "-q", ref + "^{commit}"], in: root, timeout: 5).ok }
        func line(_ r: Output) -> String? {
            let t = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return r.ok && !t.isEmpty ? t : nil
        }
        var candidates: [String] = []
        if let head = line(run(["symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD"], in: root, timeout: 5)) { candidates.append(head) }
        candidates += ["origin/main", "origin/master"]
        if let up = line(run(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"], in: root, timeout: 5)) { candidates.append(up) }
        candidates += ["main", "master"]
        let current = line(run(["symbolic-ref", "-q", "--short", "HEAD"], in: root, timeout: 5))
        for name in candidates where name != current && verify(name) {
            guard let mb = line(run(["merge-base", "HEAD", name], in: root, timeout: 10)) else { continue }
            let ahead = line(run(["rev-list", "--count", mb + "..HEAD"], in: root, timeout: 10)).flatMap { Int($0) } ?? 0
            return BaseRef(name: name, mergeBase: mb, ahead: ahead)
        }
        return nil
    }

    // MARK: Conflicts

    /// The operation that left unmerged paths, from the git dir's marker files.
    static func operation(gitDir: String) -> String? {
        let fm = FileManager.default
        func has(_ p: String) -> Bool { fm.fileExists(atPath: gitDir + "/" + p) }
        if has("rebase-merge") || has("rebase-apply") { return "rebase" }
        if has("CHERRY_PICK_HEAD") { return "cherry-pick" }
        if has("REVERT_HEAD") { return "revert" }
        if has("MERGE_HEAD") { return "merge" }
        return nil
    }

    /// What each side did to an unmerged path, from its porcelain XY.
    static func conflictLabel(xy: String) -> String {
        switch xy {
        case "DD": return "deleted on both sides"
        case "AU": return "added by us"
        case "UD": return "deleted by them"
        case "UA": return "added by them"
        case "DU": return "deleted by us"
        case "AA": return "added on both sides"
        default: return "changed on both sides"
        }
    }
}

/// A file's conflict markers as sections.
enum ConflictParser {
    struct Region: Equatable {
        /// 1-based line of the "<<<<<<<" marker and of the ">>>>>>>" marker.
        var start: Int
        var end: Int
        var oursLabel: String
        var theirsLabel: String
        /// (line number, text)
        var ours: [(Int, String)]
        var base: [(Int, String)]?
        var theirs: [(Int, String)]

        static func == (a: Region, b: Region) -> Bool {
            a.start == b.start && a.end == b.end && a.oursLabel == b.oursLabel && a.theirsLabel == b.theirsLabel
                && a.ours.map(\.1) == b.ours.map(\.1) && a.theirs.map(\.1) == b.theirs.map(\.1) && a.base?.map(\.1) == b.base?.map(\.1)
        }
    }

    static func regions(in text: String) -> [Region] {
        var out: [Region] = []
        var cur: Region?
        var part = 0   // 1 ours, 2 base, 3 theirs
        var n = 0
        text.enumerateLines { line, _ in
            n += 1
            if line.hasPrefix("<<<<<<<") {
                cur = Region(start: n, end: n, oursLabel: String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces),
                             theirsLabel: "", ours: [], base: nil, theirs: [])
                part = 1
            } else if cur != nil, line.hasPrefix("|||||||"), part == 1 {
                cur?.base = []
                part = 2
            } else if cur != nil, line.hasPrefix("======="), part == 1 || part == 2 {
                part = 3
            } else if cur != nil, line.hasPrefix(">>>>>>>"), part == 3 {
                cur?.theirsLabel = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                cur?.end = n
                if let c = cur { out.append(c) }
                cur = nil
                part = 0
            } else if cur != nil {
                switch part {
                case 1: cur?.ours.append((n, line))
                case 2: cur?.base?.append((n, line))
                default: cur?.theirs.append((n, line))
                }
            }
        }
        return out
    }

    /// Rows for the conflict view: each region with two lines of context around it, its sides labelled.
    static func rows(text: String, regions: [Region], xy: String) -> [DiffRow] {
        guard !regions.isEmpty else {
            return [DiffRow(kind: .meta, text: "Conflict: \(Git.conflictLabel(xy: xy)). No conflict markers in the file; "
                            + "pick a side with git or ask Claude.", old: nil, new: nil, anchor: 1)]
        }
        var lines: [String] = []
        text.enumerateLines { l, _ in lines.append(l) }
        func tabs(_ s: String) -> String { s.contains("\t") ? s.replacingOccurrences(of: "\t", with: "    ") : s }
        var rows: [DiffRow] = []
        let context = 2
        for (i, r) in regions.enumerated() {
            rows.append(DiffRow(kind: .hunk, text: "Conflict \(i + 1) of \(regions.count) · lines \(r.start)–\(r.end)",
                                old: nil, new: nil, anchor: r.start))
            for l in max(1, r.start - context)..<r.start where l <= lines.count {
                rows.append(DiffRow(kind: .context, text: tabs(lines[l - 1]), old: nil, new: l, anchor: l))
            }
            rows.append(DiffRow(kind: .label, text: "Ours" + (r.oursLabel.isEmpty ? "" : " · " + r.oursLabel), old: nil, new: nil, anchor: r.start))
            for (l, t) in r.ours { rows.append(DiffRow(kind: .ours, text: tabs(t), old: nil, new: l, anchor: l)) }
            if let base = r.base {
                rows.append(DiffRow(kind: .label, text: "Common ancestor", old: nil, new: nil, anchor: r.start))
                for (l, t) in base { rows.append(DiffRow(kind: .base, text: tabs(t), old: nil, new: l, anchor: l)) }
            }
            rows.append(DiffRow(kind: .label, text: "Theirs" + (r.theirsLabel.isEmpty ? "" : " · " + r.theirsLabel), old: nil, new: nil, anchor: r.end))
            for (l, t) in r.theirs { rows.append(DiffRow(kind: .theirs, text: tabs(t), old: nil, new: l, anchor: l)) }
            for l in (r.end + 1)..<(r.end + 1 + context) where l <= lines.count {
                rows.append(DiffRow(kind: .context, text: tabs(lines[l - 1]), old: nil, new: l, anchor: l))
            }
        }
        return rows
    }

    /// The prompt "Ask Claude to resolve" puts in the session's input (never sent by Mochi).
    static func prompt(paths: [String], operation: String?) -> String {
        let op = operation.map { "a \($0)" } ?? "a merge"
        let list = paths.count == 1 ? paths[0] : paths.joined(separator: ", ")
        let what = paths.count == 1 ? "the merge conflict in \(list)" : "the merge conflicts in these files: \(list)"
        return "Please resolve \(what) (\(op) is in progress). Keep the intent of both sides, remove the conflict markers "
            + "and explain each choice. Don't stage, commit or continue the \(operation ?? "merge"); I'll review first."
    }
}

private extension String {
    func leftPadded(_ n: Int) -> String { count >= n ? self : String(repeating: "0", count: n - count) + self }
}

// MARK: - Debug socket

/// Drives the Diff page from scripts in test instances (MOCHI_DIFF_SOCK=<path>, with --debug-control), so the
/// stage, unstage, discard (with its confirm), base and conflict paths can be checked without clicking.
/// One command per connection, a one-line or multi-line reply:
///
///   state | mode work|base | select <section> <path> | hunk <stage|unstage|discard> <n> | file <stage|unstage|discard>
///   | all <stage|unstage> | dialog [confirm|cancel] | ask [path] | more
@MainActor
enum DiffDebug {
    static weak var page: DiffPage?
    /// Test instances only (MOCHI_DIFF_ASK_ANY=1): "Ask Claude" also pastes into a shell tab, so the paste path
    /// (text in the input, no Return) can be checked without a real Claude session.
    static let askAnyTab = CommandLine.arguments.contains("--debug-control") && ProcessInfo.processInfo.environment["MOCHI_DIFF_ASK_ANY"] == "1"
    private static var source: DispatchSourceRead?

    static func attach(_ p: DiffPage) {
        page = p
        guard source == nil, CommandLine.arguments.contains("--debug-control"),
              let path = ProcessInfo.processInfo.environment["MOCHI_DIFF_SOCK"] else { return }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(raw.count - 1))) }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0, listen(fd, 4) == 0 else { close(fd); return }
        chmod(path, 0o600)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        src.setEventHandler {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            MainActor.assumeIsolated { serve(client) }
        }
        src.resume()
        source = src
    }

    private static func serve(_ fd: Int32) {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while !data.contains(10) {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        let reply = (page?.debug(line.split(separator: " ", maxSplits: 2).map(String.init)) ?? "error: no diff page") + "\n"
        _ = reply.utf8CString.withUnsafeBytes { write(fd, $0.baseAddress, $0.count - 1) }
        close(fd)
    }

    /// The dialog on screen in `host`, as "title | message | buttons", or nil.
    static func dialog(in host: NSView) -> PageDialog? { host.subviews.compactMap { $0 as? PageDialog }.last }

    static func describe(_ d: PageDialog) -> String {
        "dialog: " + (d.accessibilityLabel() ?? "") + " | " + texts(in: d).joined(separator: " | ")
    }

    private static func texts(in v: NSView) -> [String] {
        var out: [String] = []
        for s in v.subviews {
            if let t = s as? NSTextField { out.append(t.stringValue) }
            else if let b = s as? MButton { out.append("[\(b.title)]") }
            out += texts(in: s)
        }
        return out
    }

    static func buttonTitles(in v: NSView) -> [String] {
        var out: [String] = []
        for s in v.subviews {
            if let b = s as? MButton { out.append(b.title) }
            out += buttonTitles(in: s)
        }
        return out
    }

    /// Presses the dialog's button with that title.
    static func press(_ title: String, in d: PageDialog) -> Bool {
        func find(_ v: NSView) -> MButton? {
            for s in v.subviews {
                if let b = s as? MButton, b.title == title { return b }
                if let b = find(s) { return b }
            }
            return nil
        }
        guard let b = find(d) else { return false }
        return b.accessibilityPerformPress()
    }
}
