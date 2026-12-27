import Foundation
import AppKit
import Combine
import Darwin

// The live-session model behind the Luar Terminal sidebar (spec 4, 5.2, 5.3, 7).
//
// Live sessions = Luar-spawned ptys ⨝ <configDir>/sessions/<pid>.json, joined by pid: the Claude pid
// is the tab's shell itself (when zsh execs claude) or one of its descendants. Everything else found in
// any account's sessions/ folder is an "outside Luar" session.
//
// On-disk facts this relies on (Claude Code 2.1.299 / 2.1.302, checked 2026-10-18):
// - sessions/<pid>.json: pid, sessionId, cwd, startedAt (epoch ms), procStart (process start time,
//   "Sun Oct 18 02:19:00 2026", UTC), version, kind ("interactive"), entrypoint ("cli" | "claude-desktop"),
//   name, nameSource ("user" | "derived"), nameSince, status ("busy" | "idle"), updatedAt,
//   statusUpdatedAt (epoch ms), plus peerProtocol, peerFeatures, pidDomain, messagingSocketPath and,
//   for the desktop app, hostSessionId. A sibling <pid>.<hash>.key file is a secret: never read it.
// - projects/<encoded cwd>/<sessionId>.jsonl is the transcript; the encoding replaces every character
//   that isn't an ASCII letter or digit with "-" ("/Users/a/my.app" → "-Users-a-my-app").
// - projects/<encoded cwd>/<sessionId>/subagents/agent-<agentId>.jsonl, one per subagent, with
//   agent-<agentId>.meta.json beside it: agentType, description, model?, spawnDepth, parentAgentId?,
//   toolUseId, requestShape, requestNonInteractive, finished? (true once done, newer versions only),
//   stoppedByUser?, isFork?, worktreePath?. Older agents have no `finished`: they're done when the
//   last jsonl line is an assistant message with stop_reason "end_turn" and no tool_use, or when the
//   file has gone quiet.

// MARK: - Public model

struct LiveSession: Identifiable, Equatable {
    enum Kind: String { case claude, shell }
    enum Status: String { case working, idle, waiting, exited }

    let id: UUID                      // Luar's id for the tab
    var account: Account              // can change if a shell tab runs claude under another CLAUDE_CONFIG_DIR
    var cwd: String                   // project folder: Claude's cwd when Claude runs, else the tab's
    let kind: Kind                    // what the tab was opened as
    var shellPid: pid_t
    var claudePid: pid_t?             // matched to sessions/<pid>.json
    var claudeSessionId: String?      // kept after Claude exits (for resume and the inspector)
    var name: String
    var status: Status                // already folds in attention (waiting) and exits
    var attention: Bool
    let startedAt: Date

    /// A Claude process is attached to this tab right now.
    var isClaude: Bool
    var claudeStartedAt: Date?
    var statusChangedAt: Date?
    var version: String?
    var transcriptPath: String?
    var agents: [SubagentInfo]
    /// A Claude tab whose account hasn't finished Claude's first-run setup (theme, sign-in) and whose Claude
    /// hasn't started a session yet: it is sitting on the setup screens (QA B-13).
    var needsSetup = false
    /// What Claude is doing, as it says itself. `status` turns to waiting on a bell even while the turn goes on; this
    /// doesn't. Keeping the Mac awake (Awake.swift) goes by it.
    var work: Work = .none
    /// `shell`: the turn is over and a command it left in the background still runs.
    enum Work: String { case none, turn, shell }
    /// Claude stopped in the middle of a turn on something only the user can answer (a permission question, a
    /// question of its own, a sandbox request), as opposed to having finished and waiting for the next prompt.
    var blockedMidTurn = false
    /// Claude's "do you trust this folder?" question is on the tab's screen (ClaudeStartWatch): shown as waiting.
    var asksTrust = false
    /// With `blockedMidTurn`: what Claude says it waits for ("permission prompt", "input needed", …; SessionFile).
    var waitingFor: String? = nil
    /// REMOVED: Luar never closes a Claude session to save memory, so a session is
    /// never asleep. Kept only so Sidebar/Launcher code written against it still compiles; always `.awake`
    /// and nothing sets it. Delete together with those references.
    var sleep: Sleep = .awake

    enum Sleep: String { case awake, hibernating, sleeping, waking }
    var isSleeping: Bool { false }

    var accountId: String { account.id }
    /// G4: a session in a git worktree belongs to its repository's project (GitWorktree.projectKey).
    var projectKey: String { GitWorktree.projectKey(for: cwd) }
    var projectName: String { SessionStore.projectName(projectKey) }
    /// The worktree the session runs in, from memory (nil for the main work tree or no repository).
    var worktree: WorktreeInfo? { GitWorktree.info(forCwd: cwd) }
    var runningAgents: Int { agents.filter(\.running).count }
}

struct OutsideSession: Identifiable, Equatable {
    let pid: pid_t
    var account: Account
    var sessionId: String
    var cwd: String
    var name: String
    var status: LiveSession.Status    // working or idle
    var startedAt: Date
    var statusChangedAt: Date?
    var version: String?
    var entrypoint: String?
    /// Best guess at the hosting app: "Claude app", "Terminal", "iTerm", "Warp", "VS Code", …
    var app: String?
    /// The running app the session lives in (nearest regular-app ancestor), nil when it can't be told.
    /// Clicking the row brings that app to the front; Luar never attaches to or controls the session.
    var hostAppPid: pid_t?
    var transcriptPath: String?
    var agents: [SubagentInfo]
    /// Set for a background session (spec 9c.2 point 3): `claude attach <jobId>` opens it in a Luar tab.
    var jobId: String? = nil
    var id: String { "\(account.id)#\(pid)" }
    var isBackground: Bool { jobId != nil && !ended }
    var ended: Bool { status == .exited }
    /// How it stands, the same on every screen: one in the background can wait for you too.
    var lantern: LanternState { ended ? .resting : status == .working ? .working : status == .waiting ? .needs : .idle }
    var projectName: String { SessionStore.projectName(cwd) }
}

struct SubagentInfo: Identifiable, Equatable {
    let id: String                    // agentId (agent-<id>.jsonl)
    var agentType: String
    var description: String
    var model: String?
    /// From meta when it says so; the parent transcript's Agent call (TranscriptReader) is authoritative.
    var background: Bool?
    var spawnDepth: Int
    var parentAgentId: String?
    var toolUseId: String?
    var running: Bool
    var stoppedByUser: Bool
    var startedAt: Date?
    var updatedAt: Date
    /// Ended badly: stopped by the user, or the last line is an API error (Details shows it).
    var failed = false
    /// Claude marked it done for good (meta `finished`, or stopped by the user): nothing reported later
    /// turns it back to running (QA B-1). An end of turn alone isn't this (B-2).
    var finished = false

    /// Everything but updatedAt: what decides whether the sidebar needs a refresh.
    var signature: String { "\(id)|\(agentType)|\(description)|\(running)|\(stoppedByUser)|\(model ?? "")|\(failed)|\(finished)" }

    /// Elapsed while running, the run's length once it ended.
    func elapsed(now: Date = Date()) -> TimeInterval {
        (running ? now : updatedAt).timeIntervalSince(startedAt ?? updatedAt)
    }

    /// "12s", "4m", "1h 5m": the sidebar row's elapsed time.
    static func compact(_ t: TimeInterval) -> String {
        let s = Int(max(0, t))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        let m = (s % 3600) / 60
        return m == 0 ? "\(s / 3600)h" : "\(s / 3600)h \(m)m"
    }
}

struct ProjectGroup: Identifiable, Equatable {
    let key: String                   // the cwd path
    var name: String                  // folder name
    var sessions: [LiveSession]
    var id: String { key }
}

struct AccountGroup: Identifiable, Equatable {
    let account: Account
    var projects: [ProjectGroup]
    var id: String { account.id }
    var sessionCount: Int { projects.reduce(0) { $0 + $1.sessions.count } }
}

struct SessionSnapshot: Equatable {
    enum Grouping { case project, account }

    var live: [LiveSession] = []      // registration order
    var byProject: [ProjectGroup] = []
    var byAccount: [AccountGroup] = []
    var outside: [OutsideSession] = []
    var waitingCount: Int { live.filter { $0.status == .waiting }.count }
    var workingCount: Int { live.filter { $0.status == .working }.count }

    /// Sessions in sidebar order for ⌘1…9 and ⌘⌥↑/↓.
    func ordered(_ g: Grouping) -> [LiveSession] {
        switch g {
        case .project: return byProject.flatMap(\.sessions)
        case .account: return byAccount.flatMap { $0.projects.flatMap(\.sessions) }
        }
    }

    func session(_ id: UUID) -> LiveSession? { live.first { $0.id == id } }
}

/// What the terminal layer parsed from OSC 7501 (or similar) for the root Claude process.
enum ReportedState: Equatable {
    case working, idle, waiting
    init?(raw: String) {
        switch raw.lowercased() {
        case "busy", "working", "running", "thinking", "tool", "shell": self = .working
        case "idle", "ready", "done", "finished": self = .idle
        case "waiting", "needs_input", "needs-input", "input", "permission", "blocked", "attention": self = .waiting
        default: return nil
        }
    }
}

struct ReportedAgent: Equatable {
    var id: String
    var name: String
    var running: Bool

