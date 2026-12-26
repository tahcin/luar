import AppKit

// The tour's scene: the first run's own sky, street and string (OnboardingArt, OnboardingScene). Every stop has its lantern
// in one row over the words; the one you are at hangs lower and larger. Beside the words hangs a piece of the app, on two
// cords from the same string. A step moves all of it on one clock.

struct TourPlan: Equatable {
    /// The street's picture (OnbStreet.size).
    private static let picture: CGFloat = 2600
    let W: CGFloat, H: CGFloat
    /// A small window; a very small one.
    let tight: Bool, tiny: Bool
    let street: CGFloat, pan: CGFloat
    let left: CGFloat, words: CGFloat, foot: CGFloat, top: CGFloat
    /// What is left for the piece.
    let room: CGRect
    let small: CGFloat, gap: CGFloat

    init(_ z: CGSize) {
        W = z.width; H = z.height
        let narrow = W < 1080
        tiny = W < 900 || H < 560
        tight = narrow || H < 680
        // the street is one long picture: it still reaches the edge at the last stop
        street = max(min(184, max(64, H * (tight ? 0.14 : 0.18))), (W * 1.12 + 24) * 190 / Self.picture)
        let n = CGFloat(TourStop.allCases.count - 1)
        pan = max(W * 0.02, min(W * 0.09, (Self.picture * street / 190 - W - 24) / n))
        left = W < 900 ? 28 : narrow ? 40 : max(64, (W - 1600) / 2)
        words = W < 900 ? 256 : narrow ? 300 : min(420, max(340, W * 0.27))
        small = W < 900 ? 26 : narrow ? 32 : 40
        gap = min(small * 1.5, (words - small) / n)
        top = Self.string(left + small / 2, W, tight) + 14 + small * 1.5 + (tight ? 14 : 24)
        let between: CGFloat = W < 900 ? 24 : narrow ? 32 : 64, right = W < 900 ? 20 : narrow ? 28 : max(48, left * 0.75), x = left + words + between
        let y: CGFloat = H < 560 ? 62 : tight ? 76 : 100
        room = CGRect(x: x, y: y, width: W - right - x, height: H - street - (H < 560 ? 14 : tight ? 24 : 32) - y)
        // the buttons end where the small window does, the largest of the pieces
        let most = min(room.height, Self.most)
        foot = H - (room.minY + (room.height - most) * Self.high + most).rounded()
    }
    /// The window's greatest height, and how far down its room a smaller piece stands.
    static let most: CGFloat = 740, high: CGFloat = 0.42
    private static func string(_ x: CGFloat, _ W: CGFloat, _ tight: Bool) -> CGFloat { let u = x / W; return (tight ? 40 : 44) - 26 * u + 4 * u * (1 - u) * (tight ? 20 : 30) }
    /// The string: in under the window's three lights, out at the upper right.
    func sag(_ x: CGFloat) -> CGFloat { Self.string(x, W, tight) }

    /// `grown`: how much of its larger size it has while it is pointed at.
    func hang(_ i: Int, at: Int, grown: CGFloat = 0) -> OnbHang {
        // the row opens around the large one
        let z = i == at ? small * 1.5 : small * (1 + 0.14 * grown), cord: CGFloat = i == at ? 13 : 7
        let x = left + small * 0.5 + CGFloat(i) * gap + (i > at ? 6 : i < at ? -6 : 0) + (at == 0 ? 6 : 0)
        return OnbHang(x: x, y: sag(x) + cord, z: z, cord: cord)
    }
    /// Where a piece of this size stands: in the middle of its room.
    func place(_ s: CGSize) -> CGRect {
        CGRect(x: (room.midX - s.width / 2).rounded(), y: (room.minY + max(0, (room.height - s.height) * Self.high)).rounded(), width: s.width.rounded(), height: s.height.rounded())
    }
}

@MainActor final class TourScene: NSView {
    private let sky = OnbSky(), street = OnbStreet(), hold = Hold(), string = OnbStringView()
    private let clock: OnbClock
    private(set) var plan = TourPlan(CGSize(width: 1440, height: 900))
    private(set) var at = 0
    private var seen: Set<Int> = []
    private(set) var piece: TourPiece?
    private var set: TourSet?
    /// The next stop's piece, already in its place and drawn, but transparent and nobody's to press.
    private var waiting: TourSet?

