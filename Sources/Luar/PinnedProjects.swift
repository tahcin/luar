import AppKit

// T5 (spec 9c.5): pinned projects.
//
// A pinned project stays in the sidebar with or without open sessions, above the unpinned ones, so a session
// can be started there straight away (its row opens the T3 project home sheet). Pins are folder paths in
// Luar's own UserDefaults (`sidebarPinnedProjects`), never in Claude's files, and belong to no account.
//
// Cost (9b.6, 9b.8): one small string array read once at launch; nothing runs at idle. Whether a pinned folder
// still exists is a stat per pin, run off the main thread (a folder on an unplugged volume can't stall a
// frame) when the pins change and when the window becomes key; the sidebar redraws only if an answer changed.
// The sidebar shows no git state for pinned rows, so a pin adds no watchers and no git reads.

@MainActor
enum PinnedProjects {
    /// Posted after pins are added, removed or relocated, and when a folder's existence changes.
    static let didChange = Notification.Name("LuarPinnedProjectsChanged")
    private static let key = "sidebarPinnedProjects"

    /// Pinned folders, oldest pin first (the sidebar orders them by its own drag order).
    private(set) static var paths: [String] = UserDefaults.standard.stringArray(forKey: key) ?? []
    private static var pinnedSet = Set(paths)
    /// Pinned folders found missing by the last existence check.
    private(set) static var missing: Set<String> = []
    private static var checking = false
    private static var recheck = false

    /// The key a folder is pinned under: the sidebar's project key (a worktree belongs to its repository), with
    /// no trailing slash. Matches `ProjectGroup.key` for sessions started there. Only for a pin action: the
    /// project key may ask GitWorktree to probe an unknown folder.
    static func normalize(_ path: String) -> String { GitWorktree.projectKey(for: trimmed(path)) }

    /// `~` expanded, no trailing slash. Pure string work: safe for every row of a list.
    private static func trimmed(_ path: String) -> String {
        guard path.hasPrefix("~") || path.hasSuffix("/") else { return path }   // nearly every one, for every row
        var p = (path as NSString).expandingTildeInPath
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// Whether `path` (a project key, or a folder as typed) is pinned. Never touches the disk or git.
    static func isPinned(_ path: String) -> Bool {
        guard !pinnedSet.isEmpty else { return false }
        return pinnedSet.contains(path) || pinnedSet.contains(trimmed(path))
    }
    static func isMissing(_ path: String) -> Bool { missing.contains(path) }

    static func pin(_ path: String) {
        let p = normalize(path)
        guard !p.isEmpty, !pinnedSet.contains(p) else { return }
        paths.append(p)
        save()
        refreshExistence()
    }

    static func unpin(_ path: String) {
        let p = pinnedSet.contains(path) ? path : trimmed(path)
        guard pinnedSet.contains(p) else { return }
        paths.removeAll { $0 == p }
        missing.remove(p)
        save()
    }

    @discardableResult
    static func toggle(_ path: String) -> Bool {
        if isPinned(path) { unpin(path); return false }
        pin(path)
        return true
    }

    /// The person did it (the project's page, its menu, ⌘K): the sidebar shows it in the same moment, wherever the pointer is.
    /// Unpinned, it goes to its place under Projects also when nothing else keeps it there; "Remove from sidebar" takes it away.
    /// One whose folder is gone stands there too, and says so, but isn't kept for good (`StayBook`).
    static func byHand(_ path: String, _ on: Bool, _ wc: MainWindowController?) {
        if on { pin(path) } else {
            if Look.paper, isPinned(path), !EarlierBook.shared.holds(path) {
                if isMissing(path) { EarlierFolders.isMissed(path); StayBook.shared.keep(path) } else { EarlierBook.shared.add([.init(path: path)]) }
            }
            unpin(path)
        }
        wc?.desk?.arranged()
    }

    /// "Locate…": the pin moves to `new` in the same place. If `new` is already pinned, the old pin just goes.
    static func relocate(_ old: String, to new: String) {
        let n = normalize(new)
        guard let i = paths.firstIndex(of: old), !n.isEmpty else { return }
        if pinnedSet.contains(n) { paths.remove(at: i) } else { paths[i] = n }
        missing.remove(old)
        save()
        refreshExistence()
    }

    /// Re-checks which pinned folders exist, off the main thread. Posts `didChange` only when the answer changed.
    static func refreshExistence() {
        guard !paths.isEmpty else {
            if !missing.isEmpty { missing = []; post() }
            return
        }
        guard !checking else { recheck = true; return }
        checking = true
        let list = paths
        DispatchQueue.global(qos: .utility).async {
            var gone = Set<String>()
            for p in list {
                var dir: ObjCBool = false
                if !FileManager.default.fileExists(atPath: p, isDirectory: &dir) || !dir.boolValue { gone.insert(p) }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    checking = false
                    let now = gone.intersection(pinnedSet)
                    if now != missing { missing = now; post() }
                    if recheck { recheck = false; refreshExistence() }
                }
            }
        }
    }

    private static func save() {
        pinnedSet = Set(paths)
        UserDefaults.standard.set(paths, forKey: key)
        post()
    }

    private static func post() { NotificationCenter.default.post(name: didChange, object: nil) }

    /// The nearest folder above a missing one that still exists: where "Locate…" opens.
    nonisolated static func nearestExisting(_ path: String) -> URL {
        var url = URL(fileURLWithPath: path)
        while url.path != "/" {
            url.deleteLastPathComponent()
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return URL(fileURLWithPath: NSHomeDirectory())
    }
}
