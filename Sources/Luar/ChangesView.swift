import AppKit

// The Changes page as it looks (docs/redesign/prototype/app.js `VIEW.changes`, `clash`). It is told a `ChangesScene` and
// draws it; what a click does is the page's (ChangesPage.swift). From 700 of panel the list stands beside the diff, below
// that above it.

struct ChangesScene {
    enum Which: Int { case turn, all, branch }
    struct Button { var word: String; var run: () -> Void; var isQuiet = false }
    struct Said { var text: String; var link: Button? = nil }
    enum Body {
        /// Nothing known yet: the page stays as it is, or empty.
        case waiting
        case empty(MEmptyArt, title: String, text: String, button: Button?)
        /// A sentence and its buttons, and perhaps files: all is committed, or the turn is undone.
        case said(title: String, text: String, buttons: [ActRow.Part], files: [ChangesFile])
        case files
        case conflicts(Conflicts)
        case undo(Undo)
    }
    struct Conflicts {
        var title: String, text: String
        var buttons: [ActRow.Part]
        var files: [(path: String, sign: SignState, end: String?)]
        var chosen: ConflictFile?
        var keep: ConflictParts.Keep?
        var mine: String, theirs: String
        var why: String?
    }
    struct Undo {
        var text: String
        var checks: [TurnChanges.Check]
        var root: String?
        var ticked: Set<String>
        var notes: [String]
    }
    var body = Body.waiting
    var which = Which.turn
    var switches: [(Which, String)] = []
    var files: [ChangesFile] = []
    var chosen: String?
    var read: Set<String> = []
    /// While committing: what goes into it. nil: no boxes.
    var ticked: Set<String>?
    var notes: [String] = []
    /// The message being written, and the line under it.
    var writing = false
    var message = "", placeholder = "What changed, and why"
    var canWrite = true
    var said: Said?
    var buttons: [ActRow.Part] = []
    var commits: [ChangesCommit] = []
    var diff: ChangesDiff?
    var canAct = false, why: String?
    /// What stands here is remembered from before, and the new look at it takes a while.
    var looking = false
}

@MainActor final class ChangesView: NSView {
    // What the page is told.
    var onWhich: ((ChangesScene.Which) -> Void)?
    var onChoose: ((String) -> Void)?
    var onRead: ((String) -> Void)?
    var onTick: ((String, Bool) -> Void)?
    var onMenu: ((String, NSView) -> Void)?
    var onOpen: ((String) -> Void)?
    var onMessage: ((String) -> Void)?
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onKeep: ((ConflictParts.Keep) -> Void)?
    var onUndoTicks: ((Set<String>) -> Void)?

    let column = PanelColumn()
    let diffView = ChangesDiffView()
    let list = ChangeList()
    let area = MWritingArea("What changed, and why")
    let acts = ActRow()
    private let left = GapStack()
    private let pair = ReviewPair()
    private let title = MWords("", font: DT.verdict(), maxWidth: 300, balanced: true)
    private let text = MWords("", font: DT.font(.body), color: DT.ink2, maxWidth: 300)
    private let counts = CountLine()
    private let commitList = ChangeList()
    private var rows: [String: ChangeRow] = [:]
    /// Headings and quiet lines between them: the same view for the same words, so a redraw moves nothing.
    private var lines: [String: NSView] = [:]
    private func line<V: NSView>(_ key: String, _ make: () -> V) -> V { let v = lines[key] as? V ?? make(); lines[key] = v; return v }
    private(set) var scene = ChangesScene()
    private var wide = false
    private var allFiles = false
    private static let most = 200

    // conflicts
    private let mineLabel = MSectionHeader(""), theirsLabel = MSectionHeader("")
    private let sides = SidePair()
    private let both = ActRow()

