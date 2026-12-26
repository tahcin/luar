import Foundation
import os

/// Signpost points on the hot paths (keyDown → pty write, select → attach, launch milestones), read by
/// Instruments ("Points of Interest") and by `Luar --bench` (Bench.swift).
///
/// Cost in normal use: one `OSSignposter.emitEvent`, which is a cheap no-op unless a trace is
/// recording. Timestamps are only kept inside a `--bench-child` process (`recording`).
enum BenchProbe {
    static let signposter = OSSignposter(subsystem: "mochi.perf", category: .pointsOfInterest)
    /// Set once, before any thread starts, by `Bench.run` in a bench child.
    nonisolated(unsafe) static var recording = false

    private static let lock = NSLock()
    nonisolated(unsafe) private static var marks: [(name: String, t: UInt64)] = []

    /// Monotonic nanoseconds, the same clock in every process (CLOCK_UPTIME_RAW).
    @inline(__always) static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// A named point in time. Any thread.
    @inline(__always) static func mark(_ name: StaticString) {
        signposter.emitEvent(name)
        if recording { record(name.description) }
    }

    private static func record(_ name: String) {
        let t = now()
        lock.lock(); marks.append((name, t)); lock.unlock()
    }

    /// Every mark so far (bench child only).
    static func all() -> [(name: String, t: UInt64)] {
        lock.lock(); defer { lock.unlock() }
        return marks
    }

    /// First time `name` was marked at or after `t` (and before `before`).
    static func first(_ name: String, after t: UInt64, before: UInt64 = .max) -> UInt64? {
        lock.lock(); defer { lock.unlock() }
        return marks.first { $0.name == name && $0.t >= t && $0.t < before }?.t
    }

    static func clear() { lock.lock(); marks.removeAll(keepingCapacity: true); lock.unlock() }

    /// Instructions the calling thread has retired. Bench: unlike a wall time or a CPU time, it says the same on a
    /// busy Mac as on a quiet one (±3%), so it is what to compare before and after a change. 0 if unavailable.
    static func threadInstructions() -> UInt64 {
        guard let selfCounts else { return 0 }
        var c: (instructions: UInt64, cycles: UInt64) = (0, 0)
        return selfCounts(1, &c, MemoryLayout.size(ofValue: c)) == 0 ? c.instructions : 0
    }
    /// libsystem's thread_selfcounts(THSC_CPI, …), which has no public header.
    private static let selfCounts: (@convention(c) (Int32, UnsafeMutableRawPointer, Int) -> Int32)? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "thread_selfcounts").map { unsafeBitCast($0, to: (@convention(c) (Int32, UnsafeMutableRawPointer, Int) -> Int32).self) }
}
