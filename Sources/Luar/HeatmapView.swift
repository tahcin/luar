import AppKit
import CoreText

/// GitHub-style activity heatmap (spec 9a R13): the last 52 weeks plus this one, one cell per local day,
/// columns are weeks (starting on the locale's first weekday), shaded with DT.heat[0…4] (clay over the
/// theme's surface) as 2 pt data marks. Hovering a cell shows that day's numbers on a pop-up surface drawn
/// in the view (no popover window, no animation); clicking selects the day and calls `onSelect`.
///
/// Reusable: an account's detail page can embed it with
///     let heatmap = HeatmapView()
///     heatmap.days = ActivityIndex.shared.days(filter: ActivityFilter(accountId: account.id))
/// (call `days(filter:)` off the main thread if you like; it is a couple of small SQLite queries) and
/// reload on `ActivityIndex.didChange` while visible. Height follows the width: use `height(for:)`.
final class HeatmapView: NSView, MHoverAware {
    enum Metric: Int { case tokens, sessions, messages }

    var metric: Metric = .tokens { didSet { recompute() } }
    var days: [String: ActivityDay] = [:] { didSet { recompute() } }
    /// Days outside this range (inclusive "yyyy-MM-dd") draw as empty, for a date-range filter.
    var range: ClosedRange<String>? { didSet { recompute() } }
    var selectedDay: String? { didSet { needsDisplay = true } }
    var showsLegend = true { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    /// Called with the clicked day, or nil when the selected day is clicked again.
    var onSelect: ((String?) -> Void)?
    /// For screenshots and tests: show the hover card for this day.
    var debugHover: String? { didSet { hover = debugHover; needsDisplay = true } }

    private static let maxWeeks = 53
    /// Fewer weeks when the view is too narrow for 53 columns of ≥ 8 pt cells (an account's detail page).
    private var weeks = 53
    private let gap = DT.Space.s4
    private let leftGutter = DT.Space.s32
    private let topGutter = DT.Space.s16
    private static let minCell = DT.Space.s8
    private static let maxCell = DT.Space.s16
    private var hover: String?
    private var thresholds: [Int] = []
    /// grid[col][row] = local day, nil after today.
    private var grid: [[String?]] = []
    private var gridToday = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        rebuildGrid()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // MARK: geometry

    private func weeks(for width: CGFloat) -> Int {
        guard width > 0 else { return Self.maxWeeks }
        return max(8, min(Self.maxWeeks, Int((width - leftGutter + gap) / (Self.minCell + gap))))
    }

    private func cellSize(for width: CGFloat) -> CGFloat {
        let n = weeks(for: width)
        let avail = width - leftGutter - gap * CGFloat(n - 1)
        // Half-point steps (whole pixels at 2x), so the grid fills the width; `pitch` spreads the rest.
        return max(Self.minCell - 2, min(Self.maxCell, floor(avail / CGFloat(n) * 2) / 2))
    }

    /// Column to column distance: the grid's last column ends on the view's trailing edge (the card padding),
    /// like the segmented control above it, unless the cells hit their size cap (review r3 P3-16).
    private func pitch(for width: CGFloat) -> CGFloat {
        let n = weeks(for: width), c = cellSize(for: width)
        guard n > 1 else { return c + gap }
        return max(c + gap, (width - leftGutter - c) / CGFloat(n - 1))
    }

    /// The view's natural height at a given width.
    func height(for width: CGFloat) -> CGFloat {
        let c = cellSize(for: width)
        return topGutter + 7 * c + 6 * gap + (showsLegend ? DT.Space.s24 + DT.Space.s4 : DT.Space.s4)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(for: bounds.width > 0 ? bounds.width : 760))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if weeks(for: newSize.width) != weeks { rebuildGrid(); recompute() }
        invalidateIntrinsicContentSize()
    }

    private func cellRect(col: Int, row: Int) -> NSRect {
        let c = cellSize(for: bounds.width)
        return NSRect(x: leftGutter + (CGFloat(col) * pitch(for: bounds.width) * 2).rounded() / 2, y: topGutter + CGFloat(row) * (c + gap), width: c, height: c)
    }

    private func hit(_ p: NSPoint) -> String? {
        let c = cellSize(for: bounds.width)
        let col = Int(floor((p.x - leftGutter) / pitch(for: bounds.width)))
        let row = Int(floor((p.y - topGutter) / (c + gap)))
        guard col >= 0, col < grid.count, row >= 0, row < 7 else { return nil }
        guard cellRect(col: col, row: row).insetBy(dx: -1, dy: -1).contains(p) else { return nil }
        return grid[col][row]
    }

    // MARK: data

