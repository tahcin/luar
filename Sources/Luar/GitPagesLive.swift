// Compiled out of the shipped build, like the other checks.
#if !MOCHI_LEAN
import AppKit

/// The second half of `MOCHI_LOOK=akari Luar --component-png git <folder> --check`: the real Changes and Pull request
/// pages in a window nobody sees, pressed like a person would, on throwaway repositories. `claude` and `gh` are stand-ins
/// written into the same folder and put first on this process's PATH; the Trash and the undo copies are folders there too.
@MainActor enum GitPagesLive {
    private static var window: NSWindow!
    private static var base: String { GitPagesCheck.base }
    private static let tab = UUID()
    private static func check(_ w: String, _ ok: Bool, _ m: @autoclosure () -> String = "") { GitPagesCheck.check("page: " + w, ok, m()) }

    private static func until(_ secs: Double = 8, _ ok: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(secs)
        while Date() < end { if ok() { return true }; RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return ok()
    }
    private static func all<V: NSView>(_ t: V.Type, in v: NSView) -> [V] { v.subviews.flatMap { s in ((s as? V).map { [$0] } ?? []) + all(t, in: s) } }
    private static func words(in v: NSView) -> String {
        (all(MWords.self, in: v).map(\.text) + all(MButton.self, in: v).map { $0.title + ($0.isEnabled ? "" : " (off)") } + all(ChangeRow.self, in: v).map { $0.path }).joined(separator: " | ")
    }
    private static func button(_ t: String, _ v: NSView) -> MButton? { all(MButton.self, in: v).first { $0.title == t && $0.isEnabled && !$0.isHiddenOrHasHiddenAncestor } }
    @discardableResult private static func press(_ t: String, _ v: NSView, wait: Double = 8) -> Bool {
        guard until(wait, { button(t, v) != nil }) else { return false }
        button(t, v)!.perform()
        return true
    }
    /// Answers the question on screen.
    private static func answer(_ yes: Bool) -> String? {
        guard until(3, { MAsk.current != nil }), let a = MAsk.current else { return nil }
        let q = a.question.title + " " + a.question.message
        a.answer(yes)
        _ = until(2) { MAsk.current == nil }
        return q
    }
    private static func title(_ v: NSView) -> String { all(MWords.self, in: v).first?.text ?? "" }

    static func run() {
        let bin = base + "/bin"
        GitPagesCheck.write(bin, "claude", "#!/bin/sh\ncat > '\(base)/claude-saw'\nsleep 0.3\necho 'Say hello twice'\n")
        GitPagesCheck.write(bin, "gh", ghStub)
        chmod(bin + "/claude", 0o755); chmod(bin + "/gh", 0o755)
        setenv("PATH", bin + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"), 1)
        setenv("GH_STATE", base + "/gh-state", 1); setenv("MOCHI_SHIP_MODEL", "stand-in", 1)
        try? FileManager.default.createDirectory(atPath: base + "/gh-state", withIntermediateDirectories: true)
        guard ShipClaude.executable == bin + "/claude", GitHub.executable == bin + "/gh" else { check("stand-ins come first", false); return }
        NSApplication.shared.setActivationPolicy(.accessory)
        window = NSWindow(contentRect: NSRect(x: -6000, y: -4000, width: 518, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
        window.orderFrontRegardless()
        if Look.akari { committing(); elsewhere(); conflicts(); stopping(); turns(); before(); sharing(); slowly() } else { today() }
        window.orderOut(nil)
    }
    /// GitHub that takes too long is asked once more by itself before the page says it didn't answer.
    private static func slowly() {
        let was = PRWatch.ask, asked = Locked<[TimeInterval]>([])
        defer { PRWatch.ask = was }
        let owner = NSObject()
        func watch(_ branch: String, _ answers: [PRWatch.Snapshot]) -> [PRWatch.Snapshot] {
            asked.set([])
            PRWatch.ask = { _, patience, _ in
                var n = asked.get(); n.append(patience); asked.set(n)
                Thread.sleep(forTimeInterval: 0.2)
                return answers[min(n.count, answers.count) - 1]
            }
            var heard: [PRWatch.Snapshot] = []
            PRWatch.shared.subscribe(owner, key: .init(root: base + "/slow", branch: branch), fast: true) { heard.append($0) }
            _ = until(3) { heard.last.map { $0.status != .loading } ?? false }
            PRWatch.shared.unsubscribe(owner)
            return heard
        }
        let late = PRWatch.Snapshot(status: .failed("It took too long and was stopped."), fetchedAt: Date(), tooSlow: true), none = PRWatch.Snapshot(status: .noPullRequest, fetchedAt: Date())
        var heard = watch("a", [late, none])
        check("GitHub too slow: asked again at once, with more time", asked.get() == [PRWatch.patience.first, PRWatch.patience.again], "\(asked.get())")
        check("and only the second answer counts", heard.map(\.status) == [.loading, .noPullRequest] && heard.first?.tooSlow == true, "\(heard.map(\.status))")
        heard = watch("b", [late, late])
        check("too slow twice: then it is said", heard.last?.status == .failed("It took too long and was stopped.") && asked.get().count == 2, "\(heard.map(\.status)) \(asked.get())")
        heard = watch("c", [PRWatch.Snapshot(status: .failed("no such host"), fetchedAt: Date())])
        waits(late)
        check("another trouble is said at once", heard.map(\.status) == [.failed("no such host")] && asked.get().count == 1, "\(heard.map(\.status))")
    }

    #if DEBUG
    /// No page of the panel stands empty without a word while it waits: 3 seconds, 20, or for ever.
    private static func waits(_ late: PRWatch.Snapshot) {
        let r = GitPagesCheck.repo("live-slow", ["a.txt": "one\n"])
        GitPagesCheck.write(r, "a.txt", "two\n")
        defer { Git.slowness = 0 }
        func said(_ p: SidePanelPage) -> String { words(in: p.view) }
        func pause(_ s: Double) { _ = until(s) { false } }
        let ctx = SidePanelContext(tabId: tab, cwd: r, isClaude: false)
        // a Mac that is busy: git and the disk need 3 seconds
        Git.slowness = 3
        for (name, make) in [("Changes", { ChangesPage() }), ("Pull request", { PullRequestView() }), ("Files", { FilesPage() })] as [(String, () -> SidePanelPage)] {
            let p = make()
            show(p, ctx); pause(0.5)
            check("\(name): within half a second it says what it does", !said(p).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !Self.hidden(p.view), said(p))
            p.setVisible(false)
        }
        Git.slowness = 0
        // GitHub that never answers
        PRWatch.ask = { _, _, task in while !task.isCancelled { Thread.sleep(forTimeInterval: 0.05) }; return PRWatch.Snapshot(status: .failed("Stopped"), fetchedAt: Date()) }
        let p = PullRequestView()
        show(p, ctx)
        check("Pull request: asking GitHub", until(3) { said(p).contains("Asking GitHub") }, said(p))
        check("after a while: it is slow, and can be stopped", until(8) { said(p).contains("GitHub is slow to answer") && button("Stop asking", p.view) != nil }, said(p))
        shot(p, "pr-slow")
        press("Stop asking", p.view)
        check("stopped, it says so and offers to look again", until(3) { said(p).contains("Not asked") && button("Look again", p.view) != nil }, said(p))
        press("Look again", p.view)
        check("and asks again, with words", until(2) { said(p).contains("Asking GitHub") }, said(p))
        shot(p, "pr-asking")
        p.setVisible(false); pause(0.2)
        if let k = PRWatch.shared.keyForChecks(root: r) { PRWatch.shared.stop(k) }
    }
    #else
    private static func waits(_ late: PRWatch.Snapshot) {}
    #endif
    /// Everything it has is switched off.
    private static func hidden(_ v: NSView) -> Bool { v.isHidden || (!v.subviews.isEmpty && v.subviews.allSatisfy(hidden)) }
    private static func shot(_ p: SidePanelPage, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["MOCHI_GIT_SHOTS"], let v = window.contentView else { return }
        for (look, word) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: look)
            v.layoutSubtreeIfNeeded()
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            window.appearance?.performAsCurrentDrawingAppearance { v.cacheDisplay(in: v.bounds, to: rep) }
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + "-" + word + ".png"))
        }
        window.appearance = nil
    }

