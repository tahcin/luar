import AppKit

// The rows of the sidebar, `SideColumn` (HANDOVER, "Sidebar"; `.mw-ses`, `.mw-proj` in the prototype's app.css), on MRow. A session
// hangs on its project's string by its lantern; its second line is what Claude is doing right now. A row touches only
// what changed about it, and nothing in it moves by itself.

/// The quiet words' grey in the sidebar: one step darker over a painting, so that they keep 4.5:1 (`.painted` in app.css).
@MainActor
enum SideInk {
    static var painted = false
    static var quiet: NSColor { painted ? DT.ink2 : DT.ink3 }
}

// MARK: - Buttons that appear on a row

/// Two small buttons, 2 apart.
@MainActor
final class SideActs: NSView {
    private let buttons: [MIconButton]
    init(_ buttons: [MIconButton]) {
        self.buttons = buttons
        super.init(frame: .zero)
        buttons.forEach { $0.isFocusable = false; addSubview($0) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        let z = DT.Size.iconButtonInRow
        return NSSize(width: z * CGFloat(buttons.count) + DT.Space.s2 * CGFloat(max(0, buttons.count - 1)), height: z)
    }
    override func layout() {
        super.layout()
        let z = DT.Size.iconButtonInRow
        for (i, b) in buttons.enumerated() { b.frame = NSRect(x: CGFloat(i) * (z + DT.Space.s2), y: 0, width: z, height: z) }
    }
}

// MARK: - The second line

/// What Claude is doing, and what goes with it: the project (inbox) or "Needs you", small lanterns for its subagents, how
/// long. New words push the old ones up and out.
@MainActor
final class SideLine: NSView {
    struct Model: Equatable {
        var tag: String?
        var pill = false
        var words = "", time = ""
        var helpers = 0
        var strong = false
    }
    private(set) var model = Model()
    private var line = Words()
    private var label: Words?
    private var pill: MChip?
    private var helpers: [LanternView] = []

    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; addSubview(line) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func show(_ m: Model, animated: Bool) {
        guard m != model else { return }
        let was = model
        model = m
        if was.tag != m.tag {
            label?.removeFromSuperview(); label = nil
            if let t = m.tag { let w = Words(); w.set(t, font: DT.font(.footnote, .medium), color: DT.ink2, fades: false); addSubview(w); label = w }
        }
        if was.pill != m.pill {
            pill?.removeFromSuperview(); pill = nil
            if m.pill { let p = MPill(.waiting); addSubview(p); pill = p }
        }
        if was.helpers != m.helpers {
            helpers.forEach { $0.removeFromSuperview() }
            helpers = (0..<min(3, m.helpers)).map { _ in let l = LanternView(.working, small: true); l.setAccessibilityElement(false); return l }
            helpers.forEach(addSubview)
        }
        let grey = m.strong ? DT.ink2 : SideInk.quiet
        if was.words != m.words, !was.words.isEmpty, animated, MMotion.canAnimate(self) {
            let old = line
            line = Words()
            addSubview(line)
            line.set(m.words, font: DT.font(.footnote), color: grey)
            needsLayout = true
            layoutSubtreeIfNeeded()
            MMotion.exit(old, offsetY: MMotion.reduceMotion ? 0 : -5, duration: DT.Motion.quick) { [weak old] in old?.removeFromSuperview() }
            MMotion.enter(line, offsetY: MMotion.reduceMotion ? 0 : 5, duration: DT.Motion.slide, after: DT.Motion.makeRoom)
        } else { line.set(m.words, font: DT.font(.footnote), color: grey) }
        needsLayout = true
        needsDisplay = true
        layoutSubtreeIfNeeded()
        guard animated, MMotion.canAnimate(self) else { return }
        if m.pill, !was.pill, let pill { MMotion.appear(pill, duration: DT.Motion.open); MMotion.arriveFrom(pill, dx: -DT.Space.s8, duration: DT.Motion.open) }
        if m.helpers > was.helpers, let last = helpers.last { MMotion.appear(last); MMotion.arriveFrom(last, dx: -10, duration: DT.Motion.slide) }
    }

    /// The text size changed.
    func restyle() { let m = model; model = Model(); show(m, animated: false) }

