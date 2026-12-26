import AppKit

// Akari's notices (app.js, "toasts"; ui.css `ui-toast`): a small stack in the window's lower right corner. The newest is in
// front and two more look out behind it; pointing at them spreads them out and stops their clocks. A notice never takes
// the keyboard, and leaves when its matter is settled anywhere.

/// One notice. Fill in what there is; `lead` is who it is about.
@MainActor struct Toast {
    enum Lead {
        /// An interface icon ("check", "commit", "branch").
        case icon(String)
        /// A project's drawing, with a small lantern in its corner when it is about a session.
        case project(String, LanternState? = nil)
        /// An account's ring and crest.
        case account(Account)
    }
    /// How it went away.
    enum End { case undone, acted, opened, settled, dismissed, timedOut, replaced, quitting }

    var title: String
    var detail = ""
    /// The exact command a question is about, in place of `detail`: two lines at most.
    var command: String?
    var lead: Lead = .icon("check")
    /// One button. (Where "Allow once" goes, once a real permission question has been answered from out here: it is
    /// `isMain` then, and only when `command` is shown in full.)
    var action: (word: String, run: () -> Void)?
    var isMain = false
    /// An Undo button in place of the action.
    var undo: (() -> Void)?
    /// A click on the words.
    var open: (() -> Void)?
    /// Told once, whatever happens to it.
    var ended: ((End) -> Void)?
    /// nil: 6 with a button, 3.2 without. It stands still while the pointer is on the stack.
    var seconds: TimeInterval?
    /// One toast per key: a new one takes the old one's place; `Toasts.settle(key)` takes it away.
    var key: String?
    /// For VoiceOver, when the words alone don't say it.
    var spoken: String?
    /// VoiceOver says it at once instead of when it is done speaking.
    var urgent = false

    init(_ title: String, _ detail: String = "", lead: Lead = .icon("check")) { self.title = title; self.detail = detail; self.lead = lead }

    fileprivate var lasts: TimeInterval { seconds ?? (undo != nil || action != nil ? 6 : 3.2) }
    fileprivate var says: String { spoken ?? [title, command ?? detail].filter { !$0.isEmpty }.joined(separator: ". ") }
}

/// The notices of a window. New look only; `MToast.show` ends up here too.
@MainActor enum Toasts {
    /// In the main window unless told otherwise. Without one, nothing shows and `ended` is told at once.
    static func show(_ t: Toast, in window: NSWindow? = nil) {
        guard Look.akari, let root = (window ?? MainWindowController.existing?.window)?.contentView else { t.ended?(.dismissed); return }
        stack(in: root, make: true)?.show(t)
    }

    /// Something done that can be taken back for six seconds. `kept`: it wasn't.
    static func undo(_ title: String, _ detail: String = "", lead: Toast.Lead = .icon("close"), key: String? = nil, in window: NSWindow? = nil,
                     undo: @escaping () -> Void, kept: @escaping () -> Void = {}) {
        var t = Toast(title, detail, lead: lead)
        t.undo = undo; t.key = key; t.seconds = 6
        t.ended = { if $0 != .undone { kept() } }
        show(t, in: window)
    }

    /// Something didn't work: what, and why.
    static func failed(_ title: String, _ detail: String = "", in window: NSWindow? = nil, action: (word: String, run: () -> Void)? = nil) {
        var t = Toast(title, detail, lead: .icon("warning"))
        t.action = action; t.seconds = 6
        show(t, in: window)
    }

    /// The matter is settled: its toast leaves.
    static func settle(_ key: String) { stacks.forEach { $0.settle(key) } }
    static func isShowing(_ key: String) -> Bool { stacks.contains { $0.has(key) } }
    /// The same toast with other words (the command arrived). Its clock goes on.
    static func change(_ key: String, _ body: (inout Toast) -> Void) { stacks.forEach { $0.change(key, body) } }

    /// The app quits: every toast ends now, so that what waited for an Undo is carried out.
    static func settleAll() { stacks.forEach { $0.endAll(.quitting) } }

