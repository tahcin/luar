import Foundation

// The words for what Claude does: a tool call or a shell command as one short line. One place, so the sidebar, the
// session's Overview, the project page's "What ran" and the popover say the same thing the same way.
//
// Everything here is text from a transcript shown as data: one line, clipped, without control characters. Pure.

/// What a shell command is for, and what to call it.
struct CommandWords: Equatable {
    enum Kind: String {
        case server, watch, test, build, install, commit, push, pullRequest, git, search, look, other
        /// Worth a line in "What ran" by itself. Claude looks around with dozens of `rg` and `cat` a turn.
        var notable: Bool { self != .search && self != .look && self != .git }
    }

    var kind: Kind
    /// The program that matters ("npm", "xcodebuild"), without its path.
    var program: String

    /// "Dev server", "Tests", "Build": what it is called in a list. nil for `other`, whose own words say more.
    var name: String? {
        switch kind {
        case .server: return program == "storybook" ? "Storybook" : "Dev server"
        case .watch: return "Tests, watching"
        case .test: return "Tests"
        case .build: return "Build"
        case .install: return "Install"
        case .commit: return "Commit"
        case .push: return "Push"
        case .pullRequest: return "Pull request"
        case .git: return "Git"
        case .search: return "Searched the code"
        case .look: return "Looked around"
        case .other: return nil
        }
    }

    static func read(_ command: String) -> CommandWords {
        // The most telling part of `cd web && npm test | tail -5`: anything over a look around; the first of equals.
        var best = CommandWords(kind: .look, program: "")
        var rank = -1
        for part in parts(command).prefix(40) {
            guard let one = classify(part) else { continue }
            let r = one.kind == .look ? 0 : one.kind == .search || one.kind == .git ? 1 : one.kind == .other ? 2 : 3
            if r > rank { best = one; rank = r }
        }
        return rank < 0 ? CommandWords(kind: .other, program: "") : best
    }

    /// The command split at `&&`, `||`, `;`, `|`, `&` and newlines outside quotes, each part as words.
    static func parts(_ command: String) -> [[String]] {
        var out: [[String]] = [], words: [String] = [], word = "", quote: Character?, has = false, escaped = false
        func endWord() { if has { words.append(word) }; word = ""; has = false }
        func endPart() { endWord(); if !words.isEmpty { out.append(words) }; words = [] }
        for ch in command.prefix(4000) {
            if escaped { word.append(ch); has = true; escaped = false; continue }
            if let q = quote {
                if ch == q { quote = nil } else if ch == "\\", q == "\"" { escaped = true } else { word.append(ch) }
                continue
            }
            switch ch {
            case "\\": escaped = true
            case "'", "\"": quote = ch; has = true
            case " ", "\t": endWord()
            case "&" where word.hasSuffix(">") || word.hasSuffix("<"): word.append(ch)   // 2>&1
            case "&", "|", ";", "\n", "(", ")": endPart()
            default: word.append(ch); has = true
            }
        }
        endPart()
        return out
    }

    private static let wrappers: Set<String> = ["sudo", "time", "nohup", "nice", "command", "exec", "env", "caffeinate", "npx", "bunx", "pnpx", "uvx", "then", "do", "else", "if", "while", "!", "{"]
    private static let looks: Set<String> = ["cat", "ls", "head", "tail", "wc", "sed", "awk", "sort", "uniq", "cut", "tr", "echo", "printf", "pwd", "stat", "file", "du", "df", "which", "type", "jq",
                                             "tree", "less", "more", "date", "test", "[", "true", "false", "cd", "export", "source", ".", "set", "sleep", "xargs", "tee", "column", "diff", "basename", "dirname", "ps", "lsof", "fi", "done", "for", "wait", "read"]
    private static let searches: Set<String> = ["rg", "grep", "egrep", "fgrep", "ugrep", "find", "fd", "ag", "ack", "mdfind"]

