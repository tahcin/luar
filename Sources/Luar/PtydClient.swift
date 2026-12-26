import Foundation
import os
import PtydProto

/// M6 (spec 7.1, docs/M6-design.md): Mochi's side of mochi-ptyd, the helper that owns the terminals so
/// they outlive Mochi. Finding and starting the helper, one-shot requests (list, kill, probe), and the
/// connection Mochi keeps open while it runs. Blocking calls; never on the main thread except the short,
/// non-launching ones at launch (a connect to a local socket, timeout 250 ms).
enum Ptyd {
    /// New sessions start in the helper. MOCHI_PTYD=0/1 overrides the setting (tests, bench A/B).
    static var enabled: Bool {
        guard available else { return false }
        if let v = ProcessInfo.processInfo.environment["MOCHI_PTYD"] { return v == "1" }
        return MochiSettings.keepSessionsRunning
    }

    /// There is a helper binary, and its socket is this process's own: the app, or a test instance with its
    /// own support folder. A plain `swift build` binary (a self-test, a dev run) would otherwise share the
    /// person's support folder, and attaching there would take the person's sessions away from their Mochi.
    static let available: Bool = {
        guard executable != nil else { return false }
        let env = ProcessInfo.processInfo.environment
        if env["MOCHI_PTYD_SOCK"] != nil || env["MOCHI_SUPPORT_DIR"] != nil { return true }
        return Bundle.main.bundleIdentifier != nil || CommandLine.arguments.contains("--debug-control")
    }()

    /// `<support>/ptyd.sock`, or MOCHI_PTYD_SOCK. Test instances have their own support folder, so their
    /// helper is never the person's.
    static let baseSocketPath: String = ProcessInfo.processInfo.environment["MOCHI_PTYD_SOCK"]
        ?? Paths.support.appendingPathComponent(PtydProto.socketName).path

    // MARK: Login sessions (docs/M6-design.md "Logout and login")

    /// A helper other than the one new sessions use: normally one started before the last logout. macOS ended the
    /// login session it lives in, so nothing it starts can reach the keychain, the window server or `open`. Its
    /// sessions are shown, never ended unless the person asks, and nothing new starts in it.
    struct OtherHelper {
        var socket: String
        var pid: pid_t
        /// Its login session, and whether that is known to be an earlier one. (If macOS can't say which session
        /// Mochi itself is in, every helper counts as this login's; all of them are still listed.)
        var session: UInt32?
        var foreign: Bool
        /// Mochi's, when this is Luar: it keeps the sessions it has, and is left alone in every other way.
        var isMochis = false
    }

    /// The helper new sessions use, and every other one still running. Found once per Mochi run (Mochi never
    /// outlives its own login session, and a process never changes session).
    ///
    /// Every helper listens on its own socket with its own lock: `ptyd.sock`, or `ptyd-<session>.sock` when
    /// `ptyd.sock` belongs to a helper from an earlier login. A helper of this login wins wherever it
    /// listens, so a second Mochi run finds the one the first run started.
    private static let homes: (socket: String, others: [OtherHelper]) = {
        // A dev binary without its own support folder must not even connect to the person's helper.
        guard available else { return (baseSocketPath, []) }
        let mine = loginSession
        var found: [OtherHelper] = []
        for path in [baseSocketPath] + siblingSockets() {
            var h = OtherHelper(socket: path, pid: 0, session: nil, foreign: false)
            if let (fd, hello) = probe(path) {
                // Test instances go by what the helper reports (MOCHI_PTYD_TEST_SESSION); the app asks the kernel.
                let kernel = LoginSession.of(peer: fd)
                close(fd)
                h.pid = hello?.pid ?? 0
                h.session = isTestInstance ? hello?.session ?? kernel : kernel ?? hello?.session
            } else if !PtydSocket.isServed(path) {
                if path != baseSocketPath { removeStale(path) }
                continue
            }
            // (Served but not even accepting connections: it stays on the list, as one of this login's.)
            if let mine, let theirs = h.session, mine != theirs {
                h.foreign = true
                NSLog("mochi: mochi-ptyd \(h.pid) belongs to login session \(theirs), this is \(mine): new sessions use another helper")
            }
            found.append(h)
        }
        let home = found.first { !$0.foreign }?.socket
            ?? (found.contains { $0.socket == baseSocketPath } ? sibling(mine ?? 0) : baseSocketPath)
        return (home, found.filter { $0.socket != home } + mochis(mine))
    }()

    /// Sessions that were open when Luar took over from Mochi go on in Mochi's helper (MoveFromMochi.swift): the protocol
    /// is the same, so they are shown from there, like those of a helper from before a logout. Nothing new starts in it,
    /// nothing of it is cleaned up, and it leaves by itself after its last session.
    private static func mochis(_ mine: UInt32?) -> [OtherHelper] {
        MoveFromMochi.helperSockets.compactMap { path in
            var h = OtherHelper(socket: path, pid: 0, session: nil, foreign: false, isMochis: true)
            if let (fd, hello) = probe(path) {
                h.session = LoginSession.of(peer: fd) ?? hello?.session
                close(fd)
                h.pid = hello?.pid ?? 0
            } else if !PtydSocket.isServed(path) { return nil }
            if let mine, let theirs = h.session { h.foreign = mine != theirs }
            NSLog("mochi: Mochi's helper \(h.pid) still runs: its sessions are shown from there")
            return h
        }
    }

