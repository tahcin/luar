import Foundation

// What an earlier session is called, and how its age is said (docs/redesign/HANDOVER.md, "Bringing in sessions"; found.js,
// `nameOf`, `ago`, `span`, `since`). One rule for the sheet, a project's Earlier, ⌘K and the first run:
//
//   the name the person gave it here  →  Claude's title  →  the first words they typed, tidied  →  "Began with a picture"
//
// Never an id, never the name Claude Code makes up from the folder ("personal-75"), and nobody is asked to write one:
// that would cost usage. Plain functions without a clock of their own, so that all of it can be checked.

enum SessionNames {
    static let picture = "Began with a picture"
    /// Something was typed, but nothing that says what about, and Claude answered nothing.
    static let nothing = "New session"
    static let most = 72

    /// `own`: given here. `title`: Claude's. `words`: `tidy` of what was typed.
    static func name(own: String?, title: String?, words: String?) -> String {
        for s in [own, title, words] { if let s, !s.isEmpty { return s } }
        return picture
    }

    /// A title as Claude or somebody wrote it into a transcript: one line, no signs that can't be seen or that turn the
    /// direction of what stands after them, and no longer than a row could ever show. nil: nothing is left of it.
    static func title(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = String(String.UnicodeScalarView(s.unicodeScalars.prefix(1000).filter { !($0.value < 0x20 && !$0.properties.isWhitespace) && $0.value != 0x7F && !(0x202A...0x202E).contains($0.value) && !(0x2066...0x2069).contains($0.value) }))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.isEmpty ? nil : t.count > 200 ? String(t.prefix(199)) + "…" : t
    }

    /// The first words, without what isn't meant for a reader: commands, tags, pictures and pasted blocks, long paths,
    /// greetings and politeness. The first sentence, at most 72 letters, the first one large. Empty: nothing is left of it.
    static func tidy(_ typed: String) -> String {
        var t = plain(typed)
        t = polite(t)
        t = sentence(t)
        while t.hasSuffix(".") || t.hasSuffix(":") || t.hasSuffix(",") { t.removeLast() }
        if t.count > most {
            let cut = t.prefix(most)
            t = (cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)).trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.")) + "…"
        }
        guard let first = t.first, t.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
        return first.uppercased() + t.dropFirst()
    }

    /// Without commands, tags, pictures and long paths, on one line. Of a pasted wall of text only the beginning, which
    /// says what it is about: these patterns would take minutes over a megabyte of somebody's web page.
    static func plain(_ s: String) -> String {
        var t = String(String.UnicodeScalarView(unwrapped(s).unicodeScalars.prefix(most * 60)))
        // what a command was given is the person's own words: "/review the login page"
        if let a = inside("command-args", of: t) { t = a.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : a }
        t = replace(blocks, in: t, " ")
        t = replace(tags, in: t, " ")
        t = replace(marks, in: t, " ")
        t = replace(command, in: t, " ")
        t = replace(address, in: t, "$1")
        t = replace(paths, in: t, "$1")
        t = replace(signs, in: t, "")
        return t.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private static func polite(_ s: String) -> String {
        var t = s, was = ""
        while was != t { was = t; t = replace(greeting, in: t, "") }
        // "please" alone, or nothing but a greeting: what was typed is still better than nothing, but the next message comes first
        return t
    }
    /// Whether the first words say what it is about. Dots, a letter or two, or nothing but a path don't: the next message
    /// says more, and only when none does are they better than nothing.
    static func isTelling(_ typed: String, _ tidy: String) -> Bool {
        let letters = tidy.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        guard letters.count > 2 || letters.count == 2 && letters.contains(where: { !$0.isASCII }) else { return false }
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.contains(where: \.isWhitespace) || !t.contains("/")
    }

    private static func sentence(_ s: String) -> String {
        var n = 0
        for i in s.indices {
            n += 1
            guard n > 12, "?!.".contains(s[i]) else { continue }
            let next = s.index(after: i)
            if next == s.endIndex || s[next] == " " { return String(s[...i]) }
        }
        return s
    }
    /// Without the blocks it begins with (a notice, what a command printed), however long they are, each looked at once.
    /// What a command was given stays: it is the person's own.
    private static func unwrapped(_ s: String) -> Substring {
        var t = s[...]
        for _ in 0..<40 {
            t = t.drop { $0.isWhitespace }
            guard t.first == "<" else { return t }
            let name = t.dropFirst().prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            guard name.first?.isLetter == true, !name.hasPrefix("command-"), let end = t.range(of: "</\(name)>", options: .literal) else { return t }
            t = t[end.upperBound...]
        }
        return t
    }
    private static func inside(_ tag: String, of s: String) -> String? {
        guard let a = s.range(of: "<\(tag)>"), let b = s.range(of: "</\(tag)>", range: a.upperBound..<s.endIndex) else { return nil }
        return String(s[a.upperBound..<b.lowerBound])
    }

    private static func make(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: o) }
    private static func replace(_ r: NSRegularExpression, in s: String, _ with: String) -> String {
        s.isEmpty ? s : r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
    }
    private static let blocks = make("<([A-Za-z][\\w-]*)(?:\\s[^<>]*)?>[\\s\\S]*?</\\1>|```[\\s\\S]*?(?:```|$)")
    private static let tags = make("</?[A-Za-z][\\w-]*(?:\\s[^<>]*)?/?>")
    private static let marks = make("\\[(?:Image|Pasted|Attached|Request interrupted)[^\\]]*\\]", .caseInsensitive)
    private static let command = make("^\\s*/[\\w:-]+(?=\\s|$)")
    /// A long path keeps its last part.
    private static let paths = make("(?:~|\\.{1,2})?(?:/[\\w.@%+-]+)+/([\\w.@%+-]+)/?")
    private static let address = make("https?://(?:www\\.)?([\\w.-]+)[^\\s]*", .caseInsensitive)
    /// Headings, quotes and lists of Markdown at the start of a line, and marks for bold and code.
    private static let signs = make("^[ \\t]*(?:#{1,6}|>|[-*•])[ \\t]+|\\*\\*|`", .anchorsMatchLines)
    private static let greeting = make("^(?:hey|hi|hello|ok(?:ay)?|so|claude|please|pls|can you|could you|would you|will you|i want you to|i need you to|i(?:’|')d like you to|kindly)\\b[\\s,.!:]*", .caseInsensitive)
}

