import AppKit

// Motion (spec 9b.7, docs/DESIGN.md "Motion"). Short, purposeful, and only in answer to the user or a state
// change: every animation here is a Core Animation animation of opacity, transform or position on a layer
// (the render server runs it; nothing is redrawn per frame and the main thread is free), it ends, and none
// runs at idle. Durations, curves and distances are DT.Motion's. Reduce Motion turns slides and rises into
// plain fades or instant changes; fades and crossfades stay.
//
// Components use these for their own states (hover wash, press, toggle knob, segmented thumb, tab
// indicator, pop-ups, toasts, status glyphs). Screens call the public helpers: `crossfade`, `list`,
// `highlight`, `appear` / `disappear`, and `confirm()` on MIconButton / MButton.

@MainActor
enum MMotion {
    // MARK: Switches

    /// `LUAR_MOTION=0` turns every animation off (bench A/B); `LUAR_REDUCE_MOTION=1` behaves as if macOS
    /// "Reduce motion" were on.
    static var enabled = ProcessInfo.processInfo.environment["LUAR_MOTION"] != "0"
    static var forceReduce = ProcessInfo.processInfo.environment["LUAR_REDUCE_MOTION"] == "1"

    #if DEBUG
    /// The self-checks run in a window nobody sees.
    static var movesOffscreen = false
    #endif
    private static var cachedReduce: Bool?
    private static var observing = false

