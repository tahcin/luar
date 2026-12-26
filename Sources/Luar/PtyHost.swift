import AppKit
import Darwin

/// Turns a `Launch` into what to spawn on a pty (spec 5.1, 6b), and the process helpers around it:
/// finding the Claude process under a tab's shell, and closing a tab's whole process tree.
///
/// Pure functions and syscalls only; SwiftTermCore does the actual forkpty through SwiftTerm.
enum PtyHost {
    /// SwiftTerm's forkpty child execs without closing anything, so every shell (and Claude, and the
    /// tools Claude runs) would inherit Luar's open files: watched folders, Metal caches, sockets.
    /// Marking them all close-on-exec just before a spawn makes the child's execve drop them.
    /// Luar itself never execs, so the flag costs it nothing.
    static func markDescriptorsCloseOnExec() {
        let pid = getpid()
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return }
        let count = Int(size) / MemoryLayout<proc_fdinfo>.stride + 16
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(count * MemoryLayout<proc_fdinfo>.stride))
        guard used > 0 else { return }
        for info in fds.prefix(Int(used) / MemoryLayout<proc_fdinfo>.stride) where info.proc_fd > 2 {
            let flags = fcntl(info.proc_fd, F_GETFD)
            if flags >= 0, flags & FD_CLOEXEC == 0 { _ = fcntl(info.proc_fd, F_SETFD, flags | FD_CLOEXEC) }
        }
    }

    struct Spawn: Equatable {
        var executable: String
        /// argv[1...] (argv[0] is `execName`).
        var args: [String]
        var execName: String
        /// "KEY=VALUE" pairs, the complete child environment.
        var environment: [String]
        var cwd: String
    }

    /// Extra arguments appended to every `claude` command line. Empty in the app; the self-test sets
    /// `["--model", "haiku"]` to keep its one prompt cheap.
    nonisolated(unsafe) static var extraClaudeArgs: [String] = []
    /// Tests only: run this instead of `command claude …` in a Claude launch (e.g. `echo ok`), to
    /// check the `-c …; exec zsh -il` wrapper without starting Claude.
    nonisolated(unsafe) static var claudeCommandOverride: String?

    static let shell = "/bin/zsh"

    /// What a session finds the id of its tab in.
    static let sessionVariables = ["LUAR_SESSION_ID"] + OldNames.sessionVariables

    static func spawn(for launch: Launch) -> Spawn {
        if launch.sessionId == Spares.marker { return spareSpawn(configDir: launch.configDir) }
        // Shell integration (ShellIntegration.swift): ZDOTDIR points at Luar's bootstrap, which puts
        // the user's own ZDOTDIR back before any of their files run.
        let zdotdir = ShellIntegration.prepareZsh()
        var vars = environment(configDir: launch.configDir)
        if let id = launch.sessionId { for name in sessionVariables { vars[name] = id } }
        if let zdotdir { vars["ZDOTDIR"] = zdotdir }
        let env = vars
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
        let args: [String]
        switch launch.kind {
        case .claude(let resume):
            // `command` skips the user's `claude` picker function (~/.claude-switch.zsh). When Claude
            // exits, `exec` replaces the -c shell with an interactive one in place (same pid), so the
            // tab drops to a prompt in the same folder. The -c shell's bootstrap unset ZDOTDIR (so
            // Claude and its tool shells see the user's real setup); hand it back to the exec'd shell
            // so the prompt Claude leaves behind is integrated too.
            let relaunch = (zdotdir.map { "ZDOTDIR=\(shellQuote($0)) " } ?? "") + "exec \(shell) -il"
            args = ["-il", "-c", (claudeCommandOverride ?? claudeCommand(resume: resume, configDir: launch.configDir)) + "; " + relaunch]
        case .shell:
            args = ["-il"]
        }
        return Spawn(executable: shell, args: args, execName: "-zsh", environment: env,
                     cwd: (launch.cwd as NSString).expandingTildeInPath)
    }

    /// `command claude --permission-mode default [--resume <id>]`, every argument shell-quoted. Whether Claude asks first is
    /// the person's choice (the first run, and Settings › General). `--settings` holds the status line that tells
    /// the app what is used of the plan, and the theme that follows the window (StatusLine.swift).
    static func claudeCommand(resume: String?, configDir: String? = nil) -> String {
        var parts = [ClaudeCode.word] + StatusLine.arguments(config: configDir).map(shellQuote) + LuarSettings.permissionFlags
        if let resume, !resume.isEmpty { parts += ["--resume", shellQuote(resume)] }
        parts += extraClaudeArgs.map(shellQuote)
        return parts.joined(separator: " ")
    }

    /// A clean, launchd-like base environment. Deliberately NOT Luar's own environment (which can
    /// carry CLAUDECODE, Xcode or debugger variables, a stale PATH); `zsh -il` builds the rest from the
    /// user's dotfiles, exactly like a new Terminal tab.
    static func environment(configDir: String?) -> [String: String] {
        let own = ProcessInfo.processInfo.environment
        let user = NSUserName()
        var lang = own["LANG"] ?? ""
        if lang.isEmpty || !lang.uppercased().contains("UTF-8") { lang = "en_US.UTF-8" }
        var tmp = own["TMPDIR"] ?? NSTemporaryDirectory()
        if tmp.isEmpty { tmp = "/tmp/" }
        var env: [String: String] = [
            "HOME": NSHomeDirectory(),
            "USER": user,
            "LOGNAME": user,
            "SHELL": shell,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": lang,
            "TMPDIR": tmp,
            "TERM": "xterm-256color",
            "COLORTERM": "truecolor",
            // Claude Code's hyperlink detection doesn't know Luar; OSC 8 links need this.
            "FORCE_HYPERLINK": "1",
            "TERM_PROGRAM": "Luar",
            "TERM_PROGRAM_VERSION": bundleVersion,
            // Spec 9c.4 I2: Claude Code doesn't know Luar, so it only draws its inline images
            // (pasted screenshots, image files it shows) when forced. Luar takes them as kitty
            // `t=f` files (SwiftTermCore.kittyGraphics). Set in every Luar pty, so a `claude`
            // started from a shell tab or a spare shows them too; nothing else reads it.
            "CLAUDE_CODE_FORCE_TERMINAL_IMAGES": "1",
        ]
        if let configDir, !configDir.isEmpty { env["CLAUDE_CONFIG_DIR"] = configDir }
        return env
    }

    static var bundleVersion: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleShortVersionString"] as? String)
            ?? (info?["CFBundleVersion"] as? String) ?? "dev"
    }

    /// POSIX single-quote quoting: safe for any string in zsh.
    static func shellQuote(_ s: String) -> String {
        if !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_./=:@%+,".contains($0)) }) {
            return s
        }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The launch folder if it is a directory, else HOME (forkpty's chdir would otherwise fail). Off main: a stat
    /// on a dead network volume never returns.
    static func usableDirectory(_ path: String) -> String {
        var isDir: ObjCBool = false
        let expanded = (path as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue { return expanded }
        return NSHomeDirectory()
    }

    // MARK: - Process table

    struct Proc {
        var pid: pid_t
        var ppid: pid_t
        var pgid: pid_t
        var comm: String
        var startTime: Double
    }

    /// Every process of the current user (sysctl KERN_PROC_UID). Cheap: one syscall, ~1 ms.
    static func processTable() -> [Proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 16)
        size = procs.count * stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        let n = size / stride
        return procs.prefix(n).map(proc)
    }

    private static func proc(_ kp: kinfo_proc) -> Proc {
        var c = kp.kp_proc.p_comm
        let comm = withUnsafeBytes(of: &c) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        let st = kp.kp_proc.p_un.__p_starttime
        return Proc(pid: kp.kp_proc.p_pid, ppid: kp.kp_eproc.e_ppid, pgid: kp.kp_eproc.e_pgid,
                    comm: comm, startTime: Double(st.tv_sec) + Double(st.tv_usec) / 1e6)
    }

    /// Everybody in a process group, whoever they run as (`sudo vim`).
    static func members(ofGroup group: pid_t) -> [Proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PGRP, group]
        let stride = MemoryLayout<kinfo_proc>.stride
        var size = 0
        guard group > 0, sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 8)
        size = procs.count * stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        return procs.prefix(size / stride).filter { Int32($0.kp_proc.p_stat) != SZOMB }.map(proc)
    }

    /// A shell somebody types into, not one that runs a script or a `-c` line. One that can't be asked is none.
    static func isForAPerson(_ pid: pid_t) -> Bool {
        guard let argv = arguments(pid) else { return false }
        return argv.dropFirst().allSatisfy { a in a.hasPrefix("--") || (a.hasPrefix("-") || a.hasPrefix("+")) && !a.contains("c") }
    }

    /// Descendants of `root`, breadth first, with their depth (children = 1).
    static func descendants(of root: pid_t, in table: [Proc]? = nil) -> [(proc: Proc, depth: Int)] {
        let table = table ?? processTable()
        var children: [pid_t: [Proc]] = [:]
        for p in table where p.pid != p.ppid { children[p.ppid, default: []].append(p) }
        var out: [(Proc, Int)] = []
        var queue: [(pid_t, Int)] = [(root, 0)]
        var seen: Set<pid_t> = [root]
        while !queue.isEmpty {
            let (pid, depth) = queue.removeFirst()
            for c in children[pid] ?? [] where !seen.contains(c.pid) {
                seen.insert(c.pid)
                out.append((c, depth + 1))
                queue.append((c.pid, depth + 1))
            }
        }
        return out
    }

    /// The Claude Code process under a tab's shell, so SessionStore can read
    /// `<configDir>/sessions/<pid>.json`. The shallowest match wins (Claude's own children, such as
    /// tool shells, sit deeper); among equals the newest. nil when Claude isn't running.
    static func claudePid(underShell shellPid: pid_t) -> pid_t? {
        guard shellPid > 0 else { return nil }
        let matches = descendants(of: shellPid).filter { isClaude($0.proc.pid) }
        let best = matches.min { a, b in
            a.depth != b.depth ? a.depth < b.depth : a.proc.startTime > b.proc.startTime
        }
        return best?.proc.pid
    }

    /// Claude Code is a single binary symlinked as ~/.local/bin/claude → …/claude/versions/<ver>, so
    /// its executable name is the version; argv[0] is "claude". An npm install runs as
    /// `node …/@anthropic-ai/claude-code/cli.js` or `node …/bin/claude`.
    static func isClaude(_ pid: pid_t) -> Bool {
        if let path = executablePath(pid) {
            let resolved = (path as NSString).resolvingSymlinksInPath
            if (resolved as NSString).lastPathComponent == "claude" || resolved.contains("/claude/versions/") {
                return true
            }
        }
        guard let argv = arguments(pid), let first = argv.first else { return false }
        if (first as NSString).lastPathComponent == "claude" { return true }
        let interp = (first as NSString).lastPathComponent
        if ["node", "bun", "deno"].contains(interp), argv.count > 1 {
            let script = argv[1]
            return (script as NSString).lastPathComponent == "claude" || script.contains("@anthropic-ai/claude-code")
        }
        return false
    }

    static func executablePath(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    /// argv of a process of the same user (KERN_PROCARGS2: argc, exec path, padding, argv…).
    static func arguments(_ pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var i = MemoryLayout<Int32>.size
        while i < size && buf[i] != 0 { i += 1 }          // exec path
        while i < size && buf[i] == 0 { i += 1 }          // padding
        var args: [String] = []
        while args.count < Int(argc) && i < size {
            let start = i
            while i < size && buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    // MARK: - Terminate

    /// Closes a tab like a terminal does: SIGHUP (+ SIGCONT, so stopped jobs see it) to every process
    /// group in the pty's session — the shell's own group and each job group an interactive shell
    /// created. Anything of that session still alive after `grace` seconds gets SIGKILL.
    /// Only processes whose session id is the shell's pid are touched (forkpty makes the shell a
    /// session leader), so nothing outside the tab can be hit.
    ///
    /// r4 speed: the shell's own group is signalled at once; the scan for its job groups (a full
    /// process-table sysctl plus a getsid per process: 20–40 ms on the main thread, the worst stall of
    /// the launcher bench's ⌘W) runs on a background queue.
    static func terminate(shellPid: pid_t, grace: TimeInterval = 5) {
        guard shellPid > 1 else { return }
        let sid = getsid(shellPid)
        guard sid == shellPid else {
            // Not a session leader (or already gone): signal only the shell itself.
            if sid > 0 { kill(shellPid, SIGHUP) }
            return
        }
        // Remember the shell's start time first, so the sweep below never touches a recycled pid.
        let shellStart = processInfo(shellPid)?.startTime
        killpg(shellPid, SIGHUP)
        killpg(shellPid, SIGCONT)
        DispatchQueue.global(qos: .userInitiated).async {
            let table = processTable()
            var groups: Set<pid_t> = []
            // Exactly which processes (pid + start time) belonged to the tab, so the SIGKILL sweep can
            // never hit a recycled pid.
            var members: [pid_t: Double] = [:]
            if let shellStart { members[shellPid] = shellStart }
            for p in table where p.pid > 1 && getsid(p.pid) == sid {
                members[p.pid] = p.startTime
                if p.pgid > 1, p.pgid != shellPid { groups.insert(p.pgid) }
            }
            for g in groups {
                killpg(g, SIGHUP)
                killpg(g, SIGCONT)
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
                for p in processTable() where members[p.pid] == p.startTime && getsid(p.pid) == sid {
                    kill(p.pid, SIGKILL)
                }
            }
        }
    }

    /// Everything still running in a tab's session (the shell, Claude, their jobs), with start times: the shell
    /// can be gone while Claude is still busy ending. `startedAt`: the shell's start, so that a pid macOS has given
    /// to another program since is never taken for it.
    static func members(ofSession leader: pid_t, startedAt: Double?) -> [pid_t: Double] {
        guard leader > 1 else { return [:] }
        if let startedAt, let now = processInfo(leader), abs(now.startTime - startedAt) > 0.001 { return [:] }
        var out: [pid_t: Double] = [:]
        for p in processTable() where p.pid > 1 && getsid(p.pid) == leader && !Ptyd.isGone(p.pid) { out[p.pid] = p.startTime }
        return out
    }

    /// Ends those processes when no helper is left to do it: SIGHUP and SIGCONT to their groups, SIGKILL after 5 s.
    static func terminate(members: [pid_t: Double], grace: TimeInterval = 5) {
        let table = processTable().filter { members[$0.pid] == $0.startTime }
        for g in Set(table.map(\.pgid)) where g > 1 {
            killpg(g, SIGHUP)
            killpg(g, SIGCONT)
        }
        guard !table.isEmpty else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
            for p in processTable() where members[p.pid] == p.startTime { kill(p.pid, SIGKILL) }
        }
    }

    /// One process's table entry (sysctl KERN_PROC_PID), nil when it is gone.
    static func processInfo(_ pid: pid_t) -> Proc? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0, size > 0 else { return nil }
        let st = kp.kp_proc.p_un.__p_starttime
        return Proc(pid: kp.kp_proc.p_pid, ppid: kp.kp_eproc.e_ppid, pgid: kp.kp_eproc.e_pgid,
                    comm: "", startTime: Double(st.tv_sec) + Double(st.tv_usec) / 1e6)
    }

    /// PRIO_DARWIN_BG on or off for one process (CPU and I/O throttled; inherited by its children).
    static func setBackground(_ pid: pid_t, _ on: Bool) {
        guard pid > 1 else { return }
        _ = setpriority(PRIO_DARWIN_PROCESS, id_t(pid), on ? PRIO_DARWIN_BG : 0)
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }
}

