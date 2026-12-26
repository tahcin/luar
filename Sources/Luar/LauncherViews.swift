import AppKit

// The ⌘K launcher's views (from Launcher.swift): list, rows, search field, account cards, hints.

// MARK: - List view (virtualised)

/// The launcher's list: only the rows in view exist, as pooled MRow / MSectionHeader views that get
/// reconfigured (with per-field diffing) as the list scrolls or the query changes.
final class LauncherListView: NSView, MHoverAware {
    var onClickRow: ((_ index: Int, _ clickCount: Int) -> Void)?
    var onAccessory: ((Int) -> Void)?
    /// A right-click (or ⌃-click) on a row; nil leaves rows without a menu (T5: ⌘K's project rows).
    var onContextRow: ((_ index: Int, _ anchor: NSView) -> Void)?
    var onHoverRow: ((Int?) -> Void)?
    var emptyState: (symbol: String, title: String, message: String)? {
        didSet {
            guard emptyState?.title != oldValue?.title || emptyState?.message != oldValue?.message else { return }
            empty?.removeFromSuperview()
            empty = emptyState.map { MEmptyState(symbol: $0.symbol, title: $0.title, message: $0.message) }
            if let empty { addBelowKnob(empty) }
            layoutEmpty()
        }
    }

    private(set) var items: [LauncherItem] = []
    private var offsets: [CGFloat] = []
    private(set) var contentHeight: CGFloat = 0
    private(set) var scrollY: CGFloat = 0
    /// Whether rows are hidden above and below the visible part, reported when either changes (the
    /// launcher's scroll-edge hairlines).
    var onScrollEdges: ((_ above: Bool, _ below: Bool) -> Void)?
    private var edges: (Bool, Bool)?
    private var selected = -1
    private var shortcuts: [Int: Int] = [:]
    private var rowPool: [LauncherRowView] = []
    private var headerPool: [LauncherHeaderView] = []
    private var empty: MEmptyState?
    /// One width for every row's account chip slot, so chips (and the times before them) form columns.
    private(set) var accountSlotWidth: CGFloat = 0
    /// Chips start at the slot's leading edge (a resume list, review r3 P3-23) instead of its trailing one.
    var accountSlotLeading = false
    /// QA R-5: where the pointer rested when the list came on screen. Rows take the pointer's hover only once
    /// it has moved (in the key window): a resting pointer used to light a second row beside the keyboard one.
    private var restingPointer: NSPoint?
    private var pointerMoved = false
    /// The row the pointer lights. Only one row is ever lit (DESIGN.md §3 "Focus model"): while the pointer is on
    /// another row the selection's wash steps aside, and a key takes the light back (`keyUsed`). Keys that act
    /// on "the row" act on the lit one, so a host adopts it first (`litByPointer`).
    private var pointerRow: Int?

    /// The row lit by the pointer when that isn't the selected row.
    var litByPointer: Int? { pointerRow == selected ? nil : pointerRow }

    private func showsSelection(_ i: Int) -> Bool { i == selected && litByPointer == nil }

    private func pointerRowChanged() {
        let now = rowPool.first { !$0.isHidden && $0.isHovered }?.index
        guard now != pointerRow else { return }
        pointerRow = now
        for v in rowPool where !v.isHidden {
            let on = showsSelection(v.index)
            if v.isSelected != on { v.isSelected = on }
        }
    }

    /// The keyboard moved the selection or changed the list: the pointer's row goes dark until the pointer moves again.
    func keyUsed() {
        // Nothing to take back while the pointer rests: asking where it is costs up to 0.5 ms a key.
        guard pointerMoved || pointerRow != nil else { return }
        restingPointer = NSEvent.mouseLocation
        pointerMoved = false
        for v in rowPool where v.isHovered { v.isHovered = false }
    }

    /// The rows light themselves; after a key they wait until the pointer has moved (`LauncherRowView.lightsUp`).
    func pointerIs(at p: NSPoint?) {}

