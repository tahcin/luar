import AppKit
import Combine

// R12. Accounts (spec 9a, 9b V3): sheet content. A card per account and a detail view per account (with a
// back control inside the sheet).
//
// Data: Store (accounts, usage, tokens), SessionStore (live sessions), each account's .claude.json
// (`oauthAccount` profile fields and `projects` keys only; never credentials) and the past-session index
// for recent sessions. Everything is read while the page is visible and dropped from the subscriptions
// when it's hidden. Built from M* components only, no animations. Rename, colour, order and default are Mochi-side
// preferences (AccountPrefs); account folders are never renamed, since Claude Code ties the login to
// the folder's path.

@MainActor
final class AccountsPage: SheetPage {
    let pageId = "accounts"
    let title = "Accounts"
    let viewController: NSViewController
    /// The sheet's content size (under the 52 pt sheet header).
    var preferredSheetSize: NSSize { NSSize(width: 960, height: 680) }
    private let controller: AccountsViewController?
    /// The new look: the passes (AccountPasses.swift).
    private let passes: PassesController?

    init(env: MainPageEnvironment) {
        let args = CommandLine.arguments
        // Removal guards against temp folders only; see AccountRemoval.selfTest.
        if args.contains("--accounts-selftest") {
            var ok = AccountRemoval.selfTest()
            #if !MOCHI_LEAN
            ok = LoginEvidence.selfTest() && ok
            ok = AutoAwakePolicy.selfTest() && ok
            #endif
            #if DEBUG
            ok = PassChecks.run(env) && ok
            #endif
            exit(ok ? 0 : 1)
        }
        if Look.akari {
            let p = PassesController(env: env)
            (passes, controller, viewController) = (p, nil, p)
            return
        }
        let controller = AccountsViewController(env: env)
        // `--account-detail <n|name>`: open straight on one account (screenshots).
        if let i = args.firstIndex(of: "--account-detail"), i + 1 < args.count { controller.initialDetail = args[i + 1] }
        (self.controller, passes, viewController) = (controller, nil, controller)
    }

    func setVisible(_ visible: Bool) {
        passes?.setVisible(visible)
        controller?.setVisible(visible, sheetSize: preferredSheetSize)
    }

    /// The account whose pass is open.
    func apply(filter: ActivityFilter) { if let id = filter.accountId { passes?.open(id) } }
    var sheetWidth: CGFloat { passes?.sheetWidth ?? preferredSheetSize.width }
    func sheetHeight(_ most: CGFloat) -> CGFloat { min(PassesView.height, most) }
}

// MARK: - Profile (.claude.json)

/// What Mochi shows about an account, from its .claude.json. Only `oauthAccount` profile fields, the
/// cached extra-usage reason and the `projects` keys; never anything of the login itself.
struct AccountProfile: Equatable {
    struct Project: Equatable {
        var path: String
        var exists: Bool
        /// Newest change to its transcripts folder.
        var lastActive: Date?
        var name: String { SessionStore.projectName(path) }
    }

    var signedIn = false
    var email = ""
    var organizationName = ""
    var organizationType = ""
    var organizationRole = ""
    var seatTier = ""
    var billingType = ""
    var userRateLimitTier = ""
    var hasExtraUsageEnabled: Bool?
    var extraUsageDisabledReason = ""
    var accountCreatedAt: Date?
    var projects: [Project] = []

    static func load(_ account: Account) -> AccountProfile {
        var p = AccountProfile()
        guard let json = AccountDiscovery.config(account.configFile) else { return p }
        if let o = json["oauthAccount"] as? [String: Any] {
            func s(_ k: String) -> String { o[k] as? String ?? "" }
            p.signedIn = true
            p.email = s("emailAddress")
            p.organizationName = s("organizationName")
            p.organizationType = s("organizationType")
            p.organizationRole = s("organizationRole")
            p.seatTier = s("seatTier")
            p.billingType = s("billingType")
            p.userRateLimitTier = s("userRateLimitTier")
            p.hasExtraUsageEnabled = o["hasExtraUsageEnabled"] as? Bool
            p.accountCreatedAt = ClaudeDate.parse(o["accountCreatedAt"] as? String)
        }
        p.extraUsageDisabledReason = json["cachedExtraUsageDisabledReason"] as? String ?? ""
        let fm = FileManager.default
        let root = account.dir.appendingPathComponent("projects")
        if let projects = json["projects"] as? [String: Any] {
            p.projects = projects.keys.map { path in
                var st = stat()
                let dir = root.appendingPathComponent(ProjectPaths.encode(path)).path
                let active = stat(dir, &st) == 0 ? Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)) : nil
                return Project(path: path, exists: fm.fileExists(atPath: path), lastActive: active)
            }.sorted {
                switch ($0.lastActive, $1.lastActive) {
                case let (a?, b?): return a > b
                case (_?, nil): return true
                case (nil, _?): return false
                default: return $0.path < $1.path
                }
            }
        }
        return p
    }

    // MARK: Labels

    /// "Team", "Enterprise", "Max", "Pro" from organizationType.
    var planName: String {
        switch organizationType {
        case "claude_team": return "Team"
        case "claude_enterprise": return "Enterprise"
        case "claude_max": return "Max"
        case "claude_pro": return "Pro"
        case "claude_free", "": return ""
        default: return Self.humanize(organizationType.replacingOccurrences(of: "claude_", with: ""))
        }
    }

    /// "Max 5x" etc. from userRateLimitTier.
    var limitsName: String {
        let t = userRateLimitTier.lowercased()
        if t.contains("max_20x") { return "Max 20x" }
        if t.contains("max_5x") { return "Max 5x" }
        if t.contains("pro") { return "Pro" }
        return ""
    }

    /// "Tier 1 seat", "Premium seat".
    var seatName: String {
        guard !seatTier.isEmpty else { return "" }
        let t = seatTier.lowercased()
        if let r = t.range(of: "tier_") { return "Tier \(t[r.upperBound...].replacingOccurrences(of: "_", with: " ")) seat" }
        return Self.humanize(t) + " seat"
    }

    var isTeam: Bool { organizationType == "claude_team" || organizationType == "claude_enterprise" }

    /// Chips under the email: plan, seat, limits.
    var chips: [String] {
        var out: [String] = []
        if isTeam {
            out.append(planName)
            if !seatName.isEmpty { out.append(seatName) }
            if !limitsName.isEmpty { out.append("\(limitsName) limits") }
        } else if !limitsName.isEmpty {
            out.append(limitsName)
        } else if !planName.isEmpty {
            out.append(planName)
        }
        return out
    }

    var roleName: String {
        switch organizationRole {
        case "primary_owner": return "Primary owner"
        case "owner": return "Owner"
        case "admin": return "Admin"
        case "user", "member": return "Member"
        default: return Self.humanize(organizationRole)
        }
    }

    var isAdmin: Bool { ["primary_owner", "owner", "admin"].contains(organizationRole) }

    var billingName: String {
        switch billingType {
        case "stripe_subscription": return "Subscription (card)"
        case "apple_subscription": return "App Store subscription"
        case "google_play_subscription": return "Google Play subscription"
        default: return Self.humanize(billingType)
        }
    }

    var extraUsageText: String {
        guard let on = hasExtraUsageEnabled else { return "" }
        if on { return "On" }
        switch extraUsageDisabledReason {
        case "": return "Off"
        case let r where r.hasPrefix("org"): return "Off · set by the organisation"
        default: return "Off · \(Self.humanize(extraUsageDisabledReason).lowercased())"
        }
    }

    var memberSince: String {
        accountCreatedAt.map { $0.formatted(.dateTime.day().month(.abbreviated).year()) } ?? ""
    }

    static func humanize(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "" : t.prefix(1).uppercased() + t.dropFirst()
    }
}

