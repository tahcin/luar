import AppKit

// Marks beside words. A session's is its lantern (ComponentsLantern); this file decides which mark a state gets, and
// has the small signs for things that are not sessions: a command, a check, a server, a shell.
//
//   MMark.make(.waiting)          the view for a status: a LanternView for a session, an MSign for the rest
//   MSign(.failed)                a sign; `set(.done)` moves it there once
//   MMark.paint(.lantern(.needs), in: rect, size: 12)     into a view's own drawing

enum SignState: String, CaseIterable { case working, needs, done, failed, bad, up, idle, paused, shell }

@MainActor enum MMark {
    enum Kind: Equatable { case lantern(LanternState), sign(SignState), dot(NSColor) }

    /// Which mark says it. Only what wants you is in the accent.
    static func kind(_ s: MStatus) -> Kind {
        switch s {
        case .working: return .lantern(.working)
        case .waiting: return .lantern(.needs)
        case .idle: return .lantern(.idle)
        case .done: return .lantern(.done)
        case .exited: return .sign(.failed)
        case .shell: return .sign(.shell)
        case .color(let c): return .dot(c)
        }
    }

    static func make(_ s: MStatus, size: CGFloat = DT.Size.lantern) -> NSView {
        switch kind(s) {
        case .lantern(let l): return LanternView(l, size: size)
        case .sign(let k): return MSign(k)
        case .dot: return MStatusDot(s)
        }
    }

    /// The same mark in another state. False when it needs another view (a session that became a shell).
    static func show(_ s: MStatus, on view: NSView?, animated: Bool) -> Bool {
        switch kind(s) {
        case .lantern(let l): guard let v = view as? LanternView else { return false }; v.set(l, animated: animated)
        case .sign(let k): guard let v = view as? MSign else { return false }; v.set(k, animated: animated)
        case .dot: guard let v = view as? MStatusDot else { return false }; v.setStatus(s, animated: animated)
        }
        return true
    }

    /// Into the current drawing, centred in `r`. `quiet`: a finished one you have seen.
    static func paint(_ kind: Kind, in r: NSRect, size: CGFloat, quiet: Bool = false) {
        guard let g = NSGraphicsContext.current else { return }
        let c = g.cgContext, p = ArtColours.of(dark: NSAppearance.currentDrawing().isDarkArt)
        if case .dot(let colour) = kind {
            let d = DT.Size.statusDot
            colour.setFill()
            NSBezierPath(ovalIn: NSRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)).fill()
            return
        }
        c.saveGState()
        if !g.isFlipped { c.translateBy(x: 0, y: r.minY + r.maxY); c.scaleBy(x: 1, y: -1) }
        let t = c.userSpaceToDeviceSpaceTransform, k = max(1, max(abs(t.a), abs(t.b)).rounded())
        c.translateBy(x: ((r.midX - size / 2) * k).rounded(.down) / k, y: ((r.midY - size / 2) * k).rounded(.down) / k)
        c.scaleBy(x: size / 16, y: size / 16)
        switch kind {
        case .lantern(let l): Lantern.paint((l == .done && quiet ? .seen : l).numbers, Lantern.Tier.of(size), Lantern.Paint(ink: p.ink, needs: p.needs, halo: p.needsSoft), c)
        case .sign(let s): SignNumbers.of(s, seen: quiet).paint(c)
        case .dot: break
        }
        c.restoreGState()
    }
}

/// How much of each stroke of a sign is there, 0 to 1: a change goes from the numbers it has to the ones it should have.
struct SignNumbers: Equatable {
    var halo: CGFloat = 0, rail: CGFloat = 0, turn: CGFloat = 0, ring: CGFloat = 0, disc: CGFloat = 0, dot: CGFloat = 0
    var hollow: CGFloat = 0, tick: CGFloat = 0, cross: CGFloat = 0, moon: CGFloat = 0, shell: CGFloat = 0
    /// Not amounts but which ink: the accent, a mark cut out of the disc in paper, the size of the dot.
    var wants = false, cut = false, small = false