    /// The scroller rule (DESIGN.md §3 "Scroller"): the list's knob runs down its right edge (3 pt in, 7 wide
    /// while hovered), and nothing a row shows may come within it. Rows and headers are laid out this much
    /// narrower than the list, and their content ends `contentInset` inside their own edge, so text, chips
    /// and times end at least `knobClearance` before the list's edge. Hosts let the list run that much past
    /// their rows' edge (to the sheet's edge), so the washes keep their place and the knob sits at the edge.
    var trailingGutter: CGFloat = DT.Space.s8 {
        didSet { if trailingGutter != oldValue { relayoutVisible(); layoutEmpty() } }
    }
    /// Where row content ends inside a row (accessories and text alike).
    static let contentInset = DT.Space.s8
    /// The least room between row content and the list's right edge, where the knob runs.
    static let knobClearance = DT.Space.s12
    private let indicator = MScrollIndicator()
    private var rowWidth: CGFloat { max(0, bounds.width - max(trailingGutter, Self.knobClearance - Self.contentInset)) }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self); pointerRests() }
    override func viewDidUnhide() { super.viewDidUnhide(); pointerRests() }

    private func pointerRests() {
        restingPointer = window == nil ? nil : NSEvent.mouseLocation
        pointerMoved = false
        for v in rowPool where v.isHovered { v.isHovered = false }
    }

    fileprivate var hoverAllowed: Bool {
        guard window != nil else { return false }
        if !pointerMoved, restingPointer.map({ NSEvent.mouseLocation != $0 }) ?? true { pointerMoved = true }
        return pointerMoved
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        addSubview(indicator)
        indicator.onScroll = { [weak self] v in
            guard let self else { return }
            self.scrollY = CGFloat(v) * max(0, self.contentHeight - self.bounds.height)
            self.clampScroll()
            self.relayoutVisible()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Rows, headers and the empty state go under the knob.
    private func addBelowKnob(_ v: NSView) { addSubview(v, positioned: .below, relativeTo: indicator) }

    override func layout() {
        super.layout()
        placeKnob()
    }

    private func placeKnob() {
        let s = MScrollIndicator.stripWidth
        let f = NSRect(x: bounds.width - s, y: 0, width: s, height: bounds.height)
        if indicator.frame != f { indicator.frame = f }
    }

    /// The knob follows the scroll position; `flash` shows it (a scroll the user made).
    private func updateKnob(flash: Bool) {
        let h = bounds.height
        let travel = contentHeight - h
        indicator.update(value: travel > 0 ? Double(scrollY / travel) : 0, proportion: contentHeight > 0 ? min(1, h / contentHeight) : 1,
                         enabled: travel > 0.5, flash: flash)
    }

    func update(items new: [LauncherItem], selected sel: Int, shortcuts sc: [Int: Int]) {
        if new != items {
            items = new
            var y: CGFloat = 0
            offsets = items.map { it in defer { y += it.height }; return y }
            contentHeight = y
            var seen = Set<String>(), slot: CGFloat = 0
            for it in items { if let a = it.row?.account, seen.insert(a.id).inserted { slot = max(slot, LauncherRowView.chipWidth(a)) } }
            accountSlotWidth = slot
        }
        selected = sel
        shortcuts = sc
        clampScroll()
        relayoutVisible()
        layoutEmpty()
    }

    func ensureVisible(_ i: Int, flash: Bool = true) {
        guard items.indices.contains(i) else { return }
        var top = offsets[i]
        // Keep a section's header in view when its first row is selected.
        if i > 0, case .header = items[i - 1] { top = offsets[i - 1] }
        let bottom = offsets[i] + items[i].height
        let was = scrollY
        if top < scrollY { scrollY = top } else if bottom > scrollY + bounds.height { scrollY = bottom - bounds.height }
        clampScroll()
        // Moving the selection past the edge scrolls the list: the knob shows, as for a wheel scroll.
        relayoutVisible(flash: flash && abs(scrollY - was) > 0.5 && window != nil)
    }

    private func clampScroll() { scrollY = max(0, min(scrollY, max(0, contentHeight - bounds.height))) }

    /// Back to the top (a reused launcher opening again).
    func resetScroll() { scrollY = 0; clampScroll(); relayoutVisible() }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        // A list that was scrolled while still unsized (selection set before the first layout) starts
        // from the top again, scrolled only as far as the selection needs.
        if changed { placeKnob(); scrollY = 0; clampScroll(); relayoutVisible(); ensureVisible(selected, flash: false); layoutEmpty() }
    }

    override func scrollWheel(with event: NSEvent) {
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * DT.Space.s16
        scrollY -= dy
        clampScroll()
        relayoutVisible(flash: true)
    }

    private func reportEdges() {
        let e = (scrollY > 0.5, scrollY + bounds.height < contentHeight - 0.5)
        guard edges == nil || edges! != e else { return }
        edges = e
        onScrollEdges?(e.0, e.1)
    }

    private func relayoutVisible(flash: Bool = false) {
        updateKnob(flash: flash)
        guard !items.isEmpty else {
            rowPool.forEach { $0.isHidden = true; $0.isHovered = false }
            pointerRowChanged()
            headerPool.forEach { $0.isHidden = true }
            reportEdges()
            return
        }
        // First visible item by binary search.
        var lo = 0, hi = items.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if offsets[mid] <= scrollY { lo = mid } else { hi = mid - 1 }
        }
        var r = 0, h = 0
        let w = rowWidth
        var i = lo
        var inView = Set<String>()
        while i < items.count, offsets[i] < scrollY + bounds.height {
            if let key = items[i].row?.key { inView.insert(key) }
            i += 1
        }
        i = lo
        while i < items.count, offsets[i] < scrollY + bounds.height {
            let frame = NSRect(x: 0, y: offsets[i] - scrollY, width: w, height: items[i].height)
            switch items[i] {
            case .header(let title, let count):
                if h == headerPool.count { let v = LauncherHeaderView(); headerPool.append(v); addBelowKnob(v) }
                let v = headerPool[h]
                v.configure(title: title, count: count)
                if v.frame != frame { v.frame = frame }
                v.isHidden = false
                h += 1
            case .row(let m):
                // The view that shows this item already, moved instead of drawn again (a letter typed mostly moves
                // rows); else one whose item left.
                if let k = rowPool[r...].firstIndex(where: { $0.model?.key == m.key })
                    ?? rowPool[r...].firstIndex(where: { $0.model.map { !inView.contains($0.key) } ?? true }) {
                    rowPool.swapAt(r, k)
                } else {
                    let v = LauncherRowView()
                    v.list = self
                    v.onClick = { [weak self, weak v] in
                        guard let self, let v else { return }
                        self.onClickRow?(v.index, v.lastClickCount)
                    }
                    v.onAccessory = { [weak self, weak v] in
                        guard let self, let v else { return }
                        self.onAccessory?(v.index)
                    }
                    v.onHover = { [weak self, weak v] hovered in
                        guard let self, let v else { return }
                        self.pointerRowChanged()
                        self.onHoverRow?(hovered ? v.index : nil)
                    }
                    v.onContext = { [weak self, weak v] in
                        guard let self, let v, let cb = self.onContextRow else { return false }
                        cb(v.index, v)
                        return true
                    }
                    rowPool.insert(v, at: r)
                    addBelowKnob(v)
                }
                let v = rowPool[r]
                v.index = i
                v.accountSlotWidth = accountSlotWidth
                v.accountSlotLeading = accountSlotLeading
                v.configure(m, selected: showsSelection(i), shortcut: shortcuts[i])
                if v.frame != frame { v.frame = frame }
                v.isHidden = false
                r += 1
            }
            i += 1
        }
        for k in r..<rowPool.count { rowPool[k].isHidden = true; rowPool[k].isHovered = false }
        reportEdges()
        for k in h..<headerPool.count { headerPool[k].isHidden = true }
        pointerRowChanged()   // pooled rows show other items now
    }

    /// Top to bottom: pooled views stand in any order.
    override func accessibilityChildren() -> [Any]? {
        NSAccessibility.unignoredChildren(from: subviews.filter { !$0.isHidden }.sorted { $0.frame.minY < $1.frame.minY })
    }

    private func layoutEmpty() {
        guard let empty else { return }
        let below = contentHeight - scrollY
        let room = bounds.height - below
        let w = rowWidth
        empty.frame = room >= DT.Space.s32 * 4 ? NSRect(x: 0, y: below, width: w, height: room) : NSRect(x: 0, y: 0, width: w, height: bounds.height)
    }

    /// The pooled row for item `i`, when it is on screen (tests).
    func rowView(at i: Int) -> LauncherRowView? { rowPool.first { !$0.isHidden && $0.index == i } }
}

