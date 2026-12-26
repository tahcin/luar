import Foundation

// What Claude is given when it writes a commit message or a pull request's text. Files that may hold secrets are named and
// never shown, under the name they have or had; and because a secret can move in ways git doesn't see (copied by hand into
// another file, pasted into a config), no line goes out that also stands in one of the project's files with secrets.

struct DraftDiff {
    var stat = "", diff = ""
    var words: SecretWords

    /// `args`: what `git diff` compares. `base`: the commit or tree it starts from. `only`: these files; nil is all of them.
    static func make(root: String, args: [String], base: String, only: Set<String>? = nil) -> DraftDiff {
        // Asked widely about renames and copies: better a harmless file left out than a secret under its new name.
        let safe = ["--no-ext-diff", "--no-textconv", "--no-color", "--submodule=short"]
        let r = Git.run(["diff", "--name-status", "-z", "-M20%", "-C20%", "-l5000"] + safe + args + ["--"], in: root, timeout: 30)
        guard r.ok else { return DraftDiff(words: SecretWords(root: root, base: base, also: [])) }
        let f = Git.fields(r.out)
        var open: [String] = [], quiet: [String] = [], secret: [String] = [], i = 0
        while i < f.count {
            let two = f[i].hasPrefix("R") || f[i].hasPrefix("C"), moved = f[i].hasPrefix("R")
            guard i + (two ? 2 : 1) < f.count else { break }
            let old = f[i + 1], new = two ? f[i + 2] : old
            i += two ? 3 : 2
            let held = TurnSnapshots.isSecret(old) || TurnSnapshots.isSecret(new)
            if held { secret += [old, new] }
            guard only.map({ $0.contains(new) || $0.contains(old) }) ?? true else { continue }
            if held { quiet.append(new) } else { open += moved ? [old, new] : [new] }
        }
        var d = DraftDiff(words: SecretWords(root: root, base: base, also: secret))
        if !open.isEmpty {
            let paths = Array(open.prefix(1000))
            d.stat = Git.run(["diff", "--stat"] + safe + args + ["--"] + paths, in: root, timeout: 20).text
            d.diff = Git.run(["diff"] + safe + args + ["--"] + paths, in: root, timeout: 30).text
            if open.count > paths.count { d.stat += " and \(open.count - paths.count) more files\n" }
        }
        for q in quiet { d.stat += " \(q) | contents left out\n" }
        return d
    }
}

/// The lines of the project's files that may hold secrets, and the values in them.
struct SecretWords {
    private(set) var words: [String] = []

    /// `also`: such files that are gone by now. Reads each as it is on disk, staged, committed and in `base`.
    init(root: String, base: String, also: [String]) {
        var paths = Set(also.filter(TurnSnapshots.isSecret))
        paths.formUnion(Git.fields(Git.run(["ls-files", "-z"], in: root, timeout: 20).out).filter(TurnSnapshots.isSecret))
        for e in Git.status(root: root, ignored: true, untrackedAll: true).entries where !e.isDirectory {
            paths.formUnion(([e.path] + (e.origPath.map { [$0] } ?? [])).filter(TurnSnapshots.isSecret))
        }
        var found = Set<String>()
        for p in paths.sorted().prefix(200) {
            if let fh = FileHandle(forReadingAtPath: root + "/" + p) { Self.read((try? fh.read(upToCount: 64 << 10)) ?? Data(), into: &found); try? fh.close() }
            for rev in Set([":" + p, "HEAD:" + p, base + ":" + p]) {
                let r = Git.run(["cat-file", "blob", rev], in: root, timeout: 5)
                if r.ok { Self.read(r.out.prefix(64 << 10), into: &found) }
            }
        }
        words = Array(found)
    }

    private static let common: Set<String> = ["development", "production", "localhost", "127.0.0.1", "undefined", "disabled", "username", "password"]
    private static func read(_ d: Data, into out: inout Set<String>) {
        guard !d.prefix(8000).contains(0) else { return }
        for l in String(decoding: d, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let t = l.trimmingCharacters(in: .whitespaces)
            guard t.count >= 8, !t.hasPrefix("#"), !t.hasPrefix("//"), !t.hasPrefix("-----") else { continue }
            out.insert(t)
            guard let at = t.firstIndex(where: { $0 == "=" || $0 == ":" }) else { continue }
            let v = t[t.index(after: at)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'`,;"))
            if v.count >= 8, !common.contains(v.lowercased()) { out.insert(v) }
        }
    }

    /// The text without the lines that hold one of them.
    func clean(_ text: String) -> String {
        let hits = words.filter { (text as NSString).range(of: $0, options: .literal).location != NSNotFound }
        guard !hits.isEmpty else { return text }
        return text.components(separatedBy: "\n").map { l in
            guard hits.contains(where: { (l as NSString).range(of: $0, options: .literal).location != NSNotFound }) else { return l }
            return (["+", "-", " "].contains(l.first.map(String.init) ?? "") ? String(l.prefix(1)) : "") + "[a line left out: it also stands in a file with secrets]"
        }.joined(separator: "\n")
    }
}
