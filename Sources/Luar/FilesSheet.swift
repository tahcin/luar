import AppKit

// The Files page in the new look (docs/redesign/prototype/app.js, `VIEW.files`): what is drawn, and the counts of
// changed lines. Everything the page does is FilesPage's (FileExplorer.swift), for both looks.

// MARK: - The page

/// The folder's name, "Find a file" and the tree under each other. The name and the field stay where they are while the
/// tree scrolls, so the field is always at hand. Clear: the panel's paper is behind it.
@MainActor final class FilesSheet: NSView {
    let title = FilesTitle()
    /// Only there when Claude changed something in this project.
    let touched: MButton
    private let search: NSView, scroll: NSScrollView, outline: FilesOutline, empty: NSView
    private let edge = MScrollEdge()

    /// No folder at all: nothing but the words that say so.
    var hasFolder = false { didSet { if hasFolder != oldValue { sync() } } }
    /// An empty folder has nothing to find.
    var hasFiles = true { didSet { if hasFiles != oldValue { sync() } } }
    /// With room the chosen file stands beside the tree. The page says what that is when it is first needed.
    private(set) var isWide = false
    var makeFile: (() -> NSView)?
    var onWide: ((Bool) -> Void)?
    private var isRoomy = false
    private var file: NSView?
    private let split = FilesSplit()
    var showsTouched = false { didSet { if showsTouched != oldValue { sync(); if showsTouched { MMotion.appear(touched) } } } }

    init(search: NSView, scroll: NSScrollView, outline: FilesOutline, empty: NSView, touched: MButton) {
        self.search = search; self.scroll = scroll; self.outline = outline; self.empty = empty; self.touched = touched
        super.init(frame: .zero)
        touched.isFocusable = true
        let dot = FileMarks()   // the same dot as in the rows: it says what they mean
        dot.facts.touched = true
        dot.setFrameSize(dot.intrinsicContentSize)
        touched.lead = dot
        for v in [title, touched, search, scroll, empty, edge, split.line, split.edge] as [NSView] { addSubview(v) }
        split.line.isHidden = true; split.edge.isHidden = true
        split.onChange = { [weak self] was in
            guard let self else { return }
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
            guard let was, self.isWide else { return }
            // It gave a little at its end, or goes back to its own width.
            let by = was - self.split.line.frame.minX
            for v in [self.file, self.split.line].compactMap({ $0 }) { MMotion.arriveFrom(v, dx: by, duration: DT.Motion.panel) }
        }
        edge.track(scroll)
        sync()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func sync() {
        title.isHidden = !hasFolder
        search.isHidden = !hasFolder || !hasFiles
        touched.isHidden = !hasFolder || !showsTouched
        edge.isHidden = search.isHidden
        needsLayout = true
        turn()
    }

    /// One column or two, by the width there is; an empty folder has nothing to choose from.
    private func turn() {
        isRoomy = PanelSpan.files.holds(bounds.width, isRoomy)
        let on = isRoomy && hasFolder && hasFiles
        guard on != isWide else { return }
        isWide = on
        if on, file == nil, let v = makeFile?() {
            v.translatesAutoresizingMaskIntoConstraints = true
            v.autoresizingMask = []
            v.wantsLayer = true
            addSubview(v, positioned: .below, relativeTo: split.line)
            file = v
        }
        for v in [file, split.line, split.edge].compactMap({ $0 }) { v.isHidden = !on }
        // The strip that takes hold of the edge has the last of the margin, the knob the rest.
        outline.endInset = on ? SidePanel.rowInset - ResizeEdge.reach : nil
        needsLayout = true
        layoutSubtreeIfNeeded()
        onWide?(on)
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); turn() }

    private static let long = "Touched by Claude", short = "By Claude"

