import AppKit

// The bottom of the sidebar, the accounts on their shelf (HANDOVER, "Sidebar, account shelf"; `shelf` in the prototype): headed like every other
// group, with Settings where Projects keeps its buttons, and a ring with its crest per account under it. Up to four carry
// their names; more are smaller and go by their crests. On the rail the same from top to bottom: the heading's two
// buttons, then the accounts that say most. A ring and a button are one view in both places, so that they travel as the rows above them do.

@MainActor
final class SideShelf: NSView, MTipSide {
    var tipSide: TipSide { folded ? .right : .above }
    private var accounts: [SideAccount] = []
    private var items: [AccountButton] = []
    /// The accounts with a place on the rail, and "+4" for the others.
    private var railed: [String] = []
    private var rest: RestButton?
    private let settings = MIconButton("settings", label: "Settings", size: .row), activity = MIconButton("chart", label: "Activity", size: .row)
    private let heading = SideHeading("Accounts")
    /// At the heading's end; on the rail over the accounts.
    private var buttons: [MIconButton] { [activity, settings] }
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
    /// On the rail: Activity and Settings, a larger step, the accounts. The order of the open sidebar, so that nothing has to
    /// pass anything else on its way there.
    func high(in window: CGFloat) -> CGFloat {
        guard folded else { return Self.height }
        let most = window < 640 ? 2 : 4
        if most != room { room = most; syncRail(animated: SideRow.foldsSoftly) }
        return SideList.Rail.step * CGFloat(buttons.count + cells) + (cells == 0 ? 0 : SideList.Rail.group) + DT.Space.s8
    }
    private var cells: Int { railed.count + (rest == nil ? 0 : 1) }
    private var room = 4

