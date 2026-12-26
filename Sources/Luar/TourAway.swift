import AppKit

// When the person is in another app: the Mac's menu bar with the app's own lantern in it (StatusLantern's picture), the
// window that opens from it (PopoverCard), and the notice that comes when Claude asks. All of them show the same made-up
// moment. Open, or the notice, brings up the session with its question, as the app does; answered there, the lantern goes
// back to work. Keep awake puts its cup into the menu bar.

@MainActor final class TourAway: NSView, TourPiece {
    var onChange: (() -> Void)?
    private var asks = false, answered = false, awake = false, isOpen = true, small = false
    private let bar = TourMenuBar()
    private let card: PopoverCard, sheet: PopoverSheet
    private let notice = TourNotice()
    /// The session that Open brings up, with a day of its own.
    private let day = TourDay(), session = MPaper(lift: .floating, fill: .sheet), cut = TourClip(DT.Radius.sheet), pane = TourPane()
    private var isUp = false
    private var ask: UUID { day.id("calendar") }
    /// Where the notice has room: beside the window, under it, nowhere.
    private enum Spot { case beside, below, none }
    private var spot = Spot.beside
    private var pending: [DispatchWorkItem] = []
    private static let ask = UUID(uuidString: "70000000-0000-0000-0001-000000000001")!, one = UUID(uuidString: "70000000-0000-0000-0001-000000000002")!, two = UUID(uuidString: "70000000-0000-0000-0001-000000000003")!

