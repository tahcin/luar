import AppKit
import Darwin

// MARK: - footprint (V15, spec 9b.8)

/// The small-footprint budgets as a bench suite, so a regression fails loudly. The child measures Mochi's
/// own memory (phys_footprint, what Activity Monitor shows), CPU and wakeups in three states, and the
/// processes it keeps; the parent adds the shipped bundle's size and the support folder's (BenchParent).
///
/// 1. Fresh launch, window never opened (a menu bar Mochi waiting): memory, then idle CPU/wakeups.
/// 2. Window open with 10 idle login shells, each shown once (as if the user had clicked through them):
///    memory right away ("active": every session's renderer still warm, SwiftTermCore.warmRendererLimit),
///    then after the renderers' unseen-TTL has passed ("idle": what an open, untouched Mochi holds). The
///    TTL is 30 min in the app; the child shortens it (MOCHI_WARM_TTL) so the run stays short.
/// 3. Window closed with those 10 sessions running: memory once the renderers have cooled, idle
///    CPU/wakeups, and the child processes that aren't a tab's shell once the spare's grace has passed
///    (MOCHI_SPARE_GRACE, 5 min in the app).
///
/// Not in a test instance, so not measured here: the Activity index (test instances don't index unless
/// given MOCHI_ACTIVITY_DB) and the menu bar popover (`--no-menu-bar`). docs/MANY-SESSIONS.md's "Footprint"
/// section has their measured cost.
extension BenchChild {
    @MainActor
    enum Footprint {
        static func run() async {
            let idle = Double(env["MOCHI_BENCH_DURATION"] ?? "") ?? 20
            await sleep(Double(env["MOCHI_BENCH_SETTLE"] ?? "") ?? 8)
            await measure("closed_fresh", seconds: idle)

            openWindow()
            let n = Int(env["MOCHI_BENCH_PANES"] ?? "") ?? 10
            wc.startShell(in: scratch)
            for _ in 1..<n {
                wc.startShell(in: scratch)
                await settle()
                await sleep(0.3)
            }
            for t in wc.tabs.tabs { if let tv = term(t) { await waitQuiet(tv, quiet: 0.5, timeout: 10) } }
            await sleep(3)
            metrics["open10_active_mb"] = footprintMB()
            metrics["open10_warm_renderers"] = Double(wc.tabs.tabs.filter { term($0)?.isUsingMetalRenderer == true }.count)
            // Past the warm-renderer TTL (shortened for the bench), plus the one-per-turn cooling.
            await sleep(SwiftTermCore.warmRendererTTL + 4)
            metrics["open10_idle_warm_renderers"] = Double(wc.tabs.tabs.filter { term($0)?.isUsingMetalRenderer == true }.count)
            await measure("open10", seconds: idle)
            metrics["open10_idle_mb"] = metrics["open10_footprint_mb"]

            // Spec 9c.4 I2: pictures (Claude Code's kind, by file) in 3 tabs, the last one on screen.
            // Each is a full answer page (cols x 36 rows). Measured right away, then once the hidden
            // ones are released (on hide: off-screen ones; after the renderer TTL: all hidden ones).
            // MOCHI_BENCH_NO_IMAGES=1 skips it (an A/B baseline for the states after it).
            let pictureTabs = env["MOCHI_BENCH_NO_IMAGES"] == "1" ? [] : Array(wc.tabs.tabs.prefix(3))
            for (i, t) in pictureTabs.enumerated() {
                wc.select(t.id)
                await settle()
                let cols = max(20, ((t.core as? SwiftTermCore)?.terminalView.terminalInputStateSnapshot()?.dimensions.cols ?? 100) - 2)
                if let p = pictureScript(for: t, cols: cols, rows: 36, id: UInt32(0x0D0001 + i)) {
                    t.core.send("clear; cat \(shellQuoted(p))\r")
                }
                if let tv = term(t) { await waitQuiet(tv, quiet: 0.5, timeout: 8) }
                await sleep(1)
            }
            if pictureTabs.isEmpty { await sleep(Double(3)) }
            metrics["images_tabs"] = Double(pictureTabs.count)
            metrics["images_on_screen_mb"] = footprintMB()
            metrics["images_decoded_mb"] = pictureMB()
            await sleep(SwiftTermCore.warmRendererTTL + 4)
            metrics["images_after_ttl_mb"] = footprintMB()
            metrics["images_after_ttl_decoded_mb"] = pictureMB()

            wc.window?.performClose(nil)   // the red button: sessions keep running, cores detach
            await sleep(max(15, MainWindowController.spareGrace + 2))
            await measure("closed10", seconds: idle)
            // M6: with the helper on, the tabs' shells are its children, not Mochi's; the helper itself is
            // the one process M6 adds (reported as helper_processes, its memory as *_helper_mb).
            let helper = Ptyd.helperPid
            let shells = childPids() + (helper > 0 ? childPids(of: helper) : [])
            metrics["extra_processes"] = Double(max(0, shells.filter { $0 != helper }.count - wc.tabs.tabs.count))
            metrics["helper_processes"] = helper > 0 ? 1 : 0
            // One helper per socket (its flock), and this instance's sessions really are in it.
            metrics["helpers_on_socket"] = Double(Ptyd.helperPids(socket: Ptyd.socketPath).count)
            metrics["sessions"] = Double(wc.tabs.tabs.count)
        }

