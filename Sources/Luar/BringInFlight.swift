import AppKit

// The end of "Bring in your sessions" (bring.js, `fly`): the lanterns leave their string, one a moment after the other, and
// each becomes its project's drawing in the sidebar. Sideways they go slowly in and out, downwards on the usual curve, and
// shrink on the way; in the last quarter the lantern fades and the row, which has been standing there all the time, comes
// up. Layers only: every row has its place and its full strength from the first moment, so nothing is left over when the
// movement is cut short.

@MainActor final class BringFlight: LayerCanvas, MStacked {
    var level: OverlayLevel { .toasts }
    /// `MOCHI_SLOW=8` plays it slowly.
    static var slow: Double { OnbClock.slow }
    static var hang: Double { 0.48 * slow }
    /// 22 apart, and all of them within 170.
    static func step(_ n: Int) -> Double { min(0.022, 0.17 / Double(max(1, n))) * slow }

    struct Lamp { var id: String, drawing: String, state: ProjectLanternState, from: NSRect }

    /// `target`: a project's drawing in the sidebar and its row; `within`: the part of the window in which rows can be seen.
    static func go(_ lamps: [Lamp], in window: NSWindow, within: NSRect?, target: (String) -> (mark: NSView, row: NSView)?) {
        guard let root = window.contentView, !lamps.isEmpty, MMotion.canAnimate(root), !Calm.on else { return }
        let sky = BringFlight(frame: root.bounds)
        sky.autoresizingMask = [.width, .height]
        root.stack(sky)
        let limits = within.map { sky.convert($0, from: nil) }, t0 = CACurrentMediaTime(), apart = step(lamps.count)
        let dark = window.effectiveAppearance.isDarkArt, scale = window.backingScaleFactor
        for (i, l) in lamps.enumerated() {
            let a = sky.convert(l.from, from: nil), t = target(l.id)
            var b = NSRect(x: a.midX - 15, y: a.midY + 200, width: 30, height: 30 * BringPlan.shape)
            if let m = t?.mark, m.window != nil {
                let r = sky.convert(m.convert(m.bounds, to: nil), from: nil), y = limits.map { min(max(r.midY, $0.minY), $0.maxY - 8) } ?? r.midY
                b = NSRect(x: r.midX - 15, y: y - 15 * BringPlan.shape, width: 30, height: 30 * BringPlan.shape)
            }
            sky.fly(l, a, b, begin: t0 + Double(i) * apart, dark: dark, scale: scale)
            if let row = t?.row.layer { sky.arrive(row, begin: t0, wait: Double(i) * apart) }
        }
        let all = hang + apart * Double(lamps.count - 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + all + 0.05) { MainActor.assumeIsolated { sky.removeFromSuperview() } }
    }

    private func fly(_ l: Lamp, _ a: NSRect, _ b: NSRect, begin: Double, dark: Bool, scale: CGFloat) {
        let o = ProjectLantern.outset, art = CALayer()
        art.contents = ProjectLantern.image(l.drawing, state: l.state, size: a.width, scale: scale, dark: dark)
        art.contentsScale = scale
        art.bounds = CGRect(x: 0, y: 0, width: a.width + o * 2, height: (a.height + o * 2).rounded(.up))
        // where it ends, and gone: that is what stays if nothing moves
        let end = b.width / a.width
        art.position = CGPoint(x: b.midX, y: b.midY)
        art.transform = CATransform3DMakeScale(end, end, 1)
        art.opacity = 0
        layer?.addSublayer(art)
        let n = 32, u = (0...n).map { Double($0) / Double(n) }
        let across = u.map { $0 * $0 * (3 - 2 * $0) }, down = u.map { Double(OnbClock.ease(CGFloat($0))) }
        func play(_ key: String, _ v: [Any]) {
            let k = CAKeyframeAnimation(keyPath: key)
            k.values = v; k.duration = Self.hang; k.beginTime = begin; k.fillMode = .backwards; k.calculationMode = .linear
            art.add(k, forKey: key)
        }
        play("position.x", across.map { a.midX + (b.midX - a.midX) * $0 })
        play("position.y", down.map { a.midY + (b.midY - a.midY) * $0 })
        play("transform.scale", across.map { 1 + (end - 1) * $0 })
        play("opacity", u.map { 1 - min(1, max(0, ($0 - 0.82) / 0.18)) })
    }
    /// The row is there already; it only shows itself when its lantern has come.
    private func arrive(_ row: CALayer, begin: Double, wait: Double) {
        let k = CAKeyframeAnimation(keyPath: "opacity"), all = wait + Self.hang, to = row.opacity
        k.values = [0, 0, to]
        k.keyTimes = [0, NSNumber(value: (wait + Self.hang * 0.74) / all), 1]
        k.duration = all; k.beginTime = begin; k.fillMode = .backwards
        row.removeAnimation(forKey: MMotion.opacityKey)
        row.add(k, forKey: "bring.arrive")
    }
}
