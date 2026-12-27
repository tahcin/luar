import AppKit

// What can be done with an account, once for both looks: log in, start a session, add one, remove one. Every deed that
// touches an account's folder is AccountFolder's or AccountRemoval's, which ask AccountGuard first; nothing here knows
// where the folders are. Below it, what an account's pass says (PassFacts), worked out from what is already known.

@MainActor
struct AccountWork {
    let env: MainPageEnvironment
    /// Something to tell the person: a title, and why.
    var say: (String, String) -> Void

    /// An account was hidden because it is being removed, or came back.
    static let didChange = Notification.Name("LuarAccountWorkChanged")
    private static func changed() { NotificationCenter.default.post(name: didChange, object: nil) }

    /// Only the checks: a made-up home folder, with a Trash of its own, for all of it to happen in.
    var madeUp: (home: URL, trash: (URL) throws -> URL?)?

    static func folder(_ a: Account) -> String { a.isPrimary ? "~/.claude" : "~/.claude-accounts/\(a.dir.lastPathComponent)" }

    // MARK: Sessions

    /// When a login was asked for here: a session opened after that is where it happens.
    private(set) static var loginAsked: [String: Date] = [:]

    /// A session on the account with /login in Claude's input. The person sends it: nothing logs in by itself.
    /// `first`: the account never had a login, and Claude asks for one by itself.
    func logIn(_ a: Account, first: Bool = false) {
        if env.openTab != nil {
            if !first { FirstPrompt.queueLogin(for: Paths.home.path) }
            Self.loginAsked[a.id] = Date()
        }
        openTab(Launch(kind: .claude(resume: nil), cwd: Paths.home.path, configDir: a.isPrimary ? nil : a.dir.path), a)
    }

    func openTab(_ launch: Launch, _ account: Account?) {
        guard let openTab = env.openTab else {
            say("Open \(AppName.shown)'s main window", "This preview window can’t open terminal tabs. Use Accounts in \(AppName.shown)'s main window.")
            return
        }
        openTab(launch, account)
    }

    /// A new Claude session on the account. The window's own way, so the sheet closes and the folder is remembered.
    func start(_ a: Account, in folder: String) {
        if let wc = MainWindowController.existing, env.openTab != nil { wc.startSession(account: a, folder: folder); return }
        openTab(Launch(kind: .claude(resume: nil), cwd: folder, configDir: a.isPrimary ? nil : a.dir.path), a)
    }

    /// Projects a session is likely to be started in: pinned ones, then the latest. Folders that are gone are left out.
    func projects(_ most: Int = 8) -> [String] {
        var out: [String] = []
        let spine = DataSpine.shared, live = env.sessions?.snapshot.live.filter { $0.status != .exited }.map(\.projectKey) ?? []
        let known = spine.map { s in (pinned: s.order.order.arrange(PinnedProjects.paths), others: s.order.order.latest(live + env.store.recentFolders)) }
        for p in known.map({ $0.pinned + $0.others }) ?? PinnedProjects.paths + live + env.store.recentFolders where !out.contains(p) && FileManager.default.fileExists(atPath: p) {
            out.append(p)
            if out.count == most { break }
        }
        return out
    }

    // MARK: Adding

    /// The person's zsh `claude-add <name>` (from ~/.claude-switch.zsh, sourced by ~/.zshrc), when present.
    private var hasClaudeAdd: Bool {
        let home = madeUp?.home ?? Paths.home
        guard let fn = try? String(contentsOf: home.appendingPathComponent(".claude-switch.zsh"), encoding: .utf8), fn.contains("claude-add()") else { return false }
        let rc = (try? String(contentsOf: home.appendingPathComponent(".zshrc"), encoding: .utf8)) ?? ""
        return rc.contains("claude-switch.zsh")
    }

    /// Why accounts can't be added in this copy of the app; nil when they can.
    func whyNotAdd(installed: Bool = AppCopy.isInstalled) -> String? { AccountFolder.whyNot(installed: installed, madeUp: madeUp?.home) }

