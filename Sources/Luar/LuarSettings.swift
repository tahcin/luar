import AppKit

/// Luar's own settings (spec 9a R11), UserDefaults-backed and typed. Plain statics, safe from any
/// thread (UserDefaults is thread-safe), so non-main-actor code such as PtyHost can read them.
///
/// Every setter posts `.settingsChanged` on the main queue with `userInfo["key"]` = the key's raw
/// value, so a consumer that caches a value can observe just the keys it cares about. Settings that
/// live in someone else's file are read there; see the integration hooks listed in the R11 report.
enum LuarSettings {
    /// Every key Luar's Settings page defines. All live under the `settings.` prefix.
    enum Key: String, CaseIterable {
        case theme = "settings.theme"
        case uiTextSize = "settings.uiTextSize"
        case defaultAccount = "settings.defaultAccount"
        /// Where new sessions start while no default is chosen (StartAccount.Rule).
        case startRule = "settings.startRule"
        case skipPermissions = "settings.skipPermissions"
        case asksFirst = "settings.asksFirst"
        case linkOpener = "settings.linkOpener"
        case restoreOnLaunch = "settings.restoreOnLaunch"
        /// M6: new sessions run in luar-ptyd and keep running when Luar quits, crashes or is reinstalled.
        case keepSessionsRunning = "settings.keepSessionsRunning"
        case warnBeforeClosingBusy = "settings.warnBeforeClosingBusy"
        case scrollbackLines = "settings.scrollbackLines"
        case cursorBlink = "settings.cursorBlink"
        case notifyFinished = "settings.notifyFinished"
        case notifyWaiting = "settings.notifyWaiting"
        case notifyLimitNear = "settings.notifyLimitNear"
        case dockBadge = "settings.dockBadge"
        case preferMetal = "settings.preferMetal"
        // V8 (spec 9b.5): run many sessions cheaply. (Hibernation was removed: no idle-minutes or
        // keep-awake keys; Luar never closes a session to save memory.)
        case backgroundPriority = "settings.backgroundPriority"
        case memoryGovernor = "settings.memoryGovernor"
        case keepUsageFresh = "settings.keepUsageFresh"
        case tellNewVersions = "settings.tellNewVersions"
        /// Projects by recent work ("recent", the default) or in the person's own order ("own"): ProjectOrder.swift.
        case projectSort = "settings.projectSort"
        /// The Mac doesn't fall asleep by itself while a session works (AutoAwake).
        case awakeWhileWorking = "settings.awakeWhileWorking"
        /// Claude session ids pinned "Full speed" (a string array, SessionPins).
        case fullSpeedSessions = "settings.fullSpeedSessions"
        // On paper (read by the new look only, except the sound and the display, which both looks follow)
        case movement = "settings.movement"          // Calm.key
        case ownColours = "settings.ownColours"      // OwnColour
        case terminalFont = "settings.terminalFont"
        case undoAfterClosing = "settings.undoAfterClosing"
        case notifySound = "settings.notifySound"
        case awakeDisplay = "settings.awakeDisplay"
        case menuBar = "settings.menuBar"            // MenuBarShows
        case backdrop = "luar.backdrop"
        case sidebarStyle = "luar.sidebar.style"
    }

    /// Keys owned by other files that "Reset Luar settings" also clears. Only user preferences:
    /// never `keepAwake` (AwakeController's safety flag) or first-run markers.
    static let foreignResetKeys = ["terminalFontSize"]

    private static var d: UserDefaults { .standard }

    private static func bool(_ k: Key, _ fallback: Bool) -> Bool { d.object(forKey: k.rawValue) as? Bool ?? fallback }
    private static func set(_ k: Key, _ value: Any?) {
        if let value { d.set(value, forKey: k.rawValue) } else { d.removeObject(forKey: k.rawValue) }
        changed(k.rawValue)
    }

