import AppKit

#if DEBUG
/// The first run's rules, and its whole path by keyboard with stand-ins that answer when the check lets them.
@MainActor enum OnboardingChecks {
    private static var failed = 0, n = 0
    static func check(_ what: String, _ ok: Bool, _ got: Any = "") { n += 1; if !ok { failed += 1; print("FAIL \(what): \(got)") } }
    static func finish(_ name: String) -> Never { print(failed == 0 ? "\(name): all \(n) checks passed" : "\(name): \(failed) of \(n) failed"); exit(failed == 0 ? 0 : 1) }

    static func key(_ w: NSWindow, _ code: UInt16, _ c: String = "", _ mods: NSEvent.ModifierFlags = [], again: Bool = false, settle: Double = 0.05) {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: again, keyCode: code) else { return }
        // as AppKit does: ⌘ keys are asked of the views first
        if mods.contains(.command) { _ = w.contentView?.performKeyEquivalent(with: e) } else if OnboardingView.current?.takes(e) != true { KeyboardNav.observe(e); w.sendEvent(e) }
        OnboardingPreview.wait(settle)
    }

    static func run() -> Never {
        rules()
        MMotion.movesOffscreen = true
        path()
        print(String(format: "longest step of a movement: %.1f ms", OnbClock.longest * 1000))
        leaving()
        access()
        short()
        sizes()
        finish("onboarding")
    }

    /// "Not now" on the card for Full Disk Access, with a session waiting behind it.
    private static func access() {
        for on in [true, false] {
            var went: Bool?
            Permissions.leftWithoutTheGrant(goesOn: on) { went = $0 }
            OnboardingPreview.wait(0.1)
            check(on ? "Not now in Luar: the session starts all the same" : "Not now in today’s look: the session is dropped", went == on, went as Any)
        }
    }

    // MARK: Rules

    private static func rules() {
        typealias S = OnbSample
        func steps(_ f: OnbFacts) -> [OnbStep] { OnbRun(f).steps }
        check("nothing here: seven steps", steps(S.facts(claude: false, logins: 0, projects: 0)) == OnbStep.allCases)
        check("everything here: five", steps(S.facts()) == [.welcome, .name, .projects, .careful, .first])
        check("two logins are a question", steps(S.facts(logins: 2)).contains(.account))
        check("choosing what comes along is always theirs", steps(S.facts(projects: 1)).contains(.projects) && steps(S.facts(projects: 10)).contains(.projects))
        var g = S.facts()
        check("what was used in the last month is ticked", OnbRun(S.facts(projects: 10)).picked.map(\.name) == ["Harbor", "Nightbus", "Fieldnotes", "Ledger", "Kiln", "Postbox"], OnbRun(S.facts(projects: 10)).picked.map(\.name))
        g.projects.insert(S.recipes, at: 0)
        var skipped = OnbRun(g); skipped.skipAll()
        check("skipping takes none that macOS guards, and keeps asking", skipped.pick.tick(S.recipes.path) == .off && skipped.asks && skipped.here == .first)

        var r = OnbRun(S.facts(projects: 10), at: .careful); r.asks = false; r.pick.all(false); r.pick.set(S.folders[7].path, true)
        let back = OnbRun(S.facts(projects: 10), kept: r.kept) { p in S.folders.first { $0.path == p } }
        check("quitting halfway: the same step, the same choices", back.here == .careful && !back.asks && back.picked.map(\.path) == [S.folders[7].path], back.kept)
        var chose = OnbRun(S.facts(projects: 0), at: .projects); chose.pick.add(S.recipes)
        check("a folder that was chosen is there again", OnbRun(S.facts(projects: 0), kept: chose.kept) { _ in S.recipes }.picked == [S.recipes])

        check("no size, no number", OnbRun.megabytes(.init(got: 86_000_000, of: nil)) == "86 MB" && OnbRun.megabytes(.init(got: 107_000_000, of: 214_000_000)) == "107 of 214 MB")
        var i = OnbRun(S.facts(claude: false), at: .claude); i.claude = .running
        check("nothing known: the flame stands still and nothing is said", i.flame == 0.3 && i.say.lead == "The installer says nothing while it downloads.", i.say.lead)
        check("the installer's file says version and platform", InstallerWatch.parts("claude-2.1.358-darwin-arm64").map { $0.version == "2.1.358" && $0.platform == "darwin-arm64" && !$0.packed } == true && InstallerWatch.parts("claude-2.1.358-darwin-x64.zst")?.packed == true && InstallerWatch.parts("claude-latest") == nil)
        check("and its size is in the list", InstallerWatch.size(in: Data(#"{"platforms":{"darwin-arm64":{"size":339743312}}}"#.utf8), platform: "darwin-arm64") == 339_743_312)
        func end(_ c: Int32?, _ l: String, _ on: Bool = true) -> OnbRun.Claude { InstallerEnd.read(code: c, lines: ["$ curl", l], online: on) }
        check("no internet is not a failure", end(6, "curl: (6) Could not resolve host: claude.ai") == .offline && end(1, "Download failed", false) == .offline)
        if case .failed(let w) = end(1, "EACCES: permission denied") { check("a folder it may not write to", w.contains("may not write")) } else { check("a failure", false) }
        if case .failed(let w) = end(0, "") { check("done but nothing there", w.contains("isn’t where")) } else { check("done but nothing there", false) }

        let home = "/Users/x"
        check("which places macOS guards", ["Desktop/a": "Desktop", "Documents/a/b": "Documents", "Downloads": "Downloads"].allSatisfy { FolderPlace.of(home + "/" + $0.key, home: home) == $0.value } && FolderPlace.of(home + "/Code/a", home: home) == nil
              && FolderPlace.of(home + "/Library/Mobile Documents/com~apple~CloudDocs/a", home: home) == "iCloud Drive" && FolderPlace.of("/Volumes/Backup/a", home: home) == "Backup")
        check("a folder's name from any words", OnbColumn.folderName("My first Site!") == "my-first-site-" && OnbColumn.folderName("--a") == "a")

        // What sessions are started with. The stored choices are put back.
        let d = UserDefaults.standard, keys = [LuarSettings.Key.skipPermissions.rawValue, LuarSettings.Key.asksFirst.rawValue, "luar.newcomer"], was = keys.map { d.object(forKey: $0) }
        defer { for (k, v) in zip(keys, was) { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } } }
        func flags(newcomer: Bool, skip: Bool?, asks: Bool?) -> [String] {
            d.set(newcomer, forKey: "luar.newcomer")
            for (k, v) in [(keys[0], skip), (keys[1], asks)] { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } }
            return LuarSettings.permissionFlags
        }
        let ask = ["--permission-mode", "default"], free = ["--dangerously-skip-permissions"]
        check("nothing written down: Claude asks, whoever it is", [true, false].allSatisfy { flags(newcomer: $0, skip: nil, asks: nil) == ask && flags(newcomer: $0, skip: false, asks: nil) == ask })
        check("skipping only when it is written down", [true, false].allSatisfy { flags(newcomer: $0, skip: true, asks: nil) == free })
        _ = flags(newcomer: false, skip: nil, asks: nil)
        for junk in ["yes", "1", ["a": 1], Data([1])] as [Any] { d.set(junk, forKey: keys[0]); d.set(junk, forKey: keys[1]); check("a damaged setting: Claude asks", LuarSettings.permissionFlags == ask, "\(junk)") }
        check("Ask me first, Don't ask", flags(newcomer: true, skip: false, asks: true) == ask && flags(newcomer: true, skip: true, asks: false) == free)
        _ = flags(newcomer: true, skip: false, asks: true)
        check("and it is in the command", PtyHost.claudeCommand(resume: "abc").hasSuffix("--permission-mode default --resume abc"), PtyHost.claudeCommand(resume: "abc"))

        naming()
        finding()
    }

    /// What macOS calls somebody, and what is kept of it.
    private static func naming() {
        let first: [(String, String?)] = [("Mira Vale", "Mira"), ("Vale, Mira", "Mira"), ("Dr. Mira Vale", "Mira"), ("MIRA VALE", "Mira"), ("mira vale", "Mira"), ("Jean-Luc Moreau", "Jean-Luc"), ("李小龙", "李小龙"), ("निहारिका वाले", "निहारिका"),
                                          ("admin", nil), ("User", nil), ("mvale", nil), ("mira01", nil), ("Mira’s MacBook Pro", nil), ("Mac User", nil), ("", nil), ("  ", nil)]
        for (full, want) in first { check("macOS says “\(full)”", You.first(of: full) == want, You.first(of: full) ?? "nothing") }
        check("tidied", You.tidy("  Mira \n Vale ") == "Mira Vale" && You.tidy("\u{202E}Mira") == "Mira" && You.tidy(" .. ") == nil && You.tidy("👩‍🚀") == "👩‍🚀" && You.tidy(String(repeating: "ab ", count: 40))!.count <= You.longest)
        check("letters under a tower of marks", You.tidy("a" + String(repeating: "\u{0301}", count: 30))!.unicodeScalars.count == 5)
        check("in a sentence", You.greeted("Good evening", "Mira").all == "Good evening, Mira" && You.greeted("Still up?", "Mira").all == "Still up, Mira?" && You.greeted("All quiet.", "Sam Jr.").all == "All quiet, Sam Jr." && You.greeted("Still up?", nil).all == "Still up?")
        check("a name written the other way keeps the mark at the end", You.greeted("Still up?", "نور").rest == ", \u{2068}نور\u{2069}?")
        // stored, and put back as it was
        let d = UserDefaults.standard, was = [You.key, You.answeredKey].map { d.object(forKey: $0) }
        defer { for (k, v) in zip([You.key, You.answeredKey], was) { if let v { d.set(v, forKey: k) } else { d.removeObject(forKey: k) } } }
        d.removeObject(forKey: You.key); d.removeObject(forKey: You.answeredKey)
        var said = 0
        let o = NotificationCenter.default.addObserver(forName: You.didChange, object: nil, queue: nil) { _ in said += 1 }
        defer { NotificationCenter.default.removeObserver(o) }
        check("nobody said", You.name == nil && !You.hasAnswered)
        You.answer(" Mira "); You.name = "Mira"
        check("said once", You.name == "Mira" && You.hasAnswered && said == 1, said)
        You.answer("")
        check("and taken back: not asked again", You.name == nil && You.hasAnswered && said == 2 && d.object(forKey: You.key) == nil, said)
        d.set(["a": 1], forKey: You.key)
        check("a damaged setting is no name", You.name == nil)
        You.answer("Zebulina")
        check("it is in no report", !ReportProblem.question.message.contains("Zebulina") && !(ReportProblem.form(app: ReportProblem.facts.app, system: ReportProblem.facts.system)?.absoluteString.contains("Zebulina") ?? false))
        check("and not in what a session is started with", !PtyHost.claudeCommand(resume: nil).contains("Zebulina"))
    }

    /// Finding Claude Code, in a made-up home folder.
    private static func finding() {
        let fm = FileManager.default, home = NSTemporaryDirectory() + "onb-find-\(getpid())"
        defer { try? fm.removeItem(atPath: home) }
        func put(_ path: String, _ says: String) {
            try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: path, contents: Data("#!/bin/sh\n\(says)\n".utf8), attributes: [.posixPermissions: 0o755])
        }
        let mine = ClaudeCode.places(home: home).filter { $0.hasPrefix(home) }
        check("nothing there", ClaudeCode.find(home: home, known: nil, places: mine, asksShell: false) == nil)
        for v in ["v9.11.0", "v22.3.1", "v22.13.1"] { put("\(home)/.nvm/versions/node/\(v)/bin/claude", "echo '\(v.dropFirst()) (Claude Code)'") }
        let nvm = ClaudeCode.find(home: home, known: nil, places: ClaudeCode.places(home: home).filter { $0.hasPrefix(home) }, asksShell: false)
        check("a version manager's, the newest", nvm?.version == "22.13.1", nvm ?? "none")
        put("\(home)/.claude/local/claude", "echo '1.0.3 (Claude Code)'")
        put("\(home)/.local/bin/claude", "echo '2.1.358 (Claude Code)'")
        let c = ClaudeCode.find(home: home, known: nil, places: ClaudeCode.places(home: home).filter { $0.hasPrefix(home) }, asksShell: false)
        check("their installer's comes first", c == ClaudeCode(path: "\(home)/.local/bin/claude", version: "2.1.358"), c ?? "none")
        put("\(home)/other/claude", "echo 'a different claude thing 1.2.3'; exit 3")
        check("something else of that name is none", ClaudeCode.at("\(home)/other/claude", home: home) == nil && ClaudeCode.at("\(home)/other", home: home) == nil)

        // Somebody whose login shell is bash, with a Claude Code only their bash knows, and a program for it (npm's needs its node)
        // that lies beside it: it is found, and a session, which runs in zsh, can start it.
        let theirs = home + "/bash", at = theirs + "/odd/bin"
        put(at + "/node-of-theirs", "echo '2.1.200 (Claude Code)'")
        put(at + "/claude", "")
        try? "#!/usr/bin/env node-of-theirs\n".write(toFile: at + "/claude", atomically: false, encoding: .utf8)
        try? "export PATH=\"\(at):$PATH\"\n".write(toFile: theirs + "/.bash_profile", atomically: true, encoding: .utf8)
        let was = ClaudeCode.kept, shellWas = getenv("LUAR_LOGIN_SHELL").map { String(cString: $0) }
        defer { ClaudeCode.kept = was; if let shellWas { setenv("LUAR_LOGIN_SHELL", shellWas, 1) } else { unsetenv("LUAR_LOGIN_SHELL") } }
        setenv("LUAR_LOGIN_SHELL", "/bin/bash", 1)
        let found = ClaudeCode.find(home: theirs, known: nil, places: [], asksShell: true)
        check("what only their bash knows is found", found == ClaudeCode(path: at + "/claude", version: "2.1.200"), found ?? "none")
        func session(_ word: String) -> String { ClaudeCode.run(PtyHost.shell, ["-ilc", word + " --version"], env: ClaudeCode.environment(home: theirs, tool: nil), timeout: 10).out.trimmingCharacters(in: .whitespacesAndNewlines) }
        ClaudeCode.kept = at + "/claude"
        check("and starts in a session", session(ClaudeCode.word) == "2.1.200 (Claude Code)", session(ClaudeCode.word))
        check("and on another account", session("CLAUDE_CONFIG_DIR=/x " + ClaudeCode.word) == "2.1.200 (Claude Code)", session("CLAUDE_CONFIG_DIR=/x " + ClaudeCode.word))
        ClaudeCode.kept = "/bin/echo"
        check("a program that needs nothing beside it starts as before", ClaudeCode.word == "\"$(whence -p claude || print -r -- /bin/echo)\"", ClaudeCode.word)
    }

    // MARK: By keyboard, from the first page to the first message

    private static func setting(_ w: OnbSample, _ r: OnbRun, _ z: NSSize = NSSize(width: 1440, height: 900)) -> (OnbStageSet, () -> OnboardingView?) {
        StartBox.forget()
        let s = OnbStageSet(z, dark: false)
        s.window.orderBack(nil)
        func open(_ r: OnbRun, _ home: Bool) {
            let v = OnboardingView(r, world: w)
            v.frameBelow = s.frame
            v.goHome = { h in h.onBack = { open($0, true) }; return s.arrive(h) }
            v.open(in: s.window, fromHome: home)
        }
        open(r, false)
        OnboardingPreview.wait(0.1)
        return (s, { OnboardingView.current })
    }

    private static func path() {
        let world = OnbSample(), (set, view) = setting(world, OnbRun(world.facts)), w = set.window
        world.holds = true
        func v() -> OnboardingView { view()! }
        func title() -> String { view()?.column?.say.title ?? "none" }
        func Return() { key(w, 36, "\r") }; func Esc() { key(w, 53, "\u{1B}") }; func Down() { key(w, 125) }; func Up() { key(w, 126) }; func Space() { key(w, 49, " ") }
        func Tab(_ back: Bool = false) { key(w, 48, "\t", back ? .shift : []) }
        func on(_ x: NSView?) -> Bool { x != nil && w.firstResponder === x }
        func walked() { OnboardingPreview.wait(0.8) }
        func named() {
            for s in v().column?.stops ?? [] {
                let l = s.accessibilityLabel() ?? (s as? OnbTerminal).flatMap { $0.accessibilityLabel() }
                check("\(title()): everything Tab reaches has a name", l?.isEmpty == false, type(of: s))
            }
            check("\(title()): it was read out", v().spoken.hasPrefix(title()), v().spoken)
        }

        check("the first page", title() == "All your Claude Code sessions, side by side" && on(v().column?.go))
        named()
        OnboardingPreview.wait(1.4)
        check("its lantern lights by itself", v().run.lit == [.welcome] && v().sceneForChecks.string.lamps[0].state == .working)
        check("nothing moves then", !v().clockForChecks.isRunning)
        Esc()
        check("Escape has nothing to take back", v().run.at == 0)
        Return(); key(w, 36, "\r", again: true); walked()
        check("Return goes on, once", v().run.here == .name && title() == "What should I call you?", v().run.here)

        // what to call them
        func sign() -> OnbSign? { v().sceneForChecks.signForChecks }
        func write(_ s: String) { if let e = w.firstResponder as? NSTextView { e.insertText(s, replacementRange: NSRange(location: 0, length: e.string.utf16.count)) } else { check("the name's field has the keyboard", false, w.firstResponder ?? "") }; OnboardingPreview.wait(0.05) }
        named()
        check("nothing known: an empty field, an empty sign, an unlit lantern", v().run.name == "" && v().column?.hasField == true && sign()?.name == "" && v().run.standing == .idle)
        write("Mira")
        check("what is written stands on the sign", sign()?.name == "Mira" && v().run.name == "Mira")
        write(String(repeating: "a", count: 60))
        check("no longer than is kept", v().run.name.count == You.longest, v().run.name.count)
        write("  Mira ")
        Return()
        check("Return greets them, and the lantern lights", title() == "Good to meet you, Mira" && v().run.lit.contains(.name) && v().run.standing == .working && v().spoken == "Good to meet you, Mira.", "\(title()) / \(v().spoken)")
        check("it is kept as it will be said", world.called == .some("Mira"), world.called as Any)
        OnboardingPreview.wait(2.6)
        check("then it goes on by itself", v().run.here == .claude, v().run.here)
        Esc(); walked()
        check("back: the name is still there, and the lantern lit", v().run.here == .name && title() == "What should I call you?" && v().run.name == "Mira" && v().run.standing == .working)
        Return(); Return(); walked()
        check("two Returns don't wait, and go one step", v().run.here == .claude, v().run.here)
        Esc(); walked()
        write(""); Return(); walked()
        check("without a name it just goes on, and that is an answer", v().run.here == .claude && world.called == .some(nil), world.called as Any)
        Esc(); walked(); write("Mira"); Tab(); Tab()
        check("Tab: Continue, then Rather not", (w.firstResponder as? MButton)?.title == "Rather not", w.firstResponder ?? "")
        Return(); walked()
        check("Rather not: no name", v().run.here == .claude && v().run.name == "" && world.called == .some(nil))
        check("the next page", title() == "Claude Code isn’t here yet", title())
        check("the command is shown, and nothing has run", world.asked.isEmpty && v().column?.say.paper == .command(ClaudeCode.installer))
        named()
        key(w, 33, "[", .command); walked(); key(w, 33, "[", .command); walked()
        check("⌘[ goes back", v().run.here == .welcome)
        Return(); walked(); write("Mira"); Return(); Return(); walked()

        // the installer
        Return()
        check("Install runs it", world.asked == ["install"] && v().run.claude == .running && v().column?.say.lead == "The installer says nothing while it downloads. 60 of 214 MB so far.", v().column?.say.lead ?? "")
        check("the keyboard rests on the terminal", v().column?.terminal?.hasKeyboard == true, "\(w.firstResponder as Any) \(v().column?.terminal as Any) \(v().column?.terminal?.focus() as Any)")
        named()
        Return()
        check("Return can't stop it by accident", v().run.claude == .running && world.asked == ["install"])
        Esc()
        check("Escape stops it", v().run.claude == .ready && world.asked == ["install", "stop installing"], world.asked)
        world.asked = []
        world.installs = [.failed("Its last line says why."), .offline, .done]
        Return(); world.answer(); OnboardingPreview.wait(0.1)
        check("it failed: the lantern is torn, and another try is one key away", title() == "The installer stopped" && v().run.standing == .stopped && on(v().column?.go), title())
        check("its words are still there", v().column?.terminal?.lines.contains("Setting up Claude Code...") == true, v().column?.terminal?.lines ?? [])
        Return(); world.answer(); OnboardingPreview.wait(0.1)
        check("no internet", title() == "No internet")
        Return(); world.answer(); OnboardingPreview.wait(0.1)
        check("installed, with its version", title() == "Claude Code is here" && v().column?.say.lead.hasPrefix("Version 2.1.358.") == true && v().run.lit.contains(.claude))
        Return(); walked()

        // logging in
        check("the login", title() == "Log in to Claude" && v().run.here == .account)
        named()
        Down()
        check("the arrow goes to the list", (w.firstResponder as? OnbRow)?.ask == .pick("plan") && !v().run.console, w.firstResponder ?? "")
        Down()
        check("and chooses", v().run.console && v().column?.row(.pick("api"))?.isSelected == true && on(v().column?.row(.pick("api"))))
        Up()
        world.asked = []
        Return()
        check("Return logs in from the list too", world.asked == ["log in"] && title() == "Over to your browser" && v().run.standing == .needs, world.asked)
        named()
        Tab(); Tab(); Tab()
        check("Tab goes round and comes to the terminal, for a code", v().column?.terminal?.hasKeyboard == true, w.firstResponder ?? "")
        Tab()
        check("and out of it again", v().column?.terminal?.hasKeyboard == false && on(v().column?.go), w.firstResponder ?? "")
        Esc()
        check("Escape cancels", v().run.account == .none)
        world.loginsWork = false
        Return(); world.answer(); OnboardingPreview.wait(0.1)
        check("nobody came back", title() == "The login wasn’t finished" && v().run.facts.logins.isEmpty)
        world.loginsWork = true
        Return(); world.answer(); OnboardingPreview.wait(0.4)
        check("logged in, with a crest", title() == "You’re logged in" && v().run.lit.contains(.account) && v().run.facts.usual == "personal")
        named()
        Down()
        check("one login is nothing to choose", (w.firstResponder as? OnbRow)?.ask == .another)
        Space(); world.answer(); OnboardingPreview.wait(0.1)
        check("another one, with Space", title() == "Two logins on this Mac" && v().run.facts.logins.count == 2 && !v().run.facts.picked, title())
        Down(); Down()
        check("new sessions start on the one that is picked", v().run.facts.usual == "work" && v().run.facts.picked, v().run.facts.usual ?? "")
        Return(); walked()

        // projects
        check("no project yet", v().run.here == .projects && title() == "Your first project" && on(v().column?.go))
        named()
        Down(); Down(); Space()
        check("an empty one asks for a name", v().run.projects == .naming && v().column?.hasField == true)
        named()
        if let e = w.firstResponder as? NSTextView { e.insertText("Taken", replacementRange: NSRange(location: 0, length: e.string.utf16.count)) } else { check("the field has the keyboard", false, w.firstResponder ?? "") }
        check("written as a folder's name", v().run.newName == "taken", v().run.newName)
        Return()
        check("a name that is taken", v().run.newProblem?.contains("already") == true && v().column?.hasField == true, v().run.newProblem ?? "")
        Esc()
        check("Escape leaves the name", v().run.projects == .list && v().run.here == .projects)
        world.asked = []
        Return(); world.answer(); OnboardingPreview.wait(0.1)
        check("Return opens the folder panel", world.asked == ["choose folder"] && v().run.picked == [OnbSample.recipes])
        check("the page says that macOS will ask", v().column?.say.fine.first?.map(\.words).joined().contains("macOS will ask about Documents") == true && !world.asked.contains("macOS: Recipes"))
        named()
        world.folderAllowed = false
        Return(); world.answer(); OnboardingPreview.wait(0.1)
        check("macOS said no", title() == "macOS said no to Documents" && world.asked.last == "macOS: Recipes", title())
        Return()
        check("System Settings is offered", world.asked.last == "folder settings")
        world.folderAllowed = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        world.answer(); OnboardingPreview.wait(0.1)
        check("coming back, it is looked at again", v().run.projects == .list && v().run.asking == nil)
        Down(); Space()
        check("Space unticks", v().run.picked.isEmpty)
        Space()
        check("and ticks", v().run.picked.count == 1)
        Return(); walked()

        // careful
        check("asking is what is chosen", v().run.here == .careful && v().run.asks && v().run.standing == .needs)
        named()
        Down(); Down()
        check("not asking", !v().run.asks && v().run.standing == .working)
        Up()
        check("asking again", v().run.asks)
        world.asked = []; world.noticesAllowed = false
        Return(); world.answer(); OnboardingPreview.wait(0.1)
        check("macOS is asked about notices on Continue only, and a no is said", world.asked == ["macOS: notices"] && v().run.refusedNotices && !v().run.tells && v().run.here == .careful, world.asked)
        Return()
        OnboardingPreview.wait(1)

        // Home
        check("the app has arrived", OnboardingView.current == nil && OnbHome.current != nil && OnbHome.current?.string.isHidden == false)
        check("with what was chosen", world.settled?.asks == true && world.settled?.picked.map(\.path) == [OnbSample.recipes.path] && world.settled?.facts.usual == "work")
        guard let home = set.home else { check("there is a Home", false); return }
        check("the box has the keyboard and the first message", on(home.box.box.text) && home.box.box.words == "Look around and tell me what this project does", w.firstResponder ?? "")
        check("the sidebar is back where it belongs", set.bar.alphaValue == 1 && set.bar.layer?.affineTransform() == .identity)
        Esc(); OnboardingPreview.wait(1)
        check("Escape goes back to the street", OnboardingView.current != nil && v().run.here == .careful && title() == "Should Claude ask first?", title())
        Return(); OnboardingPreview.wait(1)
        check("and on again", OnboardingView.current == nil && OnbHome.current != nil)
        guard let there = set.home else { return }
        check("the box still has the message", there.box.box.words == "Look around and tell me what this project does", there.box.box.words)
        Return(); OnboardingPreview.wait(0.3)
        check("Return sends it, in the chosen project on the chosen account", set.pages.started.count == 1 && set.pages.started[0].project == OnbSample.recipes.path && set.pages.started[0].words.hasPrefix("Look around") && set.pages.started[0].account.dir.lastPathComponent == "work", set.pages.started.map(\.words))
        OnboardingPreview.wait(1.5)
        check("then Home is Home", OnbHome.current == nil && there.box.held == nil)
        w.orderOut(nil)
    }

    // MARK: Skipping, and what is missing then

    private static func leaving() {
        let world = OnbSample(), (set, view) = setting(world, OnbRun(world.facts)), w = set.window
        key(w, 48, "\t")
        check("Tab goes to the way round", (w.firstResponder as? MButton)?.title == "Skip the set-up")
        key(w, 36, "\r"); OnboardingPreview.wait(1)
        check("Return on another button presses that one", OnboardingView.current == nil && world.asked.isEmpty && world.settled?.asks == true, world.asked)
        guard let home = set.home else { return }
        check("nothing can be sent yet", home.box.box.send.isEnabled == false && home.box.box.refuses == "Claude Code isn’t installed yet.", home.box.box.refuses ?? "nil")
        key(w, 36, "\r")
        check("not by Return either", set.pages.started.isEmpty)
        OnbHome.current?.fix(project: false); OnboardingPreview.wait(1)
        check("its link goes to the step", view()?.run.here == .claude && view()?.column?.say.title == "Claude Code isn’t here yet", view()?.run.here ?? .first)
        view()?.close(); OnbHome.current?.end(); w.orderOut(nil)

        // a login without Claude Code sends the person to it
        let (s2, v2) = setting(world, { var r = OnbRun(world.facts, at: .account); r.lit = [.welcome]; return r }())
        key(s2.window, 36, "\r"); OnboardingPreview.wait(1)
        check("no Claude Code, no login: install it first", v2()?.run.here == .claude && world.asked.isEmpty, world.asked)
        v2()?.close(); s2.window.orderOut(nil)

        // reduced movement, changed halfway
        Calm.pretend = .reduced
        let (s3, v3) = setting(world, OnbRun(OnbSample.facts()))
        key(s3.window, 36, "\r"); OnboardingPreview.wait(0.2)
        check("reduced movement: a step is simply there", v3()?.run.here == .name && v3()?.clockForChecks.isRunning == false)
        v3()?.close(); s3.window.orderOut(nil)
        Calm.pretend = nil

        // turned round halfway
        let (s4, v4) = setting(world, OnbRun(OnbSample.facts()))
        key(s4.window, 36, "\r", settle: 0.15); key(s4.window, 53, "\u{1B}", settle: 0.15); key(s4.window, 36, "\r", settle: 0.1); key(s4.window, 53, "\u{1B}"); OnboardingPreview.wait(1)
        check("turned round halfway, everything ends in its place", v4()?.run.here == .welcome && v4()?.subviews.compactMap { $0 as? OnbColumn }.count == 1
              && v4().map { v in v.sceneForChecks.string.at == v.run.steps.indices.map { v.sceneForChecks.plan.hang($0, at: 0, steps: v.run.steps, projects: v.run.pick.shown.count) } } == true)
        v4()?.close(); s4.window.orderOut(nil)
    }

    private static func short() {
        let world = OnbSample(), (set, view) = setting(world, OnbRun(OnbFacts(), again: true)), w = set.window
        var closed = false
        view()?.onClose = { closed = true }
        check("First steps: the first page and a first message", view()?.run.steps == [.welcome, .first] && view()?.column?.say.go == "Start a session" && view()?.column?.say.skip == "Close")
        key(w, 53, "\u{1B}")
        check("Escape leaves the person where they were", closed && OnboardingView.current == nil && world.settled == nil)
        w.orderOut(nil)
        let (s2, _) = setting(world, OnbRun(OnbFacts(), again: true))
        s2.pages.run = OnbSample.run("everything")
        key(s2.window, 36, "\r"); OnboardingPreview.wait(1)
        check("Start a session: Home with a first message", OnbHome.current != nil && s2.home?.box.box.words.isEmpty == false && OnbHome.current?.foot.isEmpty == true)
        OnbHome.current?.end(); s2.window.orderOut(nil)
    }

    // MARK: Every state at every size

    private static func sizes() {
        for z in [NSSize(width: 1000, height: 700), NSSize(width: 1440, height: 900), NSSize(width: 1800, height: 1100), NSSize(width: 900, height: 600)] {
            var foot: CGFloat?
            for s in OnbSample.states where !s.hasPrefix("first") {
                let (set, view) = setting(OnbSample(), OnbSample.run(s), z)
                set.window.contentView?.layoutSubtreeIfNeeded()
                guard let c = view()?.column else { check("\(s) opens", false); continue }
                let at = "\(s) at \(Int(z.width)) by \(Int(z.height))", p = OnbPlan(z)
                check("\(at): the buttons stand where they always do", foot == nil || foot == c.frame.maxY, c.frame)
                foot = c.frame.maxY
                check("\(at): it stays under the string and in the window", c.frame.minY >= p.sag(c.frame.midX) + 20 && c.frame.maxX <= p.from, c.frame)
                let inside = c.subviews.filter { !$0.isHidden }
                check("\(at): nothing overlaps", inside.enumerated().allSatisfy { i, a in inside[(i + 1)...].allSatisfy { b in let x = a.frame.intersection(b.frame); return x.isNull || x.width < 1 || x.height < 1 } }, inside.map(\.frame))
                view()?.close(); set.window.orderOut(nil)
            }
        }
    }
}
#endif
