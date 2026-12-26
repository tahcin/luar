#if !MOCHI_LEAN
import AppKit

/// ⌘K off screen, with the prototype's day in it, and its checks. Nothing here runs in the app, nothing of the person's is read.
///
///     MOCHI_LOOK=akari .build/debug/Luar --component-png launcher <file.png> [--light] [--busy] [--size 1440x900] [--back <picture of a window>]
///         [--type har] [--down 3] [--project Harbor] [--say "words"] [--tree] [--past Harbor] [--keys] [--few] [--asked]
///     MOCHI_LOOK=akari … --component-png launcher x --selftest        what is found and listed, every key, and how long a letter takes
@MainActor final class PaletteSample: LauncherData, PaletteSource {
    static let root = Paths.home.path + "/Code/"
    /// Projects by the folders they would have.
    private static func folder(_ id: String) -> String { root + (SideSample.make(busy: true).projects.first { $0.path == "/demo/" + id }?.name ?? id) }
    let day: SideData
    private let few: Bool
    let accounts2: [Account]
    var data: LauncherData { self }
    var onChange: (() -> Void)?
    private(set) var attended: UUID?
    private(set) var listening = false
    var answers = false

    init(busy: Bool, few: Bool = false) {
        self.few = few
        var d = SideSample.make(busy: busy)
        for i in d.projects.indices { d.projects[i].path = Self.root + d.projects[i].name }
        for i in d.sessions.indices { d.sessions[i].project = Self.root + d.sessions[i].projectName }
        day = d
        accounts2 = day.accounts.enumerated().map { i, a in Account(index: i + 1, name: a.name, dir: URL(fileURLWithPath: "/demo/accounts/" + a.id), isPrimary: i == 0) }
    }
    private func account(_ id: String) -> Account { accounts2.first { $0.dir.lastPathComponent == id } ?? accounts2[0] }

    // LauncherData
    var last: [String: String] = [:]
    func lastAccount(for folder: String) -> String? { last[folder] ?? "/demo/accounts/" + (["Ledger": "studio", "Postbox": "spare"][(folder as NSString).lastPathComponent] ?? "work") }
    func setLastAccount(_ accountId: String, for folder: String) { last[folder] = accountId }
    func fiveHour(_ account: Account) -> Limit? { nil }
    var liveSessions: [LauncherSession] { [] }
    func tabId(forClaudeSession sessionId: String) -> UUID? { nil }
    var hasCachedRecentSessions: Bool { true }
    func hasHistory(_ folder: String) -> Bool? { true }
    private static let old: [(String, String, String, String, Double)] = [
        ("harbor", "Let harbour masters move a booking", "Harbour masters need to drag a booking to another berth.", "studio", 2),
        ("fieldnotes", "Make the entry list scroll smoothly", "Scrolling a year of entries stutters.", "work", 2),
        ("harbor", "Speed up the berth map", "The berth map takes three seconds to open on a phone.", "work", 3),
        ("ledger", "Round tax the same way everywhere", "Tax is rounded differently on the invoice and the statement.", "work", 3),
        ("orchard", "Find rows imported twice", "Some rows show up twice since Tuesday.", "work", 3),
        ("kiln", "Document the Menu component", "Write the page for Menu, with examples.", "work", 3),
        ("postbox", "Retry receipts that failed to send", "If a receipt fails to send, try again later.", "studio", 6),
        ("harbor", "", "why does the harbour list jump when a boat leaves?", "work", 9),
    ]
    lazy var cachedRecentSessions: [PastSession] = few ? [] : Self.old.enumerated().map { i, o in
        PastSession(sessionId: "old-\(i)", account: account(o.3), path: "/demo/old-\(i).jsonl", cwd: Self.folder(o.0), modified: Date().addingTimeInterval(-o.4 * 86_400 - Double(i) * 60), startedAt: nil, sizeBytes: 0,
                    firstPrompt: o.2, title: o.1.isEmpty ? nil : o.1, lastPrompt: nil)
    }
    var late = false
    func loadRecentSessions(completion: @escaping ([PastSession]) -> Void) {}
    func pastSessions(forProject folder: String, completion: @escaping ([PastSession]) -> Void) {
        let list = cachedRecentSessions.filter { $0.cwd == folder }
        if !late { DispatchQueue.main.async { completion(list) } }
    }

