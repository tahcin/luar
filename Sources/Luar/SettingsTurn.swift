import AppKit

// From one page of Settings to another (docs/redesign/HANDOVER.md, "Settings page").
//
// The strips are one long painting, rolled up and seen through a window. Down the list the scroll goes up by one scene, up
// the list it comes down. Where two scenes meet there is a little mist. The rows go along a little, and the same mist goes
// over them: above it the old page still stands, below it already the new one.

/// One page: its strip and its rows. Laid out once; after that it only moves.
@MainActor final class SettingsLeaf: SettingsFlat, MShut {
    let tab: SettingsTab
    let strip: SettingsStrip
    private var parts: [(head: MWords?, rows: [SettingsRowView])] = []
    private let body = SettingsFlat()
    private unowned let page: SettingsSheet
    /// Its place on the scroll while it moves. One further down lies over the one before it.
    fileprivate(set) var slot = 0.0 { didSet { layer?.zPosition = slot } }
    /// How far it was scrolled when it was left.
    var offset: CGFloat = 0
    /// Every row; one that is still being made is made now.
    var rows: [SettingsRowView] { finish(); return parts.flatMap(\.rows) }
    private var made: [SettingsRowView] { parts.flatMap(\.rows) }

    /// `later`: made a piece at a time (`goOn`), ahead of the click.
    init(_ tab: SettingsTab, _ page: SettingsSheet, later: Bool = false) {
        self.tab = tab; self.page = page
        strip = SettingsStrip(tab)
        super.init(frame: .zero)
        [self, body].forEach { $0.wantsLayer = true }
        setAccessibilityHidden(true)
        [body, strip].forEach(addSubview)
        strip.show(page.now, page)
        begin()
        if !later { finish() }
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: What is on it

    private var rest: [() -> Void] = [], facts = ""
    private static func facts(_ tab: SettingsTab, _ now: SettingsFacts) -> String { now.shape + (tab == .awake ? now.held : "") }
    var isWhole: Bool { rest.isEmpty }

    private func begin() {
        empty()
        facts = Self.facts(tab, page.now)
        for part in SettingsList.parts(tab, page) {
            let mine = part.rows.filter { $0.shows() }
            for (i, e) in mine.enumerated() {
                rest.append { [unowned self, unowned page] in
                    let r = SettingsRowView.make(e, page)
                    if i == 0 { parts.append((nil, [])) }
                    let n = parts.count - 1
                    r.isFirst = i == 0 || parts[n].rows.last is SettingsCards
                    r.onResize = { [weak page] in page?.settle() }
                    body.addSubview(r)
                    parts[n].rows.append(r)
                    if isOpen { r.pageIsOpen(true) }
                    let more = r.takeRest().map { f in { [unowned self] in f(); isLong = true } }
                    if r is SettingsCards || !more.isEmpty { isLong = true }
                    rest.insert(contentsOf: more, at: 0)
                    guard i == mine.count - 1 else { return }
                    // a group of which nothing shows here has no room either
                    guard parts[n].rows.contains(where: { $0.height(page.columnWidth) > 0 }) else { parts[n].rows.forEach { $0.removeFromSuperview() }; parts.removeLast(); return }
                    if !part.title.isEmpty { let h = MWords(part.title, font: DT.font(.headline, .semibold)); parts[n].head = h; body.addSubview(h) }
                }
            }
        }
    }
    /// The next piece.
    func goOn() { if !rest.isEmpty { rest.removeFirst()() } }
    /// The last piece takes long to draw: pictures, a table.
    private var isLong = false
    /// As many pieces as fit into a small part of a frame. Drawing them takes several times as long as making them, so four
    /// ordinary rows at most, or one long piece.
    func goOnShortly() {
        let end = CACurrentMediaTime() + 0.0015
        var n = 0
        isLong = false
        repeat { goOn(); n += 1 } while !isWhole && !isLong && n < 4 && CACurrentMediaTime() < end
    }
    func finish() { while !rest.isEmpty { goOn() } }
    func empty() {
        rest = []
        parts.forEach { p in p.head?.removeFromSuperview(); p.rows.forEach { $0.removeFromSuperview() } }
        parts = []
    }
    func fill() { begin(); finish() }
    /// What is set now.
    func sync() {
        if facts != Self.facts(tab, page.now) { fill() } else { made.forEach { $0.sync() } }
        strip.show(page.now, page)
    }
    /// The page one looks at. Any other one, on its way out or made ahead, takes no clicks, and its clock stands.
    var isOpen = false {
        didSet {
            guard isOpen != oldValue else { return }
            setAccessibilityHidden(!isOpen)
            cursorsAgain()
            made.forEach { $0.pageIsOpen(isOpen) }
        }
    }
    var isShut: Bool { !isOpen }
    override func hitTest(_ point: NSPoint) -> NSView? { isOpen ? super.hitTest(point) : nil }

    /// Everything in its place; how high the page is.
    @discardableResult func place(_ width: CGFloat) -> CGFloat {
        let x = DT.Space.s32, w = width - x * 2
        var y = DT.Space.s8
        for p in parts {
            y += DT.Space.s24
            if let h = p.head { let t = h.intrinsicContentSize.height; h.frame = NSRect(x: x, y: y, width: w, height: t); y += t + DT.Space.s4 }
            for r in p.rows { let t = r.height(w); r.frame = NSRect(x: x, y: y, width: w, height: t); y += t }
        }
        y += DT.Space.s32
        body.frame = NSRect(x: 0, y: SettingsSheet.stripHeight, width: width, height: y)
        strip.frame = NSRect(x: 0, y: 0, width: width, height: SettingsSheet.stripHeight)
        return SettingsSheet.stripHeight + y
    }

    // MARK: On the move

    private var veil: CAGradientLayer?
    /// `way`: its distance from where the scroll stands at each moment. `seen`: how high the part is that one sees.
    fileprivate func play(_ way: [Double], _ s: Score, calm: Bool, seen: CGFloat) {
        guard let l = body.layer else { return }
        let p = way.map { SettingsTurn.pose($0, calm: calm) }
        strip.play(p, s)
        l.play("transform.translation.y", p.map(\.rows), s)
        l.play("opacity", p.map(\.strength), s)
        guard !calm else { l.mask = nil; veil = nil; return }
        // As high as the rows and soft at both ends: it goes along with the scroll, and only what is in it is seen.
        let g = veil ?? CAGradientLayer(), h = Double(max(1, seen - SettingsSheet.stripHeight + offset)), soft = SettingsTurn.mist, all = SettingsTurn.band(0, h).high
        veil = g
        let on = CGColor(gray: 0, alpha: 1), off = CGColor(gray: 0, alpha: 0)
        g.colors = [off, on, on, off]
        g.locations = [0, NSNumber(value: soft / all), NSNumber(value: 1 - soft / all), 1]
        g.startPoint = .zero; g.endPoint = CGPoint(x: 0, y: 1)
        g.anchorPoint = .zero
        g.bounds = CGRect(x: 0, y: 0, width: body.bounds.width, height: all)
        g.position = CGPoint(x: 0, y: SettingsTurn.band(0, h).top)
        l.mask = g
        g.play("position.y", p.map { SettingsTurn.band($0.veil, h).top - $0.rows }, s)
    }
    /// Scrolled by that much since it began to come: the mist stays where one sees it.
    fileprivate func hold(_ by: CGFloat) { veil?.transform = CATransform3DMakeTranslation(0, by, 0) }
    /// It stands: nothing of the movement stays on it.
    fileprivate func still() {
        body.layer?.stopPlaying(); body.layer?.mask = nil; veil = nil
        strip.still()
    }
}

class SettingsFlat: NSView { override var isFlipped: Bool { true } }

/// The scroll. All of the movement is one number, how far it is turned, on the app's one spring (`Traveller`): asked for
/// another page halfway, or for the one before, it is only sent elsewhere with the speed it has. Every page of which one
/// sees something has its place on the scroll (`slot`), and how it looks follows from its distance to where the scroll
/// stands (`pose`). So nothing waits its turn and nothing can get out of step.
@MainActor final class SettingsTurn {
    struct Pose {
        /// Points, down.
        var scene = 0.0, rows = 0.0, tail = 0.0
        /// How high the mist is at a scene's upper edge.
        var mist = 0.0
        /// 0: the rows are seen; 1: the mist has gone over them from above to below, -1: from below to above.
        var veil = 0.0
        /// Without movement only these change.
        var painting = 1.0, words = 1.0, strength = 1.0
    }

