import AppKit

/// Test instances (`--debug-control`) must never hold the person's keyboard. Twice a simulated click left
/// one active, so as a backstop: whenever a test instance becomes the active app, hand activation straight
/// back to the app that was in front, hide the test window, and log what was happening. The debug socket's
/// simulated mouse events no longer go through NSWindow.sendEvent while inactive (that was the cause).
@MainActor
enum FocusGuard {
    private static var lastOther: NSRunningApplication?
    private static var installed = false

    static func installIfTestInstance() {
        guard MainWindowController.isTestInstance, !installed else { return }
        installed = true
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid(), !isTestBuild(front) { lastOther = front }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != getpid(), !isTestBuild(app) else { return }
            MainActor.assumeIsolated { lastOther = app }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { giveBack() }
        }
    }

    /// Another test instance (a `swift build` binary, no .app bundle): never hand focus to it, or two test
    /// instances bounce activation between themselves (419 times in one run).
    nonisolated private static func isTestBuild(_ app: NSRunningApplication) -> Bool {
        app.bundleURL?.pathExtension != "app" || app.executableURL?.path.contains("/.build/") == true
    }

    private static func giveBack() {
        let event = NSApp.currentEvent.map { "\($0.type.rawValue)" } ?? "none"
        let line = "\(Date()) test instance became active (event \(event)); handed back to \(lastOther?.localizedName ?? "nothing")\n"
            + Thread.callStackSymbols.prefix(24).joined(separator: "\n") + "\n\n"
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mochi-focus-guard.log")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
        // Hide too: a test window someone clicked on would otherwise keep bouncing focus and look broken
        // (466 bounces in one test run). Hidden windows still render for the debug socket.
        NSApp.hide(nil)
        if let app = lastOther, !app.isTerminated { app.activate(options: []) }
    }
}
