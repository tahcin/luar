import Foundation

/// R2: finds the URL or file path under one cell of terminal text. Pure: rows of cells in, a match
/// out; the file system is reached only through `kind`, so tests can fake it.
///
/// Handles what Claude Code and shells print:
/// - URLs: http(s)://, file://, mailto:, and bare www.
/// - Paths: absolute, ~/…, ./…, ../…, relative (resolved against `cwd`), bare file names with an
///   extension, and a `:line[:col]` (or `:line-line`) suffix, as in `src/foo.swift:42`.
/// - Surrounding punctuation, quotes, Markdown `**`/backticks, unbalanced brackets, `@` mentions and
///   Claude's tool labels (`Update(src/foo.swift)`) are stripped.
/// - Box-drawing and other UI symbols (│ ⏺ ⎿ ● …) end a token, so paths inside Claude's boxes work.
/// - Soft-wrapped rows (`isWrapped`) are joined. A path the program hard-wrapped itself (Ink does,
///   inside Claude's UI) is joined across row ends too, but only when the joined path exists.
///
/// A path only matches if it exists on disk (one stat per candidate, at most a handful per lookup).
struct LinkDetector {
    struct Cell: Equatable {
        var ch: Character
        /// Columns the character takes; 0 for the trailing half of a wide character.
        var width: Int
    }

    struct Row: Equatable {
        var cells: [Cell]
        /// This row continues the one above it (a soft wrap).
        var isWrapped: Bool

        init(cells: [Cell], isWrapped: Bool = false) {
            self.cells = cells
            self.isWrapped = isWrapped
        }

        /// One cell per Character (tests; East Asian wide characters are not doubled).
        init(_ text: String, wrapped: Bool = false) {
            cells = text.map { Cell(ch: $0, width: 1) }
            isWrapped = wrapped
        }
    }

    /// Columns a match covers on one row (row indexes are the caller's `rows` indexes).
    struct Span: Equatable {
        var row: Int
        var cols: Range<Int>
    }

    enum Target: Equatable {
        case web(URL)
        case file(path: String, line: Int?, column: Int?, isDirectory: Bool)
    }

    struct Match: Equatable {
        /// The text that matched, after trimming (for a path, with its :line suffix).
        var text: String
        var target: Target
        var spans: [Span]
    }

    enum FileKind { case file, directory }

    /// Folder relative paths are resolved against: the session's latest OSC 7 cwd, else its launch cwd.
    var cwd: String?
    var home: String = NSHomeDirectory()
    var kind: (String) -> FileKind? = LinkDetector.statKind

