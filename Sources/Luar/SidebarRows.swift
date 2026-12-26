import AppKit

// The sidebar's list and its rows (from Sidebar.swift).

// MARK: - Row model

enum Lead: Equatable {
    case none, status(MStatus), symbol(String), avatar(Account)
    var mrow: MRow.Leading {
        switch self {
        case .none: return .none
        case .status(let s): return .status(s)
        case .symbol(let n): return .symbol(n)
        case .avatar(let a): return .avatar(a)
        }
    }
}

struct RowModel: Equatable {
    enum Kind: Equatable { case project(path: String), account(id: String), session(UUID), agent(session: UUID, id: String), outside(id: String), empty }
    var kind: Kind
    var title: String
    var detail: String?
    var subtitle: String?
    var lead: Lead = .none
    var indent = 0
    var selected = false
    var dimmed = false
    var weight: NSFont.Weight = .regular
    var secondaryTitle = false
    var tooltip: String?
    var clickable = true
    var avatar: Account?
    var unread = false
    /// Keeps the avatar's width free on the right when the row has no avatar (by-project lists).
    var reserveSlot = false
    /// The subtitle shows only when it fits in full (a worktree's branch, QA B-11); otherwise it's left to the tooltip.
    var subtitleFitsOnly = false
    var collapsed = false
    var counter: Int?
    var counterAttention = false
    /// T5: a pinned project; `empty` when it has no open sessions; `missing` when its folder is gone.
    var pinned = false
    var empty = false
    var missing = false
}

// MARK: - Tree list (frame-based, entries keyed by id)

/// The scrolling document: rows stacked top to bottom with per-entry gaps. Frames are only set when
/// the structure or width changes; a status change just redraws the affected row. Takes keyboard focus
/// for the sidebar's arrow-key navigation and type-to-filter.
final class SidebarListView: NSView {
    struct Entry { let key: String; let view: NSView; let height: CGFloat; let gap: CGFloat }
    private(set) var entries: [Entry] = []
    var minHeight: CGFloat = 0 { didSet { if abs(minHeight - oldValue) > 0.5 { relayout() } } }
    var onKey: ((NSEvent) -> Bool)?
    var onFocusChange: ((Bool) -> Void)?
    private let insertion = InsertionMark()
    private(set) var isFocused = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    /// Never the window's initial key view (the terminal is); Tab reaches it with Full Keyboard Access.
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }

    override func becomeFirstResponder() -> Bool { isFocused = true; onFocusChange?(true); return true }
    override func resignFirstResponder() -> Bool { isFocused = false; onFocusChange?(false); return true }
    override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }

    func setEntries(_ new: [Entry]) {
        let same = new.count == entries.count && zip(new, entries).allSatisfy { $0.view === $1.view && $0.gap == $1.gap && $0.height == $1.height }
        guard !same else { return }   // the common case while output streams: nothing moves
        // Rows were added, removed or reordered (a new session, a closed tab, a filter, a collapse): new rows
        // fade in, removed ones fade out where they were, the rest slide (spec 9b.7 "Lists"). MMotion skips
        // the first fill and an invisible list.
        MMotion.list(in: self) {
            let keep = Set(new.map { ObjectIdentifier($0.view) })
            for e in entries where !keep.contains(ObjectIdentifier(e.view)) { e.view.removeFromSuperview() }
            for e in new where e.view.superview !== self { addSubview(e.view) }
            entries = new
            relayout()
        }
    }

    func relayout() {
        var y: CGFloat = 0
        let w = bounds.width
        for e in entries {
            y += e.gap
            let f = NSRect(x: 0, y: y, width: w, height: e.height)
            if e.view.frame != f { e.view.frame = f }
            y += e.height
        }
        let h = max(y + DT.Space.s8, minHeight)
        if abs(frame.height - h) > 0.5 { setFrameSize(NSSize(width: frame.width, height: h)) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { relayout() }
    }

    /// Each project with its sessions, top to bottom: key ("p|path"), top and bottom y.
    func projectSpans() -> [(key: String, top: CGFloat, bottom: CGFloat)] {
        var spans: [(key: String, top: CGFloat, bottom: CGFloat)] = []
        var open = false
        for e in entries {
            if e.key.hasPrefix("p|") {
                spans.append((e.key, e.view.frame.minY, e.view.frame.maxY))
                open = true
            } else if open, e.key.hasPrefix("s|") || e.key.hasPrefix("a|") {
                spans[spans.count - 1].bottom = e.view.frame.maxY
            } else {
                open = false
            }
        }
        return spans
    }

    func showInsertion(at y: CGFloat) {
        if insertion.superview !== self { addSubview(insertion) } else { addSubview(insertion, positioned: .above, relativeTo: nil) }
        insertion.frame = NSRect(x: DT.Space.s8, y: y - 1, width: bounds.width - DT.Space.s16, height: DT.Radius.mark)
        insertion.isHidden = false
    }

    func hideInsertion() { insertion.isHidden = true }

    /// Where a dragged project will land: a 2 pt focus-blue mark.
    private final class InsertionMark: NSView {
        override func draw(_ dirtyRect: NSRect) { MDraw.shape(bounds, radius: DT.Radius.pill(bounds.height), fill: DT.focus) }
    }
}