    /// How high the mist over the rows is, and the one between two scenes when it is highest.
    static let mist = 160.0, lap = 40.0

    /// How a page looks `d` places below where the scroll stands (above it: less than 0).
    static func pose(_ d: Double, calm: Bool) -> Pose {
        let a = min(1, abs(d)), way = d < 0 ? -1.0 : 1.0
        var p = Pose()
        if calm {
            p.painting = d > 0 ? 1 - a : a < 1 ? 1 : 0
            p.words = 1 - Travel.ease(a, 0, 0.5); p.strength = p.words; p.tail = a
            return p
        }
        // two scenes lie over each other by `lap` in the middle of the way, and at its ends not at all
        let over = 2 * a * (1 - a) * lap
        p.scene = way * (Double(SettingsSheet.stripHeight) * a - over)
        p.mist = d > 0 ? 2 * over : 0
        p.rows = way * a * Double(DT.Space.s24)
        // the page that goes makes room first, and the new one is all there before the scroll quite stands
        p.veil = way * min(1, max(0, (a - 0.1) / 0.65))
        p.strength = a < 1 ? 1 : 0
        // the cat lets its tail down last, and takes it up first
        p.tail = Travel.ease(a, 0, 0.35)
        return p
    }

    /// The part of the rows that is seen (`high` of them fit), with its soft ends: where it begins and how high it is. It
    /// reaches up behind the strip, for a page that is scrolled before it stands.
    static func band(_ veil: Double, _ high: Double) -> (top: Double, high: Double) {
        let up = Double(SettingsSheet.stripHeight), behind = veil <= 0 ? 1 : max(0, 1 - veil / 0.25)
        return (-mist + veil * (high + mist) - up * behind, high + up + 2 * mist)
    }

