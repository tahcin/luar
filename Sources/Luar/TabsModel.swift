import AppKit
import Combine
import os
import PtydProto

/// One open terminal in the window. Its status comes from SessionStore's LiveSession once the tab is
/// registered there (the one source of truth, spec 5.2); the local rules below only cover a tab that
/// isn't registered (no SessionStore yet, or --demo screenshots).
@MainActor
final class TerminalTab {
    enum State { case working, waiting, idle, shell, exited }

    /// Why the tab last asked for the user, for the notification text (AttentionCenter reads it).
    struct AttentionEvent: Equatable {
        enum Reason: Equatable { case finished, needsInput, notification }
        var reason: Reason
        /// OSC 9/99/777 text (title and body joined), or the OSC 7501 message.
        var text: String?
        var at: Date
    }

    let id: UUID
    let core: TerminalCore
    let launch: Launch
    /// nil for plain shell tabs.
    let account: Account?
    let startedAt = Date()
    /// The program's own title (Claude sets one per session), cleaned up. Empty until one arrives.
    var title = ""
    /// Follows OSC 7 when the shell reports it.
    var cwd: String
    /// Last OSC 7501 root record.
    var claudeState: ClaudeStatus.Record.State?
    var exitCode: Int32??
    /// Screenshots only (--demo): a shell printing sample output, drawn as a Claude tab. Such a tab
    /// keeps the local rules even when registered, so the demo shows what it sets.
    var poseAsClaude = false
    /// SessionStore's view of this tab, refreshed with each (coalesced) snapshot. nil until registered.
    fileprivate(set) var live: LiveSession?
    /// The last reason this tab wanted the user.
    fileprivate(set) var lastAttention: AttentionEvent?

    /// Local rule: a turn finished or a notification arrived while the tab wasn't focused.
    fileprivate var localAttention = false

    /// Plain shells (R3, spec 9b.2 "unread dot"): the tab printed something after the user last looked at
    /// it. Set on the first output batch after the tab stops being the focused (or a visible) one, cleared
    /// when it is focused again. Claude tabs have "waiting for you" instead; the sidebar ignores this for them.
    fileprivate(set) var hasNewOutput = false
    /// The new look: when it went out of sight, and how large it was then. News is what came after that.
    fileprivate var left: (at: Date, grid: TerminalGrid?)?
    /// Armed by TabsModel while the tab is away; the pty parse thread trips it (one lock and a bool).
    fileprivate let outputWatch = OutputWatch()
    /// Claude is starting in the tab: its screen is read after output until its prompt box is up (watchStart).
    fileprivate(set) var watchesStart = false
    fileprivate let startOutput = OutputWatch()
    /// This Claude's start is over (its prompt box was up, or it worked); reset when it exits.
    fileprivate var startSeen = false
    /// Claude was the terminal's program at some point of this watch: a shell prompt since means it's gone.
    fileprivate var startSawClaude = false
    /// Focused at least once, so a tab restored in the background doesn't show its first prompt as unread.
    fileprivate var wasFocused = false
    /// QA A-6: Claude titled this tab (its titles start with a status glyph). From then on the shell's own
    /// titles (after Claude exits) don't replace the session's name.
    fileprivate var claudeTitled = false
    /// QA A-6: a resume was typed into the tab; the Resume bar stays away until Claude is back (or a while passes).
    fileprivate(set) var resuming = false
    /// QA B-3: a background session attached in this tab (`claude attach`): it counts as Claude from the start.
    fileprivate(set) var attachesClaude = false
    /// The Claude session the tab was opened with (`--resume`, tab restore), until SessionStore reports one.
    fileprivate var openedSessionId: String?
    /// Restored with its Claude already ended: a shell in the session's folder that offers Resume.
    fileprivate(set) var restoredEnded = false
    /// Being ended and started again in place (`TabsModel.restart`).
    fileprivate(set) var restarting = false

    init(id: UUID = UUID(), core: TerminalCore, launch: Launch, account: Account?) {
        self.id = id
        self.core = core
        self.launch = launch
        self.account = account
        cwd = launch.cwd
    }

    /// SessionStore decides, unless the tab isn't registered (or is a demo pose).
    private var authoritative: LiveSession? { poseAsClaude ? nil : live }

    /// "Waiting for you". Setting it is for screenshots and tests; the real flow raises and clears it
    /// through SessionStore (and TabsModel.select / focus).
    var attention: Bool {
        get { authoritative?.attention ?? localAttention }
        set { localAttention = newValue }
    }

    var isClaude: Bool {
        if poseAsClaude || attachesClaude { return true }
        if case .claude = launch.kind { return true }
        // A shell tab where the user started claude by hand.
        return live?.isClaude ?? false
    }
    var folderName: String { (cwd as NSString).lastPathComponent }
    /// The store's name first, as the sidebar has it: a `/rename` starts with whatever you wrote, and `title` has lost an
    /// emoji there, taken for Claude's status sign.
    var displayTitle: String {
        if isClaude, let name = authoritative?.name, !name.isEmpty { return name }
        if !title.isEmpty { return title }
        return isClaude ? folderName : SessionStore.shellName
    }
    /// With the name the person gave it here, if any: for everything that is read.
    var shownTitle: String { live.flatMap { SidebarNames.name(for: $0) } ?? displayTitle }
    var isWorking: Bool { state == .working }

    var state: State {
        if let s = authoritative {
            switch s.status {
            case .exited: return .exited
            case .waiting: return .waiting
            case .working: return .working
            case .idle: return isClaude ? .idle : .shell
            }
        }
        if exitCode != nil { return .exited }
        if localAttention || claudeState == .waiting { return .waiting }
        if claudeState == .working { return .working }
        return isClaude ? .idle : .shell
    }

    /// QA A-6: Claude ended in this tab and the shell it leaves is still running: the session id a click on
    /// Resume brings back, in this tab, on the same account. Never resumed without that click.
    var resumableSessionId: String? {
        guard !resuming, !poseAsClaude, state == .exited, exitCode == nil, core.isRunning,
              let id = live?.claudeSessionId, !id.isEmpty else { return nil }
        return id
    }

    /// The Claude session this tab holds, running or ended.
    var claudeSession: String? {
        if let id = live?.claudeSessionId, !id.isEmpty { return id }
        return openedSessionId
    }

    /// Mochi started Claude here, so the tab comes back as one. A shell where the user ran claude by hand (or
    /// that is attached to a background session) comes back as a shell.
    var isClaudeTab: Bool {
        if case .claude = launch.kind { return true }
        return restoredEnded
    }