    /// What is wrong with a folder name for a new account.
    func problem(_ name: String) -> String? {
        guard name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$"#, options: .regularExpression) != nil else {
            return "Use letters, digits, dots, dashes or underscores (up to 32), starting with a letter or digit. The name becomes a folder and a picker choice in Terminal."
        }
        if AccountFolder.exists(name, madeUp: madeUp?.home) {
            return "~/.claude-accounts/\(name) already exists."
        }
        if env.store.accounts.contains(where: { $0.name.lowercased() == name.lowercased() }) || Int(name) != nil {
            return "“\(name)” would clash with an existing account in the claude picker."
        }
        return nil
    }

    /// The folder for a name as people write one: "Nightly jobs" is nightly-jobs. Empty when nothing of it can be used.
    static func folderName(_ name: String) -> String {
        let plain = (name.applyingTransform(.toLatin, reverse: false) ?? name).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en")).lowercased()
        var out = ""
        for c in plain.unicodeScalars {
            if c.isASCII, CharacterSet.alphanumerics.contains(c) || c == "." || c == "_" { out.unicodeScalars.append(c) } else if !out.isEmpty, out.last != "-" { out += "-" }
        }
        return String(out.prefix(32)).trimmingCharacters(in: CharacterSet(charactersIn: "-._"))
    }

    /// Makes the folder and opens a session in it, where the login happens. `called`: the name as it was written, for when
    /// it says more than the folder's.
    func add(_ name: String, called: String? = nil) {
        guard let openTab = env.openTab, whyNotAdd() == nil else { if let why = whyNotAdd() { say("Can't add an account here", why) }; return }
        if let called { AccountPrefs.setDisplayName(called, for: AccountFolder.account(name, madeUp: madeUp?.home)) }
        let home = (madeUp?.home ?? Paths.home).path
        if hasClaudeAdd {
            guard let command = try? AccountFolder.addCommand(name) else { say("Can't add an account here", RealData.Act.addAccount.why); return }
            // A login shell (it sources ~/.zshrc, so claude-add exists), then type the command into it.
            let before = Set(MainWindowController.existing?.tabs.tabs.map(\.id) ?? []), say = self.say
            openTab(Launch(kind: .shell, cwd: home, configDir: nil), nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                MainActor.assumeIsolated {
                    if let tab = MainWindowController.existing?.tabs.tabs.first(where: { !before.contains($0.id) }) {
                        tab.core.send(command + "\r")
                    } else {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                        say("Run claude-add in the new tab", "Paste the command (copied: \(command)), press Return, then type /login.")
                    }
                }
            }
        } else {
            // No claude-add: do what it does (folder plus shared symlinks), then start Claude there.
            let dir: URL
            do { dir = try AccountFolder.make(name, madeUp: madeUp?.home) } catch {
                say("Couldn’t create the account folder", error.localizedDescription)
                return
            }
            openTab(Launch(kind: .claude(resume: nil), cwd: home, configDir: dir.path), nil)
        }
    }

    // MARK: Removing

    /// Being removed: out of sight for as long as it can be taken back. Nothing has happened to its folder yet.
    private(set) static var leaving: Set<String> = []

    /// Why it can't be removed at all; nil when it can.
    func whyNotRemove(_ a: Account) -> AccountRemoval.Failure? {
        AccountRemoval.check(a, madeUp: madeUp?.home)
    }

    /// Claude writes in the folder while it runs, so an account in use stays. Every session counts, wherever it is open.
    func inUse(_ a: Account) -> Int { max(PassFacts.sessions(on: a, env).count, env.store.sessions[a.id]?.count ?? 0) }

    /// Asks at the button it was asked with, then puts the account out of sight. Its folder goes to the Trash when nobody
    /// has taken it back for six seconds, so that Undo never has to bring a login back: it was never gone.
    /// `then`: where new sessions start afterwards, when this was the default. `gone`: it is out of sight.
    func remove(_ a: Account, then: String?, from view: NSView?, in window: NSWindow? = nil, show: @escaping (PassSession) -> Void, gone: @escaping () -> Void) {
        let name = a.displayName
        if let why = whyNotRemove(a) { say("\(name) can’t be removed", why.description); return }
        let n = inUse(a)
        if n > 0 {
            let open = PassFacts.sessions(on: a, env).first { $0.tab != nil || $0.host != nil }
            let what = n == 1 ? "A session is open on it, and Claude keeps writing in its folder." : "\(n) sessions are open on it, and Claude keeps writing in its folder."
            Ask.show(Question(title: "\(name) is in use", message: what + (n == 1 ? " Close it first." : " Close them first."),
                              yes: open.map { $0.tab == nil ? "Go to \($0.place)" : n == 1 ? "Go to it" : "Go to the first" } ?? "All right", no: "Not now", destroys: false),
                     from: view, in: window) { _ in if let open { show(open) } }
            return
        }
        let start = then.map { " " + $0 } ?? ""
        Ask.show(Question(title: "Remove \(name)?", message: "Its folder \(Self.folder(a)) goes to the Trash, with its history and settings.\(start) Your Claude account itself stays as it is, and so does its login in this Mac’s Keychain.", yes: "Remove"),
                 from: view, in: window) { _ in
            Self.leaving.insert(a.id)
            Self.changed()
            gone()
            Toasts.undo("Removing \(name)", "Its folder goes to the Trash", lead: .icon("trash"), key: "account.remove." + a.id, in: window,
                        undo: { Self.leaving.remove(a.id); Self.changed() },
                        kept: { finish(a) })
        }
    }

    /// Nobody took it back. Everything is asked once more: a session may have been started on it meanwhile.
    func finish(_ a: Account) {
        defer { Self.leaving.remove(a.id); Self.changed() }
        let name = a.displayName
        guard inUse(a) == 0 else { say("\(name) wasn’t removed", "A session was started on it in the meantime."); return }
        switch AccountRemoval.moveToTrash(a, madeUp: madeUp) {
        case .success:
            AccountPrefs.forget(a.id)   // its being the default too: nobody chose another
        case .failure(let f):
            say("\(name) wasn’t removed", f.description)
        }
    }
}