    /// Claude reports its background commands beside its subagents. Only the id tells: a command is "b" and eight signs
    /// ("bruw214xi"), a subagent "a" and sixteen. A `sleep 45` in the background is not "1 subagent".
    var isCommand: Bool { id.count == 9 && id.first == "b" && id.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber) } }
}

// MARK: - Store

@MainActor
final class SessionStore: ObservableObject {
    /// Coalesced: updates at most 4 times a second (spec 6a).
    @Published private(set) var snapshot = SessionSnapshot()
    /// Called after `snapshot` changes, with the same coalescing.
    var onChange: ((SessionSnapshot) -> Void)?
    /// A session just started waiting for the user (busy → idle while unfocused, bell, OSC 9/777/7501).
    var onAttention: ((LiveSession) -> Void)?

    private(set) var accounts: [Account] = []
    nonisolated static let publishInterval: TimeInterval = 0.25
    nonisolated static let agentQuietAfter: TimeInterval = 15 * 60

    private struct Tab {
        let id: UUID
        var account: Account
        var cwd: String
        let kind: LiveSession.Kind
        var shellPid: pid_t
        var claudePid: pid_t?
        var explicitClaudePid = false
        var title: String?
        var file: SessionFile?
        var fileAccount: Account?
        var claudeSessionId: String?
        var lastName: String?
        var transcriptPath: String?
        var base: LiveSession.Status = .idle
        var baseChangedAt: Date?
        var attention = false
        /// The last thing Claude reported other than "waiting" was that it's working: a wait now is mid-turn.
        var turnOpen = false
        var blocked = false
        var asksTrust = false
        var shellExited = false
        var claudeExited = false
        var reported: (state: ReportedState, at: Date)?
        var reportedAgents: [ReportedAgent] = []
        var startedAt: Date
        /// When the pids above last changed (BenchProbe clock). A join whose process table was taken
        /// before this can't judge them (the table may predate the fork): it leaves them alone.
        var pidsChangedAt: UInt64 = BenchProbe.now()
    }

    private var tabs: [UUID: Tab] = [:]
    private var tabOrder: [UUID] = []
    private var hidden: Set<UUID> = []
    private var focusedTab: UUID?
    private var watches: [String: FSWatch] = [:]                   // account.id → sessions/ watch
    private var files: [String: [pid_t: SessionFile]] = [:]        // account.id → pid → parsed file
    private var outside: [OutsideSession] = []
    private var subagents: [String: SubagentWatcher] = [:]         // "accountId|sessionId"
    private var exitSources: [pid_t: DispatchSourceProcess] = [:]
    /// Pids whose exit already fired; not watched again while they're still listed.
    private var exitedPids = Set<pid_t>()
    private var appGuessCache: [pid_t: String?] = [:]
    private var hostAppCache: [pid_t: pid_t?] = [:]
    /// Outside sessions that ended while Luar was running (sessionId → row), so they can be resumed in
    /// Luar. Memory only; dropped after a day, when the session runs again anywhere, or past 8.
    private var endedOutside: [String: OutsideSession] = [:]
    /// When restored tabs first started (TabRestore), so their rows keep their age across a restart (QA B-9).
    private var restoredStarts: [UUID: Date] = [:]
    /// Accounts whose .claude.json doesn't say `hasCompletedOnboarding` (read off main when a Claude tab opens).
    private var setupPending = Set<String>()