    private static var trashed: Int { GitPagesCheck.trashed.count }

    private static func show(_ p: SidePanelPage, _ c: SidePanelContext) {
        let paper = BoxView(fill: DT.sheet)
        window.contentView = paper
        p.view.frame = paper.bounds
        paper.addSubview(p.view)
        p.setContext(c)
        p.setVisible(true)
    }

    private static func committing() {
        let r = GitPagesCheck.repo("live", ["a.txt": (1...30).map { "line \($0)" }.joined(separator: "\n") + "\n", "b.txt": "b\n"]), hub = base + "/live.git"
        GitPagesCheck.git(base, "init", "-q", "--bare", "-b", "main", hub)
        GitPagesCheck.git(r, "remote", "add", "origin", hub); GitPagesCheck.git(r, "push", "-q", "-u", "origin", "main")
        let page = ChangesPage(), v = page.page
        show(page, SidePanelContext(tabId: tab, cwd: r, isClaude: false))
        check("nothing changed yet", until { words(in: v).contains("Nothing changed yet") }, words(in: v))
        var t = GitPagesCheck.text(r, "a.txt")
        t = t.replacingOccurrences(of: "line 2\n", with: "LINE 2\n").replacingOccurrences(of: "line 28\n", with: "LINE 28\nand more\n")
        GitPagesCheck.write(r, "a.txt", t); GitPagesCheck.write(r, "new.txt", "hello\nhello\n"); GitPagesCheck.write(r, ".env", "KEY=1\n")
        check("sees the files by itself", until { title(v) == "Three files changed" }, words(in: v))
        check("shows the first diff", until { !all(ChangesCode.self, in: v).isEmpty && v.diffView.code.height > 60 })
        v.onChoose?("a.txt")
        // one part staged, one discarded and put back
        func part(_ i: Int) -> ChangesPart? { v.scene.diff?.parts.indices.contains(i) == true ? v.scene.diff?.parts[i] : nil }
        check("two parts", until { v.scene.diff?.path == "a.txt" && v.scene.diff?.parts.count == 2 }, "\(v.scene.diff?.parts.count ?? -1)")
        if let p = part(1) { v.diffView.code.onAct?(p, .discard, v) }
        check("discard asks, and No keeps it", answer(false)?.contains("2 added lines go, 1 removed line comes back") == true && GitPagesCheck.text(r, "a.txt") == t)
        if let p = part(1) { v.diffView.code.onAct?(p, .discard, v) }
        _ = answer(true)
        check("then it goes, and only it", until { GitPagesCheck.text(r, "a.txt") == t.replacingOccurrences(of: "LINE 28\nand more\n", with: "line 28\n") })
        check("and can be put back", until { !toasts().isEmpty } && toastPress("Undo") && until { GitPagesCheck.text(r, "a.txt") == t }, "\(toasts())")
        _ = until { v.scene.diff?.parts.count == 2 && v.scene.canAct }
        if let p = part(0) { v.diffView.code.onAct?(p, .stage, v) }
        check("a part is staged", until { part(0)?.staged == true && part(1)?.staged == false }, "\(v.scene.diff?.parts.map(\.staged) ?? [])")
        press("Commit…", v)
        check("then only that is committed", until { button("Commit 1 staged part", v) != nil }, words(in: v))
        check("Claude writes the message", until { v.area.text.words == "Say hello twice" }, v.area.text.words)
        press("Commit 1 staged part", v)
        check("committed", until { GitPagesCheck.git(r, "log", "-1", "--format=%s") == "Say hello twice" } && GitPagesCheck.git(r, "show", "HEAD:a.txt").contains("LINE 2\n") && !GitPagesCheck.git(r, "show", "HEAD:a.txt").contains("LINE 28"))
        check("offers to push it", until { button("Push 1", v) != nil }, words(in: v))
        check("and lists it", words(in: v).contains("Say hello twice"))
        // ticks
        press("Commit…", v)
        check("secrets start unticked", until { v.scene.ticked == ["a.txt", "new.txt"] }, "\(v.scene.ticked ?? [])")
        _ = until { v.area.text.words == "Say hello twice" }
        v.onTick?("a.txt", false)
        check("a tick changes the button", until { button("Commit 1 file", v) != nil }, words(in: v))
        v.area.text.words = "In my own words"; v.onMessage?("In my own words")
        press("Commit and push", v)
        check("main is asked about, and No commits nothing", answer(false)?.contains("Push straight to main?") == true && GitPagesCheck.git(r, "log", "-1", "--format=%s") == "Say hello twice")
        press("Commit and push", v)
        _ = answer(true)
        check("commits and pushes", until { GitPagesCheck.git(hub, "log", "-1", "--format=%s") == "In my own words" }, GitPagesCheck.git(hub, "log", "--oneline"))
        check("only the ticked file", GitPagesCheck.status(r) == " M a.txt\n?? .env", GitPagesCheck.status(r))
        // a hook that says no
        _ = until { v.scene.canAct && button("Commit…", v) != nil }
        GitPagesCheck.write(r, ".git/hooks/pre-commit", "#!/bin/sh\necho 'Lint: no' >&2\nexit 1\n"); chmod(r + "/.git/hooks/pre-commit", 0o755)
        press("Commit…", v); _ = until { !v.area.text.words.isEmpty }
        press("Commit 1 file", v)
        check("says why it didn't happen, and keeps the words", until { words(in: v).contains("Lint: no") } && v.area.text.words == "Say hello twice" && GitPagesCheck.git(r, "diff", "--cached", "--name-only").isEmpty, words(in: v))
        try? FileManager.default.removeItem(atPath: r + "/.git/hooks/pre-commit")
        press("Commit 1 file", v)
        _ = until { GitPagesCheck.status(r) == "?? .env" }
        let told = until { toasts().contains { $0.contains("Committed 1") } }, seen = toasts(), pressed = toastPress("Undo")
        check("undo of a commit", told && pressed && until { GitPagesCheck.status(r) == " M a.txt\n?? .env" }, "\(told) \(seen) \(pressed) \(toasts()) \(GitPagesCheck.status(r)) \(GitPagesCheck.git(r, "log", "--oneline", "-3"))")
        check("with its words", until { v.scene.writing && v.scene.message == "Say hello twice" }, v.scene.message)
        press("Cancel", v)
        // while Claude works everything waits
        page.setContext(SidePanelContext(tabId: tab, cwd: r, session: session(r, .working), isClaude: true))
        check("Claude is still editing", until { words(in: v).contains("Claude is still editing") && words(in: v).contains("Commit… (off)") }, words(in: v))
        if let p = v.scene.diff?.parts.first { v.diffView.code.onAct?(p, .discard, v) }
        check("nothing asks meanwhile", !until(0.4) { MAsk.current != nil } && GitPagesCheck.status(r) == " M a.txt\n?? .env")
        page.setVisible(false)
    }

