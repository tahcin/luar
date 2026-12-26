import Foundation
import os
import SwiftTerm

/// Where a terminal's bytes come from and go to (M6, docs/M6-design.md): a pty Mochi forked itself
/// (`LocalPtyChannel`, SwiftTerm's LocalProcess) or a session that lives in mochi-ptyd and outlives Mochi
/// (`HelperPtyChannel`, PtydClient.swift). MochiTerminalView feeds SwiftTerm from either the same way.
/// Thread-safe.
protocol PtyChannel: AnyObject, Sendable {
    /// The pty's first process (the login shell), 0 before it exists.
    var shellPid: pid_t { get }
    /// A pty master Mochi may write to and ask termios about (its own, or its copy of the helper's); -1
    /// when there is none. Never read from it: output arrives through the sink.
    var masterFd: Int32 { get }
    var running: Bool { get }
    /// The mochi-ptyd session id, nil for a local pty.
    var helperSessionId: String? { get }
    func send(_ bytes: ArraySlice<UInt8>)
    /// TIOCSWINSZ when the size differs from the pty's. True when it changed.
    @discardableResult func setWindowSize(_ ws: winsize) -> Bool
    /// The pty's size as the kernel has it.
    func windowSize() -> winsize?
    /// The user closed the tab (or Mochi discards its own spare shell): end the process tree. Never called
    /// to save memory or on quit (spec 9b.5).
    func terminate()
}

/// Receives a channel's output and lifecycle.
protocol PtyChannelSink: AnyObject {
    /// The channel's read thread. Must parse synchronously (the bytes may be reused after it returns).
    func ptyOutput(_ bytes: ArraySlice<UInt8>)
    /// Main thread. nil: killed by a signal, or the session vanished.
    @MainActor func ptyExited(_ code: Int32?)
    /// Main thread. A helper session's ring replay has been fed (attach only).
    @MainActor func ptyReplayDone(bytes: Int)
}

/// A pty forked by Mochi through SwiftTerm's LocalProcess: what every session was before M6, and the
/// fallback when the helper is off or can't be reached. Ends with Mochi.
final class LocalPtyChannel: PtyChannel, LocalProcessDelegate, @unchecked Sendable {
    private var process: LocalProcess!
    private weak var sink: PtyChannelSink?
    /// What LocalProcess asks for at start (`getWindowSize`, any thread).
    private let initialSize: OSAllocatedUnfairLock<winsize>

    init(sink: PtyChannelSink, size: winsize) {
        self.sink = sink
        initialSize = OSAllocatedUnfairLock(initialState: size)
        // Direct delivery: output is parsed on LocalProcess's IO thread (as LocalProcessTerminalView did);
        // lifecycle callbacks on main.
        process = LocalProcess(delegate: self, dispatchQueue: .main, directDelivery: true)
    }

    /// Forks. Safe off main (LocalProcess keeps its state behind locks).
    func start(_ spawn: PtyHost.Spawn) {
        process.startProcess(executable: spawn.executable, args: spawn.args, environment: spawn.environment,
                             execName: spawn.execName, currentDirectory: spawn.cwd)
    }

    var shellPid: pid_t { process.shellPid }
    var masterFd: Int32 { process.childfd }
    var running: Bool { process.running }
    var helperSessionId: String? { nil }

    func send(_ bytes: ArraySlice<UInt8>) { process.send(data: bytes) }

    func setWindowSize(_ ws: winsize) -> Bool {
        initialSize.withLock { $0 = ws }
        if let have = windowSize(), have.ws_col == ws.ws_col, have.ws_row == ws.ws_row,
           have.ws_xpixel == ws.ws_xpixel, have.ws_ypixel == ws.ws_ypixel { return false }
        var size = ws
        return process.updateWindowSize(&size)
    }

    func windowSize() -> winsize? {
        let fd = masterFd
        guard fd >= 0 else { return nil }
        var ws = winsize()
        return ioctl(fd, TIOCGWINSZ, &ws) == 0 ? ws : nil
    }

    func terminate() {
        let pid = shellPid
        if pid > 0 { PtyHost.terminate(shellPid: pid) } else { process.terminate() }
    }

    // MARK: LocalProcessDelegate

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        Self.onMain { [weak self] in self?.sink?.ptyExited(exitCode) }
    }

    func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        dataReceived(slice: Array("\r\nProcess launch failed: \(error)\r\n".utf8)[...])
        Self.onMain { [weak self] in self?.sink?.ptyExited(nil) }
    }

    func dataReceived(slice: ArraySlice<UInt8>) { sink?.ptyOutput(slice) }

    func getWindowSize() -> winsize { initialSize.withLock { $0 } }

    static func onMain(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated { body() } } else { DispatchQueue.main.async { MainActor.assumeIsolated { body() } } }
    }
}
