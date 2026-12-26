import AppKit

// ⌘K's second step: a new session in a project. One line for the first message, the accounts under it, what will start on
// the right. It lies on a card of its own over the first one (MSheet.step).

/// What a session is started with.
@MainActor struct PaletteStarting {
    var project: String
    var prompt = ""
    var issue: GitHubIssue?
    var worktree = false
}

/// Starts it: at once in the folder, or in a new worktree, made first.
@MainActor enum PaletteStarter {
    static func start(_ s: PaletteStarting, on a: Account, branch: String, typed: Bool, data: LauncherData, goes: @escaping () -> Bool, ready: @escaping (String) -> Void, failed: @escaping (String) -> Void) {
        func queue(in folder: String) {
            data.setLastAccount(a.id, for: folder)
            // Only what really starts leaves its message for the session.
            guard goes() else { return }
            if let i = s.issue {
                let p = IssueStart.prompt(for: i), more = s.prompt.isEmpty ? p.details : s.prompt + "\n\n" + p.details
                FirstPrompt.queue(more, label: "Issue #\(i.ref.number)", lead: p.lead, for: folder)
            } else if !s.prompt.isEmpty { FirstPrompt.queue(s.prompt, label: "Your message", send: true, for: folder) }
            ready(folder)     // the session takes it as it opens
        }
        data.setLastAccount(a.id, for: s.project)
        guard s.worktree else { queue(in: s.project); return }
        GitWorktree.create(from: s.project, branch: branch, autoSuffix: !typed) { r in
            switch r {
            case .success(let made): queue(in: made.cwd)
            case .failure(let e): failed(e.text)
            }
        }
    }
}

@MainActor final class PaletteStep: NSView, NSTextFieldDelegate {
    let source: PaletteSource
    private(set) var what: PaletteStarting
    var onBack: (() -> Void)?
    var onStart: ((Account, String) -> Void)?
    var onHeld: ((Bool) -> Void)?

    let field = PaletteField(placeholder: "What should Claude do? You can leave this empty")
    private let back: MButton, close = MSheet.closeButton()
    private let runOn = MSectionHeader("Run on"), first = MSectionHeader("First message")
    private(set) var accounts: [PaletteAccount]
    private(set) var rows: [PaletteAccountRow] = []
    private var offers: [String], offerRows: [MRow] = []
    private let scroll = NSScrollView(), list = PaletteColumn()
    private let right = PaletteGround(), title = MWords("What will start", font: DT.font(.headline, .semibold)), note = MWords("", font: DT.font(.footnote), color: DT.ink3)
    private var lines: PaletteLines?
    private let account = MPropertyRow("Account", small: true), branchRow = MPropertyRow("Branch", small: true), treeRow = MPropertyRow("New worktree", small: true)
    private let branch = MTextField(placeholder: "Branch name"), tree = MToggle(label: "New worktree")
    private let foot = PaletteFoot()
    let go = MButton("Start session", style: .primary, shortcut: "↩")
    private(set) var chosen: Int
    private(set) var branchTyped = false
    private(set) var isBusy = false
    private var isRepo: Bool? { source.isRepository(what.project) }

