import AppKit

// The first run, without its drawing (docs/redesign/prototype/onboarding.js; HANDOVER, "Onboarding"): what is true on this
// Mac, which steps that leaves, how each step stands, and what it says. Plain values, so that all of it can be checked
// without a window. The deeds are an `OnbWorld`'s: the real one in OnboardingWorld.swift, a made-up one for pictures.
//
//   Onboarding.swift          this
//   OnboardingWorld.swift     finding, installing, logging in, folders, notices
//   OnboardingScene.swift     where everything hangs, and the movement; OnboardingArt.swift the layers it is drawn on
//   OnboardingWords.swift     the words at the lower left, and what they hold; OnboardingTerminal.swift the small terminal
//   OnboardingView.swift      the window: walking, keys, arriving
//   OnboardingName.swift      what to call them: the sign under the lantern
//   OnboardingHome.swift      the first Home, and the last lantern;  Hints.swift  the four hints

enum OnbStep: String, CaseIterable { case welcome, name, claude, account, projects, careful, first }

// MARK: - What is true on this Mac

struct OnbLogin: Equatable { var id, name, crest: String; var email = "", plan = ""
    var line: String { [email, plan].filter { !$0.isEmpty }.joined(separator: ", ") }
}

/// The same as on "Bring in your sessions": a folder Claude has worked in, with its sessions, or one that was chosen here.
typealias OnbProject = BringProject

struct OnbFacts: Equatable {
    var claude: ClaudeCode?
    var logins: [OnbLogin] = []
    var projects: [OnbProject] = []
    /// The account new sessions start on.
    var usual: String?
    /// Somebody picked it. Otherwise new sessions go by `StartAccount.Rule`, and no default is written.
    var picked = false
    /// What they said to call them, else the first name macOS has.
    var name = ""
    /// macOS has said yes to notices already.
    var noticesAllowed = false
}

// MARK: - This run

struct OnbRun {
    enum Claude: Equatable { case ready, running, done, failed(String), offline }
    enum Account: Equatable { case none, waiting, stopped, done }
    enum Projects: Equatable { case list, naming, refused(String) }

    var facts: OnbFacts
    private(set) var steps: [OnbStep]
    var at = 0
    /// Where it was before; Home's way back.
    var from = 0
    /// From the menu: the first page and a first message, nothing to set up.
    let again: Bool
    /// Coming from the old look: the same two, seen once by itself.
    let returning: Bool
    var lit: Set<OnbStep> = []

    /// What to call them, as it is being written; and that they have just said so.
    var name = ""
    var met = false

    var claude = Claude.ready
    /// What the installer has downloaded, when that is known.
    var reading: InstallerWatch.Reading?
    var account = Account.none
    var console = false
    var projects = Projects.list
    /// The projects, which of them and of their sessions come along, and what is open on the page.
    var pick = BringPick([])
    var moreOpen = false
    /// Looking into this one: its sessions stand on the paper.
    var inside: String?
    var newName = "first-steps"
    var newProblem: String?
    var newDrawing = "p-boat"
    var asks = true
    var tells = true
    var refusedNotices = false
    /// The installer or a login ran on this page, so its lines are there to read.
    var hasRun = false

    var here: OnbStep { steps[at] }

    /// A step with nothing to ask is not shown; what it would have said is one line on the first page.
    static func isSettled(_ s: OnbStep, _ f: OnbFacts) -> Bool {
        switch s {
        case .claude: return f.claude != nil
        case .account: return f.logins.count == 1
        default: return false
        }
    }

    init(_ f: OnbFacts, again: Bool = false, returning: Bool = false, at step: OnbStep? = nil) {
        facts = f; self.again = again; self.returning = returning
        name = f.name
        steps = again || returning ? [.welcome, .first] : OnbStep.allCases.filter { !Self.isSettled($0, f) || $0 == step }
        claude = f.claude == nil ? .ready : .done
        account = f.logins.isEmpty ? .none : .done
        pick = BringPick(f.projects)
        if facts.usual == nil { facts.usual = f.logins.first?.id }
        if let step, let i = steps.firstIndex(of: step) {
            at = i
            for s in steps[..<i] where isTrue(s) { lit.insert(s) }
        }
    }

