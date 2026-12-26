import AppKit

// One pass of the Accounts sheet: the paper, the slip it is while closed, its front and its back. Where it stands is
// decided by the tray (AccountPasses.swift); it only knows how to get there: another place, another width, turned over.
// Everything moves on Core Animation from wherever it is seen now, so any of it can be turned round halfway.

@MainActor
final class PassView: MInteractiveView {
    let id: String
    weak var tray: PassesView?
    private(set) var facts = PassFacts(id: "")
    private(set) var isOpen = false
    private var slot: PassesView.Slot?
    /// What turns: the front with its paper, and the back with its own, there only while it is seen.
    private let near = Side(), slip = SlipFace()
    private var front: FrontFace?, far: Side?, rear: RearFace?
    private var turned = false
    private var moveRun = 0
    private let turning = Traveller()
    private var turnRun = 0
    /// It was opened or closed just now: one face goes, the other comes.
    private var switched = false
    private var held: (at: NSPoint, frame: CGRect, carried: Bool)?
    var isLifted = false

    /// Paper, and what is on it seen through the paper's shape.
    private final class Side: NSView {
        let paper = PassPaper(), clip = PaperClip(radius: PassPaper.foot)
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            addSubview(paper); addSubview(clip)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var clipsToBounds: Bool { get { false } set {} }
        func fit(_ z: CGSize) { setFrameSize(z); paper.setFrameSize(z); clip.setFrameSize(z) }
        override func hitTest(_ p: NSPoint) -> NSView? { let h = super.hitTest(p); return h === self || h === clip ? superview : h }
    }

