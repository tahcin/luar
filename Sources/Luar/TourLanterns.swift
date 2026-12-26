import AppKit

// The first stop: four sessions' lanterns hang from the string, large, each in its state, and under one of them a slip of
// paper that says what it is about. Under the orange one stands Claude's question, as in its session: Yes makes it go on, and
// then it has finished.

@MainActor final class TourLanterns: NSView, TourPiece {
    private struct Lamp { let key: String; var state: LanternState; let title: String; var line: String, says: String; var question: [TourLine] = [], button: String? }
    private var data: [Lamp] = [
        Lamp(key: "queue", state: .working, title: "Queue uploads while offline", line: "Harbor, 2m. Writing the retry timing", says: "Claude works. There is nothing for you to do."),
        Lamp(key: "calendar", state: .needs, title: "Fix the flaky calendar test", line: "Harbor, 3m. Wants to run the tests", says: "", question: TourText.question),
        Lamp(key: "csv", state: .done, title: "Export statements as CSV", line: "Ledger, 6m. Edited 4 files", says: "It has finished. Read it when you like."),
        Lamp(key: "photos", state: .stopped, title: "Photos over 20 MB never sync", line: "Fieldnotes, 18m. The connection was lost", says: "Torn: it stopped, and waits for you as well.", button: "Try again"),
    ]
    private var lamps: [TourLamp] = []
    private let slip = TourSlip(), cords = TourCords()
    private var chosen = 1
    private var sag: (CGFloat) -> CGFloat = { _ in 0 }
    private var pending: [DispatchWorkItem] = []
    var onChange: (() -> Void)?
    var hangs: Bool { false }
    var isCalm: Bool { !data.contains { $0.state == .needs || $0.state == .stopped } }
    /// How they hang, the string's rhythm: no two at one height.
    private static let drop: [CGFloat] = [0.30, 0.78, 0.12, 0.52]

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(cords)
        for (i, d) in data.enumerated() {
            let l = TourLamp(d.state)
            l.onClick = { [weak self] in self?.choose(i) }
            lamps.append(l)
            addSubview(l)
        }
        slip.onButton = { [weak self] in if let self { self.goOn(self.chosen) } }
        slip.onAnswer = { [weak self] a in if let self { self.goOn(self.chosen, yes: a == .yes) } }
        addSubview(slip)
        fill()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Four sessions as lanterns")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    func wants(_ room: CGSize) -> CGSize { CGSize(width: min(room.width, 1040), height: min(room.height, 720)) }
    func hang(from string: @escaping (CGFloat) -> CGFloat) { sag = string; place() }
    func stand(at s: TourStop, animated: Bool) {}

    // MARK: Where they hang

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
    override func setFrameOrigin(_ p: NSPoint) { super.setFrameOrigin(p); place() }
    private func place() {
        let W = bounds.width, H = bounds.height
        guard W > 60, H > 60 else { return }
        cords.frame = bounds
        let step = W / 4, low = H < 420, slipHigh = slip.height(slipWidth), z = min(step * 0.72, (H - slipHigh) * (low ? 0.42 : 0.46), 168).rounded(), room = max(0, H - slipHigh - 24 - z - TourLamp.word - (low ? 8 : 28))
        var strings: [(CGPoint, CGPoint)] = []
        for (i, l) in lamps.enumerated() {
            let x = (step * (CGFloat(i) + 0.5)).rounded(), y = (Self.drop[i] * min(room, 150)).rounded()
            l.size = z
            l.frame = NSRect(x: (x - step / 2 + 4).rounded(), y: y, width: (step - 8).rounded(), height: z + TourLamp.word)
            strings.append((CGPoint(x: x, y: sag(frame.minX + x) - frame.minY), CGPoint(x: x, y: y + z * 0.03)))
        }
        // the slip on its own thread, under the one it is about
        let l = lamps[chosen], h = slipHigh, x = max(0, min(l.frame.midX - slipWidth * 0.32, W - slipWidth))
        // under every word it would lie on, not only its own
        let under = lamps.filter { $0.frame.midX + z / 2 > x && $0.frame.midX - z / 2 < x + slipWidth }.map(\.frame.maxY).max() ?? l.frame.maxY
        let y = min(H - h, under + (low ? 10 : 24))
        slip.frame = NSRect(x: x.rounded(), y: y.rounded(), width: slipWidth, height: h)
        strings.append((CGPoint(x: l.frame.midX, y: l.frame.maxY + 2), CGPoint(x: l.frame.midX, y: y + 7)))
        cords.show(strings, knot: CGPoint(x: l.frame.midX, y: y + 7))
    }
    private var slipWidth: CGFloat { min(348, bounds.width) }

