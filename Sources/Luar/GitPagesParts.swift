import AppKit

// What the Changes and Pull request pages are built from, besides the shared parts: things under each other with their
// own gaps, a row of buttons that wraps, a file's row, a side of a conflict, and code set in ink. All of it is laid out by
// hand inside the panel's column (PanelPage.swift) and keeps its views while its content changes.

enum GitWords {
    /// "Four files", "12 files": a title's number is a word up to nine.
    static func count(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        let words = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine"]
        return (words.indices.contains(n) ? words[n] : n.formatted()) + " " + (n == 1 ? one : many ?? one + "s")
    }
    /// "4 files": anywhere else.
    static func number(_ n: Int, _ one: String) -> String { n == 1 ? "1 \(one)" : "\(n.formatted()) \(one)s" }
    static func ago(_ d: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(d))
        return s < 60 ? "just now" : s < 3600 ? "\(s / 60)m ago" : s < 86400 ? "\(s / 3600)h ago" : s < 86400 * 14 ? "\(s / 86400)d ago"
            : Calendar.current.isDate(d, equalTo: now, toGranularity: .year) ? d.formatted(.dateTime.day().month(.abbreviated)) : d.formatted(.dateTime.day().month(.abbreviated).year())
    }
}

// MARK: - Things under each other

@MainActor final class GapStack: NSView, PanelFits {
    struct Item {
        let view: NSView, gap: CGFloat, out: CGFloat
        /// `out`: how far it reaches past the column at each side (a row's wash is wider than its words).
        init(_ view: NSView, gap: CGFloat = 0, out: CGFloat = 0) { self.view = view; self.gap = gap; self.out = out }
    }
    private(set) var items: [Item] = []
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    func set(_ next: [Item]) {
        let keep = Set(next.map { ObjectIdentifier($0.view) })
        for i in items where !keep.contains(ObjectIdentifier(i.view)) { i.view.removeFromSuperview() }
        for i in next where i.view.superview !== self { addSubview(i.view) }
        // Tab goes through them as they stand.
        if subviews.map(ObjectIdentifier.init) != next.map({ ObjectIdentifier($0.view) }) { subviews = next.map(\.view) }
        items = next
        place(bounds.width)
    }
    static func height(of v: NSView, within w: CGFloat) -> CGFloat {
        if let f = v as? PanelFits { return ceil(f.height(within: w)) }
        if v is MWritingArea, v.frame.width != w { v.setFrameSize(NSSize(width: w, height: max(v.frame.height, MWritingArea.least))); v.layoutSubtreeIfNeeded() }
        return ceil(v.intrinsicContentSize.height)
    }
    func height(within width: CGFloat) -> CGFloat { items.reduce(0) { $0 + $1.gap + Self.height(of: $1.view, within: width + $1.out * 2) } }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place(s.width) }
    override func layout() { super.layout(); place(bounds.width) }
    private func place(_ w: CGFloat) {
        guard w > 0 else { return }
        var y: CGFloat = 0
        for i in items {
            y += i.gap
            let r = NSRect(x: -i.out, y: y, width: w + i.out * 2, height: Self.height(of: i.view, within: w + i.out * 2))
            if i.view.frame != r { i.view.frame = r }
            y = r.maxY
        }
    }
}

// MARK: - Buttons

/// Buttons side by side, 8 apart; what follows `.space` stands at the right. What doesn't fit goes to a line of its own,
/// so nothing is ever cut. A button that stays keeps its view, so a redraw never takes it from under the pointer.
@MainActor final class ActRow: NSView, PanelFits {
    enum Part {
        case button(String, MButton.Style, why: String? = nil, small: Bool = false, run: (MButton) -> Void)
        case icon(String, label: String, run: (NSView) -> Void)
        /// A choice that opens a menu.
        case pick(String, run: (MButton) -> Void)
        /// Why something has to wait, beside it.
        case words(String, wants: Bool = false)
        /// A question or a fact that leads the row.
        case strong(String)
        case space
    }
    private var made: [String: NSView] = [:]
    private var line: [NSView?] = []
    /// On a page whose words end on the edge themselves (Pull request): so does the word of a last button without a ground.
    var hangs = false
    override var isFlipped: Bool { true }

