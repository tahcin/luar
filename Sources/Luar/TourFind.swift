import AppKit

// Search in the tour: the line, the rows and the foot of ⌘K (PaletteField, PaletteList, PaletteFoot) over the made-up day.
// Its letters are matched as the real one's are. What it finds is a session, a project or a command of the small window.

@MainActor final class TourFind: NSView, NSTextFieldDelegate, MGrounded, MCoveringView, MShut {
    enum Does: Equatable { case session(UUID), project(String), command(Commands.ID) }
    var ground: Ground? { .paper }
    private(set) var isCovering = false
    /// Made ahead: it lies in its place, transparent, and takes neither clicks nor keys.
    var isShut = false { didSet { alphaValue = isShut ? 0.001 : 1; setAccessibilityHidden(isShut); isCovering = !isShut; OverlayHover.track(self); if isShut != oldValue { cursorsAgain() } } }
    override func hitTest(_ point: NSPoint) -> NSView? { isShut ? nil : super.hitTest(point) }
    private let day: TourDay, does: (Does) -> Void
    var onClose: (() -> Void)?
    private let back = PaperBack(lift: .floating, radius: DT.Radius.sheet), clip = TourClip(DT.Radius.sheet)
    let field = PaletteField(placeholder: "Go to a session, project or command")
    private let list = PaletteList(), foot = PaletteFoot()
    private let go = MButton("Open", style: .secondary, shortcut: "↩")
    private var nothing: MEmptyState?

    private struct Thing { let group: String, does: Does, entry: PaletteEntry, lead: PaletteRow.Lead }
    private var all: [Thing] = [], items: [PaletteItem] = [], found: [String: Thing] = [:], selected = -1, query = PaletteQuery("")
    /// The row that Return would do, for a check.
    var chosen: Does? { items.indices.contains(selected) ? items[selected].entry.flatMap { found[$0.key]?.does } : nil }