    static func changed(_ key: String) {
        let post = { NotificationCenter.default.post(name: .settingsChanged, object: nil, userInfo: ["key": key]) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }

    // MARK: General

    enum Theme: String, CaseIterable {
        case system, light, dark
        var title: String { rawValue.capitalized }
    }

    static var theme: Theme {
        get { Theme(rawValue: d.string(forKey: Key.theme.rawValue) ?? "") ?? .system }
        // Put on right here: whoever changes it (Settings, ⌘K, the menu) must not have to remember that.
        set {
            set(.theme, newValue == .system ? nil : newValue.rawValue)
            if Thread.isMainThread { MainActor.assumeIsolated { applyTheme() } } else { DispatchQueue.main.async { applyTheme() } }
        }
    }

    /// Sets NSApp.appearance from `theme`. Called at launch and by each change of it.
    @MainActor static func applyTheme() {
        switch theme {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    enum TextSize: String, CaseIterable {
        case small, standard, large
        var title: String { self == .standard ? "Default" : rawValue.capitalized }
        /// Multiplier for UI font sizes.
        var scale: CGFloat {
            switch self {
            case .small: return 0.92
            case .standard: return 1
            case .large: return 1.1
            }
        }
    }

    /// UI text size (sidebar, pages, inspector). The terminal has its own size (DT.terminalFontSize).
    static var uiTextSize: TextSize {
        get { TextSize(rawValue: d.string(forKey: Key.uiTextSize.rawValue) ?? "") ?? .standard }
        set { set(.uiTextSize, newValue == .standard ? nil : newValue.rawValue) }
    }

    /// Terminal font size: DT.terminalFontSize's own key, plus the change notification the window
    /// observes to re-apply the theme to every tab.
    @MainActor static var terminalFontSize: CGFloat {
        get { DT.terminalFontSize }
        set {
            DT.terminalFontSize = newValue
            NotificationCenter.default.post(name: .terminalFontChanged, object: nil)
            changed("terminalFontSize")
        }
    }

    /// The account new sessions start on: an `Account.id` (its config dir path). nil = the first account.
    static var defaultAccountId: String? {
        get { d.string(forKey: Key.defaultAccount.rawValue) }
        set { set(.defaultAccount, newValue) }
    }

    private static let startsNewKey = "luar.startsOnLast"
    /// Without a choice: the project's last account for who began with it (`settleNewcomer`), else most usage left.
    static var startRule: StartAccount.Rule {
        get { d.string(forKey: Key.startRule.rawValue).flatMap(StartAccount.Rule.init) ?? (isNewcomer && d.bool(forKey: startsNewKey) ? .last : .most) }
        set { set(.startRule, newValue.rawValue) }
    }

    /// The default account among `accounts`: the same answer as AccountPrefs (falls back to the first
    /// account in the person's order when unset or gone).
    static func defaultAccount(in accounts: [Account]) -> Account? {
        AccountPrefs.defaultAccount(in: accounts)
    }

    /// Launch Claude with `--dangerously-skip-permissions`. Only ever because it is written down that somebody wants it:
    /// without a readable value Claude asks, whoever it is and whatever copy this is. (Until 25 December 2026 it was on
    /// unless switched off; for those who had it, it was written down.)
    static var skipPermissions: Bool {
        get { bool(.skipPermissions, false) }
        set { set(.skipPermissions, newValue) }
    }
    /// "Ask me first": Claude is started so that it asks before it changes a file or runs a command, whatever its own
    /// settings say. Its built-in default is `auto` by now, where a classifier decides instead of the person. Switched
    /// off, and without skipping, Claude starts as its own settings have it.
    static var asksFirst: Bool {
        get { bool(.asksFirst, true) }
        set { set(.asksFirst, newValue) }
    }
    /// What a session is started with. `default` is Claude Code's name for the mode it shows as "manual"; every version
    /// takes that word, the other one only from 2.1.200 on.
    static var permissionFlags: [String] { skipPermissions ? ["--dangerously-skip-permissions"] : asksFirst ? ["--permission-mode", "default"] : [] }

    private static let newcomerKey = "luar.newcomer"
    /// Came to the app after asking became the default. Written down at the first launch, before there is anything of
    /// theirs on disk, and never changed after that (not by Reset either).
    static var isNewcomer: Bool { d.object(forKey: newcomerKey) as? Bool ?? !hasBeenUsed }
    static func settleNewcomer() {
        let first = d.object(forKey: newcomerKey) == nil
        if first { d.set(!hasBeenUsed, forKey: newcomerKey) }
        // Who was here before this was a choice keeps what they know: most usage left. Written once, like the other.
        if d.object(forKey: startsNewKey) == nil { d.set(first && isNewcomer, forKey: startsNewKey) }
    }
    /// Tabs from an earlier time, or anything the older versions wrote down.
    static var hasBeenUsed: Bool {
        FileManager.default.fileExists(atPath: Paths.support.appendingPathComponent("tabs.json").path)
            || ["sidebarPinnedProjects", "terminalLastAccount", "fullDiskAccessCardShown"].contains { d.object(forKey: $0) != nil } || [.skipPermissions, .defaultAccount, .theme].contains { d.object(forKey: ($0 as Key).rawValue) != nil }
    }

    /// Where web links open: nil = the default browser, else the path of a chosen .app.
    static var linkOpenerAppPath: String? {
        get { d.string(forKey: Key.linkOpener.rawValue) }
        set { set(.linkOpener, newValue) }
    }

    /// Opens a web link where the person chose. Never in-app (spec R2).
    @MainActor static func openWebLink(_ url: URL) {
        guard SafeOpen.isLink(url) else { return }
        if let path = linkOpenerAppPath, FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: path),
                                    configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard let error else { return }
                let why = error.localizedDescription
                DispatchQueue.main.async { MainActor.assumeIsolated { Toasts.failed("Couldn’t open the link", why) } }
            }
        } else if !NSWorkspace.shared.open(url) {
            Toasts.failed("Couldn’t open the link", "No browser took it.")
        }
    }

