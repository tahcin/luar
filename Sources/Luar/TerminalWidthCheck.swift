// Compiled out of the shipped build (MOCHI_LEAN), like the rest of the terminal self-tests.
#if !MOCHI_LEAN
import Foundation
import SwiftTerm

/// V17: SwiftTerm's cell widths must match what Claude Code assumes, or Claude's diff-based redraw
/// leaves stale cells behind (spikes/indic-width/RESULTS.md). Run from a dev build:
///
///     .build/debug/Luar --term-selftest widths                  (live Claude if installed, else golden)
///     .build/debug/Luar --term-selftest widths --golden-only    (recorded table only)
///     .build/debug/Luar --term-selftest widths --update-golden  (re-record the table from live Claude)
///
/// Rows: spikes/indic-width/corpus.tsv (2,760 generated clusters: Indic signs and conjuncts in ten
/// scripts, emoji, flags, CJK) plus tokens.tsv (the 53 hand-picked samples and sample lines).
/// Each row is fed to a fresh SwiftTerm `Terminal` with Mochi's options, whole and one scalar at a
/// time, and the cursor advance is compared with Claude's width. Claude's widths come from the
/// installed CLI's own segmenter (Bun.ant.CellSegmenter, run read-only through
/// spikes/indic-width/claude_widths.js as a preload; Claude itself never starts), or from
/// spikes/indic-width/claude-golden.tsv when Claude isn't installed or has no segmenter.
/// JSON lines on stdout; exit 0 when every row matches, 1 otherwise. spikes/indic-width/RERUN.md
/// says what to do after a Claude Code update.
enum TerminalWidthCheck {
    struct Row { let label: String; let text: String }

    private final class Sink: TerminalDelegate {
        func showCursor(source: Terminal) {}
        func send(source: Terminal, data: ArraySlice<UInt8>) {}
    }

