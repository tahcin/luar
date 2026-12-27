import AppKit

// A project's own page (package 8; app.js `paintPage`, `page`, `standing`; app.css `.mw-page`): how is this going, and
// where do I pick it up? The project's lantern hangs from the top edge on its cord: orange when something here wants you,
// solid ink while a session works, paper otherwise. Under it the name, one sentence, the prompt box, one list of what is
// alive, the sessions from before, and one closing line whose words open what they say.
//
// Spare height is shared out: two parts of cord above the lantern, three of paper below the list, so that the closing
// line stands at the foot. The lantern's size follows the sheet's height only, never how busy the project is.

@MainActor final class ProjectPage: StagePage {
    private let world: PageWorld
    private(set) var path: String
    private let root = Root()
    var view: NSView { root }
    var place: StagePlace { .project(path) }
    var title: String { facts.name }

    let column = PageColumn(fades: true)
    private let lamp: ProjectLantern, hook = Hook()
    private let name = MWords("", font: DT.display(), color: DT.ink, align: .center, line: 40, balanced: true)
    /// It is being written, where it stands.
    private var writes: MWritingView?
    private let stand = PageSentence(font: DT.lead(), align: .center, line: 22)
    let box: StartBox
    /// Pinned to the top of the sidebar or not, beside the name.
    let pin = MIconButton("pin", label: "Pin to the top")
    private let shell = MIconButton("terminal", label: "New shell here (⌘T)"), more = MIconButton("more", label: "More")
    private(set) var facts = ProjectFacts()

    /// The rows by what they are of. A row stays the same view for as long as it is about the same thing.
    private var kept: [String: (says: String, view: NSView)] = [:]
    private var alive: [NSView] = [], early: [NSView] = [], rest: [NSView] = [], ideas: [NSView] = []
    let past = EarlierSection()
    private let beyond = MWords("", font: DT.font(.body), color: DT.ink2)
    private let day = PageSentence(font: DT.font(.footnote), align: .center, line: 16), loose = PageSentence(font: DT.font(.footnote), align: .center, line: 16)
    private let running = MSectionHeader("Still running"), before = MSectionHeader("Earlier today")

    /// What was opened by hand, until another project's page is shown.
    private var showsAll = false, allRan = false, manyRan = 40
    private enum Shelf { case ran, changes }
    private var shelf: Shelf?
    private var open = Set<String>()
    private var tails: [String: OutputTail] = [:]
    /// Restarting or stopping now.
    private var busy: [String: String] = [:]

    static let few = 2, most = 6
    private final class Weak { weak var view: NSView? }