    /// Finding 1: a question stands open, and another session comes to the front.
    private static func elsewhere() {
        let a = GitPagesCheck.repo("live-a"), b = GitPagesCheck.repo("live-b"), hubs = [a, b].map { r -> String in
            let h = r + ".git"
            GitPagesCheck.git(base, "init", "-q", "--bare", "-b", "main", h); GitPagesCheck.git(r, "remote", "add", "origin", h); GitPagesCheck.git(r, "push", "-q", "-u", "origin", "main")
            GitPagesCheck.write(r, "a.txt", "one\n2\nthree\n")
            return h
        }
        GitPagesCheck.git(b, "add", "a.txt")
        func untouched() -> Bool { (hubs + [a, b]).allSatisfy { GitPagesCheck.git($0, "log", "-1", "--format=%s") == "Start" } && GitPagesCheck.status(b) == "M  a.txt" && GitPagesCheck.status(a) == " M a.txt" }
        let page = ChangesPage(), v = page.page, here = SidePanelContext(tabId: UUID(), cwd: a, isClaude: false), there = SidePanelContext(tabId: UUID(), cwd: b, isClaude: false)
        show(page, here)
        press("Commit…", v); _ = until { !v.area.text.words.isEmpty }
        press("Commit and push", v)
        check("1 asks before main", until { MAsk.current != nil })
        page.setContext(there)
        check("1 the question goes with its session", until(2) { MAsk.current == nil })
        check("1 and nothing was committed or pushed, here or there", !until(1) { !untouched() }, GitPagesCheck.status(b))
        page.setContext(here)
        press("Commit and push", v); _ = until { MAsk.current != nil }
        MAsk.sessionChanged()
        check("1 the window can close it too", until(2) { MAsk.current == nil } && untouched())
        // A new file, changed while the question stands
        GitPagesCheck.write(a, "b.txt", "shown\n"); _ = until { v.scene.files.contains { $0.path == "b.txt" } }
        v.onChoose?("b.txt"); _ = until { v.scene.diff?.path == "b.txt" && v.scene.canAct }
        if let p = v.scene.diff?.parts.first { v.diffView.code.onAct?(p, .discard, v) }
        _ = until { MAsk.current != nil }
        GitPagesCheck.write(a, "b.txt", "written since\n")
        check("8 asks about the Trash", answer(true)?.contains("Move b.txt to the Trash?") == true)
        check("8 and leaves what was written since", until { toasts().contains { $0.contains("changed since") } } && GitPagesCheck.text(a, "b.txt") == "written since\n", "\(toasts())")
        page.setVisible(false)
    }

