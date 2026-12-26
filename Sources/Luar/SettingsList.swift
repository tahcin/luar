import AppKit
import UniformTypeIdentifiers

// Every setting of the new look, once: what it is called, what one line says about it, which other words find it, and
// how it is read and changed. SettingsSheet shows them, SettingsRows draws them. Only settings that do something are in
// the list; docs/redesign/BUILD-PLAN.md, decision 10, names four that never come back.

@MainActor
struct SettingsEntry {
    enum Kind {
        case toggle(get: () -> Bool, set: (Bool) -> Void)
        case pick(() -> [Option], set: (Int) -> Void)
        case segments([String], get: () -> Int, set: (Int) -> Void)
        /// A few words of one's own, kept as they are written.
        case words(String, get: () -> String, set: (String) -> Void)
        /// A quiet fact, and perhaps a button.
        case fact(() -> String, button: (() -> (word: String, run: (NSView) -> Void)?)? = nil)
        /// Lines of plain text that open under the row.
        case text(() -> String)
        case theme, backdrop, held, keys, usage, config
        /// What's new: its numbers, and one version.
        case numbers, version(StoryVersion)
    }
    struct Option {
        var title: String
        var on = false
        /// Can't be chosen now, and why.
        var why: String?
        var account: SideAccount?
        /// One that isn't an account, among accounts.
        var icon: String?
    }

    let id: String
    let name: String
    var help: () -> String
    /// Other words for it (sheets.js, `KW`); its options and its help are searched as well.
    var words = ""
    let kind: Kind
    /// Why it can't be changed now; nil when it can.
    var why: () -> String? = { nil }
    /// Left out of the page while this is false.
    var shows: () -> Bool = { true }

    /// Has a line of its own with a name, so search can point at it.
    var isListed: Bool { switch kind { case .held, .numbers: return false; default: return true } }
    /// One of the versions: found by its number and its name here, but not among ⌘K's settings.
    var isVersion: Bool { if case .version = kind { return true }; return false }
    var hidden: String {
        var w = [words, help()]
        switch kind {
        case .pick(let options, _): w += options().map(\.title)
        case .segments(let s, _, _): w += s
        case .fact(_, let b): w.append(b?()?.word ?? "")
        case .theme: w.append("same as macos light dark")
        case .backdrop: w.append("plain dawn moss dusk")
        default: break
        }
        return w.joined(separator: " ").lowercased()
    }
}

@MainActor
struct SettingsPart {
    var title = ""
    var rows: [SettingsEntry]
}

enum SettingsTab: String, CaseIterable {
    case general, appearance, sessions, notifications, shortcuts, awake, config, performance, advanced, story

    var name: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .sessions: "Sessions"
        case .notifications: "Notifications"
        case .shortcuts: "Shortcuts"
        case .awake: "Keep awake"
        case .config: "Claude Code config"
        case .performance: "Performance"
        case .advanced: "Advanced"
        case .story: "What’s new"
        }
    }
    var icon: String {
        switch self {
        case .general: "settings"
        case .appearance: "palette"
        case .sessions: "terminal"
        case .notifications: "bell"
        case .shortcuts: "keyboard"
        case .awake: "cup"
        case .config: "file"
        case .performance: "gauge"
        case .advanced: "wrench"
        case .story: "sparkle"
        }
    }
    /// The words on its painted strip.
    var title: String {
        switch self {
        case .general: "Make yourself at home"
        case .appearance: "By day and by night"
        case .sessions: "Sessions keep going"
        case .notifications: "Only when it matters"
        case .shortcuts: "A key for everything"
        case .awake: "Awake while Claude works"
        case .config: "What Claude reads"
        case .performance: "Light on your Mac"
        case .advanced: "Permissions and repairs"
        case .story: "The story so far"
        }
    }
    @MainActor func line(_ now: SettingsFacts) -> String {
        switch self {
        case .general: "How \(AppName.shown) opens, and where Claude starts."
        case .appearance: "Everything here changes the window behind it at once."
        case .sessions: "What happens when you close one, quit or restart."
        case .notifications: "\(AppName.shown) speaks up for sessions you are not looking at."
        case .shortcuts: "These belong to the window. All other typing goes to Claude."
        case .awake: now.awakeLine.text
        case .config: "Each account’s own files. \(AppName.shown) shows them and never changes them."
        case .performance: "What \(AppName.shown) itself uses. Sessions run on their own and are not counted."
        case .advanced: "What macOS lets \(AppName.shown) do, its logs, and starting over."
        case .story: Story.opening(Story.versions)
        }
    }
    /// Today's sections by the names other places still ask for.
    init?(section: String) {
        switch section {
        case "keep-awake": self = .awake
        case "claude-config": self = .config
        default: self.init(rawValue: section)
        }
    }
}