    /// The socket of the helper new sessions start in.
    static var socketPath: String { homes.socket }
    static var otherHelpers: [OtherHelper] { homes.others }
    static var foreignHelpers: [OtherHelper] { homes.others.filter(\.foreign) }

    /// This Mochi's login session. MOCHI_TEST_LOGIN_SESSION stands in for it in test instances: a real
    /// logout can't be staged.
    static let loginSession: UInt32? = {
        if isTestInstance, let v = ProcessInfo.processInfo.environment["MOCHI_TEST_LOGIN_SESSION"] { return UInt32(v) }
        return LoginSession.current
    }()

    private static func sibling(_ session: UInt32) -> String {
        (baseSocketPath as NSString).deletingPathExtension + "-\(session).sock"
    }

    private static func siblingSockets() -> [String] {
        let dir = (baseSocketPath as NSString).deletingLastPathComponent
        let stem = ((baseSocketPath as NSString).lastPathComponent as NSString).deletingPathExtension + "-"
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
            .filter { $0.hasPrefix(stem) && $0.hasSuffix(".sock") && UInt32($0.dropFirst(stem.count).dropLast(5)) != nil }
            .map { (dir as NSString).appendingPathComponent($0) }
    }

    /// Connects and exchanges hellos. The hello is nil when something listens but doesn't answer in time.
    private static func probe(_ path: String) -> (fd: Int32, hello: Hello?)? {
        guard let fd = PtydSocket.connect(path) else { return nil }
        PtydSocket.setTimeout(fd, seconds: 0.25)
        var reader = FrameReader(), fds: [Int32] = []
        guard PtydSocket.writeAll(fd, Frame(.hello, json: Hello()).bytes),
              let f = PtydSocket.readFrame(fd, &reader, fds: &fds) else { return (fd, nil) }
        return (fd, f.decode(Hello.self))
    }

    /// A `ptyd-<session>.sock` nobody serves any more (its lock is free): the login it was for is over.
    private static func removeStale(_ path: String) {
        let lock = open(path + ".lock", O_RDWR | O_CLOEXEC)
        defer { if lock >= 0 { close(lock) } }
        guard lock < 0 || flock(lock, LOCK_EX | LOCK_NB) == 0 else { return }
        unlink(path)
        unlink(path + ".lock")
    }

    /// Which helper has a session, for the ones that aren't in the current helper (session id → where).
    private static let elsewhere = OSAllocatedUnfairLock<[String: (socket: String, foreign: Bool)]>(initialState: [:])
    static func socket(forSession id: String) -> String { elsewhere.withLock { $0[id]?.socket } ?? socketPath }
    /// The session runs in a helper from before the last logout.
    static func isForeign(_ id: String) -> Bool { elsewhere.withLock { $0[id]?.foreign ?? false } }

    // MARK: Asking a helper

    /// What came of asking a helper something. Silence is not an answer: a helper that doesn't reply in time (a
    /// Mac that is swapping, a stopped process) still has its sessions, and reading it as "no sessions" would start
    /// a second Claude beside each of them. Whether one lives behind a socket is its lock's word, not a timeout's.
    enum Answer<T> {
        case value(T)
        /// No helper serves this socket.
        case nobody
        /// One does, and hasn't answered.
        case silent
    }

    static func ask(_ r: Request, timeout: Double = 1, socket: String? = nil) -> Answer<Reply> {
        let path = socket ?? socketPath
        if let reply = request(r, timeout: timeout, socket: path) { return .value(reply) }
        return PtydSocket.isServed(path) ? .silent : .nobody
    }

    /// Every session of every helper but the ghosts, and the helpers that gave no answer. Ghosts: a build 1 helper
    /// could miss a closed session's exit and report it as running forever, with a zombie for a shell.
    static func listAll(timeout: Double, only sockets: [String]? = nil) -> (sessions: [SessionInfo], silent: [String]) {
        var out: [SessionInfo] = [], silent: [String] = []
        let all = [(socketPath, false, true)] + otherHelpers.map { ($0.socket, $0.foreign, false) }
        for (path, foreign, home) in all where sockets?.contains(path) ?? true {
            switch ask(Request(op: "list"), timeout: timeout, socket: path) {
            case .nobody: break
            case .silent: silent.append(path)
            case .value(let r):
                let found = (r.sessions ?? []).filter { !isGhost($0) }
                if !home { elsewhere.withLock { m in for s in found { m[s.id] = (path, foreign) } } }
                out += found
            }
        }
        return (out, silent)
    }

