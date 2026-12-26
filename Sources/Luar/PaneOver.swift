import AppKit

// What floats over a terminal in the new window. None of it ever moves the terminal or takes room from it:
//
//   PaneSlipView   something stands in the way: one sentence, one button, under the header
//   EditedCard     the files the last turn changed; opens upward from the status bar when it is asked for
//   PaneFind       ⌘F

// MARK: - The slip

@MainActor final class PaneSlipView: MPaper {
    static let height: CGFloat = 36
    let slip: PaneSlip, account: PaneFacts.Face?
    private let words: MWords
    private var sign: NSView?
    private var button: MButton?
    private var away: MIconButton?

    init(_ slip: PaneSlip, account: PaneFacts.Face?, act: @escaping (PaneSlip.Action, NSView) -> Void, dismiss: @escaping () -> Void) {
        self.slip = slip; self.account = account
        words = MWords(slip.text, font: DT.font(.body))
        super.init(lift: .sheet, radius: DT.Radius.control)
        switch slip.sign {
        case .account: if let account { sign = Face(account) }
        case .stopped: sign = LanternView(.stopped, size: DT.Size.lantern)
        case .none: break
        }
        if let title = slip.button, let action = slip.action {
            let b = MButton(title, style: .primary)
            b.onClick = { [weak b] in if let b { act(action, b) } }
            button = b
        }
        if slip.dismissible { away = MIconButton("close", label: "Not now") { dismiss() } }
        for v in [sign, words, away, button].compactMap({ $0 }) { addSubview(v) }
        words.toolTip = slip.text
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(slip.text)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height
        func put(_ v: NSView, _ x: CGFloat, _ s: NSSize) { v.frame = NSRect(x: x, y: ((h - s.height) / 2).rounded(), width: s.width, height: s.height) }
        var x = DT.Space.s8, right = bounds.width - DT.Space.s4
        if let sign { let s = NSSize(width: DT.Size.avatar, height: DT.Size.avatar); put(sign, x, sign is LanternView ? sign.intrinsicContentSize : s); x += DT.Size.avatar + DT.Space.s8 } else { x += DT.Space.s4 }
        if let button { let s = button.intrinsicContentSize; put(button, right - s.width, s); right -= s.width + DT.Space.s4 }
        if let away { let s = away.intrinsicContentSize; put(away, right - s.width, s); right -= s.width }
        let room = max(0, right - x - DT.Space.s8)
        words.text = ceil(MType.line(slip.text, words.font).width) <= room ? slip.text : slip.short ?? slip.text
        put(words, x, NSSize(width: room, height: words.intrinsicContentSize.height))
    }

    private final class Face: NSView {
        let face: PaneFacts.Face
        init(_ f: PaneFacts.Face) { face = f; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { PaneAccount.paint(face, in: bounds) }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}

// MARK: - Edited files

@MainActor final class EditedCard: MPaper {
    static let most = 7, widest: CGFloat = 400
    private let rows: [NSView]
    var onFile: ((String) -> Void)?
    var onMore: (() -> Void)?

