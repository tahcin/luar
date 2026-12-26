import AppKit

// The rows of "Bring in your sessions" (bring.js, `prow`, `srows`; bring.css): a project with its tick, its drawing, how
// many and when last, and the sessions of one project under headings of time. The first run has the same ones on its paper.
//
// A project has a few hundred sessions at most and a row is one view that paints itself, made only while it can be seen.

// MARK: - A project

/// Its box to tick and its drawing, side by side in front of its name.
@MainActor final class BringTick: NSView {
    let box: MCheckbox, mark: MProjectMark
    init(_ drawing: String) {
        box = MCheckbox(label: ""); mark = MProjectMark(drawing, size: .list)
        super.init(frame: NSRect(x: 0, y: 0, width: 44, height: 20))
        box.isFocusable = false
        box.setAccessibilityElement(false)
        box.frame = NSRect(x: 0, y: 2, width: 16, height: 16); mark.frame = NSRect(x: 24, y: 0, width: 20, height: 20)
        addSubview(box); addSubview(mark)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 44, height: 20) }
    func show(_ t: BringPick.Tick) { box.isMixed = t == .some; box.isChecked = t == .on }
}

/// At its end: how many, and when last. The second column has one width, so that all of them line up.
@MainActor final class BringEnds: NSView {
    static let gap = DT.Space.s12
    /// As wide as the widest of these, so that a narrow list loses no room to an empty column.
    static func column(_ tails: [String]) -> CGFloat { min(92, max(56, ceil(tails.map { MType.line($0, DT.tabular(.footnote)).width }.max() ?? 0) + 2)) }
    var column: CGFloat = 92 { didSet { if column != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    private var how = "", tail = "", wants = false
    var grey = DT.ink3
    init() { super.init(frame: .zero); setAccessibilityElement(false) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func show(_ h: String, _ t: String, wants w: Bool) {
        guard h != how || t != tail || w != wants else { return }
        how = h; tail = t; wants = w
        invalidateIntrinsicContentSize()
        superview?.needsLayout = true
        needsDisplay = true
    }
    private var font: NSFont { DT.tabular(.footnote) }
    override var intrinsicContentSize: NSSize { NSSize(width: ceil(MType.line(how, font).width) + Self.gap + column, height: DT.Size.row) }
    override func draw(_ dirtyRect: NSRect) {
        let w = ceil(MType.line(how, font).width), t = min(column, ceil(MType.line(tail, font).width) + 1)
        MDraw.words(how, in: NSRect(x: bounds.width - column - Self.gap - w, y: 0, width: w + 1, height: bounds.height), font: font, color: grey)
        MDraw.words(tail, in: NSRect(x: bounds.width - t, y: 0, width: t, height: bounds.height), font: font, color: wants ? DT.needs : grey)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// What a project's row says besides its name, the same wherever it stands.
@MainActor struct BringLine {
    let tick: BringTick, ends = BringEnds()
    private(set) var lamp: LanternView?
    init(_ p: BringProject) { tick = BringTick(p.drawing); if let r = p.runs.first?.run, !r.shut { lamp = LanternView(r.works ? .working : .idle, small: true); lamp?.toolTip = "Running in \(r.app)" } }
    func show(_ p: BringProject, _ pick: BringPick, _ now: Date) {
        tick.show(pick.tick(p.id))
        tick.mark.drawing = p.drawing
        let t = BringWords.tail(p, now)
        ends.show(BringWords.how(p, pick), t.words, wants: t.wants)
    }
    static func spoken(_ p: BringProject, _ pick: BringPick, _ now: Date) -> String {
        [p.name, BringWords.how(p, pick), BringWords.tail(p, now).words, pick.tick(p.id) == .off ? "not ticked" : pick.tick(p.id) == .on ? "ticked" : "partly ticked"].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// A project on the sheet: a click shows what is in it, a click on its tick chooses it.
@MainActor final class BringProjectRow: MRow {
    let id: String
    private var line: BringLine
    var onTick: (() -> Void)?
    private let zone = Zone()

    /// The tick answers to the whole height of its row.
    private final class Zone: MInteractiveView {
        weak var box: MCheckbox?
        override func stateWash() -> DT.Wash? { nil }
        override func hoverChanged() { box?.isHovered = isHovered }
        override func isAccessibilityElement() -> Bool { false }
        override var focusRadius: CGFloat? { nil }
    }

    init(_ p: BringProject) {
        id = p.id
        line = BringLine(p)
        super.init(p.name, leading: .view(line.tick))
        style = .tall
        accessories = [line.ends]
        accessoryInset = DT.Space.s8
        zone.isFocusable = false
        zone.box = line.tick.box
        zone.onClick = { [weak self] in self?.onTick?() }
        addSubview(zone)
        if let l = line.lamp { addSubview(l) }
        accessibilityRoleValue = .checkBox
    }
    required init?(coder: NSCoder) { fatalError() }
    override var leadingSlot: CGFloat { 44 }
    /// A small lantern after the name says that one of them runs elsewhere.
    override var accessoryAir: CGFloat { super.accessoryAir + (line.lamp == nil ? 0 : 18) }
    var column: CGFloat { get { line.ends.column } set { line.ends.column = newValue } }

    func show(_ p: BringProject, _ pick: BringPick, _ now: Date) {
        if title != p.name { title = p.name }
        let run = p.runs.first?.run
        if (run != nil && run?.shut == false) != (line.lamp != nil) { line.lamp?.removeFromSuperview(); line = BringLine(p); setLeading(.view(line.tick), animated: false); accessories = [line.ends]; zone.box = line.tick.box; if let l = line.lamp { addSubview(l) }; addSubview(zone, positioned: .above, relativeTo: nil) }
        line.show(p, pick, now)
        let c: NSColor? = pick.tick(p.id) == .off ? DT.ink2 : nil
        if titleColor != c { titleColor = c }
        accessibilityText = BringLine.spoken(p, pick, now)
    }
    override func layout() {
        super.layout()
        zone.frame = NSRect(x: 0, y: 2, width: 36, height: bounds.height - 4)
        if let l = line.lamp {
            let x = DT.Space.s8 + 44 + DT.Space.s8, w = min(ceil(MType.line(title, DT.font(.body, titleWeight)).width), nameEnds - x)
            l.frame = NSRect(x: (x + w + DT.Space.s6).rounded(), y: ((bounds.height - 12) / 2).rounded(), width: 12, height: 12)
        }
    }
    override func accessibilityValue() -> Any? { line.tick.box.accessibilityValue() }
    /// To VoiceOver the row is a check box, so a press ticks it, as the space bar does; what a click on the row does is there too.
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, onTick != nil else { return false }
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if self?.window != nil { self?.onTick?() } } }
        return true
    }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: "Show its sessions") { [weak self] in self?.perform(); return true }]
    }
}

/// "9 more, tried once or temporary".
@MainActor final class BringMinorRow: MRow {
    private let fold = MFoldMark(tint: DT.ink3)
    init(_ words: String, open: Bool, press: @escaping () -> Void) {
        super.init(words, leading: .view(fold), action: press)
        style = .tall
        isQuiet = true
        fold.set(open: open, animated: false)
        setAccessibilityExpanded(open)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var leadingSlot: CGFloat { 16 }
    func set(open: Bool) { fold.set(open: open, animated: true); setAccessibilityExpanded(open) }
}

// MARK: - A session

/// One line: its folded lantern, which turns into a tick where you point, its name, whose it is, and when.
@MainActor final class BringSessionRow: MRow {
    private(set) var session: BringSession?
    private var isOn = true, crest: String?, day = ""
    private static let dayWidth: CGFloat = 68
    var isLit = false { didSet { if isLit != oldValue { keyboardFocusRing = isLit; needsDisplay = true } } }

