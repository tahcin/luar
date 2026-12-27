import AppKit

// Everything ⌘K asks the app (docs/redesign/HANDOVER.md, "The sheets"): the open sessions and how they stand, projects,
// past sessions, what runs outside, commands, and for the preview a session's last steps, branch, changes and context.
// `LivePalette` answers from memory; what has to be read from disk is read off the main thread and `onChange` says when
// it is there. A picture or a check brings its own source (PaletteChecks.swift).

/// An open tab.
struct PaletteSession: Equatable {
    var face: SessionFace
    /// The project's folder; `cwd` is where it runs, which may be a worktree of it.
    var project: String, cwd: String
    /// nil for a shell.
    var account: Account?
}

struct PaletteAccount: Equatable {
    var account: Account
    var crest: String
    /// What is used of the five hours, 0 to 1; nil while nothing is known about it.
    var used: Double?
    var standing = AccountStanding.fine
    /// "Lasts until its reset at 4:40 pm".
    var words = ""
    /// "Team", when it is known.
    var plan = ""
    /// When the number was read, if it isn't fresh: "read at 2:40 pm".
    var read: String?
    /// What is left of the tighter of its five hours and its week, in whole percent (`StartAccount`).
    var left: Int?
    var usable: Bool { standing != .out && standing != .loggedOut }
    var candidate: StartAccount.Candidate { .init(id: account.id, canStart: usable, isLoggedOut: standing == .loggedOut, left: left ?? used.map { 100 - PlanShare.whole($0 * 100) }) }
    /// Beside its name: "38% used", with when it was read if that is a while ago; or why it can't be used.
    var note: String? { usable ? percent.map { $0 + (read.map { ", " + $0 } ?? "") } : words }
    var percent: String? { used.map(PlanShare.words(part:)) }
}

/// What the preview says about a session beyond its row.
struct PaletteFacts: Equatable {
    struct Step: Equatable { var words: String; var added = 0, removed = 0 }
    /// Oldest first.
    var steps: [Step] = []
    /// Claude's own words, while nothing has followed them.
    var said: String?
    /// The command of a permission question, when it is certain.
    var asked: String?
    var branch: String?
    /// nil: not known yet.
    var files: Int?
    var added = 0, removed = 0
    var context: Double?
    /// How a past session ended.
    var ended: String?
}

/// A setting that ⌘K finds. Package 13 fills `PaletteHooks.settings`.
struct PaletteSetting {
    var id: String, name: String
    /// "Appearance".
    var page: String
    var icon: String
    /// Other words for it.
    var words = ""
    var help = ""
    /// What it is set to: "On", "Dark".
    var now = ""
    /// What stands beside the name, when it isn't a setting but a thing of its own (an account).
    var sub: String?
    var open: () -> Void
}

@MainActor enum PaletteHooks {
    static var settings: (() -> [PaletteSetting])?
}

@MainActor protocol PaletteSource: AnyObject {
    var data: LauncherData { get }
    /// In tab order.
    var sessions: [PaletteSession] { get }
    var outside: [OutsideSession] { get }
    var served: [Served] { get }
    /// Folders in the sidebar's order, then the ones worked in lately.
    var projects: [String] { get }
    /// The project you are in.
    var here: String? { get }
    var accountFaces: [PaletteAccount] { get }
    func commands() -> [Commands.Row]
    func drawing(_ project: String) -> String
    /// First messages worth sending in a project: the ones its page offers.
    func ideas(_ project: String) -> [String]

    /// The preview is about this session now: its steps are followed until it is another one.
    func attend(_ id: UUID?)
    func facts(_ id: UUID) -> PaletteFacts
    /// The end of a past session. nil while it is being read.
    func facts(_ s: PastSession) -> PaletteFacts?
    /// nil while it is being read; inside it nil: no repository.
    func git(_ folder: String) -> GitHeadState??
    /// Whether a new worktree can be made there; nil while it is looked at.
    func isRepository(_ folder: String) -> Bool?
    /// The shade of each of the last 98 days, 0 to 4, ending today. nil while it is counted.
    func shades() -> [Int]?
    /// Something of the above is there now, or different.
    var onChange: (() -> Void)? { get set }
    /// Listen while ⌘K is open, and only then.
    func listen(_ on: Bool)
}

@MainActor final class LivePalette: PaletteSource {
    let data: LauncherData
    var onChange: (() -> Void)?
    private var wc: MainWindowController? { MainWindowController.existing }
    private var store: Store? { MainWindowController.store }

    init(_ data: LauncherData) { self.data = data }

    // MARK: Lists

