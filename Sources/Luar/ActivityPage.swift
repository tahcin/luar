import AppKit

/// The Activity page (spec 9a R13, 9b V3): sheet content. A GitHub-style profile of all Claude Code use
/// across accounts. Renders only from ActivityIndex rollups (a handful of small SQLite queries on a
/// background queue), so it opens instantly. While visible it reloads when the index reports changes (at
/// most every 3 s); while hidden it does nothing. Built from M* components; charts are data marks.
@MainActor
final class ActivityPage: MainPage {
    let pageId = "activity"
    let title = "Activity"
    let viewController = NSViewController()
    /// The sheet's content size (under the 52 pt sheet header).
    var preferredSheetSize: NSSize { NSSize(width: 1040, height: 720) }

    private let env: MainPageEnvironment
    private let root: ActivityRootView
    private var visible = false
    private var observer: NSObjectProtocol?
    private var filter = ActivityFilter()
    private var range: RangeChoice = .year
    private var metric: HeatmapView.Metric = .tokens
    private var projectPath: String?
    private var selectedDay: String?
    private var options: (accounts: [String], projects: [String], models: [String]) = ([], [], [])
    /// Ids behind the account and model selects (index 0 = all).
    private var accountIds: [String?] = [nil]
    private var modelIds: [String?] = [nil]
    private var loadSeq = 0
    private var lastLoad = Date.distantPast
    private var reloadScheduled = false
    private var shownAt: Date?
    private let loadQueue = DispatchQueue(label: "mochi.activity.page", qos: .userInitiated)
    private let log = ProcessInfo.processInfo.environment["MOCHI_ACTIVITY_LOG"] != nil
    /// The last result, kept for the app's life: the page is built fresh on every open, and this paints its
    /// first frame with the real cards at their real heights (updated in place when the reload lands)
    /// instead of "Nothing yet" rows that all grow at once. Keyed by what produced it.
    private static var lastResult: (key: String, data: Loaded)?
    /// Pre-delay loading state: 150 ms of no data before the quiet skeleton rows appear (spec 9b.7).
    private static let loadingDelay: TimeInterval = 0.15

    enum RangeChoice: Int, CaseIterable {
        case week, month, quarter, year, all
        var title: String {
            switch self {
            case .week: return "Last 7 days"
            case .month: return "Last 30 days"
            case .quarter: return "Last 90 days"
            case .year: return "Last 12 months"
            case .all: return "All time"
            }
        }
        var days: Int? {
            switch self {
            case .week: return 7
            case .month: return 30
            case .quarter: return 90
            case .year: return 365
            case .all: return nil
            }
        }
    }

