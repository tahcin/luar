import AppKit

// How a share of a plan is drawn, wherever it is: the number in the serif with its small "used", the ticked bar, and when
// it resets. The Usage sheet's rows and the passes draw through here. What it says comes from `UsageWindow`.

@MainActor
enum UsageMarks {
    /// "38% used", its right end at `right`, in a line this high. Returns how wide it is.
    @discardableResult
    static func number(_ used: Int, right: CGFloat, y: CGFloat, height: CGFloat, ink: NSColor) -> CGFloat {
        let f = DT.serif(DT.font(.headline).pointSize, .semibold), sf = DT.serif(DT.font(.footnote).pointSize, .semibold), wf = DT.font(.footnote)
        let big = MType.line("\(used)", f), sign = MType.line("%", sf), word = MType.line("used", wf), lh = DT.line(f.pointSize), sh = DT.line(sf.pointSize), wh: CGFloat = 16
        let top = y + ((height - lh) / 2).rounded(), base = MType.baseline(big, top: top, height: lh)
        let ww = ceil(word.width), sx = right - ww - 3 - sign.width, nw = ceil(big.width) + 1
        MDraw.words("\(used)", in: NSRect(x: sx - 1 - nw, y: top, width: nw, height: lh), font: f, color: ink, align: .right)
        MDraw.words("%", in: NSRect(x: sx, y: base - MType.baseline(sign, top: 0, height: sh), width: sign.width + 1, height: sh), font: sf, color: ink)
        MDraw.words("used", in: NSRect(x: right - ww, y: base - MType.baseline(word, top: 0, height: wh), width: ww + 1, height: wh), font: wf, color: DT.ink3)
        return right - (sx - 1 - nw)
    }

    /// `isOld`: paler, a number that is no guide any more.
    static func bar(_ used: Int, in r: NSRect, ticks: Int = 28, isOld: Bool) {
        guard isOld, let c = NSGraphicsContext.current?.cgContext else { return MTickedBar.paint(CGFloat(used) / 100, ticks: ticks, in: r, ofPlan: true) }
        c.saveGState()
        c.setAlpha(DT.disabledAlpha)
        MTickedBar.paint(CGFloat(used) / 100, ticks: ticks, in: r, ofPlan: true)
        c.restoreGState()
    }
}

/// One window on a pass: its name and what is used of it, the bar, and when it resets.
@MainActor
final class UsageWindowView: NSView {
    /// With its bar, and without.
    static let high: CGFloat = 52, low: CGFloat = 36
    private let window_: UsageWindow, when: String?, bar: Bool

    /// `when`: "as of 2:40 pm", or "updating".
    init(_ w: UsageWindow, when: String? = nil, bar: Bool = true) {
        window_ = w; self.when = when; self.bar = bar
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(w.line + (when.map { ", " + $0 } ?? ""))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let w = window_, line: CGFloat = 20
        var end = bounds.width
        if let used = w.used {
            end -= UsageMarks.number(used, right: bounds.width, y: 0, height: line, ink: DT.ink) + DT.Space.s8
            if bar { UsageMarks.bar(used, in: NSRect(x: 0, y: 24, width: bounds.width, height: 8), isOld: false) }
        }
        let n = MDraw.words(w.name, in: NSRect(x: 0, y: 0, width: end, height: line), font: DT.font(.body), color: DT.ink2)
        if let when, w.used != nil { MDraw.words(when, in: NSRect(x: n + DT.Space.s8, y: 1, width: max(0, end - n - DT.Space.s8), height: line), font: DT.font(.footnote), color: DT.ink3) }
        // Used up, its reset is what counts.
        let up = w.state == .usedUp
        MDraw.words(w.words.prefix(1).uppercased() + w.words.dropFirst(), in: NSRect(x: 0, y: w.used == nil || !bar ? line : 36, width: bounds.width, height: 16),
                    font: DT.tabular(.footnote), color: up ? DT.ink : DT.ink3)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}
