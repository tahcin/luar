import Foundation

/// V15 (spec 9b.8): Mochi's data folder (~/Library/Application Support/Mochi) stays small. What's in it
/// and its cap:
/// - activity.sqlite (+ -wal): the Activity index, checkpointed after every pass, WAL ≤ 1 MB, 16 MB cap
///   (ActivityIndex.maintainDisk);
/// - tokens-v1.json: token totals per transcript, settled files' dedupe keys dropped (TokenScanner.compact);
/// - *.log (the session helper's ptyd.log): rotated here at 1 MB, one old copy kept;
/// - tabs.json, shell/ (shell integration scripts), sockets: a few KB.
enum SupportFolder {
    static let logLimit = 1 << 20
    private static let queue = DispatchQueue(label: "mochi.support.maintain", qos: .utility)
    nonisolated(unsafe) private static var lastRun = Date.distantPast

    /// Rides on passes that already run (launch, counting tokens); at most hourly, off main.
    static func maintainSoon() {
        queue.async {
            guard Date().timeIntervalSince(lastRun) > 3600 else { return }
            lastRun = Date()
            chmod(Paths.support.path, 0o700)     // nobody else on this Mac
            rotateLogs()
            // Old pictures and copies of turns go by their age, not only when a new one comes.
            ImageInput.pruneAll()
            TurnSnapshots.sweep()
        }
    }

    /// Each `*.log` over `logLimit` is copied to `<name>.1` (replacing the older copy) and truncated in
    /// place. Truncated, not renamed: the helper keeps the file open for appending, so its next line lands at
    /// the start of the emptied file instead of growing the renamed one.
    private static func rotateLogs() {
        let fm = FileManager.default
        let dir = Paths.support
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasSuffix(".log") {
            let path = dir.appendingPathComponent(name).path
            var st = stat()
            guard stat(path, &st) == 0, st.st_size > logLimit else { continue }
            let old = path + ".1"
            try? fm.removeItem(atPath: old)
            guard (try? fm.copyItem(atPath: path, toPath: old)) != nil else { continue }
            truncate(path, 0)
        }
    }

    /// Bytes on disk under the folder (allocated size; sizes only, nothing is read). For Bench.
    static func sizeBytes(_ url: URL = Paths.support) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in walker {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