    override func layout() {
        super.layout()
        let all = isWide ? split.width(in: bounds.width) : bounds.width
        let left = SidePanel.textInset, width = max(0, min(SidePanel.measure, all - left * 2)), high = DT.line(DT.pageTitle().pointSize)
        var y = DT.Space.s8
        var room = width
        if !touched.isHidden {
            // The name comes first: the button says less before the name fades.
            let pad = DT.Space.s8
            touched.title = Self.long
            if title.natural + touched.intrinsicContentSize.width > width { touched.title = Self.short; touched.accessibilityText = Self.long }
            let s = touched.intrinsicContentSize
            // its words, not its ground, end where the counts end
            touched.frame = NSRect(x: left + width + pad - s.width, y: y + ((high - s.height) / 2).rounded(), width: s.width, height: s.height)
            room = max(0, touched.frame.minX - DT.Space.s8 - left)
        }
        title.frame = NSRect(x: left, y: y, width: min(room, title.natural), height: high)
        y += high + DT.Space.s12
        if hasFolder, hasFiles {
            search.frame = NSRect(x: left, y: y, width: width, height: DT.Size.field)
            y += DT.Size.field + DT.Space.s8
        }
        if !hasFolder { y = 0 }
        edge.frame = NSRect(x: left, y: y - DT.Space.hairline, width: width, height: DT.Space.hairline)
        let rest = NSRect(x: 0, y: y, width: all, height: max(0, bounds.height - y))
        let tree = isWide ? NSRect(x: 0, y: y, width: all - ResizeEdge.reach, height: rest.height) : rest
        if scroll.frame != tree { scroll.frame = tree }
        empty.frame = rest
        if isWide {
            let r = NSRect(x: all, y: 0, width: DT.Space.hairline, height: bounds.height), f = NSRect(x: all + r.width, y: 0, width: max(0, bounds.width - all - r.width), height: bounds.height)
            if split.line.frame != r { split.line.frame = r }
            if let file, file.frame != f { file.frame = f }
            let e = NSRect(x: all - ResizeEdge.reach, y: 0, width: ResizeEdge.reach * 2, height: bounds.height)
            if split.edge.frame != e { split.edge.frame = e; split.edge.look() }
        }
        if outline.rowHeight != DT.Size.row { outline.rowHeight = DT.Size.row }
    }
}

/// The folder's name: 28 bold. What the old header said beside it (the path, the branch, how much changed) is its tip;
/// a right click has what can be done with the folder.
@MainActor final class FilesTitle: MInteractiveView {
    var text = "" { didSet { if text != oldValue { accessibilityText = text; needsDisplay = true; superview?.needsLayout = true } } }
    var onMenu: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        isFocusable = false
        accessibilityRoleValue = .staticText
    }
    required init?(coder: NSCoder) { fatalError() }
    var natural: CGFloat { ceil(MType.line(text, DT.pageTitle()).width) }
    override var intrinsicContentSize: NSSize { NSSize(width: natural, height: DT.line(DT.pageTitle().pointSize)) }
    override func hoverChanged() {}
    override func draw(_ dirtyRect: NSRect) { MDraw.words(text, in: bounds, font: DT.pageTitle(), color: DT.ink, overflow: .fade) }
    override func menu(for event: NSEvent) -> NSMenu? { onMenu?(); return nil }
    override func accessibilityPerformShowMenu() -> Bool { onMenu?(); return onMenu != nil }
    override func accessibilityValue() -> Any? { text }
    override func accessibilityHelp() -> String? { toolTip }
}

// MARK: - What stands at the end of a row

/// A dot where Claude was, a quiet word where a count of lines can't say it, and the lines added and removed.
@MainActor final class FileMarks: MInteractiveView {
    struct Facts: Equatable {
        var touched = false
        var word: String?
        var added = 0, removed = 0
        /// The same in a sentence, for the tip and for VoiceOver.
        var spoken: String?
        var isEmpty: Bool { !touched && word == nil && added == 0 && removed == 0 }
    }
    var facts = Facts() {
        didSet {
            guard facts != oldValue else { return }
            toolTip = facts.spoken
            invalidateIntrinsicContentSize()
            superview?.needsLayout = true
            needsDisplay = true
        }
    }
    override init(frame: NSRect) { super.init(frame: frame); isFocusable = false }
    required init?(coder: NSCoder) { fatalError() }

