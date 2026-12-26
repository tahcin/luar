import AppKit

// The rows of Overview and Tasks: what Claude did, on one string; its plan and its subagents, each on a cord
// (docs/redesign/prototype/app.css, `.mw-step`, `.mw-plan`, `.mw-hung`).

/// One pixel of string between two heights.
@MainActor private func string(_ x: CGFloat, _ from: CGFloat, _ to: CGFloat) {
    guard to > from else { return }
    DT.ink4.setFill()
    NSRect(x: x, y: from, width: 1, height: to - from).fill()
}

// MARK: - A step

/// One knot on the string: what Claude did in a few words, how it went, and behind it the command, the path or the lines.
@MainActor final class StepView: NSView, PanelFits {
    struct Facts: Equatable {
        var id = ""
        /// "Edited " and "queue.ts".
        var verb = "", thing = ""
        var end = "", added = 0, removed = 0
        var failed = false
        var body: [Line] = []
        struct Line: Equatable { var text: String; var kind = 0 }
    }
    var facts: Facts { didSet { if facts != oldValue { row.facts = facts; code?.lines = lines; needsLayout = true; needsDisplay = true } } }
    var isFirst = false, isLast = false
    private(set) var isOpen = false
    var onToggle: ((Bool) -> Void)?
    private let row = Row()
    private var code: MCodeBlock?

