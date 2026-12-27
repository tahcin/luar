import AppKit

// What's new: the page of Settings with every version of the app, newest first (Story.swift has what it says). Under the
// picture a few numbers, then the versions on one string: the newest lies open, the others are a line each and open in
// their place. A version that is open has its lantern lit.

/// How long it has been going on and what came of it.
@MainActor
final class SettingsStoryNumbers: SettingsRowView {
    private let all: [BigNumber]
    override init(_ e: SettingsEntry, _ page: SettingsSheet) {
        let since = Story.versions.last?.when ?? ""
        all = Story.numbers(Story.versions, now: Date()).map { n, word in
            let c = n < 10_000 ? ActivityFmt.int(n) : ActivityFmt.int(Int((Double(n) / 1000).rounded())), unit = n < 10_000 ? "" : "K"
            return BigNumber([(c, unit)], word, tip: word.hasPrefix("day") ? "Since \(since)" : word == "lines of code" ? "\(ActivityFmt.int(n)) lines of Swift" : nil)
        }
        super.init(e, page)
        all.forEach(addSubview)
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("In numbers")
    }
    required init?(coder: NSCoder) { fatalError() }
    override func height(_ width: CGFloat) -> CGFloat { BigNumber.height }
    /// As in Activity: the first begins at the left edge, the last ends at the right one, the same room between them.
    override func layout() {
        super.layout()
        let w = all.map(\.intrinsicContentSize.width), gap = (bounds.width - w.reduce(0, +)) / CGFloat(max(1, all.count - 1))
        var x: CGFloat = 0
        for (n, wide) in zip(all, w) { n.frame = NSRect(x: x.rounded(), y: 0, width: wide, height: BigNumber.height); x += wide + max(DT.Space.s8, gap) }
    }
}

@MainActor
final class SettingsStoryRow: SettingsRowView {
    /// The ones somebody opened, until the sheet has gone.
    private(set) static var open: Set<String> = []
    static func unfold(_ v: [StoryVersion]) { open.formUnion(v.map(\.id)) }
    static func forget() { open = [] }

    let version: StoryVersion
    private let isNewest: Bool, isLast: Bool
    private let lamp: LanternView, head: Head
    private var text: Text?
    /// Folded, but one still sees some of it.
    private var leaving: Text?
    var isOpen: Bool { text != nil }