/// A section header with an optional count (the resume list's number of sessions).
final class LauncherHeaderView: NSView {
    private let header = MSectionHeader("")
    private var counter: MCounter?

    override init(frame: NSRect) {
        super.init(frame: frame)
        header.autoresizingMask = [.width, .height]
        // A count ends where row content ends (LauncherListView.contentInset), clear of the knob.
        header.accessoryInset = LauncherListView.contentInset
        addSubview(header)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func layout() { super.layout(); header.frame = bounds }

    func configure(title: String, count: Int?) {
        if header.title != title { header.title = title }
        if let count {
            if let counter { if counter.count != count { counter.count = count } } else {
                let c = MCounter(count)
                counter = c
                header.accessory = c
            }
        } else if counter != nil {
            counter = nil
            header.accessory = nil
        }
    }
}

/// One pooled list row: an MRow with the launcher's accessories (account chip, live chip, "Resume ⌘R",
/// ⌘N key cap). Remembers the click count so a project can tell a pick from a double-click start.
final class LauncherRowView: MRow {
    var index = -1
    private(set) var model: LauncherRow?
    private(set) var shortcut: Int?
    private(set) var lastClickCount = 1
    var onAccessory: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    /// Right-click or ⌃-click; true when the list showed a menu.
    var onContext: (() -> Bool)?
    fileprivate weak var list: LauncherListView?

