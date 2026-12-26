import Darwin
import Dispatch
import PtydProto

/// One pty and the process tree on it. Helper queue only.
final class Session {
    var id: String
    var role: String
    var meta: [String: String]
    let pid: pid_t
    private(set) var master: Int32
    let startedAt: Double
    var cols: Int
    var rows: Int
    let ring: Ring
    /// The connection showing this session (at most one).
    weak var client: Conn?
    /// Spares belong to the connection that made them and end with it.
    var owner: ObjectIdentifier?
    private(set) var exit: ExitInfo?
    /// An explicit close (`kill`) is in progress: free the session as soon as the process is gone.
    var closing = false
    private var readSource: DispatchSourceRead?
    private var procSource: DispatchSourceProcess?
    private unowned let server: Server

    var alive: Bool { exit == nil }

    init(server: Server, id: String, role: String, meta: [String: String], pid: pid_t, master: Int32, cols: Int, rows: Int) {
        self.server = server
        self.id = id
        self.role = role
        self.meta = meta
        self.pid = pid
        self.master = master
        self.cols = cols
        self.rows = rows
        ring = Ring(outputCap: server.outputCap, storedCap: server.storedCap, queue: server.queue) { [weak server] in server?.ringChanged(by: $0) }
        var tv = timeval()
        gettimeofday(&tv, nil)
        startedAt = Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6
    }