    init() {
        card = PopoverCard(Self.facts(asks: true, answered: false, awake: false, small: false))
        sheet = PopoverSheet(card)
        super.init(frame: .zero)
        wantsLayer = true
        for v in [bar, sheet, notice, session] as [NSView] { addSubview(v) }
        session.addSubview(cut); cut.addSubview(pane)
        session.isHidden = true
        pane.onAct = { [weak self] a in if let self { self.day.answer(self.ask, yes: a == .yes) } }
        pane.onTool = { [weak self] t, from in
            if t == .close { self?.bringUp(false) } else { MMenu([.row(MMenuRow("Side by side with others", symbol: "split") { self?.onGo?(.many) }), .row(MMenuRow("Close", symbol: "close") { self?.bringUp(false) })]).present(from: from, alignTrailing: true) { TourView.keepsKeyboard() } }
        }
        day.watch { [weak self] in self?.moved() }
        bar.onLantern = { [weak self] in if let self { self.open(!self.isOpen) } }
        card.onAct = { [weak self] act, _ in self?.does(act) }
        card.onHeight = { [weak self] in self?.needsLayout = true }
        notice.onClick = { [weak self] in self?.bringUp(true) }
        notice.isHidden = true
        asks = true
        fill()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("The menu bar lantern and its window, with made-up sessions")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    private static func facts(asks: Bool, answered: Bool, awake: Bool, small: Bool) -> PopoverFacts {
        typealias S = PopoverFacts.Session
        var f = PopoverFacts()
        let q = S(id: Self.ask, title: "Fix the flaky calendar test", project: "Harbor", line: asks ? "Wants to run the tests" : "Running the tests", age: asks ? "1m" : "now", state: asks ? .needs : .working, command: asks && !small ? "npm test -- calendar --repeat 10" : nil)
        if asks { f.waiting = [q] }
        f.working = (answered ? [q] : []) + [S(id: Self.one, title: "Queue uploads while offline", project: "Harbor", line: "Writing the retry timing", age: "2m", state: .working)]
            + (small || answered ? [] : [S(id: Self.two, title: "Move invoices to the 2027 tax rules", project: "Ledger", line: "Comparing old totals", age: "11m", state: .working)])
        if !small { f.accounts = [.init(id: "work", name: "Work", crest: "whirl", used: 0.38, line: "Lasts until its reset"), .init(id: "personal", name: "Personal", crest: "plum", used: 0.77, standing: .early, line: "Runs out 18m early")] }
        f.awake = .init(isOn: awake, line: awake ? "Lid closed too, while Claude works" : nil)
        return f
    }
    private func fill() {
        card.show(Self.facts(asks: asks, answered: answered, awake: awake, small: small))
        bar.show(StatusFacts.make(waiting: asks ? 1 : 0, working: 2, shows: .count, used: nil, awake: awake, isPreview: false), open: isOpen)
        needsLayout = true
    }

    // MARK: What happens

    /// The session was answered, or has finished.
    private func moved() {
        showPane()
        guard asks, day.session(ask)?.state != .needs else { return }
        asks = false; answered = true
        fill()
        onChange?()
    }
    private func showPane() {
        guard let q = day.session(ask) else { return }
        pane.show(day.facts(q.id), q.text, .init(focused: true, many: true, unfold: false, panelOpen: true, left: false, right: false, top: false), width: session.bounds.width)
    }
    /// The app's window comes, and the menu bar's goes, as when it is pressed there.
    private func bringUp(_ on: Bool) {
        guard on != isUp else { return }
        isUp = on
        if on { showNotice(false); if isOpen { open(false) } }
        needsLayout = true
        layoutSubtreeIfNeeded()
        showPane()
        guard MMotion.canAnimate(session) else { session.isHidden = !on; return }
        if on { session.isHidden = false; MMotion.enter(session, offsetY: Calm.on ? 0 : DT.Space.s8, duration: DT.Motion.move) }
        else { MMotion.exit(session, offsetY: 0, duration: DT.Motion.quick) { [weak self] in if let self, !self.isUp { self.session.isHidden = true } } }
    }
    private func does(_ a: PopoverCard.Act) {
        switch a {
        case .session(let id) where id == Self.ask: bringUp(true)
        case .awake(let on): awake = on; fill()
        case .session, .open, .newSession, .menu, .outside: if let w = window { MToast.show("Here the app’s own window would open", symbol: "home", in: w) }
        case .usage, .account, .logIn, .folders: onGo?(.accounts)
        }
    }
    var onGo: ((TourStop) -> Void)?
    private func open(_ on: Bool) {
        isOpen = on
        if on { bringUp(false) }
        fill()
        guard MMotion.canAnimate(sheet) else { sheet.isHidden = !on; return }
        if on { sheet.isHidden = false; MMotion.enter(sheet, offsetY: Calm.on ? 0 : -6, duration: DT.Motion.quick) }
        else { MMotion.exit(sheet, offsetY: 0, duration: DT.Motion.menuOut) { [weak self] in if let self, !self.isOpen { self.sheet.isHidden = true } } }
    }
    private func showNotice(_ on: Bool) {
        guard on == notice.isHidden, !on || spot != .none else { return }
        guard MMotion.canAnimate(notice) else { notice.isHidden = !on; return }
        if on { notice.isHidden = false; MMotion.appear(notice, duration: DT.Motion.make); if !Calm.on { MMotion.arriveFrom(notice, dx: -DT.Space.s24, duration: DT.Motion.make) } }
        else { MMotion.exit(notice, offsetY: 0, duration: DT.Motion.quick) { [weak self] in self?.notice.isHidden = true } }
    }

    // MARK: TourPiece

    func wants(_ room: CGSize) -> CGSize {
        small = room.height < 520
        fill()
        let w = min(room.width, 860), low = TourMenuBar.height + 8 + card.height + 8, beside = w - 120 - PopoverCard.width >= 236
        spot = beside ? .beside : low + 12 + TourNotice.height <= room.height ? .below : .none
        if spot == .none { notice.isHidden = true }
        return CGSize(width: w, height: min(room.height, low + (spot == .below ? 12 + TourNotice.height : 0)))
    }
    func stand(at s: TourStop, animated: Bool) {}
    /// The notice comes once the person is there to see it come.
    func arrived() {
        guard asks, notice.isHidden, !isUp else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if let self, self.asks, !self.isUp { self.showNotice(true) } } }
        pending.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + (Calm.on ? 0 : 0.5 * OnbClock.slow), execute: w)
    }
    /// A picture has it from the start.
    func settle() { notice.isHidden = spot == .none; needsLayout = true }
    var stops: [NSView] { [bar.lantern] + (isOpen ? card.stops : []) }
    func run(_ c: Commands.ID) -> Bool { if c == .nextWaiting { if asks { bringUp(true) } else { NSSound.beep() }; return true }; return false }
    func typed(_ c: String) -> Bool { isUp && day.typed(c, ask) }
    func close() { pending.forEach { $0.cancel() }; day.stop() }
    /// For checks.
    var isAsking: Bool { asks }
    var isSessionUp: Bool { isUp }
    func reopen() { open(true) }
    var isAwake: Bool { awake }

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        let m = PopoverPanel.around, W = bounds.width, b = TourMenuBar.height, w = min(PopoverCard.width, W)
        guard W > 60 else { return }
        bar.frame = NSRect(x: 0, y: 0, width: W, height: b)
        let right = min(W, bar.lanternRight + 12), x = max(0, right - w), h = min(card.height, bounds.height - b - 8 - (spot == .below ? 12 + TourNotice.height : 0))
        sheet.frame = NSRect(x: x - m.left, y: b + 8 - m.top, width: w + m.left + m.right, height: h + m.top + m.bottom)
        // the session stands where the other app's window would, under the menu bar
        let sw = min(W, 460), sh = min(bounds.height - b - 16, 380)
        session.frame = NSRect(x: ((W - sw) * 0.5).rounded(), y: b + 12, width: sw, height: max(0, sh))
        cut.frame = session.bounds; pane.frame = cut.bounds
        let n = min(300, x - 16)
        notice.frame = spot == .beside ? NSRect(x: 0, y: b + 24, width: max(0, n), height: TourNotice.height) : NSRect(x: x, y: b + 8 + h + 12, width: w, height: TourNotice.height)
    }
}

