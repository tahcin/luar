import AppKit

// The layers the first run's scene is drawn on (OnboardingScene.swift says where they go). The drawings are the prototype's
// own, through scripts/export-art.mjs (strips.json: onb-street, onb-door, onb-sound); the lanterns are Lantern's, in the
// drawing made to be seen from close by. Everything is a still picture on a layer that is moved and faded; a lantern is
// drawn again only while it changes or when it has got to its size.

// MARK: - Moving

/// One clock for everything that moves together, from wherever it is. It runs only while something moves.
@MainActor final class OnbClock: NSObject {
    private weak var view: NSView?
    private var link: CADisplayLink?, timer: Timer?
    private struct Run { let from: CFTimeInterval, lasts: Double, each: (CGFloat) -> Void, end: (() -> Void)? }
    private var runs: [String: Run] = [:]
    init(_ view: NSView) { self.view = view }
    var isRunning: Bool { !runs.isEmpty }
    func isRunning(_ name: String) -> Bool { runs[name] != nil }

    /// `each` gets 0 to 1, not eased. A run of the same name before it ends where it is. When nothing may move, or nobody
    /// can see it, it is simply there.
    func run(_ name: String, _ seconds: Double, delay: Double = 0, _ each: @escaping (CGFloat) -> Void, end: (() -> Void)? = nil) {
        runs[name] = nil
        guard let view, MMotion.canAnimate(view), !Calm.on, seconds > 0 else { each(1); end?(); return }
        runs[name] = Run(from: CACurrentMediaTime() + delay, lasts: seconds * Self.slow, each: each, end: end)
        if delay == 0 { each(0) }
        start()
    }
    func stop(_ name: String) { runs[name] = nil; if runs.isEmpty { rest() } }
    func stopAll() { runs = [:]; rest() }
    /// `LUAR_SLOW=8`: to watch the movements.
    static let slow = ProcessInfo.processInfo.environment["LUAR_SLOW"].flatMap(Double.init) ?? 1

    private func start() {
        guard link == nil, timer == nil, let view else { return }
        if view.window?.screen != nil, view.window?.occlusionState.contains(.visible) == true {
            let l = view.displayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            link = l
        } else {
            let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }
    private func rest() { link?.invalidate(); link = nil; timer?.invalidate(); timer = nil }
    #if DEBUG
    /// The longest single step so far, in seconds.
    static var longest = 0.0
    #endif
    @objc private func tick() {
        let now = CACurrentMediaTime()
        #if DEBUG
        defer { Self.longest = max(Self.longest, CACurrentMediaTime() - now) }
        #endif
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (n, r) in runs {
            let t = (now - r.from) / r.lasts
            guard t >= 0 else { continue }
            if t >= 1 { runs[n] = nil; r.each(1); r.end?() } else { r.each(CGFloat(t)) }
        }
        CATransaction.commit()
        if runs.isEmpty { rest() }
    }

    /// The design's one curve, cubic-bezier(.2, .8, .2, 1).
    nonisolated static func ease(_ x: CGFloat) -> CGFloat {
        guard x > 0, x < 1 else { return min(1, max(0, x)) }
        var a: CGFloat = 0, b: CGFloat = 1, t = x
        for _ in 0..<20 { t = (a + b) / 2; let v = 3 * (1 - t) * t * 0.2 + t * t * t; if v < x { a = t } else { b = t } }
        return 3 * (1 - t) * (1 - t) * t * 0.8 + 3 * (1 - t) * t * t + t * t * t
    }
}

// MARK: - A view made of plain layers

/// Its layers are placed by hand, y going down. Off screen, where a picture is taken without a window server, `draw` paints
/// the same layers.
@MainActor class LayerCanvas: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.masksToBounds = false
        setAccessibilityElement(false)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { quietly { dress() } }
    /// Colours and pictures for the look and the screen it is on.
    func dress() {}
    var dark: Bool { effectiveAppearance.isDarkArt }
    var scale: CGFloat { window?.backingScaleFactor ?? 2 }
    var inks: ArtColours { .of(dark: dark) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsDisplay = true }
    func quietly(_ body: () -> Void) { CATransaction.begin(); CATransaction.setDisableActions(true); body(); CATransaction.commit() }

