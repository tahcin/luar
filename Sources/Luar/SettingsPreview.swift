#if DEBUG
import AppKit

/// The Settings sheet off every screen, over a picture of a window, with the prototype's own accounts and sessions so that
/// the two can be laid side by side. Nothing of the person's is read or written: run it from a copy of the binary.
///
///     MOCHI_LOOK=akari <copy> --component-png settings <file.png> --page general|appearance|… [--light] [--size 1384x796] [--back <window.png>] [--busy]
///         [--search <words>] [--open <words>]     what the search finds; the first of it opened
///         [--unfold <version>] [--scroll <points>] [--accounts 7] [--set theme=dark,backdrop=moss,own=1,size=large,…]
///     … --component-png settings <folder> --check  the list against today's page, every row in place, search, keys, clocks
///     MOCHI_PTYD=0 MOCHI_SUPPORT_DIR=<scratch> … --component-png settings live --debug-control     in the app's own window with a real shell
@MainActor enum SettingsPreview {
    static func run(to path: String, _ args: [String]) {
        guard Look.akari else { print("This shows the new look: run it with MOCHI_LOOK=akari."); exit(2) }
        // It clears settings: never the app's own, nor those of a debug build someone uses.
        guard Bundle.main.bundleIdentifier == nil, ProcessInfo.processInfo.processName != "Mochi" else { print("Run it from a copy of the binary under another name."); exit(2) }
        func value(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        MOverlayPaint.forceDraw = false
        Calm.pretend = .reduced
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let dark = !args.contains("--light")
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix("settings.") || k.hasPrefix("akari.") { UserDefaults.standard.removeObject(forKey: k) }
        MochiSettings.skipPermissions = false
        MochiSettings.theme = dark ? .dark : .light
        for pair in (value("--set") ?? "").split(separator: ",") {
            let p = pair.split(separator: "=").map(String.init)
            guard p.count == 2 else { continue }
            switch p[0] {
            case "theme": MochiSettings.theme = .init(rawValue: p[1]) ?? .system
            case "backdrop": MochiSettings.backdrop = p[1]
            case "you": You.name = p[1]
            case "own": OwnColour.on = p[1] == "1"
            case "size": MochiSettings.uiTextSize = .init(rawValue: p[1]) ?? .standard
            case "unread": UserDefaults.standard.set(p[1] == "1", forKey: "story.unread")
            case "sound": MochiSettings.notifySound = p[1] == "1"
            case "wait": MochiSettings.notifyWaiting = p[1] == "1"
            case "done": MochiSettings.notifyFinished = p[1] == "1"
            default: break
            }
        }
        if path == "live" { SettingsChecks.live() }
        SettingsSheet.sample = facts(busy: args.contains("--busy"), accounts: value("--accounts").flatMap { Int($0) }, set: value("--set") ?? "")
        AccountFiles.sample = files
        SettingsUsage.sample = ("214 MB", "0.3%")
        if args.contains("--check") { SettingsChecks.run(path); return }

        let wh = (value("--size") ?? "1384x796").split(separator: "x").compactMap { Double($0) }
        let stage = OverlaySheet.Stage(size: NSSize(width: wh[0], height: wh[1]), dark: dark, back: value("--back"))
        let sheet = open(on: stage, SettingsTab(section: value("--page") ?? "general") ?? .general)
        stage.wait(0.6)
        if let q = value("--search") { sheet.type(q) }
        if let q = value("--open") { sheet.type(q); sheet.takeFirst() }
        if let v = value("--unfold") { sheet.show(.story, row: "version " + v) }
        if let y = value("--scroll").flatMap({ Double($0) }) { sheet.scroll(to: y) }
        stage.wait(0.4)
        withExtendedLifetime(sheet) { stage.capture(path) }
        exit(0)
    }

    static func open(on stage: OverlaySheet.Stage, _ tab: SettingsTab) -> SettingsSheet {
        let sheet = SettingsSheet(env: MainPageEnvironment(store: Store(deferred: true), sessions: nil), tab: tab)
        let box = SheetBox(content: sheet.viewController.view) { [weak sheet] most in sheet?.sheetHeight(most) ?? most }
        MSheet.present(box, in: stage.window, width: sheet.sheetWidth, title: nil, name: "Settings", place: sheet.sheetPlace) { [weak sheet] in sheet?.setVisible(false) }
        sheet.setVisible(true)
        return sheet
    }

    // MARK: The prototype's day

    static func facts(busy: Bool, accounts: Int?, set: String) -> SettingsFacts {
        var f = SettingsFacts()
        let all: [SideAccount] = [
            .init(id: "work", name: "Work", crest: "whirl", used: 0.38, words: "Lasts until its reset"),
            .init(id: "personal", name: "Personal", crest: "plum", used: 0, standing: .loggedOut, words: "Logged out"),
            .init(id: "studio", name: "Studio", crest: "ginkgo", used: 0.76, standing: .early, words: "Runs out 18 minutes before its reset"),
            .init(id: "spare", name: "Spare", crest: "moon", used: 1, standing: .out, words: "Out of usage until 9:30 pm"),
            .init(id: "client", name: "Client", crest: "pine", used: 0.2), .init(id: "nightly", name: "Nightly jobs", crest: "feathers", used: 0.1),
            .init(id: "research", name: "Research and writing", crest: "fan", used: 0.3),
        ]
        f.accounts = Array(all.prefix(accounts ?? (busy ? 7 : 4)))
        f.defaultAccount = set.contains("default=none") ? nil : "work"
        f.startsOn = "work"
        f.startRule = set.contains("rule=last") ? .last : .most
        f.opensAtLogin = !set.contains("login=0")
        f.sideIsInbox = true
        f.awake = set.contains("awake=never") ? .never : set.contains("awake=always") ? .always : .working
        f.isAwake = true
        f.heat = set.contains("heat=warm") ? .warm : set.contains("heat=cut") ? .cutOff : .normal
        f.awakeIsSetUp = !set.contains("rule=0")
        func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }
        f.working = [.init(id: id(1), title: "Queue uploads while offline", project: "Harbor", age: "2m"),
                     .init(id: id(2), title: "Move every invoice to the 2027 tax rules without touching old ones", project: "Ledger", age: "6m")]
        if busy { f.working += [.init(id: id(3), title: "Send every reminder exactly once, even when two workers wake up together", project: "Harbor", age: "21m"), .init(id: id(4), title: "a", project: "b", age: "1m"), .init(id: id(5), title: "a", project: "b", age: "1m")] }
        if set.contains("work=0") { f.working = [] }
        f.states = [.working, .needs, .working, .done, .seen, .stopped]
        f.asking = .init(title: "Harbor needs you", line: "Wants to run the browser tests", drawing: "p-map")
        f.finished = .init(title: "Export statements as CSV", line: "Edited 4 files, all tests pass", drawing: "p-receipt")
        f.low = .init(title: "Studio", line: "Runs out 18 minutes before its reset", account: all[2])
        f.open = busy ? 14 : 8
        f.probes = "readable ~/Library/Application Support/com.apple.TCC/TCC.db\nreadable ~/Library/Safari\nreadable ~/Library/Mail"
        f.microphone = "Not asked yet"
        f.asksMicrophone = true
        f.isSample = !set.contains("copy=1")
        return f
    }

