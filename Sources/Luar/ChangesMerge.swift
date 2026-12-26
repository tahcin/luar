import AppKit

// Settling a merge, a rebase, a cherry-pick or a revert that stopped on conflicts (the engine under ChangesPage.swift).
//
// Choosing a side writes only the file, and only its marked parts; git still counts it as unsettled, the page keeps the
// file as it was, and the choice can change until the merge is finished. A file that was edited meanwhile, or whose marks
// can't be read without doubt, is never rewritten. Everything else (deleting, taking a picture's other version) waits for
// "Finish". Mine is the branch that was checked out: in a rebase git calls that one "theirs", hence `swapped`.

/// A file both sides changed.
struct ConflictFile: Equatable {
    enum State: Equatable {
        /// Parts of it with both versions, still in the file.
        case parts([ConflictParts.Part])
        /// No lines to choose between: one side deleted it, or it isn't text.
        case whole(mine: String, theirs: String)
        /// Settled in the file: by the page, by Claude or by hand.
        case settled
        case unreadable(String)
    }
    var path: String
    var xy: String
    var state: State
    /// How long its marks are (.gitattributes can say).
    var marks = 7
    /// What it was when it was looked at (`ChangesWork.size`).
    var stamp = 0
}

/// Which merge, rebase, cherry-pick or revert is under way: a question or a choice is about that one and no other.
struct MergeRun: Equatable {
    var op: String
    /// Stays the same from its beginning to its end.
    var id: String
    /// The commit it stands at.
    var step: String

