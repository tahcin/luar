import AppKit

// G2 (spec 9c): the Ship flow. One sheet walks a branch from changes to a watched pull request:
//
//   changes → commit message (drafted by Claude) → commit → push → pull request description (drafted by
//   Claude) → open the pull request with gh → watch its checks → notify on pass, fail or review.
//
// Every step shows its state in the sheet and every running step can be stopped. Nothing outward happens
// without a click: commit, push and creating the pull request each wait for their button (spec 9c "Git
// safety rules"). Mochi never force-pushes; pushing straight to main/master (or the remote's default
// branch) asks again; with nothing staged it offers "Stage all", which asks first.
//
// Drafts come from a one-shot `claude -p` under the session's account (CLAUDE_CONFIG_DIR), off the main
// thread, with a tight prompt over the staged diff (or the branch's commits and diff for the description),
// no tools, no session saved, and a timeout. The user edits the draft in the sheet before anything runs.
// The session's own Claude is never touched.
//
// Checks are watched by PRWatch (GitPRPage.swift) only while this sheet or the Pull request page is open.
// Test instances drive the sheet over MOCHI_SHIP_SOCK (ShipDebug at the end of the file).

// MARK: - Processes the user can stop

/// A running process the user can stop (the sheet's Stop button). Thread-safe.
final class ShipTask: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func cancel() {
        lock.lock()
        cancelled = true
        let p = process
        lock.unlock()
        if let p, p.isRunning { p.terminate() }
    }

    fileprivate func attach(_ p: Process) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if cancelled { return false }
        process = p
        return true
    }
}

/// Runs a process synchronously with a timeout, stdin from `input` (or /dev/null), both pipes drained so a
/// chatty one can't block the other. Never call on the main thread. The same shape as Git.run.
enum ProcRunner {
    static func run(_ exe: String, _ args: [String], cwd: String, env: [String: String], input: Data? = nil,
                    timeout: TimeInterval, task: ShipTask? = nil) -> Git.Output {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        let inPipe = input.map { _ in Pipe() }
        p.standardInput = inPipe ?? FileHandle.nullDevice
        if let task, !task.attach(p) { return Git.Output(status: -1, out: Data(), err: Data("Stopped".utf8), timedOut: false) }
        do { try p.run() } catch {
            return Git.Output(status: -1, out: Data(), err: Data(error.localizedDescription.utf8), timedOut: false)
        }
        // Stopped between attach and launch: terminate now that it runs.
        if task?.isCancelled == true { p.terminate() }
        if let inPipe, let input {
            DispatchQueue.global(qos: .utility).async {
                let h = inPipe.fileHandleForWriting
                _ = fcntl(h.fileDescriptor, F_SETNOSIGPIPE, 1)
                try? h.write(contentsOf: input)
                try? h.close()
            }
        }
        let timedOut = Locked(false)
        let killer = DispatchWorkItem { if p.isRunning { timedOut.set(true); p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)
        let errData = Locked(Data())
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            errData.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            errDone.signal()
        }
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        errDone.wait()
        p.waitUntilExit()
        killer.cancel()
        return Git.Output(status: p.terminationStatus, out: out, err: errData.get(), timedOut: timedOut.get())
    }

    /// PATH for tools Mochi runs on the user's behalf (commit hooks, gh, claude): the app's own plus the usual
    /// install places, since a Finder-launched app's PATH is only /usr/bin:/bin.
    static var userPath: String {
        let own = ProcessInfo.processInfo.environment["PATH"].map { $0 + ":" } ?? ""
        return own + NSHomeDirectory() + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    }

    /// The first output line worth showing for a failure (stderr, else stdout).
    static func reason(_ o: Git.Output, fallback: String) -> String {
        if o.timedOut { return "It took too long and was stopped." }
        for d in [o.err, o.out] {
            let line = String(decoding: d, as: UTF8.self).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty && !$0.hasPrefix("hint:") }
            if let line { return line.count > 240 ? String(line.prefix(239)) + "…" : line }
        }
        return fallback
    }
}

/// git for the steps that write (stage, commit, push): the user's PATH (commit hooks), no prompts, and a
/// handle to stop it. Read-only steps use Git.run.
enum ShipGit {
    static func run(_ args: [String], in root: String, input: Data? = nil, timeout: TimeInterval = 30, task: ShipTask? = nil, index: String? = nil) -> Git.Output {
        if let why = RealData.refusal(git: args, in: root) { return Git.Output(status: -1, out: Data(), err: Data(why.utf8), timedOut: false) }
        guard let git = Git.executable else { return Git.Output(status: -1, out: Data(), err: Data("git is not installed".utf8), timedOut: false) }
        var env = Git.environment(args, index: index)
        env["GIT_EDITOR"] = "true"   // finishing a merge or a rebase keeps git's own message
        return ProcRunner.run(git, ["-C", root, "-c", "core.quotepath=off", "-c", "color.ui=false"] + Git.guarded(args),
                              cwd: root, env: env, input: input, timeout: timeout, task: task)
    }

    /// Sends `tip` to the branch of that name, and nothing else: git works out what a name like HEAD stands for only once
    /// it is connected, and the branch may have been switched by then. `tip` nil: the branch's last commit now.
    /// Never --force or --force-with-lease: a rejected push says so and asks the user to pull.
    static func push(root: String, branch: String, tip: String?, remote: String, setUpstream: Bool, task: ShipTask) -> Git.Output {
        func text(_ o: Git.Output) -> String? { let t = o.text.trimmingCharacters(in: .whitespacesAndNewlines); return o.ok && !t.isEmpty ? t : nil }
        guard let id = tip ?? text(Git.run(["rev-parse", "--verify", "-q", "refs/heads/\(branch)^{commit}"], in: root, timeout: 5)) else {
            return Git.Output(status: -1, out: Data(), err: Data("There is no commit on \(branch).".utf8), timedOut: false)
        }
        let out = run(["push", remote, "\(id):refs/heads/\(branch)"], in: root, timeout: 180, task: task)
        if out.ok, setUpstream {      // what --set-upstream does, which only works with a name
            _ = Git.run(["config", "branch.\(branch).remote", remote], in: root, timeout: 5)
            _ = Git.run(["config", "branch.\(branch).merge", "refs/heads/\(branch)"], in: root, timeout: 5)
        }
        return out
    }

    static func wasRefused(_ out: Git.Output) -> Bool {
        let err = String(decoding: out.err, as: UTF8.self)
        return err.contains("[rejected]") || err.contains("non-fast-forward") || err.contains("fetch first")
    }
}

// MARK: - Drafting with claude -p

enum ShipClaude {
    /// Small and quick is enough for a commit message; MOCHI_SHIP_MODEL overrides it.
    static var model: String { ProcessInfo.processInfo.environment["MOCHI_SHIP_MODEL"] ?? "haiku" }
    static let timeout: TimeInterval = 90

    /// The claude binary: PATH first (a test instance puts a stub there), then the usual install places.
    static var executable: String? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        let dirs = path + [home + "/.local/bin", home + "/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
        return dirs.map { $0 + "/claude" }.first { fm.isExecutableFile(atPath: $0) }
    }

    /// Asked by a page while it draws, so looked up once.
    @MainActor static let installed = executable != nil

    enum Draft: Equatable { case text(String), failed(String), stopped }