    init() {
        super.init("", leading: .none)
        leading = .paint { [weak self] r in self?.lead(r) }
        accessibilityRoleValue = .checkBox
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ s: BringSession, on: Bool, crest c: String?, day d: String) {
        if session?.id != s.id { reused() }
        session = s; isOn = on; crest = c; day = d
        title = s.name
        titleColor = on ? nil : DT.ink3
        accessibilityText = "\(s.name), \(d)"
        needsDisplay = true
    }
    private var ticks: Bool { isHovered || !isOn || isLit && KeyboardNav.active }
    private func lead(_ r: NSRect) {
        if ticks { MCheckbox.paint(in: NSRect(x: r.midX - 8, y: r.midY - 8, width: 16, height: 16), isChecked: isOn, isHovered: isHovered) }
        else { PaletteRowView.paint(.lantern(.resting), in: r) }
    }
    override func hoverChanged() { super.hoverChanged(); needsDisplay = true }
    /// What stands at the end: the row fades its name before it.
    private lazy var tail: Tail = { let t = Tail(); t.row = self; return t }()
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); place() }
    private func place() {
        if tail.superview == nil { accessories = [tail]; accessoryInset = DT.Space.s8 }
    }
    override func layout() { place(); tail.invalidateIntrinsicContentSize(); super.layout() }
    private final class Tail: NSView {
        weak var row: BringSessionRow?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
        override var intrinsicContentSize: NSSize { NSSize(width: BringSessionRow.dayWidth + (row?.crest == nil ? 0 : 18 + DT.Space.s8), height: DT.Size.row) }
        override func draw(_ dirtyRect: NSRect) {
            guard let row else { return }
            let f = DT.tabular(.footnote), w = min(BringSessionRow.dayWidth, ceil(MType.line(row.day, f).width) + 1)
            MDraw.words(row.day, in: NSRect(x: bounds.width - w, y: 0, width: w, height: bounds.height), font: f, color: DT.ink3)
            guard let c = row.crest, let g = NSGraphicsContext.current?.cgContext else { return }
            let r = CGRect(x: 0, y: (bounds.height - 18) / 2, width: 18, height: 18)
            Crest.paint(c, in: r, tint: (row.isOn ? DT.ink2 : DT.ink3).usingColorSpace(.sRGB)?.cgColor ?? .black, printed: false, g)
        }
    }
    override var needsDisplay: Bool { didSet { if needsDisplay { tail.needsDisplay = true } } }
    override func accessibilityValue() -> Any? { isOn ? 1 : 0 }
}

