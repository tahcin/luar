import AppKit

// The right-hand inspector of the terminal window (spec 8.4 open question 3, mock docs/mock/Main.dc.html,
// `<aside aria-label="Session details">`): context / tokens / running stats, subagents, Claude's task list
// and files changed, plus a compact account usage block pinned at the bottom.
//
// No flash (spec 9b.7): the last details of each session are kept, so a session seen before shows them at
// once; one never read has blank card bodies (same heights) and a dash for the counts until the read lands.
//
// Cost (spec 6a): no timers; the only animation is one crossfade of the canvas when a session's details
// replace another's (MMotion). The session details are one custom view that lays
// out a list of draw ops when its model or width changes and draws them only then. The transcript is read
// incrementally on a utility queue, watched with FSWatch only while the inspector is visible, and the last
// few sessions' readers are kept so switching tabs or toggling the inspector never re-reads a transcript.

// MARK: - Model

/// Everything the inspector shows for one tab. Filled from a LiveSession + TranscriptSummary on the live
/// path and from demo data in the preview.
struct InspectorModel: Equatable {
    /// `ended`: Claude ran in this tab and has exited; its conversation can be resumed (QA A-6).
    enum Mode: Equatable { case none, shell, claude, ended }

    struct Agent: Equatable {
        var title: String
        var type: String
        var state: String          // "running", "done", "failed", "stopped", "running in background"
        var running: Bool
        var failed = false
        /// The subagent's own id, where the folder or the transcript names it.
        var id: String?
    }

    struct Task: Equatable {
        var text: String
        var status: TranscriptTask.Status
    }

    struct File: Equatable {
        var path: String           // relative to the session's folder when inside it
        var added: Int
        var removed: Int
    }

    var mode: Mode = .none
    /// False while a Claude session's transcript hasn't been read yet: the sections are unknown, not empty
    /// (no "No task list yet." that turns into a list a moment later).
    var loaded = true
    var context = "—"
    var tokens = "—"
    var running = "—"
    var agents: [Agent] = []
    var tasks: [Task] = []
    var files: [File] = []
    /// Ended: the account the conversation belongs to.
    var endedAccount = ""

    var runningAgents: Int { agents.filter(\.running).count }
    var doneTasks: Int { tasks.filter { $0.status == .completed }.count }
}

/// The account block at the bottom.
struct InspectorAccount: Equatable {
    var name: String
    var color: NSColor
    /// 5-hour usage, 0…100; nil when unknown.
    var percent: Double?
    var detail: String
}

