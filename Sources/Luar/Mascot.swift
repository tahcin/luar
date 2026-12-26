import SwiftUI

enum Mood { case happy, working, tired, sleeping }

/// How the mascot is responding to the pointer: looking up at it, or jumping after a click.
enum Reaction { case none, noticed, boing }

extension Mood {
    init(usage: Usage?, sessions: [RunningSession]) {
        let pct = usage?.session?.percent ?? 0
        if pct >= 100 { self = .sleeping }
        else if pct >= 85 { self = .tired }
        else if sessions.contains(where: \.isBusy) { self = .working }
        else { self = .happy }
    }
}

/// The Claudes creature: an inked pebble with dot eyes and a grey twin behind it.
/// It's a little tank — filled with the account's color by how much of the 5-hour limit is left.
/// Animates on twos at 12fps with a three-drawing line boil, like hand-drawn animation.
struct Mascot: View {
    var palette: Palette
    var mood: Mood = .happy
    var level: Double = 1
    /// Typing on a little laptop — some session on the account is busy.
    var laptop = false
    var size: CGFloat = 64
    var animated = true
    var seed: Int = 0
    /// Render one specific frame (previews, the menu bar, the icon).
    var frame: Int? = nil
    /// Look up when hovered, jump when clicked.
    var interactive = false

    var body: some View {
        if animated && frame == nil {
            AnimatedMascot(look: MascotLook(palette: palette, mood: mood, level: (level * 50).rounded() / 50, laptop: laptop, size: size),
                           seed: seed, interactive: interactive)
                .frame(width: size, height: size)
        } else {
            MascotLook(palette: palette, mood: mood, level: level, laptop: laptop, size: size).canvas(frame ?? 0)
        }
    }
}

struct MascotLook: Equatable {
    let palette: Palette
    let mood: Mood
    let level: Double
    let laptop: Bool
    let size: CGFloat
    var reaction: Reaction = .none

    /// Every mood is a 24-drawing loop played at 8fps.
    static let loop = 24
    static let fps = 8.0
    /// A click plays this many drawings once, from the start.
    static let boingFrames = 12

    func canvas(_ f: Int) -> some View {
        Canvas { ctx, sz in
            MascotDrawing(palette: palette, mood: mood, level: level, laptop: laptop, reaction: reaction, s: sz.width, frame: f).draw(&ctx)
        }
        .frame(width: size, height: size)
    }
}

/// Plays the loop by swapping pre-drawn frames on a single CALayer. SwiftUI never re-renders,
/// so an open popover costs almost nothing; the timer only exists while the view is on screen.
private struct AnimatedMascot: NSViewRepresentable {
    let look: MascotLook
    let seed: Int
    let interactive: Bool

    func makeNSView(context: Context) -> MascotLayerView { MascotLayerView() }

    func updateNSView(_ view: MascotLayerView, context: Context) {
        view.configure(look, seed: seed, interactive: interactive, scale: context.environment.displayScale)
    }
}

