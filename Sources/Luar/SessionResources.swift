import AppKit
import Darwin

// V8 (spec 9b.5): what each session costs the Mac, and the Mac-wide memory picture.
//
// A session's tree is its tab's login shell and everything under it: the claude process (subagents run
// inside it, not as processes), the shells Claude runs tools and background tasks in, and any server
// Claude starts itself (MCP servers over stdio, language servers). Everything here is a syscall
// (sysctl, proc_pid_rusage, proc_pidinfo); nothing spawns a process. Sampling runs on a utility queue and
// only while something on screen shows it (the inspector's Resources block) or a debug command asks.

// MARK: - Model

/// What a process in a session's tree is.
enum ResourceRole: String, CaseIterable {
    /// The tab's own login shell (and its job processes outside Claude).
    case shell
    case claude
    /// A shell Claude runs a tool or a background task in, and its children.
    case tool
    /// A long-lived non-shell child of claude: an MCP server (stdio) or another server it started.
    case server
}

struct ResourceProc: Equatable {
    let pid: pid_t
    let ppid: pid_t
    let role: ResourceRole
    let name: String
    /// phys_footprint (Activity Monitor's "Memory").
    let footprint: UInt64
    /// Percent of one core over the last interval; nil on a process's first sample.
    let cpu: Double?
    /// Darwin task priority (pti_priority): 4 when the process runs at PRIO_DARWIN_BG, ~31 normally.
    let priority: Int32?
}

struct SessionResourceSample: Equatable {
    var shellPid: pid_t
    var procs: [ResourceProc]
    var at: Date

    var footprint: UInt64 { procs.reduce(0) { $0 + $1.footprint } }
    var cpu: Double { procs.reduce(0) { $0 + ($1.cpu ?? 0) } }
    func footprint(_ role: ResourceRole) -> UInt64 { procs.filter { $0.role == role }.reduce(0) { $0 + $1.footprint } }
    /// Server roots (direct children of claude), each with its own subtree's footprint.
    var servers: [(name: String, footprint: UInt64)] {
        let byPid = Dictionary(procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var roots: [pid_t: (String, UInt64)] = [:]
        for p in procs where p.role == .server {
            var top = p
            while let parent = byPid[top.ppid], parent.role == .server { top = parent }
            roots[top.pid, default: (top.name, 0)].1 += p.footprint
        }
        return roots.values.map { (name: $0.0, footprint: $0.1) }.sorted { $0.footprint > $1.footprint }
    }
    /// True when every process of the tree is at background priority.
    var isBackground: Bool { !procs.isEmpty && procs.allSatisfy { ($0.priority ?? 31) <= 4 } }
}

/// The whole Mac: memory pressure as the kernel rates it, swap and the compressor.
struct MacMemory: Equatable {
    enum Pressure: Int { case normal = 1, warning = 2, critical = 4
        var title: String { self == .normal ? "normal" : self == .warning ? "warning" : "critical" }
    }
    var pressure: Pressure
    /// Kernel's "memory free" percentage (kern.memorystatus_level), what `memory_pressure -Q` prints.
    var freePercent: Int?
    var swapUsed: UInt64
    var swapTotal: UInt64
    /// Physical memory the compressor occupies.
    var compressed: UInt64
    var physical: UInt64

    static func read() -> MacMemory {
        func int(_ name: String) -> Int? {
            var v: Int32 = 0
            var n = MemoryLayout<Int32>.size
            return sysctlbyname(name, &v, &n, nil, 0) == 0 ? Int(v) : nil
        }
        var swap = xsw_usage()
        var n = MemoryLayout<xsw_usage>.size
        _ = sysctlbyname("vm.swapusage", &swap, &n, nil, 0)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        let rc = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        let page = UInt64(vm_kernel_page_size)
        return MacMemory(pressure: Pressure(rawValue: int("kern.memorystatus_vm_pressure_level") ?? 1) ?? .normal,
                         freePercent: int("kern.memorystatus_level"),
                         swapUsed: swap.xsu_used, swapTotal: swap.xsu_total,
                         compressed: rc == KERN_SUCCESS ? UInt64(stats.compressor_page_count) * page : 0,
                         physical: ProcessInfo.processInfo.physicalMemory)
    }

    /// "Memory pressure normal · swap 1.3 GB · compressed 2.8 GB"
    var line: String {
        var s = "Pressure \(pressure.title)"
        if swapUsed > 0 { s += " · swap \(SessionResources.bytes(swapUsed))" }
        if compressed > 0 { s += " · compressed \(SessionResources.bytes(compressed))" }
        return s
    }

