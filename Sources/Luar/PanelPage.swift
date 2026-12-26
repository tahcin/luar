import AppKit

// The side panel in the new look (docs/redesign/HANDOVER.md, "Side panel"): its head with the six named tabs, and what
// every page is built with. SidePanelController (SidePanel.swift) hosts both looks; today's panel uses nothing of this
// file. The paper behind it is the window's (AkariFrame).

// MARK: - What a page tells the panel

/// The number beside a tab's name.
enum PanelCount: Equatable {
    case number(Int)
    /// "3/5".
    case part(Int, of: Int)
}

/// One page of the panel, before it is built. `count` is asked while the page is closed too, so it only looks at what is
/// already known: no reading, no git.
@MainActor struct PanelPageSpec {
    let id, title, icon: String
    var count: (SidePanelContext) -> PanelCount? = { _ in nil }
    /// Something new waits there while another page shows: what, in words. Asked like `count`.
    var news: (SidePanelContext) -> String? = { _ in nil }
    let make: () -> SidePanelPage
}

/// The panel's pages. Commands.pages has the same order: whoever changes one changes both.
@MainActor enum PanelPages {
    /// The turn's files: the number the pane's status bar shows.
    static func edited(_ c: SidePanelContext) -> PanelCount? { c.tabId.map(SessionTurns.shared.count).flatMap { $0 > 0 ? .number($0) : nil } }

    static func all(changed: @escaping (SidePanelContext) -> PanelCount? = edited) -> [PanelPageSpec] { [
        PanelPageSpec(id: "details", title: "Overview", icon: "home") { OverviewPage() },
        PanelPageSpec(id: "diff", title: "Changes", icon: "diff", count: changed) { GitPages.changes() },
        PanelPageSpec(id: "files", title: "Files", icon: "folder") { FilesPage() },
        PanelPageSpec(id: "preview", title: "Preview", icon: "file", news: { _ in RenderedAnswers.shared.enabled && RenderedAnswers.shared.hasUnseen ? "a new answer to read" : nil }) { PreviewPage() },
        PanelPageSpec(id: "tasks", title: "Tasks", icon: "checks", count: PlanPage.count, news: { _ in TaskResultWatcher.shared.hasUnseen ? "a background command ended" : nil }) { PlanPage() },
        PanelPageSpec(id: "pr", title: "Pull request", icon: "pull-request") { GitPages.pullRequest() },
    ] }
}

extension SidePanelContext {
    /// Why a page may not change anything right now (commit, undo, merge), for a button's `disabledReason`; nil: it may.
    var mustWait: String? { session?.isClaude == true && session?.work == .turn ? "Wait until Claude has finished" : nil }
}

// MARK: - Measures

extension SidePanel {
    /// The panel's own head and a session's header stand level.
    static let head = PaneMeasure.head
    /// Words start this far from the paper's edges; rows, whose wash is wider than their words, `rowInset`.
    static let textInset: CGFloat = DT.Space.s24
    static let rowInset: CGFloat = DT.Space.s16
    /// Words are never wider than this.
    static let measure: CGFloat = 760
}

/// What a page lies in. An empty state finds it by itself and asks it for the middle, so that nobody has to tell it anything,
/// in time or at all.
@MainActor final class PanelRoom: NSView {
    /// Where the middle of an empty state's usual block is, from the top of `v`: that of the panel, its head included, whatever
    /// stands above `v` on the page. Outside a panel the middle of `v`.
    static func middle(in v: NSView) -> CGFloat {
        var up = v.superview
        while let u = up, !(u is PanelRoom) { up = u.superview }
        guard let room = up else { return v.bounds.height / 2 }
        let y = (room.bounds.height - SidePanel.head) / 2, p = v.convert(NSPoint(x: 0, y: room.isFlipped ? y : room.bounds.height - y), from: room)
        return v.isFlipped ? p.y : v.bounds.height - p.y
    }
}

// MARK: - The panel's view

