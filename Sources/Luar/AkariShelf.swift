import AppKit

// The bottom of the new sidebar (HANDOVER, "Sidebar, account shelf"; `shelf` in the prototype): headed like every other
// group, with Settings where Projects keeps its buttons, and a ring with its crest per account under it. Up to four carry
// their names; more are smaller and go by their crests. On the rail: the accounts that say most, and
// the heading's two buttons.

@MainActor
final class AkariShelf: NSView, MTipSide {
    var tipSide: TipSide { folded ? .right : .above }
    private var accounts: [SideAccount] = []
    private var items: [AccountButton] = []
    private var thin: [AccountButton] = []
    private var rest: RestButton?
    private let settings = MIconButton("settings", label: "Settings", size: .row), activity = MIconButton("chart", label: "Activity", size: .row)
    private lazy var heading = SideHeading("Accounts", acts: SideActs([activity, settings]))
    /// The same two as in the heading, at the rail's foot.
    private let thinActivity = MIconButton("chart", label: "Activity"), thinSettings = MIconButton("settings", label: "Settings")
    private(set) var folded = false

    /// Clicked: its id, and the ring (a sheet grows from it).
    var onAccount: ((SideAccount, NSView) -> Void)?
    var onSettings: ((NSView) -> Void)?
    var onActivity: ((NSView) -> Void)?
    /// Nobody is logged in yet: the one thing the shelf has to offer then.
    var onLogIn: ((NSView) -> Void)?
    private lazy var logIn: MRow = {
        let r = MRow("Log in to Claude", leading: .symbol("plus")) { [weak self] in if let self { self.onLogIn?(self.logIn) } }
        r.isQuiet = true
        r.slotGap = SideList.Edge.gap   // its words under the projects' names
        return r
    }()
    /// The pointer rests on an account (after half a second), or on none.
    var onPoint: ((String?) -> Void)?
    private var pointing: DispatchWorkItem?

    static var height: CGFloat { DT.Size.sectionHeader + 88 }
    /// On the rail: the accounts, a larger step, Activity and Settings.
    func high(in window: CGFloat) -> CGFloat {
        guard folded else { return Self.height }
        let most = window < 640 ? 2 : 4
        if most != room { room = most; build() }
        return SideList.Rail.step * CGFloat(2 + thin.count + (rest == nil ? 0 : 1)) + (thin.isEmpty ? 0 : SideList.Rail.group) + DT.Space.s8
    }
    private var room = 4

    override init(frame: NSRect) {
        super.init(frame: frame)
        settings.toolTip = Commands.tip(.settings)
        settings.onClick = { [weak self] in if let self { self.onSettings?(self.settings) } }
        activity.toolTip = Commands.tip(.activity)
        activity.onClick = { [weak self] in if let self { self.onActivity?(self.activity) } }
        thinSettings.toolTip = settings.toolTip
        thinSettings.onClick = { [weak self] in if let self { self.onSettings?(self.thinSettings) } }
        thinActivity.toolTip = activity.toolTip
        thinActivity.onClick = { [weak self] in if let self { self.onActivity?(self.thinActivity) } }
        for v in [heading, logIn, thinActivity, thinSettings] as [NSView] { addSubview(v) }
        syncFold(animated: false)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ list: [SideAccount]) {
        guard list != accounts else { return }
        let same = list.map(\.id) == accounts.map(\.id) && Self.firsts(list, room).map(\.id) == Self.firsts(accounts, room).map(\.id)
        accounts = list
        if same {
            for b in items + thin { if let a = list.first(where: { $0.id == b.account.id }) { b.show(a) } }
            return
        }
        build()
    }
    private func build() {
        let list = accounts
        (items + thin).forEach { $0.removeFromSuperview() }
        rest?.removeFromSuperview(); rest = nil
        let many = list.count > 4
        items = list.map { button($0, size: many ? 28 : 40, named: !many) }
        let first = Self.firsts(list, room)
        thin = first.map { button($0, size: 28, named: false) }
        if list.count > first.count {
            let r = RestButton(list.count - first.count, of: list.count)
            r.onClick = { [weak self, weak r] in if let self, let r { self.showRest(from: r) } }
            addSubview(r)
            rest = r
        }
        syncFold(animated: false)
        needsLayout = true
        superview?.needsLayout = true   // on the rail it is as high as it has accounts
    }

