import AppKit

// The menu bar popover in the new look (docs/redesign/prototype/sheets.js, `defs.popover`). At the top a strip of painted
// paper that says one thing: the session that waits, with its command in full; or how many work; or that all is quiet.
// Under it the others that wait or work, a line for each account, Keep awake, and the ways into the window.
//
// It only shows a `PopoverFacts` and tells what was pressed (`Act`): MenuPanel gathers the one and does the other.
//
// "Allow once" and "Deny" are one Open button for now (docs/redesign/WAVE-B.md). Their place is `answers`.

@MainActor
final class PopoverCard: NSView, MGrounded {
    enum Act: Equatable {
        case session(UUID), account(String), logIn(String), folders(String), outside, awake(Bool)
        case usage, newSession, open, menu
    }
    static let width: CGFloat = 372
    var onAct: ((Act, NSView) -> Void)?
    /// The height it would like now.
    var onHeight: (() -> Void)?
    private(set) var facts: PopoverFacts
    /// A low screen shows fewer of those that work.
    var isLow = false { didSet { if isLow != oldValue { fill() } } }

    var ground: Ground? { .paper }
    override var isFlipped: Bool { true }

    private let strip = PopoverStrip()
    private var rows: [UUID: MRow] = [:]
    private var lines: [String: AccountRow] = [:]
    private var order: [NSView] = []
    private let more = MWords("", font: DT.font(.footnote), color: DT.ink3)
    private lazy var outside: MRow = MRow("", leading: .symbol("terminal")) { [weak self] in self?.act(.outside, self?.outside) }
    private let rule = MDivider()
    private let awake: AwakeRow
    private lazy var usage: MButton = MButton("Usage", style: .ghost) { [weak self] in self?.act(.usage, self?.usage) }
    private lazy var start: MButton = MButton("New session", style: .secondary) { [weak self] in self?.act(.newSession, self?.start) }
    private lazy var open: MButton = MButton("Open \(AppName.shown)", style: .secondary) { [weak self] in self?.act(.open, self?.open) }
    private lazy var gear: MIconButton = MIconButton("settings", label: "Settings and more") { [weak self] in self?.act(.menu, self?.gear) }