    static func of(_ s: SignState, seen: Bool = true) -> SignNumbers {
        switch s {
        case .working: return SignNumbers(rail: 1, turn: 1)
        case .needs: return SignNumbers(halo: 1, dot: 1, wants: true)
        case .done: return seen ? SignNumbers(tick: 1) : SignNumbers(ring: 1, disc: 1, tick: 1, cut: true)
        case .failed: return SignNumbers(cross: 1)
        case .bad: return SignNumbers(disc: 1, cross: 1, wants: true, cut: true)
        case .up: return SignNumbers(dot: 1, small: true)
        case .idle: return SignNumbers(hollow: 1)
        case .paused: return SignNumbers(moon: 1)
        case .shell: return SignNumbers(shell: 1)
        }
    }
    private static let parts: [WritableKeyPath<SignNumbers, CGFloat>] = [\.halo, \.rail, \.turn, \.ring, \.disc, \.dot, \.hollow, \.tick, \.cross, \.moon, \.shell]

    /// `u` of the way to `b`: what leaves goes in the first third, a tick or a cross is drawn once its ground is there.
    func toward(_ b: SignNumbers, _ u: CGFloat) -> SignNumbers {
        func ease(_ t: CGFloat) -> CGFloat { 1 - pow(1 - min(1, max(0, t)), 3) }
        var out = b
        for k in Self.parts {
            let from = self[keyPath: k], to = b[keyPath: k], late = k == \.tick || k == \.cross
            out[keyPath: k] = from + (to - from) * (to < from ? ease(u / 0.4) : late ? ease((u - 0.45) / 0.55) : ease(u / 0.8))
        }
        return out
    }

    private static let tickPath: CGPath = { let p = CGMutablePath(); p.move(to: .init(x: 4.9, y: 8.3)); p.addLine(to: .init(x: 7.1, y: 10.5)); p.addLine(to: .init(x: 11.1, y: 5.9)); return p }()
    private static let crossPath: CGPath = { let p = CGMutablePath(); p.move(to: .init(x: 5.7, y: 5.7)); p.addLine(to: .init(x: 10.3, y: 10.3)); p.move(to: .init(x: 10.3, y: 5.7)); p.addLine(to: .init(x: 5.7, y: 10.3)); return p }()
    private static let shellPath: CGPath = { let p = CGMutablePath(); p.move(to: .init(x: 4.5, y: 5)); p.addLine(to: .init(x: 7.5, y: 8)); p.addLine(to: .init(x: 4.5, y: 11)); p.move(to: .init(x: 9, y: 11.2)); p.addLine(to: .init(x: 12.2, y: 11.2)); return p }()
    /// A disc of radius 5 with a disc of radius 4 taken out of it: between the two points where they meet.
    private static let moonPath: CGPath = {
        let p = CGMutablePath(), a = CGPoint(x: 12.6, y: 9.3), b = CGPoint(x: 6.7, y: 3.4)
        func centre(_ r: CGFloat, _ side: CGFloat) -> CGPoint {
            let mx = (a.x + b.x) / 2, my = (a.y + b.y) / 2, dx = b.x - a.x, dy = b.y - a.y, d = hypot(dx, dy), h = sqrt(max(0, r * r - d * d / 4))
            return CGPoint(x: mx - dy / d * h * side, y: my + dx / d * h * side)
        }
        func turn(_ c: CGPoint, _ q: CGPoint) -> CGFloat { atan2(q.y - c.y, q.x - c.x) }
        let big = centre(5, -1), small = centre(4, -1)
        p.move(to: a)
        p.addArc(center: big, radius: 5, startAngle: turn(big, a), endAngle: turn(big, b), clockwise: false)
        p.addArc(center: small, radius: 4, startAngle: turn(small, b), endAngle: turn(small, a), clockwise: true)
        p.closeSubpath()
        return p
    }()