    static func statKind(_ path: String) -> FileKind? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return (st.st_mode & S_IFMT) == S_IFDIR ? .directory : .file
    }

    // MARK: Entry points

    /// The match covering column `col` of `rows[row]`, if any.
    func match(rows: [Row], row: Int, col: Int) -> Match? {
        guard rows.indices.contains(row) else { return nil }
        let line = LogicalLine(rows: rows, row: row)
        guard let i = line.index(row: row, col: col), !Self.isBoundary(line.chars[i]) else { return nil }
        var (l, r) = line.token(around: i)

        // A token running into a row end (or starting a row) may be the piece of a path the program
        // wrapped itself. Try the joined path first: the first piece alone is often a real folder.
        if let joined = joinedAcrossRows(rows: rows, line: line, token: l..<r, at: i),
           let m = resolve(joined.line, token: joined.token, at: joined.index, pathsOnly: true) {
            return m
        }
        if let m = resolve(line, token: l..<r, at: i, pathsOnly: false) { return m }
        // `--file=src/foo.swift`, `path:src/foo.swift`: nothing found for the whole token, so look at
        // the part after the last '=' before the click.
        if let eq = line.chars[l..<i].lastIndex(of: "=") {
            l = eq + 1
            if l < r, let m = resolve(line, token: l..<r, at: i, pathsOnly: false) { return m }
        }
        return nil
    }

    /// Convenience for a single unwrapped row of text (tests, debugging).
    func match(line: String, col: Int) -> Match? {
        match(rows: [Row(line)], row: 0, col: col)
    }

    // MARK: Candidates

    /// Tries the token, then the piece of it between brackets/commas around the click.
    private func resolve(_ line: LogicalLine, token: Range<Int>, at i: Int, pathsOnly: Bool) -> Match? {
        var candidates = [token]
        let soft: Set<Character> = ["(", ")", "[", "]", "{", "}", ",", ";"]
        if !soft.contains(line.chars[i]) {
            var l = i, r = i + 1
            while l > token.lowerBound, !soft.contains(line.chars[l - 1]) { l -= 1 }
            while r < token.upperBound, !soft.contains(line.chars[r]) { r += 1 }
            if l..<r != token { candidates.append(l..<r) }
        }
        for c in candidates {
            guard let t = Self.trim(line.chars, c), t.contains(i) else { continue }
            let text = String(line.chars[t])
            if !pathsOnly, let url = Self.webURL(text) {
                return Match(text: text, target: .web(url), spans: line.spans(t))
            }
            if let target = fileTarget(text, after: line.chars[t.upperBound...]) {
                return Match(text: text, target: target, spans: line.spans(t))
            }
        }
        return nil
    }

    /// Strips wrapping punctuation from both ends; nil if nothing is left.
    static func trim(_ chars: [Character], _ range: Range<Int>) -> Range<Int>? {
        var l = range.lowerBound, r = range.upperBound
        let leading: Set<Character> = ["*", "@", ":", ",", ";", "!", "?"]
        let trailing: Set<Character> = [".", ",", ";", ":", "!", "?", "*", ">"]
        let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
        let closers: [Character: Character] = [")": "(", "]": "[", "}": "{"]
        func count(_ c: Character) -> Int { chars[l..<r].reduce(0) { $1 == c ? $0 + 1 : $0 } }
        var changed = true
        while changed, l < r {
            changed = false
            let first = chars[l], last = chars[r - 1]
            if leading.contains(first) {
                l += 1; changed = true; continue
            }
            if let close = pairs[first], count(first) > count(close) { l += 1; changed = true; continue }
            if trailing.contains(last) { r -= 1; changed = true; continue }
            if let open = closers[last], count(last) > count(open) { r -= 1; changed = true; continue }
            // A bracket pair around the whole thing: "(src/a.swift)".
            if let close = pairs[first], last == close, r - l > 2 { l += 1; r -= 1; changed = true; continue }
        }
        return l < r ? l..<r : nil
    }

    static func webURL(_ text: String) -> URL? {
        let lower = text.lowercased()
        var s = text
        if lower.hasPrefix("www.") {
            guard text.dropFirst(4).contains(".") else { return nil }
            s = "https://" + text
        } else if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard text.count > (lower.hasPrefix("https") ? 8 : 7) else { return nil }
        } else if lower.hasPrefix("mailto:") {
            guard text.count > 7, text.contains("@") else { return nil }
        } else {
            return nil
        }
        let url = URL(string: s) ?? s.addingPercentEncoding(withAllowedCharacters: urlAllowed).flatMap(URL.init(string:))
        guard let url, let scheme = url.scheme?.lowercased() else { return nil }
        if scheme != "mailto", (url.host ?? "").isEmpty { return nil }
        return url
    }

    private static let urlAllowed: CharacterSet = {
        var s = CharacterSet.urlQueryAllowed
        s.formUnion(.urlPathAllowed)
        s.insert(charactersIn: "#%")
        return s
    }()

    /// `text` as an existing file or folder (with an optional :line[:col] suffix). `after` is the
    /// text following it on the line, for Python's `File "x.py", line 42`.
    func fileTarget(_ text: String, after: ArraySlice<Character>) -> Target? {
        if text.lowercased().hasPrefix("file://") {
            guard let url = URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: Self.urlAllowed).flatMap(URL.init(string:)),
                  url.isFileURL, let k = kind(url.path) else { return nil }
            return .file(path: url.path, line: nil, column: nil, isDirectory: k == .directory)
        }
        if text.contains("://") { return nil }
        let python = Self.pythonLine(after)
        let (path, line, column) = Self.splitLineSuffix(text)
        var tries: [(String, Int?, Int?)] = []
        if path != text { tries.append((path, line, column)) }
        tries.append((text, python, nil))
        for (p, line, column) in tries where Self.looksLikePath(p) {
            // A bare word ("src", "tests") is only a link when it names a file, not a folder.
            let bareWord = !p.contains("/") && !p.hasPrefix("~") && !p.contains(".")
            for candidate in expand(p) {
                guard let k = kind(candidate), !(bareWord && k == .directory) else { continue }
                return .file(path: candidate, line: line, column: column, isDirectory: k == .directory)
            }
        }
        return nil
    }

    /// Absolute forms of a path to try, in order.
    private func expand(_ p: String) -> [String] {
        // Drops "." and ".." but, unlike standardizingPath, keeps /private/tmp as written.
        func std(_ s: String) -> String { URL(fileURLWithPath: s).standardized.path }
        if p.hasPrefix("/") { return [std(p)] }
        if p == "~" { return [home] }
        if p.hasPrefix("~/") { return [std(home + p.dropFirst())] }
        if p.hasPrefix("~") { return [] }   // ~user: not resolved
        guard let cwd, !cwd.isEmpty else { return [] }
        var out = [std(cwd + "/" + p)]
        // git diff headers: "a/src/foo.swift", "b/src/foo.swift".
        if p.hasPrefix("a/") || p.hasPrefix("b/") { out.append(std(cwd + "/" + p.dropFirst(2))) }
        return out
    }

    /// "src/a.swift:42:7" → ("src/a.swift", 42, 7); "a.swift:10-20" → ("a.swift", 10, nil).
    static func splitLineSuffix(_ text: String) -> (String, Int?, Int?) {
        let chars = Array(text)
        var groups: [Int] = []
        var end = chars.count
        while groups.count < 2 {
            var j = end
            while j > 0, chars[j - 1].isASCII, chars[j - 1].isNumber { j -= 1 }
            guard j < end, j > 0 else { break }
            // ":42-50": a range; keep its start.
            if chars[j - 1] == "-" || chars[j - 1] == "–", groups.isEmpty {
                var k = j - 1
                while k > 0, chars[k - 1].isASCII, chars[k - 1].isNumber { k -= 1 }
                guard k < j - 1, k > 0, chars[k - 1] == ":" else { break }
                groups.insert(Int(String(chars[k..<(j - 1)])) ?? 0, at: 0)
                end = k - 1
                continue
            }
            guard chars[j - 1] == ":" else { break }
            groups.insert(Int(String(chars[j..<end])) ?? 0, at: 0)
            end = j - 1
        }
        guard !groups.isEmpty, end > 0 else { return (text, nil, nil) }
        let path = String(chars[..<end])
        if groups.count == 2 { return (path, groups[0], groups[1]) }
        return (path, groups[0], nil)
    }

    /// `", line 42` right after a path (Python tracebacks).
    static func pythonLine(_ after: ArraySlice<Character>) -> Int? {
        let s = String(after.prefix(24))
        guard let r = s.range(of: #"^["']?,\s*line\s+([0-9]+)"#, options: .regularExpression) else { return nil }
        let digits = s[r].reversed().prefix { $0.isNumber }.reversed()
        return Int(String(digits))
    }

    /// Cheap shape test before touching the disk.
    static func looksLikePath(_ p: String) -> Bool {
        guard p.count <= 1024, !p.contains("\u{0}") else { return false }
        if p.hasPrefix("/") || p.hasPrefix("~") || p.hasPrefix("./") || p.hasPrefix("../") { return true }
        // Must have a letter or digit; "--", "...", "+=" are not paths.
        guard p.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        if p.hasPrefix("-") { return false }   // command-line flags
        return true
    }

    // MARK: Joining hard-wrapped rows

    /// When the token touches the end of its row's content and the next row starts with more of it
    /// (or the token starts its row and the previous row ends with some), returns a line built from
    /// those pieces. Up to 3 extra rows each way.
    private func joinedAcrossRows(rows: [Row], line: LogicalLine, token: Range<Int>, at i: Int) -> (line: LogicalLine, token: Range<Int>, index: Int)? {
        var before: [(row: Int, cols: Range<Int>)] = []
        var after: [(row: Int, cols: Range<Int>)] = []
        // Forward from the logical line's last row.
        if line.tokenReachesRowEnd(token, rows: rows) {
            var r = line.lastRow + 1
            while r < rows.count, after.count < 3, !rows[r].isWrapped {
                guard let piece = Self.leadingToken(rows[r]) else { break }
                after.append((r, piece))
                if piece.upperBound < Self.contentEnd(rows[r]) { break }
                r += 1
            }
        }
        if line.tokenStartsRow(token, rows: rows) {
            var r = line.firstRow - 1
            while r >= 0, before.count < 3, !rows[r + 1].isWrapped {
                guard let piece = Self.trailingToken(rows[r]) else { break }
                before.insert((r, piece), at: 0)
                if piece.lowerBound > Self.contentStart(rows[r]) { break }
                r -= 1
            }
        }
        guard !before.isEmpty || !after.isEmpty else { return nil }
        var joined = LogicalLine()
        for p in before { joined.append(rows[p.row], row: p.row, cols: p.cols) }
        let start = joined.chars.count
        joined.append(line, range: token)
        let index = start + (i - token.lowerBound)
        for p in after { joined.append(rows[p.row], row: p.row, cols: p.cols) }
        return (joined, 0..<joined.chars.count, index)
    }

    /// First column after the row's content, ignoring trailing blanks and box borders.
    static func contentEnd(_ row: Row) -> Int {
        var c = row.cells.count
        while c > 0, isBoundary(row.cells[c - 1].ch) || row.cells[c - 1].width == 0 && c > 1 && isBoundary(row.cells[c - 2].ch) { c -= 1 }
        return c
    }

    static func contentStart(_ row: Row) -> Int {
        var c = 0
        while c < row.cells.count, isBoundary(row.cells[c].ch) { c += 1 }
        return c
    }

    /// The first non-boundary run of a row, after leading blanks and borders.
    static func leadingToken(_ row: Row) -> Range<Int>? {
        let s = contentStart(row)
        guard s < row.cells.count else { return nil }
        var e = s
        while e < row.cells.count, !isBoundary(row.cells[e].ch) { e += 1 }
        return s..<e
    }

    static func trailingToken(_ row: Row) -> Range<Int>? {
        let e = contentEnd(row)
        guard e > 0 else { return nil }
        var s = e
        while s > 0, !isBoundary(row.cells[s - 1].ch) { s -= 1 }
        return s < e ? s..<e : nil
    }

    // MARK: Characters

    /// Characters that end a token: blanks, quotes, pipes, and the symbols TUIs draw with (box
    /// drawing, blocks, geometric shapes, arrows, dingbats, braille spinners, emoji, Powerline).
    static func isBoundary(_ c: Character) -> Bool {
        if c.isWhitespace { return true }
        guard let u = c.unicodeScalars.first?.value else { return true }
        switch u {
        case 0, 0x22, 0x27, 0x60, 0x3C, 0x7C:   // NUL " ' ` < |
            return true
        case 0x00B7, 0x2022, 0x2026, 0x2018...0x201F, 0x2190...0x21FF, 0x2300...0x23FF,
             0x2500...0x25FF, 0x2600...0x27BF, 0x2800...0x28FF, 0xE000...0xF8FF, 0x1F000...0x1FAFF:
            return true
        default:
            return u < 0x20
        }
    }
}

