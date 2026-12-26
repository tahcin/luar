import AppKit
import Combine

// The Usage sheet (from MainWindow.swift).

/// "usage": every account's 5-hour and weekly limits, compact (spec 9b V2/V3). Reads Store.usage, which
/// the menu bar app refreshes; follows it while open, and lets go when the sheet closes. Laid out by hand
/// (text drawn, MProgressBar subviews placed in layout) so opening it costs no Auto Layout pass.
final class UsageSheetView: NSView {
    private struct Line { let title: String; let limit: Limit? }
    private struct Block { let account: Account; let note: String; let lines: [Line] }

    private let store: Store
    private var blocks: [Block] = []
    private var bars: [MProgressBar] = []
    private var empty: MEmptyState?
    private var watch: AnyCancellable?

    private static let headerH = DT.Size.row
    private static let lineH = DT.Size.control - DT.Space.s4
    private static let titleW = DT.Size.row * 3
    /// Room for "100%" and "resets in 23h 59m" at the larger text sizes (QA R-6: fixed slots).
    private static let pctW = DT.Space.s32 + DT.Space.s8
    private static let resetW = DT.Size.row * 3 + DT.Space.s16
    /// Review r3 P3-11: one trailing column (value, then the reset time), right-aligned to the sheet inset.
    private static let trailingW = pctW + DT.Space.s8 + resetW

    init(store: Store) {
        self.store = store
        super.init(frame: .zero)
        rebuild()
        store.usageOpened()
        watch = store.$usage.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.rebuild() }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// V11 #15: the sheet is centred, so a height change moves its top edge. While open it never shrinks
    /// (a block that loses a line leaves room at the bottom), and accounts without data yet reserve the
    /// lines they had last time (`knownWeekly`), so data arriving fills rows in place.
    private var heightFloor: CGFloat = 0

    var fittingHeight: CGFloat {
        if empty != nil { return DT.Size.row * 5 }
        let p = DT.Space.s16
        let body = blocks.reduce(CGFloat(0)) { $0 + Self.headerH + CGFloat($1.lines.count) * Self.lineH }
        heightFloor = max(heightFloor, p * 2 + body + CGFloat(max(0, blocks.count - 1)) * (DT.Space.s12 * 2 + DT.Space.hairline))
        return heightFloor
    }

    /// Weekly line titles per account id, as last seen with data (UserDefaults, so it holds across launches).
    private static let weeklyKey = "usageSheetWeeklyLabels"
    private static var knownWeekly: [String: [String]] = UserDefaults.standard.dictionary(forKey: weeklyKey) as? [String: [String]] ?? [:]

    private static func remember(weekly labels: [String], for account: String) {
        guard !labels.isEmpty, knownWeekly[account] != labels else { return }
        knownWeekly[account] = labels
        UserDefaults.standard.set(knownWeekly, forKey: weeklyKey)
    }

    private func rebuild() {
        bars.forEach { $0.removeFromSuperview() }
        bars = []
        empty?.removeFromSuperview()
        empty = nil
        blocks = store.accounts.map { a in
            let u = store.usage[a.id]
            var lines = [Line(title: "5-hour", limit: u?.session)]
            let weekly = u?.weekly ?? []
            Self.remember(weekly: weekly.map(\.label), for: a.id)
            let reserved = (Self.knownWeekly[a.id] ?? ["Weekly"]).map { Line(title: $0, limit: nil) }
            lines += weekly.isEmpty ? reserved : weekly.map { Line(title: $0.label, limit: $0) }
            let note = u.map { $0.stale ? "updated \(Fmt.ago($0.fetchedAt))" : "" } ?? "no data yet"
            return Block(account: a, note: note, lines: lines)
        }
        if blocks.isEmpty {
            let e = MEmptyState(symbol: "gauge.with.dots.needle.33percent", title: "No accounts yet",
                                message: "Add a Claude account in Accounts to see its limits here.")
            e.frame = bounds
            e.autoresizingMask = [.width, .height]
            addSubview(e)
            empty = e
        }
        for b in blocks {
            for l in b.lines {
                let bar = MProgressBar((l.limit?.percent ?? 0) / 100, tone: .usage)
                addSubview(bar)
                bars.append(bar)
            }
        }
        needsLayout = true
        needsDisplay = true
        superview?.superview?.superview?.needsLayout = true   // the sheet re-fits
    }