// MARK: - Controller

@MainActor
final class AccountsViewController: NSViewController {
    enum Mode: Equatable { case grid, detail(String) }

    private let env: MainPageEnvironment
    private lazy var work = AccountWork(env: env) { [weak self] title, why in self?.info(title, why) }
    var initialDetail: String?

    private var mode: Mode = .grid
    private var visible = false
    private var bag = Set<AnyCancellable>()
    private var observers: [NSObjectProtocol] = []
    private var renderScheduled = false
    private var hasRendered = false
    /// What the last render showed: the data part rebuilds the page; the time part (reset countdowns, "5m ago")
    /// only does when nobody is pointing at the grid.
    private var lastKey: (data: String, time: String)?

    /// Kept for the app's life, like the profiles (AccountProfiles): the page is built fresh on every open.
    private static var recentCache: [String: [PastSession]] = [:]
    private var recent: [String: [PastSession]] { get { Self.recentCache } set { Self.recentCache = newValue } }
    private var recentLoading = Set<String>()

    private let root = PageRoot()
    private let scroll = NSScrollView()
    private let doc = PageFlippedView()
    private let column = NSStackView()
    private var grid: CardGridView?
    private var dropBar: DropIndicator?
    /// Holds the keyboard on the detail page so Esc steps back to the grid before it closes the sheet
    /// (review r5 finding 10), like the launcher's resume list.
    private lazy var escCatcher: EscCatcher = {
        let c = EscCatcher()
        c.onEscape = { [weak self] in self?.open(.grid) }
        return c
    }()

    /// Right column of the detail page.
    private static let sideWidth: CGFloat = 320

