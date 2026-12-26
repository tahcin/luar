import AppKit

// "A new version is out", the quiet way. Off until the person says yes; asked once, not at the first start. Then GitHub's
// public list of releases is read at most once a day, while the app is being used, and a newer version is one line with a
// button that opens its page. Nothing is downloaded or installed, and nothing about this Mac is in the request.

/// Where the app lives in public: "owner/name" on GitHub. Empty: nothing that needs the address is shown or asked.
enum PublicHome {
    static let repository = "tahcin/luar"

    /// An address made of anything but plain letters is no address.
    static func isAddress(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil }
    #if DEBUG
    /// Checks and pictures only.
    nonisolated(unsafe) static var staged: String?
    static var address: String { staged ?? repository }
    #else
    static var address: String { repository }
    #endif
    static var isKnown: Bool { isAddress(address) }

    static var releases: URL? { isKnown ? URL(string: "https://api.github.com/repos/\(address)/releases?per_page=10") : nil }
    static func page(of tag: String) -> URL? { isKnown && Release(tag) != nil ? URL(string: "https://github.com/\(address)/releases/tag/\(tag)") : nil }

    /// In the browser chosen in Settings. A Mac without one that works says so.
    @MainActor static func open(_ url: URL) {
        if let app = MochiSettings.linkOpenerAppPath, FileManager.default.fileExists(atPath: app) { OpenRouter.open(.web(url)); return }
        if !NSWorkspace.shared.open(url) { Toasts.failed("Couldn’t open the browser", url.host.map { "The page is on \($0)" } ?? "") }
    }
}

/// A version as its tag has it: v0.0.1-beta.1. Compared the way semver.org says: a beta comes before its release.
struct Release: Comparable {
    let numbers: [Int], before: [String]

    init?(_ tag: String) {
        guard tag.count < 60, tag.range(of: #"^v?[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$"#, options: .regularExpression) != nil else { return nil }
        let s = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let halves = s.split(separator: "-", maxSplits: 1).map(String.init)
        numbers = halves[0].split(separator: ".").compactMap { Int($0) }
        before = halves.count > 1 ? halves[1].split(separator: ".").map(String.init) : []
    }

    static func < (a: Release, b: Release) -> Bool {
        if a.numbers != b.numbers { return a.numbers.lexicographicallyPrecedes(b.numbers) }
        if a.before.isEmpty || b.before.isEmpty { return !a.before.isEmpty && b.before.isEmpty }
        for (x, y) in zip(a.before, b.before) where x != y {
            switch (Int(x), Int(y)) {
            case let (i?, j?): return i < j
            case (_?, nil): return true
            case (nil, _?): return false
            default: return x < y
            }
        }
        return a.before.count < b.before.count
    }

    /// "0.0.1 beta 1": as a person reads it.
    var words: String { ([numbers.map(String.init).joined(separator: ".")] + before).joined(separator: " ") }

    /// This copy. The bundle's own version can't hold "-beta.1", so make-release.sh writes the whole tag beside it.
    static let running: Release? = {
        let i = Bundle.main.infoDictionary
        return ((i?["LuarRelease"] ?? i?["CFBundleShortVersionString"]) as? String).flatMap(Release.init)
    }()
    /// What Settings and a report call this copy.
    static var name: String { running?.words ?? PtyHost.bundleVersion }
}

@MainActor enum UpdateNotice {
    private static let lastKey = "updates.lastLook", askedKey = "updates.asked", daysKey = "updates.days", foundKey = "updates.found", toldKey = "updates.told"
    private static var d: UserDefaults { .standard }
    nonisolated static let day: TimeInterval = 24 * 3600

    // MARK: Pure

    /// Once a day at most, also when it failed. A clock that was set back doesn't silence it for good.
    nonisolated static func isDue(last: Date?, now: Date) -> Bool { last.map { abs(now.timeIntervalSince($0)) >= day } ?? true }
    /// Asked on the third day somebody uses the app, and never again.
    nonisolated static func mayAsk(days: Int, asked: Bool, on: Bool) -> Bool { !asked && !on && days >= 3 }