    private let travel = Traveller()
    /// The pages one still sees something of, but for the one that comes, and the bar each of them had.
    private var leaving: [(leaf: SettingsLeaf, bar: NSView?)] = []
    private weak var current: SettingsLeaf?
    private var count = 0
    var isMoving: Bool { travel.goes }
    /// Called with a page that is out of sight.
    var onGone: ((SettingsLeaf) -> Void)?

    /// The page of `tab` when one still sees something of it.
    func leaf(_ tab: SettingsTab) -> SettingsLeaf? { leaving.first { $0.leaf.tab == tab }?.leaf }

    /// `new` comes and `old` goes, both in the scroller's document; `left` is the bar `old` had, `bar` the one `new` has.
    /// `clock`: something that stays.
    func go(from old: SettingsLeaf, bar left: NSView?, to new: SettingsLeaf, bar: NSView, down: Bool, in scroll: NSScrollView, clock: CALayer) {
        let calm = MMotion.reduceMotion, moves = travel.goes, at = travel.now?.at[0] ?? old.slot
        func seen(_ l: SettingsLeaf) -> Bool { abs(l.slot - at) < 1 }
        let known = moves && leaving.contains { $0.leaf === new } && seen(new)
        leaving.append((old, left))
        drop { $0 === new || !seen($0) }
        if !known {
            // the next place that is still out of sight: a page that was asked for and never seen gives its own up
            let all = leaving.map(\.leaf.slot) + [at]
            new.slot = down ? all.max()!.rounded(.down) + 1 : all.min()!.rounded(.up) - 1
        }
        current = new
        new.hold(0)
        let y = scroll.contentView.bounds.minY, high = scroll.bounds.height
        for (l, _) in leaving { l.setFrameOrigin(NSPoint(x: 0, y: y - l.offset)) }
        began = y
        let time = calm ? DT.Motion.quick : DT.Motion.page
        travel.go(from: [at], to: [new.slot], over: time, holds: true, clock: clock) { frames, s in
            for (l, b) in leaving + [(new, bar.alphaValue > 0 ? bar : nil)] {
                let place = l.slot, way = frames.map { place - $0[0] }
                l.play(way, s, calm: calm, seen: high)
                b?.layer?.play("opacity", way.map { 1 - Travel.ease(min(1, abs($0)), 0.1, 0.6) }, s)
            }
        }
        if bar.alphaValue == 0 { bar.layer?.stopPlaying() }
        count += 1
        let mine = count
        DispatchQueue.main.asyncAfter(deadline: .now() + time + 0.05) { [weak self, weak bar] in
            MainActor.assumeIsolated { if let self, self.count == mine { self.stop(); bar?.layer?.stopPlaying() } }
        }
    }
    /// The new page is scrolled before it stands: only it moves. What goes, and the mist over both, stay where they are seen;
    /// moving along they brought rows of the old page to light at its end.
    func follow(_ y: CGFloat) {
        guard !leaving.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (l, _) in leaving { l.setFrameOrigin(NSPoint(x: 0, y: y - l.offset)) }
        current?.hold(y - began)
        CATransaction.commit()
    }
    private var began: CGFloat = 0
    #if DEBUG
    /// Pages on their way out that no longer lie where they were left, by how much.
    func stray(in scroll: NSScrollView) -> [String] {
        let y = scroll.contentView.bounds.minY
        return leaving.compactMap { l, _ in let off = l.frame.minY - (y - l.offset); return abs(off) > 0.5 ? "\(l.tab.name) by \(Int(off))" : nil }
    }
    #endif
    private func drop(_ which: (SettingsLeaf) -> Bool) {
        for (l, b) in leaving where which(l) {
            b?.removeFromSuperview()
            // (the one that comes back is only no longer leaving)
            if !l.isOpen { l.still(); onGone?(l) }
        }
        leaving.removeAll { which($0.leaf) }
    }
    /// It stands: what was held at its end and what it hid go in one step.
    func stop() {
        count += 1
        drop { _ in true }
        current?.still()
        travel.stop()
    }
}

/// Pages made ahead of the click: the one the pointer lies on, the next one for the arrow keys, the one just left. They lie
/// in the scroller's document, transparent, so that they are drawn as well. Two at most; they go with the sheet.
@MainActor final class SettingsAhead {
    private var leaves: [SettingsLeaf] = []
    private var work: DispatchWorkItem?, idle: DispatchWorkItem?
    private unowned let doc: NSView

