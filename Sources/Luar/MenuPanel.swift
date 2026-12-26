import AppKit
import Combine
import SwiftUI

/// The menu bar icon and the panel under it. A borderless, fully transparent panel, so the
/// glass tiles float over the desktop the way Control Center's modules do.
@MainActor
final class MenuPanel: NSObject, NSWindowDelegate {
    private let store: Store
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel: Panel
    private var bag = Set<AnyCancellable>()
    private var outsideClicks: Any?
    private var keyWindowWatch: NSObjectProtocol?
    private var turn = LanternTurn()
    private var shown: Bool { turn.shown }

    init(store: Store) {
        self.store = store
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.hide() }

        let root = PopoverView(onSize: { [weak self] size in self?.fit(size) })
            .environmentObject(store)
            .modifier(ThemeRoot())
        let host = FirstClickHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host

        store.closePopover = { [weak self] in self?.hide() }

        item.button?.target = self
        item.button?.action = #selector(toggle)
        store.$menuBarImage
            .sink { [weak self] img in
                self?.item.button?.image = img
                self?.item.button?.title = img == nil ? AppName.shown : ""
            }
            .store(in: &bag)
        // The store draws the menu bar image only once there is an item to show it.
        store.enableMenuBar()
    }

    @objc private func toggle() {
        switch turn.pressed(menu: false, at: NSApp.currentEvent?.timestamp ?? ProcessInfo.processInfo.systemUptime) {
        case .open: show()
        case .close: close()
        case .menu, .nothing: break
        }
    }

    private func show() {
        store.setPopoverOpen(true)
        place(size: panel.frame.size)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.16; panel.animator().alphaValue = 1 }
        item.button?.highlight(true)
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            let at = NSEvent.mouseLocation, when = e.timestamp
            Task { @MainActor in self?.elsewhere(at, when) }
        }
        // Starting a session (the + button, the folder menu) or opening a tab brings up Mochi's own
        // window; get out of its way. Mochi becomes active then, so windowDidResignKey won't hide us.
        keyWindowWatch = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil,
                                                                queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let w = note.object as? NSWindow, w !== self.panel,
                      w === MainWindowController.existing?.window else { return }
                self.hide()
            }
        }
    }

    private func hide() {
        guard shown else { return }
        turn.closed()
        close()
    }
    private func elsewhere(_ p: NSPoint, _ when: TimeInterval = ProcessInfo.processInfo.systemUptime, held: Bool = false) {
        let on = LanternTurn.isOn(p, item.button) && (!held || NSEvent.pressedMouseButtons != 0)
        if turn.elsewhere(onLantern: on, at: when) { close() }
    }
    private func close() {
        if let m = outsideClicks { NSEvent.removeMonitor(m); outsideClicks = nil }
        if let o = keyWindowWatch { NotificationCenter.default.removeObserver(o); keyWindowWatch = nil }
        item.button?.highlight(false)
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.12; panel.animator().alphaValue = 0 }) { [weak self] in
            Task { @MainActor in
                guard let self, !self.shown else { return }
                self.panel.orderOut(nil)
                self.store.setPopoverOpen(false)
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // Leaves the panel up while our own folder menu or an alert is showing.
        if NSApp.modalWindow == nil, NSApp.isActive == false { elsewhere(NSEvent.mouseLocation, held: true) }
    }

    /// Content changed size, for example a tile expanded: keep the top edge pinned under the menu bar.
    private func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != panel.frame.size else { return }
        place(size: size)
    }

    private func place(size: CGSize) {
        guard let button = item.button, let bw = button.window else { return }
        let anchor = bw.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = bw.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        // Right edge lines up with the icon, like Control Center, but never off screen.
        var x = anchor.maxX - size.width + 12
        x = min(max(x, screen.minX + 6), screen.maxX - size.width - 6)
        let top = anchor.minY - 4
        panel.setFrame(NSRect(x: x, y: top - size.height, width: size.width, height: size.height), display: true)
    }
}

private final class Panel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// Buttons respond on the first click even when the panel isn't focused yet.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

