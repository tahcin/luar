import AppKit
import Combine

// The Accounts sheet in the new look (docs/redesign/HANDOVER.md, "Accounts: the passes"; `defs.accounts` in the
// prototype's sheets.js). Every account is a paper pass standing in a tray, in the sidebar's order. One is open, always as
// large as the window allows up to 560 by 452: its crest printed large, its name on the stub, its facts on the back. The
// others are slips; from five accounts on they tuck behind one another towards the open one, which never gives up room.
//
//   PassesController     what is true (PassFacts) in, what was asked for out (AccountWork, AccountPrefs)
//   PassesView           the tray: who stands where, keys, dragging, one pass to another
//   PassView             one pass: its paper, its slip, its front and back (AccountPassFaces.swift)

@MainActor
protocol PassHands: AnyObject {
    func rename(_ id: String, _ name: String)
    func wear(_ id: String, crest: String)
    func colour(_ id: String, _ own: String)
    /// nil: none, new sessions go by `StartAccount.Rule`.
    func makeDefault(_ id: String?)
    func arrange(_ ids: [String])
    func logIn(_ id: String)
    func show(_ session: PassSession)
    func newSession(_ id: String, from: NSView)
    func usage(_ id: String)
    func activity(_ id: String)
    func manage(_ id: String)
    func finder(_ id: String)
    func remove(_ id: String, from: NSView)
    /// A pass to fill in, and what became of it: nil, or what is wrong with the name.
    func beginAdding()
    func add(_ name: String) -> String?
    func stopAdding()
}

extension PassHands { func activity(_ id: String) {} }

// MARK: - Controller

@MainActor
final class PassesController: NSViewController, PassHands {
    private let env: MainPageEnvironment
    private lazy var work = AccountWork(env: env) { [weak self] title, why in Toasts.failed(title, why, in: self?.view.window) }
    let passes = PassesView()
    /// The pass to open on, before the first frame.
    var wanted: String?
    private var visible = false, adding = false, scheduled = false
    private var bag = Set<AnyCancellable>()
    private var observers: [NSObjectProtocol] = []

    init(env: MainPageEnvironment) {
        self.env = env
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        passes.hands = self
        view = passes
    }

    var sheetWidth: CGFloat { PassesView.width(PassFacts.accounts(env).count) }

    /// Opens the sheet on one account, or goes to it.
    func open(_ id: String) {
        guard visible else { wanted = id; return }
        refresh()
        passes.open(id)
    }

