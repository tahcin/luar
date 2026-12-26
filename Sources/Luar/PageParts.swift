import AppKit

// What Home and a project's page are built with (package 8; app.css, "pages on the sheet"): one column, 640 wide, whose
// words start 16 inside it, on the window's own paper. Greys are a step darker here than elsewhere (`--ink-3: --ink-2`).
//
//   PageSentence([.text("In "), .link("five things ran today", "ran"), .text(".")])     words you can click in a sentence
//   PageRow("Dev server", lead: ArtIcon("globe"), end: .link("localhost:5173") { … })   a line on a page, 36 high
//   PageFold(row, body)                                                                 a row that opens
//   PageColumn                                                                          the page: scrolls, and fades at its foot

enum PageMeasure {
    static let column: CGFloat = 640
    /// Clear at the sides of the column, and above and below Home's.
    static let side = DT.Space.s24
    /// Where words start in the column, and rows (their wash is wider than their words).
    static let words = DT.Space.s16, rows = DT.Space.s8
    static let foot = DT.Space.s32
    static func width(_ w: CGFloat) -> CGFloat { max(120, min(column, w - side * 2)) }
}

/// Numbers and times the way the pages say them.
enum Say {
    private static let small = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten", "Eleven", "Twelve"]
    /// "Two", and from thirteen on "13".
    static func number(_ n: Int) -> String { small.indices.contains(n) ? small[n] : "\(n)" }
    static func lower(_ n: Int) -> String { number(n).lowercased() }
    static func plural(_ n: Int) -> String { n == 1 ? "" : "s" }

    /// "now", "3m", "2h", "1d".
    static func short(_ since: Date, _ now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(since)))
        return s < 60 ? "now" : s < 3600 ? "\(s / 60)m" : s < 86_400 ? "\(s / 3600)h" : "\(s / 86_400)d"
    }

    /// "Today", "Yesterday", "3 days ago", "Last week", "2 weeks ago", "3 months ago".
    static func ago(_ d: Date, _ now: Date, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1:
            let m = max(0, Int(now.timeIntervalSince(d) / 60))
            return m < 1 ? "Just now" : m < 60 ? "\(m) minute\(plural(m)) ago" : "\(m / 60) hour\(plural(m / 60)) ago"
        case 1: return "Yesterday"
        case 2..<7: return "\(days) days ago"
        case 7..<14: return "Last week"
        case 14..<60: return "\(days / 7) weeks ago"
        case 60..<365: return "\(days / 30) months ago"
        default: return days < 730 ? "Last year" : "\(days / 365) years ago"
        }
    }

    /// How a project with nothing open is: "Quiet for 3 days.", "Quiet since yesterday."
    static func quiet(_ d: Date, _ now: Date) -> String {
        let a = ago(d, now)
        if a == "Just now" { return "Nothing needs you here." }
        if a.hasSuffix(" ago"), a.first?.isNumber == true { return "Quiet for \(a.dropLast(4))." }
        return "Quiet since \(a.lowercased())."
    }

    static func clock(_ d: Date) -> String { Forecast.clock(d, now: d) }
    static func bytes(_ b: UInt64) -> String { b >= 1 << 30 ? String(format: "%.1f GB", Double(b) / Double(1 << 30)) : "\(max(1, b >> 20)) MB" }
}

// MARK: - A sentence with words to click

@MainActor final class PageSentence: NSView, PanelFits {
    enum Piece: Equatable {
        case text(String)
        /// Never broken over two lines, and never a link: a path.
        case whole(String)
        case link(String, String)
        /// Its line only shows under the pointer.
        case shy(String, String)
        var words: String { switch self { case .text(let s), .whole(let s), .link(let s, _), .shy(let s, _): return s } }
    }

    var pieces: [Piece] = [] { didSet { if pieces != oldValue { rebuild() } } }
    var onLink: ((_ id: String, _ from: NSView) -> Void)?
    private let font: NSFont, color: NSColor, align: NSTextAlignment, line: CGFloat
    /// A page's own link among the words that has been opened stays marked.
    var tips: [String: String] = [:] { didSet { for (id, l) in links { l.toolTip = tips[id] } } }
    private var links: [String: MLink] = [:]

    private struct Run { let text: String; let link: String?; let x: CGFloat; let width: CGFloat; let row: Int }
    private var laid: (width: CGFloat, runs: [Run], rows: Int, widths: [CGFloat])?

