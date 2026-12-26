import AppKit

// "Bring in your sessions" (docs/redesign/HANDOVER.md, "Bringing in sessions"; bring.js, `defs.bring`): a strip of painted
// paper with every project's lantern on one string, the projects at the left, the sessions of the one you look at on the
// right. What is ticked stands in the sidebar afterwards, with its sessions under Earlier. Nothing is copied or moved.
//
// `wc.presentSheet("bring")`. A picture or a check gives its own facts (`BringFacts`).

/// What the sheet is about.
@MainActor struct BringFacts {
    var projects: [BringProject] = []
    /// Everything that is in the window already, for "Everything is here".
    var here: [BringProject] = []
    var decided: Set<String> = []
    var kept: [String: Set<String>] = [:]
    /// Not read yet.
    var reading = false
    /// Folders that are new since the sheet was last open.
    var news: (projects: [BringProject], since: Date)?
    /// Opened and closed without a word.
    var empties = 0
    /// Accounts of which nothing can be read.
    var unreadable: [String] = []
    /// By the account's folder: its name and its crest.
    var faces: [String: (name: String, crest: String)] = [:]
    /// The sidebar holds something.
    var hasSome = false
    var now = Date()

    static func live() -> BringFacts {
        let all = BringIn.accounts, book = EarlierBook.shared, index = EarlierIndex.shared, ready = BringIn.isReady
        var f = BringFacts(reading: !ready)
        f.faces = Dictionary(all.map { ($0.id, ($0.displayName, AccountPrefs.crest(for: $0, in: all))) }, uniquingKeysWith: { a, _ in a })
        f.hasSome = !BringIn.standing.isEmpty
        guard ready else { return f }
        f.projects = BringIn.missing(); f.here = BringIn.here()
        f.decided = Set(book.kept.decided); f.kept = BringIn.kept
        f.empties = index.empties; f.unreadable = index.unreadable.sorted()
        f.news = book.kept.decided.isEmpty ? nil : BringIn.news()
        return f
    }
}

@MainActor final class BringInSheet: SheetPage {
    let pageId = BringIn.sheet
    let title = "Bring in your sessions"
    let viewController = NSViewController()
    let page: BringInView
    /// Opened at one project.
    static var opensAt: String?

    #if DEBUG
    /// Films: shown instead of what there is.
    static var sample: BringFacts?
    #endif

    init(_ facts: BringFacts? = nil) {
        var facts = facts
        #if DEBUG
        facts = facts ?? Self.sample
        #endif
        page = BringInView(facts ?? .live(), isLive: facts == nil, at: Self.opensAt)
        Self.opensAt = nil
        viewController.view = page
    }
    var sheetWidth: CGFloat { page.kind.width }
    func sheetHeight(_ most: CGFloat) -> CGFloat { page.height(most) }
    func setVisible(_ on: Bool) { page.setVisible(on) }
    func makesRoom(forBack width: CGFloat) { page.leadsBack = width > 0 }
}

@MainActor final class BringInView: NSView, MGrounded, MTipSide {
    enum Kind: Equatable { case many, one, nothing, here, reading
        var width: CGFloat { self == .one || self == .nothing ? 640 : 920 }
        var isList: Bool { self == .many || self == .one || self == .reading }
    }
    var ground: Ground? { .paper }
    var tipSide: TipSide { .below }
    private(set) var kind: Kind
    private(set) var facts: BringFacts
    private(set) var pick: BringPick
    private let isLive: Bool
    /// The project whose sessions are shown.
    private(set) var at: String?
    private(set) var minorOpen = false
    private var now: Date { facts.now }
    private var me: String { AppName.shown }

    // The strip
    private let strip = Flat(), paper: ArtStrip, birds: ArtStrip?
    let string = BringString()
    private let words = Flat(), title = MWords("", font: DT.verdict()), line = MWords("", font: DT.font(.body), color: DT.onScene), who = Who()
    private let close = MSheet.closeButton()
    /// It was opened from inside another sheet, and the button that leads there stands above the words.
    var leadsBack = false { didSet { if leadsBack != oldValue { needsLayout = true } } }
    // Under it
    private let count = MWords("", font: DT.tabular(.footnote), color: DT.ink3)
    private lazy var all = MButton("Tick all", style: .ghost) { [weak self] in self?.tickAll() }
    private(set) lazy var list = BringList(self)
    let sessions = BringSessionsView()
    private let name = MWords("", font: DT.font(.body, .semibold)), path = MWords("", font: DT.font(.mono), color: DT.ink3), chosen = MWords("", font: DT.tabular(.footnote), color: DT.ink3)
    private let between = Hair(), over = Hair()
    private var lines: [Ghost] = []
    // The foot
    private let foot = MWords("", font: DT.font(.footnote), color: DT.ink3, line: 16)
    private(set) lazy var no = MButton("Not now", style: .ghost) { [weak self] in self?.leave() }
    private(set) lazy var yes = MButton("", style: .primary, shortcut: "↩") { [weak self] in self?.bring() }
    /// macOS's question is up.
    private(set) var isAsking = false

