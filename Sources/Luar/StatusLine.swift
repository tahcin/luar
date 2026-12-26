import Foundation

// How the app learns what is used of a plan: Claude Code tells its status line command, when a session
// starts and with every answer (`rate_limits`, https://code.claude.com/docs/en/statusline). So each Claude session started here gets a small command
// of ours as its status line (Sources/mochi-status): it notes the two percentages and their resets in a file, and then
// becomes the person's own status line, which looks and behaves as always. For somebody without one nothing shows, but
// Claude Code then leaves out its "? for shortcuts", as beside any status line.
//
// It is given to that session alone, on its command line (`claude --settings <our file>`): nobody's settings are written.
// A session that began before, or in another terminal, gives no numbers.
//
//   <support>/status/mochi-status      the helper, a copy: sessions outlive an app that is updated, moved or removed
//   <support>/status/session.json      what `--settings` points to
//   <support>/status/session-own.json  the same without the theme, for an account with a theme of its own
//   <support>/status/limits/*.json     one small file per session, written by the helper, read here

enum StatusLine {
    static let folder = Paths.support.appendingPathComponent("status", isDirectory: true)
    static let limits = folder.appendingPathComponent("limits", isDirectory: true)
    private static let helper = folder.appendingPathComponent(AppIdentity.current.statusHelper)
    private static let settings = folder.appendingPathComponent("session.json")
    private static let settingsOwnTheme = folder.appendingPathComponent("session-own.json")

    /// Contents/Helpers in the app, next to the binary in a `swift build` tree.
    static let bundled: URL? = {
        let dir = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
        return [dir.deletingLastPathComponent().appendingPathComponent("Helpers/" + AppIdentity.current.statusHelper), dir.appendingPathComponent("mochi-status")]
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }()

    /// Once per launch, before the first session starts.
    private static let installed: Bool = install()

    /// What goes on the command line of a session. Nothing when the helper can't be put in place: the session then starts
    /// as it would anywhere, with the person's own status line and without numbers.
    static func arguments(config: String?) -> [String] {
        guard installed else { return [] }
        let fm = FileManager.default, file = followsWindow(config: config) ? settings : settingsOwnTheme
        guard fm.isExecutableFile(atPath: helper.path) && fm.fileExists(atPath: file.path) || install() else { return [] }
        return ["--settings", file.path]
    }

    /// Claude Code's "auto" theme goes by the terminal and changes along with it (OSC 11, `CSI ? 2031 h`). Plain "dark" or
    /// "light" would leave its messages dark on light paper, or the other way round, whenever the window is the other
    /// one. A theme somebody chose for another reason (for colour blindness, their terminal's own colours) stays.
    static func followsWindow(config: String?) -> Bool {
        let dir = config.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? Paths.home.appendingPathComponent(".claude")
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("settings.json")),
              let theme = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["theme"] as? String else { return true }
        return ["dark", "light", "auto"].contains(theme)
    }

    /// The command, and the theme that follows the window. Their padding, refresh interval and vim indicator are keys we don't set, so Claude Code keeps
    /// taking those from their own settings.
    static func settingsText(helper: String, limits: String, followsWindow: Bool = true) -> Data {
        let command = PtyHost.shellQuote(helper) + " " + PtyHost.shellQuote(limits)
        var o: [String: Any] = ["statusLine": ["type": "command", "command": command]]
        if followsWindow { o["theme"] = "auto" }
        return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    private static func install() -> Bool {
        guard let bundled, let program = try? Data(contentsOf: bundled) else { return false }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: limits, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if fm.contents(atPath: helper.path) != program || !fm.isExecutableFile(atPath: helper.path) {
                // Fresh bytes, so no quarantine mark comes along; renamed into place, so a session never runs half of it.
                let draft = folder.appendingPathComponent(".mochi-status.\(getpid())")
                try program.write(to: draft)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: draft.path)
                guard rename(draft.path, helper.path) == 0 else { try? fm.removeItem(at: draft); return false }
            }
            for (file, follows) in [(settings, true), (settingsOwnTheme, false)] {
                let text = settingsText(helper: helper.path, limits: limits.path, followsWindow: follows)
                if fm.contents(atPath: file.path) != text { try text.write(to: file, options: .atomic) }
            }
            return true
        } catch {
            NSLog("Mochi: no usage numbers from new sessions (\(error.localizedDescription))")
            return false
        }
    }
}