    /// The one test for "keep still". macOS Accessibility › Display › Reduce motion, cached and refreshed when the
    /// setting changes; in the new look the app's own Movement setting comes first (`Calm` reads the same two).
    static var reduceMotion: Bool {
        if forceReduce { return true }
        if Look.paper {
            switch Calm.movement {
            case .reduced: return true
            case .full: return false
            case .system: break
            }
        }
        if let cachedReduce { return cachedReduce }
        let v = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        cachedReduce = v
        if !observing {
            observing = true
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                              object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { cachedReduce = nil }
            }
        }
        return v
    }

    /// Whether anything animated on `view` can be seen: a layer, in a visible window on a screen that isn't
    /// fully covered. Off-screen renders, hidden windows and the launch warm-up get the end state at once.
    static func canAnimate(_ view: NSView?) -> Bool {
        guard enabled, let view, view.layer != nil, let w = view.window, w.isVisible, !view.isHiddenOrHasHiddenAncestor else { return false }
        #if DEBUG
        if movesOffscreen { return true }
        #endif
        return w.occlusionState.contains(.visible) && MOverlayPaint.usesLayers(w)
    }

    // MARK: Primitives

    /// What a layer does in the new look on the app's one spring (ComponentsTravel.swift): its place, size, shape. A fade has
    /// the plain curve.
    private static func travels(_ keyPath: String) -> Bool { Look.paper && (keyPath.hasPrefix("position") || keyPath.hasPrefix("bounds") || keyPath.hasPrefix("transform") || keyPath == "shadowPath") }
    /// Set while something that already moves is sent elsewhere: every layer of it goes on from this one moment, not from
    /// whenever the turn is done. 0: with the commit.
    static var begin: CFTimeInterval = 0
    static func onTheMove(_ body: () -> Void) { begin = CACurrentMediaTime(); body(); begin = 0 }

    /// Set while the sidebar folds or unfolds: all that glides then does it with the softer start.
    private(set) static var soft = false
    static func softly(_ on: Bool = true, _ body: () -> Void) { let was = soft; soft = on; body(); soft = was }

    /// One animation of `keyPath` on `layer`, replacing any running under `key`.
    /// `hold` keeps the end value on screen after it finishes (exits, before the view is removed).
    static func run(_ layer: CALayer, _ keyPath: String, from: Any?, to: Any?, duration: TimeInterval,
                    curve: CAMediaTimingFunction = DT.Motion.standard, spring: Bool = false, additive: Bool = false,
                    hold: Bool = false, key: String? = nil, after: TimeInterval = 0, completion: (() -> Void)? = nil) {
        let a: CAPropertyAnimation
        if soft, additive, travels(keyPath), let d = from as? Double, (to as? NSNumber)?.doubleValue == 0 {
            a = Travel.soft(keyPath, from: d, duration)
        } else {
            let b: CABasicAnimation
            if travels(keyPath) {
                b = Travel.spring(keyPath, duration)
            } else if spring {
                let s = CASpringAnimation(keyPath: keyPath)
                let p = DT.Motion.spring
                s.mass = p.mass
                s.stiffness = p.stiffness
                s.damping = p.damping
                s.duration = s.settlingDuration
                b = s
            } else {
                b = CABasicAnimation(keyPath: keyPath)
                b.duration = duration
                b.timingFunction = curve
            }
            b.fromValue = from
            b.toValue = to
            a = b
        }
        a.isAdditive = additive
        if Look.paper {
            let start = after > 0 ? layer.convertTime(CACurrentMediaTime(), from: nil) + after : begin > 0 ? layer.convertTime(begin, from: nil) : 0
            a.timed(Score(over: a.duration, begin: start, holds: hold))
        } else {
            if hold { a.fillMode = .forwards; a.isRemovedOnCompletion = false }
            if after > 0 { a.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + after; a.fillMode = hold ? .both : .backwards }
        }
        // Each run on a key gets a token: a completion whose animation was replaced by a newer run on the
        // same key (an appear over a half-done disappear) is stale and skipped.
        let k = key ?? keyPath
        let token = nextToken
        nextToken &+= 1
        layer.setValue(token, forKey: "luar.token." + k)
        CATransaction.begin()
        if let completion {
            CATransaction.setCompletionBlock(once({ [weak layer] in
                guard let layer, (layer.value(forKey: "luar.token." + k) as? Int) == token else { return }
                completion()
            }, fallback: a.duration + after))
        }
        layer.add(a, forKey: k)
        CATransaction.commit()
    }
    private static var nextToken = 0

    /// `body` once: when Core Animation reports the end, or shortly after it should have ended (a window
    /// that stopped rendering mid-animation never reports it).
    private static func once(_ body: @escaping () -> Void, fallback: TimeInterval) -> () -> Void {
        var done = false
        let fire = { if !done { done = true; body() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + fallback + DT.Motion.quick) { fire() }
        return { MainActor.assumeIsolated { fire() } }
    }

    /// The value on screen right now (mid-animation included), else the model value.
    static func current(_ layer: CALayer, _ keyPath: String) -> Any? {
        layer.presentation()?.value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath)
    }

    private static func currentFloat(_ layer: CALayer, _ keyPath: String, else fallback: CGFloat) -> CGFloat {
        (current(layer, keyPath) as? NSNumber).map { CGFloat($0.doubleValue) } ?? fallback
    }

    /// It has its place already and comes from `by` beside it, added to whatever still runs: turned round halfway it is only
    /// one more of these, and keeps its speed. `by` is therefore from the place it had in the layout, not from where it is
    /// seen. `key` must be a new one each time.
    static func shift(_ layer: CALayer, _ path: String, by d: CGFloat, over time: TimeInterval, key: String) {
        if abs(d) >= 0.25 { run(layer, path, from: Double(d), to: 0, duration: time, additive: true, key: "\(key).\(path)") }
    }
    /// The same both ways at once: one animation where it can be one.
    static func shift(_ layer: CALayer, to p: NSPoint, over time: TimeInterval, key: String) {
        guard soft else { shift(layer, "position.x", by: p.x, over: time, key: key); shift(layer, "position.y", by: p.y, over: time, key: key); return }
        guard abs(p.x) >= 0.25 || abs(p.y) >= 0.25 else { return }
        let a = Travel.soft(from: p, time)
        a.isAdditive = true
        a.timed(Score(over: time, begin: begin > 0 ? layer.convertTime(begin, from: nil) : 0))
        layer.add(a, forKey: key + ".position")
    }
    /// The same for a point (`position`) and a size (`bounds.size`).
    private static func shift(_ layer: CALayer, by p: NSPoint, size d: NSSize = .zero, over time: TimeInterval, key: String, after: TimeInterval = 0) {
        moves += 1
        if p != .zero { run(layer, "position", from: NSValue(point: p), to: NSValue(point: .zero), duration: time, additive: true, key: "\(key).\(moves)", after: after) }
        if d != .zero { run(layer, "bounds.size", from: NSValue(size: d), to: NSValue(size: .zero), duration: time, additive: true, key: "\(key).size.\(moves)") }
    }
    private static var moves = 0
    #if DEBUG
    /// Whether it is on its way to its place.
    static func isMoving(_ v: NSView) -> Bool { v.layer?.animationKeys()?.contains { $0.hasPrefix("luar.slide") } == true }
    #endif

    // MARK: Pop-ups (sheet, popover, menu, toast)

    static let opacityKey = "luar.opacity"
    private static let offsetKey = "luar.offset"

    /// A pop-up arriving: opacity to 1 and its vertical offset to 0, from wherever it is (a fresh view
    /// starts transparent, `offsetY` away in its superview's coordinates). Reduce Motion: the fade only.
    /// The model values are never touched, so layout and AppKit see a settled view throughout.
    /// `after`: once what it takes the place of is gone.
    static func enter(_ view: NSView, offsetY: CGFloat, duration: TimeInterval = DT.Motion.enter, after: TimeInterval = 0) {
        guard canAnimate(view), let layer = view.layer else { return }
        let fresh = layer.animation(forKey: opacityKey) == nil
        let fromOpacity = fresh ? 0 : currentFloat(layer, "opacity", else: 0)
        run(layer, "opacity", from: fromOpacity, to: layer.opacity, duration: duration, key: opacityKey, after: after)
        let fromY = fresh ? offsetY : currentFloat(layer, "transform.translation.y", else: 0)
        if reduceMotion || fromY == 0 { layer.removeAnimation(forKey: offsetKey); return }
        run(layer, "transform.translation.y", from: fromY, to: 0, duration: duration, key: offsetKey, after: after)
    }

    /// A pop-up leaving: from where it is now (a sheet closed mid-open reverses) to transparent and
    /// `offsetY`, with the quicker exit curve; then `completion` (remove the view there). Instant when
    /// nothing can be seen.
    static func exit(_ view: NSView, offsetY: CGFloat, duration: TimeInterval = DT.Motion.quick, completion: @escaping () -> Void) {
        guard canAnimate(view), let layer = view.layer else { completion(); return }
        let fromOpacity = currentFloat(layer, "opacity", else: CGFloat(layer.opacity))
        run(layer, "opacity", from: fromOpacity, to: 0, duration: duration, curve: DT.Motion.exit, hold: true, key: opacityKey,
            completion: completion)
        if reduceMotion { return }
        let fromY = currentFloat(layer, "transform.translation.y", else: 0)
        run(layer, "transform.translation.y", from: fromY, to: offsetY, duration: duration, curve: DT.Motion.exit, hold: true, key: offsetKey)
    }

    // MARK: Luar's own moves

    private static let pressKey = "luar.press"

    /// How far a control of this size shrinks: to `scale`, and by no more than a wide one can without a leap.
    static func pressed(_ size: NSSize, _ scale: CGFloat) -> CGFloat { max(scale, 1 - DT.Motion.pressMost / max(1, size.width, size.height)) }

    /// A control under the finger: down to `scale` in 100 ms and back in 180, about its middle, from wherever it is.
    static func press(_ view: NSView, down: Bool, scale: CGFloat) {
        guard let layer = view.layer else { return }
        guard canAnimate(view), !reduceMotion else { layer.removeAnimation(forKey: pressKey); return }
        let from = layer.animation(forKey: pressKey) == nil ? CATransform3DIdentity : layer.presentation()?.transform ?? CATransform3DIdentity
        run(layer, "transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: down ? about(layer, pressed(layer.bounds.size, scale)) : CATransform3DIdentity),
            duration: down ? DT.Motion.press : DT.Motion.release, hold: down, key: pressKey)
    }

    /// A layer without contents to stretch, already in its place, comes to it from `old`: the frame it had, in its superview
    /// as that is now.
    static func glide(_ view: NSView, from old: NSRect, duration: TimeInterval) {
        guard canAnimate(view), !reduceMotion, let layer = view.layer else { return }
        let f = view.frame, a = layer.anchorPoint, dw = old.width - f.width, dh = old.height - f.height
        shift(layer, by: NSPoint(x: old.minX - f.minX + a.x * dw, y: old.minY - f.minY + a.y * dh), size: NSSize(width: dw, height: dh), over: duration, key: "luar.slide")
    }

    /// A view already in its new place comes to it from `dx`, `dy` away.
    static func arriveFrom(_ view: NSView, dx: CGFloat = 0, dy: CGFloat = 0, duration: TimeInterval) {
        guard canAnimate(view), !reduceMotion, let layer = view.layer else { return }
        shift(layer, by: NSPoint(x: dx, y: dy), over: duration, key: "luar.listMove")
    }

    /// Scaled about a point of the layer (its middle, unless told otherwise), wherever its anchor is.
    private static func about(_ layer: CALayer, _ k: CGFloat, _ p: NSPoint? = nil) -> CATransform3D {
        let b = layer.bounds, q = p ?? NSPoint(x: b.midX, y: b.midY)
        let dx = q.x - (b.minX + layer.anchorPoint.x * b.width), dy = q.y - (b.minY + layer.anchorPoint.y * b.height)
        return CATransform3DScale(CATransform3DMakeTranslation(dx * (1 - k), dy * (1 - k), 0), k, k, 1)
    }

    /// Turned about its middle by `angle` (radians, clockwise on screen), it comes back to how it is.
    static func turn(_ view: NSView, from angle: CGFloat, duration: TimeInterval) {
        guard canAnimate(view), !reduceMotion, let layer = view.layer else { return }
        let b = layer.bounds, dx = (0.5 - layer.anchorPoint.x) * b.width, dy = (0.5 - layer.anchorPoint.y) * b.height
        // interpolated as an angle: a matrix halfway between two turns is smaller than either
        layer.add({
            let a = CAKeyframeAnimation(keyPath: "transform")
            a.values = Travel.way(duration).map { k in NSValue(caTransform3D: CATransform3DTranslate(CATransform3DRotate(CATransform3DMakeTranslation(dx, dy, 0), angle * (1 - k), 0, 0, 1), -dx, -dy, 0)) }
            return a.timed(Score(over: duration))
        }(), forKey: "luar.turn")
    }
    /// It shakes its head, once and gently: it can't yet. Nothing moves away from its place.
    static func sway(_ view: NSView) {
        guard canAnimate(view), !reduceMotion, let layer = view.layer else { return }
        let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
        a.values = [0, 5, -4, 2.5, -1, 0]
        a.calculationMode = .cubic
        a.isAdditive = true
        a.duration = DT.Motion.slow
        layer.add(a, forKey: "luar.sway")
    }
    /// How far it is turned on screen now.
    static func turned(_ view: NSView) -> CGFloat {
        guard let l = view.layer, l.animation(forKey: "luar.turn") != nil, let t = l.presentation()?.transform else { return 0 }
        return atan2(t.m12, t.m11)
    }

    // MARK: Helpers for screens

    /// Crossfades `view` from what it shows now to what it shows after this turn's change (its next draw,
    /// a swapped subview, a new string). Call right before making the change. Status dots and labels, a
    /// count that changed meaning, an icon swap. Kept under Reduce Motion (it isn't movement).
    static func crossfade(_ view: NSView, duration: TimeInterval = DT.Motion.slide) {
        guard canAnimate(view), let layer = view.layer else { return }
        crossfade(layer: layer, duration: duration)
    }

    /// What `view` shows now goes aside, and what it shows after this turn's change comes in from the other side: from the
    /// right when that lies `forward`. For two lists side by side in one place; without movement a crossfade.
    static func push(_ view: NSView, forward: Bool, duration: TimeInterval = DT.Motion.turn) {
        guard canAnimate(view), let layer = view.layer else { return }
        guard !reduceMotion else { crossfade(layer: layer, duration: DT.Motion.fast); return }
        let t = CATransition()
        t.type = .push
        t.subtype = forward ? .fromRight : .fromLeft
        t.duration = duration
        t.timingFunction = DT.Motion.soft
        layer.add(t, forKey: "luar.crossfade")
    }

    /// The same for a bare layer.
    static func crossfade(layer: CALayer, duration: TimeInterval = DT.Motion.slide) {
        guard enabled else { return }
        let t = CATransition()
        t.type = .fade
        t.duration = duration
        t.timingFunction = DT.Motion.standard
        layer.add(t, forKey: "luar.crossfade")
    }

    /// Fades a view in where it already is (a row, a banner, a panel's first content). Its layout is done
    /// once, up front; only opacity moves. Unhide it first: a hidden view can't animate. Mid-fade (a
    /// disappear still running) it continues from the opacity on screen.
    static func appear(_ view: NSView, duration: TimeInterval = DT.Motion.slide) {
        guard canAnimate(view), let layer = view.layer else { return }
        let from = layer.animation(forKey: opacityKey) == nil ? 0 : currentFloat(layer, "opacity", else: 0)
        run(layer, "opacity", from: from, to: layer.opacity, duration: duration, key: opacityKey)
    }

    /// Fades a view out where it is, then `completion` (hide it there). Immediate when it can't be seen.
    /// The view stays transparent until `completion` hides it; if `completion` decides to keep it (a newer
    /// state wants it back), it returns at once to full opacity, so call `appear` there to fade it back.
    /// To remove a view use `fadeAway`, which also stops it taking clicks while it fades.
    static func disappear(_ view: NSView, duration: TimeInterval = DT.Motion.quick, curve: CAMediaTimingFunction = DT.Motion.exit, completion: @escaping () -> Void) {
        guard canAnimate(view), let layer = view.layer else { completion(); return }
        run(layer, "opacity", from: currentFloat(layer, "opacity", else: CGFloat(layer.opacity)), to: 0, duration: duration,
            curve: curve, hold: true, key: opacityKey) {
            completion()
            // Drop the held end state, unless `completion` already started a new fade (appear) on the key.
            if layer.animation(forKey: opacityKey)?.isRemovedOnCompletion == false { layer.removeAnimation(forKey: opacityKey) }
        }
    }

    /// There or not, with a fade either way; turned round halfway it goes on from where it is. `on` fades over the time of
    /// what uncovers it, off is quick: something else is about to stand there.
    static func show(_ view: NSView, _ on: Bool, animated: Bool = true) {
        if on {
            let was = view.isHidden
            view.isHidden = false
            // (only from a fade out: asked twice in one turn, it would begin again from its whole strength)
            if animated, was || view.layer?.animation(forKey: opacityKey)?.isRemovedOnCompletion == false { appear(view, duration: DT.Motion.panel) }
        } else if !view.isHidden {
            if animated { disappear(view, duration: DT.Motion.fast) { [weak view] in view?.isHidden = true } } else { view.layer?.removeAnimation(forKey: opacityKey); view.isHidden = true }
        }
    }

    /// There, once what still goes over its place has passed: the first cell of the rail under New session's plus, the
    /// accounts under the last rows.
    static func showAfter(_ view: NSView, _ wait: TimeInterval = 0.16, fresh: Bool = false) {
        guard canAnimate(view.superview), let layer = view.layer else { view.isHidden = false; return }
        let from = view.isHidden || fresh ? 0 : currentFloat(layer, "opacity", else: 1)
        view.isHidden = false
        run(layer, "opacity", from: from, to: layer.opacity, duration: DT.Motion.panel - DT.Motion.quick, key: opacityKey, after: wait)
    }

    /// Removes `view` with a fade: it moves into a click-through ghost at the same place (so nothing under
    /// the pointer can be clicked while it fades), fades out over 120 ms and is gone. Immediate when it
    /// can't be seen.
    static func fadeAway(_ view: NSView, duration: TimeInterval = DT.Motion.quick) {
        guard let sup = view.superview, canAnimate(view) else { view.removeFromSuperview(); return }
        let ghost = Ghost(frame: view.frame)
        ghost.wantsLayer = true
        ghost.autoresizingMask = view.autoresizingMask
        sup.addSubview(ghost, positioned: .above, relativeTo: view)
        view.frame = ghost.bounds
        ghost.addSubview(view)
        disappear(ghost, duration: duration) { [weak ghost] in
            guard let ghost else { return }
            if view.superview === ghost { view.removeFromSuperview() }
            ghost.removeFromSuperview()
        }
    }

    /// A list whose rows are subviews of `container` laid out by frame (the sidebar, panel lists) or by a
    /// stack view. `change` adds, removes and repositions rows synchronously; afterwards:
    ///
    /// - rows that moved slide from where they were (an additive position animation, so a later change
    ///   mid-slide retargets smoothly) over 160 ms;
    /// - new rows fade in over 160 ms;
    /// - removed rows fade out where they were over 120 ms (they sit in a click-through ghost meanwhile)
    ///   while the rows below slide up into the gap: the height collapse, with one layout pass.
    ///
    /// The first fill (no rows before), a list that can't be seen, and calls where nothing moved do nothing
    /// extra, so it's safe on every rebuild; call it only when the set or order of rows changed, not on a
    /// streaming refresh. More than `listCap` rows arriving or leaving at once (a filter keystroke over a
    /// long list) just swaps, like the Files and Diff tables. Views that are hidden rather than removed
    /// fade out from a snapshot (a handful at most). Reduce Motion: fades only, no slides.
    static let listCap = 40

    /// On paper: rows take 220 ms to their new place (`moving`: 320 between the Inbox's groups), and a new row comes down 8 pt.
    static func list(in container: NSView, moving: TimeInterval = Look.paper ? DT.Motion.move : DT.Motion.slide, _ change: () -> Void) {
        guard canAnimate(container) else { change(); return }
        struct Before { let view: NSView; let origin, stood: NSPoint }
        var before: [ObjectIdentifier: Before] = [:]
        for v in container.subviews where !(v is Ghost) && !v.isHidden {
            var o = v.frame.origin
            if let l = v.layer, let p = l.presentation() {
                o.x += p.position.x - l.position.x
                o.y += p.position.y - l.position.y
            }
            before[ObjectIdentifier(v)] = Before(view: v, origin: o, stood: v.frame.origin)
        }
        // What was taken away a moment ago and is still fading: asked for again, it comes back from there.
        var going: [ObjectIdentifier: (at: NSPoint, strength: Float)] = [:]
        for case let g as Ghost in container.subviews {
            if let v = g.subviews.first, let l = g.layer { going[ObjectIdentifier(v)] = (g.frame.origin, l.presentation()?.opacity ?? l.opacity) }
        }
        change()
        guard !before.isEmpty else { return }
        container.layoutSubtreeIfNeeded()
        let after = container.subviews.filter { !($0 is Ghost) && !$0.isHidden }
        let afterIDs = Set(after.map(ObjectIdentifier.init))
        let gone = before.filter { !afterIDs.contains($0.key) }
        let arrived = after.filter { before[ObjectIdentifier($0)] == nil }
        guard gone.count + arrived.count <= listCap else { return }
        // What is new waits until the others have made room: never words over words.
        let makeRoom = Look.paper && !reduceMotion && !arrived.isEmpty && after.contains { v in before[ObjectIdentifier(v)].map { abs($0.origin.y - v.frame.minY) >= 0.5 } ?? false }
        let wait = makeRoom ? DT.Motion.makeRoom : 0
        // And what moves up into a place lets the one that stood there go first.
        let after0 = Look.paper && !gone.isEmpty && arrived.isEmpty ? DT.Motion.makeRoom / 2 : 0
        for v in after {
            guard let layer = v.layer else { continue }
            if let b = before[ObjectIdentifier(v)] {
                // (the new look adds to what still runs, today's starts again from where it is seen)
                let from = Look.paper ? b.stood : b.origin, dx = from.x - v.frame.minX, dy = from.y - v.frame.minY
                guard !reduceMotion, abs(dx) >= 0.5 || abs(dy) >= 0.5 else { continue }
                if Look.paper { shift(layer, by: NSPoint(x: dx, y: dy), over: moving, key: "luar.listMove", after: after0); continue }
                run(layer, "position", from: NSValue(point: NSPoint(x: dx, y: dy)), to: NSValue(point: .zero),
                    duration: moving, additive: true, key: "luar.listMove", after: after0)
            } else if Look.paper, let g = going[ObjectIdentifier(v)] {
                run(layer, "opacity", from: g.strength * layer.opacity, to: layer.opacity, duration: DT.Motion.slide, key: opacityKey)
                if !reduceMotion { shift(layer, by: NSPoint(x: g.at.x - v.frame.minX, y: g.at.y - v.frame.minY), over: moving, key: "luar.listMove") }
            } else {
                run(layer, "opacity", from: 0, to: layer.opacity, duration: DT.Motion.slide, key: opacityKey, after: wait)
                if Look.paper, !reduceMotion {
                    run(layer, "position", from: NSValue(point: NSPoint(x: 0, y: container.isFlipped ? -DT.Motion.rise : DT.Motion.rise)), to: NSValue(point: .zero),
                        duration: DT.Motion.slide, additive: true, key: "luar.listMove", after: wait)
                }
            }
        }
        var snapshots = 0
        for b in gone.values {
            let frame = NSRect(origin: b.origin, size: b.view.frame.size)
            let ghost: Ghost
            if b.view.superview == nil {
                // Removed: the row itself fades in a click-through ghost.
                ghost = Ghost(frame: frame)
                // without a layer of its own it can't fade, and the row was simply gone
                ghost.wantsLayer = true
                b.view.frame = ghost.bounds
                ghost.addSubview(b.view)
            } else if b.view.superview === container, b.view.isHidden, snapshots < 8, let image = snapshot(b.view) {
                // Hidden in place (it may come back): a picture of it fades instead.
                snapshots += 1
                ghost = Ghost(frame: frame)
                ghost.wantsLayer = true
                ghost.layer?.contents = image
                ghost.layer?.contentsGravity = .resize
            } else { continue }
            container.addSubview(ghost, positioned: .below, relativeTo: nil)
            disappear(ghost) { [weak ghost] in
                guard let ghost else { return }
                if b.view.superview === ghost { b.view.removeFromSuperview() }
                ghost.removeFromSuperview()
            }
        }
    }

    /// What a just-hidden view looked like, drawn once (it is unhidden for the draw within this turn, so
    /// nothing reaches the screen).
    private static func snapshot(_ view: NSView) -> NSImage? {
        guard view.bounds.width * view.bounds.height <= 800 * 800, !view.bounds.isEmpty else { return nil }
        view.isHidden = false
        defer { view.isHidden = true }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    /// Holds a removed row while it fades; never takes a click.
    private final class Ghost: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// One short, subtle highlight that settles (a finished task, a row that just arrived from elsewhere):
    /// a wash fades in over 80 ms, holds, and fades out over 220 ms, then goes away. No loop.
    static func highlight(_ view: NSView, color: NSColor = DT.accentWash, radius: CGFloat = DT.Radius.control,
                          hold: TimeInterval = DT.Motion.confirmHold, out: CGFloat = 0) {
        guard canAnimate(view) else { return }
        let wash = MLayerView(fill: color, radius: radius)
        wash.drawsOffscreen = false
        wash.frame = view.bounds.insetBy(dx: -out, dy: 0)
        wash.autoresizingMask = [.width, .height]
        view.addSubview(wash, positioned: .below, relativeTo: nil)
        guard let layer = wash.layer else { wash.removeFromSuperview(); return }
        run(layer, "opacity", from: 0, to: 1, duration: DT.Motion.fast, key: opacityKey)
        DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.fast + hold) { [weak wash] in
            guard let wash else { return }
            run(layer, "opacity", from: currentFloat(layer, "opacity", else: 1), to: 0, duration: DT.Motion.panel, hold: true,
                key: opacityKey) { [weak wash] in wash?.removeFromSuperview() }
        }
    }

    // MARK: Moving a contentless layer view (thumbs, knobs, indicators)

    /// Moves `view` to `frame`, sliding from where it is on screen (critically damped spring) when it can
    /// be seen and Reduce Motion is off; otherwise it jumps. For views whose layer has no contents to
    /// stretch (MLayerView: fill, border and radius as layer properties), so a size change costs nothing.
    /// Luar has one spring for everything; `duration` is its time (today's own settles in about 160 ms).
    static func slide(_ view: NSView, to frame: NSRect, duration: TimeInterval = DT.Motion.slide) {
        guard view.frame != frame else { return }
        guard canAnimate(view), !reduceMotion, let layer = view.layer, !view.frame.isEmpty else {
            if let l = view.layer { for k in l.animationKeys() ?? [] where k.hasPrefix("luar.slide") { l.removeAnimation(forKey: k) } }
            view.frame = frame
            return
        }
        if Look.paper { let old = view.frame; view.frame = frame; glide(view, from: old, duration: duration); return }
        let fromPos = layer.presentation()?.position ?? layer.position
        let fromSize = layer.presentation()?.bounds.size ?? layer.bounds.size
        view.frame = frame
        let dp = NSPoint(x: fromPos.x - layer.position.x, y: fromPos.y - layer.position.y)
        let ds = NSSize(width: fromSize.width - layer.bounds.width, height: fromSize.height - layer.bounds.height)
        run(layer, "position", from: NSValue(point: dp), to: NSValue(point: .zero), duration: duration, spring: true,
            additive: true, key: "luar.slidePos")
        if ds != .zero {
            run(layer, "bounds.size", from: NSValue(size: ds), to: NSValue(size: .zero), duration: duration, spring: true,
                additive: true, key: "luar.slideSize")
        }
    }
}

