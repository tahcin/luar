import AppKit

// The first Home (onboarding.js `homeWords`, `hangHome`, `lift`): Home as it always is, with the row of lanterns over it, a
// first message already written, and one line that says what is still missing. It is there until a session is started; the
// last lantern then goes down to that session's row and lights on the way.

@MainActor final class OnbHome {
    private(set) static var current: OnbHome?

    private(set) var run: OnbRun
    let world: OnbWorld
    weak var page: HomePage?
    let string = OnbHomeString()
    /// Whether the lanterns are over Home yet, or still on their way there.
    var hangs = false { didSet { string.isHidden = !hangs } }
    /// Back to the step before, or to the one that is missing.
    var onBack: ((OnbRun) -> Void)?
    /// The first message went off, or another session was started.
    var onEnd: ((_ sent: Bool) -> Void)?

    /// The row over Home: the set-up's steps, or the tour's stops.
    let lanterns: [LanternState]
    let isTour: Bool
    /// What the person had written on Home before.
    var before = ""

    init(_ run: OnbRun, world: OnbWorld, lanterns: [LanternState]? = nil) {
        self.run = run; self.world = world
        isTour = lanterns != nil
        self.lanterns = lanterns ?? run.steps.map { run.lit.contains($0) ? .working : .idle }
        string.show(self.lanterns)
        string.isHidden = true
        Self.current = self
    }

    // MARK: What Home says

    private var isBlank: Bool { run.picked.first?.fresh ?? false }
    var text: String { isBlank ? "Make a small web page that says hello" : "Look around and tell me what this project does" }
    var ideas: [PageIdea] {
        isBlank ? [.init(icon: "p-book", text: "Write a readme with three ideas for this folder"), .init(icon: "p-chat", text: "Explain what you can do here")]
            : [.init(icon: "p-chat", text: "Explain how to start it"), .init(icon: "p-flask", text: "Show me the part that is hardest to understand"), .init(icon: "p-book", text: "Suggest one small improvement, and wait for my answer")]
    }
    /// What is still missing before anything can be sent, and the step that brings it.
    func missing(project: Bool) -> (words: String, link: String, step: OnbStep)? {
        if run.again || run.returning { return nil }
        if run.facts.claude == nil { return ("Claude Code isn’t installed yet.", "Install it", .claude) }
        if run.facts.logins.isEmpty { return ("You aren’t logged in yet.", "Log in", .account) }
        return project ? nil : ("Claude works in a folder, and none is chosen yet.", "Choose one", .projects)
    }
    func saying(project: Bool) -> [PageSentence.Piece] {
        if let m = missing(project: project) { return [.text(m.words + " "), .link(m.link, "fix")] }
        let dark = run.steps.filter { !run.lit.contains($0) }.count
        return [.text(dark < 2 ? "One lantern is left. It lights when you send your first message." : "The last lantern lights when you send your first message.")]
    }
    var foot: [PageSentence.Piece] {
        if run.again || run.returning { return [] }
        let n = run.pick.taken.reduce(0) { $0 + $1.sessions.count }
        return [.text((n > 1 ? "Your \(n) earlier sessions stand with their projects. " : "") + "New here? "), .link("See what \(AppName.shown) can do", "tour"), .text(", two minutes. Something to change? "), .link("Go back", "back")]
    }

    // MARK: Leaving it

    /// Nobody is logged in yet.
    var hasNobody: Bool { !run.again && !run.returning && run.facts.logins.isEmpty }
    func logIn() { go(to: .account) }
    func back() { go(to: run.again || run.returning ? .welcome : nil) }
    func fix(project: Bool) { if let m = missing(project: project) { go(to: m.step) } }
    private func go(to s: OnbStep?) {
        var r = run
        if let s { r.show(s); r.at = r.steps.firstIndex(of: s) ?? 0 } else { r.at = max(0, r.steps.count - 2) }
        // how that step stands is looked at anew
        r.claude = r.facts.claude == nil ? .ready : .done
        r.account = r.facts.logins.isEmpty ? .none : .done
        r.projects = .list
        r.hasRun = false
        hangs = false
        onBack?(r)
    }
    /// It is over: Home is Home.
    func end(sent: Bool = false) {
        guard Self.current === self else { return }
        Self.current = nil
        // what stands there by itself goes with it; what the person wrote stays
        if !sent, let b = page?.box, b.box.words == text || ideas.contains(where: { $0.text == b.box.words }) { b.replace(before) }
        string.removeFromSuperview()
        page?.firstIsOver()
        onEnd?(sent)
    }

