import AppKit

// What the menu bar popover says, as plain values: gathered from the data spine for the real one, made up for pictures.

struct PopoverFacts: Equatable {
    struct Session: Equatable {
        var id = UUID()
        var title: String, project: String, line: String, age: String
        var state: LanternState
        /// The exact command it asks about, when that is certain.
        var command: String?
        var spoken = ""
    }
    struct AccountLine: Equatable {
        var id: String, name: String, crest: String
        /// 0 to 1; nil: not known yet.
        /// What is used of its five hours, 0 to 1.
        var used: CGFloat?
        /// The same of the tighter of the five hours and the week.
        var tight: CGFloat?
        var standing = AccountStanding.fine
        var line: String
        var tip = ""
        var spoken = ""
        var wants: Bool { standing == .early || standing == .loggedOut }
    }
    struct Awake: Equatable {
        var isOn = false
        /// Why it can't be switched here; nil: it can.
        var refusal: String?
        /// Said under its name only when there is something to say.
        var line: String?
        var wants = false
    }

    /// A question or a stop, longest waiting first.
    var waiting: [Session] = []
    var working: [Session] = []
    /// Claude sessions in other apps on this Mac.
    var outside = 0, outsideBusy = 0
    var accounts: [AccountLine] = []
    var awake = Awake()

    static func number(_ n: Int) -> String {
        let words = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine"]
        return n < words.count ? words[n] : "\(n)"
    }

    /// The strip's one sentence when nothing waits.
    var verdict: (title: String, line: String) {
        working.isEmpty ? ("All quiet", outsideBusy > 0 ? "Nothing is running in \(AppName.shown)." : "Nothing is running.") : ("\(Self.number(working.count)) at work", "Nothing needs you.")
    }
    var outsideLine: String? {
        guard outside > 0 else { return nil }
        let many = "\(outside) session\(outside == 1 ? "" : "s") outside \(AppName.shown)"
        return outsideBusy > 0 ? "\(many), \(outsideBusy) at work" : many
    }

    // MARK: The real ones

    @MainActor static func lines(_ store: Store, now: Date = Date()) -> [UsageLine] {
        UsageLine.all(store.accounts, usage: store.usage, forecast: { id in
            DataSpine.shared?.forecast(id) ?? Forecast.make(store.usage[id], login: store.accounts.first { $0.id == id }.flatMap(AccountLogin.problem), now: now)
        }, now: now)
    }

    @MainActor static func gather(_ store: Store, now: Date = Date()) -> PopoverFacts {
        var f = PopoverFacts()
        let spine = DataSpine.shared, live = Dictionary((MainWindowController.existing?.sessions.snapshot.live ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for face in spine?.faces ?? [] where !face.isShell && (face.wantsYou || face.state == .working) {
            var s = Session(id: face.id, title: face.title, project: live[face.id].map { SessionStore.projectName($0.projectKey) } ?? "", line: face.line, age: face.age(now: now),
                            state: LanternState(rawValue: face.state.rawValue) ?? .idle, spoken: face.spoken(now: now))
            if face.wantsYou { s.command = spine?.askedCommand(face.id); f.waiting.append(s) } else { f.working.append(s) }
        }
        let since = Dictionary((spine?.faces ?? []).map { ($0.id, $0.since) }, uniquingKeysWith: { a, _ in a })
        f.waiting.sort { (since[$0.id] ?? now) < (since[$1.id] ?? now) }
        let mine = Set(live.values.compactMap(\.claudePid))
        let others = store.sessions.values.joined().filter { !mine.contains($0.pid) }
        f.outside = others.count
        f.outsideBusy = others.reduce(0) { $0 + ($1.isBusy ? 1 : 0) }
        f.accounts = lines(store, now: now).map { l in
            let standing: AccountStanding
            switch l.standing {
            case .loggedOut: standing = .loggedOut
            case .out: standing = .out
            case .early: standing = .early
            default: standing = .fine
            }
            // Pointing at it: the week, which the line has no room for.
            let week = [l.week, l.weekTip].compactMap { $0 }.joined(separator: ". "), five = l.fiveHours?.line
            return AccountLine(id: l.id, name: l.name, crest: l.crest, used: l.used.map { CGFloat($0) / 100 }, tight: l.tight.map { CGFloat($0) / 100 }, standing: standing, line: l.short, tip: l.standing == .loggedOut || week.isEmpty ? l.sentence : [five, week, l.asOf.map { $0.prefix(1).uppercased() + $0.dropFirst() }].compactMap { $0 }.joined(separator: "\n"), spoken: [l.sentence, week].filter { !$0.isEmpty }.joined(separator: " "))
        }
        f.awake = awake(store.awake)
        return f
    }

    @MainActor static func awake(_ c: AwakeController) -> Awake {
        var a = Awake(isOn: c.isOn)
        guard AwakeController.isOwner else { a.refusal = "Only the installed app keeps the Mac awake"; a.line = a.refusal; return a }
        if c.setupNeeded { a.line = "Needs a one-time setup, see the readme"; return a }
        if c.isOn {
            a.line = c.heat == .warm ? "Your Mac is warm. Switches off if it gets too hot" : "Lid closed too" + (c.onSince.map { ", since " + Forecast.clock($0) } ?? "")
        } else if c.heat == .cutOff { a.line = "Switched off, your Mac got too hot"; a.wants = true }
        return a
    }
}