    override init(frame: NSRect) {
        super.init(frame: frame)
        settings.toolTip = Commands.tip(.settings)
        settings.onClick = { [weak self] in if let self { self.onSettings?(self.settings) } }
        activity.toolTip = Commands.tip(.activity)
        activity.onClick = { [weak self] in if let self { self.onActivity?(self.activity) } }
        heading.others = buttons
        for v in [heading, logIn] + buttons as [NSView] { v.wantsLayer = true; addSubview(v) }
        syncRail(animated: false)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ list: [SideAccount]) {
        guard list != accounts else { return }
        let same = list.map(\.id) == accounts.map(\.id), rail = Self.firsts(list, room).map(\.id)
        accounts = list
        if same {
            for (b, a) in zip(items, list) { b.show(a) }
            if rail == railed { return }
        } else {
            items.forEach { $0.removeFromSuperview() }
            let many = list.count > 4
            items = list.map { button($0, size: many ? 28 : 40, named: !many) }
        }
        syncRail(animated: false)
        needsLayout = true
        superview?.needsLayout = true   // on the rail it is as high as it has accounts
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in MainActor.assumeIsolated { self?.items.forEach { $0.ready() } } }
    }
    /// Who has a place on the rail, and who is seen now.
    private func syncRail(animated: Bool) {
        railed = Self.firsts(accounts, room).map(\.id)
        let more = accounts.count - railed.count
        if (rest?.n ?? 0) != more || rest?.all != accounts.count {
            rest?.removeFromSuperview(); rest = nil
            if more > 0 {
                let r = RestButton(more, of: accounts.count)
                r.onClick = { [weak self, weak r] in if let self, let r { self.showRest(from: r) } }
                r.isHidden = true
                addSubview(r)
                rest = r
            }
        }
        for b in items {
            b.rail = folded && railed.contains(b.account.id)
            // one without a place there stays where it is, and goes before the sheet is over it
            b.wantsLayer = true
            see(b, !folded || b.rail, animated)
        }
        for b in buttons { b.size = folded ? .toolbar : .row; b.isFocusable = folded }
        if let rest { see(rest, folded, animated) }
        // (the rings come down past its word)
        if !folded, animated, heading.isHidden { heading.isHidden = false; MMotion.showAfter(heading, 0.22, fresh: true) } else { see(heading, !folded, animated) }
        see(logIn, !folded && accounts.isEmpty, animated)
    }
    /// Gone at once; there again once what travels over its place has passed.
    private func see(_ v: NSView, _ on: Bool, _ animated: Bool) {
        v.wantsLayer = true
        if on, animated, v !== heading, v.isHidden || v.layer?.animation(forKey: MMotion.opacityKey)?.isRemovedOnCompletion == false { MMotion.showAfter(v) } else { MMotion.show(v, on, animated: animated) }
    }

    /// The ones there is no room for, by their names; one that is chosen does what its ring would.
    private func showRest(from r: NSView) {
        let shown = Set(railed)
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
    func restyle() { heading.label.tone = SideInk.quiet; heading.needsLayout = true; items.forEach { $0.restyle() }; needsLayout = true }

    func fold(_ on: Bool, animated: Bool) {
        guard on != folded else { return }
        folded = on
        heading.folded = on
        syncRail(animated: animated)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // from the window's foot, also while the taller rail comes in its place
        let base = bounds.height - Self.height, side = SideList.Sizes.side, aside = folded ? SideList.Edge.toRail : 0
        heading.frame = NSRect(x: side, y: base + DT.Space.s4, width: bounds.width - side * 2, height: DT.Size.sectionHeader)
        // Over the whole width: the first ring begins where the heading's word does, the last ends where its button's drawing
        // does (and the times above). A few stay together.
        let top = heading.frame.maxY, lead = SideList.Edge.x, trail = DT.Space.s12 + (DT.Size.iconButtonInRow - 14) / 2
        let many = items.count > 4, ring: CGFloat = many ? 28 : 40, inRow = many ? (items.count > 6 ? (items.count + 1) / 2 : items.count) : items.count
        let step = inRow < 2 ? 64 : min(inRow > 2 ? 96 : 64, (bounds.width - lead - trail - ring) / CGFloat(inRow - 1))
        for (i, b) in items.enumerated() where !b.rail {
            let mid = lead + ring / 2 + (step * CGFloat(i % inRow)).rounded(), w = many ? 32 : min((step / 2).rounded(.down) * 2, 80)
            b.frame = NSRect(x: (mid - w / 2).rounded() + aside, y: top + CGFloat(i / inRow) * 32, width: w, height: many ? 32 : 70)
        }
        // where the lists' headings have theirs: 24 apart 2, 12 from the sheet
        let z = DT.Size.iconButtonInRow
        for (i, b) in buttons.reversed().enumerated() where !folded { b.frame = NSRect(x: bounds.width - DT.Space.s12 - z - (z + DT.Space.s2) * CGFloat(i), y: (heading.frame.midY - z / 2).rounded(), width: z, height: z) }
        // nobody yet: a row whose drawing begins where the heading does
        logIn.frame = NSRect(x: side + aside, y: top + DT.Space.s4, width: max(0, bounds.width - side * 2), height: DT.Size.field)
        // the rail
        func cell(_ y: CGFloat) -> NSRect { SideList.Rail.rect(y).offsetBy(dx: aside - SideList.Edge.toRail, dy: 0) }
        let under = SideList.Rail.step * CGFloat(buttons.count) + SideList.Rail.group
        for (i, b) in items.filter(\.rail).enumerated() { b.frame = cell(under + SideList.Rail.step * CGFloat(i)) }
        // (unfolded, where it was seen last from the window's foot)
        let high = SideList.Rail.step * CGFloat(buttons.count + cells) + SideList.Rail.group + DT.Space.s8, first = bounds.height - high
        rest?.frame = cell(first + under + SideList.Rail.step * CGFloat(railed.count))
        guard folded else { return }
        for (i, b) in buttons.enumerated() { b.frame = cell(SideList.Rail.step * CGFloat(i)) }
    }
    /// What only goes aside with the paper: it has no other place on the rail.
    var glides: [NSView] { [heading.label, logIn] + (rest.map { [$0] } ?? []) }

    /// Where the rings and the two buttons stand, by their middles, and how large the rings are.
    struct Spots { fileprivate var at: [ObjectIdentifier: (middle: NSPoint, size: CGFloat)] = [:] }
    func spots(in v: NSView) -> Spots {
        layoutSubtreeIfNeeded()
        var s = Spots()
        for b in items { s.at[ObjectIdentifier(b)] = (b.mark.convert(NSPoint(x: b.mark.bounds.midX, y: b.mark.bounds.midY), to: v), b.mark.size) }
        for b in buttons { s.at[ObjectIdentifier(b)] = (b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: v), 0) }
        return s
    }
    /// They have their new places already and come from `old`, as a row does (`SideRow.glide`).
    func glide(from old: Spots, in v: NSView, over time: TimeInterval, key: String) {
        let now = spots(in: v)
        for b in items as [NSView] + buttons {
            guard let a = old.at[ObjectIdentifier(b)], let z = now.at[ObjectIdentifier(b)], let l = b.layer else { continue }
            MMotion.shift(l, to: NSPoint(x: a.middle.x - z.middle.x, y: a.middle.y - z.middle.y), over: time, key: key)
            if let b = b as? AccountButton { b.mark.glide(from: a.size, over: time, key: key); b.keepName(over: time) }
        }
    }
    #if DEBUG
    /// For films and checks: every ring there is by its account's name, and the two buttons.
    var ringsForChecks: [(name: String, ring: AccountRing, onRail: Bool)] { items.map { ($0.account.name, $0.mark, railed.contains($0.account.id)) } }
    var buttonsForChecks: [MIconButton] { buttons }
    var restForChecks: NSView? { rest }
    #endif

    // MARK: One account

    private final class AccountButton: MInteractiveView {
        private(set) var account: SideAccount
        private let ring: AccountRing, wide: CGFloat
        /// Its name under it: goes early as the sidebar folds and comes late, when the ring stands over it again.
        private let name: MWords?
        var mark: AccountRing { ring }
        var onPoint: ((Bool) -> Void)?
        /// It stands in a cell of the rail.
        var rail = false {
            didSet {
                guard rail != oldValue else { return }
                ring.size = rail ? 28 : wide
                needsLayout = true
                guard let name else { return }
                if !rail, SideRow.foldsSoftly { MMotion.showAfter(name) } else { MMotion.show(name, !rail, animated: SideRow.foldsSoftly) }
            }
        }

        init(_ a: SideAccount, size: CGFloat, named: Bool) {
            account = a
            wide = size
            name = named ? MWords(a.name, font: DT.font(.caption, .medium), color: DT.ink2, align: .center, line: 14) : nil
            ring = AccountRing(a.crest, name: a.name, used: a.used.map { CGFloat($0) } ?? AccountRing.unknown, tight: a.tight.map { CGFloat($0) }, standing: a.standing, spoken: a.words.isEmpty ? nil : a.words, size: size)
            super.init(frame: .zero)
            wantsLayer = true
            ring.grows = true
            ring.setAccessibilityElement(false)
            addSubview(ring)
            if let name { name.wantsLayer = true; name.setAccessibilityElement(false); addSubview(name) }
            say()
        }
        func ready() { if window != nil { mark.ready(for: rail ? wide : 28) } }
        func restyle() { name?.font = DT.font(.caption, .medium); name?.needsDisplay = true; needsLayout = true; needsDisplay = true }
        required init?(coder: NSCoder) { fatalError() }

        func show(_ a: SideAccount) {
            guard a != account else { return }
            account = a
            name?.text = a.name
            ring.show(crest: a.crest, name: a.name, used: a.used.map { CGFloat($0) } ?? AccountRing.unknown, tight: a.tight.map { CGFloat($0) }, standing: a.standing, spoken: a.words.isEmpty ? nil : a.words)
            say()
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
        override func hoverChanged() { super.hoverChanged(); name?.color = isHovered ? DT.ink : DT.ink2; onPoint?(isHovered) }
        override func layout() {
            super.layout()
            let z = ring.size
            ring.frame = NSRect(x: ((bounds.width - z) / 2 * 2).rounded() / 2, y: name != nil && !rail ? DT.Space.s6 : (bounds.height - z) / 2, width: z, height: z)
            if let name { let w = rail ? name.frame.width : bounds.width; name.frame = NSRect(x: (ring.frame.midX - w / 2).rounded(), y: ring.frame.midY + (rail ? -7 : under), width: w, height: 14) }
        }
        /// How far under its ring's middle the name begins.
        private var under: CGFloat { wide / 2 + DT.Space.s4 }
        /// On the way to the rail it stays under its ring until it is gone. Its place there is behind the ring: under the lowest
        /// one it would be half outside the window, and AppKit draws only what is inside.
        func keepName(over time: TimeInterval) {
            guard let l = name?.layer else { return }
            l.removeAnimation(forKey: "side.stay")
            if rail { MMotion.run(l, "position.y", from: Double(under + 7), to: Double(under + 7), duration: time, additive: true, hold: true, key: "side.stay") }
        }
        override func draw(_ dirtyRect: NSRect) {
            shrinkForPress()
            if !washIsLayer, let w = stateWash() { MDraw.shape(bounds, radius: DT.Radius.control, fill: w.color) }
        }
    }

    /// "+4": the accounts there is no room for.
    private final class RestButton: MInteractiveView {
        let n: Int, all: Int
        init(_ n: Int, of all: Int) {
            self.n = n; self.all = all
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
