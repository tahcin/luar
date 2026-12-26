import AppKit

/// Warp-style block chrome over a terminal (spec 4): a hairline between commands, a status tick
/// (green ok / red failed) in the left gutter, a sticky header naming the command whose output fills
/// the top of the view, and on hover a small toolbar (copy command, copy output, rerun).
///
/// Placement: a sibling above the core's view, with the same frame, except extended `gutter` points to
/// the left so the tick sits beside the text instead of over it (the card's left inset is 16).
///
/// Cost (spec 6a, 9b.6): on screen nothing here has a full-size backing store. Hairlines, ticks and the
/// hover wash are plain CALayers (frame + background colour, composited by the GPU); only the sticky
/// header strip and the hover toolbar draw text, each in a small view of its own size. A switch or a
/// scroll moves a few layers instead of re-rasterising a terminal-sized bitmap (5.6 ms per redraw in
/// the switch bench). Off-screen renders (`cacheDisplay`, see MOverlayPaint) draw the same picture in
/// draw(_:). Updated only when what it shows changes: blocks change, the view scrolls so a separator,
/// tick or header moves, the hovered block changes, or the appearance flips. No timers, no animation, no blur. While a long command streams with its prompt scrolled away the
/// picture doesn't change, so nothing is redrawn. Mouse events go straight through to the terminal
/// except over the toolbar's buttons (hitTest), and drawing it never touches the terminal's layers.
///
/// The new look (STANDARD.md: no stripes at a side) says less: a command that went well leaves nothing, one that failed has
/// a small sign in the gutter beside its own line, and the block under the pointer gets a row's wash with its actions at
/// the right (`BlockActions`), icon buttons like any row's. The blocks, what they copy and rerun, are the same.
@MainActor
final class CommandBlocksOverlay: NSView, CommandBlockObserver, MHoverAware {
    enum Button: Int, CaseIterable { case copyCommand, copyOutput, rerun }

    /// The core whose blocks to draw. Set when its view is shown, nil when it is detached.
    weak var core: TerminalCore? {
        didSet {
            guard core !== oldValue else { return }
            if let old = oldValue, old.blockObserver === self { old.blockObserver = nil }
            core?.blockObserver = self
            erased = []
            promptChecked = [:]
            hoveredID = nil
            copied = nil
            refresh(force: true)
        }
    }
    /// Points the overlay reaches left of the grid. The tick is drawn in this strip.
    var gutter: CGFloat = 0 {
        didSet { if gutter != oldValue { refresh(force: true) } }
    }
    /// Where Copy goes. Tests use a private pasteboard so the user's clipboard is left alone.
    var pasteboard: NSPasteboard = .general

    private(set) var hoveredID: Int?
    private var viewport: BlockViewport?
    private var blocks: [CommandBlock] = []
    private var scene = Scene()
    private var copied: (block: Int, button: Button)?
    private var pressed: Button?
    /// The toolbar button under the pointer: hover wash on the button, the only clickable part.
    private var hoveredButton: Button?

    /// Layer-mode parts (see the type comment). Hidden while drawing with draw(_:).
    private let chrome = LayerHost()
    private lazy var headerView = Strip { [unowned self] in if let h = self.scene.header { self.drawHeader(h, hair: self.hairline) } }
    private lazy var toolbarView = Strip { [unowned self] in if let tb = self.scene.toolbar { self.drawToolbar(tb) } }
    private var hoverLayer: CALayer?
    private var separatorLayers: [CALayer] = []
    private var tickLayers: [CALayer] = []
    /// What the strips last drew, so a scroll that only moves hairlines doesn't redraw text.
    private var drawnHeader: Header?
    private var drawnToolbar: ToolbarKey?
    private var renderedLayered: Bool?
    /// The new look's parts.
    private var signs: [MSign] = []
    private lazy var actions: BlockActions = {
        let a = BlockActions()
        a.onPick = { [weak self] b in if let self, let id = self.scene.toolbar?.blockID { self.perform(b, blockID: id) } }
        a.isHidden = true
        addSubview(a)
        return a
    }()
    /// cacheDisplay is in progress: draw everything in draw(_:).
    private var snapshotting = false

