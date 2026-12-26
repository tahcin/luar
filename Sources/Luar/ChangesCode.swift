import AppKit

// The diff of the chosen file in the new look: its name, which stays at the top while its lines go by, and its parts. A
// part's own line (the function it is in) carries Stage, Unstage and Discard while the pointer is on the part. Green and
// red stand behind changed lines and nowhere else. Only the lines on screen are drawn.

/// One part of a file's diff, and what can be done with it.
struct ChangesPart: Equatable {
    var head: String
    var rows: [DiffRow] = []
    var staged = false
    /// What git printed for it, and which diff it is from; nil: only to be read.
    var raw: Data?
    var scope: DiffPage.Section?
    /// It can only go as a whole (a new, deleted or binary file).
    var whole = false

    /// It is another repository's commit: there is nothing here to go back to.
    var isRepo = false

    var actions: [Git.HunkAction] { scope == .unstaged && isRepo ? [.stage] : scope == .staged ? [.unstage] : scope == .unstaged ? [.stage, .discard] : [] }
}

struct ChangesDiff: Equatable {
    var path = ""
    var parts: [ChangesPart] = []

    /// `git diff` (or `diff -u`) output as parts. `scope` nil: only to be read.
    static func parts(_ data: Data, file: ChangesFile, scope: DiffPage.Section?) -> [ChangesPart] {
        let patch = Git.parsePatch(data), rows = DiffParser.parse(data, binaryHint: file.binary).rows
        let whole = patch.wholeFileOnly || file.kind == .untracked
        let staged = scope == .staged
        let what = file.kind == .untracked || patch.isNew ? "New file" : patch.isDeleted ? "Deleted" : nil
        var out: [ChangesPart] = [], loose: [DiffRow] = []
        for r in rows {
            if r.kind == .hunk, let n = r.hunk {
                out.append(ChangesPart(head: what ?? head(r), staged: staged, raw: patch.hunks.indices.contains(n) ? patch.hunks[n] : nil, scope: scope, whole: whole))
            } else if out.isEmpty { if r.kind != .meta || r.text.hasPrefix("rename") || r.text.hasPrefix("No textual") || r.text.contains("mode") { loose.append(r) } }
            else { out[out.count - 1].rows.append(r) }
        }
        if out.isEmpty {
            let head = file.binary || patch.isBinary ? "Not text" : file.origPath.map { "Was \($0)" } ?? "No lines changed"
            return [ChangesPart(head: head, rows: file.binary || patch.isBinary ? [] : loose.filter { $0.kind != .meta }, staged: staged, raw: data, scope: scope, whole: true, isRepo: file.isRepo)]
        }
        return out
    }
    /// The function a part is in, else its line.
    private static func head(_ r: DiffRow) -> String {
        let p = r.text.components(separatedBy: "@@")
        let name = p.count > 2 ? p[2...].joined(separator: "@@").trimmingCharacters(in: .whitespaces) : ""
        return name.isEmpty ? "Line \(r.anchor)" : name
    }

    /// Staged and unstaged parts of one file, as they stand in it.
    static func merge(_ staged: [ChangesPart], _ unstaged: [ChangesPart]) -> [ChangesPart] {
        func at(_ p: ChangesPart) -> Int { p.rows.first.map { $0.new ?? $0.anchor } ?? 0 }
        return (staged + unstaged).enumerated().sorted { a, b in (at(a.element), a.offset) < (at(b.element), b.offset) }.map(\.element)
    }
}

// MARK: - The view

@MainActor final class ChangesDiffView: NSView, PanelFits {
    let code = ChangesCode()
    private let bar = NameBar()
    /// Set by the page: opens it in the editor, and the menu of what else can be done with the file.
    var onEditor: (() -> Void)? { didSet { bar.editor.onClick = onEditor } }
    var onMore: ((NSView) -> Void)? { didSet { bar.more.onClick = { [weak self] in if let s = self { s.onMore?(s.bar.more) } } } }
    /// Where words start: 24, or 12 beside the list.
    var pad: CGFloat = DT.Space.s24 { didSet { if pad != oldValue { bar.pad = pad; code.pad = pad } } }
    static let barHeight = DT.Space.s8 * 2 + 28

    init() {
        super.init(frame: .zero)
        addSubview(code)
        addSubview(bar)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ d: ChangesDiff, canAct: Bool, why: String?) {
        bar.name.text = (d.path as NSString).lastPathComponent
        bar.name.toolTip = d.path
        code.show(d, canAct: canAct, why: why)
    }
    func height(within width: CGFloat) -> CGFloat { Self.barHeight + code.height }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
    override func layout() { super.layout(); place() }
    private func place() {
        code.frame = NSRect(x: 0, y: Self.barHeight, width: bounds.width, height: code.height)
        stick()
    }

