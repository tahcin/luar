import AppKit

// Which file Preview shows: the list that opens under its name, and what each session had open.
//
// The list is put together from what is in memory (PreviewFiles reads the project beforehand, off the main thread), a few
// dozen rows at most, so it is there in the frame after the click. It keeps its size while it is open, whatever is typed.

/// Under the file's name: a field to find any file of the project, and below it Claude's answers, what Claude changed,
/// what was open before and the project's Markdown.
@MainActor final class PreviewChooser: NSView {
    struct Line {
        let title: String
        var detail: String?, icon = "file", isShown = false
        var prefix: String?
        let run: () -> Void
    }
    struct Group { let title: String, lines: [Line] }

    static let width: CGFloat = 360
    private static let most: CGFloat = 340
    private let field = MSearchField(placeholder: "Find a file"), scroll = NSScrollView(), page = Page(), divider = MDivider(), browse: MMenuRow
    private let groups: [Group], find: (String) -> [Line]
    private var rows: [MMenuRow] = []
    private let height: CGFloat
    private weak var host: MPopover?
    private final class Page: NSView { override var isFlipped: Bool { true } }

    init(_ groups: [Group], find: @escaping (String) -> [Line], browse: @escaping () -> Void) {
        self.groups = groups.filter { !$0.lines.isEmpty }
        self.find = find
        self.browse = MMenuRow("Open another file…", action: browse)
        let wants = self.groups.reduce(CGFloat(0)) { $0 + DT.Size.sectionHeader + CGFloat($1.lines.count) * DT.Size.control }
        height = max(DT.Size.control * 3, min(Self.most, wants))
        super.init(frame: .zero)
        scroll.documentView = page
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        MScroll.install(scroll, endInset: 0, reserve: false)
        for v in [field, scroll, divider, self.browse] as [NSView] { addSubview(v) }
        take(self.browse)
        field.onChange = { [weak self] in self?.typed($0) }
        field.onMove = { [weak self] in self?.move($0); return true }
        field.onSubmit = { [weak self] _ in self?.lit?.perform() }
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
        setAccessibilityLabel("Files")
        fill(self.groups)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// Opens under `anchor`.
    func present(from anchor: MInteractiveView) {
        host = MPopover.present(self, from: anchor, width: Self.width, inset: DT.Space.s4)
        guard host != nil else { return }
        host?.setAccessibilityModal(true)
        field.focus()
        light(rows.first(where: \.isChecked) ?? rows.first)
        if let r = lit { show(r, centred: true) }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: Self.width - DT.Space.s4 * 2, height: DT.Size.field + DT.Space.s4 + height + DT.Space.s8 + 1 + DT.Size.control) }
    override var fittingSize: NSSize { intrinsicContentSize }
    override func layout() {
        super.layout()
        let w = bounds.width
        field.frame = NSRect(x: 0, y: 0, width: w, height: DT.Size.field)
        scroll.frame = NSRect(x: 0, y: field.frame.maxY + DT.Space.s4, width: w, height: height)
        divider.frame = NSRect(x: DT.Space.s8, y: scroll.frame.maxY + DT.Space.s4, width: w - DT.Space.s16, height: 1)
        browse.frame = NSRect(x: 0, y: scroll.frame.maxY + DT.Space.s8 + 1, width: w, height: DT.Size.control)
        place()
    }
    private func place() {
        var y: CGFloat = 0
        // the knob has the last of the width when there is something to scroll
        let high = page.subviews.reduce(CGFloat(0)) { $0 + ($1 is MSectionHeader ? DT.Size.sectionHeader : DT.Size.control) }
        let w = bounds.width - (high > height ? DT.Space.s12 : 0)
        for v in page.subviews {
            let h = v is MSectionHeader ? DT.Size.sectionHeader : DT.Size.control
            v.frame = NSRect(x: 0, y: y, width: w, height: h)
            y += h
        }
        page.setFrameSize(NSSize(width: bounds.width, height: max(y, height)))
    }

    private func fill(_ groups: [Group]) {
        page.subviews.forEach { $0.removeFromSuperview() }
        rows = []
        for g in groups {
            if !g.title.isEmpty { page.addSubview(MSectionHeader(g.title)) }
            for l in g.lines {
                let r = MMenuRow(l.title, symbol: l.icon, checked: l.isShown, action: l.run)
                r.detail = l.detail.map { Self.short($0) }
                r.prefix = l.prefix
                take(r)
                rows.append(r)
                page.addSubview(r)
            }
        }
        place()
    }
    private func take(_ r: MMenuRow) {
        let run = r.onClick
        r.onClick = { [weak self] in self?.host?.dismiss(); run?() }
        // One row is lit, the pointer's or the arrow keys'; rows that scroll by under a pointer that rests stay as they are.
        r.onMouseHover = { [weak self] on in self?.all.forEach { if $0 !== on { $0.isHovered = false } } }
        r.restsDark = { [weak self] in self?.all.contains(where: \.isHovered) == true }
    }

    /// A folder's end is what tells it from another; the name beside it keeps its room.
    static func short(_ folder: String, within most: CGFloat = 150) -> String {
        var parts = folder.split(separator: "/", omittingEmptySubsequences: false).map(String.init), s = folder
        while parts.count > 1, MType.width(s, DT.font(.footnote)) > most { parts.removeFirst(); s = "…/" + parts.joined(separator: "/") }
        return s
    }

    // MARK: Choosing