    init(in doc: NSView) { self.doc = doc }

    func keep(_ l: SettingsLeaf) {
        for x in leaves where x !== l && x.tab == l.tab { x.removeFromSuperview() }
        leaves.removeAll { $0.tab == l.tab }
        // (not hidden: the window server would take all of it anew on the click, 20 ms for Appearance)
        l.alphaValue = 0.001
        l.offset = 0
        l.setFrameOrigin(.zero)
        if l.superview !== doc { doc.addSubview(l) }
        leaves.append(l)
        if leaves.count > 2 { leaves.removeFirst().removeFromSuperview() }
        // nobody turned a page for a while: they go
        idle?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.clear() } }
        idle = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)
    }
    func take(_ t: SettingsTab) -> SettingsLeaf? { leaves.firstIndex { $0.tab == t }.map { leaves.remove(at: $0) } }
    func clear() { work?.cancel(); work = nil; idle?.cancel(); idle = nil; leaves.forEach { $0.removeFromSuperview() }; leaves = [] }

    /// A piece at a time, each drawn in a turn of its own: it never holds the main thread up.
    func prepare(_ t: SettingsTab, _ page: SettingsSheet, after wait: TimeInterval) {
        work?.cancel()
        guard !leaves.contains(where: { $0.tab == t }) else { return goOn(t, after: wait) }
        later(wait) { [weak self, weak page] in
            guard let self, let page, page.tab != t, let w = self.doc.window else { return }
            // its strip first, most of that on another thread
            let l = SettingsLeaf(t, page, later: true), wide = self.doc.bounds.width
            l.strip.art.prepare(CGSize(width: wide, height: SettingsSheet.stripHeight), scale: w.backingScaleFactor, dark: self.doc.effectiveAppearance.isDarkArt) { [weak self, weak page] in
                guard let self, let page, page.tab != t, self.doc.window != nil, !self.leaves.contains(where: { $0.tab == t }) else { return }
                self.keep(l)
                l.setFrameSize(NSSize(width: wide, height: l.place(wide)))
                self.goOn(t, after: 0.008)
            }
        }
    }
    private func goOn(_ t: SettingsTab, after wait: TimeInterval) {
        guard let l = leaves.first(where: { $0.tab == t }), !l.isWhole else { return }
        later(wait) { [weak self, weak l] in
            guard let self, let l, self.leaves.contains(where: { $0 === l }) else { return }
            let wide = self.doc.bounds.width
            l.goOnShortly()
            l.setFrameSize(NSSize(width: wide, height: l.place(wide)))
            self.goOn(t, after: 0.008)
        }
    }
    private func later(_ wait: TimeInterval, _ what: @escaping @MainActor () -> Void) {
        let w = DispatchWorkItem { MainActor.assumeIsolated { what() } }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }
}