/// One that is open in another app: where, since when, and the way there.
@MainActor final class BringRunRow: MRow {
    let session: BringSession
    private(set) var go: MButton?
    init(_ s: BringSession, _ now: Date, press: @escaping () -> Void) {
        session = s
        let r = s.run ?? .init(app: "another app", since: now), words = BringWords.running(r, now)
        super.init(s.name, leading: .view(LanternView(r.shut ? .resting : r.works ? .working : .idle, size: DT.Size.lantern)))
        style = .tall
        let end = MWords(words, font: DT.tabular(.footnote), color: DT.ink3)
        accessories = [end]
        accessoryInset = DT.Space.s8
        if !r.shut, r.pid != nil {
            let b = MButton("Go to it", style: .secondary, action: press)
            b.inRow = true
            go = b
            accessories = [end, Gap(), b]     // it ends where the days under it end
        }
        accessibilityText = "\(s.name), \(words)"
    }
    required init?(coder: NSCoder) { fatalError() }
    private final class Gap: NSView { override var intrinsicContentSize: NSSize { NSSize(width: 0, height: 1) }; override func isAccessibilityElement() -> Bool { false } }
}

// MARK: - The sessions of one project

/// Scrolls, and fades where there is more. Rows are there only while they can be seen.
@MainActor final class BringSessionsView: NSView {
    enum Item: Equatable {
        case note(String, wants: String?, button: String)
        case label(String)
        case run(BringSession)
        case say(String)
        case session(BringSession)
        var isStop: Bool { switch self { case .session: return true; case .run(let s): return s.run?.shut == false && s.run?.pid != nil; default: return false } }
    }
    private(set) var items: [Item] = []
    private var tops: [CGFloat] = [], heights: [CGFloat] = [], high: CGFloat = 0
    private var views: [Int: NSView] = [:], spare: [BringSessionRow] = []
    private let scroll = NSScrollView(), sheet = Sheet()
    private let up = PaletteFade(down: false), down = PaletteFade(down: true)

