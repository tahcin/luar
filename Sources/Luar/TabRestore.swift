import AppKit
import PtydProto

/// Open tabs survive a Mochi restart (spec 7.1). Sessions in the mochi-ptyd helper (M6) keep running
/// through a quit, crash or rebuild: on launch their tabs attach again (same tab id, the helper replays
/// the screen). In-process sessions end with Mochi, but Claude keeps each conversation on disk, so Mochi
/// saves its tabs as they change and reopens them on launch: Claude tabs with `claude --resume <id>` on
/// the same account, shells in the same folder. Only a turn that was mid-flight is lost, which is why
/// build.sh still refuses while Claude is working in-process (it reads `working` from this file).
@MainActor
enum TabRestore {
    struct Saved: Codable, Equatable {
        var kind: String              // "claude" | "shell"
        var cwd: String
        var accountId: String?        // Account.id (its config dir path)
        var sessionId: String?        // Claude's session id, for --resume
        /// When the tab first started, so its row keeps its age across restarts (QA B-9). Older files have none.
        var startedAt: Date? = nil
        /// M6: the tab's id, which is also its mochi-ptyd session id when `host` is "helper".
        var id: String? = nil
        /// M6: "helper" when the session runs in mochi-ptyd (it survives Mochi); nil for in-process.
        var host: String? = nil
        /// Claude had already ended (or its helper went away): the tab comes back as a shell offering Resume, and
        /// Claude isn't started. `title` is what the ended session was called; nothing running sets it again.
        var ended: Bool? = nil
        var title: String? = nil
        /// A first prompt the user hasn't sent yet (FirstPrompt): offered again when the tab comes back.
        var prompt: FirstPrompt.Pending? = nil
    }

    struct State: Codable, Equatable {
        var tabs: [Saved]
        var selected: Int?
        var windowOpen: Bool
        /// In-process Claude tabs mid-turn right now; build.sh refuses to quit Mochi while this is above 0.
        /// (Helper sessions keep running through a rebuild and don't count.)
        var working: Int
        /// Split panes (R8): indices into `tabs` shown side by side, and their direction.
        var panes: [Int]? = nil
        var axis: String? = nil
        /// The new look: the same panes as columns that stack.
        var columns: [[Int]]? = nil
        /// What the person closed lately, which is not brought back whatever a helper still reports: sessions by
        /// their id, tabs as "tab:<id>" (a tab's session has an id of its own once it was started over).
        var closed: [String]? = nil
    }

    /// MOCHI_TABS_FILE points a test instance at its own file (and turns restore on for it).
    private static let testFile = ProcessInfo.processInfo.environment["MOCHI_TABS_FILE"]
    static let url = testFile.map { URL(fileURLWithPath: $0) } ?? Paths.support.appendingPathComponent("tabs.json")
    private static var last: State?
    /// Set once the app starts quitting: tabs closing on the way out must not overwrite the list.
    /// Test instances (`--debug-control`, or a bare `swift build` binary) never touch it.
    static var frozen = testFile == nil
        && (Bundle.main.bundleIdentifier == nil || CommandLine.arguments.contains("--debug-control"))

    private static var closed: [String] = []

    /// The person closed this tab (it has left the list already). Saved at once rather than with the usual 0.3 s
    /// delay, so that quitting or a crash right after a close doesn't bring it back.
    static func noteClosed(_ id: UUID, session: String?) { note(["tab:" + id.uuidString] + (session.map { [$0] } ?? [])) }

    /// The person took a close back.
    static func noteOpen(_ id: UUID, session: String?) {
        closed.removeAll { $0 == "tab:" + id.uuidString || $0 == session }
        if let wc = MainWindowController.existing { save(wc) }
    }

    /// The tab lives on with another session: this one is over, and its helper has confirmed it.
    static func noteReplaced(_ session: String) { note([session]) }

    private static func note(_ ids: [String]) {
        closed = (closed + ids).suffix(200)
        if let wc = MainWindowController.existing { save(wc) }
    }

