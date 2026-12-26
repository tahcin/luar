import AppKit

// Accounts: two of them, work and private life, each with its crest in its ring, the sentence Usage says about it, and the
// evening ahead (EveningPane), where the pointer says who can run when. Pressing one says at the top what its ring means:
// what is used of its five hours and of its week, and when each begins again.

@MainActor final class TourUsage: NSView, TourPiece, MGrounded {
    var ground: Ground? { .paper }
    var onChange: (() -> Void)?
    private struct Holder { let id, name, plan, crest: String; let used, week, reset: Double, early: Int, week0: Double }
    private let all = [
        Holder(id: "work", name: "Work", plan: "Team", crest: "whirl", used: 38, week: 29, reset: 105, early: 0, week0: 3),
        Holder(id: "personal", name: "Personal", plan: "Pro", crest: "plum", used: 77, week: 52, reset: 150, early: 18, week0: 2),
    ]
    private(set) var chosen = 0
    private let paper = MPaper(lift: .floating, fill: .pop), clip = TourClip(DT.Radius.sheet)
    private let title = MWords("", font: DT.verdict()), lead = MWords("", font: DT.lead(), color: DT.ink2, line: 22)
    private var rows: [TourAccount] = []
    private let evening: EveningPane
    private let now = TourDay.clock()
    private let lines: [UsageLine]

