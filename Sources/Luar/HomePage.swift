import AppKit

// Home (package 8; app.js `paintHome`, app.css `.mw-home`): the greeting, one sentence on what needs you, the prompt box,
// three things to suggest, three sessions to go on with, one sentence about today, and the painted hills. By day the sun
// is half set behind the first hill; at night there are embers along the horizon and a moon at the end of the greeting.

@MainActor
enum Pages {
    private static var live: LiveWorld?
    static func world(_ wc: MainWindowController) -> LiveWorld {
        if let live { return live }
        let w = LiveWorld(wc)
        live = w
        return w
    }
    /// Once, at launch, in the new look: from then on Home and a project have a page.
    static func install() {
        guard Look.akari, StagePages.make == nil else { return }
        StagePages.make = { place in
            guard let wc = MainWindowController.existing else { return nil }
            return kept(place, world(wc))
        }
    }
    /// The pages stay once they were made: coming back to one is showing it, not building it (and painting its hills) again.
    private static var home: HomePage?, project: ProjectPage?
    private static func kept(_ place: StagePlace, _ world: LiveWorld) -> StagePage {
        switch place {
        case .home:
            // the first run's Home is one of its own
            guard OnbHome.current == nil else { return HomePage(place, world: world) }
            if let home { home.show(place); return home }
            let p = HomePage(place, world: world)
            home = p
            return p
        case .project:
            if let project { project.show(place); return project }
            let p = ProjectPage(place, world: world)
            project = p
            return p
        }
    }
    /// While the window is quiet: what the first ⌘N and the first project would otherwise wait for.
    static func prepare(_ wc: MainWindowController, project p: String?) {
        guard Look.akari, StagePages.make != nil, OnbHome.current == nil else { return }
        let size = wc.akari?.frame.work.bounds.size ?? .zero
        guard size.width > 0 else { return }
        if home == nil { let h = HomePage(.home(project: nil), world: world(wc)); h.view.frame = NSRect(origin: .zero, size: size); h.view.layoutSubtreeIfNeeded(); home = h; return }
        if project == nil, let p { let h = ProjectPage(.project(p), world: world(wc)); h.view.frame = NSRect(origin: .zero, size: size); h.view.layoutSubtreeIfNeeded(); project = h }
    }
    /// Nobody sees the window: they are made again when they are needed.
    static func forget() { home = nil; project = nil }

    static func make(_ place: StagePlace, _ world: PageWorld) -> StagePage {
        switch place {
        case .home: return HomePage(place, world: world)
        case .project: return ProjectPage(place, world: world)
        }
    }
}

@MainActor final class HomePage: StagePage {
    private let world: PageWorld
    private let root = Root()
    var view: NSView { root }
    private(set) var place: StagePlace
    var title: String { "Home" }

    private let hills = HillsView(), column = PageColumn(fades: false)
    private let moon = MoonView()
    private let hello = HomeGreeting()
    private let saying = PageSentence(font: DT.lead(), line: 22)
    let box: StartBox
    private var ideas: [PageRow] = [], recent: [PageSession] = [], rows: [PageRow] = []
    private let label = MSectionHeader("Pick up where you left off")
    private let day = PageSentence(font: DT.font(.footnote), line: 16), news = PageSentence(font: DT.font(.footnote), line: 16)
    private var shownIdeas: [PageIdea] = []
    private var facts = HomeFacts()

