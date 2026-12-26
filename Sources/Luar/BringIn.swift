import Foundation

// "Bring in your sessions" without its drawing (docs/redesign/HANDOVER.md, "Bringing in sessions"; bring.js, `pick`,
// `spots`, `SAY`): which projects there are, what is ticked, what the sheet says, and what has to be known about each.
// Plain values, so that all of it can be checked. The sheet and the first run show the same `BringPick`.
//
//   SessionNames.swift     what a session is called, and days in words
//   EarlierIndex.swift     reading Claude's transcripts;  EarlierBook.swift  what the person decided
//   BringIn.swift          this;  BringInFinder.swift  the projects from all of these, and doing it
//   BringInSheet.swift     the sheet;  BringInRows.swift  its rows, shared with the first run
//   BringInString.swift    the lanterns on their string;  BringInFlight.swift  their way into the sidebar
//   EarlierSection.swift   Earlier on a project's page

struct BringSession: Equatable, Identifiable {
    /// It is open in another app right now, or was until a moment ago.
    struct Run: Equatable {
        var app: String
        var works = false
        var since: Date
        /// Closed there since the sheet was opened: it can go on here.
        var shut = false
        var pid: Int32?
    }
    var id: String
    var name: String
    var account: String
    var last: Date
    var place = EarlierSession.Place.terminal
    var run: Run?
}

struct BringProject: Equatable, Identifiable {
    var path: String
    var name: String
    var drawing = "p-folder"
    /// Other folders of the same repository, with sessions of their own.
    var more: [String] = []
    /// The last used first.
    var sessions: [BringSession] = []
    /// The place macOS asks about before we may look into it: "Documents".
    var guarded: String?
    var allowed = false, refused = false
    var gone = false
    /// Where the folder is now, when somebody showed us.
    var found: String?
    /// In a place nobody means to keep: /tmp, Downloads.
    var temporary = false
    /// Chosen here by hand just now, with or without sessions.
    var mine = false
    /// Made here just now.
    var fresh = false
    /// Never ticked by itself: the home folder.
    var quiet = false
    var id: String { path }
    var last: Date? { sessions.map(\.last).max() }
    var wantsAsking: Bool { guarded != nil && !allowed && !refused && !gone }
    var isBarred: Bool { refused && !allowed }
    var isMissing: Bool { gone && found == nil }
    var runs: [BringSession] { sessions.filter { $0.run != nil } }
}

// MARK: - What is chosen

struct BringPick: Equatable {
    enum Tick { case off, some, on }

    private(set) var all: [BringProject]
    /// By project, the sessions that come along. One without any holds "*".
    private(set) var on: [String: Set<String>] = [:]
    /// Left out once: it isn't ticked again, and what is new stands above it.
    let decided: Set<String>
    private let now: Date
    static let recent = 31.0

    init(_ projects: [BringProject], decided: Set<String> = [], kept: [String: Set<String>] = [:], now: Date = Date()) {
        all = projects; self.decided = decided; self.now = now
        for p in projects { on[p.id] = kept[p.id] ?? (isLikely(p) ? Self.ids(p) : []) }
    }
    static func ids(_ p: BringProject) -> Set<String> { p.sessions.isEmpty ? ["*"] : Set(p.sessions.map(\.id)) }

    /// Tried once, or in a folder nobody keeps: it stands apart, quietly.
    static func isMinor(_ p: BringProject) -> Bool { !p.mine && (p.temporary || p.sessions.count < 2) }
    func isLikely(_ p: BringProject) -> Bool {
        p.mine || !Self.isMinor(p) && !p.quiet && !p.gone && !decided.contains(p.id) && (p.last.map { now.timeIntervalSince($0) <= Self.recent * 86_400 } ?? false)
    }

