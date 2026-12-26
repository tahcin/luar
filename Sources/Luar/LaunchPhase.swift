import AppKit
import Metal
import MachO

/// Launch ordering (spec 9b.1: cold launch to a usable window under 300 ms). The app delegate does only
/// what the first window frame needs, then hands the rest to `afterFirstFrame`: one task per run-loop
/// turn, each after Core Animation's commit, so the window is on screen first and no single turn after
/// it holds the main thread for long. Slow, non-visual work (indexing, usage, token scans) goes
/// through `later`, a couple of seconds on, so it never competes with the first interactions.
@MainActor
enum LaunchPhase {
    private static var queue: [(name: StaticString, run: @MainActor () -> Void)] = []
    private static var observer: CFRunLoopObserver?
    /// True once the deferred queue has drained (the launch's main-thread work is done).
    private(set) static var settled = false
    private static var whenSettled: [@MainActor () -> Void] = []

    /// Runs `task` in its own run-loop turn after the next commit, in the order added.
    /// `first` puts it ahead of everything already queued.
    static func afterFirstFrame(_ name: StaticString, first: Bool = false, _ task: @escaping @MainActor () -> Void) {
        if first { queue.insert((name, task), at: 0) } else { queue.append((name, task)) }
        settled = false
        arm()
    }

    /// Runs on the main thread `delay` seconds from now. For work nobody waits for at launch.
    static func later(_ delay: TimeInterval, _ task: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, qos: .utility) { MainActor.assumeIsolated { task() } }
    }

    /// Runs once the deferred queue has drained (now, if it already has).
    static func onSettled(_ task: @escaping @MainActor () -> Void) {
        if settled && queue.isEmpty { task(); return }
        if queue.isEmpty && observer == nil {
            // Nothing queued yet (a caller ahead of the launch code, or a mode that never queues any):
            // look again next turn, once this turn's launch code has queued its work.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if queue.isEmpty && observer == nil { task() } else { whenSettled.append(task) }
                }
            }
            return
        }
        whenSettled.append(task)
    }

    /// A beforeWaiting observer ordered after CA's commit (2,000,000): when it fires, this turn's frame
    /// has been handed off. It then queues exactly one task for the next turn.
    private static func arm() {
        guard observer == nil else { return }
        let obs = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, Int(Int32.max)) { _, _ in
            MainActor.assumeIsolated { step() }
        }
        observer = obs
        CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
    }

    private static var stepQueued = false
    /// The turn right after the first frame is left alone: AppKit finishes showing the window there
    /// (key window, activation, input context), and a task on top of that would make it a long one.
    private static var breather = true

    private static func step() {
        guard !stepQueued else { return }
        if breather {
            breather = false
            CFRunLoopWakeUp(CFRunLoopGetMain())
            return
        }
        guard !queue.isEmpty else {
            if let obs = observer { CFRunLoopObserverInvalidate(obs); observer = nil }
            settled = true
            let done = whenSettled
            whenSettled = []
            done.forEach { $0() }
            return
        }
        stepQueued = true
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated {
                stepQueued = false
                guard !queue.isEmpty else { return }
                let task = queue.removeFirst()
                BenchProbe.mark(task.name)
                task.run()
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}

/// When the user last did something in Mochi (key, click, scroll), for one-time warm-ups that
/// must run on the main thread but never on top of input (spec 9b.6). Mochi's own input only: typing in
/// another app doesn't hold Mochi's warm-ups back (a stall here can't delay it), which the system-wide
/// `CGEventSource` idle time did, so on a busy Mac they used to land after the first ⌘K. Main thread.
@MainActor
enum InputActivity {
    private(set) static var lastAt: CFTimeInterval = 0
    private static var monitor: Any?

    static func note() { lastAt = CACurrentMediaTime() }

    /// No input for `seconds`.
    static func quiet(_ seconds: TimeInterval) -> Bool { CACurrentMediaTime() - lastAt >= seconds }

    /// A local monitor (it sees events, never consumes them). Key presses into a terminal are also
    /// noted by MochiTerminalView (events sent straight to a window skip the monitor).
    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { event in
            MainActor.assumeIsolated { note() }
            return event
        }
    }
}

/// Brings Metal up on a background thread while AppKit starts, so the first terminal attach doesn't pay
/// for it on the main thread: `MTLCreateSystemDefaultDevice()` (~100–200 ms cold), SwiftTerm's shader
/// library (compiled from source at runtime: ~1.5 s the first time a given SwiftTerm ships, ~2 ms from
/// Metal's shader cache after that) and its six render pipelines (~230 ms cold). Metal caches all three
/// (device singleton, compiled library and pipeline state by content), so SwiftTerm's own calls on the
/// main thread then come back from the cache.
///
/// Command Line Tools has no `metal` compiler, so a prebuilt .metallib can't be shipped; and SwiftTerm's
/// shader string is internal. The warm-up reads that same string out of our own binary (it is linked in
/// as a NUL-terminated literal) so the cache key matches exactly; if it isn't found, only the device
/// is warmed. Only run when a terminal is about to be shown: once Metal is up, its driver keeps a
/// memory-pool timer that wakes the process every few seconds (spec 6a, see Store.snapshot).
enum MetalWarmup {
    nonisolated(unsafe) private static var started = false
    nonisolated(unsafe) private static var done = false
    private static let lock = NSLock()