    var now = Date()
    /// Whether a session comes along, and whose crest it shows.
    var isOn: (String) -> Bool = { _ in true }
    var crest: (String) -> String? = { _ in nil }
    var onFlip: ((String) -> Void)?
    var onGo: ((BringSession) -> Void)?
    var onNote: (() -> Void)?
    /// Left of the first or up from it: back to where the keyboard came from.
    var onLeave: (() -> Void)?
    /// Anything else that is pressed.
    var onKey: ((NSEvent) -> Bool)?
    /// Room at the sides of headings and paragraphs, as a row has.
    static let inset = DT.Space.s8

    private final class Sheet: NSView {
        weak var owner: BringSessionsView?
        override var isFlipped: Bool { true }
        override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return v === self ? nil : v }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        sheet.owner = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = sheet
        MScroll.install(scroll, endInset: DT.Space.s4, reserve: false)
        for v in [scroll, up, down] as [NSView] { addSubview(v) }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Sessions")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    // MARK: What is in it

    static func items(_ p: BringProject, _ now: Date, me: String) -> [Item] {
        var out: [Item] = []
        if p.isMissing { out.append(.note("This folder isn’t there any more. You can read its sessions. To go on with one, show \(me) where the folder is now.", wants: nil, button: "Locate…")) }
        else if p.isBarred { out.append(.note("You can read these sessions, but Claude can’t work in the folder until you allow it.", wants: "macOS said no to \(p.guarded ?? "this folder").", button: "Open System Settings")) }
        let runs = p.runs
        if !runs.isEmpty { out.append(.label("Running now")); out += runs.map(Item.run); out.append(.say(BringWords.about(runs))) }
        var span = ""
        for s in p.sessions where s.run == nil {
            let n = SessionDays.span(s.last, now)
            if n != span { span = n; out.append(.label(n)) }
            out.append(.session(s))
        }
        return out
    }
    func show(_ i: [Item], keeps: Bool) {
        let was = scroll.contentView.bounds.minY, had = lit.flatMap { items.indices.contains($0) ? items[$0] : nil }
        items = i
        views.values.forEach { $0.removeFromSuperview() }
        views = [:]
        lit = nil
        if keeps, case .session(let s)? = had { lit = items.firstIndex { if case .session(let x) = $0 { return x.id == s.id }; return false } }
        measured = 0
        arrange()
        top = keeps ? was : 0
        put()
    }
    /// A tick changed: painted where it is.
    func paint() { for (i, v) in views { if case .session(let s) = items[i], let r = v as? BringSessionRow { fill(r, s) } } }
    private func fill(_ r: BringSessionRow, _ s: BringSession) { r.show(s, on: isOn(s.id), crest: crest(s.account), day: SessionDays.ago(s.last, now)) }

    // MARK: Where it stands

