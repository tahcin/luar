import AppKit
import Darwin
import SwiftTerm

/// Paces terminal resizes so the grid, the pty winsize and the program's own layout change together.
///
/// Before: SwiftTerm resized its grid on every frame change (once per display frame during a window
/// drag, synchronously for everything else: sidebar or side panel toggles, split dividers, full
/// screen), and each grid change went straight to the pty (TIOCSWINSZ, so SIGWINCH). Claude Code got
/// a SIGWINCH per frame and repainted its whole UI for each, while SwiftTerm reflowed the buffer
/// under it, so a repaint laid out for one width landed on a grid that had already moved on: jank,
/// wrapped or duplicated rows, and a Metal surface stretched between frames.
///
/// Now the container applies a new terminal frame only when the coordinator allows it; in between,
/// the current grid stays pinned top-left in the container, clipped when the container shrank or with
/// background beyond it when it grew. Each applied frame resizes the grid once and the pty follows at
/// once, so the program never draws for a width the grid doesn't have:
/// - alternate screen (Claude's default fullscreen UI): live, at most once per `interval` (100 ms;
///   the first change of a burst at once, the last always);
/// - main screen: once per gesture (end of the window drag, or `settleDelay` after the last change),
///   because every main-screen resize reflows the buffer under a program that redraws in place.
///
/// Every size source goes through Container.layoutTerminal, so window drags, panel toggles, split
/// dividers and full screen are all paced the same way; nothing else has to call anything. A host
/// with a drag of its own (split dividers) may bracket it with `TerminalCore.beginLiveResize()` /
/// `endLiveResize()` so it is treated like a window drag (main screen resized once, at mouse-up,
/// rather than whenever the pointer pauses), or call `flushPendingResize()` to apply a held-back size.
@MainActor
final class ResizeCoordinator {
    // MARK: Knobs

    /// Minimum gap between two grid (and pty) resizes while the size keeps changing.
    nonisolated(unsafe) static var interval: TimeInterval =
        (ProcessInfo.processInfo.environment["MOCHI_RESIZE_INTERVAL_MS"].flatMap(Double.init) ?? 100) / 1000
    /// Main screen: quiet time after the last size change before it is applied (outside a window
    /// live resize). Longer than `interval`.
    nonisolated(unsafe) static var settleDelay: TimeInterval = 0.12
    /// An isolated main-screen width change (split, close pane, side panel) reflows the whole
    /// scrollback synchronously inside SwiftTerm: 40–130 ms with 4,000 lines (r1-perf P1-3). Run in the
    /// layout pass, that stall lands before the commit, so the click shows nothing until it ends. It
    /// is applied from a timer instead, which always fires after this turn's commit: the new layout is
    /// on screen first (the old grid pinned top-left for that frame), then the reflow runs.
    nonisolated(unsafe) static var reflowDelay: TimeInterval = 0.001
    /// MOCHI_RESIZE_PASSTHROUGH=1: the old behaviour (every frame change resizes the grid and the pty,
    /// the Metal surface stretches during a drag), for before/after measurements.
    nonisolated(unsafe) static var passthrough = ProcessInfo.processInfo.environment["MOCHI_RESIZE_PASSTHROUGH"] == "1"

    // MARK: Stats (debug control `winch`)

    struct Stats {
        var gridChanges = 0
        /// TIOCSWINSZ calls that changed the pty's size (each one is a SIGWINCH).
        var ptyResizes = 0
        var resizeTimes: [CFTimeInterval] = []
        var liveResizes = 0
        /// Frame changes held back to a later slot.
        var deferred = 0
    }
    static var stats = Stats()

    static func resetStats() { stats = Stats() }

    // MARK: State

    private weak var view: MochiTerminalView?
    private var liveDepth = 0
    private var timer: Timer?
    private var pendingApply: (() -> Void)?
    private var lastResizeAt: CFTimeInterval = -.infinity
    private var lastRequestAt: CFTimeInterval = -.infinity
    private var force = false

    init(view: MochiTerminalView?) {
        self.view = view
    }

    var inLiveResize: Bool { liveDepth > 0 }

    // MARK: Frame pacing (Container.layoutTerminal)