    private lazy var accountChip = MChip("")
    private lazy var accountSlot = LauncherSlot(accountChip)
    private lazy var timeSlot = LauncherTimeLabel()
    private lazy var liveChip = MChip("live", lead: .status(.done))
    private lazy var resumeButton: MButton = {
        let b = MButton("Resume", style: .ghost, shortcut: "⌘R") { [weak self] in self?.onAccessory?() }
        b.isFocusable = false
        return b
    }()
    private lazy var keyCap = MKeyCap("⌘1")
    private var chipAccountId: String?
    private var avatarView: MAvatar?
    private var avatarAccountId: String?
    /// Set by the list before `configure`: the shared width of the account chip column.
    var accountSlotWidth: CGFloat = 0
    /// Set by the list before `configure`: chips aligned to the column's leading edge.
    var accountSlotLeading = false

    init() {
        super.init("")
        // Chips, times and key caps end where the text does, clear of the list's knob (scroller rule).
        accessoryInset = LauncherListView.contentInset
    }
    required init?(coder: NSCoder) { fatalError() }

    private static var chipWidths: [String: CGFloat] = [:]
    /// The account chip's width (name clipped to 16), measured once per account.
    static func chipWidth(_ a: Account) -> CGFloat {
        let key = a.id + "|" + a.displayName
        if let w = chipWidths[key] { return w }
        let w = MChip(LauncherFormat.clip(a.displayName, 16), lead: .avatar(a)).intrinsicContentSize.width
        chipWidths[key] = w
        return w
    }