    // PaletteSource
    var sessions: [PaletteSession] { few ? [] : day.sessions.map { PaletteSession(face: $0.face, project: $0.project, cwd: $0.project, account: account($0.account)) } + [shell] }
    private let shell = PaletteSession(face: { var f = SessionFace(id: UUID(), title: "zsh", state: .idle, line: "Shell", since: Date().addingTimeInterval(-1500), subagents: 0, word: "Shell"); f.isShell = true; return f }(),
                                       project: root + "Harbor", cwd: root + "Harbor", account: nil)
    lazy var outside: [OutsideSession] = few ? [] : [
        OutsideSession(pid: 11, account: accounts2[0], sessionId: "o1", cwd: Self.root + "Harbor", name: "Rename the search index", status: .working, startedAt: Date().addingTimeInterval(-48 * 60), app: "Terminal", hostAppPid: 1, agents: []),
        OutsideSession(pid: 12, account: accounts2[0], sessionId: "o2", cwd: Self.root + "Ledger", name: "Compare two map libraries", status: .idle, startedAt: Date().addingTimeInterval(-7300), app: "VS Code", hostAppPid: 1, agents: []),
    ]
    private static let up: [(String, String, String, String?, Served.Kind)] = [("harbor", "Dev server", "npm run dev", "localhost:5173", .server), ("harbor", "Tests, watching", "npx vitest --watch", nil, .command),
                                                                              ("kiln", "Storybook", "npm run storybook", "localhost:6006", .server)]
    lazy var served: [Served] = few ? [] : Self.up.map {
        Served(id: $0.0 + $0.1, project: Self.folder($0.0), kind: $0.4, name: $0.1, command: $0.2, address: $0.3, startedAt: Date().addingTimeInterval(-7200), memory: 1, starter: .claude, tab: UUID(), sessionName: "Queue uploads while offline", pid: 1, pidStart: 0)
    }
    var projects: [String] { few ? [Self.root + "Harbor"] : day.projects.map(\.path) }
    var here: String? { Self.root + "Harbor" }
    func drawing(_ p: String) -> String { day.projects.first { $0.path == p }?.drawing ?? "p-folder" }
    func ideas(_ project: String) -> [String] { ["Fix whatever makes the calendar test fail", "Explain how a berth booking is saved"] }
    var accounts: [Account] { accounts2 }
    var accountFaces: [PaletteAccount] {
        zip(accounts2, day.accounts).map { a, d in
            PaletteAccount(account: a, crest: d.crest, used: d.used, standing: d.standing, words: d.words.isEmpty ? "Lasts until its reset at 6:10 pm" : d.words, plan: d.id == "client" ? "Team" : "Max")
        }
    }
    func commands() -> [Commands.Row] {
        var f = Commands.Facts()
        f.session = .init(title: "Queue uploads while offline", working: true, cwd: Self.root + "Harbor", project: Self.root + "Harbor", account: accounts2[0], branch: "feat/offline-queue", changes: 6, ahead: 2)
        f.project = .init(path: Self.root + "Harbor")
        f.accounts = accounts2.map { ($0, nil) }
        f.dark = NSApp.effectiveAppearance.isDarkArt
        return Commands.palette(.init(fromPalette: true), f)
    }
    func attend(_ id: UUID?) { attended = id }
    func facts(_ id: UUID) -> PaletteFacts {
        guard let t = day.sessions.first(where: { $0.id == id })?.face.title else { return PaletteFacts() }
        switch t {
        case "Fix the flaky berth calendar test":
            return PaletteFacts(steps: [.init(words: "Read calendar.spec.ts"), .init(words: "Edited calendar.spec.ts", added: 9, removed: 4)],
                                said: "The test reads today’s date from the machine. Near midnight in UTC it looks for the wrong day.",
                                asked: asked ? "npm run test:e2e -- --grep \"berth calendar\" --repeat-each 10" : nil, branch: "fix/calendar-clock", files: 1, added: 9, removed: 4, context: 0.81)
        case "Queue uploads while offline":
            return PaletteFacts(steps: [.init(words: "Read queue.ts"), .init(words: "Edited queue.ts", added: 48, removed: 6), .init(words: "Ran 38 tests, 36 passed"), .init(words: "Writing the retry timing")], branch: "feat/offline-queue", files: 6, added: 177, removed: 48, context: 0.58)
        default: return PaletteFacts(steps: [.init(words: "Read 6 files"), .init(words: "Edited apply.ts", added: 12, removed: 5)], branch: "main", files: 2, added: 60, removed: 11, context: 0.34)
        }
    }
    var asked = false
    func facts(_ s: PastSession) -> PaletteFacts? { PaletteFacts(steps: [.init(words: "Edited berths.ts", added: 31, removed: 8), .init(words: "Ran the tests, 212 passed")], context: 0.44, ended: "Edited 9 files, all tests pass") }
    func git(_ folder: String) -> GitHeadState?? { .some(GitHeadState(branch: "main", changes: 7)) }
    func listen(_ on: Bool) { listening = on }
    func isRepository(_ folder: String) -> Bool? { true }
    func shades() -> [Int]? { (0..<98).map { ($0 * 7 + $0 / 5 * 3 + $0 % 11) % 5 } }
}

