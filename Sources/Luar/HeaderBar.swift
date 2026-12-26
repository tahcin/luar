import AppKit

// The row over the terminals (from MainWindow.swift).

/// The title bar row over the terminals (V1: no wordmark). Left: the session as a breadcrumb, led by its
/// status dot. Right, three groups (DESIGN.md §4 "Title bar"): git + Ship | account | side-panel pages.
///
/// - Git (G1/G2): branch, pull request and Ship chips. Account: the session's account chip (V11 #27: its own
///   slot, so it stays put when Claude renames the session). Both are MChip's one pill style.
/// - Pages (R5): the side panel's pages as 28 pt icon buttons, like the Claude app's Code tab: a click opens
///   the panel on that page, another icon switches, the lit icon closes it; the selection wash slides
///   (MSelectionStack). Below `overflowWidth` the rarely used pages (Tasks, Pull request) fold into a "…" menu.
/// - Every control has a 28 pt hit height (the chips keep their 22 pt pill, `MChip.targetHeight`). Controls
///   in a group sit 4 apart; groups, the crumb and the trailing edge are 12 apart.
///
/// The row is the window's title bar (52 pt, the traffic lights centred on its line): its empty parts drag
/// the window, its controls never do (`MInteractiveView.mouseDownCanMoveWindow`).
///
/// With 2+ panes each pane header carries its own status, name and account, so the bar shows only the
/// focused pane's project (review r1 P1-3).
final class HeaderBar: BoxView {
    /// A page icon was clicked (the window decides open / switch / close).
    var onPickPanelTab: ((String) -> Void)?
    /// The crumb starts 16 pt inside the terminal card's left edge (the card sits on the 12 pt outer
    /// margin), in single and split view alike (review r2 P2-4).
    static let crumbInset = DT.Space.s12 + DT.Space.s16
    /// Between controls in a group (chips, page icons).
    static let itemGap = DT.Space.s4
    /// Between groups, after the crumb, and at the trailing edge (the window's 12 pt outer margin).
    static let groupGap = DT.Space.s12
    var leadingInset: CGFloat = HeaderBar.crumbInset {
        didSet { if leadingInset != oldValue { leading?.constant = leadingInset; fitTrail() } }
    }
    private var leading: NSLayoutConstraint?
    private let status = MStatusDot(.idle)
    private let project = label("", DT.font(.body), DT.muted)
    private let slash = label("/", DT.font(.body), DT.muted)
    private let name = label("", DT.font(.body, .semibold), DT.text)
    private let account: MChip = {
        let c = MChip("")
        c.targetHeight = DT.Size.iconButton
        return c
    }()
    private var accountId: String??
    /// G1: the session's branch and pull request (GitStatus.swift), just before the account chip.
    let git = GitChips()
    /// The trailing slot: git, then the account chip. Anchored to the page icons, so either filling in
    /// later (git loads off the main thread) moves nothing else.
    private let trail = NSStackView()
    /// The session the crumb shows (a title change for the same one is a rename).
    private var shownTab: UUID?
    private let crumb = NSStackView()

    /// The crumb's left edge in window coordinates (the sidebar slide moves it).
    var crumbWindowX: CGFloat { crumb.convert(crumb.bounds, to: nil).minX }
    private static let crumbSlideKey = "mochi.crumbSlide"

    /// Slides the crumb horizontally on its layer, with the sidebar (MainWindow's slide). `dx`: from its place
    /// with the sidebar open to the one with it closed; it runs from fraction `from` of that to `to`, and holds
    /// there until `endSlide()` when that is the closed place.
    func slideCrumb(by dx: CGFloat, from: CGFloat, to: CGFloat, curve: CAMediaTimingFunction) {
        guard abs(dx) >= 0.5, let l = crumb.layer else { return }
        MMotion.run(l, "position.x", from: Double(dx * from), to: Double(dx * to), duration: DT.Motion.panel, curve: curve,
                    additive: true, hold: to != 0, key: Self.crumbSlideKey)
    }

    func endSlide() { crumb.layer?.removeAnimation(forKey: Self.crumbSlideKey) }
    /// The side panel's pages, in the panel's order (R5).
    /// The page icons; the selection wash slides between them (MSelectionStack, review v11 #11).
    private let panelTabs = MSelectionStack()
    private var panelButtons: [(tab: SidePanelTab, button: MIconButton)] = []
    /// The page on screen (nil: the panel is closed).
    private var selectedPanel: String?