    private var all: [MMenuRow] { rows + [browse] }
    private var lit: MMenuRow? { all.first(where: \.isHovered) }
    private func light(_ row: MMenuRow?) {
        all.forEach { $0.isHovered = $0 === row }
        if let row { NSAccessibility.post(element: row, notification: .focusedUIElementChanged) }
    }
    override var accessibilityFocusedUIElement: Any? { lit ?? field }

    private func move(_ d: Int) {
        let all = self.all, at = all.firstIndex(where: \.isHovered)
        let r = all[at.map { ($0 + d + all.count) % all.count } ?? 0]
        light(r)
        show(r)
    }
    private func show(_ r: MMenuRow, centred: Bool = false) {
        guard r !== browse else { return }
        let clip = scroll.contentView, b = clip.bounds, first = r === rows.first
        let top = first ? 0 : r.frame.minY, most = max(0, page.frame.height - b.height)
        var y = b.minY
        if centred { if r.frame.maxY > b.height { y = r.frame.midY - b.height / 2 } } else if top < b.minY { y = top } else if r.frame.maxY > b.maxY { y = r.frame.maxY - b.height }
        clip.scroll(to: NSPoint(x: 0, y: min(most, max(0, y))))
        scroll.reflectScrolledClipView(clip)
    }

    private func typed(_ words: String) {
        let q = words.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { fill(groups) } else {
            let found = find(q)
            fill(found.isEmpty ? [] : [Group(title: "", lines: found)])
            if found.isEmpty {
                let none = MMenuRow("No file has “\(q)” in its name", enabled: false)
                page.addSubview(none)
                place()
            }
        }
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        light(q.isEmpty ? rows.first(where: \.isChecked) ?? rows.first : rows.first ?? browse)
    }

    #if DEBUG
    var rowsForChecks: [MMenuRow] { rows }
    var litForChecks: String? { lit?.title }
    var fieldForChecks: MSearchField { field }
    var scrollForChecks: NSScrollView { scroll }
    #endif
}

// MARK: - What each session had open

/// The file a session has in Preview, or that it was closed, and the ones before it. Kept over a restart.
struct PreviewMemory: Equatable {
    /// A path, `answer`, or nothing.
    var open: String?
    /// Closed by hand: nothing comes by itself in its place.
    var closed = false
    /// The last one first.
    var recent: [String] = []
    static let answer = "answer"
    static let mostRecent = 24

    init() {}
    init?(_ d: [String: Any]?) {
        guard let d else { return nil }
        open = d["open"] as? String
        closed = d["closed"] as? Bool ?? false
        recent = d["recent"] as? [String] ?? []
    }
    var stored: [String: Any] {
        var d: [String: Any] = ["recent": recent, "closed": closed, "t": Date().timeIntervalSince1970]
        d["open"] = open
        return d
    }
}

@MainActor enum PreviewMemories {
    private static let key = "akari.preview.sessions", most = 100
    private static var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Any]] ?? [:]
    private static var queued = false

    static func of(_ tab: UUID) -> PreviewMemory? { PreviewMemory(all[tab.uuidString]) }
    static func keep(_ m: PreviewMemory, for tab: UUID) {
        all[tab.uuidString] = m.stored
        guard !queued else { return }
        queued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { save() } }
    }
    static func save() {
        queued = false
        if all.count > most {
            for (k, _) in all.sorted(by: { ($0.value["t"] as? Double ?? 0) < ($1.value["t"] as? Double ?? 0) }).prefix(all.count - most) { all[k] = nil }
        }
        UserDefaults.standard.set(all, forKey: key)
    }
}

// MARK: - Nothing open

/// After a file was closed: the last few, to open again where they were.
@MainActor final class PreviewClosed: NSView {
    private let art = ArtScene("no-sessions", width: MEmptyArt.width), title: MWords, list = PanelStack(), button: MButton?
    static let most = 5

    init(_ title: String, lines: [PreviewChooser.Line], button: MButton?) {
        self.title = MWords(title, font: DT.font(.headline, .semibold), color: DT.ink, align: .center)
        self.button = button
        super.init(frame: .zero)
        list.rows = lines.prefix(Self.most).map { l in
            let r = MRow(l.title, leading: .symbol(l.icon), action: l.run)
            r.detail = l.detail.map { PreviewChooser.short($0) }
            r.hasSlot = true
            return r
        }
        for v in [art, self.title, list, button].compactMap({ $0 }) as [NSView] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let w = min(360, bounds.width - SidePanel.rowInset * 2), x = ((bounds.width - w) / 2).rounded()
        let a = art.intrinsicContentSize, t = title.intrinsicContentSize, b = button?.intrinsicContentSize ?? .zero, l = list.height(within: w)
        // The drawing goes first when it is tight.
        let words = t.height + DT.Space.s12 + l + (button == nil ? 0 : DT.Space.s12 + b.height), all = a.height + DT.Space.s4 + DT.Space.s16 + words
        art.isHidden = all + DT.Space.s32 > bounds.height
        var y = MEmptyState.top(in: self, height: art.isHidden ? words : all, usual: art.isHidden ? words : MEmptyState.usual(a.height, title: title))
        if !art.isHidden { art.frame = NSRect(x: ((bounds.width - a.width) / 2).rounded(), y: y, width: a.width, height: a.height); y += a.height + DT.Space.s4 + DT.Space.s16 }
        title.frame = NSRect(x: x, y: y, width: w, height: t.height); y += t.height + DT.Space.s12
        list.frame = NSRect(x: x, y: y, width: w, height: l); y += l + DT.Space.s12
        button?.frame = NSRect(x: ((bounds.width - b.width) / 2).rounded(), y: y, width: b.width, height: b.height)
    }
}
