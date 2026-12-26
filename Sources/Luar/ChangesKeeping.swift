import Foundation

// No press here may lose somebody's work. git takes the old file away before it writes the new one, and a filter that
// fails (Git LFS, git-crypt), a version it can't fetch, a full disk or a Stop then leaves nothing, or an empty file. So
// whatever rewrites a file goes through `keeping`: a copy first, and the copy goes only once the file has been read and
// is what it was. What is staged and stands nowhere else is remembered the same way (`StagedAside`).

extension ChangesWork {
    static func no(_ why: String) -> Git.Output { Git.Output(status: 1, out: Data(), err: Data(why.utf8), timedOut: false) }
    static let since = " changed since you were asked, so it stays as it is."

    /// Does `work` to one file, its copy kept in `kept` to be put back. If it fails, the file is as it was, or the reason
    /// says where the copy is. `stamp`: what the file was on the page (`size`); nil for whatever it is now.
    static func keeping(_ full: String, stamp: Int?, about: String, kept: Locked<UndoLog?>, _ work: () -> Git.Output) -> Git.Output {
        let name = (full as NSString).lastPathComponent
        if let why = RealData.refusal(.changeFile, at: full) { return no(why) }
        var st = stat()
        if lstat(full, &st) == 0, st.st_mode & S_IFMT != S_IFREG, st.st_mode & S_IFMT != S_IFLNK { return no("\(name) isn’t a file any more, so nothing was done.") }
        let was = stamp ?? size(full), cant = "\(AppName.shown) couldn’t keep a copy of \(name), so it stays as it is."
        guard let log = UndoLog(about: about) else { return no(cant) }
        guard log.willReplace(full, leaving: nil, trash: false) else { log.drop(full); log.close(); return no(cant) }
        // After the copy: what was copied is what was asked about.
        guard size(full) == was else { log.drop(full); log.close(); return no(name + since) }
        let r = work()
        guard r.ok else {
            if log.restore(full) { log.close(); return r }
            return no(ProcRunner.reason(r, fallback: "git failed.") + " \(name) couldn’t be written back. What it was is kept \(log.place(full)).")
        }
        log.settle(full)
        kept.set(log)
        return r
    }

    /// Puts a file back to its staged or committed version, if it is still the one that was on the page.
    static func discard(root: String, path: String, stamp: Int, kept: Locked<UndoLog?>) -> Git.Output {
        keeping(root + "/" + path, stamp: stamp, about: "discard", kept: kept) { Git.discard(root: root, paths: [path]) }
    }
    static func discard(root: String, _ f: ChangesFile, kept: Locked<UndoLog?>) -> Git.Output { discard(root: root, path: f.path, stamp: f.size, kept: kept) }

    /// Takes one part out of a file. git writes the whole file for it, through the repository's filters.
    static func discardPart(root: String, path: String, hunk: Data, kept: Locked<UndoLog?>) -> Git.Output {
        keeping(root + "/" + path, stamp: nil, about: "discard a part", kept: kept) { Git.apply(root: root, path: path, hunk: hunk, action: .discard) }
    }
    /// The part back again: the very file, if nobody touched it since; else git puts the part in, if the lines around it
    /// are still there.
    static func putPartBack(root: String, path: String, hunk: Data, _ log: UndoLog?) -> Git.Output {
        if let r = log?.putBack() {
            if r.restored > 0 { return Git.Output(status: 0, out: Data(), err: Data(), timedOut: false) }
            if r.changed.isEmpty { return no(r.refused ?? r.failure) }
        }
        return keeping(root + "/" + path, stamp: nil, about: "put a part back", kept: Locked(nil)) {
            Git.run(["apply", "--whitespace=nowarn", "-"], in: root, timeout: 20, input: Git.hunkPatch(path: path, hunk: hunk))
        }
    }

    // MARK: Staged versions

