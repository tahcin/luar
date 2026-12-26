import AppKit

// The tour's made-up day: five sessions in three projects on two accounts, what stands on their terminals, and what happens
// when the person answers, splits, closes or opens one. Every piece shows this; nothing in it is real.

@MainActor final class TourDay {
    struct Session {
        let id: UUID, key: String
        var title: String, project: String, branch: String, account: String
        var state: SessionFace.State, line: String, since: Date
        var context = 0.6
        var files: [SessionTurns.File] = []
        var unseen = false
        var beats = 0
        var text: [TourLine]
        var wantsYou: Bool { state == .needs || state == .stopped }
    }
    static let projects: [(id: String, name: String, drawing: String)] = [("harbor", "Harbor", "p-map"), ("ledger", "Ledger", "p-book"), ("fieldnotes", "Fieldnotes", "p-leaf")]
    static let accounts: [SideAccount] = [.init(id: "work", name: "Work", crest: "whirl", used: 0.38, words: "Lasts until its reset"), .init(id: "personal", name: "Personal", crest: "plum", used: 0.77, standing: .early, words: "Runs out 18 minutes before its reset")]

    private(set) var sessions: [Session] = []
    /// What stands where in the window: columns of panes, and the one the keyboard is in.
    private(set) var panes: [UUID] = []
    private(set) var focus = 0
    var style = SideStyle.projects { didSet { if style != oldValue { changed() } } }
    var folded = false { didSet { if folded != oldValue { changed() } } }
    var panel = false { didSet { if panel != oldValue { changed() } } }
    /// How many panes there is room for.
    var most = 4
    /// Whoever shows it.
    private var watchers: [() -> Void] = []
    func watch(_ f: @escaping () -> Void) { watchers.append(f) }
    private func changed() { watchers.forEach { $0() } }
    private var pending: [DispatchWorkItem] = []
    /// Pictures stand at one moment of one day.
    static var clock: () -> Date = { Date() }

    init() { begin() }
    /// The morning again.
    private func begin() {
        let now = Self.clock()
        func s(_ n: Int, _ key: String, _ title: String, _ p: String, _ branch: String, _ a: String, _ state: SessionFace.State, _ line: String, _ minutes: Double, _ text: [TourLine], files: [(String, Int, Int)] = [], context: Double, unseen: Bool = false) -> Session {
            Session(id: UUID(uuidString: String(format: "70000000-0000-0000-0000-%012d", n))!, key: key, title: title, project: p, branch: branch, account: a, state: state, line: line, since: now.addingTimeInterval(-minutes * 60), context: context,
                    files: files.map { .init(path: "/demo/" + p + "/" + $0.0, added: $0.1, removed: $0.2) }, unseen: unseen, text: text)
        }
        sessions = [
            s(1, "queue", "Queue uploads while offline", "harbor", "feat/offline-queue", "work", .working, "Writing the retry timing", 2.2, TourText.queue, files: [("src/uploads/queue.ts", 15, 6), ("src/uploads/backoff.ts", 5, 0), ("src/uploads/send.ts", 2, 0)], context: 0.62),
            s(2, "calendar", "Fix the flaky calendar test", "harbor", "fix/calendar-clock", "work", .needs, "Wants to run the tests", 3.1, TourText.calendar, files: [("test/calendar.spec.ts", 9, 4)], context: 0.81, unseen: true),
            s(3, "csv", "Export statements as CSV", "ledger", "feat/csv", "work", .done, "Edited 4 files, all tests pass", 6.1, TourText.csv, files: [("src/statements/csv.ts", 64, 0), ("src/money.ts", 4, 3)], context: 0.55, unseen: true),
            s(4, "tax", "Move invoices to the 2027 tax rules", "ledger", "feat/tax-2027", "work", .working, "Comparing 1,204 old totals", 11.4, TourText.tax, files: [("src/tax/apply.ts", 19, 11)], context: 0.34),
            s(5, "notes", "Draft the 2.4 release notes", "fieldnotes", "main", "personal", .seen, "The draft is ready to read", 61, TourText.notes, context: 0.71),
        ]
        panes = [sessions[0].id]
    }
    func stop() { pending.forEach { $0.cancel() }; pending = []; watchers = [] }
    func session(_ id: UUID) -> Session? { sessions.first { $0.id == id } }
    func id(_ key: String) -> UUID { sessions.first { $0.key == key }!.id }
    var here: Session? { panes.indices.contains(focus) ? session(panes[focus]) : nil }
    static func project(_ id: String) -> (id: String, name: String, drawing: String) { projects.first { $0.id == id } ?? projects[0] }