    @discardableResult func set(_ parts: [Part]) -> ActRow {
        var next: [String: NSView] = [:], order: [NSView?] = []
        for p in parts {
            switch p {
            case .space: order.append(nil)
            case .button(let t, let style, let why, let small, let run):
                let key = "b\(style)\(small)" + t, b = made[key] as? MButton ?? MButton(t, style: style)
                b.inRow = small
                b.isEnabled = why == nil
                b.disabledReason = why
                b.onClick = { [weak b] in if let b { run(b) } }
                next[key] = b; order.append(b)
            case .pick(let t, let run):
                let b = made["p"] as? MButton ?? MButton(t, style: .pick)
                b.trailingSymbol = "chevron-down"; b.title = t
                b.onClick = { [weak b] in if let b { run(b) } }
                next["p"] = b; order.append(b)
            case .icon(let s, let label, let run):
                let b = made["i" + s] as? MIconButton ?? MIconButton(s, label: label, size: .toolbar)
                b.toolTip = label
                b.onClick = { [weak b] in if let b { run(b) } }
                next["i" + s] = b; order.append(b)
            case .words(let t, let wants):
                let w = made["w"] as? MWords ?? MWords(t, font: DT.font(.footnote), color: DT.ink3)
                w.text = t; w.color = wants ? DT.ink : DT.ink3
                next["w"] = w; order.append(w)
            case .strong(let t):
                let w = made["s"] as? MWords ?? MWords(t, font: DT.font(.body, .semibold))
                w.text = t
                next["s"] = w; order.append(w)
            }
        }
        for (k, v) in made where next[k] !== v { v.removeFromSuperview() }
        for v in order.compactMap({ $0 }) where v.superview !== self { addSubview(v) }
        let want = order.compactMap { $0 }
        if subviews.map(ObjectIdentifier.init) != want.map(ObjectIdentifier.init) { subviews = want }
        made = next; line = order
        needsLayout = true
        return self
    }
    var isEmpty: Bool { line.isEmpty }
    func button(_ title: String) -> MButton? { line.compactMap { $0 as? MButton }.first { $0.title == title } }

    /// Each line's views and whether they stand at the right.
    private func plan(_ w: CGFloat) -> [(at: CGFloat, y: CGFloat, view: NSView)] {
        let h = DT.Size.control, gap = DT.Space.s8, cut = line.firstIndex { $0 == nil } ?? line.count
        var out: [(at: CGFloat, y: CGFloat, view: NSView)] = [], x: CGFloat = 0, y: CGFloat = 0
        func width(_ v: NSView) -> CGFloat { ceil(v.intrinsicContentSize.width) }
        for v in line[..<cut].compactMap({ $0 }) {
            if x > 0, x + width(v) > w { x = 0; y += h + gap }
            out.append((x, y, v)); x += width(v) + gap
        }
        let tail = line[cut...].compactMap { $0 }
        guard !tail.isEmpty else { return out }
        let need = tail.reduce(-gap) { $0 + width($1) + gap }
        if x > 0, x + need > w { x = 0; y += h + gap } else { x = max(0, w - need) }
        for v in tail { out.append((x, y, v)); x += width(v) + gap }
        if hangs, let b = tail.last as? MButton, b.style == .ghost { for i in out.indices.suffix(tail.count) { out[i].at += DT.Space.s8 } }
        return out
    }
    func height(within width: CGFloat) -> CGFloat { (plan(width).map(\.y).max() ?? 0) + DT.Size.control }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        for p in plan(bounds.width) {
            let s = p.view.intrinsicContentSize
            p.view.frame = NSRect(x: p.at, y: p.y + ((DT.Size.control - s.height) / 2).rounded(), width: min(ceil(s.width), bounds.width), height: s.height)
        }
    }
}

