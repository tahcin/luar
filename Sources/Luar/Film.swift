import Accelerate
import AppKit
import Darwin

// How a movement looks and what it costs, frame by frame, at real speed, in the app's own window off screen.
//
//   LUAR_LOOK=paper LUAR_SUPPORT_DIR=<scratch> Luar --film <name>|all|list --debug-control
//       [--to docs/screens/window] [--light] [--runs 3] [--say] [--crop x,y,width,height]
//
// Each scene is one interaction and gives one picture, `motion-<name>.png`: a row of frames per take, with their times.
// Beside the pictures every followed thing is looked at once per display frame, in what is on screen (the presentation
// layers), and the clear faults are named: gone for a moment, there twice, a jump, a way back, not ending where the model
// is, still moving long after, and the main thread busy for more than 8 ms while something moves (16 for the turn that answers a click in the middle of it). Exit 1 when there is one.
//
// Blocks only count in the release-like build, because debug code is several times slower:
//   scripts/mbuild.sh -c release -Xswiftc -DDEBUG --scratch-path .build/film
// `--runs 3` films every take three times and keeps the shortest worst block: what is really there is there every time.
#if DEBUG
/// How many times as long a movement takes that can be filmed slowly (Film.flicker).
enum FilmPace {
    nonisolated(unsafe) static var slow = 1.0
    /// `LUAR_FILM_WITHOUT=hold,sight,join,fade`: the passes without what keeps them from flashing, to see `--film passes-switch-*`
    /// find it: held until they are put to rest; a face that goes kept inside the window; who covers whom changes without a leap; one face comes as the other goes.
    static let without = Set((ProcessInfo.processInfo.environment["LUAR_FILM_WITHOUT"] ?? "").split(separator: ",").map(String.init))
}

@MainActor
final class Film {
    enum Stage {
        /// A window of this size with nothing in it but `root`.
        case empty(NSSize)
        /// The real window at work, with two sessions of a stand-in for Claude.
        case app
    }
    struct Scene {
        let name: String, says: String, stage: Stage
        let run: @MainActor (Film) -> Void
        init(_ name: String, _ says: String, stage: Stage = .empty(NSSize(width: 1000, height: 700)), _ run: @escaping @MainActor (Film) -> Void) {
            self.name = name; self.says = says; self.stage = stage; self.run = run
        }
    }
    static var scenes: [Scene] { WindowFilms.all + NameFilms.all + OverlayFilms.all + HoverFilms.all + TourFilms.all + BringFilms.all + PanelFilms.all + PassFilms.all + SettingsFilms.all + ActivityFilms.all }

    let window: NSWindow
    /// What the scene is put in: the empty window's own view, or everything in the real one.
    let root: NSView
    var wc: MainWindowController! { MainWindowController.existing }
    /// Of the window's content, y down. nil: all of it.
    var crop: NSRect?
    fileprivate var takes: [Take] = []
    fileprivate(set) var faults: [String] = []
    private var things: [Thing] = []
    private let runs: Int
    static let limit = 0.008
    /// Seconds from one picture to the next.
    private var pace = 1.0 / 60
    /// `LUAR_FILM_CARELESS=1`: without what keeps a sheet from being seen whole before it grows, to see `--film flash` find it.
    static let careless = ProcessInfo.processInfo.environment["LUAR_FILM_CARELESS"] == "1"
    /// `--crop`: another part of the window than the scene's own, for a closer look.
    fileprivate static var closer: NSRect?

    fileprivate init(window: NSWindow, root: NSView, runs: Int) { self.window = window; self.root = root; self.runs = runs }

    // MARK: What a scene says

    func look(at v: NSView, by air: CGFloat = 0) { crop = down(v.convert(v.bounds, to: nil)).insetBy(dx: -air, dy: -air) }

    /// A thing that is there all along, checked for gaps, jumps and its end.
    /// `changes`: other things may be written on it afterwards, fewer too.
    func follow(_ name: String, mayLeave: Bool = false, changes: Bool = false, _ find: @escaping () -> NSView?) {
        things.append(Thing(name: name, mayLeave: mayLeave, changes: changes) { find().map { [$0] } ?? [] })
    }
    /// A paper with something on it that opens out of a control or goes back into it. Beside the rest: never blank on the
    /// way, not there whole before it grows, not solid when it lies on its control, no leap from one frame to the next and no
    /// break in its speed when it is turned round.
    func followPaper(_ name: String, _ find: @escaping () -> NSView?) {
        things.append(Thing(name: name, mayLeave: true, isPaper: true) { find().map { [$0] } ?? [] })
    }
    /// The same thing in several views: never twice at full strength in two places.
    func group(_ name: String, mayLeave: Bool = false, _ find: [() -> NSView?]) {
        things.append(Thing(name: name, mayLeave: mayLeave) { find.compactMap { $0() } })
    }
    /// Many at once by their keys, new ones as they come (the rows of a list).
    func followAll(_ find: @escaping () -> [String: NSView]) { many.append(find) }
    private var many: [() -> [String: NSView]] = []
    func forget() { things = []; many = [] }