    init(_ f: Facts) {
        facts = f
        super.init(frame: .zero)
        row.facts = f
        row.onClick = { [weak self] in guard let self else { return }; self.onToggle?(!self.isOpen) }
        addSubview(row)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    private var lines: [(text: String, kind: MCodeBlock.Kind)] { facts.body.map { ($0.text, $0.kind == 1 ? .added : $0.kind == 2 ? .removed : .plain) } }

    func place(first: Bool, last: Bool) {
        guard first != isFirst || last != isLast else { return }
        isFirst = first; isLast = last
        row.isNewest = first
        needsDisplay = true
    }
    func open(_ on: Bool, animated: Bool) {
        guard on != isOpen else { return }
        isOpen = on
        row.mark(open: on, animated: animated)
        if on {
            let c = MCodeBlock(lines)
            code = c
            addSubview(c)
            if animated { MMotion.appear(c) }
        } else { code?.removeFromSuperview(); code = nil }
        needsLayout = true
        needsDisplay = true
    }

    private static var left: CGFloat { DT.Space.s24 + DT.Space.s12 }
    func height(within width: CGFloat) -> CGFloat {
        DT.Size.field + (code.map { DT.Space.s2 + $0.height(within: width - Self.left - DT.Space.s8) + DT.Space.s8 } ?? 0)
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        row.frame = NSRect(x: 0, y: 0, width: bounds.width, height: DT.Size.field)
        let w = bounds.width - Self.left - DT.Space.s8
        code?.frame = NSRect(x: Self.left, y: DT.Size.field + DT.Space.s2, width: w, height: code?.height(within: w) ?? 0)
    }
    override func draw(_ dirtyRect: NSRect) {
        let mid = DT.Size.field / 2
        string(17.5, isFirst ? mid : 0, isLast && !isOpen ? mid : bounds.height)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    private final class Row: MInteractiveView {
        var facts = Facts() { didSet { sync() } }
        var isNewest = false { didSet { if isNewest != oldValue { needsDisplay = true } } }
        private let fold = MFoldMark(tint: DT.ink3)
        private var sign: MSign?
        private var isOpen = false

        init() {
            super.init(frame: .zero)
            addSubview(fold)
        }
        required init?(coder: NSCoder) { fatalError() }

        private func sync() {
            if facts.failed, sign == nil { let s = MSign(.failed, size: DT.Size.lanternSmall); s.setAccessibilityElement(false); sign = s; addSubview(s) }
            if !facts.failed { sign?.removeFromSuperview(); sign = nil }
            fold.isHidden = facts.body.isEmpty
            let counts = facts.added + facts.removed > 0 ? "\(facts.added) added, \(facts.removed) removed" : ""
            accessibilityText = ([facts.verb + facts.thing, facts.end, counts].filter { !$0.isEmpty }).joined(separator: ", ")
            needsLayout = true
            needsDisplay = true
        }
        func mark(open: Bool, animated: Bool) { isOpen = open; fold.set(open: open, animated: animated); setAccessibilityExpanded(open) }
        override var isActionable: Bool { !facts.body.isEmpty }
        override func perform() { if isActionable { super.perform() } }
        override func stateWash() -> DT.Wash? { !isActionable ? nil : looksPressed ? .pressed : isHovered ? .hover : nil }
        override var focusRadius: CGFloat? { nil }

        override func layout() {
            super.layout()
            let z = fold.intrinsicContentSize
            fold.frame = NSRect(x: bounds.width - DT.Space.s8 - z.width, y: (bounds.height - z.height) / 2, width: z.width, height: z.height)
            if let sign { let k = sign.intrinsicContentSize; sign.frame = NSRect(x: 18 - k.width / 2, y: (bounds.height - k.height) / 2, width: k.width, height: k.height) }
        }
        override func draw(_ dirtyRect: NSRect) {
            let r = bounds, mid = r.midY
            if !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: DT.Radius.control, fill: w.color) }
            if showsFocus { MRow.innerRing(r) }
            let knot = NSRect(x: 14.5, y: mid - 3.5, width: 7, height: 7)
            DT.sheet.setFill()
            NSBezierPath(ovalIn: knot.insetBy(dx: -3, dy: -3)).fill()
            if sign == nil { (isNewest ? DT.ink : DT.ink3).setFill(); NSBezierPath(ovalIn: knot).fill() }
            var right = r.width - DT.Space.s8 - (facts.body.isEmpty ? 0 : DT.Size.fold + DT.Space.s8)
            if facts.added + facts.removed > 0 {
                let w = MChangeCount.width(facts.added, facts.removed)
                MChangeCount.paint(facts.added, facts.removed, in: NSRect(x: right - w, y: 0, width: w, height: r.height))
                right -= w + DT.Space.s8
            } else if !facts.end.isEmpty {
                let f = DT.tabular(.footnote), w = ceil(MType.line(facts.end, f).width)
                MDraw.words(facts.end, in: NSRect(x: right - w, y: 0, width: w, height: r.height), font: f, color: DT.ink3)
                right -= w + DT.Space.s8
            }
            var x = DT.Space.s8 + DT.Size.leadingSlot + DT.Space.s8   // on one line with the code under it and the subagents above
            if !facts.verb.isEmpty { x += MDraw.words(facts.verb, in: NSRect(x: x, y: 0, width: max(0, right - x), height: r.height), font: DT.font(.body), color: DT.ink2, overflow: .fade) }
            MDraw.words(facts.thing, in: NSRect(x: x, y: 0, width: max(0, right - x), height: r.height), font: DT.font(.body, .medium), color: DT.ink, overflow: .fade)
        }
    }
}

extension StepView.Facts {
    /// The last calls as steps, newest first. Several subagents started in a row are one step.
    static func of(_ steps: [SessionStep], in folder: String) -> [StepView.Facts] {
        var out: [StepView.Facts] = [], handed: [String] = []
        func short(_ p: String) -> String { InspectorModel.relativePath(p, to: folder) }
        func hand(_ id: String) {
            guard !handed.isEmpty else { return }
            out.append(StepView.Facts(id: id, verb: "Started ", thing: handed.count == 1 ? "a subagent" : "\(Say.lower(handed.count)) subagents", body: handed.map { Line(text: $0) }))
            handed = []
        }
        var first = ""
        for s in steps {
            if s.words.kind == .agent, let what = s.words.detail { if handed.isEmpty { first = s.id }; handed.append(what); continue }
            hand(first)
            var f = StepView.Facts(id: s.id)
            let said = s.line
            switch s.words.kind {
            case .read, .edit, .create:
                let cut = said.firstIndex(of: " ").map { said.index(after: $0) } ?? said.startIndex
                f.verb = String(said[..<cut]); f.thing = String(said[cut...])
            default: f.verb = said
            }
            if let c = s.change {
                f.added = c.added; f.removed = c.removed
                f.body = c.lines.map { Line(text: $0.text.isEmpty ? " " : $0.text, kind: $0.added ? 1 : 2) }
            } else if s.words.kind == .run, let d = s.words.detail {
                f.body = [Line(text: "$ " + d)] + s.output.map { Line(text: $0) }
            } else if let d = s.words.detail { f.body = [Line(text: d.hasPrefix("/") ? short(d) : d)] }
            switch s.state {
            case .failed: f.failed = true; f.end = s.note ?? "failed"; f.added = 0; f.removed = 0
            // A no and Esc in the middle of a command look the same in the transcript: "not allowed" was wrong half the time.
            case .refused: f.end = "you stopped it"; f.added = 0; f.removed = 0
            default: f.end = s.note ?? ""
            }
            out.append(f)
        }
        hand(first)
        return out.reversed()
    }
}

