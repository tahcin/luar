import AppKit
import PtydProto

// Sessions that need the person's say to go on: ones macOS cut off at logout (Ptyd.OtherHelper), ones whose
// helper went away, and restored ones in a folder macOS blocks. Luar says so, once and quietly, and does
// nothing to a session until the person clicks (spec 9b.5).

extension MainWindowController {
    // MARK: Asking

    /// The app's confirm card over the window. `pick` gets the button's index; 0 is also Esc and a click outside.
    func ask(_ title: String, _ message: String, _ buttons: [(String, MButton.Style)], pick: @escaping @MainActor (Int) -> Void) {
        present()
        guard let host = window?.contentView else { return }
        PageDialog.present(in: host, title: title, message: message, buttons: buttons) { [weak self] i, _ in
            self?.tabs.selected?.core.focus()
            pick(i)
        }
    }

    private var isAsking: Bool { window?.contentView?.subviews.contains { $0 is PageDialog } == true }

    // MARK: Sessions from before a logout

    private var earlierLoginTabs: [TerminalTab] { tabs.tabs.filter { $0.notice == .earlierLogin } }
    private static let mentionedKey = "earlierLoginMentioned"
    private static var mentioned = false

    /// One toast per login, the first time the window shows them. The bar in each of those tabs stays.
    func mentionEarlierLogin() {
        guard !Self.mentioned, isOpen, Ptyd.available, let window, let old = Ptyd.foreignHelpers.first else { return }
        let count = earlierLoginTabs.count
        guard count > 0 else { return }
        Self.mentioned = true
        // Which helper, seen from which login: a new logout is worth a new line.
        let key = "\(old.pid)-\(old.session ?? 0)-\(Ptyd.loginSession ?? 0)"
        if !Ptyd.isTestInstance {
            guard UserDefaults.standard.string(forKey: Self.mentionedKey) != key else { return }
            UserDefaults.standard.set(key, forKey: Self.mentionedKey)
        }
        MToast.show(count == 1 ? "A session from before you logged out can’t reach your logins or browser."
                               : "\(count) sessions from before you logged out can’t reach your logins or browser.",
                    symbol: "person.crop.circle.badge.clock", action: (title: "Restart…", handler: { [weak self] in self?.offerRestart() }),
                    in: window, duration: 12)
    }

    /// Lists what a restart would interrupt before anything is ended.
    func offerRestart() {
        let old = earlierLoginTabs
        guard !old.isEmpty else { return }
        let busy = old.compactMap { t in CloseCheck.busy(t).map { (t, $0) } }
        let idle = old.count - busy.count
        var text = "When you logged out, macOS cut \(old.count == 1 ? "it" : "them") off from your keychain, git and gh logins, and browser. Only a restart brings those back.\n\nEach session ends and starts again in its own tab. Claude resumes its conversation; a shell starts fresh in the same folder. Commands still running in the background of a session stop."
        if !busy.isEmpty {
            text += "\n\nBusy right now: " + busy.prefix(5).map { t, b in
                switch b {
                case .claudeWorking: "“\(t.shownTitle)” (Claude is working)"
                case .claudeAsking: "“\(t.shownTitle)” (Claude is waiting for your answer)"
                case .command(let c): "“\(t.shownTitle)” (\(c == CloseCheck.unnamed ? "a command" : c))"
                }
            }.joined(separator: ", ") + (busy.count > 5 ? " and \(busy.count - 5) more" : "") + ". Restarting interrupts that."
        }
        let title = old.count == 1 ? "Restart “\(old[0].shownTitle)”?" : "Restart \(old.count) sessions?"
        // The last button is Return's: never the one that interrupts work while there is another.
        let all: (String, MButton.Style) = (busy.isEmpty ? "Restart" : old.count == 1 ? "Restart Anyway" : "Restart All", busy.isEmpty ? .primary : .danger)
        var buttons: [(String, MButton.Style)] = [("Not Now", .ghost), all]
        if !busy.isEmpty, idle > 0 { buttons.append(("Restart \(idle) Idle", .primary)) }
        let ids = old.map(\.id)
        ask(title, text, buttons) { [weak self] pick in
            guard let self, pick > 0 else { return }
            // Looked at again now: a session may have started working while the card was up (or, right after
            // launch, not been known to be). One the card didn't name is never interrupted.
            let named = Set(busy.map(\.0.id))
            if pick == 1, ids.contains(where: { self.isBusy($0) && !named.contains($0) }) { self.offerRestart(); return }
            self.restartOneByOne(ids, mayInterrupt: pick == 1 ? named : [])
        }
    }

