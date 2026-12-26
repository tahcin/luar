import AppKit
import Combine
import SwiftTerm
import UniformTypeIdentifiers
import UserNotifications

/// Settings (spec 9a R11, 9b V3): sheet content. A search field and the section list on the left, the
/// chosen section on the right, every control an M* component. A section is built when shown; nothing
/// runs while the sheet is closed. The only timer is the Performance readout, every 2 s while that section
/// is on screen. Typing in the search field filters setting rows across all sections; Return (or a click
/// on a result) jumps to the row in its section and highlights it.
@MainActor
final class SettingsPage: MainPage {
    let pageId = "settings"
    let title = "Settings"
    let viewController = NSViewController()
    /// The sheet's content size (under the sheet's 52 pt title area).
    var preferredSheetSize: NSSize { NSSize(width: 880, height: 640) }

    enum Section: String, CaseIterable {
        case general, sessions, notifications
        case keepAwake = "keep-awake"
        case claudeConfig = "claude-config"
        case performance, advanced

        var title: String {
            switch self {
            case .general: "General"
            case .sessions: "Sessions"
            case .notifications: "Notifications"
            case .keepAwake: "Keep awake"
            case .claudeConfig: "Claude Code config"
            case .performance: "Performance"
            case .advanced: "Advanced"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .sessions: "terminal"
            case .notifications: "bell"
            case .keepAwake: "moon.zzz"
            case .claudeConfig: "doc.text.magnifyingglass"
            case .performance: "gauge.with.dots.needle.33percent"
            case .advanced: "wrench.and.screwdriver"
            }
        }
    }

    private let env: MainPageEnvironment
    private let root = PageRoot()
    private var search = MSearchField(placeholder: "Search settings")
    private let nav = NSStackView()
    private let scroll = NSScrollView()
    private let document = PageFlippedView()
    private var content = NSStackView()
    private var navRows: [Section: MRow] = [:]

    private(set) var section: Section
    private var visible = false
    /// Bumped on every rebuild, so late async results for an old build are dropped.
    private var generation = 0
    private var builtWidth: CGFloat = 0

    // Search: lower-cased terms; while non-empty every section is built through the filter.
    private var terms: [String] = []
    private var building: Section = .general
    private var groupTitleText = ""
    private var pendingSection: (() -> Void)?
    private var pendingGroup: (() -> Void)?
    private var matches: [Section: Int] = [:]
    private var firstMatch: (Section, String)?
    /// The row to highlight after a jump from search.
    private var highlightTitle: String?

    // Section state that survives a rebuild of the same section.
    private var configReport: ClaudeConfigReport?
    private var configExpanded = Set<String>()
    private var notificationStatus: String?
    /// The signature never changes while Mochi runs, so it is read once (Settings opening starts it) and kept.
    private static var signingCache: String?
    private static var signingReading = false
    private var signing: String? { get { Self.signingCache } set { Self.signingCache = newValue } }
    private var perfTimer: Timer?
    private var perfLast: (cpuNs: UInt64, at: TimeInterval)?
    private var perfLabels: (cpu: NSTextField, mem: NSTextField)?
    private var awakeSink: AnyCancellable?
    private var scrollTarget: NSView?
    private static let scrollToArg: String? = arg("--scroll-to")

    private static let navWidth: CGFloat = 216
    private static let sectionKey = "settings.lastSection"
    /// How long a section reads before it shows a loading placeholder (spec 9b.7: nothing under ~150 ms).
    private static let loadingDelay: TimeInterval = 0.15

    private static func arg(_ name: String) -> String? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    init(env: MainPageEnvironment) {
        self.env = env
        if let s = Self.arg("--section").flatMap(Section.init(rawValue:)) {
            section = s
        } else {
            section = Section(rawValue: UserDefaults.standard.string(forKey: Self.sectionKey) ?? "") ?? .general
        }
        viewController.view = root
        Self.prefetchSigning()
        root.onWidthChange = { [weak self] in self?.widthChanged() }
        buildChrome()
        // `--settings-search <text>` (screenshots): open with a query typed.
        if let q = Self.arg("--settings-search") {
            search.stringValue = q
            terms = Self.terms(q)
        }
    }

    func setVisible(_ visible: Bool) {
        guard visible != self.visible else { return }
        self.visible = visible
        if visible {
            root.fitPreviewWindow(preferredSheetSize)
            root.layoutSubtreeIfNeeded()
            rebuild()
            // A page window gives the first text field focus on its own: the search field would show the focus
            // ring on first paint. Only the person opening search (click, ⌘F) should focus it (review r2 P3-29).
            DispatchQueue.main.async { [weak self] in self?.dropAutoFocus() }
        } else {
            stopLiveWork()
            generation += 1
        }
    }

    /// Takes the page window's automatic focus off the search field and gives it to the sheet itself, so
    /// Esc still reaches the sheet (review r5 finding 6: with `makeFirstResponder(nil)` the window was first
    /// responder and Esc did nothing).
    private func dropAutoFocus() {
        guard visible, terms.isEmpty, let w = root.window, let editor = w.firstResponder as? NSTextView, editor.delegate === search.field else { return }
        w.makeFirstResponder(MFocus.overlayHost(of: root) ?? nil)
    }

    func show(_ s: Section) {
        guard s != section || !terms.isEmpty else { return }
        select(s)
    }

    /// Shows a section (clearing the search), optionally highlighting one row by title.
    private func select(_ s: Section, highlight: String? = nil) {
        if !terms.isEmpty { search.stringValue = ""; terms = [] }
        section = s
        highlightTitle = highlight
        UserDefaults.standard.set(s.rawValue, forKey: Self.sectionKey)
        if visible { rebuild(keepScroll: false, fade: true) }
    }

    // MARK: Layout