    /// The same, for up to `patience` seconds: one request that is waited for, not a new one every two seconds
    /// (a helper that needs three for each would never be heard). A helper that goes away ends the wait at once.
    private static func insist(_ r: Request, patience: Double, socket: String) -> Answer<Reply> {
        let deadline = Date().addingTimeInterval(patience)
        while true {
            let a = ask(r, timeout: min(max(1, deadline.timeIntervalSinceNow), 60), socket: socket)
            guard case .silent = a, Date() < deadline else { return a }
            usleep(100_000)
        }
    }

    /// One session as its helper has it now: nil inside `.value` when the helper no longer has it. Off main.
    static func look(up id: String, patience: Double) -> Answer<SessionInfo?> {
        switch insist(Request(op: "list"), patience: patience, socket: socket(forSession: id)) {
        case .value(let r): .value((r.sessions ?? []).first { $0.id == id && !isGhost($0) })
        case .nobody: .nobody
        case .silent: .silent
        }
    }

    /// Ends a session and returns once its helper has said so (or that it has no such session). Off main.
    static func end(_ id: String, patience: Double) -> Answer<Void> {
        var r = Request(op: "kill")
        r.id = id
        switch insist(r, patience: patience, socket: socket(forSession: id)) {
        case .value: return .value(())
        case .nobody: return .nobody
        case .silent: return .silent
        }
    }

    /// The person closed this session: keeps at it until its helper has heard, however long that takes. (Should
    /// Mochi quit first, tabs.json remembers the close: TabRestore.noteClosed.)
    static func kill(_ id: String) {
        DispatchQueue.global(qos: .utility).async { _ = end(id, patience: .infinity) }
    }

    /// At launch, before anything can start in it: this login's helper holds nothing but ghosts, which it counts
    /// as sessions and so would never leave (a build 1 helper). The next session starts a new one.
    static func replaceGhostHelper() {
        guard case .value(let r) = ask(Request(op: "list"), timeout: 0.25), let all = r.sessions, holdsOnlyGhosts(all),
              let c = connect(launching: false, timeout: 0.25) else { return }
        defer { c.close() }
        var r2 = Request(op: "shutdown")
        r2.force = true
        guard request(r2, timeout: 0.25)?.ok == true else { return }
        for _ in 0..<50 where !isGone(c.hello.pid) { usleep(10_000) }
        NSLog("mochi: mochi-ptyd \(c.hello.pid) held only sessions closed long ago: replaced")
    }

    /// At least one ghost and nothing of the person's. Spares don't count: a shell the last Mochi kept warm, which
    /// is ending with it.
    static func holdsOnlyGhosts(_ all: [SessionInfo]) -> Bool {
        let tabs = all.filter { $0.role != "spare" }
        return !tabs.isEmpty && tabs.allSatisfy(isGhost)
    }

    /// Reported as running, but its shell is a zombie or gone: closed long ago, never collected.
    static func isGhost(_ s: SessionInfo) -> Bool { s.alive && isGone(s.pid) }