    // MARK: What happens

    private func fill() {
        let d = data[chosen]
        for (i, l) in lamps.enumerated() {
            l.show(data[i].state, title: data[i].title, chosen: i == chosen)
        }
        slip.show(title: d.title, line: d.line, says: d.says, question: d.question, button: d.button)
    }
    private func choose(_ i: Int) {
        guard i != chosen else { return }
        let was = slip.frame
        chosen = i
        fill(); place()
        guard MMotion.canAnimate(slip) else { return }
        // it is taken off one thread and hung on the other
        if Calm.on { MMotion.appear(slip, duration: DT.Motion.quick) } else { MMotion.arriveFrom(slip, dx: was.minX - slip.frame.minX, dy: was.minY - slip.frame.minY, duration: DT.Motion.make) }
        MMotion.appear(cords, duration: DT.Motion.make)
        slip.freshen()
    }
    private func goOn(_ i: Int, yes: Bool = true) {
        guard data[i].state == .needs || data[i].state == .stopped else { return }
        data[i].button = nil
        data[i].question = []
        data[i].state = .working
        data[i].line = data[i].key == "calendar" ? yes ? "Harbor, now. Running the tests" : "Harbor, now. Looking for another way" : "Fieldnotes, now. Sending the photos again"
        data[i].says = "It goes on. You can leave it alone now."
        fill(); place()
        if MMotion.canAnimate(slip) { slip.freshen() }
        onChange?()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated {
            guard let self else { return }
            self.data[i].state = .done
            self.data[i].line = self.data[i].key == "calendar" ? "Harbor, now. All 38 tests pass" : "Fieldnotes, now. All 12 photos are up"
            self.data[i].says = "It has finished. Read it when you like."
            self.fill(); self.place()
            if self.chosen == i, MMotion.canAnimate(self.slip) { self.slip.freshen() }
            self.onChange?()
        } }
        pending.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4 * OnbClock.slow, execute: w)
    }
    func run(_ c: Commands.ID) -> Bool {
        switch c {
        case .nextWaiting: if let i = data.indices.first(where: { ($0 != chosen) && (data[$0].state == .needs || data[$0].state == .stopped) }) ?? data.indices.first(where: { data[$0].state == .needs || data[$0].state == .stopped }) { choose(i) } else { NSSound.beep() }
        default: return false
        }
        return true
    }
    func typed(_ c: String) -> Bool {
        guard c == "1" || c == "2", !data[chosen].question.isEmpty else { return false }
        goOn(chosen, yes: c == "1")
        return true
    }
    var stops: [NSView] { lamps + slip.stops }
    /// The button of the torn one.
    func press() { goOn(chosen) }
    func close() { pending.forEach { $0.cancel() } }
    /// For checks.
    var question: TourScreen { slip.ask }
    var states: [LanternState] { data.map(\.state) }
}

/// A lantern with its state's word under it. Pressing it hangs the slip there.
@MainActor final class TourLamp: MInteractiveView {
    static let word: CGFloat = 30
    var size: CGFloat = 0 { didSet { if size != oldValue { remake() } } }
    private var lantern: LanternView?, state: LanternState, chosen = false
    private let words = MWords("", font: DT.font(.headline, .semibold), align: .center)