    private func buildChrome() {
        let left = NSView()
        left.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(left)

        let query = search.stringValue
        search = MSearchField(placeholder: "Search settings", text: query)
        search.translatesAutoresizingMaskIntoConstraints = false
        search.onChange = { [weak self] q in self?.queryChanged(q) }
        search.onSubmit = { [weak self] _ in self?.jumpToFirstMatch() }
        left.addSubview(search)

        nav.orientation = .vertical
        nav.alignment = .leading
        nav.spacing = 0
        nav.translatesAutoresizingMaskIntoConstraints = false
        left.addSubview(nav)
        for s in Section.allCases {
            let row = MRow(s.title, leading: .symbol(s.symbol)) { [weak self] in self?.select(s) }
            navRows[s] = row
            nav.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: nav.widthAnchor).isActive = true
        }

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        MScroll.install(scroll)
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scroll)
        document.translatesAutoresizingMaskIntoConstraints = false
        document.wantsLayer = true   // MMotion.crossfade works on its layer
        scroll.documentView = document
        let clip = scroll.contentView

        NSLayoutConstraint.activate([
            left.topAnchor.constraint(equalTo: root.topAnchor),
            left.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            left.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            left.widthAnchor.constraint(equalToConstant: Self.navWidth),
            // One surface (DESIGN.md §3b): the column sits on the sheet's own fill with no rule beside it.
            // Its search field and row washes start 16 in, so the magnifier and the row icons sit on the
            // title's 24 pt line.
            search.topAnchor.constraint(equalTo: left.topAnchor, constant: DT.Space.s8),
            search.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: DT.Space.s16),
            search.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -DT.Space.s8),
            nav.topAnchor.constraint(equalTo: search.bottomAnchor, constant: DT.Space.s8),
            nav.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: DT.Space.s16),
            nav.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -DT.Space.s8),

            // The sheet's title hairline appears over this column only while it is scrolled (MSheet finds it).
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: left.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
        ])
        updateNav()
    }

    /// Selection follows the section; while searching, nothing is selected, sections without results are
    /// dimmed and the others carry their result count.
    private func updateNav() {
        let searching = !terms.isEmpty
        for (s, row) in navRows {
            row.isSelected = !searching && s == section
            row.isDimmed = searching && (matches[s] ?? 0) == 0
            row.accessories = searching && (matches[s] ?? 0) > 0 ? [MCounter(matches[s] ?? 0)] : []
        }
    }

    /// Width of the column the cards fill.
    /// 24 pt each side of the scroll view; the knob's band counts toward the right one (MScroll.innerTrailing).
    private var columnWidth: CGFloat { max(320, scroll.contentSize.width - DT.Space.s24 - MScroll.innerTrailing(DT.Space.s24)) }
    /// Width of a card's text column next to a control.
    private func textWidth(beside control: NSView?) -> CGFloat {
        let c = control.map { ceil($0.fittingSize.width) + DT.Space.s24 } ?? 0
        return max(120, columnWidth - DT.Space.s16 * 2 - c)
    }

    private func widthChanged() {
        guard visible, abs(scroll.contentSize.width - builtWidth) > 1 else { return }
        rebuildSoon()
    }

    /// Throws the section away and builds it again. Cheap: a few dozen views.
    /// `fade`: the change is something the person can see happen (a search, another section, a read finishing), so
    /// the old section crossfades into the new instead of cutting; a toggle's own rebuild and a resize don't.
    private func rebuild(keepScroll: Bool = true, fade: Bool = false) {
        if fade { MMotion.crossfade(document) }
        stopLiveWork()
        generation += 1
        builtWidth = scroll.contentSize.width
        let origin = scroll.contentView.bounds.origin
        content.removeFromSuperview()
        content = vstack([], spacing: 0)
        document.addSubview(content)
        NSLayoutConstraint.activate([
            // The section title's centre line meets the search field's beside it (both 8–12 under the title).
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: DT.Space.s12),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -DT.Space.s32),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: DT.Space.s24),
            content.widthAnchor.constraint(equalToConstant: columnWidth),
        ])
        matches = [:]
        firstMatch = nil
        if terms.isEmpty {
            building = section
            build(section)
        } else {
            for s in Section.allCases {
                building = s
                pendingSection = nil
                pendingGroup = nil
                groupTitleText = ""
                build(s)
            }
            if matches.isEmpty { addNoResults() }
        }
        pendingSection = nil
        pendingGroup = nil
        updateNav()
        document.layoutSubtreeIfNeeded()
        var target = keepScroll ? origin : .zero
        // A jump from search, or `--scroll-to <group id>` (screenshots): bring that row or group into view.
        if let t = scrollTarget {
            target = NSPoint(x: 0, y: max(0, t.convert(t.bounds.origin, to: document).y - DT.Space.s24))
            scrollTarget = nil
        }
        scroll.contentView.scroll(to: target)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func build(_ s: Section) {
        switch s {
        case .general: buildGeneral()
        case .sessions: buildSessions()
        case .notifications: buildNotifications()
        case .keepAwake: buildKeepAwake()
        case .claudeConfig: buildClaudeConfig()
        case .performance: buildPerformance()
        case .advanced: buildAdvanced()
        }
    }

    /// Rebuild on the next turn of the run loop, never from inside a control's own action.
    private func rebuildSoon() {
        let g = generation
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.visible, self.generation == g else { return }
                self.rebuild()
            }
        }
    }

    private func stopLiveWork() {
        perfTimer?.invalidate()
        perfTimer = nil
        perfLast = nil
        perfLabels = nil
        awakeSink = nil
    }

    // MARK: Search

    private static func terms(_ q: String) -> [String] {
        q.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private func queryChanged(_ q: String) {
        let t = Self.terms(q)
        guard t != terms else { return }
        terms = t
        highlightTitle = nil
        if visible { rebuild(keepScroll: false, fade: true) }
    }

    private func jumpToFirstMatch() {
        guard let (s, title) = firstMatch else { NSSound.beep(); return }
        select(s, highlight: title)
    }

    private func matchesQuery(_ text: String) -> Bool {
        let hay = (building.title + " " + groupTitleText + " " + text).lowercased()
        return terms.allSatisfy { hay.contains($0) }
    }

    private func addNoResults() {
        let q = search.stringValue
        let empty = MEmptyState(symbol: "magnifyingglass", title: "No settings match “\(q)”",
                                message: "Try another word, or clear the search to browse the sections.",
                                action: ("Clear search", { [weak self] in
                                    guard let self else { return }
                                    self.search.stringValue = ""
                                    self.queryChanged("")
                                }))
        empty.heightAnchor.constraint(equalToConstant: DT.Size.row * 8).isActive = true
        add(empty)
    }

    // MARK: Building blocks

    private func add(_ v: NSView, after spacing: CGFloat = 0) {
        if spacing > 0, let last = content.arrangedSubviews.last { content.setCustomSpacing(spacing, after: last) }
        content.addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }

    /// The section's title and one line about it. While searching: the section's name over its results,
    /// added only once a row in it matches.
    private func header(_ title: String, _ subtitle: String) {
        groupTitleText = ""
        if !terms.isEmpty {
            let s = building
            pendingSection = { [weak self] in
                guard let self else { return }
                if let last = self.content.arrangedSubviews.last { self.content.setCustomSpacing(DT.Space.s32, after: last) }
                let head = MSectionHeader(title, accessory: MButton("Open section", style: .ghost, symbol: "arrow.right") { [weak self] in
                    self?.select(s)
                })
                self.addOutdented(head)
            }
            return
        }
        // The sheet header already says "Settings" (headline semibold): the section title is the same style,
        // not a second, larger serif title (review r3 P3-17).
        let t = label(title, DT.font(.headline, .semibold), DT.text)
        add(t)
        let sub = wrapping(subtitle, DT.font(.body), DT.muted, width: columnWidth)
        add(sub, after: DT.Space.s4)
        content.setCustomSpacing(DT.Space.s16, after: sub)
    }

    /// A section header whose text lines up with the card edges (its text sits 8 in).
    private func addOutdented(_ v: NSView) {
        content.addArrangedSubview(v)
        v.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: -DT.Space.s8).isActive = true
        v.widthAnchor.constraint(equalTo: content.widthAnchor, constant: DT.Space.s8).isActive = true
    }

    private func groupTitle(_ text: String, note: String? = nil, count: Int? = nil) -> NSView? {
        groupTitleText = text
        let make: () -> NSView = { [weak self] in
            guard let self else { return NSView() }
            if let last = self.content.arrangedSubviews.last { self.content.setCustomSpacing(DT.Space.s24, after: last) }
            let head = MSectionHeader(text, accessory: count.map { MCounter($0) })
            self.addOutdented(head)
            if let note {
                let n = wrapping(note, DT.font(.footnote), DT.muted, width: self.columnWidth)
                self.add(n)
                self.content.setCustomSpacing(DT.Space.s8, after: n)
            } else {
                self.content.setCustomSpacing(DT.Space.s4, after: head)
            }
            return head
        }
        if !terms.isEmpty {
            pendingGroup = { _ = make() }
            return nil
        }
        return make()
    }

    /// A card of rows with hairlines between them. While searching, only the matching rows, or nothing.
    private func card(_ rows: [SettingRow]) {
        var shown = rows
        if !terms.isEmpty {
            shown = rows.filter { matchesQuery($0.searchText) }
            guard !shown.isEmpty else { return }
            matches[building, default: 0] += shown.count
            if firstMatch == nil { firstMatch = (building, shown[0].title) }
            let s = building
            for r in shown { r.onJump = { [weak self, title = r.title] in self?.select(s, highlight: title) } }
            pendingSection?(); pendingSection = nil
            pendingGroup?(); pendingGroup = nil
        } else if let h = highlightTitle, let r = rows.first(where: { $0.title == h }) {
            r.isHighlighted = true
            scrollTarget = r
            highlightTitle = nil
        }
        let box = MCard()
        let stack = vstack([], spacing: 0)
        for (i, r) in shown.enumerated() {
            if i > 0 {
                // Full width: the separator insets itself 16 at both ends (MFormRow.separator).
                let line = MFormRow.separator()
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        pin(stack, in: box)
        add(box)
    }

    /// Title and an optional explanation on the left, one control on the right (MFormRow).
    private func row(_ title: String, _ detail: String? = nil, control: NSView? = nil, titleColor: NSColor? = nil,
                     detailMono: Bool = false) -> SettingRow {
        let form = MFormRow(title: title, detail: detail?.isEmpty == false ? detail : nil, control: control)
        let w = textWidth(beside: control)
        if let column = form.subviews.compactMap({ $0 as? NSStackView }).first(where: { $0.orientation == .vertical }) {
            for case let t as NSTextField in column.arrangedSubviews {
                if t === column.arrangedSubviews.first {
                    if let titleColor { t.textColor = titleColor }
                    t.lineBreakMode = .byTruncatingTail
                    t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                    t.widthAnchor.constraint(lessThanOrEqualToConstant: w).isActive = true
                } else {
                    if detailMono { t.font = DT.font(.mono) }
                    fixWrapping(t, width: w)
                }
            }
        }
        return SettingRow(form, title: title, searchText: title + " " + (detail ?? ""))
    }

    private func toggle(_ title: String, _ value: Bool, _ set: @escaping (Bool) -> Void) -> MToggle {
        MToggle(isOn: value, label: title) { set($0) }
    }

    private func select(_ titles: [String], selected: Int, _ set: @escaping (Int) -> Void) -> MSelect {
        MSelect(titles, selected: max(0, min(titles.count - 1, selected))) { set($0) }
    }

    private func button(_ title: String, style: MButton.Style = .secondary, _ fn: @escaping () -> Void) -> MButton {
        MButton(title, style: style, action: fn)
    }

    private func status(_ text: String, color: NSColor) -> NSView {
        MChip(text, lead: .dot(color))
    }

    /// A read-out (mono). Live ones get room for their widest value up front, so the row never re-wraps.
    private func value(_ text: String, live: Bool = false) -> NSTextField {
        let l = label(text, DT.font(.mono), DT.text)
        l.alignment = .right
        if live { l.widthAnchor.constraint(greaterThanOrEqualToConstant: DT.Size.row * 3).isActive = true }
        return l
    }

    private func note(_ text: String) {
        guard terms.isEmpty else { return }
        let n = wrapping(text, DT.font(.footnote), DT.muted, width: columnWidth)
        add(n, after: DT.Space.s8)
    }

    // MARK: General

    private func buildGeneral() {
        header("General", "How \(AppName.shown) looks and how it starts Claude.")

        let themes = MochiSettings.Theme.allCases
        let theme = MSegmented(themes.map(\.title), selected: themes.firstIndex(of: MochiSettings.theme) ?? 0) { i in
            MochiSettings.theme = themes[i]
            MochiSettings.applyTheme()
        }
        let sizes = MochiSettings.TextSize.allCases
        let uiSize = select(sizes.map(\.title), selected: sizes.firstIndex(of: MochiSettings.uiTextSize) ?? 1) { [weak self] i in
            MochiSettings.uiTextSize = sizes[i]
            self?.rebuildAll()
        }
        let termSizes = Array(9...28)
        let termSize = select(termSizes.map { "\($0) pt" }, selected: termSizes.firstIndex(of: Int(MochiSettings.terminalFontSize)) ?? 4) { i in
            MochiSettings.terminalFontSize = CGFloat(termSizes[i])
        }
        card([
            row("Theme", "Light, Dark, or System to follow macOS.", control: theme),
            row("Interface text size", "Sidebar, pages and panels.", control: uiSize),
            row("Terminal font size", "Shared by every tab. Also ⌘+, ⌘− and ⌘0.", control: termSize),
        ])

        _ = groupTitle("Claude")
        let accounts = AccountPrefs.ordered(env.store.accounts.isEmpty ? AccountDiscovery.discover() : env.store.accounts)
        let current = AccountPrefs.defaultAccount(in: accounts)
        let accountSelect = select(accounts.map { AccountPrefs.displayName(for: $0) + ($0.email.isEmpty ? "" : " · " + $0.email) },
                                   selected: accounts.firstIndex { $0.id == current?.id } ?? 0) { i in
            guard i < accounts.count else { return }
            AccountPrefs.defaultAccountId = accounts[i].id
        }
        card([
            row("Default account", "New sessions in a folder start on the account last used there; anywhere else, on this one (unless its limit is reached).",
                control: accountSelect),
            row("Skip permission prompts",
                "Starts Claude with --dangerously-skip-permissions. Off: Claude asks before running tools, as configured in its own settings.",
                control: toggle("Skip permission prompts", MochiSettings.skipPermissions) { MochiSettings.skipPermissions = $0 }),
        ])

        _ = groupTitle("Links")
        card([row("Open web links in", "Links never open inside \(AppName.shown).", control: linkSelect())])

        _ = groupTitle("Side panel")
        card([
            row("Rendered answers",
                "When Claude answers with a table, math or a long structured reply, Preview can show it rendered. \(AppName.shown) only reads the session's transcript: nothing is added to Claude's session, and the panel never opens by itself.",
                control: toggle("Rendered answers", MochiSettings.renderedAnswers) { MochiSettings.renderedAnswers = $0 }),
        ])
    }

    /// The default browser's display name: asked of LaunchServices off the main thread (the first call can
    /// take 100 ms+), cached for later opens. Until it is known the option reads "Default browser".
    private static var browserName: String??

    private func linkSelect() -> MSelect {
        func titles(_ browserName: String?) -> [String] {
            var t = ["Default browser" + (browserName.map { " (\($0))" } ?? "")]
            if let chosen = MochiSettings.linkOpenerAppPath { t.append(Self.appName(chosen)) }
            t.append("Choose app…")
            return t
        }
        let chosen = MochiSettings.linkOpenerAppPath
        let names = titles(Self.browserName ?? nil)
        let sel = select(names, selected: chosen == nil ? 0 : 1) { [weak self] i in
            if i == 0 { MochiSettings.linkOpenerAppPath = nil; self?.rebuildSoon(); return }
            if chosen != nil && i == 1 { return }
            self?.chooseLinkApp()
        }
        if Self.browserName == nil {
            DispatchQueue.global(qos: .userInitiated).async { [weak sel] in
                let url = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
                let name = url.map { Self.appName($0.path) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        Self.browserName = .some(name)
                        sel?.options = titles(name)
                    }
                }
            }
        }
        return sel
    }

    nonisolated private static func appName(_ path: String) -> String {
        FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
    }

    private func chooseLinkApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the app that opens web links from \(AppName.shown)."
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            if r == .OK, let url = panel.url { MochiSettings.linkOpenerAppPath = url.path }
            self?.rebuildSoon()
        }
        if let w = root.window { panel.beginSheetModal(for: w, completionHandler: done) } else { done(panel.runModal()) }
    }

    /// The text size changed: the left column and the section both rebuild at the new size.
    private func rebuildAll() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.root.subviews.forEach { $0.removeFromSuperview() }
                self.nav.arrangedSubviews.forEach { $0.removeFromSuperview() }
                self.navRows = [:]
                self.buildChrome()
                if self.visible { self.root.layoutSubtreeIfNeeded(); self.rebuild(keepScroll: true) }
            }
        }
    }

    // MARK: Sessions

    private func buildSessions() {
        header("Sessions", "What happens to tabs across restarts, and how each terminal behaves.")
        card([
            row("Restore sessions on launch",
                "Reopens last time's tabs. Claude tabs come back with claude --resume on the same account.",
                control: toggle("Restore sessions on launch", MochiSettings.restoreOnLaunch) { MochiSettings.restoreOnLaunch = $0 }),
            row("Keep sessions running when \(AppName.shown) quits",
                "New sessions run in a small helper, so quitting, updating or a crash of \(AppName.shown) doesn't end them. \(AppName.shown) picks them up again when it opens.",
                control: toggle("Keep sessions running when \(AppName.shown) quits", MochiSettings.keepSessionsRunning) { MochiSettings.keepSessionsRunning = $0 }),
            row("Warn before closing a busy session", "Asks first when Claude is mid-turn or a command is running, since closing ends it.",
                control: toggle("Warn before closing a busy session", MochiSettings.warnBeforeClosingBusy) { MochiSettings.warnBeforeClosingBusy = $0 }),
        ])
        _ = groupTitle("Terminal")
        let steps = [2_000, 3_000, 5_000, 7_500, 10_000]
        let cur = MochiSettings.scrollbackLines
        var titles = steps.map { Self.grouped($0) + " lines" }
        var values = steps
        if !steps.contains(cur) { titles.append(Self.grouped(cur) + " lines"); values.append(cur) }
        card([
            row("Scrollback", "Lines kept per session. Applies to sessions opened after the change. More lines use more memory.",
                control: select(titles, selected: values.firstIndex(of: cur) ?? 2) { MochiSettings.scrollbackLines = values[$0] }),
            row("Blinking cursor", "The cursor only blinks in the focused pane.",
                control: toggle("Blinking cursor", MochiSettings.cursorBlink) { MochiSettings.cursorBlink = $0 }),
        ])
    }

    // MARK: Notifications

    private func buildNotifications() {
        header("Notifications", "\(AppName.shown) tells you when a session you aren't looking at needs you.")
        card([
            row("Claude finished", "A turn ended in a tab you aren't looking at.",
                control: toggle("Claude finished", MochiSettings.notifyFinished) { MochiSettings.notifyFinished = $0 }),
            row("Waiting for input", "Permission prompts, questions, and Claude's own notifications.",
                control: toggle("Waiting for input", MochiSettings.notifyWaiting) { MochiSettings.notifyWaiting = $0 }),
            row("Usage limit near", "An account passed 90% of its 5-hour limit.",
                control: toggle("Usage limit near", MochiSettings.notifyLimitNear) { MochiSettings.notifyLimitNear = $0 }),
            row("Dock badge", "The number of sessions waiting for you, on \(AppName.shown)'s dock icon.",
                control: toggle("Dock badge", MochiSettings.dockBadge) { MochiSettings.dockBadge = $0 }),
        ])

        _ = groupTitle("macOS")
        let statusLabel = label(notificationStatus ?? "Checking…", DT.font(.body), DT.textSecondary)
        let open = button("Open Notification Settings") { Self.openNotificationSettings() }
        card([row("Notifications for \(AppName.shown)", nil, control: statusLabel),
              row("System Settings", "Banners, sounds and badges are controlled by macOS.", control: open)])

        guard Bundle.main.bundleIdentifier != nil else {
            notificationStatus = "Unavailable in this build"
            statusLabel.stringValue = notificationStatus!
            statusLabel.toolTip = "A debug binary has no bundle id, and macOS only notifies for apps."
            return
        }
        guard notificationStatus == nil || terms.isEmpty else { return }
        let g = generation
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let text: String
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                switch settings.alertStyle {
                case .banner: text = "Allowed · banners"
                case .alert: text = "Allowed · alerts"
                default: text = "Allowed · no banners"
                }
            case .denied: text = "Off in System Settings"
            case .notDetermined: text = "Not asked yet"
            @unknown default: text = "Unknown"
            }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.notificationStatus = text
                    if self.generation == g { statusLabel.stringValue = text }
                }
            }
        }
    }

    private static func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        let urls = ["x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)",
                    "x-apple.systempreferences:com.apple.preference.notifications"]
        for s in urls { if let u = URL(string: s), NSWorkspace.shared.open(u) { return } }
    }

    // MARK: Keep awake

    private func buildKeepAwake() {
        let awake = env.store.awake
        header("Keep awake", "Keeps the Mac from sleeping, so Claude keeps working.")

        card([
            row("Stay awake while Claude works",
                "The Mac won't fall asleep while a session in \(AppName.shown) is working. The screen can still turn off. It doesn't cover a closed lid, and it stops at \(AutoAwake.lowBattery)% battery.",
                control: toggle("Stay awake while Claude works", MochiSettings.awakeWhileWorking) { MochiSettings.awakeWhileWorking = $0 }),
        ])

        _ = groupTitle("With the lid closed")

        let stateText: String
        if awake.isOn, let since = awake.onSince { stateText = "On since \(Fmt.time(since))" }
        else { stateText = awake.isOn ? "On" : "Off" }
        let toggleButton = button(awake.isOn ? "Turn off" : "Turn on", style: awake.isOn ? .secondary : .primary) { [weak self] in
            awake.toggle()
            self?.rebuildSoon()
        }
        toggleButton.isEnabled = AwakeController.isOwner && (awake.isOn || !awake.setupNeeded)
        card([
            row("Keep awake", awake.isOn ? "The Mac won't sleep, even with the lid closed."
                    : "Turn this on to keep the Mac awake with the lid closed too. It's off again after a restart or crash.",
                control: toggleButton),
            row("Status", nil, control: status(stateText, color: awake.isOn ? DT.ok : DT.muted)),
        ])

        _ = groupTitle("Safety")
        let heat: (String, String, NSColor) = {
            switch awake.heat {
            case .normal: ("Normal", "\(AppName.shown) turns keep-awake off by itself if the Mac gets too hot.", DT.ok)
            case .warm: ("Warm", "The Mac is warm. If it gets hot, keep-awake turns itself off.", DT.working)
            case .cutOff: ("Cut off", "Keep-awake was turned off because the Mac got too hot. Turn it on again when it has cooled.", DT.danger)
            }
        }()
        var rows = [row("Heat cut-off", heat.1, control: status(heat.0, color: heat.2))]
        if !AwakeController.isOwner {
            rows.append(row("Sleep control", "Only the installed app changes the Mac's sleep. This is a test copy, so it leaves it alone.",
                            control: status("Not here", color: DT.muted)))
        } else if awake.setupNeeded {
            rows.append(row("Setup needed", "\(AppName.shown) can't change the sleep setting: the sudo rule for pmset is missing. The readme says how to allow it.",
                            control: status("Missing", color: DT.danger), titleColor: DT.danger))
        } else {
            rows.append(row("Sleep control", "pmset through a sudo rule, plus a watchdog that restores sleep if \(AppName.shown) quits or crashes.",
                            control: status("Ready", color: DT.ok)))
        }
        card(rows)

        // Follow the controller while this section is on screen; a change rebuilds the section.
        awakeSink = awake.objectWillChange.sink { [weak self] _ in self?.rebuildSoon() }
    }

    // MARK: Claude Code config

    private func buildClaudeConfig() {
        header("Claude Code config", "A read-only view of Claude Code's configuration across all accounts. \(AppName.shown) never writes these files.")
        let accounts = env.store.accounts.isEmpty ? AccountDiscovery.discover() : env.store.accounts
        let g = generation
        // The page is built fresh on every open: start from ClaudeConfig's last report, confirmed below.
        if configReport == nil { configReport = ClaudeConfig.lastReport }
        if let report = configReport {
            renderConfig(report)
            if !terms.isEmpty { return }
        } else if terms.isEmpty {
            let loading = MEmptyState(symbol: "doc.text.magnifyingglass", title: "Reading Claude Code's files…",
                                      message: "settings.json, CLAUDE.md, hooks, MCP servers, plugins and skills, across every account.")
            loading.heightAnchor.constraint(equalToConstant: DT.Size.row * 6).isActive = true
            // Holds its space but says nothing for the first 150 ms; a read under that never shows it.
            loading.wantsLayer = true
            loading.alphaValue = 0
            add(loading)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.loadingDelay) { [weak self, weak loading] in
                MainActor.assumeIsolated {
                    if let self, self.generation == g, let loading { loading.alphaValue = 1; MMotion.appear(loading) }
                }
            }
        }
        // Stat on every show; parse again only when something changed.
        ClaudeConfig.load(accounts: accounts) { [weak self] report in
            guard let self, self.visible, self.section == .claudeConfig || !self.terms.isEmpty else { return }
            let changed = self.configReport?.readAt != report.readAt
            self.configReport = report
            if changed && self.generation == g { self.rebuild(fade: true) }
        }
    }

    private static let collapsedLimit = 8

    private func renderConfig(_ r: ClaudeConfigReport) {
        if terms.isEmpty {
            let chips = NSStackView(views: r.summary.map { MChip($0, tone: .outline) })
            chips.orientation = .horizontal
            chips.spacing = DT.Space.s4
            add(chips)
            let reload = button("Reload") { [weak self] in
                guard let self else { return }
                let accounts = self.env.store.accounts.isEmpty ? AccountDiscovery.discover() : self.env.store.accounts
                ClaudeConfig.load(accounts: accounts) { [weak self] report in
                    guard let self, self.visible, self.section == .claudeConfig else { return }
                    self.configReport = report
                    self.rebuild(fade: true)
                }
            }
            let read = label("\(r.projectCount) projects. Read at \(Fmt.time(r.readAt)) from \(r.watched.count) paths; read again on open when a file changed.",
                             DT.font(.footnote), DT.muted)
            read.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let bar = NSStackView(views: [read, NSView(), reload])
            bar.orientation = .horizontal
            bar.spacing = DT.Space.s8
            add(bar, after: DT.Space.s12)
        }

        for group in r.groups {
            let head = groupTitle(group.title, note: group.note.isEmpty ? nil : group.note, count: group.items.isEmpty ? nil : group.items.count)
            if group.id == Self.scrollToArg, let head { scrollTarget = head }
            if group.items.isEmpty {
                guard terms.isEmpty else { continue }
                card([row(group.empty, nil, titleColor: DT.muted)])
                continue
            }
            let expanded = !terms.isEmpty || configExpanded.contains(group.id) || group.items.count <= Self.collapsedLimit + 2
            let shown = expanded ? group.items : Array(group.items.prefix(Self.collapsedLimit))
            var rows = shown.map(configRow)
            // Folds both ways with the same button at the end of the list (review r5: every collapsible
            // toggles back). Not while searching: matches always show.
            let foldable = terms.isEmpty && group.items.count > Self.collapsedLimit + 2
            if foldable {
                let more = MButton(expanded ? "Show fewer" : "Show all \(group.items.count)", style: .ghost) { [weak self] in
                    if expanded { self?.configExpanded.remove(group.id) } else { self?.configExpanded.insert(group.id) }
                    self?.rebuildSoon()
                }
                let holder = NSView()
                more.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(more)
                NSLayoutConstraint.activate([
                    more.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: DT.Space.s8),
                    more.topAnchor.constraint(equalTo: holder.topAnchor, constant: DT.Space.s8),
                    more.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -DT.Space.s8),
                ])
                rows.append(SettingRow(holder, title: expanded ? "Show fewer" : "Show all", searchText: ""))
            }
            card(rows)
        }
    }

    /// A config item as a record row: title over its detail (one line; the full text is the tooltip),
    /// tags and the usage count as chips, Open in editor and Reveal in Finder on the right.
    private func configRow(_ item: ClaudeConfigItem) -> SettingRow {
        let r = MRow(item.title, subtitle: item.detail.isEmpty ? nil : item.detail.replacingOccurrences(of: "\n", with: "  "))
        r.style = item.detail.isEmpty ? .single : .double
        r.titleWeight = .medium
        r.toolTip = item.detail.isEmpty ? nil : item.detail
        var acc: [NSView] = []
        if let c = item.count { acc.append(MChip("used \(Self.grouped(c))×")) }
        for t in item.tags where !t.isEmpty { acc.append(MChip(t, tone: .outline)) }
        if let path = item.path {
            let url = URL(fileURLWithPath: path)
            acc.append(MIconButton("square.and.pencil", label: "Open in editor", size: .row) { Self.openInEditor(url) })
            acc.append(MIconButton("folder", label: "Reveal in Finder", size: .row) { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        }
        r.accessories = acc
        let holder = NSView()
        r.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(r)
        NSLayoutConstraint.activate([
            r.topAnchor.constraint(equalTo: holder.topAnchor, constant: DT.Space.s4),
            r.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -DT.Space.s4),
            r.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: DT.Space.s8),
            r.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -DT.Space.s8),
        ])
        return SettingRow(holder, title: item.title, searchText: ([item.title, item.detail] + item.tags).joined(separator: " "))
    }

    /// The default app for the file's type, else the default text editor (`open -t`). Folders open in Finder.
    static func openInEditor(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { NSSound.beep(); return }
        if isDir.boolValue { SafeOpen.file(url); return }
        let ext = url.pathExtension.lowercased()
        if ["md", "markdown"].contains(ext), NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            SafeOpen.file(url)
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-t", url.path]
        try? p.run()
    }

    // MARK: Performance

    private func buildPerformance() {
        header("Performance", "\(AppName.shown)'s own footprint. Sessions run in their own processes and aren't counted here.")
        let cpu = value("–", live: true)
        let mem = value("–", live: true)
        let live = env.sessions?.snapshot.live.count ?? 0
        card([
            row("CPU", "\(AppName.shown)'s process, averaged over the last 2 seconds.", control: cpu),
            row("Memory", "Physical footprint, as Activity Monitor shows it.", control: mem),
            row("Open sessions", nil, control: value("\(live)")),
        ])
        note("Refreshes every 2 seconds while this page is open, and stops when you leave it.")

        _ = groupTitle("Many sessions")
        // V8: hibernation was removed. Mochi never closes a Claude session to save memory.
        card([
            row("Background priority", "Sessions you can't see run at background priority, with their whole process trees. The one you're looking at, or waiting on, always runs at full speed.",
                control: toggle("Background priority", MochiSettings.backgroundPriority) { MochiSettings.backgroundPriority = $0 }),
            row("Memory governor", "Under memory pressure, \(AppName.shown) drops its own caches, trims hidden tabs' scrollback and pauses Activity indexing. It never touches a Claude session.",
                control: toggle("Memory governor", MochiSettings.memoryGovernor) { MochiSettings.memoryGovernor = $0 }),
        ])

        _ = groupTitle("Usage")
        card([
            row("Keep usage up to date", "About once an hour \(AppName.shown) asks Claude Code what is used of each account. No message is sent and nothing is spent.",
                control: toggle("Keep usage up to date", MochiSettings.keepUsageFresh) { MochiSettings.keepUsageFresh = $0 }),
        ])

        _ = groupTitle("Rendering")
        let renderer = select(["Metal for the visible pane", "CoreGraphics only"], selected: MochiSettings.preferMetal ? 0 : 1) {
            MochiSettings.preferMetal = $0 == 0
        }
        renderer.button_.isEnabled = !MochiSettings.metalDisabledByEnvironment
        var detail = "Metal draws the one pane on screen and is several times cheaper while output streams; hidden panes never draw. Applies as each pane is next shown."
        if MochiSettings.metalDisabledByEnvironment { detail += " MOCHI_NO_METAL is set, so CoreGraphics is forced." }
        card([
            row("Renderer", detail, control: renderer),
            row("In use now", nil, control: status(SwiftTermCore.useMetal ? "Metal" : "CoreGraphics", color: DT.muted)),
        ])

        _ = groupTitle("Scrollback memory")
        let lines = MochiSettings.scrollbackLines
        let cols = 120
        let perSession = Int64(lines * cols * MemoryLayout<CharData>.stride)
        let fmt = { (b: Int64) -> String in
            let f = ByteCountFormatter()
            f.countStyle = .memory
            f.allowsNonnumericFormatting = false
            return f.string(fromByteCount: b)
        }
        card([
            row("Per session, when full", "\(Self.grouped(lines)) lines × \(cols) columns × \(MemoryLayout<CharData>.stride) bytes per cell. A session only uses this once its scrollback fills.",
                control: value("≈ " + fmt(perSession))),
            row("All open sessions, when full", "\(live) session\(live == 1 ? "" : "s").",
                control: value("≈ " + fmt(perSession * Int64(live)))),
        ])

        // The live readout only runs while Performance itself is on screen (not for search results).
        guard terms.isEmpty else { return }
        perfLabels = (cpu, mem)
        samplePerformance()
        perfTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.samplePerformance() }
        }
        perfTimer?.tolerance = 0.5
    }

    private func samplePerformance() {
        guard let labels = perfLabels, let u = ProcessStats.usage(getpid()) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = perfLast, now > last.at {
            let pct = Double(u.cpuNs &- last.cpuNs) / 1e9 / (now - last.at) * 100
            labels.cpu.stringValue = String(format: "%.1f %%", max(0, pct))
        }
        labels.mem.stringValue = ByteCountFormatter.string(fromByteCount: Int64(u.footprint), countStyle: .memory)
        perfLast = (u.cpuNs, now)
    }

    // MARK: Advanced

    private func buildAdvanced() {
        header("Advanced", "Permissions, signing, logs, and resetting \(AppName.shown).")

        let fda = FullDiskAccess.granted
        card([
            row("Full Disk Access", fda ? "Granted. Claude can read and write anywhere you point it." :
                    "Missing. Claude fails on protected folders (Desktop, Documents, Downloads) with a misleading file-limit error.",
                control: status(fda ? "Granted" : "Missing", color: fda ? DT.ok : DT.danger)),
            row("Privacy & Security", nil, control: button("Open Settings", style: fda ? .secondary : .primary) {
                if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(u) }
            }),
            row("Microphone", Microphone.granted ? "Allowed. Claude Code's voice input works in \(AppName.shown) sessions." :
                    "Claude Code's voice input records through \(AppName.shown), so macOS asks \(AppName.shown). Without it Claude says it can't detect microphone input.",
                control: status(Microphone.label, color: Microphone.granted ? DT.ok : DT.muted)),
            row("Microphone settings", nil, control: button(Microphone.status == .notDetermined ? "Allow…" : "Open Settings") { [weak self] in
                Microphone.requestOrOpen { self?.rebuild() }
            }),
            row("Probes", FullDiskAccess.report.replacingOccurrences(of: NSHomeDirectory(), with: "~"), detailMono: true),
        ])

        _ = groupTitle("Signing")
        // Until the read lands the row keeps the height of a typical signature (blank lines) and says nothing;
        // after 150 ms it names what it is waiting for. Nothing below moves when the real text arrives.
        let sigRow = row(Self.signedPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                         signing ?? Self.signaturePlaceholder(), detailMono: true)
        card([sigRow])
        if signing == nil {
            readSigning()
            let g = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.loadingDelay) { [weak self, weak sigRow] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == g, self.signing == nil, let sigRow,
                          let text = Self.detailField(of: sigRow) else { return }
                    text.wantsLayer = true
                    MMotion.crossfade(text)
                    text.stringValue = Self.signaturePlaceholder("Reading the code signature…")
                }
            }
        }

        _ = groupTitle("Logs")
        card([
            row("System log", "\(AppName.shown) writes to the macOS unified log. Filter Console by “Mochi”.",
                control: button("Open Console") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Console.app")) }),
            row("Crash reports", "~/Library/Logs/DiagnosticReports",
                control: button("Show in Finder") {
                    NSWorkspace.shared.open(Paths.home.appendingPathComponent("Library/Logs/DiagnosticReports"))
                }, detailMono: true),
            row("\(AppName.shown)'s data", ClaudeConfig.tilde(Paths.support.path) + " (tabs, token cache)",
                control: button("Show in Finder") { NSWorkspace.shared.open(Paths.support) }, detailMono: true),
        ])

        _ = groupTitle("Reset")
        let version = "\(AppName.shown) \(PtyHost.bundleVersion) · built \(buildStamp)"
        card([
            row("Reset \(AppName.shown) settings", "Puts every setting on this page back to its default. Claude Code's files, accounts and sessions are not touched.",
                control: button("Reset…", style: .danger) { [weak self] in self?.confirmReset() }),
            row("Version", nil, control: label(version, DT.font(.footnote), DT.muted)),
        ])
    }

    private static var signedPath: String {
        Bundle.main.bundleIdentifier != nil ? Bundle.main.bundlePath
            : (Bundle.main.executablePath ?? CommandLine.arguments[0])
    }

    /// A typical `codesign` summary is about eight lines (the requirement wraps): blank lines in the mono face.
    private static func signaturePlaceholder(_ first: String = "\u{00A0}") -> String {
        ([first] + Array(repeating: "\u{00A0}", count: 7)).joined(separator: "\n")
    }

    /// The detail text of a row built by `row(...)`: the second label of its vertical stack.
    private static func detailField(of row: NSView) -> NSTextField? {
        guard let form = row.subviews.first,
              let column = form.subviews.compactMap({ $0 as? NSStackView }).first(where: { $0.orientation == .vertical })
        else { return nil }
        return column.arrangedSubviews.dropFirst().compactMap { $0 as? NSTextField }.first
    }

    /// Starts the signature read off the main thread unless it is done or running.
    private static func prefetchSigning() {
        guard signingCache == nil, !signingReading else { return }
        signingReading = true
        readSignature { text in
            signingCache = text
            signingReading = false
        }
    }

    private func readSigning() {
        let g = generation
        Self.readSignature { [weak self] text in
            guard let self else { return }
            self.signing = text
            if self.generation == g, self.visible, self.section == .advanced || !self.terms.isEmpty { self.rebuild(fade: true) }
        }
    }

    /// `done` runs on the main thread.
    private static func readSignature(_ done: @escaping @MainActor (String) -> Void) {
        let path = signedPath
        DispatchQueue.global(qos: .utility).async {
            let info = Power.run("/usr/bin/codesign", ["-dvvv", path]).output
            let req = Power.run("/usr/bin/codesign", ["-d", "-r-", path]).output
            var lines: [String] = []
            for l in info.split(separator: "\n") {
                for key in ["Identifier=", "Authority=", "TeamIdentifier=", "Signature=", "Timestamp=", "Format="] where l.hasPrefix(key) {
                    lines.append(String(l))
                }
            }
            if info.contains("not signed") { lines = ["Not signed"] }
            if let dr = req.split(separator: "\n").first(where: { $0.hasPrefix("designated =>") }) {
                lines.append("Designated requirement: " + dr.dropFirst("designated =>".count).trimmingCharacters(in: .whitespaces))
            }
            let text = lines.isEmpty ? info.trimmingCharacters(in: .whitespacesAndNewlines) : lines.joined(separator: "\n")
            DispatchQueue.main.async { MainActor.assumeIsolated { done(text) } }
        }
    }

    private func confirmReset() {
        PageDialog.present(in: root, title: "Reset \(AppName.shown) settings?",
                           message: "Theme, text sizes, default account, launch flags, links, sessions, notifications and renderer settings go back to their defaults. Claude Code's files, your accounts and your sessions are not touched.",
                           buttons: [("Cancel", .secondary), ("Reset", .danger)]) { [weak self] i, _ in
            guard i == 1 else { return }
            MochiSettings.resetAll()
            MochiSettings.resetRenderedAnswers()
            self?.rebuildAll()
        }
    }

    // MARK: Helpers

    private static func grouped(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}