// MARK: - Pre-warmed shell (spec 9b.1)

/// A spare login shell per account, so ⌘K → Claude skips `zsh -il` and the user's dotfiles (~90 ms on
/// the owner's Mac, more under load) and the new tab does no fork on the main thread (r1-perf P1-4).
///
/// The spare is an ordinary terminal core whose process is `zsh -il -c 'IFS= read -rs l; eval "$l"'`,
/// started in HOME with the account's clean environment (the same one `spawn(for:)` builds): zsh runs
/// .zshenv, .zprofile, .zshrc and .zlogin, then waits, silently, for one line on its own tty. A Claude
/// launch takes it and types the activation line (`activationLine`): `cd` to the project, export
/// LUAR_SESSION_ID, `command claude …`, then `exec zsh -il`, exactly the command a cold launch passes to
/// `-c`. `read -s` turns the tty's echo off while it waits, which is also how Luar tells that the spare
/// is ready (`isWaiting`): a spare still in its dotfiles is never used, so nothing is ever echoed.
///
/// Budget (9b.6): one spare in total, kept for the account of the last Claude start (the default account
/// at launch); another account gets its spare only after it is used. It is (re)made only once Luar's own
/// input (InputActivity: keys, clicks, scrolls in Luar) has been quiet for a moment, never while typing
/// in Luar, and its dotfiles run at background priority. A zsh waiting in `read` costs ~2-3 MB and no CPU.
/// `PtyHost.Spares.enabled = false` turns it off.
///
/// It has no expiry: a shell is as good as its startup files, however long ago it read them. It is thrown away
/// when one of those changed since (`ShellSetup`) or Luar would start it with another environment today; both are
/// checked when it is taken and when Luar comes to the front, so a waiting spare costs no timer. (Until
/// 2026-12-25 it was replaced every 20 minutes and refused when older, which made every start after a break
/// cold.)
extension PtyHost.SpareCore {
    func prewarmRenderer() -> Bool { true }
}

