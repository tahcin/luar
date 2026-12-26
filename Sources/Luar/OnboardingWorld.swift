import AppKit
import Network
import PtydProto

// What the first run finds out and does. Nothing here happens by itself: the installer and a login run when their button is
// pressed, macOS is asked about a folder or about notices when the page has said so and Continue is pressed.
//
// `LiveOnbWorld` is the real one. In a test copy it only looks: it installs nothing, logs nobody in and asks macOS for
// nothing, unless a check gives it a made-up home folder with stand-ins in it. The made-up one for pictures is
// OnboardingPreview's.

@MainActor protocol OnbWorld: AnyObject {
    /// What is true on this Mac. Comes back within a few seconds, whatever doesn't answer.
    func look(_ then: @escaping (OnbFacts) -> Void)

    /// Runs Anthropic's installer in `t`. `reading`: how much it has downloaded, when that can be known.
    func install(in t: OnbTerminal, reading: @escaping (InstallerWatch.Reading) -> Void, then: @escaping (OnbRun.Claude, ClaudeCode?) -> Void)
    func stopInstalling()
    /// The person shows us the `claude` to use; nil: they thought better of it, or it wasn't one.
    func locate(from window: NSWindow?, then: @escaping (ClaudeCode?) -> Void)

    /// Claude Code's own login. `then`: every login there is now, or nil when it wasn't finished.
    func logIn(console: Bool, another: Bool, in t: OnbTerminal, then: @escaping ([OnbLogin]?) -> Void)
    func stopLogin()
    static func loginCommand(console: Bool) -> String

    func chooseFolder(from window: NSWindow?, then: @escaping (OnbProject?) -> Void)
    func project(at path: String) -> OnbProject?
    /// An empty folder of this name in ~/Code: the project, or what is wrong with the name.
    func makeFolder(_ name: String, drawing: String) -> Result<OnbProject, OnbProblem>
    /// macOS asks about the folder now; false after a no.
    func askAbout(_ p: OnbProject, then: @escaping (Bool) -> Void)
    func askNotices(_ then: @escaping (Bool) -> Void)
    /// Without asking: may we now? For when the person comes back from System Settings.
    func noticesAllowed(_ then: @escaping (Bool) -> Void)
    func openFolderSettings()
    func openNoticeSettings()
    func openHelp()

    /// What they want to be called; nil: they would rather not. Never asked again.
    func call(_ name: String?)
    /// The choices become the app's own.
    func settle(_ run: OnbRun)
}

struct OnbProblem: Error, Equatable { var words: String }

extension OnbWorld {
    static func loginCommand(console: Bool) -> String { "claude auth login" + (console ? " --console" : "") }
}

@MainActor final class LiveOnbWorld: OnbWorld {
    /// For a check: another home folder, and stand-ins for what would be installed and run.
    struct MadeUp { var home: String; var installer: String; var folders: [String] = [] }
    private let madeUp: MadeUp?
    private var home: String { madeUp?.home ?? NSHomeDirectory() }
    /// A test copy only looks.
    private var why: String? { AppCopy.current == .test && madeUp == nil ? "This is a test copy, so it does nothing on this Mac." : nil }
    private var store: Store { MainWindowController.shared.store }

    init(madeUp: MadeUp? = nil) { self.madeUp = madeUp }

    // MARK: Looking

    func look(_ then: @escaping (OnbFacts) -> Void) {
        let accounts = self.accounts, home = self.home
        var f = OnbFacts(), left = 4, over = false
        if madeUp == nil { f.name = You.name ?? (You.hasAnswered ? nil : You.suggested) ?? "" }
        let hurry = DispatchWorkItem { MainActor.assumeIsolated { if !over { over = true; then(f) } } }
        func one() { left -= 1; if left == 0, !over { over = true; hurry.cancel(); then(f) } }
        // The person is looking at an empty street: what hasn't answered by then counts as not there, and each step
        // looks again before it does anything.
        DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: hurry)

