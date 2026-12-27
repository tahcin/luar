import AppKit
import Combine

// The menu bar item and its popover in the new look: the window it floats in, what it knows while it is open, and what
// each thing pressed does. The card itself is PopoverCard, the item's picture StatusLantern. MenuPanel is today's look.
//
// A click on the lantern opens the popover; a right click opens the menu that its gear opens too.

/// Whether a click opens it, closes it or does nothing. The item in the menu bar belongs to another process, so to the watcher
/// for clicks elsewhere a click on our own lantern is one of those: it closed the card, and the button's own message, coming
/// right after, opened it again. The order in which the two arrive isn't promised either. Plain values: `menubar --check`
/// plays every order.
struct LanternTurn {
    enum Deed: Equatable { case open, close, menu, nothing }
    private(set) var shown = false
    /// It went because of something else than the lantern: when. The press that belongs to the same click doesn't open it again.
    private var left: TimeInterval?
    /// When the lantern opened it: the watcher may hear of that very click only now.
    private var came: TimeInterval?
    /// One click, however late its second message is.
    static let same: TimeInterval = 0.25

    /// The lantern was pressed.
    mutating func pressed(menu: Bool, at now: TimeInterval) -> Deed {
        let click = left.map { abs(now - $0) < Self.same } ?? false
        left = nil
        if menu { shown = false; return .menu }
        if shown { shown = false; return .close }
        if click { return .nothing }
        shown = true; came = now
        return .open
    }
    /// A click somewhere, or another app came to the front. True: it closes.
    mutating func elsewhere(onLantern: Bool, at now: TimeInterval) -> Bool {
        guard shown, !onLantern, came.map({ abs(now - $0) >= Self.same }) ?? true else { return false }
        shown = false; left = now
        return true
    }
    /// Closed from inside: by Escape, or by what was chosen in it.
    mutating func closed() { shown = false; left = nil }

    /// Whether `p` lies on the lantern, whose place is known on one display (`at`, in the display `on`). It stands in every
    /// display's menu bar, as far from that one's right edge.
    static func isOn(_ p: NSPoint, at: NSRect, on: NSRect, displays: [NSRect]) -> Bool {
        displays.contains { d in
            NSRect(x: d.maxX - (on.maxX - at.minX), y: d.maxY - (on.maxY - at.minY), width: at.width, height: at.height).insetBy(dx: -2, dy: 0).contains(p)
                || d == on && at.insetBy(dx: -2, dy: 0).contains(p)
        }
    }
    @MainActor static func isOn(_ p: NSPoint, _ b: NSStatusBarButton?) -> Bool {
        guard let b, let w = b.window else { return false }
        var at = w.convertToScreen(b.convert(b.bounds, to: nil))
        guard let on = (w.screen ?? NSScreen.screens.first { $0.frame.intersects(at) })?.frame else { return at.contains(p) }
        // up to the very edge of the display: that is where a pointer thrown upwards comes to rest
        at.size.height = max(at.height, on.maxY - at.minY + 1)
        return isOn(p, at: at, on: on, displays: NSScreen.screens.map(\.frame))
    }
}

@MainActor
final class PopoverPanel: NSObject, NSWindowDelegate {
    private let store: Store
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var lantern: StatusLantern?
    /// Built when it is first opened.
    private var window: Floating?
    private var card: PopoverCard?
    private var turn = LanternTurn()
    private var shown: Bool { turn.shown }
    private var outsideClicks: Any?
    private var observers: [NSObjectProtocol] = []
    private var bag = Set<AnyCancellable>()
    private var pending = false
    private var ageing: DispatchWorkItem?
    /// Room for the shadow. None above: the menu bar is there, and what is clear must not take its clicks.
    static let around = NSEdgeInsets(top: 4, left: 64, bottom: 90, right: 64)   // design-lint:allow as far as the shadow reaches

    init(store: Store) {
        self.store = store
        super.init()
        store.closePopover = { [weak self] in self?.hide() }
        guard let b = item.button else { return }
        b.target = self
        b.action = #selector(pressed)
        b.sendAction(on: [.leftMouseDown, .rightMouseDown])
        lantern = StatusLantern(button: b, store: store)
    }

    @objc private func pressed() {
        let e = NSApp.currentEvent
        switch turn.pressed(menu: e?.type == .rightMouseDown || e?.modifierFlags.contains(.control) == true, at: e?.timestamp ?? ProcessInfo.processInfo.systemUptime) {
        case .open: show()
        case .close: close()
        case .nothing: break
        case .menu:
            close()
            guard let b = item.button else { return }
            PopoverMenu.make(store).popUp(positioning: nil, at: NSPoint(x: 0, y: b.isFlipped ? b.bounds.maxY + 6 : -6), in: b)
        }
    }

    // MARK: Open and close

    private func show() {
        store.setPopoverOpen(true)
        let facts = PopoverFacts.gather(store), low = (item.button?.window?.screen ?? .main).map { $0.visibleFrame.height < 780 } ?? false
        if let card { card.isLow = low; card.show(facts) } else { build(facts, low: low) }
        guard let window, let card else { return }
        place()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        KeyboardNav.end()
        (window.contentView as? PopoverSheet)?.open(true)
        item.button?.highlight(true)
        follow()
    }

