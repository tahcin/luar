import AppKit
import os

// What the person decided about earlier sessions, in our own settings and nowhere else: which projects stand in the
// sidebar without a session of their own, which earlier sessions are hidden, what was left out of the sheet, and where
// Claude keeps sessions besides its usual places. Names are with the other session names (SidebarNames). Nothing of
// Claude's is touched by any of it.
//
// `EarlierFolders` knows which folders belong together and which are gone. It looks at a folder only where macOS doesn't
// ask about it, or has said yes already; the others are told apart by their paths.

@MainActor final class EarlierBook {
    static let shared = EarlierBook()
    /// Posted on the main thread, also when a folder turns out to be somewhere else.
    static let didChange = Notification.Name("LuarEarlierBookChanged")
    private static let key = "earlier.book"

    /// A project that was brought in. `also`: other folders of the same repository, whose sessions stand with it.
    struct Project: Codable, Equatable {
        var path: String, also: [String] = []
        init(path: String, also: [String] = []) { self.path = path; self.also = also }
        init(from d: any Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            path = try c.decode(String.self, forKey: .path)
            also = (try? c.decodeIfPresent([String].self, forKey: .also)) ?? []
        }
    }
    struct Kept: Codable, Equatable {
        var projects: [Project] = []
        /// Hidden from Earlier, the last one first.
        var hidden: [String] = []
        /// Projects left out of the sheet once: not ticked again by themselves.
        var decided: [String] = []
        /// When the sheet was last open. Folders Claude has been in since are new.
        var looked: Date?
        /// Config folders of Claude's that somebody showed us.
        var folders: [String] = []
        /// Places macOS lets us look into: it asked, and the answer was yes.
        var allowed: [String] = []
        /// Sessions that ran in here, the last one first: not news from elsewhere.
        var mine: [String] = []
        /// When a project's page was last left.
        var seen: [String: Date] = [:]

        init() {}
        /// Each thing by itself: what another version wrote or didn't write yet never costs anybody the rest.
        init(from d: any Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            func get<T: Decodable>(_ k: CodingKeys, _ else: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? `else` }
            projects = get(.projects, []); hidden = get(.hidden, []); decided = get(.decided, [])
            looked = (try? c.decodeIfPresent(Date.self, forKey: .looked)) ?? nil
            folders = get(.folders, []); allowed = get(.allowed, []); mine = get(.mine, []); seen = get(.seen, [:])
        }
    }
    private(set) var kept: Kept
    /// Another number whenever something was decided.
    private(set) var turn = 0
    private let store: UserDefaults

    init(store: UserDefaults = .standard) {
        self.store = store
        kept = store.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } ?? Kept()
        index()
    }

    // MARK: Asked often

    private(set) var paths: [String] = []
    private var hiddenSet = Set<String>(), mineSet = Set<String>(), homes: [String: String] = [:]
    private func index() {
        paths = kept.projects.map(\.path)
        hiddenSet = Set(kept.hidden); mineSet = Set(kept.mine)
        homes = [:]
        for p in kept.projects { for a in p.also { homes[a] = p.path } }
    }
    func isHidden(_ id: String) -> Bool { hiddenSet.contains(id) }
    func ranHere(_ id: String) -> Bool { mineSet.contains(id) }
    func holds(_ path: String) -> Bool { paths.contains(path) }

    /// The project an earlier session in `cwd` stands with. `standing`: every project in the sidebar now.
    func home(of cwd: String, standing: Set<String>) -> String {
        if standing.contains(cwd) { return cwd }
        if let p = homes[cwd], standing.contains(p) { return p }
        let key = EarlierFolders.key(cwd)
        if standing.contains(key) { return key }
        if let p = homes[key], standing.contains(p) { return p }
        if let r = EarlierFolders.root(of: cwd) {
            if standing.contains(r) { return r }
            if let p = standing.filter({ EarlierFolders.root(of: $0) == r }).min(by: { $0.count < $1.count }) { return p }
        }
        return key
    }

    // MARK: Changing it

    func change(_ body: (inout Kept) -> Void) {
        var k = kept
        body(&k)
        guard k != kept else { return }
        kept = k
        turn += 1
        index()
        if let d = try? JSONEncoder().encode(k) { store.set(d, forKey: Self.key) }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func add(_ list: [Project]) {
        change { k in
            for p in list {
                if let i = k.projects.firstIndex(where: { $0.path == p.path }) { k.projects[i].also = Array(Set(k.projects[i].also + p.also)).sorted() } else { k.projects.append(p) }
                k.decided.removeAll { $0 == p.path }
            }
        }
    }
    /// "Remove from sidebar". It can be brought in again.
    func remove(_ path: String) { change { k in k.projects.removeAll { $0.path == path } } }

    func hide(_ ids: [String]) { change { k in k.hidden = ids + k.hidden.filter { !ids.contains($0) } } }
    func unhide(_ ids: [String]) { change { k in k.hidden.removeAll { ids.contains($0) } } }

    /// Sessions open here: said again and again, so it only writes when one is new.
    func ran(_ ids: [String]) {
        let new = ids.filter { !mineSet.contains($0) }
        guard !new.isEmpty else { return }
        change { k in k.mine = Array((new + k.mine).prefix(800)) }
    }
    func left(_ project: String, _ now: Date = Date()) { change { k in k.seen[project] = now } }

    /// "Locate…": the project is somewhere else now. Its sessions still say the old folder, which stands with the new one.
    func moved(_ old: String, to new: String) {
        guard old != new else { return }
        change { k in
            let was = k.projects.first { $0.path == old }, there = k.projects.first { $0.path == new }
            guard was != nil || there != nil || !k.projects.contains(where: { $0.also.contains(old) }) else { return }
            let also = Set((was?.also ?? []) + (there?.also ?? []) + [old]).subtracting([new]).sorted()
            let at = k.projects.firstIndex { $0.path == old } ?? k.projects.count
            k.projects.removeAll { $0.path == old || $0.path == new }
            k.projects.insert(Project(path: new, also: also), at: min(at, k.projects.count))
            if let s = k.seen.removeValue(forKey: old) { k.seen[new] = s }
        }
    }
    func allow(_ place: String) { change { k in if !k.allowed.contains(place) { k.allowed.append(place) } } }
    func refuse(_ place: String) { change { k in k.allowed.removeAll { $0 == place } } }
}

