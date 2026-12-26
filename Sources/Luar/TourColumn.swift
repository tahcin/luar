import AppKit

// The words of a stop: a title, one or two short lines, the keys that work here, and the buttons. They stand on the roofs as
// in the first run, so the buttons are in the same place at every stop.

@MainActor final class TourColumn: NSView, MGrounded {
    enum Ask { case go, back, close, key(Commands.ID), link(String) }
    var ground: Ground? { .paper }
    let stop: TourStop
    private(set) var say: TourSay
    private let title: MWords, lead: MWords
    private var keys: [TourKey] = []
    private var fine: PageSentence?
    let go: MButton
    private let close: MButton
    private(set) var back: MButton?
    private let press: (Ask) -> Void

    init(_ stop: TourStop, _ say: TourSay, press: @escaping (Ask) -> Void) {
        self.stop = stop; self.say = say; self.press = press
        title = MWords(say.title, font: DT.display(), line: 40, balanced: true)
        lead = MWords(say.lead, font: DT.lead(), color: DT.ink2, line: 22)
        go = MButton(say.go, style: .primary, shortcut: "↩") { press(.go) }
        close = MButton("Close", style: .ghost) { press(.close) }
        super.init(frame: .zero)
        wantsLayer = true
        go.plainKeys = true
        close.toolTip = "Back to where you were (Esc)"
        title.setAccessibilityRole(.staticText)
        for v in [title, lead, go, close] as [NSView] { addSubview(v) }
        keys = say.keys.map { k in TourKey(k) { press(.key(k.command)) } }
        keys.forEach(addSubview)
        if stop != .lanterns { let b = MButton("Back", style: .ghost, symbol: "back") { press(.back) }; b.edgeAlignment = .trailing; back = b; addSubview(b) }
        setFine(say.fine)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    /// Only its parts take clicks: between them the window can be moved.
    override func hitTest(_ point: NSPoint) -> NSView? { let v = super.hitTest(point); return v === self ? nil : v }

    private func setFine(_ p: [TourSay.Piece]) {
        guard !p.isEmpty else { fine?.removeFromSuperview(); fine = nil; return }
        if let fine { fine.pieces = p; return }
        let s = PageSentence(p, font: DT.font(.body), line: 18)
        s.onLink = { [press] id, _ in press(.link(id)) }
        fine = s
        addSubview(s)
    }
    /// The same stop, saying something else.
    func show(_ n: TourSay) {
        let was = say, moves = MMotion.canAnimate(self)
        say = n
        if n.lead != was.lead { if moves { MMotion.crossfade(lead) }; lead.text = n.lead }
        if n.fine != was.fine { let first = fine == nil; setFine(n.fine); if first, moves, let fine { MMotion.appear(fine, duration: DT.Motion.slow) } }
    }

    /// In the order of Tab, after the main button: what is beside it, the keys, the links.
    var stops: [NSView] {
        [go, close, back].compactMap { $0 } + keys as [NSView] + (fine.map { s in s.pieces.compactMap { p in if case .link(_, let id) = p { return s.link(id) }; return nil } } ?? [])
    }

    /// Puts everything under each other and returns the height. What doesn't fit in `most` is left out: first the small print.
    func lay(_ p: TourPlan, most: CGFloat) -> CGFloat {
        let w = p.words, gap: CGFloat = p.tiny ? DT.Space.s16 : DT.Space.s24
        title.font = p.tiny ? DT.serif(24, .semibold) : p.W < 1080 ? DT.verdict() : DT.display()   // design-lint:allow the title in the smallest window
        title.line = p.tiny ? 29 : p.W < 1080 ? 34 : 40
        lead.line = p.tiny ? 20 : 22
        lead.font = p.tiny ? DT.font(.body) : DT.lead()
        let th = title.size(within: w + DT.Space.s4).height, lh = lead.size(within: OnbColumn.unorphaned(lead.text, lead.font, w)).height
        let rows = flow(w, place: nil), kh = keys.isEmpty ? 0 : DT.Space.s12 + rows, fh = fine.map { DT.Space.s12 + $0.height(within: w) } ?? 0
        let fits = th + DT.Space.s8 + lh + kh + fh + gap + DT.Size.control <= most
        fine?.isHidden = !fits
        var y: CGFloat = 0
        // a hair wider: the design sets this size a little closer than the font does
        title.frame = NSRect(x: 0, y: 0, width: w + DT.Space.s4, height: th); y = th + DT.Space.s8
        lead.frame = NSRect(x: 0, y: y, width: w, height: lh); y += lh
        if !keys.isEmpty { y += DT.Space.s12; _ = flow(w, place: y); y += rows }
        if fits, let fine { fine.frame = NSRect(x: 0, y: y + DT.Space.s12, width: w, height: fh - DT.Space.s12); y += fh }
        y += gap
        let g = go.intrinsicContentSize, c = close.intrinsicContentSize
        go.frame = NSRect(x: 0, y: y, width: g.width, height: g.height)
        close.frame = NSRect(x: g.width + DT.Space.s8, y: y, width: c.width, height: c.height)
        if let back { let b = back.intrinsicContentSize; back.frame = NSRect(x: w - b.width + DT.Space.s8, y: y, width: b.width, height: b.height) }
        return y + g.height
    }
    /// The keys beside each other, in as many lines as they need.
    private func flow(_ w: CGFloat, place y0: CGFloat?) -> CGFloat {
        var x: CGFloat = 0, y: CGFloat = 0
        let h = DT.Size.controlInRow
        for k in keys {
            let z = k.intrinsicContentSize.width
            if x > 0, x + z > w + TourKey.air { x = 0; y += h + DT.Space.s4 }
            if let y0 { k.frame = NSRect(x: x - TourKey.air, y: y0 + y, width: z, height: h) }
            x += z + DT.Space.s4
        }
        return keys.isEmpty ? 0 : y + h
    }
}

/// A key and what it does here. Pressing it here does the same.
@MainActor final class TourKey: MInteractiveView {
    static let air: CGFloat = 6
    private let caps: [String], word: String
    init(_ k: TourSay.Key, _ press: @escaping () -> Void) {
        // "⌥⌘→" is three keys
        caps = k.keys.map(String.init); word = k.word
        super.init(frame: .zero)
        onClick = press
        accessibilityText = "\(k.word), \(k.keys)"
    }
    required init?(coder: NSCoder) { fatalError() }
    private var keysWidth: CGFloat { caps.reduce(0) { $0 + MKeyCap.width($1) + 2 } }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.air * 2 + keysWidth + 4 + ceil(MType.width(word, DT.font(.body))), height: DT.Size.controlInRow) }
    override func stateWash() -> DT.Wash? { looksPressed ? .pressed : isHovered ? .hover : nil }
    override var washRadius: CGFloat { DT.Radius.tile }
    override func draw(_ dirtyRect: NSRect) {
        if !washIsLayer, let w = stateWash() { MDraw.shape(bounds, radius: washRadius, fill: w.color) }
        var x = Self.air
        let z = DT.Size.keyCap
        for c in caps { let w = MKeyCap.width(c); MKeyCap.draw(c, in: NSRect(x: x, y: ((bounds.height - z) / 2).rounded(), width: w, height: z), color: DT.ink2, border: DT.ink4); x += w + 2 }
        MDraw.words(word, in: NSRect(x: x + 4, y: 0, width: bounds.width - x - 4, height: bounds.height), font: DT.font(.body), color: isHovered ? DT.ink : DT.ink2)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}
