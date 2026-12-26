import AppKit

// The first run's scene (onboarding.js, "the scene"): one string of lanterns across the window, the street at its foot, and
// at the right what the step is about. `OnbPlan` says where everything hangs for a window's size; `OnbScene` puts it there
// and moves it: walking a step, a light going on, and the crossing into the app.

// MARK: - Where everything hangs

struct OnbHang: Equatable {
    var x: CGFloat, y: CGFloat, z: CGFloat
    var cord: CGFloat = 0
    var alpha: CGFloat = 1
    func to(_ b: OnbHang, _ t: CGFloat) -> OnbHang {
        func m(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
        return OnbHang(x: m(x, b.x, t), y: m(y, b.y, t), z: m(z, b.z, t), cord: m(cord, b.cord, t), alpha: m(alpha, b.alpha, min(1, t * 2.5)))
    }
}

struct OnbPlan: Equatable {
    let W: CGFloat, H: CGFloat
    /// A small window.
    let tight: Bool
    /// The street's height; where the words begin, how wide they are, and how high above the window's foot they end.
    let street: CGFloat, left: CGFloat, words: CGFloat, foot: CGFloat, top: CGFloat
    /// What is left beside the words, the middle of it, and the large lantern's size.
    let from: CGFloat, right: CGFloat, middle: CGFloat, large: CGFloat
    /// The door's scale and its left edge.
    let door: CGFloat, doorX: CGFloat
    let small: CGFloat, gap: CGFloat
    /// How far the street moves with a step.
    let pan: CGFloat
    /// Lower than 760: the words stand closer.
    var isLow: Bool { H < 760 }

    init(_ z: CGSize) {
        W = z.width; H = z.height
        let narrow = W < 1080
        tight = narrow || H < 680
        // so low that the page needs every line of it
        let flat = H < 560
        street = flat ? max(52, H * 0.12) : min(184, max(84, H * (tight ? 0.15 : 0.19)))
        left = narrow ? 48 : min(300, max(72, (W - 1180) / 2))
        words = narrow ? 440 : 480
        from = left + words + (narrow ? 32 : 72)
        right = narrow ? 32 : max(48, left * 0.7)
        middle = (from + W - right) / 2
        large = min((W - right - from) * 0.96, (H - street) * 0.64, 420)
        door = min((W - from) / 600, (H - (tight ? 108 : 150)) / 600, 1.2)
        doorX = from + 16 * door
        small = tight ? 42 : 52; gap = tight ? 62 : 80
        foot = street + (flat ? 12 : tight ? 18 : 44)
        top = flat ? 92 : tight ? 108 : 150
        pan = min(W * 0.1, (2600 * street / 190 - W - 24) / 6)
    }

    /// The string: in under the window's three lights, out at the upper right.
    func sag(_ x: CGFloat) -> CGFloat { let u = x / W; return (tight ? 40 : 44) - 26 * u + 4 * u * (1 - u) * (tight ? 20 : 30) }