// MARK: - Views

private func vstack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = .vertical
    s.alignment = .leading
    s.spacing = spacing
    s.translatesAutoresizingMaskIntoConstraints = false
    return s
}

/// A wrapping label sized up front for `width` (see `fixWrapping`).
@MainActor
func wrapping(_ text: String, _ font: NSFont, _ color: NSColor, width: CGFloat) -> NSTextField {
    let l = NSTextField(wrappingLabelWithString: text)
    l.font = font
    l.textColor = color
    l.isSelectable = false
    fixWrapping(l, width: width)
    return l
}

/// Fixes a wrapping label's size for a known width: its intrinsic height is otherwise worked out for
/// whatever width it had in an earlier layout pass, and multi-line rows lose their bottom padding.
@MainActor
func fixWrapping(_ l: NSTextField, width: CGFloat) {
    l.preferredMaxLayoutWidth = width
    l.cell?.truncatesLastVisibleLine = false
    let height = l.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? DT.Space.s16
    l.translatesAutoresizingMaskIntoConstraints = false
    l.widthAnchor.constraint(equalToConstant: width).isActive = true
    l.heightAnchor.constraint(equalToConstant: ceil(height)).isActive = true
}

/// One setting in a card: wraps its row, remembers what search matches against, draws the highlight
/// after a jump from search, and jumps to its section when a search result is clicked.
@MainActor
private final class SettingRow: NSView, MHoverAware {
    let title: String
    let searchText: String
    var onJump: (() -> Void)? { didSet { toolTip = onJump == nil ? nil : "Show in its section" } }
    var isHighlighted = false { didSet { needsDisplay = true } }