    init(_ e: SettingsEntry, _ page: SettingsSheet, _ v: StoryVersion) {
        version = v
        isNewest = v == Story.versions.first; isLast = v == Story.versions.last
        lamp = LanternView(isNewest || Self.open.contains(v.id) ? .working : .idle, size: isNewest ? 28 : 16)
        head = Head(v, isNewest)
        super.init(e, page)
        lamp.setAccessibilityElement(false)
        addSubview(head); addSubview(lamp)
        if isNewest || Self.open.contains(v.id) { let t = Text(v); text = t; addSubview(t); rest = t.takeRest() }
        if !isNewest { head.fold.set(open: isOpen, animated: false); head.onClick = { [weak self] in self?.turn() } }
        head.show(open: isOpen)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func turn() {
        let now = !isOpen
        if now { Self.open.insert(version.id) } else { Self.open.remove(version.id) }
        let mine = frame, after = (superview?.subviews ?? []).filter { $0 !== self && $0.frame.minY > mine.minY }, were = after.map(\.frame.minY)
        head.fold.set(open: now, animated: true)
        head.show(open: now)
        lamp.set(now ? .working : .idle)
        let t = text ?? leaving ?? Text(version), was = mine.height
        t.takeRest().forEach { $0() }
        if t.superview !== self { addSubview(t) }
        (text, leaving) = now ? (t, nil) : (nil, t)
        onResize?()
        layoutSubtreeIfNeeded()
        // only as much of it is seen as the next version has made room for: never words over words
        t.uncover(now, by: abs(height(bounds.width) - was)) { [weak self, weak t] in
            guard let self, let t, self.leaving === t else { return }
            self.leaving = nil
            t.removeFromSuperview()
        }
        for (v, y) in zip(after, were) where v.superview != nil { MMotion.arriveFrom(v, dy: y - v.frame.minY, duration: DT.Motion.step) }
        needsDisplay = true
    }
    func unfold() { if !isOpen { turn() } }
    /// Made ahead of the click, and opened from somewhere else meanwhile.
    override func sync() { if !isNewest, isOpen != Self.open.contains(version.id) { turn() } }
    #if DEBUG
    var press: MInteractiveView { head }
    #endif

    // MARK: Where everything stands

    private static let string: CGFloat = 14, left: CGFloat = 44
    /// Its first line, which lights up when somebody came for it.
    var topLine: NSRect { NSRect(x: Self.left - DT.Space.s12, y: 0, width: bounds.width - Self.left + DT.Space.s24, height: top) }
    private var top: CGFloat { isNewest ? 38 : 40 }
    override func height(_ width: CGFloat) -> CGFloat { top + (text.map { $0.height(width - Self.left) + (isLast ? 0 : isNewest ? DT.Space.s24 : DT.Space.s16) } ?? 0) }
    override func layout() {
        super.layout()
        let w = bounds.width
        head.frame = NSRect(x: Self.left - DT.Space.s12, y: 0, width: w - Self.left + DT.Space.s24, height: top)
        let z = lamp.size
        lamp.frame = NSRect(x: Self.string - z / 2, y: isNewest ? 5 : (top - z) / 2, width: z, height: z)
        if let text { text.frame = NSRect(x: Self.left, y: top, width: w - Self.left, height: text.height(w - Self.left)) }
    }
    /// The string they hang on, from the newest down to the first; it runs behind every lantern but not through it.
    override func draw(_ dirtyRect: NSRect) {
        DT.wire.setFill()
        let x = Self.string - 0.75, from = lamp.frame.maxY + 1
        if !isNewest { NSRect(x: x, y: 0, width: 1.5, height: lamp.frame.minY - 1).fill() }
        if !isLast { NSRect(x: x, y: from, width: 1.5, height: bounds.height - from).fill() }
    }

    /// Number and name, the day, and the mark that says it opens.
    fileprivate final class Head: MInteractiveView {
        let version: StoryVersion, isNewest: Bool
        let fold = MFoldMark(tint: DT.ink3)
        /// Open, it says the time as well.
        private var isOpen = false
        init(_ v: StoryVersion, _ newest: Bool) {
            version = v; isNewest = newest
            super.init(frame: .zero)
            isFocusable = !newest
            accessibilityRoleValue = newest ? NSAccessibility.Role(rawValue: "AXHeading") : .disclosureTriangle
            let n = v.parts.map { "\($0.lines.count) \($0.name.lowercased())" }.joined(separator: ", ")
            accessibilityText = [v.number.map { "Version \($0)" }, v.name, v.when, n].compactMap { $0 }.joined(separator: ", ")
            if !newest { addSubview(fold) }
        }
        required init?(coder: NSCoder) { fatalError() }
        func show(open: Bool) {
            if isOpen != open { MMotion.crossfade(self); isOpen = open; needsDisplay = true }
            if !isNewest { setAccessibilityExpanded(open) }
        }
        override func stateWash() -> DT.Wash? { !isActionable ? nil : looksPressed ? .pressed : isHovered ? .hover : nil }
        override func hoverChanged() { if !washIsLayer { super.hoverChanged() } }
        override func layout() { super.layout(); fold.frame = NSRect(x: bounds.width - DT.Space.s12 - 12, y: (bounds.height - 12) / 2, width: 12, height: 12) }
        override func draw(_ dirtyRect: NSRect) {
            if !washIsLayer, let w = stateWash() { MDraw.shape(bounds, radius: DT.Radius.control, fill: w.color) }
            var x = DT.Space.s12
            let day = isOpen ? version.dayAndTime : version.day, small = DT.font(.footnote), dw = MType.width(day, small) + 1, right = bounds.width - DT.Space.s12 - (isNewest ? 0 : 12 + DT.Space.s8)
            if isNewest {
                // number, name and day on one line of writing
                let big = DT.number(), body = DT.font(.body, .medium), l = MType.line(version.number ?? version.name, big), at = MType.baseline(l, top: 0, height: 34)
                func y(_ f: NSFont) -> CGFloat { at - MType.baseline(MType.line("0", f), top: 0, height: DT.line(f.pointSize)) }
                MDraw.words(version.number ?? version.name, in: NSRect(x: x, y: 0, width: min(l.width + 1, right - x - dw), height: 34), font: big, color: DT.ink)
                x += l.width + DT.Space.s12
                if version.number != nil { MDraw.words(version.name, in: NSRect(x: x, y: y(body), width: max(0, right - dw - DT.Space.s12 - x), height: DT.line(body.pointSize)), font: body, color: DT.ink, overflow: .fade) }
                MDraw.words(day, in: NSRect(x: right - dw, y: y(small), width: dw, height: DT.line(small.pointSize)), font: small, color: DT.ink3)
                return
            }
            if let n = version.number {
                let f = DT.tabular(.body, .semibold), w = MType.width(n, f)
                MDraw.words(n, in: NSRect(x: x, y: 0, width: w + 1, height: bounds.height), font: f, color: DT.ink)
                x += w + DT.Space.s8
            }
            MDraw.words(version.name, in: NSRect(x: x, y: 0, width: right - dw - DT.Space.s12 - x, height: bounds.height), font: DT.font(.body, version.number == nil ? .medium : .regular), color: DT.ink, overflow: .fade)
            MDraw.words(day, in: NSRect(x: right - dw, y: 0, width: dw, height: bounds.height), font: small, color: DT.ink3)
        }
    }

    /// Its sentence, then what was added, changed and fixed: the word once at the left, the lines beside it, each with a dot.
    fileprivate final class Text: SettingsFlat {
        private let line: MWords, parts: [(name: MWords, lines: [MWords])]
        init(_ v: StoryVersion) {
            line = MWords(v.line, font: DT.font(.body), color: DT.ink2)
            parts = v.parts.map { p in
                (MWords(p.name, font: DT.font(.body), color: DT.ink3), p.lines.map { l in
                    let w = MWords(l, font: DT.font(.body))
                    w.setAccessibilityLabel("\(p.name): \(l)")
                    return w
                })
            }
            super.init(frame: .zero)
            wantsLayer = true
            addSubview(line)
            rest = parts.map { p in { [unowned self] in p.name.setAccessibilityElement(false); addSubview(p.name); p.lines.forEach(addSubview); needsDisplay = true } }
        }
        private var rest: [() -> Void] = []
        /// Its groups of lines, still to be put on it.
        func takeRest() -> [() -> Void] { defer { rest = [] }; return rest }
        required init?(coder: NSCoder) { fatalError() }
        /// Its lower edge comes down with what stands below it, and goes up with it again; turned round halfway the two ways add
        /// up, as those of the rows do.
        func uncover(_ on: Bool, by room: CGFloat, then: @escaping () -> Void) {
            guard MMotion.canAnimate(self), !MMotion.reduceMotion, let layer else { layer?.mask = nil; if on { MMotion.appear(self) }; return then() }
            let m = layer.mask ?? CALayer()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            m.backgroundColor = .black
            m.anchorPoint = .zero
            m.frame = CGRect(x: 0, y: 0, width: bounds.width, height: on ? room : 0)
            layer.mask = m
            CATransaction.commit()
            ways += 1
            let mine = ways
            MMotion.run(m, "bounds.size.height", from: Double(on ? -room : room), to: 0, duration: DT.Motion.step, additive: true, key: "story.\(mine)") { [weak self] in
                guard let self, self.ways == mine else { return }
                if on { self.layer?.mask = nil }
                then()
            }
        }
        private var ways = 0
        /// The words at the left, all as wide as the widest.
        private static var column: CGFloat { ceil(["Added", "Changed", "Fixed"].map { MType.width($0, DT.font(.body)) }.max()!) + DT.Space.s24 }
        /// From where a line's dot begins to its first letter; a line that wraps goes on under that letter.
        private static let dot: CGFloat = 4, indent: CGFloat = DT.Space.s16
        private func walk(_ width: CGFloat, _ put: (NSView, NSRect) -> Void) -> CGFloat {
            var y: CGFloat = 0
            let high = DT.line(line.font.pointSize)
            if !line.text.isEmpty { let h = line.size(within: width).height; put(line, NSRect(x: 0, y: y, width: width, height: h)); y += h + DT.Space.s16 }
            for (i, p) in parts.enumerated() {
                if i > 0 { y += DT.Space.s16 }
                put(p.name, NSRect(x: 0, y: y, width: Self.column, height: high))
                for (n, v) in p.lines.enumerated() {
                    let h = v.size(within: width - Self.column - Self.indent).height
                    put(v, NSRect(x: Self.column + Self.indent, y: y, width: width - Self.column - Self.indent, height: h))
                    y += h + (n == p.lines.count - 1 ? 0 : DT.Space.s6)
                }
            }
            return y
        }
        /// In the middle of the line's first row.
        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            DT.ink3.setFill()
            let high = DT.line(line.font.pointSize), z = Self.dot
            for w in parts.flatMap(\.lines) where w.superview === self { NSBezierPath(ovalIn: NSRect(x: w.frame.minX - Self.indent, y: w.frame.minY + (high - z) / 2, width: z, height: z)).fill() }
        }
        func height(_ width: CGFloat) -> CGFloat { walk(width) { _, _ in } }
        override func layout() {
            super.layout()
            _ = walk(bounds.width) { v, r in if let w = v as? MWords, w.maxWidth != r.width { w.maxWidth = r.width }; v.frame = r }
        }
    }
}