    /// The lantern of the step you are at.
    func hero(_ s: OnbStep, projects n: Int) -> OnbHang {
        switch s {
        case .account: return OnbHang(x: doorX + 62 * door, y: H - 600 * door + 206 * door, z: 138 * door)
        case .name: return signed
        case .projects: let l = project(0, of: max(1, n)); return OnbHang(x: l.x, y: l.y, z: l.z * 0.9, alpha: 0)
        case .careful:
            let x = middle - (tight ? 40 : 60), z = min(large * 0.84, 330), y = sag(x), cord = max(10, (H - street - y - z - 96) * 0.3)
            return OnbHang(x: x, y: y + cord, z: z, cord: cord)
        default:
            let y = sag(middle), cord = max(10, (H - street - y - large) * 0.3)
            return OnbHang(x: middle, y: y + cord, z: large, cord: cord)
        }
    }
    /// Lantern `n` of the row while you stand at `at`: behind you small over the words, the next ones further along.
    func hang(_ n: Int, at: Int, steps: [OnbStep], projects: Int) -> OnbHang {
        if n == at { return hero(steps[at], projects: projects) }
        let x = n < at ? left + small / 2 - 5 + CGFloat(n) * gap : middle + large / 2 + small * 0.9 + CGFloat(n - at - 1) * gap
        // so low a window has no line to spare over the longest page: its title stands where they would hang
        let hidden = n < at && H < 560 && steps[at] == .careful
        return OnbHang(x: x, y: sag(x) + 7, z: small, cord: 7, alpha: hidden ? 0 : 1)
    }
    /// On Home all of them hang in one row, on a string 12 under the sheet's edge.
    static func home(_ n: Int, of N: Int, width w: CGFloat) -> OnbHang {
        let x = w * CGFloat(n + 1) / CGFloat(N + 1), u = x / w
        return OnbHang(x: x, y: 19 + 80 * u * (1 - u), z: 46, cord: 7)
    }
    static func homeString(_ x: CGFloat, width w: CGFloat) -> CGFloat { let u = x / w; return 12 + 80 * u * (1 - u) }

    /// A project's lantern: the latest close by, two beside it on a string of their own, the others behind on one or two more.
    /// `line`: which string it hangs from, 0 for the large one's.
    func project(_ n: Int, of N: Int) -> (x: CGFloat, y: CGFloat, z: CGFloat, line: Int) {
        let h = H - street, w = W - from, many = N > 5
        let big = min((w - right * 0.5) * (many ? 0.38 : N > 1 ? 0.46 : 0.66), h * (many ? 0.36 : 0.46), 300)
        if N == 1 { return (middle, sag(middle) + max(20, (h - big) * 0.2), big, 0) }
        if n == 0 { let x = from + big * 0.52; return (x, sag(x) + h * (many ? 0.07 : 0.1), big, 0) }
        let l = from + big * 1.1, span = W - 12 - l, row = (n - 1) / 2, z = min(span * 0.46, h * (many ? 0.2 : 0.25), many ? 118 : 150)
        if n < 3 || !many {
            let alone = n % 2 == 1 && n == N - 1
            return (l + span * (alone ? 0.5 : CGFloat((n - 1) % 2) * 0.5 + 0.25), h * (many ? 0.25 : row > 0 ? 0.62 : N > 3 ? 0.25 : 0.34) + 20, z, 1 + row)
        }
        let m = N - 3, k = n - 3, rows = m > 4 ? 2 : 1, per = Int((Double(m) / Double(rows)).rounded(.up)), r = k / per, count = CGFloat(r > 0 ? m - per : per)
        return (from - 8 + w * ((CGFloat(k - r * per) + 0.5 + CGFloat(r) * 0.35) / (count + CGFloat(r) * 0.35)), h * (rows > 1 ? 0.54 : 0.58) + CGFloat(r) * h * 0.22,
                min(w / (CGFloat(per) + 0.5), h * (rows > 1 ? 0.175 : 0.24), 112), 2 + r)
    }
    /// More projects than this have no lantern of their own in the picture.
    static let mostLamps = 11
}

// MARK: - What stands at the right

/// The door, the projects' lanterns, or the lantern that speaks and the notice it is about.
@MainActor final class OnbSet: LayerCanvas {
    let step: OnbStep
    private let run: () -> OnbRun
    private var door: OnbDoor?
    private var strings = CAShapeLayer(), cords = CAShapeLayer()
    private var lamps: [(id: String, view: ProjectLantern)] = []
    private var sound: OnbStill?
    private var notice: OnbNotice?
    private(set) var sign: OnbSign?
    private(set) var plan = OnbPlan(CGSize(width: 1440, height: 900))