final class MascotLayerView: NSView {
    private var look: MascotLook?
    private var seed = 0
    private var interactive = false
    private var reaction = Reaction.none
    private var boingAt = Date.distantPast
    private var scale: CGFloat = 2
    private var frames: [Reaction: [CGImage?]] = [:]
    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: look?.size ?? 0, height: look?.size ?? 0) }

    override func hitTest(_ point: NSPoint) -> NSView? { interactive ? super.hitTest(point) : nil }

    func configure(_ look: MascotLook, seed: Int, interactive: Bool, scale: CGFloat) {
        if look != self.look || scale != self.scale {
            self.look = look
            self.scale = scale
            frames = [:]
            layer?.contentsScale = scale
        }
        self.seed = seed
        if interactive != self.interactive {
            self.interactive = interactive
            trackingAreas.forEach(removeTrackingArea)
            if interactive {
                addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                               owner: self, userInfo: nil))
            }
        }
        tick()
    }

    // MARK: pointer reactions

    override func mouseEntered(with event: NSEvent) { if reaction == .none { react(.noticed) } }
    override func mouseExited(with event: NSEvent) { if reaction == .noticed { react(.none) } }

    override func mouseDown(with event: NSEvent) {
        boingAt = Date()
        react(.boing)
        let started = boingAt
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(MascotLook.boingFrames) / MascotLook.fps) { [weak self] in
            guard let self, self.boingAt == started else { return }
            let inside = self.window.map { self.bounds.contains(self.convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
            self.react(inside ? .noticed : .none)
        }
    }

    private func react(_ r: Reaction) {
        reaction = r
        tick()
    }

    private var occlusionObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let o = occlusionObserver { NotificationCenter.default.removeObserver(o) }
        occlusionObserver = nil
        if let window {
            // The menu bar panel is hidden, not destroyed, when it closes — follow its visibility.
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.updateTimer() } }
        }
        updateTimer()
    }

    private func updateTimer() {
        let visible = window?.occlusionState.contains(.visible) == true
        if visible, timer == nil {
            let t = Timer(timeInterval: 1 / MascotLook.fps, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            t.tolerance = 0.03
            RunLoop.main.add(t, forMode: .common)
            timer = t
            tick()
        } else if !visible {
            timer?.invalidate()
            timer = nil
            if window == nil { frames = [:]; reaction = .none }
        }
    }

    private func tick() {
        guard var look else { return }
        look.reaction = reaction
        let f = reaction == .boing
            ? min(MascotLook.boingFrames - 1, max(0, Int(Date().timeIntervalSince(boingAt) * MascotLook.fps)))
            : (Int(Date().timeIntervalSinceReferenceDate * MascotLook.fps) + seed * 7) % MascotLook.loop
        var cache = frames[reaction] ?? Array(repeating: nil, count: MascotLook.loop)
        if cache[f] == nil {
            let r = ImageRenderer(content: look.canvas(f))
            r.scale = scale
            cache[f] = r.cgImage
            frames[reaction] = cache
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = cache[f]
        CATransaction.commit()
    }
}

private struct MascotDrawing {
    let palette: Palette
    let mood: Mood
    let level: Double
    let laptop: Bool
    var reaction: Reaction = .none
    let s: CGFloat
    let frame: Int

    static let ink = Color(hex: 0x141413)
    static let paper = Color(hex: 0xFAF9F5)
    static let twin = Color(hex: 0xD6D3C8)
    static let screenLight = Color(hex: 0xDCEBFF)

    var computer: LaptopDrawing {
        LaptopDrawing(accent: palette.accent, s: s, minimal: minimal, amp: amp, boil: boil, lineWidth: lw)
    }

    var minimal: Bool { s < 28 }
    var lw: CGFloat { minimal ? max(1.25, s * 0.07) : max(1.4, s * 0.042) }
    var amp: CGFloat { minimal ? s * 0.006 : s * 0.011 }
    /// Three drawings, each held for two frames.
    var boil: Double { Double((frame / 2) % 3) + 1 }

    func draw(_ ctx: inout GraphicsContext) {
        var hop: CGFloat = 0, look: CGFloat = 0, blink = false
        switch mood {
        case .happy:
            look = ((frame / 12) % 2 == 0 ? 0 : 0.022) * s
            blink = frame % 24 >= 22
        case .working where laptop:
            // a small bob while typing, eyes on the screen to the right
            hop = (frame % 4 < 2 ? 0 : -0.012) * s
            look = ((frame / 8) % 3 == 1 ? 0.05 : 0.038) * s
        case .working:
            hop = [0, -0.04, -0.065, -0.065, -0.04, 0][frame % 6] * s
            look = ((frame / 12) % 2 == 0 ? -0.03 : 0.03) * s
        case .tired:
            hop = ((frame / 12) % 2 == 0 ? 0 : 0.008) * s
            blink = frame % 24 >= 20
        case .sleeping:
            hop = ((frame / 12) % 2 == 0 ? 0 : 0.012) * s
        }

        // Pointer reactions: look up at it, or a squash-and-stretch jump with happy eyes.
        var sx: CGFloat = 1, sy: CGFloat = 1, lookUp = false
        let joy = reaction == .boing && frame < 10
        switch reaction {
        case .noticed where mood != .sleeping:
            look = 0; blink = false; lookUp = true
        case .boing:
            let k = min(frame, MascotLook.boingFrames - 1)
            hop = [0, -0.07, -0.12, -0.13, -0.09, 0, 0, 0, 0, 0, 0, 0][k] * s
            (sx, sy) = [(1.12, 0.86), (0.93, 1.08), (0.97, 1.03), (1, 1), (0.96, 1.05), (1.1, 0.88),
                        (0.97, 1.03), (1.02, 0.98), (1, 1), (1, 1), (1, 1), (1, 1)][k]
            look = 0; blink = false
        default:
            break
        }

        let b0 = s * (minimal ? 0.36 : 0.285)
        let cx = s * (minimal ? 0.5 : 0.43)
        // At the laptop the mascot sits up a little, behind the keyboard.
        let lift = laptop ? -s * (minimal ? 0.03 : 0.035) : 0
        let cy = s * (minimal ? 0.54 : 0.6) + lift + hop + b0 * (1 - sy)
        let a = s * (minimal ? 0.42 : 0.32) * sx, b = b0 * sy
        let stroke = StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)

        // Grey twin peeking from behind, like the back hand in Anthropic's drawings.
        if !minimal {
            let back = Hand.closed(body(cx + s * 0.15, cy - s * 0.075 - hop * 0.5, a * 0.94, b * 0.94), amp: amp, seed: boil + 7)
            ctx.fill(back, with: .color(Self.twin))
            ctx.stroke(back, with: .color(Self.ink), style: stroke)
        }

        let shape = Hand.closed(body(cx, cy, a, b), amp: amp, seed: boil)
        ctx.fill(shape, with: .color(Self.paper))

        // Remaining-energy liquid with a hand-drawn surface.
        let lvl = max(0, min(1, level))
        if lvl > 0.02 {
            var inner = ctx
            inner.clip(to: shape)
            let top = cy - b, bottom = cy + b
            let y = bottom - CGFloat(lvl) * (bottom - top) + (lvl > 0.97 ? -s * 0.05 : 0)
            let tilt: CGFloat = mood == .working && !laptop ? (hop < -0.04 * s ? 0.025 : -0.015) * s : 0
            let surface = (0...8).map { i -> CGPoint in
                let u = CGFloat(i) / 8
                return CGPoint(x: cx - a - lw + u * (2 * a + 2 * lw),
                               y: y + sin(u * .pi * 2 + CGFloat(boil) * 2) * s * 0.012 + (u - 0.5) * tilt)
            }
            var liquid = Hand.open(surface, amp: amp * 0.6, seed: boil + 3)
            liquid.addLine(to: CGPoint(x: cx + a + lw, y: bottom + lw))
            liquid.addLine(to: CGPoint(x: cx - a - lw, y: bottom + lw))
            liquid.closeSubpath()
            inner.fill(liquid, with: .color(palette.accent))
            if !minimal {
                inner.stroke(Hand.open(surface, amp: amp * 0.6, seed: boil + 3), with: .color(Self.ink),
                             style: StrokeStyle(lineWidth: lw * 0.75, lineCap: .round))
            }
        }
        // Light from the screen, falling on the face from just behind the lid.
        if laptop && !minimal && mood != .sleeping {
            var glow = ctx
            glow.clip(to: shape)
            let c = computer.screenCenter
            let r = s * 0.34
            glow.fill(Path(ellipseIn: CGRect(x: c.x - r * 1.5, y: c.y - r, width: r * 3, height: r * 2)),
                      with: .radialGradient(Gradient(colors: [Self.screenLight.opacity(0.3), Self.screenLight.opacity(0)]),
                                            center: c, startRadius: 0, endRadius: r * 1.2))
        }
        ctx.stroke(shape, with: .color(Self.ink), style: stroke)

        // Eyes
        let ex = s * (minimal ? 0.13 : 0.105)
        let ey = cy - b * (minimal ? 0.05 : 0.06) + (lookUp ? -s * 0.03 : 0)
        let ew = s * (minimal ? 0.1 : 0.074), eh = s * (minimal ? 0.15 : 0.112)
        for (i, side) in [-1.0, 1.0].enumerated() {
            let x = cx + CGFloat(side) * ex + look
            let eyeSeed = boil + Double(i) * 4
            switch mood {
            case _ where joy:
                ctx.stroke(Hand.open([CGPoint(x: x - ew * 0.7, y: ey + eh * 0.2), CGPoint(x: x, y: ey - eh * 0.25),
                                      CGPoint(x: x + ew * 0.7, y: ey + eh * 0.2)], amp: amp * 0.3, seed: eyeSeed),
                           with: .color(Self.ink), style: stroke)
            case .sleeping:
                ctx.stroke(Hand.open([CGPoint(x: x - ew * 0.75, y: ey), CGPoint(x: x, y: ey + eh * 0.32), CGPoint(x: x + ew * 0.75, y: ey)],
                                     amp: amp * 0.3, seed: eyeSeed), with: .color(Self.ink), style: stroke)
            case _ where blink:
                ctx.stroke(Hand.open([CGPoint(x: x - ew * 0.7, y: ey + eh * 0.1), CGPoint(x: x + ew * 0.7, y: ey + eh * 0.1)],
                                     amp: amp * 0.3, seed: eyeSeed), with: .color(Self.ink), style: stroke)
            case .tired:
                // heavy lids: lower half of the eye under a droopy line
                let r = CGRect(x: x - ew / 2, y: ey - eh / 2, width: ew, height: eh)
                var half = ctx
                half.clip(to: Path(CGRect(x: r.minX - 2, y: r.midY, width: r.width + 4, height: r.height)))
                half.fill(Hand.closed(Hand.ellipse(r, count: 10), amp: amp * 0.25, seed: eyeSeed), with: .color(Self.ink))
                let droop = CGFloat(side) * eh * 0.12
                ctx.stroke(Hand.open([CGPoint(x: x - ew * 0.8, y: r.midY - droop), CGPoint(x: x + ew * 0.8, y: r.midY + droop)],
                                     amp: 0, seed: eyeSeed), with: .color(Self.ink), style: StrokeStyle(lineWidth: lw * 0.9, lineCap: .round))
            default:
                let r = CGRect(x: x - ew / 2, y: ey - eh / 2, width: ew, height: eh)
                ctx.fill(Hand.closed(Hand.ellipse(r, count: 10), amp: amp * 0.25, seed: eyeSeed), with: .color(Self.ink))
                if laptop && !minimal {
                    // the screen, caught in each eye
                    let g = ew * 0.36
                    ctx.fill(Path(ellipseIn: CGRect(x: x + ew * 0.05, y: ey - eh * 0.3, width: g, height: g)), with: .color(Self.screenLight))
                }
            }
        }

        if laptop { computer.draw(&ctx) }

        guard !minimal, !joy else { return }
        let thin = StrokeStyle(lineWidth: lw * 0.8, lineCap: .round, lineJoin: .round)

        switch mood {
        case .working where hop < -0.02 * s && !laptop:
            // motion marks beside the hop
            let mx = cx - a - s * 0.07
            for (i, dy) in [-0.06, 0.04].enumerated() {
                let y = cy + s * CGFloat(dy)
                ctx.stroke(Hand.open([CGPoint(x: mx - s * 0.05, y: y), CGPoint(x: mx, y: y - s * 0.012)], amp: 0, seed: boil + Double(i)),
                           with: .color(Self.ink), style: thin)
            }
        case .tired:
            // a bead of sweat
            let dx = cx - a * 0.92, dy = cy - b * 0.82
            var drop = Path()
            drop.move(to: CGPoint(x: dx, y: dy - s * 0.05))
            drop.addQuadCurve(to: CGPoint(x: dx, y: dy + s * 0.035), control: CGPoint(x: dx + s * 0.055, y: dy + s * 0.03))
            drop.addQuadCurve(to: CGPoint(x: dx, y: dy - s * 0.05), control: CGPoint(x: dx - s * 0.055, y: dy + s * 0.03))
            ctx.fill(drop, with: .color(Color(hex: 0xCFE1F0)))
            ctx.stroke(drop, with: .color(Self.ink), style: thin)
        case .sleeping:
            let rise = CGFloat((frame / 6) % 4) * s * 0.018
            for (i, z) in [(0.06, 0.09), (0.15, 0.065)].enumerated() {
                let zx = cx + a * 0.95 + s * CGFloat(z.0) * 1.2, zy = cy - b - s * 0.14 - s * CGFloat(z.0) * 1.1 - rise
                let w = s * CGFloat(z.1)
                ctx.stroke(Hand.open([CGPoint(x: zx, y: zy), CGPoint(x: zx + w, y: zy), CGPoint(x: zx, y: zy + w),
                                      CGPoint(x: zx + w, y: zy + w)], amp: 0, seed: boil + Double(i)),
                           with: .color(Self.ink), style: thin)
            }
        default:
            break
        }
    }

    /// A pebble: a soft superellipse, slightly narrower at the top.
    private func body(_ cx: CGFloat, _ cy: CGFloat, _ a: CGFloat, _ b: CGFloat) -> [CGPoint] {
        let n = 28, e = 2.0 / 2.5
        return (0..<n).map { i in
            let t = Double(i) / Double(n) * 2 * .pi
            let c = cos(t), sn = sin(t)
            var x = a * CGFloat(copysign(pow(abs(c), e), c))
            var y = b * CGFloat(copysign(pow(abs(sn), e), sn))
            if y < 0 { x *= 1 - 0.13 * (-y / b) } else { y *= 0.95 }
            return CGPoint(x: cx + x, y: cy + y)
        }
    }
}

