import AppKit

/// A terminal in the tour: lines in the terminal's own font and colours, broken where a terminal breaks them, the last ones
/// in sight. Nothing runs behind it. The lines of a question can be pressed, as their numbers can.
@MainActor final class TourScreen: NSView, MHoverAware {
    var lines: [TourLine] = [] { didSet { if lines != oldValue { needsDisplay = true; window?.invalidateCursorRects(for: self); setAccessibilityValue(words) } } }
    var onAct: ((TourLine.Act) -> Void)?
    var onClick: (() -> Void)?
    /// Wide as it will be when a movement ends, so that the words don't break anew on the way.
    var settled: CGFloat? { didSet { if settled != oldValue { needsDisplay = true } } }
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }

    /// At its sides; 0: what holds it has margins of its own.
    private let inset: CGFloat

    init(inset: CGFloat = PaneMeasure.side) {
        self.inset = inset
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Terminal")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    private var words: String { lines.map { $0.runs.map(\.text).joined() }.joined(separator: "\n") }

    // MARK: Rows

    private var font: NSFont { DT.terminalFont(13) }
    private static func bold(_ f: NSFont) -> NSFont { NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(.bold), size: f.pointSize) ?? f }
    /// These words written once on another thread: who comes here before any terminal was open would wait for the fonts of
    /// their signs in the middle of the first movement.
    static func warm(_ words: String) {
        let f = DT.terminalFont(13), b = bold(f)
        DispatchQueue.global(qos: .userInitiated).async {
            _ = ArtCanvas.image(CGSize(width: 64, height: 32), scale: 2) { c in
                for font in [f, b] {
                    c.textPosition = CGPoint(x: 0, y: 16)
                    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: words, attributes: [.font: font])), c)
                }
            }
        }
    }
    private var row: CGFloat { let f = font as CTFont; return ceil(CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f)) }
    private var one: CGFloat { MType.line("0", font).width }
    private struct Row { var line: Int; var runs: [TourLine.Run]; var rule = false }

    private func rows(_ width: CGFloat) -> [Row] {
        let cols = max(12, Int(width / one))
        var out: [Row] = []
        for (i, l) in lines.enumerated() {
            if l.isRule { out.append(Row(line: i, runs: [], rule: true)); continue }
            // Claude breaks its own words between them and goes on under where they began; a command goes on at the edge
            let text = l.runs.map(\.text).joined(), said = l.act != nil || text.first.map { "●❯".contains($0) } ?? false, hang = said ? "  " : ""
            var now: [TourLine.Run] = [], n = 0
            func turn() { out.append(Row(line: i, runs: now)); now = hang.isEmpty ? [] : [.init(text: hang)]; n = hang.count }
            for r in l.runs {
                var rest = Substring(r.text)
                while !rest.isEmpty {
                    let room = cols - n
                    if rest.count <= room { now.append(.init(text: String(rest), ink: r.ink, bold: r.bold)); n += rest.count; break }
                    var part = rest.prefix(room)
                    if said, rest.dropFirst(part.count).first != " ", let s = part.lastIndex(of: " ") { part = rest[..<s] } else if said, !part.contains(" "), n > hang.count { part = rest.prefix(0) }
                    if !part.isEmpty { now.append(.init(text: String(part), ink: r.ink, bold: r.bold)) }
                    rest = rest.dropFirst(part.count)
                    if said { rest = rest.drop { $0 == " " } }
                    turn()
                }
            }
            out.append(Row(line: i, runs: now))
        }
        return out
    }
    /// As high as all of it is.
    func height(within w: CGFloat) -> CGFloat { CGFloat(rows(w - inset * 2).count) * row + PaneMeasure.top + PaneMeasure.bottom }
    /// The rows in sight, and how far down each stands.
    private func seen() -> [(row: Row, y: CGFloat)] {
        let all = rows((settled ?? bounds.width) - inset * 2), h = row, room = max(1, Int((bounds.height - PaneMeasure.top - PaneMeasure.bottom) / h))
        return all.suffix(room).enumerated().map { ($1, PaneMeasure.top + CGFloat($0) * h) }
    }

    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        let theme = DT.terminalTheme(for: effectiveAppearance), f = font, h = row, w = one, bold = Self.bold(f)
        func ink(_ i: TourLine.Ink) -> NSColor {
            switch i {
            case .plain: return theme.foreground
            case .dim: return theme.ansi[8]
            case .bad: return theme.ansi[1]
            case .good: return theme.ansi[2]
            case .yellow: return theme.ansi[3]
            case .blue: return theme.ansi[4]
            case .purple: return theme.ansi[5]
            }
        }
        for (r, y) in seen() {
            if r.rule {
                theme.ansi[8].setFill()
                NSRect(x: inset, y: (y + h / 2).rounded(), width: min(bounds.width - inset * 2, w * 52), height: 1).fill()
                continue
            }
            if hovered == r.line { MDraw.shape(NSRect(x: inset - DT.Space.s4, y: y, width: bounds.width - inset * 2 + DT.Space.s8, height: h), radius: DT.Radius.small, fill: DT.Wash.hover.color) }
            var x = inset
            for q in r.runs {
                MDraw.words(q.text, in: NSRect(x: x, y: y, width: CGFloat(q.text.count) * w + w, height: h), font: q.bold ? bold : f, color: ink(q.ink))
                x += CGFloat(q.text.count) * w
            }
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    // MARK: Pressing

    private func act(at p: NSPoint) -> (line: Int, act: TourLine.Act)? {
        guard let r = seen().last(where: { p.y >= $0.y && p.y < $0.y + row })?.row, let a = lines[r.line].act else { return nil }
        return (r.line, a)
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { hovered = p.flatMap { act(at: $0)?.line } }
    override func mouseDown(with e: NSEvent) { onClick?() }
    override func mouseUp(with e: NSEvent) { if let a = act(at: convert(e.locationInWindow, from: nil)) { onAct?(a.act) } }
    override func resetCursorRects() { if isShutAway { return }; let h = row; for (r, y) in seen() where lines[r.line].act != nil { addCursorRect(NSRect(x: 0, y: y, width: bounds.width, height: h), cursor: .pointingHand) } }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        lines.compactMap { l in l.act.map { a in NSAccessibilityCustomAction(name: a == .yes ? "Yes" : "No") { [weak self] in self?.onAct?(a); return true } } }
    }
}