    /// Debug socket: the notices from front to back, or the front one's button pressed.
    static func debug(press: Bool) -> String {
        let cards = stacks.flatMap(\.cards)
        guard let first = cards.first else { return "none" }
        if press { first.press(); return "ok" }
        return cards.map { [$0.toast.title, $0.toast.command ?? $0.toast.detail].filter { !$0.isEmpty }.joined(separator: " / ") }.joined(separator: "\n")
    }

    // MARK: The stacks

    private static let known = NSHashTable<ToastStack>.weakObjects()
    private static var stacks: [ToastStack] { known.allObjects }
    static func stack(in root: NSView, make: Bool = false) -> ToastStack? {
        if let s = root.subviews.compactMap({ $0 as? ToastStack }).first { return s }
        guard make else { return nil }
        let s = ToastStack(frame: root.bounds)
        s.autoresizingMask = [.width, .height]
        root.stack(s)
        known.add(s)
        return s
    }

    /// `MToast.show`: one string. What comes after the first sentence, or after the colon of something that failed, is the
    /// second line.
    static func old(_ text: String, symbol: String?, action: (title: String, handler: () -> Void)?, in window: NSWindow, duration: TimeInterval) {
        let (title, detail) = split(text)
        var t = Toast(title, detail, lead: .icon(symbol ?? "check"))
        if let action {
            if action.title == "Undo" { t.undo = action.handler } else { t.action = (action.title, action.handler) }
        }
        t.seconds = max(duration, action == nil ? 3.2 : 6)
        show(t, in: window)
    }