    init(_ body: NSView, title: String, searchText: String) {
        self.title = title
        self.searchText = searchText
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        pin(body, in: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// A search result jumps to its section on click, so it hovers; a plain row doesn't (DESIGN.md §3).
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true; wash.show(hovered && onJump != nil ? .hover : nil) } } }
    /// The hover fades in and out (MHoverWash, DESIGN.md §3a); draw(_:) paints it only off screen.
    private lazy var wash: MHoverWash = {
        let w = MHoverWash(self, radius: DT.Radius.concentric(DT.Radius.card, inset: DT.Space.s4))
        w.inset = DT.Space.s4
        return w
    }()
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; wash.refresh() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { hovered = p != nil && onJump != nil }

    override func draw(_ dirtyRect: NSRect) {
        guard isHighlighted || (hovered && onJump != nil && !wash.isLayer) else { return }
        let inset = DT.Space.s4
        MDraw.shape(bounds.insetBy(dx: inset, dy: inset), radius: DT.Radius.concentric(DT.Radius.card, inset: inset),
                    fill: isHighlighted ? DT.accentWash : DT.hover)
    }

    override func mouseUp(with event: NSEvent) {
        if let onJump, bounds.contains(convert(event.locationInWindow, from: nil)) { onJump() } else { super.mouseUp(with: event) }
    }

    override func mouseDown(with event: NSEvent) { if onJump == nil { super.mouseDown(with: event) } }
}

