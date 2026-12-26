import AppKit

// What ⌘K lists and in what order (docs/redesign/prototype/sheets.js, `rowsFor`). No views: PaletteView draws it,
// PaletteList keeps the rows, PalettePreview says more about the chosen one.
//
// With nothing typed: what needs you, four projects, open sessions, commands, past sessions, and sessions outside the app.
// Typing finds the best match first, then the same groups, and ends with what the words themselves could start.

/// What a row is about.
enum PaletteKind {
    case session(PaletteSession)
    case project(String)
    /// A server or a command that runs in a project.
    case served(Served)
    case past(PastSession)
    case outside(OutsideSession)
    case command(Commands.Row)
    case setting(PaletteSetting)
    /// "Ask Claude …": a new session that starts with the words.
    case ask(String, project: String)
    /// A pasted issue link: start from it in a folder, or in one to be chosen.
    case issue(GitHubIssue, folder: String?)
    /// Still loading, or it couldn't be read.
    case note
    case create(String)
    case choose
    /// Shows the rest of a group.
    case more(String)
}

/// One thing that can be found, with its letters prepared once.
final class PaletteEntry {
    let kind: PaletteKind, key: String
    let name: String, sub: String
    /// At the row's end: a time, a number of sessions. `hot`: a shortcut, only on the chosen row.
    let end: String, hot: Bool
    let nameKey: FuzzyText, subKey: FuzzyText?, inside: FuzzyText?
    /// Sinks among equals: a setting less than a past session, and so on.
    let back: Double
    /// Typed, it comes first ("import" finds Bring in sessions).
    let alias: String?
    var dimmed = false

    init(_ kind: PaletteKind, key: String, name: String, sub: String = "", end: String = "", hot: Bool = false, inside: [String?] = [], back: Double = 0, dimmed: Bool = false, alias: String? = nil) {
        self.kind = kind; self.key = key; self.name = name; self.sub = sub; self.end = end; self.hot = hot; self.back = back; self.dimmed = dimmed; self.alias = alias
        nameKey = FuzzyText(name)
        subKey = sub.isEmpty ? nil : FuzzyText(sub)
        let more = inside.compactMap { $0 }
        self.inside = more.isEmpty ? nil : FuzzyText(([name, sub] + more).joined(separator: " "))
    }
}

/// A row as it is drawn.
struct PaletteRow: Equatable {
    enum Lead: Equatable { case lantern(LanternState), sign(SignState), drawing(String, own: String?), icon(String), picture(String) }
    var key: String, lead: Lead, name: String, sub: String, end: String
    var nameHits: [NSRange] = [], subHits: [NSRange] = []
    var keepsSub = false, dimmed = false, isMore = false
    /// Said aloud instead of the words on it.
    var spoken = ""
}

enum PaletteItem {
    case header(String, count: Int?)
    case entry(PaletteEntry)
    var entry: PaletteEntry? { if case .entry(let e) = self { return e }; return nil }
    var key: String { switch self { case .header(let t, _): return "h:" + t; case .entry(let e): return e.key } }
}

@MainActor final class PalettePage {
    enum Scope: Equatable { case all, past(String) }
    let scope: Scope
    let source: PaletteSource
    private(set) var items: [PaletteItem] = []
    private(set) var selected = -1
    private(set) var query = PaletteQuery("")
    /// Rows came or changed by themselves.
    var onChange: (() -> Void)?

    // What there is
    private var sessions: [PaletteEntry] = [], needs = Set<String>(), shells: [PaletteEntry] = [], served: [PaletteEntry] = []
    private var projects: [PaletteEntry] = [], commands: [PaletteEntry] = [], here: [PaletteEntry] = [], outside: [PaletteEntry] = [], settings: [PaletteEntry] = []
    private var past: [PaletteEntry] = []
    private var recents: [PastSession] = []
    /// The past sessions of `scope`'s project; nil until they are read.
    private(set) var all: [PastSession]?
    private var opened = Set<String>()
    private var extra: [String] = []
    /// Past the moment in which a wait needs no words.
    var saysLoading = false

