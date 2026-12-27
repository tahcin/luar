import Foundation

// What stands in the sidebar and where (docs/redesign/HANDOVER.md, "Sidebar"; `items` and `make` in the prototype).
// Plain values: the list is worked out here from what the data spine says, and SideRows draws it.
// `Luar --side-check` asks it everything (SideChecks.swift).

enum SideStyle: String { case projects, inbox }

struct SideSession: Equatable, Identifiable {
    var face: SessionFace
    /// The project's folder, and its name.
    var project: String, projectName: String
    var account: String
    /// It did something you haven't looked at: its name is strong.
    var unseen = false
    var id: UUID { face.id }
}

struct SideProject: Equatable {
    var path: String, name: String, drawing: String
    var pinned = false
    /// Its folder is gone.
    var missing = false
    /// Something without a row of its own broke (a server).
    var broken = false
    /// Sessions quiet for a day: they wait on the project's page.
    var quiet = 0
}

struct SideAccount: Equatable, Identifiable {
    var id: String, name: String, crest: String
    /// What is used of the five hours, 0 to 1; nil while nothing is known about it.
    var used: Double? = 0
    /// The same of the tighter of the five hours and the week.
    var tight: Double?
    var standing = AccountStanding.fine
    /// The forecast, for the tooltip, and the week with its reset.
    var words = "", week = ""
}

struct SideData: Equatable {
    /// In the order they are shown, pinned ones first.
    var projects: [SideProject] = []
    /// Every session with a row, in the order of their tabs.
    var sessions: [SideSession] = []
    /// Every open shell, in the order of their tabs (SideShells.swift).
    var shells: [SideShell] = []
    var accounts: [SideAccount] = []
    /// The session or shell you are in, and the project whose page (or shell) is open.
    var selected: UUID?
    var page: String?
    /// THE count (DataSpine.wantsYou).
    var wantsYou = 0
    /// Where a prompt box stands on the sheet now.
    enum Box { case none, home, project }
    var box = Box.none
    /// Home itself is what lies on the sheet, so New session is lit. Nothing chosen alone doesn't say so: that is also how
    /// it is before a restored session is back.
    var atHome: Bool { box == .home && selected == nil && page == nil }
    /// Claude has sessions on this Mac that nobody has brought in yet.
    var hasOld = false
}

struct SideEntry: Equatable {
    enum Kind: Equatable {
        /// `menu`: with sort and new project beside it.
        case section(String, menu: Bool)
        case group(String, name: String, count: Int)
        case project(SideProject, open: Bool, holds: Holds)
        /// `more`: another one hangs below it. `tag`: in the inbox, the project it belongs to.
        case session(SideSession, more: Bool, tag: String?)
        case shell(SideShell, more: Bool)
        /// `box`: a prompt box is on the sheet, so the words point to it instead of offering a button.
        /// `old`: there are earlier sessions to bring in.
        case empty(box: Bool, old: Bool)
    }
    /// What a project that is shut holds: the small lantern at its end says so. `none`: no sessions, nothing to open.
    /// `shell`: no more than a shell that runs something, or has news.
    enum Holds: Equatable { case none, quiet, shell, working, wants, broken }
    var key: String
    var kind: Kind
    /// The inbox group it stands in.
    var group = ""

    var session: SideSession? { if case .session(let s, _, _) = kind { return s }; return nil }
    var project: SideProject? { if case .project(let p, _, _) = kind { return p }; return nil }
    var shell: SideShell? { if case .shell(let s, _) = kind { return s }; return nil }
    var isRow: Bool { session != nil || project != nil || shell != nil }
}

enum SideList {
    /// A session's or a shell's: a shell in which somebody starts Claude is the same row's place.
    static func session(_ id: UUID) -> String { "s:" + id.uuidString }
    static func project(_ path: String) -> String { "p:" + path }