// MARK: - The list

@MainActor
enum SettingsList {
    private typealias E = SettingsEntry
    static let installedOnly = "Only in the installed app"

    private static func toggle(_ id: String, _ name: String, _ help: @autoclosure @escaping () -> String, _ words: String, get: @escaping () -> Bool, set: @escaping (Bool) -> Void) -> SettingsEntry {
        E(id: id, name: name, help: help, words: words, kind: .toggle(get: get, set: set))
    }

    static func parts(_ tab: SettingsTab, _ page: SettingsSheet) -> [SettingsPart] {
        switch tab {
        case .general: general(page)
        case .appearance: appearance(page)
        case .sessions: sessions(page)
        case .notifications: notifications(page)
        case .shortcuts: [.init(rows: [E(id: "keys", name: "Keyboard shortcuts", help: { "" }, words: "shortcut shortcuts keyboard hotkey keys " + SettingsKeys.words, kind: .keys)])]
        case .awake: awake(page)
        case .config: [.init(rows: [E(id: "cfg", name: "Instructions, skills and servers", help: { "" }, words: "claude.md settings.json mcp skills hooks plugins agents commands permissions rules model status line keybindings marketplaces", kind: .config)])]
        case .performance: performance(page)
        case .advanced: advanced(page)
        case .story: story(page)
        }
    }

    // MARK: General

    private static func general(_ page: SettingsSheet) -> [SettingsPart] {
        let store = page.env.store
        var login = toggle("login", "Open \(AppName.shown) when you log in", "Sits in the menu bar until you need it.", "login startup launch start",
                           get: { page.now.opensAtLogin }, set: { store.launchAtLogin = $0; SettingsFacts.askAgain() })
        login.why = { AppCopy.isInstalled || page.now.isSample ? nil : installedOnly }
        let skip = toggle("skip", "Skip permission prompts", "Claude runs commands without asking. Only for folders you can afford to lose.", "dangerously permission yolo allow ask",
                          get: { MochiSettings.skipPermissions }, set: { on in
                              MochiSettings.skipPermissions = on
                              if !on { MochiSettings.asksFirst = true }   // "asks" has to be true, whatever Claude's own settings say
                              page.say(on ? "Claude will not ask any more" : "Claude asks before it runs something", "Only sessions you start from now on")
                          })
        return [
            .init(rows: [
                E(id: "you", name: "Your name", help: { "\(AppName.shown) greets you with it. It stays on this Mac." }, words: "name call me greeting good morning afternoon evening hello nickname who",
                  kind: .words("What should I call you?", get: { You.name ?? "" }, set: { You.answer($0) })),
                login,
                E(id: "bar", name: "Beside the menu bar lantern", help: { "It glows when something needs you." }, words: "menubar menu bar percent icon count",
                  kind: .pick({ MenuBarShows.allCases.map { .init(title: $0.title, on: $0 == MenuBarShows.now) } }, set: { MenuBarShows.now = MenuBarShows.allCases[$0] })),
            ]),
            .init(rows: [
                E(id: "default", name: "Default account", help: { page.now.defaultAccount != nil ? "New sessions start here, unless the project last used another one or this one is out of usage."
                      : page.now.startRule == .last ? "New sessions start on the account you last used in that project." : "New sessions start on the account with most left of its five hours and its week, whatever the project used last." },
                  words: "account start claude automatic project last most usage left work private",
                  kind: .pick({ StartAccount.Rule.allCases.map { r in .init(title: r.title, on: page.now.defaultAccount == nil && page.now.startRule == r, icon: r == .last ? "folder" : "gauge") }
                                  + page.now.accounts.map { .init(title: $0.name, on: $0.id == page.now.defaultAccount, account: $0) } },
                              set: { i in
                                  let rules = StartAccount.Rule.allCases
                                  if rules.indices.contains(i) { MochiSettings.startRule = rules[i]; AccountPrefs.defaultAccountId = nil }
                                  else if page.now.accounts.indices.contains(i - rules.count) { AccountPrefs.defaultAccountId = page.now.accounts[i - rules.count].id }
                              })),
                skip,
            ]),
            .init(rows: [
                E(id: "links", name: "Open web links in", help: { "Links never open inside \(AppName.shown)." }, words: "browser url link safari chrome firefox",
                  kind: .pick({ SettingsLinks.options() }, set: { SettingsLinks.choose($0, page) })),
                toggle("answers", "Show long answers as a page", "Tables, math and long replies can open in Preview, laid out. Nothing is added to Claude’s session.",
                       "rendered answers markdown table math preview", get: { MochiSettings.renderedAnswers }, set: { MochiSettings.renderedAnswers = $0 }),
            ]),
            .init(rows: news()),
        ]
    }