extension PtyHost {
    /// What a spare needs from the terminal core that hosts it (SwiftTermCore).
    @MainActor
    protocol SpareCore: AnyObject {
        /// The pty's master side, -1 before the process starts or after it ends.
        var ptyMasterFd: Int32 { get }
        var shellPid: pid_t { get }
        var isRunning: Bool { get }
        /// Becomes the tab for `launch`: remember its folder and kind as `start(_:)` would, then type
        /// `line` + "\r" into the waiting shell.
        func adoptSpare(_ launch: Launch, line: String)
        func terminate()
        /// Idle-time warm-up of what showing it will need (SwiftTermCore: its Metal renderer at the
        /// pane's size). True when done or not possible; false to be asked again later.
        func prewarmRenderer() -> Bool
    }

    /// The spare's process: a login shell that runs the user's startup files, then waits for one line.
    static func spareSpawn(configDir: String?) -> Spawn {
        let zdotdir = ShellIntegration.prepareZsh()
        var vars = environment(configDir: configDir)
        if let zdotdir { vars["ZDOTDIR"] = zdotdir }
        let env = vars.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        // `fc -p` (no file) first: the spare's history becomes a private in-memory list that is never
        // saved, so nothing it runs can reach the user's HISTFILE. (`read` and `eval` don't add history
        // lines anyway; this makes it hold whatever the user's options are.) The shell left behind after
        // Claude is a fresh `exec zsh -il` with the user's normal history.
        // `rehash` after the wait: a command installed, moved or updated meanwhile is found where it is now.
        let script = #"builtin fc -p; IFS= builtin read -rs __luar_line || builtin exit 0; builtin unset IFS; builtin rehash; builtin eval "$__luar_line""#
        return Spawn(executable: shell, args: ["-il", "-c", script], execName: "-zsh", environment: env, cwd: NSHomeDirectory())
    }