    override func draw(_ dirtyRect: NSRect) {
        quietly { dress() }
        guard let c = NSGraphicsContext.current?.cgContext, let layer else { return }
        for l in layer.sublayers ?? [] where !(l.delegate is NSView) { Self.paint(l, c) }
    }
    static func paint(_ l: CALayer, _ c: CGContext) {
        guard !l.isHidden, l.opacity > 0.003 else { return }
        c.saveGState()
        defer { c.restoreGState() }
        let b = l.bounds, ap = l.anchorPoint
        c.translateBy(x: l.position.x, y: l.position.y)
        c.concatenate(CATransform3DGetAffineTransform(l.transform))
        c.translateBy(x: -ap.x * b.width - b.minX, y: -ap.y * b.height - b.minY)
        let whole = l.opacity < 0.997
        if whole { c.setAlpha(CGFloat(l.opacity)); c.beginTransparencyLayer(auxiliaryInfo: nil) }
        defer { if whole { c.endTransparencyLayer() } }
        if l.masksToBounds { c.addPath(CGPath(roundedRect: b, cornerWidth: min(l.cornerRadius, b.width / 2), cornerHeight: min(l.cornerRadius, b.height / 2), transform: nil)); c.clip() }
        if let bg = l.backgroundColor {
            let k = min(l.cornerRadius, b.width / 2, b.height / 2)
            c.addPath(CGPath(roundedRect: b, cornerWidth: k, cornerHeight: k, transform: nil)); c.setFillColor(bg); c.fillPath()
        }
        if let g = l as? CAGradientLayer, let colours = g.colors as? [CGColor], let made = CGGradient(colorsSpace: ArtCanvas.space, colors: colours as CFArray, locations: g.locations?.map { CGFloat($0.doubleValue) }) {
            c.saveGState(); c.clip(to: b)
            c.drawLinearGradient(made, start: CGPoint(x: b.minX + g.startPoint.x * b.width, y: b.minY + g.startPoint.y * b.height), end: CGPoint(x: b.minX + g.endPoint.x * b.width, y: b.minY + g.endPoint.y * b.height), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            c.restoreGState()
        }
        if let i = ArtCanvas.image(on: l) { i.drawForPreview(in: b) }
        if let s = l as? CAShapeLayer, let p = s.path {
            if let f = s.fillColor { c.addPath(p); c.setFillColor(f); c.fillPath() }
            if let k = s.strokeColor { c.addPath(p); c.setStrokeColor(k); c.setLineWidth(s.lineWidth); c.setLineCap(s.lineCap == .round ? .round : .butt); c.strokePath() }
        }
        for s in l.sublayers ?? [] { paint(s, c) }
    }
}

// MARK: - A lantern that is moved and scaled

/// Hung by its handle: `x` is its middle, `y` its top, `z` its size. While it is lit there is bright paper behind the flame,
/// and at night light around it.
@MainActor final class OnbLamp {
    let layer = CALayer()
    private let near = CALayer(), far = CALayer(), paper = CALayer(), art = CALayer()
    private(set) var state: LanternState
    /// Between two states, while it changes.
    private(set) var numbers: LanternNumbers
    private struct Look: Equatable, Sendable { let numbers: LanternNumbers, size: CGFloat, dark: Bool, scale: CGFloat }
    /// What it shows, or will in a moment (`wish`).
    private var drawn: Look?, wish: Look?
    private var isPainting = false, turn = 0
    private(set) var size: CGFloat = 0
    /// How brightly its light shows, 0 to 1.
    private var lit: CGFloat