    /// New versions: only when the app knows where it lives in public (PublicHome).
    private static func news() -> [SettingsEntry] {
        var look = toggle("news", "Tell me about new versions", "\(AppName.shown) asks GitHub once a day. It sends nothing about you and installs nothing.", "update updates upgrade version release github",
                          get: { MochiSettings.tellNewVersions }, set: { MochiSettings.tellNewVersions = $0 })
        look.shows = { PublicHome.isKnown }
        var out = E(id: "newer", name: "A new version is out", help: { UpdateNotice.found.map { "\(AppName.shown) \($0.version.words). You have \(Release.name)." } ?? "" }, words: "update download",
                    kind: .fact({ "" }, button: { ("See it", { _ in if let f = UpdateNotice.found { UpdateNotice.open(f.tag) } }) }))
        out.shows = { UpdateNotice.found != nil }
        return [out, look]
    }

    // MARK: Appearance

    private static func appearance(_ page: SettingsSheet) -> [SettingsPart] {
        let sizes = MochiSettings.TextSize.allCases, points = Array(9...28)
        return [
            .init(rows: [E(id: "theme", name: "Theme", help: { "" }, words: "dark light night mode appearance system", kind: .theme)]),
            .init(rows: [
                E(id: "side", name: "Sidebar", help: { "By project, or what needs you first across all of them." }, words: "inbox projects layout list",
                  kind: .segments(["Projects", "Inbox"], get: { page.now.sideIsInbox ? 1 : 0 }, set: { MochiSettings.sidebarIsInbox = $0 == 1 })),
                E(id: "sort", name: "Sort projects", help: { "Most recent moves a project up when you work in it. Pinned ones stay on top." }, words: "order recent",
                  kind: .pick({ [.init(title: "Most recent", on: MochiSettings.sort == .recent), .init(title: "My own order", on: MochiSettings.sort == .own)] },
                              set: { MochiSettings.sort = $0 == 0 ? .recent : .own })),
            ]),
            .init(title: "Backdrop", rows: [
                E(id: "backdrop", name: "Backdrop", help: { "" }, words: "wallpaper background picture painting paper", kind: .backdrop),
                toggle("own", "Colour for projects and accounts", "A small dot of its own on each. Orange stays for what needs you.", "color colour tint label dot",
                       get: { OwnColour.on }, set: { OwnColour.on = $0 }),
            ]),
            .init(rows: [
                E(id: "size", name: "Interface text", help: { "Sidebar, pages and panels." }, words: "font zoom bigger smaller size",
                  kind: .pick({ sizes.map { .init(title: $0.title, on: $0 == MochiSettings.uiTextSize) } }, set: { MochiSettings.uiTextSize = sizes[$0] })),
                E(id: "font", name: "Terminal text", help: { "The same in every session. Also \(SettingsKeys.keys((nil, [.bigger]))) and \(SettingsKeys.keys((nil, [.smaller])))." }, words: "font size zoom monospace points",
                  kind: .pick({ points.map { .init(title: "\($0) pt", on: $0 == Int(MochiSettings.terminalFontSize)) } }, set: { MochiSettings.terminalFontSize = CGFloat(points[$0]) })),
                E(id: "face", name: "Terminal typeface", help: { "Every fixed-width one on this Mac." }, words: "font family monospace menlo sf mono",
                  kind: .pick({ SettingsFonts.options() }, set: { MochiSettings.terminalFontFamily = $0 == 0 ? nil : SettingsFonts.families[$0 - 1] })),
                E(id: "motion", name: "Movement", help: { "Reduced turns movement into short fades." }, words: "animation reduce motion calm",
                  kind: .pick({ zip(["Same as macOS", "Full", "Reduced"], Calm.Movement.allCases).map { .init(title: $0, on: $1 == Calm.movement) } },
                              set: { Calm.movement = Calm.Movement.allCases[$0] })),
            ]),
        ]
    }

    // MARK: Sessions