    /// The line a waiting spare evals to become `launch`: the same command a cold `spawn(for:)` passes
    /// to `zsh -il -c`, after a `cd` and the per-tab variables. nil when the launch can't use a spare: a
    /// plain shell (it would re-run the startup files anyway), or a line the tty can't carry in one
    /// canonical read (MAX_CANON, 1024 bytes on macOS) or that holds a control character.
    static func activationLine(for launch: Launch) -> String? {
        guard case .claude(let resume) = launch.kind else { return nil }
        // (A folder that is gone: the spare stays where it is, in HOME.)
        var parts = ["builtin cd -- \(shellQuote((launch.cwd as NSString).expandingTildeInPath)) 2>/dev/null"]
        if let id = launch.sessionId, id != Spares.marker { parts.append("builtin export " + sessionVariables.map { "\($0)=\(shellQuote(id))" }.joined(separator: " ")) }
        let zdotdir = ShellIntegration.prepareZsh()
        let relaunch = (zdotdir.map { "ZDOTDIR=\(shellQuote($0)) " } ?? "") + "exec \(shell) -il"
        parts.append((claudeCommandOverride ?? claudeCommand(resume: resume, configDir: launch.configDir)) + "; " + relaunch)
        let line = parts.joined(separator: "; ")
        guard line.utf8.count < 1000, !line.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        return line
    }