// MARK: - Panel slide

/// One slide of the sidebar or the side panel (MainWindow, "Panel and sidebar slide"). Positions are fractions of
/// the way from the open layout (0) to the closed one (1); the window has the open layout for the whole slide, so
/// turning it round mid-way is only a new run of the same layers from the fraction on screen.
@MainActor
struct PaneSlide {
    var opening: Bool
    /// Where this run starts.
    var from: CGFloat
    /// The sliding pane itself, and how far it travels to its closed place.
    let layer: CALayer
    let travel: CGFloat
    /// The terminal cards' window frames in the two layouts, and the crumb's way from one to the other.
    let open: [NSRect]
    let closed: [NSRect]
    let crumb: CGFloat
    /// Applies the closed layout (at the end, when it closes).
    let close: () -> Void
    var started: CFTimeInterval = 0
    var end: DispatchWorkItem?

    var to: CGFloat { opening ? 0 : 1 }

    /// The fraction on screen now, from the pane's `offset` in the presentation layer. In a run's first frame that
    /// layer still shows what was there before the run, so it counts as being at its start.
    func shown(offset: CGFloat?, at now: CFTimeInterval) -> CGFloat {
        guard let offset, travel != 0, now - started >= 1.0 / 60 else { return from }
        return min(max(offset / travel, 0), 1)
    }
}