    init(_ day: TourDay, _ does: @escaping (Does) -> Void) {
        self.day = day; self.does = does
        super.init(frame: .zero)
        wantsLayer = true
        for v in [back, clip] as [NSView] { addSubview(v) }
        for v in [list, field, foot, go] as [NSView] { clip.addSubview(v) }
        field.leads = PaletteMeasure.slot - 2
        field.field.delegate = self
        field.onChange = { [weak self] t in self?.typed(t) }
        go.onClick = { [weak self] in self?.activate() }
        go.isFocusable = false
        list.onPoint = { [weak self] i in self?.choose(i, reveals: false) }
        list.onClick = { [weak self] i in self?.choose(i, reveals: false); self?.activate() }
        foot.show([(["↑", "↓"], "Move"), (["esc"], "Leave")])
        gather()
        typed("")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Search")
        OverlayHover.track(self)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    // MARK: What there is

    private func gather() {
        func put(_ group: String, _ d: Does, _ key: String, _ name: String, _ sub: String, _ end: String, _ lead: PaletteRow.Lead, _ inside: [String] = [], hot: Bool = false) {
            all.append(Thing(group: group, does: d, entry: PaletteEntry(.note, key: key, name: name, sub: sub, end: end, hot: hot, inside: inside.map { $0 }), lead: lead))
        }
        for s in day.sessions {
            put(s.wantsYou ? "Needs you" : "Sessions", .session(s.id), "s" + s.id.uuidString, s.title, TourDay.project(s.project).name, day.face(s).age(now: TourDay.clock()), .lantern(SideSessionRow.state(day.face(s))), [s.line])
        }
        for p in TourDay.projects {
            let n = day.sessions.filter { $0.project == p.id }.count
            put("Projects", .project(p.id), "p" + p.id, p.name, "~/Code/" + p.name, "\(n) session\(n == 1 ? "" : "s")", .drawing(p.drawing, own: nil))
        }
        let inbox = day.style == .inbox
        for (c, name) in [(Commands.ID.splitRight, "Split right"), (.newSession, "New session"), (.sidebarStyle, inbox ? "Show projects" : "Show inbox"), (.panel, "Show side panel"), (.sidebar, day.folded ? "Show sidebar" : "Hide sidebar")] {
            put("Commands", .command(c), "c" + c.rawValue, name, "", Commands.key(c) ?? "", .icon(c == .sidebarStyle ? inbox ? "folder" : "inbox" : Commands[c].icon), [Commands[c].words], hot: true)
        }
    }
    /// Made a while ago: the day may stand differently now.
    func renew() { all = []; gather(); typed(field.stringValue) }
    private func typed(_ t: String) {
        query = PaletteQuery(t)
        found = [:]; items = []
        func add(_ title: String, _ things: [Thing]) {
            guard !things.isEmpty else { return }
            items.append(.header(title, count: nil))
            for t in things { items.append(.entry(t.entry)); found[t.entry.key] = t }
        }
        let order = ["Needs you", "Sessions", "Projects", "Commands"]
        if query.isEmpty { for g in order { add(g, all.filter { $0.group == g }) } } else {
            var hits = all.compactMap { t in PaletteMatch.rank(query, name: t.entry.nameKey, sub: t.entry.subKey, inside: t.entry.inside).map { (t, $0) } }
            if hits.contains(where: { $0.1.place != .scattered }) { hits.removeAll { $0.1.place == .scattered } }
            if let best = hits.enumerated().max(by: { ($0.element.1.score, -$0.offset) < ($1.element.1.score, -$1.offset) }) {
                add("Best match", [best.element.0])
                for g in order { add(g, hits.map(\.0).filter { $0.group == g && $0.entry.key != best.element.0.entry.key }) }
            }
        }
        selected = items.firstIndex { $0.entry != nil } ?? -1
        list.rest()
        show(toTop: true)
        nothing?.removeFromSuperview(); nothing = nil
        if items.isEmpty { let e = MEmptyState(art: .scene("nothing-found"), title: "Nothing by that name", message: "Try “cal”, “harbor” or “split”."); nothing = e; clip.addSubview(e); needsLayout = true }
    }
    private func show(toTop: Bool) { list.show(items, selected: selected, toTop: toTop) { [unowned self] i in self.row(i) }; verb() }
    private func row(_ i: Int) -> PaletteRow? {
        guard items.indices.contains(i), let e = items[i].entry, let t = found[e.key] else { return nil }
        var r = PaletteRow(key: e.key, lead: t.lead, name: e.name, sub: e.sub, end: e.end)
        if !query.isEmpty { r.nameHits = PaletteMatch.marks(query, in: e.name); r.subHits = PaletteMatch.marks(query, in: e.sub) }
        return r
    }
    private func verb() {
        var w = "Open"
        if case .command? = chosen { w = "Do it" }
        if go.title != w { go.title = w; needsLayout = true }
        go.isEnabled = chosen != nil
        go.disabledReason = chosen == nil ? "Nothing by that name" : nil
    }

    // MARK: Doing

    private func choose(_ i: Int, reveals: Bool) { guard i != selected, items.indices.contains(i), items[i].entry != nil else { return }; selected = i; list.select(i, reveals: reveals); verb() }
    private func move(_ by: Int) {
        let rows = items.indices.filter { items[$0].entry != nil }
        guard let at = rows.firstIndex(of: selected) else { return }
        list.rest()
        choose(rows[(at + by + rows.count) % rows.count], reveals: true)
        if let w = window, NSWorkspace.shared.isVoiceOverEnabled, let r = row(selected) { NSAccessibility.post(element: w, notification: .announcementRequested, userInfo: [.announcement: [r.name, r.sub, r.end].filter { !$0.isEmpty }.joined(separator: ", "), .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
    }
    private func activate() { guard let c = chosen else { go.refuse(); return }; does(c) }
    func focus() { field.focusAtEnd() }
    func type(_ t: String) { focus(); field.field.currentEditor()?.insertText(t) }
    /// Escape: what was typed goes first.
    func clear() -> Bool { guard !field.stringValue.isEmpty else { return false }; field.stringValue = ""; typed(""); return true }
    func leaves() { isCovering = false; OverlayHover.track(self) }
    var stops: [NSView] { [field.field] }

    func controlTextDidChange(_ obj: Notification) { field.controlTextDidChange(obj) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): if NSApp.currentEvent?.isARepeat != true { activate() }
        // Tab and Escape are the tour's
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)), #selector(NSResponder.cancelOperation(_:)):
            if let e = NSApp.currentEvent, e.type == .keyDown { TourView.current?.keyDown(with: e) } else if sel == #selector(NSResponder.cancelOperation(_:)) { TourView.current?.escape() }
        default: return false
        }
        return true
    }

    override func layout() {
        super.layout()
        // the two lines of the real one
        let e = PaletteMeasure.edge, ink = PaletteMeasure.ink, top = DT.Size.iconButton + e * 2, low = top, g = go.intrinsicContentSize
        back.frame = bounds; clip.frame = bounds
        field.frame = NSRect(x: ink, y: 0, width: bounds.width - ink * 2, height: top)
        list.frame = NSRect(x: e, y: top, width: bounds.width - e * 2, height: max(0, bounds.height - top - low))
        nothing?.frame = list.frame
        go.frame = NSRect(x: bounds.width - e - g.width, y: bounds.height - low + ((low - g.height) / 2).rounded(), width: g.width, height: g.height)
        foot.frame = NSRect(x: ink, y: bounds.height - low, width: max(0, go.frame.minX - ink - DT.Space.s16), height: low)
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); OverlayHover.track(self) }
    override func mouseDown(with event: NSEvent) { focus() }
}
