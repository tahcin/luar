import AppKit

// Home's greeting, with the person's name in it when they gave one, and the one line that asks for it.
//
//   Good afternoon, Mira                       34 serif on one line. A long name makes the line smaller, down to 26; a longer
//                                              one is left out rather than cut or broken
//   Good afternoon  What should I call you? ×  only until it is answered; the cross answers for good
//   Good afternoon, |Mira                      written right where it will stand. Return, or going elsewhere, keeps it
//
// What stays stands still, what is new comes up in its place.

@MainActor final class HomeGreeting: NSView, PanelFits {
    /// The answer to the question; nil: they would rather not.
    var onAnswer: ((String?) -> Void)?
    /// It needs another height, or gives some back.
    var onHeight: (() -> Void)?

    private enum Mode { case greets, asks, writes }
    private var mode = Mode.greets
    private(set) var words = "", name: String?
    private var asks = false
    /// What the moon takes at the line's end.
    private static let end: CGFloat = 37 + DT.Space.s12
    static let line: CGFloat = 40, sizes: [CGFloat] = [34, 32, 30, 28, 26]
    /// Under the greeting, where there is no room beside it.
    private static let second: CGFloat = 36, least: CGFloat = 200

    private var head = Piece(), rest = Piece()
    private var question: Question?, cross: MIconButton?, field: NameField?, done: MIconButton?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for v in [head, rest] { addSubview(v) }
        rest.setAccessibilityElement(false)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    // MARK: What it says

    /// The whole of it as it stands now.
    var said: String { head.text + rest.text }
    var size: CGFloat { head.size }
    var isAsking: Bool { mode != .greets }