    init(_ id: String) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        addSubview(near)
        near.clip.addSubview(slip)
        onClick = { [weak self] in self?.act() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var clipsToBounds: Bool { get { false } set {} }

    // MARK: Standing

    func stand(_ s: PassesView.Slot, deck: Bool, alone: Bool, facts f: PassFacts, turned back: Bool, moves: Bool) {
        let was = isOpen, z = s.frame.size
        wrote = way.now.map { ($0.at[3], $0.at[4]) } ?? (slip.frame.minX, 0)
        facts = f
        slot = s
        isOpen = s.side == .open
        slip.show(f, seen: s.seen, height: z.height, deck: deck, alone: alone)
        slip.frame = NSRect(x: s.side == .right ? z.width - s.seen : 0, y: 0, width: s.seen, height: z.height)
        near.fit(z)
        if isOpen {
            let v = front ?? FrontFace()
            if front == nil { front = v; v.pass = self; near.clip.addSubview(v) }
            v.frame = NSRect(origin: .zero, size: z)
            v.show(f, alone: alone)
        }
        if back || (turned && isOpen) {
            let side = far ?? Side(), v = rear ?? RearFace()
            if far == nil { far = side; rear = v; v.pass = self; side.clip.addSubview(v); addSubview(side); side.isHidden = !turned }
            side.fit(z)
            v.frame = NSRect(origin: .zero, size: z)
            v.show(f, alone: alone)
        }
        if was != isOpen, moves { switched = true }
        if was, !isOpen { closeOver() }
        if !isOpen { keepInSight(s.frame.minX) }
        if back != turned, isOpen { turn(back, moves: moves) }
        updateLift()
        if !moves { settle() } else if switched { slip.isHidden = false }
        accessibilityText = f.spoken()
        syncFocus()
    }

    /// The pass has its place at once, and only on the screen it goes there: closed at the right, most of the open face that
    /// fades on it lies beyond the window then, as far as AppKit knows, and what is out of sight loses its drawing in that very
    /// turn. All that was written on it was gone in the first picture (26 Dec). So the face lies further left, inside the
    /// window, and is shown where it belongs (`glide`).
    private func keepInSight(_ x: CGFloat) {
        #if DEBUG
        if FilmPace.without.contains("sight") { return }
        #endif
        guard let room = superview?.bounds.width else { return }
        for v in [front, rear] as [NSView?] { if let v { v.frame.origin.x = min(0, room - x - v.frame.width) } }
    }

    /// Closed while it shows its back: what is written there fades on the front's paper.
    private func closeOver() {
        turnRun += 1; turning.stop()
        for s in [near, far] { s?.layer?.stopPlaying(); s?.isHidden = false }
        near.alphaValue = 1
        // on its way back to the front already: the back goes at once, or it stood over the front until the end
        guard turned, let v = rear else { far?.removeFromSuperview(); far = nil; rear = nil; return }
        turned = false
        near.clip.addSubview(v)
        front?.isHidden = true
        far?.removeFromSuperview()
        far = nil
    }

    /// Everything as it is at rest.
    func settle() {
        way.stop()
        switched = false
        moveRun += 1
        layer?.removeAnimation(forKey: "akari.play.transform.translation.x")
        near.paper.stop()
        near.clip.layer?.stopPlaying()
        for v in [slip, front, rear] as [NSView?] { v?.layer?.stopPlaying() }
        slip.isHidden = isOpen
        front?.isHidden = !isOpen
        if !isOpen {
            front?.removeFromSuperview(); front = nil
            rear?.removeFromSuperview(); rear = nil
            far?.removeFromSuperview(); far = nil
        }
        if !turning.goes { near.isHidden = turned; far?.isHidden = !turned }
    }

    /// Its left edge in the tray, its width, how much of its open face is seen instead of the slip's, and how far from that
    /// edge the slip and the open face begin.
    private let way = Traveller()
    private var rest: [Double] { [frame.minX, frame.width, isOpen ? 1 : 0, slip.frame.minX, 0] }
    /// Where slip and face began before it was given its place.
    private var wrote: (slip: Double, face: Double) = (0, 0)
    var goes: Bool { way.goes }
    /// Where it is seen now, in the tray.
    var shown: CGRect { way.now.map { CGRect(x: $0.at[0], y: frame.minY, width: $0.at[1], height: frame.height) } ?? frame }

    /// It stands where it belongs; it goes there from where it was seen, as fast as it was. `cut`: so much of its left side
    /// was under its neighbour and would be over it now; `old` is without that, and what is written keeps its place.
    func glide(from old: CGRect, cut: CGFloat = 0) {
        guard abs(old.minX - frame.minX) >= 0.5 || abs(old.width - frame.width) >= 0.5 || switched || way.goes else { if !way.goes { settle() }; return }
        guard let layer, MMotion.canAnimate(self), !MMotion.reduceMotion else { settle(); return }
        moveRun += 1
        let mine = moveRun, opens = isOpen, faces = switched || way.now.map { $0.at[2] != rest[2] } == true
        switched = false
        // Held until `settle`: the face that goes is only taken away there, and that timer is always a little late. Let go
        // before, it stood there again at full strength for some frames, over or under the other one (26 Dec).
        var holds = true
        var soft = true
        #if DEBUG
        holds = !FilmPace.without.contains("hold")
        soft = !FilmPace.without.contains("fade")
        if FilmPace.without.contains("join") { wrote = (slip.frame.minX, 0) }
        #endif
        let part = way.now?.at[2] ?? (faces ? 1 - rest[2] : rest[2])
        let from: [Double] = [old.minX, old.width, part, wrote.slip - cut, wrote.face - cut]
        // The slip has gone before the open face is there, but the one pass's face comes while the other's goes: with a pause
        // between them the whole tray went pale for a moment.
        let slipGoes = soft ? (0, 0.3) : (0.05, 0.5), faceComes = soft ? (0.1, 0.7) : (0.35, 0.95)
        func face(_ n: [Double]) -> Double { Travel.ease(n[2], faceComes.0, faceComes.1) }
        way.go(from: from, given: way.now.map { (from, $0.speed) }, to: rest, over: DT.Motion.pass, holds: holds, clock: layer) { f, s in
            layer.play("transform.translation.x", f.map { $0[0] - frame.minX }, s)
            let own = f.map { CGRect(x: 0, y: 0, width: max(1, $0[1]), height: frame.height) }
            near.paper.glide(own, s)
            near.clip.play(own, s)
            slip.layer?.play("transform.translation.x", f.map { $0[3] - slip.frame.minX }, s)
            for v in [front, rear] as [NSView?] where v?.superview === near.clip { v?.layer?.play("transform.translation.x", f.map { $0[4] - (v?.frame.minX ?? 0) }, s) }
            guard faces else { return }
            slip.layer?.play("opacity", f.map { 1 - Travel.ease($0[2], slipGoes.0, slipGoes.1) }, s)
            front?.isHidden = false
            front?.layer?.play("opacity", f.map(face), s)
            if !opens, let rear, rear.superview === near.clip { rear.layer?.play("opacity", f.map(face), s) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.pass) { [weak self] in
            MainActor.assumeIsolated { if let self, self.moveRun == mine { self.settle() } }
        }
    }

    // MARK: Turning over

    /// About its middle, seen from 1600 away.
    private static func pose(_ angle: Double, _ l: CALayer) -> CATransform3D {
        let b = l.bounds, x = b.width * (0.5 - l.anchorPoint.x), y = b.height * (0.5 - l.anchorPoint.y)
        var eye = CATransform3DIdentity
        eye.m34 = -1 / 1600
        let turn = CATransform3DConcat(CATransform3DMakeRotation(angle, 0, 1, 0), eye)
        return CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-x, -y, 0), turn), CATransform3DMakeTranslation(x, y, 0))
    }
    private func turn(_ back: Bool, moves: Bool) {
        turned = back
        turnRun += 1
        let mine = turnRun, end = back ? 1.0 : 0, time = DT.Motion.pass
        guard moves, let far, let a = near.layer, let b = far.layer, let layer, MMotion.canAnimate(self), !MMotion.reduceMotion else {
            endTurn()
            return
        }
        near.isHidden = false; far.isHidden = false
        turning.go(from: [1 - end], to: [end], over: time, holds: true, clock: layer) { f, s in
            let angles = f.map { $0[0] * .pi }
            a.play("transform", angles.map { NSValue(caTransform3D: Self.pose($0, a)) }, s)
            b.play("transform", angles.map { NSValue(caTransform3D: Self.pose($0 - .pi, b)) }, s)
            // only the side that faces you
            a.play("opacity", angles.map { $0 < .pi / 2 ? 1 : 0 }, s)
            b.play("opacity", angles.map { $0 < .pi / 2 ? 0 : 1 }, s)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + time) { [weak self] in
            MainActor.assumeIsolated { if let self, self.turnRun == mine { self.endTurn() } }
        }
    }
    private func endTurn() {
        turning.stop()
        for s in [near, far] { s?.layer?.stopPlaying() }
        near.isHidden = turned
        far?.isHidden = !turned
        if !turned { far?.removeFromSuperview(); far = nil; rear = nil }
    }
    var isTurning: Bool { turning.goes }
    var removeButton: MButton? { rear?.remove }

    // MARK: Pointer

    override var focusRadius: CGFloat? { nil }
    override func syncFocus() { super.syncFocus(); slip.ringed = !isOpen && showsFocus }
    override func hoverChanged() { updateLift() }
    /// A slip comes up a little under the pointer, and is pushed down again.
    private func updateLift() {
        guard let layer else { return }
        let key = "pass.lift", to: CGFloat = isOpen && !isLifted ? 0 : isLifted ? -6 : isPressed ? -2 : isHovered ? -6 : 0
        let now = (layer.animation(forKey: key) as? CABasicAnimation)?.toValue as? CGFloat ?? 0
        guard now != to else { return }
        guard MMotion.canAnimate(self), !MMotion.reduceMotion else { layer.removeAnimation(forKey: key); return }
        let from = layer.animation(forKey: key) == nil ? 0 : layer.presentation()?.value(forKeyPath: "transform.translation.y") as? CGFloat ?? now
        MMotion.run(layer, "transform.translation.y", from: from, to: to, duration: DT.Motion.slide, hold: true, key: key) { [weak self] in
            if to == 0 { self?.layer?.removeAnimation(forKey: key) }
        }
    }

    override func mouseDown(with e: NSEvent) {
        MTip.hide()
        held = (e.locationInWindow, frame, false)
        if !isOpen { isPressed = true; updateLift() }
    }
    override func mouseDragged(with e: NSEvent) {
        guard var h = held, let tray else { return }
        let dx = e.locationInWindow.x - h.at.x
        if !h.carried {
            guard abs(dx) > DT.Space.s4, tray.canCarry(id) else { return }
            h.carried = true
            h.frame = frame
            held = h
            isPressed = false
            NSCursor.closedHand.push()
        }
        tray.carry(self, by: dx, from: h.frame)
    }
    override func mouseUp(with e: NSEvent) {
        guard let h = held else { return }
        held = nil
        isPressed = false
        if h.carried { NSCursor.pop(); tray?.drop(); return }
        updateLift()
        let p = convert(e.locationInWindow, from: nil)
        guard bounds.contains(p) else { return }
        if !isOpen { act() } else if !turned, let front, p.x < front.column { tray?.turn() }
    }
    func letGo() { if held?.carried == true { NSCursor.pop() }; held = nil; isLifted = false; updateLift() }
    override func rightMouseDown(with e: NSEvent) { MTip.hide(); tray?.menu(for: id, from: self) }

    private func act() {
        guard !isOpen else { return }
        tray?.open(id)
        tray?.takeKeyboard()
    }
    override func perform() { act() }

    // MARK: Keyboard

    override func keyDown(with e: NSEvent) {
        if tray?.keys(e) == true { return }
        // Space and Return open a slip; the open pass has nothing of its own for them
        if isOpen, [49, 36, 76].contains(e.keyCode) { return }
        super.keyDown(with: e)
    }
    func editName() { if !turned { front?.name.edit() } }
    /// True when somebody was writing in the name: it is as it was before.
    func leaveName() -> Bool {
        guard let n = front?.name, n.isEditing else { return false }
        n.putBack()
        return true
    }
    /// After turning the keyboard is on the button that turns it back, or with the pass when the pointer did it.
    func focusTurn() { window?.makeFirstResponder(KeyboardNav.active ? (turned ? rear?.turn : front?.turn) ?? self : self) }
    func pressStamp() { front?.stamp?.press() }

    // MARK: VoiceOver

    override func accessibilityRole() -> NSAccessibility.Role? { isOpen ? .group : .button }
    override func accessibilityHelp() -> String? { isOpen ? "Left and right arrow go to the next account. With Option they change the order." : "Opens this account" }
    override func accessibilityChildren() -> [Any]? {
        guard isOpen else { return [] }
        return turned ? rear.map { [$0] } : front.map { [$0] }
    }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [(-1, "Move left"), (1, "Move right")].filter { tray?.canMove(id, by: $0.0) == true }.map { by, name in
            NSAccessibilityCustomAction(name: name) { [weak self] in
                guard let self else { return false }
                self.tray?.move(self.id, by: by)
                return true
            }
        }
    }
}

