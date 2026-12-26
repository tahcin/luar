import AppKit

// How the app came to be: every version with what it added, changed and fixed, from Resources/History.json. The same file
// makes CHANGELOG.md and the release notes (scripts/history.py), so nothing is said twice. The page is SettingsStory.
//
// After an update a notice says so once, with a way to that page.

struct StoryVersion: Equatable {
    /// "0.0.2"; the ones from before there were numbers have none.
    var number: String?
    var name: String, line: String
    /// The time on the clock where it was made; nil: not out yet.
    var at: DateComponents?
    var added: [String] = [], changed: [String] = [], fixed: [String] = []
    /// How much there was of it, in lines of Swift.
    var lines = 0

    /// Its row in Settings.
    var id: String { "version " + (number ?? name) }
    var parts: [(name: String, lines: [String])] { [("Added", added), ("Changed", changed), ("Fixed", fixed)].filter { !$0.lines.isEmpty } }

    init?(_ d: [String: Any]) {
        guard let name = d["name"] as? String else { return nil }
        self.name = name
        number = d["version"] as? String
        line = d["line"] as? String ?? ""
        at = (d["at"] as? String).flatMap(Self.clock)
        added = d["added"] as? [String] ?? []; changed = d["changed"] as? [String] ?? []; fixed = d["fixed"] as? [String] ?? []
        lines = d["lines"] as? Int ?? 0
    }
    /// "2026-10-17 11:38", or the day alone
    static func clock(_ s: String) -> DateComponents? {
        let n = s.split { !$0.isNumber }.compactMap { Int($0) }
        if n.count == 3 { return DateComponents(year: n[0], month: n[1], day: n[2]) }
        return n.count == 5 ? DateComponents(year: n[0], month: n[1], day: n[2], hour: n[3], minute: n[4]) : nil
    }
    private var moment: Date? { at.flatMap { Calendar(identifier: .gregorian).date(from: $0) } }
    /// "26 December", as this Mac writes it.
    var day: String { moment?.formatted(.dateTime.day().month(.wide)) ?? "Not out yet" }
    /// "26 December, 17:07"
    var dayAndTime: String { at?.hour == nil ? day : moment.map { "\(day), \(UsageLine.time($0))" } ?? day }
    /// "26 December 2026 at 17:07"
    var when: String { moment.map { $0.formatted(.dateTime.day().month(.wide).year()) + (at?.hour == nil ? "" : " at " + UsageLine.time($0)) } ?? "Not out yet" }
    /// Days from its day to `now`'s, by the calendar.
    func days(until now: Date) -> Int {
        let c = Calendar(identifier: .gregorian)
        return moment.flatMap { c.dateComponents([.day], from: c.startOfDay(for: $0), to: c.startOfDay(for: now)).day } ?? 0
    }
}

@MainActor enum Story {
    /// Newest first. Read when somebody asks for it.
    static let versions: [StoryVersion] = {
        guard let u = Art.folder?.deletingLastPathComponent().appendingPathComponent("History.json"), let d = try? Data(contentsOf: u) else { return [] }
        return read(d)
    }()
    nonisolated static func read(_ d: Data) -> [StoryVersion] {
        ((try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["versions"] as? [[String: Any]] ?? []).compactMap(StoryVersion.init)
    }

    #if DEBUG
    /// Checks only: as if this copy were that version, installed and in front.
    static var staged: String?
    #endif
    /// The number this copy has, without "-beta.1".
    static var mine: String {
        #if DEBUG
        if let staged { return staged }
        #endif
        return Release.running.map { $0.numbers.map(String.init).joined(separator: ".") } ?? PtyHost.bundleVersion
    }

    /// "It began on 17 October 2026 as a small menu bar app."
    static func opening(_ all: [StoryVersion]) -> String {
        guard let first = all.last, let day = first.at.flatMap({ Calendar(identifier: .gregorian).date(from: $0) }) else { return "What each version changed." }
        return "It began on \(day.formatted(.dateTime.day().month(.wide).year())) as a small app in the menu bar."
    }
    /// The numbers under the picture: only what is counted from the list itself.
    static func numbers(_ all: [StoryVersion], now: Date) -> [(value: Int, word: String)] {
        let days = all.last?.days(until: now) ?? 0, lines = all.map(\.lines).max() ?? 0
        func sum(_ k: KeyPath<StoryVersion, [String]>) -> Int { all.reduce(0) { $0 + $1[keyPath: k].count } }
        return [(days, days == 1 ? "day" : "days"), (all.count, all.count == 1 ? "version" : "versions"), (sum(\.added), "things added"), (sum(\.fixed), "things fixed"), (lines, "lines of code")]
            .filter { $0.0 > 0 }
    }
    static var thisCopy: String {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        return "\(AppName.shown) \(Release.name)" + (build.map { ", build \($0)" } ?? "") + ", built \(buildStamp)"
    }
}

/// "Updated to 0.0.2", once for every version, and never to somebody for whom it is the first.
@MainActor enum AfterUpdate {
    static let key = "story.told"
    private static let newsKey = "story.unread"
    /// There was an update, and nobody has looked at what it changed.
    static var isUnread: Bool { d.bool(forKey: newsKey) }
    static func looked() { if isUnread { d.removeObject(forKey: newsKey) } }
    private static var d: UserDefaults { .standard }
    /// Everything was taken over from an earlier app at this very start: to this one they are new.
    static var isFirstStart = false