    private static func classify(_ words: [String]) -> CommandWords? {
        var w = words[...]
        // `FOO=1 timeout 60 npx vitest`: past the settings and the wrappers.
        while let first = w.first {
            if first.contains("="), let c = first.first, c.isLetter || c == "_", !first.contains("/") || first.firstIndex(of: "=")! < first.firstIndex(of: "/")! { w = w.dropFirst(); continue }
            if first == "timeout" || first == "gtimeout" {
                w = w.dropFirst()
                while let a = w.first, a.hasPrefix("-") || a.first?.isNumber == true { w = w.dropFirst() }
                continue
            }
            guard wrappers.contains(first) else { break }
            w = w.dropFirst()
            while let a = w.first, a.hasPrefix("-") || (first == "nice" && Int(a) != nil) { w = w.dropFirst() }
        }
        guard let head = w.first else { return nil }
        let program = (head as NSString).lastPathComponent
        let rest = Array(w.dropFirst()), plain = rest.filter { !$0.hasPrefix("-") }
        let verb = plain.first ?? ""
        func says(_ k: Kind) -> CommandWords { CommandWords(kind: k, program: program) }
        /// A script's or tool's own name says what it does: "test:e2e", "dev", "storybook".
        func script(_ name: String) -> CommandWords {
            let n = name.lowercased()
            if n.contains("storybook") { return CommandWords(kind: n.contains("build") ? .build : .server, program: "storybook") }
            if n.contains("test") || n.contains("spec") || ["e2e", "vitest", "jest", "playwright", "pytest", "mocha", "cypress"].contains(n) {
                return says(n.contains("watch") || rest.contains { $0 == "--watch" || $0 == "-w" || $0 == "--watchAll" } ? .watch : .test)
            }
            if n == "dev" || n == "start" || n == "serve" || n == "preview" || n.hasPrefix("dev:") || n.hasPrefix("start:") || n.hasPrefix("serve:") { return says(.server) }
            if n.hasPrefix("build") || n == "compile" || n == "bundle" { return says(.build) }
            return says(.other)
        }
        if looks.contains(program) { return says(.look) }
        if searches.contains(program) { return says(.search) }
        switch program {
        case "git":
            // Past `git -C folder -c a=b`.
            var g = rest[...]
            while let a = g.first, a.hasPrefix("-") { g = g.dropFirst(a == "-C" || a == "-c" ? 2 : 1) }
            return says(g.first == "commit" ? .commit : g.first == "push" ? .push : .git)
        case "gh": return says(verb == "pr" && plain.dropFirst().first == "create" ? .pullRequest : .other)
        case "npm", "pnpm", "yarn", "bun", "deno":
            if verb == "run" || verb == "run-script" || verb == "exec" || verb == "dlx" || verb == "task" { return script(plain.dropFirst().first ?? "") }
            if ["install", "i", "ci", "add", "remove", "uninstall", "update", "upgrade"].contains(verb) || (program == "yarn" && verb.isEmpty) { return says(.install) }
            return script(verb)
        case "pip", "pip3", "brew", "gem", "bundle", "poetry", "uv", "apt", "apt-get", "pod":
            if ["install", "add", "sync", "update", "upgrade"].contains(verb) { return says(.install) }
            if verb == "run" || verb == "exec" { return script(plain.dropFirst().first ?? "") }
            return says(.other)
        case "vitest", "jest", "playwright", "pytest", "mocha", "cypress", "rspec", "phpunit", "ctest", "tox", "nextest": return script(program)
        case "vite", "next", "nuxt", "astro", "remix", "ng", "webpack", "wrangler", "parcel", "gatsby", "expo", "rails", "hugo", "jekyll", "flask", "uvicorn", "gunicorn", "nodemon", "http-server", "live-server", "serve", "storybook", "caddy", "nginx":
            if verb.hasPrefix("build") || verb == "export" { return says(.build) }
            if verb == "test" { return says(.test) }
            return says(.server)
        case "tsc", "xcodebuild", "make", "ninja", "cmake", "gradle", "gradlew", "mvn", "mvnw", "swiftc", "clang", "gcc", "esbuild", "rollup", "turbo", "nx":
            if plain.contains(where: { $0 == "test" || $0.hasPrefix("test:") }) { return says(.test) }
            if ["run", "dev", "serve", "start"].contains(verb), program != "xcodebuild" { return script(verb == "run" ? plain.dropFirst().first ?? "" : verb) }
            return says(verb == "install" ? .install : .build)
        case "swift", "cargo", "go", "dotnet", "zig", "flutter":
            switch verb {
            case "test", "nextest": return says(.test)
            case "build", "check", "clippy", "vet": return says(.build)
            case "install", "get", "add": return says(.install)
            default: return says(.other)
            }
        case "docker", "docker-compose", "podman":
            if verb == "build" { return says(.build) }
            return says(plain.contains("up") ? .server : .other)
        case "python", "python3", "node", "ruby", "php", "tsx", "ts-node":
            if let i = rest.firstIndex(of: "-m"), i + 1 < rest.count {
                let m = rest[i + 1]
                if m == "http.server" { return says(.server) }
                return ["pytest", "unittest"].contains(m) ? says(.test) : m == "pip" ? says(.install) : says(.other)
            }
            if program == "php", rest.contains("-S") { return says(.server) }
            if rest.contains("--test") || (verb as NSString).lastPathComponent.lowercased().contains(".test.") { return says(.test) }
            return says(verb.hasSuffix("manage.py") && plain.contains("runserver") ? .server : .other)
        case "bash", "sh", "zsh": return script(((verb as NSString).lastPathComponent as NSString).deletingPathExtension)
        default:
            // A script of the project's own: ./build.sh, scripts/test.sh.
            return head.contains("/") ? script((program as NSString).deletingPathExtension) : says(.other)
        }
    }
}