    init(_ what: PaletteStarting, source: PaletteSource) {
        self.what = what
        self.source = source
        accounts = source.accountFaces
        chosen = PalettePick.account(for: what.project, accounts, last: source.data.lastAccount(for: what.project))
        offers = what.issue == nil ? Array(source.ideas(what.project).prefix(3)) : []
        back = MButton(SessionStore.projectName(what.project), style: .secondary)
        super.init(frame: .zero)
        back.lead = PaletteBack(source.drawing(what.project))
        back.toolTip = "Back (Esc)"
        back.accessibilityText = "Back, \(SessionStore.projectName(what.project))"
        back.onClick = { [weak self] in self?.onBack?() }
        field.field.delegate = self
        field.onChange = { [weak self] t in guard let self else { return }; self.what.prompt = t.trimmingCharacters(in: .whitespacesAndNewlines); self.say() }
        field.stringValue = what.prompt
        field.field.setAccessibilityLabel("First message")
        account.accessibilityRoleValue = .staticText
        treeRow.lead = tree
        tree.onChange = { [weak self] on in self?.setTree(on); self?.remember(); if self?.branchHasKeyboard != true { self?.focus() } }
        branchRow.valueFont = DT.font(.mono)
        branch.field.font = DT.font(.mono)
        branch.ground = DT.pop
        branch.field.setAccessibilityLabel("Branch for the new worktree")
        branch.onChange = { [weak self] t in self?.branchTyped = !t.trimmingCharacters(in: .whitespaces).isEmpty }
        branch.onSubmit = { [weak self] _ in self?.start() }
        branch.onCancel = { [weak self] in self?.focus(); return true }
        go.onClick = { [weak self] in self?.start() }
        foot.show([(["↑", "↓"], "Account"), (["⌘", "B"], "Worktree")])
        scroll.drawsBackground = false
        MScroll.install(scroll, reserve: false)
        scroll.hasVerticalScroller = true
        scroll.documentView = list
        for v in [back, field, close, scroll, right, foot, go] as [NSView] { addSubview(v) }
        for v in [title, account, branchRow, treeRow, note, branch] as [NSView] { right.addSubview(v) }
        branch.isHidden = true
        fill()
        setTree(what.worktree || UserDefaults.standard.bool(forKey: Self.treeKey(what.project)))
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Choose where to run")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    var onGone: (() -> Void)?
    override func viewDidHide() { super.viewDidHide(); onGone?() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { onGone?() } }

    func focus() { field.focusAtEnd() }
    private var branchHasKeyboard: Bool { branch.field.currentEditor().map { window?.firstResponder === $0 } ?? false }

    // MARK: Rows

    private func fill() {
        rows.forEach { $0.removeFromSuperview() }
        offerRows.forEach { $0.removeFromSuperview() }
        let best = accounts.count > 1 ? PalettePick.roomiest(accounts) : nil
        rows = accounts.enumerated().map { i, a in
            let r = PaletteAccountRow(a, most: i == best)
            r.onClick = { [weak self] in self?.choose(i); self?.focus() }
            r.onTwice = { [weak self] in self?.start() }
            r.onLogIn = { [weak self] in self?.choose(i); self?.start() }
            return r
        }
        offerRows = offers.map { t in
            let r = MRow(t, leading: .symbol("return")) { [weak self] in self?.offer(t) }
            r.overflow = .dots
            r.isFocusable = true
            return r
        }
        first.isHidden = offers.isEmpty
        list.subviews.forEach { $0.removeFromSuperview() }
        list.parts = [(runOn, 0, DT.Size.sectionHeader)] + rows.map { ($0, 0, DT.Size.rowDouble) }
            + (offers.isEmpty ? [] : [(first, DT.Space.s12, DT.Size.sectionHeader)] + offerRows.map { ($0, 0, DT.Size.row) })
        mark()
    }
    /// Usage moved, or an account logged in.
    func reload() {
        if what.worktree, isRepo == false { setTree(false) } else { say() }
        let now = source.accountFaces
        guard now != accounts else { return }
        let id = accounts.indices.contains(chosen) ? accounts[chosen].account.id : nil
        accounts = now
        chosen = now.firstIndex { $0.account.id == id } ?? PalettePick.account(for: what.project, now, last: source.data.lastAccount(for: what.project))
        fill()
        say()
        needsLayout = true
    }
    private func offer(_ t: String) {
        field.stringValue = field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty ? t : field.stringValue + " " + t
        what.prompt = field.stringValue
        say()
        focus()
    }
    func choose(_ i: Int) {
        guard rows.indices.contains(i), !isBusy else { return }
        chosen = i
        mark()
        say()
        list.scrollToVisible(rows[i].frame.insetBy(dx: 0, dy: -DT.Space.s24))
    }
    func move(_ step: Int) { if !rows.isEmpty { choose((chosen + step + rows.count) % rows.count) } }
    private func mark() { for (i, r) in rows.enumerated() where r.isSelected != (i == chosen) { r.isSelected = i == chosen } }

    // MARK: Worktree

    func setTree(_ on: Bool) {
        guard !isBusy else { return }
        let may = isRepo != false
        if on, !may { NSSound.beep() }
        what.worktree = on && may
        if tree.isOn != what.worktree { tree.isOn = what.worktree }
        branch.isHidden = !what.worktree
        if what.worktree, !branchTyped { branch.stringValue = GitWorktree.defaultBranch(issue: what.issue.map { ($0.ref.number, $0.title) }) }
        say()
    }
    /// The project remembers it, as on its page.
    private func remember() { if isRepo != false { UserDefaults.standard.set(what.worktree, forKey: Self.treeKey(what.project)) } }
    static func treeKey(_ p: String) -> String { ProjectHomePage.worktreeKey(ProjectHomePage.standard(p)) }
    var branchName: String { branch.stringValue.trimmingCharacters(in: .whitespaces) }

    // MARK: What will start

    private func say() {
        guard accounts.indices.contains(chosen) else { go.isEnabled = false; go.disabledReason = "There is no account here yet"; return }
        let a = accounts[chosen], msg = what.prompt
        tree.isEnabled = isRepo != false
        tree.disabledReason = "Not in a git repository"
        lines?.removeFromSuperview()
        var l: [PaletteBlock.Line] = [.init(text: what.worktree ? "A new folder beside " + Fmt.shortPath(what.project) : Fmt.shortPath(what.project), wraps: true), .init(mark: .shell, text: "claude")]
        if let i = what.issue { l.append(.init(mark: .you, text: "Work on GitHub issue #\(i.ref.number): \(i.title)", wraps: true, strong: true)) }
        if !msg.isEmpty { l.append(.init(mark: .you, text: msg, wraps: true, strong: true)) } else if what.issue == nil { l.append(.init(mark: .you, text: "Waits for your first message")) }
        let v = PaletteLines(l)
        right.addSubview(v)
        lines = v
        account.value = a.account.displayName
        account.note = a.note
        account.lead = PalettePreview.ring(a, 20)
        switch source.git(what.project) {
        case .none: branchRow.value = nil
        case .some(let h): branchRow.value = h?.displayBranch ?? (GitTrust.wait(what.project) != nil ? "Git waits until you trust it" : "Not a git repository"); branchRow.valueFont = h == nil ? nil : DT.font(.mono)
        }
        if what.worktree { branchRow.value = nil }
        note.text = what.worktree ? "A separate copy of the project on a branch of its own, so this session and the others never change the same files." : "Works in the project folder itself."
        // One that is logged out starts with /login, as everywhere; one without usage can't start.
        let word = isBusy ? "Creating worktree…" : a.standing == .loggedOut ? "Log in on \(LauncherFormat.clip(a.account.displayName, 16))" : a.standing == .out ? "\(LauncherFormat.clip(a.account.displayName, 16)) is out of usage" : "Start session"
        if go.title != word { go.title = word }
        go.isEnabled = !isBusy && a.standing != .out
        go.disabledReason = isBusy ? "The worktree is being made" : go.isEnabled ? nil : "\(a.account.displayName) is out of usage. Choose another account"
        needsLayout = true
    }

    func start() {
        guard go.isEnabled, accounts.indices.contains(chosen) else { if !isBusy { NSSound.beep() }; return }
        let a = accounts[chosen].account
        if what.worktree { hold(true) }
        PaletteStarter.start(what, on: a, branch: branchName.isEmpty ? GitWorktree.defaultBranch() : branchName, typed: branchTyped, data: source.data, goes: { [weak self] in
            guard let self else { return false }
            let was = self.isBusy
            self.hold(false)
            // Closed while the worktree was made: it is there, and nothing starts by itself.
            return !(was && (self.window == nil || self.isHiddenOrHasHiddenAncestor))
        }, ready: { [weak self] folder in self?.onStart?(a, folder)
        }, failed: { [weak self] why in
            self?.hold(false)
            Toasts.failed("Couldn’t make the worktree", why, in: self?.window)
        })
    }
    private func hold(_ on: Bool) { isBusy = on; say(); onHeld?(on) }

    // MARK: Keys

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool { handle(sel) }
    func controlTextDidChange(_ obj: Notification) { field.controlTextDidChange(obj) }
    @discardableResult func handle(_ sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): start()
        case #selector(NSResponder.deleteBackward(_:)) where field.stringValue.isEmpty: if NSApp.currentEvent?.isARepeat != true { onBack?() }     // held down to clear the words, it stops there
        case #selector(NSResponder.cancelOperation(_:)): onBack?()
        default: return false
        }
        return true
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        if mods == .command, e.charactersIgnoringModifiers?.lowercased() == "b" { setTree(!what.worktree); remember(); return true }
        return super.performKeyEquivalent(with: e)
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let m = PaletteMeasure(bounds, window)
        back.frame = m.back(bounds, back.intrinsicContentSize)
        close.frame = m.close
        field.leads = 0
        field.frame = NSRect(x: back.frame.maxX + DT.Space.s12 - 2, y: 0, width: close.frame.minX - DT.Space.s8 - back.frame.maxX - DT.Space.s12, height: m.top)
        scroll.frame = m.list
        list.frame = NSRect(x: 0, y: 0, width: m.list.width, height: max(list.height, m.list.height))
        list.needsLayout = true
        right.isHidden = m.preview == nil
        right.frame = m.preview ?? .zero
        (go.frame, foot.frame) = m.feet(bounds, go.intrinsicContentSize)
        // Without the preview the switch still answers to its key, and the foot says how it stands.
        guard m.preview != nil else { foot.show([(["↑", "↓"], "Account"), (["⌘", "B"], what.worktree ? "New worktree: on" : "New worktree: off")]); return }
        let x = PaletteMeasure.edge, tx = PaletteMeasure.ink, w = right.bounds.width - tx * 2
        title.frame = NSRect(x: tx, y: DT.Space.s12, width: w, height: 20)
        let lh = lines?.height(within: w) ?? 0
        lines?.frame = NSRect(x: tx, y: title.frame.maxY + DT.Space.s12, width: w, height: lh)
        var y = title.frame.maxY + DT.Space.s12 + lh + DT.Space.s12
        for r in [account, branchRow, treeRow] { r.frame = NSRect(x: x, y: y, width: right.bounds.width - x * 2, height: 28); y += 28 }
        let bx = branchRow.frame.minX + DT.Space.s8 + DT.Size.propertyKey
        branch.frame = NSRect(x: bx, y: branchRow.frame.minY + 1, width: right.bounds.width - tx - bx, height: 26)
        note.frame = NSRect(x: tx, y: y + DT.Space.s12, width: w, height: note.size(within: w).height)
    }
}

