import AppKit

/// Claude's own list (docs/redesign/prototype/app.js, `VIEW.tasks`): the plan on one cord with the session's lantern at the
/// step in hand, the subagents on another, and below, only while there is any, what the session left running in the
/// background: its output, its address, and a way to stop it.
@MainActor final class PlanPage: SidePanelPage, PanelPosable {
    let pageId = "tasks", title = "Tasks", symbolName = "checks"
    let view: NSView
    private let column = PanelColumn()
    private let verdict = MWords("", font: DT.verdict(), line: 34, balanced: true), cord = PlanCord(), helpers = HelperCord(slot: 28), running = PanelStack()
    private let helpersTitle = MSectionHeader("Subagents"), runningTitle = MSectionHeader("In the background"), moreHelpers = MWords("", font: DT.font(.footnote), color: DT.ink3)
    private lazy var earlier = MLink("", font: DT.font(.footnote), shy: true) { [weak self] in self?.allEnded = true; self?.column.glide(inside: []) { self?.fill() } }
    private lazy var empty = MEmptyState(art: .scene("no-tasks"), title: "Nothing on the list yet", message: "For bigger jobs Claude writes a list first, and ticks it off here.")

    private var context = SidePanelContext(isClaude: false), visible = false, allEnded = false, serving = 0
    private let watch = BackgroundWatch()
    private var observers: [NSObjectProtocol] = []
    private var folds: [String: (says: String, view: PageFold)] = [:], ports: [String: PageRow] = [:], open = Set<String>(), tails: [String: OutputTail] = [:]
    private static let ended = 3

    static func count(_ c: SidePanelContext) -> PanelCount? {
        let t = PanelReader.shared.plan(c.session)
        return t.isEmpty ? nil : .part(t.filter { $0.status == .completed }.count, of: t.count)
    }

    init() {
        view = Root(column)
        // An address and a button to stop it need more than facts do.
        column.asideWidth = { max(320, min(440, $0 * 0.4)) }
        (view as? Root)?.empty = empty
        watch.onChange = { [weak self] in self?.fill() }
    }