/// Small words, and at most one link after them.
@MainActor final class SmallLine: NSView, PanelFits {
    private let words: MWords, link: MLink?, above: CGFloat
    init(_ text: String, link: ChangesScene.Button? = nil, ink: NSColor = DT.ink3, above: CGFloat = 0) {
        self.above = above
        words = MWords(text, font: DT.font(.footnote), color: ink, maxWidth: 10)
        self.link = link.map { MLink($0.word, font: DT.font(.footnote), action: $0.run) }
        super.init(frame: .zero)
        addSubview(words)
        if let l = self.link { addSubview(l) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    private func parts(_ w: CGFloat) -> (NSSize, NSPoint) {
        guard let link else { return (words.size(within: w), .zero) }
        let l = link.intrinsicContentSize, one = words.size(within: .greatestFiniteMagnitude)
        if words.text.isEmpty { return (.zero, .zero) }
        if one.width + DT.Space.s8 + l.width <= w { return (one, NSPoint(x: one.width + DT.Space.s8, y: 0)) }
        let s = words.size(within: w)
        return (s, NSPoint(x: 0, y: s.height + DT.Space.s2))
    }
    func height(within width: CGFloat) -> CGFloat {
        let (s, p) = parts(width)
        return above + max(s.height, link.map { p.y + $0.intrinsicContentSize.height } ?? 0)
    }
    override func layout() {
        super.layout()
        let (s, p) = parts(bounds.width)
        words.frame = NSRect(x: 0, y: above, width: s.width, height: s.height)
        if let link { link.frame = NSRect(origin: NSPoint(x: p.x, y: p.y + above), size: link.intrinsicContentSize) }
    }
}

// MARK: - A file

/// One line per file: its folder in grey, its name in ink, its lines at the right (app.js `pathOf`). A long folder loses
/// its beginning, never the name. What stands before it is a file, a tick once it has been read, or a box to tick.
@MainActor final class ChangeRow: MInteractiveView {
    enum Lead: Equatable { case file, read, sign(SignState), icon(String) }
    var path = "" { didSet { if path != oldValue { needsDisplay = true } } }
    var lead = Lead.file { didSet { if lead != oldValue { needsDisplay = true } } }
    var added = 0 { didSet { if added != oldValue { needsDisplay = true } } }
    var removed = 0 { didSet { if removed != oldValue { needsDisplay = true } } }
    /// Said before the counts: "new", "deleted", "renamed".
    var kind: String? { didSet { if kind != oldValue { needsDisplay = true } } }
    /// In place of the counts ("Yours", "binary").
    var end: String? { didSet { if end != oldValue { needsDisplay = true } } }
    /// A second line: what undoing does to it, or why it has to stay.
    var second: String? { didSet { if second != oldValue { needsDisplay = true } } }
    var isOff = false { didSet { if isOff != oldValue { needsDisplay = true } } }
    let box: MCheckbox?
    /// A click on the file's sign.
    var onLead: (() -> Void)?
    var onMenu: ((ChangeRow) -> Void)?

    init(box: MCheckbox? = nil) {
        self.box = box
        super.init(frame: .zero)
        isFocusable = false     // the list has the keyboard
        box?.isFocusable = false
        if let box { addSubview(box) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: second == nil ? DT.Size.row : DT.Size.rowDouble) }
    override var focusRadius: CGFloat? { nil }
    override func layout() {
        super.layout()
        guard let box else { return }
        let s = DT.Size.checkbox
        box.frame = NSRect(x: DT.Space.s8, y: ((bounds.height - s) / 2).rounded(), width: s, height: s)
    }
    override func stateWash() -> DT.Wash? { isSelected ? .selected : looksPressed ? .pressed : isHovered ? .hover : nil }
    override func hoverChanged() { if !washIsLayer { needsDisplay = true } }
    override func mouseUp(with e: NSEvent) {
        if isPressed, box == nil, let onLead, convert(e.locationInWindow, from: nil).x < DT.Space.s8 + DT.Size.leadingSlot + DT.Space.s4 { isPressed = false; onLead(); return }
        super.mouseUp(with: e)
    }
    override func rightMouseDown(with event: NSEvent) { onMenu?(self) }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        if !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: DT.Radius.control, fill: w.color) }
        if isSelected { MDraw.outline(r, radius: DT.Radius.control) }
        if showsFocus { MRow.innerRing(r) }
        let grey = isSelected ? DT.ink2 : DT.ink3
        var x = DT.Space.s8
        if box != nil { x += DT.Size.checkbox + DT.Space.s8 } else {
            // Among rows with boxes a row without one lines up with them.
            let slot = NSRect(x: x, y: 0, width: isOff ? DT.Size.checkbox : DT.Size.leadingSlot, height: r.height)
            switch lead {
            case .file: MDraw.icon("file", size: 16, color: DT.ink3, in: slot)
            case .read: MDraw.icon("check", size: 14, color: DT.ink3, in: slot)
            case .icon(let s): MDraw.icon(s, size: 16, color: DT.ink3, in: slot)
            case .sign(let s): MMark.paint(.sign(s), in: slot, size: 16, quiet: true)
            }
            x += slot.width + DT.Space.s8
        }
        var right = r.width - DT.Space.s8
        if let end {
            let f = DT.tabular(.footnote), w = ceil(MType.line(end, f).width)
            MDraw.words(end, in: NSRect(x: right - w, y: 0, width: w, height: r.height), font: f, color: grey)
            right -= w + DT.Space.s8
        } else if added + removed > 0 {
            let w = MChangeCount.width(added, removed)
            MChangeCount.paint(added, removed, in: NSRect(x: right - w, y: 0, width: w, height: r.height))
            right -= w + DT.Space.s8
        }
        if let kind {
            let f = DT.font(.footnote), w = ceil(MType.line(kind, f).width)
            MDraw.words(kind, in: NSRect(x: right - w, y: 0, width: w, height: r.height), font: f, color: grey)
            right -= w + DT.Space.s8
        }
        let line = second == nil ? r : NSRect(x: 0, y: ((r.height - 34) / 2).rounded(), width: r.width, height: 18)
        Self.paint(path, in: NSRect(x: x, y: line.minY, width: max(0, right - x), height: line.height), dir: grey, name: isOff || lead == .read && box == nil ? DT.ink3 : DT.ink)
        if let second { MDraw.words(second, in: NSRect(x: x, y: line.maxY, width: max(0, right - x), height: 16), font: DT.font(.footnote), color: grey) }
    }
    static func paint(_ path: String, in r: NSRect, dir: NSColor, name: NSColor) {
        let f = DT.font(.body), leaf = (path as NSString).lastPathComponent
        var folder = String(path.dropLast(leaf.count))
        let w = ceil(MType.line(leaf, f).width)
        var x = r.minX
        if !folder.isEmpty, r.width - w > 16 {
            let room = r.width - w
            if MType.line(folder, f).width > room {
                while !folder.isEmpty, MType.line("…" + folder, f).width > room { folder.removeFirst(min(folder.count, MType.line(folder, f).width > room * 1.5 ? 6 : 1)) }
                folder = "…" + folder
            }
            x += ceil(MDraw.words(folder, in: NSRect(x: x, y: r.minY, width: room, height: r.height), font: f, color: dir))
        }
        MDraw.words(leaf, in: NSRect(x: x, y: r.minY, width: r.maxX - x, height: r.height), font: f, color: name, overflow: .fade)
    }
    func say() {
        var s = [path]
        if let kind { s.append(kind) }
        if let end { s.append(end) } else if added + removed > 0 { s.append("\(added) added, \(removed) removed") }
        if lead == .read { s.append("read") }
        if let second { s.append(second) }
        accessibilityText = s.joined(separator: ", ")
    }
    override func accessibilityLabel() -> String? { accessibilityText }
    override func accessibilityRole() -> NSAccessibility.Role? { .row }
}

