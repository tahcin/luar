import Foundation

// What fits beside what in the new window: the sidebar, one to four panes, the side panel. Decided in this one place,
// in this order (docs/redesign/HANDOVER.md, "Panes and room"; `room`, `plan` and `fitGrid` in the prototype):
//
//   1. No pane is narrower than 360, and none is ever covered.
//   2. The side panel steps aside before a pane beside it gets thin (430 each), and comes back when there is room.
//   3. When two columns still do not fit, the sidebar folds to its rail, and unfolds again afterwards.
//   4. What is opened by hand always opens. If there is no room for everything it stands beside the pane you are in, and
//      the others return when it closes. If there isn't even room for that one, it stands instead of it until it closes.
//      A shell on its own has the panel only while it was asked for: it has no plan and no answers to show.
//   5. In a small window (under 1080) the panel gives way to a session that is waiting, so its question has the width.
//
// Plain values: nothing here looks at a view, so `--pane-check` can ask it everything (PaneChecks.swift).

extension RoomAsk {
    static let pane: CGFloat = 360
    /// Each pane beside a panel nobody asked for just now.
    static let easy: CGFloat = 430
    /// Three on top of each other need this much each. A divider can be dragged to `lowest`.
    static let short: CGFloat = 220, lowest: CGFloat = 160
    static let panelLeast: CGFloat = 400

    static func need(_ columns: Int) -> CGFloat { CGFloat(columns) * pane + CGFloat(columns - 1) * PaneGrid.line }

    /// Whether three columns, and three panes on top of each other, have room.
    var fitsThree: Bool { inner(folded: folded) >= Self.need(3) }
    var fitsStack: Bool { height >= 3 * Self.short }
}

extension StageRoom {
    /// THE rules. `columns` and `panes`: the grid it is about, there or only thought of.
    static func decide(_ ask: RoomAsk, columns n: Int, panes: Int) -> StageRoom {
        guard n > 0 else { return StageRoom(panelWidth: ask.panelWidth) }
        let folds = ask.folded ? [true] : ask.sideAsked ? [false] : [false, true]
        func tucked(_ fold: Bool) -> Bool { fold && !ask.folded }
        func beside(_ fold: Bool, _ least: CGFloat, solo: Bool) -> StageRoom? {
            let w = min(ask.panelWidth, ask.inner(folded: fold) - RoomAsk.gap - least)
            return w >= min(ask.panelWidth, RoomAsk.panelLeast) ? StageRoom(panel: true, tuck: tucked(fold), solo: solo, panelWidth: w) : nil
        }
        if ask.panelWanted, !(panes < 2 && ask.isShell && !ask.panelAsked), !(ask.isSmall && !ask.panelAsked && ask.wantsYou) {
            let first = ask.panelAsked || n < 2
            for f in first ? folds : [ask.folded] {
                if let r = beside(f, first ? RoomAsk.need(n) : CGFloat(n) * RoomAsk.easy, solo: false) { return r }
            }
            if ask.panelAsked, !ask.sideAsked {
                for f in folds { if let r = beside(f, RoomAsk.pane, solo: true) { return r } }
            }
            if ask.panelAsked {
                let f = folds.first { ask.inner(folded: $0) >= RoomAsk.panelLeast } ?? folds.last!
                return StageRoom(panel: true, tuck: tucked(f), solo: n > 1, covers: true, panelWidth: ask.panelWidth)
            }
        }
        for f in folds where ask.inner(folded: f) >= RoomAsk.need(n) { return StageRoom(tuck: tucked(f), panelWidth: ask.panelWidth) }
        return StageRoom(tuck: tucked(folds.last!), solo: n > 1, panelWidth: ask.panelWidth)
    }

    /// The sheet's rectangle in the window with this much room (y down).
    func sheet(_ ask: RoomAsk) -> CGRect {
        let inner = ask.inner(folded: ask.folded || tuck)
        return CGRect(x: ask.window.width - RoomAsk.gap - inner, y: RoomAsk.gap, width: max(0, inner - (panel && !covers ? panelWidth + RoomAsk.gap : 0)), height: max(0, ask.height))
    }
}

// MARK: - The grid

/// Where the panes stand: columns of stacked panes, four at most. Shares are weights: equal numbers, equal sizes.
struct PaneGrid: Equatable, Codable {
    enum Side: String { case left, right, above, below }

    private(set) var columns: [[UUID]] = []
    private(set) var widths: [CGFloat] = []
    private(set) var heights: [[CGFloat]] = []
    /// It had three equal columns until the window got too narrow for them, and has them again when it grows.
    private(set) var wasThree = false

    static let most = 4
    /// Between two panes there is a hairline and nothing else: they stand on one sheet.
    static let line: CGFloat = 1

    init(_ columns: [[UUID]] = []) { set(columns) }

    /// Column by column, top to bottom: the order panes are counted and stepped through in.
    var panes: [UUID] { columns.flatMap { $0 } }

    func place(of id: UUID) -> (column: Int, row: Int)? {
        for (c, col) in columns.enumerated() { if let r = col.firstIndex(of: id) { return (c, r) } }
        return nil
    }

    private mutating func set(_ next: [[UUID]]) {
        columns = next.filter { !$0.isEmpty }
        equalize()
    }
    mutating func equalize() {
        widths = columns.map { _ in 1 }
        heights = columns.map { $0.map { _ in 1 } }
    }