extension InspectorModel {
    /// The model's context window. Claude Code writes the plain model id into the transcript (no "[1m]"
    /// suffix), so a context already past 200k also means the 1M window is in use.
    static func contextWindow(model: String?, contextTokens: Int) -> Int {
        let id = (model ?? "").lowercased()
        if id.contains("[1m]") || id.hasSuffix("-1m") || contextTokens > 200_000 { return 1_000_000 }
        // Claude 5 models run with a 1M window in Claude Code (its own status line says "/1.0M").
        if id.range(of: #"claude-(opus|sonnet|haiku|fable)-[5-9]"#, options: .regularExpression) != nil { return 1_000_000 }
        return 200_000
    }

    /// The "Tokens" stat: tokens Claude actually processed fresh this session (input, cache writes and
    /// output). Cache reads are left out: they re-count the whole context on every turn and quickly reach
    /// tens of millions, which says nothing useful.
    static func tokenCount(_ s: TranscriptSummary) -> Int {
        s.totalTokens.input + s.totalTokens.cacheWrite + s.totalTokens.output
    }

    /// The app's one compact count format (Fmt.compact, Store.swift).
    static func formatTokens(_ n: Int) -> String { Fmt.compact(n) }

    /// now, 12m, 1h 5m, 2h, 3d 4h.
    static func formatAge(_ t: TimeInterval) -> String {
        let m = Int(max(0, t) / 60)
        if m < 1 { return "now" }
        if m < 60 { return "\(m)m" }
        let h = m / 60, mm = m % 60
        if h < 24 { return mm == 0 ? "\(h)h" : "\(h)h \(mm)m" }
        let d = h / 24, hh = h % 24
        return hh == 0 ? "\(d)d" : "\(d)d \(hh)h"
    }

    static func build(session: LiveSession?, isShell: Bool, summary: TranscriptSummary?, now: Date = Date()) -> InspectorModel {
        var m = InspectorModel()
        guard let session else { return m }
        if isShell {
            if session.claudeSessionId != nil, !session.isClaude {
                m.mode = .ended
                m.endedAccount = session.account.displayName
            } else {
                m.mode = .shell
            }
            return m
        }
        m.mode = .claude
        m.loaded = summary != nil || session.transcriptPath == nil
        m.running = formatAge(now.timeIntervalSince(session.claudeStartedAt ?? session.startedAt))

        if let s = summary {
            if s.contextTokens > 0 {
                let window = contextWindow(model: s.model, contextTokens: s.contextTokens)
                m.context = "\(min(100, Int((Double(s.contextTokens) / Double(window) * 100).rounded())))%"
            }
            if s.assistantMessages > 0 { m.tokens = formatTokens(tokenCount(s)) }
            m.tasks = s.tasks.map { Task(text: $0.content, status: $0.status) }
            let base = session.cwd.isEmpty ? (s.cwd ?? "") : session.cwd
            m.files = s.files
                .sorted { ($0.lastAt ?? .distantPast) > ($1.lastAt ?? .distantPast) }
                .map { File(path: relativePath($0.path, to: base), added: $0.added, removed: $0.removed) }
        }
        m.agents = mergeAgents(launches: summary?.agents ?? [], folder: session.agents, claudeAlive: session.isClaude)
        return m
    }

    /// The transcript's Agent calls are authoritative for type, description, background and finished state;
    /// the subagents folder says whether a launched agent is still writing. Folder entries the transcript
    /// doesn't know yet (or nested agents' children) fill in. Running first, then the most recent.
    static func mergeAgents(launches: [AgentLaunch], folder: [SubagentInfo], claudeAlive: Bool) -> [Agent] {
        var used = Set<String>()
        var running: [Agent] = [], done: [Agent] = []
        for l in launches {
            let info = folder.first { (l.agentId != nil && $0.id == l.agentId) || ($0.toolUseId != nil && $0.toolUseId == l.toolUseId) }
            if let info { used.insert(info.id) }
            let isRunning = l.state == .running && (info?.running ?? claudeAlive)
            var a = Agent(title: l.description.isEmpty ? (info?.description ?? "Agent") : l.description,
                          type: l.agentType.isEmpty ? (info?.agentType ?? "agent") : l.agentType,
                          state: "done", running: isRunning)
            a.id = info?.id ?? l.agentId
            if isRunning { a.state = l.background ? "running in background" : "running" }
            else if l.state == .failed { a.state = "failed"; a.failed = true }
            else if l.state == .killed || info?.stoppedByUser == true { a.state = "stopped" }
            if isRunning { running.append(a) } else { done.append(a) }
        }
        for info in folder where !used.contains(info.id) && info.spawnDepth <= 1 {
            var a = Agent(title: info.description.isEmpty ? "Agent" : info.description, type: info.agentType,
                          state: info.running ? "running" : (info.stoppedByUser ? "stopped" : "done"), running: info.running)
            a.id = info.id
            // The sidebar only lists running agents (T4), so a failure shows here.
            if !info.running, info.failed, !info.stoppedByUser { a.state = "failed"; a.failed = true }
            if info.running { running.append(a) } else { done.append(a) }
        }
        return running + done.reversed()
    }

    static func relativePath(_ path: String, to base: String) -> String {
        if !base.isEmpty {
            let b = base.hasSuffix("/") ? base : base + "/"
            if path.hasPrefix(b) { return String(path.dropFirst(b.count)) }
        }
        let home = NSHomeDirectory() + "/"
        if path.hasPrefix(home) { return "~/" + path.dropFirst(home.count) }
        return path
    }
}

extension InspectorAccount {
    init(account: Account, usage: Usage?, now: Date = Date()) {
        let u = usage?.droppingExpired(now: now)
        name = account.displayName
        color = DT.color(for: account)
        percent = u?.session?.percent
        if let s = u?.session {
            var d = "5-hour"
            if let r = s.resetsAt { d += " · resets in " + InspectorModel.formatAge(r.timeIntervalSince(now)) }
            if let read = u?.readWords(now: now) { d += " · " + read }
            detail = d
        } else {
            detail = usage == nil ? "No usage number yet" : "5-hour · not read since its reset"
        }
    }
}

// MARK: - Controller

final class InspectorController: NSViewController {
    static let preferredWidth: CGFloat = 300

    /// The pane header every side-panel page has (32 pt, hairline): "Details" and the session's name.
    private let pane = MPaneHeader("Details")
    private let canvas = InspectorCanvas()
    private let scroll = NSScrollView()
    private let accountView = InspectorAccountView()
    private var accountHidden: NSLayoutConstraint?
    // V8: the session's process tree and the Mac's memory, sampled only while shown (SessionResources.swift).
    private let resources = ResourcesBlockView()
    private let resourcesCard = ResourcesCardView()
    private var resourcesHeight: NSLayoutConstraint?

    private var session: LiveSession?
    private var isShell = false
    private var visible = true

    /// Readers for the last few transcripts, so switching back costs nothing. Only `active` is watched.
    private var feeds: [TranscriptFeed] = []
    private var active: TranscriptFeed?
    private static let feedCacheSize = 4

    private var usage: Usage?
    private var account: Account?

    /// Padding around the content. The default leaves the left edge to the terminal's 12 pt gap (mock).
    var contentInsets = NSEdgeInsets(top: DT.Space.s12, left: 0, bottom: DT.Space.s12, right: DT.Space.s12) {
        didSet { canvas.insets = scrolledInsets; accountView.insets = pinnedInsets; resourcesCard.insets = pinnedInsets; updateResourcesHeight(); view.needsLayout = true }
    }
    /// The scrolling cards' padding: the knob's band (outside the clip) counts toward the right margin.
    private var scrolledInsets: NSEdgeInsets { var i = contentInsets; i.right = MScroll.innerTrailing(i.right); return i }
    /// The cards pinned under the scroll view end where the scrolling ones do (at least MScroll.reserve in).
    private var pinnedInsets: NSEdgeInsets { var i = contentInsets; i.right = max(i.right, MScroll.reserve); return i }