    /// The tab a helper session belongs to.
    private static func tabId(_ s: SessionInfo) -> String { s.meta["tab"] ?? s.id }
    private static func isClosed(_ s: SessionInfo) -> Bool { closed.contains(s.id) || closed.contains("tab:" + tabId(s)) }

    /// The file is written here, in order, so that a slow disk never holds up a click.
    private static let writer = DispatchQueue(label: "mochi.tabs.save", qos: .userInitiated)

    /// Quitting: the last state, on disk before the process goes.
    static func finish() {
        if let wc = MainWindowController.existing { save(wc) }
        writer.sync {}
        frozen = true
    }

    /// What a tab is saved as; nil when there is nothing to bring back: an ended plain shell, or an ended
    /// Claude that never had a session. Every other tab in the sidebar stays in the list.
    static func saved(_ tab: TerminalTab, host: String?) -> Saved? {
        let lost = (tab.core as? SwiftTermCore)?.cutOff == true
        // (A tab still waiting for word of its session is what it was saved as.)
        let ended = tab.state == .exited || (tab.held != nil && tab.restoredEnded)
        // The shell an ended Claude without a session left behind is a plain shell.
        if tab.isClaudeTab, !ended || tab.claudeSession != nil {
            return Saved(kind: "claude", cwd: tab.cwd, accountId: (tab.live?.account ?? tab.account)?.id,
                         sessionId: tab.claudeSession, startedAt: tab.live?.startedAt, id: tab.id.uuidString, host: host,
                         ended: ended ? true : nil, title: ended ? tab.displayTitle : nil, prompt: FirstPrompt.unsent(tab.id))
        }
        guard !ended || lost || (tab.isClaudeTab && tab.exitCode == nil) else { return nil }
        return Saved(kind: "shell", cwd: tab.cwd, accountId: nil, sessionId: nil, startedAt: tab.live?.startedAt,
                     id: tab.id.uuidString, host: host)
    }

    /// How a saved tab starts when its session isn't running anywhere: Claude with `--resume`, or a shell (for a
    /// Claude that had ended, on its account, so Resume can be typed into it). Whether its folder still exists is
    /// TabsModel.start's to find out, off main: on a dead network volume that question alone can hang.
    static func launch(_ s: Saved, account: Account?) -> Launch {
        let folder = s.cwd
        guard s.kind == "claude", let account else { return Launch(kind: .shell, cwd: folder, configDir: nil) }
        let configDir = account.isPrimary ? nil : account.dir.path
        if s.ended == true { return Launch(kind: .shell, cwd: folder, configDir: configDir) }
        // A session that never got a prompt has no transcript, and --resume would fail on it.
        let resume = s.sessionId.flatMap { id in
            ProjectPaths.transcript(account: account, cwd: s.cwd, sessionId: id)
                .flatMap { FileManager.default.fileExists(atPath: $0.path) ? id : nil }
        }
        return Launch(kind: .claude(resume: resume), cwd: folder, configDir: configDir)
    }

    /// Cheap; called on every tab or session change (already ≤4/s). Writes only when it changed.
    static func save(_ wc: MainWindowController) {
        guard !frozen, launchDone, OneCopy.isMine else { return }
        let kept = wc.tabs.tabs.compactMap { tab in Self.saved(tab, host: Self.inHelper(tab, wc) ? "helper" : nil).map { (tab, $0) } }
        let tabs = kept.map(\.0), saved = kept.map(\.1)
        let shown = wc.stage.shownTabIDs.compactMap { id in tabs.firstIndex { $0.id == id } }
        let state = State(tabs: saved, selected: tabs.firstIndex { $0.id == wc.tabs.selectedID },
                          windowOpen: wc.isOpen, working: tabs.filter { $0.isWorking && !Self.inHelper($0, wc) }.count,
                          panes: shown.count > 1 ? shown : nil, axis: shown.count > 1 ? wc.stage.axis.rawValue : nil,
                          columns: shown.count > 1 && Look.akari ? wc.stage.grid.columns.map { $0.compactMap { id in tabs.firstIndex { $0.id == id } } } : nil,
                          closed: closed.isEmpty ? nil : closed)
        guard state != last else { return }
        last = state
        writer.async { [url] in
            guard let data = try? JSONEncoder().encode(state) else { return }
            write(data, to: url)
        }
    }

