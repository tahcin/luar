import AppKit
import Carbon.HIToolbox
import os
import SwiftTerm

/// TerminalCore backed by SwiftTerm's TerminalView (spec 3, 6a, 6b) and a PtyChannel: a pty Luar forks
/// itself, or a luar-ptyd session that outlives Luar (M6, PtyChannel.swift, PtydClient.swift).
///
/// `view` is a plain container. The SwiftTerm view lives inside it only while attached, so a detached
/// core is guaranteed to be out of every window (no draw(_:), no display link, no caret animation)
/// even if the host leaves the container in its view hierarchy. The pty keeps being read and parsed
/// on SwiftTerm's IO thread either way.
@MainActor
final class SwiftTermCore: TerminalCore {
    // MARK: Knobs (statics, read when a core is created / attached)

    /// Lines of scrollback per session (spec 6a: 2,000–5,000).
    nonisolated(unsafe) static var scrollbackLines = 5_000
    /// Metal for attached views (spec 6a). The M0.5 benchmark (spikes/swiftterm/bench-notes.md)
    /// measured a streaming pane at ~3x less CPU and ~6x fewer instructions on Metal. Read on every
    /// attach, so flipping it affects views as they are next shown.
    nonisolated(unsafe) static var useMetal = ProcessInfo.processInfo.environment["LUAR_NO_METAL"] == nil
    /// Session switch (spec 9b.1, "under one frame, no blank flash"): terminals shown before keep their Metal
    /// renderer while detached, with the rows and glyphs it has built, so showing one again costs 1–2 ms. A
    /// detached view draws nothing either way (out of the window: no display link, no render loop).
    ///
    /// 2026-12-25 (vendored patches shared-glyph-atlas, metal-surface-handover): what made a warm renderer
    /// expensive is shared now. The glyph atlases, shaped text and pipelines are one set for all sessions, and
    /// the surface (two or three images the size of the pane, 10 MB each) goes from the session that leaves the
    /// pane to the one that takes its place. A warm session is its rows, 1–2 MB, so all recent ones stay warm;
    /// before, a memory budget kept a few and dropped them after 90 s. Dropped: past `warmRendererLimit` (the
    /// longest unseen first), after `warmRendererTTL` unseen, all detached ones when the window closes or is
    /// minimised, the app hides, or memory pressure turns critical (`releaseWarmRenderers`), one per turn.
    nonisolated(unsafe) static var warmRendererLimit = ProcessInfo.processInfo.environment["LUAR_WARM_RENDERERS"].flatMap(Int.init) ?? 24
    /// How long a detached renderer stays warm unseen. Change it here.
    nonisolated static let defaultWarmRendererTTL: TimeInterval = 30 * 60
    /// LUAR_WARM_TTL: shorter, for Bench's footprint suite.
    nonisolated(unsafe) static var warmRendererTTL: TimeInterval = ProcessInfo.processInfo.environment["LUAR_WARM_TTL"].flatMap(Double.init) ?? defaultWarmRendererTTL
    /// Option sends ESC-prefixed keys (Claude Code uses Alt shortcuts such as Alt+B/F/P).
    nonisolated(unsafe) static var optionAsMeta = true
    /// Kitty graphics (spec 9c.4 I2). `t=f` (Claude Code sends its pictures by file path) takes a
    /// regular PNG or JPEG file of at most 20 MB that the user can read; every other file is refused
    /// with one reply (vendored patch kitty-file-transfer). `t=t` and `t=s` stay off, so nothing is
    /// ever deleted. Any program on the pty can show a readable image file, the same as kitty.
    ///
    /// Memory (vendored patch kitty-image-memory): pictures are decoded no larger than the cells they
    /// are placed in, at most 32 MB of decoded pixels per screen are held, and a picture that has
    /// been off screen for 10 s (or whose session is hidden) gives its pixels back; it is decoded
    /// again in the background, from its unchanged file or kept PNG bytes (8 MB per screen), when it
    /// is next shown. A file that is gone or changed draws as a quiet placeholder.
    nonisolated static let kittyGraphics = KittyGraphicsConfiguration(
        storageLimitBytesPerScreen: 32_000_000,
        localMediaPolicy: [.regularFiles],
        regularFileImageLimitBytes: 20 * 1024 * 1024,
        // LUAR_KITTY_MEMORY=0: upstream storage (no release, no downscale), for A/B benches.
        imageMemory: ProcessInfo.processInfo.environment["LUAR_KITTY_MEMORY"] == "0" ? nil : KittyImageMemoryPolicy(
            // LUAR_KITTY_GRACE: a shorter grace for the images self-test.
            offscreenGraceSeconds: ProcessInfo.processInfo.environment["LUAR_KITTY_GRACE"].flatMap(Double.init) ?? 10,
            encodedSourceLimitBytes: 8_000_000))

    /// Kitty image memory of this session (both screens), for Bench and the debug socket.
    func kittyMemoryStats() -> KittyGraphicsMemoryStats? {
        guard let t = terminalView.marks.terminal else { return nil }
        return t.terminalLock.withLock { t.kittyGraphicsMemoryStats() }
    }

    /// Gives back decoded picture pixels that can be decoded again: off-screen ones, or (`all`) also
    /// the ones on screen, which then decode in the background when the session is shown again.
    @discardableResult
    func releaseKittyImageMemory(all: Bool) -> Int {
        guard let t = terminalView.marks.terminal else { return 0 }
        let released = t.terminalLock.withLock { t.kittyGraphicsReleaseImageMemory(keepVisible: !all) }
        // Hidden: the view's last frame still holds the released pixels (its snapshot, CG crops).
        if released > 0 && !attached { terminalView.releaseKittyImageReferences() }
        return released
    }

    // MARK: State

    let view: NSView
    weak var delegate: TerminalCoreDelegate?
    /// The SwiftTerm view. Internal so tests can snapshot it; hosts should go through the protocol.
    let terminalView: LuarTerminalView
    private let container: Container
    private var proxy: DelegateProxy!
    private var oscToken: TerminalOscObservation?
    private var kitty = KittyNotificationAssembler()
    private(set) var attached = false
    private var started = false
    private var theme: TerminalTheme
    private var lastStatus: ClaudeStatus?
    /// R2/R5: Cmd-hover/click links, image paste, drops.
    private(set) var interaction: TerminalInteraction!
    /// Folder the pty was started in; relative paths in the output resolve against the latest OSC 7
    /// folder, else this.
    private var launchCwd: String?
    /// Claude Code is the program in the tab: from the start of a Claude launch, or from the first OSC 7501 status, until
    /// it isn't in front any more. Image pastes become Ctrl+V. (Not for what closing would lose: `claudeInFront`.)
    var claudeActive: Bool {
        guard claudeSaid else { return false }
        switch front {
        case .prompt: return false
        case .unknown, .shell: return true   // on its way: the start files run first
        case .program(let group, _): return claudeGroup == nil || group == claudeGroup || hasClaude(group)
        }
    }
    /// The word that Claude is there. The shell's next integrated prompt takes it back; where there are no hooks, nobody does.
    private var claudeSaid = false
    /// The process group that was in front when a status came: Claude's, or the ssh it speaks through.
    private var claudeGroup: pid_t?
    /// Return was pressed while the tab's own shell was in front, so something of the person's may run in it. A shell that was
    /// there before this app was: nobody knows.
    private(set) var entered = false

    // Command blocks (spec 4). Fed by OSC 6973 marks from the shell integration, which BlockMarks
    // turns into exact absolute rows inside the parser. Main actor only.
    weak var blockObserver: CommandBlockObserver?
    private var tracked: [TrackedBlock] = []
    private var pendingPrompt: (row: Int, line: BufferLine?)?
    private var lastMarkLinesTop = 0
    private var currentCwd: String?
    private var nextBlockID = 1
    private var reanchorQueued = false
    /// Most blocks kept per session; older ones are forgotten (their rows are long gone from a
    /// 5,000-line scrollback anyway).
    static let maxBlocks = 500