        let places = madeUp.map { [$0.home + "/.local/bin/claude"] }, shell = madeUp == nil
        DispatchQueue.global(qos: .userInitiated).async {
            let c = ClaudeCode.find(home: home, known: shell ? ClaudeCode.kept : nil, places: places, asksShell: shell)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                f.claude = c
                if shell, let c, AppCopy.current != .test { ClaudeCode.kept = c.path }
                one()
            } }
        }
        logins(accounts) { l in f.logins = l; f.usual = self.usual(among: l); f.picked = f.usual != nil && f.usual == AccountPrefs.defaultAccountId; one() }
        if madeUp == nil {
            // the same reading as for "Bring in your sessions" and Earlier
            BringIn.look { f.projects = BringIn.found(); one() }
        } else {
            let index = EarlierIndex(file: nil)
            index.look(accounts) {
                let all = index.sessions, cwds = Set(all.map(\.cwd))
                DispatchQueue.global(qos: .userInitiated).async {
                    EarlierFolders.look(cwds, home: home)
                    DispatchQueue.main.async { MainActor.assumeIsolated {
                        f.projects = BringIn.projects(all, home: home) { _ in nil }
                        ProjectFaces.shared.ensure(f.projects.map(\.path))
                        for i in f.projects.indices { f.projects[i].drawing = ProjectFaces.shared.drawing(for: f.projects[i].path) }
                        one()
                    } }
                }
            }
        }
        NoticePermission.look { f.noticesAllowed = $0 == .on; one() }
    }

    private var accounts: [Account] {
        guard let madeUp else { return AccountPrefs.ordered(AccountDiscovery.discover(fresh: true)) }
        let dir = URL(fileURLWithPath: madeUp.home), more = (try? FileManager.default.contentsOfDirectory(atPath: madeUp.home + "/.claude-accounts"))?.sorted() ?? []
        return ([Account(index: 1, name: "main", dir: dir.appendingPathComponent(".claude"), isPrimary: true)]
                + more.enumerated().map { Account(index: $0.offset + 2, name: $0.element, dir: dir.appendingPathComponent(".claude-accounts/" + $0.element), isPrimary: false) }).map(read)
    }
    private func config(_ a: Account) -> [String: Any]? {
        AccountDiscovery.config(madeUp.map { URL(fileURLWithPath: $0.home + (a.isPrimary ? "" : "/.claude-accounts/" + a.name) + "/.claude.json") } ?? a.configFile)
    }
    private func read(_ a: Account) -> Account { AccountDiscovery.withProfile(a, config: config(a)) }

    /// The accounts Claude Code is logged in to. It is asked itself; where it gives no answer, what it wrote down about
    /// the account counts.
    private func logins(_ accounts: [Account], _ then: @escaping ([OnbLogin]) -> Void) {
        var isIn: [String: Bool] = [:], left = accounts.count
        func done() { then(accounts.filter { isIn[$0.id] == true }.map { login($0, among: accounts) }) }
        guard left > 0 else { done(); return }
        for a in accounts {
            let wrote = !a.email.isEmpty || config(a)?["primaryApiKey"] != nil
            func answer(_ yes: Bool) { isIn[a.id] = yes; left -= 1; if left == 0 { done() } }
            // Never logged in, or nothing may be asked here: nobody needs to be woken for that.
            guard wrote, madeUp == nil, AppCopy.current != .test else { answer(wrote && AccountLogin.problem(for: a) == nil); continue }
            ClaudeAuth.ask(a) { check in
                AccountLogin.saw(check, for: a.id)
                switch check {
                case .signedIn: answer(true)
                case .signedOut: answer(false)
                case .unknown: answer(AccountLogin.problem(for: a) == nil)
                }
            }
        }
    }
    private func login(_ a: Account, among all: [Account]) -> OnbLogin {
        let o = config(a)?["oauthAccount"] as? [String: Any], kind = o?["organizationType"] as? String ?? ""
        var plan = a.tier
        if plan.isEmpty { plan = ["claude_team": "Team", "claude_enterprise": "Enterprise", "claude_max": "Max", "claude_ultra": "Ultra", "claude_pro": "Pro"][kind] ?? (o == nil ? "Paid by use" : "") }
        return OnbLogin(id: a.id, name: name(a, o, kind), crest: AccountPrefs.crest(for: a, in: all), email: a.email, plan: plan)
    }
    /// "main" and the folders made here say nothing to the person: a team's account has the team's name, another one is
    /// theirs. Only until they name it themselves.
    private func name(_ a: Account, _ o: [String: Any]?, _ kind: String) -> String {
        guard AccountPrefs.customName(for: a) == nil, a.name == "main" || a.name.hasPrefix(Self.folder) else { return a.displayName }
        let team = o?["organizationName"] as? String ?? ""
        if kind == "claude_team" || kind == "claude_enterprise", !team.isEmpty { return String(team.prefix(24)) }
        return a.isPrimary ? "Personal" : a.name.replacingOccurrences(of: "-", with: " ").capitalized
    }
    private static let folder = "account-"
    private func usual(among l: [OnbLogin]) -> String? {
        let id = AccountPrefs.defaultAccountId
        return l.contains { $0.id == id } ? id : l.first?.id
    }

    // MARK: Claude Code

    private var installing: OnbTerminal?, watch: InstallerWatch?

    func install(in t: OnbTerminal, reading: @escaping (InstallerWatch.Reading) -> Void, then: @escaping (OnbRun.Claude, ClaudeCode?) -> Void) {
        if let why { then(.failed(why), nil); return }
        stopInstalling()
        let home = self.home, w = InstallerWatch(home: home, asksSize: madeUp == nil)
        installing = t; watch = w
        w.start(reading)
        t.onEnd = { [weak self, weak t] code in
            guard let self, let t, self.installing === t else { return }
            w.stop()
            self.installing = nil; self.watch = nil
            let lines = t.lines
            DispatchQueue.global(qos: .userInitiated).async {
                // Whatever it says, what counts is what is there: by its path, because this app's own PATH doesn't have it yet.
                let c = code == 0 ? ClaudeCode.at(home + "/.local/bin/claude", home: home) : nil
                let end: OnbRun.Claude = c != nil ? .done : InstallerEnd.read(code: code, lines: lines, online: InstallerEnd.isOnline())
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    if let c, self.madeUp == nil { ClaudeCode.kept = c.path }
                    then(end, c)
                } }
            }
        }
        // `pipefail`: without it a download that failed would look like an installer that had nothing to do.
        var env = ClaudeCode.environment(home: home, tool: nil)
        env["TERM"] = "xterm-256color"; env["NO_COLOR"] = nil
        t.run(.init(executable: PtyHost.shell, args: ["-o", "pipefail", "-c", madeUp?.installer ?? ClaudeCode.installer], execName: "zsh", environment: env.map { "\($0.key)=\($0.value)" }.sorted(), cwd: home))
    }
    func stopInstalling() { watch?.stop(); watch = nil; installing?.stop(); installing = nil }

    func locate(from window: NSWindow?, then: @escaping (ClaudeCode?) -> Void) {
        if why != nil { then(nil); return }
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = false; p.showsHiddenFiles = true; p.treatsFilePackagesAsDirectories = true
        p.prompt = "Use this one"
        p.message = "Show \(AppName.shown) the claude it should use."
        ask(p, window) { url in
            guard let url else { then(nil); return }
            DispatchQueue.global(qos: .userInitiated).async {
                let c = ClaudeCode.at(url.path)
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    if let c { ClaudeCode.kept = c.path } else { Toasts.failed("That isn’t Claude Code", "\(url.lastPathComponent) didn’t answer with a version of it.", in: window) }
                    then(c)
                } }
            }
        }
    }
    private func ask(_ p: NSOpenPanel, _ window: NSWindow?, _ then: @escaping (URL?) -> Void) {
        let end: (NSApplication.ModalResponse) -> Void = { r in MainActor.assumeIsolated { then(r == .OK ? p.url : nil) } }
        if let window { p.beginSheetModal(for: window, completionHandler: end) } else { p.begin(completionHandler: end) }
    }

    // MARK: Logging in

    private var login: (t: OnbTerminal, made: Account?)?

    func logIn(console: Bool, another: Bool, in t: OnbTerminal, then: @escaping ([OnbLogin]?) -> Void) {
        func refuse(_ s: String) { t.say(s + "\r\n"); then(nil) }
        if let why { refuse(why); return }
        stopLogin()
        let all = accounts
        guard let claude = madeUp.map({ $0.home + "/.local/bin/claude" }) ?? ClaudeCode.kept ?? ClaudeCode.find(asksShell: false)?.path else { refuse("Claude Code isn’t on this Mac."); return }
        var target = all.first { $0.isPrimary }, made: Account?
        if another {
            // an account that is there and logged out comes first; else a new one, in a folder of its own
            if let out = all.first(where: { $0.email.isEmpty || AccountLogin.problem(for: $0) != nil }), !out.isPrimary || out.email.isEmpty { target = out } else {
                let n = (2...99).first { n in !AccountFolder.exists(Self.folder + "\(n)", madeUp: madeUpURL) && !all.contains { $0.name == Self.folder + "\(n)" } } ?? 99
                do {
                    let dir = try AccountFolder.make(Self.folder + "\(n)", madeUp: madeUpURL)
                    made = Account(index: n, name: dir.lastPathComponent, dir: dir, isPrimary: false)
                    target = made
                } catch { refuse(error.localizedDescription); return }
            }
        }
        guard let target else { refuse("There is no account folder to log in to."); return }
        login = (t, made)
        t.onEnd = { [weak self, weak t] code in
            guard let self, let t, self.login?.t === t else { return }
            self.login = nil
            guard code == 0 else { self.takeBack(made); then(nil); return }
            // Claude Code said yes. What it says about the account is in its own file now.
            if self.madeUp == nil { AccountLogin.saw(.signedIn(ends: nil), for: target.id) }
            let now = self.accounts
            self.logins(now) { l in
                var l = l
                if !l.contains(where: { $0.id == target.id }), let a = now.first(where: { $0.id == target.id }) { l.append(self.login(a, among: now)) }
                then(l)
            }
        }
        var env = ClaudeCode.environment(home: home, tool: claude)
        env["TERM"] = "xterm-256color"; env["NO_COLOR"] = nil
        if !target.isPrimary { env["CLAUDE_CONFIG_DIR"] = target.dir.path }
        t.run(.init(executable: claude, args: ["auth", "login"] + (console ? ["--console"] : []), execName: "claude", environment: env.map { "\($0.key)=\($0.value)" }.sorted(), cwd: home))
    }
    private var madeUpURL: URL? { madeUp.map { URL(fileURLWithPath: $0.home) } }
    func stopLogin() {
        guard let l = login else { return }
        login = nil
        l.t.stop()
        takeBack(l.made)
    }
    /// A folder made for a login that never came goes again, to the Trash.
    private func takeBack(_ a: Account?) {
        guard let a else { return }
        if let madeUp { try? FileManager.default.removeItem(atPath: madeUp.home + "/.claude-accounts/" + a.name); return }
        _ = AccountRemoval.moveToTrash(a)
    }

    // MARK: Folders

    func project(at path: String) -> OnbProject? {
        let place = FolderPlace.of(path, home: home), p = place == nil ? ProjectHome.project(forCwd: path) : path
        return OnbProject(path: p, name: SessionStore.projectName(p), drawing: ProjectFaces.shared.drawing(for: p), guarded: place, mine: true)
    }
    func chooseFolder(from window: NSWindow?, then: @escaping (OnbProject?) -> Void) {
        if let madeUp { then(madeUp.folders.first.flatMap(project)); return }
        if why != nil { then(nil); return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Choose"
        p.message = "Which folder should Claude work in?"
        ask(p, window) { [weak self] url in then(url.flatMap { self?.project(at: $0.path) }) }
    }
    func makeFolder(_ name: String, drawing: String) -> Result<OnbProject, OnbProblem> {
        if let why { return .failure(.init(words: why)) }
        let code = home + "/Code", path = code + "/" + name
        guard !FileManager.default.fileExists(atPath: path) else { return .failure(.init(words: "There is already a \(name) in ~/Code.")) }
        do { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) } catch { return .failure(.init(words: error.localizedDescription)) }
        ProjectFaces.shared.choose(drawing, for: path)
        return .success(OnbProject(path: path, name: SessionStore.projectName(path), drawing: drawing, mine: true, fresh: true))
    }
    func askAbout(_ p: OnbProject, then: @escaping (Bool) -> Void) {
        if why != nil { then(true); return }
        BringIn.ask(about: p, then: then)
    }
    func openFolderSettings() { open("x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") }

    // MARK: Notices, and pages elsewhere

    func askNotices(_ then: @escaping (Bool) -> Void) { NoticePermission.ask { then($0 == .on) } }
    func noticesAllowed(_ then: @escaping (Bool) -> Void) { NoticePermission.look { then($0 == .on) } }
    func openNoticeSettings() { if why == nil, madeUp == nil { NoticePermission.openSettings() } }
    func openHelp() { if why == nil, madeUp == nil { MochiSettings.openWebLink(ClaudeCode.help) } }
    private func open(_ s: String) { if why == nil, madeUp == nil, let u = URL(string: s) { NSWorkspace.shared.open(u) } }

    // MARK: The choices

    /// Takes back what this run has brought in, so that going back and unticking one takes it away again.
    private var undo: (() -> Void)?

    func call(_ name: String?) { You.answer(name) }
    func settle(_ run: OnbRun) {
        guard !run.again, !run.returning else { return }
        MochiSettings.skipPermissions = !run.asks
        MochiSettings.asksFirst = run.asks
        MochiSettings.notifyWaiting = run.tells
        let ids = accounts
        for l in run.facts.logins {
            if let a = ids.first(where: { $0.id == l.id }), AccountPrefs.customName(for: a) == nil, l.name != a.displayName { AccountPrefs.setDisplayName(l.name, for: a) }
        }
        if let u = run.facts.usual, run.facts.picked, run.facts.logins.count > 1 { AccountPrefs.defaultAccountId = u }
        undo?()
        undo = BringIn.bring(run.pick.taken, of: run.pick)
        BringIn.kept = [:]
    }
}

