import Foundation
import Darwin

/// The mochi-ptyd socket protocol (docs/M6-design.md), shared by the helper and Mochi.
///
/// A frame is an 8-byte header — `len:u32 LE | type:u8 | flags:u8 | 0:u16` — then `len` payload bytes.
/// `flags & Frame.hasFd`: one descriptor rides on the frame (SCM_RIGHTS). JSON payloads ignore unknown
/// fields, so version 1 can grow without a bump; `proto` changes only for an incompatible change.
public enum PtydProto {
    /// Incompatible protocol changes only.
    public static let version = 1
    /// Bumped whenever the helper's code changes. Mochi compares the running helper's build with the one
    /// it was built with to know an update is waiting (it never restarts a helper that hosts sessions).
    /// 2: exits are always collected (no ghost sessions), closing sessions aren't listed, `folder`, the
    /// login session in `hello`, children keep the file limit Mochi was started with.
    /// 3: sessions get the person's file mask, not the helper's own.
    public static let helperBuild = 3
    /// Largest payload either side accepts.
    public static let maxPayload = 16 << 20
    /// Socket file name in Mochi's support folder (MOCHI_PTYD_SOCK overrides the whole path).
    public static let socketName = "ptyd.sock"
}

public struct Frame {
    public enum Kind: UInt8 {
        case hello = 0x01, request = 0x02, reply = 0x03
        case output = 0x10, replay = 0x11, replayEnd = 0x12, exit = 0x13
        case input = 0x20, resize = 0x21
    }
    public static let hasFd: UInt8 = 1
    public static let headerSize = 8

    public var kind: UInt8
    public var flags: UInt8
    public var payload: [UInt8]

    public init(_ kind: Kind, flags: UInt8 = 0, payload: [UInt8] = []) {
        self.kind = kind.rawValue
        self.flags = flags
        self.payload = payload
    }

    public init<T: Encodable>(_ kind: Kind, json: T, flags: UInt8 = 0) {
        self.init(kind, flags: flags, payload: (try? Array(JSONEncoder().encode(json))) ?? Array("{}".utf8))
    }

    public func decode<T: Decodable>(_ type: T.Type) -> T? {
        try? JSONDecoder().decode(type, from: Data(payload))
    }

    /// Header + payload, ready to write.
    public var bytes: [UInt8] { Frame.encode(kind: kind, flags: flags, payload: payload[...]) }

    public static func encode(kind: UInt8, flags: UInt8 = 0, payload: ArraySlice<UInt8>) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(headerSize + payload.count)
        let n = UInt32(payload.count)
        out += [UInt8(n & 0xFF), UInt8((n >> 8) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8(n >> 24), kind, flags, 0, 0]
        out += payload
        return out
    }
}

/// Splits a byte stream into frames. Not thread-safe; one per connection.
public struct FrameReader {
    private var buf: [UInt8] = []
    private var start = 0
    public private(set) var broken = false

    public init() {}

    public mutating func append(_ p: UnsafeRawBufferPointer) {
        if start > 0, start == buf.count { buf.removeAll(keepingCapacity: true); start = 0 }
        buf.append(contentsOf: p.bindMemory(to: UInt8.self))
    }

    /// The next whole frame, or nil when more bytes are needed (or the stream is broken).
    public mutating func next() -> Frame? {
        guard !broken, buf.count - start >= Frame.headerSize else { return nil }
        let len = Int(buf[start]) | Int(buf[start + 1]) << 8 | Int(buf[start + 2]) << 16 | Int(buf[start + 3]) << 24
        guard len <= PtydProto.maxPayload else { broken = true; return nil }
        guard buf.count - start >= Frame.headerSize + len else { return nil }
        let kind = buf[start + 4], flags = buf[start + 5]
        let body = Array(buf[(start + Frame.headerSize)..<(start + Frame.headerSize + len)])
        start += Frame.headerSize + len
        if start > 1 << 16, start * 2 > buf.count { buf.removeFirst(start); start = 0 }
        var f = Frame(.hello, flags: flags, payload: body)
        f.kind = kind
        return f
    }
}

// MARK: - Messages

