import AppKit

// The Changes page of the side panel in the new look: what Claude changed this turn, everything that isn't committed, and
// what the branch adds; its files with a tick for read, the diff of the chosen one, and committing, pushing and settling
// a merge in place. It replaces the Diff page and the Ship sheet, and keeps their rules:
//
// - Undo turn asks first, file by file, starting with nothing ticked that may be somebody else's work; every file is
//   looked at again just before (TurnChanges.check), what it replaces is kept first (UndoLog) and a file that changed
//   while the person was deciding is left alone. Nothing of it runs while Claude is in the middle of a turn.
// - Discarding asks where its button stands and says what goes. It can be put back for as long as the toast is there; a new
//   file goes to the Trash. A file that changed while the question stood stays.
// - Committing takes exactly what is ticked, or exactly what is staged once something is, as it was on the page. Pushing to
//   main asks. Nothing is ever forced. (ChangesWork.swift)
// - Whatever was on the page when something was pressed is handed along, never read again later: an answer counts for the
//   session, the repository and the branch it was asked about. A question goes when the session changes.
// - Claude is only ever given words in its prompt; the person sends them.
//
// Cost: git runs only while the page is on screen, when a file or git's own state changed, at most once a second.

@MainActor final class ChangesPage: NSObject, SidePanelPage, SidePanelFocusable {
    let pageId = "diff", title = "Changes", symbolName = "diff"
    let page = ChangesView()
    var view: NSView { page }

    // What it is about
    private var context = SidePanelContext(isClaude: false)
    private var visible = false
    /// The session shown now; it can fall behind `context` while the page is hidden.
    private var tab: UUID?
    private var cwd: String?, repo: Git.Repo?
    private var resolved = false, resolveToken = 0, gitMissing = false, waits: GitTrust.Wait?

    // What it knows
    private var facts: ChangesFacts?
    private var turn = TurnSight()
    private var shownScene = false
    /// What it knows was read since it came on screen, and in this folder. Before that it shows what it remembers, which is
    /// good enough to read, but not to commit or push from.
    private var looked = false
    /// It is taking its time over that: the page says so.
    private var slow = false
    private var diff: ChangesDiff?, diffToken = 0

    // What the person did
    private var which: ChangesScene.Which = .turn
    private var chosen: [ChangesScene.Which: String] = [:]
    private var chosenClash: String?
    private var asking: (undo: ChangesScene.Undo, turn: TurnChanges.Turn)?
    private var choices: [String: MergeChoice] = [:]
    /// One thing at a time; further clicks wait for it.
    private var busy: String? { didSet { if busy != oldValue { draw() } } }
    /// The question this page asked, while it stands.
    private weak var question: MAsk?

    private var watcher: RepoWatcher?, folderWatch: FSWatch?, transcriptWatch: FSWatch?, transcriptWatched: String?
    private lazy var refreshRun = Coalescer(interval: 1) { [weak self] done in self?.refresh(done) ?? done() }

    /// The turn as last read, by transcript.
    private struct TurnSight {
        var transcript: String?
        var turn: TurnChanges.Turn?
        var states: [String: TurnChanges.FileState] = [:]
        var undone: UndoLog?
        var read = false
        var at = Date.distantPast
        /// Files that held uncommitted changes when it began, by what was looked at for it.
        var earlier = Set<String>(), earlierKey = ""
    }
    /// Seen before: shown at once and brought up to date in place.
    private struct Kept { var facts: ChangesFacts?; var turn: TurnSight; var which: ChangesScene.Which; var chosen: [ChangesScene.Which: String]; var choices: [String: MergeChoice] }
    private static var kept: [String: Kept] = [:]
    private static var keptOrder: [String] = []
    private var keepKey: String? { tab.map { $0.uuidString + "|" + (cwd ?? "") } }
    /// Files the person has read, with what they were then.
    private static var read: [String: [String: String]] = [:]

    private var desk: CommitDesk { CommitDesk.of(tab: context.tabId, root: repo?.root) }
    private(set) static weak var current: ChangesPage?
    #if DEBUG
    /// The draft for a commit, as far as it is (EveryCommand).
    var commitForChecks: String { desk.isOpen ? "open" : "" }
    func showAllForChecks() { turnTo(.all) }
    var whyForChecks: String? { why }
    #endif

    override init() {
        super.init()
        GitTrust.observe(self) { [weak self] free in if let self, let c = self.cwd, free.contains(c), self.waits != nil { self.resolve() } }
        page.onWhich = { [weak self] w in self?.turnTo(w) }
        page.onChoose = { [weak self] p in self?.choose(p) }
        page.onRead = { [weak self] p in self?.toggleRead(p) }
        page.onTick = { [weak self] p, on in self?.tick(p, on) }
        page.onMenu = { [weak self] p, v in self?.menu(p, from: v) }
        page.onOpen = { [weak self] p in self?.openInEditor(p) }
        page.onMessage = { [weak self] t in guard let d = self?.desk else { return }; d.message = t; d.typed = true; d.trouble = nil }
        page.onSubmit = { [weak self] in self?.commit(push: false) }
        page.onCancel = { [weak self] in self?.closeCommit() }
        page.onKeep = { [weak self] k in self?.keep(k) }
        page.onUndoTicks = { [weak self] t in self?.asking?.undo.ticked = t; self?.draw() }
        page.diffView.onEditor = { [weak self] in if let p = self?.file?.path { self?.openInEditor(p) } }
        page.diffView.onMore = { [weak self] v in if let p = self?.file?.path { self?.menu(p, from: v) } }
        page.diffView.code.onAct = { [weak self] part, a, v in self?.act(part, a, from: v) }
        page.diffView.code.onOpen = { [weak self] line in self?.open(line: line) }
        page.diffView.code.onMenu = { [weak self] part, v, _ in self?.partMenu(part, from: v) }
        if DiffPage.requestFile == nil, let f = FilesDebug.diffFile { DiffPage.requestFile = f }
    }