    /// Used last first; what is new above what was left out before.
    var main: [BringProject] {
        let split = all.contains { !decided.contains($0.id) }
        return all.filter { !Self.isMinor($0) }.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            if x.mine != y.mine { return x.mine }
            if split, decided.contains(x.id) != decided.contains(y.id) { return !decided.contains(x.id) }
            return x.last != y.last ? (x.last ?? .distantFuture) > (y.last ?? .distantFuture) : a.offset < b.offset
        }.map(\.element)
    }
    var minor: [BringProject] {
        all.filter(Self.isMinor).enumerated().sorted { a, b in
            a.element.temporary != b.element.temporary ? !a.element.temporary : a.element.last != b.element.last ? (a.element.last ?? .distantPast) > (b.element.last ?? .distantPast) : a.offset < b.offset
        }.map(\.element)
    }
    func project(_ id: String) -> BringProject? { all.first { $0.id == id } }

    func tick(_ id: String) -> Tick {
        guard let p = project(id), let n = on[id]?.count, n > 0 else { return .off }
        return n < p.sessions.count ? .some : .on
    }
    func has(_ id: String, _ session: String) -> Bool { on[id]?.contains(session) == true }
    func count(_ id: String) -> Int { project(id).map { $0.sessions.isEmpty ? 0 : on[id]?.count ?? 0 } ?? 0 }

    mutating func set(_ id: String, _ yes: Bool) { if let p = project(id) { on[id] = yes ? Self.ids(p) : [] } }
    mutating func flip(_ id: String) { set(id, tick(id) == .off) }
    mutating func flip(_ id: String, session s: String) { if on[id]?.remove(s) == nil { on[id, default: []].insert(s) } }
    mutating func add(_ p: BringProject) { if project(p.id) == nil { all.append(p) } else { change(p.id) { $0.mine = $0.mine || p.mine; $0.fresh = p.fresh } }; set(p.id, true) }
    mutating func change(_ id: String, _ body: (inout BringProject) -> Void) { if let i = all.firstIndex(where: { $0.id == id }) { body(&all[i]) } }

    /// More was read, or something moved while it is open: what was ticked stays ticked, a new session follows its project.
    mutating func renew(_ projects: [BringProject]) {
        for p in projects {
            if let i = all.firstIndex(where: { $0.id == p.id }) {
                let was = all[i], full = tick(p.id) == .on
                var q = p
                (q.allowed, q.refused, q.found, q.mine) = (was.allowed || p.allowed, was.refused && !p.allowed, was.found, was.mine)
                // one that was closed elsewhere a moment ago stays in its place
                all[i] = q
                on[p.id] = full ? Self.ids(q) : (on[p.id] ?? []).intersection(Self.ids(q))
            } else { all.append(p); on[p.id] = isLikely(p) ? Self.ids(p) : [] }
        }
        let there = Set(projects.map(\.id))
        all.removeAll { !there.contains($0.id) && !$0.mine }
        on = on.filter { k, _ in all.contains { $0.id == k } }
    }

    var chosen: [BringProject] { (main + minor).filter { tick($0.id) != .off } }
    var count: Int { all.reduce(0) { $0 + count($1.id) } }
    var total: Int { all.reduce(0) { $0 + $1.sessions.count } }
    var isAll: Bool { main.allSatisfy { tick($0.id) == .on } }
    mutating func all(_ yes: Bool) { for p in main { set(p.id, yes) } }
    /// The chosen ones with only the chosen sessions.
    var taken: [BringProject] { chosen.map { p in var q = p; q.sessions = p.sessions.filter { has(p.id, $0.id) }; return q } }
    /// Who has a lantern on the string.
    var shown: [BringProject] { main + minor.filter { tick($0.id) != .off } }
    /// The next one macOS has to be asked about.
    var asking: BringProject? { chosen.first(where: \.wantsAsking) }
    /// "9 more, tried once or temporary".
    var minorWords: String {
        let m = minor, t = m.filter(\.temporary).count
        return "\(m.count) more, " + [t < m.count ? "tried once" : nil, t > 0 ? "temporary" : nil].compactMap { $0 }.joined(separator: " or ")
    }
}

// MARK: - The words

enum BringWords {
    static func list(_ w: [String]) -> String { w.count < 2 ? w.joined() : w.dropLast().joined(separator: ", ") + " and " + w.last! }
    static func many(_ n: Int, _ s: String) -> String { "\(n) \(s)\(n == 1 ? "" : "s")" }
    static func sum(_ p: [BringProject]) -> Int { p.reduce(0) { $0 + $1.sessions.count } }