    init(source: PaletteSource, scope: Scope = .all) {
        self.source = source
        self.scope = scope
        switch scope {
        case .all:
            recents = source.data.cachedRecentSessions
            gather(first: true)
            build(keep: nil)
            source.data.loadRecentSessions { [weak self] list in
                guard let self else { return }
                self.recents = list
                self.loadPast()
                self.build(keep: self.selectedKey)
                self.onChange?()
            }
        case .past(let folder):
            build(keep: nil)
            source.data.pastSessions(forProject: folder) { [weak self] list in
                guard let self else { return }
                self.all = list
                self.past = Self.entries(list, skipping: [], names: source.data.accounts, project: false)
                self.build(keep: nil)
                self.onChange?()
            }
        }
    }

    // MARK: Gathering

    /// Sessions, projects and what runs, as they stand now; commands and settings only when ⌘K opens.
    private func gather(first: Bool) {
        if first { recentOrder = [] }
        let open = source.sessions, now = Date()
        var count: [String: Int] = [:]
        for s in open where !s.face.isShell { count[s.project, default: 0] += 1 }
        needs = Set(open.filter(\.face.wantsYou).map { "s:" + $0.face.id.uuidString })
        func entry(_ s: PaletteSession) -> PaletteEntry {
            PaletteEntry(.session(s), key: "s:" + s.face.id.uuidString, name: s.face.title, sub: SessionStore.projectName(s.project), end: s.face.age(now: now),
                         inside: [s.face.word, s.face.line, s.account?.displayName, Fmt.shortPath(s.cwd), GitStatusCenter.shared.state(forCwd: s.cwd)?.head.branch])
        }
        sessions = open.filter { !$0.face.isShell }.map(entry)
        shells = open.filter(\.face.isShell).map(entry)
        served = source.served.map { s in
            PaletteEntry(.served(s), key: "v:" + s.id, name: s.name, sub: SessionStore.projectName(s.project), end: s.isUp ? Self.age(s.startedAt, now) : "Stopped",
                         inside: [s.command, s.address, s.sessionName])
        }
        var seen = Set<String>()
        let folders = (extra + source.projects + recents.map { EarlierFolders.key($0.cwd) }).filter { !$0.isEmpty && seen.insert($0).inserted }
        projects = folders.map { project($0, count[$0] ?? 0) }
        outside = source.outside.map { o in
            PaletteEntry(.outside(o), key: "o:" + o.id, name: o.name.isEmpty ? o.projectName : o.name, sub: Self.whereabouts(o), end: Self.age(o.statusChangedAt.flatMap { o.ended ? $0 : nil } ?? o.startedAt, now),
                         inside: [o.projectName, o.account.displayName, "outside"])
        }
        if first {
            let rows = source.commands(), start = Commands.paletteStart
            commands = rows.filter { $0.detail == nil }.map(Self.command).sorted { a, b in (Self.place(a, start)) < (Self.place(b, start)) }
            here = rows.filter { $0.detail != nil }.map(Self.command)
            settings = (PaletteHooks.settings?() ?? []).map { s in
                PaletteEntry(.setting(s), key: "set:" + s.id, name: s.name, sub: s.sub ?? s.page + " settings", inside: [s.words, s.help], back: 14)
            }
        }
        loadPast()
    }
    private static func place(_ e: PaletteEntry, _ start: [Commands.ID]) -> Int {
        if case .command(let r) = e.kind { return start.firstIndex(of: r.id) ?? 99 }
        return 99
    }
    private func project(_ p: String, _ n: Int) -> PaletteEntry {
        PaletteEntry(.project(p), key: "p:" + p, name: SessionStore.projectName(p), sub: Fmt.shortPath(p), end: n == 0 ? "" : n == 1 ? "1 session" : "\(n) sessions", back: -4)
    }
    private static func command(_ r: Commands.Row) -> PaletteEntry {
        let about = Commands.paletteStart.contains(r.id) || r.id == .bringIn ? says[r.id] : nil
        return PaletteEntry(.command(r), key: "c:" + r.id.rawValue, name: r.title, sub: r.why ?? r.detail ?? about ?? "", end: r.key ?? "", hot: true,
                            inside: [r.words], back: (r.detail == nil ? 0 : 4) + (r.isEnabled ? 0 : 30), dimmed: !r.isEnabled, alias: Commands[r.id].alias)
    }
    /// One line about each command you see before typing.
    static let says: [Commands.ID: String] = [
        .newSession: "Start from the home page", .newProject: "A folder, a repository and a first message", .usage: "What is used of each account, and when it resets",
        .activity: "Your year with Claude, day by day", .accounts: "Crests, plans and logins", .theme: "Changes the whole window at once",
        .bringIn: "From the terminal, your editor and Claude’s own app",
        .settings: "Appearance, sessions, notifications and more", .firstSteps: "A walk past what \(AppName.shown) can do, two minutes",
    ]
    static func whereabouts(_ o: OutsideSession) -> String { o.isBackground ? "in the background" : "in " + (o.app ?? "another app") }
    static func age(_ d: Date, _ now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(d)))
        return s < 60 ? "now" : s < 3600 ? "\(s / 60)m" : s < 86_400 ? "\(s / 3600)h" : "\(s / 86_400)d"
    }

    // MARK: Past sessions

    /// Hundreds of prompts: prepared off the main thread and kept until the list is another one.
    private static var kept: (key: String, entries: [PaletteEntry])?
    private static let worker = DispatchQueue(label: "mochi.palette.entries", qos: .userInitiated)
    private(set) var pastPending = false
    private var token = 0

    private func loadPast() {
        guard scope == .all else { return }
        // Those open here are listed as sessions, those running elsewhere as that.
        let elsewhere = Set(source.outside.filter { !$0.ended }.map(\.sessionId))
        let skip = Set(recents.filter { $0.isLive && (source.data.tabId(forClaudeSession: $0.sessionId) != nil || elsewhere.contains($0.sessionId)) }.map(\.path))
        let list = recents, accounts = source.data.accounts
        let key = "\(list.count)|\(list.first?.path ?? "")|\(list.first?.modified.timeIntervalSince1970 ?? 0)|\(list.last?.path ?? "")|\(skip.sorted().joined(separator: ","))|\(list.filter(\.isLive).count)"
        token += 1
        if let k = Self.kept, k.key == key { past = k.entries; pastPending = false; return }
        if list.isEmpty { past = []; pastPending = false; return }
        pastPending = true
        let mine = token
        Self.worker.async {
            let made = Self.entries(list, skipping: skip, names: accounts, project: true)
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated {
                Self.kept = (key, made)
                guard let self, self.token == mine else { return }
                self.past = made
                self.pastPending = false
                self.build(keep: self.selectedKey)
                self.onChange?()
            } }
        }
    }
    private nonisolated static func entries(_ list: [PastSession], skipping: Set<String>, names: [Account], project: Bool) -> [PaletteEntry] {
        let called = Dictionary(names.map { ($0.id, $0.displayName) }, uniquingKeysWith: { a, _ in a })
        return list.filter { !skipping.contains($0.path) }.map { s in
            let prompt = LauncherFormat.oneLine(s.firstPrompt ?? ""), title = LauncherFormat.oneLine(s.title ?? "")
            let name = title.isEmpty ? prompt.isEmpty ? s.sessionId : prompt : title
            return PaletteEntry(.past(s), key: "r:" + s.path, name: name, sub: project ? SessionStore.projectName(EarlierFolders.key(s.cwd)) : title.isEmpty || prompt == title ? "" : prompt,
                                end: LauncherFormat.relative(s.modified), inside: [prompt, called[s.account.id], s.sessionId, days(s.modified)], back: 10)
        }
    }
    /// "harbor yesterday", "ledger last week".
    private nonisolated static func days(_ d: Date) -> String {
        let n = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: d), to: Date()).day ?? 0
        return (n == 0 ? "today" : n == 1 ? "yesterday" : n < 7 ? "this week" : n < 14 ? "last week" : "") + " " + d.formatted(.dateTime.month(.wide).day().weekday(.wide))
    }

    // MARK: Asking

    func setQuery(_ q: String) {
        let next = PaletteQuery(q)
        guard next.text != query.text else { return }
        query = next
        opened = []
        build(keep: nil)
    }

    /// The world moved while ⌘K is open: the same words, the same row chosen.
    func reload() {
        guard scope == .all else { return }
        gather(first: false)
        build(keep: selectedKey)
    }

    /// A folder chosen in the panel: it is a project from now on.
    func add(folder: String) {
        extra.removeAll { $0 == folder }
        extra.insert(folder, at: 0)
        gather(first: false)
        build(keep: selectedKey)
    }

    // MARK: Putting it together

    /// At most this many of a group before "Show more".
    static let most = ["Sessions": 12, "Projects": 8, "Running": 6, "This session": 5, "Commands": 8, "Earlier": 6, "Settings": 5]
    static let earlier = 6

    /// How the recent sessions stand in the list that is up.
    private var recentOrder: [String] = []
    private func build(keep: String?) {
        var out: [PaletteItem] = []
        func group(_ title: String, _ e: [PaletteEntry], count: Int? = nil) {
            guard !e.isEmpty else { return }
            out.append(.header(title, count: count))
            let cap = query.isEmpty ? 10_000 : Self.most[title] ?? 10_000
            if e.count <= cap + 1 || opened.contains(title) { out += e.map(PaletteItem.entry); return }
            out += e.prefix(cap).map(PaletteItem.entry)
            out.append(.entry(PaletteEntry(.more(title), key: "m:" + title, name: "Show \(e.count - cap) more")))
        }
        if case .past(let folder) = scope {
            let found = query.isEmpty ? past : ranked(past).map(\.0)
            group(query.isEmpty ? "Past sessions in \(SessionStore.projectName(folder))" : "Found", found, count: found.count)
        } else if let ref = IssueStart.parse(query.text) {
            issue(ref, &out)
        } else if query.isEmpty {
            issueRef = nil
            let waiting = byNewest(sessions.filter { needs.contains($0.key) }), rest = sessions.filter { !needs.contains($0.key) }
            group("Needs you", waiting)
            group("Projects", Array(projects.prefix(max(4, extra.count))))
            // Sorted as it opens. Then the rows stay where they are, whatever their sessions do: someone is about to click one.
            let stood = Dictionary(recentOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            let recent = Array(rest.enumerated().sorted { (stood[$0.element.key] ?? .max, Self.order($0.element), $0.offset) < (stood[$1.element.key] ?? .max, Self.order($1.element), $1.offset) }.map(\.element).prefix(5))
            recentOrder = recent.map(\.key)
            group("Recent sessions", recent)
            // They have no row in the sidebar: this and the project's page are where they are found.
            group("Shells", Array(shells.prefix(5)))
            group("Commands", commands.filter { Self.place($0, Commands.paletteStart) < 99 } + [chooseEntry])
            group("Earlier", Array(past.prefix(Self.earlier)))
            group("Outside \(AppName.shown)", outside)
        } else {
            issueRef = nil
            found { group($0, $1) }
        }
        items = out
        let was = keep.flatMap { k in out.firstIndex { $0.key == k } }
        selected = was ?? out.firstIndex { $0.entry != nil } ?? -1
    }

    /// Questions before stops, the newest first, as in the inbox.
    private func byNewest(_ e: [PaletteEntry]) -> [PaletteEntry] {
        func face(_ e: PaletteEntry) -> SessionFace? { if case .session(let s) = e.kind { return s.face }; return nil }
        return e.sorted { a, b in
            guard let x = face(a), let y = face(b) else { return false }
            return x.state != y.state ? x.state == .needs : x.since > y.since
        }
    }
    private static func order(_ e: PaletteEntry) -> Int {
        guard case .session(let s) = e.kind else { return 9 }
        switch s.face.state { case .working: return 1; case .done: return 2; case .seen: return 3; case .idle: return 4; default: return 5 }
    }

    private typealias Found = (PaletteEntry, PaletteMatch.Hit)
    private func ranked(_ list: [PaletteEntry]) -> [Found] {
        var good: [Found] = [], loose: [Found] = []
        for e in list {
            guard var h = PaletteMatch.rank(query, name: e.nameKey, sub: e.subKey, inside: e.inside) else { continue }
            if let a = e.alias, let s = PaletteMatch.alias(query, a) { h = .init(score: s, place: .name) }
            h.score -= e.back
            if h.place == .scattered { loose.append((e, h)) } else { good.append((e, h)) }
        }
        // sort is not stable: equals stay in the order they came in
        let pick = good.isEmpty ? loose : good
        return pick.enumerated().sorted { a, b in a.element.1.score != b.element.1.score ? a.element.1.score > b.element.1.score : a.offset < b.offset }.map(\.element)
    }

    private func found(_ group: (String, [PaletteEntry]) -> Void) {
        let waiting = sessions.filter { needs.contains($0.key) }, rest = sessions.filter { !needs.contains($0.key) }
        var projects = projects
        if let typed = typedFolder { projects.removeAll { $0.key == typed.key }; projects.insert(typed, at: 0) }
        var lists: [(String, [Found])] = [
            ("Needs you", ranked(waiting).map { ($0.0, .init(score: $0.1.score + 12, place: $0.1.place)) }), ("Projects", ranked(projects)), ("Sessions", ranked(rest)),
            ("Running", ranked(served + shells)), ("This session", ranked(here)), ("Commands", ranked(commands)), ("Earlier", ranked(past)),
            ("Settings", ranked(settings)), ("Outside \(AppName.shown)", ranked(outside)),
        ]
        if let typed = typedFolder { lists[1].1 = [(typed, .init(score: 1000, place: .name))] + lists[1].1.filter { $0.0.key != typed.key } }
        // Letters scattered through a name are a guess: only when nothing is called what was typed.
        if lists.contains(where: { $0.1.contains { $0.1.place.rawValue >= PaletteMatch.Place.sub.rawValue } }) {
            for i in lists.indices { lists[i].1.removeAll { $0.1.place == .scattered } }
        }
        // A folder's path is not a name: everything lies in some folder. Projects found by it alone stand last, after whatever
        // is called what was typed.
        var byFolder = lists[1].1.filter { $0.1.place != .name }
        if byFolder.count < lists.reduce(0, { $0 + $1.1.count }) { lists[1].1.removeAll { $0.1.place != .name } } else { byFolder = [] }
        var best: Found?
        for (_, l) in lists { if let f = l.first, best == nil || f.1.score > best!.1.score { best = f } }
        if let best { group("Best match", [best.0]) }
        for (t, l) in lists { group(t, l.map(\.0).filter { $0.key != best?.0.key }) }
        group("Projects in such a folder", byFolder.map(\.0))

        var start: [PaletteEntry] = []
        if !isPath {
            if let p = source.here ?? self.projects.first.flatMap({ if case .project(let p) = $0.kind { return p }; return nil }) {
                start.append(PaletteEntry(.ask(query.text, project: p), key: "ask", name: "Ask Claude “\(query.text)”", sub: "in " + SessionStore.projectName(p)))
            }
            start.append(PaletteEntry(.create(query.text), key: "create", name: "New project “\(query.text)”…"))
        }
        start.append(chooseEntry)
        group(best == nil ? "Nothing by that name" : "Or start with it", start)
    }

    private lazy var chooseEntry = PaletteEntry(.choose, key: "choose", name: "Choose folder…", sub: "Start in a folder that isn’t listed")
    private var isPath: Bool { query.text.hasPrefix("/") || query.text.hasPrefix("~") }
    /// A typed path to a real folder is a project.
    private var typedFolder: PaletteEntry? {
        guard isPath else { return nil }
        var path = (query.text as NSString).expandingTildeInPath, dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &dir), dir.boolValue else { return nil }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return projects.first { $0.key == "p:" + path } ?? project(path, 0)
    }

    // MARK: An issue

    private(set) var issueRef: IssueRef?
    private var fetched = IssueStart.Fetch.loading, folders: [String]?

    private func issue(_ ref: IssueRef, _ out: inout [PaletteItem]) {
        if ref != issueRef {
            issueRef = ref; fetched = .loading; folders = nil
            let again = { [weak self] in
                guard let self, self.issueRef == ref else { return }
                self.build(keep: self.selectedKey)
                self.onChange?()
            }
            // an answer that is known already comes back at once, in the middle of this
            IssueStart.fetch(ref) { [weak self] r in DispatchQueue.main.async { MainActor.assumeIsolated { if self?.issueRef == ref { self?.fetched = r; again() } } } }
            let known = projects.compactMap { e -> String? in if case .project(let p) = e.kind { return p }; return nil }
            IssueStart.folders(for: ref.slug, among: known) { [weak self] f in DispatchQueue.main.async { MainActor.assumeIsolated { if self?.issueRef == ref { self?.folders = f; again() } } } }
        }
        let repo = "\(ref.owner)/\(ref.repo)"
        out.append(.header("GitHub issue", count: nil))
        switch fetched {
        case .loading: out.append(.entry(PaletteEntry(.note, key: "i:note", name: "Issue #\(ref.number)", sub: "Reading it from \(repo)", dimmed: true)))
        case .failed(let why): out.append(.entry(PaletteEntry(.note, key: "i:note", name: "Issue #\(ref.number) couldn’t be read", sub: why, dimmed: true)))
        case .loaded(let issue):
            let name = "Start from issue #\(ref.number): " + LauncherFormat.oneLine(issue.title)
            if let folders, !folders.isEmpty {
                for f in folders.prefix(3) { out.append(.entry(PaletteEntry(.issue(issue, folder: f), key: "i:" + f, name: name, sub: "in " + SessionStore.projectName(f)))) }
            } else {
                out.append(.entry(PaletteEntry(.issue(issue, folder: nil), key: "i:choose", name: name, sub: folders == nil ? repo : "Choose the folder it is cloned in")))
            }
        }
        out.append(.entry(chooseEntry))
    }

    // MARK: Choosing

    var selectedEntry: PaletteEntry? { items.indices.contains(selected) ? items[selected].entry : nil }
    var selectedKey: String? { selectedEntry?.key }
    func select(_ i: Int) { if items.indices.contains(i), items[i].entry != nil { selected = i } }
    /// `wraps`: past the last row comes the first (the arrow keys; a page or Home and End stop there).
    func move(_ step: Int, wraps: Bool = true) {
        let rows = items.indices.filter { items[$0].entry != nil }
        guard !rows.isEmpty else { return }
        let at = rows.firstIndex(of: selected) ?? 0
        selected = rows[wraps ? ((at + step) % rows.count + rows.count) % rows.count : max(0, min(rows.count - 1, at + step))]
    }
    /// For ⌘1 to ⌘9.
    func nth(_ n: Int) -> Int? {
        var k = 0
        for (i, it) in items.enumerated() where it.entry != nil { k += 1; if k == n { return i } }
        return nil
    }
    func open(group: String) {
        guard let at = items.firstIndex(where: { $0.key == "m:" + group }) else { return }
        opened.insert(group)
        build(keep: nil)
        select(at)      // the first of the new ones is where "Show more" was
    }

    /// What there is to say when nothing is listed (a project's past sessions).
    var nothing: (art: MEmptyArt, title: String, message: String)? {
        guard case .past(let folder) = scope, items.isEmpty else { return nil }
        let name = SessionStore.projectName(folder)
        guard let all else { return saysLoading ? (.none, "Looking for past sessions", "Reading what was said in \(name).") : nil }
        return all.isEmpty ? (.scene("no-sessions"), "No past sessions yet", "Sessions you run in \(name) show up here.") : (.scene("nothing-found"), "Nothing by that name", "No session in \(name) has “\(query.text)” in it.")
    }

    // MARK: As rows

    /// Every picture a row of today's could need.
    var pictures: [PaletteRow.Lead] {
        let names = projects.prefix(80).compactMap { e -> String? in if case .project(let p) = e.kind { return source.drawing(p) }; return nil }
        let icons = (commands + here).compactMap { e -> PaletteRow.Lead? in if case .command(let c) = e.kind { return c.picture.map { .picture($0) } ?? .icon(c.icon) }; return nil }
        return Set(names).map { .drawing($0, own: nil) } + icons + settings.compactMap { if case .setting(let s) = $0.kind { return .icon(s.icon) }; return nil }
            + LanternState.allCases.map { .lantern($0) } + [.picture("cmd-new-session"), .picture("cmd-new-project"), .picture("cmd-open-folder"), .icon("chevron-down"), .icon("clock")]
    }

    func row(_ i: Int, number: Int? = nil) -> PaletteRow? {
        guard let e = items[i].entry else { return nil }
        var r = PaletteRow(key: e.key, lead: .icon("clock"), name: e.name, sub: e.sub, end: e.hot && i != selected ? "" : e.end)
        r.dimmed = e.dimmed
        switch e.kind {
        case .session(let s):
            r.lead = s.face.isShell ? .sign(.shell) : .lantern(LanternState(rawValue: s.face.state.rawValue) ?? .idle)
            r.keepsSub = true
            r.spoken = s.face.spoken()
        case .project(let p): r.lead = .drawing(source.drawing(p), own: OwnColour.on ? OwnColour.name(project: p) : nil)
        case .served(let s): r.lead = .sign(s.isUp ? .up : s.isBroken ? .bad : .idle); r.keepsSub = true
        case .past: r.lead = .lantern(.seen); r.keepsSub = scope == .all
        case .outside(let o): r.lead = .lantern(o.lantern); r.keepsSub = true
        case .command(let c): r.lead = c.picture.map { .picture($0) } ?? .icon(c.icon)
        case .setting(let s): r.lead = .icon(s.icon)
        case .ask: r.lead = .picture("cmd-new-session"); r.keepsSub = true
        case .create: r.lead = .picture("cmd-new-project")
        case .choose: r.lead = .picture("cmd-open-folder")
        case .issue: r.lead = .picture("cmd-new-session"); r.keepsSub = true
        case .note: r.lead = .icon("clock")
        case .more: r.lead = .icon("chevron-down"); r.isMore = true
        }
        switch e.kind {
        case .ask, .create, .choose, .issue, .note, .more: break
        default:
            if !query.isEmpty {
                r.nameHits = PaletteMatch.marks(query, in: e.name)
                if r.nameHits.isEmpty { r.subHits = PaletteMatch.marks(query, in: e.sub) }
            }
        }
        if let number { r.end = "⌘\(number)" }
        return r
    }

    /// A project's past sessions hold the ones that are open in this window as well: those are gone to, not started twice.
    func openTab(_ s: PastSession) -> UUID? { s.isLive ? source.data.tabId(forClaudeSession: s.sessionId) : nil }

    /// The word on the button.
    var verb: String {
        switch selectedEntry?.kind {
        case .session, .project, .served, .setting: return "Open"
        case .past(let s): return openTab(s) != nil ? "Open" : s.isLive ? "Runs elsewhere" : "Continue"
        case .outside(let o): return o.isBackground ? "Open here" : o.ended ? "Continue here" : o.hostAppPid == nil ? "Runs elsewhere" : "Go to \(o.app ?? "its app")"
        case .command(let r):
            let word = r.title.replacingOccurrences(of: "…", with: "")
            return Commands.paletteStart.contains(r.id) || r.id.page != nil || r.id == .bringIn ? "Open" : word
        case .ask: return "New session"
        case .issue(_, let f): return f == nil ? "Choose folder…" : "New session"
        case .create: return "New project…"
        case .choose: return "Choose folder…"
        case .more: return "Show"
        case .note, nil: return "Open"
        }
    }
    var canGo: Bool {
        switch selectedEntry?.kind {
        case .past(let s): return !s.isLive || openTab(s) != nil
        case .outside(let o): return o.isBackground || o.ended || o.hostAppPid != nil
        case .command(let r): return r.isEnabled
        case .note, nil: return false
        default: return true
        }
    }
    /// Why the chosen row does nothing.
    var whyNot: String? {
        guard !canGo else { return nil }
        switch selectedEntry?.kind {
        case .past, .outside: return "It runs in another app, which can’t be brought forward from here"
        case .command(let r): return r.why ?? "It can’t be done right now"
        default: return "There is nothing to open here"
        }
    }
    /// The project of the chosen row, for "New session in …" and its past sessions; with the folder to start in.
    var project: String? {
        switch selectedEntry?.kind {
        case .session(let s): return s.project
        case .project(let p): return p
        case .served(let s): return s.project
        case .past(let s): return EarlierFolders.key(s.cwd)
        case .outside(let o): return GitWorktree.projectKey(for: o.cwd)
        default: return nil
        }
    }
    /// The line that carries on with this session in any shell.
    var command: String? {
        // as Claude Code itself has it: `claude -a` is only known to shells that load ~/.claude-switch.zsh
        func resume(_ cwd: String, _ a: Account, _ id: String) -> String { BringIn.command(cwd, a, id) }
        switch selectedEntry?.kind {
        case .past(let s): return resume(s.cwd, s.account, s.sessionId)
        case .outside(let o): return o.isBackground ? "claude attach \(o.jobId ?? "")" : resume(o.cwd, o.account, o.sessionId)
        default: return nil
        }
    }
}
