import AppKit

// Earlier on a project's page (docs/redesign/HANDOVER.md, "Earlier, with 63 sessions"; app.js `page.early`, `old`,
// `openEarlier`): shut, the last two and "Show all 62"; open, every one of them under headings of time. The heading, how
// many there are and the search then stay at the top of the page while the list goes by.
//
// A click or Return goes on with one. Where you point: the pencil renames it in place, the cross hides it, with Undo; hidden
// ones wait at the end. All of that is ours alone, Claude's files stay as they are. New ones made elsewhere stand strong
// until the page is left. Only the rows in sight are there, so a thousand sessions cost what twenty do.

/// Everything the section shows.
struct EarlierFacts: Equatable {
    /// Still running, quiet for a day.
    var quiet: [PageSession] = []
    /// The last used first.
    var past: [PastSession] = []
    var pinned: Set<String> = []
    var hidden: [PastSession] = []
    /// Made elsewhere since the page was last left: their ids, and since when.
    var fresh: Set<String> = []
    var since: Date?
    /// By account, for when more than one was used here.
    var crests: [String: String] = [:]
    var total: Int { quiet.count + past.count }
    var isEmpty: Bool { total == 0 && hidden.isEmpty }

    /// "Six new from the terminal since Monday".
    func news(_ now: Date, from: Bool = true) -> String? {
        let new = past.filter { fresh.contains($0.sessionId) }
        guard !new.isEmpty, let since else { return nil }
        let places = Dictionary(grouping: new) { $0.place ?? .terminal }.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key.rawValue > $1.key.rawValue }
        return "\(Say.number(new.count)) new\(from ? " from " + BringWords.list(places.map(\.key.words)) : "") since \(BringWords.day(since, now))"
    }
    /// Every word has to be found in its name, its first words, how it ended, when it was, or whose it is.
    func found(_ query: String, _ now: Date) -> [PastSession] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return past }
        return past.filter { p in
            let all = [p.title, p.firstPrompt, p.ending, SessionDays.words(p.modified, now), p.account.displayName, p.place?.words].compactMap { $0 }.joined(separator: " ").lowercased()
            return words.allSatisfy { all.contains($0) }
        }
    }
}

@MainActor final class EarlierSection: NSView, PanelFits {
    enum Item: Equatable {
        case label(String), nothing(String), fold(Int, open: Bool)
        case quiet(PageSession), past(PastSession), hidden(PastSession)
        var isStop: Bool { switch self { case .label, .nothing: return false; default: return true } }
        var key: String { switch self { case .label(let s): "l:" + s; case .nothing: "n"; case .fold: "f"; case .quiet(let s): "q:\(s.id)"; case .past(let p), .hidden(let p): "p:" + p.path } }
    }
    static let few = 2
    /// Another height: the page lays itself out again. `glides`: what is below goes there.
    var onHeight: ((_ glides: Bool, _ change: @escaping () -> Void) -> Void)?
    /// The heading is to stand at the top of the page.
    var onShow: (() -> Void)?
    var onFold: (() -> Void)?
    var onOpen: ((PastSession, NSView) -> Void)?
    var onQuiet: ((UUID) -> Void)?
    var onRename: ((PastSession, String) -> Void)?
    var onHide: ((PastSession) -> Void)?
    var onBack: ((PastSession) -> Void)?
    var onPin: ((PastSession) -> Void)?
    var quietMenu: ((UUID, NSView) -> [MMenu.Item])?
    /// The keyboard goes back to the page.
    var onLeave: (() -> Void)?

    private(set) var facts = EarlierFacts(), isOpen = false, query = "", showsHidden = false
    var now = Date()
    private(set) var items: [Item] = []
    private var tops: [CGFloat] = [], heights: [CGFloat] = [], list: CGFloat = 0
    private var views: [String: NSView] = [:], spare: [EarlierRow] = []
    private(set) var cursor: Int?
    private var renaming: (path: String, field: MTextField, watch: NSObjectProtocol)?
    let head = Head()
    var find: MSearchField { head.find }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(head)
        head.find.onChange = { [weak self] q in self?.typed(q) }
        head.find.onSubmit = { [weak self] _ in self?.goOnWithFirst() }
        head.find.onMove = { [weak self] d in guard d > 0, let self else { return false }; self.window?.makeFirstResponder(self); return true }
        head.find.onCancel = { [weak self] in self?.escape(); return true }
        head.more.onClick = { [weak self] in guard let self else { return }; if self.isOpen { self.fold() } else { self.open() } }
        head.news.onClick = { [weak self] in self?.open() }
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Earlier sessions")
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    // MARK: What is in it

