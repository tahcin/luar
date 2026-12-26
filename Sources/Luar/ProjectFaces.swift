import Foundation

// Which drawing a project has and which crest an account has (REDESIGN: "Every project has a face", "Crests
// everywhere"). Picked once and written down, so they never shuffle when a project or an account comes or goes; all
// different while there are enough. Only names: the drawings themselves are in ComponentsArt and ComponentsCrest.
//
// Projects are kept by folder path in Mochi's settings and follow a project moved with "Locate…"; crests are kept
// with the other account preferences (AccountPrefs).

enum Faces {
    /// The thirty project drawings, by the names the art files use.
    static let drawings = ["p-map", "p-book", "p-leaf", "p-paint", "p-mail", "p-tree", "p-boat", "p-camera", "p-cup", "p-rocket", "p-music", "p-house", "p-flask", "p-game", "p-cloud",
                           "p-bike", "p-film", "p-heart", "p-star", "p-tools", "p-chat", "p-cart", "p-flame", "p-mic", "p-receipt", "p-lock", "p-bug", "p-spark", "p-code", "p-folder"]
    /// The ten crests.
    static let crests = ["mountain", "plum", "ginkgo", "moon", "whirl", "pine", "fan", "feathers", "shell", "well"]

    /// The least used of `names`; among equals the first one, starting `from` that many in.
    /// `near`: faces seen side by side with this one, which matter most; `far`: every other one ever given.
    static func pick(_ names: [String], near: [String], far: [String] = [], from: Int = 0) -> String {
        var n: [String: Int] = [:], f: [String: Int] = [:]
        for x in near { n[x, default: 0] += 1 }
        for x in far { f[x, default: 0] += 1 }
        let start = ((from % names.count) + names.count) % names.count
        let turned = Array(names[start...] + names[..<start])
        return turned.enumerated().min { a, b in
            (n[a.element] ?? 0, f[a.element] ?? 0, a.offset) < (n[b.element] ?? 0, f[b.element] ?? 0, b.offset)
        }!.element
    }

    /// Where in the list to start for a name, so that a first run doesn't hand everyone the same first few. The same
    /// name always starts at the same place (Swift's own hash changes with every launch).
    static func seat(_ name: String) -> Int {
        var h: UInt32 = 2_166_136_261
        for b in name.lowercased().utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        return Int(h % 9973)
    }

    /// Words in a name that say what it is about, and the drawings for them, the closest one first. A short word counts only
    /// as a word of its own ("api", not "capital"), a longer one also inside another ("clearvoice").
    private static let hints: [(words: String, drawings: String)] = [
        ("harbor harbour boat ship sail port dock marina ferry yacht", "boat map"), ("map maps trip travel route atlas places geo city", "map boat"),
        ("shop store cart market grocery commerce checkout", "cart"), ("photo photos camera picture gallery image images", "camera"),
        ("music song songs radio sound audio playlist spotify", "music"), ("game games play chess puzzle arcade", "game"),
        ("book books read reader library recipe recipes journal ledger diary wiki docs", "book"), ("plant plants garden leaf bird birds field fields farm", "leaf tree"),
        ("tree trees forest orchard wood park", "tree leaf"), ("chat message messages messenger talk slack discord", "chat"), ("mail email letter letters inbox postbox newsletter", "mail"),
        ("lab labs test tests experiment science research chemistry", "flask"), ("weather cloud clouds sync pipeline infra server servers", "cloud"),
        ("film films movie movies video videos cinema", "film"), ("bike run runs running ride walk fitness cycling", "bike"),
        ("coffee tea cafe kitchen cook cooking", "cup"), ("home house rent flat estate", "house"), ("health heart love dating care medical", "heart"),
        ("voice podcast podcasts speech speak transcribe", "mic"), ("paint draw drawing color colour design kiln art studio", "paint"),
        ("tool tools fix repair kit utils utilities", "tools"), ("launch space rocket startup deploy", "rocket"),
        ("key keys password passwords vault secret secrets auth security", "lock"), ("api script scripts cli bot bots code compiler parser", "code"),
        ("invoice invoices receipt receipts tax taxes bill bills billing expense expenses budget finance money bank", "receipt"),
        ("bug bugs debug issue issues crash", "bug"), ("fire flame burn hot", "flame"), ("star stars favorite favourite review rating", "star"), ("magic spark idea ideas", "spark"),
    ]
    static func hinted(by name: String) -> [String] {
        // "fieldNotes_app-2" is field, notes, app
        var words: [String] = [], word = ""
        for (a, b) in zip(name, name.dropFirst().map { Optional($0) } + [nil]) {
            if a.isLetter { word.append(contentsOf: a.lowercased()) }
            if !a.isLetter || b.map({ a.isLowercase && $0.isUppercase }) ?? true, !word.isEmpty { words.append(word); word = "" }
        }
        var best: (at: Int, drawings: String)?
        for (i, h) in hints.enumerated() {
            for x in h.words.split(separator: " ").map(String.init) {
                let score = words.contains(x) ? 2 : x.count >= 5 && words.contains { $0.contains(x) } ? 1 : 0
                if score > 0, best.map({ score > $0.at }) ?? true { best = (score, hints[i].drawings) }
            }
        }
        return best?.drawings.split(separator: " ").map { "p-" + $0 } ?? []
    }