    init(_ step: OnbStep, _ run: @escaping () -> OnbRun) {
        self.step = step; self.run = run
        super.init(frame: .zero)
        switch step {
        case .account: let d = OnbDoor(logins: 0, crest: "whirl"); door = d; addSubview(d)
        case .projects:
            for l in [strings, cords] { l.fillColor = nil; l.lineCap = .round; layer?.addSublayer(l) }
            strings.lineWidth = 2; cords.lineWidth = 1.5
        case .name: let s = OnbSign(); sign = s; addSubview(s)
        case .careful:
            let s = OnbStill("onb-sound"), n = OnbNotice()
            sound = s; notice = n
            addSubview(s); addSubview(n)
        default: break
        }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func dress() { for l in [strings, cords] { l.strokeColor = inks.ink } }

    func lay(_ p: OnbPlan) { plan = p; refresh() }
    /// As the run stands now. What is there changes; nothing is made anew.
    func refresh() {
        let r = run()
        switch step {
        case .account:
            guard let door else { return }
            // whole points, so that its lines stand on pixels
            door.frame = NSRect(x: plan.doorX, y: plan.H - 600 * plan.door, width: 640 * plan.door, height: 600 * plan.door)
            if let u = r.facts.logins.first(where: { $0.id == r.facts.usual }) ?? r.facts.logins.first { door.crest = u.crest }
            door.logins = r.facts.logins.count
        case .name:
            guard let sign else { return }
            let h = plan.signed, w = min(360, (min(plan.W - 12, 2 * h.x - plan.from + 12) - h.x) * 2)
            sign.isTight = plan.tight
            sign.most = w
            sign.name = r.called ?? ""
            let f = NSRect(x: (h.x - w / 2).rounded(), y: (h.y + h.z * OnbPlan.stands).rounded(), width: w, height: sign.height)
            if sign.frame != f { sign.frame = f }
        case .projects: hangProjects(r)
        case .careful:
            guard let sound, let notice else { return }
            let h = plan.hero(.careful, projects: 1), w: CGFloat = min(plan.tight ? 300 : 332, plan.W - plan.from - 24), x = min(plan.W - w - 24, max(plan.from, h.x + h.z * 0.06))
            sound.frame = NSRect(x: h.x + h.z * 0.43, y: h.y + h.z * 0.36, width: plan.W - h.x - h.z * 0.43 + 40, height: 70)
            fade(sound, to: r.asks ? 1 : 0)
            let mine = r.picked.first
            notice.show(name: mine?.name ?? "Harbor", drawing: mine?.drawing ?? "p-map", asks: r.asks)
            let at = NSRect(x: x.rounded(), y: (h.y + h.z * 0.72).rounded(), width: w, height: OnbNotice.height)
            if notice.frame.size != at.size || r.tells { notice.frame = at }
            fade(notice, to: r.tells ? 1 : 0, down: 12)
        default: break
        }
    }
    private func fade(_ v: NSView, to a: CGFloat, down: CGFloat = 0) {
        guard abs(v.alphaValue - a) > 0.01 else { return }
        let was = v.alphaValue
        v.alphaValue = a
        guard let l = v.layer, MMotion.canAnimate(v), !Calm.on else { return }
        MMotion.run(l, "opacity", from: Double(was), to: Double(a), duration: DT.Motion.slow, key: "onb.fade")
        if down > 0 { MMotion.run(l, "position.y", from: Double(a > 0 ? down : 0), to: Double(a > 0 ? 0 : down), duration: DT.Motion.slow, additive: true, key: "onb.down") }
    }

    /// The project whose lantern is at `p`.
    func project(at p: NSPoint) -> String? { lamps.first { !$0.id.isEmpty && $0.view.frame.insetBy(dx: $0.view.frame.width * 0.06, dy: 0).contains(p) }?.id }
    private func hangProjects(_ r: OnbRun) {
        var refused: String?
        if case .refused(let p) = r.projects { refused = p }
        let naming = r.pick.all.isEmpty
        let all = naming ? [(id: "", drawing: r.newDrawing, name: "Your first project")] : r.pick.shown.prefix(OnbPlan.mostLamps).map { (id: $0.id, drawing: $0.drawing, name: $0.name) }
        let was = Dictionary(lamps.map { ($0.id, $0.view.frame) }, uniquingKeysWith: { a, _ in a })
        for l in lamps where !all.contains(where: { $0.id == l.id }) { l.view.removeFromSuperview() }
        lamps = all.map { p in
            if let was = lamps.first(where: { $0.id == p.id }) { was.view.icon = p.drawing; return was }
            let v = ProjectLantern(p.drawing, name: p.name, size: 100)
            v.setAccessibilityElement(false)
            return (p.id, v)
        }
        let at = lamps.indices.map { plan.project($0, of: lamps.count) }
        var lines: [Int: CGFloat] = [:]
        for a in at where a.line > 0 { lines[a.line] = min(lines[a.line] ?? .greatestFiniteMagnitude, a.y - 16) }
        let x0 = max(plan.from - 40, plan.left + plan.words), x1 = plan.W + 8, strung = CGMutablePath(), hung = CGMutablePath()
        for y in lines.values { strung.move(to: CGPoint(x: x0, y: y - 14)); strung.addQuadCurve(to: CGPoint(x: x1, y: y - 20), control: CGPoint(x: (x0 + x1) / 2, y: y + 22)) }
        for a in at {
            var y = plan.sag(a.x)
            if a.line > 0, let l = lines[a.line] { let u = (a.x - x0) / (x1 - x0); y = (1 - u) * (1 - u) * (l - 14) + 2 * u * (1 - u) * (l + 22) + u * u * (l - 20) }
            hung.move(to: CGPoint(x: a.x, y: y)); hung.addLine(to: CGPoint(x: a.x, y: a.y + a.z * 0.02))
        }
        quietly { strings.path = strung; cords.path = hung }
        // the nearest lies on top
        for (i, l) in lamps.enumerated().reversed() {
            let z = at[i].z
            l.view.size = z
            let f = NSRect(x: at[i].x - z / 2, y: at[i].y, width: z, height: (z * 0.925).rounded(.up))
            if l.view.frame != f { l.view.frame = f }
            if l.view.superview == nil { addSubview(l.view) }
            let on = naming ? r.projects == .naming && !r.newName.trimmingCharacters(in: CharacterSet(charactersIn: "- ")).isEmpty : r.pick.tick(l.id) != .off
            l.view.set(refused == l.id || on && r.pick.project(l.id)?.isBarred == true ? .glowing : on ? .working : .plain)
        }
        for l in lamps.reversed() { addSubview(l.view, positioned: .above, relativeTo: nil) }
        // one that was tried once gets its place only when it is ticked, and the others move up
        guard !was.isEmpty, was.count != lamps.count, MMotion.canAnimate(self), !Calm.on else { return }
        for l in lamps { if let a = was[l.id] { if a != l.view.frame { MMotion.arriveFrom(l.view, dx: a.midX - l.view.frame.midX, dy: a.minY - l.view.frame.minY, duration: DT.Motion.make) } } else { MMotion.appear(l.view, duration: DT.Motion.make) } }
    }
}

/// The notice the lantern speaks of: what would come while the person isn't looking. Only a picture of one.
@MainActor private final class OnbNotice: NSView {
    static let height: CGFloat = 60
    private let back = PaperBack(lift: .floating, radius: DT.Radius.card)
    private let mark = MProjectMark("p-map", size: .tile)
    private let title = MWords("", font: DT.font(.body, .semibold)), line = MWords("", font: DT.font(.footnote), color: DT.ink3), now = MWords("now", font: DT.font(.footnote), color: DT.ink3)
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for v in [back, mark, title, line, now] as [NSView] { addSubview(v) }
        title.overflow = .fade
        setAccessibilityElement(false)
        setAccessibilityChildren([])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func show(name: String, drawing: String, asks: Bool) {
        mark.drawing = drawing
        title.text = asks ? "\(name) needs you" : "\(name) is done"
        line.text = asks ? "Wants to run the tests" : "All tests pass"
    }
    override func layout() {
        super.layout()
        back.frame = bounds
        mark.frame = NSRect(x: DT.Space.s12, y: 14, width: 32, height: 32)
        let x = DT.Space.s12 + 32 + DT.Space.s12, n = now.intrinsicContentSize
        now.frame = NSRect(x: bounds.width - DT.Space.s12 - n.width, y: 13, width: n.width, height: n.height)
        title.frame = NSRect(x: x, y: 13, width: now.frame.minX - x - DT.Space.s12, height: 18)
        line.frame = NSRect(x: x, y: 31, width: bounds.width - x - DT.Space.s12, height: 16)
    }
}

// MARK: - The string and its lanterns

@MainActor final class OnbStringView: LayerCanvas {
    private let string = CAShapeLayer(), cords = CAShapeLayer()
    private(set) var lamps: [OnbLamp] = []
    private(set) var at: [OnbHang] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        for l in [string, cords] { l.fillColor = nil; layer?.addSublayer(l) }
        string.lineWidth = 2; string.lineCap = .round; cords.lineWidth = 1.5
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func show(_ states: [LanternState]) {
        lamps.forEach { $0.layer.removeFromSuperlayer() }
        lamps = states.map(OnbLamp.init)
        lamps.forEach { layer?.addSublayer($0.layer) }
        needsDisplay = true
    }
    /// Another lantern in the row.
    func insert(_ s: LanternState, at i: Int) { let l = OnbLamp(s); lamps.insert(l, at: i); layer?.addSublayer(l.layer) }

