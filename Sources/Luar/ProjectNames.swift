import Foundation

/// The name a project was given in New project, when its folder has another one: "Paper Kites" lives in "Paper-Kites",
/// because paths with spaces are a nuisance in a shell. Kept by folder path, follows "Locate…". Every project without a
/// name of its own goes by its folder (SessionStore.projectName, the one place that is asked). Any thread.
enum ProjectNames {
    static let key = "projects.names"
    private static let all = Locked((UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:])

    static func name(_ path: String) -> String? { all.get()[path] }

    /// Called when the project is made. A name that is the folder's own needs no keeping.
    static func named(_ typed: String, _ path: String) {
        let name = typed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        save { $0[path] = name.isEmpty || name == (path as NSString).lastPathComponent ? nil : name }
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
    }
}