    /// Walks the rows: calls `header` for each account row and `line` for each limit row, with their rects.
    private func walk(header: (Block, NSRect) -> Void, line: (Line, NSRect, Int) -> Void) {
        // Rows start on the sheet title's line (MSheet.bodyInset); top and bottom keep 16.
        let p = DT.Space.s16, x = MSheet.bodyInset, w = bounds.width - x * 2
        var y = p, i = 0
        for (n, b) in blocks.enumerated() {
            if n > 0 { y += DT.Space.s12 * 2 + DT.Space.hairline }
            header(b, NSRect(x: x, y: y, width: w, height: Self.headerH))
            y += Self.headerH
            for l in b.lines {
                line(l, NSRect(x: x, y: y, width: w, height: Self.lineH), i)
                y += Self.lineH
                i += 1
            }
        }
    }

    override func layout() {
        super.layout()
        walk(header: { _, _ in }, line: { _, r, i in
            let x = r.minX + Self.titleW + DT.Space.s8
            let right = r.maxX - Self.trailingW - DT.Space.s8
            self.bars[i].frame = NSRect(x: x, y: r.midY - DT.Size.progress / 2, width: max(0, right - x), height: DT.Size.progress)
        })
    }

    override func draw(_ dirtyRect: NSRect) {
        // Blocks are set apart by the space between them only (DESIGN.md §3b: no lines inside a sheet).
        walk(header: { b, r in
            let d = DT.Size.avatar
            MAvatar.draw(initial: MAvatar.initial(b.account), color: DT.color(for: b.account),
                         in: NSRect(x: r.minX, y: r.midY - d / 2, width: d, height: d))
            let noteW = MDraw.text(b.note, in: NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height),
                                   font: DT.font(.footnote), color: DT.muted, align: .right)
            let nx = r.minX + d + DT.Space.s8
            MDraw.text(b.account.displayName, in: NSRect(x: nx, y: r.minY, width: max(0, r.maxX - noteW - DT.Space.s8 - nx), height: r.height),
                       font: DT.font(.body, .medium), color: DT.text)
        }, line: { l, r, _ in
            MDraw.text(l.title, in: NSRect(x: r.minX, y: r.minY, width: Self.titleW, height: r.height), font: DT.font(.footnote), color: DT.muted)
            let colX = r.maxX - Self.trailingW
            let pct = l.limit.map { "\(Int($0.percent.rounded()))%" } ?? "–"
            let reset = l.limit?.resetsAt.map { "resets in \(Fmt.until($0))" } ?? ""
            // Tabular digits: the countdown and the value don't jitter as they tick (V11 #26). QA R-6: the
            // value has its own fixed, right-aligned slot, so it sits in the same place on every row whatever
            // the reset text's length; the reset time takes the slot after it.
            MDraw.text(pct, in: NSRect(x: colX, y: r.minY, width: Self.pctW, height: r.height),
                       font: DT.tabular(.footnote), color: DT.textSecondary, align: .right)
            if !reset.isEmpty {
                MDraw.text(reset, in: NSRect(x: colX + Self.pctW + DT.Space.s8, y: r.minY, width: Self.resetW, height: r.height),
                           font: DT.tabular(.footnote), color: DT.muted, align: .right)
            }
        })
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? {
        blocks.map { b in
            b.account.displayName + ": " + b.lines.map { "\($0.title) \($0.limit.map { "\(Int($0.percent.rounded()))%" } ?? "no data")" }.joined(separator: ", ")
        }.joined(separator: "; ")
    }
}