    func setVisible(_ on: Bool) {
        guard on != visible else { return }
        visible = on
        guard on else {
            bag.removeAll()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            return
        }
        _ = view
        adding = false
        env.store.usageOpened()
        passes.whyNoAdding = work.whyNotAdd()
        let poke: (Any) -> Void = { [weak self] _ in self?.soon() }
        env.store.$accounts.sink(receiveValue: poke).store(in: &bag)
        env.store.$usage.sink(receiveValue: poke).store(in: &bag)
        env.sessions?.$snapshot.sink(receiveValue: poke).store(in: &bag)
        for name in [AccountPrefs.didChange, AccountLogin.didChange, UsageLook.didChange, AccountWork.didChange, DataSpine.didChange, .mochiSettingsChanged] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.soon() }
            })
        }
        refresh()
        if let wanted { passes.open(wanted, animated: false) }
        wanted = nil
        passes.takeKeyboard()
    }

    /// @Published tells before the value is there, and in bursts.
    private func soon() {
        guard visible, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scheduled = false
                if self.visible { self.refresh() }
            }
        }
    }

    private func refresh() {
        var all = PassFacts.all(work)
        AccountProfiles.refresh(PassFacts.accounts(env)) { [weak self] in if self?.visible == true { self?.refresh() } }
        ActivityLately.look { [weak self] in if self?.visible == true { self?.refresh() } }
        // no login anywhere on this Mac: the tray starts with the pass to fill in
        if all.isEmpty, work.whyNotAdd() == nil { adding = true }
        if adding { all.append(PassFacts(id: PassesView.draft, crest: AccountPrefs.nextCrest(in: env.store.accounts), standing: .draft)) }
        passes.show(all)
    }

    private func account(_ id: String) -> Account? { env.store.accounts.first { $0.id == id } }

    // MARK: Deeds

    func rename(_ id: String, _ name: String) { if let a = account(id) { AccountPrefs.setDisplayName(name, for: a); refresh() } }
    func wear(_ id: String, crest: String) { if let a = account(id) { AccountPrefs.setCrest(crest, for: a); refresh() } }
    func colour(_ id: String, _ own: String) { OwnColour.choose(own, account: id); refresh() }
    func makeDefault(_ id: String?) { AccountPrefs.defaultAccountId = id; refresh() }
    func arrange(_ ids: [String]) {
        // one that is on its way keeps a place at the end, in case it comes back
        AccountPrefs.setOrder(ids + env.store.accounts.map(\.id).filter { !ids.contains($0) })
        refresh()
    }
    func logIn(_ id: String) {
        guard let a = account(id) else { return }
        work.logIn(a, first: AccountLogin.problem(for: a) == nil)
        soon()
    }
    func show(_ s: PassSession) {
        if let tab = s.tab { MainWindowController.existing?.select(tab) } else if let pid = s.host, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated { app.activate() }
    }
    func usage(_ id: String) { env.showPage?("usage", ActivityFilter(accountId: id)) }
    func activity(_ id: String) { env.showPage?("activity", ActivityFilter(accountId: id)) }
    func manage(_ id: String) {
        // an administrator's plan is the organisation's
        let page = AccountProfiles.of(id).map { $0.isTeam && $0.isAdmin } == true ? "https://claude.ai/admin-settings/organization" : "https://claude.ai/settings/billing"
        if let url = URL(string: page) { OpenRouter.open(.web(url)) }
    }
    func finder(_ id: String) { if let a = account(id) { NSWorkspace.shared.activateFileViewerSelecting([a.dir]) } }

    func newSession(_ id: String, from view: NSView) {
        guard let a = account(id) else { return }
        var items: [MMenu.Item] = [.header("New session on \(a.displayName) in")]
        items += work.projects().map { p in
            let r = MMenuRow(SessionStore.projectName(p)) { [weak self] in self?.work.start(a, in: p) }
            r.leading = .view(MMenuRow.picture(ProjectFaces.shared.drawing(for: p)))
            r.toolTip = (p as NSString).abbreviatingWithTildeInPath
            return .row(r)
        }
        if items.count > 1 { items.append(.separator) }
        let other = MMenuRow("Another folder…") { [weak self] in self?.chooseFolder(for: a) }
        other.leading = .view(MMenuRow.picture("folder"))
        items.append(.row(other))
        MMenu(items).present(from: view, alignTrailing: true)
    }
    private func chooseFolder(for a: Account) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Start"
        panel.message = "Pick the folder for a new session on \(a.displayName)"
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated { if response == .OK, let url = panel.url { self?.work.start(a, in: url.path) } }
        }
    }

    func remove(_ id: String, from view: NSView) {
        guard let a = account(id) else { return }
        let rest = PassFacts.all(work).filter { $0.id != id }, wasDefault = AccountPrefs.defaultAccountId == id
        let then = !wasDefault ? nil : rest.count == 1 ? "New sessions will start on \(rest[0].name)." : "New sessions will start \(StartAccount.Rule.now.place)."
        let neighbour = passes.neighbour(of: id)
        work.remove(a, then: then, from: view, in: self.view.window, show: { [weak self] in self?.show($0) }) { [weak self] in
            guard let self, self.visible else { return }
            self.passes.openNext = neighbour
            self.refresh()
            self.passes.takeKeyboard()
        }
    }

    func beginAdding() {
        guard work.whyNotAdd() == nil else { return }
        adding = true
        refresh()
        passes.open(PassesView.draft)
        passes.editName()
    }
    func add(_ name: String) -> String? {
        let folder = AccountWork.folderName(name)
        if folder.isEmpty { return name.isEmpty ? "Give it a name first" : "The name needs a letter or a digit" }
        if let problem = work.problem(folder) { return problem }
        guard env.openTab != nil else { return "Accounts are added in \(AppName.shown)’s main window" }
        adding = false
        work.add(folder, called: name)
        soon()
        return nil
    }
    func stopAdding() {
        adding = false
        refresh()
        passes.takeKeyboard()
    }
}

// MARK: - The tray

