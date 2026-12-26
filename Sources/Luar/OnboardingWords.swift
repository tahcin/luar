import AppKit

// The words of a step (onboarding.js, "the words"): title, lead, one piece of paper with what there is to choose, a quiet
// line, and the buttons. They stand on the roofs, so the buttons are in the same place at every step and the rest grows
// upwards; a list that is too long scrolls. Every part is one of the app's own.

/// What the page was asked to do.
enum OnbAsk: Equatable {
    case go, skip, back
    /// A choice among a few: an account, the kind of one, asking or not.
    case pick(String)
    case tick(String), tickAll
    /// Looking into a project, and one of its sessions left out or taken; the ones tried once; one that runs elsewhere.
    case inside(String), session(String), more, goTo(String)
    case tells(Bool)
    case folder, empty, another
    case name(String)
    /// What to call them, as it is being written.
    case you(String)
    case link(String)
}

/// A row on the step's paper. Space chooses it; Return goes on, as anywhere on the page, so it passes that along.
@MainActor final class OnbRow: MRow {
    let ask: OnbAsk
    /// It holds something but is nothing to press.
    var isFlat = false
    var box: MCheckbox?
    private let end: MWords?

    init(_ title: String, line: String? = nil, end: String? = nil, wants: Bool = false, lead: NSView? = nil, ask: OnbAsk, tall: Bool = false, press: @escaping (OnbAsk) -> Void) {
        self.ask = ask
        self.end = end.map { MWords($0, font: DT.tabular(.footnote), color: wants ? DT.needs : DT.ink3) }
        super.init(title, subtitle: line, leading: lead.map { .view($0) } ?? .none) {}
        onClick = { press(ask) }
        style = line == nil ? .tall : .double
        slotInset = DT.Space.s4
        isFocusable = true
        accessoryInset = DT.Space.s12
        if let e = self.end { accessories = [e] }
        speak()
    }
    /// A project: its tick, its drawing, how many and when last, and the way into it.
    private(set) var project: (line: BringLine, id: String)?
    convenience init(_ p: OnbProject, press: @escaping (OnbAsk) -> Void) {
        let line = BringLine(p)
        self.init(p.name, lead: line.tick, ask: .tick(p.id), press: press)
        project = (line, p.id)
        box = line.tick.box
        accessibilityRoleValue = .checkBox
        accessoryInset = DT.Space.s4
        line.ends.column = 84
        if let l = line.lamp { addSubview(l) }
        let into = MIconButton("chevron-right", label: "Look into \(p.name) (→)", size: .row) { press(.inside(p.id)) }
        into.isFocusable = false
        way = p.sessions.isEmpty ? nil : into
        accessories = p.sessions.isEmpty ? [line.ends, Room()] : [line.ends, into]
    }
    private(set) var way: MIconButton?
    private final class Room: NSView { override var intrinsicContentSize: NSSize { NSSize(width: DT.Size.iconButtonInRow, height: 1) } }
    func show(_ p: OnbProject, _ pick: BringPick, _ now: Date) {
        project?.line.show(p, pick, now)
        titleColor = pick.tick(p.id) == .off ? DT.ink2 : nil
        accessibilityText = BringLine.spoken(p, pick, now)
    }
    override var accessoryAir: CGFloat { super.accessoryAir + (project?.line.lamp == nil ? 0 : 18) }
    override func layout() {
        super.layout()
        guard let l = project?.line.lamp else { return }
        let x = DT.Space.s8 + slotInset + leadingSlot + slotGap, w = min(ceil(MType.line(title, DT.font(.body, titleWeight)).width), nameEnds - x)
        l.frame = NSRect(x: (x + w + DT.Space.s6).rounded(), y: ((bounds.height - 12) / 2).rounded(), width: 12, height: 12)
    }
    required init?(coder: NSCoder) { fatalError() }
    private func speak() { accessibilityText = [title, subtitle, end?.text].compactMap { $0 }.joined(separator: ", ") }

