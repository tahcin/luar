import AppKit
import UniformTypeIdentifiers

// Activity (new look): the person's own page. What stands at its top holds for all of it: the sentence, what it is about and
// of when, and six numbers. Under them one part at a time: the year and its days, projects and accounts, models and cost, tools,
// or the hours. Every part is two columns that begin and end where those of the next one do.
//
// The index is read off the main thread, once per account, project or model (`ActivityIndex.history`), and once more per
// stretch of time (`facts`). The page it opens with is kept, so that it is there at once, and read again only when the index
// has counted something new.

struct ActivitySource {
    var people: @MainActor () -> [ActivityPerson]
    /// Off the main thread.
    var read: (ActivityFilter) -> ActivityReading
    /// One stretch of it: the filter, which, what `read` gave for that filter, and today. Off the main thread.
    var facts: (ActivityFilter, ActivityPeriod, ActivityHistory, String) -> ActivityFacts
    /// What ran on a day, and which of it can still be opened. Off the main thread.
    var day: (String, ActivityFilter) -> [(session: ActivitySession, opens: Bool)]
    /// 0 to 1 while the index is being built.
    var building: () -> Double? = { nil }
    /// This copy of the app counts by itself.
    var counts = true
    /// Has the index looked at everything since the app started?
    var hasLooked: () -> Bool = { true }
    /// Changes when something new was counted.
    var version: () -> String = { "" }
    var now: () -> Date = { Date() }
    var open: (@MainActor (ActivitySession) -> Void)?

    @MainActor static func live(_ env: MainPageEnvironment) -> ActivitySource {
        let store = env.store, index = ActivityIndex.shared
        let folders = Dictionary(store.accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var s = ActivitySource(
            people: {
                let all = AccountPrefs.ordered(store.accounts)
                return all.map { ActivityPerson(id: $0.id, name: $0.displayName, crest: AccountPrefs.crest(for: $0, in: all)) }
            },
            read: { index.history(filter: $0) },
            facts: { index.facts($0, $1, of: $2, today: $3) },
            day: { day, f in
                index.sessions(day: day, filter: f).sorted { $0.start < $1.start }.map { s in
                    // Claude can only go on with what it still has.
                    let there = folders[s.account].flatMap { ProjectPaths.transcript(account: $0, cwd: s.cwd, sessionId: s.sessionId) }.map { FileManager.default.fileExists(atPath: $0.path) }
                    return (s, there ?? false)
                }
            })
        s.building = { index.isBuilding ? index.progress : nil }
        s.counts = ActivityIndex.runsHere
        s.hasLooked = { index.lastPass.at != nil }
        s.version = { "\(index.lastPass.at?.timeIntervalSince1970 ?? 0) \(ActivityIndex.dayString(Date()))" }
        s.open = { [weak sessions = env.sessions] x in
            // one that is open already is only shown
            if let tab = sessions?.snapshot.live.first(where: { $0.claudeSessionId == x.sessionId && $0.isClaude }) { MainWindowController.existing?.select(tab.id); return }
            guard let a = store.accounts.first(where: { $0.id == x.account }) else { return Toasts.failed("It can’t go on", "The account it ran on isn’t here any more.") }
            if let wc = MainWindowController.existing { wc.dismissSheet(); BringIn.goOn(x.sessionId, a, x.cwd.isEmpty ? NSHomeDirectory() : x.cwd, wc) }
        }
        return s
    }
}

/// The sheet's page, for SheetHost.
@MainActor
final class ActivitySheet: SheetPage {
    let pageId = "activity", title = "Activity"
    let viewController = NSViewController()
    let paper: ActivityPaper
    var sheetWidth: CGFloat { ActivityPaper.width }
    /// Its upper edge stands where it is, whatever is on the page.
    var sheetPlace: MSheet.Place { .steady(ActivityPaper.most) }
    func sheetHeight(_ most: CGFloat) -> CGFloat { paper.fittingHeight(most) }
    private var visible = false, observers: [NSObjectProtocol] = [], again = false, lastRead = Date.distantPast

    init(env: MainPageEnvironment) {
        paper = ActivityPaper(.live(env))
        viewController.view = paper
    }

    /// One account's or one project's year ("View activity").
    func apply(filter: ActivityFilter) {
        paper.scope = ActivityFilter(accountId: filter.accountId, projectPath: filter.projectPath, model: filter.model)
    }

    func setVisible(_ on: Bool) {
        guard on != visible else { return }
        visible = on
        guard on else {
            if ActivityIndex.runsHere { ActivityIndex.shared.setInterest(false) }
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            DayTip.hide()
            paper.gone()
            return
        }
        if ActivityIndex.runsHere {
            ActivityIndex.shared.start()
            ActivityIndex.shared.setInterest(true)
        }
        let nc = NotificationCenter.default
        observers = [
            nc.addObserver(forName: ActivityIndex.didChange, object: nil, queue: .main) { [weak self] n in
                let changed = n.userInfo?["changed"] as? Bool ?? true
                MainActor.assumeIsolated { self?.counted(changed) }
            },
            nc.addObserver(forName: AccountPrefs.didChange, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.paper.peopleChanged() } },
            nc.addObserver(forName: You.didChange, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.paper.peopleChanged() } },
        ]
        paper.appear()
    }

    /// While the first count runs this comes every few seconds: read at most every three.
    private func counted(_ changed: Bool) {
        guard visible else { return }
        guard changed else { paper.unchanged(); return }
        let since = Date().timeIntervalSince(lastRead)
        guard since < 3 else { lastRead = Date(); paper.load(); return }
        guard !again else { return }
        again = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3 - since) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.again = false
                if self.visible { self.lastRead = Date(); self.paper.load() }
            }
        }
    }
}

@MainActor
final class ActivityPaper: NSView {
    static let width: CGFloat = 960, most: CGFloat = 664
    enum Part: Int, CaseIterable { case overview, projects, models, tools, hours
        var name: String { ["Overview", "Projects", "Models and cost", "Tools", "Hours"][rawValue] }
    }

    let source: ActivitySource
    /// One account, project or model, or several of these at once; its days aren't used.
    var scope = ActivityFilter() { didSet { if scope != oldValue { day = nil; if isLive { bring() } } } }
    private(set) var period = ActivityPeriod.all
    private var isLive = false
    private(set) var reading: ActivityReading?
    private(set) var facts: ActivityFacts?
    private(set) var day: String?
    private(set) var measure = ActivityMeasure.time
    private var people: [ActivityPerson] = []
    /// Everything the menu offers: what the reading of everything knew.
    private var projects: [String] = [], models: [String] = []

    /// What was read, while the sheet is open; of it only the page it opens with stays.
    private struct Kept { var version: String, reading: ActivityReading, facts: [ActivityPeriod: ActivityFacts] }
    private static var kept: [String: Kept] = [:]
    static func forget() { kept = [:] }
    private static func key(_ f: ActivityFilter) -> String { [f.accountId, f.projectPath, f.model].map { $0 ?? "" }.joined(separator: "\n") }
    private var key: String { Self.key(scope) }