@MainActor
final class PassesView: NSView, MGrounded {
    static let draft = "new"
    static let open: CGFloat = 560, high: CGFloat = 452, loose: CGFloat = 88, gap: CGFloat = 8, bar: CGFloat = 44
    static let deck = 3 * (loose + gap), side = DT.Space.s32
    /// The bar, 8, the passes, and 32 under them.
    static let height = bar + gap + high + side
    /// A slip that goes on under its neighbour does so by this much.
    static let under: CGFloat = 20

    /// The sheet for so many accounts: 624, 720, 816 or 912 wide.
    static func width(_ n: Int) -> CGFloat { side * 2 + open + (n > 4 ? deck : CGFloat(max(0, n - 1)) * (loose + gap)) }

    var ground: Ground? { .desk }
    weak var hands: PassHands?
    private(set) var facts: [PassFacts] = []
    private(set) var openID: String?
    private(set) var turned = false
    /// The one to go to when the open one is taken away.
    var openNext: String?
    /// What was written on the pass that is being filled in, for when another one is looked at meanwhile.
    var draftName = ""
    private var views: [String: PassView] = [:]
    /// Every pass there is (for the checks).
    var passes: [PassView] { Array(views.values) }
    private let tray = Tray(), title = MWords("Accounts", font: DT.font(.body, .semibold)), close = MSheet.closeButton()
    let add = MButton("Add account", style: .ghost, symbol: "plus")
    var whyNoAdding: String? { didSet { add.disabledReason = whyNoAdding; add.isEnabled = whyNoAdding == nil } }
    /// Being carried: whose pass, and the order it would have if let go now.
    private var carried: (id: String, order: [String])?
    private var late: [PassFacts]?
    private var placing = false

