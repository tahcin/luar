import AppKit

// Names people give their sessions (from Sidebar.swift).

// MARK: - Mochi-side session names

/// Names given to sessions in the sidebar (double-click to rename). Keyed by Claude's session id when it
/// is known, so a name survives resume and a Mochi restart, else by the tab id. Stored in UserDefaults
/// under `sidebarSessionNames`; posts `didChange` so the header and window title can follow.
@MainActor
enum SidebarNames {
    static let didChange = Notification.Name("MochiSessionNamesChanged")
    private static let key = "sidebarSessionNames"
    private static var cache: [String: String] = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]

    /// The custom name for a tab, if the user gave it one.
    static func name(tabId: UUID, claudeSessionId: String?) -> String? {
        if let sid = claudeSessionId, let n = cache["c:" + sid] { return n }
        return cache["t:" + tabId.uuidString]
    }

    /// An earlier session, by Claude's id for it: the same names.
    static func name(session id: String) -> String? { cache["c:" + id] }
    static func set(_ name: String?, session id: String) {
        let n = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        cache["c:" + id] = n.isEmpty ? nil : n
        UserDefaults.standard.set(cache, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func name(for s: LiveSession) -> String? { name(tabId: s.id, claudeSessionId: s.claudeSessionId) }

    /// nil or empty clears the custom name.
    static func set(_ name: String?, tabId: UUID, claudeSessionId: String?) {
        cache["t:" + tabId.uuidString] = nil
        if let sid = claudeSessionId { cache["c:" + sid] = nil }
        if let n = name?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
            cache[claudeSessionId.map { "c:" + $0 } ?? "t:" + tabId.uuidString] = n
        }
        UserDefaults.standard.set(cache, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// A tab renamed before Claude reported its session id: move the name to the durable key.
    static func migrate(_ s: LiveSession) {
        guard !cache.isEmpty, let sid = s.claudeSessionId, let n = cache["t:" + s.id.uuidString] else { return }
        cache["t:" + s.id.uuidString] = nil
        if cache["c:" + sid] == nil { cache["c:" + sid] = n }
        UserDefaults.standard.set(cache, forKey: key)
    }
}