/// Flipped document view for page scroll views.
final class PageFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The root of a page shown as sheet content (Settings, Accounts, Activity): the sheet's panel fill with
/// the card's bottom corners, so it sits flush in the MSheet surface under the 52 pt header.
@MainActor
class PageRoot: NSView {
    var onWidthChange: (() -> Void)?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = DT.Radius.card
        DT.panel.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - r)).fill()
        MDraw.rounded(bounds, r).fill()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if changed { onWidthChange?() }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    /// `--page-window` (screenshots, no sheet): size the preview window to the sheet's content size.
    func fitPreviewWindow(_ size: NSSize) {
        guard CommandLine.arguments.contains("--page-window"), let w = window, w.contentView === self || w.contentViewController?.view === self,
              w.contentLayoutRect.size != size else { return }
        w.setContentSize(size)
        w.center()
    }
}

/// A confirm or input dialog inside a page (a sheet can't open a second sheet): a scrim over the page,
/// a pop-up card with a title, a message, an optional text field and right-aligned buttons. Return picks
/// the last button, Esc or a click outside picks the first.
@MainActor
final class PageDialog: NSView, MCoveringView {
    private let surface = MPopupSurface()
    private let stack = NSStackView()
    private var field: MTextField?
    private let onButton: (Int, String) -> Void
    private let count: Int
    private static let width: CGFloat = 400