    /// Asked by the container when the terminal's size should change: true to apply it now.
    ///
    /// Alternate screen (Claude's default fullscreen UI, vim, less): nothing reflows there and the
    /// program repaints the whole screen, so the size follows live, at most once per `interval`.
    ///
    /// Main screen: every grid change reflows the buffer, and a program that redraws its live region
    /// in place on SIGWINCH (Claude Code's classic renderer, zsh's prompt) moves the cursor up by the
    /// row count it drew at the old width, which the reflow just changed: each resize mid-drag left
    /// a few duplicated rows behind. So the main screen changes size once per gesture: at the end of
    /// a window live resize, after `settleDelay` of quiet for anything else (divider drags, panel
    /// animations), or at once for an isolated change.
    /// `reflow`: the width changes on the main screen, so SwiftTerm reflows the scrollback.
    func mayResizeNow(mainScreen: Bool, reflow: Bool = false) -> Bool {
        let now = CACurrentMediaTime()
        let quiet = now - lastRequestAt >= Self.interval
        lastRequestAt = now
        reflowAfterCommit = false
        if Self.passthrough || force { return true }
        guard timer == nil else { return false }
        if mainScreen {
            guard !inLiveResize && quiet else { return false }
            if reflow { reflowAfterCommit = true; return false }
            return true
        }
        return now - lastResizeAt >= Self.interval - 0.002
    }

    /// Set when `mayResizeNow` held back an isolated reflow only to let the commit go first.
    private var reflowAfterCommit = false
    /// The pending timer is that after-commit reflow.
    private var reflowTimerArmed = false

    /// The container just applied a new terminal size.
    func didResize() {
        lastResizeAt = CACurrentMediaTime()
        cancelPending()
    }

    /// The size change was held back: `apply` (which re-lays out from the container's bounds at that
    /// time) runs at the next slot.
    func deferResize(mainScreen: Bool, _ apply: @escaping () -> Void) {
        Self.stats.deferred += 1
        pendingApply = apply
        if mainScreen {
            // Another layout pass in the same turn while the after-commit reflow is armed: keep that
            // timer (only the apply is replaced below), don't fall back to the 120 ms settle.
            let keepReflowTimer = reflowTimerArmed && timer != nil && !inLiveResize
            if !keepReflowTimer {
                timer?.invalidate()
                timer = nil
                reflowTimerArmed = false
            }
            // During a window live resize the main screen waits for viewDidEndLiveResize.
            if !inLiveResize {
                if reflowAfterCommit || (reflowTimerArmed && timer != nil) {
                    // Applied as-is when the timer fires (not re-paced: it was isolated and quiet).
                    pendingApply = { [weak self] in
                        self?.force = true
                        apply()
                        self?.force = false
                    }
                    if timer == nil {
                        schedule(after: Self.reflowDelay)
                        reflowTimerArmed = true
                    }
                } else {
                    schedule(after: Self.settleDelay)
                }
            }
            reflowAfterCommit = false
        } else if timer == nil {
            schedule(after: lastResizeAt + Self.interval - CACurrentMediaTime())
        }
    }

    /// The terminal already has the size the container wants.
    func settled() { cancelPending() }

    /// Applies a held-back size now.
    func flush() {
        guard let apply = pendingApply else { return }
        cancelPending()
        force = true
        apply()
        force = false
    }

    private func schedule(after delay: TimeInterval) {
        let t = Timer(timeInterval: max(0.001, delay), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                self.reflowTimerArmed = false
                let apply = self.pendingApply
                self.pendingApply = nil
                apply?()
            }
        }
        // Common modes: a window live resize runs AppKit's event-tracking run loop mode.
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func cancelPending() {
        timer?.invalidate()
        timer = nil
        reflowTimerArmed = false
        pendingApply = nil
    }

    // MARK: Live resize

    func liveResizeBegan() {
        liveDepth += 1
        if liveDepth == 1 { Self.stats.liveResizes += 1 }
    }

    func liveResizeEnded() {
        guard liveDepth > 0 else { return }
        liveDepth -= 1
        guard liveDepth == 0 else { return }
        flush()
        // SwiftTerm queues a size set during a live resize for its next frame. Outside the live
        // resize setFrameSize is synchronous: apply the final grid (and pty size) now.
        if let view { view.setFrameSize(view.frame.size) }
    }

    /// The container left its window, possibly mid-drag (no viewDidEndLiveResize will come).
    func leftWindow() {
        liveDepth = 0
        flush()
    }

    // MARK: pty

    /// The grid changed size (DelegateProxy.sizeChanged): tell the pty. Grid changes are already
    /// paced by the frame pacing above, so this goes straight through.
    static func gridChanged(_ view: MochiTerminalView) {
        stats.gridChanges += 1
        send(view)
    }