    /// Done: what was taken, and where its lanterns hang now (in the window). The host lets the sheet go.
    var onBring: ((_ taken: [BringProject], _ pick: BringPick, _ lamps: [BringFlight.Lamp]) -> Void)?
    var onNew: (() -> Void)?

    fileprivate class Flat: NSView { override var isFlipped: Bool { true }; override var clipsToBounds: Bool { get { false } set {} } }
    private final class Hair: NSView {
        override func draw(_ dirtyRect: NSRect) { DT.rule.setFill(); bounds.fill() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
    /// Where a row will be.
    private final class Ghost: NSView {
        override func draw(_ dirtyRect: NSRect) { MDraw.shape(bounds, radius: DT.Radius.pill(bounds.height), fill: DT.press) }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }

    init(_ f: BringFacts, isLive: Bool = false, at: String? = nil) {
        facts = f; self.isLive = isLive
        kind = f.reading ? .reading : f.projects.count > 1 ? .many : f.projects.count == 1 ? .one : f.here.isEmpty ? .nothing : .here
        pick = BringPick(f.projects, decided: f.decided, kept: f.kept, now: f.now)
        paper = ArtStrip("bring-paper", paper: kind == .nothing ? "sessions" : "meadow")
        birds = kind == .nothing ? ArtStrip("popover") : nil
        super.init(frame: NSRect(x: 0, y: 0, width: kind.width, height: 600))
        wantsLayer = true
        strip.clipsToBounds = true
        addSubview(strip)
        strip.addSubview(paper)
        if let birds { birds.quiet = true; strip.addSubview(birds) } else { strip.addSubview(string) }
        for v in [title, line, who] as [NSView] { words.addSubview(v) }
        strip.addSubview(words)
        title.setAccessibilityRole(.staticText)
        close.onArt = true
        addSubview(close)
        yes.plainKeys = true
        path.overflow = .dots
        string.onPress = { [weak self] id in self?.press(id) }
        string.isStill = kind == .here
        sessions.now = now
        sessions.isOn = { [weak self] s in self.map { me in me.at.map { id in me.pick.has(id, s) } ?? false } ?? false }
        sessions.onFlip = { [weak self] s in if let self, let id = self.at { self.pick.flip(id, session: s); self.paint() } }
        sessions.onGo = { [weak self] s in BringIn.goTo(s, in: self?.window) }
        sessions.onNote = { [weak self] in self?.clearTheWay() }
        sessions.onLeave = { [weak self] in self?.backToList() }
        sessions.onKey = { [weak self] e in self?.key(e) ?? false }
        build(at)
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Bring in your sessions")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    // MARK: What it says

    private func build(_ want: String?) {
        let many = BringWords.accounts(kind == .here ? [] : pick.all).count > 1 || !facts.unreadable.isEmpty
        sessions.crest = { [facts] a in many ? facts.faces[a]?.crest : nil }
        say()
        for v in [count, all, list, sessions, name, path, chosen, between, over, foot, no, yes] as [NSView] { v.removeFromSuperview() }
        lines.forEach { $0.removeFromSuperview() }; lines = []
        switch kind {
        case .many: for v in [count, all, list, between, sessions, name, path] as [NSView] { addSubview(v) }
        case .one: for v in [sessions, path, chosen] as [NSView] { addSubview(v) }
        case .reading: addSubview(between); lines = (0..<16).map { _ in Ghost() }; lines.forEach(addSubview)
        default: break
        }
        if kind.isList { addSubview(over) }
        for v in [foot, no, yes] as [NSView] { addSubview(v) }
        no.title = kind == .nothing || kind == .here ? "Look in another folder…" : "Not now"
        no.onClick = { [weak self] in if let self { self.kind == .nothing || self.kind == .here ? self.another() : self.leave() } }
        yes.isHidden = kind == .reading
        yes.shortcut = kind.isList ? "↩" : nil
        switch kind {
        case .nothing: yes.title = "New session"; yes.onClick = { [weak self] in self?.leave(); self?.onNew?() }
        case .here: yes.title = "Done"; yes.onClick = { [weak self] in self?.leave() }
        default: yes.onClick = { [weak self] in self?.bring() }
        }
        if kind == .many || kind == .one {
            let first = want.flatMap { w in pick.all.contains { $0.id == w } ? w : nil } ?? (pick.main.first ?? pick.minor.first)?.id
            if let first, let p = pick.project(first), BringPick.isMinor(p), kind == .many { minorOpen = true }
            list.show(pick, now, open: minorOpen)
            at = nil
            if let first { look(first) }
        }
        paint()
        needsLayout = true
    }

    private func say() {
        let ps = pick.all
        more = ""
        who.show([], [])
        switch kind {
        case .many:
            if let n = facts.news, !n.projects.isEmpty {
                title.text = "\(BringWords.many(BringWords.sum(n.projects), "new session")) in \(BringWords.many(n.projects.count, "project"))"
                line.text = "\(BringWords.sources(n.projects)), since \(BringWords.day(n.since, now))." + (n.projects.count < ps.count ? " Below \(n.projects.count == 1 ? "it" : "them"), what you left out before." : "")
            } else {
                title.text = "\(BringWords.many(pick.total, "session")) in \(ps.count) projects"
                line.text = "\(BringWords.sources(ps)), since \(BringWords.since(ps, now))."
                if facts.hasSome { more = " Not in your sidebar yet." }
            }
            legend(ps)
        case .one:
            title.text = "\(BringWords.many(ps[0].sessions.count, "session")) in \(ps[0].name)"
            line.text = "\(BringWords.sources(ps)), since \(BringWords.since(ps, now))."
            legend(ps)
        case .reading: title.text = "Reading your sessions"; line.text = "Only their names and dates."
        case .nothing:
            title.text = "No sessions here yet"
            line.text = facts.unreadable.isEmpty ? "Claude Code hasn’t kept any on this Mac. What you start in \(me) hangs in the sidebar, and what you start in the terminal will be found here."
                : "\(closed()) can’t be read. macOS or the folder’s own settings keep \(me) out."
        case .here:
            title.text = "Everything is here"
            line.text = "All \(BringWords.sum(facts.here)) sessions stand with their projects, under Earlier. New ones from the terminal join them by themselves."
            legend([])
        }
        title.maxLines = 2
        first = line.text
    }
    /// The line's first sentences, and one more where there are two lines for it.
    private var first = "", more = ""
    private func closed() -> String { BringWords.list(facts.unreadable.map { facts.faces[$0]?.name ?? ($0 as NSString).lastPathComponent }) }
    /// Whose they are, when there is more than one account; one whose folder can't be read is named all the same.
    private func legend(_ ps: [BringProject]) {
        let l = BringWords.accounts(ps), shut = facts.unreadable.map { facts.faces[$0] ?? (($0 as NSString).lastPathComponent, "whirl") }
        guard l.count > 1 || !shut.isEmpty else { return }
        who.show(l.map { (facts.faces[$0.id]?.name ?? "Another account", facts.faces[$0.id]?.crest ?? "whirl", $0.n) }, shut.map { ($0.0, $0.1) })
    }

    // MARK: Showing

    /// A tick changes where it is; nothing is drawn anew under the pointer.
    private func paint() {
        list.paint(pick, now)
        sessions.paint()
        head()
        let n = pick.chosen.count
        if kind == .many || kind == .one {
            yes.isEnabled = n > 0 && !isAsking
            yes.disabledReason = isAsking ? "Answer the question first" : n > 0 ? nil : kind == .one ? "Tick a session first" : "Tick a project first"
            yes.title = n == 0 ? "Nothing chosen" : kind == .one ? "Bring in \(LauncherFormat.clip(pick.all[0].name, 28))" : "Bring in \(BringWords.many(n, "project"))"
            yes.shortcut = n == 0 ? nil : "↩"
            count.text = n == 0 ? "Nothing chosen" : "\(pick.count) of \(BringWords.many(pick.total, "session")) chosen"
            all.title = pick.isAll ? "Untick all" : "Tick all"
        }
        string.show(kind == .here ? facts.here : kind == .reading ? [] : pick.shown, kind == .here ? BringPick(facts.here.map { var p = $0; p.mine = true; p.refused = false; return p }, now: now) : pick)
        needsLayout = true
    }
    private func head() {
        guard let p = at.flatMap(pick.project) else { return }
        if kind == .many { name.text = p.name }
        path.text = BringWords.place(p)
        path.toolTip = ([p.found ?? p.path] + p.more).map(Fmt.shortPath).joined(separator: "\n")
        chosen.text = switch pick.tick(p.id) { case .off: "Nothing chosen"; case .on: "All chosen"; case .some: "\(pick.count(p.id)) of \(p.sessions.count) chosen" }
    }
    func look(_ id: String, focus: Bool = false) {
        guard let p = pick.project(id) else { return }
        let new = at != id
        at = id
        list.select(id)
        if new { sessions.show(BringSessionsView.items(p, now, me: me), keeps: false); head(); needsLayout = true }
        if focus { window?.makeFirstResponder(list) }
    }
    private func press(_ id: String) { look(id); flip(id) }
    func flip(_ id: String) { pick.flip(id); paint(); speak(id) }
    func tickAll() { pick.all(!pick.isAll); paint() }
    func toggleMinor() {
        minorOpen.toggle()
        list.show(pick, now, open: minorOpen)
        list.select(at)
        if minorOpen { list.revealMinor() }
    }
    private func speak(_ id: String) {
        guard let p = pick.project(id), KeyboardNav.active, let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: BringLine.spoken(p, pick, now), .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    func backToList() { if kind == .many { window?.makeFirstResponder(list) } }
    func intoSessions() { if sessions.acceptsFirstResponder { window?.makeFirstResponder(sessions) } }

    // MARK: Something in the way

    private func clearTheWay() {
        guard let id = at, let p = pick.project(id) else { return }
        if p.isMissing {
            BringIn.locate(p.name, p.path, from: window) { [weak self] new in
                guard let self, let new else { return }
                self.located(id, new)
            }
        } else if p.isBarred { BringIn.openFolderSettings() }
    }
    func located(_ id: String, _ new: String) {
        pick.change(id) { $0.found = new; $0.guarded = nil }
        pick.set(id, true)
        renewed(id)
    }
    private func renewed(_ id: String) {
        if let p = pick.project(id), at == id { sessions.show(BringSessionsView.items(p, now, me: me), keeps: true) }
        paint()
    }
    /// What macOS said about a whole place.
    func answered(_ place: String, _ ok: Bool) {
        for p in pick.all where p.guarded == place { pick.change(p.id) { $0.allowed = ok; $0.refused = !ok } }
        if let at { renewed(at) } else { paint() }
    }

    // MARK: Doing it

    /// macOS asks first, once for each guarded place among the chosen.
    func bring() {
        guard kind == .many || kind == .one, !isAsking, !pick.chosen.isEmpty else { return }
        if let p = pick.asking, let place = p.guarded {
            isAsking = true
            paint()
            BringIn.ask(about: p) { [weak self] ok in
                guard let self else { return }
                self.isAsking = false
                self.answered(place, ok)
                guard ok else { self.look(p.id); self.layoutSubtreeIfNeeded(); if let b = self.sessions.noteButton { self.window?.makeFirstResponder(b) }; return }
                self.bring()
            }
            return
        }
        let taken = pick.taken, at = string.places()
        onBring?(taken, pick, taken.compactMap { p in at[p.id].map { .init(id: p.found ?? p.path, drawing: p.drawing, state: BringString.state(p, pick), from: $0) } })
    }
    func leave() { if let s = MFocus.overlayHost(of: self) as? MSheet { s.dismiss() } }
    private func another() {
        BringIn.another(from: window) { [weak self] found in if found { self?.renew(.live()) } }
    }

    // MARK: Following

    private var observers: [NSObjectProtocol] = [], pending = false
    func setVisible(_ on: Bool) {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard on else { if isLive, kind.isList, kind != .reading { BringIn.seen(pick) }; return }
        DispatchQueue.main.async { [weak self] in self?.focusFirst() }
        guard isLive else { return }
        let nc = NotificationCenter.default
        for n in [EarlierIndex.didChange, DataSpine.didChange, SidebarNames.didChange] {
            observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.soon() } })
        }
        // Back from System Settings, perhaps: look again
        observers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.cameBack() } })
        BringIn.look { [weak self] in self?.soon() }
    }
    private func soon() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + (kind == .reading ? 0.05 : 0.3)) { [weak self] in MainActor.assumeIsolated {
            guard let self else { return }
            self.pending = false
            if !self.observers.isEmpty { self.renew(.live()) }
        } }
    }
    private func cameBack() {
        guard let p = pick.all.first(where: \.isBarred), let place = p.guarded else { return }
        BringIn.ask(about: p) { [weak self] ok in if ok { self?.answered(place, true) } }
    }
    /// More was read, one was closed elsewhere: what is on the sheet stays where it is.
    func renew(_ f: BringFacts) {
        guard !isAsking, !(f.reading && kind != .reading) else { return }
        let was = kind
        if was == .reading || was == .nothing || was == .here || f.projects.isEmpty != facts.projects.isEmpty {
            guard was != .reading || !f.reading else { return }
            let next: Kind = f.reading ? .reading : f.projects.count > 1 ? .many : f.projects.count == 1 ? .one : f.here.isEmpty ? .nothing : .here
            guard next != was || f.projects != facts.projects else { return }
            facts = f; kind = next
            pick = BringPick(f.projects, decided: f.decided, kept: f.kept, now: f.now)
            paper.paper = next == .nothing ? "sessions" : "meadow"
            birds?.isHidden = next != .nothing
            if string.superview == nil { strip.addSubview(string, positioned: .above, relativeTo: paper) }
            string.isStill = next == .here
            build(at)
            MSheet.current?.resize(width: next.width)
            focusFirst()
            return
        }
        guard f.projects != facts.projects || f.unreadable != facts.unreadable else { return }
        let news = facts.news, old = facts.now
        facts = f; facts.news = news; facts.now = old
        pick.renew(f.projects)
        // it opened with one project and there are more now, or the other way round
        let next: Kind = pick.all.count > 1 ? .many : .one
        if next != kind { kind = next; build(at); MSheet.current?.resize(width: next.width); return }
        say()
        list.show(pick, now, open: minorOpen)
        if at.flatMap(pick.project) == nil { at = nil; if let p = pick.main.first ?? pick.minor.first { look(p.id) } } else { list.select(at) }
        if let p = at.flatMap(pick.project) { sessions.show(BringSessionsView.items(p, now, me: me), keeps: true) }
        paint()
    }

    // MARK: The keyboard

    func focusFirst() {
        guard let window, MFocus.overlayHost(of: self) != nil || !isLive else { return }
        window.makeFirstResponder(kind == .many ? list : kind == .one && sessions.acceptsFirstResponder ? sessions : yes.isHidden ? no : yes)
    }
    /// Return brings in from anywhere but another button; ⌘A ticks all or none.
    func key(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 36, 76: guard !e.isARepeat, yes.isEnabled, !yes.isHidden else { return true }; yes.perform(); return true
        default: return false
        }
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if kind == .many || kind == .one, e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, e.charactersIgnoringModifiers == "a", window?.attachedSheet == nil {
            if kind == .many { tickAll() } else if let id = pick.all.first?.id { pick.set(id, pick.tick(id) != .on); paint() }
            return true
        }
        return super.performKeyEquivalent(with: e)
    }
    override func keyDown(with e: NSEvent) { if !key(e) { super.keyDown(with: e) } }
    /// Escape: out of the sessions first, then the sheet.
    func escape() -> Bool {
        guard kind == .many, window?.firstResponder === sessions else { return false }
        backToList()
        return true
    }

    // MARK: Layout

    /// The strip gives way in a low window: the list is what somebody came for.
    static func strip(_ most: CGFloat, _ kind: Kind) -> CGFloat {
        guard kind.isList else { return most < 300 ? 140 : 172 }
        return most < 540 ? 120 : most + 32 < 760 ? 140 : 172
    }
    /// 16 above and below the button, as beside it.
    static let footHeight: CGFloat = 60
    private var most: CGFloat = 800
    func height(_ most: CGFloat) -> CGFloat {
        self.most = most
        let s = Self.strip(most, kind)
        return kind.isList ? min(most, kind == .one ? 600 : 664) : min(most, s + Self.footHeight)
    }

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        let W = bounds.width, H = bounds.height, g8 = DT.Space.s8, g16 = DT.Space.s16
        guard W > 100, H > 100 else { return }
        let top = min(Self.strip(most, kind), H - Self.footHeight), low = top < 172, narrow = W < 860 && kind != .one && kind != .nothing
        strip.frame = NSRect(x: 0, y: 0, width: W, height: top)
        paper.frame = strip.bounds
        birds?.frame = strip.bounds
        string.frame = strip.bounds
        // the words: as wide as they are written, never under a lantern
        let left = kind == .one || kind == .nothing ? DT.Space.s32 : DT.Space.s24, room = kind == .nothing ? min(380, W - 260) : kind == .one ? min(368, W - 220) : narrow ? 300 : 356
        let big = narrow || low && title.text.count > 26 ? DT.serif(24, .semibold) : DT.verdict()   // design-lint:allow a verdict where the strip is low or narrow: 28 would touch the lanterns
        if title.font != big { title.font = big }
        title.line = big.pointSize > 25 ? 34 : 29
        // a hair wider than the line under it: the design sets this size a little closer than the font does
        let whole = first + more
        line.text = MWords.wrap(whole, line.font, room).count <= 2 || !low ? whole : first
        // and a little wider still, when all of it then stands on one line: the lanterns begin after it
        let across = ceil(MType.line(title.text, title.font).width) + 1, air: CGFloat = kind == .nothing || kind == .one ? 4 : DT.Space.s16
        let tw = kind.isList && across <= room + DT.Space.s48 ? max(room + air, across) : room + air, th = title.size(within: tw).height, tt = min(tw, MWords.wrap(title.text, title.font, tw).map { ceil(MType.line($0, title.font).width) }.max() ?? tw), lh = line.size(within: room).height, gap: CGFloat = low ? 3 : 6, wh: CGFloat = who.isEmpty ? 0 : 20 + gap + (low ? 1 : 4)
        // what doesn't fit under each other gives way from its end
        let fits = th + gap + lh + wh <= top - g8 - (leadsBack ? DT.Space.s32 : 0)
        who.isHidden = who.isEmpty || !fits
        let h = th + gap + lh + (fits ? wh : 0), shift: CGFloat = kind.isList ? (low ? 4 : 8) : 4
        // (under the button that leads back)
        let least = leadsBack ? DT.Space.s8 + DT.Size.control + DT.Space.s4 : DT.Space.s12
        words.frame = NSRect(x: left, y: max(least, ((top - h) / 2).rounded() + shift + (kind == .nothing ? DT.Space.s12 : 0)), width: room, height: h)
        title.frame = NSRect(x: 0, y: 0, width: tt + 1, height: th)
        line.frame = NSRect(x: 0, y: th + gap, width: room, height: lh)
        who.frame = NSRect(x: -2, y: h - 20, width: room + 8, height: 20)
        string.from = left + max(room, tt) + DT.Space.s24
        let c = close.intrinsicContentSize
        close.frame = NSRect(x: W - g8 - c.width, y: g8, width: c.width, height: c.height)

        // the foot
        let fy = H - Self.footHeight, y = yes.intrinsicContentSize, n = no.intrinsicContentSize
        yes.frame = NSRect(x: W - g16 - y.width, y: fy + ((Self.footHeight - y.height) / 2).rounded(), width: y.width, height: y.height)
        let nx = yes.isHidden ? W - g16 - n.width : yes.frame.minX - g8 - n.width
        no.frame = NSRect(x: nx, y: fy + ((Self.footHeight - n.height) / 2).rounded(), width: n.width, height: n.height)
        let fx = left   // the title, what is under it and the foot begin on one line
        footnote(NSRect(x: fx, y: fy, width: nx - fx - g16, height: Self.footHeight))
        over.frame = NSRect(x: 0, y: fy, width: W, height: 1)
        guard kind.isList else { return }

        let my = top + g8, mh = fy - my, headHigh: CGFloat = 36, split = kind == .one ? 0 : W >= 900 ? 432 : max(330, (W * 0.5).rounded())
        between.frame = NSRect(x: split, y: my, width: 1, height: mh)
        if kind == .reading {
            for (i, l) in lines.enumerated() {
                let r = i % 8, w = [92, 128, 74, 110, 84, 140, 66, 100][(r + (i / 8) * 3) % 8] as CGFloat, y = my + headHigh + CGFloat(r) * 36 + 15
                l.frame = NSRect(x: i < 8 ? DT.Space.s24 : split + g16, y: y, width: w, height: 6)
                l.isHidden = y + 20 > fy
            }
            return
        }
        if kind == .many {
            let a = all.intrinsicContentSize
            all.frame = NSRect(x: split - g8 - a.width, y: my + ((headHigh - a.height) / 2).rounded(), width: a.width, height: a.height)
            put(count, NSRect(x: DT.Space.s24, y: my, width: all.frame.minX - DT.Space.s24 - g8, height: headHigh))
            list.column = split < 420 ? BringEnds.column(pick.all.map { BringWords.tail($0, now).words }) : 92
            list.frame = NSRect(x: g16, y: my + headHigh, width: split - g16 - g8, height: fy - my - headHigh)
        }
        let sx = kind == .one ? DT.Space.s24 : split + g8, sw = W - sx - (kind == .one ? DT.Space.s24 : g16), nw = kind == .one ? 0 : min(name.intrinsicContentSize.width, sw * 0.6)
        put(name, NSRect(x: sx + g8, y: my, width: nw, height: headHigh))
        let cw = kind == .one ? chosen.intrinsicContentSize.width : 0
        put(chosen, NSRect(x: sx + sw - g8 - cw, y: my, width: cw, height: headHigh))
        let px = sx + g8 + (nw > 0 ? nw + g8 : 0)
        put(path, NSRect(x: px, y: my, width: max(0, (cw > 0 ? chosen.frame.minX - g16 : sx + sw - g8) - px), height: headHigh))
        sessions.frame = NSRect(x: sx, y: my + headHigh, width: sw, height: fy - my - headHigh)
    }
    /// One line in the middle of `r`.
    private func put(_ w: MWords, _ r: NSRect) { let h = w.intrinsicContentSize.height; w.frame = NSRect(x: r.minX, y: (r.midY - h / 2).rounded(), width: r.width, height: h) }
    /// Two lines at most, beside the buttons: the longest way of saying it that fits.
    private func footnote(_ r: NSRect) {
        guard kind.isList else { foot.isHidden = true; return }
        var ways = [BringWords.foot(pick, me)]
        if let p = pick.asking, let g = p.guarded { ways += ["macOS will ask about \(g), for \(p.name).\nNothing is copied, moved or changed.", "macOS will ask if \(me) may open \(g).", "macOS will ask about \(g)."] }
        else { ways += ["Nothing is copied, moved or changed.", "Nothing is copied."] }
        let fit = ways.first { s in s.components(separatedBy: "\n").reduce(0) { $0 + MWords.wrap($1, foot.font, r.width).count } <= 2 && s.components(separatedBy: " ").allSatisfy { MType.line($0, foot.font).width <= r.width } }
        foot.isHidden = fit == nil || r.width < 80
        guard let fit else { return }
        foot.text = fit
        let h = foot.size(within: r.width).height
        foot.frame = NSRect(x: r.minX, y: r.minY + ((r.height - h) / 2).rounded(), width: r.width, height: h)
    }

    #if DEBUG
    var saysWho: Bool { !who.isHidden && !who.isEmpty }
    #endif

    // MARK: Whose they are

    /// The accounts' crests with their counts; from five on three and "and 4 more". What doesn't fit isn't shown half.
    private final class Who: NSView {
        private var parts: [(name: String, crest: String?, n: Int?)] = [], more = 0
        var isEmpty: Bool { parts.isEmpty }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        func show(_ l: [(name: String, crest: String, n: Int)], _ shut: [(name: String, crest: String)]) {
            parts = l.map { ($0.name, $0.crest, $0.n) } + shut.map { ($0.name + " can’t be read", $0.crest, nil) }
            more = 0
            needsDisplay = true
            setAccessibilityElement(!parts.isEmpty); setAccessibilityRole(.staticText)
            setAccessibilityLabel(parts.map { "\($0.name)\($0.n.map { ", \($0) sessions" } ?? "")" }.joined(separator: ". "))
        }
        private func width(_ p: (name: String, crest: String?, n: Int?)) -> CGFloat { 24 + ceil(MType.line(p.name, DT.font(.footnote)).width) + (p.n.map { 4 + ceil(MType.line("\($0)", DT.tabular(.footnote)).width) } ?? 0) }
        override func draw(_ dirtyRect: NSRect) {
            guard let g = NSGraphicsContext.current?.cgContext else { return }
            // an account that can't be read is said first of all when there is no room for everybody
            let first = parts.filter { $0.n == nil } + parts.filter { $0.n != nil }
            var list = parts, show = list.count > 4 ? 3 : list.count
            func all(_ k: Int) -> CGFloat { list.prefix(k).reduce(0) { $0 + width($1) + 12 } + (k < list.count ? ceil(MType.line("and \(list.count - k) more", DT.font(.footnote)).width) : -12) }
            if parts.contains(where: { $0.n == nil }), show < list.count || all(show) > bounds.width { list = first }
            while show > 1, all(show) > bounds.width { show -= 1 }
            var x: CGFloat = 0
            let f = DT.font(.footnote), h = bounds.height
            for p in list.prefix(show) {
                if let c = p.crest { Crest.paint(c, in: CGRect(x: x, y: (h - 18) / 2, width: 18, height: 18), tint: DT.ink.usingColorSpace(.sRGB)?.cgColor ?? .black, printed: false, g) }
                x += 24
                let w = min(ceil(MType.line(p.name, f).width), bounds.width - x)
                MDraw.words(p.name, in: NSRect(x: x, y: 0, width: w + 1, height: h), font: f, color: DT.onScene)
                x += w
                if let n = p.n { let s = "\(n)", tf = DT.tabular(.footnote), w = ceil(MType.line(s, tf).width); x += 4; MDraw.words(s, in: NSRect(x: x, y: 0, width: w + 1, height: h), font: tf, color: DT.onScene); x += w }
                x += 12
            }
            if show < list.count { let s = "and \(list.count - show) more"; MDraw.words(s, in: NSRect(x: x, y: 0, width: bounds.width - x, height: h), font: f, color: DT.onScene) }
        }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    }
}