    init(env: MainPageEnvironment) {
        self.env = env
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        MScroll.install(scroll)
        scroll.borderType = .noBorder
        pin(scroll, in: root)
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.wantsLayer = true   // MMotion.crossfade works on its layer
        scroll.documentView = doc
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
        ])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = DT.Space.s16
        // 24 pt each side of the scroll view: the knob's band (outside the clip) counts toward the right one.
        pin(column, in: doc, insets: NSEdgeInsets(top: DT.Space.s24, left: DT.Space.s24, bottom: DT.Space.s32, right: MScroll.innerTrailing(DT.Space.s24)))
        view = root
    }

    // MARK: Visibility

    func setVisible(_ on: Bool, sheetSize: NSSize) {
        guard on != visible else { return }
        visible = on
        _ = view
        if on {
            root.fitPreviewWindow(sheetSize)
            if let d = initialDetail, mode == .grid {
                initialDetail = nil
                let list = accounts
                if let a = (Int(d).flatMap { n in list.indices.contains(n - 1) ? list[n - 1] : nil })
                    ?? list.first(where: { $0.name == d || AccountPrefs.displayName(for: $0) == d }) {
                    mode = .detail(a.id)
                }
            }
            let poke: (Any) -> Void = { [weak self] _ in self?.scheduleRender() }
            env.store.$accounts.sink(receiveValue: poke).store(in: &bag)
            env.store.$usage.sink(receiveValue: poke).store(in: &bag)
            env.store.$tokens.sink(receiveValue: poke).store(in: &bag)
            env.sessions?.$snapshot.sink(receiveValue: poke).store(in: &bag)
            for name in [AccountPrefs.didChange, AccountLogin.didChange, .mochiSettingsChanged] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.scheduleRender() }
                })
            }
            if case .detail(let id) = mode { loadRecent(id) }
            lastKey = nil
            render()
        } else {
            bag.removeAll()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }
    }

    /// @Published delivers before the property is set: render on the next turn of the run loop, and
    /// coalesce bursts (snapshot updates arrive often).
    private func scheduleRender() {
        guard visible, !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.renderScheduled = false
                if self.visible { self.render() }
            }
        }
    }

    // MARK: Data

    /// Store's accounts in the person's order, minus folders that are already gone (just removed).
    private var accounts: [Account] {
        AccountPrefs.ordered(env.store.accounts.filter { $0.isPrimary || FileManager.default.fileExists(atPath: $0.dir.path) })
    }

    /// Recent sessions for one account: its most recently active projects (from .claude.json keys and
    /// transcript folder times), through the shared past-session index. Off the main thread.
    private func loadRecent(_ id: String) {
        guard !recentLoading.contains(id), let account = env.store.accounts.first(where: { $0.id == id }) else { return }
        recentLoading.insert(id)
        let known = AccountProfiles.of(id)
        DispatchQueue.global(qos: .userInitiated).async {
            let profile = known ?? AccountProfile.load(account)
            let projects = profile.projects.filter { $0.lastActive != nil }.prefix(8)
            var list: [PastSession] = []
            for p in projects { list += SessionStore.pastSessions(forProject: p.path, accounts: [account]) }
            list.sort { $0.modified > $1.modified }
            let top = Array(list.prefix(12))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.recentLoading.remove(id)
                    self.recent[id] = top
                    self.lastKey = nil
                    self.scheduleRender()
                }
            }
        }
    }

    private struct LiveRow: Equatable {
        var name: String
        var project: String
        var status: LiveSession.Status
        var place: String
        var since: Date?
        var sessionId: String?
    }

    private func liveRows(_ account: Account) -> [LiveRow] {
        guard let snap = env.sessions?.snapshot else { return [] }
        var rows = snap.live.filter { $0.accountId == account.id && $0.isClaude && $0.status != .exited }.map {
            LiveRow(name: $0.name, project: $0.projectName, status: $0.status, place: "\(AppName.shown) tab",
                    since: $0.claudeStartedAt, sessionId: $0.claudeSessionId)
        }
        rows += snap.outside.filter { $0.account.id == account.id }.map {
            LiveRow(name: $0.name, project: $0.projectName, status: $0.status,
                    place: $0.app ?? "Outside \(AppName.shown)", since: $0.startedAt, sessionId: $0.sessionId)
        }
        return rows
    }

    private func runningCount(_ account: Account) -> Int {
        if env.sessions != nil { return liveRows(account).count }
        return env.store.sessions[account.id]?.count ?? 0
    }

    // MARK: Render

    private func render() {
        let list = accounts
        // Straight away, not after the coalescing delay: the facts are what the first frame lacked.
        AccountProfiles.refresh(list) { [weak self] in if self?.visible == true { self?.render() } }
        if case .detail(let id) = mode, !list.contains(where: { $0.id == id }) { mode = .grid }
        // Skip rebuilding when nothing visible changed (snapshot updates are frequent).
        let key = renderKey(list)
        if let last = lastKey, last.data == key.data, last.time == key.time || pointerOnGrid { return }
        let dataChanged = lastKey?.data != key.data
        lastKey = key
        // A visible change after the first render (a profile landing, a switch between the grid and a detail
        // page, new sessions, new usage) crossfades from the old page to the new instead of cutting (spec
        // 9b.7). A clock-only rebuild ("5m ago" → "6m ago") swaps in place: a fade there is a blink for
        // nothing (review v11 #2).
        if hasRendered, dataChanged { MMotion.crossfade(doc) }
        hasRendered = true
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        grid = nil
        dropBar = nil
        switch mode {
        case .grid: renderGrid(list)
        case .detail(let id): if let a = list.first(where: { $0.id == id }) { renderDetail(a, all: list) }
        }
    }

    /// A card is hovered or being dragged: a rebuild now would drop that state, so only data changes go through.
    private var pointerOnGrid: Bool {
        if dropBar != nil { return true }
        guard let g = grid, let w = g.window else { return false }
        return g.bounds.contains(g.convert(w.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func renderKey(_ list: [Account]) -> (data: String, time: String) {
        var parts: [String] = ["\(mode)", AccountPrefs.defaultAccountId ?? "-", "\(Int(scroll.contentSize.width))"]
        // The texts that move with the clock, instead of the current minute: the page rebuilds for these only when
        // one of them reads differently.
        var clock: [String] = []
        for a in list {
            if let u = env.store.usage[a.id]?.droppingExpired() {
                clock += ([u.session].compactMap { $0 } + u.weekly).map { $0.resetsAt.map(Fmt.until) ?? "" }
                if u.stale { clock.append(Fmt.ago(u.fetchedAt)) }
            }
            guard case .detail(let id) = mode, id == a.id else { continue }
            if let u = env.store.usage[a.id] { clock.append(Fmt.ago(u.fetchedAt)) }   // "Read …"
            clock += liveRows(a).map { $0.since.map(Fmt.ago) ?? "" }
            clock += (recent[id] ?? []).map { Fmt.ago($0.modified) }
            clock += (AccountProfiles.of(id)?.projects.prefix(12) ?? []).map { $0.lastActive.map(Fmt.ago) ?? "" }
        }
        for a in list {
            let u = env.store.usage[a.id]
            let t = env.store.tokens[a.id]
            parts.append([a.id, a.email, a.tier, AccountLogin.problem(for: a)?.rawValue ?? "", AccountPrefs.displayName(for: a), "\(AccountPrefs.paletteIndex(for: a))",
                          // What shows, not when it was read: a reading with the same numbers changes nothing visible.
                          "\(u.map { "\($0.session?.percent ?? -1)/\($0.weekly.map(\.percent))/\($0.stale)" } ?? "")",
                          "\(t?.today.total ?? 0)/\(t?.week.total ?? 0)", "\(liveRows(a))",
                          "\(AccountProfiles.of(a.id).map { "\($0)" } ?? "")"].joined(separator: "|"))
        }
        if case .detail(let id) = mode { parts.append("\(recent[id]?.map(\.id) ?? [])\(recentLoading.contains(id))") }
        return (parts.joined(separator: "\n"), clock.joined(separator: "|"))
    }

    private func addFull(_ v: NSView, to stack: NSStackView? = nil) {
        let s = stack ?? column
        s.addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: s.widthAnchor, constant: -(s.edgeInsets.left + s.edgeInsets.right)).isActive = true
    }

    private var columnWidth: CGFloat { max(320, scroll.contentSize.width - DT.Space.s24 - MScroll.innerTrailing(DT.Space.s24)) }

    // MARK: Grid

    private func renderGrid(_ list: [Account]) {
        let def = AccountPrefs.defaultAccount(in: list).map { AccountPrefs.displayName(for: $0) } ?? "none"
        let intro = label("\(list.count) Claude Code \(list.count == 1 ? "login" : "logins") on this Mac · new sessions start on \(def)",
                          DT.font(.body), DT.muted)
        intro.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // One "Add account": the dashed tile in the grid (the empty state carries its own button). The page has
        // no second, primary one.
        addFull(intro)

        if list.isEmpty {
            let empty = MEmptyState(symbol: "person.crop.circle.badge.plus", title: "No Claude Code logins found",
                                    message: "\(AppName.shown) looks in ~/.claude and ~/.claude-accounts. Add an account to sign in with /login.",
                                    action: ("Add account", { [weak self] in self?.addAccount() }))
            empty.heightAnchor.constraint(equalToConstant: DT.Size.row * 8).isActive = true
            addFull(empty)
        }

        let g = CardGridView()
        var cards: [NSView] = []
        for a in list {
            let card = AccountCardView(model: cardModel(a, all: list))
            card.onLogin = { [weak self] in self?.logIn(a) }
            card.onMore = { [weak self] anchor in self?.actionsMenu(for: a, in: list, anchor: anchor).present(from: anchor, alignTrailing: true) }
            card.onClick = { [weak self] in self?.open(.detail(a.id)) }
            card.onDrag = { [weak self, weak card] p in if let card { self?.dragMoved(card, to: p) } }
            card.onDrop = { [weak self] p in self?.dragEnded(a, at: p, in: list) }
            cards.append(card)
        }
        if !list.isEmpty {
            let add = AddAccountCardView()
            add.onClick = { [weak self] in self?.addAccount() }
            cards.append(add)
        }
        g.set(cards, accountCount: list.count)
        addFull(g)
        grid = g

        // A readable measure (≤ 560 pt): the label sits at the leading edge of a full-width row, because a stack
        // that aligns by width would stretch the label itself.
        let note = wrapping("Names, colours, order and the default account are \(AppName.shown)'s own settings. Account folders are never renamed: Claude Code keys each login to its folder's path, and the claude picker in Terminal keeps using folder names.",
                            DT.font(.footnote), DT.muted, width: min(columnWidth, DT.Space.s32 * 17 + DT.Space.s16))
        let noteRow = NSView()
        noteRow.addSubview(note)
        NSLayoutConstraint.activate([
            note.leadingAnchor.constraint(equalTo: noteRow.leadingAnchor),
            note.topAnchor.constraint(equalTo: noteRow.topAnchor),
            note.bottomAnchor.constraint(equalTo: noteRow.bottomAnchor),
        ])
        addFull(noteRow)
    }

    private func cardModel(_ a: Account, all: [Account]) -> AccountCardView.Model {
        let p = AccountProfiles.of(a.id)
        let usage = env.store.usage[a.id]?.droppingExpired()
        let tokens = env.store.tokens[a.id] ?? AccountTokens()
        var rows: [(String, String)] = []
        if let p, p.signedIn {
            if !p.organizationName.isEmpty {
                rows.append(("Organisation", [p.organizationName, p.roleName].filter { !$0.isEmpty }.joined(separator: " · ")))
            }
            if !p.billingName.isEmpty { rows.append(("Billing", p.billingName)) }
            if !p.extraUsageText.isEmpty { rows.append(("Extra usage", p.extraUsageText)) }
            if !p.memberSince.isEmpty { rows.append(("Member since", p.memberSince)) }
        }
        var note: String?
        if let usage, usage.stale { note = "as of \(Fmt.ago(usage.fetchedAt))" }
        let email = p?.email.isEmpty == false ? p!.email : (a.email.isEmpty ? "Not signed in. Run /login in a session on this account." : a.email)
        return AccountCardView.Model(
            account: a, name: AccountPrefs.displayName(for: a), folder: Self.folder(a),
            email: email, color: AccountPrefs.color(for: a),
            isDefault: AccountPrefs.isDefault(a, in: all), isPrimary: a.isPrimary,
            chips: p?.chips ?? (a.tier.isEmpty ? [] : [a.tier]), rows: rows,
            session: usage?.session, weekly: usage.flatMap { u in u.weekly.first { $0.label == "Weekly" } ?? u.weekly.first },
            usageNote: note, login: AccountLogin.problem(for: a),
            running: runningCount(a), today: tokens.today.total, week: tokens.week.total)
    }

    private static func folder(_ a: Account) -> String { AccountWork.folder(a) }

    // MARK: Drag to reorder

    private func dragMoved(_ card: AccountCardView, to point: NSPoint) {
        guard let grid else { return }
        let slot = grid.slot(at: point)
        let bar = dropBar ?? {
            let b = DropIndicator()
            grid.addSubview(b)
            dropBar = b
            return b
        }()
        bar.frame = grid.indicatorFrame(for: slot)
        card.alphaValue = DT.disabledAlpha
    }

    private func dragEnded(_ a: Account, at point: NSPoint?, in list: [Account]) {
        dropBar?.removeFromSuperview()
        dropBar = nil
        guard let grid, let point else { lastKey = nil; render(); return }
        var slot = grid.slot(at: point)
        if let from = list.firstIndex(where: { $0.id == a.id }), slot > from { slot -= 1 }
        lastKey = nil
        AccountPrefs.move(a, to: slot, in: list)   // posts didChange → render
        render()
    }

    // MARK: Detail

    private func open(_ m: Mode) {
        mode = m
        if case .detail(let id) = m { loadRecent(id) }
        lastKey = nil
        render()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        if escCatcher.superview !== root { root.addSubview(escCatcher) }
        if let w = root.window {
            if case .detail = m {
                // Only take the keyboard from the sheet itself or nothing; a field being typed in keeps it.
                if w.firstResponder === w || w.firstResponder is MOverlayHost || w.firstResponder == nil { w.makeFirstResponder(escCatcher) }
            } else if w.firstResponder === escCatcher {
                w.makeFirstResponder(MFocus.overlayHost(of: root))
            }
        }
    }

    private func renderDetail(_ a: Account, all: [Account]) {
        let p = AccountProfiles.of(a.id) ?? AccountProfile()
        let name = AccountPrefs.displayName(for: a)
        let folder = Self.folder(a)

        // Ghost at the content's leading edge: the chevron, not the button's 12 pt padding, lines up with the
        // header's avatar and the cards below (MButton.edgeAlignment; review r2 P3-25).
        let back = MButton("All accounts", style: .ghost, symbol: "chevron.left") { [weak self] in self?.open(.grid) }
        back.edgeAlignment = .leading
        column.addArrangedSubview(back)

        // Header: avatar, name and badges, email; actions on the right.
        let nameRow = NSStackView(views: [label(name, DT.font(.headline, .semibold), DT.text)])
        nameRow.orientation = .horizontal
        nameRow.alignment = .centerY
        nameRow.spacing = DT.Space.s4
        if AccountPrefs.isDefault(a, in: all) { nameRow.addArrangedSubview(MChip("Default", tone: .accent)) }
        if a.isPrimary { nameRow.addArrangedSubview(MChip("Primary", tone: .accent)) }
        nameRow.heightAnchor.constraint(equalToConstant: DT.Size.chip).isActive = true
        for case let c as MChip in nameRow.arrangedSubviews { c.heightAnchor.constraint(equalToConstant: DT.Size.chip).isActive = true }
        let email = p.email.isEmpty ? (a.email.isEmpty ? "Not signed in" : a.email) : p.email
        let sub = label("\(email)  ·  \(folder)", DT.font(.body), DT.muted)
        sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let titles = NSStackView(views: [nameRow, sub])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = DT.Space.s4
        titles.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let viewActivity = MButton("View activity") { [weak self] in self?.env.showPage?("activity", ActivityFilter(accountId: a.id)) }
        let web = MButton("Open on claude.ai")
        web.trailingSymbol = "chevron.down"
        web.onClick = { [weak self, weak web] in
            guard let self, let web else { return }
            self.claudeAiMenu().present(from: web, alignTrailing: true)
        }
        let more = MIconButton("ellipsis", label: "Account actions")
        more.onClick = { [weak self, weak more] in
            guard let self, let more else { return }
            self.actionsMenu(for: a, in: all, detail: true, anchor: more).present(from: more, alignTrailing: true)
        }
        let login = AccountLogin.problem(for: a)
        if let login { nameRow.addArrangedSubview(MChip(login.title, tone: .danger)) }
        let logIn = login.map { _ in MButton("Log in", style: .primary) { [weak self] in self?.logIn(a) } }
        let header = NSStackView(views: [MAvatar(a, size: DT.Size.avatarLarge), titles, NSView(), viewActivity, web] + [logIn].compactMap { $0 } + [more])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = DT.Space.s8
        header.setCustomSpacing(DT.Space.s12, after: header.arrangedSubviews[0])
        addFull(header)

        // Two columns: activity on the left, the profile on the right.
        let left = NSStackView()
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = DT.Space.s16
        let right = NSStackView()
        right.orientation = .vertical
        right.alignment = .leading
        right.spacing = DT.Space.s16
        let body = NSStackView(views: [left, right])
        body.orientation = .horizontal
        body.alignment = .top
        body.spacing = DT.Space.s16
        body.distribution = .fill
        right.widthAnchor.constraint(equalToConstant: Self.sideWidth).isActive = true
        // Each column hugs its cards: the shorter one must not stretch its first card to the other's height.
        for col in [left, right] { col.setHuggingPriority(.defaultHigh, for: .vertical) }
        addFull(body)
        let leftWidth = columnWidth - Self.sideWidth - DT.Space.s16
        let sideText = Self.sideWidth - DT.Space.s16 * 2
        let leftText = leftWidth - DT.Space.s16 * 2

        // Limits and tokens.
        let limits = DetailCard(title: "Limits and tokens")
        let usage = env.store.usage[a.id]?.droppingExpired()
        let color = AccountPrefs.color(for: a)
        if let usage, usage.session != nil || !usage.weekly.isEmpty {
            for l in [usage.session].compactMap({ $0 }) + usage.weekly {
                limits.addPadded(LimitView(limit: l, color: color, long: true))
            }
            if usage.stale {
                // 16 above the token tiles, like every gap between a card's blocks (review r3 P3-13).
                limits.addPadded(wrapping("Read \(Fmt.ago(usage.fetchedAt)). A new number comes with Claude's next answer in a session started from \(AppName.shown).", DT.font(.footnote), DT.muted, width: leftText))
            }
        } else {
            limits.addPadded(wrapping("No usage numbers yet. They come with the next session on this account started from \(AppName.shown).",
                                      DT.font(.body), DT.muted, width: leftText))
        }
        let t = env.store.tokens[a.id] ?? AccountTokens()
        limits.addPadded(TokenTiles([(Fmt.compact(t.today.total), "tokens today"), (Fmt.compact(t.week.total), "last 7 days"),
                                     (Fmt.compact(t.all.total), "all time")]), gapBefore: DT.Space.s8)
        addFull(limits, to: left)

        // Sessions running now.
        let liveCard = DetailCard(title: "Running now", count: liveRows(a).isEmpty ? nil : liveRows(a).count)
        let live = liveRows(a)
        if live.isEmpty {
            liveCard.addRow(Self.note("No sessions running on this account."))
        } else {
            for r in live {
                let status: MStatus = r.status == .working ? .working : r.status == .waiting ? .waiting : .idle
                let sub = [r.project, r.place, r.since.map { "started \(Fmt.ago($0))" }].compactMap { $0 }.joined(separator: " · ")
                let row = MRow(r.name, subtitle: sub, leading: .status(status))
                row.style = .double
                liveCard.addRow(row)
            }
        }
        addFull(liveCard, to: left)

        // Recent sessions.
        let recentCard = DetailCard(title: "Recent sessions")
        let liveIds = Set(live.compactMap(\.sessionId))
        if let rec = recent[a.id] {
            if rec.isEmpty { recentCard.addRow(Self.note("No past sessions found.")) }
            for s in rec {
                let title = (s.title ?? s.firstPrompt ?? "Untitled session").replacingOccurrences(of: "\n", with: " ")
                let row = MRow(title, subtitle: "\(SessionStore.projectName(s.cwd)) · \(Fmt.ago(s.modified))")
                row.style = .double
                let isLive = s.isLive || liveIds.contains(s.sessionId)
                row.accessories = [isLive ? MChip("Running", lead: .status(.done))
                    : MButton("Resume") { [weak self] in
                        self?.openTab(Launch(kind: .claude(resume: s.sessionId), cwd: s.cwd,
                                             configDir: a.isPrimary ? nil : a.dir.path), a)
                    }]
                recentCard.addRow(row)
            }
        } else {
            recentCard.addRow(Self.note("Loading…"))
        }
        addFull(recentCard, to: left)

        // Projects (.claude.json `projects` keys).
        let projects = DetailCard(title: "Projects", count: p.projects.isEmpty ? nil : p.projects.count)
        if p.projects.isEmpty { projects.addRow(Self.note("No projects yet.")) }
        let shown = p.projects.prefix(12)
        for proj in shown {
            let path = (proj.path as NSString).abbreviatingWithTildeInPath
            let sub = proj.exists ? (proj.lastActive.map { "\(path) · \(Fmt.ago($0))" } ?? path) : "\(path) · folder missing"
            let row = MRow(proj.name, subtitle: sub, leading: .symbol("folder"))
            row.style = .double
            row.isDimmed = !proj.exists
            if proj.exists {
                row.accessories = [MButton("New session") { [weak self] in
                    self?.openTab(Launch(kind: .claude(resume: nil), cwd: proj.path, configDir: a.isPrimary ? nil : a.dir.path), a)
                }]
                row.accessoriesOnHover = true
            }
            projects.addRow(row)
        }
        if p.projects.count > shown.count { projects.addRow(Self.note("and \(p.projects.count - shown.count) more")) }
        addFull(projects, to: left)

        // Profile.
        let details = DetailCard(title: "Account")
        var info: [(String, String)] = [("Display name", name), ("Folder", folder)]
        if p.signedIn {
            info.append(("Email", p.email))
            // The plan is in the Team card (and the account card's chips); not a third time here (review r3 P3-13).
            if !p.billingName.isEmpty { info.append(("Billing", p.billingName)) }
            if !p.extraUsageText.isEmpty { info.append(("Extra usage", p.extraUsageText)) }
            if !p.memberSince.isEmpty { info.append(("Member since", p.memberSince)) }
        } else {
            info.append(("Sign-in", "Not signed in"))
        }
        for (k, v) in info where !v.isEmpty { details.addPadded(InfoRow(k, v)) }
        details.addPadded(wrapping("Display name in \(AppName.shown) only. The folder keeps its name, so the claude picker in Terminal still shows “\(a.name)”.",
                                   DT.font(.footnote), DT.muted, width: sideText))
        addFull(details, to: right)

        // Team.
        let team = DetailCard(title: "Team")
        if p.isTeam || !p.organizationName.isEmpty {
            team.addPadded(InfoRow("Organisation", p.organizationName.isEmpty ? "Unnamed" : p.organizationName))
            if !p.planName.isEmpty { team.addPadded(InfoRow("Plan", p.planName)) }
            if !p.roleName.isEmpty { team.addPadded(InfoRow("Your role", p.roleName)) }
            if !p.seatName.isEmpty { team.addPadded(InfoRow("Your seat", p.seatName)) }
            team.addPadded(wrapping("Members, seats and invites are managed on claude.ai. \(AppName.shown) can't list team members: there's no local data or API for it.",
                                    DT.font(.footnote), DT.muted, width: sideText))
            var links: [NSView] = []
            if p.isAdmin {
                links.append(MButton("Members & invites") { Self.openWeb("https://claude.ai/admin-settings/organization") })
            }
            links.append(MButton("Billing & seats") { Self.openWeb("https://claude.ai/settings/billing") })
            let row = NSStackView(views: links + [NSView()])
            row.orientation = .horizontal
            row.spacing = DT.Space.s8
            team.addPadded(row)
        } else {
            team.addPadded(wrapping(p.signedIn ? "A personal plan: no organisation." : "Sign in to see the organisation.",
                                    DT.font(.body), DT.muted, width: sideText))
        }
        addFull(team, to: right)

        // Activity heatmap, filtered to this account.
        let activity = DetailCard(title: "Activity")
        let heat = ActivityHeatmapView(filter: ActivityFilter(accountId: a.id))
        heat.onSelectDay = { [weak self] _ in self?.env.showPage?("activity", ActivityFilter(accountId: a.id)) }
        activity.addPadded(heat)
        let open = NSStackView(views: [MButton("View activity") { [weak self] in
            self?.env.showPage?("activity", ActivityFilter(accountId: a.id))
        }, NSView()])
        open.orientation = .horizontal
        activity.addPadded(open)
        addFull(activity, to: right)

        // Whatever height the taller column adds goes to a spacer at the bottom of each column.
        for col in [left, right] {
            let spacer = NSView()
            spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
            spacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .vertical)
            col.addArrangedSubview(spacer)
        }
    }

    /// A quiet, non-interactive row for empty lists inside a card.
    private static func note(_ text: String) -> MRow {
        let r = MRow(text)
        r.isDimmed = true
        return r
    }

    // MARK: Actions

    private static func openWeb(_ s: String) {
        if let url = URL(string: s) { OpenRouter.open(.web(url)) }
    }

    private func claudeAiMenu() -> MMenu {
        MMenu([
            .header("Opens in your browser, as its signed-in account"),
            .row(MMenuRow("Settings", symbol: "gearshape") { Self.openWeb("https://claude.ai/settings/general") }),
            .row(MMenuRow("Usage", symbol: "chart.bar") { Self.openWeb("https://claude.ai/settings/usage") }),
            .row(MMenuRow("Billing", symbol: "creditcard") { Self.openWeb("https://claude.ai/settings/billing") }),
        ], width: 300)
    }

    /// The account's actions. "Colour…" and "Open on claude.ai…" open a second menu at the same anchor.
    private func actionsMenu(for a: Account, in list: [Account], detail: Bool = false, anchor: NSView) -> MMenu {
        var items: [MMenu.Item] = []
        weak var anchorBox = anchor
        if !detail { items.append(.row(MMenuRow("Open details", symbol: "rectangle.portrait.and.arrow.right") { [weak self] in self?.open(.detail(a.id)) })) }
        items.append(.row(MMenuRow("Rename…", symbol: "pencil") { [weak self] in self?.rename(a) }))
        let isDefault = AccountPrefs.isDefault(a, in: list)
        items.append(.row(MMenuRow(isDefault ? "Default for new sessions" : "Set as default", symbol: isDefault ? "checkmark" : "star",
                                   enabled: !isDefault) { AccountPrefs.defaultAccountId = a.id }))
        items.append(.row(MMenuRow("Colour…", symbol: "paintpalette") { [weak self] in
            guard let self, let anchor = anchorBox else { return }
            self.colourMenu(for: a).present(from: anchor, alignTrailing: true)
        }))
        let idx = list.firstIndex(where: { $0.id == a.id }) ?? 0
        items.append(.separator)
        items.append(.row(MMenuRow("Move earlier", symbol: "arrow.left", enabled: idx > 0) { AccountPrefs.move(a, to: idx - 1, in: list) }))
        items.append(.row(MMenuRow("Move later", symbol: "arrow.right", enabled: idx < list.count - 1) { AccountPrefs.move(a, to: idx + 1, in: list) }))
        items.append(.separator)
        items.append(.row(MMenuRow("Open on claude.ai…", symbol: "safari") { [weak self] in
            guard let self, let anchor = anchorBox else { return }
            self.claudeAiMenu().present(from: anchor, alignTrailing: true)
        }))
        items.append(.row(MMenuRow("Show folder in Finder", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([a.dir]) }))
        items.append(.separator)
        let remove = MMenuRow(a.isPrimary ? "Remove (not possible for ~/.claude)" : "Remove…", symbol: "trash", destructive: !a.isPrimary,
                              enabled: !a.isPrimary) { [weak self] in self?.confirmRemove(a) }
        if a.isPrimary { remove.toolTip = "The primary account lives in ~/.claude and can't be removed from \(AppName.shown)." }
        items.append(.row(remove))
        return MMenu(items, width: 280)
    }

    private func colourMenu(for a: Account) -> MMenu {
        let current = AccountPrefs.paletteIndex(for: a)
        let rows: [MMenu.Item] = Palette.all.indices.map { i in
            let r = MMenuRow(AccountPrefs.paletteNames[safe: i] ?? "Colour \(i + 1)") { AccountPrefs.setPaletteIndex(i, for: a) }
            r.leading = .view(MStatusDot(.color(NSColor(Palette.all[i].accent))))
            if i == current { r.detail = "Current" }
            return .row(r)
        }
        return MMenu([.header("Colour")] + rows, width: 220)
    }

    private func info(_ title: String, _ text: String) {
        PageDialog.present(in: root, title: title, message: text, buttons: [("OK", .primary)]) { _, _ in }
    }

    private func rename(_ a: Account) {
        let folder = Self.folder(a)
        var buttons: [(String, MButton.Style)] = [("Cancel", .secondary)]
        let hasCustom = AccountPrefs.customName(for: a) != nil
        if hasCustom { buttons.append(("Use “\(a.name)”", .secondary)) }
        buttons.append(("Rename", .primary))
        PageDialog.present(in: root, title: "Display name in \(AppName.shown)",
                           message: "Only \(AppName.shown) uses this name. The folder stays \(folder), and the claude picker in Terminal keeps calling it “\(a.name)”: renaming the folder would sign the account out.",
                           field: (AccountPrefs.displayName(for: a), a.name), buttons: buttons) { i, text in
            if i == buttons.count - 1 { AccountPrefs.setDisplayName(text, for: a) }
            else if hasCustom && i == 1 { AccountPrefs.setDisplayName(nil, for: a) }
        }
    }

    private func confirmRemove(_ a: Account) {
        if let failure = AccountRemoval.check(a.dir, isPrimary: a.isPrimary) {
            info("Can't remove this account", failure.description)
            return
        }
        let name = AccountPrefs.displayName(for: a)
        var text = "\(AppName.shown) moves the folder ~/.claude-accounts/\(a.dir.lastPathComponent) to the Trash. It holds this login's transcripts, history and per-account settings. You can put it back from the Trash.\n\nYour Claude account and subscription aren't affected, and \(AppName.shown) doesn't touch the Keychain: the sign-in item stays there."
        let running = runningCount(a)
        if running > 0 {
            text += "\n\n\(running) \(running == 1 ? "session is" : "sessions are") still running on this account. Quit \(running == 1 ? "it" : "them") first."
        }
        PageDialog.present(in: root, title: "Remove “\(name)” from this Mac?", message: text,
                           buttons: [("Cancel", .secondary), ("Move to Trash", .danger)]) { [weak self] i, _ in
            guard i == 1, let self else { return }
            switch AccountRemoval.moveToTrash(a.dir, isPrimary: a.isPrimary) {
            case .success:
                AccountPrefs.forget(a.id)
                if self.mode == .detail(a.id) { self.mode = .grid }
                self.lastKey = nil
                self.render()
            case .failure(let f):
                self.info("Couldn't remove “\(name)”", f.description)
            }
        }
    }

    private func logIn(_ a: Account) { work.logIn(a) }
    private func openTab(_ launch: Launch, _ account: Account?) { work.openTab(launch, account) }

    // MARK: Add account

    private func addAccount() {
        if let why = RealData.refusal(.addAccount, at: Paths.accountsDir.path) { info("Can't add an account here", why); return }
        guard env.openTab != nil else {
            info("Add accounts from \(AppName.shown)'s main window",
                 "Adding an account opens a terminal tab that sets up a folder for it and starts Claude Code there, where you type /login. This preview window can't open tabs.")
            return
        }
        PageDialog.present(in: root, title: "Add a Claude account",
                           message: "\(AppName.shown) opens a tab that creates ~/.claude-accounts/<name> and starts Claude Code there. Type /login and sign in with the other account.\n\nThe name is the folder name, which the claude picker in Terminal shows. It can't be changed later without signing in again; \(AppName.shown)'s display name can.",
                           field: ("", "work"), buttons: [("Cancel", .secondary), ("Continue", .primary)]) { [weak self] i, text in
            guard i == 1, let self else { return }
            let name = text.trimmingCharacters(in: .whitespaces)
            if let problem = self.work.problem(name) {
                self.info("Choose another name", problem)
                return
            }
            self.work.add(name)
        }
    }
}