    private static func send(_ view: MochiTerminalView) {
        let before = view.channel?.windowSize()
        // The ioctl happens only when the grid differs from what the pty has.
        view.syncPtySize()
        if let before, let after = view.channel?.windowSize(),
           before.ws_col != after.ws_col || before.ws_row != after.ws_row {
            stats.ptyResizes += 1
            stats.resizeTimes.append(CACurrentMediaTime())
            if stats.resizeTimes.count > 4096 { stats.resizeTimes.removeFirst(2048) }
        }
    }

    /// `winch` reply: totals plus the pty resize rate over the last `window` seconds.
    static func report(window: TimeInterval = 5) -> String {
        let now = CACurrentMediaTime()
        let recent = stats.resizeTimes.filter { now - $0 <= window }
        var gaps: [Double] = []
        for (a, b) in zip(recent, recent.dropFirst()) { gaps.append((b - a) * 1000) }
        let span = (recent.last ?? 0) - (recent.first ?? 0)
        let rate = recent.count > 1 && span > 0 ? Double(recent.count - 1) / span : 0
        return String(format: "grid_changes=%d pty_resizes=%d deferred=%d live_resizes=%d recent=%d rate_per_s=%.1f min_gap_ms=%.0f passthrough=%@ interval_ms=%.0f",
                      stats.gridChanges, stats.ptyResizes, stats.deferred, stats.liveResizes, recent.count, rate,
                      gaps.min() ?? 0, passthrough ? "yes" : "no", interval * 1000)
    }
}

/// The view that holds a terminal view and owns its coordinator (SwiftTermCore's Container).
@MainActor
protocol ResizeCoordinatorHost: NSView {
    var resizeCoordinator: ResizeCoordinator { get }
}

// MARK: - Metal surface during a resize

extension MochiTerminalView {
    /// SwiftTerm draws Metal frames on its own render thread into a CAMetalLayer, so when the view
    /// grows or shrinks the compositor shows the layer at its new size a frame or two before a
    /// drawable of that size arrives. With the default gravity (resize) the old frame is stretched
    /// to fit: the text smears sideways during a drag. Pinning the contents to the top-left shows
    /// the old frame at its real size (cropped, or with background beyond it) until the new one lands.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        Self.pinMetalContents(subview)
    }

    static func pinMetalContents(_ view: NSView) {
        guard !ResizeCoordinator.passthrough, view.layer is CAMetalLayer else { return }
        view.layerContentsPlacement = .topLeft
    }
}

// MARK: - TerminalCore hooks

extension SwiftTermCore {
    /// A host-driven drag that isn't a window live resize (a split divider). Optional: every size
    /// change is paced anyway; this only pairs with `endLiveResize()`.
    func beginLiveResize() {
        (view as? ResizeCoordinatorHost)?.resizeCoordinator.liveResizeBegan()
    }

    /// Ends `beginLiveResize()`: the final size is applied (grid + pty) at once.
    func endLiveResize() {
        (view as? ResizeCoordinatorHost)?.resizeCoordinator.liveResizeEnded()
    }

    /// Applies a size held back by the pacing now (e.g. right after a panel animation completes).
    func flushPendingResize() {
        (view as? ResizeCoordinatorHost)?.resizeCoordinator.flush()
    }
}

// MARK: - Debug control: resize

