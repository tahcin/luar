import AppKit

// "Bring in your sessions" as pictures, in every state the prototype has, and what a picture can't show as checks. Off
// screen and made up; the reading is checked on a folder of transcripts written for it.
//
//   MOCHI_LOOK=akari Luar --component-png bring <file.png|folder> --debug-control [--show many,one,…] [--size 1280x800] [--light] [--scale 2]
//       states: BringSample.states, and empty, home, page, earlier, earlier-find, earlier-hidden, earlier-rename, earlier-end
//   MOCHI_LOOK=akari Luar --component-png bring check --debug-control
//   MOCHI_LOOK=akari Luar --component-png bring measure --debug-control      reads this Mac's own, says how many and what it took
//   MOCHI_LOOK=akari MOCHI_SUPPORT_DIR=<scratch> Luar --component-png bring live --debug-control      (BringInLive.swift)
#if DEBUG
@MainActor enum BringPreview {
    static func wait(_ s: Double, _ done: () -> Bool = { false }) { OnboardingPreview.wait(s, done) }
    static func value(_ f: String, _ args: [String]) -> String? { args.firstIndex(of: f).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }

    static func run(to path: String, _ args: [String]) -> Never {
        guard Look.akari, MainWindowController.isTestInstance else { print("needs MOCHI_LOOK=akari and --debug-control"); exit(2) }
        let app = NSApplication.shared, dark = !args.contains("--light")
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        DT.registerFonts()
        OnbColumn.crest = { BringSample.faces[$0]?.crest }
        if path == "check" { BringChecks.run(args) }
        if path == "measure" { measure(args) }
        if path == "live" { BringLive.run(args) }
        MMotion.enabled = false
        MOverlayPaint.forceDraw = true
        let z = AkariSidePreview.size(NSSize(width: 1280, height: 800)), names = (value("--show", args) ?? "many").split(separator: ",").map(String.init), many = names.count > 1
        for n in names {
            let file = many ? "\(path)/bring-\(n)-\(dark ? "dark" : "light")-\(Int(z.width))x\(Int(z.height)).png" : path
            if !picture(n, z, dark, file, value("--scale", args)) { print("FAILED \(file)"); exit(1) }
        }
        exit(0)
    }

    /// The window with somebody's day in it: nothing yet, or the prototype's own.
    static func stage(_ state: String, _ z: NSSize, _ dark: Bool) -> (set: OnbStageSet, world: SampleWorld) {
        let set = OnbStageSet(z, dark: dark), some = ["rest", "later", "here", "home", "page"].contains(state) || state.hasPrefix("earlier")
        var d = SideSample.make(busy: false, now: BringSample.now)
        if !some { d.projects = []; d.sessions = []; d.selected = nil; d.wantsYou = 0; d.hasOld = state != "nothing"; d.accounts = d.accounts.map { var a = $0; a.used = 0; a.standing = .fine; return a } }
        d.selected = nil
        let world = SampleWorld(busy: false, state: state == "home" ? "news" : state == "page" ? "fresh6" : state.hasPrefix("earlier") ? "all" : some ? "" : "none")
        if !some { world.day.sessions = []; world.day.projects = [] }
        let on = state == "page" || state.hasPrefix("earlier")
        d.box = on ? .project : .home
        if on { d.page = "/demo/harbor" }
        set.bar.show(d)
        set.window.orderBack(nil)
        let page: StagePage = on ? ProjectPage(.project("/demo/harbor"), world: world) : HomePage(.home(project: nil), world: world)
        kept = page
        set.frame.setPage(page.view)
        page.setVisible(true)
        set.frame.layoutSubtreeIfNeeded()
        (page as? ProjectPage)?.column.again()
        return (set, world)
    }
    private(set) static var kept: StagePage?

    static func open(_ f: BringFacts, _ state: String, in w: NSWindow) -> (BringInView, MSheet) {
        let v = BringInView(f, at: state == "running" ? "/demo/Code/nightbus" : state == "gone" ? "/demo/Work/contact-sheet" : state == "refused" ? "/demo/Documents/recipes" : state == "part" ? "/demo/Code/fieldnotes" : nil)
        let sheet = MSheet.present(SheetBox(content: v) { [weak v] in v?.height($0) ?? $0 }, in: w, width: v.kind.width, name: "Bring in your sessions")
        sheet.onEscape = { [weak v] in v?.escape() ?? false }
        if state == "part", let id = v.at, let p = v.pick.project(id) { for s in p.sessions[2...4] { v.sessions.onFlip?(s.id) } }
        if state == "minor" { v.toggleMinor() }
        v.setVisible(true)
        return (v, sheet)
    }

