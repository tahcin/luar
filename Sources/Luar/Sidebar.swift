import AppKit
import Combine
import Darwin

// The Mochi Terminal sidebar (spec 4, 9b V1/V2, 9b.2; components: docs/DESIGN.md).
//
// Top to bottom: the title-bar row (empty here: the traffic lights and the window's sidebar toggle sit on
// it); one quiet "New session ⌘K" row, the sidebar's only one (R5: right above the projects, person's ask);
// the "Projects" section header with the grouping toggle, which the filter field covers while you type (so
// nothing below moves); the session tree (projects or accounts → sessions → subagents, then "Outside
// Mochi"); and one account menu at the bottom (V2): avatars with usage rings, opening upward into usage
// bars, Usage / Accounts / Activity / Settings, Keep awake and Mochi's own footprint.
//
// Everything is an M* component: rows are MRow (32 pt), headers MSectionHeader, status MStatusDot,
// avatars MAvatar, counts MCounter, the menu sits on MPopover. The old All / Waiting / Working filter
// chips are gone: status dots, unread dots and type-to-filter cover them with less on screen.
//
// Sidebar UX (9b.2): double-click a session to rename it (Mochi-side name, SidebarNames), right-click
// for Rename / Reveal / Archive, click a project to collapse it (remembered), drag projects to reorder
// them (remembered), unread dots on sessions that finished while you were elsewhere, and full keyboard
// navigation while the list has focus (↑ ↓ move, Return opens, ← → collapse and expand, typing filters,
// Esc clears the filter, then returns to the terminal). Session rows are drag sources (R3): drop one on the
// terminal stage to split with it or to show it in a pane (TerminalStage, SessionDrag). Plain shell tabs
// show unread too: a semibold title once they printed something while you were elsewhere (TabsModel).
//
// Worktrees (G4, GitWorktree.swift): a session in a git worktree sits under its repository's project, with
// the branch as a quiet subtitle ("merged · " in front once it is); right-click › "Remove worktree and branch…" offers
// the clean-up for a merged Mochi worktree (it asks first, and refuses with uncommitted changes).
//
// Pinned projects (T5, spec 9c.5, PinnedProjects.swift): right-click a project › "Pin project" (also the pin in its
// home sheet and ⌘P in ⌘K). Pinned projects are listed first, in drag order, with or without sessions; one with
// none is a single quiet row ("No open sessions") whose click, + or Return opens its home sheet. A pinned folder
// that is gone shows dimmed ("Folder not found"); its click offers Locate… and Unpin. By account, pinned
// projects with no sessions sit under a "Pinned" header at the top. No git state on those rows: nothing to watch.
//
// Felt performance (spec 6a, 9b.6): no timers, no animation. Re-renders only when SessionStore publishes
// (≤4/s), when Store's accounts/usage/keep-awake change, on reload() and when the window becomes key.
// Rows are keyed and reused; a row only touches its views when its own model changed, frames move only
// when the structure changes, and the menu is built on click (a dozen views) so it shows in one frame.

/// Everything the sidebar draws. SidebarController fills it from Store, SessionStore and TabsModel;
/// the preview builds one by hand.
struct SidebarData {
    var snapshot = SessionSnapshot()
    var accounts: [Account] = []
    var usage: [String: Usage] = [:]
    var selectedId: UUID?
    var awake = false
    /// Preview only: fixed footprint text instead of this process's own numbers.
    var statsOverride: String?
    /// Preview only: sessions shown as unread from the start.
    var unread: Set<UUID> = []
}

// MARK: - Controller

@MainActor
final class SidebarController: NSViewController {
    // MARK: Callbacks

    /// A session row was clicked (the id is the TabsModel / SessionStore tab id).
    var onSelect: ((UUID) -> Void)?
    /// "+" on a project (its path) or the top "New session" button (nil).
    var onNewSession: ((_ projectPath: String?) -> Void)?
    /// The + beside "Projects": make a new project folder (NewProject.swift).
    var onNewProject: (() -> Void)?
    var onRevealInFinder: ((_ path: String) -> Void)?
    var onResume: ((_ projectPath: String) -> Void)?
    var onNewShell: ((_ projectPath: String) -> Void)?
    /// A row in "Outside Mochi" was clicked (read-only details).
    /// Resumes an ended outside session in a new Mochi tab (its account, its folder).
    var onResumeOutside: ((OutsideSession) -> Void)?
    /// A background session row was clicked (spec 9c.2 point 3): open it in a Mochi tab with `claude attach`.
    var onAttachBackground: ((OutsideSession) -> Void)?
    /// QA B-3: whether a background session (by job id) is already open in a Mochi tab; its row says so.
    var isBackgroundOpen: ((String) -> Bool)?
    /// Keep awake in the account menu. When nil the sidebar toggles store.awake itself.
    var onToggleAwake: (() -> Void)?
    /// The account menu's items (V2/V3): "usage", "accounts", "activity", "settings". When nil,
    /// `onOpenPage` gets the id (MainWindow routes that to presentSheet).
    var onOpenSheet: ((String) -> Void)?
    var onOpenPage: ((String) -> Void)?
    /// The sheet shown right now (MainWindow sets it); its menu item reads as selected.
    var currentPage: String?
    /// "Close Tab" in a session row's context menu. Hidden while nil (and while onArchive is nil).
    var onClose: ((UUID) -> Void)?
    /// "Close session" for Claude sessions: ends it, the conversation stays resumable. Falls back to onClose.
    var onArchive: ((UUID) -> Void)?
    /// After a rename (nil = back to Claude's own name). SidebarNames already holds the new name.
    var onRename: ((UUID, String?) -> Void)?
    /// Fired after the grouping changes (header toggle or toggleGrouping()).
    var onGroupingChange: ((SessionSnapshot.Grouping) -> Void)?

    // MARK: State

    var grouping: SessionSnapshot.Grouping = SidebarController.savedGrouping() {
        didSet {
            guard grouping != oldValue else { return }
            if persists { UserDefaults.standard.set(grouping == .account ? "account" : "project", forKey: Self.groupingKey) }
            reload()
            onGroupingChange?(grouping)
        }
    }
    /// Session tab ids in the sidebar's order (after the typed filter; collapsed projects included), for
    /// ⌘1…9 and ⌘⌥↑/↓.
    private(set) var orderedTabIds: [UUID] = []

    func toggleGrouping() { grouping = grouping == .project ? .account : .project }

    /// Gives the list keyboard focus (↑ ↓ Return ← →, typing filters) and shows its cursor: the "Focus
    /// Sidebar" shortcut (the integrator binds it in MainMenu). Internal callers pass `keyboard: false`.
    func focusList(keyboard: Bool = true) {
        if keyboard { KeyboardNav.begin() }
        view.window?.makeFirstResponder(list)
    }

    /// Starts renaming the selected session (a Shell menu "Rename Session…" item can call this; finding 17).
    func renameSelected() {
        guard let id = data.selectedId, let row = rowPool["s|\(id)"] as? TreeRow else { return }
        row.scrollToVisible(row.bounds)
        beginRename(row)
    }