extension DebugControl {
    /// resize <w> <h>            window setFrame, top-left fixed (not a live resize)
    /// livedrag <from> <to> <ms> [period-ms] [sim]
    ///                           drags the window's right edge back and forth between widths `from` and
    ///                           `to` for `ms`, one full cycle per `period-ms` (default 1000), at 60 Hz.
    ///                           Synthesized mouse events through AppKit's real live-resize tracking
    ///                           (viewWillStartLiveResize, inLiveResize, viewDidEndLiveResize); `sim`
    ///                           instead steps setFrame inside hand-sent live-resize notifications.
    ///                           Replies at once; the drag runs on.
    /// buffer <id|cur> <path>    writes the main-screen buffer (with scrollback) to <path>
    /// winch [reset | <seconds>] grid changes, pty resizes (SIGWINCH) and their rate over the last
    ///                           <seconds> (default 5)
    static func handleResize(_ cmd: String, _ parts: [String], _ wc: MainWindowController) -> String {
        let words = parts.dropFirst().joined(separator: " ").split(separator: " ").map(String.init)
        let nums = words.compactMap(Double.init)
        switch cmd {
        case "winch":
            if words.first == "reset" { ResizeCoordinator.resetStats(); return "ok" }
            return ResizeCoordinator.report(window: nums.first ?? 5)
        case "resize":
            guard nums.count >= 2, let window = wc.window else { return "error: resize <w> <h>" }
            let f = window.frame
            window.setFrame(NSRect(x: f.minX, y: f.maxY - nums[1], width: nums[0], height: nums[1]), display: true)
            return frameReport(window)
        case "buffer":
            // buffer <id|cur> <path>: the whole normal (main-screen) buffer, scrollback included, as text
            guard words.count >= 2 else { return "error: buffer <id> <path>" }
            let tab = words[0] == "cur" ? wc.tabs.selected
                : wc.tabs.tabs.first { $0.id.uuidString.lowercased().hasPrefix(words[0].lowercased()) }
            guard let core = tab?.core as? SwiftTermCore else { return "error: no such tab" }
            let data = core.terminalView.getBufferAsData(kind: .normal)
            do { try data.write(to: URL(fileURLWithPath: words[1])) } catch { return "error: \(error)" }
            let alt = core.terminalView.terminalInputStateSnapshot()?.isAlternateBuffer ?? false
            return "ok bytes=\(data.count) alternate=\(alt)"
        case "frame":
            return wc.window.map(frameReport) ?? "error: no window"
        case "livedrag":
            guard nums.count >= 3, let window = wc.window else { return "error: livedrag <from-w> <to-w> <ms> [period-ms] [sim]" }
            LiveDrag.run(window: window, from: nums[0], to: nums[1], duration: nums[2] / 1000,
                         period: (nums.count > 3 ? nums[3] : 1000) / 1000, simulated: words.contains("sim"))
            return "ok"
        default:
            return "error: unknown resize command"
        }
    }

    /// "ok <w>x<h> top-left <x>,<y>" in screen points with y measured down from the top of the main
    /// screen, i.e. the crop rectangle in a `screencapture` of that screen.
    private static func frameReport(_ window: NSWindow) -> String {
        let f = window.frame
        let top = (NSScreen.screens.first?.frame.height ?? 0) - f.maxY
        return String(format: "ok %.0fx%.0f top-left %.0f,%.0f", f.width, f.height, f.minX, top)
    }
}

@MainActor
private enum LiveDrag {
    static func run(window: NSWindow, from: CGFloat, to: CGFloat, duration: TimeInterval, period: TimeInterval, simulated: Bool) {
        // Shown for screenshots without activating the app: a test instance must never take the person's
        // keyboard focus.
        window.orderFrontRegardless()
        let f0 = window.frame
        window.setFrame(NSRect(x: f0.minX, y: f0.minY, width: from, height: f0.height), display: true)
        let frame = window.frame
        let start = CACurrentMediaTime()
        func width(at t: TimeInterval) -> CGFloat {
            let phase = min(t, duration) / period * 2 * .pi
            return from + (to - from) * CGFloat(1 - cos(phase)) / 2
        }
        if simulated {
            func walk(_ v: NSView, _ body: (NSView) -> Void) { body(v); v.subviews.forEach { walk($0, body) } }
            if let root = window.contentView { walk(root) { $0.viewWillStartLiveResize() } }
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { t in
                MainActor.assumeIsolated {
                    let el = CACurrentMediaTime() - start
                    window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width(at: el), height: frame.height), display: true)
                    if el >= duration {
                        t.invalidate()
                        if let root = window.contentView { walk(root) { $0.viewDidEndLiveResize() } }
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            return
        }
        // Right edge, mid-height, in window coordinates. AppKit's resize tracking loop dequeues the
        // events we post from a common-modes timer, so it runs exactly as a user drag would.
        let y = frame.height / 2
        let x0 = frame.width - 1
        func event(_ type: NSEvent.EventType, x: CGFloat) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { t in
            MainActor.assumeIsolated {
                let el = CACurrentMediaTime() - start
                let x = x0 + width(at: el) - from
                if let e = event(.leftMouseDragged, x: x) { NSApp.postEvent(e, atStart: false) }
                if el >= duration {
                    t.invalidate()
                    if let up = event(.leftMouseUp, x: x) { NSApp.postEvent(up, atStart: false) }
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        DispatchQueue.main.async {
            if let down = event(.leftMouseDown, x: x0) { window.sendEvent(down) }
        }
    }
}
