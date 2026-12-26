import Darwin
import Dispatch
import Foundation
import PtydProto

/// The helper's state: sessions and connections, all on one serial queue (no locks). Dispatch sources
/// only: nothing runs while no pty prints and no client talks.
final class Server {
    let queue = DispatchQueue(label: "mochi.ptyd", qos: .userInteractive)
    private(set) var sessions: [String: Session] = [:]
    private var conns: [ObjectIdentifier: Conn] = [:]
    private var listenSource: DispatchSourceRead?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var ringTotal = 0

    /// Ring caps (docs/M6-design.md): output kept per session, the memory it may take there, and the memory of all
    /// rings together. MOCHI_PTYD_RING_KB overrides the first (tests).
    let outputCap: Int = ProcessInfo.processInfo.environment["MOCHI_PTYD_RING_KB"].flatMap(Int.init).map { $0 * 1024 } ?? 4 << 20
    let storedCap = 2 << 20
    let ringTotalCap = 24 << 20
    let ringCapUnderPressure = 256 << 10

    func listen(on fd: Int32) {
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { return }
                PtydSocket.setCloexec(c)
                guard PtydSocket.peerIsSameUser(c) else { close(c); continue }
                self?.add(Conn(server: self!, fd: c))
            }
        }
        src.resume()
        listenSource = src
        let mp = DispatchSource.makeMemoryPressureSource(eventMask: [.critical], queue: queue)
        mp.setEventHandler { [weak self] in self?.underPressure() }
        mp.resume()
        pressureSource = mp
    }

    private func add(_ c: Conn) {
        conns[ObjectIdentifier(c)] = c
        c.start()
    }

    func connClosed(_ c: Conn) {
        conns[ObjectIdentifier(c)] = nil
        let key = ObjectIdentifier(c)
        for s in sessions.values {
            if s.client === c {
                s.client = nil
                s.resumeReading()
                // An ended session whose end this client has seen (a tab Mochi closed, or Mochi gone):
                // nothing left to show anyone.
                if !s.alive { drop(s); continue }
            }
            // A spare is Mochi's idle shell, not a user session: it ends with the Mochi that made it.
            if s.role == "spare", s.owner == key {
                if s.alive { s.terminate(grace: 1) } else { drop(s) }
            }
        }
        exitIfIdle()
    }

    func sessionEnded(_ s: Session) {
        // An explicitly closed session, or a spare, has nobody to show its end to.
        if s.closing || s.role == "spare" { drop(s) }
        exitIfIdle()
    }

    private func drop(_ s: Session) {
        s.dispose()
        ringTotal -= s.ring.stored
        s.ring.close()
        if sessions[s.id] === s { sessions[s.id] = nil }
        Log.line("drop \(s.id)")
        exitIfIdle()
    }

    /// How long a helper with no sessions and no connections stays (a client that reconnects at once, as
    /// Mochi does between a `list` and a `spawn`, finds it still there), and how long a new one waits for
    /// its first client.
    static let idleGrace = 2.0
    static let startGrace = 10.0
    private var idleCheckPending = false

    /// No sessions and nobody connected (still so after the grace): nothing to keep. Mochi starts a new
    /// helper on demand.
    func exitIfIdle(after grace: Double = Server.idleGrace) {
        guard sessions.isEmpty, conns.isEmpty, !idleCheckPending else { return }
        idleCheckPending = true
        queue.asyncAfter(deadline: .now() + grace) { [weak self] in
            guard let self else { return }
            self.idleCheckPending = false
            guard self.sessions.isEmpty, self.conns.isEmpty else { return }
            Log.line("idle, exiting")
            exit(0)
        }
    }

    // MARK: Test instances

    private var parentSource: DispatchSourceProcess?
    private var ending = false

    /// `--parent`: this helper belongs to a test instance. When that process exits (quit, crash, SIGKILL),
    /// its sessions end with it (SIGHUP to their process groups, SIGKILL after 1 s) and the helper quits.
    func watchParent(_ pid: pid_t) {
        let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        src.setEventHandler { [weak self] in self?.parentExited(pid) }
        src.resume()
        parentSource = src
        // Gone before the source was armed: it would never fire.
        if kill(pid, 0) != 0 && errno == ESRCH { parentExited(pid) }
    }

    private func parentExited(_ pid: pid_t) {
        guard !ending else { return }
        ending = true
        parentSource?.cancel()
        listenSource?.cancel()   // nobody new attaches to sessions that are ending
        let live = sessions.values.filter(\.alive)
        Log.line("instance \(pid) exited: ending \(live.count) session(s) and quitting")
        for s in live { s.terminate(grace: 1) }
        // After terminate's SIGKILL follow-up (1 s) has run.
        queue.asyncAfter(deadline: .now() + (live.isEmpty ? 0 : 1.3)) { exit(0) }
    }

    // MARK: Rings

    /// A ring takes `delta` bytes more (or less) memory. Over the total cap, the largest ring gives back first, a
    /// chunk at a time (and says so here).
    func ringChanged(by delta: Int) {
        ringTotal += delta
        guard delta > 0 else { return }
        while ringTotal > ringTotalCap, let big = sessions.values.max(by: { $0.ring.stored < $1.ring.stored }), big.ring.chunks.count > 1 {
            big.ring.trim(toStored: big.ring.stored - 1)
        }
    }

    private func underPressure() {
        for s in sessions.values { s.ring.trim(toStored: ringCapUnderPressure) }
        malloc_zone_pressure_relief(nil, 0)
        Log.line("memory pressure: rings trimmed to \(ringTotal) bytes")
    }

    // MARK: Requests

    func handle(_ req: Request, from c: Conn) {
        switch req.op {
        case "spawn": spawn(req, c)
        case "attach": attach(req, c)
        case "detach":
            if let s = c.session, s.client === c { s.client = nil; if !s.alive { drop(s) } }
            c.session = nil
            c.reply(Reply(ok: true))
        case "list":
            var r = Reply(ok: true)
            // One being closed is over for everyone: a Mochi that restarts now must not bring it back.
            r.sessions = sessions.values.filter { !$0.closing }.sorted { $0.startedAt < $1.startedAt }.map(\.info)
            r.pid = getpid()
            r.build = PtydProto.helperBuild
            c.reply(r)
        case "adopt":
            guard let id = req.id, let s = sessions[id], let newId = req.newId, sessions[newId] == nil else {
                c.reply(Reply(ok: false, error: "no such session")); return
            }
            sessions[id] = nil
            s.id = newId
            s.role = req.role ?? "tab"
            s.owner = nil
            if let m = req.meta { s.meta = m }
            sessions[newId] = s
            Log.line("adopt \(id) -> \(newId)")
            c.reply(Reply(ok: true))
        case "kill":
            guard let id = req.id, let s = sessions[id] else { c.reply(Reply(ok: false, error: "no such session")); return }
            Log.line("kill \(id) (explicit close)")
            if s.alive { s.terminate(grace: 5) } else { drop(s) }
            c.reply(Reply(ok: true))
        case "probe":
            var r = Reply(ok: true)
            r.fda = Probe.fullDiskAccess()
            let resp = Probe.responsible()
            r.responsiblePid = resp.pid
            r.responsiblePath = resp.path
            r.pid = getpid()
            c.reply(r)
        case "folder":
            // Off the queue: a folder on a dead network volume can hang for good, and only this answer may.
            let path = req.cwd ?? "/"
            DispatchQueue.global(qos: .userInitiated).async { [queue] in
                let seen = Probe.folder(path)
                queue.async {
                    var r = Reply(ok: true)
                    r.folder = seen
                    c.reply(r)
                }
            }
        case "stats":
            var r = Reply(ok: true)
            r.footprint = Probe.footprint()
            r.ringTotal = ringTotal
            r.pid = getpid()
            r.build = PtydProto.helperBuild
            r.sessions = sessions.values.map(\.info)
            c.reply(r)
        case "shutdown":
            let tabs = sessions.values.filter { $0.alive && $0.role != "spare" }
            guard tabs.isEmpty || req.force == true else {
                c.reply(Reply(ok: false, error: "\(tabs.count) session(s) running")); return
            }
            c.reply(Reply(ok: true))
            Log.line("shutdown requested")
            for s in sessions.values where s.alive { s.terminate(grace: 1) }
            queue.asyncAfter(deadline: .now() + 0.2) { exit(0) }
        default:
            c.reply(Reply(ok: false, error: "unknown op \(req.op)"))
        }
    }

    private func spawn(_ req: Request, _ c: Conn) {
        guard let id = req.id, sessions[id] == nil, let exe = req.exe else {
            c.reply(Reply(ok: false, error: "bad spawn")); return
        }
        let argv = [req.argv0 ?? exe] + (req.args ?? [])
        let cols = req.cols ?? 80, rows = req.rows ?? 24
        guard let (pid, master) = Spawner.spawn(exe: exe, argv: argv, env: req.env ?? [], cwd: req.cwd ?? "/", cols: cols, rows: rows) else {
            c.reply(Reply(ok: false, error: "forkpty failed: errno \(errno)")); return
        }
        let s = Session(server: self, id: id, role: req.role ?? "tab", meta: req.meta ?? [:], pid: pid, master: master, cols: cols, rows: rows)
        if s.role == "spare" { s.owner = ObjectIdentifier(c) }
        sessions[id] = s
        Log.line("spawn \(id) role=\(s.role) pid=\(pid)")
        var r = Reply(ok: true)
        r.id = id
        r.pid = pid
        c.attach(s, reply: r, replay: false)
        s.start()
    }

    private func attach(_ req: Request, _ c: Conn) {
        guard let id = req.id, let s = sessions[id], !s.closing else { c.reply(Reply(ok: false, error: "no such session")); return }
        // A second client takes the session over; the first one's stream ends.
        if let old = s.client, old !== c { s.client = nil; old.session = nil; old.close() }
        var r = Reply(ok: true)
        r.id = id
        r.pid = s.pid
        r.exited = !s.alive
        r.meta = s.meta
        let sent = c.attach(s, reply: r, replay: true, lines: req.lines ?? 10_000)
        Log.line("attach \(id) replay=\(sent) kept=\(s.ring.count) memory=\(s.ring.stored)")
        if !s.alive { c.sendExit(s.exit!) }
    }
}