// MARK: - Grid

/// The insertion mark while dragging a card: a clay pill in the gap.
private final class DropIndicator: NSView {
    override func draw(_ dirtyRect: NSRect) { MDraw.shape(bounds, radius: DT.Radius.pill(bounds.width), fill: DT.accent) }
}

/// Cards in rows, laid out by hand: as many columns as fit at least `minWidth`.
private final class CardGridView: NSView {
    private var cards: [NSView] = []
    private var accountCount = 0
    private static let minWidth: CGFloat = 272
    private let gap = DT.Space.s16
    /// Room for four profile rows, both limits and the footer with 16 pt between the blocks (QA R-7).
    static let cardHeight: CGFloat = DT.Space.s32 * 10 + DT.Space.s16
    /// The Add account tile when it starts a row of its own: a normal-height card, not a full empty card.
    static let addHeight: CGFloat = DT.Size.row * 3
    private lazy var height: NSLayoutConstraint = {
        let c = heightAnchor.constraint(equalToConstant: Self.cardHeight)
        c.isActive = true
        return c
    }()

    override var isFlipped: Bool { true }

    func set(_ views: [NSView], accountCount: Int) {
        cards.forEach { $0.removeFromSuperview() }
        cards = views
        self.accountCount = accountCount
        views.forEach(addSubview)
        _ = height
        needsLayout = true
    }