/// The head, and the body the pages lie in. Clear: the window's paper is behind it. Only the body is clipped to the
/// paper's round corners.
@MainActor final class PanelSheet: NSView, GlidesOnSheet {
    let head = PanelHead()
    let body = PanelRoom()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        body.wantsLayer = true
        body.layer?.masksToBounds = true
        body.layer?.cornerRadius = DT.Radius.sheet
        body.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]   // an unflipped layer's: the lower two
        addSubview(body)
        addSubview(head)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Side panel")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = min(SidePanel.head, bounds.height)
        head.frame = NSRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
        body.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - h)
    }

    /// From beside the session to the whole window and back: the two buttons stay at the edge that doesn't move. The page
    /// has its new layout at once; what it said in the old one goes over into that.
    func glide(from old: NSRect, to new: NSRect, over time: TimeInterval, key: String) {
        guard old.width != new.width else { return }
        for b in [head.expand, head.close] { if let l = b.layer { MMotion.shift(l, "position.x", by: old.width - new.width, over: time, key: key) } }
        MMotion.crossfade(body, duration: DT.Motion.slide)
    }
}

/// The tabs, "Fill the window" and "Hide side panel".
@MainActor final class PanelHead: NSView {
    private(set) var tabs = MTabBar([])
    let expand = MIconButton("expand", label: "Fill the window", size: .toolbar)
    let close = MIconButton("panel", label: "Hide side panel", size: .toolbar)
    var onSelect: ((String) -> Void)?
    private var counts: [String: PanelCount] = [:]

    init() {
        super.init(frame: .zero)
        for v in [tabs, expand, close] as [NSView] { addSubview(v) }
        close.toolTip = Commands.key(.panel).map { "Hide side panel (\($0))" }
        isWide = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    var isWide = false {
        didSet {
            let words = isWide ? "Back to the side" : "Fill the window"
            expand.symbol = isWide ? "collapse" : "expand"
            expand.toolTip = words
            expand.accessibilityText = words
        }
    }

    func setPages(_ pages: [PanelPageSpec], selected: String?) {
        tabs.removeFromSuperview()
        tabs = MTabBar(pages.map { p in
            let key = Commands.pages.first { $0.id == p.id }.flatMap { Commands.key($0.command) }
            return MTabBar.Item(p.id, p.title, icon: p.icon, tip: key.map { "\(p.title) (\($0))" })
        }, selected: selected) { [weak self] id in self?.onSelect?(id) }
        addSubview(tabs)
        counts.forEach { put($1, for: $0) }
        needsLayout = true
    }
    func setCount(_ c: PanelCount?, for id: String) {
        guard counts[id] != c else { return }
        counts[id] = c
        put(c, for: id)
        needsLayout = true
    }
    func setNews(_ words: String?, for id: String) { tabs.setNews(words, for: id); needsLayout = true }
    private func put(_ c: PanelCount?, for id: String) {
        switch c {
        case .number(let n)?: tabs.setNote(nil, for: id); tabs.setCount(n, for: id)
        case .part(let a, let b)?: tabs.setNote("\(a)/\(b)", spoken: "\(a) of \(b)", for: id)
        case nil: tabs.setNote(nil, for: id); tabs.setCount(0, for: id)
        }
    }

    override func layout() {
        super.layout()
        let s = DT.Size.iconButton, y = ((bounds.height - s) / 2).rounded(), right = bounds.width - SidePanel.rowInset
        close.frame = NSRect(x: right - s, y: y, width: s, height: s)
        expand.frame = NSRect(x: right - s * 2, y: y, width: s, height: s)
        let room = max(0, expand.frame.minX - SidePanel.rowInset), h = DT.Size.control
        // Every name shows as long as there is room for all of them; otherwise only the chosen one does.
        tabs.folds = tabs.wholeWidth > room
        tabs.frame = NSRect(x: SidePanel.rowInset, y: ((bounds.height - h) / 2).rounded(), width: room, height: h)
    }
}

// MARK: - A page's column

/// Something that is as high as its width makes it.
@MainActor protocol PanelFits: NSView { func height(within width: CGFloat) -> CGFloat }
extension MWords: PanelFits { func height(within width: CGFloat) -> CGFloat { size(within: width).height } }
extension MCodeBlock: PanelFits {}

/// What most pages are: things under each other that scroll. The page keeps its views and says again what stands where;
/// a view that stays is only moved, so nothing blinks while Claude works.
///
///     column.set([.text(title), .rows(list, gap: 16), .text(closing, gap: 24)])
@MainActor final class PanelColumn: NSView {
    struct Block {
        enum Side { case text, rows, edge }
        let view: NSView, side: Side, gap: CGFloat
        private(set) var isAside = false
        /// In a wide panel it stands in the second column, at the right; in a narrow one where it is in the list.
        var aside: Block { var b = self; b.isAside = true; return b }
        /// A line of words, a button: 24 from the paper's edges.
        static func text(_ v: NSView, gap: CGFloat = 0) -> Block { Block(view: v, side: .text, gap: gap) }
        /// Rows: 16 from the edges, so that their words stand under the title.
        static func rows(_ v: NSView, gap: CGFloat = 0) -> Block { Block(view: v, side: .rows, gap: gap) }
        /// From edge to edge: code.
        static func edge(_ v: NSView, gap: CGFloat = 0) -> Block { Block(view: v, side: .edge, gap: gap) }
    }