    static func split(_ text: String) -> (title: String, detail: String) {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func cut(at r: Range<String.Index>) -> (String, String) {
            var rest = String(s[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            if let c = rest.first, c.isLowercase, !rest.prefix(while: { $0 != " " }).contains(where: { "/._".contains($0) }) { rest = c.uppercased() + rest.dropFirst() }
            return (String(s[..<r.lowerBound]), rest)
        }
        if s.hasSuffix("."), !s.hasSuffix("...") { s.removeLast() }
        if let r = s.range(of: ": "), s.hasPrefix("Couldn"), s.distance(from: s.startIndex, to: r.lowerBound) < 44 { return cut(at: r) }
        if let r = s.range(of: #"[.?!] (?=\p{Lu}|“|/)"#, options: .regularExpression) {
            let mark = s[r.lowerBound]
            let c = cut(at: r)
            return (mark == "." ? c.0 : c.0 + String(mark), c.1)
        }
        return (s, "")
    }
}

// MARK: - The stack

/// Covers the window and is nothing but its cards: clicks beside them go through.
@MainActor final class ToastStack: NSView, MStacked {
    var level: OverlayLevel { .toasts }
    static let right: CGFloat = 24, bottom: CGFloat = 48, width: CGFloat = 348
    private static let most = 5, seen = 3

    private(set) var cards: [ToastCard] = []
    private(set) var isFanned = false
    private let pad = Pad()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(pad)
        pad.pointer = { [weak self] inside in self?.fan(inside) }
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = superview.map { convert(point, from: $0) } ?? point
        for c in isFanned ? cards : Array(cards.prefix(1)) { if let v = c.hitTest(p) { return v } }
        return nil
    }

    // MARK: Coming and going

    func show(_ t: Toast) {
        if let key = t.key, let i = cards.firstIndex(where: { $0.toast.key == key }) {
            let old = cards[i], c = card(t)
            cards[i] = c
            place(animated: false, except: nil)
            // the new words come over the old ones, in the same place
            c.layoutSubtreeIfNeeded()
            c.arriveInPlace()
            old.leave(.replaced, animated: false)
            say(t)
            clock()
            return
        }
        let c = card(t)
        // It never takes the place of one you are pointing at, or of an Undo that is still running.
        var at = 0
        if isFanned { at = cards.count } else { while at < cards.count, cards[at].toast.undo != nil, t.undo == nil { at += 1 } }
        cards.insert(c, at: at)
        // each time over whatever sheet came meanwhile
        superview?.stack(self)
        place(animated: true, except: c)
        c.arrive()
        clock()
        while cards.count > Self.most, let last = cards.last(where: { $0 !== c }) { end(last, .dismissed) }
        say(t)
    }

    private func card(_ t: Toast) -> ToastCard {
        let c = ToastCard(t)
        c.onEnd = { [weak self, weak c] how in if let c { self?.end(c, how) } }
        addSubview(c)
        return c
    }

    private func say(_ t: Toast) {
        guard let w = window else { return }
        let level: NSAccessibilityPriorityLevel = t.urgent ? .high : .medium
        NSAccessibility.post(element: w, notification: .announcementRequested, userInfo: [.announcement: t.says, .priority: level.rawValue])
    }

    func end(_ c: ToastCard, _ how: Toast.End, animated: Bool = true) {
        guard let i = cards.firstIndex(where: { $0 === c }) else { return }
        cards.remove(at: i)
        if cards.isEmpty { isFanned = false }
        c.leave(how, animated: animated)
        place(animated: animated, except: nil)
        // the pointer may now be on nothing, which sends no event
        if isFanned, !pad.holdsPointer { fan(false) }
    }

    func has(_ key: String) -> Bool { cards.contains { $0.toast.key == key } }
    func settle(_ key: String) { cards.filter { $0.toast.key == key }.forEach { end($0, .settled) } }
    func endAll(_ how: Toast.End) { cards.forEach { end($0, how, animated: false) } }
    func change(_ key: String, _ body: (inout Toast) -> Void) {
        for c in cards where c.toast.key == key { body(&c.toast); c.rebuild() }
        place(animated: true, except: nil)
    }

    // MARK: Time

    /// One clock per card, and none while the pointer is on them. A card has at least 1.8 seconds left when it goes.
    private func clock() { if !isFanned { cards.forEach { $0.start() } } }
    func fan(_ on: Bool) {
        guard on != isFanned, !(on && cards.isEmpty) else { return }
        isFanned = on
        if on { cards.forEach { $0.pause() } }
        place(animated: true, except: nil)
        clock()
    }

    // MARK: Places

    /// Where each card stands: on each other's feet while spread out, else 14 further up and a twentieth smaller each.
    private func place(animated: Bool, except fresh: ToastCard?) {
        let x = bounds.width - Self.right - Self.width, floor = bounds.height - Self.bottom
        var up: CGFloat = 0
        for (i, c) in cards.enumerated() {
            let h = c.height
            let full = NSRect(x: x, y: floor - h - (isFanned ? up : CGFloat(i) * 14), width: Self.width, height: h)
            c.stand(at: full, scale: isFanned ? 1 : 1 - CGFloat(i) * 0.05, front: isFanned || i == 0, seen: isFanned || i < Self.seen, order: i, animated: animated && c !== fresh)
            up += h + 8
        }
        let tall = cards.isEmpty ? 0 : isFanned ? up : cards[0].height + 28
        pad.frame = NSRect(x: x, y: floor - tall, width: Self.width, height: tall)
    }
    override func setFrameSize(_ s: NSSize) {
        let new = s != frame.size
        super.setFrameSize(s)
        if new { place(animated: false, except: nil) }
    }

    /// Where the pointer counts as being on the stack, the gaps between the cards too.
    private final class Pad: NSView, MHoverAware {
        var pointer: ((Bool) -> Void)?
        private(set) var holdsPointer = false
        var hoverZone: NSRect? { bounds }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
        func pointerIs(at p: NSPoint?) {
            guard holdsPointer != (p != nil) else { return }
            // One that comes up under a pointer that lies still isn't pointed at: its time runs until somebody moves there.
            if p != nil, Hover.why != .moved { return }
            holdsPointer = p != nil
            pointer?(holdsPointer)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }
}

// MARK: - A card

@MainActor final class ToastCard: NSView, MGrounded, MHoverAware {
    var ground: Ground? { .paper }
    var toast: Toast
    var onEnd: ((Toast.End) -> Void)?
    private let back = PaperBack(lift: .floating, radius: DT.Radius.card)
    private var body: Body
    private let cross: Cross
    private var left: TimeInterval
    private var since = Date()
    private var timer: DispatchWorkItem?
    private var over = false
    private let born = CACurrentMediaTime()
    private var isFront = true
    /// Where its paper stands in the card (less than all of it behind the others).
    private var paper = NSRect.zero

    init(_ t: Toast) {
        toast = t
        left = t.lasts
        body = Body(t)
        cross = Cross()
        super.init(frame: .zero)
        wantsLayer = true
        for v in [back, body, cross] as [NSView] { addSubview(v) }
        cross.onClick = { [weak self] in self?.onEnd?(.dismissed) }
        wire()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(t.says)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }
    override var mouseDownCanMoveWindow: Bool { false }

    var height: CGFloat { body.height }
    #if DEBUG
    var body0: MButton? { body.button }
    var paper0: NSView { back }
    #endif

    private func wire() {
        // A new button is deaf for its first half second: a click meant for what was there before can't land on it.
        body.button?.onClick = { [weak self] in
            if let self, CACurrentMediaTime() - self.born >= 0.5 { self.press() }
        }
        body.onWords = toast.open == nil ? nil : { [weak self] in
            guard let self else { return }
            let open = self.toast.open
            self.onEnd?(.opened)
            open?()
        }
    }
    func press() {
        let t = toast
        guard t.undo != nil || t.action != nil else { return }
        onEnd?(t.undo == nil ? .acted : .undone)
        // whatever the button did about the pointer, the keyboard stays where it was
        (t.undo ?? t.action?.run)?()
    }
    /// The same card with other words.
    func rebuild() {
        let new = Body(toast)
        new.frame = body.frame
        new.alphaValue = body.alphaValue
        replaceSubview(body, with: new)
        body = new
        wire()
        setAccessibilityLabel(toast.says)
    }

    // MARK: Time

    func start() {
        guard timer == nil else { return }
        since = Date()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.onEnd?(.timedOut) } }
        timer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + left, execute: w)
    }
    func pause() {
        guard let w = timer else { return }
        w.cancel()
        timer = nil
        left = max(1.8, left - Date().timeIntervalSince(since))
    }

    // MARK: Moving

    /// The paper and where the words begin (in the stack), how much of the card and of the words is seen: they travel together.
    private struct Pose {
        var paper: NSRect, words: NSPoint, seen: Double, speaks: Double
        var numbers: [Double] { [paper.minX, paper.minY, paper.width, paper.height, words.x, words.y, seen, speaks] }
        static func paper(_ n: [Double]) -> NSRect { NSRect(x: n[0], y: n[1], width: max(0, n[2]), height: max(0, n[3])) }
    }
    private let way = Traveller()
    private var rest: Pose { Pose(paper: paper.offsetBy(dx: frame.minX, dy: frame.minY), words: frame.origin, seen: isSeen ? 1 : 0, speaks: isFront ? 1 : 0) }
    private var isSeen = true

    /// `full` is the whole card in the stack; behind others its paper is `scale` of that, on the same foot.
    func stand(at full: NSRect, scale: CGFloat, front: Bool, seen: Bool, order: Int, animated: Bool) {
        let was = rest
        frame = full
        // whole points, an even rest at the sides
        let w = full.width - 2 * (full.width * (1 - scale) / 2).rounded(), h = (full.height * scale).rounded()
        paper = NSRect(x: (full.width - w) / 2, y: full.height - h, width: w, height: h)
        back.frame = paper
        body.frame = bounds
        cross.frame = NSRect(x: -8, y: -8, width: 20, height: 20)
        layer?.zPosition = CGFloat(20 - order)
        isFront = front; isSeen = seen
        alphaValue = seen ? 1 : 0
        body.alphaValue = front ? 1 : 0
        setAccessibilityHidden(!front)
        if !front { showCross(false) }
        needsLayout = true
        if animated, was.numbers != rest.numbers || way.goes { go(from: was, to: rest, over: DT.Motion.notice) } else if !animated { way.stop(); for v in [self, body] as [NSView] { v.layer?.stopPlaying() }; back.stopPlaying() }
    }
    private func go(from: Pose, to: Pose, over time: TimeInterval, holds: Bool = false) {
        guard MMotion.canAnimate(self), let layer else { return }
        let calm = MMotion.reduceMotion, at = frame.origin
        way.go(from: from.numbers, to: to.numbers, over: calm ? DT.Motion.quick : time, holds: holds, clock: layer) { f, s in
            if !calm {
                back.play(f.map { Pose.paper($0).offsetBy(dx: -at.x, dy: -at.y) }, s)
                body.layer?.play(rects: f.map { NSRect(x: $0[4] - at.x, y: $0[5] - at.y, width: body.frame.width, height: body.frame.height) }, from: body.frame, s)
            }
            layer.play("opacity", f.map { Travel.ease($0[6], 0, 0.4) }, s)
            // the words come when it is in front, on a paper one can't see through, and go before the next one's stand there
            body.layer?.play("opacity", f.map { Travel.ease($0[7], 0.45, 0.97) }, s)
        }
    }

    /// Up from 24 below, a little smaller.
    func arrive() {
        layoutSubtreeIfNeeded()
        var from = rest
        from.paper = smaller(0.96).offsetBy(dx: 0, dy: 24)
        from.words.y += 24
        from.seen = 0; from.speaks = 0
        go(from: from, to: rest, over: DT.Motion.notice)
    }
    /// Other words on the same paper.
    func arriveInPlace() {
        var from = rest
        from.speaks = 0.4
        go(from: from, to: rest, over: DT.Motion.notice)
    }
    private func smaller(_ k: CGFloat) -> NSRect {
        let w = paper.width * k, h = paper.height * k
        return NSRect(x: frame.minX + paper.midX - w / 2, y: frame.minY + paper.maxY - h, width: w, height: h)
    }

    func leave(_ how: Toast.End, animated: Bool) {
        timer?.cancel()
        timer = nil
        onEnd = nil
        let told = toast.ended
        toast.ended = nil
        setAccessibilityHidden(true)
        if animated, MMotion.canAnimate(self) {
            var to = rest
            if how != .replaced { to.paper = smaller(0.96); to.words.y += 6 }
            to.seen = 0
            go(from: rest, to: to, over: DT.Motion.noticeOut, holds: true)
            showCross(false)
            DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.noticeOut + 0.02) { [weak self] in MainActor.assumeIsolated { self?.removeFromSuperview() } }
        } else { removeFromSuperview() }
        told?(how)
    }

    // MARK: The pointer

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard onEnd != nil, isFront else { return nil }
        let p = superview.map { convert(point, from: $0) } ?? point
        if over, cross.frame.insetBy(dx: -2, dy: -2).contains(p) { return cross }
        guard bounds.contains(p) else { return nil }
        return super.hitTest(point) ?? self
    }
    // What nothing on it wants ends here: passed on, it goes by way of the window to whatever has the keyboard, and a sheet
    // under the notice took a right click on it for one beside itself.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) {
        let on = p != nil && isFront && onEnd != nil
        if on != over { showCross(on) }
    }
    func showCross(_ on: Bool) {
        over = on
        cross.show(on)
    }

    // VoiceOver: the words, the button, and a way to put it away.
    override func accessibilityChildren() -> [Any]? { ([body.button] as [NSView?]).compactMap { $0 } }
    override func accessibilityPerformPress() -> Bool { guard toast.open != nil else { return false }; body.onWords?(); return true }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: "Dismiss") { [weak self] in self?.onEnd?(.dismissed); return true }]
    }

    // MARK: What is on it

    /// 12 all around and between who and the words; the button stands 16 from its three edges and at least 8 from the words. From 60 high.
    final class Body: NSView {
        let lead: NSView
        let words: Words
        private(set) var button: MButton?
        var onWords: (() -> Void)? { didSet { words.onClick = onWords } }

        init(_ t: Toast) {
            switch t.lead {
            case .icon(let n): lead = ArtIcon(MIcon.drawn(n)?.name ?? "check", size: 24)
            case .project(let path, let state):
                lead = Face(MProjectMark(ProjectFaces.shared.drawing(for: path), size: .tile), state)
            case .account(let a):
                let f = DataSpine.shared?.forecast(a.id) ?? .unknown
                lead = AccountRing(AccountPrefs.crest(for: a, in: MainWindowController.existing?.sessions.accounts ?? [a]), name: a.displayName, used: Self.used(a), tight: UsageWarmth.tight(MainWindowController.store?.usage[a.id]).map { CGFloat($0) }, standing: Self.standing(f), size: 32)
            }
            words = Words(t)
            super.init(frame: .zero)
            wantsLayer = true
            addSubview(lead)
            addSubview(words)
            if t.undo != nil { button = MButton("Undo", style: .secondary, symbol: "undo") }
            else if let a = t.action { button = MButton(a.word, style: t.isMain ? .primary : .secondary) }
            if let button { button.isFocusable = false; addSubview(button) }
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }

        private static func used(_ a: Account) -> CGFloat {
            (MainWindowController.store?.usage[a.id]?.session).map { CGFloat($0.used) } ?? AccountRing.unknown
        }
        private static func standing(_ f: Forecast) -> AccountStanding {
            switch f {
            case .unknown, .lasts: return .fine
            case .early: return .early
            case .out: return .out
            case .loggedOut: return .loggedOut
            }
        }

        private var room: CGFloat { ToastStack.width - 12 - 32 - 12 - (button == nil ? 12 : 16) - (button.map { $0.intrinsicContentSize.width + 8 } ?? 0) }
        var height: CGFloat { max(60, 24 + words.height(room)) }
        override func layout() {
            super.layout()
            let h = bounds.height, s = lead.intrinsicContentSize
            lead.frame = NSRect(x: 12 + (32 - s.width) / 2, y: ((h - s.height) / 2).rounded(), width: s.width, height: s.height)
            let t = words.height(room)
            words.frame = NSRect(x: 56, y: ((h - t) / 2).rounded(), width: room, height: t)
            if let button {
                let b = button.intrinsicContentSize
                button.frame = NSRect(x: bounds.width - 16 - b.width, y: ((h - b.height) / 2).rounded(), width: b.width, height: b.height)
            }
        }
    }

    /// The project's drawing with a small lantern on a disc of the paper at its lower right.
    private final class Face: NSView {
        private let mark: MProjectMark, lantern: LanternView?, disc = MLayerView(fill: DT.pop)
        init(_ mark: MProjectMark, _ state: LanternState?) {
            self.mark = mark
            lantern = state.map { LanternView($0, small: true) }
            super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
            addSubview(mark)
            if let lantern { disc.round = true; addSubview(disc); addSubview(lantern) }
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var clipsToBounds: Bool { get { false } set {} }
        override var intrinsicContentSize: NSSize { NSSize(width: 32, height: 32) }
        override func layout() {
            super.layout()
            mark.frame = bounds
            let r = NSRect(x: 32 + 5 - 12, y: 32 + 5 - 12, width: 12, height: 12)
            lantern?.frame = r
            disc.frame = r.insetBy(dx: -2, dy: -2)
        }
    }

    final class Words: NSView {
        private let title: String, detail: String, command: String?
        var onClick: (() -> Void)?
        init(_ t: Toast) { title = t.title; detail = t.detail; command = t.command; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        private var strong: NSFont { DT.font(.body, .semibold) }
        private var small: NSFont { DT.font(.footnote) }
        private var mono: NSFont { NSFont.monospacedSystemFont(ofSize: small.pointSize, weight: .regular) }

        /// Two lines at most, broken anywhere; what is left out shows as dots.
        private func code(_ w: CGFloat) -> [String] {
            guard let command else { return [] }
            let one = max(2, Int(w / MType.width("0", mono)))
            var rest = command.replacingOccurrences(of: "\n", with: " ")[...], out: [String] = []
            while !rest.isEmpty, out.count < 2 {
                // the last line there is room for shows as much as it can
                if out.count == 1, rest.count > one { out.append(rest.prefix(one - 1).trimmingCharacters(in: .whitespaces) + "…"); return out }
                let end = rest.index(rest.startIndex, offsetBy: one, limitedBy: rest.endIndex) ?? rest.endIndex
                var cut = end
                // at a space when there is one near the end
                if end < rest.endIndex, let s = rest[..<end].lastIndex(of: " "), rest.distance(from: s, to: end) < one / 2 { cut = rest.index(after: s) }
                out.append(String(rest[..<cut]))
                rest = rest[cut...]
            }
            return out
        }
        /// Alone, the title may take three lines.
        private func heading(_ w: CGFloat) -> [String] {
            guard command == nil, detail.isEmpty else { return [title] }
            let l = MWords.wrap(title, strong, w)
            return l.count <= 3 ? l : Array(l[..<2]) + [l[2...].joined(separator: " ")]
        }
        private func second(_ w: CGFloat) -> [String] {
            guard command == nil, !detail.isEmpty else { return [] }
            let l = MWords.wrap(detail, small, w)
            return l.count <= 2 ? l : [l[0], l[1...].joined(separator: " ")]
        }
        private var lines: (CGFloat, CGFloat, CGFloat) { (DT.line(strong.pointSize), DT.line(small.pointSize), 18) }
        func height(_ w: CGFloat) -> CGFloat { CGFloat(heading(w).count) * lines.0 + CGFloat(second(w).count) * lines.1 + CGFloat(code(w).count) * lines.2 }

        override func draw(_ dirtyRect: NSRect) {
            let w = bounds.width
            var y: CGFloat = 0
            func put(_ s: String, _ f: NSFont, _ c: NSColor, _ h: CGFloat) { MDraw.words(s, in: NSRect(x: 0, y: y, width: w, height: h), font: f, color: c, line: h); y += h }
            for s in heading(w) { put(s, strong, DT.ink, lines.0) }
            for s in second(w) { put(s, small, DT.ink3, lines.1) }
            for s in code(w) { put(s, mono, DT.ink, lines.2) }
        }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() } }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
        override func isAccessibilityElement() -> Bool { false }
    }

    /// A round button at the card's corner, there while the pointer is on the card.
    private final class Cross: MInteractiveView {
        private let ground = MPlate(diameter: 20)
        override var washOver: NSView? { ground }
        init() {
            super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
            wantsLayer = true
            addSubview(ground)
            let i = ArtIcon("close", size: 11, tint: DT.ink2)
            i.frame = NSRect(x: 4.5, y: 4.5, width: 11, height: 11)
            addSubview(i)
            ground.put(on: bounds)
            accessibilityText = "Dismiss"
            isFocusable = false
            alphaValue = 0
        }
        required init?(coder: NSCoder) { fatalError() }
        override var clipsToBounds: Bool { get { false } set {} }
        override var washRadius: CGFloat { 10 }
        func show(_ on: Bool) {
            guard (alphaValue == 1) != on else { return }
            let from = layer.flatMap { MMotion.current($0, "opacity") }
            alphaValue = on ? 1 : 0
            guard MMotion.canAnimate(self), let layer else { return }
            MMotion.run(layer, "opacity", from: from, to: Float(on ? 1 : 0), duration: DT.Motion.fast, key: "mochi.opacity")
        }
    }
}
