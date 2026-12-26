import AppKit

// The drawings of Activity (new look): the year in squares, a month in bars, its numbers, shares, and the little card that
// says what a day was. The page that holds them is ActivitySheet.swift.

/// Whose time a bar shows: three inks and a hatch, in the order of the accounts.
@MainActor enum ActivityInk {
    nonisolated static let count = 4
    /// Halfway between the second ink and the one for decoration.
    private static let middle = NSColor(name: nil) { ap in
        var a = NSColor.clear, b = a
        ap.performAsCurrentDrawingAppearance { a = DT.ink2.usingColorSpace(.sRGB) ?? DT.ink2; b = DT.ink4.usingColorSpace(.sRGB) ?? DT.ink4 }
        return a.blended(withFraction: 0.5, of: b) ?? a
    }
    static func fill(_ i: Int, _ r: NSRect) {
        guard r.width > 0, r.height > 0 else { return }
        guard i >= 3 else { [DT.ink2, middle, DT.ink4][max(0, i)].setFill(); r.fill(); return }
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.saveGState()
        c.clip(to: r)
        // lines falling to the left, everywhere in step so that bars side by side match
        DT.ink3.setStroke()
        c.setLineWidth(1.25)
        let step: CGFloat = 5
        var x = ((r.minX - r.height) / step).rounded(.down) * step
        while x < r.maxX + r.height {
            c.move(to: CGPoint(x: x, y: r.maxY)); c.addLine(to: CGPoint(x: x + r.height, y: r.minY))
            x += step
        }
        c.strokePath()
        c.restoreGState()
    }
}

struct ActivityPerson: Equatable, Identifiable { var id: String, name: String, crest: String }

/// How accounts share the inks: all of them up to four, else three by name and the rest together.
struct ActivityLegend: Equatable {
    var named: [ActivityPerson], rest: [ActivityPerson], others = false
    init(_ people: [ActivityPerson]) {
        named = people.count > ActivityInk.count ? Array(people.prefix(3)) : people
        rest = Array(people.dropFirst(named.count))
    }
    /// How much per ink, and what is left over (accounts that are gone) with the rest.
    func stack(_ d: ActivityHistory.Day, _ m: ActivityMeasure = .time) -> [(ink: Int, amount: Int)] {
        let by = m.by(d)
        var out = named.enumerated().map { ($0.offset, by[$0.element.id] ?? 0) }
        let known = Set(named.map(\.id)), more = by.filter { !known.contains($0.key) }.reduce(0) { $0 + $1.value }
        // nobody here has a name for it: then there is nothing to tell apart
        if more > 0 { out.append((named.isEmpty ? 0 : 3, more)) }
        return out.filter { $0.1 > 0 }
    }
}

// MARK: - The little card

/// What a day was, over its square or bar. One for the window, over everything, and it takes no clicks.
@MainActor
final class DayTip: NSView, MStacked {
    struct Row { var ink: Int, name: String, value: String }
    var level: OverlayLevel { .tip }
    private static var one: DayTip?
    private let back = MGround(PaperSkin(fill: .pop, radius: DT.Radius.control, hair: .floating, drop: true, light: true))
    private let face = Face()

    static func show(_ title: String, _ line: String, _ rows: [Row] = [], over r: NSRect, of v: NSView) {
        guard let root = v.window?.contentView else { return }
        let t = one ?? DayTip()
        one = t
        t.face.title = title; t.face.line = line; t.face.rows = rows
        let s = t.face.fit, at = root.convert(r, from: v), flip = root.isFlipped
        let x = max(8, min(at.midX - s.width / 2, root.bounds.width - s.width - 8)).rounded()
        // over it, under it where there is no room
        var y = flip ? at.minY - s.height - 7 : at.maxY + 7
        if flip ? y < 6 : y + s.height > root.bounds.height - 6 { y = flip ? at.maxY + 7 : at.minY - s.height - 7 }
        let new = t.superview !== root
        if new { root.stack(t) }
        t.frame = NSRect(x: x, y: y.rounded(), width: s.width, height: s.height)
        t.back.put(on: t.bounds)
        t.face.frame = t.bounds
        t.face.needsDisplay = true
        if new { MMotion.appear(t, duration: DT.Motion.fast) }
    }
    static func hide() { one?.removeFromSuperview(); one = nil }

