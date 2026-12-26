import AppKit

// The Files page with room (docs/redesign/HANDOVER.md, "Panel, wide"): the tree at the left and the chosen file beside it.
// What shows the file is Preview's own page (PreviewPage), told that it stands beside a list; what is here is the edge
// between the two, and what the two pages have to say to each other.

// MARK: - The edge between the tree and the file

/// A hairline that can be dragged. The tree's width is the person's, one for all projects.
@MainActor final class FilesSplit {
    static let usual: CGFloat = 300, least: CGFloat = 220, most: CGFloat = 520
    /// The file never has less.
    static let leastFile: CGFloat = 420
    private static let key = "akari.files.tree"

    let line = BoxView(fill: DT.rule), edge = ResizeEdge("File list width")
    /// 0: the usual one.
    private var own = CGFloat(UserDefaults.standard.double(forKey: FilesSplit.key))
    private var held: CGFloat = 0, gives: CGFloat = 0, room: CGFloat = 0
    /// The width changed; `was`: put back by itself, from there.
    var onChange: ((_ was: CGFloat?) -> Void)?

    static func width(_ own: CGFloat, in room: CGFloat) -> CGFloat {
        max(least, min(own > 0 ? own : usual, most, room - leastFile)).rounded()
    }
    func width(in room: CGFloat) -> CGFloat { self.room = room; return Self.width(own, in: room) + gives }

    init() {
        edge.onBegin = { [weak self] in if let self { self.held = Self.width(self.own, in: self.room) } }
        edge.onDrag = { [weak self] dx, _ in
            guard let self else { return }
            let want = self.held + dx, least = Self.least, most = min(Self.most, self.room - Self.leastFile)
            self.own = max(least, min(most, want))
            self.gives = ResizeEdge.soft(want, least, most) - self.own
            self.edge.room = want >= most ? .less : want <= least ? .more : .both
            self.onChange?(nil)
        }
        edge.onEnd = { [weak self] in self?.settle(self?.own ?? 0) }
        edge.onReset = { [weak self] in self?.settle(0) }
    }
    private func settle(_ next: CGFloat) {
        let was = Self.width(own, in: room) + gives
        own = next.rounded(); gives = 0
        UserDefaults.standard.set(Double(own), forKey: Self.key)
        onChange?(was)
    }
}

// MARK: - What the two say to each other

/// Preview's page beside a list of files: what it asks the list.
@MainActor struct PreviewBeside {
    /// What git and Claude say about the file, as at the end of its row.
    var marks: (URL) -> FileMarks.Facts
    /// It is gone, and git still knows it.
    var isDeleted: (URL) -> Bool
    /// Git has something to show for it.
    var isChanged: (URL) -> Bool
    /// With nothing chosen: the file worth opening, if any.
    var suggestion: () -> URL?
    /// A file of the project shown.
    var holds: (URL) -> Bool
    var choose: (URL) -> Void
    var showChanges: (URL) -> Void
    /// The whole panel for it.
    var openAlone: (URL) -> Void
    /// The person closed the file: nothing is chosen any more.
    var closed: () -> Void
    /// Escape: the keyboard goes back to the list.
    var leave: () -> Void
}

/// Which file it is: its folder quietly, its name, and its marks right behind.
@MainActor final class PreviewName: NSView {
    var place = "" { didSet { if place != oldValue { needsDisplay = true } } }
    var facts: FileMarks.Facts { get { marks.facts } set { marks.facts = newValue; marks.isHidden = newValue.isEmpty } }
    private let marks = FileMarks()
    private var shown = "", wide: CGFloat = 0

    init() { super.init(frame: .zero); addSubview(marks); setAccessibilityRole(.staticText) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    /// Takes as much of `room` as it needs, and says how much that is.
    func fit(_ all: CGFloat) -> CGFloat {
        let m = marks.intrinsicContentSize, end = marks.isHidden ? 0 : m.width + DT.Space.s12, room = max(0, all - end)
        // The whole path where it fits, else as much of its end as does.
        var parts = place.split(separator: "/", omittingEmptySubsequences: false).map(String.init), text = place
        while parts.count > 1, width(text) > room { parts.removeFirst(); text = parts.count == 1 ? parts[0] : "…/" + parts.joined(separator: "/") }
        let w = min(room, width(text))
        if text != shown || w != wide { shown = text; wide = w; needsDisplay = true }
        marks.frame = NSRect(x: w + DT.Space.s12, y: ((DT.Size.control - m.height) / 2).rounded(), width: m.width, height: m.height)
        return w + end
    }
    private func name(_ s: String) -> NSRange { let ns = s as NSString, n = ns.lastPathComponent as NSString; return NSRange(location: ns.length - n.length, length: n.length) }
    private func width(_ s: String) -> CGFloat {
        let r = name(s), ns = s as NSString
        return ceil(MType.width(ns.substring(to: r.location), DT.font(.body)) + MType.width(ns.substring(with: r), Self.strong)) + 1
    }
    private static var strong: NSFont { DT.font(.body, .medium) }
    override func draw(_ dirtyRect: NSRect) {
        _ = MDraw.words(shown, marked: [name(shown)], in: NSRect(x: 0, y: 0, width: wide, height: bounds.height), font: DT.font(.body), strong: Self.strong, color: DT.ink3, markedColor: DT.ink)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityLabel() -> String? { [place, facts.spoken].compactMap { $0 }.joined(separator: ", ") }
}