/// A strip of the Mac's menu bar: another app's menus at the left, the lantern and the time at the right.
@MainActor final class TourMenuBar: NSView {
    static let height: CGFloat = 32
    private let back = PaperBack(lift: .sheet, fill: .sheet, radius: DT.Radius.control)
    let lantern = Item()
    private let time = MWords("", font: DT.tabular(.body), color: DT.ink2)
    private let menus = ["Notes", "File", "Edit", "Format", "View"].enumerated().map { i, t in MWords(t, font: DT.font(.body, i == 0 ? .semibold : .regular), color: i == 0 ? DT.ink : DT.ink2) }
    var onLantern: (() -> Void)?
    var lanternRight: CGFloat { lantern.frame.maxX }

    init() {
        super.init(frame: .zero)
        for v in [back, lantern, time] + menus as [NSView] { addSubview(v) }
        lantern.onClick = { [weak self] in self?.onLantern?() }
        let now = TourDay.clock(), f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE d MMM")
        time.text = f.string(from: now) + "  " + UsageLine.time(now)
        menus.forEach { $0.setAccessibilityElement(false) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    func show(_ f: StatusFacts, open: Bool) { lantern.facts = f; lantern.isSelected = open; needsLayout = true }
    override func layout() {
        super.layout()
        back.frame = bounds
        func put(_ v: NSView, _ x: CGFloat) -> CGFloat { let s = v.intrinsicContentSize; v.frame = NSRect(x: x, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height); return s.width }
        let t = time.intrinsicContentSize.width
        _ = put(time, bounds.width - DT.Space.s16 - t)
        let w = lantern.wide
        lantern.frame = NSRect(x: time.frame.minX - DT.Space.s8 - w, y: 4, width: w, height: bounds.height - 8)
        var x = DT.Space.s16
        for m in menus { let w = m.intrinsicContentSize.width; m.isHidden = x + w > lantern.frame.minX - DT.Space.s16; x += put(m, x) + DT.Space.s16 }
    }

    final class Item: MInteractiveView {
        var facts = StatusFacts() { didSet { if facts != oldValue { accessibilityText = facts.spoken; if MMotion.canAnimate(self) { MMotion.crossfade(self) }; needsDisplay = true } } }
        private var picture: NSImage { StatusLantern.image(facts, dark: effectiveAppearance.isDarkArt) }
        private var words: CGFloat { facts.text.isEmpty ? 0 : MType.width(facts.text, DT.tabular(.footnote, .semibold)) + 4 }
        var wide: CGFloat { picture.size.width + ceil(words) + DT.Space.s16 }
        override func stateWash() -> DT.Wash? { isSelected || looksPressed ? .pressed : isHovered ? .hover : nil }
        override var washRadius: CGFloat { DT.Radius.tile }
        override func draw(_ dirtyRect: NSRect) {
            if !washIsLayer, let w = stateWash() { MDraw.shape(bounds, radius: DT.Radius.tile, fill: w.color) }
            let i = picture, r = NSRect(x: DT.Space.s8, y: ((bounds.height - i.size.height) / 2).rounded(), width: i.size.width, height: i.size.height)
            if i.isTemplate {
                // the menu bar's own colour
                let ink = DT.ink
                NSImage(size: i.size, flipped: false) { q in i.draw(in: q); ink.set(); q.fill(using: .sourceAtop); return true }.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else { i.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
            if !facts.text.isEmpty { MDraw.words(facts.text, in: NSRect(x: r.maxX + 4, y: 0, width: words + 1, height: bounds.height), font: DT.tabular(.footnote, .semibold), color: DT.ink) }
        }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    }
}

/// The notice macOS would show, in its words: whose, which, and what.
@MainActor final class TourNotice: MInteractiveView {
    static let height: CGFloat = 64
    private let back = PaperBack(lift: .floating, radius: DT.Radius.card)
    private let mark = MProjectMark("p-map", size: .tile), title = MWords("Harbor needs you", font: DT.font(.body, .semibold)), line = MWords("Wants to run the tests", font: DT.font(.footnote), color: DT.ink2), now = MWords("now", font: DT.font(.footnote), color: DT.ink3)
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for v in [back, mark, title, line, now] as [NSView] { addSubview(v); v.setAccessibilityElement(false) }
        accessibilityText = "Notice: Harbor needs you. Wants to run the tests"
    }
    required init?(coder: NSCoder) { fatalError() }
    override var clipsToBounds: Bool { get { false } set {} }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func layout() {
        super.layout()
        back.frame = bounds
        mark.frame = NSRect(x: DT.Space.s12, y: 16, width: 32, height: 32)
        let x = DT.Space.s12 * 2 + 32, n = now.intrinsicContentSize
        now.frame = NSRect(x: bounds.width - DT.Space.s12 - n.width, y: 14, width: n.width, height: n.height)
        title.frame = NSRect(x: x, y: 14, width: now.frame.minX - x - DT.Space.s8, height: 18)
        line.frame = NSRect(x: x, y: 32, width: bounds.width - x - DT.Space.s12, height: 16)
    }
}