    /// Findings 4 and 6: what isn't the merge's is named before it is stopped or finished.
    private static func stopping() {
        let r = GitPagesCheck.clash("live-stop"); GitPagesCheck.git(r, "merge", "main")
        GitPagesCheck.write(r, "helper.txt", "an hour\n"); GitPagesCheck.git(r, "add", "helper.txt")
        let page = ChangesPage(), v = page.page
        show(page, SidePanelContext(tabId: UUID(), cwd: r, isClaude: false))
        _ = until { title(v) == "Three files disagree with main" && v.scene.canAct }
        press("Stop the merge", v)
        let said = answer(false) ?? ""
        check("4 stopping says what stays", said.contains("Your own changes in helper.txt stay"), said)
        for (p, k) in [("a.txt", ConflictParts.Keep.mine), ("kept.txt", .mine), ("pic.bin", .mine)] { _ = until { v.scene.canAct }; v.onChoose?(p); v.onKeep?(k) }
        press("Finish the merge", v)
        let more = answer(false) ?? ""
        check("6 finishing says what else goes in", more.contains("Take helper.txt along?") && Git.operation(gitDir: r + "/.git") == "merge", more)
        press("Stop the merge", v); _ = answer(true)
        check("4 and it stays", until { Git.operation(gitDir: r + "/.git") == nil && GitPagesCheck.text(r, "helper.txt") == "an hour\n" } && GitPagesCheck.text(r, "a.txt").contains("mine"), GitPagesCheck.status(r))
        page.setVisible(false)
    }

    private static func conflicts() {
        let r = GitPagesCheck.clash("live-merge"); GitPagesCheck.git(r, "merge", "main")
        let page = ChangesPage(), v = page.page
        show(page, SidePanelContext(tabId: UUID(), cwd: r, isClaude: false))
        check("conflicts take the list's place", until { title(v) == "Three files disagree with main" }, words(in: v))
        check("no Claude here, no offer of Claude", button("Let Claude settle it", v) == nil && button("Finish the merge", v) == nil)
        let marked = GitPagesCheck.text(r, "a.txt")
        v.onChoose?("a.txt"); v.onKeep?(.mine)
        check("mine is written", until { GitPagesCheck.text(r, "a.txt").contains("mine\nthree") && !GitPagesCheck.text(r, "a.txt").contains("<<<<") } && until { title(v) == "Two files disagree with main" }, words(in: v))
        v.onChoose?("a.txt"); v.onKeep?(.mine)
        check("once more takes the choice back", until { GitPagesCheck.text(r, "a.txt") == marked } && until { title(v) == "Three files disagree with main" && v.scene.canAct }, words(in: v))
        v.onChoose?("a.txt"); v.onKeep?(.both); _ = until { title(v) == "Two files disagree with main" && v.scene.canAct }
        v.onChoose?("kept.txt"); v.onKeep?(.theirs)
        check("a deletion waits for the end", until { title(v) == "One file disagrees with main" } && GitPagesCheck.text(r, "kept.txt") == "k changed\n", words(in: v))
        v.onChoose?("pic.bin"); v.onKeep?(.mine)
        press("Stop the merge", v)
        check("stopping asks", answer(false)?.contains("can be put back afterwards") == true && Git.operation(gitDir: r + "/.git") == "merge")
        press("Finish the merge", v)
        check("finished", until { Git.operation(gitDir: r + "/.git") == nil } && GitPagesCheck.text(r, "kept.txt") == "(gone)" && GitPagesCheck.text(r, "a.txt").contains("mine\ntheirs"), words(in: v))
        check("and the page goes on", until { !title(v).contains("agree") }, words(in: v))
        page.setVisible(false)
    }

