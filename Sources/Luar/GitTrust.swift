import CryptoKit
import Foundation

/// Whether git may look into a folder by itself.
///
/// A project can bring programs along for git to run: its `.git/config` may name one that watches files or filters them,
/// and `git status` starts it. A clone doesn't bring that file, a folder out of a zip or a shared disk does. Claude Code
/// asks before it works in a folder; the app doesn't run git there any earlier. So a page looks on its own only
///
/// - where Claude Code has the person's "yes" for the folder or one above it, in any account, or
/// - where the person pressed "Look now", or the app made the folder for them.
///
/// Filters of a project's own (git-crypt sets them up that way) are named and asked about even then, once for each set of
/// them. What the app always leaves out, whoever says yes, stands in `Git.guarded`.
enum GitTrust {
    /// Only the running app asks. Checks and pictures work in folders of their own.
    nonisolated(unsafe) static var isOn = false

    enum Wait: Equatable {
        /// Nobody said yes to the folder yet.
        case trust
        /// Its own settings have git run these. `mark` stands for exactly them: a press allows what was shown and no more.
        case filter([String], mark: String)

        var title: String { self == .trust ? "Git waits here" : "Git would run a program here" }
        var text: String {
            switch self {
            case .trust: return "A project can make Git run its programs. \(AppName.shown) looks once you trust the folder in Claude."
            case .filter(let f, _):
                // All of it or none: a harmless beginning must not hide the rest.
                let all = f.map { "“" + $0.unicodeScalars.map { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format ? " " : String($0) }.joined() + "”" }.joined(separator: " and ")
                return "This project’s own settings have Git run " + (all.count <= 400 ? all : "\(f.count == 1 ? "a program" : "\(f.count) programs") too long to show here. They stand in .git/config") + ". Look only if you know where the project comes from."
            }
        }
        static let button = "Look now"
    }

    /// nil: git may look.
    static func wait(_ folder: String) -> Wait? {
        guard isOn, !folder.isEmpty else { return nil }
        let real = realpath(folder)
        guard let root = root(of: real) else { return nil }     // no repository: nothing git would read
        let said = pressed.get()[root]
        var w: Wait?
        if said == nil, !isTrusted(real), !isWorktreeOfTrusted(root) { w = .trust } else {
            let own = filters(root), mark = print(own)
            if !own.isEmpty, said != mark { w = .filter(Array(Set(own.map(\.value))).sorted(), mark: mark) }
        }
        if let w { remember(folder, w) }
        return w
    }

    /// The person pressed the button under `shown`, or the app made the folder. A yes to the folder says nothing about the
    /// filters in it: nobody has seen those yet, and they are asked about next.
    static func allow(_ folder: String, _ shown: Wait = .trust) {
        let real = realpath(folder), at = root(of: real) ?? real
        var p = pressed.get()
        switch shown {
        case .trust: p[at] = p[at] ?? ""
        case .filter(_, let mark): p[at] = mark
        }
        pressed.set(p)
        if let d = try? JSONEncoder().encode(p) { try? d.write(to: store, options: .atomic) }
        DispatchQueue.main.async { MainActor.assumeIsolated { again() } }
    }

    // MARK: Where the yes comes from

    /// Tests have account files of their own.
    nonisolated(unsafe) static var accountFiles: () -> [String] = {
        let others = (try? FileManager.default.contentsOfDirectory(atPath: Paths.accountsDir.path)) ?? []
        return [Paths.home.path + "/.claude.json"] + others.filter { !$0.hasPrefix(".") }.map { Paths.accountsDir.path + "/" + $0 + "/.claude.json" }
    }
    nonisolated(unsafe) static var store: URL = Paths.support.appendingPathComponent("git-folders.json")
    private static let pressed: Locked<[String: String]> = Locked((try? Data(contentsOf: store)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:])
    private static let read = Locked<[String: (stamp: Int, folders: Set<String>)]>([:])

