import CryptoKit
import Foundation

// G5 / R-1: what changed in a session's folder during a turn, whoever changed it. Claude Code's file history only
// has its edit tools; a shell command, a script, a formatter or another session leaves no copy there. This file
// notes the folder's state when a turn starts and when it ends, and keeps the contents an undo needs.
//
// How. Each folder (the repository's top level, or a small folder without git) has a private git directory in
// ~/Library/Caches/Mochi/turns/<hash>, whose index describes the folder as Mochi last saw it. A "step" asks git
// what differs from that index, stores the new contents as blobs in the private directory, notes "path: before →
// after" in steps.jsonl and moves the index on. Sessions mark steps as their turn's start or end, so a turn's
// changes are the steps between its marks put together, however many sessions share the folder.
//
// The user's repository is only ever read: its index is copied once as a starting point (so files git already has
// aren't stored again), and nothing is written to its objects, refs, index, stash, hooks or config. Contents are
// raw bytes: the private directory turns off line-ending conversion, filters (LFS) and fsmonitor.
//
// Never copied: ignored files and files that look like they hold secrets (`isSecret`), files over `perFile`, and
// whatever doesn't fit in `perRoot`. Those are watched by size and time only ("loose"): the page lists them as
// changed and says why they can't be restored. Not looked into at all: ignored folders (node_modules), nested
// repositories and submodules, folders without git that are large or broad (home, Desktop).
//
// Cost: nothing while idle (steps run on status changes only). A step is two git scans of the folder at utility
// priority, off the main thread; nothing waits for it. If Claude changes a file before the start step has read it,
// the file's modification time says so and it is listed as not restorable rather than restored wrongly.
// Disk: `perRoot` per folder, `total` over all, folders unused for `keepDays` go.

enum TurnSnapshots {
    static let perFile: Int64 = 4 << 20
    static let perRoot: Int64 = 24 << 20
    static let total: Int64 = 48 << 20
    static let keepDays: Double = 14
    /// More changed files than this in one step (a branch switch, an install): counted, not listed.
    nonisolated(unsafe) static var maxChanges = 4000
    private static let maxIgnored = 1000
    private static let maxSteps = 200
    /// A folder without git is covered up to this many files and bytes.
    private static let plainFiles = 2000
    private static let plainBytes: Int64 = 24 << 20

    // MARK: Model

    /// Why there is no copy of a file.
    enum Why: String, Codable {
        case secret, ignored, big, full, unreadable, odd, unknown, raced

        var text: String {
            switch self {
            case .secret: return "may hold secrets, so \(AppName.shown) doesn’t copy it"
            case .ignored: return "ignored by git, so \(AppName.shown) doesn’t copy it"
            case .big: return "larger than 4 MB, so \(AppName.shown) doesn’t copy it"
            case .full: return "didn’t fit in the space \(AppName.shown) keeps for copies"
            case .unreadable: return "\(AppName.shown) couldn't read it"
            case .odd: return "a kind of file \(AppName.shown) doesn’t copy"
            case .unknown: return "\(AppName.shown) has no copy from before the turn"
            case .raced: return "changed before \(AppName.shown) had copied it"
            }
        }
    }

    /// One state of a file: a stored copy (`oid`), or only its size and time (`why` says why).
    struct Version: Codable, Equatable {
        var mode = "100644"
        var oid: String?
        var size: Int64?
        var stamp: Double?
        var why: Why?

        func same(as o: Version) -> Bool {
            if let a = oid, let b = o.oid { return a == b }
            return oid == nil && o.oid == nil && size == o.size && stamp == o.stamp
        }
    }

    /// A file between two states; nil means it didn't exist. `touched`: the file's own times when it was read.
    struct Change: Codable, Equatable {
        var path: String
        var before: Version?
        var after: Version?
        var touched: Double?
    }

    struct Mark: Codable, Equatable {
        var session: String
        var transcript: String?
        var start: Bool
        var at: Double
        /// An end noted later than the turn's (Mochi wasn't running when it ended).
        var late: Bool? = nil
    }

    struct Step: Codable, Equatable {
        var id: Int
        var from: Double
        var to: Double
        var marks: [Mark]
        var head: String?
        var changes: [Change] = []
        /// Nested repositories and submodules, which aren't looked into.
        var nested: [String] = []
        /// The first look at the folder: nothing to compare with.
        var seeded: Bool? = nil
        /// More files changed than are listed.
        var overflow: Int? = nil
        /// The step couldn't be taken; the next one covers its changes.
        var problem: String? = nil
    }

    struct Store: Equatable {
        /// The folder covered: a repository's top level, or a plain folder.
        var root: String
        /// Mochi's private directory for it.
        var dir: String
        /// The user's git directory; nil outside git.
        var userGit: String?
        var git: String { dir + "/git" }
        var isRepo: Bool { userGit != nil }
    }

    // MARK: Where

    /// Tests point this at their scratch folder.
    nonisolated(unsafe) static var baseOverride: String?

    static var base: String {
        if let baseOverride { return baseOverride }
        // Only the installed app keeps them in the person's caches; every other copy in its own support folder.
        return (AppCopy.isInstalled ? Paths.caches : Paths.support).appendingPathComponent("turns").path
    }

