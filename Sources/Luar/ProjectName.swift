import Foundation

/// A name for a project out of what somebody wrote for Claude to do there: two to four words that name the thing. "Build me
/// an app to track my running" is "Running app". Only words: nothing is asked of a model, and the same text always gives the
/// same name. New project shows it where the name stands, and anything written there goes over it.
enum ProjectName {
    /// Before the thing itself: how one asks for it.
    private static let asking: Set<String> = ["please", "pls", "hi", "hello", "hey", "claude", "ok", "okay", "so", "can", "could", "would", "will", "you", "i", "i'd", "id", "i'm", "im", "we", "want", "wants", "need", "like", "love", "help", "let's", "lets", "us", "me", "to", "wanna",
        "build", "make", "create", "write", "develop", "code", "design", "start", "set", "setup", "up", "add", "generate", "implement", "prototype", "scaffold", "program", "have", "get", "give", "try", "just", "quickly", "it", "should", "be", "is", "this", "there"]
    private static let articles: Set<String> = ["a", "an", "the", "my", "our", "your", "his", "her", "their", "some", "new", "own", "its", "really", "very"]
    /// After the thing: what it has, does or is made with.
    private static let ends: Set<String> = ["with", "that", "which", "who", "where", "when", "while", "so", "and", "or", "but", "in", "on", "at", "using", "from", "into", "to", "for", "as", "by", "every", "each", "because", "if", "then", "is", "are", "should", "has", "have", "can", "will", "about", "it", "without", "via", "like", "called", "named"]
    /// Words that say what kind of thing it is and nothing of what it is about.
    private static let kinds: Set<String> = ["app", "apps", "application", "website", "site", "webpage", "page", "game", "tool", "script", "program", "bot", "dashboard", "timer", "tracker", "library", "package", "extension", "plugin", "api", "server", "service", "cli", "widget", "blog", "shop", "store", "calculator", "calendar", "planner", "clock", "quiz", "generator", "converter", "database", "portfolio", "map", "diary", "journal", "list"]
    /// Passed over in what such a thing is for.
    private static let little: Set<String> = articles.union(["of", "to", "for", "that", "which", "where", "you", "i", "we", "me", "us", "it", "they", "people", "can", "will", "lets", "helps", "help", "about", "is", "are", "be", "when", "who", "in", "on", "with", "this", "all"])

    static func from(_ text: String, fits: (String) -> Bool = { _ in true }) -> String? {
        let words = said(text)
        guard !words.isEmpty else { return nil }
        func low(_ w: Word) -> String { w.text.lowercased().replacingOccurrences(of: "’", with: "'") }
        var i = 0
        // they said what it is called
        if let c = words.indices.dropLast().first(where: { ["called", "named"].contains(low(words[$0])) && !words[$0].stops }) {
            var own: [Word] = []
            for w in words[(c + 1)...] { if !own.isEmpty, ends.contains(low(w)) { break }; own.append(w); if w.stops || own.count == 4 { break } }
            let n = name(own)
            if !n.isEmpty, fits(n) { return n }
        }
        while i < words.count, asking.contains(low(words[i])) || articles.contains(low(words[i])) || ends.contains(low(words[i])) { i += 1 }
        // (nothing but asking: "make it")
        guard i < words.count else { return nil }
        // the thing: up to what it has or does, or the end of the sentence
        var thing: [Word] = [], j = i
        while j < words.count, thing.count < 4 {
            let w = words[j]
            if !thing.isEmpty, ends.contains(low(w)) { break }
            j += 1
            if !articles.contains(low(w)) { thing.append(w) }
            if w.stops { break }
        }
        while thing.count > 1, low(thing[thing.count - 1]) == "of" { thing.removeLast() }
        guard let last = thing.last else { return nil }
        // one word that only says the kind of thing ("an app to track my running"): what it is for goes before it
        if thing.count == 1, kinds.contains(low(last)), !last.stops {
            var about: [Word] = [], verb = false, k = j
            while k < words.count, about.count < 2 {
                let w = words[k], l = low(w)
                if !about.isEmpty, ends.contains(l) { break }
                if ["to", "that", "which", "where"].contains(l) || l == "for" && k + 1 < words.count && low(words[k + 1]).hasSuffix("ing") { verb = true }
                k += 1
                if !little.contains(l) {
                    // what it does is said by a verb; what it does it to is the better name
                    if verb { verb = false; if k < words.count, !w.stops, words[k...].prefix(3).contains(where: { !little.contains(low($0)) && !ends.contains(low($0)) }) { continue } }
                    about.append(w)
                }
                if w.stops { break }
            }
            thing = about + thing
        }
        while thing.count > 1, !fits(name(thing)) { thing.removeLast() }
        let n = name(thing)
        return n.isEmpty || !fits(n) ? nil : n
    }