// MARK: - .claude.json, kept

/// What each account's .claude.json says, kept for the app's life: the first frame of a sheet already has it, and a
/// re-read only changes what changed.
@MainActor
enum AccountProfiles {
    private static var kept: [String: AccountProfile] = [:]
    private static var readAt: [String: Date] = [:]
    private static var stamp: [String: Date] = [:]
    private static var loading = false

    static func of(_ id: String) -> AccountProfile? { kept[id] }

    /// Re-reads a file when it changed, at most every 30 s per account (Claude rewrites it during sessions). Off the main
    /// thread; `then` when something was read.
    static func refresh(_ list: [Account], then: @escaping () -> Void) {
        guard !loading else { return }
        var due: [Account] = []
        for a in list {
            var st = stat()
            let mtime = stat(a.configFile.path, &st) == 0 ? Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)) : .distantPast
            let fresh = kept[a.id] != nil && stamp[a.id] == mtime
            let recent = (readAt[a.id] ?? .distantPast).timeIntervalSinceNow > -30
            if !fresh && (kept[a.id] == nil || !recent) { due.append(a); stamp[a.id] = mtime }
        }
        guard !due.isEmpty else { return }
        loading = true
        DispatchQueue.global(qos: .utility).async {
            let loaded = due.map { ($0.id, AccountProfile.load($0)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    loading = false
                    for (id, p) in loaded { kept[id] = p; readAt[id] = Date() }
                    then()
                }
            }
        }
    }
}

// MARK: - What a pass says

/// A session that is open on an account.
struct PassSession: Equatable {
    var title: String
    var state: LanternState
    /// Its project, or the app it runs in when that isn't this one.
    var place: String
    var tab: UUID?
    /// The app a session outside runs in.
    var host: pid_t?
}