/// Files under each other, with a word above a group. One stop for the keyboard: ↑ ↓ move, Space ticks, Return opens.
@MainActor final class ChangeList: NSView, PanelFits {
    private(set) var rows: [NSView] = []
    var onMove: ((Int) -> Void)?
    var onSpace: (() -> Void)?
    var onOpen: (() -> Void)?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { !files.isEmpty && !KeyboardNav.isMouseDown }
    override var canBecomeKeyView: Bool { !files.isEmpty && NSApp.isFullKeyboardAccessEnabled }
    var files: [ChangeRow] { rows.compactMap { $0 as? ChangeRow } }

    func set(_ next: [NSView]) {
        guard next.map(ObjectIdentifier.init) != rows.map(ObjectIdentifier.init) else { again(); return }
        MMotion.list(in: self) {
            let keep = Set(next.map(ObjectIdentifier.init))
            for v in rows where !keep.contains(ObjectIdentifier(v)) { v.removeFromSuperview() }
            for v in next where v.superview !== self { addSubview(v) }
            rows = next
            place()
        }
    }
    func again() { place(); needsLayout = true }
    func height(within width: CGFloat) -> CGFloat { rows.reduce(0) { $0 + GapStack.height(of: $1, within: width) } }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
    override func layout() { super.layout(); place() }
    private func place() {
        var y: CGFloat = 0
        for v in rows {
            let inset: CGFloat = v is SmallLine ? DT.Space.s8 : 0
            let r = NSRect(x: inset, y: y, width: max(0, bounds.width - inset * 2), height: GapStack.height(of: v, within: max(0, bounds.width - inset * 2)))
            if v.frame != r { v.frame = r }
            y = r.maxY
        }
    }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 126: onMove?(-1)
        case 125: onMove?(1)
        case 49: onSpace?()
        case 36, 76: onOpen?()
        default: super.keyDown(with: e)
        }
    }
    override func becomeFirstResponder() -> Bool { ring(true); return true }
    override func resignFirstResponder() -> Bool { ring(false); return true }
    func ring(_ on: Bool) { files.forEach { $0.keyboardFocusRing = on && $0.isSelected } }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func isAccessibilityElement() -> Bool { false }
}

