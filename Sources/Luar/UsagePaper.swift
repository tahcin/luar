import AppKit
import Combine

// The Usage sheet (the prototype's `defs.usage` in sheets.js): the news as a headline, each account with its
// crest, one number, one bar and the week in words, and the evening ahead painted into the foot of the sheet.
//
//   let u = UsagePaper(.live(store: store))           for SheetHost; `fittingHeight(most)`, `light(accountId)`
//   UsagePaper(.init(read: { … }))                    anything else (pictures, checks)
//
// It redraws when a reading or a forecast changes, and once by itself at the next moment something it says stops being
// true (a reset, a reading that gets old). Nothing runs in between.

struct UsageSource {
    /// The lines as of a moment.
    var read: @MainActor (Date) -> [UsageLine]
    /// Calls back whenever they may have changed; what it returns is kept as long as the sheet is open.
    var watch: @MainActor (@escaping @MainActor () -> Void) -> [Any] = { _ in [] }
    /// Starts a login; the control it came from.
    var logIn: (@MainActor (String, NSView) -> Void)?
    /// What it all went into.
    var activity: (@MainActor () -> Void)?
    /// The app looks by itself, and this tells it that somebody is waiting.
    var asks = false
    var opened: @MainActor () -> Void = {}
    var now: () -> Date = { Date() }

    @MainActor static func live(store: Store, logIn: @escaping @MainActor (Account, NSView) -> Void) -> UsageSource {
        var s = UsageSource(read: { now in
            UsageLine.all(store.accounts, usage: store.usage, forecast: { DataSpine.shared?.forecast($0) ?? .unknown }, now: now)
        })
        s.asks = UsageLook.isOn
        s.opened = { store.usageOpened() }
        s.watch = { again in
            // @Published tells before the value is set: look on the next turn.
            let soon = { DispatchQueue.main.async { MainActor.assumeIsolated { again() } } }
            let names = [DataSpine.didChange, AccountLogin.didChange, AccountPrefs.didChange, UsageLook.didChange]
            return [store.$usage.dropFirst().sink { _ in soon() }, store.$accounts.dropFirst().sink { _ in soon() }]
                + names.map { NotificationCenter.default.publisher(for: $0).sink { _ in soon() } }
        }
        s.logIn = { id, from in if let a = store.accounts.first(where: { $0.id == id }) { logIn(a, from) } }
        return s
    }
}

/// The sheet's page, for SheetHost.
@MainActor
final class UsagePage: SheetPage {
    let pageId = "usage", title = "Usage"
    let viewController = NSViewController()
    let paper: UsagePaper
    private var asked: String?, visible = false
    var sheetWidth: CGFloat { UsagePaper.width }
    func sheetHeight(_ most: CGFloat) -> CGFloat { paper.fittingHeight(most) }

    init(env: MainPageEnvironment) {
        let work = AccountWork(env: env) { title, why in Toasts.failed(title, why) }
        var source = UsageSource.live(store: env.store) { a, _ in work.logIn(a) }
        source.activity = { env.showPage?("activity", nil) }
        paper = UsagePaper(source)
        viewController.view = paper
    }
    func makesRoom(forBack width: CGFloat) { paper.taken = width }
    func setVisible(_ on: Bool) { visible = on; if on { paper.opened(); if let asked { paper.light(asked) } } }
    /// The account somebody asked about.
    func apply(filter: ActivityFilter) { asked = filter.accountId; if visible { paper.light(asked) } }
}

@MainActor
final class UsagePaper: NSView {
    static let width: CGFloat = 860
    /// The title line of a sheet that draws its own top, and its margins.
    static let bar: CGFloat = 44, pad: CGFloat = 40

    private let source: UsageSource
    private(set) var lines: [UsageLine] = []
    private(set) var news = UsageNews(title: "", lead: "")
    private var keeps: [Any] = []
    private var wake: DispatchWorkItem?

    /// From when the numbers are, small and once.
    private let when = MWords("", font: DT.font(.footnote), color: DT.ink3)
    /// What the button that leads back takes of the title line.
    var taken: CGFloat = 0 { didSet { if taken != oldValue { needsLayout = true } } }
    private let name = MWords("Usage", font: DT.font(.body, .semibold), align: .center)
    let close = MSheet.closeButton()
    private let scroll = NSScrollView(), page = Page()
    private let title = MWords("", font: DT.display(), balanced: true), lead = MWords("", font: DT.lead(), color: DT.ink2, line: 22)
    private(set) var rows: [UsageRow] = []
    private(set) var evening: EveningPane?
    private var empty: MEmptyState?
    private(set) var nothingRead = false
    private let edge = MScrollEdge()
    private lazy var activity: MLink? = source.activity.map { go in
        let l = MLink("Activity") { go() }
        l.toolTip = "What it went into (\(Commands.key(.activity) ?? ""))"
        return l
    }