    override func loadView() {
        let root = InspectorRootView()
        scroll.contentView = InspectorClipView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        MScroll.install(scroll)
        scroll.borderType = .noBorder
        scroll.horizontalScrollElasticity = .none
        scroll.drawsBackground = false
        canvas.frame = NSRect(x: 0, y: 0, width: Self.preferredWidth, height: 10)
        scroll.documentView = canvas
        scroll.translatesAutoresizingMaskIntoConstraints = false
        accountView.translatesAutoresizingMaskIntoConstraints = false
        canvas.insets = scrolledInsets
        accountView.insets = pinnedInsets
        pane.translatesAutoresizingMaskIntoConstraints = false
        pane.contentInset = SidePanel.contentInset
        root.addSubview(pane)
        root.addSubview(scroll)
        root.addSubview(accountView)
        resourcesCard.translatesAutoresizingMaskIntoConstraints = false
        resourcesCard.insets = pinnedInsets
        resourcesCard.host(resources)
        root.addSubview(resourcesCard)
        let rh = resourcesCard.heightAnchor.constraint(equalToConstant: 0)
        rh.isActive = true
        resourcesHeight = rh
        let hidden = accountView.heightAnchor.constraint(equalToConstant: 0)
        hidden.isActive = true
        accountHidden = hidden
        accountView.isHidden = true
        NSLayoutConstraint.activate([
            pane.topAnchor.constraint(equalTo: root.topAnchor),
            pane.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            pane.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            // 8 under the hairline: the first card starts where Files' and Tasks' first control does.
            scroll.topAnchor.constraint(equalTo: pane.bottomAnchor, constant: DT.Space.s8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: resourcesCard.topAnchor),
            resourcesCard.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            resourcesCard.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            resourcesCard.bottomAnchor.constraint(equalTo: accountView.topAnchor),
            accountView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            accountView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            accountView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    /// Switch to a tab (or nil for none). Cheap to call on every store change: the watcher only restarts
    /// when the transcript path changes, and nothing redraws unless what's shown changed.
    func show(session: LiveSession?, isShell: Bool) {
        self.session = session
        self.isShell = isShell
        pane.subtitle = session?.name
        attach()
        rebuild()
        _ = view
        resources.show(session: session, visible: visible)
        updateResourcesHeight()
    }

    /// The Resources card's height: nothing without a session; flush with the bottom margin when no
    /// account card sits under it.
    private func updateResourcesHeight() {
        resourcesCard.isHidden = session == nil
        resourcesCard.bottomPad = accountView.isHidden ? contentInsets.bottom : 0
        resourcesHeight?.constant = session == nil ? 0 : resourcesCard.totalHeight
    }

    /// The integrator hides the inspector with this. Hidden: no file watching at all. Shown again: the
    /// transcript catches up incrementally and the running age is recomputed.
    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        resources.setVisible(v)
        attach()
        if v { rebuild(); applyAccount() }
    }

    /// The selected tab's account and its usage (Usage.swift). nil account hides the block.
    func setUsage(_ u: Usage?, account: Account?) {
        usage = u
        self.account = account
        applyAccount()
    }

    /// Fills the view directly (preview, tests).
    func apply(_ model: InspectorModel, account: InspectorAccount?) {
        _ = view
        canvas.model = model
        setAccountBlock(account)
    }

    // MARK: private

    private func attach() {
        let path = (visible && !isShell) ? session?.transcriptPath : nil
        if active?.path == path, active != nil { active?.start(); return }
        active?.stop()
        active = nil
        guard let path else { return }
        let feed: TranscriptFeed
        if let i = feeds.firstIndex(where: { $0.path == path }) {
            feed = feeds.remove(at: i)
        } else {
            feed = TranscriptFeed(path: path)
        }
        feeds.insert(feed, at: 0)
        while feeds.count > Self.feedCacheSize { feeds.removeLast().stop() }
        feed.onChange = { [weak self, weak feed] in
            guard let self, let feed, feed === self.active else { return }
            self.rebuild()
        }
        active = feed
        feed.start()
    }

    /// The transcript the canvas shows, to tell a session switch from an update of the same one.
    private var shownPath: String?
    private static var lastModels: [String: InspectorModel] = [:]
    private static var lastOrder: [String] = []

    private func rebuild() {
        guard visible else { return }
        _ = view
        canvas.wantsLayer = true
        let summary = (active != nil && active?.path == session?.transcriptPath) ? active?.summary : nil
        var model = InspectorModel.build(session: session, isShell: isShell, summary: summary)
        // A session seen before shows its last details until the read lands (updated in place), so the
        // cards never flash empty and grow; one never seen has blank bodies of the same height.
        if model.mode == .claude, let path = session?.transcriptPath {
            if summary != nil {
                Self.lastModels[path] = model
                Self.lastOrder.removeAll { $0 == path }
                Self.lastOrder.append(path)
                while Self.lastOrder.count > 8 { Self.lastModels[Self.lastOrder.removeFirst()] = nil }
            } else if let c = Self.lastModels[path] {
                model.context = c.context; model.tokens = c.tokens; model.tasks = c.tasks
                model.files = c.files; model.agents = c.agents; model.loaded = true
            }
        }
        // The details of a session read for the first time, or of another session, replace what was there with
        // a crossfade; a streaming update (a new task, a file) redraws in place.
        if canvas.model.mode != model.mode || (!canvas.model.loaded && model.loaded) || shownPath != session?.transcriptPath {
            if canvas.window != nil, canvas.model != InspectorModel() { MMotion.crossfade(canvas) }
        }
        shownPath = session?.transcriptPath
        canvas.model = model
    }

    private func applyAccount() {
        guard visible else { return }
        setAccountBlock(account.map { InspectorAccount(account: $0, usage: usage) })
    }

    private func setAccountBlock(_ a: InspectorAccount?) {
        _ = view
        accountView.account = a
        accountView.isHidden = a == nil
        accountHidden?.isActive = a == nil
        updateResourcesHeight()
    }
}

// MARK: - Resources card

/// A plain flipped container (top-left origin, like the block it holds).
private final class FlippedHost: NSView {
    override var isFlipped: Bool { true }
}

/// Hosts the Resources block (SessionResources.swift) in the same card as every other Details section.
/// The block draws its own section-header title and rows in the card's own coordinates (it sits 1 pt up
/// and left of the clip, which is the card inset by its border).
private final class ResourcesCardView: NSView {
    /// The outer margins (the controller's content insets) and the room kept under the card.
    var insets = NSEdgeInsets() { didSet { needsLayout = true } }
    var bottomPad: CGFloat = 0 { didSet { needsLayout = true } }
    private let card = MCard(fill: DT.panel, border: DT.line)
    private let clip = FlippedHost()
    private var block: ResourcesBlockView?

    override var isFlipped: Bool { true }

    private var cardHeight: CGFloat { block?.fittingHeight ?? ResourcesBlockView.preferredHeight }
    var totalHeight: CGFloat { DT.Space.s12 + cardHeight + bottomPad }

    func host(_ block: ResourcesBlockView) {
        self.block = block
        addSubview(card)
        addSubview(clip)
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.addSubview(block)
        block.translatesAutoresizingMaskIntoConstraints = true
    }

    override func layout() {
        super.layout()
        let r = NSRect(x: insets.left, y: DT.Space.s12, width: max(0, bounds.width - insets.left - insets.right), height: cardHeight)
        card.frame = r
        clip.frame = r.insetBy(dx: DT.Space.hairline, dy: DT.Space.hairline)
        block?.frame = NSRect(x: -DT.Space.hairline, y: -DT.Space.hairline, width: r.width, height: r.height)
    }
}

// MARK: - Transcript feed

/// TranscriptReader + FSWatch that can stop and resume without losing its read position (TranscriptWatcher
/// can't restart once stopped). Reads on one shared utility queue, publishes on main.
@MainActor final class TranscriptFeed {
    let path: String
    private let resolved: String
    private let reader: TranscriptReader
    private static let queue = DispatchQueue(label: "mochi.inspector.transcript", qos: .utility)
    private var watch: FSWatch?
    private var reading = false
    private var again = false
    private(set) var summary: TranscriptSummary?
    var onChange: (() -> Void)?

    init(path: String) {
        self.path = path
        resolved = (path as NSString).resolvingSymlinksInPath
        reader = TranscriptReader(path: path)
    }

    deinit { watch?.stop() }

    func start() {
        guard watch == nil else { return }
        watch = FSWatch(directory: URL(fileURLWithPath: path).deletingLastPathComponent()) { [weak self] changed in
            guard let self else { return }
            if let changed, !changed.contains(self.resolved), !changed.contains(self.path) { return }
            self.refresh()
        }
        refresh()   // catch up on what was written while stopped
    }

    func stop() { watch?.stop(); watch = nil }

    private func refresh() {
        if reading { again = true; return }
        reading = true
        let reader = self.reader
        Self.queue.async { [weak self] in
            let changed = reader.update()
            let s = reader.summary
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                if changed || self.summary == nil {
                    self.summary = s
                    if self.watch != nil { self.onChange?() }
                }
                if self.again { self.again = false; if self.watch != nil { self.refresh() } }
            }
        }
    }
}

// MARK: - Views

/// Gives the document (the canvas, flipped, so short content sits at the top) the pane's width.
private final class InspectorClipView: MClipView {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let w = frame.width   // MClipView keeps it MScroll.reserve short of the knob
        if let doc = documentView, abs(doc.frame.width - w) > 0.5 {
            doc.setFrameSize(NSSize(width: w, height: doc.frame.height))
        }
    }
}

private final class InspectorRootView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        DT.bg.setFill()
        bounds.fill()
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

/// Layout constants and text helpers from the mock.
private enum IK {
    static let gap: CGFloat = 12          // between blocks
    static let pad: CGFloat = DT.Space.s12 // inside cards (side-panel card padding)
    static let radius: CGFloat = 12
    static let maxAgents = 8
    static let maxTasks = 24
    static let maxFiles = 12

