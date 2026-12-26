import Foundation
import SwiftUI

/// One Claude Code login. Mirrors ~/.claude-switch.zsh: account 1 is ~/.claude,
/// the rest are the folders in ~/.claude-accounts (alphabetical).
struct Account: Identifiable, Hashable {
    let index: Int
    let name: String
    let dir: URL
    let isPrimary: Bool
    var email = ""
    var tier = ""

    var id: String { dir.path }
    /// The name Mochi shows: a display name set on the Accounts page, else the folder name. The folder
    /// itself is never renamed (Claude Code ties the login to its path).
    var displayName: String { AccountPrefs.displayName(for: self) }
    var palette: Palette { Palette.all[(index - 1) % Palette.all.count] }

    var configFile: URL {
        isPrimary ? Paths.home.appendingPathComponent(".claude.json") : dir.appendingPathComponent(".claude.json")
    }
}

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let accountsDir = home.appendingPathComponent(".claude-accounts")
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // Only the installed app writes to the person's folder (QA decision 13; AppCopy). Every other copy has its own:
        // MOCHI_SUPPORT_DIR, or a scratch folder named after the control socket (stable across relaunches), or for
        // the preview `Application Support/Luar Preview`.
        let env = ProcessInfo.processInfo.environment
        if let dir = testSupportDir(env) {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            // Start from a copy of the token cache so the instance doesn't re-read every transcript.
            let cache = url.appendingPathComponent("tokens-v1.json")
            if !FileManager.default.fileExists(atPath: cache.path) {
                try? FileManager.default.copyItem(at: base.appendingPathComponent(OldNames.mochiFolder + "/tokens-v1.json"), to: cache)
            }
            return url
        }
        if AppCopy.current == .preview { return previewSupport(base) }
        let url = base.appendingPathComponent(AppIdentity.current.folder)
        if AppIdentity.current == .luar {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return url
        }
        // The app used to be called Claudes: bring its token cache along.
        let old = base.appendingPathComponent(OldNames.claudesFolder)
        if !FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.moveItem(at: old, to: url) }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static func testSupportDir(_ env: [String: String]) -> String? {
        if let d = env["MOCHI_SUPPORT_DIR"], !d.isEmpty { return d }
        guard AppCopy.current == .test else { return nil }
        let name = env["MOCHI_CONTROL_SOCK"].map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            ?? (CommandLine.arguments.contains("--debug-control") ? String(getpid()) : "dev")
        return (NSTemporaryDirectory() as NSString).appendingPathComponent("mochi-test-\(name)")
    }

    /// The preview's folder. It starts from the installed app's token cache, so it doesn't read every transcript
    /// again, and shows Activity from a copy of its index taken at each launch: it never indexes, and never opens the
    /// installed app's database (even reading one that is in use writes beside it).
    private static func previewSupport(_ base: URL) -> URL {
        let fm = FileManager.default
        let url = base.appendingPathComponent(OldNames.previewFolder), real = base.appendingPathComponent(OldNames.mochiFolder)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        let tokens = url.appendingPathComponent("tokens-v1.json")
        if !fm.fileExists(atPath: tokens.path) { try? fm.copyItem(at: real.appendingPathComponent("tokens-v1.json"), to: tokens) }
        let index = url.appendingPathComponent("activity.sqlite"), fresh = url.appendingPathComponent("activity.new")
        try? fm.removeItem(at: fresh)
        if (try? fm.copyItem(at: real.appendingPathComponent("activity.sqlite"), to: fresh)) != nil {
            for suffix in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: index.path + suffix) }
            try? fm.moveItem(at: fresh, to: index)
        }
        return url
    }

    /// Caches/Luar (or Mochi), for the installed app. Every other copy keeps its caches in its own support folder.
    static let caches: URL = AppCopy.isInstalled
        ? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(AppIdentity.current.folder, isDirectory: true)
        : support.appendingPathComponent("caches", isDirectory: true)
}

enum AccountDiscovery {
    /// Launch asks for the accounts from several places within a few hundred ms (Store, SessionStore,
    /// TabRestore, ActivityIndex); each discovery lists the folders and parses every .claude.json. Until
    /// `endLaunchReuse()` one result is shared, and a caller arriving while it is being read waits for it
    /// instead of reading again. `fresh` always looks again (rediscovery on change).
    private static let launchLock = NSLock()
    nonisolated(unsafe) private static var launchMemo: [Account]?
    nonisolated(unsafe) private static var reuseForLaunch = true