    /// In one step (a reader sees the old list or the new one), and for this user's eyes only: it says what is worked
    /// on where, and can hold a prompt.
    nonisolated private static func write(_ data: Data, to url: URL) {
        let temp = url.path + ".new"
        unlink(temp)
        let fd = Darwin.open(temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        let whole = data.withUnsafeBytes { raw -> Bool in
            var off = 0
            while off < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                if n < 0 { if errno == EINTR { continue }; return false }
                off += n
            }
            return true
        }
        close(fd)
        if !whole || rename(temp, url.path) != 0 { unlink(temp) }
    }

    /// M6: the tab's session runs in mochi-ptyd (or is about to attach to one).
    static func inHelper(_ tab: TerminalTab, _ wc: MainWindowController) -> Bool {
        (tab.core as? SwiftTermCore)?.helperSessionId != nil || tab.held == .helperSilent
    }

    /// Nothing is saved until launch has restored (or skipped restoring) the last list: creating the
    /// window controller saves its empty tab list, which must not overwrite the file first.
    private static var launchDone = false

    /// The saved list, read once at launch (`windowOpensAtLaunch` and `restoreAtLaunch` share it).
    private static var pending: State?
    private static var pendingRead = false

    private static func readPending() -> State? {
        if pendingRead { return pending }
        pendingRead = true
        if !frozen { chmod(url.path, 0o600) }   // older Mochis wrote it readable by everyone
        guard !frozen, let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(State.self, from: data) else { return nil }
        closed = state.closed ?? []
        guard MochiSettings.restoreOnLaunch, !state.tabs.isEmpty else { return nil }
        pending = state
        return state
    }

    /// Whether launch will reopen the window, without opening anything: lets the app start Metal and
    /// pick its activation policy before AppKit finishes launching. Cheap (one small file).
    static func windowOpensAtLaunch() -> Bool { readPending()?.windowOpen ?? false }