    // MARK: The last lantern

    /// The first message is on its way. Taken while Home is still on screen; called once the session has its row.
    func lift() -> ((LanternView?) -> Void)? {
        guard hangs, let w = string.window, let root = w.contentView, MMotion.canAnimate(string), !Calm.on else { return nil }
        let sky = OnbLift(frame: root.bounds), from = root.convert(string.bounds, from: string)
        sky.take(lanterns, at: from, in: root)
        return { target in sky.go(to: target, in: root) }
    }
}

/// All the lanterns of the set-up in one row, on a string right under the sheet's edge.
@MainActor final class OnbHomeString: LayerCanvas {
    private let view = OnbStringView()
    /// The string ends where the paper does, cut straight: 12 down, where it meets the edges, the round corner takes half a point.
    override init(frame: NSRect) { super.init(frame: frame); addSubview(view); (view.thread as? CAShapeLayer)?.lineCap = .butt }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func show(_ s: [LanternState]) { view.show(s); needsLayout = true }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        view.frame = bounds
        let w = bounds.width, n = view.lamps.count
        guard w > 1 else { return }
        quietly {
            view.string { u in let x = 0.5 + (w - 1) * u; return CGPoint(x: x, y: OnbPlan.homeString(min(w, max(0, x)), width: w)) }
            view.hang((0..<n).map { OnbPlan.home($0, of: n, width: w) }, resting: true)
        }
    }
}

/// The row over the window for the half second in which the last lantern leaves it.
@MainActor private final class OnbLift: LayerCanvas, MStacked {
    var level: OverlayLevel { .toasts }
    private let row = OnbStringView()
    private var from: [OnbHang] = []
    private lazy var clock = OnbClock(self)

    func take(_ lanterns: [LanternState], at r: CGRect, in root: NSView) {
        autoresizingMask = [.width, .height]
        addSubview(row)
        row.frame = bounds
        root.stack(self)
        let top = root.isFlipped ? r.minY : bounds.height - r.maxY, n = lanterns.count
        row.show(lanterns)
        from = (0..<n).map { i in var h = OnbPlan.home(i, of: n, width: r.width); h.x += r.minX; h.y += top; return h }
        row.string { u in let x = 2 + (r.width - 4) * u; return CGPoint(x: r.minX + x, y: top + OnbPlan.homeString(min(r.width, max(0, x)), width: r.width)) }
        row.hang(from, resting: true)
        // nobody calls when the session didn't start
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in MainActor.assumeIsolated { self?.removeFromSuperview() } }
    }
    func go(to target: LanternView?, in root: NSView) {
        guard let target, target.window != nil, let last = from.last else { removeFromSuperview(); return }
        var t = convert(target.bounds, from: target)
        if t.width < 1 { t.size = CGSize(width: 16, height: 16) }
        let to = OnbHang(x: t.midX, y: t.minY + t.height * 0.03, z: t.width), i = from.count - 1
        target.alphaValue = 0
        row.lamps[i].set(.working, clock, "light") { [weak self] _ in self?.row.draw(i, resting: false) }
        // the others go up with their string
        clock.run("up", 0.28) { [weak self] x in
            guard let self else { return }
            let up = -120 * OnbClock.ease(x)
            for l in [self.row.thread, self.row.threads] { l.setAffineTransform(CGAffineTransform(translationX: 0, y: up)); l.opacity = Float(1 - x) }
            self.lift = up
        }
        clock.run("down", 0.48, { [weak self] x in
            guard let self else { return }
            let k = OnbClock.ease(x)
            self.row.hang(self.from.enumerated().map { n, h in var h = h; if n < i { h.y += self.lift; return h }; h.cord = 0; return h.to(to, k) }, resting: false)
        }, end: { [weak self] in target.alphaValue = 1; self?.removeFromSuperview() })
    }
    private var lift: CGFloat = 0
}