    override func dress() { for l in [string, cords] { l.strokeColor = inks.ink }; draw(resting: true) }
    func hang(_ h: [OnbHang], resting: Bool) {
        at = h
        for (l, p) in zip(lamps, h) { l.hang(x: p.x, y: p.y, z: p.z, alpha: p.alpha) }
        let c = CGMutablePath()
        for p in h where p.cord > 0.5 && p.alpha > 0.3 { c.move(to: CGPoint(x: p.x, y: p.y - p.cord - 1)); c.addLine(to: CGPoint(x: p.x, y: p.y + 1 + p.z * 0.015)) }
        cords.path = c
        draw(resting: resting)
    }
    func draw(resting: Bool) { for (l, p) in zip(lamps, at) where p.alpha > 0.003 { l.paint(dark: dark, scale: scale, resting: resting, seen: MMotion.canAnimate(self)) } }
    func draw(_ i: Int, resting: Bool) { if lamps.indices.contains(i) { lamps[i].paint(dark: dark, scale: scale, resting: resting, seen: MMotion.canAnimate(self)) } }
    /// The string through 17 points.
    func string(_ y: (CGFloat) -> CGPoint) {
        let p = CGMutablePath()
        for i in 0...16 { let q = y(CGFloat(i) / 16); if i == 0 { p.move(to: q) } else { p.addLine(to: q) } }
        string.path = p
    }
    var thread: CALayer { string }
    var threads: CALayer { cords }
}

// MARK: - All of it

@MainActor final class OnbScene: NSView {
    private let sky = OnbSky(), street = OnbStreet(), stage = OnbHold()
    let string = OnbStringView()
    let clock: OnbClock
    private let run: () -> OnbRun
    private var set: OnbSet?
    private(set) var plan: OnbPlan