    init(_ s: LanternState) {
        state = s
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(words)
        words.setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var clipsToBounds: Bool { get { false } set {} }
    private func remake() {
        lantern?.removeFromSuperview()
        let l = LanternView(state, size: size, hung: true)
        l.setAccessibilityElement(false)
        addSubview(l)
        lantern = l
        needsLayout = true
    }
    func show(_ s: LanternState, title: String, chosen on: Bool) {
        if s != state { state = s; lantern?.set(s); if MMotion.canAnimate(words) { MMotion.crossfade(words) } }
        chosen = on
        words.text = s == .done ? "Finished" : s.words
        words.font = DT.font(size < 90 ? .body : .headline, on ? .semibold : .regular)
        words.color = on || isHovered ? DT.ink : DT.ink2
        accessibilityText = "\(title), \(words.text)"
        isSelected = on
        needsLayout = true
    }
    override func hoverChanged() { super.hoverChanged(); words.color = chosen || isHovered ? DT.ink : DT.ink2; if isHovered { lantern?.nudge() } }
    override func layout() {
        super.layout()
        lantern?.frame = NSRect(x: ((bounds.width - size) / 2).rounded(), y: 0, width: size, height: size)
        words.frame = NSRect(x: 0, y: size + 8, width: bounds.width, height: 20)
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// The cords and the thread. Drawn, so that a picture has them.
@MainActor final class TourCords: NSView {
    private var lines: [(CGPoint, CGPoint)] = [], knot: CGPoint?
    init() { super.init(frame: .zero); wantsLayer = true; layer?.masksToBounds = false }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private let shape = CAShapeLayer(), dot = CAShapeLayer()
    func show(_ l: [(CGPoint, CGPoint)], knot k: CGPoint?) { lines = l; knot = k; needsDisplay = true; paint() }
    private func paint() {
        guard let layer else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if shape.superlayer == nil { layer.addSublayer(shape); layer.addSublayer(dot); shape.fillColor = nil; shape.lineWidth = 1.5 }
        let p = CGMutablePath(), ink = ArtColours.of(dark: effectiveAppearance.isDarkArt).ink
        for (a, b) in lines { p.move(to: a); p.addLine(to: b) }
        shape.path = p; shape.strokeColor = ink
        dot.path = knot.map { CGPath(ellipseIn: CGRect(x: $0.x - 3.5, y: $0.y - 3.5, width: 7, height: 7), transform: nil) }
        dot.fillColor = ink
        // on screen the layers show; a picture without a window server is painted
        let live = MOverlayPaint.usesLayers(window)
        shape.isHidden = !live; dot.isHidden = !live
        CATransaction.commit()
    }
    override func layout() { super.layout(); paint() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); paint() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); paint(); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        guard !MOverlayPaint.usesLayers(window), let c = NSGraphicsContext.current?.cgContext else { return }
        let ink = ArtColours.of(dark: effectiveAppearance.isDarkArt).ink
        c.setStrokeColor(ink); c.setLineWidth(1.5)
        for (a, b) in lines { c.move(to: a); c.addLine(to: b) }
        c.strokePath()
        if let knot { c.setFillColor(ink); c.fillEllipse(in: CGRect(x: knot.x - 3.5, y: knot.y - 3.5, width: 7, height: 7)) }
    }
}

/// What a lantern is about: the session, how it stands, Claude’s question, or one button.
@MainActor final class TourSlip: NSView, MGrounded {
    var ground: Ground? { .paper }
    var onButton: (() -> Void)?
    var onAnswer: ((TourLine.Act) -> Void)?
    private let back = PaperBack(lift: .floating, radius: DT.Radius.card)
    private let title = MWords("", font: DT.font(.headline, .semibold)), line = MWords("", font: DT.font(.body), color: DT.ink2), says = MWords("", font: DT.font(.body), color: DT.ink2)
    /// Claude's question, as it stands in the terminal.
    let ask = TourScreen(inset: 0)
    private var button: MButton?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for v in [back, title, line, says, ask] as [NSView] { addSubview(v) }
        ask.onAct = { [weak self] a in self?.onAnswer?(a) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    var stops: [NSView] { [button].compactMap { $0 } }

    func show(title t: String, line l: String, says s: String, question q: [TourLine], button b: String?) {
        title.text = t; line.text = l; says.text = s
        ask.lines = q; ask.isHidden = q.isEmpty
        if b != button?.title {
            button?.removeFromSuperview()
            button = b.map { n in MButton(n, style: .primary) { [weak self] in self?.onButton?() } }
            if let button { addSubview(button) }
        }
        needsLayout = true
    }
    func freshen() { for v in [title, line, says, ask, button].compactMap({ $0 }) { MMotion.appear(v, duration: DT.Motion.slide) } }

    private func lay(_ w: CGFloat, _ put: Bool) -> CGFloat {
        let s = DT.Space.s16, inner = w - s * 2
        var y: CGFloat = 18
        func at(_ v: NSView, _ h: CGFloat, _ gap: CGFloat) { y += gap; if put { v.frame = NSRect(x: s, y: y, width: inner, height: h) }; y += h }
        at(title, title.size(within: inner).height, 0)
        at(line, line.size(within: inner).height, 2)
        if !ask.lines.isEmpty { at(ask, ask.height(within: inner), DT.Space.s12) }
        if put { says.isHidden = says.text.isEmpty }
        if !says.text.isEmpty { at(says, says.size(within: inner).height, DT.Space.s8) }
        if let button { let z = button.intrinsicContentSize; y += DT.Space.s12; if put { button.frame = NSRect(x: s, y: y, width: z.width, height: z.height) }; y += z.height }
        return y + s
    }
    func height(_ w: CGFloat) -> CGFloat { lay(w, false) }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() { super.layout(); back.frame = bounds; _ = lay(bounds.width, true) }
}