    private final class Root: NSView, MGrounded, GlidesOnSheet {
        var ground: Ground? { .paper }
        override var isFlipped: Bool { true }
        var column: PageColumn? { didSet { column?.wantsLayer = true; column.map(addSubview) } }
        /// What stands at the sheet's right edge and goes with that instead of with the middle.
        var atRight: [NSView] = []
        func glide(from old: NSRect, to new: NSRect, over time: TimeInterval, key: String) {
            let mid = old.midX - new.midX
            if let l = column?.layer { MMotion.shift(l, "position.x", by: mid, over: time, key: key) }
            for v in atRight { if let l = v.layer { MMotion.shift(l, "position.x", by: old.maxX - new.maxX - mid, over: time, key: key) } }
        }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); column?.frame = bounds }
    }
    /// The lantern is a drawing; this is what is clicked. (Not the ring's own shape: it swings.)
    private final class Hook: MInteractiveView {
        var menuAsked: (() -> [MMenu.Item])?
        override func rightMouseDown(with event: NSEvent) { if let items = menuAsked?(), !items.isEmpty { MMenu(items).present(from: self) } }
        override var focusRadius: CGFloat? { DT.Radius.sheet }
        override func stateWash() -> DT.Wash? { nil }
        override func draw(_ dirtyRect: NSRect) { if showsFocus { MDraw.focusRing(bounds.insetBy(dx: 2, dy: 2), radius: DT.Radius.sheet) } }
    }

    init(_ place: StagePlace, world: PageWorld) {
        self.world = world
        if case .project(let p) = place { path = p } else { path = "" }
        let me = world.project(path)
        lamp = ProjectLantern(me.drawing, name: me.name, size: 196)
        lamp.onPage = true
        lamp.setAccessibilityElement(false)
        box = StartBox(world: world, choosesProject: false)
        root.column = column
        root.atRight = [shell, more]
        let s = column.sheet
        name.maxLines = 2
        pin.iconSize = 18   // as high as the small letters beside it
        pin.livesIn = ["pin", "pin-filled"]
        for v in [lamp, hook, name, pin, stand, box, shell, more] as [NSView] { s.addSubview(v) }
        for h in [running, before] { h.tone = DT.ink2 }
        root.setAccessibilityElement(true); root.setAccessibilityRole(.group)
        column.place = { [weak self] z in self?.lay(z) ?? 0 }
        column.onKey = { [weak self] e in self?.key(e) ?? false }
        hook.onClick = { [weak self] in
            guard let self else { return }
            if let a = self.facts.asking { self.world.open(a.id) } else if let b = self.facts.broken { self.unfold("r:" + b.id) } else { self.answer() }
        }
        hook.menuAsked = { [weak self] in self.map { [$0.drawingItem($0.hook)] } ?? [] }
        pin.onClick = { [weak self] in
            guard let self else { return }
            self.world.pin(project: self.path, !self.facts.pinned)
            self.refresh()
        }
        shell.onClick = { [weak self] in self.map { $0.world.shell(in: $0.path) } }
        more.onClick = { [weak self] in self?.openMenu() }
        stand.onLink = { [weak self] id, _ in
            guard let self else { return }
            if id == "locate" { self.world.locate(self.path) } else if let a = self.facts.asking { self.world.open(a.id) }
        }
        day.onLink = { [weak self] id, _ in self?.toggle(id == "ran" ? .ran : .changes) }
        loose.onLink = { [weak self] id, from in self?.tidy(id, from) }
        past.onHeight = { [weak self] glides, change in
            guard let self else { return }
            if glides { self.column.glide(change) } else { change(); self.column.again() }
        }
        past.onShow = { [weak self] in self?.showEarlier() }
        past.onFold = { [weak self] in self?.column.scroll(to: 0) }
        past.onLeave = { [weak self] in _ = self?.focusFirst() }
        past.onOpen = { [weak self] p, from in self?.world.resume(p, from: from) }
        past.onQuiet = { [weak self] id in self?.world.open(id) }
        past.quietMenu = { id, from in Commands.items(Commands.forSession(id, from: from), from: from) }
        past.onRename = { [weak self] p, name in self?.world.rename(p, name); self?.refresh() }
        past.onPin = { [weak self] p in guard let self else { return }; self.world.pin(p, in: self.path); self.refresh() }
        past.onHide = { [weak self] p in
            guard let self else { return }
            self.world.hide(p, true); self.refresh()
            Toasts.undo("Hidden from Earlier", p.title ?? "", lead: .icon("close"), key: "earlier.hide." + p.sessionId, in: self.root.window) { [weak self] in self?.world.hide(p, false); self?.refresh() }
        }
        past.onBack = { [weak self] p in self?.world.hide(p, false); self?.refresh() }
        box.onHeight = { [weak self] in self?.column.again() }
        arrive()
    }

    // MARK: StagePage

    private(set) var isVisible = false
    func setVisible(_ on: Bool) {
        guard on != isVisible else { return }
        if !on { endRename(keep: true) }
        isVisible = on
        world.onChange = on ? { [weak self] in self?.refresh() } : nil
        if !on { world.left(path) }
        world.watch(on ? path : nil)
        if on { refresh(); tails.values.forEach { $0.start() } } else { tails.values.forEach { $0.stop() } }
    }
    func show(_ place: StagePlace) {
        guard case .project(let p) = place else { return }
        guard p != path else { refresh(); return }
        endRename(keep: true)
        // from one project to the next in place: never an empty page between them
        if isVisible { MMotion.crossfade(column, duration: DT.Motion.quick) }
        if isVisible { world.left(path) }
        path = p
        (showsAll, allRan, shelf, busy) = (false, false, nil, [:])
        manyRan = 40
        open = []
        past.reset()
        tails.values.forEach { $0.stop() }
        tails = [:]
        kept.values.forEach { $0.view.removeFromSuperview() }
        kept = [:]
        if isVisible { world.watch(path) }
        arrive()
        column.toTop()
    }
    func focusFirst() -> Bool { box.focus() }
    func answer() { if column.scroll.documentVisibleRect.minY > box.frame.minY { column.reveal(box) }; box.answer() }
    /// Its two buttons stand at the right; the lantern in the middle.
    func cornerTaken(_ taken: Bool) {}

    private func arrive() {
        let me = world.project(path)
        lamp.icon = me.drawing
        lamp.name = me.name
        box.show(path)
        facts = ProjectFacts()
        refresh(first: true)
    }

    // MARK: Saying it again

    private var waits = false
    private var isPointedAt: Bool { kept.values.contains { ($0.view as? PageRow ?? ($0.view as? PageFold)?.row).map { $0.isPointedAt || $0.holdsHover } == true } }

    private func refresh(first: Bool = false) {
        var f = world.facts(of: path)
        // About to click one: it doesn't go somewhere else. What is new comes after the others until the pointer has left.
        waits = false
        if !first, isPointedAt {
            let order = facts.sessions.map(\.id), by = Dictionary(f.sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let held = order.compactMap { by[$0] } + f.sessions.filter { !order.contains($0.id) }
            waits = held.map(\.id) != f.sessions.map(\.id)
            f.sessions = held
        }
        box.refresh()
        guard first || f != facts else { fill(); column.again(); return }
        let moved = !first && f.sessions.map(\.id) != facts.sessions.map(\.id) || f.servers.map(\.id) != facts.servers.map(\.id)
        facts = f
        root.setAccessibilityLabel("\(f.name), project")
        if writes == nil { name.text = f.name }
        lamp.icon = f.drawing
        lamp.name = f.name
        if first { settle { lamp.set(f.lamp); sayPin() } } else { lamp.set(f.lamp); sayPin() }
        hook.accessibilityText = "\(f.name), \(f.lamp.words)"
        hook.toolTip = f.asking.map { "\($0.title). \($0.line)" } ?? f.broken.map { "\($0.name) stopped" }
        if f.past == nil { waiting.begins(path) } else { waiting.ends() }
        sayStanding()
        box.missing = f.missing
        busy = busy.filter { id, _ in f.servers.contains { $0.id == id } || f.strays.contains { $0.id == id } }
        shell.isEnabled = !f.missing
        shell.disabledReason = f.missing ? "The folder is not where it was" : nil
        if moved, isVisible { column.glide { fill() } } else { fill(); column.again() }
    }
    /// A page that is shown for the first time has its lantern and its pin as they are; nothing lights up in front of you.
    private func settle(_ body: () -> Void) {
        let moves = MMotion.enabled
        MMotion.enabled = false
        body()
        MMotion.enabled = moves
    }
    /// What it is, by its drawing; what a click does, by its words: the command's own.
    private func sayPin() {
        pin.symbol = facts.pinned ? "pin-filled" : "pin"
        pin.toolTip = facts.pinned ? "Unpin" : "Pin to the top"
        pin.accessibilityText = pin.toolTip
    }

    /// One sentence on how things stand: what wants you first, then what is moving. What is simply up has its own row.
    /// Its sessions from before are looked up when the page opens: a line that stays empty for longer says so.
    private lazy var waiting = Waiting { [weak self] in self?.sayStanding() }
    private func sayStanding() { stand.pieces = Self.standing(facts, world.now, waits: waiting.stage != .moment) }

    static func standing(_ f: ProjectFacts, _ now: Date, waits: Bool = false) -> [PageSentence.Piece] {
        let n = f.sessions.filter(\.wantsYou).count, w = f.sessions.filter(\.working).count
        var parts: [PageSentence.Piece] = []
        if let b = f.broken { parts.append(.text("\(b.name) stopped")) }
        if n > 0 { parts.append(.link("\(parts.isEmpty ? Say.number(n) : Say.lower(n)) session\(n == 1 ? " needs" : "s need") you", "waiting")) }
        if w > 0 { parts.append(.text((parts.isEmpty ? "\(Say.number(w)) session\(Say.plural(w)) " : Say.lower(w) + " ") + (w == 1 ? "is" : "are") + " working")) }
        if !parts.isEmpty {
            var out: [PageSentence.Piece] = []
            for (i, p) in parts.enumerated() {
                if i > 0 { out.append(.text(i == parts.count - 1 ? ", and " : ", ")) }
                out.append(p)
            }
            return out + [.text(".")]
        }
        if f.missing { return [.text("Its folder isn’t where it was. "), .link("Locate…", "locate")] }
        if !f.sessions.isEmpty { return [.text("Nothing needs you here.")] }
        guard let past = f.past else { return [.text(waits ? "Looking up its sessions." : " ")] }
        if let last = past.map(\.modified).max() ?? nil { return [.text(Say.quiet(last, now))] }
        return [.text(f.quiet.isEmpty && f.ran.isEmpty && f.hidden.isEmpty ? "Nothing has happened here yet." : "Nothing is running here.")]
    }

    // MARK: The rows

    /// The view for `key`, made anew only when what it says has changed.
    private func row(_ key: String, _ says: String, _ make: () -> NSView) -> NSView {
        if let k = kept[key], k.says == says { return k.view }
        let v = make()
        (v as? PageRow ?? (v as? PageFold)?.row)?.onLeft = { [weak self] in if let self, self.waits, !self.isPointedAt { self.refresh() } }
        if let old = kept[key]?.view { old.removeFromSuperview() }
        kept[key] = (says, v)
        return v
    }

    /// The servers that have a row of their own at the top of the page.
    private var above = Set<String>()

    private func fill() {
        let f = facts
        // What is alive
        var all: [NSView] = f.sessions.map(session)
        let served = f.servers.map(server)
        all += served
        all += f.outside.map(outside)
        all += f.shells.map { s in
            row("sh:\(s.id)", s.title + s.line) { [world] in PageRow(s.title, lead: ArtIcon("terminal", size: 16, tint: DT.ink2), end: .words(s.line)) { world.open(s.id) } }
        }
        if all.count > Self.most, !showsAll {
            let n = all.count - Self.most + 1
            all = Array(all.prefix(Self.most - 1)) + [link("more", "\(n) more") { [weak self] in self?.showsAll = true }]
        }
        alive = all
        above = Set(zip(f.servers, served).filter { s in all.contains { $0 === s.1 } }.map(\.0.id))

        // What came before
        let before = EarlierFacts(quiet: f.quiet, past: f.past ?? [], pinned: f.pinnedPast, hidden: f.hidden, fresh: f.fresh, since: f.since, crests: f.crests)
        past.show(before, now: world.now)
        early = before.isEmpty ? [] : [past]

        // Nothing at all yet: something to begin with
        let isNew = alive.isEmpty && early.isEmpty && f.past != nil && !f.missing
        ideas = !isNew ? [] : world.ideas(for: path).map { i in row("i:" + i.text, "") { HomePage.idea(i) { [weak self] t in self?.box.add(t) } } }

        fillRest()
        let now = Set((alive + early + ideas + rest).map(ObjectIdentifier.init))
        let s = column.sheet
        for v in alive + early + ideas + rest where v.superview !== s { s.addSubview(v) }
        let fixed: [NSView] = [lamp, hook, name, pin, stand, box, shell, more] + (writes.map { [$0] } ?? [])
        for v in s.subviews where !now.contains(ObjectIdentifier(v)) && !fixed.contains(where: { $0 === v }) { v.removeFromSuperview() }
        kept = kept.filter { now.contains(ObjectIdentifier($0.value.view)) }
    }

    private func link(_ key: String, _ title: String, _ act: @escaping () -> Void) -> NSView {
        row("m:" + key, title) { [weak self] in
            let r = PageRow(title, lead: ArtIcon("more", size: 16, tint: DT.ink2)) { self?.column.glide { act(); self?.fill() } }
            r.isQuiet = true
            return r
        }
    }
    /// The heading of Earlier goes to the top of the page.
    private func showEarlier() {
        column.layoutSubtreeIfNeeded()
        column.scroll(to: past.headTop)
    }

    private func session(_ s: PageSession) -> NSView {
        let v = row("s:\(s.id)", "") { [world] in
            let r = PageRow(s.title, lead: LanternView(s.state, size: DT.Size.lantern)) { world.open(s.id) }
            r.menuAsked = { [weak r] in r.map { Commands.items(Commands.forSession(s.id, from: $0), from: $0) } ?? [] }
            return r
        } as! PageRow
        HomePage.fill(v, s, end: facts.quiet.contains(s) ? "Still running, quiet for \(s.age)" : s.line)
        return v
    }

    /// A session of this project in another terminal or editor. We bring that to the front, and nothing more, until it is
    /// closed there; then it goes on here. Never both at once.
    private func outside(_ o: OutsideSession) -> NSView {
        let app = o.app ?? "another app", place = o.isBackground ? "In the background" : o.ended ? "Closed in \(app)" : "In \(app)", can = o.ended || ProjectHomePage.canOpen(o)
        return row("o:\(o.id)", "\(o.name)\(o.status)\(place)") { [world] in
            let state = o.lantern
            var act: (() -> Void)?
            let line = Weak()
            if can { act = { if o.ended { world.resume(PastSession(sessionId: o.sessionId, account: o.account, path: o.transcriptPath ?? "", cwd: o.cwd, modified: o.statusChangedAt ?? o.startedAt, sizeBytes: 0, title: o.name), from: line.view) } else { world.open(o) } } }
            var after: [NSView] = []
            if let act {
                let b = MButton(o.ended ? "Continue here" : o.isBackground ? "Open here" : "Go to it", style: o.ended ? .secondary : .ghost, action: act)
                b.inRow = true
                after = [b]
            }
            let r = PageRow(o.name.isEmpty ? "A session" : o.name, lead: LanternView(state, size: DT.Size.lantern), end: .words(place), after: after, action: act)
            line.view = r
            r.toolTip = o.ended || o.isBackground || !can ? nil : "Close it in \(app), and you can go on with it here"
            r.menuAsked = { [.row(MMenuRow("Copy the command for the terminal", symbol: nil) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(BringIn.command(o.cwd, o.account, o.sessionId), forType: .string)
                Toasts.show(Toast("Command copied", o.name, lead: .icon("copy")))
            })] }
            return r
        }
    }

    // MARK: Servers and commands

    private func server(_ s: Served) -> NSView {
        let key = "r:" + s.id, up = s.isUp, act = busy[s.id]
        var end = PageRow.End.none
        if let act { end = .words(act) } else if case .stopped(let at, _) = s.state { end = .words("Stopped by itself at \(Say.clock(at))") }
        else if let a = s.address, let u = s.url { end = .link(a) { SafeOpen.web(u) } } else { end = .words("Up " + Say.short(s.startedAt, world.now).replacingOccurrences(of: "now", with: "a moment")) }
        var says = "\(s.name)|\(s.state)|\(s.address ?? "")|\(act ?? "")|\(s.canRestart)"
        // "Up 4m" goes on in the row that is there
        let ages = act == nil && up && s.address == nil
        if case .words(let w) = end { if !ages { says += w } else if let k = kept[key], k.says == says { (k.view as? PageFold)?.row.ends(with: w) } }
        let was = kept[key]?.view as? PageFold
        return row(key, says) { [weak self] in
            var deeds: [NSView] = [], after: [NSView] = []
            if act == nil {
                if up {
                    if s.canRestart { deeds.append(MIconButton("restart", label: "Restart", size: .row) { self?.serve(s, "Restarting") { $0.restart(s, done: $1) } }) }
                    deeds.append(MIconButton("stop", label: "Stop", size: .row) { self?.serve(s, "Stopping") { $0.stop(s, done: $1) } })
                } else {
                    deeds.append(MIconButton("close", label: "Leave it stopped", size: .row) { self?.world.dismiss(s) })
                    if s.canRestart {
                        let b = MButton("Start again", style: .primary) { self?.serve(s, "Starting") { $0.restart(s, done: $1) } }
                        b.inRow = true
                        after = [b]
                    }
                }
            }
            let lead: NSView = up ? ArtIcon(s.kind == .server ? "globe" : "terminal", size: 16, tint: DT.ink2) : MSign(.bad)
            let r = PageRow(s.name, lead: lead, end: end, deeds: deeds, after: after)
            r.toolTip = s.command
            var mine: OutputTail?
            let fold = PageFold(r) {
                let v = self?.output(of: s) ?? PageOutput(["This page is gone."])
                mine = self?.tails[s.id]
                return v
            }
            fold.onToggle = { on in
                if on { self?.open.insert(key) } else { self?.open.remove(key) }
                self?.column.glide {}
            }
            fold.onShut = {   // only its own: the row that takes its place may follow the same file already
                guard let t = mine else { return }
                mine = nil
                t.stop()
                if self?.tails[s.id] === t { self?.tails[s.id] = nil }
            }
            if was?.isOpen == true || self?.open.contains(key) == true { fold.set(true) }
            r.menuAsked = {
                [.row(MMenuRow("Copy the command", symbol: nil) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s.command, forType: .string) }),
                        .row(MMenuRow(s.starter == .shell ? "Go to its shell" : "Go to “\(LauncherFormat.clip(s.sessionName, 28))”", symbol: nil) { self?.world.open(s.tab) })]
            }
            return fold
        }
    }
    private func unfold(_ key: String) {
        guard let v = kept[key]?.view as? PageFold else { return }
        if !v.isOpen { v.row.perform() }
        column.reveal(v)
    }
    private func serve(_ s: Served, _ word: String, _ act: (PageWorld, @escaping (String?) -> Void) -> Void) {
        busy[s.id] = word
        fill(); column.again()
        act(world) { [weak self] why in
            guard let self else { return }
            // Stopping takes until the process is gone: the row leaves by itself then. A failure is said at once.
            if let why { self.busy[s.id] = nil; Toasts.failed("\(s.name): \(word.lowercased()) didn’t work", why, in: self.root.window) }
            self.fill(); self.column.again()
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard let self, self.busy[s.id] == word else { return }
                self.busy[s.id] = nil
                self.fill(); self.column.again()
            }
        }
    }

    private func output(of s: Served) -> PageOutput {
        let v = PageOutput()
        v.onGrow = { [weak self] in self?.column.again() }
        if let file = s.output {
            let t = OutputTail(path: file)
            func say() { let l = t.text.components(separatedBy: "\n"); v.lines = t.lineCount == 0 ? [t.removed ? "Its output is gone." : "It hasn’t printed anything yet."] : l }
            t.onChange = { [weak v] in if v != nil { say() } }
            if isVisible { t.start() }
            say()
            tails[s.id]?.stop()
            tails[s.id] = t
        } else { v.lines = ["$ " + s.command] + (world.output(of: s) ?? []) }
        return v
    }

    // MARK: The closing line

    private func toggle(_ s: Shelf) {
        column.glide { shelf = shelf == s ? nil : s; fill() }
        if shelf != nil { column.reveal(rest.count > 3 ? rest[min(rest.count - 1, 6)] : day) }
    }

    private func fillRest() {
        // What stands above with its address and its Stop isn't listed a second and a third time down here.
        let f = facts, up = Set(f.servers.filter(\.isUp).map(\.command)), today = f.ran.filter { !($0.result == .running && up.contains($0.command)) }
        let ran = today.filter(\.isNotable), where1 = Fmt.shortPath(f.path)
        var words: [PageSentence.Piece] = []
        if !ran.isEmpty { words.append(.link("\(Say.lower(ran.count)) thing\(Say.plural(ran.count)) ran today", "ran")) }
        if !f.changes.isEmpty {
            if !words.isEmpty { words.append(.text(" and ")) }
            words.append(.link("\(Say.lower(f.changes.count)) file\(Say.plural(f.changes.count)) \(f.changes.count == 1 ? "is" : "are") not committed", "changes"))
        }
        // something runs here though nothing has ended today: the list of processes is still a click away
        let procs = f.servers.filter { $0.isUp && !above.contains($0.id) } + f.strays
        if ran.isEmpty, !procs.isEmpty { words = [.link("\(Say.lower(procs.count)) thing\(Say.plural(procs.count)) \(procs.count == 1 ? "is" : "are") running", "ran")] + (words.isEmpty ? [] : [.text(" and ")] + words) }
        day.pieces = f.missing ? [.text("Was in "), .whole(where1), .text(".")] : words.isEmpty ? [.text("Lives in "), .whole(where1), .text(".")] : [.text("In "), .whole(where1), .text(", ")] + words + [.text(".")]
        rest = [day]

        // one more quiet line, only while it is true
        // once on a page: in the sentence under the name when nothing else is to be said there
        if f.missing { if !stand.pieces.contains(.link("Locate…", "locate")) { loose.pieces = [.text("The folder is not where it was. "), .link("Locate…", "locate")]; rest.append(loose) } }
        else if let w = f.gitWaits { loose.pieces = [.text(w.text + " "), .link(GitTrust.Wait.button, "git")]; rest.append(loose) }
        else if let m = f.merged.first {
            loose.pieces = f.merged.count == 1 ? [.text("The worktree "), .whole(m.branch), .text(" is merged. "), .link("Remove it…", "tidy")]
                : [.text("\(Say.number(f.merged.count)) worktrees are merged. "), .link("Remove them…", "tidy")]
            rest.append(loose)
        }
        // Tried and never merged, with nobody in it: it would lie on the disk unseen.
        else if let m = f.leftOver.first {
            loose.pieces = f.leftOver.count == 1 ? [.text("The worktree "), .whole(m.branch), .text(" is still here, not merged. "), .link("Remove it…", "leave")]
                : [.text("\(Say.number(f.leftOver.count)) worktrees are still here, not merged. "), .link("Remove one…", "leave")]
            rest.append(loose)
        }

        switch shelf {
        case .ran:
            if !procs.isEmpty {
                rest.append(running)
                rest += procs.map(process)
                if !today.isEmpty { rest.append(before) }
            }
            let list = allRan ? today : ran
            rest += list.prefix(manyRan).map(ranRow)
            if list.count > manyRan { rest.append(link("ran", "\(list.count - manyRan) more") { [weak self] in self?.manyRan += 100 }) }
            else if !allRan, today.count > ran.count {
                let n = today.count - ran.count
                rest.append(link("small", "\(n) small one\(Say.plural(n)): searches, looks at files") { [weak self] in self?.allRan = true })
            }
        case .changes:
            rest += f.changes.prefix(200).map(changed)
            if f.changes.count > 200 { beyond.text = "And \(f.changes.count - 200) more."; rest.append(beyond) }
        case nil: break
        }
    }

    private func process(_ s: Served) -> NSView {
        let cost = [s.port.map { "port \($0)" }, s.memory > 0 ? Say.bytes(s.memory) : nil].compactMap { $0 }.joined(separator: ", "), act = busy[s.id]
        return row("p:" + s.id, "\(s.name)|\(cost)|\(act ?? "")") { [weak self] in
            let b = MButton("Stop", style: .ghost) { self?.serve(s, "Stopping") { $0.stop(s, done: $1) } }
            b.inRow = true
            let r = PageRow(s.name, note: s.command, lead: MSign(.up), end: .words(act ?? cost), deeds: act == nil ? [b] : [], small: true)
            r.toolTip = s.command
            return r
        }
    }

    private func ranRow(_ r: Ran) -> NSView {
        let key = "n:" + r.id
        let state: SignState, say: String
        switch r.result {
        case .running: (state, say) = (.working, "Running")
        case .passed: (state, say) = (.done, "")
        case .failed: (state, say) = (.failed, "Failed")
        case .stopped: (state, say) = (.idle, "Stopped")
        }
        let end = [say, Say.clock(r.at)].filter { !$0.isEmpty }.joined(separator: ", ")
        return row(key, "\(r.what)|\(end)|\(r.tookText ?? "")") { [weak self, world] in
            let line = PageRow(r.what, note: r.what == r.command ? nil : LauncherFormat.oneLine(r.command), lead: MSign(state), end: .words(end), small: true)
            line.toolTip = [LauncherFormat.clip(LauncherFormat.oneLine(r.command), 120), r.tookText.map { "Took \($0)" }].compactMap { $0 }.joined(separator: ". ")
            let fold = PageFold(line) {
                let v = PageOutput()
                v.onGrow = { self?.column.again() }
                v.lines = ["$ " + r.command]
                if case .shell(let tab) = r.source, case .terminal = r.output { v.lines = ["$ " + r.command] + (self?.shellOutput(r, tab) ?? []) } else {
                    Task { @MainActor [weak v] in
                        let out = await RunLog.output(of: r)
                        v?.lines = ["$ " + r.command] + (out ?? ["Its output isn’t kept any more."])
                    }
                }
                return v
            }
            fold.onToggle = { on in
                if on { self?.open.insert(key) } else { self?.open.remove(key) }
                self?.column.glide {}
            }
            if self?.open.contains(key) == true { fold.set(true) }
            line.menuAsked = {
                var out: [MMenu.Item] = [.row(MMenuRow("Copy the command") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(r.command, forType: .string) })]
                if case .shell(let tab) = r.source { out.append(.row(MMenuRow("Go to its shell") { world.open(tab) })) }
                return out
            }
            return fold
        }
    }
    private func shellOutput(_ r: Ran, _ tab: UUID) -> [String] {
        guard case .terminal(_, let block) = r.output, let core = MainWindowController.existing?.tabs.tab(tab)?.core, let b = core.commandBlocks.first(where: { $0.id == block }) else { return [] }
        return core.output(of: b).components(separatedBy: "\n").suffix(OutputTail.maxLines).map { $0 }
    }

    private func changed(_ c: PageChange) -> NSView {
        let key = "c:" + c.path
        return row(key, "\(c.added ?? -1)|\(c.removed ?? -1)") { [weak self, world, path] in
            let trimmed = c.path.hasSuffix("/") ? String(c.path.dropLast()) : c.path, dir = (trimmed as NSString).deletingLastPathComponent
            let after: [NSView] = c.added != nil || c.removed != nil ? [MChangeCount(added: c.added ?? 0, removed: c.removed ?? 0)] : [MWords("New", font: DT.tabular(.footnote), color: DT.ink2)]
            let line = PageRow((trimmed as NSString).lastPathComponent, lead: ArtIcon(c.path.hasSuffix("/") ? "folder" : "file", size: 16, tint: DT.ink2), after: after, small: true)
            line.prefix = dir.isEmpty ? nil : dir + "/"
            let fold = PageFold(line) {
                let v = PageOutput(["Reading it"])
                v.showsEnd = false
                v.onGrow = { self?.column.again() }
                world.difference(c, of: path) { [weak v] l in v?.kinds = l }
                return v
            }
            fold.onToggle = { [weak line, weak fold] on in
                // where a session works in this folder, its Changes page says more
                if on, let line, world.show(change: c, of: path, from: line) { fold?.set(false); return }
                if on { self?.open.insert(key) } else { self?.open.remove(key) }
                self?.column.glide {}
            }
            if self?.open.contains(key) == true { fold.set(true) }
            return fold
        }
    }

    private func tidy(_ id: String, _ from: NSView) {
        if id == "locate" { world.locate(path); return }
        if id == "git" { if let w = facts.gitWaits { let p = path; Git.background({ GitTrust.allow(p, w) }) {} }; return }
        if id == "leave" {
            let list = facts.leftOver
            if list.count == 1 { GitWorktree.offerRemoval(list[0], from: from); return }
            MMenu(list.map { m in .row(MMenuRow(m.branch, symbol: nil) { [weak from] in GitWorktree.offerRemoval(m, from: from) }) }).present(from: from)
            return
        }
        let list = facts.merged
        guard list.count > 1 else { if let m = list.first { GitWorktree.offerCleanup(m, from: from, session: nil) }; return }
        MMenu(list.map { m in .row(MMenuRow(m.branch, symbol: nil) { [weak from] in GitWorktree.offerCleanup(m, from: from, session: nil) }) }).present(from: from)
    }

    #if DEBUG
    var nameForFilm: NSView { name }
    var fieldForChecks: MWritingView? { writes }
    func openForPicture(_ what: String) {
        switch what {
        case "ran": toggle(.ran)
        case "changes": toggle(.changes)
        case "early": past.open()
        default: unfold("r:" + what)
        }
    }
    /// For the checks.
    var rowsForChecks: [NSView] { alive + early + rest + ideas }
    #endif

    // MARK: A name of your own

    /// The name turns into a field where it stands. Return or a click elsewhere keeps it, esc doesn't; empty, it is called
    /// what its folder is.
    func beginRename() {
        guard writes == nil, let window = root.window else { return }
        column.toTop()
        let f = MWritingView.make(font: DT.display(), line: 40)
        f.placeholder = ProjectNames.folder(path)
        f.setAccessibilityLabel("Project name")
        f.setAccessibilityPlaceholderValue(f.placeholder)
        f.words = facts.name
        f.onChange = { [weak self, weak f] s in
            guard let self, let f else { return }
            if s.contains(where: \.isNewline) { f.words = s.split(whereSeparator: \.isNewline).joined(separator: " ") }
            self.name.text = f.words
            self.column.again()
        }
        f.onReturn = { [weak self] in self?.endRename(keep: true); return true }
        f.onCancel = { [weak self] in self?.endRename(keep: false); return true }
        // not while the window is still handing the keyboard on
        f.onFocus = { [weak self, weak f] on in
            if !on { DispatchQueue.main.async { MainActor.assumeIsolated { if let self, let f, self.writes === f { self.endRename(keep: true) } } } }
        }
        writes = f
        name.isHidden = true
        pin.isHidden = true
        name.maxLines = 0   // while it is written all of it is to be seen
        column.sheet.addSubview(f)
        column.again()
        window.makeFirstResponder(f)
        f.selectAll(nil)
    }
    var isRenaming: Bool { writes != nil }
    private func endRename(keep: Bool) {
        guard let f = writes else { return }
        writes = nil
        let typed = f.words.trimmingCharacters(in: .whitespacesAndNewlines), had = root.window?.firstResponder === f
        f.removeFromSuperview()
        name.isHidden = false
        pin.isHidden = false
        name.maxLines = 2
        name.text = facts.name
        if keep, typed != facts.name { world.rename(project: path, typed) }
        refresh()
        if had { _ = focusFirst() }
    }
    /// Over the name, as high as that. Empty it is only as wide as the folder's name, so the caret stands before its first letter.
    private func layName(_ f: MWritingView) {
        let r = name.frame, empty = f.string.isEmpty, wide = min(r.width, ceil(MType.line(f.placeholder, DT.display()).width) + 2)
        f.alignment = empty ? .left : .center
        f.frame = empty ? NSRect(x: (r.midX - wide / 2).rounded(), y: r.minY, width: wide, height: 40) : r
        f.textContainer?.size = NSSize(width: f.frame.width, height: .greatestFiniteMagnitude)
        // A text view sets this type a little higher than words are drawn: its letters come to stand where the name's do.
        guard !empty, let l = f.layoutManager, let c = f.textContainer else { return }
        l.ensureLayout(for: c)
        let there = l.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY + l.location(forGlyphAt: 0).y
        let want = MType.baseline(MType.line("x", DT.display()), top: 0, height: 40)
        f.frame.origin.y = r.minY + (want - there).rounded()
    }

    // MARK: Menu and keys

    private func drawingItem(_ from: NSView) -> MMenu.Item {
        let m = MMenuRow("Change its drawing…") { [weak self, weak from] in
            guard let self, let from else { return }
            DrawingPicker.present(self.facts.drawing, from: from) { d in ProjectFaces.shared.choose(d, for: self.path) }
        }
        m.leading = .view(MMenuRow.picture("pencil"))
        return .row(m)
    }
    private func openMenu() {
        MMenu(Commands.items(Commands.forProject(path, onPage: true, from: more), from: more, alignTrailing: true) + [.separator, drawingItem(more)]).present(from: more, alignTrailing: true)
    }

    private func key(_ e: NSEvent) -> Bool {
        if e.modifierFlags.intersection([.command, .shift, .option, .control]) == [.command, .shift], e.charactersIgnoringModifiers?.lowercased() == "r" { return past.renameHere() }
        guard e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return false }
        switch e.charactersIgnoringModifiers {
        case "t": if !facts.missing { world.shell(in: path) }; return true
        case "l": if let p = facts.past?.first(where: { !$0.isLive }) { world.resume(p, from: nil) } else { NSSound.beep() }; return true
        case "b": box.setTree(!box.inWorktree); return true
        case "f" where !(facts.past ?? []).isEmpty: past.open(); return true
        default: return false
        }
    }

    // MARK: Layout

    private func lay(_ z: NSSize) -> CGFloat {
        let w = PageMeasure.width(z.width), x = ((z.width - w) / 2).rounded(), size = ProjectLantern.size(sheet: z.height), high = size * 0.925
        lamp.size = size
        // where the column is as wide as the page, the buttons in its corners keep their room above the heading
        past.clear = x < StageCorner.after || z.width - x - w < PaneMeasure.side + DT.Size.iconButton * 2 + DT.Space.s8 ? PaneMeasure.head - DT.Space.s8 : 0
        // measured from the lantern's top; the cord above it comes last
        // the name stands in the middle, and keeps room for the pin at its end (and as much before it)
        var b: [PageBlock] = [.init(view: name, gap: high + DT.Space.s12, inset: DT.Space.s6 + DT.Size.iconButton), .init(view: stand, gap: 2), .init(view: box, gap: DT.Space.s24)]
        func list(_ v: [NSView], _ gap: CGFloat) {
            for (i, r) in v.enumerated() {
                let after = i > 0 && v[i - 1] is MSectionHeader
                b.append(.init(view: r, gap: i == 0 ? gap : after ? DT.Space.s4 : 0, inset: PageMeasure.rows))
            }
        }
        list(ideas, DT.Space.s8)
        list(alive, DT.Space.s12)
        list(early, DT.Space.s24)
        var y = PageStack(b, x: x, width: w, from: 0)
        // the closing line and what it opens stand at the foot
        var c: [PageBlock] = []
        for (i, r) in rest.enumerated() {
            let line = r === day || r === loose
            c.append(.init(view: r, gap: r === day ? DT.Space.s24 : i > 0 && (rest[i - 1] === day || rest[i - 1] === loose) && !line ? DT.Space.s12 : r === before ? DT.Space.s12 : 0, inset: line || r === beyond ? PageMeasure.words : PageMeasure.rows))
        }
        let from = y
        y = PageStack(c, x: x, width: w, from: from)
        let spare = max(0, z.height - PageMeasure.foot - PageMeasure.foot - y), scale = root.window?.backingScaleFactor ?? 2
        let cord = PageMeasure.foot + (spare * 2 / 5 * scale).rounded() / scale, gap = spare - (cord - PageMeasure.foot)
        for i in b { i.view.setFrameOrigin(NSPoint(x: i.view.frame.minX, y: (i.view.frame.minY + cord).rounded())) }
        for i in c { i.view.setFrameOrigin(NSPoint(x: i.view.frame.minX, y: (i.view.frame.minY + cord + gap).rounded())) }
        let end = name.end, k = DT.Size.iconButton
        pin.frame = NSRect(x: (name.frame.midX + end.wide / 2 + DT.Space.s6).rounded(), y: (name.frame.minY + end.middle - k / 2).rounded(), width: k, height: k)
        writes.map(layName)
        // pulled down past its end, the page still hangs from above
        let over: CGFloat = 400
        lamp.frame = NSRect(x: x, y: -over, width: w, height: over + cord + high)
        hook.frame = NSRect(x: x + (w - size) / 2, y: cord, width: size, height: high).integral
        let s = DT.Size.iconButton, top = ((PaneMeasure.head - s) / 2).rounded()
        more.frame = NSRect(x: z.width - PaneMeasure.side - s, y: top, width: s, height: s)
        shell.frame = NSRect(x: more.frame.minX - 2 - s, y: top, width: s, height: s)
        return cord + gap + y + PageMeasure.foot
    }
}