    /// Where `id` lands beside `next`. The second goes where you say; the third too, as a column of its own when three
    /// fit, otherwise in the column you split; the fourth always makes two by two. Unchanged when there are four already
    /// or `next` isn't here.
    func placing(_ id: UUID, _ side: Side, of next: UUID, three: Bool, stack: Bool) -> PaneGrid {
        var g = columns.map { $0.filter { $0 != id } }.filter { !$0.isEmpty }
        var all = g.flatMap { $0 }
        guard id != next, all.count < Self.most, let c = g.firstIndex(where: { $0.contains(next) }), let r = g[c].firstIndex(of: next) else { return self }
        let flat = side == .above || side == .below, after = side == .right || side == .below ? 1 : 0
        if all.count == 3 {
            if g.count == 2, let k = g.firstIndex(where: { $0.count == 1 }) {
                g[k].insert(id, at: k == c && side == .above ? 0 : 1)
                return PaneGrid(g)
            }
            all.insert(id, at: r + g[..<c].reduce(0) { $0 + $1.count } + after)
            return PaneGrid([[all[0], all[2]], [all[1], all[3]]])
        }
        if flat ? !(g[c].count > 1 && !stack) : g.count > 1 && !three { g[c].insert(id, at: r + after) } else { g.insert([id], at: c + after) }
        return PaneGrid(g)
    }

    /// The panes left share the room equally.
    mutating func remove(_ ids: Set<UUID>) {
        guard panes.contains(where: ids.contains) else { return }
        wasThree = false
        set(columns.map { $0.filter { !ids.contains($0) } })
    }

    /// `id` takes the place of `old`, which goes to where `id` was if it was on screen.
    mutating func put(_ id: UUID, inPlaceOf old: UUID) {
        guard let a = place(of: old), id != old else { return }
        let b = place(of: id)
        columns[a.column][a.row] = id
        if let b { columns[b.column][b.row] = old }
    }

    /// Three columns become one and two in a window that got too narrow, and three again when it grows. Three on top of
    /// each other become two columns when they would get too low.
    mutating func fit(three: Bool, stack: Bool) {
        guard panes.count == 3 else { wasThree = false; return }
        if columns.count == 3, !three { set([columns[0], columns[1] + columns[2]]); wasThree = true }
        else if columns.count == 2, wasThree, three { set(panes.map { [$0] }); wasThree = false }
        else if columns.count == 1, !stack { set([Array(columns[0][..<2]), Array(columns[0][2...])]) }
    }

    // MARK: Places

    /// Every pane's rectangle in `r` (y down), in the order of `panes`.
    func frames(in r: CGRect) -> [CGRect] {
        var out: [CGRect] = []
        for (c, x) in Self.spans(widths, r.width).enumerated() {
            for y in Self.spans(heights[c], r.height) { out.append(CGRect(x: r.minX + x.at, y: r.minY + y.at, width: x.size, height: y.size)) }
        }
        return out
    }

    struct Divider: Equatable {
        /// nil: between two columns; else between two panes of that column. It stands before `index`.
        let column: Int?
        let index: Int
        let rect: CGRect
    }
    func dividers(in r: CGRect) -> [Divider] {
        var out: [Divider] = []
        for (c, x) in Self.spans(widths, r.width).enumerated() {
            if c > 0 { out.append(Divider(column: nil, index: c, rect: CGRect(x: r.minX + x.at - Self.line, y: r.minY, width: Self.line, height: r.height))) }
            for (i, y) in Self.spans(heights[c], r.height).enumerated() where i > 0 {
                out.append(Divider(column: c, index: i, rect: CGRect(x: r.minX + x.at, y: r.minY + y.at - Self.line, width: x.size, height: Self.line)))
            }
        }
        return out
    }

    private static func spans(_ shares: [CGFloat], _ length: CGFloat) -> [(at: CGFloat, size: CGFloat)] {
        let sum = max(shares.reduce(0, +), 0.001), room = max(0, length - line * CGFloat(max(0, shares.count - 1)))
        var out: [(CGFloat, CGFloat)] = [], at: CGFloat = 0, gone: CGFloat = 0
        for (i, s) in shares.enumerated() {
            gone += s
            let end = i == shares.count - 1 ? length : (room * gone / sum + line * CGFloat(i)).rounded()
            out.append((at, max(0, end - at)))
            at = end + line
        }
        return out
    }

    /// Moves a divider to `p` (y down, in the space of `r`). It stops where a pane would get smaller than it may be.
    mutating func drag(_ column: Int?, _ index: Int, to p: CGPoint, in r: CGRect) {
        let flat = column != nil
        var w = column.map { heights[$0] } ?? widths
        guard w.indices.contains(index), index > 0 else { return }
        let s = Self.spans(w, flat ? r.height : r.width), start = s[index - 1].at, room = s[index].at + s[index].size - start
        guard room > 0 else { return }
        let least = min(0.5, ((flat ? RoomAsk.lowest : RoomAsk.pane) + Self.line) / room)
        let t = min(1 - least, max(least, ((flat ? p.y - r.minY : p.x - r.minX) - start) / room)), sum = w[index - 1] + w[index]
        w[index - 1] = sum * t
        w[index] = sum * (1 - t)
        if let column { heights[column] = w } else { widths = w }
    }
}

/// The panes as they were, for Back.
struct StageGrid: Equatable {
    var grid = PaneGrid()
    var focused: UUID?
    var isEmpty: Bool { grid.panes.isEmpty }
}