    /// What the bar in the pane's corner says, with one action (MainWindowController.resumeEnded).
    enum Notice {
        /// Claude ended; Resume brings the conversation back.
        case ended
        /// Claude left before a conversation had begun (no to "do you trust this folder?", or it couldn't start): there is
        /// nothing to resume, and it can be started again.
        case left
        /// The connection to the session went away under the tab.
        case helperLost
        /// The session runs in a login session macOS has ended (Ptyd.OtherHelper).
        case earlierLogin
        /// Its helper isn't answering yet, so nothing is known about the session (and nothing is started).
        case reconnecting
        /// Its folder isn't answering yet (a dead or sleeping volume).
        case folderSilent
    }

    /// Why a restored tab waits instead of starting (TabsModel.held).
    enum Hold { case helperSilent, folderBlocked, folderSilent }
    fileprivate(set) var held: Hold?

    var notice: Notice? {
        guard !poseAsClaude, !restarting, !resuming else { return nil }
        let core = core as? SwiftTermCore
        if held == .helperSilent || core?.reconnecting == true { return .reconnecting }
        if held == .folderSilent { return .folderSilent }
        if core?.cutOff == true { return .helperLost }
        if exitCode == nil, let session = core?.helperSessionId, Ptyd.isForeign(session) { return .earlierLogin }
        if resumableSessionId != nil || (exitCode != nil && isClaudeTab && claudeSession != nil) { return .ended }
        if state == .exited, isClaudeTab, claudeSession == nil { return .left }
        return nil
    }

    var stateLabel: String {
        switch state {
        case .working: return "Working"
        case .waiting: return "Waiting for you"
        case .idle: return "Idle"
        case .shell: return "Shell"
        case .exited: return "Exited"
        }
    }
}

/// The one bit of per-output work for the unread mark. `take()` runs on the pty parse thread once per
/// output batch: a lock and a bool, and it returns true only for the first batch after `arm()`.
final class OutputWatch: Sendable {
    private let armed = OSAllocatedUnfairLock(initialState: false)
    func arm(_ on: Bool) { armed.withLock { $0 = on } }
    func take() -> Bool { armed.withLock { let was = $0; $0 = false; return was } }
}

/// The open tabs, in sidebar order, and which one is shown. Every core's delegate, and the terminal
/// layer's bridge into SessionStore (register, status, attention, title, cwd, exit).
///
/// `onChange` fires right away for structural changes (open, close, select) and at most four times a
/// second for title and status updates (spec 6a), since Claude retitles and re-reports often.
@MainActor
final class TabsModel: TerminalCoreDelegate {
    private(set) var tabs: [TerminalTab] = []
    private(set) var selectedID: UUID?
    var onChange: (() -> Void)?
    /// A tab became the focused one (selected in the key window). AttentionCenter removes its
    /// delivered notifications here.
    var onFocus: ((UUID) -> Void)?
    /// A plain shell tab gained or lost its "new output" mark (R3). The sidebar re-renders its rows here.
    var onUnreadChange: (() -> Void)?

    /// V8 (spec 9b.5): background priority and the memory governor. Created with `sessions`. Neither ever
    /// stops, pauses or closes a Claude process.
    private(set) var priority: SessionPriority?
    private(set) var governor: MemoryGovernor?
    /// Tabs shown in a pane right now (splits), for V8's "never touch what's on screen". Set by the
    /// integrator (MainWindowController); without it only the selected tab counts as shown.
    var visibleTabIDs: (() -> Set<UUID>)? {
        didSet {
            let f: () -> Set<UUID> = { [weak self] in self?.visibleTabIDs?() ?? [] }
            priority?.visibleTabIDs = f
        }
    }
    private var lastFocusedID: UUID?
    private var settingsObserver: NSObjectProtocol?
    private var lastStates: [UUID: TerminalTab.State] = [:]

    /// Set by the integrator. Every open tab (and every later one) is registered with it, and tab
    /// state follows its snapshots from then on.
    var sessions: SessionStore? {
        didSet {
            guard sessions !== oldValue else { return }
            if let old = oldValue { for t in tabs { old.unregister(tabId: t.id) } }
            snapshotSink = nil
            for t in tabs { t.live = nil }
            governor?.stop()
            priority = nil; governor = nil
            guard let sessions else { changed(now: true); return }
            startLevers(sessions)
            for t in tabs { register(t, in: sessions) }
            sessions.setFocusedTab(focusedTabID)
            // @Published delivers before the property is set, so use the value passed in.
            snapshotSink = sessions.$snapshot.sink { [weak self] snap in self?.apply(snap) }
            changed(now: true)
        }
    }

    /// Whether the window showing the tabs is key. nil means nobody tracks it (no AttentionCenter):
    /// then the selected tab counts as focused. AttentionCenter keeps this current.
    var windowIsKey: Bool? {
        didSet { if windowIsKey != oldValue { focusChanged() } }
    }

    /// The tab the user is looking at: the selected one, while its window is key.
    var focusedTabID: UUID? { windowIsKey == false ? nil : selectedID }

    var selected: TerminalTab? { tabs.first { $0.id == selectedID } }

    private func startLevers(_ sessions: SessionStore) {
        let p = SessionPriority(tabs: self)
        let g = MemoryGovernor(tabs: self)
        p.visibleTabIDs = { [weak self] in self?.visibleTabIDs?() ?? [] }
        priority = p; governor = g
        settingsObserver = NotificationCenter.default.addObserver(forName: .mochiSettingsChanged, object: nil, queue: .main) { [weak self] n in
            let key = n.userInfo?["key"] as? String
            MainActor.assumeIsolated {
                guard let self else { return }
                switch key {
                case MochiSettings.Key.backgroundPriority.rawValue:
                    if MochiSettings.backgroundPriority { self.priority?.schedule() } else { self.priority?.restoreAll() }
                case MochiSettings.Key.fullSpeedSessions.rawValue:
                    self.priority?.schedule()
                case MochiSettings.Key.cursorBlink.rawValue:
                    for t in self.tabs + self.parked { (t.core as? SwiftTermCore)?.cursorBlinkChanged() }
                case MochiSettings.Key.preferMetal.rawValue:
                    SwiftTermCore.useMetal = MochiSettings.useMetal
                    for t in self.tabs { (t.core as? SwiftTermCore)?.rendererChanged() }
                default: break
                }
            }
        }
        // Screenshots and self-tests build windows too; only a running app governs memory.
        if NSApp?.isRunning == true || CommandLine.arguments.contains("--debug-control") {
            g.start()
            GitWorktree.watchActivation { [weak self] in self?.tabs.map(\.cwd) ?? [] }
            // One spare login shell for the primary account, made once the user is idle (PtyHost.Spares).
            spares.keepWarm(configDir: nil)
        }
    }