    private var timeWidth: CGFloat { model.time.isEmpty ? 0 : ceil(MType.line(model.time, DT.tabular(.footnote)).width) }
    override func layout() {
        super.layout()
        let gap = DT.Space.s6, h = bounds.height
        var x: CGFloat = 0, right = bounds.width - (timeWidth > 0 ? timeWidth + gap : 0)
        if let label { let w = min(label.wide, bounds.width / 2); label.frame = NSRect(x: 0, y: 0, width: w, height: h); x = w + gap }
        if let pill { let w = pill.intrinsicContentSize.width; pill.frame = NSRect(x: 0, y: 0, width: w, height: h); x = w + gap }
        if !helpers.isEmpty {
            let k = DT.Size.lanternSmall, w = k * CGFloat(helpers.count)
            for (i, l) in helpers.enumerated() { l.frame = NSRect(x: right - w + CGFloat(i) * k, y: (h - k) / 2, width: k, height: k) }
            right -= w + gap
        }
        let f = NSRect(x: x, y: 0, width: max(0, right - x), height: h)
        if line.frame != f { line.frame = f }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard timeWidth > 0 else { return }
        MDraw.words(model.time, in: NSRect(x: bounds.width - timeWidth, y: 0, width: timeWidth + 1, height: bounds.height), font: DT.tabular(.footnote), color: model.strong ? DT.ink2 : SideInk.quiet)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    /// One line of words that fades at its end.
    private final class Words: NSView {
        private var text = "", font = DT.font(.footnote), color = DT.ink3, fades = true
        override var isFlipped: Bool { true }
        var wide: CGFloat { ceil(MType.line(text, font).width) }
        func set(_ t: String, font f: NSFont, color c: NSColor, fades d: Bool = true) {
            guard t != text || f != font || c != color else { return }
            (text, font, color, fades) = (t, f, c, d)
            wantsLayer = true
            needsDisplay = true
        }
        override func draw(_ dirtyRect: NSRect) { MDraw.words(text, in: bounds, font: font, color: color, overflow: fades ? .fade : .dots) }
        override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { needsDisplay = true } }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    }
}

// MARK: - What both kinds of row share

@MainActor
class SideRow: MRow {
    fileprivate(set) var key = ""
    var onMenu: ((SideRow, _ from: NSView, _ trailing: Bool) -> Void)?
    /// A double click on it.
    var onRename: ((SideRow) -> Void)?
    /// The list's cursor while the keyboard is in it.
    var cursor = false { didSet { if cursor != oldValue { keyboardFocusRing = cursor; syncActs() } } }
    /// Only the drawing or the lantern is there.
    var folded = false { didSet { if folded != oldValue { foldChanged() } } }
    /// The sidebar folds or unfolds in front of the person: words go and come with a fade.
    static var foldsSoftly = false
    /// The middle of its drawing or lantern, from the row's edge, and where its words begin.
    static func middle(folded: Bool) -> CGFloat { folded ? SideList.Rail.cell.width / 2 : SideList.Edge.middle - SideList.Sizes.side }
    static var words: CGFloat { middle(folded: false) + SideList.Edge.words }
    /// Its name: a view of its own, so that it can go without the drawing beside it.
    private let name = SideName()
    /// Another name is about to stand there.
    fileprivate func fadeName() { MMotion.crossfade(name, duration: DT.Motion.quick) }
    /// Words go under the sheet's edge as it comes over them, fading on the way: what is left of them on the rail is gone
    /// before the sheet stands. They come back with it.
    fileprivate static func cover(_ v: NSView, shown on: Bool) {
        guard foldsSoftly, !on, !v.isHidden, !MMotion.reduceMotion else { MMotion.show(v, on, animated: foldsSoftly); return }
        MMotion.disappear(v, duration: DT.Motion.covered, curve: DT.Motion.covering) { [weak v] in v?.isHidden = true }
    }
    /// The slip of paper it lies on while it is chosen. A layer: it narrows to the rail's cell as the sidebar folds.
    private let slip = MLayerView(fill: DT.selected, radius: DT.Radius.control)
    /// Belongs to another account than the one pointed at.
    var isFaint = false {
        didSet {
            guard isFaint != oldValue else { return }
            let to: CGFloat = isFaint ? 0.32 : 1, from = layer?.presentation()?.opacity ?? layer?.opacity ?? 1
            alphaValue = to
            if MMotion.canAnimate(self), let layer { MMotion.run(layer, "opacity", from: from, to: Float(to), duration: DT.Motion.slide, key: "luar.faint") }
        }
    }
    /// It goes past other rows, so it has paper of its own on the way.
    var travels = false { didSet { if travels != oldValue { layer?.zPosition = travels ? 3 : 0; needsDisplay = true } } }
    /// Its name a shade back: nothing goes on there.
    fileprivate var isCalm = false { didSet { if isCalm != oldValue { syncName() } } }
    /// Which one that is, so that an earlier one's end doesn't end it.
    var trip = 0
    /// It stands in the place of one that is gone.
    var isGap = false {
        didSet {
            guard isGap != oldValue else { return }
            if !isGap { isHidden = false; MMotion.appear(self); return }
            MMotion.disappear(self) { [weak self] in if let self, self.isGap { self.isHidden = true } }
        }
    }
    fileprivate var pressed: NSPoint?
    /// Further than this is a drag.
    static let slop: CGFloat = 6