    init(_ clock: OnbClock) {
        self.clock = clock
        super.init(frame: .zero)
        wantsLayer = true
        for v in [sky, street, string, hold] as [NSView] { addSubview(v) }
        string.show(TourStop.allCases.map { _ in .idle })
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { let v = super.hitTest(point); return v === self || v === hold ? nil : v }

    /// What holds the pieces: only they take clicks.
    private final class Hold: NSView {
        init() { super.init(frame: .zero); wantsLayer = true }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var clipsToBounds: Bool { get { false } set {} }
        override func hitTest(_ point: NSPoint) -> NSView? { let v = super.hitTest(point); return v === self || v is TourSet ? nil : v }
    }

    // MARK: Standing

    private func along(_ i: Int) -> CGFloat { -24 - CGFloat(i) * plan.pan }
    /// Asleep at the first stop, nearly day at the last.
    private func dusk(_ i: Int) -> CGFloat { 0.94 - 0.74 * CGFloat(i) / CGFloat(TourStop.pages.count - 1) }
    private func rests(_ i: Int) -> [OnbHang] { string.lamps.indices.map { plan.hang($0, at: i, grown: $0 == pointed ? 1 : 0) } }
    private func light(animated: Bool) { street.light(CGFloat(seen.count) / CGFloat(TourStop.allCases.count), animated: animated) }
    /// Where a lantern of the row can be pressed.
    func target(_ i: Int) -> NSRect {
        let h = plan.hang(i, at: at), w = max(24, i == at ? h.z : min(h.z * 1.2, plan.gap))
        return NSRect(x: h.x - w / 2, y: h.y - h.cord, width: w, height: h.z + h.cord + 4)
    }

    /// Everything where it belongs, at once.
    func place() {
        guard bounds.width > 60, bounds.height > 60 else { return }
        plan = TourPlan(bounds.size)
        for v in [sky, street, string, hold] as [NSView] where v.frame != bounds { v.frame = bounds }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        street.high = plan.street
        street.along = CGPoint(x: along(at), y: 0)
        sky.dusk01 = dusk(at)
        string.string { u in let x = -20 + (self.plan.W + 40) * u; return CGPoint(x: x, y: self.plan.sag(x)) }
        string.hang(rests(at), resting: true)
        light(animated: false)
        lay()
    }
    private func lay() {
        guard let set, let piece else { return }
        set.frame = bounds
        set.lay(plan.place(piece.wants(plan.room.size)), plan)
    }
    /// The piece would like another size now.
    func again() { lay() }
    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { clock.stop("walk"); place() } }

    /// The lantern of the stop you are at lights, and stays lit.
    func shine(_ i: Int) {
        seen.insert(i)
        light(animated: true)
        string.lamps[i].set(.working, clock, "lamp\(i)") { [weak self] r in self?.string.draw(i, resting: r) }
    }
    var lit: Set<Int> { seen }

    /// Pointed at, a lantern comes a little nearer.
    private var pointed: Int?
    func point(at i: Int?) {
        guard i != pointed, !clock.isRunning("walk") else { pointed = i; return }
        let a = string.at
        pointed = i
        let b = rests(at)
        guard a.count == b.count else { return }
        clock.run("point", DT.Motion.quick) { [weak self] t in self?.string.hang(zip(a, b).map { $0.to($1, OnbClock.ease(t)) }, resting: t >= 1) }
    }