    /// The newest tag in GitHub's answer that is newer than `mine`. Only tags are read, and only those that look like ours.
    nonisolated static func newest(in data: Data, than mine: Release) -> String? {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return list.compactMap { r -> (String, Release)? in
            guard r["draft"] as? Bool != true, let t = r["tag_name"] as? String, let v = Release(t), v > mine else { return nil }
            return (t, v)
        }.max { $0.1 < $1.1 }?.0
    }

    /// Everything that leaves this Mac: a plain GET that says "Luar" and nothing else. No version, language, cookie or id.
    nonisolated static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        r.setValue("Luar", forHTTPHeaderField: "User-Agent")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("en", forHTTPHeaderField: "Accept-Language")
        r.httpShouldHandleCookies = false
        return r
    }

    // MARK: When

    /// Found and still newer than this copy.
    static var found: (tag: String, version: Release)? {
        guard MochiSettings.tellNewVersions, PublicHome.isKnown, let t = d.string(forKey: foundKey), let v = Release(t), let mine = Release.running, v > mine else { return nil }
        return (t, v)
    }

    private static var watch: NSObjectProtocol?
    /// Once, after launch. Looks whenever the app comes to the front, so an app nobody uses asks nobody anything.
    static func start() {
        guard PublicHome.isKnown, AppCopy.isInstalled, Release.running != nil, watch == nil else { return }
        watch = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LaunchPhase.later(2) { turn() } }
        }
        LaunchPhase.later(20) { turn() }
    }

    private static func turn() {
        countDay()
        if mayAsk(days: d.stringArray(forKey: daysKey)?.count ?? 0, asked: d.bool(forKey: askedKey), on: MochiSettings.tellNewVersions) { ask(); return }
        if MochiSettings.tellNewVersions, isDue(last: d.object(forKey: lastKey) as? Date, now: Date()) { look() } else { tell() }
    }

    /// The first three days it was used on, by date; not needed any more once it has asked.
    private static func countDay() {
        guard !d.bool(forKey: askedKey) else { return }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date()), today = "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
        let days = d.stringArray(forKey: daysKey) ?? []
        if days.count < 3, !days.contains(today) { d.set(days + [today], forKey: daysKey) }
    }

    private static var canSpeak: Bool { NSApp.isActive && MainWindowController.existing?.window?.isVisible == true }

    static func ask() {
        guard canSpeak else { return }
        d.set(true, forKey: askedKey)
        d.removeObject(forKey: daysKey)
        Toasts.show(question { MochiSettings.tellNewVersions = true; look() })
    }
    static func question(_ yes: @escaping () -> Void) -> Toast {
        var t = Toast("Hear about new versions?", "\(AppName.shown) would ask GitHub once a day. Also in Settings.", lead: .icon("bell"))
        t.action = ("Yes", yes); t.seconds = 20; t.key = "updates"
        return t
    }

    private static func look() {
        guard let url = PublicHome.releases, let mine = Release.running else { return }
        d.set(Date(), forKey: lastKey)
        let s = URLSession(configuration: .ephemeral, delegate: SameHost(), delegateQueue: nil)
        s.dataTask(with: request(url)) { data, answer, _ in
            let ok = (answer as? HTTPURLResponse)?.statusCode == 200, tag = data.flatMap { ok && $0.count < 4 << 20 ? newest(in: $0, than: mine) : nil }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if ok { d.set(tag, forKey: foundKey) }   // no answer changes nothing
                    tell()
                }
            }
        }.resume()
        s.finishTasksAndInvalidate()
    }

    /// Each version is told about once; Settings keeps the line after that.
    private static func tell() {
        guard canSpeak, let f = found, d.string(forKey: toldKey) != f.tag else { return }
        d.set(f.tag, forKey: toldKey)
        Toasts.show(line(f.version) { open(f.tag) })
    }
    static func line(_ v: Release, _ see: @escaping () -> Void) -> Toast {
        var t = Toast("\(AppName.shown) \(v.words) is out", "What is new, and the download", lead: .icon("sparkle"))
        t.action = ("See it", see); t.seconds = 12; t.key = "updates"
        return t
    }
    static func open(_ tag: String) { PublicHome.page(of: tag).map(PublicHome.open) }

    /// GitHub sends on to its own address when a repository was renamed; anywhere else is not followed.
    private final class SameHost: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard let u = request.url, u.scheme == "https", u.host == "api.github.com" else { completionHandler(nil); return }
            completionHandler(UpdateNotice.request(u))
        }
    }
}