/// Days, the way lists of earlier sessions say them.
enum SessionDays {
    /// Weeks from Monday, as the design has them, and the months that `months` names, whatever calendar the Mac is set to:
    /// some have thirteen, and other years.
    static var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .current; c.firstWeekday = 2; return c }

    static func days(_ d: Date, _ now: Date, _ c: Calendar = calendar) -> Int { max(0, c.dateComponents([.day], from: c.startOfDay(for: d), to: c.startOfDay(for: now)).day ?? 0) }

    /// "Today", "Yesterday", "3 days ago", "17 Dec", "Mar 2025".
    static func ago(_ d: Date, _ now: Date, _ c: Calendar = calendar) -> String {
        let n = days(d, now, c)
        if n < 1 { return "Today" }
        if n < 2 { return "Yesterday" }
        if n < 7 { return "\(n) days ago" }
        let x = c.dateComponents([.year, .month, .day], from: d)
        let m = months[(x.month ?? 1) - 1].prefix(3)
        return x.year == c.component(.year, from: now) ? "\(x.day ?? 1) \(m)" : "\(m) \(x.year ?? 0)"
    }

    /// The heading it stands under: this week, last week, the rest of this month, the two months before it, the rest of the
    /// year, then years.
    static func span(_ d: Date, _ now: Date, _ c: Calendar = calendar) -> String {
        let n = days(d, now, c), monday = (c.component(.weekday, from: now) + 5) % 7
        if n <= monday { return "This week" }
        if n <= monday + 7 { return "Last week" }
        let a = c.dateComponents([.year, .month], from: d), b = c.dateComponents([.year, .month], from: now)
        let back = ((b.year ?? 0) - (a.year ?? 0)) * 12 + (b.month ?? 0) - (a.month ?? 0), name = months[(a.month ?? 1) - 1]
        if back == 0 { return "Earlier in " + name }
        // over New Year the last two months still have their names, with the year they were in
        if back < 3 { return a.year == b.year ? name : "\(name) \(a.year ?? 0)" }
        return a.year == b.year ? "Earlier in \(a.year ?? 0)" : "\(a.year ?? 0)"
    }

    /// "3 December", "March", "March 2025".
    static func since(_ d: Date, _ now: Date, _ c: Calendar = calendar) -> String {
        let x = c.dateComponents([.year, .month, .day], from: d), m = months[(x.month ?? 1) - 1]
        guard x.year == c.component(.year, from: now) else { return "\(m) \(x.year ?? 0)" }
        return days(d, now, c) < 31 ? "\(x.day ?? 1) \(m)" : m
    }
    /// The month and the day of the week, for the search.
    static func words(_ d: Date, _ now: Date, _ c: Calendar = calendar) -> String {
        let x = c.dateComponents([.year, .month, .weekday], from: d)
        return "\(months[(x.month ?? 1) - 1]) \(x.year ?? 0) \(weekdays[(x.weekday ?? 1) - 1]) \(span(d, now, c)) \(ago(d, now, c))"
    }

    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
    static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
}