    /// The Details card's line: pressure and swap (the compressed size is in the tooltip, `line`).
    var shortLine: String {
        var s = "Pressure \(pressure.title)"
        if swapUsed > 0 { s += " · swap \(SessionResources.bytes(swapUsed))" }
        return s
    }
}

// MARK: - Sampling

enum SessionResources {
    /// Names of shells Claude runs tools and tasks in.
    static let shellNames: Set<String> = ["zsh", "bash", "sh", "fish", "dash", "-zsh", "-bash"]

    /// Samples one tab's tree. Off the main thread; `sampler` keeps CPU deltas between calls.
    static func sample(shellPid: pid_t, table: [pid_t: ProcessStats.Proc], sampler: CPUSampler,
                       now: Date = Date()) -> SessionResourceSample {
        let tree = ProcessStats.tree(shellPid, in: table)
        let roles = classify(tree.map(\.proc), shellPid: shellPid, now: now.timeIntervalSince1970)
        let readings = sampler.sample(tree.map(\.proc))
        let procs = tree.compactMap { item -> ResourceProc? in
            let p = item.proc
            guard let r = readings[p.pid] else { return nil }
            return ResourceProc(pid: p.pid, ppid: p.ppid, role: roles[p.pid] ?? .shell, name: displayName(p),
                                footprint: r.memory, cpu: r.cpu, priority: taskPriority(p.pid))
        }
        return SessionResourceSample(shellPid: shellPid, procs: procs, at: now)
    }

    /// Roles for a tree (root first). The claude process is the shallowest one PtyHost recognises;
    /// shells under it run tools; anything else it started and that has lived for 20 s, or whose
    /// command line says MCP, is a server (short-lived helpers such as ripgrep are counted as tools).
    static func classify(_ procs: [ProcessStats.Proc], shellPid: pid_t, now: Double) -> [pid_t: ResourceRole] {
        var out: [pid_t: ResourceRole] = [:]
        let byPid = Dictionary(procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        let claudes = Set(procs.filter { $0.pid != shellPid && PtyHost.isClaude($0.pid) }.map(\.pid))
        // The tab shell itself can be claude while zsh -c execs it… it doesn't (Mochi keeps -c), but be safe.
        for p in procs {
            if claudes.contains(p.pid) { out[p.pid] = .claude; continue }
            // Walk up to the nearest claude.
            var chain: [ProcessStats.Proc] = []
            var cur = p
            var hops = 0
            while !claudes.contains(cur.pid), let parent = byPid[cur.ppid], hops < 40 {
                chain.append(cur); cur = parent; hops += 1
            }
            guard claudes.contains(cur.pid), let top = chain.last else { out[p.pid] = .shell; continue }
            // Shells run tools; `caffeinate -i -t 300` is Claude keeping the Mac awake after a turn.
            if shellNames.contains(top.comm) || top.comm == "caffeinate" { out[p.pid] = .tool; continue }
            let args = ProcessStats.arguments(top.pid) ?? []
            let mcp = isMCPServer(args)
            out[p.pid] = (mcp || now - top.startTime > 20) ? .server : .tool
        }
        return out
    }

    /// Command lines that are MCP servers: `npx -y @modelcontextprotocol/server-x`, `uvx mcp-server-x`,
    /// `node …/mcp/index.js`, `python -m x_mcp`, anything with "mcp" in an argument, or `--stdio`.
    static func isMCPServer(_ args: [String]) -> Bool {
        let joined = args.joined(separator: " ").lowercased()
        return joined.contains("mcp") || joined.contains("modelcontextprotocol") || args.contains("--stdio")
    }

    static func displayName(_ p: ProcessStats.Proc) -> String {
        if PtyHost.isClaude(p.pid) { return "claude" }
        guard let args = ProcessStats.arguments(p.pid), let first = args.first else { return p.comm }
        let exe = (first as NSString).lastPathComponent
        if ["node", "bun", "deno", "python", "python3", "uv", "uvx", "npx", "npm"].contains(exe), args.count > 1 {
            let script = args.dropFirst().first { !$0.hasPrefix("-") } ?? args[1]
            return exe + " " + (script as NSString).lastPathComponent
        }
        return exe
    }

    /// pti_priority of the task: 4 at PRIO_DARWIN_BG.
    static func taskPriority(_ pid: pid_t) -> Int32? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        return info.pti_priority
    }

    /// This process's phys_footprint.
    static func ownFootprint() -> UInt64 { ProcessStats.usage(getpid())?.footprint ?? 0 }