    private func isBusy(_ id: UUID) -> Bool { tabs.tab(id).map { CloseCheck.busy($0) != nil } ?? false }

    /// One at a time: ten Claudes starting at once would swamp a small Mac. That takes a while, so each session is
    /// looked at once more when its turn comes: one that got busy since the person's click is left alone, and named.
    private func restartOneByOne(_ ids: [UUID], mayInterrupt: Set<UUID>, left: [(name: String, why: String)] = []) {
        guard let id = ids.first else {
            DispatchQueue.global(qos: .utility).async { Ptyd.retireForeignHelpers() }
            if let w = window, !left.isEmpty {
                let what = left.count == 1 ? "“\(left[0].name)” \(left[0].why)" : "\(left.count) sessions were left as they are: " + left.prefix(3).map { "“\($0.name)” \($0.why)" }.joined(separator: ", ")
                MToast.show(what + ".", symbol: "exclamationmark.triangle", in: w, duration: 12)
            }
            return
        }
        let rest = Array(ids.dropFirst())
        guard let tab = tabs.tab(id), tab.notice == .earlierLogin else { restartOneByOne(rest, mayInterrupt: mayInterrupt, left: left); return }
        let name = tab.shownTitle
        if !mayInterrupt.contains(id), isBusy(id) {
            restartOneByOne(rest, mayInterrupt: mayInterrupt, left: left + [(name, "got busy and was not restarted")])
            return
        }
        tabs.restart(id, resumeEnded: false) { [weak self] result in
            let why: String? = switch result {
            case .done: nil
            case .stillRunning: "didn’t end, so nothing new was started"
            case .noAnswer: "didn’t answer and was not restarted"
            case .notNow: self?.tabs.tab(id) == nil ? nil : "was not ready and was not restarted"
            }
            self?.restartOneByOne(rest, mayInterrupt: mayInterrupt, left: left + (why.map { [(name, $0)] } ?? []))
        }
    }

    // MARK: The bar in a pane's corner

    /// The bar's action when it can't be typed into the tab's shell. False: it can (`resumeEnded` goes on).
    func restartFromNotice(_ id: UUID) -> Bool {
        guard let tab = tabs.tab(id), let notice = tab.notice else { return false }
        switch notice {
        case .earlierLogin: offerRestart()
        case .reconnecting, .folderSilent: break
        case .helperLost: recover(id)
        case .left:
            if tab.exitCode != nil { recover(id) } else if !tabs.startAgain(id) { warn("Something is running in this tab. Start Claude again once it is back at the prompt.") }
        case .ended:
            guard tab.exitCode != nil else { return false }   // its shell is still there
            recover(id)
        }
        return true
    }

    /// Resume on a tab whose stream ended. Its helper is asked first: the session may be running all the same (the
    /// connection was dropped), and then it is shown again rather than started a second time.
    private func recover(_ id: UUID) {
        guard let tab = tabs.tab(id), let session = (tab.core as? SwiftTermCore)?.helperSessionId else {
            tabs.restart(id, resumeEnded: true) { [weak self] in self?.say($0) }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Ptyd.look(up: session, patience: 6)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.tabs.tab(id) === tab else { return }
                    switch found {
                    case .value(let info?) where info.alive && info.attached: self.warn("This session is open in another \(AppName.shown).")
                    case .value(let info?) where info.alive: self.tabs.reattach(id, session: session)
                    case .value, .nobody: self.tabs.restart(id, resumeEnded: true) { [weak self] in self?.say($0) }
                    case .silent: self.say(.noAnswer)
                    }
                }
            }
        }
    }

    private func say(_ r: TabsModel.Restarted) {
        switch r {
        case .done, .notNow: break
        case .stillRunning: warn("The old session didn’t end, so nothing new was started.")
        case .noAnswer: warn("\(AppName.shown)’s session helper isn’t answering. Try again in a moment.")
        }
    }

    func warn(_ text: String) {
        if let w = window { MToast.show(text, symbol: "exclamationmark.triangle", in: w) }
    }

    // MARK: Restored tabs in a blocked folder

    /// Asked once however many tabs wait for it; selecting one of them asks again.
    func restoredFolderBlocked(_ folder: String) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOpen, !self.isAsking else { return }
                FolderAccess.explain(folder, afterReset: false) { [weak self] in self?.tabs.retryBlocked() }
            }
        }
    }
}