    private static let dot: CGFloat = 5, gap = DT.Space.s8
    private var font: NSFont { DT.font(.footnote) }
    private var counts: CGFloat { MChangeCount.width(facts.added, facts.removed) }
    private var word: CGFloat { facts.word.map { ceil(MType.line($0, font).width) } ?? 0 }
    override var intrinsicContentSize: NSSize {
        let parts = [facts.touched ? Self.dot : 0, word, counts].filter { $0 > 0 }
        return NSSize(width: parts.reduce(0, +) + Self.gap * CGFloat(max(0, parts.count - 1)), height: DT.Space.s16)
    }
    override func hoverChanged() {}
    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        if facts.touched {
            DT.ink.setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: (bounds.height - Self.dot) / 2, width: Self.dot, height: Self.dot)).fill()
            x += Self.dot + Self.gap
        }
        if let w = facts.word {
            MDraw.words(w, in: NSRect(x: x, y: 0, width: word + 1, height: bounds.height), font: font, color: DT.ink3)
            x += word + Self.gap
        }
        if counts > 0 { MChangeCount.paint(facts.added, facts.removed, in: NSRect(x: x, y: 0, width: counts, height: bounds.height)) }
    }
    /// The row says it.
    override func isAccessibilityElement() -> Bool { false }
}

// MARK: - Counting lines

/// Lines added and removed in a file since the last commit.
struct FileLines: Equatable {
    var added = 0, removed = 0
    static func + (a: FileLines, b: FileLines) -> FileLines { FileLines(added: a.added + b.added, removed: a.removed + b.removed) }
}

/// Reads them: git for what it knows, the files themselves for new ones. Waits for both, so never on the main thread.
enum FilesCount {
    /// More new files than this (a folder just unpacked) and the rest go without a count.
    private static let most = 400, largest = 1 << 20

    private struct Seen { let size: Int, at: Date, lines: Int }
    private static let seen = Locked<[String: Seen]>([:])

    /// By path from the root: every changed file, also those with nothing to count (a picture, a mode).
    static func read(root: String, status: Git.Status) -> [String: FileLines] {
        var out: [String: FileLines] = [:]
        let changes = status.changes
        if changes.contains(where: { $0.kind != .untracked }) {
            for s in Git.numstat(root: root, base: Git.base(root: root, hasHead: status.hasHead)) ?? [] {
                out[s.path] = FileLines(added: s.added ?? 0, removed: s.removed ?? 0)
            }
        }
        let new = changes.filter { $0.kind == .untracked }
        guard !new.isEmpty else { return out }
        var paths = new.filter { !$0.isDirectory }.map(\.path)
        if new.contains(where: \.isDirectory) {
            let r = Git.run(["ls-files", "--others", "--exclude-standard", "-z"], in: root, timeout: 15)
            if r.ok { paths = Git.fields(r.out) }
        }
        let known = seen.get()
        var kept: [String: Seen] = [:]
        for (i, p) in paths.enumerated() {
            out[p] = FileLines()
            guard i < most else { continue }
            let full = root + "/" + p
            guard let a = try? FileManager.default.attributesOfItem(atPath: full), a[.type] as? FileAttributeType == .typeRegular,
                  let size = (a[.size] as? NSNumber)?.intValue, size <= largest, let at = a[.modificationDate] as? Date else { continue }
            let now: Seen
            if let k = known[full], k.size == size, k.at == at { now = k } else {
                guard let d = FileManager.default.contents(atPath: full) else { continue }
                now = Seen(size: size, at: at, lines: lines(d))
            }
            kept[full] = now
            out[p] = FileLines(added: now.lines)
        }
        seen.set(kept)
        return out
    }

    /// As git counts them: a last line without its end is a line too. A file that isn't text has none.
    static func lines(_ d: Data) -> Int {
        guard !d.isEmpty, !d.prefix(8000).contains(0) else { return 0 }
        return d.reduce(0) { $1 == 10 ? $0 + 1 : $0 } + (d.last == 10 ? 0 : 1)
    }
}
