import AppKit
import SwiftTerm

// Reading Claude Code's own screen, so Mochi only types into Claude's input when it is sure where it stands
// (G7's first prompt from a GitHub issue, IssueStart.swift) and the sidebar can tell that a new folder's trust
// question is waiting (TabsModel's start watch). Read-only: it never writes to the terminal.

/// What Claude's screen shows right now: the visible rows, the cursor, and the prompt row's typed text
/// (ghost text such as `Try "…"` or a prompt suggestion is drawn dim and doesn't count as typed).
struct ClaudeScreen {
    var lines: [String]
    var cursor: (x: Int, y: Int)
    /// The row the cursor is on when it starts with "❯" (Claude's prompt), else nil.
    var promptRow: Int?
    /// The text typed at the prompt (non-dim cells after "❯ "), "" when the input is empty.
    var typed: String?

    var inputEmpty: Bool { typed?.isEmpty == true }

    /// Reads the core's screen under the terminal lock. nil when it can't be read (not a SwiftTerm core yet).
    @MainActor
    static func read(_ core: TerminalCore) -> ClaudeScreen? {
        guard let st = core as? SwiftTermCore, let t = st.terminalView.marks.terminal else { return nil }
        var out: ClaudeScreen?
        t.terminalLock.withLock {
            let rows = t.rows, cols = t.cols
            let top = t.buffer.yDisp
            var lines: [String] = []
            lines.reserveCapacity(rows)
            for r in 0..<rows {
                guard let line = t.bufferLine(atRow: top + r) else { lines.append(""); continue }
                var s = ""
                for c in 0..<min(line.count, cols) {
                    let ch = line[c].getCharacter()
                    s.append(ch == "\u{0}" ? " " : ch)
                }
                lines.append(s.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression))
            }
            let cur = t.getCursorLocation()
            var screen = ClaudeScreen(lines: lines, cursor: cur)
            if lines.indices.contains(cur.y), lines[cur.y].hasPrefix("❯"), let line = t.bufferLine(atRow: top + cur.y) {
                screen.promptRow = cur.y
                var typed = ""
                for c in 2..<min(line.count, cols) {
                    let cd = line[c]
                    let ch = cd.getCharacter()
                    if !cd.attribute.style.contains(.dim), ch != "\u{0}" { typed.append(ch) }
                }
                screen.typed = typed.trimmingCharacters(in: .whitespaces)
            }
            out = screen
        }
        return out
    }

    /// Claude's prompt box with the cursor in it: rules above and below.
    var atPrompt: Bool {
        guard let r = promptRow, r > 0, r + 1 < lines.count else { return false }
        return lines[r - 1].hasPrefix("──") && lines[r + 1].hasPrefix("──")
    }

    /// Claude's prompt box with an empty input: the cursor right after "❯ ".
    var atEmptyPrompt: Bool { atPrompt && inputEmpty && cursor.x == 2 }

    /// What stands in Claude's input box, when something does and nothing else is up: the rows between its two rules.
    /// nil: no box, an empty one, or a choice being offered.
    var wordsInBox: [String]? {
        guard !atEmptyPrompt, !asksTrust, let top = lines.lastIndex(where: { $0.hasPrefix("❯") }), top > 0, lines[top - 1].hasPrefix("──"),
              !Self.isHighlightedChoice(lines[top]), let end = lines[(top + 1)...].firstIndex(where: { $0.hasPrefix("──") }),
              (top..<end).contains(cursor.y) else { return nil }
        if promptRow == top, end == top + 1, inputEmpty { return nil }
        return Array(lines[top..<end])
    }

    /// Claude's question before its first session in a folder. The words changed over time ("Do you trust the
    /// files in this folder?", "Quick safety check: is this a project you created or one you trust?", "Yes, I
    /// trust this folder"), so it takes a trust phrase close to a highlighted choice, with no prompt box up.
    var asksTrust: Bool { !atPrompt && Self.asksTrust(lines) }

    static func asksTrust(_ lines: [String]) -> Bool {
        // Boxed in some versions; a narrow terminal wraps the question, so the rows are read as one text.
        let rows = lines.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " │|╭╮╰╯─")) }
        guard let choice = rows.lastIndex(where: isHighlightedChoice) else { return false }
        let near = rows[max(0, choice - 16)...min(rows.count - 1, choice + 4)].filter { !$0.isEmpty }.joined(separator: " ").lowercased()
        return ["trust the files in this folder", "one you trust", "trust this folder"].contains { near.contains($0) }
    }

    /// What a permission question is about, from its own first two rows ("Edit file" over "sum.js", "Bash command" over
    /// Claude's words for it). For when the transcript can't say: Claude writes several calls down only once the first is
    /// answered, and doesn't note which of them it asks about.
    static func asksLeave(_ lines: [String]) -> String? {
        let rows = lines.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " │|╭╮╰╯")) }
        guard let choice = rows.lastIndex(where: isHighlightedChoice) else { return nil }
        return fromHead(rows, choice) ?? fromQuestion(rows[..<choice].last { !$0.isEmpty } ?? "")
    }

    /// The question itself, for when a long file has pushed its head off the screen: "Do you want to create sum.js?".
    private static func fromQuestion(_ row: String) -> String? {
        for (words, tool) in [("Do you want to create ", "Write"), ("Do you want to overwrite ", "Write"), ("Do you want to make this edit to ", "Edit")]
        where row.hasPrefix(words) && row.hasSuffix("?") {
            return StepWords.read(tool, ["file_path": String(row.dropFirst(words.count).dropLast())])?.wants
        }
        return nil
    }

    private static func fromHead(_ rows: [String], _ choice: Int) -> String? {
        guard let rule = rows[..<choice].lastIndex(where: { $0.hasPrefix("──") }), choice - rule > 2 else { return nil }
        // The plan stands above, however long it is; what can be answered says that it is one.
        if rows[choice..<min(rows.count, choice + 6)].contains(where: { $0.hasSuffix("Tell Claude what to change") }) { return StepWords.read("ExitPlanMode", [:])?.wants }
        let head = rows[(rule + 1)..<choice].prefix { !$0.hasPrefix("╌") }.filter { !$0.isEmpty }
        guard head.count >= 2 else { return nil }
        let about = head[1]
        // "Bash command · from the general-purpose agent": a subagent's question, on the session's own screen.
        let kind = head[0].components(separatedBy: " · "), agent = kind.count > 1 && kind[1].hasPrefix("from ")
        func say(_ s: String?) -> String? { agent ? s.map { $0.hasPrefix("Wants ") ? "A subagent wants " + $0.dropFirst(6) : $0 } : s }
        func file(_ tool: String) -> String? { say(StepWords.read(tool, ["file_path": about])?.wants) }
        switch kind[0].lowercased() {
        case "bash command": return say(StepWords.read("Bash", ["command": "", "description": about])?.wants)
        case "edit file": return file("Edit")
        case "create file", "write file", "overwrite file": return file("Write")
        case "read file": return file("Read")
        default: return nil
        }
    }

    /// "❯ 1. Yes, proceed", "❯ Yes, I trust this folder", "❯ 2. No, exit".
    private static func isHighlightedChoice(_ row: String) -> Bool {
        guard row.hasPrefix("❯") else { return false }
        let text = row.dropFirst().drop { $0 == " " }
        let words = text.drop { $0.isNumber }
        if words.count < text.count { return words.hasPrefix(". ") || words.hasPrefix(") ") }
        return text.hasPrefix("Yes") || text.hasPrefix("No")
    }
}
