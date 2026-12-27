#if DEBUG
import AppKit

// `--every-command aim`: whatever is asked of git from anywhere in the window happens in the folder of the session or shell it
// was asked for, and in no other. Two repositories with a remote each, both on a branch of their own with a commit to push and
// a changed file; what stands in the one that wasn't meant has to be the same to the byte afterwards.
@MainActor
enum EveryAim {
    typealias C = EveryCommand
    private static var wc: MainWindowController { C.wc }
    private static let harbor = EveryWorld.harbor, orchard = EveryWorld.orchard
    private static var round = 0

    private static func git(_ dir: String, _ args: String...) -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir] + args
        p.environment = ["HOME": EveryWorld.home, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_OPTIONAL_LOCKS": "0"]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        // (not waitUntilExit: in here it can wait for ever for an end that was announced already)
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        guard (try? p.run()) != nil else { return "" }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        _ = done.wait(timeout: .now() + 20)
        return String(decoding: d, as: UTF8.self)
    }
    /// All of a repository that a git action could touch: its branch, history, index, files and remote.
    private static func stand(_ dir: String) -> [String] {
        [git(dir, "symbolic-ref", "HEAD"), git(dir, "log", "--all", "--format=%H %D"), git(dir, "ls-files", "-s"), git(dir, "status", "--porcelain=v1", "-uall"),
         git(dir, "diff"), git(dir, "stash", "list"), git(remote(dir), "log", "--all", "--format=%H %D")]
    }
    private static func remote(_ dir: String) -> String { dir == harbor ? EveryWorld.home + "/hub.git" : EveryWorld.home + "/orchard.git" }

    /// One commit to push and one changed file, in both, on a new branch.
    private static func lay() {
        round += 1
        for d in [harbor, orchard] {
            _ = git(d, "stash", "drop"); _ = git(d, "checkout", "-q", "-f", "-B", "side-\(round)", "main")
            let f = d + "/readme.md", name = (d as NSString).lastPathComponent
            try? "# \(name)\n\nRound \(round), committed.\n".write(toFile: f, atomically: true, encoding: .utf8)
            _ = git(d, "commit", "-qam", "round \(round)"); _ = git(d, "push", "-qu", "origin", "side-\(round)")
            try? "# \(name)\n\nRound \(round), to push.\n".write(toFile: f, atomically: true, encoding: .utf8)
            _ = git(d, "commit", "-qam", "to push \(round)")
            try? "# \(name)\n\nRound \(round), changed.\n".write(toFile: f, atomically: true, encoding: .utf8)
            GitStatusCenter.shared.refresh(cwd: d)
        }
        // (the panel's page and the panes ask for a folder when somebody looks at it; here nobody may yet)
        C.wait(3) { [harbor, orchard].allSatisfy { d in GitStatusCenter.shared.state(forCwd: d).map { $0.head.branch == "side-\(round)" && $0.head.ahead == 1 && $0.head.changes == 1 } ?? false } }
    }

    static func play() {
        _ = git(EveryWorld.home, "init", "-q", "--bare", "-b", "main", remote(orchard))
        _ = git(orchard, "remote", "add", "origin", remote(orchard)); _ = git(orchard, "push", "-qu", "origin", "main")
        GitTrust.allow(harbor); GitTrust.allow(orchard)     // both are the person's own (without: GitTrustCheck, --every-command notices)
        C.put(.bare)
        C.ensure(.panes)
        guard let a = C.a, let shell = C.shell else { return C.check("a session and a shell", false) }
        func page() -> ChangesPage? { wc.pane.sidePanel.page("diff") as? ChangesPage }

        /// Changes stands on the Claude session's folder; then the shell is in front, alone.
        func shellAfterClaude(open: Bool) {
            C.calm(); lay()
            C.onePane(a); wc.openPanelPage("diff"); wc.updateInspector(); C.wait(0.8)
            if !open { wc.setPanelOpen(false); C.wait(0.3) }
            C.onePane(shell); C.wait(0.3)
        }
        func act(_ what: Commands.ID, on scope: Commands.Scope = .init()) {
            Commands.forget()
            Commands.run(what, on: scope)
            if what == .commit { C.wait(12) { page()?.commitForChecks == "open" && !(page()?.page.area.text.string.isEmpty ?? true) }; page()?.page.onSubmit?() }
        }
        func only(_ dir: String, _ what: String, moves: Bool = true, wait s: Double = 24, _ go: () -> Void) {
            let other = dir == harbor ? orchard : harbor, was = stand(dir), rest = stand(other)
            go()
            // (looking takes a while and holds up what is looked at, so only now and then)
            let end = Date().addingTimeInterval(moves ? s : 1.5)
            repeat { C.wait(0.5) } while Date() < end && !(moves && stand(dir) != was)
            C.wait(0.6)
            let now = stand(dir)
            C.check("\(what): the other folder is as it was", stand(other) == rest, "\((other as NSString).lastPathComponent) changed")
            C.check("\(what): \(moves ? "it happens in its own" : "nothing happens")", (now != was) == moves, moves ? "nothing moved; \(Toasts.debug(press: false)); \(Commands.why(.push, Commands.facts()) ?? "it could be pushed")" : "it moved")
        }

        for open in [true, false] {
            let how = open ? "Changes was open for Claude" : "the panel was closed"
            for id in [Commands.ID.push, .commit] {
                shellAfterClaude(open: open)
                C.check("a shell on its own has no panel by itself (\(how))", !wc.panelOpen)
                only(orchard, "\(id.rawValue) in a shell, \(how)") { act(id) }
                C.check("and the page shows it (\(how))", wc.panelOpen && wc.pane.sidePanel.currentId == "diff")
            }
        }

        // the bar's own "1 commit to push"
        shellAfterClaude(open: true)
        only(orchard, "the bar's commits to push") {
            var words: [PaneWord] = []
            HoverWalk.all(PaneWord.self, in: wc.stage, &words)
            let v = words.first { !$0.isHidden && $0.text.hasSuffix("to push") }
            C.check("the bar offers it", v != nil, words.map(\.text).joined(separator: ", "))
            v?.perform()
        }

        // two panes, each with its own
        C.calm(); lay(); C.onePane(a); wc.stage.insertPane(tabID: shell, axis: .columns); wc.select(shell); C.wait(0.3)
        only(orchard, "push, the shell's pane in front") { act(.push) }
        C.calm(); lay()
        only(harbor, "push on the session's row while the shell is in front") { act(.push, on: .init(session: a)) }
        C.calm(); lay(); wc.select(a); C.wait(0.3)
        only(harbor, "push, the session's pane in front") { act(.push) }

        // Going somewhere else in the same moment: it happens where it was asked for, or not at all.
        for (from, to, dir) in [(shell, a, orchard), (a, shell, harbor)] {
            C.calm(); lay(); C.onePane(from); C.wait(0.4)
            let other = dir == harbor ? orchard : harbor, rest = stand(other)
            act(.push); wc.select(to); C.wait(2)
            C.check("push, then another session at once: the one gone to is as it was", stand(other) == rest)
        }

        // The page hidden, and asked behind its back
        shellAfterClaude(open: true)
        only(orchard, "a hidden page that still knows the last folder", moves: false) { page()?.begin(.push, for: shell) }
        only(harbor, "nor there", moves: false) { page()?.begin(.push, for: a) }
        C.calm(); lay(); Commands.hooks.home?(nil); C.wait(0.3)
        only(harbor, "Home in front", moves: false) { act(.push) }

        // Everything else that writes goes through `why`: off while the page isn't on its session's folder.
        C.calm(); lay(); C.onePane(a); wc.openPanelPage("diff"); C.wait(0.8)
        C.check("aimed, it may", page()?.whyForChecks == nil, page()?.whyForChecks ?? "")
        wc.setPanelOpen(false); C.wait(0.3)
        page()?.setContext(SidePanelContext(tabId: shell, cwd: orchard, session: nil, account: nil, core: nil, isClaude: false))
        C.check("fallen behind, it may not", page()?.whyForChecks != nil)
        C.calm()

        // The panel beside a shell, and what the sessions keep
        C.onePane(a); wc.setPanelOpen(true); C.wait(0.3); C.onePane(shell); C.wait(0.3)
        C.check("the shell stands alone again", !wc.panelOpen)
        wc.setPanelOpen(true); C.wait(0.3)
        C.check("asked for, the panel opens", wc.panelOpen)
        wc.setPanelOpen(false); C.wait(0.3)
        C.check("and closes", !wc.panelOpen)
        C.onePane(a); C.wait(0.3)
        C.check("the session still has its own", wc.panelOpen)
        wc.setPanelOpen(false); C.onePane(shell); wc.setPanelOpen(true); C.wait(0.3); C.onePane(a); C.wait(0.3)
        C.check("a panel opened for a shell doesn't stay for a session that had none", !wc.panelOpen)
        C.onePane(shell); C.wait(0.2)
        wc.showInPanel(URL(fileURLWithPath: orchard + "/readme.md")); C.wait(0.5)
        C.check("a file clicked in a shell is shown", wc.panelOpen && wc.pane.sidePanel.currentId == "preview")

        // A shell that has ended can still be found, read and closed
        C.onePane(shell); wc.tabs.tab(shell)?.core.send("exit\r"); C.wait(6) { wc.tabs.tab(shell).map { $0.state == .exited } ?? true }
        if wc.tabs.tab(shell) != nil {
            C.onePane(a); C.wait(0.4)
            wc.showLauncher(); C.wait(0.3)
            C.check("an ended shell is in ⌘K", C.window.contentView.flatMap { HoverWalk.find(PaletteView.self, in: $0) }?.page.items.contains { $0.key == "h:Shells" } ?? false)
            wc.dismissLauncher(focus: false)
            Commands.hooks.project?(orchard); C.wait(0.5)
            C.check("and on its project's page", wc.desk?.page.map { C.words($0.view).contains { $0.contains("Ended") } } ?? false)
        } else { C.check("a shell that ends by itself closes its tab", true) }
        pages()
    }

    /// A page stands over the session that was open before it. What is asked for there, by the menu or by a key, is about what
    /// one sees: the project whose page it is, or nothing; never the session behind it.
    private static func pages() {
        func real(_ p: String) -> String { let r = URL(fileURLWithPath: p).resolvingSymlinksInPath().path; return r.hasPrefix("/private/") ? String(r.dropFirst(8)) : r }
        /// What is only about a session, a pane or a terminal.
        let sessions: [Commands.ID] = [.commit, .commitAndPush, .push, .stop, .splitRight, .splitDown, .closePane, .equalize, .previousPane, .nextPane, .clear, .find, .findNext, .findPrevious,
                                       .otherAccount, .resume, .fullSpeed, .markSeen, .copyBranch, .allowOnce, .deny, .panel, .focusPanel] + Commands.pages.map(\.command)
        func facts() -> Commands.Facts { Commands.forget(); return Commands.facts() }
        func run(_ id: Commands.ID) { Commands.forget(); Commands.run(id); C.wait(0.3) }
        func folder(_ id: UUID?) -> String? { id.flatMap { wc.tabs.tab($0) }?.cwd }
        /// Everything there is to ask for while `place` is in front. `project`: the one it is about, nil on Home.
        func look(_ what: String, _ project: String?, _ place: () -> Void) {
            place(); C.wait(0.4)
            let f = facts(), were = wc.tabs.tabs.map(\.id), panel = wc.panelOpen
            C.check("\(what): it is about no session", f.session == nil, f.session?.title ?? "")
            C.check("\(what): it is about \(project.map { ($0 as NSString).lastPathComponent } ?? "no project")", f.project?.path == project, f.project?.path ?? "none")
            let on = sessions.filter { (Commands[$0].exists?(f) ?? true) && Commands.why($0, f) == nil }
            C.check("\(what): nothing that needs a session can be asked for", on.isEmpty, on.map(\.rawValue).joined(separator: ", "))
            C.check("\(what): ⌘W is the window's", Commands.title(.close, f) == "Close window", Commands.title(.close, f))
            // asked for all the same, as by a key: nothing happens to what is behind
            for id in sessions { run(id) }
            C.check("\(what): and nothing behind it was touched", wc.tabs.tabs.map(\.id) == were && wc.panelOpen == panel && wc.desk?.page != nil, "\(wc.tabs.tabs.count) of \(were.count) sessions, page \(wc.desk?.page == nil ? "gone" : "there")")
            if let project {
                EveryHands.shared.board.clearContents(); run(.copyPath)
                C.check("\(what): Copy path is that project's", EveryHands.shared.board.string(forType: .string) == project, EveryHands.shared.board.string(forType: .string) ?? "nothing")
                let was = PinnedProjects.isPinned(project)
                run(.pin); C.check("\(what): Pin pins it", PinnedProjects.isPinned(project) != was)
                run(.pin); C.check("\(what): and unpins it", PinnedProjects.isPinned(project) == was)
                run(.rename); C.check("\(what): Rename is about its name", (wc.desk?.page as? ProjectPage)?.isRenaming == true && wc.stage.panes.allSatisfy { !$0.chrome.head.isRenaming })
                (C.window.firstResponder as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:))); C.wait(0.2)
                C.check("\(what): and esc leaves it", (wc.desk?.page as? ProjectPage)?.isRenaming == false)
                C.check("\(what): Finder, Continue last and Past sessions are for it", [Commands.ID.showInFinder, .continueLast, .pastSessions].allSatisfy { Commands.why($0, facts()) == nil })
            } else {
                C.check("\(what): nothing that needs a project can be asked for", [Commands.ID.showInFinder, .copyPath, .continueLast, .pastSessions, .pin, .rename].allSatisfy { Commands.why($0, f) != nil })
            }
            run(.newShell); C.wait(8) { wc.tabs.tabs.count == were.count + 1 && folder(wc.tabs.selectedID) != nil }
            let new = wc.tabs.tabs.first { !were.contains($0.id) }, want = project ?? Paths.home.path
            C.check("\(what): New shell opens in \((want as NSString).lastPathComponent)", new.map { real($0.cwd) == real(want) && !$0.isClaude } == true, new?.cwd ?? "no shell")
            if let new { wc.tabs.close(new.id); C.wait(0.3) }
        }
        C.calm(); C.ensure(.one); lay()
        func over() { C.onePane(C.a); C.wait(0.3) }
        // the session is harbor's, the page orchard's
        let rest = stand(harbor), own = stand(orchard)
        over(); look("a project's page over a session of another", orchard) { Commands.hooks.project?(orchard) }
        over(); look("Home over a session", nil) { Commands.hooks.home?(nil) }
        C.check("both folders are as they were", stand(harbor) == rest && stand(orchard) == own)
        // and with nothing open at all
        C.calm(); for t in wc.tabs.tabs { wc.tabs.close(t.id) }; C.wait(0.5)
        look("a project's page, no session", orchard) { Commands.hooks.project?(orchard) }
        look("Home, no session", nil) { Commands.hooks.home?(nil) }
    }
}
#endif