    init(_ source: UsageSource) {
        self.source = source
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 600))
        if let activity { page.addSubview(activity) }
        addSubview(name)
        addSubview(when)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        // The evening reaches the sheet's edge; the page keeps its own margins.
        MScroll.install(scroll, reserve: false)
        scroll.documentView = page
        page.addSubview(title)
        page.addSubview(lead)
        addSubview(scroll)
        edge.track(scroll)
        addSubview(edge)
        addSubview(close)
        title.setAccessibilityRole(.staticText)
        refresh()
        keeps = source.watch { [weak self] in self?.refresh() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// It came on screen.
    func opened() { source.opened() }

    // MARK: What it says

    func refresh() {
        let now = source.now(), (next, label) = UsageLine.settle(source.read(now), now: now)
        let news = UsageNews.make(next, asks: source.asks, now: now)
        // Before the first reading the title says so, once: the accounts are plain rows, and there is no evening to draw.
        nothingRead = !next.isEmpty && next.allSatisfy { $0.readAt == nil && $0.used == nil && $0.short != "Looking" && ($0.standing == .unknown || $0.standing == .loggedOut) }
        title.text = news.title
        lead.text = news.lead
        lead.isHidden = news.lead.isEmpty
        when.text = label ?? ""
        self.news = news
        if next.map(\.id) != lines.map(\.id) || (next.count > 4) != (lines.count > 4) {
            rows.forEach { $0.removeFromSuperview() }
            rows = next.map { l in
                let r = UsageRow(l, many: next.count > 4)
                r.onLogIn = { [weak self] from in self?.source.logIn?(l.id, from) }
                page.addSubview(r)
                return r
            }
        } else { for (r, l) in zip(rows, next) { r.show(l) } }
        rows.forEach { $0.isPlain = nothingRead }
        lines = next
        showEvening(now)
        showEmpty()
        let host = MFocus.overlayHost(of: self)
        host?.needsLayout = true
        needsLayout = true
        sleep(now)
    }

    private func showEvening(_ now: Date) {
        guard !lines.isEmpty, !nothingRead else { evening?.removeFromSuperview(); evening = nil; return }
        if let evening { evening.show(lines.map { $0.evening(now: now) }, now: now) } else {
            let e = EveningPane(lines.map { $0.evening(now: now) }, now: now)
            page.addSubview(e)
            evening = e
        }
    }

    private func showEmpty() {
        title.isHidden = lines.isEmpty
        guard lines.isEmpty else { empty?.removeFromSuperview(); empty = nil; return }
        guard empty == nil else { return }
        let e = MEmptyState(art: .scene("no-accounts"), title: "No accounts yet", message: "Add a Claude account in Accounts, and what is used of it shows here.")
        page.addSubview(e)
        empty = e
    }

    /// One wake-up, at the next moment something here stops being so.
    private func sleep(_ now: Date) {
        wake?.cancel(); wake = nil
        let next = lines.flatMap { l -> [Date?] in
            // It says from when it is once it isn't new, and what it foretold ends.
            let read = l.used == nil ? nil : l.readAt?.addingTimeInterval(UsageLine.saysAge)
            var over: Date?
            if case .early(let m) = l.standing { over = l.resets?.addingTimeInterval(-Double(m) * 60) }
            return [l.resets, read, over]
        }.compactMap { $0 }.filter { $0 > now }.min()
        guard let next else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if self?.window != nil { self?.refresh() } } }
        wake = w
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + next.timeIntervalSince(now) + 1, execute: w)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { wake?.cancel(); wake = nil; keeps = [] }
    }

    /// Lights an account's row for a moment: the one somebody asked about.
    func light(_ id: String?) {
        guard let id, let r = rows.first(where: { $0.line.id == id }) else { return }
        layoutSubtreeIfNeeded()
        r.scrollToVisible(r.bounds)
        // once the sheet has arrived
        DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.move) { [weak r] in MainActor.assumeIsolated { if let r { r.light() } } }
    }

    // MARK: Layout

    /// The prototype's two steps for a low window: closer rows, then closer lanes.
    private var windowHeight: CGFloat { window?.contentView?.bounds.height ?? 900 }

    private func arrange(_ width: CGFloat, place: Bool) -> CGFloat {
        let low = windowHeight <= 800, many = lines.count > 4, s = DT.Space.self
        guard !lines.isEmpty else {
            if place { empty?.frame = NSRect(x: 0, y: 0, width: width, height: 260) }
            return 260
        }
        let inner = width - Self.pad * 2
        var y = low ? 0 : s.s4
        // at the end of the title's line, as the choices are in Activity
        let a = activity?.intrinsicContentSize ?? .zero, room = inner - (a.width > 0 ? a.width + s.s24 : 0), t = title.size(within: room)
        if place {
            title.frame = NSRect(x: Self.pad, y: y, width: room, height: t.height)
            activity?.frame = NSRect(x: Self.pad + inner - a.width, y: y + ((40 - a.height) / 2).rounded() + 2, width: a.width, height: a.height)
        }
        y += t.height
        if !news.lead.isEmpty {
            let l = lead.size(within: inner)
            if place { lead.frame = NSRect(x: Self.pad, y: y + s.s4, width: inner, height: l.height) }
            y += s.s4 + l.height
        }
        y += low ? s.s8 : s.s16
        let h: CGFloat = many ? (low ? 30 : 36) : (low || nothingRead ? 52 : 72)
        for r in rows {
            if place { r.frame = NSRect(x: Self.pad, y: y, width: inner, height: h) }
            y += h
        }
        if let evening {
            y += low ? 0 : s.s12
            evening.setLow(windowHeight < 760)
            let e = evening.height
            if place { evening.frame = NSRect(x: 0, y: y, width: width, height: e) }
            y += e
        } else { y += Self.pad }
        return y
    }

    func fittingHeight(_ most: CGFloat) -> CGFloat { min(most, Self.bar + arrange(frame.width > 0 ? frame.width : Self.width, place: false)) }

    override func layout() {
        super.layout()
        let b = DT.Size.iconButton
        // beside the button that leads back, when there is one
        when.frame = NSRect(x: max(Self.pad, taken + DT.Space.s12), y: (Self.bar - 16) / 2, width: 200, height: 16)
        name.frame = NSRect(x: 0, y: (Self.bar - 18) / 2, width: bounds.width, height: 18)
        close.frame = NSRect(x: bounds.width - b - DT.Space.s8, y: ((Self.bar - b) / 2).rounded(), width: b, height: b)
        scroll.frame = NSRect(x: 0, y: Self.bar, width: bounds.width, height: max(0, bounds.height - Self.bar))
        edge.frame = NSRect(x: 0, y: Self.bar, width: bounds.width, height: DT.Space.hairline)
        let h = arrange(bounds.width, place: true)
        page.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(h, scroll.frame.height))
    }

    final class Page: NSView { override var isFlipped: Bool { true } }
}