    private init() {
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(back)
        addSubview(face)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private final class Face: NSView {
        var title = "", line = "", rows: [Row] = []
        override var isFlipped: Bool { true }
        private var f: NSFont { DT.tabular(.footnote) }
        private static let mark: CGFloat = 9
        var fit: NSSize {
            var w = max(MType.width(title, f), MType.width(line, f))
            for r in rows { w = max(w, 128, Self.mark + DT.Space.s6 + MType.width(r.name, f) + DT.Space.s16 + MType.width(r.value, f)) }
            return NSSize(width: min(320, w + 1) + DT.Space.s12 * 2, height: 16 * CGFloat(2 + rows.count) + DT.Space.s8 * 2)
        }
        override func draw(_ dirtyRect: NSRect) {
            let x = DT.Space.s12, w = bounds.width - x * 2
            var y = DT.Space.s8
            MDraw.words(title, in: NSRect(x: x, y: y, width: w, height: 16), font: f, color: DT.ink3); y += 16
            MDraw.words(line, in: NSRect(x: x, y: y, width: w, height: 16), font: f, color: DT.ink); y += 16
            for r in rows {
                ActivityInk.fill(r.ink, NSRect(x: x, y: y + (16 - Self.mark) / 2, width: Self.mark, height: Self.mark))
                let vw = MType.width(r.value, f) + 1, nx = x + Self.mark + DT.Space.s6
                MDraw.words(r.name, in: NSRect(x: nx, y: y, width: max(0, x + w - vw - DT.Space.s8 - nx), height: 16), font: f, color: DT.ink)
                MDraw.words(r.value, in: NSRect(x: x + w - vw, y: y, width: vw, height: 16), font: f, color: DT.ink, align: .right)
                y += 16
            }
        }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}

// MARK: - The year

/// A year in squares, one a day, under the names of its months, and at its foot the other years there are. Click a square for
/// its day, a name for its month, a year for the year. With the keyboard: arrows go from day to day, Return opens it.
@MainActor
final class YearGrid: NSView, MHoverAware {
    var onDay: ((String) -> Void)?
    var onMonth: ((MonthRef) -> Void)?
    var onYear: ((Int) -> Void)?
    private var measure = ActivityMeasure.time, steps: [Int] = [], range: (from: String?, to: String?) = (nil, nil)
    private var years: [MonthTab] = []
    private var year = 0, today = "", days: [String: ActivityHistory.Day] = [:], first: String?
    private(set) var month = 0
    /// Its first month: January, but in somebody's first twelve months the one they began in, or most of the squares would be
    /// from before that. What is still to come is outlined, as the rest of any year is.
    private var start = MonthRef(2026, 1)
    private(set) var isFirstYear = false
    /// Every day there is a square for, by its place. For the checks.
    var squares: [(day: String, col: Int, row: Int)] { cells.map { ($0.day, $0.col, $0.row) } }
    /// The day that is open, and the one the keyboard is at.
    private(set) var open: String?
    private var at: String? { didSet { if at != oldValue { ring() } } }
    private var pointed: String? { didSet { if pointed != oldValue { ring() } } }

    private var cells: [(day: String, col: Int, row: Int, month: Int)] = []
    private var columns = 53
    private var tabs: [MonthTab] = []
    private let mark = Ring()
    private static let side: CGFloat = 34, gap: CGFloat = 3, top: CGFloat = 24, foot: CGFloat = 24
    /// Nothing behind it yet: the squares only show where the year will be.
    var isBlank = false { didSet { if isBlank != oldValue { needsDisplay = true } } }
    /// To look at only: no other years to choose, and its words a step darker, for the painting under it.
    var isPicture = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        focusRingType = .none
        mark.isHidden = true
        addSubview(mark)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// `month` 0: none is shown by itself; `chosen`: the whole year is. Days outside `range` step back.
    func show(_ days: [String: ActivityHistory.Day], year: Int, month: Int, chosen: Bool = false, range: (from: String?, to: String?) = (nil, nil), measure: ActivityMeasure = .time, open: String?, first: String?, today: String) {
        if year != self.year || today != self.today || first != self.first || cells.isEmpty {
            self.year = year; self.today = today; self.first = first
            build()
        }
        if days != self.days || measure != self.measure || range != self.range || steps.isEmpty {
            self.days = days; self.measure = measure; self.range = range
            steps = Self.quarters(days.filter { isFirstYear || $0.key.hasPrefix("\(year)-") }.map { measure.of($0.value) })
            needsDisplay = true
        }
        let from = first.flatMap { Int($0.prefix(4)) } ?? year, to = Int(today.prefix(4)) ?? year
        if years.compactMap({ Int($0.text) }) != Array(from...max(from, to)) || years.isEmpty {
            years.forEach { $0.removeFromSuperview() }
            // one alone is no choice
            years = from < to && !isPicture && !isFirstYear ? (max(from, to - 5)...to).map { y in
                let t = MonthTab("\(y)")
                t.onClick = { [weak self] in self?.onYear?(y) }
                addSubview(t)
                return t
            } : []
            needsLayout = true
        }
        for t in years { t.isSelected = chosen && t.text == "\(year)"; t.isHere = t.text == "\(year)" }
        self.month = month
        self.open = open
        for (i, t) in tabs.enumerated() { t.isSelected = start.moved(i).month == month }
        ring()
        let on = days.filter { (isFirstYear || $0.key.hasPrefix("\(year)-")) && $0.value.isOn }.count
        setAccessibilityLabel("\(isFirstYear ? "Your first year" : "\(year)"), \(on) \(on == 1 ? "day" : "days") with Claude")
    }

    /// Time has fixed steps; anything else a quarter of its days in each shade, as the old page had it.
    static func quarters(_ v: [Int]) -> [Int] {
        let v = v.filter { $0 > 0 }.sorted()
        return v.isEmpty ? [0] : [0.25, 0.5, 0.75].map { v[min(v.count - 1, Int(Double(v.count - 1) * $0))] }
    }
    private func level(_ d: ActivityHistory.Day?) -> Int {
        guard let d, d.isOn else { return 0 }
        guard measure != .time else { return d.level }
        let v = measure.of(d)
        return v == 0 ? 0 : 1 + steps.filter { v > $0 }.count
    }

    private func build() {
        steps = []
        let cal = Calendar.current, began = first.flatMap { MonthRef($0) }
        isFirstYear = began.flatMap { b in MonthRef(today).map { $0 < b.moved(12) } } ?? false
        start = isFirstYear ? began ?? MonthRef(year, 1) : MonthRef(year, 1)
        guard let one = ActivityPeriod.number(start.day(1)), let end = ActivityPeriod.number(start.moved(12).day(1)) else { return }
        let off = (ActivityPeriod.weekday(one) - cal.firstWeekday + 8) % 7, n = end - one
        columns = (off + n + 6) / 7
        cells = []
        var i = 0, starts: [Int] = []
        for m in 1...12 {
            let ref = start.moved(m - 1), c = (i + off) / 7, r = (i + off) % 7
            starts.append(r == 0 ? c : c + (r > 3 ? 1 : 0))
            for d in 1...ref.length { cells.append((ref.day(d), (i + off) / 7, (i + off) % 7, ref.month)); i += 1 }
        }
        tabs.forEach { $0.removeFromSuperview() }
        let now = MonthRef(today), from = first.flatMap { MonthRef($0) }
        tabs = (1...12).map { m in
            let ref = start.moved(m - 1), t = MonthTab(ref.short)
            t.setAccessibilityLabel(ref.name)
            t.columns = starts[m - 1]..<(m < 12 ? starts[m] : columns)
            t.isEnabled = now.map { ref <= $0 } == true && from.map { ref >= $0 } == true
            t.disabledReason = t.isEnabled ? nil : now.map { ref > $0 } == true ? "Still to come" : "No sessions are known from then"
            t.onClick = { [weak self] in self?.onMonth?(ref) }
            addSubview(t)
            return t
        }
        needsLayout = true
        needsDisplay = true
    }

    private func pitch(_ w: CGFloat) -> CGFloat { (w - Self.side + Self.gap) / CGFloat(columns) }
    static func height(_ w: CGFloat) -> CGFloat { top + ((w - side + gap) / 53) * 7 - gap + foot }
    private func rect(_ col: Int, _ row: Int) -> NSRect {
        let p = pitch(bounds.width)
        return NSRect(x: Self.side + CGFloat(col) * p, y: Self.top + CGFloat(row) * p, width: p - Self.gap, height: p - Self.gap)
    }
    private func rect(_ day: String) -> NSRect? { cells.first { $0.day == day }.map { rect($0.col, $0.row) } }

    override func layout() {
        super.layout()
        let p = pitch(bounds.width)
        for t in tabs { t.frame = NSRect(x: Self.side + CGFloat(t.columns.lowerBound) * p, y: 0, width: max(0, CGFloat(t.columns.count) * p - Self.gap), height: 20) }
        var x = Self.side
        for t in years { let w = MType.width(t.text, DT.font(.footnote)) + 1; t.frame = NSRect(x: x, y: rect(0, 6).maxY + DT.Space.s6, width: w, height: 20); x += w + DT.Space.s16 }
        ring()
    }

    override func draw(_ dirtyRect: NSRect) {
        let small = DT.font(.footnote), cal = Calendar.current, radius = DT.Radius.mark + 1
        // every other weekday, from Monday
        for row in 0..<7 {
            let w = (cal.firstWeekday - 1 + row) % 7
            guard [1, 3, 5].contains(w) else { continue }
            let r = rect(0, row)
            MDraw.words(cal.shortWeekdaySymbols[w], in: NSRect(x: 0, y: r.midY - 8, width: Self.side - DT.Space.s4, height: 16), font: small, color: DT.ink3)
        }
        for c in cells {
            let r = rect(c.col, c.row)
            if c.day > today { MDraw.shape(r.insetBy(dx: 0.5, dy: 0.5), radius: radius, fill: nil, stroke: isFirstYear ? DT.hoverInk : DT.press) }     // there are many of these in a first year
            else if range.from.map({ c.day < $0 }) ?? false || range.to.map({ c.day > $0 }) ?? false { let l = level(days[c.day]); MDraw.shape(r, radius: radius, fill: l == 0 ? Self.shade(0) : Self.shade(l).withAlphaComponent(DT.disabledAlpha)) }
            else { MDraw.shape(r, radius: radius, fill: Self.shade(level(days[c.day]))) }
        }
        guard !isBlank, !isPicture else { return }
        // Less ▢▢▢▢▢ More, under the end of the year
        let y = rect(0, 6).maxY + DT.Space.s8
        if isFirstYear { MDraw.words("Your first year", in: NSRect(x: Self.side, y: y, width: 160, height: 16), font: small, color: DT.ink3) }
        var x = bounds.width - MType.width("More", small)
        MDraw.words("More", in: NSRect(x: x, y: y, width: bounds.width - x + 1, height: 16), font: small, color: DT.ink3)
        for l in (0...4).reversed() { x -= 11 + DT.Space.s4; MDraw.shape(NSRect(x: x, y: y + 2.5, width: 11, height: 11), radius: radius, fill: Self.shade(l)) }
        let less = MType.width("Less", small)
        MDraw.words("Less", in: NSRect(x: x - DT.Space.s4 - less, y: y, width: less + 1, height: 16), font: small, color: DT.ink3)
    }
    /// On a sheet in the dark an empty square goes by the press wash, or it could not be seen.
    static func shade(_ level: Int) -> NSColor { level == 0 ? empty : DT.heat[min(4, level)] }
    private static let empty = NSColor(name: nil) { DT.isDark($0) ? DT.press : DT.heat[0] }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    private func ring() {
        let day = pointed ?? (hasKeyboard ? at : nil) ?? open
        guard let day, let r = rect(day) else { mark.isHidden = true; return }
        mark.isHidden = false
        mark.frame = r.insetBy(dx: -4, dy: -4)
    }
    /// Paper and then ink around a square.
    private final class Ring: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            for (out, c) in [(CGFloat(0.75), DT.pop), (2.25, DT.ink2)] {
                c.setStroke()
                let p = MDraw.rounded(bounds.insetBy(dx: 4 - out, dy: 4 - out), DT.Radius.mark + 1 + out)
                p.lineWidth = 1.5
                p.stroke()
            }
        }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }

    // MARK: Pointing and clicking

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    private func day(at p: NSPoint) -> String? {
        let k = pitch(bounds.width), c = Int(((p.x - Self.side) / k).rounded(.down)), r = Int(((p.y - Self.top) / k).rounded(.down))
        guard p.x >= Self.side, p.y >= Self.top, r < 7 else { return nil }
        return cells.first { $0.col == c && $0.row == r && $0.day <= today }?.day
    }
    func pointerIs(at p: NSPoint?) { point(at: p.flatMap { day(at: $0) }) }
    func point(at day: String?) {
        guard day != pointed else { return }
        pointed = isBlank ? nil : day
        if let pointed { tip(pointed) } else { DayTip.hide() }
    }
    private func tip(_ day: String) {
        guard let r = rect(day) else { return }
        DayTip.show(DayWords.short(day), DayWords.full(days[day]), over: r, of: self)
    }
    private var pressed: String?
    override func mouseDown(with e: NSEvent) { pressed = day(at: convert(e.locationInWindow, from: nil)) }
    override func mouseUp(with e: NSEvent) {
        if let d = day(at: convert(e.locationInWindow, from: nil)), d == pressed { choose(d) }
        pressed = nil
    }
    private func choose(_ d: String) { if days[d]?.isOn == true { DayTip.hide(); at = d; onDay?(d) } }