    // MARK: What happens

    private func set(_ id: UUID, quietly: Bool = false, _ f: (inout Session) -> Void) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        f(&sessions[i])
        if !quietly { changed() }
    }
    private func later(_ s: Double, _ f: @escaping () -> Void) {
        let w = DispatchWorkItem { MainActor.assumeIsolated { f() } }
        pending.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + s * OnbClock.slow, execute: w)
    }
    /// Claude's question is answered: it goes on, and a moment later it has finished.
    /// "1" or "2" typed into its terminal.
    func typed(_ c: String, _ id: UUID) -> Bool { guard session(id)?.state == .needs, c == "1" || c == "2" else { return false }; answer(id, yes: c == "1"); return true }
    func answer(_ id: UUID, yes: Bool = true) {
        guard let s = session(id), s.wantsYou else { return }
        let ask = s.text.firstIndex { $0.act != nil || $0.isQuestion } ?? s.text.count
        set(id) {
            $0.state = .working; $0.since = Self.clock(); $0.beats += 1; $0.unseen = false
            $0.line = yes ? s.key == "calendar" ? "Running the tests" : "Trying again" : "Looking for another way"
            $0.text = Array(s.text[..<ask]) + (yes ? TourText.running : TourText.refused)
        }
        later(2.6) { [weak self] in
            self?.set(id) {
                $0.state = .done; $0.since = Self.clock(); $0.line = "All 38 tests pass"
                $0.unseen = !(self?.panes.contains(id) ?? false)
                $0.text = Array($0.text.dropLast(TourText.workingEnd.count)) + TourText.finished
            }
        }
    }
    func focus(_ i: Int) { guard panes.indices.contains(i), i != focus else { return }; focus = i; seen(); changed() }
    func next(_ by: Int) { guard panes.count > 1 else { return }; focus = (focus + by + panes.count) % panes.count; seen(); changed() }
    private func seen() { if let h = here, h.unseen { set(h.id, quietly: true) { $0.unseen = false; if $0.state == .done { $0.state = .seen } } } }
    /// A click in the sidebar, a row of ⌘K: there already, or in the pane you are in.
    func select(_ id: UUID) {
        if let i = panes.firstIndex(of: id) { focus = i } else if panes.indices.contains(focus) { panes[focus] = id } else { panes = [id]; focus = 0 }
        seen()
        changed()
    }
    /// The next session that isn't on screen comes beside this one, one that waits before the others.
    @discardableResult func split(_ which: UUID? = nil) -> Bool {
        let free = sessions.filter { !panes.contains($0.id) }
        guard panes.count < most, let s = which.flatMap({ w in free.first { $0.id == w } }) ?? free.first(where: \.wantsYou) ?? free.first else { return false }
        panes.append(s.id)
        focus = panes.count - 1
        seen()
        changed()
        return true
    }
    @discardableResult func closePane(_ i: Int? = nil) -> Bool {
        let i = i ?? focus
        guard panes.count > 1, panes.indices.contains(i) else { return false }
        panes.remove(at: i)
        focus = min(focus > i ? focus - 1 : focus, panes.count - 1)
        changed()
        return true
    }
    /// Closed in the sidebar. The last one stays: there would be nothing left to look at.
    func close(_ id: UUID) {
        guard sessions.count > 1 else { return }
        sessions.removeAll { $0.id == id }
        if let i = panes.firstIndex(of: id) {
            if panes.count > 1 { panes.remove(at: i); focus = min(focus > i ? focus - 1 : focus, panes.count - 1) }
            else if let s = sessions.first(where: \.wantsYou) ?? sessions.first { panes = [s.id]; focus = 0 }
        }
        changed()
    }
    func new(in project: String? = nil) {
        guard sessions.count < 9 else { return }
        let p = project ?? here?.project ?? "harbor"
        let s = Session(id: UUID(), key: "new", title: "New session", project: p, branch: "main", account: "work", state: .idle, line: "Ready for your next message", since: Self.clock(), context: 1, text: TourText.new)
        sessions.append(s)
        select(s.id)
    }
    func rename(_ id: UUID, _ name: String) { if !name.isEmpty { set(id) { $0.title = name } } }
    func fits(_ n: Int) { most = n; while panes.count > n { panes.removeLast() }; focus = min(focus, panes.count - 1) }

    // MARK: As the app's parts want it

    var wantsYou: Int { sessions.reduce(0) { $0 + ($1.wantsYou ? 1 : 0) } }
    func face(_ s: Session) -> SessionFace { SessionFace(id: s.id, title: s.title, state: s.state, line: s.line, since: s.since, subagents: s.key == "tax" ? 1 : 0, word: "", beats: s.beats) }
    var side: SideData {
        var d = SideData()
        d.projects = Self.projects.map { SideProject(path: "/demo/" + $0.id, name: $0.name, drawing: $0.drawing, pinned: false) }
        // (the rows count from now, also in a picture of another day)
        let off = Date().timeIntervalSince(Self.clock())
        d.sessions = sessions.map { s in SideSession(face: { var f = face(s); f.since += off; return f }(), project: "/demo/" + s.project, projectName: Self.project(s.project).name, account: s.account, unseen: s.unseen) }
        d.accounts = Self.accounts
        d.selected = here?.id
        d.wantsYou = wantsYou
        return d
    }
    func facts(_ id: UUID) -> PaneFacts {
        guard let s = session(id), let a = Self.accounts.first(where: { $0.id == s.account }) else { return PaneFacts() }
        let voice = PaneFacts.voice(face(s), account: a.name, forecast: .unknown, now: Self.clock())
        var f = PaneFacts(id: s.id, title: s.title, project: Self.project(s.project).name, projectPath: "/demo/" + s.project, branch: s.branch, lantern: SideSessionRow.state(face(s)), wantsYou: s.wantsYou)
        f.voice = voice.words; f.clock = voice.clock; f.since = voice.since
        f.root = "/demo/" + s.project
        f.files = s.files; f.counted = true
        f.contextLeft = s.context
        f.account = .init(id: a.id, name: a.name, crest: a.crest, used: a.used.map { CGFloat($0) }, standing: a.standing, says: a.name)
        f.beats = s.beats
        return f
    }
}