    private static func session(_ r: String, _ s: LiveSession.Status, transcript: String? = nil) -> LiveSession {
        var l = LiveSession(id: tab, account: Account(index: 1, name: "test", dir: URL(fileURLWithPath: base + "/config"), isPrimary: false), cwd: r, kind: .claude, shellPid: 0, claudePid: nil, claudeSessionId: "s1",
                            name: "Test", status: s, attention: false, startedAt: Date(), isClaude: true, claudeStartedAt: nil, statusChangedAt: nil, version: nil, transcriptPath: transcript, agents: [])
        l.work = s == .working ? .turn : .none
        return l
    }

    /// A turn that edited one file and made another, as Claude Code writes it down.
    private static func turns() {
        let r = GitPagesCheck.repo("live-turn", ["a.txt": "one\ntwo\n", "mine.txt": "x\n"])
        GitPagesCheck.write(r, "mine.txt", "x\nmy own\n")
        let log = base + "/config/projects/p/s1.jsonl", history = base + "/config/file-history/s1"
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let start = Date().addingTimeInterval(-3)
        func now(_ d: Double) -> String { iso.string(from: start.addingTimeInterval(d)) }
        GitPagesCheck.write(history, "h@v1", "one\ntwo\n")
        func edit(_ id: String, _ name: String, _ rel: String, _ backup: Any, _ at: Double, _ more: [String: Any]) -> [[String: Any]] {
            var input = more; input["file_path"] = r + "/" + rel
            return [["type": "assistant", "timestamp": now(at), "message": ["content": [["type": "tool_use", "id": id, "name": name, "input": input]]]],
                    ["type": "file-history-delta", "snapshotMessageId": "p1", "trackingPath": rel, "timestamp": now(at + 0.1), "backup": ["backupFileName": backup, "version": 1, "backupTime": now(at + 0.1), "realParentDir": r]],
                    ["type": "user", "timestamp": now(at + 0.2), "message": ["content": [["type": "tool_result", "tool_use_id": id, "content": "ok"]]]]]
        }
        let lines: [[String: Any]] = [["type": "file-history-snapshot", "messageId": "p1", "cwd": r, "snapshot": ["timestamp": now(0), "trackedFileBackups": [String: Any]()]]]
            + edit("t1", "Edit", "a.txt", "h@v1", 0.3, ["old_string": "two", "new_string": "TWO"]) + edit("t2", "Write", "made.txt", NSNull(), 0.8, ["content": "made\n"])
            + [["type": "system", "subtype": "turn_duration", "timestamp": now(4)]]
        GitPagesCheck.write(r, "a.txt", "one\nTWO\n"); GitPagesCheck.write(r, "made.txt", "made\n")
        GitPagesCheck.write(base + "/config", "projects/p/s1.jsonl", lines.compactMap { (try? JSONSerialization.data(withJSONObject: $0)).map { String(decoding: $0, as: UTF8.self) } }.joined(separator: "\n") + "\n")
        let page = ChangesPage(), v = page.page
        show(page, SidePanelContext(tabId: tab, cwd: r, session: session(r, .idle, transcript: log), isClaude: true))
        check("this turn's two files", until { v.scene.which == .turn && title(v) == "Two files changed" }, words(in: v))
        check("next to everything", v.scene.switches.map(\.1) == ["This turn", "Everything"], "\(v.scene.switches.map(\.1))")
        check("a clean start can be staged from here", until { v.scene.diff?.parts.first?.scope == .unstaged })
        v.onWhich?(.all)
        check("everything has mine too", until { title(v) == "Three files changed" })
        v.onWhich?(.turn)
        press("Undo turn", v)
        check("undo asks in place, with Claude's ticked", until { title(v) == "Undo this turn?" } && button("Undo 2 files", v) != nil, words(in: v))
        if case .undo(let u) = v.scene.body { check("and says what it doesn't undo", u.notes.first?.hasSuffix("hanges made by shell commands aren’t undone.") == true && !words(in: v).contains("don’t show here"), "\(u.notes)") } else { check("and says what it doesn't undo", false) }
        press("Keep everything", v)
        check("keeping touches nothing", until { title(v) == "Two files changed" } && GitPagesCheck.text(r, "a.txt") == "one\nTWO\n")
        press("Undo turn", v); _ = until { button("Undo 2 files", v) != nil }
        let before = trashed
        // somebody edits a file while the question stands
        GitPagesCheck.write(r, "a.txt", "one\nTWO\nby me\n")
        press("Undo 2 files", v)
        check("a file edited meanwhile is left alone", until { GitPagesCheck.text(r, "made.txt") == "(gone)" } && GitPagesCheck.text(r, "a.txt") == "one\nTWO\nby me\n", GitPagesCheck.text(r, "a.txt"))
        check("the made one is in the Trash", GitPagesCheck.trashed.count == before + 1)
        check("Put back is offered", press("Put back", v), words(in: v))
        check("and brings it back", until { GitPagesCheck.text(r, "made.txt") == "made\n" }, words(in: v))
        GitPagesCheck.write(r, "a.txt", "one\nTWO\n")
        _ = until { v.scene.canAct && button("Undo turn", v) != nil && v.scene.files.first?.added == 1 }
        press("Undo turn", v); press("Undo 2 files", v)
        check("undone", until { title(v) == "This turn is undone" } && GitPagesCheck.text(r, "a.txt") == "one\ntwo\n" && GitPagesCheck.text(r, "mine.txt") == "x\nmy own\n", words(in: v))
        press("Put back", v)
        check("and all put back", until { GitPagesCheck.text(r, "a.txt") == "one\nTWO\n" && GitPagesCheck.text(r, "made.txt") == "made\n" } && until { title(v) == "Two files changed" }, words(in: v))
        page.setVisible(false)
    }