    static var spikeDir: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("spikes/indic-width")
    }

    static func log(_ kind: String, _ fields: [String: Any] = [:]) {
        var f = fields
        f["kind"] = kind
        if let data = try? JSONSerialization.data(withJSONObject: f, options: [.sortedKeys]),
           let s = String(data: data, encoding: .utf8) { print(s) }
    }

    static func loadRows(_ name: String) -> [Row] {
        guard let s = try? String(contentsOf: spikeDir.appendingPathComponent(name), encoding: .utf8) else { return [] }
        return s.split(separator: "\n").compactMap { line in
            guard !line.hasPrefix("#") else { return nil }
            let f = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            return f.count == 2 ? Row(label: String(f[0]), text: String(f[1])) : nil
        }
    }

    /// The cursor advance SwiftTerm gives `text` from column 0, fed in one piece or a scalar at a time.
    static func swiftTermWidth(_ text: String, perScalar: Bool, sink: TerminalDelegate) -> Int {
        var options = TerminalOptions.default   // as SwiftTermCore, minus the view-only settings
        options.cols = 400
        options.rows = 2
        let t = Terminal(delegate: sink, options: options)
        if perScalar {
            for s in text.unicodeScalars { t.feed(text: String(s)) }
        } else {
            t.feed(text: text)
        }
        return t.getCursorLocation().x
    }

    /// The installed Claude Code CLI: MOCHI_CLAUDE_BIN, else the usual install locations.
    static func claudeBinary() -> String? {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [env["MOCHI_CLAUDE_BIN"], home + "/.local/bin/claude", "/opt/homebrew/bin/claude",
                          "/usr/local/bin/claude", home + "/.claude/local/claude"].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    @discardableResult
    static func runProcess(_ exe: String, _ args: [String], env extra: [String: String] = [:],
                           timeout: TimeInterval = 60) -> (status: Int32, out: String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        for (k, v) in extra { env[k] = v }
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return nil }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (p.terminationStatus, out)
    }

    /// Claude's widths for `rows`, in order, from the installed CLI's segmenter; nil when unavailable.
    static func liveClaudeWidths(_ rows: [Row]) -> (version: String, widths: [Int])? {
        guard let claude = claudeBinary() else { return nil }
        let version = runProcess(claude, ["--version"], timeout: 30)?.out
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mochi-widths-\(getpid())")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let input = tmp.appendingPathComponent("in.tsv"), output = tmp.appendingPathComponent("out.tsv")
        let body = rows.map { "\($0.label)\t\($0.text)" }.joined(separator: "\n") + "\n"
        guard (try? body.write(to: input, atomically: true, encoding: .utf8)) != nil else { return nil }
        let script = spikeDir.appendingPathComponent("claude_widths.js").path
        _ = runProcess(claude, ["--version"], env: [
            "BUN_OPTIONS": "--preload \(script)", "CW_IN": input.path, "CW_OUT": output.path,
        ])
        guard let s = try? String(contentsOf: output, encoding: .utf8) else { return nil }
        let widths = s.split(separator: "\n").filter { !$0.hasPrefix("#") }.compactMap { line -> Int? in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            return f.count >= 2 ? Int(f[1]) : nil
        }
        return widths.count == rows.count ? (version, widths) : nil
    }

    /// The recorded table: (version line, label+text → width).
    static func golden() -> (header: String, widths: [String: Int])? {
        guard let s = try? String(contentsOf: spikeDir.appendingPathComponent("claude-golden.tsv"), encoding: .utf8)
        else { return nil }
        var header = "", widths: [String: Int] = [:]
        for line in s.split(separator: "\n") {
            if line.hasPrefix("#") { if header.isEmpty { header = String(line.dropFirst(2)) }; continue }
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            if f.count == 3, let w = Int(f[2]) { widths["\(f[0])\t\(f[1])"] = w }
        }
        return (header, widths)
    }

    static func writeGolden(_ rows: [Row], _ widths: [Int], version: String) -> Bool {
        let date = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        var s = "# Claude Code \(version), Bun.ant.CellSegmenter (ambiguousIsNarrow), measured \(date)\n"
        s += "# label\ttext\tcells (written by `Mochi --term-selftest widths --update-golden`)\n"
        for (r, w) in zip(rows, widths) { s += "\(r.label)\t\(r.text)\t\(w)\n" }
        return (try? s.write(to: spikeDir.appendingPathComponent("claude-golden.tsv"), atomically: true,
                             encoding: .utf8)) != nil
    }

    static func run(_ args: [String]) -> Bool {
        let rows = loadRows("corpus.tsv") + loadRows("tokens.tsv")
        guard rows.count > 2_000 else {
            log("check", ["name": "fixtures", "ok": false, "rows": rows.count, "dir": spikeDir.path])
            return false
        }
        let goldenOnly = args.contains("--golden-only")
        let live = goldenOnly ? nil : liveClaudeWidths(rows)
        let recorded = golden()

        if args.contains("--update-golden") {
            guard let live else {
                log("check", ["name": "update-golden", "ok": false, "why": "no live Claude segmenter"])
                return false
            }
            let ok = writeGolden(rows, live.widths, version: live.version)
            log("check", ["name": "update-golden", "ok": ok, "rows": rows.count, "claude": live.version])
            return ok
        }

        // Expected widths: live Claude if it answered, else the golden table.
        var expected: [Int?]
        let source: String
        if let live {
            expected = live.widths
            source = "live Claude Code \(live.version)"
        } else if let recorded {
            expected = rows.map { recorded.widths["\($0.label)\t\($0.text)"] }
            source = "golden (\(recorded.header))"
        } else {
            log("check", ["name": "claude-widths", "ok": false, "why": "no live Claude and no claude-golden.tsv"])
            return false
        }
        log("source", ["widths": source, "rows": rows.count])

        // Claude's rule moved since the table was recorded: worth knowing, not a failure by itself.
        if let live, let recorded {
            var drift: [String] = []
            for (r, w) in zip(rows, live.widths) {
                if let g = recorded.widths["\(r.label)\t\(r.text)"], g != w { drift.append("\(r.text) \(g)→\(w)") }
            }
            log("golden-drift", ["rows": drift.count, "examples": Array(drift.prefix(8)),
                                 "note": drift.isEmpty ? "golden matches live Claude"
                                     : "Claude's widths changed since the golden table: see spikes/indic-width/RERUN.md"])
        }

        let sink = Sink()
        var byCategory: [String: (total: Int, bad: Int, examples: [String])] = [:]
        var missing = 0, mismatches = 0
        for (i, r) in rows.enumerated() {
            let category = r.label.hasPrefix("line") ? "sample-lines"
                : (r.label.split(separator: " ").first.map(String.init) ?? r.label)
            var entry = byCategory[category] ?? (0, 0, [])
            entry.total += 1
            guard let want = expected[i] else { missing += 1; byCategory[category] = entry; continue }
            let whole = swiftTermWidth(r.text, perScalar: false, sink: sink)
            let split = swiftTermWidth(r.text, perScalar: true, sink: sink)
            if whole != want || split != want {
                entry.bad += 1
                mismatches += 1
                if entry.examples.count < 6 { entry.examples.append("\(r.text) swiftterm=\(whole)/\(split) claude=\(want)") }
            }
            byCategory[category] = entry
        }
        for (cat, e) in byCategory.sorted(by: { $0.key < $1.key }) {
            log("category", ["name": cat, "rows": e.total, "differ": e.bad, "examples": e.examples])
        }
        let ok = mismatches == 0 && missing == 0
        log("check", ["name": "swiftterm-matches-claude", "ok": ok, "rows": rows.count,
                      "mismatches": mismatches, "missing_from_golden": missing, "source": source])
        return ok
    }
}
#endif