    init(theme: TerminalTheme) {
        self.theme = theme
        var options = TerminalOptions.default
        options.scrollback = Self.scrollbackLines
        // Settings › Sessions › blinking cursor (it only ever blinks in the focused pane).
        options.cursorStyle = LuarSettings.cursorBlink ? .blinkBlock : .steadyBlock
        options.cols = 120
        options.rows = 36
        options.kittyGraphics = Self.kittyGraphics
        let term = LuarTerminalView(frame: .zero, font: theme.font, options: options)
        terminalView = term
        container = Container(frame: .zero)   // zero until the host lays it out, so launch.cols/rows apply
        view = container
        container.core = self

        proxy = DelegateProxy(core: self, view: term)
        term.terminalDelegate = proxy        // weak in SwiftTerm: retained by `proxy`
        term.bellStyle = .sound              // routes BEL to proxy.bell (no beep)
        term.optionAsMetaKey = Self.optionAsMeta
        term.linkReporting = .implicit
        // OSC 8 links are underlined by SwiftTerm while Cmd is held; plain-text URLs and paths are
        // found by LinkDetector and underlined by TerminalInteraction (SwiftTerm's own implicit
        // matcher can't check that a path exists or resolve it against the session's folder).
        term.linkHighlightMode = .alwaysWithModifier
        term.caretViewTracksFocus = true     // blink only while focused (spec 6a)
        term.allowMouseReporting = true
        apply(theme)

        interaction = TerminalInteraction(core: self, term: term, container: container)
        term.interaction = interaction
        setUpScroller()
        term.registerForDraggedTypes(ImageInput.dropTypes)
        term.installOutputObserver()
        term.shouldSendCommandKeyToTerminal = { LuarTerminalView.isUndoKey($0) }

        term.marks.core = self
        // Hide + show the cursor (a no-op overall) through the parser: hands BlockMarks the Terminal
        // in the hideCursor/showCursor callbacks (see LuarTerminalView).
        term.feed(text: "\u{1b}[?25l\u{1b}[?25h")
        // A picture decoded in the background (kitty-image-memory) asks for a frame when it is ready.
        if let t = term.marks.terminal {
            let redraw = RedrawRequest(term)
            t.terminalLock.withLock { t.kittyImageDecodeFinished = { redraw.fire() } }
        }

        oscToken = term.observeOscEvents { [weak self] ev in
            // Private serial queue, encounter order. Parse here, deliver in order on main.
            guard ev.code == 9 || ev.code == 99 || ev.code == 777 else { return }
            let text = String(decoding: ev.payload, as: UTF8.self)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handleOsc(code: ev.code, payload: text) }
            }
        }
    }

    // MARK: Process

    /// Fork the pty's process on a background queue (r1-perf P1-4: forkpty on main took 57–74 ms per
    /// new tab, growing with Luar's address space). The tab and its view exist at once; input sent
    /// before the process is up is queued and delivered in order. LUAR_SYNC_SPAWN=1 restores the old
    /// synchronous spawn.
    nonisolated(unsafe) static var spawnOffMain = ProcessInfo.processInfo.environment["LUAR_SYNC_SPAWN"] == nil
    /// Serial: the close-on-exec sweep and the fork of one spawn never interleave with another's.
    private static let spawnQueue = DispatchQueue(label: "luar.pty.spawn", qos: .userInitiated)
    /// True from `start` until the process exists (off-main spawn only).
    private(set) var spawning = false
    private var queuedInput: [(paste: Bool, text: String)] = []
    private var spawnWaiters: [() -> Void] = []

    func start(_ launch: Launch) {
        guard !started else { return }
        started = true
        launchCwd = launch.cwd
        if case .claude = launch.kind { claudeSaid = true }
        let spawn = PtyHost.spawn(for: launch)
        // Until the view is laid out in a window its frame says nothing; size the pty from the launch.
        if terminalView.bounds.width < 1 || terminalView.bounds.height < 1 {
            terminalView.resize(cols: max(launch.cols, 20), rows: max(launch.rows, 5))
        }
        let size = terminalView.ptyWindowSize()
        // M6: in the helper when it's on (falls back to a local pty if it can't be reached).
        let spare = launch.sessionId == PtyHost.Spares.marker
        let id = spare ? "spare-" + UUID().uuidString : launch.helperId ?? launch.sessionId ?? UUID().uuidString
        let helper = Ptyd.enabled ? (id: id, role: spare ? "spare" : "tab", meta: Self.meta(for: launch)) : nil
        expected = helper?.id
        let term = UncheckedBox(terminalView)
        let life = life
        // Owns what it needs: the tab may be closed, and this core gone, before the process exists.
        let open: @Sendable () -> Void = {
            guard !life.isOver else { return }
            BenchProbe.mark("pty.spawn.begin")
            let view = term.value
            var spawn = spawn
            spawn.cwd = PtyHost.usableDirectory(spawn.cwd)
            if let helper, let ch = HelperPtyChannel.spawn(id: helper.id, role: helper.role, spawn: spawn, size: size, meta: helper.meta, sink: view) {
                view.install(ch)
                ch.start()
                if !life.admit(ch) { ch.terminate() }
            } else {
                PtyHost.markDescriptorsCloseOnExec()
                let ch = LocalPtyChannel(sink: view, size: size)
                view.install(ch)
                ch.start(spawn)
                if !life.admit(ch) { ch.terminate() }
            }
            BenchProbe.mark("pty.spawn.end")
        }
        guard Self.spawnOffMain else {
            open()
            return
        }
        spawning = true
        Self.spawnQueue.async { [weak self] in
            open()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.didSpawn() }
            }
        }
    }

    /// One command in a pty of its own, never in the helper and unknown to the window's sessions: the small terminal of the
    /// first run. Its end comes to the delegate like any other's.
    func start(alone spawn: PtyHost.Spawn, cols: Int, rows: Int) {
        guard !started else { return }
        started = true
        if terminalView.bounds.width < 1 || terminalView.bounds.height < 1 { terminalView.resize(cols: cols, rows: rows) }
        let size = terminalView.ptyWindowSize(), term = UncheckedBox(terminalView), life = life
        spawning = true
        Self.spawnQueue.async { [weak self] in
            if !life.isOver {
                PtyHost.markDescriptorsCloseOnExec()
                let ch = LocalPtyChannel(sink: term.value, size: size)
                term.value.install(ch)
                ch.start(spawn)
                if !life.admit(ch) { ch.terminate() }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.didSpawn() } }
        }
    }

    /// The process on its way to this core, and whether the person closed the tab first. Shared with the spawn
    /// queue, so a close reaches a session that comes up after the tab (and this core) is gone: whoever is second,
    /// `admit` or `end`, sees the other.
    private final class Life: Sendable {
        private let state = OSAllocatedUnfairLock<(over: Bool, channel: PtyChannel?)>(uncheckedState: (false, nil))
        var isOver: Bool { state.withLockUnchecked { $0.over } }
        /// False: closed meanwhile, and ending it is up to the caller.
        func admit(_ ch: PtyChannel) -> Bool { state.withLockUnchecked { s in if !s.over { s.channel = ch }; return !s.over } }
        /// The channel if it is there already.
        func end() -> PtyChannel? { state.withLockUnchecked { s in s.over = true; return s.channel } }
    }
    private let life = Life()

    /// What the helper keeps about a session, so a Luar that finds it with no saved tab can still show it.
    static func meta(for launch: Launch) -> [String: String] {
        var m = ["cwd": launch.cwd]
        switch launch.kind {
        case .claude: m["kind"] = "claude"
        case .shell: m["kind"] = "shell"
        }
        if let dir = launch.configDir { m["configDir"] = dir }
        if launch.helperId != nil, let tab = launch.sessionId { m["tab"] = tab }
        return m
    }

    /// The helper session this core shows, or is on its way to (nothing is known yet about how it is).
    private var expected: String?
    func expect(session id: String) { if !started { expected = id } }

    /// M6: shows a session that already runs in luar-ptyd (after a Luar restart): its ring is replayed,
    /// then it carries on live. Nothing is started. `launch` says what the tab is (kind, folder, account).
    /// If the helper says it no longer has the session, the tab shows it as ended. No answer is not that: it asks
    /// again until there is one (`reconnecting`).
    func attach(_ launch: Launch, helperSession id: String) {
        guard !started else { return }
        started = true
        entered = true
        expected = id
        launchCwd = launch.cwd
        if case .claude = launch.kind { claudeSaid = true }
        if terminalView.bounds.width < 1 || terminalView.bounds.height < 1 {
            terminalView.resize(cols: max(launch.cols, 20), rows: max(launch.rows, 5))
        }
        spawning = true
        replaying = true
        tryAttach(id, on: Self.spawnQueue)
    }

    /// The helper isn't answering; its session is still there as far as anyone knows.
    private(set) var reconnecting = false

    /// `timeout` doubles with every try, up to a minute: a helper that is slow every time is heard in the end.
    private func tryAttach(_ id: String, on queue: DispatchQueue, timeout: Double = 2) {
        let term = UncheckedBox(terminalView)
        let life = life
        queue.async { [weak self] in
            guard !life.isOver else { return }   // closed: TabsModel has asked the helper to end it
            let got = HelperPtyChannel.attach(id: id, timeout: timeout, sink: term.value)
            if case .attached(let ch) = got, life.admit(ch) {
                term.value.install(ch)
                ch.start()
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !life.isOver else { return }
                    let was = self.reconnecting
                    if case .silent = got { self.reconnecting = true } else { self.reconnecting = false }
                    switch got {
                    case .attached: self.didSpawn()
                    case .noSession: self.attachEnded("[This session ended while \(AppName.shown) was closed.]")
                    case .nobody:
                        self.attachCutOff = true
                        self.attachEnded("[Lost the connection to \(AppName.shown)'s session helper.]")
                    case .silent:
                        // Off the spawn queue from here on: the other tabs don't wait for this one.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                            MainActor.assumeIsolated { self?.tryAttach(id, on: .global(qos: .userInitiated), timeout: min(60, timeout * 2)) }
                        }
                    }
                    if self.reconnecting != was { self.delegate?.terminalStateChanged(self) }
                }
            }
        }
    }

    private var attachCutOff = false
    private func attachEnded(_ line: String) {
        replaying = false
        spawning = false
        terminalView.feed(text: "\r\n\(line)\r\n")
        runSpawnWaiters()
        exited(nil)
    }

    private func didSpawn() {
        guard !life.isOver else { return }
        spawning = false
        shellStartedAt = PtyHost.processInfo(shellPid)?.startTime
        // The grid may have changed while forking (first layout): make the pty agree.
        ResizeCoordinator.gridChanged(terminalView)
        flushQueuedInput()
        runSpawnWaiters()
        delegate?.terminal(self, spawned: shellPid)
    }

    /// When the shell started, which tells it from a later process with its pid.
    private(set) var shellStartedAt: Double?

    private func runSpawnWaiters() {
        let waiters = spawnWaiters
        spawnWaiters = []
        for w in waiters { w() }
    }

    private func flushQueuedInput() {
        guard !replaying else { return }   // after the replay: input sent during it would be dropped
        for item in queuedInput {
            if item.paste { terminalView.pasteText(item.text) } else { terminalView.send(txt: item.text) }
        }
        queuedInput = []
    }

    /// Runs `body` once the process exists (at once if it already does or the spawn was synchronous), or once it is
    /// settled that there won't be one: it could not be attached to, or the tab was closed first.
    func whenSpawned(_ body: @escaping () -> Void) {
        if spawning { spawnWaiters.append(body) } else { body() }
    }

    /// True once the process has printed anything (V11: the stage's "Starting…" line goes away).
    var hasOutput: Bool { terminalView.outputTracker.seq > 0 }
    private var firstOutputWaiters: [() -> Void] = []
    private var firstOutputToken: Int?

    /// Runs `body` on main after the process's first output batch (at once if there already was one).
    /// One extra output handler, removed after that first batch, so streaming pays nothing afterwards.
    func whenFirstOutput(_ body: @escaping () -> Void) {
        if hasOutput { body(); return }
        firstOutputWaiters.append(body)
        guard firstOutputToken == nil else { return }
        let fired = OSAllocatedUnfairLock(initialState: false)
        firstOutputToken = terminalView.setProcessOutputHandler { [weak self] in
            guard fired.withLock({ f in defer { f = true }; return !f }) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.firstOutputArrived() } }
        }
        // A batch that landed between the check above and the handler going in would never call it.
        if hasOutput { firstOutputArrived() }
    }

    private func firstOutputArrived() {
        if let t = firstOutputToken { terminalView.removeProcessOutputHandler(t) }
        firstOutputToken = nil
        let waiters = firstOutputWaiters
        firstOutputWaiters = []
        for w in waiters { w() }
    }

    var shellPid: pid_t { terminalView.channel?.shellPid ?? 0 }
    var isRunning: Bool { spawning || (terminalView.channel?.running ?? false) }
    /// M6: the luar-ptyd session this tab shows, nil for an in-process pty (it ends with Luar).
    /// Known from the start, before the helper has answered: a close, a save or a restart must not miss it.
    var helperSessionId: String? { terminalView.channel.map(\.helperSessionId) ?? expected }
    /// The connection to the session went away without the session's own end.
    var cutOff: Bool { attachCutOff || (terminalView.channel as? HelperPtyChannel)?.cutOff ?? false }
    /// The shell itself owns the terminal (nothing runs in front of it): typed input reaches its prompt.
    var shellInForeground: Bool {
        let fd = ptyMasterFd, pid = shellPid
        return fd >= 0 && pid > 0 && tcgetpgrp(fd) == pid
    }

    func send(_ text: String) {
        if spawning || replaying { queuedInput.append((false, text)); return }
        terminalView.send(txt: text)
    }

    func paste(_ text: String) {
        if spawning || replaying { queuedInput.append((true, text)); return }
        terminalView.pasteText(text)
    }

    /// The user closed the tab (or Spares discards its idle shell). A helper session ends there too.
    /// One still on its way ends as it arrives (`Life`); a session being attached to is there already, so its
    /// helper is asked directly.
    func terminate() {
        let running = life.end()
        if let running { running.terminate() }
        guard spawning else { return }
        if running == nil, replaying, let expected { Ptyd.kill(expected) }
        spawning = false
        runSpawnWaiters()
    }

    // MARK: Replay (M6 attach)

    /// From `attach` until the helper's ring has been fed: what SwiftTerm answers to queries found in the
    /// old output (DA, DSR, colour queries) must not reach the program as input, and old bells,
    /// notifications and status changes must not alert anyone.
    private(set) var replaying = false
    /// Notifications that arrive through SwiftTerm's own queue a moment after the replay are old too.
    private var quietUntil: CFTimeInterval = 0

    /// Bytes for the pty from the terminal (keys, paste, replies to queries). Dropped while replaying.
    fileprivate func sendToPty(_ data: ArraySlice<UInt8>) {
        guard !replaying else { return }
        if !entered, data.contains(where: { $0 == 13 || $0 == 10 }), shellInForeground { entered = true }
        terminalView.channel?.send(data)
    }

    fileprivate func replayDone(bytes: Int) {
        guard replaying else { return }
        replaying = false
        quietUntil = CACurrentMediaTime() + 0.5
        BenchProbe.mark("ptyd.replay.done")
        // The status the old output ended on, reported once (without the transitions on the way).
        let records = terminalView.programStatusRecords
        if !records.isEmpty { statusChanged(records) }
        flushQueuedInput()
        if claudeActive {
            askToDrawAgain()
            // Light and dark may have changed while the app was closed.
            terminalView.notifyColorScheme()
        }
    }

    /// Claude only draws what changed, from where it believes the cursor is. Its old output, printed at other sizes of
    /// the window, leaves this screen a row or two away from that, for good: no lines around the input box, the status
    /// line gone, what is typed a row too low. A program draws everything again when its size changes, so the pty (not
    /// this grid) is one row shorter for a moment.
    private func askToDrawAgain() {
        guard let ch = terminalView.channel, let now = ch.windowSize(), now.ws_row > 6 else { return }
        var less = now
        less.ws_row -= 1
        guard ch.setWindowSize(less) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            // The window took another size meanwhile: Claude has drawn for that one.
            guard let ch = self?.terminalView.channel, let have = ch.windowSize(), have.ws_row == less.ws_row, have.ws_col == less.ws_col else { return }
            _ = ch.setWindowSize(now)
        }
    }

    // MARK: Attach / focus

    /// Attach never shows an empty pane: the first frame is drawn synchronously, before this run loop
    /// turn's Core Animation commit puts the view on screen (see `presentFirstFrame`). Hosts need no
    /// extra step: add `view` to the window, call `setAttached(true)`, then `focus()`, all in one turn.
    func setAttached(_ attach: Bool) {
        if attach == attached {
            if attach { forceFullRedraw() }
            return
        }
        attached = attach
        if attach {
            BenchProbe.mark("core.attach.begin")
            Self.lastAttachAt = CACurrentMediaTime()
            refreshWork?.cancel(); refreshWork = nil
            terminalView.outputTracker.notifyOnNextBatch(false)
            coolWork?.cancel(); coolWork = nil
            if Self.warmSpare === self { Self.warmSpare = nil }
            Self.noteShown(self)
            container.addSubview(terminalView)
            container.layoutTerminal()
            raiseScroller()
            enableMetalIfWanted()
            forceFullRedraw()
            presentFirstFrame()
            Self.prewarmTextInputOnce()
            BenchProbe.mark("core.attach.end")
        } else {
            if let w = terminalView.window, w.firstResponder === terminalView {
                // Report focus-out (CSI O) to the program and stop the caret before leaving.
                w.makeFirstResponder(nil)
            }
            firstFramePending = false
            // Metal stays on (drawing nothing while out of the window) so showing this terminal again
            // needs no rebuild; `scheduleCooling` drops it once it is no longer among the last shown.
            terminalView.removeFromSuperview()
            // The session shown next in this turn draws into the same surface.
            terminalView.parkMetalSurface()
            if scrollIndicator.superview !== container { container.addSubview(scrollIndicator, positioned: .above, relativeTo: nil) }
            Self.scheduleCooling()
            scheduleTTLCooling()
            watchHiddenOutput()
            releaseKittyImageMemory(all: false)
        }
    }

    func focus() {
        guard attached, let w = terminalView.window else { return }
        if w.firstResponder === terminalView { return }
        w.makeFirstResponder(terminalView)
    }

    /// r3 speed (spec 9b.1, switching under one frame): a hidden terminal is given the size of the pane
    /// it will be shown in, during idle time (TerminalStage), so showing it later resizes nothing: no
    /// reflow of its scrollback right after the switch, no second first frame, and the program in it
    /// has already redrawn for that size. False when it was already that size (or is attached).
    @discardableResult
    func prepareHidden(size: NSSize) -> Bool {
        guard !attached, started else { return false }
        BenchProbe.mark("hidden.resize.begin")
        let changed = container.prepareDetached(size: size)
        BenchProbe.mark("hidden.resize.end")
        return changed
    }

    /// V11 (spec 9b.7 "Panels and sidebar"): while a panel or the sidebar slides, attached terminals keep their
    /// grid (no reflow, no SIGWINCH per frame); releasing applies each one's final size once, through the
    /// usual pacing (a main-screen reflow still lands right after the commit).
    static func holdResizes(_ hold: Bool) {
        guard hold != Container.held else { return }
        Container.held = hold
        guard !hold else { return }
        for w in recentlyShown { if let core = w.core, core.attached { core.container.layoutTerminal() } }
    }

    /// Called by the container when it lands in (or leaves) a window.
    fileprivate func containerMovedToWindow() {
        guard attached, container.window != nil else { return }
        container.layoutTerminal()
        enableMetalIfWanted()
        forceFullRedraw()
        presentFirstFrame()
    }

    private func enableMetalIfWanted() {
        guard terminalView.window != nil else { return }
        if Self.useMetal, !terminalView.isUsingMetalRenderer, !MetalWarmup.isReady {
            // First attach after an update: the shader compile would run on main (~1.5 s on a cold
            // cache). Draw with CoreGraphics (its first frame is part of this turn's commit) and switch
            // when MetalWarmup has compiled everything off main (LaunchPhase.swift).
            MetalWarmup.start()
            Self.waitForMetalWarmup()
            return
        }
        if Self.useMetal != terminalView.isUsingMetalRenderer {
            BenchProbe.mark("metal.enable.begin")
            do { try terminalView.setUseMetal(Self.useMetal) }
            catch { NSLog("Luar: Metal renderer unavailable (\(error)); staying on CoreGraphics") }
            BenchProbe.mark("metal.enable.end")
        }
    }

    #if DEBUG
    var caretForChecks: String { terminalView.marks.terminal.map { t in t.terminalLock.withLock { "\(t.options.cursorStyle)" } } ?? "none" }
    #endif
    /// Settings › Performance, "Drawing": the terminals on screen change over at once, the others when they are shown.
    func rendererChanged() {
        guard attached else { return }
        enableMetalIfWanted()
        forceFullRedraw()
    }
    /// Settings › Sessions, "Blinking cursor": also in the sessions that are open. The shape stays what the program made it.
    func cursorBlinkChanged() {
        guard let now = terminalView.marks.terminal.map({ t in t.terminalLock.withLock { t.options.cursorStyle } }) else { return }
        let blinks = LuarSettings.cursorBlink, next: CursorStyle
        switch now {
        case .blinkBlock, .steadyBlock: next = blinks ? .blinkBlock : .steadyBlock
        case .blinkUnderline, .steadyUnderline: next = blinks ? .blinkUnderline : .steadyUnderline
        case .blinkBar, .steadyBar: next = blinks ? .blinkBar : .steadyBar
        }
        if next != now { terminalView.setCursorStyle(next) }
    }

    private func forceFullRedraw() {
        terminalView.requestRedraw()
        terminalView.needsDisplay = true
    }

    private static var metalWarmObserver: NSObjectProtocol?

    private static func waitForMetalWarmup() {
        guard metalWarmObserver == nil else { return }
        metalWarmObserver = NotificationCenter.default.addObserver(forName: .metalWarm, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let o = metalWarmObserver { NotificationCenter.default.removeObserver(o) }
                metalWarmObserver = nil
                // Attached terminals go to Metal now, each drawing its first Metal frame at once.
                for w in recentlyShown {
                    guard let core = w.core, core.attached else { continue }
                    core.enableMetalIfWanted()
                    core.presentFirstFrame()
                }
            }
        }
    }

    // MARK: First frame on attach (no blank flash)

    /// True from attach until a frame at the view's final size has been drawn synchronously.
    private var firstFramePending = false
    /// Set during the run loop turn that attached the view, so a layout pass later in the same turn
    /// (the host's constraints resolving) redraws at the new size before the commit.
    private var attachTurn = false

    /// The render loop would draw the attached view on its next display-link tick, one frame after
    /// the commit that shows the view: for that frame the pane showed only its background (the blank
    /// flash the switch bench counted on 21 of 48 switches). Drawing one Metal frame synchronously
    /// here puts the current screen in the layer before the commit. Cost: ~1–2 ms on main, once.
    ///
    /// CoreGraphics (LUAR_NO_METAL) needs nothing: its draw runs inside the commit itself.
    fileprivate func presentFirstFrame() {
        guard attached else { return }
        if !attachTurn {
            attachTurn = true
            DispatchQueue.main.async { [weak self] in self?.attachTurn = false }
        }
        guard terminalView.isUsingMetalRenderer, terminalView.window != nil else { firstFramePending = false; return }
        guard terminalView.bounds.width >= 1, terminalView.bounds.height >= 1 else {
            // Not laid out yet (a tab never shown): the container's layout() draws once it is.
            firstFramePending = true
            return
        }
        firstFramePending = false
        BenchProbe.mark("first.frame.begin")
        let before = BenchProbe.recording ? terminalView.diagnostics.renders : 0
        terminalView.drawMetalFrameNow()
        BenchProbe.mark("first.frame.end")
        if BenchProbe.recording, terminalView.diagnostics.renders == before { BenchProbe.mark("first.frame.none") }
    }

    /// From the container's layout: the terminal got its size (or a new one) in the attach turn.
    fileprivate func terminalLaidOut(frameChanged: Bool) {
        layoutScroller()
        if firstFramePending {
            BenchProbe.mark("first.frame.pending")
            presentFirstFrame()
        } else if frameChanged && attachTurn {
            BenchProbe.mark("first.frame.relayout")
            presentFirstFrame()
        }
    }

    // MARK: Warm renderers (switch back without a Metal rebuild)

    /// Most recently shown last. Weak: a closed tab's core just drops out.
    private static var recentlyShown: [WeakCore] = []
    private static var coolingScheduled = false
    private var coolWork: DispatchWorkItem?

    private struct WeakCore { weak var core: SwiftTermCore? }

    private static func noteShown(_ core: SwiftTermCore) {
        recentlyShown.removeAll { $0.core == nil || $0.core === core }
        recentlyShown.append(WeakCore(core: core))
        observeHiding()
    }

    private static var hidingObservers: [NSObjectProtocol] = []

    /// App hidden or window minimised: nothing is on screen, so the warm set goes (coolNow sees no
    /// visible attached terminal). Closing the window detaches everything, which cools by itself.
    private static func observeHiding() {
        guard hidingObservers.isEmpty else { return }
        let nc = NotificationCenter.default
        for name in [NSApplication.didHideNotification, NSWindow.didMiniaturizeNotification] {
            hidingObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { scheduleCooling() }
            })
        }
    }

    /// After this turn (so a switch's detach + attach have both happened, and a closing window has
    /// been ordered out): drop the renderer of every detached core beyond the last `warmRendererLimit`
    /// shown, and of every detached core whose window is no longer visible.
    private static func scheduleCooling() {
        guard !coolingScheduled else { return }
        coolingScheduled = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                coolingScheduled = false
                coolNow()
            }
        }
    }

    /// Drops at most one renderer per run loop turn. Policy: see `warmRendererLimit`.
    private static func coolNow() {
        // Nobody took it: a tab closed, or the window did.
        TerminalView.releaseParkedMetalSurface()
        recentlyShown.removeAll { $0.core == nil }
        let warm = recentlyShown.compactMap(\.core).filter { $0.terminalView.isUsingMetalRenderer }   // oldest first
        let detached = warm.filter { !$0.attached }
        let anyAttachedVisible = warm.contains { $0.attached && $0.terminalView.window?.isVisible == true }
        let keeps = anyAttachedVisible && systemMemoryPressure() < 4 ? max(0, warmRendererLimit - (warm.count - detached.count)) : 0
        // The warm spare (not yet a tab) goes with the window, the app hiding, or critical pressure.
        if keeps == 0, let spare = warmSpare, !spare.attached {
            warmSpare = nil
            spare.coolRenderer()
            scheduleCooling()
            return
        }
        guard detached.count > keeps, let victim = detached.first else { return }
        victim.coolRenderer()
        scheduleCooling()   // the next one, if any, in a later turn
    }

    /// kern.memorystatus_vm_pressure_level: 1 normal, 2 warning, 4 critical. A sysctl, ~1 µs.
    /// LUAR_PRESSURE_LEVEL=1/2/4: pretend (benchmarks of the warm-set policy).
    private static let pressureOverride = ProcessInfo.processInfo.environment["LUAR_PRESSURE_LEVEL"].flatMap { Int32($0) }

    private static func systemMemoryPressure() -> Int32 {
        if let pressureOverride { return pressureOverride }
        var v: Int32 = 1
        var n = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &v, &n, nil, 0) == 0 ? v : 1
    }

    // MARK: Hidden refresh (warm renderers catch up with output while hidden)

    /// r3 speed: showing a terminal whose screen changed while it was hidden cost a 5–12 ms first
    /// frame even with a warm renderer: every changed row is shaped and its new glyphs rasterised
    /// into that renderer's atlas, inside the switch. So once a hidden terminal with a warm renderer
    /// has had output and then gone quiet (0.7 s), its rows are brought up to date in idle time, without
    /// a surface or a frame. The switch to it then finds its rows and glyphs cached (1–2 ms). Never while Luar has input in the last 0.5 s or
    /// a switch in the last second, never with the window hidden or memory pressure critical, and a
    /// terminal that keeps streaming is looked at again with backoff (1.5 s → 5 s), not every batch.
    nonisolated(unsafe) static var refreshesHidden = ProcessInfo.processInfo.environment["LUAR_NO_HIDDEN_REFRESH"] == nil
    private static var lastAttachAt: CFTimeInterval = 0
    private static weak var refreshHost: NSView?
    private var refreshWork: DispatchWorkItem?
    private var refreshSeq: UInt64 = 0
    private var refreshBackoff: TimeInterval = 0.7

    /// Detach: the screen as last drawn is current; hear about the next output.
    private func watchHiddenOutput() {
        guard Self.refreshesHidden, terminalView.isUsingMetalRenderer else { return }
        terminalView.outputTracker.notifyOnNextBatch()
    }

    /// Main, after the first output batch since `watchHiddenOutput`.
    fileprivate func outputWhileHidden() {
        guard !attached, refreshWork == nil, terminalView.isUsingMetalRenderer else { return }
        refreshSeq = terminalView.outputTracker.seq
        refreshBackoff = 0.7
        armRefresh(after: refreshBackoff)
    }

    private func armRefresh(after delay: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refreshIfQuiet() } }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func refreshIfQuiet() {
        refreshWork = nil
        guard !attached, terminalView.isUsingMetalRenderer else { return }
        let seq = terminalView.outputTracker.seq
        if seq != refreshSeq {
            // Still streaming: look again later, backing off.
            refreshSeq = seq
            refreshBackoff = min(5, max(1.5, refreshBackoff * 2))
            armRefresh(after: refreshBackoff)
            return
        }
        guard let window = Self.recentlyShown.lazy.compactMap({ $0.core }).first(where: { $0.attached })?.terminalView.window,
              window.isVisible, Self.systemMemoryPressure() < 4 else {
            watchHiddenOutput()   // try again after the next output
            return
        }
        guard InputActivity.quiet(0.5), CACurrentMediaTime() - Self.lastAttachAt >= 1 else {
            armRefresh(after: 0.5)
            return
        }
        BenchProbe.mark("hidden.refresh.begin")
        if terminalView.bounds.width >= 1, terminalView.bounds.height >= 1 { terminalView.prepareMetalRowsWhileHidden() }
        BenchProbe.mark("hidden.refresh.end")
        refreshSeq = terminalView.outputTracker.seq
        watchHiddenOutput()
    }

    /// A hidden, zero-sized view at the back of `window`'s content: a warm spare joins it for one turn to
    /// build its renderer, which takes its scale from the window.
    private static func hiddenHost(in window: NSWindow) -> NSView? {
        guard let root = window.contentView else { return nil }
        if let h = refreshHost, h.window === window { return h }
        let h = NSView(frame: .zero)
        h.isHidden = true
        root.addSubview(h, positioned: .below, relativeTo: nil)
        refreshHost = h
        return h
    }

    // MARK: Warm spare (r4: a Claude start that adopts the spare shell attaches warm)

    /// The spare shell's core (PtyHost.Spares) once its renderer is built, until it is adopted (then it
    /// is an ordinary shown core) or cooled.
    private static weak var warmSpare: SwiftTermCore?

    /// r4 speed: "start session → new tab drawn" cost 26–38 ms, and the new tab's attach was always cold:
    /// it built a Metal renderer (2–3 ms) and drew a first frame into a fresh atlas and fresh drawables,
    /// and took the pane's size (grid resize) inside the start's frame. The spare is a hidden core that
    /// will become that tab, so in idle time, once it waits in its `read`, it is given the focused pane's
    /// size and builds its renderer from the window's hidden host, and its first rows.
    ///
    /// Returns true when nothing more is to be done (warmed, or it can't be: Metal off), false to be asked
    /// again later (still in its dotfiles, no visible window, Metal still compiling, pressure critical).
    /// The caller (Spares) only asks while Luar's input is quiet.
    func prewarmAsSpare() -> Bool {
        guard Self.useMetal else { return true }
        guard !attached, started, !terminalView.isUsingMetalRenderer else { return true }
        guard MetalWarmup.isReady, PtyHost.isWaiting(masterFd: ptyMasterFd), Self.systemMemoryPressure() < 4,
              let shown = Self.recentlyShown.reversed().lazy.compactMap({ $0.core })
                .first(where: { $0.attached && $0.terminalView.window?.isVisible == true }),
              let window = shown.terminalView.window, let host = Self.hiddenHost(in: window) else { return false }
        BenchProbe.mark("spare.warm.begin")
        // The pane the start will show it in (a start replaces the focused pane's tab). The waiting
        // `read` just sees a SIGWINCH and keeps waiting.
        _ = container.prepareDetached(size: shown.container.bounds.size)
        guard terminalView.bounds.width >= 1, terminalView.bounds.height >= 1 else { return true }
        host.addSubview(terminalView)
        do { try terminalView.setUseMetal(true) } catch {}
        terminalView.removeFromSuperview()
        if terminalView.isUsingMetalRenderer {
            // (Its surface has drawn nothing yet, so it holds no images.)
            terminalView.parkMetalSurface()
            TerminalView.releaseParkedMetalSurface()
            terminalView.prepareMetalRowsWhileHidden()
            Self.warmSpare = self
        }
        BenchProbe.mark("spare.warm.end")
        return true
    }

    private func scheduleTTLCooling() {
        coolWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.attached else { return }
                self.coolRenderer()
            }
        }
        coolWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.warmRendererTTL, execute: work)
    }

    private func coolRenderer() {
        coolWork?.cancel(); coolWork = nil
        // Unseen for the TTL: on-screen pictures give their pixels back too (decoded again on show).
        if !attached { releaseKittyImageMemory(all: true) }
        guard !attached, terminalView.isUsingMetalRenderer else { return }
        try? terminalView.setUseMetal(false)
    }

    /// Memory pressure (MemoryGovernor, warning or critical) or the window going away. Critical, or no
    /// visible attached terminal: every detached renderer goes, one per turn. The next attach of a dropped
    /// one rebuilds it (still blank-free, just a few ms slower).
    static func releaseWarmRenderers() {
        recentlyShown.removeAll { $0.core == nil }
        for entry in recentlyShown { if let core = entry.core, !core.attached { core.releaseKittyImageMemory(all: true) } }
        scheduleCooling()
    }

    // MARK: First-key stall

    private static var textInputPrewarmed = false
    /// The first (expensive) text-input query has run: a text field's first focus is now cheap.
    private(set) static var textInputWarm = false

    /// The first key typed into a terminal stalled main 38–150 ms (keystroke bench): AppKit's input
    /// analytics (`NSIATextInputActionsContext updateInputMode`) asks Text Input Sources for the
    /// current source's languages (`TISCreatePropertyInputSourceLanguages` → ICU
    /// `ulocdata_getExemplarSet` for ~100 locales) the first time. The same query, made once on the
    /// main thread before the user types, computes and caches it. Main thread only: TIS is not safe to
    /// call from two threads at once (a background prewarm racing AppKit's own call crashed with
    /// SIGABRT).
    ///
    /// r3: it runs 0.3 s after the launch's deferred work has drained (LaunchPhase.onSettled), so it
    /// never stalls the frames right after the window appears, and only while Luar has seen no input
    /// for 0.4 s (InputActivity: Luar's own keys and clicks, not the whole Mac's, so on a busy Mac it
    /// still lands before the first ⌘K instead of after it). One source per turn: the first query
    /// pays the ICU cost (40–150 ms, a single call that can't be split), the others are then cheap
    /// and never pile onto it.
    static func prewarmTextInputOnce() {
        guard !textInputPrewarmed else { return }
        textInputPrewarmed = true
        LaunchPhase.onSettled { schedulePrewarm(after: 0.3, step: 0, tries: 20) }
    }

    private static let prewarmSources = [TISCopyCurrentKeyboardInputSource, TISCopyCurrentKeyboardLayoutInputSource,
                                         TISCopyCurrentASCIICapableKeyboardInputSource, TISCopyCurrentASCIICapableKeyboardLayoutInputSource]

    private static func schedulePrewarm(after delay: TimeInterval, step: Int, tries: Int) {
        guard step < prewarmSources.count else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated {
                if !InputActivity.quiet(0.4), tries > 0 { schedulePrewarm(after: 0.5, step: step, tries: tries - 1); return }
                BenchProbe.mark("tis.prewarm.begin")
                // r3: the first ⌘K's search field also paid for the ASCII-capable source's languages and
                // localized name (TSMGetInputSourcePropertyWithSetter → ICU) in its frame.
                if let src = prewarmSources[step]()?.takeRetainedValue() {
                    _ = TISGetInputSourceProperty(src, kTISPropertyInputSourceLanguages)
                    _ = TISGetInputSourceProperty(src, kTISPropertyLocalizedName)
                }
                BenchProbe.mark("tis.prewarm.end")
                textInputWarm = true
                schedulePrewarm(after: 0.02, step: step + 1, tries: tries)
            }
        }
    }

    /// Terminals holding a Metal renderer right now (attached or warm), for tests and debug.
    static var warmRendererCount: Int {
        recentlyShown.filter { $0.core?.terminalView.isUsingMetalRenderer == true }.count
    }

    // MARK: Appearance

    /// The light/dark preference last given to the terminal (nil before the first theme).
    private var reportedScheme: TerminalColorScheme?

    /// A background darker than mid grey (relative luminance) reads as a dark theme.
    private static func isDark(_ color: NSColor) -> Bool {
        guard let c = color.usingColorSpace(.sRGB) else { return true }
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent < 0.5
    }

    /// What find has found is lit: the paper's colours turned round, as in Preview. A selection keeps its quiet wash.
    var findIsOpen = false { didSet { if findIsOpen != oldValue { dressSelection() } } }
    private func dressSelection() {
        // (the letters' colour has to be said: SwiftTerm's own is black, whatever the ground)
        terminalView.selectedTextBackgroundColor = findIsOpen ? theme.foreground : theme.selection
        terminalView.selectedTextForegroundColor = findIsOpen ? theme.background : theme.foreground
    }

    func apply(_ theme: TerminalTheme) {
        self.theme = theme
        let t = terminalView
        let fontChanged = t.font != theme.font
        if fontChanged { t.font = theme.font }
        t.nativeBackgroundColor = theme.background
        t.nativeForegroundColor = theme.foreground
        t.caretColor = theme.cursor
        dressSelection()
        if theme.ansi.count == 16 { t.installColors(theme.ansi.map(Self.color)) }
        // Claude's "Auto" theme asks the terminal: OSC 11 already answers with this background; the light/dark
        // report (CSI ? 996 n, and the 2031 update a subscribed app re-queries on) follows it too. SwiftTerm
        // starts out saying "dark", which put Claude's dark palette on a light Luar.
        let scheme: TerminalColorScheme = Self.isDark(theme.background) ? .dark : .light
        if scheme != reportedScheme {
            let announce = reportedScheme != nil
            reportedScheme = scheme
            t.updateColorScheme(scheme, notify: announce)
        }
        container.layer?.backgroundColor = theme.background.cgColor
        forceFullRedraw()
        // V11 #21: a theme switch restyles the cards in this turn's commit, but Metal would draw the new
        // colours on the next display-link tick: one frame of old-theme terminal in a new-theme card. Draw
        // the attached terminal now, as attach does (~1–2 ms each). A font change resizes the grid, which
        // the resize path redraws, so it keeps the normal cadence.
        if attached, !fontChanged, t.isUsingMetalRenderer, t.window != nil, t.bounds.width >= 1, t.bounds.height >= 1 {
            t.drawMetalFrameNow()
        }
    }

    private static func color(_ c: NSColor) -> SwiftTerm.Color {
        let s = c.usingColorSpace(.sRGB) ?? c.usingColorSpace(.deviceRGB) ?? .gray
        func u(_ v: CGFloat) -> UInt16 { UInt16(max(0, min(1, v)) * 65535 + 0.5) }
        return SwiftTerm.Color(red: u(s.redComponent), green: u(s.greenComponent), blue: u(s.blueComponent))   // design-lint:allow colour conversion, not a raw value
    }

    // MARK: Text, clear, find

    func visibleText() -> String {
        let rows = terminalView.terminalInputStateSnapshot()?.dimensions.rows ?? 0
        guard rows > 0 else { return "" }
        return terminalView.visibleRowsText(0..<rows)
            .map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
            .joined(separator: "\n")
    }

    /// ⌘K like Terminal.app: drop the scrollback and clear the screen, keeping the line the cursor is
    /// on (the prompt) at the top. Nothing is sent to the pty; the escapes go to the emulator only.
    /// In the alternate screen (Claude's full-screen UI) only the scrollback is dropped, since the
    /// program owns that screen and would not repaint it.
    /// Whether anything stands above the prompt, on screen or further up.
    var hasSomethingToClear: Bool {
        if scrollIndicator.enabled { return true }
        guard let st = terminalView.terminalInputStateSnapshot() else { return false }
        return terminalView.visibleRowsText(0..<st.dimensions.rows).lastIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? 0 > 0
    }

    func clearScrollback() {
        if let st = terminalView.terminalInputStateSnapshot(), !st.isAlternateBuffer {
            let lines = terminalView.visibleRowsText(0..<st.dimensions.rows)
            // The cursor sits on the prompt, normally the last non-blank row.
            if let last = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }), last > 0 {
                // CAN aborts any half-parsed sequence, SU scrolls `last` rows away, CUU follows them up.
                terminalView.feed(text: "\u{18}\u{1b}[\(last)S\u{1b}[\(last)A")
            }
        }
        terminalView.clearScrollback()
        forceFullRedraw()
        // Everything above the prompt is gone: so are its blocks. The prompt line moved to the top.
        if !tracked.isEmpty {
            tracked.removeAll()
            notifyBlocks()
        }
        reanchor()
    }

    /// ⌘F: SwiftTerm's own find bar (Mac/MacFindBarView), opened through its find-panel action.
    func showFind() {
        guard attached else { return }
        let item = NSMenuItem()
        item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        terminalView.performFindPanelAction(item)
    }

    // MARK: Events → delegate

    fileprivate func titleChanged(_ title: String) {
        delegate?.terminal(self, titleChanged: title)
    }

    fileprivate func directoryChanged(_ raw: String?) {
        guard let raw, !raw.isEmpty else { return }
        var path = raw
        if raw.hasPrefix("file://") {
            if let url = URL(string: raw), !url.path.isEmpty {
                path = url.path   // percent-decoded; host part ignored
            } else {
                // Not a valid URL (unencoded characters): drop "file://host" by hand.
                let rest = raw.dropFirst("file://".count)
                path = rest.firstIndex(of: "/").map { String(rest[$0...]) } ?? ""
                path = path.removingPercentEncoding ?? path
            }
        }
        guard !path.isEmpty else { return }
        currentCwd = path
        delegate?.terminal(self, directoryChanged: path)
    }

    /// A command that starts Claude, typed at the shell's prompt: it is the program here from now on, as after a launch.
    func startClaude(_ command: String) {
        send(command)
        claudeSaid = true
        claudeGroup = nil
    }

    fileprivate func statusChanged(_ records: [TerminalProgramStatus]) {
        guard !replaying else { return }   // `replayDone` reports where the old output ended
        let status = ClaudeStatus(records: records.map { r in
            let state: ClaudeStatus.Record.State
            switch r.state {
            case .idle: state = .idle
            case .working: state = .working
            case .done: state = .done
            case .blocked: state = .waiting
            case .error: state = .unknown
            }
            return ClaudeStatus.Record(id: r.id, state: state,
                                       title: r.title.map(Self.sanitize), message: r.message.map(Self.sanitize))
        })
        claudeSaid = true
        // An empty list only says that a prompt came back.
        if !records.isEmpty, case .program(let group, _) = front { claudeGroup = group }
        guard status != lastStatus else { return }
        lastStatus = status
        delegate?.terminal(self, statusChanged: status)
    }

    fileprivate func notify(_ source: TerminalNotification.Source, title: String?, body: String?) {
        guard !replaying, CACurrentMediaTime() >= quietUntil else { return }
        let t = title.map(Self.sanitize).flatMap { $0.isEmpty ? nil : $0 }
        let b = body.map(Self.sanitize).flatMap { $0.isEmpty ? nil : $0 }
        delegate?.terminal(self, notification: TerminalNotification(source: source, title: t, body: b))
    }

    fileprivate func exited(_ code: Int32?) {
        delegate?.terminal(self, exited: code)
    }

    fileprivate func ptyExited(_ code: Int32?) {
        if replaying { replaying = false; flushQueuedInput() }
        exited(code)
    }

    fileprivate func sizeChanged() {
        // A column change reflows the scrollback and shifts rows: re-find the anchors once the burst
        // of resize events from a drag has been applied.
        if !reanchorQueued, !tracked.isEmpty || pendingPrompt != nil {
            reanchorQueued = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.reanchorQueued = false
                    self.reanchor()
                    self.blockObserver?.commandViewportChanged(self)
                }
            }
        }
        blockObserver?.commandViewportChanged(self)
        interaction.contentMoved()
    }

    fileprivate func viewportChanged() {
        blockObserver?.commandViewportChanged(self)
        interaction.contentMoved()
        // Only a scroll the user makes shows the knob; output following the bottom doesn't.
        let user: Bool
        switch NSApp.currentEvent?.type {
        case .scrollWheel?, .leftMouseDragged?, .leftMouseDown?, .keyDown?: user = true
        default: user = false
        }
        if user || scrollWatch.active || scrollIndicator.alphaValue > 0 { refreshScroller(flash: user) }
    }

    // MARK: Scroller (V10, DESIGN.md §3 "Scroller")

    /// Luar's knob over the right edge (SwiftTerm's own indicator is masked off) and the
    /// "Jump to latest ↓" pill shown while scrolled up and output keeps coming.
    private let scrollIndicator = MScrollIndicator()
    private lazy var jumpPill = MJumpPill { [weak self] in self?.jumpToLatest() }
    fileprivate let scrollWatch = ScrollWatch()
    /// Total lines (trimmed + buffer) when the user scrolled back; new lines are counted from here.
    private var backAnchor: Int?
    private(set) var isScrolledBack = false

    private func setUpScroller() {
        hideSwiftTermIndicator()
        scrollIndicator.onScroll = { [weak self] v in self?.terminalView.scroll(toPosition: v) }
        jumpPill.isHidden = true
        container.addSubview(scrollIndicator)
        container.addSubview(jumpPill)
        terminalView.setProcessOutputHandler { [weak self, watch = scrollWatch] in
            guard watch.takeOutput() else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    watch.drained()
                    self?.refreshScroller(flash: false)
                }
            }
        }
        Self.installEndKey()
    }

    /// SwiftTerm draws its own grey overlay knob; an empty mask hides it (its show/fade only sets alpha).
    /// Its NSScroller stays underneath for dragging while it is shown.
    private func hideSwiftTermIndicator() {
        for v in terminalView.subviews where v.identifier?.rawValue == "SwiftTermOverlayScrollerIndicator" {
            v.wantsLayer = true
            if v.layer?.mask == nil { v.layer?.mask = CALayer() }
        }
    }

    private func raiseScroller() {
        hideSwiftTermIndicator()
        scrollerHost.addSubview(scrollIndicator, positioned: .above, relativeTo: nil)
        container.addSubview(jumpPill, positioned: .above, relativeTo: nil)
        layoutScroller()
    }

    /// Where the knob lives (DESIGN.md §3 "Scroller": nothing under the knob). In the pane beside the
    /// terminal when the pane leaves at least MScroll.reserve right of it (its right padding, 12 pt in a
    /// TerminalStage card): the knob then sits in that padding and never covers a glyph, and the grid keeps
    /// every column. A host with no padding gets it over the terminal's own right edge, as before.
    private var scrollerHost: NSView {
        if attached, let sup = container.superview, sup.bounds.width - container.frame.maxX >= MScroll.reserve - 0.5 { return sup }
        return container
    }

    /// The container is leaving its pane: the knob comes back inside it, so no stale knob stays on the pane.
    fileprivate func containerWillMove(toSuperview newSuperview: NSView?) {
        guard newSuperview !== container.superview, scrollIndicator.superview !== container else { return }
        container.addSubview(scrollIndicator, positioned: .above, relativeTo: nil)
    }

    private func layoutScroller() {
        let t = terminalView.frame
        guard terminalView.superview === container, t.width > 0 else { return }
        let w = MScrollIndicator.stripWidth
        let host = scrollerHost
        if scrollIndicator.superview !== host { host.addSubview(scrollIndicator, positioned: .above, relativeTo: nil) }
        let strip: NSRect
        if host === container {
            strip = NSRect(x: container.bounds.width - w, y: t.minY, width: w, height: t.height)
        } else {
            // The strip ends MScroll.reserve right of the grid: the knob (7 pt hovered, 3 pt from the strip's
            // edge) starts 2 pt clear of the last column.
            let r = container.convert(t, to: host)
            strip = NSRect(x: container.frame.maxX + MScroll.reserve - w, y: r.minY, width: w, height: r.height)
        }
        if scrollIndicator.frame != strip { scrollIndicator.frame = strip }
        let size = jumpPill.intrinsicContentSize
        let pill = NSRect(x: ((container.bounds.width - size.width) / 2).rounded(), y: t.minY + DT.Space.s12,
                          width: size.width, height: size.height)
        if jumpPill.frame != pill { jumpPill.frame = pill }
    }

    private func refreshScroller(flash: Bool) {
        guard let t = terminalView.marks.terminal else { return }
        var value = 1.0, proportion: CGFloat = 1, enabled = false, back = false, total = 0, far = false
        t.terminalLock.withLock {
            let buf = t.buffer
            let rows = t.rows
            guard rows > 0 else { return }
            let count = BlockMarks.lineCount(t, hint: buf.yDisp + rows)
            let yBase = max(0, count - rows)
            let alt = t.isCurrentBufferAlternate
            enabled = !alt && yBase > 0
            value = yBase > 0 ? Double(buf.yDisp) / Double(yBase) : 1
            proportion = count > 0 ? CGFloat(rows) / CGFloat(count) : 1
            back = enabled && buf.yDisp < yBase
            // On paper: a good way up, the way back is there even when nothing new came.
            far = Look.paper && back && yBase - buf.yDisp > 10
            total = buf.totalLinesTrimmed + count
        }
        scrollIndicator.update(value: value, proportion: proportion, enabled: enabled, flash: flash)
        isScrolledBack = back
        scrollWatch.active = back
        if back {
            if backAnchor == nil { backAnchor = total }
            let fresh = max(0, total - (backAnchor ?? total))
            jumpPill.newLines = fresh
            let show = fresh > 0 || far
            if jumpPill.isHidden == show {
                jumpPill.isHidden = !show
                layoutScroller()
            }
        } else {
            backAnchor = nil
            jumpPill.newLines = 0
            if !jumpPill.isHidden { jumpPill.isHidden = true }
        }
    }

    /// Debug socket: optionally scroll ("bottom" or 0…1, as a user scroll would), then report.
    func debugScroll(_ arg: String?) -> String {
        if arg == "bottom" { jumpToLatest() }
        else if let arg, let v = Double(arg) { terminalView.scroll(toPosition: v); refreshScroller(flash: true) }
        // Spec 9c.4 I2: picture memory too (images/resident/released/unavailable, decoded MB).
        let k = kittyMemoryStats()
        let kitty = k.map { " kitty=\($0.images)/\($0.residentImages)/\($0.releasedImages)/\($0.unavailableImages) \(String(format: "%.1f", Double($0.residentBytes) / 1_048_576))MB" } ?? ""
        return "back=\(isScrolledBack)\(kitty) knob=\(scrollIndicator.enabled) alpha=\(scrollIndicator.alphaValue) value=\(String(format: "%.3f", scrollIndicator.value)) prop=\(String(format: "%.3f", scrollIndicator.proportion)) pill=\(!jumpPill.isHidden) new=\(jumpPill.newLines) strip=\(scrollIndicator.frame)"
    }

    func jumpToLatest() {
        terminalView.scroll(toPosition: 1)
        refreshScroller(flash: false)
    }

    /// End returns to the bottom while scrolled up (otherwise it goes to the program as usual).
    private static var endMonitor: Any?
    private static func installEndKey() {
        guard endMonitor == nil else { return }
        endMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 119,   // End
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let term = event.window?.firstResponder as? LuarTerminalView,
                  let core = term.marks.core else { return event }
            return MainActor.assumeIsolated {
                guard core.isScrolledBack else { return event }
                core.jumpToLatest()
                return nil
            }
        }
    }

    /// Where relative paths in the output are resolved.
    var linkCwd: String? { currentCwd ?? launchCwd }

    /// Hands a Cmd-clicked link to the host (OpenRouter by default: web → browser, file → Preview).
    func open(_ target: OpenTarget) {
        if let delegate { delegate.terminal(self, open: target) } else { OpenRouter.open(target) }
    }

    /// An OSC 8 or SwiftTerm-detected link: web, mail and existing local files only.
    func openLink(_ link: String, reveal: Bool = false) {
        guard let target = Self.target(forLink: link, cwd: linkCwd) else { return }
        if reveal, case .file(let url, _) = target {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            open(target)
        }
    }

    static func target(forLink link: String, cwd: String?) -> OpenTarget? {
        if let u = URL(string: link), let scheme = u.scheme?.lowercased() {
            switch scheme {
            case "http", "https", "mailto": return .web(u)
            case "file":
                guard FileManager.default.fileExists(atPath: u.path) else { return nil }
                return .file(URL(fileURLWithPath: u.path), line: nil)
            default: return nil
            }
        }
        // Not a URL: a path, possibly with ":line[:col]".
        var d = LinkDetector()
        d.cwd = cwd
        guard let m = d.match(line: link, col: 0), m.text.count == link.count else { return nil }
        return m.openTarget
    }

    private func handleOsc(code: Int, payload: String) {
        switch code {
        case 9:
            // Plain OSC 9 is an iTerm2/Ghostty notification. "9;4;…" is ConEmu progress, and other
            // "9;<n>;…" forms are ConEmu commands: not notifications.
            if payload.range(of: "^[0-9]+(;|$)", options: .regularExpression) != nil { return }
            notify(.osc9, title: nil, body: payload)
        case 777:
            // rxvt-unicode: "notify;Title;Body" (the body may itself contain ';').
            let parts = payload.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.first == "notify" else { return }
            notify(.osc777, title: parts.count > 1 ? parts[1] : nil, body: parts.count > 2 ? parts[2] : nil)
        case 99:
            if let n = kitty.feed(payload) { notify(.osc99, title: n.title, body: n.body) }
        default:
            break
        }
    }

    /// Program-supplied text for UI outside the grid: no control characters, no bidi overrides or
    /// invisible formatting, bounded length.
    static func sanitize(_ s: String) -> String {
        let banned: Set<UInt32> = [0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                   0x2066, 0x2067, 0x2068, 0x2069, 0x061C, 0xFEFF]
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            if u.value < 0x20 || (0x7F...0x9F).contains(u.value) {
                if u == "\n" || u == "\t" { out.append(" ") }
                continue
            }
            if banned.contains(u.value) { continue }
            out.append(u)
            if out.count >= 1000 { break }
        }
        return String(out).trimmingCharacters(in: .whitespaces)
    }
}