    func wait(_ s: Double, _ done: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(s)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
    func expect(_ what: String, _ ok: Bool, _ got: Any = "") { if !ok { fault("\(what) \(got)") } }
    func fault(_ s: String) { let t = takes.last.map { "\($0.title): " } ?? ""; if !faults.contains(t + s) { faults.append(t + s) } }

    // MARK: The pointer

    /// Where the made-up pointer is, in the window; nil: the real one counts.
    static var pointer: NSPoint?
    static func pointer(in w: NSWindow?) -> NSPoint? { w.map { pointer ?? $0.mouseLocationOutsideOfEventStream } }

    func point(at v: NSView?, _ p: NSPoint? = nil) {
        guard let v else { Self.pointer = NSPoint(x: -100, y: -100); hover(); return }
        Self.pointer = v.convert(p ?? NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
        hover()
    }
    /// The hand moved it there.
    func hover() { Hover.ask(in: window, .moved) }
    fileprivate(set) static var buttonIsDown = false
    private weak var held: NSView?
    private func mouse(_ t: NSEvent.EventType, _ clicks: Int) {
        guard let p = Self.pointer, let content = window.contentView,
              let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1) else { return }
        if t != .leftMouseDragged { Self.buttonIsDown = t == .leftMouseDown }
        Hover.button(t, in: window)
        switch t {
        case .leftMouseDown: held = content.hitTest(content.superview?.convert(p, from: nil) ?? p); held?.mouseDown(with: e)
        case .leftMouseDragged: held?.mouseDragged(with: e)
        default: held?.mouseUp(with: e); held = nil
        }
    }
    func press(_ v: NSView, _ p: NSPoint? = nil, clicks: Int = 1) { point(at: v, p); mouse(.leftMouseDown, clicks) }
    /// With the button down, by that much.
    func drag(_ dx: CGFloat, _ dy: CGFloat = 0) { if let p = Self.pointer { Self.pointer = NSPoint(x: p.x + dx, y: p.y + dy) }; mouse(.leftMouseDragged, 1) }
    func release(clicks: Int = 1) { mouse(.leftMouseUp, clicks) }
    func click(_ v: NSView, _ p: NSPoint? = nil, clicks: Int = 1) { press(v, p, clicks: clicks); release(clicks: clicks) }

    // MARK: Filming

    fileprivate struct Thing { let name: String; let mayLeave: Bool; var isPaper = false, changes = false; let find: () -> [NSView] }
    /// One view at one moment: on screen, and where it is going.
    fileprivate struct Seen { var t: Double; var shown, model: NSRect; var alpha, wants: CGFloat; var home: ObjectIdentifier?; var drawn = 0 }
    fileprivate final class Track {
        let name: String, view: NSView, mayLeave: Bool, isPaper: Bool, changes: Bool
        var looks: [Seen] = []
        init(_ n: String, _ v: NSView, _ m: Bool, _ p: Bool, _ c: Bool) { name = n; view = v; mayLeave = m; isPaper = p; changes = c }
    }
    fileprivate struct Block { var from: Double, long: Double, moving: Bool }
    fileprivate struct Frame { let t: Double; let image: CGImage }
    fileprivate final class Take {
        let title: String
        var frames: [Frame] = [], acts: [Double] = [], blocks: [Block] = [], tracks: [Track] = []
        var answer = 0.0, moved: ClosedRange<Double>?, area = NSRect.zero
        /// How far a paper came in each sixtieth of a second, in percent of its whole way; and when the first picture shows a change.
        var steps: [Int] = [], first: Double?
        var worst: Double { blocks.filter(\.moving).map(\.long).max() ?? 0 }
        init(_ t: String) { title = t }
    }

    /// `act` and what follows from it. `at`: more in the middle of it. `again` puts everything back, so that it can be
    /// filmed more than once for `--runs`.
    /// How long after what was done something may still move. A scene with many things one after the other says more.
    var stands = 0.62
    /// So long the scene itself holds the main thread up, to see what comes of it: that isn't the app's.
    var pause = 0.0
    func take(_ title: String, for seconds: Double = 0.45, at more: [(Double, @MainActor () -> Void)] = [], again: (@MainActor () -> Void)? = nil, _ act: @escaping @MainActor () -> Void) {
        var best = record(title, seconds, more, act)
        if let again {
            for _ in 1..<max(1, runs) {
                again(); settle()
                let next = record(title, seconds, more, act)
                if next.worst < best.worst { best = next }
            }
        }
        takes.append(best)
        judge(best)
    }
    /// Opens `find()` many times in a row, also right after it was closed and with the main thread busy, and looks at every
    /// picture: the finished thing must not be seen before it has grown.
    func again(_ title: String, times: Int = 20, _ find: @escaping () -> NSView?, open: @escaping @MainActor () -> Void, close: @MainActor () -> Void) {
        var flashes = 0
        // as many pictures as the window server gives: the one that matters is there for a few milliseconds
        pace = 1.0 / 240
        defer { pace = 1.0 / 60 }
        for i in 0..<times {
            let take = record("\(title), \(i + 1)", 0.6, i % 3 == 2 ? [(0.004, { usleep(40000) }), (0.06, { usleep(30000) })] : [], open)
            let v = find(), act = take.acts[0]
            guard let v, let last = take.frames.last else { fault("\(title): nothing opened"); return }
            let area = crop ?? NSRect(origin: .zero, size: window.contentView!.bounds.size), r = down(v.convert(v.bounds, to: nil)).intersection(area), k = CGFloat(last.image.width) / area.width
            let part = CGRect(x: (r.minX - area.minX) * k, y: (r.minY - area.minY) * k, width: r.width * k, height: r.height * k), after = take.frames.filter { $0.t > act }
            var bad = false
            if let j = after.firstIndex(where: { Self.differ($0.image, last.image, part) < 0.04 }), after[j...].contains(where: { Self.differ($0.image, last.image, part) > 0.2 }) {
                bad = true
                flashes += 1
                fault("\(title), \(i + 1): it stands there whole at \(Int((after[j].t - act) * 1000)) ms, before it grows")
            }
            if i == 0 || bad && flashes < 3 { takes.append(take) }
            close()
            // once in three it is asked for again before it is gone
            if i % 3 == 0 { wait(0.09) } else { settle() }
        }
        print("  \(title): \(flashes) of \(times) with a flash")
    }
    /// Does it `times` times and looks at every picture the window server gives for something that is there, goes and comes
    /// back. Knows no view.
    ///
    /// Slowly (`slowly`, all of it that many times as long) for what goes wrong on the way: from one picture to the next almost
    /// nothing moves then, but what a turn of the main thread does wrong is there at once and whole. A flash is a picture
    /// that is another one than both one before it and one after it, while those two are alike; a jump is a step from one
    /// picture to the next many times larger than the steps around it.
    /// At its own speed for what the end does wrong: a timer that comes late, a main thread that is held up. From the
    /// moment on when a movement has to stand, no picture may be another one than the last.
    ///
    /// It looks at strips of the picture 48 points wide, because what flashes may be one slip among many.
    func flicker(_ title: String, times: Int = 3, slowly: Double = 1, over time: Double, for seconds: Double = 0.2, at more: [(Double, @MainActor () -> Void)] = [], before: (@MainActor () -> Void)? = nil, _ act: @escaping @MainActor () -> Void) {
        pace = slowly > 1 ? 1.0 / 120 : 1.0 / 240
        halves = true
        defer { pace = 1.0 / 60; halves = false }
        typealias Find = (much: Float, what: String, at: Double, from: CGFloat)
        var worst: (Find, Take)?, bad = 0, seen = 0, least: Float = 1
        for _ in 0..<times { autoreleasepool {
            before?(); settle()
            FilmPace.slow = slowly
            defer { FilmPace.slow = 1 }
            let take = record(title, time * slowly + seconds, more.map { ($0.0 * slowly, $0.1) }, act), t0 = take.acts[0], stood = take.acts.last! + time * slowly
            seen += take.frames.count
            let f = take.frames.filter { $0.t > t0 - 0.03 }, wide = f.first?.image.width ?? 0, high = f.first?.image.height ?? 0, strip = max(1, Int(48 * CGFloat(wide) / take.area.width)), n = wide / strip
            let g = f.map { x in vDSP.integerToFloatingPoint(Self.grey(x.image, nil, wide, high), floatingPointType: Float.self) }
            guard g.count > 8, n > 0, !g.contains(where: \.isEmpty) else { fault("\(title): too few pictures"); return }
            /// The mean difference of a pixel in each strip, 0 to 255.
            func apart(_ i: Int, _ j: Int) -> [Float] {
                let d = vDSP.absolute(vDSP.subtract(g[i], g[j]))
                var sum = [Float](repeating: 0, count: n), rows = [Float](repeating: 0, count: wide)
                d.withUnsafeBufferPointer { p in for y in 0..<high { vDSP.add(rows, UnsafeBufferPointer(rebasing: p[(y * wide)..<((y + 1) * wide)]), result: &rows) } }
                for c in 0..<n { sum[c] = vDSP.sum(rows[(c * strip)..<((c + 1) * strip)]) / Float(strip * high) }
                return sum
            }
            var most: Find = (0, "", 0, 0)
            // How much is written and drawn there in all: while one thing goes and another comes, it mustn't all be gone.
            let ink = g.map { x -> Float in let paper = Self.middle(x); return vDSP.sum(vDSP.absolute(vDSP.add(-paper, x))) / Float(x.count) }
            if slowly > 1, more.isEmpty, let a = ink.first, let b = ink.last, let low = ink.min(), min(a, b) > 0 {
                least = min(least, low / min(a, b))
            }
            func meet(_ much: Float, _ what: String, _ j: Int, _ c: Int) { if much > most.much { most = (much, what, f[j].t - t0, CGFloat(c * 48)) } }
            if slowly > 1 {
                let near = 4
                var known: [Int: [Float]] = [:]
                func pair(_ i: Int, _ j: Int) -> [Float] { if let k = known[i * 10000 + j] { return k }; let d = apart(i, j); known[i * 10000 + j] = d; return d }
                for j in 1..<(g.count - 1) {
                    // (with a busy Mac there are fewer pictures, and more moves between them)
                    for i in max(0, j - near)..<j { for k in (j + 1)...min(g.count - 1, j + near) where k - i <= near && f[k].t - f[i].t < 0.036 {
                        let a = pair(i, j), b = pair(j, k), whole = pair(i, k)
                        for c in 0..<n { meet(min(a[c], b[c]) - whole[c], "is there, goes and comes back", j, c) }
                    } }
                }
                // A step is held against how fast it changes just before and after, not against the steps themselves: a busy Mac
                // gives fewer pictures, and in a gap more moves.
                let steps = (0..<(g.count - 1)).map { pair($0, $0 + 1) }, lasts = (0..<(g.count - 1)).map { Float(max(0.004, f[$0 + 1].t - f[$0].t)) }
                for j in steps.indices {
                    let around = (max(0, j - 3)...min(steps.count - 1, j + 3)).filter { $0 != j }
                    for c in 0..<n { meet(steps[j][c] - 3 * lasts[j] * (around.map { steps[$0][c] / lasts[$0] }.max() ?? 0), "jumps", j + 1, c) }
                }
            } else {
                for j in g.indices where f[j].t > stood + 0.012 { let d = apart(j, g.count - 1); for c in 0..<n { meet(d[c], "is seen again after it stood", j, c) } }
            }
            if most.much > (slowly > 1 ? Self.flashSlowly : Self.flash) { bad += 1 }
            if worst.map({ most.much > $0.0.much }) ?? true { worst = (most, take) }
        } }
        guard let (w, take) = worst else { return }
        takes.append(take)
        print(String(format: "  %@: %d of %d, the worst %.1f (%@) at %.0f ms, %.0f from the left; %d pictures", title, bad, times, w.much, w.what.isEmpty ? "nothing" : w.what, w.at * 1000, w.from, seen) + (slowly > 1 ? String(format: "; never less than %.0f %% drawn", least * 100) : ""))
        if least < 0.7 { fault(String(format: "nearly all of it goes at once: %.0f %% of what is drawn is left in the middle", least * 100)) }
        if bad > 0 { fault(String(format: "something %@, %d of %d times: at %.0f ms, %.0f points from the left", w.what, bad, times, w.at * 1000, w.from)) }
    }
    private static func middle(_ x: [Float]) -> Float {
        var n = [Int](repeating: 0, count: 256)
        for i in stride(from: 0, to: x.count, by: 7) { n[Int(x[i])] += 1 }
        return Float(n.indices.max { n[$0] < n[$1] } ?? 0)
    }
    /// So much of a strip has to flash (mean difference of a pixel, 0 to 255).
    /// The last thousandth of a movement, a picture late, makes up to 1.6; a face that comes back 6 to 25.
    private static let flash: Float = 2.5
    /// Slowly it still moves a little from one picture to the next: that makes 1 to 3.
    private static let flashSlowly: Float = 5
    /// Pictures half as large: hundreds of them have to be kept.
    private var halves = false
    private static func grey(_ i: CGImage, _ r: CGRect?, _ w: Int, _ h: Int) -> [UInt8] {
        guard w > 0, h > 0, let p = r.map({ i.cropping(to: $0.integral) }) ?? i, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return [] }
        c.interpolationQuality = .low
        c.draw(p, in: CGRect(x: 0, y: 0, width: w, height: h))
        return Array(UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: w * h))
    }
    /// Which part of the picture is another one, 0 to 1.
    private static func differ(_ a: CGImage, _ b: CGImage, _ r: CGRect?) -> Double {
        let x = grey(a, r, 96, 64), y = grey(b, r, 96, 64)
        return x.isEmpty || y.isEmpty ? 0 : Double(zip(x, y).filter { abs(Int($0) - Int($1)) > 5 }.count) / Double(x.count)
    }
    /// The largest difference of any pixel, 0 to 255, between `a` and `b`, a view of the same size, in the same place: as the
    /// window server has them.
    func worst(_ a: NSView, _ b: NSView) -> Int {
        let place = a.frame, own = b.frame, r = down(a.convert(a.bounds, to: nil))
        func picture() -> [UInt8] {
            window.contentView?.layoutSubtreeIfNeeded(); CATransaction.flush(); wait(0.1)
            return Self.shoot(CGWindowID(window.windowNumber), r, of: window.contentView!.bounds.size, small: false).flatMap { $0.dataProvider?.data as Data? }.map(Array.init) ?? []
        }
        let x = picture()
        a.isHidden = true; b.frame = place
        let y = picture()
        a.isHidden = false; b.frame = own
        return x.isEmpty || x.count != y.count ? 255 : zip(x, y).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
    }
    /// Until nothing moves.
    func settle(_ most: Double = 1.5) { wait(0.05); wait(most) { Self.moving(window.contentView?.layer) == 0 } }

    static func moving(_ l: CALayer?) -> Int {
        // the caret blinks by itself
        guard let l, !l.isHidden, !(l.delegate.map { d in ["InsertionIndicator", "Caret"].contains { NSStringFromClass(type(of: d)).contains($0) } } ?? false) else { return 0 }
        return (l.animationKeys()?.count ?? 0) + (l.sublayers ?? []).reduce(0) { $0 + moving($1) }
    }

    private func record(_ title: String, _ seconds: Double, _ more: [(Double, @MainActor () -> Void)], _ act: @escaping @MainActor () -> Void) -> Take {
        let take = Take(title), start = CACurrentMediaTime()
        func now() -> Double { CACurrentMediaTime() - start }
        window.contentView?.layoutSubtreeIfNeeded()
        CATransaction.flush()

        // What the main thread does in one turn of its loop, without what the recorder itself takes
        var turn = now(), own = 0.0, moves = false
        let watch = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.entry, .afterWaiting]).rawValue, true, Int.min) { _, _ in turn = now(); own = 0 }!
        // (right after a change Core Animation still answers with the old movement: not looked at for a moment)
        var due = false, hush = 0.0, look: (() -> Void)?
        let commit = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.beforeWaiting, .exit]).rawValue, true, Int.max) { _, _ in
            let long = now() - turn - own
            if long > 0.002 { take.blocks.append(Block(from: turn, long: long, moving: moves)) }
            // looked at once Core Animation has it: before that nothing of this turn is on screen
            if due, now() > hush { due = false; look?() }
            turn = now(); own = 0
        }!
        CFRunLoopAddObserver(CFRunLoopGetMain(), watch, .commonModes)
        CFRunLoopAddObserver(CFRunLoopGetMain(), commit, .commonModes)

        var known: [ObjectIdentifier: Track] = [:]
        func glance() {
            let t0 = now()
            func meet(_ name: String, _ v: NSView, _ leaves: Bool, _ paper: Bool = false, _ changes: Bool = false) {
                guard known[ObjectIdentifier(v)] == nil else { return }
                let k = Track(name, v, leaves, paper, changes)
                known[ObjectIdentifier(v)] = k
                take.tracks.append(k)
            }
            for th in things { for v in th.find() { meet(th.name, v, th.mayLeave, th.isPaper, th.changes) } }
            for f in many { for (k, v) in f() { meet(k, v, true, false, v is SideHeading) } }   // a heading's buttons come and go
            for k in take.tracks { k.looks.append(see(k.view, at: t0)) }
            let n = Self.moving(window.contentView?.layer)
            moves = n > 0
            if n > 0 { take.moved = (take.moved?.lowerBound ?? t0)...t0 }
            own += now() - t0
        }
        look = { MainActor.assumeIsolated { glance() } }

        // Pictures from one thread, a beat for the main thread from another
        let going = Flag(true), beat = Flag(false), shots = Shots(), beat60 = pace
        let number = CGWindowID(window.windowNumber), size = window.contentView!.bounds.size, area = Self.closer ?? crop ?? NSRect(origin: .zero, size: size), small = area.width > 560 || halves, half = halves
        Thread.detachNewThread {
            Thread.current.qualityOfService = .userInteractive
            var next = CACurrentMediaTime()
            while going.up {
                let t = CACurrentMediaTime()
                if let i = Self.shoot(number, area, of: size, small: small, half: half) { shots.add(Frame(t: (t + CACurrentMediaTime()) / 2 - start, image: i)) }
                next = max(next + beat60, CACurrentMediaTime())
                Thread.sleep(until: Date().addingTimeInterval(next - CACurrentMediaTime()))
            }
            shots.over = true
        }
        Thread.detachNewThread {
            Thread.current.qualityOfService = .userInteractive
            while going.up {
                if !beat.up {
                    beat.up = true
                    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { due = true; beat.up = false }
                    CFRunLoopWakeUp(CFRunLoopGetMain())
                }
                usleep(8333)
            }
        }
        func run(until t: Double) { while now() < t { RunLoop.main.run(until: Date().addingTimeInterval(max(0.001, min(0.02, t - now())))) } }
        run(until: 0.08)
        for (at, what) in [(0.0, act)] + more.sorted(by: { $0.0 < $1.0 }) {
            let from = take.acts.first ?? now()
            run(until: from + at)
            // in a turn of its own, as an event is
            var done = false
            let asked = now()
            take.acts.append(asked)
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) { MainActor.assumeIsolated { what() }; done = true; hush = now() + 0.012 }
            CFRunLoopWakeUp(CFRunLoopGetMain())
            while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
            if take.acts.count == 1 { take.answer = now() - asked }
        }
        run(until: take.acts.last! + seconds)
        going.up = false
        while !shots.over { usleep(500) }
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), watch, .commonModes)
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), commit, .commonModes)
        take.frames = shots.all
        take.area = area
        return take
    }

    // MARK: Looking

    private func down(_ r: NSRect) -> NSRect { NSRect(x: r.minX, y: window.contentView!.bounds.height - r.maxY, width: r.width, height: r.height) }

    /// What is on screen now of `v`: its rectangle in the window, y down, and how strong it is with everything around it.
    private func see(_ v: NSView, at t: Double) -> Seen {
        guard v.window === window, let l = v.layer, let top = window.contentView?.layer, !v.isHiddenOrHasHiddenAncestor else { return Seen(t: t, shown: .zero, model: .zero, alpha: 0, wants: 0) }
        var model = down(v.convert(v.bounds, to: nil))
        // held away from its frame on purpose, it or what it is in (a panel on its way out)
        for x in sequence(first: l, next: { $0 === top ? nil : $0.superlayer }) { for k in x.animationKeys() ?? [] { if let a = x.animation(forKey: k) as? CABasicAnimation, a.isAdditive, !a.isRemovedOnCompletion, a.keyPath == "position.x", let d = a.fromValue as? Double, d == a.toValue as? Double { model.origin.x += d } } }
        guard let p = l.presentation(), let q = top.presentation() else { return Seen(t: t, shown: model, model: model, alpha: 0, wants: 1) }
        var a: Float = 1, m: Float = 1, x: CALayer? = l
        while let c = x, c !== top { a *= c.presentation()?.opacity ?? c.opacity; m *= c.animation(forKey: "luar.begun") == nil ? c.opacity : 1; x = c.superlayer }
        var r = p.convert(p.bounds, to: q)
        if !top.contentsAreFlipped() { r.origin.y = top.bounds.height - r.maxY }
        return Seen(t: t, shown: r, model: model, alpha: CGFloat(a), wants: CGFloat(m), home: v.superview.map(ObjectIdentifier.init), drawn: Self.drawn(l))
    }

    /// How much in it has something drawn: a view that AppKit takes to be out of sight loses that at once.
    private static func drawn(_ l: CALayer) -> Int { l.isHidden ? 0 : (l.contents == nil ? 0 : 1) + (l.sublayers ?? []).reduce(0) { $0 + drawn($1) } }

    /// The window server's own picture of the window, `r` of it (y down). No permission is needed for one's own windows. Off
    /// every screen only the whole window can be asked for.
    private nonisolated static func shoot(_ n: CGWindowID, _ r: CGRect, of all: CGSize, small: Bool, half: Bool = false) -> CGImage? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), let i = unsafeBitCast(f, to: Capture.self)(.null, 8, n, 1 | (small ? 16 : 8))?.takeRetainedValue() else { return nil }
        let k = CGFloat(i.width) / all.width * (half ? 0.5 : 1), w = Int(r.width * k), h = Int(r.height * k)
        guard w > 0, h > 0, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        // the content is the lower part, where the window has a title bar of its own
        c.draw(i, in: CGRect(x: -r.minX * k, y: -(all.height - r.maxY) * k, width: CGFloat(i.width) * (half ? 0.5 : 1), height: CGFloat(i.height) * (half ? 0.5 : 1)))
        return c.makeImage()
    }
    private static func same(_ a: CGImage, _ b: CGImage) -> Bool { a.width == b.width && a.height == b.height && a.dataProvider?.data == b.dataProvider?.data }
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var on: Bool
        init(_ on: Bool) { self.on = on }
        var up: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue } } }
    }
    private final class Shots: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Frame] = [], ended = false
        func add(_ f: Frame) { lock.withLock { list.append(f) } }
        var all: [Frame] { lock.withLock { list } }
        var over: Bool { get { lock.withLock { ended } } set { lock.withLock { ended = newValue } } }
    }

    // MARK: Judging

    private func judge(_ take: Take) {
        func say(_ s: String) { let t = "\(take.title): \(s)"; if !faults.contains(t) { faults.append(t) } }
        guard let act = take.acts.first else { return }
        func ms(_ t: Double) -> Int { Int(((t - act) * 1000).rounded()) }
        for k in take.tracks {
            // The first look at something that has just come is still at how it was before: Core Animation knows its movement
            // only from the next one on. The pictures show its first moment.
            let l = k.looks.enumerated().filter { i, x in x.t < act || x.alpha == 0 || i + 1 == k.looks.count || (i > 0 && k.looks[i - 1].alpha > 0 && k.looks[i - 1].home == x.home) }.map(\.element)
            guard l.count > 3, let first = l.first, let last = l.last else { continue }
            // What leaves goes away from its place in the layout: to where it was last seen
            let gone = k.mayLeave && last.alpha < 0.1 ? l.last { $0.alpha > 0.02 }?.shown : nil
            func away(_ what: String, _ a: Seen) -> CGFloat {
                guard let gone else { return 0 }
                return what == "sideways" ? abs(a.shown.minX - gone.minX) : what == "in width" ? abs(a.shown.width - gone.width) : abs(a.shown.minY - gone.minY)
            }
            // Where it is
            // Turned round or sent elsewhere it keeps the speed of the way it was on for a moment: that is no jump.
            var turned: [String: (by: CGFloat, at: Double)] = [:]
            steps: for (a, b) in zip(l, l.dropFirst()) where a.alpha > 0.1 && b.alpha > 0.1 && a.shown.width > 0 && b.shown.width > 0 {
                let dt = b.t - a.t
                // (nor can what was read around a turn that took long be trusted to the millisecond: that one is named by itself)
                guard dt < 0.04, !take.blocks.contains(where: { $0.long > 0.006 && $0.from < b.t && $0.from + $0.long > a.t - 0.012 }) else { continue }
                for (what, was, now, to) in [("sideways", a.shown.minX, b.shown.minX, b.model.minX), ("up or down", a.shown.minY, b.shown.minY, b.model.minY), ("in width", a.shown.width, b.shown.width, b.model.width)] {
                    let goal = what == "sideways" ? a.model.minX : what == "up or down" ? a.model.minY : a.model.width
                    if abs(to - goal) > 2 { turned[what] = (abs(to - goal), b.t) }
                    let step = abs(now - was), left = max(abs(was - to), away(what, a)), runs = turned[what].map { b.t - $0.at < 0.1 ? $0.by : 0 } ?? 0
                    if runs > 0, step <= max(left, runs) * min(1, 4 * dt / 0.12) + 2 { continue }
                    if k.isPaper { continue }   // `papers` knows its way better
                    // no curve here starts faster than four times its even pace, and nothing is shorter than 120
                    if step > left * min(1, 4 * dt / 0.12) + (a.model == b.model ? 2 : 6) { say("\(k.name) jumps \(Int(step.rounded())) \(what) at \(ms(b.t)) ms"); break steps }
                    if gone == nil, abs(now - to) > left + 4, a.model == b.model { say("\(k.name) goes \(Int((abs(now - to) - left).rounded())) the wrong way \(what) at \(ms(b.t)) ms"); break steps }
                }
            }
            // Whether it still has what it shows
            if !k.changes, let e = l.first(where: { $0.t > act && $0.alpha > 0.3 && $0.shown.minX < window.contentView!.bounds.width && $0.drawn * 2 < (l.first { $0.alpha > 0.3 }?.drawn ?? 0) }) { say("\(k.name) is empty at \(ms(e.t)) ms") }
            // Whether it is there
            let there = first.alpha > 0.9, stays = last.alpha > 0.9
            // (a heading of the list that was sent away and asked for again did go)
            // (nor is a sheet that was left and gone back to within the same take)
            let asked = take.acts.count > 1 && (k.changes && k.view is SideHeading || k.view is SheetBox)
            if there, stays, !asked, let low = l.map(\.alpha).min(), low < 0.7 {
                let gone = l.filter { $0.alpha < 0.7 }
                say("\(k.name) is gone for \(Int((gone.last!.t - gone.first!.t) * 1000) + 8) ms at \(ms(gone[0].t)) ms")
            }
            if there, !stays, !k.mayLeave { say("\(k.name) is gone at the end") }
            var top: CGFloat = 0, low: CGFloat = 1
            for s in l where !asked {
                if !there, stays { if s.alpha < top - 0.15 { say("\(k.name) flashes at \(ms(s.t)) ms"); break }; top = max(top, s.alpha) }
                if there, !stays { if s.alpha > low + 0.15 { say("\(k.name) comes back at \(ms(s.t)) ms"); break }; low = min(low, s.alpha) }
            }
            guard last.alpha > 0.02 else { continue }
            let off = max(abs(last.shown.minX - last.model.minX), abs(last.shown.minY - last.model.minY), abs(last.shown.width - last.model.width))
            if off > 0.1 { say("\(k.name) ends \(String(format: "%.1f", off)) from its place") }
            if abs(last.alpha - last.wants) > 0.02 { say("\(k.name) ends at \(Int(last.alpha * 100))%, not \(Int(last.wants * 100))%") }
            let scale = window.backingScaleFactor, x = last.model.minX * scale, y = last.model.minY * scale
            if abs(x - x.rounded()) > 0.02 || abs(y - y.rounded()) > 0.02 { say("\(k.name) stands between two pixels (\(last.model.minX), \(last.model.minY))") }
        }
        if let act = take.acts.first, let was = take.frames.last(where: { $0.t < act }) { take.first = take.frames.first { $0.t > act && Self.differ($0.image, was.image, nil) > 0.002 }.map { $0.t - act } }
        for k in take.tracks where k.isPaper { papers(take, k, say, ms) }
        // The same thing twice
        for (name, all) in Dictionary(grouping: take.tracks, by: \.name) where all.count > 1 {
            search: for (i, a) in all.enumerated() {
                for b in all[(i + 1)...] {
                    for x in a.looks where x.alpha > 0.6 {
                        guard let y = b.looks.first(where: { abs($0.t - x.t) < 0.0001 }), y.alpha > 0.6, abs(x.shown.minX - y.shown.minX) > 4 || abs(x.shown.minY - y.shown.minY) > 4 else { continue }
                        say("\(name) is there twice at \(ms(x.t)) ms"); break search
                    }
                }
            }
        }
        if let m = take.moved, m.upperBound > take.acts.last! + stands { say("something still moves \(ms(m.upperBound) - ms(take.acts.last!)) ms after") }
        if Self.counts, let b = take.blocks.filter({ b in
            // the turn that answers a click in the middle of a movement may take a display frame; Core Animation carries on meanwhile
            b.moving && b.long > (take.acts.contains { $0 > b.from - 0.002 && $0 < b.from + b.long } ? Self.limit * 2 : Self.limit) + pause
        }).max(by: { $0.long < $1.long }) { say(String(format: "the main thread is busy for %.1f ms while something moves", b.long * 1000)) }
    }
    /// What only a paper that opens and closes can do wrong.
    private func papers(_ take: Take, _ k: Track, _ say: (String) -> Void, _ ms: (Double) -> Int) {
        let act = take.acts[0], all = k.looks.filter { $0.t >= act && $0.alpha > 0.02 && $0.shown.width > 0 }
        // (the first look at something that has just come is still at how it was before)
        let seen = Array(all.drop { $0.t == all.first?.t && k.looks.first?.t != $0.t || $0.t < (k.looks.first?.t ?? 0) + 0.02 && k.looks.first!.t > act && $0.shown == $0.model })
        guard seen.count > 3, let end = seen.last, let start = seen.first else { return }
        func far(_ a: NSRect, _ b: NSRect) -> CGFloat { max(hypot(a.midX - b.midX, a.midY - b.midY), abs(a.width - b.width), abs(a.height - b.height)) }
        func at(_ t: Double) -> Seen? {
            guard let i = seen.firstIndex(where: { $0.t >= t }), i > 0 else { return nil }
            let a = seen[i - 1], b = seen[i], u = CGFloat((t - a.t) / max(0.0001, b.t - a.t))
            func m(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * u }
            var o = a; o.t = t; o.alpha = m(a.alpha, b.alpha)
            o.shown = NSRect(x: m(a.shown.minX, b.shown.minX), y: m(a.shown.minY, b.shown.minY), width: m(a.shown.width, b.shown.width), height: m(a.shown.height, b.shown.height))
            return o
        }
        let whole = far(start.shown, end.shown)
        // From one sixtieth of a second to the next
        if take.acts.count == 1, whole > 40, take.steps.isEmpty {
            let go = seen.last { far($0.shown, start.shown) < 0.5 }?.t ?? start.t
            var t = go, was = start.shown
            while let n = at(t + 1.0 / 60) { take.steps.append(Int((far(n.shown, was) / whole * 100).rounded())); was = n.shown; t += 1.0 / 60 }
            while take.steps.last == 0 { take.steps.removeLast() }
            if whole > 200, let most = take.steps.max(), most > 20 { say("\(k.name) leaps \(most) % of its way from one frame to the next") }
        }
        // Turned round
        // (not a menu: on its short way the spring itself turns within a frame or two)
        let widths = seen.map(\.shown.width)
        for turn in take.acts.dropFirst() where (widths.max() ?? 0) - (widths.min() ?? 0) > 100 {
            let near = zip(seen, seen.dropFirst()).filter { $0.1.t - $0.0.t > 0.002 }
            func speed(_ p: (Seen, Seen)) -> CGFloat { (p.1.shown.width - p.0.shown.width) / CGFloat(p.1.t - p.0.t) }
            guard let i = near.firstIndex(where: { $0.1.t > turn }), i > 0, i + 2 < near.count, let peak = near.map({ abs(speed($0)) }).max(), peak > 500 else { continue }
            for j in max(1, i - 1)...(i + 1) where near[j].1.t - near[j - 1].0.t < 0.03 && abs(speed(near[j]) - speed(near[j - 1])) > peak * 0.8 { say("\(k.name) breaks its speed at \(ms(near[j].0.t)) ms"); break }
        }
        // Solid on its control
        if k.looks.last.map({ $0.alpha < 0.05 }) == true, whole > 200, let bad = seen.first(where: { $0.t > (take.acts.last ?? act) + 0.03 && far($0.shown, end.shown) < whole * 0.04 && $0.alpha > 0.4 }) {
            say("\(k.name) lies on its control at \(Int(bad.alpha * 100)) % at \(ms(bad.t)) ms")
        }
        // In the pictures: whole before it grew, and empty on the way
        guard take.acts.count == 1, let last = take.frames.last, let before = take.frames.last(where: { $0.t < act }) else { return }
        func part(_ r: NSRect) -> CGRect { let q = r.intersection(take.area), s = CGFloat(last.image.width) / take.area.width; return CGRect(x: (q.minX - take.area.minX) * s, y: (q.minY - take.area.minY) * s, width: q.width * s, height: q.height * s) }
        let comes = end.alpha > 0.9 && whole > 40, open = comes ? end : seen.max { $0.shown.width < $1.shown.width }!
        if comes, let i = take.frames.firstIndex(where: { $0.t > act && Self.differ($0.image, before.image, part(end.shown)) > 0.2 && Self.differ($0.image, last.image, part(end.shown)) < 0.03 }),
           take.frames[i...].contains(where: { Self.differ($0.image, last.image, part(end.shown)) > 0.2 }) { say("\(k.name) stands there whole at \(ms(take.frames[i].t)) ms, before it grows") }
        let full = Self.detail(comes ? last.image : before.image, part(open.shown.insetBy(dx: open.shown.width * 0.08, dy: open.shown.height * 0.08)))
        for f in take.frames where f.t > act {
            guard let n = at(f.t), n.alpha > 0.7, n.shown.width > open.shown.width * 0.3 else { continue }
            let d = Self.detail(f.image, part(n.shown.insetBy(dx: n.shown.width * 0.08, dy: n.shown.height * 0.08)))
            if d < full * 0.2 { say("\(k.name) is blank at \(ms(f.t)) ms"); break }
        }
    }
    /// How much is written or drawn there: the mean difference of neighbours, at a size that doesn't depend on the part's.
    private static func detail(_ i: CGImage, _ r: CGRect) -> Double {
        guard r.width > 8, r.height > 8 else { return .infinity }
        let w = 96, h = 64, g = grey(i, r, w, h)
        guard !g.isEmpty else { return .infinity }
        var sum = 0
        for y in 0..<h { for x in 1..<w { sum += abs(Int(g[y * w + x]) - Int(g[y * w + x - 1])) } }
        return Double(sum) / Double(w * h)
    }
    /// Debug code is several times slower: its blocks say nothing.
    static let counts: Bool = { var debug = false; assert({ debug = true; return true }()); return !debug }()

    // MARK: The picture

    fileprivate func strip(_ scene: Scene, dark: Bool) -> CGImage? {
        let gap: CGFloat = 8, title: CGFloat = 34, label: CGFloat = 14, wide: CGFloat = 2200
        struct Row { let take: Take; let frames: [Frame]; let size: CGSize; let per: Int }
        var rows: [Row] = []
        for t in takes {
            guard let act = t.acts.first, !t.frames.isEmpty else { continue }
            let end = max(max(t.moved?.upperBound ?? act, t.acts.last!) + 0.035, act + t.answer + 0.08)
            let before = t.frames.last { $0.t < act }, after = t.frames.filter { $0.t >= act && $0.t <= end }
            // one that shows the same as the one before it says nothing
            let f = ((before.map { [$0] } ?? []) + after).reduce(into: [Frame]()) { out, x in if let l = out.last, Self.same(l.image, x.image) { return }; out.append(x) }
            guard let one = f.first else { continue }
            let w = CGFloat(one.image.width), h = CGFloat(one.image.height), k = min(1, 350 / w), s = CGSize(width: (w * k).rounded(), height: (h * k).rounded())
            rows.append(Row(take: t, frames: f, size: s, per: max(1, Int((wide - gap) / (s.width + gap)))))
        }
        let high = rows.reduce(44) { $0 + title + 8 + CGFloat(($1.frames.count + $1.per - 1) / $1.per) * ($1.size.height + label + gap) } + gap
        guard let c = CGContext(data: nil, width: Int(wide), height: Int(high), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let ink = CGFloat(dark ? 0.92 : 0.1)
        c.setFillColor(CGColor(gray: dark ? 0.13 : 0.86, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: wide, height: high))
        func write(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, bold: Bool = false, bad: Bool = false) {
            let colour = bad ? CGColor(red: 0.85, green: 0.2, blue: 0.1, alpha: 1) : CGColor(gray: ink, alpha: bold ? 1 : 0.75)
            let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular), .init(kCTForegroundColorAttributeName as String): colour]))
            c.textPosition = CGPoint(x: x, y: high - y - size); CTLineDraw(l, c)
        }
        write("\(scene.name)   \(scene.says)", gap, 12, 16, bold: true)
        var y: CGFloat = 44
        for r in rows {
            let act = r.take.acts[0], bad = faults.filter { $0.hasPrefix(r.take.title + ": ") }.map { String($0.dropFirst(r.take.title.count + 2)) }
            write(r.take.title, gap, y + 4, 13, bold: true)
            write(String(format: "answers in %.1f ms, longest block while moving %.1f ms%@", r.take.answer * 1000, r.take.worst * 1000, Self.counts ? "" : " (debug code)"), 420, y + 4, 12)
            if !bad.isEmpty { write(bad.prefix(4).joined(separator: "; "), 900, y + 4, 12, bad: true) }
            y += title - 8
            for (i, f) in r.frames.enumerated() {
                let x = gap + CGFloat(i % r.per) * (r.size.width + gap)
                if i > 0, i % r.per == 0 { y += r.size.height + label + gap }
                c.interpolationQuality = .high
                c.draw(f.image, in: CGRect(x: x, y: high - y - r.size.height, width: r.size.width, height: r.size.height))
                let turned = r.take.acts.dropFirst().contains { $0 <= f.t && f.t - $0 < 0.0167 }
                write(i == 0 ? "before" : "\(Int(((f.t - act) * 1000).rounded()))" + (turned ? "  <<" : ""), x, y + r.size.height + 1, 10, bad: turned)
            }
            y += r.size.height + label + gap + 8
        }
        return c.makeImage()
    }

    // MARK: `--film`

    static func run(_ args: [String]) -> Bool {
        guard let i = args.firstIndex(of: "--film") else { return false }
        go(i + 1 < args.count ? args[i + 1] : "list", args)
    }

    private static func go(_ what: String, _ args: [String]) -> Never {
        func value(_ f: String) -> String? { args.firstIndex(of: f).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        if what == "list" { scenes.forEach { print("\($0.name.padding(toLength: 26, withPad: " ", startingAt: 0)) \($0.says)") }; exit(0) }
        let names = what.split(separator: ",").map(String.init)
        let chosen = (scenes + WindowFilms.loops).filter { s in what == "all" ? !s.name.hasPrefix("_") : names.contains { s.name == $0 || $0.hasSuffix("*") && s.name.hasPrefix($0.dropLast()) } }
        guard Look.paper, !chosen.isEmpty, MainWindowController.isTestInstance, !AppCopy.isInstalled else { print("needs LUAR_LOOK=paper, --debug-control and the name of a scene (--film list)"); exit(2) }
        // One process per scene: none begins with what another one left behind.
        if chosen.count > 1 {
            var bad = 0
            for s in chosen {
                let p = Process()
                p.executableURL = Bundle.main.executableURL
                var rest = Array(args.dropFirst())
                rest[rest.firstIndex(of: "--film")! + 1] = s.name
                p.arguments = rest
                try? p.run(); p.waitUntilExit()
                if p.terminationStatus != 0 { bad += 1 }
            }
            print(bad == 0 ? "films: all \(chosen.count) are clean" : "films: \(bad) of \(chosen.count) have faults")
            exit(bad == 0 ? 0 : 1)
        }
        let dark = !args.contains("--light"), to = value("--to") ?? "docs/screens/window", scene = chosen[0], app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        DT.registerFonts()
        MMotion.movesOffscreen = true
        MOverlayPaint.forceDraw = false
        try? FileManager.default.createDirectory(atPath: to, withIntermediateDirectories: true)
        if let c = value("--crop")?.split(separator: ",").compactMap({ Double($0) }), c.count == 4 { closer = NSRect(x: c[0], y: c[1], width: c[2], height: c[3]) }
        let runs = value("--runs").flatMap(Int.init) ?? 1
        let film: Film, after: () -> Void
        switch scene.stage {
        case .empty(let z):
            let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: z.width, height: z.height), styleMask: .borderless, backing: .buffered, defer: false)
            let root = EmptyRoot(frame: NSRect(origin: .zero, size: z))
            root.wantsLayer = true
            w.contentView = root
            w.orderBack(nil)
            film = Film(window: w, root: root, runs: runs); after = {}
        case .app:
            guard let made = WindowFilms.open() else { print("no window"); exit(1) }
            film = Film(window: made.window, root: made.window.contentView!, runs: runs); after = made.close
        }
        pointer = NSPoint(x: -100, y: -100)
        film.wait(0.4)
        scene.run(film)
        let file = "\(to)/motion-\(scene.name)\(dark ? "" : "-light").png"
        if let s = film.strip(scene, dark: dark), let d = NSBitmapImageRep(cgImage: s).representation(using: .png, properties: [:]) { try? d.write(to: URL(fileURLWithPath: file)) }
        for t in film.takes {
            print(String(format: "%@ | %@: answers in %.1f ms, longest block %.1f ms, moves %.0f ms, %d pictures", scene.name, t.title, t.answer * 1000, t.worst * 1000, (t.moved.map { $0.upperBound - t.acts[0] } ?? 0) * 1000, t.frames.count))
            if let first = t.first { print(String(format: "   the first picture that shows a change: %.0f ms", first * 1000) + (t.steps.isEmpty ? "" : "; percent of the way per frame: " + t.steps.map(String.init).joined(separator: " "))) }
            if args.contains("--say") { for b in t.blocks where b.long > 0.004 { print(String(format: "   %.1f ms at %.0f%@", b.long * 1000, (b.from - t.acts[0]) * 1000, b.moving ? " while moving" : "")) } }
        }
        film.faults.forEach { print("  FAULT \($0)") }
        print("  \(film.faults.isEmpty ? "clean" : "\(film.faults.count) faults"), \(file)")
        after()
        exit(film.faults.isEmpty ? 0 : 1)
    }

    private final class EmptyRoot: NSView, MGrounded {
        var ground: Ground? { .desk }
        override var isFlipped: Bool { true }
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() { layer?.backgroundColor = MOverlayPaint.cg(DT.desk, for: self) }
    }
}
#endif
