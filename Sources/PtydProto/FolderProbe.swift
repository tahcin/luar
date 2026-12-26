import Darwin
import Foundation

/// Whether macOS lets this process, and what it starts, read a folder (Bug: every tab failing in ~/Desktop
/// with "Operation not permitted" while Full Disk Access was on). Used by Mochi before it starts a session
/// and by the helper, which macOS judges by itself once the Mochi that started it is gone.
public enum FolderProbe {
    public enum Verdict: String, Sendable { case ok, blocked, other }

    /// Only EPERM is macOS privacy. Plain Unix permissions fail with EACCES and a missing folder with
    /// ENOENT; the shell explains those well enough itself. Microseconds on a local disk, but a dead
    /// network volume can hang it for good: never on a thread anything waits for.
    ///
    /// `blockedList` (tests): a file naming folders to report as blocked, one per line; "slow:<folder>"
    /// answers after 2 s.
    public static func read(_ path: String, blockedList: String? = nil) -> Verdict {
        if let blockedList {
            let lines = ((try? String(contentsOfFile: blockedList, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            func covers(_ folder: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }
            if lines.contains(where: { $0.hasPrefix("slow:") && covers(String($0.dropFirst(5))) }) { sleep(2) }
            if lines.contains(where: covers) { return .blocked }
        }
        let here = direct(path)
        // macOS can go on refusing a process it refused before the setting changed, while anything started
        // now gets through. What counts is a new process, so a refusal is checked with one.
        return here == .blocked && freshProcessReads(path) ? .ok : here
    }

    private static func direct(_ path: String) -> Verdict {
        guard let d = opendir(path) else { return errno == EPERM ? .blocked : .other }
        defer { closedir(d) }
        errno = 0
        return readdir(d) == nil && errno == EPERM ? .blocked : .ok
    }

    private static func freshProcessReads(_ path: String) -> Bool {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd: Int32 in 0...2 { posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", O_RDWR, 0) }
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        let argv = ["ls", "-f", "--", path].map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, "/bin/ls", &actions, &attr, argv, nil) == 0 else { return false }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 { if errno != EINTR { return false } }
        return status == 0
    }
}
