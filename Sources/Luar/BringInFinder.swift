import AppKit
import PtydProto

// The projects for "Bring in your sessions", made of what was read (EarlierIndex), what was decided (EarlierBook), what
// runs now (SessionStore) and what stands in the sidebar; and doing it: they stand in the sidebar from then on, and their
// sessions under Earlier. Nothing is copied, moved or changed, nothing is started.

@MainActor enum BringIn {
    static let sheet = "bring"
    /// After Undo the sheet opens with the ticks there were.
    static var kept: [String: Set<String>] = [:]

    private static var store: Store? { MainWindowController.store }
    private static var wc: MainWindowController? { MainWindowController.existing }
    private static var book: EarlierBook { .shared }
    private static var index: EarlierIndex { .shared }

    // MARK: What there is

    /// The accounts, and the folders somebody showed us, which are read the same way.
    static var accounts: [Account] {
        let own = AccountPrefs.ordered(store?.accounts ?? AccountDiscovery.discover()), ids = Set(own.map(\.id))
        return own + book.kept.folders.filter { !ids.contains($0) }.enumerated().map { i, p in
            Account(index: own.count + i + 1, name: (p as NSString).lastPathComponent, dir: URL(fileURLWithPath: p), isPrimary: false)
        }
    }
    static func account(_ id: String) -> Account? { accounts.first { $0.id == id } }

    /// Every project with a place in the sidebar.
    static var standing: Set<String> { Set(PinnedProjects.paths + book.paths + StayBook.shared.paths + (wc?.sessions.snapshot.live.map(\.projectKey) ?? [])) }

    static var isReady: Bool { index.isReady && looked }
    private static var looked = false

    /// Everything that is new is read, and the folders nobody guards are looked at. `then`: at once when nothing is new.
    static func look(then: (@MainActor () -> Void)? = nil) {
        syncPlaces()
        index.look(accounts) {
            let cwds = Set(index.sessions.map(\.cwd) + StayBook.shared.paths)
            DispatchQueue.global(qos: .userInitiated).async {
                EarlierFolders.look(cwds)
                DispatchQueue.main.async { MainActor.assumeIsolated { looked = true; still.key = ""; then?() } }
            }
        }
    }
    private static var full: Bool?
    private static func syncPlaces() {
        // a place where a session of ours works has been looked into already
        var places = Set(book.kept.allowed + (wc?.sessions.snapshot.live.compactMap { FolderPlace.of($0.cwd) } ?? []))
        if full == nil { full = Bundle.main.bundleIdentifier != nil && AppCopy.current != .test && FullDiskAccess.granted }
        if full == true { places.formUnion(["Desktop", "Documents", "Downloads", "iCloud Drive"]) }
        EarlierFolders.mayLook(into: places)
    }