    init(_ s: LanternState) {
        state = s; numbers = s.numbers; lit = s == .working ? 1 : 0
        for l in [far, near, paper, art] { layer.addSublayer(l) }
    }

    func hang(x: CGFloat, y: CGFloat, z: CGFloat, alpha: CGFloat) {
        layer.position = CGPoint(x: x - z / 2, y: y - z * 0.03)
        layer.opacity = Float(alpha)
        size = z
        near.frame = CGRect(x: -0.1 * z, y: -0.05 * z, width: 1.2 * z, height: 1.2 * z); near.cornerRadius = near.frame.width / 2
        far.frame = CGRect(x: -0.25 * z, y: -0.2 * z, width: 1.5 * z, height: 1.5 * z); far.cornerRadius = far.frame.width / 2
        paper.frame = CGRect(x: 0.2 * z, y: 0.33 * z, width: 0.6 * z, height: 0.46 * z)
        let o = Lantern.outset(200), k = z / 200
        art.frame = CGRect(x: -o.left * k, y: -o.top * k, width: (200 + o.left + o.right) * k, height: (200 + o.top + o.bottom) * k)
    }

    /// It is about to grow to `z`: drawn for that once, instead of a little larger at every step.
    func prepare(for z: CGFloat, dark: Bool, scale: CGFloat, seen: Bool) {
        guard z > drawn?.size ?? 0 else { return }
        draw(z, dark: dark, scale: scale, seen: seen)
    }
    /// A large one takes most of a frame to draw. While it is seen that is done on another thread, always for how it stands
    /// by then: it shows what it had until the next picture is there, a frame later.
    private func draw(_ z: CGFloat, dark: Bool, scale: CGFloat, seen: Bool) {
        let l = Look(numbers: numbers, size: z, dark: dark, scale: scale)
        drawn = l
        guard seen, z >= Self.large, art.contents != nil else { wish = nil; turn += 1; art.contents = Self.picture(l); return }
        wish = l
        if !isPainting { paintNext() }
    }
    private static let large: CGFloat = 100, beside = DispatchQueue(label: "lantern", qos: .userInteractive)
    private func paintNext() {
        guard let l = wish else { isPainting = false; return }
        wish = nil; isPainting = true
        let mine = turn
        Self.beside.async { [weak self] in
            let s = Self.picture(l)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.turn == mine { CATransaction.begin(); CATransaction.setDisableActions(true); self.art.contents = s; CATransaction.commit() }
                    self.paintNext()
                }
            }
        }
    }
    /// Draws it for its size when that, its state or the look is another than before. `resting` false: it is on its way,
    /// and what was drawn does, as long as it isn't made much larger.
    /// `seen`: it is on a screen now.
    func paint(dark: Bool, scale: CGFloat, resting: Bool = true, seen: Bool = false) {
        let p = ArtColours.of(dark: dark)
        for l in [near, far] { l.backgroundColor = dark ? p.ink.copy(alpha: 0.04) : nil; l.opacity = Float(lit) }
        if paper.contents == nil, !dark { paper.contents = Self.oval(p.sheet) }
        paper.isHidden = dark
        paper.opacity = Float(lit)
        if let d = drawn, d.numbers == numbers, d.dark == dark, d.scale == scale, d.size == size || !resting && d.size >= size { return }
        guard size > 1 else { return }
        draw(resting ? size : max(size, drawn?.size ?? 0), dark: dark, scale: scale, seen: seen)
    }
    private static func oval(_ c: CGColor) -> CGImage? { ArtCanvas.image(CGSize(width: 120, height: 92), scale: 2) { $0.setFillColor(c); $0.fillEllipse(in: CGRect(x: 0, y: 0, width: 120, height: 92)) } }

    /// The outset is the one of a lantern of 200, scaled: the frame above is worked out from it too.
    private nonisolated static func picture(_ l: Look) -> IOSurface? {
        let c = ArtColours.of(dark: l.dark), o = Lantern.outset(200), k = l.size / 200
        return ArtCanvas.surface(CGSize(width: (200 + o.left + o.right) * k, height: (200 + o.top + o.bottom) * k), scale: l.scale) { g in
            g.translateBy(x: o.left * k, y: o.top * k)
            g.scaleBy(x: l.size / 16, y: l.size / 16)
            Lantern.paint(l.numbers, .xl, Lantern.Paint(ink: c.ink, needs: c.needs, halo: c.needsSoft, hung: true), g)
        }
    }

    // MARK: Its state

    private var change: LanternChange?
    /// Into a state from what it shows now. `redraw` after every step.
    func set(_ s: LanternState, _ clock: OnbClock, _ name: String, redraw: @escaping (_ resting: Bool) -> Void) {
        guard s != state || flame != nil else { return }
        let was = state
        flame = nil
        state = s
        go(LanternChange(from: numbers, to: s.numbers, began: 0, lasts: s.arrives, tilt: s == .needs ? (0, 0.32, 15, numbers.tilt) : s == .stopped ? (0, 0.28, -7, numbers.tilt) : nil,
                         smoke: s == .done && was != .seen ? 0.09 : nil), lit: s == .working ? 1 : 0, clock, name, redraw)
    }
    /// As it stands, without a change on the way.
    func stand(catching f: CGFloat) { flame = f; state = .idle; numbers = .catching(f); lit = 0 }
    /// A flame that is catching, from 0 to 1.
    private(set) var flame: CGFloat?
    func catching(_ f: CGFloat, _ clock: OnbClock, _ name: String, redraw: @escaping (_ resting: Bool) -> Void) {
        guard flame != f else { return }
        flame = f; state = .idle
        go(LanternChange(from: numbers, to: .catching(f), began: 0, lasts: 0.32), lit: 0, clock, name, redraw)
    }
    private func go(_ c: LanternChange, lit to: CGFloat, _ clock: OnbClock, _ name: String, _ redraw: @escaping (Bool) -> Void) {
        let from = lit, lasts = c.ends
        clock.run(name, lasts, { [weak self] t in
            guard let self else { return }
            self.numbers = t >= 1 ? c.to : c.numbers(at: Double(t) * lasts)
            self.lit = from + (to - from) * min(1, OnbClock.ease(t))
            redraw(t >= 1)
        })
    }
}