// MARK: - Hover wash

/// The fading hover / press wash of one view (DESIGN.md §3a): an MLayerView under the view's subviews and
/// over its own drawing, whose opacity animates between DT.Wash levels (80 ms up, 120 ms down). Every
/// MInteractiveView has one; a view that isn't one (a clickable card) keeps one too:
///
///     private lazy var wash = MHoverWash(self, radius: DT.Radius.card)
///     hovered → wash.show(hovered ? .hover : nil)
///     draw(_:) → if !wash.isLayer, hovered { MDraw.shape(…, fill: DT.hover) }   // off-screen renders
///     viewDidChangeEffectiveAppearance / viewDidMoveToWindow → wash.refresh()
@MainActor
final class MHoverWash {
    private weak var host: NSView?
    private var view: MLayerView?
    private var shown: CGFloat = 0
    private var current: DT.Wash?
    var radius: CGFloat
    /// Room between the host's edges and the wash (a row inside a card: 4, concentric corners).
    var inset: CGFloat = 0
    /// What it lies on, when that is not the host's own drawing.
    weak var over: NSView?

    init(_ host: NSView, radius: CGFloat = DT.Radius.control) {
        self.host = host
        self.radius = radius
    }

    /// True when the wash layer paints the state (on screen); false in off-screen renders, where the host's
    /// draw(_:) paints it.
    var isLayer: Bool { MOverlayPaint.usesLayers(host?.window) }