    func show(_ f: EarlierFacts, now n: Date) {
        guard f != facts || !Calendar.current.isDate(n, inSameDayAs: now) || items.isEmpty else { return }
        facts = f; now = n
        build()
    }
    /// Another project.
    func reset() {
        endRename(false)
        isOpen = false; query = ""; showsHidden = false; head.find.stringValue = ""
        facts = EarlierFacts(); items = []; tops = []; heights = []; list = 0; cursor = nil
        views.values.forEach { $0.removeFromSuperview() }
        views = [:]
    }

    private func build() {
        let at = cursor.flatMap { items.indices.contains($0) ? items[$0].key : nil }, q = query.trimmingCharacters(in: .whitespaces)
        var out: [Item] = []
        func spans(_ l: [PastSession]) {
            var span = ""
            for p in l {
                let n = SessionDays.span(p.modified, now)
                if n != span { span = n; out.append(.label(n)) }
                out.append(.past(p))
            }
        }
        if !isOpen {
            out = facts.quiet.map(Item.quiet) + kept.prefix(max(0, Self.few - facts.quiet.count)).map(Item.past)
        } else if q.isEmpty {
            if !facts.quiet.isEmpty { out.append(.label("Still running")); out += facts.quiet.map(Item.quiet) }
            let top = facts.past.filter { facts.pinned.contains($0.sessionId) }
            if !top.isEmpty { out.append(.label("Kept at the top")); out += top.map(Item.past) }
            spans(facts.past.filter { !facts.pinned.contains($0.sessionId) })
            if !facts.hidden.isEmpty {
                out.append(.fold(facts.hidden.count, open: showsHidden))
                if showsHidden { out += facts.hidden.map(Item.hidden) }
            }
        } else {
            spans(facts.found(q, now))
            if out.isEmpty { out = [.nothing("Nothing earlier mentions “\(LauncherFormat.clip(q, 40))”.")] }
        }
        items = out
        cursor = at.flatMap { k in out.firstIndex { $0.key == k } }
        measure()
        // a row stays the same view while it is about the same session
        let there = Set(out.map(\.key))
        for (k, v) in views where !there.contains(k) { drop(k, v) }
        head.show(open: isOpen, count: isOpen ? (q.isEmpty ? "\(facts.total)" : "\(facts.found(q, now).count) of \(facts.past.count)") : nil,
                  more: isOpen ? "Show fewer" : facts.total > max(Self.few, facts.quiet.count) || !facts.hidden.isEmpty ? facts.total > 0 ? "Show all \(facts.total)" : "Show hidden" : nil,
                  news: isOpen ? nil : facts.news(now), brief: facts.news(now, from: false), search: isOpen && facts.past.count > 4)
        put(refill: true)
        needsLayout = true
    }
    /// Pinned ones first.
    private var kept: [PastSession] { facts.past.filter { facts.pinned.contains($0.sessionId) } + facts.past.filter { !facts.pinned.contains($0.sessionId) } }
    private var manyAccounts: Bool { isOpen && Set((facts.past + facts.hidden).map(\.account.id)).count > 1 }

    private func measure() {
        var y: CGFloat = 0
        tops = []; heights = []
        for (i, it) in items.enumerated() {
            var h = DT.Size.rowTall
            switch it {
            case .label: h = DT.Size.sectionHeader; if i > 0 { y += DT.Space.s12 }
            case .fold: y += DT.Space.s8
            default: break
            }
            tops.append(y); heights.append(h)
            y += h
        }
        list = y
    }
    func height(within width: CGFloat) -> CGFloat { head.height + list }

    // MARK: Opening and folding

    func open(_ q: String? = nil) {
        if let q { query = q; head.find.stringValue = q; if isOpen { onHeight?(false) { [weak self] in self?.build() } } }
        if !isOpen {
            onHeight?(true) { [weak self] in guard let self else { return }; self.isOpen = true; self.build() }
            for v in views.values { MMotion.appear(v, duration: DT.Motion.slide) }
        }
        onShow?()
        if !head.find.isHidden { head.find.focus() } else { window?.makeFirstResponder(self) }
    }
    func fold() {
        guard isOpen else { return }
        endRename(true)
        let had = window.map { MainWindowController.focus(in: $0, isInside: self) } ?? false
        onHeight?(true) { [weak self] in guard let self else { return }; self.isOpen = false; self.query = ""; self.showsHidden = false; self.head.find.stringValue = ""; self.cursor = nil; self.build() }
        onFold?()
        if had { onLeave?() }
    }
    /// First the search, then the list.
    private func escape() { if !query.isEmpty { head.find.stringValue = ""; typed("") } else { fold() } }
    private func typed(_ q: String) {
        query = q
        cursor = nil
        onHeight?(false) { [weak self] in self?.build() }
        if isOpen { onShow?() }
    }
    private func goOnWithFirst() {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty, let i = items.firstIndex(where: { if case .past = $0 { return true }; return false }) else { return }
        go(i)
    }

