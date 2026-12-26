import AppKit

// What stands around a terminal in the new window: the header with the session's lantern on its cord, and the status bar.

/// A pane's fixed measures. Every pane has them from the start and whatever comes and goes lies over the terminal:
/// changing one of these makes every terminal reflow.
enum PaneMeasure {
    /// The session's header, and the side panel's head beside it, so the two line up.
    static let head: CGFloat = 58
    static let status: CGFloat = 28
    /// Between the pane's sides and the terminal's text.
    static let side: CGFloat = DT.Space.s16
    /// Between the header and the first line, the last line and the status bar.
    static let top: CGFloat = DT.Space.s4, bottom: CGFloat = DT.Space.s8
}

/// How much of a pane's header and status bar fits: the same steps as the prototype's (app.css, `@container pane`).
struct PaneWidth: Equatable {
    let review, split, branch: Bool
    let toPush, accountName, counts, context: Bool
    init(_ w: CGFloat) {
        review = w > 560; split = w > 470; branch = w > 420
        toPush = w > 700; accountName = w > 760; counts = w > 540; context = w > 470
    }
}

/// A word or two you can click: the project and the branch in the header, the edited files, what waits to be pushed.
/// Quiet, ink under the pointer.
@MainActor final class PaneWord: MInteractiveView {
    var text: String { didSet { if text != oldValue { accessibilityText = text; invalidateIntrinsicContentSize(); needsDisplay = true } } }
    var icon: String? { didSet { needsDisplay = true } }
    /// Lines after the word, as in the status bar.
    var lines: (added: Int, removed: Int)? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var ink = DT.ink3 { didSet { needsDisplay = true } }
    private var font: NSFont { DT.tabular(.footnote) }

    init(_ text: String = "", icon: String? = nil, action: (() -> Void)? = nil) {
        self.text = text; self.icon = icon
        super.init(frame: .zero)
        onClick = action
        accessibilityText = text
    }
    required init?(coder: NSCoder) { fatalError() }
    private var lead: CGFloat { icon == nil ? 0 : 16 + DT.Space.s4 }
    override var intrinsicContentSize: NSSize {
        var w = lead + ceil(MType.line(text, font).width)
        if let l = lines, l.added + l.removed > 0 { w += DT.Space.s6 + MChangeCount.width(l.added, l.removed) }
        return NSSize(width: w, height: 18)
    }
    override var focusRadius: CGFloat? { DT.Radius.tile }
    override func draw(_ dirtyRect: NSRect) {
        let c = isHovered || isPressed ? DT.ink : ink
        if let icon { MDraw.icon(icon, size: 16, color: c, in: NSRect(x: 0, y: 0, width: 16, height: bounds.height)) }
        let used = MDraw.words(text, in: NSRect(x: lead, y: 0, width: bounds.width - lead, height: bounds.height), font: font, color: c)
        if let l = lines, l.added + l.removed > 0 {
            let x = lead + ceil(used) + DT.Space.s6
            MChangeCount.paint(l.added, l.removed, in: NSRect(x: x, y: 0, width: bounds.width - x, height: bounds.height))
        }
    }
}

// MARK: - Header

/// The session's name over its terminal, with its lantern hung from the paper's edge. Three voices: the pane you are in, in
/// ink; another one, quieter, with its tools only under the pointer; one that wants you, warm all over wherever you are.
@MainActor final class PaneHead: NSView, MGrounded {
    var ground: Ground? { .paper }
    /// What the header itself needs beyond the session.
    struct Place: Equatable {
        /// The keyboard is in this pane. With one pane it always is.
        var focused = true
        var many = false
        /// The sidebar is folded and this is the first pane: the way back stands here.
        var unfold = false
        var panelOpen = false
        /// Which of the paper's round corners are this header's.
        var left = true, right = true
        /// At the window's top edge: its empty parts move the window.
        var top = true
    }

    enum Tool: String { case unfold, review, split, more, panel, close }
    var onTool: ((Tool, NSView) -> Void)?
    var onProject: (() -> Void)?
    var onBranch: (() -> Void)?
    var onRename: ((String) -> Void)?
    /// The rename field is gone: the keyboard goes back to the terminal.
    var onRenameEnded: (() -> Void)?