    func show(_ words: String, name: String?, asks: Bool) {
        guard words != self.words || name != self.name || asks != self.asks else { return }
        (self.words, self.name, self.asks) = (words, name, asks)
        // written right there: an hour that passes doesn't take the pen away
        if mode == .writes, asks { return }
        turn(asks ? .asks : .greets)
    }
    /// Greeting, question, field: one takes the other's place.
    private func turn(_ m: Mode) {
        let old = [question, cross, field, done] as [NSView?], was = mode, tall = height(within: bounds.width), wrote = field.map { convert($0.field.bounds, from: $0.field).minY < Self.line } ?? false
        mode = m
        // the pen comes where the question stood: that is gone first
        if m != .asks { leave(question, quick: m == .writes); leave(cross, quick: m == .writes); question = nil; cross = nil }
        if m != .writes { field?.onLeave = nil; field.map { leave($0, quick: wrote && m == .greets) }; leave(done); field = nil; done = nil }
        switch m {
        case .greets: break
        case .asks where question != nil: break   // only the hour is another
        case .asks:
            let q = Question { [weak self] in self?.write() }, x = MIconButton("xmark", label: "Don’t ask what to call me", size: .row) { [weak self] in self?.onAnswer?(nil) }
            x.iconSize = 12
            question = q; cross = x
            for v in [q, x] as [NSView] { addSubview(v) }
            warmSoon()
        case .writes:
            let f = NameField(You.suggested ?? "", size: Self.sizes[0]), d = MIconButton("check", label: "Done (↩)", size: .row) { [weak self] in self?.keep() }
            f.onSubmit = { [weak self] _ in self?.keep() }
            f.onCancel = { [weak self] in self?.turn(.asks); self?.question.map { q in if KeyboardNav.active { self?.window?.makeFirstResponder(q) } }; return true }
            // going elsewhere keeps what was written; what only stood there already is nobody's answer
            f.onLeave = { [weak self, weak f] in if f?.wasWritten == true { self?.keep() } else { self?.turn(.asks) } }
            field = f; done = d
            for v in [f, d] as [NSView] { addSubview(v) }
        }
        place(animated: true, settles: was == .writes && wrote)
        for v in [question, cross, field, done] as [NSView?] where !old.contains(where: { $0 === v }) { if let v { v.wantsLayer = true; MMotion.appear(v, duration: DT.Motion.make) } }
        if abs(height(within: bounds.width) - tall) > 0.5 { onHeight?() }
        if m == .writes { field?.focus(); field?.field.currentEditor()?.selectAll(nil) }
    }
    func write() { if mode == .asks { turn(.writes) } }
    /// While they read the question: as soon as nobody has typed or clicked for a moment.
    private func warmSoon() {
        guard !NameField.isWarm else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.mode == .asks, let w = self.window, w.isVisible else { return }
                if InputActivity.quiet(0.5) { NameField.warm() } else { self.warmSoon() }
            }
        }
    }
    private func keep() {
        guard mode == .writes, let f = field else { return }
        f.onLeave = nil
        let s = You.tidy(f.stringValue), had = window?.firstResponder.flatMap { ($0 as? NSTextView)?.delegate as? NSView }?.isDescendant(of: f) == true
        onAnswer?(s)
        if mode == .writes { asks = false; name = s; turn(.greets) }   // nobody told us otherwise
        if had { onKept?() }
    }
    /// The keyboard was in the field and is free now.
    var onKept: (() -> Void)?
    private func leave(_ v: NSView?, quick: Bool = false) {
        guard let v else { return }
        if quick { v.removeFromSuperview() } else { MMotion.fadeAway(v) }
    }

    // MARK: Where it stands

    /// The largest size at which the whole line has room, and the line without the name when none has.
    static func fit(_ words: String, _ name: String?, _ room: CGFloat) -> (size: CGFloat, line: You.Greeting) {
        if name != nil {
            let g = You.greeted(words, name)
            for z in sizes { if width(g, z) <= room { return (z, g) } }
        }
        return (sizes[0], You.greeted(words, nil))
    }
    static func width(_ g: You.Greeting, _ z: CGFloat) -> CGFloat { MType.line(g.words, DT.serif(z, .semibold)).width + (g.rest.isEmpty ? 0 : MType.line(g.rest, DT.serif(z, .semibold)).width) }

    private func isBeside(_ w: CGFloat) -> Bool {
        let room = w - Self.end - Self.width(You.greeted(words, nil), Self.sizes[0])
        switch mode {
        case .greets: return true
        case .asks: return room >= DT.Space.s16 + Question.width + DT.Size.iconButtonInRow
        case .writes: return room >= Self.least + DT.Size.iconButtonInRow
        }
    }
    func height(within w: CGFloat) -> CGFloat { mode == .greets || isBeside(w) ? Self.line : Self.line + Self.second }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height(within: bounds.width)) }

    override func setFrameSize(_ s: NSSize) { let moved = s != frame.size; super.setFrameSize(s); if moved { place(animated: false) } }
    private func place(animated: Bool, settles: Bool = false) {
        let w = bounds.width
        guard w > 1 else { return }
        let beside = isBeside(w), f = mode == .greets ? Self.fit(words, name, w - Self.end) : (size: Self.sizes[0], line: You.greeted(words, nil))
        let moves = animated && MMotion.canAnimate(self)
        var line = f.line
        if mode == .writes, beside { line = .init(words: line.words, rest: ",") }
        set(&head, line.words, f.size, x: 0, spoken: line.all.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }, moves: moves)
        let x = MType.line(line.words, DT.serif(f.size, .semibold)).width
        // written there a moment ago: the letters stay, only the line under them goes
        set(&rest, line.rest, f.size, x: x, spoken: nil, moves: moves, still: settles || mode == .writes)
        let b = DT.Size.iconButtonInRow
        if let question, let cross {
            let z = Question.size, y = beside ? Self.base(34) - Question.up : Self.line + DT.Space.s2
            question.frame = NSRect(x: (beside ? x + DT.Space.s16 : 0) - Question.air, y: y, width: z.width, height: z.height)
            cross.frame = NSRect(x: question.frame.maxX, y: (question.frame.midY - b / 2).rounded(), width: b, height: b)
        }
        if let field, let done {
            let from = beside ? x + MType.line(", ", DT.display()).width : 0, to = beside ? w - Self.end : min(w - Self.end, 320)
            field.size = beside ? 34 : 22
            field.base = beside ? Self.base(34) : 24
            field.frame = NSRect(x: from.rounded(), y: beside ? 0 : Self.line, width: to - from - b - DT.Space.s4, height: beside ? Self.line + 4 : Self.second - DT.Space.s4)
            done.frame = NSRect(x: to - b, y: (field.frame.midY - b / 2).rounded(), width: b, height: b)
        }
    }
    /// Its baseline in the first line, the same for every size.
    static func base(_ z: CGFloat) -> CGFloat { MType.baseline(MType.line("x", DT.display()), top: 0, height: line).rounded() }

    private func set(_ p: inout Piece, _ text: String, _ size: CGFloat, x: CGFloat, spoken: String?, moves: Bool, still: Bool = false) {
        let old = p
        if text != old.text, moves {
            let new = Piece()
            addSubview(new)
            new.show(text, size, x: x, on: Self.base(size))
            old.setAccessibilityElement(false)
            if still { old.removeFromSuperview() } else {
                MMotion.exit(old, offsetY: -DT.Space.s8, duration: DT.Motion.slide) { [weak old] in old?.removeFromSuperview() }
                MMotion.enter(new, offsetY: DT.Space.s12, duration: DT.Motion.step, after: old.text.isEmpty ? 0 : 0.06)
            }
            p = new
        } else {
            let was = old.size, wasX = old.frame.minX
            old.show(text, size, x: x, on: Self.base(size))
            if moves, was != size || abs(wasX - old.frame.minX) > 0.5, was > 0, !text.isEmpty { old.grow(from: was / size, dx: wasX - old.frame.minX, on: Self.base(size)) }
        }
        p.setAccessibilityElement(spoken != nil)
        if let spoken { p.setAccessibilityRole(.staticText); p.setAccessibilityValue(spoken) }
    }

    // MARK: Its parts

    /// Words on the greeting's line. There is air around them: some scripts stand higher and hang lower than ours.
    final class Piece: NSView {
        private(set) var text = "", size: CGFloat = 34
        private var base: CGFloat = 0
        static let up: CGFloat = 20, down: CGFloat = 20, side: CGFloat = 6
        init() { super.init(frame: .zero); wantsLayer = true }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var clipsToBounds: Bool { get { false } set {} }
        func show(_ s: String, _ z: CGFloat, x: CGFloat, on b: CGFloat) {
            if s != text || z != size { text = s; size = z; needsDisplay = true }
            base = b
            let w = MType.line(s, DT.serif(z, .semibold)).width
            frame = NSRect(x: x - Self.side, y: -Self.up, width: ceil(w) + Self.side * 2, height: HomeGreeting.line + Self.up + Self.down)
        }
        override func draw(_ dirtyRect: NSRect) {
            let font = DT.serif(size, .semibold), l = MType.line(text, font), h = HomeGreeting.line
            MDraw.words(text, in: NSRect(x: Self.side, y: Self.up + base - MType.baseline(l, top: 0, height: h), width: ceil(l.width) + 1, height: h), font: font, color: DT.ink, line: h)
        }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        /// It was `k` times this size a moment ago.
        func grow(from k: CGFloat, dx: CGFloat, on b: CGFloat) {
            guard let layer else { return }
            // about the left end of its baseline
            let px = Self.side, py = Self.up + b
            var t = CATransform3DMakeTranslation(px * (1 - k) + dx, py * (1 - k), 0)
            t = CATransform3DScale(t, k, k, 1)
            MMotion.run(layer, "transform", from: t, to: CATransform3DIdentity, duration: DT.Motion.step, key: "hello.size")
        }
    }

    /// "What should I call you?", in the greeting's own hand, paler and smaller.
    final class Question: MInteractiveView {
        static let words = "What should I call you?", air = DT.Space.s4
        static var font: NSFont { DT.aside() }
        static var width: CGFloat { ceil(MType.line(words, font).width) + air * 2 }
        static var size: NSSize { NSSize(width: width, height: 28) }
        /// From its top to its baseline.
        static var up: CGFloat { MType.baseline(MType.line(words, font), top: 0, height: 28).rounded() }
        init(_ go: @escaping () -> Void) {
            super.init(frame: .zero)
            onClick = go
            accessibilityText = Self.words
        }
        required init?(coder: NSCoder) { fatalError() }
        override var focusRadius: CGFloat? { DT.Radius.tile }
        override func draw(_ dirtyRect: NSRect) {
            let on = isHovered || isPressed
            MDraw.words(Self.words, in: NSRect(x: Self.air, y: 0, width: bounds.width, height: 28), font: Self.font, color: on ? DT.ink : DT.ink2, line: 28)
            (on ? DT.ink : DT.ink4).setFill()
            NSRect(x: Self.air, y: Self.up + 4, width: bounds.width - Self.air * 2, height: 1).fill()
        }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    }

    #if DEBUG
    var parts: (question: Question?, cross: MIconButton?, field: NameField?) { (question, cross, field) }
    var frames: [NSRect] { [head.frame, rest.frame, question?.frame ?? .zero, cross?.frame ?? .zero, field?.frame ?? .zero] }
    #endif
}