    /// What a session is called while Claude has not named it: the title in its transcript, else the first thing the
    /// person typed. Claude's sessions file has only a made-up name then ("personal-75", nameSource "derived"), and a
    /// short first message never gets a title, so that name used to stay for good. Read off the main thread, once
    /// each time the session's state changed until there is something, and again until there is a real title.
    private var foundNames: [String: (text: String, isTitle: Bool)] = [:]
    private var namesAsked: [String: Date] = [:]
    private var namesPending = Set<String>()
    private func foundName(sessionId: String, transcript: String?, changed: Date?) -> String? {
        let had = foundNames[sessionId]
        if had?.isTitle != true, let transcript, !namesPending.contains(sessionId), namesAsked[sessionId].map({ $0 < (changed ?? .distantPast) }) ?? true {
            namesPending.insert(sessionId)
            namesAsked[sessionId] = Date()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let title: String, typed: String
                if Look.paper {
                    // the same rule as for the earlier ones, so a session keeps its name when it is closed
                    let s = (try? EarlierReader.read(transcript, account: "")) ?? nil
                    title = s?.title ?? ""; typed = s?.words ?? ""
                } else {
                    let head = TranscriptReader.head(of: transcript)
                    title = StepWords.clip(head.title ?? "", 80); typed = StepWords.clip(head.firstPrompt ?? "", 60)
                }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.namesPending.remove(sessionId)
                    let found = title.isEmpty ? typed : title
                    guard !found.isEmpty, self.foundNames[sessionId]?.text != found else { return }
                    self.foundNames[sessionId] = (found, !title.isEmpty)
                    self.markDirty()
                }
            }
        }
        return had?.text
    }
    /// Before anything was typed.
    static let unnamed = "New session"

    private var publishScheduled = false
    private var lastPublish = Date.distantPast
    /// Joins (spec 9b.6: no process scans on main). `rejoin()` only asks for one: the process table,
    /// transcript paths and app guesses are gathered on `ioQueue`, then matched on main. Requests in
    /// one run loop turn (opening six tabs at launch) share one table; requests while a scan is in
    /// flight get exactly one more.
    private let ioQueue = DispatchQueue(label: "luar.sessions.join", qos: .userInitiated)
    private var rejoinScheduled = false
    private var rejoinInFlight = false
    private var rejoinAgain = false
    private let ownPid = getpid()
    private let pastIndex = PastSessionIndex.shared

    init(accounts: [Account] = AccountDiscovery.discover()) {
        setAccounts(accounts)
        publishNow()
        // A worktree recognised (or made, or removed) regroups its sessions under their repository.
        worktreeObserver = NotificationCenter.default.addObserver(forName: GitWorktree.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.markDirty() }
        }
        // A session without a title goes by its project's name.
        namesObserver = NotificationCenter.default.addObserver(forName: ProjectNames.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.markDirty() }
        }
    }

    private var worktreeObserver: NSObjectProtocol?, namesObserver: NSObjectProtocol?

    // MARK: accounts

    /// Call when Store rediscovers accounts. Starts/stops the sessions/ watches.
    func setAccounts(_ list: [Account]) {
        let ids = Set(list.map(\.id))
        for (id, w) in watches where !ids.contains(id) { w.stop(); watches[id] = nil; files[id] = nil }
        accounts = list
        for a in list where watches[a.id] == nil {
            let dir = a.dir.appendingPathComponent("sessions")
            watches[a.id] = FSWatch(directory: dir) { [weak self] changed in
                MainActor.assumeIsolated { self?.sessionsChanged(account: a.id, changed) }
            }
            reloadSessions(account: a)
        }
        // Keep profile fields (email, tier) fresh on existing tabs.
        for id in tabOrder {
            if let a = list.first(where: { $0.id == tabs[id]?.account.id }) { tabs[id]?.account = a }
        }
        rejoin()
    }

    private func account(_ id: String) -> Account? { accounts.first { $0.id == id } }

    // MARK: terminal layer API

    func register(tabId: UUID, shellPid: pid_t, account: Account, cwd: String, kind: LiveSession.Kind) {
        if tabs[tabId] == nil { tabOrder.append(tabId) }
        tabs[tabId] = Tab(id: tabId, account: account, cwd: cwd, kind: kind, shellPid: shellPid,
                          startedAt: restoredStarts.removeValue(forKey: tabId) ?? tabs[tabId]?.startedAt ?? Date(),
                          pidsChangedAt: BenchProbe.now())
        if kind == .claude { checkSetup(account) }
        rejoin()
        publishStructural()
    }

    /// A restored tab's original start: used when it registers (or now, if it already has).
    func restoreStartedAt(tabId: UUID, _ date: Date) {
        guard date < Date() else { return }
        if tabs[tabId] != nil { tabs[tabId]?.startedAt = date; markDirty() } else { restoredStarts[tabId] = date }
    }

    /// Whether the account finished Claude's first-run setup, from its .claude.json (QA B-13). Off main.
    private func checkSetup(_ a: Account) {
        let url = a.configFile, id = a.id
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var done = false
            if let d = try? Data(contentsOf: url), let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                done = j["hasCompletedOnboarding"] as? Bool == true
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.setupPending.contains(id) == done else { return }
                    if done { self.setupPending.remove(id) } else { self.setupPending.insert(id) }
                    self.markDirty()
                }
            }
        }
    }

    /// A tab the person closed and may still take back: known and followed, but in no list.
    func setHidden(_ tabId: UUID, _ on: Bool) {
        guard hidden.contains(tabId) != on else { return }
        if on { hidden.insert(tabId) } else { hidden.remove(tabId) }
        publishStructural()
    }

    /// The tab that was closed a moment ago and may still be taken back, by the session it holds.
    func waiting(session: String) -> UUID? { hidden.first { tabs[$0]?.claudeSessionId == session } }

    func unregister(tabId: UUID) {
        tabs[tabId] = nil
        hidden.remove(tabId)
        restoredStarts[tabId] = nil
        tabOrder.removeAll { $0 == tabId }
        if focusedTab == tabId { focusedTab = nil }
        rejoin()
        publishStructural()
    }

    /// The terminal layer found the claude process under the tab's shell (or 0/nil when it exited).
    func updateClaudePid(tabId: UUID, pid: pid_t?) {
        guard tabs[tabId] != nil else { return }
        let p = (pid ?? 0) > 0 ? pid : nil
        tabs[tabId]?.claudePid = p
        tabs[tabId]?.explicitClaudePid = p != nil
        tabs[tabId]?.pidsChangedAt = BenchProbe.now()
        rejoin()
    }

    /// The shell's pid changed (respawned shell after an exit) or the shell exited (pass nil).
    func updateShellPid(tabId: UUID, pid: pid_t?) {
        guard tabs[tabId] != nil else { return }
        if let pid, pid > 0 { tabs[tabId]?.shellPid = pid; tabs[tabId]?.shellExited = false }
        else { tabs[tabId]?.shellExited = true }
        tabs[tabId]?.pidsChangedAt = BenchProbe.now()
        rejoin()
    }

    /// A restored tab whose Claude had already ended (TabRestore): it shows as ended, with the session a
    /// click on Resume brings back. A Claude found running in it clears this (rejoin).
    func noteClaudeEnded(tabId: UUID, sessionId: String, name: String?) {
        guard tabs[tabId] != nil else { return }
        tabs[tabId]?.claudeSessionId = sessionId
        tabs[tabId]?.claudeExited = true
        if let name, !name.isEmpty { tabs[tabId]?.lastName = name }
        recomputeStatus(tabId)
        publishStructural()
    }

    /// Claude is no longer the program in this tab, and never got as far as a sessions file.
    func noteClaudeLeft(tabId: UUID) { claudeThere(tabId, false) }
    /// It is being started there again.
    func noteClaudeComes(tabId: UUID) { claudeThere(tabId, true) }
    private func claudeThere(_ id: UUID, _ on: Bool) {
        guard let t = tabs[id], t.claudePid == nil, t.file == nil, t.claudeExited == on else { return }
        tabs[id]?.claudeExited = !on
        recomputeStatus(id)
        publishStructural()
    }

    func noteExited(tabId: UUID) { updateShellPid(tabId: tabId, pid: nil) }

    /// OSC 7 or the shell's reported directory. Ignored while Claude runs (its own cwd wins).
    func updateCwd(tabId: UUID, cwd: String) {
        guard tabs[tabId]?.cwd != cwd else { return }
        tabs[tabId]?.cwd = cwd
        markDirty()
    }

    /// Terminal title (OSC 0/2): used as the name of plain shell tabs.
    func updateTitle(tabId: UUID, title: String?) {
        guard tabs[tabId] != nil, tabs[tabId]?.title != title else { return }
        tabs[tabId]?.title = title
        markDirty()
    }

    /// Fast status from OSC 7501. The sessions file stays the backup: whichever is newer wins.
    func noteStatus(tabId: UUID, state: ReportedState, agents: [ReportedAgent]? = nil) {
        guard var t = tabs[tabId] else { return }
        let agents = agents?.filter { !$0.isCommand }
        t.reported = (state, Date())
        if let agents { t.reportedAgents = agents }
        tabs[tabId] = t
        // An agent Claude reports that the folder watch hasn't seen: read its files now (T2 found the
        // watch can miss a subagents/ folder created right after the session's own folder).
        if let agents, let f = t.file, let a = t.fileAccount, let w = subagents["\(a.id)|\(f.sessionId)"] {
            let known = Set(w.agents.map(\.id))
            let missing = Set(agents.map(\.id)).subtracting(known)
            if !missing.isEmpty { w.nudge(ids: missing) }
        }
        if state == .waiting { raiseAttention(tabId) }
        recomputeStatus(tabId)
        markDirty()
    }

    func noteStatus(tabId: UUID, rawState: String, agents: [ReportedAgent]? = nil) {
        guard let s = ReportedState(raw: rawState) else { return }
        noteStatus(tabId: tabId, state: s, agents: agents)
    }

    /// Bell, OSC 9, OSC 777, OSC 99: the tab wants the user. Ignored for the focused tab.
    func noteAttention(tabId: UUID) {
        raiseAttention(tabId)
        markDirty()
    }

    /// The tab the user is looking at (nil when the window isn't key). Clears its attention.
    func setFocusedTab(_ id: UUID?) {
        focusedTab = id
        if let id, tabs[id]?.attention == true {
            tabs[id]?.attention = false
            markDirty()
        }
    }

    /// Claude's trust question came up on the tab's screen, or was answered (ClaudeStartWatch). While it's up
    /// the tab waits for the user, focused or not.
    func setAsksTrust(tabId: UUID, _ on: Bool) {
        guard let t = tabs[tabId], t.asksTrust != on else { return }
        tabs[tabId]?.asksTrust = on
        if on { raiseAttention(tabId) } else { tabs[tabId]?.attention = false }
        markDirty()
    }

    /// "Mark as not seen": as if it had finished while you were away.
    func markUnseen(tabId: UUID) {
        guard let t = tabs[tabId], !t.attention else { return }
        tabs[tabId]?.attention = true
        markDirty()
    }

    func clearAttention(tabId: UUID) {
        guard tabs[tabId]?.attention == true else { return }
        tabs[tabId]?.attention = false
        markDirty()
    }

    /// Recompute everything from disk and the process table now (for menus opening, wake from sleep).
    func refresh() {
        for a in accounts { reloadSessions(account: a) }
        for w in subagents.values { w.reload() }
        rejoin()
    }

    // MARK: resume list (spec 5.3)

    /// Past sessions for a project across all accounts, newest first. Reads off the main thread;
    /// unchanged transcripts come from a cache keyed by path, size and mtime.
    func pastSessions(forProject cwd: String) async -> [PastSession] {
        let accounts = self.accounts
        let index = pastIndex
        let liveIds = Set(files.values.flatMap { $0.values.map(\.sessionId) })
        var list = await withCheckedContinuation { (cont: CheckedContinuation<[PastSession], Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: index.pastSessions(forProject: cwd, accounts: accounts))
            }
        }
        for i in list.indices { list[i].isLive = liveIds.contains(list[i].sessionId) }
        return list
    }

    /// Synchronous form for callers already off the main thread (shares the cache). `isLive` stays false.
    nonisolated static func pastSessions(forProject cwd: String, accounts: [Account]) -> [PastSession] {
        PastSessionIndex.shared.pastSessions(forProject: cwd, accounts: accounts)
    }

    func pastSessions(forProject cwd: String, completion: @escaping ([PastSession]) -> Void) {
        Task { @MainActor in completion(await self.pastSessions(forProject: cwd)) }
    }

    // MARK: sessions files

    /// Reads the changed files on `ioQueue` (spec 9b.6: no disk on main), then joins.
    private func sessionsChanged(account id: String, _ changed: Set<String>?) {
        guard let a = account(id) else { return }
        guard let changed else { reloadSessions(account: a); return }
        var wanted: [(pid_t, String)] = []
        for path in changed where path.hasSuffix(".json") {
            let name = (path as NSString).lastPathComponent
            guard let pid = pid_t(name.dropLast(5)) else { continue }   // skips <pid>.<hash>.key and temp files
            wanted.append((pid, path))
        }
        guard !wanted.isEmpty else { return }
        ioQueue.async { [weak self] in
            let read = wanted.map { ($0.0, SessionFile.read($0.1)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.files[id] != nil || self.account(id) != nil else { return }
                    for (pid, f) in read {
                        if let f { self.files[id, default: [:]][pid] = f } else { self.files[id]?[pid] = nil }
                    }
                    self.rejoin()
                }
            }
        }
    }

    /// Re-reads an account's sessions/ folder on `ioQueue`, then joins.
    private func reloadSessions(account a: Account) {
        let dir = a.dir.appendingPathComponent("sessions")
        let id = a.id
        ioQueue.async { [weak self] in
            var next: [pid_t: SessionFile] = [:]
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".json") {
                guard let pid = pid_t(name.dropLast(5)),
                      let f = SessionFile.read(dir.appendingPathComponent(name).path), !UsageLook.isLook(cwd: f.cwd) else { continue }
                next[pid] = f
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.account(id) != nil else { return }
                    self.files[id] = next
                    self.rejoin()
                }
            }
        }
    }

    // MARK: join

    /// Asks for a join. Cheap and safe to call often: see `ioQueue`.
    private func rejoin() {
        if rejoinInFlight { rejoinAgain = true; return }
        guard !rejoinScheduled else { return }
        rejoinScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.startJoinScan() }
        }
    }

    /// What a join needs from the disk and the kernel, gathered off main.
    private struct JoinScan {
        var table: [pid_t: ProcTable.Proc]
        /// When the table was taken (BenchProbe clock, before the sysctl).
        var takenAt: UInt64
        /// "accountId|sessionId" → transcript path / session folder.
        var transcripts: [String: String] = [:]
        var sessionDirs: [String: URL] = [:]
        var appGuesses: [pid_t: String?] = [:]
        var hostApps: [pid_t: pid_t?] = [:]
    }

    private func startJoinScan() {
        rejoinScheduled = false
        rejoinInFlight = true
        let files = self.files
        let accounts = self.accounts
        let cachedGuesses = Set(appGuessCache.keys)
        let cachedHosts = Set(hostAppCache.keys)
        let ownPid = self.ownPid
        ioQueue.async { [weak self] in
            let takenAt = BenchProbe.now()
            var scan = JoinScan(table: ProcTable.snapshot(), takenAt: takenAt)
            for (aid, byPid) in files {
                guard let a = accounts.first(where: { $0.id == aid }) else { continue }
                for (pid, f) in byPid where scan.table[pid] != nil {
                    let key = "\(aid)|\(f.sessionId)"
                    if scan.sessionDirs[key] == nil, let dir = ProjectPaths.projectDir(account: a, cwd: f.cwd, sessionId: f.sessionId) {
                        scan.transcripts[key] = dir.appendingPathComponent(f.sessionId + ".jsonl").path
                        scan.sessionDirs[key] = dir.appendingPathComponent(f.sessionId)
                    }
                    let needsGuess = !cachedGuesses.contains(pid), needsHost = !cachedHosts.contains(pid)
                    if needsGuess || needsHost, !ProcTable.isOurs(pid, app: ownPid, in: scan.table) {
                        if needsGuess { scan.appGuesses[pid] = ProcTable.appGuess(pid: pid, entrypoint: f.entrypoint, table: scan.table) }
                        if needsHost { scan.hostApps[pid] = ProcTable.hostApp(pid: pid, table: scan.table) }
                    }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.rejoinInFlight = false
                    self.applyJoin(scan)
                    if self.rejoinAgain {
                        self.rejoinAgain = false
                        self.rejoin()
                    }
                }
            }
        }
    }

    private func applyJoin(_ scan: JoinScan) {
        let table = scan.table
        let children = ProcTable.children(table)
        for (pid, guess) in scan.appGuesses { appGuessCache[pid] = guess }
        for (pid, host) in scan.hostApps { hostAppCache[pid] = host }
        func transcriptPath(_ a: Account, _ f: SessionFile) -> String? {
            scan.transcripts["\(a.id)|\(f.sessionId)"] ?? ProjectPaths.transcript(account: a, cwd: f.cwd, sessionId: f.sessionId)?.path
        }
        // Alive files only; a file whose procStart doesn't match the live process is a reused pid.
        var alive: [pid_t: (Account, SessionFile)] = [:]
        for (aid, byPid) in files {
            guard let a = account(aid) else { continue }
            for (pid, f) in byPid {
                guard let p = table[pid] else { continue }
                if let ps = f.procStart, abs(ps.timeIntervalSince(p.startedAt)) > 2 { continue }
                if let existing = alive[pid], existing.1.updatedAt >= f.updatedAt { continue }
                alive[pid] = (a, f)
            }
        }

        var claimed = Set<pid_t>()
        for id in tabOrder {
            guard var t = tabs[id] else { continue }
            if t.pidsChangedAt > scan.takenAt {
                // Registered (or respawned) after the table was taken: judge it on the next scan.
                rejoinAgain = true
                continue
            }
            if t.shellPid <= 0 && !t.shellExited {
                // Registered before its process exists (tab restore, off-main fork): nothing to join yet.
                tabs[id] = t
                recomputeStatus(id)
                continue
            }
            if table[t.shellPid] == nil { t.shellExited = true }
            let tree = t.shellExited ? [] : ProcTable.descendants(of: t.shellPid, children: children, in: table, includingRoot: true)
            var match: pid_t?
            if let cp = t.claudePid, alive[cp] != nil, !claimed.contains(cp), t.explicitClaudePid || tree.contains(cp) {
                match = cp
            } else {
                match = tree.filter { alive[$0] != nil && !claimed.contains($0) }
                    .max { alive[$0]!.1.startedAt < alive[$1]!.1.startedAt }
            }
            if let m = match, let entry = alive[m] {
                let (a, f) = entry
                claimed.insert(m)
                if t.claudeSessionId != f.sessionId { t.reported = nil; t.reportedAgents = [] }
                t.claudePid = m
                t.file = f
                t.fileAccount = a
                t.account = a
                t.claudeSessionId = f.sessionId
                t.lastName = f.isNameMadeUp ? foundNames[f.sessionId]?.text : f.name
                t.claudeExited = false
                t.transcriptPath = transcriptPath(a, f)
            } else {
                if let cp = t.claudePid, table[cp] == nil || t.file != nil {
                    // Claude went away (or its file did): the tab is back to its shell.
                    t.claudePid = nil
                    t.explicitClaudePid = false
                    if t.file != nil || t.kind == .claude { t.claudeExited = true }
                }
                t.file = nil
                t.reported = nil
                t.reportedAgents = []
            }
            tabs[id] = t
            recomputeStatus(id)
        }

        // Outside Luar: everything not claimed, minus processes that are ours but not registered yet.
        var out: [OutsideSession] = []
        for (pid, (a, f)) in alive where !claimed.contains(pid) {
            if ProcTable.isOurs(pid, app: ownPid, in: table) { continue }
            // A tab whose helper died: its shell lives on until the tab is closed or restarted.
            if tabs.values.contains(where: { $0.shellPid > 1 && ProcTable.isDescendant(pid, of: $0.shellPid, in: table) }) { continue }
            let app: String?
            if let cached = appGuessCache[pid] { app = cached } else {
                app = ProcTable.appGuess(pid: pid, entrypoint: f.entrypoint, table: table)
                appGuessCache[pid] = app
            }
            let transcript = transcriptPath(a, f)
            let madeUp = f.isNameMadeUp, title = madeUp ? foundName(sessionId: f.sessionId, transcript: transcript, changed: f.statusUpdatedAt) : nil
            out.append(OutsideSession(pid: pid, account: a, sessionId: f.sessionId, cwd: f.cwd,
                                      name: title ?? (madeUp ? nil : f.name) ?? Self.projectName(f.cwd), status: f.mappedStatus,
                                      startedAt: f.startedAt, statusChangedAt: f.statusUpdatedAt, version: f.version,
                                      entrypoint: f.entrypoint, app: app, hostAppPid: hostAppCache[pid] ?? nil,
                                      transcriptPath: transcript,
                                      agents: [], jobId: f.jobId))
        }
        // A row that vanished because its process exited becomes an ended row, if there's a transcript to
        // resume. Any session running again (here or elsewhere) drops its ended row.
        let now = Date()
        let liveIds = Set(alive.values.map { $0.1.sessionId })
        for o in outside where !o.ended && alive[o.pid] == nil && !ProcTable.isAlive(o.pid) {
            guard let t = o.transcriptPath, FileManager.default.fileExists(atPath: t) else { continue }
            var e = o
            e.status = .exited
            e.statusChangedAt = now
            e.hostAppPid = nil
            endedOutside[o.sessionId] = e
        }
        endedOutside = endedOutside.filter { !liveIds.contains($0.key) && now.timeIntervalSince($0.value.statusChangedAt ?? now) < 86_400 }
        let ended = endedOutside.values.sorted { ($0.statusChangedAt ?? now) > ($1.statusChangedAt ?? now) }.prefix(8)
        endedOutside = Dictionary(uniqueKeysWithValues: ended.map { ($0.sessionId, $0) })
        outside = out.sorted { $0.startedAt > $1.startedAt } + ended
        appGuessCache = appGuessCache.filter { alive[$0.key] != nil }
        hostAppCache = hostAppCache.filter { alive[$0.key] != nil }

        // Subagent watchers for every live Claude session (ours and outside).
        var wanted: [String: (Account, SessionFile)] = [:]
        for (_, (a, f)) in alive { wanted["\(a.id)|\(f.sessionId)"] = (a, f) }
        for (key, w) in subagents where wanted[key] == nil { w.stop(); subagents[key] = nil }
        for (key, (a, f)) in wanted where subagents[key] == nil {
            guard let dir = scan.sessionDirs[key] ?? ProjectPaths.sessionDir(account: a, cwd: f.cwd, sessionId: f.sessionId) else { continue }
            subagents[key] = SubagentWatcher(directory: dir.appendingPathComponent("subagents")) { [weak self] in
                MainActor.assumeIsolated { self?.markDirty() }
            }
        }

        // Exit sources: wake up when any process we care about exits (no polling).
        var pids = Set(alive.keys)
        for t in tabs.values {
            if !t.shellExited, t.shellPid > 0 { pids.insert(t.shellPid) }
            if let c = t.claudePid { pids.insert(c) }
        }
        for (pid, src) in exitSources where !pids.contains(pid) { src.cancel(); exitSources[pid] = nil }
        // A process stuck exiting (state E) stays in the table and its sessions file, and a new exit source on
        // it fires at once: watch each pid only once, or rejoin loops at 100% CPU (QA round 1).
        exitedPids.formIntersection(pids)
        for pid in pids where exitSources[pid] == nil && table[pid] != nil && !exitedPids.contains(pid) {
            let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            src.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.exitSources[pid]?.cancel()
                    self?.exitSources[pid] = nil
                    self?.exitedPids.insert(pid)
                    self?.rejoin()
                }
            }
            exitSources[pid] = src
            src.resume()
        }
        markDirty()
    }

    private func raiseAttention(_ id: UUID) {
        guard var t = tabs[id], id != focusedTab, !t.attention else { return }
        t.attention = true
        tabs[id] = t
        if let s = makeLive(t) { onAttention?(s) }
    }

    /// Folds the file status and OSC 7501 report into the tab's base status; busy → idle while the
    /// tab isn't focused raises attention.
    private func recomputeStatus(_ id: UUID) {
        guard var t = tabs[id] else { return }
        var next: LiveSession.Status = .idle
        var at: Date? = nil
        /// Waiting on an answer, whichever source says so; `asks`: the file names a question of the turn's.
        var waits = false, asks = false
        if let f = t.file {
            next = f.mappedStatus
            at = f.statusUpdatedAt
            waits = next == .waiting
            asks = waits && f.waitsMidTurn
            if let r = t.reported, r.at > (f.statusUpdatedAt ?? .distantPast) {
                next = r.state == .working ? .working : .idle
                at = r.at
                waits = r.state == .waiting
                asks = asks && waits
            }
        } else if let r = t.reported, t.claudePid != nil {
            next = r.state == .working ? .working : .idle
            at = r.at
            waits = r.state == .waiting
        }
        // A wait that follows work is a question in the middle of the turn. One that follows idle is a dialog
        // the user opened themselves (/model, /config), unless the sessions file says what it waits for.
        if !waits { t.turnOpen = next == .working }
        let prev = t.base, wasBlocked = t.blocked
        t.blocked = waits && (t.turnOpen || asks)
        // OSC 7501 calls a question idle too: refused with Esc, only `blocked` tells that something happened. Without a
        // new time the row kept the question's age and its transcript wasn't read again ("Finished", not "You stopped it").
        if next != prev || wasBlocked != t.blocked {
            t.base = next
            // A dialog the person opens over a resting session (/model, /config) isn't news: it finished when it finished.
            let dialog = prev != .working && next != .working && !wasBlocked && !t.blocked
            if !dialog || t.baseChangedAt == nil { t.baseChangedAt = at ?? Date() }
            if next == .working { t.attention = false }
        } else if t.baseChangedAt == nil, t.file != nil {
            // Idle since before this app knew it (it was started again): Claude's file says since when. Without it the
            // row counted from the session's own start: "2d" for something that ended a minute ago, and out of the list.
            t.baseChangedAt = at
        }
        tabs[id] = t
        // Diff › This turn: the folder's state is noted when a turn starts and ends, off the main thread (R-1).
        if let f = t.file {
            TurnSnapshots.statusChanged(session: f.sessionId, transcript: t.transcriptPath, folder: f.cwd,
                                        working: next == .working, idle: next == .idle && !waits, at: at)
        }
        if prev == .working && next == .idle && id != focusedTab && t.file != nil { raiseAttention(id) }
        // A question in the middle of the turn. The terminal usually says so first (OSC 7501, a bell) and this then does
        // nothing; an older Claude Code, or one told to be quiet, only writes it into its sessions file.
        if t.blocked && !wasBlocked && id != focusedTab && t.file != nil { raiseAttention(id) }
    }

    // MARK: publishing

    private var structuralScheduled = false

    /// A tab registered or went away: the sidebar shows it on the next run loop turn, not after the
    /// 250 ms status throttle (restored rows appeared 360 ms into launch). Registrations in one turn
    /// (tab restore) share one publish. Status and title changes keep the throttle (spec 6a).
    private func publishStructural() {
        guard !structuralScheduled else { return }
        structuralScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.structuralScheduled else { return }
                self.structuralScheduled = false
                self.publishNow()
            }
        }
    }

    /// The window is about to show (V11): rows registered this turn (tab restore) are published now, so the
    /// sidebar's first frame has them rather than depending on the queued publish landing before the commit.
    func publishPendingStructural() {
        guard structuralScheduled else { return }
        structuralScheduled = false
        publishNow()
    }

    private func markDirty() {
        guard !publishScheduled else { return }
        publishScheduled = true
        let wait = max(0, Self.publishInterval - Date().timeIntervalSince(lastPublish))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated { self?.publishNow() }
        }
    }

    private func publishNow() {
        publishScheduled = false
        lastPublish = Date()
        let next = buildSnapshot()
        guard next != snapshot else { return }
        snapshot = next
        onChange?(next)
    }

    private func makeLive(_ t: Tab) -> LiveSession? {
        let f = t.file
        let cwd = f?.cwd ?? t.cwd
        var status = t.base
        if t.shellExited || (t.kind == .claude && t.claudeExited && f == nil) { status = .exited }
        else if t.attention || t.asksTrust { status = .waiting }
        let name: String
        // Claude's terminal title is its AI title ("Fix wheel physics"); the sessions file's name is
        // only better when the user set it (/rename). A derived one looks like "alpha-88".
        let title = TabsModel.cleanTitle(t.title ?? "")
        if let n = f?.name, !n.isEmpty, f?.nameSource == "user" { name = n }
        else if f != nil || t.claudePid != nil, !title.isEmpty { name = title }
        else if let f, !f.isNameMadeUp, let n = f.name, !n.isEmpty { name = n }
        else if let f { name = foundName(sessionId: f.sessionId, transcript: t.transcriptPath, changed: t.baseChangedAt) ?? Self.unnamed }
        else if t.claudePid != nil { name = Self.unnamed }
        else if t.kind == .claude, let n = t.lastName, !n.isEmpty { name = n }
        else if t.kind == .claude { name = Self.projectName(cwd) }
        else { name = t.title?.isEmpty == false ? t.title! : Self.shellName }
        var agents: [SubagentInfo] = []
        if let f, let a = t.fileAccount { agents = subagents["\(a.id)|\(f.sessionId)"]?.agents ?? [] }
        // OSC 7501 agent records: by id, else by name on the newest agent that isn't done for good and
        // wasn't matched yet. Repeated names used to land on the oldest rows and flip finished agents back
        // to running (QA B-1); a finished agent stays finished whatever the parent reports.
        var matched = Set<Int>()
        for r in t.reportedAgents {
            let i = agents.firstIndex { $0.id == r.id }
                ?? agents.indices.last { !matched.contains($0) && !agents[$0].finished && agents[$0].description == r.name }
            if let i {
                matched.insert(i)
                if !agents[i].finished { agents[i].running = r.running }
            } else {
                agents.append(SubagentInfo(id: r.id, agentType: "agent", description: r.name, model: nil, background: nil,
                                           spawnDepth: 1, parentAgentId: nil, toolUseId: nil, running: r.running,
                                           stoppedByUser: false, startedAt: nil, updatedAt: Date()))
            }
        }
        let work: LiveSession.Work = status == .exited || t.base != .working ? .none : f?.status == "shell" ? .shell : .turn
        return LiveSession(id: t.id, account: t.account, cwd: cwd, kind: t.kind, shellPid: t.shellPid,
                           claudePid: t.claudePid, claudeSessionId: t.claudeSessionId, name: name, status: status,
                           attention: t.attention && status != .exited, startedAt: t.startedAt,
                           isClaude: f != nil || t.claudePid != nil, claudeStartedAt: f?.startedAt,
                           statusChangedAt: t.baseChangedAt, version: f?.version, transcriptPath: t.transcriptPath,
                           agents: agents,
                           needsSetup: t.kind == .claude && f == nil && t.claudePid == nil && !t.shellExited && !t.claudeExited
                               && setupPending.contains(t.account.id),
                           work: work,
                           blockedMidTurn: t.blocked && status != .exited, asksTrust: t.asksTrust && status != .exited,
                           waitingFor: t.blocked && status != .exited ? f?.waitingFor : nil)
    }

    private func buildSnapshot() -> SessionSnapshot {
        var s = SessionSnapshot()
        s.live = tabOrder.compactMap { hidden.contains($0) ? nil : tabs[$0].flatMap(makeLive) }
        s.byProject = Self.groupByProject(s.live)
        s.byAccount = accounts.map { a in
            AccountGroup(account: a, projects: Self.groupByProject(s.live.filter { $0.account.id == a.id }))
        }
        s.outside = outside.map { o in
            var o = o
            o.agents = subagents["\(o.account.id)|\(o.sessionId)"]?.agents ?? []
            return o
        }
        return s
    }

    /// Projects in order of their first session (stable: the sidebar doesn't jump), sessions in tab order.
    static func groupByProject(_ sessions: [LiveSession]) -> [ProjectGroup] {
        var groups: [ProjectGroup] = []
        var index: [String: Int] = [:]
        for s in sessions {
            if let i = index[s.projectKey] { groups[i].sessions.append(s) } else {
                index[s.projectKey] = groups.count
                groups.append(ProjectGroup(key: s.projectKey, name: projectName(s.projectKey), sessions: [s]))
            }
        }
        return groups
    }

    nonisolated static func projectName(_ cwd: String) -> String {
        ProjectNames.name(cwd) ?? ProjectNames.folder(cwd)
    }

    /// Read once: `ProcessInfo.environment` builds a new dictionary on every call, and this is asked
    /// per tab on every snapshot.
    nonisolated static let shellName: String = Look.paper ? "Shell" :
        ((ProcessInfo.processInfo.environment["SHELL"] ?? "zsh") as NSString).lastPathComponent

    // MARK: debug

    /// Structure-only dump for a debug flag: counts, statuses, field names; no names or prompts.
    static func debugDump() -> String {
        let store = SessionStore()
        var out = ["SessionStore debug — accounts: \(store.accounts.count)"]
        for a in store.accounts {
            let fs = store.files[a.id] ?? [:]
            out.append("[\(a.name)\(a.isPrimary ? ", primary" : "")] sessions/*.json: \(fs.count) "
                       + "watching=\(store.watches[a.id] != nil)")
            for f in fs.values.sorted(by: { $0.pid < $1.pid }) {
                out.append("  pid \(f.pid) status=\(f.status ?? "-") kind=\(f.kind ?? "-") entry=\(f.entrypoint ?? "-") "
                           + "v=\(f.version ?? "-") nameSource=\(f.nameSource ?? "-") procStart? \(f.procStart != nil) "
                           + "keys=\(f.keys.sorted().joined(separator: ","))")
            }
        }
        out.append("live (Luar tabs): \(store.snapshot.live.count)")
        out.append("outside: \(store.snapshot.outside.count)")
        for o in store.snapshot.outside {
            let running = o.agents.filter(\.running).count
            out.append("  pid \(o.pid) [\(o.account.name)] project=\(o.projectName) status=\(o.status.rawValue) "
                       + "app=\(o.app ?? "?") transcript? \(o.transcriptPath != nil) agents=\(o.agents.count) running=\(running) "
                       + "types=\(Set(o.agents.map(\.agentType)).sorted())")
        }
        let projects = Set(store.snapshot.outside.map(\.cwd))
        let index = PastSessionIndex()
        for p in projects.sorted() {
            let t0 = Date()
            let past = index.pastSessions(forProject: p, accounts: store.accounts)
            let dt = Int(Date().timeIntervalSince(t0) * 1000)
            let t1 = Date()
            _ = index.pastSessions(forProject: p, accounts: store.accounts)
            let dt2 = Int(Date().timeIntervalSince(t1) * 1000)
            let byAcct = Dictionary(grouping: past, by: \.account.name).mapValues(\.count)
            out.append("resume list for \(projectName(p)): \(past.count) \(byAcct) withPrompt=\(past.filter { $0.firstPrompt != nil }.count) "
                       + "withTitle=\(past.filter { $0.title != nil }.count) newestFirst=\(zip(past, past.dropFirst()).allSatisfy { $0.modified >= $1.modified }) "
                       + "\(dt) ms cold, \(dt2) ms cached")
        }
        return out.joined(separator: "\n")
    }

    /// Subagent watchers (`subagent list`): key prefix, folder exists, agents known.
    func debugSubagentWatchers() -> String {
        subagents.map { k, w in
            "watch \(k.split(separator: "|").last?.prefix(8) ?? "") dirExists=\(FileManager.default.fileExists(atPath: w.directory.path)) watching=\(w.isWatching) agents=\(w.agents.count)"
        }.joined(separator: "\n")
    }

    /// The snapshot as it would be published right now, skipping the 4/s coalescing (tests, debug).
    func debugSnapshotNow() -> SessionSnapshot { buildSnapshot() }
}