    private var columns: Int { max(1, Int((bounds.width + gap) / (Self.minWidth + gap))) }
    private var cardWidth: CGFloat { floor((bounds.width - gap * CGFloat(columns - 1)) / CGFloat(columns)) }

    /// The trailing Add tile (after the accounts) sits alone on the last row.
    private var addAlone: Bool { cards.count == accountCount + 1 && accountCount > 0 && accountCount % columns == 0 }

    private func frame(at i: Int) -> NSRect {
        let r = i / columns, c = i % columns
        let h = i == accountCount && addAlone ? Self.addHeight : Self.cardHeight
        return NSRect(x: CGFloat(c) * (cardWidth + gap), y: CGFloat(r) * (Self.cardHeight + gap), width: cardWidth, height: h)
    }

    override func layout() {
        super.layout()
        for (i, v) in cards.enumerated() { v.frame = frame(at: i) }
        let h = cards.indices.last.map { frame(at: $0).maxY } ?? Self.cardHeight
        if height.constant != h { height.constant = h }
    }

    /// Insertion index (0…accountCount) for a point in this view's coordinates.
    func slot(at p: NSPoint) -> Int {
        guard accountCount > 0 else { return 0 }
        var best = 0
        var bestD = CGFloat.greatestFiniteMagnitude
        for i in 0..<accountCount {
            let f = frame(at: i)
            let d = hypot(f.midX - p.x, f.midY - p.y)
            if d < bestD { bestD = d; best = i }
        }
        return p.x > frame(at: best).midX ? best + 1 : best
    }