    /// The inbox's groups, in order.
    static let groups: [(id: String, name: String)] = [("needs", "Needs you"), ("working", "Working"), ("done", "Done"), ("idle", "Idle")]
    static func group(of f: SessionFace) -> String {
        f.wantsYou ? "needs" : f.state == .working ? "working" : f.state == .done || f.state == .seen ? "done" : "idle"
    }

    /// The last one to change is on top; the others keep the order of their tabs. A change is a turn that begins or ends, or a
    /// question: never output streaming by, so two busy ones don't swap back and forth.
    static func latest(_ list: [SideSession]) -> [SideSession] {
        list.enumerated().sorted { $0.element.face.since != $1.element.face.since ? $0.element.face.since > $1.element.face.since : $0.offset < $1.offset }.map(\.element)
    }

    static func entries(_ d: SideData, _ style: SideStyle, shut: Set<String> = []) -> [SideEntry] {
        let box = d.box != .none, empty = [SideEntry(key: box ? "empty.box" : "empty", kind: .empty(box: box, old: d.hasOld))]
        guard !d.projects.isEmpty else { return empty }
        var out: [SideEntry] = []
        if style == .inbox {
            for g in groups {
                let list = latest(d.sessions.filter { group(of: $0.face) == g.id })
                // a group with nothing in it says nothing
                if list.isEmpty { continue }
                out.append(SideEntry(key: "g:" + g.id, kind: .group(g.id, name: g.name, count: list.count), group: g.id))
                out += list.map { SideEntry(key: session($0.id), kind: .session($0, more: false, tag: tag($0.projectName)), group: g.id) }
            }
            return out.isEmpty ? empty : out
        }
        let pins = d.projects.filter(\.pinned), others = d.projects.filter { !$0.pinned }
        // Pinned is only what somebody pinned: what was brought in or made here stands under Projects (EarlierBook). The menu
        // is with the last heading there is, so with everything pinned it is with Pinned.
        for (name, list) in [("Pinned", pins), ("Projects", others)] where !list.isEmpty {
            out.append(SideEntry(key: "h:" + name, kind: .section(name, menu: name == "Projects" || others.isEmpty)))
            for p in list {
                let mine = latest(d.sessions.filter { $0.project == p.path }), shells = d.shells.filter { $0.project == p.path }, open = !shut.contains(p.path)
                let holds: SideEntry.Holds = p.broken ? .broken : mine.isEmpty && shells.isEmpty ? .none : mine.contains { $0.face.wantsYou } ? .wants : mine.contains { $0.face.state == .working } ? .working
                    : shells.contains { $0.runs || $0.news } ? .shell : .quiet
                out.append(SideEntry(key: project(p.path), kind: .project(p, open: open, holds: holds)))
                guard open else { continue }
                out += mine.enumerated().map { i, s in SideEntry(key: session(s.id), kind: .session(s, more: i < mine.count - 1 || !shells.isEmpty, tag: nil)) }
                out += shells.enumerated().map { i, s in SideEntry(key: session(s.id), kind: .shell(s, more: i < shells.count - 1)) }
            }
        }
        return out
    }

    /// The project in a word or two.
    static func tag(_ name: String) -> String {
        // "Paper Kites" whole, "Harbour Works: Boats and Berths" by its first words; never "The" alone.
        let words = name.split(separator: " ")
        guard var out = words.first.map(String.init) else { return name }
        for w in words.dropFirst() { if out.count + 1 + w.count > 14, out.count > 3 { break }; out += " " + w }
        return out
    }

    /// "1 new": sessions waiting to be shown, or to be shown in another group.
    static func fresh(shown: [SideEntry], wanted: [SideEntry]) -> Int {
        let at = Dictionary(shown.map { ($0.key, $0.group) }, uniquingKeysWith: { a, _ in a })
        return wanted.reduce(0) { n, e in e.session != nil && at[e.key] != e.group ? n + 1 : n }
    }

    // MARK: Places