    /// Malloc's view of Mochi: bytes in use and bytes held (the gap is what pressure relief can return).
    static func mallocStats() -> (inUse: UInt64, allocated: UInt64) {
        var s = malloc_statistics_t()
        malloc_zone_statistics(nil, &s)
        return (UInt64(s.size_in_use), UInt64(s.size_allocated))
    }

    static func bytes(_ b: UInt64) -> String {
        let mb = Double(b) / 1_048_576
        if mb >= 1024 { return String(format: "%.1f GB", mb / 1024) }
        if mb >= 100 { return String(format: "%.0f MB", mb) }
        return String(format: "%.1f MB", mb)
    }

    static func percent(_ c: Double) -> String { c < 0.05 ? "0%" : c < 10 ? String(format: "%.1f%%", c) : String(format: "%.0f%%", c) }

    // MARK: Debug report (DebugControl `v8 report`)

    /// Every tab's tree, Mochi's own footprint and the Mac line. Main actor: reads the tabs, then samples
    /// synchronously (a debug command; the UI never calls this).
    @MainActor static func report(tabs: TabsModel, sampler: CPUSampler) -> String {
        let table = ProcessStats.table()
        var lines: [String] = []
        let own = ownFootprint()
        let m = mallocStats()
        lines.append("mochi footprint=\(bytes(own)) malloc in-use=\(bytes(m.inUse)) held=\(bytes(m.allocated)) tabs=\(tabs.tabs.count)")
        var total: UInt64 = own
        for t in tabs.tabs {
            let s = sample(shellPid: t.core.shellPid, table: table, sampler: sampler)
            total += s.footprint
            let byRole = ResourceRole.allCases.compactMap { r -> String? in
                let n = s.procs.filter { $0.role == r }.count
                return n == 0 ? nil : "\(r.rawValue)=\(n)/\(bytes(s.footprint(r)))"
            }.joined(separator: " ")
            let pri = s.procs.map { "\($0.pid):\($0.priority.map(String.init) ?? "?")" }.joined(separator: ",")
            lines.append("tab \(t.id.uuidString.prefix(8)) state=\(t.state) tree=\(bytes(s.footprint)) cpu=\(percent(s.cpu)) procs=\(s.procs.count) \(byRole) pri[\(pri)]")
            for srv in s.servers { lines.append("   server \(srv.name) \(bytes(srv.footprint))") }
        }
        lines.append("total (mochi + trees)=\(bytes(total))")
        lines.append("mac " + MacMemory.read().line)
        return lines.joined(separator: "\n")
    }
}

// MARK: - Live cadence

/// How often a live side-panel reading (Details › Resources, Tasks) samples: every 2 s while Mochi is the
/// active app, every 10 s while another app is in front and the window merely stays open (spec 9b.8: an
/// open, untouched window costs ~0; each sample is a process-table scan and two or three wakeups). Coming
/// back to Mochi samples at once, before the user can look (9b.6).
@MainActor
enum LiveCadence {
    static let active: TimeInterval = 2
    static let background: TimeInterval = 10
    static var interval: TimeInterval { NSApp.isActive ? active : background }
    /// How late a sample may run, so macOS can batch the wakeup with others.
    static var leeway: TimeInterval { NSApp.isActive ? 0.5 : 2 }

    /// `body(becameActive)` on main whenever Mochi becomes or stops being the active app. Remove the
    /// returned observers with `NotificationCenter.default.removeObserver`.
    static func observe(_ body: @escaping @MainActor (Bool) -> Void) -> [NSObjectProtocol] {
        [(NSApplication.didBecomeActiveNotification, true), (NSApplication.didResignActiveNotification, false)].map { name, on in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { body(on) } }
        }
    }
}

// MARK: - Meter (inspector › Details › Resources)

/// Samples the selected session's tree while the block is on screen (LiveCadence: 2 s, 10 s with Mochi in
/// the background); nothing otherwise.
@MainActor
final class ResourceMeter {
    struct Reading: Equatable {
        var session: SessionResourceSample?
        var mac: MacMemory
    }
    var onChange: ((Reading) -> Void)?
    private(set) var reading: Reading?
    private var shellPid: pid_t = 0
    private var visible = false
    private var timer: DispatchSourceTimer?
    private var inFlight = false
    private let queue = DispatchQueue(label: "mochi.v8.meter", qos: .utility)
    private let sampler = CPUSampler()   // queue only

    func setShellPid(_ pid: pid_t) {
        guard pid != shellPid else { return }
        shellPid = pid
        reading = nil
        queue.async { [sampler] in sampler.reset() }
        if visible { tick() }
    }