/// Rows joined into one string with each character's cell, so a match maps back to columns.
private struct LogicalLine {
    var chars: [Character] = []
    var cells: [(row: Int, col: Int, width: Int)] = []
    var firstRow = 0
    var lastRow = 0

    init() {}

    /// The soft-wrapped line containing `row`.
    init(rows: [LinkDetector.Row], row: Int) {
        var first = row
        while first > 0, rows[first].isWrapped { first -= 1 }
        var last = row
        while last + 1 < rows.count, rows[last + 1].isWrapped { last += 1 }
        firstRow = first
        lastRow = last
        for r in first...last { append(rows[r], row: r, cols: 0..<rows[r].cells.count) }
    }

    mutating func append(_ row: LinkDetector.Row, row r: Int, cols: Range<Int>) {
        for c in cols where row.cells[c].width != 0 {
            let ch = row.cells[c].ch
            chars.append(ch == "\u{0}" ? " " : ch)
            cells.append((r, c, max(1, row.cells[c].width)))
        }
    }

    mutating func append(_ other: LogicalLine, range: Range<Int>) {
        chars += other.chars[range]
        cells += other.cells[range]
    }

    func index(row: Int, col: Int) -> Int? {
        cells.firstIndex { $0.row == row && col >= $0.col && col < $0.col + $0.width }
    }

