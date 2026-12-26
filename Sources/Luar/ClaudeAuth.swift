import Foundation

/// Asks Claude Code whether an account is logged in: `claude auth status`, a documented command
/// (https://code.claude.com/docs/en/cli-reference). Its answer also names the person; only what is needed is taken from
/// it, and nothing is logged.
///
/// It takes a quarter of a second and about 110 MB while it runs. And it may renew the login with Anthropic, as every
/// start of Claude Code does. So it is asked seldom (Store.lookAtLogin says when), one account at a time, and never
/// stopped halfway: Claude Code before 2.1.325 could lose a login that way, or leave a lock behind, and isn't asked at all.
enum ClaudeAuth {
    static let oldest = "2.1.325"
    /// Also UsageLook's: never two of these at once.
    static let queue = DispatchQueue(label: "mochi.claude-auth", qos: .utility)
    /// Claude Code as last found, and when: it updates itself. Only used on `queue`.
    nonisolated(unsafe) private static var known: (claude: ClaudeCode?, at: Date)?

    static func ask(_ account: Account, then: @escaping @MainActor (LoginCheck) -> Void) {
        queue.async {
            let check = look(account)
            DispatchQueue.main.async { MainActor.assumeIsolated { then(check) } }
        }
    }

    private static func look(_ a: Account) -> LoginCheck {
        guard FileManager.default.fileExists(atPath: a.dir.path), let claude = installed(), isNewEnough(claude.version) else { return .unknown }
        // Exits with 1 when not logged in.
        guard let out = run(claude.path, a) else { return .unknown }
        return read(out, isOnAPlan: !a.email.isEmpty && !a.tier.isEmpty)
    }

    /// `isOnAPlan`: .claude.json names a person and a plan, so there must have been a login.
    static func read(_ data: Data, isOnAPlan: Bool) -> LoginCheck {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let on = o["loggedIn"] as? Bool else { return .unknown }
        guard on else { return .signedOut(certain: isOnAPlan && o["authMethod"] as? String == "none") }
        // Logged in some other way (an API key): nothing about the plan's login.
        guard o["authMethod"] as? String == "claude.ai" else { return .unknown }
        return .signedIn(ends: ClaudeDate.parse(o["loginExpiresAt"] as? String))
    }

    static func installed() -> ClaudeCode? {
        // a find is kept for an hour; "not here" only for a moment, it may be being installed
        if let known, known.at.timeIntervalSinceNow > (known.claude == nil ? -20 : -3600) { return known.claude }
        let c = ClaudeCode.find(asksShell: false)
        known = (c, Date())
        return c
    }

    static func isNewEnough(_ version: String?) -> Bool { version.map { $0.compare(oldest, options: .numeric) != .orderedAscending } ?? false }

    /// No time limit on purpose (see above). Its own small surroundings: the app may itself run inside a Claude session.
    private static func run(_ claude: String, _ account: Account) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = ["auth", "status", "--json"]
        var env = ClaudeCode.environment(home: NSHomeDirectory(), tool: claude)
        env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        if !account.isPrimary { env["CLAUDE_CONFIG_DIR"] = account.dir.path }
        p.environment = env
        p.currentDirectoryURL = Paths.support
        p.qualityOfService = .utility
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return data
    }
}
