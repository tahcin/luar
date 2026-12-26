import Foundation

// What Claude Code has kept on a made-up Mac: 224 sessions in 18 projects on three accounts, as in the prototype
// (found.js). For pictures and checks; nothing of anybody's is in it.
#if DEBUG
@MainActor enum BringSample {
    /// 25 December 2026, 2:55 pm.
    static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 14, minute: 55))!
    private enum Say { case typed(String), title(String) }
    private static let say: [Say] = [.typed("can you look at why the {o} is so slow"), .title("Fix the {o}"), .typed("the {o} looks wrong on a small screen. have a look"), .typed("please add tests for the {o}"), .title("Rebuild the {o}"),
                                     .typed("explain to me how the {o} works"), .typed("the {o} stopped working after the last change"), .title("Plan the new {o}"), .typed("make the {o} simpler, it does too much"),
                                     .typed("what would break if we took out the {o}?"), .typed("go through the {o} and list what is missing"), .title("Speed up the {o}"), .typed("hey, I get an error when I open the {o}"),
                                     .typed("write down how the {o} works, for the readme"), .title("Clean up the {o}"), .typed("could you try a second version of the {o}"), .typed("why does the {o} load twice?"),
                                     .typed("the {o} should remember what I did last time"), .title("Test the {o} with real data")]
    private static let ends = ["Edited 4 files", "Answered, nothing changed", "Edited 2 files, all tests pass", "Edited 9 files", "Read 14 files, nothing changed", "Edited 1 file", "Edited 6 files, committed"]
    private static let from: [EarlierSession.Place] = [.terminal, .terminal, .terminal, .desktop, .terminal, .terminal, .terminal, .terminal, .vscode, .terminal, .terminal, .desktop, .terminal]
    private struct Own { var name: String; var days: Double; var account: String?; var run: (app: String, works: Bool, hours: Double)? }

    /// Everything the index would know, by project.
    private static var made: [(p: BringProject, all: [EarlierSession])] = {
        var uid = 0
        func some(_ n: Int, _ last: Double, _ first: Double, _ things: [String], _ accounts: [String], _ own: [Own], _ skew: Int, _ path: String) -> [(EarlierSession, BringSession.Run?)] {
            (0..<n).map { i in
                uid += 1
                let o = own.indices.contains(i) ? own[i] : nil, k = say[(i * 7 + skew) % say.count], thing = things[i % things.count]
                var title: String?, typed: String?
                switch k { case .typed(let s): typed = s.replacingOccurrences(of: "{o}", with: thing); case .title(let s): title = s.replacingOccurrences(of: "{o}", with: thing) }
                if let o { title = nil; typed = o.name }
                let days = o?.days ?? max(own.last?.days ?? 0, (last + (first - last) * pow(Double(i) / Double(max(1, n - 1)), 1.9)).rounded())
                let at = now.addingTimeInterval(-days * 86_400 - 1800 - Double(i % 5) * 700)
                let s = EarlierSession(id: "f\(uid)", account: o?.account ?? accounts[i * 5 % accounts.count], path: "/demo/f\(uid).jsonl", cwd: path, started: at.addingTimeInterval(-2400), last: at, title: title,
                                       words: typed.map(SessionNames.tidy), prompt: typed, ending: ends[(i * 3 + skew) % ends.count], place: from[(i + skew) % from.count])
                return (s, o?.run.map { .init(app: $0.app, works: $0.works, since: now.addingTimeInterval(-$0.hours * 3600), pid: 1) })
            }
        }
        func project(_ id: String, _ name: String, _ icon: String, _ path: String, _ list: [(EarlierSession, BringSession.Run?)], _ more: (inout BringProject) -> Void = { _ in }) -> (BringProject, [EarlierSession]) {
            var p = BringProject(path: "/demo/" + path, name: name, drawing: icon)
            p.sessions = list.map { s, r in BringSession(id: s.id, name: SessionNames.name(own: nil, title: s.title, words: s.words), account: s.account, last: s.last, place: r?.app == "VS Code" ? .vscode : s.place, run: r) }
            more(&p)
            return (p, list.map(\.0))
        }
        func o(_ n: String, _ d: Double, _ a: String? = nil, _ r: (String, Bool, Double)? = nil) -> Own { Own(name: n, days: d, account: a, run: r) }
        let W = "work", P = "personal", S = "studio"
        var out = [
            project("harbor", "Harbor", "p-map", "Code/harbor", some(63, 0, 640, ["berth map", "booking form", "tide table", "reminder email", "harbour fee", "photo picker", "day view", "login page", "weather panel", "map legend", "invoice export", "guest list", "radio log", "crane schedule"], [W, W, S, W, P],
                [o("Compare two map libraries", 0, W, ("VS Code", false, 2)), o("the berth numbers on the printed plan are off by one, can you see why", 0, W), o("Let harbour masters move a booking", 2, S), o("Speed up the berth map", 4, W), o("Why do reminder emails arrive twice?", 8, S), o("Add tide times to the day view", 10, W), o("Move the photo picker to the new sheet", 15, S)], 0, "/demo/Code/harbor")) { $0.more = ["/demo/Code/harbor-offline"] },
            project("nightbus", "Nightbus", "p-bike", "Code/nightbus", some(26, 4, 210, ["timetable", "stop finder", "delay notice", "route map", "ticket scanner", "last bus alarm", "offline copy"], [P, P, P, W], [o("Read the new timetable format", 0, P, ("Terminal", true, 0.2))], 2, "/demo/Code/nightbus")),
            project("fieldnotes", "Fieldnotes", "p-leaf", "Code/fieldnotes", some(41, 1, 420, ["entry list", "bird guide", "sound recorder", "moon calendar", "sync", "map of finds", "sketch page", "species search", "widget"], [P, P, S, P], [o("Make the entry list scroll smoothly", 2, W), o("Record bird calls in the background", 5, S)], 4, "/demo/Code/fieldnotes")),
            project("ledger", "Ledger", "p-book", "Code/ledger", some(33, 2, 500, ["statement page", "tax table", "client import", "reminder letter", "yearly report", "currency switch", "payment list", "PDF layout"], [S, S, W], [o("Round tax the same way everywhere", 3, W), o("Import last year’s clients", 8, S)], 9, "/demo/Code/ledger")),
            project("kiln", "Kiln", "p-paint", "Work/kiln", some(21, 3, 330, ["menu", "date field", "colour page", "dialog", "icon set", "table"], [W, W, W, S], [], 6, "/demo/Work/kiln")),
            project("postbox", "Postbox", "p-chat", "Work/postbox", some(11, 6, 160, ["receipt template", "mail queue", "unsubscribe link", "bounce report"], [W, S], [], 11, "/demo/Work/postbox")),
            project("recipes", "Recipes", "p-cup", "Documents/recipes", some(6, 9, 80, ["shopping list", "conversion table", "bread page"], [P], [], 13, "/demo/Documents/recipes")) { $0.guarded = "Documents" },
            project("tidepool", "Tidepool", "p-boat", "Code/tidepool", some(8, 96, 240, ["chart", "import script", "start page"], [W, P], [], 3, "/demo/Code/tidepool")),
            project("contact-sheet", "Contact sheet", "p-camera", "Work/contact-sheet", some(6, 134, 250, ["print view", "rating", "crop tool"], [S], [], 8, "/demo/Work/contact-sheet")) { $0.gone = true },
        ]
        for (id, name, icon, path, words, d) in [("chess-clock", "Chess clock", "p-game", "Code/chess-clock", "build a chess clock I can use on my phone", 22), ("tax-letter", "Tax letter", "p-receipt", "Desktop/tax-letter", "help me understand this letter. what do they want from me?", 47),
                                                 ("dotfiles", "Dotfiles", "p-tools", "dotfiles", "why is my shell so slow to start", 71), ("font-test", "Font test", "p-spark", "Code/font-test", "show these six fonts side by side", 118),
                                                 ("moving", "Moving", "p-house", "Notes/moving", "make a list of everyone who needs our new address", 203), ("synth", "Synth", "p-music", "Code/synth", "a small synthesizer in the browser, one octave is enough", 288)] as [(String, String, String, String, String, Double)] {
            out.append(project(id, name, icon, path, some(1, d, d, ["page"], [P], [o(words, d)], 0, "/demo/" + path)))
        }
        for (path, words, d) in [("claude-test", "hello, does this work?", 34), ("scratch-2", "what is in this folder", 52), ("unzipped", "can you read this file and tell me what it does", 149)] as [(String, String, Double)] {
            out.append(project(path, path, "p-folder", "tmp/" + path, some(1, d, d, ["page"], [P], [o(words, d)], 0, "/demo/tmp/" + path)) { $0.temporary = true })
        }
        return out.map { (p: $0.0, all: $0.1) }
    }()
    static var projects: [BringProject] { made.map(\.p) }
    static func project(_ name: String) -> BringProject { projects.first { $0.name == name }! }

    static let faces: [String: (name: String, crest: String)] = ["work": ("Work", "whirl"), "personal": ("Personal", "plum"), "studio": ("Studio", "ginkgo"), "spare": ("Spare", "moon"), "nightly": ("Nightly jobs", "pine"), "school": ("School", "fan"), "club": ("Sailing club", "shell")]

    /// Two folders Claude has been in since Monday.
    static let later: [BringProject] = [("lighthouse", "Lighthouse", "p-star", "Code/lighthouse", "work", ["set up a small site for the lighthouse keepers, one page is enough", "Draw the opening hours", "the photo at the top is too heavy, make it load faster", "which of these three fonts reads best at night?", "First page and folder"], [0, 1, 2, 2, 3]),
                                       ("ferry-plan", "Ferry plan", "p-receipt", "Work/ferry-plan", "studio", ["Turn the paper timetable into a table", "two ferries overlap on Sundays, is that right?", "read timetable.pdf and tell me what is in it"], [1, 1, 3])].map { (id: String, name: String, icon: String, path: String, a: String, words: [String], days: [Double]) in
        var p = BringProject(path: "/demo/" + path, name: name, drawing: icon)
        p.sessions = zip(words, days).enumerated().map { i, x in BringSession(id: "\(id)\(i)", name: SessionNames.tidy(x.0), account: a, last: now.addingTimeInterval(-x.1 * 86_400 - 1800)) }
        return p
    }

    /// The earlier sessions of a project's page.
    static func past(_ name: String, account: (String) -> Account) -> [PastSession] {
        let m = made.first { $0.p.name == name }!, running = Set(m.p.runs.map(\.id))
        return m.all.filter { !running.contains($0.id) }.map { s in
            PastSession(sessionId: s.id, account: account(s.account), path: s.path, cwd: m.p.path, modified: s.last, startedAt: s.started, sizeBytes: 0, firstPrompt: s.prompt, title: SessionNames.name(own: nil, title: s.title, words: s.words), lastPrompt: nil, place: s.place, ending: s.ending)
        }
    }

    static let states = ["many", "one", "nothing", "reading", "accounts", "part", "minor", "running", "gone", "refused", "rest", "later", "here", "closed", "long"]
    static func facts(_ state: String) -> BringFacts {
        var f = BringFacts(projects: projects, empties: 11, faces: faces, now: now)
        switch state {
        case "one": f.projects = [project("Fieldnotes")]
        case "nothing": f.projects = []; f.empties = 0
        case "reading": f.projects = []; f.reading = true
        case "accounts":
            let ids = ["work", "personal", "studio", "spare", "nightly", "school", "club"]
            for i in f.projects.indices { for j in f.projects[i].sessions.indices { f.projects[i].sessions[j].account = ids[(j * 5 + f.projects[i].name.count) % (1 + j % 7)] } }
        case "refused": for i in f.projects.indices where f.projects[i].guarded != nil { f.projects[i].refused = true }
        case "rest": f.projects = Array(projects.dropFirst(6)); f.here = Array(projects.prefix(6)); f.hasSome = true
        case "later": f.projects = later + projects.dropFirst(6); f.decided = Set(projects.map(\.id)); f.news = (later, now.addingTimeInterval(-4 * 86_400)); f.hasSome = true
        case "here": f.projects = []; f.here = projects; f.hasSome = true
        case "closed": f.unreadable = ["studio"]; for i in f.projects.indices { f.projects[i].sessions.removeAll { $0.account == "studio" } }; f.projects.removeAll { $0.sessions.isEmpty }
        case "long":
            for i in f.projects.indices { f.projects[i].name += " and the website for the harbour office" }
            for i in f.projects.indices where f.projects[i].guarded != nil { f.projects[i].guarded = "iCloud Drive" }
        default: break
        }
        return f
    }
}
#endif
