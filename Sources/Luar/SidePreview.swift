import AppKit

// The sidebar and the window around it as pictures, with the prototype's own days in them, and what a picture can't
// show as checks. Nothing here runs in the app.
//
//   LUAR_LOOK=paper Luar --component-png side <file.png> [--light] [--busy] [--inbox] [--folded] [--size 1440x900]
//       [--width 284] [--pins all|none] [--shells few|many] [--in "npm run dev"] [--accounts 2] [--shut Ledger] [--page Kiln] [--point studio] [--hover "Export"] [--empty] [--backdrop dusk]
//   LUAR_LOOK=paper Luar --component-png side check
//   LUAR_LOOK=paper Luar --window-png <file.png> --demo --sample normal|busy [--size 1440x900] [--folded] [--inbox]

@MainActor
enum SideSample {
    private static let projects: [(String, String, String, Bool)] = [
        ("ledger", "Ledger", "p-book", true), ("harbor", "Harbor", "p-map", true), ("fieldnotes", "Fieldnotes", "p-leaf", false), ("postbox", "Postbox", "p-chat", false),
        ("kiln", "Kiln", "p-paint", false), ("orchard", "Orchard data pipeline and nightly imports", "p-cloud", false),
    ]
    private typealias S = SessionFace.State
    private typealias Line = (project: String, title: String, state: S, unseen: Bool, line: String, minutes: Double, account: String, helpers: Int)
    private static let sessions: [Line] = [
        ("harbor", "Queue uploads while offline", .working, false, "Writing the retry timing", 2.2, "work", 1),
        ("harbor", "Fix the flaky berth calendar test", .needs, true, "Wants to run the browser tests", 3.1, "work", 0),
        ("ledger", "Move every invoice to the 2027 tax rules without touching old ones", .working, false, "Comparing 1,204 old totals", 6.2, "studio", 0),
        ("ledger", "Export statements as CSV", .done, true, "Edited 4 files, all tests pass", 6.1, "studio", 0),
        ("fieldnotes", "Draft the 2.4 release notes", .seen, false, "The draft is ready to read", 61, "personal", 0),
        ("fieldnotes", "Photos over 20 MB never sync", .stopped, false, "Stopped: the build failed 3 times", 18.1, "personal", 0),
        ("kiln", "Retire the old button", .idle, false, "Ready for your next message", 1201, "work", 0),
        ("postbox", "Warm up the new sending domain", .resting, false, "Out of usage until 9:00 pm", 52.1, "spare", 0),
    ]
    private static let more: [Line] = [
        ("harbor", "Let harbour masters drag a booking to another berth on the map", .needs, true, "Wants to change the bookings table", 9.1, "client", 0),
        ("harbor", "Send every reminder exactly once, even when two workers wake up together", .working, false, "Comparing three ways to lock a job", 21.4, "research", 3),
        ("kiln", "Replace every hard-coded colour with a token, one component at a time", .working, false, "Checking contrast on 46 components", 45.2, "client", 1),
        ("orchard", "Find out why last night’s import finished two hours late", .needs, true, "Wants to read the production logs", 1.1, "nightly", 0),
        ("orchard", "Load 2019 to 2024 from the old warehouse, one month at a time", .working, false, "Loading August 2021, 32 of 72 months", 152, "nightly", 0),
        ("postbox", "Send a failed receipt again after an hour", .done, true, "Edited 3 files, all tests pass", 12.1, "client", 0),
    ]
    private static let accounts: [SideAccount] = [
        .init(id: "work", name: "Work", crest: "whirl", used: 0.38, standing: .fine, words: "Lasts until its reset at 4:40 pm"),
        .init(id: "personal", name: "Personal", crest: "plum", used: 0, standing: .loggedOut, words: "Logged out"),
        .init(id: "studio", name: "Studio", crest: "ginkgo", used: 0.77, standing: .early, words: "Runs out 18 minutes before its reset"),
        .init(id: "spare", name: "Spare", crest: "moon", used: 1, standing: .out, words: "Out of usage until 9:00 pm"),
        .init(id: "client", name: "Client", crest: "pine", used: 0.29, tight: 0.96, words: "Lasts until its reset at 5:20 pm", week: "Week 96% used, resets Sunday, 9:00 am"),
        .init(id: "nightly", name: "Nightly jobs", crest: "feathers", used: 0.88, standing: .early, words: "Runs out 42 minutes before its reset"),
        .init(id: "research", name: "Research and writing", crest: "fan", used: 0.07),
    ]