// MARK: - Subagents

/// Subagents hang on a cord of their own, with the small lantern. To look at, not to click.
@MainActor final class HelperCord: NSView, PanelFits {
    struct Helper: Equatable { var id, title, line: String; var state: LanternState?; var spoken = "" }
    /// Where the lantern stands: under the plan it is on the plan's cord.
    let slot: CGFloat
    private var rows: [String: Row] = [:], order: [Row] = []

    init(slot: CGFloat = DT.Size.leadingSlot) { self.slot = slot; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func show(_ list: [Helper]) {
        var next: [String: Row] = [:]
        MMotion.list(in: self) {
            order = list.map { h in
                let r = rows[h.id] ?? Row(slot: slot)
                r.helper = h
                next[h.id] = r
                if r.superview !== self { addSubview(r) }
                return r
            }
            for (k, r) in rows where next[k] !== r { r.removeFromSuperview() }
            rows = next
            place()
        }
        needsDisplay = true
    }
    func height(within width: CGFloat) -> CGFloat { CGFloat(order.count) * DT.Size.rowDouble }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
    override func layout() { super.layout(); place() }
    private func place() { for (i, r) in order.enumerated() { r.frame = NSRect(x: 0, y: CGFloat(i) * DT.Size.rowDouble, width: bounds.width, height: DT.Size.rowDouble) } }
    override func draw(_ dirtyRect: NSRect) {
        let h = DT.Size.rowDouble
        string(DT.Space.s8 + slot / 2 - 0.5, h / 2, (CGFloat(order.count) - 0.5) * h)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    private final class Row: NSView {
        let slot: CGFloat
        private var mark: NSView?
        var helper = Helper(id: "", title: "", line: "") {
            didSet {
                guard helper != oldValue else { return }
                if let s = helper.state, let l = mark as? LanternView { l.set(s) } else if mark == nil || (helper.state == nil) != (mark is MSign) {
                    mark?.removeFromSuperview()
                    let m: NSView = helper.state.map { LanternView($0, small: true) } ?? MSign(.failed, size: DT.Size.lanternSmall)
                    m.setAccessibilityElement(false)
                    mark = m
                    addSubview(m)
                }
                if helper.line != oldValue.line, helper.id == oldValue.id { MMotion.crossfade(self) }
                needsLayout = true
                needsDisplay = true
            }
        }
        init(slot: CGFloat) { self.slot = slot; super.init(frame: .zero); wantsLayer = true }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func layout() {
            super.layout()
            guard let mark else { return }
            let s = mark.intrinsicContentSize
            mark.frame = NSRect(x: DT.Space.s8 + (slot - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
        }
        override func draw(_ dirtyRect: NSRect) {
            DT.sheet.setFill()
            if let mark { mark.frame.insetBy(dx: 0, dy: -DT.Space.s2).fill() }
            let x = DT.Space.s8 + slot + (slot > DT.Size.leadingSlot ? DT.Space.s12 : DT.Space.s8), one = DT.line(DT.font(.body).pointSize)
            let top = ((bounds.height - one - DT.Space.s16) / 2).rounded(.down), w = max(0, bounds.width - x - DT.Space.s8)
            MDraw.words(helper.title, in: NSRect(x: x, y: top, width: w, height: one), font: DT.font(.body), color: DT.ink, overflow: .fade)
            MDraw.words(helper.line, in: NSRect(x: x, y: top + one, width: w, height: DT.Space.s16), font: DT.font(.footnote), color: DT.ink3, overflow: .fade)
        }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
        override func accessibilityLabel() -> String? { "Subagent: \(helper.title). \(helper.line)" }
    }

    /// Those that run, then the last ones that ended, `most` in all; and how many more there are.
    static func helpers(_ s: LiveSession?, most: Int = 6) -> (shown: [Helper], more: Int) {
        guard let s else { return ([], 0) }
        let all = PanelReader.shared.agents(s), lines = PanelData.feeds?.agentReadings(s.id) ?? [:]
        let list = all.enumerated().map { i, a -> Helper in
            let id = a.id ?? "\(a.title)|\(all.count - i)"
            if a.running { return Helper(id: id, title: a.title, line: a.id.flatMap { lines[$0]?.doing } ?? "Working", state: .working) }
            return Helper(id: id, title: a.title, line: a.failed ? "Failed" : a.state == "stopped" ? "Stopped" : "Done", state: a.failed ? nil : .seen)
        }
        let n = max(most, all.filter(\.running).count)
        return (Array(list.prefix(n)), max(0, list.count - n))
    }
}

// MARK: - The plan

/// Claude's own list on one cord: a tick for what is finished, a small ring for what comes, and at the step in hand the
/// session's lantern with what it is doing. When the plan advances, the lantern goes down the cord.
@MainActor final class PlanCord: NSView, PanelFits {
    struct Step: Equatable { var text: String; var status: TranscriptTask.Status }
    private(set) var steps: [Step] = []
    private var line = "", rows: [Row] = []
    let lantern = LanternView(.working, size: 28)
    private var beats = 0

    init() { super.init(frame: .zero); wantsLayer = true; lantern.setAccessibilityElement(false) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private var now: Int? { steps.firstIndex { $0.status == .inProgress } }

    func show(_ next: [Step], state: LanternState, line: String, beats: Int, animated: Bool) {
        let was = lantern.superview == nil ? nil : lantern.frame.minY, had = now
        let same = next == steps && line == self.line
        steps = next; self.line = line
        while rows.count > next.count { rows.removeLast().removeFromSuperview() }
        while rows.count < next.count { let r = Row(); addSubview(r, positioned: .below, relativeTo: lantern.superview === self ? lantern : nil); rows.append(r) }
        for (i, r) in rows.enumerated() { r.show(next[i], isNow: i == now, line: i == now ? line : "", index: i, of: next.count) }
        if now == nil { if lantern.superview != nil { MMotion.fadeAway(lantern) } } else if lantern.superview !== self { addSubview(lantern) }
        lantern.set(state, animated: animated)
        if beats > self.beats, animated { lantern.nudge() }
        self.beats = beats
        guard !same else { return }
        place()
        if animated, let was, had != now, now != nil, abs(was - lantern.frame.minY) > 1 { MMotion.arriveFrom(lantern, dy: was - lantern.frame.minY, duration: DT.Motion.move) }
        needsDisplay = true
    }

    func height(within width: CGFloat) -> CGFloat { rows.reduce(0) { $0 + $1.height(width) } }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
    override func layout() { super.layout(); place() }
    private func place() {
        var y: CGFloat = 0
        for (i, r) in rows.enumerated() {
            r.frame = NSRect(x: 0, y: y, width: bounds.width, height: r.height(bounds.width))
            if i == now { lantern.frame = NSRect(x: DT.Space.s8, y: (r.frame.midY - 14).rounded(), width: 28, height: 28) }
            y = r.frame.maxY
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard rows.count > 1, let a = rows.first, let b = rows.last else { return }
        string(21.5, a.frame.midY, b.frame.midY)
        // the lantern hangs in a gap of the cord
        if now != nil { DT.sheet.setFill(); lantern.frame.fill() }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { "Claude’s plan" }

    private final class Row: NSView {
        private var step = Step(text: "", status: .pending), isNow = false, line = "", place = ""
        private static let left: CGFloat = 48   // 8, the lantern's 28, 12
        init() { super.init(frame: .zero); wantsLayer = true }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }

        func show(_ s: Step, isNow: Bool, line: String, index: Int, of n: Int) {
            place = "Step \(index + 1) of \(n)"
            guard s != step || isNow != self.isNow || line != self.line else { return }
            if !step.text.isEmpty { MMotion.crossfade(self) }
            step = s; self.isNow = isNow; self.line = line
            needsDisplay = true
        }
        private var font: NSFont { isNow ? DT.font(.headline, .semibold) : DT.font(.body) }
        private func lines(_ w: CGFloat) -> [String] { MWords.wrap(step.text, font, max(40, w - Self.left - DT.Space.s8)) }
        func height(_ w: CGFloat) -> CGFloat {
            let h = CGFloat(lines(w).count) * DT.line(font.pointSize) + (isNow && !line.isEmpty ? DT.Space.s16 : 0) + DT.Space.s12
            return max(isNow ? 52 : DT.Size.field, h)
        }
        override func draw(_ dirtyRect: NSRect) {
            let all = lines(bounds.width), one = DT.line(font.pointSize), sub = isNow && !line.isEmpty
            var y = ((bounds.height - CGFloat(all.count) * one - (sub ? DT.Space.s16 : 0)) / 2).rounded(.down)
            let w = bounds.width - Self.left - DT.Space.s8, done = step.status == .completed
            for l in all { MDraw.words(l, in: NSRect(x: Self.left, y: y, width: w, height: one), font: font, color: done ? DT.ink3 : DT.ink); y += one }
            if sub { MDraw.words(line, in: NSRect(x: Self.left, y: y, width: w, height: DT.Space.s16), font: DT.font(.footnote), color: DT.ink3, overflow: .fade) }
            guard !isNow else { return }
            let c = NSPoint(x: 22, y: bounds.midY)
            DT.sheet.setFill()
            if done {
                NSRect(x: c.x - 7, y: c.y - 9, width: 14, height: 18).fill()
                MDraw.icon("check", size: 14, color: DT.ink3, in: NSRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
            } else {
                NSBezierPath(ovalIn: NSRect(x: c.x - 7.5, y: c.y - 7.5, width: 15, height: 15)).fill()
                DT.ink3.setStroke()
                let p = NSBezierPath(ovalIn: NSRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9).insetBy(dx: 0.625, dy: 0.625))
                p.lineWidth = 1.25
                p.stroke()
            }
        }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
        override func accessibilityLabel() -> String? {
            "\(place): \(step.text). " + (step.status == .completed ? "Done" : isNow ? "In hand. \(line)" : "Still to come")
        }
    }
}

// MARK: - Claude's words

/// What Claude said last, as a paragraph: 15 on 22, bold and code set apart, and nothing else of its Markdown. Can be
/// selected and copied. A long answer stops after a few lines until you ask for the rest.
@MainActor final class PanelProse: NSView, PanelFits {
    var markdown = "" { didSet { if markdown != oldValue { isWhole = false; fill() } } }
    private(set) var isCut = false
    var isWhole = false { didSet { if isWhole != oldValue { fill() } } }
    private let text = Text()
    static let short = 620

    init() { super.init(frame: .zero); addSubview(text) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    /// Someone is copying from it: it may not change under them.
    var isHeld: Bool { text.selectedRange().length > 0 && window?.firstResponder === text }
    /// Another session's words come: nothing of these is still being copied.
    func letGo() { text.setSelectedRange(NSRange(location: 0, length: 0)) }

    private func fill() {
        let (s, cut) = Self.set(markdown, most: isWhole ? .max : Self.short)
        text.textStorage?.setAttributedString(s)
        isCut = cut
        needsLayout = true
    }
    func height(within width: CGFloat) -> CGFloat {
        guard let c = text.textContainer, let l = text.layoutManager else { return 0 }
        c.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        l.ensureLayout(for: c)
        return ceil(l.usedRect(for: c).height)
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); text.frame = bounds }
    override func layout() { super.layout(); text.frame = bounds }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); text.needsDisplay = true }

    static func set(_ markdown: String, most: Int) -> (NSAttributedString, cut: Bool) {
        let out = NSMutableAttributedString(), size: CGFloat = 22
        var said = 0, fenced = false, cut = false
        func paragraph(_ gap: CGFloat, indent: CGFloat = 0) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.minimumLineHeight = size; p.maximumLineHeight = size
            p.paragraphSpacingBefore = out.length == 0 ? 0 : gap
            p.headIndent = indent
            if indent > 0 { p.tabStops = [NSTextTab(textAlignment: .left, location: indent)] }
            return p
        }
        func add(_ line: String, _ p: NSParagraphStyle, bold: Bool = false, mono: Bool = false) {
            if out.length > 0 { out.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: p, .font: DT.lead()])) }
            let base = mono ? DT.font(.mono) : DT.lead(bold ? .semibold : .regular)
            guard !mono else { out.append(NSAttributedString(string: line, attributes: [.font: base, .foregroundColor: DT.ink2, .paragraphStyle: p, .baselineOffset: 3])); return }
            var rest = Substring(line.replacingOccurrences(of: #"!?\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression))
            func put(_ t: some StringProtocol, _ f: NSFont, _ c: NSColor) { if !t.isEmpty { out.append(NSAttributedString(string: String(t), attributes: [.font: f, .foregroundColor: c, .paragraphStyle: p, .baselineOffset: 3])) } }
            while !rest.isEmpty {
                let b = rest.range(of: "**"), c = rest.firstIndex(of: "`")
                if let c, b.map({ c < $0.lowerBound }) ?? true, let e = rest[rest.index(after: c)...].firstIndex(of: "`") {
                    put(rest[..<c], base, DT.ink2); put(rest[rest.index(after: c)..<e], DT.font(.mono), DT.ink); rest = rest[rest.index(after: e)...]
                } else if let b, let e = rest[b.upperBound...].range(of: "**") {
                    put(rest[..<b.lowerBound], base, DT.ink2); put(rest[b.upperBound..<e.lowerBound].replacingOccurrences(of: "`", with: ""), DT.lead(.semibold), DT.ink); rest = rest[e.upperBound...]
                } else { put(rest, base, DT.ink2); break }
            }
        }
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: true) {
            let l = raw.trimmingCharacters(in: .whitespaces)
            guard !l.isEmpty else { continue }
            if l.hasPrefix("```") {
                if most != .max { cut = true; break }
                fenced.toggle(); continue
            }
            if most != .max, l.hasPrefix("|") || said >= most { cut = true; break }
            said += l.count
            if fenced || l.hasPrefix("|") { add(String(raw), paragraph(0), mono: true) }
            else if l.hasPrefix("---") { continue }
            else if l.hasPrefix("#") { add(String(l.drop { $0 == "#" || $0 == " " }), paragraph(DT.Space.s12), bold: true) }
            else if let m = l.range(of: #"^([-*+]|\d+[.)])\s+"#, options: .regularExpression) {
                let mark = l[m].trimmingCharacters(in: .whitespaces)
                add((mark.first!.isNumber ? mark : "•") + "\t" + l[m.upperBound...], paragraph(DT.Space.s4, indent: 20))
            } else { add(l.hasPrefix(">") ? String(l.drop { $0 == ">" || $0 == " " }) : l, paragraph(DT.Space.s8)) }
        }
        return (out, cut)
    }

    private final class Text: NSTextView {
        private var owned: NSTextStorage?
        convenience init() {
            let s = NSTextStorage(), l = NSLayoutManager(), c = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
            s.addLayoutManager(l); l.addTextContainer(c)
            c.lineFragmentPadding = 0
            self.init(frame: .zero, textContainer: c)
            isEditable = false; drawsBackground = false; textContainerInset = .zero; focusRingType = .none; isVerticallyResizable = false
            selectedTextAttributes = [.backgroundColor: DT.press]
            owned = s
            setAccessibilityLabel("Claude’s last message")
        }
        // A click that selects nothing gives the keyboard back to the terminal.
        override func mouseDown(with event: NSEvent) { super.mouseDown(with: event); if selectedRange().length == 0 { MFocus.backToTerminal(from: self) } }
    }
}
