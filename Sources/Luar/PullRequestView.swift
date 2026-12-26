import AppKit

// The Pull request page of the side panel in the new look (docs/redesign/prototype/app.js `VIEW.pr`): nothing to share
// yet, the text being written, and the pull request itself with its checks, comments and merge. The watching is PRWatch's
// (GitPRPage.swift), as are the rules:
//
// - Nothing goes out without a click: pushing and opening it is one button, merging asks in place first. Merging is
//   pinned to the commit the person saw, uses only the ways the repository allows and never deletes the branch.
// - Fix CI and Address comments put words into Claude's prompt; the person sends them.

@MainActor final class PullRequestView: SidePanelPage {
    let pageId = "pr", title = "Pull request", symbolName = "pull-request"
    let page = PRBoard()
    var view: NSView { page }
    /// "Pull request…" was pressed on the Changes page of this session: start writing as soon as this page is there.
    static var wantsDraft: UUID?

    private var context = SidePanelContext(isClaude: false)
    private var visible = false
    private var root: String?, rootFor: String?, notRepo = false, resolving = false, waits: GitTrust.Wait?
    private var key: PRWatch.Key?, snap: PRWatch.Snapshot?
    /// The branch, once it is known that it has no pull request: what there would be to share.
    private var ground: (key: PRWatch.Key, ship: ShipFacts, base: Git.BaseRef?, changes: Int)?
    private var groundWanted: PRWatch.Key?
    private var threads: [PRThread] = [], threadsKey: String?, threadsLoading = false
    private var logs: [String: String] = [:], open: Set<String> = [], reading: Set<String> = []
    /// Comments whose words are in Claude's prompt already.
    private var given: Set<String> = []
    private var merging: (methods: [PRWork.Method], chosen: Int)?
    private var busy: String?
    private var desk: PRDesk { PRDesk.of(key, tab: context.tabId) }

    init() {
        GitStatusCenter.shared.observe(self) { [weak self] in self?.branchMaybeChanged() }
        GitTrust.observe(self) { [weak self] free in
            guard let self, self.waits != nil, let c = self.context.cwd, free.contains(c) else { return }
            self.waits = nil; self.notRepo = false; self.rootFor = nil
            if self.visible { self.resolve() }
        }
        page.onTitle = { [weak self] t in self?.desk.title = t; self?.desk.typed = true }
        page.onBody = { [weak self] t in self?.desk.body = t; self?.desk.typed = true }
        page.onSubmit = { [weak self] in self?.create() }
        page.onCancel = { [weak self] in self?.leaveDraft() }
    }

