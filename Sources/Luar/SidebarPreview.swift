import AppKit

// The sidebar drawn from sample data, and what the debug socket reads from it (from Sidebar.swift).

/// Preview only: stands in for AppKit's traffic lights so the PNG reads like the window.
final class SidebarFakeLights: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width: 47, height: 11) }
    override func draw(_ dirtyRect: NSRect) {
        for (i, hex) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
            NSColor(hex: UInt32(hex)).setFill() // design-lint:allow preview stand-in for the system traffic lights
            NSBezierPath(ovalIn: NSRect(x: CGFloat(i) * 18, y: 0, width: 11, height: 11)).fill()
        }
    }
}

// MARK: - Preview

/// `.build/debug/Luar --component-png sidebar <path> [--light] [--menu-open] [--by-account]
/// [--collapse <project>] [--filter <text>] [--focus] [--width <pt>]`: the mock's sessions, by hand.
@MainActor
enum SidebarPreview {
    static func render(to path: String, dark: Bool) {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if args.contains("--login-expired") { AccountLogin.staged[demoAccounts[1].id] = .expired }
        let controller = SidebarController(preview: demoData())
        let width = value("--width").flatMap(Double.init).map { CGFloat($0) } ?? 260
        let height: CGFloat = 900
        controller.grouping = args.contains("--by-account") ? .account : .project
        controller.view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        if let p = value("--collapse") { controller.previewCollapse(project: p) }
        if let q = value("--filter") { controller.previewFilter(q) }
        DispatchQueue.main.async {
            if args.contains("--focus") { controller.focusList() }
            if args.contains("--menu-open") { controller.toggleAccountMenu() }
        }
        PreviewKit.render(controller.view, size: NSSize(width: width, height: height), dark: dark, to: path)
    }

    private static let demoAccounts = [
        Account(index: 1, name: "nora", dir: URL(fileURLWithPath: "/demo/.claude-accounts/nora"), isPrimary: false),
        Account(index: 2, name: "claude", dir: URL(fileURLWithPath: "/demo/.claude-accounts/claude"), isPrimary: false),
    ]

    static func demoData() -> SidebarData {
        let now = Date()
        let nora = demoAccounts[0], claude = demoAccounts[1]
        let home = "/Users/sample/Desktop/Projects/"
        func ago(_ m: Double) -> Date { now.addingTimeInterval(-m * 60 - 5) }
        func agent(_ id: String, _ type: String, _ desc: String, running: Bool, background: Bool? = nil) -> SubagentInfo {
            SubagentInfo(id: id, agentType: type, description: desc, model: nil, background: background, spawnDepth: 1,
                         parentAgentId: nil, toolUseId: nil, running: running, stoppedByUser: false, startedAt: ago(5), updatedAt: now)
        }
        func session(_ name: String, _ account: Account, _ project: String, _ kind: LiveSession.Kind, _ status: LiveSession.Status,
                     age: Double, changed: Double, agents: [SubagentInfo] = []) -> LiveSession {
            LiveSession(id: UUID(), account: account, cwd: home + project, kind: kind, shellPid: 100, claudePid: kind == .claude ? 101 : nil,
                                claudeSessionId: nil, name: name, status: status, attention: status == .waiting, startedAt: ago(age),
                                isClaude: kind == .claude, claudeStartedAt: ago(age), statusChangedAt: ago(changed), version: "2.1.302",
                                transcriptPath: nil, agents: agents)
        }
        let live = [
            session("Spring talk deck", nora, "workshops", .claude, .working, age: 12, changed: 1, agents: [
                agent("a1", "general-purpose", "Find a citable market-size source", running: false),
                agent("a2", "Explore", "Check other slides for the figure", running: true),
            ]),
            session("Garden opening video", claude, "workshops", .claude, .waiting, age: 41, changed: 2),
            session("Wheel physics drift", nora, "roadside", .claude, .working, age: 65, changed: 1, agents: [
                agent("b1", "general-purpose", "Run the full wheel test suite", running: true, background: true),
            ]),
            session("Mochi stable signing", claude, "claudes", .claude, .idle, age: 120, changed: 6),
            session("zsh", claude, "claudes", .shell, .idle, age: 120, changed: 120),
        ]
        var snap = SessionSnapshot()
        snap.live = live
        snap.byProject = SessionStore.groupByProject(live)
        snap.byAccount = demoAccounts.map { a in AccountGroup(account: a, projects: SessionStore.groupByProject(live.filter { $0.account.id == a.id })) }
        snap.outside = [OutsideSession(pid: 4242, account: nora, sessionId: "demo", cwd: home.dropLast().description, name: "File descriptor limit error",
                                       status: .idle, startedAt: ago(30), statusChangedAt: nil, version: nil, entrypoint: "claude-desktop",
                                       app: "Claude app", transcriptPath: nil, agents: [])]
        func usage(_ pct: Double, resetsIn m: Double) -> Usage {
            Usage(session: Limit(id: "session", label: "5-hour", percent: pct, resetsAt: now.addingTimeInterval(m * 60 + 30)),
                  weekly: [], fetchedAt: now)
        }
        return SidebarData(snapshot: snap, accounts: demoAccounts,
                           usage: [nora.id: usage(62, resetsIn: 130), claude.id: usage(11, resetsIn: 280)],
                           selectedId: live[0].id, awake: false, statsOverride: "0.4% CPU · 61 MB", unread: [live[3].id, live[4].id])
    }
}