    func configure(_ m: LauncherRow, selected: Bool, shortcut sc: Int?) {
        if model != m {
            let old = model
            if title != m.title { title = m.title }
            if subtitle != m.subtitle { subtitle = m.subtitle }
            if detail != m.detail { detail = m.detail }
            if isDimmed != m.dimmed { isDimmed = m.dimmed }
            if old?.lead != m.lead {
                // A pooled row: the dot crossfades only when the same item's status changed, never when the row
                // was recycled for another item on a scroll step or keystroke (review v11 #4).
                let same = old?.key == m.key
                switch m.lead {
                case .symbol(let s): leading = .symbol(s)
                case .status(let s): setLeading(.status(s), animated: same)
                }
            }
            if let a = m.account, chipAccountId != a.id {
                chipAccountId = a.id
                accountChip.text = LauncherFormat.clip(a.displayName, 16)
                accountChip.lead = .avatar(a)
            }
            if let a = m.avatar, avatarAccountId != a.id || avatarView == nil {
                avatarAccountId = a.id
                avatarView = MAvatar(a, size: DT.Size.avatarSmall)
            }
            if let live = m.live, liveChip.text != live { liveChip.text = live }
            if let t = m.time, timeSlot.text != t { timeSlot.text = t }
            model = m
        }
        if accountSlot.width != accountSlotWidth { accountSlot.width = accountSlotWidth }
        if accountSlot.leading != accountSlotLeading { accountSlot.leading = accountSlotLeading }
        var want: [NSView] = []
        if let sc {
            if keyCap.keys != "⌘\(sc)" { keyCap.keys = "⌘\(sc)" }
            want = [keyCap]
        } else {
            // Right to left: account column, time column, then the live chip and the hover button.
            if m.live != nil { want.append(liveChip) }
            if m.time != nil { want.append(timeSlot) }
            if m.account != nil { want.append(accountSlot) }
            if m.avatar != nil, let avatarView { want.append(avatarView) }
            if m.resumeAccessory { want.append(resumeButton) }
        }
        let onHover = sc == nil && m.resumeAccessory
        if accessoriesOnHover != onHover { accessoriesOnHover = onHover }
        if want.count != accessories.count || zip(want, accessories).contains(where: { $0 !== $1 }) { accessories = want }
        shortcut = sc
        if isSelected != selected { isSelected = selected }
    }

    override func mouseUp(with event: NSEvent) {
        lastClickCount = event.clickCount
        super.mouseUp(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), onContext?() == true { return }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if onContext?() != true { super.rightMouseDown(with: event) }
    }

    override func hoverChanged() {
        super.hoverChanged()
        onHover?(isHovered)
    }

    override var lightsUp: Bool { list?.hoverAllowed ?? true }
}

/// A fixed-width accessory slot holding one view, right-aligned: the account chip column.
final class LauncherSlot: NSView {
    let child: NSView
    var width: CGFloat = 0 { didSet { if width != oldValue { invalidateIntrinsicContentSize(); needsLayout = true } } }
    /// The child sits at the slot's leading edge instead of its trailing one.
    var leading = false { didSet { if leading != oldValue { needsLayout = true } } }

    init(_ child: NSView) {
        self.child = child
        super.init(frame: .zero)
        addSubview(child)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        let c = child.intrinsicContentSize
        return NSSize(width: max(width, c.width), height: c.height)
    }
    override func layout() {
        super.layout()
        let c = child.intrinsicContentSize
        child.frame = NSRect(x: leading ? 0 : bounds.width - c.width, y: ((bounds.height - c.height) / 2).rounded(), width: c.width, height: c.height)
    }
}

/// The relative-time column: 64 pt, footnote muted, right-aligned.
final class LauncherTimeLabel: NSView {
    static let width: CGFloat = DT.Space.s32 * 2
    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.width, height: DT.Size.chip) }
    override func draw(_ dirtyRect: NSRect) {
        MDraw.text(text, in: bounds, font: DT.font(.footnote), color: DT.muted, align: .right)
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { text }
}

/// The palette's 52 pt search row: a magnifying glass in the rows' 16 pt icon column and the query in
/// their text column, on the sheet surface itself. No box and no focus ring: the caret is always here
/// while the launcher is up, so focus is implied (review r1 P1-26).
final class LauncherSearchField: MTextField {
    init() { super.init(placeholder: "") }
    required init?(coder: NSCoder) { fatalError() }

    override var leadingInset: CGFloat { DT.Space.s8 + DT.Size.leadingSlot + DT.Space.s8 }

    override func draw(_ dirtyRect: NSRect) {
        MDraw.symbol("magnifyingglass", config: DT.Icon.row, color: DT.muted,
                     in: NSRect(x: DT.Space.s8, y: 0, width: DT.Size.leadingSlot, height: bounds.height))
    }
}