    let scroll = NSScrollView()
    /// nil: as wide as the panel.
    var measure: CGFloat? = SidePanel.measure
    /// A wide panel has what the measure leaves over on both sides. false: a page whose other states use the whole width,
    /// so that its title stays where it is.
    var centres = true
    /// Two columns: together never wider than `both`; the second one's width, out of what there is.
    static let both: CGFloat = 1080
    var asideWidth: (CGFloat) -> CGFloat = { _ in 300 }
    private var isRoomy = false
    private(set) var isPaired = false
    private let page = Sheet()
    private var blocks: [Block] = []
    private final class Sheet: NSView { override var isFlipped: Bool { true } }

    init() {
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = page
        MScroll.install(scroll, endInset: DT.Space.s4, reserve: false)
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// What is about to come back makes the page no shorter meanwhile, so that nothing jumps under the pointer.
    var keepsPlace = false

    /// Something new above what is being read moves the page along with it. At the top the news is what is being read.
    private func staying(_ change: () -> Void) {
        let clip = scroll.contentView, top = clip.bounds.minY
        var first: (view: NSView, y: CGFloat)?
        func look(_ v: NSView) {
            let seen = v.subviews.filter { !$0.isHidden && $0.frame.height > 0 }.map { (view: $0, at: page.convert($0.bounds, from: $0)) }.filter { $0.at.maxY > top + 1 }
            guard let s = seen.min(by: { $0.at.minY < $1.at.minY }) else { return }
            first = (s.view, s.at.minY)
            if s.view is PanelStack || s.view is GapStack { look(s.view) }
        }
        if top > 1 { look(page) }
        change()
        guard let first else { return }
        page.layoutSubtreeIfNeeded()
        guard first.view.isDescendant(of: page) else { return }
        let by = page.convert(first.view.bounds, from: first.view).minY - first.y
        guard abs(by) > 0.5 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(0, min(top + by, page.frame.height - clip.bounds.height))))
        scroll.reflectScrolledClipView(clip)
    }