    private func build(_ facts: PopoverFacts, low: Bool) {
        let w = Floating(contentRect: NSRect(x: 0, y: 0, width: PopoverCard.width, height: 300), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
        w.level = .statusBar
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        w.isMovable = false; w.hidesOnDeactivate = false
        w.animationBehavior = .none
        w.title = AppName.shown
        w.delegate = self
        w.onEscape = { [weak self] in self?.hide() }
        w.onArrow = { [weak self] by in self?.card?.move(by) ?? false }
        let c = PopoverCard(facts, isLow: low)
        c.onAct = { [weak self] act, from in self?.does(act, from) }
        c.onHeight = { [weak self] in if self?.shown == true { self?.place() } }
        w.contentView = PopoverSheet(c)
        window = w
        card = c
    }

    func hide() {
        guard shown else { return }
        turn.closed()
        close()
    }
    /// Away with it; `turn` knows already.
    private func close() {
        guard outsideClicks != nil || !observers.isEmpty else { return }
        if let m = outsideClicks { NSEvent.removeMonitor(m); outsideClicks = nil }
        observers.forEach(NotificationCenter.default.removeObserver); observers = []
        bag = []
        ageing?.cancel(); ageing = nil
        item.button?.highlight(false)
        MTip.hide()
        (window?.contentView as? PopoverSheet)?.open(false) { [weak self] in
            guard let self, !self.shown else { return }
            self.window?.orderOut(nil)
            self.store.setPopoverOpen(false)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // It stays while a menu or a question of ours is open.
        if NSApp.modalWindow == nil, NSApp.isActive == false { elsewhere(NSEvent.mouseLocation, held: true) }
    }

    /// Under the lantern, its right edge in line with it, never off the screen. The top stays when the height changes.
    private func place() {
        guard let window, let card, let b = item.button, let bw = b.window else { return }
        let at = bw.convertToScreen(b.convert(b.bounds, to: nil)), screen = bw.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let top = at.minY - 4, h = min(card.height, top - screen.minY - 8), w = PopoverCard.width, m = Self.around
        var x = at.maxX - w + 12
        x = min(max(x, screen.minX + 6), screen.maxX - w - 6)
        window.setFrame(NSRect(x: x - m.left, y: top - h - m.bottom, width: w + m.left + m.right, height: h + m.top + m.bottom), display: true)
    }

    /// `held`: it is about a click only while a button is down (the keyboard can bring another app forward, too).
    private func elsewhere(_ p: NSPoint, _ when: TimeInterval = ProcessInfo.processInfo.systemUptime, held: Bool = false) {
        let on = LanternTurn.isOn(p, item.button) && (!held || NSEvent.pressedMouseButtons != 0)
        if turn.elsewhere(onLantern: on, at: when) { close() }
    }

    // MARK: While it is open

    private func follow() {
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            let at = NSEvent.mouseLocation, when = e.timestamp
            Task { @MainActor in self?.elsewhere(at, when) }
        }
        let nc = NotificationCenter.default
        // What was chosen brings up the app's own window: out of its way.
        observers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { if let w = note.object as? NSWindow, w === MainWindowController.existing?.window { self?.hide() } }
        })
        for n in [DataSpine.didChange, AccountPrefs.didChange, ProjectNames.didChange, AccountLogin.didChange, UsageLook.didChange] {
            observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.lookSoon() } })
        }
        store.objectWillChange.sink { [weak self] _ in self?.lookSoon() }.store(in: &bag)
        age()
    }
    private func lookSoon() {
        guard shown, !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = false
                if self.shown { self.card?.show(PopoverFacts.gather(self.store)) }
            }
        }
    }
    /// "3m" becomes "4m": looked at every half minute, only while it is open.
    private func age() {
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { guard let self, self.shown else { return }; self.lookSoon(); self.age() } }
        ageing = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)
    }

    // MARK: What is pressed

    private func does(_ act: PopoverCard.Act, _ from: NSView) { Self.does(act, from, store, card) { [weak self] in self?.hide() } }

    /// Without the panel, for the checks: `hide` closes it.
    static func does(_ act: PopoverCard.Act, _ from: NSView, _ store: Store, _ card: PopoverCard?, hide: () -> Void) {
        func account(_ id: String) -> Account? { store.accounts.first { $0.id == id } }
        /// The window may be open behind another app, or in the Dock: what opens in it has to be seen.
        func window() -> MainWindowController { hide(); let wc = MainWindowController.shared; wc.present(); return wc }
        switch act {
        case .session(let id): window().select(id)
        case .account(let id):
            let wc = window()
            if account(id).flatMap(AccountLogin.problem) != nil { Commands.run(.accounts); return }
            wc.presentSheet("usage", filter: ActivityFilter(accountId: id), from: nil)
        case .logIn(let id):
            guard let a = account(id) else { return }
            hide()
            Welcome.logIn(a)
        case .folders(let id): if let a = account(id) { Actions.showFolderMenu(a, recent: store.recentFolders) }
        case .outside: _ = window(); Commands.run(.palette)
        case .awake:
            store.awake.toggle()
            // It may have refused: the switch says what is true.
            let now = PopoverFacts.gather(store)
            card?.show(now)
            card?.isAwake(now)
        case .usage: _ = window(); Commands.run(.usage)
        case .newSession: _ = window(); Commands.run(.newSession)
        case .open: _ = window()
        case .menu: PopoverMenu.make(store).popUp(positioning: nil, at: NSPoint(x: 0, y: from.bounds.maxY + 4), in: from)
        }
    }
}