    /// What takes longest to draw waits for the first frame: the street, then the piece. Both fade in on their own.
    func opensQuickly() {
        guard MMotion.canAnimate(self) else { return }
        street.isHidden = true; hold.isHidden = true
        func after(_ f: @escaping (TourScene) -> Void) { DispatchQueue.main.async { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if let self { f(self) } } } } }
        after { s in
            s.street.isHidden = false
            MMotion.appear(s.street, duration: DT.Motion.slow)
            after { s in s.hold.isHidden = false; MMotion.appear(s.hold, duration: DT.Motion.slow); if !Calm.on { MMotion.arriveFrom(s.hold, dy: -DT.Space.s8, duration: DT.Motion.make) } }
        }
    }

    // MARK: The pieces

    static let walk = 0.52, leave = 0.24, fast = 0.12
    /// The first one: simply there.
    func show(_ p: TourPiece, at i: Int) {
        at = i
        set?.removeFromSuperview()
        let s = TourSet(p)
        set = s; piece = p
        hold.addSubview(s)
        place()
    }
    /// Drawn while the person reads, so that the step to it begins at once. (Not hidden: the window server would take it anew.)
    func ready(_ p: TourPiece) {
        guard p !== piece, waiting?.piece !== p, bounds.width > 60, p.superview == nil else { return }
        waiting?.removeFromSuperview()
        let s = TourSet(p)
        s.isShut = true
        hold.addSubview(s, positioned: .below, relativeTo: set)
        s.frame = bounds
        s.lay(plan.place(p.wants(plan.room.size)), plan)
        waiting = s
    }
    private func takeReady(_ p: TourPiece) -> TourSet? {
        guard let s = waiting else { return nil }
        waiting = nil
        guard s.piece === p else { s.removeFromSuperview(); return nil }
        s.isShut = false
        return s
    }
    /// From stop to stop. `p`: the piece of the new one; the same as before stays where it is.
    func walk(to i: Int, with p: TourPiece) {
        let was = at, dir: CGFloat = i > was ? 1 : -1, calm = Calm.on, moves = MMotion.canAnimate(self)
        at = i
        if p !== piece {
            let old = set, new = takeReady(p) ?? TourSet(p)
            set = new; piece = p
            hold.addSubview(new)
            lay()
            new.layoutSubtreeIfNeeded()
            if let old {
                if moves, let l = old.layer {
                    old.isLeaving = true
                    if !calm { MMotion.run(l, "position.x", from: 0, to: Double(-plan.W * 0.2 * dir), duration: Self.leave, additive: true, hold: true, key: "tour.out") }
                    MMotion.run(l, "opacity", from: 1, to: 0, duration: calm ? Self.fast : Self.leave, hold: true, key: "tour.fade") { [weak old] in old?.removeFromSuperview() }
                } else { old.removeFromSuperview() }
            }
            if moves, let l = new.layer {
                if !calm { MMotion.run(l, "position.x", from: Double(plan.W * 0.24 * dir), to: 0, duration: Self.walk, additive: true, key: "tour.in") }
                MMotion.run(l, "opacity", from: 0, to: 1, duration: calm ? Self.fast : Self.walk * 0.7, key: "tour.fade")
            }
        }
        let a = string.at, b = rests(i), x0 = street.along.x, x1 = along(i), d0 = sky.dusk01, d1 = dusk(i)
        clock.stop("point")
        for (l, p) in zip(string.lamps, b) { l.prepare(for: p.z, dark: string.dark, scale: string.scale, seen: MMotion.canAnimate(self)) }
        clock.run("walk", Self.walk) { [weak self] t in
            guard let self else { return }
            let k = OnbClock.ease(t)
            self.string.hang(zip(a, b).map { $0.to($1, k) }, resting: t >= 1)
            self.street.along.x = x0 + (x1 - x0) * k
            self.sky.dusk01 = d0 + (d1 - d0) * min(1, k)
        }
    }

    // MARK: Crossing into the app

    private var from: [OnbHang] = []
    func beginCrossing() { from = rests(at); set?.cords(false) }
    /// 0 on the street, 1 at Home, whose sheet and corners these are.
    func cross(_ k: CGFloat, sheet S: CGRect, corner: CGFloat) {
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * k }
        sky.shown = (CGRect(x: S.minX * k, y: S.minY * k, width: mix(bounds.width, S.width), height: mix(bounds.height, S.height)), mix(0, corner))
        let a = OnbSky.fit(bounds), b = OnbSky.fit(S)
        sky.picture = CGRect(x: mix(a.minX, b.minX), y: mix(a.minY, b.minY), width: mix(a.width, b.width), height: mix(a.height, b.height))
        sky.dusk01 = dusk(at) * (1 - k)
        sky.sunrise = k
        street.along = CGPoint(x: along(at) - 60 * k, y: plan.street * 1.1 * k)
        hold.alphaValue = 1 - min(1, k / 0.4)
        string.string { u in
            let x = -20 + (self.plan.W + 40) * u, X = S.minX - 4 + (S.width + 8) * u, Y = S.minY + 12 + 80 * u * (1 - u)
            return CGPoint(x: mix(x, X), y: mix(self.plan.sag(x), Y))
        }
        let n = from.count
        string.hang(from.enumerated().map { i, p in var h = OnbPlan.home(i, of: n, width: S.width); h.x += S.minX; h.y += S.minY; return p.to(h, k) }, resting: k <= 0 || k >= 1)
    }
    func endCrossing() {
        sky.shown = nil; sky.picture = nil; sky.sunrise = 0
        hold.alphaValue = 1
        set?.cords(true)
        place()
    }
    #if DEBUG
    var hangsForChecks: [OnbHang] { string.at }
    var statesForChecks: [LanternState] { string.lamps.map(\.state) }
    #endif
}

/// One piece with its cords. It moves as a whole.
@MainActor final class TourSet: NSView, MShut {
    let piece: TourPiece
    private let cords = TourCords()
    /// On its way out it takes no clicks.
    var isLeaving = false
    /// Not come yet: nor any keys.
    var isShut = false { didSet { alphaValue = isShut ? 0.001 : 1; setAccessibilityHidden(isShut); if isShut != oldValue { cursorsAgain() } } }
    init(_ p: TourPiece) {
        piece = p
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(cords)
        addSubview(p)
        cords.isHidden = !p.hangs
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override func hitTest(_ point: NSPoint) -> NSView? { isLeaving || isShut ? nil : super.hitTest(point) }
    func cords(_ on: Bool) { cords.alphaValue = on ? 1 : 0 }

    func lay(_ r: CGRect, _ plan: TourPlan) {
        cords.frame = bounds
        if piece.frame != r { piece.frame = r }
        piece.hang { plan.sag($0) }
        guard piece.hangs else { return }
        let a = r.minX + r.width * 0.12, b = r.maxX - r.width * 0.12
        cords.show([a, b].map { (CGPoint(x: $0, y: plan.sag($0)), CGPoint(x: $0, y: r.minY + 1)) }, knot: nil)
    }
}