    private struct ToolbarKey: Equatable {
        var toolbar: Toolbar
        var pressed: Button?
        var copiedBlock: Int?
        var copiedButton: Button?
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.isOpaque = false
        for v in [chrome, headerView, toolbarView] as [NSView] {
            v.isHidden = true
            addSubview(v)
        }
        chrome.frame = bounds
        chrome.autoresizingMask = [.width, .height]
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Observer

    func commandBlocksChanged(_ core: TerminalCore) { refresh() }
    func commandViewportChanged(_ core: TerminalCore) { refresh() }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { refresh(force: true) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        drawnHeader = nil
        drawnToolbar = nil
        render(recolor: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        Hover.join(self)
        // A re-attach with the same blocks and viewport yields the same scene: refresh() then moves
        // nothing. Only the first show (or a mode change) needs a full render.
        if window != nil { refresh(force: renderedLayered != layered) }
    }

    // MARK: Scene

    /// Everything the overlay draws, in view coordinates. Two equal scenes draw the same pixels, so a
    /// refresh that yields the same scene skips the redraw.
    private struct Scene: Equatable {
        struct Tick: Equatable { var rect: NSRect; var state: Int }   // 0 running, 1 ok, 2 failed
        var separators: [CGFloat] = []
        var ticks: [Tick] = []
        var hover: NSRect?
        var header: Header?
        var toolbar: Toolbar?
    }
    private struct Header: Equatable {
        var rect: NSRect
        var blockID: Int
        var command: String
        var status: String
        var state: Int
    }
    private struct Toolbar: Equatable {
        var blockID: Int
        /// The new look: "exit 1", in front of the actions.
        var said = ""
        var buttons: [Button]
        var rects: [NSRect]
        var enabled: [Bool]
        var labels: [String]
        var frame: NSRect
    }

    /// Recomputes the scene from the core and redraws only if it changed.
    func refresh(force: Bool = false) {
        guard let core, window != nil || force else {
            if scene != Scene() { scene = Scene(); render() }
            return
        }
        let all = core.commandBlocks
        if all.isEmpty {
            blocks = []
            // Claude tabs and fresh shells: nothing to draw, and no need to look at the terminal.
            hoveredID = nil
            if scene != Scene() { scene = Scene(); render() }
            return
        }
        viewport = core.blockViewport()
        blocks = viewport.map { vp in all.filter { !promptErased($0, vp, core) } } ?? all
        if let id = hoveredID, !blocks.contains(where: { $0.id == id }) { hoveredID = nil }
        let next = makeScene()
        if next != scene || force {
            let toolbarMoved = next.toolbar?.rects != scene.toolbar?.rects
            scene = next
            render(recolor: force)
            if toolbarMoved { window?.invalidateCursorRects(for: self) }
        }
    }

    /// Blocks whose prompt line was erased while the screen was rewritten (`clear; cat …`, a program that
    /// homes the cursor and redraws in place): the rows the block points at now hold other text, so its
    /// separator, tick and sticky header would cut through unrelated output (review r1 P2-36). Checked
    /// by reading the prompt rows back while they are on screen: once per block and row for finished
    /// blocks, on each refresh for the running one (its screen can still be cleared). Sticky once erased.
    private var erased: Set<Int> = []
    private var promptChecked: [Int: Int] = [:]

    private func promptErased(_ b: CommandBlock, _ vp: BlockViewport, _ core: TerminalCore) -> Bool {
        if erased.contains(b.id) { return true }
        guard vp.visibleRows.contains(b.promptRow), !vp.isAlternateScreen else { return false }
        if !b.isRunning, promptChecked[b.id] == b.promptRow { return false }
        let first = b.command.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? b.command
        let probe = String(first.trimmingCharacters(in: .whitespaces).prefix(24))
        // Tabs and control characters don't come back verbatim from the grid: don't judge those.
        guard !probe.isEmpty, !probe.contains(where: { $0.isASCII && ($0.asciiValue ?? 32) < 32 }) else { return false }
        let rows = b.promptRow..<max(b.promptRow + 1, b.outputStartRow)
        if core.text(ofRows: rows).contains(probe) {
            promptChecked[b.id] = b.promptRow
            return false
        }
        erased.insert(b.id)
        return true
    }

    private func end(of b: CommandBlock, _ vp: BlockViewport) -> Int {
        b.endRow ?? max(b.outputStartRow, vp.cursorRow + 1)
    }

    private func y(_ row: Int, _ vp: BlockViewport) -> CGFloat {
        vp.gridTop + CGFloat(row - vp.topRow) * vp.cellHeight
    }

    private func makeScene() -> Scene {
        var s = Scene()
        guard let vp = viewport, !vp.isAlternateScreen, vp.cellHeight > 0, !blocks.isEmpty else { return s }
        let top = vp.topRow, bottom = vp.topRow + vp.rows
        let gridBottom = vp.gridTop + CGFloat(vp.rows) * vp.cellHeight
        let width = bounds.width
        let visible = blocks.filter { $0.promptRow < bottom && end(of: $0, vp) > top }
        // Exactly the top row: the header replaces it rather than half-covering the next one.
        let headerHeight = vp.cellHeight

        // Sticky header: the block whose output runs through the top row, prompt scrolled away.
        if let b = visible.first(where: { $0.promptRow < top && end(of: $0, vp) > top + 1 }) {
            let state = b.isRunning ? 0 : (b.failed ? 2 : 1)
            s.header = Header(rect: NSRect(x: 0, y: vp.gridTop, width: width, height: headerHeight),
                              blockID: b.id, command: Self.oneLine(b.command), status: Self.status(b), state: state)
        }

        let tickX = gutter >= 6 ? gutter - 6 : 0
        for b in visible {
            let y0 = y(b.promptRow, vp), y1 = y(end(of: b, vp), vp)
            if Look.paper {
                if b.failed, b.promptRow >= top {
                    s.ticks.append(.init(rect: NSRect(x: -1, y: y0 + ((vp.cellHeight - Self.signSize) / 2).rounded(), width: Self.signSize, height: Self.signSize), state: 2))
                }
                if b.id == hoveredID {
                    let stuck = s.header?.blockID == b.id, first = stuck ? vp.gridTop : max(y0, vp.gridTop)
                    let y = stuck ? first : first - DT.Space.s2
                    s.hover = NSRect(x: 0, y: y, width: width, height: min(y1, gridBottom) + DT.Space.s2 - y)
                    s.toolbar = paperToolbar(for: b, line: first, cell: vp.cellHeight, stuck: stuck)
                }
                continue
            }
            if b.promptRow > top, y0 > vp.gridTop + 0.5 { s.separators.append(y0) }
            let isLast = b.id == blocks.last?.id
            if isLast, let e = b.endRow, e > top, e < bottom { s.separators.append(y1) }
            let t0 = max(y0, vp.gridTop) + 3, t1 = min(y1, gridBottom) - 3
            if t1 > t0 {
                s.ticks.append(.init(rect: NSRect(x: tickX, y: t0, width: 2, height: t1 - t0),
                                     state: b.isRunning ? 0 : (b.failed ? 2 : 1)))
            }
            if b.id == hoveredID {
                // No wash over the block: the block itself isn't clickable, only its toolbar is (DESIGN.md §3).
                let anchorTop = s.header?.blockID == b.id ? vp.gridTop : max(y0, vp.gridTop)
                s.toolbar = makeToolbar(for: b, top: anchorTop, rowHeight: s.header?.blockID == b.id ? headerHeight : vp.cellHeight)
            }
        }
        return s
    }

    private static let signSize: CGFloat = 12

    /// The new look: as high as the hovered command's own line and its wash, with room for the ground to come up.
    private func paperToolbar(for b: CommandBlock, line: CGFloat, cell: CGFloat, stuck: Bool) -> Toolbar {
        let old = makeToolbar(for: b, top: line, rowHeight: cell), out = stuck ? 0 : DT.Space.s2, h = cell + out * 2
        // The sticky line above a long output already says how it ended.
        let said = b.failed && !stuck ? b.exitCode.map { "exit \($0)" } ?? "failed" : ""
        let w = BlockActions.width(said, side: h)
        let f = NSRect(x: bounds.width - w, y: line - out, width: w, height: h)
        return Toolbar(blockID: b.id, said: said, buttons: old.buttons, rects: BlockActions.rects(in: f, side: h), enabled: old.enabled, labels: old.labels, frame: f)
    }

    private func makeToolbar(for b: CommandBlock, top: CGFloat, rowHeight: CGFloat) -> Toolbar {
        let buttons = Button.allCases
        let anyRunning = (core?.commandBlocks ?? blocks).contains { $0.isRunning }
        let enabled: [Bool] = buttons.map {
            switch $0 {
            case .copyCommand: return true
            case .copyOutput: return b.isRunning || !b.outputRows.isEmpty
            case .rerun: return !anyRunning
            }
        }
        let labels: [String] = buttons.map { btn in
            if let c = copied, c.block == b.id, c.button == btn { return "Copied" }
            switch btn {
            case .copyCommand: return "Command"
            case .copyOutput: return "Output"
            case .rerun: return "Rerun"
            }
        }
        let height = DT.Size.iconButtonInRow
        let font = Self.labelFont
        var widths: [CGFloat] = []
        for l in labels {
            let w = (l as NSString).size(withAttributes: [.font: font]).width
            // padding + icon slot + gap + label + padding
            widths.append((DT.Space.s8 + Self.iconSlot + DT.Space.s4 + w + DT.Space.s8).rounded(.up))
        }
        let total = widths.reduce(0, +)
        let x0 = (bounds.width - DT.Space.s8 - total).rounded()
        let y0 = (top + max(0, (rowHeight - height) / 2)).rounded()
        var rects: [NSRect] = []
        var x = x0
        for w in widths {
            rects.append(NSRect(x: x, y: y0, width: w, height: height))
            x += w
        }
        return Toolbar(blockID: b.id, buttons: buttons, rects: rects, enabled: enabled, labels: labels,
                       frame: NSRect(x: x0, y: y0, width: total, height: height))
    }

    private static func oneLine(_ s: String) -> String {
        let first = s.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? s
        return first.count < s.count ? first + " …" : first
    }

    private static func status(_ b: CommandBlock) -> String {
        if b.isRunning { return "running" }
        var parts: [String] = []
        if let code = b.exitCode, code != 0 { parts.append("exit \(code)") }
        if let f = b.finishedAt {
            let d = f.timeIntervalSince(b.startedAt)
            parts.append(d < 1 ? String(format: "%.0f ms", d * 1000) : d < 60 ? String(format: "%.1f s", d)
                         : String(format: "%dm %02ds", Int(d) / 60, Int(d) % 60))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Drawing

    private static var labelFont: NSFont { DT.font(.footnote, .medium) }
    private static let iconSlot = DT.Space.s12
    private static let hoverFill = DT.hover
    /// The sticky header: bg-200 over the bg-100 terminal, like a raised strip in the Claude app.
    private static let headerFill = DT.raised

    private static func tickColor(_ state: Int) -> NSColor {
        switch state {
        case 1: return DT.ok
        case 2: return DT.danger
        default: return DT.muted
        }
    }

    // Tests and diagnostics.
    /// Times draw(_:) ran, across all overlays.
    private(set) static var drawCount = 0
    var stickyBlockID: Int? { scene.header?.blockID }
    var separatorCount: Int { scene.separators.count }
    var tickCount: Int { scene.ticks.count }
    /// Toolbar buttons in view coordinates (empty when nothing is hovered).
    var toolbarButtons: [(button: Button, rect: NSRect, enabled: Bool)] {
        guard let tb = scene.toolbar else { return [] }
        return tb.buttons.indices.map { (tb.buttons[$0], tb.rects[$0], tb.enabled[$0]) }
    }

    // MARK: Layer mode

    /// Layers on screen; draw(_:) for off-screen renders and while cacheDisplay runs.
    private var layered: Bool { !snapshotting && MOverlayPaint.usesLayers(window) }
    private var hairline: CGFloat { 1 / max(1, window?.backingScaleFactor ?? 2) }

    override var wantsUpdateLayer: Bool { layered }
    override func updateLayer() { layer?.contents = nil }

    override func cacheDisplay(in rect: NSRect, to bitmapImageRep: NSBitmapImageRep) {
        snapshotting = true
        render()
        super.cacheDisplay(in: rect, to: bitmapImageRep)
        snapshotting = false
        render()
    }

    /// Puts the current scene on screen: layer frames (layer mode) or one redraw (draw mode).
    private func render(recolor: Bool = false) {
        let isLayered = layered
        let modeChanged = renderedLayered != isLayered
        renderedLayered = isLayered
        Self.drawCount += 1
        chrome.isHidden = !isLayered
        if Look.paper { renderPaper() }
        guard isLayered else {
            headerView.isHidden = true
            toolbarView.isHidden = true
            needsDisplay = true
            return
        }
        if modeChanged { needsDisplay = true }   // drop the draw(_:) picture, if any
        let s = scene
        let host = chrome.layer
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let line = MOverlayPaint.cg(DT.line, for: self)
        let tickColors = (0...2).map { MOverlayPaint.cg(Self.tickColor($0), for: self) }
        // Hover wash.
        if let h = s.hover {
            let l = hoverLayer ?? { let l = CALayer(); host?.insertSublayer(l, at: 0); hoverLayer = l; return l }()
            if recolor || modeChanged || l.backgroundColor == nil { l.backgroundColor = MOverlayPaint.cg(Self.hoverFill, for: self) }
            l.frame = h
            if Look.paper { l.cornerRadius = DT.Radius.control; l.cornerCurve = .continuous }
            l.isHidden = false
        } else {
            hoverLayer?.isHidden = true
        }
        // Hairlines between blocks.
        let hair = hairline
        while separatorLayers.count < s.separators.count {
            let l = CALayer()
            host?.addSublayer(l)
            separatorLayers.append(l)
        }
        for (i, l) in separatorLayers.enumerated() {
            guard i < s.separators.count else { l.isHidden = true; continue }
            l.backgroundColor = line
            l.frame = NSRect(x: 0, y: s.separators[i] - hair / 2, width: bounds.width, height: hair)
            l.isHidden = false
        }
        // Status ticks.
        let bars = Look.paper ? [] : s.ticks
        while tickLayers.count < bars.count {
            let l = CALayer()
            l.cornerCurve = .continuous
            host?.addSublayer(l)
            tickLayers.append(l)
        }
        for (i, l) in tickLayers.enumerated() {
            guard i < bars.count else { l.isHidden = true; continue }
            let t = bars[i]
            l.backgroundColor = tickColors[min(max(t.state, 0), 2)]
            l.frame = t.rect
            l.cornerRadius = DT.Radius.pill(t.rect.width)
            l.isHidden = false
        }
        CATransaction.commit()
        // Text strips: moved freely, redrawn only when their content changes.
        if let h = s.header {
            if headerView.frame != h.rect { headerView.frame = h.rect }
            headerView.isHidden = false
            var key = h
            key.rect.origin = .zero
            let tbWidth = s.toolbar?.blockID == h.blockID ? s.toolbar?.frame.width : nil
            if drawnHeader != key || drawnHeaderToolbarWidth != tbWidth || headerView.bounds.size != h.rect.size {
                drawnHeader = key
                drawnHeaderToolbarWidth = tbWidth
                headerView.needsDisplay = true
            }
        } else {
            headerView.isHidden = true
            drawnHeader = nil
        }
        if let tb = s.toolbar, !Look.paper {
            if toolbarView.frame != tb.frame { toolbarView.frame = tb.frame }
            toolbarView.isHidden = false
            var moved = tb
            let o = tb.frame.origin
            moved.frame.origin = .zero
            moved.rects = tb.rects.map { $0.offsetBy(dx: -o.x, dy: -o.y) }
            let key = ToolbarKey(toolbar: moved, pressed: pressed, copiedBlock: copied?.block, copiedButton: copied?.button)
            if drawnToolbar != key { drawnToolbar = key; toolbarView.needsDisplay = true }
        } else {
            toolbarView.isHidden = true
            drawnToolbar = nil
        }
    }
    private var drawnHeaderToolbarWidth: CGFloat?

    /// The new look's signs and actions are views of their own, on screen and in pictures alike.
    private func renderPaper() {
        let s = scene
        while signs.count < s.ticks.count {
            let v = MSign(.failed, size: Self.signSize)
            v.subject = "Command"
            addSubview(v, positioned: .below, relativeTo: headerView)
            signs.append(v)
        }
        for (i, v) in signs.enumerated() {
            v.isHidden = i >= s.ticks.count
            if i < s.ticks.count, v.frame != s.ticks[i].rect { v.frame = s.ticks[i].rect }
        }
        guard let tb = s.toolbar else { if !actions.isHidden { actions.isHidden = true }; return }
        if actions.frame != tb.frame { actions.frame = tb.frame }
        actions.show(said: tb.said, enabled: tb.enabled, copied: copied.flatMap { $0.block == tb.blockID ? $0.button : nil }, ground: s.header?.blockID == tb.blockID ? Self.headerFill : DT.termBg,
                     alone: (s.hover?.height ?? 0) <= tb.frame.height + 1, washed: s.header?.blockID != tb.blockID)
        actions.isHidden = false
    }

    /// A small flipped view whose draw(_:) runs the overlay's drawing translated to its own origin.
    private final class Strip: NSView {
        let paint: () -> Void
        init(paint: @escaping () -> Void) {
            self.paint = paint
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var isOpaque: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            let t = NSAffineTransform()
            t.translateX(by: -frame.minX, yBy: -frame.minY)
            t.concat()
            paint()
        }
    }

    /// Holds the hairline, tick and hover layers. No contents of its own.
    private final class LayerHost: NSView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() {}
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !layered else { return }
        let s = scene
        if let h = s.hover {
            Self.hoverFill.setFill()
            if Look.paper { MDraw.rounded(h, DT.Radius.control).fill() } else { h.fill() }
        }
        DT.line.setFill()
        let hair = 1 / max(1, window?.backingScaleFactor ?? 2)
        for y in s.separators {
            NSRect(x: 0, y: (y - hair / 2), width: bounds.width, height: hair).fill(using: .sourceOver)
        }
        for t in s.ticks where !Look.paper {
            Self.tickColor(t.state).setFill()
            MDraw.rounded(t.rect, DT.Radius.pill(t.rect.width)).fill()
        }
        if let h = s.header { drawHeader(h, hair: hair) }
        if let tb = s.toolbar, !Look.paper { drawToolbar(tb) }
    }

    private func drawHeader(_ h: Header, hair: CGFloat) {
        Self.headerFill.setFill()
        if Look.paper { MDraw.rounded(h.rect, DT.Radius.tile).fill() } else {
            h.rect.fill()
            DT.line.setFill()
            NSRect(x: 0, y: h.rect.maxY - hair, width: h.rect.width, height: hair).fill(using: .sourceOver)
            Self.tickColor(h.state).setFill()
            let tickX = gutter >= 6 ? gutter - 6 : 0
            let tick = NSRect(x: tickX, y: h.rect.minY + DT.Space.s4, width: 2, height: h.rect.height - DT.Space.s8)
            MDraw.rounded(tick, DT.Radius.pill(tick.width)).fill()
        }
        let mono = DT.font(.mono)
        let statusAttrs: [NSAttributedString.Key: Any] = [.font: DT.font(.caption, .medium),
                                                           .foregroundColor: h.state == 2 ? DT.look(DT.danger, DT.ink2) : DT.muted]
        let status = NSAttributedString(string: h.status, attributes: statusAttrs)
        let sw = status.size().width
        // Leave room for the toolbar when it shares the header.
        let right = h.rect.maxX - DT.Space.s8 - (scene.toolbar?.blockID == h.blockID ? (scene.toolbar?.frame.width ?? 0) + DT.Space.s8 : 0)
        status.draw(at: NSPoint(x: right - sw, y: h.rect.midY - status.size().height / 2))
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let cmd = NSAttributedString(string: h.command, attributes: [.font: mono, .foregroundColor: DT.text, .paragraphStyle: para])
        let promptMark = NSAttributedString(string: "❯ ", attributes: [.font: mono, .foregroundColor: DT.muted])
        let x = max(gutter, DT.Space.s8)
        let ch = cmd.size().height
        promptMark.draw(at: NSPoint(x: x, y: h.rect.midY - ch / 2))
        let px = x + promptMark.size().width
        cmd.draw(with: NSRect(x: px, y: h.rect.midY - ch / 2, width: max(0, right - sw - DT.Space.s12 - px), height: ch),
                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private static let icons: [Button: String] = [.copyCommand: "doc.on.doc", .copyOutput: "text.alignleft", .rerun: "arrow.clockwise"]

    /// A small group of ghost buttons (copy command, copy output, rerun) on a control-shaped card: panel
    /// fill, line2 outline, 8 pt corners; the pressed button takes the pressed wash, concentric inside.
    private func drawToolbar(_ tb: Toolbar) {
        MDraw.shape(tb.frame, radius: DT.Radius.control, fill: DT.panel, stroke: DT.line2)
        for (i, btn) in tb.buttons.enumerated() {
            let r = tb.rects[i]
            let on = tb.enabled[i]
            if on, pressed == btn || hoveredButton == btn {
                MDraw.shape(r.insetBy(dx: 2, dy: 2), radius: DT.Radius.concentric(DT.Radius.control, inset: 2),
                            fill: pressed == btn ? DT.pressed : DT.hover)
            }
            let isCopied = copied.map { $0.block == tb.blockID && $0.button == btn } ?? false
            let base: NSColor = isCopied ? DT.ok : (pressed == btn ? DT.text : DT.muted)
            let color = on ? base : base.withAlphaComponent(DT.disabledAlpha)
            var x = r.minX + DT.Space.s8
            if let name = Self.icons[btn] {
                MDraw.symbol(name, config: DT.Icon.inline, color: color, in: NSRect(x: x, y: r.minY, width: Self.iconSlot, height: r.height))
            }
            x += Self.iconSlot + DT.Space.s4
            MDraw.text(tb.labels[i], in: NSRect(x: x, y: r.minY, width: r.maxX - x, height: r.height), font: Self.labelFont, color: color)
        }
    }

    // MARK: Mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let tb = scene.toolbar, !isHidden else { return nil }
        let p = convert(point, from: superview)
        if Look.paper { return tb.frame.contains(p) ? actions.hitTest(p) : nil }
        // Disabled buttons swallow the click too, so it never falls through to the terminal underneath.
        return tb.rects.contains { $0.contains(p) } ? self : nil
    }

    override func resetCursorRects() {
        guard let tb = scene.toolbar, !Look.paper else { return }
        for (i, r) in tb.rects.enumerated() where tb.enabled[i] { addCursorRect(r, cursor: .arrow) }
    }

    /// The terminal lies under it and has the clicks.
    var hoverZone: NSRect? { bounds }
    func pointerIs(at p: NSPoint?) {
        if let p { hover(at: p); return }
        hoveredButton = nil
        setHover(blockID: nil)
    }

    /// The block under a point (view coordinates), the way hover finds it.
    func block(at p: NSPoint) -> CommandBlock? {
        guard let vp = viewport, !vp.isAlternateScreen, vp.cellHeight > 0 else { return nil }
        if let h = scene.header, h.rect.contains(p) { return blocks.first { $0.id == h.blockID } }
        let rowF = (p.y - vp.gridTop) / vp.cellHeight
        guard rowF >= 0, rowF < CGFloat(vp.rows) else { return nil }
        let row = vp.topRow + Int(rowF)
        return blocks.last { $0.promptRow <= row && row < end(of: $0, vp) }
    }

    private func hover(at p: NSPoint) {
        let b = Look.paper ? nil : button(at: p)
        if b != hoveredButton { hoveredButton = b; render() }
        // Keep the toolbar's block while the pointer is on the toolbar itself.
        if let tb = scene.toolbar, tb.frame.insetBy(dx: -2, dy: -2).contains(p) { return }
        setHover(blockID: block(at: p)?.id)
    }

    /// Shows the toolbar on a block (nil hides it). Hover calls this; tests call it directly.
    func setHover(blockID: Int?) {
        guard blockID != hoveredID else { return }
        hoveredID = blockID
        copied = nil
        pressed = nil
        refresh()
    }

    private func button(at p: NSPoint) -> Button? {
        guard let tb = scene.toolbar else { return nil }
        for (i, r) in tb.rects.enumerated() where tb.enabled[i] && r.contains(p) { return tb.buttons[i] }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        pressed = button(at: convert(event.locationInWindow, from: nil))
        render()
    }

    override func mouseUp(with event: NSEvent) {
        let target = button(at: convert(event.locationInWindow, from: nil))
        let wasPressed = pressed
        pressed = nil
        render()
        guard let target, target == wasPressed, let id = scene.toolbar?.blockID else { return }
        perform(target, blockID: id)
    }

    override func scrollWheel(with event: NSEvent) {
        // Only reached over the toolbar; the terminal underneath scrolls.
        guard let host = core?.view, let sup = host.superview else { return super.scrollWheel(with: event) }
        let target = host.hitTest(sup.convert(event.locationInWindow, from: nil)) ?? host
        target.scrollWheel(with: event)
    }

    // MARK: Actions

    /// Runs a toolbar button for a block, as a click would.
    func perform(_ button: Button, blockID: Int) {
        guard let b = blocks.first(where: { $0.id == blockID }) ?? core?.commandBlocks.first(where: { $0.id == blockID }) else { return }
        switch button {
        case .copyCommand: copyCommand(b)
        case .copyOutput: copyOutput(b)
        case .rerun: rerun(b)
        }
    }

    func copyCommand(_ block: CommandBlock) {
        copy(block.command, block: block.id, button: .copyCommand)
    }

    func copyOutput(_ block: CommandBlock) {
        copy(core?.output(of: block) ?? "", block: block.id, button: .copyOutput)
    }

    @discardableResult
    func rerun(_ block: CommandBlock) -> Bool {
        // What is typed is what the person sees there, or nothing.
        guard let core, core.isOnScreen(block), core.rerun(block) else { return false }
        setHover(blockID: nil)
        core.focus()
        return true
    }

    private func copy(_ text: String, block: Int, button: Button) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        // "Copied" stays until the pointer leaves the block: no timer.
        copied = (block, button)
        refresh(force: true)
    }
}

// MARK: - A block's actions (new look)

/// What a command under the pointer offers, at the right end of its line: icon buttons on the paper's own ground, which
/// comes up out of nothing over the command's end. Never takes the keyboard from the terminal.
@MainActor private final class BlockActions: NSView {
    var onPick: ((CommandBlocksOverlay.Button) -> Void)?
    private var said = "", ground = DT.termBg, alone = false, washed = true
    private lazy var buttons = [
        button(.copyCommand, "terminal", "Copy command"), button(.copyOutput, "copy", "Copy output"), button(.rerun, "restart", "Run again"),
    ]
    private static let lead: CGFloat = DT.Space.s24
    private static var font: NSFont { DT.font(.caption, .medium) }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        buttons.forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Command")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func button(_ b: CommandBlocksOverlay.Button, _ icon: String, _ name: String) -> MIconButton {
        let v = MIconButton(icon, label: name, size: .row) { [weak self] in self?.onPick?(b) }
        v.isFocusable = false
        v.disabledReason = b == .rerun ? "Something is running" : "It printed nothing"
        return v
    }

    static func width(_ said: String, side: CGFloat) -> CGFloat {
        lead + (said.isEmpty ? 0 : ceil(MType.line(said, font).width) + DT.Space.s8) + side * 3 + DT.Space.s2 * 2 + DT.Space.s4
    }
    static func rects(in f: NSRect, side: CGFloat) -> [NSRect] {
        (0..<3).map { NSRect(x: f.maxX - DT.Space.s4 - side * CGFloat(3 - $0) - DT.Space.s2 * CGFloat(2 - $0), y: f.minY, width: side, height: side) }
    }

    func show(said: String, enabled: [Bool], copied: CommandBlocksOverlay.Button?, ground: NSColor, alone: Bool, washed: Bool) {
        for (i, b) in CommandBlocksOverlay.Button.allCases.enumerated() {
            if buttons[i].isEnabled != enabled[i] { buttons[i].isEnabled = enabled[i] }
            let icon = copied == b ? "check" : ["terminal", "copy", "restart"][i]
            if buttons[i].symbol != icon { buttons[i].symbol = icon }
        }
        // `alone`: the block is this one line, so both of its right corners are here.
        if said != self.said || ground != self.ground || alone != self.alone || washed != self.washed { self.washed = washed; self.said = said; self.ground = ground; self.alone = alone; needsDisplay = true }
        needsLayout = true
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true; needsDisplay = true }
    override func layout() {
        super.layout()
        for (b, r) in zip(buttons, Self.rects(in: bounds, side: bounds.height)) where b.frame != r { b.frame = r }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    /// The gaps and the ground let clicks through to the terminal; a button that is off keeps its own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        return isHidden ? nil : buttons.first { $0.frame.contains(p) }
    }
    override func draw(_ dirtyRect: NSRect) {
        // The paper first, so that no letter shows through, then the wash that lies on the rest of the block.
        for c in washed ? [ground, DT.hover] : [ground] {
            DT.rising(c)?.draw(in: NSRect(x: 0, y: 0, width: Self.lead, height: bounds.height), angle: 0)
            c.setFill()
            let rest = NSRect(x: Self.lead, y: 0, width: bounds.width - Self.lead, height: bounds.height)
            MDraw.path(rest, radius: DT.Radius.control, corners: alone ? [.maxXMinY, .maxXMaxY] : [.maxXMinY]).fill()
        }
        if !said.isEmpty { MDraw.words(said, in: NSRect(x: Self.lead, y: 0, width: bounds.width, height: bounds.height), font: Self.font, color: DT.ink2) }
    }
}