    private(set) var facts = PaneFacts()
    private(set) var place = Place()
    private var lantern: LanternView?
    /// A shell is not a lantern: its own mark stands in that place, without a cord.
    private var mark: ArtIcon?
    private let who = Flipped()
    private let title = MWords("", font: DT.font(.headline, .semibold))
    private let project = PaneWord(), branch = PaneWord(icon: "branch")
    private let tools = Tools()
    private lazy var unfold = tool(.unfold, "sidebar", "Unfold sidebar", .sidebar)
    private lazy var review = tool(.review, "diff", "Review changes", .pageChanges)
    private lazy var split = tool(.split, "split", "Split right", .splitRight)
    private lazy var more = tool(.more, "more", "More", nil)
    private lazy var panel = tool(.panel, "panel", "Show side panel", .panel)
    private lazy var close = tool(.close, "close", "Close pane", .closePane)
    private var field: RenameField?
    private var shown: UUID?
    var pointerInside = false { didSet { if pointerInside != oldValue { showTools(animated: true) } } }

    /// The lantern hangs here: 30 wide, its top this far under the paper's edge.
    static let lantern: CGFloat = 30, cord: CGFloat = 21.5
    static let shell: CGFloat = 28

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        title.overflow = .fade
        project.onClick = { [weak self] in self?.onProject?() }
        branch.onClick = { [weak self] in self?.onBranch?() }
        branch.toolTip = "Copy branch name"
        for v in [title, project, branch] as [NSView] { who.addSubview(v) }
        addSubview(who)
        addSubview(unfold)
        addSubview(tools)
        for b in [review, split, more, panel, close] { tools.addSubview(b) }
        tools.setAccessibilityElement(true)
        tools.setAccessibilityRole(.toolbar)
        tools.setAccessibilityLabel("Session")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func tool(_ t: Tool, _ icon: String, _ name: String, _ c: Commands.ID?) -> MIconButton {
        let b = MIconButton(icon, label: name + (c.flatMap { Commands.key($0) }.map { " (\($0))" } ?? ""))
        b.onClick = { [weak self, weak b] in if let self, let b { self.onTool?(t, b) } }
        if t == .split { b.opensMenu = true }
        b.setAccessibilityIdentifier("pane." + t.rawValue)
        return b
    }
    func button(_ t: Tool) -> NSView {
        let b: NSView = switch t { case .unfold: unfold; case .review: review; case .split: split; case .more: more; case .panel: panel; case .close: close }
        // What has no room here is in the menu, so questions about it open there.
        return b.isHidden ? more : b
    }

    var quiet: Bool { place.many && !place.focused && !facts.wantsYou }
    private var floats: Bool { place.many && !place.focused }