    /// The column, or the empty state in the middle.
    private final class Root: NSView {
        let column: PanelColumn
        var empty: NSView?
        init(_ c: PanelColumn) { column = c; super.init(frame: .zero); addSubview(c) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        var isEmpty = false {
            didSet {
                guard isEmpty != oldValue, let empty else { return }
                if isEmpty { addSubview(empty) } else { empty.removeFromSuperview() }
                column.isHidden = isEmpty
                needsLayout = true
            }
        }
        override func layout() { super.layout(); column.frame = bounds; empty?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - SidePanel.head)) }
    }

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        watch.setVisible(v)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if v {
            observers = [DataSpine.didChange, PanelReader.didChange].map { n in
                NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.fill() } }
            }
            tails.values.forEach { $0.start() }
        } else { tails.values.forEach { $0.stop() } }
        ask()
        fill()
    }
    /// A subagent's own line needs its transcript, which is followed only while a page asks.
    private var asked: UUID?
    private func ask() {
        let want = visible && context.isClaude ? context.tabId : nil
        guard want != asked else { return }
        if let asked { PanelData.feeds?.doneWithSteps(asked) }
        asked = want
        if let want { PanelData.feeds?.askSteps(want) }
    }

    func setContext(_ c: SidePanelContext) {
        let new = c.tabId != context.tabId
        context = c
        if new {
            allEnded = false; open = []
            tails.values.forEach { $0.stop() }
            tails = [:]; folds = [:]; ports = [:]
            column.toTop()
        }
        watch.show(c.session)
        ask()
        fill(moves: !new)
    }

    // MARK: Filling

    private func fill(moves: Bool = true) {
        guard visible else { return }
        let s = context.session, plan = PanelReader.shared.plan(s), face = PanelData.face(context.tabId), done = plan.filter { $0.status == .completed }.count
        let h = HelperCord.helpers(s), below = background()
        (view as? Root)?.isEmpty = plan.isEmpty && h.shown.isEmpty && below.isEmpty
        var blocks: [PanelColumn.Block] = []
        /// In a wide panel: the plan, and beside it who and what else is at work.
        func beside(_ b: [PanelColumn.Block]) -> [PanelColumn.Block] { plan.isEmpty ? b : b.map(\.aside) }
        if !plan.isEmpty {
            say(done == plan.count ? "All done" : done == 0 && !plan.contains { $0.status == .inProgress } ? "\(plan.count) step\(Say.plural(plan.count)) planned" : "\(done) of \(plan.count) done")
            cord.show(plan.map { PlanCord.Step(text: $0.text, status: $0.status) }, state: LanternState(rawValue: face?.state.rawValue ?? "") ?? .idle, line: face?.line ?? "", beats: face?.beats ?? 0, animated: moves)
            blocks = [.text(verdict), .rows(cord, gap: DT.Space.s12)]
        } else {
            let n = s?.runningAgents ?? 0, up = watch.scan.tasks.filter(\.running).count
            say(Self.verdict(helpers: n, commands: up, servers: serving))
            blocks = [.text(verdict)]
        }
        helpers.show(h.shown)
        if !h.shown.isEmpty {
            blocks += beside([.rows(helpersTitle, gap: DT.Space.s24), .rows(helpers, gap: DT.Space.s4)])
            if h.more > 0 { moreHelpers.text = "\(h.more) more finished earlier"; blocks += beside([.text(moreHelpers, gap: DT.Space.s4)]) }
        }
        if !below.isEmpty {
            if running.rows != below { running.rows = below }
            blocks += beside([.rows(runningTitle, gap: DT.Space.s24), .rows(running, gap: DT.Space.s4)])
            let more = allEnded ? 0 : watch.scan.tasks.filter { !$0.running }.count - Self.ended
            if more > 0 { earlier.text = "\(more) more that ended"; blocks += beside([.text(earlier, gap: DT.Space.s4)]) }
        }
        column.set(blocks)
    }
    /// What the page says when there is no plan. It counts all that stands below it.
    static func verdict(helpers n: Int, commands up: Int, servers: Int) -> String {
        if n > 0 { return "\(Say.number(n)) subagent\(n == 1 ? " is" : "s are") working" }
        if up > 0, servers > 0 { return "\(Say.number(up + servers)) things run in the background" }
        if servers > 0 { return "\(Say.number(servers)) server\(servers == 1 ? " runs" : "s run") in the background" }
        return up > 0 ? "\(Say.number(up)) command\(up == 1 ? " runs" : "s run") in the background" : "Nothing is running"
    }
    private func say(_ t: String) { if verdict.text != t { if !verdict.text.isEmpty { MMotion.crossfade(verdict) }; verdict.text = t } }

    // MARK: In the background

    /// What runs, then what ended last; then ports nobody named.
    private func background() -> [NSView] {
        let tasks = watch.scan.tasks, up = tasks.filter(\.running), over = tasks.filter { !$0.running }
        let served = DataSpine.shared?.servers.all.filter { $0.tab == context.tabId } ?? []
        var next: [String: (says: String, view: PageFold)] = [:], named = Set<UInt16>(), out: [NSView] = []
        for t in up + over.prefix(allEnded ? .max : Self.ended) {
            let mine = t.running ? served.first { $0.output != nil && $0.output == t.outputPath } : nil
            // One command and one process that listens: it is its address.
            let port = mine?.port ?? (t.running && up.count == 1 && Set(watch.scan.ports.map(\.pid)).count == 1 ? watch.scan.ports.first?.port : nil)
            if let port { named.formUnion(mine?.ports ?? [port]) }
            let v = row(t, port)
            next[t.key] = v
            out.append(v.view)
        }
        for k in tails.keys where next[k] == nil { tails.removeValue(forKey: k)?.stop() }
        folds = next
        var left: [String: PageRow] = [:]
        serving = Set(watch.scan.ports.filter { !named.contains($0.port) }.map(\.pid)).count
        for p in watch.scan.ports where !named.contains(p.port) && named.insert(p.port).inserted {
            let server = served.first { $0.isUp && ($0.pid == p.pid || $0.ports.contains(p.port)) }
            let k = "\(p.pid):\(p.port):\(server?.id ?? "")", r = ports[k] ?? PageRow(server?.name ?? p.process, lead: ArtIcon("globe", size: 16, tint: DT.ink2), end: .link("localhost:\(p.port)") { Self.visit(p.port) }, deeds: server.map { [stop($0)] } ?? [])
            if let server { r.toolTip = server.command }
            r.wideSlot = true; r.slotGap = DT.Space.s12
            left[k] = r
            out.append(r)
        }
        ports = left
        return out
    }
    /// Something a shell runs that listens: the same Stop as on the project's page.
    private func stop(_ s: Served) -> MIconButton {
        MIconButton("stop", label: "Stop", size: .row) { [weak self] in
            DataSpine.shared?.servers.stop(s.id) { e in if let e { Toasts.failed("Couldn’t stop \(LauncherFormat.clip(s.name, 34))", e.message, in: self?.view.window) } }
        }
    }
    private static func visit(_ port: UInt16) { URL(string: "http://localhost:\(port)").map { OpenRouter.open(.web($0)) } }

    private static func ago(_ d: Date) -> String { let s = Say.ago(d, Date()); return s.prefix(1).lowercased() + s.dropFirst() }
    private static func name(_ t: BgTask) -> String {
        if let l = t.label, !l.isEmpty { return l }
        return CommandWords.read(t.command).name ?? TranscriptReader.clip(t.command, 60)
    }

    private func row(_ t: BgTask, _ port: UInt16?) -> (says: String, view: PageFold) {
        let stopping = watch.stopping.contains(t.key), now = Date(), name = Self.name(t)
        let end: String = if stopping { "Stopping" } else { switch t.state {
        case .running: t.startedAt.map { "Up " + Say.short($0, now).replacingOccurrences(of: "now", with: "a moment") } ?? "Running"
        case .done: t.endedAt.map { "Finished " + Self.ago($0) } ?? "Finished"
        case .failed: t.endedAt.map { "Failed " + Self.ago($0) } ?? "Failed"
        case .killed: "Stopped"
        case .ended: "Ended"
        } }
        // The time goes on in the row that is there: a new one would shut its output, or take it back to its end.
        let how: String = switch t.state { case .running: "up"; case .done: "done"; case .failed: "failed"; case .killed: "stopped"; case .ended: "ended" }
        let says = "\(name)|\(port.map(String.init) ?? how)|\(stopping)|\(t.running)|\(t.pid != nil)"
        if let was = folds[t.key], was.says == says {
            if port == nil || stopping { was.view.row.ends(with: end) }
            return was
        }
        var failed = false
        if case .failed = t.state { failed = true }
        let lead: NSView = failed ? MSign(.failed) : ArtIcon(port != nil ? "globe" : "terminal", size: 16, tint: t.running ? DT.ink2 : DT.ink3)
        let stop = MIconButton("stop", label: "Stop", size: .row)
        stop.onClick = { [weak self, weak stop] in
            Ask.show(Question(title: "Stop “\(LauncherFormat.clip(name, 34))”?", message: "Claude started it, and only Claude can start it again.", yes: "Stop", no: "Keep it running"), from: stop) { _ in
                self?.watch.stop(t) { why in Toasts.failed("Couldn’t stop \(LauncherFormat.clip(name, 34))", why, in: self?.view.window) }
            }
        }
        let r = PageRow(name, lead: lead, end: port.map { p in stopping ? .words(end) : .link("localhost:\(p)") { Self.visit(p) } } ?? .words(end), deeds: t.running && !stopping && t.pid != nil ? [stop] : [])
        r.wideSlot = true; r.slotGap = DT.Space.s12
        r.toolTip = t.command
        r.menuAsked = { [.row(MMenuRow("Copy the command", symbol: "copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t.command, forType: .string) })] }
        let key = t.key, fold = PageFold(r) { [weak self] in self?.output(t) ?? PageOutput() }
        fold.onToggle = { [weak self] on in
            guard let self else { return }
            if on { self.open.insert(key) } else { self.open.remove(key) }
            self.column.glide(inside: [self.running]) {}
        }
        if open.contains(key) { fold.set(true) }
        fold.onShut = { [weak self] in if self?.open.contains(key) == false { self?.tails.removeValue(forKey: key)?.stop() } }
        return (says, fold)
    }

    private func output(_ t: BgTask) -> PageOutput {
        let v = PageOutput()
        v.onGrow = { [weak self] in self?.column.again() }
        guard let path = t.outputPath else { v.lines = ["$ " + t.command]; return v }
        let tail = tails[t.key] ?? OutputTail(path: path)
        func say() { v.lines = ["$ " + TranscriptReader.clip(t.command, 400)] + (tail.lineCount == 0 ? [tail.removed ? "Its output is gone: Claude cleared its folder." : "It hasn’t printed anything yet."] : tail.text.components(separatedBy: "\n")) }
        tail.onChange = { [weak v] in if v != nil { say() } }
        tails[t.key] = tail
        if visible { tail.start() }
        say()
        return v
    }

    func pose(open: String?, find: String?) {
        guard let n = open.flatMap(Int.init), let f = running.rows.dropFirst(n).first as? PageFold else { return }
        f.row.perform()
    }
}