struct PassFacts: Equatable, Identifiable {
    enum Standing: Equatable {
        case fine
        /// Runs out before its reset: when, and how many minutes early.
        case early(Date, Int)
        case out(until: Date)
        case loggedOut(LoginProblem)
        /// Claude has never been logged in to here.
        case never
        /// A session is open in which the login is under way.
        case loggingIn(UUID?)
        /// Not an account yet: its pass is being filled in.
        case draft
    }
    var id: String
    var name = "", crest = "mountain", email = "", plan = "", folder = ""
    var isPrimary = false, isDefault = false
    var standing = Standing.fine
    /// What is used, in words, for the back.
    var usage = ""
    /// Its tokens today and in the last seven days, for the back.
    var activity = ""
    /// Its two windows, for the front; without any, what is to be said instead. Neither while it is logged out.
    var five: UsageWindow?, week: UsageWindow?, unread = ""
    /// "as of 2:40 pm", when the numbers aren't fresh, or "updating".
    var when: String?
    var sessions: [PassSession] = []
    /// Its colour, while colours of one's own are on.
    var colour: String?
    /// Why it can't be removed, or a session started on it.
    var staysBecause: String?, noSessionBecause: String?

    /// On the stamped pass: no default any more (the first two choices in Settings), said like the button that sets one.
    static var wayBack: String { StartAccount.Rule.now == .last ? "Start on the project’s last" : "Start where most is left" }

    /// Its login works, as far as anyone knows.
    var isIn: Bool { switch standing { case .loggedOut, .never, .loggingIn, .draft: return false; default: return true } }

    /// The one thing worth saying about it on the front, and whether it wants you.
    func tell(now: Date = Date()) -> (words: String, wants: Bool)? {
        switch standing {
        case .fine: return nil
        case .early(let at, let m): return ("Runs out around \(Forecast.clock(at, now: now)), " + "\(Forecast.long(m)) early".replacingOccurrences(of: " ", with: "\u{a0}"), true)   // the end stays together
        case .out(let until): return ("Out of usage until \(Forecast.clock(until, now: now))", false)
        case .loggedOut(let p): return (p == .expired ? "The login expired" : "Claude has no login for it any more", true)
        case .never: return ("Not logged in yet", true)
        case .loggingIn: return ("Its login is waiting in an open session", false)
        case .draft: return nil
        }
    }
    /// The same in two words, at the foot of a slip.
    func word(now: Date = Date()) -> (words: String, wants: Bool)? {
        switch standing {
        case .fine: return nil
        case .early: return ("Runs out early", true)
        case .out(let until): return ("Back \(Forecast.clock(until, now: now))", false)
        case .loggedOut: return ("Logged out", true)
        case .never: return ("Not logged in", true)
        case .loggingIn: return ("Logging in", false)
        case .draft: return nil
        }
    }
    func spoken(now: Date = Date()) -> String {
        [name.isEmpty ? "New account" : name, isDefault ? "new sessions start here" : nil, tell(now: now)?.words].compactMap { $0 }.joined(separator: ", ")
    }

    // MARK: Reading them

    @MainActor static func sessions(on a: Account, _ env: MainPageEnvironment) -> [PassSession] {
        guard let snap = env.sessions?.snapshot else { return [] }
        var out = snap.live.filter { $0.account.id == a.id && ($0.isClaude || $0.kind == .claude) && $0.status != .exited }.map { s -> PassSession in
            let f = DataSpine.shared?.face(s.id) ?? SessionFace.make(s)
            return PassSession(title: f.title, state: LanternState(rawValue: f.state.rawValue) ?? .idle, place: s.projectName, tab: s.id)
        }
        out += snap.outside.filter { $0.account.id == a.id && !$0.ended }.map {
            PassSession(title: $0.name, state: $0.status == .working ? .working : $0.status == .waiting ? .needs : .idle, place: $0.app ?? "Outside \(AppName.shown)", host: $0.hostAppPid)
        }
        let turn: [LanternState: Int] = [.needs: 0, .stopped: 1, .working: 2]
        return out.enumerated().sorted { (turn[$0.element.state] ?? 3, $0.offset) < (turn[$1.element.state] ?? 3, $1.offset) }.map(\.element)
    }

    /// The accounts of the sheet, in the person's order: not one that is already gone, or on its way.
    @MainActor static func accounts(_ env: MainPageEnvironment) -> [Account] {
        AccountPrefs.ordered(env.store.accounts.filter { !AccountWork.leaving.contains($0.id) && ($0.isPrimary || FileManager.default.fileExists(atPath: $0.dir.path)) })
    }