    /// At launch: reopens what was open last time. Returns whether the window should be shown.
    ///
    /// Only the tabs the first frame shows are started now: everything up to the selected tab and the
    /// split panes (the sidebar keeps its saved order). The rest start one per run-loop turn right after
    /// the first frame (LaunchPhase), so the window and its terminal come up before the other shells do.
    static func restoreAtLaunch() -> Bool {
        // M6: sessions still running in the helper come back whatever the setting or the file says: a
        // running session is never left without a tab (spec 9b.5). One local round trip (no helper: none), and one
        // more per helper left from before a logout. A helper that doesn't answer at once is asked again in the
        // background (`settle`); until it has, the tabs it may hold wait instead of being started a second time.
        if Ptyd.available { Ptyd.replaceGhostHelper() }
        let found = Ptyd.available ? Ptyd.listAll(timeout: 0.25) : (sessions: [], silent: [])
        let saved = readPending()
        let live = openable(found.sessions)
        silent = found.silent
        guard saved != nil || !live.isEmpty else { launchDone = true; settle([:]); return false }
        let state = saved ?? State(tabs: [], selected: nil, windowOpen: false, working: 0)
        pending = nil
        last = saved
        let wc = MainWindowController.shared
        let accounts = AccountDiscovery.discover()
        // By the tab they belong to; the newest if a tab was started over and the old one is still on its way out.
        var helperSessions: [String: SessionInfo] = [:], extra: [SessionInfo] = []
        for info in live.sorted(by: { $0.startedAt > $1.startedAt }) {
            if helperSessions[tabId(info)] == nil { helperSessions[tabId(info)] = info } else { extra.append(info) }
        }
        var waiting: [UUID: String] = [:]
        func open(_ s: Saved, start: Bool) -> UUID {
            // By id alone: a Mochi killed right after opening a tab may not have saved its `host` yet, and starting
            // that tab again would put a second session beside the one still running.
            if let id = s.id, let info = helperSessions.removeValue(forKey: id),
               let tab = attach(info, wc, accounts, saved: s, start: start) {
                return tab
            }
            let account = s.kind == "claude" ? accounts.first { $0.id == s.accountId } ?? accounts.first : nil
            // Its helper hasn't said yet whether it runs.
            if !silent.isEmpty, s.host == "helper", let id = s.id, let uuid = UUID(uuidString: id) {
                let tab = wc.openTab(launch(s, account: account), account: account, start: false, id: uuid, restoring: s)
                wc.tabs.hold(tab)
                waiting[tab] = id
                return tab
            }
            // It starts again under the id it had: a terminal's own name and what its panel showed go by that. Its session
            // gets a new one, since the old may still be on its way out in a helper.
            var l = launch(s, account: account)
            let kept = s.id.flatMap(UUID.init(uuidString:)).flatMap { wc.tabs.tab($0) == nil ? $0 : nil }
            if kept != nil { l.helperId = UUID().uuidString }
            return wc.openTab(l, account: account, start: start, id: kept, restoring: s)
        }
        let panes = (state.panes ?? []).filter { $0 >= 0 && $0 < state.tabs.count }
        let selected = state.selected.flatMap { $0 < state.tabs.count ? $0 : nil }
        // Every saved tab gets its sidebar row before the first frame; only the ones on screen (the
        // selected tab and split panes) start their shell now, the rest one per turn after the frame.
        let visible = Set(panes + [selected ?? 0])
        let opened: [UUID] = state.tabs.enumerated().map { open($0.element, start: visible.contains($0.offset)) }
        for (id, s) in zip(opened, state.tabs) { if let t = s.startedAt { wc.sessions.restoreStartedAt(tabId: id, t) } }
        // Helper sessions with no saved tab (Mochi crashed before saving, or restore is off): after the rest.
        let orphans = (Array(helperSessions.values) + extra).sorted { $0.startedAt < $1.startedAt }.compactMap { info -> UUID? in
            // Not started here: selecting the first one below starts it, the rest start after the first frame.
            attach(info, wc, accounts, saved: nil, start: false)
        }
        if state.tabs.isEmpty, let first = orphans.first { wc.tabs.select(first) }
        if panes.count > 1, panes.count == state.panes?.count {
            // First pane shows the first saved tab; the rest are split in after it.
            wc.tabs.select(opened[panes[0]])
            let axis = TerminalStage.Axis(rawValue: state.axis ?? "") ?? .columns
            for i in panes.dropFirst() { wc.stage.insertPane(tabID: opened[i], axis: axis) }
            if Look.akari, let c = state.columns, c.flatMap({ $0 }) == panes { wc.stage.putGrid(StageGrid(grid: PaneGrid(c.map { $0.map { opened[$0] } }), focused: wc.stage.focusedTabID)) }
        }
        if let i = selected { wc.tabs.select(opened[i]) }
        LaunchPhase.afterFirstFrame("launch.restore.startPending") {
            wc.tabs.startAllPending()
            // The whole list is back (rows existed from the start), so saving can resume.
            launchDone = true
            BenchProbe.mark("launch.restore.allTabs")
            save(wc)
            wc.mentionEarlierLogin()
            settle(waiting)
        }
        return state.windowOpen
    }

    // MARK: Helpers that answer late

    /// Helpers (their sockets) that gave no answer at launch.
    private static var silent: [String] = []