    private static func sessions(_ page: SettingsSheet) -> [SettingsPart] {
        func lines() -> [Int] {
            let steps = [2_000, 3_000, 5_000, 7_500, 10_000], now = MochiSettings.scrollbackLines
            return steps.contains(now) ? steps : (steps + [now]).sorted()
        }
        return [
            .init(rows: [
                toggle("keeprun", "Keep sessions running when \(AppName.shown) quits", "They run on their own. \(AppName.shown) finds them again when it opens.", "background quit crash update helper",
                       get: { MochiSettings.keepSessionsRunning }, set: { MochiSettings.keepSessionsRunning = $0 }),
                toggle("restore", "Bring sessions back at launch", "Each one continues on the account it used.", "reopen relaunch restore tabs resume",
                       get: { MochiSettings.restoreOnLaunch }, set: { MochiSettings.restoreOnLaunch = $0 }),
                toggle("undo", "Offer Undo after closing a session", "The session really ends after six seconds.", "close undo reopen",
                       get: { MochiSettings.undoAfterClosing }, set: { MochiSettings.undoAfterClosing = $0 }),
                toggle("warn", "Ask before closing a busy session", "Only while Claude is in the middle of something, or a command runs.", "confirm close ask busy warn",
                       get: { MochiSettings.warnBeforeClosingBusy }, set: { MochiSettings.warnBeforeClosingBusy = $0 }),
            ]),
            .init(rows: [
                E(id: "bring", name: "Sessions from elsewhere", help: { "From the terminal, your editor and Claude’s own app. They are read where they are." }, words: "import bring in previous history earlier terminal",
                  kind: .fact({ "" }, button: { ("Bring in…", { from in Commands.run(.bringIn, on: .init(from: from)) }) })),
            ]),
            .init(rows: [
                E(id: "scroll", name: "Lines to keep", help: { "For each session opened from now on. More lines use more memory." }, words: "scrollback history buffer lines",
                  kind: .pick({ lines().map { .init(title: "\(number($0)) lines", on: $0 == MochiSettings.scrollbackLines) } }, set: { MochiSettings.scrollbackLines = lines()[$0] })),
                toggle("cursor", "Blinking cursor", "Only in the pane you type in.", "blink caret", get: { MochiSettings.cursorBlink }, set: { MochiSettings.cursorBlink = $0 }),
            ]),
        ]
    }

    // MARK: Notifications

    private static func notifications(_ page: SettingsSheet) -> [SettingsPart] {
        [
            .init(title: "Tell me when", rows: [
                toggle("nwait", "Claude needs you", "Permission prompts and questions.", "waiting input permission question", get: { MochiSettings.notifyWaiting }, set: { MochiSettings.notifyWaiting = $0 }),
                toggle("ndone", "Claude is done", "A turn ended in a session you are not looking at.", "finished", get: { MochiSettings.notifyFinished }, set: { MochiSettings.notifyFinished = $0 }),
                toggle("nlimit", "An account runs low", "At 80 and at 95 percent of its five hours, and when they start again.", "usage limit near percent", get: { MochiSettings.notifyLimitNear }, set: { MochiSettings.notifyLimitNear = $0 }),
            ]),
            .init(rows: [
                toggle("nsound", "Sound", "Plays once, never repeats.", "sound silent mute", get: { MochiSettings.notifySound }, set: { MochiSettings.notifySound = $0 }),
                toggle("nbadge", "Number on the Dock icon", "How many sessions wait for you.", "badge dock count", get: { MochiSettings.dockBadge }, set: { MochiSettings.dockBadge = $0 }),
            ]),
            .init(rows: [
                E(id: "nperm", name: "Permission", help: { "macOS decides about banners and sounds, and keeps quiet during a Focus." }, words: "macos system settings banner focus do not disturb quiet",
                  kind: .fact({ NoticePermission.now == .on ? "Allowed" : NoticePermission.now == .off ? "Off" : "Not asked yet" }, button: {
                      NoticePermission.now == .notAsked ? ("Allow", { _ in NoticePermission.ask { _ in page.refresh() } }) : ("Open System Settings", { _ in SettingsLinks.openNotifications() })
                  })),
            ]),
        ]
    }

    // MARK: Keep awake

