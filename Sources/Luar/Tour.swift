import AppKit

// "First steps": a walk past what the app can do (docs/redesign/HANDOVER.md, "The tour"). The same street and string as the
// first run; every lantern on the string is a stop, and at every stop a piece of the app hangs beside the words and can be
// used there. What is in the pieces is made up (TourDay): nothing in them reaches a session, a folder or a setting.
//
//   Tour.swift            this: the stops, what they say, and when it opens
//   TourView.swift        the window: walking, keys, leaving, arriving on Home
//   TourScene.swift       where everything hangs, and the movement;  TourColumn.swift  the words at the left
//   TourDay.swift         the made-up day, and what happens in it
//   TourLanterns.swift    stop 1
//   TourWindow.swift      stops 2 to 4: the app's window in small;  TourScreen, TourFind, TourPanel  what is in it
//   TourUsage.swift       stop 5;  TourAway.swift  stop 6
//
// A piece is made of the app's own parts. It is built shortly before its stop is reached and goes when the tour closes.

enum TourStop: Int, CaseIterable {
    case lanterns, many, find, see, accounts, away
    /// Home, with a first message written: not a page of the tour, but its last lantern.
    case first

    /// Under its lantern when you point at it, and what VoiceOver calls it.
    var name: String {
        switch self {
        case .lanterns: return "Lanterns"
        case .many: return "Side by side"
        case .find: return "Search"
        case .see: return "What Claude did"
        case .accounts: return "Accounts"
        case .away: return "When you are elsewhere"
        case .first: return "Your first session"
        }
    }
    /// The stops that are pages.
    static let pages = allCases.filter { $0 != .first }
}

/// What is set up on this Mac, for one quiet line. Counts only.
struct TourFacts: Equatable {
    var claude: String?
    var accounts = 0, projects = 0
}

struct TourSay {
    typealias Piece = PageSentence.Piece
    struct Key: Equatable { var keys: String; var word: String; var command: Commands.ID }
    var title: String, lead: String
    /// What can be done here by key. Pressing one does it too.
    var keys: [Key] = []
    var fine: [Piece] = []
    var go = "Next"
}

@MainActor enum TourWords {
    private static func key(_ c: Commands.ID, _ word: String) -> TourSay.Key? { Commands.key(c).map { TourSay.Key(keys: $0, word: word, command: c) } }

    /// `calm`: at the first stop nothing is orange any more.
    static func say(_ s: TourStop, _ f: TourFacts, calm: Bool = false) -> TourSay {
        switch s {
        case .lanterns:
            return TourSay(title: "Every session has a lantern",
                           lead: calm ? "Nothing is orange now, so nothing waits for you. When Claude needs you again, you will see it." : "Lit, Claude works. Orange, it waits for you. This one asks a question: click Yes, or press 1, as you would in its session.",
                           fine: facts(f))
        case .many:
            return TourSay(title: "Many at once, side by side", lead: "Split the window, then click a session to see it there. Inbox puts the ones that wait for you on top.",
                           keys: [key(.splitRight, "Split"), key(.nextPane, "Next pane"), key(.closePane, "Close pane")].compactMap { $0 })
        case .find:
            return TourSay(title: "Everything is a few letters away", lead: "Sessions, projects and commands, all in one place. Type “cal” or “inbox”, then press Return.",
                           keys: [key(.palette, "Search")].compactMap { $0 })
        case .see:
            return TourSay(title: "Look over what Claude did", lead: "Every changed line, the files, what it wrote and its plan stand beside the session.",
                           keys: [key(.panel, "Side panel")].compactMap { $0 })
        case .accounts:
            return TourSay(title: "Work and private life, kept apart", lead: "A crest is an account, and each has a week and five hours of its own. The ring shows what is used, the flame when it begins again.")
        case .away:
            return TourSay(title: "When you are elsewhere", lead: "The lantern in the menu bar keeps watch. When Claude needs you it turns orange, a notice says why, and Open takes you there.", go: "Start a session")
        case .first: return TourSay(title: "", lead: "")
        }
    }
    /// "Set up already: Claude Code 2.1.358, three accounts and 12 projects." What can be changed is a link.
    static func facts(_ f: TourFacts) -> [TourSay.Piece] {
        guard f.accounts > 0 || f.projects > 0 || f.claude != nil else { return [] }
        func n(_ k: Int) -> String { k < 10 ? Say.lower(k) : "\(k)" }
        var p: [TourSay.Piece] = [.text("Set up already: ")], parts: [[TourSay.Piece]] = []
        if let v = f.claude { parts.append([.text("Claude Code \(v)")]) }
        if f.accounts > 0 { parts.append([.link("\(n(f.accounts)) account\(f.accounts == 1 ? "" : "s")", "accounts")]) }
        if f.projects > 0 { parts.append([.text("\(n(f.projects)) project\(f.projects == 1 ? "" : "s")")]) }
        for (i, q) in parts.enumerated() { if i > 0 { p.append(.text(i == parts.count - 1 ? " and " : ", ")) }; p += q }
        p.append(.text(". You can also "))
        p += [.link("bring in earlier sessions", "earlier"), .text(" or choose "), .link("how careful new ones are", "careful"), .text(".")]
        return p
    }
}