    init(_ facts: PopoverFacts, isLow: Bool = false) {
        self.facts = facts
        self.isLow = isLow
        awake = AwakeRow()
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))
        strip.onOpen = { [weak self] id, v in self?.act(.session(id), v) }
        awake.onChange = { [weak self] on in self?.act(.awake(on), self?.awake) }
        outside.isFocusable = true; outside.slotInset = 4; outside.slotGap = DT.Space.s12
        for v in [strip, more, outside, rule, awake, usage, start, open, gear] as [NSView] { addSubview(v) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(AppName.shown)
        fill()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func act(_ a: Act, _ from: NSView?) { onAct?(a, from ?? self) }

    func show(_ f: PopoverFacts) {
        guard f != facts else { return }
        facts = f
        fill()
    }

    // MARK: What is there

    /// Everything that waits, and as many that work as leave the accounts in sight.
    private var shown: (sessions: [PopoverFacts.Session], hidden: Int) {
        let room = max(1, (isLow ? 2 : 4) - facts.waiting.count), busy = facts.working
        let few = busy.count > room + 1 ? Array(busy.prefix(room)) : busy
        return (Array(facts.waiting.dropFirst()) + few, busy.count - few.count)
    }

    private func fill() {
        strip.show(facts)
        let (list, hidden) = shown
        var kept: [UUID: MRow] = [:]
        order = []
        for s in list {
            let r = rows[s.id] ?? MRow(s.title)
            if rows[s.id] == nil { r.style = .double; r.isFocusable = true; r.slotInset = 4; r.slotGap = DT.Space.s12; addSubview(r) }
            if let l = r.lantern { l.set(s.state) } else { let l = LanternView(s.state, size: DT.Size.lantern); r.lantern = l; r.setLeading(.view(l), animated: false) }
            r.title = s.title
            r.subtitle = [s.project, s.line].filter { !$0.isEmpty }.joined(separator: " · ")
            r.detail = s.age
            r.accessibilityText = s.spoken.isEmpty ? s.title : s.spoken
            r.onClick = { [weak self, weak r] in self?.act(.session(s.id), r) }
            kept[s.id] = r
            order.append(r)
        }
        for (id, r) in rows where kept[id] == nil { r.removeFromSuperview() }
        rows = kept
        more.text = hidden > 0 ? "And \(hidden) more working" : ""
        more.isHidden = hidden == 0
        outside.isHidden = facts.outsideLine == nil
        outside.title = facts.outsideLine ?? ""
        outside.isDimmed = true

        let many = facts.accounts.count > 4
        var those: [String: AccountRow] = [:]
        for a in facts.accounts {
            let r = lines[a.id].flatMap { $0.many == many ? $0 : nil } ?? AccountRow(a, many: many)
            if r.superview == nil {
                r.onAct = { [weak self] act, v in self?.act(act, v) }
                addSubview(r)
            }
            r.show(a)
            those[a.id] = r
        }
        for (id, r) in lines where those[id] !== r { r.removeFromSuperview() }
        lines = those
        awake.show(facts.awake)
        let now = height
        if now != frame.height { onHeight?() }
        needsLayout = true
    }

    /// After a click on the switch, which may have been refused.
    func isAwake(_ f: PopoverFacts) { awake.show(f.awake) }

    // MARK: Where it stands

    private struct Place { let view: NSView; let frame: NSRect }
    private func places() -> (all: [Place], height: CGFloat) {
        let w = Self.width, s8 = DT.Space.s8
        var out: [Place] = [], y: CGFloat = 0
        func put(_ v: NSView, x: CGFloat, w: CGFloat, h: CGFloat) { out.append(Place(view: v, frame: NSRect(x: x, y: y, width: w, height: h))) }
        put(gear, x: w - s8 - DT.Size.iconButton, w: DT.Size.iconButton, h: DT.Size.iconButton)
        out[0] = Place(view: gear, frame: out[0].frame.offsetBy(dx: 0, dy: s8))
        let top = strip.height(w)
        put(strip, x: 0, w: w, h: top)
        y = top + s8
        for r in order { put(r, x: s8, w: w - s8 * 2, h: DT.Size.rowDouble); y += DT.Size.rowDouble }
        if !more.isHidden { out.append(Place(view: more, frame: NSRect(x: s8 + 44, y: y + 4, width: w - 68, height: 16))); y += 24 }
        if !outside.isHidden { put(outside, x: s8, w: w - s8 * 2, h: DT.Size.row); y += DT.Size.row }
        let listed = !order.isEmpty || !more.isHidden || !outside.isHidden
        rule.isHidden = !listed || facts.accounts.isEmpty
        if !rule.isHidden { y += s8; put(rule, x: s8 * 2, w: w - s8 * 4, h: 1); y += 1 + s8 }
        for a in facts.accounts { guard let r = lines[a.id] else { continue }; put(r, x: s8, w: w - s8 * 2, h: r.height); y += r.height }
        y += 4
        put(awake, x: s8, w: w - s8 * 2, h: awake.height); y += awake.height + s8
        let h = DT.Size.control
        var x = w - s8 * 2
        for b in [open, start] { let z = b.intrinsicContentSize.width; x -= z; put(b, x: x, w: z, h: h); x -= s8 }
        put(usage, x: s8, w: usage.intrinsicContentSize.width, h: h)
        return (out, y + h + s8 * 2)
    }
    var height: CGFloat { places().height }
    override func layout() {
        super.layout()
        for p in places().all { p.view.frame = p.frame }
    }

    /// Pictures: as if the pointer were on this account.
    func point(at account: String) { lines[account]?.forceHover = true }

    // MARK: Keys

    /// What the arrows go through, top to bottom.
    var stops: [NSView] {
        var out: [NSView] = strip.stops
        out += order
        if !outside.isHidden { out.append(outside) }
        for a in facts.accounts { if let r = lines[a.id] { out += r.stops } }
        out += awake.stops + [usage, start, open, gear]
        return out.filter { $0.acceptsFirstResponder }
    }
    /// ↑ and ↓. Returns whether it used the key.
    func move(_ by: Int) -> Bool {
        let s = stops
        guard !s.isEmpty, let window else { return false }
        KeyboardNav.begin()
        let i = s.firstIndex { $0 === window.firstResponder }
        let next = i.map { max(0, min(s.count - 1, $0 + by)) } ?? (by > 0 ? 0 : s.count - 1)
        window.makeFirstResponder(s[next])
        s[next].scrollToVisible(s[next].bounds)
        return true
    }
}