    init() {
        super.init(frame: .zero)
        title.setAccessibilityRole(.staticText)
        column.centres = false
        addSubview(column)
        area.maxHeight = 260
        area.text.onChange = { [weak self] t in guard let self else { return }; self.area.invalidateIntrinsicContentSize(); self.column.again(); self.onMessage?(t) }
        area.text.onCancel = { [weak self] in self?.onCancel?(); return true }
        area.text.onReturn = { [weak self] in
            guard NSApp.currentEvent?.modifierFlags.contains(.command) == true else { return false }
            self?.onSubmit?(); return true
        }
        diffView.code.onHeight = { [weak self] in self?.again() }
        counts.onWhich = { [weak self] w in self?.onWhich?(w) }
        list.onMove = { [weak self] d in self?.move(d) }
        list.onSpace = { [weak self] in self?.space() }
        list.onOpen = { [weak self] in if let s = self, let c = s.scene.chosen { s.onOpen?(c) } }
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        let w = s.width >= 700
        if w != wide {
            wide = w
            // Taken from one column and put into the other, the message being written would lose the keyboard.
            let had = (window?.firstResponder as? NSView).flatMap { $0.isDescendant(of: self) ? $0 : nil }
            arrange()
            if let had, window != nil, had.isDescendant(of: self), window?.firstResponder !== had { window?.makeFirstResponder(had) }
        }
        column.frame = bounds
    }
    override func layout() { super.layout(); column.frame = bounds }
    private func again() { left.needsLayout = true; pair.needsLayout = true; column.again() }