    static func make(busy: Bool, accounts n: Int? = nil, now: Date = Date()) -> SideData {
        var d = SideData()
        // the prototype's own order on each day
        let order = busy ? ["ledger", "harbor", "fieldnotes", "orchard", "kiln", "postbox"] : ["ledger", "harbor", "fieldnotes", "postbox", "kiln", "orchard"]
        d.projects = order.compactMap { id in projects.first { $0.0 == id } }.map { SideProject(path: "/demo/" + $0.0, name: $0.1, drawing: $0.2, pinned: $0.3) }
        let words: [S: String] = [.working: "Working", .needs: "Needs you", .stopped: "Stopped", .done: "Done", .seen: "Done", .idle: "Idle", .resting: "Resting"]
        d.sessions = (sessions + (busy ? more : [])).enumerated().map { i, s in
            let f = SessionFace(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", i + 1))!, title: s.title, state: s.state, line: s.line,
                                since: now.addingTimeInterval(-s.minutes * 60), subagents: s.helpers, word: words[s.state]!)
            return SideSession(face: f, project: "/demo/" + s.project, projectName: projects.first { $0.0 == s.project }!.1, account: s.account, unseen: s.unseen)
        }
        d.accounts = Array(accounts.prefix(n ?? (busy ? 7 : 4)))
        d.selected = d.sessions[busy ? 9 : 0].id
        d.wantsYou = SessionFace.wantingYou(d.sessions.map(\.face))
        return d
    }
}

@MainActor
enum SidePreview {
    static func value(_ flag: String) -> String? {
        let a = CommandLine.arguments
        return a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil }
    }
    static func size(_ fallback: NSSize) -> NSSize {
        let p = (value("--size") ?? "").split(separator: "x").compactMap { Double($0) }
        return p.count == 2 ? NSSize(width: p[0], height: p[1]) : fallback
    }

    /// The desk with the sidebar and an empty sheet.
    static func render(to path: String, dark: Bool) {
        guard Look.paper else { print("needs LUAR_LOOK=paper"); exit(2) }
        if path == "check" { SideChecks.run() }
        #if DEBUG
        if path == "live" { WindowChecks.run() }
        if path == "shells" { SideShellsChecks.run() }
        if path == "whole" { WholeWindowPicture.run() }
        #endif
        let args = CommandLine.arguments, z = size(NSSize(width: 1440, height: 900))
        let bar = SideColumn(frame: .zero), stage = TerminalStage(emptyView: NSView()), panel = NSView()
        let f = SheetFrame(sidebar: bar, stage: stage, panel: panel)
        f.state.isPage = true
        f.state.folded = args.contains("--folded")
        if let w = value("--width").flatMap(Double.init) { f.state.sideWidth = CGFloat(w) }
        f.onRoom = { _, _ in bar.fold(f.isFolded, animated: false) }
        f.frame = NSRect(origin: .zero, size: z)
        f.setBackdrop(value("--backdrop"))
        if args.contains("--inbox") { bar.setStyle(.inbox, animated: false) }
        var d = SideSample.make(busy: args.contains("--busy"), accounts: value("--accounts").flatMap(Int.init))
        if args.contains("--empty") { d.projects = []; d.sessions = []; d.wantsYou = 0; d.selected = nil }
        pin(&d, value("--pins"))
        shells(&d, value("--shells"))
        if let n = value("--in") { d.selected = d.shells.first { $0.name.hasPrefix(n) }?.id }
        if args.contains("--home") { d.selected = nil; d.box = .home }
        if let p = value("--page") { d.selected = nil; d.page = d.projects.first { $0.name == p }?.path }
        if let p = value("--shut"), let path = d.projects.first(where: { $0.name == p })?.path { bar.setShut([path]) }
        bar.show(d)
        bar.fold(f.isFolded, animated: false)
        let lights = SideLights()
        lights.frame = NSRect(x: 12, y: 16, width: 52, height: 12)
        f.addSubview(lights)
        f.layoutSubtreeIfNeeded()
        bar.reveal()
        if let h = value("--hover") { for case let r as SideRow in bar.list.rows.values where r.title.hasPrefix(h) { r.isHovered = true }; for r in bar.top.starts where r.title.hasPrefix(h) { r.isHovered = true } }
        if let a = value("--point") { bar.pointForPicture(a) }
        PreviewKit.render(f, size: z, dark: dark, to: path)
    }

    /// `--shells few|many`: what runs, what is news, what went wrong and what has ended.
    static func shells(_ d: inout SideData, _ how: String?) {
        guard let how else { return }
        func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-9%011d", n))! }
        d.shells = [SideShell(id: id(1), project: "/demo/ledger", name: "npm run dev", runs: true), SideShell(id: id(2), project: "/demo/ledger", name: "Shell 2"),
                    SideShell(id: id(3), project: "/demo/harbor", name: "npm test -- --grep \"berth calendar\"", news: true), SideShell(id: id(4), project: "/demo/orchard", name: "Shell in nightly")]
        guard how == "many" else { return }
        d.shells += [SideShell(id: id(5), project: "/demo/harbor", name: "xcodebuild -scheme Harbor -destination generic/platform=iOS build", news: true, failed: true), SideShell(id: id(6), project: "/demo/harbor", name: "Logs of the ferry server", runs: true),
                     SideShell(id: id(7), project: "/demo/harbor", name: "Shell 4", ended: true), SideShell(id: id(8), project: "/demo/fieldnotes", name: "Shell"), SideShell(id: id(9), project: "/demo/fieldnotes", name: "Shell 2 in web")]
    }
    /// `--pins all|none`: another day's pins than the sample's own two.
    static func pin(_ d: inout SideData, _ how: String?) {
        guard let how else { return }
        for i in d.projects.indices { d.projects[i].pinned = how == "all" }
    }

    /// Stand in for the window's own lights.
    private final class SideLights: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            for (i, hex) in [0xEC6A5E, 0xF4BF4F, 0x61C554].enumerated() {
                NSColor(hex: UInt32(hex)).setFill()   // design-lint:allow stand-in for the system's traffic lights
                NSBezierPath(ovalIn: NSRect(x: CGFloat(i) * 20, y: 0, width: 12, height: 12)).fill()
            }
        }
    }
}

