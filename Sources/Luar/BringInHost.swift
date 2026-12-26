import AppKit

// "Bring in your sessions" in the window: the sheet, its ending, the notice with Undo, taking a project out again, and
// going on with an earlier session wherever it is chosen (a project's page, ⌘K, Home).

extension MainWindowController {
    func presentBringIn(from: NSView?) {
        let start = CACurrentMediaTime(), sheet = BringInSheet()
        let page = sheet.page, box = SheetBox(content: page) { [weak page] most in page?.height(most) ?? most }
        page.onNew = { Commands.run(.newSession) }
        page.onBring = { [weak self] taken, pick, lamps in self?.bringIn(taken, pick, lamps) }
        presentInSheet(id: BringIn.sheet, content: box, width: sheet.sheetWidth, title: nil, name: sheet.title, keep: sheet, start: start, from: from) { [weak sheet] in sheet?.setVisible(false) }
        openSheet?.sheet?.onEscape = { [weak page] in page?.escape() ?? false }
        sheet.setVisible(true)
        sheetReadyAt = CACurrentMediaTime()
    }

    /// One movement: the paper goes, the lanterns leave their string, and each becomes its project's drawing in the sidebar.
    /// You stay where you were; nothing is started.
    private func bringIn(_ taken: [BringProject], _ pick: BringPick, _ lamps: [BringFlight.Lamp]) {
        guard let window, let side = desk?.sidebar else { return }
        // the projects are what they come to, also when the inbox was open
        let inbox = Commands.hooks.inbox, was = inbox?.isOn() == true
        if was { inbox?.flip() }
        let undo = BringIn.bring(taken, of: pick), page = (openSheet?.keep as? BringInSheet)?.page
        desk?.refresh(mine: true)
        side.layoutSubtreeIfNeeded()
        let moves = MMotion.canAnimate(window.contentView) && !Calm.on
        if moves { page?.string.letGo(Set(taken.map(\.id))) }
        let sheet = openSheet?.sheet
        openSheet = nil
        // never back into the button it came out of: the lanterns are on their way elsewhere
        sheet?.leaveInPlace()
        if moves { BringFlight.go(lamps, in: window, within: side.listInWindow) { side.mark(of: $0) } }
        let say = BringWords.done(taken)
        DispatchQueue.main.asyncAfter(deadline: .now() + (moves ? DT.Motion.slide * BringFlight.slow : 0)) { [weak self, weak window] in
            MainActor.assumeIsolated {
                var t = Toast(say.title, say.detail, lead: .icon("check"))
                t.seconds = 10; t.key = "bring.in"
                t.undo = {
                    undo()
                    if was, inbox?.isOn() == false { inbox?.flip() }
                    self?.desk?.refresh(mine: true)
                }
                Toasts.show(t, in: window)
            }
        }
    }
}

extension BringIn {
    /// A project leaves the sidebar. Its files and its sessions stay where they are, and it can be brought in again.
    static func remove(_ path: String, _ wc: MainWindowController) {
        let was = EarlierBook.shared.kept, pinned = PinnedProjects.isPinned(path), stood = StayBook.shared.remove(path)
        if pinned { PinnedProjects.unpin(path) }
        // by hand: not offered with a tick the next time
        EarlierBook.shared.change { k in k.projects.removeAll { $0.path == path }; if !k.decided.contains(path) { k.decided.append(path) } }
        if case .project(path)? = wc.desk?.page?.place { Commands.hooks.home?(nil) }
        wc.desk?.refresh(mine: true)
        Toasts.undo("Removed from the sidebar", "Files stay where they are.", lead: .icon("folder"), key: "bring.remove." + path, in: wc.window) {
            EarlierBook.shared.change { k in
                if let p = was.projects.first(where: { $0.path == path }), !k.projects.contains(where: { $0.path == path }) { k.projects.insert(p, at: min(was.projects.firstIndex(of: p) ?? 0, k.projects.count)) }
                if !was.decided.contains(path) { k.decided.removeAll { $0 == path } }
            }
            StayBook.shared.putBack(path, as: stood)
            if pinned { PinnedProjects.pin(path) }
            wc.desk?.refresh(mine: true)
        }
    }