/// An account to run on: its ring at 32, its name, how long it lasts, what is used.
@MainActor final class PaletteAccountRow: MRow {
    let account: PaletteAccount
    var onTwice: (() -> Void)?
    var onLogIn: (() -> Void)?
    private var clicks = 1
    override var leadingSlot: CGFloat { DT.Space.s32 }

    init(_ a: PaletteAccount, most: Bool) {
        account = a
        super.init(a.account.displayName, subtitle: a.words, detail: a.standing == .loggedOut ? nil : [most ? "Most left" : nil, a.percent].compactMap { $0 }.joined(separator: "   "),
                   leading: .view(PalettePreview.ring(a, 32)))
        style = .double
        slotGap = DT.Space.s12
        subtitleWants = a.standing == .early || a.standing == .loggedOut
        accessibilityRoleValue = .radioButton
        if a.standing == .loggedOut {
            titleColor = DT.ink3
            let b = MButton("Log in") { [weak self] in self?.onLogIn?() }
            b.inRow = true
            b.isFocusable = false
            accessoryInset = DT.Space.s8
            accessories = [b]
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseUp(with event: NSEvent) { clicks = event.clickCount; super.mouseUp(with: event) }
    override func perform() { super.perform(); if clicks == 2 { clicks = 1; onTwice?() } }
    override func accessibilityValue() -> Any? { isSelected ? 1 : 0 }
}

// MARK: - Parts both cards share

/// Where things stand on either card. Two lines run all the way round it: whatever has a ground (the lit row, the preview,
/// Open, the ground of the ✕, the way back) ends on `edge`, whatever is ink (headings, drawings, words, key caps) on `ink`.
@MainActor struct PaletteMeasure {
    static let width: CGFloat = 880, height: CGFloat = 560
    /// 8 inside the sheet's corner of 16 is a corner of 8, which is what a control has.
    static let edge = DT.Space.s8
    /// A row's own 8 further in.
    static let ink = edge + DT.Space.s8
    /// The slot of a row's drawing, so that the words of the line begin where the names begin.
    static let slot = DT.Size.leadingSlot + DT.Space.s8
    let top: CGFloat, close: NSRect, list: NSRect, preview: NSRect?, foot: NSRect

    /// The window decides how much room the preview gets: 380, 350 below 1060, none below 820.
    init(_ b: NSRect, _ window: NSWindow?) {
        let ww = window?.contentView?.bounds.width ?? 1440, z = DT.Size.iconButton, e = Self.edge, bar = z + e * 2
        top = bar
        close = NSRect(x: b.width - e - z, y: e, width: z, height: z)
        let mid = NSRect(x: e, y: bar, width: b.width - e * 2, height: max(0, b.height - bar * 2))
        let pw: CGFloat = ww < 820 ? 0 : ww < 1060 ? 350 : 380
        list = NSRect(x: mid.minX, y: mid.minY, width: mid.width - (pw > 0 ? pw + DT.Space.s8 : 0), height: mid.height)
        preview = pw > 0 ? NSRect(x: mid.maxX - pw, y: mid.minY, width: pw, height: mid.height) : nil
        foot = NSRect(x: Self.ink, y: b.height - bar, width: b.width - Self.ink * 2, height: bar)
    }
    /// The button at the foot, and the keys up to it.
    func feet(_ b: NSRect, _ g: NSSize) -> (go: NSRect, keys: NSRect) {
        let go = NSRect(x: b.width - Self.edge - g.width, y: foot.midY - g.height / 2, width: g.width, height: g.height).integral
        return (go, NSRect(x: foot.minX, y: foot.minY, width: go.minX - DT.Space.s16 - foot.minX, height: foot.height))
    }
    /// The way back, on the surfaces' line.
    func back(_ b: NSRect, _ s: NSSize) -> NSRect {
        NSRect(x: Self.edge, y: ((top - s.height) / 2).rounded(), width: min(s.width, b.width / 2), height: s.height)
    }
}

/// The line you type into: 15 pt, straight on the sheet, with neither ground nor ring. The caret is always here.
@MainActor final class PaletteField: MTextField {
    /// Room in front of the words, for the search sign.
    var leads: CGFloat = 0 { didSet { if leads != oldValue { needsLayout = true; needsDisplay = true } } }
    override var leadingInset: CGFloat { leads }
    override var trailingInset: CGFloat { 0 }
    var placeholder: String { didSet { place() } }

    override init(placeholder: String = "", text: String = "") {
        self.placeholder = placeholder
        super.init(placeholder: placeholder, text: text)
        field.font = DT.lead()
        place()
    }
    required init?(coder: NSCoder) { fatalError() }
    func focusAtEnd() {
        focus()
        guard let e = field.currentEditor() as? NSTextView else { return }
        e.selectedRange = NSRange(location: e.string.utf16.count, length: 0)
        e.insertionPointColor = DT.ink
    }
    private func place() {
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: DT.lead(), .foregroundColor: DT.ink3])
        field.setAccessibilityLabel(placeholder)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard leads > 0 else { return }
        MDraw.icon("search", size: 22, color: DT.ink3, in: NSRect(x: 0, y: 0, width: DT.Size.leadingSlot, height: bounds.height))
    }
}