    private func rebuildGrid() {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        gridToday = ActivityIndex.dayString(today)
        weeks = weeks(for: bounds.width)
        guard let weekStart = cal.dateInterval(of: .weekOfYear, for: today)?.start,
              let first = cal.date(byAdding: .weekOfYear, value: -(weeks - 1), to: weekStart) else { return }
        var g: [[String?]] = []
        var d = first
        for _ in 0..<weeks {
            var col: [String?] = []
            for _ in 0..<7 {
                col.append(d <= today ? ActivityIndex.dayString(d) : nil)
                d = cal.date(byAdding: .day, value: 1, to: d) ?? d
            }
            g.append(col)
        }
        grid = g
    }

    private func value(_ day: ActivityDay?) -> Int {
        guard let day else { return 0 }
        switch metric {
        case .tokens: return day.totalTokens
        case .sessions: return day.sessions
        case .messages: return day.messages
        }
    }

    private func inRange(_ day: String) -> Bool {
        guard let range else { return true }
        return range.contains(day)
    }

    private func recompute() {
        if ActivityIndex.dayString(Date()) != gridToday { rebuildGrid() }
        var values: [Int] = []
        for col in grid { for case let d? in col where inRange(d) { let v = value(days[d]); if v > 0 { values.append(v) } } }
        values.sort()
        if values.isEmpty { thresholds = [] } else {
            func q(_ f: Double) -> Int { values[min(values.count - 1, Int(Double(values.count - 1) * f))] }
            thresholds = [q(0.25), q(0.5), q(0.75)]
        }
        needsDisplay = true
    }

    private func level(_ v: Int) -> Int {
        guard v > 0 else { return 0 }
        guard thresholds.count == 3 else { return 4 }
        if v <= thresholds[0] { return 1 }
        if v <= thresholds[1] { return 2 }
        if v <= thresholds[2] { return 3 }
        return 4
    }

    /// The five shades, DT.heat[0…4], as data marks.
    static func fill(level: Int, in rect: NSRect) {
        // Empty days sit at the hover wash (half the selection wash), so a mostly empty year stays quiet.
        MDraw.shape(rect, radius: DT.Radius.mark, fill: level <= 0 ? DT.hover : DT.heat[min(4, max(0, level))])
    }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        let c = cellSize(for: bounds.width)
        let small: [NSAttributedString.Key: Any] = [.font: DT.font(.caption), .foregroundColor: DT.muted]

        // Weekday labels: rows 1, 3, 5.
        let symbols = Calendar.current.shortWeekdaySymbols
        let firstWeekday = Calendar.current.firstWeekday - 1
        for row in [1, 3, 5] {
            let s = symbols[(firstWeekday + row) % 7] as NSString
            let r = cellRect(col: 0, row: row)
            let size = s.size(withAttributes: small)
            s.draw(at: NSPoint(x: 0, y: r.midY - size.height / 2), withAttributes: small)
        }
        // Month labels where a month starts.
        let monthFmt = DateFormatter()
        monthFmt.setLocalizedDateFormatFromTemplate("MMM")
        // The first column is usually a partial month: its label would block the next month's real one, so it
        // is skipped when a month starts within the next four columns. Labels never touch (measured width + 8).
        func monthStart(_ col: Int) -> String? {
            guard grid.indices.contains(col) else { return nil }
            return grid[col].compactMap { $0 }.first { $0.hasSuffix("-01") }
        }
        var lastLabelEnd: CGFloat = -DT.Space.s32
        for col in grid.indices {
            let label: String?
            if let m = monthStart(col) { label = m }
            else if col == 0, !(1...4).contains(where: { monthStart($0) != nil }) { label = grid[col].compactMap { $0 }.first }
            else { label = nil }
            guard let label, let date = ActivityIndex.date(ofDay: label) else { continue }
            let x = cellRect(col: col, row: 0).minX
            guard x >= lastLabelEnd else { continue }
            let text = monthFmt.string(from: date) as NSString
            text.draw(at: NSPoint(x: x, y: 0), withAttributes: small)
            lastLabelEnd = x + ceil(text.size(withAttributes: small).width) + DT.Space.s8
        }

        var hoverRect: NSRect?
        var selectedRect: NSRect?
        for (col, days) in grid.enumerated() {
            for (row, day) in days.enumerated() {
                guard let day else { continue }
                let r = cellRect(col: col, row: row)
                let lv = inRange(day) ? level(value(self.days[day])) : 0
                Self.fill(level: lv, in: r)
                if day == hover { hoverRect = r }
                if day == selectedDay { selectedRect = r }
            }
        }
        // Selected: a 2 pt ink ring outside the cell; hovered: a hairline one. Corners stay concentric.
        if let r = selectedRect {
            let w = DT.Size.focusRing
            MDraw.shape(r.insetBy(dx: -w, dy: -w), radius: DT.Radius.mark + w, fill: nil, stroke: DT.text)
            MDraw.shape(r.insetBy(dx: -w / 2, dy: -w / 2), radius: DT.Radius.mark + w / 2, fill: nil, stroke: DT.text)
        }
        if let r = hoverRect, hover != selectedDay {
            let w = DT.Space.hairline
            MDraw.shape(r.insetBy(dx: -w, dy: -w), radius: DT.Radius.mark + w, fill: nil, stroke: DT.textSecondary)
        }