// MARK: - Code in ink

/// Code is set in ink: weight and tone do what colour does elsewhere (app.css `.k1` to `.k3`).
@MainActor enum InkCode {
    private static let pattern = try? NSRegularExpression(pattern:
        #"(//.*$|/\*.*|^\s*#.*$)|('[^']*'|"[^"]*"|`[^`]*`)|([A-Za-z_$][\w$]*)"#)
    private static let words: Set<String> = ["import", "from", "export", "default", "const", "let", "var", "return", "if", "else", "for", "of", "in", "await", "async",
        "function", "class", "extends", "private", "type", "interface", "new", "throw", "try", "finally", "catch", "continue", "void", "satisfies", "as", "yield", "func",
        "throws", "guard", "def", "with", "struct", "enum", "static", "public", "switch", "case", "while", "fn", "impl", "use", "pub", "package", "self", "nil", "null", "true", "false"]
    private static let prose: Set<String> = ["md", "markdown", "txt", "json", "csv", "tsv", "log", "lock", "html", "xml", "svg", "yml", "yaml", "toml", ""]
    static func paints(_ path: String) -> Bool { !prose.contains((path as NSString).pathExtension.lowercased()) }

    static func line(_ s: String, code: Bool, changed: Bool = false, ink: NSColor = DT.ink) -> NSAttributedString {
        let f = DT.font(.mono), out = NSMutableAttributedString(string: s.isEmpty ? " " : s, attributes: [.font: f, .foregroundColor: ink])
        guard code, let pattern, s.utf16.count < 1000 else { return out }
        let ns = s as NSString
        pattern.enumerateMatches(in: s, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m else { return }
            if m.range(at: 1).location != NSNotFound {
                out.addAttributes([.foregroundColor: changed ? DT.ink2 : DT.ink3, .font: slanted], range: m.range)
            } else if m.range(at: 2).location != NSNotFound {
                out.addAttribute(.foregroundColor, value: DT.ink2, range: m.range)
            } else if words.contains(ns.substring(with: m.range)) {
                out.addAttributes([.foregroundColor: DT.ink2, .font: strong], range: m.range)
            }
        }
        return out
    }
    private static var strong: NSFont { DT.font(.mono, .semibold) }
    private static var slanted: NSFont { let f = DT.font(.mono); return NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }

    /// Puts a line where the prototype does: centred on 18.
    static func put(_ s: NSAttributedString, x: CGFloat, y: CGFloat, height: CGFloat = 18) {
        guard let g = NSGraphicsContext.current else { return }
        let c = g.cgContext, f = DT.font(.mono)
        let up = MType.rise(f), down = MType.fall(f), t = c.userSpaceToDeviceSpaceTransform, px = max(1, max(abs(t.a), abs(t.b)).rounded())
        let base = ((y + (height - up - down) / 2 + up) * px).rounded() / px
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        c.textPosition = CGPoint(x: x, y: base)
        CTLineDraw(CTLineCreateWithAttributedString(s), c)
    }
}

/// One side of a conflict: its lines on quiet paper. Long lines run out at the edge; many end in a count.
@MainActor final class SideWell: NSView, PanelFits {
    var lines: [String] = [] { didSet { if lines != oldValue { needsDisplay = true } } }
    var code = true
    private static let most = 60
    override var isFlipped: Bool { true }
    private var shown: Int { min(lines.count, Self.most) }
    func height(within width: CGFloat) -> CGFloat { CGFloat(max(1, shown) + (lines.count > Self.most ? 1 : 0)) * 18 + DT.Space.s16 }
    override func draw(_ dirtyRect: NSRect) {
        MDraw.shape(bounds, radius: DT.Radius.control, fill: DT.sheet2); MDraw.outline(bounds, radius: DT.Radius.control)
        NSGraphicsContext.saveGraphicsState()
        MDraw.rounded(bounds.insetBy(dx: 0, dy: 0), DT.Radius.control).addClip()
        for i in 0..<shown { InkCode.put(InkCode.line(lines[i], code: code), x: DT.Space.s12, y: DT.Space.s8 + CGFloat(i) * 18) }
        if lines.isEmpty { InkCode.put(InkCode.line("nothing", code: false, ink: DT.ink3), x: DT.Space.s12, y: DT.Space.s8) }
        if lines.count > Self.most { InkCode.put(InkCode.line("\(lines.count - Self.most) more lines", code: false, ink: DT.ink3), x: DT.Space.s12, y: DT.Space.s8 + CGFloat(shown) * 18) }
        NSGraphicsContext.restoreGraphicsState()
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { lines.prefix(200).joined(separator: "\n") }
}

// MARK: - Words written elsewhere

/// GitHub's Markdown as quiet paragraphs: bold, code, lists and links; no pictures, no colours. It can be selected.
@MainActor final class Prose: NSView, PanelFits, NSTextViewDelegate {
    private final class Text: NSTextView {
        // A click that selects nothing gives the keyboard back to the terminal.
        override func mouseDown(with event: NSEvent) { super.mouseDown(with: event); if selectedRange().length == 0 { MFocus.backToTerminal(from: self) } }
    }
    private let text: NSTextView
    private let store = NSTextStorage(), manager = NSLayoutManager(), box = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
    private var shown = "", size = CGFloat.zero

