import AppKit

/// One running copy for each folder of its own files. Two would take each other's sessions: the helper gives a session to
/// whoever asks last, the tab that lost it looks ended in the other window, and both write tabs.json. macOS does start a
/// second copy when it lies somewhere else, on a disk image or in Downloads.
///
/// A lock on a file BESIDE the folder: the move from Mochi puts the finished folder in its place and would take a file in it
/// along. The system frees it when the process is gone, however that ended.
enum OneCopy {
    nonisolated(unsafe) private static var fd: Int32 = -1
    /// This copy may write the list of sessions. A test copy with a folder of its own always may.
    nonisolated(unsafe) private(set) static var isMine = true

    /// A check answers the question without showing it: "show" or "quit". It also makes a test copy take part.
    private static let rehearsed = ProcessInfo.processInfo.environment["MOCHI_ONE_COPY"]

    /// `<Application Support>/<folder>.lock`. Worked out without `Paths.support`, which would create the folder.
    private static var file: String {
        if let d = ProcessInfo.processInfo.environment["MOCHI_SUPPORT_DIR"], !d.isEmpty { return d + ".lock" }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(AppIdentity.current.folder + ".lock").path
    }

    /// The first thing at launch, before anything of the app's own is read or moved. Doesn't come back when another copy
    /// goes on instead.
    @MainActor static func orLeave() {
        guard AppCopy.current != .test || rehearsed != nil else { return }
        isMine = false
        // One that is quitting just now (an update, a restart) gets a moment.
        let mine = claim(patience: 2)
        guard !mine || older() != nil else { isMine = true; return }
        // Seen by its number in the file, or, from before there was a lock, by its name.
        guard let other = mine ? older() : holder() else {
            // Somebody holds it who can't be shown: better none than two.
            NSLog("\(AppName.shown): another copy holds \(file)")
            exit(1)
        }
        if quitsOther(other) {
            other.terminate()       // as ⌘Q does: it can still ask. Its sessions go on in the helper.
            let end = Date().addingTimeInterval(120)
            while Date() < end, !other.isTerminated { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            if other.isTerminated, mine || claim(patience: 5) { isMine = true; return }
        }
        show(other)
        exit(0)
    }

    private static func holder() -> NSRunningApplication? {
        guard let t = try? String(contentsOfFile: file, encoding: .utf8), let p = pid_t(t.trimmingCharacters(in: .whitespacesAndNewlines)), p > 1, p != getpid() else { return nil }
        return NSRunningApplication(processIdentifier: p).flatMap { $0.isTerminated ? nil : $0 }
    }
    /// A copy of the app from before there was a lock.
    private static func older() -> NSRunningApplication? {
        guard AppCopy.current != .test, !AppIdentity.isRehearsal, ProcessInfo.processInfo.environment["MOCHI_SUPPORT_DIR"] == nil, let id = Bundle.main.bundleIdentifier else { return nil }
        // Not one that has only just begun, perhaps in the same moment: it waits for the lock, and is no older copy.
        let mine = PtyHost.processInfo(getpid())?.startTime ?? 0
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            $0.processIdentifier != getpid() && !$0.isTerminated && $0.isFinishedLaunching && (PtyHost.processInfo($0.processIdentifier)?.startTime ?? .infinity) < mine
        }
    }

    /// The same app started twice just comes to the front. Another file of it (an update from a disk image) is asked about.
    @MainActor private static func quitsOther(_ other: NSRunningApplication) -> Bool {
        if let rehearsed { return rehearsed == "quit" }
        guard let there = other.bundleURL, there.resolvingSymlinksInPath() != Bundle.main.bundleURL.resolvingSymlinksInPath() else { return false }
        func version(_ u: URL) -> String { Bundle(url: u)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }
        let a = version(there), b = version(Bundle.main.bundleURL)
        NSApplication.shared.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let q = NSAlert()
        q.messageText = "\(AppName.shown) is open already"
        q.informativeText = "The open one is in \((there.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)" + (a == b ? "" : ", version \(a). This one is version \(b)")
            + ". Only one can be open, because both would show the same sessions. Sessions kept by \(AppName.shown)’s helper go on when you change over."
        q.addButton(withTitle: "Show the Open One")
        q.addButton(withTitle: "Quit It and Go On Here")
        return q.runModal() == .alertSecondButtonReturn
    }
    private static func show(_ other: NSRunningApplication) {
        guard rehearsed == nil else { return }
        guard let u = other.bundleURL, u.pathExtension == "app" else { other.activate(); return }
        // As a click in the Dock does: its window opens too.
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: u, configuration: NSWorkspace.OpenConfiguration()) { _, _ in done.signal() }
        _ = done.wait(timeout: .now() + 3)
    }

    /// Held until the process is gone. The helper and the shells don't inherit it.
    private static func claim(patience: Double) -> Bool {
        let f = open(file, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard f >= 0 else { return true }       // a disk that can't be written: nothing to protect there
        let end = Date().addingTimeInterval(patience)
        while flock(f, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else { close(f); return true }      // a disk without locks
            guard Date() < end else { close(f); return false }
            usleep(100_000)
        }
        let me = Array("\(getpid())\n".utf8)
        ftruncate(f, 0); pwrite(f, me, me.count, 0)
        fd = f
        return true
    }
}