    /// The store for a session's folder, or why it can't have one.
    static func store(for folder: String) -> (store: Store?, problem: String?) {
        guard Git.isInstalled else { return (nil, "Git isn't installed, and \(AppName.shown) needs it to compare the folder.") }
        let repo = Git.repo(containing: folder)
        guard let r = realpath(repo?.root ?? folder, nil) else { return (nil, "The session's folder is gone.") }
        defer { free(r) }
        let root = String(cString: r)
        let home = realpath(Paths.home.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? Paths.home.path   // a home folder may be a link
        let broad = root == "/" || root == home || home.hasPrefix(root + "/")
            || (repo == nil && (["Desktop", "Documents", "Downloads", "Library"].contains { root == home + "/" + $0 } || root.hasPrefix(home + "/Library/")))
        if broad { return (nil, "“\((root as NSString).lastPathComponent)” is too broad a folder for \(AppName.shown) to compare.") }
        let hash = SHA256.hash(data: Data(root.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        return (Store(root: root, dir: base + "/" + hash, userGit: repo?.gitDir), nil)
    }

    // MARK: Turn starts and ends

    private static let lock = NSLock()
    nonisolated(unsafe) private static var queues: [String: DispatchQueue] = [:]
    nonisolated(unsafe) private static var waiting: [String: [Mark]] = [:]
    nonisolated(unsafe) private static var restUntil: [String: Date] = [:]
    @MainActor private static var open = Set<String>()
    /// Finds each mark's folder, in the order they came.
    private static let route = DispatchQueue(label: "mochi.turns.route", qos: .utility)

    /// One step at a time per folder; folders don't wait for each other.
    private static func queue(_ store: Store) -> DispatchQueue {
        lock.lock()
        defer { lock.unlock() }
        if let q = queues[store.dir] { return q }
        let q = DispatchQueue(label: "mochi.turns", qos: .utility)
        queues[store.dir] = q
        return q
    }

    /// SessionStore: a session's status changed. Going to work starts a turn (or goes on with one after a
    /// question); going idle ends it. Waiting on an answer is neither. Returns at once.
    @MainActor
    static func statusChanged(session: String, transcript: String?, folder: String, working: Bool, idle: Bool, at: Date?) {
        if working { guard open.insert(session).inserted else { return } }
        else if idle { guard open.remove(session) != nil else { return } }
        else { return }
        let mark = Mark(session: session, transcript: transcript, start: working, at: min(at ?? Date(), Date()).timeIntervalSince1970)
        route.async {
            guard let s = store(for: folder).store else { return }
            lock.lock()
            let first = waiting[s.dir] == nil
            waiting[s.dir, default: []].append(mark)
            lock.unlock()
            // Marks that arrive before the step runs share it.
            guard first else { return }
            queue(s).async {
                lock.lock()
                let marks = waiting.removeValue(forKey: s.dir) ?? []
                lock.unlock()
                _ = takeStep(s, marks: marks)
            }
        }
    }

    // MARK: Private git

    private static let settings = ["-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false", "-c", "core.hooksPath=/dev/null",
                                   "-c", "core.fsync=none", "-c", "core.looseCompression=1", "-c", "core.splitIndex=false",
                                   "-c", "core.autocrlf=false", "-c", "core.safecrlf=false", "-c", "gc.auto=0"]

    private static func git(_ s: Store, _ args: [String], input: Data? = nil, timeout: TimeInterval = 30) -> Git.Output {
        Git.run(settings + ["--literal-pathspecs", "--git-dir=" + s.git, "--work-tree=" + s.root] + args, in: s.root, timeout: timeout, input: input)
    }

    /// Makes the private directory when it's missing and keeps its ignore rules those of the repository.
    /// Returns nil when ready (`seeded`: the index is new), else what went wrong.
    private static func prepare(_ s: Store, seeded: inout Bool) -> String? {
        let fm = FileManager.default
        if !fm.fileExists(atPath: s.git + "/HEAD") {
            try? fm.removeItem(atPath: s.dir)
            guard (try? fm.createDirectory(atPath: s.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil
            else { return "\(AppName.shown) couldn’t make its folder for copies." }
            // Only this user can read the copies; and they stay out of Time Machine.
            chmod(base, 0o700)
            var u = URL(fileURLWithPath: s.dir)
            var v = URLResourceValues()
            v.isExcludedFromBackup = true
            try? u.setResourceValues(v)
            var format = "sha1"
            if s.isRepo {
                let r = Git.run(["rev-parse", "--show-object-format"], in: s.root, timeout: 5)
                if r.ok, r.text.contains("sha256") { format = "sha256" }
            }
            let r = Git.run(["init", "-q", "--bare", "--template=", "--object-format=" + format, s.git], in: s.dir, timeout: 10)
            guard r.ok else { return "Git couldn’t start a private copy." }
            try? fm.createDirectory(atPath: s.git + "/info", withIntermediateDirectories: true)
            try? Data("* -text -eol -crlf -ident -filter -working-tree-encoding\n".utf8).write(to: URL(fileURLWithPath: s.git + "/info/attributes"))
            try? Data(s.root.utf8).write(to: URL(fileURLWithPath: s.dir + "/root"))
        }
        var exclude = Data()
        if s.isRepo {
            let p = Git.run(["rev-parse", "--git-path", "info/exclude"], in: s.root, timeout: 5).text.trimmingCharacters(in: .newlines)
            exclude = fm.contents(atPath: p.hasPrefix("/") ? p : s.root + "/" + p) ?? Data()
            // An ignore file set for this repository only (the user's global one applies by itself).
            let own = Git.run(["config", "--local", "--type=path", "--get", "core.excludesFile"], in: s.root, timeout: 5)
            if own.ok, let more = fm.contents(atPath: own.text.trimmingCharacters(in: .newlines)) { exclude += Data("\n".utf8) + more }
        } else {
            exclude = Data(plainSkips.joined(separator: "\n").utf8)
        }
        let at = s.git + "/info/exclude"
        if fm.contents(atPath: at) != exclude { try? exclude.write(to: URL(fileURLWithPath: at)) }

        // A git that was stopped half way leaves its lock: only this queue uses the directory.
        unlink(s.git + "/index.lock")
        if !fm.fileExists(atPath: s.git + "/index") {
            seeded = true
            try? fm.removeItem(atPath: s.dir + "/loose.json")
            if !seedIndex(s) { return "Git couldn’t read this repository’s index." }
        }
        return nil
    }

    /// Folders skipped where there's no .gitignore to ask.
    private static let plainSkips = ["node_modules/", ".build/", "build/", "dist/", "target/", "DerivedData/", ".venv/", "venv/", "__pycache__/",
                                     ".next/", ".cache/", "Pods/", ".gradle/", ".DS_Store"]

    /// Starts from the repository's own index: files it already has unchanged need no copy. Its times come along,
    /// which is how git tells a file changed in the same instant.
    private static func seedIndex(_ s: Store) -> Bool {
        let fm = FileManager.default
        let mine = s.git + "/index"
        unlink(mine)
        guard let user = s.userGit, fm.fileExists(atPath: user + "/index") else { return true }
        guard (try? fm.copyItem(atPath: user + "/index", toPath: mine)) != nil else { return false }
        // A split index keeps most of itself in another file.
        for n in (try? fm.contentsOfDirectory(atPath: user)) ?? [] where n.hasPrefix("sharedindex.") {
            if !fm.fileExists(atPath: s.git + "/" + n) { try? fm.copyItem(atPath: user + "/" + n, toPath: s.git + "/" + n) }
        }
        let ok = git(s, ["ls-files", "--", "\u{1}none"]).ok
        if !ok { unlink(mine) }
        return ok
    }

    // MARK: A step

    private struct Stat {
        var mode: mode_t, size: Int64, mtime: Double, touched: Double
        var isLink: Bool { mode & S_IFMT == S_IFLNK }
        var isFile: Bool { mode & S_IFMT == S_IFREG }
        var isDir: Bool { mode & S_IFMT == S_IFDIR }

        init?(_ path: String) {
            var st = stat()
            guard lstat(path, &st) == 0 else { return nil }
            mode = st.st_mode
            size = Int64(st.st_size)
            func t(_ x: timespec) -> Double { Double(x.tv_sec) + Double(x.tv_nsec) / 1e9 }
            mtime = t(st.st_mtimespec)
            touched = max(mtime, t(st.st_ctimespec))
        }
    }

    private static let slow = "Comparing the folder took too long (it’s very large, or the Mac was busy)."

    /// Looks at the folder now, notes what differs from the last look and takes copies. On the store's queue.
    @discardableResult
    private static func takeStep(_ s: Store, marks: [Mark]) -> Step {
        let from = Date().timeIntervalSince1970
        var old = steps(s)
        var step = Step(id: (old.last?.id ?? 0) + 1, from: from, to: from, marks: marks, head: head(s))
        func finish(_ problem: String?) -> Step {
            step.problem = problem
            step.to = Date().timeIntervalSince1970
            append(step, to: s)
            return step
        }
        lock.lock()
        let rest = restUntil[s.dir].map { $0 > Date() } ?? false
        lock.unlock()
        if rest { return finish(slow) }
        if !s.isRepo, let why = tooLargeWithoutGit(s.root) { return finish(why) }
        var seeded = false
        if let why = prepare(s, seeded: &seeded) { return finish(why) }
        if seeded { step.seeded = true; old = [] }

        var late = false
        guard var seen = scan(s, timedOut: &late) else {
            guard late else {
                unlink(s.git + "/index")   // unreadable: the next step starts over
                return finish("Git couldn’t compare the folder.")
            }
            // Don't try this folder again for a while: a scan that slow would only burn time on each turn.
            lock.lock()
            restUntil[s.dir] = Date().addingTimeInterval(900)
            lock.unlock()
            return finish(slow)
        }
        if seen.paths.count > maxChanges {
            // Start over from the repository's index, which already knows a new branch's files.
            step.overflow = seen.paths.count
            step.seeded = true
            seeded = true
            unlink(s.git + "/index")
            guard s.isRepo, seedIndex(s), let again = scan(s, timedOut: &late) else { return finish("Too many files changed at once.") }
            seen = again
            saveLoose([:], s)
        }
        step.nested = seen.nested

        var loose = seeded ? [:] : loadLoose(s)
        // Files that became ignored since they were copied stop being copied.
        if !seeded, seen.paths.contains(where: { ($0 as NSString).lastPathComponent == ".gitignore" }) {
            let r = git(s, ["ls-files", "-c", "-i", "-z", "--exclude-standard"])
            let mine = r.ok ? Git.fields(r.out) : []
            if !mine.isEmpty, mine.count <= maxChanges {
                let theirs = s.isRepo ? Set(Git.fields(Git.run(["--literal-pathspecs", "ls-files", "-z", "--"] + mine.prefix(500), in: s.root).out)) : []
                for p in mine.prefix(500) where !theirs.contains(p) { seen.paths.insert(p); seen.ignored.insert(p) }
            }
        }
        // Loose files that settled: gone, or back to what the index has.
        let gone = loose.keys.filter { !seen.paths.contains($0) && !seen.ignored.contains($0) }
        let asked = seen.paths.union(gone)
        guard let known = entries(s, asked) else { return finish("Git couldn’t list the folder’s files.") }

        // What each path is now, and which contents to store.
        var now: [String: Version?] = [:]
        var stats: [String: Stat] = [:]
        var store: [(path: String, st: Stat)] = []
        for p in asked.union(seen.ignored) {
            let full = s.root + "/" + p
            guard let st = Stat(full) else { now[p] = .some(nil); continue }
            if st.isDir { if known[p]?.mode == "160000" { step.nested.append(p) } else { now[p] = .some(nil) }; continue }
            guard st.isFile || st.isLink else { continue }
            // Its folder is ignored now: no longer followed.
            if gone.contains(p), known[p] == nil { loose[p] = nil; continue }
            stats[p] = st
            func note(_ why: Why) { now[p] = Version(mode: mode(st), oid: nil, size: st.size, stamp: st.touched, why: why) }
            if seen.ignored.contains(p) { note(.ignored) }
            else if gone.contains(p), let k = known[p] { now[p] = k }
            else if isSecret(p) { note(.secret) }
            else if p.contains("\n") { note(.odd) }
            else if st.isLink { store.append((p, st)) }
            else if st.size > perFile { note(.big) }
            else if access(full, R_OK) != 0 { note(.unreadable) }
            else { store.append((p, st)) }
        }
        // Small files first, so one large asset doesn't cost many sources their copy.
        var room = perRoot - objectBytes(s)
        if !store.isEmpty, room < perRoot / 4 { trim(s, hard: true); room = perRoot - objectBytes(s) }
        store.sort { ($0.st.size, $0.path) < ($1.st.size, $1.path) }
        var fits: [(path: String, st: Stat)] = []
        for f in store {
            let cost = max(f.st.size, 4096)
            if cost > room { now[f.path] = Version(mode: mode(f.st), oid: nil, size: f.st.size, stamp: f.st.touched, why: .full); continue }
            room -= cost
            fits.append(f)
        }
        let oids = hash(s, fits)
        for f in fits {
            if let oid = oids[f.path] { now[f.path] = Version(mode: mode(f.st), oid: oid, size: f.st.size, stamp: nil, why: nil) }
            else if Stat(s.root + "/" + f.path) == nil { now[f.path] = .some(nil) }
            else { now[f.path] = Version(mode: mode(f.st), oid: nil, size: f.st.size, stamp: f.st.touched, why: .unreadable) }
        }

        // What changed since the last look. On the first look nothing can be compared, but a file changed after a
        // turn began is that turn's (or someone's during it): listed without a copy.
        let since = marks.filter(\.start).map(\.at).min() ?? .infinity
        var lines = Data()
        let zero = String(repeating: "0", count: (oids.values.first ?? known.values.compactMap(\.oid).first ?? "").count == 64 ? 64 : 40)
        for (p, after) in now.sorted(by: { $0.key < $1.key }) {
            let before = loose[p] ?? known[p]
            var differs = before != nil || after != nil
            if let a = before, let b = after { differs = !a.same(as: b) }
            if differs {
                if !seeded { step.changes.append(Change(path: p, before: before, after: after, touched: stats[p]?.touched)) }
                else if let t = stats[p]?.touched, t >= since, after?.why != .ignored {
                    step.changes.append(Change(path: p, before: Version(oid: nil, why: .unknown), after: after, touched: t))
                }
            }
            if let v = after, v.oid == nil { loose[p] = v } else { loose[p] = nil }
            if let v = after, let oid = v.oid {
                if known[p].map({ $0.oid != oid || $0.mode != v.mode }) ?? true { lines += Data("\(v.mode) \(oid)\t\(p)\0".utf8) }
            } else if known[p] != nil, after == nil || after?.why == .ignored {
                lines = Data("0 \(zero)\t\(p)\0".utf8) + lines   // removals first: a file may have become a folder
            }
        }
        // The note goes to disk before the index moves on: stopped in between, the next step sees the same changes.
        let done = finish(nil)
        saveLoose(loose, s)
        if !lines.isEmpty, !git(s, ["update-index", "--replace", "-z", "--index-info"], input: lines).ok {
            unlink(s.git + "/index")   // the next step starts over
        } else {
            // Notes the files' times, so the next scan doesn't read them again. Status 1: some differ already.
            _ = git(s, ["update-index", "-q", "--refresh"])
        }
        trim(s, hard: false)
        return done
    }

    private static func mode(_ st: Stat) -> String { st.isLink ? "120000" : st.mode & 0o100 != 0 ? "100755" : "100644" }

    private struct Scan { var paths = Set<String>(); var ignored = Set<String>(); var nested: [String] = [] }

    /// Files that differ from the private index or aren't in it, and ignored files (not ignored folders).
    private static func scan(_ s: Store, timedOut: inout Bool) -> Scan? {
        var out = Scan()
        var args = ["ls-files", "-z", "-t", "-m", "-d", "--exclude-standard"]
        // Someone who hides untracked files (a home folder kept in git) means it.
        let hides = s.isRepo && Git.run(["config", "status.showUntrackedFiles"], in: s.root, timeout: 5).text.trimmingCharacters(in: .whitespacesAndNewlines) == "no"
        if !hides { args.append("-o") }
        let r = git(s, args, timeout: 20)
        guard r.ok else { timedOut = r.timedOut; return nil }
        for f in Git.fields(r.out) where f.count > 2 {
            let p = String(f.dropFirst(2))
            if p.hasSuffix("/") { out.nested.append(String(p.dropLast())); continue }
            // A name that isn't UTF-8 can't be followed by path.
            if p.contains("\u{FFFD}") { continue }
            out.paths.insert(p)
        }
        guard !hides else { return out }
        let i = git(s, ["ls-files", "-z", "-o", "-i", "--exclude-standard", "--directory"], timeout: 20)
        if i.ok {
            for p in Git.fields(i.out) where !p.hasSuffix("/") && !p.hasSuffix(".DS_Store") && !p.contains("\u{FFFD}") {
                if out.ignored.count >= maxIgnored { break }
                out.ignored.insert(p)
            }
        }
        return out
    }

    /// The private index's entries for these paths.
    private static func entries(_ s: Store, _ paths: Set<String>) -> [String: Version]? {
        guard !paths.isEmpty else { return [:] }
        var args = ["ls-files", "-s", "--debug", "-z"]
        if paths.count <= 100 { args += ["--"] + paths }
        let r = git(s, args)
        guard r.ok else { return nil }
        var out: [String: Version] = [:]
        r.out.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            // "<mode> <oid> <stage>\t<path>\0" then five lines of details, the last with "size: <n>".
            var i = 0
            let n = raw.count
            while i < n {
                guard let z = raw[i...].firstIndex(of: 0), let tab = raw[i..<z].firstIndex(of: 9) else { return }
                let head = String(decoding: raw[i..<tab], as: UTF8.self).split(separator: " ")
                var j = z + 1, size: Int64?
                for line in 0..<5 {
                    guard let nl = raw[j...].firstIndex(of: 10) else { break }
                    if line == 4 {
                        size = String(decoding: raw[j..<nl], as: UTF8.self).split(whereSeparator: { $0 == " " || $0 == "\t" }).dropFirst().first.flatMap { Int64($0) }
                    }
                    j = nl + 1
                }
                let path = String(decoding: raw[(tab + 1)..<z], as: UTF8.self)
                if head.count == 3, paths.contains(path) {
                    // Unmerged: no single version was there.
                    out[path] = head[2] == "0" ? Version(mode: String(head[0]), oid: String(head[1]), size: size) : Version(oid: nil, why: .unknown)
                }
                i = j
            }
        }
        return out
    }

    /// Stores the files' contents; a file that vanished or can't be read is left out.
    private static func hash(_ s: Store, _ files: [(path: String, st: Stat)]) -> [String: String] {
        var out: [String: String] = [:]
        for f in files where f.st.isLink {
            guard let to = try? FileManager.default.destinationOfSymbolicLink(atPath: s.root + "/" + f.path) else { continue }
            let r = git(s, ["hash-object", "-w", "--no-filters", "--stdin"], input: Data(to.utf8))
            if r.ok { out[f.path] = r.text.trimmingCharacters(in: .newlines) }
        }
        var rest = files.filter { !$0.st.isLink }.map(\.path)[...]
        var tries = 0
        while !rest.isEmpty, tries < 20 {
            tries += 1
            let r = git(s, ["hash-object", "-w", "--no-filters", "--stdin-paths"], input: Data(rest.map { "./" + $0 + "\n" }.joined().utf8), timeout: 60)
            let got = r.text.split(separator: "\n")
            for (p, oid) in zip(rest, got) { out[p] = String(oid) }
            if r.ok { break }
            if r.timedOut { break }
            rest = rest.dropFirst(got.count + 1)   // git stops at the first file it can't read
        }
        return out
    }

    /// A folder without git has no index to compare with cheaply and no ignore rules, so only small ones are covered.
    private static func tooLargeWithoutGit(_ root: String) -> String? {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        guard let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: keys) else { return "\(AppName.shown) can’t read this folder." }
        let skips = Set(plainSkips.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 } + [".git"])
        var files = 0, bytes: Int64 = 0
        for case let u as URL in walk {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true {
                // Nested repositories aren't looked into either.
                if skips.contains(u.lastPathComponent) || FileManager.default.fileExists(atPath: u.path + "/.git") { walk.skipDescendants() }
                files += 1
            } else {
                files += 1
                let n = Int64(v?.fileSize ?? 0)
                if n <= perFile { bytes += n }
            }
            if files > plainFiles || bytes > plainBytes { return "This folder is too large to watch." }
        }
        return nil
    }

    /// Names that usually hold keys or passwords. Checked even where git tracks them.
    static func isSecret(_ path: String) -> Bool {
        let n = (path as NSString).lastPathComponent.lowercased()
        if n == ".env" || n.hasPrefix(".env.") || n.hasSuffix(".env") {
            return ![".example", ".sample", ".template", ".dist"].contains { n.hasSuffix($0) }
        }
        if [".netrc", ".npmrc", ".pypirc", ".pgpass", ".htpasswd", ".git-credentials", ".dockercfg", ".envrc", ".dev.vars", "credentials", "secrets"].contains(n) { return true }
        if ["pem", "key", "p8", "p12", "pfx", "jks", "keystore", "kdbx", "ppk", "tfstate"].contains((n as NSString).pathExtension) { return true }
        if ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains(where: { n.hasPrefix($0) }) { return true }
        let data = ["json", "yml", "yaml", "toml", "ini", "txt", "xml", "plist", "properties", "tfvars"].contains((n as NSString).pathExtension)
        return data && ["credential", "secret", "service-account", "service_account", "serviceaccount"].contains { n.contains($0) } || n.hasSuffix(".tfvars")
    }

    // MARK: On disk

    private static func head(_ s: Store) -> String? {
        guard let g = s.userGit, let t = try? String(contentsOfFile: g + "/HEAD", encoding: .utf8) else { return nil }
        let h = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return h.hasPrefix("ref: refs/heads/") ? String(h.dropFirst("ref: refs/heads/".count)) : String(h.prefix(9))
    }

    private static func steps(_ s: Store) -> [Step] {
        guard let d = FileManager.default.contents(atPath: s.dir + "/steps.jsonl") else { return [] }
        let dec = JSONDecoder()
        return d.split(separator: 10).compactMap { try? dec.decode(Step.self, from: Data($0)) }
    }

    private static func append(_ step: Step, to s: Store) {
        guard var d = try? JSONEncoder().encode(step) else { return }
        d.append(10)
        let path = s.dir + "/steps.jsonl"
        try? FileManager.default.createDirectory(atPath: s.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let fh = FileHandle(forWritingAtPath: path) {
            defer { try? fh.close() }
            _ = try? fh.seekToEnd()
            try? fh.write(contentsOf: d)
        } else {
            FileManager.default.createFile(atPath: path, contents: d, attributes: [.posixPermissions: 0o600])
        }
    }

    private static func loadLoose(_ s: Store) -> [String: Version] {
        FileManager.default.contents(atPath: s.dir + "/loose.json").flatMap { try? JSONDecoder().decode([String: Version].self, from: $0) } ?? [:]
    }

    private static func saveLoose(_ l: [String: Version], _ s: Store) {
        try? JSONEncoder().encode(l).write(to: URL(fileURLWithPath: s.dir + "/loose.json"), options: .atomic)
    }

    /// The stored copies' names and disk use.
    private static func objects(_ s: Store) -> [(oid: String, path: String, bytes: Int64)] {
        let fm = FileManager.default
        var out: [(String, String, Int64)] = []
        for d in (try? fm.contentsOfDirectory(atPath: s.git + "/objects")) ?? [] where d.count == 2 {
            for f in (try? fm.contentsOfDirectory(atPath: s.git + "/objects/" + d)) ?? [] {
                let p = s.git + "/objects/" + d + "/" + f
                var st = stat()
                if lstat(p, &st) == 0 { out.append((d + f, p, Int64(st.st_blocks) * 512)) }
            }
        }
        return out
    }

    private static func objectBytes(_ s: Store) -> Int64 { objects(s).reduce(0) { $0 + $1.bytes } }

    /// Forgets old steps and the copies only they needed: past 200 steps or a week, or (`hard`) as many as it takes
    /// to have room again. A turn whose start is forgotten says so on the page.
    private static func trim(_ s: Store, hard: Bool) {
        var all = steps(s)
        let week = Date().timeIntervalSince1970 - 7 * 86400
        let keep = Array(all.suffix(maxSteps).filter { $0.to > week })
        guard hard || all.count > maxSteps + 50 || keep.count < all.count / 2 else { sweep(s); return }
        all = keep
        let r = git(s, ["ls-files", "-s", "-z"])
        guard r.ok else { return }
        var held = Set<String>()
        for f in Git.fields(r.out) { let c = f.split(separator: " ", maxSplits: 2); if c.count == 3 { held.insert(String(c[1])) } }
        let files = objects(s)
        func needed(_ st: [Step]) -> Set<String> {
            held.union(st.flatMap { $0.changes.flatMap { [$0.before?.oid, $0.after?.oid].compactMap { $0 } } })
        }
        var want = needed(all)
        while hard, !all.isEmpty, files.reduce(Int64(0), { want.contains($1.oid) ? $0 + $1.bytes : $0 }) > perRoot / 2 {
            all = Array(all.dropFirst(max(1, all.count / 4)))
            want = needed(all)
        }
        let enc = JSONEncoder()
        let text = all.compactMap { try? enc.encode($0) }.reduce(into: Data()) { $0 += $1; $0.append(10) }
        guard (try? text.write(to: URL(fileURLWithPath: s.dir + "/steps.jsonl"), options: .atomic)) != nil else { return }
        for f in files where !want.contains(f.oid) { unlink(f.path) }
        sweep(s)
    }

    nonisolated(unsafe) private static var lastSweep = Date.distantPast

    /// Once a day, after a step: folders not used for a while go, then the oldest until the rest fit in `total`.
    static func sweep(_ current: Store? = nil) {
        lock.lock()
        let due = Date().timeIntervalSince(lastSweep) > 86400
        if due { lastSweep = Date() }
        lock.unlock()
        guard due else { return }
        let fm = FileManager.default
        var dirs: [(path: String, used: Date, bytes: Int64)] = []
        for n in (try? fm.contentsOfDirectory(atPath: base)) ?? [] where n.count == 20 {
            let p = base + "/" + n
            let used = (try? fm.attributesOfItem(atPath: p + "/steps.jsonl"))?[.modificationDate] as? Date ?? .distantPast
            dirs.append((p, used, SupportFolder.sizeBytes(URL(fileURLWithPath: p))))
        }
        dirs.sort { $0.used > $1.used }
        var sum: Int64 = 0
        for d in dirs {
            sum += d.bytes
            guard d.path != current?.dir, sum > total || Date().timeIntervalSince(d.used) > keepDays * 86400 else { continue }
            let s = Store(root: "", dir: d.path, userGit: nil)
            queue(s).async { try? fm.removeItem(atPath: d.path) }
        }
    }

    // MARK: Asking about a turn

    struct Report {
        var store: Store?
        var changes: [Change] = []
        /// The turn's end was seen, so `after` is the state then.
        var ended = false
        var startSeen = false
        /// Why the folder wasn't compared, as the beginning of a sentence: what follows from it is said where it is shown
        /// (`Turn.said`, `Turn.notUndone`).
        var unwatched: String?
        /// What isn't covered, in words for the page.
        var notes: [String] = []
        /// Other sessions that worked in the folder, latest first: transcript paths.
        var others: [String] = []
    }

    private static func cause(_ problem: String) -> String { problem.hasSuffix(".") ? String(problem.dropLast()) : problem }

    /// What changed in `folder` during the session's turn that began at `startedAt`. `idle`: Claude isn't working,
    /// so a turn whose end was missed gets a step now. Waits for a step in progress: never call it on main.
    static func report(session: String, transcript: String, folder: String, startedAt: Date, idle: Bool) -> Report {
        var out = Report()
        let found = store(for: folder)
        guard let s = found.store else { out.unwatched = found.problem.map(cause); return out }
        out.store = s
        let t0 = startedAt.timeIntervalSince1970
        route.sync {}   // an end noted a moment ago is on its way to the store's queue
        queue(s).sync {
            var all = steps(s)
            // The status can be a moment ahead of the transcript.
            func starts(_ st: Step) -> Bool { st.marks.contains { $0.start && $0.session == session && $0.at >= t0 - 3 } }
            // Not the turn before, when this prompt came right after it.
            let past = all.lastIndex { $0.marks.contains { !$0.start && $0.session == session && $0.at < t0 } } ?? 0
            guard let first = all[past...].firstIndex(where: starts), all[first].from <= t0 + 60 else {
                out.unwatched = "\(AppName.shown) wasn’t watching when this turn began"
                return
            }
            if let why = all[first].problem {
                out.unwatched = cause(why)
                return
            }
            out.startSeen = true
            func ends(_ st: Step) -> Bool { st.marks.contains { !$0.start && $0.session == session } }
            // A step can hold a start after the end it also marks (a new turn right away): the last end counts.
            var last = all.lastIndex { ends($0) }.flatMap { $0 >= first ? $0 : nil }
            if idle, last.map({ i in
                (all[i].problem != nil && !all[i].marks.contains { $0.late == true }) || all[(i + 1)...].contains(where: starts)
            }) ?? true {
                let late = Mark(session: session, transcript: transcript, start: false, at: Date().timeIntervalSince1970, late: true)
                let st = takeStep(s, marks: [late])
                if st.problem == nil {
                    all = steps(s)
                    last = all.lastIndex { $0.id == st.id }
                }
            }
            guard let last, last >= first else { return }
            out.ended = true
            let range = all[first...last]
            if range.last?.marks.contains(where: { $0.session == session && $0.late == true }) == true {
                out.notes.append("\(AppName.shown) didn’t see this turn end, so files changed after it may be listed too.")
            }
            compose(range, first: all[first], startedAt: t0, into: &out)
            // Everyone else seen in the folder lately; whether they changed the same files is in their transcripts.
            var seen = Set<String>()
            for m in all.flatMap(\.marks).reversed() where m.session != session { if let t = m.transcript, seen.insert(t).inserted { out.others.append(t) } }
        }
        return out
    }

    private static func compose(_ range: ArraySlice<Step>, first: Step, startedAt t0: Double, into out: inout Report) {
        var order: [String] = []
        var by: [String: Change] = [:]
        for st in range {
            for c in st.changes {
                if st.id == first.id {
                    // The start step's own changes came before the turn, except those made while it was being taken.
                    guard let t = c.touched, t >= t0 else { continue }
                    var raced = c
                    raced.before = c.before.map { Version(mode: $0.mode, oid: nil, size: $0.size, stamp: $0.stamp, why: $0.why ?? .raced) }
                        ?? Version(oid: nil, why: .raced)
                    by[c.path] = raced
                    order.append(c.path)
                } else if var b = by[c.path] {
                    b.after = c.after
                    b.touched = c.touched
                    by[c.path] = b
                } else {
                    by[c.path] = c
                    order.append(c.path)
                }
            }
        }
        out.changes = order.compactMap { by[$0] }.filter { c in
            if c.before == nil, c.after == nil { return false }
            if let a = c.before, let b = c.after { return !a.same(as: b) }
            return true
        }
        if let n = range.compactMap(\.overflow).max() {
            out.notes.append("\(n) files changed at once (a branch switch or an install), so they aren’t listed or undone.")
        }
        if range.dropFirst().contains(where: { $0.seeded == true && $0.overflow == nil }) {
            out.notes.append("\(AppName.shown)'s copies were cleared during the turn, so some changes may not be listed or undone.")
        }
        let heads = range.compactMap(\.head)
        if let a = heads.first, let b = heads.last, a != b {
            out.notes.append("The branch went from \(a) to \(b) during the turn. Undo puts files back, not the branch or its commits.")
        }
        let nested = Array(Set(range.flatMap(\.nested))).sorted()
        if !nested.isEmpty {
            let names = nested.prefix(3).joined(separator: ", ") + (nested.count > 3 ? " and \(nested.count - 3) more" : "")
            out.notes.append("Changes by shell commands inside \(names) aren’t covered: \(nested.count == 1 ? "it's a repository of its own" : "they're repositories of their own").")
        }
    }

    // MARK: Contents

    /// The pre-turn copy of one file.
    struct Copy: Equatable {
        var store: Store
        var path: String
        var version: Version
    }

    /// Which of these copies can really be read back (path → why not). Contents Mochi stored are its own; the rest
    /// are the repository's, where a filter such as LFS means the bytes on disk were something else.
    static func missing(_ copies: [Copy]) -> [String: String] {
        guard let s = copies.first?.store else { return [:] }
        var out: [String: String] = [:]
        let theirs = copies.filter { c in c.version.oid.map { !has(s, $0) } ?? true }
        guard !theirs.isEmpty else { return [:] }
        guard s.isRepo else { return Dictionary(theirs.map { ($0.path, "\(AppName.shown)'s copy is gone") }, uniquingKeysWith: { a, _ in a }) }
        let r = Git.run(["cat-file", "--batch-check"], in: s.root, input: Data(theirs.map { ($0.version.oid ?? "none") + "\n" }.joined().utf8))
        let lines = r.text.split(separator: "\n")
        let attrs = Git.fields(Git.run(["check-attr", "-z", "--stdin", "filter"], in: s.root, input: Data(theirs.map { $0.path + "\0" }.joined().utf8)).out)
        var filtered = Set<String>()
        for i in stride(from: 0, to: attrs.count - 2, by: 3) where !["unspecified", "unset"].contains(attrs[i + 2]) { filtered.insert(attrs[i]) }
        for (i, c) in theirs.enumerated() {
            if i >= lines.count || !lines[i].contains(" blob ") { out[c.path] = "the repository no longer has its earlier contents" }
            else if filtered.contains(c.path) { out[c.path] = "git keeps it through a filter (such as LFS), so its earlier contents aren’t here" }
        }
        return out
    }

    private static func has(_ s: Store, _ oid: String) -> Bool {
        access(s.git + "/objects/" + oid.prefix(2) + "/" + oid.dropFirst(2), R_OK) == 0
    }

    /// The file's bytes before the turn, or nil when they can't be had exactly.
    static func data(_ c: Copy) -> Data? {
        guard let oid = c.version.oid else { return nil }
        if has(c.store, oid) {
            let r = git(c.store, ["cat-file", "blob", oid])
            return r.ok ? r.out : nil
        }
        guard c.store.isRepo, missing([c]).isEmpty else { return nil }
        // Line endings as git would check them out; the size on disk then says whether that's what was there.
        let r = Git.run(["cat-file", "--filters", "--path=" + c.path, oid], in: c.store.root)
        guard r.ok else { return nil }
        if let size = c.version.size, size != Int64(r.out.count) & 0xFFFF_FFFF { return nil }
        return r.out
    }

    /// The path is as `v` has it (nil: not there).
    static func matches(_ full: String, _ v: Version?) -> Bool {
        guard let st = Stat(full), !st.isDir else { return v == nil }
        guard let v else { return false }
        guard let oid = v.oid else { return st.size == v.size && st.touched == v.stamp }
        if let size = v.size, size != st.size { return false }
        let data: Data?
        if st.isLink { data = (try? FileManager.default.destinationOfSymbolicLink(atPath: full)).map { Data($0.utf8) } }
        else { data = try? Data(contentsOf: URL(fileURLWithPath: full), options: .mappedIfSafe) }
        guard let data else { return false }
        return blobId(data, length: oid.count) == oid
    }

    /// git's name for a blob.
    static func blobId(_ data: Data, length: Int) -> String {
        let head = Data("blob \(data.count)\0".utf8)
        func hex<D: Sequence>(_ d: D) -> String where D.Element == UInt8 { d.map { String(format: "%02x", $0) }.joined() }
        if length == 64 { var h = SHA256(); h.update(data: head); h.update(data: data); return hex(h.finalize()) }
        var h = Insecure.SHA1()
        h.update(data: head)
        h.update(data: data)
        return hex(h.finalize())
    }

    // MARK: Tests

    /// The headless checks (TurnSelfTest) take steps in order, without a session.
    static func stepNow(_ folder: String, marks: [Mark]) -> Step? {
        guard let s = store(for: folder).store else { return nil }
        return queue(s).sync { takeStep(s, marks: marks) }
    }
}