    var sessions: [PaletteSession] {
        guard let snap = wc?.sessions.snapshot else { return [] }
        let live = Dictionary(snap.live.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let faces = DataSpine.shared?.faces ?? snap.live.map { SessionFace.make($0, title: SidebarNames.name(for: $0)) }
        return faces.compactMap { f in
            guard let s = live[f.id] else { return nil }
            return PaletteSession(face: f, project: s.projectKey, cwd: s.cwd, account: f.isShell ? nil : s.account)
        }
    }
    var outside: [OutsideSession] { wc?.sessions.snapshot.outside ?? [] }
    var served: [Served] { DataSpine.shared?.servers.all.filter { $0.isUp || $0.isBroken } ?? [] }

    var projects: [String] {
        var seen = Set<String>(), open: [String] = [], rest: [String] = []
        for s in wc?.sessions.snapshot.live ?? [] where seen.insert(s.projectKey).inserted { open.append(s.projectKey) }
        for p in StayBook.shared.paths.sorted() where seen.insert(p).inserted { open.append(p) }
        let pins = PinnedProjects.paths
        pins.forEach { seen.insert($0) }
        for p in data.projects.map(GitWorktree.projectKey(for:)) where !p.isEmpty && seen.insert(p).inserted { rest.append(p) }
        guard let order = DataSpine.shared?.order.order else { return pins + open.filter { !pins.contains($0) } + rest }
        let a = order.arrange(pinned: pins, others: StayBook.shared.inOrder(open))
        return a.pinned + a.others + rest
    }
    var here: String? {
        if case .project(let p)? = wc?.desk?.page?.place { return p }
        guard let wc, let id = wc.tabs.selectedID else { return nil }
        return wc.sessions.snapshot.session(id)?.projectKey ?? wc.tabs.tab(id).map { GitWorktree.projectKey(for: $0.cwd) }
    }
    func drawing(_ project: String) -> String { ProjectFaces.shared.drawing(for: project) }

    func ideas(_ project: String) -> [String] {
        let git = GitStatusCenter.shared.state(forCwd: project)
        return PageIdeas.make(name: SessionStore.projectName(project), changes: git?.head.changes ?? 0, broken: DataSpine.shared?.servers.broken(in: project)?.name, pr: git?.pr,
                              fresh: data.hasHistory(project) == false).map(\.text)
    }

    var accountFaces: [PaletteAccount] {
        let all = data.accounts
        return all.map { a in
            let f = DataSpine.shared?.forecast(a.id) ?? .make(store?.usage[a.id]), used = data.fiveHour(a)?.used
            let standing: AccountStanding
            switch AccountLogin.problem(for: a) == nil ? f : .loggedOut {
            case .loggedOut: standing = .loggedOut
            case .out: standing = .out
            case .early: standing = .early
            default: standing = .fine
            }
            let words = standing == .loggedOut ? "Logged out" : Usage.words(store?.usage[a.id], f, note: UsageLook.note(a.id))
            return PaletteAccount(account: a, crest: AccountPrefs.crest(for: a, in: all), used: used, standing: standing, words: words, plan: a.tier, read: store?.usage[a.id]?.readWords(), left: StartAccount.left(store?.usage[a.id]))
        }
    }
    func commands() -> [Commands.Row] { Commands.forPalette() }

    // MARK: The preview

    private var attended: UUID?
    func attend(_ id: UUID?) {
        guard id != attended else { return }
        if let id { DataSpine.shared?.feeds.askSteps(id) }
        if let attended { DataSpine.shared?.feeds.doneWithSteps(attended) }
        attended = id
    }

    func facts(_ id: UUID) -> PaletteFacts {
        guard let wc, let s = wc.sessions.snapshot.session(id) else { return PaletteFacts() }
        var f = PaletteFacts()
        if let r = DataSpine.shared?.feeds.reading(id) { (f.steps, f.said) = (Self.steps(r), r.said) }
        if s.blockedMidTurn { f.asked = DataSpine.shared?.askedCommand(id) }
        let git = GitStatusCenter.shared.state(forCwd: s.cwd)?.head
        f.branch = git?.displayBranch
        if s.isClaude || s.claudeSessionId != nil {
            SessionTurns.shared.look(s, beats: DataSpine.shared?.face(id)?.beats ?? 0)
            let t = SessionTurns.shared.reading(id)
            f.context = t.contextLeft
            if t.counted || !t.files.isEmpty {
                f.files = t.files.count
                f.added = t.files.reduce(0) { $0 + $1.added }
                f.removed = t.files.reduce(0) { $0 + $1.removed }
            }
        }
        return f
    }
    static func steps(_ r: FeedReading) -> [PaletteFacts.Step] {
        r.steps.map { .init(words: $0.line + ($0.note.map { ", " + $0 } ?? ""), added: $0.change?.added ?? 0, removed: $0.change?.removed ?? 0) }
    }

    /// Past sessions looked at since the app started: the last few, by file and time.
    private static var ends: [(key: String, facts: PaletteFacts)] = []
    private static let reader = DispatchQueue(label: "luar.palette.past", qos: .userInitiated)
    private var reading: String?
    func facts(_ s: PastSession) -> PaletteFacts? {
        let key = s.path + "|\(s.modified.timeIntervalSince1970)"
        if let hit = Self.ends.first(where: { $0.key == key }) { return hit.facts }
        guard reading != key else { return nil }
        reading = key
        let path = s.path
        Self.reader.async { [weak self] in
            var got: FeedReading?
            // The last 64 KB, once.
            autoreleasepool { TranscriptFollower(path: path, queue: Self.reader) { got = $0 }.read() }
            var f = PaletteFacts()
            if let got {
                (f.steps, f.said) = (Self.stepsOff(got), got.said)
                switch got.ended {
                case .finished(let line): f.ended = line ?? "Finished"
                case .interrupted: f.ended = "You stopped it"
                case .stopped: f.ended = "It broke off"
                case nil: f.ended = "It was closed while it worked"
                }
            }
            let left = SessionTurns.contextLeft(path)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                f.context = left
                Self.ends = Array(([(key, f)] + Self.ends.filter { $0.key != key }).prefix(24))
                guard let self, self.reading == key else { return }
                self.reading = nil
                self.onChange?()
            } }
        }
        return nil
    }
    private nonisolated static func stepsOff(_ r: FeedReading) -> [PaletteFacts.Step] {
        r.steps.map { .init(words: $0.words.done + ($0.note.map { ", " + $0 } ?? ""), added: $0.change?.added ?? 0, removed: $0.change?.removed ?? 0) }
    }

    /// Folders without an open session are watched by nobody: read once while ⌘K is open.
    private var heads: [String: GitHeadState?] = [:], asking = Set<String>()
    func git(_ folder: String) -> GitHeadState?? {
        if let h = GitStatusCenter.shared.state(forCwd: folder)?.head { return .some(h) }
        if let hit = heads[folder] { return .some(hit) }
        guard asking.insert(folder).inserted else { return nil }
        Git.background({ () -> GitHeadState? in
            guard Git.repo(containing: folder) != nil else { return nil }
            let out = Git.run(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"], in: folder, timeout: 15)
            return out.ok ? GitHeadState.parse(out.out) : nil
        }) { [weak self] head in
            self?.heads[folder] = .some(head)
            self?.onChange?()
        }
        return nil
    }

    func isRepository(_ folder: String) -> Bool? {
        if let known = GitWorktree.isRepo(folder) { return known }
        GitWorktree.probeRepo(folder) { [weak self] _ in self?.onChange?() }
        return nil
    }

    /// Counted once a day, and only when somebody asks for Activity.
    private static var year: (day: String, shades: [Int])?
    private var counting = false
    func shades() -> [Int]? {
        let today = Calendar.current.startOfDay(for: Date()), f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let keys = (0..<98).reversed().map { f.string(from: Calendar.current.date(byAdding: .day, value: -$0, to: today) ?? today) }
        if let y = Self.year, y.day == keys[97] { return y.shades }
        guard !counting else { return nil }
        counting = true
        Git.background({ () -> [Int] in
            guard case .counted(let h) = ActivityIndex.shared.history(filter: nil) else { return [] }
            return keys.map { h.days[$0]?.level ?? 0 }
        }) { [weak self] s in
            Self.year = (keys[97], s)
            self?.onChange?()
        }
        return nil
    }

    // MARK: Following

    private var tokens: [NSObjectProtocol] = []
    func listen(_ on: Bool) {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
        guard on else { attend(nil); return }
        for name in [DataSpine.didChange, SessionTurns.didChange, AccountLogin.didChange, PinnedProjects.didChange, ProjectFaces.didChange, ProjectNames.didChange] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.onChange?() } })
        }
    }
    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}

// MARK: - Which account

/// `StartAccount`, for the cards' lists.
@MainActor enum PalettePick {
    static func account(for project: String, _ all: [PaletteAccount], last: String?) -> Int {
        let id = StartAccount.pick(all.map(\.candidate), last: last)
        return all.firstIndex { $0.account.id == id } ?? 0
    }
    /// The one to call "Most left"; nil while no number is known.
    static func roomiest(_ all: [PaletteAccount]) -> Int? {
        guard let id = StartAccount.most(all.map(\.candidate).filter { $0.left != nil }) else { return nil }
        return all.firstIndex { $0.account.id == id }
    }
}