    /// The hills lie behind everything that scrolls and stay where they are.
    private final class Root: NSView, MGrounded, GlidesOnSheet {
        var ground: Ground? { .paper }
        override var isFlipped: Bool { true }
        /// The column stays in the middle of the sheet as it is on screen; the hills are as wide as it.
        func glide(from old: NSRect, to new: NSRect, over time: TimeInterval, key: String) {
            for v in parts {
                if let h = v as? HillsView { h.glide(from: old, to: new, over: time, key: key) }
                else if let l = v.layer { MMotion.shift(l, "position.x", by: old.midX - new.midX, over: time, key: key) }
            }
        }
        var parts: [NSView] = [] { didSet { parts.forEach { $0.wantsLayer = true; addSubview($0) } } }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); parts.forEach { $0.frame = bounds } }
    }

    init(_ place: StagePlace, world: PageWorld) {
        self.place = place
        self.world = world
        box = StartBox(world: world, choosesProject: true)
        hills.corner = DT.Radius.sheet
        // the first time a row of lanterns hangs over it (OnboardingHome.swift)
        let hung = first.map { [$0.string] } ?? []
        root.parts = [hills] + hung + [column]
        first?.page = self
        label.tone = DT.ink2
        for v in [moon, hello, saying, box, label, day, news] as [NSView] { column.sheet.addSubview(v) }
        hello.onAnswer = { [weak self] n in self?.world.call(n) }
        hello.onHeight = { [weak self] in self?.column.glide {} }
        hello.onKept = { [weak self] in _ = self?.box.focus() }
        root.setAccessibilityElement(true); root.setAccessibilityRole(.group); root.setAccessibilityLabel("Home")
        column.place = { [weak self] z in self?.lay(z) ?? 0 }
        saying.onLink = { [weak self] id, _ in
            if id == "fix", let self { self.first?.fix(project: self.box.project != nil); return }
            // the list with "Needs you" at its top; already there, the first one that waits
            if let i = Commands.hooks.inbox, !i.isOn() { i.flip() } else { Commands.run(.nextWaiting) }
        }
        day.tips = ["activity": Commands.tip(.activity)]
        day.onLink = { [weak self] id, from in if id == "back" { self?.first?.back() } else if id == "tour" { Commands.run(.firstSteps) } else { self?.world.sheet(id, from: from) } }
        news.isHidden = true
        news.onLink = { [weak self] _, from in self?.world.sheet(BringIn.sheet, from: from) }
        box.onHeight = { [weak self] in self?.column.again() }
        box.onProject = { [weak self] p in self?.place = .home(project: p); self?.suggest() }
        var project: String?
        if case .home(let p) = place { project = p }
        box.show(project ?? first?.run.picked.first?.path ?? world.usual)
        if let first {
            if box.box.words.isEmpty { box.box.words = first.text }
            box.box.text.onCancel = { [weak self] in guard let f = self?.first else { return false }; f.back(); return true }
            box.onStart = { [weak self] in self?.first.map { f in let up = f.lift(); return { id in f.end(sent: true); up?(id) } } }
        }
        refresh(first: true)
    }

    #if DEBUG
    var parts: (hello: HomeGreeting, hills: NSView) { (hello, hills) }
    #endif

    // MARK: StagePage

    private(set) var isVisible = false
    func setVisible(_ on: Bool) {
        guard on != isVisible else { return }
        isVisible = on
        world.onChange = on ? { [weak self] in self?.refresh() } : nil
        if on { world.watch(nil); refresh() }
    }
    func show(_ place: StagePlace) {
        self.place = place
        if case .home(let p?) = place { box.show(p) }
        refresh()
    }
    func focusFirst() -> Bool { box.focus() }
    func answer() { box.answer() }
    /// Nothing of Home stands in its top row.
    func cornerTaken(_ taken: Bool) {}

    // MARK: The first time

    private var first: OnbHome? { OnbHome.current }
    func firstIsOver() { shownIdeas = []; box.held = nil; box.onStart = nil; box.box.text.onCancel = nil; refresh(first: true) }
    /// Its words as they stand, without the prompt box: the picture that is lent to the crossing.
    func shot() -> NSImage? {
        root.layoutSubtreeIfNeeded()
        box.isHidden = true
        defer { box.isHidden = false }
        return OnboardingView.picture(of: column)
    }

    // MARK: What it says

    static func greeting(_ hour: Int) -> String { hour < 5 ? "Still up?" : hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening" }

    /// Another name while Settings lies over the page: the greeting changes once that has gone, where it can be seen.
    private func greet(_ f: HomeFacts, asks: Bool) {
        if f.name != hello.name, let s = MSheet.current, let w = root.window, s.window === w {
            guard behind !== s else { return }
            behind = s
            let then = s.onDismiss
            s.onDismiss = { [weak self] in
                then?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { if let self { self.behind = nil; self.greet(self.facts, asks: self.first == nil && self.facts.asksName) } } }
            }
            return
        }
        hello.show(Self.greeting(f.hour), name: f.name, asks: asks)
    }
    private weak var behind: MSheet?

    static func saying(_ f: HomeFacts) -> [PageSentence.Piece] {
        let b = f.working > 0 ? "\(Say.lower(f.working)) \(f.working == 1 ? "is" : "are") working" : "nothing is running"
        let a: [PageSentence.Piece] = f.wants > 0 ? [.link("\(Say.number(f.wants)) session\(f.wants == 1 ? " needs" : "s need") you", "waiting")] : [.text("Nothing needs you")]
        return a + [.text(", and \(b).")]
    }

    private var waits = false
    private func refresh(first: Bool = false) {
        var f = world.home()
        let begins = self.first
        // About to click one: the three stay where they are until the pointer has left.
        waits = false
        if !first, begins == nil, rows.contains(where: { $0.isPointedAt || $0.holdsHover }), f.recent.map(\.id) != recent.map(\.id) {
            waits = true
            f.recent = recent.map { old in f.recent.first { $0.id == old.id } ?? old }
        }
        box.held = begins?.missing(project: box.project != nil)?.words
        box.refresh()
        suggest()
        if let begins {
            facts = f
            greet(f, asks: false)
            saying.pieces = begins.saying(project: box.project != nil)
            day.pieces = begins.foot
            day.isHidden = begins.foot.isEmpty
            news.isHidden = true
            rows.forEach { $0.removeFromSuperview() }
            rows = []; recent = []
            label.isHidden = true
            column.again()
            return
        }
        guard first || f != facts else { return }
        facts = f
        greet(f, asks: f.asksName)
        saying.pieces = Self.saying(f)
        var d: [PageSentence.Piece] = []
        if let t = f.today { d = [.link(t, "activity"), .text(". ")] }
        if let u = f.usage { d.append(.link(u, "usage")) }
        day.pieces = d
        day.isHidden = d.isEmpty
        news.pieces = f.news.map { [.text($0.words + " "), .link($0.one ? "Bring it in" : "Bring them in", "bring")] } ?? []
        news.isHidden = f.news == nil
        if f.recent.map(\.id) != recent.map(\.id) {
            rows.forEach { $0.removeFromSuperview() }
            rows = f.recent.map { s in
                let r = PageRow(s.title, lead: LanternView(s.state, size: DT.Size.lantern)) { [weak self] in self?.world.open(s.id) }
                r.menu = nil
                r.onLeft = { [weak self] in if let self, self.waits, !self.rows.contains(where: \.isPointedAt) { self.refresh() } }
                column.sheet.addSubview(r)
                return r
            }
        }
        recent = f.recent
        for (r, s) in zip(rows, f.recent) { Self.fill(r, s, end: Self.end(s)) }
        label.isHidden = rows.isEmpty
        column.again()
    }

    static func fill(_ r: PageRow, _ s: PageSession, end: String) {
        if r.title != s.title { r.title = s.title }
        if r.detail != end { r.detail = end }
        let w: NSFont.Weight = s.unseen ? .semibold : .regular
        if r.titleWeight != w { r.titleWeight = w }
        if case .view(let v) = r.leading, let l = v as? LanternView { l.set(s.state) }
        r.accessibilityText = "\(s.title), \(s.state.words)"
    }
    private static func end(_ s: PageSession) -> String {
        // a long name says enough with its first word
        let p = s.project.count > 24 ? s.project.split(separator: " ").first.map(String.init) ?? s.project : s.project
        return (p.count > 24 ? LauncherFormat.clipMiddle(p, 24) : p) + (s.working ? "" : ", " + s.age)
    }

    private func suggest() {
        let next = first?.ideas ?? box.project.map(world.ideas) ?? []
        guard next != shownIdeas else { return }
        shownIdeas = next
        ideas.forEach { $0.removeFromSuperview() }
        ideas = next.map { Self.idea($0) { [weak self] t in
            guard let self else { return }
            // the first message is only a suggestion too: another one takes its place
            if let f = self.first, self.box.box.words == f.text || f.ideas.contains(where: { $0.text == self.box.box.words }) { self.box.box.words = "" }
            self.box.add(t)
        } }
        ideas.forEach(column.sheet.addSubview)
        column.again()
    }
    static func idea(_ i: PageIdea, _ use: @escaping (String) -> Void) -> PageRow {
        let r = PageRow(i.text, lead: ArtIcon(i.icon, size: 16, tint: DT.ink2), after: [ArtIcon("return", size: 16, tint: DT.ink2)]) { use(i.text) }
        r.isQuiet = true
        r.accessoriesOnHover = true
        r.setAccessibilityHelp("Puts it in the prompt box")
        return r
    }

    // MARK: Layout

    private func lay(_ z: NSSize) -> CGFloat {
        let w = PageMeasure.width(z.width), x = ((z.width - w) / 2).rounded(), low = z.height < 744, gap = low ? DT.Space.s16 : DT.Space.s24
        var b: [PageBlock] = [.init(view: hello, inset: PageMeasure.words), .init(view: saying, gap: 2, inset: PageMeasure.words), .init(view: box, gap: DT.Space.s24)]
        for (i, r) in ideas.enumerated() { b.append(.init(view: r, gap: i == 0 ? DT.Space.s8 : 0, inset: PageMeasure.rows)) }
        if !rows.isEmpty {
            b.append(.init(view: label, gap: gap, inset: PageMeasure.rows))
            for (i, r) in rows.enumerated() { b.append(.init(view: r, gap: i == 0 ? DT.Space.s4 : 0, inset: PageMeasure.rows)) }
        }
        if !day.isHidden { b.append(.init(view: day, gap: gap, inset: PageMeasure.words)) }
        if !news.isHidden { b.append(.init(view: news, gap: day.isHidden ? gap : DT.Space.s4, inset: PageMeasure.words)) }
        let h = PageStack(b, x: x, width: w, from: 0), top = max(first == nil ? DT.Space.s24 : 96, ((z.height - h) / 2).rounded(.down))   // the first run's lanterns hang down to 85
        for i in b { i.view.setFrameOrigin(NSPoint(x: i.view.frame.minX, y: i.view.frame.minY + top)) }
        moon.frame = NSRect(x: x + w - PageMeasure.words - 37, y: top, width: 40, height: 40)   // the disc has 3 of air around it and ends where the rows end
        return h + top + DT.Space.s24
    }
}