        if showsLegend {
            let y = topGutter + 7 * c + 6 * gap + DT.Space.s12
            let lc = min(c, DT.Space.s12)
            let more = "More" as NSString, less = "Less" as NSString
            let ms = more.size(withAttributes: small), ls = less.size(withAttributes: small)
            let right = cellRect(col: max(0, grid.count - 1), row: 0).maxX
            var x = right - ceil(ms.width) - DT.Space.s4 - 5 * (lc + DT.Space.s4) + DT.Space.s4
            less.draw(at: NSPoint(x: x - ls.width - DT.Space.s4, y: y + (lc - ls.height) / 2), withAttributes: small)
            for lv in 0...4 {
                Self.fill(level: lv, in: NSRect(x: x, y: y, width: lc, height: lc))
                x += lc + DT.Space.s4
            }
            more.draw(at: NSPoint(x: x, y: y + (lc - ls.height) / 2), withAttributes: small)
        }

        if let r = hoverRect, let day = hover { drawTip(day, at: r) }
    }

    private func drawTip(_ day: String, at cell: NSRect) {
        let d = days[day] ?? ActivityDay()
        let dateText: String = {
            guard let date = ActivityIndex.date(ofDay: day) else { return day }
            let f = DateFormatter()
            f.setLocalizedDateFormatFromTemplate("EEE MMM d yyyy")
            return f.string(from: date)
        }()
        let line1 = "\(ActivityFmt.tokens(d.totalTokens)) tokens · \(ActivityFmt.int(d.sessions)) sessions · \(ActivityFmt.int(d.messages)) messages"
        let line2: String? = d.tokens.total > 0
            ? "in \(ActivityFmt.tokens(d.tokens.input)) · out \(ActivityFmt.tokens(d.tokens.output)) · cache \(ActivityFmt.tokens(d.tokens.cacheRead + d.tokens.cacheWrite))"
            : nil
        let a0: [NSAttributedString.Key: Any] = [.font: DT.font(.footnote, .semibold), .foregroundColor: DT.text]
        let a1: [NSAttributedString.Key: Any] = [.font: ActivityFmt.tabular(DT.font(.footnote)), .foregroundColor: DT.textSecondary]
        let a2: [NSAttributedString.Key: Any] = [.font: ActivityFmt.tabular(DT.font(.caption)), .foregroundColor: DT.muted]
        let s0 = (dateText as NSString).size(withAttributes: a0)
        let s1 = (line1 as NSString).size(withAttributes: a1)
        let s2 = line2.map { ($0 as NSString).size(withAttributes: a2) } ?? .zero
        let p = DT.Space.s12
        let w = ceil(max(s0.width, s1.width, s2.width)) + p * 2
        let h = ceil(s0.height + s1.height + (line2 == nil ? 0 : s2.height)) + DT.Space.s8 * 2
        var x = cell.midX - w / 2
        x = max(0, min(bounds.width - w, x))
        var y = cell.minY - h - DT.Space.s4
        if y < 0 { y = cell.maxY + DT.Space.s4 }
        y = max(0, min(bounds.height - h, y))
        let box = NSRect(x: x, y: y, width: w, height: h)
        // The pop-up elevation: panel fill with the single shadow, then the line2 outline.
        NSGraphicsContext.saveGraphicsState()
        DT.Elevation.popupShadow(dark: DT.isDark(effectiveAppearance)).set()
        DT.panel.setFill()
        MDraw.rounded(box, DT.Radius.card).fill()
        NSGraphicsContext.restoreGraphicsState()
        MDraw.shape(box, radius: DT.Radius.card, fill: DT.panel, stroke: DT.line2)
        var ty = box.minY + DT.Space.s8
        (dateText as NSString).draw(at: NSPoint(x: box.minX + p, y: ty), withAttributes: a0)
        ty += s0.height
        (line1 as NSString).draw(at: NSPoint(x: box.minX + p, y: ty), withAttributes: a1)
        ty += s1.height
        if let line2 { (line2 as NSString).draw(at: NSPoint(x: box.minX + p, y: ty), withAttributes: a2) }
    }

    // MARK: events

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) {
        let day = p.flatMap { hit($0) }
        if day != hover { hover = day; needsDisplay = true }
    }

    // Selects on release over the same day, so a press can be cancelled by dragging off.
    private var pressedDay: String?
    override func mouseDown(with event: NSEvent) {
        pressedDay = hit(convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        defer { pressedDay = nil }
        guard let day = hit(convert(event.locationInWindow, from: nil)), day == pressedDay else { return }
        selectedDay = selectedDay == day ? nil : day
        onSelect?(selectedDay)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A HeatmapView that loads and refreshes itself: drop it into any layout (Auto Layout or frames) with a
/// filter, e.g. an account's detail page:
///     let heat = ActivityHeatmapView(filter: ActivityFilter(accountId: account.id))
///     heat.onSelectDay = { day in … }   // optional
/// It queries ActivityIndex off the main thread when it enters a window, reloads on
/// ActivityIndex.didChange while it is in one, and does nothing once removed. Its intrinsic height follows
/// its width (fewer weeks are shown when narrow).
final class ActivityHeatmapView: NSView {
    let heatmap = HeatmapView()
    var filter: ActivityFilter { didSet { if filter != oldValue { reload() } } }
    var metric: HeatmapView.Metric {
        get { heatmap.metric }
        set { heatmap.metric = newValue }
    }
    /// Called with the clicked day ("yyyy-MM-dd"), or nil when it is clicked again.
    var onSelectDay: ((String?) -> Void)? {
        didSet { heatmap.onSelect = onSelectDay }
    }
    private var observer: NSObjectProtocol?
    private var seq = 0
    private static let queue = DispatchQueue(label: "mochi.activity.heatmap", qos: .userInitiated)

    init(filter: ActivityFilter) {
        self.filter = filter
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 140))
        addSubview(heatmap)
        setContentHuggingPriority(.defaultHigh, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: heatmap.height(for: bounds.width > 0 ? bounds.width : 600))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        super.setFrameSize(newSize)
        if changed { invalidateIntrinsicContentSize() }
    }

    override func layout() {
        super.layout()
        heatmap.frame = NSRect(x: 0, y: 0, width: bounds.width, height: heatmap.height(for: bounds.width))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            ActivityIndex.shared.start()
            if observer == nil {
                observer = NotificationCenter.default.addObserver(forName: ActivityIndex.didChange, object: nil, queue: .main) { [weak self] n in
                    guard n.userInfo?["changed"] as? Bool ?? true else { return }
                    MainActor.assumeIsolated { self?.reload() }
                }
            }
            reload()
        } else if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    func reload() {
        guard window != nil else { return }
        seq += 1
        let mine = seq
        let f = filter
        Self.queue.async {
            let days = ActivityIndex.shared.days(filter: f)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.seq == mine else { return }
                    self.heatmap.days = days
                }
            }
        }
    }
}