    private var snapshotSink: AnyCancellable?
    private var flushPending = false
    private var lastFlush = Date.distantPast
    private static let flushInterval: TimeInterval = 0.25

    /// The pre-warmed login shell (spec 9b.1, PtyHost.Spares): a Claude start on the spare's account
    /// adopts it instead of forking a fresh zsh and running the user's dotfiles (~90 ms to seconds).
    private(set) lazy var spares: PtyHost.Spares = {
        if ProcessInfo.processInfo.environment["MOCHI_NO_SPARE"] != nil { PtyHost.Spares.enabled = false }
        let s = PtyHost.Spares { [weak self] launch in self?.makeSpare(launch) }
        s.isReady = { [weak self] in self?.lastTheme != nil }
        return s
    }()
    private var lastTheme: TerminalTheme?

    private func makeSpare(_ launch: Launch) -> PtyHost.SpareCore? {
        guard let theme = lastTheme else { return nil }
        let core = SwiftTermCore(theme: theme)
        core.start(launch)
        return core
    }

    /// Creates the core (or adopts the spare shell), starts its process and appends the tab. Doesn't
    /// select it. The fork runs off main (SwiftTermCore.spawnOffMain); the tab is registered with
    /// SessionStore at once (its sidebar row shows on the next turn) and gets its pid when the
    /// process exists (`terminal(_:spawned:)`).
    ///
    /// `start: false` (tab restore): the tab and its sidebar row exist, but no process yet; call
    /// `start(_:)` when it should run (the selected tab first, the rest after the first frame).
    ///
    /// `attachingClaude` (QA B-3): the tab will run `claude attach` for a background session titled `title`, so
    /// it is tracked as a Claude tab with that name and account from the start, not as a plain shell.
    ///
    /// `helperSession` (M6): the tab shows a session that already runs in mochi-ptyd (after a Mochi
    /// restart) instead of starting one; `id` keeps the tab id it had (it is the helper's session id).
    @discardableResult
    func open(_ launch: Launch, account: Account?, theme: TerminalTheme, start: Bool = true,
              attachingClaude title: String? = nil, helperSession: String? = nil, id fixedID: UUID? = nil,
              restoring saved: TabRestore.Saved? = nil) -> TerminalTab {
        lastTheme = theme
        let id = fixedID ?? UUID()
        var started = launch
        started.sessionId = id.uuidString
        BenchProbe.mark("tab.open.begin")
        // A restored tab starts through `start(_:)`, which looks at its folder first. (The other starts were checked
        // by Permissions.ensureAccess before they got here.)
        let checked = saved != nil && start && helperSession == nil
        let start = start && !checked
        let adopted = start && helperSession == nil ? spares.take(for: started) as? SwiftTermCore : nil
        let core = adopted ?? SwiftTermCore(theme: theme)
        if adopted != nil { core.apply(theme) }
        let tab = TerminalTab(id: id, core: core, launch: launch, account: account)
        if let title {
            tab.attachesClaude = true
            tab.title = title
        }
        if case .claude(let resume) = launch.kind { tab.openedSessionId = resume }
        if let saved { adoptSaved(saved, in: tab) }
        core.delegate = self
        tabs.append(tab)
        watchOutput(tab)
        if case .claude = launch.kind { watchStart(tab) }
        if let helperSession {
            attaching[id] = helperSession
            core.expect(session: helperSession)
        }
        if adopted == nil {
            if start { begin(core, started, id) } else { unstarted[id] = started }
        }
        if let sessions { register(tab, in: sessions) }
        if checked { self.start(id) }
        // G7: a prompt queued for this folder (start from an issue) goes into Claude's input once it's ready.
        if start, helperSession == nil, let prompt = FirstPrompt.take(for: launch) { FirstPrompt.deliver(prompt, to: tab) }
        BenchProbe.mark("tab.open.end")
        changed(now: true)
        return tab
    }

    /// Starts the process of a tab opened with `start: false`. No-op for a running (or started) tab.
    func start(_ id: UUID) { start(id, folder: nil) }

    /// `folder`: the answer about its folder, when that came late. It is used as it is: asking again would get no
    /// answer in time either on a volume that is always slow.
    private func start(_ id: UUID, folder answer: FolderAccess.Verdict?) {
        guard var launch = unstarted[id], let tab = tab(id), tab.held == nil || tab.held == .folderBlocked else { return }
        if attaching[id] == nil {
            let verdict = answer ?? FolderAccess.check(launch.cwd) { [weak self, weak tab] late in
                guard let self, let tab, self.tab(id) === tab, tab.held == .folderSilent else { return }
                tab.held = nil
                self.start(id, folder: late)
            }
            switch verdict {
            case .ok?: break
            case .missing?:
                launch.cwd = Paths.home.path
                tab.cwd = launch.cwd
                sessions?.updateCwd(tabId: id, cwd: launch.cwd)
            case .blocked?:
                tab.held = .folderBlocked
                onFolderBlocked?(launch.cwd)
                return
            case nil:
                tab.held = .folderSilent
                changed(now: false)
                return
            }
        }
        tab.held = nil
        unstarted[id] = nil
        begin(tab.core, launch, id)
    }

    /// Tells the person that macOS blocks a restored tab's folder (MainWindowController).
    var onFolderBlocked: ((String) -> Void)?
    /// The folder may be readable now: start what waited for it.
    func retryBlocked() {
        for t in tabs where t.held == .folderBlocked { t.held = nil }
        startAllPending()
    }

    /// Tab restore, while a helper gives no answer: whether this tab's session runs is unknown, so it waits
    /// (`reconnecting`) until the helper has said.
    func hold(_ id: UUID) { tab(id)?.held = .helperSilent }

    /// The helper has answered: the tab shows its session, or (nil: it has none) starts as saved.
    func settle(_ id: UUID, session: String?) {
        guard let tab = tab(id), tab.held == .helperSilent, let launch = unstarted[id] else { return }
        tab.held = nil
        if let session {
            attaching[id] = session
            (tab.core as? SwiftTermCore)?.expect(session: session)
        } else {
            unstarted[id] = Self.renewed(launch, tab: id)
        }
        start(id)
        changed(now: true)
    }