extension SidebarController {
    /// Preview only.
    fileprivate func previewCollapse(project name: String) {
        _ = view
        if let g = data.snapshot.byProject.first(where: { $0.name == name }) { toggleCollapse(g.key) }
    }

    /// Preview only.
    fileprivate func previewFilter(_ q: String) {
        _ = view
        setQuery(q)
    }
}

// MARK: - Debug (`subagent rows`, spec 9c.3 T4)

extension SidebarController {
    /// Every subagent row as drawn: id, lead, title, subtitle, detail, clickable (model and hover action).
    func debugAgentRows() -> String {
        let rows = rowPool.filter { $0.key.hasPrefix("a|") }.compactMap { k, v -> (String, TreeRow)? in (v as? TreeRow).map { (k, $0) } }
        return rows.sorted { $0.1.frame.minY < $1.1.frame.minY }.map { k, r in
            guard let m = r.model else { return k }
            return "\(k.split(separator: "|").last ?? "") lead=\(m.lead) title=\"\(m.title)\" sub=\"\(m.subtitle ?? "")\" detail=\(m.detail ?? "-") "
                + "clickable=\(m.clickable) hoverable=\(r.onClick != nil) role=\(r.accessibilityRole()?.rawValue ?? "-")"
        }.joined(separator: "\n")
    }
}

// MARK: - Debug (`projecthome pins …`, spec 9c.5 T5)