    init(_ title: String) {
        super.init(title, action: nil)
        wantsLayer = true
        slotInset = Self.slot(folded: false)
        slotGap = SideList.Edge.gap
        isFocusable = false
        slip.alphaValue = 0
        addSubview(slip, positioned: .below, relativeTo: nil)
        addSubview(name)
        syncName()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// MRow's slot begins 8 in by itself.
    private static func slot(folded: Bool) -> CGFloat { middle(folded: folded) - SideList.Edge.drawing / 2 - DT.Space.s8 }
    fileprivate func foldChanged() {
        slotInset = Self.slot(folded: folded)
        Self.cover(name, shown: !folded)
        syncActs()
        needsLayout = true; needsDisplay = true
    }

    /// The words stand beside the lantern, folded too: they go with it until they are gone.
    fileprivate var wordsLeft: CGFloat { Self.middle(folded: folded) + SideList.Edge.words }
    fileprivate typealias Sizes = SideList.Sizes
    fileprivate var wideWidth: CGFloat = 0
    private func syncName() {
        let f = DT.font(.body, titleWeight), h = DT.line(f.pointSize), two = style == .double
        if !folded { wideWidth = bounds.width }
        let top = ((bounds.height - h - (two ? DT.Space.s16 : 0)) / 2).rounded(.down), right = wideWidth - DT.Space.s8
        let r = NSRect(x: wordsLeft, y: two ? top : ((bounds.height - h) / 2).rounded(), width: max(0, right - Self.words), height: h)
        if name.frame != r { name.frame = r }
        name.set(title, font: f, color: isDimmed ? DT.ink3 : isCalm ? DT.ink2 : DT.ink, tail: nameTail, room: max(0, (folded ? right : nameEnds) - Self.words))
    }
    /// Buttons come to the row's end or leave it. The words end before them at once: this used to wait for the row to be
    /// drawn, which it isn't when only its buttons change, and they lay on top of a long name.
    override func roomChanged() {
        super.roomChanged()
        syncName()
    }
    /// What is said in the row changes in one soft movement: words go where buttons come, and the ones that stay don't move.
    fileprivate func softly(_ change: () -> Void) {
        let was = name.room
        change()
        syncName()
        guard name.room != was else { return }
        let seen = !Self.foldsSoftly && MMotion.canAnimate(self)
        if seen { MMotion.crossfade(name, duration: DT.Motion.fast) }
        nameMoved(seen)
    }
    /// Its end is elsewhere now; `seen`: going there.
    fileprivate func nameMoved(_ seen: Bool) {}
    override func letGo(_ v: NSView) { MMotion.canAnimate(self) && !Self.foldsSoftly ? MMotion.fadeAway(v, duration: DT.Motion.fast) : v.removeFromSuperview() }
    /// Where the name ends as it is seen, from the row's edge.
    fileprivate var nameEnd: CGFloat { name.frame.minX + min(name.room, ceil(MType.line(title, DT.font(.body, titleWeight)).width)) }
    // Not only when the row is to be drawn: a window on another desktop never is, and its rows would keep their old names.
    override var title: String { didSet { if title != oldValue { syncName() } } }
    override var titleWeight: NSFont.Weight { didSet { if titleWeight != oldValue { syncName() } } }
    override var needsDisplay: Bool { didSet { if needsDisplay { syncName() } } }
    override func layout() {
        super.layout()
        if slip.frame != bounds { slip.frame = bounds }
        syncName()
    }
    override func selectionChanged() {
        super.selectionChanged()
        slip.alphaValue = onSlip ? 1 : 0
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); slip.alphaValue = onSlip ? 1 : 0 }

    /// It was folded or unfolded and has its new place; `old` is where it was, in the same coordinates. Everything on the row
    /// goes with its lantern, from the one middle line to the other; the slip from the shape it had to the one it has.
    func glide(from old: NSRect, over time: TimeInterval, key: String) {
        guard let layer else { return }
        let dy = old.midY - frame.midY, dx = old.minX + Self.middle(folded: !folded) - frame.minX - Self.middle(folded: folded)
        MMotion.shift(layer, to: NSPoint(x: dx, y: dy), over: time, key: key)
        guard isSelected else { return }
        for v in [slip as NSView, slipEdge].compactMap({ $0 }) {
            guard let l = v.layer else { continue }
            let dw = old.width - frame.width, dh = old.height - frame.height
            MMotion.shift(l, "bounds.size.width", by: dw, over: time, key: key)
            MMotion.shift(l, "bounds.size.height", by: dh, over: time, key: key)
            MMotion.shift(l, "position.x", by: old.minX - frame.minX - dx + l.anchorPoint.x * dw, over: time, key: key)
            MMotion.shift(l, "position.y", by: -dh / 2 + l.anchorPoint.y * dh, over: time, key: key)
        }
    }
    fileprivate func acts() -> NSView? { nil }
    fileprivate func atRest() -> NSView? { nil }
    /// Its buttons are there.
    var showsActs: Bool { accessories.first is SideActs }
    /// The name ends 60 before the row's inset while they are, as in the prototype: 8 of air before the first at any text size.
    override var accessoryAir: CGFloat {
        guard showsActs, let w = accessories.first?.intrinsicContentSize.width else { return super.accessoryAir }
        return max(DT.Space.s8, w > DT.Size.iconButtonInRow ? 60 + DT.Space.s8 - accessoryInset - w : 0)
    }
    override var nameTail: CGFloat { showsActs ? DT.Space.s16 : super.nameTail }

    /// The buttons are there while the pointer is on the row, its menu is open, or the keyboard is on it.
    fileprivate func syncActs() {
        let shows = !folded && !isNamed && (isHovered || holdsHover || cursor)
        if shows, made == nil { made = acts() }
        let want = folded || isNamed ? nil : shows ? made : atRest()
        guard accessories.first !== want || accessories.count != (want == nil ? 0 : 1) else { return }
        softly { accessoryInset = want is SideActs ? DT.Space.s4 : DT.Space.s8; accessories = want.map { [$0] } ?? [] }
        if let want, !Self.foldsSoftly, MMotion.canAnimate(self) { want.wantsLayer = true; MMotion.appear(want, duration: DT.Motion.fast) }
    }
    /// Its buttons, the same ones as long as they do the same: made anew each time, the one that was pressed or that a menu
    /// was opened from was gone, and its click with it.
    private var made: NSView?
    fileprivate func forgetActs() { made = nil }
    /// Its name is being written: the field has the buttons' place.
    var isNamed = false { didSet { if isNamed != oldValue { syncActs() } } }
    override func hoverChanged() { super.hoverChanged(); syncActs() }