    /// Read and set through ProjectOrderBook, which keeps the order itself.
    static func projectSort(_ store: UserDefaults = .standard) -> ProjectOrder.Sort {
        ProjectOrder.Sort(rawValue: store.string(forKey: Key.projectSort.rawValue) ?? "") ?? .own
    }
    static func choseProjectSort(_ store: UserDefaults) -> Bool { store.string(forKey: Key.projectSort.rawValue) != nil }
    static func setProjectSort(_ sort: ProjectOrder.Sort, _ store: UserDefaults = .standard) {
        if sort == .own { store.removeObject(forKey: Key.projectSort.rawValue) } else { store.set(sort.rawValue, forKey: Key.projectSort.rawValue) }
        changed(Key.projectSort.rawValue)
    }

    // MARK: Sessions

    static var restoreOnLaunch: Bool {
        get { bool(.restoreOnLaunch, true) }
        set { set(.restoreOnLaunch, newValue) }
    }

    /// M6 (spec 7.1): new sessions start in the luar-ptyd helper, so quitting or rebuilding Luar leaves
    /// them running; Luar reattaches on launch. Sessions already open keep running where they are.
    static var keepSessionsRunning: Bool {
        get { bool(.keepSessionsRunning, true) }
        set { set(.keepSessionsRunning, newValue) }
    }

    static var warnBeforeClosingBusy: Bool {
        get { bool(.warnBeforeClosingBusy, true) }
        set { set(.warnBeforeClosingBusy, newValue) }
    }

    static let scrollbackRange = 2_000...10_000
    /// 2,000 lines ≈ 2.2 MB per busy tab (5,000 was ≈ 5.5 MB); Claude Code redraws in place and barely
    /// uses scrollback, so this mostly bounds plain shells (spec 6a: 2,000–5,000).
    static let scrollbackDefault = 2_000

    /// Lines of scrollback per session. Applies to sessions opened after the change.
    static var scrollbackLines: Int {
        get {
            let v = d.object(forKey: Key.scrollbackLines.rawValue) as? Int ?? scrollbackDefault
            return min(scrollbackRange.upperBound, max(scrollbackRange.lowerBound, v))
        }
        set {
            let v = min(scrollbackRange.upperBound, max(scrollbackRange.lowerBound, newValue))
            set(.scrollbackLines, v == scrollbackDefault ? nil : v)
        }
    }

    /// Blinking cursor (it only ever blinks in the focused pane, spec 6a).
    static var cursorBlink: Bool {
        get { bool(.cursorBlink, true) }
        set { set(.cursorBlink, newValue) }
    }

    // MARK: Notifications

    static var notifyFinished: Bool {
        get { bool(.notifyFinished, true) }
        set { set(.notifyFinished, newValue) }
    }

    /// Waiting for input: permission prompts, questions and Claude's own notifications.
    static var notifyWaiting: Bool {
        get { bool(.notifyWaiting, true) }
        set { set(.notifyWaiting, newValue) }
    }

    static var notifyLimitNear: Bool {
        get { bool(.notifyLimitNear, true) }
        set { set(.notifyLimitNear, newValue) }
    }

    static var dockBadge: Bool {
        get { bool(.dockBadge, true) }
        set { set(.dockBadge, newValue) }
    }

    /// Whether AttentionCenter should post for this reason.
    static func notifies(_ reason: AttentionPolicy.Reason) -> Bool {
        switch reason {
        case .finished: notifyFinished
        case .needsInput, .notification: notifyWaiting
        }
    }

    // MARK: Performance

    /// Metal for the one visible pane (CoreGraphics while detached). Off = CoreGraphics everywhere.
    /// The LUAR_NO_METAL environment variable still wins.
    static var preferMetal: Bool {
        get { bool(.preferMetal, true) }
        set { set(.preferMetal, newValue) }
    }

    static var metalDisabledByEnvironment: Bool { ProcessInfo.processInfo.environment["LUAR_NO_METAL"] != nil }

    /// What SwiftTermCore.useMetal should be.
    static var useMetal: Bool { preferMetal && !metalDisabledByEnvironment }

    // MARK: Keep awake