    /// The warm-up has finished (or there was nothing to warm). Until then a terminal that attaches can
    /// draw with CoreGraphics and switch to Metal on `.mochiMetalWarm` instead of compiling on the main
    /// thread (on a cold shader cache that compile is ~1.5 s).
    static var isReady: Bool { lock.lock(); defer { lock.unlock() }; return done }

    private static func finish() {
        lock.lock(); done = true; lock.unlock()
        DispatchQueue.main.async { NotificationCenter.default.post(name: .mochiMetalWarm, object: nil) }
    }

    static func start() {
        lock.lock(); defer { lock.unlock() }
        guard !started else { return }
        started = true
        Thread.detachNewThread {
            Thread.current.qualityOfService = .userInitiated
            Thread.current.name = "mochi.metal.warmup"
            BenchProbe.mark("metal.warm.begin")
            defer { finish() }
            guard let device = MTLCreateSystemDefaultDevice() else { return }
            BenchProbe.mark("metal.warm.device")
            guard let source = swiftTermShaderSource(),
                  let library = try? device.makeLibrary(source: source, options: nil) else { return }
            BenchProbe.mark("metal.warm.library")
            // SwiftTerm's pipelines (MetalTerminalRenderer.makeTextPipeline / makeColorPipeline), same
            // descriptors, on the default surface format.
            let text: [(String, String)] = [("terminal_text_vertex", "terminal_text_fragment"),
                                            ("terminal_text_vertex", "terminal_text_fragment_gray"),
                                            ("terminal_cell_text_vertex", "terminal_text_fragment"),
                                            ("terminal_cell_text_vertex", "terminal_text_fragment_gray")]
            let color: [(String, String)] = [("terminal_color_vertex", "terminal_color_fragment"),
                                             ("terminal_cell_color_vertex", "terminal_color_fragment")]
            for (pairs, premultiplied) in [(text, true), (color, false)] {
                for (v, f) in pairs {
                    guard let vertex = library.makeFunction(name: v), let fragment = library.makeFunction(name: f) else { continue }
                    let d = MTLRenderPipelineDescriptor()
                    d.vertexFunction = vertex
                    d.fragmentFunction = fragment
                    let a = d.colorAttachments[0]!
                    a.pixelFormat = .bgra8Unorm
                    a.isBlendingEnabled = true
                    a.rgbBlendOperation = .add
                    a.alphaBlendOperation = .add
                    a.sourceRGBBlendFactor = premultiplied ? .one : .sourceAlpha
                    a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    a.sourceAlphaBlendFactor = .one
                    a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                    _ = try? device.makeRenderPipelineState(descriptor: d)
                }
            }
            BenchProbe.mark("metal.warm.end")
        }
    }

    /// SwiftTerm's `swiftTermMetalShaderSource`, found in our own __TEXT segment by its first line and
    /// one of its function names.
    static func swiftTermShaderSource() -> String? {
        var size: UInt = 0
        let mh = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
        guard let seg = getsegmentdata(mh, "__TEXT", &size), size > 0 else { return nil }
        let base = UnsafeRawPointer(seg)
        let needle = Array("#include <metal_stdlib>\nusing namespace metal;\n".utf8)
        var from = 0
        while from < Int(size) {
            guard let hit = needle.withUnsafeBytes({ memmem(base + from, Int(size) - from, $0.baseAddress, needle.count) }) else { return nil }
            let start = UnsafeRawPointer(hit)
            let offset = start - base
            let length = strnlen(start.assumingMemoryBound(to: CChar.self), Int(size) - offset)
            let text = String(decoding: UnsafeRawBufferPointer(start: start, count: length), as: UTF8.self)
            if text.contains("terminal_cell_text_vertex") && text.contains("terminal_color_fragment") { return text }
            from = offset + needle.count
        }
        return nil
    }
}

/// Frameworks the first window frame loads on the main thread, loaded on a background thread first so
/// the main thread's own load is a lookup.
enum LaunchWarmup {
    /// The focused terminal's input context activates in the launch's first turn and loads TextInputUI
    /// (its insertion-point UI) there (r4 profile: ~2–3 ms of dlopen inside the first frame's turn).
    /// SheetPrewarm used to do this 0.5 s after the window opened, too late for launch.
    static func textInputUI() {
        Thread.detachNewThread {
            Thread.current.qualityOfService = .userInitiated
            _ = dlopen("/System/Library/PrivateFrameworks/TextInputUI.framework/TextInputUI", RTLD_LAZY | RTLD_GLOBAL)
        }
    }
}

extension Notification.Name {
    /// MetalWarmup finished: Metal's device, SwiftTerm's shader library and pipelines are cached.
    static let mochiMetalWarm = Notification.Name("mochiMetalWarm")
}