    init(env: MainPageEnvironment) {
        self.env = env
        root = ActivityRootView()
        viewController.view = root
        let h = root.header
        h.back.onClick = { [weak self] in self?.showProject(nil) }
        h.accountSelect.onChange = { [weak self] i in
            guard let self else { return }
            let id = self.accountIds.indices.contains(i) ? self.accountIds[i] : nil
            self.setFilter { $0.accountId = id }
        }
        h.modelSelect.onChange = { [weak self] i in
            guard let self else { return }
            let id = self.modelIds.indices.contains(i) ? self.modelIds[i] : nil
            self.setFilter { $0.model = id }
        }
        h.rangeSelect.onChange = { [weak self] i in
            guard let self, let r = RangeChoice(rawValue: i) else { return }
            self.customRange = nil
            self.range = r
            self.updateChips()
            self.reload()
        }
        h.projectButton.onClick = { [weak self] in self?.projectPicker() }
        let c = root.content
        c.heatmapCard.onMetric = { [weak self] m in
            self?.metric = m
            self?.root.content.heatmapCard.heatmap.metric = m
        }
        c.heatmapCard.heatmap.onSelect = { [weak self] day in self?.selectDay(day) }
        c.dayCard.onClose = { [weak self] in
            self?.root.content.heatmapCard.heatmap.selectedDay = nil
            self?.selectDay(nil)
        }
        let wireSessions: (SessionsCard) -> Void = { [weak self] card in
            card.onResume = { [weak self] s in self?.resume(s) }
            card.account = { [weak self] id in self?.accountInfo(id) ?? ("", DT.muted) }
            card.projectName = { [weak self] p in self?.projectName(p) ?? ActivityFmt.project(p) }
        }
        wireSessions(c.dayCard)
        c.wireProjectSessions = wireSessions
        c.byProject.onClick = { [weak self] row in if let id = row.id, !id.isEmpty { self?.showProject(id) } }
        // Debug/screenshot hooks: --activity-day yyyy-MM-dd, --activity-hover yyyy-MM-dd, --activity-project <name|path>.
        let args = CommandLine.arguments
        func arg(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if let d = arg("--activity-day") { selectedDay = d; c.heatmapCard.heatmap.selectedDay = d }
        if let d = arg("--activity-hover") { c.heatmapCard.heatmap.debugHover = d }
        if let p = arg("--activity-project") { pendingProject = p }
        if let y = arg("--activity-scroll").flatMap(Double.init) { pendingScroll = CGFloat(y) }
        c.totals.tiles = placeholderTiles()
        updateChips()
    }

    private var pendingProject: String?
    /// A date range handed in through apply(filter:), until a range is picked from the menu.
    private var customRange: (from: Date?, to: Date?)?

    /// Shows Activity filtered (e.g. the Accounts page's "View activity" for one account). Resets the
    /// project page and the selected day; a from/to becomes a custom range.
    func apply(filter newFilter: ActivityFilter) {
        filter = ActivityFilter(accountId: newFilter.accountId, projectPath: newFilter.projectPath, model: newFilter.model)
        customRange = (newFilter.from != nil || newFilter.to != nil) ? (newFilter.from, newFilter.to) : nil
        if customRange == nil { range = .year }
        projectPath = nil
        selectedDay = nil
        root.content.heatmapCard.heatmap.selectedDay = nil
        root.content.dayCard.isHidden = true
        root.content.mode = .overview
        root.scrollToTop()
        updateChips()
        if visible { reload() }
    }
    private var pendingScroll: CGFloat?

    func setVisible(_ visible: Bool) {
        guard visible != self.visible else { return }
        self.visible = visible
        if visible {
            root.fitPreviewWindow(preferredSheetSize)
            shownAt = Date()
            ActivityIndex.shared.start()
            ActivityIndex.shared.setInterest(true)
            if pendingProject == nil, let last = Self.lastResult, last.key == resultKey { apply(last.data) }
            observer = NotificationCenter.default.addObserver(forName: ActivityIndex.didChange, object: nil, queue: .main) { [weak self] n in
                let changed = n.userInfo?["changed"] as? Bool ?? true
                MainActor.assumeIsolated { self?.indexChanged(changed) }
            }
            reload()
        } else {
            ActivityIndex.shared.setInterest(false)
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }
    }

    private func indexChanged(_ changed: Bool) {
        guard visible else { return }
        root.header.status = statusText()
        guard changed else { return }
        let since = Date().timeIntervalSince(lastLoad)
        if since >= 3 { reload(); return }
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + (3 - since)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reloadScheduled = false
                if self.visible { self.reload() }
            }
        }
    }

    private func statusText() -> String {
        let idx = ActivityIndex.shared
        if idx.isBuilding { return "Indexing transcripts… \(Int(idx.progress * 100))%" }
        guard let at = idx.lastPass.at else { return "Checking for new activity…" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return Date().timeIntervalSince(at) < 60 ? "Up to date" : "Updated " + f.localizedString(for: at, relativeTo: Date())
    }

    // MARK: filters

    private var rangeBounds: (from: Date?, to: Date?) {
        if let customRange { return customRange }
        guard let n = range.days else { return (nil, nil) }
        let today = Calendar.current.startOfDay(for: Date())
        return (Calendar.current.date(byAdding: .day, value: -(n - 1), to: today), nil)
    }

    /// The filter for totals and breakdowns: selects + range + the project page's project.
    private var effectiveFilter: ActivityFilter {
        var f = filter
        let b = rangeBounds
        f.from = b.from
        f.to = b.to
        if let projectPath { f.projectPath = projectPath }
        return f
    }

    /// Puts the current filters into the header's selects.
    private func updateChips() {
        let h = root.header
        var ids: [String?] = [nil]
        for id in options.accounts { ids.append(id) }
        for a in accounts where !ids.contains(a.id) { ids.append(a.id) }
        if let id = filter.accountId, !ids.contains(id) { ids.append(id) }
        accountIds = ids
        h.accountSelect.options = ["All accounts"] + ids.dropFirst().map { accountInfo($0 ?? "").name }
        h.accountSelect.selectedIndex = ids.firstIndex(of: filter.accountId) ?? 0

        var models: [String?] = [nil] + options.models.map { Optional($0) }
        if let m = filter.model, !models.contains(m) { models.append(m) }
        modelIds = models
        h.modelSelect.options = ["All models"] + models.dropFirst().map { ActivityFmt.model($0 ?? "") }
        h.modelSelect.selectedIndex = models.firstIndex(of: filter.model) ?? 0

        h.rangeSelect.options = RangeChoice.allCases.map(\.title) + (customRange == nil ? [] : ["Custom range"])
        h.rangeSelect.selectedIndex = customRange == nil ? range.rawValue : RangeChoice.allCases.count

        h.projectButton.title = filter.projectPath.map(projectName) ?? "All projects"
        h.projectButton.isHidden = projectPath != nil
        h.projectTitle = projectPath
        h.projectDisplayName = projectPath.map(projectName)
        h.needsLayout = true
        root.needsLayout = true
    }

    /// Projects can run to hundreds: a searchable list in a popover instead of a menu.
    private func projectPicker() {
        let picker = ProjectPicker(projects: options.projects, selected: filter.projectPath, name: { [weak self] in
            self?.projectName($0) ?? ActivityFmt.project($0)
        })
        picker.onPick = { [weak self] path in
            MPopover.current?.dismiss()
            self?.setFilter { $0.projectPath = path }
        }
        MPopover.present(picker, from: root.header.projectButton, width: ProjectPicker.width, inset: DT.Space.s4)
    }

    private func setFilter(_ change: (inout ActivityFilter) -> Void) {
        change(&filter)
        updateChips()
        reload()
    }

    private func showProject(_ path: String?) {
        projectPath = path
        selectedDay = nil
        root.content.heatmapCard.heatmap.selectedDay = nil
        root.content.mode = path == nil ? .overview : .project
        root.scrollToTop()
        updateChips()
        reload()
    }

    private func selectDay(_ day: String?) {
        selectedDay = day
        guard let day else {
            root.content.animateLayout { root.content.dayCard.isHidden = true }
            return
        }
        let f = effectiveFilter
        loadQueue.async { [weak self] in
            let rows = ActivityIndex.shared.sessions(day: day, filter: f)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.selectedDay == day else { return }
                    self.applyDay(day, rows)
                }
            }
        }
    }

    private func applyDay(_ day: String, _ rows: [ActivitySession]) {
        let card = root.content.dayCard
        card.isLoaded = true
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEE MMMM d yyyy")
        card.title = ActivityIndex.date(ofDay: day).map(f.string) ?? day
        card.accessory = rows.isEmpty ? "No sessions" : "\(rows.count) session\(rows.count == 1 ? "" : "s")"
        card.sessions = rows
        if card.isHidden { root.content.animateLayout { card.isHidden = false } } else { root.needsLayout = true }
    }

    // MARK: accounts

    private var accounts: [Account] { env.store.accounts }

    /// The folder name, with its parent when another project shares the name ("work/app", "personal/app").
    private func projectName(_ path: String) -> String {
        let name = ActivityFmt.project(path)
        guard !path.isEmpty, options.projects.contains(where: { $0 != path && ActivityFmt.project($0) == name }) else { return name }
        let parent = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return parent.isEmpty ? name : parent + "/" + name
    }

    private func accountInfo(_ id: String) -> (name: String, color: NSColor) {
        if let a = accounts.first(where: { $0.id == id }) { return (AccountPrefs.displayName(for: a), DT.color(for: a)) }
        return ((id as NSString).lastPathComponent, DT.muted)
    }

    private func resume(_ s: ActivitySession) {
        guard let account = accounts.first(where: { $0.id == s.account }) else { NSSound.beep(); return }
        let launch = Launch(kind: .claude(resume: s.sessionId), cwd: s.cwd.isEmpty ? NSHomeDirectory() : s.cwd,
                            configDir: account.isPrimary ? nil : account.dir.path)
        if let open = env.openTab { open(launch, account) }
        else if log { activityLog("activity: resume \(s.sessionId) in \(s.cwd) (no openTab in this window)") }
    }

    // MARK: loading

    private struct Loaded {
        var heat: [String: ActivityDay]
        var summary: ActivitySummary
        var options: (accounts: [String], projects: [String], models: [String])
        var day: [ActivitySession]?
        var files: [ActivityFileEdit]
        var sessions: [ActivitySession]
        var seconds: Double
    }

    /// What a result was loaded for: the selects, the range, the project page and the open day.
    private var resultKey: String {
        let range = customRange.map { "custom \($0.from?.timeIntervalSince1970 ?? 0) \($0.to?.timeIntervalSince1970 ?? 0)" } ?? "\(self.range.rawValue)"
        return [filter.accountId ?? "", filter.model ?? "", projectPath ?? "", selectedDay ?? "", range].joined(separator: "|")
    }

    private func reload() {
        guard visible else { return }
        root.content.armSkeleton(after: Self.loadingDelay)
        lastLoad = Date()
        loadSeq += 1
        let seq = loadSeq
        let f = effectiveFilter
        var heatFilter = f
        heatFilter.from = nil
        heatFilter.to = nil
        let day = selectedDay
        let project = projectPath
        let key = resultKey
        loadQueue.async { [weak self] in
            let t0 = Date()
            let idx = ActivityIndex.shared
            let heat = idx.days(filter: heatFilter)
            let summary = idx.summary(filter: f)
            let opts = idx.options()
            let dayRows = day.map { idx.sessions(day: $0, filter: f) }
            let files = project == nil ? [] : idx.fileEdits(filter: f)
            let sessions = project == nil ? [] : idx.sessions(filter: f, limit: 40)
            let loaded = Loaded(heat: heat, summary: summary, options: opts, day: dayRows, files: files, sessions: sessions,
                                seconds: Date().timeIntervalSince(t0))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, seq == self.loadSeq else { return }
                    Self.lastResult = (key, loaded)
                    self.apply(loaded)
                }
            }
        }
    }

    private func apply(_ d: Loaded) {
        options = d.options
        if let p = pendingProject {
            pendingProject = nil
            if let match = d.options.projects.first(where: { $0 == p || ActivityFmt.project($0) == p }) {
                showProject(match)
                return
            }
        }
        let c = root.content
        let s = d.summary
        root.header.status = statusText()
        updateChips()
        c.markLoaded(project: projectPath != nil)

        // Heatmap.
        let hm = c.heatmapCard
        hm.heatmap.days = d.heat
        if let from = rangeBounds.from {
            let to = ActivityIndex.dayString(rangeBounds.to ?? Date())
            let f = ActivityIndex.dayString(from)
            hm.heatmap.range = f <= to ? f...to : to...f
        }
        else { hm.heatmap.range = nil }
        hm.heatmap.metric = metric
        let heatTotals = d.heat.values.reduce(into: (0, 0, 0)) {
            $0.0 += $1.totalTokens; $0.1 += ($1.messages > 0 || $1.totalTokens > 0) ? 1 : 0; $0.2 += $1.messages
        }
        hm.title = "Daily activity"
        hm.accessory = "\(ActivityFmt.tokens(heatTotals.0)) tokens · \(ActivityFmt.int(heatTotals.2)) messages · \(heatTotals.1) active days"

        if let day = selectedDay, let rows = d.day { applyDay(day, rows) }
        else if selectedDay == nil, !c.dayCard.isHidden { c.animateLayout { c.dayCard.isHidden = true } }

        // Totals.
        c.totals.tiles = totalsTiles(s)

        // Breakdowns.
        let maxRows = 8
        c.byProject.rows = s.byProject.prefix(maxRows).map {
            BarRow(label: projectName($0.name), sub: Self.sessions($0.sub), value: $0.value,
                   valueText: ActivityFmt.tokens($0.value), color: nil, id: $0.name, tip: ActivityFmt.shortPath($0.name))
        }
        c.byAccount.rows = s.byAccount.map {
            let info = accountInfo($0.name)
            return BarRow(label: info.name, sub: Self.sessions($0.sub), value: $0.value,
                          valueText: ActivityFmt.tokens($0.value), color: info.color, id: $0.name)
        }
        c.byModel.rows = s.byModel.map {
            let total = $0.tokens.total + $0.unsplit
            return BarRow(label: ActivityFmt.model($0.model), sub: "out \(ActivityFmt.tokens($0.tokens.output))", value: total,
                          valueText: ActivityFmt.tokens(total), color: nil, id: $0.model)
        }
        c.byWeek.columns = s.byWeek
        c.tools.rows = s.tools.prefix(10).map {
            let label = $0.name.hasPrefix("mcp__") ? String($0.name.dropFirst(5)) : $0.name
            return BarRow(label: label, sub: $0.name.hasPrefix("mcp__") ? "MCP" : nil, value: $0.value,
                          valueText: ActivityFmt.int($0.value), color: nil, id: nil)
        }
        var skillRows: [BarRow] = []
        for k in s.skills { skillRows.append(BarRow(label: k.name, sub: "skill", value: k.value, valueText: ActivityFmt.int(k.value), color: nil, id: nil)) }
        for p in s.plugins { skillRows.append(BarRow(label: p.name, sub: "plugin", value: p.value, valueText: ActivityFmt.int(p.value), color: nil, id: nil)) }
        skillRows.sort { $0.value > $1.value }
        // Claude Code's own all-time counters for names the transcripts in range don't mention.
        let seen = Set(skillRows.map(\.label))
        var counterRows: [BarRow] = []
        for k in s.skillCounters where !seen.contains(k.name) {
            counterRows.append(BarRow(label: k.name, sub: "skill · all time", value: k.value, valueText: ActivityFmt.int(k.value), color: nil, id: nil))
        }
        for p in s.pluginCounters where !seen.contains(p.name) && !p.name.hasSuffix("@builtin") {
            counterRows.append(BarRow(label: p.name, sub: "plugin · all time", value: p.value, valueText: ActivityFmt.int(p.value), color: nil, id: nil))
        }
        counterRows.sort { $0.value > $1.value }
        c.skills.rows = Array((skillRows.prefix(8) + counterRows.prefix(max(0, 10 - min(8, skillRows.count)))))
        c.mcp.rows = s.mcpServers.prefix(8).map {
            BarRow(label: $0.name, sub: nil, value: $0.value, valueText: ActivityFmt.int($0.value), color: nil, id: nil)
        }

        c.cost.set(total: s.costEstimate, byModel: s.costByModel.map { (ActivityFmt.model($0.name), Double($0.value) / 100) })

        // Project page.
        if projectPath != nil {
            c.sessionsByWeek.columns = s.byWeek.map { ActivityCount(name: $0.name, value: $0.sub) }
            c.files.rows = d.files.map {
                BarRow(label: ($0.path as NSString).lastPathComponent,
                       sub: "+\(ActivityFmt.int($0.added)) −\(ActivityFmt.int($0.removed))", value: $0.edits,
                       valueText: "\($0.edits) edit\($0.edits == 1 ? "" : "s")", color: nil, id: nil, tip: ActivityFmt.shortPath($0.path))
            }
            c.accountsUsed.rows = c.byAccount.rows
            c.projectSessions.title = "Sessions"
            c.projectSessions.accessory = d.sessions.count >= 40 ? "Latest 40" : "\(d.sessions.count)"
            c.projectSessions.showsDate = true
            c.projectSessions.sessions = d.sessions
        }
        root.needsLayout = true
        if let y = pendingScroll {
            pendingScroll = nil
            root.layoutSubtreeIfNeeded()
            root.scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            root.scroll.reflectScrolledClipView(root.scroll.contentView)
        }
        if log {
            let open = shownAt.map { String(format: ", page open %.0f ms", Date().timeIntervalSince($0) * 1000) } ?? ""
            activityLog(String(format: "activity page: queries %.1f ms%@", d.seconds * 1000, open))
            shownAt = nil
        }
    }

    private static func sessions(_ n: Int) -> String { "\(ActivityFmt.int(n)) session\(n == 1 ? "" : "s")" }

    /// The totals grid before any data: the final nine tiles with dashes, so nothing changes size when it lands.
    private func placeholderTiles() -> [StatTile.Model] {
        totalsTiles(ActivitySummary()).map {
            var t = $0
            t.value = "–"
            t.sub = nil
            t.valueColor = nil
            t.parts = t.parts?.map { ($0.0, "–") }
            return t
        }
    }

    private func totalsTiles(_ s: ActivitySummary) -> [StatTile.Model] {
        var tiles: [StatTile.Model] = []
        tiles.append(.init(label: "Tokens", value: ActivityFmt.tokens(s.totalTokens), sub: nil, span: 2, parts: [
            ("Input", ActivityFmt.tokens(s.tokens.input)), ("Output", ActivityFmt.tokens(s.tokens.output)),
            ("Cache read", ActivityFmt.tokens(s.tokens.cacheRead)), ("Cache write", ActivityFmt.tokens(s.tokens.cacheWrite)),
        ]))
        tiles.append(.init(label: "Sessions", value: ActivityFmt.int(s.sessions), sub: "\(s.activeDays) active days"))
        tiles.append(.init(label: "Messages", value: ActivityFmt.int(s.messages), sub: "\(ActivityFmt.int(s.prompts)) prompts"))
        tiles.append(.init(label: "Active hours", value: ActivityFmt.hours(minutes: s.activeMinutes), sub: "5-minute blocks with activity"))
        tiles.append(.init(label: "Current streak", value: "\(s.currentStreak) day\(s.currentStreak == 1 ? "" : "s")", sub: "Consecutive days to today"))
        tiles.append(.init(label: "Longest streak", value: "\(s.longestStreak) day\(s.longestStreak == 1 ? "" : "s")", sub: "In this range"))
        tiles.append(.init(label: "Lines changed", value: "+" + ActivityFmt.int(s.linesAdded), sub: "−" + ActivityFmt.int(s.linesRemoved) + " removed",
                           valueColor: DT.ok))
        tiles.append(.init(label: "Subagents launched", value: ActivityFmt.int(s.subagents), sub: "\(ActivityFmt.int(s.toolCalls)) tool calls"))
        if projectPath == nil {
            let n = s.byProject.filter { !$0.name.isEmpty }.count
            tiles.append(.init(label: "Projects", value: ActivityFmt.int(n), sub: "With activity in this range"))
        } else {
            tiles.append(.init(label: "Accounts used", value: ActivityFmt.int(s.byAccount.count), sub: "In this project"))
        }
        return tiles
    }
}