    func choose(_ on: Bool) {
        isSelected = on
        accessories = on ? [ArtIcon("check", size: 16, tint: DT.ink)] : []
        accessibilityRoleValue = .radioButton
    }
    /// 32 wide in front, 4 more before the words: rows with a crest or a drawing.
    override var leadingSlot: CGFloat { if case .view(let v) = leading { return v.intrinsicContentSize.width > 40 ? 44 : 32 }; return super.leadingSlot }
    override var acceptsFirstResponder: Bool { !isFlat && super.acceptsFirstResponder }
    override func hitTest(_ point: NSPoint) -> NSView? { let v = super.hitTest(point); return isFlat && v === self ? nil : v is MCheckbox || v is BringTick || v is MProjectMark ? self : v }
    override func keyDown(with event: NSEvent) { if event.keyCode == 49 { perform() } else { nextResponder?.keyDown(with: event) } }
    override func accessibilityValue() -> Any? { accessibilityRoleValue == .button ? nil : (box?.isChecked ?? isSelected) ? 1 : 0 }
    override func isAccessibilityElement() -> Bool { !isFlat }
}

/// The name of a new folder, after the place it will be in.
@MainActor private final class OnbNameField: MTextField {
    private let place = MWords("~/Code/", font: DT.font(.body), color: DT.ink3), icon = ArtIcon("folder", size: 16, tint: DT.ink3)
    init(_ name: String) { super.init(text: name); addSubview(icon); addSubview(place); field.setAccessibilityLabel("Name of the new folder, in Code in your home folder") }
    required init?(coder: NSCoder) { fatalError() }
    override var leadingInset: CGFloat { DT.Space.s12 + 16 + DT.Space.s8 + place.intrinsicContentSize.width - 2 }
    override func layout() {
        super.layout()
        icon.frame = NSRect(x: DT.Space.s12, y: (bounds.height - 16) / 2, width: 16, height: 16)
        let s = place.intrinsicContentSize
        place.frame = NSRect(x: DT.Space.s12 + 24, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
    }
}

/// A list that ends by fading while there is more of it.
@MainActor private final class OnbList: NSView {
    private let scroll = NSScrollView(), sheet = Sheet(), fade = CAGradientLayer()
    let rows: [OnbRow]
    private final class Sheet: NSView { override var isFlipped: Bool { true } }
    init(_ rows: [OnbRow]) {
        self.rows = rows
        super.init(frame: .zero)
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = sheet
        rows.forEach(sheet.addSubview)
        addSubview(scroll)
        fade.startPoint = CGPoint(x: 0.5, y: 0); fade.endPoint = CGPoint(x: 0.5, y: 1)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(edges), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    var wanted: CGFloat { rows.reduce(0) { $0 + $1.intrinsicContentSize.height } }
    var top: CGFloat { get { scroll.contentView.bounds.minY } set { scroll.contentView.scroll(to: NSPoint(x: 0, y: newValue)); scroll.reflectScrolledClipView(scroll.contentView); edges() } }
    func reveal(_ r: OnbRow) { sheet.scrollToVisible(r.frame.insetBy(dx: 0, dy: -DT.Space.s24)) }
    override func layout() {
        super.layout()
        scroll.frame = bounds
        sheet.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, wanted))
        var y: CGFloat = 0
        for r in rows { let h = r.intrinsicContentSize.height; r.frame = NSRect(x: 0, y: y, width: bounds.width, height: h); y += h }
        edges()
    }
    @objc private func edges() {
        let h = bounds.height, up = top > 2, down = top + h < wanted - 2
        guard up || down, h > 60 else { layer?.mask = nil; veil?.isHidden = true; return }
        guard MOverlayPaint.usesLayers(window) else { veil(down); return }
        fade.frame = layer?.bounds ?? bounds
        let full = CGColor(gray: 0, alpha: 1), none = CGColor(gray: 0, alpha: 0)
        // the layer of a flipped view counts from the top
        fade.colors = [up ? none : full, full, full, down ? none : full]
        fade.locations = [0, NSNumber(value: Double(20 / h)), NSNumber(value: Double(1 - 28 / h)), 1]
        layer?.mask = fade
    }
    /// Pictures don't see a mask: the paper's own colour rises over the end instead.
    private var veil: Veil?
    private func veil(_ down: Bool) {
        let v = veil ?? Veil(); veil = v
        if v.superview == nil { addSubview(v) }
        v.isHidden = !down
        v.frame = NSRect(x: 0, y: bounds.height - 28, width: bounds.width, height: 28)
    }
    private final class Veil: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { DT.rising(DT.pop)?.draw(in: bounds, angle: 90) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - The column

@MainActor final class OnbColumn: NSView, MGrounded {
    var ground: Ground? { .paper }
    let step: OnbStep
    private(set) var say: OnbSay
    private let press: (OnbAsk) -> Void
    private let title: MWords, lead: MWords
    let sheet: MPaper?
    private var fine: [PageSentence] = []
    let go: MButton
    private(set) var skip: MButton?, back: MButton?
    private var list: OnbList?
    /// The sessions of the project that is looked into.
    private(set) var sessions: BringSessionsView?
    private let now = Date()
    private var rows: [OnbRow] = []
    private var rule: NSView?
    private var field: MTextField?, problem: MWords?
    private var command: MWords?, dollar: MWords?
    /// Around the paper while the small terminal has the keyboard.
    private lazy var edge: MLayerView = { let e = MLayerView(border: DT.ink, radius: DT.Radius.sheet); e.borderWidth = 1.5; e.isHidden = true; return e }()
    private(set) var terminal: OnbTerminal?
    private var notices: OnbRow?, noticesSwitch: MToggle?
    private var foot: [MButton] = []