// MARK: - sessions/<pid>.json

struct SessionFile: Equatable {
    var pid: pid_t
    var sessionId: String
    var cwd: String
    var startedAt: Date
    var procStart: Date?
    var version: String?
    var kind: String?
    var entrypoint: String?
    var name: String?
    var nameSource: String?
    var status: String?
    /// With status "waiting": "permission prompt", "input needed", "sandbox request", "worker request" or
    /// "dialog open" (code.claude.com, `claude agents --json`).
    var waitingFor: String? = nil
    var updatedAt: Date
    /// Claude's own placeholder, the folder's name and two characters, not anybody's title.
    var isNameMadeUp: Bool { nameSource == "derived" || (name ?? "").isEmpty }
    var statusUpdatedAt: Date?
    var keys: [String]
    /// A background session (kind "bg", `claude --bg` or dispatched from agent view): its short id, the one
    /// `claude attach` and `claude agents` use (spec 9c.2 point 3).
    var jobId: String? = nil

    /// It waits for an answer the turn needs. "dialog open" can also be a dialog the user opened between turns.
    var waitsMidTurn: Bool { ["permission prompt", "input needed", "sandbox request", "worker request"].contains(waitingFor ?? "") }

    var mappedStatus: LiveSession.Status {
        switch status ?? "" {
        case "busy", "shell", "running", "working": return .working
        case "waiting", "needs_input", "permission": return .waiting
        default: return .idle
        }
    }