    // MARK: The keyboard

    private var hasKeyboard: Bool { window?.firstResponder === self && KeyboardNav.active }
    override var acceptsFirstResponder: Bool { !KeyboardNav.isMouseDown && !isBlank }
    override var canBecomeKeyView: Bool { !isBlank }
    override func becomeFirstResponder() -> Bool {
        if at == nil { at = open ?? cells.last { $0.month == month && $0.day <= today }?.day }
        DispatchQueue.main.async { [weak self] in self?.ring() }
        return true
    }
    override func resignFirstResponder() -> Bool { DispatchQueue.main.async { [weak self] in self?.ring(); DayTip.hide() }; return true }
    override func keyDown(with e: NSEvent) {
        let step: Int
        switch e.specialKey {
        case .leftArrow?: step = -7
        case .rightArrow?: step = 7
        case .upArrow?: step = -1
        case .downArrow?: step = 1
        case .carriageReturn?, .enter?: if let at { choose(at) }; return
        default: super.keyDown(with: e); return
        }
        // another year than the one it was in
        if !cells.contains(where: { $0.day == at }) { at = cells.last { $0.month == month && $0.day <= today }?.day ?? cells.last { $0.day <= today }?.day; if let at { tip(at) }; return }
        guard let i = cells.firstIndex(where: { $0.day == at }), cells.indices.contains(i + step), cells[i + step].day <= today else { return }
        at = cells[i + step].day
        if let at { tip(at); NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: MonthStory.long(at) + ", " + DayWords.full(days[at])]) }
    }
}

