import Foundation

// Claude Code on this Mac: where it is, and which version. Asked of Claude Code itself (`claude --version`); whether an
// account of it is logged in is ClaudeAuth's to ask.
//
// It is looked for in every place its makers and the usual tools put it (code.claude.com, "Troubleshoot installation",
// "Check for conflicting installations"), then where the person's own shell finds it. A path the person showed us, or
// one the shell doesn't know yet (right after the installer, which can't change a running app's PATH), is kept:
// PtyHost starts sessions with it.

struct ClaudeCode: Equatable, Sendable {
    var path: String
    /// "2.1.358"; nil when it didn't say.
    var version: String?

    /// Anthropic's own installer, as their setup page gives it. Shown before it runs, and run exactly like this.
    static let installer = "curl -fsSL https://claude.ai/install.sh | bash"
    static let help = URL(string: "https://code.claude.com/docs/en/troubleshoot-install")!

    /// Homebrew's is updated with Homebrew; every other one by itself.
    var updates: String { path.hasPrefix("/opt/homebrew/") || path.contains("/Caskroom/") ? "Homebrew keeps it up to date." : "It keeps itself up to date." }

    // MARK: Finding it

    /// Every place to look in, best first, for a home folder. Version managers keep one per version, the newest first.
    static func places(home: String, list: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }) -> [String] {
        func versions(_ dir: String, _ rest: String) -> [String] {
            list(dir).filter { !$0.hasPrefix(".") }.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(dir)/\($0)/\(rest)" }
        }
        return ["\(home)/.local/bin/claude",                  // their installer
                "/opt/homebrew/bin/claude", "/usr/local/bin/claude",   // Homebrew, npm
                "\(home)/.claude/local/claude", "\(home)/.claude/local/node_modules/.bin/claude",   // their older installer
                "\(home)/.npm-global/bin/claude", "\(home)/.npm-packages/bin/claude", "\(home)/.npm/bin/claude",
                "\(home)/.volta/bin/claude", "\(home)/.bun/bin/claude", "\(home)/Library/pnpm/claude", "\(home)/.yarn/bin/claude",
                "\(home)/.asdf/shims/claude", "\(home)/.local/share/mise/shims/claude", "\(home)/.nix-profile/bin/claude", "/opt/local/bin/claude"]
            + versions("\(home)/.nvm/versions/node", "bin/claude")
            + versions("\(home)/.local/share/fnm/node-versions", "installation/bin/claude")
            + versions("\(home)/Library/Application Support/fnm/node-versions", "installation/bin/claude")
            + versions("\(home)/.nodenv/versions", "bin/claude")
    }

    /// Off the main thread. The shell is only asked when it is in none of the usual places: that runs the person's own
    /// start files and may take a second.
    static func find(home: String = NSHomeDirectory(), known: String? = ClaudeCode.kept, places: [String]? = nil, asksShell: Bool = true) -> ClaudeCode? {
        for p in [known].compactMap({ $0 }) + (places ?? Self.places(home: home)) { if let c = at(p, home: home) { return c } }
        guard asksShell, let p = shellFinds(home: home) else { return nil }
        return at(p, home: home)
    }

    /// The Claude Code at `path`, if that is what it is: it runs and says a version.
    static func at(_ path: String, home: String = NSHomeDirectory()) -> ClaudeCode? {
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &folder), !folder.boolValue else { return nil }
        let r = run(path, ["--version"], env: environment(home: home, tool: path), timeout: 12)
        guard r.code == 0, r.out.localizedCaseInsensitiveContains("claude") else { return nil }
        return ClaudeCode(path: path, version: version(in: r.out))
    }

    /// "2.1.358 (Claude Code)".
    static func version(in s: String) -> String? { s.range(of: #"\d+\.\d+\.\d+[\w.-]*"#, options: .regularExpression).map { String(s[$0]) } }

    /// Where the person's login shell finds it: zsh, bash, fish and the rest answer `command -v` alike. A function or an
    /// alias of that name is not a file, and is passed over.
    private static func shellFinds(home: String) -> String? {
        for (sh, ask) in [(ShellIntegration.loginShell, "command -v claude"), (PtyHost.shell, "whence -p claude")] where FileManager.default.isExecutableFile(atPath: sh) {
            let r = run(sh, ["-lic", ask], env: environment(home: home, tool: nil), timeout: 6)
            if let p = r.out.split(separator: "\n").map(String.init).last(where: { $0.hasPrefix("/") }) { return p }
        }
        return nil
    }

    // MARK: Kept

    private static let key = "claude.path"
    /// A path to start sessions with, when the shell wouldn't find one by itself.
    static var kept: String? {
        get { UserDefaults.standard.string(forKey: key) }
        set { if let newValue { UserDefaults.standard.set(newValue, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
    }
    /// `claude` in a session's own shell: the person's, or, where their shell has none, the one kept here.
    static var word: String {
        guard let kept else { return "command claude" }
        // npm's is a script and needs its node, which lies beside it (nvm, fnm). The person's bash or fish knows that folder, the
        // session's zsh doesn't: last in PATH it takes nobody's place.
        let beside = isScript(kept) ? "PATH=\"$PATH\":\(PtyHost.shellQuote((kept as NSString).deletingLastPathComponent)) " : ""
        return beside + "\"$(whence -p claude || print -r -- \(PtyHost.shellQuote(kept)))\""
    }
    private static func isScript(_ path: String) -> Bool {
        guard let f = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? f.close() }
        return (try? f.read(upToCount: 2)) == Data("#!".utf8)
    }

    // MARK: Asking

    /// A clean environment, like a new terminal's, with the tool's own folder in front (npm's `claude` needs its node).
    static func environment(home: String, tool: String?) -> [String: String] {
        var env = PtyHost.environment(configDir: nil)
        env["HOME"] = home
        env["PATH"] = ([tool.map { ($0 as NSString).deletingLastPathComponent }].compactMap { $0 } + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        return env
    }

    /// Runs one of the questions above; never on the main thread. What doesn't answer in time is ended. (Not for `claude auth`,
    /// which must never be stopped halfway: ClaudeAuth.)
    static func run(_ tool: String, _ args: [String], env: [String: String], timeout: TimeInterval) -> (code: Int32, out: String) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let late = DispatchWorkItem { if p.isRunning { p.terminate(); DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } } } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: late)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        late.cancel()
        return (p.terminationReason == .uncaughtSignal ? -1 : p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// How far Anthropic's installer has got, from the file it is downloading into (`~/.claude/downloads/claude-<version>-
/// <platform>`): it says nothing itself. The whole size comes from the list of files the installer itself reads. What
/// isn't known is left out.
final class InstallerWatch: @unchecked Sendable {
    struct Reading: Equatable { var got: Int64; var of: Int64?
        var part: Double? { of.map { $0 > 0 ? min(1, Double(got) / Double($0)) : 0 } }
    }
    private let folder: String, asksSize: Bool, queue = DispatchQueue(label: "luar.installer.watch", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var whole: [String: Int64] = [:], asked: Set<String> = []
    private let since = Date()

    init(home: String, asksSize: Bool) { folder = home + "/.claude/downloads"; self.asksSize = asksSize }

    /// Looks four times a second while the installer runs; `then` on the main thread, only for a new reading.
    func start(_ then: @escaping @MainActor (Reading) -> Void) {
        let t = DispatchSource.makeTimerSource(queue: queue)
        var last: Reading?
        t.schedule(deadline: .now() + 0.3, repeating: 0.25)
        t.setEventHandler { [weak self] in
            guard let self, let now = self.look(), now != last else { return }
            last = now
            DispatchQueue.main.async { MainActor.assumeIsolated { then(now) } }
        }
        timer = t
        t.resume()
    }
    func stop() { timer?.cancel(); timer = nil }
    deinit { timer?.cancel() }

    private func look() -> Reading? {
        let fm = FileManager.default
        var best: (name: String, size: Int64, at: Date)?
        for n in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where n.hasPrefix("claude-") {
            guard let a = try? fm.attributesOfItem(atPath: folder + "/" + n), let at = a[.modificationDate] as? Date, at >= since.addingTimeInterval(-2), at > best?.at ?? .distantPast else { continue }
            best = (n, (a[.size] as? NSNumber)?.int64Value ?? 0, at)
        }
        guard let best, best.size > 0 else { return nil }
        ask(best.name)
        return Reading(got: best.size, of: whole[best.name])
    }

    /// "claude-2.1.358-darwin-arm64": the size of that file, once. A packed one (.zst) has another list, which says it too.
    private func ask(_ name: String) {
        guard asksSize, asked.insert(name).inserted, let (version, platform, packed) = Self.parts(name),
              let url = URL(string: "https://downloads.claude.ai/claude-code-releases/\(version)/manifest\(packed ? ".zst" : "").json") else { return }
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 20)) { [weak self] data, _, _ in
            guard let self, let data, let size = Self.size(in: data, platform: platform) else { return }
            self.queue.async { self.whole[name] = size }
        }.resume()
    }
    static func parts(_ name: String) -> (version: String, platform: String, packed: Bool)? {
        let packed = name.hasSuffix(".zst"), n = packed ? String(name.dropLast(4)) : name
        guard let r = n.range(of: "-darwin-"), n.hasPrefix("claude-") else { return nil }
        let v = String(n[n.index(n.startIndex, offsetBy: 7)..<r.lowerBound])
        guard v.range(of: #"^\d+\.\d+\.\d+[\w.-]*$"#, options: .regularExpression) != nil else { return nil }
        return (v, "darwin-" + n[r.upperBound...], packed)
    }
    static func size(in manifest: Data, platform: String) -> Int64? {
        let o = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any]
        return (((o?["platforms"] as? [String: Any])?[platform] as? [String: Any])?["size"] as? NSNumber)?.int64Value
    }
}
