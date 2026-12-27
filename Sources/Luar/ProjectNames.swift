import Foundation

/// The name a project was given, in New project or by "Rename", when its folder has another one: "Paper Kites" lives in
/// "Paper-Kites", because paths with spaces are a nuisance in a shell. The folder itself is never renamed: Claude keeps a
/// project's sessions under its path. Kept by folder path, follows "Locate…". Every project without a
/// name of its own goes by its folder (SessionStore.projectName, the one place that is asked). Any thread.
enum ProjectNames {
    static let didChange = Notification.Name("LuarProjectNamesChanged")
    static let key = "projects.names"
    private static let all = Locked((UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:])

    static func name(_ path: String) -> String? { all.get()[path] }

    /// What it is called without a name of its own.
    static func folder(_ path: String) -> String { let n = (path as NSString).lastPathComponent; return n.isEmpty ? path : n }

    /// A name that is the folder's own needs no keeping; an empty one gives the folder's back.
    static func named(_ typed: String, _ path: String) {
        let name = typed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        save { $0[path] = name.isEmpty || name == folder(path) ? nil : name }
    }

    static func moved(_ old: String, to new: String) {
        guard old != new, let n = name(old) else { return }
        save { $0[old] = nil; $0[new] = $0[new] ?? n }
    }

    private static func save(_ change: (inout [String: String]) -> Void) {
        var next = all.get()
        change(&next)
        guard next != all.get() else { return }
        all.set(next)
        UserDefaults.standard.set(next, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