/// A month's name over its squares: a line under the one that is shown.
@MainActor
final class MonthTab: MInteractiveView {
    let text: String
    var columns = 0..<0
    /// The year whose squares these are, also while a part of it is chosen.
    var isHere = false { didSet { if isHere != oldValue { needsDisplay = true } } }
    init(_ text: String) {
        self.text = text
        super.init(frame: .zero)
        accessibilityRoleValue = .button
        accessibilityText = text
    }
    required init?(coder: NSCoder) { fatalError() }
    override var focusRadius: CGFloat? { DT.Radius.tile }
    override func draw(_ dirtyRect: NSRect) {
        let on = isSelected || isHere || isHovered && isEnabled
        MDraw.words(text, in: NSRect(x: 0, y: 2, width: bounds.width, height: 16), font: DT.font(.footnote), color: on ? DT.ink : isEnabled ? DT.ink3 : DT.ink3.withAlphaComponent(DT.disabledAlpha), overflow: .fade)
        if isSelected { DT.ink.setFill(); NSRect(x: 0, y: bounds.height - 2, width: bounds.width, height: 2).fill() }
    }
}

enum DayWords {
    /// "Fri, Dec 25", in the Mac's own order.
    static func short(_ day: String) -> String { ActivityIndex.date(ofDay: day)?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) ?? day }
    static func line(_ d: ActivityHistory.Day?) -> String {
        guard let d, d.isOn else { return "A day off" }
        var parts: [String] = []
        if d.sessions > 0 { parts.append(MonthStory.sessions(d.sessions)) }
        if d.minutes > 0 { parts.append(MonthStory.hours(d.minutes)) }
        if parts.isEmpty { parts.append("\(d.messages) messages") }
        return parts.joined(separator: ", ")
    }
    /// With its tokens.
    static func full(_ d: ActivityHistory.Day?) -> String { line(d) + ((d?.tokens ?? 0) > 0 ? ", " + Fmt.compact(d!.tokens) + " tokens" : "") }
}

// MARK: - Bars

/// What the bars stand for: days while there are few, then weeks, then months.
struct ActivityBars: Equatable {
    enum Grain { case day, week, month }
    struct Bar: Equatable {
        /// Its first day.
        var key: String, name: String, label: String?, day: ActivityHistory.Day
    }
    var bars: [Bar] = [], grain = Grain.day

    static func span(_ p: ActivityPeriod, first: String?, today: String) -> (from: String, to: String) {
        let d = p.days(today: today), start = first ?? today
        // counting began in the middle of it: from there, except in a month, which stands as it is in the calendar
        let from: String = { if case .month = p { return d.from ?? start }; return max(d.from ?? start, start) }()
        // a page that has just begun has its first week to fill
        if case .all = p { return (min(from, ActivityPeriod.day(today, moved: -6)), today) }
        return (min(from, today), min(d.to ?? today, today))
    }
    static func grain(_ s: (from: String, to: String)) -> Grain {
        guard let a = ActivityPeriod.number(s.from), let b = ActivityPeriod.number(s.to) else { return .day }
        let n = b - a + 1
        return n <= 92 ? .day : n <= 430 ? .week : .month
    }
    /// The first day of what a day is in.
    static func key(_ day: String, _ g: Grain) -> String {
        guard g != .day, let n = ActivityPeriod.number(day) else { return day }
        return g == .month ? day.prefix(8) + "01" : ActivityPeriod.string(n - (ActivityPeriod.weekday(n) - Calendar.current.firstWeekday + 8) % 7)
    }

    /// `sessions`: how many ran in each week or month, by account; one that ran on two days is one there.
    static func make(_ h: ActivityHistory, _ p: ActivityPeriod, today: String, sessions: [String: [String: Int]] = [:]) -> ActivityBars {
        let s = span(p, first: h.first, today: today), g = grain(s), cal = Calendar.current
        var out = ActivityBars(grain: g), at: [String: Int] = [:]
        guard let one = ActivityPeriod.number(s.from), let end = ActivityPeriod.number(s.to), one <= end else { return out }
        for n in one...end {
            let day = ActivityPeriod.string(n), k = g == .day ? day : g == .month ? day.prefix(8) + "01" : ActivityPeriod.string(n - (ActivityPeriod.weekday(n) - cal.firstWeekday + 8) % 7)
            if at[k] == nil { at[k] = out.bars.count; out.bars.append(.init(key: k, name: "", label: nil, day: .init())) }
            if let had = h.days[day], let i = at[k] { out.bars[i].day.add(had, sessions: g == .day) }
        }
        let n = out.bars.count
        for i in out.bars.indices {
            let k = out.bars[i].key, dom = Int(k.suffix(2)) ?? 1, m = MonthRef(k)
            if g != .day { for (a, c) in (sessions[k] ?? [:]).sorted(by: { $0.key < $1.key }) { out.bars[i].day.add(sessions: c, of: a) } }
            switch g {
            case .day:
                out.bars[i].name = DayWords.short(k)
                if n <= 7 { out.bars[i].label = ActivityIndex.date(ofDay: k)?.formatted(.dateTime.weekday(.abbreviated)) }
                else if case .month = p { if dom == 1 || dom % 5 == 0 { out.bars[i].label = "\(dom)" } }
                else if dom == 1 { out.bars[i].label = m?.short } else if i == 0, dom % 10 < 6 { out.bars[i].label = "\(m?.short ?? "") \(dom)" } else if dom % 10 == 0, n <= 31 || dom == 10 || dom == 20 { out.bars[i].label = "\(dom)" }
            case .week:
                out.bars[i].name = "Week of " + MonthStory.date(k)
                // the month that begins in it
                let was = i == 0 ? nil : MonthRef(ActivityPeriod.day(k, moved: -1)), now = MonthRef(min(ActivityPeriod.day(k, moved: 6), s.to))
                if i == 0 ? dom <= 14 : was != now { out.bars[i].label = i == 0 ? m?.short : now?.short }
            case .month:
                out.bars[i].name = m.map { "\($0.name) \($0.year)" } ?? k
                out.bars[i].label = m.map { n <= 24 ? $0.month == 1 ? "\($0.year)" : $0.short : $0.month == 1 ? "\($0.year)" : nil } ?? nil
            }
        }
        return out
    }
}