    private var query = ""
    private var collapsed: Set<String> = []
    var projectOrder: [String] = [] { didSet { projectRank = Dictionary(projectOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a }) } }
    private var projectRank: [String: Int] = [:]
    private var unread: Set<UUID> = []
    private var lastStatus: [UUID: LiveSession.Status] = [:]
    var cursorKey: String?
    private var focusableKeys: [String] = []
    private var parentKey: [String: String] = [:]
    private var renaming: (id: UUID, field: MTextField, observer: NSObjectProtocol)?
    /// The selection the list last scrolled to: it follows a new selection once, never fights the user's
    /// own scrolling on a streaming reload (finding 13).
    private var revealedSelection: UUID?

    // MARK: Sources

    private weak var store: Store?
    private weak var sessions: SessionStore?
    private weak var tabs: TabsModel?
    var data = SidebarData()
    private var bag = Set<AnyCancellable>()
    private var keyObserver: NSObjectProtocol?
    private let persists: Bool
    private let fakeTrafficLights: Bool

    // MARK: Views

    let list = SidebarListView()
    private let scroll = NSScrollView()
    /// A quiet row like the ones below it (16 pt icon slot, regular title, the ⌘K key cap 4 pt from the edge
    /// as every trailing accessory), full width, right above the projects.
    private lazy var newButton: MRow = {
        let r = MRow("New session", leading: .symbol("plus")) { [weak self] in self?.onNewSession?(nil) }
        r.accessories = [MKeyCap("⌘K")]
        r.isFocusable = true
        return r
    }()
    private let searchField = MSearchField(placeholder: "Filter sessions")
    private lazy var groupButton = MIconButton("arrow.up.arrow.down", label: "Group by account (⌃⌘G)", size: .row) { [weak self] in self?.toggleGrouping() }
    private lazy var newProjectButton = MIconButton("folder.badge.plus", label: "New project (⇧⌘N)", size: .row) { [weak self] in self?.onNewProject?() }
    lazy var header = MSectionHeader("Projects", accessory: MAccessoryPair([newProjectButton, groupButton]))
    private let divider = MDivider()
    private let menuButton = AccountMenuButton()
    private weak var accountMenu: AccountMenuView?
    var rowPool: [String: NSView] = [:]
    /// Height of the title-bar row above "New session" (the traffic lights' row).
    private var titleRow: NSLayoutConstraint!

    init(store: Store, sessions: SessionStore, tabs: TabsModel) {
        self.store = store
        self.sessions = sessions
        self.tabs = tabs
        persists = true
        fakeTrafficLights = false
        super.init(nibName: nil, bundle: nil)
        collapsed = Set(UserDefaults.standard.stringArray(forKey: Self.collapsedKey) ?? [])
        projectOrder = UserDefaults.standard.stringArray(forKey: Self.orderKey) ?? []
        // didSet doesn't run inside init: without this the saved drag order only applied after the next drag.
        projectRank = Dictionary(projectOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        data.snapshot = sessions.snapshot
        data.accounts = AccountPrefs.ordered(store.accounts)
        data.usage = store.usage
        data.awake = store.awake.isOn
        data.selectedId = tabs.selectedID
        // A shell tab printed while you were elsewhere, or was looked at: its row's title weight changes.
        tabs.onUnreadChange = { [weak self] in self?.reload() }

        // @Published delivers in willSet, so use the values passed in rather than re-reading the stores.
        sessions.$snapshot.dropFirst().sink { [weak self] snap in
            self?.data.snapshot = snap
            self?.reload()
        }.store(in: &bag)
        store.$accounts.dropFirst().removeDuplicates().sink { [weak self] accounts in
            self?.data.accounts = AccountPrefs.ordered(accounts)
            self?.reloadAccounts()
        }.store(in: &bag)
        // Names, colours and order set on the Accounts page: avatars are rebuilt.
        NotificationCenter.default.publisher(for: AccountPrefs.didChange).sink { [weak self] _ in
            guard let self, let store = self.store else { return }
            self.data.accounts = AccountPrefs.ordered(store.accounts)
            self.rowPool.removeAll()
            self.menuButton.reset()
            self.reload()
        }.store(in: &bag)
        store.$usage.dropFirst().removeDuplicates().sink { [weak self] usage in
            self?.data.usage = usage
            self?.reloadAccounts()
        }.store(in: &bag)
        NotificationCenter.default.publisher(for: AccountLogin.didChange).sink { [weak self] _ in self?.reloadAccounts() }.store(in: &bag)
        store.awake.$isOn.dropFirst().removeDuplicates().sink { [weak self] on in
            self?.data.awake = on
            self?.reloadAccounts()
        }.store(in: &bag)
        // G4: worktree branches and merge state (a probe or merge check landed; G1 read a branch or PR).
        NotificationCenter.default.publisher(for: GitWorktree.didChange).sink { [weak self] _ in self?.reload() }.store(in: &bag)
        GitStatusCenter.shared.observe(self) { [weak self] in self?.reloadIfWorktrees() }
        // T5: pins added, removed or relocated, or a pinned folder appeared or went missing.
        NotificationCenter.default.publisher(for: PinnedProjects.didChange).sink { [weak self] _ in self?.reload() }.store(in: &bag)
        PinnedProjects.refreshExistence()
        Self.main = self
    }

    /// The main window's sidebar, for the debug socket (`projecthome pins …`).
    static weak var main: SidebarController?

    /// G1's git state changed: only sessions in worktrees show any of it (their branch, merged).
    private func reloadIfWorktrees() {
        guard data.snapshot.live.contains(where: { $0.worktree != nil }) else { return }
        reload()
    }

    /// Preview: renders fixed data, no stores attached, nothing persisted.
    init(preview: SidebarData) {
        data = preview
        unread = preview.unread
        persists = false
        fakeTrafficLights = true
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
    }

    // MARK: Layout

    override func loadView() {
        let v = BoxView(fill: DT.sidebar)
        view = v

        newButton.toolTip = "Start a session or jump to one (⌘K)"

        searchField.isHidden = true
        searchField.onChange = { [weak self] text in self?.setQuery(text) }
        searchField.onSubmit = { [weak self] _ in self?.openFirstMatch() }

        menuButton.onClick = { [weak self] in self?.toggleAccountMenu() }

        list.onKey = { [weak self] e in self?.handleKey(e) ?? false }
        list.onFocusChange = { [weak self] focused in self?.listFocusChanged(focused) }

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        MScroll.install(scroll)
        scroll.borderType = .noBorder
        scroll.documentView = list
        list.frame = NSRect(x: 0, y: 0, width: DT.Size.row * 7, height: DT.Size.row)
        list.autoresizingMask = [.width]

        var subs: [NSView] = [newButton, header, searchField, scroll, divider, menuButton]
        let lights = fakeTrafficLights ? SidebarFakeLights() : nil
        if let lights { subs.append(lights) }
        for sub in subs {
            sub.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(sub)
        }
        let s4 = DT.Space.s4, s8 = DT.Space.s8
        // Chrome ends where the list's rows and washes end: the knob's band (12) from the edge, not 8 (SW-1).
        let edge = MScroll.reserve
        // The title-bar row is as tall as the main area's header bar, so "New session" starts level with
        // the terminal card's top region; alignTopRow grows it if the traffic lights ever sit lower.
        titleRow = newButton.topAnchor.constraint(equalTo: v.topAnchor, constant: DT.Size.headerBar)
        var constraints = [
            titleRow!,
            newButton.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: s8),
            newButton.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -edge),
            newButton.heightAnchor.constraint(equalToConstant: DT.Size.row),
            header.topAnchor.constraint(equalTo: newButton.bottomAnchor, constant: s8),
            // The filter covers the header while you type: same 28 pt, so nothing below jumps (finding 19).
            searchField.topAnchor.constraint(equalTo: header.topAnchor),
            searchField.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            searchField.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: s8),
            searchField.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -edge),
            header.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: s8),
            header.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -edge),
            header.heightAnchor.constraint(equalToConstant: DT.Size.sectionHeader),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: s8),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -MScroll.innerTrailing(s8)),   // the knob band counts toward the 8 pt margin
            scroll.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -s4),
            divider.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: s8),
            divider.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -edge),
            divider.bottomAnchor.constraint(equalTo: menuButton.topAnchor, constant: -s4),
            menuButton.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: s8),
            menuButton.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -edge),
            menuButton.heightAnchor.constraint(equalToConstant: DT.Size.row),
            menuButton.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -s8),
        ]
        if let lights {
            constraints += [lights.centerYAnchor.constraint(equalTo: v.topAnchor, constant: DT.Size.headerBar / 2),
                            lights.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: DT.Space.s16)]
        }
        NSLayoutConstraint.activate(constraints)
        reload()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = scroll.contentSize.width
        if abs(list.frame.width - w) > 0.5 { list.setFrameSize(NSSize(width: w, height: list.frame.height)) }
        list.minHeight = scroll.contentSize.height
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard keyObserver == nil, let window = view.window else { return }
        // Ages refresh when the window becomes key, never on a timer (spec 6a).
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reload()
                // A pinned folder may have been moved or restored while Mochi was in the background.
                if self?.persists == true { PinnedProjects.refreshExistence() }
            }
        }
    }

    /// The title-bar row (traffic lights, and the window's sidebar toggle) stays empty in the sidebar; it is
    /// at least the header bar's height and grows if the lights' centre (`y` from the top) sits lower.
    func alignTopRow(centerFromTop y: CGFloat) {
        _ = view
        let h = max(DT.Size.headerBar, (y * 2).rounded())
        if abs(titleRow.constant - h) > 0.5 { titleRow.constant = h }
    }

    // MARK: Rendering

    /// Re-renders everything from the current data. Cheap: unchanged rows don't redraw.
    func reload() {
        guard isViewLoaded else { return }
        if let tabs { data.selectedId = tabs.selectedID }
        renderTree()
        reloadAccounts()
    }

    private func reloadAccounts() {
        guard isViewLoaded else { return }
        menuButton.apply(data.accounts.map { a in
            AccountMenuButton.Item(account: a, ring: (data.usage[a.id]?.session?.percent ?? 0) / 100)
        })
        accountMenu?.apply(menuModel())
    }

    private struct Entry {
        enum Kind { case header(String), row(RowModel) }
        var key: String
        var gap: CGFloat
        var kind: Kind
    }

    private func renderTree() {
        let snap = data.snapshot
        trackUnread(snap)
        let headerTitle = grouping == .account ? "Accounts" : "Projects"
        if header.title != headerTitle {
            header.title = headerTitle
            groupButton.toolTip = grouping == .account ? "Group by project (⌃⌘G)" : "Group by account (⌃⌘G)"
            groupButton.accessibilityText = groupButton.toolTip
        }

        var entries: [Entry] = []
        var order: [UUID] = []
        var focusable: [String] = []
        var parents: [String: String] = [:]
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let showAvatars = data.accounts.count > 1
        // By project, every row of a group whose sessions show an account avatar keeps that column: rows without one
        // (shells, subagents) hold an empty avatar-sized slot, so ages and details line up. A group with no avatar
        // at all, and "Outside Mochi" (never an avatar), skip it and end 4 from the row edge (SW-2).
        let reserveSlot = showAvatars && grouping == .project

        func match(_ s: LiveSession) -> Bool {
            q.isEmpty || displayName(s).lowercased().contains(q) || s.projectName.lowercased().contains(q) || s.account.displayName.lowercased().contains(q)
        }
        func add(_ key: String, gap: CGFloat, _ m: RowModel) {
            entries.append(Entry(key: key, gap: gap, kind: .row(m)))
            switch m.kind {
            case .session, .project, .outside: focusable.append(key)
            default: break
            }
        }
        func addSessions(_ list: [LiveSession], indent: Int, parent: String) {
            let groupSlot = reserveSlot && list.contains { $0.isClaude || $0.kind == .claude }
            for s in list {
                let key = "s|\(s.id)"
                order.append(s.id)
                parents[key] = parent
                var row = sessionModel(s, indent: indent, avatar: reserveSlot)
                row.reserveSlot = groupSlot
                add(key, gap: 0, row)
                // T4: only the subagents running now, as static status lines (Details lists them all).
                for a in s.agents where a.running {
                    var m = agentModel(a, session: s, indent: indent + 1)
                    m.reserveSlot = groupSlot
                    add("a|\(s.id)|\(a.id)", gap: 0, m)
                }
            }
        }
        // `firstInAccount`: the first project under an account row sits right under it (no gap), so the account
        // reads as the head of its projects and the 16 gap above it marks the break between accounts (review r3 P3-8).
        var pinnedRows = 0
        func addProject(_ g: ProjectGroup, indent: Int, keyPrefix: String, firstInAccount: Bool = false, pinned: Bool = false) {
            let projectHit = !q.isEmpty && g.name.lowercased().contains(q)
            let sessions = projectHit ? g.sessions : g.sessions.filter(match)
            let missing = pinned && PinnedProjects.isMissing(g.key)
            guard !sessions.isEmpty else {
                // T5: a pinned project with nothing open is one quiet row; its click opens the home sheet.
                guard pinned, q.isEmpty || projectHit else { return }
                pinnedRows += 1
                add("\(keyPrefix)|\(g.key)", gap: entries.isEmpty || firstInAccount ? 0 : DT.Space.s8, pinnedModel(g, indent: indent, missing: missing))
                return
            }
            let isCollapsed = q.isEmpty && collapsed.contains(g.key)
            let key = "\(keyPrefix)|\(g.key)"
            let waiting = sessions.filter { $0.status == .waiting }.count
            let containsSelected = sessions.contains { $0.id == data.selectedId }
            var m = RowModel(kind: .project(path: g.key), title: g.name, lead: .symbol("folder"), indent: indent,
                             selected: isCollapsed && containsSelected, dimmed: missing, weight: .medium, secondaryTitle: true,
                             tooltip: (pinned ? "Pinned · " : "") + Fmt.shortPath(g.key))
            m.collapsed = isCollapsed
            m.pinned = pinned
            m.missing = missing
            if isCollapsed { m.counter = sessions.count; m.counterAttention = waiting > 0 }
            add(key, gap: entries.isEmpty || firstInAccount ? 0 : DT.Space.s8, m)
            // Sessions sit one level inside their project in both groupings (review r2 P2-5).
            if isCollapsed { order += sessions.map(\.id) } else { addSessions(sessions, indent: indent + 1, parent: key) }
        }

        switch grouping {
        case .project:
            // T5: pinned projects first (drag order), with or without sessions; then the others that have sessions.
            let pins = orderedKeys(PinnedProjects.paths)
            let pinSet = Set(pins)
            let live = Dictionary(snap.byProject.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            for p in pins { addProject(live[p] ?? Self.emptyGroup(p), indent: 0, keyPrefix: "p", pinned: true) }
            for g in orderedProjects(snap.byProject) where !pinSet.contains(g.key) { addProject(g, indent: 0, keyPrefix: "p") }
        case .account:
            // Pins belong to no account: those with no session on any account head the list under "Pinned".
            let busy = Set(snap.byProject.map(\.key))
            let idlePins = orderedKeys(PinnedProjects.paths).filter { !busy.contains($0) }
            if !idlePins.isEmpty {
                let start = entries.count
                entries.append(Entry(key: "ph", gap: 0, kind: .header("Pinned")))
                for p in idlePins { addProject(Self.emptyGroup(p), indent: 0, keyPrefix: "p", firstInAccount: entries.count == start + 1, pinned: true) }
                if entries.count == start + 1 { entries.removeLast() }   // nothing matched the filter
            }
            for ag in snap.byAccount {
                let start = entries.count
                let u = data.usage[ag.account.id]
                let pct = (u?.session).map { "\(Int($0.percent.rounded()))%" + (u?.stale == true ? " · " + Fmt.ago(u!.fetchedAt) : "") }
                var m = RowModel(kind: .account(id: ag.id), title: ag.account.displayName, detail: pct, lead: .avatar(ag.account),
                                 weight: .medium, clickable: false)
                m.counter = ag.projects.reduce(0) { $0 + $1.sessions.filter { ($0.kind == .claude || $0.isClaude) && $0.status != .exited }.count }
                entries.append(Entry(key: "acct|\(ag.id)", gap: entries.isEmpty ? 0 : DT.Space.s16, kind: .row(m)))
                var firstProject = true
                for p in orderedProjects(ag.projects) {
                    let before = entries.count
                    addProject(p, indent: 1, keyPrefix: "ap|\(ag.id)", firstInAccount: firstProject)
                    if entries.count > before { firstProject = false }
                }
                if entries.count == start + 1 { entries.removeLast() }   // nothing matched under this account
            }
        }
        if order.isEmpty, pinnedRows == 0 {
            add("empty", gap: 0, RowModel(kind: .empty, title: q.isEmpty ? "No sessions yet" : "No matches", dimmed: true, clickable: false))
        }

        let matching = snap.outside.filter { q.isEmpty || $0.name.lowercased().contains(q) || $0.projectName.lowercased().contains(q) }
        // Background sessions (`claude --bg`, agent view) get their own section: a click opens one fully
        // interactive in a Mochi tab through `claude attach` (spec 9c.2 point 3).
        let background = onAttachBackground == nil ? [] : matching.filter(\.isBackground)
        if !background.isEmpty {
            entries.append(Entry(key: "bh", gap: DT.Space.s8, kind: .header("Background")))
            for o in background {
                let lead: MStatus = o.status == .working ? .working : o.status == .waiting ? .waiting : .idle
                let open = o.jobId.map { isBackgroundOpen?($0) ?? false } ?? false
                let tip = [o.projectName, o.account.displayName].joined(separator: " · ")
                    + (open ? "\nOpen in a tab: click to show it" : "\nClick to open it here (claude attach \(o.jobId ?? ""))")
                var m = RowModel(kind: .outside(id: o.id), title: o.name, detail: open ? "open" : Fmt.age(since: o.startedAt), lead: .status(lead),
                                 tooltip: tip, clickable: true)
                // Background sessions are Claude sessions on an account, like the rows above (QA B-13).
                m.avatar = showAvatars ? o.account : nil
                m.reserveSlot = reserveSlot
                add("b|\(o.id)", gap: 0, m)
            }
        }
        let outside = matching.filter { !background.contains($0) }
        if !outside.isEmpty {
            entries.append(Entry(key: "oh", gap: DT.Space.s8, kind: .header("Outside \(AppName.shown)")))
            for o in outside {
                let sub = [o.app, o.projectName, o.account.displayName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                // Age like every other row; the source (Claude app, Terminal…) is in the tooltip, not repeated
                // on every line (review r2 P3-14).
                // Click does one honest thing: a running session brings its app to the front, an ended one
                // resumes in Mochi. A running session whose app can't be told stays static (no hover).
                let lead: MStatus = o.ended ? .exited : (o.status == .working ? .working : .idle)
                let action = o.ended ? "Click to resume in \(AppName.shown)" : o.hostAppPid != nil ? "Click to switch to \(o.app ?? "its app")" : nil
                let tip = [o.ended ? "Ended · \(sub)" : sub, action].compactMap { $0 }.joined(separator: "\n")
                var m = RowModel(kind: .outside(id: o.id), title: o.name, detail: Fmt.age(since: o.statusChangedAt.flatMap { o.ended ? $0 : nil } ?? o.startedAt),
                                 lead: .status(lead), dimmed: true, tooltip: tip, clickable: o.ended || o.hostAppPid != nil)
                add("o|\(o.id)", gap: 0, m)
            }
        }

        // Reuse views by key; a row only touches its subviews when its model differs.
        var listEntries: [SidebarListView.Entry] = []
        var used = Set<String>()
        for e in entries {
            used.insert(e.key)
            switch e.kind {
            case .header(let t):
                let h = (rowPool[e.key] as? MSectionHeader) ?? MSectionHeader(t)
                if h.title != t { h.title = t }
                rowPool[e.key] = h
                listEntries.append(.init(key: e.key, view: h, height: DT.Size.sectionHeader, gap: e.gap))
            case .row(let m):
                let row = (rowPool[e.key] as? TreeRow) ?? makeRow()
                rowPool[e.key] = row
                row.apply(m)
                listEntries.append(.init(key: e.key, view: row, height: DT.Size.row, gap: e.gap))
            }
        }
        for key in rowPool.keys where !used.contains(key) { rowPool[key] = nil }
        list.setEntries(listEntries)
        orderedTabIds = order
        focusableKeys = focusable
        parentKey = parents
        if list.isFocused { updateCursor() }
        revealSelectionIfChanged()
    }

    /// Scrolls the selected session's row (or its collapsed project) into view when the selection changed
    /// (⌘1…9, ⌘⌥↑↓, the launcher, a notification click).
    private func revealSelectionIfChanged(force: Bool = false) {
        guard let id = data.selectedId, force || id != revealedSelection else { return }
        let row = rowPool["s|\(id)"] ?? rowPool.first { k, v in
            guard k.hasPrefix("p|") || k.hasPrefix("ap|"), let m = (v as? TreeRow)?.model else { return false }
            return m.collapsed && m.selected
        }?.value
        guard let row, row.superview === list else { return }
        revealedSelection = id
        // Rows frames are set synchronously by setEntries; the clip view may not have its size on the very
        // first render, so this is a no-op then and runs again on the next selection.
        if scroll.contentView.bounds.height > 0 { row.scrollToVisible(row.bounds.insetBy(dx: 0, dy: -DT.Space.s4)) }
    }

    /// A running subagent (spec 9c.3 T4): a quiet status line, never clickable (no hover, no pointer, not in
    /// the keyboard order). Its description, its type, how long it has run (tabular digits) and the running
    /// glyph. It leaves the sidebar when it finishes; the session's Details panel keeps the full list.
    private func agentModel(_ a: SubagentInfo, session s: LiveSession, indent: Int) -> RowModel {
        let desc = a.description.isEmpty ? a.agentType : a.description
        let type = a.agentType.isEmpty ? "agent" : a.agentType
        let tip = [desc, [type, a.background == true ? "background" : nil].compactMap { $0 }.joined(separator: " · ")].joined(separator: "\n")
        var m = RowModel(kind: .agent(session: s.id, id: a.id), title: desc,
                         detail: Self.ageSlot(SubagentInfo.compact(a.elapsed())), lead: .status(.working), indent: indent,
                         secondaryTitle: true, tooltip: tip, clickable: false)
        m.subtitle = a.description.isEmpty ? nil : type
        return m
    }

    private func displayName(_ s: LiveSession) -> String { SidebarNames.name(for: s) ?? s.name }

    /// V11 #26: ages and elapsed times keep a three-character slot ("9m" → "10m", "9s" → "10s" never nudge the
    /// title). MRow draws the detail with tabular digits, where a figure space is exactly one digit wide.
    static func ageSlot(_ s: String) -> String {
        s.count >= 3 ? s : String(repeating: "\u{2007}", count: 3 - s.count) + s
    }

    private func sessionModel(_ s: LiveSession, indent: Int, avatar: Bool) -> RowModel {
        SidebarNames.migrate(s)
        let claudeLike = s.isClaude || s.kind == .claude
        let lead: Lead
        switch s.status {
        case .exited: lead = .status(.exited)
        case .waiting: lead = .status(.waiting)
        case .working: lead = .status(.working)
        case .idle: lead = .status(s.needsSetup ? .waiting : claudeLike ? .idle : .shell)
        }
        let selected = s.id == data.selectedId
        // Claude sessions: finished / waiting / exited while away (trackUnread). Plain shells: new output.
        let isUnread = unread.contains(s.id) || (!claudeLike && tabs?.tab(s.id)?.hasNewOutput == true)
        var m = RowModel(kind: .session(s.id), title: displayName(s), detail: Self.ageSlot(Fmt.age(since: s.startedAt)), lead: lead, indent: indent,
                         selected: selected, weight: selected ? .medium : isUnread ? .semibold : .regular,
                         tooltip: "\(activity(s))\n\(Fmt.shortPath(s.cwd))")
        m.avatar = avatar && claudeLike ? s.account : nil
        m.reserveSlot = avatar
        m.unread = isUnread
        // G4: the branch of a session in a worktree, quietly after its name (G1's live reading when it has one).
        if let wt = s.worktree {
            let branch = GitStatusCenter.shared.state(forCwd: s.cwd)?.head.branch ?? wt.branch
            let merged = wt.mochi && GitWorktree.isMerged(wt, cwd: s.cwd)
            // Until Claude names the session it is called after the worktree's folder, which is the branch with
            // "/" → "-": show the branch itself as the title then, rather than both side by side.
            if displayName(s) == (s.cwd as NSString).lastPathComponent {
                m.title = branch
                m.subtitle = merged ? "merged" : nil
            } else {
                // "merged" first; the branch shows only when it fits whole ("m…" read as nothing, QA B-11).
                m.subtitle = (merged ? "merged · " : "") + branch
                m.subtitleFitsOnly = true
            }
            m.tooltip = (m.tooltip ?? "") + "\nWorktree on \(branch)" + (merged ? " (merged)" : "")
        }
        return m
    }

    private func activity(_ s: LiveSession) -> String {
        if s.needsSetup { return "Needs Claude's first-run setup on \(s.account.displayName)" }
        let claudeLike = s.isClaude || s.kind == .claude
        switch s.status {
        case .waiting:
            if s.asksTrust { return "Asks if you trust this folder" }
            if s.blockedMidTurn { return "Asks you something · waiting for your answer" }
            return claudeLike ? "Finished · waiting for you" : "Needs a look"
        case .working:
            let n = s.runningAgents
            return n > 0 ? "\(n) subagent\(n == 1 ? "" : "s") running" : "Working"
        case .exited: return "Exited"
        case .idle:
            guard s.isClaude else { return s.kind == .claude ? "Starting Claude" : "Shell" }
            let since = s.statusChangedAt.map { Fmt.age(since: $0) }
            return since.map { $0 == "now" ? "Idle" : "Idle for \($0)" } ?? "Idle"
        }
    }

    /// Unread (9b.2): a session that finished a turn, started waiting or exited while it wasn't the
    /// selected one keeps a dot until it is selected. One dictionary pass per snapshot.
    private func trackUnread(_ snap: SessionSnapshot) {
        let sel = data.selectedId
        for s in snap.live {
            if s.id == sel {
                unread.remove(s.id)
            } else if let prev = lastStatus[s.id], prev != s.status, prev == .working || s.status == .waiting {
                unread.insert(s.id)
            }
            lastStatus[s.id] = s.status
        }
        if lastStatus.count > snap.live.count {
            let ids = Set(snap.live.map(\.id))
            lastStatus = lastStatus.filter { ids.contains($0.key) }
            unread.formIntersection(ids)
        }
    }

    private func orderedProjects(_ groups: [ProjectGroup]) -> [ProjectGroup] {
        guard !projectRank.isEmpty else { return groups }
        return groups.enumerated().sorted { a, b in rankedBefore(a.element.key, a.offset, b.element.key, b.offset) }.map(\.element)
    }

    /// Folder keys in the user's drag order; ones never dragged keep their given order, after the ranked ones.
    private func orderedKeys(_ keys: [String]) -> [String] {
        guard !projectRank.isEmpty else { return keys }
        return keys.enumerated().sorted { a, b in rankedBefore(a.element, a.offset, b.element, b.offset) }.map(\.element)
    }

    private func rankedBefore(_ a: String, _ ai: Int, _ b: String, _ bi: Int) -> Bool {
        switch (projectRank[a], projectRank[b]) {
        case let (x?, y?): return x < y
        case (.some, nil): return true
        case (nil, .some): return false
        default: return ai < bi
        }
    }

    private static func emptyGroup(_ path: String) -> ProjectGroup {
        ProjectGroup(key: path, name: SessionStore.projectName(path), sessions: [])
    }

    /// T5: a pinned project with no open sessions. One quiet row: the name and a muted hint, nothing else at rest.
    /// Its click (and its +, and Return) opens the project's home sheet; a missing folder's click offers Locate… /
    /// Unpin instead, and its row is dimmed.
    private func pinnedModel(_ g: ProjectGroup, indent: Int, missing: Bool) -> RowModel {
        let action = missing ? "This folder no longer exists. Click to locate it or unpin it." : "Click to start or continue a session"
        var m = RowModel(kind: .project(path: g.key), title: g.name, lead: .symbol("folder"), indent: indent, dimmed: missing,
                         weight: .medium, secondaryTitle: true, tooltip: "Pinned · \(Fmt.shortPath(g.key))\n\(action)")
        m.subtitle = missing ? "Folder not found" : "No open sessions"
        m.pinned = true
        m.empty = true
        m.missing = missing
        return m
    }

    // MARK: Rows

    private func makeRow() -> TreeRow {
        let row = TreeRow()
        row.onTap = { [weak self, weak row] in if let self, let row { self.tapped(row) } }
        row.onDoubleClick = { [weak self, weak row] in if let self, let row { self.beginRename(row) } }
        row.onContextMenu = { [weak self] row, anchor in self?.showContextMenu(for: row, anchor: anchor) }
        row.onDragStart = { [weak self] row, event in self?.dragProject(row, event) }
        // T3: the project's home sheet (MainWindow.showProjectHome), not the global ⌘K launcher.
        row.onPlus = { [weak self, weak row] in
            if case .project(let path)? = row?.model?.kind { self?.onNewSession?(path) }
        }
        return row
    }

    func tapped(_ row: TreeRow) {
        guard let m = row.model else { return }
        switch m.kind {
        case .session(let id): onSelect?(id)
        case .project(let path) where m.empty:
            // T5: an idle pinned project opens its home sheet; a missing folder asks what to do instead.
            if m.missing { showContextMenu(for: row, anchor: row) } else { onNewSession?(path) }
        case .project(let path): toggleCollapse(path)
        case .outside(let id):
            guard let o = data.snapshot.outside.first(where: { $0.id == id }) else { return }
            if o.isBackground, let cb = onAttachBackground { cb(o) }
            else if o.ended { onResumeOutside?(o) } else { bringToFront(o) }
        default: break
        }
    }

    /// Brings the app a running outside session lives in to the front. Never touches the session itself.
    private func bringToFront(_ o: OutsideSession) {
        guard let pid = o.hostAppPid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
        app.activate(options: [.activateAllWindows])
    }

    /// `claude -a` is the account switcher from ~/.claude-switch.zsh, which the user's shells load.
    private static func resumeCommand(_ o: OutsideSession) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return "cd \(q(o.cwd)) && claude -a \(q(o.account.name)) --resume \(o.sessionId)"
    }

    func toggleCollapse(_ path: String) {
        let expanding = collapsed.contains(path)
        if expanding { collapsed.remove(path) } else { collapsed.insert(path) }
        if persists { UserDefaults.standard.set(Array(collapsed), forKey: Self.collapsedKey) }
        renderTree()
        // Expanding the project that holds the selection brings the selected row into view.
        if expanding, let id = data.selectedId,
           let row = rowPool["s|\(id)"], parentKey["s|\(id)"]?.hasSuffix("|" + path) == true {
            row.scrollToVisible(row.bounds)
        }
    }

    private func showContextMenu(for row: TreeRow, anchor: NSView) {
        guard let m = row.model, let items = menuItems(for: row, anchor: anchor) else { return }
        // Session menus hold the two-line "Close session" row: a little wider so its subtitle fits.
        let wide: Bool
        if case .session = m.kind { wide = true } else { wide = false }
        MMenu(items, width: DT.Size.row * (wide ? 10 : 7)).present(from: anchor, alignTrailing: anchor !== row)
    }

    /// A project row's menu. T5: Pin / Unpin on every project; a missing pinned folder offers only Locate… / Unpin.
    private func projectMenu(_ path: String, _ m: RowModel) -> [MMenu.Item] {
        let unpin = MMenuRow("Unpin project", symbol: "pin.slash") { PinnedProjects.unpin(path) }
        if m.missing, m.empty {
            return [.row(MMenuRow("Locate…", symbol: "folder.badge.questionmark") { [weak self] in self?.locate(path) }), .row(unpin)]
        }
        let shell = MMenuRow("New shell tab", symbol: "terminal", enabled: onNewShell != nil && !m.missing) { [weak self] in self?.onNewShell?(path) }
        let resume = MMenuRow("Resume…", symbol: "clock.arrow.circlepath", enabled: onResume != nil) { [weak self] in self?.onResume?(path) }
        var items: [MMenu.Item] = [
            .row(MMenuRow("New Claude session…", symbol: "plus", enabled: !m.missing) { [weak self] in self?.onNewSession?(path) }),
            .row(shell), .row(resume), .separator,
        ]
        if !m.empty {
            let isCollapsed = collapsed.contains(path)
            items.append(.row(MMenuRow(isCollapsed ? "Expand" : "Collapse", symbol: isCollapsed ? "chevron.down" : "chevron.right") { [weak self] in self?.toggleCollapse(path) }))
        }
        if m.missing {
            items.append(.row(MMenuRow("Locate…", symbol: "folder.badge.questionmark") { [weak self] in self?.locate(path) }))
        } else {
            items.append(.row(MMenuRow("Open in Finder", symbol: "folder") { [weak self] in self?.reveal(path) }))
        }
        items += [.separator, .row(m.pinned ? unpin : MMenuRow("Pin project", symbol: "pin") { PinnedProjects.pin(path) })]
        return items
    }

    /// "Locate…" on a missing pinned folder: a folder picker; the pin (its place, collapse state) moves to the pick.
    private func locate(_ path: String) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Where is “\(SessionStore.projectName(path))” now?"
        panel.directoryURL = PinnedProjects.nearestExisting(path)
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                self?.relocatePin(path, to: url.path)
            }
        }
    }

    /// Moves a pin to a new folder, keeping its place in the drag order and its collapse state.
    func relocatePin(_ old: String, to newPath: String) {
        let new = PinnedProjects.normalize(newPath)
        guard new != old else { PinnedProjects.refreshExistence(); return }
        if projectOrder.contains(old) {
            var order = projectOrder.filter { $0 != new }
            if let i = order.firstIndex(of: old) { order[i] = new }
            projectOrder = order
            if persists { UserDefaults.standard.set(projectOrder, forKey: Self.orderKey) }
        }
        if collapsed.remove(old) != nil {
            collapsed.insert(new)
            if persists { UserDefaults.standard.set(Array(collapsed), forKey: Self.collapsedKey) }
        }
        PinnedProjects.relocate(old, to: newPath)
    }

    func menuItems(for row: TreeRow, anchor: NSView) -> [MMenu.Item]? {
        guard let m = row.model else { return nil }
        var items: [MMenu.Item] = []
        switch m.kind {
        case .project(let path):
            items = projectMenu(path, m)
        case .session(let id):
            guard let s = data.snapshot.session(id) else { return nil }
            items = [
                .row(MMenuRow("Rename", symbol: "pencil") { [weak self, weak row] in if let row { self?.beginRename(row) } }),
                .row(MMenuRow("Reveal in Finder", symbol: "folder") { [weak self] in self?.reveal(s.cwd) }),
            ]
            let claudeLike = (s.isClaude || s.kind == .claude) && s.status != .exited
            // G4: a merged Mochi worktree can go (the dialog asks first and refuses uncommitted changes).
            if let wt = GitWorktree.cleanupCandidate(cwd: s.cwd) {
                let name = displayName(s)
                let close: (() -> Void)? = s.status == .exited && onClose == nil ? nil : { [weak self] in
                    guard let self else { return }
                    if claudeLike, let cb = self.onArchive { cb(id) } else { self.onClose?(id) }
                }
                items += [.separator, .row(MMenuRow("Remove worktree and branch…", symbol: "arrow.triangle.branch", destructive: true) {
                    GitWorktree.offerCleanup(wt, cwd: s.cwd, session: close.map { (id, name, $0) })
                })]
            }
            if claudeLike, onArchive != nil || onClose != nil {
                // Honest name: this ends the Claude session (the busy confirm still applies); the conversation
                // stays resumable from the project's past sessions. There is no hide-while-running archive.
                let close = MMenuRow("Close session", symbol: "xmark.circle") { [weak self] in
                    guard let self else { return }
                    if let cb = self.onArchive { cb(id) } else { self.onClose?(id) }
                }
                close.subtitle = "Resume anytime from the project's past sessions"
                close.style = .double
                items += [.separator, .row(close)]
            } else if onClose != nil {
                items += [.separator, .row(MMenuRow("Close tab", symbol: "xmark") { [weak self] in self?.onClose?(id) })]
            }
        case .outside(let id):
            guard let o = data.snapshot.outside.first(where: { $0.id == id }) else { return nil }
            if o.isBackground, let job = o.jobId, let cb = onAttachBackground {
                items = [
                    .row(MMenuRow("Open here", symbol: "terminal") { cb(o) }),
                    .row(MMenuRow("Copy attach command", symbol: "doc.on.doc") { [weak anchor] in
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("claude attach \(job)", forType: .string)
                        if let w = anchor?.window { MToast.show("Copied attach command", symbol: "checkmark.circle", in: w) }
                    }),
                    .row(MMenuRow("Reveal folder", symbol: "folder") { [weak self] in self?.reveal(o.cwd) }),
                ]
                break
            }
            if o.ended, onResumeOutside != nil {
                items += [.row(MMenuRow("Resume in \(AppName.shown)", symbol: "arrow.uturn.forward") { [weak self] in self?.onResumeOutside?(o) }), .separator]
            } else if o.hostAppPid != nil {
                items += [.row(MMenuRow("Switch to \(o.app ?? "app")", symbol: "macwindow") { [weak self] in self?.bringToFront(o) }), .separator]
            }
            items += [
                .row(MMenuRow("Copy resume command", symbol: "doc.on.doc") { [weak anchor] in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.resumeCommand(o), forType: .string)
                    if let w = anchor?.window { MToast.show("Copied resume command", symbol: "checkmark.circle", in: w) }
                }),
                .row(MMenuRow("Reveal folder", symbol: "folder") { [weak self] in self?.reveal(o.cwd) }),
            ]
        default: return nil
        }
        return items
    }

    private func reveal(_ path: String) {
        if let cb = onRevealInFinder { cb(path); return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: Rename

    private func beginRename(_ row: TreeRow) {
        guard case .session(let id)? = row.model?.kind, let s = data.snapshot.session(id) else { return }
        endRename(commit: false, refocus: false)
        let field = MTextField(placeholder: s.name, text: displayName(s))
        field.frame = row.titleFieldFrame
        row.addSubview(field)
        field.onSubmit = { [weak self] _ in self?.endRename(commit: true, refocus: true) }
        field.onCancel = { [weak self] in self?.endRename(commit: false, refocus: true); return true }
        // Clicking elsewhere keeps what was typed.
        let observer = NotificationCenter.default.addObserver(forName: NSControl.textDidEndEditingNotification, object: field.field, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.endRename(commit: true, refocus: false) }
        }
        renaming = (id, field, observer)
        field.focus()
        field.field.currentEditor()?.selectAll(nil)
    }

    private func endRename(commit: Bool, refocus: Bool) {
        guard let r = renaming else { return }
        renaming = nil
        NotificationCenter.default.removeObserver(r.observer)
        let text = r.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        r.field.removeFromSuperview()
        if commit, let s = data.snapshot.session(r.id) {
            let name: String? = text.isEmpty || text == s.name ? nil : text
            if name != SidebarNames.name(for: s) {
                SidebarNames.set(name, tabId: s.id, claudeSessionId: s.claudeSessionId)
                onRename?(s.id, name)
            }
            renderTree()
        }
        // Back to the terminal, without switching sessions (a rename from the context menu of another
        // row must not select it; finding 20).
        if refocus { MFocus.backToTerminal(from: view) }
    }

    // MARK: Drag to reorder projects

    private func dragProject(_ row: TreeRow, _ start: NSEvent) {
        guard grouping == .project, query.isEmpty, case .project(let key)? = row.model?.kind, let window = view.window else { return }
        let spans = list.projectSpans()
        guard spans.count > 1, let from = spans.firstIndex(where: { $0.key == "p|\(key)" }) else { return }
        let range = dropRange(spans.map(\.key), from: from)
        row.isPressed = true
        var target = from
        var cancelled = false
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) {
            if e.type == .leftMouseUp { break }
            if e.type == .keyDown {
                if e.keyCode == 53 { cancelled = true; break }   // Esc puts it back (finding 21)
                continue
            }
            list.autoscroll(with: e)
            let y = list.convert(e.locationInWindow, from: nil).y
            target = spans.firstIndex { y < ($0.top + $0.bottom) / 2 } ?? spans.count
            // T5: pinned projects stay above the others: a drag moves within its own part of the list.
            target = min(max(target, range.lowerBound), range.upperBound)
            list.showInsertion(at: target < spans.count ? spans[target].top - DT.Space.s4 : spans[spans.count - 1].bottom + DT.Space.s4)
        }
        list.hideInsertion()
        row.isPressed = false
        guard !cancelled else { return }
        moveProject(spans.map(\.key), from: from, to: target)
    }

    /// Where the project at `from` may be dropped (insertion indexes): pinned ones among the pinned, the rest
    /// below them.
    func dropRange(_ spanKeys: [String], from: Int) -> ClosedRange<Int> {
        let pins = Set(PinnedProjects.paths)
        let pinnedCount = spanKeys.prefix { pins.contains(String($0.dropFirst(2))) }.count
        return from < pinnedCount ? 0...pinnedCount : pinnedCount...spanKeys.count
    }

    /// Moves the project at `from` to insertion index `target` among `spanKeys` ("p|path", top to bottom) and
    /// remembers the order.
    func moveProject(_ spanKeys: [String], from: Int, to target: Int) {
        var keys = spanKeys.map { String($0.dropFirst(2)) }
        let moved = keys.remove(at: from)
        let to = target > from ? target - 1 : target
        guard to != from else { return }
        keys.insert(moved, at: to)
        projectOrder = keys + projectOrder.filter { !keys.contains($0) }
        if persists { UserDefaults.standard.set(projectOrder, forKey: Self.orderKey) }
        renderTree()
    }

    // MARK: Keyboard and filter

    private func handleKey(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch e.keyCode {
        case 125: moveCursor(1)
        case 126: moveCursor(-1)
        case 36, 76: activateCursor()
        case 123: horizontal(collapse: true)
        case 124: horizontal(collapse: false)
        case 53:
            if !query.isEmpty { setQuery("") } else if let id = data.selectedId { onSelect?(id) }
        case 51:
            if !query.isEmpty { setQuery(String(query.dropLast())) }
        default:
            guard let ch = e.characters, !ch.isEmpty,
                  ch.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }),
                  !(query.isEmpty && ch == " ") else { return false }
            setQuery(query + ch)
        }
        return true
    }

    func setQuery(_ q: String) {
        guard q != query else { return }
        query = q
        if searchField.stringValue != q { searchField.stringValue = q }
        let show = !q.isEmpty
        if searchField.isHidden == show {
            searchField.isHidden = !show
            header.isHidden = show
            if !show, view.window?.firstResponder === searchField.field.currentEditor() { focusList(keyboard: false) }
        }
        renderTree()
        if show { cursorKey = focusableKeys.first { $0.hasPrefix("s|") } ?? focusableKeys.first }
        updateCursor()
    }

    private func openFirstMatch() {
        // A session first; else an idle pinned project (its home sheet), so Return works on a filtered pin too.
        let pinnedIdle = focusableKeys.first { (rowPool[$0] as? TreeRow)?.model?.empty == true }
        guard let key = focusableKeys.first(where: { $0.hasPrefix("s|") }) ?? pinnedIdle, let row = rowPool[key] as? TreeRow else { return }
        tapped(row)
    }

    private func listFocusChanged(_ focused: Bool) {
        if focused, cursorKey.map({ !focusableKeys.contains($0) }) ?? true {
            cursorKey = data.selectedId.map { "s|\($0)" }.flatMap { focusableKeys.contains($0) ? $0 : nil } ?? focusableKeys.first
        }
        updateCursor(reveal: focused)
    }

    func moveCursor(_ d: Int) {
        guard !focusableKeys.isEmpty else { return }
        let i = cursorKey.flatMap { focusableKeys.firstIndex(of: $0) } ?? (d > 0 ? -1 : focusableKeys.count)
        cursorKey = focusableKeys[max(0, min(focusableKeys.count - 1, i + d))]
        updateCursor(reveal: true)
    }

    func activateCursor() {
        guard let key = cursorKey, let row = rowPool[key] as? TreeRow else { return }
        tapped(row)
    }

    func horizontal(collapse: Bool) {
        guard let key = cursorKey, let m = (rowPool[key] as? TreeRow)?.model else { return }
        switch m.kind {
        case .project(let path):
            if !m.empty, collapse != m.collapsed { toggleCollapse(path) }
        case .session where collapse:
            if let p = parentKey[key] { cursorKey = p; updateCursor(reveal: true) }
        default: break
        }
    }

    /// `reveal` scrolls the cursor row into view: only on the user's own moves, never on a streaming reload.
    private func updateCursor(reveal: Bool = false) {
        let show = list.isFocused
        for (key, v) in rowPool { (v as? TreeRow)?.keyboardCursor = show && key == cursorKey }
        if reveal, show, let key = cursorKey, let row = rowPool[key] { row.scrollToVisible(row.bounds) }
    }

    // MARK: Account menu (V2)

    private func menuModel() -> AccountMenuView.Model {
        AccountMenuView.Model(
            accounts: data.accounts.map { a in
                let u = data.usage[a.id]
                let reset = u?.session?.resetsAt.map { Fmt.until($0) }
                return .init(account: a, percent: u?.session?.percent, reset: reset, stale: u?.stale ?? true, read: u?.readWords(), login: AccountLogin.problem(for: a))
            },
            awake: data.awake,
            stats: "\(AppName.shown) · " + (data.statsOverride ?? SelfStats.line()),
            current: currentPage)
    }

    /// Opens the account menu above its button (or closes it). Built on click, shown in the same frame.
    func toggleAccountMenu() {
        if let host = accountMenu?.host, !host.isDismissed { host.dismiss(); return }
        let content = AccountMenuView(menuModel())
        content.onPick = { [weak self] id in self?.openSheet(id) }
        content.onToggleAwake = { [weak self] in self?.toggleAwake() }
        guard let p = MPopover.present(content, from: menuButton, width: menuButton.bounds.width, inset: DT.Space.s4,
                                       onDismiss: { [weak self] in self?.menuButton.isSelected = false }) else { return }
        content.host = p
        p.window?.makeFirstResponder(content)
        accountMenu = content
        menuButton.isSelected = true
    }

    private func openSheet(_ id: String) {
        if let cb = onOpenSheet { cb(id) } else { onOpenPage?(id) }
    }

    private func toggleAwake() {
        if let cb = onToggleAwake { cb() } else if let store { store.awake.toggle() } else { data.awake.toggle() }
        if let store { data.awake = store.awake.isOn }
        accountMenu?.apply(menuModel())
        if !AwakeController.isOwner, let w = view.window {
            MToast.show("Only the installed app keeps the Mac awake. This is a test copy.", symbol: "moon", in: w)
        }
    }

    // MARK: Persistence keys

    private static let groupingKey = "sidebarGrouping"
    private static let collapsedKey = "sidebarCollapsedProjects"
    private static let orderKey = "sidebarProjectOrder"
    private static func savedGrouping() -> SessionSnapshot.Grouping {
        UserDefaults.standard.string(forKey: groupingKey) == "account" ? .account : .project
    }
}