    func show(_ f: PaneFacts, _ p: Place, from way: CGFloat = 0) {
        let was = facts, moved = shown != nil && shown != f.id, first = shown == nil
        guard first || f != was || p != place else { return }
        if moved { endRename(keep: true) }
        if !first, !moved, p.unfold != place.unfold, MMotion.canAnimate(self), !MMotion.reduceMotion {
            stood = who.frame.minX
            // (the sheet glides in this same turn, or not at all)
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.stood = nil } }
        }
        facts = f; place = p; shown = f.id
        mark(moved: moved || first)
        if was.title != f.title, !moved, !first { MMotion.crossfade(title) }
        title.text = f.title
        title.color = quiet ? DT.ink2 : DT.ink
        title.font = DT.font(.headline, quiet ? .medium : .semibold)
        project.text = f.project
        project.toolTip = "Open the project" + (f.branch.map { ". This is on \($0)" } ?? "")
        branch.text = f.branch ?? ""
        let ink = f.wantsYou ? DT.ink2 : DT.ink3
        project.ink = ink; branch.ink = ink
        setAccessibilityLabel([f.title, f.project, f.branch, f.isShell ? "Shell" : f.lantern.words].compactMap { $0 }.joined(separator: ", "))
        needsLayout = true
        needsDisplay = true
        // A small step in the direction you went; the terminal never moves.
        if moved, way != 0 { MMotion.arriveFrom(who, dy: way * DT.Space.s6, duration: DT.Motion.quick) }
    }

    private func mark(moved: Bool) {
        if facts.isShell {
            lantern?.removeFromSuperview(); lantern = nil
            if mark == nil { let m = ArtIcon("terminal", size: Self.shell, tint: DT.ink); addSubview(m); mark = m; needsLayout = true }
            return
        }
        mark?.removeFromSuperview(); mark = nil
        if let l = lantern {
            if l.state != facts.lantern { l.set(facts.lantern, animated: !moved) } else if !moved, facts.beats > lastBeats { l.nudge() }
        } else {
            let l = LanternView(facts.lantern, size: Self.lantern, cord: Self.cord)
            l.setAccessibilityElement(false)
            addSubview(l)
            lantern = l
        }
        lastBeats = facts.beats
    }
    private var lastBeats = 0

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true; needsDisplay = true }

    override func layout() {
        super.layout()
        let w = bounds.width, fits = PaneWidth(w), b = DT.Size.iconButton, mid = PaneMeasure.head / 2
        unfold.isHidden = !place.unfold && !unfolds
        var x = PaneMeasure.side
        if place.unfold { unfold.frame = NSRect(x: x, y: (mid - b / 2).rounded(), width: b, height: b); x += b + DT.Space.s12 }
        lantern?.frame = NSRect(x: x, y: 0, width: Self.lantern, height: Self.lantern + Self.cord)
        // Halfway between the two lines beside it.
        mark?.frame = NSRect(x: x + (Self.lantern - Self.shell) / 2, y: 30 - Self.shell / 2, width: Self.shell, height: Self.shell)
        x += Self.lantern + DT.Space.s12

        review.isHidden = !(fits.review && !facts.files.isEmpty)
        split.isHidden = !fits.split
        panel.isHidden = place.panelOpen || !place.focused
        close.isHidden = !place.many
        let on = [review, split, more, panel, close].filter { !$0.isHidden }
        let lead = floats ? DT.Space.s24 : 0, tw = lead + CGFloat(on.count) * b + CGFloat(max(0, on.count - 1)) * DT.Space.s2 + PaneMeasure.side
        tools.lead = lead
        tools.ground = facts.wantsYou ? DT.needsSoft : DT.sheet
        tools.corner = place.right && place.top ? DT.Radius.sheet : 0
        tools.frame = NSRect(x: w - tw, y: 0, width: tw, height: PaneMeasure.head)
        for (i, v) in on.enumerated() { v.frame = NSRect(x: lead + CGFloat(i) * (b + DT.Space.s2), y: (mid - b / 2).rounded(), width: b, height: b) }
        // A pane you are not in gives its name the whole width; its tools come over the name's end.
        let right = floats ? w - PaneMeasure.side : w - tw - DT.Space.s12
        who.frame = NSRect(x: x, y: 0, width: max(0, right - x), height: PaneMeasure.head)
        title.frame = NSRect(x: 0, y: 10, width: who.bounds.width, height: 20)
        title.toolTip = !fits.branch ? facts.title + (facts.branch.map { ", on \($0)" } ?? "") : title.intrinsicContentSize.width > who.bounds.width ? facts.title : nil
        field?.frame = NSRect(x: 0, y: 10, width: who.bounds.width, height: 20)
        let room = who.bounds.width, pw = min(project.intrinsicContentSize.width, room)
        project.frame = NSRect(x: 0, y: 30, width: pw, height: 18)
        let left = room - pw - DT.Space.s8
        branch.isHidden = !(fits.branch && facts.branch != nil && left > 48)
        branch.frame = NSRect(x: pw + DT.Space.s8, y: 30, width: min(branch.intrinsicContentSize.width, max(0, left)), height: 18)
        showTools(animated: false)
    }

    private func showTools(animated: Bool) {
        let on = !floats || pointerInside
        for case let b as MIconButton in tools.subviews { b.isFocusable = !floats }
        guard tools.alphaValue != (on ? 1 : 0) else { return }
        if animated, MMotion.canAnimate(tools), let l = tools.layer {
            MMotion.run(l, "opacity", from: MMotion.current(l, "opacity") ?? l.opacity, to: on ? 1 : 0, duration: DT.Motion.quick, curve: DT.Motion.standard)
        }
        tools.alphaValue = on ? 1 : 0
    }

    /// The warm ground of a session that wants you: a layer, so that it can follow the pane's edge.
    private let band = CALayer()
    private func syncBand() {
        guard let layer, MOverlayPaint.usesLayers(window) else { band.isHidden = true; return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if band.superlayer == nil { layer.insertSublayer(band, at: 0) }
        band.isHidden = !facts.wantsYou
        if facts.wantsYou {
            band.backgroundColor = MOverlayPaint.cg(DT.needsSoft, for: self)
            band.frame = bounds
            var c: CACornerMask = []
            let up = layer.contentsAreFlipped()
            if place.top, place.left { c.insert(up ? .layerMinXMinYCorner : .layerMinXMaxYCorner) }
            if place.top, place.right { c.insert(up ? .layerMaxXMinYCorner : .layerMaxXMaxYCorner) }
            band.cornerRadius = c.isEmpty ? 0 : DT.Radius.sheet
            band.cornerCurve = .continuous
            band.maskedCorners = c
        }
        CATransaction.commit()
    }
    override func viewWillDraw() { super.viewWillDraw(); syncBand() }

    /// The button is on its way back to the sidebar.
    private var unfolds = false
    /// Where the name began before the way back to the sidebar came or went beside it.
    private var stood: CGFloat?

    /// `dw` wider a moment ago: the tools and the ground come along with the pane's right edge. The lantern and the name make
    /// room for the button that unfolds the sidebar, or take its room, on the way.
    func glide(_ dw: CGFloat, riding: CGFloat = 0, over time: TimeInterval, key: String) {
        layoutSubtreeIfNeeded()
        syncBand()
        if let x = stood {
            stood = nil
            for v in [lantern, mark, who] as [NSView?] { if let l = v?.layer { MMotion.shift(l, "position.x", by: x - who.frame.minX, over: time, key: key) } }
            if StageCorner.trip != nil {
                unfold.isHidden = false; unfolds = true
                StageCorner.travel(unfold, riding: riding, sheet: riding, over: time, key: key) { [weak self] in if let self { self.unfolds = false; self.unfold.isHidden = !self.place.unfold } }
            } else if place.unfold { unfold.isHidden = true; MMotion.showAfter(unfold) }
        }
        if let l = tools.layer { MMotion.shift(l, "position.x", by: dw, over: time, key: key) }
        MMotion.shift(band, "bounds.size.width", by: dw, over: time, key: key)
        MMotion.shift(band, "position.x", by: dw * band.anchorPoint.x, over: time, key: key)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard facts.wantsYou, !MOverlayPaint.usesLayers(window) else { return }
        var c: MDraw.Corners = []
        if place.top, place.left { c.insert(.minXMinY) }
        if place.top, place.right { c.insert(.maxXMinY) }
        DT.needsSoft.setFill()
        MDraw.path(bounds, radius: DT.Radius.sheet, corners: c).fill()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    // Its empty parts move the window, as a title bar does; a double click does what the Mac is set to.
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === tools || v === who || v === title || v is ArtView ? self : v
    }
    override func mouseDown(with event: NSEvent) {
        guard place.top, let w = window else { return }
        if event.clickCount == 2 { w.performZoom(nil) } else { w.performDrag(with: event) }
    }

    // MARK: Renaming

    /// The title turns into a field where it stands. Return or a click elsewhere keeps it, esc doesn't.
    func beginRename() {
        guard field == nil, let window else { return }
        let f = RenameField(facts.title)
        f.done = { [weak self] keep in self?.endRename(keep: keep) }
        who.addSubview(f)
        field = f
        title.isHidden = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        window.makeFirstResponder(f)
        f.currentEditor()?.selectAll(nil)
    }
    var isRenaming: Bool { field != nil }
    private func endRename(keep: Bool) {
        guard let f = field else { return }
        field = nil   // first: taking it away ends its editing, which calls here again
        let name = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), hadKeyboard = f.currentEditor() != nil
        f.removeFromSuperview()
        title.isHidden = false
        if keep, !name.isEmpty, name != facts.title { title.text = name; onRename?(name) }
        if hadKeyboard || window?.firstResponder === window { onRenameEnded?() }
    }

    private final class RenameField: NSTextField, NSTextFieldDelegate {
        var done: ((Bool) -> Void)?
        init(_ text: String) {
            super.init(frame: .zero)
            stringValue = text
            font = DT.font(.headline, .semibold)
            textColor = DT.ink
            isBordered = false; drawsBackground = false; focusRingType = .none
            contentType = .URL
            cell?.isScrollable = true; cell?.wraps = false
            delegate = self
            setAccessibilityLabel("Session name")
        }
        required init?(coder: NSCoder) { fatalError() }
        // NSTextField keeps 2 pt of its own at each side: the letters stay where the title's were.
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(NSSize(width: s.width + 4, height: s.height)) }
        override func setFrameOrigin(_ p: NSPoint) { super.setFrameOrigin(NSPoint(x: p.x - 2, y: p.y)) }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
            if s == #selector(insertNewline(_:)) { done?(true); return true }
            if s == #selector(cancelOperation(_:)) { done?(false); return true }
            return false
        }
        func controlTextDidEndEditing(_ n: Notification) { done?(true) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
    }

    private final class Flipped: NSView { override var isFlipped: Bool { true } }

    /// The buttons. Over a name they bring their own ground, which comes up out of nothing over the first 24.
    private final class Tools: NSView {
        var lead: CGFloat = 0 { didSet { if lead != oldValue { needsDisplay = true } } }
        var corner: CGFloat = 0
        var ground = DT.sheet { didSet { needsDisplay = true } }
        override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsDisplay = true }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
        override func hitTest(_ point: NSPoint) -> NSView? { alphaValue == 0 ? nil : super.hitTest(point) }
        override func draw(_ dirtyRect: NSRect) {
            guard lead > 0 else { return }
            NSGraphicsContext.saveGraphicsState()
            if corner > 0 { MDraw.path(bounds, radius: corner, corners: [.maxXMinY]).addClip() }
            DT.rising(ground)?.draw(in: NSRect(x: 0, y: 0, width: lead, height: bounds.height), angle: 0)
            ground.setFill()
            NSRect(x: lead, y: 0, width: bounds.width - lead, height: bounds.height).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

// MARK: - Status bar

/// One line under the terminal: how things stand in the app's own voice, what was edited, what waits to be pushed, how
/// much Claude can still keep in mind, whose account it is.
@MainActor final class PaneStatus: NSView, MGrounded, MTipSide {
    /// Under it is the window's edge, or another pane's header.
    var tipSide: TipSide { .above }
    var ground: Ground? { .paper }
    var onEdited: (() -> Void)?
    var onReview: (() -> Void)?
    var onPush: (() -> Void)?
    var onAccount: ((NSView) -> Void)?

    private(set) var facts = PaneFacts()
    /// The panel beside it already says context and account.
    private var besidePanel = false
    private let voice = MWords("", font: DT.voice(), color: DT.ink2)
    let edited = PaneWord()
    private lazy var review = MLink("Review", font: DT.font(.footnote)) { [weak self] in self?.onReview?() }
    private let push = PaneWord()
    private let context = MWords("", font: DT.tabular(.footnote), color: DT.ink3)
    private let account = PaneAccount()

    override init(frame: NSRect) {
        super.init(frame: frame)
        edited.onClick = { [weak self] in self?.onEdited?() }
        push.onClick = { [weak self] in self?.onPush?() }
        account.opensMenu = true
        account.onClick = { [weak self] in if let self { self.onAccount?(self.account) } }
        context.toolTip = "How much Claude can still keep in mind"
        for v in [voice, edited, review, push, context, account] as [NSView] { addSubview(v) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Status")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ f: PaneFacts, besidePanel b: Bool, now: Date = Date()) {
        let same = f == facts && b == besidePanel
        facts = f; besidePanel = b
        say(now)
        if same { return }
        voice.color = f.wantsYou ? DT.needs : DT.ink2
        let n = f.files.count
        edited.text = "Edited \(n) file\(n == 1 ? "" : "s")"
        edited.toolTip = "Show the files"
        push.text = "\(f.ahead) commit\(f.ahead == 1 ? "" : "s") to push"
        push.toolTip = "Push"
        context.text = f.contextLeft.map { "\(Int(($0 * 100).rounded()))% context left" } ?? ""
        account.face = f.account
        needsLayout = true
    }
    /// The sentence, with its clock.
    func say(_ now: Date = Date()) {
        var words = facts.voice
        if let c = facts.clock {
            let s = max(0, Int(now.timeIntervalSince(c)))
            func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
            words += " " + (s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m \(two(s % 60))s" : "\(s / 3600)h \(s % 3600 / 60)m")
        }
        guard voice.text != words else { return }
        let was = voice.text.count
        voice.text = words
        // Digits are all one width, so a second that passes moves nothing.
        if was != words.count { needsLayout = true }
    }

    func glide(_ dw: CGFloat, over time: TimeInterval, key: String) {
        layoutSubtreeIfNeeded()
        for v in [context, account] as [NSView] where !v.isHidden { if let l = v.layer { MMotion.shift(l, "position.x", by: dw, over: time, key: key) } }
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        let fits = PaneWidth(bounds.width), h = PaneMeasure.status - DT.Space.s2, gap = PaneMeasure.side
        func put(_ v: NSView, _ x: CGFloat, _ w: CGFloat) {
            let k = min(h, v.intrinsicContentSize.height)
            v.frame = NSRect(x: x, y: ((h - k) / 2).rounded(), width: w, height: k)
        }
        // From the right: what stays when the sentence is long. In the narrowest pane the account is still there, as its ring.
        var right = bounds.width - gap
        let face = facts.account != nil && !besidePanel
        account.isHidden = !face
        if face {
            account.named = fits.accountName
            let w = account.intrinsicContentSize.width
            put(account, right - w, w)
            right -= w + gap
        }
        let room = facts.contextLeft != nil && fits.context && !besidePanel
        context.isHidden = !room
        if room { let w = context.intrinsicContentSize.width; put(context, right - w, w); right -= w + gap }

        edited.isHidden = facts.files.isEmpty
        review.isHidden = edited.isHidden || !fits.counts
        push.isHidden = facts.ahead == 0 || !fits.toPush
        let lines: (Int, Int)? = fits.counts && facts.counted ? (facts.added, facts.removed) : nil
        if edited.lines?.added != lines?.0 || edited.lines?.removed != lines?.1 { edited.lines = lines }
        var x = gap
        let said = min(voice.intrinsicContentSize.width, max(0, right - x))
        put(voice, x, said)
        x += said + gap
        if !edited.isHidden {
            let w = edited.intrinsicContentSize.width
            edited.isHidden = x + w > right
            put(edited, x, w)
            x += w + DT.Space.s8
            if !review.isHidden { let w = review.intrinsicContentSize.width; review.isHidden = x + w > right; put(review, x, w); x += w + gap } else { x += gap - DT.Space.s8 }
        }
        if !push.isHidden { let w = push.intrinsicContentSize.width; push.isHidden = x + w > right; put(push, x, w) }
    }
}

/// The account's ring with its crest, and its name where there is room.
@MainActor final class PaneAccount: MInteractiveView {
    var face: PaneFacts.Face? { didSet { if face != oldValue { accessibilityText = face?.says; toolTip = face?.says; invalidateIntrinsicContentSize(); needsDisplay = true } } }
    var named = false { didSet { if named != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    override var intrinsicContentSize: NSSize {
        let name = named ? DT.Space.s6 + ceil(MType.line(face?.name ?? "", DT.font(.footnote)).width) : 0
        return NSSize(width: DT.Size.avatar + name, height: DT.Size.avatar)
    }
    override var focusRadius: CGFloat? { DT.Radius.tile }
    override func draw(_ dirtyRect: NSRect) {
        guard let face else { return }
        Self.paint(face, in: NSRect(x: 0, y: 0, width: DT.Size.avatar, height: DT.Size.avatar))
        guard named else { return }
        let x = DT.Size.avatar + DT.Space.s6
        MDraw.words(face.name, in: NSRect(x: x, y: 0, width: bounds.width - x, height: bounds.height), font: DT.font(.footnote), color: isHovered ? DT.ink : DT.ink3)
    }
    /// Into a flipped view.
    static func paint(_ f: PaneFacts.Face, in r: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        let dark = NSAppearance.currentDrawing().isDarkArt, p = ArtColours.of(dark: dark)
        if let used = f.used { AccountRing.paint(f.crest, in: r, used: used, tight: f.tight, standing: f.standing, p, dark: dark, c) }
        else if f.standing == .loggedOut || f.standing == .out { AccountRing.paint(f.crest, in: r, used: 1, standing: f.standing, p, dark: dark, c) }
        else { Crest.paint(f.crest, in: r.insetBy(dx: 2, dy: 2), tint: p.ink, c) }
    }
}
