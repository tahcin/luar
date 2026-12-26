import Foundation

// What the person wants to be called. Asked once (the first run, or a line on Home), changed in Settings, General. It is
// kept in the app's own settings on this Mac and nowhere else: it is never sent, never given to Claude, and stands in no
// log and no report.
//
//   You.name                                       "Mira", or nil: nobody said, and nothing greets by name
//   You.name = "  Mira "                           tidied; posts You.didChange when it is another one
//   You.greeted("Good evening").all                "Good evening, Mira"; without a name "Good evening"
//   You.greeted("Still up?").all                   "Still up, Mira?"
//
// Only in a greeting: never in a notice, an error, a button or a question, and never twice on one screen.

enum You {
    /// The name is another one now, or none.
    static let didChange = Notification.Name("luar.you.didChange")
    static let key = "akari.yourName"
    /// They said what to call them, or that they would rather not: Home doesn't ask (again).
    static let answeredKey = "akari.yourNameAnswered"
    static let longest = 40

    static var name: String? {
        get { tidy(UserDefaults.standard.string(forKey: key) ?? "") }
        set {
            let new = tidy(newValue ?? ""), was = name
            if let new { UserDefaults.standard.set(new, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            guard new != was else { return }
            NotificationCenter.default.post(name: didChange, object: nil)
            MochiSettings.changed(key)
        }
    }
    static var hasAnswered: Bool {
        get { UserDefaults.standard.bool(forKey: answeredKey) }
        set { UserDefaults.standard.set(newValue, forKey: answeredKey) }
    }
    /// An answer to "What should I call you?". Nothing is an answer too.
    static func answer(_ s: String?) { hasAnswered = true; name = s }

    /// One line of at most 40 letters in any script, or nil. What would turn the writing round or can't be seen goes.
    static func tidy(_ s: String) -> String? {
        var out = "", marks = 0
        for u in s.unicodeScalars {
            switch u.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator: out.unicodeScalars.append(" "); marks = 0
            case .format where u != "\u{200D}" && u != "\u{200C}" && !(0xE0020...0xE007F).contains(u.value): continue   // joiners and flags are part of a letter
            case .unassigned, .privateUse, .surrogate: continue
            case .nonspacingMark, .enclosingMark: marks += 1; if marks < 5 { out.unicodeScalars.append(u) }             // no towers
            default: out.unicodeScalars.append(u); marks = 0
            }
        }
        out = out.split(separator: " ").joined(separator: " ")
        out = String(out.prefix(longest)).trimmingCharacters(in: .whitespaces)
        return out.unicodeScalars.contains { $0.properties.isAlphabetic || $0.properties.isEmoji || $0.properties.numericType != nil } ? out : nil
    }

    // MARK: In a sentence

    struct Greeting: Equatable {
        /// What is always there ("Still up"), and what comes after it (", Mira?" or "?").
        var words: String, rest: String
        var all: String { words + rest }
    }
    /// The sentence with the name at its end, before the mark it ends with.
    static func greeted(_ s: String) -> Greeting { greeted(s, name) }
    static func greeted(_ s: String, _ name: String?) -> Greeting {
        let ends = ".!?…", words = String(s.reversed().drop { ends.contains($0) }.reversed())
        var mark = String(s.dropFirst(words.count))
        guard let name else { return Greeting(words: words, rest: mark) }
        // "Sam Jr." needs no second full stop
        if mark == ".", let l = name.last, ends.contains(l) { mark = "" }
        // a name that is written the other way keeps to itself, and the mark stays at the end of the sentence
        return Greeting(words: words, rest: ", " + (isRightToLeft(name) ? "\u{2068}\(name)\u{2069}" : name) + mark)
    }
    static func isRightToLeft(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFDFF).contains($0.value) || (0xFE70...0xFEFC).contains($0.value) || (0x10800...0x10FFF).contains($0.value) || (0x1E800...0x1EFFF).contains($0.value) }
    }

    // MARK: What macOS calls them

    /// The first name of the person this Mac belongs to, to start the field with; nil when it looks like an account's.
    /// Read here, asks nobody. A test copy knows only what it is told.
    static var suggested: String? { first(of: madeUp ?? (AppCopy.current == .test ? "" : NSFullUserName())) }
    /// For a picture or a check.
    nonisolated(unsafe) static var madeUp: String?

    static func first(of full: String) -> String? {
        guard var all = tidy(full) else { return nil }
        // "Vale, Mira"
        if let c = all.firstIndex(of: ",") { let after = all[all.index(after: c)...].trimmingCharacters(in: .whitespaces); all = after.isEmpty ? String(all[..<c]) : after }
        var parts = all.split(separator: " ").map(String.init)
        while parts.count > 1, titles.contains(parts[0].lowercased().trimmingCharacters(in: .punctuationCharacters)) { parts.removeFirst() }
        guard var one = parts.first, one.count > 1 else { return nil }
        // Chinese, Japanese and Korean names are written in one piece: the whole of it is right, a cut one may not be
        if accounts.contains(one.lowercased()) || one.contains(where: { $0.isNumber || "_@./\\".contains($0) }) { return nil }
        if parts.contains(where: { machines.contains($0.lowercased()) }) || one.hasSuffix("’s") || one.hasSuffix("'s") { return nil }
        if one == one.lowercased(), one != one.uppercased() {
            // "mvale" by itself is what somebody logs in with
            if parts.count == 1 { return nil }
            one = one.prefix(1).uppercased() + one.dropFirst()
        } else if one.count > 2, one == one.uppercased(), one != one.lowercased() { one = one.capitalized }
        return one
    }
    private static let titles: Set<String> = ["mr", "mrs", "ms", "mx", "dr", "prof", "sir", "herr", "frau", "sr", "sra", "shri", "smt"]
    private static let accounts: Set<String> = ["admin", "administrator", "user", "guest", "root", "owner", "test", "tester", "demo", "temp", "default", "home", "office", "work", "family", "student", "staff", "me", "my", "the", "new", "apple", "local",
                                                "benutzer", "utilisateur", "usuario", "utente", "gast", "unknown", "nobody", "system", "developer", "dev"]
    private static let machines: Set<String> = ["mac", "macbook", "imac", "macbookpro", "macmini", "computer", "laptop", "account", "user", "admin"]
}