    private static func awake(_ page: SettingsSheet) -> [SettingsPart] {
        let awake = page.env.store.awake
        func notHere() -> String? { AppCopy.isInstalled || page.now.isSample ? nil : installedOnly }
        var mode = E(id: "awake", name: "Keep the Mac awake", help: {
            switch page.now.awake {
            case .never: "Long tasks stop when the Mac goes to sleep."
            case .working: "While Claude works lets go as soon as nothing is working, and at \(AutoAwake.lowBattery)% battery."
            case .always: "Until you turn it off, restart, or the Mac gets too hot. A closed lid counts too."
            }
        }, words: "sleep caffeine lid clamshell closed awake", kind: .pick({
            [.init(title: "Never", on: page.now.awake == .never), .init(title: "While Claude works", on: page.now.awake == .working),
             .init(title: "Always, lid closed too", on: page.now.awake == .always, why: page.now.awakeIsSetUp ? nil : "It needs its helper rule first")]
        }, set: { i in
            // Always is the switch of today's menu; the other two are what is left without it.
            if i == 2 { awake.turnOn() } else {
                if awake.isOn { awake.turnOff() }
                MochiSettings.awakeWhileWorking = i == 1
            }
        }))
        mode.why = notHere
        var screen = toggle("screen", "Keep the display on", "Uses more battery.", "display sleep screen", get: { MochiSettings.awakeDisplay }, set: { MochiSettings.awakeDisplay = $0 })
        screen.why = { notHere() ?? (page.now.awake == .never ? "Only while the Mac is kept awake" : nil) }
        var rule = E(id: "rule", name: "Helper rule", help: { "macOS doesn’t let \(AppName.shown) change its sleep yet. The readme says how to allow it, once." }, words: "pmset sudo setup",
                     kind: .fact({ "Missing" }))
        rule.shows = { !page.now.awakeIsSetUp }
        var heat = toggle("heat", "Let it sleep when it gets hot", {
            switch page.now.heat {
            case .normal: "Always on. \(AppName.shown) stops keeping the Mac awake if it overheats."
            case .warm: "Always on. The Mac is warm now; if it gets hot, it may sleep again."
            case .cutOff: "The Mac got too hot, so it may sleep again. Choose Always again when it has cooled."
            }
        }(), "heat temperature hot warm thermal", get: { true }, set: { _ in })
        heat.why = { "Always on" }
        return [.init(rows: [mode, screen, rule]), .init(title: page.now.working.isEmpty ? "" : "Working now", rows: [E(id: "held", name: "Working now", help: { "" }, kind: .held)]), .init(rows: [heat])]
    }

    // MARK: Performance