    @discardableResult
    static func present(in host: NSView, title: String, message: String, field: (value: String, placeholder: String)? = nil,
                        buttons: [(String, MButton.Style)], onButton: @escaping (Int, String) -> Void) -> PageDialog {
        host.subviews.compactMap { $0 as? PageDialog }.forEach { $0.removeFromSuperview() }
        let d = PageDialog(title: title, message: message, field: field, buttons: buttons, onButton: onButton)
        d.frame = host.bounds
        d.autoresizingMask = [.width, .height]
        host.addSubview(d, positioned: .above, relativeTo: nil)
        d.layoutSubtreeIfNeeded()
        if let f = d.field { f.focus() } else { host.window?.makeFirstResponder(d) }
        return d
    }

    private init(title: String, message: String, field: (value: String, placeholder: String)?, buttons: [(String, MButton.Style)],
                 onButton: @escaping (Int, String) -> Void) {
        self.onButton = onButton
        count = buttons.count
        super.init(frame: .zero)
        let inner = Self.width - DT.Space.s24 * 2
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = DT.Space.s8
        stack.translatesAutoresizingMaskIntoConstraints = false
        let t = label(title, DT.font(.headline, .semibold), DT.text)
        t.lineBreakMode = .byWordWrapping
        t.maximumNumberOfLines = 0
        fixWrapping(t, width: inner)
        stack.addArrangedSubview(t)
        stack.addArrangedSubview(wrapping(message, DT.font(.body), DT.muted, width: inner))
        if let field {
            let f = MTextField(placeholder: field.placeholder, text: field.value)
            f.onSubmit = { [weak self] _ in self?.pick(buttons.count - 1) }
            f.onCancel = { [weak self] in self?.pick(0); return true }
            stack.addArrangedSubview(f)
            f.widthAnchor.constraint(equalToConstant: inner).isActive = true
            stack.setCustomSpacing(DT.Space.s12, after: stack.arrangedSubviews[1])
            self.field = f
        }
        let buttonViews: [NSView] = buttons.enumerated().map { i, b in
            MButton(b.0, style: b.1) { [weak self] in self?.pick(i) }
        }
        let row = NSStackView(views: [NSView()] + buttonViews)
        row.orientation = .horizontal
        row.spacing = DT.Space.s8
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalToConstant: inner).isActive = true
        stack.setCustomSpacing(DT.Space.s24, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])

        addSubview(surface)
        surface.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        let m = surface.margin
        NSLayoutConstraint.activate([
            surface.centerXAnchor.constraint(equalTo: centerXAnchor),
            surface.centerYAnchor.constraint(equalTo: centerYAnchor),
            surface.widthAnchor.constraint(equalToConstant: Self.width + m * 2),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: m + DT.Space.s24),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -(m + DT.Space.s24)),
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: m + DT.Space.s24),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -(m + DT.Space.s24)),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.sheet)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private func pick(_ i: Int) {
        let text = field?.stringValue ?? ""
        let w = window
        let host = MFocus.overlayHost(of: self)
        removeFromSuperview()
        // Back to the sheet, so Esc keeps closing it (finding 6).
        if let w, w.firstResponder == nil || w.firstResponder === w { w.makeFirstResponder(host) }
        onButton(i, text)
    }

    let isCovering = true
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); OverlayHover.track(self) }

    override func draw(_ dirtyRect: NSRect) { DT.scrim.setFill(); bounds.fill() }
    override func mouseDown(with event: NSEvent) { pick(0) }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: pick(0)
        // Not the auto-repeat of the Return that opened it.
        case 36, 76: if !event.isARepeat { pick(count - 1) }
        default: super.keyDown(with: event)
        }
    }
    override func cancelOperation(_ sender: Any?) { pick(0) }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}