    init(_ clock: OnbClock, _ run: @escaping () -> OnbRun) {
        self.clock = clock; self.run = run
        plan = OnbPlan(CGSize(width: 1440, height: 900))
        super.init(frame: .zero)
        wantsLayer = true
        for v in [sky, street, stage, string] as [NSView] { addSubview(v) }
        setAccessibilityElement(false)
        setAccessibilityChildren([])
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    /// Everything here has the window's own size and place.
    func project(at p: NSPoint) -> String? { set?.project(at: p) }

    /// What holds the step's set, so that it can be moved and faded as a whole.
    private final class OnbHold: NSView {
        override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var clipsToBounds: Bool { get { false } set {} }
    }

    private func along(_ i: Int) -> CGFloat { -24 - CGFloat(i) * plan.pan }
    private func dusk(_ r: OnbRun) -> CGFloat { r.steps.count > 2 ? 1 - CGFloat(r.at) / CGFloat(r.steps.count - 1) : 0.7 }
    private func rests(_ r: OnbRun) -> [OnbHang] { r.steps.indices.map { plan.hang($0, at: r.at, steps: r.steps, projects: min(OnbPlan.mostLamps, r.pick.shown.count)) } }
    private func light(_ r: OnbRun, animated: Bool) { street.light(CGFloat(r.lit.intersection(r.steps).count) / CGFloat(max(1, r.steps.count - 1)), animated: animated) }

    /// Everything where it belongs, at once: the first time, and when the window's size changes.
    func place() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let r = run()
        plan = OnbPlan(bounds.size)
        for v in [sky, street, stage, string] as [NSView] where v.frame != bounds { v.frame = bounds }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        street.high = plan.street
        street.along = CGPoint(x: along(r.at), y: 0)
        sky.dusk01 = dusk(r)
        string.string { u in let x = -20 + (self.plan.W + 40) * u; return CGPoint(x: x, y: self.plan.sag(x)) }
        if string.lamps.count != r.steps.count { string.show(r.steps.indices.map(r.state)); if let f = r.flame { string.lamps[r.at].stand(catching: f) } }
        string.hang(rests(r), resting: true)
        light(r, animated: false)
        if set?.step != r.here { set?.removeFromSuperview(); let s = OnbSet(r.here, run); set = s; stage.addSubview(s) }
        set?.frame = bounds
        set?.lay(plan)
        overOrUnder(r.here)
    }
    /// The notice lies over the lantern; everything else hangs behind the string.
    private func overOrUnder(_ s: OnbStep) { stage.removeFromSuperview(); addSubview(stage, positioned: s == .careful ? .above : .below, relativeTo: string) }
    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { clock.stop("walk"); place() } }

