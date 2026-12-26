import AppKit

/// The thirty project drawings, to choose one from (sheets.js, `icon`): a small board that opens at the lantern or the
/// control it was asked from. The arrow keys go over it, Return takes one, Esc leaves things as they were.
@MainActor final class DrawingPicker: NSView {
    private let cells: [MIconButton]
    private var at: Int
    private let choose: (String) -> Void
    private static let columns = 10, gap: CGFloat = 2

    static func present(_ now: String, from view: NSView, choose: @escaping (String) -> Void) {
        let p = DrawingPicker(now, choose: choose), z = p.intrinsicContentSize
        guard MPopover.present(p, from: view, width: z.width + DT.Space.s16, inset: DT.Space.s8) != nil else { return }
        p.window?.makeFirstResponder(p)
    }

    init(_ now: String, choose: @escaping (String) -> Void) {
        self.choose = choose
        cells = Faces.drawings.map { d in
            let b = MIconButton(d, label: Self.spoken(d))
            b.iconSize = 18
            b.isSelected = d == now
            b.isFocusable = false
            return b
        }
        at = Faces.drawings.firstIndex(of: now) ?? 0
        super.init(frame: .zero)
        for (i, c) in cells.enumerated() { addSubview(c); c.onClick = { [weak self] in self?.take(i) } }
        setAccessibilityElement(false); setAccessibilityRole(.group); setAccessibilityLabel("Drawings")
    }
    required init?(coder: NSCoder) { fatalError() }

    static func spoken(_ d: String) -> String { let w = d.replacingOccurrences(of: "p-", with: ""); return w.prefix(1).uppercased() + w.dropFirst() }

    private func take(_ i: Int) {
        for (n, c) in cells.enumerated() { c.isSelected = n == i }
        at = i
        choose(Faces.drawings[i])
        MPopover.current?.dismiss()
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize {
        let z = DT.Size.iconButton, rows = (cells.count + Self.columns - 1) / Self.columns
        return NSSize(width: CGFloat(Self.columns) * (z + Self.gap) - Self.gap, height: CGFloat(rows) * (z + Self.gap) - Self.gap)
    }
    override func layout() {
        super.layout()
        let z = DT.Size.iconButton
        for (i, c) in cells.enumerated() { c.frame = NSRect(x: CGFloat(i % Self.columns) * (z + Self.gap), y: CGFloat(i / Self.columns) * (z + Self.gap), width: z, height: z) }
    }
    override func keyDown(with event: NSEvent) {
        let step = [123: -1, 124: 1, 125: Self.columns, 126: -Self.columns][Int(event.keyCode)]
        if let step {
            cells[at].forceFocusRing = false
            at = max(0, min(cells.count - 1, at + step))
            cells[at].forceFocusRing = true
        } else if [36, 49, 76].contains(event.keyCode) { take(at) } else { super.keyDown(with: event) }
    }
}