// MARK: - What the sessions said

/// One session's last numbers, and when they were new.
struct LimitReading: Equatable {
    struct Window: Equatable { var used: Double, resets: Date }
    /// The session's configuration folder (`LimitReading.key`).
    var account: String
    var at: Date
    var five: Window?, week: Window?

    /// One spelling for a folder, however a session was given it.
    static func key(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    init?(_ data: Data, now: Date = Date()) {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let account = o["account"] as? String, account.hasPrefix("/"),
              let at = (o["at"] as? NSNumber)?.doubleValue, at > 0 else { return nil }
        self.account = Self.key(account)
        // A clock that was set back since: not newer than now.
        self.at = min(now, Date(timeIntervalSince1970: at))
        func window(_ name: String, _ lasts: TimeInterval) -> Window? {
            guard let w = o[name] as? [String: Any], let used = (w["used"] as? NSNumber)?.doubleValue, used.isFinite, used >= 0,
                  let resets = (w["resets"] as? NSNumber)?.doubleValue, resets > at, resets <= at + lasts + 3600 else { return nil }
            return Window(used: min(100, used), resets: Date(timeIntervalSince1970: resets))
        }
        five = window("five", Forecast.window)
        week = window("week", 7 * 86_400)
        guard five != nil || week != nil else { return nil }
    }

    var usage: Usage {
        Usage(session: five.map { Limit(id: "session", label: "5-hour", percent: $0.used, resetsAt: $0.resets) },
              weekly: week.map { [Limit(id: "weekly", label: "Weekly", percent: $0.used, resetsAt: $0.resets)] } ?? [], fetchedAt: at)
    }
}

/// Reads the helper's files when one of them changes. No timer: the folder's own events (kqueue).
@MainActor
final class LimitReadings {
    /// Sessions answer often; a pass this soon after the last one waits.
    static let pace: TimeInterval = 5
    /// Older than any window lasts: says nothing any more.
    static let keeps: TimeInterval = 8 * 86_400

    private let folder: URL
    private let onChange: ([String: LimitReading]) -> Void
    private var watch: PathWatch?
    private var pending = false, readAt = Date.distantPast
    private(set) var newest: [String: LimitReading] = [:]

    init(folder: URL = StatusLine.limits, onChange: @escaping ([String: LimitReading]) -> Void) {
        self.folder = folder
        self.onChange = onChange
        watch = PathWatch(path: folder.path) { [weak self] in MainActor.assumeIsolated { self?.changed() } }
        read()
    }

    func stop() { watch?.stop(); watch = nil }

    private func changed() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.3, readAt.addingTimeInterval(Self.pace).timeIntervalSinceNow)) { [weak self] in
            MainActor.assumeIsolated { self?.pending = false; self?.read() }
        }
    }

    private func read() {
        readAt = Date()
        let folder = folder
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = Self.look(in: folder)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.watch != nil, found != self.newest else { return }
                    self.newest = found
                    self.onChange(found)
                }
            }
        }
    }

    /// Somebody else logged in to this folder: what was read before belongs to another plan.
    func forget(_ account: String) {
        newest[account] = nil
        let folder = folder
        DispatchQueue.global(qos: .utility).async {
            for (file, r) in Self.files(in: folder) where r?.account == account { try? FileManager.default.removeItem(at: file) }
        }
    }

    private nonisolated static func files(in folder: URL) -> [(URL, LimitReading?)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.map { folder.appendingPathComponent($0) }.map { ($0, $0.pathExtension == "json" ? (try? Data(contentsOf: $0)).flatMap { LimitReading($0) } : nil) }
    }

    /// The newest reading of each account. Clears away what is too old, and drafts a stopped helper left.
    nonisolated static func look(in folder: URL, now: Date = Date()) -> [String: LimitReading] {
        var out: [String: LimitReading] = [:]
        for (file, r) in files(in: folder) {
            var st = stat()
            guard lstat(file.path, &st) == 0 else { continue }
            let age = now.timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec)
            guard age < (file.lastPathComponent.hasPrefix(".") ? 3600 : keeps) else { unlink(file.path); continue }
            if let r, out[r.account].map({ r.at > $0.at }) ?? true { out[r.account] = r }
        }
        return out
    }
}