    // MARK: SidePanelPage

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        if v { resolve(); subscribe(); draw(); return }
        // Still the panel's page with the panel closed: watch slowly. Switched away: stop.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.visible else { return }
                if self.view.superview != nil { PRWatch.shared.setFast(self, false) } else { PRWatch.shared.unsubscribe(self) }
            }
        }
    }
    func setContext(_ c: SidePanelContext) {
        let old = context
        context = c
        if old.tabId != c.tabId || old.cwd != c.cwd { merging = nil; given = [] }     // asked in the other session, put into its prompt
        if old.cwd != c.cwd {
            root = nil; rootFor = nil; notRepo = false
            if visible { resolve(); draw() }
        } else if old.tabId != c.tabId || old.isClaude != c.isClaude || old.session?.status != c.session?.status || old.mustWait != c.mustWait { draw() }
    }

    // MARK: Which pull request

    private func resolve() {
        guard let cwd = context.cwd else { setKey(nil); return }
        if rootFor == cwd, root != nil || notRepo { branchMaybeChanged(); return }
        guard !resolving else { return }
        resolving = true
        Git.background({ (Git.repo(containing: cwd)?.root, GitTrust.wait(cwd)) }) { [weak self] r, waits in
            guard let self else { return }
            self.resolving = false
            guard self.context.cwd == cwd else { self.resolve(); return }
            self.rootFor = cwd; self.root = r; self.notRepo = r == nil; self.waits = waits
            self.branchMaybeChanged()
        }
    }
    private func branchMaybeChanged() {
        guard visible else { return }
        guard let root, let cwd = context.cwd else { if notRepo || context.cwd == nil { setKey(nil) }; return }
        if let state = GitStatusCenter.shared.state(forCwd: cwd) {
            setKey(state.head.branch.map { PRWatch.Key(root: root, branch: $0) })
            // Claude made one meanwhile: everybody else knows already
            if state.pr != nil, let key, snap?.status == .noPullRequest { PRWatch.shared.refresh(key) }
            return
        }
        Git.background({ Git.run(["symbolic-ref", "--short", "-q", "HEAD"], in: root, timeout: 5).text.trimmingCharacters(in: .whitespacesAndNewlines) }) { [weak self] b in
            guard let self, self.root == root else { return }
            self.setKey(b.isEmpty ? nil : PRWatch.Key(root: root, branch: b))
        }
    }
    private func setKey(_ k: PRWatch.Key?) {
        guard k != key else { lookAround(); draw(); return }
        key = k
        snap = k.flatMap { PRWatch.shared.snapshot($0) }
        threads = []; threadsKey = nil; logs = [:]; open = []; given = []; merging = nil; ground = nil; groundWanted = nil
        subscribe()
        draw()
    }
    private func subscribe() {
        guard visible, let key else { PRWatch.shared.unsubscribe(self); return }
        PRWatch.shared.subscribe(self, key: key, fast: true) { [weak self] s in self?.landed(s) }
    }
    private func landed(_ s: PRWatch.Snapshot) {
        if s.detail?.headOid != snap?.detail?.headOid { merging = nil; logs = [:]; open = []; given = [] }    // about another commit: the same check can fail again
        snap = s
        if let d = s.detail, visible {
            let k = "\(d.number)-\(d.reviews)"
            if k != threadsKey { loadThreads(d, k) }
        }
        lookAround()
        draw()
    }
    private func refresh() {
        // what stood there said that nothing was known: it is asked from the start
        if snap?.detail == nil { snap = nil; shownPlace = "" }
        guard let key else { rootFor = nil; resolve(); draw(); return }
        threadsKey = nil; ground = nil
        PRWatch.shared.refresh(key)
        draw()
    }
    private func loadThreads(_ d: PRDetail, _ k: String) {
        guard !threadsLoading, let root = key?.root else { return }
        threadsLoading = true
        Git.background({ PRWork.threads(d, root: root) }) { [weak self] list in
            guard let self else { return }
            self.threadsLoading = false
            guard self.snap?.detail?.number == d.number else { return }
            if let list { self.threads = list; self.threadsKey = k }
            self.draw()
        }
    }
    /// No pull request: is there something to make one from?
    private func lookAround() {
        guard visible, let key, snap?.status == .noPullRequest, groundWanted != key || ground == nil else { return }
        let changes = context.cwd.flatMap { GitStatusCenter.shared.state(forCwd: $0)?.head.changes } ?? 0
        guard groundWanted != key else { return }
        groundWanted = key
        Git.background({ (ShipFacts.read(root: key.root, lookForPR: false), Git.baseRef(root: key.root)) }) { [weak self] f, base in
            guard let self, self.key == key else { return }
            self.groundWanted = nil
            self.ground = (key, f, base, changes)
            if let t = Self.wantsDraft, t == self.context.tabId { Self.wantsDraft = nil; self.write() }
            self.draw()
        }
    }

    // MARK: The scene

    /// Also while the pull request it knows (`key`) is still the one of the folder before.
    private var why: String? { rootFor != context.cwd ? "Looking at this session’s folder" : context.mustWait ?? busy }
    private var canAsk: Bool { context.core != nil && context.isClaude && context.session?.status != .exited }
    private func openChecks() -> [PRCheck] { snap?.checks ?? [] }

    // MARK: While it waits

    private lazy var waiting = Waiting { [weak self] in self?.draw() }
    /// The same for what is known from before, while GitHub is asked again.
    private lazy var looking = Waiting { [weak self] in self?.draw() }

    /// Never an empty page: what is waited for, and after a while that it takes long.
    private func waits(_ stage: Waiting.Stage) -> PRScene? {
        guard stage != .moment else { return nil }
        let long = stage == .long, meanwhile = "You can go on elsewhere meanwhile; the answer stands here when you come back."
        guard let key else { return .empty(.scene("waiting"), title: long ? "This takes longer than usual" : "Looking at the folder", text: long ? "The Mac may be busy. " + meanwhile : "Which repository and branch it is on.", button: nil) }
        if snap?.status == .noPullRequest { return .empty(.scene("waiting"), title: long ? "This takes longer than usual" : "Looking at the branch", text: long ? "The Mac may be busy. " + meanwhile : "What there is on \(key.branch) to share.", button: nil) }
        let stop = ChangesScene.Button(word: "Stop asking", run: { PRWatch.shared.stop(key) }, isQuiet: true)
        if snap?.tooSlow == true { return .empty(.scene("waiting"), title: "GitHub is slow to answer", text: "It is asked once more, with more time. " + meanwhile, button: stop) }
        return long ? .empty(.scene("waiting"), title: "GitHub is slow to answer", text: meanwhile, button: stop)
            : .empty(.scene("waiting"), title: "Asking GitHub", text: "For the pull request of \(key.branch).", button: nil)
    }

    private var shownPlace = ""
    private func draw() {
        guard visible else { return }
        // Another project's or branch's pull request doesn't stay up while this one's is asked for: its buttons would act here.
        let place = "\(context.cwd ?? "")|\(key.map { "\($0.root)|\($0.branch)" } ?? "")"
        if let key, snap?.detail != nil, PRWatch.shared.isAsking(key) { looking.begins(place) } else { looking.ends() }
        if let s = scene() { waiting.ends(); shownPlace = place; page.column.isHidden = false; page.show(s); return }
        // the same place read once more: what stands there stays
        guard place != shownPlace else { return }
        waiting.begins(place)
        if let s = waits(waiting.stage) { page.column.isHidden = false; page.show(s) } else { page.column.isHidden = true }
    }

    private func scene() -> PRScene? {
        func empty(_ art: MEmptyArt, _ t: String, _ text: String, _ b: ChangesScene.Button? = nil) -> PRScene { .empty(art, title: t, text: text, button: b) }
        let again = ChangesScene.Button(word: "Look again", run: { [weak self] in self?.refresh() })
        guard context.cwd != nil else { return empty(.scene("no-projects"), "No folder", "This session has no folder to look into.") }
        if notRepo, let w = waits, let cwd = context.cwd { return empty(.scene("git-waits"), w.title, w.text, .init(word: GitTrust.Wait.button, run: { Git.background({ GitTrust.allow(cwd, w) }) {} })) }
        if notRepo { return empty(.scene("no-history"), "No history here", "Pull requests show here for projects that are kept on GitHub.") }
        guard root != nil else { return nil }
        guard let key else { return empty(.scene("off-branch"), "Not on a branch", "Go to a branch to see its pull request.") }
        guard let snap else { return nil }
        switch snap.status {
        case .loading: return nil
        case .failed where snap.stopped && snap.detail == nil: return empty(.scene("waiting"), "Not asked", "You stopped it before GitHub answered.", again)
        case .noRemote: return empty(.scene("only-here"), "Only on this Mac", "This repository has nowhere to be pushed to, so it has no pull requests.")
        case .notGitHub: return empty(.scene("elsewhere"), "Not on GitHub", "\(AppName.shown) reads pull requests from GitHub, and this repository is kept somewhere else.")
        case .ghMissing: return empty(.scene("missing-tool"), "GitHub’s tool isn’t installed", "\(AppName.shown) reads pull requests with gh. Install it, run gh auth login, then look again.",
                                      .init(word: "Get it", run: { if let u = URL(string: "https://cli.github.com") { OpenRouter.open(.web(u)) } }))
        case .signedOut: return empty(.scene("signed-out"), "Not signed in to GitHub", "Run gh auth login in a shell, then look again.", again)
        case .failed(let why) where snap.detail == nil:
            return empty(.scene("something-broke"), "GitHub didn’t answer", snap.tooSlow ? "It was asked twice and took too long both times. It is asked again by itself." : why, again)
        case .noPullRequest: return nothingYet(key)
        case .ok, .failed: break
        }
        return snap.detail.map { .open(board($0, snap)) }
    }

    private func nothingYet(_ k: PRWatch.Key) -> PRScene? {
        guard let g = ground, g.key == k else { return nil }
        let d = desk
        if d.isOpen {
            var b: [ActRow.Part] = []
            if let busy { b = [.words(busy), .button("Stop", .ghost) { [weak self] _ in self?.desk.task?.cancel() }] } else {
                b = [.button(g.ship.ahead > 0 || !g.ship.isThere ? "Push and create" : "Create pull request", .primary, why: context.mustWait) { [weak self] _ in self?.create() },
                     .pick(d.asDraft ? "As a draft" : "Ready for review") { [weak self] v in self?.pickKind(v) }]
                if context.mustWait != nil { b.append(.words("Claude is still editing")) }
                b += [.space, .button("Cancel", .ghost) { [weak self] _ in self?.leaveDraft() }]
            }
            var said: ChangesScene.Said?
            if busy == nil, ShipClaude.installed {
                said = d.isDrafting ? .init(text: "Claude is reading the commits", link: .init(word: "Write it yourself", run: { [weak self] in self?.desk.stopDraft(); self?.draw() }))
                    : .init(text: d.trouble ?? "", link: .init(word: d.body.isEmpty ? "Let Claude write it" : "Write it again", run: { [weak self] in self?.draft() }))
            } else if let t = d.trouble { said = .init(text: t) }
            return .writing(title: d.title, body: d.body, from: k.branch, to: g.ship.defaultBranch ?? Self.short(g.base?.name) ?? "main", waiting: d.isDrafting, can: busy == nil, said: said, buttons: b)
        }
        let text: String, button: ChangesScene.Button?
        if g.ship.isMainline { text = "You are on \(k.branch) itself. Work on a branch of its own can be shared from here."; button = nil }
        else if (g.base?.ahead ?? 0) > 0 {
            text = "Share \(k.branch) when you are happy with it. You can read and change the text first."
            button = .init(word: "Write a pull request", run: { [weak self] in self?.write(); self?.draw() })
        } else if g.changes > 0 {
            text = "Commit your changes first, then share them from here."
            button = .init(word: "Go to Changes", run: { MainWindowController.existing?.openPanelPage("diff") })
        } else { text = "There is nothing on this branch to share yet."; button = nil }
        return .empty(.scene("not-shared"), title: "No pull request yet", text: text, button: button)
    }
    private static func short(_ s: String?) -> String? { s.map { $0.hasPrefix("origin/") ? String($0.dropFirst(7)) : $0 } }

    private func board(_ d: PRDetail, _ snap: PRWatch.Snapshot) -> PRScene.Board {
        let checks = snap.checks, failed = checks.filter(\.failed), pending = checks.filter(\.pending)
        var b = PRScene.Board(verdict: Self.verdict(d, checks), title: d.title, number: d.number,
                              when: d.createdAt.map { GitWords.ago($0) } ?? "", from: d.headRef, to: d.baseRef, body: d.body)
        if case .failed = snap.status { b.said = .init(text: "GitHub didn’t answer just now, so this may be old.", link: .init(word: "Look again", run: { [weak self] in self?.refresh() })) }
        if looking.stage != .moment { b.said = .init(text: looking.stage == .long ? "Looking again. GitHub is slow to answer." : "Looking again") }
        b.onRefresh = { [weak self] in self?.refresh() }
        b.failed = failed.map { c in
            let isOpen = open.contains(c.id)
            var acts: [ActRow.Part] = []
            if canAsk, d.isOpen { acts.append(.button(given.contains("ci " + c.id) ? "In Claude’s prompt" : "Fix CI", .primary, why: given.contains("ci " + c.id) ? "Send it when you are ready" : nil, small: true) { [weak self] _ in self?.fixCI([c]) }) }
            if let u = c.link { acts.append(.button("All of it on GitHub", .ghost, small: true) { _ in OpenRouter.open(.web(u)) }) }
            return .init(id: c.id, name: c.name, note: c.brief, isOpen: isOpen, log: (logs[c.id] ?? (reading.contains(c.id) ? "Reading the log…" : "There is no log to show here.")).components(separatedBy: "\n").suffix(24).map { $0 },
                         buttons: acts, onClick: { [weak self] in self?.toggleLog(c) })
        }
        if failed.count > 1, canAsk, d.isOpen { b.fixAll = [.button("Fix all \(failed.count)", .secondary, small: true) { [weak self] _ in self?.fixCI(failed) }] }
        // Merging, or why not.
        if d.isOpen {
            let ahead = context.cwd.flatMap { GitStatusCenter.shared.state(forCwd: $0)?.head.ahead } ?? 0
            if let m = merging {
                var facts: [String] = []
                if !failed.isEmpty { facts.append("\(GitWords.number(failed.count, "check")) failed") } else if !pending.isEmpty { facts.append("\(GitWords.number(pending.count, "check")) still running") } else if !checks.isEmpty { facts.append("All checks passed") }
                if d.pr.changesRequested { facts.append("changes are wanted") } else if d.pr.approved { facts.append("approved") }
                b.asks = (facts.isEmpty ? "" : facts.joined(separator: ", ").capitalizedFirst + ". ") + "The branch stays. This can’t be taken back from here."
                b.buttons = [.strong("Merge #\(d.number) into \(d.baseRef)?"), .space]
                if m.methods.count > 1 { b.buttons.append(.pick(m.methods[m.chosen].title) { [weak self] v in self?.pickMethod(v) }) }
                b.buttons += [.button("Merge", .primary, why: why) { [weak self] _ in self?.merge(d) }, .button("Not yet", .ghost) { [weak self] _ in self?.merging = nil; self?.draw() }]
            } else {
                let no = why ?? (d.pr.state == .draft ? "It is still a draft" : d.canMerge ? nil : "Settle what disagrees with \(d.baseRef) first")
                b.buttons = [.button("Merge…", failed.isEmpty && pending.isEmpty && no == nil ? .primary : .secondary, why: no) { [weak self] _ in self?.askMerge(d) }]
                if ahead > 0 { b.buttons.append(.button("Push \(ahead)", .secondary, why: why) { [weak self] _ in GitPages.commit(self?.context.tabId, .push) }) }
                if let w = busy ?? context.mustWait.map({ _ in "Claude is still editing" }) ?? (d.pr.state == .draft ? no : nil) ?? pending.first.map({ "Waiting for \($0.name.lowercasedFirst)" }) { b.buttons.append(.words(w)) }
                b.buttons += [.space, .button("Open on GitHub", .secondary) { _ in if let u = d.url { OpenRouter.open(.web(u)) } }]
            }
        } else { b.buttons = [.button("Open on GitHub", .secondary) { _ in if let u = d.url { OpenRouter.open(.web(u)) } }] }
        // Comments
        let talk = threads.filter { !$0.resolved && $0.path != nil } + threads.filter { $0.path == nil && $0.reviewState != "APPROVED" }
        b.threads = talk.map { t in
            let first = t.comments.first, id = t.place + (first?.body ?? ""), replies = t.comments.count - 1
            var who = first?.author ?? "Someone"
            if let p = t.path { who += ", on \((p as NSString).lastPathComponent)" + (t.line.map { ", line \($0)" } ?? "") }
            if replies > 0 { who += replies == 1 ? ", 1 reply" : ", \(replies) replies" }
            if t.outdated { who += ", on older lines" }
            var acts: [ActRow.Part] = []
            if canAsk, d.isOpen { acts = given.contains(id) ? [.words("In Claude’s prompt")] : [.button("Address this", .secondary, small: true) { [weak self] _ in self?.address([t], d, ids: [id]) }] }
            return .init(text: (first?.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines), who: who, buttons: acts, onPlace: t.path == nil ? nil : { [weak self] in self?.openFile(t) })
        }
        let left = talk.filter { !given.contains($0.place + ($0.comments.first?.body ?? "")) }
        if left.count > 1, canAsk, d.isOpen {
            b.addressAll = .init(word: "Address all \(left.count)", run: { [weak self] in self?.address(left, d, ids: left.map { $0.place + ($0.comments.first?.body ?? "") }) })
        }
        let done = threads.filter(\.resolved).count
        if done > 0 { b.settled = GitWords.number(done, "comment") + " settled" }
        b.checks = checks.filter { !$0.failed }.map { c in (c.bucket == "pass" ? .done : c.pending ? .working : .idle, c.name, c.brief, c.link.map { u in { OpenRouter.open(.web(u)) } }) }
        if checks.isEmpty { b.noChecks = snap.checksLoaded ? "This project has none" : "Looking" }
        if d.isOpen {
            let clash = d.mergeable == "CONFLICTING" || d.mergeState == "DIRTY"
            if clash { b.checks.append((.failed, "Disagrees with \(d.baseRef)", "", nil)) }
            else if d.mergeState == "BEHIND" { b.checks.append((.idle, "Behind \(d.baseRef)", "", nil)) }
            else if d.mergeState != "UNKNOWN" { b.checks.append((.done, "Fits onto \(d.baseRef)", "", nil)) }
        }
        b.reviewers = d.reviewers.map { r in
            switch r.said {
            case .asked: return (.idle, r.name, "Asked", nil)
            case .approved: return (.done, r.name, "Approved", nil)
            case .wantsChanges: return (.idle, r.name, "Wants changes", nil)
            case .commented: return (.idle, r.name, "Commented", nil)
            }
        }
        return b
    }
    static func verdict(_ d: PRDetail, _ checks: [PRCheck]) -> String {
        switch d.pr.state {
        case .merged: return "Merged"
        case .closed: return "Closed without merging"
        case .open, .draft: break
        }
        let failed = checks.filter(\.failed).count
        if d.mergeable == "CONFLICTING" || d.mergeState == "DIRTY" { return "Disagrees with \(d.baseRef)" }
        if failed > 0 { return GitWords.count(failed, "check") + " failed" }
        if checks.contains(where: \.pending) { return "Checks are running" }
        if d.pr.state == .draft { return "Still a draft" }
        if d.pr.changesRequested { return "Changes are wanted" }
        if d.mergeState == "BEHIND" { return "Behind \(d.baseRef)" }
        if d.pr.approved || ["CLEAN", "HAS_HOOKS", "UNSTABLE"].contains(d.mergeState) { return "Ready to merge" }
        return d.pr.reviewRequested || d.mergeState == "BLOCKED" ? "Waiting for review" : "Open"
    }

    // MARK: Logs, comments, Claude

    private func toggleLog(_ c: PRCheck) {
        if open.remove(c.id) == nil { open.insert(c.id); readLog(c) { [weak self] in self?.draw() } }
        draw()
    }
    private func readLog(_ c: PRCheck, then: @escaping () -> Void) {
        guard logs[c.id] == nil, !reading.contains(c.id), let root = key?.root, c.runAndJob != nil else { then(); return }
        reading.insert(c.id)
        Git.background({ PRWork.log(c, root: root) }) { [weak self] text in
            self?.reading.remove(c.id)
            if let text { self?.logs[c.id] = text }
            then()
        }
    }
    /// The names of the checks and the ends of their logs (three at most) go into the prompt.
    private func fixCI(_ list: [PRCheck]) {
        guard canAsk, let d = snap?.detail else { return }
        let some = Array(list.prefix(3)), group = DispatchGroup()
        for c in some where logs[c.id] == nil { group.enter(); readLog(c) { group.leave() } }
        group.notify(queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.snap?.detail?.number == d.number else { return }
                let failing = list.map { c -> (check: PRCheck, log: String?) in (c, some.contains(c) ? self.logs[c.id].map { PRCheck.cleanLog($0, maxLines: 60, maxChars: 4_000) } : nil) }
                if self.paste(PRPrompts.fixCI(number: d.number, failing: failing)) { list.forEach { self.given.insert("ci " + $0.id) } }
                self.draw()
            }
        }
    }
    private func address(_ t: [PRThread], _ d: PRDetail, ids: [String]) {
        if paste(PRPrompts.address(number: d.number, threads: t)) { given.formUnion(ids) }
        draw()
    }
    private func paste(_ words: String) -> Bool {
        guard canAsk, let core = context.core else { return false }
        core.paste(words)
        MFocus.backToTerminal(from: page)
        Toasts.show(Toast("In Claude’s prompt", "Send it when you are ready.", lead: .icon("terminal")), in: page.window)
        return true
    }
    private func openFile(_ t: PRThread) {
        guard let root = key?.root, let p = t.path else { return }
        OpenRouter.open(.file(URL(fileURLWithPath: root).appendingPathComponent(p), line: t.line))
    }

    // MARK: Merging

    private func askMerge(_ d: PRDetail) {
        guard why == nil, d.canMerge, let root = key?.root else { return }
        busy = "One moment"; draw()
        Git.background({ PRWork.methods(root: root) }) { [weak self] m in
            guard let self else { return }
            self.busy = nil
            if self.snap?.detail?.headOid == d.headOid, !m.isEmpty { self.merging = (m, m.count - 1) }
            self.draw()
        }
    }
    private func pickMethod(_ v: NSView) {
        guard let m = merging else { return }
        MMenu(m.methods.enumerated().map { i, x in .row(MMenuRow(x.title, checked: i == m.chosen) { [weak self] in self?.merging?.chosen = i; self?.draw() }) }).present(from: v)
    }
    private func merge(_ d: PRDetail) {
        guard why == nil, let m = merging, let key, snap?.detail?.headOid == d.headOid else { return }
        merging = nil; busy = "Merging"; draw()
        let root = key.root, folder = rootFor ?? root     // the one on screen; the session's own folder may be the next one's already
        Git.background({ PRWork.merge(d, flag: m.methods[m.chosen].flag, root: root) }) { [weak self] out in
            PRWatch.shared.refresh(key)
            GitStatusCenter.shared.refresh(cwd: folder)
            guard let self else { return }
            self.busy = nil
            self.draw()
            if out.ok { Toasts.show(Toast("Merged #\(d.number)", d.title, lead: .icon("check")), in: self.page.window) }
            else { Toasts.failed("It wasn’t merged", ProcRunner.reason(out, fallback: "GitHub refused it."), in: self.page.window) }
        }
    }

    // MARK: Writing one

    private func write() {
        guard let g = ground, !g.ship.isMainline, (g.base?.ahead ?? 0) > 0 else { return }
        let d = desk
        d.isOpen = true
        if d.title.isEmpty, d.body.isEmpty { draft() }
        page.wantsField = true
    }
    private func draft() {
        guard ShipClaude.installed, let g = ground, g.key == key else { return }
        let root = g.key.root, base = g.ship.baseRef ?? g.base?.name, account = context.account
        desk.draft({ PRWork.draft(root: root, base: base, account: account, task: $0) }) { [weak self] in self?.draw() }
        draw()
    }
    private func leaveDraft() {
        guard busy == nil else { return }
        desk.stopDraft(); desk.isOpen = false; desk.trouble = nil
        MFocus.leaving(page)
        draw()
    }
    private func pickKind(_ v: NSView) {
        let d = desk
        MMenu([.row(MMenuRow("Ready for review", checked: !d.asDraft) { [weak self] in d.asDraft = false; self?.draw() }), .row(MMenuRow("As a draft", checked: d.asDraft) { [weak self] in d.asDraft = true; self?.draw() })]).present(from: v)
    }
    /// Pushes what isn't there yet, then opens it.
    private func create() {
        let d = desk
        guard why == nil, d.isOpen, let g = ground, let key, g.key == key, !g.ship.isMainline else { return }
        let root = key.root, ship = g.ship
        let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines), body = d.body, asDraft = d.asDraft, base = g.ship.defaultBranch, folder = context.cwd ?? root, tab = context.tabId
        guard !title.isEmpty else { d.trouble = d.isDrafting ? "Claude is still writing. Wait a moment, or give it a title yourself." : "Give it a title first."; draw(); return }
        d.stopDraft(); d.trouble = nil
        let task = ShipTask(), pushes = g.ship.ahead > 0 || !g.ship.isThere
        d.task = task; busy = pushes ? "Pushing and creating" : "Creating"; draw()
        Git.background({ () -> (String?, URL?) in
            if pushes, let why = ChangesWork.push(root: root, to: ship, task: task) { return (why, nil) }
            if task.isCancelled { return ("Stopped. The commits are pushed, the pull request isn’t open.", nil) }
            let out = PRWork.create(root: root, ship: ship, branch: key.branch, base: base, title: title, body: body, draft: asDraft, task: task)
            if out.ok { return (nil, PRWork.made(out)) }
            return (GitHub.isSignedOut(out) ? "You are not signed in to GitHub. Run gh auth login in a shell, then try again." : task.isCancelled ? "Stopped." : "GitHub didn’t take it: " + ProcRunner.reason(out, fallback: "gh pr create failed."), nil)
        }) { [weak self] why, url in
            GitStatusCenter.shared.refresh(cwd: folder)
            d.task = nil
            if let why { d.trouble = why } else {
                d.reset()
                if let n = url.flatMap({ Int($0.lastPathComponent) }) { PRWatch.shared.track(root: root, branch: key.branch, number: n, tab: tab) }
            }
            guard let self else { return }
            self.busy = nil
            if why == nil { MFocus.leaving(self.page); Toasts.show(Toast("Pull request opened", title, lead: .icon("pull-request")), in: self.page.window); PRWatch.shared.refresh(key) } else { self.ground = nil; self.lookAround() }
            self.draw()
        }
    }
}