    /// The sessions to show, without the ones the person closed: their helper hadn't finished ending those (or never
    /// heard), so that is seen to.
    private static func openable(_ all: [SessionInfo]) -> [SessionInfo] {
        let tabs = all.filter { $0.role == "tab" }
        for s in tabs where isClosed(s) && !s.attached { Ptyd.kill(s.id) }     // one that somebody shows isn't over
        return tabs.filter { !isClosed($0) }
    }

    /// A tab showing the helper session `info`, under the id it had.
    private static func attach(_ info: SessionInfo, _ wc: MainWindowController, _ accounts: [Account], saved: Saved?, start: Bool) -> UUID? {
        guard var uuid = UUID(uuidString: tabId(info)) else { return nil }
        if wc.tabs.tab(uuid) != nil { uuid = UUID() }
        let kind = saved?.kind ?? info.meta["kind"] ?? "shell", cwd = saved?.cwd ?? info.meta["cwd"] ?? Paths.home.path
        let configDir = info.meta["configDir"]
        let account = kind != "claude" ? nil : accounts.first { $0.id == saved?.accountId }
            ?? accounts.first { configDir != nil && $0.dir.path == configDir } ?? accounts.first { $0.isPrimary } ?? accounts.first
        let launch = Launch(kind: account == nil ? .shell : .claude(resume: nil), cwd: cwd,
                            configDir: account.flatMap { $0.isPrimary ? nil : $0.dir.path })
        let id = wc.openTab(launch, account: account, start: start, helperSession: info.id, id: uuid, restoring: saved)
        if saved == nil { wc.sessions.restoreStartedAt(tabId: id, Date(timeIntervalSince1970: info.startedAt)) }
        return id
    }

    /// Asks the silent helpers again, in the background and for as long as they live, and settles each waiting tab
    /// (`waiting`: tab → the id its session goes by) as soon as its answer is in: it shows its session, or, once no
    /// helper is left that could have it, starts as saved.
    /// Each round waits longer for an answer than the last (a helper that is slow every time is heard in the end).
    private static func settle(_ waiting: [UUID: String], timeout: Double = 2) {
        guard !silent.isEmpty else { return }
        let asked = silent
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Ptyd.listAll(timeout: timeout, only: asked)
            if found.silent.count == asked.count { usleep(500_000) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    silent = found.silent
                    let wc = MainWindowController.shared
                    var rest = waiting
                    adopt(found.sessions, wc) { info in
                        guard let tab = rest.first(where: { $0.value == tabId(info) })?.key else { return false }
                        rest[tab] = nil
                        wc.tabs.settle(tab, session: info.id)
                        return true
                    }
                    if silent.isEmpty { for tab in rest.keys { wc.tabs.settle(tab, session: nil) } } else { settle(rest, timeout: min(60, timeout * 2)) }
                    wc.mentionEarlierLogin()
                }
            }
        }
    }

    /// Gives every session without a tab one (a running session is never left unseen).
    private static func adopt(_ found: [SessionInfo], _ wc: MainWindowController, claim: (SessionInfo) -> Bool = { _ in false }) {
        let shown = Set(wc.tabs.tabs.compactMap { ($0.core as? SwiftTermCore)?.helperSessionId })
        for info in openable(found).sorted(by: { $0.startedAt > $1.startedAt }) where !shown.contains(info.id) && !claim(info) {
            _ = attach(info, wc, AccountDiscovery.discover(), saved: nil, start: true)
        }
    }

    /// Once, a few seconds after launch: a session that came up in a helper only now (the last Mochi asked a stalled
    /// one for it and was gone before it got there).
    static func adoptStrays() {
        guard Ptyd.available else { return }
        DispatchQueue.global(qos: .utility).async {
            let found = Ptyd.listAll(timeout: 2).sessions
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard launchDone, silent.isEmpty, let wc = MainWindowController.existing else { return }
                    // One that somebody shows is no stray: taking it would take it from them.
                    adopt(found.filter { $0.alive && !$0.attached }, wc)
                }
            }
        }
    }
}