// MARK: - Folders

enum EarlierFolders {
    struct Fact: Equatable, Sendable {
        /// The repository's own folder: a worktree and a folder inside it have the same one. nil: none, or not known.
        var root: String?
        /// nil: nobody may look.
        var gone: Bool?
        /// The folder its project is known by: the repository's own for a worktree, as the sidebar has it.
        var key: String?
    }
    private static let facts = OSAllocatedUnfairLock(initialState: [String: Fact]())
    private static let open = OSAllocatedUnfairLock(initialState: Set<String>())   // guarded places we may look into

    static func fact(_ cwd: String) -> Fact? { facts.withLock { $0[cwd] } }
    static func root(of cwd: String) -> String? { fact(cwd)?.root }
    static func isGone(_ cwd: String) -> Bool { fact(cwd)?.gone == true }

    /// Whether looking at this folder makes macOS ask. Told from the path alone.
    static func mayLook(_ path: String) -> Bool {
        guard let place = FolderPlace.of(path) else { return true }
        return open.withLock { $0.contains(place) }
    }
    static func mayLook(into places: Set<String>) { open.withLock { $0 = places } }

    /// The project of a folder, without touching one that macOS guards: then only what the path says.
    static func key(_ cwd: String) -> String {
        if let k = fact(cwd)?.key { return k }
        let p = plain(cwd)
        return mayLook(cwd) ? GitWorktree.projectKey(for: p) : p
    }
    /// Claude Code's own worktrees lie inside the project, ours beside it ("harbor-worktrees/luar-1226"): told from the path.
    static func plain(_ cwd: String) -> String {
        let p = inside(cwd)
        guard let r = p.range(of: "-worktrees/"), r.lowerBound > p.startIndex, p[..<r.lowerBound].last != "/" else { return p }
        let rest = p[r.upperBound...]
        return String(p[..<r.lowerBound]) + (rest.firstIndex(of: "/").map { String(rest[$0...]) } ?? "")
    }
    private static func inside(_ cwd: String) -> String {
        guard let r = cwd.range(of: "/.claude/worktrees/") else { return cwd }
        return String(cwd[..<r.lowerBound])
    }

    /// Off the main thread. Looks once at each folder nobody guards, and again at the ones that were gone.
    static func look(_ cwds: Set<String>, home: String = NSHomeDirectory()) {
        let known = facts.withLock { $0 }
        for c in cwds where known[c]?.gone != false && c.hasPrefix("/") {
            guard mayLook(c) else { if known[c] == nil { facts.withLock { $0[c] = Fact() } }; continue }
            var isDir: ObjCBool = false
            let there = FileManager.default.fileExists(atPath: c, isDirectory: &isDir) && isDir.boolValue
            var f = Fact(root: there ? root(c, home) : nil, gone: !there)
            // a worktree that has been removed keeps what its path says
            f.key = there ? GitWorktree.readWorktree(containing: c).map { $0.repo + GitWorktree.clean(c).dropFirst($0.path.count) } ?? inside(c) : plain(c)
            facts.withLock { $0[c] = f }
        }
    }
    /// Somebody else has looked, and it isn't there.
    static func isMissed(_ path: String) { facts.withLock { $0[path] = Fact(gone: true, key: path) } }
    static func forget(_ cwds: [String]) { facts.withLock { f in for c in cwds { f[c] = nil } } }

    /// Up to the `.git`. A home folder that is itself a repository (somebody's dotfiles) holds no projects together.
    private static func root(_ c: String, _ home: String) -> String? {
        var d = GitWorktree.clean(c)
        while d.count > 1, d != home {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: d + "/.git", isDirectory: &isDir) {
                return isDir.boolValue ? d : GitWorktree.readWorktree(containing: d)?.repo ?? d
            }
            d = (d as NSString).deletingLastPathComponent
        }
        return nil
    }
}