/// The text of a pull request that isn't open yet. It outlives the page.
@MainActor final class PRDesk {
    private static var all: [String: PRDesk] = [:]
    static func of(_ k: PRWatch.Key?, tab: UUID?) -> PRDesk {
        let id = "\(tab?.uuidString ?? "-")|\(k?.root ?? "-")|\(k?.branch ?? "-")"
        if let d = all[id] { return d }
        if all.count > 40 { all = all.filter { $0.value.isOpen || $0.value.task != nil } }
        let d = PRDesk(); all[id] = d
        return d
    }
    var isOpen = false, title = "", body = "", typed = false, asDraft = false
    var trouble: String?
    var task: ShipTask?
    private var drafting: ShipTask?
    var isDrafting: Bool { drafting != nil }
    func reset() { stopDraft(); isOpen = false; title = ""; body = ""; typed = false; asDraft = false; trouble = nil }
    func stopDraft() { drafting?.cancel(); drafting = nil }
    func draft(_ work: @escaping (ShipTask) -> ShipClaude.Draft, then: @escaping () -> Void) {
        stopDraft()
        let t = ShipTask()
        drafting = t; typed = false; trouble = nil
        Git.background({ work(t) }) { [weak self] r in
            guard let self, self.drafting === t else { return }
            self.drafting = nil
            switch r {
            case .text(let s): if self.isOpen, !self.typed { (self.title, self.body) = ShipDraft.splitPR(s) }
            case .failed(let why): self.trouble = "Claude couldn’t write it: \(why)"
            case .stopped: break
            }
            then()
        }
    }
}

