import AppKit

// The ⌘K launcher's search (from Launcher.swift): fuzzy matching, and how rows word paths and times.

// MARK: - Fuzzy match

/// A string's search key: lowercased UTF-8, computed once per data load so a keystroke only compares bytes.
struct FuzzyText {
    let bytes: [UInt8]
    /// Which bytes occur (bit = byte % 64): a needle whose mask isn't a subset can't match, so most
    /// candidates are rejected without a scan.
    let mask: UInt64
    init(_ s: String) {
        bytes = Array(s.lowercased().utf8)
        mask = Fuzzy.mask(bytes)
    }
}

/// A prepared query: lowercased bytes and their mask.
struct FuzzyNeedle {
    let bytes: [UInt8]
    let mask: UInt64
    var isEmpty: Bool { bytes.isEmpty }
    var count: Int { bytes.count }
}

enum Fuzzy {
    static func prepare(_ query: String) -> FuzzyNeedle {
        let b = Array(query.trimmingCharacters(in: .whitespaces).lowercased().utf8)
        return FuzzyNeedle(bytes: b, mask: mask(b))
    }

    static func mask(_ bytes: [UInt8]) -> UInt64 {
        var m: UInt64 = 0
        for b in bytes { m |= 1 << UInt64(b & 63) }
        return m
    }

    /// Subsequence match of `needle` in `hay` (both lowercased bytes). nil when not all bytes appear in
    /// order. `prose` (prompts, long text) only counts tight matches: at most one run per four needle
    /// characters, else the needle must appear as a substring. Higher is better: consecutive runs, word
    /// starts, a prefix.
    static func score(_ needle: FuzzyNeedle, _ hay: FuzzyText, prose: Bool = false) -> Int? {
        guard !needle.isEmpty else { return 0 }
        guard needle.mask & ~hay.mask == 0, needle.count <= hay.bytes.count else { return nil }
        let maxRuns = prose ? max(1, needle.count / 4) : .max
        return needle.bytes.withUnsafeBufferPointer { n in
            hay.bytes.withUnsafeBufferPointer { h -> Int? in
                var score = 0, ni = 0, last = -2, runs = 0
                let hc = h.count, nc = n.count
                guard let base = h.baseAddress else { return nil }
                // From letter to letter with memchr: a prompt of 200 bytes is a handful of steps, not 200.
                while ni < nc {
                    let from = max(0, last + 1)
                    guard from < hc, let hit = memchr(base + from, Int32(n[ni]), hc - from) else { return nil }
                    let i = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                    score += 1
                    if i == last + 1 { score += 6 } else { runs += 1 }
                    if i == 0 { score += 12 } else if isBoundary(h[i - 1]) { score += 8 }
                    last = i
                    ni += 1
                }
                guard ni == nc else { return nil }
                if runs > maxRuns {
                    guard contains(h, n) else { return nil }
                    score += 6 * (nc - 1)   // the substring's run
                }
                return score * 4 - min(hc, 60) / 6
            }
        }
    }

    /// Compatibility form (Characters, raw string).
    static func score(_ needle: [Character], _ hay: String) -> Int? {
        score(prepare(String(needle)), FuzzyText(hay))
    }

    @inline(__always) private static func isBoundary(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x2F || b == 0x2D || b == 0x5F || b == 0x2E   // space / - _ .
    }

    private static func contains(_ h: UnsafeBufferPointer<UInt8>, _ n: UnsafeBufferPointer<UInt8>) -> Bool {
        guard n.count <= h.count, let hay = h.baseAddress, let needle = n.baseAddress else { return false }
        return memmem(hay, h.count, needle, n.count) != nil
    }
}

// MARK: - Formatting

enum LauncherFormat {
    /// A path clipped in the middle ("~/Desktop/…/workshops/nora"): the start and the folder's own name
    /// both stay (review r3 P3-10; MRow truncates its text at the tail).
    static func clipMiddle(_ s: String, _ n: Int) -> String {
        guard s.count > n, n > 4 else { return s }
        let tail = (n - 1) * 3 / 5, head = n - 1 - tail
        return String(s.prefix(head)) + "…" + String(s.suffix(tail))
    }

    static func clip(_ s: String, _ n: Int) -> String {
        s.count > n ? String(s.prefix(n - 1)) + "…" : s
    }

    static func resetText(_ limit: Limit?) -> String {
        guard let limit else { return "usage unknown" }
        let read = limit.readAt.map { "read " + Fmt.ago($0) }
        guard let at = limit.resetsAt else { return read ?? "5-hour window" }
        return [read, "resets in " + Fmt.until(at)].compactMap { $0 }.joined(separator: " · ")
    }

    static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM d")
        return f
    }()

    /// "now", "12m ago", "3h ago", "4d ago", then "Oct 3".
    static func relative(_ date: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(date))
        // from yesterday on in the words of a project's own list: "2 days ago", "17 Dec"
        if Look.akari, SessionDays.days(date, now) > 0 { return SessionDays.ago(date, now) }
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86400 { return "\(s / 3600)h ago" }
        if s < 7 * 86400 { return "\(s / 86400)d ago" }
        return dayFormatter.string(from: date)
    }
}
