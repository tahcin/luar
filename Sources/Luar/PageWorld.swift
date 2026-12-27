import AppKit

// What Home and a project's page show, as plain values, and what can be done from them (package 8). The pages ask a
// `PageWorld`: the app's (`LiveWorld`), or a made-up day for pictures and checks (PagesPreview.swift). How a session
// stands, the count and the forecasts all come from DataSpine; nothing is worked out twice.

// MARK: - The values

struct PageSession: Equatable, Identifiable {
    let id: UUID
    var title: String
    var state: LanternState
    var wantsYou = false
    /// Finished or asking while you were away.
    var unseen = false
    var line: String
    var project = ""
    var age = "now"
    var working: Bool { state == .working }
}

struct PageAccount: Equatable, Identifiable {
    var account: Account
    var crest: String
    /// What is used of its five hours, 0 to 1; `AccountRing.unknown` while nobody has said.
    var used: CGFloat
    var standing: AccountStanding
    /// "Lasts until its reset at 4:40 pm".
    var words: String?
    /// Both windows with their resets, for the tooltip.
    var limits: String?
    /// Why nothing can be started on it now.
    var why: String?
    var id: String { account.id }
    var name: String { account.displayName }
    /// What is left of the tighter of its five hours and its week, in whole percent; nil while nothing is known. The rule
    /// goes by it (`StartAccount`).
    var left: Int?
    var roomLeft: Int? { left ?? (used < 0 ? nil : 100 - PlanShare.whole(Double(used) * 100)) }
    var candidate: StartAccount.Candidate { .init(id: id, canStart: why == nil, isLoggedOut: standing == .loggedOut, left: roomLeft) }
    @MainActor func ring(_ size: CGFloat = 20) -> AccountRing { AccountRing(crest, name: name, used: used, tight: left.map { 1 - CGFloat($0) / 100 }, standing: standing, spoken: words, size: size) }
}

struct PageProject: Equatable, Identifiable {
    var path: String
    var name: String
    var drawing: String
    var id: String { path }
}

struct PageIdea: Equatable {
    var icon: String
    var text: String
}

struct HomeFacts: Equatable {
    var hour = 9
    /// What to call them, and that nobody has asked yet.
    var name: String?, asksName = false
    var wants = 0, working = 0
    var recent: [PageSession] = []
    /// "7h 54m with Claude today", and what the usage will do.
    var today: String?
    var usage: String?
    /// "Claude has been in two new folders since Monday, …": only then, and gone once the sheet was open.
    var news: (words: String, one: Bool)?
    static func == (a: HomeFacts, b: HomeFacts) -> Bool { a.hour == b.hour && a.name == b.name && a.asksName == b.asksName && a.wants == b.wants && a.working == b.working && a.recent == b.recent && a.today == b.today && a.usage == b.usage && a.news?.words == b.news?.words }
}

/// A file that differs from the last commit.
struct PageChange: Equatable {
    var path: String
    var added: Int?, removed: Int?
}

/// A shell, or a Claude session outside this app.
struct PageShell: Equatable { let id: UUID; var title: String; var line: String }

struct ProjectFacts: Equatable {
    var path = "", name = "", drawing = "p-folder"
    /// The folder isn't there.
    var missing = false
    /// It stands at the top of the sidebar.
    var pinned = false
    var lamp = ProjectLanternState.plain
    /// What wants you, for the lantern's tooltip and click.
    var asking: PageSession?
    var sessions: [PageSession] = []
    /// Quiet for a day but still running.
    var quiet: [PageSession] = []
    var servers: [Served] = []
    /// Listens, but nobody asked for it: only in the list of processes.
    var strays: [Served] = []
    var shells: [PageShell] = []
    var outside: [OutsideSession] = []
    /// nil: not read yet.
    var past: [PastSession]?
    var pinnedPast: Set<String> = []
    /// Hidden from Earlier by the person; made elsewhere since the page was last left, and when that was; the accounts' crests.
    var hidden: [PastSession] = []
    var fresh: Set<String> = [], since: Date?
    var crests: [String: String] = [:]
    var ran: [Ran] = []
    var changes: [PageChange] = []
    /// Why git hasn't looked into the folder (GitTrust).
    var gitWaits: GitTrust.Wait?
    /// Worktrees made here whose branch is merged.
    var merged: [WorktreeInfo] = []
    /// Made here, not merged, and no session is open in them.
    var leftOver: [WorktreeInfo] = []
    var broken: Served? { servers.first(where: \.isBroken) }
    var notable: [Ran] { ran.filter(\.isNotable) }
}

// MARK: - What the pages ask

/// A session to start.
struct PageStart {
    var project: String
    var account: Account
    var words = ""
    var pictures: [URL] = []
    var issue: (ref: IssueRef, fetched: GitHubIssue?)?
    /// In a new worktree, on this branch; an empty one gets a name of its own.
    var worktree = false
    var branch: String?
    var isEmpty: Bool { words.isEmpty && pictures.isEmpty && issue == nil }
}

@MainActor protocol PageWorld: AnyObject {
    var now: Date { get }
    /// Something the pages show may be different.
    var onChange: (() -> Void)? { get set }

