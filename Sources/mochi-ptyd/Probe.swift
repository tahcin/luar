import Darwin
import Foundation
import PtydProto

/// What the helper sees of macOS privacy (TCC), for Mochi's access card (docs/M6-design.md "TCC").
enum Probe {
    /// Same probes as Mochi's FullDiskAccess: EPERM on a protected path means no grant.
    static func fullDiskAccess() -> String {
        let home = NSHomeDirectory()
        let probes: [(String, Bool)] = [
            ("\(home)/Library/Application Support/com.apple.TCC/TCC.db", false),
            ("\(home)/Library/Safari", true),
            ("\(home)/Library/Mail", true),
            ("\(home)/Library/Messages", true),
        ]
        var denied = false
        for (path, isDir) in probes {
            if isDir {
                if let d = opendir(path) {
                    errno = 0
                    let entry = readdir(d)
                    let err = errno
                    closedir(d)
                    if entry == nil && err == EPERM { denied = true; continue }
                    return "granted"
                }
                if errno == EPERM { denied = true }
            } else {
                let fd = open(path, O_RDONLY)
                if fd >= 0 { close(fd); return "granted" }
                if errno == EPERM { denied = true }
            }
        }
        return denied ? "missing" : "unknown"
    }

    /// Whether macOS lets the sessions we start read a folder. Can hang on a dead volume: never on the
    /// server queue.
    static func folder(_ path: String) -> String {
        FolderProbe.read(path, blockedList: isTest ? ProcessInfo.processInfo.environment["MOCHI_PTYD_TEST_BLOCKED"] : nil).rawValue
    }

    /// Test overrides (MOCHI_PTYD_TEST_*) are ignored by the app's own helper, whatever its environment.
    static var isTest = false

    /// MOCHI_PTYD_TEST_FORK_DELAY_MS: how long a forked child stays a copy of the helper.
    static let testForkDelay = isTest ? (ProcessInfo.processInfo.environment["MOCHI_PTYD_TEST_FORK_DELAY_MS"].flatMap(UInt32.init) ?? 0) * 1000 : 0

    /// MOCHI_PTYD_TEST_STALL: a file of "<op> <seconds>" lines, read at each request. The whole helper stands
    /// still that long before it handles one ("hello" too), as on a Mac that is swapping.
    static func stall(_ op: String) {
        guard isTest, let file = ProcessInfo.processInfo.environment["MOCHI_PTYD_TEST_STALL"],
              let text = try? String(contentsOfFile: file, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            let w = line.split(separator: " ")
            if w.count == 2, w[0] == op, let s = Double(w[1]) { usleep(UInt32(s * 1_000_000)) }
        }
    }

    /// MOCHI_PTYD_TEST_REAP_MISSES: how many times waitpid comes up empty for each ended session (the race
    /// Session.collectExit is about, which macOS only produces now and then).
    static let testReapMisses = isTest ? ProcessInfo.processInfo.environment["MOCHI_PTYD_TEST_REAP_MISSES"].flatMap(Int.init) ?? 0 : 0

    /// The login session `hello` reports. MOCHI_PTYD_TEST_SESSION: a made-up id, or "none" to leave it out
    /// (what a build 1 helper does).
    static var loginSession: UInt32? {
        if isTest, let v = ProcessInfo.processInfo.environment["MOCHI_PTYD_TEST_SESSION"] { return UInt32(v) }
        return LoginSession.current
    }

    /// The process macOS asks about for us (and for every shell we start): responsibility_get_pid_responsible_for_pid,
    /// a libsystem call without a public header, looked up at run time.
    static func responsible() -> (pid: Int32?, path: String?) {
        typealias Fn = @convention(c) (pid_t) -> pid_t
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return (nil, nil) }
        let pid = unsafeBitCast(sym, to: Fn.self)(getpid())
        guard pid > 0 else { return (pid, nil) }
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return (pid, n > 0 ? String(cString: buf) : nil)
    }

    /// Physical footprint (what Activity Monitor's Memory column shows).
    static func footprint() -> UInt64 {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? info.ri_phys_footprint : 0
    }
}

/// One line per event to stdout (the log file Mochi passes, or /dev/null).
enum Log {
    static func line(_ s: String) {
        var tv = timeval()
        gettimeofday(&tv, nil)
        var t = time_t(tv.tv_sec)
        var tmv = tm()
        localtime_r(&t, &tmv)
        let stamp = String(format: "%04d-%02d-%02d %02d:%02d:%02d", tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday, tmv.tm_hour, tmv.tm_min, tmv.tm_sec)
        let line = "\(stamp) mochi-ptyd: \(s)\n"
        _ = line.withCString { write(1, $0, strlen($0)) }
    }
}