// MARK: - The sky

/// Home's own hills under a dusk that is taken away step by step. The sun stays behind the first hill until the app
/// arrives. All of it can be drawn in from the window's edges to the sheet's.
@MainActor final class OnbSky: LayerCanvas {
    private let ground = CALayer(), hills = CALayer(), back = CALayer(), sun = CALayer(), ridges = CALayer(), veil = CAGradientLayer(), dusk = CAGradientLayer()
    private var painted: Bool?, wanted: Bool?
    /// How much of the dusk is left, 1 to 0.
    var dusk01: CGFloat = 1 { didSet { dusk.opacity = Float(dusk01) } }
    /// 0: down behind the hill. 1: where Home has it.
    var sunrise: CGFloat = 0 { didSet { put() } }
    /// What of it shows, with its corners. nil: all of the window.
    var shown: (rect: CGRect, corner: CGFloat)? { didSet { put() } }
    /// Where the picture of 1600 by 1000 lies; the window's own fit when nil.
    var picture: CGRect? { didSet { put() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        ground.masksToBounds = true
        for l in [back, sun, ridges, veil] { hills.addSublayer(l) }
        for l in [hills, dusk] { ground.addSublayer(l) }
        layer?.addSublayer(ground)
        dusk.startPoint = CGPoint(x: 0.5, y: 0); dusk.endPoint = CGPoint(x: 0.5, y: 1)
        veil.startPoint = CGPoint(x: 0.5, y: 1); veil.endPoint = CGPoint(x: 0.5, y: 0.28)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    static func fit(_ z: CGRect) -> CGRect {
        let k = max(z.width / Hills.size.width, z.height / Hills.size.height), w = Hills.size.width * k, h = Hills.size.height * k
        return CGRect(x: z.midX - w / 2, y: z.midY - h / 2, width: w, height: h)
    }
    override func layout() { super.layout(); quietly(put) }
    private func put() {
        let all = shown?.rect ?? bounds, p = picture ?? Self.fit(bounds), k = p.width / Hills.size.width
        ground.frame = all; ground.cornerRadius = shown?.corner ?? 0
        dusk.frame = ground.bounds
        hills.frame = p.offsetBy(dx: -all.minX, dy: -all.minY)
        for l in [back, ridges, veil] as [CALayer] { l.frame = hills.bounds }
        let s = Hills.sun
        sun.frame = CGRect(x: s.minX * k, y: (s.minY + 150 * (1 - sunrise)) * k, width: s.width * k, height: s.height * k)
        sun.cornerRadius = sun.frame.width / 2
    }
    override func dress() {
        let p = inks
        ground.backgroundColor = p.sheet
        back.backgroundColor = p.hillSky
        sun.backgroundColor = p.hillSun
        sun.isHidden = dark
        veil.colors = [p.sheet.copy(alpha: 1 - p.hillShow)!, p.sheet]
        veil.isHidden = dark
        dusk.colors = dark ? [p.desk, p.desk] : [Self.mix(p.desk2, p.ink4, 0.88), Self.mix(p.desk2, p.ink4, 0.40)]
        dusk.opacity = Float(dusk01)
        guard painted != dark, wanted != dark else { return }
        let now = dark
        wanted = now
        if MMotion.canAnimate(self) || window?.occlusionState.contains(.visible) == true {
            Hills.paint(dark: now, sun: false) { [weak self] i in self?.got(i, now) }
        } else { got(Hills.image(dark: now, sun: false), now) }
    }
    private func got(_ i: Any?, _ d: Bool) { guard wanted == d else { return }; painted = d; wanted = nil; quietly { ridges.contents = i } }
    /// `color-mix(in srgb, a k, b)`.
    nonisolated static func mix(_ a: CGColor, _ b: CGColor, _ k: CGFloat) -> CGColor {
        let x = a.converted(to: ArtCanvas.space, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1], y = b.converted(to: ArtCanvas.space, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        return CGColor(srgbRed: x[0] * k + y[0] * (1 - k), green: x[1] * k + y[1] * (1 - k), blue: x[2] * k + y[2] * (1 - k), alpha: 1)
    }
}

// MARK: - The street

/// One long row of houses along the window's foot. Their windows go on one after another.
@MainActor final class OnbStreet: LayerCanvas {
    nonisolated static let size = CGSize(width: 2600, height: 190)
    private let street = CALayer(), houses = CALayer()
    private var lamps: [CALayer] = []
    private struct Look: Equatable, Sendable { let high: CGFloat, dark: Bool, scale: CGFloat }
    private struct Painted: @unchecked Sendable { let ground: IOSurface?, houses: [(frame: CGRect, light: IOSurface?)] }
    /// What it is to show, and what it shows.
    private var drawn: Look?, shown: Look?
    /// How far it has been walked along, and down out of sight.
    var along: CGPoint = .zero { didSet { put() } }
    var high: CGFloat = 190 { didSet { if high != oldValue { needsDisplay = true; put() } } }
    private(set) var lit: Set<Int> = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.addSublayer(street)
        street.addSublayer(houses)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    private var k: CGFloat { high / Self.size.height }
    private func put() {
        // on whole pixels at rest, or its thin lines blur
        street.frame = CGRect(x: (along.x * scale).rounded() / scale, y: bounds.height - high + along.y, width: Self.size.width * k, height: high)
    }
    override func layout() { super.layout(); quietly(put) }
    override func dress() {
        put()
        let l = Look(high: high, dark: dark, scale: scale), had = drawn
        guard l != had else { return }
        drawn = l
        // it is five windows long: painted beside when somebody waits for the page (light and dark change in one step)
        guard MMotion.canAnimate(self), had == nil || had?.dark == l.dark else { shown = l; got(Self.paint(l), first: false); return }
        if !isPainting { paintBeside(l) }
    }
    private var isPainting = false
    /// One at a time: while a window is pulled larger only the last height counts.
    private func paintBeside(_ l: Look) {
        isPainting = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let p = Self.paint(l)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isPainting = false
                    guard let now = self.drawn, now != self.shown else { return }   // light or dark meanwhile: that is there already
                    if now == l { self.shown = l; self.quietly { self.got(p, first: self.street.contents == nil) } } else { self.paintBeside(now) }
                }
            }
        }
    }
    private nonisolated static func paint(_ l: Look) -> Painted {
        guard let s = Strip.named("onb-street") else { return Painted(ground: nil, houses: []) }
        let k = l.high / size.height, z = CGSize(width: size.width * k, height: l.high)
        let ground = ArtCanvas.surface(z, scale: l.scale) { c in s.only { _, o in !o.when.contains("house") }.paint(in: CGRect(origin: .zero, size: z), ArtMoment(), dark: l.dark, c) }
        let n = (s.picture.ops.compactMap { $0.when.contains("house") ? $0.at : nil }.max() ?? -1) + 1
        return Painted(ground: ground, houses: (0..<n).map { i in
            let mine = s.only { _, o in o.when.contains("house") && o.at == i }, r = mine.reach.insetBy(dx: -3, dy: -3)
            let f = CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k).integral
            return (f, ArtCanvas.surface(f.size, scale: l.scale) { c in c.translateBy(x: -f.minX, y: -f.minY); mine.paint(in: CGRect(origin: .zero, size: z), ArtMoment(), dark: l.dark, c) })
        })
    }
    private func got(_ p: Painted, first: Bool) {
        street.contents = p.ground
        lamps.forEach { $0.removeFromSuperlayer() }
        lamps = p.houses.enumerated().map { i, h in
            let l = CALayer()
            l.frame = h.frame
            l.contents = h.light
            l.opacity = lit.contains(i) ? 1 : 0
            houses.addSublayer(l)
            return l
        }
        if first { MMotion.run(street, "opacity", from: 0, to: 1, duration: DT.Motion.slow, key: "street.comes") }
    }
    /// `part` of the houses have their light on, 0 to 1.
    func light(_ part: CGFloat, animated: Bool) {
        let n = lamps.isEmpty ? 18 : lamps.count, count = Int((CGFloat(n) * part).rounded())
        let now = Set((0..<n).filter { $0 * 7 % n < count }), moves = animated && MMotion.canAnimate(self) && !Calm.on
        for (i, l) in lamps.enumerated() where now.contains(i) != lit.contains(i) {
            let on = now.contains(i), was = l.presentation()?.opacity ?? l.opacity
            quietly { l.opacity = on ? 1 : 0 }
            guard moves else { continue }
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = was; a.toValue = on ? 1 : 0; a.duration = DT.Motion.slide
            a.beginTime = CACurrentMediaTime() + Double(i * 7 % n % 5) * 0.07
            a.fillMode = .backwards
            a.timingFunction = DT.Motion.standard
            l.add(a, forKey: "house")
        }
        lit = now
        guard moves else { return }
        // Core Animation takes a finished one away only when something else changes; at rest nothing is left here
        lights += 1
        let mine = lights
        DispatchQueue.main.asyncAfter(deadline: .now() + 4 * 0.07 + DT.Motion.slide + 0.05) { [weak self] in
            MainActor.assumeIsolated { if let self, self.lights == mine { self.lamps.forEach { $0.removeAnimation(forKey: "house") } } }
        }
    }
    private var lights = 0
}