    /// A thin bar in the gap before slot `i` (after the last card for i == accountCount).
    func indicatorFrame(for i: Int) -> NSRect {
        let w = DT.Size.focusRing
        let f: NSRect, x: CGFloat
        if i < accountCount {
            f = frame(at: i)
            x = f.minX - gap / 2 - w / 2
        } else {
            f = frame(at: max(0, accountCount - 1))
            x = f.maxX + gap / 2 - w / 2
        }
        return NSRect(x: x, y: f.minY + DT.Space.s8, width: w, height: f.height - DT.Space.s16)
    }
}

/// One account as a card (MCard): avatar, name, badges and email; plan chips; profile facts; the two
/// limits; a footer with running sessions and tokens. Click opens the detail page, drag reorders, the
/// "…" button opens the actions menu.
private final class AccountCardView: MCard, MHoverAware {
    struct Model {
        var account: Account
        var name: String
        var folder: String
        var email: String
        var color: NSColor
        var isDefault: Bool
        var isPrimary: Bool
        var chips: [String]
        var rows: [(String, String)]
        var session: Limit?
        var weekly: Limit?
        var usageNote: String?
        var login: LoginProblem?
        var running: Int
        var today: Int
        var week: Int
    }

    var onMore: ((NSView) -> Void)?
    var onLogin: (() -> Void)?
    var onClick: (() -> Void)?
    var onDrag: ((NSPoint) -> Void)?
    var onDrop: ((NSPoint?) -> Void)?
    private let more = MIconButton("ellipsis", label: "Account actions", size: .row)
    private var downAt: NSPoint?
    private var dragging = false
    /// Hover fades in and out (MHoverWash, DESIGN.md §3a); draw(_:) paints it only off screen.
    private var hovered = false { didSet { if hovered != oldValue { wash.show(hovered ? .hover : nil); needsDisplay = true } } }
    private lazy var wash = MHoverWash(self, radius: DT.Radius.card)