    /// Clips nothing, takes no clicks beside its passes.
    private final class Tray: NSView { override var isFlipped: Bool { true } }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width(1), height: Self.height))
        wantsLayer = true
        [title, add, close, tray].forEach(addSubview)
        add.onClick = { [weak self] in self?.hands?.beginAdding() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { PassPaper.tray.setFill(); bounds.fill() }

    private var sheet: MSheet? { MFocus.overlayHost(of: self) as? MSheet }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        dressSheet()
        sheet?.onEscape = { [weak self] in self?.escape() ?? false }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; dressSheet() }
    /// The sheet's own paper is the tray, so that it grows out of its control in that colour.
    private func dressSheet() { sheet?.surface.paper?.skin.fill = DT.isDark(effectiveAppearance) ? .sheet : .desk }

    // MARK: Who stands where

    struct Slot: Equatable {
        enum Side { case open, left, right }
        /// The whole paper, with what goes on under the neighbour.
        var frame: CGRect, side: Side
        /// What is seen of it.
        var seen: CGFloat
    }
    struct Plan: Equatable { var slots: [Slot], deck: Bool, open: CGFloat }

    /// `width`: from the first pass to the last. Up to four stand loose while there is room; otherwise the slips share what
    /// the open pass leaves, and only when that is next to nothing it gives up some of its crest's side.
    static func plan(_ n: Int, open i: Int, width w: CGFloat, height h: CGFloat) -> Plan {
        guard n > 0 else { return Plan(slots: [], deck: false, open: 0) }
        let others = CGFloat(n - 1)
        if n <= 4, open + others * (loose + gap) <= w || n == 1 {
            let o = min(open, w)
            var x = ((w - o - others * (loose + gap)) / 2).rounded()
            let slots = (0..<n).map { j -> Slot in
                let z = j == i ? o : loose
                defer { x += z + gap }
                return Slot(frame: CGRect(x: x, y: 0, width: z, height: h), side: j == i ? .open : j < i ? .left : .right, seen: z)
            }
            return Plan(slots: slots, deck: false, open: o)
        }
        let least = others * 30, rest = max(min(deck, w - open), min(least, w - 440)), o = min(open, w - rest), start = ((w - o - rest) / 2).rounded()
        func at(_ k: Int) -> CGFloat { start + (rest * CGFloat(k) / others).rounded() }
        let slots = (0..<n).map { j -> Slot in
            if j == i { return Slot(frame: CGRect(x: at(j), y: 0, width: o, height: h), side: .open, seen: o) }
            let k = j < i ? j : j - 1, a = at(k) + (j < i ? 0 : o), z = at(k + 1) - at(k)
            return Slot(frame: CGRect(x: j < i ? a : a - under, y: 0, width: z + under, height: h), side: j < i ? .left : .right, seen: z)
        }
        return Plan(slots: slots, deck: true, open: o)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, s = add.intrinsicContentSize
        title.frame = NSRect(x: ((w - title.intrinsicContentSize.width) / 2).rounded(), y: 13, width: title.intrinsicContentSize.width, height: 18)
        close.frame = NSRect(x: w - 36, y: 8, width: 28, height: 28)
        add.frame = NSRect(x: close.frame.minX - DT.Space.s4 - s.width, y: 8, width: s.width, height: s.height)
        tray.frame = NSRect(x: Self.side, y: Self.bar + Self.gap, width: max(0, w - Self.side * 2), height: max(0, bounds.height - Self.bar - Self.gap - Self.side))
        if !placing { arrange(from: nil) }
    }

    /// Puts every pass where it belongs. `old`: where they were seen until now (in the window); from there they go.
    private func arrange(from old: [String: CGRect]?, order: [String]? = nil) {
        // stillness: the tray fades over to how it is now
        if old != nil, MMotion.reduceMotion { MMotion.crossfade(tray, duration: DT.Motion.fast) }
        let ids = order ?? facts.map(\.id), i = ids.firstIndex(of: openID ?? "") ?? 0
        let plan = Self.plan(ids.count, open: i, width: tray.bounds.width, height: tray.bounds.height)
        // turned round on the way: all of them go on from one moment, or gaps open between them
        if views.values.contains(where: \.goes) { MMotion.begin = CACurrentMediaTime() }
        defer { MMotion.begin = 0 }
        // the open one over all, the others the further away the lower
        let up = carried?.id
        func height(_ k: Int) -> Int { ids[k] == up ? 1000 : k == i ? 500 : k < i ? k : 400 - k }
        let covered = old.map { cuts(ids, $0, height) } ?? [:]
        for (j, id) in ids.enumerated() {
            guard let v = views[id], let f = facts.first(where: { $0.id == id }) else { continue }
            let slot = plan.slots[j]
            v.isLifted = carried?.id == id
            v.stand(slot, deck: plan.deck, alone: ids.count == 1, facts: f, turned: slot.side == .open && turned, moves: old != nil)
            if carried?.id != id { v.frame = slot.frame } else { v.setFrameSize(slot.frame.size) }
            if let old, let r = old[id] {
                let cut = covered[id] ?? (0, 0), r = tray.convert(r, from: nil)
                v.glide(from: CGRect(x: r.minX + cut.left, y: r.minY, width: r.width - cut.left - cut.right, height: r.height), cut: cut.left)
            } else if old == nil { v.settle() } else { MMotion.appear(v) }
        }
        let turn = ids.indices.sorted { height($0) < height($1) }.compactMap { views[ids[$0]] }
        guard tray.subviews != turn else { return }
        let box = Box(turn)
        withExtendedLifetime(box) {
            tray.sortSubviews({ a, b, c in
                let at = Unmanaged<Box>.fromOpaque(c!).takeUnretainedValue().at
                return (at[ObjectIdentifier(a)] ?? 0) < (at[ObjectIdentifier(b)] ?? 0) ? .orderedAscending : .orderedDescending
            }, context: Unmanaged.passUnretained(box).toOpaque())
        }
    }
    /// Two neighbours that change who covers whom do it at once, and neither may leap: what was covered of the one that comes
    /// over the other starts out as if it weren't there, and grows on the way. `old` in the window.
    private func cuts(_ ids: [String], _ old: [String: CGRect], _ height: (Int) -> Int) -> [String: (left: CGFloat, right: CGFloat)] {
        #if DEBUG
        if FilmPace.without.contains("join") { return [:] }
        #endif
        let level = Dictionary(tray.subviews.enumerated().compactMap { k, v in (v as? PassView).map { ($0.id, k) } }, uniquingKeysWith: { a, _ in a })
        var out: [String: (left: CGFloat, right: CGFloat)] = [:]
        for j in ids.indices.dropLast() {
            let a = ids[j], b = ids[j + 1]
            guard let ra = old[a], let rb = old[b], let la = level[a], let lb = level[b], ra.minX < rb.minX, (la > lb) != (height(j) > height(j + 1)) else { continue }
            let both = ra.maxX - rb.minX
            // (more than that: one that is carried lies over the other)
            guard both > 0, both <= Self.under * 2, both < min(ra.width, rb.width) / 2 else { continue }
            if la > lb { out[b, default: (0, 0)].left = both } else { out[a, default: (0, 0)].right = both }
        }
        return out
    }
    private final class Box { let at: [ObjectIdentifier: Int]; init(_ v: [NSView]) { at = Dictionary(uniqueKeysWithValues: v.enumerated().map { (ObjectIdentifier($1), $0) }) } }

    /// Where every pass is seen right now, in the window.
    private func seen() -> [String: CGRect] { views.mapValues { tray.convert($0.shown, to: nil) } }

    // MARK: Showing

    func show(_ new: [PassFacts]) {
        // nothing changes places under a hand
        guard carried == nil else { late = new; return }
        guard new != facts || views.isEmpty else { return }
        let first = views.isEmpty, from = first ? nil : seen(), same = new.map(\.id) == facts.map(\.id)
        let i = facts.firstIndex { $0.id == openID } ?? 0
        facts = new
        if !new.contains(where: { $0.id == openID }) {
            openID = openNext.flatMap { n in new.contains { $0.id == n } ? n : nil } ?? new.first { $0.isDefault }?.id ?? new[safe: min(i, new.count - 1)]?.id
            turned = false
        }
        openNext = nil
        for (id, v) in views where !new.contains(where: { $0.id == id }) {
            views[id] = nil
            MMotion.disappear(v) { v.removeFromSuperview() }
        }
        if !new.contains(where: { $0.id == Self.draft }) { draftName = "" }
        for f in new where views[f.id] == nil {
            let v = PassView(f.id)
            v.tray = self
            views[f.id] = v
            tray.addSubview(v)
        }
        let begun = new.contains { $0.id == Self.draft }
        add.isEnabled = whyNoAdding == nil && !begun
        add.disabledReason = whyNoAdding ?? (begun ? "Finish the new account first" : nil)
        guard !same || first else { arrange(from: first ? nil : from); return }
        // more or fewer passes: the sheet goes to its new width, and they go along
        placing = true
        if !first { sheet?.resize(width: Self.width(new.count), over: DT.Motion.make) }
        placing = false
        layoutSubtreeIfNeeded()
        arrange(from: from)
    }

    func open(_ id: String, animated: Bool = true) {
        guard facts.contains(where: { $0.id == id }), id != openID || turned else { return }
        MTip.hide()
        let from = seen()
        openID = id
        turned = false
        arrange(from: animated ? from : nil)
        if animated { say(facts.first { $0.id == id }?.spoken()) }
    }
    func turn() {
        guard let id = openID, let v = views[id], facts.first(where: { $0.id == id })?.standing != .draft else { return }
        MTip.hide()
        turned.toggle()
        arrange(from: seen())
        v.focusTurn()
    }
    /// The stamp comes down on the pass that was just made the default.
    func press() { openID.flatMap { views[$0] }?.pressStamp() }

    func neighbour(of id: String) -> String? {
        guard let i = facts.firstIndex(where: { $0.id == id }) else { return nil }
        return facts[safe: i + 1]?.id ?? facts[safe: i - 1]?.id
    }

    // MARK: Keyboard

    /// The open pass has it, so that the arrows work at once.
    func takeKeyboard() { if let v = openID.flatMap({ views[$0] }), window?.firstResponder !== v { window?.makeFirstResponder(v) } }
    func editName() { openID.flatMap { views[$0] }?.editName() }

    private func escape() -> Bool {
        if carried != nil { drop(cancel: true); return true }
        if let v = openID.flatMap({ views[$0] }), v.leaveName() { takeKeyboard(); return true }
        if openID == Self.draft, facts.count > 1 { hands?.stopAdding(); return true }
        if turned { turn(); return true }
        return false
    }

    /// ← and →: the next pass. With ⌥ the open one changes places with it.
    func keys(_ e: NSEvent) -> Bool {
        guard let by = [123: -1, 124: 1][Int(e.keyCode)] else { return false }
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .option { if let id = openID { move(id, by: by) }; return true }
        guard mods.isEmpty else { return false }
        if let i = facts.firstIndex(where: { $0.id == openID }), let n = facts[safe: i + by] { open(n.id); takeKeyboard() }
        return true
    }

    // MARK: Order

    func canMove(_ id: String, by: Int) -> Bool {
        let ids = facts.filter { $0.standing != .draft }.map(\.id)
        return ids.firstIndex(of: id).map { ids.indices.contains($0 + by) } ?? false
    }
    func move(_ id: String, by: Int) {
        guard canMove(id, by: by), let i = facts.firstIndex(where: { $0.id == id }) else { return }
        var ids = facts.map(\.id).filter { $0 != Self.draft }
        ids.swapAt(i, i + by)
        hands?.arrange(ids)
        say("\(facts.first { $0.id == id }?.name ?? ""), \(i + by + 1) of \(ids.count)")
    }

    func canCarry(_ id: String) -> Bool { id != Self.draft && facts.filter { $0.standing != .draft }.count > 1 }
    /// A pass goes along with the pointer; the others make room where it would stand.
    func carry(_ v: PassView, by dx: CGFloat, from start: CGRect) {
        guard canCarry(v.id) else { return }
        let ids = facts.map(\.id)
        if carried == nil { carried = (v.id, ids); MTip.hide(); arrange(from: seen()) }
        v.frame.origin.x = min(max(start.minX + dx, -v.frame.width / 2), tray.bounds.width - v.frame.width / 2)
        guard let now = carried?.order else { return }
        // where it would go: after every other whose middle it has passed, as they stand without it
        let rest = now.filter { $0 != v.id }, plan = Self.plan(now.count, open: now.firstIndex(of: openID ?? "") ?? 0, width: tray.bounds.width, height: tray.bounds.height)
        var to = rest.filter { id in now.firstIndex(of: id).map { plan.slots[$0].frame.midX < v.frame.midX } ?? false }.count
        if rest.last == Self.draft { to = min(to, rest.count - 1) }
        var order = rest
        order.insert(v.id, at: to)
        guard order != now else { return }
        let from = seen()
        carried?.order = order
        arrange(from: from, order: order)
    }
    func drop(cancel: Bool = false) {
        guard let c = carried else { return }
        let from = seen(), ids = facts.map(\.id)
        carried = nil
        views[c.id]?.letGo()
        let missed = late
        late = nil
        if !cancel, c.order != ids {
            facts = c.order.compactMap { id in facts.first { $0.id == id } }
            arrange(from: from)
            hands?.arrange(c.order.filter { $0 != Self.draft })
        } else {
            arrange(from: from)
            if let missed { show(missed) }
        }
    }

    // MARK: What a pass asks for

    func makeDefault(_ id: String?) {
        hands?.makeDefault(id)
        if id != nil { press() }
        takeKeyboard()
    }

    func menu(for id: String, from v: PassView) {
        guard let f = facts.first(where: { $0.id == id }), f.standing != .draft else { return }
        func row(_ t: String, _ icon: String, _ key: String? = nil, why: String? = nil, on: Bool = true, _ act: @escaping () -> Void) -> MMenu.Item {
            let r = MMenuRow(t, shortcut: key, enabled: on && why == nil, action: act)
            r.leading = .view(MMenuRow.picture(icon, enabled: on && why == nil))
            r.toolTip = why
            return .row(r)
        }
        var items: [MMenu.Item] = []
        if !f.isIn, f.standing != .loggingIn(nil) { items += [row("Log in", "key") { [weak self] in self?.hands?.logIn(id) }] }
        if f.isIn || f.isDefault, facts.count > 1 { items.append(row(f.isDefault ? PassFacts.wayBack : "Start new sessions here", "home") { [weak self] in self?.open(id); self?.makeDefault(f.isDefault ? nil : id) }) }
        items.append(row("New session…", "plus", why: f.noSessionBecause) { [weak self, weak v] in if let v { self?.hands?.newSession(id, from: v) } })
        items.append(row("Rename", "pencil") { [weak self] in self?.open(id); self?.editName() })
        if facts.count > 1 {
            items += [.separator, row("Move left", "back", "⌥←", on: canMove(id, by: -1)) { [weak self] in self?.move(id, by: -1) },
                      row("Move right", "arrow-right", "⌥→", on: canMove(id, by: 1)) { [weak self] in self?.move(id, by: 1) }]
        }
        items += [.separator, row("Show in Finder", "folder") { [weak self] in self?.hands?.finder(id) }]
        if facts.count > 1 { items.append(row("Remove account…", "trash", why: f.staysBecause) { [weak self, weak v] in if let v { self?.hands?.remove(id, from: v) } }) }
        MMenu(items).present(from: v)
    }

    func say(_ words: String?) {
        guard let words, !words.isEmpty, let window else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