    init(_ pieces: [Piece] = [], font: NSFont, color: NSColor = DT.ink2, align: NSTextAlignment = .left, line: CGFloat) {
        self.font = font; self.color = color; self.align = align; self.line = line
        super.init(frame: .zero)
        self.pieces = pieces
        rebuild()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func link(_ id: String) -> NSView? { links[id] }
    #if DEBUG
    /// How wide its widest line is, laid out as it stands.
    var widest: CGFloat { lay(bounds.width).widths.max() ?? 0 }
    #endif

    private func rebuild() {
        laid = nil
        var keep: [String: MLink] = [:]
        for p in pieces {
            let (words, id, shy): (String, String, Bool)
            switch p {
            case .link(let w, let i): (words, id, shy) = (w, i, false)
            case .shy(let w, let i): (words, id, shy) = (w, i, true)
            default: continue
            }
            let l: MLink
            if let was = links[id], was.shy == shy { l = was; l.text = words } else {
                l = MLink(words, font: font, shy: shy) {}
                if shy { l.rest = color }
                addSubview(l)
            }
            l.onClick = { [weak self, weak l] in if let l { self?.onLink?(id, l) } }
            l.toolTip = tips[id]
            keep[id] = l
        }
        for (id, l) in links where keep[id] !== l { l.removeFromSuperview() }
        links = keep
        setAccessibilityLabel(pieces.map(\.words).joined())
        needsLayout = true
        needsDisplay = true
        invalidateIntrinsicContentSize()
    }

    private func width(_ s: String) -> CGFloat { MType.line(s, font).width }

    private func lay(_ width: CGFloat) -> (width: CGFloat, runs: [Run], rows: Int, widths: [CGFloat]) {
        if let laid, laid.width == width { return laid }
        var runs: [Run] = [], widths: [CGFloat] = [], x: CGFloat = 0, row = 0
        var text = "", textX: CGFloat = 0
        func flush() {
            guard !text.isEmpty else { return }
            runs.append(Run(text: text, link: nil, x: textX, width: self.width(text), row: row))
            x = textX + self.width(text)
            text = ""
        }
        func turn() { flush(); widths.append(x); row += 1; x = 0; textX = 0 }
        for p in pieces {
            switch p {
            case .text(let s):
                // a word at a time, each with the space after it
                var word = ""
                for ch in s + "\u{0}" {
                    if ch != "\u{0}" { word.append(ch) }
                    guard ch == " " || ch == "\u{0}", !word.isEmpty else { continue }
                    if text.isEmpty { textX = x }
                    let bare = word.trimmingCharacters(in: .whitespaces)
                    if textX + self.width(text + bare) > width + 0.5, textX > 0 || !text.isEmpty, !bare.isEmpty, bare.contains(where: { $0.isLetter || $0.isNumber }) { turn() }
                    text += text.isEmpty && x == 0 && row > 0 ? String(word.drop { $0 == " " }) : word
                    word = ""
                }
            case .whole(let all):
                // one that is longer than the line loses its middle: where it begins and what it ends in are said
                var s = all, n = all.count
                let room = self.width(all) <= width ? width : max(width * 0.6, width - (text.isEmpty ? x : textX) - self.width(text))
                while self.width(s) > room, n > 12 { n -= 2; s = LauncherFormat.clipMiddle(all, n) }
                if text.isEmpty { textX = x }
                if textX + self.width(text + s) > width + 0.5, textX > 0 || !text.isEmpty { turn() }
                text += s
            case .link(let s, let id), .shy(let s, let id):
                flush()
                let w = min(width, self.width(s))
                if x + w > width + 0.5, x > 0 { turn() }
                runs.append(Run(text: s, link: id, x: x, width: w, row: row))
                x += w
            }
        }
        flush()
        widths.append(x)
        let out = (width, runs, row + 1, widths)
        laid = out
        return out
    }

    func height(within width: CGFloat) -> CGFloat { CGFloat(lay(width).rows) * line }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height(within: bounds.width > 0 ? bounds.width : PageMeasure.column)) }
    private func shift(_ row: Int, _ l: (width: CGFloat, runs: [Run], rows: Int, widths: [CGFloat])) -> CGFloat { align == .center ? max(0, (bounds.width - l.widths[row]) / 2) : 0 }

    override func setFrameSize(_ s: NSSize) { let moved = s.width != frame.width; super.setFrameSize(s); if moved { needsLayout = true; needsDisplay = true } }
    override func layout() {
        super.layout()
        let l = lay(bounds.width), h = DT.line(font.pointSize)
        for r in l.runs {
            guard let id = r.link, let v = links[id] else { continue }
            v.frame = NSRect(x: shift(r.row, l) + r.x, y: CGFloat(r.row) * line + ((line - h) / 2).rounded(.down), width: ceil(r.width) + 1, height: h)
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        let l = lay(bounds.width)
        for r in l.runs where r.link == nil {
            MDraw.words(r.text, in: NSRect(x: shift(r.row, l) + r.x, y: CGFloat(r.row) * line, width: max(r.width, 1) + 1, height: line), font: font, color: color, line: line)
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

// MARK: - A line on a page

/// ui.css `ui-row.tall` as the pages use it: a mark, a name, and at the end how it stands. What can be done with it comes
/// up beside that when you point at it.
@MainActor final class PageRow: MRow {
    enum End {
        case words(String)
        case link(String, () -> Void)
        case none
    }
    private let deeds: Deeds?
    /// The pointer left it: what waited for that may move now.
    var onLeft: (() -> Void)?
    override func pointedAtChanged() {
        super.pointedAtChanged()
        if !isPointedAt { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onLeft?() } } }
    }
    /// Its own menu, on a right click.
    var menuAsked: (() -> [MMenu.Item])?

    init(_ title: String, note: String? = nil, lead: NSView? = nil, end: End = .none, deeds: [NSView] = [], after: [NSView] = [], small: Bool = false, action: (() -> Void)? = nil) {
        self.deeds = deeds.isEmpty ? nil : Deeds(deeds)
        super.init(title, subtitle: note, leading: lead.map { .view($0) } ?? .none, action: action)
        style = small ? .single : .tall
        onPage = true
        isFocusable = action != nil
        accessoryInset = DT.Space.s8
        put(end, after)
        NotificationCenter.default.addObserver(self, selector: #selector(keys), name: KeyboardNav.didChange, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func put(_ end: End, _ after: [NSView]) {
        var parts: [NSView] = deeds.map { [$0] } ?? []
        switch end {
        case .none: break
        case .words(let w):
            // plain words are the row's own drawing; beside deeds they are a part, because those come up in front of them
            if deeds == nil, after.isEmpty { detail = w } else { parts.append(MWords(w, font: DT.tabular(.footnote), color: DT.ink2)) }
        case .link(let w, let run): parts.append(MLink(w, font: DT.tabular(.footnote), action: run))
        }
        accessories = parts + after
    }

    /// Other words at its end ("Up 4m"), without a new row: what is open in it or pressed on it stays.
    func ends(with w: String) {
        if let v = accessories.lazy.compactMap({ $0 as? MWords }).first {
            if v.text != w { v.text = w; needsLayout = true; needsDisplay = true }
        } else if detail != w { detail = w }
    }

    override func rightMouseDown(with event: NSEvent) {
        let items = menuAsked?() ?? []
        if items.isEmpty { super.rightMouseDown(with: event) } else { MMenu(items).present(from: self) }
    }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func accessibilityPerformShowMenu() -> Bool {
        let items = menuAsked?() ?? []
        if !items.isEmpty { MMenu(items).present(from: self) }
        return !items.isEmpty
    }

    @objc private func keys() { show() }
    private func show() { deeds?.show(isHovered || holdsHover || KeyboardNav.active) }
    override func hoverChanged() { super.hoverChanged(); show() }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        deeds?.items.compactMap { $0 as? MInteractiveView }.map { v in NSAccessibilityCustomAction(name: v.accessibilityText ?? "") { v.perform(); return true } }
    }

    /// Icon buttons 2 apart; there only for the pointer and the keyboard, but always with their room.
    private final class Deeds: NSView {
        let items: [NSView]
        private var shown = false
        init(_ items: [NSView]) { self.items = items; super.init(frame: .zero); wantsLayer = true; alphaValue = 0; items.forEach(addSubview) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize {
            let s = items.map(\.intrinsicContentSize)
            return NSSize(width: s.reduce(0) { $0 + $1.width } + CGFloat(items.count - 1) * 2 + DT.Space.s4, height: s.map(\.height).max() ?? 0)
        }
        override func layout() {
            super.layout()
            var x: CGFloat = 0
            for v in items { let s = v.intrinsicContentSize; v.frame = NSRect(x: x, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height); x += s.width + 2 }
        }
        func show(_ on: Bool) {
            guard on != shown else { return }
            shown = on
            let was = alphaValue
            alphaValue = on ? 1 : 0
            if let layer, MMotion.canAnimate(self) { MMotion.run(layer, "opacity", from: Float(was), to: Float(alphaValue), duration: DT.Motion.fast) }
        }
        override func hitTest(_ p: NSPoint) -> NSView? { shown ? super.hitTest(p) : nil }
    }
}

/// A row and what it opens to. The page is told (`onToggle`) and lays itself out again.
@MainActor final class PageFold: NSView, PanelFits {
    let row: PageRow
    private var make: () -> NSView & PanelFits
    private(set) var content: (NSView & PanelFits)?
    private(set) var isOpen = false
    /// Opened or shut by hand.
    var onToggle: ((Bool) -> Void)?
    /// It left the page, or was shut: whatever was followed for it stops.
    var onShut: (() -> Void)?

    init(_ row: PageRow, body: @escaping () -> NSView & PanelFits) {
        self.row = row; make = body
        super.init(frame: .zero)
        addSubview(row)
        row.onClick = { [weak self] in guard let self else { return }; self.set(!self.isOpen); self.onToggle?(self.isOpen) }
        speak()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func set(_ on: Bool) {
        guard on != isOpen else { return }
        isOpen = on
        if on {
            let c = make()
            content = c
            addSubview(c)
            if MMotion.canAnimate(self) { MMotion.appear(c, duration: DT.Motion.slide) }
        } else { content?.removeFromSuperview(); content = nil; onShut?() }
        speak()
        needsLayout = true
    }
    private func speak() { row.setAccessibilityExpanded(isOpen) }

    private static let top: CGFloat = 2, bottom = DT.Space.s12
    private var left: CGFloat { DT.Space.s24 + DT.Space.s12 + (row.wideSlot ? DT.Space.s12 : 0) }
    func height(within width: CGFloat) -> CGFloat {
        let r = row.intrinsicContentSize.height
        guard let content else { return r }
        return r + Self.top + ceil(content.height(within: width - left - DT.Space.s8)) + Self.bottom
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        let r = row.intrinsicContentSize.height
        row.frame = NSRect(x: 0, y: 0, width: bounds.width, height: r)
        if let content {
            let w = bounds.width - left - DT.Space.s8
            content.frame = NSRect(x: left, y: r + Self.top, width: w, height: ceil(content.height(within: w)))
        }
    }
    /// Taken off its page. A page that leaves the window for a while keeps it, and stops what it follows itself.
    override func viewDidMoveToSuperview() { super.viewDidMoveToSuperview(); if superview == nil, isOpen { onShut?() } }
}

/// Lines a command printed, 220 high at most, the last ones in sight.
@MainActor final class PageOutput: NSView, PanelFits {
    static let most: CGFloat = 220
    private let code = MCodeBlock([]), scroll = NSScrollView()
    var kinds: [(text: String, kind: MCodeBlock.Kind)] = [] { didSet { code.lines = kinds; onGrow?(); needsLayout = true } }
    var lines: [String] { get { kinds.map(\.text) } set { kinds = newValue.map { ($0.isEmpty ? " " : $0, .plain) } } }
    /// Its height may have changed.
    var onGrow: (() -> Void)?
    /// The end is what matters of an output; the beginning, of a difference.
    var showsEnd = true

    init(_ lines: [String] = []) {
        super.init(frame: .zero)
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.documentView = Top(code)
        MScroll.install(scroll, endInset: DT.Space.s4, reserve: false)
        addSubview(scroll)
        self.lines = lines
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    func height(within width: CGFloat) -> CGFloat { min(Self.most, code.height(within: width)) }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        scroll.frame = bounds
        let h = max(bounds.height, code.height(within: bounds.width)), was = scroll.documentVisibleRect, doc = scroll.documentView!
        let atEnd = was.maxY >= doc.frame.height - 2
        doc.setFrameSize(NSSize(width: bounds.width, height: h))
        code.frame = doc.bounds
        if atEnd, showsEnd { doc.scroll(NSPoint(x: 0, y: h - bounds.height)) }
    }
    private final class Top: NSView {
        init(_ v: NSView) { super.init(frame: .zero); addSubview(v) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
    }
}

// MARK: - The page

/// What a page says stands where: `gap` above it, `inset` from the column's sides.
struct PageBlock {
    let view: NSView
    var gap: CGFloat = 0
    var inset: CGFloat = 0
}

/// The page's own view: the column in the middle, scrolling when the window is too low for it. The page keeps its views
/// and says again what stands where; what stays only moves, so nothing blinks while Claude works.
@MainActor final class PageColumn: NSView {
    let scroll = NSScrollView()
    let sheet = Sheet()
    /// Lays out inside a sheet of this size; returns the height it needs.
    var place: ((NSSize) -> CGFloat)?
    /// Keys that mean something on this page, before the menu bar sees them.
    var onKey: ((NSEvent) -> Bool)?
    var onMoved: (() -> Void)?
    private let fade = Fade()

    final class Sheet: NSView {
        override var isFlipped: Bool { true }
        override var clipsToBounds: Bool { get { false } set {} }
    }

    /// What goes on below goes out into the paper instead of being sliced; only as wide as the column, so the paper's
    /// round corners stay as they are.
    private final class Fade: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) { DT.rising(DT.sheet)?.draw(in: bounds, angle: 90) }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    }

    init(fades: Bool) {
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = sheet
        // the window's title bar lies over the top of the page, and AppKit would push the page down by it
        scroll.automaticallyAdjustsContentInsets = false
        MScroll.install(scroll, endInset: DT.Space.s16, reserve: false)
        addSubview(scroll)
        if fades {
            addSubview(fade)
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(edge), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); again() }

    /// Something has another height now.
    func again() {
        guard bounds.width > 1, bounds.height > 1, let place else { return }
        scroll.frame = bounds
        let h = max(bounds.height, place(bounds.size))
        let z = NSSize(width: bounds.width, height: h)
        if sheet.frame.size != z { sheet.setFrameSize(z) }
        edge()
    }

    /// The same, with what stays gliding to its new place and what is new coming up there.
    func glide(_ change: () -> Void) {
        guard MMotion.canAnimate(self) else { change(); again(); return }
        let old = Dictionary(sheet.subviews.map { (ObjectIdentifier($0), $0.frame.minY) }, uniquingKeysWith: { a, _ in a })
        change()
        again()
        for v in sheet.subviews {
            if let y = old[ObjectIdentifier(v)] {
                if abs(y - v.frame.minY) > 0.5 { MMotion.arriveFrom(v, dy: y - v.frame.minY, duration: DT.Motion.move) }
            } else { MMotion.appear(v, duration: DT.Motion.slide) }
        }
    }

    @objc private func edge() {
        guard fade.superview != nil else { return }
        let left = sheet.frame.height - scroll.contentView.bounds.maxY, h = max(0, min(DT.Space.s24 * 2, left)).rounded(), w = PageMeasure.width(bounds.width) + DT.Space.s16
        fade.isHidden = h < 1
        fade.frame = NSRect(x: ((bounds.width - w) / 2).rounded(), y: bounds.height - h, width: w, height: h)
        onMoved?()
    }

    /// Goes there, so that you see from where.
    func scroll(to y: CGFloat) {
        let to = max(0, min(y, sheet.frame.height - scroll.contentView.bounds.height)), from = scroll.contentView.bounds.minY
        guard abs(to - from) > 0.5 else { return }
        guard MMotion.canAnimate(self), !Calm.on else { scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: to)); scroll.reflectScrolledClipView(scroll.contentView); return }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = DT.Motion.move
            c.timingFunction = DT.Motion.standard
            scroll.contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: to))
        } completionHandler: { [weak self] in MainActor.assumeIsolated { if let s = self?.scroll { s.reflectScrolledClipView(s.contentView) } } }
    }
    func toTop() { scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView) }
    func reveal(_ v: NSView) {
        let r = v.convert(v.bounds, to: sheet).insetBy(dx: 0, dy: -DT.Space.s24)
        guard !scroll.documentVisibleRect.contains(r) else { return }
        guard MMotion.canAnimate(self) else { sheet.scrollToVisible(r); return }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = DT.Motion.move; c.allowsImplicitAnimation = true
            sheet.scrollToVisible(r)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if MSheet.current == nil, MPopover.current == nil, !isHiddenOrHasHiddenAncestor, onKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// Puts blocks under each other; returns where the last one ends. Views that left the page are taken off it.
@MainActor func PageStack(_ blocks: [PageBlock], x: CGFloat, width: CGFloat, from top: CGFloat) -> CGFloat {
    var y = top
    for b in blocks {
        y += b.gap
        let w = max(0, width - b.inset * 2)
        let h = ceil((b.view as? PanelFits)?.height(within: w) ?? b.view.intrinsicContentSize.height)
        let r = NSRect(x: x + b.inset, y: y, width: w, height: h)
        if b.view.frame != r { b.view.frame = r }
        y = r.maxY
    }
    return y
}