    init(_ step: OnbStep, _ say: OnbSay, hasBack: Bool, terminal: OnbTerminal?, press: @escaping (OnbAsk) -> Void) {
        self.step = step; self.say = say; self.press = press
        title = MWords(say.title, font: DT.display(), line: 40, balanced: true)
        lead = MWords(say.lead, font: DT.lead(), color: DT.ink2, line: 22)
        if case .none = say.paper { sheet = nil } else { sheet = MPaper(lift: .floating, fill: .pop) }
        go = MButton(say.go, style: .primary, shortcut: say.isOff ? nil : "↩")
        super.init(frame: .zero)
        wantsLayer = true
        go.plainKeys = true
        go.isEnabled = !say.isOff
        go.disabledReason = say.isOff ? "The installer isn’t finished yet" : nil
        go.onClick = { press(.go) }
        for v in [title, lead] { addSubview(v) }
        title.setAccessibilityRole(.staticText)
        if let sheet { addSubview(sheet); fill(sheet, terminal) }
        fine = say.fine.map { p in
            let s = PageSentence(p, font: DT.font(.body), line: 18)
            s.onLink = { id, _ in press(.link(id)) }
            addSubview(s)
            return s
        }
        addSubview(go)
        if let w = say.skip { let b = MButton(w, style: .ghost) { press(.skip) }; skip = b; addSubview(b) }
        if hasBack { let b = MButton("Back", style: .ghost, symbol: "back") { press(.back) }; b.edgeAlignment = .trailing; back = b; addSubview(b) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    /// Only its parts take clicks: between them the window can be moved.
    override func hitTest(_ point: NSPoint) -> NSView? { let v = super.hitTest(point); return v === self ? nil : v }

    // MARK: What is on the paper

    private func fill(_ p: MPaper, _ t: OnbTerminal?) {
        func rule_() { let r = Hairline(); rule = r; p.addSubview(r) }
        func choice(_ c: OnbPaper.Choice) -> OnbRow {
            let r = OnbRow(c.title, line: c.line, lead: c.crest.map { CrestView($0, size: 30) }, ask: .pick(c.id), press: press)
            r.choose(c.on)
            return r
        }
        switch say.paper {
        case .none: break
        case .you(let s):
            let f = NameField(s, size: 24, placeholder: "Your name")
            f.isLined = false
            f.onChange = { [press] t in press(.you(t)) }
            f.onSubmit = { [press] _ in press(.go) }
            f.onCancel = { [press] in press(.back); return true }
            field = f
            p.addSubview(f)
        case .command(let s):
            let w = MWords(s, font: OnbTerminal.font, line: OnbTerminal.line), d = MWords("$", font: OnbTerminal.font, color: DT.ink3, line: OnbTerminal.line)
            command = w; dollar = d
            d.setAccessibilityElement(false)
            p.addSubview(w); p.addSubview(d)
        case .terminal:
            if let t { terminal = t; p.addSubview(t); p.addSubview(edge) }
        case .choices(let all, let label):
            rows = all.map(choice)
            group(p, label)
        case .logins(let all, let one):
            rows = all.map { c in
                guard one else { return choice(c) }
                let r = OnbRow(c.title, line: c.line, lead: c.crest.map { CrestView($0, size: 30) }, ask: .pick(c.id), press: press)
                r.isFlat = true; r.onClick = nil
                r.setAccessibilityElement(true)
                return r
            }
            let l = OnbList(rows); list = l; p.addSubview(l)
            if !one { group(l, "New sessions start on") }
            rule_()
            let more = OnbRow("Log in to another account", lead: Lead("plus", 16), ask: .another, press: press)
            more.isQuiet = true
            rows.append(more); p.addSubview(more)
            return
        case .offers(let all): rows = all.map { o in OnbRow(o.title, line: o.line, lead: Lead(o.icon, 20), ask: o.id == "folder" ? .folder : .empty, press: press) }
        case .name(let s, let why):
            let f = OnbNameField(s)
            f.onChange = { [weak f, press] t in
                let c = Self.folderName(t)
                if c != t, let f { let at = f.field.currentEditor()?.selectedRange.location ?? c.count; f.stringValue = c; f.field.currentEditor()?.selectedRange = NSRange(location: min(at, c.count), length: 0) }
                press(.name(c))
            }
            f.onSubmit = { [press] _ in press(.go) }
            f.onCancel = { [press] in press(.skip); return true }
            field = f
            p.addSubview(f)
            if let why { let w = MWords(why, font: DT.font(.footnote), color: DT.needs); problem = w; p.addSubview(w) }
        case .projects(let pick, let more, _):
            var mine = pick.main.map { OnbRow($0, press: press) }
            if !pick.minor.isEmpty {
                let fold = MFoldMark(tint: DT.ink3), r = OnbRow(pick.minorWords, lead: fold, ask: .more, press: press)
                fold.set(open: more, animated: false)
                r.isQuiet = true
                r.setAccessibilityExpanded(more)
                mine.append(r)
                if more { mine += pick.minor.map { OnbRow($0, press: press) } }
            }
            rows = mine
            let l = OnbList(mine); list = l; p.addSubview(l)
            group(l, "Projects")
            rule_()
            foot = [MButton("Choose another folder…", style: .ghost) { [press] in press(.folder) }]
            if pick.main.count > 1 { foot.append(MButton(pick.isAll ? "Untick all" : "Tick all", style: .ghost) { [press] in press(.tickAll) }) }
            foot.forEach(p.addSubview)
            paint(pick)
            return
        case .sessions(let q, let pick):
            let v = BringSessionsView(), many = BringWords.accounts(pick.all).count > 1
            v.now = now
            v.crest = { a in many ? OnbColumn.crest(a) : nil }
            v.onFlip = { [press] s in press(.session(s)) }
            v.onGo = { [press] s in press(.goTo(s.id)) }
            v.onLeave = { [press] in press(.back) }
            sessions = v
            v.isOn = { s in pick.has(q.id, s) }
            v.show(BringSessionsView.items(q, now, me: AppName.shown), keeps: false)
            p.addSubview(v)
            return
        case .careful(let asks, let tells, let refused):
            rows = [choice(.init(id: "ask", title: "Ask me first", line: "Claude stops and waits for your yes.", on: asks)),
                    choice(.init(id: "free", title: "Don’t ask", line: "Faster, but it can also delete things. For work you could lose.", on: !asks))]
            rule_()
            let s = MToggle(isOn: tells, label: "Tell me when Claude needs me") { [press] on in press(.tells(on)) }
            let n = OnbRow("Tell me when Claude needs me", line: refused ? "macOS said no. The lanterns still show it." : "A notice, only for sessions you aren’t looking at.", ask: .tells(!tells), press: press)
            n.isFlat = true; n.onClick = nil
            n.accessories = [s]
            notices = n; noticesSwitch = s
            p.addSubview(n)
            group(p, "Should Claude ask first?")
        }
        rows.forEach(p.addSubview)
    }
    /// By an account's folder. A picture has its own.
    static var crest: (String) -> String? = { id in let all = BringIn.accounts; return all.first { $0.id == id }.map { AccountPrefs.crest(for: $0, in: all) } }
    private func paint(_ pick: BringPick) {
        for r in rows { if let id = r.project?.id, let p = pick.project(id) { r.show(p, pick, now) } }
        if foot.count > 1 { foot[1].title = pick.isAll ? "Untick all" : "Tick all" }
    }
    private func group(_ v: NSView, _ label: String) { v.setAccessibilityElement(true); v.setAccessibilityRole(.group); v.setAccessibilityLabel(label) }
    /// "My first Site" is my-first-site.
    static func folderName(_ s: String) -> String {
        var out = ""
        for c in s.lowercased() { if c.isASCII, c.isLetter || c.isNumber { out.append(c) } else if out.last != "-", !out.isEmpty { out.append("-") } }
        return String(out.prefix(60))
    }

    /// The same page with other choices: nothing is made anew, so the keyboard stays where it is. false: it needs a new one.
    func update(_ n: OnbSay) -> Bool {
        // the same sheet of paper, greeting them now
        if case .you = say.paper, case .you = n.paper {
            let other = n.title != say.title
            title.text = n.title; lead.text = n.lead
            skip?.isHidden = n.skip == nil
            say = n
            needsLayout = true
            if other { freshen(); if n.skip == nil { window?.makeFirstResponder(go) } }
            return true
        }
        guard n.title == say.title, n.go == say.go, n.skip == say.skip, n.isOff == say.isOff, n.fine.count == say.fine.count, n.fine == say.fine || zip(n.fine, say.fine).allSatisfy({ Self.isPlain($0) && Self.isPlain($1) }) else { return false }
        if n.brief == nil { for (f, p) in zip(fine, n.fine) where f.pieces != p { f.pieces = p } }
        switch (say.paper, n.paper) {
        case (.none, .none), (.terminal, .terminal): break
        case (.command(let a), .command(let b)) where a == b: break
        case (.choices(let a, _), .choices(let b, _)), (.logins(let a, _), .logins(let b, _)):
            guard a.map(\.id) == b.map(\.id) else { return false }
            for (r, c) in zip(rows, b) where !r.isFlat && r.isSelected != c.on { r.choose(c.on) }
        case (.careful(let a, _, let r), .careful(let b, let t, let s)):
            guard r == s else { return false }
            if a != b { rows[0].choose(b); rows[1].choose(!b) }
            noticesSwitch?.isOn = t
        case (.projects(let a, let m, let r), .projects(let b, let o, let s)):
            guard a.all.map(\.id) == b.all.map(\.id), a.main.map(\.id) == b.main.map(\.id), m == o, r == s, zip(a.all, b.all).allSatisfy({ $0.runs == $1.runs }) else { return false }
            paint(b)
        case (.sessions(let a, _), .sessions(let b, let pick)):
            guard a.id == b.id, let v = sessions else { return false }
            v.isOn = { s in pick.has(b.id, s) }
            if a != b { v.show(BringSessionsView.items(b, now, me: AppName.shown), keeps: true) } else { v.paint() }
        case (.name(_, let p), .name(_, let q)): guard p == q else { return false }
        case (.you, .you): break
        default: return false
        }
        if n.brief == nil, lead.text != n.lead { lead.text = n.lead }
        say = n
        needsLayout = true
        return true
    }
    /// Only words: the line can say something else in its place.
    private static func isPlain(_ p: [PageSentence.Piece]) -> Bool { p.allSatisfy { if case .text = $0 { return true }; return false } }
    /// A step's words after a change of state come up; the rest is simply there.
    func freshen() { for v in [title, lead] { MMotion.appear(v, duration: DT.Motion.slide) } }

    // MARK: The keyboard

    /// In the order of Tab: the list, the main button, the way round it, Back.
    var stops: [NSView] {
        var out: [NSView] = []
        if let t = terminal { out.append(t) }
        if let field { out.append(field.field) }
        let choices = rows.filter { !$0.isFlat && $0.accessibilityRoleValue == .radioButton }
        if let sessions, sessions.acceptsFirstResponder { out.append(sessions) }
        if let one = choices.first(where: \.isSelected) ?? choices.first { out.append(one) }
        out += rows.filter { !$0.isFlat && $0.accessibilityRoleValue != .radioButton } as [NSView]
        if let noticesSwitch { out.append(noticesSwitch) }
        out += foot as [NSView]
        out += fine.flatMap { s in s.pieces.compactMap { p in if case .link(_, let id) = p { return s.link(id) }; return nil } }
        out += [go.isEnabled ? go : nil, skip?.isHidden == true ? nil : skip, back].compactMap { $0 }
        return out
    }
    func focusStart(_ keep: OnbAsk?) {
        guard let window else { return }
        if let sessions, sessions.acceptsFirstResponder { window.makeFirstResponder(sessions); return }
        if let keep, let r = rows.first(where: { $0.ask == keep }) { window.makeFirstResponder(r); list?.reveal(r) }
        else if let field, say.paper == .none || say.skip != nil { field.focus(); field.field.currentEditor()?.selectAll(nil) }
        else if !go.isEnabled, let terminal { terminal.focus() }
        else { window.makeFirstResponder(go) }
    }
    func syncEdge() { guard terminal != nil, let sheet else { return }; edge.frame = sheet.bounds; edge.isHidden = terminal?.hasKeyboard != true }
    /// Which part has the keyboard.
    var focused: OnbAsk? { (window?.firstResponder as? OnbRow)?.ask }
    /// Arrows walk the list. Among a few to choose from they choose, too.
    func arrow(_ d: Int) -> Bool {
        if let sessions { if window?.firstResponder !== sessions { window?.makeFirstResponder(sessions) } else { sessions.move(d) }; return true }
        let choices = rows.filter { !$0.isFlat && $0.accessibilityRoleValue == .radioButton }, all = choices.isEmpty ? rows.filter { !$0.isFlat } : choices
        guard !all.isEmpty, field == nil else { return false }
        let here = all.firstIndex { $0 === window?.firstResponder }
        let i: Int
        if !choices.isEmpty { let on = all.firstIndex(where: \.isSelected) ?? 0; i = here == nil ? on : min(all.count - 1, max(0, on + d)) }
        else { i = here.map { min(all.count - 1, max(0, $0 + d)) } ?? (d > 0 ? 0 : all.count - 1) }
        window?.makeFirstResponder(all[i])
        list?.reveal(all[i])
        if !choices.isEmpty, !all[i].isSelected { all[i].perform() }
        return true
    }
    /// The project whose row has the keyboard.
    var here: OnbRow? { window?.firstResponder as? OnbRow }
    func revealMore() { if let list, let r = rows.first(where: { $0.ask == .more }) { list.layoutSubtreeIfNeeded(); list.top = r.frame.minY } }
    var listTop: CGFloat { get { list?.top ?? 0 } set { list?.layoutSubtreeIfNeeded(); list?.top = newValue } }
    /// For a check: a part by what it asks.
    func row(_ a: OnbAsk) -> OnbRow? { rows.first { $0.ask == a } }
    var hasField: Bool { field != nil }

    // MARK: Layout

    /// Puts everything under each other and returns the height, no higher than `most`: then the list gives way.
    func lay(width w: CGFloat, most: CGFloat, low: Bool) -> CGFloat {
        let gap = low ? DT.Space.s16 : DT.Space.s24
        var y: CGFloat = 0
        // a list that would show hardly a row comes before the second sentence
        var isBrief = false
        if let brief = say.brief, let list {
            let words = title.size(within: w + DT.Space.s4).height + DT.Space.s8 + MWords(say.lead, font: DT.lead(), line: 22).size(within: w).height + gap * 2 + DT.Size.control + DT.Space.s12 + 18
            let around = (foot.isEmpty ? 0 : DT.Size.control) + DT.Space.s8 * 4 + 1
            isBrief = most - words - around < min(list.wanted, DT.Size.rowTall * 5)
            let l = isBrief ? brief.lead : say.lead, f = isBrief ? brief.fine : say.fine
            if lead.text != l { lead.text = l }
            for (i, s) in fine.enumerated() { s.isHidden = i >= f.count; if i < f.count, s.pieces != f[i] { s.pieces = f[i] } }
        }
        let fine = self.fine.filter { !$0.isHidden }
        func put(_ v: NSView, _ h: CGFloat, after g: CGFloat) { y += g; v.frame = NSRect(x: 0, y: y, width: w, height: h); y += h }
        // a hair wider: the design sets this size a little closer than the font does
        put(title, title.size(within: w + DT.Space.s4).height, after: 0)
        title.frame.size.width = w + DT.Space.s4
        put(lead, lead.size(within: Self.unorphaned(lead.text, lead.font, w)).height, after: DT.Space.s8)
        let quiet = fine.reduce(CGFloat(0)) { $0 + $1.height(within: w) }, below = (fine.isEmpty ? 0 : DT.Space.s12 + quiet) + gap + DT.Size.control
        if let sheet {
            let h = layPaper(width: w, most: max(96, most - y - gap - below))
            put(sheet, h, after: gap)
            syncEdge()
        }
        for (i, f) in fine.enumerated() { put(f, f.height(within: w), after: i == 0 ? DT.Space.s12 : 0) }
        y += gap
        let g = go.intrinsicContentSize
        go.frame = NSRect(x: 0, y: y, width: g.width, height: g.height)
        if let skip { let s = skip.intrinsicContentSize; skip.frame = NSRect(x: g.width + DT.Space.s8, y: y, width: s.width, height: s.height) }
        if let back { let s = back.intrinsicContentSize; back.frame = NSRect(x: w - s.width + DT.Space.s8, y: y, width: s.width, height: s.height) }
        return y + g.height
    }
    /// A width at which the last line isn't one lost word, when that takes no more lines (`text-wrap: pretty`).
    static func unorphaned(_ s: String, _ f: NSFont, _ w: CGFloat) -> CGFloat {
        let n = MWords.wrap(s, f, w).count
        guard n > 1 else { return w }
        for k in stride(from: w, to: w * 0.7, by: -DT.Space.s8) {
            let l = MWords.wrap(s, f, k)
            if l.count > n { break }
            if l.last?.contains(" ") == true { return k }
        }
        return w
    }
    private func layPaper(width w: CGFloat, most: CGFloat) -> CGFloat {
        let p = DT.Space.s8, inner = w - p * 2
        var y = p
        if let command {
            let x = p + DT.Space.s12, two = MType.line("$ ", OnbTerminal.font).width, w = inner - DT.Space.s24 - two, h = command.size(within: w).height
            dollar?.frame = NSRect(x: x, y: y + p, width: two, height: OnbTerminal.line)
            command.frame = NSRect(x: x + two, y: y + p, width: w, height: h)
            return y + h + p * 3
        }
        if let terminal { let h = terminal.height; terminal.frame = NSRect(x: p, y: y, width: inner, height: h); return y + h + p }
        if case .you = say.paper, let field { field.frame = NSRect(x: p * 2, y: p, width: inner - p * 2, height: 44); return p * 2 + 44 }
        if let field {
            field.frame = NSRect(x: p * 2, y: y + p, width: inner - p * 2, height: DT.Size.field)
            y = field.frame.maxY + p
            if let problem { let h = problem.size(within: inner - p * 2).height; problem.frame = NSRect(x: p * 2, y: y, width: inner - p * 2, height: h); y += h + p }
            return y + p
        }
        func line() { guard let rule else { return }; rule.frame = NSRect(x: p * 2, y: y + p, width: inner - p * 2, height: 1); y += p * 2 + 1 }
        if let sessions {
            // a long list goes to the paper's foot; a short one ends with its last row
            let h = min(sessions.wanted(inner), max(DT.Size.rowTall * 2, most - y - p))
            sessions.frame = NSRect(x: p, y: y, width: inner, height: h)
            return y + h + p
        }
        let own = rows.filter { $0.superview === sheet }
        if let list {
            let after = own.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.height } + (foot.isEmpty ? 0 : DT.Size.control) + p * 2 + 1 + p
            let h = min(list.wanted, max(DT.Size.rowTall, most - y - after))
            list.frame = NSRect(x: p, y: y, width: inner, height: h)
            y += h
            line()
        }
        for r in own { let h = r.intrinsicContentSize.height; r.frame = NSRect(x: p, y: y, width: inner, height: h); y += h }
        if let notices { line(); let h = notices.intrinsicContentSize.height; notices.frame = NSRect(x: p, y: y, width: inner, height: h); y += h }
        if let a = foot.first {
            let s = a.intrinsicContentSize
            a.frame = NSRect(x: p, y: y, width: s.width, height: s.height)
            if foot.count > 1 { let t = foot[1].intrinsicContentSize; foot[1].frame = NSRect(x: p + inner - t.width, y: y, width: t.width, height: t.height) }
            y += s.height
        }
        return y + p
    }

    private final class Hairline: NSView {
        override func draw(_ dirtyRect: NSRect) { DT.rule.setFill(); bounds.fill() }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
    /// An icon in the middle of the 32 in front of a row.
    private final class Lead: NSView {
        private let icon: ArtIcon, z: CGFloat
        init(_ name: String, _ size: CGFloat) { z = size; icon = ArtIcon(name, size: size, tint: DT.ink3); super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32)); addSubview(icon) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: 32, height: 32) }
        override func layout() { super.layout(); icon.frame = NSRect(x: (32 - z) / 2, y: (32 - z) / 2, width: z, height: z) }
    }
}
