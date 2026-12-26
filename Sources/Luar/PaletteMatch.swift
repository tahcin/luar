import Foundation

// How ⌘K finds things. Typed letters that stand together at the start of a word beat letters that stand together
// anywhere, those beat first letters of words ("bct" finds "berth calendar test"), and words may be spread over
// everything known about a thing ("harbor last week"). What only today's search would find (letters scattered through a
// name) still turns up, but only while nothing better does.
//
// Cost: bytes, prepared once per thing (FuzzyText); a letter typed looks at a mask first and at the bytes only then.

struct PaletteQuery {
    let text: String
    let needle: FuzzyNeedle
    /// The words of it, when they may be spread.
    let words: [FuzzyNeedle]

    init(_ typed: String) {
        text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        needle = Fuzzy.prepare(text)
        words = needle.count > 2 ? text.split(separator: " ").map { Fuzzy.prepare(String($0)) } : []
    }
    var isEmpty: Bool { needle.isEmpty }
}

enum PaletteMatch {
    /// Where it was found; `scattered` counts only when nothing else was found by its name.
    enum Place: Int { case scattered, inside, sub, name }
    struct Hit { var score: Double; var place: Place }

    static func isBoundary(_ b: UInt8) -> Bool { b == 0x20 || b == 0x2F || b == 0x2D || b == 0x5F || b == 0x2E || b == 0x28 || b == 0x23 }

    /// `name` and `sub` are what the row shows, `inside` everything else that is known.
    static func rank(_ q: PaletteQuery, name: FuzzyText, sub: FuzzyText?, inside: FuzzyText?) -> Hit? {
        if let s = score(q.needle, name) { return Hit(score: s, place: .name) }
        if let sub, let s = score(q.needle, sub), s > 40 { return Hit(score: s * 0.5, place: .sub) }
        if let inside, !q.words.isEmpty, q.words.allSatisfy({ holds(inside, $0) }) { return Hit(score: 34, place: .inside) }
        if let s = Fuzzy.score(q.needle, name) { return Hit(score: 4 + Double(min(s, 100)) * 0.02, place: .scattered) }
        if let sub, let s = Fuzzy.score(q.needle, sub) { return Hit(score: 2 + Double(min(s, 100)) * 0.02, place: .scattered) }
        return nil
    }

    /// The word most people have for a command: whole it goes before everything but the same name, begun before what only
    /// holds the letters.
    static func alias(_ q: PaletteQuery, _ word: String) -> Double? {
        let t = q.text.lowercased()
        return t == word ? 114 : t.count > 2 && word.hasPrefix(t) ? 82 : nil
    }

    static func holds(_ hay: FuzzyText, _ n: FuzzyNeedle) -> Bool {
        guard n.mask & ~hay.mask == 0, n.count <= hay.bytes.count else { return false }
        return hay.bytes.withUnsafeBufferPointer { h in n.bytes.withUnsafeBufferPointer { memmem(h.baseAddress!, h.count, $0.baseAddress!, $0.count) != nil } }
    }

    /// 115 for the whole name, 100 at the very start, 80 at the start of a word, 50 inside one, 30 for first letters; a little less for a long name.
    static func score(_ n: FuzzyNeedle, _ hay: FuzzyText) -> Double? {
        guard n.count > 0, n.mask & ~hay.mask == 0, n.count <= hay.bytes.count else { return nil }
        return hay.bytes.withUnsafeBufferPointer { h in
            n.bytes.withUnsafeBufferPointer { p -> Double? in
                let base = h.baseAddress!, less = Double(min(h.count, 200)) * 0.05
                // The whole name, or all of it but its dots ("Rename…").
                let whole = p.count == h.count || (p.count == h.count - 3 && h[h.count - 3] == 0xE2 && h[h.count - 2] == 0x80 && h[h.count - 1] == 0xA6)
                var from = 0, inside = false
                while from + p.count <= h.count, let hit = memmem(base + from, h.count - from, p.baseAddress!, p.count) {
                    let i = UnsafeRawPointer(base).distance(to: hit)
                    if i == 0 { return whole ? 115 : 100 - less }
                    if isBoundary(h[i - 1]) { return 80 - less }
                    inside = true
                    from = i + 1
                }
                // One or two letters in the middle of a word mean nothing.
                if inside { return p.count < 3 ? nil : 50 - less }
                guard p.count > 1, p.count < 12, let span = initials(p, 0, h, 0, -9) else { return nil }
                return 30 - Double(span) * 0.1
            }
        }
    }

    /// Each run of letters starts a word. How far it reaches from its first letter, or nil.
    private static func initials(_ p: UnsafeBufferPointer<UInt8>, _ k: Int, _ h: UnsafeBufferPointer<UInt8>, _ from: Int, _ prev: Int) -> Int? {
        var j = from
        let base = h.baseAddress!
        while j < h.count {
            guard let hit = memchr(base + j, Int32(p[k]), h.count - j) else { return nil }
            j = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
            if (prev >= 0 && j == prev + 1) || j == 0 || isBoundary(h[j - 1]) {
                if k == p.count - 1 { return prev < 0 ? 0 : j - prev }
                if let r = initials(p, k + 1, h, j + 1, j) { return prev < 0 ? r : r + j - prev }
            }
            j += 1
        }
        return nil
    }

    /// The letters to make stand out in `text`, for a row about to be drawn.
    static func marks(_ q: PaletteQuery, in text: String) -> [NSRange] {
        let t = Array(text.lowercased().utf16), n = Array(q.text.lowercased().utf16)
        guard !n.isEmpty, n.count <= t.count, t.count == text.utf16.count else { return [] }
        func edge(_ i: Int) -> Bool { i == 0 || (t[i - 1] < 128 && isBoundary(UInt8(t[i - 1]))) }
        var inside: Int?
        for i in 0...(t.count - n.count) where t[i] == n[0] && t[i..<(i + n.count)].elementsEqual(n) {
            if edge(i) { return [NSRange(location: i, length: n.count)] }
            inside = inside ?? i
        }
        if let inside { return n.count < 3 ? [] : [NSRange(location: inside, length: n.count)] }
        guard n.count > 1, n.count < 12 else { return [] }
        func find(_ k: Int, _ from: Int, _ prev: Int) -> [Int]? {
            if k == n.count { return [] }
            var j = from
            while j < t.count {
                if t[j] == n[k], (prev >= 0 && j == prev + 1) || edge(j), let r = find(k + 1, j + 1, j) { return [j] + r }
                j += 1
            }
            return nil
        }
        return (find(0, 0, -9) ?? []).reduce(into: []) { out, i in
            if let l = out.last, NSMaxRange(l) == i { out[out.count - 1].length += 1 } else { out.append(NSRange(location: i, length: 1)) }
        }
    }
}