    /// No such process, or a zombie.
    static func isGone(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return true }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0 else { return false }
        return size == 0 || Int32(kp.kp_proc.p_stat) == SZOMB
    }

    /// A helper from an earlier login leaves by itself after its last session. A build 1 helper holding only
    /// ghosts never would, so it is told to; nothing starts in a foreign helper, so nothing can slip in.
    static func retireForeignHelpers() {
        for h in foreignHelpers where !h.isMochis {
            guard case .value(let r) = ask(Request(op: "list"), socket: h.socket), let all = r.sessions,
                  all.isEmpty || holdsOnlyGhosts(all) else { continue }
            var r2 = Request(op: "shutdown")
            r2.force = true
            if request(r2, socket: h.socket)?.ok == true { NSLog("mochi: mochi-ptyd \(h.pid) from an earlier login has no sessions left: ended") }
        }
    }

    /// Whether macOS lets the helper read `path` ("ok", "blocked", "other"), nil when it can't say (none
    /// runs, or a build 1 helper). Once the Mochi that started it is gone, the helper is the process macOS
    /// judges, so its view can differ from Mochi's.
    static func folderAccess(_ path: String) -> FolderProbe.Verdict? {
        var r = Request(op: "folder")
        r.cwd = path
        // A helper that is slow to say doesn't hold up a start: Mochi's own view has been good.
        return request(r, timeout: 0.5)?.folder.flatMap(FolderProbe.Verdict.init)
    }

    /// Contents/Helpers/mochi-ptyd in the app (the preview's has a name of its own); next to the binary in a
    /// `swift build` tree.
    static let executable: String? = {
        let exe = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let dir = exe.deletingLastPathComponent()
        let candidates = [dir.deletingLastPathComponent().appendingPathComponent("Helpers/" + AppCopy.helperName),
                          dir.appendingPathComponent("mochi-ptyd")]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }?.path
    }()

    private static let pidBox = OSAllocatedUnfairLock<pid_t>(initialState: 0)
    /// The helper's pid as last seen (0 = none yet).
    static var helperPid: pid_t { pidBox.withLock { $0 } }
    /// The helper and any left from earlier logins: SessionStore counts their descendants as Mochi's own.
    static var helperPids: [pid_t] { ([helperPid] + otherHelpers.map(\.pid)).filter { $0 > 1 } }

    /// A test instance's helper ends with it (`--parent`): its sessions are the test's, and nothing of a
    /// test may outlive it. That is any `--debug-control` instance and any socket other than the app's
    /// real one (`<Application Support>/Mochi/ptyd.sock`, Luar's in Luar/). MOCHI_PTYD_SURVIVE=1 opts out, for the check
    /// that sessions survive a killed Mochi (scripts/m6-survive-test.sh). The app's helper is never tied.
    static let tiedToInstance = isTestInstance && ProcessInfo.processInfo.environment["MOCHI_PTYD_SURVIVE"] != "1"

    /// `--debug-control`, or a socket other than the app's. Goes by the base path: the app's second helper
    /// after a logout listens on `ptyd-<session>.sock` and is as real as the first.
    static let isTestInstance: Bool = {
        let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppIdentity.current == .preview ? AppIdentity.mochi.folder : AppIdentity.current.folder).appendingPathComponent(PtydProto.socketName).path
        return CommandLine.arguments.contains("--debug-control") || baseSocketPath != real
    }()

    /// Running mochi-ptyd processes serving `socket` (by name and command line). Bench footprint checks
    /// there is at most one, and none once its instance has exited.
    static func helperPids(socket: String) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard n > 0 else { return [] }
        return pids.prefix(Int(n)).filter { pid in
            guard pid > 0 else { return false }
            var name = [CChar](repeating: 0, count: 64)
            guard proc_name(pid, &name, UInt32(name.count)) > 0, String(cString: name) == AppCopy.helperName,
                  let argv = PtyHost.arguments(pid), let i = argv.firstIndex(of: "--socket"), i + 1 < argv.count else { return false }
            return argv[i + 1] == socket
        }
    }

    /// MOCHI_PTYD_DISCLAIM=1: start the helper as its own responsible process for TCC (see the design
    /// note). Default: it inherits Mochi.
    static let disclaim = ProcessInfo.processInfo.environment["MOCHI_PTYD_DISCLAIM"] == "1"

    // MARK: Connections

    /// A socket that has exchanged hellos, in blocking mode with timeouts.
    struct Connection {
        let fd: Int32
        var reader = FrameReader()
        var fds: [Int32] = []
        var hello: Hello

        func send(_ f: Frame) -> Bool { PtydSocket.writeAll(fd, f.bytes) }

        /// The next reply frame, and the fd that came with it. Other frames before it are skipped.
        mutating func reply() -> (Reply, Int32?)? {
            while let f = PtydSocket.readFrame(fd, &reader, fds: &fds) {
                guard f.kind == Frame.Kind.reply.rawValue else { continue }
                let passed = f.flags & Frame.hasFd != 0 && !fds.isEmpty ? fds.removeFirst() : nil
                guard let r = f.decode(Reply.self) else { if let passed { Darwin.close(passed) }; return nil }
                return (r, passed)
            }
            return nil
        }

        func close() {
            Darwin.close(fd)
            for f in fds { Darwin.close(f) }
        }
    }

    /// Connects and says hello. `launching`: start the helper if nothing listens (then wait up to 5 s).
    /// `socket`: another helper than the current one (never started from here).
    static func connect(launching: Bool, timeout: Double = 1, socket other: String? = nil) -> Connection? {
        let socketPath = other ?? self.socketPath
        if let c = connectOnce(launching: launching, timeout: timeout, socketPath) { return c }
        // It was just leaving (idle for its 2 s) when we got through: start the next one.
        guard launching, !PtydSocket.isServed(socketPath) else { return nil }
        return connectOnce(launching: true, timeout: timeout, socketPath)
    }

    private static func connectOnce(launching: Bool, timeout: Double, _ socketPath: String) -> Connection? {
        var fd = PtydSocket.connect(socketPath)
        if fd == nil, launching, launchHelper() {
            // (Milliseconds, normally. On a Mac that is swapping, waiting beats a session that ends with Mochi.)
            let deadline = Date().addingTimeInterval(5)
            while fd == nil, Date() < deadline {
                usleep(5_000)
                fd = PtydSocket.connect(socketPath)
            }
        }
        guard let fd else { return nil }
        PtydSocket.setTimeout(fd, seconds: timeout)
        var c = Connection(fd: fd, hello: Hello())
        guard c.send(Frame(.hello, json: Hello(build: PtydProto.helperBuild))),
              let f = PtydSocket.readFrame(fd, &c.reader, fds: &c.fds), f.kind == Frame.Kind.hello.rawValue,
              let h = f.decode(Hello.self), h.proto == PtydProto.version else {
            c.close()
            return nil
        }
        c.hello = h
        guard socketPath == self.socketPath else { return c }
        pidBox.withLock { $0 = h.pid }
        holdOnce()
        return c
    }

    /// One request on its own connection.
    static func request(_ r: Request, launching: Bool = false, timeout: Double = 1, socket: String? = nil) -> Reply? {
        guard var c = connect(launching: launching, timeout: timeout, socket: socket) else { return nil }
        defer { c.close() }
        guard c.send(Frame(.request, json: r)), let (reply, fd) = c.reply() else { return nil }
        if let fd { close(fd) }
        return reply
    }

    /// Starts the helper (it detaches itself; this reaps the short-lived copy). Nothing of Mochi's leaks
    /// into it: close-on-exec by default, stdio on /dev/null, a minimal environment.
    static func launchHelper() -> Bool {
        guard let exe = executable else { return false }
        let dir = (socketPath as NSString).deletingLastPathComponent
        let argv = [exe, "--socket", socketPath, "--log", (dir as NSString).appendingPathComponent("ptyd.log"), "--detach"]
            + (tiedToInstance ? ["--parent", String(getpid())] : [])
            + (FileLimit.inherited.map { ["--nofile", String($0)] } ?? [])
        let own = ProcessInfo.processInfo.environment
        var env = ["HOME=\(NSHomeDirectory())", "USER=\(NSUserName())", "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
                   "TMPDIR=\(own["TMPDIR"] ?? NSTemporaryDirectory())", "LANG=en_US.UTF-8",
                   // As Mochi runs (Info.plist LSEnvironment, V15): freed large blocks go back at once (6 vs
                   // 10 MB with ten busy sessions). Shells don't inherit it; Mochi sends their environment.
                   "MallocLargeCache=0"]
        for (k, v) in own where k.hasPrefix("MOCHI_PTYD_") { env.append("\(k)=\(v)") }
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // A clean signal mask: this runs on a dispatch thread, whose blocked signals the helper would keep.
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attr, &mask)
        // Default dispositions too (Mochi ignores SIGTERM to handle it with a dispatch source).
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attr, &all)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        if disclaim { disclaimResponsibility(&attr) }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        let cArgv = argv.map { strdup($0) } + [nil]
        let cEnv = env.map { strdup($0) } + [nil]
        defer { cArgv.forEach { free($0) }; cEnv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, exe, &actions, &attr, cArgv, cEnv) == 0 else { return false }
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        return true
    }

    /// responsibility_spawnattrs_setdisclaim (libsystem, no public header): the child becomes its own
    /// responsible process for TCC instead of inheriting Mochi.
    private static func disclaimResponsibility(_ attr: inout posix_spawnattr_t?) {
        typealias Fn = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else { return }
        _ = unsafeBitCast(sym, to: Fn.self)(&attr, 1)
    }

    // MARK: The connection Mochi holds

    private static let held = OSAllocatedUnfairLock<Int32>(initialState: -1)

    /// The helper exits when it has neither sessions nor connections; while Mochi runs it keeps one idle
    /// connection, so a new session never waits for a helper start. Closed by the kernel when Mochi exits.
    private static func holdOnce() {
        let claimed = held.withLock { fd -> Bool in
            guard fd == -1 else { return false }
            fd = -2
            return true
        }
        guard claimed else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let fd = PtydSocket.connect(socketPath) else { held.withLock { $0 = -1 }; return }
            var c = Connection(fd: fd, hello: Hello())
            PtydSocket.setTimeout(fd, seconds: 1)
            guard c.send(Frame(.hello, json: Hello())), PtydSocket.readFrame(fd, &c.reader, fds: &c.fds) != nil else {
                c.close(); held.withLock { $0 = -1 }; return
            }
            held.withLock { $0 = fd }
            // Watch it: when the helper goes away (it exited idle, or was replaced), hold the next one.
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .utility))
            src.setEventHandler {
                var b = [UInt8](repeating: 0, count: 256)
                if read(fd, &b, b.count) <= 0 { src.cancel() }
            }
            src.setCancelHandler {
                close(fd)
                held.withLock { $0 = -1 }
            }
            src.resume()
            heldSource = src
        }
    }
    nonisolated(unsafe) private static var heldSource: DispatchSourceRead?

    // MARK: Upgrades and permissions

    /// After launch settles: a helper older than this Mochi's is replaced only when it hosts no session
    /// (spec 7.1: Mochi updates never restart a helper with sessions; it keeps using it, protocol 1 is
    /// stable). Then asks the helper how macOS sees it (Full Disk Access), once per Mochi run.
    static func checkAfterLaunch(probe: @escaping @Sendable (Reply) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            guard var c = connect(launching: false) else { return }
            defer { c.close() }
            if c.hello.build < PtydProto.helperBuild {
                // Spawns wait while the helper is looked at and leaves: one that got in between would die with it.
                spawnGate.lock()
                defer { spawnGate.unlock() }
                guard case .value(let r) = ask(Request(op: "list")), let all = r.sessions else { return }   // no answer: not now
                let live = all.filter { $0.alive && $0.role != "spare" && !isGhost($0) }
                if live.isEmpty {
                    var r = Request(op: "shutdown")
                    // Never forced: it refuses if a session got in after all (a spare just adopted), and if
                    // it holds ghosts (`replaceGhostHelper` deals with those at launch).
                    r.force = false
                    let pid = c.hello.pid
                    guard request(r)?.ok == true else { return }
                    for _ in 0..<100 where !isGone(pid) { usleep(10_000) }
                    NSLog("mochi: replaced mochi-ptyd build \(c.hello.build) (no sessions); the next session starts build \(PtydProto.helperBuild)")
                    return
                }
                NSLog("mochi: mochi-ptyd build \(c.hello.build) keeps \(live.count) session(s); build \(PtydProto.helperBuild) waits until it has none")
            }
            guard c.send(Frame(.request, json: Request(op: "probe"))), let (reply, fd) = c.reply() else { return }
            if let fd { close(fd) }
            probe(reply)
        }
    }

    /// Held while a session is spawned, and while an outdated helper is replaced.
    static let spawnGate = NSLock()

    /// Bench: ends a child instance's helper and everything in it (those sessions were the bench's own).
    static func forceShutdown(socket path: String) {
        guard let fd = PtydSocket.connect(path) else { return }
        PtydSocket.setTimeout(fd, seconds: 1)
        var c = Connection(fd: fd, hello: Hello())
        defer { c.close() }
        var r = Request(op: "shutdown")
        r.force = true
        guard c.send(Frame(.hello, json: Hello())), PtydSocket.readFrame(fd, &c.reader, fds: &c.fds) != nil,
              c.send(Frame(.request, json: r)) else { return }
        _ = c.reply()
    }

    /// `ptyd …` debug command: list | stats | probe.
    static func debug(_ arg: String) -> String {
        guard let r = request(Request(op: arg.isEmpty ? "list" : arg)) else { return "no helper at \(socketPath)" }
        var lines = ["helper pid=\(helperPid) ok=\(r.ok)\(r.error.map { " error=\($0)" } ?? "") build=\(r.build.map(String.init) ?? "-") enabled=\(enabled) exe=\(executable ?? "none")"]
        var files = rlimit()
        getrlimit(RLIMIT_NOFILE, &files)
        lines.append("mochi nofile=\(files.rlim_cur) sessions get \(FileLimit.inherited.map(String.init) ?? "the same")")
        if let f = r.footprint { lines.append(String(format: "footprint=%.1fMB rings=%.1fKB", Double(f) / 1_048_576, Double(r.ringTotal ?? 0) / 1024)) }
        if let fda = r.fda { lines.append("fda=\(fda) responsible=\(r.responsiblePid.map(String.init) ?? "-") \(r.responsiblePath ?? "")") }
        for h in otherHelpers {
            let n = request(Request(op: "list"), socket: h.socket)?.sessions?.count ?? -1
            lines.append("\(h.foreign ? "foreign" : "also") pid=\(h.pid) session=\(h.session.map(String.init) ?? "-") sessions=\(n) \(h.socket)")
        }
        for s in r.sessions ?? [] {
            lines.append("\(s.id.prefix(8)) \(s.role) pid=\(s.pid) alive=\(s.alive) exit=\(s.exitCode.map(String.init) ?? "-") ring=\(s.ringBytes) attached=\(s.attached) \(s.cols)x\(s.rows) \(s.meta["kind"] ?? "") \(s.meta["cwd"] ?? "")")
        }
        return lines.joined(separator: "\n")
    }
}