    init(model: Model) {
        super.init(fill: DT.panel, border: DT.line)
        let pad = DT.Space.s16

        // Header: avatar, name + badges over email, "…" on the right.
        let nameRow = NSStackView(views: [label(model.name, DT.font(.headline, .semibold), DT.text)])
        nameRow.orientation = .horizontal
        nameRow.alignment = .centerY
        nameRow.spacing = DT.Space.s4
        (nameRow.arrangedSubviews[0] as? NSTextField)?.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if model.isDefault { nameRow.addArrangedSubview(MChip("Default", tone: .accent)) }
        if model.isPrimary { nameRow.addArrangedSubview(MChip("Primary", tone: .accent)) }
        pinToChipHeight(nameRow)
        let email = label(model.email, DT.font(.footnote), DT.muted)
        email.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let names = NSStackView(views: [nameRow, email])
        names.orientation = .vertical
        names.alignment = .leading
        names.spacing = 0
        names.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        more.onClick = { [weak self] in if let self { self.onMore?(self.more) } }
        let head = NSStackView(views: [MAvatar(model.account, size: DT.Size.avatarLarge), names, NSView(), more])
        head.orientation = .horizontal
        head.alignment = .centerY
        head.spacing = DT.Space.s12

        // Plan chips (or the folder when there is no plan).
        let chips: NSView
        if model.chips.isEmpty {
            chips = label(model.folder, DT.font(.mono), DT.muted)
        } else {
            let s = NSStackView(views: model.chips.map { MChip($0) })   // filled neutral: static tags, not outlined like a secondary button (SW-21)
            s.orientation = .horizontal
            s.alignment = .centerY
            s.spacing = DT.Space.s4
            pinToChipHeight(s)
            chips = s
        }

        // Profile facts, up to four.
        let facts = NSStackView(views: model.rows.prefix(model.usageNote == nil && model.login == nil ? 4 : 3).map { InfoRow($0.0, $0.1) })
        facts.orientation = .vertical
        facts.alignment = .leading
        facts.spacing = DT.Space.s8   // rows are 16 tall: a 24 pt pitch here and in the detail cards (review r3 P3-12)

        // Limits.
        let limits: NSView
        if let login = model.login {
            // In the limits' place: old numbers don't matter on an account that can't answer.
            let why = label("Claude can't answer until you log in.", DT.font(.footnote), DT.muted)
            why.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let s = NSStackView(views: [label(login.title, DT.font(.footnote, .medium), DT.danger), why,
                                        MButton("Log in") { [weak self] in self?.onLogin?() }])
            s.orientation = .vertical
            s.alignment = .leading
            s.spacing = DT.Space.s4
            s.setCustomSpacing(DT.Space.s12, after: why)
            limits = s
        } else if model.session == nil && model.weekly == nil {
            limits = label("No usage numbers yet", DT.font(.footnote), DT.muted)
        } else {
            let s = NSStackView(views: [model.session, model.weekly].compactMap { $0 }.map { LimitView(limit: $0, color: model.color, long: false) })
            s.orientation = .vertical
            s.alignment = .leading
            s.spacing = DT.Space.s12
            if let note = model.usageNote, let last = s.arrangedSubviews.last {
                s.setCustomSpacing(DT.Space.s4, after: last)
                s.addArrangedSubview(label("Usage " + note, DT.font(.footnote), DT.muted))
            }
            limits = s
        }

        let top = NSStackView(views: [head, chips, facts])
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = DT.Space.s12
        for v in [head, facts] { v.widthAnchor.constraint(equalTo: top.widthAnchor).isActive = true }
        if let s = limits as? NSStackView { s.arrangedSubviews.compactMap { $0 as? LimitView }.forEach { $0.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true } }

        // Footer: running sessions, tokens, stale note.
        let footer = NSStackView(views: [MStatusDot(model.running > 0 ? .done : .idle),
                                         stat(model.running == 0 ? "No sessions" : "\(model.running) running", nil),
                                         stat(Fmt.compact(model.today), "tokens today"), NSView()])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = DT.Space.s12
        footer.setCustomSpacing(DT.Space.s4, after: footer.arrangedSubviews[0])
        // Two figures fit the card at any width; the week figure is the tooltip (never a truncated number).
        footer.toolTip = "\(Fmt.compact(model.today)) tokens today · \(Fmt.compact(model.week)) this week"
        for v in footer.arrangedSubviews { v.setContentCompressionResistancePriority(.required, for: .horizontal) }
        let divider = MDivider()   // design-lint:allow card footer rule, inside the account card

        for v in [top, limits, divider, footer] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor, constant: pad),
            top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DT.Space.s12),
            limits.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            limits.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            limits.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -pad),
            // 16 pt between the profile facts and the usage block (QA R-7); the fixed card height leaves room.
            {
                let c = limits.topAnchor.constraint(greaterThanOrEqualTo: top.bottomAnchor, constant: pad)
                c.priority = .defaultHigh
                return c
            }(),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -DT.Space.s12),
            // The 8 pt dot is centred in its 16 pt slot, 4 in: start the slot 4 early so the glyph sits on the card's
            // content edge, with the bars and text above (SW-15).
            footer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad - DT.Space.s4),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DT.Space.s12),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(["\(model.name), \(model.email)", model.login?.title].compactMap { $0 }.joined(separator: ", "))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The name row is as tall as a chip whether or not it holds any, so sibling cards line up row for row.
    private func pinToChipHeight(_ row: NSStackView) {
        row.heightAnchor.constraint(equalToConstant: DT.Size.chip).isActive = true
        for case let c as MChip in row.arrangedSubviews { c.heightAnchor.constraint(equalToConstant: DT.Size.chip).isActive = true }
    }

    private func stat(_ value: String, _ caption: String?) -> NSView {
        let s = NSStackView(views: [label(value, DT.font(.footnote, .medium), DT.text)])
        s.spacing = DT.Space.s4
        if let caption { s.addArrangedSubview(label(caption, DT.font(.footnote), DT.muted)) }
        return s
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if hovered, !wash.isLayer { MDraw.shape(bounds, radius: DT.Radius.card, fill: DT.hover) }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); wash.refresh() }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { hovered = p != nil && onClick != nil }   // hover only when clickable

    // MARK: Mouse

    override func mouseDown(with e: NSEvent) { downAt = convert(e.locationInWindow, from: nil); dragging = false }

    override func mouseDragged(with e: NSEvent) {
        guard let downAt else { return }
        let p = convert(e.locationInWindow, from: nil)
        if !dragging && hypot(p.x - downAt.x, p.y - downAt.y) > DT.Space.s4 { dragging = true; NSCursor.closedHand.push() }
        if dragging, let sv = superview { onDrag?(sv.convert(e.locationInWindow, from: nil)) }
    }

    override func mouseUp(with e: NSEvent) {
        defer { downAt = nil; dragging = false }
        if dragging {
            NSCursor.pop()
            onDrop?(superview?.convert(e.locationInWindow, from: nil))
        } else if downAt != nil {
            onClick?()
        }
    }

    override func resetCursorRects() { if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) } }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