    private struct Word { let text: String; let stops: Bool }
    /// The words of the first lines, as they were written, without what a folder can't have; addresses and paths are no names.
    private static func said(_ text: String) -> [Word] {
        let marks = CharacterSet(charactersIn: ".,;:!?()[]{}\"“”„«»…*#`<>|—–'’‘-_/\\~=+&")
        var out: [Word] = []
        for line in text.prefix(600).split(whereSeparator: \.isNewline) {
            for raw in line.split(whereSeparator: \.isWhitespace) {
                let s = String(raw)
                if s.contains("/") || s.contains("\\") || s.contains("@") || s.contains(":") && !s.hasSuffix(":") { continue }
                let bare = s.trimmingCharacters(in: marks), stop = s.last.map { ".,;:!?)…—–।。，、؟".contains($0) } ?? false
                let kept = String(String.UnicodeScalarView(bare.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !"\"“”<>|*?:;,()[]{}`$&!#%^=~".unicodeScalars.contains($0) }))
                if kept.isEmpty { if stop, let l = out.popLast() { out.append(Word(text: l.text, stops: true)) }; continue }
                out.append(Word(text: kept, stops: stop))
                if out.count > 60 { return out }
            }
            if let l = out.popLast() { out.append(Word(text: l.text, stops: true)) }
        }
        return out
    }
    private static func name(_ w: [Word]) -> String {
        let s = w.map { $0.text.replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "") }.joined(separator: " ")
        // (iOS, iPhone: written as it is)
        return s.prefix { $0 != " " }.contains(where: \.isUppercase) ? s : s.prefix(1).uppercased() + s.dropFirst()
    }

    #if DEBUG
    static func check(_ check: (String, Bool, Any) -> Void) {
        for (t, want) in [
            ("Set up a small web app with one page, a place to save things, and tests.", "Small web app"),
            ("Build me an app to track my running", "Running app"),
            ("I want a game where you catch falling stars", "Falling stars game"),
            ("please make a website for my bakery", "Bakery website"),
            ("a timer for cooking", "Cooking timer"),
            ("recipe manager", "Recipe manager"),
            ("Can you create a todo list app that syncs?", "Todo list app"),
            ("Scrape hacker news every morning and email me", "Scrape hacker news"),
            ("I'd like to learn Rust", "Learn Rust"),
            ("my dad's shop", "Dads shop"),
            ("Node.js server, small", "Node.js server"),
            ("make a tide clock.\nIt shows the water", "Tide clock"),
            ("build an app", "App"),
            ("A landing page for my coffee brand called Moka, with prices", "Moka"),
            ("make an app for tracking habits", "Habits app"),
            ("an iOS app for my club", "iOS app"),
            ("Build a clone of Tetris in Swift", "Clone of Tetris"),
            ("See https://example.com/a and ~/x/y", "See"),
            ("कविता लिखने का ऐप", "कविता लिखने का ऐप"),
        ] {
            let n = from(t)
            check("a name from “\(t.prefix(40))”", n == want, n ?? "none")
        }
        check("nothing to go by: no name", ["", "  ", "please make it", "...", "https://example.com/a"].allSatisfy { from($0) == nil }, ["please make it", "..."].map { from($0) ?? "none" })
        let odd = ["../../etc", ".hidden thing", "a:b c", "x\u{0}y z", String(repeating: "long", count: 100), "rm -rf $(x)"].compactMap { from($0) { $0.count < 40 } }
        check("never one a folder can’t have", odd.allSatisfy { NewProject.problem(NewProject.folderName($0)) == nil && $0.count < 40 }, odd)
        check("no longer than there is room", from("purple elephant marching band", fits: { $0.count <= 16 }) == "Purple elephant", from("purple elephant marching band", fits: { $0.count <= 16 }) ?? "none")
    }
    #endif
}