/// An empty, avatar-sized accessory: holds the trailing column's place on rows with no avatar.
private final class AvatarSlot: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width: DT.Size.avatarSmall, height: DT.Size.avatarSmall) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// One line of the tree, on MRow: project (folder; chevron on hover; + and ⋯ on hover; a counter when
/// collapsed), account (by-account grouping), session (status, name, age, account avatar),
/// subagent, outside session, empty note.
final class TreeRow: MRow, NSDraggingSource {
    private(set) var model: RowModel?
    var onTap: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onContextMenu: ((TreeRow, NSView) -> Void)?
    var onDragStart: ((TreeRow, NSEvent) -> Void)?
    var onPlus: (() -> Void)?
    /// The list's keyboard cursor: the ring shows only while navigating by keyboard (KeyboardNav), so a
    /// click on the list background never leaves one behind (review r5 finding 23).
    var keyboardCursor = false { didSet { if keyboardCursor != oldValue { keyboardFocusRing = keyboardCursor } } }

    private lazy var plusButton = MIconButton("plus", label: "New or past session here", size: .row) { [weak self] in self?.onPlus?() }
    private let moreButton = MIconButton("ellipsis", label: "More", size: .row)
    private lazy var counter = MCounter(0)
    private let emptySlot = AvatarSlot()
    private var avatarView: (id: String, view: MAvatar)?
    private var shownLead: Lead?
    private var downPoint: NSPoint?
    /// A session row dragged this far (any direction) becomes a drag of that session (R3).
    private static let dragSlop = DT.Space.s4