// MARK: - The projects

/// The list owns the keyboard: ↑ ↓ walk and show, Space ticks, → goes into the sessions, a letter jumps.
@MainActor final class BringList: NSView {
    private weak var page: BringInView?
    private let scroll = NSScrollView(), sheet = Sheet()
    private let up = PaletteFade(down: false), down = PaletteFade(down: true)
    private var rows: [String: BringProjectRow] = [:], order: [String] = [], few: [String] = []
    private var minor: BringMinorRow?, say: MWords?
    private var open = false
    private(set) var cursor: String?
    private static let quiet = "\u{0}more"
    var column: CGFloat = 92 { didSet { if column != oldValue { rows.values.forEach { $0.column = column } } } }

    private final class Sheet: NSView { override var isFlipped: Bool { true } }

    init(_ page: BringInView) {
        self.page = page
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = sheet
        MScroll.install(scroll, endInset: DT.Space.s4, reserve: false)
        for v in [scroll, up, down] as [NSView] { addSubview(v) }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(edges), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        setAccessibilityElement(true); setAccessibilityRole(.list); setAccessibilityLabel("Projects")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ pick: BringPick, _ now: Date, open o: Bool) {
        let main = pick.main, small = pick.minor, ids = Set((main + (o ? small : [])).map(\.id))
        for (id, r) in rows where !ids.contains(id) { r.removeFromSuperview(); rows[id] = nil }
        for p in main + (o ? small : []) where rows[p.id] == nil {
            let r = BringProjectRow(p)
            r.column = column
            r.onClick = { [weak self] in self?.cursor = p.id; self?.page?.look(p.id, focus: true) }
            r.onTick = { [weak self] in guard let self, let page = self.page else { return }; self.cursor = p.id; page.look(p.id, focus: true); page.flip(p.id) }
            rows[p.id] = r
            sheet.addSubview(r)
            if o, !open, small.contains(where: { $0.id == p.id }) { MMotion.appear(r, duration: DT.Motion.slide) }
        }
        order = main.map(\.id); few = o ? small.map(\.id) : []
        if small.isEmpty { minor?.removeFromSuperview(); minor = nil } else if let minor { minor.set(open: o); if minor.title != pick.minorWords { minor.title = pick.minorWords } } else {
            let m = BringMinorRow(pick.minorWords, open: o) { [weak self] in self?.cursor = Self.quiet; self?.page?.toggleMinor(); if let self { self.window?.makeFirstResponder(self) } }
            minor = m
            sheet.addSubview(m)
        }
        let n = page?.facts.empties ?? 0
        if o, n > 0, page?.facts.news == nil {
            let w = say ?? MWords("", font: DT.font(.footnote), color: DT.ink3, line: 16)
            w.text = n == 1 ? "One more was opened and closed without a word. It stays out." : "\(n) more were opened and closed without a word. They stay out."
            if say == nil { say = w; sheet.addSubview(w) }
        } else { say?.removeFromSuperview(); say = nil }
        open = o
        paint(pick, now)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }
    func paint(_ pick: BringPick, _ now: Date) { for p in pick.all { rows[p.id]?.show(p, pick, now) } }
    func select(_ id: String?) {
        for (k, r) in rows { r.isSelected = k == id }
        if let id { cursor = id }
        ring()
        reveal(cursor)
    }
    private func ring() {
        let on = window?.firstResponder === self
        for (k, r) in rows { r.keyboardFocusRing = on && k == cursor }
        minor?.keyboardFocusRing = on && cursor == Self.quiet
    }

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        if scroll.frame != bounds { scroll.frame = bounds }
        let w = bounds.width, h = DT.Size.rowTall
        var y: CGFloat = 0
        for id in order { rows[id]?.frame = NSRect(x: 0, y: y, width: w, height: h); y += h }
        if let minor { y += DT.Space.s4; minor.frame = NSRect(x: 0, y: y, width: w, height: h); y += h }
        for id in few { rows[id]?.frame = NSRect(x: 0, y: y, width: w, height: h); y += h }
        if let say { let t = say.size(within: w - 32 - DT.Space.s8).height; say.frame = NSRect(x: 32, y: y + DT.Space.s4, width: w - 32 - DT.Space.s8, height: t); y += t + DT.Space.s8 }
        let z = NSSize(width: w, height: max(bounds.height, y + DT.Space.s8))
        if sheet.frame.size != z { sheet.setFrameSize(z) }
        // the first time there was no room yet to show it in
        if !placed, bounds.height > 60 { placed = true; reveal(cursor) }
        edges()
    }
    private var placed = false
    private var top: CGFloat {
        get { scroll.contentView.bounds.minY }
        set { scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: max(0, min(newValue, sheet.frame.height - bounds.height)))); scroll.reflectScrolledClipView(scroll.contentView) }
    }
    @objc private func edges() {
        let v = scroll.contentView.bounds, more = max(0, sheet.frame.height - v.maxY - DT.Space.s8)
        up.frame = NSRect(x: 0, y: 0, width: bounds.width, height: min(DT.Space.s16, max(0, v.minY)))
        down.frame = NSRect(x: 0, y: bounds.height - min(28, more), width: bounds.width, height: min(28, more))
        up.isHidden = up.frame.height < 1; down.isHidden = down.frame.height < 1
    }
    private func reveal(_ id: String?) {
        guard let id, bounds.height > 0, let r = id == Self.quiet ? minor as NSView? : rows[id] else { return }
        if r.frame.minY - 32 < top { top = r.frame.minY - 32 } else if r.frame.maxY + 32 > top + bounds.height { top = r.frame.maxY + 32 - bounds.height }
    }
    func revealMinor() { layoutSubtreeIfNeeded(); if let m = minor { top = m.frame.minY - DT.Space.s4 } }

    // MARK: Keys

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { DispatchQueue.main.async { [weak self] in self?.ring() }; return true }
    override func resignFirstResponder() -> Bool { DispatchQueue.main.async { [weak self] in self?.ring() }; return true }
    override func keyDown(with e: NSEvent) {
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty, let page else { super.keyDown(with: e); return }
        let stops = order + (minor == nil ? [] : [Self.quiet]) + few, i = cursor.flatMap(stops.firstIndex) ?? -1
        func go(_ to: Int) {
            guard !stops.isEmpty else { return }
            KeyboardNav.begin()
            let id = stops[max(0, min(stops.count - 1, to))]
            cursor = id
            if id == Self.quiet { ring(); reveal(id) } else { page.look(id) }
        }
        switch e.keyCode {
        case 125: go(i + 1)
        case 126: go(max(0, i - 1))
        case 115: go(0)
        case 119: go(stops.count - 1)
        case 49: if cursor == Self.quiet { page.toggleMinor() } else if let cursor { page.flip(cursor) }
        case 124: if cursor == Self.quiet { if !open { page.toggleMinor() } } else { KeyboardNav.begin(); page.intoSessions() }
        case 123: if cursor == Self.quiet, open { page.toggleMinor() }
        case 36, 76: if cursor == Self.quiet { page.toggleMinor() } else if !page.key(e) { super.keyDown(with: e) }
        default:
            guard let c = e.charactersIgnoringModifiers?.lowercased().first, c.isLetter || c.isNumber else { super.keyDown(with: e); return }
            let names = stops.map { id in id == Self.quiet ? "" : (page.pick.project(id)?.name.lowercased() ?? "") }
            if let hit = names.indices.first(where: { $0 > i && names[$0].hasPrefix(String(c)) }) ?? names.firstIndex(where: { $0.hasPrefix(String(c)) }) { go(hit) } else { NSSound.beep() }
        }
    }
    #if DEBUG
    var rowsForChecks: [BringProjectRow] { (order + few).compactMap { rows[$0] } }
    #endif
}
