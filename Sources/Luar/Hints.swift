import AppKit

// Four hints, once each, at the moment they help (app.js, "hints"; HANDOVER, "Hints"): what the five cards of the first
// version taught beforehand. One part, `MHint`, a slip of paper hung on what it is about. `Hints` decides when.
//
// Never two at once: one that finds another there waits for its next occasion. They lie over the sidebar only, never over
// a terminal and never over another session that wants you; with the sidebar folded they wait. They take no keyboard and
// have no clock. Shown counts as seen. The first message arms them, and "First steps" once more.

enum HintKind: String, CaseIterable { case waiting, two, low, search }

// MARK: - The part

/// A slip of paper on a cord. `hangsOver`: the cord goes down to what is under it.
@MainActor final class MHint: NSView, MGrounded {
    var ground: Ground? { .paper }
    static let width: CGFloat = 252, cord: CGFloat = 14
    private let back = PaperBack(lift: .floating, radius: DT.Radius.card)
    private let title: MWords, text: PageSentence, got: MIconButton
    /// Where the cord meets it, from its left edge.
    var at: CGFloat = 24 { didSet { if at != oldValue { needsLayout = true } } }
    let hangsOver: Bool
    private let thread = MLayerView(fill: DT.ink), knot = MLayerView(fill: DT.ink)

    init(_ title: String, _ text: String, key: String?, over: Bool, got: @escaping () -> Void) {
        self.title = MWords(title, font: DT.font(.body, .semibold))
        self.text = PageSentence([.text(text + (key == nil ? "" : " "))] + (key.map { [.whole($0)] } ?? []), font: DT.font(.footnote), line: 16)
        self.got = MIconButton("close", label: "Got it", size: .row, action: got)
        hangsOver = over
        super.init(frame: .zero)
        wantsLayer = true
        knot.round = true
        for v in [back, thread, knot, self.title, self.text, self.got] as [NSView] { addSubview(v) }
        self.got.isFocusable = false
        self.got.iconSize = 12
        self.got.toolTip = "Got it"
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Hint: \(title). \(text)\(key.map { " " + $0 } ?? "")")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    func height(within w: CGFloat) -> CGFloat { DT.Space.s12 + title.size(within: w - DT.Space.s12 - DT.Space.s32).height + 2 + text.height(within: w - DT.Space.s12 - DT.Space.s32) + DT.Space.s12 }
    override func layout() {
        super.layout()
        back.frame = bounds
        let w = bounds.width - DT.Space.s12 - DT.Space.s32, h = title.size(within: w).height
        title.frame = NSRect(x: DT.Space.s12, y: DT.Space.s12, width: w, height: h)
        text.frame = NSRect(x: DT.Space.s12, y: DT.Space.s12 + h + 2, width: w, height: text.height(within: w))
        let g = got.intrinsicContentSize
        got.frame = NSRect(x: bounds.width - DT.Space.s6 - g.width, y: DT.Space.s6, width: g.width, height: g.height)
        let y = hangsOver ? bounds.height : -Self.cord
        thread.frame = NSRect(x: at - 0.75, y: y, width: 1.5, height: Self.cord)
        knot.frame = NSRect(x: at - 3.5, y: hangsOver ? bounds.height + Self.cord - 4 : y - 3, width: 7, height: 7)
    }
}

// MARK: - When

@MainActor enum Hints {
    private static let key = "akari.hints"
    /// The ones that were shown; nil: not armed.
    private static var seen: [String]? {
        get { UserDefaults.standard.stringArray(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static func arm() { seen = []; searches = 0 }

    private static var watch: [NSObjectProtocol] = []
    private static var soon: DispatchWorkItem?
    private(set) static var now: (kind: HintKind, about: String?, view: MHint)?
    private static var searches = 0
    /// Checks and pictures: over this window's sidebar.
    static var host: (frame: AkariFrame, bar: AkariSidebar)? { MainWindowController.existing?.akari.map { ($0.frame, $0.sidebar) } }

    /// Once, at launch, in the new look.
    static func start() {
        guard Look.akari, watch.isEmpty else { return }
        let nc = NotificationCenter.default
        watch.append(nc.addObserver(forName: DataSpine.didChange, object: nil, queue: .main) { _ in MainActor.assumeIsolated { changed() } })
        watch.append(nc.addObserver(forName: NSView.boundsDidChangeNotification, object: nil, queue: .main) { n in
            let v = n.object as? NSClipView
            MainActor.assumeIsolated { if now != nil, let v, let bar = host?.bar, v.isDescendant(of: bar) { place() } }
        })
        watch.append(nc.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { if now != nil { place() } } })
    }

    /// A session, an account, a sheet or a pane is another one now.
    static func changed() {
        place()
        guard now == nil, seen != nil, (seen?.count ?? 0) < HintKind.allCases.count else { return }
        soon?.cancel()
        // rows may still be sliding to their places
        let w = DispatchWorkItem { MainActor.assumeIsolated { look() } }
        soon = w
        DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.make + 0.06, execute: w)
    }
    private static func look() {
        guard now == nil, let spine = DataSpine.shared, let wc = MainWindowController.existing, wc.isOpen else { return }
        let here = Set(wc.stage.shownTabIDs.compactMap { $0 }), faces = spine.faces.filter { $0.isListed() && !$0.isShell }
        if let s = faces.first(where: { $0.wantsYou && !here.contains($0.id) }) { show(.waiting, s.id.uuidString); if now != nil { return } }
        let work = faces.filter { $0.state == .working }
        if work.count > 1, wc.stage.panes.count == 1, let o = work.first(where: { !here.contains($0.id) }) { show(.two, o.id.uuidString); if now != nil { return } }
        if let a = wc.store.accounts.first(where: { if case .early = spine.forecast($0.id) { return true }; return false }) { show(.low, a.id) }
    }

    /// The search button was clicked, not its key pressed.
    static func searchClicked() { searches += 1 }
    static func paletteClosed() { if searches >= 3 { DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.slow) { MainActor.assumeIsolated { show(.search, nil) } } } }