    #if DEBUG
    var signForChecks: OnbSign? { self.set?.sign }
    #endif
    /// They said their name.
    func swing() { set?.sign?.swing(5) }

    // MARK: The same step, standing differently

    func stand(animated: Bool = true) {
        let r = run()
        set?.refresh()
        light(r, animated: animated)
        for i in r.steps.indices { shine(i, r) }
        // one more project, and the first lantern hangs elsewhere
        if r.here == .projects, !clock.isRunning { string.hang(rests(r), resting: true) }
    }
    private func shine(_ i: Int, _ r: OnbRun) {
        guard string.lamps.indices.contains(i) else { return }
        let l = string.lamps[i], redraw: (Bool) -> Void = { [weak self] rest in self?.string.draw(i, resting: rest) }
        if i == r.at, let f = r.flame { l.catching(f, clock, "lamp\(i)", redraw: redraw) } else { l.set(r.state(of: i), clock, "lamp\(i)", redraw: redraw) }
    }

    // MARK: Walking

    static let walk = 0.56, leave = 0.26, fast = 0.12
    /// From step `i` to the one the run is at now: everything on one clock.
    func walked(from i: Int) {
        let r = run(), dir: CGFloat = r.at > i ? 1 : -1
        if string.lamps.count != r.steps.count { place(); return }
        for n in r.steps.indices { shine(n, r) }
        light(r, animated: true)
        let old = set, new = OnbSet(r.here, run), calm = Calm.on
        set = new
        new.frame = bounds
        stage.addSubview(new)
        new.lay(plan)
        overOrUnder(r.here)
        new.sign?.swing(-4, over: 1.3)
        if let old {
            if MMotion.canAnimate(self), let l = old.layer {
                if !calm { MMotion.run(l, "position.x", from: 0, to: Double(-plan.W * 0.22 * dir), duration: Self.leave, additive: true, hold: true, key: "onb.out") }
                MMotion.run(l, "opacity", from: 1, to: 0, duration: calm ? Self.fast : Self.leave, hold: true, key: "onb.fade") { [weak old] in old?.removeFromSuperview() }
            } else { old.removeFromSuperview() }
        }
        if MMotion.canAnimate(self), let l = new.layer {
            if !calm { MMotion.run(l, "position.x", from: Double(plan.W * 0.3 * dir), to: 0, duration: Self.walk, additive: true, key: "onb.in") }
            MMotion.run(l, "opacity", from: 0, to: 1, duration: calm ? Self.fast : Self.walk, key: "onb.fade")
        }
        for (l, p) in zip(string.lamps, rests(r)) where p.alpha > 0 { l.prepare(for: p.z, dark: string.dark, scale: string.scale, seen: MMotion.canAnimate(self)) }
        let a = string.at, b = rests(r), x0 = street.along.x, x1 = along(r.at), d0 = sky.dusk01, d1 = dusk(r)
        clock.run("walk", Self.walk) { [weak self] t in
            guard let self else { return }
            let k = OnbClock.ease(t)
            self.string.hang(zip(a, b).map { $0.to($1, k) }, resting: t >= 1)
            self.street.along.x = x0 + (x1 - x0) * k
            self.sky.dusk01 = d0 + (d1 - d0) * min(1, k)
        }
    }