    /// True while the shell on `masterFd` sits in the spare's `read -s` (echo off, canonical input):
    /// the only state in which a spare may be adopted.
    static func isWaiting(masterFd: Int32) -> Bool {
        guard masterFd >= 0 else { return false }
        var t = termios()
        guard tcgetattr(masterFd, &t) == 0 else { return false }
        return t.c_lflag & tcflag_t(ECHO) == 0 && t.c_lflag & tcflag_t(ICANON) != 0
    }

    /// The one spare, its refills and its budget. The owner (TabsModel) supplies how to make a core.
    @MainActor
    final class Spares {
        /// Off switch (tests, or if a user's setup misbehaves with it). Read at every take and refill.
        nonisolated(unsafe) static var enabled = true
        /// `Launch.sessionId` of a spare: `spawn(for:)` turns such a launch into `spareSpawn`.
        nonisolated static let marker = "luar-spare"
        /// What `ShellSetup` can't see: a dotfile that runs a program for its values (a token, `brew shellenv`).
        /// So a spare from before a night away is replaced when Luar next comes to the front; it stays
        /// usable until its successor waits.
        static let refreshAge: TimeInterval = 12 * 3600
        /// Luar's input must have been quiet this long before a spare is made (9b.6: never while typing).
        ///
        /// r4 speed: Luar's own input, not the whole Mac's. Gated on system-wide idle (1.5 s with no key,
        /// click or scroll anywhere), the spare was often missing on a Mac in use: typing in another app,
        /// or just moving between apps, held it back, and the next Claude start forked a cold zsh (start →
        /// shell ready swung between ~30 and ~110 ms). Typing elsewhere can't be slowed by it: the spare's
        /// fork runs off the main thread and its dotfiles at background priority.
        static let quietInput: TimeInterval = 1.5
        /// Tests: treat the user as idle.
        nonisolated(unsafe) static var forceIdle = false