/// A bar for every day, week or month, in the accounts' inks. Click one, or go along them with the arrows and press Return: a
/// day shows what ran in it, a week or month opens its month.
@MainActor
final class DayBars: NSView, MHoverAware {
    /// The bar's first day, and what it stands for.
    var onBar: ((String, ActivityBars.Grain) -> Void)?
    private(set) var shown = ActivityBars()
    private var legend = ActivityLegend([]), measure = ActivityMeasure.time, cap = 240
    private var count: Int { shown.bars.count }
    private func day(_ i: Int) -> ActivityHistory.Day { shown.bars[i].day }
    private var lit: Int? { didSet { if lit != oldValue { needsDisplay = true } } }
    private static let foot: CGFloat = 20
    private var hours: CGFloat = 30

    override init(frame: NSRect) {
        super.init(frame: frame)
        focusRingType = .none
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ b: ActivityBars, _ l: ActivityLegend, _ m: ActivityMeasure = .time) {
        guard b != shown || l != legend || m != measure else { return }
        shown = b; legend = l; measure = m
        let most = b.bars.map { m.of($0.day) }.max() ?? 0
        cap = m == .time ? Self.above(max(most, 240), of: 60) : max(4, Self.above(most, of: 1))
        hours = max(30, MType.width(m.short(cap), DT.font(.footnote)) + DT.Space.s8)
        setAccessibilityLabel(["Each day", "Each week", "Each month"][b.grain == .day ? 0 : b.grain == .week ? 1 : 2] + ", " + m.name.lowercased())
        lit = nil
        elements = nil
        needsDisplay = true
    }
    /// The next round number, whose half is one too.
    static func above(_ n: Int, of unit: Int) -> Int {
        var k = 1
        while true {
            for s in [2, 4, 6, 8, 10] where s * k * unit >= n { return s * k * unit }
            k *= 10
        }
    }