public struct Hello: Codable {
    public var proto: Int
    public var build: Int
    public var pid: Int32
    /// The helper's macOS login session (build 2). Mochi goes by what the kernel says about the helper
    /// (`LoginSession.of`), which also works for a helper that doesn't send this; this is the fallback,
    /// and what test instances override.
    public var session: UInt32?
    public init(proto: Int = PtydProto.version, build: Int = PtydProto.helperBuild, pid: Int32 = getpid(), session: UInt32? = nil) {
        self.proto = proto; self.build = build; self.pid = pid; self.session = session
    }
}

/// The macOS login session a process belongs to: its audit session id. Each login gets a new one, every
/// process started in it inherits it for life, and the keychain, the GUI and `launchctl managername` all
/// hang off it. A helper whose id differs from Mochi's was started before the last logout.
public enum LoginSession {
    /// nil when macOS can't say (then nothing is treated as foreign).
    public static let current: UInt32? = {
        var info = auditinfo_addr_t()
        guard getaudit_addr(&info, Int32(MemoryLayout<auditinfo_addr_t>.size)) == 0 else { return nil }
        return known(UInt32(bitPattern: info.ai_asid))
    }()

    /// The session of the process on the other end of a connected unix socket, from the kernel
    /// (LOCAL_PEERTOKEN): nothing is asked of the process itself.
    public static func of(peer fd: Int32) -> UInt32? {
        var token = audit_token_t()
        var len = socklen_t(MemoryLayout<audit_token_t>.size)
        // SOL_LOCAL 0, LOCAL_PEERTOKEN 6 (sys/un.h); an audit token's seventh word is the session id.
        guard getsockopt(fd, 0, 6, &token, &len) == 0, len == socklen_t(MemoryLayout<audit_token_t>.size) else { return nil }
        return known(token.val.6)
    }

    /// 0 (AU_DEFAUDITSID) and -1 (AU_ASSIGN_ASID) mean "none".
    private static func known(_ id: UInt32) -> UInt32? { id == 0 || id == .max ? nil : id }
}

public struct Request: Codable {
    public var op: String
    public var id: String?
    public var newId: String?
    public var role: String?
    public var exe: String?
    public var args: [String]?
    public var argv0: String?
    public var env: [String]?
    public var cwd: String?
    public var cols: Int?
    public var rows: Int?
    public var meta: [String: String]?
    public var force: Bool?
    /// attach: how many lines of scrollback the terminal keeps (build 2); the replay goes back that far.
    public var lines: Int?
    public init(op: String) { self.op = op }
}

public struct SessionInfo: Codable, Equatable {
    public var id: String
    public var pid: Int32
    public var role: String
    public var alive: Bool
    public var exitCode: Int32?
    public var startedAt: Double
    public var ringBytes: Int
    public var attached: Bool
    public var cols: Int
    public var rows: Int
    public var meta: [String: String]
    public init(id: String, pid: Int32, role: String, alive: Bool, exitCode: Int32?, startedAt: Double,
                ringBytes: Int, attached: Bool, cols: Int, rows: Int, meta: [String: String]) {
        self.id = id; self.pid = pid; self.role = role; self.alive = alive; self.exitCode = exitCode
        self.startedAt = startedAt; self.ringBytes = ringBytes; self.attached = attached
        self.cols = cols; self.rows = rows; self.meta = meta
    }
}

public struct Reply: Codable {
    public var ok: Bool
    public var error: String?
    public var id: String?
    public var pid: Int32?
    public var exited: Bool?
    public var meta: [String: String]?
    public var sessions: [SessionInfo]?
    /// probe: "granted" | "missing" | "unknown", and the helper's responsible process.
    public var fda: String?
    public var responsiblePid: Int32?
    public var responsiblePath: String?
    /// folder: "ok" | "blocked" (EPERM: macOS privacy) | "other", as the helper sees `cwd`.
    public var folder: String?
    /// stats
    public var footprint: UInt64?
    public var ringTotal: Int?
    public var build: Int?
    public init(ok: Bool, error: String? = nil) { self.ok = ok; self.error = error }
}