    /// Starts reading the pty and watching the process. Events land on the helper queue after the current
    /// block, so a spawn's reply always goes out before its first output.
    func start() {
        let rs = DispatchSource.makeReadSource(fileDescriptor: master, queue: server.queue)
        rs.setEventHandler { [weak self] in self?.readAvailable() }
        rs.resume()
        readSource = rs
        let ps = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: server.queue)
        ps.setEventHandler { [weak self] in self?.collectExit() }
        ps.resume()
        procSource = ps
        // A child that exited before the source was armed would never fire it.
        server.queue.async { [weak self] in self?.reap() }
    }

    // MARK: Exit

    /// The process has exited or is about to be waitable. macOS sends NOTE_EXIT slightly before waitpid can
    /// collect it (about 4% of closes, usually for microseconds), so one WNOHANG try isn't enough: a missed
    /// one left the session "alive" forever, and its closed tab came back dead at the next launch. Tries
    /// again after 1, 2, 4… 64 ms, then a utility thread waits for as long as it takes; the queue never blocks.
    func collectExit(retry: Int = 0) {
        guard exit == nil, !waiting, !(retry == 0 && collecting) else { return }
        collecting = true
        self.retry = retry
        reap()
        guard exit == nil else { return }
        if retry < 7 {
            server.queue.asyncAfter(deadline: .now() + .milliseconds(1 << retry)) { [weak self] in self?.collectExit(retry: retry + 1) }
            return
        }
        waiting = true
        let pid = self.pid
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var status: Int32 = 0
            var r: pid_t
            repeat { r = waitpid(pid, &status, 0) } while r < 0 && errno == EINTR
            guard let self else { return }
            self.server.queue.async { [weak self] in
                guard let self, self.exit == nil else { return }
                self.finish(collected: r == pid, status: status)
            }
        }
    }
    /// A retry chain runs / the blocking wait owns the pid (nobody else may waitpid it).
    private var collecting = false
    private var retry = 0
    /// Tests: tries that came up empty on purpose, once the process really was gone.
    private var misses = 0
    private var isExiting: Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
    }
    private var waiting = false

    private static var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    /// Backpressure: while the client has more than `highWater` bytes waiting, the pty isn't read (the
    /// program blocks on its writes, as in any terminal) until it drains below `lowWater`. A session with
    /// no client is always read (into the ring).
    static let highWater = 1 << 20
    static let lowWater = 256 << 10
    private var paused = false

    /// The client drained (or left): read again.
    func resumeReading() {
        guard paused else { return }
        paused = false
        readSource?.resume()
        readAvailable()
    }

    /// Reads what the pty has (up to 256 KiB per wake, so one busy session can't starve the rest).
    private func readAvailable() {
        guard master >= 0, !paused else { return }
        if let c = client, c.pending > Session.highWater {
            paused = true
            readSource?.suspend()
            return
        }
        for _ in 0..<4 {
            let n = Session.buffer.withUnsafeMutableBytes { read(master, $0.baseAddress, $0.count) }
            if n > 0 {
                Session.buffer.withUnsafeBufferPointer { output(UnsafeBufferPointer(rebasing: $0.prefix(n))) }
                if n < Session.buffer.count { return }
            } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                // EIO: every process closed the slave. The exit handler finishes the session; stop
                // listening (the fd stays open until then).
                readSource?.cancel()
                readSource = nil
                return
            } else {
                return
            }
        }
    }

    private func output(_ p: UnsafeBufferPointer<UInt8>) {
        ring.append(p)
        client?.sendOutput(p)
    }

    /// Collects the shell's exit if it can be collected right now.
    func reap() {
        guard exit == nil, !waiting else { return }
        if misses < Probe.testReapMisses, isExiting { misses += 1; return }
        var status: Int32 = 0
        let r = waitpid(pid, &status, WNOHANG)
        guard r == pid || (r < 0 && errno == ECHILD) else { return }
        finish(collected: r == pid, status: status)
    }

    /// The shell exited: take what's left in the pty, close it and tell the client.
    private func finish(collected: Bool, status: Int32) {
        procSource?.cancel()
        procSource = nil
        // Whatever the shell printed last is still in the pty.
        if master >= 0 {
            PtydSocket.setNonblocking(master)
            if paused { paused = false; readSource?.resume() }
            readAvailable()
        }
        let exited = (status & 0x7F) == 0
        exit = ExitInfo(code: collected && exited ? (status >> 8) & 0xFF : nil,
                        signal: collected && !exited ? status & 0x7F : nil)
        closeMaster()
        Log.line("exit \(id) pid=\(pid) code=\(exit?.code.map(String.init) ?? "-") signal=\(exit?.signal.map(String.init) ?? "-")\(retry > 0 ? " retries=\(retry)" : "")")
        client?.sendExit(exit!)
        server.sessionEnded(self)
    }

    /// Closes the master once the read source is done with it (its cancel handler).
    func closeMaster() {
        let fd = master
        master = -1
        if paused { paused = false; readSource?.resume() }   // a suspended source can't be cancelled
        if let rs = readSource {
            if fd >= 0 { rs.setCancelHandler { close(fd) } }
            rs.cancel()
            readSource = nil
        } else if fd >= 0 {
            close(fd)
        }
    }

    /// Frees everything (session dropped from the server).
    func dispose() {
        procSource?.cancel()
        procSource = nil
        closeMaster()
    }

    /// The master fd to hand a client, -1 once closed.
    var masterFd: Int32 { master }

    func resize(_ r: ResizeInfo) {
        guard master >= 0 else { return }
        cols = r.cols; rows = r.rows
        var ws = winsize(ws_row: UInt16(clamping: r.rows), ws_col: UInt16(clamping: r.cols),
                         ws_xpixel: UInt16(clamping: r.xpx), ws_ypixel: UInt16(clamping: r.ypx))
        _ = ioctl(master, TIOCSWINSZ, &ws)
    }

    func write(_ bytes: [UInt8]) {
        guard master >= 0 else { return }
        var off = 0
        while off < bytes.count {
            let n = bytes.withUnsafeBytes { Darwin.write(master, $0.baseAddress! + off, bytes.count - off) }
            if n < 0 { if errno == EINTR { continue }; return }
            off += n
        }
    }

    /// The pty's size as the kernel has it (a client may have resized through its own copy of the master).
    func currentSize() -> (cols: Int, rows: Int) {
        guard master >= 0 else { return (cols, rows) }
        var ws = winsize()
        if ioctl(master, TIOCGWINSZ, &ws) == 0 { cols = Int(ws.ws_col); rows = Int(ws.ws_row) }
        return (cols, rows)
    }

    var info: SessionInfo {
        let size = currentSize()
        return SessionInfo(id: id, pid: pid, role: role, alive: alive, exitCode: exit?.code, startedAt: startedAt,
                           ringBytes: ring.count, attached: client != nil, cols: size.cols, rows: size.rows, meta: meta)
    }

    // MARK: Close (explicit user action only)

    /// Like closing a terminal tab (PtyHost.terminate in Mochi): SIGHUP + SIGCONT to every process group of
    /// the pty's session, SIGKILL to what's left of it after `grace` seconds. Only processes whose session id
    /// is the shell's pid are touched, each checked against its start time.
    func terminate(grace: Double) {
        closing = true
        // Already gone but not collected yet: that is all there is to do.
        reap()
        guard alive, pid > 1 else { return }
        let sid = getsid(pid)
        guard sid == pid else {
            // ESRCH: exiting or a zombie, so its exit can be collected in a moment.
            if sid > 0 { kill(pid, SIGHUP) } else { collectExit() }
            return
        }
        var members: [pid_t: Double] = [:]
        var groups: Set<pid_t> = [pid]
        for p in ProcTable.all() where p.pid > 1 && getsid(p.pid) == sid {
            members[p.pid] = p.start
            if p.pgid > 1 { groups.insert(p.pgid) }
        }
        for g in groups {
            killpg(g, SIGHUP)
            killpg(g, SIGCONT)
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
            for p in ProcTable.all() where members[p.pid] == p.start && getsid(p.pid) == sid {
                kill(p.pid, SIGKILL)
            }
        }
    }
}