    static func read(_ path: String) -> SessionFile? {
        guard let data = FileManager.default.contents(atPath: path),
              let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pid = (j["pid"] as? NSNumber)?.int32Value,
              let sid = j["sessionId"] as? String else { return nil }
        func ms(_ k: String) -> Date? { (j[k] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } }
        let started = ms("startedAt") ?? Date.distantPast
        return SessionFile(pid: pid, sessionId: sid, cwd: j["cwd"] as? String ?? "", startedAt: started,
                           procStart: (j["procStart"] as? String).flatMap(parseProcStart),
                           version: j["version"] as? String, kind: j["kind"] as? String,
                           entrypoint: j["entrypoint"] as? String, name: j["name"] as? String,
                           nameSource: j["nameSource"] as? String, status: j["status"] as? String,
                           waitingFor: j["waitingFor"] as? String,
                           updatedAt: ms("updatedAt") ?? started, statusUpdatedAt: ms("statusUpdatedAt"),
                           keys: Array(j.keys), jobId: j["kind"] as? String == "bg" ? j["jobId"] as? String : nil)
    }

    private static let procStartFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return f
    }()

    /// "Sun Oct 18 02:19:00 2026" (UTC, ctime style, day may be space-padded).
    static func parseProcStart(_ s: String) -> Date? {
        let squeezed = s.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return procStartFormatter.date(from: squeezed)
    }
}