    private static func isTrusted(_ real: String) -> Bool {
        var all = Set<String>()
        for f in accountFiles() {
            let stamp = ChangesWork.size(f)
            if let hit = read.get()[f], hit.stamp == stamp { all.formUnion(hit.folders); continue }
            guard stamp != 0, let d = try? Data(contentsOf: URL(fileURLWithPath: f)), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            let yes = (j["projects"] as? [String: Any] ?? [:]).filter { ($0.value as? [String: Any])?["hasTrustDialogAccepted"] as? Bool == true }.keys
            let folders = Set(yes.map(realpath))
            var r = read.get(); r[f] = (stamp, folders); read.set(r)
            all.formUnion(folders)
        }
        var at = real
        while true {
            if all.contains(at) { return true }
            guard at.count > 1 else { return false }
            at = (at as NSString).deletingLastPathComponent
        }
    }
    /// A worktree reads the settings of the repository it was made from.
    private static func isWorktreeOfTrusted(_ root: String) -> Bool {
        guard let g = pointer(root), let cut = g.range(of: "/.git/worktrees/") else { return false }
        let main = String(g[..<cut.lowerBound])
        return isTrusted(main) || pressed.get()[main] != nil
    }
    /// Where a `.git` file points to.
    private static func pointer(_ root: String) -> String? {
        guard let t = try? String(contentsOfFile: root + "/.git", encoding: .utf8), t.hasPrefix("gitdir:") else { return nil }
        let p = t.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        return realpath(p.hasPrefix("/") ? p : root + "/" + p)
    }
    private static func realpath(_ p: String) -> String {
        guard let r = Darwin.realpath(p, nil) else { return (p as NSString).standardizingPath }
        defer { free(r) }
        return String(cString: r)
    }
    /// The nearest folder with a `.git`, as git looks for it.
    private static func root(of real: String) -> String? {
        var at = real, st = stat()
        while true {
            if lstat((at == "/" ? "" : at) + "/.git", &st) == 0 { return at }
            guard at.count > 1 else { return nil }
            at = (at as NSString).deletingLastPathComponent
        }
    }

    // MARK: Filters

