import Foundation
import CoreServices

/// Watches one directory for changes to its contents and calls back on the main queue.
///
/// - While the directory exists: an FSEventStream with per-file events (so in-place writes count,
///   not just entries being added or removed). The stream's latency coalesces bursts, so the
///   callback fires at most `1 / latency` times a second (4/s by default, spec 6a).
/// - While it doesn't exist yet: a kqueue (DispatchSource) watch on the nearest existing ancestor,
///   which only fires when that ancestor's entries change. It walks down as path components appear,
///   then switches to the FSEventStream. If the directory is later removed, it goes back to waiting.
///
/// No timers and no polling: zero CPU while nothing changes.
final class FSWatch {
    /// Changed file paths inside the directory (absolute, symlinks resolved as FSEvents reports them),
    /// or `nil` when the caller should rescan everything (the directory appeared, was recreated, or
    /// the kernel dropped events).
    typealias Handler = (_ changed: Set<String>?) -> Void

    let directory: URL
    private let latency: CFTimeInterval
    private let handler: Handler
    private var stream: FSEventStreamRef?
    private var waiter: DispatchSourceFileSystemObject?
    private var stopped = false
    /// The directory path as FSEvents will report it (realpath, e.g. /private/tmp for /tmp).
    private var resolvedPath = ""

    init(directory: URL, latency: TimeInterval = 0.25, onChange: @escaping Handler) {
        self.directory = directory.standardizedFileURL
        self.latency = latency
        self.handler = onChange
        DispatchQueue.main.async { [weak self] in self?.arm(initial: true) }
    }

    deinit { teardown() }

    func stop() {
        stopped = true
        teardown()
    }

    var isWatchingTarget: Bool { stream != nil }

    // MARK: arming

    private func arm(initial: Bool) {
        guard !stopped else { return }
        teardown()
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue {
            startStream()
            // Something may have been written between "doesn't exist" and the stream starting.
            if !initial { handler(nil) }
        } else {
            waitForDirectory()
        }
    }

    /// FSEvents work (create, start, stop, callbacks) runs here: FSEventStreamStart is a blocking
    /// round trip to fseventsd that showed up in main-thread turns right after the first frame.
    /// Only `deliver` (path filtering) and the handler run on main.
    private static let fsQueue = DispatchQueue(label: "mochi.fswatch", qos: .utility)

    /// The stream's context: a weak reference, retained by the stream itself, so a callback already
    /// queued when the watch goes away finds nil instead of a freed object.
    private final class WeakRef { weak var watch: FSWatch?; init(_ w: FSWatch) { watch = w } }

    private func teardown() {
        if let s = stream {
            stream = nil
            let box = StreamBox(s)
            Self.fsQueue.async {
                FSEventStreamStop(box.s)
                FSEventStreamInvalidate(box.s)
                FSEventStreamRelease(box.s)
            }
        }
        streamGeneration &+= 1
        waiter?.cancel()
        waiter = nil
    }

    private struct StreamBox: @unchecked Sendable { let s: FSEventStreamRef; init(_ s: FSEventStreamRef) { self.s = s } }
    /// Bumped by every teardown, so a stream that finishes starting after its watch was re-armed or
    /// stopped is thrown away.
    private var streamGeneration = 0

    private func startStream() {
        resolvedPath = (directory.path as NSString).resolvingSymlinksInPath
        let generation = streamGeneration
        let path = directory.path
        let latency = self.latency
        let ref = Unmanaged.passRetained(WeakRef(self)).toOpaque()
        let refBox = UnsafeBox(ref)
        Self.fsQueue.async { [weak self] in
            var ctx = FSEventStreamContext(version: 0, info: refBox.p, retain: nil,
                                           release: { info in if let info { Unmanaged<AnyObject>.fromOpaque(info).release() } },
                                           copyDescription: nil)
            let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
                               | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagUseCFTypes)
            let callback: FSEventStreamCallback = { _, info, count, paths, eventFlags, _ in
                guard let info else { return }
                let ref = Unmanaged<WeakRef>.fromOpaque(info).takeUnretainedValue()
                let array = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
                var flagsList: [FSEventStreamEventFlags] = []
                flagsList.reserveCapacity(count)
                for i in 0..<count { flagsList.append(eventFlags[i]) }
                DispatchQueue.main.async { ref.watch?.deliver(paths: array, flags: flagsList) }
            }
            var started: StreamBox?
            if let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &ctx, [path] as CFArray,
                                           FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) {
                FSEventStreamSetDispatchQueue(s, Self.fsQueue)
                if FSEventStreamStart(s) { started = StreamBox(s) } else {
                    FSEventStreamInvalidate(s)
                    FSEventStreamRelease(s)
                }
            } else {
                Unmanaged<WeakRef>.fromOpaque(refBox.p).release()
            }
            DispatchQueue.main.async {
                guard let self, !self.stopped, self.streamGeneration == generation else {
                    if let b = started {
                        Self.fsQueue.async { FSEventStreamStop(b.s); FSEventStreamInvalidate(b.s); FSEventStreamRelease(b.s) }
                    }
                    return
                }
                if let b = started { self.stream = b.s } else { self.waitForDirectory() }
            }
        }
    }

    private struct UnsafeBox: @unchecked Sendable { let p: UnsafeMutableRawPointer; init(_ p: UnsafeMutableRawPointer) { self.p = p } }

    private func deliver(paths: [String], flags: [FSEventStreamEventFlags]) {
        guard !stopped else { return }
        var changed = Set<String>()
        var rescan = false
        for (i, path) in paths.enumerated() {
            let f = i < flags.count ? Int(flags[i]) : 0
            if f & kFSEventStreamEventFlagRootChanged != 0 {
                // The directory itself (or an ancestor) was moved or deleted.
                arm(initial: true)
                handler(nil)
                return
            }
            if f & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                    | kFSEventStreamEventFlagKernelDropped) != 0 {
                rescan = true
            }
            if path == resolvedPath || path == directory.path { continue }
            changed.insert(path)
        }
        if rescan { handler(nil) } else if !changed.isEmpty { handler(changed) }
    }

    /// Watch the nearest existing ancestor for new entries; re-arm when one appears.
    private func waitForDirectory() {
        var ancestor = directory.deletingLastPathComponent()
        while ancestor.path != "/" && !FileManager.default.fileExists(atPath: ancestor.path) {
            ancestor = ancestor.deletingLastPathComponent()
        }
        let fd = open(ancestor.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                            queue: .main)
        src.setEventHandler { [weak self] in self?.arm(initial: false) }
        src.setCancelHandler { close(fd) }
        waiter = src
        src.resume()
    }
}
