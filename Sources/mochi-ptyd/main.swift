import Darwin
import Dispatch
import Foundation
import PtydProto

// mochi-ptyd: owns Mochi's terminals so they outlive Mochi (spec 7.1 "M6 detail", docs/M6-design.md).
//
//   mochi-ptyd --socket <path> [--log <path>] [--detach] [--parent <pid>] [--nofile <n>]
//
// Mochi starts it on demand with --detach: that copy starts the real one in a new session and exits at
// once, so the helper is reparented to launchd, not under Mochi (and survives it). It takes a lock next to
// the socket (a second copy exits) and serves until it has neither sessions nor connections. No AppKit,
// no timers: dispatch sources only.
//
// --parent: a test instance's helper (Mochi passes its own pid when it is a `--debug-control` instance or
// uses a socket other than the app's): when that process exits, the helper ends its sessions and quits,
// so no test shell outlives its instance. The app's own helper gets no --parent and keeps its sessions.
//
// --nofile: the soft open-file limit sessions get. Mochi raises its own (FileLimit), the helper inherits
// that, and shells must still start with the limit macOS gives an app's children.
//
// Logout does not end the helper: it is no app and no launchd job of the login session, so nothing signals
// it, and it lives on in a session whose keychain and window server are gone. Mochi notices (LoginSession)
// and starts new sessions in another helper; this one serves what it has and exits after the last one.

// Whoever started us may have had signals blocked (a dispatch worker thread): take a clean mask, so
// SIGTERM (shutdown, `kill`) ends the helper as it should…
var cleanMask = sigset_t()
sigemptyset(&cleanMask)
sigprocmask(SIG_SETMASK, &cleanMask, nil)
// …and default dispositions: an app that handles SIGTERM with a dispatch source ignores it, and ignored
// signals survive exec.
for sig in [SIGTERM, SIGINT, SIGQUIT, SIGHUP] { signal(sig, SIG_DFL) }

var socketPath: String?
var logPath: String?
var detach = false
var parentPid: pid_t = 0
var args = CommandLine.arguments.dropFirst().makeIterator()
while let a = args.next() {
    switch a {
    case "--socket": socketPath = args.next()
    case "--log": logPath = args.next()
    case "--detach": detach = true
    case "--parent": parentPid = args.next().flatMap { pid_t($0) } ?? 0
    case "--nofile": Spawner.fileLimit = args.next().flatMap { rlim_t($0) }
    case "--version": print("mochi-ptyd proto \(PtydProto.version) build \(PtydProto.helperBuild)"); exit(0)
    default: break
    }
}
guard let socketPath, PtydSocket.address(socketPath) != nil else {
    FileHandle.standardError.write("mochi-ptyd: --socket <path> (under 104 bytes) is required\n".data(using: .utf8)!)
    exit(64)
}