    /// The launch of a tab whose id has been a helper session's before: under a new one.
    private static func renewed(_ launch: Launch, tab: UUID) -> Launch {
        var l = launch
        l.sessionId = tab.uuidString
        l.helperId = UUID().uuidString
        return l
    }

    /// What tabs.json knew about a restored tab: its Claude session, and whether Claude had ended.
    private func adoptSaved(_ s: TabRestore.Saved, in tab: TerminalTab) {
        guard s.kind == "claude" else { return }
        tab.openedSessionId = s.sessionId
        if let p = s.prompt { FirstPrompt.restore(p, to: tab.id) }
        guard s.ended == true, s.sessionId != nil else { return }
        tab.restoredEnded = true
        tab.attachesClaude = true
        if let t = s.title, !t.isEmpty {
            tab.title = t
            tab.claudeTitled = true   // the shell's own titles don't replace it
        }
    }

    /// Starts the tab's process, or (M6) attaches to its running helper session.
    private func begin(_ core: TerminalCore, _ launch: Launch, _ id: UUID) {
        if let session = attaching.removeValue(forKey: id), let st = core as? SwiftTermCore {
            st.attach(launch, helperSession: session)
            if let tab = tab(id), !tab.restoredEnded { FirstPrompt.claudeStarted(in: tab, running: true) }
        } else {
            core.start(launch)
            // (Nothing held for a tab that was just opened: `open` hands over its prompt after this.)
            if case .claude = launch.kind, let tab = tab(id) { FirstPrompt.claudeStarted(in: tab, running: false) }
        }
    }

    /// M6: tabs opened to show a helper session, until they attach (tab id → session id).
    private var attaching: [UUID: String] = [:]
    func isAttaching(_ id: UUID) -> Bool { attaching[id] != nil }