    func home() -> HomeFacts
    /// The answer to Home's question; nil: they would rather not.
    func call(_ name: String?)
    func facts(of project: String) -> ProjectFacts
    /// The page of this project is on screen (nil: none is): what costs something is only read then.
    func watch(_ project: String?)

    var projects: [PageProject] { get }
    func project(_ path: String) -> PageProject
    /// Where Home starts things when nobody said.
    var usual: String? { get set }
    var accounts: [PageAccount] { get }
    /// The account a session here belongs on (`StartAccount`), also when it can't start one now.
    func account(for project: String) -> PageAccount?
    func remember(_ account: Account, for project: String)
    /// nil: no repository, or not known yet.
    func branch(of project: String) -> String?
    /// What else is known of it: "2 commits to push, pull request #12".
    func branchNote(of project: String) -> String?
    func canWorktree(_ project: String) -> Bool
    func ideas(for project: String) -> [PageIdea]

    /// `done`: why it didn't start, or nil.
    func start(_ s: PageStart, done: @escaping (String?) -> Void)
    func open(_ session: UUID)
    func open(_ o: OutsideSession)
    func resume(_ p: PastSession)
    /// `from`: the row it was chosen on, where a question about it stands.
    func resume(_ p: PastSession, from: NSView?)
    func pin(_ p: PastSession, in project: String)
    /// The project itself, to the top of the sidebar.
    func pin(project: String, _ on: Bool)
    /// What it is called in Luar; its folder keeps its name. An empty one: the folder's again.
    func rename(project: String, _ name: String)
    /// Ours alone: Claude's files stay as they are. An empty name: its own again.
    func rename(_ p: PastSession, _ name: String)
    func hide(_ p: PastSession, _ on: Bool)
    /// Somebody picked an account for sessions in it: while the project's last account is the rule, that is it from now on.
    func picked(_ a: PageAccount, for project: String)
    /// The project's page is left: what was new there has been seen.
    func left(_ project: String)
    func shell(in project: String)
    func stop(_ s: Served, done: @escaping (String?) -> Void)
    func restart(_ s: Served, done: @escaping (String?) -> Void)
    func dismiss(_ s: Served)
    func output(of s: Served) -> [String]?
    func show(change: PageChange, of project: String, from: NSView) -> Bool
    func difference(_ c: PageChange, of project: String, done: @escaping ([(text: String, kind: MCodeBlock.Kind)]) -> Void)
    func locate(_ project: String)
    func sheet(_ id: String, from: NSView)
}

extension PageWorld {
    func resume(_ p: PastSession, from: NSView?) { resume(p) }
    func rename(_ p: PastSession, _ name: String) {}
    func rename(project: String, _ name: String) {}
    func hide(_ p: PastSession, _ on: Bool) {}
    func left(_ project: String) {}
    func picked(_ a: PageAccount, for project: String) {}
    func call(_ name: String?) {}
    /// Words about accounts, for the line under a prompt box: the one this belongs on can't start anything now.
    func usable(_ a: PageAccount?) -> PageAccount? {
        guard let a, a.why != nil else { return a }
        let all = accounts, id = StartAccount.pick(all.map(\.candidate))
        return all.first { $0.id == id && $0.why == nil } ?? a
    }
}

// MARK: - Things to suggest

enum PageIdeas {
    /// What is known about the project now comes first; then what is worth doing in any, a different three in each.
    static func make(name: String, changes: Int, broken: String?, pr: PullRequestState?, fresh: Bool) -> [PageIdea] {
        if fresh {
            return [.init(icon: "p-chat", text: "Look around and tell me what this project does"),
                    .init(icon: "p-rocket", text: "Set up the basics and a first test"),
                    .init(icon: "p-book", text: "Write a short readme")]
        }
        var out: [PageIdea] = []
        if let broken { out.append(.init(icon: "p-bug", text: "Find out why \(broken) stopped, and fix it")) }
        if let pr, pr.state == .open || pr.state == .draft {
            if pr.checks == .failing { out.append(.init(icon: "p-bug", text: "Fix the checks that fail on pull request #\(pr.number)")) }
            else if pr.changesRequested { out.append(.init(icon: "p-tools", text: "Go through the review of pull request #\(pr.number)")) }
            else { out.append(.init(icon: "p-heart", text: "Review pull request #\(pr.number) before I merge it")) }
        }
        if changes > 0 { out.append(.init(icon: "p-heart", text: changes == 1 ? "Review the file that isn’t committed yet" : "Review the \(changes) files that aren’t committed yet")) }
        let always: [PageIdea] = [
            .init(icon: "p-chat", text: "Explain how this project is put together"),
            .init(icon: "p-tools", text: "Remove code nothing uses any more"),
            .init(icon: "p-flask", text: "Find the part most likely to break, and test it"),
            .init(icon: "p-book", text: "Bring the readme up to date"),
            .init(icon: "p-bug", text: "Find the slowest test and make it quick"),
            .init(icon: "p-spark", text: "Make every error message say what to do next"),
            .init(icon: "p-flask", text: "Check which packages are out of date"),
        ]
        let from = Faces.seat(name) % always.count
        for i in always.indices where out.count < 3 {
            // every other one, so that three in a row aren't the same three for neighbours
            let idea = always[(from + i * 2) % always.count]
            if !out.contains(idea) { out.append(idea) }
        }
        return Array(out.prefix(3))
    }
}