/// One client connection. Starts with `hello`, then requests; after spawn/attach it also carries the
/// session's stream. Writes never block: what the socket won't take waits in `out` (capped).
final class Conn {
    private unowned let server: Server
    let fd: Int32
    private var reader = FrameReader()
    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var writeArmed = false
    private var out: [(bytes: [UInt8], off: Int, fd: Int32)] = []
    private var outBytes = 0
    private var greeted = false
    private var closed = false
    weak var session: Session?

    /// Bytes waiting for the socket, or behind a replay. Sessions stop reading their pty above Session.highWater.
    var pending: Int { outBytes + heldBytes }

    /// A replay on its way: made ready a chunk at a time as the client takes it, so that it neither holds up the
    /// other sessions nor takes its whole size in memory. Live output waits behind it.
    private struct Replay {
        var chunks: ArraySlice<Ring.Chunk>
        /// The newest chunk as it was at the attach (it goes on growing; what comes after that is live output).
        var tail: [UInt8]
        var end: ReplayEnd
    }
    private var replay: Replay?
    private var held: [[UInt8]] = []
    private var heldBytes = 0
    /// How much of a replay is made ready ahead of the client.
    private static let replayAhead = 256 << 10
    /// Last resort for a client that stopped reading entirely (backpressure keeps a live one far below).
    static let outCap = 32 << 20

