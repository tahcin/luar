import AppKit

// The tour as a view: it is the window while it is open, over the app, which stays as it was. Return goes on, ← and → walk,
// a lantern goes to its stop, Tab walks the words and the piece, Escape leaves at any moment. The app's own keys work, but in
// the piece: what a stop has no answer for does nothing, and nothing of it reaches the app underneath.

@MainActor final class TourView: NSView, MStacked, MCoveringView, MGrounded {
    var level: OverlayLevel { .sheet }
    var isCovering: Bool { !isLeaving }
    var ground: Ground? { .paper }
    private(set) static weak var current: TourView?

    /// The app underneath, and its Home.
    var frameBelow: SheetFrame?
    var goHome: (() -> HomePage?)?
    /// Closed: back to where the person was.
    var onLeave: (() -> Void)?
    /// It has closed, whichever way.
    var onEnd: (() -> Void)?
    /// A link that leads out of the tour. It has closed by then.
    var onLink: ((String) -> Void)?

    private lazy var clock = OnbClock(self)
    private lazy var scene = TourScene(clock)
    private(set) var column: TourColumn?
    private var leavingColumn: TourColumn?
    private var lamps: [TourTarget] = []
    private(set) var stop: TourStop
    private var facts = TourFacts()
    private let day = TourDay()
    private var made: [String: TourPiece] = [:]
    private var isLeaving = false, isCrossing = false
    private var pending: [DispatchWorkItem] = [], soon: DispatchWorkItem?
    private var watch: NSKeyValueObservation?
    private var said = ""

    init(at s: TourStop) {
        stop = s == .first ? .away : s
        super.init(frame: .zero)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        addSubview(scene)
        lamps = TourStop.allCases.map { s in
            let t = TourTarget(s)
            t.onClick = { [weak self] in self?.walk(to: s) }
            t.onPoint = { [weak self] on in self?.scene.point(at: on ? s.rawValue : nil) }
            addSubview(t)
            return t
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("First steps")
        setAccessibilityModal(true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: The pieces

    private static func kind(_ s: TourStop) -> String { switch s { case .many, .find, .see: return "window"; default: return "\(s)" } }
    private func piece(_ s: TourStop) -> TourPiece {
        if let p = made[Self.kind(s)] { return p }
        let p: TourPiece
        switch s {
        case .lanterns: p = TourLanterns()
        case .many, .find, .see: let w = TourWindow(day); w.onGo = { [weak self] s in self?.walk(to: s) }; p = w
        case .accounts: p = TourUsage()
        case .away, .first: let a = TourAway(); a.onGo = { [weak self] s in self?.walk(to: s) }; p = a
        }
        p.onChange = { [weak self] in self?.changed() }
        made[Self.kind(s)] = p
        return p
    }
    private func changed() {
        column?.show(TourWords.say(stop, facts, calm: made["lanterns"]?.isCalm ?? false))
        lay(column)
        // search has gone, and the keyboard with it: Return goes on again
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if let self, !self.isLeaving, let w = self.window, w.firstResponder === w { self.focusStart() } } }
    }
    /// What the next stop needs, while the person reads this one: a piece at a time, each in a turn of its own, once this stop
    /// has come to rest.
    private func prepare() {
        soon?.cancel()
        guard let n = TourStop(rawValue: stop.rawValue + 1), n != .first else { return }
        var steps: [() -> Void] = []
        if made[Self.kind(n)] == nil {
            steps.append { [unowned self] in _ = self.piece(n) }
            steps.append { [unowned self] in let p = self.piece(n); p.frame.size = p.wants(self.scene.plan.room.size) }
            steps.append { [unowned self] in self.piece(n).layoutSubtreeIfNeeded() }
        }
        if n == .find { steps.append { NameField.warm() } }
        steps.append { [unowned self] in self.piece(n).prepare(for: n) }
        steps.append { [unowned self] in self.scene.ready(self.piece(n)) }
        // every stop goes on for a while by itself first
        ready(steps, after: stop == .lanterns || stop == .many ? 2 : 1.5)
    }
    private func ready(_ steps: [() -> Void], after wait: Double) {
        guard !steps.isEmpty else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated {
            guard let self, !self.isLeaving, !self.isCrossing else { return }
            steps[0]()
            self.ready(Array(steps.dropFirst()), after: 0.03)
        } }
        soon = w
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }

    // MARK: Opening and closing

    func open(in w: NSWindow, fromHome: Bool = false) {
        guard let root = w.contentView else { return }
        Self.current = self
        TourScreen.warm(TourText.question.flatMap(\.runs).map(\.text).joined(separator: " "))
        frame = root.bounds
        root.stack(self)
        OverlayHover.track(self)
        let p = piece(stop)
        p.stand(at: stop, animated: false)
        for i in 0..<stop.rawValue { scene.shine(i) }
        scene.show(p, at: stop.rawValue)
        if !fromHome { scene.opensQuickly() }
        words(0)
        needsLayout = true
        layoutSubtreeIfNeeded()
        // the keyboard stays in here: what opens behind it by itself doesn't get it
        watch = w.observe(\.firstResponder) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, !self.isLeaving, let w = self.window, w.attachedSheet == nil, let v = w.firstResponder as? NSView, !OverlayHover.covers(self) else { return }
                let real = (v as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil } ?? v
                if real !== self, !real.isDescendant(of: self) { self.focusStart() }
            } }
        }
        if fromHome { cross(up: false) { [weak self] in self?.arrived() } } else {
            if MMotion.canAnimate(self) { MMotion.appear(self, duration: DT.Motion.slow) }
            arrived()
        }
        focusStart()
    }
    /// What is set up is known now.
    func show(_ f: TourFacts) { facts = f; if stop == .lanterns { changed() } }

    func close() {
        guard !isLeaving else { return }
        isLeaving = true
        OverlayHover.track(self)
        hush()
        soon?.cancel()
        clock.stopAll()
        watch = nil
        made.values.forEach { $0.close() }
        day.stop()
        if Self.current === self { Self.current = nil }
        MTip.hide()
        if let onEnd { self.onEnd = nil; DispatchQueue.main.async { MainActor.assumeIsolated { onEnd() } } }
    }
    /// Away, and the person is where they were, at any moment of any movement.
    func leave(_ then: (() -> Void)? = nil) {
        guard !isLeaving else { return }
        let end = onLeave
        close()
        if MMotion.canAnimate(self), let l = layer {
            MMotion.run(l, "opacity", from: l.presentation()?.opacity ?? 1, to: 0, duration: DT.Motion.quick, hold: true, key: "tour.leave") { [weak self] in
                // out of sight at once; taking all of it apart is a turn of its own, when nothing moves any more
                self?.isHidden = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { self?.gone() } }
            }
        } else { gone() }
        end?()
        then?()
    }
    private func gone() { made = [:]; removeFromSuperview() }
    /// On its way out it is nobody's to press.
    override func hitTest(_ point: NSPoint) -> NSView? { isLeaving ? nil : super.hitTest(point) }

    // MARK: Layout

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        if isCrossing { return }
        scene.frame = bounds
        lay(column); lay(leavingColumn)
        for (i, t) in lamps.enumerated() { t.frame = scene.target(i) }
    }
    private func lay(_ c: TourColumn?) {
        guard let c, c.superview != nil, bounds.width > 60 else { return }
        let p = scene.plan, h = c.lay(p, most: p.H - p.foot - p.top)
        c.frame = NSRect(x: p.left.rounded(), y: (p.H - p.foot - h).rounded(), width: p.words, height: h)
    }

    // MARK: Walking

    private func later(_ s: Double, _ f: @escaping () -> Void) {
        let w = DispatchWorkItem { MainActor.assumeIsolated { f() } }
        pending.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + s * OnbClock.slow, execute: w)
    }
    private func hush() { pending.forEach { $0.cancel() }; pending = [] }

    func walk(to s: TourStop) {
        guard s != stop, !isCrossing, !isLeaving else { return }
        hush(); soon?.cancel()
        if s == .first { arrive(); return }
        let was = stop, dir = s.rawValue > was.rawValue ? 1 : -1, same = Self.kind(s) == Self.kind(was), p = piece(s)
        stop = s
        // what was walked past is lit, also when a stop was jumped over
        for i in 0...s.rawValue where !scene.lit.contains(i) && i < s.rawValue { scene.shine(i) }
        p.stand(at: s, animated: same)
        scene.walk(to: s.rawValue, with: p)
        words(dir)
        needsLayout = true
        later(Calm.on ? 0 : TourScene.walk * 0.72) { [weak self] in self?.arrived() }
    }
    private func arrived() {
        scene.shine(stop.rawValue)
        scene.piece?.arrived()
        prepare()
    }
    private func words(_ dir: Int) {
        let say = TourWords.say(stop, facts, calm: made["lanterns"]?.isCalm ?? false), old = column
        let new = TourColumn(stop, say) { [weak self] a in self?.pressed(a) }
        column = new
        addSubview(new)
        lay(new)
        for (i, t) in lamps.enumerated() { t.isSelected = i == stop.rawValue; t.isDone = scene.lit.contains(i) }
        let calm = Calm.on, moves = MMotion.canAnimate(self)
        if let old {
            leavingColumn?.removeFromSuperview(); leavingColumn = nil
            if moves, let l = old.layer {
                leavingColumn = old
                if !calm { MMotion.run(l, "position.x", from: 0, to: Double(-36 * dir), duration: DT.Motion.slide, additive: true, hold: true, key: "tour.out") }
                MMotion.run(l, "opacity", from: 1, to: 0, duration: calm ? TourScene.fast : DT.Motion.slide, hold: true, key: "tour.fade") { [weak self, weak old] in old?.removeFromSuperview(); if self?.leavingColumn === old { self?.leavingColumn = nil } }
            } else { old.removeFromSuperview() }
            if moves, let l = new.layer {
                func come(_ path: String, _ from: CGFloat, _ to: CGFloat, additive: Bool) {
                    let a = CABasicAnimation(keyPath: path)
                    a.fromValue = from; a.toValue = to; a.isAdditive = additive
                    a.duration = (calm ? TourScene.fast : DT.Motion.make) * OnbClock.slow; a.beginTime = CACurrentMediaTime() + (calm ? 0 : 0.08 * OnbClock.slow); a.fillMode = .backwards
                    a.timingFunction = DT.Motion.standard
                    l.add(a, forKey: "tour.come." + path)
                }
                if !calm { come("position.x", 36 * CGFloat(dir), 0, additive: true) }
                come("opacity", 0, 1, additive: false)
            }
        }
        focusStart()
        speak("\(stop.name), stop \(stop.rawValue + 1) of \(TourStop.pages.count). \(say.title). \(say.lead)")
    }
    /// A menu of the tour's closed: the keyboard comes back here, not to the terminal behind it.
    static func keepsKeyboard() { if let t = current, !t.isLeaving { t.focusStart() } }
    private func focusStart() { guard let window, let column else { return }; window.makeFirstResponder(column.go) }
    /// Each stop is read out once.
    private func speak(_ s: String) {
        guard s != said else { return }
        said = s
        NSAccessibility.post(element: NSApp.mainWindow ?? self, notification: .announcementRequested, userInfo: [.announcement: s, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    var spoken: String { said }

    func pressed(_ a: TourColumn.Ask) {
        guard !isLeaving, !isCrossing else { return }
        switch a {
        case .go: if let n = TourStop(rawValue: stop.rawValue + 1) { walk(to: n) }
        case .back: if let n = TourStop(rawValue: stop.rawValue - 1) { walk(to: n) }
        case .close: leave()
        case .key(let c): if scene.piece?.run(c) != true { NSSound.beep() }
        case .link(let id): let go = onLink; leave { go?(id) }
        }
    }

    // MARK: Keys

    private var typing: Bool { (window?.firstResponder as? NSTextView)?.isFieldEditor == true }
    override func keyDown(with e: NSEvent) {
        guard !isLeaving else { return }
        if e.keyCode == 53 { escape(); return }
        guard !isCrossing else { return }
        let plain = e.modifierFlags.intersection([.command, .control, .option]).isEmpty
        switch e.keyCode {
        case 36 where plain, 76 where plain: if !e.isARepeat { pressed(.go) }
        case 48: tab(back: e.modifierFlags.contains(.shift))
        case 124 where plain && !typing: pressed(.go)
        case 123 where plain && !typing: if stop == .lanterns { NSSound.beep() } else { pressed(.back) }
        case 125 where plain, 126 where plain: break
        default: if !plain || typing || scene.piece?.typed(e.charactersIgnoringModifiers ?? "") != true { super.keyDown(with: e) }
        }
    }
    /// A command's key belongs to the piece. The app's own don't pass, but for the ones about the app and the window.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard !isLeaving, let window, window.attachedSheet == nil else { return super.performKeyEquivalent(with: e) }
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        guard mods.contains(.command) else { return super.performKeyEquivalent(with: e) }
        if super.performKeyEquivalent(with: e) { return true }
        if e.charactersIgnoringModifiers == "[", mods == .command { if !e.isARepeat { pressed(.back) }; return true }
        guard let c = Commands.command(for: e) else { return false }
        let through: Set<Commands.ID> = [.quit, .hide, .hideOthers, .showAll, .minimize, .zoom, .fullScreen, .about, .undo, .redo, .cut, .copy, .paste, .selectAll, .bringAllToFront]
        if through.contains(c) { return false }
        if isCrossing || e.isARepeat { return true }
        if c == .closeWindow || scene.piece?.run(c) != true { NSSound.beep() }
        return true
    }
    func escape() {
        if isCrossing { return }
        if scene.piece?.escape() == true { return }
        leave()
    }
    private func tab(back: Bool) {
        guard let window, let column else { return }
        KeyboardNav.begin()
        let stops = column.stops + (scene.piece?.stops ?? []) + lamps as [NSView]
        let r = window.firstResponder as? NSView, real = (r as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil } ?? r
        let i = stops.firstIndex { s in real === s || real?.isDescendant(of: s) == true || (real as? TourFind).map { s.isDescendant(of: $0) } == true }
        var n = i.map { ($0 + (back ? stops.count - 1 : 1)) % stops.count } ?? 0
        // something may have no use for the keyboard just now
        for _ in stops { if window.makeFirstResponder(stops[n]) { break }; n = (n + (back ? stops.count - 1 : 1)) % stops.count }
    }

    // MARK: The pointer

    override var mouseDownCanMoveWindow: Bool { false }
    /// The top of it moves the window, like the app's own top row.
    override func mouseDown(with e: NSEvent) {
        guard let w = window, convert(e.locationInWindow, from: nil).y < SideTopRow.height else { return }
        if e.clickCount == 2 { w.performZoom(nil) } else { w.performDrag(with: e) }
    }
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}

    // MARK: Arriving on Home

    private func arrive() {
        hush()
        guard let page = goHome?() else { leave(); return }
        window?.layoutIfNeeded()
        page.view.layoutSubtreeIfNeeded()
        let home = OnbHome.current
        cross(up: true) { [weak self] in
            home?.hangs = true
            self?.close()
            self?.gone()
            _ = page.focusFirst()
        }
    }
    /// One number, 0 on the street and 1 at Home, moves all of it; back runs it the other way.
    private func cross(up: Bool, _ end: @escaping () -> Void) {
        guard MMotion.canAnimate(self), !Calm.on, let c = crossing() else {
            isCrossing = false
            guard MMotion.canAnimate(self), let l = layer else { end(); return }
            isCrossing = true
            MMotion.run(l, "opacity", from: up ? 1 : 0, to: up ? 0 : 1, duration: TourScene.fast, hold: true, key: "tour.fade") { [weak self] in self?.layer?.removeAnimation(forKey: "tour.fade"); self?.isCrossing = false; end() }
            return
        }
        clock.run("cross", 0.64, { t in let e = OnbClock.ease(t); c.at(up ? e : 1 - e) }, end: { [weak self] in
            c.done()
            guard let self else { return }
            self.isCrossing = false
            if !up { self.scene.endCrossing(); self.needsLayout = true }
            end()
        })
    }
    /// Everything that moves in it, ready to be put at any point of the way.
    private func crossing() -> (at: (CGFloat) -> Void, done: () -> Void)? {
        guard let below = frameBelow, let home = OnbHome.current?.page, home.view === below.page else { return nil }
        isCrossing = true
        let S = convert(below.work.bounds, from: below.work), side = below.sidebar, column = column, scene = scene, lamps = lamps
        // Home's words, lent to the scene until the real ones are uncovered
        let box = home.box.box, b = convert(box.bounds, from: box)
        let words = TourLent(home.shot(), S.size), sheet = MPaper(lift: .sheet, fill: .pop), held = TourLent(OnboardingView.picture(of: box, without: box.back), b.size)
        sheet.addSubview(held)
        for v in [words, sheet] as [NSView] { v.setAccessibilityElement(false); addSubview(v) }
        scene.beginCrossing()
        side.wantsLayer = true
        func part(_ k: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CGFloat { min(1, max(0, (k - x) / (y - x))) }
        return ({ k in
            scene.cross(k, sheet: S, corner: DT.Radius.sheet)
            column?.alphaValue = 1 - part(k, 0, 0.25)
            lamps.forEach { $0.isHidden = true }
            let rise = 14 * (1 - k)
            sheet.frame = NSRect(x: b.minX, y: b.minY + rise * 2, width: b.width, height: b.height)
            sheet.alphaValue = part(k, 0.3, 0.8)
            words.setFrameOrigin(NSPoint(x: S.minX, y: S.minY + rise))
            words.alphaValue = part(k, 0.45, 1)
            side.alphaValue = part(k, 0.1, 0.8)
            side.layer?.setAffineTransform(CGAffineTransform(translationX: -48 * (1 - k), y: 0))
        }, {
            side.alphaValue = 1
            side.layer?.setAffineTransform(.identity)
            words.removeFromSuperview(); sheet.removeFromSuperview()
            column?.alphaValue = 1
            lamps.forEach { $0.isHidden = false }
        })
    }

    #if DEBUG
    var sceneForChecks: TourScene { scene }
    var clockForChecks: OnbClock { clock }
    var lampsForChecks: [TourTarget] { lamps }
    /// Pictures: one moment of the crossing.
    func crossingForPicture(_ k: CGFloat) { guard goHome?() != nil else { return }; window?.layoutIfNeeded(); crossing()?.at(k) }
    #endif
}

/// Where a lantern of the row is pressed. The lantern itself is the scene's.
@MainActor final class TourTarget: MInteractiveView {
    let stop: TourStop
    var onPoint: ((Bool) -> Void)?
    var isDone = false { didSet { say() } }
    init(_ s: TourStop) {
        stop = s
        super.init(frame: .zero)
        toolTip = s.name
        say()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func say() { accessibilityText = s0 + (isSelected ? ", you are here" : isDone ? ", seen" : "") }
    private var s0: String { stop == .first ? stop.name : "\(stop.name), stop \(stop.rawValue + 1) of \(TourStop.pages.count)" }
    override func selectionChanged() { super.selectionChanged(); say() }
    override func hoverChanged() { super.hoverChanged(); onPoint?(isHovered) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// A picture of something, at its own size.
@MainActor private final class TourLent: NSView {
    private let image: NSImage?
    init(_ i: NSImage?, _ z: NSSize) { image = i; super.init(frame: NSRect(origin: .zero, size: z)); wantsLayer = true; layerContentsRedrawPolicy = .onSetNeedsDisplay }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { image?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
