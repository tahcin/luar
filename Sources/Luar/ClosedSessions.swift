import AppKit

// The sessions and shells closed since the app was opened, for "Reopen the last one" (⇧⌘T), and "Continue last" in a
// project's menu. Only in memory: after a restart the same conversations are in ⌘K and on the project's page.

@MainActor
enum ClosedSessions {
    struct Entry {
        let title: String
        let saved: TabRestore.Saved
        let account: Account?
        /// What ran in it, to be sure it is gone before the conversation is opened again.
        let shell: pid_t
        let shellStart: Double?
        let helper: String?
        /// The tab it was, while its close can still be taken back.
        var tab: UUID?
    }

    private(set) static var list: [Entry] = []
    static var last: Entry? { list.last }
    private static var reopening = false

    /// Just before a tab the person closes goes.
    static func note(_ tab: TerminalTab, title: String) {
        guard var saved = TabRestore.saved(tab, host: nil) else { return }   // nothing in it to bring back
        saved.id = nil   // the new tab has an id of its own; this one is on record as closed
        let core = tab.core as? SwiftTermCore
        push(Entry(title: title.isEmpty ? tab.displayTitle : title, saved: saved, account: tab.live?.account ?? tab.account,
                   shell: tab.core.shellPid, shellStart: core?.shellStartedAt, helper: core?.helperSessionId, tab: tab.id))
    }

    static func push(_ e: Entry) { list = Array((list + [e]).suffix(20)) }
    static func pop() -> Entry? { list.popLast() }
    /// Its close was taken back.
    static func forget(_ tab: UUID) { list.removeAll { $0.tab == tab } }

    /// Opens the last one again: Claude with its conversation, a shell in its folder. Claude may still be on its way
    /// out from a moment ago, and two of them must never write one conversation: this waits for that, off the main
    /// thread, and gives up after eight seconds.
    static func reopen(in wc: MainWindowController) {
        guard !reopening else { return }
        // Closed a moment ago and still running: it simply comes back.
        if let id = list.last?.tab, wc.takeBack(id) { return }
        guard let e = pop() else { return }
        if let id = e.saved.sessionId, let open = wc.sessions.snapshot.live.first(where: { $0.claudeSessionId == id && $0.status != .exited }) {
            wc.present()
            wc.select(open.id)   // continued somewhere else in the window since
            return
        }
        let account = e.saved.kind == "claude" ? wc.sessions.accounts.first { $0.id == e.saved.accountId } ?? e.account : nil
        guard e.saved.kind != "claude" || account.map({ FileManager.default.fileExists(atPath: $0.dir.path) }) == true else {
            toast("The account “\(e.title)” ran on isn’t here any more", wc)
            return
        }
        reopening = true
        DispatchQueue.global(qos: .userInitiated).async {
            let gone = e.saved.kind != "claude" || isGone(e, within: 8)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    reopening = false
                    guard gone else { push(e); toast("“\(e.title)” is still ending. Try again in a moment.", wc); return }
                    wc.present()
                    Permissions.ensureAccess(to: e.saved.cwd) {
                        let id = wc.openTab(TabRestore.launch(e.saved, account: account), account: account, restoring: e.saved)
                        wc.select(id)
                    }
                }
            }
        }
    }

    nonisolated private static func isGone(_ e: Entry, within seconds: Double) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while true {
            var there = !PtyHost.members(ofSession: e.shell, startedAt: e.shellStart).isEmpty
            // Never shown, so its shell isn't known here: its helper is asked.
            if !there, e.shell <= 1, let h = e.helper {
                switch Ptyd.look(up: h, patience: 2) {
                case .value(let info): there = info?.alive == true
                case .nobody: there = false
                case .silent: there = true
                }
            }
            if !there { return true }
            if Date() > end { return false }
            usleep(50_000)
        }
    }

    /// The project's newest conversation that isn't running anywhere, on the account and in the folder it was in.
    static func continueLast(in project: String, _ wc: MainWindowController) {
        // The new look knows more of them: those of its worktrees and of the folder's old places, without the hidden ones.
        // It is the one ⌘L on the project's page goes on with.
        if Look.akari {
            BringIn.look { [weak wc] in
                guard let wc else { return }
                let snap = wc.sessions.snapshot, here = Set(snap.live.filter { $0.status != .exited }.compactMap(\.claudeSessionId) + snap.outside.filter { !$0.ended }.map(\.sessionId))
                guard let s = BringIn.earlier(in: project).past.first(where: { !here.contains($0.sessionId) }) else { toast("No earlier session in \(SessionStore.projectName(project))", wc); return }
                BringIn.goOn(s, from: nil, wc)
            }
            return
        }
        wc.sessions.pastSessions(forProject: project) { [weak wc] past in
            guard let wc else { return }
            guard let s = past.first(where: { !$0.isLive }) else { toast("No earlier session in \(SessionStore.projectName(project))", wc); return }
            wc.startSession(account: s.account, folder: s.cwd, resume: s.sessionId)
        }
    }

    private static func toast(_ text: String, _ wc: MainWindowController) {
        if let w = wc.window { MToast.show(text, symbol: "info.circle", in: w) }
    }
}