    private static func picture(_ state: String, _ z: NSSize, _ dark: Bool, _ file: String, _ scale: String?) -> Bool {
        let (set, _) = stage(state, z, dark)
        var sheet: MSheet?
        if BringSample.states.contains(state) { sheet = open(BringSample.facts(state), state, in: set.window).1 }
        if let page = kept as? ProjectPage, state.hasPrefix("earlier") {
            page.past.open(state == "earlier-find" ? "map november" : nil)
            if state == "earlier-rename" { page.past.renameForPicture(1) }
            if state == "earlier-hidden" || state == "earlier-end" { if state == "earlier-hidden" { page.past.showHiddenForPicture() }; wait(0.1); page.column.scroll(to: 1e5) }
        }
        if state == "page", let page = kept as? ProjectPage { wait(0.1); page.column.scroll(to: 1e5) }
        wait(0.3)
        set.frame.layoutSubtreeIfNeeded()
        let ok = OnboardingPreview.shoot(set.window, z, file, scale)
        sheet?.dismiss()
        kept?.setVisible(false)
        kept = nil
        set.window.orderOut(nil)
        return ok
    }

    /// Only numbers: no name, no path, nothing written but our own cache in the test copy's folder.
    private static func measure(_ args: [String]) -> Never {
        let accounts = AccountDiscovery.discover(fresh: true), file = Paths.support.appendingPathComponent("earlier-measure.json")
        try? FileManager.default.removeItem(at: file)
        func mb() -> Double { Double(SessionResources.ownFootprint()) / 1_048_576 }
        let was = mb()
        var first = 0.0
        let index = EarlierIndex(file: file), t0 = CACurrentMediaTime()
        let o = NotificationCenter.default.addObserver(forName: EarlierIndex.didChange, object: index, queue: .main) { _ in if first == 0 { first = CACurrentMediaTime() - t0 } }
        var done = false
        index.look(accounts) { done = true }
        wait(60) { done }
        print(String(format: "cold: %d files, %.1f MB looked at, %.0f ms, first shown after %.0f ms, memory %.1f to %.1f MB", index.cost.files, Double(index.cost.read) / 1e6, index.cost.seconds * 1000, first * 1000, was, mb()))
        NotificationCenter.default.removeObserver(o)
        let list = index.sessions
        print("sessions \(list.count), without a word \(index.empties), unreadable accounts \(index.unreadable.count), titled \(list.filter { $0.title != nil }.count), named by their first words \(list.filter { $0.title == nil && $0.words != nil }.count), began with a picture \(list.filter { $0.title == nil && $0.words == nil }.count)")
        print("places \(Dictionary(grouping: list, by: \.place).map { "\($0.key.rawValue) \($0.value.count)" }.sorted())")
        let t1 = CACurrentMediaTime()
        // folders macOS guards are not looked at: only their paths count
        EarlierFolders.look(Set(list.map(\.cwd)))
        let t2 = CACurrentMediaTime(), projects = BringIn.projects(list, home: NSHomeDirectory()) { _ in nil }, pick = BringPick(projects)
        print(String(format: "folders %.1f ms, projects %.1f ms", (t2 - t1) * 1000, (CACurrentMediaTime() - t2) * 1000))
        print("projects \(projects.count): ticked \(pick.chosen.count), tried once or temporary \(pick.minor.count), gone \(projects.filter(\.gone).count), guarded \(projects.filter { $0.guarded != nil }.count), sessions each \(projects.map(\.sessions.count))")
        let again = EarlierIndex(file: file)
        done = false
        again.look(accounts) { done = true }
        wait(60) { done }
        print(String(format: "warm, from our own file: %.0f ms, %.1f MB looked at, file %d KB, same %@", again.cost.seconds * 1000, Double(again.cost.read) / 1e6, ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0) / 1024, again.sessions.count == list.count ? "yes" : "no"))
        try? FileManager.default.removeItem(at: file)
        // What it costs on the main thread, in a made-up home only: no window of ours opens on somebody's own
        if ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil {
            func ms(_ body: () -> Void) -> Double { let t = CACurrentMediaTime(); body(); return (CACurrentMediaTime() - t) * 1000 }
            done = false; BringIn.look { done = true }; wait(60) { done }
            let most = projects.max { $0.sessions.count < $1.sessions.count }!, all = BringIn.recents()
            let found = ms { _ = BringIn.found() }, page = ms { _ = BringIn.earlier(in: most.path) }, recents = ms { _ = BringIn.recents() }
            let facts = EarlierFacts(past: BringIn.earlier(in: most.path).past), search = ms { _ = facts.found("berth november", Date()) }
            let section = EarlierSection()
            section.frame = NSRect(x: 0, y: 0, width: 640, height: 800)
            let show = ms { section.show(facts, now: Date()); section.open(); section.layoutSubtreeIfNeeded() }
            let v = BringInView(BringFacts(projects: projects, now: Date())), sheet = ms { v.setFrameSize(NSSize(width: 920, height: 664)); v.layoutSubtreeIfNeeded() }
            print(String(format: "on the main thread: every project %.1f ms, a page with %d sessions %.1f ms (its list %.1f, a search %.1f), all %d for ⌘K %.1f ms, the sheet %.1f ms", found, most.sessions.count, page, show, search, all.count, recents, sheet))
        }
        exit(0)
    }
}
#endif
