import AppKit

/// The seam between Mochi and whatever terminal library draws a session (spec section 3: SwiftTerm
/// now, libghostty-vt possibly later). Everything outside SwiftTermCore.swift talks to this only.
///
/// Performance contract (spec 6a): a core keeps parsing its pty while detached, but draws nothing.
/// Only the one core shown in the window is attached; attaching forces one full redraw.
@MainActor
protocol TerminalCore: AnyObject {
    /// The view to put in the window. Only add it to a window while attached.
    var view: NSView { get }
    var delegate: TerminalCoreDelegate? { get set }

    /// Spawns the pty and its process. Called once. The fork may run off main: `shellPid` is 0 until
    /// the delegate's `terminal(_:spawned:)`; `send`/`paste` before then are queued, and `isRunning`
    /// is already true.
    func start(_ launch: Launch)
    /// Runs `body` once the process exists (immediately when it already does).
    func whenSpawned(_ body: @escaping () -> Void)
    /// pid of the process started on the pty (the login shell), 0 before it exists.
    var shellPid: pid_t { get }
    var isRunning: Bool { get }

    /// Text typed as if by the user (no bracketed paste).
    func send(_ text: String)
    /// Text pasted through the real paste path (bracketed when the program asked for it).
    func paste(_ text: String)
    /// SIGHUP to the pty's process group, like closing a terminal tab.
    func terminate()

    /// True while the view is in the window. False stops all drawing; true redraws once in full.
    func setAttached(_ attached: Bool)
    func focus()

    func apply(_ theme: TerminalTheme)
    /// Plain text of the visible rows, for tests and the inspector.
    func visibleText() -> String
    /// ⌘K: clear scrollback and screen, like Terminal.app.
    func clearScrollback()
    /// ⌘F: show the library's find bar if it has one.
    func showFind()

    // MARK: Command blocks (spec 4). Additive: every member has a default in the extension below.

    /// Commands run at an integrated shell prompt, oldest first (capped). Empty without shell
    /// integration.
    var commandBlocks: [CommandBlock] { get }
    /// The last of them, for lists that ask often.
    var lastCommand: CommandBlock? { get }
    /// Its size in cells, and whether a full-screen program has the screen. nil before it exists.
    var grid: TerminalGrid? { get }
    /// The block overlay (CommandBlocksOverlay) registers here for change and scroll notices. Weak.
    var blockObserver: CommandBlockObserver? { get set }
    /// Where the visible rows sit, for drawing block chrome over the view. nil before start.
    func blockViewport() -> BlockViewport?
    /// Text of absolute rows (soft-wrapped rows joined), for "Copy output". Rows no longer in the
    /// scrollback are skipped.
    func text(ofRows rows: Range<Int>) -> String
    /// "Copy output" for one block: its output rows, trailing blank lines dropped.
    func output(of block: CommandBlock) -> String
    /// Whether the block's command still stands on the screen or above it, letter for letter.
    func isOnScreen(_ block: CommandBlock) -> Bool
    /// Types the block's command at the prompt and runs it. False (nothing sent) unless the shell is
    /// idle at a prompt on the main screen.
    @discardableResult func rerun(_ block: CommandBlock) -> Bool

    // MARK: Resize pacing (ResizeCoordinator.swift). Additive: defaults below.

    /// Optional bracket for a host-driven drag that isn't a window live resize (split divider).
    /// Size changes are paced (≤10 grid/pty resizes a second) whether or not this is called.
    func beginLiveResize()
    /// Ends `beginLiveResize()`; the final size is applied immediately instead of in ≤100 ms.
    func endLiveResize()
    /// Applies a size change held back by the pacing now.
    func flushPendingResize()
    /// While detached: take the container size the view will have when shown (idle-time resize, so a
    /// switch never resizes). True when the grid changed.
    @discardableResult func prepareHidden(size: NSSize) -> Bool
}

extension TerminalCore {
    func whenSpawned(_ body: @escaping () -> Void) { body() }
    var commandBlocks: [CommandBlock] { [] }
    var lastCommand: CommandBlock? { commandBlocks.last }
    var grid: TerminalGrid? { nil }
    var blockObserver: CommandBlockObserver? {
        get { nil }
        set {}
    }
    func blockViewport() -> BlockViewport? { nil }
    func text(ofRows rows: Range<Int>) -> String { "" }
    func output(of block: CommandBlock) -> String { "" }
    func isOnScreen(_ block: CommandBlock) -> Bool { false }
    @discardableResult func rerun(_ block: CommandBlock) -> Bool { false }
    func beginLiveResize() {}
    func endLiveResize() {}
    func flushPendingResize() {}
    @discardableResult func prepareHidden(size: NSSize) -> Bool { false }
}

@MainActor
protocol TerminalCoreDelegate: AnyObject {
    func terminal(_ core: TerminalCore, titleChanged title: String)
    /// OSC 7 / OSC 1337 CurrentDir, when the shell reports it.
    func terminal(_ core: TerminalCore, directoryChanged path: String)
    /// OSC 7501 from Claude Code 2.1.295+: the fastest status signal (spec 5.2).
    func terminal(_ core: TerminalCore, statusChanged status: ClaudeStatus)
    /// Bell, OSC 9 (plain), OSC 99, OSC 777.
    func terminal(_ core: TerminalCore, notification: TerminalNotification)
    func terminal(_ core: TerminalCore, exited code: Int32?)
    /// The process exists (spawns run off main, so `shellPid` is 0 until this). Default: nothing.
    func terminal(_ core: TerminalCore, spawned pid: pid_t)
    /// Something changed that has no event of its own (SwiftTermCore.reconnecting). Default: nothing.
    func terminalStateChanged(_ core: TerminalCore)
    /// A command started or finished at an integrated prompt, or blocks were dropped (⌘K, `clear`).
    func terminal(_ core: TerminalCore, blocksChanged blocks: [CommandBlock])
    /// The user Cmd-clicked a link or a file path in the output (R2). The host routes it through
    /// OpenRouter: web links to the external browser, files to the side panel.
    func terminal(_ core: TerminalCore, open target: OpenTarget)
}