/// A session in mochi-ptyd (M6). Output and lifecycle arrive on this channel's socket, read by its own
/// thread (parsing happens there, like SwiftTerm's IO thread for a local pty); input, resize and termios go
/// straight to the pty through the master fd the helper passed over (SCM_RIGHTS), so a keystroke takes no
/// extra hop. Closing the socket (Mochi quits or crashes) leaves the session running; only `terminate()`
/// (an explicit close) ends it.
final class HelperPtyChannel: PtyChannel, @unchecked Sendable {
    struct State {
        var id: String
        var pid: pid_t
        var running: Bool
        /// The stream ended without the session's exit: the helper went away, or let go of this connection. The
        /// session may well still run.
        var cutOff = false
    }
    private let state: OSAllocatedUnfairLock<State>
    private let fd: Int32
    private let master: Int32
    private let writer: DispatchIO?
    private let writeQueue = DispatchQueue(label: "mochi.ptyd.input", qos: .userInteractive)
    private let writeLock = NSLock()
    private var pump: Pump?
    /// The meta the session was spawned with (kind, cwd, configDir), from `attach`.
    let meta: [String: String]
    let exitedAtAttach: Bool

    private init(conn: Ptyd.Connection, reply: Reply, master: Int32?, sink: PtyChannelSink) {
        fd = conn.fd
        self.master = master ?? -1
        meta = reply.meta ?? [:]
        exitedAtAttach = reply.exited == true
        let st = OSAllocatedUnfairLock(initialState: State(id: reply.id ?? "", pid: reply.pid ?? 0, running: reply.exited != true))
        state = st
        pump = Pump(fd: conn.fd, reader: conn.reader, fds: conn.fds, state: st, sink: sink)
        if let m = master {
            writer = DispatchIO(type: .stream, fileDescriptor: m, queue: .global(qos: .userInteractive)) { _ in close(m) }
        } else {
            writer = nil
        }
    }