    static func files(_ id: String) -> AccountFiles.Reading {
        let dir = "~/.claude-\(id)"
        func many(_ n: Int, _ name: (Int) -> ClaudeConfigItem) -> [ClaudeConfigItem] { (0..<n).map(name) }
        let skills = ["review", "release-notes", "sql-explain", "screenshots", "field-report", "invoice-rules", "changelog", "tide-tables", "berth-codes", "postbox", "kiln-log", "style-guide"]
        var r = ClaudeConfigReport()
        r.projectCount = 5
        r.readAt = Calendar.current.date(bySettingHour: 14, minute: 55, second: 0, of: Date()) ?? Date()
        r.groups = [
            .init(id: "accounts", title: "", items: [.init(title: id, detail: "\(dir)  ·  you@example.com\nskills → ~/.claude/skills", path: "\(dir)/.claude.json")]),
            .init(id: "skills", title: "", items: many(9) { .init(title: skills[$0], detail: "What it is for, in the words of its own SKILL.md", tags: [$0 % 3 == 2 ? "plugin studio" : "user"], path: "/tmp/\(skills[$0])/SKILL.md", count: 20 - $0) }),
            .init(id: "mcp", title: "", items: many(4) { .init(title: ["postgres", "playwright", "figma", "sentry"][$0], detail: "npx -y @example/server", tags: ["global", "stdio"], path: "/tmp/mcp.json") }),
            .init(id: "hooks", title: "", items: many(6) { .init(title: ["PreToolUse · Bash", "PostToolUse · Edit", "Stop", "Notification", "SessionStart", "PreCompact"][$0], detail: "~/.claude/hooks/check.sh", tags: ["user"], path: "/tmp/settings.json") }),
            .init(id: "defaults", title: "", items: [.init(title: "Default model", detail: "opus", path: "/tmp/settings.json"), .init(title: "Status line", detail: "~/.claude/statusline.sh", path: "/tmp/settings.json")]),
            .init(id: "permissions", title: "", items: [.init(title: "allow (14) · user", detail: "Bash(npm run test:*)", path: "/tmp/settings.json"), .init(title: "deny (2) · user", detail: "Read(.env)", tags: ["deny"], path: "/tmp/settings.json")]),
            .init(id: "claudemd", title: "", items: [.init(title: "~/Code/harbor/CLAUDE.md", detail: "harbor", path: "/tmp/harbor/CLAUDE.md")]),
            .init(id: "plugins", title: "", items: [.init(title: "studio@example", detail: "Skills for the studio", tags: ["enabled", "v2.1"], path: "/tmp/plugin.json", count: 12)]),
        ]
        var out = AccountFiles.Reading(report: r)
        out.memory = ("\(dir)/CLAUDE.md", ["work": 142, "personal": 58, "studio": 96][id] ?? 12)
        out.settings = ("\(dir)/settings.json", Date().addingTimeInterval(-3 * 86_400 - 60))
        out.opening = ["work": ["# How we work", "Use plain words.", "Run the tests before", "you say done."], "studio": ["# Studio", "Metric units only.", "Never touch the", "masters folder."]][id] ?? ["# House rules", "Short answers.", "Ask before you", "delete anything."]
        return out
    }
}
#endif