// MARK: - Command blocks

/// A block plus the SwiftTerm lines its rows were read from, so the rows can be found again after a
/// reflow or a scrollback clear (BufferLine objects keep their identity through both).
private struct TrackedBlock {
    var block: CommandBlock
    var promptLine: BufferLine?
    var outputLine: BufferLine?
    var endLine: BufferLine?
}

/// One OSC 6973 mark with the cursor's exact place, captured inside the parser.
struct BlockMark: @unchecked Sendable {
    enum Kind { case promptStart, inputStart, commandStart(String), commandEnd(Int32?) }
    var kind: Kind
    /// Absolute (scroll-invariant) row of the cursor.
    var row: Int
    var col: Int
    /// Lines trimmed off the top so far (SwiftTerm's linesTop); goes down only on a scrollback clear.
    var linesTop: Int
    /// The cursor's line, for re-anchoring. Only compared by identity, under the terminal lock.
    var line: BufferLine?
    var at: Date
}

extension SwiftTermCore {
    var commandBlocks: [CommandBlock] { tracked.map(\.block) }
    var lastCommand: CommandBlock? { tracked.last?.block }
    var grid: TerminalGrid? { terminalView.terminalInputStateSnapshot().map { TerminalGrid(cols: $0.dimensions.cols, rows: $0.dimensions.rows, isAlternate: $0.isAlternateBuffer) } }