// MARK: - A slip

/// Closed: the crest, the name down its length, and at the foot a stamp or a few words when there is something to say.
@MainActor
final class SlipFace: NSView {
    var ringed = false { didSet { if ringed != oldValue { needsDisplay = true } } }
    private var made: (facts: PassFacts, seen: CGFloat, height: CGFloat, deck: Bool, alone: Bool)?

    init() { super.init(frame: .zero); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func show(_ f: PassFacts, seen w: CGFloat, height h: CGFloat, deck: Bool, alone: Bool) {
        // while it is the open pass nothing of it is seen
        let w = w > PassesView.loose ? (made?.seen ?? PassesView.loose) : w
        if let m = made, m.facts == f, m.seen == w, m.height == h, m.deck == deck, m.alone == alone { return }
        made = (f, w, h, deck, alone)
        subviews.forEach { $0.removeFromSuperview() }
        func put(_ v: NSView, _ y: CGFloat, _ z: CGSize) {
            v.frame = NSRect(x: ((w - z.width) / 2 * 2).rounded() / 2, y: y, width: z.width, height: z.height)
            addSubview(v)
        }
        let top = DT.Space.s24, crest: CGFloat = !deck ? 48 : w >= 40 ? 32 : max(16, min(32, w - DT.Space.s4))
        put(CrestView(f.crest, size: crest, tint: f.standing == .draft ? CrestView.pale : nil), top, CGSize(width: crest, height: crest))
        var foot = h - top
        if case .loggedOut = f.standing {
            foot -= stamp(.slip("Logged out", wants: true), foot, put)
        } else if f.isDefault, !alone {
            foot -= stamp(.slip("Default", wants: false), foot, put)
        } else if let word = f.word() {
            let v = DownWords(word.words, font: DT.font(.footnote), color: word.wants ? DT.needs : DT.ink3)
            foot -= v.length
            put(v, foot, CGSize(width: v.line, height: v.length))
        } else if !deck, let used = f.five?.used {
            foot -= SlipNumber.size.height
            put(SlipNumber(used), foot, SlipNumber.size)
        }
        let v = DownWords(f.name, font: DT.iowan(deck ? 15 : 28, bold: deck)), y = top + crest + DT.Space.s16
        put(v, y, CGSize(width: v.line, height: max(0, min(v.length, foot - DT.Space.s16 - y))))
    }
    private func stamp(_ k: StampView.Kind, _ foot: CGFloat, _ put: (NSView, CGFloat, CGSize) -> Void) -> CGFloat {
        let v = StampView(k), z = StampView.room(k)
        put(v, foot - z.height, z)
        v.speak(nil)
        return z.height
    }
    override func draw(_ dirtyRect: NSRect) {
        guard ringed else { return }
        let w = DT.Size.focusRing, r = bounds.insetBy(dx: DT.Space.s4 + w / 2, dy: DT.Space.s4 + w / 2), p = MDraw.rounded(r, min(DT.Radius.card, r.width / 2) - w / 2)
        DT.focus.setStroke()
        p.lineWidth = w
        p.stroke()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// What is used of the five hours, at the foot of a slip that has nothing else to say.
@MainActor
private final class SlipNumber: NSView {
    static let size = CGSize(width: 72, height: 20)
    private let used: Int
    init(_ used: Int) { self.used = used; super.init(frame: .zero); setAccessibilityElement(false) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let f = DT.tabular(.footnote), s = PlanShare.words(Double(used))
        MDraw.words(s, in: bounds, font: f, color: UsageWarmth.words(Double(used) / 100), align: .center)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

// MARK: - The front

/// Its crest, a perforation, and the stub: the name, whose it is, and the one thing to do.
@MainActor
final class FrontFace: NSView {
    /// The stub is always this wide; what a narrow window takes, it takes from the crest.
    static let stub: CGFloat = 288
    weak var pass: PassView?
    private(set) var name = PassName("")
    let turn = MButton("Turn over", style: .ghost)
    private(set) var stamp: StampView?
    private var facts: PassFacts?, alone = false
    /// Rebuilt with the facts; the name stays, somebody may be writing in it.
    private var parts: [NSView] = []
    private var layouts: [() -> Void] = []
    private var trouble: String?
    var column: CGFloat { bounds.width - Self.stub }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        turn.onClick = { [weak self] in self?.pass?.tray?.turn() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { let h = super.hitTest(p); return h === self ? nil : h }

    func show(_ f: PassFacts, alone: Bool) {
        guard facts != f || self.alone != alone else { return }
        if facts == nil { makeName(f) }
        facts = f; self.alone = alone
        if f.standing != .draft { name.show(f.name) }
        build()
    }
    private func makeName(_ f: PassFacts) {
        let draft = f.standing == .draft
        name = PassName(draft ? pass?.tray?.draftName ?? "" : f.name, hint: draft ? "Its name" : "")
        name.onKeep = { [weak self] n in if !draft, let id = self?.facts?.id { self?.pass?.tray?.hands?.rename(id, n) } }
        name.onDone = { [weak self] in
            // (Escape in the name of a new pass only leaves the name)
            if draft, self?.window?.currentEvent?.keyCode != 53 { self?.finish() } else { self?.pass?.tray?.takeKeyboard() }
        }
        name.onChange = { [weak self] n in if draft { self?.pass?.tray?.draftName = n; self?.trouble = nil; self?.build() } }
        addSubview(name)
    }
    private func finish() {
        name.window?.makeFirstResponder(pass)
        if let t = pass?.tray?.hands?.add(name.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) { trouble = t; build() }
    }

    private func build() {
        guard let f = facts, let tray = pass?.tray else { return }
        parts.forEach { $0.removeFromSuperview() }
        parts = []; layouts = []; stamp = nil
        func put(_ v: NSView, _ at: @escaping () -> NSRect) {
            parts.append(v)
            addSubview(v)
            layouts.append { [weak v] in v?.frame = at() }
        }
        func words(_ s: String, _ c: NSColor = DT.ink2) -> MWords { MWords(s, font: DT.font(.body), color: c, line: 20) }
        let text = Self.stub - DT.Space.s32 - DT.Space.s24, x = { [unowned self] in self.column + DT.Space.s32 }

        // the crest, and what is stamped over it
        var kind: StampView.Kind?
        if case .loggedOut = f.standing { kind = .loggedOut } else if f.isDefault, !alone { kind = .startsHere }
        let z = min(264, column - DT.Space.s8, bounds.height - (kind == .startsHere ? 120 : 64)).rounded(.down), up: CGFloat = kind == .startsHere ? DT.Space.s16 : 0
        let known = f.isIn
        put(CrestView(f.crest, size: z, printed: true, tint: known ? nil : CrestView.pale)) { [unowned self] in
            NSRect(x: ((self.column - z) / 2).rounded(), y: ((self.bounds.height - z) / 2 - up).rounded(), width: z, height: z)
        }
        if let kind {
            let s = StampView(kind), r = StampView.room(kind)
            stamp = s
            put(s) { [unowned self] in
                NSRect(x: (self.column / 2 - r.width / 2).rounded(), y: kind == .loggedOut ? (self.bounds.height / 2 - r.height / 2).rounded() : self.bounds.height - 28 - kind.size.height / 2 - r.height / 2,
                       width: r.width, height: r.height)
            }
        }

        // whose it is
        layouts.append { [unowned self] in self.name.frame = NSRect(x: self.column + DT.Space.s24, y: DT.Space.s32, width: text + DT.Space.s8, height: 44) }
        var y: CGFloat = 76
        func line(_ s: String) {
            let at = y, v = words(s)
            v.overflow = .fade
            put(v) { NSRect(x: x(), y: at, width: text, height: 20) }
            y += 20
        }
        if f.standing == .draft {
            let folder = AccountWork.folderName(name.field.stringValue)
            let v = words(folder.isEmpty ? "Name it as you like. You can change it later." : "Its folder will be ~/.claude-accounts/\(folder)"), h = v.size(within: text).height, at = y
            put(v) { NSRect(x: x(), y: at, width: text, height: h) }
            y += h
        } else {
            if !f.email.isEmpty { line(f.email) }
            if !f.plan.isEmpty {   // a team's plan names its seat and its organisation, and that can take two lines
                let v = words(f.plan), h = v.size(within: text).height, at = y
                put(v) { NSRect(x: x(), y: at, width: text, height: h) }
                y += h
            }
        }

        // from the foot upwards: the way to the back, the one thing to do, and why
        var foot: CGFloat = DT.Space.s24
        func button(_ b: MButton, plain: Bool = false) {
            let s = b.intrinsicContentSize, from = foot
            put(b) { [unowned self] in NSRect(x: x() - (plain ? DT.Space.s8 : 0), y: self.bounds.height - from - s.height, width: s.width, height: s.height) }
            foot += s.height + DT.Space.s8
        }
        let id = f.id
        if f.standing == .draft {
            if tray.facts.count > 1 { button(MButton("Cancel", style: .ghost) { [weak tray] in tray?.hands?.stopAdding() }, plain: true) }
            button(MButton("Continue", style: .primary) { [weak self] in self?.finish() })
        } else {
            button(turn, plain: true)
        }
        var back: MButton { let b = MButton(PassFacts.wayBack) { [weak tray] in tray?.makeDefault(nil) }; b.toolTip = "New sessions then start \(StartAccount.Rule.now.place)"; return b }
        switch f.standing {
        case .loggedOut, .never: button(MButton("Log in", style: .primary) { [weak tray] in tray?.hands?.logIn(id) })
        case .loggingIn(let tab):
            if let s = f.sessions.first(where: { $0.tab == tab }) { button(MButton("Go to it", style: .primary) { [weak tray] in tray?.hands?.show(s) }) }
        case .out where !alone && !f.isDefault: button(MButton("Start new sessions here") { [weak tray] in tray?.makeDefault(id) })
        case .out where !alone: button(back)
        case .fine where !alone && f.isDefault, .early where !alone && f.isDefault: button(back)
        case .fine, .early: if !alone { button(MButton("Start new sessions here", style: .primary) { [weak tray] in tray?.makeDefault(id) }) }
        default: break
        }
        var isOut: Bool { if case .out = f.standing { return true }; return false }
        let tell = f.five != nil && isOut ? nil   // its window says when it is back
            : f.standing == .draft ? (words: trouble ?? "A session opens in which you log in with that account.", wants: trouble != nil) : f.tell()
        // In a low window the two windows need the room of its second line.
        let isLow = bounds.height < PassesView.high - 48 && f.five != nil
        if var tell {
            if isLow, case .early(let at, _) = f.standing { tell.words = "Runs out around \(Forecast.clock(at))" }
            let v = words(tell.words, tell.wants ? DT.needs : DT.ink2), h = v.size(within: text).height, from = foot
            put(v) { [unowned self] in NSRect(x: x(), y: self.bounds.height - from - h, width: text, height: h) }
            foot += h + DT.Space.s8
        }

        // what is used of its plan, and when that starts over
        if let five = f.five, let week = f.week {
            // Without room for the bars the numbers and the resets still stand there.
            let free = bounds.height - foot - y, bars = free >= UsageWindowView.high * 2 + DT.Space.s12 * 2, high = bars ? UsageWindowView.high : UsageWindowView.low
            let gap = min(DT.Space.s16, max(DT.Space.s4, ((free - high * 2) / 3).rounded(.down)))
            var at = y + max(gap, min(DT.Space.s24, free - high * 2 - gap * 2))
            for v in [UsageWindowView(five, when: f.when, bar: bars), UsageWindowView(week, bar: bars)] {
                let top = at
                put(v) { NSRect(x: x(), y: top, width: text, height: high) }
                at += high + gap
            }
            y = at - gap
        } else if !f.unread.isEmpty {
            let v = MWords(f.unread, font: DT.font(.footnote), color: DT.ink3, line: 16), h = v.size(within: text).height, at = y + DT.Space.s24
            put(v) { NSRect(x: x(), y: at, width: text, height: h) }
            y = at + h
        }

        // the only account has nothing to choose, so its stub shows what is open on it
        if alone, f.standing != .draft, !f.sessions.isEmpty {
            let top = y + DT.Space.s24
            let room = Int((bounds.height - foot - top - 24) / DT.Size.row), rows = f.sessions.prefix(max(0, min(5, room)))
            if !rows.isEmpty {
                put(MWords("Open now", font: DT.font(.caption, .medium), color: DT.ink3)) { NSRect(x: x(), y: top + 5, width: text, height: 14) }
                for (i, s) in rows.enumerated() {
                    put(RearFace.row(s, place: false) { [weak tray] in tray?.hands?.show(s) }) {
                        NSRect(x: x() - DT.Space.s8, y: top + 24 + CGFloat(i) * DT.Size.row, width: text + DT.Space.s16, height: DT.Size.row)
                    }
                }
            }
        }
        layouts.forEach { $0() }
        needsDisplay = true
    }

    override func setFrameSize(_ s: NSSize) {
        let new = s != frame.size
        super.setFrameSize(s)
        if new { build() }
    }

    /// The holes of the perforation: the tray shows through.
    override func draw(_ dirtyRect: NSRect) {
        PassPaper.tray.setFill()
        let r: CGFloat = 2.2, step = DT.Space.s12
        var y = step * 1.5
        while y <= bounds.height - step {
            NSBezierPath(ovalIn: NSRect(x: column - r, y: y - r, width: r * 2, height: r * 2)).fill()
            y += step
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

// MARK: - The back

/// The facts: which crest it wears, its plan and folder, what is used, what is open on it.
@MainActor
final class RearFace: NSView {
    weak var pass: PassView?
    let turn = MButton("Turn back", style: .ghost)
    private let title = MWords("", font: DT.verdict()), marks = Choices("Crest"), tints = Choices("Colour"), scroll = NSScrollView(), list = Rows()
    private(set) var remove: MButton?
    private var facts: PassFacts?, alone = false, tall: CGFloat = 0

    private final class Rows: NSView { override var isFlipped: Bool { true } }
    /// The facts go on past the edge.
    private let over = PaletteFade(down: false), under = PaletteFade(down: true)

    /// Controls of which one is chosen: the arrows go from one to the next and choose it.
    final class Choices: NSView {
        init(_ name: String) {
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.radioGroup)
            setAccessibilityLabel(name)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        var all: [MInteractiveView] { subviews.compactMap { $0 as? MInteractiveView } }
        var hasKeyboard: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) == true }
        func focus() { if let v = all.first(where: \.isSelected) { window?.makeFirstResponder(v) } }
        override func keyDown(with e: NSEvent) {
            guard let by = [123: -1, 126: -1, 124: 1, 125: 1][Int(e.keyCode)], e.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return super.keyDown(with: e) }
            let free = all.filter(\.isEnabled)
            guard let i = free.firstIndex(where: { window?.firstResponder === $0 }) else { return super.keyDown(with: e) }
            KeyboardNav.begin()
            free[(i + by + free.count) % free.count].perform()
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        title.overflow = .fade
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.documentView = list
        MScroll.install(scroll, reserve: false)
        [title, marks, scroll, over, under, turn].forEach(addSubview)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        turn.onClick = { [weak self] in self?.pass?.tray?.turn() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { let h = super.hitTest(p); return h === self ? nil : h }

    static func row(_ s: PassSession, place: Bool, _ act: @escaping () -> Void) -> MRow {
        let r = MRow(s.title, detail: place ? s.place : nil, leading: .view(LanternView(s.state, size: DT.Size.lantern))) { act() }
        r.isEnabled = s.tab != nil || s.host != nil
        r.disabledReason = r.isEnabled ? nil : "It runs outside \(AppName.shown), in an app that can’t be brought forward from here"
        r.accessibilityText = "\(s.title), \(s.state.words), \(s.place)"
        return r
    }

    func show(_ f: PassFacts, alone: Bool) {
        guard facts != f || self.alone != alone, let tray = pass?.tray else { return }
        let id = f.id, crestKeys = marks.hasKeyboard, tintKeys = tints.hasKeyboard
        facts = f; self.alone = alone
        title.text = f.name
        marks.subviews.forEach { $0.removeFromSuperview() }
        for k in Crest.names {
            marks.addSubview(CrestChoice(k, chosen: k == f.crest, takenBy: tray.facts.first { $0.id != id && $0.crest == k }.map { $0.standing == .draft ? "the new one" : $0.name }) { [weak tray] in
                tray?.hands?.wear(id, crest: k)
            })
        }
        remove?.removeFromSuperview()
        remove = nil
        if !alone {
            let b = MButton("Remove account…", style: .ghost)
            b.onClick = { [weak tray, weak b] in if let b { tray?.hands?.remove(id, from: b) } }
            b.isEnabled = f.staysBecause == nil
            b.disabledReason = f.staysBecause
            addSubview(b)
            remove = b
        }

        list.subviews.forEach { $0.removeFromSuperview() }
        func quiet(_ t: String, _ act: @escaping (MButton) -> Void) -> MButton {
            let b = MButton(t, style: .ghost)
            b.onClick = { [weak b] in if let b { act(b) } }
            return b
        }
        let start = quiet("New session…") { [weak tray] b in tray?.hands?.newSession(id, from: b) }
        start.opensMenu = true
        start.isEnabled = f.noSessionBecause == nil
        start.disabledReason = f.noSessionBecause
        list.addSubview(PassFact("Email", f.email.isEmpty ? "Not logged in yet" : f.email))
        list.addSubview(PassFact("Plan", f.plan.isEmpty ? "Not known yet" : f.plan, button: quiet("Manage on claude.ai") { [weak tray] _ in tray?.hands?.manage(id) }))
        list.addSubview(PassFact("Usage", f.usage, button: quiet("Show usage") { [weak tray] _ in tray?.hands?.usage(id) }))
        list.addSubview(PassFact("Activity", f.activity.isEmpty ? "Nothing yet" : f.activity, button: quiet("Show activity") { [weak tray] _ in tray?.hands?.activity(id) }))
        list.addSubview(PassFact("Folder", f.folder, mono: true, button: quiet("Show in Finder") { [weak tray] _ in tray?.hands?.finder(id) }))
        if let own = f.colour {
            tints.subviews.forEach { $0.removeFromSuperview() }
            for (i, n) in DT.ownNames.enumerated() {
                let v = OwnChoice(n, chosen: n == own) { [weak tray] in tray?.hands?.colour(id, n) }
                v.frame.origin = NSPoint(x: CGFloat(i) * 26 - DT.Space.s6, y: 0)
                tints.addSubview(v)
            }
            tints.frame.size = NSSize(width: 26 * CGFloat(DT.ownNames.count), height: 24)
            list.addSubview(PassFact("Colour", view: tints))
        }
        list.addSubview(PassFact("Open now", f.sessions.isEmpty ? "Nothing" : f.sessions.count == 1 ? "One session" : "\(f.sessions.count) sessions", button: start))
        for s in f.sessions { list.addSubview(Self.row(s, place: true) { [weak tray] in tray?.hands?.show(s) }) }
        place()
        if crestKeys { marks.focus() } else if tintKeys { tints.focus() }
    }

    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { place() } }

    private func place() {
        let w = bounds.width, h = bounds.height, l = DT.Space.s24
        guard w > l * 2 + 100, h > 200 else { return }
        title.frame = NSRect(x: DT.Space.s32, y: DT.Space.s32, width: w - DT.Space.s32 * 2, height: 34)
        let edge = l + DT.Space.s4, n = CGFloat(max(1, marks.subviews.count - 1)), step = (w - edge * 2 - 40) / n
        marks.frame = NSRect(x: edge, y: 82, width: w - edge * 2, height: 40)
        for (i, v) in marks.subviews.enumerated() { v.frame = NSRect(x: (CGFloat(i) * step * 2).rounded() / 2, y: 0, width: 40, height: 40) }
        let foot = h - DT.Space.s16 - DT.Size.control
        turn.frame = NSRect(origin: NSPoint(x: l, y: foot), size: turn.intrinsicContentSize)
        if let remove { let z = remove.intrinsicContentSize; remove.frame = NSRect(x: w - l - z.width, y: foot, width: z.width, height: z.height) }
        scroll.frame = NSRect(x: l, y: 138, width: w - l * 2, height: foot - DT.Space.s8 - 138)
        var y: CGFloat = 0
        for v in list.subviews {
            let fact = v is PassFact, x = fact ? 0 : DT.Size.propertyKey, z = fact ? PassFact.height : DT.Size.row
            v.frame = NSRect(x: x, y: y, width: scroll.frame.width - x, height: z)
            y += z
        }
        list.frame = NSRect(x: 0, y: 0, width: scroll.frame.width, height: max(y, scroll.frame.height))
        scroll.hasVerticalScroller = y > scroll.frame.height
        tall = y
        over.frame = NSRect(x: scroll.frame.minX, y: scroll.frame.minY, width: scroll.frame.width - DT.Space.s8, height: DT.Space.s24)
        under.frame = over.frame.offsetBy(dx: 0, dy: scroll.frame.height - DT.Space.s24)
        scrolled()
    }
    @objc private func scrolled() {
        let at = scroll.contentView.bounds.minY
        over.isHidden = at < 1
        under.isHidden = at + scroll.frame.height >= tall - 1
    }
}
