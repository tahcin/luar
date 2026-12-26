import AppKit

#if DEBUG
/// The set-up in the app's own window, with the real deeds in a made-up home folder: a stand-in for the installer that
/// really downloads into the folder where Anthropic's does, a stand-in for Claude Code that really logs in and out and asks
/// whether the folder is trusted. Nothing of the person's is touched, and nothing real is installed or logged in.
@MainActor enum OnboardingLive {
    private static let installer = #"""
    mkdir -p "$HOME/.claude/downloads" "$HOME/.local/bin"
    f="$HOME/.claude/downloads/claude-9.9.9-darwin-arm64"
    if [ -e "$HOME/fails" ]; then rm "$HOME/fails"; echo "EACCES: permission denied"; exit 1; fi
    : > "$f"; for i in 1 2 3 4 5 6; do head -c 3000000 /dev/zero >> "$f"; sleep 0.2; done
    echo "Setting up Claude Code..."
    cat > "$HOME/.local/bin/claude" <<'C'
    #!/bin/sh
    dir="${CLAUDE_CONFIG_DIR:-$HOME}"
    case "$1 $2" in
      "--version "*) echo "9.9.9 (Claude Code)";;
      "auth login") echo "Opening browser to sign in…"; echo "$CLAUDE_CONFIG_DIR|$3" >> "$HOME/logins"; sleep 0.8
        [ -e "$HOME/nobody" ] && { rm "$HOME/nobody"; exit 1; }
        if [ -n "$CLAUDE_CONFIG_DIR" ]; then m=work@example.com; k=claude_team; else m=me@example.com; k=claude_max; fi
        printf '{"oauthAccount":{"emailAddress":"%s","organizationType":"%s","organizationName":"Harbour Works"}}' "$m" "$k" > "$dir/.claude.json"; echo "Login successful";;
    esac
    C
    chmod +x "$HOME/.local/bin/claude"; rm -f "$f"
    echo "✔ Claude Code successfully installed!"
    """#
    /// Asks whether the folder is trusted, then draws its input box; writes down every key it gets before that, and what is sent.
    private static let claude = """
    import os, sys, tty, time
    out = os.environ["ONB_SENT"]; tty.setraw(0)
    rule = "\\u2500" * 40
    open(out + ".args", "a").write(os.environ.get("ONB_ARGS", "") + "\\n")
    sys.stdout.write("\\x1b[2J\\x1b[HDo you trust the files in this folder?\\r\\n\\r\\n\\u276f 1. Yes, proceed\\r\\n  2. No, exit\\r\\n"); sys.stdout.flush()
    before = b""
    while not before.endswith(b"\\r"):
        before += os.read(0, 65536)
    open(out + ".before", "wb").write(before)
    text = ""
    def draw():
        lines = (text.replace("\\r", "\\n") or "").split("\\n")
        sys.stdout.write("\\x1b[2J\\x1b[H" + rule + "\\r\\n\\u276f " + "\\r\\n  ".join(lines) + "\\r\\n" + rule + "\\x1b[%d;%dH" % (1 + len(lines), 3 + len(lines[-1]))); sys.stdout.flush()
    draw()
    while True:
        b = os.read(0, 65536).decode("utf-8", "ignore")
        if b == "\\r": open(out, "a").write("SENT " + os.getcwd() + " " + text + "\\n"); text = ""
        elif b.startswith("\\x1b"): continue
        else: text += b
        draw()
    """

    static func run() -> Never {
        typealias C = OnboardingChecks
        guard !AppCopy.isInstalled else { exit(2) }
        func wait(_ s: Double, _ d: () -> Bool = { false }) { OnboardingPreview.wait(s, d) }
        let fm = FileManager.default, home = TurnChanges.normalize(NSTemporaryDirectory() + "onb-live-\(getpid())"), sent = home + "/sent"
        let before = Set(UserDefaults.standard.dictionaryRepresentation().keys)
        for d in ["/.claude", "/Code/harbor", "/Code/notes"] { try? fm.createDirectory(atPath: home + d, withIntermediateDirectories: true) }
        try? installer.write(toFile: home + "/install.sh", atomically: true, encoding: .utf8)
        try? claude.write(toFile: home + "/claude.py", atomically: true, encoding: .utf8)
        fm.createFile(atPath: home + "/fails", contents: nil)
        for k in ["akari.newcomer"] { UserDefaults.standard.set(true, forKey: k) }
        MMotion.movesOffscreen = true
        MOverlayPaint.forceDraw = false
        let wc = MainWindowController.shared
        func leave() -> Never {
            for t in wc.tabs.tabs + wc.tabs.parked where t.core.isRunning { t.core.terminate() }
            OnboardingView.current?.close()
            wait(0.6)
            try? fm.removeItem(atPath: home)
            for k in Set(UserDefaults.standard.dictionaryRepresentation().keys).subtracting(before) where !k.hasPrefix("NS") && !k.hasPrefix("Apple") { UserDefaults.standard.removeObject(forKey: k) }
            C.finish("onboarding live")
        }
        guard let w = wc.window as? MochiWindow, let akari = wc.akari else { print("no window"); exit(1) }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -4000, y: -4000, width: 1440, height: 900), display: false)
        wc.isOpen = true
        w.orderBack(nil)
        akari.shown(true)
        Pages.install()
        Hints.start()
        wc.sync()
        wait(0.4)

        let world = LiveOnbWorld(madeUp: .init(home: home, installer: "/bin/bash '\(home)/install.sh'", folders: [home + "/Code/harbor"]))
        Welcome.setUp(world)
        wait(6) { OnboardingView.current != nil }
        func v() -> OnboardingView? { OnboardingView.current }
        func Return(_ s: Double = 0.8) { C.key(w, 36, "\r"); wait(s) }
        C.check("someone new: seven steps, over the window", v()?.run.steps == OnbStep.allCases && wc.hasOverlay, v()?.run.steps ?? [])
        wc.showLauncher()
        C.check("⌘K doesn't open over it", wc.launcher == nil)
        Return()
        (w.firstResponder as? NSTextView)?.insertText("Mira", replacementRange: NSRange(location: 0, length: (w.firstResponder as? NSTextView)?.string.utf16.count ?? 0))
        Return(0.2)
        C.check("they are greeted, and it is kept", v()?.column?.say.title == "Good to meet you, Mira" && You.name == "Mira", v()?.column?.say.title ?? "none")
        Return()
        C.check("nothing ran by itself", !fm.fileExists(atPath: home + "/.local"))
        Return(0.1)
        wait(10) { v()?.run.claude != .running }
        C.check("the installer failed, and its own words say why", { if case .failed(let s)? = v()?.run.claude { return s.contains("may not write") }; return false }() && v()?.column?.terminal?.lines.last?.contains("EACCES") == true, v()?.column?.terminal?.lines ?? [])
        Return(0.1)
        var seen: [Int64] = [], said: [String] = []
        wait(14) { if let r = v()?.run.reading, seen.last != r.got { seen.append(r.got); said.append(v()?.column?.say.lead ?? "") }; return v()?.run.claude != .running }
        C.check("what it has downloaded is read off its file", seen.count > 1 && seen == seen.sorted() && said.last?.contains(" MB so far.") == true && said.last?.contains(" of ") == false, said)
        C.check("found by its path, with its version", v()?.run.facts.claude == ClaudeCode(path: home + "/.local/bin/claude", version: "9.9.9"), v()?.run.facts.claude ?? "none")
        if let i = CommandLine.arguments.firstIndex(of: "--to") { _ = MainWindowController.capture(w, to: CommandLine.arguments[i + 1]) }
        Return()

        fm.createFile(atPath: home + "/nobody", contents: nil)
        Return(0.1); wait(6) { v()?.run.account != .waiting }
        C.check("nobody came back from the browser", v()?.run.account == .stopped, v()?.run.account ?? .none)
        Return(0.1); wait(6) { v()?.run.account != .waiting }
        C.check("logged in, on the first account", v()?.run.facts.logins.map(\.email) == ["me@example.com"] && v()?.run.facts.logins.first?.plan == "Max" && v()?.run.facts.logins.first?.name == "Personal", v()?.run.facts.logins ?? [])
        v()?.pressed(.another); wait(0.4)
        C.check("a second one gets a folder of its own", fm.fileExists(atPath: home + "/.claude-accounts/account-2"))
        C.key(w, 53, "\u{1B}"); wait(0.4)
        C.check("which goes again when the login is cancelled", !fm.fileExists(atPath: home + "/.claude-accounts/account-2") && v()?.run.account == .done)
        v()?.pressed(.another); wait(6) { v()?.run.account != .waiting }
        C.check("two logins, the second with its team's name", v()?.run.facts.logins.map(\.name) == ["Personal", "Harbour Works"], v()?.run.facts.logins ?? [])
        let ran = (try? String(contentsOfFile: home + "/logins", encoding: .utf8)) ?? ""
        C.check("each in its own configuration folder", ran.split(separator: "\n").last == "\(home)/.claude-accounts/account-2|", ran)
        Return()

        C.check("no project is known", v()?.run.here == .projects && v()?.run.pick.all.isEmpty == true)
        Return()
        C.check("one was chosen", v()?.run.picked.map(\.path) == [home + "/Code/harbor"], v()?.run.picked ?? [])
        Return()
        C.check("how careful", v()?.run.here == .careful)
        // The session itself runs a stand-in; the command it would have been started with is looked at.
        let command = { PtyHost.claudeCommand(resume: nil) }
        Return(1.4)
        C.check("Home, with the lanterns over it", OnboardingView.current == nil && OnbHome.current != nil && akari.page is HomePage && !wc.hasOverlay)
        C.check("and it greets them", (akari.page as? HomePage)?.parts.hello.said.contains(", Mira") == true, (akari.page as? HomePage)?.parts.hello.said ?? "")
        C.check("sessions will ask first", command().hasSuffix("--permission-mode default"), command())
        // Brought in, not pinned: pinning is the person's own.
        C.check("the project is in the sidebar", akari.sidebar.data.projects.contains { $0.path == home + "/Code/harbor" },
                "pinned \(PinnedProjects.paths), shown \(akari.sidebar.data.projects.map(\.path)), home \(home)")
        PtyHost.claudeCommandOverride = "ONB_SENT='\(sent)' ONB_ARGS='x' /usr/bin/python3 '\(home)/claude.py'"
        guard let page = akari.page as? HomePage else { leave() }
        page.box.choose(home + "/Code/harbor")
        // the accounts of this Mac are not the made-up ones: whichever stands there, the stand-in runs
        C.check("the message stands there", page.box.box.words.hasPrefix("Look around"), page.box.box.words)
        guard page.box.box.send.isEnabled else { C.check("it can be sent", false, page.box.box.refuses ?? ""); leave() }
        Return(0.2)
        wait(12) { wc.tabs.selected.map { FirstPrompt.isParked($0.id) } ?? false }
        C.check("Claude asks whether to trust the folder, and the message waits", wc.tabs.selected.map { FirstPrompt.isParked($0.id) } == true)
        wait(2)
        C.check("the set-up is over", OnbHome.current == nil && akari.page == nil && UserDefaults.standard.stringArray(forKey: "akari.hints") == [])
        wc.tabs.selected?.core.send("1\r")
        wait(12) { fm.fileExists(atPath: sent) }
        let first = (try? String(contentsOfFile: sent + ".before", encoding: .utf8)) ?? "none", got = (try? String(contentsOfFile: sent, encoding: .utf8)) ?? "none"
        C.check("nothing of it was typed into that question", first == "1\r", first)
        C.check("then it is sent, once, in the project", got == "SENT \(home)/Code/harbor Look around and tell me what this project does\n", got)

        // First steps is the tour now: `tour live`
        let t = { TourView.current }
        Welcome.show(); wait(1.2)
        C.check("First steps, from a session", t()?.stop == .lanterns)
        let was = wc.tabs.selectedID
        C.key(w, 53, "\u{1B}"); wait(0.4)
        C.check("Escape: back in the session", t() == nil && wc.tabs.selectedID == was && was != nil)
        Welcome.show(); wait(1.2); t()?.walk(to: .away); wait(0.9); Return(1.4)
        C.check("or on to Home", akari.page is HomePage && OnbHome.current != nil)
        Welcome.show(); wait(1.4)
        C.check("First steps again, with its lanterns still over Home", t()?.stop == .lanterns)
        t()?.walk(to: .away); wait(0.9); Return(1.4)
        C.check("and on to Home again", t() == nil && akari.page is HomePage && OnbHome.current != nil)
        wc.select(was!); wait(0.6)
        C.check("going to a session ends it", OnbHome.current == nil && akari.page == nil)

        // Somebody who has had the app for long: Home asks once
        You.name = nil; UserDefaults.standard.removeObject(forKey: You.answeredKey); You.madeUp = "Mira Vale"
        Commands.run(.newSession); wait(0.6)
        let hello = { (akari.page as? HomePage)?.parts.hello }
        C.check("Home asks what to call them", hello()?.parts.question != nil, hello()?.said ?? "no Home")
        hello()?.write(); wait(0.2); Return(0.6)
        C.check("and greets them", You.name == "Mira" && hello()?.said.contains(", Mira") == true, hello()?.said ?? "")
        let named = hello()?.said ?? ""
        wc.showSettings(.general, row: "you"); wait(0.8)
        You.answer("Nilo"); wait(0.4)
        C.check("another name in Settings: Home waits behind it", hello()?.said == named && MSheet.current != nil, hello()?.said ?? "")
        wc.dismissSheet(); wait(1)
        C.check("and says it once it can be seen", hello()?.said.contains(", Nilo") == true, hello()?.said ?? "")
        You.answer(""); wait(0.5)
        C.check("no name: as it always was, and not asked again", hello()?.said.contains(",") == false && hello()?.isAsking == false, hello()?.said ?? "")
        leave()
    }
}
#endif