// MARK: - Worktree control (G4)

/// "Run on"'s trailing control: the branch name field (while on), the "New worktree" label and its toggle.
/// The label is static (hover means clickable, DESIGN.md §3); the toggle and the field are the controls.
final class LauncherWorktreeControl: NSView {
    let toggle = MToggle(label: "New worktree")
    let field = MTextField(placeholder: "Branch name")
    var onToggle: ((Bool) -> Void)?
    var onBranch: ((String) -> Void)?
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    /// Set when the width changed (the field came or went); the host re-lays its header out and clears it.
    var widthChanged = false
    private(set) var isOn = false
    private(set) var isAvailable = true
    private static let label = "New worktree"
    private static let fieldWidth = DT.Space.s32 * 6

    override init(frame: NSRect) {
        super.init(frame: frame)
        toggle.onChange = { [weak self] on in self?.onToggle?(on) }
        field.onChange = { [weak self] text in self?.onBranch?(text) }
        field.onSubmit = { [weak self] _ in self?.onSubmit?() }
        field.onCancel = { [weak self] in self?.onCancel?(); return true }
        field.field.font = DT.font(.mono)
        field.field.setAccessibilityLabel("Branch for the new worktree")
        field.isHidden = true
        addSubview(field)
        addSubview(toggle)
        syncTips()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var labelWidth: CGFloat { ceil(MDraw.size(Self.label, DT.font(.footnote, .medium)).width) }

    override var intrinsicContentSize: NSSize {
        let base = labelWidth + DT.Space.s8 + DT.Size.toggleWidth
        return NSSize(width: (isOn ? Self.fieldWidth + DT.Space.s8 : 0) + base, height: DT.Size.control)
    }

    func apply(on: Bool, available: Bool, branch: String) {
        if isOn != on {
            isOn = on
            field.isHidden = !on
            if on { MMotion.appear(field) }
            invalidateIntrinsicContentSize()
            widthChanged = true
            needsLayout = true
        }
        if toggle.isOn != on { toggle.isOn = on }
        if isAvailable != available {
            isAvailable = available
            toggle.isEnabled = available
            needsDisplay = true
            syncTips()
        }
        // Never under the caret: the user's own edit wins until the field gives up focus.
        if !field.isFocused, field.stringValue != branch { field.stringValue = branch }
    }

    private func syncTips() {
        toggle.toolTip = isAvailable ? "Start in a new git worktree on its own branch (⌘B)" : "Not in a git repository"
        toggle.accessibilityText = isAvailable ? "New worktree" : "New worktree, not in a git repository"
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let tw = DT.Size.toggleWidth, th = DT.Size.toggleHeight
        toggle.frame = NSRect(x: bounds.width - tw, y: ((h - th) / 2).rounded(), width: tw, height: th)
        let labelX = toggle.frame.minX - DT.Space.s8 - labelWidth
        field.frame = NSRect(x: labelX - DT.Space.s8 - Self.fieldWidth, y: ((h - DT.Size.control) / 2).rounded(), width: Self.fieldWidth, height: DT.Size.control)
    }

    override func draw(_ dirtyRect: NSRect) {
        let x = bounds.width - DT.Size.toggleWidth - DT.Space.s8 - labelWidth
        if !isAvailable { NSGraphicsContext.current?.cgContext.setAlpha(DT.disabledAlpha) }
        MDraw.text(Self.label, in: NSRect(x: x, y: 0, width: labelWidth, height: bounds.height), font: DT.font(.footnote, .medium), color: DT.muted)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

// MARK: - Account card

/// A "Run on" choice: MCard (12 pt) with MAvatar(20), name, 5-hour percentage, MProgressBar(.usage) and a
/// reset line. The chosen account gets the 1 pt accent border; an exhausted one is dimmed. One whose login expired
/// says that instead of its usage, and can still be chosen: its session is where the person logs in again.
final class LauncherAccountCard: MCard, MHoverAware {
    let account: Account
    var onClick: (() -> Void)?
    var limit: Limit? { didSet { if limit?.percent != oldValue?.percent || limit?.resetsAt != oldValue?.resetsAt || limit?.readAt != oldValue?.readAt { bar.value = (limit?.percent ?? 0) / 100; needsDisplay = true } } }
    var note: String? { didSet { if note != oldValue { needsDisplay = true } } }
    var isChosen = false { didSet { if isChosen != oldValue { border = isChosen ? DT.accent : DT.line; syncWash() } } }
    var isExhausted = false { didSet { if isExhausted != oldValue { syncUsage() } } }
    var login: LoginProblem? { didSet { if login != oldValue { syncUsage(); needsDisplay = true } } }
    private func syncUsage() {
        bar.isHidden = login != nil
        alphaValue = isExhausted && login == nil ? DT.disabledAlpha : 1
    }
    private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true; syncWash() } } }
    /// Hover fades in and out (MHoverWash, DESIGN.md §3a); draw(_:) paints it only off screen.
    private lazy var wash = MHoverWash(self, radius: DT.Radius.card)
    private func syncWash() { wash.show(isHovered && !isChosen ? .hover : nil) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); wash.refresh() }
    private let avatar: MAvatar
    private let bar = MProgressBar(0)

    init(account: Account) {
        self.account = account
        avatar = MAvatar(account, size: DT.Size.avatar)
        super.init(fill: DT.panel, border: DT.line)
        addSubview(avatar)
        addSubview(bar)
    }

    required init?(coder: NSCoder) { fatalError() }

    private let pad = DT.Space.s12

    override func layout() {
        super.layout()
        let s = DT.Size.avatar
        avatar.frame = NSRect(x: pad, y: pad, width: s, height: s)
        bar.frame = NSRect(x: pad, y: pad + s + DT.Space.s8, width: bounds.width - pad * 2, height: DT.Size.progress)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isHovered, !isChosen, !wash.isLayer { MDraw.shape(bounds, radius: DT.Radius.card, fill: DT.hover) }
        let s = DT.Size.avatar
        let line = NSRect(x: pad, y: pad, width: bounds.width - pad * 2, height: s)
        let pct = login != nil ? "" : limit.map { "\(Int($0.percent.rounded()))%" } ?? "—"
        let pw = MDraw.size(pct, DT.font(.monoCaption)).width
        MDraw.text(pct, in: NSRect(x: line.maxX - pw, y: line.minY, width: pw, height: s), font: DT.font(.monoCaption), color: DT.textSecondary)
        let nx = pad + s + DT.Space.s8
        MDraw.text(account.displayName, in: NSRect(x: nx, y: line.minY, width: max(0, line.maxX - pw - DT.Space.s8 - nx), height: s),
                   font: DT.font(.body, .medium), color: DT.text)
        if let login {
            MDraw.text(login.title, in: NSRect(x: pad, y: bar.frame.maxY + DT.Space.s8, width: bounds.width - pad * 2, height: DT.Space.s16),
                       font: DT.font(.footnote, .medium), color: DT.danger)
            return
        }
        // QA R-10: why the account is the choice ("most headroom", "default") never truncates; the reset time gives
        // way first (shorter, then gone) on a narrow card.
        let reset = LauncherFormat.resetText(limit)
        let width = bounds.width - pad * 2
        var text = reset
        if let note {
            let short = limit?.resetsAt.map { note + " · resets " + Fmt.until($0) }
            text = [reset + " · " + note, short].compactMap { $0 }
                .first { MDraw.size($0, DT.font(.footnote)).width <= width } ?? note
        }
        MDraw.text(text, in: NSRect(x: pad, y: bar.frame.maxY + DT.Space.s8, width: width, height: DT.Space.s16),
                   font: DT.font(.footnote), color: DT.muted)
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { isHovered = p != nil && onClick != nil }   // hover only when clickable
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityLabel() -> String? { "Run on \(account.displayName)" + (login.map { ", " + $0.title.lowercased() } ?? "") }
    override func accessibilityValue() -> Any? { isChosen ? 1 : 0 }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

// MARK: - Footer hints

/// "↑↓ select  ⇥ account …": MKeyCap + footnote word pairs, 4 apart inside a pair, 12 between pairs.
/// Pairs that don't fit are left out rather than squeezed.
final class LauncherHints: NSView {
    var items: [(String, String)] = [] {
        didSet { if items.map({ $0.0 + $0.1 }) != oldValue.map({ $0.0 + $0.1 }) { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        let font = DT.font(.footnote)
        let ch = DT.Size.keyCap
        for (keys, word) in items {
            let kw = MKeyCap.width(keys)
            let ww = MDraw.size(word, font).width
            guard x + kw + DT.Space.s4 + ww <= bounds.width else { break }
            MKeyCap.draw(keys, in: NSRect(x: x, y: ((bounds.height - ch) / 2).rounded(), width: kw, height: ch))
            MDraw.text(word, in: NSRect(x: x + kw + DT.Space.s4, y: 0, width: ww, height: bounds.height), font: font, color: DT.muted)
            x += kw + DT.Space.s4 + ww + DT.Space.s12
        }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { items.map { "\($0.0) \($0.1)" }.joined(separator: ", ") }
}

// MARK: - Compatibility wrapper

/// The pre-V3 overlay: a scrim over the window with the launcher on a pop-up surface. It is a thin host
/// for `LauncherContent` (same look as MSheet), kept until MainWindow presents the content through
/// `presentSheet`. Pin it over the window's content and make it first responder.
final class LauncherOverlay: NSView {
    let content: LauncherToday
    private let surface = MPopupSurface()

    var onStart: ((_ account: Account, _ folder: String) -> Void)? { get { content.onStart } set { content.onStart = newValue } }
    var onJump: ((_ tabId: UUID) -> Void)? { get { content.onJump } set { content.onJump = newValue } }
    var onResume: ((_ account: Account, _ sessionId: String, _ folder: String) -> Void)? {
        get { content.onResume } set { content.onResume = newValue }
    }
    var onChooseFolder: (() -> Void)? { get { content.onChooseFolder } set { content.onChooseFolder = newValue } }
    var onCancel: (() -> Void)? { get { content.onCancel } set { content.onCancel = newValue } }
    var onHighlightSession: ((UUID) -> Void)? { get { content.onHighlightSession } set { content.onHighlightSession = newValue } }

    init(data: LauncherData, project: String? = nil, resumeProject: String? = nil) {
        content = LauncherToday(data: data, project: project, resumeProject: resumeProject)
        super.init(frame: NSRect(x: 0, y: 0, width: DT.Space.s32 * 40, height: DT.Space.s32 * 25))
        addSubview(surface)
        surface.addSubview(content)
        content.onPreferredSizeChange = { [weak self] in self?.needsLayout = true }
    }

    required init?(coder: NSCoder) { fatalError() }

    func add(folder: String) { content.add(folder: folder) }
    func reloadData() { content.reloadData() }
    func showResume(for folder: String) { content.showResume(for: folder) }
    func focus() { content.focus() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.focus() }
        return true
    }

    override func layout() {
        super.layout()
        // MSheet's placement: centred, nudged up, 48 pt clear of the edges.
        let maxH = max(DT.Space.s32 * 4, bounds.height - DT.Space.s24 * 4)
        let w = min(LauncherToday.width, bounds.width - DT.Space.s24 * 2)
        let h = content.preferredHeight(maxHeight: maxH)
        let card = NSRect(x: ((bounds.width - w) / 2).rounded(), y: max(DT.Space.s24 * 2, ((bounds.height - h) / 2 - DT.Space.s24).rounded()), width: w, height: h)
        let m = surface.margin
        surface.frame = card.insetBy(dx: -m, dy: -m)
        content.frame = NSRect(x: m, y: m, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        DT.scrim.setFill()
        bounds.fill(using: .sourceOver)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    // The scrim swallows everything so nothing reaches the terminal underneath.
    override func mouseDown(with event: NSEvent) { content.onCancel?() }
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func cancelOperation(_ sender: Any?) { content.onCancel?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { content.onCancel?() } else { content.focus() }
    }
}