@MainActor enum PaletteSheet {
    static func run(to path: String, _ args: [String]) -> Never {
        func value(_ n: String) -> String? { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        if args.contains("--selftest") { exit(PaletteChecks.run() ? 0 : 1) }
        #if DEBUG
        MOverlayPaint.forceDraw = false
        Calm.pretend = .full
        let app = NSApplication.shared, dark = !args.contains("--light")
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        DT.registerFonts()
        let z = (value("--size") ?? "1440x900").split(separator: "x").compactMap { Double($0) }
        let stage = OverlaySheet.Stage(size: NSSize(width: z[0], height: z[1]), dark: dark, back: value("--back"))
        let sample = PaletteSample(busy: args.contains("--busy"), few: args.contains("--few"))
        sample.asked = args.contains("--asked")
        if args.contains("--answers") { Commands.hooks.answer = { _, _, _ in } }
        func folder(_ n: String) -> String { sample.day.projects.first { $0.name.hasPrefix(n) }?.path ?? PaletteSample.root + n }
        let content = LauncherContent(data: sample, resumeProject: value("--past").map(folder))
        MSheet.present(content, in: stage.window, width: LauncherContent.width, name: "Search and commands", place: .palette, atOnce: true)
        content.focus()
        stage.wait(0.3)
        let v = content.palette!
        if let t = value("--type") { content.type(t); stage.wait(0.2) }
        for _ in 0..<(value("--down").flatMap(Int.init) ?? 0) { v.handle(#selector(NSResponder.moveDown(_:))) }
        for _ in 0..<(value("--up").flatMap(Int.init) ?? 0) { v.handle(#selector(NSResponder.moveUp(_:))) }
        if let p = value("--project") { v.stepTwo(PaletteStarting(project: folder(p), prompt: value("--say") ?? "")) }
        if args.contains("--tree") { v.step?.setTree(true) }
        if args.contains("--keys") { v.hold(true) }
        stage.wait(0.8)
        stage.capture(path)
        #endif
        exit(0)
    }
}

@MainActor enum PaletteChecks {
    static func run() -> Bool {
        var failed = 0, n = 0
        func check(_ ok: Bool, _ what: String) { n += 1; if !ok { failed += 1 }; print((ok ? "ok   " : "FAIL ") + what) }
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func until(_ s: Double = 3, _ ok: () -> Bool) -> Bool { let end = Date().addingTimeInterval(s); while Date() < end { if ok() { return true }; wait(0.01) }; return ok() }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        DT.registerFonts()
        MOverlayPaint.forceDraw = false
        MMotion.enabled = false

        // How letters find things
        func hit(_ q: String, _ name: String, _ sub: String = "", _ inside: String = "") -> PaletteMatch.Hit? {
            PaletteMatch.rank(PaletteQuery(q), name: FuzzyText(name), sub: sub.isEmpty ? nil : FuzzyText(sub), inside: inside.isEmpty ? nil : FuzzyText(inside))
        }
        check(hit("har", "Harbor")!.score > hit("har", "Let harbour masters")!.score && hit("har", "Let harbour masters")!.score > hit("har", "Orchard")!.score, "the start beats a word's start beats the middle")
        check(hit("bct", "Fix the flaky berth calendar test")?.place == .name, "first letters of words")
        check(hit("whl", "Wheel physics drift")?.place == .scattered, "scattered letters are a guess")
        check(hit("ar", "Harbor")?.place == .scattered, "two letters inside a word are no more than a guess")
        check(hit("harbor yesterday", "Speed up the map", "Harbor", "Speed up the map Harbor yesterday")?.place == .inside, "words may be spread")
        check(hit("zzz", "Harbor") == nil, "nothing is nothing")
        check(PaletteMatch.marks(PaletteQuery("har"), in: "Let harbour masters") == [NSRange(location: 4, length: 3)] && PaletteMatch.marks(PaletteQuery("bct"), in: "berth calendar test").count == 3, "the letters found are marked")

        // What is listed
        let day = PaletteSample(busy: true)
        let window = OffscreenWindow(contentRect: NSRect(x: -9000, y: -9000, width: 1440, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
        root.wantsLayer = true
        window.contentView = root
        window.orderFrontRegardless()
        let content = LauncherContent(data: day)
        var jumped: UUID?, started: (Account, String)?, resumed: String?, closed = 0, chose = 0, named: String?, lit: [UUID] = [], openedProject: String?
        content.onJump = { jumped = $0 }; content.onStart = { started = ($0, $1) }; content.onResume = { resumed = $1; _ = $2 }
        content.onChooseFolder = { chose += 1 }; content.onNewProject = { named = $0 }; content.onHighlightSession = { lit.append($0) }
        var sheet: MSheet! = MSheet.present(content, in: window, width: LauncherContent.width, name: "Search", place: .palette, atOnce: true, stays: true)
        content.onCancel = { closed += 1 }
        content.focus()
        wait(0.2)
        let v = content.palette!
        v.opened = { openedProject = $0 }
        func heads() -> [String] { v.page.items.compactMap { if case .header(let t, _) = $0 { return t }; return nil } }
        func names(_ g: String) -> [String] {
            var on = false, out: [String] = []
            for i in v.page.items { if case .header(let t, _) = i { on = t == g } else if on, let e = i.entry { out.append(e.name) } }
            return out
        }
        func type(_ s: String) { v.field.stringValue = s; v.field.onChange?(s) }
        /// Every ground ends on one line all the way round, all that is written on a second one.
        func lines(_ card: NSView, _ which: String) {
            card.layoutSubtreeIfNeeded()
            let b = card.bounds, e = PaletteMeasure.edge, seen = card.subviews.filter { !$0.isHidden }
            let cross = seen.compactMap { $0 as? MIconButton }.first?.frame ?? .zero, buttons = seen.compactMap { $0 as? MButton }.map(\.frame), keys = seen.compactMap { $0 as? PaletteFoot }.first?.frame ?? .zero
            let go = buttons.max { $0.minY < $1.minY } ?? .zero, wells = seen.filter { $0 is PalettePreview || $0 is PaletteGround }.map(\.frame)
            check(cross.minY == e && b.maxX - cross.maxX == e && b.maxX - go.maxX == e && b.maxY - go.maxY == e && wells.allSatisfy { b.maxX - $0.maxX == e && $0.minY - cross.maxY == e && go.minY - $0.maxY == e },
                  "\(which): the cross, the well and the button end \(Int(e)) from the edge (\(cross) \(go) \(wells))")
            check(buttons.filter { $0 != go }.allSatisfy { $0.minX == e && $0.minY == e } && keys.minX == PaletteMeasure.ink, "\(which): the way back too, and the keys at \(Int(PaletteMeasure.ink)) (\(buttons) \(keys))")
            check(DT.Radius.sheet - e == DT.Radius.control, "\(which): its corners lie inside the sheet's")
        }
        func press(_ s: Selector) { v.handle(s) }
        func key(_ c: String) -> Bool {
            v.shortcut(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: 0)!)
        }
        let down = #selector(NSResponder.moveDown(_:)), up = #selector(NSResponder.moveUp(_:)), enter = #selector(NSResponder.insertNewline(_:)), esc = #selector(NSResponder.cancelOperation(_:))
        var chosen: String { v.page.selectedEntry?.name ?? "none" }

        let clip = NSPasteboard(name: NSPasteboard.Name("akari-palette-check"))
        PaletteView.pasteboard = clip
        defer { PaletteView.pasteboard = .general; clip.releaseGlobally() }
        check(content.frame.size == NSSize(width: 880, height: 560), "880 by 560 (\(content.frame.size))")
        lines(v, "the first card")
        check(heads() == ["Needs you", "Projects", "Recent sessions", "Shells", "Commands", "Earlier", "Outside \(AppName.shown)"], "the groups: \(heads())")
        check(names("Needs you").count == day.day.wantsYou && names("Needs you").last == "Photos over 20 MB never sync", "needs you: the one count, stops last")
        check(names("Projects").count == 4 && names("Recent sessions").count == 5 && names("Earlier").count == 6, "four projects, five sessions, six past ones")
        check(names("Commands").first == "New session" && names("Commands").last == "Choose folder…", "commands: \(names("Commands"))")
        check(v.page.selected == 1, "the first row is chosen")
        check((window.firstResponder as? NSTextView)?.delegate === v.field.field, "the caret is in the line")
        wait(0.1)
        check(day.attended == v.page.items[1].entry.flatMap { if case .session(let s) = $0.kind { return s.face.id }; return nil }, "the preview follows the chosen session's steps")
        check(v.preview.blocks.contains { if case .question(_, _, false) = $0 { return true }; return false }, "a question can only be opened from here")

        // Keys
        press(up)
        check(chosen == "Compare two map libraries", "up from the first row goes to the last: \(chosen)")
        press(down)
        check(v.page.selected == 1 && v.list.scrollY == 0, "and down to the first again, with its heading")
        press(#selector(NSResponder.scrollPageDown(_:)))
        check(v.page.items[..<v.page.selected].filter { $0.entry != nil }.count == 8, "a page is eight rows")
        press(#selector(NSResponder.moveToBeginningOfDocument(_:)))
        let first = chosen
        press(enter)
        check(jumped != nil && first == names("Needs you").first, "return opens the session")
        check(lit.first == jumped, "a chosen session gets its priority back first")
        _ = key("5")
        check(openedProject == PaletteSample.root + "Ledger", "⌘5 opens the fifth row, a project: \(openedProject ?? "none")")
        closed = 0
        v.hold(true)
        check(v.list.view(at: 1)?.row?.end == "⌘1", "held ⌘ numbers the rows")
        v.hold(false)
        check(v.list.view(at: 1)?.row?.end != "⌘1", "and lets go of them")

        // Typing
        type("har")
        check(heads().first == "Best match" && chosen == "Harbor", "best match: \(chosen)")
        check(heads().last == "Or start with it" && names("Or start with it") == ["Ask Claude “har”", "New project “har”…", "Choose folder…"], "and what the words could start")
        check(v.list.view(at: 1)?.row?.nameHits == [NSRange(location: 0, length: 3)], "the letters stand out")
        check(!v.page.items.contains { $0.entry?.name == "Find rows imported twice" && $0.entry?.sub.hasPrefix("Orchard") != true }, "no scattered guesses beside real finds")
        type("whl"); check(heads().first == "Nothing by that name" || heads().first == "Best match", "letters only")
        type("alrm")
        type("zzzz")
        check(heads() == ["Nothing by that name"] && chosen == "Ask Claude “zzzz”" && v.go.title == "New session", "nothing found: ask Claude")
        press(down); press(enter)
        check(named == "zzzz", "or a new project of that name")
        press(down); press(enter)
        check(chose == 1, "or another folder")
        type("settings"); check(chosen == "Settings…" || chosen == "Settings", "a command by its name: \(chosen)")
        type("rename"); check(v.page.items.contains { $0.entry?.name == "Rename…" && $0.entry?.sub == "Queue uploads while offline" }, "a command about the session behind")
        check(chosen == "Rename…", "the whole name beats one that begins with it: \(chosen)")
        type("npm"); check(names("Running").count + (heads().first == "Best match" ? 1 : 0) >= 2, "servers by their command")
        // every project here lies in ~/Code
        type("code")
        do {
            let h = heads(), last = "Projects in such a folder", at = h.firstIndex(of: last) ?? -1
            let others = h.filter { $0 != last && $0 != "Or start with it" }.count
            check(at > 0 && at == others && !h.contains("Projects"), "found by its folder alone, a project stands after everything that is called that: \(h)")
        }
        type("rows twice"); check(chosen == "Find rows imported twice", "a past session by words of its first message: \(chosen)")
        v.field.focusAtEnd()
        _ = key("c")
        check(PaletteView.pasteboard.string(forType: .string).map { $0.hasPrefix("cd ") && $0.contains("Orchard") && $0.hasSuffix("claude --resume old-4") && !$0.contains("claude -a") } == true, "⌘C copies the line that resumes it: \(PaletteView.pasteboard.string(forType: .string) ?? "nothing")")
        press(enter)
        check(resumed == "old-4", "return continues it: \(resumed ?? "none")")
        type("rename the search")
        check(chosen == "Rename the search index" && v.go.title == "Go to Terminal" && v.page.command?.contains("--resume o1") == true, "one outside goes to its app: \(v.go.title)")
        type("/tmp")
        check(chosen == "tmp" && !v.page.items.contains { $0.entry?.key == "ask" }, "a typed folder is a project: \(chosen)")
        press(esc)
        check(v.field.stringValue.isEmpty && closed == 0, "Escape clears first")
        press(esc)
        check(closed == 1, "then closes")

        // Past sessions of a project
        type("harbor")
        _ = key("r")
        check(until { v.page.items.count > 1 } && v.page.scope == .past(PaletteSample.root + "Harbor") && v.page.items.count == 4, "⌘R lists the project's past sessions: \(v.page.items.count)")
        type("map")
        check(chosen == "Speed up the berth map", "and searches them: \(chosen)")
        type("")
        press(#selector(NSResponder.deleteBackward(_:)))
        check(v.page.scope == .all && v.field.stringValue == "harbor" && chosen == "Harbor", "back to where it was: \(v.field.stringValue), \(chosen)")
        day.late = true
        _ = key("r")
        check(v.page.nothing == nil, "no words about waiting at first")
        check(until(1) { v.page.nothing?.title == "Looking for past sessions" }, "then it says what it does")
        press(esc)
        day.late = false

        // Step two
        type("harbor")
        _ = key("\r")
        wait(0.1)
        check(v.step != nil && sheet.hasSecondCard && v.step?.what.project == PaletteSample.root + "Harbor", "⌘↩ asks what to start")
        if let step = v.step { lines(step, "the second card") }
        check((window.firstResponder as? NSTextView)?.delegate === v.step?.field.field, "the caret is in its line")
        // The rule (StartAccount): most usage left, whatever the project had last, until somebody chooses a
        // default; then the project's last account comes before that default.
        let was = AccountPrefs.defaultAccountId
        defer { AccountPrefs.defaultAccountId = was }
        func startsOn() -> String { v.step.map { $0.accounts[$0.chosen].account.name } ?? "nothing" }
        func again(_ chosen: String?) {
            let id = chosen.flatMap { n in v.step?.accounts.first { $0.account.name == n }?.account.id }
            press(#selector(NSResponder.cancelOperation(_:)))
            wait(0.1)
            AccountPrefs.defaultAccountId = id
            _ = key("\r")
            wait(0.1)
        }
        again(nil)
        let most = v.step?.accounts.filter { $0.usable && $0.used != nil }.min { $0.used! < $1.used! }?.account.name
        check(most != nil && startsOn() == most, "nobody chose a default: on the one with most left, \(startsOn())")
        again("Studio")
        check(startsOn() == "Work", "with a default, on the account this project had last: \(startsOn())")
        press(down); press(down)
        check(v.step.map { $0.accounts[$0.chosen].account.name } == "Studio", "down is the next account")
        press(down)
        check(v.step?.go.isEnabled == false && v.step?.go.title == "Spare is out of usage", "one without usage can't start: \(v.step?.go.title ?? "")")
        press(up); press(up)
        check(v.step?.go.title == "Log in on Personal" && v.step?.go.isEnabled == true, "one that is logged out logs in")
        press(up)
        v.step?.field.stringValue = "Say hello"; v.step?.field.onChange?("Say hello")
        press(enter)
        let asked = FirstPrompt.take(for: Launch(kind: .claude(resume: nil), cwd: PaletteSample.root + "Harbor", configDir: nil))
        check(started?.1 == PaletteSample.root + "Harbor" && started?.0.name == "Work" && asked?.text == "Say hello", "return starts it there with the message")
        press(#selector(NSResponder.cancelOperation(_:)))
        wait(0.1)
        check(v.step == nil && !sheet.hasSecondCard && v.field.stringValue == "harbor", "Escape goes back one card")
        check((window.firstResponder as? NSTextView)?.delegate === v.field.field, "and to its line")

        // Closed with the second card up, it opens on the first
        _ = key("\r")
        wait(0.05)
        sheet.dismiss()
        wait(0.3)
        content.reset(data: day)
        check(sheet.reopen(in: window, onDismiss: nil) && !sheet.hasSecondCard && v.step == nil && v.isQueryEmpty, "opened again it is the first card, empty")
        content.focus()
        wait(0.1)
        check((window.firstResponder as? NSTextView)?.delegate === v.field.field, "with the caret in it")
        check(day.listening, "it listens while it is open")
        sheet.dismiss()
        wait(0.3)
        check(!day.listening && day.attended == nil, "and to nothing once it is closed")
        content.reset(data: day, project: PaletteSample.root + "Kiln")
        _ = sheet.reopen(in: window, onDismiss: nil)
        check(until { v.step?.what.project == PaletteSample.root + "Kiln" }, "asked for a project, the second step is there at once")
        sheet.dismiss(); sheet.removeFromSuperview(); sheet = nil

        // An empty app
        let bare = LauncherContent(data: PaletteSample(busy: false, few: true))
        check(bare.palette!.page.items.compactMap { if case .header(let t, _) = $0 { return t }; return nil } == ["Projects", "Commands"], "nothing open: projects and commands")

        timing(check, wait)
        print(failed == 0 ? "palette: all \(n) checks passed" : "palette: \(failed) of \(n) failed")
        return failed == 0
    }

    private final class OffscreenWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
        override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
    }

    /// The same measure as today's launcher's: 200 projects, 500 past sessions, the same letters.
    private static func timing(_ check: (Bool, String) -> Void, _ wait: (Double) -> Void) {
        let frame = 1000.0 / 120, data = SyntheticPalette()
        let window = OffscreenWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1280, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        window.contentView = root
        window.orderFrontRegardless()
        func ms(_ a: UInt64, _ b: UInt64) -> Double { Double(b - a) / 1e6 }
        let kept = LauncherContent(data: data)
        kept.frame = NSRect(x: 200, y: 60, width: LauncherContent.width, height: 560)
        root.addSubview(kept)
        root.display()
        // as in the app: parked after launch, the pictures are drawn once, one a turn
        for _ in 0..<100 where !PaletteWarm.isDone { wait(0.02) }
        // Today's check measures in one go, with the processor at full speed; after a pause it starts slowly, which says
        // more about the Mac than about ⌘K. So does this one.
        func awake() { let end = Date().addingTimeInterval(0.08); while Date() < end {} }
        var opens: [Double] = [], ready: [Double] = []
        awake()
        for _ in 0..<6 {
            kept.removeFromSuperview()
            let t = BenchProbe.now()
            kept.reset(data: data)
            ready.append(ms(t, BenchProbe.now()))
            root.addSubview(kept)
            kept.layoutSubtreeIfNeeded()
            root.display()
            CATransaction.flush()
            opens.append(ms(t, BenchProbe.now()))
        }
        let v = kept.palette!
        let queries = ["l", "la", "lau", "laun", "launc", "launch", "launche", "launcher", "launche", "launch", "r", "ro", "roa", "road",
                       "roadside", "m", "mo", "moc", "moch", "mochi", "mochi fix", "s1", "s12", "zz", "", "w", "wh", "whe", "whee", "wheel"]
        var keys: [Double] = [], model = 0.0, fills: [Double] = [], moves: [Double] = []
        wait(0.05)
        awake()
        for q in queries {
            let a = BenchProbe.now()
            v.field.stringValue = q
            v.page.setQuery(q)
            let b = BenchProbe.now()
            v.sync(reveals: false, toTop: true)
            let c0 = BenchProbe.now()
            root.display()
            CATransaction.flush()
            if keys.isEmpty { print(String(format: "time  the first letter: matching %.1f, rows %.1f, drawing %.1f ms", ms(a, b), ms(b, c0), ms(c0, BenchProbe.now()))) }
            keys.append(ms(a, BenchProbe.now()))
            model += ms(a, b)
            let c = BenchProbe.now()
            v.fillPreview()
            root.display()
            CATransaction.flush()
            fills.append(ms(c, BenchProbe.now()))
        }
        for _ in 0..<30 {
            let a = BenchProbe.now()
            v.handle(#selector(NSResponder.moveDown(_:)))
            root.display()
            CATransaction.flush()
            moves.append(ms(a, BenchProbe.now()))
        }
        func line(_ what: String, _ x: [Double]) -> String {
            let s = x.sorted()
            return String(format: "time  %@: avg %.2f ms, p90 %.2f ms, max %.2f ms", what, x.reduce(0, +) / Double(x.count), s[min(s.count - 1, Int(Double(s.count) * 0.9))], s.last!)
        }
        let slow = zip(queries, keys).sorted { $0.1 > $1.1 }.prefix(4).map { String(format: "“%@” %.1f", $0.0, $0.1) }.joined(separator: ", ")
        print("time  slowest letters: \(slow); opening \(opens.map { String(format: "%.1f", $0) }.joined(separator: " ")), of it getting ready \(ready.map { String(format: "%.1f", $0) }.joined(separator: " "))")
        print(line("opening again (reset, attach, draw)", opens))
        print(line("a letter typed, matched and drawn (\(queries.count) letters)", keys) + String(format: "; matching %.2f ms", model / Double(queries.count)))
        print(line("an arrow key", moves))
        print(line("the preview, a turn later", fills))
        check(keys.max()! < frame, String(format: "every letter within one frame of 120 Hz (%.2f ms)", keys.max()!))
        check(opens.max()! < frame * 2, String(format: "open within one frame of 60 Hz (%.2f ms)", opens.max()!))
        window.orderOut(nil)
    }
}

/// Today's synthetic data with the new look's questions answered.
@MainActor private final class SyntheticPalette: LauncherData, PaletteSource {
    let base = SyntheticLauncherData(projects: 200, past: 500)
    var data: LauncherData { self }
    var onChange: (() -> Void)?
    var accounts: [Account] { base.accounts }
    func fiveHour(_ a: Account) -> Limit? { base.fiveHour(a) }
    var projects: [String] { base.projects }
    var liveSessions: [LauncherSession] { base.liveSessions }
    func pastSessions(forProject folder: String, completion: @escaping ([PastSession]) -> Void) { base.pastSessions(forProject: folder, completion: completion) }
    func tabId(forClaudeSession sessionId: String) -> UUID? { nil }
    var cachedRecentSessions: [PastSession] { base.recent }
    lazy var sessions: [PaletteSession] = base.liveSessions.map { s in
        PaletteSession(face: SessionFace(id: s.id, title: s.name, state: s.status == .working ? .working : .idle, line: "Reading 4 files", since: Date(), subagents: 0, word: "Working"), project: s.cwd, cwd: s.cwd, account: s.account)
    }
    let outside: [OutsideSession] = [], served: [Served] = []
    var here: String? { projects.first }
    var accountFaces: [PaletteAccount] { accounts.map { PaletteAccount(account: $0, crest: "whirl", used: 0.5) } }
    lazy var made = PaletteSample(busy: false).commands()
    func commands() -> [Commands.Row] { made }
    func drawing(_ project: String) -> String { Faces.drawings[Faces.seat(project) % Faces.drawings.count] }
    func ideas(_ project: String) -> [String] { [] }
    func attend(_ id: UUID?) {}
    func facts(_ id: UUID) -> PaletteFacts { PaletteFacts(steps: [.init(words: "Read 6 files")], branch: "main", files: 2, added: 4, removed: 1, context: 0.4) }
    func facts(_ s: PastSession) -> PaletteFacts? { PaletteFacts(steps: [.init(words: "Read 6 files")], ended: "Finished") }
    func git(_ folder: String) -> GitHeadState?? { .some(GitHeadState(branch: "main")) }
    func listen(_ on: Bool) {}
    func isRepository(_ folder: String) -> Bool? { true }
    func shades() -> [Int]? { nil }
}
#endif