// MARK: - project folders

enum ProjectPaths {
    /// Claude Code's project folder name: every UTF-16 unit that isn't an ASCII letter or digit → "-".
    static func encode(_ cwd: String) -> String {
        var out = ""
        out.reserveCapacity(cwd.utf16.count)
        for scalar in cwd.unicodeScalars {
            if scalar.isASCII, let c = Character(scalar).asciiValue,
               (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) {
                out.unicodeScalars.append(scalar)
            } else {
                out += String(repeating: "-", count: scalar.utf16.count)
            }
        }
        return out
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var found: [String: URL] = [:]

    /// projects/<encoded cwd>, or (long or unusual paths) whichever project folder holds the session.
    static func projectDir(account: Account, cwd: String, sessionId: String) -> URL? {
        let root = account.dir.appendingPathComponent("projects")
        let direct = root.appendingPathComponent(encode(cwd))
        let fm = FileManager.default
        if fm.fileExists(atPath: direct.appendingPathComponent(sessionId + ".jsonl").path)
            || fm.fileExists(atPath: direct.appendingPathComponent(sessionId).path) { return direct }
        let key = account.id + "|" + sessionId
        lock.lock(); let cached = found[key]; lock.unlock()
        if let cached { return cached }
        for p in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            let dir = root.appendingPathComponent(p)
            if fm.fileExists(atPath: dir.appendingPathComponent(sessionId + ".jsonl").path) {
                lock.lock(); found[key] = dir; lock.unlock()
                return dir
            }
        }
        // Not written yet (new session): the encoded folder is where it will appear.
        return direct
    }

    static func transcript(account: Account, cwd: String, sessionId: String) -> URL? {
        projectDir(account: account, cwd: cwd, sessionId: sessionId)?.appendingPathComponent(sessionId + ".jsonl")
    }

    static func sessionDir(account: Account, cwd: String, sessionId: String) -> URL? {
        projectDir(account: account, cwd: cwd, sessionId: sessionId)?.appendingPathComponent(sessionId)
    }
}

// MARK: - subagents

/// Watches <project>/<sessionId>/subagents/ and keeps one SubagentInfo per agent-*.jsonl.
/// Re-reads only files whose size or mtime changed.
///
/// Spec 9b.6 (no disk scans on main): every stat and read runs on a private serial queue; the main
/// thread only receives the finished list. `agents` and `onChange` are main-thread only.
final class SubagentWatcher {
    let directory: URL
    /// Main thread.
    private(set) var agents: [SubagentInfo] = []
    private var watch: FSWatch?
    private var quietCheck: DispatchWorkItem?
    private let onChange: () -> Void
    /// Main-thread copy of what the queue last read: each agent and whether its turn has ended.
    private var entries: [(info: SubagentInfo, ended: Bool)] = []
    private var stopped = false

    private let io = DispatchQueue(label: "luar.subagents", qos: .utility)
    /// Queue only.
    private var cache: [String: (stamp: String, info: SubagentInfo, ended: Bool)] = [:]

    init(directory: URL, onChange: @escaping () -> Void) {
        self.directory = directory
        self.onChange = onChange
        watch = FSWatch(directory: directory) { [weak self] changed in self?.changed(changed) }
        scan(ids: nil, force: false)
    }

    func stop() {
        stopped = true
        watch?.stop(); watch = nil
        quietCheck?.cancel(); quietCheck = nil
    }

    func reload() { scan(ids: nil, force: true, reset: true) }

    /// Reads these agents now, and re-arms the folder watch if it's still waiting for a folder that exists.
    func nudge(ids: Set<String>) {
        guard !stopped else { return }
        if watch?.isWatchingTarget != true, FileManager.default.fileExists(atPath: directory.path) {
            watch?.stop()
            watch = FSWatch(directory: directory) { [weak self] changed in self?.changed(changed) }
        }
        scan(ids: ids, force: false)
    }