extension PRCheck {
    /// For the row's end: how long it took, or how it stands.
    var brief: String {
        guard bucket == "pass" || bucket == "fail" else { return label }
        guard let s = startedAt, let e = completedAt, e > s else { return bucket == "pass" ? "Passed" : "Failed" }
        let t = Int(e.timeIntervalSince(s))
        return t < 60 ? "\(t)s" : t < 3600 ? "\(t / 60)m \(t % 60)s" : "\(t / 3600)h \(t / 60 % 60)m"
    }
}
private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
    var lowercasedFirst: String { count > 1 && self[index(after: startIndex)].isUppercase ? self : prefix(1).lowercased() + dropFirst() }
}

// MARK: - How it looks

enum PRScene {
    typealias Line = (sign: SignState, name: String, end: String, run: (() -> Void)?)
    struct Failed { var id: String, name: String, note: String, isOpen: Bool, log: [String], buttons: [ActRow.Part], onClick: () -> Void }
    struct Thread { var text: String, who: String, buttons: [ActRow.Part], onPlace: (() -> Void)? }
    struct Board {
        var verdict: String, title: String, number: Int, when: String, from: String, to: String, body: String
        var said: ChangesScene.Said? = nil
        var failed: [Failed] = [], fixAll: [ActRow.Part] = []
        var asks: String? = nil
        var buttons: [ActRow.Part] = []
        var threads: [Thread] = [], addressAll: ChangesScene.Button? = nil, settled: String? = nil
        var checks: [Line] = [], noChecks: String? = nil
        var reviewers: [Line] = []
        var onRefresh: (() -> Void)? = nil
    }
    case empty(MEmptyArt, title: String, text: String, button: ChangesScene.Button?)
    case writing(title: String, body: String, from: String, to: String, waiting: Bool, can: Bool, said: ChangesScene.Said?, buttons: [ActRow.Part])
    case open(Board)
}