    private var cadence: [NSObjectProtocol] = []

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        if v {
            cadence = LiveCadence.observe { [weak self] active in self?.schedule(now: active) }
            schedule(now: true)
        } else {
            cadence.forEach(NotificationCenter.default.removeObserver)
            cadence = []
            stop()
        }
    }

    /// (Re)starts the timer at the current cadence; `now`: sample at once (shown, or Mochi came to the front).
    private func schedule(now: Bool) {
        guard visible else { return }
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: .main)
        let every = LiveCadence.interval
        t.schedule(deadline: .now() + (now ? 0 : every), repeating: every, leeway: .milliseconds(Int(LiveCadence.leeway * 1000)))
        t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        timer = t
        t.resume()
    }

    private func stop() {
        timer?.cancel(); timer = nil
        queue.async { [sampler] in sampler.reset() }
    }

    private func tick() {
        guard visible, !inFlight else { return }
        inFlight = true
        let pid = shellPid
        let sampler = self.sampler
        queue.async { [weak self] in
            let session = pid > 0 ? SessionResources.sample(shellPid: pid, table: ProcessStats.table(), sampler: sampler) : nil
            let r = Reading(session: session, mac: MacMemory.read())
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.inFlight = false
                    guard pid == self.shellPid, r != self.reading else { return }
                    self.reading = r
                    self.onChange?(r)
                }
            }
        }
    }
}

