import AppKit

// The first run as a view: it is the window (onboarding.js, "walking" and "arriving"). It lies over the app, which is
// already there underneath: at the end the scene draws in to the app's own sheet, the sidebar comes in beside it, and the
// step's paper becomes the prompt box with the first message in it.
//
// Return goes on from anywhere but another button, Tab walks the page, the arrows its list, Space ticks. Escape takes back
// the last thing: a running installer or login, the name of a new folder, then a step. ⌘[ is Back too.

@MainActor final class OnboardingView: NSView, MStacked, MCoveringView, MGrounded {
    var level: OverlayLevel { .sheet }
    var isCovering: Bool { !isLeaving }
    var ground: Ground? { .paper }
    /// The one that is open. While it is, the window has no other sheets.
    private(set) static weak var current: OnboardingView?

    let world: OnbWorld
    private(set) var run: OnbRun
    /// The app underneath, and its Home. nil: there is none to arrive at (a picture of a step).
    var frameBelow: AkariFrame?
    var goHome: ((OnbHome) -> HomePage?)?
    /// "Close" of the short form: back to where the person was.
    var onClose: (() -> Void)?
    /// The page for people from the old look offers the tour instead of a step.
    var onTour: (() -> Void)?
    /// After every step, to be kept until it is finished.
    var onStep: ((OnbRun) -> Void)?

    private lazy var clock = OnbClock(self)
    private lazy var scene = OnbScene(clock) { [unowned self] in self.run }
    private(set) var column: OnbColumn?
    private var leavingColumn: OnbColumn?
    private var terminal: OnbTerminal?
    private var isLeaving = false, isCrossing = false
    private var pending: [DispatchWorkItem] = []
    private let online = BackOnline()
    private var watch: NSKeyValueObservation?, keys: Any?, front: NSObjectProtocol?
    private var said = ""
    /// A question of macOS's is up: nothing else is pressed meanwhile.
    private(set) var isAsking = false