    deinit {
        // Wakes the reading thread, which closes the socket on its way out (the helper sees a detach).
        if let pump, pump.started { pump.whileOpen { shutdown($0, SHUT_RDWR) } } else { close(fd) }
        writer?.close(flags: .stop)
    }

    /// Starts a new session in the helper (starting the helper if needed). Blocking: off main. nil when it
    /// certainly has no such session: it couldn't be reached, or it refused (the caller falls back to a local pty).
    /// Once the request is out there is no giving up on it: a helper that is only slow will get to it, and a local
    /// session started meanwhile would be a second one.
    static func spawn(id: String, role: String, spawn: PtyHost.Spawn, size: winsize, meta: [String: String], sink: PtyChannelSink) -> HelperPtyChannel? {
        Ptyd.spawnGate.lock()
        defer { Ptyd.spawnGate.unlock() }
        var r = Request(op: "spawn")
        r.id = id
        r.role = role
        r.env = spawn.environment
        r.cwd = spawn.cwd
        r.cols = Int(size.ws_col)
        r.rows = Int(size.ws_row)
        r.meta = meta
        for _ in 0..<2 {
            // Not a word from it yet, or the request didn't go out whole: it can't have started anything.
            guard var c = Ptyd.connect(launching: true, timeout: 5) else { return nil }
            let what = c.hello.build < 3 ? FileMask.put(spawn) : spawn
            r.exe = what.executable
            r.args = what.args
            r.argv0 = what.execName
            guard c.send(Frame(.request, json: r)) else { c.close(); return nil }
            var answer = c.reply()
            while answer == nil, !PtydSocket.isClosed(c.fd) { answer = c.reply() }
            if let (reply, master) = answer {
                guard reply.ok else { c.close(); return nil }
                return HelperPtyChannel(conn: c, reply: reply, master: master, sink: sink)
            }
            // It hung up without a word. If it is gone, so is whatever it started: ask the next one. If it isn't,
            // the session may exist: only once it has confirmed the end of that one may another start.
            c.close()
            if case .value = Ptyd.end(id, patience: .infinity) { return nil }
        }
        return nil
    }