    /// ⌘↩ from anywhere on the page while the message is open.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if scene.writing, e.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, e.keyCode == 36 || e.keyCode == 76,
           let r = window?.firstResponder as? NSView, r.isDescendant(of: self) { onSubmit?(); return true }
        return super.performKeyEquivalent(with: e)
    }

    // MARK: Drawing a scene

    /// `way`: the content came from this side (−1, 1), 0 for the same page once more.
    func show(_ s: ChangesScene, way: CGFloat = 0) {
        if case .waiting = s.body {
            guard reading == nil else { return }   // it waits already, and perhaps says so
            scene = s; column.set([]); sayReading(); return
        }
        reading?.cancel(); reading = nil
        scene = s
        arrange()
        if way != 0, let v = column.empty ?? column.scroll.documentView?.subviews.first { MMotion.arriveFrom(v, dx: way * 6, duration: DT.Motion.tip); MMotion.appear(v, duration: DT.Motion.tip) }
    }

    /// An empty page for longer than a moment says why.
    private var reading: DispatchWorkItem?
    private func sayReading() {
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.reading != nil, case .waiting = self.scene.body else { return }
                self.showEmpty(.scene("waiting"), "Reading the changes", "What differs from the last commit.", nil)
                if let v = self.emptyView { MMotion.appear(v, duration: DT.Motion.tip) }
                let long = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.reading != nil, case .waiting = self.scene.body else { return }
                        self.showEmpty(.scene("waiting"), "This takes longer than usual", "The repository is large, or the Mac is busy. You can go on elsewhere meanwhile.", nil)
                    }
                }
                self.reading = long
                DispatchQueue.main.asyncAfter(deadline: .now() + Waiting.isLong - Waiting.says, execute: long)
            }
        }
        reading = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Waiting.says, execute: w)
    }

    private func arrange() {
        column.measure = nil
        switch scene.body {
        case .waiting: column.set([])
        case .empty(let art, let t, let words, let button): showEmpty(art, t, words, button)
        case .said(let t, let words, let buttons, let files):
            title.text = t; text.text = words
            var items: [GapStack.Item] = [.init(title), .init(text, gap: DT.Space.s4)]
            if scene.switches.count > 1 { counts.set(scene, read: nil); items.append(.init(counts, gap: DT.Space.s12)) }
            acts.set(buttons)
            if !acts.isEmpty { items.append(.init(acts, gap: DT.Space.s12)) }
            if let l = saidLine() { items.append(.init(l, gap: DT.Space.s8)) }
            if !files.isEmpty { fill(files, still: true); items.append(.init(list, gap: DT.Space.s12)) }
            put(items + committed())
        case .files: showFiles()
        case .conflicts(let c): showConflicts(c)
        case .undo(let u): showUndo(u)
        }
    }
    /// Words never run wider than 760, and stand at the left of a wide panel.
    private func put(_ items: [GapStack.Item]) {
        left.set(items)
        column.measure = SidePanel.measure
        column.set([.text(left)])
    }

    private var emptyKey = "", emptyView: MEmptyState?
    private func showEmpty(_ art: MEmptyArt, _ t: String, _ words: String, _ button: ChangesScene.Button?) {
        let key = "\(art)|" + t + words + (button?.word ?? "")
        if key != emptyKey || emptyView == nil {
            emptyKey = key
            let run = button?.run
            emptyView = MEmptyState(art: art, title: t, message: words, button: button.map { b in MButton(b.word) { run?() } })
        }
        let switches = scene.switches.count > 1
        if switches { counts.set(scene, read: nil) }
        left.set(switches ? [.init(counts)] : [])
        column.set(switches ? [.text(left)] : [], empty: emptyView, foot: saidLine())
    }

    private func showFiles() {
        title.text = GitWords.count(scene.files.count, "file") + " changed"
        let read = scene.files.filter { scene.read.contains($0.path) }.count
        counts.set(scene, read: scene.looking ? "Looking again" : read > 0 ? "\(read) of \(scene.files.count) read" : nil)
        fill(scene.files, still: false)
        var items: [GapStack.Item] = [.init(title), .init(counts, gap: DT.Space.s12), .init(list, gap: DT.Space.s12)]
        if scene.writing {
            if area.text.words != scene.message { area.text.words = scene.message; area.invalidateIntrinsicContentSize() }
            area.text.placeholder = scene.placeholder
            area.isEnabled = scene.canWrite
            items.append(.init(area, gap: DT.Space.s12))
        }
        if let l = saidLine() { items.append(.init(l, gap: DT.Space.s8)) }
        acts.set(scene.buttons)
        if !acts.isEmpty { items.append(.init(acts, gap: DT.Space.s12)) }
        items += committed()
        left.set(items)
        if let d = scene.diff { diffView.show(d, canAct: scene.canAct, why: scene.why) }
        diffView.isHidden = scene.diff == nil
        column.keepsPlace = scene.diff == nil     // the next one comes in a moment: the list stays where it is
        if wide {
            diffView.pad = DT.Space.s12
            // The column first: it lets go of the list, which then moves over.
            column.set([.edge(pair)])
            pair.set(left, diffView)
            column.again()
        } else {
            diffView.pad = DT.Space.s24
            column.set([.text(left), .edge(diffView, gap: DT.Space.s16)])
        }
    }

    private func saidLine() -> SmallLine? {
        guard let s = scene.said else { return nil }
        // Its link does what the page says now, not what it said when the line was made.
        let l = line("said " + s.text + (s.link?.word ?? "")) { SmallLine(s.text, link: s.link.map { b in .init(word: b.word, run: { [weak self] in self?.scene.said?.link?.run() }) }) }
        lines = lines.filter { !$0.key.hasPrefix("said ") || $0.value === l }
        return l
    }

    private func committed() -> [GapStack.Item] {
        guard !scene.commits.isEmpty else { return [] }
        commitList.set(scene.commits.map { c in
            let r = rows["commit " + c.sha] ?? ChangeRow()
            rows["commit " + c.sha] = r
            r.path = c.subject.replacingOccurrences(of: "/", with: "\u{2215}")     // a subject is no path
            r.lead = .icon("commit"); r.added = c.added; r.removed = c.removed
            r.toolTip = c.sha; r.onClick = nil
            r.accessibilityText = "Commit \(c.sha): \(c.subject)"
            return r
        })
        return [.init(line("committed") { MSectionHeader("Committed") }, gap: DT.Space.s24, out: DT.Space.s8), .init(commitList, gap: DT.Space.s4)]
    }

    /// The files' rows; a row stays the same view for as long as its file is there.
    private func fill(_ files: [ChangesFile], still: Bool) {
        var next: [NSView] = [], keep: [String: ChangeRow] = [:]
        let shown = allFiles ? files : Array(files.prefix(Self.most))
        var also = false
        for f in shown {
            if f.group == .also, !also, !still {
                also = true
                next.append(line("also") { MSectionHeader("Also changed during this turn") })
            }
            let boxed = scene.ticked != nil && !still, key = (boxed ? "box " : "") + f.path
            let r = rows[key] ?? ChangeRow(box: boxed ? MCheckbox(label: "Include \(f.name)") : nil)
            keep[key] = r
            r.path = f.path
            r.added = f.added; r.removed = f.removed
            r.end = f.lost != nil ? "changed" : f.binary ? "not text" : nil
            r.kind = switch f.kind { case .added, .untracked: "new"; case .deleted: "deleted"; case .renamed: "renamed"; default: nil }
            r.lead = still ? .file : scene.read.contains(f.path) ? .read : .file
            r.isSelected = !still && f.path == scene.chosen
            r.toolTip = [f.origPath.map { "Was \($0)" }, f.lost ?? f.note].compactMap { $0 }.joined(separator: "\n").nonEmpty
            r.say()
            if still { r.onClick = nil; r.onLead = nil; r.onMenu = nil } else {
                r.onClick = { [weak self] in self?.onChoose?(f.path) }
                r.onLead = { [weak self] in self?.onRead?(f.path) }
                r.onMenu = { [weak self] v in self?.onMenu?(f.path, v) }
                r.box?.isChecked = scene.ticked?.contains(f.path) ?? false
                r.box?.isEnabled = scene.canWrite
                r.box?.disabledReason = scene.canWrite ? nil : "Wait until Git has finished"
                r.box?.toolTip = "Include in the commit"
                r.box?.onChange = { [weak self] on in self?.onTick?(f.path, on) }
            }
            next.append(r)
        }
        if shown.count < files.count {
            let m = line("more") { MRow("") }
            m.title = "Show \((files.count - shown.count).formatted()) more"
            m.onClick = { [weak self] in self?.allFiles = true; self?.arrange() }
            m.isQuiet = true; m.hasSlot = true
            next.append(m)
        }
        for n in scene.notes where !still { next.append(line("note " + n) { SmallLine(n, above: DT.Space.s4) }) }
        for (k, r) in rows where k.hasPrefix("commit ") { keep[k] = r }
        rows = keep
        list.set(next)
        if window?.firstResponder === list { list.ring(true) }
        list.setAccessibilityLabel(still ? "Files" : "Changed files")
    }

    private func move(_ d: Int) {
        let paths: [String]
        if case .conflicts(let c) = scene.body { paths = c.files.map(\.path) } else { paths = scene.files.map(\.path) }
        guard let now = scene.chosen.flatMap({ paths.firstIndex(of: $0) }), paths.indices.contains(now + d) else { return }
        onChoose?(paths[now + d])
        if let r = list.files.first(where: { $0.isSelected }) { r.scrollToVisible(r.bounds.insetBy(dx: 0, dy: -DT.Size.row)); list.ring(true) }
    }
    private func space() {
        guard let c = scene.chosen else { return }
        if let t = scene.ticked { onTick?(c, !t.contains(c)) } else { onRead?(c) }
    }

    // MARK: Conflicts

    private func showConflicts(_ c: ChangesScene.Conflicts) {
        title.text = c.title; text.text = c.text
        acts.set(c.buttons)
        var keep: [String: ChangeRow] = [:]
        list.set(c.files.map { f in
            let r = rows["clash " + f.path] ?? ChangeRow()
            keep["clash " + f.path] = r
            r.path = f.path; r.lead = .sign(f.sign); r.end = f.end; r.isSelected = f.path == c.chosen?.path
            r.say()
            r.onClick = { [weak self] in self?.onChoose?(f.path) }
            r.onMenu = { [weak self] v in self?.onMenu?(f.path, v) }
            return r
        })
        rows = keep
        list.setAccessibilityLabel("Files that disagree")
        var items: [GapStack.Item] = [.init(title), .init(text, gap: DT.Space.s4), .init(acts, gap: DT.Space.s12)]
        if let l = saidLine() { items.append(.init(l, gap: DT.Space.s8)) }
        items.append(.init(list, gap: DT.Space.s12))
        if let f = c.chosen {
            let code = InkCode.paints(f.path), many: (Int) -> String = { $0 > 1 ? ", \($0) places" : "" }
            func lines(_ p: [ConflictParts.Part], _ k: KeyPath<ConflictParts.Part, [String]>) -> [String] { Array(p.map { $0[keyPath: k] }.joined(separator: ["…"])) }
            var a: [String] = [], b: [String] = [], more = "", can = true, whole = false
            switch f.state {
            case .parts(let p): a = lines(p, \.mine); b = lines(p, \.theirs); more = many(p.count)
            case .whole(let m, let t): a = [m]; b = [t]; whole = true
            case .settled: can = false
            case .unreadable(let why): can = false; items.append(.init(SmallLine(why, ink: DT.ink2), gap: DT.Space.s16))
            }
            if can {
                func button(_ k: ConflictParts.Keep) -> ActRow.Part { .button(c.keep == k ? "Kept" : "Keep this", .secondary, why: c.why, small: true) { [weak self] _ in self?.onKeep?(k) } }
                sides.set(mine: ("Yours, on \(c.mine)\(more)", a, code && !whole, button(.mine)), theirs: ("From \(c.theirs)\(more)", b, code && !whole, button(.theirs)), keep: c.keep)
                items.append(.init(sides, gap: DT.Space.s12))
                if !whole {
                    both.set([.button(c.keep == .both ? "Both are kept, yours first" : "Keep both, yours first", .ghost, why: c.why, small: true) { [weak self] _ in self?.onKeep?(.both) }])
                    items.append(.init(both, gap: DT.Space.s12, out: DT.Space.s8))
                }
            }
        }
        left.set(items)
        // both versions side by side have the width they need, and a file's name keeps its word in sight
        column.measure = 1200
        column.set([.text(left)])
    }

    // MARK: Undo turn

    private func showUndo(_ u: ChangesScene.Undo) {
        title.text = "Undo this turn?"; text.text = u.text
        var keep: [String: ChangeRow] = [:], next: [NSView] = []
        let mine = u.checks.filter { $0.state.entry.group == .claude }, also = u.checks.filter { $0.state.entry.group == .also }
        func add(_ c: TurnChanges.Check) {
            let e = c.state.entry, shown = TurnChanges.display(e.path, root: u.root), key = "undo " + e.path
            let r = rows[key] ?? ChangeRow(box: c.restorable ? MCheckbox(label: "Undo \((shown as NSString).lastPathComponent)") : nil)
            keep[key] = r
            r.path = shown
            r.isOff = !c.restorable
            r.lead = .icon("warning")
            let does = !c.restorable ? "Can’t be restored" : e.created ? (c.state.exists ? "To the Trash" : "Already gone") : c.state.exists ? "As before" : "Comes back"
            r.end = does
            let why = !c.restorable ? (e.lost ?? "Claude Code no longer has its earlier copy") : c.caution ?? e.note
            r.second = why.map { $0.prefix(1).uppercased() + $0.dropFirst() }
            r.toolTip = e.path
            r.box?.isChecked = u.ticked.contains(e.path)
            r.say()
            let flip: () -> Void = { [weak self] in
                guard let self, case .undo(let now) = self.scene.body else { return }
                self.onUndoTicks?(now.ticked.symmetricDifference([e.path]))
            }
            r.box?.onChange = { _ in flip() }
            r.onClick = c.restorable ? flip : nil
            next.append(r)
        }
        mine.forEach(add)
        if !also.isEmpty {
            let can = also.filter(\.restorable).map(\.state.entry.path)
            let h = line("also undo") { MSectionHeader("Also changed during this turn") }
            if !can.isEmpty {
                let on = can.allSatisfy(u.ticked.contains)
                let b = line("tick all") { MButton("", style: .ghost) }
                b.title = on ? "Untick all" : "Tick all"
                b.inRow = true
                b.onClick = { [weak self] in self?.onUndoTicks?(on ? u.ticked.subtracting(can) : u.ticked.union(can)) }
                h.accessoryInset = 0
                if h.accessory !== b { h.accessory = b } else { h.needsLayout = true }
            }
            next.append(h)
            also.forEach(add)
        }
        rows = keep
        list.set(next)
        acts.set(scene.buttons)
        var items: [GapStack.Item] = [.init(title), .init(text, gap: DT.Space.s4), .init(list, gap: DT.Space.s12)]
        if !u.notes.isEmpty { items.append(.init(SmallLine(u.notes.joined(separator: " ")), gap: DT.Space.s8)) }
        items.append(.init(acts, gap: DT.Space.s12))
        put(items)
    }

    // MARK: Pieces

    /// "This turn | Everything", how many lines, how many read.
    private final class CountLine: NSView, PanelFits {
        var onWhich: ((ChangesScene.Which) -> Void)?
        private var seg: MSegmented?
        private var kinds: [ChangesScene.Which] = [], names: [String] = []
        private let count = MChangeCount(added: 0, removed: 0), read = MWords("", font: DT.tabular(.footnote), color: DT.ink3)
        override var isFlipped: Bool { true }
        func set(_ s: ChangesScene, read words: String?) {
            let next = s.switches.count > 1 ? s.switches : []
            if next.map(\.0) != kinds || next.map(\.1) != names {
                kinds = next.map(\.0); names = next.map(\.1)
                seg?.removeFromSuperview()
                seg = kinds.isEmpty ? nil : MSegmented(names, selected: 0) { [weak self] i in if let s = self, s.kinds.indices.contains(i) { s.onWhich?(s.kinds[i]) } }
                seg?.setAccessibilityLabel("Which changes")
                if let seg { addSubview(seg) }
            }
            if let seg, let i = kinds.firstIndex(of: s.which), seg.selectedIndex != i { seg.selectedIndex = i }
            var files = s.files; if case .files = s.body {} else { files = [] }
            count.added = files.reduce(0) { $0 + $1.added }; count.removed = files.reduce(0) { $0 + $1.removed }
            read.text = words ?? ""
            for v in [count, read] as [NSView] where v.superview == nil { addSubview(v) }
            needsLayout = true
        }
        func height(within width: CGFloat) -> CGFloat {
            let h = seg == nil ? 16 : DT.Size.control
            return wraps(width) ? h + DT.Space.s8 + 16 : h
        }
        private func wraps(_ w: CGFloat) -> Bool {
            guard let seg else { return false }
            return !read.text.isEmpty && seg.intrinsicContentSize.width + DT.Space.s12 + count.intrinsicContentSize.width + DT.Space.s8 + read.intrinsicContentSize.width > w
        }
        override func layout() {
            super.layout()
            var x: CGFloat = 0, y: CGFloat = 0, h = bounds.height
            if let seg {
                let s = seg.intrinsicContentSize
                h = s.height
                seg.frame = NSRect(x: 0, y: 0, width: s.width, height: s.height)
                if wraps(bounds.width) { y = s.height + DT.Space.s8; h = 16 } else { x = s.width + DT.Space.s12 }
            }
            for v in [count, read] as [NSView] {
                let s = v.intrinsicContentSize
                v.frame = NSRect(x: x, y: y + ((h - s.height) / 2).rounded(), width: ceil(s.width) + 1, height: s.height)
                if s.width > 0 { x += ceil(s.width) + DT.Space.s8 }
            }
        }
    }

    /// The list at the left, 260 wide and still while its diff goes by, as long as it fits.
    private final class ReviewPair: NSView, PanelFits {
        private var a: NSView?, b: NSView?
        private var watch: NSObjectProtocol?
        override var isFlipped: Bool { true }
        func set(_ l: NSView, _ r: NSView) {
            a = l; b = r
            for v in [l, r] where v.superview !== self { addSubview(v) }
            needsLayout = true
            place()
        }
        /// 260, and from 1100 on a little more with the panel, so that names are whole.
        private func list(_ w: CGFloat) -> CGFloat { max(260, min(360, (w * 0.24).rounded())) }
        private func bx(_ w: CGFloat) -> CGFloat { DT.Space.s24 + list(w) + DT.Space.s24 }
        func height(within width: CGFloat) -> CGFloat {
            guard let a, let b else { return 0 }
            return max(GapStack.height(of: a, within: list(width)), b.isHidden ? 0 : GapStack.height(of: b, within: width - bx(width)))
        }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
        override func layout() { super.layout(); place() }
        private func place() {
            guard let a, let b, bounds.width > 0 else { return }
            let side = list(bounds.width), bx = bx(bounds.width), h = GapStack.height(of: a, within: side)
            var y: CGFloat = 0
            if let clip = enclosingScrollView?.contentView, h + DT.Space.s16 <= clip.bounds.height {
                y = min(max(0, convert(clip.bounds.origin, from: clip.documentView).y + DT.Space.s8), max(0, bounds.height - h))
            }
            a.frame = NSRect(x: DT.Space.s24, y: y, width: side, height: h)
            b.frame = NSRect(x: bx, y: 0, width: max(0, bounds.width - bx), height: GapStack.height(of: b, within: bounds.width - bx))
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let w = watch { NotificationCenter.default.removeObserver(w); watch = nil }
            guard window != nil, let clip = enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            watch = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.place() } }
        }
    }

    /// Both versions, side by side where each gets 280, else one under the other.
    private final class SidePair: NSView, PanelFits {
        private let a = Side(), b = Side()
        override var isFlipped: Bool { true }
        func set(mine: (String, [String], Bool, ActRow.Part), theirs: (String, [String], Bool, ActRow.Part), keep: ConflictParts.Keep?) {
            a.set(mine.0, mine.1, mine.2, mine.3); b.set(theirs.0, theirs.1, theirs.2, theirs.3)
            a.quiet(keep == .theirs); b.quiet(keep == .mine)
            for v in [a, b] where v.superview == nil { addSubview(v) }
            needsLayout = true
        }
        private func two(_ w: CGFloat) -> Bool { w >= 280 * 2 + DT.Space.s16 }
        func height(within w: CGFloat) -> CGFloat {
            if two(w) { let c = (w - DT.Space.s16) / 2; return max(a.height(within: c), b.height(within: c)) }
            return a.height(within: w) + DT.Space.s16 + b.height(within: w)
        }
        override func layout() {
            super.layout()
            let w = bounds.width
            if two(w) {
                let c = ((w - DT.Space.s16) / 2).rounded(.down)
                a.frame = NSRect(x: 0, y: 0, width: c, height: a.height(within: c))
                b.frame = NSRect(x: c + DT.Space.s16, y: 0, width: c, height: b.height(within: c))
            } else {
                a.frame = NSRect(x: 0, y: 0, width: w, height: a.height(within: w))
                b.frame = NSRect(x: 0, y: a.frame.maxY + DT.Space.s16, width: w, height: b.height(within: w))
            }
        }
        private final class Side: NSView, PanelFits {
            private let label = MWords("", font: DT.font(.caption, .medium), color: DT.ink3), well = SideWell(), act = ActRow()
            override var isFlipped: Bool { true }
            func set(_ t: String, _ lines: [String], _ code: Bool, _ b: ActRow.Part) {
                label.text = t; label.overflow = .dots; well.lines = lines; well.code = code
                well.setAccessibilityLabel(t)
                act.set([b])
                for v in [label, well, act] as [NSView] where v.superview == nil { addSubview(v) }
                needsLayout = true
            }
            /// The side that wasn't kept steps back; its button stays clear, because the choice can change.
            func quiet(_ on: Bool) { for v in [label, well] as [NSView] { let to: CGFloat = on ? 0.42 : 1; if v.alphaValue != to { MMotion.crossfade(self); v.alphaValue = to } } }
            func height(within w: CGFloat) -> CGFloat { DT.Size.controlInRow + DT.Space.s4 + well.height(within: w) + DT.Space.s8 + DT.Size.controlInRow }
            override func layout() {
                super.layout()
                label.frame = NSRect(x: 0, y: (DT.Size.controlInRow - 14) / 2, width: bounds.width, height: 14)
                let h = well.height(within: bounds.width)
                well.frame = NSRect(x: 0, y: DT.Size.controlInRow + DT.Space.s4, width: bounds.width, height: h)
                act.frame = NSRect(x: 0, y: well.frame.maxY + DT.Space.s8 - (DT.Size.control - DT.Size.controlInRow) / 2, width: bounds.width, height: DT.Size.control)
            }
        }
    }
}

extension String { var nonEmpty: String? { isEmpty ? nil : self } }