    /// Called on the main actor, in parser order, for each OSC 6973 mark.
    fileprivate func mark(_ m: BlockMark) {
        if m.linesTop < lastMarkLinesTop { reanchor() }   // scrollback cleared (`clear`, ESC[3J, RIS)
        lastMarkLinesTop = m.linesTop
        var changed = false
        switch m.kind {
        case .promptStart:
            claudeSaid = false   // an integrated prompt: whatever ran (Claude included) has exited
            claudeGroup = nil
            // A prompt after a command whose D never came (shell killed mid-hook, `exec`): close it.
            if var last = tracked.last, last.block.isRunning {
                last.block.endRow = max(last.block.outputStartRow, m.row)
                last.block.finishedAt = m.at
                last.endLine = m.line
                tracked[tracked.count - 1] = last
                changed = true
            }
            changed = dropBlocks(endingAfter: m.row) || changed
            pendingPrompt = (m.row, m.line)
        case .inputStart:
            break
        case .commandStart(let command):
            var promptRow = pendingPrompt?.row ?? max(0, m.row - 1)
            var promptLine = pendingPrompt?.line
            if promptRow >= m.row {
                // No prompt mark above the output (ESC[2J / Ctrl-L redrew the prompt in place).
                promptRow = max(0, m.row - 1)
                promptLine = nil
            }
            changed = dropBlocks(endingAfter: promptRow) || changed
            let block = CommandBlock(id: nextBlockID, command: command, cwd: currentCwd, promptRow: promptRow,
                                     outputStartRow: m.row, endRow: nil, exitCode: nil, startedAt: m.at, finishedAt: nil)
            nextBlockID += 1
            tracked.append(TrackedBlock(block: block, promptLine: promptLine, outputLine: m.line, endLine: nil))
            if tracked.count > Self.maxBlocks { tracked.removeFirst(tracked.count - Self.maxBlocks) }
            pendingPrompt = nil
            changed = true
        case .commandEnd(let code):
            guard var last = tracked.last, last.block.isRunning else { break }
            if m.row < last.block.outputStartRow {
                // The command cleared the screen and scrollback (`clear`): its rows are gone.
                tracked.removeLast()
            } else {
                // D comes at column 0 after zsh's PROMPT_SP; mid-line means output without a newline.
                last.block.endRow = m.row + (m.col > 0 ? 1 : 0)
                last.block.exitCode = code
                last.block.finishedAt = m.at
                last.endLine = m.col > 0 ? nil : m.line
                tracked[tracked.count - 1] = last
            }
            changed = true
        }
        if changed { notifyBlocks() }
    }