    /// `empty` stands in the panel itself, not in what scrolls: under the blocks (the switches), down to the panel's foot;
    /// `foot` is a line at the very bottom. Whatever is set next takes both away.
    func set(_ next: [Block], empty e: MEmptyState? = nil, foot f: (NSView & PanelFits)? = nil) {
        for (old, new) in [(empty as NSView?, e as NSView?), (foot, f)] where old !== new {
            if old?.superview === self { old?.removeFromSuperview() }
            if let new { addSubview(new) }
        }
        empty = e; foot = f
        staying { put(next) }
    }
    private(set) var empty: MEmptyState?
    private var foot: (NSView & PanelFits)?
    private func put(_ next: [Block]) {
        let keep = Set(next.map { ObjectIdentifier($0.view) })
        for b in blocks where !keep.contains(ObjectIdentifier(b.view)) { b.view.removeFromSuperview() }
        let new = Set(next.filter { $0.view.superview !== page }.map { ObjectIdentifier($0.view) })
        for b in next where b.view.superview !== page { page.addSubview(b.view) }
        let was = isPaired, stood = Dictionary(blocks.map { (ObjectIdentifier($0.view), $0.view.frame) }, uniquingKeysWith: { a, _ in a }), had = !blocks.isEmpty
        blocks = next
        place()
        // The second column came or went (a subagent started): the first one goes over instead of jumping.
        guard was != isPaired, had, MMotion.canAnimate(self), !MMotion.reduceMotion else { return }
        for b in next {
            if new.contains(ObjectIdentifier(b.view)) { MMotion.appear(b.view, duration: DT.Motion.move) }
            else if let f = stood[ObjectIdentifier(b.view)], f.origin != b.view.frame.origin { MMotion.arriveFrom(b.view, dx: f.minX - b.view.frame.minX, dy: f.minY - b.view.frame.minY, duration: DT.Motion.move) }
        }
    }
    /// A block's height changed.
    func again() { place() }
    /// The same, and what moves glides to its new place, `inside` the lists as well.
    func glide(inside lists: [PanelStack], _ change: () -> Void) {
        guard MMotion.canAnimate(self) else { change(); place(); return }
        let all = page.subviews + lists.flatMap(\.rows), old = Dictionary(all.map { (ObjectIdentifier($0), $0.frame.minY) }, uniquingKeysWith: { a, _ in a })
        change()
        place()
        lists.forEach { $0.again() }
        for v in page.subviews + lists.flatMap(\.rows) {
            if let y = old[ObjectIdentifier(v)], abs(y - v.frame.minY) > 0.5 { MMotion.arriveFrom(v, dy: y - v.frame.minY, duration: DT.Motion.move) }
        }
    }
    func toTop() { scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView) }

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); scroll.frame = bounds; place() }
    override func layout() { super.layout(); place() }

    private func place() {
        let w = bounds.width
        guard w > 0 else { return }
        isRoomy = PanelSpan.columns.holds(w, isRoomy)
        let room = max(0, w - SidePanel.textInset * 2)
        isPaired = isRoomy && blocks.contains(where: \.isAside) && blocks.contains { !$0.isAside }
        var y: CGFloat
        if isPaired {
            let all = min(room, Self.both), side = asideWidth(all).rounded(), left = Self.start((w - all) / 2), main = all - side - DT.Space.s48
            y = max(flow(blocks.filter { !$0.isAside }, left, main), flow(blocks.filter(\.isAside), left + main + DT.Space.s48, side))
        } else {
            let width = min(room, measure ?? room)
            y = flow(blocks, centres ? max(SidePanel.textInset, ((w - width) / 2).rounded(.down)) : SidePanel.textInset, width)
        }
        if let empty {
            var low = bounds.height
            if let foot {
                let h = foot.height(within: room)
                low = max(0, bounds.height - DT.Space.s24 - h)
                foot.frame = NSRect(x: SidePanel.textInset, y: low, width: room, height: h)
            }
            let top = blocks.isEmpty ? 0 : min(y, low)
            empty.frame = NSRect(x: 0, y: top, width: w, height: low - top)
        }
        let size = NSSize(width: w, height: max(y + (empty == nil ? DT.Space.s32 : 0), scroll.contentView.bounds.height, keepsPlace ? min(scroll.contentView.bounds.maxY, page.frame.height) : 0))
        if page.frame.size != size { page.setFrameSize(size) }
    }
    /// Where two columns begin. A little room left over is given to the right, so that the title stays under the first tab;
    /// from 64 on they move away from the edge, and with enough of it they stand in the middle.
    static func start(_ middle: CGFloat) -> CGFloat {
        let edge = SidePanel.textInset, late = edge + 40
        return (middle >= late + 40 ? middle : max(edge, edge + (middle - late) * 2)).rounded(.down)
    }
    /// Under each other; `left` and `width` are the words', rows reach 8 further on both sides. Returns where they end.
    private func flow(_ list: [Block], _ left: CGFloat, _ width: CGFloat) -> CGFloat {
        var y = DT.Space.s8
        for (i, b) in list.enumerated() {
            // what begins the second column begins level with the title
            if i > 0 || !b.isAside || !isPaired { y += b.gap }
            let out = b.side == .rows ? SidePanel.textInset - SidePanel.rowInset : 0, edge = b.side == .edge && !isPaired
            var wide = edge ? bounds.width : width + out * 2
            let h: CGFloat
            if let f = b.view as? PanelFits { h = f.height(within: wide) } else {
                let s = b.view.intrinsicContentSize
                h = s.height
                if s.width != NSView.noIntrinsicMetric, b.side == .text { wide = min(wide, s.width) }
            }
            let r = NSRect(x: edge ? 0 : left - out, y: y, width: wide, height: ceil(h))
            if b.view.frame != r { b.view.frame = r }
            y = r.maxY
        }
        return y
    }
}