    /// Stages or unstages (`work`), and remembers in `kept` the staged versions that are gone with it: with lines neither
    /// the last commit nor the folder has.
    static func restaging(root: String, _ paths: [String], kept: Locked<StagedAside?>, _ work: () -> Git.Output) -> Git.Output {
        let was = StagedAside.read(root: root, paths)
        let r = work()
        if r.ok, let was { kept.set(was.lost(root: root)) }
        return r
    }
}

/// Staged versions that a press replaced. git keeps their contents for two weeks at least; this knows their names.
struct StagedAside: Equatable {
    struct Item: Equatable { var path: String, mode: String, oid: String }
    var items: [Item]
    /// What was staged for them right after the press: anything else since, and they stay as they are.
    private var after: [String: String] = [:]
    var names: [String] { items.map { ($0.path as NSString).lastPathComponent } }
    private init(_ items: [Item]) { self.items = items }

    /// The files whose staged version is neither the committed one nor the one in the folder. Nil: none.
    static func read(root: String, _ paths: [String]) -> StagedAside? {
        guard !paths.isEmpty else { return nil }
        let want = Set(paths)
        let r = Git.run(["status", "--porcelain=v2", "-z", "--untracked-files=no", "--no-renames", "--ignore-submodules=dirty"] + (paths.count > 200 ? [] : ["--"] + paths), in: root, timeout: 20)
        guard r.ok else { return nil }
        let items = Git.parseStatus(r.out).entries.compactMap { e -> Item? in
            guard e.kind != .conflicted, !e.isRepo, want.contains(e.path), e.xy.count == 2, !e.xy.contains("."), e.modes.count > 1, e.oids.count > 1, e.oids[1].contains(where: { $0 != "0" }) else { return nil }
            return Item(path: e.path, mode: e.modes[1], oid: e.oids[1])
        }
        return items.isEmpty ? nil : StagedAside(items)
    }

    /// Those of which something is nowhere else now.
    func lost(root: String) -> StagedAside? {
        let now = Self.staged(root: root, items.map(\.path))
        var s = StagedAside(items.filter { i in
            guard now[i.path] != "\(i.mode) \(i.oid)" else { return false }
            func blob(_ id: String) -> Data? { let r = Git.run(["cat-file", "blob", id], in: root, timeout: 10); return r.ok ? r.out : nil }
            guard let was = blob(i.oid), was.count < 4 << 20, !was.prefix(8000).contains(0) else { return true }
            var there = Set<Data>()
            func add(_ d: Data?) { for l in (d ?? Data()).split(separator: 10) { there.insert(Data(l.last == 13 ? l.dropLast() : l)) } }
            add(blob("HEAD:" + i.path)); add(FileManager.default.contents(atPath: root + "/" + i.path))
            if let id = now[i.path]?.split(separator: " ").last { add(blob(String(id))) }
            return was.split(separator: 10).contains { !there.contains(Data($0.last == 13 ? $0.dropLast() : $0)) }
        })
        s.after = now
        return s.items.isEmpty ? nil : s
    }

    /// Stages them again as they were.
    func putBack(root: String) -> Git.Output {
        let now = Self.staged(root: root, items.map(\.path))
        if let i = items.first(where: { now[$0.path] != after[$0.path] }) { return ChangesWork.no("\((i.path as NSString).lastPathComponent) was staged again since, so it stays as it is.") }
        return Git.run(["update-index", "-z", "--index-info"], in: root, timeout: 20, input: Data(items.map { "\($0.mode) \($0.oid)\t\($0.path)\0" }.joined().utf8))
    }
    private static func staged(root: String, _ paths: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for l in Git.fields(Git.run(["ls-files", "-s", "-z"] + (paths.count > 200 ? [] : ["--"] + paths), in: root, timeout: 20).out) {
            let p = l.split(separator: "\t", maxSplits: 1).map(String.init), f = p[0].split(separator: " ")
            if p.count == 2, f.count == 3 { out[p[1]] = "\(f[0]) \(f[1])" }
        }
        return out
    }
}