    static func now(_ gitDir: String) -> MergeRun? {
        guard let op = Git.operation(gitDir: gitDir) else { return nil }
        func file(_ p: String) -> String { ((try? String(contentsOfFile: gitDir + "/" + p, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func first(_ p: String...) -> String { p.lazy.map(file).first { !$0.isEmpty } ?? "" }
        switch op {
        case "rebase": return MergeRun(op: op, id: first("rebase-merge/orig-head", "rebase-apply/orig-head"), step: first("REBASE_HEAD", "rebase-merge/msgnum", "rebase-apply/next"))
        case "cherry-pick": return MergeRun(op: op, id: first("sequencer/head", "CHERRY_PICK_HEAD"), step: file("CHERRY_PICK_HEAD"))
        case "revert": return MergeRun(op: op, id: first("sequencer/head", "REVERT_HEAD"), step: file("REVERT_HEAD"))
        default: return MergeRun(op: op, id: file("MERGE_HEAD"), step: "")
        }
    }
    func isSame(as o: MergeRun) -> Bool { op == o.op && id == o.id }
}

/// The marked parts of a file, read byte for byte. Stricter than `ConflictParser`, which only shows them.
enum ConflictParts {
    struct Part: Equatable {
        var mine: [String]
        var theirs: [String]
        /// The line it starts on.
        var line: Int
        var mineLabel = "", theirsLabel = ""
    }
    enum Keep: String, Equatable { case mine, theirs, both }

    private enum Mark { case start, base, middle, end }
    private struct Raw { var ours: [Data] = [], theirs: [Data] = [], line = 0, oursLabel = "", theirsLabel = "" }
    private enum Piece { case line(Data), part(Raw) }

    private static func mark(_ l: Data, _ n: Int) -> Mark? {
        var b = l[...]
        if b.last == 0x0A { b = b.dropLast() }
        if b.last == 0x0D { b = b.dropLast() }
        guard b.count >= n, let c = b.first, b.prefix(n).allSatisfy({ $0 == c }), b.count == n || b[b.startIndex + n] == 0x20 else { return nil }
        switch c {
        case UInt8(ascii: "<"): return .start
        case UInt8(ascii: "|"): return .base
        case UInt8(ascii: "="): return b.count == n ? .middle : nil
        case UInt8(ascii: ">"): return .end
        default: return nil
        }
    }
    private static func text(_ l: Data) -> String {
        String(decoding: l, as: UTF8.self).trimmingCharacters(in: .newlines).replacingOccurrences(of: "\t", with: "    ")
    }
    /// Each line with its ending; the last one, without an ending, as it is.
    private static func lines(_ d: Data, _ body: (Data) -> Void) {
        var start = d.startIndex
        while start < d.endIndex {
            let end = d[start...].firstIndex(of: 0x0A).map { d.index(after: $0) } ?? d.endIndex
            body(d.subdata(in: start..<end))
            start = end
        }
    }
    /// Marks of another length than the ones looked for: a row of < and a row of > as long as each other.
    static func hasOthers(_ data: Data, size: Int) -> Bool {
        var open = Set<Int>(), close = Set<Int>()
        lines(data) { l in
            guard let c = l.first, c == UInt8(ascii: "<") || c == UInt8(ascii: ">") else { return }
            let n = l.prefix { $0 == c }.count
            guard n >= 7, n != size else { return }
            if let next = l.dropFirst(n).first, next != 0x20, next != 0x0A, next != 0x0D { return }
            if c == UInt8(ascii: "<") { open.insert(n) } else { close.insert(n) }
        }
        return !open.isDisjoint(with: close)
    }

    /// nil when a mark stands where it can't.
    private static func split(_ data: Data, _ size: Int) -> [Piece]? {
        var out: [Piece] = [], cur = Raw(), at = 0, n = 0, ok = true
        lines(data) { l in
            n += 1
            guard ok else { return }
            let m = mark(l, size)
            switch at {
            case 0:
                if m == .start { cur = Raw(line: n, oursLabel: String(text(l).dropFirst(size + 1))); at = 1 }
                else if m == .end { ok = false }
                else { out.append(.line(l)) }      // a row of = or | alone is an underline or a table
            case 1: if m == nil { cur.ours.append(l) } else if m == .base { at = 2 } else if m == .middle { at = 3 } else { ok = false }
            case 2: if m == .middle { at = 3 } else if m != nil { ok = false }
            default:
                if m == nil { cur.theirs.append(l) }
                else if m == .end { cur.theirsLabel = String(text(l).dropFirst(size + 1)); out.append(.part(cur)); at = 0 }
                else { ok = false }                // a second "=======": which one divides is a guess
            }
        }
        return ok && at == 0 ? out : nil
    }

    /// nil: the marks can't be read for certain. Empty: there are none.
    static func read(_ data: Data, swapped: Bool, size: Int = 7) -> [Part]? {
        split(data, size)?.compactMap { p in
            guard case .part(let r) = p else { return nil }
            let a = r.ours.map(text), b = r.theirs.map(text)
            return swapped ? Part(mine: b, theirs: a, line: r.line, mineLabel: r.theirsLabel, theirsLabel: r.oursLabel)
                : Part(mine: a, theirs: b, line: r.line, mineLabel: r.oursLabel, theirsLabel: r.theirsLabel)
        }
    }

    /// The file with every part settled the same way; everything outside the parts stays, to the byte.
    static func settle(_ data: Data, keep: Keep, swapped: Bool, size: Int = 7) -> Data? {
        guard let all = split(data, size) else { return nil }
        var out = Data()
        func put(_ l: Data) {
            if let last = out.last, last != 0x0A { out.append(0x0A) }   // a side whose last line had no ending, with more after it
            out.append(l)
        }
        for p in all {
            switch p {
            case .line(let l): put(l)
            case .part(let r):
                if keep != .theirs { (swapped ? r.theirs : r.ours).forEach(put) }
                if keep != .mine { (swapped ? r.ours : r.theirs).forEach(put) }
            }
        }
        return out
    }
}

/// What was chosen for a file, and what it takes to choose again.
struct MergeChoice: Equatable {
    var keep: ConflictParts.Keep
    /// The file with its marks, and the digest of what was written in its place. Nil for a file settled only at the end.
    var original: Data?
    var written: String?
    /// For a file settled only at the end: what it was when that was chosen.
    var stamp: Int?
}

extension ChangesWork {
    /// What .gitattributes says about merging these files.
    private static func attributes(root: String, _ paths: [String]) -> [String: [String: String]] {
        guard !paths.isEmpty else { return [:] }
        let r = Git.run(["check-attr", "-z", "--stdin", "merge", "conflict-marker-size"], in: root, timeout: 10, input: Data(paths.map { $0 + "\0" }.joined().utf8))
        let f = Git.fields(r.out)
        var out: [String: [String: String]] = [:]
        for i in stride(from: 0, to: f.count - 2, by: 3) { out[f[i], default: [:]][f[i + 1]] = f[i + 2] }
        return out
    }
    static func markSize(root: String, _ path: String) -> Int { size(attributes(root: root, [path])[path]) }
    private static func size(_ a: [String: String]?) -> Int { a?["conflict-marker-size"].flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil } ?? 7 }

    static func conflicts(root: String, _ e: [Git.Entry], swapped: Bool) -> [ConflictFile] {
        let a = attributes(root: root, e.map(\.path))
        return e.map { conflict(root: root, $0, swapped: swapped, attributes: a[$0.path] ?? [:]) }
    }
    private static func conflict(root: String, _ e: Git.Entry, swapped: Bool, attributes: [String: String]) -> ConflictFile {
        let full = root + "/" + e.path, marks = size(attributes), stamp = size(full)
        func file(_ s: ConflictFile.State) -> ConflictFile { ConflictFile(path: e.path, xy: e.xy, state: s, marks: marks, stamp: stamp) }
        func whole(_ ours: String, _ theirs: String) -> ConflictFile { file(swapped ? .whole(mine: theirs, theirs: ours) : .whole(mine: ours, theirs: theirs)) }
        switch e.xy {
        case "UD": return whole("Changed here", "Deleted")
        case "DU": return whole("Deleted", "Changed here")
        case "AU": return whole("Added here", "Not there")
        case "UA": return whole("Not there", "Added here")
        case "DD": return whole("Deleted", "Deleted")
        default: break
        }
        // A link is never read through: git leaves ours in place, without a mark on it. And where .gitattributes says not
        // to merge (lock files, pictures), a text file is left the same way. Neither is settled until somebody chose.
        let link = try? FileManager.default.destinationOfSymbolicLink(atPath: full)
        if link != nil || e.modes.dropFirst().prefix(2).contains("120000") {
            func side(_ i: Int) -> String {
                guard e.modes.indices.contains(i), e.modes[i] == "120000", e.oids.indices.contains(i) else { return "A file" }
                return "A link to " + Git.run(["cat-file", "blob", e.oids[i]], in: root, timeout: 5).text
            }
            guard let own = handMade(root: root, e.path) else { return file(.unreadable(unclear)) }
            return own ? file(.settled) : whole(side(1), side(2))
        }
        guard let data = DiffPage.readText(full) else { return file(.unreadable("The file can’t be read.")) }
        if data.count >= 4 << 20 { return file(.unreadable("It is too large to settle here. Use your editor, or let Claude do it.")) }
        if data.prefix(8000).contains(0) {
            // Text in two bytes a letter gets marks too, which can't be read here.
            if let t = String(data: data, encoding: .utf16), hasMarks(Data(t.utf8), marks) { return file(.unreadable("Its marks can’t be read here. Use your editor, or let Claude do it.")) }
            // Neither side's version any more: somebody put a third one there, and that is the answer.
            guard let own = handMade(root: root, e.path) else { return file(.unreadable(unclear)) }
            return own ? file(.settled) : whole("One version of the file", "Another version of the file")
        }
        guard let parts = ConflictParts.read(data, swapped: swapped, size: marks), !parts.isEmpty || !ConflictParts.hasOthers(data, size: marks) else {
            return file(.unreadable("Its marks can’t be told apart for certain. Use your editor, or let Claude do it."))
        }
        // "text" and "union" are git's own ways, which do leave marks; anything else may leave one side as it is.
        if parts.isEmpty, !["unspecified", "set", "text", "union"].contains(attributes["merge"] ?? "unspecified"), case let own = handMade(root: root, e.path), own != true {
            if own == nil { return file(.unreadable(unclear)) }
            return whole("One version of the file", "Another version of the file")
        }
        return file(parts.isEmpty ? .settled : .parts(parts))
    }
    private static func hasMarks(_ d: Data, _ size: Int) -> Bool { ConflictParts.read(d, swapped: false, size: size).map { !$0.isEmpty } ?? true || ConflictParts.hasOthers(d, size: size) }

    private static let unclear = "Git can’t read it right now, so whether you changed it can’t be told. Settle it in a shell."
    /// What stands there is none of the versions git knows of it. Nil: it can't be told, a filter fails for one.
    private static func handMade(root: String, _ path: String) -> Bool? {
        let full = root + "/" + path
        let staged = Git.fields(Git.run(["ls-files", "-u", "-z", "--", path], in: root, timeout: 10).out).compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) }
        guard let one = staged.first else { return nil }
        if let to = try? FileManager.default.destinationOfSymbolicLink(atPath: full) { return !staged.contains(TurnSnapshots.blobId(Data(to.utf8), length: one.count)) }
        let now = Git.run(["hash-object", "--", path], in: root, timeout: 20)
        return now.ok ? !staged.contains(now.text.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
    }

    static func sides(gitDir: String, operation: String, branch: String?, conflicts: [ConflictFile], swapped: Bool) -> (String, String) {
        func file(_ p: String) -> String? {
            let t = (try? String(contentsOfFile: gitDir + "/" + p, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
            return t?.isEmpty == false ? t : nil
        }
        func short(_ s: String) -> String {
            for p in ["refs/heads/", "refs/remotes/origin/", "origin/"] where s.hasPrefix(p) { return String(s.dropFirst(p.count)) }
            return s
        }
        var label: String?
        for c in conflicts { if case .parts(let p) = c.state, let l = p.first?.theirsLabel, !l.isEmpty { label = l; break } }
        if swapped {
            let mine = file("rebase-merge/head-name") ?? file("rebase-apply/head-name")
            return (mine.map(short) ?? branch ?? "this branch", label.flatMap { $0 == "HEAD" ? nil : short($0) } ?? "the branch below")
        }
        if operation == "merge", label == nil || label == "HEAD", let m = file("MERGE_MSG")?.components(separatedBy: "\n").first {
            let q = m.components(separatedBy: "'")
            if q.count >= 3 { label = q[1] }
        }
        // A cherry-pick names its commit: "1a2b3c4 (Its subject)".
        if let l = label, let open = l.firstIndex(of: "("), l.hasSuffix(")") { label = "“" + l[l.index(after: open)...].dropLast() + "”" }
        if let l = label, l.count == 40, l.allSatisfy(\.isHexDigit) { label = String(l.prefix(7)) }
        return (branch ?? "this branch", label.map(short) ?? "the other side")
    }

    /// Writes one side, or both, in place of a file's marked parts.
    static func choose(root: String, path: String, keep: ConflictParts.Keep, swapped: Bool, last: MergeChoice?) -> (choice: MergeChoice?, why: String?) {
        let full = root + "/" + path, name = (path as NSString).lastPathComponent
        if let why = RealData.refusal(.changeFile, at: full) { return (nil, why) }
        guard let now = FileManager.default.contents(atPath: full) else { return (nil, "\(name) can’t be read.") }
        var data = now
        // Changing a choice starts from the file with its marks, if nobody has touched it since.
        if let last, let was = last.original, let wrote = last.written {
            guard TurnChanges.digest(of: data) == wrote else { return (nil, "\(name) was edited since, so it stays as it is.") }
            data = was
        }
        let size = markSize(root: root, path)
        guard let parts = ConflictParts.read(data, swapped: swapped, size: size), !parts.isEmpty, let out = ConflictParts.settle(data, keep: keep, swapped: swapped, size: size) else {
            return (nil, "\(name) changed just now. Look again.")
        }
        if let why = overwrite(full, now, with: out) { return (nil, why) }
        return (MergeChoice(keep: keep, original: data, written: TurnChanges.digest(of: out)), nil)
    }

    /// Puts the marks back into a file the page settled.
    static func unchoose(root: String, path: String, _ c: MergeChoice) -> String? {
        let full = root + "/" + path
        guard let was = c.original, let wrote = c.written else { return nil }
        if let why = RealData.refusal(.changeFile, at: full) { return why }
        guard TurnChanges.digest(full) == wrote else { return "\((path as NSString).lastPathComponent) was edited since, so it stays as it is." }
        guard let now = FileManager.default.contents(atPath: full), TurnChanges.digest(of: now) == wrote else { return "\((path as NSString).lastPathComponent) can’t be read." }
        return overwrite(full, now, with: was)
    }
    /// Writes a settled file. What it was stays on the disk for a week, as with everything that is thrown away here: the
    /// marks may hold lines written by hand. If it can't be written, the file is as it was. `seen`: what was read.
    private static func overwrite(_ full: String, _ seen: Data, with new: Data) -> String? {
        let name = (full as NSString).lastPathComponent
        let r = keeping(full, stamp: nil, about: "settle", kept: Locked(nil)) {
            guard TurnChanges.digest(full) == TurnChanges.digest(of: seen) else { return no("\(name) changed just now. Look again.") }
            do { try TurnChanges.put(new, at: full, mode: nil) } catch { return no("\(name) couldn’t be written: \(error.localizedDescription)") }
            return Git.Output(status: 0, out: Data(), err: Data(), timedOut: false)
        }
        return r.ok ? nil : ProcRunner.reason(r, fallback: "\(name) couldn’t be written.")
    }

    // MARK: What else is in there

    /// A file with changes that aren't the merge's: the person's own, made before it or while it was being settled.
    struct Stray: Equatable {
        var path: String
        var stamp: Int
        var isStaged: Bool
        /// Changed again since it was staged.
        var isBoth = false
        /// Git doesn't know it, and stopping puts an older file in its place.
        var isInTheWay = false
        /// The merge has nothing to do with the file, so stopping it can leave the file as it is. Else what was changed in
        /// it goes with the merge.
        var stays: Bool
    }

    /// The commit an abort goes back to.
    private static func target(_ run: MergeRun, _ gitDir: String) -> String {
        if run.op == "rebase" { return run.id }
        return FileManager.default.fileExists(atPath: gitDir + "/sequencer/head") ? run.id : "HEAD"
    }
    /// A tree's files with their blobs, for these paths.
    private static func blobs(_ root: String, _ tree: String, _ paths: [String]) -> [String: String]? {
        let r = Git.run(["ls-tree", "-r", "-z", "--full-tree", tree] + (paths.count > 1000 ? [] : ["--"] + paths), in: root, timeout: 20)
        guard r.ok else { return nil }
        var out: [String: String] = [:]
        for l in Git.fields(r.out) {
            let p = l.split(separator: "\t", maxSplits: 1).map(String.init)
            if p.count == 2 { out[p[1]] = p[0].split(separator: " ").last.map(String.init) }
        }
        return out
    }
    /// What git's own merge comes to, done over: the tree, and the files it couldn't settle. Nil when it can't be had (an older git, a merge of three): then
    /// what is staged can't be told from what was staged by hand, and counts as the person's.
    private static func merged(_ root: String, _ run: MergeRun) -> (tree: String, clashes: Set<String>)? {
        let what: [String]
        switch run.op {
        case "merge": what = ["HEAD", run.id]
        case "revert": what = ["--merge-base=" + run.step, "HEAD", run.step + "^"]
        default: what = ["--merge-base=" + run.step + "^", "HEAD", run.step]
        }
        guard !run.id.contains("\n"), run.op == "merge" || !run.step.isEmpty else { return nil }
        let r = Git.run(["merge-tree", "--write-tree", "-z", "--name-only", "--no-messages"] + what, in: root, timeout: 60)
        guard r.status == 0 || r.status == 1, let id = Git.fields(r.out).first, id.count >= 40, id.allSatisfy(\.isHexDigit) else { return nil }
        return (id, Set(Git.fields(r.out).dropFirst()))
    }

    /// `settled`: conflicts that were handed to git already (by Claude, or in a shell). Nil when git didn't answer.
    static func strays(root: String, gitDir: String, run: MergeRun) -> (own: [Stray], settled: [String])? {
        let st = Git.run(["status", "--porcelain=v2", "-z", "--untracked-files=no", "--no-renames", "--ignore-submodules=dirty"], in: root, timeout: 20)
        guard st.ok else { return nil }
        let e = Git.parseStatus(st.out).entries.filter { $0.kind != .conflicted && $0.oids.count == 2 }
        let to = target(run, gitDir), paths = e.map(\.path)
        guard let after = e.isEmpty ? [:] : blobs(root, to, paths) else { return nil }
        let again = e.contains { !$0.xy.hasPrefix(".") } ? merged(root, run) : nil, auto = again.flatMap { blobs(root, $0.tree, paths) }
        func id(_ s: String) -> String? { s.allSatisfy { $0 == "0" } ? nil : s }
        var out: [Stray] = [], settled: [String] = []
        for f in e where size(root + "/" + f.path) != 0 {
            let head = id(f.oids[0]), index = id(f.oids[1]), staged = !f.xy.hasPrefix("."), loose = !f.xy.hasSuffix(".")
            var touched = false
            if staged, again?.clashes.contains(f.path) == true { settled.append(f.path); continue }
            if staged {
                if let auto { touched = auto[f.path] != head; if !loose, auto[f.path] == index { continue } } else { touched = true }
            }
            out.append(Stray(path: f.path, stamp: size(root + "/" + f.path), isStaged: staged, isBoth: staged && loose, stays: !touched && after[f.path] == head))
        }
        // Files git doesn't know now, where the abort will put one of its own.
        let gone = Git.run(["diff", "--cached", "--name-only", "--no-renames", "-z", "--diff-filter=D", to], in: root, timeout: 20)
        guard gone.ok else { return nil }
        for p in Git.fields(gone.out) where size(root + "/" + p) != 0 && !out.contains(where: { $0.path == p }) {
            let now = Git.run(["hash-object", "--", p], in: root, timeout: 20)
            if now.ok, blobs(root, to, [p])?[p] == now.text.trimmingCharacters(in: .whitespacesAndNewlines) { continue }
            out.append(Stray(path: p, stamp: size(root + "/" + p), isStaged: false, isInTheWay: true, stays: false))
        }
        return (out.sorted { $0.path < $1.path }, settled)
    }

    /// The conflicts somebody has worked on: settled, handed to git, or edited between the marks. They go when the merge is
    /// stopped, so they are copied. In doubt it is somebody's work. Nil when git didn't answer.
    private static func handWork(root: String, run: MergeRun, settled: [String]) -> [Stray]? {
        let st = Git.status(root: root, ignored: false)
        guard st.ok else { return nil }
        let open = conflicts(root: root, st.entries.filter { $0.kind == .conflicted }, swapped: run.op == "rebase")
        let again = open.isEmpty ? nil : merged(root, run), left = again.flatMap { blobs(root, $0.tree, open.map(\.path)) }
        func plain(_ d: Data, _ marks: Int) -> [Data] {     // what stands behind the marks differs from time to time
            d.split(separator: 10, omittingEmptySubsequences: false).map { l in
                let l = l.last == 13 ? l.dropLast() : l, m = l.prefix(marks)
                return Data(m.count == marks && "<|>".utf8.contains(m.first!) && m.allSatisfy { $0 == m.first } ? m : l)
            }
        }
        let touched = open.filter { c in
            switch c.state {
            case .settled, .unreadable: return true
            case .whole: return handMade(root: root, c.path) != false
            case .parts:
                guard let id = left?[c.path], let now = FileManager.default.contents(atPath: root + "/" + c.path) else { return true }
                let was = Git.run(["cat-file", "blob", id], in: root, timeout: 10)
                return !was.ok || plain(was.out, c.marks) != plain(now, c.marks)
            }
        }.map(\.path)
        return (touched + settled).compactMap { p in
            let s = size(root + "/" + p)
            return s == 0 ? nil : Stray(path: p, stamp: s, isStaged: false, stays: false)
        }
    }

    /// Why a test copy leaves this one alone: going on or stopping rewrites files, and one of them is an account's.
    private static func refusal(root: String, gitDir: String, run: MergeRun) -> String? {
        guard !AppCopy.isInstalled else { return nil }
        func names(_ a: [String]) -> [String] { Git.fields(Git.run(["diff", "--name-only", "--no-renames", "-z"] + a, in: root, timeout: 20).out) }
        var all = Set(names(["HEAD"]) + names([target(run, gitDir)]))
        if run.op == "rebase" { all.formUnion(names(["HEAD", run.id])) } else if run.op != "merge" {
            let todo = ((try? String(contentsOfFile: gitDir + "/sequencer/todo", encoding: .utf8)) ?? "").split(separator: "\n").compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) }
            for c in Set(todo + [run.step]) where !c.isEmpty { all.formUnion(names([c + "^", c])) }
        }
        return all.lazy.compactMap { RealData.refusal(.changeFile, at: root + "/" + $0) }.first
    }
    private static func few(_ n: [String]) -> String {
        let s = n.map { ($0 as NSString).lastPathComponent }
        return s.count == 1 ? s[0] : s.prefix(3).joined(separator: ", ") + (s.count > 3 ? " and \(s.count - 3) more" : "")
    }

    // MARK: Finishing, stopping

    enum Finish: Equatable {
        /// It went well, or stopped at a rebase's next commit.
        case done
        case no(String)
        /// These are staged and aren't the merge's: they would go along. Nothing was done yet.
        case alsoStaged([String])
    }

    /// Hands every settled file to git and finishes. `seen`: the files as the page showed them; `whole`: the choices for
    /// those without lines to choose between, carried out only here; `also`: what else is staged and may go along.
    static func finish(root: String, gitDir: String, run: MergeRun, seen: [ConflictFile], whole: [String: MergeChoice], also: Set<String> = [], task: ShipTask) -> Finish {
        guard let at = MergeRun.now(gitDir) else { return .no("Nothing is being merged any more.") }
        guard at == run else { return .no("The \(run.op) has moved on since. Look again.") }
        let op = run.op, swapped = op == "rebase"
        if op != "merge", let why = refusal(root: root, gitDir: gitDir, run: run) { return .no(why) }
        let now = Git.status(root: root, ignored: false)
        guard now.ok else { return .no("git didn’t answer. The repository may be busy.") }
        // All of them are looked at before the first one is touched.
        var add: [String] = [], drop: [String] = [], take: [(side: String, path: String)] = []
        for c in conflicts(root: root, now.entries.filter { $0.kind == .conflicted }, swapped: swapped) {
            let name = (c.path as NSString).lastPathComponent
            switch c.state {
            case .settled:
                guard seen.contains(where: { $0.path == c.path && $0.stamp == c.stamp }) else { return .no("\(name) changed just now. Look again.") }
                add.append(c.path)
            case .parts: return .no("\(name) still holds both versions.")
            case .unreadable(let why): return .no("\(name): \(why)")
            case .whole:
                guard let w = whole[c.path], w.keep != .both else { return .no("Choose for \(name) first.") }
                guard w.stamp == c.stamp else { return .no("\(name) was edited after you chose. Look at it, and choose again.") }
                let ours = (w.keep == .mine) != swapped
                switch c.xy {
                case "DD": drop.append(c.path)
                case "UD", "AU": if ours { add.append(c.path) } else { drop.append(c.path) }
                case "DU", "UA": if ours { drop.append(c.path) } else { add.append(c.path) }
                default: take.append((ours ? "--ours" : "--theirs", c.path))
                }
            }
        }
        // Git leaves the one version there is in the folder; if it has gone, it can't be kept.
        for p in add {
            var st = stat()
            guard lstat(root + "/" + p, &st) == 0 else { return .no("\((p as NSString).lastPathComponent) is no longer in the folder.") }
            if st.st_mode & S_IFMT == S_IFDIR { return .no("\((p as NSString).lastPathComponent) is a folder now. Settle it in a shell.") }
        }
        for p in drop + take.map(\.path) { if let why = RealData.refusal(.changeFile, at: root + "/" + p) { return .no(why) } }
        // What was staged by hand goes into the same commit; the page doesn't show it, so it is named first. Without
        // git's own merge to compare with, that can't be told.
        if merged(root, run) != nil {
            guard let s = strays(root: root, gitDir: gitDir, run: run) else { return .no("git didn’t answer. The repository may be busy.") }
            let more = s.own.filter { $0.isStaged && !also.contains($0.path) }.map(\.path)
            if !more.isEmpty { return .alsoStaged(more) }
        }
        for p in take.map(\.path) { if let why = Git.inTheWay(root: root, p) { return .no(why) } }
        for t in take {
            let r = keeping(root + "/" + t.path, stamp: nil, about: "take a side", kept: Locked(nil)) { ShipGit.run(["-c", "submodule.recurse=false", "checkout", t.side, "--", t.path], in: root) }
            guard r.ok else { return .no(ProcRunner.reason(r, fallback: "git couldn’t take that version.")) }
            add.append(t.path)
        }
        // A version git doesn't have, or may not have, goes to the Trash, not away.
        for p in drop where size(root + "/" + p) != 0 && handMade(root: root, p) != false {
            do { _ = try TurnChanges.trash(root + "/" + p) } catch { return .no("\((p as NSString).lastPathComponent) couldn’t be moved to the Trash.") }
        }
        if !drop.isEmpty {
            let r = ShipGit.run(["rm", "-q", "--ignore-unmatch", "--"] + drop, in: root)
            guard r.ok else { return .no(ProcRunner.reason(r, fallback: "git couldn’t remove the file.")) }
        }
        if !add.isEmpty {
            let r = Git.stage(root: root, paths: add)
            guard r.ok else { return .no(ProcRunner.reason(r, fallback: "git couldn’t stage the files.")) }
        }
        let r = ShipGit.run(op == "merge" ? ["commit", "--no-edit"] : [op, "--continue"], in: root, timeout: 120, task: task)
        if r.ok { return .done }
        guard let left = MergeRun.now(gitDir) else { return .no("The \(op) is over, but git reported a problem on the way (\(ProcRunner.reason(r, fallback: "it didn’t say which"))). Look at the history before you go on.") }
        if left != run, Git.status(root: root, ignored: false).entries.contains(where: { $0.kind == .conflicted }) { return .done }   // the next commit's conflicts
        return .no(task.isCancelled ? "It was stopped." : ProcRunner.reason(r, fallback: "git couldn’t finish it."))
    }

    struct Abandoned {
        /// Nil when it was stopped.
        var why: String?
        /// The person's own changes that are still there, and those kept aside.
        var stayed: [String] = [], aside: [String] = []
        var log: UndoLog?
    }

    /// Stops the merge that was asked about, and no other. What was settled so far and the person's own changes are copied
    /// first; those in files the merge doesn't touch are back at once, the others
    /// (`named` in the question) can be put back from the copy.
    static func abandon(root: String, gitDir: String, run: MergeRun, named: Set<String>) -> Abandoned {
        guard let at = MergeRun.now(gitDir) else { return Abandoned(why: "Nothing is being merged any more.") }
        guard at.isSame(as: run) else { return Abandoned(why: "This is another \(at.op) than the one you were asked about, so nothing was stopped. Look again.") }
        if let why = refusal(root: root, gitDir: gitDir, run: at) { return Abandoned(why: why) }
        guard let look = strays(root: root, gitDir: gitDir, run: at), let hand = handWork(root: root, run: at, settled: look.settled) else { return Abandoned(why: "git didn’t answer. The repository may be busy.") }
        var own = look.own
        let new = own.filter { !$0.stays && !named.contains($0.path) }.map(\.path)
        guard new.isEmpty else { return Abandoned(why: "\(few(new)) changed since you were asked and would be lost, so nothing was stopped. Look again.") }
        own += hand.filter { h in !own.contains { $0.path == h.path } }
        var log: UndoLog?
        if !own.isEmpty {
            log = UndoLog(about: "stop " + run.op)
            guard let log else { return Abandoned(why: "\(AppName.shown) couldn’t keep copies of your own changes, so nothing was stopped.") }
            func undo() { own.forEach { log.drop(root + "/" + $0.path) }; log.close() }
            for s in own where !log.willReplace(root + "/" + s.path, leaving: nil, trash: false) {
                undo()
                return Abandoned(why: "\(AppName.shown) couldn’t keep a copy of \(few([s.path])), so nothing was stopped.")
            }
            if let s = own.first(where: { size(root + "/" + $0.path) != $0.stamp }) { undo(); return Abandoned(why: "\(few([s.path])) changed just now, so nothing was stopped. Look again.") }
        }
        // Git won't stop over a file in the way, nor a merge over one that was staged and then changed again. Their copies
        // are safe by now, and come back if it doesn't stop after all.
        for s in own where s.isInTheWay { unlink(root + "/" + s.path) }
        if run.op != "rebase" { for s in own where s.isBoth { _ = Git.discard(root: root, paths: [s.path]) } }
        let r = ShipGit.run(["-c", "submodule.recurse=false", run.op, "--abort"], in: root, timeout: 60)
        var out = Abandoned(why: r.ok ? nil : ProcRunner.reason(r, fallback: "git couldn’t stop it."))
        guard let log else { return out }
        for s in own {
            let full = root + "/" + s.path
            if let now = TurnChanges.digest(full), now == log.keptDigest(full) { log.drop(full); out.stayed.append(s.path) }       // nothing happened to it
            else if s.stays || !r.ok, log.bringBack(full) { out.stayed.append(s.path) }
            else { log.settle(full); out.aside.append(s.path) }
        }
        log.close()
        if !out.aside.isEmpty { out.log = log }
        return out
    }
}
