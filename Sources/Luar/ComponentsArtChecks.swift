#if DEBUG
import AppKit
import QuartzCore

/// `--component-png art <folder> --check`: that every drawing loads, that a change ends on the still picture and
/// leaves nothing running, that interrupting one carries on from what is on screen, and what it all costs.
/// The views live in a window that is never on screen.
@MainActor enum ArtChecks {
    private static var failed = 0
    private static func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAILED ") + what); if !ok { failed += 1 } }
    private static func ms(_ n: Int = 1, _ f: () -> Void) -> Double { let t = CACurrentMediaTime(); for _ in 0..<n { f() }; return (CACurrentMediaTime() - t) * 1000 / Double(n) }
    private static func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
    private static func footprint() -> Double {
        var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return r == KERN_SUCCESS ? Double(i.phys_footprint) / 1_048_576 : 0
    }
    private static func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    private static func bytes(_ i: CGImage?) -> Int { i.map { $0.bytesPerRow * $0.height } ?? 0 }
    private static func inked(_ i: CGImage?) -> Bool { i.map { NSBitmapImageRep(cgImage: $0) }.map { r in stride(from: 0, to: r.pixelsHigh, by: 1).contains { y in (0..<r.pixelsWide).contains { (r.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 } } } ?? false }
    private static func same(_ a: CGImage?, _ b: CGImage?) -> Bool { a?.dataProvider?.data == b?.dataProvider?.data && a != nil }

    static func run(_ folder: URL) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let before = footprint()

        // everything loads
        let all = Art.names(.interface) + Art.names(.projects) + Art.names(.commands)
        check(all.count == 103, "62 interface icons, 30 project drawings, 11 commands (\(all.count))")
        let load = ms { for n in all { for z in [CGFloat(16), 28, 64] { _ = Art.glyph(n, size: z) } } }
        check(all.allSatisfy { n in [CGFloat(16), 28, 64].allSatisfy { Art.glyph(n, size: $0)?.line != nil || Art.glyph(n, size: $0)?.dark != nil } }, "each at three sizes, read in \(String(format: "%.1f", load)) ms altogether")
        check(Crest.names.allSatisfy { Crest.word($0) != "" }, "ten crests")
        check((ArtScene.names + ["lamp"]).allSatisfy { !(ArtPicture.named($0)?.ops.isEmpty ?? true) }, "every scene and the large lantern (\(ArtScene.names.count))")
        check(ArtScene.names.allSatisfy { n in ArtPicture.named(n).map { $0.size == CGSize(width: 240, height: 160) && !$0.alt.isEmpty } ?? false }, "every scene of one size, and says in words what it shows")
        check(Art.path("M100 200l50 0 0 50z")?.boundingBox == CGRect(x: 1, y: 2, width: 0.5, height: 0.5), "paths are read as written")

        // a window off every screen, so that the views have layers and Core Animation runs
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 600, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        root.wantsLayer = true
        w.contentView = root
        w.appearance = NSAppearance(named: .aqua)
        let marks = LanternState.allCases.enumerated().map { i, s in let v = LanternView(s, size: 18); v.frame.origin = CGPoint(x: 20 + i * 40, y: 20); root.addSubview(v); return v }
        let icon = ArtIcon("branch"); icon.frame.origin = CGPoint(x: 20, y: 80); root.addSubview(icon)
        let ring = AccountRing("plum", name: "Work", used: 0.38, size: 40); ring.frame.origin = CGPoint(x: 60, y: 80); root.addSubview(ring)
        let lamp = ProjectLantern("p-boat", name: "Harbor"); lamp.frame.origin = CGPoint(x: 120, y: 80); root.addSubview(lamp)
        let string = LanternString([.working, .done, .needs]); string.frame.origin = CGPoint(x: 320, y: 80); root.addSubview(string)
        ArtView.movesForChecks = true
        // a window nobody can see soon stops hearing that animations ended; ordering it in again wakes it
        func fresh() { w.orderOut(nil); wait(0.1); w.orderFrontRegardless() }
        w.orderFrontRegardless()
        wait(0.2)

        // still pictures are shared
        check(marks.allSatisfy { inked($0.stillForChecks) }, "every state draws")
        let twin = LanternView(.idle, size: 18); root.addSubview(twin); wait(0.05)
        check((twin.art.contents as! CGImage?) === (marks[0].art.contents as! CGImage?), "two lanterns alike share one picture")
        let hanging = LanternView(.resting, size: 30, cord: 15); hanging.frame.origin = CGPoint(x: 500, y: 0); root.addSubview(hanging)
        let strip = ArtStrip("general"); strip.frame = CGRect(x: 0, y: 270, width: 572, height: 130); root.addSubview(strip)
        root.layoutSubtreeIfNeeded(); wait(0.05)
        for v in [icon, ring, lamp, string, hanging, strip] as [NSView] {
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: rep)
            check(inked(rep.cgImage), "\(type(of: v)) shows in cacheDisplay previews")
        }
        if let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.cacheDisplay(in: root.bounds, to: rep)
            ArtSheets.write(rep.cgImage, folder.appendingPathComponent("views.png"))
        }
        strip.removeFromSuperview()

        // changes
        fresh()
        let m = marks[0], idle = m.art.contents as! CGImage
        m.set(.working)
        check(m.art.animationKeys()?.count == 1, "a change is one animation")
        wait(0.06)
        m.set(.needs)
        let a = m.art.animation(forKey: ArtFrames.key) as? CAKeyframeAnimation
        check(!same(a?.values?.first as! CGImage?, m.stillForChecks) && !same(a?.values?.first as! CGImage?, idle), "an interrupted change starts between the two")
        check(same(a?.values?.last as! CGImage?, m.stillForChecks), "and ends exactly on the still picture")
        wait(1)
        check(m.art.animationKeys()?.isEmpty ?? true, "nothing is left on the layer after it")
        fresh()
        marks[1].nudge()
        check(marks[1].art.animationKeys()?.count == 1, "the flame sways when Claude does something")
        marks[2].nudge()
        check(marks[2].art.animationKeys()?.isEmpty ?? true, "and only while working")
        ring.show(used: 0.7); lamp.set(.glowing); lamp.set(.working); string.lanterns[0].set(.done)
        wait(0.9); fresh(); wait(0.5)
        func running(_ l: CALayer) -> Int { (l.animationKeys()?.count ?? 0) + (l.sublayers ?? []).reduce(0) { $0 + running($1) } }
        check(running(root.layer!) == 0, "at rest: no animation on any layer")
        let c0 = cpu(); wait(3); let used = (cpu() - c0) / 3 * 100
        check(used < 0.5, String(format: "at rest: %.2f%% processor over 3 seconds", used))
        Calm.pretend = .reduced
        ArtView.movesForChecks = false
        check(Calm.on, "the app's own Movement setting keeps it still")
        m.set(.resting)
        check(m.art.animationKeys()?.isEmpty ?? true && same(m.art.contents as! CGImage?, m.stillForChecks), "calm: the drawing simply changes")
        Calm.pretend = .full
        ArtView.movesForChecks = true

        // appearance
        let light = icon.art.contents as! CGImage?
        w.appearance = NSAppearance(named: .darkAqua); wait(0.1)
        check(!same(light, icon.art.contents as! CGImage?), "drawings follow light and dark")

        // hills
        HillsView.keepsFor = 0.3
        let hills = HillsView(frame: root.bounds); root.addSubview(hills)
        let c1 = CACurrentMediaTime()
        while !hills.holdsPicture, CACurrentMediaTime() - c1 < 10 { wait(0.01) }
        check(hills.holdsPicture, String(format: "the hills arrive after %.0f ms, painted off the main thread", (CACurrentMediaTime() - c1) * 1000))
        hills.isHidden = true; wait(0.6)
        check(!hills.holdsPicture, "and are let go when hidden")
        hills.isHidden = false; wait(0.6)
        check(hills.holdsPicture, "and come back")
        hills.removeFromSuperview()

        // spoken
        for v in [marks[2], ring, lamp, string] as [NSView] { check(v.isAccessibilityElement() || v is LanternString, "says: \(v.accessibilityLabel() ?? "nothing")") }
        ring.show(standing: .early, spoken: "runs out 18 minutes early")
        check(ring.accessibilityLabel() == "Work, runs out 18 minutes early", "says: \(ring.accessibilityLabel() ?? "")")
        check(!icon.isAccessibilityElement(), "an icon beside words says nothing")
        for k in Lantern.MenuBar.allCases { let i = Lantern.menuBarImage(k, dark: false, count: k == .glowing ? 2 : 0); check(i.isTemplate == (k != .glowing), "menu bar \(k): \(i.isTemplate ? "template" : "coloured"), says \(i.accessibilityDescription ?? "")") }

        // the two sides of a lit one: only the brush may differ, and that by less than a third of the line's swell
        for dark in [false, true] { for scale in [CGFloat(1), 2] { for z in [CGFloat(20), 40, 96, 345] { for hung in [false, true] {
            let c = ArtColours.of(dark: dark), paint = Lantern.Paint(ink: c.ink, needs: c.needs, halo: c.needsSoft, hung: hung), way = LanternChange(from: LanternState.idle.numbers, to: LanternState.working.numbers, lasts: 1)
            let there = Lantern.uneven(LanternState.working.numbers, size: z, paint: paint, scale: scale), most = 0.08 * z / 16 + 1.5 / scale
            var on: CGFloat = 0
            for t in stride(from: 0.05, to: 1, by: 0.05) { let n = way.numbers(at: t); if n.flame >= 0.2 { on = max(on, Lantern.uneven(n, size: z, paint: paint, scale: scale)) } }
            check(there <= most && on <= most, String(format: "lit, %.0f pt at %.0fx, %@%@: left and right alike, at rest %.2f and on the way %.2f, at most %.2f", z, scale, dark ? "dark" : "light", hung ? ", hung" : "", there, on, most))
        } } } }

        // cost
        let q = Lantern.Paint(ink: ArtColours.light.ink, needs: ArtColours.light.needs, halo: ArtColours.light.needsSoft)
        for z in [CGFloat(12), 18, 40, 96] {
            let s = LanternChange(from: LanternState.working.numbers, to: LanternState.needs.numbers, lasts: 0.32).numbers(at: 0.1)
            var img: CGImage?
            let t = ms(50) { img = Lantern.image(s, size: z, tier: .of(z), paint: q, scale: 2) }
            print(String(format: "      lantern %3.0f pt at 2x: %.2f ms a picture, %.1f KB; a change to Needs you is %d pictures", z, t, Double(bytes(img)) / 1024, ArtFrames.count(0.32, bytesEach: bytes(img))))
        }
        print(String(format: "      icon 16 pt at 2x: %.3f ms;  crest 40 pt: %.2f ms;  large lantern 168 pt: %.1f ms;  hills: %.0f ms, 6.1 MB while Home shows",
                     ms(50) { _ = ArtCanvas.image(CGSize(width: 16, height: 16), scale: 2) { Art.paint("branch", in: CGRect(x: 0, y: 0, width: 16, height: 16), tint: q.ink, needs: q.needs, $0) } },
                     ms(50) { _ = ArtCanvas.image(CGSize(width: 40, height: 40), scale: 2) { Crest.paint("plum", in: CGRect(x: 0, y: 0, width: 40, height: 40), tint: q.ink, $0) } },
                     ms(5) { _ = ProjectLantern.image("p-boat", state: .working, size: 168, scale: 2, dark: false) }, ms { _ = Hills.image(dark: false) }))
        print(String(format: "      kept pictures: %d, %.0f KB of at most %.0f KB;  memory of this run: %.1f MB before, %.1f MB after", ArtCache.shared.count, Double(ArtCache.shared.bytes) / 1024, Double(ArtCache.shared.limit) / 1024, before, footprint()))
        print(failed == 0 ? "all fine" : "\(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
#endif