    private var ground: CGFloat { bounds.height - Self.foot }
    /// The whole column of a day.
    private func column(_ i: Int) -> NSRect {
        let gap: CGFloat = count > 60 ? DT.Space.s2 : count > 31 ? 3 : DT.Space.s4
        // a few alone don't become beams
        let pitch = (bounds.width - hours + gap) / CGFloat(max(1, count)), w = min(64, pitch - gap)
        return NSRect(x: CGFloat(i) * pitch + (pitch - gap - w) / 2, y: 0, width: w, height: bounds.height)
    }
    private func bar(_ i: Int) -> NSRect {
        let c = column(i), h = CGFloat(measure.of(day(i))) / CGFloat(cap) * ground
        return NSRect(x: c.minX, y: ground - h, width: c.width, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard count > 0, let c = NSGraphicsContext.current?.cgContext else { return }
        let small = DT.font(.footnote)
        for f in [CGFloat(1), 0.5, 0] {
            let y = ground * (1 - f)
            DT.rule.setFill()
            NSRect(x: 0, y: y.rounded(), width: bounds.width, height: DT.Space.hairline).fill()
            MDraw.words(f == 0 ? "0" : measure.short(Int(CGFloat(cap) * f)), in: NSRect(x: bounds.width - hours, y: y + 3, width: hours, height: 16), font: small, color: DT.ink3, align: .right)
        }
        var free: CGFloat = -100
        // one account by itself needs no ink to tell it from others
        let alone = Set(shown.bars.flatMap { legend.stack($0.day, measure).map(\.ink) }).count < 2
        for i in 0..<count {
            let b = bar(i), stack = legend.stack(day(i), measure), sum = stack.reduce(0) { $0 + $1.amount }
            if b.height > 0, sum > 0 {
                c.saveGState()
                if let lit, lit != i { c.setAlpha(0.45); c.beginTransparencyLayer(auxiliaryInfo: nil) }
                c.addPath(Self.roof(b, DT.Radius.mark + 1)); c.clip()
                // from the ground up, a gap of paper between two
                let gap = count > 60 ? 1 : DT.Space.s2, room = max(0, b.height - gap * CGFloat(stack.count - 1))
                var y = b.maxY
                for (ink, amount) in stack {
                    let h = max(min(2, room), room * CGFloat(amount) / CGFloat(sum))
                    ActivityInk.fill(alone ? 0 : ink, NSRect(x: b.minX, y: y - h, width: b.width, height: h))
                    y -= h + gap
                }
                if let lit, lit != i { c.endTransparencyLayer() }
                c.restoreGState()
            } else if day(i).isOn {
                // something happened, how much of this wasn't kept
                DT.ink4.setFill()
                NSRect(x: b.minX, y: ground - 2, width: b.width, height: 2).fill()
            }
            if let t = shown.bars[i].label {
                let k = column(i), w = MType.width(t, small), x = shown.grain == .day && count <= 31 ? k.midX - w / 2 : k.minX
                guard x >= free + DT.Space.s6 || free < 0, x + w <= bounds.width - hours + 12 else { continue }
                MDraw.words(t, in: NSRect(x: max(0, x), y: bounds.height - 16, width: w + 1, height: 16), font: small, color: DT.ink3)
                free = max(0, x) + w
            }
        }
        if hasKeyboard, let lit {
            DT.ink.setStroke()
            let p = MDraw.rounded(column(lit).insetBy(dx: 0.75, dy: 0.75), DT.Radius.tile); p.lineWidth = 1.5; p.stroke()
        }
    }
    /// Round at the top only.
    static func roof(_ r: NSRect, _ radius: CGFloat) -> CGPath {
        let k = min(radius, r.width / 2, r.height), p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.minY + k))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + k, y: r.minY), radius: k)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + k), radius: k)
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.closeSubpath()
        return p
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    private func index(at p: NSPoint) -> Int? { (0..<count).first { column($0).insetBy(dx: -DT.Space.s2, dy: 0).contains(p) } }
    func pointerIs(at p: NSPoint?) { point(at: p.flatMap { index(at: $0) }) }
    func point(at i: Int?) {
        guard i != lit else { return }
        lit = i
        guard let i, i < count else { DayTip.hide(); return }
        let by = measure.by(day(i)), all = legend.named.enumerated().map { ($0.offset, $0.element) } + legend.rest.map { (3, $0) }
        let alone = Set(shown.bars.flatMap { legend.stack($0.day, measure).map(\.ink) }).count < 2
        let rows = all.compactMap { ink, p in (by[p.id] ?? 0) > 0 ? DayTip.Row(ink: ink, name: p.name, value: measure == .tokens ? Fmt.compact(by[p.id]!) : measure == .time ? MonthStory.hours(by[p.id]!) : ActivityFmt.int(by[p.id]!)) : nil }
        var r = bar(i)
        if r.height < 1 { r = NSRect(x: r.minX, y: ground - 1, width: r.width, height: 1) }
        DayTip.show(shown.bars[i].name, words(i), alone ? [] : rows, over: r, of: self)
    }
    private func words(_ i: Int) -> String {
        guard day(i).isOn else { return shown.grain == .day ? "A day off" : "Nothing" }
        return DayWords.full(day(i)) + (measure == .messages ? ", " + ActivityMeasure.messages.words(day(i).messages) + ", yours and Claude’s" : "")
    }
    private var pressed: Int?
    override func mouseDown(with e: NSEvent) { pressed = index(at: convert(e.locationInWindow, from: nil)) }
    override func mouseUp(with e: NSEvent) {
        if let i = index(at: convert(e.locationInWindow, from: nil)), i == pressed { choose(i) }
        pressed = nil
    }
    private func choose(_ i: Int) { if i < count, day(i).isOn { DayTip.hide(); onBar?(shown.bars[i].key, shown.grain) } }

    private var hasKeyboard: Bool { window?.firstResponder === self && KeyboardNav.active }
    override var acceptsFirstResponder: Bool { !KeyboardNav.isMouseDown && count > 0 }
    override var canBecomeKeyView: Bool { count > 0 && !isHiddenOrHasHiddenAncestor }
    override func becomeFirstResponder() -> Bool { DispatchQueue.main.async { [weak self] in guard let self, self.hasKeyboard else { return }; self.point(at: self.lit ?? self.count - 1) }; return true }
    override func resignFirstResponder() -> Bool { point(at: nil); return true }
    override func keyDown(with e: NSEvent) {
        switch e.specialKey {
        case .leftArrow?: point(at: max(0, (lit ?? count) - 1))
        case .rightArrow?: point(at: min(count - 1, (lit ?? -1) + 1))
        case .carriageReturn?, .enter?: if let lit { choose(lit) }
        default: super.keyDown(with: e)
        }
    }

    // MARK: VoiceOver: a button a bar

    private var elements: [NSAccessibilityElement]?
    override func accessibilityChildren() -> [Any]? {
        if let elements { return elements }
        let made = (0..<count).map { i -> NSAccessibilityElement in
            let e = PressElement()
            e.act = { [weak self] in self?.choose(i) }
            e.setAccessibilityParent(self)
            e.setAccessibilityRole(.button)
            e.setAccessibilityLabel((shown.grain == .day ? MonthStory.long(shown.bars[i].key) : shown.bars[i].name) + ", " + words(i))
            var r = column(i)
            r.origin.y = bounds.height - r.maxY
            e.setAccessibilityFrameInParentSpace(r)
            return e
        }
        elements = made
        return made
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); elements = nil; needsDisplay = true }
}

