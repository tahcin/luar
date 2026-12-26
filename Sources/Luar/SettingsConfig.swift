import AppKit

// The Claude Code config page: one account at a time, its own files first and then everything Claude Code reads because
// of it. Read only: Open shows a file in its editor, Show unfolds a list in place. The reading is ClaudeConfig's.

@MainActor
final class SettingsConfig: SettingsRowView {
    private var who: NSView?
    private var files: [SettingsFile] = []
    private let more = MWords("Claude Code reads these too", font: DT.font(.headline, .semibold))
    private let note = MWords("", font: DT.font(.footnote), color: DT.ink3)
    private lazy var again = MButton("Read again", style: .ghost) { [weak self] in self?.page.readConfig() }
    /// Where the second group begins.
    private var second = 0
    private var stamp = ""

    override init(_ e: SettingsEntry, _ page: SettingsSheet) {
        super.init(e, page)
        again.edgeAlignment = .trailing
        [more, note, again].forEach(addSubview)
        sync()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func sync() {
        let a = page.now.accounts, chosen = page.configAccount, r = chosen.flatMap(AccountFiles.last)
        let next = "\(a.map { "\($0.id)\($0.name)\($0.crest)" })|\(chosen ?? "")|\(r?.report.readAt.timeIntervalSince1970 ?? 0)"
        guard next != stamp else { return }
        stamp = next
        // who
        let i = a.firstIndex { $0.id == chosen } ?? 0
        who?.removeFromSuperview()
        who = nil
        if a.count > 1 {
            let s = MSegmented(a.map { x in var p = MSegmented.Part(x.name); p.lead = SettingsLine.ring(x); return p }, selected: i) { [weak page] n in page?.showConfig(a[n].id) }
            s.setAccessibilityLabel("Account")
            if s.intrinsicContentSize.width <= max(page.columnWidth, 320) { who = s } else {
                let b = MButton(a[i].name, style: .pick)
                b.lead = SettingsLine.ring(a[i])
                b.trailingSymbol = "chevron-down"
                b.edgeAlignment = .leading
                b.accessibilityRoleValue = .popUpButton
                b.accessibilityText = "Account, \(a[i].name)"
                b.onClick = { [weak page, weak b] in
                    guard let b else { return }
                    MMenu(a.enumerated().map { n, x in
                        let r = MMenuRow(x.name, checked: n == i) { page?.showConfig(x.id) }
                        r.leading = .view(SettingsLine.ring(x, 16))
                        return .row(r)
                    }).present(from: b, at: nil, lit: true)
                }
                who = b
            }
        }
        if let who { addSubview(who) }
        // what
        let open = Set(files.filter(\.isOpen).map(\.id))
        files.forEach { $0.removeFromSuperview() }
        let lines = r.map(SettingsFile.lines) ?? ([], [])
        files = []
        // the first time a few at a time, each few when the page they are on asks for them
        let all = Array((lines.0 + lines.1).enumerated()), few = superview == nil ? 3 : max(1, all.count), mine = next
        rest = stride(from: 0, to: all.count, by: few).map { i in { [unowned self] in
            guard stamp == mine else { return }
            for (n, l) in all[i..<min(all.count, i + few)] {
                let f = SettingsFile(l, open: open.contains(l.id) || page.openInConfig?.group == l.id)
                f.isFirst = n == 0 || n == lines.0.count
                f.onResize = { [weak self] in self?.onResize?() }
                addSubview(f)
                files.append(f)
            }
            needsLayout = true
        } }
        if superview != nil { takeRest().forEach { $0() } }
        second = lines.0.count
        more.isHidden = lines.1.isEmpty
        if let r = r?.report {
            note.text = "Read at \(Fmt.time(r.readAt)), and again when a file changes." + (r.projectCount > 0 ? " \(r.projectCount) \(r.projectCount == 1 ? "project" : "projects") included." : "")
        } else { note.text = a.isEmpty ? "There is no account yet." : "Reading…" }
        again.isHidden = r == nil
        onResize?()
        needsLayout = true
    }

    /// Unfolds a group and says where in this view one of its lines is.
    func reveal(_ group: String, _ title: String) -> NSRect? {
        guard let f = files.first(where: { $0.id == group }) else { return nil }
        f.open(upTo: title)
        layoutSubtreeIfNeeded()
        return f.line(title).map { convert($0, from: f) } ?? f.frame
    }

    private func walk(_ width: CGFloat, _ put: (NSView, NSRect) -> Void) -> CGFloat {
        var y: CGFloat = 0
        if let who { put(who, NSRect(origin: NSPoint(x: -who.alignmentRectInsets.left, y: 0), size: who.intrinsicContentSize)); y += who.intrinsicContentSize.height + DT.Space.s8 }
        for (i, f) in files.enumerated() {
            if i == second, second > 0 {
                y += DT.Space.s24
                put(more, NSRect(x: 0, y: y, width: width, height: more.intrinsicContentSize.height))
                y += more.intrinsicContentSize.height + DT.Space.s4
            }
            let h = f.height(width)
            put(f, NSRect(x: 0, y: y, width: width, height: h))
            y += h
        }
        y += files.isEmpty ? 0 : DT.Space.s16
        let b = again.intrinsicContentSize
        put(note, NSRect(x: 0, y: y + (b.height - note.intrinsicContentSize.height) / 2, width: max(0, width - b.width), height: note.intrinsicContentSize.height))
        put(again, NSRect(x: width - b.width + again.alignmentRectInsets.right, y: y, width: b.width, height: b.height))
        return y + b.height
    }
    override func height(_ width: CGFloat) -> CGFloat { walk(width) { _, _ in } }
    override func layout() { super.layout(); _ = walk(bounds.width) { $0.frame = $1 } }
}

/// One file, or one kind of thing Claude Code found: its name, where it is, how much there is, and Open or Show.
@MainActor
final class SettingsFile: NSView, MOverhang {
    struct Line {
        var id: String, name: String, sub: String, isPath = false, value: String
        var file: String?
        var items: [ClaudeConfigItem] = []
    }
    let line: Line
    var id: String { line.id }
    private(set) var isOpen: Bool
    var isFirst = true { didSet { needsDisplay = true } }
    var onResize: (() -> Void)?
    private static let few = 8
    private var all = false
    private let name: MWords, sub: MWords, value: MWords
    private var button: MButton?, rest: MButton?
    private var rows: [MRow] = []

