import AppKit

// Which projects stand in the sidebar without anything of them being open: the ones that had a row. Closing the last session
// of a project, or going away from its page, never takes its row. It goes by "Remove from sidebar"; or by itself once nothing has happened in it for a day, as a quiet session does,
// and then only while nobody is looking: before the first picture at launch, or while another app is in front.
//
// `ProjectOrder.stamps` alone can't say this. They have projects that never had a row (a folder a shell passed through, one
// that was brought in and undone), and closing something mustn't count there, or the project would jump to the top. So this
// keeps the rows' own places and when each was last in use; the stamps are asked as well before one goes.

struct ProjectStays: Codable, Equatable {
    /// Every project under "Projects" in the order it came there: their order where nothing else says one, so that closing or
    /// starting something in it moves none.
    var order: [String] = []
    /// When something of it was last open, in seconds since 1970. One in here has a row, whatever is open.
    var last: [String: Double] = [:]
    /// Removed by hand: only something new that is started in it brings it back, no look at its page.
    var away: Set<String> = []

    static let day = SessionFace.quietAfter

    init() {}
    /// Each thing by itself, as in EarlierBook.
    init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        order = (try? c.decodeIfPresent([String].self, forKey: .order)) ?? []
        last = (try? c.decodeIfPresent([String: Double].self, forKey: .last)) ?? [:]
        away = (try? c.decodeIfPresent(Set<String>.self, forKey: .away)) ?? []
    }

    func has(_ path: String) -> Bool { last[path] != nil }

    /// What has a row now. `open`: with a session or a shell; `page`: the one whose page is on the sheet; `held`: brought in,
    /// they stand there anyway.
    mutating func rows(open: [String], page: String?, held: [String], now: Double) -> [String] {
        for p in open { last[p] = now; away.remove(p) }
        if let page, !away.contains(page) { last[page] = now }
        let there = Set(open + held + last.keys + (page.map { [$0] } ?? [])), had = Set(order)
        var new = Set<String>()
        // the ones just come follow in the order of their tabs
        order = order.filter(there.contains) + (open + held + (page.map { [$0] } ?? []) + last.keys.sorted()).filter { !had.contains($0) && new.insert($0).inserted }
        return order
    }

    /// The ones in which nothing has happened for a day go. Only while nobody is looking.
    mutating func sweep(open: Set<String>, stamps: [String: Double], now: Double) {
        for (p, t) in last where !open.contains(p) && now - min(now, max(t, stamps[p] ?? 0)) >= Self.day { last[p] = nil }
    }

    mutating func remove(_ path: String) {
        order.removeAll { $0 == path }
        last[path] = nil
        away.insert(path)
    }
    /// Undo: where it was, as it was.
    mutating func putBack(_ path: String, as was: ProjectStays) {
        if let i = was.order.firstIndex(of: path), !order.contains(path) { order.insert(path, at: min(i, order.count)) }
        last[path] = was.last[path]
        if !was.away.contains(path) { away.remove(path) }
    }
    /// "Locate…": the folder is somewhere else now.
    mutating func moved(_ old: String, to new: String) {
        guard old != new else { return }
        if let i = order.firstIndex(of: old) { if order.contains(new) { order.remove(at: i) } else { order[i] = new } }
        if let t = last.removeValue(forKey: old) { last[new] = max(t, last[new] ?? 0) }
        if away.contains(old) { away.insert(new) } else { away.remove(new) }
        // Its old page may still be on the sheet for a moment: that must not bring the old place back, or its earlier sessions
        // would stay there.
        away.insert(old)
    }
}

/// The one there is, in Luar's settings.
@MainActor
final class StayBook {
    static let shared = StayBook()
    private static let key = "projects.stays"

    private(set) var stays: ProjectStays
    private let store: UserDefaults
    /// As it lies in the settings.
    private var kept: ProjectStays
    /// What was open at the last look: closed since, it was in use until now.
    private var open: Set<String> = []
    private var saving = false

    init(store: UserDefaults = .standard) {
        self.store = store
        kept = store.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(ProjectStays.self, from: $0) } ?? ProjectStays()
        stays = kept
    }

    var paths: [String] { Array(stays.last.keys) }
    func has(_ path: String) -> Bool { stays.has(path) }
    /// Each once, in the order they came to the sidebar; ones it never had follow as given.
    func inOrder(_ keys: [String]) -> [String] {
        let there = Set(keys)
        var seen = Set<String>()
        return (stays.order.filter(there.contains) + keys).filter { seen.insert($0).inserted }
    }

    /// The sidebar asks at every look. `unseen`: nobody can see one go.
    func rows(open list: [String], page: String?, held: [String], stamps: [String: Double], unseen: Bool, now: Date = Date()) -> [String] {
        let t = now.timeIntervalSince1970, inUse = Set(list + (page.map { [$0] } ?? []))
        for p in open.subtracting(inUse) where stays.has(p) { stays.last[p] = t }
        open = inUse
        if unseen { stays.sweep(open: inUse, stamps: stamps, now: t) }
        let out = stays.rows(open: list, page: page, held: held, now: t)
        // Written when a row came or went, and else now and then: the time alone changes at every look.
        if stays.order != kept.order || stays.away != kept.away || Set(stays.last.keys) != Set(kept.last.keys) || stays.last.contains(where: { abs($0.value - (kept.last[$0.key] ?? 0)) > 600 }) { saveSoon() }
        return out
    }

    /// Gives back what `putBack` needs.
    func remove(_ path: String) -> ProjectStays { let was = stays; stays.remove(path); open.remove(path); saveSoon(); return was }
    func putBack(_ path: String, as was: ProjectStays) { stays.putBack(path, as: was); saveSoon() }
    /// It has a row from now on, for a day at least.
    func keep(_ path: String) { stays.last[path] = Date().timeIntervalSince1970; stays.away.remove(path); saveSoon() }
    func moved(_ old: String, to new: String) { stays.moved(old, to: new); if open.remove(old) != nil { open.insert(new) }; saveSoon() }

    private func saveSoon() {
        guard !saving else { return }
        saving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in MainActor.assumeIsolated { if self?.saving == true { self?.save() } } }
    }
    /// Also when Luar quits: what is open then was in use until then.
    func save() {
        saving = false
        let t = Date().timeIntervalSince1970
        for p in open where stays.has(p) { stays.last[p] = t }
        guard stays != kept, let d = try? JSONEncoder().encode(stays) else { return }
        kept = stays
        store.set(d, forKey: Self.key)
    }
}