    enum Attached {
        case attached(HelperPtyChannel)
        /// The helper's own word: it has no such session (any more).
        case noSession
        /// No helper serves the socket.
        case nobody
        /// No answer; the session may well be running.
        case silent
    }

    /// Attaches to a running (or ended, not yet closed) session: its ring is replayed, then live output.
    static func attach(id: String, timeout: Double, sink: PtyChannelSink) -> Attached {
        let path = Ptyd.socket(forSession: id)
        var r = Request(op: "attach")
        r.id = id
        r.lines = MochiSettings.scrollbackLines
        if var c = Ptyd.connect(launching: false, timeout: timeout, socket: path) {
            if c.send(Frame(.request, json: r)), let (reply, master) = c.reply() {
                if reply.ok { return .attached(HelperPtyChannel(conn: c, reply: reply, master: master, sink: sink)) }
                c.close()
                return .noSession
            }
            c.close()
        }
        return PtydSocket.isServed(path) ? .silent : .nobody
    }

    /// Starts reading the socket (call after the channel is installed where output goes).
    func start() {
        PtydSocket.setTimeout(fd, seconds: 0)
        guard let pump, !pump.started else { return }
        pump.started = true
        let t = Thread { pump.run() }
        t.name = "mochi-ptyd-session"
        // SwiftTerm parses on this thread (deep in debug builds): room to spare, like a main thread.
        t.stackSize = 4 << 20
        t.qualityOfService = .userInteractive
        t.start()
    }

    var shellPid: pid_t { state.withLock { $0.pid } }
    var masterFd: Int32 { state.withLock { $0.running } ? master : -1 }
    var running: Bool { state.withLock { $0.running } }
    var cutOff: Bool { state.withLock { $0.cutOff } }
    var helperSessionId: String? { state.withLock { $0.id } }

    func send(_ bytes: ArraySlice<UInt8>) {
        guard !bytes.isEmpty else { return }
        if let writer {
            bytes.withUnsafeBytes { writer.write(offset: 0, data: DispatchData(bytes: $0), queue: writeQueue) { _, _, _ in } }
        } else {
            write(Frame(.input, payload: Array(bytes)))
        }
    }

    func setWindowSize(_ ws: winsize) -> Bool {
        if let have = windowSize(), have.ws_col == ws.ws_col, have.ws_row == ws.ws_row,
           have.ws_xpixel == ws.ws_xpixel, have.ws_ypixel == ws.ws_ypixel { return false }
        if master >= 0 {
            var size = ws
            return ioctl(master, TIOCSWINSZ, &size) == 0
        }
        write(Frame(.resize, json: ResizeInfo(cols: Int(ws.ws_col), rows: Int(ws.ws_row), xpx: Int(ws.ws_xpixel), ypx: Int(ws.ws_ypixel))))
        return true
    }

    func windowSize() -> winsize? {
        guard master >= 0 else { return nil }
        var ws = winsize()
        return ioctl(master, TIOCGWINSZ, &ws) == 0 ? ws : nil
    }