// MARK: - The places macOS guards

/// Which folders macOS asks about before an app may read them, told from the path alone: looking would already ask.
enum FolderPlace {
    static func of(_ path: String, home: String = NSHomeDirectory()) -> String? {
        // the disk doesn't tell large letters from small ones, and neither does macOS when it asks
        func within(_ folder: String) -> Bool {
            guard let r = path.range(of: home + "/" + folder, options: [.anchored, .caseInsensitive]) else { return false }
            return r.upperBound == path.endIndex || path[r.upperBound] == "/"
        }
        for n in ["Desktop", "Documents", "Downloads"] where within(n) { return n }
        if within("Library/Mobile Documents") { return "iCloud Drive" }
        // Dropbox, Google Drive and the like: "GoogleDrive-somebody@example.com" is named without whose it is
        if within("Library/CloudStorage") {
            let service = path.dropFirst(home.count).split(separator: "/").dropFirst(2).first.map { $0.prefix { $0 != "-" } } ?? ""
            return ["": "cloud storage", "GoogleDrive": "Google Drive", "OneDrive": "OneDrive"][String(service)] ?? String(service)
        }
        if path.hasPrefix("/Volumes/"), let disk = path.split(separator: "/").dropFirst().first { return String(disk) }
        return nil
    }
}