    /// Whether a step's thing is so. That lights its lantern.
    func isTrue(_ s: OnbStep) -> Bool {
        switch s {
        case .welcome, .name, .careful: return true
        case .claude: return facts.claude != nil
        case .account: return !facts.logins.isEmpty
        case .projects: return !pick.chosen.isEmpty
        case .first: return false
        }
    }
    var picked: [OnbProject] { pick.chosen }
    /// The next folder macOS has to be asked about: a ticked one it guards.
    var asking: OnbProject? { pick.asking }
    /// Walked past with its light on or off, as `isTrue` says.
    mutating func leave(_ s: OnbStep) { if isTrue(s) { lit.insert(s) } }
    /// Back to a step that wasn't shown: from Home, where something is still missing.
    mutating func show(_ s: OnbStep) { if !steps.contains(s) { steps.insert(s, at: OnbStep.allCases.firstIndex(of: s).flatMap { n in steps.firstIndex { OnbStep.allCases.firstIndex(of: $0)! > n } } ?? 1) } }

    /// "Skip the set-up": the latest folders macOS doesn't guard, and asking stays on.
    mutating func skipAll() {
        for p in pick.chosen where p.wantsAsking || p.isBarred { pick.set(p.id, false) }
        inside = nil
        for s in [OnbStep.claude, .account, .projects] where isTrue(s) { lit.insert(s) }
        lit.insert(.welcome)
        from = at
        at = steps.count - 1
    }

    // MARK: The lantern of the step you are at

    /// It says how the step stands, in the app's own language: line, not yet; solid, true; orange, this wants you; torn,
    /// it stopped.
    var standing: LanternState {
        switch here {
        case .welcome, .name: return lit.contains(here) ? .working : .idle
        case .claude:
            switch claude { case .done: return .working; case .ready, .running: return .idle; case .failed, .offline: return .stopped }
        case .account: return account == .done ? .working : account == .waiting ? .needs : .idle
        case .careful: return asks ? .needs : .working
        case .projects, .first: return lit.contains(here) ? .working : .idle
        }
    }
    /// While something is fetched the flame is catching. Without a size it stands still.
    var flame: CGFloat? {
        guard here == .claude, claude == .running else { return nil }
        return reading?.part.map { 0.22 + 0.5 * CGFloat($0) } ?? 0.3
    }
    /// How the lantern of step `n` hangs in the row.
    func state(of n: Int) -> LanternState { n == at ? standing : lit.contains(steps[n]) ? .working : .idle }

    // MARK: Kept while it is not finished

    /// Quitting halfway opens the same step again. What was running is not repeated: it is looked for.
    var kept: [String: Any] {
        ["at": here.rawValue, "name": name, "asks": asks, "tells": tells, "console": console, "on": pick.on.mapValues { Array($0) }, "seen": pick.all.map(\.path), "chosen": pick.all.filter(\.mine).map(\.path), "usual": facts.usual ?? ""]
            .merging(["usualPicked": facts.picked]) { a, _ in a }
    }
    init(_ f: OnbFacts, kept k: [String: Any], chosen: (String) -> OnbProject?) {
        var f = f
        for p in (k["chosen"] as? [String] ?? []).reversed() where !f.projects.contains(where: { $0.path == p }) { if let c = chosen(p) { f.projects.insert(c, at: 0) } }
        if let n = k["name"] as? String { f.name = n }
        if let u = k["usual"] as? String, f.logins.contains(where: { $0.id == u }) { f.usual = u }
        f.picked = k["usualPicked"] as? Bool ?? false
        self.init(f, at: (k["at"] as? String).flatMap(OnbStep.init))
        asks = k["asks"] as? Bool ?? true
        tells = k["tells"] as? Bool ?? true
        console = k["console"] as? Bool ?? false
        if let on = k["on"] as? [String: [String]] {
            // what was new since then is ticked as if it were seen for the first time
            let seen = Set(k["seen"] as? [String] ?? [])
            pick = BringPick(f.projects, kept: on.filter { seen.contains($0.key) }.mapValues(Set.init))
        }
    }
}

// MARK: - What the steps say

/// What a step's paper holds.
enum OnbPaper: Equatable {
    struct Choice: Equatable { var id, title, line: String; var on = false; var crest: String? }
    case none
    /// Their name, being written.
    case you(String)
    /// The command, before it runs.
    case command(String)
    /// The small terminal in which it runs, or ran.
    case terminal
    case choices([Choice], label: String)
    case logins([Choice], one: Bool)
    case offers([(id: String, icon: String, title: String, line: String)])
    case name(String, problem: String?)
    case projects(BringPick, more: Bool, refused: String?)
    /// What is in one of them.
    case sessions(OnbProject, BringPick)
    case careful(asks: Bool, tells: Bool, refused: Bool)