extension SidebarController {
    /// pins [rows] | add <path> | remove <path> | click <path> | plus <path> | menu <path> [item] | relocate <old> <new>
    /// | move <path> <index> | nav <focus|down|up|enter|left|right|blur> | hover <path> <on|off> | group <project|account>
    /// | filter <text> | check. Every command answers with the rows as drawn.
    func debugPins(_ raw: [String]) -> String {
        _ = view
        let args = raw.joined(separator: " ").split(separator: " ").map(String.init)
        func path(_ s: String) -> String { PinnedProjects.normalize(s) }
        func row(_ p: String) -> TreeRow? {
            rowPool.first { k, v in (k.hasPrefix("p|") || k.hasPrefix("ap|")) && k.hasSuffix("|" + p) && v is TreeRow }?.value as? TreeRow
        }
        let sub = args.first ?? "rows"
        let a1 = args.count > 1 ? args[1] : ""
        let a2 = args.count > 2 ? args[2...].joined(separator: " ") : ""
        var note = ""
        switch sub {
        case "rows": break
        case "add": PinnedProjects.pin(a1)
        case "remove": PinnedProjects.unpin(path(a1))
        case "check": PinnedProjects.refreshExistence()
        case "click":
            guard let r = row(path(a1)) else { return "error: no row for \(a1)" }
            tapped(r)
        case "plus":
            guard let r = row(path(a1)) else { return "error: no row for \(a1)" }
            r.onPlus?()
        case "menu":
            guard let r = row(path(a1)), let items = menuItems(for: r, anchor: r) else { return "error: no row for \(a1)" }
            let rows = items.compactMap { item -> MMenuRow? in if case .row(let m) = item { return m }; return nil }
            if a2.isEmpty { return rows.map { "\($0.title)\($0.isEnabled ? "" : " (disabled)")" }.joined(separator: " | ") }
            guard let hit = rows.first(where: { $0.title == a2 }) else { return "error: no item \(a2)" }
            hit.onClick?()
            note = "picked \(a2)\n"
        case "relocate":
            relocatePin(path(a1), to: (a2 as NSString).expandingTildeInPath)
        case "move":
            let keys = list.projectSpans().map(\.key)
            guard let from = keys.firstIndex(of: "p|" + path(a1)), let to = Int(a2) else { return "error: move <path> <index>" }
            let clamped = min(max(to, dropRange(keys, from: from).lowerBound), dropRange(keys, from: from).upperBound)
            moveProject(keys, from: from, to: clamped)
        case "nav":
            switch a1 {
            case "focus": focusList()
            case "blur": view.window?.makeFirstResponder(nil)
            case "down": moveCursor(1)
            case "up": moveCursor(-1)
            case "enter": activateCursor()
            case "left": horizontal(collapse: true)
            case "right": horizontal(collapse: false)
            default: return "error: nav <focus|down|up|enter|left|right|blur>"
            }
        case "hover":
            guard let r = row(path(a1)) else { return "error: no row for \(a1)" }
            r.isHovered = a2 != "off"
        case "group": grouping = a1 == "account" ? .account : .project
        case "filter": setQuery(args.dropFirst().joined(separator: " "))
        default: return "error: pins rows|add|remove|click|plus|menu|relocate|move|nav|hover|group|filter|check"
        }
        return note + debugRows()
    }

    /// The list as drawn, top to bottom: key, title, subtitle, flags, accessories; then pins and the cursor.
    func debugRows() -> String {
        let lines = list.entries.map { e -> String in
            guard let r = e.view as? TreeRow, let m = r.model else { return "\(e.key) [header \((e.view as? MSectionHeader)?.title ?? "")]" }
            let acc = r.accessories.map { v -> String in
                if let b = v as? MIconButton { return b.accessibilityText ?? "button" }
                if let c = v as? MCounter { return "counter=\(c.count)" }
                return String(describing: type(of: v))
            }
            var flags: [String] = []
            if m.pinned { flags.append("pinned") }
            if m.empty { flags.append("empty") }
            if m.missing { flags.append("missing") }
            if r.isDimmed { flags.append("dimmed") }
            if r.onClick != nil { flags.append("clickable") }
            if r.keyboardCursor { flags.append("CURSOR") }
            if r.isHovered { flags.append("hovered") }
            return "\(e.key) title=\"\(r.title)\" sub=\"\(r.subtitle ?? "")\" lead=\(r.leading) gap=\(Int(e.gap)) [\(flags.joined(separator: ","))] acc=\(acc) role=\(r.accessibilityRole()?.rawValue ?? "-")"
        }
        let missing = PinnedProjects.paths.filter(PinnedProjects.isMissing)
        return lines.joined(separator: "\n") + "\npins=\(PinnedProjects.paths) missing=\(missing) cursor=\(cursorKey ?? "-") focused=\(list.isFocused) grouping=\(grouping)"
            + " order=\(projectOrder.prefix(8))"
    }
}