    /// Faces for keys that have none yet: what the name hints at, while nobody beside it has that one. What is chosen is
    /// never touched.
    static func fill(_ chosen: [String: String], keys: [String], names: [String], seat: (String) -> Int, hints: (String) -> [String] = { _ in [] }) -> [String: String] {
        var out = chosen
        let listed = Set(keys)
        for k in keys where out[k].map({ !names.contains($0) }) ?? true {
            out[k] = nil
            let near = out.filter { listed.contains($0.key) }.map(\.value), far = out.filter { !listed.contains($0.key) }.map(\.value)
            out[k] = hints(k).first { names.contains($0) && !near.contains($0) } ?? pick(names, near: near, far: far, from: seat(k))
        }
        return out
    }
}

@MainActor
final class ProjectFaces {
    static let didChange = Notification.Name("MochiProjectFacesChanged")
    static let shared = ProjectFaces()
    private static let key = "projects.drawings"

    private let store: UserDefaults
    private var chosen: [String: String]

    init(store: UserDefaults = .standard) {
        self.store = store
        chosen = store.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    /// Every project about to be shown, at once: ones without a drawing get theirs now, different from the others.
    func ensure(_ projects: [String]) {
        guard projects.contains(where: { chosen[$0] == nil }) else { return }
        save(Faces.fill(chosen, keys: projects, names: Faces.drawings, seat: { Faces.seat(SessionStore.projectName($0)) }, hints: { Faces.hinted(by: SessionStore.projectName($0)) }), tell: false)
    }

    /// The project's drawing. One not seen before gets its own now.
    func drawing(for project: String) -> String {
        if let d = chosen[project], Faces.drawings.contains(d) { return d }
        ensure([project] + chosen.keys.filter { $0 != project })
        return chosen[project] ?? Faces.drawings[0]
    }

    /// What New project offers first: a drawing nobody has.
    func suggestion(for name: String) -> String { Faces.hinted(by: name).first { d in !chosen.values.contains(d) } ?? Faces.pick(Faces.drawings, near: Array(chosen.values), from: Faces.seat(name)) }

    func choose(_ drawing: String, for project: String) {
        guard Faces.drawings.contains(drawing), chosen[project] != drawing else { return }
        var all = chosen
        all[project] = drawing
        save(all, tell: true)
    }

    /// "Locate…": the same project in another folder. A folder that already had a drawing is a project of its own.
    func moved(_ old: String, to new: String) {
        guard old != new, let d = chosen[old] else { return }
        var all = chosen
        all[old] = nil
        if all[new] == nil { all[new] = d }
        save(all, tell: true)
    }

    private func save(_ all: [String: String], tell: Bool) {
        guard all != chosen else { return }
        chosen = all
        store.set(all, forKey: Self.key)
        if tell { NotificationCenter.default.post(name: Self.didChange, object: self) }
    }
}