    override func draw(_ dirtyRect: NSRect) {
        if travels { DT.desk.setFill(); bounds.fill() }
        if !washIsLayer, let w = stateWash() { MDraw.shape(bounds, radius: DT.Radius.control, fill: w.color) }
        if showsFocus { MRow.innerRing(bounds) }
    }
    /// Where the last click began. The second half of a double click on what is gone by now is meant for nobody else.
    private static weak var clicked: SideRow?
    override func mouseDown(with event: NSEvent) {
        if event.clickCount > 1, Self.clicked !== self { pressed = nil; return }
        Self.clicked = self
        if event.modifierFlags.contains(.control) { onMenu?(self, self, false); return }
        pressed = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
    }
    override func mouseDragged(with event: NSEvent) {
        if carries, let p = pressed {
            let q = convert(event.locationInWindow, from: nil)
            if hypot(q.x - p.x, q.y - p.y) > Self.slop { pressed = nil; isPressed = false; MTip.hide(); lifted(event); return }
        }
        super.mouseDragged(with: event)
    }
    override func mouseUp(with event: NSEvent) {
        if namedBy(event) { return }
        let was = pressed
        pressed = nil
        guard was != nil else { isPressed = false; return }
        super.mouseUp(with: event)
    }
    /// The end of a double click: its name is written now. Both clicks were for this one: after the first the list may have
    /// scrolled another row under the pointer.
    fileprivate func namedBy(_ event: NSEvent) -> Bool {
        guard event.clickCount == 2, pressed != nil, !folded, let onRename, bounds.contains(convert(event.locationInWindow, from: nil)) else { return false }
        pressed = nil; isPressed = false
        onRename(self)
        return true
    }
    /// Where the name is written while it is being changed.
    var fieldFrame: NSRect {
        let h = DT.Size.controlInRow
        return NSRect(x: Self.words - DT.Space.s8, y: style == .double ? DT.Space.s4 : ((bounds.height - h) / 2).rounded(), width: max(0, bounds.width - Self.words), height: h)
    }
    fileprivate func lifted(_ event: NSEvent) {}
    /// It can be carried away; else a hand that slips on it still presses it.
    fileprivate var carries: Bool { true }
    override func rightMouseDown(with event: NSEvent) { onMenu?(self, self, false) }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func accessibilityPerformShowMenu() -> Bool { onMenu?(self, self, false); return true }

