import CryptoKit
import Darwin
import Foundation

/// The files a login zsh reads on its way to a prompt, as they were at one moment: what decides whether a shell
/// started earlier (PtyHost.Spares) is still the shell a new tab would get.
///
/// The list is zsh's own startup files, macOS's PATH files, and what those source, as far as it can be told from
/// their text: `source` or `.` with a path made of plain text, `~`, `$HOME`, `$ZDOTDIR` and variables the same
/// files set to such a path. A missing file is on it too, since creating one changes the setup. A path that only
/// running the file would give (a glob, a command) is left out; `Spares.refreshAge` bounds what that can miss.
///
/// A file counts as changed by its content, not its date: tools rewrite their own startup files unchanged. Caches
/// are left out for the same reason (many are rewritten by every shell), and so are folders macOS guards with a
/// permission dialog and other volumes, which may not answer.
struct ShellSetup: Sendable {
    private struct Stamp: Equatable {
        var device: Int32 = 0
        var inode: UInt64 = 0
        var size: Int64 = -1   // no such file
        var modified: Int = 0
        var modifiedNanos: Int = 0

        init(_ path: String) {
            var s = stat()
            guard stat(path, &s) == 0 else { return }
            device = s.st_dev
            inode = s.st_ino
            size = s.st_size
            modified = s.st_mtimespec.tv_sec
            modifiedNanos = s.st_mtimespec.tv_nsec
        }
    }

    private struct File {
        let path: String
        let stamp: Stamp
        let content: SHA256.Digest?
    }
    private let files: [File]

    var paths: [String] { files.map(\.path) }

    /// Off the main thread: reads every file.
    static func read(home: String = NSHomeDirectory()) -> ShellSetup {
        var reader = Reader(home: home)
        reader.add("/etc/paths")
        reader.add("/etc/paths.d")
        for f in ((try? FileManager.default.contentsOfDirectory(atPath: "/etc/paths.d")) ?? []).sorted() { reader.add("/etc/paths.d/" + f) }
        // In zsh's order: ~/.zshenv can move the user's others with ZDOTDIR.
        for name in ["zshenv", "zprofile", "zshrc", "zlogin"] {
            reader.source("/etc/" + name)
            reader.source((name == "zshenv" ? home : reader.zdotdir) + "/." + name)
        }
        return ShellSetup(files: reader.files)
    }

    /// Whether every file still says what it said. A stat each; only one whose date or size moved is read.
    func isCurrent() -> Bool {
        files.allSatisfy { f in
            if Stamp(f.path) == f.stamp { return true }
            guard let was = f.content, let now = Self.contents(f.path) else { return false }
            return SHA256.hash(data: now) == was
        }
    }

    private static let largest = 512 * 1024
    private static let mostFiles = 64

    private static func contents(_ path: String) -> Data? {
        // Not a FIFO or device: opening one could wait for ever.
        var s = stat()
        guard stat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size <= Int64(largest) else { return nil }
        return FileManager.default.contents(atPath: path)
    }

    private struct Reader {
        let home: String
        var files: [File] = []
        private var seen: Set<String> = []
        private var variables: [String: String] = [:]

        init(home: String) { self.home = home }

        var zdotdir: String { variables["ZDOTDIR"] ?? home }

        @discardableResult
        mutating func add(_ path: String) -> Data? {
            guard files.count < mostFiles, isWatchable(path), isWatchable(real(path)), seen.insert(path).inserted else { return nil }
            let stamp = Stamp(path)
            let data = contents(path)
            files.append(File(path: path, stamp: stamp, content: data.map { SHA256.hash(data: $0) }))
            return data
        }

        mutating func source(_ path: String, depth: Int = 0) {
            guard let data = add(path), depth < 4 else { return }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let text = line.drop { $0 == " " || $0 == "\t" }
                // (Most lines of a completion script are neither; the patterns are slow on them.)
                guard !text.hasPrefix("#"), text.utf8.contains(UInt8(ascii: "=")) || text.contains("source") || text.contains(". ") else { continue }
                if let m = text.wholeMatch(of: Self.assignment) {
                    if let value = expand(String(m.2)) { variables[String(m.1)] = value }
                    continue
                }
                for m in text.matches(of: Self.sourcing) {
                    guard let path = expand(String(m.1)) else { continue }
                    source(path.hasPrefix("/") ? path : home + "/" + path, depth: depth + 1)
                }
            }
        }

        /// `NAME=value` or `export NAME=value`, alone on its line (a comment may follow).
        nonisolated(unsafe) private static let assignment = #/(?:(?:export|typeset -gx?)\s+)?([A-Za-z_][A-Za-z0-9_]*)=("[^"]*"|'[^']*'|[^\s;&|]*)\s*;?\s*(?:#.*)?/#
        /// `source path` or `. path` where a command can start.
        nonisolated(unsafe) private static let sourcing = #/(?:^|[;&|{(!]\s*|\b(?:then|do|else|builtin|command)\s+)(?:\\?\.|\\?source)\s+("[^"]*"|'[^']*'|(?:\$\{[^}]*\}|[^\s;&|)}])+)/#

        /// The text of a shell word when that is certain, else nil.
        private func expand(_ word: String) -> String? {
            var w = Substring(word)
            let single = w.hasPrefix("'")
            let quoted = single || w.hasPrefix("\"")
            if quoted { w = w.dropFirst().dropLast() }
            if single { return String(w) }
            var out = ""
            if !quoted, w == "~" || w.hasPrefix("~/") { out = home; w = w.dropFirst() }
            while let c = w.first {
                switch c {
                case "$":
                    guard let m = w.prefixMatch(of: #/\$(?:\{([A-Za-z_]\w*)(?::-([^{}]*))?\}|([A-Za-z_]\w*))/#) else { return nil }
                    let name = String(m.1 ?? m.3 ?? "")
                    if name == "HOME" { out += home }
                    else if let v = variables[name] { out += v }
                    else if let fallback = m.2, let v = expand(String(fallback)) { out += v }
                    else { return nil }
                    w = w[m.range.upperBound...]
                case "`", "\\":
                    return nil
                case _ where !quoted && "*?[<=".contains(c):
                    return nil
                default:
                    out.append(c)
                    w = w.dropFirst()
                }
            }
            return out.isEmpty ? nil : out
        }

        /// Where the file is, links followed (dotfiles are often links into a repository).
        private func real(_ path: String) -> String {
            guard let r = realpath(path, nil) else { return path }
            defer { free(r) }
            return String(cString: r)
        }

        /// `isCurrent` runs on the main thread when a session starts, so nothing it asks about may be on a volume
        /// that can stop answering.
        private func isWatchable(_ path: String) -> Bool {
            var fs = statfs()
            if statfs(path, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) == 0 { return false }
            let own = ["/Desktop/", "/Documents/", "/Downloads/", "/Library/Mobile Documents/", "/Library/CloudStorage/"]
            return path.hasPrefix("/") && !path.hasPrefix("/Volumes/") && !path.hasPrefix("/Network/") && !path.hasPrefix("/dev/")
                && !own.contains { path.hasPrefix(home + $0) } && !path.contains("/.cache/") && !path.contains("/Caches/")
        }
    }
}