    /// "Locate…": the same project in another folder, with its place, its drawing and its earlier sessions.
    static func moved(_ old: String, to path: String, _ wc: MainWindowController?) {
        let new = PinnedProjects.normalize(path)
        guard new != old else { EarlierFolders.forget([old]); look(); return }
        if PinnedProjects.isPinned(old) { wc?.sidebar.relocatePin(old, to: new) } else { DataSpine.shared?.projectMoved(old, to: new) }
        EarlierBook.shared.moved(old, to: new)
        EarlierFolders.forget([old, new])
        look()
    }

    /// Goes on with an earlier session, in here. Never one that is still open in another app: that one comes to the front.
    /// Claude can only work where the folder is, so one that is gone is asked for first, at the row it was chosen on.
    static func goOn(_ p: PastSession, from: NSView?, _ wc: MainWindowController) {
        if let open = wc.sessions.snapshot.live.first(where: { $0.claudeSessionId == p.sessionId && $0.status != .exited }) { wc.select(open.id); return }
        // closed a moment ago and still there: the same as its Undo, never a second one beside it
        if let id = wc.sessions.waiting(session: p.sessionId), wc.desk?.takeBack(id) == true { return }
        // a background one is opened by attaching to it, which takes nothing over
        if let o = wc.sessions.snapshot.outside.first(where: { $0.sessionId == p.sessionId && $0.isBackground }) { wc.attachBackground(o); return }
        func held(_ run: BringSession.Run) { goTo(BringSession(id: p.sessionId, name: p.title ?? SessionNames.picture, account: p.account.id, last: p.modified, run: run), in: wc.window) }
        if let run = runs()[p.sessionId], !run.shut { held(run); return }
        // a second click while it is being looked up starts nothing twice
        guard asking.insert(p.sessionId).inserted else { return }
        let dir = p.account.dir.path
        DispatchQueue.global(qos: .userInitiated).async { [weak from, weak wc] in
            let run = holder(of: p.sessionId, in: dir)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                asking.remove(p.sessionId)
                guard let wc else { return }
                if let run { held(run) } else if !wc.sessions.snapshot.live.contains(where: { $0.claudeSessionId == p.sessionId && $0.status != .exited }) { resume(p, from: from, wc) }
            } }
        }
    }
    private static var asking = Set<String>()
    private static func resume(_ p: PastSession, from: NSView?, _ wc: MainWindowController) {
        let here = standing, home = EarlierBook.shared.home(of: p.cwd, standing: here)
        // the project was moved: its sessions say the old folder, and Claude finds one by its id from the new one
        func start() { wc.startSession(account: p.account, folder: isThere(p.cwd) ? p.cwd : home, resume: p.sessionId) }
        guard !isThere(p.cwd), !isThere(home) else { start(); return }
        let name = SessionStore.projectName(home)
        func find() {
            locate(name, home, from: wc.window) { new in
                guard let new else { return }
                if here.contains(home) { moved(home, to: new, wc); Commands.hooks.project?(PinnedProjects.normalize(new)) }
                Toasts.show(Toast("Folder found", Fmt.shortPath(new), lead: .icon("folder")), in: wc.window)
                wc.startSession(account: p.account, folder: new, resume: p.sessionId)
            }
        }
        guard let from, from.window != nil else { find(); return }
        Ask.show(Question(title: "Where is \(name) now?", message: "\(Fmt.shortPath(home)) isn’t there any more. Show \(AppName.shown) the folder, and this session goes on.", yes: "Locate…", no: "Not now", destroys: false, mayStop: false), from: from, onYes: { _ in find() })
    }
    /// The same for whoever knows only its id and where it was (⌘K, Activity).
    static func goOn(_ id: String, _ account: Account, _ cwd: String, _ wc: MainWindowController) {
        let s = EarlierIndex.shared.session(id)
        goOn(PastSession(sessionId: id, account: account, path: s?.path ?? "", cwd: cwd, modified: s?.last ?? Date(), sizeBytes: 0, title: s?.name), from: nil, wc)
    }
    /// Unless macOS guards it: then opening it is what asks, and says so.
    static func isThere(_ p: String) -> Bool { !EarlierFolders.mayLook(p) || FileManager.default.fileExists(atPath: p) }
}