/// App icon and review sheets (`Claudes --render-icon <png>`, `--mascot-sheet <png>`).
enum IconRenderer {
    @MainActor static func render(to path: String) {
        let view = ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(Color(hex: 0xF0EEE6))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.2), radius: 18, y: 8)
            Mascot(palette: Palette.all[0], level: 0.4, size: 660, frame: 1)
                .offset(y: -6)
        }
        .frame(width: 1024, height: 1024)
        write(view, scale: 1, to: path)
    }

    @MainActor static func sheet(to path: String) {
        let moods: [(Mood, Double)] = [(.happy, 1), (.working, 0.7), (.tired, 0.1), (.sleeping, 0)]
        let view = VStack(alignment: .leading, spacing: 18) {
            ForEach(0..<4) { row in
                HStack(spacing: 18) {
                    ForEach(0..<6) { col in
                        Mascot(palette: Palette.all[col], mood: moods[row].0, level: moods[row].1, size: 110, frame: col * 2)
                    }
                }
            }
            HStack(spacing: 18) {
                ForEach(0..<8) { f in Mascot(palette: Palette.all[0], mood: .working, level: 0.55, size: 80, frame: f) }
            }
            HStack(spacing: 18) {
                ForEach(0..<4) { m in Mascot(palette: Palette.all[m + 1], mood: moods[m].0, level: moods[m].1, laptop: true, size: 110, frame: 0) }
                ForEach(0..<4) { f in Mascot(palette: Palette.all[0], mood: .working, level: 0.55, laptop: true, size: 80, frame: f) }
            }
            HStack(spacing: 18) {
                MascotLook(palette: Palette.all[2], mood: .happy, level: 0.8, laptop: false, size: 80, reaction: .noticed).canvas(0)
                MascotLook(palette: Palette.all[2], mood: .working, level: 0.8, laptop: true, size: 80, reaction: .noticed).canvas(0)
                ForEach(0..<8) { f in
                    MascotLook(palette: Palette.all[1], mood: .tired, level: 0.3, laptop: f % 2 == 0, size: 80, reaction: .boing).canvas(f)
                }
            }
            HStack(spacing: 10) {
                ForEach(0..<6) { col in Mascot(palette: Palette.all[col], mood: moods[col % 4].0, level: 0.5, laptop: col % 2 == 1, size: 18, frame: 0) }
            }
            .padding(6)
            .background(Color.black)
        }
        .padding(24)
        .background(Color(hex: 0xF0EEE6))
        write(view, scale: 2, to: path)
    }

    /// Close-ups of the laptop scene at popover size and larger, on light and dark tiles (`--laptop-closeup <png>`).
    @MainActor static func closeup(to path: String) {
        let moods: [(Mood, Double, Int)] = [(.working, 0.7, 0), (.working, 0.35, 1), (.tired, 0.12, 3), (.sleeping, 0, 2)]
        let view = VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 24) {
                ForEach(0..<2) { i in Mascot(palette: Palette.all[i], mood: .working, level: 0.6, laptop: true, size: 220, frame: i * 3) }
            }
            ForEach([false, true], id: \.self) { dark in
                HStack(spacing: 20) {
                    ForEach(0..<4) { i in
                        Mascot(palette: Palette.all[moods[i].2], mood: moods[i].0, level: moods[i].1, laptop: true, size: 72, frame: i * 2)
                    }
                    Mascot(palette: Palette.all[0], mood: .happy, level: 0.6, size: 72, frame: 0)
                    ForEach(0..<3) { i in Mascot(palette: Palette.all[i], mood: .working, level: 0.5, laptop: true, size: 18, frame: 0) }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 22).fill(dark ? Color(hex: 0x3A3546) : Color(hex: 0xE9E6EE)))
            }
        }
        .padding(24)
        .background(Color(hex: 0xF0EEE6))
        write(view, scale: 2, to: path)
    }

    @MainActor static func write(_ view: some View, scale: CGFloat, to path: String) {
        let r = ImageRenderer(content: view)
        r.scale = scale
        guard let cg = r.cgImage else { return }
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
