import AppKit

// A colour of its own for every project and account (Settings, Appearance): off unless asked for, and then one small dot
// on the project's drawing and the account's ring. Which colour is picked once and written down, all different while
// there are enough, like the drawings and crests (ProjectFaces.swift).
//
//   mark.project = path              a MProjectMark shows it and follows the setting by itself; so does every AccountRing
//   OwnColour.project(path)          the colour, or nil while the setting is off
//   OwnColour.name(account: id)      which of `DT.ownNames`; `choose(_:account:)` and `choose(_:project:)` set one

@MainActor
enum OwnColour {
    private enum Key { static let projects = "projects.ownColours", accounts = "accounts.ownColours" }
    private static var d: UserDefaults { .standard }

    static var on: Bool {
        get { d.bool(forKey: MochiSettings.Key.ownColours.rawValue) }
        set {
            guard newValue != on else { return }
            if newValue { d.set(true, forKey: MochiSettings.Key.ownColours.rawValue) } else { d.removeObject(forKey: MochiSettings.Key.ownColours.rawValue) }
            MochiSettings.changed(MochiSettings.Key.ownColours.rawValue)
            refresh()
        }
    }

    // MARK: Whose is which

    static func project(_ path: String) -> NSColor? { on ? DT.own(name(project: path)) : nil }
    static func account(_ id: String) -> NSColor? { on ? DT.own(name(account: id)) : nil }

    static func name(project: String) -> String { own(project, Key.projects) }
    static func name(account: String) -> String { own(account, Key.accounts) }
    /// The account that wears this crest; nil while the setting is off or nobody does. Crests are one per account, and
    /// the crest is what a ring knows.
    static func name(crest: String) -> String? {
        guard on, let id = (d.dictionary(forKey: AccountPrefs.Key.crests) as? [String: String])?.filter({ $0.value == crest }).keys.min() else { return nil }
        return name(account: id)
    }

    static func choose(_ name: String, project: String) { choose(name, project, Key.projects) }
    static func choose(_ name: String, account: String) { choose(name, account, Key.accounts) }

    private static func own(_ key: String, _ store: String) -> String {
        let all = d.dictionary(forKey: store) as? [String: String] ?? [:]
        if let n = all[key], DT.ownNames.contains(n) { return n }
        let next = Faces.fill(all, keys: Array(all.keys) + [key], names: DT.ownNames, seat: { _ in 0 })
        d.set(next, forKey: store)
        return next[key] ?? DT.ownNames[0]
    }
    private static func choose(_ name: String, _ key: String, _ store: String) {
        guard DT.ownNames.contains(name) else { return }
        var all = d.dictionary(forKey: store) as? [String: String] ?? [:]
        all[key] = name
        d.set(all, forKey: store)
        refresh()
    }

    // MARK: On screen

    /// Every mark and ring there is, in place.
    static func refresh() {
        func walk(_ v: NSView) {
            if let m = v as? MProjectMark { if let p = m.project { m.own = project(p) } } else if v is AccountRing { v.needsDisplay = true }
            v.subviews.forEach(walk)
        }
        for w in NSApp?.windows ?? [] { if let v = w.contentView { walk(v) } }
    }
}