    static func == (a: OnbPaper, b: OnbPaper) -> Bool {
        switch (a, b) {
        case (.none, .none), (.terminal, .terminal): return true
        case (.command(let x), .command(let y)), (.you(let x), .you(let y)): return x == y
        case (.choices(let x, let l), .choices(let y, let m)): return x == y && l == m
        case (.logins(let x, let o), .logins(let y, let p)): return x == y && o == p
        case (.offers(let x), .offers(let y)): return x.map(\.id) == y.map(\.id)
        case (.name(let x, let p), .name(let y, let q)): return x == y && p == q
        case (.projects(let x, let t, let r), .projects(let y, let u, let s)): return x == y && t == u && r == s
        case (.sessions(let x, let p), .sessions(let y, let q)): return x == y && p == q
        case (.careful(let x, let t, let r), .careful(let y, let u, let s)): return x == y && t == u && r == s
        default: return false
        }
    }
}

struct OnbSay {
    var title, lead: String
    var paper = OnbPaper.none
    /// Paragraphs of one quiet line each.
    var fine: [[PageSentence.Piece]] = []
    /// The main button, what stands beside it, and whether it can be pressed now.
    var go: String
    var skip: String?
    var isOff = false
    /// The same in fewer lines, for a window so low that the list would show hardly anything: the lead, and what still has
    /// to be said under the paper.
    var brief: (lead: String, fine: [[PageSentence.Piece]])?
}

extension OnbRun {
    private static func list(_ w: [String]) -> String { w.count < 2 ? w.joined() : w.dropLast().joined(separator: ", ") + " and " + w.last! }
    static func megabytes(_ r: InstallerWatch.Reading) -> String {
        let got = r.got / 1_000_000
        return r.of.map { "\(got) of \($0 / 1_000_000) MB" } ?? "\(got) MB"
    }

    var say: OnbSay {
        let me = AppName.shown
        switch here {
        case .welcome, .first:
            let have = [facts.claude.map { "Claude Code" + ($0.version.map { " " + $0 } ?? "") }, facts.logins.isEmpty ? nil : facts.logins.count == 1 ? "your login" : "\(Say.lower(facts.logins.count)) logins",
                        pick.total > 0 ? "\(BringWords.many(pick.total, "session")) in \(Say.lower(pick.all.count)) project\(Say.plural(pick.all.count))" : pick.all.isEmpty ? nil : "\(Say.lower(pick.all.count)) project\(Say.plural(pick.all.count))"].compactMap { $0 }
            var fine: [[PageSentence.Piece]] = []
            if returning { fine.append([.text("Your sessions, projects and settings are as you left them.")]) }
            else if again { fine.append([.text("The four hints will show once more, each when it helps.")]) }
            else if !have.isEmpty { fine.append([.text("Already on this Mac: \(Self.list(have)).")]) }
            fine.append([.text("Not made or endorsed by Anthropic.")])
            return OnbSay(title: "All your Claude Code sessions, side by side", lead: "In \(me), every session has a lantern. It is lit while Claude works, and it turns orange when Claude needs you.",
                          fine: fine, go: returning ? "Look around, two minutes" : again ? "Start a session" : "Begin", skip: again || returning ? "Close" : "Skip the set-up")
        case .name: return sayName(me)
        case .claude: return sayClaude(me)
        case .account: return sayAccount(me)
        case .projects: return sayProjects(me)
        case .careful:
            let fine: [[PageSentence.Piece]] = refusedNotices ? [[.text("Changed your mind? Allow \(me) in "), .link("System Settings", "settings"), .text(", under Notifications.")]]
                : tells && !facts.noticesAllowed ? [[.text("When you continue, macOS asks if \(me) may send you notices.")]] : []
            return OnbSay(title: "Should Claude ask first?", lead: "Claude may read your project either way. This is about changing files and running commands.",
                          paper: .careful(asks: asks, tells: tells, refused: refusedNotices), fine: fine, go: "Continue")
        }
    }

    private func sayClaude(_ me: String) -> OnbSay {
        switch claude {
        case .ready:
            return OnbSay(title: "Claude Code isn’t here yet", lead: "\(me) is the window. Claude Code, by Anthropic, does the work inside it. This is their installer:", paper: .command(ClaudeCode.installer),
                          fine: [[.text("It runs when you press Install, goes into your home folder and asks for no password. "), .link("I already have it", "locate")]], go: "Install Claude Code", skip: "Not now")
        case .running:
            return OnbSay(title: "Getting Claude Code", lead: "The installer says nothing while it downloads." + (reading.map { " \(Self.megabytes($0)) so far." } ?? ""), paper: .terminal, go: "Installing", skip: "Stop", isOff: true)
        case .done:
            return OnbSay(title: "Claude Code is here", lead: [(facts.claude?.version).map { "Version \($0)." }, facts.claude?.updates].compactMap { $0 }.joined(separator: " "), paper: hasRun ? .terminal : .none, go: "Continue")
        case .failed(let why):
            return OnbSay(title: "The installer stopped", lead: why, paper: .terminal, fine: [[.link("What Anthropic says about it", "help")]], go: "Try again", skip: "Not now")
        case .offline:
            return OnbSay(title: "No internet", lead: "The installer comes from claude.ai, and this Mac can’t reach it. Connect, then try again.", paper: hasRun ? .terminal : .command(ClaudeCode.installer), go: "Try again", skip: "Not now")
        }
    }