        /// `<prefix>_footprint_mb` at the start, CPU %, wakeups/s over `seconds`, frames drawn meanwhile.
        static func measure(_ prefix: String, seconds: Double) async {
            metrics[prefix + "_footprint_mb"] = footprintMB()
            // M6: the helper's memory counts too (spec 7.1: within the V15 budget, together with Mochi's).
            let helper = Ptyd.helperPid
            if helper > 0, let u = ProcessStats.usage(helper) {
                metrics[prefix + "_helper_mb"] = Double(u.footprint) / 1_048_576
                metrics[prefix + "_total_mb"] = footprintMB() + Double(u.footprint) / 1_048_576
            }
            guard let u0 = BenchUsage.sample() else { return }
            let f0 = FrameLog.count()
            await sleep(seconds)
            guard let u1 = BenchUsage.sample() else { return }
            let d = u0.delta(to: u1)
            for k in ["cpu_pct", "interrupt_wakeups_per_s", "idle_wakeups_per_s", "energy_mW"] { metrics[prefix + "_" + k] = d[k] }
            metrics[prefix + "_frames"] = Double(FrameLog.count() - f0)
        }

        static func footprintMB() -> Double { Double(SessionResources.ownFootprint()) / 1_048_576 }

        static func childPids(of parent: pid_t = getpid()) -> [pid_t] {
            var pids = [pid_t](repeating: 0, count: 256)
            let n = proc_listchildpids(parent, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
            return n > 0 ? Array(pids.prefix(Int(n))).filter { $0 > 0 } : []
        }
    }
}

extension BenchParent {
    /// The parent's half of `footprint`: sizes on disk, added to every run's metrics.
    /// - bundle: what build.sh ships, the binary as `strip -x` leaves it plus Resources/, Info.plist and
    ///   the icon (`--resources` names the repo's Resources folder; the icon, rendered at build time, is
    ///   counted as its measured 0.25 MB).
    /// - support folder: allocated bytes under ~/Library/Application Support/Mochi (sizes only).
    static func footprintDiskMetrics(resources: String?) -> [String: Double] {
        var m: [String: Double] = [:]
        let fm = FileManager.default
        let stripped = (scratch as NSString).appendingPathComponent("Mochi-stripped")
        try? fm.removeItem(atPath: stripped)
        if (try? fm.copyItem(atPath: exe, toPath: stripped)) != nil {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/strip")
            p.arguments = ["-x", stripped]
            try? p.run()
            p.waitUntilExit()
            func size(_ path: String) -> Double {
                Double(((try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0)
            }
            let binary = size(stripped), unstripped = size(exe)
            let res = resources.map { Double(SupportFolder.sizeBytes(URL(fileURLWithPath: $0))) } ?? 0
            let plistAndIcon = 0.25 * 1_048_576 + 4096
            m["binary_mb"] = binary / 1_048_576
            m["binary_unstripped_mb"] = unstripped / 1_048_576
            m["resources_mb"] = res / 1_048_576
            m["bundle_mb"] = (binary + res + plistAndIcon) / 1_048_576
            try? fm.removeItem(atPath: stripped)
        }
        m["support_mb"] = Double(SupportFolder.sizeBytes()) / 1_048_576
        return m
    }
}