    /// `over`: another time for the fade than usual.
    func show(_ target: DT.Wash?, animated: Bool = true, over: TimeInterval? = nil) {
        current = target
        guard let host, target != nil || view != nil else { return }
        guard isLayer else { view?.removeFromSuperview(); view = nil; shown = 0; return }
        let v: MLayerView
        if let view { v = view } else {
            v = MLayerView(fill: (target ?? .hover).ink, radius: radius)
            v.drawsOffscreen = false
            v.frame = host.bounds.insetBy(dx: inset, dy: inset)
            v.autoresizingMask = [.width, .height]
            v.alphaValue = 0
            if let ground = self.over, ground.superview === host { host.addSubview(v, positioned: .above, relativeTo: ground) } else { host.addSubview(v, positioned: .below, relativeTo: nil) }
            view = v
        }
        if let target, v.fill !== target.ink { v.fill = target.ink }
        if v.radius != radius { v.radius = radius }
        let opacity = target.map { $0.opacity(dark: DT.isDark(host.effectiveAppearance)) } ?? 0
        guard opacity != shown || v.alphaValue != opacity else { return }
        let rising = opacity > shown
        shown = opacity
        guard let layer = v.layer else { v.alphaValue = opacity; return }
        let from = MMotion.current(layer, "opacity")
        v.alphaValue = opacity
        if animated, MMotion.canAnimate(host) {
            MMotion.run(layer, "opacity", from: from, to: Float(opacity), duration: over ?? (rising ? DT.Motion.fast : DT.Motion.quick), key: "luar.wash")
        } else {
            layer.removeAnimation(forKey: "luar.wash")
        }
    }