    private var measured: CGFloat = 0
    /// The height it would like.
    func wanted(_ width: CGFloat) -> CGFloat { measure(width); return high }
    private func measure(_ w: CGFloat) {
        guard w != measured, w > 1 else { return }
        measured = w
        var y: CGFloat = 0
        tops = []; heights = []
        let words = w - Self.inset * 2
        for (i, it) in items.enumerated() {
            var h: CGFloat, before: CGFloat = 0
            switch it {
            case .label: h = DT.Size.sectionHeader; before = i == 0 ? 0 : DT.Space.s8
            case .session: h = DT.Size.row
            case .run: h = DT.Size.rowTall
            case .say(let s): h = Self.paragraph(s, DT.font(.footnote), DT.ink3).size(within: words).height + DT.Space.s12
            case .note(let s, let a, _): h = Note.height(s, a, words) + DT.Space.s16
            }
            h = ceil(h)
            y += before
            tops.append(y); heights.append(h)
            y += h
        }
        high = y + DT.Space.s8
    }
    private static func paragraph(_ s: String, _ f: NSFont, _ c: NSColor) -> MWords { MWords(s, font: f, color: c, line: DT.line(f.pointSize)) }
    private func arrange() {
        measure(bounds.width)
        let z = NSSize(width: bounds.width, height: max(high, scroll.contentView.bounds.height))
        if sheet.frame.size != z { sheet.setFrameSize(z) }
    }
    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { needsLayout = true } }
    override func layout() {
        super.layout()
        if scroll.frame != bounds { scroll.frame = bounds }
        let w = measured
        arrange()
        if w != measured { views.values.forEach { $0.removeFromSuperview() }; views = [:] }
        put()
    }
    private var top: CGFloat {
        get { scroll.contentView.bounds.minY }
        set { scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: max(0, min(newValue, sheet.frame.height - scroll.contentView.bounds.height)))); scroll.reflectScrolledClipView(scroll.contentView) }
    }
    @objc private func scrolled() { put() }

    /// Only what is in sight, and a little more.
    private func put() {
        let v = scroll.contentView.bounds
        guard v.height > 1, tops.count == items.count else { return }
        let from = v.minY - 60, to = v.maxY + 60
        for (i, x) in views where tops[i] + heights[i] < from || tops[i] > to {
            views[i] = nil
            x.removeFromSuperview()
            if let r = x as? BringSessionRow, spare.count < 24 { r.isLit = false; spare.append(r) }
        }
        var i = first(from)
        while i < items.count, tops[i] <= to {
            if views[i] == nil {
                let x = make(i)
                views[i] = x
                x.frame = NSRect(x: 0, y: tops[i], width: bounds.width, height: heights[i])
                sheet.addSubview(x)
            }
            i += 1
        }
        for (i, x) in views { (x as? BringSessionRow)?.isLit = i == lit; if let r = x as? BringRunRow { r.go?.keyboardFocusRing = i == lit } }
        let f = DT.Space.s24 + DT.Space.s4
        up.frame = NSRect(x: 0, y: 0, width: bounds.width, height: min(DT.Space.s16, max(0, v.minY)))
        let more = max(0, sheet.frame.height - v.maxY)
        down.frame = NSRect(x: 0, y: bounds.height - min(f, more), width: bounds.width, height: min(f, more))
        up.isHidden = up.frame.height < 1; down.isHidden = down.frame.height < 1
    }
    private func first(_ y: CGFloat) -> Int {
        var a = 0, b = items.count
        while a < b { let m = (a + b) / 2; if tops[m] + heights[m] < y { a = m + 1 } else { b = m } }
        return a
    }
    private func make(_ i: Int) -> NSView {
        switch items[i] {
        case .label(let s): return MSectionHeader(s)
        case .say(let s): return Paragraph(s)
        case .note(let s, let a, let b): return Note(s, a, b) { [weak self] in self?.onNote?() }
        case .run(let s): return BringRunRow(s, now) { [weak self] in self?.onGo?(s) }
        case .session(let s):
            let r = spare.popLast() ?? BringSessionRow()
            fill(r, s)
            r.onClick = { [weak self, weak r] in guard let self, let id = r?.session?.id else { return }; self.take(id) }
            return r
        }
    }
    private func take(_ id: String) {
        lit = items.firstIndex { if case .session(let s) = $0 { return s.id == id }; return false }
        window?.makeFirstResponder(self)
        onFlip?(id)
        put()
    }

    private final class Paragraph: NSView {
        private let words: MWords
        init(_ s: String) { words = BringSessionsView.paragraph(s, DT.font(.footnote), DT.ink3); super.init(frame: .zero); addSubview(words) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func layout() { super.layout(); let w = bounds.width - BringSessionsView.inset * 2; words.maxWidth = w; words.frame = NSRect(x: BringSessionsView.inset, y: DT.Space.s4, width: w, height: bounds.height - DT.Space.s12) }
    }
    /// What stands in the project's way, with the one thing to do.
    private final class Note: NSView {
        private let ask: MWords?, words: MWords, button: MButton
        init(_ s: String, _ a: String?, _ b: String, press: @escaping () -> Void) {
            ask = a.map { MWords($0, font: DT.font(.body), color: DT.needs, line: 18) }
            words = MWords(s, font: DT.font(.body), color: DT.ink2, line: 18)
            button = MButton(b, style: .secondary, action: press)
            super.init(frame: .zero)
            for v in [ask, words, button] as [NSView?] { if let v { addSubview(v) } }
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        static func height(_ s: String, _ a: String?, _ w: CGFloat) -> CGFloat {
            let f = DT.font(.body)
            return DT.Space.s4 + (a.map { CGFloat(MWords.wrap($0, f, w).count) * 18 } ?? 0) + CGFloat(MWords.wrap(s, f, w).count) * 18 + DT.Space.s12 + DT.Size.control
        }
        override func layout() {
            super.layout()
            let x = BringSessionsView.inset, w = bounds.width - x * 2, f = DT.font(.body)
            var y = DT.Space.s4
            for v in [ask, words] { if let v { let h = CGFloat(MWords.wrap(v.text, f, w).count) * 18; v.maxWidth = w; v.frame = NSRect(x: x, y: y, width: w, height: h); y += h } }
            let z = button.intrinsicContentSize
            button.frame = NSRect(x: x, y: y + DT.Space.s12, width: z.width, height: z.height)
        }
        var press: MButton { button }
    }
    /// For the keyboard after macOS said no: its button.
    var noteButton: NSView? { views.values.compactMap { ($0 as? Note)?.press }.first }

    // MARK: The keyboard

    private(set) var lit: Int?
    override var acceptsFirstResponder: Bool { items.contains(where: \.isStop) && !KeyboardNav.isMouseDown }
    override func becomeFirstResponder() -> Bool { if lit == nil { lit = items.firstIndex(where: \.isStop) }; reveal(); put(); return true }
    override func resignFirstResponder() -> Bool { lit = nil; put(); return true }
    var litSession: String? { if let lit, case .session(let s) = items[lit] { return s.id }; return nil }
    func move(_ d: Int) {
        let stops = items.indices.filter { items[$0].isStop }
        guard !stops.isEmpty else { return }
        let at = lit.flatMap(stops.firstIndex)
        if d < 0, at == 0 { top = 0; return }
        lit = stops[max(0, min(stops.count - 1, (at ?? (d > 0 ? -1 : stops.count)) + d))]
        KeyboardNav.begin()
        reveal(); put()
    }
    private func reveal() {
        guard let lit, tops.indices.contains(lit) else { return }
        let v = scroll.contentView.bounds, a = tops[lit] - 32, b = tops[lit] + heights[lit] + 32
        if a < v.minY { top = a } else if b > v.maxY { top = b - v.height }
    }
    override func keyDown(with e: NSEvent) {
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { super.keyDown(with: e); return }
        switch e.keyCode {
        case 125: move(1)
        case 126: move(-1)
        case 116: top -= bounds.height * 0.8
        case 121: top += bounds.height * 0.8
        case 49:
            guard let lit else { return }
            switch items[lit] { case .session(let s): onFlip?(s.id); case .run(let s): onGo?(s); default: break }
        case 123: onLeave?()
        case 36, 76:
            if let lit, case .run(let s) = items[lit] { onGo?(s) } else if onKey?(e) != true { super.keyDown(with: e) }
        default: if onKey?(e) != true { super.keyDown(with: e) }
        }
    }
    #if DEBUG
    var rowsForChecks: [BringSessionRow] { views.sorted { $0.key < $1.key }.compactMap { $0.value as? BringSessionRow } }
    var topForPicture: CGFloat { get { top } set { top = newValue; put() } }
    #endif
}