    init(_ files: [SessionTurns.File], root: String, counted: Bool) {
        var rows: [NSView] = []
        let more = files.count - Self.most
        for f in files.prefix(Self.most) { rows.append(Row(TurnChanges.display(f.path, root: root), file: f, counted: counted)) }
        if more > 0 { rows.append(Row("\(more) more", file: nil, counted: false)) }
        self.rows = rows
        super.init(lift: .floating, radius: DT.Radius.card)
        for case let r as Row in rows {
            r.onClick = { [weak self, weak r] in if let f = r?.file { self?.onFile?(f.path) } else { self?.onMore?() } }
            addSubview(r)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Edited files")
    }
    required init?(coder: NSCoder) { fatalError() }

    var height: CGFloat { CGFloat(rows.count) * DT.Size.row + DT.Space.s4 * 2 }
    override func layout() {
        super.layout()
        for (i, r) in rows.enumerated() {
            r.frame = NSRect(x: DT.Space.s4, y: DT.Space.s4 + CGFloat(i) * DT.Size.row, width: bounds.width - DT.Space.s8, height: DT.Size.row)
        }
    }

    /// Its folder in grey, its name in ink, its lines at the end.
    private final class Row: MInteractiveView {
        let path: String, file: SessionTurns.File?, counted: Bool
        init(_ path: String, file: SessionTurns.File?, counted: Bool) {
            self.path = path; self.file = file; self.counted = counted
            super.init(frame: .zero)
            isFocusable = false
            accessibilityText = file.map { counted ? "\(path), \($0.added) added, \($0.removed) removed" : path } ?? path
            if file != nil { toolTip = path }
        }
        required init?(coder: NSCoder) { fatalError() }
        override var washRadius: CGFloat { DT.Radius.control }
        override func stateWash() -> DT.Wash? { looksPressed ? .pressed : isHovered ? .hover : nil }
        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            var x = DT.Space.s8, right = bounds.width - DT.Space.s8
            let h = bounds.height, font = DT.font(.body)
            if let file {
                MDraw.icon("file", size: 16, color: DT.ink2, in: NSRect(x: x + 2, y: 0, width: 16, height: h))
                let w = counted ? MChangeCount.width(file.added, file.removed) : 0
                if w > 0 { MChangeCount.paint(file.added, file.removed, in: NSRect(x: right - w, y: 0, width: w, height: h)); right -= w + DT.Space.s12 }
            }
            x += DT.Size.leadingSlot + DT.Space.s8
            guard file != nil else { MDraw.words(path, in: NSRect(x: x, y: 0, width: right - x, height: h), font: font, color: DT.ink2); return }
            let name = (path as NSString).lastPathComponent, folder = String(path.dropLast(name.count))
            let nw = ceil(MType.line(name, font).width), room = right - x
            // The name stays whole; the folder gives way first, from its middle.
            let fw = min(ceil(MType.line(folder, font).width), max(0, room - nw))
            if fw > 12 { MDraw.words(folder, in: NSRect(x: x, y: 0, width: fw, height: h), font: font, color: DT.ink3, overflow: .middle); x += fw }
            MDraw.words(name, in: NSRect(x: x, y: 0, width: right - x, height: h), font: font, color: DT.ink)
        }
    }
}

// MARK: - Find

@MainActor final class PaneFind: MPaper {
    private let field = MSearchField(placeholder: "Find")
    private let count = MWords("", font: DT.tabular(.footnote), color: DT.ink3, align: .right)
    private lazy var buttons = [
        MIconButton("arrow-up", label: "Find previous (⇧⌘G)", size: .row) { [weak self] in self?.onStep?(-1) },
        MIconButton("arrow-down", label: "Find next (⌘G)", size: .row) { [weak self] in self?.onStep?(1) },
        MIconButton("close", label: "Close find (esc)", size: .row) { [weak self] in self?.onClose?() },
    ]
    var onChange: ((String) -> Void)?
    var onStep: ((Int) -> Void)?
    var onClose: (() -> Void)?
    var text: String { get { field.stringValue } set { field.stringValue = newValue } }

    init() {
        super.init(lift: .floating, radius: DT.Radius.card)
        field.hidesClear = true
        field.onChange = { [weak self] in self?.onChange?($0) }
        field.onSubmit = { [weak self] _ in self?.onStep?(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1) }
        field.onCancel = { [weak self] in self?.onClose?(); return true }
        addSubview(field)
        field.addSubview(count)
        for b in buttons { b.isFocusable = false; addSubview(b) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find in this session")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// "3 of 14", "None", or nothing before a word is typed.
    func say(_ s: String) { if count.text != s { count.text = s; needsLayout = true; field.needsLayout = true } }
    // Through `focus()`: the field refuses the keyboard when AppKit alone offers it, and ⌘F then left it nowhere.
    func focus() { field.focus(); field.field.currentEditor()?.selectAll(nil) }
    var hasKeyboard: Bool { field.field.currentEditor() != nil }

    static func size(in width: CGFloat) -> NSSize {
        let b = DT.Size.iconButtonInRow * 3 + DT.Space.s2 * 3
        return NSSize(width: min(240 + b + DT.Space.s8, width), height: DT.Size.field + DT.Space.s8)
    }
    override func layout() {
        super.layout()
        let s = DT.Size.iconButtonInRow, p = DT.Space.s4
        var x = bounds.width - p
        for b in buttons.reversed() { x -= s; b.frame = NSRect(x: x, y: ((bounds.height - s) / 2).rounded(), width: s, height: s); x -= DT.Space.s2 }
        field.frame = NSRect(x: p, y: p, width: max(0, x - p), height: DT.Size.field)
        let w = count.intrinsicContentSize
        count.frame = NSRect(x: field.bounds.width - w.width - DT.Space.s8, y: ((field.bounds.height - w.height) / 2).rounded(), width: w.width, height: w.height)
    }
}