    init() {
        super.init("", action: nil)
        plusButton.isFocusable = false
        moreButton.isFocusable = false
        moreButton.onClick = { [weak self] in
            guard let self else { return }
            self.onContextMenu?(self, self.moreButton)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ m: RowModel) {
        guard m != model else { return }
        let old = model
        model = m
        if old?.title != m.title { title = m.title }
        if old?.detail != m.detail { detail = m.detail }
        if old?.indent != m.indent { indent = m.indent }
        if old?.dimmed != m.dimmed { isDimmed = m.dimmed }
        if old?.weight != m.weight { titleWeight = m.weight }
        if old?.secondaryTitle != m.secondaryTitle { titleColor = m.secondaryTitle ? DT.textSecondary : nil }
        isSelected = m.selected
        if toolTip != m.tooltip { toolTip = m.tooltip }
        if old?.clickable != m.clickable { onClick = m.clickable ? { [weak self] in self?.onTap?() } : nil }
        if case .project = m.kind, !m.empty {
            accessibilityRoleValue = .disclosureTriangle
        } else if case .project = m.kind {
            accessibilityRoleValue = .button
        } else {
            accessibilityRoleValue = m.clickable ? .button : .staticText
        }
        syncLead()
        syncAccessories()
        fitSubtitle()
    }

    override func layout() {
        super.layout()
        fitSubtitle()
    }

    /// The model's subtitle, or nothing when it must fit whole and doesn't (a close estimate of MRow's own
    /// layout: leading slot, title, detail and accessories; it errs on hiding).
    private func fitSubtitle() {
        guard let m = model else { return }
        var want = m.subtitle
        if m.subtitleFitsOnly, let sub = m.subtitle, !sub.isEmpty, bounds.width > 0 {
            var room = bounds.width - DT.Space.s8 - CGFloat(m.indent) * DT.Space.s16 - DT.Space.s8
            if m.lead != .none { room -= DT.Size.leadingSlot + DT.Space.s8 }
            let acc = accessories.reduce(CGFloat(0)) { $0 + max($1.frame.width, $1.fittingSize.width) + DT.Space.s8 }
            room -= acc
            if let d = detail, !d.isEmpty { room -= MDraw.size(d, DT.tabular(.footnote)).width + DT.Space.s8 }
            room -= MDraw.size(m.title, DT.font(.body, m.weight)).width + DT.Space.s8
            if MDraw.size(sub, DT.font(.footnote)).width > room { want = nil }
        }
        if subtitle != want { subtitle = want }
    }

    /// Where the rename field goes: its text lines up with the title.
    var titleFieldFrame: NSRect {
        let x = DT.Space.s8 + CGFloat(indent) * DT.Space.s16 + DT.Size.leadingSlot
        return NSRect(x: x, y: ((bounds.height - DT.Size.control) / 2).rounded(), width: max(0, bounds.width - x - DT.Space.s4), height: DT.Size.control)
    }

    private var isProject: Bool { if case .project? = model?.kind { return true }; return false }

    private func syncLead() {
        guard let m = model else { return }
        var lead = m.lead
        // Projects: a folder at rest; on hover the chevron says what a click does (an idle pinned project's click
        // opens its home sheet instead, so it keeps the folder).
        if isProject, isHovered, !m.empty { lead = .symbol(m.collapsed ? "chevron.right" : "chevron.down") }
        guard lead != shownLead else { return }
        shownLead = lead
        leading = lead.mrow
    }

    private func syncAccessories() {
        guard let m = model else { return }
        var views: [NSView] = []
        switch m.kind {
        case .project:
            // Hover adds + and ⋯; a collapsed project keeps its count (and its "waiting" tone) under the
            // pointer, since that's what you collapsed it with (finding 18).
            // A missing pinned folder can't start anything: only ⋯ (Locate… / Unpin).
            if isHovered { views = m.missing ? [moreButton] : [plusButton, moreButton] }
            if let n = m.counter {
                setCounter(n, attention: m.counterAttention)
                views.append(counter)
            }
        case .account:
            if let n = m.counter, n > 0 { setCounter(n, attention: false); views = [counter] }
        case .session, .outside where m.avatar != nil:
            // Unread is the semibold title (one state, one signal); no second dot beside the status glyph.
            if let a = m.avatar {
                if avatarView?.id != a.id { avatarView = (a.id, MAvatar(a, size: DT.Size.avatarSmall)) }
                views.append(avatarView!.view)
            } else if m.reserveSlot {
                views.append(emptySlot)
            }
        case .agent, .outside:
            if m.reserveSlot { views.append(emptySlot) }
        default: break
        }
        if views.count != accessories.count || zip(views, accessories).contains(where: { $0 !== $1 }) { accessories = views }
    }

    private func setCounter(_ n: Int, attention: Bool) {
        if counter.count != n { counter.count = n }
        let tone: MCounter.Tone = attention ? .attention : .neutral
        if counter.tone != tone { counter.tone = tone }
    }

    override func hoverChanged() {
        super.hoverChanged()
        if isProject { syncLead(); syncAccessories() }
    }

    // MARK: Events

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { onContextMenu?(self, self); return }
        downPoint = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if isProject, let d = downPoint, abs(convert(event.locationInWindow, from: nil).y - d.y) > DT.Space.s4 {
            downPoint = nil
            onDragStart?(self, event)
            return
        }
        if case .session(let id)? = model?.kind, let d = downPoint {
            let p = convert(event.locationInWindow, from: nil)
            if hypot(p.x - d.x, p.y - d.y) > Self.dragSlop {
                downPoint = nil
                beginSessionDrag(id, event)
                return
            }
        }
        super.mouseDragged(with: event)
    }

    /// Drags the session out of the row: a snapshot of the row, and the tab id on a private pasteboard type
    /// for the terminal stage to take (the click, double-click and project reorder paths are untouched).
    private func beginSessionDrag(_ id: UUID, _ event: NSEvent) {
        isPressed = false
        let item = NSPasteboardItem()
        item.setString(id.uuidString, forType: SessionDrag.type)
        let drag = NSDraggingItem(pasteboardWriter: item)
        var image: NSImage?
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            let img = NSImage(size: bounds.size)
            img.addRepresentation(rep)
            image = img
        }
        drag.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [drag], event: event, source: self)
        Hover.dragBegan(in: window)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        cancelPress()   // the mouse-up went to the drag, so the row never saw it
        Hover.stale()
    }

    override func mouseUp(with event: NSEvent) {
        downPoint = nil
        if event.clickCount >= 2 {
            isPressed = false
            if case .session? = model?.kind, bounds.contains(convert(event.locationInWindow, from: nil)) { onDoubleClick?() }
            return   // a double click on a project would collapse and expand again
        }
        super.mouseUp(with: event)
    }

    override func rightMouseDown(with event: NSEvent) { onContextMenu?(self, self) }
    override func menu(for event: NSEvent) -> NSMenu? { nil }

    override func accessibilityValue() -> Any? {
        guard let m = model else { return nil }
        var parts = [m.detail, m.tooltip?.components(separatedBy: "\n").first].compactMap { $0 }
        if m.unread { parts.insert("unread", at: 0) }
        if case .project = m.kind {
            if m.empty { parts = [m.missing ? "pinned, folder not found" : "pinned, no open sessions"] }
            else { parts.insert(m.collapsed ? "collapsed" : "expanded", at: 0); if m.pinned { parts.insert("pinned", at: 0) } }
        }
        return parts.joined(separator: ", ")
    }
}