    /// Drops blocks that reach past `row`: the screen was cleared in place and redrawn above them.
    private func dropBlocks(endingAfter row: Int) -> Bool {
        let before = tracked.count
        tracked.removeAll { t in
            t.block.promptRow > row || (t.block.endRow ?? Int.max) > row && !t.block.isRunning
        }
        return tracked.count != before
    }

    fileprivate func notifyBlocks() {
        let blocks = commandBlocks
        delegate?.terminal(self, blocksChanged: blocks)
        blockObserver?.commandBlocksChanged(self)
    }

    /// Re-finds every block's rows from its lines (after a reflow or scrollback clear). Blocks whose
    /// prompt line is gone are dropped.
    func reanchor() {
        guard let t = terminalView.marks.terminal, !tracked.isEmpty || pendingPrompt != nil else { return }
        var wanted = Set<ObjectIdentifier>()
        for b in tracked {
            for l in [b.promptLine, b.outputLine, b.endLine] { if let l { wanted.insert(ObjectIdentifier(l)) } }
        }
        if let l = pendingPrompt?.line { wanted.insert(ObjectIdentifier(l)) }
        var found: [ObjectIdentifier: Int] = [:]
        var top = 0
        t.terminalLock.withLock {
            guard !t.isCurrentBufferAlternate else { return }
            top = t.buffer.totalLinesTrimmed
            var i = 0
            while found.count < wanted.count, let line = t.bufferLine(atRow: i) {
                let id = ObjectIdentifier(line)
                if wanted.contains(id), found[id] == nil { found[id] = top + i }
                i += 1
            }
        }
        lastMarkLinesTop = top
        func row(_ l: BufferLine?) -> Int? { l.flatMap { found[ObjectIdentifier($0)] } }
        let before = tracked.map(\.block)
        var out: [TrackedBlock] = []
        var floor = Int.min
        for var b in tracked {
            guard let p = row(b.promptLine) ?? row(b.outputLine).map({ $0 - 1 }), p >= floor else { continue }
            let o = row(b.outputLine) ?? p + 1
            guard o > p else { continue }
            b.block.promptRow = p
            b.block.outputStartRow = o
            if !b.block.isRunning { b.block.endRow = row(b.endLine) ?? max(o, b.block.endRow ?? o) }
            floor = b.block.endRow ?? o
            out.append(b)
        }
        // An end line lost in the reflow (a soft-wrapped row): the next prompt starts there.
        for i in out.indices.dropLast() where out[i].endLine.flatMap({ found[ObjectIdentifier($0)] }) == nil {
            out[i].block.endRow = max(out[i].block.outputStartRow, out[i + 1].block.promptRow)
        }
        tracked = out
        if let p = pendingPrompt { pendingPrompt = row(p.line).map { ($0, p.line) } ?? pendingPrompt }
        if tracked.map(\.block) != before { notifyBlocks() }
    }