    // MARK: SidePanelPage

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        looked = false; slow = false
        if v {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                MainActor.assumeIsolated { if let self, self.visible, !self.looked, self.facts != nil, !self.slow { self.slow = true; self.draw() } }
            }
        }
        if v { Self.current = self; follow(); watch() } else { remember(); stopWatching() }
    }
    func setContext(_ c: SidePanelContext) {
        let was = (claudeWorking, midTurn)
        let same = c.tabId == tab && c.cwd == context.cwd && c.session?.transcriptPath == context.session?.transcriptPath
        // A question is about the session it was asked in.
        if c.tabId != context.tabId || c.cwd != context.cwd { question?.answer(false) }
        context = c
        guard visible else { return }
        // Heard a few times a second while Claude works: only a real change does anything.
        if !same { follow() }
        if (claudeWorking, midTurn) != was {
            if midTurn { asking = nil }
            watchTranscript()
            if !claudeWorking { refreshRun.now() }
            draw()
        }
    }
    func focusPrimary() -> Bool { page.list.files.isEmpty ? false : page.window?.makeFirstResponder(page.list) ?? false }

    private var claudeWorking: Bool { context.session.map { $0.isClaude && $0.status == .working } ?? false }
    private var claudeIdle: Bool {
        guard let s = context.session, s.isClaude else { return true }
        return s.status == .idle || s.status == .exited || (s.status == .waiting && !s.blockedMidTurn)
    }
    /// Working, or waiting for an answer before its turn is over.
    private var midTurn: Bool {
        if context.mustWait != nil { return true }
        guard let s = context.session, s.isClaude else { return false }
        switch s.status {
        case .working: return true
        case .waiting: return s.blockedMidTurn || (turn.turn.map { !$0.finished } ?? false)
        case .idle, .exited: return false
        }
    }
    /// Why nothing may be changed right now; nil: it may.
    private var why: String? { !isAimed ? "Looking at this session’s folder" : midTurn ? "Wait until Claude has finished" : busy }

    // MARK: Which session, which folder

    private func follow() {
        let moved = context.tabId != tab
        if moved { remember(); tab = context.tabId }
        let transcript = context.session?.transcriptPath ?? FilesDebug.transcript, folder = context.cwd
        var again = true
        if folder != cwd || moved || !resolved {
            asking = nil; diff = nil; diffToken += 1; shownScene = false; chosenClash = nil; looked = false
            let same = folder == cwd && resolved
            cwd = folder
            if let k = keepKey, let was = Self.kept[k] {
                facts = was.facts; turn = was.turn; which = was.which; chosen = was.chosen; choices = was.choices
            } else {
                if !same { facts = nil }
                turn = TurnSight(); which = context.isClaude ? .turn : .all; chosen = [:]; choices = [:]
            }
            if !same { resolve(); again = false }
        }
        if transcript != turn.transcript { turn = TurnSight(transcript: transcript) }
        draw()
        if again, resolved { refreshRun.now() }
    }
    private func resolve() {
        resolveToken += 1; resolved = false; repo = nil
        stopWatching()
        let token = resolveToken
        guard let cwd else { resolved = true; draw(); return }
        Git.background(soon: true, { (Git.repo(containing: cwd), Git.isInstalled, GitTrust.wait(cwd)) }) { [weak self] r, git, waits in
            guard let self, self.resolveToken == token else { return }
            self.repo = r; self.waits = waits; self.gitMissing = !git; self.resolved = true
            self.watch(); self.draw()
        }
    }
    private func remember() {
        guard let k = keepKey, facts != nil || turn.read else { return }
        Self.kept[k] = Kept(facts: facts, turn: turn, which: which, chosen: chosen, choices: choices)
        Self.keptOrder.removeAll { $0 == k }; Self.keptOrder.append(k)
        while Self.keptOrder.count > 8 { Self.kept[Self.keptOrder.removeFirst()] = nil }
    }

    // MARK: Watching

    private func watch() {
        guard visible, resolved else { return }
        if let repo, watcher == nil {
            let w = RepoWatcher(root: repo.root, gitDir: repo.gitDir)
            w.isIgnored = { [weak self] rel in
                guard let dirs = self?.facts?.ignoredDirs else { return false }
                return dirs.contains(rel) || RepoPath.ancestors(rel).contains { dirs.contains($0) }
            }
            w.onChange = { [weak self] _, git in if git { self?.facts?.branch?.key = "" }; self?.refreshRun.poke() }
            watcher = w
            w.start()
        } else if repo == nil, let cwd, context.isClaude, folderWatch == nil {
            folderWatch = FSWatch(directory: URL(fileURLWithPath: cwd)) { [weak self] _ in MainActor.assumeIsolated { self?.refreshRun.poke() } }
        }
        facts?.branch?.key = ""
        watchTranscript()
        refreshRun.now()
    }
    private func stopWatching() {
        watcher?.stop(); watcher = nil
        folderWatch?.stop(); folderWatch = nil
        transcriptWatch?.stop(); transcriptWatch = nil; transcriptWatched = nil
        refreshRun.cancel()
    }
    /// The turn's end can be written just after Claude's status says so.
    private func watchTranscript() {
        let open = turn.turn.map { !$0.finished } ?? true, want = visible && open && !claudeWorking ? turn.transcript : nil
        guard want != transcriptWatched else { return }
        transcriptWatch?.stop(); transcriptWatch = nil; transcriptWatched = want
        guard let want else { return }
        let real = (want as NSString).resolvingSymlinksInPath
        transcriptWatch = FSWatch(directory: URL(fileURLWithPath: want).deletingLastPathComponent()) { [weak self] changed in
            MainActor.assumeIsolated { if changed.map({ $0.contains(real) || $0.contains(want) }) ?? true { self?.refreshRun.poke() } }
        }
    }

    // MARK: Reading

    private func refresh(_ done: @escaping @MainActor () -> Void) {
        guard visible, resolved else { done(); return }
        let repo = self.repo, last = facts?.root == repo?.root ? facts?.branch : nil
        let transcript = turn.transcript, dirs = transcript.map(configDirs) ?? [], folder = cwd, idle = claudeIdle, before = turn.states, held = (turn.earlier, turn.earlierKey)
        // In the middle of a turn its files are looked at now and then; its end always looks again.
        let readTurn = transcript != nil && (!claudeWorking || !turn.read || Date().timeIntervalSince(turn.at) > 4)
        let first = !looked && facts != nil
        Git.background(soon: !shownScene, { [weak self] () -> (ChangesFacts?, TurnSight?) in
            let f = repo.map { ChangesWork.read(root: $0.root, gitDir: $0.gitDir, last: last) }
            // Opened again: Git's answer is shown as soon as it is there, not only once the turn has been read as well.
            if first, readTurn, let f, f.ok { DispatchQueue.main.async { MainActor.assumeIsolated { self?.early(f, repo) } } }
            guard readTurn, let transcript else { return (f, nil) }
            var t = TurnSight(transcript: transcript)
            t.turn = TurnChanges.fullTurn(transcript: transcript, configDirs: dirs, folder: folder, idle: idle)
            for e in t.turn?.entries ?? [] { t.states[e.path] = TurnChanges.state(of: e, last: before[e.path]) }
            t.undone = t.turn.flatMap { UndoLog.last(transcript: transcript, promptId: $0.promptId) }
            if let f, f.ok, let mine = t.turn?.entries.filter({ $0.group == .claude }) {
                // What a file was before the turn doesn't change; what is committed does.
                t.earlierKey = "\(t.turn?.promptId ?? "")|\(f.head.oid ?? "")|" + mine.map(\.path).joined(separator: "|")
                t.earlier = t.earlierKey == held.1 ? held.0 : ChangesWork.earlier(root: f.root, mine)
            }
            t.read = true; t.at = Date()
            return (f, t)
        }) { [weak self] f, t in
            defer { done() }
            self?.slow = false
            guard let self, self.visible, self.repo == repo, self.cwd == folder else { return }
            if let f, f.ok || self.facts == nil || self.facts?.root != f.root { self.take(f); self.looked = f.ok }
            if let t, t.transcript == self.turn.transcript {
                if t.turn?.promptId != self.turn.turn?.promptId { self.asking = nil }
                self.turn = t
            }
            self.watchTranscript()
            self.takeRequest()
            self.draw()
            self.loadDiff()
        }
    }
    private func early(_ f: ChangesFacts, _ repo: Git.Repo?) {
        guard visible, !looked, self.repo == repo else { return }
        take(f)
        draw()
    }
    private func take(_ f: ChangesFacts) {
        // A choice is about one merge, and in a rebase about one commit: gone with it, and with a file that isn't in
        // question any more.
        if f.run != facts?.run, facts != nil { choices = [:] }
        facts = f
        let open = Set(f.conflicts.map(\.path))
        choices = choices.filter { open.contains($0.key) }
        desk.branchMoved(to: f.head.branch)
    }
    /// Where the session's file history may live: its account's folder, else the one that holds the transcript.
    private func configDirs(_ transcript: String) -> [String] {
        var out: [String] = []
        for d in [context.session?.account.dir.path, context.account?.dir.path] { if let d, !out.contains(d) { out.append(d) } }
        let own = (0..<3).reduce(transcript as NSString) { p, _ in p.deletingLastPathComponent as NSString } as String
        return out.contains(own) ? out : out + [own]
    }

    // MARK: Files in view

    private var displayRoot: String? { repo?.root ?? cwd }
    private func earlier(_ e: TurnChanges.Entry) -> Bool { e.group == .claude && turn.earlier.contains(e.path) }
    private var turnFiles: [ChangesFile] {
        let root = displayRoot
        let all: [ChangesFile] = (turn.turn?.entries ?? []).compactMap { e in
            guard let s = turn.states[e.path], !s.unchanged else { return nil }
            let kind: Git.Kind = e.created ? .added : s.exists ? .modified : .deleted
            return ChangesFile(path: TurnChanges.display(e.path, root: root), abs: e.path, kind: kind, added: s.added, removed: s.removed, binary: s.binary,
                               group: e.group, lost: e.lost.map { "Changed, but there is nothing to compare it with: \($0)" },
                               note: earlier(e) ? "It also holds changes from before this turn, which aren’t shown here" : e.note, earlier: earlier(e), size: ChangesWork.size(e.path))
        }
        let s = ChangesWork.sorted(all)
        return s.filter { $0.group == .claude } + s.filter { $0.group == .also }
    }
    private func files(_ w: ChangesScene.Which) -> [ChangesFile] { w == .turn ? turnFiles : w == .all ? facts?.files ?? [] : facts?.branch?.files ?? [] }

    /// The views worth choosing between: this turn only next to a different everything, the branch only if it has commits.
    private var switches: [(ChangesScene.Which, String)] {
        let mine = turnFiles, all = facts?.files ?? [], t = Set(mine.map(\.path)), a = Set(all.map(\.path))
        // The same files aren't yet the same changes: one that was committed since and changed again, or that held changes from
        // before the turn, has other lines in each.
        let same = t == a && Self.alike(mine, all)
        var out: [(ChangesScene.Which, String)] = []
        let hasTurn = turn.transcript != nil && (!t.isEmpty || turn.undone != nil)
        if hasTurn { out.append((.turn, "This turn")) }
        let base = facts?.branch.flatMap { b in b.base.flatMap { $0.ahead > 0 && !b.files.isEmpty ? $0 : nil } }
        if repo != nil, !hasTurn || !same || turn.undone != nil || base != nil { out.append((.all, "Everything")) }
        if let base {
            let name = base.name.hasPrefix("origin/") ? String(base.name.dropFirst(7)) : base.name
            out.append((.branch, name.count > 12 ? "The branch" : "Since \(name)"))
        }
        return out
    }
    /// Whether two lists of the same files show the same lines.
    static func alike(_ a: [ChangesFile], _ b: [ChangesFile]) -> Bool {
        let by = Dictionary(b.map { ($0.path, $0) }, uniquingKeysWith: { x, _ in x })
        return a.allSatisfy { f in by[f.path].map { !f.earlier && f.lost == nil && (f.added, f.removed, f.binary) == ($0.added, $0.removed, $0.binary) } ?? false }
    }
    private var shownWhich: ChangesScene.Which {
        let s = switches
        // Everything stays what was chosen, also for the moments when it is no different from this turn.
        if which == .all, repo != nil { return .all }
        return s.contains { $0.0 == which } ? which : s.first?.0 ?? (repo == nil ? .turn : .all)
    }
    private var shownFiles: [ChangesFile] { files(shownWhich) }
    private var file: ChangesFile? {
        let f = shownFiles
        return chosen[shownWhich].flatMap { p in f.first { $0.path == p } } ?? f.first
    }

    // MARK: The scene

    private func draw(way: CGFloat = 0) {
        guard visible else { return }
        let s = scene()
        // What was there stays until the first answer.
        if case .waiting = s.body { if !shownScene { page.show(s) }; return }
        shownScene = true
        page.show(s, way: way)
    }

    private func scene() -> ChangesScene {
        var s = ChangesScene()
        s.why = why; s.canAct = why == nil
        guard cwd != nil else { s.body = .empty(.scene("no-projects"), title: "No folder", text: "This session has no folder to look into.", button: nil); return s }
        guard resolved else { return s }
        if let a = asking, !midTurn {
            s.body = .undo(a.undo)
            let n = a.undo.ticked.count
            s.buttons = [.button(n == 0 ? "Undo" : "Undo \(GitWords.number(n, "file"))", .ask, why: n == 0 ? "Tick at least one file" : why) { [weak self] _ in self?.undoTicked() },
                         .button("Keep everything", .ghost) { [weak self] _ in self?.asking = nil; self?.draw(way: -1) }]
            return s
        }
        if repo == nil, let w = waits, let cwd {
            s.body = .empty(.scene("git-waits"), title: w.title, text: w.text, button: .init(word: GitTrust.Wait.button, run: { Git.background({ GitTrust.allow(cwd, w) }) {} }))
            return s
        }
        if repo == nil, turn.transcript == nil {
            if gitMissing {
                s.body = .empty(.scene("missing-tool"), title: "Git isn’t installed", text: "It comes with Apple’s Command Line Tools.", button: .init(word: "Install them", run: { [weak self] in Git.installCommandLineTools(); self?.lookForGit() }))
            } else {
                s.body = .empty(.scene("no-history"), title: "No history here", text: "This folder isn’t kept in Git, so there is nothing to compare with.", button: .init(word: "Show its files", run: { [weak self] in self?.goTo("files") }))
            }
            return s
        }
        if repo != nil {
            guard let facts else { return s }
            guard facts.ok else {
                s.body = .empty(.scene("something-broke"), title: "Git didn’t answer", text: "The repository may be busy, or very large.", button: .init(word: "Try again", run: { [weak self] in self?.refreshRun.now() }))
                return s
            }
            if facts.operation != nil { conflicts(facts, &s); return s }
        }
        if turn.transcript != nil, !turn.read { return s }
        let d = desk
        s.switches = switches; s.which = shownWhich; s.looking = slow
        let files = shownFiles
        if let t = d.trouble { s.said = .init(text: t) }
        else if let a = d.aside { s.said = .init(text: "What you changed in \(a.names) was kept.", link: .init(word: "Put back", run: { [weak self] in self?.putAsideBack(a.log, d) })) }
        if s.which == .turn, let log = turn.undone, !files.contains(where: { $0.group == .claude }) {
            let paths = log.manifest.items.filter { !$0.cancelled }.map(\.path)
            s.body = .said(title: "This turn is undone",
                           text: (paths.count == 1 ? "One file is as it was before it." : GitWords.count(paths.count, "file") + " are as they were before it.") + " Claude’s version is kept for a week.",
                           buttons: [.button("Put back", .primary, why: why) { [weak self] _ in self?.putBack() }],
                           files: paths.map { ChangesFile(path: TurnChanges.display($0, root: displayRoot), abs: $0) })
            return s
        }
        s.commits = s.which == .branch ? [] : commitsToShow
        if files.isEmpty { clean(&s, d); return s }
        s.body = .files
        s.files = files
        s.chosen = file?.path
        s.read = Set(files.filter { Self.read[readKey]?[$0.path] == $0.stamp }.map(\.path))
        s.notes = s.which == .turn ? turn.turn?.said ?? [] : []
        s.diff = diff?.path == file?.path ? diff : nil
        if s.which == .branch { s.said = nil; return s }
        if d.isOpen, repo != nil { writing(&s, d) } else { resting(&s, d) }
        return s
    }

    private var commitsToShow: [ChangesCommit] {
        let open = facts?.branch?.unpushed ?? []
        return Array((open + desk.done.filter { d in !open.contains { $0.sha == d.sha } }).prefix(8))
    }
    private func waitingParts(_ d: CommitDesk) -> [ActRow.Part] {
        if midTurn { return [.words("Claude is still editing")] }
        guard let busy else { return [] }
        return [.words(busy)] + (d.task == nil ? [] : [.button("Stop", .ghost) { [weak self] _ in self?.stop() }])
    }

    /// The buttons under the list while no message is being written.
    private func resting(_ s: inout ChangesScene, _ d: CommitDesk) {
        var b: [ActRow.Part] = []
        let ship = facts?.branch?.ship, n = toPush ?? 0
        if repo != nil, !candidates.isEmpty || facts?.stagedParts ?? 0 > 0 { b.append(.button("Commit…", .primary, why: why ?? headless) { [weak self] _ in self?.openCommit() }) }
        if n > 0 { b.append(.button("Push \(n)", .secondary, why: why) { [weak self] v in self?.push(from: v) }) }
        if offersPR, n > 0 { b.append(.button("Pull request…", .secondary) { [weak self] _ in self?.writePR() }) }
        let wait = waitingParts(d)
        b += wait
        if wait.isEmpty, s.which == .turn {
            b.append(.space)
            if turn.undone != nil { b.append(.button("Put back", .ghost) { [weak self] _ in self?.putBack() }) }
            b.append(.button("Undo turn", .ghost) { [weak self] _ in self?.askUndo() })
        }
        s.buttons = b
        if s.said == nil, let ship, ship.behind > 0 {
            s.said = .init(text: Self.behind(ship) + (n > 0 ? " Pull before you push." : ""))
        }
    }
    private static func behind(_ ship: ShipFacts) -> String { "\(ship.pushTarget) has \(GitWords.number(ship.behind, "commit")) you don’t have yet." }
    private var headless: String? { facts?.head.branch == nil ? "You are not on a branch. Make one first" : nil }

    /// While the message is being written.
    private func writing(_ s: inout ChangesScene, _ d: CommitDesk) {
        let staged = facts?.stagedParts ?? 0, picked = d.picked(candidates), n = picked.count
        s.writing = true
        s.message = d.message
        s.canWrite = busy == nil
        s.placeholder = d.isDrafting ? "Claude is writing a message…" : "What changed, and why"
        // Staged parts win: boxes would say something that isn't so.
        s.ticked = staged > 0 ? nil : Set(picked.map(\.path))
        let held = staged > 0 ? [] : candidates.filter { f in f.earlier && !picked.contains { $0.path == f.path } }.map(\.name)
        if !held.isEmpty { s.notes.insert("\(Self.names(held)) already held changes before this turn, so \(held.count == 1 ? "it isn’t" : "they aren’t") ticked. A ticked file goes in whole.", at: 0) }
        let no = why ?? headless ?? (staged == 0 && n == 0 ? "Tick at least one file" : nil), wait = waitingParts(d)
        var b: [ActRow.Part] = []
        if busy == nil {
            b.append(.button(staged > 0 ? "Commit \(GitWords.number(staged, "staged part"))" : "Commit \(GitWords.number(n, "file"))", .primary, why: no) { [weak self] _ in self?.commit(push: false) })
            if facts?.branch?.ship.remote != nil { b.append(.button("Commit and push", .secondary, why: no) { [weak self] v in self?.commit(push: true, from: v) }) }
        }
        b += wait
        if busy == nil { b += [.space, .button("Cancel", .ghost) { [weak self] _ in self?.closeCommit() }] }
        s.buttons = b
        guard ShipClaude.installed, busy == nil else { return }
        if d.isDrafting {
            s.said = .init(text: "Claude is reading the changes", link: .init(word: "Write it yourself", run: { [weak self] in self?.desk.stopDraft(); self?.draw(); self?.typeMessage() }))
        } else {
            let fresh = d.message.isEmpty
            if d.typed, !fresh, s.said == nil { return }     // their own words need no other author
            s.said = .init(text: s.said?.text ?? "", link: .init(word: fresh ? "Let Claude write it" : "Write it again", run: { [weak self] in self?.draft() }))
        }
    }

    /// Nothing to commit in this view.
    private func clean(_ s: inout ChangesScene, _ d: CommitDesk) {
        let n = toPush ?? 0, name = facts?.head.branch ?? "this branch"
        if s.which == .turn, let t = turn.turn, repo == nil || facts?.files.isEmpty == false, !midTurn {
            // Honest about what wasn't looked at.
            let missed = !t.compared ? (t.said.first ?? "Changes made by shell commands don’t show here.") : t.said.joined(separator: " ")
            let some: ChangesScene.Button? = facts?.files.isEmpty == false ? ChangesScene.Button(word: "Show everything", run: { [weak self] in self?.turnTo(.all) }) : nil
            s.body = .empty(.scene("nothing-changed"), title: "No changes this turn", text: ((t.entries.isEmpty ? "Claude edited no files. " : "Every file is back as it was. ") + missed).trimmingCharacters(in: .whitespaces),
                            button: some)
        } else if n > 0 {
            var b: [ActRow.Part] = [.button("Push \(GitWords.number(n, "commit"))", .primary, why: why) { [weak self] v in self?.push(from: v) }]
            if offersPR { b.append(.button("Pull request…", .secondary) { [weak self] _ in self?.writePR() }) }
            s.body = .said(title: GitWords.count(n, "commit") + " to push", text: "Nothing is left to commit on \(name).", buttons: b + waitingParts(d), files: [])
        } else if !d.done.isEmpty || d.pushed {
            let b: [ActRow.Part] = pullRequest != nil ? [.button("Open the pull request", .secondary) { [weak self] _ in self?.goTo("pr") }]
                : offersPR ? [.button("Pull request…", .primary) { [weak self] _ in self?.writePR() }] : []
            s.body = .said(title: facts?.branch?.ship.remote == nil ? "Everything is committed" : "Everything is pushed", text: "Nothing is left to commit on \(name).", buttons: b + waitingParts(d), files: [])
        } else {
            s.body = .empty(.scene("clean-sheet"), title: "Nothing changed yet", text: "When Claude edits a file, you can read it here line by line.", button: nil)
        }
        if s.said == nil, let ship = facts?.branch?.ship, ship.behind > 0 { s.said = .init(text: Self.behind(ship)) }
    }

    /// Commits the remote doesn't have; nil without a remote to push to.
    private var toPush: Int? { facts?.branch.flatMap { $0.ship.remote == nil || $0.ship.branch == nil ? nil : $0.ship.ahead } }
    private var pullRequest: PullRequestState? { cwd.flatMap { GitStatusCenter.shared.state(forCwd: $0)?.pr }.flatMap { $0.state == .open || $0.state == .draft ? $0 : nil } }
    private var offersPR: Bool { facts?.branch.map { $0.ship.onGitHub && $0.ship.branch != nil && !$0.ship.isMainline } == true && pullRequest == nil }

    /// Files of this view that can be committed: a turn can also touch files outside the repository, or ignored ones.
    private var candidates: [ChangesFile] {
        guard let all = facts?.files else { return [] }
        if shownWhich != .turn { return all }
        let by = Dictionary(all.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        return turnFiles.compactMap { t in by[t.path].map { var f = $0; f.group = t.group; f.earlier = t.earlier; return f } }
    }

    // MARK: Looking around

    private func turnTo(_ w: ChangesScene.Which) {
        guard w != shownWhich else { return }
        let way: CGFloat = w.rawValue > shownWhich.rawValue ? 1 : -1
        which = w; diff = nil
        page.column.toTop()
        draw(way: way); loadDiff()
    }
    private func choose(_ path: String) {
        if facts?.operation != nil { chosenClash = path; draw(); return }
        guard chosen[shownWhich] != path else { return }
        which = shownWhich     // where it was clicked: the page doesn't go elsewhere by itself any more
        chosen[shownWhich] = path
        draw(); loadDiff()
    }
    private var readKey: String { "\(context.tabId?.uuidString ?? "-")|\(shownWhich.rawValue)" }
    private func toggleRead(_ path: String) {
        guard let f = shownFiles.first(where: { $0.path == path }) else { return }
        var r = Self.read[readKey] ?? [:]
        r[path] = r[path] == f.stamp ? nil : f.stamp
        Self.read[readKey] = r
        draw()
    }
    /// A file asked for from elsewhere (Files, a link, the Edited card), or a folder: its first one.
    func takeRequest() {
        guard let want = DiffPage.requestFile else { return }
        for w in [shownWhich, .all, .turn, .branch] {
            let f = files(w)
            guard let hit = f.first(where: { $0.path == want || $0.origPath == want || $0.abs == want }) ?? f.first(where: { $0.path.hasPrefix(want.hasSuffix("/") ? want : want + "/") }) else { continue }
            DiffPage.requestFile = nil
            which = w; chosen[w] = hit.path; diff = nil
            draw(); loadDiff()
            return
        }
    }

    // MARK: The diff

    private func loadDiff() {
        guard visible, facts?.operation == nil, let f = file else { return }
        diffToken += 1
        let token = diffToken, w = shownWhich, root = repo?.root, base = facts?.base ?? "HEAD", ref = facts?.branch?.base, hasHead = facts?.hasHead ?? false
        let entry = w == .turn ? turn.states[f.abs]?.entry : nil, inGit = facts?.files.first { $0.path == f.path }
        Git.background({ () -> ChangesDiff in
            func git(_ g: ChangesFile, _ root: String) -> [ChangesPart] {
                if g.kind == .untracked { return ChangesDiff.parts(DiffPage.untrackedDiff(root: root, path: g.path) ?? Data(), file: g, scope: .unstaged) }
                let a = g.staged ? Git.diff(root: root, scope: .staged(base: base), path: g.path, origPath: g.origPath) : nil
                let b = g.unstaged ? Git.diff(root: root, scope: .unstaged, path: g.path, origPath: nil) : nil
                return ChangesDiff.merge(a.map { ChangesDiff.parts($0, file: g, scope: .staged) } ?? [], b.map { ChangesDiff.parts($0, file: g, scope: .unstaged) } ?? [])
            }
            switch w {
            case .branch:
                guard let root, let ref else { return ChangesDiff(path: f.path) }
                return ChangesDiff(path: f.path, parts: ChangesDiff.parts(Git.diff(root: root, scope: .commits(from: ref.mergeBase, to: "HEAD"), path: f.path, origPath: f.origPath) ?? Data(), file: f, scope: nil))
            case .all: return ChangesDiff(path: f.path, parts: root.map { git(f, $0) } ?? [])
            case .turn:
                guard let entry else { return ChangesDiff(path: f.path) }
                if let why = f.lost { return ChangesDiff(path: f.path, parts: [ChangesPart(head: why)]) }
                // The file stood as committed when the turn began: then the turn's changes are git's, and can be staged.
                if let root, let inGit, Self.startedClean(entry, inGit, root: root, hasHead: hasHead) { return ChangesDiff(path: f.path, parts: git(inGit, root)) }
                return ChangesDiff(path: f.path, parts: ChangesDiff.parts(TurnChanges.diff(entry).data, file: f, scope: nil))
            }
        }) { [weak self] d in
            guard let self, self.diffToken == token, self.file?.path == f.path, self.shownWhich == w else { return }
            // What is being read stays, whatever comes before it in the list.
            if self.chosen[w] == nil { self.chosen[w] = f.path }
            if self.diff != d { self.diff = d; self.draw() }
        }
    }
    nonisolated private static func startedClean(_ e: TurnChanges.Entry, _ f: ChangesFile, root: String, hasHead: Bool) -> Bool {
        guard hasHead else { return e.created }
        let was = Git.run(["cat-file", "blob", "HEAD:" + (f.origPath ?? f.path)], in: root, timeout: 10)
        return e.created ? !was.ok : was.ok && TurnChanges.preTurn(e) == was.out
    }

    // MARK: Parts and files

    /// Runs a git action, then looks again; a failure says why.
    private func perform(_ doing: String, _ work: @escaping () -> Git.Output, then: (() -> Void)? = nil) {
        guard mayNow() else { return }
        busy = doing
        Git.background(work) { [weak self] out in
            guard let self else { return }
            self.busy = nil
            self.refreshRun.now()
            if out.ok { then?(); return }
            let err = ProcRunner.reason(out, fallback: "git failed.")
            if err.contains("index.lock") { self.failed("Git is busy here", "Try again in a moment.") }
            else if err.contains("changed since you were asked") || err.contains("is there again") { self.failed("The file changed since", err) }
            else if err.contains("does not apply") { self.failed("The file changed since", "Its changes have been read again. Nothing was touched.") }
            else { self.failed("That didn’t work", err) }
        }
    }
    /// Pressed on a notice or a question that has stood for a while: says so when it has to wait after all.
    private func mayNow() -> Bool {
        guard isAimed else { failed("Nothing was done", "The page isn’t on this session’s folder yet. Try again in a moment."); return false }
        guard why != nil else { return true }
        failed("Not now", midTurn ? "Claude is still editing. Try again when it has finished." : "Something else is still being done here.")
        return false
    }
    /// Whether what the page knows (`repo`, `facts`) is about the session it was given. While it is hidden it falls behind, and
    /// nothing may happen in the folder it still remembers.
    private var isAimed: Bool { context.tabId == tab && context.cwd == cwd }
    /// Asks where the control stands. The answer counts for the session and the folder it was asked in, and nowhere else.
    private func ask(_ q: Question, from v: NSView, yes go: @escaping () -> Void) {
        let asked = (context.tabId, context.cwd)
        Ask.show(q, from: v, in: page.window) { [weak self] _ in
            guard let self else { return }
            guard (self.context.tabId, self.context.cwd) == asked else { return self.failed("Nothing was done", "You went to another session while it was being asked.") }
            go()
        }
        question = MAsk.current
    }
    private func failed(_ title: String, _ why: String) { Toasts.failed(title, why, in: page.window) }
    private func told(_ title: String, _ detail: String = "", icon: String = "check") { Toasts.show(Toast(title, detail, lead: .icon(icon)), in: page.window) }

    private func act(_ part: ChangesPart, _ a: Git.HunkAction, from v: NSView) {
        guard why == nil, let root = repo?.root, let f = facts?.files.first(where: { $0.path == file?.path }), part.actions.contains(a) else { return }
        if part.whole || f.isRepo { return actOnFile(f, a, from: v) }
        guard let raw = part.raw else { return }
        let path = f.path
        guard a == .discard else { return restage(a, root: root, [path]) { Git.apply(root: root, path: path, hunk: raw, action: a) } }
        let s = HunkSummary(raw)
        var gone: [String] = []
        if s.added > 0 { gone.append("\(GitWords.number(s.added, "added line")) \(s.added == 1 ? "goes" : "go")") }
        if s.removed > 0 { gone.append("\(GitWords.number(s.removed, "removed line")) \(s.removed == 1 ? "comes" : "come") back") }
        ask(Question(title: "Discard this part?", message: "\(s.place) of \(f.name): " + gone.joined(separator: ", ") + ".", yes: "Discard", no: "Keep it"), from: v) { [weak self] in
            let kept = Locked<UndoLog?>(nil)
            self?.perform("Discarding", { ChangesWork.discardPart(root: root, path: path, hunk: raw, kept: kept) }) { [weak self] in
                Toasts.undo("Part discarded", f.name, lead: .icon("undo"), in: self?.page.window, undo: { [weak self] in
                    self?.perform("Putting it back", { ChangesWork.putPartBack(root: root, path: path, hunk: raw, kept.get()) })
                })
            }
        }
    }

    private func actOnFile(_ f: ChangesFile, _ a: Git.HunkAction, from v: NSView) {
        guard why == nil, let root = repo?.root else { return }
        let hasHead = facts?.hasHead ?? true, paths = f.paths
        switch a {
        case .stage: restage(a, root: root, paths) { Git.stage(root: root, paths: paths) }
        case .unstage: restage(a, root: root, paths) { Git.unstage(root: root, paths: paths, hasHead: hasHead) }
        case .discard:
            guard !f.isRepo else { return failed("Not from here", "\(f.name) is a repository of its own. Its changes can only be discarded in there.") }
            let q: Question, done: String, work: () -> Git.Output, kept = Locked<UndoLog?>(nil)
            if f.kind == .untracked {
                q = Question(title: "Move \(f.name) to the Trash?", message: "Git has no copy of it. You can get it back from the Trash.", yes: "Move to Trash", no: "Keep it")
                done = "Moved to the Trash"; work = { ChangesWork.toTrash(root: root, path: f.path, stamp: f.size) }
            } else if !FileManager.default.fileExists(atPath: f.abs) {
                q = Question(title: "Bring \(f.name) back?", message: "It returns as it was staged, or as it was in the last commit.", yes: "Bring it back", destroys: false)
                done = "It is back"; work = { ChangesWork.bringBack(root: root, f) }
            } else {
                q = Question(title: "Discard what changed in \(f.name)?", message: "It goes back to " + (f.staged ? "its staged version" : "the last commit") + ". What isn’t staged goes; you can put it back right after.", yes: "Discard", no: "Keep it")
                done = "Changes discarded"; work = { ChangesWork.discard(root: root, f, kept: kept) }
            }
            ask(q, from: v) { [weak self] in
                self?.perform("One moment", work) { [weak self] in
                    guard let log = kept.get() else { self?.told(done, f.name); return }
                    Toasts.undo(done, f.name, lead: .icon("undo"), in: self?.page.window, undo: { [weak self] in self?.putAsideBack(log, nil) })
                }
            }
        }
    }

    /// Stages or unstages. A staged version that is nowhere else by then can be had back.
    private func restage(_ a: Git.HunkAction, root: String, _ paths: [String], _ work: @escaping () -> Git.Output) {
        let kept = Locked<StagedAside?>(nil)
        perform(a == .stage ? "Staging" : "Unstaging", { ChangesWork.restaging(root: root, paths, kept: kept, work) }) { [weak self] in
            guard let k = kept.get() else { return }
            Toasts.undo(a == .stage ? "Staged over another version" : "Unstaged", "What was staged of \(Self.names(k.names)) is nowhere else.", lead: .icon("undo"), in: self?.page.window,
                        undo: { [weak self] in self?.perform("Putting it back", { k.putBack(root: root) }) })
        }
    }

    /// What was thrown away outside a turn, back again: only over what was left in its place then.
    private func putAsideBack(_ log: UndoLog, _ d: CommitDesk?) {
        guard mayNow() else { return }
        busy = "Putting it back"
        Git.background({ log.putBack() }) { [weak self] r in
            if r.restored > 0 || !r.changed.isEmpty { d?.aside = nil }
            guard let self else { return }
            self.diff = nil
            self.busy = nil
            self.refreshRun.now()
            if r.changed.isEmpty, r.failed.isEmpty { return self.told("Put back", GitWords.number(r.restored, "file"), icon: "undo") }
            self.failed("Not everything was put back", r.refused ?? (r.changed.isEmpty ? r.failure : "Changed since, so left alone: " + Self.names(r.changed)))
        }
    }

    private func menu(_ path: String, from v: NSView) {
        let clash = facts?.operation != nil
        guard let f = clash ? facts?.conflicts.first(where: { $0.path == path }).map({ ChangesFile(path: $0.path, abs: (repo?.root ?? "") + "/" + $0.path) }) : shownFiles.first(where: { $0.path == path }) else { return }
        choose(path)
        var items: [MMenu.Item] = []
        let git = clash || shownWhich == .branch ? nil : facts?.files.first { $0.path == path }, may = why == nil
        if let g = git {
            if g.unstaged { items.append(.row(MMenuRow("Stage file", symbol: "plus", enabled: may) { [weak self] in self?.actOnFile(g, .stage, from: v) })) }
            if g.staged { items.append(.row(MMenuRow("Unstage file", symbol: "undo", enabled: may) { [weak self] in self?.actOnFile(g, .unstage, from: v) })) }
            if g.unstaged, !g.isRepo {
                let gone = !FileManager.default.fileExists(atPath: g.abs)
                items.append(.row(MMenuRow(g.kind == .untracked ? "Move to Trash…" : gone ? "Bring it back…" : "Discard changes…", symbol: g.kind == .untracked ? "trash" : "undo", destructive: !gone, enabled: may) { [weak self] in self?.actOnFile(g, .discard, from: v) }))
            }
            if let all = facts?.files, all.count > 1 {
                let loose = all.filter(\.unstaged), held = all.filter(\.staged)
                items.append(.separator)
                if !loose.isEmpty { items.append(.row(MMenuRow("Stage all files", symbol: "plus", enabled: may) { [weak self] in self?.all(loose, .stage) })) }
                if !held.isEmpty { items.append(.row(MMenuRow("Unstage all files", symbol: "undo", enabled: may) { [weak self] in self?.all(held, .unstage) })) }
            }
            items.append(.separator)
        } else if clash, canAsk {
            items.append(.row(MMenuRow("Let Claude settle this one", symbol: "terminal", enabled: may) { [weak self] in self?.askClaude([path]) }))
            items.append(.separator)
        }
        let live = FileManager.default.fileExists(atPath: f.abs), url = URL(fileURLWithPath: f.abs)
        if !clash {
            let r = Self.read[readKey]?[path] == f.stamp
            items.append(.row(MMenuRow(r ? "Mark as not read" : "Mark as read", symbol: "check") { [weak self] in self?.toggleRead(path) }))
        }
        items.append(.row(MMenuRow("Open in Preview", symbol: "file", enabled: live) { FilesPage.noteActiveFile(url); OpenRouter.open(.file(url, line: nil)) }))
        items.append(.row(MMenuRow("Quick Look", symbol: "expand", enabled: live) { [weak self] in OpenRouter.quickLook([url], from: self?.page) }))
        items.append(.row(MMenuRow(Editor.preferred.map { "Open in \($0.name)" } ?? "Open in its app", symbol: "external", enabled: live) { Editor.openPreferred(url) }))
        items.append(.row(MMenuRow("Show in Files", symbol: "folder") { [weak self] in if let s = self { FilesPage.reveal(path: f.abs, from: s.page) } }))
        items.append(.separator)
        items.append(.row(MMenuRow("Copy path", symbol: "copy") { [weak self] in Self.copy(f.abs); self?.told("Path copied", f.name, icon: "copy") }))
        MMenu(items).present(from: v)
    }
    private func partMenu(_ part: ChangesPart, from v: NSView) {
        var items: [MMenu.Item] = part.actions.map { a in
            .row(MMenuRow(a == .stage ? "Stage this part" : a == .unstage ? "Unstage this part" : "Discard this part…", symbol: a == .stage ? "plus" : "undo", destructive: a == .discard, enabled: why == nil) { [weak self] in self?.act(part, a, from: v) })
        }
        if !items.isEmpty { items.append(.separator) }
        items.append(.row(MMenuRow("Copy this part", symbol: "copy") { [weak self] in
            Self.copy(part.rows.filter { $0.kind != .del }.map(\.text).joined(separator: "\n"))
            self?.told("Copied", part.head, icon: "copy")
        }))
        MMenu(items).present(from: v)
    }
    private static func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }
    private func all(_ f: [ChangesFile], _ a: Git.HunkAction) {
        guard let root = repo?.root else { return }
        let paths = f.flatMap(\.paths), hasHead = facts?.hasHead ?? true
        perform(a == .stage ? "Staging" : "Unstaging", { a == .stage ? Git.stage(root: root, paths: paths) : Git.unstage(root: root, paths: paths, hasHead: hasHead) })
    }

    private func url(_ path: String) -> URL? {
        let abs = facts?.operation != nil ? repo.map { $0.root + "/" + path } : shownFiles.first { $0.path == path }?.abs
        return abs.flatMap { FileManager.default.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
    }
    private func openInEditor(_ path: String) { if let u = url(path) { Editor.openPreferred(u) } }
    private func open(line: Int) { if let p = file?.path, let u = url(p) { FilesPage.noteActiveFile(u); OpenRouter.open(.file(u, line: line)) } }
    private func goTo(_ id: String) { MainWindowController.existing?.openPanelPage(id) }
    private func writePR() { PullRequestView.wantsDraft = context.tabId; goTo("pr") }

    private var gitObserver: NSObjectProtocol?
    private func lookForGit() {
        guard gitObserver == nil else { return }
        gitObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Git.isInstalled else { return }
                if let o = self.gitObserver { NotificationCenter.default.removeObserver(o) }
                self.gitObserver = nil
                if let c = self.cwd { Git.forgetRepo(c) }
                self.resolve()
            }
        }
    }

    // MARK: Undo turn

    /// Looks at every file again, then asks in place of the list. Nothing is touched before the red button.
    func askUndo() {
        guard why == nil, let t = turn.turn else { return }
        let states = turnFiles.compactMap { turn.states[$0.abs] }, ended = t.endedAt, root = displayRoot
        guard !states.isEmpty else { return }
        busy = "Looking at the files"
        Git.background({ TurnChanges.check(states, endedAt: ended) }) { [weak self] checks in
            guard let self else { return }
            self.busy = nil
            guard self.turn.turn == t, self.why == nil else { return }
            // Ticked by itself: only what is Claude's alone.
            let sure = checks.filter { $0.restorable && $0.caution == nil && $0.state.entry.group == .claude }
            var text = "Ticked files go back to how they were before it; new ones go to the Trash. You can put everything back afterwards."
            let held = checks.filter { $0.restorable && $0.caution != nil && $0.state.entry.group == .claude }.count
            if held > 0 { text += held == 1 ? " One also holds other changes, so it isn’t ticked." : " \(GitWords.count(held, "file")) also hold other changes, so they aren’t ticked." }
            if checks.contains(where: { $0.state.entry.group == .also }) { text += " What else changed meanwhile may be your own work." }
            self.asking = (ChangesScene.Undo(text: text, checks: checks, root: root, ticked: Set(sure.map(\.state.entry.path)), notes: t.notUndone), t)
            self.page.column.toTop()
            self.draw(way: 1)
        }
    }
    private func undoTicked() {
        guard let a = asking, why == nil, turn.turn?.promptId == a.turn.promptId, let transcript = turn.transcript else {
            asking = nil; draw()
            failed("Nothing was undone", "Claude started another turn.")
            return
        }
        let mine = Set(a.turn.entries.map(\.path)), start = a.turn.startedAt, id = a.turn.promptId, gitRoot = repo?.root
        let picked = a.undo.checks.filter { $0.restorable && a.undo.ticked.contains($0.state.entry.path) && mine.contains($0.state.entry.path) }
        guard !picked.isEmpty else { return }
        asking = nil
        busy = "Undoing"
        Git.background({ () -> TurnChanges.UndoResult? in
            let inRepo = gitRoot.map { TurnChanges.normalize($0 + "/x").dropLast(1) }
            let paths = picked.map(\.state.entry.path).filter { p in inRepo.map { p.hasPrefix($0) } ?? false }
            // No undo without a way back.
            guard let log = UndoLog(transcript: transcript, promptId: id, root: gitRoot, paths: paths) else { return nil }
            let seen = Dictionary(picked.map { ($0.state.entry.path, $0.digest) }, uniquingKeysWith: { a, _ in a })
            return TurnChanges.undo(picked.map(\.state.entry), turnStart: start, seen: seen, log: log)
        }) { [weak self] r in
            guard let self else { return }
            self.diff = nil
            self.busy = nil
            self.refreshRun.now()
            if let s = self.context.session { SessionTurns.shared.refresh(s) }     // the pane's "Edited 4 files"
            guard let r else { return self.failed("Nothing was undone", "\(AppName.shown) couldn’t keep copies to put back.") }
            let back: (word: String, run: () -> Void)? = r.restored + r.trashed == 0 ? nil : ("Put back", { [weak self] in
                guard let self else { return }
                // The notice can outlive the page's session: it is about that turn and no other.
                guard self.turn.transcript == transcript, self.turn.turn?.promptId == id else { return self.failed("Not from here", "Go back to that session. Changes offers Put back there.") }
                self.putBack()
            })
            if !r.skipped.isEmpty {
                Toasts.failed("Not everything was undone", "Changed just now, so left alone: " + Self.names(r.skipped), in: self.page.window, action: back)
            } else if !r.failed.isEmpty {
                Toasts.failed("Not everything was undone", r.refused ?? "Couldn’t undo " + Self.names(r.failed), in: self.page.window, action: back)
            } else {
                var parts: [String] = []
                if r.restored > 0 { parts.append("\(GitWords.number(r.restored, "file")) as before") }
                if r.trashed > 0 { parts.append("\(r.trashed) in the Trash") }
                if r.foldersRemoved > 0 { parts.append("\(GitWords.number(r.foldersRemoved, "empty folder")) removed") }
                if let f = r.foldersLeft.first { parts.append(r.foldersLeft.count == 1 ? "“\(f)” is empty now but may not be Claude’s, so it stays" : "\(r.foldersLeft.count) folders are empty now but may not be Claude’s, so they stay") }
                var t = Toast("Turn undone", parts.joined(separator: ", "), lead: .icon("undo"))
                t.action = back; t.seconds = 6
                Toasts.show(t, in: self.page.window)
            }
        }
    }
    nonisolated private static func names(_ n: [String]) -> String { n.prefix(3).joined(separator: ", ") + (n.count > 3 ? " and \(n.count - 3) more" : "") }

    /// Undoes the last undo of this turn. A file changed since stays as it is.
    func putBack() {
        guard let transcript = turn.transcript, let id = turn.turn?.promptId, mayNow() else { return }
        busy = "Putting it back"
        Git.background({ UndoLog.last(transcript: transcript, promptId: id)?.putBack() }) { [weak self] r in
            guard let self else { return }
            self.diff = nil
            self.busy = nil
            self.refreshRun.now()
            if let s = self.context.session { SessionTurns.shared.refresh(s) }     // the pane's "Edited 4 files"
            guard let r else { return }
            if r.changed.isEmpty, r.failed.isEmpty { self.told("Put back", GitWords.number(r.restored, "file"), icon: "undo"); return }
            var why: [String] = []
            if !r.changed.isEmpty { why.append("Changed since, so left alone: " + Self.names(r.changed)) }
            if let w = r.refused { why.append(w) } else if !r.failed.isEmpty { why.append(r.failure) }
            self.failed("Not everything was put back", why.joined(separator: ". "))
        }
    }

    // MARK: Committing

    /// From ⌘K, a menu or the status bar.
    /// `session`: the one it was asked for. The page does nothing in any other's folder.
    func begin(_ what: Commands.Ship, for session: UUID?) {
        guard visible, isAimed, context.tabId == session else { tries = 0; return failed("Nothing was done", "Changes couldn’t open for this session.") }
        // Asked for before the page has looked: once it has. What was true a second ago isn't enough: somebody may have
        // committed in the terminal since.
        if tries == 0 { looked = false; refreshRun.now() }
        guard resolved, looked || repo == nil, facts?.ok == true, facts?.branch != nil || facts?.operation != nil, turn.transcript == nil || turn.read else {
            tries += 1
            // git can have been busy the first time; nothing else would make it look again
            if tries % 20 == 0, resolved, !looked { refreshRun.now() }
            if tries < 200, visible { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in MainActor.assumeIsolated { self?.begin(what, for: session) } } } else {
                tries = 0
                if visible, let w = waits { return failed(w.title, w.text) }
                if visible { failed("Not now", resolved && repo == nil ? "This folder isn’t a git repository." : "git hasn’t answered yet. Try again in a moment.") }
            }
            return
        }
        tries = 0
        if let op = facts?.operation { return failed("Not now", "A \(op) is going on here. Finish or stop it first.") }
        if let why { return failed("Not now", why + ".") }
        let nothing = facts?.files.isEmpty != false
        if what == .push || (nothing && what == .commitAndPush) { return push(from: page.acts) }
        if nothing { return told("Nothing to commit", "Nothing changed since the last commit.") }
        if candidates.isEmpty || shownWhich == .branch { turnTo(.all) }
        openCommit()
    }
    private var tries = 0

    private func openCommit() {
        guard why == nil, headless == nil else { return }
        let d = desk, was = d.isOpen
        if !was { d.open() }
        draw()
        if d.message.isEmpty, !d.isDrafting { draft() }
        typeMessage()
        if was { MHere.show(around: page.area.bounds, in: page.area, radius: DT.Radius.control) } else { MMotion.appear(page.area, duration: DT.Motion.tip) }
    }
    /// A field you type in is the one thing here that takes the keyboard.
    private func typeMessage() { page.window?.makeFirstResponder(page.area.text) }
    private func closeCommit() {
        guard busy == nil else { return }
        desk.close()
        MFocus.leaving(page)
        draw()
    }
    private func tick(_ path: String, _ on: Bool) { desk.tick(path, on); draw() }

    private func draft() {
        guard ShipClaude.installed, let root = repo?.root, let f = facts else { return }
        let d = desk, files = f.stagedParts > 0 ? nil : d.picked(candidates), base = f.base, account = context.account
        if files?.isEmpty == true { return }
        d.draft({ ChangesWork.draftMessage(root: root, base: base, files: files, account: account, task: $0) }) { [weak self] in self?.draw() }
        draw()
    }

    private func commit(push: Bool, from v: NSView? = nil) {
        let d = desk
        guard why == nil, headless == nil, d.isOpen, let f = facts, let ship = f.branch?.ship, let branch = f.head.branch, let root = repo?.root, f.root == root else { return }
        let words = d.message.trimmingCharacters(in: .whitespacesAndNewlines), picked = d.picked(candidates)
        guard f.stagedParts > 0 || !picked.isEmpty else { return }
        guard !words.isEmpty else { d.trouble = "Write a message first."; draw(); return }
        // Everything it needs, as it stands now: whatever is on screen when the answer comes, this is what was asked about.
        let deed = Deed(root: root, branch: branch, folder: cwd ?? root, desk: d, words: words,
                        choice: f.stagedParts > 0 ? .staged(f.stagedList) : ChangesWork.choice(picked, root: root), ship: push ? ship : nil)
        guard push else { return run(deed) }
        // Asked before the commit, so that "Not yet" leaves nothing half done.
        askToPush(ship, from: v ?? page.acts, yes: "Commit and push") { [weak self] in self?.run(deed) }
    }
    /// A commit as it was pressed. `ship`: where it is pushed afterwards.
    private struct Deed { let root: String, branch: String, folder: String, desk: CommitDesk, words: String, choice: ChangesWork.Choice, ship: ShipFacts? }
    private func run(_ a: Deed) {
        guard mayNow() else { return }
        let d = a.desk, root = a.root, branch = a.branch, folder = a.folder, words = a.words, choice = a.choice, task = d.start()
        busy = "Committing"
        Git.background({ ChangesWork.commit(root: root, branch: branch, choice: choice, message: words, task: task) }) { [weak self] o in
            GitStatusCenter.shared.refresh(cwd: folder)
            d.finish(task)
            switch o {
            case .done(let m): d.committed(m.commit)
            case .moved(let why), .unclear(let why): d.trouble = why
            case .failed(let why): d.trouble = "The commit didn’t happen: \(why)"
            case .stopped: d.trouble = "Stopped. Nothing was committed."
            }
            guard let self else { return }
            self.busy = nil
            self.facts?.branch?.key = ""
            if case .unclear(let why) = o { self.failed("Look at the history", why) }
            if case .done(let m) = o {
                if self.repo?.root == root { MFocus.leaving(self.page) }
                if let ship = a.ship { return self.send(ship, root: root, desk: d, folder: folder, after: m) }
                var t = Toast("Committed \(GitWords.number(m.files, "file"))", "On \(branch)" + (self.facts?.branch?.ship.remote == nil ? "" : ", not pushed yet"), lead: .icon("commit"))
                t.key = "commit " + root     // only the last commit can be taken back
                if m.before != nil { t.undo = { [weak self] in self?.takeBack(m, d, root: root, folder: folder, message: words) } }
                Toasts.show(t, in: self.page.window)
            }
            self.draw()
            self.refreshRun.now()
        }
    }
    private func takeBack(_ m: ChangesWork.Made, _ d: CommitDesk, root: String, folder: String, message: String) {
        // Its project may not be the one on screen any more; then only git's own state counts.
        guard repo?.root != root || !isAimed || mayNow() else { return }
        Git.background({ ChangesWork.takeBack(root: root, m) }) { [weak self] why in
            GitStatusCenter.shared.refresh(cwd: folder)
            if let why { self?.failed("The commit stays", why) } else { d.tookBack(m.commit, message: message) }
            self?.facts?.branch?.key = ""
            self?.refreshRun.now()
        }
    }
    private func stop() { desk.task?.cancel() }

    // MARK: Pushing

    private func askToPush(_ f: ShipFacts, from v: NSView, yes: String, _ go: @escaping () -> Void) {
        guard f.isMainline, let b = f.branch else { go(); return }
        ask(Question(title: "Push straight to \(b)?", message: "Your commits go to \(f.pushTarget) without a pull request.", yes: yes, no: "Not yet", destroys: false), from: v, yes: go)
    }
    private func push(from v: NSView) {
        guard mayNow(), let root = repo?.root, let f = facts?.branch?.ship, f.root == root else { return }
        guard f.branch != nil else { return failed("Nothing was pushed", "No branch is checked out here.") }
        guard f.remote != nil else { return failed("Nothing was pushed", "This repository has no remote to push to.") }
        guard f.ahead > 0 || !f.isThere else { told("Nothing to push", "\(f.pushTarget) has everything."); return }
        let d = desk, folder = cwd ?? root
        askToPush(f, from: v, yes: "Push") { [weak self] in
            guard let self, self.mayNow() else { return }
            self.send(f, root: root, desk: d, folder: folder, after: nil)
        }
    }
    private func send(_ ship: ShipFacts, root: String, desk d: CommitDesk, folder: String, after made: ChangesWork.Made?) {
        let task = d.start(), n = ship.ahead
        busy = "Pushing"
        Git.background({ ChangesWork.push(root: root, to: ship, tip: made?.full, task: task) }) { [weak self] why in
            GitStatusCenter.shared.refresh(cwd: folder)
            d.finish(task)
            if why == nil { Toasts.settle("commit " + root) }
            if let why { d.trouble = (made == nil ? "" : "Committed, but not pushed. ") + why } else { d.pushed = true }
            guard let self else { return }
            self.busy = nil
            self.facts?.branch?.key = ""
            self.draw()
            self.refreshRun.now()
            if why == nil { self.told(made != nil ? "Committed and pushed" : n > 0 ? "Pushed \(GitWords.number(n, "commit"))" : "Pushed \(ship.branch ?? "")", "To \(ship.pushTarget)", icon: "arrow-up") }
        }
    }

    // MARK: Settling a merge

    private func settled(_ c: ConflictFile, _ f: ChangesFacts) -> String? {
        func side(_ k: ConflictParts.Keep) -> String { k == .mine ? "Yours" : k == .both ? "Both" : f.theirsName.count > 18 ? "Theirs" : f.theirsName.prefix(1).uppercased() + f.theirsName.dropFirst() }
        switch c.state {
        case .settled: return choices[c.path].map { side($0.keep) } ?? "Settled"
        case .whole: return choices[c.path].map { side($0.keep) }
        case .parts, .unreadable: return nil
        }
    }
    private func pick(_ f: ChangesFacts) -> ConflictFile? { f.conflicts.first { $0.path == chosenClash } ?? f.conflicts.first { settled($0, f) == nil } ?? f.conflicts.first }

    private func conflicts(_ f: ChangesFacts, _ s: inout ChangesScene) {
        let op = f.operation ?? "merge", no = why, open = f.conflicts.filter { settled($0, f) == nil }, left = open.count, pick = pick(f)
        var b: [ActRow.Part] = []
        if left == 0 { b.append(.button("Finish the \(op)", .primary, why: no) { [weak self] v in self?.finishMerge(op, from: v) }) }
        else if canAsk { b.append(.button("Let Claude settle it", .primary, why: no) { [weak self] _ in self?.askClaude(open.map(\.path)) }) }
        b.append(.button("Stop the \(op)", .ghost, why: no) { [weak self] v in self?.stopMerge(op, from: v) })
        b += waitingParts(desk)
        // A file the page settled still shows both sides, so the choice can change.
        var shown = pick
        if let p = pick, case .settled = p.state, let was = choices[p.path]?.original, let parts = ConflictParts.read(was, swapped: op == "rebase", size: p.marks), !parts.isEmpty { shown?.state = .parts(parts) }
        s.chosen = pick?.path
        if let t = desk.trouble { s.said = .init(text: t) }
        let text = left > 0 ? "Both sides changed the same lines. Choose for each, or let Claude read both and settle it."
            : f.conflicts.isEmpty ? "Nothing is left to settle. Finish the \(op) to go on."
            : op == "merge" ? "Your choices are ready to be committed as one merge." : "Your choices are ready. The \(op) goes on from here."
        s.body = .conflicts(.init(title: left == 0 ? "Everything agrees again" : GitWords.count(left, "file disagrees", "files disagree") + " with \(f.theirsName)", text: text, buttons: b,
                                  files: f.conflicts.map { c in let d = settled(c, f); return (c.path, d == nil ? .idle : .done, d) },
                                  chosen: shown, keep: pick.flatMap { choices[$0.path]?.keep }, mine: f.mineName, theirs: f.theirsName, why: no))
    }

    private func keep(_ k: ConflictParts.Keep) {
        guard why == nil, let f = facts, let root = repo?.root, let c = pick(f) else { return }
        desk.trouble = nil
        let path = c.path, last = choices[path], swapped = f.operation == "rebase", d = desk, key = keepKey
        // The answer belongs to this session's merge, also when another one is on the page by then.
        func put(_ m: MergeChoice?) { if keepKey == key { choices[path] = m } else if let key { Self.kept[key]?.choices[path] = m } }
        if case .whole = c.state {
            choices[path] = last?.keep == k ? nil : MergeChoice(keep: k, stamp: c.stamp)
            next(after: path); draw()
            return
        }
        busy = "Writing it"
        if last?.keep == k, let last {      // the same once more: both versions again
            Git.background({ ChangesWork.unchoose(root: root, path: path, last) }) { [weak self] why in
                guard let self else { return }
                if let why { d.trouble = why } else { put(nil) }
                if self.keepKey == key { self.chosenClash = path }
                self.busy = nil; self.refreshRun.now()
            }
            return
        }
        Git.background({ ChangesWork.choose(root: root, path: path, keep: k, swapped: swapped, last: last) }) { [weak self] r in
            guard let self else { return }
            if let c = r.choice { put(c); if self.keepKey == key { self.next(after: path) } } else { d.trouble = r.why }
            self.busy = nil
            self.refreshRun.now()
        }
    }
    /// On to the next open one.
    private func next(after path: String) {
        guard let f = facts else { return }
        chosenClash = f.conflicts.first { $0.path != path && settled($0, f) == nil }?.path ?? path
    }
    private func finishMerge(_ op: String, from v: NSView, also: Set<String> = []) {
        guard why == nil, let r = repo, let f = facts, f.root == r.root else { return }
        guard let run = f.run else { return noRun() }
        let d = desk, task = d.start(), whole = choices.filter { $0.value.original == nil }, n = f.conflicts.count, from = f.theirsName, folder = cwd ?? r.root, key = keepKey
        busy = "Finishing"
        Git.background({ (ChangesWork.finish(root: r.root, gitDir: r.gitDir, run: run, seen: f.conflicts, whole: whole, also: also, task: task), Git.operation(gitDir: r.gitDir) == nil) }) { [weak self] end, over in
            GitStatusCenter.shared.refresh(cwd: folder)
            d.finish(task)
            if case .no(let why) = end { d.trouble = why }
            guard let self else { return }
            let here = self.keepKey == key
            if case .alsoStaged(let more) = end, here {
                self.busy = nil
                let names = Self.names(more.map { ($0 as NSString).lastPathComponent })
                self.ask(Question(title: more.count == 1 ? "Take \(names) along?" : "Take \(more.count) more files along?",
                                  message: "\(names) \(more.count == 1 ? "is" : "are") staged and \(more.count == 1 ? "isn’t" : "aren’t") part of the \(op). Finishing commits \(more.count == 1 ? "it" : "them") too.",
                                  yes: "Finish with \(more.count == 1 ? "it" : "them")", no: "Not yet", destroys: false), from: v) { [weak self] in self?.finishMerge(op, from: v, also: also.union(more)) }
                return
            }
            if end == .done {
                if here { self.choices = [:]; self.chosenClash = nil } else if let key { Self.kept[key]?.choices = [:] }
                if over { self.told(op == "merge" ? "Merged \(from)" : "The \(op) is finished", n == 0 ? "" : "\(GitWords.number(n, "file")) settled", icon: "commit") }
            }
            self.busy = nil
            self.facts?.branch?.key = ""
            self.refreshRun.now()
        }
    }
    /// Files can disagree without a merge, after a stash was put back.
    private func noRun() { desk.trouble = "No merge is under way here, so there is nothing to finish or stop. Hand the settled files to Git in a shell."; draw() }
    /// Looks first at what of the person's own is in there: the question names what can't stay.
    private func stopMerge(_ op: String, from v: NSView) {
        guard why == nil, let r = repo, let f = facts, f.root == r.root else { return }
        guard let run = f.run else { return noRun() }
        let picked = f.conflicts.contains { $0.state == .settled } || !choices.isEmpty, folder = cwd ?? r.root, d = desk, key = keepKey
        busy = "Looking at the files"
        Git.background({ ChangesWork.strays(root: r.root, gitDir: r.gitDir, run: run) }) { [weak self] look in
            guard let self else { return }
            self.busy = nil
            guard self.keepKey == key else { return }
            guard let look else { d.trouble = "Git didn’t answer. The repository may be busy."; self.draw(); return }
            func names(_ s: [ChangesWork.Stray]) -> String { Self.names(s.map { ($0.path as NSString).lastPathComponent }) }
            let stay = look.own.filter(\.stays), go = look.own.filter { !$0.stays }
            var text = "Everything goes back to how it was before it."
            if picked || !look.settled.isEmpty { text += " What has been settled so far goes too, and can be put back afterwards." }
            if !stay.isEmpty { text += " Your own changes in \(names(stay)) stay" + (stay.contains(where: \.isStaged) ? ", but nothing is staged any more." : ".") }
            if !go.isEmpty { text += " What you changed in \(names(go)) goes too; you can put it back afterwards." }
            self.ask(Question(title: "Stop the \(op)?", message: text, yes: "Stop the \(op)", no: "Go on"), from: v) { [weak self] in
                guard let self, self.mayNow() else { return }
                self.busy = "Stopping"
                Git.background({ ChangesWork.abandon(root: r.root, gitDir: r.gitDir, run: run, named: Set(go.map(\.path))) }) { [weak self] end in
                    GitStatusCenter.shared.refresh(cwd: folder)
                    let kept = Self.names(end.aside.map { ($0 as NSString).lastPathComponent })
                    if let log = end.log { d.aside = (log, kept) }
                    d.trouble = end.why
                    guard let self else { return }
                    if end.why == nil {
                        if self.keepKey == key { self.choices = [:]; self.chosenClash = nil } else if let key { Self.kept[key]?.choices = [:] }
                        self.told("The \(op) is stopped", end.aside.isEmpty ? "Everything is as it was before." : "What you changed in \(kept) was kept: Changes offers to put it back.", icon: "undo")
                    }
                    self.busy = nil
                    self.refreshRun.now()
                }
            }
        }
    }

    // MARK: Asking Claude

    private var canAsk: Bool { context.core != nil && ((context.isClaude && context.session?.status != .exited) || DiffDebug.askAnyTab) }
    /// The words go into Claude's prompt; the person sends them.
    private func askClaude(_ paths: [String]) {
        guard why == nil, canAsk, let core = context.core, !paths.isEmpty else { return }
        core.paste(ConflictParser.prompt(paths: paths, operation: facts?.operation))
        MFocus.backToTerminal(from: page)
        told("In Claude’s prompt", "Send it when you are ready.", icon: "terminal")
    }
}