/// The user's processes (sysctl KERN_PROC_UID).
enum ProcTable {
    struct Proc { var pid: pid_t; var pgid: pid_t; var start: Double }

    static func all() -> [Proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 16)
        size = procs.count * stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        return procs.prefix(size / stride).map { kp in
            let st = kp.kp_proc.p_un.__p_starttime
            return Proc(pid: kp.kp_proc.p_pid, pgid: kp.kp_eproc.e_pgid, start: Double(st.tv_sec) + Double(st.tv_usec) / 1e6)
        }
    }
}

// MARK: - Spawning

enum Spawner {
    /// The soft open-file limit sessions start with (`--nofile`); nil: whatever the helper has.
    static var fileLimit: rlim_t?
    /// The file mask sessions start with: the one from outside, not the helper's own.
    static var mask: mode_t = 0o022

    /// forkpty + execve, with every argument and the environment prepared before the fork: the child only
    /// makes async-signal-safe calls until it execs (the helper has dispatch threads). Signal dispositions
    /// and the mask are reset so the shell gets defaults, not the helper's ignores.
    static func spawn(exe: String, argv: [String], env: [String], cwd: String, cols: Int, rows: Int) -> (pid: pid_t, master: Int32)? {
        func cArray(_ a: [String]) -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?> {
            let p = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: a.count + 1)
            for (i, s) in a.enumerated() { p[i] = strdup(s) }
            p[a.count] = nil
            return p
        }
        func free(_ p: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>, _ n: Int) {
            for i in 0..<n { Darwin.free(p[i]) }
            p.deallocate()
        }
        let cArgv = cArray(argv), cEnv = cArray(env)
        let cExe = strdup(exe), cCwd = strdup(cwd)
        defer {
            free(cArgv, argv.count); free(cEnv, env.count)
            Darwin.free(cExe); Darwin.free(cCwd)
        }
        var dfl = sigaction()
        dfl.__sigaction_u.__sa_handler = SIG_DFL
        sigemptyset(&dfl.sa_mask)
        var empty = sigset_t()
        sigemptyset(&empty)
        var ws = winsize(ws_row: UInt16(clamping: max(rows, 2)), ws_col: UInt16(clamping: max(cols, 2)), ws_xpixel: 0, ws_ypixel: 0)
        var files = rlimit()
        let limitsFiles = fileLimit != nil && getrlimit(RLIMIT_NOFILE, &files) == 0
        if let fileLimit { files.rlim_cur = min(fileLimit, files.rlim_max) }
        var master: Int32 = -1
        // Until the child has put the dispositions back it is a copy of the helper, handler and signal pipe
        // included: a signal meant for it (a close right after the start) would read as one for the helper, which
        // would log it and quit, every session with it. So the child starts with every signal held, and what came
        // in meanwhile reaches it with its default effect once it is no longer us.
        var all = sigset_t(), was = sigset_t()
        sigfillset(&all)
        let delay = Probe.testForkDelay, mask = mask
        pthread_sigmask(SIG_SETMASK, &all, &was)
        let pid = forkpty(&master, nil, nil, &ws)
        let failed = errno
        if pid != 0 { pthread_sigmask(SIG_SETMASK, &was, nil) }
        if pid < 0 { errno = failed; return nil }
        if pid == 0 {
            if delay > 0 { usleep(delay) }
            var sig: Int32 = 1
            while sig < NSIG {
                if sig != SIGKILL && sig != SIGSTOP { _ = sigaction(sig, &dfl, nil) }
                sig += 1
            }
            _ = sigprocmask(SIG_SETMASK, &empty, nil)
            if limitsFiles { _ = setrlimit(RLIMIT_NOFILE, &files) }
            _ = umask(mask)
            _ = chdir(cCwd)
            _ = execve(cExe, cArgv, cEnv)
            _exit(127)
        }
        PtydSocket.setCloexec(master)
        PtydSocket.setNonblocking(master)
        return (pid, master)
    }
}