    enum Step: Equatable { case nothing, remember, tell }
    /// `told`: the version last told about, or begun with. `used`: this Mac had the app before there was a `told`.
    nonisolated static func step(told: String?, now: String, used: Bool, first: Bool) -> Step {
        guard let mine = Release(now) else { return .nothing }
        guard let told, let was = Release(told) else { return used && !first ? .tell : .remember }
        return was == mine ? .nothing : was < mine ? .tell : .remember   // an older one put back says nothing
    }
    /// 0.0.1 wrote down no version, and called itself 0.1. What says that it was here is what every used copy leaves behind:
    /// the open tabs, what was moved, the first steps, a project or an account somebody chose. Never `isNewcomer`: that is
    /// kept for good, also for somebody who began with 0.0.1.
    nonisolated static func wasUsed(_ support: URL, _ has: (String) -> Bool) -> Bool {
        ["tabs.json", "moved.json"].contains { FileManager.default.fileExists(atPath: support.appendingPathComponent($0).path) }
            || ["akari.firstStepsShown", "sidebarPinnedProjects", "terminalLastAccount", "sidebarProjectOrder"].contains(where: has)
    }

    #if DEBUG
    private static var isStaged: Bool { Story.staged != nil }
    #else
    private static let isStaged = false
    #endif
    private static var isDue = false
    /// At launch, before this copy writes anything of its own.
    static func look() {
        guard Look.akari, AppCopy.current != .test || isStaged else { return }
        switch step(told: d.string(forKey: key), now: Story.mine, used: wasUsed(Paths.support) { d.object(forKey: $0) != nil }, first: isFirstStart) {
        case .nothing: break
        case .remember: d.set(Story.mine, forKey: key)
        case .tell: isDue = true; d.set(true, forKey: newsKey)
        }
    }

    private static var watch: NSObjectProtocol?
    /// Once the launch is over. Waits until somebody looks at the window and nothing lies over it.
    static func start() {
        guard isDue, watch == nil else { return }
        watch = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LaunchPhase.later(1) { tell() } }
        }
        LaunchPhase.later(1) { tell() }
    }
    private static func tell() {
        guard let w = watch, NSApp.isActive || isStaged, let wc = MainWindowController.existing, wc.isOpen, !wc.hasOverlay, MSheet.current == nil, OnboardingView.current == nil, TourView.current == nil else { return }
        NotificationCenter.default.removeObserver(w)
        watch = nil
        isDue = false
        let was = d.string(forKey: key)
        d.set(Story.mine, forKey: key)
        Toasts.show(notice(Story.mine) { [weak wc] in wc?.showStory(since: was) })
    }
    static func notice(_ version: String, _ see: @escaping () -> Void) -> Toast {
        var t = Toast("Updated to \(version)", Story.versions.first { $0.number == version }?.name ?? "", lead: .icon("sparkle"))
        t.action = ("See what’s new", see); t.seconds = 12; t.key = "updates"
        return t
    }
}

extension MainWindowController {
    /// What's new, at this copy's version. `since`: the version somebody had before; what came after it lies open.
    func showStory(since: String? = nil, from: NSView? = nil) {
        let all = Story.versions, had = since.flatMap { s in all.firstIndex { $0.number == s } }
        SettingsStoryRow.unfold(had.map { Array(all[..<$0]) } ?? [])
        showSettings(.story, row: all.first { $0.number == Story.mine }?.id, from: from)
    }
}