    static let body = DT.font(.body)
    static let bodyMedium = DT.font(.body, .medium)
    static let small = DT.font(.footnote)
    static let smallMono = DT.font(.monoCaption)
    /// A card's title: the same footnote medium muted as every section header (MSectionHeader).
    static let header = DT.font(.footnote, .medium)
    /// Tabular SF Pro for counts in card headers.
    static let count: NSFont = {
        let base = DT.font(.footnote)
        let d = base.fontDescriptor.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]])
        return NSFont(descriptor: d, size: base.pointSize) ?? base
    }()
    static let stat = DT.font(.title, .medium)

    private static let lm = NSLayoutManager()
    static func lineHeight(_ f: NSFont) -> CGFloat { ceil(lm.defaultLineHeight(for: f)) }

    static func text(_ s: String, _ font: NSFont, _ color: NSColor, wrap: Bool = false, middle: Bool = false,
                     align: NSTextAlignment = .left, strike: Bool = false, kern: CGFloat = 0,
                     lineHeight: CGFloat? = nil) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = wrap ? .byWordWrapping : (middle ? .byTruncatingMiddle : .byTruncatingTail)
        p.alignment = align
        if let lineHeight { p.minimumLineHeight = lineHeight; p.maximumLineHeight = lineHeight }
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: p]
        if strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue; a[.strikethroughColor] = color }
        if kern != 0 { a[.kern] = kern }
        return NSAttributedString(string: s, attributes: a)
    }

    static func width(_ s: NSAttributedString) -> CGFloat { ceil(s.size().width) }

    static func wrappedHeight(_ s: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(s.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                            options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    /// Tabular figures for the stats, like the mock's font-variant-numeric.
    static let statTabular: NSFont = {
        let d = stat.fontDescriptor.addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
            NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]])
        return NSFont(descriptor: d, size: stat.pointSize) ?? stat
    }()
}