/// The "Resources" block: session tree memory and CPU, servers, the Mac line, and the two per-session
/// "Full speed" switch. Drawn directly (no subviews) with design tokens.
@MainActor
final class ResourcesBlockView: NSView, MHoverAware {
    /// The tab whose switches are shown, and its Claude session id (pins follow the session across restarts).
    private var tabId: UUID?
    private var sessionId: String?
    private var isClaude = false
    private let meter = ResourceMeter()
    private var hits: [(NSRect, () -> Void)] = []
    var insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) { didSet { needsLayout = true; needsDisplay = true } }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        meter.onChange = { [weak self] _ in self?.needsDisplay = true }
        NotificationCenter.default.addObserver(self, selector: #selector(pinsChanged), name: SessionPins.didChange, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func pinsChanged() { needsDisplay = true }

    func show(session: LiveSession?, visible: Bool) {
        tabId = session?.id
        sessionId = session?.claudeSessionId
        isClaude = session?.isClaude ?? false || session?.kind == .claude
        meter.setShellPid(session?.shellPid ?? 0)
        meter.setVisible(visible && session != nil)
        isHidden = session == nil
        needsDisplay = true
    }

    func setVisible(_ v: Bool) { meter.setVisible(v && tabId != nil) }

    private static var lineHeight: CGFloat { lineHeight(DT.font(.footnote)) }

    /// Kept per font: asking takes a layout manager of its own, and this block asks for every text it draws, on
    /// every switch to another session (it was a third of the switch's main-thread time).
    private static var lineHeights: [NSFont: CGFloat] = [:]
    private static func lineHeight(_ font: NSFont) -> CGFloat {
        if let h = lineHeights[font] { return h }
        let h = ceil(NSLayoutManager().defaultLineHeight(for: font))
        lineHeights[font] = h
        return h
    }

    /// Same anatomy as every Details card: 4 + a 28 pt section-header row, the rows (4 apart), 12 under the
    /// last row. Three rows for a plain shell, four (with the "Full speed" switch) for a Claude session.
    static func height(rows: Int) -> CGFloat {
        let n = CGFloat(rows)
        return DT.Space.s4 + DT.Size.sectionHeader + n * lineHeight + (n - 1) * DT.Space.s4 + DT.Space.s12
    }

    static var preferredHeight: CGFloat { height(rows: 4) }
    /// The height for what this block currently shows.
    var fittingHeight: CGFloat { Self.height(rows: isClaude ? 4 : 3) }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: fittingHeight) }

    override func draw(_ dirtyRect: NSRect) {
        hits = []
        let x = insets.left + DT.Space.s12
        let w = bounds.width - x - insets.right - DT.Space.s12
        let headH = DT.Size.sectionHeader
        var y = DT.Space.s4 + headH

        func draw(_ s: String, _ font: NSFont, _ color: NSColor, at px: CGFloat, width: CGFloat, top: CGFloat) -> CGFloat {
            let a = NSAttributedString(string: s, attributes: MDraw.attrs(font, color))
            let h = Self.lineHeight(font)
            a.draw(with: NSRect(x: px, y: top, width: width, height: h), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return h
        }
        // The title is a section header: footnote medium, muted, centred in the 28 pt row (as "Plain shell").
        let titleFont = DT.font(.footnote, .medium)
        let titleH = Self.lineHeight(titleFont)
        _ = draw("Resources", titleFont, DT.muted, at: x, width: w, top: (DT.Space.s4 + headH / 2 - titleH / 2).rounded())

        let r = meter.reading
        let body = DT.font(.footnote)
        let lh = Self.lineHeight
        func row(_ label: String, _ value: String) {
            let lw = DT.Space.s32 + DT.Space.s32
            _ = draw(label, body, DT.muted, at: x, width: lw, top: y)
            _ = draw(value, body, DT.text, at: x + lw, width: w - lw, top: y)
            y += lh + DT.Space.s4
        }
        if let s = r?.session {
            var v = "\(SessionResources.bytes(s.footprint)) · \(SessionResources.percent(s.cpu)) CPU · \(s.procs.count) proc\(s.procs.count == 1 ? "" : "s")"
            if s.isBackground { v += " · background" }
            row("Session", v)
        } else {
            row("Session", "Measuring…")
        }
        let servers = r?.session?.servers ?? []
        let tools = r?.session?.procs.filter { $0.role == .tool } ?? []
        var extra = servers.isEmpty ? "No MCP servers" : "\(servers.count) server\(servers.count == 1 ? "" : "s") · \(SessionResources.bytes(servers.reduce(0) { $0 + $1.footprint }))"
        if !tools.isEmpty { extra += " · \(tools.count) tool proc\(tools.count == 1 ? "" : "s")" }
        row("Servers", extra)
        row("Mac", r.map { $0.mac.shortLine } ?? "…")
        toolTip = r.map { "Mac memory: " + $0.mac.line }

        // Switch: Full speed (never background priority).
        guard isClaude, let tabId else { return }
        let full = SessionPins.isFullSpeed(tabId: tabId, sessionId: sessionId)
        var px = x
        func toggle(_ title: String, on: Bool, action: @escaping () -> Void) {
            let font = DT.font(.footnote, on ? .medium : .regular)
            let label = (on ? "● " : "○ ") + title
            let a = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: on ? DT.text : DT.muted])
            let size = a.size()
            let rect = NSRect(x: px, y: y, width: ceil(size.width), height: lh)
            let hit = rect.insetBy(dx: -DT.Space.s4, dy: -DT.Space.s4)
            if let p = pointer, hit.contains(p) {
                MDraw.shape(hit, radius: DT.Radius.control, fill: pressedHit == hits.count ? DT.pressed : DT.hover)
            }
            a.draw(at: rect.origin)
            hits.append((rect.insetBy(dx: -DT.Space.s4, dy: -DT.Space.s4), action))
            px = rect.maxX + DT.Space.s16
        }
        toggle("Full speed", on: full) { SessionPins.setFullSpeed(!full, tabId: tabId, sessionId: self.sessionId) }
    }

    // Hover wash on the switches only (the clickable part), DESIGN.md §3.
    private var pointer: NSPoint? { didSet { if pointer != oldValue { needsDisplay = true } } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { pointer = p.flatMap { q in hits.contains { $0.0.contains(q) } ? q : nil } }

    // Acts on release inside the same target, so a press can be cancelled by dragging off.
    private var pressedHit: Int? { didSet { if pressedHit != oldValue { needsDisplay = true } } }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pressedHit = hits.firstIndex { $0.0.contains(p) }
    }
    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer { pressedHit = nil }
        guard let i = pressedHit, i < hits.count, hits[i].0.contains(p) else { return }
        hits[i].1()
        needsDisplay = true
    }

    override func resetCursorRects() {
        for (r, _) in hits { addCursorRect(r, cursor: .pointingHand) }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

// MARK: - Reading Claude's prompt (debug echo timing)

/// Claude Code 2.1.30x draws its input as a row starting with "❯" between two rules of "─". Used only by
/// the `v8 echo` latency probe; nothing in Mochi types into a Claude prompt on its own.
enum PromptProbe {
    enum Result: Equatable { case empty, typed(String), unknown }

    static func inspect(_ text: String) -> Result {
        let lines = text.components(separatedBy: "\n")
        func isRule(_ i: Int) -> Bool {
            guard lines.indices.contains(i) else { return false }
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            return t.count >= 8 && t.allSatisfy { $0 == "─" }
        }
        guard let i = lines.lastIndex(where: { $0.hasPrefix("❯") }), isRule(i - 1) else { return .unknown }
        let content = String(lines[i].dropFirst()).trimmingCharacters(in: .whitespaces)
        if !isRule(i + 1) { return .typed(content.isEmpty ? "…" : content) }
        return content.isEmpty ? .empty : .typed(content)
    }
}
