import AppKit

/// "Here": asked for what is on screen already, a ring in ink stands around it for a moment, so that no press is silent.
/// Home's box, a sheet that is open, the session you are in (⌘1 on the first one, Next session when there is only one).
@MainActor enum MHere {
    /// How often it was shown, for the checks.
    private(set) static var count = 0
    private static weak var last: NSView?

    /// `r` in `v`'s own coordinates; the ring stands just outside of it, or with a negative `out` inside.
    static func show(around r: NSRect, in v: NSView, radius: CGFloat = DT.Radius.sheet, out: CGFloat = 2) {
        guard v.window != nil, r.width > 0, r.height > 0 else { return }
        count += 1
        last?.removeFromSuperview()
        let ring = MLayerView(border: DT.ink, radius: max(0, radius + out))
        ring.borderWidth = 2
        ring.drawsOffscreen = false
        ring.frame = r.insetBy(dx: -out, dy: -out)
        v.addSubview(ring)
        last = ring
        // Without movement it simply stands there as long.
        if MMotion.canAnimate(v), !Calm.on, let l = ring.layer {
            let a = CAKeyframeAnimation(keyPath: "opacity")
            a.values = [0, 1, 0]; a.keyTimes = [0, 0.25, 1]; a.duration = DT.Motion.make
            a.timingFunctions = [DT.Motion.standard, DT.Motion.standard]
            l.opacity = 0
            l.add(a, forKey: "here")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.make) { [weak ring] in MainActor.assumeIsolated { ring?.removeFromSuperview() } }
    }
}