    /// Finding 12: a file that held changes of its own before Claude edited it.
    private static func before() {
        let r = GitPagesCheck.repo("live-before", ["both.txt": "one\ntwo\n", "clean.txt": "one\ntwo\n"]), iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let start = Date().addingTimeInterval(-3)
        func now(_ d: Double) -> String { iso.string(from: start.addingTimeInterval(d)) }
        GitPagesCheck.write(base + "/config/file-history/s2", "both@v1", "one\ntwo\nmine, from before\n"); GitPagesCheck.write(base + "/config/file-history/s2", "clean@v1", "one\ntwo\n")
        var lines: [[String: Any]] = [["type": "file-history-snapshot", "messageId": "p2", "cwd": r, "snapshot": ["timestamp": now(0), "trackedFileBackups": [String: Any]()]]]
        for (i, f) in ["both", "clean"].enumerated() {
            let at = 0.3 + Double(i) * 0.5
            lines += [["type": "assistant", "timestamp": now(at), "message": ["content": [["type": "tool_use", "id": f, "name": "Edit", "input": ["file_path": r + "/\(f).txt", "old_string": "two", "new_string": "TWO"]]]]],
                      ["type": "file-history-delta", "snapshotMessageId": "p2", "trackingPath": f + ".txt", "timestamp": now(at + 0.1), "backup": ["backupFileName": f + "@v1", "version": 1, "backupTime": now(at + 0.1), "realParentDir": r]],
                      ["type": "user", "timestamp": now(at + 0.2), "message": ["content": [["type": "tool_result", "tool_use_id": f, "content": "ok"]]]]]
        }
        lines.append(["type": "system", "subtype": "turn_duration", "timestamp": now(2)])
        GitPagesCheck.write(r, "both.txt", "one\nTWO\nmine, from before\n"); GitPagesCheck.write(r, "clean.txt", "one\nTWO\n")
        GitPagesCheck.write(base + "/config", "projects/p/s2.jsonl", lines.compactMap { (try? JSONSerialization.data(withJSONObject: $0)).map { String(decoding: $0, as: UTF8.self) } }.joined(separator: "\n") + "\n")
        let page = ChangesPage(), v = page.page
        show(page, SidePanelContext(tabId: tab, cwd: r, session: session(r, .idle, transcript: base + "/config/projects/p/s2.jsonl"), isClaude: true))
        check("12 both files of the turn", until { v.scene.which == .turn && title(v) == "Two files changed" }, words(in: v))
        press("Commit…", v)
        check("12 the one with earlier changes starts unticked", until { v.scene.ticked == ["clean.txt"] }, "\(v.scene.ticked ?? [])")
        check("12 and the page says why", v.scene.notes.contains { $0.contains("both.txt already held changes") }, "\(v.scene.notes)")
        press("Cancel", v)
        // The same two files, but not the same lines in them: both views are there, and the one that was chosen stays.
        check("the same files with other changes: both views", v.scene.switches.map(\.1) == ["This turn", "Everything"], "\(v.scene.switches.map(\.1))")
        v.onWhich?(.all)
        check("everything counts what was there before the turn", until { v.scene.which == .all && v.scene.files.first { $0.path == "both.txt" }?.added == 2 }, "\(v.scene.files.map(\.stamp))")
        GitPagesCheck.git(r, "commit", "-q", "-am", "both"); GitPagesCheck.write(r, "both.txt", "one\nTWO\nmine, from before\nafter\n"); GitPagesCheck.write(r, "clean.txt", "one\nTWO\nafter\n")
        check("committed and changed again: everything stays, with only what is new", until { v.scene.which == .all && v.scene.files.count == 2 && v.scene.files.allSatisfy { ($0.added, $0.removed) == (1, 0) } }, "\(v.scene.which) \(v.scene.files.map(\.stamp))")
        check("and this turn is a click away", v.scene.switches.count == 2, "\(v.scene.switches.map(\.1))")
        page.setVisible(false)
        // Opened again after something was added outside: what it remembers stands there only until it has looked.
        try? FileManager.default.createDirectory(atPath: r + "/new", withIntermediateDirectories: true)
        for n in ["one", "two", "three"] { GitPagesCheck.write(r, "new/\(n).txt", n) }
        page.setVisible(true)
        check("opened again, it has the new ones", until { v.scene.files.count == 5 && !v.scene.looking }, "\(v.scene.files.map(\.path))")
        page.setVisible(false)
    }