    init(_ l: Line, open: Bool) {
        line = l; isOpen = open && !l.items.isEmpty
        name = MWords(l.name, font: DT.font(.body, .medium))
        sub = MWords(l.sub, font: l.isPath ? DT.font(.mono) : DT.font(.footnote), color: DT.ink3, line: l.isPath ? 18 : nil)
        value = MWords(l.value, font: DT.font(.footnote), color: DT.ink3, align: .right)
        super.init(frame: .zero)
        sub.overflow = .middle
        [name, sub, value].forEach(addSubview)
        if l.file != nil || !l.items.isEmpty {
            let b = MButton("", style: .ghost) { [weak self] in self?.press() }
            b.edgeAlignment = .trailing
            addSubview(b)
            button = b
        }
        fill()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) ?? overEdge(point) }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    private func press() {
        if line.items.isEmpty { if let f = line.file { SettingsPage.openInEditor(URL(fileURLWithPath: f)) }; return }
        isOpen.toggle()
        fill()
        onResize?()
    }
    func open(upTo title: String) {
        isOpen = !line.items.isEmpty
        if let i = line.items.firstIndex(where: { $0.title == title }), i >= Self.few { all = true }
        fill()
        onResize?()
    }
    func line(_ title: String) -> NSRect? { zip(line.items, rows).first { $0.0.title == title }?.1.frame }

    private func fill() {
        button?.title = line.items.isEmpty ? "Open" : isOpen ? "Hide" : "Show"
        button?.accessibilityText = "\(button?.title ?? "") \(line.name.lowercased())"
        rows.forEach { $0.removeFromSuperview() }
        rest?.removeFromSuperview()
        (rows, rest) = ([], nil)
        guard isOpen else { needsLayout = true; return }
        let many = line.items.count > Self.few + 2
        rows = (all || !many ? line.items : Array(line.items.prefix(Self.few))).map(Self.row)
        rows.forEach { addSubview($0); MMotion.appear($0) }
        if many {
            let b = MButton(all ? "Show fewer" : "Show all \(line.items.count)", style: .ghost) { [weak self] in
                guard let self else { return }
                self.all.toggle()
                self.fill()
                self.onResize?()
            }
            b.edgeAlignment = .leading
            addSubview(b)
            rest = b
        }
        needsLayout = true
    }