/// What is rarely needed: everything that has to be reachable while the window is closed and the app has no menu bar.
@MainActor
enum PopoverMenu {
    static func make(_ store: Store) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        func add(_ title: String, _ icon: String? = nil, on: Bool = false, _ run: @escaping () -> Void) {
            let i = Item(title, run)
            i.image = icon.map { Art.nsImage($0, size: 16) }
            i.state = on ? .on : .off
            m.addItem(i)
        }
        func command(_ id: Commands.ID, _ title: String? = nil) {
            let c = Commands[id]
            add(title ?? c.name + (c.asks ? "…" : ""), c.icon) { store.closePopover(); MainWindowController.shared.present(); Commands.run(id) }
        }
        add("Open \(AppName.shown)", "home") { store.closePopover(); MainWindowController.shared.present() }
        command(.newSession)
        m.addItem(.separator())
        for id in [Commands.ID.settings, .accounts, .activity, .firstSteps] { command(id) }
        m.addItem(.separator())
        // Only for an account's folders in the popover: every other session starts in the window.
        if Actions.offersTerminal { add("Open an account’s folders in Terminal", on: Actions.inTerminal) { Actions.inTerminal.toggle() } }
        if AwakeController.isOwner { add("Keep the Mac awake", on: store.awake.isOn) { store.awake.toggle() } }
        if AppCopy.isInstalled { add("Open at login", on: store.launchAtLogin) { store.launchAtLogin.toggle() } }
        m.addItem(.separator())
        add("Quit \(StatusFacts.name(isPreview: AppCopy.isPreviewBundle))") { NSApp.terminate(nil) }
        return m
    }

    private final class Item: NSMenuItem {
        private let run: () -> Void
        init(_ title: String, _ run: @escaping () -> Void) {
            self.run = run
            super.init(title: title, action: #selector(fire), keyEquivalent: "")
            target = self
        }
        required init(coder: NSCoder) { fatalError() }
        @objc private func fire() { run() }
    }
}

// MARK: - The paper it is on

/// Raised paper with the card on it, cut to its corners; what doesn't fit on the screen scrolls.
@MainActor
final class PopoverSheet: NSView {
    private let paper = MPaper(lift: .floating), clip = PaperClip(radius: DT.Radius.sheet), scroll = NSScrollView()
    private let card: PopoverCard

    init(_ card: PopoverCard) {
        self.card = card
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = card
        addSubview(paper)
        addSubview(clip)
        clip.addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let m = PopoverPanel.around, r = NSRect(x: m.left, y: m.top, width: max(0, bounds.width - m.left - m.right), height: max(0, bounds.height - m.top - m.bottom))
        paper.frame = r
        clip.frame = r
        scroll.frame = clip.bounds
        card.frame = NSRect(x: 0, y: 0, width: r.width, height: max(card.height, r.height))
    }
    private let way = Traveller()
    /// Out of its lantern and back, as a menu does (`MOverlayHost.open`): turned round on the way it goes on from there.
    func open(_ on: Bool, _ then: (() -> Void)? = nil) {
        guard let layer else { then?(); return }
        let time = Calm.on ? DT.Motion.quick : on ? DT.Motion.menu : DT.Motion.menuOut, k = Double(DT.Motion.menuScale)
        let at = CGPoint(x: bounds.maxX - PopoverPanel.around.right - 24, y: PopoverPanel.around.top)
        way.go(from: [on ? 0 : 1], to: [on ? 1 : 0], over: time, holds: !on, clock: layer) { f, s in
            layer.play("opacity", f.map { Travel.ease($0[0], 0, 0.85) }, s)
            if !Calm.on { layer.play("sublayerTransform", f.map { n in
                let q = k + (1 - k) * n[0]
                return NSValue(caTransform3D: CATransform3DScale(CATransform3DMakeTranslation(at.x * (1 - q), at.y * (1 - q), 0), q, q, 1))
            }, s) }
        }
        guard let then else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + time) { MainActor.assumeIsolated { then() } }
    }

    /// The shadow's room is not the popover's.
    override func hitTest(_ p: NSPoint) -> NSView? {
        let v = super.hitTest(p)
        return v === self || v === paper || v === clip ? nil : v
    }
}

@MainActor
private final class Floating: NSPanel {
    var onEscape: (() -> Void)?
    var onArrow: ((Int) -> Bool)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 125 where onArrow?(1) == true, 126 where onArrow?(-1) == true: return
        case 53: onEscape?()
        default: super.keyDown(with: e)
        }
    }
}