// MARK: - When it opens

@MainActor enum Tour {
    /// For a check: what this Mac has.
    static var madeUp: TourFacts?

    /// From the menu, ⌘K, the menu bar window, the end of the set-up. Any number of times, from wherever the person is.
    static func open(at stop: TourStop = .lanterns, in wc: MainWindowController, fromHome: Bool = false, then: (() -> Void)? = nil) {
        guard TourView.current == nil, OnboardingView.current == nil, let window = wc.window else { return }
        wc.dismissSheet()
        wc.dismissLauncher(focus: false)
        let v = TourView(at: stop)
        v.frameBelow = wc.akari?.frame
        v.onLeave = {
            // Home with the lanterns was the tour's own: then back to what was there before it
            if let h = OnbHome.current, h.isTour { h.end(); Commands.run(.back) }
            if wc.tabs.selected != nil { wc.focusTerminal(nil) } else { _ = wc.akari?.page?.focusFirst() }
        }
        v.onEnd = then
        v.goHome = { [weak wc] in wc.flatMap { arrive($0) } }
        v.onLink = { [weak wc] id in
            guard let wc else { return }
            switch id {
            case "accounts": wc.presentSheet("accounts", filter: nil, from: nil)
            case "earlier": Commands.run(.bringIn)
            default: wc.showSettings(.general, row: "skip")   // "Skip permission prompts" is what decides it
            }
        }
        v.open(in: window, fromHome: fromHome)
        look(wc) { [weak v] f in v?.show(f) }
    }

    /// Home with a first message and the row of lanterns, all but the last one lit.
    private static func arrive(_ wc: MainWindowController) -> HomePage? {
        // the set-up is still on its way: its own Home, with its own lanterns, is there already
        if let h = OnbHome.current, !h.isTour, let p = h.page, wc.akari?.page === p { return p }
        var r = OnbRun(OnbFacts(), again: true)
        r.lit = [.welcome]
        let old = OnbHome.current, was = (wc.akari?.page as? HomePage)?.box.box.words ?? ""
        let h = OnbHome(r, world: LiveOnbWorld(), lanterns: TourStop.allCases.map { $0 == .first ? .idle : .working })
        h.before = was == h.text ? old?.before ?? "" : was
        h.onBack = { [weak wc] _ in if let wc { open(at: .away, in: wc, fromHome: true) } }
        return wc.akari?.firstHome(remembers: true)
    }

    /// What is set up: from memory where that is enough, Claude Code's version off the main thread.
    private static func look(_ wc: MainWindowController, _ then: @escaping (TourFacts) -> Void) {
        if let madeUp { then(madeUp); return }
        var f = TourFacts()
        f.accounts = wc.store.accounts.count
        f.projects = wc.akari?.sidebar.data.projects.count ?? 0
        DispatchQueue.global(qos: .userInitiated).async {
            // where it was last time; the login shell isn't asked for a line of small print
            let c = ClaudeCode.find(asksShell: false)
            DispatchQueue.main.async { MainActor.assumeIsolated { f.claude = c?.version; then(f) } }
        }
    }
}

extension Commands {
    /// The command whose key this is.
    static func command(for e: NSEvent) -> ID? {
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift]), c = e.charactersIgnoringModifiers?.lowercased() ?? ""
        func fits(_ k: Key?) -> Bool { k.map { $0.mods == mods && $0.char == c } ?? false }
        let hits = all.filter { fits($0.key) || $0.also.contains(where: fits) }
        return (hits.first { $0.context == .window } ?? hits.first)?.id
    }
}