    private static func row(_ i: ClaudeConfigItem) -> MRow {
        let first = i.detail.replacingOccurrences(of: "\n", with: "  ")
        let said = i.tags.filter { !$0.isEmpty } + (i.count.map { ["\($0) \($0 == 1 ? "use" : "uses")"] } ?? [])
        let r = MRow(i.title, subtitle: first.isEmpty ? nil : first, detail: said.joined(separator: ", "))
        r.style = first.isEmpty ? .single : .double
        if !i.detail.isEmpty { r.toolTip = i.detail }
        guard let path = i.path else { return r }
        let url = URL(fileURLWithPath: path)
        r.onClick = { SettingsPage.openInEditor(url) }
        r.isFocusable = true
        r.accessories = [MIconButton("pencil", label: "Open in the editor", size: .row) { SettingsPage.openInEditor(url) },
                         MIconButton("folder", label: "Show in Finder", size: .row) { NSWorkspace.shared.activateFileViewerSelecting([url]) }]
        r.accessoriesOnHover = true
        return r
    }

    private var top: CGFloat { isFirst ? 0 : 1 }
    private var head: CGFloat { max(52, DT.Space.s16 + top + DT.line(name.font.pointSize) + sub.intrinsicContentSize.height) }
    func height(_ width: CGFloat) -> CGFloat {
        guard isOpen else { return head }
        return head + rows.reduce(0) { $0 + $1.intrinsicContentSize.height } + (rest == nil ? 0 : DT.Size.control + DT.Space.s4) + DT.Space.s8
    }
    override func layout() {
        super.layout()
        let w = bounds.width, nh = DT.line(name.font.pointSize), sh = sub.intrinsicContentSize.height
        var x = w + (button?.alignmentRectInsets.right ?? 0)
        if let button {
            let s = button.intrinsicContentSize
            x -= s.width
            button.frame = NSRect(x: x, y: (top + (head - top - s.height) / 2).rounded(.down), width: s.width, height: s.height)
            x -= DT.Space.s12
        }
        let v = value.intrinsicContentSize
        value.frame = NSRect(x: x - v.width, y: (top + (head - top - v.height) / 2).rounded(.down), width: v.width, height: v.height)
        let room = max(60, value.frame.minX - DT.Space.s16), y = (top + (head - top - nh - sh) / 2).rounded(.down)
        name.frame = NSRect(x: 0, y: y, width: room, height: nh)
        sub.frame = NSRect(x: 0, y: y + nh, width: room, height: sh)
        var at = head
        for r in rows {
            let h = r.intrinsicContentSize.height
            r.frame = NSRect(x: -DT.Space.s8, y: at, width: w + DT.Space.s16, height: h)
            at += h
        }
        if let rest { rest.frame = NSRect(x: -rest.alignmentRectInsets.left, y: at + DT.Space.s4, width: rest.intrinsicContentSize.width, height: DT.Size.control) }
    }
    override func draw(_ dirtyRect: NSRect) { if !isFirst { DT.rule.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() } }

    // MARK: What there is