    /// Hold off idle sleep while a session in Luar works (Awake.swift, AutoAwake). Doesn't cover a closed lid.
    static var awakeWhileWorking: Bool {
        get { bool(.awakeWhileWorking, true) }
        set { set(.awakeWhileWorking, newValue) }
    }

    // MARK: Many sessions (V8)

    /// Sessions off screen run at background priority, their whole process trees (SessionPriority.swift).
    static var backgroundPriority: Bool {
        get { bool(.backgroundPriority, true) }
        set { set(.backgroundPriority, newValue) }
    }

    /// Ask Claude Code what is used of an account that no session here speaks for (UsageLook.swift).
    static var keepUsageFresh: Bool {
        get { bool(.keepUsageFresh, true) }
        set { set(.keepUsageFresh, newValue) }
    }

    /// Ask GitHub once a day whether there is a newer version (UpdateNotice.swift). Off until the person says so.
    static var tellNewVersions: Bool {
        get { bool(.tellNewVersions, false) }
        set { set(.tellNewVersions, newValue) }
    }

    /// Under memory pressure, drop Luar's own caches, trim hidden tabs' scrollback and pause Activity
    /// indexing (MemoryGovernor.swift). Never touches a Claude process.
    static var memoryGovernor: Bool {
        get { bool(.memoryGovernor, true) }
        set { set(.memoryGovernor, newValue) }
    }

    // MARK: On paper

    /// The painted paper behind the window: "dawn", "moss" or "dusk"; nil is plain.
    static var backdrop: String? {
        get { d.string(forKey: Key.backdrop.rawValue).flatMap { $0.isEmpty || $0 == "none" ? nil : $0 } }
        set { set(.backdrop, newValue) }
    }

    /// The sidebar as "projects" (the default) or "inbox". The window does it; without one it is only written down.
    @MainActor static var sidebarIsInbox: Bool {
        get { Commands.hooks.inbox?.isOn() ?? (d.string(forKey: Key.sidebarStyle.rawValue) == "inbox") }
        set {
            guard newValue != sidebarIsInbox else { return }
            if let i = Commands.hooks.inbox { i.flip(); changed(Key.sidebarStyle.rawValue) } else { set(.sidebarStyle, newValue ? "inbox" : nil) }
        }
    }

    /// Projects by recent work or in the person's own order, wherever the order is kept.
    @MainActor static var sort: ProjectOrder.Sort {
        get { DataSpine.shared?.order.sort ?? projectSort() }
        set { if let book = DataSpine.shared?.order { book.sort = newValue } else { setProjectSort(newValue) } }
    }

    /// The terminal's typeface, by family name; nil is SF Mono. One that is no longer installed counts as nil.
    static var terminalFontFamily: String? {
        get { d.string(forKey: Key.terminalFont.rawValue) }
        set {
            set(.terminalFont, newValue)
            NotificationCenter.default.post(name: .terminalFontChanged, object: nil)
        }
    }

    /// A closed session waits six seconds for Undo before it ends. Off: it ends at once.
    static var undoAfterClosing: Bool {
        get { bool(.undoAfterClosing, true) }
        set { set(.undoAfterClosing, newValue) }
    }

    /// Notifications make macOS's sound.
    static var notifySound: Bool {
        get { bool(.notifySound, true) }
        set { set(.notifySound, newValue) }
    }

    /// While something keeps the Mac awake, its display stays on too (AwakeDisplay.swift).
    static var awakeDisplay: Bool {
        get { bool(.awakeDisplay, false) }
        set { set(.awakeDisplay, newValue) }
    }

    /// "Reset every setting" in the new look: everything on its pages, and what is on screen follows at once.
    @MainActor static func resetEverything() {
        sidebarIsInbox = false
        sort = .recent
        resetAll()
        resetRenderedAnswers()
        OwnColour.refresh()
    }

    // MARK: Reset

    /// Removes every key above plus `foreignResetKeys`, then re-applies the theme and tells observers.
    @MainActor static func resetAll() {
        for k in Key.allCases { d.removeObject(forKey: k.rawValue) }
        for k in foreignResetKeys { d.removeObject(forKey: k) }
        You.name = nil   // and nobody asks again
        applyTheme()
        NotificationCenter.default.post(name: .terminalFontChanged, object: nil)
        for k in Key.allCases { changed(k.rawValue) }
        changed("terminalFontSize")
    }
}

extension Notification.Name {
    /// A Luar setting changed. `userInfo["key"]` is the UserDefaults key.
    static let settingsChanged = Notification.Name("LuarSettingsChanged")
    /// DT.terminalFontSize changed from Settings: re-apply the terminal theme to every tab.
    static let terminalFontChanged = Notification.Name("LuarTerminalFontChanged")
}