    private static func performance(_ page: SettingsSheet) -> [SettingsPart] {
        func bytes(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .memory) }
        var draw = E(id: "render", name: "Drawing", help: { "Metal is faster. The other uses less memory. In use now: \(SwiftTermCore.useMetal ? "Metal" : "Core Graphics")." }, words: "gpu metal coregraphics renderer rendering",
                     kind: .pick({ [.init(title: "Metal", on: MochiSettings.preferMetal), .init(title: "Core Graphics", on: !MochiSettings.preferMetal)] }, set: { MochiSettings.preferMetal = $0 == 0 }))
        draw.why = { MochiSettings.metalDisabledByEnvironment ? "MOCHI_NO_METAL is set" : nil }
        return [
            .init(rows: [E(id: "perf", name: "Memory and processor", help: { "" }, words: "memory cpu ram speed usage", kind: .usage)]),
            .init(rows: [
                toggle("low", "Do less for sessions out of sight", "They run at a lower priority. The one you look at and one that needs you never do.", "background priority battery power cpu speed",
                       get: { MochiSettings.backgroundPriority }, set: { MochiSettings.backgroundPriority = $0 }),
                toggle("gov", "Give memory back when the Mac runs short", "\(AppName.shown) empties its own caches and shortens hidden sessions’ history. Claude is never touched.", "memory governor pressure ram",
                       get: { MochiSettings.memoryGovernor }, set: { MochiSettings.memoryGovernor = $0 }),
                draw,
            ]),
            .init(rows: [
                toggle("usage", "Keep usage up to date", "About once an hour \(AppName.shown) asks Claude Code what is used of each account. No message is sent and nothing is spent.", "limit percent five hours week account refresh poll unknown",
                       get: { MochiSettings.keepUsageFresh }, set: { MochiSettings.keepUsageFresh = $0 }),
            ]),
            .init(rows: [
                E(id: "kept", name: "Lines kept for open sessions", help: {
                    "Up to \(bytes(page.now.bytesPerSession)) each when full, at \(number(MochiSettings.scrollbackLines)) lines. Change it under Sessions."
                }, words: "scrollback memory open sessions",
                  kind: .fact({ let n = page.now.open; return n == 0 ? "No session is open" : "\(n) open, \(bytes(page.now.bytesPerSession * n)) at most" })),
            ]),
        ]
    }

    // MARK: Advanced

    private static func advanced(_ page: SettingsSheet) -> [SettingsPart] {
        var report = E(id: "report", name: "Report a problem", help: { "Opens a form on GitHub. You see first what is already in it." }, words: "bug issue feedback help github", kind: .fact({ "" }, button: {
            ("Report…", { ReportProblem.ask(from: $0) })
        }))
        report.shows = { ReportProblem.isPossible }
        return [
            .init(rows: [
                E(id: "disk", name: "Full Disk Access", help: {
                    page.now.fullDisk ? "Lets Claude work in Desktop, Documents and Downloads." : "Without it Claude fails in Desktop, Documents and Downloads, and wrongly blames a file limit."
                }, words: "permission folder access privacy security fda", kind: .fact({ page.now.fullDisk ? "Granted" : "Missing" }, button: {
                    ("Open", { _ in if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(u) } })
                })),
                E(id: "mic", name: "Microphone", help: { "For Claude Code’s voice input. macOS asks for \(AppName.shown), since Claude runs in it." }, words: "voice permission dictation",
                  kind: .fact({ page.now.microphone }, button: {
                      (page.now.asksMicrophone ? "Allow" : "Open", { _ in Microphone.requestOrOpen { Microphone.look { page.refresh() } } })
                  })),
            ]),
            .init(rows: [
                E(id: "logs", name: "Log", help: { "In macOS’s own log. Search for “\(AppName.shown)” in Console." }, words: "debug console logs", kind: .fact({ "" }, button: {
                    ("Open Console", { _ in NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Console.app")) })
                })),
                E(id: "crash", name: "Crash reports", help: { "Written by macOS, kept on this Mac." }, words: "crash diagnostic", kind: .fact({ "" }, button: {
                    ("Show in Finder", { _ in NSWorkspace.shared.open(Paths.home.appendingPathComponent("Library/Logs/DiagnosticReports")) })
                })),
                E(id: "data", name: "\(AppName.shown)’s own files", help: { "Its open sessions and what it remembers." }, words: "data folder support tabs cache", kind: .fact({ "" }, button: {
                    ("Show in Finder", { _ in NSWorkspace.shared.open(Paths.support) })
                })),
                E(id: "forget", name: "What Activity remembers", help: { "Counts from Claude’s own files, and each session’s title or the start of its first message until Claude deletes that session. It stays on this Mac." },
                  words: "privacy history activity prompts clear delete forget", kind: .fact({ "" }, button: {
                    ("Forget it…", { v in
                        Ask.show(Question(title: "Forget all activity?", message: "Every count and every name goes, and Activity starts again from now. Your sessions and Claude’s files stay.", yes: "Forget it", no: "Keep it"), from: v) { _ in
                            ActivityIndex.shared.forget { ok in ok ? Toasts.show(Toast("Activity forgotten", "It counts from now on.", lead: .icon("check"))) : Toasts.failed("Nothing was forgotten", "Activity couldn’t be opened. Try again in a moment.") }
                        }
                    })
                })),
            ]),
            .init(title: "For a bug report", rows: [
                report,
                E(id: "version", name: "Version", help: { Story.thisCopy }, words: "version build number about", kind: .fact({ "" }, button: {
                    ("What’s new", { [weak page] _ in page?.show(.story) })
                })),
                E(id: "probes", name: "What was tried for disk access", help: { "Five places only Full Disk Access opens." }, words: "probe tcc", kind: .text({ page.now.probes })),
                E(id: "sign", name: "Signature", help: { SettingsSignature.path }, words: "codesign signing certificate team", kind: .text({ SettingsSignature.text ?? "Reading the signature…" })),
            ]),
            .init(rows: [
                E(id: "reset", name: "Reset every setting", help: { "Accounts, sessions and Claude’s files stay as they are." }, words: "defaults reset start over", kind: .fact({ "" }, button: {
                    ("Reset…", { page.askReset(from: $0) })
                })),
            ]),
        ]
    }

    // MARK: What's new

    private static func story(_ page: SettingsSheet) -> [SettingsPart] {
        let all = Story.versions
        return [
            .init(rows: [E(id: "numbers", name: "In numbers", help: { "" }, kind: .numbers)]),
            .init(rows: all.map { v in E(id: v.id, name: [v.number, v.name].compactMap { $0 }.joined(separator: ", "), help: { "" }, kind: .version(v)) }),
            .init(rows: [
                E(id: "copy", name: "This copy", help: { Story.thisCopy + ". Not made or endorsed by Anthropic." }, words: "about version changelog change log release notes what's new history update updates story", kind: .fact({ "" }, button: {
                    ("Copy", { v in
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Story.thisCopy, forType: .string)
                        (v as? MButton)?.confirm()
                    })
                })),
            ]),
        ]
    }

    static func number(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}