    /// The five things every account has a place for, and then whatever else was found.
    static func lines(_ r: AccountFiles.Reading) -> ([Line], [Line]) {
        func group(_ id: String) -> [ClaudeConfigItem] { r.report.groups.first { $0.id == id }?.items ?? [] }
        func count(_ n: Int, _ one: String, _ many: String? = nil) -> String { n == 0 ? "None" : "\(n) \(n == 1 ? one : many ?? one + "s")" }
        func path(_ p: String?) -> String? { p.map(ClaudeConfig.tilde) }
        let folder = group("accounts").first.flatMap { $0.detail.split(separator: "\n").first?.components(separatedBy: "  ·  ").first } ?? "~/.claude"
        let own = Set([r.memory?.path, r.settings?.path].compactMap { $0 }.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
        let skills = group("skills"), servers = group("mcp"), hooks = group("hooks")
        let first = [
            Line(id: "memory", name: "Instructions", sub: path(r.memory?.path) ?? folder + "/CLAUDE.md", isPath: true, value: r.memory.map { count($0.lines, "line") } ?? "None yet", file: r.memory?.path),
            Line(id: "file", name: "Settings", sub: path(r.settings?.path) ?? folder + "/settings.json", isPath: true, value: r.settings.map { "Changed " + ago($0.changed) } ?? "None yet", file: r.settings?.path),
            Line(id: "skills", name: "Skills", sub: path(r.skillsFolder) ?? folder + "/skills", isPath: true, value: count(skills.count, "skill"), items: skills),
            Line(id: "mcp", name: "Servers", sub: "MCP servers Claude can use", value: count(servers.count, "server"), items: servers),
            Line(id: "hooks", name: "Hooks", sub: "Run before and after Claude’s tools", value: count(hooks.count, "hook"), items: hooks),
        ]
        let links = group("accounts").first.map { $0.detail.split(separator: "\n").dropFirst().map(String.init) } ?? []
        let shared = links.map { l -> ClaudeConfigItem in
            let p = l.components(separatedBy: " → ")
            return ClaudeConfigItem(title: p[0], detail: p.count > 1 ? p[1] : "", path: p.count > 1 ? (p[1] as NSString).expandingTildeInPath : nil)
        }
        let inProjects = (group("claudemd") + group("settings")).filter { i in i.path.map { !own.contains(URL(fileURLWithPath: $0).resolvingSymlinksInPath().path) } ?? true }
        let rest: [Line] = [
            Line(id: "defaults", name: "Model and defaults", sub: "The model, the status line and what else is set", value: "", items: group("defaults")),
            Line(id: "permissions", name: "Permission rules", sub: "What Claude may do, asks about, or never does", value: count(group("permissions").count, "list"), items: group("permissions")),
            Line(id: "projects", name: "In your projects", sub: "Instructions and settings that only count there", value: count(inProjects.count, "file"), items: inProjects),
            Line(id: "plugins", name: "Plugins", sub: "Bring skills, servers, hooks and commands", value: count(group("plugins").count, "plugin"), items: group("plugins")),
            Line(id: "marketplaces", name: "Marketplaces", sub: "Where plugins come from", value: count(group("marketplaces").count, "marketplace"), items: group("marketplaces")),
            Line(id: "agents", name: "Agents", sub: "Subagents Claude can call by name", value: count(group("agents").count, "agent"), items: group("agents")),
            Line(id: "commands", name: "Commands", sub: "Your own slash commands", value: count(group("commands").count, "command"), items: group("commands")),
            Line(id: "keybindings", name: "Keys in Claude Code", sub: "Your keybindings.json", value: count(group("keybindings").count, "file"), items: group("keybindings")),
            Line(id: "skills-other", name: "Other skills it used", sub: "Built in, from a connector, or removed since", value: count(group("skills-other").count, "skill"), items: group("skills-other")),
            Line(id: "accounts", name: "Shared with other accounts", sub: "Links to one file, so a change counts for all of them", value: count(shared.count, "file"), items: shared),
        ].filter { !$0.items.isEmpty }
        let login = group("accounts").first?.path.map { Line(id: "login", name: "Account file", sub: ClaudeConfig.tilde($0), isPath: true, value: "Kept by Claude Code", file: $0) }
        return (first, rest + (login.map { [$0] } ?? []))
    }

    static func ago(_ d: Date, now: Date = Date()) -> String {
        let s = max(0, now.timeIntervalSince(d))
        func n(_ v: Double, _ w: String) -> String { let i = Int(v); return "\(i) \(w)\(i == 1 ? "" : "s") ago" }
        return s < 60 ? "just now" : s < 3600 ? n(s / 60, "minute") : s < 86_400 ? n(s / 3600, "hour") : s < 86_400 * 60 ? n(s / 86_400, "day") : n(s / 2_592_000, "month")
    }

    /// Everything on the page by name, for the search.
    static func find(_ r: AccountFiles.Reading, _ terms: [String]) -> [(line: Line, item: ClaudeConfigItem)] {
        let l = lines(r)
        return (l.0 + l.1).flatMap { line in line.items.filter { i in terms.allSatisfy { i.title.lowercased().contains($0) } }.map { (line, $0) } }
    }
}