// MARK: - One account

/// Crest, name and plan over a sentence; the number, its bar and the week under it. `many`: one line, with the week in the
/// tooltip.
@MainActor
final class UsageRow: NSView {
    private(set) var line: UsageLine
    let many: Bool
    var onLogIn: ((NSView) -> Void)?
    private let crest: CrestView
    private let rest: Rest
    private var button: MButton?
    private static let number: CGFloat = 76
    /// The number, its bar and the week. In a narrow window with many accounts it leaves the short words their room.
    private var isNarrow: Bool { many && bounds.width < 740 }
    private var right: CGFloat { isNarrow ? 320 : 380 }

    init(_ line: UsageLine, many: Bool) {
        self.line = line; self.many = many
        crest = CrestView(line.crest, size: many ? 24 : 40)
        rest = Rest(many: many)
        super.init(frame: .zero)
        addSubview(crest)
        addSubview(rest)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        fill()
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ l: UsageLine) { guard l != line else { return }; line = l; fill() }

    private func fill() {
        crest.name = line.crest
        rest.line = line
        let asks = line.standing == .loggedOut || line.standing == .unknown && line.readAt == nil && line.short == "No Claude plan"
        rest.isHidden = asks || isPlain
        if asks, button == nil {
            let b = MButton("Log in")
            b.inRow = many
            b.onClick = { [weak self, weak b] in if let b { self?.onLogIn?(b) } }
            addSubview(b)
            button = b
        } else if !asks { button?.removeFromSuperview(); button = nil }
        button?.setAccessibilityLabel("Log in to \(line.name)")
        setAccessibilityLabel(line.spoken)
        needsLayout = true
        needsDisplay = true
    }