    init(_ run: OnbRun, world: OnbWorld) {
        self.run = run; self.world = world
        super.init(frame: .zero)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        addSubview(scene)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Welcome to \(AppName.shown)")
        setAccessibilityModal(true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: Opening

    /// Over everything in the window. `fromHome`: the crossing backwards, to the step the run is at.
    func open(in w: NSWindow, fromHome: Bool = false) {
        guard let root = w.contentView else { return }
        Self.current = self
        frame = root.bounds
        root.stack(self)
        OverlayHover.track(self)
        words(0, fresh: false)
        layoutSubtreeIfNeeded()
        hold(w)
        if fromHome { cross(up: false) { [weak self] in self?.wake() } } else { if MMotion.canAnimate(self) { MMotion.appear(self, duration: DT.Motion.slow) }; wake() }
    }
    private func hold(_ w: NSWindow) {
        // the keyboard stays in here: what opens behind it by itself doesn't get it
        watch = w.observe(\.firstResponder) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, !self.isLeaving, let w = self.window, w.attachedSheet == nil, let v = w.firstResponder as? NSView, !OverlayHover.covers(self) else { return }
                let real = (v as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil } ?? v
                if real !== self, !real.isDescendant(of: self) { self.column?.focusStart(nil) }
                self.column?.syncEdge()
            } }
        }
        // the small terminal takes every key; Tab and Escape belong to the page
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.takes(e) == true ? nil : e }
        }
        front = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.cameBack() } }
    }
    func takes(_ e: NSEvent) -> Bool {
        // Return held down counts once, in a field too
        if e.window === window, e.isARepeat, [36, 76].contains(e.keyCode), column?.hasField == true { return true }
        // and Tab goes round the page from it
        if e.window === window, e.keyCode == 48, column?.hasField == true, let t = window?.firstResponder as? NSTextView, t.isFieldEditor, !t.hasMarkedText() { keyDown(with: e); return true }
        guard e.window === window, window?.attachedSheet == nil, terminal?.hasKeyboard == true, [48, 53].contains(e.keyCode) else { return false }
        keyDown(with: e)
        return true
    }
    func close() {
        guard !isLeaving else { return }
        isLeaving = true
        hush()
        online.stop()
        clock.stopAll()
        if run.claude == .running { world.stopInstalling() }
        if run.account == .waiting { world.stopLogin() }
        watch = nil
        if let keys { NSEvent.removeMonitor(keys); self.keys = nil }
        if let front { NotificationCenter.default.removeObserver(front); self.front = nil }
        if Self.current === self { Self.current = nil }
        removeFromSuperview()
    }

    // MARK: Layout

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        if isCrossing { return }
        scene.frame = bounds
        if column?.superview != nil { lay(column) }
        if leavingColumn?.superview != nil { lay(leavingColumn) }
    }
    private func lay(_ c: OnbColumn?) {
        guard let c, bounds.width > 1 else { return }
        let p = OnbPlan(bounds.size), h = c.lay(width: p.words, most: p.H - p.foot - p.top, low: p.isLow)
        // by its foot, on whole points
        c.frame = NSRect(x: p.left.rounded(), y: (p.H - p.foot - h).rounded(), width: p.words, height: h)
    }

    // MARK: The words

    /// `dir`: -1 or 1 from another step, 0 for the same one standing differently.
    private func words(_ dir: Int, fresh: Bool) {
        let say = run.say, step = run.here
        if dir == 0, !fresh, let c = column, c.step == step, c.update(say) { lay(c); return }
        if case .terminal = say.paper {} else { terminal = nil }
        let old = column, keep = dir == 0 ? old?.focused : nil, top = old?.listTop ?? 0
        let new = OnbColumn(step, say, hasBack: run.at > 0, terminal: terminal) { [weak self] a in self?.pressed(a) }
        column = new
        addSubview(new)
        terminal?.onGrow = { [weak self] in if let self { self.lay(self.column) } }
        lay(new)
        if dir == 0, step == .projects, top > 0 { new.layoutSubtreeIfNeeded(); new.listTop = top }
        let calm = Calm.on, moves = MMotion.canAnimate(self)
        if let old {
            leavingColumn?.removeFromSuperview(); leavingColumn = nil
            if dir != 0, moves, let l = old.layer {
                leavingColumn = old
                if !calm { MMotion.run(l, "position.x", from: 0, to: Double(-40 * dir), duration: DT.Motion.slide, additive: true, hold: true, key: "onb.out") }
                MMotion.run(l, "opacity", from: 1, to: 0, duration: calm ? OnbScene.fast : DT.Motion.slide, hold: true, key: "onb.fade") { [weak self, weak old] in old?.removeFromSuperview(); if self?.leavingColumn === old { self?.leavingColumn = nil } }
            } else { old.removeFromSuperview() }
        }
        if dir != 0, moves {
            new.alphaValue = 1
            if let l = new.layer {
                let on = calm ? OnbScene.fast : DT.Motion.make
                if !calm { arrive(l, "position.x", from: 40 * CGFloat(dir), additive: true, on) }
                arrive(l, "opacity", from: 0, additive: false, on)
            }
        } else if dir == 0, old != nil, old?.say.title != say.title { new.freshen() }
        new.focusStart(keep)
        speak("\(say.title). \(say.lead)")
    }
    private func arrive(_ l: CALayer, _ path: String, from: CGFloat, additive: Bool, _ lasts: Double) {
        let a = CABasicAnimation(keyPath: path)
        a.fromValue = from; a.toValue = additive ? 0 : 1; a.isAdditive = additive
        a.duration = lasts * OnbClock.slow; a.beginTime = CACurrentMediaTime() + (Calm.on ? 0 : 0.09 * OnbClock.slow); a.fillMode = .backwards
        a.timingFunction = DT.Motion.standard
        l.add(a, forKey: "onb.arrive." + path)
    }
    /// Each step is read out once: its title and its lead.
    private func speak(_ s: String) {
        guard s != said else { return }
        said = s
        NSAccessibility.post(element: NSApp.mainWindow ?? self, notification: .announcementRequested, userInfo: [.announcement: s, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    var spoken: String { said }

    /// The step stands differently now: same place, new words.
    func again(_ change: (inout OnbRun) -> Void = { _ in }) {
        change(&run)
        if run.here == .name {} else if run.isTrue(run.here), run.here != .careful, run.here != .projects { run.lit.insert(run.here) } else if run.here != .projects, run.here != .welcome { run.lit.remove(run.here) }
        words(0, fresh: false)
        scene.stand()
    }

    // MARK: Walking

    private func later(_ s: Double, _ f: @escaping () -> Void) {
        let w = DispatchWorkItem { MainActor.assumeIsolated { f() } }
        pending.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }
    private func hush() { pending.forEach { $0.cancel() }; pending = [] }

    func walk(to i: Int) {
        guard run.steps.indices.contains(i), i != run.at, !isCrossing else { return }
        hush(); online.stop()
        let was = run.at, dir = i > was ? 1 : -1
        if dir > 0 { run.leave(run.here) }
        if !run.isTrue(run.here) || run.here == .careful && dir < 0 && !run.lit.contains(.careful) { run.lit.remove(run.here) }
        run.from = was
        run.at = i
        run.hasRun = false
        run.met = false
        if run.here == .first { arrive(); return }
        words(dir, fresh: true)
        scene.walked(from: was)
        onStep?(run)
        wake()
    }
    private func next() { walk(to: run.at + 1) }

    /// What a step does by itself once you stand there.
    private func wake() {
        guard run.here == .welcome, !run.lit.contains(.welcome) else { return }
        later(Calm.on ? 0 : 0.9 * OnbClock.slow) { [weak self] in
            guard let self, self.run.here == .welcome else { return }
            self.run.lit.insert(.welcome)
            self.scene.stand()
            // the lantern has lit and the person reads: now the first field of all may cost what it costs
            self.later(0.7 * OnbClock.slow) { Self.warm() }
        }
    }
    /// The first field a program writes in has a good deal to fetch from macOS. Done in a window nobody sees, so that the
    /// keyboard, and whoever listens to the page, stay where they are.
    private static var isWarm = false
    private static func warm() {
        guard !isWarm else { return }
        isWarm = true
        #if DEBUG
        if ProcessInfo.processInfo.environment["MOCHI_COLD"] == "1" { return }
        let began = CACurrentMediaTime()
        defer { warmed = CACurrentMediaTime() - began }
        #endif
        let w = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 320, height: 60), styleMask: [.borderless], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        let f = NameField("", size: 24, placeholder: "Your name")
        f.frame = NSRect(x: 0, y: 0, width: 300, height: 44)
        w.contentView?.addSubview(f)
        f.focus()
        w.makeFirstResponder(nil)
    }

    // MARK: Pressed

    func pressed(_ a: OnbAsk) {
        guard !isLeaving, !isCrossing, !isAsking else { return }
        switch a {
        case .go: goOn()
        case .skip: skip()
        case .back: if run.inside != nil { look(into: nil) } else if run.at > 0 { walk(to: run.at - 1) }
        case .pick(let id):
            switch run.here {
            case .careful: again { $0.asks = id == "ask" }
            case .account: if run.facts.logins.contains(where: { $0.id == id }) { again { $0.facts.usual = id; $0.facts.picked = true } } else { again { $0.console = id == "api" } }
            default: break
            }
        case .tick(let id):
            again { r in
                r.pick.flip(id)
                if case .refused(let p) = r.projects, r.pick.tick(p) == .off { r.projects = .list }
            }
        case .tickAll: again { r in r.pick.all(!r.pick.isAll); if case .refused(let p) = r.projects, r.pick.tick(p) == .off { r.projects = .list } }
        case .more: again { $0.moreOpen.toggle() }; if run.moreOpen { column?.revealMore() }
        case .inside(let id): look(into: id)
        case .session(let s): if let id = run.inside { again { $0.pick.flip(id, session: s) } }
        case .goTo(let s): if let x = run.pick.all.lazy.flatMap(\.sessions).first(where: { $0.id == s }) { BringIn.goTo(x, in: window) }
        case .tells(let on): again { $0.tells = on; if on { $0.refusedNotices = false } }
        case .folder: chooseFolder()
        case .empty: again { $0.projects = .naming; $0.newProblem = nil }
        case .you(let s): run.name = s; if run.met { again { $0.met = false; $0.lit.remove(.name) } } else { _ = column?.update(run.say); scene.stand() }
        case .name(let s): run.newName = s; if run.newProblem != nil { again { $0.newProblem = nil } } else { _ = column?.update(run.say); scene.stand() }
        case .another: logIn(another: true)
        case .link(let id):
            switch id {
            case "locate": locate()
            case "help": world.openHelp()
            case "settings": world.openNoticeSettings()
            default: break
            }
        }
        onStep?(run)
    }

    /// Into a project and out again: the paper keeps its place, the words fade over.
    private func look(into id: String?) {
        let was = run.inside, top = column?.listTop ?? 0
        if id != nil { listTop = top }
        again { $0.inside = id }
        column?.freshen()
        guard id == nil, let was else { return }
        column?.layoutSubtreeIfNeeded()
        column?.listTop = listTop
        column?.focusStart(.tick(was))
    }
    private var listTop: CGFloat = 0

    private func goOn() {
        if run.inside != nil { look(into: nil); return }
        switch run.here {
        case .welcome: if run.returning, let tour = onTour { close(); tour() } else { next() }
        case .name: meet()
        case .claude: if run.claude == .done { next() } else if run.claude != .running { install() }
        case .account:
            if run.account == .done { next() } else if run.facts.claude == nil { run.show(.claude); if let i = run.steps.firstIndex(of: .claude) { scene.place(); walk(to: i) } } else { logIn(another: false) }
        case .projects:
            if run.projects == .naming { makeFolder(); return }
            if case .refused = run.projects { world.openFolderSettings(); return }
            if run.pick.all.isEmpty { chooseFolder() } else if let p = run.asking { ask(about: p) } else { next() }
        case .careful: if run.tells, !run.facts.noticesAllowed { askNotices() } else { next() }
        case .first: break
        }
    }
    private func skip() {
        if let id = run.inside { again { $0.pick.set(id, true) }; return }
        switch run.here {
        case .welcome:
            if run.again || run.returning { let end = onClose; close(); end?(); return }
            run.skipAll()
            arrive()
        case .name: run.name = ""; world.call(nil); next()
        case .claude: if run.claude == .running { world.stopInstalling(); terminal = nil; again { $0.claude = .ready; $0.reading = nil; $0.hasRun = false } } else { next() }
        case .account: if run.account == .waiting { world.stopLogin(); terminal = nil; again { $0.account = $0.facts.logins.isEmpty ? .none : .done } } else { next() }
        case .projects:
            if run.projects == .naming { again { $0.projects = .list }; return }
            if case .refused = run.projects { for p in run.picked where p.wantsAsking || p.isBarred { run.pick.set(p.id, false) }; run.projects = .list }
            next()
        default: next()
        }
    }

    // MARK: Their name

    /// The lantern lights, the sign swings and they are greeted; then it goes on by itself, or at once with another Return.
    /// Without a name it just goes on.
    private func meet() {
        world.call(run.called)
        guard run.called != nil, !run.met else { next(); return }
        run.name = run.called ?? ""
        again { $0.met = true; $0.lit.insert(.name) }
        scene.swing()
        speak(run.say.title + ".")
        // whoever listens needs longer than whoever reads
        later((NSWorkspace.shared.isVoiceOverEnabled ? 3.2 : 1.5) * OnbClock.slow) { [weak self] in
            guard let self, self.run.here == .name, self.run.met, !self.isAsking else { return }
            self.next()
        }
    }

    // MARK: Claude Code

    private func install() {
        online.stop()
        let t = OnbTerminal(ClaudeCode.installer)
        terminal = t
        column?.removeFromSuperview(); let old = column; column = nil   // a new terminal needs a new page
        run.claude = .running; run.reading = nil; run.hasRun = true
        run.lit.remove(.claude)
        words(0, fresh: true)
        if old != nil { column?.freshen() }
        scene.stand()
        world.install(in: t, reading: { [weak self] r in
            guard let self, self.run.claude == .running else { return }
            self.run.reading = r
            _ = self.column?.update(self.run.say)
            if let c = self.column { self.lay(c) }
            self.scene.stand()
        }, then: { [weak self] end, claude in
            guard let self, self.run.claude == .running else { return }
            self.again { $0.claude = end; if let claude { $0.facts.claude = claude }; $0.reading = nil }
            if end == .offline { self.online.wait { [weak self] in if let self, self.run.here == .claude, self.run.claude == .offline { self.install() } } }
        })
    }
    private func locate() {
        isAsking = true
        world.locate(from: window) { [weak self] c in
            guard let self else { return }
            self.isAsking = false
            if let c { self.again { $0.facts.claude = c; $0.claude = .done; $0.hasRun = false } }
        }
    }

    // MARK: Logging in

    private func logIn(another: Bool) {
        world.stopLogin()
        let t = OnbTerminal(type(of: world).loginCommand(console: run.console))
        terminal = t
        column?.removeFromSuperview(); column = nil
        run.account = .waiting; run.hasRun = true
        words(0, fresh: true)
        column?.freshen()
        scene.stand()
        world.logIn(console: run.console, another: another || !run.facts.logins.isEmpty, in: t) { [weak self] l in
            guard let self, self.run.account == .waiting else { return }
            self.terminal = nil
            self.again { r in
                if let l, !l.isEmpty {
                    r.facts.logins = l
                    if !l.contains(where: { $0.id == r.facts.usual }) { r.facts.usual = l.first?.id }
                    r.account = .done
                } else { r.account = r.facts.logins.isEmpty ? .stopped : .done }
            }
            if l != nil { NSApp.activate(ignoringOtherApps: true) }   // back from the browser: this goes on by itself
            self.onStep?(self.run)
        }
    }

    // MARK: Folders and notices

    private func take(_ p: OnbProject) {
        again { r in
            r.projects = .list
            r.pick.add(p)
        }
    }
    private func chooseFolder() {
        isAsking = true
        world.chooseFolder(from: window) { [weak self] p in
            guard let self else { return }
            self.isAsking = false
            if let p { self.take(p) } else { self.column?.focusStart(nil) }
        }
    }
    private func makeFolder() {
        let name = run.newName.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard !name.isEmpty else { again { $0.newProblem = "Give it a name first." }; return }
        switch world.makeFolder(name, drawing: run.newDrawing) {
        case .success(let p): take(p)
        case .failure(let e): again { $0.newProblem = e.words }
        }
    }
    private func ask(about p: OnbProject) {
        isAsking = true
        world.askAbout(p) { [weak self] ok in
            guard let self else { return }
            self.isAsking = false
            guard self.run.here == .projects else { return }
            if ok { self.allow(p); if self.run.asking == nil { self.next() } else { self.goOn() } } else { self.again { r in r.projects = .refused(p.path); for q in r.pick.all where q.guarded == p.guarded { r.pick.change(q.id) { $0.refused = true } } } }
        }
    }
    /// macOS answers for a whole place, not for one folder in it.
    private func allow(_ p: OnbProject) { for q in run.pick.all where q.guarded == p.guarded { run.pick.change(q.id) { $0.allowed = true; $0.refused = false } } }
    private func askNotices() {
        isAsking = true
        world.askNotices { [weak self] ok in
            guard let self else { return }
            self.isAsking = false
            guard self.run.here == .careful else { return }
            if ok { self.run.facts.noticesAllowed = true; self.next() } else { self.again { $0.refusedNotices = true; $0.tells = false } }
        }
    }
    /// Back from System Settings, perhaps: look again.
    private func cameBack() {
        if case .refused(let path) = run.projects, run.here == .projects, let p = run.pick.project(path) {
            world.askAbout(p) { [weak self] ok in
                guard let self, ok, case .refused(path) = self.run.projects else { return }
                self.allow(p)
                self.again { $0.projects = .list }
            }
        }
        if run.here == .careful, run.refusedNotices {
            world.noticesAllowed { [weak self] ok in if ok { self?.again { $0.facts.noticesAllowed = true; $0.refusedNotices = false; $0.tells = true } } }
        }
    }

    // MARK: Keys

    override func keyDown(with e: NSEvent) {
        guard !isCrossing, !isLeaving else { return }
        let plain = e.modifierFlags.intersection([.command, .control, .option]).isEmpty
        switch e.keyCode {
        case 36, 76 where plain:
            guard plain, !e.isARepeat, column?.go.isEnabled == true else { return }
            pressed(.go)
        case 53: escape()
        case 48: tab(back: e.modifierFlags.contains(.shift))
        case 125 where plain, 126 where plain: if column?.arrow(e.keyCode == 125 ? 1 : -1) != true { NSSound.beep() }
        case 124 where plain: if let row = column?.here, let id = row.project?.id, row.way != nil { KeyboardNav.begin(); pressed(.inside(id)) }
        case 123 where plain: if run.inside != nil { pressed(.back) }
        case 49: break
        default: super.keyDown(with: e)
        }
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard !isLeaving, window?.attachedSheet == nil, e.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else { return super.performKeyEquivalent(with: e) }
        if e.charactersIgnoringModifiers == "[" || e.keyCode == 123 && column?.hasField != true { if run.at > 0 { pressed(.back) }; return true }
        return super.performKeyEquivalent(with: e)
    }
    /// The last thing is taken back.
    func escape() {
        if run.claude == .running && run.here == .claude || run.account == .waiting && run.here == .account || run.projects == .naming && run.here == .projects { pressed(.skip) }
        else if run.inside != nil { pressed(.back) }
        else if run.at > 0 { pressed(.back) } else if run.again || run.returning { pressed(.skip) }
    }
    private func tab(back: Bool) {
        guard let window, let stops = column?.stops, !stops.isEmpty else { return }
        KeyboardNav.begin()
        let r = window.firstResponder as? NSView, real = (r as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil } ?? r
        let i = stops.firstIndex { s in real === s || (s is OnbTerminal && real?.isDescendant(of: s) == true) }
        let n = i.map { ($0 + (back ? stops.count - 1 : 1)) % stops.count } ?? 0
        let v = stops[n]
        if let t = v as? OnbTerminal { t.focus() } else if let f = v.superview as? MTextField { f.focus() } else { window.makeFirstResponder(v) }
    }

    // MARK: The pointer

    override var mouseDownCanMoveWindow: Bool { false }
    /// The top of it moves the window, like the app's own top row.
    override func mouseDown(with e: NSEvent) {
        // a click on a lantern is a click on its tick
        if run.here == .projects, run.inside == nil, run.projects != .naming, let id = scene.project(at: convert(e.locationInWindow, from: nil)) { pressed(.tick(id)); return }
        guard let w = window, convert(e.locationInWindow, from: nil).y < AkariTopRow.height else { return }
        if e.clickCount == 2 { w.performZoom(nil) } else { w.performDrag(with: e) }
    }
    override func scrollWheel(with event: NSEvent) {}

    // MARK: Arriving

    /// The scene draws in to the app's own sheet, the sidebar comes in beside it, and the first message is already there.
    private func arrive() {
        hush()
        world.settle(run)
        onStep?(run)
        let home = OnbHome(run, world: world)
        guard let page = goHome?(home) else { close(); return }
        window?.layoutIfNeeded()
        page.view.layoutSubtreeIfNeeded()
        cross(up: true) { [weak self] in
            guard let self else { return }
            home.hangs = true
            self.close()
            _ = page.focusFirst()
        }
    }

    /// One number, 0 on the street and 1 at Home, moves all of it; back runs it the other way.
    private func cross(up: Bool, _ end: @escaping () -> Void) {
        guard MMotion.canAnimate(self), !Calm.on, let c = crossing(up: up) else {
            guard MMotion.canAnimate(self), let l = layer else { finish(up, end); return }
            MMotion.run(l, "opacity", from: up ? 1 : 0, to: up ? 0 : 1, duration: OnbScene.fast, hold: true, key: "onb.fade") { [weak self] in self?.layer?.removeAnimation(forKey: "onb.fade"); self?.finish(up, end) }
            return
        }
        clock.run("cross", 0.64, { t in let e = OnbClock.ease(t); c.at(up ? e : 1 - e) }, end: { [weak self] in
            c.done()
            guard let self else { return }
            self.isCrossing = false
            if !up { self.scene.endCrossing(); self.needsLayout = true }
            self.finish(up, end)
        })
    }
    /// Everything that moves in it, ready to be put at any point of the way.
    private func crossing(up: Bool) -> (at: (CGFloat) -> Void, done: () -> Void)? {
        guard let below = frameBelow, let home = OnbHome.current?.page, home.view === below.page else { return nil }
        isCrossing = true
        let S = convert(below.work.bounds, from: below.work), box = home.box.box, column = column, scene = scene
        let paper = column?.sheet, b1 = convert(box.bounds, from: box)
        let b0 = paper.map { convert($0.bounds, from: $0) } ?? NSRect(x: b1.minX + 60, y: b1.minY + 40, width: b1.width - 120, height: b1.height)
        // Home's words, lent to the scene until the real ones are uncovered; the step's paper becomes the prompt box
        let words = home.shot(), inside = Self.picture(of: box, without: box.back)
        let ghost = Lent(words, S.size), sheet = MPaper(lift: .sheet, fill: .pop), held = Lent(inside, b1.size)
        // while the paper is narrower than the box will be, what is in it ends at its edge
        let within = Clip(frame: sheet.bounds)
        within.autoresizingMask = [.width, .height]
        within.addSubview(held)
        sheet.addSubview(within)
        for v in [ghost, sheet] as [NSView] { v.setAccessibilityElement(false); addSubview(v) }
        paper?.isHidden = true
        scene.beginCrossing(to: .init(sheet: S, corner: DT.Radius.sheet), from: up ? run.from : run.at)
        let side = below.sidebar
        side.wantsLayer = true
        func part(_ k: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CGFloat { min(1, max(0, (k - x) / (y - x))) }
        return ({ k in
            scene.cross(k)
            column?.alphaValue = 1 - part(k, 0, 0.25)
            sheet.frame = NSRect(x: b0.minX + (b1.minX - b0.minX) * k, y: b0.minY + (b1.minY - b0.minY) * k, width: b0.width + (b1.width - b0.width) * k, height: b0.height + (b1.height - b0.height) * k)
            sheet.alphaValue = paper == nil ? part(k, 0.1, 0.5) : 1
            held.alphaValue = part(k, 0.4, 0.9)
            ghost.alphaValue = part(k, 0.45, 1)
            ghost.setFrameOrigin(NSPoint(x: S.minX, y: S.minY + 14 * (1 - k)))
            side.alphaValue = part(k, 0.1, 0.8)
            side.layer?.setAffineTransform(CGAffineTransform(translationX: -48 * (1 - k), y: 0))
        }, {
            side.alphaValue = 1
            side.layer?.setAffineTransform(.identity)
            ghost.removeFromSuperview(); sheet.removeFromSuperview()
            paper?.isHidden = false
            column?.alphaValue = 1
        })
    }
    private final class Clip: NSView {
        override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.cornerRadius = DT.Radius.sheet; layer?.masksToBounds = true }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
    }
    /// A picture of something, at its own size.
    private final class Lent: NSView {
        private let image: NSImage?
        init(_ i: NSImage?, _ z: NSSize) { image = i; super.init(frame: NSRect(origin: .zero, size: z)); wantsLayer = true; layerContentsRedrawPolicy = .onSetNeedsDisplay }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { image?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private func finish(_ up: Bool, _ end: () -> Void) { isCrossing = false; if !up { column?.focusStart(nil) }; end() }

    /// A view as it looks now, without one of its parts.
    static func picture(of v: NSView, without hidden: NSView? = nil) -> NSImage? {
        guard v.bounds.width > 1, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
        let was = hidden?.isHidden
        hidden?.isHidden = true
        v.cacheDisplay(in: v.bounds, to: rep)
        if let was { hidden?.isHidden = was }
        let i = NSImage(size: v.bounds.size)
        i.addRepresentation(rep)
        return i
    }

    #if DEBUG
    static var warmed = 0.0
    var sceneForChecks: OnbScene { scene }
    var clockForChecks: OnbClock { clock }
    /// Pictures: what stands on the small terminal, and one moment of the crossing.
    var terminalForPicture: OnbTerminal? { get { terminal } set { terminal = newValue } }
    func crossingForPicture(_ k: CGFloat, _ go: (OnbHome) -> HomePage?) {
        let home = OnbHome(run, world: world)
        run.from = run.at
        _ = go(home)
        crossing(up: true)?.at(k)
    }
    #endif
}
