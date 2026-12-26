import AppKit

// The pane right of the sidebar (from MainWindow.swift): header, terminals and side panel, and the panel's resize handle.

// MARK: - Side panel resize handle

/// An invisible strip in the gap beside the side panel: resize cursor, drag to change the width.
final class PanelResizeHandle: NSView {
    var onDrag: ((_ dx: CGFloat, _ startWidth: CGFloat) -> Void)?
    var currentWidth: (() -> CGFloat)?
    /// A drag starts / ends (live-resize bracketing for the terminals).
    var onBegin: (() -> Void)?
    var onEnd: (() -> Void)?
    /// Double click: back to the default width.
    var onReset: (() -> Void)?
    private var startX: CGFloat = 0
    private var startWidth: CGFloat = 0
    private var dragging = false

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset?(); return }
        startX = event.locationInWindow.x
        startWidth = currentWidth?() ?? SessionPaneController.defaultPanelWidth
    }
    override func mouseDragged(with event: NSEvent) {
        if !dragging { dragging = true; onBegin?() }
        onDrag?(event.locationInWindow.x - startX, startWidth)
    }
    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        onEnd?()
    }
}

// MARK: - Session pane: header + the terminal stage (1–4 panes)

@MainActor
final class SessionPaneController: NSViewController {
    let header = HeaderBar()
    /// Near the 5-hour limit (edge-cases card 02); hides itself, and the stack closes the gap.
    let banner = LimitBanner()
    /// The right-hand panel (spec 9a): Details (inspector), Preview, Files, Diff, Tasks, Pull request.
    let sidePanel = SidePanelController()
    private(set) var inspectorShown = UserDefaults.standard.object(forKey: "inspectorShown") as? Bool ?? true
    private lazy var empty = MEmptyState(symbol: "terminal", title: "No session open",
                                         message: "⌘K starts Claude, ⌘T opens a shell.",
                                         action: ("New session", { [weak self] in self?.onNewSession?() }))
    /// One to four terminal panes (R8). Owns attaching and detaching the shown cores.
    private(set) lazy var stage = TerminalStage(emptyView: empty)
    var onNewSession: (() -> Void)?