    var isWatching: Bool { watch?.isWatchingTarget == true }

    private func changed(_ paths: Set<String>?) {
        guard let paths else { scan(ids: nil, force: true); return }
        var ids = Set<String>()
        for p in paths {
            let n = (p as NSString).lastPathComponent
            guard n.hasPrefix("agent-") else { continue }
            if n.hasSuffix(".meta.json") { ids.insert(String(n.dropFirst(6).dropLast(10))) }
            else if n.hasSuffix(".jsonl") { ids.insert(String(n.dropFirst(6).dropLast(6))) }
        }
        guard !ids.isEmpty else { return }
        scan(ids: ids, force: false)
    }

    /// Reads on the queue (every agent when `ids` is nil), then hands the list to main. `force`: tell
    /// the store even when nothing it shows changed (a full rescan or reload).
    private func scan(ids: Set<String>?, force: Bool, reset: Bool = false) {
        io.async { [weak self] in
            guard let self else { return }
            if reset { self.cache = [:] }
            if let ids {
                for id in ids { self.refreshAgent(id) }
            } else {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: self.directory.path)) ?? []
                let all = Set(names.filter { $0.hasPrefix("agent-") && $0.hasSuffix(".jsonl") }.map { String($0.dropFirst(6).dropLast(6)) })
                for id in self.cache.keys where !all.contains(id) { self.cache[id] = nil }
                for id in all { self.refreshAgent(id) }
            }
            let list = self.cache.values.map { (info: $0.info, ended: $0.ended) }
            DispatchQueue.main.async { [weak self] in self?.deliver(list, force: force) }
        }
    }

    /// Main thread.
    private func deliver(_ list: [(info: SubagentInfo, ended: Bool)], force: Bool) {
        guard !stopped else { return }
        entries = list
        let before = agents.map(\.signature)
        publish()
        // Every write bumps updatedAt; only wake the store when something the sidebar shows changed.
        if force || agents.map(\.signature) != before { onChange() }
    }

    /// Queue only.
    private func refreshAgent(_ id: String) {
        let jsonl = directory.appendingPathComponent("agent-\(id).jsonl").path
        let meta = directory.appendingPathComponent("agent-\(id).meta.json").path
        let fm = FileManager.default
        guard let a = try? fm.attributesOfItem(atPath: jsonl) else { cache[id] = nil; return }
        let size = (a[.size] as? NSNumber)?.uint64Value ?? 0
        let mtime = a[.modificationDate] as? Date ?? .distantPast
        let metaAttrs = try? fm.attributesOfItem(atPath: meta)
        let metaM = (metaAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let stamp = "\(size)|\(mtime.timeIntervalSince1970)|\(metaM)"
        if cache[id]?.stamp == stamp { return }

        var m: [String: Any] = [:]
        if let d = fm.contents(atPath: meta), let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { m = j }
        let finished = m["finished"] as? Bool == true
        let stopped = m["stoppedByUser"] as? Bool == true
        let tail = Self.tail(jsonl, size: size)
        // An agent that handed work to a background shell ends its turn and waits; the shell's notification
        // wakes it and it carries on (QA B-2). Claude even writes `finished` at that first end of turn
        // (2.1.308, checked 2026-10-22), so neither counts while a background command it started hasn't
        // reported back, or while its last line is input it hasn't answered yet.
        let ended = stopped || (!tail.pendingBackground && (tail.endsTurn || (finished && !tail.midTurn)))
        var background: Bool? = m["isAsync"] as? Bool ?? m["runInBackground"] as? Bool ?? m["background"] as? Bool
        if background == nil, m["isFork"] as? Bool == true { background = false }
        let info = SubagentInfo(id: id, agentType: m["agentType"] as? String ?? "agent",
                                description: m["description"] as? String ?? "",
                                model: m["model"] as? String, background: background,
                                spawnDepth: (m["spawnDepth"] as? NSNumber)?.intValue ?? 1,
                                parentAgentId: m["parentAgentId"] as? String, toolUseId: m["toolUseId"] as? String,
                                running: !ended && Date().timeIntervalSince(mtime) < SessionStore.agentQuietAfter,
                                stoppedByUser: stopped, startedAt: a[.creationDate] as? Date, updatedAt: mtime,
                                failed: stopped || tail.failed, finished: ended)
        cache[id] = (stamp, info, ended)
    }

    /// Main thread.
    private func publish() {
        let now = Date()
        var list = entries.map { entry -> SubagentInfo in
            var i = entry.info
            i.running = !entry.ended && now.timeIntervalSince(i.updatedAt) < SessionStore.agentQuietAfter
            return i
        }
        list.sort { ($0.startedAt ?? $0.updatedAt) < ($1.startedAt ?? $1.updatedAt) }
        agents = list
        scheduleQuietCheck()
    }

    /// One pending wake-up only while some agent still looks like it's running, so a killed agent
    /// eventually reads as done. Nothing is scheduled when everything has finished.
    private func scheduleQuietCheck() {
        quietCheck?.cancel(); quietCheck = nil
        guard let next = agents.filter(\.running).map({ $0.updatedAt.addingTimeInterval(SessionStore.agentQuietAfter) }).min()
        else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped else { return }
            let before = self.agents.map(\.signature)
            self.publish()
            if self.agents.map(\.signature) != before { self.onChange() }
        }
        quietCheck = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1, next.timeIntervalSinceNow + 1), execute: item)
    }

    struct Tail {
        var endsTurn = false, failed = false
        /// The last line is input the agent hasn't answered (a tool result, a notification) or a tool call it
        /// is waiting on: it is mid-turn, whatever meta says.
        var midTurn = false
        /// A command it ran in the background ("Command running in background with ID: x") hasn't sent its
        /// task notification (<task-id>x</task-id>) yet, within the window read.
        var pendingBackground = false
    }
    private static let backgroundMark = Data("running in background with ID: ".utf8)
    private static let taskIdMark = Data("<task-id>".utf8)

    /// One read of the transcript's last 64 KB: whether the turn ended (lastLineEndsTurn's rule), whether the
    /// last line is an API error, and whether background work it started is still out. Only the last line is
    /// decoded (T4 dropped the sidebar's "latest step", which parsed up to 24 more). Queue only.
    static func tail(_ path: String, size: UInt64) -> Tail {
        var out = Tail()
        guard size > 0, let fh = FileHandle(forReadingAtPath: path) else { return out }
        defer { try? fh.close() }
        let window: UInt64 = 64 << 10
        let start = size > window ? size - window : 0
        try? fh.seek(toOffset: start)
        guard var data = try? fh.read(upToCount: Int(size - start)) else { return out }
        while data.last == 0x0A { data.removeLast() }
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if start > 0, !lines.isEmpty { lines.removeFirst() }   // starts mid-line
        var endsTurn = false, failed = false
        // Background commands launched and reported, oldest first (byte search; only matching lines decoded).
        var launched: [String] = [], reported = Set<String>()
        for line in lines {
            if line.range(of: backgroundMark) != nil {
                let s = String(decoding: line, as: UTF8.self)
                var r = s.startIndex..<s.endIndex
                while let m = s.range(of: "running in background with ID: ", range: r) {
                    let id = s[m.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
                    if !id.isEmpty { launched.append(String(id)) }
                    r = m.upperBound..<s.endIndex
                }
            }
            if line.range(of: taskIdMark) != nil {
                let s = String(decoding: line, as: UTF8.self)
                var r = s.startIndex..<s.endIndex
                while let a = s.range(of: "<task-id>", range: r), let b = s.range(of: "</task-id>", range: a.upperBound..<s.endIndex) {
                    reported.insert(String(s[a.upperBound..<b.lowerBound]))
                    r = b.upperBound..<s.endIndex
                }
            }
        }
        out.pendingBackground = launched.contains { !reported.contains($0) }
        if let line = lines.last, let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] {
            let msg = o["message"] as? [String: Any]
            let content = msg?["content"] as? [[String: Any]] ?? []
            let type = o["type"] as? String
            let hasTool = content.contains { $0["type"] as? String == "tool_use" }
            out.midTurn = type == "user" || (type == "assistant" && hasTool)
            if type == "assistant" {
                let stop = msg?["stop_reason"] as? String
                endsTurn = (stop == "end_turn" || stop == "stop_sequence") && !hasTool
                failed = o["isApiErrorMessage"] as? Bool == true || o["error"] != nil
            }
        }
        // Last line longer than the window: lastLineEndsTurn falls back to markers.
        if lines.isEmpty { endsTurn = lastLineEndsTurn(path, size: size) }
        out.endsTurn = endsTurn; out.failed = failed
        return out
    }

    /// The last line is an assistant message that ended its turn without asking for a tool.
    static func lastLineEndsTurn(_ path: String, size: UInt64) -> Bool {
        guard size > 0, let fh = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? fh.close() }
        let window: UInt64 = 64 << 10
        let start = size > window ? size - window : 0
        try? fh.seek(toOffset: start)
        guard var data = try? fh.read(upToCount: Int(size - start)) else { return false }
        while data.last == 0x0A { data.removeLast() }
        let lineStart = data.lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
        let line = data.subdata(in: lineStart..<data.endIndex)
        if lineStart != data.startIndex || start == 0,
           let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
            guard o["type"] as? String == "assistant", let msg = o["message"] as? [String: Any] else { return false }
            let stop = msg["stop_reason"] as? String
            let hasTool = (msg["content"] as? [[String: Any]])?.contains { $0["type"] as? String == "tool_use" } ?? false
            return (stop == "end_turn" || stop == "stop_sequence") && !hasTool
        }
        // Line longer than the window: fall back to markers.
        let s = String(decoding: line, as: UTF8.self)
        return s.contains("\"stop_reason\":\"end_turn\"") && !s.contains("\"type\":\"tool_use\"")
    }
}