    private static let known = Locked<[String: (stamp: Int, filters: [String: String])]>([:])
    /// The programs a repository's own settings name as filters, unless the person's own settings say the same. Also in
    /// the repositories inside it, which `git status` looks into.
    private static func filters(_ root: String) -> [(key: String, value: String)] {
        let git = pointer(root) ?? root + "/.git", common = (try? String(contentsOfFile: git + "/commondir", encoding: .utf8)).map { realpath(git + "/" + $0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? git
        let inner = inside(root, common)
        let files = [git, common, root].flatMap { [$0 + "/config", $0 + "/config.worktree"] } + inner.at.flatMap { [$0 + "/config", $0 + "/config.worktree"] }
        let stamp = (files + inner.at).reduce(0) { ($0 &* 31) &+ ChangesWork.size($1) }
        // Settings that take in other files can change without these changing, or with the branch.
        let whole = !files.contains { (try? String(contentsOfFile: $0, encoding: .utf8))?.lowercased().contains("[include") == true }
        if whole, let hit = known.get()[root], hit.stamp == stamp { return hit.filters.sorted { $0.key < $1.key } }
        var out: [String: String] = inner.all ? [:] : ["more": "programs in more repositories inside it than can be looked at"]
        for at in [root] + inner.at {
            // Reads settings and starts nothing. `--show-scope` tells the project's own from the person's.
            let r = Git.run((at == root ? [] : ["--git-dir=" + at]) + ["config", "-z", "--show-scope", "--get-regexp", "^filter\\..*\\.(clean|smudge|process)$"], in: root, timeout: 5)
            let f = r.out.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            var theirs: [String: String] = [:], mine: [String: String] = [:]
            for i in stride(from: 0, to: f.count - 1, by: 2) {
                let kv = f[i + 1].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init), v = kv.count > 1 ? kv[1] : ""
                if ["global", "system"].contains(f[i]) { mine[kv[0]] = v } else { theirs[kv[0]] = v }
            }
            for (k, v) in theirs where !v.isEmpty && mine[k] != v { out[(at == root ? "" : at + " ") + k] = v }
            if r.status > 1 || r.timedOut { out["unreadable"] = "something that can’t be read" }     // 1: there are none
        }
        if whole { var c = known.get(); c[root] = (stamp, out); known.set(c) }
        return out.sorted { $0.key < $1.key }
    }
    /// The git folders of the repositories inside, and in those: whatever `git status` would look into. That is what the
    /// index or .gitmodules names, by a `.git` folder or a `.git` file that leads anywhere, and what git keeps in `modules`.
    /// `all`: false when there are more than can be looked at.
    private static func inside(_ root: String, _ common: String) -> (at: [String], all: Bool) {
        let fm = FileManager.default
        var seen = Set<String>(), out: [String] = [], all = true
        func add(_ git: String, tree: String?, _ deep: Int) {
            guard seen.insert(git).inserted else { return }
            guard out.count < 200, deep < 8 else { all = false; return }
            out.append(git)
            modules(git + "/modules", deep + 1)
            if let tree { named(tree, git, deep + 1) }
        }
        func modules(_ dir: String, _ deep: Int) {
            guard let list = try? fm.contentsOfDirectory(atPath: dir) else { return }
            guard deep < 12 else { all = false; return }
            for n in list {
                let d = dir + "/" + n
                if fm.fileExists(atPath: d + "/HEAD") { add(realpath(d), tree: nil, deep) } else { modules(d, deep + 1) }
            }
        }
        func named(_ tree: String, _ git: String, _ deep: Int) {
            for p in paths(tree, git) {
                let sub = tree + "/" + p
                var dir: ObjCBool = false
                guard fm.fileExists(atPath: sub + "/.git", isDirectory: &dir) else { continue }
                add(dir.boolValue ? realpath(sub + "/.git") : pointer(sub) ?? sub + "/.git", tree: realpath(sub), deep)
            }
        }
        modules(common + "/modules", 0)
        named(root, pointer(root) ?? root + "/.git", 0)
        return (out, all)
    }
    private static let listed = Locked<[String: (stamp: Int, paths: [String])]>([:])
    /// The folders in a work tree that git takes for repositories of their own. The index alone can name one.
    private static func paths(_ tree: String, _ git: String) -> [String] {
        let stamp = (ChangesWork.size(git + "/index") &* 31) &+ ChangesWork.size(tree + "/.gitmodules")
        if let hit = listed.get()[tree], hit.stamp == stamp { return hit.paths }
        var p = Set(Git.run(["config", "-z", "--file", tree + "/.gitmodules", "--get-regexp", "\\.path$"], in: tree, timeout: 5).out.split(separator: 0)
            .compactMap { String(decoding: $0, as: UTF8.self).split(separator: "\n", maxSplits: 1).last.map(String.init) })
        for l in Git.fields(Git.run(["ls-files", "-s", "-z"], in: tree, timeout: 15).out) where l.hasPrefix("160000 ") {
            if let t = l.firstIndex(of: "\t") { p.insert(String(l[l.index(after: t)...])) }
        }
        var c = listed.get(); c[tree] = (stamp, Array(p)); listed.set(c)
        return Array(p)
    }
    private static func print(_ f: [(key: String, value: String)]) -> String {
        SHA256.hash(data: Data(f.map { $0.key + "=" + $0.value }.joined(separator: "\0").utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Until then

    /// The folders somebody asked about in vain. As soon as Claude Code writes a yes down, those who wait look again.
    private static let waiting = Locked<[String: Wait]>([:])
    private static func remember(_ folder: String, _ why: Wait) {
        var w = waiting.get()
        let new = w[folder] == nil
        // The first answer is kept: `again` looks for another one.
        guard new else { return }
        w[folder] = why
        waiting.set(w)
        DispatchQueue.main.async { MainActor.assumeIsolated { if watches.isEmpty { watches = accountFiles().map { PathWatch(path: $0) { MainActor.assumeIsolated { soon() } } } } } }
    }
    /// Whether git was wanted there and waits, from memory: for the commands, which would otherwise say it is no repository.
    static func isWaiting(_ folder: String) -> Bool { waiting.get()[folder] != nil }
    @MainActor private static var watches: [PathWatch] = []
    @MainActor private static var due = false
    @MainActor private static func soon() {
        guard !due else { return }
        due = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { due = false; again() } }
    }
    @MainActor private static func again() {
        let w = waiting.get()
        guard !w.isEmpty else { return }
        // Those that may be looked into now, and those with another question.
        Git.background({ Dictionary(uniqueKeysWithValues: w.compactMap { f, was in let now = wait(f); return now == was ? nil : (f, now) }) as [String: Wait?] }) { moved in
            guard !moved.isEmpty else { return }
            var left = waiting.get()
            for (f, now) in moved { left[f] = now }
            waiting.set(left)
            let free = Set(moved.keys)
            if waiting.get().isEmpty { watches = [] }
            free.forEach(Git.forgetRepo)
            observers.removeAll { $0.owner == nil }
            for o in observers where o.owner != nil { o.look(free) }
        }
    }
    private struct Observer { weak var owner: AnyObject?; let look: @MainActor (Set<String>) -> Void }
    @MainActor private static var observers: [Observer] = []
    /// `look` is called with the folders whose answer changed: git may look into them now, or something else is asked.
    @MainActor static func observe(_ owner: AnyObject, _ look: @escaping @MainActor (Set<String>) -> Void) { observers.append(Observer(owner: owner, look: look)) }

    #if !MOCHI_LEAN
    static func forgetForChecks() { pressed.set([:]); read.set([:]); known.set([:]); listed.set([:]); waiting.set([:]) }
    #endif
}