// MARK: - The door

/// The front door, 640 by 600, close by: shut and dark until a login has come in; then the light goes on, it slides open,
/// and a pair of sandals stands there for every login.
@MainActor final class OnbDoor: LayerCanvas {
    static let size = CGSize(width: 640, height: 600)
    private let before = CALayer(), door = CALayer(), after = CALayer()
    var logins: Int { didSet { if logins != oldValue { move() } } }
    var crest: String { didSet { if crest != oldValue { drawn = nil; needsDisplay = true } } }
    private var drawn: (CGFloat, Bool, CGFloat, Bool)?

    init(logins: Int, crest: String) {
        self.logins = logins; self.crest = crest
        super.init(frame: .zero)
        for l in [before, door, after] { layer?.addSublayer(l) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    private var isOpen: Bool { logins > 0 }
    private var k: CGFloat { bounds.width / Self.size.width }
    private var slide: CGFloat { isOpen ? 199 * k : 0 }
    private var doorAt = CGRect.zero

    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { needsDisplay = true } }
    override func dress() {
        guard bounds.width > 1, drawn.map({ $0 != (bounds.width, dark, scale, isOpen) }) ?? true, let s = Strip.named("onb-door-\(min(5, max(0, logins)))") else { return }
        drawn = (bounds.width, dark, scale, isOpen)
        // The house runs off to the right: drawn past its frame, for as much of the window as there is.
        let first = s.picture.ops.firstIndex { $0.when.contains("slide") } ?? 0, last = s.picture.ops.lastIndex { $0.when.contains("slide") } ?? 0
        var now = ArtMoment(); now.lit = isOpen; now.crest = crest
        let wide = CGRect(x: -26 * k, y: 0, width: (900 + 26) * k, height: Self.size.height * k).integral
        func picture(_ piece: Strip, _ f: CGRect) -> IOSurface? {
            ArtCanvas.surface(f.size, scale: scale) { c in c.translateBy(x: -f.minX, y: -f.minY); piece.paint(in: CGRect(origin: .zero, size: CGSize(width: Self.size.width * k, height: Self.size.height * k)), now, dark: dark, c) }
        }
        before.frame = wide; before.contents = picture(s.only { i, _ in i < first }, wide)
        after.frame = wide; after.contents = picture(s.only { i, _ in i > last }, wide)
        let mine = s.only { i, _ in i >= first && i <= last }, r = mine.reach.insetBy(dx: -3, dy: -3)
        doorAt = CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k).integral
        door.contents = picture(mine, doorAt)
        door.frame = doorAt.offsetBy(dx: slide, dy: 0)
    }
    /// The login came in, or went.
    private func move() {
        let from = [before, door, after].map { ($0, $0.contents, $0.position.x) }
        drawn = nil
        quietly { dress() }
        guard MMotion.canAnimate(self), !Calm.on else { return }
        for (l, was, x) in from {
            let f = CABasicAnimation(keyPath: "contents"); f.fromValue = was; f.duration = DT.Motion.slow
            l.add(f, forKey: "door.light")
            if x != l.position.x { MMotion.run(l, "position.x", from: Double(x), to: Double(l.position.x), duration: DT.Motion.slow, key: "door.slide") }
        }
    }
}

/// A still drawing of strips.json in a frame of its own shape.
@MainActor final class OnbStill: LayerCanvas {
    private let art = CALayer(), name: String
    private var drawn: (CGSize, Bool, CGFloat)?
    init(_ name: String) { self.name = name; super.init(frame: .zero); layer?.addSublayer(art) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { needsDisplay = true } }
    override func dress() {
        guard bounds.width > 1, drawn.map({ $0 != (bounds.size, dark, scale) }) ?? true, let s = Strip.named(name) else { return }
        drawn = (bounds.size, dark, scale)
        art.frame = bounds
        art.contents = ArtCanvas.surface(bounds.size, scale: scale) { s.paint(in: CGRect(origin: .zero, size: bounds.size), ArtMoment(), dark: dark, $0) }
    }
}