    /// Explicit close: the helper ends the process tree (SIGHUP, SIGKILL after 5 s) and frees the session.
    func terminate() {
        var r = Request(op: "kill")
        r.id = helperSessionId
        write(Frame(.request, json: r))
    }

    /// A spare became a tab: the session takes the tab's id and is no longer tied to this connection.
    func adopt(newId: String, meta: [String: String]) {
        var r = Request(op: "adopt")
        r.id = helperSessionId
        r.newId = newId
        r.role = "tab"
        r.meta = meta
        write(Frame(.request, json: r))
        state.withLock { $0.id = newId }
    }

    /// Small control frames, in order, from any thread (a blocking socket; a few hundred bytes).
    private func write(_ f: Frame) {
        writeLock.lock()
        defer { writeLock.unlock() }
        if let pump, pump.started { pump.whileOpen { PtydSocket.writeAll($0, f.bytes) } } else { PtydSocket.writeAll(fd, f.bytes) }
    }
}

/// Reads one session's socket on its own thread: output is fed (parsed) here, lifecycle goes to main.
/// Holds no reference to the channel, so the channel can go away; its deinit shuts the socket down,
/// which ends this loop.
private final class Pump: @unchecked Sendable {
    let fd: Int32
    var reader: FrameReader
    var fds: [Int32]
    let state: OSAllocatedUnfairLock<HelperPtyChannel.State>
    weak var sink: PtyChannelSink?
    var started = false
    /// The socket is closed here when its stream ends, and the system gives its number to the next one that is opened: a
    /// channel that is let go of only later must not shut that one down, or write into it.
    private let gate = NSLock()
    private var closed = false
    func whileOpen(_ work: (Int32) -> Void) {
        gate.lock()
        defer { gate.unlock() }
        if !closed { work(fd) }
    }
    private var replayed = 0
    /// Two replays are parsed at a time: at launch every tab has one, up to 4 MB long, and ten threads on them at
    /// once would take the processor from the window coming up. The tab on screen attaches first, so it goes first.
    private static let replaySlots = DispatchSemaphore(value: 2)
    private var hasSlot = false
    private func giveSlotBack() {
        guard hasSlot else { return }
        hasSlot = false
        Self.replaySlots.signal()
    }
    private var exitSeen = false

    init(fd: Int32, reader: FrameReader, fds: [Int32], state: OSAllocatedUnfairLock<HelperPtyChannel.State>, sink: PtyChannelSink) {
        self.fd = fd
        self.reader = reader
        self.fds = fds
        self.state = state
        self.sink = sink
    }

    func run() {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        drain()   // frames that arrived with the reply
        while !reader.broken {
            let n = buffer.withUnsafeMutableBytes { PtydSocket.receive(fd, $0, fds: &fds) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            buffer.withUnsafeBytes { reader.append(UnsafeRawBufferPointer(rebasing: $0.prefix(n))) }
            drain()
        }
        giveSlotBack()
        ended()
        gate.lock()
        closed = true
        close(fd)
        gate.unlock()
        for f in fds { close(f) }
    }

    /// Output frames that arrived together are fed as one batch (the helper sends one per pty read, often
    /// a few hundred bytes), like SwiftTerm's own reader gathers a local pty's reads.
    private var batch: [UInt8] = []

    private func flushBatch() {
        guard !batch.isEmpty else { return }
        sink?.ptyOutput(batch[...])
        batch.removeAll(keepingCapacity: batch.capacity <= 256 * 1024)
    }

    private func drain() {
        while let f = reader.next() {
            switch Frame.Kind(rawValue: f.kind) {
            case .output?:
                batch += f.payload
            case .replay?:
                if !hasSlot { Self.replaySlots.wait(); hasSlot = true }
                replayed += f.payload.count
                batch += f.payload
            case .replayEnd?:
                flushBatch()
                giveSlotBack()
                let n = replayed
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.sink?.ptyReplayDone(bytes: n) } }
            case .exit?:
                flushBatch()
                guard !exitSeen else { break }
                exitSeen = true
                let info = f.decode(ExitInfo.self)
                state.withLock { $0.running = false }
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.sink?.ptyExited(info?.code) } }
            default:
                // Replies to kill/adopt: nothing to do. Any descriptor that came along is not wanted.
                if f.flags & Frame.hasFd != 0, !fds.isEmpty { close(fds.removeFirst()) }
            }
            if batch.count >= 256 * 1024 { flushBatch() }
        }
        flushBatch()
    }

    /// The socket closed without an exit: the helper went away, another Mochi took the session over, or
    /// the tab is being closed (then nobody is listening any more).
    private func ended() {
        guard !exitSeen else { return }
        exitSeen = true
        state.withLock { $0.running = false; $0.cutOff = true }
        guard let sink else { return }
        sink.ptyOutput(Array("\r\n[Lost the connection to \(AppName.shown)'s session helper.]\r\n".utf8)[...])
        DispatchQueue.main.async { [weak sink] in MainActor.assumeIsolated { sink?.ptyExited(nil) } }
    }
}