    override func loadView() {
        let v = BoxView(fill: DT.bg)
        view = v
        let body = NSStackView(views: [stage, sidePanel.view])
        body.orientation = .horizontal
        body.spacing = DT.Space.s12
        body.alignment = .height
        body.detachesHiddenViews = true
        let width = sidePanel.view.widthAnchor.constraint(equalToConstant: preferredPanelWidth)
        width.isActive = true
        sidePanelWidth = width
        sidePanel.view.isHidden = !panelOnScreen
        stage.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let column = NSStackView(views: [banner, body])
        column.orientation = .vertical
        column.spacing = DT.Space.s12
        column.detachesHiddenViews = true
        column.setHuggingPriority(.defaultLow, for: .vertical)
        stage.setContentHuggingPriority(.defaultLow, for: .vertical)
        for view in [header, column] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(view)
        }
        let m = DT.Space.s12
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: v.topAnchor),
            header.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: DT.Size.headerBar),
            column.topAnchor.constraint(equalTo: header.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: m),
            column.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -m),
            column.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -m),
            banner.widthAnchor.constraint(equalTo: column.widthAnchor),
            body.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])
        // Drag the gap left of the side panel to resize it.
        panelHandle.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(panelHandle)
        NSLayoutConstraint.activate([
            panelHandle.trailingAnchor.constraint(equalTo: sidePanel.view.leadingAnchor),
            panelHandle.widthAnchor.constraint(equalToConstant: DT.Space.s12),
            panelHandle.topAnchor.constraint(equalTo: body.topAnchor),
            panelHandle.bottomAnchor.constraint(equalTo: body.bottomAnchor),
        ])
        panelHandle.isHidden = !panelOnScreen
        // A drag stops where the terminal would get narrower than its floor (C-1).
        panelHandle.onDrag = { [weak self] dx, start in
            guard let self else { return }
            self.setSidePanelWidth(min(start - dx, max(Self.minPanelWidth, self.panelRoom)))
        }
        panelHandle.currentWidth = { [weak self] in self?.sidePanelWidth?.constant ?? Self.defaultPanelWidth }
        // Like the split divider (finding 24): the drag is one live resize for the shown terminals (they
        // reflow once at the end), and a double click puts the default width back.
        panelHandle.onBegin = { [weak self] in self?.stage.panes.forEach { $0.shownCore?.beginLiveResize() } }
        panelHandle.onEnd = { [weak self] in self?.stage.panes.forEach { $0.shownCore?.endLiveResize() } }
        panelHandle.onReset = { [weak self] in self?.setSidePanelWidth(Self.defaultPanelWidth) }
        stage.detachAll()
    }

    private let panelHandle = PanelResizeHandle()
    static let defaultPanelWidth: CGFloat = 340

    func toggleInspector() { setInspectorShown(!inspectorShown) }

    /// Shows or hides the side panel. `remember: false` leaves the saved choice alone (screenshots).
    /// `inspectorShown` is the user's choice; the panel is on screen only when there is also a session and
    /// room for it (`panelOnScreen`).
    func setInspectorShown(_ shown: Bool, remember: Bool = true) {
        inspectorShown = shown
        if remember { UserDefaults.standard.set(inspectorShown, forKey: "inspectorShown") }
        applyPanelShown(notify: false)
        if !inspectorShown { sidePanel.releaseHiddenPages() }
    }

    // MARK: Narrow windows (QA C-1) and no session (QA R-12)

    /// The terminal never gets narrower than this while the side panel is open: the panel narrows to leave
    /// it, and below its own minimum it closes until there's room again.
    static let minTerminalWidth: CGFloat = 440
    static let minPanelWidth: CGFloat = 280
    static let maxPanelWidth: CGFloat = 900
    /// The panel width the user picked (drag, per-session memory); the shown width is capped by the room.
    private var preferredPanelWidth = CGFloat(UserDefaults.standard.double(forKey: "sidePanelWidth").nonZero ?? SessionPaneController.defaultPanelWidth)
    /// The window leaves the side panel at least its minimum width beside a `minTerminalWidth` terminal.
    private(set) var panelFits = true
    /// A session is selected. With none, the panel stays closed: "No session open" is the only empty state.
    var hasSession = false {
        didSet { if hasSession != oldValue { applyPanelShown(notify: true) } }
    }
    /// The panel is on screen: the user wants it, a session is open and the window has room.
    var panelOnScreen: Bool { Look.paper ? deskPanel : inspectorShown && panelFits && hasSession }
    /// On paper the window decides whether the panel is there (SheetFrame), and says so here.
    var deskPanel = false
    /// The panel appeared or went away by itself (the window narrowed or widened, a session came or went).
    var onPanelShownChange: (() -> Void)?

    /// The widest the panel can be beside a `minTerminalWidth` terminal, in the current window.
    private var panelRoom: CGFloat {
        view.bounds.width - DT.Space.s12 * 3 - Self.minTerminalWidth
    }

    override func viewWillLayout() {
        super.viewWillLayout()
        fitPanel()
    }

    /// Caps the panel's width to the room and closes or reopens it at the threshold. Runs before every
    /// layout of the pane (live resize included): a constant and, at the threshold only, one hide or show.
    private func fitPanel() {
        guard view.bounds.width > 0 else { return }
        let room = panelRoom
        let fits = room >= Self.minPanelWidth
        let w = fits ? min(preferredPanelWidth, room).rounded(.down) : preferredPanelWidth
        sidePanel.widthIsCapped = w < preferredPanelWidth
        if let c = sidePanelWidth, c.constant != w { c.constant = w }
        if fits != panelFits {
            panelFits = fits
            applyPanelShown(notify: true)
        }
    }

    private func applyPanelShown(notify: Bool) {
        let on = panelOnScreen
        let changed = sidePanel.view.isHidden == on
        if changed {
            sidePanel.view.isHidden = !on
            panelHandle.isHidden = !on
        }
        if sidePanel.isVisible != on { sidePanel.setVisible(on) }
        guard changed, notify, let f = onPanelShownChange else { return }
        // Out of the layout pass: the window refreshes the icons and the panel's content.
        DispatchQueue.main.async { f() }
    }

    /// Wider for previews, narrower for details; remembered.
    private var sidePanelWidth: NSLayoutConstraint?
    func setSidePanelWidth(_ w: CGFloat) {
        preferredPanelWidth = max(Self.minPanelWidth, min(Self.maxPanelWidth, w))
        UserDefaults.standard.set(Double(preferredPanelWidth), forKey: "sidePanelWidth")
        fitPanel()
    }

    /// Every shown core leaves the window (it closed); the stage remembers its panes.
    func detach() { stage.detachAll() }
}