extension MRow {
    private static var lanternKey: UInt8 = 0
    /// The lantern in front of it, kept so that it moves from state to state.
    fileprivate var lantern: LanternView? {
        get { objc_getAssociatedObject(self, &Self.lanternKey) as? LanternView }
        set { objc_setAssociatedObject(self, &Self.lanternKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}

// MARK: - The strip

/// The painted paper at the top: one session that waits, or a verdict.
@MainActor
private final class PopoverStrip: NSView {
    var onOpen: ((UUID, NSView) -> Void)?
    private static let least: CGFloat = 104, left: CGFloat = 108, art: CGFloat = 104
    private let paper = ArtStrip("popover-paper", paper: "sessions"), drawing = ArtStrip("popover")
    private let lamp = LanternView(.idle, size: 84, hung: true)
    private let small = MWords("", font: DT.font(.footnote), color: DT.ink), title = MWords("", font: DT.font(.headline, .semibold), balanced: true), line = MWords("", font: DT.font(.footnote), color: DT.ink)
    private var code: CommandPaper?
    /// Where Deny and Allow once will stand.
    private lazy var answers = MButton("Open", style: .primary) { [weak self] in self?.go() }
    private var first: PopoverFacts.Session?
    private lazy var hit = Hit { [weak self] in self?.go() }

    init() {
        super.init(frame: .zero)
        title.maxLines = 2; line.maxLines = 4
        for v in [paper, drawing, lamp, hit, small, title, line, answers] as [NSView] { addSubview(v) }
        lamp.setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    var stops: [NSView] { first == nil ? [] : [answers] }
    private func go() { if let first { onOpen?(first.id, answers) } }

    func show(_ f: PopoverFacts) {
        if first?.id != f.waiting.first?.id { answers.cancelPress(); hit.cancelPress() }     // pressed for the one before
        first = f.waiting.first
        let quiet = first == nil && f.working.isEmpty
        paper.paper = first == nil ? "sessions" : "notifications"
        drawing.quiet = quiet
        lamp.set(first?.state ?? (quiet ? .idle : .working))
        small.isHidden = first == nil
        answers.isHidden = first == nil
        hit.isHidden = first == nil
        if let s = first {
            small.text = f.waiting.count > 1 ? "\(PopoverFacts.number(f.waiting.count)) sessions need you" : "Needs you"
            title.font = DT.font(.headline, .semibold)
            title.text = s.title
            line.text = [s.project, s.age == "now" ? "just now" : s.age].filter { !$0.isEmpty }.joined(separator: ", ") + ". " + s.line
            if let c = s.command {
                if code == nil { let v = CommandPaper(); code = v; addSubview(v) }
                code!.command = c
            } else { code?.removeFromSuperview(); code = nil }
            answers.accessibilityText = "Open \(s.title)"
        } else {
            code?.removeFromSuperview(); code = nil
            title.font = DT.verdict()
            (title.text, line.text) = f.verdict
        }
        needsLayout = true
    }

    private var inner: CGFloat { PopoverCard.width - Self.left - DT.Space.s16 }
    private func words() -> [(MWords, CGFloat)] {
        (small.isHidden ? [title, line] : [small, title, line]).map { ($0, $0.size(within: $0 === small ? inner - 28 : inner).height) }
    }
    private var said: CGFloat { max(Self.least, 24 + words().reduce(0) { $0 + $1.1 } + 12) }
    func height(_ w: CGFloat) -> CGFloat {
        guard first != nil else { return said }
        return said + (code.map { $0.height(within: w - 32) + 8 } ?? 0) + DT.Size.control + 16
    }
    override func layout() {
        super.layout()
        let w = bounds.width, words = words(), h = words.reduce(0) { $0 + $1.1 }, top = said
        paper.frame = bounds
        drawing.frame = NSRect(x: 0, y: 0, width: w, height: Self.art)
        lamp.frame = NSRect(x: 12, y: 4, width: 84, height: 84)
        var y = 24 + ((top - 36 - h) / 2).rounded()
        for (v, h) in words { v.frame = NSRect(x: Self.left, y: y, width: inner, height: h); y += h }
        hit.frame = NSRect(x: 0, y: 0, width: w, height: top)
        guard first != nil else { return }
        y = top
        if let code { let c = code.height(within: w - 32); code.frame = NSRect(x: 16, y: y, width: w - 32, height: c); y += c + 8 }
        let b = answers.intrinsicContentSize.width
        answers.frame = NSRect(x: w - 16 - b, y: y, width: b, height: DT.Size.control)
    }

    /// The words open the session as well.
    private final class Hit: MInteractiveView {
        init(_ go: @escaping () -> Void) { super.init(frame: .zero); onClick = go; isFocusable = false; setAccessibilityElement(false) }
        required init?(coder: NSCoder) { fatalError() }
        override func isAccessibilityElement() -> Bool { false }
        override func resetCursorRects() { if !isShutAway { addCursorRect(bounds, cursor: .pointingHand) } }
    }
}

/// The command on a slip of white paper, in full, broken between its words. Ten lines at most: what is longer ends in dots
/// and is read in the session.
@MainActor
private final class CommandPaper: NSView {
    var command = "" { didSet { if command != oldValue { words = command.components(separatedBy: "\n").map { MWords($0, font: DT.font(.mono), line: 18) } } } }
    private var words: [MWords] = [] { didSet { oldValue.forEach { $0.removeFromSuperview() }; words.forEach(addSubview); needsLayout = true } }
    private static let most = 10
    override var isFlipped: Bool { true }

    private func rows(_ width: CGFloat) -> [(MWords, CGFloat)] {
        var left = Self.most, out: [(MWords, CGFloat)] = []
        for w in words {
            w.maxLines = left
            let h = left > 0 ? w.size(within: width - 24).height : 0
            out.append((w, h))
            left -= Int((h / 18).rounded())
        }
        return out
    }
    func height(within width: CGFloat) -> CGFloat { rows(width).reduce(16) { $0 + $1.1 } }
    override func layout() {
        super.layout()
        var y: CGFloat = 8
        for (w, h) in rows(bounds.width) { w.frame = NSRect(x: 12, y: y, width: bounds.width - 24, height: h); w.isHidden = h == 0; y += h }
    }
    override func draw(_ dirtyRect: NSRect) { MDraw.shape(bounds, radius: DT.Radius.control, fill: DT.pop); MDraw.outline(bounds, radius: DT.Radius.control) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

// MARK: - An account

/// Its ring, its name, what its usage will do, and what is used. A click opens Usage at it; pointed at, a + starts a
/// session on it.
@MainActor
private final class AccountRow: MInteractiveView {
    let many: Bool
    var onAct: ((PopoverCard.Act, NSView) -> Void)?
    private var a: PopoverFacts.AccountLine
    private let ring: AccountRing
    private lazy var plus: MIconButton = MIconButton("plus", label: "New session on \(a.name)", size: .row) { [weak self] in guard let self else { return }; self.onAct?(.folders(self.a.id), self.plus) }
    private lazy var logIn: MButton = { let b = MButton("Log in", style: .secondary) { [weak self] in guard let self else { return }; self.onAct?(.logIn(self.a.id), self) }; b.inRow = true; return b }()

    init(_ a: PopoverFacts.AccountLine, many: Bool) {
        self.a = a
        self.many = many
        ring = AccountRing(a.crest, name: a.name, used: a.used ?? AccountRing.unknown, tight: a.tight, standing: a.standing, size: many ? 24 : 28)
        super.init(frame: .zero)
        onClick = { [weak self] in guard let self else { return }; self.onAct?(.account(self.a.id), self) }
        ring.setAccessibilityElement(false)
        for v in [ring, plus, logIn] as [NSView] { addSubview(v) }
        show(a)
    }
    required init?(coder: NSCoder) { fatalError() }

    var height: CGFloat { many ? DT.Size.field : DT.step(40, 44, 48) }
    var stops: [NSView] { [self, a.standing == .loggedOut ? logIn : plus] }

    func show(_ n: PopoverFacts.AccountLine) {
        a = n
        ring.show(crest: n.crest, name: n.name, used: n.used ?? AccountRing.unknown, tight: n.tight, standing: n.standing)
        logIn.isHidden = n.standing != .loggedOut
        plus.isHidden = n.standing == .loggedOut
        plus.accessibilityText = "New session on \(n.name)"
        plus.toolTip = "New session on \(n.name)"
        toolTip = n.tip.isEmpty ? nil : n.tip
        accessibilityText = "\(n.name), \(n.used.map { PlanShare.words(part: $0) + ", " } ?? "")\(n.spoken.isEmpty ? n.line : n.spoken)"
        sync()
        needsLayout = true
        needsDisplay = true
    }
    override func hoverChanged() { super.hoverChanged(); sync() }
    /// The + takes the number's place while you point at the row, or come by with the keyboard.
    private var offers: Bool { a.standing != .loggedOut && (isHovered || window?.firstResponder === plus || forceHover) }
    var forceHover = false { didSet { sync() } }
    private func sync() { plus.alphaValue = offers ? 1 : 0; needsDisplay = true }
    override func stateWash() -> DT.Wash? { looksPressed ? .pressed : isHovered || forceHover ? .hover : nil }
    override func hitTest(_ p: NSPoint) -> NSView? {
        let v = super.hitTest(p)
        return v === ring ? self : v
    }

    override func layout() {
        super.layout()
        let h = bounds.height, z = ring.size
        ring.frame = NSRect(x: 8 + (28 - z) / 2, y: ((h - z) / 2).rounded(), width: z, height: z)
        let b = logIn.intrinsicContentSize
        logIn.frame = NSRect(x: bounds.width - 8 - b.width, y: ((h - b.height) / 2).rounded(), width: b.width, height: b.height)
        let i = plus.intrinsicContentSize
        plus.frame = NSRect(x: bounds.width - 4 - i.width, y: ((h - i.height) / 2).rounded(), width: i.width, height: i.height)
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if !washIsLayer, let w = stateWash() { MDraw.shape(bounds, radius: DT.Radius.control, fill: w.color) }
        // under the sessions' names, whatever size the rings have
        let h = bounds.height, x: CGFloat = 8 + 28 + 8, out = a.standing == .loggedOut
        let number = out || offers ? "" : a.used.map { "\(PlanShare.whole($0 * 100))%" } ?? ""
        let font = DT.iowan(DT.TextStyle.headline.size), word = " used", small = DT.font(.footnote), n = number.isEmpty ? 0 : ceil(MType.line(number, font).width) + ceil(MType.line(word, small).width)
        let end = bounds.width - 8 - (out ? logIn.intrinsicContentSize.width : offers ? 24 : n)
        if n > 0 {
            // "38% used", on one line
            let big = MType.line(number, font), low = MType.line(word, small), w = ceil(low.width)
            let base = MType.baseline(big, top: 0, height: h) - MType.baseline(low, top: 0, height: 16)
            MDraw.words(number, in: NSRect(x: bounds.width - 8 - n, y: 0, width: n - w + 1, height: h), font: font, color: DT.ink)
            MDraw.words(word, in: NSRect(x: bounds.width - 8 - w, y: base, width: w + 1, height: 16), font: small, color: DT.ink3)
        }
        let colour = a.wants ? DT.needs : DT.ink3, room = end - 8 - x
        if many {
            let w = min(MDraw.words(a.name, in: NSRect(x: x, y: 0, width: room, height: h), font: DT.font(.body), color: DT.ink, overflow: .fade), room)
            MDraw.words(a.line, in: NSRect(x: x + w + 8, y: 0, width: max(0, room - w - 8), height: h), font: DT.font(.footnote), color: colour)
        } else {
            let top = DT.line(DT.TextStyle.body.size), low = DT.line(DT.TextStyle.footnote.size), y = ((h - top - low) / 2).rounded()
            MDraw.words(a.name, in: NSRect(x: x, y: y, width: room, height: top), font: DT.font(.body), color: DT.ink, overflow: .fade)
            MDraw.words(a.line, in: NSRect(x: x, y: y + top, width: room, height: low), font: DT.font(.footnote), color: colour)
        }
    }
}

// MARK: - Keep awake

@MainActor
private final class AwakeRow: NSView {
    var onChange: ((Bool) -> Void)?
    private let cup = ArtIcon("cup", size: 20, tint: DT.ink2)
    private let name = MWords("Keep the Mac awake", font: DT.font(.body)), line = MWords("", font: DT.font(.footnote), color: DT.ink3)
    private lazy var toggle = MToggle(label: "Keep the Mac awake") { [weak self] on in self?.onChange?(on) }

    init() {
        super.init(frame: .zero)
        for v in [cup, name, line, toggle] as [NSView] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    var stops: [NSView] { [toggle] }
    var height: CGFloat { line.isHidden ? DT.Size.rowTall : DT.Size.rowDouble }

    func show(_ a: PopoverFacts.Awake) {
        toggle.isOn = a.isOn
        toggle.isEnabled = a.refusal == nil
        toggle.disabledReason = a.refusal
        toggle.toolTip = a.isOn ? "Click to let your Mac sleep again" : "Also with the lid closed, so sessions keep working"
        cup.tint = a.isOn ? DT.ink : DT.ink2
        line.isHidden = a.line == nil
        line.text = a.line ?? ""
        line.color = a.wants ? DT.needs : DT.ink3
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let h = bounds.height, t = toggle.intrinsicContentSize, a = name.intrinsicContentSize.height, b = line.isHidden ? 0 : line.intrinsicContentSize.height
        cup.frame = NSRect(x: 12, y: ((h - 20) / 2).rounded(), width: 20, height: 20)
        let y = ((h - a - b) / 2).rounded(), w = bounds.width - 44 - t.width - 16
        name.frame = NSRect(x: 44, y: y, width: w, height: a)
        line.frame = NSRect(x: 44, y: y + a, width: w, height: b)
        toggle.frame = NSRect(x: bounds.width - 8 - t.width, y: ((h - t.height) / 2).rounded(), width: t.width, height: t.height)
    }
}