    /// The pages that fold into the "…" menu when the bar is narrow: the two opened least (DESIGN.md §4
    /// "Title bar"). Their ⌥⌘ shortcuts work either way.
    static let overflowPages: Set<String> = ["tasks", "pr"]
    /// The crumb and the trailing slot get at least this much room before the pages fold (a typical crumb with
    /// a 120 pt name, a branch chip with Ship, and an account chip, at 12 pt apart).
    static let comfortableRoom: CGFloat = 600
    /// "…": the folded pages, as a menu. Lit (and badged) when the page on screen (or Tasks' badge) is in it.
    private lazy var overflowButton: MIconButton = {
        let b = MIconButton("ellipsis", label: "More pages") { [weak self] in self?.openOverflow() }
        b.setAccessibilityIdentifier("panel.more")
        b.accessibilityRoleValue = .menuButton
        b.drawsSelection = false
        b.isHidden = true
        return b
    }()
    /// The folded state (`fitTrail`).
    private var panelsFolded = false

    init() {
        super.init(fill: DT.bg, edges: [])
        // QA A-2: the name is the last thing to go. The crumb truncates (name, then project) instead of resisting
        // at the required priority (NSStackView's default), which broke the crumb's limit and ran it under the
        // chips; the chips don't squeeze at all (a squeezed GitChips spills its chips sideways): `fitTrail`
        // folds the rare pages, compacts the account chip to its avatar and then drops the git chips when the
        // name would get too narrow.
        name.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        project.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        crumb.setClippingResistancePriority(.defaultLow + 1, for: .horizontal)
        git.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        git.targetHeight = DT.Size.iconButton
        git.isHidden = true
        for v in [status, project, slash, name] as [NSView] { crumb.addArrangedSubview(v) }
        crumb.spacing = DT.Space.s8
        crumb.setCustomSpacing(DT.Space.s4, after: status)
        // Icon buttons 4 apart, as in every tab strip (DESIGN.md §3 MTabStrip).
        panelTabs.spacing = Self.itemGap
        panelTabs.detachesHiddenViews = true
        panelTabs.setAccessibilityElement(true)
        panelTabs.setAccessibilityRole(.tabGroup)
        panelTabs.setAccessibilityLabel("Side panel")
        panelTabs.addArrangedSubview(overflowButton)
        for v in [crumb, panelTabs] {
            v.orientation = .horizontal
            v.alignment = .centerY
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        panelTabs.setHuggingPriority(.required, for: .horizontal)
        // V11 #27: the account chip has its own slot at the trailing end, before the page icons, so it stays
        // put when Claude renames the session or a shell (no chip) is selected. G1's git chips sit just
        // before it in the same slot, a group of their own. The crumb runs up to the slot.
        trail.orientation = .horizontal
        trail.alignment = .centerY
        trail.spacing = Self.groupGap
        trail.detachesHiddenViews = true
        trail.setHuggingPriority(.required, for: .horizontal)
        trail.addArrangedSubview(git)
        trail.addArrangedSubview(account)
        trail.translatesAutoresizingMaskIntoConstraints = false
        addSubview(trail)
        git.onResize = { [weak self] in self?.updateTrail(); self?.fitTrail() }
        let leading = crumb.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leadingInset)
        self.leading = leading
        crumbToAccount = crumb.trailingAnchor.constraint(lessThanOrEqualTo: trail.leadingAnchor, constant: -Self.groupGap)
        crumbToTabs = crumb.trailingAnchor.constraint(lessThanOrEqualTo: panelTabs.leadingAnchor, constant: -Self.groupGap)
        NSLayoutConstraint.activate([
            leading,
            crumb.centerYAnchor.constraint(equalTo: centerYAnchor),
            crumbToTabs!,
            trail.trailingAnchor.constraint(equalTo: panelTabs.leadingAnchor, constant: -Self.groupGap),
            trail.centerYAnchor.constraint(equalTo: centerYAnchor),
            panelTabs.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.groupGap),
            panelTabs.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        update(nil)
    }

    /// The crumb's trailing limit: the trailing slot when anything in it shows, else the page icons.
    private var crumbToAccount: NSLayoutConstraint?
    private var crumbToTabs: NSLayoutConstraint?
    /// The git chips show in single view only (split panes carry their own).
    private var gitWanted = false

    private func setAccountShown(_ shown: Bool) {
        Self.setHidden([account], !shown)
        updateTrail()
    }

    /// Room the name keeps before the chips give way (QA A-2), or its whole width when shorter.
    static let minNameWidth: CGFloat = 120
    /// The git chips don't fit beside the name's minimum (`fitTrail`).
    private var gitSqueezed = false
    /// The account chip shows its avatar only (`fitTrail`).
    private var accountCompact = false
    private var accountName = ""

    /// The page icons' width with every page showing, or with the rare ones folded into "…".
    private func panelTabsWidth(folded: Bool) -> CGFloat {
        let all = panelButtons.count
        let rare = panelButtons.filter { Self.overflowPages.contains($0.tab.id) }.count
        let n = folded && rare > 0 ? all - rare + 1 : all
        return n > 0 ? CGFloat(n) * DT.Size.iconButton + CGFloat(n - 1) * Self.itemGap : 0
    }

    /// The width under which the rare pages fold: the leading inset, the comfortable room, and every page.
    /// It depends on the bar's width alone, never on the session shown, so switching sessions never moves
    /// the page icons.
    var overflowWidth: CGFloat {
        leadingInset + Self.comfortableRoom + Self.groupGap + panelTabsWidth(folded: false) + Self.groupGap
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        super.setFrameSize(newSize)
        if changed { fitTrail() }
    }

    /// Decides what the bar shows at this width: every page, or the rare ones folded into "…" (from the
    /// bar's width alone); then, from the measured widths, everything in the trailing slot; the account chip
    /// as just its avatar; then no git chips. The crumb takes the rest and truncates, name last.
    private func fitTrail() {
        let fold = bounds.width > 0 && bounds.width < overflowWidth
        if fold != panelsFolded {
            panelsFolded = fold
            applyPanelFold()
        }
        let wantsGit = gitWanted && git.hasContent
        let hasAccount = !account.isHidden
        var compact = false, squeezed = false
        if (wantsGit || hasAccount), !name.isHidden, bounds.width > 0 {
            let gap = Self.groupGap, spacing = DT.Space.s8
            let room = bounds.width - leadingInset - gap - gap - panelTabsWidth(folded: panelsFolded) - gap
            let fixed = status.intrinsicContentSize.width + DT.Space.s4 + project.intrinsicContentSize.width + spacing
                + slash.intrinsicContentSize.width + spacing
            let crumbMin = fixed + min(name.intrinsicContentSize.width, Self.minNameWidth)
            let gitW = wantsGit ? git.intrinsicContentSize.width : 0
            let target = account.targetHeight
            let fullAccount = hasAccount ? MChip.width(text: accountName, avatar: true, target: target) : 0
            let smallAccount = hasAccount ? MChip.width(text: "", avatar: true, target: target) : 0
            func trail(_ g: CGFloat, _ a: CGFloat) -> CGFloat { g + a + (g > 0 && a > 0 ? gap : 0) }
            if crumbMin + trail(gitW, fullAccount) > room {
                compact = hasAccount
                if crumbMin + trail(gitW, smallAccount) > room { squeezed = wantsGit }
            }
        }
        if compact != accountCompact {
            accountCompact = compact
            account.text = compact ? "" : accountName
            account.toolTip = compact ? accountName : nil
        }
        if squeezed != gitSqueezed {
            gitSqueezed = squeezed
            updateTrail()
        }
    }

    private func updateTrail() {
        Self.setHidden([git], !(gitWanted && git.hasContent) || gitSqueezed)
        let shown = !account.isHidden || !git.isHidden
        guard crumbToAccount?.isActive != shown else { return }
        // Deactivate first so the two limits never both hold.
        if shown { crumbToTabs?.isActive = false; crumbToAccount?.isActive = true }
        else { crumbToAccount?.isActive = false; crumbToTabs?.isActive = true }
    }

    /// The panel's pages (rebuilt only when the set changes, at start-up), their badges, and the page on
    /// screen: `selected` nil = the panel is closed and no icon is lit.
    func setPanelTabs(_ tabs: [SidePanelTab], selected: String?) {
        if panelButtons.map(\.tab.id) != tabs.map(\.id) {
            panelButtons.forEach { $0.button.removeFromSuperview() }
            panelButtons = tabs.enumerated().map { i, tab in
                let b = MIconButton(tab.symbol, label: Self.tabLabel(tab, i)) { [weak self] in
                    self?.onPickPanelTab?(tab.id)
                }
                b.setAccessibilityIdentifier("panel." + tab.id)
                b.accessibilityRoleValue = .radioButton
                b.drawsSelection = false
                panelTabs.insertArrangedSubview(b, at: i)
                return (tab, b)
            }
            fitTrail()
        }
        for (i, tab) in tabs.enumerated() {
            panelButtons[i].tab = tab
            let b = panelButtons[i].button
            let on = tab.id == selected
            if b.isSelected != on { b.isSelected = on }
            if b.badge != tab.badge { b.badge = tab.badge }
        }
        selectedPanel = selected
        applyPanelFold()
    }

    private static func tabLabel(_ tab: SidePanelTab, _ i: Int) -> String {
        i < 9 ? "\(tab.title) (⌥⌘\(i + 1))" : tab.title
    }

    /// Shows or folds the rare pages, and puts the selection wash (and Tasks' badge) on "…" while what it
    /// stands for is folded into it.
    private func applyPanelFold() {
        let folded = panelButtons.filter { Self.overflowPages.contains($0.tab.id) }
        let fold = panelsFolded && !folded.isEmpty
        for p in folded where p.button.isHidden != fold { p.button.isHidden = fold }
        if overflowButton.isHidden == fold { overflowButton.isHidden = !fold }
        let inMenu = fold && folded.contains { $0.tab.id == selectedPanel }
        if overflowButton.isSelected != inMenu { overflowButton.isSelected = inMenu }
        let badge = fold ? folded.lazy.compactMap(\.tab.badge).first : nil
        if overflowButton.badge != badge { overflowButton.badge = badge }
        let label = "More pages: " + folded.map(\.tab.title).joined(separator: ", ")
        if overflowButton.accessibilityText != label { overflowButton.accessibilityText = label; overflowButton.toolTip = label }
        panelTabs.selectedView = inMenu ? overflowButton : panelButtons.first { $0.tab.id == selectedPanel }?.button
    }

    /// The "…" menu: the folded pages with their shortcuts; the one on screen is lit, as its icon would be.
    private func openOverflow() {
        let rows: [MMenu.Item] = panelButtons.enumerated().compactMap { i, p in
            guard Self.overflowPages.contains(p.tab.id) else { return nil }
            let row = MMenuRow(p.tab.title, symbol: p.tab.symbol, shortcut: i < 9 ? "⌥⌘\(i + 1)" : nil) { [weak self] in
                self?.onPickPanelTab?(p.tab.id)
            }
            if let badge = p.tab.badge { row.accessories = [MStatusDot(.color(badge))] + row.accessories }
            row.isSelected = p.tab.id == selectedPanel
            return .row(row)
        }
        MMenu(rows).present(from: overflowButton, alignTrailing: true)
    }

    /// The page icon for `id` (debug socket and tests).
    func panelButton(_ id: String) -> MIconButton? { panelButtons.first { $0.tab.id == id }?.button }

    /// The page icons on screen, in order ("more" for "…"): debug socket.
    var visiblePanelIds: [String] {
        panelTabs.arrangedSubviews.filter { !$0.isHidden }.map { v in
            v === overflowButton ? "more" : panelButtons.first { $0.button === v }?.tab.id ?? "?"
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    private static func setHidden(_ views: [NSView], _ hidden: Bool) {
        for v in views where v.isHidden != hidden { v.isHidden = hidden }
    }

    /// `split`: the stage shows 2+ panes, whose headers carry the session; the bar keeps only the project.
    func update(_ tab: TerminalTab?, split: Bool = false) {
        guard let tab else {
            // No wordmark (V1) and no page icons (QA R-12: no side panel without a session): the bar is empty.
            Self.setHidden([status, project, slash, name, panelTabs], true)
            gitWanted = false
            git.show(cwd: nil)
            setAccountShown(false)
            return
        }
        Self.setHidden([panelTabs], false)
        defer { fitTrail() }
        if project.stringValue != tab.folderName { project.stringValue = tab.folderName }
        project.toolTip = split ? Fmt.shortPath(tab.cwd) : nil
        if split {
            Self.setHidden([project], false)
            Self.setHidden([status, slash, name], true)
            gitWanted = false
            setAccountShown(false)
            return
        }
        Self.setHidden([status, project, slash, name], false)
        gitWanted = true
        git.show(cwd: tab.cwd)
        let s = MStatus(tab.state)
        if status.status != s { status.status = s }
        status.toolTip = tab.stateLabel
        let title = tab.title.isEmpty ? (tab.isClaude ? "Claude" : "zsh") : tab.title
        if name.stringValue != title {
            // A rename of the session on screen crossfades; a switch to another session swaps at once.
            if shownTab == tab.id { MMotion.crossfade(name) }
            name.stringValue = title
        }
        shownTab = tab.id
        let a = tab.isClaude ? tab.account : nil
        if accountId != .some(a?.id) {
            accountId = .some(a?.id)
            if let a {
                accountName = a.displayName
                account.text = accountCompact ? "" : accountName
                account.toolTip = accountCompact ? accountName : nil
                account.lead = .avatar(a)
            }
        }
        setAccountShown(a != nil)
    }
}