public struct ExitInfo: Codable {
    public var code: Int32?
    public var signal: Int32?
    public init(code: Int32?, signal: Int32?) { self.code = code; self.signal = signal }
}

public struct ResizeInfo: Codable {
    public var cols: Int
    public var rows: Int
    public var xpx: Int
    public var ypx: Int
    public init(cols: Int, rows: Int, xpx: Int, ypx: Int) { self.cols = cols; self.rows = rows; self.xpx = xpx; self.ypx = ypx }
}

public struct ReplayEnd: Codable {
    public var bytes: Int
    public var dropped: Int
    public init(bytes: Int, dropped: Int) { self.bytes = bytes; self.dropped = dropped }
}

// MARK: - Sockets

public enum PtydSocket {
    /// sockaddr_un for `path`; nil when it doesn't fit (104 bytes on macOS).
    public static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return addr
    }

    public static func setCloexec(_ fd: Int32) {
        let f = fcntl(fd, F_GETFD)
        if f >= 0 { _ = fcntl(fd, F_SETFD, f | FD_CLOEXEC) }
    }

    public static func setNonblocking(_ fd: Int32, _ on: Bool = true) {
        let f = fcntl(fd, F_GETFL)
        guard f >= 0 else { return }
        _ = fcntl(fd, F_SETFL, on ? f | O_NONBLOCK : f & ~O_NONBLOCK)
    }

    /// No SIGPIPE when the other end has gone: writes fail with EPIPE instead.
    public static func noSigpipe(_ fd: Int32) {
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Same user on the other end (getpeereid).
    public static func peerIsSameUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
    }

    /// A connected, close-on-exec, SIGPIPE-free socket to `path`, or nil. Blocking.
    public static func connect(_ path: String) -> Int32? {
        guard var addr = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        setCloexec(fd)
        noSigpipe(fd)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0, peerIsSameUser(fd) else { close(fd); return nil }
        return fd
    }

    /// A process holds the flock on `<socket>.lock`, so a helper lives behind this socket whether or not it
    /// answers. Only looks (F_GETLK reports a flock without taking anything), so it can't get in the way of a
    /// helper that is just starting.
    public static func isServed(_ socket: String) -> Bool {
        let fd = open(socket + ".lock", O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var l = Darwin.flock()
        l.l_type = Int16(F_WRLCK)
        l.l_whence = Int16(SEEK_SET)
        return fcntl(fd, F_GETLK, &l) == 0 && l.l_type != Int16(F_UNLCK)
    }

    /// The other end closed the connection (as opposed to: has said nothing yet).
    public static func isClosed(_ fd: Int32) -> Bool {
        var b: UInt8 = 0
        let n = recv(fd, &b, 1, MSG_PEEK | MSG_DONTWAIT)
        return n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)
    }

    /// Receive and send timeouts for the blocking request/reply phase.
    public static func setTimeout(_ fd: Int32, seconds: Double) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - Double(Int(seconds))) * 1_000_000))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Writes all of `bytes` (blocking socket), with `passFd` attached to the first segment.
    @discardableResult
    public static func writeAll(_ fd: Int32, _ bytes: [UInt8], passFd: Int32 = -1) -> Bool {
        var off = 0
        if passFd >= 0 {
            let n = sendWithFd(fd, bytes, passFd)
            guard n > 0 else { return false }
            off = n
        }
        while off < bytes.count {
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + off, bytes.count - off) }
            if n < 0 { if errno == EINTR { continue }; return false }
            off += n
        }
        return true
    }

    /// One sendmsg carrying `passFd` (SCM_RIGHTS) and as much of `bytes` as the kernel takes.
    public static func sendWithFd(_ fd: Int32, _ bytes: [UInt8], _ passFd: Int32) -> Int {
        let space = Int(cmsgSpace(MemoryLayout<Int32>.size))
        var control = [UInt8](repeating: 0, count: space)
        var data = bytes
        return data.withUnsafeMutableBytes { dataPtr -> Int in
            control.withUnsafeMutableBytes { ctlPtr -> Int in
                var iov = iovec(iov_base: dataPtr.baseAddress, iov_len: dataPtr.count)
                return withUnsafeMutablePointer(to: &iov) { iovPtr -> Int in
                    var msg = msghdr()
                    msg.msg_iov = iovPtr
                    msg.msg_iovlen = 1
                    msg.msg_control = ctlPtr.baseAddress
                    msg.msg_controllen = socklen_t(space)
                    let cmsg = ctlPtr.baseAddress!.assumingMemoryBound(to: cmsghdr.self)
                    cmsg.pointee.cmsg_len = socklen_t(cmsgLen(MemoryLayout<Int32>.size))
                    cmsg.pointee.cmsg_level = SOL_SOCKET
                    cmsg.pointee.cmsg_type = SCM_RIGHTS
                    (ctlPtr.baseAddress! + cmsgDataOffset).storeBytes(of: passFd, as: Int32.self)
                    while true {
                        let n = sendmsg(fd, &msg, 0)
                        if n < 0 && errno == EINTR { continue }
                        return n
                    }
                }
            }
        }
    }

    /// One recvmsg into `buf`; any descriptors received are appended to `fds` (close-on-exec).
    /// Returns bytes read (0 = EOF, -1 = error, errno set).
    public static func receive(_ fd: Int32, _ buf: UnsafeMutableRawBufferPointer, fds: inout [Int32]) -> Int {
        let space = Int(cmsgSpace(4 * MemoryLayout<Int32>.size))
        var control = [UInt8](repeating: 0, count: space)
        let n: Int = control.withUnsafeMutableBytes { ctlPtr in
            var iov = iovec(iov_base: buf.baseAddress, iov_len: buf.count)
            return withUnsafeMutablePointer(to: &iov) { iovPtr -> Int in
                var msg = msghdr()
                msg.msg_iov = iovPtr
                msg.msg_iovlen = 1
                msg.msg_control = ctlPtr.baseAddress
                msg.msg_controllen = socklen_t(space)
                var r: Int
                repeat { r = recvmsg(fd, &msg, 0) } while r < 0 && errno == EINTR
                guard r >= 0, msg.msg_controllen >= socklen_t(MemoryLayout<cmsghdr>.size) else { return r }
                // Walk the control messages (normally exactly one).
                var off = 0
                while off + MemoryLayout<cmsghdr>.size <= Int(msg.msg_controllen) {
                    let c = (ctlPtr.baseAddress! + off).assumingMemoryBound(to: cmsghdr.self).pointee
                    guard c.cmsg_len >= socklen_t(MemoryLayout<cmsghdr>.size) else { break }
                    if c.cmsg_level == SOL_SOCKET && c.cmsg_type == SCM_RIGHTS {
                        let count = (Int(c.cmsg_len) - cmsgDataOffset) / MemoryLayout<Int32>.size
                        for i in 0..<count {
                            let got = (ctlPtr.baseAddress! + off + cmsgDataOffset + i * 4).loadUnaligned(as: Int32.self)
                            setCloexec(got)
                            fds.append(got)
                        }
                    }
                    off += Int(cmsgSpace(Int(c.cmsg_len) - cmsgDataOffset))
                }
                return r
            }
        }
        return n
    }

    // CMSG_* macros aren't imported into Swift.
    private static func align(_ n: Int) -> Int { (n + MemoryLayout<UInt32>.size - 1) & ~(MemoryLayout<UInt32>.size - 1) }
    static var cmsgDataOffset: Int { align(MemoryLayout<cmsghdr>.size) }
    static func cmsgLen(_ n: Int) -> Int { cmsgDataOffset + n }
    static func cmsgSpace(_ n: Int) -> Int { cmsgDataOffset + align(n) }

    /// Blocking: reads until one whole frame is available (or EOF/timeout). Extra bytes stay in `reader`.
    public static func readFrame(_ fd: Int32, _ reader: inout FrameReader, fds: inout [Int32]) -> Frame? {
        if let f = reader.next() { return f }
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = buf.withUnsafeMutableBytes { receive(fd, $0, fds: &fds) }
            if n <= 0 { return nil }
            buf.withUnsafeBytes { reader.append(UnsafeRawBufferPointer(rebasing: $0.prefix(n))) }
            if let f = reader.next() { return f }
            if reader.broken { return nil }
        }
    }
}