    // MARK: What each says, and hangs on

    private static func words(_ k: HintKind, _ about: String?) -> (title: String, text: String, key: String?, over: Bool) {
        switch k {
        case .waiting: return ("An orange lantern wants you", "Claude has stopped to ask something. Click it, or press", Commands.key(.nextWaiting) ?? "⇧⌘A", false)
        case .two: return ("Two at work", "See both at once: drag one onto the window, or press", Commands.key(.splitRight) ?? "⌘D", false)
        case .low:
            let a = MainWindowController.existing?.store.accounts.first { $0.id == about }, name = sample?.name ?? a?.displayName ?? "It"
            let until = sample?.until ?? a.flatMap { MainWindowController.existing?.store.usage[$0.id]?.session?.resetsAt }.map { " " + Forecast.moment($0) } ?? ""
            return ("The ring is what is used", "\(name) runs out before its reset\(until). Click it to see how the evening goes.", nil, true)
        case .search: return ("There is a key for this", "Search opens from anywhere with", Commands.key(.palette) ?? "⌘K", false)
        }
    }
    /// Pictures: the account the ring hint speaks of.
    static var sample: (name: String, until: String)?

    private static func anchor(_ k: HintKind, _ about: String?, _ bar: AkariSidebar) -> NSView? {
        let v: NSView?
        switch k {
        case .waiting, .two: v = about.flatMap(UUID.init).flatMap(bar.lantern)
        case .low: v = about.flatMap(bar.ring)
        case .search: v = bar.searchMark
        }
        guard let v, v.window != nil, !v.isHiddenOrHasHiddenAncestor else { return nil }
        // in sight, and not at the very end of the list
        if let s = v.enclosingScrollView { let r = s.convert(v.bounds, from: v); if r.minY < 0 || r.maxY > s.bounds.height - 40 { return nil } }
        return v
    }
    /// What it speaks of has happened.
    private static func isDone(_ k: HintKind, _ about: String?) -> Bool {
        guard let wc = MainWindowController.existing, let spine = DataSpine.shared, sample == nil else { return false }
        switch k {
        case .waiting: return about.flatMap(UUID.init).flatMap { spine.face($0) }?.wantsYou != true || wc.tabs.selectedID.flatMap { spine.face($0) }?.wantsYou == true
        case .two: return wc.stage.panes.count > 1 || about.flatMap(UUID.init).flatMap { spine.face($0) } == nil
        case .low: return wc.sheetID == "usage"
        case .search: return wc.launcher != nil
        }
    }

    // MARK: Showing it

    /// `always`: a picture or a check, whatever was seen before.
    static func show(_ k: HintKind, _ about: String?, always: Bool = false) {
        guard now == nil, let (frame, bar) = host ?? sampleHost, !frame.isFolded, OnbHome.current == nil, OnboardingView.current == nil, TourView.current == nil,
              always || seen.map({ !$0.contains(k.rawValue) }) == true, always || MainWindowController.existing?.hasOverlay != true, anchor(k, about, bar) != nil else { return }
        let w = words(k, about)
        let v = MHint(w.title, w.text, key: w.key, over: w.over) { hide() }
        frame.addSubview(v)
        now = (k, about, v)
        place()
        guard now != nil else { return }
        if !always { seen = (seen ?? []) + [k.rawValue] }
        if MMotion.canAnimate(v) { MMotion.enter(v, offsetY: w.over ? 6 : -6, duration: DT.Motion.slide) }
    }
    /// Pictures: a window that isn't the app's.
    static var sampleHost: (frame: AkariFrame, bar: AkariSidebar)?

    static func place() {
        guard let (k, about, v) = now, let (frame, bar) = host ?? sampleHost else { return }
        guard !frame.isFolded, !isDone(k, about), let t = anchor(k, about, bar) else { hide(); return }
        // (from under the magnifier, clear of its handle)
        let r = frame.convert(k == .search ? t.bounds.insetBy(dx: 0, dy: -DT.Space.s6) : t.bounds, from: t), side = frame.sideWidth, w = min(MHint.width, side - DT.Space.s24), h = v.height(within: w)
        let x = max(DT.Space.s12, min(r.midX - DT.Space.s24, side - w - DT.Space.s8)), f = NSRect(x: x.rounded(), y: (v.hangsOver ? r.minY - h - 16 : r.maxY + MHint.cord).rounded(), width: w, height: h)
        v.at = r.midX - f.minX
        if v.frame != f { v.frame = f }
        // it never covers another session that wants you: then it goes, and comes another time
        let mine = about.flatMap(UUID.init)
        for (_, row) in bar.list.rows {
            guard let s = row as? SideSessionRow, s.session?.face.wantsYou == true, s.session?.id != mine else { continue }
            let q = frame.convert(s.bounds, from: s)
            if q.maxY > f.minY + 4, q.minY < f.maxY - 4 { now = nil; v.removeFromSuperview(); return }
        }
    }
    static func hide() {
        guard let v = now?.view else { return }
        now = nil
        guard MMotion.canAnimate(v) else { v.removeFromSuperview(); return }
        MMotion.exit(v, offsetY: 0, duration: DT.Motion.quick) { [weak v] in v?.removeFromSuperview() }
    }
}