    /// With the look off: today's Ship flow and Pull request page still do what they did, on the calls both now share.
    private static func today() {
        let r = GitPagesCheck.repo("today"), hub = base + "/today.git"
        GitPagesCheck.git(base, "init", "-q", "--bare", "-b", "main", hub)
        GitPagesCheck.git(r, "remote", "add", "origin", hub); GitPagesCheck.git(r, "push", "-q", "-u", "origin", "main"); GitPagesCheck.git(r, "remote", "set-head", "origin", "main")
        GitPagesCheck.git(r, "remote", "set-url", "origin", "https://github.com/example/thing.git"); GitPagesCheck.git(r, "config", "remote.origin.pushurl", hub)
        GitPagesCheck.git(r, "switch", "-q", "-c", "feat/x"); GitPagesCheck.write(r, "a.txt", "one\n2\nthree\n")
        let ctx = SidePanelContext(tabId: tab, cwd: r, isClaude: false), flow = ShipFlow(context: ctx, root: r)
        flow.confirm = { _, _, _, go in go() }
        flow.start()
        check("today: asks to stage", until { flow.step(.changes).state == .ready })
        flow.stageAll()
        check("today: drafts", until { flow.commitMessage == "Say hello twice" })
        flow.commit()
        check("today: commits", until { flow.step(.push).state == .ready } && GitPagesCheck.git(r, "log", "-1", "--format=%s") == "Say hello twice")
        flow.push()
        check("today: pushes and drafts the pull request", until { flow.prTitle == "Say hello twice" } && GitPagesCheck.git(hub, "log", "-1", "--format=%s", "feat/x") == "Say hello twice")
        flow.createPR()
        check("today: opens it and watches", until { flow.checks.count == 2 } && log().contains("pr create --head feat/x --title Say hello twice --body-file - --base main"), log())
        flow.close()
        let page = PullRequestPage()
        show(page, ctx)
        check("today: the page", until { page.debug(["state"]).contains("Browser tests=fail") && page.debug(["state"]).contains("a.txt:2 by priya") }, page.debug(["state"]))
        _ = page.debug(["log", "Browser tests"])
        check("today: the log", until { page.debug(["state"]).contains("Expected 12") }, page.debug(["state"]))
        _ = page.debug(["merge"])
        check("today: merging asks", until { page.debug(["state"]).contains("Merge pull request #7?") && page.debug(["state"]).contains("Squash and merge") } && !log().contains("pr merge"), page.debug(["state"]))
        page.setVisible(false)
    }

    private static func sharing() {
        let r = GitPagesCheck.repo("live-pr"), hub = base + "/pr.git"
        GitPagesCheck.git(base, "init", "-q", "--bare", "-b", "main", hub)
        // Its address is GitHub's, but everything goes to the folder next door.
        GitPagesCheck.git(r, "remote", "add", "origin", hub); GitPagesCheck.git(r, "push", "-q", "-u", "origin", "main"); GitPagesCheck.git(r, "remote", "set-head", "origin", "main")
        GitPagesCheck.git(r, "remote", "set-url", "origin", "https://github.com/example/thing.git"); GitPagesCheck.git(r, "config", "remote.origin.pushurl", hub)
        GitPagesCheck.git(r, "switch", "-q", "-c", "feat/x"); GitPagesCheck.write(r, "a.txt", "one\n2\nthree\n"); GitPagesCheck.git(r, "commit", "-qam", "Two")
        let page = PullRequestView(), v = page.page
        show(page, SidePanelContext(tabId: tab, cwd: r, isClaude: false))
        check("no pull request yet", until { button("Write a pull request", v) != nil }, words(in: v))
        press("Write a pull request", v)
        check("Claude writes it", until { all(MTitleField.self, in: v).first?.stringValue == "Say hello twice" })
        press("Push and create", v)
        check("pushes first, then opens it", until { GitPagesCheck.git(hub, "log", "-1", "--format=%s", "feat/x") == "Two" && log().contains("pr create --head feat/x --title Say hello twice --body-file - --base main") }, log())
        check("shows its checks", until { title(v) == "One check failed" }, words(in: v))
        check("and who was asked", all(MRow.self, in: v).contains { $0.title == "priya" && $0.detail == "Asked" })
        all(MRow.self, in: v).first { $0.title == "Browser tests" }?.perform()
        check("a failed check opens to its log", until { all(MCodeBlock.self, in: v).first?.lines.contains { $0.text.contains("Expected 12") } == true }, log())
        check("comments, without the settled one", until { words(in: v).contains("priya, on a.txt, line 2") || all(MLink.self, in: v).contains { $0.text == "priya, on a.txt, line 2" } }, words(in: v))
        press("Merge…", v)
        check("merging asks in place", until { words(in: v).contains("Merge #7 into main?") } && !log().contains("pr merge"), words(in: v))
        press("Not yet", v)
        check("and can wait", until { button("Merge…", v) != nil } && !log().contains("pr merge"))
        press("Merge…", v); press("Merge", v)
        check("pinned to the commit on screen, its own way, branch kept", until { log().contains("pr merge 7 --squash --match-head-commit abc123") } && !log().contains("--admin") && !log().contains("--delete-branch"), log())
        check("merged", until { title(v) == "Merged" }, words(in: v))
        page.setVisible(false)
    }
    private static func log() -> String { GitPagesCheck.text(base + "/gh-state", "log") }

