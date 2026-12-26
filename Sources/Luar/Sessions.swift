import Foundation

struct RunningSession: Identifiable, Equatable {
    let pid: Int32
    let name: String
    let cwd: String
    let status: String
    let startedAt: Date
    var sessionId = ""
    /// When `status` last changed, as Claude wrote it.
    var statusAt: Date?
    var id: Int32 { pid }
    var isBusy: Bool { status == "busy" || status == "shell" }
}

/// Claude Code writes <configDir>/sessions/<pid>.json for every live session.
enum SessionReader {
    static func read(_ account: Account) -> [RunningSession] {
        let dir = account.dir.appendingPathComponent("sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> RunningSession? in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = (j["pid"] as? NSNumber)?.int32Value, isAlive(pid)
            else { return nil }
            let cwd = j["cwd"] as? String ?? ""
            // Not a session: the app, or another copy of it, asking for the usage.
            guard !UsageLook.isLook(cwd: cwd) else { return nil }
            return RunningSession(pid: pid,
                                  name: j["name"] as? String ?? (cwd as NSString).lastPathComponent,
                                  cwd: cwd,
                                  status: j["status"] as? String ?? "idle",
                                  startedAt: Date(timeIntervalSince1970: ((j["startedAt"] as? NSNumber)?.doubleValue ?? 0) / 1000),
                                  sessionId: j["sessionId"] as? String ?? "",
                                  statusAt: (j["statusUpdatedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) })
        }
        .sorted { $0.startedAt > $1.startedAt }
    }

    private static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