    /// Starts every tab still waiting (tab restore, after the first frame). One per run loop turn, so
    /// twenty restored tabs never cost one long turn.
    func startAllPending() {
        guard let id = tabs.first(where: { unstarted[$0.id] != nil && $0.held == nil })?.id else { return }
        start(id)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.startAllPending() }
        }
    }

    /// True while the tab was opened with `start: false` and not started yet.
    func isPending(_ id: UUID) -> Bool { unstarted[id] != nil }

    /// Launches of tabs opened with `start: false`, by tab id.
    private var unstarted: [UUID: Launch] = [:]

    /// No process yet: opened with `start: false`, or its off-main fork is still in flight.
    private func awaitingProcess(_ tab: TerminalTab) -> Bool {
        unstarted[tab.id] != nil || (tab.core.shellPid <= 0 && tab.core.isRunning)
    }

    func select(_ id: UUID?) {
        guard id != selectedID else { return }
        // V8: the tab about to be shown runs at full speed before its first frame.
        if let id { priority?.boost(id, for: SessionPriority.recentGrace) }
        selectedID = id
        // A restored tab still waiting for `startAllPending` starts now: it's about to be on screen (V11 #1).
        if let id { start(id) }
        if let id { tab(id)?.wasFocused = true }   // chosen by the user (or restore): its output counts once it's away
        focusChanged()
        changed(now: true)
    }

    /// Sidebar hover, ⌘K highlight: the session is likely to be shown next, so its tree returns to full
    /// priority before the click (spec 9b.6). It never resumes or restarts anything: V8 hibernation was
    /// removed and Mochi never closes a Claude session to save memory.
    func prewake(_ id: UUID) { priority?.boost(id, for: SessionPriority.recentGrace) }

    /// Ends the tab's process and drops it. The caller detaches the view first.
    func close(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: i)
        // G4: the last tab in a merged Mochi worktree offers to clean it up (asks before removing anything).
        GitWorktree.tabClosed(cwd: tab.cwd, otherCwds: tabs.map(\.cwd))
        unstarted[id] = nil
        attaching[id] = nil
        // One whose stream was lost may live on: that isn't noted as closed, or the next launch would end it.
        if (tab.core as? SwiftTermCore)?.cutOff != true { TabRestore.noteClosed(id, session: (tab.core as? SwiftTermCore)?.helperSessionId) }
        tab.core.delegate = nil
        end(tab)
        sessions?.unregister(tabId: id)
        FirstPrompt.forget(id)
        priority?.forget(id)
        lastStates[id] = nil
        if selectedID == id {
            selectedID = tabs.isEmpty ? nil : tabs[min(i, tabs.count - 1)].id
            focusChanged()
        }
        changed(now: true)
    }

    // MARK: Closed, but not gone yet (the new look's Undo)

    /// Tabs the person closed a moment ago. They are in no list and on no screen, and run on until the toast with its
    /// Undo is gone. Should the app end in between, they still count as closed (TabRestore).
    private(set) var parked: [TerminalTab] = []

    /// Takes the tab out of everything but keeps it alive. Returns where it stood, for `unpark`.
    func park(_ id: UUID) -> Int? {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        let tab = tabs.remove(at: i)
        parked.append(tab)
        sessions?.setHidden(id, true)
        // One whose stream was lost may live on: that isn't noted as closed, or the next launch would end it.
        if (tab.core as? SwiftTermCore)?.cutOff != true { TabRestore.noteClosed(id, session: (tab.core as? SwiftTermCore)?.helperSessionId) }
        if selectedID == id {
            selectedID = tabs.isEmpty ? nil : tabs[min(i, tabs.count - 1)].id
            focusChanged()
        }
        changed(now: true)
        return i
    }

    /// Undo: it is back where it stood, as if nothing had happened. false: it is gone already.
    @discardableResult
    func unpark(_ id: UUID, at i: Int) -> Bool {
        guard let p = parked.firstIndex(where: { $0.id == id }) else { return false }
        let tab = parked.remove(at: p)
        tabs.insert(tab, at: max(0, min(i, tabs.count)))
        TabRestore.noteOpen(id, session: (tab.core as? SwiftTermCore)?.helperSessionId)
        sessions?.setHidden(id, false)
        changed(now: true)
        return true
    }

    /// Nobody took it back: it ends now.
    func endParked(_ id: UUID) {
        guard let p = parked.firstIndex(where: { $0.id == id }) else { return }
        let tab = parked.remove(at: p)
        GitWorktree.tabClosed(cwd: tab.cwd, otherCwds: tabs.map(\.cwd))
        unstarted[id] = nil
        attaching[id] = nil
        tab.core.delegate = nil
        end(tab)
        sessions?.unregister(tabId: id)
        FirstPrompt.forget(id)
        priority?.forget(id)
        lastStates[id] = nil
    }

    /// The person closed the tab: ends whatever runs in it, or is still on its way.
    private func end(_ tab: TerminalTab) {
        let core = tab.core as? SwiftTermCore
        if tab.core.isRunning { tab.core.terminate(); return }
        // The helper may still hold it (ended, never attached, or its stream was lost).
        if let core, core.cutOff, let session = core.helperSessionId { endLost(session, core); return }
        if let session = core?.helperSessionId { Ptyd.kill(session) }
        // Without a helper to ask, what it ran can still be there: Mochi's copy of the pty keeps it from hanging up.
        guard let core, core.cutOff else { return }
        let leader = core.shellPid, since = core.shellStartedAt
        DispatchQueue.global(qos: .userInitiated).async {
            PtyHost.terminate(members: PtyHost.members(ofSession: leader, startedAt: since))
        }
    }

    /// Its stream ended, which says nothing about the session: another copy may show it now (OneCopy.swift, or Mochi beside
    /// Luar), or it runs on with nobody watching. The person closed a tab that looked ended and never agreed to end a
    /// living session, so one that lives stays, by its helper and by its process alike.
    private func endLost(_ session: String, _ core: SwiftTermCore) {
        let leader = core.shellPid, since = core.shellStartedAt
        DispatchQueue.global(qos: .userInitiated).async {
            switch Ptyd.look(up: session, patience: .infinity) {
            case .value(let info?): if !info.alive { Ptyd.kill(session) }      // it had ended: its helper lets go of it
            // Without a helper to ask, what it ran can still be there: Mochi's copy of the pty keeps it from hanging up.
            case .value(nil), .nobody, .silent: PtyHost.terminate(members: PtyHost.members(ofSession: leader, startedAt: since))
            }
        }
    }

    // MARK: Start over in place

    enum Restarted {
        case done
        /// It was still there after 8 s.
        case stillRunning
        /// Its helper gave no answer, so nothing was touched.
        case noAnswer
        /// The tab is being restarted already, is still starting, or was closed.
        case notNow
    }

    /// The person asked for this tab's session to start over: it is ended where it runs, and once its helper has
    /// said so and all of it is really gone (two Claudes must never write one transcript) started again in the
    /// current helper, under a new session id, in the same tab. Claude resumes its conversation; one that had
    /// already ended comes back as it was, offering Resume (`resumeEnded`: Resume was the click). A shell starts
    /// fresh in its folder.
    func restart(_ id: UUID, resumeEnded: Bool, done: @escaping (Restarted) -> Void = { _ in }) {
        guard let tab = tab(id), !tab.restarting, tab.held == nil, let core = tab.core as? SwiftTermCore, !core.reconnecting,
              core.helperSessionId != nil || !core.isRunning else { done(.notNow); return }
        var saved = TabRestore.saved(tab, host: nil) ?? TabRestore.Saved(kind: "shell", cwd: tab.cwd, accountId: nil, sessionId: nil)
        // A claude started by hand in a shell tab is a conversation like any other.
        if saved.kind == "shell", tab.live?.isClaude == true, let session = tab.claudeSession {
            saved.kind = "claude"
            saved.sessionId = session
            saved.accountId = (tab.live?.account ?? tab.account)?.id
        }
        if resumeEnded { saved.ended = nil }
        let session = core.helperSessionId, claude = tab.live?.claudePid ?? 0
        let shell = (pid: core.shellPid, since: core.shellStartedAt), wasAlive = tab.exitCode == nil || core.cutOff, lost = core.cutOff
        tab.restarting = true
        changed(now: true)
        // Owns its way to the end: a tab closed meanwhile must not leave whoever waits for `done` waiting.
        DispatchQueue.global(qos: .userInitiated).async {
            let end = Self.endForRestart(session: session, shell: shell, claude: claude, wasAlive: wasAlive, lost: lost)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    tab.restarting = false
                    guard self.tab(id) === tab else { done(.notNow); return }
                    if case .done = end {
                        if let session { TabRestore.noteReplaced(session) }
                        self.replace(tab, saved)
                    } else {
                        self.changed(now: true)
                    }
                    done(end)
                }
            }
        }
    }

    /// Off main. `.done` only when nothing of the old session is left that could still write to its transcript.
    nonisolated private static func endForRestart(session: String?, shell: (pid: pid_t, since: Double?), claude: pid_t,
                                                  wasAlive: Bool, lost: Bool) -> Restarted {
        var leader = shell.pid
        var orphaned = session == nil
        if let session {
            switch Ptyd.look(up: session, patience: 6) {
            case .value(let info?) where lost && info.alive && info.attached: return .stillRunning     // another copy shows it
            case .value(let info?): leader = info.pid   // a tab that hasn't attached yet knows no pid
            case .value(nil): orphaned = true   // over, or it ran in a helper that is gone and this is the next one
            case .nobody: orphaned = true
            case .silent: return .noAnswer
            }
        }
        var members = PtyHost.members(ofSession: leader, startedAt: leader == shell.pid ? shell.since : nil)
        if claude > 1, let p = PtyHost.processInfo(claude), !Ptyd.isGone(claude), PtyHost.isClaude(claude) { members[claude] = p.startTime }
        // Its shell had exited by itself: what it left in the background is the person's business, Claude isn't.
        if !wasAlive { members = members.filter { PtyHost.isClaude($0.key) } }
        if let session, !orphaned {
            switch Ptyd.end(session, patience: 6) {
            case .value: break
            case .nobody: orphaned = true
            case .silent: return .noAnswer
            }
        }
        if orphaned { PtyHost.terminate(members: members) }
        // SIGHUP, and SIGKILL after 5 s, come from whoever ended it.
        for _ in 0..<160 {
            if members.allSatisfy({ Ptyd.isGone($0.key) || PtyHost.processInfo($0.key)?.startTime != $0.value }) { return .done }
            usleep(50_000)
        }
        return .stillRunning
    }

    /// Shows a session that turned out to be alive after its stream was cut off.
    func reattach(_ id: UUID, session: String) {
        guard let tab = tab(id), !tab.restarting else { return }
        var saved = TabRestore.saved(tab, host: "helper") ?? TabRestore.Saved(kind: "shell", cwd: tab.cwd, accountId: nil, sessionId: nil)
        saved.ended = nil
        replace(tab, saved, showing: session)
    }

    /// A new session (or `showing` one that runs) in the old one's place in the sidebar and its pane.
    private func replace(_ old: TerminalTab, _ saved: TabRestore.Saved, showing session: String? = nil) {
        guard let i = tabs.firstIndex(where: { $0 === old }), let theme = lastTheme else { return }
        let account = saved.kind == "claude" ? (old.live?.account ?? old.account) : old.account
        let launch = TabRestore.launch(saved, account: account)
        let core = SwiftTermCore(theme: theme)
        let tab = TerminalTab(id: old.id, core: core, launch: launch, account: account)
        tab.title = old.title
        tab.claudeTitled = old.claudeTitled
        tab.wasFocused = old.wasFocused
        if case .claude(let resume) = launch.kind { tab.openedSessionId = resume }
        adoptSaved(saved, in: tab)
        old.core.delegate = nil
        core.delegate = self
        tabs[i] = tab
        watchOutput(tab)
        attaching[tab.id] = session   // or nothing: the old one may never have got to attach
        if let session { core.expect(session: session) }
        unstarted[tab.id] = Self.renewed(launch, tab: tab.id)
        priority?.forget(old.id)
        lastStates[old.id] = nil
        if let sessions { register(tab, in: sessions) }
        if case .claude = launch.kind { watchStart(tab) }
        start(tab.id)
        changed(now: true)   // `old` is still held here, so the stage can take its view out
        if selectedID == tab.id { tab.core.focus() }
    }

    func tab(_ id: UUID) -> TerminalTab? { tabs.first { $0.id == id } }

    /// QA A-6: types `claude --resume <id>` into the shell an ended Claude session left in the tab, on the
    /// session's account. False (nothing typed) when there is nothing to resume or something else runs in
    /// the shell's place.
    @discardableResult
    func resume(_ id: UUID) -> Bool {
        guard let tab = tab(id), let session = tab.resumableSessionId,
              let core = tab.core as? SwiftTermCore, core.shellInForeground else { return false }
        var command = PtyHost.claudeCommand(resume: session, configDir: (tab.live?.account ?? tab.account)?.dir.path)
        if let account = tab.live?.account ?? tab.account, !account.isPrimary {
            command = "CLAUDE_CONFIG_DIR=\(PtyHost.shellQuote(account.dir.path)) " + command
        }
        // Ctrl-U first: whatever was half typed at the prompt doesn't run with it.
        core.send("\u{15}" + command + "\r")
        comesBack(tab)
        return true
    }
    /// It was typed: the bar goes at once, and is back after a while if Claude isn't.
    private func comesBack(_ tab: TerminalTab) {
        tab.resuming = true
        changed(now: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.resumeGrace) { [weak self, weak tab] in
            MainActor.assumeIsolated {
                guard let tab, tab.resuming else { return }
                tab.resuming = false
                self?.changed(now: true)
            }
        }
    }

    /// Claude again in the shell that one left before there was a conversation. False: something else runs there.
    func startAgain(_ id: UUID) -> Bool {
        guard let tab = tab(id), tab.notice == .left, let core = tab.core as? SwiftTermCore, core.shellInForeground else { return false }
        let account = tab.live?.account ?? tab.account
        core.startClaude("\u{15}" + (account.map { $0.isPrimary ? "" : "CLAUDE_CONFIG_DIR=\(PtyHost.shellQuote($0.dir.path)) " } ?? "") + (PtyHost.claudeCommandOverride ?? PtyHost.claudeCommand(resume: nil, configDir: account?.dir.path)) + "\r")
        tab.startSeen = false
        sessions?.noteClaudeComes(tabId: tab.id)
        watchStart(tab)
        comesBack(tab)
        return true
    }

    /// How long the Resume bar stays away after a click if Claude doesn't come back (it failed to start).
    private static let resumeGrace: TimeInterval = 15

    private func tab(for core: TerminalCore) -> TerminalTab? { tabs.first { $0.core === core } ?? parked.first { $0.core === core } }

    // MARK: SessionStore bridge

    private func register(_ tab: TerminalTab, in sessions: SessionStore) {
        let kind: LiveSession.Kind = tab.isClaude ? .claude : .shell
        let pid = tab.core.shellPid
        sessions.register(tabId: tab.id, shellPid: pid, account: Self.account(for: tab, in: sessions),
                          cwd: tab.cwd, kind: kind)
        if !tab.title.isEmpty { sessions.updateTitle(tabId: tab.id, title: tab.title) }
        // pid 0 with no process on the way means the spawn failed. A tab still waiting for its process
        // (not started, or forking off main) is registered without a pid: SessionStore leaves it
        // alone until `terminal(_:spawned:)` hands over the pid.
        if (pid <= 0 && !awaitingProcess(tab)) || tab.exitCode != nil { sessions.noteExited(tabId: tab.id) }
        if tab.restoredEnded, let id = tab.claudeSession { sessions.noteClaudeEnded(tabId: tab.id, sessionId: id, name: tab.title) }
    }

    /// Shell tabs have no account of their own; a claude started in one runs on the primary.
    private static func account(for tab: TerminalTab, in sessions: SessionStore) -> Account {
        if let a = tab.account { return a }
        if let dir = tab.launch.configDir, let a = sessions.accounts.first(where: { $0.dir.path == dir }) { return a }
        return sessions.accounts.first(where: \.isPrimary)
            ?? Account(index: 1, name: "main", dir: Paths.home.appendingPathComponent(".claude"), isPrimary: true)
    }

    private func apply(_ snap: SessionSnapshot) {
        var any = false
        var stateMoved = false
        for t in tabs {
            let next = snap.session(t.id)
            let hadClaude = t.live?.isClaude ?? false, hasClaude = next?.isClaude ?? false
            if next != t.live { t.live = next; any = true }
            if hasClaude, !hadClaude {   // started by hand in a shell, or by resume
                watchStart(t)
                if t.restoredEnded { FirstPrompt.claudeStarted(in: t, running: false) }
            }
            if next?.status == .working { FirstPrompt.claudeWorks(in: t.id) }
            if hadClaude, !hasClaude { endStart(t); t.startSeen = false }
            let st = t.state
            if t.resuming, st != .exited { t.resuming = false }
            if lastStates[t.id] != st { lastStates[t.id] = st; stateMoved = true }
        }
        if any { changed(now: false) }
        // V8: priorities depend on working/idle/waiting, not on every title change.
        if stateMoved { priority?.schedule() }
    }

    /// Selection or key-window change: tell SessionStore which tab is focused, and clear it.
    private func focusChanged() {
        sessions?.setFocusedTab(focusedTabID)
        // V8 "recently used" clock follows the selection (the tab the user last chose), whether or not
        // the window is key; on-screen checks use selection and panes separately.
        let now = selectedID
        if now != lastFocusedID {
            priority?.focusChanged(from: lastFocusedID, to: now)
            lastFocusedID = now
        }
        defer { rearmOutputWatches() }
        guard let id = focusedTabID, let tab = tab(id) else { return }
        tab.wasFocused = true
        if tab.hasNewOutput { tab.hasNewOutput = false; onUnreadChange?(); DataSpine.shared?.shellMoved() }
        tab.localAttention = false
        sessions?.clearAttention(tabId: id)
        onFocus?(id)
    }

    // MARK: Unread output (plain shells)

    /// Hooks the core's output handler (parse thread, once per batch) to the tab's watch. Only SwiftTermCore
    /// has one. MochiTerminalView keeps any number of extra output observers, so Bench's own (and tests')
    /// sit next to this one instead of replacing it.
    private func watchOutput(_ tab: TerminalTab) {
        guard let core = tab.core as? SwiftTermCore else { return }
        let watch = tab.outputWatch, start = tab.startOutput
        let id = tab.id
        core.terminalView.setProcessOutputHandler { [weak self] in
            if start.take() { DispatchQueue.main.async { MainActor.assumeIsolated { self?.scheduleStartCheck(id) } } }
            guard watch.take() else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.outputWhileAway(id) } }
        }
    }

    // MARK: Claude's start (the trust question)

    /// A folder Claude hasn't seen opens on "do you trust this folder?", which neither OSC 7501 nor the sessions
    /// file reports: the tab read as idle. While Claude starts, its screen is read `startSettle` after an output
    /// batch (never on a timer: a question left unanswered costs nothing) until its prompt box is up, it
    /// works, or it exits.
    private static let startSettle: TimeInterval = 0.25

    private func watchStart(_ tab: TerminalTab) {
        guard !tab.watchesStart, !tab.startSeen, tab.core is SwiftTermCore else { return }
        tab.watchesStart = true
        tab.startSawClaude = false
        tab.startOutput.arm(true)
        scheduleStartCheck(tab.id)   // what is on screen already
    }

    private func scheduleStartCheck(_ id: UUID) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.startSettle) { [weak self] in
            MainActor.assumeIsolated { self?.checkStart(id) }
        }
    }

    private func checkStart(_ id: UUID) {
        guard let tab = tab(id), tab.watchesStart, let core = tab.core as? SwiftTermCore else { return }
        tab.startOutput.arm(true)   // before reading, so output during the read asks for another look
        if core.claudeActive { tab.startSawClaude = true } else if tab.startSawClaude {
            endStart(tab)
            // Its sessions file only comes after the trust question: who left before that is missed by nobody else.
            if tab.isClaudeTab, tab.claudeSession == nil { sessions?.noteClaudeLeft(tabId: tab.id) }
            return
        }
        guard let screen = ClaudeScreen.read(core) else { return }
        if screen.atPrompt { tab.startSeen = true; endStart(tab); return }
        let asks = screen.asksTrust
        setAsksTrust(tab, asks)
        if !asks { FirstPrompt.questionGone(tab) }
    }

    private func endStart(_ tab: TerminalTab) {
        guard tab.watchesStart else { return }
        tab.watchesStart = false
        tab.startOutput.arm(false)
        setAsksTrust(tab, false)
        FirstPrompt.questionGone(tab)
    }

    private func setAsksTrust(_ tab: TerminalTab, _ on: Bool) {
        // Before SessionStore hears of it, as in `raise`: the notification's text.
        if on, tab.live?.asksTrust != true {
            tab.lastAttention = .init(reason: .needsInput, text: "Asks if you trust this folder", at: Date())
        }
        sessions?.setAsksTrust(tabId: tab.id, on)
    }

    private func outputWhileAway(_ id: UUID) {
        guard let tab = tab(id), !tab.hasNewOutput, !isShown(id) else { return }
        if Look.akari, !printed(tab) {
            // looked at again in a second: a program that redraws all the time costs no more than that
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in MainActor.assumeIsolated { self?.rearmOutputWatches() } }
            return
        }
        news(tab)
    }
    private func news(_ tab: TerminalTab) {
        tab.hasNewOutput = true
        onUnreadChange?()
        DataSpine.shared?.shellMoved()
    }
    /// Whether what came is something a command printed: no prompt drawn again, no full-screen program redrawing itself, and
    /// no answer to another size (terminals out of sight are resized too).
    private func printed(_ tab: TerminalTab) -> Bool {
        let grid = tab.core.grid
        if let was = tab.left?.grid, let grid, (was.cols, was.rows) != (grid.cols, grid.rows) { tab.left?.grid = grid; return false }
        guard grid?.isAlternate != true else { return false }
        // a shell that doesn't tell its commands: anything, once its first prompt must be there
        guard let last = tab.core.lastCommand else { return Date().timeIntervalSince(tab.startedAt) > 3 }
        return last.isRunning
    }
    /// A command that was worth a name is over, and nobody looked.
    private func ended(_ tab: TerminalTab) {
        guard Look.akari, !tab.hasNewOutput, let left = tab.left, let b = tab.core.lastCommand, let at = b.finishedAt,
              at > left.at, at.timeIntervalSince(b.startedAt) >= ShellWords.settles else { return }
        news(tab)
    }

    /// On screen: the focused tab, or one shown in a split pane.
    private func isShown(_ id: UUID, visible: Set<UUID>? = nil) -> Bool {
        id == focusedTabID || (visible ?? visibleTabIDs?() ?? []).contains(id)
    }

    /// A tab that has been looked at and is away now trips on its next output batch. Called at every focus
    /// change and structural change (a pane opening or closing changes who is visible): a few bools.
    private func rearmOutputWatches() {
        let visible = visibleTabIDs?() ?? []
        if Look.akari {
            for t in tabs where !t.isClaude {
                let shown = isShown(t.id, visible: visible)
                if shown { t.left = nil } else if t.left == nil, t.wasFocused { t.left = (Date(), t.core.grid) }
                // in a pane it is looked at as well
                if shown, t.hasNewOutput { t.hasNewOutput = false; onUnreadChange?(); DataSpine.shared?.shellMoved() }
            }
        }
        for t in tabs { t.outputWatch.arm(t.wasFocused && !t.hasNewOutput && !isShown(t.id, visible: visible)) }
    }

    private func raise(_ tab: TerminalTab, _ reason: TerminalTab.AttentionEvent.Reason, text: String?) {
        // Recorded before SessionStore hears of it: its onAttention fires synchronously and reads this.
        tab.lastAttention = .init(reason: reason, text: text, at: Date())
        // V8: a session that wants the user runs at full speed for a while.
        priority?.boost(tab.id)
        // Every tab is registered while `sessions` is set; SessionStore ignores the focused tab itself.
        if let sessions {
            sessions.noteAttention(tabId: tab.id)
        } else if tab.id != focusedTabID {
            tab.localAttention = true
        }
    }

    private func changed(now: Bool) {
        // The stage follows onChange (who is visible), so the watches are re-armed after it.
        if now { lastFlush = Date(); onChange?(); rearmOutputWatches(); return }
        guard !flushPending else { return }
        flushPending = true
        // Leading edge when quiet, then at most every 0.25 s.
        let wait = max(0, Self.flushInterval - Date().timeIntervalSince(lastFlush))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            self.flushPending = false
            self.lastFlush = Date()
            self.onChange?()
            self.rearmOutputWatches()
        }
    }

    /// Runs `onChange` now (a pane layout change that selects nothing new: the stage's drag-and-drop).
    func refresh() { changed(now: true) }

    // MARK: TerminalCoreDelegate

    func terminal(_ core: TerminalCore, titleChanged title: String) {
        guard let tab = tab(for: core) else { return }
        let clean = Self.cleanTitle(title)
        // QA A-6: Claude's titles start with its status glyph (✳, spinner dots). Once Claude has titled the
        // tab, a plain title (or none) is the shell's, after Claude exited: the session keeps its name.
        let fromClaude = Self.isClaudeTitle(title)
        if fromClaude { tab.claudeTitled = true } else if tab.claudeTitled { return }
        // "Claude Code" is the generic startup title: the folder says more until Claude names the session.
        // Claude also goes back to it as it exits: a name it already has stays.
        let useful = clean == "Claude Code" ? "" : clean
        if useful.isEmpty, tab.claudeTitled, !tab.title.isEmpty { return }
        guard useful != tab.title else { return }
        tab.title = useful
        sessions?.updateTitle(tabId: tab.id, title: useful.isEmpty ? nil : useful)
        changed(now: false)
    }

    /// A shell's command started or ended: it may have been a server (DataSpine; nothing in today's look).
    func terminal(_ core: TerminalCore, blocksChanged blocks: [CommandBlock]) {
        guard let tab = tab(for: core), !tab.isClaude else { return }
        ended(tab)
        DataSpine.shared?.shellCommandChanged(tab.id)
    }

    func terminal(_ core: TerminalCore, directoryChanged path: String) {
        guard let tab = tab(for: core) else { return }
        let p = path.hasPrefix("file://") ? (URL(string: path)?.path ?? path) : path
        guard !p.isEmpty, p != tab.cwd else { return }
        tab.cwd = p
        sessions?.updateCwd(tabId: tab.id, cwd: p)
        changed(now: false)
    }

    func terminal(_ core: TerminalCore, statusChanged status: ClaudeStatus) {
        guard let tab = tab(for: core), let root = status.root else { return }
        let before = tab.claudeState
        tab.claudeState = root.state
        let finished = before == .working && (root.state == .done || root.state == .idle)
        if root.state == .working { FirstPrompt.claudeWorks(in: tab.id); tab.startSeen = true; endStart(tab) } else { watchStart(tab) }

        if let sessions {
            let agents = status.agents.map {
                ReportedAgent(id: $0.id, name: $0.title ?? $0.message ?? $0.id,
                              running: $0.state == .working || $0.state == .waiting)
            }
            if let state = Self.reported(root.state) {
                if state == .waiting { tab.lastAttention = .init(reason: .needsInput, text: root.message, at: Date()) }
                else if finished { tab.lastAttention = .init(reason: .finished, text: root.message, at: Date()) }
                sessions.noteStatus(tabId: tab.id, state: state, agents: agents)
            }
            // busy → idle while unfocused is "waiting for you" (spec 5.2), whether or not SessionStore
            // has matched the sessions file yet. Raising is idempotent there.
            if finished, tab.id != focusedTabID { sessions.noteAttention(tabId: tab.id) }
            if root.state == .waiting || finished { priority?.boost(tab.id) }
            // G4: a turn in a worktree may have merged its branch (at most one check a minute per worktree).
            if finished { GitWorktree.refreshMerged(cwds: [tab.cwd]) }
        } else {
            // Unregistered: the M1 local rules.
            if finished, tab.id != focusedTabID { tab.localAttention = true }
            if root.state == .working { tab.localAttention = false }
        }
        changed(now: false)
    }

    func terminal(_ core: TerminalCore, notification: TerminalNotification) {
        guard let tab = tab(for: core) else { return }
        let text = [notification.title, notification.body].compactMap { $0 }.joined(separator: " · ")
        raise(tab, .notification, text: text.isEmpty ? nil : text)
        changed(now: false)
    }

    func terminal(_ core: TerminalCore, spawned pid: pid_t) {
        guard let tab = tab(for: core) else { return }
        sessions?.updateShellPid(tabId: tab.id, pid: pid > 0 ? pid : nil)
        priority?.schedule()
    }

    func terminalStateChanged(_ core: TerminalCore) { changed(now: false) }

    func terminal(_ core: TerminalCore, exited code: Int32?) {
        guard let tab = tab(for: core) else { return }
        tab.exitCode = .some(code)
        tab.claudeState = nil
        endStart(tab)
        sessions?.noteExited(tabId: tab.id)
        changed(now: true)
    }

    /// OSC 7501 root state → what SessionStore takes. `clear` and `unknown` say nothing new.
    static func reported(_ s: ClaudeStatus.Record.State) -> ReportedState? {
        switch s {
        case .working: return .working
        case .idle, .done: return .idle
        case .waiting: return .waiting
        case .clear, .unknown: return nil
        }
    }

    /// A title Claude set: it starts with a status glyph rather than a word or a path.
    static func isClaudeTitle(_ raw: String) -> Bool {
        guard let c = raw.trimmingCharacters(in: .whitespacesAndNewlines).first else { return false }
        return !(c.isLetter || c.isNumber) && c.unicodeScalars.first.map { $0.value > 0x7F } == true
    }

    /// Claude prefixes its titles with a status glyph (✳, spinner dots); keep the words.
    static func cleanTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = trimmed.firstIndex { $0.isLetter || $0.isNumber || $0 == "~" || $0 == "/" } ?? trimmed.endIndex
        return String(trimmed[start...]).trimmingCharacters(in: .whitespaces)
    }
}