/// A name being written: large letters on whatever paper it stands on, with nothing around them but a line under them.
@MainActor final class NameField: MTextField {
    var size: CGFloat { didSet { if size != oldValue { dress() } } }
    /// Where its letters stand, from its top; nil: in the middle.
    var base: CGFloat? { didSet { needsLayout = true } }
    var isLined = true
    var onLeave: (() -> Void)?
    private(set) var wasWritten = false

    init(_ name: String, size: CGFloat, placeholder: String = "") {
        self.size = size
        super.init(placeholder: placeholder, text: name)
        field.alignment = .left   // a name that is written the other way begins here too
        field.setAccessibilityLabel(HomeGreeting.Question.words)
        hint = placeholder
        dress()
    }
    required init?(coder: NSCoder) { fatalError() }
    private var hint = ""
    private func dress() {
        field.font = DT.serif(size, .semibold)
        field.placeholderAttributedString = NSAttributedString(string: hint, attributes: [.font: DT.serif(size), .foregroundColor: DT.ink3])
        needsLayout = true
    }
    override var leadingInset: CGFloat { -2 }
    override var trailingInset: CGFloat { 0 }
    override func layout() {
        super.layout()
        if let base { field.frame.origin.y = (base - field.firstBaselineOffsetFromTop).rounded() }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard isLined else { return }
        (isFocused ? DT.ink : DT.ink4).setFill()
        NSRect(x: 0, y: bounds.height - 1.5, width: bounds.width, height: 1.5).fill()
    }
    override func focusChanged() { if !isFocused { onLeave?() } }