    init(_ size: DT.TextStyle = .body) {
        store.addLayoutManager(manager); manager.addTextContainer(box)
        box.lineFragmentPadding = 0; box.widthTracksTextView = false
        text = Text(frame: .zero, textContainer: box)
        super.init(frame: .zero)
        self.size = size == .body ? 13 : 15
        text.isEditable = false; text.isSelectable = true; text.drawsBackground = false; text.focusRingType = .none
        text.textContainerInset = .zero; text.isVerticallyResizable = false; text.delegate = self
        text.linkTextAttributes = [.foregroundColor: DT.ink, .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: DT.ink4, .cursor: NSCursor.pointingHand]
        text.selectedTextAttributes = [.backgroundColor: DT.press]
        addSubview(text)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    var words: String { get { shown } set { guard newValue != shown else { return }; shown = newValue; store.setAttributedString(Self.set(newValue, lead: size > 13)); needsLayout = true } }
    var isEmpty: Bool { store.length == 0 }
    func height(within width: CGFloat) -> CGFloat {
        box.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        manager.ensureLayout(for: box)
        return ceil(manager.usedRect(for: box).height)
    }
    override func layout() { super.layout(); box.size = NSSize(width: bounds.width, height: .greatestFiniteMagnitude); text.frame = bounds }
    func textView(_ v: NSTextView, clickedOnLink link: Any, at i: Int) -> Bool {
        if let u = link as? URL ?? (link as? String).flatMap(URL.init(string:)) { OpenRouter.open(.web(u)) }
        return true
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); text.needsDisplay = true }