// MARK: - resume list

struct PastSession: Identifiable, Equatable {
    var sessionId: String
    var account: Account
    var path: String
    var cwd: String
    var modified: Date
    var startedAt: Date?
    var sizeBytes: UInt64
    /// First real prompt, one line, at most 200 characters.
    var firstPrompt: String?
    /// customTitle (user's /rename) or aiTitle.
    var title: String?
    var lastPrompt: String?
    /// Some live process (any account) is running this session right now.
    var isLive = false
    /// Where it was started, and Claude's last words (EarlierIndex).
    var place: EarlierSession.Place? = nil
    var ending: String? = nil
    var id: String { path }
}

/// Thread-safe; call `pastSessions` off the main thread.
final class PastSessionIndex: @unchecked Sendable {
    static let shared = PastSessionIndex()
    private struct Entry { var stamp: String; var head: TranscriptReader.Head }
    private var cache: [String: Entry] = [:]
    private let lock = NSLock()

    /// V8 memory governor: forget every cached transcript head (the next resume list re-reads them).
    func purge() { lock.lock(); cache = [:]; lock.unlock() }

    func pastSessions(forProject cwd: String, accounts: [Account]) -> [PastSession] {
        let fm = FileManager.default
        let want = (cwd as NSString).standardizingPath
        var out: [PastSession] = []
        var live = Set<String>()
        for a in accounts {
            let dir = a.dir.appendingPathComponent("projects").appendingPathComponent(ProjectPaths.encode(want))
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for n in names where n.hasSuffix(".jsonl") {
                let path = dir.appendingPathComponent(n).path
                live.insert(path)
                guard let attrs = try? fm.attributesOfItem(atPath: path) else { continue }
                let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                let mtime = attrs[.modificationDate] as? Date ?? .distantPast
                let stamp = "\(size)|\(mtime.timeIntervalSince1970)"
                lock.lock(); let hit = cache[path]; lock.unlock()
                let head: TranscriptReader.Head
                if let hit, hit.stamp == stamp { head = hit.head } else {
                    head = autoreleasepool { TranscriptReader.head(of: path) }
                    lock.lock(); cache[path] = Entry(stamp: stamp, head: head); lock.unlock()
                }
                // Different folders can encode to the same name ("a.b" and "a-b"): trust the transcript's cwd.
                if let c = head.cwd, (c as NSString).standardizingPath != want { continue }
                guard head.firstPrompt != nil || head.title != nil else { continue }   // empty session
                out.append(PastSession(sessionId: head.sessionId ?? String(n.dropLast(6)), account: a, path: path,
                                       cwd: head.cwd ?? want, modified: mtime, startedAt: head.startedAt, sizeBytes: size,
                                       firstPrompt: head.firstPrompt, title: head.title, lastPrompt: head.lastPrompt))
            }
        }
        lock.lock()
        let prefixes = accounts.map { $0.dir.appendingPathComponent("projects").appendingPathComponent(ProjectPaths.encode(want)).path + "/" }
        cache = cache.filter { k, _ in live.contains(k) || !prefixes.contains { k.hasPrefix($0) } }
        lock.unlock()
        return out.sorted { $0.modified > $1.modified }
    }
}

// MARK: - process table

/// Pure helpers over the kernel's process table (sysctl KERN_PROC_ALL). One snapshot costs about a
/// millisecond; SessionStore takes one per join, which only happens on file or process events.
enum ProcTable {
    struct Proc: Equatable {
        let pid: pid_t
        let ppid: pid_t
        let startedAt: Date
        let comm: String
    }

    static func snapshot() -> [pid_t: Proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [:] }
        let stride = MemoryLayout<kinfo_proc>.stride
        size += 32 * stride   // room for processes started in between
        var buf = [kinfo_proc](repeating: kinfo_proc(), count: size / stride)
        let ok = buf.withUnsafeMutableBytes { raw in sysctl(&mib, u_int(mib.count), raw.baseAddress, &size, nil, 0) == 0 }
        guard ok else { return [:] }
        var out: [pid_t: Proc] = [:]
        out.reserveCapacity(size / stride)
        for i in 0..<(size / stride) {
            let k = buf[i]
            let tv = k.kp_proc.p_un.__p_starttime
            let comm = withUnsafeBytes(of: k.kp_proc.p_comm) { raw -> String in
                let bytes = raw.bindMemory(to: UInt8.self)
                let end = bytes.firstIndex(of: 0) ?? bytes.count
                return String(decoding: bytes[0..<end], as: UTF8.self)
            }
            out[k.kp_proc.p_pid] = Proc(pid: k.kp_proc.p_pid, ppid: k.kp_eproc.e_ppid,
                                        startedAt: Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6),
                                        comm: comm)
        }
        return out
    }

    /// ppid → children, built once per table (each `descendants` call would otherwise rebuild it).
    static func children(_ table: [pid_t: Proc]) -> [pid_t: [pid_t]] {
        var children: [pid_t: [pid_t]] = [:]
        for p in table.values where p.pid != p.ppid { children[p.ppid, default: []].append(p.pid) }
        return children
    }

    /// Every process under `root` (children, grandchildren, …), optionally with `root` itself.
    static func descendants(of root: pid_t, in table: [pid_t: Proc], includingRoot: Bool = false) -> Set<pid_t> {
        descendants(of: root, children: children(table), in: table, includingRoot: includingRoot)
    }

    static func descendants(of root: pid_t, children: [pid_t: [pid_t]], in table: [pid_t: Proc],
                            includingRoot: Bool = false) -> Set<pid_t> {
        var out = Set<pid_t>()
        if includingRoot, table[root] != nil { out.insert(root) }
        var stack = children[root] ?? []
        while let p = stack.popLast() {
            guard out.insert(p).inserted else { continue }
            stack.append(contentsOf: children[p] ?? [])
        }
        return out
    }

    static func descendants(of root: pid_t) -> Set<pid_t> { descendants(of: root, in: snapshot()) }

    static func isDescendant(_ pid: pid_t, of ancestor: pid_t, in table: [pid_t: Proc]) -> Bool {
        var p = table[pid]?.ppid ?? 0
        var hops = 0
        while p > 1 && hops < 64 {
            if p == ancestor { return true }
            p = table[p]?.ppid ?? 0
            hops += 1
        }
        return false
    }

    /// Started by this Luar: under Luar itself (in-process ptys) or under its luar-ptyd helper (M6).
    static func isOurs(_ pid: pid_t, app: pid_t, in table: [pid_t: Proc]) -> Bool {
        if isDescendant(pid, of: app, in: table) { return true }
        return Ptyd.helperPids.contains { isDescendant(pid, of: $0, in: table) }
    }

    static func ancestors(of pid: pid_t, in table: [pid_t: Proc]) -> [pid_t] {
        var out: [pid_t] = []
        var p = table[pid]?.ppid ?? 0
        while p > 1 && out.count < 64 { out.append(p); p = table[p]?.ppid ?? 0 }
        return out
    }

    static func path(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// Which app hosts a session: the first ancestor that lives inside an .app bundle.
    static func appGuess(pid: pid_t, entrypoint: String?, table: [pid_t: Proc]) -> String? {
        if entrypoint == "claude-desktop" { return "Claude app" }
        for a in ancestors(of: pid, in: table) {
            guard let path = path(of: a) else { continue }
            // Started from inside another Claude Code session (a Bash tool, a script). The desktop app
            // ships its CLI as …/claude-code/<version>/…/claude.app, so check this before bundles.
            if path.contains("/claude-code/") || (path as NSString).lastPathComponent == "claude" { return "Claude Code" }
            guard let r = path.range(of: ".app/") else { continue }
            let bundle = (String(path[..<r.lowerBound]) as NSString).lastPathComponent
            return friendlyAppName(bundle)
        }
        if entrypoint?.hasPrefix("sdk") == true { return "SDK" }
        return nil
    }

    /// The app a session runs in: the nearest ancestor macOS treats as a regular app (one with a Dock
    /// icon), so helpers like "Code Helper" are skipped. nil when there is none.
    static func hostApp(pid: pid_t, table: [pid_t: Proc]) -> pid_t? {
        for a in ancestors(of: pid, in: table) {
            if let app = NSRunningApplication(processIdentifier: a), app.activationPolicy == .regular { return a }
        }
        return nil
    }

    static func friendlyAppName(_ bundle: String) -> String {
        switch bundle {
        case "Claude": return "Claude app"
        case "iTerm", "iTerm2": return "iTerm"
        case "Code", "Visual Studio Code": return "VS Code"
        case "Terminal": return "Terminal"
        default: return bundle
        }
    }
}