/// The keys at the foot of the card.
@MainActor final class PaletteFoot: NSView {
    private var items: [(keys: [String], word: String)] = []
    override var isFlipped: Bool { true }
    func show(_ new: [(keys: [String], word: String)]) {
        guard new.map({ $0.keys.joined() + $0.word }) != items.map({ $0.keys.joined() + $0.word }) else { return }
        items = new
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let f = DT.font(.footnote), z = DT.Size.keyCap
        var x: CGFloat = 0
        for it in items {
            let keys = it.keys.map(MKeyCap.width), w = ceil(MType.line(it.word, f).width), all = keys.reduce(0) { $0 + $1 + 2 } + 3 + w
            // What doesn't fit whole is left out.
            guard x + all <= bounds.width else { break }
            for (k, kw) in zip(it.keys, keys) {
                MKeyCap.draw(k, in: NSRect(x: x, y: ((bounds.height - z) / 2).rounded(), width: kw, height: z))
                x += kw + 2
            }
            x += 3
            MDraw.words(it.word, in: NSRect(x: x, y: 0, width: w + 1, height: bounds.height), font: f, color: DT.ink3)
            x += w + DT.Space.s16
        }
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { items.map { "\($0.keys.joined()) \($0.word)" }.joined(separator: ", ") }
}

/// The arrow back and the project's drawing, in front of its name.
@MainActor final class PaletteBack: NSView {
    init(_ drawing: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 36, height: 16))
        let a = ArtIcon("back", size: 14), d = MProjectMark(drawing, size: .line)
        a.frame = NSRect(x: 0, y: 1, width: 14, height: 14)
        d.frame = NSRect(x: 20, y: 0, width: 16, height: 16)
        addSubview(a); addSubview(d)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 36, height: 16) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The quiet area on the right.
@MainActor final class PaletteGround: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { MDraw.shape(bounds, radius: DT.Radius.control, fill: PalettePreview.ground); MDraw.outline(bounds, radius: DT.Radius.control) }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

/// Views under each other, as wide as the column.
@MainActor final class PaletteColumn: NSView {
    var parts: [(view: NSView, gap: CGFloat, height: CGFloat)] = [] { didSet { parts.forEach { addSubview($0.view) }; needsLayout = true } }
    var height: CGFloat { parts.reduce(DT.Space.s12) { $0 + $1.gap + $1.height } }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for p in parts { y += p.gap; p.view.frame = NSRect(x: 0, y: y, width: bounds.width, height: p.height); y += p.height }
    }
}