// MARK: - Web links, typefaces, signature

@MainActor
enum SettingsLinks {
    /// The default browser's name; LaunchServices can take a tenth of a second, so it is asked once, off the main thread.
    private static var browser: String??
    private static let known = ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.edgemac"]
    private static var apps: [String] = []

    static func options() -> [SettingsEntry.Option] {
        let chosen = MochiSettings.linkOpenerAppPath
        var o = [SettingsEntry.Option(title: "Default browser" + ((browser ?? nil).map { ", \($0)" } ?? ""), on: chosen == nil)]
        o += list(chosen).map { .init(title: name($0), on: $0 == chosen) }
        o.append(.init(title: "Another app…"))
        return o
    }
    private static func list(_ chosen: String?) -> [String] { chosen.map { c in apps.contains(c) ? apps : apps + [c] } ?? apps }

    static func choose(_ i: Int, _ page: SettingsSheet) {
        let l = list(MochiSettings.linkOpenerAppPath)
        if i == 0 { MochiSettings.linkOpenerAppPath = nil } else if l.indices.contains(i - 1) { MochiSettings.linkOpenerAppPath = l[i - 1] } else { ask(page) }
    }

    static func load(_ done: @escaping @MainActor () -> Void) {
        guard browser == nil else { return }
        browser = .some(nil)
        let ids = known
        DispatchQueue.global(qos: .userInitiated).async {
            let main = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!).map { name($0.path) }
            let found = ids.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path }
            DispatchQueue.main.async { MainActor.assumeIsolated { browser = .some(main); apps = found; done() } }
        }
    }
    nonisolated private static func name(_ path: String) -> String { FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "").replacingOccurrences(of: " Browser", with: "") }

    private static func ask(_ page: SettingsSheet) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the app that opens web links from \(AppName.shown)."
        let done: (NSApplication.ModalResponse) -> Void = { [weak page] r in
            if r == .OK, let url = panel.url { MochiSettings.linkOpenerAppPath = url.path }
            page?.refresh()
        }
        if let w = page.viewController.view.window { panel.beginSheetModal(for: w, completionHandler: done) } else { done(panel.runModal()) }
    }

    static func openNotifications() {
        let id = Bundle.main.bundleIdentifier ?? ""
        for s in ["x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)", "x-apple.systempreferences:com.apple.preference.notifications"] {
            if let u = URL(string: s), NSWorkspace.shared.open(u) { return }
        }
    }
}

/// The fixed-width typefaces on this Mac that can write a prompt. Looking through all of them takes a moment, so it is done
/// once, off the main thread, when Settings first opens; until then only the chosen one is known.
@MainActor
enum SettingsFonts {
    private static var found: [String]?
    static var families: [String] {
        let now = MochiSettings.terminalFontFamily.map { [$0] } ?? []
        return found ?? now
    }
    static func load(_ done: @escaping @MainActor () -> Void) {
        guard found == nil else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let all = (CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []).filter { name in
                guard !name.hasPrefix("."), name != "SF Mono" else { return false }
                let f = CTFontCreateWithName(name as CFString, 13, nil)
                let sample = Array("iMW09{}~$".utf16)
                var glyphs = [CGGlyph](repeating: 0, count: sample.count), wide = [CGSize](repeating: .zero, count: sample.count)
                guard CTFontCopyFamilyName(f) as String == name, CTFontGetGlyphsForCharacters(f, sample, &glyphs, sample.count) else { return false }
                CTFontGetAdvancesForGlyphs(f, .horizontal, glyphs, &wide, sample.count)
                return wide[0].width > 0 && wide.allSatisfy { abs($0.width - wide[0].width) < 0.01 }
            }.sorted()
            DispatchQueue.main.async { MainActor.assumeIsolated { found = all; done() } }
        }
    }
    static func options() -> [SettingsEntry.Option] {
        let now = MochiSettings.terminalFontFamily.flatMap { families.contains($0) ? $0 : nil }
        return [.init(title: "SF Mono", on: now == nil)] + families.map { .init(title: $0, on: $0 == now) }
    }
}