        typealias Make = (Launch) -> SpareCore?

        private let make: Make
        /// Whether the owner can make one by now (TabsModel: once there is a theme).
        var isReady: () -> Bool = { true }
        private struct Spare {
            let core: SpareCore
            let configDir: String?
            let born: Date
            /// The startup files as they were just before the shell read them.
            let setup: ShellSetup
            /// What the shell was started with.
            let environment: [String]
            @MainActor var isWaiting: Bool { core.isRunning && PtyHost.isWaiting(masterFd: core.ptyMasterFd) }
        }
        private var spare: Spare?
        /// The successor of a spare past `refreshAge`, until it waits in its `read`.
        private var successor: Spare?
        /// The account (CLAUDE_CONFIG_DIR, nil = primary) the spare is kept for.
        private(set) var wanted: String??
        private var refillDue: Date?
        private var refillToken = 0
        /// The startup files are being read for a new spare.
        private var reading = false
        private(set) var stats = (made: 0, taken: 0, missed: 0, stale: 0)

        /// `make` creates a hidden core and starts `launch` on it (`core.start(launch)`): no window, no
        /// Metal, small scrollback.
        init(make: @escaping Make) {
            self.make = make
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkOnReturn() }
            }
        }

        var spareConfigDir: String?? { spare.map { $0.configDir } }
        var spareCore: SpareCore? { spare?.core }
        var hasReadySpare: Bool { spare?.isWaiting ?? false }

        /// Keep a spare for this account from now on (the default account at launch, then whichever
        /// account last started Claude). Makes one when the user is next idle.
        func keepWarm(configDir: String?) {
            guard Self.enabled else { return }
            if wanted != .some(configDir) {
                wanted = .some(configDir)
                if let s = spare, s.configDir != configDir { discard() }
            }
            if spare?.core.isRunning != true { scheduleRefill(after: 0.5) }
        }

        /// A ready spare for `launch`, adopted (activation line typed) and handed over, or nil: the caller
        /// then starts a core as usual. A Claude launch on the spare's account only.
        func take(for launch: Launch) -> SpareCore? {
            guard Self.enabled, case .claude = launch.kind else { return nil }
            defer { keepWarm(configDir: launch.configDir) }
            guard let s = spare, s.configDir == launch.configDir else { stats.missed += 1; return nil }
            // A couple of dozen stats at most (~0.1 ms), of files the shell started here would read anyway.
            guard s.core.isRunning, s.setup.isCurrent(), s.environment == Self.environment(configDir: s.configDir) else {
                if s.core.isRunning { stats.stale += 1 }
                discard()
                stats.missed += 1
                return nil
            }
            guard s.isWaiting, let line = PtyHost.activationLine(for: launch) else {
                stats.missed += 1
                return nil
            }
            spare = nil
            endSuccessor()   // `keepWarm` starts the next one from today's files
            stats.taken += 1
            // Full priority before it runs anything for the user (children inherit PRIO_DARWIN_BG).
            PtyHost.setBackground(s.core.shellPid, false)
            s.core.adoptSpare(launch, line: line)
            return s.core
        }

        /// Memory pressure or quit: end the spare. `keepWarm` (the next Claude start) makes a new one.
        func purge() {
            discard()
            wanted = nil
        }

        private func discard() {
            if let s = spare, s.core.isRunning { s.core.terminate() }
            spare = nil
            endSuccessor()
        }

        private func endSuccessor() {
            if let n = successor, n.core.isRunning { n.core.terminate() }
            successor = nil
        }

        private static func environment(configDir: String?) -> [String] { PtyHost.spareSpawn(configDir: configDir).environment }

        /// Luar came to the front, perhaps after an edit in another app or a night away: a spare that no longer
        /// stands is replaced now, before anyone asks for it. Reads off the main thread.
        private func checkOnReturn() {
            guard Self.enabled, wanted != nil, let s = spare else { return }
            guard s.core.isRunning else { discard(); scheduleRefill(after: 0.5); return }
            let setup = s.setup, core = s.core
            DispatchQueue.global(qos: .utility).async { [weak self, weak core] in
                let current = setup.isCurrent()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, let core, let s = self.spare, s.core === core else { return }
                        if !current {
                            self.stats.stale += 1
                            self.discard()
                            self.scheduleRefill(after: 0.5)
                        } else if Date().timeIntervalSince(s.born) >= Self.refreshAge {
                            if self.successor == nil { self.scheduleRefill(after: 0.5) }
                        } else {
                            // The window may have been hidden meanwhile, which drops a warm renderer.
                            self.warmRenderer(of: core, tries: 20)
                        }
                    }
                }
            }
        }

        /// At most one pending refill; an earlier request replaces a later one.
        private func scheduleRefill(after delay: TimeInterval) {
            let due = Date().addingTimeInterval(delay)
            if let refillDue, refillDue <= due { return }
            refillDue = due
            refillToken += 1
            let token = refillToken
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, token == self.refillToken else { return }
                    self.refillDue = nil
                    self.refill()
                }
            }
        }

        /// The spare stands: right account, alive, young enough. Nothing more is scheduled then.
        private var isStocked: Bool {
            guard let s = spare, s.core.isRunning, let wanted, s.configDir == wanted else { return false }
            return successor != nil || Date().timeIntervalSince(s.born) < Self.refreshAge
        }

        private func refill() {
            guard Self.enabled, let wanted, !reading, !isStocked else { return }
            // Never while the user is typing or scrolling in Luar (9b.6).
            let idle = Self.forceIdle ? Self.quietInput : Self.secondsSinceInput()
            guard idle >= Self.quietInput else { scheduleRefill(after: Self.quietInput - idle + 0.1); return }
            // Before the first tab the owner can't make one: nothing is read for it, this asks again later.
            guard isReady() else { scheduleRefill(after: 5); return }
            // The files are read first, off the main thread: a change while the shell starts then counts as one.
            reading = true
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let setup = ShellSetup.read()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.reading = false
                        guard Self.enabled, let now = self.wanted, !self.isStocked else { return }
                        guard now == wanted else { self.scheduleRefill(after: 0); return }
                        self.start(setup, configDir: wanted)
                    }
                }
            }
        }

        private func start(_ setup: ShellSetup, configDir: String?) {
            // One past its age stays usable until this one waits; anything else in the way is dead or for another account.
            let replaces = spare.map { $0.core.isRunning && $0.configDir == configDir } ?? false
            if !replaces { discard() }
            let environment = Self.environment(configDir: configDir)
            let launch = Launch(kind: .shell, cwd: NSHomeDirectory(), configDir: configDir, sessionId: Self.marker)
            // The owner may not be able to make one yet (no theme before the first tab): try again later.
            guard let core = make(launch) else { scheduleRefill(after: 5); return }
            let made = Spare(core: core, configDir: configDir, born: Date(), setup: setup, environment: environment)
            if replaces { successor = made } else { spare = made }
            stats.made += 1
            lowerPriority(of: core, tries: 50)
            warmRenderer(of: core, tries: 80)
        }

        private func holds(_ core: SpareCore) -> Bool { spare?.core === core || successor?.core === core }

        /// The successor waits in its `read`: it is the spare now.
        private func promote(_ core: SpareCore) {
            guard let n = successor, n.core === core, n.isWaiting else { return }
            if let s = spare, s.core.isRunning { s.core.terminate() }
            spare = n
            successor = nil
        }

        /// r4: once the spare waits in its `read` (dotfiles done), its renderer is built while Luar's
        /// input is quiet, so the start that adopts it attaches warm. Looked at every 0.25 s for up to
        /// `tries` times (dotfiles still running, the window hidden, Metal still compiling); one attempt
        /// per turn.
        private func warmRenderer(of core: SpareCore, tries: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak core] in
                MainActor.assumeIsolated {
                    guard let self, let core, self.holds(core), tries > 0, Self.enabled else { return }
                    self.promote(core)
                    if Self.forceIdle || Self.secondsSinceInput() >= 0.5, core.prewarmRenderer() { return }
                    self.warmRenderer(of: core, tries: tries - 1)
                }
            }
        }

        /// The spare's start-up (the user's dotfiles) runs at background priority, so a refresh never
        /// competes with what the user is doing. The pid can appear a moment later (the fork runs off main).
        private func lowerPriority(of core: SpareCore, tries: Int) {
            if core.shellPid > 0 { PtyHost.setBackground(core.shellPid, true); return }
            guard tries > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self, weak core] in
                MainActor.assumeIsolated {
                    guard let self, let core, self.holds(core) else { return }
                    self.lowerPriority(of: core, tries: tries - 1)
                }
            }
        }

        /// Seconds since the last key, click or scroll in Luar (InputActivity).
        static func secondsSinceInput() -> TimeInterval {
            CACurrentMediaTime() - InputActivity.lastAt
        }
    }
}