// MARK: - Checks

/// What stands where, what holds still and what fits, asked of the plain values and of real rows off screen.
@MainActor
enum SideChecks {
    static func run() -> Never {
        var failed = 0, n = 0
        func check(_ ok: Bool, _ what: String) { n += 1; if !ok { failed += 1; print("FAIL \(what)") } }
        let day = SideSample.make(busy: false), busy = SideSample.make(busy: true), z = SideList.Sizes()

        // Projects, as the prototype has them
        let p = SideList.entries(day, .projects), places = SideList.places(p, z, folded: false).places
        check(p.prefix(4).map(\.key.first) == ["h", "p", "s", "s"], "pinned first, then its sessions")
        check(places.prefix(7).map { $0?.y } == [12, 40, 72, 120, 176, 208, 256], "rows stand where the prototype has them (\(places.prefix(7).map { $0?.y ?? -1 }))")
        let rail = SideList.places(p, z, folded: true).places
        let cells = zip(p, rail).compactMap { e, r in r.map { (e, $0.y) } }, steps = zip(cells, cells.dropFirst()).map { ($1.0.project != nil, $1.1 - $0.1) }
        check(steps.allSatisfy { $0.0 || $0.1 == SideList.Rail.step }, "on the rail a session is one step below what stands above it")
        check(Set(steps.map(\.1)) == [SideList.Rail.step, SideList.Rail.step + SideList.Rail.group], "one step in a group, one larger one between two (\(steps.map(\.1)))")
        let closed = SideList.entries(day, .projects, shut: ["/demo/harbor"])
        check(!closed.contains { $0.session?.project == "/demo/harbor" }, "a closed project hides its sessions")
        var says = false
        if case .project(_, false, .wants)? = closed.first(where: { $0.key == "p:/demo/harbor" })?.kind { says = true }
        check(says, "a closed project says that something in it wants you")
        let strings = p.compactMap { e -> Bool? in if case .session(let s, let more, _) = e.kind, s.project == "/demo/harbor" { return more }; return nil }
        check(strings == [true, false], "the string ends at the last lantern")

        // Pinned, some, all and none: the pin stands with what is pinned, the menu with the last heading there is
        func heads(_ how: String?) -> [String] {
            var d = day
            SidePreview.pin(&d, how)
            return SideList.entries(d, .projects).compactMap { if case .section(let n, let menu) = $0.kind { return n + (menu ? " +" : "") }; return nil }
        }
        check(heads(nil) == ["Pinned", "Projects +"] && heads("all") == ["Pinned +"] && heads("none") == ["Projects +"], "the headings (\(heads(nil)), \(heads("all")), \(heads("none")))")

        // Inbox
        let i = SideList.entries(busy, .inbox)
        check(i.filter { $0.group == "needs" && $0.session != nil }.count == 4, "a stop is in Needs you as well")
        check(i.first { $0.session != nil }?.session?.face.line == "Wants to read the production logs", "the newest question is on top")
        let counts = i.compactMap { e -> Int? in if case .group(_, _, let c) = e.kind { return c }; return nil }
        check(counts == [4, 5, 3, 2], "counts of the groups \(counts)")
        func turns(_ l: [SideEntry]) -> Int { let y = SideList.places(l, z, folded: true).places.compactMap { $0?.y }; return zip(y, y.dropFirst()).filter { $1 - $0 > SideList.Rail.step }.count }
        check(turns(i) == 3, "a larger step between two groups on the rail (\(turns(i)))")
        var few = day
        few.sessions = day.sessions.filter { $0.face.state == .needs || $0.face.state == .idle }
        check(turns(SideList.entries(few, .inbox)) == 1, "none for a group with nothing in it")
        check(!SideList.entries(few, .inbox).contains { if case .group("working", _, _) = $0.kind { return true }; return false }, "a group with nothing in it isn't there")
        few.sessions = []
        var emptied = false
        if case .empty(false, _)? = SideList.entries(few, .inbox).first?.kind { emptied = true }
        check(emptied, "with nothing at all the inbox says so once")
        few.projects = []; few.box = .home
        if case .empty(true, _)? = SideList.entries(few, .projects).first?.kind { emptied = true } else { emptied = false }
        check(emptied, "with a prompt box on the sheet the empty list points to it")

        // Inside a project the latest change is on top; the projects stay where they are
        var turn = day
        let two = day.sessions.filter { $0.project == "/demo/harbor" }, last = SideList.latest(two).last!
        turn.sessions[turn.sessions.firstIndex { $0.id == last.id }!].face.since = Date()
        let moved = SideList.entries(turn, .projects)
        check(two.count > 1 && moved.compactMap { $0.session }.first { $0.project == "/demo/harbor" }?.id == last.id, "a session that begins a turn goes to the top of its project")
        check(moved.compactMap { $0.project?.path } == p.compactMap { $0.project?.path }, "and no project moves for it")

        // Nothing moves under a hand
        var held = HeldList(p.map(\.key))
        _ = held.hold(.pointer, true)
        var less = day, new = day.sessions[0]
        less.sessions.removeFirst()
        new.face = SessionFace(id: UUID(), title: "New", state: .working, line: "", since: Date(), subagents: 0, word: "")
        less.sessions.append(new)
        let after = SideList.entries(less, .projects)
        check(!held.want(after.map(\.key)) && held.shown == p.map(\.key), "the list stands still while the pointer is over it")
        check(SideList.fresh(shown: p, wanted: after) == 1, "1 new")
        check(held.hold(.pointer, false) && held.shown == after.map(\.key), "and catches up when it leaves")
        var asks = day
        asks.sessions[0].face.state = .needs
        check(SideList.fresh(shown: SideList.entries(day, .inbox), wanted: SideList.entries(asks, .inbox)) == 1, "in the inbox a session that changes groups is news too")

        // The shelf on the rail
        check(SideShelf.firsts(busy.accounts).map(\.id) == ["personal", "studio", "nightly"], "the three accounts that say most")
        check(SideShelf.firsts(day.accounts).count == 4, "four fit")

        // Real rows
        let bar = SideColumn(frame: NSRect(x: 0, y: 0, width: 284, height: 900))
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 284, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
        w.contentView = bar
        bar.show(busy)
        bar.layoutSubtreeIfNeeded()
        let first = SideList.session(busy.sessions[0].id), row = bar.list.rows[first] as? SideSessionRow
        check(row != nil && row!.isDescendant(of: bar.list), "a row per session")
        check(row?.accessibilityLabel()?.contains("Claude is working") == true, "said in words")
        bar.pointer(true)
        var gone = busy
        gone.sessions.removeFirst()
        bar.show(gone)
        check(row?.isGap == true && bar.list.rows.count == SideList.entries(busy, .projects).count, "a closed one leaves its gap")
        check(!bar.order.contains(busy.sessions[0].id), "and has no number any more")
        bar.pointer(false)
        check(bar.list.rows[first] == nil, "until the pointer has left")
        bar.fold(true, animated: false)
        bar.layoutSubtreeIfNeeded()
        var middles = Set<CGFloat>(), widths = Set<CGFloat>()
        for case let r as SideRow in bar.list.rows.values {
            if case .view(let v) = r.leading { middles.insert(v.convert(NSPoint(x: v.bounds.midX, y: 0), to: bar).x) }
            widths.insert(r.frame.width)
        }
        middles.insert(bar.top.flip.frame.midX)
        for r in bar.top.starts { middles.insert(r.mark.convert(NSPoint(x: r.mark.bounds.midX, y: 0), to: bar).x); widths.insert(r.frame.width) }
        check(middles == [SideList.Rail.middle] && widths == [SideList.Rail.cell.width], "folded, everything stands on one line and is as wide (\(middles), \(widths))")
        bar.setLights(end: nil, animated: false)
        bar.layoutSubtreeIfNeeded()
        check(bar.top.flip.convert(bar.top.flip.bounds, to: bar).midY == SideTopRow.level, "without the lights the first one is level with the sheet's controls")
        /// The rail's first cells and the list's first, from the top.
        func tops() -> [NSRect] { ([bar.top.flip] + bar.top.starts as [NSView] + bar.list.rows.values.compactMap { $0 as? SideProjectRow }.sorted { $0.frame.minY < $1.frame.minY }.prefix(1)).map { $0.convert($0.bounds, to: bar) } }
        for end in [nil, 64] as [CGFloat?] {
            bar.setLights(end: end, animated: false); bar.layoutSubtreeIfNeeded()
            let c = tops(), steps = zip(c, c.dropFirst()).map { $1.minY - $0.minY }
            check(Set(c.map(\.size)) == [SideList.Rail.cell] && Set(c.map(\.midX)) == [SideList.Rail.middle] && steps == [SideList.Rail.step, SideList.Rail.step, SideList.Rail.step + SideList.Rail.group],
                  "the switch, new and search are the rail's first group, lights at \(end ?? 0) (\(c))")
        }
        check(bar.top.starts.map(\.toolTip) == ["New session (⌘N)", "Search (⌘K)"], "on the rail their names are in the tip (\(bar.top.starts.map(\.toolTip)))")

        do {
            let bar = SideColumn(frame: NSRect(x: 0, y: 0, width: 284, height: 900))
            w.contentView = bar
            bar.show(busy)
            /// Where each thing begins, from the window's edge, by the layout: drawings and lanterns, headings, rings, words.
            func edges() -> (drawings: Set<CGFloat>, headings: Set<CGFloat>, words: Set<CGFloat>, ring: CGFloat) {
                bar.layoutSubtreeIfNeeded()
                var d = Set<CGFloat>(), h = Set<CGFloat>(), t = Set<CGFloat>()
                for v in bar.list.rows.values {
                    if let r = v as? SideRow, case .view(let l) = r.leading { d.insert(l.convert(NSPoint(x: l.bounds.midX, y: 0), to: bar).x - 10); t.insert(r.convert(NSPoint(x: SideRow.words, y: 0), to: bar).x) }
                    if let s = v as? SideHeading { h.insert(s.label.convert(NSPoint(x: DT.Space.s8, y: 0), to: bar).x) }
                }
                return (d, h, t, busy.accounts.first.flatMap { bar.ring(of: $0.id) }.map { $0.convert($0.bounds, to: bar).minX } ?? -1)
            }
            for wide in [RoomAsk.sideMin, 284, RoomAsk.sideMax] {
                bar.setFrameSize(NSSize(width: wide, height: 900))
                for style in [SideStyle.projects, .inbox] {
                    bar.setStyle(style, animated: false)
                    let e = edges(), x = SideList.Edge.x
                    check(e.drawings == [x] && e.headings == [x] && e.words == [x + 32] && e.ring == x, "\(style), \(Int(wide)) wide: all of it begins \(Int(x)) from the edge (\(e))")
                }
            }
            // New session and Search: a project's row in everything, wherever the list is and whatever it shows
            for wide in [RoomAsk.sideMin, 284, RoomAsk.sideMax] {
                bar.setFrameSize(NSSize(width: wide, height: 900)); bar.setStyle(.projects, animated: false); bar.layoutSubtreeIfNeeded()
                bar.list.enclosingScrollView?.contentView.setBoundsOrigin(.zero)
                func at() -> [NSRect] { bar.top.starts.map { $0.convert($0.bounds, to: bar) } }
                let first = at(), project = bar.list.rows.values.first { $0 is SideProjectRow }!, heading = bar.list.rows["h:Pinned"]!
                check(first.allSatisfy { $0.minX == project.convert(project.bounds, to: bar).minX && $0.size == project.frame.size }, "\(Int(wide)) wide: as wide and high as a project's row (\(first))")
                check(bar.top.starts.allSatisfy { r in r.mark.convert(NSPoint(x: r.mark.bounds.midX, y: 0), to: bar).x == SideList.Edge.middle }, "\(Int(wide)) wide: their drawings on the projects' line")
                check(bar.top.views.frame.maxX == first[0].maxX, "\(Int(wide)) wide: the switch ends where they do")
                check(bar.top.views.frame.minX > bar.top.fold.frame.maxX + DT.Space.s8, "\(Int(wide)) wide: air between the two buttons at the top")
                check(first[0].minY == SideTopRow.height && first[1].minY == first[0].maxY && heading.convert(heading.bounds, to: bar).minY == first[1].maxY + DT.Space.s12, "\(Int(wide)) wide: under the top row, and the list after them")
                bar.list.enclosingScrollView?.contentView.setBoundsOrigin(NSPoint(x: 0, y: 120)); bar.layoutSubtreeIfNeeded()
                check(at() == first, "\(Int(wide)) wide: they stay while the list scrolls")
                bar.setStyle(.inbox, animated: false); bar.layoutSubtreeIfNeeded()
                check(at() == first, "\(Int(wide)) wide: and in the inbox")
            }
            var home = busy
            home.selected = nil; home.box = .home
            bar.setStyle(.projects, animated: false)
            bar.showNow(home); bar.layoutSubtreeIfNeeded()
            /// Everything that is lit, by its name.
            func lit() -> [String] { (bar.top.starts + bar.list.rows.values.compactMap { $0 as? SideRow }).filter { $0.isSelected && !$0.isHidden }.map(\.title) }
            for on in [false, true] {
                bar.fold(on, animated: false); bar.layoutSubtreeIfNeeded()
                let how = on ? "on the rail" : "open"
                bar.showNow(home); check(lit() == ["New session"] && bar.top.new.isAccessibilitySelected(), "\(how), at Home New session is lit, and only it (\(lit()))")
                var at = home
                at.box = .none; bar.showNow(at); check(lit() == [], "\(how), nothing chosen and no Home yet (at launch): nothing is lit (\(lit()))")
                at.box = .project; at.page = "/demo/kiln"; bar.showNow(at); check(lit() == ["Kiln"], "\(how), a project's page: the project (\(lit()))")
                at.page = nil; at.selected = busy.sessions[1].id; at.box = .none; bar.showNow(at); check(lit() == [busy.sessions[1].face.title], "\(how), a session: its row (\(lit()))")
                at.box = .home; bar.showNow(at); check(lit() == [busy.sessions[1].face.title], "\(how), a session that is coming while Home is still there: its row alone (\(lit()))")
                bar.showNow(home); bar.setStyle(.inbox, animated: false); check(lit() == ["New session"], "\(how), in the inbox too (\(lit()))"); bar.setStyle(.projects, animated: false)
            }
            bar.fold(false, animated: false); bar.layoutSubtreeIfNeeded()
            check(bar.top.starts.map { $0.accessibilityLabel() } == ["New session", "Search"] && bar.top.starts.map { $0.accessibilityHelp() } == ["⌘N", "⌘K"] && bar.top.starts.allSatisfy { $0.accessibilityRole() == .button && $0.isFocusable && $0.toolTip == nil },
                  "two buttons with their keys")
            bar.showNow(busy)
            bar.setStyle(.projects, animated: false)
            bar.setFrameSize(NSSize(width: 284, height: 900))
            bar.setLights(end: nil, animated: false); bar.layoutSubtreeIfNeeded()
            check(bar.top.fold.frame.minX + (bar.top.fold.frame.width - bar.top.fold.iconSize) / 2 == SideList.Edge.x, "without the lights the first button does too")
            bar.setLights(end: 64, animated: false); bar.layoutSubtreeIfNeeded()

            // Pinned while it is shown: the same rows elsewhere, and the buttons with the heading that is left
            let kiln = bar.list.rows[SideList.project("/demo/kiln")]
            var pins = busy
            for i in pins.projects.indices { pins.projects[i].pinned = true }
            bar.showNow(pins); bar.layoutSubtreeIfNeeded()
            let pinned = bar.list.rows["h:Pinned"] as? SideHeading
            check(kiln != nil && bar.list.rows[SideList.project("/demo/kiln")] === kiln, "a project that is pinned keeps its row")
            check(bar.list.rows["h:Projects"] == nil && pinned?.label.mark == "pin-filled" && pinned?.label.accessory != nil, "all pinned: one heading, with its pin and the buttons")
            bar.showNow(busy); bar.layoutSubtreeIfNeeded()
            check((bar.list.rows["h:Projects"] as? SideHeading)?.label.accessory != nil && (bar.list.rows["h:Projects"] as? SideHeading)?.label.mark == nil && pinned?.label.accessory == nil, "and they go back to Projects")
        }

        #if DEBUG
        // Pointed at, a row's name ends before its buttons: every kind of row, in every state, width and text size (RowRoom.swift)
        do {
            var full = busy
            SidePreview.shells(&full, "many")
            for (name, r) in RowRoom.others() { for wide in [300, 420] as [CGFloat] {
                w.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 60))
                w.contentView!.addSubview(r)
                r.frame = NSRect(x: 0, y: 0, width: wide, height: r.intrinsicContentSize.height)
                let bad = RowRoom.wrong(r) { r.isHovered = $0 }
                check(bad == [], "\(name), \(Int(wide)) wide: its name ends before what comes up (\(bad?.joined(separator: "; ") ?? "nothing came up"))")
            } }
            let size = LuarSettings.uiTextSize
            defer { LuarSettings.uiTextSize = size }
            for text in LuarSettings.TextSize.allCases {
                LuarSettings.uiTextSize = text
                for wide in [RoomAsk.sideMin, RoomAsk.sideMax] { for style in [SideStyle.projects, .inbox] { for shut in [false, true] where !shut || style == .projects {
                    let bar = SideColumn(frame: NSRect(x: 0, y: 0, width: wide, height: 900))
                    w.contentView = bar
                    bar.setStyle(style, animated: false)
                    if shut { bar.setShut(Set(full.projects.map(\.path))) }
                    bar.show(full); bar.layoutSubtreeIfNeeded()
                    var asked = 0
                    for case let r as SideRow in bar.list.rows.values.sorted(by: { $0.frame.minY < $1.frame.minY }) {
                        for chosen in [false, true] {
                            r.isSelected = chosen
                            let bad = RowRoom.wrong(r) { r.isHovered = $0 }
                            r.isHovered = true
                            check(bad == [], "\(text) text, \(style), \(Int(wide)) wide, \(shut ? "shut, " : "")\(chosen ? "chosen, " : "")“\(r.title)”: its name ends before its buttons (\(bad?.joined(separator: "; ") ?? "no buttons came"))")
                            if let s = r as? SideSessionRow, let acts = r.accessories.first { check(s.secondForChecks.minY >= acts.frame.maxY - DT.Space.s4, "\(text) text: its second line is clear of them (\(s.secondForChecks.minY), \(acts.frame.maxY))") }
                            if let p = r as? SideProjectRow, let e = r.accessories.first { check(p.arrowForChecks.x + 10 <= e.frame.minX, "\(text) text, \(Int(wide)) wide, “\(r.title)”: its arrow stands before them (\(p.arrowForChecks.x), \(e.frame.minX))") }
                            r.isHovered = false
                            let rest = RowRoom.wrong(r)
                            check(rest ?? [] == [], "\(text) text, \(Int(wide)) wide, “\(r.title)”: and before what stands there at rest (\(rest ?? []))")
                            asked += 1
                        }
                    }
                    check(asked > 10, "rows were asked (\(asked))")
                } } }
            }
        }
        #endif

        print(failed == 0 ? "side: all \(n) checks passed" : "side: \(failed) of \(n) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