/// How a test run went, from its own summary lines.
struct TestCount: Equatable {
    var passed: Int?
    var failed: Int?

    private static let rules: [(NSRegularExpression, Bool)] = [
        (#"(\d[\d,]*) (?:tests? )?(?:passed|passing|pass)\b"#, true), (#"(\d[\d,]*) (?:tests? )?(?:failed|failing|failures?|errors?)\b"#, false),
        (#"\bpass(?:ed)?:? (\d[\d,]*)"#, true), (#"\bfail(?:ed|ures)?:? (\d[\d,]*)"#, false),
    ].map { (try! NSRegularExpression(pattern: $0.0, options: .caseInsensitive), $0.1) }
    private static let executed = try! NSRegularExpression(pattern: #"Executed (\d+) tests?, with (\d+) failures?"#)

    /// The last summary in the output's end. nil when it has none in a form known here: never a guess.
    static func read(_ output: String) -> TestCount? {
        let tail = String(output.suffix(4000))
        func number(_ r: NSTextCheckingResult, _ g: Int) -> Int? {
            Range(r.range(at: g), in: tail).flatMap { Int(tail[$0].replacingOccurrences(of: ",", with: "")) }
        }
        let all = NSRange(tail.startIndex..., in: tail)
        if let m = executed.matches(in: tail, range: all).last, let n = number(m, 1), let bad = number(m, 2) { return TestCount(passed: n - bad, failed: bad) }
        // Lines that count test files or suites come first in most tools; the tests themselves come last.
        let lines = tail.split(whereSeparator: \.isNewline).filter { l in
            let s = l.lowercased()
            return !s.contains("test files") && !s.contains("test suites") && !s.contains("snapshots")
        }
        for line in lines.reversed() {
            let s = String(line), range = NSRange(s.startIndex..., in: s)
            var out = TestCount()
            for (re, good) in rules {
                guard let m = re.firstMatch(in: s, range: range), let r = Range(m.range(at: 1), in: s),
                      let n = Int(s[r].replacingOccurrences(of: ",", with: "")) else { continue }
                if good { out.passed = out.passed ?? n } else { out.failed = out.failed ?? n }
            }
            if out.passed != nil || out.failed != nil { return out }
        }
        return nil
    }
}

/// One tool call in words.
struct StepWords: Equatable {
    enum Kind: String { case read, search, edit, create, run, web, agent, ask, plan, tool }
    var kind: Kind
    /// "Reading queue.ts": while it runs.
    var doing: String
    /// "Read queue.ts": once it's over.
    var done: String
    /// "Wants to read queue.ts": while Claude waits for leave to do it.
    var wants: String
    /// The whole command, the path or the address, for the line that opens.
    var detail: String?
    var command: CommandWords?

    /// nil for calls that are bookkeeping, not something Claude did for you (its to-do list, loading a tool).
    static func read(_ name: String, _ input: [String: Any]) -> StepWords? {
        func text(_ k: String) -> String? { (input[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        func file(_ k: String) -> String { text(k).map { clip(($0 as NSString).lastPathComponent, 48) } ?? "a file" }
        func say(_ kind: Kind, _ verb: (String, String, String), _ rest: String, detail: String? = nil) -> StepWords {
            let r = rest.isEmpty ? "" : " " + rest
            return StepWords(kind: kind, doing: cap(verb.1) + r, done: cap(verb.2) + r, wants: "Wants to " + verb.0 + r, detail: detail)
        }
        switch name {
        case "Read", "NotebookRead": return say(.read, ("read", "reading", "read"), file(input["file_path"] == nil ? "notebook_path" : "file_path"), detail: text("file_path"))
        case "Edit", "MultiEdit": return say(.edit, ("edit", "editing", "edited"), file("file_path"), detail: text("file_path"))
        case "NotebookEdit": return say(.edit, ("edit", "editing", "edited"), file("notebook_path"), detail: text("notebook_path"))
        case "Write": return say(.create, ("write", "writing", "wrote"), file("file_path"), detail: text("file_path"))
        case "Grep": return say(.search, ("search", "searching", "searched"), "for " + (text("pattern").map { "“\(clip($0, 32))”" } ?? "something"), detail: text("pattern"))
        case "Glob": return say(.search, ("look", "looking", "looked"), "for " + (text("pattern").map { clip($0, 32) } ?? "files"), detail: text("pattern"))
        case "LS": return say(.search, ("list", "listing", "listed"), file("path"), detail: text("path"))
        case "Bash", "PowerShell": return bash(text("command") ?? "", text("description"))
        case "WebSearch": return say(.web, ("search", "searching", "searched"), "the web", detail: text("query"))
        case "WebFetch": return say(.web, ("read", "reading", "read"), text("url").flatMap { URLComponents(string: $0)?.host }.map { clip($0, 48) } ?? "a web page", detail: text("url"))
        case "Agent", "Task": return say(.agent, ("hand off", "handing off", "handed off"), text("description").map { "“\(clip($0, 48))”" } ?? "a task", detail: text("description"))
        case "AskUserQuestion":
            let first = (input["questions"] as? [[String: Any]])?.first?["question"] as? String
            let q = first.map { clip($0, 80) }
            return StepWords(kind: .ask, doing: q ?? "Asks you a question", done: "Asked you a question", wants: q ?? "Asks you a question", detail: first.map { clip($0, 2000) })
        case "ExitPlanMode": return StepWords(kind: .plan, doing: "Has a plan for you to read", done: "Made a plan", wants: "Has a plan for you to read", detail: nil)
        case "Skill": return say(.tool, ("use", "using", "used"), "the \(clip(text("skill") ?? "right", 32)) skill")
        case "Monitor": return say(.run, ("wait", "waiting", "waited"), "for a command")
        case "TaskStop", "KillShell": return say(.run, ("stop", "stopping", "stopped"), "a command")
        case "SendMessage": return say(.agent, ("write", "writing", "wrote"), "to a subagent")
        case "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList", "TaskGet", "ToolSearch", "EnterPlanMode", "BashOutput", "TaskOutput", "mcp__ccd_turn__update_plan", "SubagentHandback": return nil
        default:
            guard name.hasPrefix("mcp__") else { return say(.tool, ("use", "using", "used"), clip(name, 40)) }
            let p = name.dropFirst(5).components(separatedBy: "__")
            let server = clip((p.first ?? "a tool").replacingOccurrences(of: "_", with: " "), 32)
            return say(.tool, ("use", "using", "used"), server, detail: p.count > 1 ? clip(p[1].replacingOccurrences(of: "_", with: " "), 60) : nil)
        }
    }

    private static func bash(_ command: String, _ description: String?) -> StepWords {
        let c = CommandWords.read(command)
        func make(_ doing: String, _ done: String, _ wants: String) -> StepWords {
            StepWords(kind: c.kind == .search ? .search : .run, doing: doing, done: done, wants: wants, detail: command, command: c)
        }
        // Claude's own description ("Run the calendar test") says it best, when its verb is one we can turn.
        if let d = description.map({ clip($0, 72) }), let v = Verb.turn(d) { return make(v.doing, v.done, "Wants to " + v.plain) }
        switch c.kind {
        case .test, .watch: return make("Running tests", "Ran the tests", "Wants to run the tests")
        case .build: return make("Building", "Built it", "Wants to build it")
        case .install: return make("Installing packages", "Installed packages", "Wants to install packages")
        case .commit: return make("Committing", "Committed", "Wants to commit")
        case .push: return make("Pushing", "Pushed", "Wants to push")
        case .pullRequest: return make("Opening a pull request", "Opened a pull request", "Wants to open a pull request")
        case .server: return make("Starting the server", "Started the server", "Wants to start the server")
        case .search: return make("Searching the code", "Searched the code", "Wants to search the code")
        default:
            let p = c.program.isEmpty ? "a command" : clip(c.program, 32)
            return make("Running \(p)", "Ran \(p)", "Wants to run \(p)")
        }
    }

    static func cap(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    /// One line of someone else's text: no control or direction-changing characters, spaces squeezed, cut with an ellipsis.
    static func clip(_ s: String, _ n: Int) -> String {
        var out = "", space = false, count = 0
        for ch in s.prefix(n * 4 + 64) {
            if ch.isWhitespace || ch.isNewline { space = !out.isEmpty; continue }
            if ch.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) }) { continue }
            if space { out += " "; count += 1; space = false }
            if count >= n { return out.trimmingCharacters(in: .whitespaces) + "…" }
            out.append(ch); count += 1
        }
        return out
    }
}

/// "Run the tests" → "Running the tests", "Ran the tests", "run the tests". Only for verbs in the table: English is
/// too irregular to guess, and a wrong form reads worse than a plainer line.
enum Verb {
    private static let forms: [String: (String, String)] = {
        var t: [String: (String, String)] = [:]
        for w in ["add", "analyze", "analyse", "ask", "await", "benchmark", "boot", "check", "clean", "clear", "commit", "compare", "compile", "compute", "configure", "confirm", "convert", "copy", "count", "create", "debug",
                  "delete", "deploy", "detect", "diff", "download", "dump", "edit", "ensure", "examine", "execute", "explore", "export", "extract", "fetch", "filter", "format", "generate", "grep", "identify", "import",
                  "inspect", "install", "kill", "launch", "lint", "list", "load", "locate", "look", "measure", "merge", "monitor", "move", "open", "parse", "patch", "ping", "poll", "prepare", "preview", "print", "probe",
                  "profile", "pull", "push", "query", "rebase", "rebuild", "reload", "remove", "rename", "render", "replace", "reproduce", "resolve", "restart", "restore", "resume", "retry", "review", "sample", "save", "scan", "search",
                  "serve", "sort", "stage", "start", "stop", "summarize", "sync", "tail", "test", "time", "trace", "trigger", "try", "type-check", "typecheck", "uninstall", "unpack", "update", "upgrade", "upload", "validate", "verify", "view", "wait", "watch", "zip"] {
            t[w] = regular(w)
        }
        for (w, i, p) in [("run", "running", "ran"), ("re-run", "re-running", "re-ran"), ("rerun", "rerunning", "reran"), ("build", "building", "built"), ("find", "finding", "found"), ("get", "getting", "got"), ("read", "reading", "read"),
                          ("write", "writing", "wrote"), ("show", "showing", "showed"), ("see", "seeing", "saw"), ("set", "setting", "set"), ("make", "making", "made"), ("take", "taking", "took"), ("split", "splitting", "split"),
                          ("reset", "resetting", "reset"), ("undo", "undoing", "undid"), ("send", "sending", "sent"), ("put", "putting", "put"), ("tag", "tagging", "tagged"), ("stat", "checking", "checked"), ("draw", "drawing", "drew"),
                          ("map", "mapping", "mapped"), ("trim", "trimming", "trimmed"), ("strip", "stripping", "stripped"), ("quit", "quitting", "quit")] { t[w] = (i, p) }
        return t
    }()

    private static func regular(_ w: String) -> (String, String) {
        // Short verbs that double their last letter.
        if ["commit", "stop", "scan", "diff", "zip", "debug", "grep"].contains(w) {
            return w == "diff" ? ("diffing", "diffed") : (w + String(w.last!) + "ing", w + String(w.last!) + "ed")
        }
        if w.hasSuffix("e") { return (w.dropLast() + "ing", w + "d") }
        if w.hasSuffix("y"), let b = w.dropLast().last, !"aeiou".contains(b) { return (w + "ing", w.dropLast() + "ied") }
        return (w + "ing", w + "ed")
    }

    static func turn(_ sentence: String) -> (doing: String, done: String, plain: String)? {
        let s = sentence.hasSuffix(".") && !sentence.hasSuffix("..") ? String(sentence.dropLast()) : sentence
        guard let first = s.split(separator: " ", maxSplits: 1).first, let f = forms[first.lowercased()] else { return nil }
        let rest = String(s.dropFirst(first.count))
        return (StepWords.cap(f.0) + rest, StepWords.cap(f.1) + rest, first.lowercased() + rest)
    }
}