extension TerminalCoreDelegate {
    func terminalStateChanged(_ core: TerminalCore) {}
    /// The pty's process exists now (spawns run off main): `core.shellPid` is valid from here.
    func terminal(_ core: TerminalCore, spawned pid: pid_t) {}
    func terminal(_ core: TerminalCore, blocksChanged blocks: [CommandBlock]) {}
    func terminal(_ core: TerminalCore, open target: OpenTarget) { OpenRouter.open(target) }
}

/// Gets block and viewport changes for drawing. Unlike the delegate (TabsModel), this is whoever draws
/// the shown core's chrome, so it is told about scrolling too (at most once per terminal frame).
@MainActor
protocol CommandBlockObserver: AnyObject {
    func commandBlocksChanged(_ core: TerminalCore)
    /// Scrolled (by the user or by output), resized, or switched between main and alternate screen.
    func commandViewportChanged(_ core: TerminalCore)
}

/// One command run at an integrated shell prompt (Warp-style block). Rows are absolute buffer rows:
/// scroll-invariant (they don't change as output scrolls or old scrollback is trimmed), the same
/// numbering as SwiftTerm's TerminalContentRowSnapshot.absoluteRow. The core re-anchors them after a
/// reflow (column change); rows trimmed out of the scrollback simply stop being visible.
struct CommandBlock: Equatable, Identifiable {
    let id: Int
    /// The command line as the shell ran it (may contain newlines).
    var command: String
    /// Folder the prompt was in (OSC 7), if known.
    var cwd: String?
    /// First row of the prompt the command was typed at.
    var promptRow: Int
    /// First row of output (the row after the command line).
    var outputStartRow: Int
    /// Row after the last output row (where the next prompt starts); nil while running.
    var endRow: Int?
    /// nil while running, or when the shell never reported one.
    var exitCode: Int32?
    var startedAt: Date
    var finishedAt: Date?

    var isRunning: Bool { finishedAt == nil }
    var failed: Bool { (exitCode ?? 0) != 0 }
    var outputRows: Range<Int> { outputStartRow..<max(outputStartRow, endRow ?? outputStartRow) }
}

struct TerminalGrid: Equatable { var cols: Int, rows: Int, isAlternate: Bool }

/// Where a core's visible rows are, in the core view's coordinates.
struct BlockViewport: Equatable {
    /// Absolute row shown at the top of the view.
    var topRow: Int
    /// Rows on screen.
    var rows: Int
    /// Height of one row in points.
    var cellHeight: CGFloat
    /// Distance from the top of the core view to the top of row 0 (the grid is top-aligned).
    var gridTop: CGFloat
    /// Width of the grid in points (the core view's width).
    var gridWidth: CGFloat
    /// Absolute row of the cursor (the live prompt or running command's last row).
    var cursorRow: Int
    /// Alternate screen (a full-screen program such as Claude or vim): no blocks are shown.
    var isAlternateScreen: Bool
    /// Scrolled back into history (not following the live screen).
    var isScrolledBack: Bool

    var visibleRows: Range<Int> { topRow..<(topRow + rows) }
}

/// What to run on a new pty. PtyHost turns this into argv + env.
struct Launch: Equatable {
    enum Kind: Equatable {
        /// `claude [--resume id]`, asking first or not as the person chose, then an interactive shell after it exits.
        case claude(resume: String?)
        /// A plain interactive login shell.
        case shell
    }
    var kind: Kind
    var cwd: String
    /// nil for the primary account (~/.claude); otherwise its directory, passed as CLAUDE_CONFIG_DIR.
    var configDir: String?
    var cols = 120
    var rows = 36
    /// Mochi's tab id, exported as MOCHI_SESSION_ID: the chrome-browser skill names its browser session
    /// after it, so two Mochi sessions never drive the same Chrome tab.
    var sessionId: String? = nil
    /// The session's id in mochi-ptyd when it isn't the tab's: a tab started over in place gets a new one each
    /// time, so nothing still on its way for the old session can reach the new one.
    var helperId: String? = nil
}

/// OSC 7501 decoded. `id` is "" for the main session; subagents have their agent id.
struct ClaudeStatus: Equatable {
    struct Record: Equatable {
        enum State: String { case idle, working, done, waiting, clear, unknown }
        var id: String
        var state: State
        var title: String?
        var message: String?
    }
    var records: [Record]
    var root: Record? { records.first { $0.id.isEmpty } }
    var agents: [Record] { records.filter { !$0.id.isEmpty && $0.state != .clear } }
}

struct TerminalNotification: Equatable {
    enum Source: String { case bell, osc9, osc99, osc777 }
    var source: Source
    var title: String?
    var body: String?
}

/// Colours and font for a terminal. Built from the window's design tokens.
struct TerminalTheme: Equatable {
    var font: NSFont
    var background: NSColor
    var foreground: NSColor
    var cursor: NSColor
    var selection: NSColor
    /// 16 ANSI colours, normal then bright.
    var ansi: [NSColor]
}