    func token(around i: Int) -> (Int, Int) {
        var l = i, r = i + 1
        while l > 0, !LinkDetector.isBoundary(chars[l - 1]) { l -= 1 }
        while r < chars.count, !LinkDetector.isBoundary(chars[r]) { r += 1 }
        return (l, r)
    }

    func tokenReachesRowEnd(_ t: Range<Int>, rows: [LinkDetector.Row]) -> Bool {
        guard let last = cells[t].last, last.row == lastRow else { return false }
        return last.col + last.width >= LinkDetector.contentEnd(rows[lastRow])
    }

    func tokenStartsRow(_ t: Range<Int>, rows: [LinkDetector.Row]) -> Bool {
        guard let first = cells[t].first, first.row == firstRow else { return false }
        return first.col <= LinkDetector.contentStart(rows[firstRow])
    }

    /// Columns per row covered by chars[range].
    func spans(_ range: Range<Int>) -> [LinkDetector.Span] {
        var out: [LinkDetector.Span] = []
        for cell in cells[range] {
            let cols = cell.col..<(cell.col + cell.width)
            if let i = out.lastIndex(where: { $0.row == cell.row }) {
                let s = out[i].cols
                out[i].cols = min(s.lowerBound, cols.lowerBound)..<max(s.upperBound, cols.upperBound)
            } else {
                out.append(.init(row: cell.row, cols: cols))
            }
        }
        return out
    }
}