    func blockViewport() -> BlockViewport? {
        guard let t = terminalView.marks.terminal else { return nil }
        var vp: BlockViewport?
        var trimmed = 0
        let gridHeight = terminalView.frame.height
        let gridTop = terminalView.superview.map { $0.isFlipped ? terminalView.frame.minY : $0.bounds.height - terminalView.frame.maxY } ?? 0
        let width = terminalView.frame.width
        t.terminalLock.withLock {
            let buf = t.buffer
            let rows = t.rows
            guard rows > 0 else { return }
            trimmed = buf.totalLinesTrimmed
            let count = BlockMarks.lineCount(t, hint: buf.yDisp + rows)
            let yBase = max(0, count - rows)
            vp = BlockViewport(topRow: trimmed + buf.yDisp, rows: rows,
                               cellHeight: gridHeight > 0 ? gridHeight / CGFloat(rows) : 0,
                               gridTop: gridTop, gridWidth: width,
                               cursorRow: trimmed + yBase + buf.y,
                               isAlternateScreen: t.isCurrentBufferAlternate,
                               isScrolledBack: buf.yDisp < yBase)
        }
        if trimmed < lastMarkLinesTop, !reanchorQueued {
            reanchorQueued = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.reanchorQueued = false
                    self?.reanchor()
                }
            }
        }
        return vp
    }

    func text(ofRows rows: Range<Int>) -> String {
        guard let t = terminalView.marks.terminal, !rows.isEmpty else { return "" }
        var out = ""
        t.terminalLock.withLock {
            guard !t.isCurrentBufferAlternate else { return }
            var first = true
            for r in rows {
                guard let line = t.getScrollInvariantLine(row: r) else { continue }
                if !first && !line.isWrapped { out += "\n" }
                first = false
                // Cells never written (tab stops, cursor jumps) read as NUL: they're spaces on screen.
                out += line.translateToString(trimRight: true, skipNullCellsFollowingWide: true)
                    .replacingOccurrences(of: "\u{0}", with: " ")
            }
        }
        return out
    }

    func output(of block: CommandBlock) -> String {
        var rows = block.outputRows
        if block.isRunning, let vp = blockViewport() { rows = block.outputStartRow..<max(block.outputStartRow, vp.cursorRow) }
        var text = text(ofRows: rows)
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    /// Control characters, and those that make a line read differently than it is.
    private static func hides(_ u: Unicode.Scalar) -> Bool {
        u != "\n" && u != "\t" && (u.properties.generalCategory == .control || u.properties.isBidiControl || u.properties.isDefaultIgnorableCodePoint && u.properties.generalCategory == .format)
    }

    /// Whether the block's command stands where it was typed, letter for letter; blanks aside, which wrap and align.
    func isOnScreen(_ block: CommandBlock) -> Bool {
        var there = Substring(text(ofRows: block.promptRow..<max(block.promptRow + 1, block.outputStartRow)).filter { !$0.isWhitespace })
        for l in block.command.split(whereSeparator: \.isNewline) {
            let want = l.filter { !$0.isWhitespace }
            guard !want.isEmpty else { continue }
            guard let at = there.range(of: want) else { return false }
            there = there[at.upperBound...]
        }
        return true
    }

    @discardableResult
    func rerun(_ block: CommandBlock) -> Bool {
        guard isRunning, pendingPrompt != nil, tracked.last.map({ !$0.block.isRunning }) ?? true,
              let vp = blockViewport(), !vp.isAlternateScreen else { return false }
        let command = block.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, block.command.count < BlockMarks.longest, !command.unicodeScalars.contains(where: Self.hides) else { return false }
        send("\u{15}")   // ^U: clear anything half-typed at the prompt
        if command.contains("\n") || command.contains("\t") { paste(command) } else { send(command) }
        send("\r")
        return true
    }
}

/// Holds the parser-side half of block tracking. SwiftTerm doesn't expose its Terminal from the view,
/// but it passes it to TerminalDelegate callbacks, which run inside the parser with the terminal lock
/// held. LuarTerminalView catches it on the first one (a hide+show cursor no-op fed at creation) and
/// registers a synchronous OSC 6973 handler on it. That handler sees the buffer exactly as it is at
/// the mark, so rows are exact even when the mark and a burst of output arrive in one read (the async
/// `observeOscEvents` only reports the screen-relative cursor, not the scroll position).
final class BlockMarks: @unchecked Sendable {
    /// A longer command is cut here, and can't be run again.
    static let longest = 10_000
    private let lock = NSLock()
    private var _terminal: Terminal?
    /// Main actor only.
    nonisolated(unsafe) weak var core: SwiftTermCore?

    /// The view's Terminal once captured. Use only under `terminal.terminalLock`.
    var terminal: Terminal? {
        lock.lock(); defer { lock.unlock() }
        return _terminal
    }

    /// Under the terminal lock (parser thread, or main during a feed).
    func capture(_ t: Terminal) {
        lock.lock()
        let first = _terminal == nil
        if first { _terminal = t }
        lock.unlock()
        guard first else { return }
        t.registerOscHandler(code: ShellIntegration.oscCode) { [weak self, unowned(unsafe) t] payload in
            self?.handle(payload, t)
        }
    }

    /// Number of lines in the active buffer. `bufferLine(atRow:)` is the only public bound, so probe
    /// from a hint (yDisp + rows, exact unless the user scrolled back). Under the terminal lock.
    static func lineCount(_ t: Terminal, hint: Int) -> Int {
        var lo = max(0, hint - 1)
        while lo > 0, t.bufferLine(atRow: lo) == nil { lo /= 2 }
        guard t.bufferLine(atRow: lo) != nil else { return 0 }
        var step = 1
        var hi = lo + 1
        while t.bufferLine(atRow: hi) != nil { lo = hi; hi += step; step *= 2 }
        // lines exist at lo, not at hi
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if t.bufferLine(atRow: mid) != nil { lo = mid } else { hi = mid }
        }
        return lo + 1
    }

    /// Parser thread, terminal lock held.
    private func handle(_ payload: ArraySlice<UInt8>, _ t: Terminal) {
        guard !t.isCurrentBufferAlternate, let first = payload.first else { return }
        let kind: BlockMark.Kind
        // Only the shell's own hooks know the key: a mark in a file somebody prints is nothing.
        let parts = payload.split(separator: UInt8(ascii: ";"), maxSplits: 2, omittingEmptySubsequences: false)
        guard parts[0].count == 1, parts.count > 1, parts[1].elementsEqual(ShellIntegration.key.utf8) else { return }
        let rest = parts.count > 2 ? String(decoding: parts[2], as: UTF8.self) : ""
        switch first {
        case UInt8(ascii: "A"): kind = .promptStart
        case UInt8(ascii: "B"): kind = .inputStart
        case UInt8(ascii: "C"):
            let raw = rest.removingPercentEncoding ?? rest
            kind = .commandStart(String(raw.prefix(Self.longest)))
        case UInt8(ascii: "D"): kind = .commandEnd(Int32(rest.prefix(12)))
        default: return
        }
        let buf = t.buffer
        let rows = t.rows
        let count = Self.lineCount(t, hint: buf.yDisp + rows)
        let index = max(0, count - rows) + buf.y
        let m = BlockMark(kind: kind, row: buf.totalLinesTrimmed + index, col: buf.x,
                          linesTop: buf.totalLinesTrimmed, line: t.bufferLine(atRow: index), at: Date())
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { core?.mark(m) }
        }
    }
}

/// Key press → "the next output is latency-critical" (LuarTerminalView.latency). Any thread.
final class LatencyNudge: Sendable {
    /// How long after a key press output counts as its echo. A local echo takes well under 1 ms and a
    /// shell or Claude redraw a few ms; 40 ms also covers a busy program without catching unrelated
    /// streaming for long.
    static let window: UInt64 = 40_000_000
    private struct State { var until: UInt64 = 0; var pending = false }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func keyPressed() {
        let t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + Self.window
        state.withLock { $0.until = t }
    }

    /// Parse thread, after a batch was applied. True: draw now (at most one draw in flight).
    func outputArrived() -> Bool {
        state.withLock { s in
            guard !s.pending, s.until != 0 else { return false }
            if clock_gettime_nsec_np(CLOCK_UPTIME_RAW) > s.until { s.until = 0; return false }
            s.pending = true
            return true
        }
    }

    func drew() { state.withLock { $0.pending = false } }
}

/// Output batches parsed, and a one-shot "tell me about the next batch" flag. Any thread; a lock and an
/// increment per batch.
final class OutputTracker: Sendable {
    private struct State { var seq: UInt64 = 0; var notify = false }
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Parse thread, once per batch. True when the main thread asked to hear about this one.
    func batch() -> Bool {
        state.withLock { s in
            s.seq &+= 1
            let n = s.notify
            s.notify = false
            return n
        }
    }
    var seq: UInt64 { state.withLock { $0.seq } }
    func notifyOnNextBatch(_ on: Bool = true) { state.withLock { $0.notify = on } }
}

/// Extra process-output callbacks beside Luar's own (the unread-output watch, Bench, tests), each
/// with a token to remove it. Any thread; called outside the lock, in the order added.
final class ExtraOutputHandler: Sendable {
    private struct State { var next = 1; var handlers: [(token: Int, run: @Sendable () -> Void)] = [] }
    private let state = OSAllocatedUnfairLock(initialState: State())
    func add(_ h: @escaping @Sendable () -> Void) -> Int {
        state.withLock { s in
            let t = s.next
            s.next += 1
            s.handlers.append((t, h))
            return t
        }
    }
    func remove(_ token: Int) { state.withLock { $0.handlers.removeAll { $0.token == token } } }
    func removeAll() { state.withLock { $0.handlers.removeAll() } }
    func call() {
        let hs = state.withLock { $0.handlers }
        for h in hs { h.run() }
    }
}

/// SwiftTerm's TerminalView fed from a PtyChannel (M6: a local pty or a luar-ptyd session; before M6 this
/// was a LocalProcessTerminalView, whose glue lives in PtyChannel.swift now), plus the two parser callbacks
/// blocks need: the Terminal handed to the first delegate call (BlockMarks), and main/alternate screen
/// switches (blocks hide on the alternate screen).
final class LuarTerminalView: TerminalView, PtyChannelSink {
    nonisolated let marks = BlockMarks()

    // MARK: The pty

    /// Set once, from the spawn queue, before the channel delivers anything.
    nonisolated private let channelBox = OSAllocatedUnfairLock<PtyChannel?>(initialState: nil)
    nonisolated var channel: PtyChannel? { channelBox.withLock { $0 } }
    nonisolated func install(_ ch: PtyChannel) { channelBox.withLock { $0 = ch } }

    /// Luar's own per-batch handler (`installOutputObserver`). In a class box: a bare closure as a lock's
    /// generic state is re-thunked by every `withLock { $0 }` read (inout reabstraction), so each output batch
    /// would nest one more thunk until the read thread's stack overflowed.
    private final class HandlerBox: Sendable {
        let run: @Sendable () -> Void
        init(_ run: @escaping @Sendable () -> Void) { self.run = run }
    }
    nonisolated private let ownOutputHandler = OSAllocatedUnfairLock<HandlerBox?>(initialState: nil)

    /// The channel's read thread: parse now (as LocalProcess's direct delivery did), then the handlers.
    nonisolated func ptyOutput(_ bytes: ArraySlice<UInt8>) {
        feed(byteArray: bytes)
        ownOutputHandler.withLock { $0 }?.run()
    }

    func ptyExited(_ code: Int32?) {
        programStatusProcessExited()
        marks.core?.ptyExited(code)
    }

    func ptyReplayDone(bytes: Int) {
        marks.core?.replayDone(bytes: bytes)
    }

    /// The grid as a pty size (pixels too, for programs that size images by them).
    func ptyWindowSize() -> winsize {
        let dims = terminalDimensions
        // Any Terminal will do: SwiftTerm answers from its cached cell size.
        let px = marks.terminal.flatMap { cellSizeInPixels(source: $0) }
        return winsize(ws_row: UInt16(clamping: dims.rows), ws_col: UInt16(clamping: dims.cols),
                       ws_xpixel: UInt16(clamping: (px?.width ?? 0) * dims.cols),
                       ws_ypixel: UInt16(clamping: (px?.height ?? 0) * dims.rows))
    }

    /// Tells the pty the grid's size when it differs. True when the pty's size changed.
    @discardableResult
    func syncPtySize() -> Bool {
        guard let ch = channel else { return false }
        return ch.setWindowSize(ptyWindowSize())
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if window != nil { syncPtySize() }
    }

    // MARK: Fast typing: the echo gets a frame now, not on the next vsync (spec 9b.1)

    /// While SwiftTerm's display link is running (fast typing, or output), dirty content waits for the
    /// next vsync tick: the burst bench measured 9.9 ms p50 / 17.7 ms p95 key → frame against 1.8 ms
    /// when the link is idle. Output that arrives within `window` of a key press is the echo the user
    /// is waiting for, so it is drawn right away (one synchronous Metal frame on main). Output the user
    /// didn't just type keeps the display cadence, so streaming costs nothing extra.
    nonisolated let latency = LatencyNudge()
    /// Other process-output handlers (unread watch, bench, tests). SwiftTerm keeps a single handler and
    /// Luar's is installed at creation; see `setProcessOutputHandler(_:)` below.
    nonisolated private let extraOutputHandler = ExtraOutputHandler()
    /// Counts output batches; tells SwiftTermCore about the first one after it asked (hidden refresh).
    nonisolated let outputTracker = OutputTracker()