// MARK: - Root, header, content

@MainActor
private final class ActivityRootView: PageRoot {
    let header = ActivityHeader()
    let scroll = NSScrollView()
    let content = ActivityContent()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 1040, height: 720))
        addSubview(header)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        MScroll.install(scroll)
        scroll.borderType = .noBorder
        scroll.documentView = content
        header.edge.track(scroll)
        content.wantsLayer = true
        content.layoutNow = { [weak self] in
            self?.needsLayout = true
            self?.layoutSubtreeIfNeeded()
        }
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let hh = header.preferredHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: hh)
        scroll.frame = NSRect(x: 0, y: hh, width: bounds.width, height: max(0, bounds.height - hh))
        let w = scroll.contentSize.width
        let h = content.relayout(width: w)
        content.frame = NSRect(x: 0, y: 0, width: w, height: max(h, scroll.contentSize.height))
    }

    func scrollToTop() {
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

/// The page content's sides: the sheet margin on both sides. `scrolled`: `width` is the scroll view's clip,
/// which already stops short of the knob (MScroll.reserve), so the right margin counts that band and the
/// cards end level with the header's right edge.
@MainActor
private func contentInsets(_ width: CGFloat, scrolled: Bool = false) -> (x: CGFloat, w: CGFloat) {
    (DT.Space.s24, max(200, width - DT.Space.s24 - (scrolled ? MScroll.innerTrailing(DT.Space.s24) : DT.Space.s24)))
}

/// Filters on one line (account, project, model, range) with the index status on the right; on a project
/// page a back button and the project's name above them. A hairline under it only while the page is
/// scrolled under it (MScrollEdge, DESIGN.md §3b).
@MainActor
private final class ActivityHeader: NSView {
    let back = MButton("All activity", style: .ghost, symbol: "chevron.left")
    let accountSelect = MSelect(["All accounts"])
    let projectButton = MButton("All projects")
    let modelSelect = MSelect(["All models"])
    let rangeSelect = MSelect(RangeChoice.allCases.map(\.title), selected: RangeChoice.year.rawValue)
    private let statusLabel = label("", DT.tabular(.footnote), DT.muted)
    private let titleLabel = label("", DT.font(.headline, .semibold), DT.text)
    private let pathLabel = label("", DT.font(.footnote), DT.muted)
    let edge = MScrollEdge()
    typealias RangeChoice = ActivityPage.RangeChoice

    var status = "" { didSet { statusLabel.stringValue = status; needsLayout = true } }
    var projectDisplayName: String? { didSet { titleLabel.stringValue = projectDisplayName ?? "" } }
    var projectTitle: String? {
        didSet {
            let on = projectTitle != nil
            for v in [back, titleLabel, pathLabel] as [NSView] { v.isHidden = !on }
            pathLabel.stringValue = projectTitle.map(ActivityFmt.shortPath) ?? ""
            needsLayout = true
        }
    }
    var preferredHeight: CGFloat {
        DT.Space.s16 * 2 + DT.Size.control + (projectTitle == nil ? 0 : DT.Size.control + DT.Space.s8)
    }

    init() {
        super.init(frame: .zero)
        projectButton.trailingSymbol = "chevron.down"
        projectButton.alignment = .left
        projectButton.accessibilityRoleValue = .popUpButton
        for v in [back, titleLabel, pathLabel, accountSelect, projectButton, modelSelect, rangeSelect, statusLabel, edge] as [NSView] {
            addSubview(v)
        }
        for v in [back, titleLabel, pathLabel] as [NSView] { v.isHidden = true }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let (x0, w) = contentInsets(bounds.width)
        let h = DT.Size.control
        var y = DT.Space.s16
        if projectTitle != nil {
            let bw = back.intrinsicContentSize.width
            back.frame = NSRect(x: x0 - DT.Space.s12 + DT.Space.s4, y: y, width: bw, height: h)
            var x = back.frame.maxX + DT.Space.s8
            let tw = min(titleLabel.intrinsicContentSize.width, w / 2)
            titleLabel.frame = NSRect(x: x, y: y + (h - titleLabel.intrinsicContentSize.height) / 2, width: tw, height: titleLabel.intrinsicContentSize.height)
            x += tw + DT.Space.s8
            pathLabel.frame = NSRect(x: x, y: y + (h - pathLabel.intrinsicContentSize.height) / 2, width: max(0, x0 + w - x),
                                     height: pathLabel.intrinsicContentSize.height)
            y += h + DT.Space.s8
        }
        var x = x0
        for v in [accountSelect, projectButton, modelSelect, rangeSelect] as [NSView] where !v.isHidden {
            let cw = min(v.intrinsicContentSize.width, DT.Size.row * 7)
            v.frame = NSRect(x: x, y: y, width: cw, height: h)
            x += cw + DT.Space.s8
        }
        let sw = min(ceil(statusLabel.intrinsicContentSize.width) + DT.Space.s4, max(0, x0 + w - x))
        let sh = statusLabel.intrinsicContentSize.height
        statusLabel.frame = NSRect(x: x0 + w - sw, y: y + (h - sh) / 2, width: sw, height: sh)
        edge.frame = NSRect(x: 0, y: bounds.height - DT.Space.hairline, width: bounds.width, height: DT.Space.hairline)
    }
}

@MainActor
private final class ActivityContent: NSView {
    enum Mode { case overview, project }
    var mode: Mode = .overview { didSet { animateLayout { applyMode() } } }
    /// Set by the page root: lays the whole page out now (the cards are placed by frame in its layout pass).
    var layoutNow: (() -> Void)?

    /// Runs a change that shows or hides cards and lets the ones below slide into place, the new ones fade in
    /// (MMotion.list). Does nothing extra before the page is on screen.
    func animateLayout(_ change: () -> Void) {
        MMotion.list(in: self) {
            change()
            needsLayout = true
            layoutNow?()
        }
    }

    let heatmapCard = HeatmapCard()
    let dayCard = SessionsCard(title: "")
    let totals = TotalsCard()
    let byProject = BarsCard(title: "Tokens by project")
    let byAccount = BarsCard(title: "Tokens by account")
    let byModel = BarsCard(title: "Tokens by model")
    let byWeek = ColumnsCard(title: "Tokens by week", format: ActivityFmt.tokens)
    let tools = BarsCard(title: "Most-used tools")
    let skills = BarsCard(title: "Skills and plugins")
    let mcp = BarsCard(title: "MCP servers")
    let cost = CostCard()
    // The project page's cards are built the first time a project is opened, not with the overview.
    lazy var sessionsByWeek: ColumnsCard = adopt(ColumnsCard(title: "Sessions by week", format: ActivityFmt.int))
    lazy var files: BarsCard = {
        let card = adopt(BarsCard(title: "Most-edited files"))
        card.emptyText = "No edits recorded"
        return card
    }()
    lazy var accountsUsed: BarsCard = adopt(BarsCard(title: "Accounts used"))
    lazy var projectSessions: SessionsCard = {
        let card = adopt(SessionsCard(title: "Sessions"))
        wireProjectSessions?(card)
        return card
    }()
    var wireProjectSessions: ((SessionsCard) -> Void)?

    private func adopt<T: ACard>(_ card: T) -> T {
        card.isHidden = true
        addSubview(card)
        return card
    }

    private var rows: [[ACard]] = []
    private var skeletonWork: DispatchWorkItem?

    /// Every card, including the project page's once they exist.
    private var cards: [ACard] { subviews.compactMap { $0 as? ACard } }

    /// Cards whose first data hasn't arrived keep their final footprint and show nothing; if it takes longer
    /// than `delay`, they show quiet rows. Called on every reload; a no-op once everything visible is loaded.
    func armSkeleton(after delay: TimeInterval) {
        guard skeletonWork == nil, cards.contains(where: { !$0.isHidden && !$0.isLoaded }) else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.skeletonWork = nil
                self.cards.forEach { $0.setSkeleton(!$0.isLoaded) }
            }
        }
        skeletonWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The first result is in: the overview cards (and the project page's, when it is open) are real now.
    func markLoaded(project: Bool) {
        skeletonWork?.cancel()
        skeletonWork = nil
        var shown: [ACard] = [heatmapCard, totals, byProject, byAccount, byModel, byWeek, tools, skills, mcp, cost]
        if project { shown += [sessionsByWeek, files, accountsUsed, projectSessions] }
        for c in shown { c.isLoaded = true }
        cards.forEach { $0.setSkeleton(false) }
    }

    init() {
        super.init(frame: .zero)
        let all: [ACard] = [heatmapCard, dayCard, totals, byProject, byAccount, byModel, byWeek, tools, skills, mcp, cost]
        for c in all { addSubview(c) }
        dayCard.isHidden = true
        dayCard.closable = true
        byProject.reservedRows = 5
        byAccount.reservedRows = 3
        byModel.reservedRows = 3
        tools.reservedRows = 5
        skills.reservedRows = 4
        mcp.reservedRows = 2
        byProject.emptyText = "No projects in this range"
        skills.emptyText = "No skills or plugins used"
        mcp.emptyText = "No MCP tools used"
        applyMode()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func applyMode() {
        switch mode {
        case .overview:
            rows = [[heatmapCard], [dayCard], [totals], [byProject, byAccount], [byModel, cost], [byWeek], [tools, skills], [mcp]]
        case .project:
            rows = [[heatmapCard], [dayCard], [totals], [byWeek, sessionsByWeek], [files, accountsUsed], [byModel, tools],
                    [projectSessions]]
        }
        let shown = Set(rows.flatMap { $0 }.map(ObjectIdentifier.init))
        for case let c as ACard in subviews where c !== dayCard { c.isHidden = !shown.contains(ObjectIdentifier(c)) }
        needsLayout = true
        superview?.superview?.superview?.needsLayout = true
    }

    /// Lays the cards out for a width; returns the content height.
    func relayout(width: CGFloat) -> CGFloat {
        let (x0, w) = contentInsets(width, scrolled: true)
        let gap = DT.Space.s16
        var y = DT.Space.s24
        for row in rows {
            let cards = row.filter { !$0.isHidden }
            guard !cards.isEmpty else { continue }
            if cards.count == 1 || w < ACard.twoColumnMin {
                for c in cards {
                    let h = c.height(for: w)
                    c.frame = NSRect(x: x0, y: y, width: w, height: h)
                    y += h + gap
                }
            } else {
                let cw = floor((w - gap) / 2)
                let h = cards.map { $0.height(for: cw) }.max() ?? 0
                for (i, c) in cards.enumerated() {
                    c.frame = NSRect(x: x0 + CGFloat(i) * (cw + gap), y: y, width: i == cards.count - 1 ? w - cw - gap : cw, height: h)
                }
                y += h + gap
            }
        }
        return y - gap + DT.Space.s24
    }
}

/// Right-aligned header accessories: views laid out right to left, 8 apart.
private final class CardAccessory: NSView {
    var views: [NSView] { didSet { oldValue.forEach { $0.removeFromSuperview() }; views.forEach(addSubview); invalidateIntrinsicContentSize(); needsLayout = true } }
    init(_ views: [NSView]) {
        self.views = views
        super.init(frame: .zero)
        views.forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    private var visible: [NSView] { views.filter { !$0.isHidden } }
    /// Text gets 4 pt of room so it is never truncated; controls keep their own width, so their edge is the edge.
    private static func slack(_ v: NSView) -> CGFloat { v is NSTextField ? DT.Space.s4 : 0 }
    override var intrinsicContentSize: NSSize {
        let v = visible
        let w = v.reduce(0) { $0 + ceil($1.intrinsicContentSize.width) + Self.slack($1) } + DT.Space.s8 * CGFloat(max(0, v.count - 1))
        return NSSize(width: w, height: v.map(\.intrinsicContentSize.height).max() ?? 0)
    }
    override func layout() {
        super.layout()
        var x = bounds.width
        for v in visible.reversed() {
            let s = v.intrinsicContentSize
            let sw = ceil(s.width) + Self.slack(v)
            v.frame = NSRect(x: x - sw, y: ((bounds.height - s.height) / 2).rounded(), width: sw, height: s.height)
            x -= sw + DT.Space.s8
        }
    }
}

// MARK: - Cards

/// A card (MCard) with a section header and an optional accessory (text, plus controls). Rows sit in a
/// list inset 8 from the card's edges; charts and text 16.
@MainActor
private class ACard: MCard {
    static let twoColumnMin: CGFloat = 720
    static let bodyTop = DT.Space.s8 + DT.Size.sectionHeader + DT.Space.s4
    let header: MSectionHeader
    /// False until the card's first data arrives: it holds its final footprint and draws no false empty state.
    var isLoaded = false { didSet { if isLoaded != oldValue { needsLayout = true; superview?.needsLayout = true } } }
    /// Shows or hides the quiet loading rows (only ever on after the loading delay).
    func setSkeleton(_ on: Bool) {}

    /// Fades a loading skeleton in or out where it is (it never just cuts to the content).
    func showSkeleton(_ v: NSView, _ on: Bool) {
        if on {
            if v.isHidden {
                v.isHidden = false
                MMotion.appear(v)
            } else if v.layer?.animation(forKey: "mochi.opacity") != nil {
                MMotion.appear(v)   // it was fading out: back from where it is
            }
        } else if !v.isHidden {
            MMotion.disappear(v) { v.isHidden = true }
        }
    }

    func hideSkeletonWhenLoaded(_ v: NSView) { if isLoaded { showSkeleton(v, false) } }
    private let accessoryLabel = label("", ActivityFmt.tabular(DT.font(.footnote)), DT.muted)
    private let accessoryBox: CardAccessory
    var title: String { didSet { header.title = title; header.isHidden = title.isEmpty } }
    var accessory: String? {
        didSet {
            accessoryLabel.stringValue = accessory ?? ""
            accessoryLabel.isHidden = accessory?.isEmpty ?? true
            accessoryBox.invalidateIntrinsicContentSize()
            header.needsLayout = true
            header.needsDisplay = true
        }
    }
    /// Controls after the accessory text (a segmented control, a close button).
    var controls: [NSView] = [] { didSet { accessoryBox.views = [accessoryLabel] + controls; header.needsLayout = true } }

    init(title: String) {
        self.title = title
        header = MSectionHeader(title)
        accessoryBox = CardAccessory([accessoryLabel])
        super.init(fill: DT.panel, border: DT.line)
        accessoryLabel.isHidden = true
        header.accessory = accessoryBox
        // Title and accessory both sit on the card's 16 pt padding (review r3 P3-14).
        header.accessoryInset = DT.Space.s8
        header.isHidden = title.isEmpty
        addSubview(header)
    }

    required init?(coder: NSCoder) { fatalError() }

    func height(for width: CGFloat) -> CGFloat { DT.Size.row * 4 }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: DT.Space.s8, y: DT.Space.s8, width: bounds.width - DT.Space.s16, height: DT.Size.sectionHeader)
        layoutBody()
    }

    func layoutBody() {}
}

/// The heatmap with a metric switch.
@MainActor
private final class HeatmapCard: ACard {
    let heatmap = HeatmapView()
    var onMetric: ((HeatmapView.Metric) -> Void)?
    private let segmented = MSegmented(["Tokens", "Sessions", "Messages"])

    init() {
        super.init(title: "Daily activity")
        addSubview(heatmap)
        segmented.onChange = { [weak self] i in if let m = HeatmapView.Metric(rawValue: i) { self?.onMetric?(m) } }
        controls = [segmented]
    }

    required init?(coder: NSCoder) { fatalError() }

    override func height(for width: CGFloat) -> CGFloat {
        Self.bodyTop + DT.Space.s8 + heatmap.height(for: width - DT.Space.s16 * 2) + DT.Space.s16
    }

    override func layoutBody() {
        let w = bounds.width - DT.Space.s16 * 2
        heatmap.frame = NSRect(x: DT.Space.s16, y: Self.bodyTop + DT.Space.s8, width: w, height: heatmap.height(for: w))
        segmented.selectedIndex = heatmap.metric.rawValue
    }
}

private struct BarRow {
    var label: String
    var sub: String?
    var value: Int
    var valueText: String
    var color: NSColor?
    var id: String?
    var tip: String? = nil
}

/// One breakdown: an MRow (label, sub label, value) with an MProgressBar under it.
@MainActor
private final class BarRowView: NSView {
    static let height = DT.Size.row + DT.Size.progress + DT.Space.s4
    let row: MRow
    let bar: MProgressBar

    init(_ r: BarRow, fraction: Double, action: (() -> Void)?) {
        row = MRow(r.label, subtitle: r.sub, detail: r.valueText, leading: r.color.map { MRow.Leading.view(MStatusDot(.color($0))) } ?? MRow.Leading.none, action: action)
        row.titleWeight = .medium
        row.toolTip = r.tip
        bar = MProgressBar(fraction, tone: r.color.map { MProgressBar.Tone.color($0) } ?? MProgressBar.Tone.accent)
        super.init(frame: .zero)
        addSubview(row)
        addSubview(bar)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        row.frame = NSRect(x: 0, y: 0, width: bounds.width, height: DT.Size.row)
        bar.frame = NSRect(x: DT.Space.s8, y: DT.Size.row - DT.Space.s4, width: bounds.width - DT.Space.s16, height: DT.Size.progress)
    }
}

/// Horizontal bars: label, sub label and value on a row, a thin bar under each.
@MainActor
private final class BarsCard: ACard {
    var rows: [BarRow] = [] { didSet { rebuild() } }
    var onClick: ((BarRow) -> Void)? { didSet { rebuild() } }
    var emptyText = "Nothing yet" { didSet { rebuild() } }
    /// Rows held while the first data is in flight (a typical result, so a late arrival moves little).
    var reservedRows = 4
    private var views: [NSView] = []
    private let skeleton = MListSkeleton()

    override init(title: String) {
        super.init(title: title)
        skeleton.wantsLayer = true
        skeleton.isHidden = true
        addSubview(skeleton)
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setSkeleton(_ on: Bool) { showSkeleton(skeleton, on && !isLoaded) }

    /// The row labels last built: a reload with the same rows swaps them without a fade (a streaming refresh);
    /// a different set, or the first real rows replacing the skeleton, fades.
    private var builtKeys: [String]?

    private func rebuild() {
        let keys: [String]? = isLoaded ? (rows.isEmpty ? [emptyText] : rows.map { $0.label + "\u{1}" + $0.valueText }) : nil
        if keys != builtKeys {
            builtKeys = keys
            MMotion.list(in: self) { build() }
        } else {
            build()
        }
        hideSkeletonWhenLoaded(skeleton)
    }

    private func build() {
        views.forEach { $0.removeFromSuperview() }
        if !isLoaded {
            views = []
        } else if rows.isEmpty {
            let r = MRow(emptyText)
            r.isDimmed = true
            views = [r]
        } else {
            let maxV = Double(max(1, rows.map(\.value).max() ?? 1))
            views = rows.map { r in
                let action: (() -> Void)? = onClick.map { f in { f(r) } }
                return BarRowView(r, fraction: Double(r.value) / maxV, action: action)
            }
        }
        views.forEach(addSubview)
        needsLayout = true
        superview?.needsLayout = true
    }

    override func height(for width: CGFloat) -> CGFloat {
        let body = !isLoaded ? CGFloat(reservedRows) * BarRowView.height
            : rows.isEmpty ? DT.Size.row : CGFloat(rows.count) * BarRowView.height
        return Self.bodyTop + body + DT.Space.s8
    }

    override func layoutBody() {
        if !isLoaded {
            skeleton.frame = NSRect(x: DT.Space.s8, y: Self.bodyTop, width: bounds.width - DT.Space.s16,
                                    height: CGFloat(reservedRows) * BarRowView.height)
            return
        }
        var y = Self.bodyTop
        for v in views {
            let h = v is BarRowView ? BarRowView.height : DT.Size.row
            v.frame = NSRect(x: DT.Space.s8, y: y, width: bounds.width - DT.Space.s16, height: h)
            y += h
        }
    }
}

/// Vertical bars per week, month labels under them; hovering a bar shows the week's value in the header.
@MainActor
private final class ColumnsCard: ACard {
    var columns: [ActivityCount] = [] { didSet { chart.columns = columns } }
    override var isLoaded: Bool { didSet { chart.isLoaded = isLoaded } }
    private let chart: ColumnsChart

    init(title: String, format: @escaping (Int) -> String) {
        chart = ColumnsChart(format: format)
        super.init(title: title)
        addSubview(chart)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func height(for width: CGFloat) -> CGFloat { Self.bodyTop + ColumnsChart.height + DT.Space.s16 }

    override func layoutBody() {
        chart.frame = NSRect(x: DT.Space.s16, y: Self.bodyTop, width: bounds.width - DT.Space.s16 * 2, height: ColumnsChart.height)
    }
}

/// The chart inside ColumnsCard: data marks (2 pt corners) in the heat scale, caption axis labels.
@MainActor
private final class ColumnsChart: NSView, NSViewToolTipOwner {
    static let chartHeight = DT.Size.row * 4
    static let height = chartHeight + DT.Space.s24
    var columns: [ActivityCount] = [] { didSet { needsDisplay = true; needsLayout = true } }
    /// Until the first data arrives the chart draws only its frame, not "Nothing in this range".
    var isLoaded = false { didSet { needsDisplay = true } }
    private let format: (Int) -> String

    init(format: @escaping (Int) -> String) {
        self.format = format
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func barRects() -> [NSRect] {
        guard !columns.isEmpty else { return [] }
        let w = bounds.width
        let n = CGFloat(columns.count)
        let gap = n > 40 ? DT.Radius.mark : DT.Space.s4
        let bw = max(DT.Radius.mark, min(DT.Space.s32, (w - gap * (n - 1)) / n))
        let maxV = CGFloat(max(1, columns.map(\.value).max() ?? 1))
        let base = Self.chartHeight
        return columns.enumerated().map { i, c in
            let h = c.value > 0 ? max(DT.Radius.mark, Self.chartHeight * CGFloat(c.value) / maxV) : 0
            return NSRect(x: CGFloat(i) * (bw + gap), y: base - h, width: bw, height: h)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let base = Self.chartHeight
        guard !columns.isEmpty else {
            guard isLoaded else {
                DT.line.setFill()   // design-lint:allow chart grid (data marks in a card)
                NSRect(x: 0, y: base, width: bounds.width, height: DT.Space.hairline).fill()
                NSRect(x: 0, y: 0, width: bounds.width, height: DT.Space.hairline).fill()
                return
            }
            MDraw.text("Nothing in this range", in: NSRect(x: 0, y: 0, width: bounds.width, height: DT.Size.row), font: DT.font(.body), color: DT.muted)
            return
        }
        let small = ActivityFmt.tabular(DT.font(.caption))
        // Grid: top value and the baseline.
        let maxV = columns.map(\.value).max() ?? 0
        DT.line.setFill()   // design-lint:allow chart grid (data marks in a card)
        NSRect(x: 0, y: base, width: bounds.width, height: DT.Space.hairline).fill()
        NSRect(x: 0, y: 0, width: bounds.width, height: DT.Space.hairline).fill()
        MDraw.text(format(maxV), in: NSRect(x: 0, y: DT.Space.s4, width: bounds.width, height: DT.Space.s12), font: small, color: DT.muted)
        let rects = barRects()
        for (i, r) in rects.enumerated() {
            MDraw.shape(r, radius: min(DT.Radius.mark, r.width / 2), fill: DT.heat[4])
        }
        // Month labels on the first week of each month.
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM")
        var lastX = -CGFloat.greatestFiniteMagnitude
        var lastMonth = -1
        for (i, c) in columns.enumerated() {
            guard let d = ActivityIndex.date(ofDay: c.name) else { continue }
            let m = Calendar.current.component(.month, from: d)
            guard m != lastMonth else { continue }
            lastMonth = m
            let x = rects[i].minX
            guard x - lastX > DT.Space.s32 else { continue }
            MDraw.text(f.string(from: d), in: NSRect(x: x, y: base + DT.Space.s4, width: DT.Space.s32 * 2, height: DT.Space.s16), font: small, color: DT.muted)
            lastX = x
        }
    }

    // The bars are a data readout, not controls: they stay still under the pointer (§3, hover means clickable) and
    // give their value as a tooltip, one per bar's column.
    override func layout() {
        super.layout()
        removeAllToolTips()
        for (i, r) in barRects().enumerated() {
            addToolTip(NSRect(x: r.minX - DT.Space.s4 / 2, y: 0, width: r.width + DT.Space.s4, height: Self.chartHeight + DT.Space.s4),
                       owner: self, userData: UnsafeMutableRawPointer(bitPattern: i + 1))
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let data else { return "" }
        let i = Int(bitPattern: data) - 1
        guard columns.indices.contains(i), let d = ActivityIndex.date(ofDay: columns[i].name) else { return "" }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM d")
        return "Week of \(f.string(from: d)): \(format(columns[i].value))"
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

/// One total as a stat tile (MCard): footnote label, a title-size tabular number, a caption under it.
/// The tokens tile shows input / output / cache in a 2×2 grid beside the total.
@MainActor
private final class StatTile: MCard {
    struct Model {
        var label: String
        var value: String
        var sub: String?
        var valueColor: NSColor? = nil
        var span = 1
        var parts: [(String, String)]? = nil
    }

    static let height = DT.Size.row * 3
    var model: Model { didSet { needsDisplay = true } }

    init(_ model: Model) {
        self.model = model
        super.init(fill: DT.panel, border: DT.line)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let p = DT.Space.s16
        let r = bounds
        let line = DT.Space.s16
        let captionW = MDraw.text(model.label, in: NSRect(x: p, y: p - DT.Space.s4, width: r.width - p * 2, height: line), font: DT.font(.footnote), color: DT.muted)
        let big = ActivityFmt.tabular(DT.font(.title, .semibold))
        let vw = MDraw.text(model.value, in: NSRect(x: p, y: p + line - DT.Space.s4, width: r.width - p * 2, height: DT.Size.control),
                            font: big, color: model.valueColor ?? DT.text)
        let subY = r.height - p - line + DT.Space.s4
        if let parts = model.parts {
            let la = DT.font(.footnote), va = ActivityFmt.tabular(DT.font(.body, .medium))
            let x0 = p + max(vw, captionW) + DT.Space.s32   // clear of the caption too, when the total is short (SW-11)
            let cw = (r.width - p - x0) / 2
            let labelW = parts.map { MDraw.size($0.0, la).width }.max() ?? 0
            if cw > labelW + DT.Space.s32 * 2 {
                for (i, (name, value)) in parts.enumerated() {
                    let x = x0 + CGFloat(i % 2) * cw
                    let y = p + CGFloat(i / 2) * (DT.Space.s24 + DT.Space.s4)
                    MDraw.text(name, in: NSRect(x: x, y: y, width: labelW, height: DT.Space.s24), font: la, color: DT.muted)
                    MDraw.text(value, in: NSRect(x: x + labelW + DT.Space.s8, y: y, width: cw - labelW - DT.Space.s8, height: DT.Space.s24),
                               font: va, color: DT.textSecondary)
                }
            } else {
                let text = parts.map { "\($0.0.lowercased()) \($0.1)" }.joined(separator: " · ")
                MDraw.text(text, in: NSRect(x: p, y: subY, width: r.width - p * 2, height: line), font: ActivityFmt.tabular(DT.font(.caption)), color: DT.muted)
            }
        } else if let sub = model.sub {
            MDraw.text(sub, in: NSRect(x: p, y: subY, width: r.width - p * 2, height: line), font: ActivityFmt.tabular(DT.font(.caption)), color: DT.muted)
        }
    }
}

/// The big numbers: a grid of stat tiles (the container itself has no card).
@MainActor
private final class TotalsCard: ACard {
    var tiles: [StatTile.Model] = [] { didSet { rebuild() } }
    private var views: [StatTile] = []
    private let gap = DT.Space.s16
    private static let tileMin: CGFloat = 188

    init() {
        super.init(title: "")
        fill = .clear
        border = nil
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Same tile count (the usual case, and always placeholder → real): update the tiles in place.
    private func rebuild() {
        if views.count == tiles.count {
            for (v, m) in zip(views, tiles) {
                // A tile that reads differently (a dash → its number, a changed count) crossfades; one that doesn't is left alone.
                if v.model.value != m.value || v.model.sub != m.sub { MMotion.crossfade(v) }
                v.model = m
            }
        } else {
            views.forEach { $0.removeFromSuperview() }
            views = tiles.map { StatTile($0) }
            views.forEach(addSubview)
        }
        needsLayout = true
    }

    private func columns(_ width: CGFloat) -> Int { max(2, min(5, Int((width + gap) / (Self.tileMin + gap)))) }

    private func frames(_ width: CGFloat) -> [NSRect] {
        let cols = columns(width)
        let cw = (width - gap * CGFloat(cols - 1)) / CGFloat(cols)
        let th = StatTile.height
        // Pack tiles into rows by span, then widen the tiles of a short last row to fill it, so the grid never
        // ends with an orphan row and empty cells (review r3 P3-15).
        var rows: [[(index: Int, span: Int)]] = [[]]
        var used = 0
        for (i, t) in tiles.enumerated() {
            let span = min(t.span, cols)
            if used + span > cols { rows.append([]); used = 0 }
            rows[rows.count - 1].append((i, span))
            used += span
        }
        if var last = rows.last, !last.isEmpty, rows.count > 1 {
            var extra = cols - last.reduce(0) { $0 + $1.span }, k = 0
            while extra > 0 { last[k % last.count].span += 1; extra -= 1; k += 1 }
            rows[rows.count - 1] = last
        }
        var out = [NSRect](repeating: .zero, count: tiles.count)
        for (r, row) in rows.enumerated() {
            var col = 0
            for (i, span) in row {
                out[i] = NSRect(x: CGFloat(col) * (cw + gap), y: CGFloat(r) * (th + gap), width: cw * CGFloat(span) + gap * CGFloat(span - 1), height: th).integral
                col += span
            }
        }
        return out
    }

    override func height(for width: CGFloat) -> CGFloat { frames(width).map(\.maxY).max() ?? StatTile.height }

    override func layoutBody() {
        for (v, f) in zip(views, frames(bounds.width)) { v.frame = f }
    }
}

/// API-equivalent cost estimate.
@MainActor
private final class CostCard: ACard {
    private let total = label("", ActivityFmt.tabular(DT.font(.title, .semibold)), DT.text)
    private let note = label("Estimate: subscriptions aren't billed per token", DT.font(.footnote, .medium), DT.accent)
    private let footer = label("At API list prices per million tokens; rates are editable placeholders.", DT.font(.caption), DT.muted)
    private var rows: [MRow] = []

    init() {
        super.init(title: "API-equivalent cost")
        for v in [total, note, footer] { addSubview(v) }
        total.wantsLayer = true   // so a changed figure can crossfade
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(total value: Double, byModel: [(String, Double)]) {
        let text = ActivityFmt.usd(value)
        if total.stringValue != text {
            MMotion.crossfade(total)
            total.stringValue = text
        }
        rows.forEach { $0.removeFromSuperview() }
        rows = byModel.prefix(5).map { MRow($0.0, detail: ActivityFmt.usd($0.1)) }
        rows.forEach(addSubview)
        needsLayout = true
        superview?.needsLayout = true
    }

    /// Model rows held until the first data arrives (typically two or three models).
    private static let reservedRows = 3

    override func height(for width: CGFloat) -> CGFloat {
        let n = isLoaded ? rows.count : Self.reservedRows
        return Self.bodyTop + DT.Size.control + DT.Space.s24 + CGFloat(n) * DT.Size.row + DT.Space.s24 + DT.Space.s8
    }

    override func layoutBody() {
        let p = DT.Space.s16, w = bounds.width - p * 2
        var y = Self.bodyTop
        total.frame = NSRect(x: p, y: y, width: w, height: DT.Size.control)
        y += DT.Size.control
        note.frame = NSRect(x: p, y: y + DT.Space.s4, width: w, height: DT.Space.s16)
        y += DT.Space.s24
        for r in rows {
            r.frame = NSRect(x: DT.Space.s8, y: y, width: bounds.width - DT.Space.s16, height: DT.Size.row)
            y += DT.Size.row
        }
        if !isLoaded { y += CGFloat(Self.reservedRows) * DT.Size.row }
        footer.frame = NSRect(x: p, y: y + DT.Space.s4, width: w, height: DT.Space.s16)
    }
}

/// A list of sessions, each with Resume (a day's sessions, or a project's). Record rows (48 pt).
@MainActor
private final class SessionsCard: ACard {
    var sessions: [ActivitySession] = [] { didSet { rebuild() } }
    var account: ((String) -> (name: String, color: NSColor))?
    var projectName: ((String) -> String)?
    var onResume: ((ActivitySession) -> Void)?
    var onClose: (() -> Void)?
    var closable = false {
        didSet {
            controls = closable ? [MIconButton("xmark", label: "Close", size: .row) { [weak self] in self?.onClose?() }] : []
        }
    }
    var showsDate = false
    /// Rows held while the first data is in flight.
    var reservedRows = 3
    private var rows: [MRow] = []
    private let skeleton = MListSkeleton()

    override init(title: String) {
        super.init(title: title)
        skeleton.wantsLayer = true
        skeleton.isHidden = true
        addSubview(skeleton)
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setSkeleton(_ on: Bool) { showSkeleton(skeleton, on && !isLoaded) }

    private var builtIds: [String]?

    /// A different set of sessions (another day, the first real rows) fades its rows in and the old ones out;
    /// the same sessions on a reload swap silently.
    private func rebuild() {
        let ids: [String]? = isLoaded ? sessions.map(\.sessionId) : nil
        if ids != builtIds {
            builtIds = ids
            MMotion.list(in: self) { build() }
        } else {
            build()
        }
        hideSkeletonWhenLoaded(skeleton)
    }

    private func build() {
        rows.forEach { $0.removeFromSuperview() }
        guard isLoaded else { rows = []; return }
        guard !sessions.isEmpty else {
            let r = MRow("No sessions")
            r.isDimmed = true
            rows = [r]
            addSubview(r)
            needsLayout = true
            superview?.needsLayout = true
            return
        }
        let tf = DateFormatter()
        tf.setLocalizedDateFormatFromTemplate(showsDate ? "MMM d j:mm" : "j:mm")
        let sameDay = DateFormatter()
        sameDay.setLocalizedDateFormatFromTemplate("j:mm")
        rows = sessions.map { s in
            let info: (name: String, color: NSColor) = account?(s.account) ?? ("", DT.muted)
            let project = (projectName?(s.project) ?? ActivityFmt.project(s.project)) + (info.name.isEmpty ? "" : "  ·  " + info.name)
            let meta = "\(tf.string(from: s.start))–\(sameDay.string(from: s.end)) · \(ActivityFmt.tokens(s.tokens)) tokens · \(s.messages) msgs"
            let r = MRow(project, subtitle: s.title ?? s.firstPrompt ?? "No prompt recorded", detail: meta,
                         leading: .view(MStatusDot(.color(info.color))))
            r.style = .double
            r.titleWeight = .medium
            r.toolTip = s.firstPrompt
            r.accessories = [MButton("Resume") { [weak self] in self?.onResume?(s) }]
            return r
        }
        rows.forEach(addSubview)
        needsLayout = true
        superview?.needsLayout = true
    }

    override func height(for width: CGFloat) -> CGFloat {
        let body = !isLoaded ? CGFloat(reservedRows) * MRow.doubleHeight
            : sessions.isEmpty ? DT.Size.row : CGFloat(sessions.count) * MRow.doubleHeight
        return Self.bodyTop + body + DT.Space.s8
    }

    override func layoutBody() {
        if !isLoaded {
            skeleton.frame = NSRect(x: DT.Space.s8, y: Self.bodyTop, width: bounds.width - DT.Space.s16,
                                    height: CGFloat(reservedRows) * MRow.doubleHeight)
            return
        }
        var y = Self.bodyTop
        for r in rows {
            let h = r.style == .double ? MRow.doubleHeight : DT.Size.row
            r.frame = NSRect(x: DT.Space.s8, y: y, width: bounds.width - DT.Space.s16, height: h)
            y += h
        }
    }
}

/// The project filter: a search field over a scrolling list of projects (most recent first).
@MainActor
private final class ProjectPicker: NSView {
    static let width: CGFloat = DT.Size.row * 10
    private static let visibleRows = 10
    var onPick: ((String?) -> Void)?
    private let search = MSearchField(placeholder: "Filter projects")
    private let scroll = NSScrollView()
    private let list = PageFlippedView()
    private let projects: [String]
    private let selected: String?
    private let name: (String) -> String
    private var rows: [(path: String?, row: MRow)] = []

    init(projects: [String], selected: String?, name: @escaping (String) -> String) {
        self.projects = projects
        self.selected = selected
        self.name = name
        super.init(frame: .zero)
        search.onChange = { [weak self] q in self?.filter(q) }
        search.onSubmit = { [weak self] _ in
            guard let self, let first = self.rows.first(where: { !$0.row.isHidden }) else { return }
            self.onPick?(first.path)
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        MScroll.install(scroll)
        scroll.borderType = .noBorder
        scroll.documentView = list
        addSubview(search)
        addSubview(scroll)
        let all: [String?] = [nil] + projects.map { Optional($0) }
        rows = all.map { p in
            let r = MRow(p.map(name) ?? "All projects", leading: .symbol(p == selected ? "checkmark" : (p == nil ? "square.grid.2x2" : "folder"))) { [weak self] in
                self?.onPick?(p)
            }
            r.toolTip = p.map(ActivityFmt.shortPath)
            r.hoverUsesSelection = true
            list.addSubview(r)
            return (p, r)
        }
        filter("")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var listHeight: CGFloat { CGFloat(min(Self.visibleRows, rows.count)) * DT.Size.row }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.width - DT.Space.s8, height: DT.Size.control + DT.Space.s8 + listHeight)
    }

    override var fittingSize: NSSize { intrinsicContentSize }

    private func filter(_ q: String) {
        let t = q.lowercased()
        var y: CGFloat = 0
        for (p, r) in rows {
            let hit = t.isEmpty || (p.map { name($0).lowercased().contains(t) || $0.lowercased().contains(t) } ?? "all projects".contains(t))
            r.isHidden = !hit
            if hit { r.frame = NSRect(x: 0, y: y, width: list.bounds.width, height: DT.Size.row); y += DT.Size.row }
        }
        list.frame.size.height = max(y, listHeight)
    }

    override func layout() {
        super.layout()
        search.frame = NSRect(x: DT.Space.s4, y: DT.Space.s4, width: bounds.width - DT.Space.s8, height: DT.Size.control)
        scroll.frame = NSRect(x: 0, y: DT.Size.control + DT.Space.s8, width: bounds.width, height: max(0, bounds.height - DT.Size.control - DT.Space.s8))
        list.frame.size.width = scroll.contentSize.width
        filter(search.stringValue)
    }
}