/// Something drawn that VoiceOver can press.
final class PressElement: NSAccessibilityElement {
    var act: (() -> Void)?
    override func accessibilityPerformPress() -> Bool { act?(); return act != nil }
}

/// The inks and whose they are, at the right end of a line.
@MainActor
final class LegendView: NSView {
    var legend = ActivityLegend([]) { didSet { if legend != oldValue { needsDisplay = true; setAccessibilityLabel(parts.map(\.name).joined(separator: ", ")) } } }
    /// Only those with anything in what is shown.
    var used: Set<Int> = [] { didSet { if used != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private var parts: [(ink: Int, name: String)] {
        var out = legend.named.enumerated().filter { used.contains($0.offset) }.map { ($0.offset, $0.element.name) }
        if used.contains(3), legend.named.count <= 3 { out.append((3, legend.rest.isEmpty ? "Accounts no longer here" : "\(legend.rest.count) others")) }
        return out
    }
    override func draw(_ dirtyRect: NSRect) {
        let f = DT.font(.footnote), y = (bounds.height - 16) / 2
        var x = bounds.width
        for (ink, name) in parts.reversed() {
            let w = MType.width(name, f)
            x -= w
            guard x > 15 else { return }
            MDraw.words(name, in: NSRect(x: x, y: y, width: w + 1, height: 16), font: f, color: DT.ink2)
            x -= DT.Space.s6 + 9
            if ink < 3, let c = NSGraphicsContext.current?.cgContext {
                c.saveGState(); MDraw.rounded(NSRect(x: x, y: y + 3.5, width: 9, height: 9), DT.Radius.mark).addClip()
                ActivityInk.fill(ink, NSRect(x: x, y: y + 3.5, width: 9, height: 9)); c.restoreGState()
            } else { ActivityInk.fill(ink, NSRect(x: x, y: y + 3.5, width: 9, height: 9)) }
            x -= DT.Space.s12
        }
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

// MARK: - Numbers and shares

/// A large number over what it counts. `unit` stands small behind it.
@MainActor
final class BigNumber: MInteractiveView {
    /// "7h 54m" is two numbers with their units.
    let parts: [(String, String)], word: String
    /// On a painting its word is a step darker.
    private let loud: Bool
    init(_ parts: [(String, String)], _ word: String, tip: String? = nil, loud: Bool = false) {
        self.parts = parts; self.word = word; self.loud = loud
        super.init(frame: .zero)
        isFocusable = false
        toolTip = tip
        accessibilityRoleValue = .staticText
        accessibilityText = parts.map { $0.0 + $0.1 }.joined(separator: " ") + " " + word + (tip.map { ". " + $0 } ?? "")
    }
    required init?(coder: NSCoder) { fatalError() }
    private static var big: NSFont { DT.serif(DT.number().pointSize) }
    private static var small: NSFont { DT.serif(DT.font(.headline).pointSize) }
    static let height: CGFloat = 50
    private var pieces: [(String, NSFont, CGFloat)] {
        parts.enumerated().flatMap { i, p -> [(String, NSFont, CGFloat)] in
            [(p.0, Self.big, i == 0 ? 0 : DT.Space.s6)] + (p.1.isEmpty ? [] : [(p.1, Self.small, 1)])
        }
    }
    override var intrinsicContentSize: NSSize {
        let w = pieces.reduce(CGFloat(0)) { $0 + $1.2 + MType.line($1.0, $1.1).width }
        return NSSize(width: ceil(max(w, MType.line(word, DT.font(.footnote)).width)) + 1, height: Self.height)
    }
    override func draw(_ dirtyRect: NSRect) {
        let base = MType.baseline(MType.line("0", Self.big), top: 0, height: 34)
        var x: CGFloat = 0
        for (t, f, gap) in pieces {
            let l = MType.line(t, f), h = DT.line(f.pointSize)
            x += gap
            MDraw.words(t, in: NSRect(x: x, y: base - MType.baseline(l, top: 0, height: h), width: l.width + 1, height: h), font: f, color: DT.ink)
            x += l.width
        }
        MDraw.words(word, in: NSRect(x: 0, y: 34, width: bounds.width, height: 16), font: DT.font(.footnote), color: loud ? DT.ink2 : DT.ink3)
    }
}