    /// The middle of the drawing on what hangs from the pointer.
    static let chipMiddle: CGFloat = 12 + DT.Space.s8 + 10
    /// What hangs from the pointer: a slip of paper with the lantern or drawing and the name.
    func chip(_ face: NSImage?) -> NSImage {
        let f = DT.font(.body, .semibold), w = min(240, MType.width(title, f) + 20 + DT.Space.s8 + DT.Space.s8 + DT.Space.s12), h = DT.Size.row, room: CGFloat = 12
        let dark = effectiveAppearance
        return NSImage(size: NSSize(width: w + room * 2, height: h + room * 2), flipped: true) { _ in
            dark.performAsCurrentDrawingAppearance {
                let r = NSRect(x: room, y: room, width: w, height: h)
                MPaperPicture.draw(in: r.insetBy(dx: -room, dy: -room)) { c, scale in PaperSkin(fill: .pop, radius: DT.Radius.control, hair: .floating, drop: true).paint(in: r, c, scale: scale) }
                face?.draw(in: NSRect(x: r.minX + DT.Space.s8 + (20 - face!.size.width) / 2, y: r.midY - face!.size.height / 2, width: face!.size.width, height: face!.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                MDraw.words(self.title, in: NSRect(x: r.minX + DT.Space.s8 + 20 + DT.Space.s8, y: r.minY, width: w - 20 - DT.Space.s8 * 2 - DT.Space.s12, height: h), font: f, color: DT.ink)
            }
            return true
        }
    }
}

/// A row's name. It fades where its room ends.
@MainActor
private final class SideName: NSView {
    private var text = "", font = DT.font(.body), color = DT.ink, tail: CGFloat = 12
    /// How much of its width the words may take: they end there, before what stands at the row's end.
    private(set) var room: CGFloat = 0
    init() { super.init(frame: .zero); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    func set(_ t: String, font f: NSFont, color c: NSColor, tail k: CGFloat, room w: CGFloat) {
        guard t != text || f != font || c != color || k != tail || w != room else { return }
        (text, font, color, tail, room) = (t, f, c, k, w)
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) { MDraw.words(text, in: NSRect(x: 0, y: 0, width: min(room, bounds.width), height: bounds.height), font: font, color: color, overflow: .fade, tail: tail) }
    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { needsDisplay = true } }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

// MARK: - What hangs on a project's string

/// A session or a shell: it can be opened beside another, closed, named, and carried onto the work.
@MainActor
class SideHungRow: SideRow, NSDraggingSource {
    /// The session's or the shell's.
    var hungID: UUID? { nil }
    fileprivate var more = false, hangs = true
    /// The string it hangs on, and on to the next one.
    private let above = MLayerView(fill: DT.wire, radius: DT.Radius.pill(1)), below = MLayerView(fill: DT.wire, radius: DT.Radius.pill(1))
    /// What hangs there, and how much room the string leaves it from its middle.
    private let hung: NSView, air: CGFloat

    var onSplit: ((UUID) -> Void)?
    var onClose: ((UUID, NSView) -> Void)?
    var onDrag: ((_ began: Bool) -> Void)?

    fileprivate init(_ title: String, hung: NSView, air: CGFloat) {
        self.hung = hung; self.air = air
        super.init(title)
        hung.setAccessibilityElement(false)
        leading = .view(hung)
        for v in [above, below] { addSubview(v, positioned: .below, relativeTo: hung) }
        below.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    fileprivate func hang(_ on: Bool, more m: Bool, again: Bool) {
        guard more != m || hangs != on || !again else { return }
        more = m; hangs = on
        above.isHidden = !on
        MMotion.show(below, on && m, animated: again)
    }
    override func layout() {
        super.layout()
        // on the rail it bridges the step to the next cell
        let x = hung.frame.midX - 0.5, mid = (bounds.height / 2).rounded(), over = folded ? SideList.Rail.gap / 2 : 0
        above.frame = NSRect(x: x, y: -over, width: 1, height: max(0, mid - air + over))
        below.frame = NSRect(x: x, y: mid + air, width: 1, height: max(0, bounds.height - mid - air + over))
    }

    fileprivate var closeWords: String { "Close session" }
    override func acts() -> NSView? {
        let split = MIconButton("split", label: "Split right", size: .row) { [weak self] in if let id = self?.hungID { self?.onSplit?(id) } }
        split.toolTip = "Split right (⌥ click)"
        let close = MIconButton("close", label: closeWords, size: .row)
        close.toolTip = Commands.key(.close).map { "\(closeWords) (\($0))" } ?? closeWords
        close.onClick = { [weak self, weak close] in
            // a double click on the one before it, which has gone from under the pointer
            if let e = NSApp.currentEvent, e.type == .leftMouseUp, e.clickCount > 1 { return }
            if let self, let close, let id = self.hungID { self.onClose?(id, close) } }
        return SideActs([split, close])
    }

    override func mouseUp(with event: NSEvent) {
        if namedBy(event) { return }
        if event.modifierFlags.contains(.option), let id = hungID, pressed != nil { pressed = nil; isPressed = false; onSplit?(id); return }
        super.mouseUp(with: event)
    }

    // MARK: Dragged onto the work

    fileprivate func face(_ scale: CGFloat) -> CGImage? { (hung as? ArtView)?.still(scale: scale, appearance: effectiveAppearance) }
    override func lifted(_ event: NSEvent) {
        guard let id = hungID else { return }
        let item = NSPasteboardItem()
        item.setString(id.uuidString, forType: SessionDrag.type)
        let drag = NSDraggingItem(pasteboardWriter: item)
        let scale = window?.backingScaleFactor ?? 2
        let img = chip(face(scale).map { NSImage(cgImage: $0, size: NSSize(width: CGFloat($0.width) / scale, height: CGFloat($0.height) / scale)) })
        let p = convert(event.locationInWindow, from: nil)
        drag.setDraggingFrame(NSRect(x: p.x - 4, y: p.y - 6, width: img.size.width, height: img.size.height), contents: img)
        layer?.opacity = 0.35
        onDrag?(true)
        beginDraggingSession(with: [drag], event: event, source: self).animatesToStartingPositionsOnCancelOrFail = !MMotion.reduceMotion
        cancelPress()
        Hover.dragBegan(in: window)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { context == .withinApplication ? .move : [] }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        layer?.opacity = Float(alphaValue)
        Hover.stale()
        onDrag?(false)
    }
}

// MARK: - A session

@MainActor
final class SideSessionRow: SideHungRow {
    private(set) var session: SideSession?
    override var hungID: UUID? { session?.id }
    private let lantern: LanternView
    private let second = SideLine(frame: .zero)
    /// "Needs you" stands in the line for a few seconds after a question arrives.
    private var pillUntil = Date.distantPast

    static func state(_ f: SessionFace) -> LanternState {
        switch f.state {
        case .idle: return .idle
        case .working: return .working
        case .needs: return .needs
        case .stopped: return .stopped
        case .done: return .done
        case .seen: return .seen
        case .resting: return .resting
        }
    }

    init(_ s: SideSession) {
        lantern = LanternView(Self.state(s.face), size: DT.Size.lantern)
        super.init(s.face.title, hung: lantern, air: 9)
        style = .double
        subtitle = ""   // the second line is a view of its own; the name keeps its place above it
        accessoryTop = DT.Space.s4
        addSubview(second)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ s: SideSession, more: Bool, tag: String?, key: String, now: Date = Date()) {
        let was = session, again = was?.id == s.id
        self.key = key
        session = s
        if title != s.face.title { title = s.face.title }
        let weight: NSFont.Weight = s.unseen ? .semibold : .regular
        if titleWeight != weight { titleWeight = weight }
        hang(tag == nil, more: more, again: again)
        lantern.set(Self.state(s.face), animated: again)
        // It did something new: the light sways once.
        if again, let w = was?.face, w.beats != s.face.beats, w.state == .working { lantern.nudge() }
        if again, s.face.state == .needs, was?.face.state != .needs, tag == nil, s.unseen {
            pillUntil = now.addingTimeInterval(Self.pillStays)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.pillStays + 0.05) { [weak self] in MainActor.assumeIsolated { self?.syncLine(tag: nil) } }
        }
        syncLine(tag: tag, animated: again, now: now)
        accessibilityText = s.face.spoken(now: now)
    }
    static let pillStays: TimeInterval = 6
    #if DEBUG
    var secondForChecks: NSRect { layoutSubtreeIfNeeded(); return second.frame }
    #endif

    private func syncLine(tag: String?, animated: Bool = true, now: Date = Date()) {
        guard let s = session else { return }
        second.show(.init(tag: tag, pill: tag == nil && s.unseen && s.face.state == .needs && now < pillUntil, words: s.face.line, time: s.face.age(now: now),
                          helpers: s.face.subagents, strong: isSelected), animated: animated)
        syncTip()
    }
    private func syncTip() {
        guard let s = session else { return }
        toolTip = folded ? "\(s.face.title), \(s.face.line)" : s.face.subagents > 0 ? "\(s.face.subagents) subagent\(s.face.subagents == 1 ? "" : "s") at work" : nil
    }
    func restyle() { second.restyle(); needsLayout = true; needsDisplay = true }

    override func selectionChanged() { super.selectionChanged(); syncLine(tag: second.model.tag, animated: false) }
    override func foldChanged() {
        super.foldChanged()
        Self.cover(second, shown: !folded)
        syncTip()
    }

    // MARK: The row

    override func layout() {
        super.layout()
        let line = DT.line(DT.font(.body).pointSize), top = ((bounds.height - line - DT.Space.s16) / 2).rounded(.down) + line
        let f = NSRect(x: wordsLeft, y: top, width: max(0, wideWidth - Self.words - DT.Space.s8), height: DT.Space.s16)
        if second.frame != f { second.frame = f }
    }
}

// MARK: - A shell

/// One line, quieter than a session: a terminal in grey ink on the same string, and what runs in it.
@MainActor
final class SideShellRow: SideHungRow {
    private(set) var shell: SideShell?
    override var hungID: UUID? { shell?.id }
    private let sign = ArtIcon("terminal", size: 16, tint: DT.ink3)
    private lazy var end = MWords("", font: DT.font(.footnote), color: SideInk.quiet)

    init() { super.init("", hung: sign, air: 10) }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ s: SideShell, more: Bool, key: String) {
        let again = shell != nil
        self.key = key
        let was = shell
        shell = s
        if title != s.name {
            if again, MMotion.canAnimate(self) { fadeName() }
            title = s.name
        }
        let weight: NSFont.Weight = s.news ? .semibold : .regular
        if titleWeight != weight { titleWeight = weight }
        isDimmed = s.ended
        syncCalm()
        // in ink while something runs in it or it has news, as a session's lantern is
        let ink = s.news || s.runs ? DT.ink : DT.ink3
        if sign.tint != ink { sign.tint = ink }
        hang(true, more: more, again: again)
        if was?.end != s.end { end.text = s.end; end.color = SideInk.quiet; syncActs() }
        toolTip = s.command
        accessibilityText = s.spoken
    }
    /// Quiet while nothing goes on in it, but not the one you are in.
    private func syncCalm() { isCalm = shell.map { !$0.runs && !$0.news } == true && !isSelected }
    override func selectionChanged() { super.selectionChanged(); syncCalm() }
    override fileprivate var closeWords: String { "Close shell" }
    override func atRest() -> NSView? { shell?.end.isEmpty == false ? end : nil }
}

// MARK: - A project

@MainActor
final class SideProjectRow: SideRow {
    private(set) var project: SideProject?
    private(set) var isOpen = true
    private(set) var holds = SideEntry.Holds.none
    private let mark = MProjectMark("p-folder", size: .list)
    private let chevron = Chevron()
    private var small: NSView?
    var onToggle: ((String) -> Void)?
    var onNew: ((String) -> Void)?
    var onDrag: ((SideProjectRow, NSEvent) -> Void)?

    init() {
        super.init("")
        leading = .view(mark)
        titleWeight = .semibold
        chevron.onClick = { [weak self] in if let p = self?.project?.path { self?.onToggle?(p) } }
        addSubview(chevron)
        accessibilityRoleValue = .disclosureTriangle
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ p: SideProject, open: Bool, holds h: SideEntry.Holds, key: String) {
        let first = project == nil
        self.key = key
        if project != p {
            if project?.path != p.path || project?.name != p.name || project?.missing != p.missing { forgetActs() }
            project = p
            title = p.name
            if mark.drawing != p.drawing { mark.drawing = p.drawing }
            mark.project = p.path   // its own colour, when Settings has those on
            isDimmed = p.missing
            syncActs()
        }
        if holds != h || first { holds = h; small = nil; syncActs() }
        if isOpen != open || first { isOpen = open; small = nil; chevron.turn(open, animated: !first); syncActs() }
        // (its last session has gone: the arrow goes with it, not at once)
        if h == .none, !folded, !first { MMotion.show(chevron, false) } else { chevron.isHidden = h == .none || folded }
        syncTip()
        syncChevron()
    }

    /// Only what the row doesn't show already: a tip with the folder on every row lay over the session's name below it.
    private func syncTip() {
        guard let p = project else { return }
        var says: [String] = []
        if p.missing { says.append("The folder isn’t there any more: \(Fmt.shortPath(p.path))") }
        if p.quiet > 0 { says.append("\(p.quiet) more on the page") }
        toolTip = folded ? p.name : says.isEmpty ? nil : says.joined(separator: ", ")
    }
    private func syncChevron() {
        let shows = !folded && holds != .none && (isHovered || holdsHover || !isOpen || cursor)
        guard shows != chevron.shows else { return }
        softly { chevron.shows = shows }
        needsLayout = true
    }
    /// The arrow goes along with the name's end.
    override fileprivate func nameMoved(_ seen: Bool) {
        let was = chevron.frame.minX
        placeChevron()
        if seen, chevron.shows, !chevron.isHidden, let l = chevron.layer { trips += 1; MMotion.shift(l, "position.x", by: was - chevron.frame.minX, over: DT.Motion.slide, key: "side.arrow\(trips)") }
    }
    private var trips = 0
    private func placeChevron() { chevron.frame = NSRect(x: nameEnd, y: ((bounds.height - Chevron.room) / 2).rounded(), width: Chevron.room, height: Chevron.room) }
    /// A long name fades before it.
    override var nameEnds: CGFloat { super.nameEnds - (chevron.shows ? Chevron.room : 0) }
    override func hoverChanged() { super.hoverChanged(); syncChevron() }
    override func foldChanged() { super.foldChanged(); if folded || holds == .none { MMotion.show(chevron, false, animated: SideRow.foldsSoftly) } else { chevron.isHidden = false }; syncTip(); syncChevron() }
    override var cursor: Bool { didSet { syncChevron() } }

    override func layout() {
        super.layout()
        // right after the name
        placeChevron()
    }

    override func acts() -> NSView? {
        guard let p = project else { return nil }
        let more = MIconButton("more", label: "More for \(p.name)", size: .row)
        more.toolTip = "More"
        more.onClick = { [weak self, weak more] in if let self, let more { self.onMenu?(self, more, true) } }
        if p.missing { return SideActs([more]) }
        let new = MIconButton("plus", label: "New session in \(p.name)", size: .row) { [weak self] in self?.onNew?(p.path) }
        new.toolTip = "New session here"
        if onMenu == nil { return SideActs([new]) }
        return SideActs([more, new])
    }
    /// A small lantern when it is shut and holds something, a sign when something without a row broke.
    override func atRest() -> NSView? {
        if let small { return small }
        switch holds {
        case .broken: let s = MSign(.bad, size: DT.Size.lanternSmall); s.subject = "A server stopped"; small = s
        case .wants where !isOpen: small = LanternView(.needs, small: true)
        case .working where !isOpen: small = LanternView(.working, small: true)
        case .shell where !isOpen: small = ArtIcon("terminal", size: 12, tint: DT.ink2)
        default: small = nil
        }
        return small
    }

    override func lifted(_ event: NSEvent) { onDrag?(self, event) }
    var picture: NSImage { chip(project.map { ArtIcon($0.drawing, size: 20) }.flatMap { i in
        let s = window?.backingScaleFactor ?? 2
        return i.still(scale: s, appearance: effectiveAppearance).map { NSImage(cgImage: $0, size: NSSize(width: CGFloat($0.width) / s, height: CGFloat($0.height) / s)) }
    }) }

    override func accessibilityLabel() -> String? { title }
    override func accessibilityValue() -> Any? {
        var says: [String] = []
        if project?.pinned == true { says.append("pinned") }
        if project?.missing == true { says.append("folder not found") }
        switch holds {
        case .none: says.append("no sessions")
        case .wants: says.append("something needs you")
        case .working: says.append("Claude is working")
        case .shell: says.append("a shell is busy or has news")
        case .broken: says.append("a server stopped")
        case .quiet: break
        }
        if holds != .none { says.append(isOpen ? "open" : "closed") }
        return says.joined(separator: ", ")
    }
    override func isAccessibilityExpanded() -> Bool { isOpen && holds != .none }
    #if DEBUG
    /// The middle of its arrow, for films and checks.
    var arrowForChecks: NSPoint { layoutSubtreeIfNeeded(); return NSPoint(x: chevron.frame.midX, y: chevron.frame.midY) }
    #endif

    /// Points right; turns down when the project is open.
    private final class Chevron: MInteractiveView {
        static let room: CGFloat = 20
        private let icon = ArtIcon("chevron-right", size: 12, tint: DT.ink3)
        var shows = false {
            didSet {
                guard shows != oldValue else { return }
                shows ? MMotion.appear(self, duration: DT.Motion.fast) : nil
                alphaValue = shows ? 1 : 0
            }
        }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            isFocusable = false
            alphaValue = 0
            addSubview(icon)
            icon.setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { fatalError() }
        private var open = false
        func turn(_ on: Bool, animated: Bool) {
            guard on != open else { return }
            // from however far it is turned now, about its own middle
            let was = MMotion.turned(icon) + (open ? .pi / 2 : 0)
            open = on
            needsLayout = true
            layoutSubtreeIfNeeded()
            if animated { MMotion.turn(icon, from: was - (on ? .pi / 2 : 0), duration: DT.Motion.move) } else { icon.layer?.removeAnimation(forKey: "luar.turn") }
        }
        override func layout() {
            super.layout()
            icon.name = open ? "chevron-down" : "chevron-right"
            icon.frame = NSRect(x: 4, y: 4, width: 12, height: 12)
        }
        override func isAccessibilityElement() -> Bool { false }
    }
}

// MARK: - Over the list

/// "New session" and "Search": two rows over the list in its own columns, and the first cells of the rail after the switch.
/// The sidebar always shows where one is, by one thing that is lit: while Home is on the sheet that is New session. On a project's page it is the project, though ⌘N goes to its box. Search never is: it opens over what one sees.
@MainActor
final class SideStartRow: SideRow {
    private let command: Commands.ID
    /// Its drawing; a hint hangs from it.
    let mark: ArtIcon
    /// Its keys, at the end where the times stand, only while it is pointed at.
    private let keys = MWords("", font: DT.tabular(.footnote), color: SideInk.quiet)

    init(_ title: String, icon: String, _ command: Commands.ID) {
        self.command = command
        mark = ArtIcon(icon, size: 16)
        super.init(title)
        mark.setAccessibilityElement(false)
        leading = .view(mark)
        isFocusable = true
        keys.wantsLayer = true
        keys.alphaValue = 0
        keys.setAccessibilityElement(false)
        addSubview(keys)
        syncTip()
    }
    required init?(coder: NSCoder) { fatalError() }

    override fileprivate var carries: Bool { false }
    private func syncTip() { toolTip = folded ? title + (Commands.key(command).map { " (\($0))" } ?? "") : nil }
    override func foldChanged() {
        super.foldChanged()
        // among the buttons of the rail it is as quiet as they are
        syncInk()
        syncTip(); syncKey()
    }
    private func syncInk() {
        mark.tint = folded && !isSelected ? DT.ink2 : DT.ink
        keys.color = isSelected ? DT.ink2 : SideInk.quiet
    }
    override func selectionChanged() { super.selectionChanged(); syncInk() }
    override func hoverChanged() { super.hoverChanged(); syncKey() }
    private func syncKey() {
        let shows = !folded && (isHovered || holdsHover)
        guard shows != (keys.alphaValue == 1) else { return }
        if shows { keys.text = Commands.key(command) ?? ""; keys.font = DT.tabular(.footnote); syncInk(); needsLayout = true }
        let was = keys.layer.flatMap { MMotion.current($0, "opacity") }
        softly { keys.alphaValue = shows ? 1 : 0 }
        if MMotion.canAnimate(self), let l = keys.layer { MMotion.run(l, "opacity", from: was, to: Float(shows ? 1 : 0), duration: DT.Motion.fast, key: MMotion.opacityKey) }
    }
    /// A name in large letters ends before them.
    override var nameEnds: CGFloat { super.nameEnds - (keys.alphaValue == 1 ? keys.intrinsicContentSize.width + DT.Space.s8 : 0) }
    override func layout() {
        super.layout()
        let z = keys.intrinsicContentSize
        keys.frame = NSRect(x: bounds.width - SideList.Edge.inRow - z.width, y: ((bounds.height - z.height) / 2).rounded(), width: z.width, height: z.height)
    }

    override func accessibilityHelp() -> String? { Commands.key(command) ?? super.accessibilityHelp() }
    override func accessibilityPerformShowMenu() -> Bool { false }
}

// MARK: - Between the rows

/// "Projects", "Needs you 3": a heading, with buttons that are pale until you point at it.
@MainActor
final class SideHeading: NSView, MHoverAware, MOpener {
    let label: MSectionHeader
    /// A menu of one of its buttons is open.
    var menuIsOpen = false { didSet { sync() } }
    var litForParts: Bool { true }
    /// The sidebar is a rail: it isn't seen, and stands as far to the right as the drawings do there.
    var folded = false { didSet { if folded != oldValue { needsLayout = true; if !others.isEmpty { sync() } } } }
    private var inside = false { didSet { sync() } }
    /// Buttons that belong to it and don't lie in it, because they stand on the rail too: as pale as its own.
    var others: [NSView] = [] { didSet { sync() } }
    /// A button that lies over it doesn't take the pointer from it.
    var hoverZone: NSRect? { others.isEmpty ? nil : bounds }

    init(_ title: String, mark: String? = nil, acts: SideActs? = nil) {
        label = MSectionHeader(title, accessory: acts)
        label.tone = SideInk.quiet
        label.mark = mark
        super.init(frame: .zero)
        acts?.wantsLayer = true
        addSubview(label)
        sync()
    }
    /// Its buttons, when they come to it from another heading or go to one.
    func set(acts: SideActs?) {
        if let old = label.accessory { MMotion.fadeAway(old) }
        label.accessory = acts
        acts?.wantsLayer = true
        sync()
        guard let acts, MMotion.canAnimate(self), let l = acts.layer else { return }
        MMotion.run(l, "opacity", from: 0, to: l.opacity, duration: DT.Motion.slide, key: "luar.faint", after: DT.Motion.quick)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    private func sync() {
        for a in [label.accessory].compactMap({ $0 }) + others {
            let to: CGFloat = inside || menuIsOpen || folded && a !== label.accessory ? 1 : 0.55, from = a.layer?.presentation()?.opacity ?? Float(a.alphaValue)
            guard a === label.accessory || a.alphaValue != to else { continue }
            a.alphaValue = to
            if MMotion.canAnimate(a), let l = a.layer { MMotion.run(l, "opacity", from: from, to: Float(to), duration: SideRow.foldsSoftly ? DT.Motion.fold : DT.Motion.fast, key: "luar.faint") }
        }
    }
    /// The words begin where the drawings under them do (MSectionHeader's own stand 8 in).
    override func layout() {
        super.layout()
        let x = SideList.Edge.inRow - DT.Space.s8 + (folded ? SideList.Edge.toRail : 0)
        label.frame = NSRect(x: x, y: 0, width: bounds.width - SideList.Edge.inRow + DT.Space.s8, height: bounds.height)
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { inside = p != nil }
}