    /// Installs Luar's process-output handler (parse thread, once per batch; a lock and a compare
    /// unless a key was just pressed). Called once by SwiftTermCore.
    func installOutputObserver() {
        let nudge = latency
        let extra = extraOutputHandler
        let tracker = outputTracker
        let handler: @Sendable () -> Void = { [weak self] in
            extra.call()
            if tracker.batch() {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.marks.core?.outputWhileHidden() }
                }
            }
            guard nudge.outputArrived() else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.latencyFrame() }
            }
        }
        ownOutputHandler.withLock { $0 = HandlerBox(handler) }
    }

    /// Adds a handler next to Luar's own and any others instead of replacing them, so the unread-output
    /// watch and Bench coexist. Parse thread; keep it short. The token removes it.
    @discardableResult
    nonisolated func setProcessOutputHandler(_ handler: @escaping @Sendable () -> Void) -> Int {
        extraOutputHandler.add(handler)
    }

    nonisolated func removeProcessOutputHandler(_ token: Int) { extraOutputHandler.remove(token) }

    /// Removes every extra handler (Luar's own stays).
    nonisolated func clearExtraOutputHandler() { extraOutputHandler.removeAll() }

    /// Every typed key that becomes input passes here (letters, Return, arrows, Ctrl-keys via
    /// insertText/doCommand). Kitty-protocol and a few control-byte paths skip it; they keep the
    /// vsync cadence, which is still within a frame.
    override func interpretKeyEvents(_ eventArray: [NSEvent]) {
        latency.keyPressed()
        InputActivity.note()
        super.interpretKeyEvents(eventArray)
    }

    private func latencyFrame() {
        defer { latency.drew() }
        guard isUsingMetalRenderer, let w = window,
              w.occlusionState.contains(.visible) || !suspendsRenderingWhenNotVisible else { return }
        BenchProbe.mark("latency.frame")
        drawMetalFrameNow()
    }

    nonisolated override func showCursor(source: Terminal) {
        super.showCursor(source: source)
        marks.capture(source)
    }

    nonisolated override func hideCursor(source: Terminal) {
        super.hideCursor(source: source)
        marks.capture(source)
    }

    nonisolated override func bufferActivated(source: Terminal) {
        super.bufferActivated(source: source)
        marks.capture(source)
        let marks = marks
        DispatchQueue.main.async {
            MainActor.assumeIsolated { marks.core?.viewportChanged() }
        }
    }

    // MARK: R2 / R5 hooks (TerminalInteraction does the work)

    weak var interaction: TerminalInteraction?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { syncPtySize() }
        interaction?.movedToWindow(window)
    }

    override func mouseDown(with event: NSEvent) {
        // What lies under the pointer is the surface Metal draws on, and that takes no keyboard, so AppKit leaves it where it
        // was: in a file or in the list of files. (With the keys, typing went nowhere until that page was left.)
        if let window, window.firstResponder !== self { window.makeFirstResponder(self) }
        if interaction?.mouseDown(event) == true { return }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if interaction?.swallowsMouse == true { return }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if interaction?.mouseUp(event) == true { return }
        super.mouseUp(with: event)
    }

    override func paste(_ sender: Any) {
        if interaction?.paste(from: .general) == true { return }
        super.paste(sender)
    }

    // MARK: ⌘Z (Edit › Undo and Redo are for text fields)

    /// ⌘Z or ⇧⌘Z.
    static func isUndoKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        return (mods == .command || mods == [.command, .shift]) && event.charactersIgnoringModifiers?.lowercased() == "z"
    }

    /// A disabled menu item still swallows its key, so the focused terminal takes ⌘Z before the menu sees it and
    /// does what it did when no menu item had the key: Claude's keyboard mode gets it encoded
    /// (`shouldSendCommandKeyToTerminal`, set with the core); other programs get nothing.
    /// Called from the container's `performKeyEquivalent` (SwiftTerm's own isn't open to overrides).
    func takeUndoKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, Self.isUndoKey(event), let window, window.isKeyWindow, window.firstResponder === self else { return false }
        if withTerminalKeyboardFlags { keyDown(with: event); return true }
        selectNone()
        interpretKeyEvents([event])
        return true
    }

    private var withTerminalKeyboardFlags: Bool {
        guard let t = marks.terminal else { return false }
        return t.terminalLock.withLock { !t.keyboardEnhancementFlags.isEmpty }
    }

    /// Answered here so the menu items stop at the focused terminal, disabled: further up the responder chain the
    /// window would undo typing in some text field that isn't even focused.
    @objc func undo(_ sender: Any?) {}
    @objc func redo(_ sender: Any?) {}

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(undo(_:)) || item.action == #selector(redo(_:)) { return false }
        return super.validateUserInterfaceItem(item)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        interaction?.dragUpdated(sender) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        interaction?.dragUpdated(sender) ?? []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        interaction?.dragEnded()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        interaction?.drop(sender.draggingPasteboard) ?? false
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        interaction?.dragEnded()
    }
}

// MARK: - Links, image paste, drops (R2, R5)

extension LinkDetector.Match {
    var openTarget: OpenTarget {
        switch target {
        case .web(let url): return .web(url)
        case .file(let path, let line, _, let isDirectory):
            return .file(URL(fileURLWithPath: path, isDirectory: isDirectory), line: line)
        }
    }
}

/// Cmd-hover / Cmd-click links, ⌘V of images, and drops for one core.
///
/// Costs nothing until Cmd is pressed: a `.flagsChanged` monitor (modifier presses only) runs while
/// the view is in a window, and a `.mouseMoved` monitor only while Cmd is held. The underline and
/// drop highlight are drawn by an overlay that exists only while there is something to show.
@MainActor
final class TerminalInteraction {
    weak var core: SwiftTermCore?
    unowned let term: LuarTerminalView
    unowned let container: NSView

    /// What a Cmd-click resolves to, in screen rows.
    struct Hit: Equatable {
        var target: OpenTarget
        var isDirectory: Bool
        /// OSC 8 link: SwiftTerm underlines it already.
        var explicit: Bool
        var spans: [LinkDetector.Span]
    }

    private var flagsMonitor: Any?
    private var moveMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var cmdDown = false
    private var lastCell: Position?
    private(set) var hover: Hit?
    private var pendingClick: Hit?
    private var overlay: InteractionOverlay?
    private var dropHighlight = false
    private var cursorIsHand = false

    /// Tests: opening folders and revealing in Finder goes here instead of NSWorkspace.
    var finder: (URL, _ reveal: Bool) -> Void = { url, reveal in
        if reveal { SafeOpen.finder(url, true) } else { SafeOpen.file(url) }
    }

    init(core: SwiftTermCore, term: LuarTerminalView, container: NSView) {
        self.core = core
        self.term = term
        self.container = container
    }

    var swallowsMouse: Bool { pendingClick != nil }

    // MARK: Window / modifier tracking

    func movedToWindow(_ window: NSWindow?) {
        if window == nil {
            reset()
            if let m = flagsMonitor { NSEvent.removeMonitor(m); flagsMonitor = nil }
            return
        }
        guard flagsMonitor == nil else { return }
        // SwiftTerm's flagsChanged isn't overridable; a local monitor sees the same events and never
        // consumes them.
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.flagsChanged(event) }
            return event
        }
    }

    private func flagsChanged(_ event: NSEvent) {
        guard event.window === term.window, term.window?.isKeyWindow == true else { return }
        let down = event.modifierFlags.contains(.command)
        if down == cmdDown { return }
        if down { beginHover() } else { reset() }
    }

    private func beginHover() {
        cmdDown = true
        if moveMonitor == nil {
            moveMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                MainActor.assumeIsolated { self?.mouseMoved(event) }
                return event
            }
        }
        if resignObserver == nil, let w = term.window {
            // Cmd-Tab away: the Cmd release goes to another app.
            resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reset() }
            }
        }
        lastCell = nil
        if let w = term.window { updateHover(at: term.convert(w.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    /// Tests: what Cmd held over `point` shows (no monitors installed).
    func simulateCommandHover(at point: NSPoint) {
        cmdDown = true
        lastCell = nil
        updateHover(at: point)
    }

    var overlayVisible: Bool { overlay?.superview != nil }

    /// Cmd released, view detached, window resigned key: drop all hover state and monitors.
    func reset() {
        cmdDown = false
        if let m = moveMonitor { NSEvent.removeMonitor(m); moveMonitor = nil }
        if let o = resignObserver { NotificationCenter.default.removeObserver(o); resignObserver = nil }
        lastCell = nil
        setHover(nil)
    }

    private func mouseMoved(_ event: NSEvent) {
        guard event.window === term.window else { return }
        if !event.modifierFlags.contains(.command) { reset(); return }
        updateHover(at: term.convert(event.locationInWindow, from: nil))
    }

    /// Output scrolled or the view resized while Cmd is held: look again under the mouse.
    func contentMoved() {
        guard cmdDown, let w = term.window else { return }
        lastCell = nil
        updateHover(at: term.convert(w.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func updateHover(at point: NSPoint) {
        guard !OverlayCursor.covers(term.window), term.bounds.contains(point), let cell = cell(at: point) else {
            lastCell = nil
            setHover(nil)
            return
        }
        if cell == lastCell { return }
        lastCell = cell
        setHover(lookup(row: cell.row, col: cell.col))
    }

    private func setHover(_ hit: Hit?) {
        if hit != hover {
            hover = hit
            updateOverlay()
        }
        let hand = hit != nil
        if OverlayCursor.covers(term.window) { cursorIsHand = false; return }
        if hand != cursorIsHand {
            cursorIsHand = hand
            (hand ? NSCursor.pointingHand : NSCursor.iBeam).set()
        }
    }

    // MARK: Geometry

    /// Cell size the way SwiftTerm computes it (computeFontDimensions): the advance of "W" and the
    /// line height, snapped to the backing pixel grid.
    var cellSize: CGSize {
        let f = term.font
        let h = ceil((CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f)) * term.lineSpacing)
        var chars: [UniChar] = [0x57]
        var glyphs: [CGGlyph] = [0]
        let glyph = CTFontGetGlyphsForCharacters(f, &chars, &glyphs, 1) ? NSGlyph(glyphs[0]) : f.glyph(withName: "W")
        let w = f.advancement(forGlyph: glyph).width
        let scale = term.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        return CGSize(width: max(1, (w * scale).rounded() / scale), height: max(1, ceil(h * scale) / scale))
    }

    /// Screen cell under a point in the terminal view (not flipped: row 0 is at the top).
    func cell(at point: NSPoint) -> Position? {
        guard let dims = term.terminalInputStateSnapshot()?.dimensions, dims.cols > 0, dims.rows > 0 else { return nil }
        let size = cellSize
        let col = Int(point.x / size.width)
        let row = Int((term.bounds.height - point.y) / size.height)
        guard col >= 0, row >= 0, col < dims.cols, row < dims.rows else { return nil }
        return Position(col: col, row: row)
    }

    // MARK: Lookup

    /// The link at a screen cell: an OSC 8 link, else a URL or existing path found in the text.
    func lookup(row: Int, col: Int) -> Hit? {
        guard let t = term.marks.terminal, let core else { return nil }
        let window = 6
        var explicit: String?
        var rows: [LinkDetector.Row] = []
        var first = 0
        t.terminalLock.withLock {
            let screenRows = t.rows
            guard row < screenRows else { return }
            explicit = t.link(at: .screen(Position(col: col, row: row)), mode: .explicitOnly)
            guard explicit == nil else { return }
            let top = t.buffer.yDisp
            first = max(0, row - window)
            let last = min(screenRows - 1, row + window)
            for r in first...last {
                guard let line = t.bufferLine(atRow: top + r) else { rows.append(LinkDetector.Row("")); continue }
                let n = min(line.count, t.cols)
                var cells: [LinkDetector.Cell] = []
                cells.reserveCapacity(n)
                for c in 0..<n {
                    let cd = line[c]
                    let ch = cd.getCharacter()
                    cells.append(LinkDetector.Cell(ch: ch == "\u{0}" ? " " : ch, width: Int(cd.width)))
                }
                rows.append(LinkDetector.Row(cells: cells, isWrapped: line.isWrapped))
            }
        }
        if let explicit {
            guard let target = SwiftTermCore.target(forLink: explicit, cwd: core.linkCwd) else { return nil }
            var isDir: ObjCBool = false
            if case .file(let url, _) = target { _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) }
            return Hit(target: target, isDirectory: isDir.boolValue, explicit: true, spans: [])
        }
        guard !rows.isEmpty else { return nil }
        var detector = LinkDetector()
        detector.cwd = core.linkCwd
        guard let m = detector.match(rows: rows, row: row - first, col: col) else { return nil }
        var isDir = false
        if case .file(_, _, _, let d) = m.target { isDir = d }
        return Hit(target: m.openTarget, isDirectory: isDir, explicit: false,
                   spans: m.spans.map { .init(row: $0.row + first, cols: $0.cols) })
    }

    /// Opens a hit: web → browser, file → the host (Preview), folder → Finder; reveal (⇧) → Finder.
    func open(_ hit: Hit, reveal: Bool) {
        switch hit.target {
        case .web:
            core?.open(hit.target)
        case .file(let url, _):
            if reveal { finder(url, true) }
            // An app is a folder too: it is shown, never started (SafeOpen.swift).
            else if hit.isDirectory { finder(url, SafeOpen.runs(url)) }
            else { core?.open(hit.target) }
        }
    }

    // MARK: Clicks

    /// Cmd-click (optionally with Shift) on a link is ours: no selection change, nothing reported to
    /// the program. Anything else goes to SwiftTerm as before.
    func mouseDown(_ event: NSEvent) -> Bool {
        pendingClick = nil
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), flags.isDisjoint(with: [.control, .option]), event.clickCount == 1,
              let cell = cell(at: term.convert(event.locationInWindow, from: nil)),
              let hit = lookup(row: cell.row, col: cell.col) else { return false }
        pendingClick = hit
        return true
    }

    func mouseUp(_ event: NSEvent) -> Bool {
        guard let hit = pendingClick else { return false }
        pendingClick = nil
        open(hit, reveal: event.modifierFlags.contains(.shift))
        return true
    }

    // MARK: Paste

    /// ⌘V. True when handled here (an image for Claude); false for the normal text paste.
    func paste(from pb: NSPasteboard) -> Bool {
        guard let core else { return false }
        switch ImageInput.pasteAction(pb, claude: core.claudeActive) {
        case .text:
            return false
        case .controlV:
            sendControlV()
            return true
        case .paste(let text):
            core.paste(text)
            return true
        }
    }

    /// Ctrl+V through SwiftTerm's own key encoder, so it comes out right in legacy and kitty modes.
    func sendControlV() {
        let flags: NSEvent.ModifierFlags = [.control]
        let time = ProcessInfo.processInfo.systemUptime
        let win = term.window?.windowNumber ?? 0
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: time,
                                           windowNumber: win, context: nil, characters: "\u{16}",
                                           charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9) else { continue }
            if type == .keyDown { term.keyDown(with: e) } else { term.keyUp(with: e) }
        }
    }

    // MARK: Drops

    func dragUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        guard ImageInput.canDrop(info.draggingPasteboard) else { dragEnded(); return [] }
        if !dropHighlight { dropHighlight = true; updateOverlay() }
        let mask = info.draggingSourceOperationMask
        return mask.contains(.copy) ? .copy : mask.contains(.generic) ? .generic : mask.contains(.link) ? .link : .copy
    }

    func dragEnded() {
        if dropHighlight { dropHighlight = false; updateOverlay() }
    }

    func drop(_ pb: NSPasteboard) -> Bool {
        dragEnded()
        guard let core, let text = ImageInput.dropText(pb) else { return false }
        core.paste(text)
        if let w = term.window {
            w.makeFirstResponder(term)
        }
        return true
    }

    // MARK: Overlay

    private func updateOverlay() {
        let spans = (hover?.explicit == false ? hover?.spans : nil) ?? []
        guard !spans.isEmpty || dropHighlight else {
            overlay?.removeFromSuperview()
            overlay = nil
            return
        }
        guard term.superview === container else { return }
        let o = overlay ?? InteractionOverlay(frame: term.frame)
        if overlay == nil {
            overlay = o
            container.addSubview(o, positioned: .above, relativeTo: term)
        }
        o.frame = term.frame
        o.cell = cellSize
        o.spans = spans
        o.drop = dropHighlight
        o.color = term.nativeForegroundColor
        o.accent = term.caretColor
        o.needsDisplay = true
    }
}