    @MainActor static func all(_ work: AccountWork, now: Date = Date()) -> [PassFacts] {
        let env = work.env, list = accounts(env), chosen = AccountPrefs.defaultAccountId
        return list.map { a in
            var f = PassFacts(id: a.id, name: a.displayName, crest: AccountPrefs.crest(for: a, in: env.store.accounts), folder: AccountWork.folder(a))
            let p = AccountProfiles.of(a.id)
            f.email = p?.email.isEmpty == false ? p!.email : a.email
            f.plan = plan(p, tier: a.tier)
            f.isPrimary = a.isPrimary
            f.isDefault = a.id == chosen
            f.sessions = sessions(on: a, env)
            let usage = env.store.usage[a.id]?.droppingExpired(now: now)
            let cast = DataSpine.shared?.forecast(a.id) ?? Forecast.make(usage, login: AccountLogin.problem(for: a), now: now)
            let own = env.sessions?.snapshot.live.filter { $0.account.id == a.id && $0.kind == .claude && $0.status != .exited } ?? []
            if let problem = AccountLogin.problem(for: a) {
                let asked = AccountWork.loginAsked[a.id]
                let s = asked.flatMap { t in own.first { $0.startedAt >= t.addingTimeInterval(-1) } }
                f.standing = s.map { .loggingIn($0.id) } ?? .loggedOut(problem)
            } else if f.email.isEmpty {
                f.standing = own.first.map { .loggingIn($0.id) } ?? .never
            } else {
                switch cast {
                case .early(let m, let reset): f.standing = .early(reset.addingTimeInterval(-Double(m) * 60), m)
                case .out(let until): f.standing = .out(until: until)
                default: break
                }
            }
            f.usage = used(usage, f.standing, cast, note: UsageLook.note(a.id), now: now)
            if f.isIn {
                let seen = env.store.usage[a.id], note = UsageLook.note(a.id)
                if let p = UsageWindow.pair(seen, note: note, now: now) {
                    (f.five, f.week) = (p.five, p.week)
                    f.when = seen?.asOf(now: now).map { note == .looking ? "updating" : $0 }
                } else { f.unread = f.usage }
            }
            f.activity = ActivityLately.words[a.id] ?? ""
            f.colour = OwnColour.on ? OwnColour.name(account: a.id) : nil
            f.staysBecause = a.isPrimary ? "This is Claude’s own folder, ~/.claude. \(AppName.shown) leaves it alone." : work.whyNotRemove(a)?.description
            f.noSessionBecause = f.isIn ? Commands.unusable(a, now: now) : "Log in first"
            return f
        }
    }

    /// "Max 5x"; "Team, Tier 1 seat at Acme".
    static func plan(_ p: AccountProfile?, tier: String) -> String {
        guard let p, p.signedIn else { return tier }
        let words = p.chips.joined(separator: ", ")
        guard p.isTeam, !p.organizationName.isEmpty else { return words.isEmpty ? tier : words }
        return words + " at " + p.organizationName
    }

    /// What is used of the five hours and how long the rest lasts.
    static func used(_ u: Usage?, _ standing: Standing, _ cast: Forecast, note: UsageNote? = nil, now: Date = Date()) -> String {
        switch standing {
        case .loggedOut, .never, .loggingIn, .draft: return "Shown once you are logged in"
        case .out(let until): return "Used up until \(Forecast.clock(until, now: now))"
        default: break
        }
        guard let u, let s = u.session else {
            switch note {
            case .looking: return "Looking"
            case .cannot(let why, _): return why
            case nil: return "Not known yet"
            }
        }
        let part = s.usedWords
        switch cast {
        case .early(let m, let reset): return "\(part), runs out around \(Forecast.clock(reset.addingTimeInterval(-Double(m) * 60), now: now))"
        case .lasts(let reset): return "\(part), lasts until its reset \(Forecast.moment(reset, now: now))"
        default:
            if let read = u.readWords() { return "\(part), \(read)" }
            return s.resetsAt.map { "\(part), resets \(Forecast.moment($0, now: now))" } ?? part
        }
    }
}
