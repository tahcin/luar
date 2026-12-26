import AppKit

// The clock in Activity: a day as a landscape. The hill is as high as each hour was full, behind its fullest hour the sun
// comes up, or the moon when that is at night, in the paint of Home's hills and Usage's evening.
//
//   let v = HoursView(minutesByHour)       24 numbers, from midnight
//   v.show(others, weekday: 3)             the hill goes over into another day's

@MainActor final class HoursView: NSView, MHoverAware {
    private(set) var hours: [Int]
    private var weekday: Int?
    private let sky = CALayer(), glow = CAGradientLayer(), orb = CAShapeLayer(), hill = CAShapeLayer(), near = CAShapeLayer(), line = CALayer()
    private let foot: CGFloat = 20

    init(_ h: [Int]) {
        hours = h.count == 24 ? h : [Int](repeating: 0, count: 24)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        focusRingType = .none
        let still: [String: CAAction] = Dictionary(uniqueKeysWithValues: ["position", "bounds", "path", "fillColor", "backgroundColor", "colors", "opacity", "contents", "hidden", "locations"].map { ($0, NSNull()) })
        sky.masksToBounds = true
        sky.cornerRadius = DT.Radius.card
        for l in [sky, glow, orb, hill, near, line] as [CALayer] { l.actions = still }
        layer?.addSublayer(sky)
        for l in [glow, orb, hill, near, line] as [CALayer] { sky.addSublayer(l) }
        line.opacity = 0
        setAccessibilityElement(true); setAccessibilityRole(.image)
        speak()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func speak() {
        let all = max(1, hours.reduce(0, +))
        setAccessibilityLabel((weekday.map { Calendar.current.weekdaySymbols[$0] + "s: " } ?? "The day: ") + stride(from: 0, to: 24, by: 4).map { h in "\(ActivityClock.name(h)) to \(ActivityClock.name(h + 4)) \(hours[h..<h + 4].reduce(0, +) * 100 / all) percent" }.joined(separator: ", "))
    }

    // MARK: The shape

    private var box: NSRect { NSRect(x: 0, y: 0, width: bounds.width, height: max(1, bounds.height - foot)) }
    private static let samples = 97
    /// How high the hill is at a quarter of an hour, 0 to 1. It goes through every hour's own number in the hour's middle.
    static func ridge(_ h: [Int]) -> [CGFloat] {
        let most = CGFloat(max(1, h.max() ?? 1)), v = h.map { CGFloat($0) / most }
        let at = { (k: Int) in v[(k % 24 + 24) % 24] }
        // How steep it is in an hour's middle: between the way in and the way out, and level on a top or in a hollow. So it
        // is round, and between two hours never higher or lower than they are.
        let slope = (0..<24).map { k -> CGFloat in
            let a = at(k) - at(k - 1), b = at(k + 1) - at(k)
            return a * b <= 0 ? 0 : 2 * a * b / (a + b)
        }
        return (0..<samples).map { i in
            let t = CGFloat(i) / 4 - 0.5, a = Int(t.rounded(.down)), f = t - CGFloat(a), f2 = f * f, f3 = f2 * f, m = { (k: Int) in slope[(k % 24 + 24) % 24] }
            return at(a) * (2 * f3 - 3 * f2 + 1) + m(a) * (f3 - 2 * f2 + f) + at(a + 1) * (3 * f2 - 2 * f3) + m(a + 1) * (f3 - f2)
        }
    }
    /// The ground in front: always the same.
    private func meadow() -> CGPath {
        let b = box, p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: b.height + 1)); p.addLine(to: CGPoint(x: 0, y: b.height - 15))
        p.addCurve(to: CGPoint(x: b.width * 0.55, y: b.height - 11), control1: CGPoint(x: b.width * 0.18, y: b.height - 24), control2: CGPoint(x: b.width * 0.36, y: b.height - 5))
        p.addCurve(to: CGPoint(x: b.width, y: b.height - 16), control1: CGPoint(x: b.width * 0.72, y: b.height - 16), control2: CGPoint(x: b.width * 0.86, y: b.height - 25))
        p.addLine(to: CGPoint(x: b.width, y: b.height + 1)); p.closeSubpath()
        return p
    }
    private func path(_ h: [Int]) -> CGPath {
        let b = box, top: CGFloat = 44, high = b.height - top - 14, r = Self.ridge(h), p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: b.height + 1))
        for (i, v) in r.enumerated() {
            let x = b.width * CGFloat(i) / CGFloat(r.count - 1)
            p.addLine(to: CGPoint(x: x, y: b.height - 10 - v * high))
        }
        p.addLine(to: CGPoint(x: b.width, y: b.height + 1)); p.closeSubpath()
        return p
    }
    /// The hour the headline names, or the weekday's own: the sun comes up behind the hill there.
    private var peak: Int { ActivityClock.peak(hours) ?? 12 }

    func show(_ h: [Int], weekday d: Int?) {
        guard h != hours || d != weekday, h.count == 24 else { return }
        let was = hill.presentation()?.path ?? hill.path, stood = orb.presentation()?.position ?? orb.position
        hours = h; weekday = d
        speak()
        paint()
        needsDisplay = true
        guard MMotion.canAnimate(self), !MMotion.reduceMotion else { return }
        MMotion.run(hill, "path", from: was, to: hill.path, duration: DT.Motion.page)
        MMotion.run(orb, "position", from: NSValue(point: stood), to: NSValue(point: orb.position), duration: DT.Motion.page)
    }

    private func paint() {
        let b = box, dark = effectiveAppearance.isDarkArt, p = ArtColours.of(dark: dark)
        guard b.width > 1 else { return }
        sky.frame = b
        sky.backgroundColor = dark ? p.hillSky : p.hillSky.copy(alpha: 0.55)
        // the night lies at both ends of the day
        glow.frame = b
        glow.startPoint = CGPoint(x: 0, y: 0.5); glow.endPoint = CGPoint(x: 1, y: 0.5)
        let dusk = NSColor(cgColor: p.duskHill3)?.blended(withFraction: dark ? 0 : 0.35, of: NSColor(cgColor: p.ink3) ?? .gray)?.cgColor ?? p.duskHill3
        let night = (dark ? ArtColours.black : dusk).copy(alpha: dark ? 0.55 : 0.5)!, none = night.copy(alpha: 0)!
        glow.colors = [night, none, none, night]
        glow.locations = [0, 0.3, 0.72, 1]
        let at = peak, day = at >= 6 && at < 19, r: CGFloat = day ? 25 : 15, x = max(r + 8, min(b.width - r - 8, b.width * (CGFloat(at) + 0.5) / 24))
        let ground = b.height - 10 - Self.ridge(hours)[at * 4 + 2] * (b.height - 58)
        orb.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2), transform: nil)
        orb.position = CGPoint(x: x, y: max(r + 4, ground - (day ? 8 : 12)))
        orb.fillColor = day ? (dark ? NSColor(cgColor: p.duskSun)?.blended(withFraction: 0.35, of: NSColor(cgColor: p.needs) ?? .orange)?.cgColor ?? p.duskSun : p.hillSun) : (dark ? ArtColours.moon : ArtColours.white)
        for l in [hill, near] { l.frame = CGRect(origin: .zero, size: b.size) }
        hill.path = path(hours); hill.fillColor = dark ? NSColor(cgColor: p.duskHill1)?.blended(withFraction: 0.45, of: NSColor(cgColor: p.duskSun) ?? .brown)?.cgColor : p.hill2
        near.path = meadow(); near.fillColor = dark ? p.duskHill3 : p.hill3
    }
    override func layout() { super.layout(); paint() }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true; needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); paint(); needsDisplay = true }

    /// The hours along the ground.
    override func draw(_ dirtyRect: NSRect) {
        let f = DT.font(.footnote)
        for h in [0, 6, 12, 18, 24] {
            let t = ActivityClock.name(h), w = MType.width(t, f) + 1, x = bounds.width * CGFloat(h) / 24
            MDraw.words(t, in: NSRect(x: h == 0 ? 0 : h == 24 ? bounds.width - w : x - w / 2, y: bounds.height - 16, width: w, height: 16), font: f, color: DT.ink3)
        }
    }

    // MARK: Pointing

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { point(at: p.flatMap { box.contains($0) ? min(23, Int($0.x / bounds.width * 24)) : nil }) }
    private(set) var lit: Int?
    func point(at h: Int?) {
        guard h != lit else { return }
        lit = h
        guard let h else { line.opacity = 0; DayTip.hide(); return }
        let x = bounds.width * (CGFloat(h) + 0.5) / 24, y = box.height - 10 - Self.ridge(hours)[h * 4 + 2] * (box.height - 58)
        line.backgroundColor = ArtColours.of(dark: effectiveAppearance.isDarkArt).ink
        line.frame = CGRect(x: x - 0.75, y: y, width: 1.5, height: box.height - y)
        line.opacity = 1
        let all = max(1, hours.reduce(0, +))
        DayTip.show("\(ActivityClock.name(h)) to \(ActivityClock.name(h + 1))" + (weekday.map { ", \(Calendar.current.weekdaySymbols[$0])s" } ?? ""), hours[h] == 0 ? "Nothing" : MonthStory.hours(hours[h]) + ", " + ActivityHead.share(hours[h], all), over: NSRect(x: x - 1, y: y, width: 2, height: 4), of: self)
    }
    override var acceptsFirstResponder: Bool { !KeyboardNav.isMouseDown }
    override var canBecomeKeyView: Bool { !isHiddenOrHasHiddenAncestor }
    override func becomeFirstResponder() -> Bool { DispatchQueue.main.async { [weak self] in guard let self, self.window?.firstResponder === self, KeyboardNav.active else { return }; self.point(at: self.lit ?? self.hours.indices.max { self.hours[$0] < self.hours[$1] }) }; return true }
    override func resignFirstResponder() -> Bool { point(at: nil); return true }
    override func keyDown(with e: NSEvent) {
        switch e.specialKey {
        case .leftArrow?: point(at: max(0, (lit ?? 24) - 1))
        case .rightArrow?: point(at: min(23, (lit ?? -1) + 1))
        default: super.keyDown(with: e)
        }
    }
}