    static func discover(fresh: Bool = false) -> [Account] {
        launchLock.lock()
        guard reuseForLaunch else { launchLock.unlock(); return scan() }
        defer { launchLock.unlock() }
        if !fresh, let memo = launchMemo { return memo }
        BenchProbe.mark("accounts.scan.begin")
        let found = scan()
        BenchProbe.mark("accounts.scan.end")
        launchMemo = found
        return found
    }

    /// Starts the launch's discovery on a background thread (App.swift, before AppKit starts), so the
    /// Store finds it ready.
    static func prefetchForLaunch() {
        DispatchQueue.global(qos: .userInitiated).async { _ = discover() }
    }

    /// Launch is over: every later `discover()` looks at the disk again.
    static func endLaunchReuse() {
        launchLock.lock(); reuseForLaunch = false; launchMemo = nil; launchLock.unlock()
    }

    private static func scan() -> [Account] {
        let fm = FileManager.default
        let primaryName = (try? String(contentsOf: Paths.accountsDir.appendingPathComponent(".primary-name"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var accounts = [Account(index: 1, name: primaryName?.isEmpty == false ? primaryName! : "main",
                                dir: Paths.home.appendingPathComponent(".claude"), isPrimary: true)]
        let others = ((try? fm.contentsOfDirectory(at: Paths.accountsDir, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for (i, url) in others.enumerated() {
            accounts.append(Account(index: i + 2, name: url.lastPathComponent, dir: url, isPrimary: false))
        }
        return accounts.map(withProfile)
    }

    private static func withProfile(_ account: Account) -> Account {
        withProfile(account, config: config(account.configFile))
    }

    /// The account's .claude.json, parsed. Store parses it once per change for the profile and Claude
    /// Code's cached usage together.
    static func config(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func withProfile(_ account: Account, config json: [String: Any]?) -> Account {
        var a = account
        guard let json else { return a }
        a.email = ""
        a.tier = ""
        guard let oauth = json["oauthAccount"] as? [String: Any] else { return a }
        a.email = oauth["emailAddress"] as? String ?? ""
        let tier = (oauth["userRateLimitTier"] as? String ?? "").lowercased()
        if tier.contains("max_20x") { a.tier = "Max 20x" }
        else if tier.contains("max_5x") { a.tier = "Max 5x" }
        else if tier.contains("pro") { a.tier = "Pro" }
        return a
    }
}

/// A kqueue watch on one path: a file's writes and replacements, or a directory's entries (not its
/// subtree). Atomic saves (write a temp file, rename it over) re-arm on the new file. While the path
/// doesn't exist, it watches the nearest existing ancestor's entries and re-arms when it appears.
/// Zero CPU and no timers while nothing changes. Callbacks arrive on the main queue.
final class PathWatch {
    let path: String
    private let handler: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var onTarget = false
    private var stopped = false

    init(path: String, onChange: @escaping () -> Void) {
        self.path = path
        handler = onChange
        arm()
    }

    deinit { source?.cancel() }

    func stop() {
        stopped = true
        source?.cancel()
        source = nil
    }

    private func arm() {
        source?.cancel()
        source = nil
        guard !stopped else { return }
        var fd = open(path, O_EVTONLY)
        onTarget = fd >= 0
        var dir = (path as NSString).deletingLastPathComponent
        while fd < 0 && !dir.isEmpty {
            fd = open(dir, O_EVTONLY)
            if dir == "/" { break }
            dir = (dir as NSString).deletingLastPathComponent
        }
        guard fd >= 0 else { return }
        let mask: DispatchSource.FileSystemEvent = onTarget ? [.write, .extend, .delete, .rename] : [.write]
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: .main)
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src, !self.stopped else { return }
            if !self.onTarget {
                self.arm()
                if self.onTarget { self.handler() }
                return
            }
            if !src.data.isDisjoint(with: [.delete, .rename]) { self.arm() }
            self.handler()
        }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
    }
}