    init() {
        let now = now
        lines = all.map { h in
            let reset = now.addingTimeInterval(h.reset * 60)
            let u = Usage(session: Limit(id: "session", label: "5-hour", percent: h.used, resetsAt: reset), weekly: [Limit(id: "weekly", label: "Weekly", percent: h.week, resetsAt: now.addingTimeInterval(h.week0 * 86_400))], fetchedAt: now)
            return UsageLine.make(id: h.id, name: h.name, plan: h.plan, crest: h.crest, usage: u, forecast: h.early > 0 ? .early(minutes: h.early, reset: reset) : .lasts(reset: reset), now: now)
        }
        evening = EveningPane(lines.map { $0.evening(now: now) }, now: now)
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(paper); addSubview(clip)
        title.maxLines = 1
        clip.addSubview(title); clip.addSubview(lead)
        rows = lines.enumerated().map { i, l in
            let r = TourAccount(l)
            r.onClick = { [weak self] in self?.choose(i) }
            clip.addSubview(r)
            return r
        }
        clip.addSubview(evening)
        say()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Two made-up accounts")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    // MARK: What it says

    private func say() {
        let h = all[chosen], l = lines[chosen], day = DateFormatter()
        day.setLocalizedDateFormatFromTemplate("EEEE")
        title.text = "\(h.name): \(Int(h.used))% of five hours used"
        lead.text = "They begin again at \(l.resets.map(UsageLine.time) ?? ""). Its week is \(Int(h.week))% used and begins again on \(day.string(from: now.addingTimeInterval(h.week0 * 86_400)))."
        for (i, r) in rows.enumerated() { r.isSelected = i == chosen }
        setAccessibilityValue("\(title.text). \(lead.text)")
    }
    private func choose(_ i: Int) {
        guard i != chosen else { return }
        chosen = i
        say()
        if MMotion.canAnimate(title) { MMotion.crossfade(title); MMotion.crossfade(lead) }
        if let w = window { NSAccessibility.post(element: w, notification: .announcementRequested, userInfo: [.announcement: "\(title.text). \(lead.text)", .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
    }

    // MARK: TourPiece

    /// The largest steps that fit: closer rows first, then without the evening, then without the second line.
    @MainActor private struct Steps { var row: CGFloat = 72, top: CGFloat = 32, lead: CGFloat = 26, evening = true, low = false
        var head: CGFloat { top + 34 + lead + (lead > 0 ? 16 : 8) }
        var height: CGFloat { head + row * 2 + (evening ? 12 + UsageEvening.height(2, low: low) : 16) }
    }
    private var steps = Steps()
    func wants(_ room: CGSize) -> CGSize {
        // narrow, the second line needs two
        let two: CGFloat = room.width < 680 ? 48 : 26
        let all = [Steps(lead: two), Steps(row: 60, top: 24, lead: two, low: true), Steps(row: 52, top: 16, lead: two, low: true), Steps(row: 60, top: 24, lead: two, evening: false), Steps(row: 52, top: 16, lead: 0, evening: false)]
        steps = all.first { $0.height <= room.height } ?? all[4]
        return CGSize(width: min(room.width, UsageEvening.width), height: min(room.height, steps.height))
    }
    func stand(at s: TourStop, animated: Bool) {}
    var stops: [NSView] { rows }

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        let W = bounds.width, H = bounds.height, pad: CGFloat = W < 560 ? 20 : 40
        guard W > 60 else { return }
        paper.frame = bounds; clip.frame = bounds
        title.font = W < 560 ? DT.serif(22, .semibold) : DT.verdict()   // design-lint:allow the title in the smallest window
        title.frame = NSRect(x: pad, y: steps.top, width: W - pad * 2, height: 34)
        lead.isHidden = steps.lead == 0; lead.maxWidth = W - pad * 2
        lead.frame = NSRect(x: pad, y: steps.top + 36, width: W - pad * 2, height: steps.lead - 2)
        var y = steps.head
        for r in rows { r.frame = NSRect(x: pad - DT.Space.s12, y: y, width: W - (pad - DT.Space.s12) * 2, height: steps.row); y += steps.row }
        evening.setLow(steps.low)
        evening.isHidden = !steps.evening
        evening.frame = NSRect(x: 0, y: H - evening.height, width: W, height: evening.height)
    }
}

/// An account: its crest in the ring, its name and what Usage says about it, and at the end how much is used.
@MainActor final class TourAccount: MInteractiveView {
    let line: UsageLine
    private let ring: AccountRing, bar: MTickedBar
    private let slip = MLayerView(fill: DT.press, radius: DT.Radius.control)
    init(_ l: UsageLine) {
        line = l
        let part = CGFloat(l.used ?? 0) / 100
        ring = AccountRing(l.crest, name: l.name, used: part, tight: l.tight.map { CGFloat($0) / 100 }, standing: l.wants ? .early : .fine, size: 40)
        bar = MTickedBar(part, ticks: 20, wants: l.wants)
        super.init(frame: .zero)
        accessibilityRoleValue = .radioButton
        slip.alphaValue = 0
        for v in [slip, ring, bar] as [NSView] { v.setAccessibilityElement(false); addSubview(v) }
        accessibilityText = "\(l.name). \(l.sentence)"
    }
    required init?(coder: NSCoder) { fatalError() }
    override func accessibilityValue() -> Any? { isSelected ? 1 : 0 }
    override func selectionChanged() { super.selectionChanged(); slip.alphaValue = isSelected ? 1 : 0; if MMotion.canAnimate(slip), isSelected { MMotion.appear(slip, duration: DT.Motion.quick) } }
    override func stateWash() -> DT.Wash? { isSelected ? nil : looksPressed ? .pressed : isHovered ? .hover : nil }
    private var barWidth: CGFloat { bounds.width > 640 ? 200 : bounds.width > 480 ? 120 : 0 }
    override func layout() {
        super.layout()
        slip.frame = bounds
        ring.frame = NSRect(x: DT.Space.s12, y: ((bounds.height - 40) / 2).rounded(), width: 40, height: 40)
        bar.isHidden = barWidth == 0
        bar.frame = NSRect(x: bounds.width - DT.Space.s12 - barWidth, y: ((bounds.height - 12) / 2).rounded(), width: barWidth, height: 12)
        words.frame = bounds
    }
    private lazy var words: Words = { let w = Words(line); w.bar = { [weak self] in self?.barWidth ?? 0 }; addSubview(w); return w }()

    /// Drawn over the ground of the row that is chosen.
    private final class Words: NSView {
        private let line: UsageLine
        var bar: () -> CGFloat = { 0 }
        init(_ l: UsageLine) { line = l; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsDisplay = true }
        override func draw(_ dirtyRect: NSRect) {
            let b = bar(), x: CGFloat = DT.Space.s12 + 40 + DT.Space.s16, number: CGFloat = 104, right = bounds.width - DT.Space.s12 - (b > 0 ? b + DT.Space.s16 : 0)
            let f = DT.font(.headline, .semibold), h1 = DT.line(f.pointSize), h2 = DT.line(DT.font(.body).pointSize), y = ((bounds.height - h1 - h2) / 2).rounded(.down), end = right - number - DT.Space.s12
            let w = MDraw.words(line.name, in: NSRect(x: x, y: y, width: end - x, height: h1), font: f, color: DT.ink, overflow: .fade)
            if end - x - w > 60 { MDraw.words(line.plan, in: NSRect(x: x + w.rounded() + DT.Space.s8, y: y + 2, width: 60, height: h1 - 2), font: DT.font(.footnote), color: DT.ink2) }
            MDraw.words(end - x > 330 ? line.sentence : line.short, in: NSRect(x: x, y: y + h1, width: max(0, end - x), height: h2), font: DT.font(.body), color: line.wants ? DT.needs : DT.ink2, overflow: .fade)
            let n = "\(line.used ?? 0)%", nf = DT.serif(22, .semibold), wf = DT.font(.footnote), ww = ceil(MType.width("used", wf))   // design-lint:allow a number between the row's and the sheet's
            MDraw.words("used", in: NSRect(x: right - ww, y: ((bounds.height - 16) / 2).rounded() + 2, width: ww + 1, height: 16), font: wf, color: DT.ink2)
            MDraw.words(n, in: NSRect(x: right - number, y: 0, width: number - ww - DT.Space.s6, height: bounds.height), font: nf, color: DT.ink, align: .right)
        }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    }
}