@MainActor final class PRBoard: NSView {
    var onTitle: ((String) -> Void)?, onBody: ((String) -> Void)?, onSubmit: (() -> Void)?, onCancel: (() -> Void)?
    /// Put the caret into the title once the form is there.
    var wantsField = false
    let column = PanelColumn()
    private let main = GapStack(), side = GapStack(), pair = TwoColumns()
    private let verdict = MWords("", font: DT.verdict(), maxWidth: 300, balanced: true), title = MWords("", font: DT.font(.body), color: DT.ink2, maxWidth: 300)
    private let meta = Meta(), acts = ActRow(), ask = MWords("", font: DT.font(.footnote), color: DT.ink3, maxWidth: 300), prose = Prose()
    private let field = MTitleField("Title"), area = MWritingArea("What it does, and why")
    private var scene: PRScene?
    private var wide = false, isWriting = false
    private var kept: [String: NSView] = [:]
    private var emptyKey = "", emptyView: MEmptyState?

    init() {
        super.init(frame: .zero)
        addSubview(column)
        area.maxHeight = 420
        acts.hangs = true
        field.onChange = { [weak self] t in self?.onTitle?(t) }
        field.onSubmit = { [weak self] in if let s = self { s.window?.makeFirstResponder(s.area.text) } }
        area.text.onChange = { [weak self] t in self?.area.invalidateIntrinsicContentSize(); self?.column.again(); self?.onBody?(t) }
        area.text.onCancel = { [weak self] in self?.onCancel?(); return true }
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        if (s.width >= 700) != wide { wide.toggle(); if let scene { show(scene) } }
        column.frame = bounds
    }
    override func layout() { super.layout(); column.frame = bounds }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if isWriting, e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, e.keyCode == 36 || e.keyCode == 76,
           let r = window?.firstResponder as? NSView, r.isDescendant(of: self) { onSubmit?(); return true }
        return super.performKeyEquivalent(with: e)
    }

    func show(_ s: PRScene) {
        scene = s
        isWriting = false
        switch s {
        case .empty(let art, let t, let text, let b):
            let k = "\(art)" + t + text + (b?.word ?? "")
            if k != emptyKey || emptyView == nil {
                emptyKey = k
                let run = b?.run
                emptyView = MEmptyState(art: art, title: t, message: text, button: b.map { x in MButton(x.word, style: x.isQuiet ? .secondary : .primary) { run?() } })
            }
            main.set([])
            column.measure = nil
            column.set([], empty: emptyView)
        case .writing(let t, let body, let from, let to, let waiting, let can, let said, let buttons):
            isWriting = true
            if field.stringValue != t { field.stringValue = t }
            if area.text.words != body { area.text.words = body; area.invalidateIntrinsicContentSize() }
            area.text.placeholder = waiting ? "Claude is writing it…" : "What it does, and why"
            area.isEnabled = can; field.field.isEditable = can
            meta.set(number: nil, when: "", from: from, to: to, refresh: nil)
            var items: [GapStack.Item] = [.init(field), .init(meta, gap: DT.Space.s8), .init(area, gap: DT.Space.s16)]
            if let said { items.append(.init(SmallLine(said.text, link: said.link), gap: DT.Space.s8)) }
            acts.set(buttons)
            items.append(.init(acts, gap: DT.Space.s12))
            main.set(items)
            column.measure = SidePanel.measure
            column.set([.text(main)])
            if wantsField { wantsField = false; window?.makeFirstResponder(field.field) }
        case .open(let b): board(b)
        }
    }

    private func board(_ b: PRScene.Board) {
        verdict.text = b.verdict; title.text = b.title; prose.words = b.body
        meta.set(number: b.number, when: b.when, from: b.from, to: b.to, refresh: b.onRefresh)
        var next: [String: NSView] = [:]
        func keep<V: NSView>(_ k: String, _ make: () -> V) -> V { let v = kept[k] as? V ?? make(); next[k] = v; return v }
        var items: [GapStack.Item] = [.init(verdict), .init(title, gap: DT.Space.s4), .init(meta, gap: DT.Space.s6)]
        if let s = b.said { items.append(.init(SmallLine(s.text, link: s.link), gap: DT.Space.s8)) }
        for (i, f) in b.failed.enumerated() {
            let r = keep("check " + f.id) { MRow(f.name, leading: .view(MSign(.failed))) }
            r.detail = f.note; r.onClick = f.onClick
            let turn = keep("turn " + f.id) { FoldMark() }
            turn.isOpen = f.isOpen
            if r.accessories.first !== turn { r.accessories = [turn] }
            r.toolTip = f.isOpen ? nil : "Show what went wrong"
            r.setAccessibilityExpanded(f.isOpen)
            items.append(.init(r, gap: i == 0 ? DT.Space.s8 : 0, out: DT.Space.s8))
            if f.isOpen {
                let log = keep("log " + f.id) { MCodeBlock([]) }
                if log.lines.map(\.text) != f.log { log.lines = f.log.map { ($0, .plain) } }
                items.append(.init(log, gap: DT.Space.s2))
                if !f.buttons.isEmpty { items.append(.init(keep("acts " + f.id) { ActRow() }.set(f.buttons), gap: DT.Space.s6)) }
            }
        }
        if !b.fixAll.isEmpty { items.append(.init(keep("fixall") { ActRow() }.set(b.fixAll), gap: DT.Space.s4)) }
        if !prose.isEmpty { items.append(.init(prose, gap: DT.Space.s16)) }
        acts.set(b.buttons)
        items.append(.init(acts, gap: b.asks == nil ? DT.Space.s12 : DT.Space.s16))
        if let a = b.asks { ask.text = a; items.append(.init(ask, gap: DT.Space.s4)) }
        if !b.threads.isEmpty || b.settled != nil {
            let h = keep("comments") { MSectionHeader("Comments") }
            h.accessoryInset = DT.Space.s8
            h.accessory = b.addressAll.map { a in MLink(a.word, font: DT.font(.footnote), action: a.run) }
            items.append(.init(h, gap: DT.Space.s24, out: DT.Space.s8))
            for (i, t) in b.threads.enumerated() { items.append(.init(keep("thread \(i) " + t.text) { ThreadView() }.set(t, rule: i > 0), gap: i == 0 ? DT.Space.s4 : 0)) }
            if let s = b.settled { items.append(.init(SmallLine(s), gap: b.threads.isEmpty ? DT.Space.s4 : DT.Space.s8)) }
        }
        main.set(items)

        func lines(_ name: String, _ l: [PRScene.Line], none: String?) -> [GapStack.Item] {
            var out: [GapStack.Item] = [.init(keep("h " + name) { MSectionHeader(name) }, gap: DT.Space.s24, out: DT.Space.s8)]
            for (i, x) in l.enumerated() {
                let r = keep("\(name) \(i) \(x.name) \(x.sign)") { MRow(x.name, leading: .view(MSign(x.sign))) }
                r.detail = x.end.isEmpty ? nil : x.end; r.onClick = x.run
                r.toolTip = x.run == nil ? nil : "Open on GitHub"
                out.append(.init(r, gap: i == 0 ? DT.Space.s4 : 0, out: DT.Space.s8))
            }
            if l.isEmpty, let none { out.append(.init(SmallLine(none), gap: DT.Space.s4)) }
            return out
        }
        var s = lines("Checks", b.checks, none: b.noChecks)
        if let n = b.noChecks, !b.checks.isEmpty, b.failed.isEmpty, b.checks.count == 1 { s.insert(.init(SmallLine("No checks: " + n.lowercased()), gap: DT.Space.s4), at: 1) }
        s += lines("Reviewers", b.reviewers, none: "Nobody asked yet")
        if wide, let f = s.first { s[0] = .init(f.view, gap: 0, out: f.out) }
        side.set(s)
        kept = next
        column.measure = wide ? 960 : nil
        if wide { column.set([.text(pair)]); pair.set(main, side); column.again() } else { column.set([.text(main), .text(side)]) }
    }

    // MARK: Pieces

    private final class TwoColumns: NSView, PanelFits {
        private var a: NSView?, b: NSView?
        override var isFlipped: Bool { true }
        func set(_ l: NSView, _ r: NSView) { a = l; b = r; for v in [l, r] where v.superview !== self { addSubview(v) }; needsLayout = true }
        private func left(_ w: CGFloat) -> CGFloat { w - 250 - DT.Space.s48 }
        func height(within w: CGFloat) -> CGFloat { max(a.map { GapStack.height(of: $0, within: left(w)) } ?? 0, b.map { GapStack.height(of: $0, within: 250) } ?? 0) }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
        override func layout() {
            super.layout()
            guard let a, let b else { return }
            let w = left(bounds.width)
            a.frame = NSRect(x: 0, y: 0, width: w, height: GapStack.height(of: a, within: w))
            b.frame = NSRect(x: w + DT.Space.s48, y: 0, width: 250, height: GapStack.height(of: b, within: 250))
        }
    }

    /// "#248, 5m ago   feat/csv-export → main".
    private final class Meta: NSView, PanelFits {
        private var lead = "", from = "", to = ""
        private let again = MIconButton("restart", label: "Look again", size: .row)
        override var isFlipped: Bool { true }
        func set(number: Int?, when: String, from: String, to: String, refresh: (() -> Void)?) {
            lead = [number.map { "#\($0)" }, when.nonEmpty].compactMap { $0 }.joined(separator: ", ")
            self.from = from; self.to = to
            again.toolTip = "Look again"
            again.onClick = refresh.map { r in { [weak self] in self?.again.confirm(); r() } }
            if refresh == nil { again.removeFromSuperview() } else if again.superview == nil { addSubview(again) }
            needsDisplay = true; needsLayout = true
        }
        func height(within width: CGFloat) -> CGFloat { again.superview == nil ? 18 : DT.Size.iconButtonInRow }
        override func layout() { super.layout(); let s = DT.Size.iconButtonInRow; again.frame = NSRect(x: bounds.width - s + DT.Space.s6, y: 0, width: s, height: s) }     // its drawing ends on the edge
        override func draw(_ dirtyRect: NSRect) {
            let small = DT.tabular(.footnote), mono = DT.font(.mono), most = bounds.width - (again.superview == nil ? 0 : DT.Size.iconButtonInRow + DT.Space.s8)
            var x: CGFloat = 0
            if !lead.isEmpty { x += ceil(MDraw.words(lead, in: NSRect(x: 0, y: 0, width: most, height: bounds.height), font: small, color: DT.ink3)) + DT.Space.s8 }
            let tail = ceil(MType.line(to, mono).width) + 16 + DT.Space.s8 * 2
            x += ceil(MDraw.words(from, in: NSRect(x: x, y: 0, width: max(0, most - x - tail), height: bounds.height), font: mono, color: DT.ink2, overflow: .middle)) + DT.Space.s8
            MDraw.icon("arrow-right", size: 16, color: DT.ink3, in: NSRect(x: x, y: 0, width: 16, height: bounds.height))
            MDraw.words(to, in: NSRect(x: x + 16 + DT.Space.s8, y: 0, width: max(0, most - x - 16 - DT.Space.s8), height: bounds.height), font: mono, color: DT.ink2)
        }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
        override func accessibilityValue() -> Any? { [lead, "from \(from) into \(to)"].filter { !$0.isEmpty }.joined(separator: ", ") }
        override func accessibilityChildren() -> [Any]? { again.superview == nil ? [] : [again] }
    }

    private final class FoldMark: NSView {
        var isOpen = false { didSet { if isOpen != oldValue { MMotion.crossfade(self); needsDisplay = true } } }
        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: 16, height: 16) }
        override func draw(_ dirtyRect: NSRect) { MDraw.icon(isOpen ? "chevron-down" : "chevron-right", size: 12, color: DT.ink3, in: bounds) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }

    /// What somebody wrote, who and where, and the button that hands it to Claude.
    private final class ThreadView: NSView, PanelFits {
        private let text = Prose(.headline), acts = ActRow()
        private var who: NSView = NSView(), whoWords = "", rule = false
        override var isFlipped: Bool { true }
        func set(_ t: PRScene.Thread, rule: Bool) -> ThreadView {
            text.words = t.text
            if whoWords != t.who || who.superview == nil {
                whoWords = t.who
                who.removeFromSuperview()
                if let go = t.onPlace { let l = MLink(t.who, font: DT.font(.footnote), shy: true, action: go); l.rest = DT.ink3; l.toolTip = "Open the file there"; who = l } else { who = MWords(t.who, font: DT.font(.footnote), color: DT.ink3) }
                addSubview(who)
            }
            acts.set(t.buttons)
            for v in [text, acts] as [NSView] where v.superview == nil { addSubview(v) }
            self.rule = rule
            needsLayout = true; needsDisplay = true
            return self
        }
        private var top: CGFloat { rule ? DT.Space.s12 : DT.Space.s8 }
        func height(within w: CGFloat) -> CGFloat { top + text.height(within: w) + DT.Space.s4 + DT.Size.control + DT.Space.s12 }
        override func layout() {
            super.layout()
            let h = text.height(within: bounds.width)
            text.frame = NSRect(x: 0, y: top, width: bounds.width, height: h)
            let y = top + h + DT.Space.s4, s = who.intrinsicContentSize
            let need = acts.isEmpty ? 0 : ceil(acts.subviews.reduce(0) { $0 + $1.intrinsicContentSize.width })
            acts.frame = NSRect(x: bounds.width - need, y: y, width: need, height: DT.Size.control)
            who.frame = NSRect(x: 0, y: y + ((DT.Size.control - s.height) / 2).rounded(), width: min(s.width, max(0, bounds.width - need - DT.Space.s12)), height: s.height)
        }
        override func draw(_ dirtyRect: NSRect) { if rule { DT.rule.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() } }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}
