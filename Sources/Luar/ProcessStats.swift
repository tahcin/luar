import Darwin
import Foundation

// libproc / sysctl helpers for the Tasks page (R7). No subprocesses: everything here is a syscall.
//
// - Process table with process groups (sysctl KERN_PROC_UID): one call, about a millisecond.
// - CPU time and memory per process (proc_pid_rusage): CPU% is the delta between two samples.
// - Listening TCP ports per process (proc_pidinfo PROC_PIDLISTFDS + proc_pidfdinfo socket info).
// - Where a process's stdout goes (proc_pidfdinfo vnode path), which is how a running shell is
//   matched to Claude's `tasks/<id>.output` file.
// - Full argv (sysctl KERN_PROCARGS2), cached by pid + start time since it never changes.
//
// Nothing here runs on its own; TasksPage calls it from its 2 s sampler only while it is visible.

enum ProcessStats {
    struct Proc: Equatable {
        let pid: pid_t
        let ppid: pid_t
        let pgid: pid_t
        let comm: String
        /// Seconds since 1970. Together with the pid this identifies a process (pids get reused).
        let startTime: Double
    }

    struct Usage {
        /// Cumulative user + system CPU time.
        let cpuNs: UInt64
        /// Physical footprint, what Activity Monitor calls Memory.
        let footprint: UInt64
    }

    struct Listener: Equatable, Hashable {
        let port: UInt16
        /// "127.0.0.1", "::1", "all interfaces" …
        let address: String
    }

    // MARK: process table

