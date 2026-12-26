import Foundation

// Open shells in the sidebar: one quiet line each under its project, after the Claude sessions, with
// a terminal for a lantern. This file says what the line reads and whether there is news; AkariSideRows draws it.
//
// A shell is called by what it does: a name the person gave it, else the command that runs once that has run for a second
// (`ls` never shows), else "Shell". Its name is strong when a command ended or printed something while nobody looked
// (TabsModel says so), and keeps that command's words until somebody does. It is in no count and has no number.
// Nothing here waits or repeats: a command's first second is one wake-up of the spine's.

struct SideShell: Equatable, Identifiable {
    var id: UUID
    /// The project it stands under.
    var project: String
    var name = "Shell"
    /// All of the command, where `name` is only its telling part.
    var command: String?
    /// A command runs, and has for a moment.
    var runs = false
    /// Something came while nobody looked; and the command that ended then went wrong.
    var news = false, failed = false
    /// It ended by itself, and stays until it is closed.
    var ended = false

    /// The words at the end of the line.
    var end: String { ended ? "Ended" : failed ? "Failed" : "" }
    var spoken: String {
        var says = [name == "Shell" || name.hasPrefix("Shell ") ? name : name + ". Shell"]
        if ended { says.append("Ended") } else if failed { says.append("Failed") } else if runs { says.append("Running") }
        if news { says.append("New since you looked") }
        return says.joined(separator: ". ") + "."
    }
}

enum ShellWords {
    /// A command is worth its name after this long.
    static let settles: TimeInterval = 1

    /// `given`: the person's own name for it. `title`: what its program calls it, where the shell doesn't tell its commands.
    /// `folder`: where it is, when that isn't the project's own folder. `number`: which of several.
    struct Facts {
        var given: String?, title = ""
        var last: CommandBlock?
        var news = false, ended = false
        var folder: String?, number = 1
    }

    static func line(_ id: UUID, project: String, _ f: Facts, now: Date = Date()) -> SideShell {
        var s = SideShell(id: id, project: project, news: f.news, ended: f.ended)
        let long = f.last.map { ($0.finishedAt ?? now).timeIntervalSince($0.startedAt) >= settles } ?? false
        s.runs = !f.ended && long && f.last?.isRunning == true
        // over and not looked at yet: the news is about that one
        let over = long && f.last?.isRunning == false && f.news
        // stopped by the person (⌃C, a signal) is no failure
        s.failed = !f.ended && over && ![0, 130, 143].contains(f.last?.exitCode ?? 0)
        let command = (s.runs || over ? f.last?.command : nil).map(LauncherFormat.oneLine)
        if let g = f.given?.trimmingCharacters(in: .whitespacesAndNewlines), !g.isEmpty { s.name = g; s.command = command; return s }
        if let command {
            let short = Self.short(command)
            if !short.isEmpty { s.name = short; s.command = short == command ? nil : command; return s }
        }
        if f.last == nil, let t = useful(f.title) { s.name = t; return s }
        s.name = (f.number > 1 ? "Shell \(f.number)" : "Shell") + (f.folder.map { " in " + $0 } ?? "")
        return s
    }

    /// The telling part of a command, whose end fades like any name: without what only prepares it ("cd web &&"), without
    /// variables set for it (they may be secrets), and with the program's name instead of its path.
    static func short(_ command: String) -> String {
        var rest = Substring(LauncherFormat.oneLine(command))
        while rest.hasPrefix("cd "), let r = rest.range(of: "&&") ?? rest.range(of: ";") { rest = rest[r.upperBound...].drop { $0 == " " } }
        while let word = rest.split(separator: " ", maxSplits: 1).first, let eq = word.firstIndex(of: "="), eq > word.startIndex,
              word[..<eq].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
            // a value in quotes may hold spaces
            var end = word.endIndex
            if let q = word[word.index(after: eq)...].first, q == "\"" || q == "'" {
                let from = rest.index(eq, offsetBy: 2, limitedBy: rest.endIndex) ?? rest.endIndex
                guard let close = rest[from...].firstIndex(of: q) else { return "" }
                end = rest.index(after: close)
            }
            rest = rest[end...].drop { $0 == " " }
        }
        guard let program = rest.split(separator: " ", maxSplits: 1).first else { return "" }
        guard program.contains("/"), !program.hasSuffix("/"), let name = program.split(separator: "/").last, !program.contains("\\"), !"\"'".contains(program.first!) else { return String(rest) }
        return String(name) + rest[program.endIndex...]
    }

    /// A title that says something: not the shell's own name, and not where it is ("ada@mac: ~/Code").
    static func useful(_ title: String) -> String? {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !["zsh", "bash", "fish", "sh", "-zsh", "-bash", "Shell", "Terminal"].contains(t), !t.contains("@"), !t.contains("~"), !t.hasPrefix("/") else { return nil }
        return t
    }

    /// Whose shell it is. The project it is in by its folder, as long as that is one of the `known`; else the nearest of them
    /// around it; else where it was opened. So `cd /tmp` neither moves it nor makes a project of /tmp.
    static func home(cwd key: String, opened: String, known: Set<String>) -> String {
        if known.contains(key) || key == opened { return key }
        if let around = known.union([opened]).filter({ key.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) { return around }
        return opened
    }
}

/// "Shell 2": each keeps its number for as long as it is open, and a number is free again when its shell is closed.
struct ShellNumbers {
    private var by: [UUID: (project: String, n: Int)] = [:]
    /// The shells there are now, in the order of their tabs, with their projects; back come the numbers to show. The only
    /// shell of a project needs none.
    mutating func take(_ all: [(id: UUID, project: String)]) -> [UUID: Int] {
        let here = Dictionary(all.map { ($0.id, $0.project) }, uniquingKeysWith: { a, _ in a })
        by = by.filter { here[$0.key] == $0.value.project }
        for s in all where by[s.id] == nil {
            let taken = Set(by.values.filter { $0.project == s.project }.map(\.n))
            by[s.id] = (s.project, (1...).first { !taken.contains($0) }!)
        }
        let many = Dictionary(all.map { ($0.project, 1) }, uniquingKeysWith: +)
        return by.compactMapValues { many[$0.project] ?? 0 > 1 ? $0.n : 1 }
    }
}