    /// Paragraphs, lists, headings and code; at most `most` lines of it.
    static func set(_ raw: String, lead: Bool, most: Int = 60) -> NSAttributedString {
        var src = raw.replacingOccurrences(of: "\r\n", with: "\n")
        while let a = src.range(of: "<!--"), let b = src.range(of: "-->", range: a.upperBound..<src.endIndex) { src.removeSubrange(a.lowerBound..<b.upperBound) }
        let base = lead ? DT.lead() : DT.font(.body), strong = lead ? DT.lead(.semibold) : DT.font(.body, .semibold), mono = DT.font(.mono)
        let line = lead ? DT.step(20, 22, 24) : DT.line(base.pointSize), out = NSMutableAttributedString()
        func style(_ before: CGFloat, indent: CGFloat = 0) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.minimumLineHeight = line; p.maximumLineHeight = line; p.paragraphSpacingBefore = out.length == 0 ? 0 : before
            p.headIndent = indent; p.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            return p
        }
        func inline(_ s: String, _ p: NSParagraphStyle, bold: Bool = false) {
            if out.length > 0 { out.append(NSAttributedString(string: "\n", attributes: [.font: base, .paragraphStyle: p])) }
            let start = out.length
            let a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
            for r in a.runs {
                var at: [NSAttributedString.Key: Any] = [.font: bold || r.inlinePresentationIntent?.contains(.stronglyEmphasized) == true ? strong : base, .foregroundColor: DT.ink]
                if r.inlinePresentationIntent?.contains(.code) == true { at[.font] = mono }
                if let l = r.link, ["http", "https"].contains(l.scheme?.lowercased() ?? "") { at[.link] = l }
                out.append(NSAttributedString(string: String(a[r.range].characters), attributes: at))
            }
            out.addAttribute(.paragraphStyle, value: p, range: NSRange(location: start, length: out.length - start))
        }
        var code = false, gap = false, n = 0, para = ""
        func flush() { if !para.isEmpty { inline(para, style(DT.Space.s8)); para = "" } }
        for l in src.components(separatedBy: "\n") {
            guard n < most else { flush(); inline("…", style(DT.Space.s8)); break }
            n += 1
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { flush(); code.toggle(); gap = true; continue }
            if code {
                let p = style(gap ? DT.Space.s8 : 0); gap = false
                if out.length > 0 { out.append(NSAttributedString(string: "\n", attributes: [.font: mono, .paragraphStyle: p])) }
                out.append(NSAttributedString(string: l.isEmpty ? " " : l, attributes: [.font: mono, .foregroundColor: DT.ink2, .paragraphStyle: p]))
                continue
            }
            if t.isEmpty { flush(); gap = true; continue }
            if t.hasPrefix("#") { flush(); inline(t.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces), style(DT.Space.s16), bold: true); gap = true; continue }
            if let m = ["- [x] ", "- [X] ", "- [ ] ", "- ", "* ", "+ "].first(where: t.hasPrefix) {
                flush()
                inline((m.lowercased().contains("x") ? "✓" : "•") + "\t" + t.dropFirst(m.count), style(gap ? DT.Space.s8 : DT.Space.s2, indent: DT.Space.s16)); gap = false
                continue
            }
            para += (para.isEmpty ? "" : " ") + t
        }
        flush()
        return out
    }
}