    /// Every process of the current user. Other users' processes are never ours to show or signal.
    static func table() -> [pid_t: Proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [:] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
        size = procs.count * stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [:] }
        var out: [pid_t: Proc] = [:]
        out.reserveCapacity(size / stride)
        for kp in procs.prefix(size / stride) {
            var c = kp.kp_proc.p_comm
            let comm = withUnsafeBytes(of: &c) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
            let st = kp.kp_proc.p_un.__p_starttime
            out[kp.kp_proc.p_pid] = Proc(pid: kp.kp_proc.p_pid, ppid: kp.kp_eproc.e_ppid, pgid: kp.kp_eproc.e_pgid,
                                         comm: comm, startTime: Double(st.tv_sec) + Double(st.tv_usec) / 1e6)
        }
        return out
    }

    /// ppid → children, for calling `tree` on many roots of one table without rebuilding it each time.
    static func children(_ table: [pid_t: Proc]) -> [pid_t: [Proc]] {
        var children: [pid_t: [Proc]] = [:]
        for p in table.values where p.pid != p.ppid { children[p.ppid, default: []].append(p) }
        return children
    }

    /// `root` and everything under it, depth first in start order, with depth (root = 0).
    static func tree(_ root: pid_t, in table: [pid_t: Proc]) -> [(proc: Proc, depth: Int)] {
        tree(root, in: table, children: children(table))
    }

    static func tree(_ root: pid_t, in table: [pid_t: Proc], children: [pid_t: [Proc]]) -> [(proc: Proc, depth: Int)] {
        guard let r = table[root] else { return [] }
        var out: [(Proc, Int)] = []
        var seen = Set<pid_t>()
        func walk(_ p: Proc, _ depth: Int) {
            guard seen.insert(p.pid).inserted, depth < 32 else { return }
            out.append((p, depth))
            for c in (children[p.pid] ?? []).sorted(by: { $0.startTime < $1.startTime }) { walk(c, depth + 1) }
        }
        walk(r, 0)
        return out
    }

    static func isDescendant(_ pid: pid_t, of ancestor: pid_t, in table: [pid_t: Proc]) -> Bool {
        var p = table[pid]?.ppid ?? 0
        var hops = 0
        while p > 1 && hops < 64 {
            if p == ancestor { return true }
            p = table[p]?.ppid ?? 0
            hops += 1
        }
        return false
    }

    // MARK: CPU and memory

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return (UInt64(tb.numer), UInt64(max(1, tb.denom)))
    }()

    static func usage(_ pid: pid_t) -> Usage? {
        var info = rusage_info_v2()
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard rc == 0 else { return nil }
        // ri_*_time is in mach absolute time units (not nanoseconds on Apple silicon).
        let t = (info.ri_user_time + info.ri_system_time) * timebase.numer / timebase.denom
        return Usage(cpuNs: t, footprint: info.ri_phys_footprint)
    }

    // MARK: file descriptors

    private static func fds(_ pid: pid_t) -> [proc_fdinfo] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var buf = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 8)
        let got = buf.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return [] }
        return Array(buf.prefix(Int(got) / stride))
    }

    /// TCP sockets in LISTEN state owned by `pid`.
    static func listeners(_ pid: pid_t) -> [Listener] {
        var out: [Listener] = []
        for fd in fds(pid) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var si = socket_fdinfo()
            let n = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, Int32(MemoryLayout<socket_fdinfo>.size))
            guard n == Int32(MemoryLayout<socket_fdinfo>.size), si.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = si.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
            let ini = tcp.tcpsi_ini
            let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport))
            var addr = "all interfaces"
            if ini.insi_vflag & UInt8(INI_IPV4) != 0 {
                var a = ini.insi_laddr.ina_46.i46a_addr4
                if a.s_addr != 0 {
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    inet_ntop(AF_INET, &a, &buf, socklen_t(buf.count))
                    addr = String(cString: buf)
                }
            } else {
                var a = ini.insi_laddr.ina_6
                let isAny = withUnsafeBytes(of: &a) { $0.allSatisfy { $0 == 0 } }
                if !isAny {
                    var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                    inet_ntop(AF_INET6, &a, &buf, socklen_t(buf.count))
                    addr = String(cString: buf)
                }
            }
            out.append(Listener(port: port, address: addr))
        }
        return out
    }

    /// The file a descriptor points at (e.g. stdout = 1), or nil for sockets, pipes and ttys.
    static func path(of fd: Int32, pid: pid_t) -> String? {
        var vi = vnode_fdinfowithpath()
        let n = proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &vi, Int32(MemoryLayout<vnode_fdinfowithpath>.size))
        guard n == Int32(MemoryLayout<vnode_fdinfowithpath>.size) else { return nil }
        let s = withUnsafeBytes(of: &vi.pvip.vip_path) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
        return s.isEmpty ? nil : s
    }

    // MARK: argv

    /// argv of a process (KERN_PROCARGS2). nil when the kernel won't say (exited, other user).
    static func arguments(_ pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = 4
        while i < size && buf[i] != 0 { i += 1 }         // executable path
        while i < size && buf[i] == 0 { i += 1 }         // padding
        var args: [String] = []
        while args.count < argc && i < size {
            let start = i
            while i < size && buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    /// The command Claude Code asked a background shell to run. Its shells look like
    /// `zsh -c "source <snapshot> … && eval '<command>' < /dev/null && pwd -P >| /tmp/claude-…-cwd"`.
    static func claudeShellCommand(_ args: [String]) -> String? {
        guard let script = args.last, let a = script.range(of: "eval '") else { return nil }
        let rest = script[a.upperBound...]
        guard let b = rest.range(of: "' < /dev/null", options: .backwards) else { return nil }
        return String(rest[..<b.lowerBound]).replacingOccurrences(of: "'\\''", with: "'")
    }
}

// MARK: - CPU sampler

/// CPU% from deltas between calls, and the runaway rule: above 80% for 10 s straight. Not thread-safe;
/// TasksPage uses it from its one serial queue.
final class CPUSampler {
    struct Reading {
        /// Percent of one core (can exceed 100 for multithreaded processes); nil on a process's first sample.
        let cpu: Double?
        let memory: UInt64
        let runaway: Bool
    }

    static let runawayPercent = 80.0
    static let runawaySeconds = 10.0

    private struct Key: Hashable { let pid: pid_t; let start: Double }
    private var last: [Key: (cpuNs: UInt64, at: UInt64)] = [:]
    private var hotSince: [Key: UInt64] = [:]

    /// Samples the given processes. The first sample of a process has no CPU figure (no delta yet).
    func sample(_ procs: [ProcessStats.Proc]) -> [pid_t: Reading] {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var out: [pid_t: Reading] = [:]
        var seen = Set<Key>()
        for p in procs {
            let key = Key(pid: p.pid, start: p.startTime)
            guard seen.insert(key).inserted, let u = ProcessStats.usage(p.pid) else { continue }
            var pct: Double?
            if let prev = last[key], now > prev.at, u.cpuNs >= prev.cpuNs {
                pct = Double(u.cpuNs - prev.cpuNs) / Double(now - prev.at) * 100
            }
            last[key] = (u.cpuNs, now)
            var runaway = false
            if let pct, pct > Self.runawayPercent {
                let since = hotSince[key] ?? now
                hotSince[key] = since
                runaway = Double(now - since) / 1e9 >= Self.runawaySeconds
            } else {
                hotSince[key] = nil
            }
            out[p.pid] = Reading(cpu: pct, memory: u.footprint, runaway: runaway)
        }
        // Forget processes that weren't asked about (exited, or no longer shown).
        last = last.filter { seen.contains($0.key) }
        hotSince = hotSince.filter { seen.contains($0.key) }
        return out
    }

    /// Hidden page: the next sample starts fresh rather than averaging over the hidden time.
    func reset() {
        last = [:]
        hotSince = [:]
    }
}