    /// The ones there is no room for, by their names; one that is chosen does what its ring would.
    private func showRest(from r: NSView) {
        let shown = Set(thin.map(\.account.id))
        let rows: [MMenu.Item] = accounts.filter { !shown.contains($0.id) }.map { a in
            let m = MMenuRow(a.name) { [weak self, weak r] in if let self, let r { self.onAccount?(a, r) } }
            m.leading = .view(AccountRing(a.crest, name: a.name, used: a.used.map { CGFloat($0) } ?? AccountRing.unknown, tight: a.tight.map { CGFloat($0) }, standing: a.standing, size: 16))
            m.detail = a.words.isEmpty ? nil : a.words
            return .row(m)
        }
        MMenu([.header("More accounts")] + rows).present(from: r)
    }

    /// On the rail there is room for four. Of more, the three that say most: logged out, running out early, then the ones
    /// that work, then the ones that are used up. In their usual order.
    static func firsts(_ all: [SideAccount], _ room: Int = 4) -> [SideAccount] {
        guard all.count > room else { return all }
        let turn: [AccountStanding: Int] = [.loggedOut: 0, .early: 1, .fine: 2, .out: 3]
        let ids = Set(all.enumerated().sorted { (turn[$0.element.standing]!, $0.offset) < (turn[$1.element.standing]!, $1.offset) }.prefix(room - 1).map(\.element.id))
        return all.filter { ids.contains($0.id) }
    }

    private func button(_ a: SideAccount, size: CGFloat, named: Bool) -> AccountButton {
        let b = AccountButton(a, size: size, named: named)
        b.onClick = { [weak self, weak b] in if let self, let b { self.point(nil); self.onAccount?(b.account, b) } }
        b.onPoint = { [weak self, weak b] on in self?.point(on ? b?.account.id : nil) }
        addSubview(b)
        return b
    }

