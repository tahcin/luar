import Foundation

// The order projects are listed in (REDESIGN, "Project order"): they stay where they are, a new one comes last, and only a
// drag moves one. Whoever wants it has the one worked on most
// recently first ("Most recent"). Pinned ones are their own group above the rest. The sidebar, Home and ⌘K use the same one.
// The sessions inside a project do move, the latest first (`SideList.latest`).
//
// "Worked on" is something that happened, never output streaming by, so two busy projects don't swap back and forth.
// Costs nothing at rest: a small dictionary in Luar's settings, written a couple of seconds after an event.

struct ProjectOrder: Equatable {
    enum Sort: String { case recent, own }

    /// What counts. There is deliberately no case for output.
    enum Event: String, CaseIterable { case sent, answered, opened, started, finished, asked }

    var sort: Sort = .recent
    /// Project key → when something last happened there, in seconds since 1970.
    var stamps: [String: Double] = [:]
    /// The person's drag order (the sidebar's, unchanged since before this existed).
    var own: [String] = []

    static let mostStamps = 300

    /// false when it changes nothing. An event's own time, not the time it was heard of: a session restored at launch
    /// says when it really last did something.
    @discardableResult
    mutating func stamp(_ key: String, _ event: Event, at: Date) -> Bool {
        let t = at.timeIntervalSince1970
        guard !key.isEmpty, t > stamps[key] ?? 0 else { return false }
        stamps[key] = t
        if stamps.count > Self.mostStamps {
            let keep = stamps.sorted { $0.value > $1.value }.prefix(Self.mostStamps * 3 / 4)
            stamps = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        return true
    }

    /// `keys` in order. Ones nothing is known about follow, in the person's order and then as given.
    func arrange(_ keys: [String]) -> [String] {
        let rank = Dictionary(own.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        func before(_ a: (offset: Int, element: String), _ b: (offset: Int, element: String)) -> Bool {
            if sort == .recent {
                let x = stamps[a.element] ?? 0, y = stamps[b.element] ?? 0
                if x != y { return x > y }
            }
            let x = rank[a.element] ?? Int.max, y = rank[b.element] ?? Int.max
            return x != y ? x < y : a.offset < b.offset
        }
        return keys.enumerated().sorted(by: before).map(\.element)
    }

    /// The one worked on last first, however the list is sorted: for a short choice, where nothing stands that could move.
    func latest(_ keys: [String]) -> [String] { var o = self; o.sort = .recent; return o.arrange(keys) }

    func arrange(pinned: [String], others: [String]) -> (pinned: [String], others: [String]) {
        let pins = Set(pinned)
        return (arrange(pinned), arrange(others.filter { !pins.contains($0) }))
    }

    /// The person dragged a project: `group` is the group as it now stands, `all` everything as it was shown. The list
    /// keeps every other project where it is and goes on in the person's own order.
    mutating func drag(group: [String], shown all: [String]) {
        var moved = group[...]
        let set = Set(group)
        let now = all.map { set.contains($0) ? moved.popFirst() ?? $0 : $0 }
        let listed = Set(now)
        own = now + own.filter { !listed.contains($0) }
        sort = .own
    }

    /// "Locate…": the folder is somewhere else now.
    mutating func moved(_ old: String, to new: String) {
        guard old != new else { return }
        if let t = stamps.removeValue(forKey: old) { stamps[new] = max(t, stamps[new] ?? 0) }
        if let i = own.firstIndex(of: old) {
            own.removeAll { $0 == new }
            own[own.firstIndex(of: old) ?? min(i, own.count - 1)] = new
        }
    }

    // MARK: Events

    /// What happened between two looks at the sessions, with its own time. Pure.
    static func events(from old: [LiveSession], to new: [LiveSession]) -> [(key: String, event: Event, at: Date)] {
        let was = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [(String, Event, Date)] = []
        for s in new {
            guard let o = was[s.id] else {
                out.append((s.projectKey, .started, s.startedAt))
                if let at = s.statusChangedAt, at > s.startedAt { out.append((s.projectKey, s.work == .none ? .finished : .sent, at)) }
                continue
            }
            // A session that moved to another folder brings its last event along.
            let asks = s.blockedMidTurn || s.asksTrust, asked = o.blockedMidTurn || o.asksTrust
            guard asks != asked || (s.work == .turn) != (o.work == .turn) || (s.status == .exited) != (o.status == .exited) else { continue }
            let event: Event = asks && !asked ? .asked : asked && !asks ? .answered : s.work == .turn ? .sent : .finished
            out.append((s.projectKey, event, s.statusChangedAt ?? Date()))
        }
        return out
    }
}

// MARK: - When a list may move

/// Nothing in a list moves under the person's hand (REDESIGN: not while the pointer is over it, during a drag, a menu
/// or keyboard use). This is the one gate for that: give it the order there should be, show the order it gives back.
struct HeldList<Key: Hashable>: Equatable {
    enum Reason: Hashable { case pointer, drag, menu, keyboard }

    private(set) var reasons: Set<Reason> = []
    /// What is on screen, gone ones included while the list is held.
    private(set) var shown: [Key] = []
    /// What there would be if it could move.
    private(set) var wanted: [Key] = []

    init(_ keys: [Key] = []) { shown = keys; wanted = keys }

    var mayMove: Bool { reasons.isEmpty }
    /// On screen but over: draw a gap in its place.
    func isGone(_ k: Key) -> Bool { !wanted.contains(k) }
    /// "1 new": waiting to be shown.
    var fresh: Int { let s = Set(shown); return wanted.reduce(0) { $0 + (s.contains($1) ? 0 : 1) } }

    /// true: `shown` changed, so lay the list out (and let rows slide to their places).
    mutating func want(_ keys: [Key]) -> Bool {
        wanted = keys
        return settle()
    }

    /// The pointer came in or left, a drag or a menu began or ended, the keyboard moved in or out.
    mutating func hold(_ reason: Reason, _ on: Bool) -> Bool {
        if on { reasons.insert(reason); return false }
        reasons.remove(reason)
        return settle()
    }

    /// The person's own change (a drop, unpinning, folding a project): shown at once, whatever holds the list.
    mutating func force(_ keys: [Key]) {
        wanted = keys
        shown = keys
    }

    private mutating func settle() -> Bool {
        guard mayMove, shown != wanted else { return false }
        shown = wanted
        return true
    }
}

// MARK: - Kept

/// The order there is, in Luar's settings.
@MainActor
final class ProjectOrderBook {
    static let didChange = Notification.Name("LuarProjectOrderChanged")
    private static let stampsKey = "projects.recency"
    /// The sidebar's own key, so today's drag order carries over.
    private static let ownKey = "sidebarProjectOrder"
    /// Projects stand still since then.
    private static let stillKey = "projects.stand"

    private(set) var order: ProjectOrder
    private let store: UserDefaults
    private var saving = false

    init(store: UserDefaults = .standard) {
        self.store = store
        order = ProjectOrder(sort: LuarSettings.projectSort(store), stamps: store.dictionary(forKey: Self.stampsKey) as? [String: Double] ?? [:],
                             own: store.stringArray(forKey: Self.ownKey) ?? [])
        guard !store.bool(forKey: Self.stillKey) else { return }
        store.set(true, forKey: Self.stillKey)
        // They moved by themselves until now: they stay as they stood last, so nothing jumps.
        guard !LuarSettings.choseProjectSort(store), !order.stamps.isEmpty else { return }
        let ranked = Set(order.own)
        order.own = order.latest(order.own + order.stamps.keys.filter { !ranked.contains($0) }.sorted())
        store.set(order.own, forKey: Self.ownKey)
    }

    func happened(_ event: ProjectOrder.Event, in key: String, at: Date = Date()) {
        // An event from the future (a clock set back) would keep its project on top for good.
        guard order.stamp(key, event, at: min(at, Date())) else { return }
        saveSoon()
        post()
    }

    func happened(_ events: [(key: String, event: ProjectOrder.Event, at: Date)]) {
        var any = false
        for e in events { any = order.stamp(e.key, e.event, at: min(e.at, Date())) || any }
        guard any else { return }
        saveSoon()
        post()
    }

    var sort: ProjectOrder.Sort {
        get { order.sort }
        set { set { $0.sort = newValue } }
    }

    /// A drop in the sidebar. Give what it returns to `undo` for the toast's Undo.
    func drag(group: [String], shown: [String]) -> ProjectOrder {
        let before = order
        set { $0.drag(group: group, shown: shown) }
        return before
    }

    /// Puts sort and own order back; what happened since stays.
    func undo(_ before: ProjectOrder) { set { $0.sort = before.sort; $0.own = before.own } }

    func moved(_ old: String, to new: String) {
        set { $0.moved(old, to: new) }
        saveSoon()
    }

    /// The sidebar still writes its drag order itself in the old look: read it again.
    func reloadOwn() { order.own = store.stringArray(forKey: Self.ownKey) ?? [] }

    private func set(_ body: (inout ProjectOrder) -> Void) {
        let before = order
        body(&order)
        guard order != before else { return }
        if order.own != before.own { store.set(order.own, forKey: Self.ownKey) }
        if order.sort != before.sort { LuarSettings.setProjectSort(order.sort, store) }
        post()
    }

    private func saveSoon() {
        guard !saving else { return }
        saving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in MainActor.assumeIsolated { self?.save() } }
    }

    /// Also when Luar quits.
    func save() {
        guard saving else { return }
        saving = false
        store.set(order.stamps, forKey: Self.stampsKey)
    }

    private func post() { NotificationCenter.default.post(name: Self.didChange, object: self) }
}