    struct Sizes: Equatable {
        /// A project, a session, a heading (HANDOVER: 32, 48, 24 at the default text size).
        var project: CGFloat = 32, session: CGFloat = 48, heading: CGFloat = 24, shell: CGFloat = 28
        /// `side`: what lights up under the pointer keeps this clear of the sidebar's own edges.
        static let top: CGFloat = 4, bottom: CGFloat = 24, side: CGFloat = 8
    }
    /// The open sidebar's one measure: a heading, a drawing, a lantern, an account's ring and the first button begin this far
    /// from the window's edge, and what stands at the right ends as far from the sheet.
    enum Edge {
        static let x: CGFloat = 16
        /// The same inside a row, a heading or a button, which begin at `Sizes.side`.
        static var inRow: CGFloat { x - Sizes.side }
        /// The middle of the drawings and lanterns, and how far they are from the rail's: all of it goes that way as it folds.
        static var middle: CGFloat { x + drawing / 2 }
        static var toRail: CGFloat { Rail.middle - middle }
        static let drawing: CGFloat = 20, gap: CGFloat = 12
        /// Where a row's words begin, from the middle of its drawing.
        static var words: CGFloat { drawing / 2 + gap }
    }
    /// The rail's one grid. Everything on it is a cell of the same size on the same middle line: the switch, a project's
    /// drawing, a session's lantern, search, new, an account. Equal steps from cell to cell, one larger step between groups.
    enum Rail {
        static let cell = NSSize(width: 44, height: 36), gap: CGFloat = 4, group: CGFloat = 12
        static var step: CGFloat { cell.height + gap }
        static var middle: CGFloat { RoomAsk.rail / 2 }
        static func rect(_ y: CGFloat) -> NSRect { NSRect(x: middle - cell.width / 2, y: y, width: cell.width, height: cell.height) }
    }
    struct Place: Equatable { var y: CGFloat, height: CGFloat }

    /// Where each entry stands; nil: not there while folded.
    static func places(_ list: [SideEntry], _ z: Sizes, folded: Bool, room: CGFloat = 0) -> (places: [Place?], height: CGFloat) {
        if folded { return rail(list) }
        var y = Sizes.top, out: [Place?] = [], first = true, wasHeading = false
        func put(_ h: CGFloat, before: CGFloat = 0, after: CGFloat = 0) { y += before; out.append(Place(y: y, height: h)); y += h + after }
        for e in list {
            switch e.kind {
            case .section, .group:
                put(z.heading, before: first ? 8 : 16, after: 4)
                wasHeading = true
            case .project:
                put(z.project, before: wasHeading ? 0 : 8)
                wasHeading = false
            case .session:
                put(z.session)
                wasHeading = false
            case .shell:
                put(z.shell)
                wasHeading = false
            case .empty:
                // in the middle of what is seen of the list
                let h = max(280, room)
                out.append(Place(y: 0, height: h))
                return (out, h)
            }
            first = false
        }
        return (out, y + Sizes.bottom)
    }

    /// Only drawings and lanterns; a shell has nothing to say there, and its project's cell stands for it. A group is a project with its sessions, or one of the inbox's; projects with nothing open
    /// follow each other like the rows of one.
    private static func rail(_ list: [SideEntry]) -> (places: [Place?], height: CGFloat) {
        var y: CGFloat = 0, out: [Place?] = [], first = true, wasSession = false, turns = false
        for (i, e) in list.enumerated() {
            var starts = false
            switch e.kind {
            case .section, .shell, .empty: out.append(nil); continue
            case .group: turns = true; out.append(nil); continue
            case .project: starts = wasSession || list.indices.contains(i + 1) && list[i + 1].session != nil
            case .session: starts = turns
            }
            if !first { y += Rail.gap + (starts ? Rail.group : 0) }
            out.append(Place(y: y, height: Rail.cell.height))
            y += Rail.cell.height
            first = false; turns = false; wasSession = e.session != nil
        }
        return (out, y + Sizes.bottom)
    }
}