    private func sayAccount(_ me: String) -> OnbSay {
        let kinds = OnbPaper.choices([.init(id: "plan", title: "A Claude plan", line: "Pro, Max, Ultra, Team or Enterprise", on: !console), .init(id: "api", title: "An API account", line: "From the Claude Console, paid by use", on: console)], label: "Kind of account")
        let n = facts.logins.count
        switch account {
        case .none: return OnbSay(title: "Log in to Claude", lead: "Claude Code opens its own page in your browser. \(me) never sees your password.", paper: kinds, go: "Log in", skip: "Not now")
        case .waiting: return OnbSay(title: "Over to your browser", lead: "Log in there, then come back. This goes on by itself.", paper: .terminal, go: "Open the page again", skip: "Cancel")
        case .stopped: return OnbSay(title: "The login wasn’t finished", lead: "The page was closed, or nobody came back from it. Nothing has changed.", paper: kinds, go: "Try again", skip: "Not now")
        case .done:
            return OnbSay(title: n == 1 ? "You’re logged in" : "\(Say.number(n)) logins on this Mac",
                          lead: n == 1 ? "This crest stands for your account. You’ll see it wherever the account is used." : "Each has a crest of its own. Choose the one new sessions start on.",
                          paper: .logins(facts.logins.map { .init(id: $0.id, title: $0.name, line: $0.line, on: n == 1 || facts.picked && $0.id == facts.usual, crest: $0.crest) }, one: n == 1), go: "Continue")
        }
    }

    private func sayProjects(_ me: String) -> OnbSay {
        let all = pick.all, old = all.filter { !$0.sessions.isEmpty }, now = Date()
        if projects == .naming { return OnbSay(title: "Your first project", lead: "Give it a name. The folder gets the same one.", paper: .name(newName, problem: newProblem), go: "Create it", skip: "Cancel") }
        guard !all.isEmpty else {
            return OnbSay(title: "Your first project", lead: "A project is a folder Claude works in. Take one you have, or start with an empty one.",
                          paper: .offers([("folder", "folder", "Choose a folder…", "With code in it, or notes, or anything Claude can read"), ("empty", "plus", "Start an empty one", "A new folder in ~/Code")]), go: "Choose a folder", skip: "Not now")
        }
        if case .refused(let path) = projects, let p = all.first(where: { $0.path == path }) {
            return OnbSay(title: "macOS said no to \(p.guarded ?? "this folder")", lead: "\(me) can’t open \(p.name) until you allow it in System Settings, under Files and Folders.",
                          paper: .projects(pick, more: moreOpen, refused: path), go: "Open System Settings", skip: "Go on without it")
        }
        // looking into one: the same paper, its sessions by time
        if let inside, let p = pick.project(inside) {
            return OnbSay(title: p.name, lead: "\(p.sessions.count == 1 ? "One session" : "\(p.sessions.count) sessions"), since \(BringWords.since([p], now)). The ones you leave out stay where they are.",
                          paper: .sessions(p, pick), go: "Done", skip: pick.tick(p.id) == .on ? nil : "Tick all")
        }
        let paper = OnbPaper.projects(pick, more: moreOpen, refused: nil), asks = asking.map { p in "macOS will ask about \(p.guarded ?? "it")." }
        guard !old.isEmpty else {
            return OnbSay(title: all.count == 1 ? "Your first project" : "\(Say.number(all.count)) projects", lead: all.count == 1 ? "It goes in your sidebar. Add more whenever you like." : "What is ticked goes in your sidebar.",
                          paper: paper, fine: asks.map { [[.text($0)]] } ?? [], go: "Continue")
        }
        let one = old.count == 1
        return OnbSay(title: one ? "\(BringWords.many(pick.total, "session")) in \(old[0].name)" : "\(pick.total) sessions in \(old.count) projects",
                      lead: "\(BringWords.sources(old, counts: false)), since \(BringWords.since(old, now)). \(one ? "It goes" : "What is ticked goes") in your sidebar, with its sessions.",
                      paper: paper, fine: [[.text(asks.map { "Nothing is copied or moved. " + $0 } ?? "Nothing is copied, moved or changed.")]], go: "Continue",
                      brief: ("\(one ? "It goes" : "What is ticked goes") in your sidebar. Nothing is copied.", asks.map { [[.text($0)]] } ?? []))
    }
}