    /// Once, when the window is quiet: then the sheet opens finished.
    static func begin(_ wc: MainWindowController) {
        guard Look.paper, !begun else { return }
        begun = true
        if book.kept.looked == nil { book.change { $0.looked = Date() } }
        // a session that runs in here is no news from elsewhere
        let nc = NotificationCenter.default
        token = nc.addObserver(forName: DataSpine.didChange, object: nil, queue: .main) { _ in MainActor.assumeIsolated { noteOwn() } }
        noteOwn()
        soon()
    }
    private static var begun = false, token: NSObjectProtocol?
    private static func soon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated {
            guard InputActivity.quiet(0.5) else { soon(); return }
            look { NotificationCenter.default.post(name: EarlierBook.didChange, object: book) }
        } }
    }
    private static func noteOwn() { if let live = wc?.sessions.snapshot.live { book.ran(live.compactMap(\.claudeSessionId)) } }

    /// Every project Claude has been in, the last used first.
    static func found() -> [BringProject] {
        let run = runs(), list = projects(index.sessions, home: NSHomeDirectory()) { run[$0] }
        ProjectFaces.shared.ensure(list.map(\.path))
        return list.map { p in var p = p; p.drawing = ProjectFaces.shared.drawing(for: p.path); return p }
    }
    /// The ones that aren't in the window yet.
    static func missing() -> [BringProject] {
        let here = standing
        return found().filter { p in !([p.path] + p.more).contains { here.contains(book.home(of: $0, standing: here)) } }
    }
    static func here() -> [BringProject] {
        let here = standing
        return found().filter { p in ([p.path] + p.more).contains { here.contains(book.home(of: $0, standing: here)) } }
    }
    /// The same for whoever asks all the time (Home, the sidebar): worked out again only when something it is about moved.
    private static var still: (key: String, list: [BringProject]) = ("", [])
    private static func missingNow() -> [BringProject] {
        let key = "\(index.turn)|\(book.turn)|\(standing.sorted().joined(separator: "|"))"
        if still.key != key { still = (key, missing()) }
        return still.list
    }
    /// Whether the empty sidebar has something to offer.
    static var any: Bool { isReady && !index.sessions.isEmpty && missingNow().contains { !book.kept.decided.contains($0.id) } }

    /// Folders Claude has been in for the first time since the sheet was last open. Only for the one line on Home.
    static func news() -> (projects: [BringProject], since: Date)? {
        guard isReady, let since = book.kept.looked else { return nil }
        let new = missingNow().filter { p in !p.temporary && !p.gone && !p.quiet && !book.kept.decided.contains(p.id) && p.sessions.allSatisfy { book.ranHere($0.id) == false && (index.session($0.id)?.started ?? $0.last) > since } }
        return new.isEmpty ? nil : (new, since)
    }

    /// What is open in another app now, or was closed there while we looked.
    static func runs() -> [String: BringSession.Run] {
        var out: [String: BringSession.Run] = [:]
        for o in wc?.sessions.snapshot.outside ?? [] {
            out[o.sessionId] = run(o)
        }
        return out
    }
    private static func run(_ o: OutsideSession) -> BringSession.Run {
        .init(app: o.isBackground ? "the background" : o.app ?? "another app", works: o.status == .working, since: o.startedAt, shut: o.ended, pid: o.hostAppPid)
    }
    /// Asked right before going on with one: whether a process has it open at this moment. What the window knows can be a
    /// few seconds old, and it doesn't follow the folders somebody showed us. Off the main thread.
    nonisolated static func holder(of id: String, in dir: String) -> BringSession.Run? {
        let folder = dir + "/sessions", table = ProcTable.snapshot()
        for n in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where n.hasSuffix(".json") {
            guard let pid = pid_t(n.dropLast(5)), let p = table[pid], let f = SessionFile.read(folder + "/" + n), f.sessionId == id else { continue }
            // another process with that number since
            if let ps = f.procStart, abs(ps.timeIntervalSince(p.startedAt)) > 2 { continue }
            if ProcTable.isOurs(pid, app: getpid(), in: table) { continue }
            return .init(app: f.jobId != nil ? "the background" : ProcTable.appGuess(pid: pid, entrypoint: f.entrypoint, table: table) ?? "another app", works: f.mappedStatus == .working,
                         since: f.startedAt, pid: ProcTable.hostApp(pid: pid, table: table))
        }
        return nil
    }

    /// Pure but for what is known about folders: sessions put together into projects.
    static func projects(_ sessions: [EarlierSession], home: String, run: (String) -> BringSession.Run?) -> [BringProject] {
        struct Group { var folders: [String: Int] = [:], cwds: [String] = [], sessions: [BringSession] = [] }
        var groups: [String: Group] = [:], order: [String] = []
        for s in sessions {
            let key = EarlierFolders.key(s.cwd), g = EarlierFolders.root(of: s.cwd) ?? key
            if groups[g] == nil { groups[g] = Group(); order.append(g) }
            groups[g]!.folders[key, default: 0] += 1
            if !groups[g]!.cwds.contains(s.cwd) { groups[g]!.cwds.append(s.cwd) }
            groups[g]!.sessions.append(BringSession(id: s.id, name: s.name, account: s.account, last: s.last, place: s.place, run: run(s.id)))
        }
        return order.map { g in
            let x = groups[g]!
            // the folder used most gives the name; of two used alike, the shorter path is the one above
            let path = x.folders.max { a, b in a.value != b.value ? a.value < b.value : a.key.count != b.key.count ? a.key.count > b.key.count : a.key > b.key }!.key
            var p = BringProject(path: path, name: path == home ? "Home folder" : SessionStore.projectName(path))
            p.more = Array(Set(x.cwds + x.folders.keys).subtracting([path])).sorted()
            p.sessions = x.sessions.sorted { $0.last > $1.last }
            p.guarded = FolderPlace.of(path, home: home)
            p.allowed = p.guarded != nil && EarlierFolders.mayLook(path)
            p.gone = x.cwds.contains(path) ? EarlierFolders.isGone(path) : x.cwds.allSatisfy(EarlierFolders.isGone)
            p.temporary = isTemporary(path, home)
            p.quiet = path == home || path == "/"
            return p
        }.sorted { ($0.last ?? .distantPast) > ($1.last ?? .distantPast) }
    }
    static func isTemporary(_ p: String, _ home: String) -> Bool {
        if p.hasPrefix(home + "/") { return p.hasPrefix(home + "/Downloads/") || p == home + "/Downloads" || p.hasPrefix(home + "/.") }
        return LauncherRecents.isScratch(p) || p.hasPrefix("/private/var/") || p.hasPrefix("/var/")
    }

    // MARK: Doing it

    /// They stand in the sidebar, their sessions under Earlier; what was left out of a project is hidden there and can be
    /// brought back. Gives back what undoes it: a project in which something was started meanwhile stays.
    static func bring(_ taken: [BringProject], of pick: BringPick) -> () -> Void {
        let was = book.kept, now = Date(), paths = taken.map { $0.found ?? $0.path }
        let out = pick.all.filter { pick.tick($0.id) == .off }.map(\.id)
        let left = taken.flatMap { t in (pick.project(t.id)?.sessions ?? []).filter { !pick.has(t.id, $0.id) }.map(\.id) }
        let come = Set(taken.flatMap { $0.sessions.map(\.id) })
        for p in taken {
            if let new = p.found { ProjectFaces.shared.moved(p.path, to: new) }
            ProjectFaces.shared.choose(p.drawing, for: p.found ?? p.path)
        }
        DataSpine.shared?.order.happened(taken.compactMap { p in (p.last ?? (p.mine ? now : nil)).map { (p.found ?? p.path, ProjectOrder.Event.finished, $0) } })
        book.change { k in
            for (p, path) in zip(taken, paths) {
                let also = p.more + (p.found == nil ? [] : [p.path])
                if let i = k.projects.firstIndex(where: { $0.path == path }) { k.projects[i].also = Array(Set(k.projects[i].also + also)).sorted() } else { k.projects.append(.init(path: path, also: also)) }
                k.seen[path] = now
            }
            k.hidden = left + k.hidden.filter { !come.contains($0) && !left.contains($0) }
            k.decided = Array(Set(k.decided).union(out).subtracting(taken.map(\.id))).sorted()
            k.looked = now
        }
        kept = [:]
        return {
            let busy = Set(wc?.sessions.snapshot.live.map(\.projectKey) ?? [])
            book.change { k in
                let had = Set(was.projects.map(\.path))
                k.projects = k.projects.compactMap { p in
                    guard paths.contains(p.path) else { return p }
                    if let old = was.projects.first(where: { $0.path == p.path }) { return old }
                    return busy.contains(p.path) && !had.contains(p.path) ? p : nil
                }
                k.hidden = was.hidden; k.decided = was.decided
                for p in paths where !busy.contains(p) { k.seen[p] = was.seen[p] }
            }
            for p in taken { if let new = p.found { ProjectFaces.shared.moved(new, to: p.path) } }
            kept = pick.on
        }
    }

    /// The sheet was open: the line on Home has done its work, and what isn't chosen now isn't ticked again.
    static func seen(_ pick: BringPick) {
        book.change { k in
            k.looked = Date()
            k.decided = Array(Set(k.decided).union(pick.all.filter { pick.tick($0.id) == .off }.map(\.id))).sorted()
        }
    }

    // MARK: Folders and other apps

    /// A test copy looks and does nothing: no question of macOS's, no other app brought to the front.
    static var onlyLooks: Bool { AppCopy.current == .test }

    /// macOS asks now, if it hasn't yet; it answers for the whole place.
    static func ask(about p: BringProject, then: @escaping @MainActor (Bool) -> Void) {
        let list = ProcessInfo.processInfo.environment["LUAR_TEST_BLOCKED"], place = p.guarded
        func answer(_ ok: Bool) {
            if let place { ok ? book.allow(place) : book.refuse(place) }
            syncPlaces()
            if ok { let cwds = [p.path] + p.more; EarlierFolders.forget(cwds); DispatchQueue.global(qos: .utility).async { EarlierFolders.look(Set(cwds)) } }
            then(ok)
        }
        if onlyLooks, list == nil { DispatchQueue.main.async { MainActor.assumeIsolated { answer(true) } }; return }
        // Reading it is what makes macOS ask; the answer comes back when the person has given it.
        DispatchQueue.global(qos: .userInitiated).async {
            let v = FolderProbe.read(p.path, blockedList: list)
            DispatchQueue.main.async { MainActor.assumeIsolated { answer(v != .blocked) } }
        }
    }
    static func openFolderSettings() {
        guard !onlyLooks, let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") else { return }
        NSWorkspace.shared.open(u)
    }
    /// Its own app comes to the front, and nothing more happens. Where there is none to show, it says where it runs.
    static func goTo(_ s: BringSession, in window: NSWindow?) {
        guard let run = s.run, !run.shut else { return }
        guard let pid = run.pid, onlyLooks || NSRunningApplication(processIdentifier: pid) != nil else {
            Toasts.show(Toast("Still open in \(run.app)", "Close it there, and you can go on with it here.", lead: .icon("external")), in: window)
            return
        }
        if !onlyLooks { NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows]) }
        Toasts.show(Toast("\(run.app.prefix(1).uppercased() + run.app.dropFirst()) comes to the front", s.name, lead: .icon("external")), in: window)
    }

    static func locate(_ name: String, _ path: String, from window: NSWindow?, then: @escaping @MainActor (String?) -> Void) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false
        p.prompt = "Choose"
        p.message = "Where is “\(name)” now?"
        p.directoryURL = PinnedProjects.nearestExisting(path)
        ask(p, window) { then($0?.path) }
    }
    /// Another config folder of Claude's: one with "projects" in it. `then`: whether there was anything.
    static func another(from window: NSWindow?, then: @escaping @MainActor (Bool) -> Void) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.showsHiddenFiles = true
        p.prompt = "Look here"
        p.message = "Show \(AppName.shown) the folder Claude Code keeps its sessions in."
        p.directoryURL = Paths.home
        ask(p, window) { url in
            guard let url else { then(false); return }
            add(folder: url.lastPathComponent == "projects" ? url.deletingLastPathComponent().path : url.path, in: window, then: then)
        }
    }
    static func add(folder: String, in window: NSWindow?, then: @escaping @MainActor (Bool) -> Void) {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder + "/projects", isDirectory: &dir), dir.boolValue else {
            Toasts.failed("No sessions there", "Claude Code keeps them in a folder with “projects” in it.", in: window)
            then(false)
            return
        }
        if !accounts.contains(where: { $0.dir.path == folder }) { book.change { $0.folders.append(folder) } }
        look { then(true) }
    }
    private static func ask(_ p: NSOpenPanel, _ window: NSWindow?, _ then: @escaping @MainActor (URL?) -> Void) {
        let end: (NSApplication.ModalResponse) -> Void = { r in MainActor.assumeIsolated { then(r == .OK ? p.url : nil) } }
        if let window { p.beginSheetModal(for: window, completionHandler: end) } else { p.begin(completionHandler: end) }
    }
}