    /// The first field a program writes in has a good deal to fetch from macOS. Done in a window nobody sees, while nothing
    /// moves and before anybody presses, so that the keyboard, and whoever listens to the page, stay where they are.
    private(set) static var isWarm = false
    static func warm() {
        guard !isWarm else { return }
        isWarm = true
        #if DEBUG
        if ProcessInfo.processInfo.environment["LUAR_COLD"] == "1" { return }
        let began = CACurrentMediaTime()
        defer { warmed = CACurrentMediaTime() - began }
        #endif
        let w = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 320, height: 60), styleMask: [.borderless], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        let f = NameField("", size: 24, placeholder: "Your name")
        f.frame = NSRect(x: 0, y: 0, width: 300, height: 44)
        w.contentView?.addSubview(f)
        f.focus()
        w.makeFirstResponder(nil)
    }
    #if DEBUG
    static var warmed = 0.0
    #endif
    override func controlTextDidChange(_ obj: Notification) {
        wasWritten = true
        // no longer than is kept; a letter still being put together is left alone
        if stringValue.count > You.longest, let e = field.currentEditor() as? NSTextView, !e.hasMarkedText() {
            let at = e.selectedRange().location
            field.stringValue = String(stringValue.prefix(You.longest))
            e.selectedRange = NSRange(location: min(at, field.stringValue.utf16.count), length: 0)
        }
        super.controlTextDidChange(obj)
    }
}