    /// The light stands 8 outside the crest, as the ground of any row does.
    func light() { MMotion.highlight(self, color: DT.press, radius: DT.Radius.control, out: DT.Space.s8) }
    /// Nothing is known of any account yet: its name and plan, and Log in where that is what is missing.
    var isPlain = false { didSet { if isPlain != oldValue { fill() } } }

    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let c = crest.size, x = bounds.width - right
        // (a crest has a tenth of its size of air around it: what is drawn begins where the words above and below begin)
        crest.frame = NSRect(x: -(c / 10).rounded(), y: ((bounds.height - c) / 2).rounded(), width: c, height: c)
        rest.frame = NSRect(x: x, y: 0, width: right, height: bounds.height)
        if let button {
            let s = button.intrinsicContentSize
            button.frame = NSRect(x: x + Self.number + DT.Space.s16, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        let x = crest.size + DT.Space.s16, end = bounds.width - right - DT.Space.s16, ink = line.wants ? DT.needs : DT.ink2
        if many {
            let n: CGFloat = isNarrow ? 148 : 168, f = DT.font(.body, .semibold)
            MDraw.words(line.name, in: NSRect(x: x, y: 0, width: n, height: bounds.height), font: f, color: DT.ink)
            if !isPlain || button != nil { MDraw.words(line.short + (line.asOf.map { ", " + $0 } ?? ""), in: NSRect(x: x + n + DT.Space.s12, y: 0, width: max(0, end + DT.Space.s16 - x - n - DT.Space.s12), height: bounds.height), font: DT.font(.body), color: ink) }
            return
        }
        let alone = isPlain && button == nil
        let f = DT.font(.headline, .semibold), h1 = DT.line(f.pointSize), h2 = alone ? 0 : DT.line(DT.font(.body).pointSize), y = ((bounds.height - h1 - h2) / 2).rounded(.down)
        let beside = [line.plan, line.asOf ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
        let plan = DT.font(.footnote), pw = beside.isEmpty ? 0 : MType.width(beside, plan) + DT.Space.s8
        let w = MDraw.words(line.name, in: NSRect(x: x, y: y, width: max(0, end - x - pw), height: h1), font: f, color: DT.ink, overflow: .fade)
        if pw > 0 {
            // on the name's own line
            let base = MType.baseline(MType.line(line.name, f), top: y, height: h1) - MType.baseline(MType.line(beside, plan), top: 0, height: 16)
            MDraw.words(beside, in: NSRect(x: x + w.rounded() + DT.Space.s8, y: base, width: pw, height: 16), font: plan, color: DT.ink3)
        }
        if !alone { MDraw.words(line.sentence, in: NSRect(x: x, y: y + h1, width: max(0, end + DT.Space.s16 - x), height: h2), font: DT.font(.body), color: ink) }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    /// The number and its bar. Only has something to say about the week when pointed at.
    final class Rest: MInteractiveView {
        let many: Bool
        var line: UsageLine? {
            didSet {
                toolTip = [line?.fiveHours?.line, line?.week, line?.weekTip].compactMap { $0 }.joined(separator: "\n")
                if toolTip?.isEmpty == true { toolTip = nil }
                needsDisplay = true
            }
        }
        init(many: Bool) {
            self.many = many
            super.init(frame: .zero)
            isFocusable = false
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func isAccessibilityElement() -> Bool { false }

        override func draw(_ dirtyRect: NSRect) {
            guard let line else { return }
            let x = UsageRow.number + DT.Space.s16, w = bounds.width - x, week = line.week
            // The week has no bar of its own here: once it is tight its words are warm.
            let tight = Double(line.wholeWeek?.used ?? 0) / 100, colour = tight >= UsageWarmth.tells && !line.isOld ? UsageWarmth.words(tight) : DT.ink3
            if many {
                // One line, and under its bar the week in small.
                let bar: CGFloat = 8, words: CGFloat = 14, h = week == nil ? bar : bar + DT.Space.s2 + words, y = ((bounds.height - h) / 2).rounded(.down)
                if let used = line.used {
                    UsageMarks.number(used, right: UsageRow.number, y: 0, height: bounds.height, ink: line.isOld ? DT.ink3 : DT.ink)
                    UsageMarks.bar(used, in: NSRect(x: x, y: y, width: w, height: bar), isOld: line.isOld)
                }
                if let week { MDraw.words(week, in: NSRect(x: x, y: line.used == nil ? ((bounds.height - words) / 2).rounded() : y + bar + DT.Space.s2, width: w, height: words), font: DT.tabular(.caption), color: colour) }
                return
            }
            let bar: CGFloat = 12, words: CGFloat = 16, h = week == nil ? bar : bar + DT.Space.s4 + words, y = ((bounds.height - h) / 2).rounded(.down)
            if let used = line.used {
                let ink = line.isOld ? DT.ink3 : DT.ink, f = DT.serif(DT.number().pointSize), sf = DT.serif(DT.font(.headline).pointSize)
                let big = MType.line("\(used)", f), sign = MType.line("%", sf), lh = DT.line(f.pointSize), sh = DT.line(sf.pointSize)
                // The word stands under the number, on the week's line.
                let sx = UsageRow.number - sign.width, top = week != nil ? y + (bar - lh) / 2 - 2 : ((bounds.height - lh - 14) / 2).rounded(), base = MType.baseline(big, top: top, height: lh)
                MDraw.words("\(used)", in: NSRect(x: 0, y: top, width: sx - 1, height: lh), font: f, color: ink, align: .right)
                MDraw.words("%", in: NSRect(x: sx, y: base - MType.baseline(sign, top: 0, height: sh), width: sign.width + 1, height: sh), font: sf, color: ink)
                MDraw.words("used", in: NSRect(x: 0, y: week != nil ? y + bar + DT.Space.s4 : top + lh - 3, width: UsageRow.number, height: words), font: DT.font(.footnote), color: DT.ink3, align: .right)
                UsageMarks.bar(used, in: NSRect(x: x, y: y, width: w, height: bar), isOld: line.isOld)
            }
            if let week { MDraw.words(week, in: NSRect(x: x, y: line.used == nil ? ((bounds.height - words) / 2).rounded() : y + bar + DT.Space.s4, width: w, height: words), font: DT.tabular(.footnote), color: colour) }
        }
    }
}

// MARK: - The evening, and what stands over it

/// The painting with its pointer: a line at that minute, and who can run then.
@MainActor
final class EveningPane: NSView, MHoverAware {
    private(set) var picture: UsageEvening
    private let say = MWords.voice("")
    private var now: Date
    private var low = false

    init(_ accounts: [EveningAccount], now: Date) {
        self.now = now
        picture = Self.make(accounts, now, low: false)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(picture)
        say.color = DT.ink2
        say.alphaValue = 0
        say.setAccessibilityElement(false)
        addSubview(say)
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func nextHour(_ now: Date) -> CGFloat {
        let next = Calendar.current.dateInterval(of: .hour, for: now)?.end ?? now
        return CGFloat(next.timeIntervalSince(now) / 60)
    }
    private static func make(_ a: [EveningAccount], _ now: Date, low: Bool) -> UsageEvening {
        UsageEvening(a, low: low, nextHour: nextHour(now)) { m in UsageLine.hour(now.addingTimeInterval(Double(m) * 60 + 1)) }
    }
    func show(_ a: [EveningAccount], now: Date) {
        // its hours stand on the minute it was made
        guard a != picture.accounts || abs(now.timeIntervalSince(self.now)) >= 60 else { return }
        self.now = now
        let p = Self.make(a, now, low: low)
        p.frame = picture.frame
        p.takeOver(picture)
        replaceSubview(picture, with: p)
        picture = p
        needsLayout = true
    }
    func setLow(_ on: Bool) { guard on != low else { return }; low = on; picture.show(picture.accounts, low: on); needsLayout = true }
    var height: CGFloat { picture.artSize.height }

    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        // in a window narrower than the sheet the evening's end is cut, not its beginning
        let s = picture.artSize
        picture.frame = NSRect(origin: .zero, size: s)
        say.frame = NSRect(x: UsageEvening.from, y: DT.Space.s6, width: max(0, bounds.width - UsageEvening.from - DT.Space.s16), height: 18)
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { look(at: p?.x) }

    func look(at x: CGFloat?) {
        let m = x.flatMap { picture.minute(at: $0) }
        picture.look(at: m)
        if let m { say.text = UsageMoment.say(picture.accounts, at: m, now: now) }
        say.alphaValue = m == nil ? 0 : 1
    }
}