// MARK: - What stands on the terminals

/// One line of a terminal: runs of words in its colours. `act`: pressing the line does this.
struct TourLine: Equatable {
    enum Ink: Equatable { case plain, dim, good, bad, blue, yellow, purple }
    struct Run: Equatable { var text: String; var ink = Ink.plain; var bold = false }
    enum Act: Equatable { case yes, no }
    var runs: [Run]
    var act: Act?
    /// Where a question begins: it goes when it is answered.
    var isQuestion = false
    /// A line across the terminal.
    var isRule = false

    /// "[g]●[/] [b]Read[/]([l]queue.ts[/])": g good, r bad, l blue, y yellow, p purple, d dim, b bold.
    init(_ s: String, act: Act? = nil, isQuestion: Bool = false) {
        self.act = act; self.isQuestion = isQuestion
        var out: [Run] = [], ink = Ink.plain, bold = false, rest = Substring(s)
        func put(_ t: Substring) { if !t.isEmpty { out.append(Run(text: String(t), ink: ink, bold: bold)) } }
        while let a = rest.range(of: #"\[(/|[grlypdb])\]"#, options: .regularExpression) {
            put(rest[..<a.lowerBound])
            switch rest[a].dropFirst().dropLast() {
            case "/": ink = .plain; bold = false
            case "g": ink = .good
            case "r": ink = .bad
            case "l": ink = .blue
            case "y": ink = .yellow
            case "p": ink = .purple
            case "d": ink = .dim
            default: bold = true
            }
            rest = rest[a.upperBound...]
        }
        put(rest)
        runs = out
    }
    static var rule: TourLine { var l = TourLine(""); l.isRule = true; return l }
}