/// Rows under each other, or anything of a height of its own.
@MainActor final class PanelStack: NSView, PanelFits {
    var rows: [NSView] = [] {
        didSet {
            let keep = Set(rows.map(ObjectIdentifier.init))
            for v in oldValue where !keep.contains(ObjectIdentifier(v)) { v.removeFromSuperview() }
            for v in rows where v.superview !== self { addSubview(v) }
            needsLayout = true
        }
    }
    override var isFlipped: Bool { true }
    private func height(_ v: NSView, _ w: CGFloat) -> CGFloat { (v as? PanelFits)?.height(within: w) ?? v.intrinsicContentSize.height }
    func height(within width: CGFloat) -> CGFloat { rows.reduce(0) { $0 + ceil(height($1, width)) } }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
    override func layout() { super.layout(); place() }
    func again() { place() }
    private func place() {
        var y: CGFloat = 0
        for v in rows {
            let r = NSRect(x: 0, y: y, width: bounds.width, height: ceil(height(v, bounds.width)))
            if v.frame != r { v.frame = r }
            y = r.maxY
        }
    }
}

/// Buttons side by side, 8 apart; what is after `spacer()` stands at the right.
@MainActor final class PanelButtons: NSView, PanelFits {
    static func spacer() -> NSView { Spacer() }
    private final class Spacer: NSView {}
    let items: [NSView]
    init(_ items: [NSView]) { self.items = items; super.init(frame: .zero); items.forEach(addSubview) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    func height(within width: CGFloat) -> CGFloat { DT.Size.control }
    override func layout() {
        super.layout()
        var x: CGFloat = 0, right = bounds.width
        let cut = items.firstIndex { $0 is Spacer } ?? items.count
        func put(_ v: NSView, _ at: CGFloat) {
            let s = v.intrinsicContentSize
            v.frame = NSRect(x: at, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
        }
        for v in items[..<cut] where !v.isHidden { put(v, x); x = v.frame.maxX + DT.Space.s8 }
        for v in items[cut...].reversed() where !(v is Spacer) && !v.isHidden { put(v, right - v.intrinsicContentSize.width); right = v.frame.minX - DT.Space.s8 }
    }
}

/// A page that can be put into a state for a picture. Here and not beside the pictures: those are left out of the
/// build that ships, the pages are not.
@MainActor protocol PanelPosable { func pose(open: String?, find: String?) }