    init(server: Server, fd: Int32) {
        self.server = server
        self.fd = fd
    }

    func start() {
        PtydSocket.setNonblocking(fd)
        PtydSocket.noSigpipe(fd)
        let rs = DispatchSource.makeReadSource(fileDescriptor: fd, queue: server.queue)
        rs.setEventHandler { [weak self] in self?.readable() }
        rs.resume()
        readSource = rs
        let ws = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: server.queue)
        ws.setEventHandler { [weak self] in self?.flush() }
        writeSource = ws
    }

    private static var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    private func readable() {
        var fds: [Int32] = []
        let n = Conn.buffer.withUnsafeMutableBytes { PtydSocket.receive(fd, $0, fds: &fds) }
        for f in fds { Darwin.close(f) }   // clients never send descriptors
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard n > 0 else { close(); return }
        Conn.buffer.withUnsafeBytes { reader.append(UnsafeRawBufferPointer(rebasing: $0.prefix(n))) }
        while let f = reader.next() { handle(f) }
        if reader.broken { close() }
    }

    private func handle(_ f: Frame) {
        if !greeted {
            guard f.kind == Frame.Kind.hello.rawValue, let h = f.decode(Hello.self), h.proto == PtydProto.version else {
                close(); return
            }
            greeted = true
            Probe.stall("hello")
            send(Frame(.hello, json: Hello(session: Probe.loginSession)).bytes)
            return
        }
        switch Frame.Kind(rawValue: f.kind) {
        case .request?:
            guard let req = f.decode(Request.self) else { reply(Reply(ok: false, error: "bad request")); return }
            Probe.stall(req.op)
            server.handle(req, from: self)
        case .input?:
            session?.write(f.payload)
        case .resize?:
            if let r = f.decode(ResizeInfo.self) { session?.resize(r) }
        default:
            break
        }
    }

    func reply(_ r: Reply, fd passFd: Int32 = -1) {
        send(Frame(.reply, json: r, flags: passFd >= 0 ? Frame.hasFd : 0).bytes, fd: passFd)
    }

    /// Becomes the session's client: the reply (with the master fd), then the ring if asked, then live output.
    /// Returns how many bytes of old output that is.
    @discardableResult
    func attach(_ s: Session, reply r: Reply, replay wanted: Bool, lines: Int = 0) -> Int {
        if let old = session, old !== s, old.client === self { old.client = nil }
        session = s
        s.client = self
        reply(r, fd: s.masterFd)
        guard wanted else { return 0 }
        let (prefix, chunks) = s.ring.replay(lines: lines)
        let total = prefix.count + chunks.reduce(0) { $0 + $1.count }
        replay = Replay(chunks: chunks.dropLast(), tail: chunks.last?.bytes ?? [],
                        end: ReplayEnd(bytes: total, dropped: s.ring.dropped + s.ring.count - (total - prefix.count)))
        send(Frame.encode(kind: Frame.Kind.replay.rawValue, payload: prefix[...]))
        return total
    }

    /// The next piece of the replay into the queue; after the last one, what came in meanwhile. False: nothing to add.
    private func refill() -> Bool {
        guard replay != nil, outBytes < Conn.replayAhead else { return false }
        if let c = replay!.chunks.popFirst() {
            enqueue(Frame.encode(kind: Frame.Kind.replay.rawValue, payload: c.bytes[...]))
            return true
        }
        let last = replay!
        replay = nil
        enqueue(Frame.encode(kind: Frame.Kind.replay.rawValue, payload: last.tail[...]))
        enqueue(Frame(.replayEnd, json: last.end).bytes)
        for h in held { enqueue(h) }
        held = []
        heldBytes = 0
        return true
    }

    private func enqueue(_ bytes: [UInt8], fd passFd: Int32 = -1) {
        out.append((bytes, 0, passFd))
        outBytes += bytes.count
    }

    /// Part of the session's stream: after the replay, if one is on its way.
    private func stream(_ bytes: [UInt8]) {
        guard replay != nil else { send(bytes); return }
        held.append(bytes)
        heldBytes += bytes.count
    }

    /// Live output: written straight from the read buffer (header + payload, one writev) when nothing is
    /// queued, so streaming allocates nothing; only what the socket doesn't take is copied into the queue.
    func sendOutput(_ p: UnsafeBufferPointer<UInt8>) {
        guard !closed else { return }
        guard out.isEmpty, replay == nil, let base = p.baseAddress else {
            stream(Frame.encode(kind: Frame.Kind.output.rawValue, payload: ArraySlice(p)))
            return
        }
        let n32 = UInt32(p.count)
        var header: [UInt8] = [UInt8(n32 & 0xFF), UInt8((n32 >> 8) & 0xFF), UInt8((n32 >> 16) & 0xFF), UInt8(n32 >> 24),
                               Frame.Kind.output.rawValue, 0, 0, 0]
        let total = header.count + p.count
        let written: Int = header.withUnsafeMutableBytes { h in
            var iov = [iovec(iov_base: h.baseAddress, iov_len: h.count),
                       iovec(iov_base: UnsafeMutableRawPointer(mutating: base), iov_len: p.count)]
            return writev(fd, &iov, 2)
        }
        if written == total { return }
        if written < 0 && errno != EAGAIN && errno != EINTR { close(); return }
        let done = max(0, written)
        var rest = [UInt8]()
        rest.reserveCapacity(total - done)
        if done < header.count { rest += header[done...]; rest += p } else { rest += p[(done - header.count)...] }
        send(rest)
    }

    func sendExit(_ e: ExitInfo) {
        stream(Frame(.exit, json: e).bytes)
    }

    private func send(_ bytes: [UInt8], fd passFd: Int32 = -1) {
        guard !closed else { return }
        enqueue(bytes, fd: passFd)
        if outBytes > Conn.outCap {
            Log.line("client too far behind (\(outBytes) bytes): dropped")
            close(); return
        }
        flush()
    }

    private func flush() {
        while !out.isEmpty || refill() {
            var item = out[0]
            let n: Int
            if item.fd >= 0 && item.off == 0 {
                n = PtydSocket.sendWithFd(fd, item.bytes, item.fd)
            } else {
                n = item.bytes.withUnsafeBytes { write(fd, $0.baseAddress! + item.off, item.bytes.count - item.off) }
            }
            if n < 0 {
                if errno == EAGAIN || errno == EINTR { break }
                close(); return
            }
            item.off += n
            outBytes -= n
            if item.off >= item.bytes.count { out.removeFirst() } else { out[0] = item }
            _ = refill()
        }
        if out.isEmpty {
            if writeArmed { writeSource?.suspend(); writeArmed = false }
        } else if !writeArmed {
            writeSource?.resume(); writeArmed = true
        }
        if pending < Session.lowWater, let s = session, s.client === self { s.resumeReading() }
    }

    func close() {
        guard !closed else { return }
        closed = true
        // The descriptor is closed once both sources have finished with it (their cancel handlers).
        let fd = self.fd
        let pending = DispatchGroup()
        for src in [readSource as DispatchSourceProtocol?, writeSource] {
            guard let src else { continue }
            pending.enter()
            src.setCancelHandler { pending.leave() }
        }
        pending.notify(queue: server.queue) { Darwin.close(fd) }
        if !writeArmed { writeSource?.resume() }   // a suspended source can't be cancelled cleanly
        readSource?.cancel()
        writeSource?.cancel()
        writeArmed = false
        out = []
        replay = nil
        held = []
        server.connClosed(self)   // detaches it from its session (and drops an ended one)
        session = nil
    }
}