    private let bar = MWords("Activity", font: DT.font(.body, .semibold), align: .center)
    let close = MSheet.closeButton()
    let scroll = NSScrollView()
    private let page = UsagePaper.Page(), edge = MScrollEdge()
    private let words = UsagePaper.Page(), title = MWords("", font: DT.display(), balanced: true), line = MWords("", font: DT.font(.body), color: DT.ink2)
    private let who = MButton("Everything", style: .pick), when = MButton("All time", style: .pick)
    private let back = MIconButton("back", label: "Earlier (←)"), next = MIconButton("arrow-right", label: "Later (→)")
    private let numbers = UsagePaper.Page()
    let year = YearGrid()
    private let foot = UsagePaper.Page()
    /// What squares and bars count.
    private let choice = MButton("Time", style: .pick)
    private(set) lazy var tabs = MSegmented(Part.allCases.map(\.name)) { [weak self] i in self?.show(Part(rawValue: i) ?? .overview) }
    private let legendView = LegendView()
    let bars = DayBars()
    private var dayList: RowList?
    private let dayBack = MIconButton("back", label: "Back to the days (Esc)", size: .row), dayName = MWords("", font: DT.font(.body, .semibold)), daySum = MWords("", font: DT.font(.footnote), color: DT.ink3, align: .right)
    private(set) var part = Part.overview
    /// The year and its days.
    private let overview = UsagePaper.Page()
    /// The other parts, made when they are first looked at.
    private(set) var pages: [Part: PartPage] = [:]
    private var opened: Set<String> = []
    private lazy var save = MIconButton("p-camera", label: "Save a picture…")
    private var retry: MButton?
    private var sequence = 0, slow: DispatchWorkItem?, isSlow = false
    private(set) var story: ActivityStory?