/// Draws the Cmd-hover underline and the drop highlight above the terminal. Never takes the mouse.
private final class InteractionOverlay: NSView {
    var cell = CGSize(width: 1, height: 1)
    var spans: [LinkDetector.Span] = []
    var drop = false
    var color: NSColor = .textColor
    var accent: NSColor = .controlAccentColor

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.zPosition = 10
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let scale = window?.backingScaleFactor ?? 2
        let thickness = max(1, (1.2 * scale).rounded() / scale)
        color.setFill()
        for s in spans {
            let y = CGFloat(s.row + 1) * cell.height - thickness - 1 / scale
            NSRect(x: CGFloat(s.cols.lowerBound) * cell.width, y: y,
                   width: CGFloat(s.cols.count) * cell.width, height: thickness).fill()
        }
        if drop {
            let r = bounds.insetBy(dx: 3, dy: 3)
            let path = NSBezierPath(roundedRect: r, xRadius: DT.Radius.control, yRadius: DT.Radius.control)
            accent.withAlphaComponent(0.07).setFill()   // design-lint:allow drop-target tint over terminal text
            path.fill()
            accent.withAlphaComponent(0.85).setStroke()   // design-lint:allow drop-target outline
            path.lineWidth = 2
            path.stroke()
        }
    }
}

// MARK: - Container

/// Holds the SwiftTerm view while attached and keeps it sized to itself.
/// Lets the parse thread ask for a pill refresh only while the user is scrolled back, once per main turn.
final class ScrollWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var _active = false
    private var pending = false
    var active: Bool {
        get { lock.withLock { _active } }
        set { lock.withLock { _active = newValue } }
    }
    /// Parse thread: true when a main-thread refresh should be queued.
    func takeOutput() -> Bool {
        lock.withLock {
            guard _active, !pending else { return false }
            pending = true
            return true
        }
    }
    func drained() { lock.withLock { pending = false } }
}

private final class Container: NSView, ResizeCoordinatorHost {
    weak var core: SwiftTermCore?
    /// Paces grid (and so pty) resizes for this terminal (ResizeCoordinator.swift).
    private(set) lazy var resizeCoordinator = ResizeCoordinator(view: core?.terminalView)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Between paced resizes the grid can be wider than the container (shrinking): clip it.
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isOpaque: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        core?.terminalView.takeUndoKey(event) == true || super.performKeyEquivalent(with: event)
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        core?.containerWillMove(toSuperview: newSuperview)
        super.viewWillMove(toSuperview: newSuperview)
    }

    // setFrameSize (which also covers resizeSubviews) and layout() both land here; layoutTerminal
    // only touches the terminal when its snapped frame actually changes.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutTerminal()
    }

    override func layout() {
        super.layout()
        layoutTerminal()
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        resizeCoordinator.liveResizeBegan()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        resizeCoordinator.liveResizeEnded()
    }

    /// The terminal fills the container's width and a whole number of rows from the top, so the
    /// leftover below the last row is the container's own background (SwiftTerm paints it dark).
    /// A zero-sized container (not laid out yet) is ignored so the pty isn't resized to a 1-column grid.
    ///
    /// Size changes are paced by the coordinator (alternate screen: at most one per ~100 ms while
    /// the frame keeps changing; main screen: once the gesture ends; the last one always applied):
    /// in between, the current grid stays pinned to the top-left, clipped or with background beyond
    /// it, so the grid, the pty and the program's own layout change together.
    /// The terminal's frame in these bounds: full width, a whole number of rows from the top.
    private func terminalFrame(for term: LuarTerminalView) -> NSRect {
        let f = term.font
        let cell = ceil((CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f)) * term.lineSpacing)
        let height = cell > 0 ? max(cell, floor(bounds.height / cell) * cell) : bounds.height
        return NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
    }

    /// r3 speed: a hidden terminal takes the size it will have when shown, ahead of time (see
    /// SwiftTermCore.prepareHidden). Detached only; nothing is paced (nobody is watching), the grid,
    /// pty and reflow follow at once. True when the grid's frame changed.
    func prepareDetached(size: NSSize) -> Bool {
        guard let term = core?.terminalView, term.superview == nil, size.width >= 1, size.height >= 1 else { return false }
        if frame.size != size { setFrameSize(size) }   // layoutTerminal ignores a terminal it doesn't hold
        let target = terminalFrame(for: term)
        guard term.frame.size != target.size else { return false }
        term.frame = target
        return true
    }

    /// V11: a panel or the sidebar is sliding (SwiftTermCore.holdResizes). Every attached terminal keeps its
    /// grid pinned top-left (clipped, or with background beyond) until the slide ends, then changes once.
    static var held = false

    func layoutTerminal() {
        guard let term = core?.terminalView, term.superview === self,
              bounds.width >= 1, bounds.height >= 1 else { return }
        let frame = terminalFrame(for: term)
        guard term.frame != frame else {
            resizeCoordinator.settled()
            core?.terminalLaidOut(frameChanged: false)
            return
        }
        let mainScreen = term.frame.size != frame.size && !(term.terminalInputStateSnapshot()?.isAlternateBuffer ?? false)
        let reflow = mainScreen && term.frame.width != frame.width
        if term.frame.size == frame.size || (!Self.held && resizeCoordinator.mayResizeNow(mainScreen: mainScreen, reflow: reflow)) {
            let sizeChanged = term.frame.size != frame.size
            term.frame = frame
            resizeCoordinator.didResize()
            core?.terminalLaidOut(frameChanged: sizeChanged)
        } else {
            if term.frame.width < 1 || term.frame.height < 1, let core {
                // Never laid out (a tab shown for the first time) and its resize held back: give it a
                // frame that holds exactly its current grid (SwiftTerm's own optimal size plus half a
                // cell of slack, so the grid doesn't change and nothing reflows), so the attach can
                // draw a first frame in this turn. The real size follows right after the commit.
                let c = core.interaction.cellSize
                let opt = term.getOptimalFrameSize().size
                let size = NSSize(width: opt.width + c.width / 2, height: opt.height + c.height / 2)
                term.frame = NSRect(x: 0, y: bounds.height - size.height, width: size.width, height: size.height)
                core.terminalLaidOut(frameChanged: true)
            }
            let pinned = NSPoint(x: 0, y: bounds.height - term.frame.height)
            if term.frame.origin != pinned { term.setFrameOrigin(pinned) }
            // Held: nothing is scheduled; `holdResizes(false)` lays every attached terminal out again.
            if !Self.held { resizeCoordinator.deferResize(mainScreen: mainScreen) { [weak self] in self?.layoutTerminal() } }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { resizeCoordinator.leftWindow() }
        core?.containerMovedToWindow()
    }

    // `window.makeFirstResponder(core.view)` lands on the terminal.
    override var acceptsFirstResponder: Bool { core?.attached ?? false }
    override func becomeFirstResponder() -> Bool {
        if let core, core.attached {
            DispatchQueue.main.async { core.focus() }
        }
        return false
    }
}

// MARK: - Delegates

/// The view's TerminalViewDelegate: handles what Luar cares about (bell and OSC 52 included, which
/// LocalProcessTerminalView used to drop) and sends the terminal's bytes to the pty channel.
@MainActor
private final class DelegateProxy: TerminalViewDelegate {
    weak var core: SwiftTermCore?
    unowned let view: LuarTerminalView

    init(core: SwiftTermCore, view: LuarTerminalView) {
        self.core = core
        self.view = view
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        // Grid resizes are paced by ResizeCoordinator; the pty follows each one (TIOCSWINSZ).
        ResizeCoordinator.gridChanged(view)
        core?.sizeChanged()
    }
    func setTerminalTitle(source: TerminalView, title: String) {
        core?.titleChanged(title)
    }
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        core?.directoryChanged(directory)
    }
    /// Keys, pastes and the terminal's replies to queries, for the program.
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        core?.sendToPty(data)
    }
    func scrolled(source: TerminalView, position: Double) {
        core?.viewportChanged()
    }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    /// OSC 8 links SwiftTerm opens itself (TerminalInteraction normally takes Cmd-clicks first).
    /// Routed through the delegate: web, mail and existing local files only.
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        core?.openLink(link)
    }

    func bell(source: TerminalView) {
        core?.notify(.bell, title: nil, body: nil)
    }

    /// OSC 52 write from the program (Claude's /copy): a real copy request, honour it.
    func clipboardCopy(source: TerminalView, content: Data) {
        guard let s = String(data: content, encoding: .utf8) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(s, forType: .string)
    }
    /// OSC 52 read: denied. A program must not read the clipboard without the user pasting.
    func clipboardRead(source: TerminalView) -> Data? { nil }

    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}

    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {
        core?.statusChanged(records)
    }

    // Kitty clipboard protocol (OSC 5522): not offered, as before (mode 5522 reports unsupported).
    func kittyClipboardCapabilities(source: TerminalView) -> KittyClipboardCapabilities { [] }
    func kittyClipboardAvailableMimeTypes(source: TerminalView, location: KittyClipboardLocation) -> [String]? { nil }
    func kittyClipboardRead(source: TerminalView, location: KittyClipboardLocation, mimeType: String) -> KittyClipboardReadResult? { nil }
    func kittyClipboardWrite(source: TerminalView, location: KittyClipboardLocation, content: KittyClipboardWriteContent) -> KittyClipboardWriteResult { .unsupported }
    func kittyClipboardRequestPermission(source: TerminalView, request: KittyClipboardPermissionRequest) -> KittyClipboardPermissionResult { .deny }
}

// MARK: - OSC 99

/// Kitty desktop notifications: `OSC 99 ; key=val:key=val ; payload`. Chunks with the same `i` are
/// joined; `p=title` (default) / `p=body` say which part a chunk carries; `e=1` means base64;
/// `d=0` means more chunks follow. Other payload types (close, icon, query…) are ignored.
struct KittyNotificationAssembler {
    private var pending: [String: (title: String, body: String)] = [:]

    mutating func feed(_ raw: String) -> (title: String?, body: String?)? {
        let split = raw.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        let meta = split.first.map(String.init) ?? ""
        var payload = split.count > 1 ? String(split[1]) : ""
        var keys: [String: String] = [:]
        for kv in meta.split(separator: ":") {
            let p = kv.split(separator: "=", maxSplits: 1)
            if p.count == 2 { keys[String(p[0])] = String(p[1]) }
        }
        let id = keys["i"] ?? ""
        let part = keys["p"] ?? "title"
        if keys["e"] == "1" {
            payload = Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
                .flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        guard part == "title" || part == "body" else { return nil }
        var entry = pending[id] ?? (title: "", body: "")
        if part == "title" { entry.title += payload } else { entry.body += payload }
        if entry.title.count + entry.body.count > 4096 { pending[id] = nil; return nil }
        if keys["d"] == "0" {
            pending[id] = entry
            if pending.count > 32 { pending.removeAll() }
            return nil
        }
        pending[id] = nil
        guard !entry.title.isEmpty || !entry.body.isEmpty else { return nil }
        return (entry.title.isEmpty ? nil : entry.title, entry.body.isEmpty ? nil : entry.body)
    }
}

/// Hands a non-Sendable reference to a queue that is known to use it safely.
private struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

// MARK: - Pre-warmed spare shell (PtyHost.Spares, spec 9b.1)

extension SwiftTermCore: PtyHost.SpareCore {
    var ptyMasterFd: Int32 { spawning ? -1 : (terminalView.channel?.masterFd ?? -1) }

    /// The spare becomes the tab for `launch`: the folder and kind `start(_:)` would have recorded,
    /// then the activation line typed into the waiting `read -s` (echo is off, so it never shows).
    func prewarmRenderer() -> Bool { prewarmAsSpare() }

    func adoptSpare(_ launch: Launch, line: String) {
        launchCwd = launch.cwd
        if case .claude = launch.kind { claudeSaid = true }
        // M6: a spare in the helper becomes this tab's session there (no longer ends with this Luar).
        if let ch = terminalView.channel as? HelperPtyChannel, let id = launch.sessionId {
            ch.adopt(newId: id, meta: Self.meta(for: launch))
        }
        send(line + "\r")
        entered = false   // that was Luar's own line, not the person's
    }
}

/// Requests a SwiftTerm frame from any thread (TerminalView.requestRedraw is thread-safe).
private final class RedrawRequest: @unchecked Sendable {
    private weak var view: TerminalView?
    init(_ view: TerminalView) { self.view = view }
    func fire() { view?.requestRedraw() }
}