    // MARK: Where it stands

    private weak var clip: NSClipView?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let c = enclosingScrollView?.contentView
        guard c !== clip else { return }
        if let clip { NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip) }
        clip = c
        if let c { c.postsBoundsChangedNotifications = true; NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: c) }
    }
    @objc private func moved() { stick(); put() }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() { super.layout(); stick(); put() }
    /// How much of the page's top is taken by the buttons in its corners, where the column is as wide as the page.
    var clear: CGFloat = 0 { didSet { if clear != oldValue { needsLayout = true } } }
    private var topInPage: CGFloat { (clip?.documentView).map { convert(NSPoint.zero, to: $0).y } ?? 0 }
    /// The heading keeps to the top edge of the page while there is list under it.
    private func stick() {
        var y: CGFloat = 0
        var at = false
        if isOpen, let clip { let d = clip.bounds.minY + clear - topInPage; at = d > -0.5 && clip.bounds.minY > 0.5; y = max(0, min(d, max(0, list - DT.Size.rowTall))) }
        head.isStuck = at
        head.above = head.isStuck ? clear : 0
        head.frame = NSRect(x: 0, y: y - head.above, width: bounds.width, height: head.height + head.above)
    }
    /// Where the page has to be scrolled to for the heading to stand at its top.
    var headTop: CGFloat { max(0, topInPage - clear) }

    private func put(refill: Bool = false) {
        guard bounds.width > 1, tops.count == items.count else { return }
        var from: CGFloat = 0, to: CGFloat = 1200
        let h = head.height
        if let clip, let doc = clip.documentView { let v = convert(clip.bounds, from: doc); from = v.minY - 120; to = v.maxY + 120 }
        let at = Dictionary(items.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { a, _ in a })
        for (k, v) in views { if let i = at[k], h + tops[i] + heights[i] < from || h + tops[i] > to, renaming == nil || renaming!.path != (v as? EarlierRow)?.past?.path { drop(k, v) } }
        for (i, it) in items.enumerated() {
            let y = h + tops[i]
            if y + heights[i] < from { continue }
            if y > to { break }
            let v: NSView, new = views[it.key] == nil
            if let was = views[it.key] { v = was } else { v = make(it); views[it.key] = v; addSubview(v, positioned: .below, relativeTo: head) }
            if new || refill { fill(v, it) }
            let f = NSRect(x: 0, y: y, width: bounds.width, height: heights[i])
            if v.frame != f { v.frame = f }
            (v as? MInteractiveView)?.keyboardFocusRing = hasKeyboard && i == cursor
        }
    }
    private func drop(_ k: String, _ v: NSView) {
        views[k] = nil
        v.removeFromSuperview()
        if let r = v as? EarlierRow, spare.count < 24 { r.keyboardFocusRing = false; spare.append(r) }
    }
    private func make(_ it: Item) -> NSView {
        switch it {
        case .label(let s): let l = MSectionHeader(s); l.tone = DT.ink2; return l
        case .nothing(let s): return Quiet(s)
        case .fold(let n, let open): return Fold("\(n) hidden", open: open) { [weak self] in self?.toggleHidden() }
        case .quiet(let s):
            let r = PageRow(s.title, lead: LanternView(s.state, size: DT.Size.lantern)) { [weak self] in self?.onQuiet?(s.id) }
            r.isFocusable = false
            r.menuAsked = { [weak self, weak r] in r.flatMap { self?.quietMenu?(s.id, $0) } ?? [] }
            return r
        case .past, .hidden: return spare.popLast() ?? EarlierRow()
        }
    }
    private func fill(_ v: NSView, _ it: Item) {
        switch it {
        case .quiet(let s): if let r = v as? PageRow { HomePage.fill(r, s, end: "Still running, quiet for \(s.age)") }
        case .fold(let n, let open): (v as? Fold)?.show("\(n) hidden", open: open)
        case .nothing(let s): (v as? Quiet)?.words.text = s
        case .past(let p), .hidden(let p):
            guard let r = v as? EarlierRow else { return }
            var hid = false
            if case .hidden = it { hid = true }
            let q = query.trimmingCharacters(in: .whitespaces)
            r.show(p, hidden: hid, fresh: facts.fresh.contains(p.sessionId), pinned: facts.pinned.contains(p.sessionId), crest: manyAccounts ? facts.crests[p.account.id] : nil, day: SessionDays.ago(p.modified, now), hits: isOpen && !q.isEmpty ? Self.hits(q, p.title ?? "") : [])
            r.onClick = { [weak self, weak r] in if let self, let r { if hid { self.back(p) } else { self.onOpen?(p, r) } } }
            r.onPencil = { [weak self, weak r] in if let self, let r { self.rename(r) } }
            r.onCross = { [weak self] in self?.hide(p) }
            r.onBack = { [weak self] in self?.back(p) }
            r.menuAsked = { [weak self, weak r] in r.flatMap { self?.menu(p, $0, hid) } ?? [] }
        default: break
        }
    }
    /// Every place in the name where one of the words stands.
    static func hits(_ q: String, _ name: String) -> [NSRange] {
        let t = name as NSString
        var out: [NSRange] = []
        for w in q.split(whereSeparator: \.isWhitespace) {
            let r = t.range(of: String(w), options: [.caseInsensitive])
            if r.location != NSNotFound { out.append(r) }
        }
        out.sort { $0.location < $1.location }
        return out.reduce(into: []) { l, r in if let e = l.last, NSMaxRange(e) >= r.location { l[l.count - 1].length = max(NSMaxRange(e), NSMaxRange(r)) - e.location } else { l.append(r) } }
    }

    // MARK: Deeds

    private func menu(_ p: PastSession, _ row: EarlierRow, _ hidden: Bool) -> [MMenu.Item] {
        func line(_ t: String, _ icon: String, _ key: String? = nil, _ act: @escaping () -> Void) -> MMenu.Item {
            let m = MMenuRow(t, shortcut: key) { act() }
            m.leading = .view(MMenuRow.picture(icon))
            return .row(m)
        }
        if hidden { return [line("Bring back", "back", "↩") { [weak self] in self?.back(p) }] }
        return [line("Continue", "terminal", "↩") { [weak self, weak row] in if let self, let row { self.onOpen?(p, row) } },
                line("Rename…", "pencil", "⇧⌘R") { [weak self, weak row] in if let self, let row { self.rename(row) } },
                line(facts.pinned.contains(p.sessionId) ? "Unpin" : "Keep at the top", "pin") { [weak self] in self?.onPin?(p) },
                line("Copy the command for the terminal", "copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(BringIn.command(p), forType: .string)
                    Toasts.show(Toast("Command copied", "Paste it in any terminal to go on there.", lead: .icon("copy")))
                }, .separator,
                line("Hide", "close", "⌫") { [weak self] in self?.hide(p) }]
    }
    private func hide(_ p: PastSession) {
        let at = cursor
        endRename(false)
        onHide?(p)
        // the keyboard goes on to the next one
        if hasKeyboard, let at { cursor = items.indices.filter { items[$0].isStop }.min { abs($0 - at) < abs($1 - at) }; put() }
    }
    private func back(_ p: PastSession) {
        onBack?(p)
        if facts.hidden.isEmpty { showsHidden = false }
        guard let i = items.firstIndex(where: { $0.key == "p:" + p.path }) else { return }
        reveal(i)
        put()
        (views["p:" + p.path] as? EarlierRow)?.flash()
    }
    private func toggleHidden() { onHeight?(true) { [weak self] in guard let self else { return }; self.showsHidden.toggle(); self.build() } }

    /// Its name turns into a field where it stands.
    private func rename(_ r: EarlierRow) {
        guard let p = r.past, renaming?.path != p.path else { return }
        endRename(true)
        let f = MTextField(placeholder: "Its own name again", text: p.title ?? "")
        f.frame = r.fieldFrame
        r.isEditing = true
        r.addSubview(f)
        f.field.setAccessibilityLabel("Session name")
        f.onSubmit = { [weak self] _ in self?.endRename(true, keyboard: true) }
        f.onCancel = { [weak self] in self?.endRename(false, keyboard: true); return true }
        let w = NotificationCenter.default.addObserver(forName: NSControl.textDidEndEditingNotification, object: f.field, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.endRename(true) } }
        renaming = (p.path, f, w)
        f.focus()
        f.field.currentEditor()?.selectAll(nil)
    }
    private func endRename(_ keep: Bool, keyboard: Bool = false) {
        guard let r = renaming else { return }
        renaming = nil
        NotificationCenter.default.removeObserver(r.watch)
        let text = r.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), row = r.field.superview as? EarlierRow
        r.field.removeFromSuperview()
        row?.isEditing = false
        if keep, let p = (facts.past + facts.hidden).first(where: { $0.path == r.path }), text != p.title { onRename?(p, text) }
        if keyboard { cursor = items.firstIndex { $0.key == "p:" + r.path }; window?.makeFirstResponder(self) }
    }

    // MARK: The keyboard

    private(set) var hasKeyboard = false
    override var acceptsFirstResponder: Bool { items.contains(where: \.isStop) && !KeyboardNav.isMouseDown }
    override func becomeFirstResponder() -> Bool {
        hasKeyboard = true
        if cursor == nil { cursor = items.firstIndex(where: \.isStop) }
        if let cursor { reveal(cursor) }
        put()
        return true
    }
    override func resignFirstResponder() -> Bool { hasKeyboard = false; put(); return true }
    private func step(_ d: Int) {
        let stops = items.indices.filter { items[$0].isStop }
        guard !stops.isEmpty else { return }
        KeyboardNav.begin()
        let at = cursor.flatMap(stops.firstIndex) ?? (d > 0 ? -1 : stops.count)
        if at == 0, d < 0, !head.find.isHidden { head.find.focus(); return }
        cursor = stops[max(0, min(stops.count - 1, at + d))]
        if let cursor { reveal(cursor) }
        put()
    }
    private func reveal(_ i: Int) {
        guard let clip, let doc = clip.documentView, tops.indices.contains(i) else { return }
        let r = convert(NSRect(x: 0, y: head.height + tops[i], width: 1, height: heights[i]), to: doc), v = clip.bounds, under = (isOpen ? head.height + clear : 0) + DT.Space.s24
        var y = v.minY
        if r.minY < v.minY + under { y = r.minY - under } else if r.maxY > v.maxY - 40 { y = r.maxY + 40 - v.height }
        y = max(0, min(y, doc.frame.height - v.height))
        guard y != v.minY else { return }
        clip.setBoundsOrigin(NSPoint(x: 0, y: y))
        enclosingScrollView?.reflectScrolledClipView(clip)
    }
    private func go(_ i: Int) {
        switch items[i] {
        case .past(let p): reveal(i); put(); if let v = views[items[i].key] { onOpen?(p, v) }
        case .hidden(let p): back(p)
        case .quiet(let s): onQuiet?(s.id)
        case .fold: toggleHidden()
        default: break
        }
    }
    override func keyDown(with e: NSEvent) {
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { super.keyDown(with: e); return }
        switch e.keyCode {
        case 125: step(1)
        case 126: step(-1)
        case 121: step(8)
        case 116: step(-8)
        case 36, 76, 49: if let cursor { go(cursor) }
        case 51, 117: if let cursor, case .past(let p) = items[cursor] { hide(p) }
        case 53: if isOpen { escape() } else { super.keyDown(with: e) }
        default:
            // letters go on in the search
            guard isOpen, !head.find.isHidden, let c = e.characters, let u = c.unicodeScalars.first, u.value > 0x20, u.value < 0xF700, u.value != 0x7F else { super.keyDown(with: e); return }
            head.find.focus()
            head.find.stringValue += c
            typed(head.find.stringValue)
            if let ed = head.find.field.currentEditor() { ed.selectedRange = NSRange(location: (ed.string as NSString).length, length: 0) }
        }
    }
    /// ⇧⌘R, while one of them has the keyboard.
    func renameHere() -> Bool {
        guard hasKeyboard, let cursor, case .past = items[cursor] else { return false }
        reveal(cursor); put()
        guard let r = views[items[cursor].key] as? EarlierRow else { return false }
        rename(r)
        return true
    }

    #if DEBUG
    var rowsForChecks: [EarlierRow] { items.compactMap { views[$0.key] as? EarlierRow } }
    func showHiddenForPicture() { toggleHidden() }
    func renameForPicture(_ i: Int) { if rowsForChecks.indices.contains(i) { rename(rowsForChecks[i]) } }
    #endif

    // MARK: - Its parts

    private final class Quiet: NSView {
        let words: MWords
        init(_ s: String) { words = MWords(s, font: DT.font(.body), color: DT.ink2); super.init(frame: .zero); addSubview(words) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func layout() { super.layout(); words.frame = NSRect(x: DT.Space.s8, y: 0, width: bounds.width - DT.Space.s16, height: bounds.height) }
    }
    private final class Fold: MRow {
        private let mark = MFoldMark(tint: DT.ink2)
        init(_ s: String, open: Bool, press: @escaping () -> Void) {
            super.init(s, leading: .view(mark), action: press)
            style = .tall; onPage = true; isQuiet = true
            mark.set(open: open, animated: false)
        }
        required init?(coder: NSCoder) { fatalError() }
        func show(_ s: String, open: Bool) { if title != s { title = s }; mark.set(open: open, animated: true); setAccessibilityExpanded(open) }
    }

    /// "Earlier 62", Show fewer, and the search. On its own ground while the list goes by under it.
    final class Head: NSView {
        let find = MSearchField(placeholder: "Find by name, word, month or account"), more = MButton("", style: .ghost), news = MLink("", font: DT.font(.caption, .medium), shy: true) {}
        private var count: String?, isOpen = false, said = "", brief = ""
        var isStuck = false { didSet { if isStuck != oldValue { needsDisplay = true } } }
        /// How much of the page's top it covers as well.
        var above: CGFloat = 0 { didSet { if above != oldValue { needsLayout = true; needsDisplay = true } } }
        init() {
            super.init(frame: .zero)
            wantsLayer = true
            more.inRow = true
            news.rest = DT.ink2
            find.isHidden = true
            for v in [find, more, news] as [NSView] { addSubview(v) }
            find.field.setAccessibilityLabel("Find an earlier session")
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        private var top: CGFloat { isOpen ? DT.Space.s12 : 0 }
        var height: CGFloat { isOpen ? top + DT.Size.sectionHeader + (find.isHidden ? DT.Space.s8 : DT.Space.s4 + DT.Size.field + DT.Space.s16) : DT.Size.sectionHeader + DT.Space.s4 }
        func show(open: Bool, count c: String?, more m: String?, news n: String?, brief b: String?, search: Bool) {
            isOpen = open; count = c
            find.isHidden = !search
            more.isHidden = m == nil || n != nil
            if let m { more.title = m }
            news.isHidden = n == nil
            said = n ?? ""; brief = b ?? ""
            needsLayout = true; needsDisplay = true
        }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true; needsDisplay = true }
        private var line: NSRect { NSRect(x: DT.Space.s8, y: above + top, width: bounds.width - DT.Space.s16, height: DT.Size.sectionHeader) }
        override func layout() {
            super.layout()
            // where there is no room to say from where, only how many and since when
            if !news.isHidden { let t = ceil(MType.line(said, news.font).width) > line.width - 90 ? brief : said; if news.text != t { news.text = t } }
            let l = line, m = more.intrinsicContentSize, n = news.intrinsicContentSize
            more.frame = NSRect(x: l.maxX - m.width + DT.Space.s8, y: l.midY - m.height / 2, width: m.width, height: m.height)
            let w = min(n.width, l.width - 90)
            news.frame = NSRect(x: l.maxX - w, y: (l.midY - n.height / 2).rounded(), width: w, height: n.height)
            find.frame = NSRect(x: DT.Space.s8, y: l.maxY + DT.Space.s4, width: bounds.width - DT.Space.s16, height: DT.Size.field)
        }
        override func draw(_ dirtyRect: NSRect) {
            if isStuck {
                // opaque but for its last 12, over which the list goes out
                DT.sheet.setFill()
                NSRect(x: 0, y: 1, width: bounds.width, height: bounds.height - 13).fill()   // the sheet keeps its edge
                DT.rising(DT.sheet)?.draw(in: NSRect(x: 0, y: bounds.height - 12, width: bounds.width, height: 12), angle: -90)
            }
            let l = line, w = MDraw.words("Earlier", in: l, font: DT.font(.caption, .medium), color: DT.ink2)
            if let count { MDraw.words(count, in: NSRect(x: l.minX + ceil(w) + DT.Space.s8, y: l.minY, width: 80, height: l.height), font: DT.tabular(.footnote), color: DT.ink2) }
        }
        override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return v === self && !isStuck ? nil : v }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    }
}