    /// On a 16 grid, y going down. Colours follow the current drawing appearance.
    func paint(_ c: CGContext) {
        let ink2 = DT.ink2, accent = DT.needsDot
        func disc(_ r: CGFloat, _ colour: NSColor, _ a: CGFloat) {
            guard a > 0.01 else { return }
            c.setAlpha(a); c.setFillColor(colour.cgColor); c.fillEllipse(in: CGRect(x: 8 - r, y: 8 - r, width: r * 2, height: r * 2)); c.setAlpha(1)
        }
        func line(_ p: CGPath, _ w: CGFloat, _ colour: NSColor, length: CGFloat, drawn: CGFloat) {
            guard drawn > 0.01 else { return }
            c.saveGState()
            c.setStrokeColor(colour.cgColor); c.setLineWidth(w); c.setLineCap(.round); c.setLineJoin(.round)
            if drawn < 0.99 { c.setLineDash(phase: 0, lengths: [length * drawn, 100]) }
            c.addPath(p); c.strokePath()
            c.restoreGState()
        }
        func circle(_ r: CGFloat, _ w: CGFloat, _ colour: NSColor, _ a: CGFloat, part: CGFloat = 1) {
            guard a > 0.01 else { return }
            c.saveGState()
            c.setAlpha(a); c.setStrokeColor(colour.cgColor); c.setLineWidth(w); c.setLineCap(part < 1 ? .round : .butt)
            c.addArc(center: CGPoint(x: 8, y: 8), radius: r, startAngle: 0, endAngle: 2 * .pi * part, clockwise: false)
            c.strokePath()
            c.restoreGState()
        }
        disc(3 + 4.5 * self.halo, DT.needsSoft, halo)
        circle(5.5, 2, DT.press, rail)
        circle(5.5, 2, ink2, turn, part: 0.28)
        circle(5.5, 2, ink2, ring)
        disc(5.6 + 1.4 * self.disc, wants ? accent : ink2, self.disc)
        disc((small ? 3.2 : 4) * (0.5 + 0.5 * dot), wants ? accent : ink2, dot)
        circle(3.5, 1.6, DT.ink3, hollow)
        line(Self.tickPath, 1.9, cut ? DT.sheet : DT.ink3, length: 9.2, drawn: tick)
        line(Self.crossPath, 1.9, cut ? DT.sheet : DT.ink, length: 6.5, drawn: cross)
        line(Self.moonPath, 1.5, DT.ink3, length: 40, drawn: moon)
        line(Self.shellPath, 1.5, DT.ink3, length: 8.5, drawn: shell)
    }
}

/// ui.css `ui-mark`: 16, small 12. One still picture, shared by every sign alike; a change is a few pictures played once.
@MainActor final class MSign: ArtView {
    private(set) var state: SignState
    let size: CGFloat, seen: Bool
    /// What it is a sign of, said before the state.
    var subject: String? { didSet { say() } }

    init(_ state: SignState, size: CGFloat = 16, seen: Bool = true) {
        self.state = state; self.size = size; self.seen = seen
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        say()
    }
    private func say() {
        let words: [SignState: String] = [.working: "Running", .needs: "Needs you", .done: "Done", .failed: "Failed", .bad: "Stopped", .up: "Up", .idle: "Idle", .paused: "Out of usage", .shell: "Shell"]
        speak([subject, words[state]].compactMap { $0 }.joined(separator: ", "))
    }
    override var artSize: CGSize { CGSize(width: size, height: size) }
    override var artOutset: NSEdgeInsets { NSEdgeInsets(top: 1, left: 1, bottom: 1, right: 1) }