private enum Op {
    case round(NSRect, CGFloat, fill: NSColor?, stroke: NSColor?)
    case rect(NSRect, NSColor)
    case text(NSAttributedString, NSRect)
    /// A status glyph in a 16 pt leading slot, drawn as the sidebar draws it (MStatusDot, QA R-8).
    case dot(NSRect, MStatus)
    case check(NSRect, TranscriptTask.Status)
}

/// The scrolling session details. Lays out once per model/width change into draw ops.
private final class InspectorCanvas: NSView {
    var model = InspectorModel() { didSet { if model != oldValue { relayout() } } }
    var insets = NSEdgeInsets(top: DT.Space.s12, left: 0, bottom: DT.Space.s12, right: DT.Space.s12) { didSet { relayout() } }
    private var ops: [Op] = []
    private var laidOut = NSSize.zero

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    /// InspectorClipView sets this view's width; the height follows the content.
    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged { relayout() }
    }

    private func relayout() {
        let width = frame.width
        guard width > 0 else { return }
        var b = Builder(x: insets.left, width: max(80, width - insets.left - insets.right), y: insets.top)
        b.layout(model)
        ops = b.ops
        let h = ceil(b.y + insets.bottom)
        if abs(frame.height - h) > 0.5 { super.setFrameSize(NSSize(width: width, height: h)) }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for op in ops { Self.draw(op, dirty: dirtyRect) }
    }

    static func draw(_ op: Op, dirty: NSRect) {
        switch op {
        case let .round(r, radius, fill, stroke):
            guard r.intersects(dirty) else { return }
            if let fill {
                fill.setFill()
                NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            }
            if let stroke {
                stroke.setStroke()
                let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
                p.lineWidth = 1
                p.stroke()
            }
        case let .rect(r, c):
            guard r.intersects(dirty) else { return }
            c.setFill()
            r.fill(using: .sourceOver)
        case let .text(s, r):
            guard r.intersects(dirty) else { return }
            s.draw(with: r, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
        case let .dot(r, status):
            guard r.intersects(dirty) else { return }
            MStatusDot.draw(status, in: r)
        case let .check(r, status):
            guard r.intersects(dirty) else { return }
            if status == .completed {
                DT.textSecondary.setFill()
                NSBezierPath(roundedRect: r, xRadius: DT.Radius.small, yRadius: DT.Radius.small).fill()
                let p = NSBezierPath()
                p.move(to: NSPoint(x: r.minX + 4.4, y: r.minY + 8.2))
                p.line(to: NSPoint(x: r.minX + 6.9, y: r.minY + 10.7))
                p.line(to: NSPoint(x: r.minX + 11.6, y: r.minY + 5.5))
                p.lineWidth = 1.8
                p.lineCapStyle = .round
                p.lineJoinStyle = .round
                DT.panel.setStroke()
                p.stroke()
            } else {
                (status == .inProgress ? DT.working : DT.muted).setStroke()
                let p = NSBezierPath(roundedRect: r.insetBy(dx: 0.7, dy: 0.7), xRadius: DT.Radius.small, yRadius: DT.Radius.small)
                p.lineWidth = 1.4
                p.stroke()
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Turns the model into draw ops, top to bottom.
private struct Builder {
    let x: CGFloat
    let width: CGFloat
    var y: CGFloat
    var ops: [Op] = []

    init(x: CGFloat, width: CGFloat, y: CGFloat) { self.x = x; self.width = width; self.y = y }

    mutating func layout(_ m: InspectorModel) {
        switch m.mode {
        case .none:
            let s = IK.text("No session selected.", IK.body, DT.muted)
            ops.append(.text(s, NSRect(x: x + 2, y: y, width: width - 4, height: IK.lineHeight(IK.body))))
            y += IK.lineHeight(IK.body)
        case .shell:
            shellCard()
        case .ended:
            noteCard("Session ended", "Claude has exited in this tab. Its conversation is saved on \(m.endedAccount): "
                     + "resume it from ⌘K (⌘R on this project).")
        case .claude:
            stats(m)
            y += IK.gap
            agents(m)
            y += IK.gap
            tasks(m)
            y += IK.gap
            files(m)
        }
    }

    // MARK: blocks

    private mutating func stats(_ m: InspectorModel) {
        let labelH = IK.lineHeight(IK.small), valueH = IK.lineHeight(IK.statTabular)
        let h = 12 + labelH + 2 + valueH + 12
        let r = NSRect(x: x, y: y, width: width, height: h)
        ops.append(.round(r, IK.radius, fill: DT.panel, stroke: DT.line))
        let cell = (width - 2) / 3
        for i in 1..<3 {
            ops.append(.rect(NSRect(x: (x + 1 + cell * CGFloat(i)).rounded() - 0.5, y: y + 12, width: 1, height: h - 24), DT.line))
        }
        let items = [("Context", m.context), ("Tokens", m.tokens), ("Running", m.running)]
        for (i, item) in items.enumerated() {
            let cx = x + 1 + cell * CGFloat(i) + 12
            let cw = cell - 24
            ops.append(.text(IK.text(item.0, IK.small, DT.muted), NSRect(x: cx, y: y + 12, width: cw, height: labelH)))
            ops.append(.text(IK.text(item.1, IK.statTabular, DT.text, kern: -0.4),
                             NSRect(x: cx, y: y + 12 + labelH + 2, width: cw + 6, height: valueH)))
        }
        y += h
    }

    /// A card: a section-header row (title footnote medium muted, tabular count right), then `body` lays out
    /// rows from the given y.
    private mutating func card(_ title: String, count: String, rowGap: CGFloat, body: (inout Builder, CGFloat, CGFloat) -> Void) {
        let top = y
        let index = ops.count
        let inner = x + IK.pad, iw = width - IK.pad * 2
        let headH = DT.Size.sectionHeader
        let countStr = IK.text(count, IK.count, DT.muted)
        let cw = IK.width(countStr)
        let titleH = IK.lineHeight(IK.header), countH = IK.lineHeight(IK.count)
        let mid = top + DT.Space.s4 + headH / 2
        ops.append(.text(IK.text(title, IK.header, DT.muted), NSRect(x: inner, y: (mid - titleH / 2).rounded(), width: iw - cw - DT.Space.s8, height: titleH)))
        ops.append(.text(countStr, NSRect(x: inner + iw - cw, y: (mid - countH / 2).rounded(), width: cw + 1, height: countH)))
        y = top + DT.Space.s4 + headH + rowGap
        body(&self, inner, iw)
        y += IK.pad
        ops.insert(.round(NSRect(x: x, y: top, width: width, height: y - top), IK.radius, fill: DT.panel, stroke: DT.line), at: index)
    }

    /// The "nothing here" line; nil (still unknown) keeps its height and leaves it blank.
    private mutating func emptyLine(_ s: String?, _ inner: CGFloat, _ iw: CGFloat) {
        let h = IK.lineHeight(IK.body)
        if let s { ops.append(.text(IK.text(s, IK.body, DT.muted), NSRect(x: inner, y: y, width: iw, height: h))) }
        y += h
    }

    private mutating func moreLine(_ n: Int, _ inner: CGFloat, _ iw: CGFloat) {
        let h = IK.lineHeight(IK.small)
        ops.append(.text(IK.text("+\(n) more", IK.small, DT.muted), NSRect(x: inner, y: y, width: iw, height: h)))
        y += h
    }

    private mutating func agents(_ m: InspectorModel) {
        card("Subagents", count: m.loaded ? "\(m.runningAgents) running" : "–", rowGap: 0) { b, inner, iw in
            guard !m.agents.isEmpty else { b.emptyLine(m.loaded ? "None started in this session." : nil, inner, iw); return }
            let t1 = IK.lineHeight(IK.body), t2 = IK.lineHeight(IK.small)
            let shown = m.agents.prefix(IK.maxAgents)
            for (i, a) in shown.enumerated() {
                if i > 0 { b.y += 10 }
                let rowH = t1 + t2
                // Every agent, running or not (the sidebar lists only running ones, T4): working (the sidebar
                // row's glyph), done (sage) or failed (red ring).
                let slot = DT.Size.leadingSlot
                b.ops.append(.dot(NSRect(x: inner, y: (b.y + rowH / 2 - slot / 2).rounded(), width: slot, height: slot),
                                  a.running ? .working : a.failed ? .exited : .done))
                let tx = inner + slot + DT.Space.s8, tw = iw - (tx - inner)
                b.ops.append(.text(IK.text(a.title, IK.body, DT.text), NSRect(x: tx, y: b.y, width: tw, height: t1)))
                b.ops.append(.text(IK.text("\(a.type) · \(a.state)", IK.small, a.failed ? DT.del : DT.muted),
                                   NSRect(x: tx, y: b.y + t1, width: tw, height: t2)))
                b.y += rowH
            }
            if m.agents.count > shown.count { b.y += 8; b.moreLine(m.agents.count - shown.count, inner, iw) }
        }
    }

    private mutating func tasks(_ m: InspectorModel) {
        card("Tasks", count: m.loaded ? "\(m.doneTasks)/\(m.tasks.count)" : "–", rowGap: 0) { b, inner, iw in
            guard !m.tasks.isEmpty else { b.emptyLine(m.loaded ? "No task list yet." : nil, inner, iw); return }
            let lh = IK.lineHeight(IK.body)
            let shown = m.tasks.prefix(IK.maxTasks)
            for (i, t) in shown.enumerated() {
                if i > 0 { b.y += 10 }
                let done = t.status == .completed
                b.ops.append(.check(NSRect(x: inner, y: (b.y + (lh - 16) / 2).rounded(), width: 16, height: 16), t.status))
                let tx = inner + 16 + 9, tw = iw - 16 - 9
                let s = IK.text(t.text, IK.body, done ? DT.muted : DT.text, wrap: true, strike: done, lineHeight: lh)
                let h = min(IK.wrappedHeight(s, width: tw), lh * 3)
                b.ops.append(.text(s, NSRect(x: tx, y: b.y, width: tw, height: max(lh, h))))
                b.y += max(lh, h)
            }
            if m.tasks.count > shown.count { b.y += 8; b.moreLine(m.tasks.count - shown.count, inner, iw) }
        }
    }

    private mutating func files(_ m: InspectorModel) {
        card("Files changed", count: m.loaded ? "\(m.files.count)" : "–", rowGap: 0) { b, inner, iw in
            // QA R-1: only Claude's edit tools are tracked here; say so rather than claim nothing changed.
            guard !m.files.isEmpty else {
                b.emptyLine(m.loaded ? "No edits through Claude's edit tools yet." : nil, inner, iw)
                if m.loaded { b.shellEditsNote(inner, iw) }
                return
            }
            let lh = IK.lineHeight(IK.smallMono)
            let shown = m.files.prefix(IK.maxFiles)
            for (i, f) in shown.enumerated() {
                if i > 0 { b.y += 8 }
                let del = IK.text("−\(f.removed)", IK.smallMono, DT.del)
                let add = IK.text("+\(f.added)", IK.smallMono, DT.ok)
                let dw = IK.width(del), aw = IK.width(add)
                var right = inner + iw
                b.ops.append(.text(del, NSRect(x: right - dw, y: b.y, width: dw + 1, height: lh)))
                right -= dw + 8
                b.ops.append(.text(add, NSRect(x: right - aw, y: b.y, width: aw + 1, height: lh)))
                right -= aw + 8
                b.ops.append(.text(IK.text(f.path, IK.smallMono, DT.text, middle: true),
                                   NSRect(x: inner, y: b.y, width: right - inner, height: lh)))
                b.y += lh
            }
            if m.files.count > shown.count { b.y += 8; b.moreLine(m.files.count - shown.count, inner, iw) }
            b.shellEditsNote(inner, iw)
        }
    }

    private mutating func shellEditsNote(_ inner: CGFloat, _ iw: CGFloat) {
        let s = IK.text(Self.shellEditsText, IK.small, DT.muted, wrap: true)
        y += 8
        let h = IK.wrappedHeight(s, width: iw)
        ops.append(.text(s, NSRect(x: inner, y: y, width: iw, height: h)))
        y += h
    }
    static let shellEditsText = "Edits Claude makes through shell commands aren't listed here; Diff › Changes shows every change."

    private mutating func shellCard() {
        noteCard("Plain shell", "A normal zsh tab in this project. Type claude here and \(AppName.shown) picks it up as a session on your default account.")
    }

    /// A card with a title and one wrapped paragraph.
    private mutating func noteCard(_ title: String, _ text: String) {
        let top = y, inner = x + IK.pad, iw = width - IK.pad * 2
        let index = ops.count
        let headH = DT.Size.sectionHeader
        let titleH = IK.lineHeight(IK.header)
        let mid = top + DT.Space.s4 + headH / 2
        ops.append(.text(IK.text(title, IK.header, DT.muted), NSRect(x: inner, y: (mid - titleH / 2).rounded(), width: iw, height: titleH)))
        let note = IK.text(text, IK.body, DT.text, wrap: true, lineHeight: IK.lineHeight(IK.body) + DT.Space.s4)
        let nh = IK.wrappedHeight(note, width: iw)
        let ny = top + DT.Space.s4 + headH
        ops.append(.text(note, NSRect(x: inner, y: ny, width: iw, height: nh)))
        y = ny + nh + IK.pad
        ops.insert(.round(NSRect(x: x, y: top, width: width, height: y - top), IK.radius, fill: DT.panel, stroke: DT.line), at: index)
    }
}

/// Avatar, name and 5-hour usage, pinned under the scroll area.
private final class InspectorAccountView: NSView {
    var account: InspectorAccount? { didSet { if account != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } } }
    var insets = NSEdgeInsets(top: DT.Space.s12, left: 0, bottom: DT.Space.s12, right: DT.Space.s12) { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

    override var isFlipped: Bool { true }

    private var cardHeight: CGFloat {
        let row = max(20, IK.lineHeight(IK.bodyMedium))
        return 12 + row + 7 + 4 + 7 + IK.lineHeight(IK.small) + 11
    }

    /// Space between the scrolling details and the card.
    private let topGap: CGFloat = 12

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: account == nil ? 0 : topGap + cardHeight + insets.bottom)
    }

    override func draw(_ dirtyRect: NSRect) {
        DT.bg.setFill()
        bounds.fill()
        guard let a = account else { return }
        let r = NSRect(x: insets.left, y: topGap, width: bounds.width - insets.left - insets.right, height: cardHeight)
        InspectorCanvas.draw(.round(r, IK.radius, fill: DT.panel, stroke: DT.line), dirty: dirtyRect)
        let inner = r.minX + IK.pad, iw = r.width - IK.pad * 2
        let row = max(20, IK.lineHeight(IK.bodyMedium))
        var y = r.minY + 12

        let av = NSRect(x: inner, y: y + (row - 18) / 2, width: 18, height: 18)
        a.color.setFill()
        NSBezierPath(ovalIn: av).fill()
        let initial = IK.text(String(a.name.prefix(1)).uppercased(), DT.font(.caption, .semibold), DT.onColor, align: .center)
        let ih = IK.lineHeight(DT.font(.caption, .semibold))
        initial.draw(with: NSRect(x: av.minX, y: av.midY - ih / 2, width: 18, height: ih), options: [.usesLineFragmentOrigin])

        let pct = a.percent.map { "\(Int($0.rounded()))%" } ?? "—"
        let pctStr = IK.text(pct, DT.font(.mono), DT.textSecondary)
        let pw = IK.width(pctStr)
        let monoH = IK.lineHeight(DT.font(.mono))
        pctStr.draw(with: NSRect(x: inner + iw - pw, y: y + (row - monoH) / 2, width: pw + 1, height: monoH), options: [.usesLineFragmentOrigin])
        let nameH = IK.lineHeight(IK.bodyMedium)
        IK.text(a.name, IK.bodyMedium, DT.text).draw(with: NSRect(x: av.maxX + 8, y: y + (row - nameH) / 2, width: iw - 26 - pw - 8, height: nameH),
                                                   options: [.usesLineFragmentOrigin])
        y += row + 7

        let ph = DT.Size.progress
        let track = NSRect(x: inner, y: y, width: iw, height: ph)
        MDraw.shape(track, radius: DT.Radius.pill(ph), fill: DT.wash)
        if let p = a.percent, p > 0 {
            let fill = NSRect(x: inner, y: y, width: max(ph, iw * CGFloat(min(100, p)) / 100), height: ph)
            MDraw.shape(fill, radius: DT.Radius.pill(ph), fill: p >= 85 ? DT.danger : p >= 60 ? DT.working : DT.textSecondary)
        }
        y += ph + 7
        IK.text(a.detail, IK.small, DT.muted).draw(with: NSRect(x: inner, y: y, width: iw, height: IK.lineHeight(IK.small)),
                                                   options: [.usesLineFragmentOrigin])
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

// MARK: - Preview

/// `Luar --component-png inspector <path> [--light]`: the mock's selected session, "Spring talk deck".
@MainActor
enum InspectorPreview {
    static var demoModel: InspectorModel {
        var m = InspectorModel()
        m.mode = .claude
        m.context = "38%"
        m.tokens = "96.0K"
        m.running = "12m"
        m.agents = InspectorModel.mergeAgents(launches: [
            AgentLaunch(toolUseId: "t1", agentId: "a1", agentType: "general-purpose", description: "Find a citable market-size source",
                        background: false, launchedAt: nil, state: .completed),
            AgentLaunch(toolUseId: "t2", agentId: "a2", agentType: "Explore", description: "Check other slides for the figure",
                        background: false, launchedAt: nil, state: .running),
        ], folder: [], claudeAlive: true)
        m.tasks = [
            .init(text: "Find a citable market-size source", status: .completed),
            .init(text: "Update slide 8 and its footnote", status: .completed),
            .init(text: "Check slides 3 and 12 use the same figure", status: .pending),
            .init(text: "Re-export the PDF", status: .pending),
        ]
        m.files = [.init(path: "slides/08-market.html", added: 6, removed: 4)]
        return m
    }

    static func render(to path: String, dark: Bool) {
        let c = InspectorController()
        c.contentInsets = NSEdgeInsets(top: DT.Space.s12, left: DT.Space.s12, bottom: DT.Space.s12, right: DT.Space.s12)
        c.view.frame = NSRect(x: 0, y: 0, width: 320, height: 900)
        c.apply(demoModel, account: InspectorAccount(name: "nora", color: DT.accent, percent: 62,
                                                     detail: "5-hour · resets in 2h 10m"))
        PreviewKit.render(c.view, size: NSSize(width: 320, height: 900), dark: dark, to: path)
    }
}