// MARK: - What is being committed

/// A session's commit in progress: the message, what is ticked, what git is doing. It outlives the page, so closing the
/// panel or looking at another session loses no words.
@MainActor final class CommitDesk {
    private static var all: [String: CommitDesk] = [:]
    static func of(tab: UUID?, root: String?) -> CommitDesk {
        let k = "\(tab?.uuidString ?? "-")|\(root ?? "-")"
        if let d = all[k] { return d }
        if all.count > 40 { all = all.filter { $0.value.isOpen || $0.value.task != nil } }
        let d = CommitDesk()
        all[k] = d
        return d
    }

    private(set) var isOpen = false
    var message = ""
    /// The person wrote in it: a draft that comes later doesn't replace their words.
    var typed = false
    /// What went wrong last, in a sentence.
    var trouble: String?
    /// Committed from here, on this branch, newest first.
    private(set) var done: [ChangesCommit] = []
    var pushed = false
    /// The person's own changes that couldn't stay when a merge was stopped.
    var aside: (log: UndoLog, names: String)?
    private(set) var task: ShipTask?
    private var drafting: ShipTask?
    private var off: Set<String> = [], on: Set<String> = []
    private var branch: String?

    var isDrafting: Bool { drafting != nil }

    /// Cancel and Escape put it away; words the person wrote are there again next time.
    func open() { isOpen = true; off = []; on = []; trouble = nil; if !typed { message = "" } }
    func close() { stopDraft(); isOpen = false; trouble = nil; if !typed || message.isEmpty { message = ""; typed = false } }
    /// A file is in unless it was unticked. Three kinds start unticked: what may be somebody else's, what held changes
    /// before the turn already, and what may hold secrets. What changed inside another repository can't go in at all.
    func picked(_ f: [ChangesFile]) -> [ChangesFile] {
        f.filter { !$0.inRepoOnly && (on.contains($0.path) || (!off.contains($0.path) && $0.group == .claude && !$0.earlier && !($0.kind == .untracked && TurnSnapshots.isSecret($0.path)))) }
    }
    func tick(_ path: String, _ yes: Bool) { if yes { on.insert(path); off.remove(path) } else { off.insert(path); on.remove(path) }; trouble = nil }