    /// One prompt, `input` on stdin, the reply as text. Under `account` (nil or the primary: ~/.claude), so it
    /// spends the session's own account. Never call on the main thread.
    static func draft(prompt: String, input: String, root: String, account: Account?, task: ShipTask) -> Draft {
        guard let claude = executable else { return .failed("Claude Code isn't installed where \(AppName.shown) can find it.") }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ProcRunner.userPath
        // A Mochi started from inside a Claude session must not look like a nested one.
        for k in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CONFIG_DIR", "CLAUDE_CODE_SSE_PORT"] { env.removeValue(forKey: k) }
        if let account, !account.isPrimary { env["CLAUDE_CONFIG_DIR"] = account.dir.path }
        let args = ["-p", prompt, "--model", model, "--tools", "", "--no-session-persistence", "--strict-mcp-config",
                    "--safe-mode", "--output-format", "text"]
        let out = ProcRunner.run(claude, args, cwd: root, env: env, input: Data(input.utf8), timeout: timeout, task: task)
        if task.isCancelled { return .stopped }
        let text = out.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard out.ok, !text.isEmpty else { return .failed(ProcRunner.reason(out, fallback: "Claude didn't answer.")) }
        return .text(text)
    }
}

/// What the drafts are made from, and how their replies are cleaned up. Pure, so it's easy to check.
enum ShipDraft {
    /// The diff given to Claude stops here (a commit message doesn't need more; it keeps the call quick).
    static let diffCap = 48_000

    static func cut(_ s: String, cap: Int = diffCap) -> String {
        guard s.utf8.count > cap else { return s }
        var head = String(decoding: Array(s.utf8.prefix(cap)), as: UTF8.self)
        if let nl = head.lastIndex(of: "\n") { head = String(head[..<nl]) }
        let rest = s.dropFirst(head.count).split(separator: "\n", omittingEmptySubsequences: false).count
        return head + "\n[… diff cut here, \(rest) more lines]\n"
    }

    static func commitPrompt(subjects: [String]) -> String {
        var p = "You write git commit messages. Standard input is `git diff --cached --stat` followed by `git diff --cached` "
            + "for the changes about to be committed (it may be cut short). Write one commit message for them: a summary line "
            + "in the imperative mood of at most 72 characters, then, only if the reason isn't obvious from the summary, a blank "
            + "line and a short body wrapped at 72 columns."
        if !subjects.isEmpty {
            p += " Match the style of this repository's recent commit subjects:\n" + subjects.map { "- " + $0 }.joined(separator: "\n") + "\n"
        }
        return p + " Reply with the commit message only: no preamble, no quotes, no code fences."
    }

    static func prPrompt(base: String?) -> String {
        let against = base.map { "against \($0)" } ?? "of its recent commits"
        return "You write GitHub pull request descriptions. Standard input is the branch's commits (git log) and its diff \(against) "
            + "(it may be cut short). Reply in exactly this form: the first line is the pull request title, at most 72 characters, "
            + "with no \"Title:\" prefix; then a blank line; then the description in GitHub Markdown: two or three sentences on what "
            + "changed and why, then a short \"Changes\" list of the notable changes, then how it was tested if the diff shows it. "
            + "No preamble and no code fence around the reply."
    }