    init(_ source: ActivitySource) {
        self.source = source
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 640))
        focusRingType = .none
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        MScroll.install(scroll, reserve: false)
        scroll.documentView = page
        for v in [bar, scroll, edge, close] as [NSView] { addSubview(v) }
        edge.track(scroll)
        for v in [words, who, when, back, next, numbers, tabs, save] as [NSView] { addSubview(v) }
        page.addSubview(overview)
        overview.addSubview(year); overview.addSubview(foot)
        words.addSubview(title); words.addSubview(line)
        for v in [choice, legendView, bars, dayBack, dayName, daySum] as [NSView] { foot.addSubview(v) }
        for v in [words, numbers, overview, foot, year, bars, who, when, back, next] as [NSView] { v.wantsLayer = true }
        save.onClick = { [weak self] in self?.savePicture() }
        choice.trailingSymbol = "chevron-down"; choice.accessibilityRoleValue = .popUpButton
        choice.onClick = { [weak self] in self?.pickMeasure() }
        for b in [who, when] { b.trailingSymbol = "chevron-down"; b.accessibilityRoleValue = .popUpButton }
        title.setAccessibilityRole(.staticText)
        who.onClick = { [weak self] in self?.pickScope() }
        when.onClick = { [weak self] in self?.pickPeriod() }
        back.onClick = { [weak self] in self?.turn(-1) }
        next.onClick = { [weak self] in self?.turn(1) }
        dayBack.onClick = { [weak self] in self?.closeDay() }
        year.onDay = { [weak self] in self?.open(day: $0) }
        year.onMonth = { [weak self] m in guard let self else { return }; self.go(.month(m)) }
        year.onYear = { [weak self] y in guard let self else { return }; self.go(self.period == .year(y) ? .all : .year(y)) }
        bars.onBar = { [weak self] k, g in if g == .day { self?.open(day: k) } else if let m = MonthRef(g == .week ? ActivityPeriod.day(k, moved: 3) : k) { self?.go(.month(m)) } }
        people = source.people()
        render()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private var today: String { ActivityIndex.dayString(source.now()) }
    private var thisMonth: MonthRef { MonthRef(today) ?? MonthRef(2026, 1) }
    /// The year whose squares are shown.
    private var shownYear: Int { switch period { case .year(let y): return y; case .month(let m): return m.year; case .last: return period.days(today: today).to.flatMap { Int($0.prefix(4)) } ?? thisMonth.year
        case .all: return thisMonth.year } }
    private var history: ActivityHistory? { if case .counted(let h)? = reading { return h }; return nil }
    private var firstMonth: MonthRef { history?.first.flatMap { MonthRef($0) } ?? thisMonth }
    private var isAll: Bool { scope == ActivityFilter() }

    // MARK: Reading

    /// On screen now: what was read last time at once, and again only if there is something new.
    func appear() {
        isLive = true
        people = source.people()
        bring()
        takeKeyboard()
    }
    /// While the window is idle, before it was ever opened: what it opens with is read, so that the sheet has it as it comes.
    func warm(_ then: (@MainActor () -> Void)? = nil) {
        let k = Self.key(ActivityFilter())
        guard Self.kept[k]?.facts[.all] == nil, source.building() == nil else { return }
        let version = source.version(), read = source.read, tell = source.facts, now = today
        Self.queue.async {
            guard case .counted(let h) = read(ActivityFilter()) else { return }
            let x = tell(ActivityFilter(), .all, h, now)
            DispatchQueue.main.async { MainActor.assumeIsolated { if Self.kept[k]?.facts[.all] == nil { Self.kept[k] = Kept(version: version, reading: .counted(h), facts: [.all: x]) }; then?() } }
        }
    }
    /// What the menu offers comes from the reading of everything, also when the page is of one account or project from the start.
    private func learn() {
        guard case .counted(let h)? = Self.kept[Self.key(ActivityFilter())]?.reading, let f = Self.kept[Self.key(ActivityFilter())]?.facts[.all] else {
            if projects.isEmpty, !isAll { warm { [weak self] in guard let self, self.isLive, self.projects.isEmpty else { return }; self.learn(); self.render() } }
            return
        }
        projects = Self.names(h); models = f.models.map(\.name)
    }
    /// Closed: the page it opens with stays in memory, everything else goes.
    func gone() {
        isLive = false
        sequence += 1
        slow?.cancel(); slow = nil
        let first = Self.key(ActivityFilter())
        Self.kept = Self.kept.filter { $0.key == first }
        if let all = Self.kept[first]?.facts[.all] { Self.kept[first]?.facts = [.all: all] }
    }
    private func bring() {
        let k = Self.kept[key]
        learn()
        if let k, let f = k.facts[period] ?? (k.reading == .nothing ? ActivityFacts() : nil) { reading = k.reading; facts = f; factsOf = stand; render() }
        else if reading == nil { render() }
        guard k == nil || k?.version != source.version() || k?.facts[period] == nil || source.building() != nil else { return }
        // Nothing to show yet, or another part of it, which stays on screen until its numbers are there: at once. New numbers
        // for what is there already come when the sheet stands.
        if facts == nil || rendered != stand { load(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.sheet) { [weak self] in MainActor.assumeIsolated { if let self, self.isLive { self.load() } } }
    }
    func peopleChanged() { people = source.people(); render() }
    /// The index looked and found nothing new: only the first look changes what is said.
    func unchanged() { if reading != .none, history == nil { render() } }

    func load(from dx: CGFloat = 0) {
        sequence += 1
        let mine = sequence, f = scope, k = key, p = period, now = today, version = source.version(), read = source.read, tell = source.facts
        let had = Self.kept[k].flatMap { $0.version == version && source.building() == nil ? $0.reading : nil }
        if reading == nil, slow == nil {
            // under a sixth of a second nobody needs to be told
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { guard let self, self.reading == nil else { return }; self.isSlow = true; self.render() } }
            slow = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
        }
        Self.queue.async { [weak self] in
            let r = had ?? read(f)
            var x = ActivityFacts()
            if case .counted(let h) = r { x = tell(f, p, h, now) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, mine == self.sequence else { return }
                    self.slow?.cancel(); self.slow = nil; self.isSlow = false
                    if r != .failed {
                        if Self.kept[k]?.version != version { Self.kept[k] = Kept(version: version, reading: r, facts: [:]) }
                        Self.kept[k]?.reading = r
                        Self.kept[k]?.facts[p] = x
                    }
                    let same = self.reading == r && self.facts == x && self.rendered == self.stand
                    self.reading = r; self.facts = x; self.factsOf = self.stand
                    self.learn()
                    if same { self.unchanged() } else { self.render(from: dx) }
                    if let d = self.day { self.open(day: d, again: true) }
                }
            }
        }
    }
    private static let queue = DispatchQueue(label: "akari.activity", qos: .userInitiated)

    /// Projects by how much went into them, over all time.
    private static func names(_ h: ActivityHistory) -> [String] {
        var sum: [String: (Int, Int)] = [:]
        for m in h.months.values { for (p, s) in m.projects where !p.isEmpty { sum[p, default: (0, 0)].0 += s.minutes; sum[p, default: (0, 0)].1 += s.tokens } }
        return sum.sorted { ($0.value.0, $0.value.1, $1.key) > ($1.value.0, $1.value.1, $0.key) }.map(\.key)
    }
    /// The folder's name, with the one above it where two share it.
    private func called(_ path: String) -> String {
        guard !path.isEmpty else { return "No project" }
        let n = SessionStore.projectName(path)
        guard projects.contains(where: { $0 != path && SessionStore.projectName($0) == n }) else { return n }
        let up = SessionStore.projectName((path as NSString).deletingLastPathComponent)
        return up.isEmpty || up == "/" ? n : up + "/" + n
    }
    private func person(_ id: String) -> ActivityPerson? { people.first { $0.id == id } }

    // MARK: Showing

    /// What the page is showing, to know when it has to be built again.
    private struct Stand: Equatable { var key: String, period: ActivityPeriod }
    private var stand: Stand { Stand(key: key, period: period) }
    private var rendered: Stand?
    /// What `facts` are of: while others are being read the page stays as it is.
    private var factsOf: Stand?
    /// The stretch of time on the page.
    var built: ActivityPeriod? { rendered?.period }

    private var scopeName: String? {
        let names = [scope.accountId.map { person($0)?.name ?? "one account" }, scope.projectPath.map(called), scope.model.map(ActivityFmt.model)].compactMap { $0 }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }
    /// The person's name, where it has room.
    private var called: String {
        guard let n = You.name, MType.width(n + " and Claude", DT.display()) < 520 else { return "You" }
        return You.isRightToLeft(n) ? "\u{2068}\(n)\u{2069}" : n
    }

    private func render(from dx: CGFloat = 0) {
        if history != nil, factsOf != stand { return }
        let h = history, f = facts ?? ActivityFacts(), other = rendered != stand, first = rendered == nil, moves = isLive && window != nil && (dx != 0 || other && !first)
        // one page goes over into the other: it is never empty between them
        if moves { for v in [words, numbers, foot] + pages.values.map({ $0 as NSView }) { MMotion.crossfade(v, duration: DT.Motion.slide) } }
        story = nil
        if let h {
            var s = ActivityStory.tell(h, f, period, today: today, who: called, scope: scopeName, project: called)
            if let part = source.building() { s.line = "Still reading older sessions, \(Int(part * 100))% so far." }
            story = s
            title.text = s.title; line.text = s.line
        } else if reading == .failed {
            title.text = "The history can’t be read"
            line.text = "Its file on this Mac is damaged or locked. Your sessions are not in it, only the count of them."
        } else if reading == nil {
            title.text = isSlow ? "Reading your history" : " "; line.text = " "
        } else if source.building() != nil || source.counts && !source.hasLooked() {
            title.text = "Reading your history"
            line.text = source.building().map { "\(Int($0 * 100))% so far, the newest days first." } ?? "It fills in from the newest day back."
        } else if let scopeName {
            title.text = "Nothing in \(scopeName) yet"; line.text = "A day gets its colour once a session has run on it."
        } else {
            title.text = "\(called) and Claude"
            line.text = source.counts ? "It begins with your first session. A day gets its colour once one has run on it." : "This copy doesn’t count by itself, and there was nothing to show yet."
        }

        who.title = scopeName ?? "Everything"
        who.isHidden = h == nil && isAll || people.count < 2 && projects.count < 2 && models.count < 2 && isAll
        when.title = name(period)
        let stood = [who, when].map(\.frame.maxX), stepped = !back.isHidden
        for v in [when, back, next, numbers, foot, tabs, save] as [NSView] { v.isHidden = h == nil }
        if h == nil { part = .overview }
        // With all of it on the page there is nothing to step through, and no arrows. Else they say where they go, or why not.
        let earlier = beside(-1), later = beside(1)
        for (b, to, way, key, end) in [(back, earlier, "Earlier", "←", "Nothing before \(ActivityStory.date(h?.first ?? today, today))"), (next, later, "Later", "→", "That is today")] {
            if period == .all { b.isHidden = true }
            b.isEnabled = to != nil
            b.disabledReason = to == nil ? end : nil
            b.accessibilityText = way + (to.map { ", " + name($0) } ?? "")
            b.toolTip = to.map { name($0) + " (\(key))" }
        }
        year.isBlank = h == nil
        let month: Int = { if case .month(let m) = period { return m.month }; return 0 }(), chosen: Bool = { if case .year = period { return true }; return false }()
        let range: (from: String?, to: String?) = { if case .last = period { return self.period.days(today: self.today) }; return (nil, nil) }()
        year.show(h?.days ?? [:], year: shownYear, month: h == nil ? 0 : month, chosen: chosen, range: range, measure: measure, open: day, first: h?.first, today: today)
        year.isHidden = reading == .failed

        retry?.removeFromSuperview(); retry = nil
        if reading == .failed {
            let b = MButton("Try again") { [weak self] in self?.reading = nil; self?.load() }
            addSubview(b)
            retry = b
        }
        if let h {
            fillNumbers(h, f)
            fillFoot(f)
            if other || dx != 0 || f != builtOf { fillParts(f, keep: !other) }
            showPart()
        }
        rendered = stand
        needsLayout = true
        MFocus.overlayHost(of: self)?.needsLayout = true
        guard isLive, window != nil, h != nil, moves || first else { return }
        layoutSubtreeIfNeeded()
        // the arrows come or go: the choices make room for them, nothing else moves
        if !first, stepped == back.isHidden {
            for (v, x) in zip([who, when], stood) where !v.isHidden && v.frame.maxX != x { MMotion.arriveFrom(v, dx: x - v.frame.maxX, duration: DT.Motion.move) }
            if !back.isHidden { for b in [back, next] { MMotion.appear(b, duration: DT.Motion.slide) } }
        }
        if other { page.scroll(.zero) }
        let moved = [words, numbers, foot] + [pages[part] as NSView?].compactMap { $0 }
        if first { for v in moved { MMotion.appear(v, duration: DT.Motion.slide) } }
        if dx != 0 { for v in moved { MMotion.arriveFrom(v, dx: dx, duration: DT.Motion.slide) } }
    }

    private func fillNumbers(_ h: ActivityHistory, _ f: ActivityFacts) {
        numbers.subviews.forEach { $0.removeFromSuperview() }
        guard !f.isEmpty else { return }
        func compact(_ n: Int) -> [(String, String)] { let c = n < 10_000 ? ActivityFmt.int(n) : Fmt.compact(n), unit = c.last.map { $0.isLetter ? String($0) : "" } ?? ""; return [(String(c.dropLast(unit.count)), unit)] }
        var all: [BigNumber] = []
        if f.minutes > 0 { all.append(BigNumber([f.minutes < 60 ? ("\(f.minutes)", "m") : (ActivityFmt.int(Int((Double(f.minutes) / 60).rounded())), "h")], "with Claude", tip: "Every five minutes in which you or Claude did something, on \(ActivityStory.count(f.days, "day"))")) }
        if f.sessions > 0 { all.append(BigNumber(compact(f.sessions), f.sessions == 1 ? "session" : "sessions")) }
        if f.prompts > 0 { all.append(BigNumber(compact(f.prompts), f.prompts == 1 ? "message from you" : "messages from you", tip: "\(ActivityFmt.int(f.messages)) with Claude’s")) }
        if f.added > 0 { all.append(BigNumber(compact(f.added), "lines written", tip: "\(ActivityFmt.int(f.added)) added, \(ActivityFmt.int(f.removed)) taken out")) }
        if f.total > 0 { all.append(BigNumber(compact(f.total), "tokens", tip: "\(ActivityFmt.int(f.total)), most of them read again from the cache")) }
        if f.cost > 0 { all.append(BigNumber([(ActivityHead.money(f.cost), "")], "at API prices", tip: ActivityHead.price(f, today: today) + " " + ActivityHead.rather)) }
        all.forEach(numbers.addSubview)
    }

    private func fillFoot(_ f: ActivityFacts) {
        choice.title = measure.name
        needsLayout = true     // another word, another width
        let isDay = day != nil
        choice.isHidden = isDay
        for v in [dayBack, dayName, daySum] as [NSView] { v.isHidden = !isDay }
        bars.isHidden = isDay
        dayList?.isHidden = !isDay
        let legend = ActivityLegend(people), b = f.bars
        legendView.legend = legend
        legendView.used = Set(b.bars.flatMap { legend.stack($0.day, measure).map(\.ink) })
        legendView.isHidden = isDay || legendView.used.count < 2
        bars.show(b, legend, measure)
    }

    // MARK: The parts

    private var builtOf: ActivityFacts?
    private func fillParts(_ f: ActivityFacts, keep: Bool) {
        if !keep { opened = [] }
        builtOf = f
        pages.values.forEach { $0.removeFromSuperview() }
        pages = [:]
    }
    /// The part one looks at is made, the others are out of sight.
    private func showPart() {
        guard let f = facts else { return }
        if part != .overview, pages[part] == nil {
            let v = make(part, f)
            page.addSubview(v)
            pages[part] = v
        }
        overview.isHidden = part != .overview
        for (p, v) in pages { v.isHidden = p != part }
        if tabs.selectedIndex != part.rawValue { tabs.selectedIndex = part.rawValue }
    }
    func show(_ p: Part) {
        guard p != part, history != nil else { return }
        let dx = p.rawValue > part.rawValue ? DT.Space.s6 : -DT.Space.s6
        part = p
        DayTip.hide()
        showPart()
        needsLayout = true
        layoutSubtreeIfNeeded()
        page.scroll(.zero)
        let v: NSView = pages[p] ?? overview
        MMotion.appear(v, duration: DT.Motion.slide)
        MMotion.arriveFrom(v, dx: dx, duration: DT.Motion.slide)
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    private func make(_ part: Part, _ f: ActivityFacts) -> PartPage {
        func rows(_ id: String, _ v: [NSView], few: Int = 9, columns: [PartRow.Cell] = [], note: String? = nil) -> RowList {
            let l = RowList(v, few: few, columns: columns, note: note, open: opened.contains(id))
            l.onGrow = { [weak self, weak l] in if l?.open == true { self?.opened.insert(id) } else { self?.opened.remove(id) }; self?.grown() }
            return l
        }
        typealias Cell = PartRow.Cell
        // the same three columns everywhere: what it is about, the tokens, and what they would cost
        func heads(_ first: String) -> [Cell] { [.init(text: first, width: 68), .init(text: "Tokens", width: 52), .init(text: "At API prices", width: 78)] }
        func cells(_ first: String, _ tokens: Int, _ price: String, strong: Int = 0) -> [Cell] {
            [.init(text: first, width: 68, strong: strong == 0), .init(text: tokens > 0 ? Fmt.compact(tokens) : "", width: 52, strong: strong == 1), .init(text: price, width: 78)]
        }
        switch part {
        case .overview: return PartPage([])
        case .projects:
            func list(_ all: [ActivityPart], accounts: Bool) -> [NSView] {
                let most = max(1, all.map(\.minutes).max() ?? 0)
                return all.map { p in
                    let id = p.name, who = accounts ? person(id) : nil
                    let mark: NSView? = accounts ? who.map { CrestView($0.crest, size: 20) } : id.isEmpty ? nil : MProjectMark(ProjectFaces.shared.drawing(for: id))
                    let can = accounts ? who != nil : !id.isEmpty, says = [p.minutes > 0 ? MonthStory.hours(p.minutes) : nil, p.sessions > 0 ? MonthStory.sessions(p.sessions) : nil, p.total > 0 ? Fmt.compact(p.total) + " tokens" : nil].compactMap { $0 }.joined(separator: ", ")
                    return PartRow(accounts ? who?.name ?? SessionStore.projectName(id) : called(id), part: CGFloat(p.minutes) / CGFloat(most), mark: mark, indent: true,
                                   cells: cells(p.minutes > 0 ? MonthStory.hours(p.minutes) : "", p.total, p.cost > 0 ? ActivityHead.money(p.cost) : ""),
                                   tip: says + ". " + (can ? accounts ? "Show only this account" : "Show only this project" : accounts ? "No longer on this Mac" : "Days only a total is left of"), spoken: says,
                                   onClick: can ? { [weak self] in self?.narrow { if accounts { $0.accountId = id } else { $0.projectPath = id } } } : nil)
                }
            }
            let ran = ActivitySection(.init(title: "Last sessions", line: f.recent.isEmpty ? "None is known from then." : "A click opens one again."), rows("ran", f.recent.map { sessionLine($0, opens: true, dated: true) }))
            if let root = scope.projectPath.map({ $0 + "/" }) {
                let most = max(1, f.files.first?.edits ?? 0)
                return PartPage([ActivitySection(.files(f), rows("files", f.files.map { x in
                    let path = x.path.hasPrefix(root) ? String(x.path.dropFirst(root.count)) : (x.path as NSString).abbreviatingWithTildeInPath
                    return PartRow((path as NSString).lastPathComponent, part: CGFloat(x.edits) / CGFloat(most), cells: [.init(text: ActivityFmt.int(x.edits), width: 68, strong: true), .init(text: "+" + ActivityFmt.int(x.added), width: 60), .init(text: "−" + ActivityFmt.int(x.removed), width: 80)], tip: path)
                }, columns: [.init(text: "Edits", width: 68), .init(text: "Added", width: 60), .init(text: "Taken out", width: 80)]))], [ran])
            }
            ProjectFaces.shared.ensure(f.projects.map(\.name).filter { !$0.isEmpty })
            let mine = ActivitySection(.projects(f), rows("projects", list(f.projects, accounts: false), columns: heads("Time")))
            guard scope.accountId == nil, f.accounts.count > 1 else { return PartPage([mine], [ran]) }
            // what is left of the column shows what ran last
            let who = ActivitySection(.accounts(f), rows("accounts", list(f.accounts, accounts: true), columns: heads("Time"))), few = 6 - f.accounts.count
            return PartPage([mine], few < 2 || f.recent.isEmpty ? [who] : [who, ActivitySection(.init(title: "Last sessions"), rows("ran", f.recent.map { sessionLine($0, opens: true, dated: true) }, few: few))])
        case .models:
            let most = max(1, f.models.first?.total ?? 0), narrows = scope.model == nil && f.models.count > 1
            var models: [NSView] = f.models.map { m in
                let known = ActivityPrices.price(m.name) != nil, id = m.name
                return PartRow(ActivityFmt.model(id), part: CGFloat(m.total) / CGFloat(most), cells: cells(Fmt.compact(m.tokens.output), m.total, known ? ActivityHead.money(m.cost) : "not known", strong: 1),
                               tip: narrows ? "Show only this model" : nil, spoken: "\(Fmt.compact(m.total)) tokens, \(Fmt.compact(m.tokens.output)) of them written by Claude, " + (known ? "about \(ActivityHead.money(m.cost)) at API prices" : "its price isn’t known here"),
                               onClick: narrows ? { [weak self] in self?.narrow { $0.model = id } } : nil)
            }
            let t = f.tokens, c = f.costs, all = max(1, f.total), top = max(1, t.input, t.output, t.cacheRead, t.cacheWrite, f.unsplit)
            func share(_ n: Int) -> String { let p = Double(n) / Double(all) * 100; return n == 0 ? "" : p < 0.05 ? "< 0.1%" : p < 9.95 ? String(format: "%.1f%%", p) : "\(min(n < all ? 99 : 100, Int(p.rounded())))%" }
            func kind(_ name: String, _ tip: String, _ n: Int, _ v: Double?) -> PartRow { PartRow(name, part: CGFloat(n) / CGFloat(top), cells: cells(share(n), n, v.map { f.cost > 0 ? ActivityHead.money($0) : "" } ?? "", strong: 1), tip: tip) }
            var kinds: [NSView] = [kind("Read from cache", "What Claude had read before; it costs least", t.cacheRead, c.read), kind("Saved to cache", "Kept for the next answer, so that it needn’t be read anew", t.cacheWrite, c.write),
                                   kind("Written by Claude", "Answers, code and thinking", t.output, c.output), kind("New input", "Read for the first time and not kept", t.input, c.input)]
            if f.unsplit > 0 { kinds.append(kind("Older, not split", "From days only a total is left of", f.unsplit, nil)) }
            let sum = { () -> NSView in PartRow("All", part: 0, sum: true, cells: cells("", f.total, f.cost > 0 ? ActivityHead.money(f.cost) : "")) }
            if f.models.count > 1 { models.append(sum()) }
            kinds.append(sum())
            return PartPage([ActivitySection(.models(f), rows("models", models, few: 12, columns: heads("Written")))],
                            [ActivitySection(.tokens(f), rows("kinds", kinds, few: 9, columns: heads("Share"), note: ActivityHead.price(f, today: today)))])
        case .tools:
            func counts(_ all: [(name: String, n: Int, tip: String?)]) -> [NSView] {
                let most = max(1, all.first?.n ?? 0)
                return all.map { PartRow($0.name, part: CGFloat($0.n) / CGFloat(most), cells: [.init(text: ActivityFmt.int($0.n), width: 68, strong: true)], tip: $0.tip) }
            }
            let extra = f.counted.map { (name: ActivityName.plugin($0.name), n: $0.value, tip: Optional("Counted by Claude Code itself")) }
            let skills = (f.skills + f.plugins.filter { p in !f.skills.contains { $0.name == p.name } }).sorted { $0.value > $1.value }.map { (name: ActivityName.skill($0.name), n: $0.value, tip: Optional<String>.none) } + extra
            var right: [ActivitySection] = []
            if !skills.isEmpty { right.append(ActivitySection(.init(title: "Skills and plugins"), rows("skills", counts(skills), few: f.servers.isEmpty ? 9 : 4))) }
            if !f.servers.isEmpty { right.append(ActivitySection(.init(title: "Servers"), rows("servers", counts(f.servers.map { (ActivityName.server($0.name), $0.value, nil) }), few: skills.isEmpty ? 9 : 4))) }
            return PartPage([ActivitySection(.tools(f), rows("tools", counts(f.tools.map { ($0.name, $0.value, nil) })))], right)
        case .hours:
            guard !f.clock.isEmpty else { return PartPage([ActivitySection(.init(title: "Time of day", line: "No times are known from then."), rows("none", []))]) }
            let hill = HoursView(ActivityClock.hours(f)), week = WeekBars(ActivityClock.week(f))
            week.onPoint = { [weak hill] d in hill?.show(ActivityClock.hours(f, weekday: d), weekday: d) }
            let r = records(f)
            return PartPage([ActivitySection(.day(f), hill)], [ActivitySection(.week(f), week)], foot: r.isEmpty || f.days < 3 ? [] : [ActivitySection(.init(title: "Records"), RecordBoard(r))])
        }
    }

    private func records(_ f: ActivityFacts) -> [RecordItem] {
        var out: [RecordItem] = []
        func hours(_ m: Int) -> [(String, String)] { (m >= 60 ? [("\(m / 60)", "h")] : []) + (m % 60 > 0 || m < 60 ? [("\(m % 60)", "m")] : []) }
        func on(_ d: String) -> String { ActivityStory.date(d, today) }
        func go(_ d: String) -> () -> Void { { [weak self] in self?.open(day: d) } }
        if let b = f.busiest { out.append(RecordItem(hours(b.value), "in one day", when: on(b.day), onClick: go(b.day))) }
        if let s = f.stretch, s.minutes >= 10 { out.append(RecordItem(hours(s.minutes), "without a break", tip: "No quarter of an hour in it without you or Claude at work", when: "\(on(s.day)), from \(ActivityClock.moment(s.at))", onClick: go(s.day))) }
        if let r = f.run { out.append(RecordItem([("\(r.days)", "")], r.days == 1 ? "day in a row" : "days in a row", when: r.days == 1 ? on(r.from) : r.to == today ? "since \(on(r.from))" : "\(on(r.from)) to \(on(r.to))", onClick: go(r.to))) }
        if f.days > 0 { out.append(RecordItem(hours(f.minutes / f.days), "on an average day", when: "of \(ActivityStory.count(f.days, "day")) with Claude", onClick: nil)) }
        return out
    }

    private func sessionLine(_ s: ActivitySession, opens: Bool, dated: Bool = false) -> SessionLine {
        let p = person(s.account), r = SessionLine(s, project: scope.projectPath == nil ? called(s.project) : "", crest: p?.crest, account: p?.name, dated: dated ? today : nil)
        r.isEnabled = opens && p != nil
        r.disabledReason = p == nil ? "Its account is no longer on this Mac" : "Claude no longer has this conversation"
        r.onClick = { [weak self] in self?.source.open?(s) }
        return r
    }

    /// A list got longer or shorter.
    private func grown() { needsLayout = true; layoutSubtreeIfNeeded() }

    // MARK: Moving about

    /// What a stretch is called, in its button and on the arrow that goes there.
    private func name(_ p: ActivityPeriod) -> String {
        switch p {
        case .all: return "All time"
        case .year(let y): return "\(y)"
        case .month(let m): return p == period || m.year != thisMonth.year ? "\(m.name) \(m.year)" : m.name
        case .last(let n, back: let back):
            let d = p.days(today: today)
            // a year of days: its days are in the squares, the button has room for its months
            if back > 0, n == 365, let a = d.from.flatMap({ MonthRef($0) }), let b = d.to.flatMap({ MonthRef($0) }) { return "\(a.short) \(a.year) to \(b.short) \(b.year)" }
            return back == 0 ? ActivityPeriod.lastName(n) : ActivityPeriod.dates(d.from ?? today, d.to ?? today, today: today)
        }
    }
    /// The month or year next to this one, or as many days before or after these, if there is anything.
    private func beside(_ n: Int) -> ActivityPeriod? {
        switch period {
        case .month(let m): let to = m.moved(n); return to >= firstMonth && to <= thisMonth ? .month(to) : nil
        case .year(let y): return y + n >= firstMonth.year && y + n <= thisMonth.year ? .year(y + n) : nil
        case .last(let days, back: let back):
            let to = ActivityPeriod.last(days, back: back - n)
            return back - n < 0 ? nil : (to.days(today: today).to ?? today) >= history?.first ?? today ? to : nil
        case .all: return nil
        }
    }
    func go(_ p: ActivityPeriod) {
        var to = p
        if case .month(let m) = p { to = .month(min(max(m, firstMonth), thisMonth)) }
        DayTip.hide()
        guard to != period else { if day != nil { closeDay() }; return }
        var dx: CGFloat = 0
        switch (period, to) {
        case (.month(let a), .month(let b)): dx = b > a ? DT.Space.s6 : -DT.Space.s6
        case (.year(let a), .year(let b)): dx = b > a ? DT.Space.s6 : -DT.Space.s6
        case (.last(let n, back: let a), .last(let m, back: let b)) where n == m: dx = b < a ? DT.Space.s6 : -DT.Space.s6
        default: break
        }
        period = to
        day = nil
        if let k = Self.kept[key], let f = k.facts[to], k.version == source.version() { reading = k.reading; facts = f; factsOf = stand; render(from: dx) } else { load(from: dx) }
    }
    func turn(_ n: Int) { if let to = beside(n) { go(to) } }

    func count(_ m: ActivityMeasure) {
        guard m != measure else { return }
        measure = m
        guard let h = history, let f = facts, factsOf == stand else { return }
        MMotion.crossfade(year, duration: DT.Motion.slide)
        let range: (from: String?, to: String?) = { if case .last = period { return self.period.days(today: self.today) }; return (nil, nil) }()
        year.show(h.days, year: shownYear, month: { if case .month(let m) = period { return m.month }; return 0 }(), chosen: { if case .year = period { return true }; return false }(), range: range, measure: m, open: day, first: h.first, today: today)
        MMotion.crossfade(bars, duration: DT.Motion.slide)
        fillFoot(f)
    }

    private func narrow(_ change: (inout ActivityFilter) -> Void) {
        var s = scope
        change(&s)
        scope = s
        takeKeyboard()
    }

    /// What ran that day, in the place of the bars.
    func open(day d: String, again: Bool = false) {
        guard let h = history, let info = h.days[d], let m = MonthRef(d) else { return }
        if !again {
            // a day of another year brings its month, or its square couldn't be seen
            if m.year != shownYear { go(.month(m)) }
            day = d
            setDay([])
            if part != .overview { show(.overview) }
        }
        dayName.text = MonthStory.long(d) + (m.year == thisMonth.year ? "" : " \(m.year)")
        daySum.text = DayWords.full(info)
        let f = scope, read = source.day
        Self.queue.async { [weak self] in
            let list = read(d, f)
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, self.day == d { self.fill(day: list) } } }
        }
        guard !again, factsOf == stand else { return }
        MMotion.crossfade(foot, duration: DT.Motion.slide)
        render()
    }
    private func fill(day list: [(session: ActivitySession, opens: Bool)]) {
        ProjectFaces.shared.ensure(Set(list.map(\.session.project)).filter { !$0.isEmpty }.sorted())
        setDay(list.isEmpty ? [Remark("Claude Code kept the count of this day and not its sessions.")] : list.map { sessionLine($0.session, opens: $0.opens) })
    }
    private func setDay(_ v: [NSView]) {
        let open = dayList?.open ?? false
        dayList?.removeFromSuperview()
        let l = RowList(v, few: 60, open: open)
        l.onGrow = { [weak self] in self?.grown() }
        l.isHidden = day == nil
        foot.addSubview(l)
        dayList = l
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func closeDay() {
        guard day != nil else { return }
        day = nil
        MMotion.crossfade(foot, duration: DT.Motion.slide)
        render()
        takeKeyboard()
    }

    private func pickPeriod() {
        func row(_ t: String, _ p: ActivityPeriod) -> MMenu.Item { .row(MMenuRow(t, checked: p == period) { [weak self] in self?.go(p) }) }
        var items = [row("All time", .all), .separator] + ActivityPeriod.lasts.map { row(ActivityPeriod.lastName($0), .last($0)) } + [.separator, row("This month", .month(thisMonth))]
        items += (firstMonth.year...thisMonth.year).reversed().map { row("\($0)", .year($0)) }
        MMenu(items).present(from: when, alignTrailing: true)
    }

    private func pickMeasure() {
        MMenu([.header("Squares and bars count")] + ActivityMeasure.allCases.map { m in .row(MMenuRow(m.name, checked: m == measure) { [weak self] in self?.count(m) }) }).present(from: choice)
    }

    private func pickScope() {
        var items: [MMenu.Item] = [.row(MMenuRow("Everything", checked: isAll) { [weak self] in self?.narrow { $0 = ActivityFilter() } })]
        // One of each may be chosen together; the one that is lets go again.
        func row(_ name: String, _ mark: NSView?, _ k: WritableKeyPath<ActivityFilter, String?>, _ v: String) -> MMenu.Item {
            let on = scope[keyPath: k] == v, r = MMenuRow(name, checked: on) { [weak self] in self?.narrow { $0[keyPath: k] = on ? nil : v } }
            if let mark { r.leading = .view(mark) }
            return .row(r)
        }
        if people.count > 1 {
            items.append(.header("Accounts"))
            items += people.map { row($0.name, CrestView($0.crest, size: 16), \.accountId, $0.id) }
        }
        // The ones that took most; every other is in the list on the page.
        var top = Array(projects.prefix(8))
        if let p = scope.projectPath, !top.contains(p) { top.append(p) }
        if !top.isEmpty {
            items.append(.header("Projects"))
            ProjectFaces.shared.ensure(top)
            items += top.map { row(called($0), MProjectMark(ProjectFaces.shared.drawing(for: $0), size: .line), \.projectPath, $0) }
        }
        if models.count > 1 {
            items.append(.header("Models"))
            items += models.prefix(6).map { row(ActivityFmt.model($0), nil, \.model, $0) }
        }
        MMenu(items).present(from: who, alignTrailing: true)
    }

    // MARK: The keyboard

    override var acceptsFirstResponder: Bool { true }
    private var follows: NSKeyValueObservation?
    /// Whatever Tab goes to on a long page comes into sight.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        follows = window?.observe(\.firstResponder) { [weak self] w, _ in
            MainActor.assumeIsolated {
                guard let self, KeyboardNav.active, let v = w.firstResponder as? NSView, v !== self, v.isDescendant(of: self.page) else { return }
                let r = v.convert(v.bounds, to: self.page), seen = self.scroll.contentView.bounds
                guard r.minY < seen.minY || r.maxY > seen.maxY else { return }
                self.page.scrollToVisible(r.insetBy(dx: 0, dy: -DT.Space.s24))
                self.scroll.reflectScrolledClipView(self.scroll.contentView)
            }
        }
    }
    private func takeKeyboard() {
        (MFocus.overlayHost(of: self) as? MSheet)?.onEscape = { [weak self] in
            guard let self, self.day != nil else { return false }
            self.closeDay()
            return true
        }
        if let w = window, !((w.firstResponder as? NSView)?.isDescendant(of: self) == true && w.firstResponder !== self) || day == nil { window?.makeFirstResponder(self) }
    }
    /// ← → go to the month, year or so many days beside this one, 1 to 5 to a part; the others go along the page.
    override func keyDown(with e: NSEvent) {
        let high = scroll.contentView.bounds.height
        switch e.specialKey {
        case .leftArrow? where history != nil: turn(-1)
        case .rightArrow? where history != nil: turn(1)
        case .downArrow?: roll(by: 80)
        case .upArrow?: roll(by: -80)
        case .pageDown?: roll(by: high - 80)
        case .pageUp?: roll(by: 80 - high)
        case .home?: roll(by: -.greatestFiniteMagnitude)
        case .end?: roll(by: .greatestFiniteMagnitude)
        default:
            if let n = e.charactersIgnoringModifiers.flatMap({ Int($0) }), e.modifierFlags.intersection([.command, .control, .option]).isEmpty, let p = Part(rawValue: n - 1) { show(p); return }
            if e.charactersIgnoringModifiers == " " { roll(by: e.modifierFlags.contains(.shift) ? 80 - high : high - 80) } else { super.keyDown(with: e) }
        }
    }
    private func roll(by d: CGFloat) {
        let c = scroll.contentView, to = max(0, min(max(0, page.frame.height - c.bounds.height), c.bounds.minY + d))
        guard to != c.bounds.minY else { return }
        page.scroll(NSPoint(x: 0, y: to))
        scroll.reflectScrolledClipView(c)
    }

    // MARK: Layout

    private var windowHeight: CGFloat { window?.contentView?.bounds.height ?? 900 }

    /// The sentence and its numbers from `y` down, `width` wide; where they end.
    private func top(_ x: CGFloat, _ from: CGFloat, _ width: CGFloat, picks: CGFloat, gap: CGFloat) -> CGFloat {
        let s = DT.Space.self
        var y = from
        let t = title.size(within: width - picks), l = line.size(within: width)
        words.frame = NSRect(x: x, y: y, width: width, height: t.height + s.s2 + l.height)
        title.frame = NSRect(x: 0, y: 0, width: width - picks, height: t.height)
        line.frame = NSRect(x: 0, y: t.height + s.s2, width: width, height: l.height)
        y = words.frame.maxY
        guard !numbers.isHidden, !numbers.subviews.isEmpty else { return y }
        y += gap
        let all = numbers.subviews, wide = all.map(\.intrinsicContentSize.width), one = wide.reduce(0, +) + CGFloat(all.count - 1) * s.s24 <= width
        // spread over the whole width, the first begins where everything begins; or three under three
        let n = one ? all.count : 3, step = one ? (width - wide[all.count - 1]) / CGFloat(max(1, all.count - 1)) : (width / 3).rounded(.down)
        let even = min(step, 168), close = one && wide.dropLast().contains { $0 + s.s12 > even }, air = (width - wide.reduce(0, +)) / CGFloat(max(1, n - 1))
        for (i, v) in all.enumerated() { v.frame = NSRect(x: (close ? wide[..<i].reduce(0, +) + CGFloat(i) * air : CGFloat(i % n) * even).rounded(), y: CGFloat(i / n) * (BigNumber.height + s.s4), width: wide[i], height: BigNumber.height) }
        numbers.frame = NSRect(x: x, y: y, width: width, height: CGFloat((all.count + n - 1) / n) * (BigNumber.height + s.s4) - s.s4)
        return numbers.frame.maxY
    }
    /// The choices, from the right end of a line; how much room they take.
    @discardableResult private func pick(right: CGFloat, y: CGFloat) -> CGFloat {
        let all: [NSView] = [who, when, back, next].filter { !$0.isHidden }
        // what one sees ends at the edge, not the ground around it: an arrow's drawing, or the last choice's own
        var x = right + (next.isHidden ? DT.Space.s8 : (next.intrinsicContentSize.width - next.iconSize) / 2)
        for v in all.reversed() { let z = v.intrinsicContentSize; x -= z.width; v.frame = NSRect(x: x, y: y + ((34 - z.height) / 2).rounded(), width: z.width, height: z.height); x -= DT.Space.s4 }
        return all.isEmpty ? 0 : right - x + DT.Space.s12
    }
    /// The year and its days (or one of them), as high as `room` when that is enough.
    private func placeOverview(_ x: CGFloat, _ y: CGFloat, _ inner: CGFloat, room: CGFloat) -> CGFloat {
        let s = DT.Space.self, g = YearGrid.height(inner), head = DT.Size.control
        year.frame = NSRect(x: 0, y: 0, width: inner, height: g)
        guard !foot.isHidden else { overview.frame = NSRect(x: x, y: y, width: inner, height: g); return y + g }
        let mode = choice.intrinsicContentSize, from = g + s.s8, list = day == nil ? nil : dayList
        let body = max(110, min(200, room - from - head - s.s8)), low = list.map { max($0.height(for: inner), 60) } ?? body
        foot.frame = NSRect(x: 0, y: from, width: inner, height: head + s.s8 + low)
        choice.frame = NSRect(x: -s.s8, y: ((head - mode.height) / 2).rounded(), width: mode.width, height: mode.height)
        legendView.frame = NSRect(x: mode.width + s.s16, y: 0, width: max(0, inner - mode.width - s.s16), height: head)
        let b = dayBack.intrinsicContentSize
        dayBack.frame = NSRect(x: -s.s4, y: ((head - b.height) / 2).rounded(), width: b.width, height: b.height)
        dayName.frame = NSRect(x: b.width, y: (head - 18) / 2, width: inner / 2, height: 18)
        daySum.frame = NSRect(x: inner / 2, y: (head - 16) / 2, width: inner / 2, height: 16)
        bars.frame = NSRect(x: 0, y: head + s.s8, width: inner, height: body)
        list?.frame = NSRect(x: 0, y: head + s.s8, width: inner, height: low)
        overview.frame = NSRect(x: x, y: y, width: inner, height: foot.frame.maxY)
        return overview.frame.maxY
    }

    /// One height for every part, or the window behind would move with every click. Without a history, only what there is.
    func fittingHeight(_ most: CGFloat) -> CGFloat {
        guard history == nil, reading != nil else { return min(most, Self.most) }
        let w = (frame.width > 0 ? frame.width : Self.width) - UsagePaper.pad * 2
        return min(most, UsagePaper.bar + 66 + DT.Space.s24 + (reading == .failed ? DT.Size.control : YearGrid.height(w)) + UsagePaper.pad)
    }

    override func layout() {
        super.layout()
        let b = DT.Size.iconButton, s = DT.Space.self, w = bounds.width, h = bounds.height
        close.frame = NSRect(x: w - b - s.s8, y: s.s8, width: b, height: b)
        save.frame = NSRect(x: w - b * 2 - s.s12, y: s.s8, width: b, height: b)
        let narrow = w < 640, pad = narrow ? s.s24 : UsagePaper.pad, low = h < 560, tight = windowHeight <= 800
        bar.frame = NSRect(x: 0, y: (UsagePaper.bar - 18) / 2, width: w, height: 18)
        let inner = w - pad * 2
        var y = UsagePaper.bar + (tight ? 0 : s.s4)
        let picks = pick(right: w - pad, y: y)
        y = top(pad, y, inner, picks: picks, gap: tight ? s.s8 : s.s12)
        if let retry { let z = retry.intrinsicContentSize; retry.frame = NSRect(x: pad, y: y + s.s16, width: z.width, height: z.height) }
        if !tabs.isHidden { y += low ? s.s8 : s.s16; let z = tabs.intrinsicContentSize; tabs.frame = NSRect(x: pad, y: y, width: z.width, height: z.height); y = tabs.frame.maxY }
        y += low ? s.s8 : s.s16
        edge.frame = NSRect(x: 0, y: y, width: w, height: s.hairline)
        scroll.frame = NSRect(x: 0, y: y, width: w, height: max(0, h - y))
        let room = scroll.frame.height - pad
        var end: CGFloat = 0
        if part == .overview { end = placeOverview(pad, 0, inner, room: room) } else if let v = pages[part] { end = v.arrange(inner, place: true); v.frame = NSRect(x: pad, y: 0, width: inner, height: end) }
        page.frame = NSRect(x: 0, y: 0, width: scroll.frame.width, height: max(end > room + s.s8 ? end + pad : 0, scroll.frame.height))
    }

    /// What is on the page now as a picture.
    func painting() -> Data? {
        guard let h = history, let f = facts, let s = story else { return nil }
        let all = numbers.subviews.compactMap { $0 as? BigNumber }.filter { $0.word != "today" }
        let days = ActivityStory.count(f.days, "day"), on: String
        switch period {
        case .all: on = "\(days) with Claude since \(ActivityStory.date(h.first ?? today, today))"
        case .last(let n, back: let back): on = back == 0 ? "\(f.days) of the last \(n) days" : "\(days) from \(when.title)"
        default: on = "\(days) in \(when.title)"
        }
        return ActivityPicture.make(title: isAll ? s.title : "\(called) and Claude", line: on, numbers: all.map(\.parts), words: all.map(\.word), history: h, year: shownYear,
                                    month: { if case .month(let m) = period { return m.month }; return 0 }(), chosen: false, measure: measure, today: today, dark: DT.isDark(effectiveAppearance))
    }
    private func savePicture() {
        guard let w = window, let data = painting() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(when.title) with Claude.png"
        panel.allowedContentTypes = [.png]
        panel.beginSheetModal(for: w) { r in
            MainActor.assumeIsolated {
                guard r == .OK, let url = panel.url else { return }
                do { try data.write(to: url); NSWorkspace.shared.activateFileViewerSelecting([url]) } catch { Toasts.failed("The picture wasn’t saved", error.localizedDescription) }
            }
        }
    }

    #if DEBUG
    /// The whole page in one picture, also what is scrolled out of sight.
    func picture() -> Data {
        guard let doc = scroll.documentView, let r = doc.bitmapImageRepForCachingDisplay(in: doc.bounds) else { return Data() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
            DT.pop.setFill(); doc.bounds.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        doc.cacheDisplay(in: doc.bounds, to: r)
        return r.representation(using: .png, properties: [:]) ?? Data()
    }
    #endif

    /// One line in place of a list.
    private final class Remark: NSView {
        let text: String
        init(_ t: String) { text = t; super.init(frame: .zero); setAccessibilityElement(true); setAccessibilityRole(.staticText); setAccessibilityLabel(t) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { MDraw.words(text, in: bounds.insetBy(dx: PartRow.side, dy: 0), font: DT.font(.body), color: DT.ink3) }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}

/// A session of a day: whose it was, its name, its project, and from when to when.
@MainActor
final class SessionLine: MRow {
    /// `dated`: today, for a list of several days: it says the day in place of the hours.
    init(_ s: ActivitySession, project: String, crest: String?, account: String?, dated: String? = nil) {
        let name = [s.title, s.firstPrompt].compactMap { $0 }.first { !$0.isEmpty } ?? "Session without a name"
        super.init(name, leading: crest.map { .view(CrestView($0, size: 20)) } ?? .none)
        hasSlot = true
        style = .tall
        isFocusable = true
        let from = UsageLine.time(s.start), to = UsageLine.time(s.end), when = dated.map { today in let d = ActivityIndex.dayString(s.end); return ActivityIndex.date(ofDay: d)?.formatted(d.prefix(4) == today.prefix(4) ? .dateTime.day().month(.abbreviated) : .dateTime.month(.abbreviated).year()) ?? d } ?? (from == to ? from : "\(from) to \(to)")
        // in half a sheet the name has most of the room
        accessories = dated == nil ? [Fixed(project, 160), Fixed(when, 136)] : (project.isEmpty ? [] : [Fixed(project, 84)]) + [Fixed(when, 60)]
        accessoryInset = DT.Space.s8
        toolTip = [account.map { "On \($0)" }, s.tokens > 0 ? Fmt.compact(s.tokens) + " tokens" : nil].compactMap { $0 }.joined(separator: ", ")
        accessibilityText = [name, project, account, when].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Grey words that end where the ones above them do.
    private final class Fixed: NSView {
        let text: String, width: CGFloat
        init(_ t: String, _ w: CGFloat) { text = t; width = w; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: width, height: 16) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) { MDraw.words(text, in: bounds, font: DT.tabular(.footnote), color: DT.ink3, align: .right, overflow: .dots) }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}