    private var watch: NSObjectProtocol?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let w = watch { NotificationCenter.default.removeObserver(w); watch = nil }
        guard window != nil, let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        watch = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stick(); self?.code.scrolled() }
        }
    }
    /// The name stays at the top of the page while its lines go by under it.
    private func stick() {
        var y: CGFloat = 0
        if let clip = enclosingScrollView?.contentView { y = min(max(0, convert(clip.bounds.origin, from: clip.documentView).y), max(0, bounds.height - Self.barHeight)) }
        bar.stuck = y > 0
        bar.frame = NSRect(x: 0, y: y, width: bounds.width, height: Self.barHeight)
    }

    private final class NameBar: NSView {
        let name = MWords("", font: DT.font(.body, .semibold))
        let editor = MIconButton("external", label: "Open in your editor", size: .toolbar)
        let more = MIconButton("more", label: "More for this file", size: .toolbar)
        var pad: CGFloat = DT.Space.s24 { didSet { needsLayout = true } }
        var stuck = false { didSet { if stuck != oldValue { needsDisplay = true } } }
        init() {
            super.init(frame: .zero)
            name.overflow = .fade
            [name, editor, more].forEach(addSubview)
            editor.toolTip = "Open in your editor"; more.toolTip = "More for this file"
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func layout() {
            super.layout()
            let s = DT.Size.iconButton, right = bounds.width - DT.Space.s24
            editor.frame = NSRect(x: right - s, y: ((bounds.height - s) / 2).rounded(), width: s, height: s)
            more.frame = editor.frame.offsetBy(dx: -s, dy: 0)
            name.frame = NSRect(x: pad, y: ((bounds.height - 18) / 2).rounded(), width: max(0, more.frame.minX - DT.Space.s8 - pad), height: 18)
        }
        override func draw(_ dirtyRect: NSRect) { if stuck { DT.sheet.setFill(); bounds.fill() } }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}

@MainActor final class ChangesCode: NSView, MHoverAware {
    static let line: CGFloat = 18, cap = 3000
    var pad: CGFloat = DT.Space.s24 { didSet { if pad != oldValue { needsDisplay = true } } }
    /// Stage, unstage or discard the part, from its button.
    var onAct: ((ChangesPart, Git.HunkAction, NSView) -> Void)?
    var onOpen: ((Int) -> Void)?
    var onMenu: ((ChangesPart, NSView, NSPoint) -> Void)?
    /// More lines, so another height.
    var onHeight: (() -> Void)?

    private var diff = ChangesDiff()
    private var canAct = true, why: String?
    private var limit = cap
    private struct Spot { var part: Int, row: Int?, y: CGFloat }     // row nil: the part's own line
    private var spots: [Spot] = []
    private var ends: [CGFloat] = []
    private var bars: [Int: Bar] = [:]
    private var side: CGFloat = 0
    private var widest: CGFloat = 0
    private var painted: [Int: NSAttributedString] = [:]
    private var isCode = true
    private let more = MButton("Show more", style: .ghost)
    private(set) var height: CGFloat = 0
    private static let codeX: CGFloat = 44
    private var one: CGFloat { MType.line("0", DT.font(.mono)).width }

    override init(frame: NSRect) {
        super.init(frame: frame)
        more.onClick = { [weak self] in guard let self else { return }; self.limit += Self.cap; self.arrange(); self.onHeight?() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ d: ChangesDiff, canAct: Bool, why: String?) {
        let act = canAct != self.canAct || why != self.why
        self.canAct = canAct; self.why = why
        guard d != diff else { if act { placeBars() }; return }
        if d.path != diff.path { side = 0; limit = Self.cap }
        diff = d
        isCode = InkCode.paints(d.path)
        arrange()
    }

    private func arrange() {
        painted = [:]; spots = []; ends = []
        bars.values.forEach { $0.removeFromSuperview() }; bars = [:]
        var y: CGFloat = 0, left = limit, all = 0, wide = 0
        for (i, p) in diff.parts.enumerated() {
            all += p.rows.count
            guard left > 0 else { continue }
            y += DT.Space.s8
            spots.append(Spot(part: i, row: nil, y: y)); y += DT.Size.row
            for r in p.rows.indices.prefix(left) { spots.append(Spot(part: i, row: r, y: y)); y += Self.line; wide = max(wide, min(p.rows[r].text.utf16.count, 2000)) }
            left -= p.rows.count
            ends.append(y)
        }
        widest = Self.codeX + one * CGFloat(wide + 2) + DT.Space.s16
        let hidden = all - spots.filter { $0.row != nil }.count
        if hidden > 0 {
            more.title = "Show \(min(hidden, Self.cap).formatted()) more lines"
            if more.superview == nil { addSubview(more) }
            let s = more.intrinsicContentSize
            more.frame = NSRect(x: DT.Space.s16, y: y + DT.Space.s8, width: s.width, height: s.height)
            y = more.frame.maxY
        } else { more.removeFromSuperview() }
        height = y + DT.Space.s8
        hovered = nil
        needsDisplay = true
        placeBars()
        Hover.stale()   // the same place, other lines
        if window != nil { window?.invalidateCursorRects(for: self) }
    }

    // MARK: Drawing

    private func first(atY y: CGFloat) -> Int {
        var lo = 0, hi = spots.count
        while lo < hi { let mid = (lo + hi) / 2; if spots[mid].y <= y { lo = mid + 1 } else { hi = mid } }
        return max(0, lo - 1)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard !spots.isEmpty, let c = NSGraphicsContext.current?.cgContext else { return }
        let codeX = Self.codeX + one * 2
        var i = first(atY: dirtyRect.minY)
        while i < spots.count, spots[i].y < dirtyRect.maxY {
            defer { i += 1 }
            let s = spots[i], p = diff.parts[s.part]
            guard let n = s.row else {
                let r = NSRect(x: 0, y: s.y, width: bounds.width, height: DT.Size.row)
                DT.sheet2.setFill(); r.fill()
                var x = pad
                if p.staged { MDraw.icon("check", size: 12, color: DT.ink3, in: NSRect(x: x, y: r.minY, width: 12, height: r.height)); x += 12 + DT.Space.s4 }
                let head = p.staged ? "Staged" + (p.head.hasPrefix("Line ") ? "" : ", " + p.head) : p.head
                let room = (bars[s.part].map { $0.alphaValue > 0 ? $0.frame.minX - DT.Space.s8 : nil } ?? nil) ?? bounds.width - DT.Space.s16
                MDraw.words(head, in: NSRect(x: x, y: r.minY, width: max(0, room - x), height: r.height), font: DT.font(.footnote), color: DT.ink3, overflow: .fade)
                continue
            }
            let row = p.rows[n], r = NSRect(x: 0, y: s.y, width: bounds.width, height: Self.line)
            let changed = row.kind == .add || row.kind == .del, tint = row.kind == .add ? DT.add : row.kind == .del ? DT.cut : DT.ink3
            if changed { (row.kind == .add ? DT.addSoft : DT.cutSoft).setFill(); r.fill() }
            if row.kind == .note || row.kind == .binary || row.kind == .meta {
                MDraw.words(row.text, in: NSRect(x: pad, y: r.minY, width: r.width - pad * 2, height: r.height), font: DT.font(.footnote), color: DT.ink3)
                continue
            }
            if let k = row.new ?? row.old {
                let t = InkCode.line(String(k), code: false, ink: hovered == i ? DT.ink : tint), w = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(t), nil, nil, nil)
                InkCode.put(t, x: Self.codeX - DT.Space.s8 - w, y: s.y)
            }
            if changed { InkCode.put(InkCode.line(row.kind == .add ? "+" : "−", code: false, ink: tint), x: Self.codeX, y: s.y) }
            let words = painted[i] ?? InkCode.line(row.text.utf16.count > 2000 ? String(row.text.prefix(2000)) + "…" : row.text, code: isCode, changed: changed)
            painted[i] = words
            c.saveGState()
            c.clip(to: NSRect(x: codeX - 1, y: s.y, width: max(0, bounds.width - codeX + 1), height: Self.line))
            InkCode.put(words, x: codeX - side, y: s.y)
            c.restoreGState()
        }
        if painted.count > 1500 { painted = [:] }
    }
    override func viewDidChangeEffectiveAppearance() { painted = [:]; needsDisplay = true }

    // MARK: Long lines

    /// Two fingers sideways move the code under its numbers; up and down is the page's.
    override func scrollWheel(with e: NSEvent) {
        let most = max(0, widest - bounds.width)
        guard abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY), most > 0 else { super.scrollWheel(with: e); return }
        let to = min(most, max(0, side - e.scrollingDeltaX * (e.hasPreciseScrollingDeltas ? 1 : 10)))
        if to != side { side = to; needsDisplay = true }
    }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        side = min(side, max(0, widest - s.width))
        placeBars()
    }
    func scrolled() { placeBars() }

    // MARK: A part's buttons

    /// The line whose number is under the pointer.
    private var hovered: Int? { didSet { if hovered != oldValue { for i in [oldValue, hovered].compactMap({ $0 }) where i < spots.count { setNeedsDisplay(NSRect(x: 0, y: spots[i].y, width: Self.codeX, height: Self.line)) } } } }
    private var pointed: Int? { didSet { if pointed != oldValue { placeBars() } } }
    private var focus: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        Hover.join(self)
        // Tab reaches a part's buttons as well: they show while they have the keyboard.
        focus = window?.observe(\.firstResponder) { [weak self] _, _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.placeBars() } } }
        placeBars()
    }
    private func part(atY y: CGFloat) -> Int? { ends.firstIndex { y < $0 } }
    func pointerIs(at p: NSPoint?) {
        pointed = p.flatMap { part(atY: $0.y) }
        hovered = p.flatMap { number(at: $0) }
    }

    /// For pictures: as if the pointer were on this part.
    func point(at part: Int?) { pointed = part }

    private func placeBars() {
        guard !spots.isEmpty else { return }
        let seen = window == nil ? bounds : visibleRect
        var want = Set<Int>()
        for s in spots where s.row == nil && !diff.parts[s.part].actions.isEmpty && s.y + DT.Size.row > seen.minY - 40 && s.y < seen.maxY + 40 { want.insert(s.part) }
        for (k, b) in bars where !want.contains(k) { b.removeFromSuperview(); bars[k] = nil }
        let holder = window?.firstResponder as? NSView
        for k in want {
            let p = diff.parts[k], y = spots.first { $0.part == k && $0.row == nil }!.y
            let b = bars[k] ?? {
                let b = Bar(p.actions) { [weak self] a, from in guard let self, self.diff.parts.indices.contains(k) else { return }; self.onAct?(self.diff.parts[k], a, from) }
                b.alphaValue = 0; addSubview(b); bars[k] = b
                return b
            }()
            b.allow(canAct, why)
            b.frame = NSRect(x: bounds.width - DT.Space.s16 - b.size.width, y: y + ((DT.Size.row - b.size.height) / 2).rounded(), width: b.size.width, height: b.size.height)
            let on: CGFloat = canAct && (pointed == k || p.staged || holder?.isDescendant(of: b) == true) ? 1 : 0
            if b.alphaValue != on {
                b.alphaValue = on
                if on == 1 { MMotion.appear(b, duration: DT.Motion.fast) }
                setNeedsDisplay(NSRect(x: 0, y: y, width: bounds.width, height: DT.Size.row))
            }
        }
    }
    private final class Bar: NSView {
        private var buttons: [MButton] = []
        let size: NSSize
        init(_ actions: [Git.HunkAction], _ act: @escaping (Git.HunkAction, NSView) -> Void) {
            var x: CGFloat = 0
            buttons = actions.map { a in
                let b = MButton(a == .stage ? "Stage" : a == .unstage ? "Unstage" : "Discard", style: .ghost)
                b.inRow = true
                b.onClick = { [weak b] in if let b { act(a, b) } }
                let s = b.intrinsicContentSize
                b.frame = NSRect(x: x, y: 0, width: s.width, height: s.height)
                x += s.width + DT.Space.s2
                return b
            }
            size = NSSize(width: max(0, x - DT.Space.s2), height: DT.Size.controlInRow)
            super.init(frame: .zero)
            buttons.forEach(addSubview)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        func allow(_ on: Bool, _ why: String?) { buttons.forEach { $0.isEnabled = on; $0.disabledReason = why } }
    }

    // MARK: Clicks

    private func number(at p: NSPoint) -> Int? {
        guard p.x >= 0, p.x < Self.codeX, !spots.isEmpty, p.y >= spots[0].y, p.y < height else { return nil }
        let i = first(atY: p.y)
        guard let n = spots[i].row, p.y < spots[i].y + Self.line else { return nil }
        let r = diff.parts[spots[i].part].rows[n]
        return r.old != nil || r.new != nil ? i : nil
    }
    override func mouseDown(with e: NSEvent) {
        guard let i = number(at: convert(e.locationInWindow, from: nil)), let n = spots[i].row else { super.mouseDown(with: e); return }
        let r = diff.parts[spots[i].part].rows[n]
        onOpen?(max(1, r.new ?? r.anchor))
    }
    override func rightMouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let k = part(atY: p.y) { onMenu?(diff.parts[k], self, p) }
    }
    override func resetCursorRects() {
        guard !spots.isEmpty else { return }
        addCursorRect(NSRect(x: 0, y: visibleRect.minY, width: Self.codeX - DT.Space.s8, height: visibleRect.height), cursor: .pointingHand)
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Changes in \((diff.path as NSString).lastPathComponent)" }
    override func accessibilityValue() -> Any? {
        diff.parts.prefix(20).map { p in
            ([(p.staged ? "Staged. " : "") + p.head] + p.rows.prefix(200).map { ($0.kind == .add ? "added: " : $0.kind == .del ? "removed: " : "") + $0.text }).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
    override func accessibilityChildren() -> [Any]? { Array(bars.values.flatMap(\.subviews)) }
}