    /// "175 from the terminal, 32 from the desktop app and 17 from VS Code"; "All from the terminal".
    static func sources(_ p: [BringProject], counts: Bool = true) -> String {
        var n: [EarlierSession.Place: Int] = [:]
        for x in p { for s in x.sessions { n[s.place, default: 0] += 1 } }
        let l = n.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.rawValue < $1.key.rawValue }
        if l.count == 1 { return "All from " + l[0].key.words }
        return counts ? list(l.map { "\($0.value) from \($0.key.words)" }) : "From " + list(l.map(\.key.words))
    }
    static func since(_ p: [BringProject], _ now: Date) -> String { p.flatMap { $0.sessions.map(\.last) }.min().map { SessionDays.since($0, now) } ?? "" }

    /// How many on which account, the most first.
    static func accounts(_ p: [BringProject]) -> [(id: String, n: Int)] {
        var n: [String: Int] = [:]
        for x in p { for s in x.sessions { n[s.account, default: 0] += 1 } }
        return n.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    static func tail(_ p: BringProject, _ now: Date) -> (words: String, wants: Bool) {
        if p.isMissing { return ("Folder is gone", false) }
        if p.isBarred { return ("Not allowed", true) }
        if let g = p.guarded, !p.allowed { return ("In " + g, false) }
        if p.temporary { return ("Temporary", false) }
        if p.fresh { return ("New", false) }
        if p.mine, p.sessions.isEmpty { return ("Just chosen", false) }
        return (p.last.map { SessionDays.ago($0, now) } ?? "", false)
    }
    static func how(_ p: BringProject, _ pick: BringPick) -> String {
        if pick.tick(p.id) == .some { return "\(pick.count(p.id)) of \(many(p.sessions.count, "session"))" }
        return p.sessions.isEmpty ? "" : many(p.sessions.count, "session")
    }
    /// "~/Code/harbor and harbor-offline"
    static func place(_ p: BringProject) -> String {
        Fmt.shortPath(p.found ?? p.path) + (p.more.isEmpty ? "" : p.more.count == 1 ? " and \((p.more[0] as NSString).lastPathComponent)" : " and \(p.more.count) more folders")
    }

    static let promise = "Nothing is copied, moved or changed. The terminal still opens all of them."
    static func foot(_ pick: BringPick, _ me: String) -> String {
        guard let p = pick.asking, let g = p.guarded else { return promise }
        return "macOS will ask if \(me) may open \(g), for \(p.name).\nNothing is copied, moved or changed."
    }
    /// How a running one is told of.
    static func running(_ s: BringSession.Run, _ now: Date) -> String {
        s.shut ? "Closed in \(s.app)" : "In \(s.app), " + Say.short(s.since, now).replacingOccurrences(of: "now", with: "just now")
    }
    static func about(_ runs: [BringSession]) -> String {
        if runs.allSatisfy({ $0.run?.shut == true }) { return runs.count == 1 ? "It comes in with the others." : "They come in with the others." }
        return runs.count == 1 ? "It stays where it is. Close it there, and you can go on with it here." : "They stay where they are. Close one there, and you can go on with it here."
    }
    static func done(_ p: [BringProject]) -> (title: String, detail: String) {
        let k = sum(p), one = p.count == 1
        let title = one ? "\(p[0].name) is here" : "\(p.count) projects are here"
        return (title, k == 0 ? "\(one ? "It stands" : "They stand") in the sidebar." : "\(one ? "Its" : "Their") \(many(k, "session")) \(k == 1 ? "stands" : "stand") under Earlier, and in ⌘K.")
    }
    /// "Claude has been in two new folders since Monday, Lighthouse and Ferry plan."
    static func news(_ p: [BringProject], since: Date, _ now: Date) -> String {
        let n = p.count, names = p.count > 3 ? p.prefix(2).map(\.name) + ["\(p.count - 2) more"] : p.map(\.name)
        return "Claude has been in \(n == 1 ? "a new folder" : "\(Say.lower(n)) new folders") since \(day(since, now)), \(list(Array(names)))."
    }
    /// "Monday" within the week, then the date.
    static func day(_ d: Date, _ now: Date) -> String {
        let c = SessionDays.calendar, n = SessionDays.days(d, now, c)
        return n < 1 ? "this morning" : n < 2 ? "yesterday" : n < 7 ? SessionDays.weekdays[c.component(.weekday, from: d) - 1] : SessionDays.since(d, now, c)
    }
}

// MARK: - Where the lanterns hang

enum BringPlan {
    /// The string sags across the strip.
    static func sag(_ x: CGFloat, _ w: CGFloat) -> CGFloat { let u = x / max(1, w); return 9 - 5 * u + 46 * u * (1 - u) }
    static let shape: CGFloat = 0.925

    struct Spot: Equatable { var x: CGFloat, y: CGFloat, size: CGFloat, top: CGFloat }
    /// Up to four hang in one row; more hang in two, on short and long cords by turns.
    static func spots(_ n: Int, from x0: CGFloat, to x1: CGFloat, in z: CGSize) -> [Spot] {
        guard n > 0, x1 > x0 else { return [] }
        let two = n > 4, pitch = (x1 - x0) / CGFloat(n)
        let size = max(10, two ? min(pitch * 2 * 0.84, (z.height - 40) / 2 / shape) : min(pitch * 0.86, z.height - 52, 118))
        // small ones hang on longer cords, so the strip is used to its foot
        let spare = max(0, z.height - 40 - 2 * size * shape)
        return (0..<n).map { i in
            let x = x0 + (CGFloat(i) + 0.5) * pitch, y = sag(x, z.width), low = two && i % 2 == 1
            return Spot(x: x, y: y + (low ? 11 + size * shape + spare * 0.62 : two ? 7 + spare * 0.3 : max(8, (z.height - y - size * shape) * 0.32)), size: size, top: y)
        }
    }
}