/// The last card in the grid: a dashed outline around an empty state; click adds an account.
private final class AddAccountCardView: MCard, MHoverAware {
    var onClick: (() -> Void)?
    private var hovered = false { didSet { if hovered != oldValue { wash.show(hovered ? .hover : nil); needsDisplay = true } } }
    private lazy var wash = MHoverWash(self, radius: DT.Radius.card)

    init() {
        super.init(fill: DT.panel, border: nil)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Add account")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); wash.refresh() }
    override func draw(_ dirtyRect: NSRect) {
        if hovered, !wash.isLayer { MDraw.shape(bounds, radius: DT.Radius.card, fill: DT.hover) }
        let r = DT.Radius.card - DT.Space.hairline / 2
        let path = MDraw.rounded(bounds.insetBy(dx: DT.Space.hairline / 2, dy: DT.Space.hairline / 2), r)
        path.lineWidth = DT.Space.hairline
        path.setLineDash([DT.Space.s4, DT.Space.s4], count: 2, phase: 0)
        DT.line2.setStroke()
        path.stroke()
        // "+ Add account" over one muted line, centred: the same at full card height (sharing a row with
        // account cards) and as the compact tile alone on its row (QA R-7).
        let title = "Add account", message = Self.message
        let tf = DT.font(.headline, .semibold), mf = DT.font(.footnote)
        let icon = MDraw.symbolSize("plus", config: DT.Icon.row)
        let gap = DT.Space.s4
        let titleW = icon.width + gap + MDraw.size(title, tf).width
        let th = ceil(tf.ascender - tf.descender + tf.leading), mh = ceil(mf.ascender - mf.descender + mf.leading)
        let top = ((bounds.height - th - gap - mh) / 2).rounded()
        let x = ((bounds.width - titleW) / 2).rounded()
        MDraw.symbol("plus", config: DT.Icon.row, color: DT.text, in: NSRect(x: x, y: top, width: icon.width, height: th))
        _ = MDraw.text(title, in: NSRect(x: x + icon.width + gap, y: top, width: bounds.width, height: th), font: tf, color: DT.text, middle: true)
        _ = MDraw.text(message, in: NSRect(x: DT.Space.s16, y: top + th + gap, width: bounds.width - DT.Space.s32, height: mh),
                       font: mf, color: DT.muted, align: .center, middle: true)
    }

    static let message = "Opens a tab to sign in a new account"
    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { hovered = p != nil && onClick != nil }   // hover only when clickable
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { onClick?() } }
    override func resetCursorRects() { if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) } }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

// MARK: - Pieces

/// A card on the detail page: MCard with a section header (and count); rows sit in a list inset 8,
/// other content 16 in.
private final class DetailCard: MCard {
    private let stack = NSStackView()

    init(title: String, count: Int? = nil) {
        super.init(fill: DT.panel, border: DT.line)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: DT.Space.s8, left: DT.Space.s8, bottom: DT.Space.s12, right: DT.Space.s8)
        pin(stack, in: self)
        let head = MSectionHeader(title, accessory: count.map { MCounter($0) })
        head.accessoryInset = DT.Space.s8   // the counter ends on the card padding, like the text and bars below (r3 P3-3)
        stack.addArrangedSubview(head)
        head.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -DT.Space.s16).isActive = true
        stack.setCustomSpacing(DT.Space.s4, after: head)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A row (MRow), full width of the list.
    func addRow(_ v: NSView) {
        stack.addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -DT.Space.s16).isActive = true
    }

    /// Other content, 16 from the card edges, 8 below the previous item.
    /// `gapBefore`: extra room above (on top of the 4 + 4 of the holders), for a new block.
    func addPadded(_ v: NSView, gapBefore: CGFloat = 0) {
        if gapBefore > 0, let last = stack.arrangedSubviews.last, last !== stack.arrangedSubviews.first {
            stack.setCustomSpacing(gapBefore, after: last)
        }
        let holder = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: holder.topAnchor, constant: DT.Space.s4),
            v.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -DT.Space.s4),
            v.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: DT.Space.s8),
            v.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -DT.Space.s8),
        ])
        addRow(holder)
    }
}

/// "Label    value" on one line.
private final class InfoRow: NSStackView {
    private static let keyWidth: CGFloat = 96

    init(_ key: String, _ value: String) {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = DT.Space.s8
        heightAnchor.constraint(equalToConstant: DT.Space.s16).isActive = true   // + 8 of padding = the 24 pt pitch
        let k = label(key, DT.font(.footnote), DT.muted)
        k.widthAnchor.constraint(equalToConstant: Self.keyWidth).isActive = true
        let v = label(value, DT.font(.footnote), DT.textSecondary)
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addArrangedSubview(k)
        addArrangedSubview(v)
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// A limit: label, reset and percent on one line, the bar under it. Usage reads the same everywhere it's
/// shown (QA R-6): the `.usage` tone (severity ink), and the percent in a fixed, right-aligned slot with
/// tabular digits so values don't jump.
private final class LimitView: NSStackView {
    init(limit: Limit, color: NSColor, long: Bool) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = DT.Space.s4
        var reset = ""
        if let r = limit.resetsAt { reset = "resets in \(Fmt.until(r))" + (long ? " (\(Fmt.time(r)))" : "") }
        let detail = label(reset, DT.font(.footnote), DT.muted)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let digits = DT.tabular(.footnote, .medium)
        let pct = label("\(Int(limit.percent.rounded()))%" + (long ? " used" : ""), digits, DT.textSecondary)
        pct.alignment = .right
        pct.widthAnchor.constraint(equalToConstant: ceil(MDraw.size("100%" + (long ? " used" : ""), digits).width)).isActive = true
        let line = NSStackView(views: [label(limit.label, DT.font(.footnote, .medium), DT.textSecondary), NSView(), detail, pct])
        line.orientation = .horizontal
        line.spacing = DT.Space.s8
        let bar = MProgressBar(limit.percent / 100, tone: .usage)
        addArrangedSubview(line)
        addArrangedSubview(bar)
        for v in [line, bar] { v.widthAnchor.constraint(equalTo: widthAnchor).isActive = true }
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Today / week / all-time token counts as three quiet stat tiles.
private final class TokenTiles: NSStackView {
    init(_ items: [(String, String)]) {
        super.init(frame: .zero)
        orientation = .horizontal
        distribution = .fillEqually
        spacing = DT.Space.s8
        for (value, caption) in items {
            let tile = MCard(fill: DT.bg)
            let v = NSStackView(views: [label(value, ActivityFmt.tabular(DT.font(.title, .semibold)), DT.text),
                                        label(caption, DT.font(.footnote), DT.muted)])
            v.orientation = .vertical
            v.alignment = .leading
            v.spacing = 0
            v.edgeInsets = NSEdgeInsets(top: DT.Space.s12, left: DT.Space.s12, bottom: DT.Space.s12, right: DT.Space.s12)
            pin(v, in: tile)
            addArrangedSubview(tile)
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/// An invisible responder: Esc runs `onEscape`, everything else goes up the chain (to the sheet).
private final class EscCatcher: NSView {
    var onEscape: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() } else { super.keyDown(with: event) }
    }
}