@MainActor enum TourText {
    private static func lines(_ s: String) -> [TourLine] { s.split(separator: "\n", omittingEmptySubsequences: false).map { TourLine(String($0)) } }
    private static let box = [TourLine.rule, TourLine("❯ "), TourLine.rule]
    static let workingEnd = lines("\n[y]✶ Simmering…[/][d] (esc to interrupt)[/]\n") + box
    static let queue = lines("""
    [d]❯[/] Uploads fail when the marina wifi drops. Queue them on the device and send them when it is back.

    ● Uploads live in memory only, so a reload loses them. I’ll move the queue into the device store.

    [g]●[/] [b]Update[/]([l]src/uploads/queue.ts[/])
    [d]  ⎿  Added 15 lines, removed 6 lines[/]
         [r]18 -   await send(upload)[/]
         [g]18 +   await this.store.put(upload)[/]
         [g]19 +   void this.drain()[/]
    """) + workingEnd
    static let calendar = lines("""
    [d]❯[/] The calendar test fails about one run in five. Find out why and fix it.

    ● It reads today’s date from the machine. Near midnight it looks for the wrong day.

    [g]●[/] [b]Update[/]([l]test/calendar.spec.ts[/])
    [d]  ⎿  Added 9 lines, removed 4 lines[/]

    """) + [{ var r = TourLine.rule; r.isQuestion = true; return r }(), TourLine("[b]Run a command[/]", isQuestion: true), TourLine("  npm test -- calendar --repeat 10", isQuestion: true), TourLine("", isQuestion: true), TourLine("Do you want to proceed?", isQuestion: true),
            TourLine("❯ [b]1. Yes[/]", act: .yes), TourLine("  2. No, and tell Claude what to do instead", act: .no)]
    /// The question alone, on the slip of the first stop.
    static let question = Array(calendar.drop { !$0.isQuestion }.dropFirst())
    static let running = lines("[g]●[/] [b]Bash[/](npm test -- calendar --repeat 10)\n[d]  ⎿  Running…[/]") + workingEnd
    static let refused = lines("[d]❯[/] No, look for another way first.") + workingEnd
    static let finished = lines("[d]     Tests  38 passed (38)[/]\n\n● Done. The test sets its own date now, so it no longer matters when it runs. All 38 tests pass.\n") + box
    static let csv = lines("""
    [g]●[/] [b]Write[/]([l]src/statements/csv.ts[/])
    [d]  ⎿  Created with 64 lines[/]

    [g]●[/] [b]Bash[/](npm test)
    [d]  ⎿  Tests  61 passed (61)[/]

    ● Statements can be exported as CSV now. Amounts keep their two decimals, and long statements are written line by line.

    """) + box
    static let tax = lines("""
    ● I’ll keep the old rates and choose by invoice date, then compare every old total.

    [g]●[/] [b]Update[/]([l]src/tax/apply.ts[/])
    [d]  ⎿  Added 19 lines, removed 11 lines[/]
         [r]22 -   const rates = RATES_2026[/]
         [g]22 +   const rates = ratesFor(invoice.date)[/]

    ● [b]Bash[/](npm run compare-totals)
    [d]  ⎿  Checked 412 of 1,204, no differences[/]
    """) + workingEnd
    static let notes = lines("""
    [g]●[/] [b]Write[/]([l]docs/release-2.4.md[/])
    [d]  ⎿  Created with 38 lines[/]

    ● The draft is ready. Two screenshots still show the old map, so I left a note at the top.

    """) + box
    static let new = lines("[d]Claude Code[/]\n[d]Write what you want done.[/]\n") + box
}