/// Why an installer ended the way it did.
enum InstallerEnd {
    /// curl's own numbers for "couldn't get there", from the pipe's exit code.
    private static let nowhere: Set<Int32> = [5, 6, 7, 28, 35, 52, 56]
    static func read(code: Int32?, lines: [String], online: Bool) -> OnbRun.Claude {
        if !online || code.map(nowhere.contains) == true { return .offline }
        let said = lines.dropFirst().joined(separator: "\n").lowercased()
        if said.contains("could not resolve host") { return .offline }
        if code == 0 { return .failed("It said it was done, but Claude Code isn’t where it puts it.") }
        if said.contains("eacces") || said.contains("permission denied") || said.contains("operation not permitted") { return .failed("Its last line says why. This one is about a folder it may not write to.") }
        if said.contains("enospc") || said.contains("no space left") { return .failed("Its last line says why. There isn’t enough room on this Mac’s disk.") }
        if said.contains("supported-countries") { return .failed("Its last lines say why. Claude Code may not be offered where you are.") }
        return .failed(said.isEmpty ? "It ended without saying why." : "Its last line says why.")
    }
    /// Off the main thread; a moment at most.
    static func isOnline() -> Bool {
        let m = NWPathMonitor(), sem = DispatchSemaphore(value: 0), ok = Locked(true)
        m.pathUpdateHandler = { ok.set($0.status == .satisfied); sem.signal() }
        m.start(queue: .global(qos: .userInitiated))
        _ = sem.wait(timeout: .now() + 1)
        m.cancel()
        return ok.get()
    }
}

/// Tells once when this Mac reaches the network again: "Try again" then runs by itself, after an installer that was
/// started and found no internet.
@MainActor final class BackOnline {
    private var monitor: NWPathMonitor?
    func wait(_ then: @escaping @MainActor () -> Void) {
        stop()
        let m = NWPathMonitor(), was = Locked(false)
        m.pathUpdateHandler = { p in
            // only a change counts: the first answer is how things stood
            if p.status != .satisfied { was.set(true) } else if was.get() { was.set(false); DispatchQueue.main.async { MainActor.assumeIsolated { then() } } }
        }
        m.start(queue: .main)
        monitor = m
    }
    func stop() { monitor?.cancel(); monitor = nil }
}