/// An earlier session on a project's page.
@MainActor final class EarlierRow: MRow {
    private(set) var past: PastSession?
    private var hiddenAway = false, crest: String?, day = "", pinned = false
    var onPencil: (() -> Void)?, onCross: (() -> Void)?, onBack: (() -> Void)?
    var menuAsked: (() -> [MMenu.Item])?
    private let deeds = Deeds(), tail = Tail()
    /// Its name is a field now.
    var isEditing = false { didSet { if isEditing != oldValue { titleColor = isEditing ? .clear : nil; sync() } } }

    init() {
        super.init("", leading: .view(LanternView(.resting, size: DT.Size.lantern)))
        style = .tall
        onPage = true
        isFocusable = false
        accessoryInset = DT.Space.s8
        accessories = [deeds, tail]
        deeds.pencil.onClick = { [weak self] in self?.onPencil?() }
        deeds.cross.onClick = { [weak self] in self?.onCross?() }
        deeds.back.onClick = { [weak self] in self?.onBack?() }
        NotificationCenter.default.addObserver(self, selector: #selector(sync), name: KeyboardNav.didChange, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    func show(_ p: PastSession, hidden: Bool, fresh: Bool, pinned pin: Bool, crest c: String?, day d: String, hits: [NSRange]) {
        if past?.path != p.path { reused() }
        past = p; hiddenAway = hidden; crest = c; day = d; pinned = pin
        let name = p.title ?? SessionNames.picture
        if title != name { title = name }
        titleHits = hits
        titleWeight = fresh ? .semibold : .regular
        // how it ended, or else how it began
        toolTip = hidden ? nil : p.ending ?? p.firstPrompt.map { LauncherFormat.clip($0, 120) }
        accessibilityText = "\(name), \(d)" + (fresh ? ", new" : "")
        tail.show(d, crest: c, pinned: pin)
        sync()
    }
    private var shows: Bool { !isEditing && (isHovered || holdsHover || keyboardFocusRing && KeyboardNav.active) }
    @objc private func sync() {
        guard past != nil else { return }
        deeds.show(shows, back: hiddenAway)
        needsLayout = true
        needsDisplay = true
    }
    override var keyboardFocusRing: Bool { didSet { if keyboardFocusRing != oldValue { sync() } } }
    override func hoverChanged() { super.hoverChanged(); sync() }
    override var nameTail: CGFloat { shows ? DT.Space.s16 : super.nameTail }
    /// Where the name stands, for the field that takes its place: its words stay where they were.
    var fieldFrame: NSRect { layoutSubtreeIfNeeded(); let x = DT.Space.s8 + leadingSlot + DT.Space.s8 - DT.Space.s8; return NSRect(x: x, y: ((bounds.height - DT.Size.field) / 2).rounded(), width: max(80, bounds.width - DT.Space.s8 - tail.intrinsicContentSize.width - x - DT.Space.s8), height: DT.Size.field) }
    /// Back again: it says where.
    func flash() {
        guard let l = layer, MMotion.canAnimate(self) else { return }
        let a = CABasicAnimation(keyPath: "backgroundColor")
        a.fromValue = MOverlayPaint.cg(DT.press, for: self); a.toValue = NSColor.clear.cgColor; a.duration = DT.Motion.sheet
        l.add(a, forKey: "earlier.flash")
    }

    private func menu() -> Bool { let m = menuAsked?() ?? []; if !m.isEmpty { MMenu(m).present(from: self) }; return !m.isEmpty }
    override func rightMouseDown(with event: NSEvent) { _ = menu() }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func accessibilityPerformShowMenu() -> Bool { menu() }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        hiddenAway ? [NSAccessibilityCustomAction(name: "Bring back") { [weak self] in self?.onBack?(); return true }]
            : [NSAccessibilityCustomAction(name: "Rename") { [weak self] in self?.onPencil?(); return true }, NSAccessibilityCustomAction(name: "Hide") { [weak self] in self?.onCross?(); return true }]
    }