    // MARK: Crossing into the app

    /// What the crossing goes to: the sheet in the window, and its corners.
    struct Home { var sheet: CGRect; var corner: CGFloat }
    private struct Way { let lamps: [OnbHang], along: CGFloat, dusk: CGFloat, home: Home }
    private var way: Way?
    /// Remembers where things are on the street's side. `back`: they come from Home, to the step the run is at.
    func beginCrossing(to home: Home, from step: Int) {
        var r = run()
        r.at = step
        way = Way(lamps: string.at.count == r.steps.count && set?.step == r.here ? string.at : rests(r), along: along(step), dusk: dusk(r), home: home)
    }
    /// 0 on the street, 1 at Home.
    func cross(_ k: CGFloat) {
        guard let w = way else { return }
        let S = w.home.sheet, r = run()
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * k }
        sky.shown = (CGRect(x: S.minX * k, y: S.minY * k, width: mix(bounds.width, S.width), height: mix(bounds.height, S.height)), mix(0, w.home.corner))
        let a = OnbSky.fit(bounds), b = OnbSky.fit(S)
        sky.picture = CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY), width: mix(a.width, b.width), height: mix(a.height, b.height))
        sky.dusk01 = w.dusk * (1 - k)
        sky.sunrise = k
        street.along = CGPoint(x: w.along - 60 * k, y: plan.street * 1.1 * k)
        stage.alphaValue = 1 - min(1, k / 0.4)
        stage.frame.origin.x = -60 * k
        string.string { u in
            let x = -20 + (self.plan.W + 40) * u, X = S.minX - 4 + (S.width + 8) * u, Y = S.minY + 12 + 80 * u * (1 - u)
            return CGPoint(x: mix(x, X), y: mix(self.plan.sag(x), Y))
        }
        let n = r.steps.count
        string.hang(w.lamps.enumerated().map { i, p in
            var h = OnbPlan.home(i, of: n, width: S.width); h.x += S.minX; h.y += S.minY
            return p.to(h, k)
        }, resting: k <= 0 || k >= 1)
    }
    /// Back on the street, or gone.
    func endCrossing() {
        way = nil
        sky.shown = nil; sky.picture = nil; sky.sunrise = 0
        stage.alphaValue = 1; stage.frame.origin.x = 0
        place()
    }
}