    /// The window or appearance changed: the same state, re-resolved, without a fade.
    func refresh() { show(current, animated: false) }
}

// MARK: - Layer view

/// A rounded rect (fill, optional border, radius) that is pure layer properties on screen, so it can fade,
/// slide and resize without redrawing; off-screen renders (`cacheDisplay`) get the same shape from draw(_:).
/// The pieces components animate: hover and press washes, the segmented thumb, the tab indicator, the
/// toggle's tracks and knob. Never takes clicks.
class MLayerView: NSView {
    var fill: NSColor? { didSet { needsDisplay = true } }
    var border: NSColor? { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = DT.Space.hairline { didSet { needsDisplay = true } }
    var radius: CGFloat { didSet { needsDisplay = true } }
    /// A circle (or pill) at any size: the radius follows the shorter side.
    var round = false { didSet { needsDisplay = true } }
    /// False for washes: they are transient states that screenshots and drag images leave out.
    var drawsOffscreen = true

    init(fill: NSColor? = nil, border: NSColor? = nil, radius: CGFloat = DT.Radius.control) {
        self.fill = fill
        self.border = border
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    private var shapeRadius: CGFloat { round ? min(bounds.width, bounds.height) / 2 : radius }

    override var wantsUpdateLayer: Bool { MOverlayPaint.usesLayers(window) }
    override func updateLayer() {
        MSurface.paint(self, fill: fill, border: border, borderWidth: borderWidth, radius: shapeRadius)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard drawsOffscreen else { return }
        let r = shapeRadius
        if let fill { fill.setFill(); MDraw.rounded(bounds, r).fill() }
        if let border {
            border.setStroke()
            let p = MDraw.rounded(bounds.insetBy(dx: borderWidth / 2, dy: borderWidth / 2), max(0, r - borderWidth / 2))
            p.lineWidth = borderWidth
            p.stroke()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed, round { needsDisplay = true }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { false }
}
