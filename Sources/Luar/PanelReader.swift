import AppKit

// What the panel knows about the session beside it: its transcript, read off the main thread and followed only while the
// panel is on screen, and what runs in its background, looked at only while Tasks is. Pages draw it; none of them reads
// a file.

@MainActor final class PanelReader {
    static let shared = PanelReader()
    /// The plan, the subagents or the token counts of the session shown moved.
    static let didChange = Notification.Name("MochiPanelReaderChanged")

    private(set) var session: LiveSession?
    private var active: TranscriptFeed?
    /// The last few, so that going back to a session reads only what is new.
    private var feeds: [TranscriptFeed] = []
    private static let kept = 6

    /// nil: the panel is closed, or there is nothing to read. Then no file is watched.
    func show(_ s: LiveSession?) {
        session = s
        guard active?.path != s?.transcriptPath || active == nil else { return }
        active?.stop()
        active = nil
        guard let path = s?.transcriptPath else { return }
        let feed = feeds.first { $0.path == path } ?? TranscriptFeed(path: path)
        feeds.removeAll { $0 === feed }
        feeds.insert(feed, at: 0)
        while feeds.count > Self.kept { feeds.removeLast().stop() }
        feed.onChange = { [weak self, weak feed] in
            guard let self, let feed, feed === self.active else { return }
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
        active = feed
        feed.start()
    }

    func summary(_ s: LiveSession?) -> TranscriptSummary? { s?.transcriptPath.flatMap { p in feeds.first { $0.path == p }?.summary } }
    func plan(_ s: LiveSession?) -> [InspectorModel.Task] { summary(s)?.tasks.map { InspectorModel.Task(text: $0.content, status: $0.status) } ?? [] }
    func agents(_ s: LiveSession?) -> [InspectorModel.Agent] {
        guard let s else { return [] }
        let all = InspectorModel.mergeAgents(launches: summary(s)?.agents ?? [], folder: s.agents, claudeAlive: s.isClaude)
        // They end with Claude, whatever was last written about them.
        return s.isClaude ? all : all.map { a in var a = a; if a.running { a.running = false; a.state = "stopped" }; return a }
    }
    /// 0 to 1, the number the status bar shows.
    func contextLeft(_ s: LiveSession?) -> Double? {
        if let id = s?.id, let left = SessionTurns.shared.reading(id).contextLeft { return left }
        guard let sum = summary(s), sum.contextTokens > 0 else { return nil }
        return max(0, 1 - Double(sum.contextTokens) / Double(InspectorModel.contextWindow(model: sum.model, contextTokens: sum.contextTokens)))
    }
}

/// The session's background commands and ports, while Tasks is on screen: the same engine and the same careful stop as
/// today's page.
@MainActor final class BackgroundWatch {
    var onChange: (() -> Void)?
    private(set) var scan = TasksScan(), stopping = Set<String>()
    private let engine = TasksEngine()
    private var session: LiveSession?, visible = false, scanning = false, again = false
    private var timer: Timer?, cadence: [NSObjectProtocol] = []
    private static var last: [UUID: TasksScan] = [:]

    func show(_ s: LiveSession?) {
        let new = session?.id != s?.id, moved = new || session?.claudePid != s?.claudePid || session?.transcriptPath != s?.transcriptPath || session?.shellPid != s?.shellPid
        session = s
        if new { scan = s.flatMap { Self.last[$0.id] } ?? TasksScan() }
        if moved { look() }
    }

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        cadence.forEach(NotificationCenter.default.removeObserver)
        cadence = []
        timer?.invalidate(); timer = nil
        guard v else { engine.pause(); return }
        cadence = LiveCadence.observe { [weak self] active in self?.beat(); if active { self?.look() } }
        beat()
        look()
    }

    /// Every 2 s while the app is in front, 10 behind another; none while the page is not on screen.
    private func beat() {
        timer?.invalidate()
        let t = Timer(timeInterval: LiveCadence.interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        t.tolerance = LiveCadence.leeway
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func look() {
        guard visible, let s = session else { return }
        if scanning { again = true; return }
        scanning = true
        let input = TaskSessionInput(tabId: s.id, name: s.name, shellPid: s.shellPid, claudePid: s.claudePid, transcriptPath: s.transcriptPath, isClaude: s.isClaude), engine = engine
        engine.queue.async { [weak self] in
            let found = engine.scan([input])
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanning = false
                Self.last[s.id] = found
                if self.session?.id == s.id, found != self.scan || found.tasks.contains(where: \.running) { self.scan = found; self.onChange?() }
                if self.again { self.again = false; self.look() }
            }
        }
    }

    /// Ends a background command: asked to stop, and made to after 3 s. Only ever one of this session's own processes.
    func stop(_ t: BgTask, failed: @escaping (String) -> Void) {
        guard let pid = t.pid, let start = t.pidStart, let s = session else { return }
        let roots = [s.claudePid ?? 0, s.shellPid].filter { $0 > 1 }, engine = engine, key = t.key
        stopping.insert(key)
        onChange?()
        engine.queue.async { [weak self] in
            switch TaskKiller.terminate(pid: pid, start: start, roots: roots) {
            case .failure(let e):
                DispatchQueue.main.async {
                    self?.stopping.remove(key)
                    self?.onChange?()
                    if case .gone = e { self?.look() } else { failed(e.message) }
                }
            case .success(let victims):
                DispatchQueue.main.async { self?.look() }
                engine.queue.asyncAfter(deadline: .now() + 3) {
                    TaskKiller.finish(victims)
                    DispatchQueue.main.async { self?.stopping.remove(key); self?.onChange?(); self?.look() }
                }
            }
        }
    }
}