    private func picture(_ n: SignNumbers, _ scale: CGFloat, _ a: NSAppearance) -> CGImage? {
        var img: CGImage?
        a.performAsCurrentDrawingAppearance {
            img = ArtCanvas.image(CGSize(width: size + 2, height: size + 2), scale: scale) { c in
                c.translateBy(x: 1, y: 1); c.scaleBy(x: size / 16, y: size / 16); n.paint(c)
            }
        }
        return img
    }
    override func still(scale: CGFloat, appearance: NSAppearance) -> CGImage? {
        ArtCache.shared.image("sign|\(state.rawValue)|\(seen)|\(size)|\(scale)|\(appearance.isDarkArt)|\(HighContrast.on)") { picture(.of(state, seen: seen), scale, appearance) }
    }
    func set(_ s: SignState, animated: Bool = true) {
        guard s != state else { return }
        let from = SignNumbers.of(state, seen: seen), to = SignNumbers.of(s, seen: seen)
        state = s
        say()
        art.removeAnimation(forKey: ArtFrames.key)
        showStill()
        guard animated, mayMove else { return }
        let lasts = DT.Motion.open, n = ArtFrames.count(lasts, bytesEach: Int((size + 2) * (size + 2) * artScale * artScale) * 4)
        ArtFrames.play((1...n).compactMap { picture(from.toward(to, CGFloat($0) / CGFloat(n)), artScale, effectiveAppearance) }, over: lasts, on: art)
    }
}

// MARK: - A project's drawing

/// ui.css `ui-draw`: ink on paper, no tile. 16 in a line of text, 20 in lists, 30 in 32 beside two lines. A colour of its
/// own is a small dot, there only when the person gave it one.
@MainActor final class MProjectMark: NSView {
    enum Size { case line, list, tile
        var side: CGFloat { self == .line ? 16 : self == .list ? 20 : 32 }
        var drawn: CGFloat { self == .tile ? 30 : side }
    }
    let size: Size
    var drawing: String { didSet { icon.name = drawing } }
    var own: NSColor? { didSet { needsDisplay = true; syncDot() } }
    /// The project it stands for: its own colour comes and goes with the setting by itself (OwnColour).
    var project: String? { didSet { if project != oldValue { own = project.flatMap(OwnColour.project) } } }
    private let icon: ArtIcon
    private var dot: MLayerView?

    init(_ drawing: String, size: Size = .list, own: NSColor? = nil, tint: NSColor = DT.ink) {
        self.drawing = drawing; self.size = size; self.own = own
        icon = ArtIcon(drawing, size: size.drawn, tint: tint)
        super.init(frame: NSRect(x: 0, y: 0, width: size.side, height: size.side))
        addSubview(icon)
        syncDot()
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: size.side, height: size.side) }
    private func syncDot() {
        guard let own else { dot?.removeFromSuperview(); dot = nil; return }
        let d = dot ?? MLayerView(radius: 4)
        d.round = true; d.fill = own
        if d.superview == nil { addSubview(d) }
        dot = d
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let k = size.drawn
        icon.frame = NSRect(x: (bounds.width - k) / 2, y: (bounds.height - k) / 2, width: k, height: k)
        let d: CGFloat = size == .line ? 5 : 7
        dot?.frame = NSRect(x: bounds.width - d + 1, y: bounds.height - d + 1, width: d, height: d)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Fold

/// The small arrow in front of something that folds: it points right, and down when it is open. Clicks belong to the row.
@MainActor final class MFoldMark: NSView {
    private let icon: ArtIcon
    private(set) var isOpen = false

    init(tint: NSColor = DT.ink) {
        icon = ArtIcon("chevron-right", size: DT.Size.fold, tint: tint)
        super.init(frame: NSRect(x: 0, y: 0, width: DT.Size.fold, height: DT.Size.fold))
        addSubview(icon)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: DT.Size.fold, height: DT.Size.fold) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func set(open: Bool, animated: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        icon.name = open ? "chevron-down" : "chevron-right"
        guard animated, !MMotion.reduceMotion, MMotion.canAnimate(icon) else { return icon.art.removeAnimation(forKey: "transform.rotation.z") }
        // the drawing is the new one already; it comes from where the old one pointed
        MMotion.run(icon.art, "transform.rotation.z", from: open ? -CGFloat.pi / 2 : CGFloat.pi / 2, to: 0, duration: DT.Motion.slide, additive: true)
    }
}