/// `codesign`'s words about this copy: they never change while it runs, so they are read once.
@MainActor
enum SettingsSignature {
    private(set) static var text: String?
    private static var reading = false
    private static var bundle: String { Bundle.main.bundleIdentifier != nil ? Bundle.main.bundlePath : Bundle.main.executablePath ?? CommandLine.arguments[0] }
    static var path: String { ClaudeConfig.tilde(bundle) }

    static func read(_ done: @escaping @MainActor () -> Void) {
        guard text == nil, !reading else { return }
        reading = true
        let path = bundle
        DispatchQueue.global(qos: .utility).async {
            let info = Power.run("/usr/bin/codesign", ["-dvvv", path]).output, need = Power.run("/usr/bin/codesign", ["-d", "-r-", path]).output
            var lines = info.split(separator: "\n").map(String.init).filter { l in
                ["Identifier=", "Authority=", "TeamIdentifier=", "Signature=", "Timestamp=", "Format="].contains { l.hasPrefix($0) }
            }
            if info.contains("not signed") { lines = ["Not signed"] }
            if let r = need.split(separator: "\n").first(where: { $0.hasPrefix("designated =>") }) {
                lines.append("Designated requirement: " + r.dropFirst("designated =>".count).trimmingCharacters(in: .whitespaces))
            }
            let all = lines.isEmpty ? info.trimmingCharacters(in: .whitespacesAndNewlines) : lines.joined(separator: "\n")
            DispatchQueue.main.async { MainActor.assumeIsolated { text = all; done() } }
        }
    }
}

// MARK: - Keys

/// The Shortcuts page. Names and keys come from the one list of commands; only what belongs together on one line, and what
/// it is called there, is said here. `missing` finds a new key that nobody gave a place.
@MainActor
enum SettingsKeys {
    typealias Line = (name: String?, ids: [Commands.ID])
    static let groups: [(title: String, lines: [Line])] = [
        ("Getting around", [("Go to anything", [.palette]), (nil, [.nextWaiting]), ("Session 1 to 9 in the sidebar", Commands.ID.jumps), ("Next and previous session", [.nextSession, .previousSession]), (nil, [.back]), (nil, [.activity]), (nil, [.settings])]),
        ("Sessions", [(nil, [.newSession]), (nil, [.newProject]), (nil, [.newShell]), (nil, [.rename]), ("Close", [.close]), (nil, [.reopen])]),
        ("Panes", [(nil, [.splitRight]), (nil, [.splitDown]), ("Next and previous pane", [.nextPane, .previousPane]), (nil, [.equalize]), (nil, [.closePane]), ("Close window", [.closeWindow])]),
        ("Sidebar and side panel", [("Show or hide the sidebar", [.sidebar]), ("Projects or Inbox", [.sidebarStyle]), ("Show or hide the side panel", [.panel]),
                                    ("Its pages, first to sixth", Commands.pages.map(\.command)), ("To the sidebar, panel, terminal", [.focusSidebar, .focusPanel, .focusTerminal])]),
        ("In the terminal", [("Find", [.find]), ("Find next and previous", [.findNext, .findPrevious]), (nil, [.clear]), ("Larger and smaller text", [.bigger, .smaller]), ("Text at its usual size", [.actualSize])]),
    ]
    /// The same in every Mac app, so not listed.
    static let everywhere: Set<Commands.ID> = [.hide, .hideOthers, .quit, .undo, .redo, .cut, .copy, .paste, .selectAll, .fullScreen, .minimize]

    static func name(_ l: Line) -> String { l.name ?? Commands[l.ids[0]].name }
    /// "⌥⌘↓↑" for two that share their first keys, "⌘1 to 9" for a run of numbers.
    static func keys(_ l: Line) -> String {
        let k = l.ids.compactMap { Commands.key($0) }
        guard let first = k.first, k.count > 1 else { return (k.first ?? "").replacingOccurrences(of: "-", with: "−") }
        let signs = String(first.dropLast()), ends = k.map { String($0.suffix(1)) }
        guard k.allSatisfy({ $0.dropLast() == signs }) else { return k.joined(separator: " ") }
        if ends.count > 3, Int(ends[0]) != nil { return "\(signs)\(ends[0])–\(ends.last!)" }
        return signs + ends.joined().replacingOccurrences(of: "-", with: "−")
    }
    static var missing: [Commands.ID] {
        let shown = Set(groups.flatMap { $0.lines.flatMap(\.ids) })
        return Commands.all.filter { $0.key != nil && $0.context == .window && !shown.contains($0.id) && !everywhere.contains($0.id) }.map(\.id)
    }
    static var words: String { groups.flatMap { $0.lines.map(name) }.joined(separator: " ").lowercased() }
}