    /// The pencil and the cross take no room until they are there.
    private final class Deeds: NSView {
        let pencil = MIconButton("pencil", label: "Rename (⇧⌘R)", size: .row), cross = MIconButton("close", label: "Hide (⌫)", size: .row), back = MButton("Bring back", style: .ghost)
        private var on = false, isBack = false
        init() {
            super.init(frame: .zero)
            back.inRow = true
            for v in [pencil, cross, back] as [MInteractiveView] { v.isFocusable = false; v.isHidden = true; addSubview(v) }
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        private var items: [NSView] { on ? isBack ? [back] : [pencil, cross] : [] }
        override var intrinsicContentSize: NSSize { let s = items.map(\.intrinsicContentSize); return NSSize(width: s.isEmpty ? 0 : s.reduce(0) { $0 + $1.width } + CGFloat(s.count - 1) * 2, height: DT.Size.control) }
        func show(_ s: Bool, back b: Bool) {
            guard s != on || b != isBack else { return }
            on = s; isBack = b
            for v in [pencil, cross] as [NSView] { v.isHidden = !s || b }
            back.isHidden = !s || !b
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
        override func layout() {
            super.layout()
            var x: CGFloat = 0
            for v in items { let s = v.intrinsicContentSize; v.frame = NSRect(x: x, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height); x += s.width + 2 }
        }
    }
    private final class Tail: NSView {
        private var words = "", crest: String?, pinned = false
        static let day: CGFloat = 72
        init() { super.init(frame: .zero); setAccessibilityElement(false) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        func show(_ d: String, crest c: String?, pinned p: Bool) { words = d; crest = c; pinned = p; invalidateIntrinsicContentSize(); needsDisplay = true }
        override var intrinsicContentSize: NSSize { NSSize(width: Self.day + (crest == nil ? 0 : 18 + DT.Space.s4) + (pinned ? 12 + DT.Space.s8 : 0), height: DT.Size.row) }
        override func draw(_ dirtyRect: NSRect) {
            let f = DT.tabular(.footnote), w = min(Self.day, ceil(MType.line(words, f).width) + 1)
            MDraw.words(words, in: NSRect(x: bounds.width - w, y: 0, width: w, height: bounds.height), font: f, color: DT.ink2)
            var x: CGFloat = 0
            if pinned { MDraw.icon("pin", size: 12, color: DT.ink2, in: NSRect(x: x, y: 0, width: 12, height: bounds.height)); x += 12 + DT.Space.s8 }
            if let crest, let g = NSGraphicsContext.current?.cgContext { Crest.paint(crest, in: CGRect(x: x, y: (bounds.height - 18) / 2, width: 18, height: 18), tint: DT.ink2.usingColorSpace(.sRGB)?.cgColor ?? .black, printed: false, g) }
        }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    }
}

// MARK: - From what was read

extension BringIn {
    static func past(_ s: EarlierSession, _ accounts: [String: Account]) -> PastSession? {
        guard let a = accounts[s.account] else { return nil }
        return PastSession(sessionId: s.id, account: a, path: s.path, cwd: s.cwd, modified: s.last, startedAt: s.started, sizeBytes: 0, firstPrompt: s.prompt, title: s.name, lastPrompt: nil, place: s.place, ending: s.ending)
    }
    private static var byId: [String: Account] { Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }

    /// Every earlier session that stands with this project, the hidden ones apart. Those open in here or elsewhere are the
    /// page's to leave out.
    static func earlier(in project: String) -> (past: [PastSession], hidden: [PastSession]) {
        let book = EarlierBook.shared, here = standing.union([project]), all = byId
        var home: [String: String] = [:], past: [PastSession] = [], hidden: [PastSession] = []
        for s in EarlierIndex.shared.sessions {
            let h = home[s.cwd] ?? book.home(of: s.cwd, standing: here)
            home[s.cwd] = h
            guard h == project, let p = self.past(s, all) else { continue }
            if book.isHidden(s.id) { hidden.append(p) } else { past.append(p) }
        }
        let place = Dictionary(book.kept.hidden.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return (past, hidden.sorted { (place[$0.sessionId] ?? 0) < (place[$1.sessionId] ?? 0) })
    }
    /// For ⌘K: all but the hidden ones and the ones in places nobody keeps. (Downloads counts as one when projects are
    /// offered, but somebody who looks for a session by its name looks for it there too.)
    static func recents() -> [PastSession] {
        let book = EarlierBook.shared, all = byId, home = NSHomeDirectory(), here = standing
        return EarlierIndex.shared.sessions.compactMap { s in book.isHidden(s.id) || isTemporary(s.cwd, home) && !(s.cwd + "/").hasPrefix(home + "/Downloads/") && !here.contains(s.cwd) ? nil : past(s, all) }
    }

    /// The line that goes on with it in any shell. The account is told by its folder, as Claude Code itself has it.
    static func command(_ p: PastSession) -> String { command(p.cwd, p.account, p.sessionId) }
    static func command(_ cwd: String, _ a: Account, _ id: String) -> String {
        "cd \(ImageInput.shellEscape(cwd)) && " + (a.isPrimary ? "" : "CLAUDE_CONFIG_DIR=\(ImageInput.shellEscape(a.dir.path)) ") + "claude --resume \(ImageInput.shellEscape(id))"
    }
}