if detach {
    // Start the real helper in its own session and return at once (Mochi reaps this copy).
    var buf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(getpid(), &buf, UInt32(buf.count)) > 0 else { exit(71) }
    let exe = String(cString: buf)
    let argv = [exe] + CommandLine.arguments.dropFirst().filter { $0 != "--detach" }
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK))
    posix_spawnattr_setsigmask(&attr, &cleanMask)
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    let cArgs = argv.map { strdup($0) } + [nil]
    var pid: pid_t = 0
    let r = posix_spawn(&pid, exe, &actions, &attr, cArgs, environ)
    exit(r == 0 ? 0 : 71)
}
// The helper's own files (socket, lock, log) are for this person only. What a session makes is the person's business: it
// gets the mask the helper was started with, or every file Claude writes and every checkout would be unreadable to others.
Spawner.mask = umask(0o077)
chdir("/")
// stdin/stdout/stderr: /dev/null, or the log file (the support folder rotates *.log at 1 MB).
let devnull = open("/dev/null", O_RDWR)
if devnull >= 0 { dup2(devnull, 0) }
do {
    var out = devnull
    if let logPath {
        let lf = open(logPath, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        if lf >= 0 { out = lf }
    }
    if out >= 0 { dup2(out, 1); dup2(out, 2) }
    if out > 2 && out != devnull { close(out) }
}
if devnull > 2 { close(devnull) }

// Mochi may have been in the background band (App Nap) when it started us; shells inherit our band, and
// new sessions must start at full speed (spec 9b.6). SessionPriority lowers hidden tabs itself.
setpriority(PRIO_DARWIN_PROCESS, 0, 0)
signal(SIGPIPE, SIG_IGN)

let appSupport = NSHomeDirectory() + "/Library/Application Support/"
Probe.isTest = !["Mochi/", "Luar/"].contains { socketPath.hasPrefix(appSupport + $0) }

// One helper per socket.
let lockFd = open(socketPath + ".lock", O_RDWR | O_CREAT, 0o600)
guard lockFd >= 0, flock(lockFd, LOCK_EX | LOCK_NB) == 0 else {
    Log.line("another helper holds the lock; exiting")
    exit(0)
}
PtydSocket.setCloexec(lockFd)

unlink(socketPath)
let listenFd = socket(AF_UNIX, SOCK_STREAM, 0)
guard listenFd >= 0, var addr = PtydSocket.address(socketPath) else { exit(71) }
PtydSocket.setCloexec(listenFd)
let bound = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listenFd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
}
guard bound == 0, chmod(socketPath, 0o600) == 0, Darwin.listen(listenFd, 16) == 0 else {
    Log.line("bind/listen failed on \(socketPath): errno \(errno)")
    exit(71)
}
PtydSocket.setNonblocking(listenFd)
Log.line("start pid=\(getpid()) proto=\(PtydProto.version) build=\(PtydProto.helperBuild) socket=\(socketPath)\(parentPid > 0 ? " parent=\(parentPid)" : "")")

// A helper that is told to quit says so, and by whom, before it goes (one vanished on 2026-12-21 without a
// trace). The handler only notes the sender and writes to a pipe; a source off the server queue logs the line
// and lets the signal do its normal work, so a busy server can't hold it up.
nonisolated(unsafe) var signalSender: pid_t = 0
nonisolated(unsafe) var signalWriteFd: Int32 = -1
var signalSource: DispatchSourceRead?
var signalPipe: [Int32] = [-1, -1]
if pipe(&signalPipe) == 0 {
    signalPipe.forEach { PtydSocket.setCloexec($0) }
    let readFd = signalPipe[0]
    signalWriteFd = signalPipe[1]
    let src = DispatchSource.makeReadSource(fileDescriptor: readFd, queue: .global(qos: .utility))
    src.setEventHandler {
        var sig: UInt8 = 0
        guard read(readFd, &sig, 1) == 1 else { return }
        var name = [CChar](repeating: 0, count: 64)
        let known = signalSender > 0 && proc_name(signalSender, &name, UInt32(name.count)) > 0
        Log.line("signal \(sig) from pid \(signalSender)\(known ? " (\(String(cString: name)))" : ""): exiting")
        signal(Int32(sig), SIG_DFL)
        kill(getpid(), Int32(sig))
    }
    src.resume()
    signalSource = src
    var act = sigaction()
    act.sa_flags = SA_SIGINFO
    act.__sigaction_u.__sa_sigaction = { sig, info, _ in
        let saved = errno
        signalSender = info?.pointee.si_pid ?? 0
        var b = UInt8(truncatingIfNeeded: sig)
        _ = write(signalWriteFd, &b, 1)
        errno = saved
    }
    for sig in [SIGTERM, SIGINT, SIGHUP] { sigaction(sig, &act, nil) }
}

let server = Server()
server.listen(on: listenFd)
server.queue.async {
    if parentPid > 1 { server.watchParent(parentPid) }
    // Started but never used (whoever started it went away first): don't linger.
    server.exitIfIdle(after: Server.startGrace)
}
dispatchMain()