    private func point(_ id: String?) {
        pointing?.cancel(); pointing = nil
        guard let id else { onPoint?(nil); return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.onPoint?(id) } }
        pointing = w
        DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.tipWait, execute: w)
    }

    /// One account's ring, for the hint that hangs on it.
    func ring(of id: String) -> NSView? { items.first { $0.account.id == id }?.mark }

    /// The desk got a painting, or lost it.
    func restyle() { heading.label.tone = SideInk.quiet; heading.needsLayout = true; (items + thin).forEach { $0.needsDisplay = true }; needsLayout = true }

    func fold(_ on: Bool, animated: Bool) {
        guard on != folded else { return }
        folded = on
        syncFold(animated: animated)
        needsLayout = true
    }
    private func syncFold(animated: Bool) {
        let narrow = thin as [NSView] + [thinActivity, thinSettings] + (rest.map { [$0] } ?? []), wide = items as [NSView] + [heading]
        logIn.isHidden = folded || !accounts.isEmpty
        for (list, on) in [(narrow, folded), (wide, !folded)] {
            for v in list { v.wantsLayer = true; if on, folded, animated { MMotion.showAfter(v) } else { MMotion.show(v, on, animated: animated) } }
        }
    }

    override func layout() {
        super.layout()
        // from the window's foot, also while the taller rail comes in its place
        let base = bounds.height - Self.height, side = SideList.Sizes.side, aside = folded ? SideList.Edge.toRail : 0
        heading.folded = folded
        heading.frame = NSRect(x: side, y: base + DT.Space.s4, width: bounds.width - side * 2, height: DT.Size.sectionHeader)
        // Over the whole width: the first ring begins where the heading's word does, the last ends where its button's drawing
        // does (and the times above). A few stay together.
        let top = heading.frame.maxY, lead = SideList.Edge.x, trail = DT.Space.s12 + (DT.Size.iconButtonInRow - 14) / 2
        let many = items.count > 4, ring: CGFloat = many ? 28 : 40, inRow = many ? (items.count > 6 ? (items.count + 1) / 2 : items.count) : items.count
        let step = inRow < 2 ? 64 : min(inRow > 2 ? 96 : 64, (bounds.width - lead - trail - ring) / CGFloat(inRow - 1))
        for (i, b) in items.enumerated() {
            let mid = lead + ring / 2 + (step * CGFloat(i % inRow)).rounded(), w = many ? 32 : min((step / 2).rounded(.down) * 2, 80)
            b.frame = NSRect(x: (mid - w / 2).rounded() + aside, y: top + CGFloat(i / inRow) * 32, width: w, height: many ? 32 : 70)
        }
        // nobody yet: a row whose drawing begins where the heading does
        logIn.frame = NSRect(x: side + aside, y: top + DT.Space.s4, width: max(0, bounds.width - side * 2), height: DT.Size.field)
        // the rail
        func cell(_ y: CGFloat) -> NSRect { SideList.Rail.rect(y).offsetBy(dx: aside - SideList.Edge.toRail, dy: 0) }
        for (i, v) in (thin as [NSView] + (rest.map { [$0] } ?? [])).enumerated() { v.frame = cell(SideList.Rail.step * CGFloat(i)) }
        let held = thin.count + (rest == nil ? 0 : 1), foot = SideList.Rail.step * CGFloat(held) + (held == 0 ? 0 : SideList.Rail.group)
        thinActivity.frame = cell(foot); thinSettings.frame = cell(foot + SideList.Rail.step)
    }
    /// What goes to the rail's middle line and comes from it with the list's drawings: all of it, as one.
    var glides: [NSView] { [heading.label, logIn, thinActivity, thinSettings] + items as [NSView] + thin as [NSView] + (rest.map { [$0] } ?? []) }

    // MARK: One account

    private final class AccountButton: MInteractiveView {
        private(set) var account: SideAccount
        private let ring: AccountRing, named: Bool
        var mark: NSView { ring }
        var onPoint: ((Bool) -> Void)?

        init(_ a: SideAccount, size: CGFloat, named: Bool) {
            account = a
            self.named = named
            ring = AccountRing(a.crest, name: a.name, used: a.used.map { CGFloat($0) } ?? AccountRing.unknown, tight: a.tight.map { CGFloat($0) }, standing: a.standing, spoken: a.words.isEmpty ? nil : a.words, size: size)
            super.init(frame: .zero)
            wantsLayer = true
            ring.setAccessibilityElement(false)
            addSubview(ring)
            say()
        }
        required init?(coder: NSCoder) { fatalError() }

        func show(_ a: SideAccount) {
            guard a != account else { return }
            let renamed = a.name != account.name
            account = a
            ring.show(crest: a.crest, name: a.name, used: a.used.map { CGFloat($0) } ?? AccountRing.unknown, tight: a.tight.map { CGFloat($0) }, standing: a.standing, spoken: a.words.isEmpty ? nil : a.words)
            say()
            if renamed { needsDisplay = true }
        }
        private func say() {
            let used = account.standing == .loggedOut || account.standing == .out ? nil : account.used.map(PlanShare.words(part:))
            // The week is why it is red: said first, and not twice.
            let why = account.standing == .loggedOut ? nil : UsageWarmth.why(used: account.used, tight: account.tight)
            let week = why == nil ? account.week : account.week.replacingOccurrences(of: #"^Week \d+% used, "#, with: "The week ", options: .regularExpression)
            let says = [why ?? used, account.words, week].compactMap { $0 }.filter { !$0.isEmpty }
            toolTip = ([account.name] + says).joined(separator: ". ")
            accessibilityText = toolTip
        }
        override var pressScale: CGFloat { DT.Motion.pressScale }
        override func stateWash() -> DT.Wash? { looksPressed ? .pressed : isHovered ? .hover : nil }
        override func hoverChanged() { super.hoverChanged(); onPoint?(isHovered) }
        override func layout() {
            super.layout()
            let z = ring.size
            ring.frame = NSRect(x: ((bounds.width - z) / 2 * 2).rounded() / 2, y: named ? DT.Space.s6 : (bounds.height - z) / 2, width: z, height: z)
        }
        override func draw(_ dirtyRect: NSRect) {
            shrinkForPress()
            if !washIsLayer, let w = stateWash() { MDraw.shape(bounds, radius: DT.Radius.control, fill: w.color) }
            guard named else { return }
            MDraw.words(account.name, in: NSRect(x: 0, y: ring.frame.maxY + DT.Space.s4, width: bounds.width, height: 14), font: DT.font(.caption, .medium),
                        color: isHovered ? DT.ink : DT.ink2, align: .center, overflow: .dots, line: 14)
        }
    }

    /// "+4": the accounts there is no room for.
    private final class RestButton: MInteractiveView {
        private let n: Int
        init(_ n: Int, of all: Int) {
            self.n = n
            super.init(frame: .zero)
            wantsLayer = true
            opensMenu = true
            toolTip = "\(all) accounts"
            accessibilityText = "\(n) more account\(n == 1 ? "" : "s")"
        }
        required init?(coder: NSCoder) { fatalError() }
        override func stateWash() -> DT.Wash? { looksPressed ? .pressed : isHovered ? .hover : nil }
        override func draw(_ dirtyRect: NSRect) {
            if !washIsLayer, let w = stateWash() { MDraw.shape(bounds, radius: DT.Radius.control, fill: w.color) }
            MDraw.words("+\(n)", in: bounds, font: DT.tabular(.caption, .medium), color: DT.ink2, align: .center)
        }
    }
}