    func start() -> ShipTask { let t = ShipTask(); stopDraft(); task = t; trouble = nil; return t }
    func finish(_ t: ShipTask) { if task === t { task = nil } }
    func committed(_ c: ChangesCommit) { done.insert(c, at: 0); if done.count > 5 { done.removeLast() }; typed = false; close(); pushed = false }
    /// Its words are there again for the next try.
    func tookBack(_ c: ChangesCommit, message m: String) { done.removeAll { $0 == c }; if !isOpen { open(); message = m; typed = true } }
    /// Another branch: what was committed and pushed there isn't news here.
    func branchMoved(to b: String?) { if branch != nil, b != branch { done = []; pushed = false }; branch = b }

    func stopDraft() { drafting?.cancel(); drafting = nil }
    func draft(_ work: @escaping (ShipTask) -> ShipClaude.Draft, then: @escaping () -> Void) {
        stopDraft()
        let t = ShipTask()
        drafting = t; typed = false; trouble = nil
        Git.background({ work(t) }) { [weak self] r in
            guard let self, self.drafting === t else { return }
            self.drafting = nil
            switch r {
            case .text(let s): if self.isOpen, !self.typed { self.message = ShipDraft.cleanCommit(s) }
            case .failed(let why): self.trouble = "Claude couldn’t write it: \(why)"
            case .stopped: break
            }
            then()
        }
    }
}