    /// Strips what models add around a message anyway: a code fence, a "Commit message:" label, quotes.
    static func cleanCommit(_ raw: String) -> String {
        var lines = raw.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        if lines.first?.hasPrefix("```") == true { lines.removeFirst() }
        if lines.last?.hasPrefix("```") == true { lines.removeLast() }
        var text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        for label in ["Commit message:", "commit message:", "Message:"] where text.hasPrefix(label) {
            text = String(text.dropFirst(label.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.count > 1, text.first == "\"", text.last == "\"" { text = String(text.dropFirst().dropLast()) }
        return text
    }

    /// The reply's first line is the title, the rest the body.
    static func splitPR(_ raw: String) -> (title: String, body: String) {
        let text = cleanCommit(raw)
        var lines = text.components(separatedBy: "\n")
        var title = lines.isEmpty ? "" : lines.removeFirst()
        for p in ["Title:", "title:", "# "] where title.hasPrefix(p) { title = String(title.dropFirst(p.count)) }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " *#\"`"))
        return (title, lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

// MARK: - What the flow starts from

/// The branch as the flow finds it (read off the main thread when the sheet opens, and again after staging).
struct ShipFacts: Equatable {
    var root: String
    var branch: String?
    var upstream: String?
    /// The branch's last commit.
    var tip: String?
    /// Where a push goes, as `git push` decides it: branch.<name>.pushRemote, remote.pushDefault, then `home`. nil: none.
    var remote: String?
    /// Where the branch comes from: its own remote, else origin, else the only one. Another one than `remote` when
    /// working through a fork.
    var home: String?
    /// The branch is on `remote` already, as far as is known here.
    var isThere = false
    /// The commits `ahead` counts, for `git log`.
    var unpushed: [String] = []
    var staged = 0
    var unstaged = 0
    var conflicts = 0
    /// Commits the remote doesn't have yet (against the upstream, or every remote branch when there's none).
    var ahead = 0
    var behind = 0
    /// The remote's default branch ("main"), from <remote>/HEAD.
    var defaultBranch: String?
    var ghInstalled = false
    /// The push remote is on GitHub. When it isn't (GitLab, self-hosted, a local bare repo), Ship is commit
    /// and push only, decided up front (QA R-3).
    var onGitHub = false
    /// The branch's open pull request, if it has one (a push then updates it).
    var pr: PullRequestState?

    /// Pushing here goes straight to the branch everyone builds on: ask again.
    var isMainline: Bool {
        guard let b = branch else { return false }
        return b == "main" || b == "master" || b == defaultBranch
    }
    /// Whether the first push makes this the branch's upstream. Not through a fork: git keeps the two apart as well.
    var setsUpstream: Bool { upstream == nil && remote == home }
    var baseRef: String? { home.flatMap { r in defaultBranch.map { "\(r)/\($0)" } } }
    var pushTarget: String { "\(remote ?? "origin")/\(branch ?? "HEAD")" }

    /// `lookForPR`: also asks GitHub whether the branch has an open pull request.
    static func read(root: String, lookForPR: Bool = true) -> ShipFacts {
        var f = ShipFacts(root: root)
        let st = Git.run(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"], in: root, timeout: 15)
        let head = GitHeadState.parse(st.out)
        f.branch = head.branch
        f.tip = head.oid
        f.upstream = head.upstream
        f.ahead = head.ahead
        f.behind = head.behind
        for e in Git.parseStatus(st.out).changes {
            if e.kind == .conflicted { f.conflicts += 1; continue }
            if e.kind == .untracked { f.unstaged += 1; continue }
            let c = Array(e.xy)
            if c.first.map({ $0 != "." }) ?? false { f.staged += 1 }
            if c.count > 1, c[1] != "." { f.unstaged += 1 }
        }
        let remotes = Git.run(["remote"], in: root, timeout: 5).text.split(separator: "\n").map(String.init)
        func set(_ key: String) -> String? { Git.run(["config", "--get", key], in: root, timeout: 5).text.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
        let own = f.branch.flatMap { set("branch.\($0).remote") } ?? ""
        f.home = remotes.contains(own) ? own : remotes.contains("origin") ? "origin" : remotes.first
        if !remotes.isEmpty { f.remote = f.branch.flatMap { set("branch.\($0).pushRemote") } ?? set("remote.pushDefault") ?? f.home }
        if let h = f.home {
            let d = Git.run(["symbolic-ref", "--short", "refs/remotes/\(h)/HEAD"], in: root, timeout: 5).text.trimmingCharacters(in: .whitespacesAndNewlines)
            if d.hasPrefix(h + "/") { f.defaultBranch = String(d.dropFirst(h.count + 1)) }
        }
        if let r = f.remote, let b = f.branch {
            // Counted against where it is pushed to, which needn't be where it is pulled from.
            let there = "refs/remotes/\(r)/\(b)"
            if f.upstream == "\(r)/\(b)" { f.isThere = true; f.unpushed = ["@{upstream}..HEAD"] }
            else if Git.run(["rev-parse", "--verify", "-q", there], in: root, timeout: 5).ok {
                f.isThere = true; f.unpushed = [there + "..HEAD"]
                let n = Git.run(["rev-list", "--left-right", "--count", there + "...HEAD"], in: root, timeout: 10).text.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
                f.behind = n.first ?? 0; f.ahead = n.last ?? 0
            } else {
                f.unpushed = ["HEAD", "--not", "--remotes=\(r)"]
                f.behind = 0
                f.ahead = Int(Git.run(["rev-list", "--count"] + f.unpushed, in: root, timeout: 10).text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            }
        }
        f.ghInstalled = GitHub.executable != nil
        f.onGitHub = f.remote.map { GitHub.hasGitHubRemote(root: root, remote: $0) } ?? false
        if lookForPR, f.ghInstalled, f.onGitHub, f.branch != nil, case .pr(let pr) = GitHub.pullRequest(root: root),
           pr.state == .open || pr.state == .draft {
            f.pr = pr
        }
        return f
    }
}

// MARK: - The flow

/// The Ship flow's state: seven steps, what the sheet's body shows, and the buttons. The sheet only draws it.
@MainActor
final class ShipFlow {
    enum StepID: Int, CaseIterable {
        case changes, message, commit, push, describe, open, checks
        var title: String {
            switch self {
            case .changes: return "Changes"
            case .message: return "Commit message"
            case .commit: return "Commit"
            case .push: return "Push"
            case .describe: return "Pull request description"
            case .open: return "Open pull request"
            case .checks: return "Checks"
            }
        }
    }

    enum StepState: Equatable { case pending, running, ready, done, failed, skipped }

    struct Step: Equatable {
        var state: StepState = .pending
        var detail: String?
    }

    /// What the body shows under the steps.
    enum Body: Equatable { case note, commit, pr, checks }

    struct Action {
        let title: String
        let style: MButton.Style
        var symbol: String? = nil
        let run: () -> Void
    }

    let context: SidePanelContext
    let root: String
    private(set) var steps: [StepID: Step] = Dictionary(uniqueKeysWithValues: StepID.allCases.map { ($0, Step()) })
    private(set) var body: Body = .note
    private(set) var note = "Looking at the branch…"
    private(set) var noteIsError = false
    private(set) var facts: ShipFacts?
    private(set) var prNumber: Int?
    private(set) var prURL: URL?
    var commitMessage = ""
    var prTitle = ""
    var prBody = ""
    var prDraft = false
    /// The running step's process (draft, stage, commit, push, create); Stop cancels it.
    private var task: ShipTask?
    private var running: StepID?
    /// Bumped by Stop and by closing, so a result that lands afterwards is dropped.
    private var generation = 0
    private(set) var closed = false

    /// Something changed: redraw. `editorsChanged`: the drafts were replaced (the sheet refills its fields).
    var onChange: ((_ editorsChanged: Bool) -> Void)?
    /// Shows a confirm in the sheet: title, message, the confirming button's title, what it runs.
    var confirm: ((String, String, String, @escaping () -> Void) -> Void)?
    /// Opens the Pull request page (the sheet's "View pull request").
    var openPRPage: (() -> Void)?
    var dismiss: (() -> Void)?

    init(context: SidePanelContext, root: String) {
        self.context = context
        self.root = root
    }

    func step(_ id: StepID) -> Step { steps[id] ?? Step() }

    private func set(_ id: StepID, _ state: StepState, _ detail: String? = nil, keepDetail: Bool = false) {
        var s = steps[id] ?? Step()
        s.state = state
        if !keepDetail { s.detail = detail }
        steps[id] = s
    }

    private func show(_ text: String, error: Bool = false) {
        body = .note
        note = text
        noteIsError = error
    }

    private func changed(editors: Bool = false) { onChange?(editors) }

    // MARK: Start

    func start() {
        set(.changes, .running, "Reading…")
        changed()
        inspect { [weak self] f in self?.begin(f) }
    }

    private func inspect(_ then: @escaping @MainActor (ShipFacts) -> Void) {
        let root = self.root, gen = generation
        Git.background({ ShipFacts.read(root: root) }) { [weak self] f in
            guard let self, !self.closed, gen == self.generation else { return }
            self.facts = f
            then(f)
        }
    }

    private func begin(_ f: ShipFacts) {
        if f.remote != nil, !f.onGitHub {
            // Known before anything runs: no pull request or checks steps to promise.
            set(.describe, .skipped, "Not on GitHub")
            set(.open, .skipped, "Not on GitHub")
            set(.checks, .skipped)
        }
        guard f.branch != nil else {
            set(.changes, .failed, "Not on a branch")
            show("HEAD is detached. Check out a branch (or create one) to ship from it.", error: true)
            return changed()
        }
        if f.conflicts > 0 {
            set(.changes, .failed, "\(f.conflicts) conflicted")
            show("Resolve the merge conflicts first (the Diff page lists them).", error: true)
            return changed()
        }
        if f.staged > 0 {
            set(.changes, .done, Self.count(f.staged, "file") + " staged" + (f.unstaged > 0 ? ", \(f.unstaged) not" : ""))
            return draftCommit()
        }
        if f.unstaged > 0 {
            set(.changes, .ready, "Nothing staged")
            show("Nothing is staged. " + Self.count(f.unstaged, "changed file") + " in the working tree. "
                 + (f.unstaged == 1 ? "Stage it to commit it," : "Stage them all to commit them,")
                 + (f.ahead > 0 ? " or skip the commit and push the \(Self.count(f.ahead, "commit")) already made." : " or stage what you want on the Diff page."))
            return changed()
        }
        set(.changes, .done, "Nothing to commit")
        set(.message, .skipped)
        set(.commit, .skipped)
        readyToPush()
    }

    static func count(_ n: Int, _ word: String) -> String { n == 1 ? "1 \(word)" : "\(n) \(word)s" }

    // MARK: Stage all

    func stageAll() {
        guard let f = facts else { return }
        confirm?("Stage all changes?", "This stages every change in \(Self.count(f.unstaged, "file")), including new untracked files "
                 + "(git add -A). You can still unstage files on the Diff page before committing.", "Stage all") { [weak self] in
            self?.runStageAll()
        }
    }

    private func runStageAll() {
        let root = self.root
        run(.changes, "Staging…", { task in ShipGit.run(["add", "-A"], in: root, task: task) }) { [weak self] out in
            guard let self else { return }
            guard out.ok else {
                self.set(.changes, .ready, "Nothing staged")
                self.show("Staging failed: " + ProcRunner.reason(out, fallback: "git add failed."), error: true)
                return self.changed()
            }
            GitStatusCenter.shared.refresh(cwd: self.context.cwd ?? root)
            self.inspect { [weak self] f in self?.begin(f) }
        }
    }

    func skipCommit() {
        set(.changes, .done, "Not committing")
        set(.message, .skipped)
        set(.commit, .skipped)
        readyToPush()
    }

    // MARK: Commit

    func draftCommit() {
        set(.message, .running, "Claude is drafting…")
        show("Claude is drafting the commit message from the staged diff…")
        changed()
        let root = self.root, account = context.account
        draft(.message, { task -> ShipClaude.Draft in
            let hasHead = Git.run(["rev-parse", "--verify", "-q", "HEAD"], in: root, timeout: 5).ok
            return ChangesWork.draftMessage(root: root, base: Git.base(root: root, hasHead: hasHead), files: nil, account: account, task: task)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .text(let t):
                self.commitMessage = ShipDraft.cleanCommit(t)
                self.set(.message, .ready, "Drafted, edit as you like")
            case .failed(let why):
                self.set(.message, .ready, "Write it yourself")
                self.noteForEditor = "Claude couldn't draft it: \(why)"
            case .stopped:
                self.set(.message, .ready, "Stopped, write it yourself")
            }
            self.body = .commit
            self.changed(editors: true)
        }
    }

    /// A line over an editor when its draft failed (shown by the sheet in the editor's hint).
    private(set) var noteForEditor: String?

    func commit() {
        let message = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            noteForEditor = "Write a commit message first."
            return changed()
        }
        noteForEditor = nil
        set(.message, .done, message.components(separatedBy: "\n").first)
        let root = self.root
        run(.commit, "Committing…", { task -> (Git.Output, String) in
            let out = ShipGit.run(["commit", "-F", "-"], in: root, input: Data((message + "\n").utf8), timeout: 120, task: task)
            let sha = out.ok ? Git.run(["rev-parse", "--short", "HEAD"], in: root, timeout: 5).text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return (out, sha)
        }) { [weak self] result in
            guard let self else { return }
            let (out, sha) = result
            GitStatusCenter.shared.refresh(cwd: self.context.cwd ?? root)
            guard out.ok else {
                self.set(.message, .ready, "Edit and try again")
                self.set(.commit, .failed, "Failed")
                self.body = .commit
                self.noteForEditor = "The commit failed: " + ProcRunner.reason(out, fallback: "git commit failed.")
                return self.changed()
            }
            self.set(.commit, .done, sha.isEmpty ? "Committed" : sha)
            self.facts?.ahead += 1
            self.readyToPush()
        }
    }

    // MARK: Push

    private func readyToPush() {
        guard let f = facts else { return }
        guard f.remote != nil else {
            set(.push, .skipped, "No remote")
            set(.describe, .skipped)
            set(.open, .skipped)
            set(.checks, .skipped)
            show(step(.commit).state == .done ? "Committed. This repository has no remote, so there's nothing to push to."
                 : "This repository has no remote, so there's nothing to push or open a pull request against.")
            return changed()
        }
        if f.ahead == 0 && f.isThere {
            set(.push, .skipped, "Up to date")
            return afterPush()
        }
        set(.push, .ready, f.pushTarget)
        let what = f.ahead > 0 ? Self.count(f.ahead, "commit") : "the branch"
        show("Push \(what) to \(f.pushTarget)" + (!f.isThere ? " (a new branch on \(f.remote ?? "origin"))." : ".")
             + (f.behind > 0 ? " The remote has \(Self.count(f.behind, "commit")) you don't have yet, so the push may be refused: pull first." : "")
             + (f.isMainline ? " This is \(f.branch ?? "main") itself: \(AppName.shown) will ask once more." : "")
             + (f.onGitHub ? "" : " \(f.remote ?? "The remote") isn't on GitHub, so Ship ends with the push (no pull request or checks)."))
        changed()
    }

    func push() {
        guard let f = facts, let branch = f.branch, let remote = f.remote else { return }
        if f.isMainline {
            confirm?("Push straight to \(branch)?", "This pushes your commits to \(remote)/\(branch) directly, without a pull request. "
                     + "\(AppName.shown) never force-pushes.", "Push to \(branch)") { [weak self] in self?.runPush(branch: branch, remote: remote, setUpstream: f.setsUpstream) }
        } else {
            runPush(branch: branch, remote: remote, setUpstream: f.setsUpstream)
        }
    }

    private func runPush(branch: String, remote: String, setUpstream: Bool) {
        let root = self.root
        run(.push, "Pushing…", { task in ShipGit.push(root: root, branch: branch, tip: nil, remote: remote, setUpstream: setUpstream, task: task) }) { [weak self] out in
            guard let self else { return }
            GitStatusCenter.shared.refresh(cwd: self.context.cwd ?? root)
            guard out.ok else {
                let rejected = ShipGit.wasRefused(out)
                self.set(.push, .ready, "Refused")
                self.show(rejected ? "The remote has commits you don't have, so the push was refused. Pull (or rebase) first, then ship again. \(AppName.shown) never force-pushes."
                          : "The push failed: " + ProcRunner.reason(out, fallback: "git push failed."), error: true)
                return self.changed()
            }
            self.set(.push, .done, "\(remote)/\(branch)")
            if setUpstream { self.facts?.upstream = "\(remote)/\(branch)" }
            self.facts?.isThere = true
            self.afterPush()
        }
    }

    // MARK: Pull request

    private func afterPush() {
        guard let f = facts else { return }
        guard f.onGitHub else {
            set(.describe, .skipped, "Not on GitHub")
            set(.open, .skipped, "Not on GitHub")
            set(.checks, .skipped)
            show((step(.push).state == .done ? "Pushed to \(f.pushTarget). " : "Everything is on \(f.pushTarget) already. ")
                 + "\(f.remote ?? "The remote") isn't on GitHub, so \(AppName.shown) can't open a pull request or watch checks for it.")
            return changed()
        }
        if let pr = f.pr {
            set(.describe, .skipped, "Already open")
            set(.open, .done, "#\(pr.number)")
            prNumber = pr.number
            prURL = pr.url
            return watch()
        }
        if f.isMainline {
            set(.describe, .skipped)
            set(.open, .skipped, "On \(f.branch ?? "main")")
            set(.checks, .skipped)
            show(step(.push).state == .done ? "Pushed to \(f.pushTarget). There's no pull request to open from \(f.branch ?? "main") itself."
                 : "Everything is on \(f.pushTarget) already.")
            return changed()
        }
        guard f.ghInstalled else {
            set(.describe, .skipped)
            set(.open, .failed, "Needs GitHub CLI")
            set(.checks, .skipped)
            show("Install the GitHub CLI (gh) and sign in with `gh auth login` to open the pull request from \(AppName.shown).", error: true)
            return changed()
        }
        draftPR()
    }

    func draftPR() {
        guard let f = facts else { return }
        set(.describe, .running, "Claude is drafting…")
        show("Claude is drafting the pull request description from the branch's commits…")
        changed()
        let root = self.root, account = context.account, base = f.baseRef
        draft(.describe, { task -> ShipClaude.Draft in
            PRWork.draft(root: root, base: base, account: account, task: task)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .text(let t):
                (self.prTitle, self.prBody) = ShipDraft.splitPR(t)
                self.set(.describe, .ready, "Drafted, review it")
            case .failed(let why):
                self.prTitle = self.commitMessage.components(separatedBy: "\n").first ?? ""
                self.set(.describe, .ready, "Write it yourself")
                self.noteForEditor = "Claude couldn't draft it: \(why)"
            case .stopped:
                self.set(.describe, .ready, "Stopped, write it yourself")
            }
            self.set(.open, .ready)
            self.body = .pr
            self.changed(editors: true)
        }
    }

    func createPR() {
        guard let f = facts, let branch = f.branch else { return }
        let title = prTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            noteForEditor = "Give the pull request a title first."
            return changed()
        }
        noteForEditor = nil
        set(.describe, .done, title)
        let root = self.root, body = prBody, draft = prDraft
        let base = f.defaultBranch
        run(.open, "Opening…", { task in PRWork.create(root: root, ship: f, branch: branch, base: base, title: title, body: body, draft: draft, task: task) }) { [weak self] out in
            guard let self else { return }
            guard out.ok else {
                self.set(.describe, .ready, "Edit and try again")
                self.set(.open, .failed, "Failed")
                self.body = .pr
                self.noteForEditor = GitHub.isSignedOut(out) ? "gh isn't signed in. Run `gh auth login` in a terminal, then try again."
                    : "gh couldn't open it: " + ProcRunner.reason(out, fallback: "gh pr create failed.")
                return self.changed()
            }
            let url = PRWork.made(out)
            self.prURL = url
            self.prNumber = url.flatMap { Int($0.lastPathComponent) }
            self.set(.open, .done, self.prNumber.map { "#\($0)" } ?? "Opened")
            GitStatusCenter.shared.refresh(cwd: self.context.cwd ?? root)
            self.watch()
        }
    }

    // MARK: Checks

    private(set) var checks: [PRCheck] = []
    private var watching = false

    private func watch() {
        guard let branch = facts?.branch else { return }
        set(.checks, .running, "Waiting for checks…")
        body = .checks
        watching = true
        if let n = prNumber { PRWatch.shared.track(root: root, branch: branch, number: n, tab: context.tabId) }
        PRWatch.shared.subscribe(self, key: PRWatch.Key(root: root, branch: branch), fast: true) { [weak self] snap in
            self?.checksChanged(snap)
        }
        changed()
    }

    private func checksChanged(_ snap: PRWatch.Snapshot) {
        guard !closed else { return }
        if prURL == nil { prURL = snap.detail?.url }
        checks = snap.checks
        let s = PRCheck.summary(snap.checks)
        if snap.checks.isEmpty {
            set(.checks, snap.checksLoaded ? .done : .running, snap.checksLoaded ? "None reported" : "Waiting for checks…")
        } else if s.failed > 0 {
            set(.checks, .failed, "\(s.failed) failed, \(s.passed) passed")
        } else if s.pending > 0 {
            set(.checks, .running, "\(s.passed) of \(snap.checks.count) passed")
        } else {
            set(.checks, .done, "All \(Self.count(s.passed, "check")) passed")
        }
        changed()
    }

    // MARK: Running steps

    /// Runs `work` off the main thread as `id`'s process; Stop cancels it and drops the result.
    private func run<T>(_ id: StepID, _ label: String, _ work: @escaping (ShipTask) -> T, then: @escaping @MainActor (T) -> Void) {
        let task = ShipTask()
        self.task = task
        running = id
        let gen = generation
        set(id, .running, label)
        changed()
        Git.queue.async {
            let value = work(task)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, gen == self.generation, !task.isCancelled else { return }
                    self.task = nil
                    self.running = nil
                    then(value)
                }
            }
        }
    }

    private func draft(_ id: StepID, _ work: @escaping (ShipTask) -> ShipClaude.Draft, then: @escaping @MainActor (ShipClaude.Draft) -> Void) {
        noteForEditor = nil
        run(id, "Claude is drafting…", work, then: then)
    }

    var isRunning: Bool { running != nil }

    /// Stop: the running process ends and its step goes back to waiting for the user.
    func stop() {
        guard let id = running else { return }
        task?.cancel()
        task = nil
        running = nil
        generation += 1
        switch id {
        case .changes:
            set(.changes, .ready, "Stopped")
        case .message:
            set(.message, .ready, "Stopped, write it yourself")
            body = .commit
            changed(editors: true)
            return
        case .describe:
            set(.describe, .ready, "Stopped, write it yourself")
            set(.open, .ready)
            body = .pr
            changed(editors: true)
            return
        case .commit:
            set(.commit, .pending)
            set(.message, .ready, "Stopped")
            body = .commit
        case .push:
            set(.push, .ready, "Stopped")
            show("The push was stopped. Push again when you're ready.")
        case .open:
            set(.open, .ready, "Stopped")
            set(.describe, .ready)
            body = .pr
        case .checks:
            break
        }
        changed()
    }

    /// The sheet closed: anything running is stopped, watching ends. A push or commit already sent can't be
    /// recalled; stopping it mid-way leaves git consistent (the remote takes all or nothing).
    func close() {
        guard !closed else { return }
        closed = true
        if running == .message || running == .describe || running == .changes { task?.cancel() }
        generation += 1
        PRWatch.shared.unsubscribe(self)
    }

    // MARK: Buttons

    /// Stop while something runs, else Cancel or Close (laid out next to the primary button).
    var leading: Action {
        if isRunning, running != .checks {
            return Action(title: "Stop", style: .secondary, symbol: "stop.fill") { [weak self] in self?.stop() }
        }
        let pushSettled = step(.push).state == .done || step(.push).state == .skipped
        let done = (step(.checks).state != .pending && pushSettled) || step(.open).state == .done
        return Action(title: done ? "Close" : "Cancel", style: .secondary) { [weak self] in self?.dismiss?() }
    }

    /// The right buttons; the last one is the primary.
    var trailing: [Action] {
        if isRunning { return [] }
        if step(.changes).state == .ready, let f = facts, f.unstaged > 0 {
            var a: [Action] = []
            if f.ahead > 0 { a.append(Action(title: "Skip commit", style: .ghost) { [weak self] in self?.skipCommit() }) }
            a.append(Action(title: "Stage all…", style: .primary, symbol: "plus") { [weak self] in self?.stageAll() })
            return a
        }
        if step(.message).state == .ready {
            return [Action(title: "Draft again", style: .ghost, symbol: "sparkles") { [weak self] in self?.draftCommit() },
                    Action(title: "Commit", style: .primary) { [weak self] in self?.commit() }]
        }
        if step(.push).state == .ready {
            return [Action(title: "Push", style: .primary, symbol: "arrow.up") { [weak self] in self?.push() }]
        }
        if step(.describe).state == .ready || step(.open).state == .ready {
            return [Action(title: "Draft again", style: .ghost, symbol: "sparkles") { [weak self] in self?.draftPR() },
                    Action(title: "Create pull request", style: .primary) { [weak self] in self?.createPR() }]
        }
        if prNumber != nil {
            var a: [Action] = []
            if let u = prURL { a.append(Action(title: "Open on GitHub", style: .ghost, symbol: "arrow.up.right") { SafeOpen.web(u) }) }
            a.append(Action(title: "View pull request", style: .primary) { [weak self] in self?.openPRPage?(); self?.dismiss?() })
            return a
        }
        return []
    }
}

// MARK: - The sheet

/// The Ship sheet's content: the steps (rows with a status dot and a detail), a body that is the editor for
/// the step waiting on the user (or a note, or the checks), and the buttons. A fixed height, so nothing
/// jumps as steps advance (spec 9b.7); one surface with the title (DESIGN.md §3b).
@MainActor
final class ShipSheetView: NSView {
    static let width: CGFloat = DT.Space.s32 * 19
    private static let bodyHeight = DT.Size.row * 6
    static let height = DT.Size.row * CGFloat(ShipFlow.StepID.allCases.count) + DT.Space.s16 + bodyHeight
        + DT.Space.s24 + DT.Size.control + DT.Space.s24

    let flow: ShipFlow
    private var rows: [ShipFlow.StepID: MRow] = [:]
    private let noteLabel = ShipLabel(style: .body, wraps: true)
    private let hint = ShipLabel(style: .footnote, wraps: true)
    private let commitArea = MTextArea(font: DT.font(.mono), placeholder: "Commit message")
    private let titleField = MTextField(placeholder: "Pull request title")
    private let prArea = MTextArea(font: DT.font(.body), placeholder: "Description (Markdown)")
    private lazy var draftBox = MCheckbox(isChecked: false, label: "Open as draft") { [weak self] on in self?.flow.prDraft = on }
    private let draftLabel = ShipLabel(style: .body)
    private let checksList = NSStackView()
    private let checksScroll = NSScrollView()
    private var checkRows: [String: MRow] = [:]
    private var leadingButton: MButton?
    private var trailingButtons: [MButton] = []
    private var buttonKey = ""

    init(flow: ShipFlow) {
        self.flow = flow
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))
        for id in ShipFlow.StepID.allCases {
            let r = MRow(id.title, leading: .status(.idle))
            r.setAccessibilityIdentifier("ship.step.\(id.rawValue)")
            rows[id] = r
            addSubview(r)
        }
        noteLabel.textColor = DT.text
        draftLabel.stringValue = "Open as draft"
        draftLabel.textColor = DT.text
        commitArea.onChange = { [weak self] t in self?.flow.commitMessage = t }
        commitArea.onSubmit = { [weak self] in self?.pressPrimary() }
        titleField.onChange = { [weak self] t in self?.flow.prTitle = t }
        titleField.onSubmit = { [weak self] _ in self?.pressPrimary() }
        prArea.onChange = { [weak self] t in self?.flow.prBody = t }
        prArea.onSubmit = { [weak self] in self?.pressPrimary() }
        checksList.orientation = .vertical
        checksList.alignment = .width
        checksList.spacing = 0
        let doc = ShipFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        pin(checksList, in: doc)
        checksScroll.documentView = doc
        checksScroll.drawsBackground = false
        checksScroll.borderType = .noBorder
        checksScroll.hasVerticalScroller = true
        checksScroll.autohidesScrollers = true
        MScroll.install(checksScroll)
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: checksScroll.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: checksScroll.contentView.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: checksScroll.contentView.widthAnchor),
        ])
        for v in [noteLabel, hint, commitArea, titleField, prArea, draftBox, draftLabel, checksScroll] as [NSView] { addSubview(v) }
        flow.onChange = { [weak self] editors in self?.render(editors: editors) }
        render(editors: true)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var fittingSize: NSSize { NSSize(width: Self.width, height: Self.height) }

    // MARK: Layout

    private var inner: NSRect { NSRect(x: MSheet.bodyInset, y: 0, width: bounds.width - MSheet.bodyInset * 2, height: bounds.height) }
    private var bodyTop: CGFloat { DT.Size.row * CGFloat(ShipFlow.StepID.allCases.count) + DT.Space.s16 }

    override func layout() {
        super.layout()
        // Rows bleed 8 into the inset so their dots sit on the title's 24 pt line.
        var y: CGFloat = 0
        for id in ShipFlow.StepID.allCases {
            rows[id]?.frame = NSRect(x: MSheet.bodyInset - DT.Space.s8, y: y, width: bounds.width - (MSheet.bodyInset - DT.Space.s8) * 2, height: DT.Size.row)
            y += DT.Size.row
        }
        let r = inner
        let top = bodyTop
        let hintH = hint.isHidden ? 0 : ceil(hint.sizeThatFits(NSSize(width: r.width, height: .greatestFiniteMagnitude)).height)
        let hintBlock = hintH > 0 ? hintH + DT.Space.s8 : 0
        noteLabel.frame = NSRect(x: r.minX, y: top, width: r.width, height: Self.bodyHeight)
        commitArea.frame = NSRect(x: r.minX, y: top, width: r.width, height: Self.bodyHeight - hintBlock)
        titleField.frame = NSRect(x: r.minX, y: top, width: r.width, height: DT.Size.control)
        let boxRow = DT.Size.leadingSlot
        let prTop = top + DT.Size.control + DT.Space.s8
        prArea.frame = NSRect(x: r.minX, y: prTop, width: r.width, height: Self.bodyHeight - (prTop - top) - boxRow - DT.Space.s8 - hintBlock)
        draftBox.frame = NSRect(x: r.minX, y: prArea.frame.maxY + DT.Space.s8, width: boxRow, height: boxRow)
        draftLabel.frame = NSRect(x: draftBox.frame.maxX + DT.Space.s8, y: draftBox.frame.minY, width: r.width / 2, height: boxRow)
        hint.frame = NSRect(x: r.minX, y: top + Self.bodyHeight - hintH, width: r.width, height: hintH)
        checksScroll.frame = NSRect(x: r.minX - DT.Space.s8, y: top, width: r.width + DT.Space.s16, height: Self.bodyHeight)
        // Footer, right-aligned 8 apart like every sheet (DESIGN §4, QA R-4): the primary at the right edge,
        // Cancel / Stop / Close next to it, any extra action (Draft again, Skip commit) before those.
        let fy = bounds.height - DT.Space.s24 - DT.Size.control
        var order: [NSView] = []
        if let primary = trailingButtons.last { order.append(primary) }
        if let b = leadingButton { order.append(b) }
        order += trailingButtons.dropLast().reversed()
        var x = r.maxX
        for b in order {
            let w = b.intrinsicContentSize.width
            x -= w
            b.frame = NSRect(x: x, y: fy, width: w, height: DT.Size.control)
            x -= DT.Space.s8
        }
    }

    // MARK: Render

    private func render(editors: Bool) {
        for id in ShipFlow.StepID.allCases {
            guard let row = rows[id] else { continue }
            let s = flow.step(id)
            let status = Self.status(s.state)
            if case .status(let old) = row.leading, old == status {} else { row.leading = .status(status) }
            let detail = s.state == .skipped ? (s.detail ?? "Skipped") : s.detail
            if row.detail != detail { row.detail = detail }
            row.titleColor = s.state == .pending || s.state == .skipped ? DT.muted : nil
            row.setAccessibilityValue("\(id.title): \(Self.word(s.state))" + (detail.map { ", \($0)" } ?? ""))
        }
        if editors {
            if commitArea.string != flow.commitMessage { commitArea.string = flow.commitMessage }
            if titleField.stringValue != flow.prTitle { titleField.stringValue = flow.prTitle }
            if prArea.string != flow.prBody { prArea.string = flow.prBody }
            draftBox.isChecked = flow.prDraft
        }
        let body = flow.body
        let busyDraft = flow.isRunning && (flow.step(.message).state == .running || flow.step(.describe).state == .running)
        setShown(noteLabel, body == .note || busyDraft)
        setShown(commitArea, body == .commit && !busyDraft)
        for v in [titleField, prArea, draftBox, draftLabel] as [NSView] { setShown(v, body == .pr && !busyDraft) }
        setShown(checksScroll, body == .checks)
        noteLabel.stringValue = flow.note
        noteLabel.textColor = flow.noteIsError ? DT.danger : DT.text
        hint.stringValue = flow.noteForEditor ?? ""
        hint.textColor = DT.danger
        setShown(hint, (body == .commit || body == .pr) && !busyDraft && flow.noteForEditor != nil)
        let editable = !flow.isRunning
        commitArea.isEditable = editable
        prArea.isEditable = editable
        titleField.isEnabled = editable
        if body == .checks { renderChecks() }
        renderButtons()
        needsLayout = true
        // A fresh draft: the caret goes into it, so the user can edit straight away.
        if editors, !flow.isRunning, window != nil {
            if body == .commit { commitArea.focus() } else if body == .pr { titleField.focus() }
        }
    }

    private func setShown(_ v: NSView, _ shown: Bool) {
        guard v.isHidden == shown else { return }
        if shown { v.isHidden = false; MMotion.appear(v) } else { v.isHidden = true }
    }

    private func renderChecks() {
        let checks = flow.checks
        var next: [NSView] = []
        var keep: [String: MRow] = [:]
        if checks.isEmpty {
            let key = "empty"
            let r = checkRows[key] ?? MRow("Checks usually start within a minute of the push.", leading: .symbol("clock"))
            r.titleColor = DT.muted
            keep[key] = r
            next.append(r)
        }
        for c in checks {
            let r = checkRows[c.id] ?? MRow(c.name, leading: .status(c.status))
            if case .status(let old) = r.leading, old == c.status {} else { r.leading = .status(c.status) }
            r.subtitle = c.workflow.isEmpty || c.workflow == c.name ? nil : c.workflow
            r.detail = c.label
            if let link = c.link { r.onClick = { OpenRouter.open(.web(link)) } }
            keep[c.id] = r
            next.append(r)
        }
        checkRows = keep
        if checksList.arrangedSubviews.map(ObjectIdentifier.init) != next.map(ObjectIdentifier.init) {
            MMotion.list(in: checksList) {
                checksList.arrangedSubviews.forEach { $0.removeFromSuperview() }
                next.forEach { checksList.addArrangedSubview($0) }
            }
        }
    }

    private func renderButtons() {
        let lead = flow.leading, trail = flow.trailing
        let key = ([lead.title] + trail.map(\.title)).joined(separator: "|")
        guard key != buttonKey else { return }
        buttonKey = key
        leadingButton?.removeFromSuperview()
        trailingButtons.forEach { $0.removeFromSuperview() }
        let lb = MButton(lead.title, style: lead.style, symbol: lead.symbol) { [weak self] in self?.flow.leading.run() }
        lb.setAccessibilityIdentifier("ship.button.leading")
        addSubview(lb)
        leadingButton = lb
        trailingButtons = trail.enumerated().map { i, a in
            let b = MButton(a.title, style: a.style, symbol: a.symbol, shortcut: i == trail.count - 1 && a.style == .primary ? "⌘↩" : nil) { [weak self] in
                guard let self, let now = self.flow.trailing.first(where: { $0.title == a.title }) else { return }
                now.run()
            }
            addSubview(b)
            return b
        }
    }

    /// ⌘Return presses the primary button, from the editors or anywhere in the sheet.
    func pressPrimary() {
        guard !flow.isRunning, let a = flow.trailing.last, a.style == .primary else { return }
        a.run()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, event.keyCode == 36 || event.keyCode == 76 {
            pressPrimary()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    static func status(_ s: ShipFlow.StepState) -> MStatus {
        switch s {
        case .pending, .skipped: return .idle
        case .running: return .working
        case .ready: return .waiting
        case .done: return .done
        case .failed: return .exited
        }
    }

    static func word(_ s: ShipFlow.StepState) -> String {
        switch s {
        case .pending: return "not yet"
        case .running: return "running"
        case .ready: return "waiting for you"
        case .done: return "done"
        case .failed: return "failed"
        case .skipped: return "skipped"
        }
    }

    // MARK: Debug

    func debugState() -> String {
        var lines = ShipFlow.StepID.allCases.map { id -> String in
            let s = flow.step(id)
            return "\(id) \(s.state)" + (s.detail.map { " · \($0)" } ?? "")
        }
        lines.append("body \(flow.body) running=\(flow.isRunning)")
        if !noteLabel.isHidden { lines.append("note: " + flow.note) }
        if !hint.isHidden { lines.append("hint: " + hint.stringValue) }
        if flow.body == .commit { lines.append("message: " + flow.commitMessage.replacingOccurrences(of: "\n", with: "\\n")) }
        if flow.body == .pr {
            lines.append("title: " + flow.prTitle)
            lines.append("body: " + flow.prBody.replacingOccurrences(of: "\n", with: "\\n"))
            lines.append("draft: \(flow.prDraft)")
        }
        if flow.body == .checks { lines.append("checks: " + flow.checks.map { "\($0.name)=\($0.bucket)" }.joined(separator: ", ")) }
        lines.append("buttons: [\(flow.leading.title)] " + flow.trailing.map { "[\($0.title)]" }.joined(separator: " "))
        if let d = ShipDebug.dialog(in: self) { lines.append(ShipDebug.describe(d)) }
        return lines.joined(separator: "\n")
    }

    func press(_ title: String) -> Bool {
        if flow.leading.title == title { flow.leading.run(); return true }
        guard let a = flow.trailing.first(where: { $0.title == title }) else { return false }
        a.run()
        return true
    }
}

/// A non-editing label for the sheet and the PR page (body or footnote, muted by default, wrapping or not).
final class ShipLabel: NSTextField {
    init(style: DT.TextStyle, wraps: Bool = false) {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        font = DT.font(style)
        textColor = DT.muted
        lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        usesSingleLineMode = !wraps
        cell?.wraps = wraps
        maximumNumberOfLines = wraps ? 0 : 1
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        if wraps { setContentCompressionResistancePriority(.required, for: .vertical) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        if maximumNumberOfLines == 0, abs(preferredMaxLayoutWidth - bounds.width) > 0.5 {
            preferredMaxLayoutWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }
}

final class ShipFlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - A multi-line text field

/// A multi-line text input with MTextField's look: panel fill, line2 hairline, control corners, and a muted
/// hairline while editing (the 2 pt ring only while navigating by keyboard). ⌘Return calls `onSubmit`.
@MainActor
final class MTextArea: NSView, NSTextViewDelegate {
    private let scroll = NSScrollView()
    private let text = AreaTextView()
    private let placeholder: String
    var onChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?
    var isEditable = true { didSet { text.isEditable = isEditable; needsDisplay = true } }
    fileprivate var isFocused = false { didSet { needsDisplay = true } }

    var string: String {
        get { text.string }
        set { text.string = newValue; text.needsDisplay = true }
    }

    init(font: NSFont, placeholder: String) {
        self.placeholder = placeholder
        super.init(frame: .zero)
        text.owner = self
        text.font = font
        text.textColor = DT.text
        text.insertionPointColor = DT.text
        text.isRichText = false
        text.allowsUndo = true
        text.drawsBackground = false
        text.focusRingType = .none
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.textContainerInset = NSSize(width: DT.Space.s4, height: DT.Space.s8)
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.delegate = self
        text.setAccessibilityLabel(placeholder)
        text.placeholderText = placeholder
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        MScroll.install(scroll)
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        // Right: the knob's band (outside the clip) is the text's margin, clear of the knob.
        let r = bounds.insetBy(dx: 0, dy: DT.Space.hairline)
        scroll.frame = NSRect(x: DT.Space.s4, y: r.minY, width: max(0, r.width - DT.Space.s4 - MScroll.innerTrailing(DT.Space.s4)), height: r.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds, radius = DT.Radius.control
        MDraw.shape(r, radius: radius, fill: isEditable ? DT.panel : DT.wash, stroke: isFocused ? DT.muted : DT.line2)
        if isFocused && KeyboardNav.active { MDraw.focusRing(r, radius: radius) }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func mouseDown(with event: NSEvent) { focus() }

    @discardableResult
    func focus() -> Bool { window?.makeFirstResponder(text) ?? false }

    func textDidChange(_ notification: Notification) { onChange?(text.string) }

    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)), NSApp.currentEvent?.modifierFlags.contains(.command) == true {
            onSubmit?()
            return true
        }
        return false
    }

    private final class AreaTextView: NSTextView {
        weak var owner: MTextArea?
        /// NSTextView's placeholder (private API name, public behaviour): drawn in the muted ink while empty.
        @objc var placeholderAttributedString: NSAttributedString?
        var placeholderText: String = "" {
            didSet {
                placeholderAttributedString = NSAttributedString(string: placeholderText, attributes: [.font: font ?? DT.font(.body), .foregroundColor: DT.muted])
            }
        }
        override func becomeFirstResponder() -> Bool {
            let ok = super.becomeFirstResponder()
            if ok { owner?.isFocused = true }
            return ok
        }
        override func resignFirstResponder() -> Bool {
            let ok = super.resignFirstResponder()
            if ok { owner?.isFocused = false }
            return ok
        }
    }
}

// MARK: - Entry points

@MainActor
enum GitShip {
    /// The sheet on screen, if any (one at a time).
    private(set) static weak var sheetView: ShipSheetView?

    /// Whether a header offers Ship: on a branch, with changes, unpushed commits, or a branch never pushed
    /// (and not one sitting on main with nothing new).
    static func offersShip(_ s: GitChipState) -> Bool {
        guard let b = s.head.branch else { return false }
        if s.head.changes > 0 || s.head.ahead > 0 { return true }
        return s.head.upstream == nil && s.head.oid != nil && b != "main" && b != "master"
    }

    /// Opens the Ship sheet for a session (MainWindow resolves which one from a header or the selection).
    static func present(context: SidePanelContext, in window: NSWindow, openPRPage: @escaping () -> Void) {
        guard let cwd = context.cwd else { return }
        // The new look has no sheet: committing happens at the top of the Changes page.
        if Look.akari { GitPages.commit(context.tabId, .commit); return }
        if let open = sheetView, open.window != nil, MSheet.current != nil { return }
        let branch = GitStatusCenter.shared.state(forCwd: cwd)?.head.branch
        Git.background({ Git.repo(containing: cwd) }) { repo in
            guard let repo else {
                if let w = NSApp.keyWindow ?? Optional(window) { MToast.show("This folder isn't a git repository.", symbol: "exclamationmark.triangle", in: w) }
                return
            }
            let flow = ShipFlow(context: context, root: repo.root)
            let view = ShipSheetView(flow: flow)
            let sheet = MSheet.present(view, in: window, width: ShipSheetView.width, title: branch.map { "Ship \($0)" } ?? "Ship",
                                       onDismiss: { flow.close() })
            flow.dismiss = { [weak sheet] in sheet?.dismiss() }
            flow.openPRPage = openPRPage
            flow.confirm = { [weak view] title, message, button, run in
                guard let view else { return }
                PageDialog.present(in: view, title: title, message: message, buttons: [("Cancel", .secondary), (button, .primary)]) { i, _ in
                    if i == 1 { run() }
                }
            }
            sheetView = view
            // The editors only take the caret on purpose (FocusField), so the sheet itself holds the keyboard
            // until a draft lands: Esc closes it and nothing reaches the terminal behind.
            if let fr = window.firstResponder as? NSView, fr === sheet || fr.isDescendant(of: sheet) {} else { window.makeFirstResponder(sheet) }
            flow.start()
        }
    }

    /// Opens Ship for the window's selected session, from any view in it (the Diff page's header button).
    static func present(from view: NSView) {
        MainWindowController.existing?.showShip(cwd: nil)
    }

    /// The Diff page's header button (G5's owner adds it to the Diff header's accessories).
    static func diffHeaderButton(from view: NSView) -> MIconButton {
        MIconButton(GitShipChip.symbol, label: "Ship: commit, push and open a pull request", size: .row) { [weak view] in
            if let view { present(from: view) }
        }
    }
}

// MARK: - Debug socket

/// Drives the Ship sheet and the Pull request page from scripts in test instances (MOCHI_SHIP_SOCK=<path>,
/// with --debug-control). One command per connection, a one-line or multi-line reply:
///
///   ship [cwd] | state | press <button title> | dialog [button title] | set message|title|body <text> (\n unescaped)
///   | draft on|off | close | pr <state|refresh|fixci|address|merge|log <check>|comment <n>> | watch
///   | key <digit> (runs the View menu's ⌥⌘digit item) | menu (the View menu's page items) | togglepanel
@MainActor
enum ShipDebug {
    private static var source: DispatchSourceRead?

    static func attach() {
        guard source == nil, CommandLine.arguments.contains("--debug-control"),
              let path = ProcessInfo.processInfo.environment["MOCHI_SHIP_SOCK"] else { return }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(raw.count - 1))) }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0, listen(fd, 4) == 0 else { close(fd); return }
        chmod(path, 0o600)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        src.setEventHandler {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            MainActor.assumeIsolated { serve(client) }
        }
        src.resume()
        source = src
    }

    private static func serve(_ fd: Int32) {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while !data.contains(10) {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        let reply = handle(line.split(separator: " ", maxSplits: 2).map(String.init)) + "\n"
        _ = reply.utf8CString.withUnsafeBytes { write(fd, $0.baseAddress, $0.count - 1) }
        close(fd)
    }

    private static func pageItems() -> [NSMenuItem] {
        NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).filter {
            $0.action == #selector(MainWindowController.showPanelPage(_:)) || MainMenu.command(of: $0.identifier)?.id.page != nil
        } ?? []
    }

    private static func handle(_ a: [String]) -> String {
        guard let cmd = a.first else { return "error: empty" }
        let sheet = GitShip.sheetView
        func unescape(_ s: String) -> String { s.replacingOccurrences(of: "\\n", with: "\n") }
        switch cmd {
        case "ship":
            MainWindowController.existing?.showShip(cwd: a.count > 1 ? a[1...].joined(separator: " ") : nil)
            return "ok"
        case "state":
            guard let sheet, sheet.window != nil else { return "no sheet" }
            return sheet.debugState()
        case "press":
            guard let sheet, a.count > 1 else { return "error: press <title>" }
            return sheet.press(a[1...].joined(separator: " ")) ? "ok" : "error: no such button"
        case "dialog":
            let host: NSView? = sheet?.window != nil ? sheet : PullRequestPage.current?.view
            guard let host, let d = dialog(in: host) else { return "no dialog" }
            if a.count > 1 { return press(a[1...].joined(separator: " "), in: d) ? "ok" : "error: no such button" }
            return describe(d)
        case "set":
            guard let sheet, a.count > 2 else { return "error: set message|title|body <text>" }
            let t = unescape(a[2])
            switch a[1] {
            case "message": sheet.flow.commitMessage = t
            case "title": sheet.flow.prTitle = t
            case "body": sheet.flow.prBody = t
            default: return "error: set message|title|body"
            }
            sheet.flow.onChange?(true)
            return "ok"
        case "draft":
            guard let sheet else { return "no sheet" }
            sheet.flow.prDraft = a.count > 1 && a[1] == "on"
            sheet.flow.onChange?(true)
            return "ok"
        case "close":
            MSheet.current?.dismiss()
            return "ok"
        case "pr":
            guard let page = PullRequestPage.current else { return "no pr page" }
            return page.debug(Array(a.dropFirst()).joined(separator: " ").split(separator: " ", maxSplits: 1).map(String.init))
        case "watch":
            return PRWatch.shared.debugState()
        case "key":
            // Sent straight to the window: a test instance is never key, so the menu's responder chain finds nothing.
            guard a.count > 1, let wc = MainWindowController.existing else { return "error: key <digit>" }
            guard let item = pageItems().first(where: { $0.keyEquivalent == a[1] }), wc.validateMenuItem(item) else { return "handled=false" }
            wc.showPanelPage(item)
            return "handled=true"
        case "menu":
            return pageItems().map { "\($0.tag) \($0.title) ⌥⌘\($0.keyEquivalent)" }.joined(separator: "\n")
        case "chips":
            func walk(_ v: NSView) -> [GitChips] { (v as? GitChips).map { [$0] } ?? v.subviews.flatMap(walk) }
            guard let root = MainWindowController.existing?.window?.contentView else { return "no window" }
            return walk(root).map { c in
                let s = c.shown
                return "\(c.isHidden ? "hidden" : "shown") cwd=\((c.shownCwd as NSString?)?.lastPathComponent ?? "-") branch=\(s?.head.displayBranch ?? "-") "
                    + "changes=\(s?.head.changes ?? 0) ahead=\(s?.head.ahead ?? 0) upstream=\(s?.head.upstream ?? "-") pr=\(s?.pr.map { "#\($0.number)" } ?? "-") ship=\(c.showsShip)"
            }.joined(separator: "\n")
        case "togglepanel":
            MainWindowController.existing?.toggleInspectorPane(nil)
            return "ok"
        default:
            return "error: unknown \(cmd)"
        }
    }

    static func dialog(in host: NSView) -> PageDialog? { host.subviews.compactMap { $0 as? PageDialog }.last }

    static func describe(_ d: PageDialog) -> String {
        func texts(_ v: NSView) -> [String] {
            v.subviews.flatMap { s -> [String] in
                if let t = s as? NSTextField { return [t.stringValue] }
                if let b = s as? MButton { return ["[\(b.title)]"] }
                return texts(s)
            }
        }
        return "dialog: " + texts(d).joined(separator: " | ")
    }

    static func press(_ title: String, in d: PageDialog) -> Bool {
        func find(_ v: NSView) -> MButton? {
            for s in v.subviews {
                if let b = s as? MButton, b.title == title { return b }
                if let b = find(s) { return b }
            }
            return nil
        }
        return find(d)?.accessibilityPerformPress() ?? false
    }
}