/// Number and name formatting shared by the Activity views.
enum ActivityFmt {
    static func tokens(_ n: Int) -> String { Fmt.compact(n) }

    private static let grouping: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    static func int(_ n: Int) -> String { grouping.string(from: NSNumber(value: n)) ?? "\(n)" }

    static func usd(_ v: Double) -> String {
        v >= 1000 ? "$" + int(Int(v.rounded())) : String(format: "$%.2f", v)
    }

    static func hours(minutes: Int) -> String {
        minutes < 60 ? "\(minutes)m" : (minutes < 600 ? String(format: "%.1fh", Double(minutes) / 60) : "\(int(minutes / 60))h")
    }

    /// "claude-opus-5-5" → "Opus 5.5", "claude-sonnet-4-5-20250929" → "Sonnet 4.5".
    static func model(_ id: String) -> String {
        guard !id.isEmpty else { return "Unknown" }
        var parts = id.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        if let last = parts.last, last.count == 8, Int(last) != nil { parts.removeLast() }
        guard let family = parts.first(where: { Int($0) == nil }) else { return id }
        let nums = parts.filter { Int($0) != nil }
        let name = family.prefix(1).uppercased() + family.dropFirst()
        return nums.isEmpty ? name : name + " " + nums.joined(separator: ".")
    }

    /// The folder name, or "Other" for the empty project (backfilled days without a project).
    static func project(_ path: String) -> String {
        guard !path.isEmpty else { return "No project" }
        let n = (path as NSString).lastPathComponent
        return n.isEmpty ? path : n
    }

    /// "~/Desktop/x" for display.
    static func shortPath(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    /// Monospaced (tabular) digits in a proportional font.
    static func tabular(_ font: NSFont) -> NSFont {
        let d = font.fontDescriptor.addingAttributes([
            .featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]],
        ])
        return NSFont(descriptor: d, size: font.pointSize) ?? font
    }
}