    private static func toasts() -> [String] { window.contentView.map { root in all(ToastCard.self, in: root).compactMap { $0.accessibilityLabel() } } ?? [] }
    private static func toastPress(_ t: String) -> Bool {
        guard let root = window.contentView else { return false }
        // A new toast ignores clicks for half a second.
        _ = until(0.7) { false }
        guard let b = all(MButton.self, in: root).last(where: { b in b.title == t && b.superviews.contains { "\(type(of: $0))".contains("Toast") } }) else { return false }
        b.perform()
        return true
    }

    private static let ghStub = """
    #!/bin/sh
    # stand-in for gh: one pull request, #7, that exists once "pr create" was called
    echo "$@" >> "$GH_STATE/log"
    case "$1 $2" in
    "pr create") cat > "$GH_STATE/body"; echo open > "$GH_STATE/pr"; echo "https://github.com/example/thing/pull/7" ;;
    "pr merge") echo merged > "$GH_STATE/pr" ;;
    "pr view") [ -f "$GH_STATE/pr" ] || { echo "no pull requests found for branch" >&2; exit 1; }
      s=OPEN; grep -q merged "$GH_STATE/pr" && s=MERGED
      echo "{\\"number\\":7,\\"title\\":\\"Say hello twice\\",\\"state\\":\\"$s\\",\\"isDraft\\":false,\\"url\\":\\"https://github.com/example/thing/pull/7\\",\\"headRefName\\":\\"feat/x\\",\\"headRefOid\\":\\"abc123\\",\\"baseRefName\\":\\"main\\",\\"mergeable\\":\\"MERGEABLE\\",\\"mergeStateStatus\\":\\"UNSTABLE\\",\\"reviewDecision\\":\\"\\",\\"reviewRequests\\":[{\\"login\\":\\"priya\\"}],\\"statusCheckRollup\\":[],\\"reviews\\":[],\\"author\\":{\\"login\\":\\"me\\"},\\"body\\":\\"Hello **twice**.\\",\\"createdAt\\":\\"2026-12-25T10:00:00Z\\",\\"latestReviews\\":[{\\"author\\":{\\"login\\":\\"tomas\\"},\\"state\\":\\"APPROVED\\"}]}" ;;
    "pr checks") echo '[{"name":"Browser tests","state":"FAILURE","bucket":"fail","link":"https://github.com/example/thing/actions/runs/11/job/22","workflow":"CI","description":"","startedAt":"2026-12-25T10:00:00Z","completedAt":"2026-12-25T10:02:40Z"},{"name":"Build","state":"SUCCESS","bucket":"pass","link":"","workflow":"CI","description":"","startedAt":"2026-12-25T10:00:00Z","completedAt":"2026-12-25T10:00:48Z"}]'; exit 1 ;;
    "run view") printf 'Browser tests\\tRun\\t2026-12-25T10:02:00.0Z Expected 12\\nBrowser tests\\tRun\\t2026-12-25T10:02:00.0Z Received 11\\n' ;;
    "api graphql") echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[{"isResolved":false,"isOutdated":false,"path":"a.txt","line":2,"originalLine":2,"comments":{"nodes":[{"author":{"login":"priya"},"body":"Why 2?"}]}},{"isResolved":true,"isOutdated":false,"path":"a.txt","line":1,"originalLine":1,"comments":{"nodes":[{"author":{"login":"priya"},"body":"Done"}]}}]},"reviews":{"nodes":[]}}}}}' ;;
    "repo view") echo '{"mergeCommitAllowed":true,"squashMergeAllowed":true,"rebaseMergeAllowed":false,"viewerDefaultMergeMethod":"SQUASH"}' ;;
    *) exit 1 ;;
    esac

    """
}
private extension NSView { var superviews: [NSView] { superview.map { [$0] + $0.superviews } ?? [] } }
#endif
