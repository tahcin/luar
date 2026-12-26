import AppKit
import SwiftTerm

// The ⌘K launcher's demo data, screenshots and self-tests (from Launcher.swift).

// MARK: - Demo data and preview

@MainActor
final class DemoLauncherData: LauncherData {
    static let base = Paths.home.appendingPathComponent("Desktop/Projects").path
    let accounts: [Account] = [
        Account(index: 1, name: "nora", dir: URL(fileURLWithPath: "/tmp/mochi-demo/nora"), isPrimary: true),
        Account(index: 2, name: "claude", dir: URL(fileURLWithPath: "/tmp/mochi-demo/claude"), isPrimary: false),
    ]
    private var last: [String: String] = [:]
    let t1 = UUID(), t4 = UUID()
    /// Deliver recent sessions asynchronously (as the real scan does) instead of from the cache.
    var asyncRecents = false

    init() { last[Self.base + "/lagoon"] = accounts[1].id }

    func fiveHour(_ account: Account) -> Limit? {
        let nora = account.name == "nora"
        return Limit(id: "five_hour", label: "5-hour", percent: nora ? 62 : 11,
                     resetsAt: Date().addingTimeInterval(nora ? 2 * 3600 + 10 * 60 + 30 : 4 * 3600 + 40 * 60 + 30))
    }

    var projects: [String] {
        ["workshops", "roadside", "claudes", "lagoon", "podcast_archive"].map { Self.base + "/" + $0 }
    }

    var liveSessions: [LauncherSession] {
        let nora = accounts[0], claude = accounts[1]
        return [
            LauncherSession(id: t1, name: "Spring talk deck", cwd: Self.base + "/workshops", account: nora, status: .working, isShell: false, startedAt: Date(timeIntervalSinceNow: -12 * 60)),
            LauncherSession(id: UUID(), name: "Garden opening video", cwd: Self.base + "/workshops", account: claude, status: .waiting, isShell: false, startedAt: Date(timeIntervalSinceNow: -47 * 60)),
            LauncherSession(id: UUID(), name: "Wheel physics drift", cwd: Self.base + "/roadside", account: nora, status: .working, isShell: false, startedAt: Date(timeIntervalSinceNow: -125 * 60)),
            LauncherSession(id: t4, name: "Mochi stable signing", cwd: Self.base + "/claudes", account: claude, status: .idle, isShell: false, startedAt: Date(timeIntervalSinceNow: -3 * 60)),
        ]
    }

    func lastAccount(for folder: String) -> String? { last[folder] }
    func setLastAccount(_ accountId: String, for folder: String) { last[folder] = accountId }

    private func past(_ folder: String) -> [PastSession] {
        let nora = accounts[0], claude = accounts[1]
        func s(_ id: String, _ a: Account, _ hoursAgo: Double, _ title: String?, _ prompt: String, live: Bool = false) -> PastSession {
            PastSession(sessionId: id, account: a, path: "/tmp/\(id).jsonl", cwd: folder,
                        modified: Date().addingTimeInterval(-hoursAgo * 3600), startedAt: nil, sizeBytes: 0,
                        firstPrompt: prompt, title: title, lastPrompt: nil, isLive: live)
        }
        return [
            s("live-1", claude, 0.1, "Mochi stable signing", "Sign the app with a self-signed Mochi Local certificate so FDA survives rebuilds", live: true),
            s("a2", nora, 3, "Terminal window M1", "Build the M1 window: sidebar with tabs, header bar, one terminal card"),
            s("a3", claude, 7, "SessionStore live join", "Join Mochi ptys with sessions/<pid>.json by pid and watch the folder"),
            s("a4", nora, 26, nil, "why does the menu bar icon flicker when usage refreshes?"),
            s("a5", nora, 50, "Usage backoff on 429", "The usage endpoint keeps returning 429, add backoff per account"),
            s("a6", claude, 75, "Keep-awake lid closed", "Make keep-awake work with the lid closed on battery"),
            s("a7", nora, 24 * 6, nil, "Add a laptop mascot that sleeps when no session is busy"),
            s("a8", claude, 24 * 12, "Token scan cache", "Cache the token scan by path, size and mtime"),
            s("a9", nora, 24 * 20, nil, "rename the app from Claudes to Mochi everywhere"),
        ]
    }

    func pastSessions(forProject folder: String, completion: @escaping ([PastSession]) -> Void) {
        let list = past(folder)
        DispatchQueue.main.async { completion(list) }
    }

    func tabId(forClaudeSession sessionId: String) -> UUID? { sessionId == "live-1" ? t4 : nil }

    /// Recent sessions across projects: a few per demo project, newest first.
    private var recentList: [PastSession] {
        let nora = accounts[0], claude = accounts[1]
        func s(_ id: String, _ p: String, _ a: Account, _ hoursAgo: Double, _ title: String?, _ prompt: String) -> PastSession {
            PastSession(sessionId: id, account: a, path: "/tmp/r-\(id).jsonl", cwd: Self.base + "/" + p,
                        modified: Date().addingTimeInterval(-hoursAgo * 3600), startedAt: nil, sizeBytes: 0,
                        firstPrompt: prompt, title: title, lastPrompt: nil)
        }
        return [
            s("r1", "roadside", nora, 1, "Tyre smoke particles", "Add tyre smoke when the car drifts past 30 degrees"),
            s("r2", "workshops", claude, 5, "Programme notes", "Draft the Programme notes for the garden video"),
            s("r3", "lagoon", claude, 20, "Alarm sound picker", "Let users pick an alarm sound from the bundle"),
            s("r4", "podcast_archive", nora, 30, nil, "transcribe episode 12 and split it into chapters"),
            s("r5", "claudes", nora, 48, "Launcher fuzzy search", "Fuzzy search over projects and recent sessions in the launcher"),
            s("r6", "roadside", claude, 72, "Suspension tuning", "Stiffen the rear suspension a little"),
        ].sorted { $0.modified > $1.modified }
    }

    var cachedRecentSessions: [PastSession] { asyncRecents ? [] : recentList }

    func loadRecentSessions(completion: @escaping ([PastSession]) -> Void) {
        guard asyncRecents else { return }
        let list = recentList
        DispatchQueue.main.async { completion(list) }
    }
}

/// Synthetic data for the timing check: `projects` folders and `past` sessions spread over them.
@MainActor
final class SyntheticLauncherData: LauncherData {
    let accounts: [Account] = (1...3).map { Account(index: $0, name: ["nora", "claude", "work"][$0 - 1],
                                                    dir: URL(fileURLWithPath: "/tmp/mochi-synth/\($0)"), isPrimary: $0 == 1) }
    let projects: [String]
    let recent: [PastSession]
    let liveSessions: [LauncherSession]

    init(projects n: Int, past m: Int) {
        let words = ["alpha", "roadside", "mochi", "signal", "post", "deck", "video", "wheel", "physics", "usage", "token",
                     "cache", "launcher", "sidebar", "agent", "chrome", "notes", "budget", "travel", "podcast"]
        projects = (0..<n).map { i in "/Users/demo/code/\(words[i % words.count])-\(words[(i * 7) % words.count])-\(i)" }
        let now = Date()
        var acc: [Account] = []
        for i in 1...3 { acc.append(Account(index: i, name: "a\(i)", dir: URL(fileURLWithPath: "/tmp/mochi-synth/\(i)"), isPrimary: i == 1)) }
        recent = (0..<m).map { i in
            let prompt = (0..<24).map { words[($0 * 3 + i) % words.count] }.joined(separator: " ")
            return PastSession(sessionId: "s\(i)", account: acc[i % 3], path: "/tmp/synth/s\(i).jsonl", cwd: "/Users/demo/code/\(words[i % words.count])-\(words[(i * 7) % words.count])-\(i % n)",
                               modified: now.addingTimeInterval(-Double(i) * 1800), startedAt: nil, sizeBytes: 0,
                               firstPrompt: prompt, title: i % 3 == 0 ? nil : "\(words[i % words.count]) \(words[(i + 5) % words.count]) fix \(i)",
                               lastPrompt: nil)
        }
        liveSessions = (0..<6).map { i in
            LauncherSession(id: UUID(), name: "Live \(words[i]) session", cwd: "/Users/demo/code/\(words[i])-\(words[(i * 7) % words.count])-\(i)",
                            account: acc[i % 3], status: i % 2 == 0 ? .working : .idle, isShell: false)
        }
    }

    func fiveHour(_ account: Account) -> Limit? { Limit(id: "five_hour", label: "5-hour", percent: Double(account.index * 25), resetsAt: Date().addingTimeInterval(3600)) }
    func pastSessions(forProject folder: String, completion: @escaping ([PastSession]) -> Void) {
        let list = recent.filter { $0.cwd == folder }
        DispatchQueue.main.async { completion(list) }
    }
    func tabId(forClaudeSession sessionId: String) -> UUID? { nil }
    var cachedRecentSessions: [PastSession] { recent }
}

/// A stand-in window behind the launcher for screenshots: sidebar, header and terminal card blocks.
/// The G4/G7 self-test's data: given folders as projects, one account, nothing else.
final class ScratchLauncherData: LauncherData {
    let accounts = [Account(index: 1, name: "nora", dir: URL(fileURLWithPath: "/tmp/mochi-demo/nora"), isPrimary: true)]
    let projects: [String]
    init(projects: [String]) { self.projects = projects }
    func fiveHour(_ account: Account) -> Limit? { nil }
    var liveSessions: [LauncherSession] { [] }
    func pastSessions(forProject folder: String, completion: @escaping ([PastSession]) -> Void) { completion([]) }
    func tabId(forClaudeSession sessionId: String) -> UUID? { nil }
    private var last: [String: String] = [:]
    func lastAccount(for folder: String) -> String? { last[folder] }
    func setLastAccount(_ accountId: String, for folder: String) { last[folder] = accountId }
}

private final class LauncherBackdrop: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        DT.bg.setFill()
        bounds.fill()
        let side = DT.Space.s32 * 9
        DT.sidebar.setFill()
        NSRect(x: 0, y: 0, width: side, height: bounds.height).fill()
        DT.line.setFill()   // design-lint:allow screenshot backdrop (a stand-in window, not the sheet)
        NSRect(x: side, y: 0, width: DT.Space.hairline, height: bounds.height).fill()
        for (i, name) in ["workshops", "Spring talk deck", "Garden opening video", "roadside", "Wheel physics drift", "claudes"].enumerated() {
            let y = DT.Space.s32 * 2 + CGFloat(i) * DT.Size.row
            let project = i % 3 == 0
            MDraw.text(name, in: NSRect(x: project ? DT.Space.s16 : DT.Space.s32, y: y, width: side - DT.Space.s32 * 2, height: DT.Size.row),
                       font: DT.font(.body, project ? .semibold : .regular), color: project ? DT.text : DT.muted)
        }
        let card = NSRect(x: side + DT.Space.s16, y: DT.Size.headerBar + DT.Space.s12, width: bounds.width - side - DT.Space.s32,
                          height: bounds.height - DT.Size.headerBar - DT.Space.s24)
        MDraw.shape(card, radius: DT.Radius.card, fill: DT.termBg, stroke: DT.line)
        let lines = ["✻ Claude Code v2.1.302", "  Opus 5.5 · claude · Claude Team", "  ~/Desktop/Projects/workshops", "",
                     "> Render the Garden opening video at 1080p", "", "⏺ Rendering 42 frames with ffmpeg…"]
        for (i, l) in lines.enumerated() {
            MDraw.text(l, in: NSRect(x: card.minX + DT.Space.s16, y: card.minY + DT.Space.s16 + CGFloat(i) * DT.Space.s24, width: card.width - DT.Space.s32, height: DT.Space.s24),
                       font: DT.font(.mono), color: i == 0 ? DT.accent : DT.muted)
        }
        MDraw.text("Garden opening video", in: NSRect(x: side + DT.Space.s16, y: 0, width: DT.Space.s32 * 12, height: DT.Size.headerBar),
                   font: DT.font(.body, .semibold), color: DT.text)
    }
}

@MainActor
enum LauncherPreview {
    static func render(to path: String, dark: Bool) {
        #if !MOCHI_LEAN
        if Look.akari, !CommandLine.arguments.contains("--today") { PaletteSheet.run(to: path, CommandLine.arguments) }
        #endif
        if CommandLine.arguments.contains("--selftest") { exit(selfTest() ? 0 : 1) }
        let size = NSSize(width: 1280, height: 800)
        let root = NSView(frame: NSRect(origin: .zero, size: size))
        let backdrop = LauncherBackdrop(frame: root.bounds)
        backdrop.autoresizingMask = [.width, .height]
        root.addSubview(backdrop)
        let data = DemoLauncherData()
        if CommandLine.arguments.contains("--login-expired") { AccountLogin.staged[data.accounts[1].id] = .expired }
        let resume = CommandLine.arguments.contains("--resume")
        let view = LauncherOverlay(data: data, project: DemoLauncherData.base + "/lagoon",
                                   resumeProject: resume ? DemoLauncherData.base + "/claudes" : nil)
        view.frame = root.bounds
        view.autoresizingMask = [.width, .height]
        root.addSubview(view)
        if CommandLine.arguments.contains("--cmd") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { view.content.debugSetCommandHeld(true) }
        }
        if CommandLine.arguments.contains("--layers") { renderLayers(root, size: size, dark: dark, to: path) }
        PreviewKit.render(root, size: size, dark: dark, to: path, settle: 0.4)
    }

    /// `--layers`: the on-screen paint path (pop-up surface and scrim as layer properties, MOverlayPaint)
    /// rendered from the layer tree, which cacheDisplay can't see. For checking the shadow and border.
    private static func renderLayers(_ root: NSView, size: NSSize, dark: Bool, to path: String) -> Never {
        MOverlayPaint.forceDraw = false
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        DT.registerFonts()
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = app.appearance
        root.wantsLayer = true
        window.contentView = root
        window.orderFrontRegardless()
        root.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        root.layoutSubtreeIfNeeded()
        root.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let scale: CGFloat = 2
        guard let layer = root.layer, let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                                                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
        ctx.scaleBy(x: scale, y: scale)
        layer.render(in: ctx)
        guard let img = ctx.makeImage() else { exit(1) }
        let ok = (try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
        exit(ok ? 0 : 1)
    }
}

extension LauncherToday {
    /// Screenshots and tests: show the ⌘1…⌘9 caps as if ⌘ were held.
    func debugSetCommandHeld(_ held: Bool) { setCommandHeld(held) }
}

// MARK: - Self-test (`--component-png launcher <path> --selftest`): drives the keyboard model headless
// Compiled out of the shipped build (MOCHI_LEAN, set by build.sh; V15 footprint).
#if MOCHI_LEAN
extension LauncherPreview {
    static func selfTest() -> Bool { print("FAIL the launcher self-test isn't in this build (MOCHI_LEAN): run it from a dev build"); return false }
}
#else

extension LauncherPreview {
    /// The palette starts a session in the project `name` (the button names the account when there are several).
    static func starts(_ p: LauncherPalette, _ name: String) -> Bool {
        p.selectedProject.map { ($0 as NSString).lastPathComponent == name } == true
            && (p.primaryTitle == "Start in \(name)" || p.primaryTitle.hasPrefix("Start on "))
    }

    static func selfTest() -> Bool {
        var ok = true
        func check(_ c: Bool, _ what: String) { print((c ? "ok   " : "FAIL ") + what); ok = ok && c }
        func spin(_ t: Double) {
            let end = Date().addingTimeInterval(t)
            while Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let data = DemoLauncherData()
        let base = DemoLauncherData.base
        let content = LauncherToday(data: data, project: base + "/lagoon")
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1280, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        window.contentView = host
        content.frame = NSRect(x: 320, y: 100, width: LauncherToday.width, height: content.preferredHeight(maxHeight: 700))
        host.addSubview(content)
        content.layoutSubtreeIfNeeded()
        var started: (String, String)?, jumped: UUID?, resumed: (String, String, String)?, cancelled = false, chose = false
        var highlighted: [UUID] = []
        content.onStart = { a, f in started = (a.name, f) }
        content.onJump = { jumped = $0 }
        content.onResume = { a, id, f in resumed = (a.name, id, f) }
        content.onCancel = { cancelled = true }
        content.onChooseFolder = { chose = true }
        content.onHighlightSession = { highlighted.append($0) }
        let p = content.palette
        spin(0.05)   // past-session entries are built off the main thread
        func cmd(_ s: Selector) { content.handle(s) }
        func type(_ q: String) { content.search.stringValue = q; content.search.onChange?(q) }
        func key(_ ch: String) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
                             context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: 0)!
        }

        check(LauncherPreview.starts(p, "lagoon"), "preselected project: \(p.primaryTitle)")
        check(p.accountIdx == 1, "default account = last used (claude)")
        check(p.items.contains { $0 == .header("Recent sessions", count: nil) }, "recent sessions section from cache")
        check(LauncherRecents.isScratch("/tmp") && LauncherRecents.isScratch("/private/tmp/qa-1/x")
              && LauncherRecents.isScratch(NSTemporaryDirectory() + "mochi-test-x") && !LauncherRecents.isScratch("/tmpx")
              && !LauncherRecents.isScratch(Paths.home.path + "/tmp"), "scratch folders hidden from projects and recents")
        cmd(#selector(NSResponder.insertNewline(_:)))
        check(started?.0 == "claude" && started?.1 == base + "/lagoon", "enter starts lagoon on claude")
        cmd(#selector(NSResponder.moveDown(_:)))
        check(LauncherPreview.starts(p, "podcast_archive"), "↓ moves: \(p.primaryTitle)")
        check(p.accountIdx == 1, "no last used → most headroom (claude)")
        cmd(#selector(NSResponder.insertTab(_:)))
        check(p.accountIdx == 0, "⇥ cycles account")
        cmd(#selector(NSResponder.insertBacktab(_:)))
        check(p.accountIdx == 1, "⇧⇥ cycles back")
        check(content.cards.count == 2 && content.cards[1].isChosen && !content.cards[0].isChosen, "chosen card follows the account")
        do {
            let folder = base + "/podcast_archive", claude = p.accounts[1].id
            AccountLogin.staged[claude] = .expired
            defer { AccountLogin.staged = [:]; content.sync() }
            content.sync()
            check(content.cards[1].login == .expired && p.primaryTitle == "Log in on claude" && p.primaryEnabled, "an expired login shows on the card and the button")
            check(p.defaultAccount(for: folder) == 0 && p.defaultAccount(for: base + "/lagoon") == 0, "an expired login is never the automatic choice, last used or not")
            AccountLogin.staged[p.accounts[0].id] = .expired
            check(p.defaultAccount(for: folder) == 0, "every login expired → the first account")
        }
        cmd(#selector(NSResponder.moveToEndOfDocument(_:)))
        check(p.primaryTitle == "Choose folder…", "end → choose folder")
        cmd(#selector(NSResponder.insertNewline(_:)))
        check(chose, "enter on choose folder calls onChooseFolder")
        type("whl")
        check(p.primaryTitle == "Jump to Wheel physics drift", "fuzzy 'whl' → session: \(p.primaryTitle)")
        cmd(#selector(NSResponder.insertNewline(_:)))
        check(jumped != nil, "enter jumps")
        type("road")
        check(LauncherPreview.starts(p, "roadside"), "'road' → project beats session tie: \(p.primaryTitle)")
        type("dsktppcst")
        check(LauncherPreview.starts(p, "podcast_archive"), "path match: \(p.primaryTitle)")
        type("zzzz")
        check(p.primaryTitle == "New project…" && p.emptyState != nil && p.items.count == 2, "no match leaves new project, choose folder + empty state: \(p.primaryTitle)")
        check(p.items.first?.row?.title == "New project “zzzz”…", "the new project row carries the query")
        var newName: String?
        content.onNewProject = { newName = $0 }
        cmd(#selector(NSResponder.insertNewline(_:)))
        check(newName == "zzzz", "enter opens New project with the query as its name")
        type("~/zzzz-nope")
        check(p.newProjectName.isEmpty && p.items.contains { $0.row?.title == "New project…" }, "a typed path is not a project name")

        // Fuzzy search over recent (past) sessions across accounts.
        type("tyre smoke")
        check(p.primaryTitle == "Resume on nora", "past session by title: \(p.primaryTitle)")
        check(p.accountIdx == 0, "past session shows its owning account")
        cmd(#selector(NSResponder.insertTab(_:)))
        check(p.accountIdx == 0, "⇥ can't move a past session to another account")
        cmd(#selector(NSResponder.insertNewline(_:)))
        check(resumed?.0 == "nora" && resumed?.1 == "r1" && resumed?.2 == base + "/roadside", "enter resumes past session on its account in its folder")
        type("alrm")
        check(p.primaryTitle == "Resume on claude", "fuzzy 'alrm' finds 'Alarm sound picker': \(p.primaryTitle)")
        type("chapters")
        check(p.primaryTitle == "Resume on nora", "prompt text matches (tight run): \(p.primaryTitle)")
        type("ceisd")
        check(p.lastScores["r:/tmp/r-r4.jsonl"] == nil, "scattered letters don't match a long prompt")

        // ⌘1–9 picks the Nth result.
        type("")
        resumed = nil; jumped = nil; started = nil
        check(content.handleShortcut(key("2")), "⌘2 handled")
        check(jumped == p.items.compactMap(\.row).dropFirst().first.flatMap { UUID(uuidString: String($0.key.dropFirst(2))) }, "⌘2 jumps to the 2nd result")
        let projIdx = p.items.compactMap(\.row).firstIndex { $0.key.hasPrefix("p:") }! + 1
        check(content.handleShortcut(key("\(projIdx)")), "⌘\(projIdx) handled")
        check(started?.1 == base + "/workshops", "⌘\(projIdx) starts the first project directly: \(started?.1 ?? "nil")")
        content.debugSetCommandHeld(true)
        check(content.list.rowView(at: p.nthRow(1)!)?.shortcut == 1, "holding ⌘ shows ⌘1 on the first result")
        content.debugSetCommandHeld(false)
        check(content.list.rowView(at: p.nthRow(1)!)?.shortcut == nil, "releasing ⌘ hides it")

        // Pre-wake hook (V8).
        highlighted = []
        type("mochi stable")
        check(highlighted.last == data.t4, "highlighting a live session fires onHighlightSession")
        let before = highlighted.count
        content.sync()
        check(highlighted.count == before, "hook fires once per highlight change")

        // ⌘R → resume list.
        type("claudes")
        check(content.handleShortcut(key("r")), "⌘R handled")
        check(content.resume?.folder == base + "/claudes", "⌘R opens resume list for claudes")
        spin(0.1)
        if let r = content.resume {
            check(r.items.first == .header("Past sessions · claudes", count: 9), "resume header with count: \(String(describing: r.items.first))")
            cmd(#selector(NSResponder.insertNewline(_:)))
            check(jumped == data.tabId(forClaudeSession: "live-1"), "enter on live session jumps to its tab")
            cmd(#selector(NSResponder.moveDown(_:)))
            cmd(#selector(NSResponder.insertNewline(_:)))
            check(resumed?.0 == "nora" && resumed?.1 == "a2", "enter resumes on owning account")
            type("lid")
            check(r.primaryTitle == "Resume on claude", "resume list filters: \(r.primaryTitle)")
            cmd(#selector(NSResponder.cancelOperation(_:)))
            check(content.resume != nil && content.search.stringValue.isEmpty, "esc clears the query first")
            cmd(#selector(NSResponder.cancelOperation(_:)))
            check(content.resume == nil && content.search.stringValue == "claudes", "esc goes back to the palette with its query")
        }
        type("")

        // One lit row: the pointer's, or the keyboard's selection, never both (DESIGN.md §3, focus model).
        let list = content.list
        func lit() -> [Int] { (0..<p.items.count).filter { i in list.rowView(at: i).map { $0.isSelected || $0.isHovered } ?? false } }
        func isProject(_ i: Int) -> Bool { p.items[i].row?.key.hasPrefix("p:") == true }
        let projects = (0..<p.items.count).filter { isProject($0) && list.rowView(at: $0) != nil }
        if projects.count >= 3 {
            p.select(projects[0]); content.sync()
            check(lit() == [projects[0]], "the selection is the one lit row: \(lit())")
            list.rowView(at: projects[2])?.isHovered = true
            check(lit() == [projects[2]] && p.selected == projects[0], "the pointer's row is the only lit one, the selection stays: \(lit())")
            content.sync()
            check(lit() == [projects[2]], "a refresh keeps one lit row: \(lit())")
            list.rowView(at: projects[2])?.isHovered = false
            check(lit() == [projects[0]], "the selection lights again when the pointer leaves: \(lit())")
            list.rowView(at: projects[2])?.isHovered = true
            cmd(#selector(NSResponder.moveUp(_:)))
            check(p.selected == projects[1] && lit() == [projects[1]], "↑ moves from the lit row and is the only lit one: \(lit())")
            list.rowView(at: projects[2])?.isHovered = true
            started = nil
            cmd(#selector(NSResponder.insertNewline(_:)))
            check(started == nil && p.selected == projects[2] && lit() == [projects[2]], "↵ on the pointer's project picks it, starts nothing: \(lit())")
            cmd(#selector(NSResponder.insertNewline(_:)))
            check(started?.1 == p.selectedProject, "↵ again starts it")
            list.rowView(at: projects[0])?.isHovered = true
            type("road")
            check(lit() == [p.selected], "typing takes the light back: \(lit())")
            type("")
        } else { check(false, "the palette lists three projects") }
        cmd(#selector(NSResponder.cancelOperation(_:)))
        check(cancelled, "esc cancels")

        // Async recents: the list fills in when the scan lands, keeping the selection.
        let slow = DemoLauncherData()
        slow.asyncRecents = true
        let c2 = LauncherToday(data: slow, project: base + "/lagoon")
        let h0 = c2.preferredHeight(maxHeight: 700)
        check(!c2.palette.items.contains { $0 == .header("Recent sessions", count: nil) }, "no recents before the scan")
        spin(0.05)
        check(c2.palette.items.contains { $0 == .header("Recent sessions", count: nil) }, "recents appear after the scan")
        check(LauncherPreview.starts(c2.palette, "lagoon"), "selection kept when recents arrive")
        check(c2.preferredHeight(maxHeight: 700) == h0, "sheet height doesn't change when recents arrive")

        // Resume-only (sidebar "Resume…"): Esc cancels.
        var cancelled2 = false
        let c3 = LauncherToday(data: data, resumeProject: base + "/claudes")
        c3.onCancel = { cancelled2 = true }
        spin(0.05)
        c3.handle(#selector(NSResponder.cancelOperation(_:)))
        check(cancelled2, "esc in a resume-only list cancels")

        // T3: the project home sheet's model, keys and layout.
        ok = ProjectHome.selfTest(check) && ok
        NewProject.selfTest(check)

        // G4 / G7: on throwaway repositories only, made under the directory this names.
        if let dir = ProcessInfo.processInfo.environment["MOCHI_G47_SCRATCH"], !dir.isEmpty {
            ok = worktreeSelfTest(check, scratch: dir) && ok
            if ProcessInfo.processInfo.environment["MOCHI_G47_ONLY"] == "1" { return ok }
        }
        ok = timings(check) && ok
        ok = prewarm(check) && ok
        return ok
    }

    /// G4 (worktrees) and G7 (issues), headless. Everything happens in a fresh folder under `scratch`: a bare
    /// "origin", a repository cloned from nothing, and a stub `gh` first on PATH that prints a fake issue. The
    /// user's git config is kept out (GIT_CONFIG_GLOBAL=/dev/null).
    static func worktreeSelfTest(_ check: (Bool, String) -> Void, scratch: String) -> Bool {
        var ok = true
        func expect(_ c: Bool, _ what: String) { check(c, "g47: " + what); ok = ok && c }
        func spin(until: () -> Bool, timeout: Double = 10) -> Bool {
            let end = Date().addingTimeInterval(timeout)
            while Date() < end {
                if until() { return true }
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
            }
            return until()
        }
        setenv("GIT_CONFIG_GLOBAL", "/dev/null", 1)
        setenv("GIT_CONFIG_NOSYSTEM", "1", 1)
        for (k, v) in ["GIT_AUTHOR_NAME": "Mochi Test", "GIT_AUTHOR_EMAIL": "test@example.invalid",
                       "GIT_COMMITTER_NAME": "Mochi Test", "GIT_COMMITTER_EMAIL": "test@example.invalid"] { setenv(k, v, 1) }
        let fm = FileManager.default
        let root = GitWorktree.clean(scratch) + "/g47-selftest-\(getpid())"
        try? fm.removeItem(atPath: root)
        try? fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        setenv("MOCHI_WORKTREES_FILE", root + "/worktrees.json", 1)
        GitWorktree.resetForTests()
        @discardableResult func sh(_ cmd: String, in dir: String) -> (Int32, String) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", cmd]
            p.currentDirectoryURL = URL(fileURLWithPath: dir)
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            try? p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        sh("git init -q --bare -b main origin.git && git init -q -b main app", in: root)
        let app = root + "/app"
        sh("mkdir web && echo a > a.txt && echo w > web/w.txt && git add . && git commit -qm init && git remote add origin ../origin.git"
           + " && git push -q -u origin main && git remote set-head origin main && git remote add gh git@github.com:Fake-Owner/fake-repo.git", in: app)
        expect(GitWorktree.readWorktree(containing: app) == nil, "the main work tree isn't a linked worktree")

        // Create: a sibling folder, the branch, the registry; a subfolder carries over.
        var made: Result<GitWorktree.Created, GitWorktree.WorktreeError>?
        GitWorktree.create(from: app + "/web", branch: "mochi/test-one", autoSuffix: false) { made = $0 }
        _ = spin(until: { made != nil }, timeout: 30)
        guard case .success(let one)? = made else { expect(false, "create a worktree (\(String(describing: made)))"); return false }
        expect(one.path == root + "/app-worktrees/mochi-test-one", "worktree path is a sibling of the repo: \(one.path)")
        expect(one.cwd == one.path + "/web", "the session starts in the worktree's copy of the chosen subfolder")
        expect(fm.fileExists(atPath: one.path + "/a.txt"), "worktree checked out")
        expect(!sh("git branch --list mochi/test-one", in: app).1.isEmpty, "branch created")
        expect(GitWorktree.info(forCwd: one.cwd)?.mochi == true, "registered as Mochi's")
        expect(GitWorktree.projectKey(for: one.cwd) == app + "/web", "a worktree session groups under the repo's folder")
        expect(GitWorktree.readWorktree(containing: one.cwd)?.repo == app && GitWorktree.readWorktree(containing: one.cwd)?.branch == "mochi/test-one",
               "a worktree is recognised from its .git file")
        expect(((try? String(contentsOfFile: root + "/worktrees.json", encoding: .utf8)) ?? "").contains("mochi-test-one")
               || spin(until: { ((try? String(contentsOfFile: root + "/worktrees.json", encoding: .utf8)) ?? "").contains("mochi-test-one") }, timeout: 2),
               "registry saved")

        // Names: a taken prefilled name gets a suffix; a taken typed name, or an invalid one, fails.
        made = nil
        GitWorktree.create(from: app, branch: "mochi/test-one", autoSuffix: true) { made = $0 }
        _ = spin(until: { made != nil }, timeout: 30)
        if case .success(let two)? = made { expect(two.branch == "mochi/test-one-2", "prefilled name taken → suffix: \(two.branch)") } else { expect(false, "suffix create") }
        made = nil
        GitWorktree.create(from: app, branch: "mochi/test-one", autoSuffix: false) { made = $0 }
        _ = spin(until: { made != nil }, timeout: 30)
        if case .failure(let e)? = made { expect(e.text.contains("already exists"), "typed name taken → \(e.text)") } else { expect(false, "taken name fails") }
        made = nil
        GitWorktree.create(from: app, branch: "bad..name", autoSuffix: false) { made = $0 }
        _ = spin(until: { made != nil }, timeout: 30)
        if case .failure(let e)? = made { expect(e.text.contains("isn’t a valid branch name"), "invalid name → \(e.text)") } else { expect(false, "invalid name fails") }
        made = nil
        GitWorktree.create(from: root, branch: "mochi/x", autoSuffix: false) { made = $0 }
        _ = spin(until: { made != nil }, timeout: 30)
        if case .failure(let e)? = made { expect(e.text.contains("isn’t in a git repository"), "not a repo → \(e.text)") } else { expect(false, "non-repo fails") }

        worktreeRemovals(root: root, app: app, sh: { sh($0, in: $1) }, spin: { spin(until: $0, timeout: $1) }, expect: expect)

        // Merged: not while it has nothing of its own, nor with an unmerged commit; yes once main has it.
        let info = GitWorktree.info(forCwd: one.path)!
        expect(!GitWorktree.checkMerged(info), "a branch with no commits isn't 'merged'")
        sh("echo b >> a.txt && git commit -qam work", in: one.path)
        expect(!GitWorktree.checkMerged(info), "an unmerged commit isn't merged")
        sh("git merge -q --no-ff -m merge mochi/test-one", in: app)
        expect(GitWorktree.checkMerged(info), "merged into main → merged")
        var mergedList: [WorktreeInfo]?
        GitWorktree.refreshMerged(cwds: [one.cwd], force: true) { mergedList = $0 }
        _ = spin(until: { mergedList != nil }, timeout: 10)
        expect(mergedList?.map(\.path) == [one.path] && GitWorktree.cleanupCandidate(cwd: one.cwd) != nil, "refreshMerged marks it a clean-up candidate")

        // Clean-up asks and removes nothing before the yes; the rest is in `worktreeRemovals`.
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 900, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        GitWorktree.hostWindow = { window }
        var agreed: WorktreeLoss?, removed: GitWorktree.Removal?
        let trashed = TurnChanges.trash
        TurnChanges.trash = { try fm.moveItem(atPath: $0, toPath: root + "/trash-one"); return nil }
        Git.background({ GitWorktree.survey(info) }, then: { if case .can(let l) = $0 { agreed = l } })
        expect(spin(until: { agreed != nil }, timeout: 10) && agreed?.commits == 0 && fm.fileExists(atPath: one.path), "a merged one loses no commit (\(String(describing: agreed)))")
        GitWorktree.removeAgreed(info, agreed ?? WorktreeLoss()) { removed = $0 }
        _ = spin(until: { removed != nil }, timeout: 30)
        TurnChanges.trash = trashed
        expect(removed == .removed(branchStays: false) && !fm.fileExists(atPath: one.path), "confirmed: worktree removed (\(String(describing: removed)))")
        expect(sh("git branch --list mochi/test-one", in: app).1.isEmpty, "confirmed: branch deleted")
        expect(GitWorktree.info(forCwd: one.path) == nil || GitWorktree.info(forCwd: one.path)?.mochi == false, "unregistered")
        expect(GitWorktree.defaultBranch(issue: (42, "Crash when opening: the *settings* page!")) == GitWorktree.prefix + "issue-42-crash-when-opening-the-settings-page"
            && GitWorktree.defaultBranch(issue: (7, "Add greeting flag to")) == GitWorktree.prefix + "issue-7-add-greeting-flag",
               "issue branch name: \(GitWorktree.defaultBranch(issue: (42, "Crash when opening: the *settings* page!")))")
        expect(GitWorktree.defaultBranch().hasPrefix(GitWorktree.prefix) && GitWorktree.defaultBranch().count == GitWorktree.prefix.count + "1021-1432".count, "default branch name")

        // G7 parsing.
        expect(IssueStart.parse("https://github.com/Fake-Owner/fake-repo/issues/7") == IssueRef(owner: "Fake-Owner", repo: "fake-repo", number: 7), "issue link parsed")
        expect(IssueStart.parse("github.com/o/r/issues/12#issuecomment-1")?.number == 12, "issue link without scheme, with fragment")
        expect(IssueStart.parse("https://github.com/o/r/pull/3") == nil && IssueStart.parse("roadside") == nil, "not an issue link")
        expect(IssueStart.githubSlug("git@github.com:Fake-Owner/fake-repo.git") == "fake-owner/fake-repo"
               && IssueStart.githubSlug("https://github.com/a/b/") == "a/b" && IssueStart.githubSlug("ssh://git@github.com/a/b.git") == "a/b"
               && IssueStart.githubSlug("../origin.git") == nil, "remote URLs → owner/repo")
        expect(IssueStart.remotes(of: app + "/web")?.slugs.contains("fake-owner/fake-repo") == true, "a folder's GitHub remote read from .git/config")

        // G7 end to end in the palette, against the stub gh.
        let bin = root + "/bin"
        try? fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
        let json = #"{"title":"Fake crash on launch","body":"Steps:\n1. open\n2. crash","labels":[{"name":"bug"}],"comments":[{"author":{"login":"tester"},"body":"same here"}],"url":"https://github.com/Fake-Owner/fake-repo/issues/7"}"#
        try? "#!/bin/sh\necho \"$@\" >> \"$(dirname \"$0\")/gh.log\"\ncat <<'JSON'\n\(json)\nJSON\n".write(toFile: bin + "/gh", atomically: true, encoding: .utf8)
        chmod(bin + "/gh", 0o755)
        setenv("PATH", bin + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"), 1)
        let other = root + "/elsewhere"
        try? fm.createDirectory(atPath: other, withIntermediateDirectories: true)
        let data = ScratchLauncherData(projects: [other, app])
        let content = LauncherToday(data: data)
        window.contentView?.addSubview(content)
        content.frame = NSRect(x: 0, y: 0, width: LauncherToday.width, height: content.preferredHeight(maxHeight: 560))
        var started: [(String, String)] = []
        var chose = 0
        content.onStart = { a, f in started.append((a.name, f)) }
        content.onChooseFolder = { chose += 1 }
        let p = content.palette
        func type(_ q: String) { content.search.stringValue = q; content.search.onChange?(q) }
        type("https://github.com/Fake-Owner/fake-repo/issues/7")
        expect(p.items.first == .header("GitHub issue", count: nil) && p.primaryEnabled == false, "issue link → issue section, loading")
        expect(spin(until: { p.items.contains { $0.key == "i:" + app } }, timeout: 10), "fetched with gh and matched to the repo's folder: \(p.items.map(\.key))")
        expect(p.primaryTitle == "Start from issue #7" && (p.selectedRow?.title.contains("Fake crash on launch") ?? false), "preview row: \(p.selectedRow?.title ?? "")")
        expect(((try? String(contentsOfFile: bin + "/gh.log", encoding: .utf8)) ?? "").contains("issue view https://github.com/Fake-Owner/fake-repo/issues/7 --json title,body,labels,comments,url"), "gh called read-only with the spec's fields")
        content.handle(#selector(NSResponder.insertNewline(_:)))
        expect(started.last?.1 == app, "enter starts in the matched folder")
        let launch = Launch(kind: .claude(resume: nil), cwd: app, configDir: nil)
        let queued = FirstPrompt.take(for: launch)
        expect(queued?.label == "Issue #7" && queued?.lead == "Work on GitHub issue #7 in Fake-Owner/fake-repo: Fake crash on launch"
               && (queued?.text.hasPrefix("https://github.com/Fake-Owner/fake-repo/issues/7") ?? false)
               && (queued?.text.contains("Labels: bug") ?? false) && (queued?.text.contains("- @tester: same here") ?? false),
               "first prompt queued for the folder: \(queued?.lead ?? "none") / \(queued?.text.prefix(60) ?? "")")
        expect(FirstPrompt.take(for: launch) == nil, "taken once")
        do {
            // An account that needs a login: /login takes the prompt's place, and the prompt waits on the clipboard.
            let real = FirstPrompt.pasteboard, scratch = NSPasteboard(name: NSPasteboard.Name("mochi-selftest-login"))
            FirstPrompt.pasteboard = scratch
            defer { FirstPrompt.pasteboard = real; scratch.releaseGlobally() }
            FirstPrompt.queue("Do the thing", label: "Your prompt", for: app)
            FirstPrompt.queueLogin(for: app)
            let login = FirstPrompt.take(for: launch)
            expect(login?.text == "/login" && login?.toast?.contains("Your prompt") == true && scratch.string(forType: .string) == "Do the thing",
                   "a login session gets /login; its prompt is kept")
        }

        // …in a new worktree (⌘B), with the issue's branch name.
        type("")
        type("https://github.com/Fake-Owner/fake-repo/issues/7")
        _ = spin(until: { p.items.contains { $0.key == "i:" + app } })
        expect(content.handleShortcut(key("b")) && p.worktreeOn, "⌘B turns New worktree on")
        expect(p.branch == "mochi/issue-7-fake-crash-on-launch", "branch prefilled from the issue: \(p.branch)")
        expect(p.primaryTitle == "Start #7 in new worktree", "primary says so: \(p.primaryTitle)")
        let before = started.count
        content.handle(#selector(NSResponder.insertNewline(_:)))
        expect(spin(until: { started.count > before }, timeout: 30), "worktree made, then the session starts")
        let wt = root + "/app-worktrees/mochi-issue-7-fake-crash-on-launch"
        expect(started.last?.1 == wt, "…in the worktree: \(started.last?.1 ?? "none")")
        expect(FirstPrompt.take(for: Launch(kind: .claude(resume: nil), cwd: wt, configDir: nil))?.label == "Issue #7", "prompt queued for the worktree")

        // A repository no recent project holds: the row asks for the folder, and the chosen one starts it.
        type("https://github.com/Fake-Owner/other-repo/issues/9")
        expect(spin(until: { p.items.contains { $0.key == "i:choose" } && p.issueFolders != nil }), "unknown repo → choose its folder")
        let n = started.count
        content.handle(#selector(NSResponder.insertNewline(_:)))
        expect(chose == 1 && started.count == n, "enter asks for the folder")
        p.setWorktree(false)
        content.add(folder: other)
        expect(started.count == n + 1 && started.last?.1 == other, "the chosen folder starts the issue")
        expect(FirstPrompt.take(for: Launch(kind: .claude(resume: nil), cwd: other, configDir: nil)) != nil, "prompt queued there")

        // G4 on a plain project: the toggle shows for projects only, ⌘B, a typed branch, a non-repo folder.
        type("")
        expect(p.selectedProject != nil && p.worktreeOffer != nil, "worktree offered for a project")
        type("elsewhere")
        _ = spin(until: { GitWorktree.isRepo(other) != nil }, timeout: 5)
        p.setWorktree(true)
        expect(!p.worktreeOn && p.worktreeOffer?.available == false, "not offered for a folder outside git")
        type("app")
        p.setWorktree(true)
        expect(p.worktreeOn && p.branch.hasPrefix("mochi/") && p.primaryTitle == "Start in new worktree",
               "on for the repo: \(p.worktreeOn) \(p.branch) \(p.primaryTitle) \(p.selectedProject ?? "-") busy=\(p.busy ?? "-")")
        p.setBranch("feature/typed")
        let m = started.count
        content.handle(#selector(NSResponder.insertNewline(_:)))
        expect(spin(until: { started.count > m }, timeout: 30) && started.last?.1 == root + "/app-worktrees/feature-typed", "typed branch used: \(started.last?.1 ?? "none")")
        p.setWorktree(false)
        expect(!p.worktreeOn && LauncherPreview.starts(p, "app"), "off again")
        content.removeFromSuperview()
        if ProcessInfo.processInfo.environment["MOCHI_G47_KEEP"] != "1" { try? fm.removeItem(atPath: root) }
        return ok
    }

    private static func key(_ ch: String) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
                         context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: 0)!
    }

    /// The pre-warmed shell (PtyHost.Spares, spec 9b.1) on real ptys: a spare waits silently, a Claude
    /// launch adopts it, and the line it evals reaches the point where `claude` would start (stubbed by a
    /// marker) in the launch's folder with its variables; then the cold path for comparison.
    static func prewarm(_ check: (Bool, String) -> Void) -> Bool {
        var ok = true
        func expect(_ c: Bool, _ what: String) { check(c, what); ok = ok && c }
        func spin(until: () -> Bool, timeout: Double) -> Bool {
            let end = Date().addingTimeInterval(timeout)
            while Date() < end {
                if until() { return true }
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002))
            }
            return until()
        }
        func ms(_ a: UInt64, _ b: UInt64) -> Double { Double(b - a) / 1e6 }
        let folder = NSTemporaryDirectory() + "mochi-prewarm-\(getpid())"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let marker = "printf 'MOCHI_%s %s %s\\n' READY \"$PWD\" \"$MOCHI_SESSION_ID\""
        PtyHost.claudeCommandOverride = marker
        defer { PtyHost.claudeCommandOverride = nil }

        var made: [SpareTestCore] = []
        let pool = PtyHost.Spares { launch in let c = SpareTestCore(launch); made.append(c); return c }
        PtyHost.Spares.forceIdle = true
        defer { PtyHost.Spares.forceIdle = false }
        pool.keepWarm(configDir: nil)
        expect(spin(until: { pool.hasReadySpare }, timeout: 15), "a spare login shell is made and waits in read -s")
        guard let spare = made.first else { return false }
        expect(!spare.text.contains("MOCHI_READY"), "the waiting spare has run nothing")
        let launch = Launch(kind: .claude(resume: nil), cwd: folder, configDir: nil, sessionId: "tab-123")
        expect(pool.take(for: Launch(kind: .shell, cwd: folder, configDir: nil)) == nil, "a plain shell launch never takes the spare")
        expect(pool.take(for: Launch(kind: .claude(resume: nil), cwd: folder, configDir: "/tmp/other-account")) == nil, "another account's launch doesn't take it")
        // The other-account miss asked for that account's spare; ask for the primary's again.
        pool.keepWarm(configDir: nil)
        _ = spin(until: { pool.hasReadySpare }, timeout: 15)
        let t0 = BenchProbe.now()
        let readyBefore = pool.hasReadySpare
        guard let core = pool.take(for: launch) as? SpareTestCore else {
            expect(false, "a Claude launch takes the ready spare (ready \(readyBefore), made \(made.count), stats \(pool.stats), line \(PtyHost.activationLine(for: launch) ?? "nil"))")
            return false
        }
        var tReady: UInt64 = 0
        let seen = spin(until: { if core.text.contains("MOCHI_READY") { tReady = BenchProbe.now(); return true }; return false }, timeout: 10)
        expect(seen, "the adopted spare runs the launch")
        let resolved = (folder as NSString).resolvingSymlinksInPath
        expect(core.text.contains("MOCHI_READY \(folder) tab-123") || core.text.contains("MOCHI_READY \(resolved) tab-123"),
               "…in the launch's folder with MOCHI_SESSION_ID (\(core.text.suffix(80).replacingOccurrences(of: "\r\n", with: " ")))")
        expect(!core.text.contains("builtin cd"), "the activation line is never echoed")
        let warm = ms(t0, tReady)
        // Cold, as a new tab does today: fork + zsh -il + dotfiles, then the same marker.
        let t1 = BenchProbe.now()
        let cold = SpareTestCore(launch)
        var tCold: UInt64 = 0
        _ = spin(until: { if cold.text.contains("MOCHI_READY") { tCold = BenchProbe.now(); return true }; return false }, timeout: 15)
        let coldMs = ms(t1, tCold)
        print(String(format: "time  start → where claude starts: pre-warmed %.1f ms (take %.2f ms on main), cold %.1f ms (spawn %.1f ms on main)",
                     warm, core.adoptMs, coldMs, cold.spawnMs))
        expect(warm < coldMs, String(format: "pre-warmed start is faster than cold (%.1f vs %.1f ms)", warm, coldMs))
        expect(spin(until: { pool.hasReadySpare }, timeout: 15), "a fresh spare replaces the used one")
        PtyHost.Spares.enabled = false
        expect(pool.take(for: launch) == nil, "Spares.enabled = false turns it off")
        PtyHost.Spares.enabled = true
        pool.purge()
        expect(!pool.hasReadySpare, "purge ends the spare")
        for c in made + [cold] where c.isRunning { c.terminate() }
        ok = prewarmHistory(check) && ok
        return ok
    }

    /// The activation line never reaches the user's history, and the shell left after Claude records
    /// history normally. Runs on a scratch HOME (its own .zshrc and HISTFILE): never the person's file.
    static func prewarmHistory(_ check: (Bool, String) -> Void) -> Bool {
        var ok = true
        func expect(_ c: Bool, _ what: String) { check(c, what); ok = ok && c }
        func spin(until: () -> Bool, timeout: Double) -> Bool {
            let end = Date().addingTimeInterval(timeout)
            while Date() < end {
                if until() { return true }
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
            }
            return until()
        }
        let home = NSTemporaryDirectory() + "mochi-prewarm-home-\(getpid())"
        let fm = FileManager.default
        try? fm.removeItem(atPath: home)
        try? fm.createDirectory(atPath: home, withIntermediateDirectories: true)
        let hist = home + "/.zsh_history"
        let zshrc = "HISTFILE=$HOME/.zsh_history\nHISTSIZE=1000\nSAVEHIST=1000\nsetopt INC_APPEND_HISTORY SHARE_HISTORY EXTENDED_HISTORY\nPROMPT='mochi-test%# '\n"
        try? zshrc.write(toFile: home + "/.zshrc", atomically: true, encoding: .utf8)
        try? ": 1700000000:0;echo earlier_entry\n".write(toFile: hist, atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(atPath: home) }
        PtyHost.claudeCommandOverride = "printf 'MOCHI_%s\\n' HISTREADY"
        defer { PtyHost.claudeCommandOverride = nil }
        PtyHost.Spares.forceIdle = true
        defer { PtyHost.Spares.forceIdle = false }

        var made: [SpareTestCore] = []
        let pool = PtyHost.Spares { launch in let c = SpareTestCore(launch, home: home); made.append(c); return c }
        pool.keepWarm(configDir: nil)
        expect(spin(until: { pool.hasReadySpare }, timeout: 15), "history: spare ready on a scratch HOME")
        let launch = Launch(kind: .claude(resume: "hist-resume-id"), cwd: home, configDir: nil, sessionId: "tab-hist")
        guard let core = pool.take(for: launch) as? SpareTestCore else { expect(false, "history: spare taken"); return false }
        expect(spin(until: { core.text.contains("MOCHI_HISTREADY") }, timeout: 10), "history: activation line ran")
        expect(spin(until: { core.atPrompt }, timeout: 10), "history: the shell after Claude reaches its prompt")
        core.type("echo mochi_hist_probe\r")
        _ = spin(until: { core.text.components(separatedBy: "mochi_hist_probe").count > 2 }, timeout: 5)
        core.type("exit\r")
        _ = spin(until: { !core.isRunning }, timeout: 5)
        let saved = (try? String(contentsOfFile: hist, encoding: .utf8)) ?? ""
        expect(saved.contains("echo earlier_entry"), "history: existing entries kept")
        expect(!saved.contains("MOCHI_SESSION_ID") && !saved.contains("builtin cd") && !saved.contains("hist-resume-id")
               && !saved.contains("__mochi_line") && !saved.contains("fc -p"),
               "history: the activation line never reaches HISTFILE")
        expect(saved.contains("echo mochi_hist_probe"), "history: the shell left after Claude records history normally")
        pool.purge()
        for c in made where c.isRunning { c.terminate() }
        return ok
    }

    /// Show → first draw, and per-keystroke filter + redraw, with 200 projects and 500 past sessions.
    static func timings(_ check: (Bool, String) -> Void) -> Bool {
        var ok = true
        let frame = 1000.0 / 120   // one frame at 120 Hz, ms
        let data = SyntheticLauncherData(projects: 200, past: 500)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1280, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        window.contentView = host
        window.orderFrontRegardless()
        func ms(_ a: UInt64, _ b: UInt64) -> Double { Double(b - a) / 1e6 }

        var opens: [Double] = []
        var keys: [Double] = []
        var cold = 0.0
        let queries = ["l", "la", "lau", "laun", "launc", "launch", "launche", "launcher", "launche", "launch", "r", "ro", "roa", "road",
                       "roadside", "m", "mo", "moc", "moch", "mochi", "mochi fix", "s1", "s12", "zz", "", "w", "wh", "whe", "whee", "wheel"]
        for run in 0..<6 {
            let t0 = BenchProbe.now()
            let c = LauncherToday(data: data)
            c.frame = NSRect(x: 320, y: 60, width: LauncherToday.width, height: c.preferredHeight(maxHeight: 700))
            host.addSubview(c)
            c.layoutSubtreeIfNeeded()
            host.display()
            let t1 = c.firstDrawAt ?? BenchProbe.now()
            if run > 0 { opens.append(ms(t0, t1)) } else { cold = ms(t0, t1) }   // run 0: cold caches (fonts, symbols, entries)
            if run == 0 {
                // Let the background entry build land, as it would while the user reads the list.
                let end = Date().addingTimeInterval(0.2)
                while Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
            }
            if run == 5 {
                var model = 0.0, views = 0.0, draw = 0.0
                for q in queries {
                    let k0 = BenchProbe.now()
                    c.search.stringValue = q
                    c.page.setQuery(q)
                    let k1 = BenchProbe.now()
                    c.sync()
                    let k2 = BenchProbe.now()
                    host.display()
                    let k3 = BenchProbe.now()
                    model += ms(k0, k1); views += ms(k1, k2); draw += ms(k2, k3)
                    keys.append(ms(k0, k3))
                }
                let n = Double(queries.count)
                // The same with everything on its way to the screen: the layers' own drawing happens in the commit.
                var whole: [Double] = []
                for q in queries {
                    let k0 = BenchProbe.now()
                    c.search.stringValue = q
                    c.page.setQuery(q)
                    c.sync()
                    host.display()
                    CATransaction.flush()
                    whole.append(ms(k0, BenchProbe.now()))
                }
                print(String(format: "time  per key with its commit: avg %.2f ms, p90 %.2f ms, max %.2f ms", whole.reduce(0, +) / Double(whole.count), whole.sorted()[Int(Double(whole.count) * 0.9)], whole.max() ?? 0))
                print(String(format: "time  per key: model %.2f ms, views %.2f ms, draw %.2f ms", model / n, views / n, draw / n))
            }
            c.removeFromSuperview()
        }
        // Reused content (LauncherContent.reset), as a host that keeps the launcher between opens.
        var reuse: [Double] = []
        let kept = LauncherToday(data: data)
        kept.frame = NSRect(x: 320, y: 60, width: LauncherToday.width, height: kept.preferredHeight(maxHeight: 700))
        host.addSubview(kept)
        host.display()
        for _ in 0..<5 {
            kept.removeFromSuperview()
            let t0 = BenchProbe.now()
            kept.reset(data: data)
            kept.frame = NSRect(x: 320, y: 60, width: LauncherToday.width, height: kept.preferredHeight(maxHeight: 700))
            host.addSubview(kept)
            kept.layoutSubtreeIfNeeded()
            host.display()
            reuse.append(ms(t0, kept.firstDrawAt ?? BenchProbe.now()))
        }
        check(kept.palette.items.contains { $0 == .header("Projects", count: nil) } && kept.search.stringValue.isEmpty, "a reset launcher shows a fresh palette")
        kept.removeFromSuperview()
        print(String(format: "time  reused launcher (reset) → first draw: avg %.2f ms, max %.2f ms", reuse.reduce(0, +) / 5, reuse.max() ?? 0))
        let openMax = opens.max() ?? 0, openAvg = opens.reduce(0, +) / Double(max(1, opens.count))
        let keyMax = keys.max() ?? 0, keyAvg = keys.reduce(0, +) / Double(max(1, keys.count))
        let sortedKeys = keys.sorted()
        let p90 = sortedKeys.isEmpty ? 0 : sortedKeys[min(sortedKeys.count - 1, Int(Double(sortedKeys.count) * 0.9))]
        print(String(format: "time  show → first draw (200 projects, 500 past): cold %.2f ms; warm avg %.2f ms, max %.2f ms", cold, openAvg, openMax))
        print(String(format: "time  keystroke filter + redraw (%d keys): avg %.2f ms, p90 %.2f ms, max %.2f ms", keys.count, keyAvg, p90, keyMax))
        check(openMax < frame * 2, String(format: "first draw within one 60 Hz frame (%.2f ms)", openMax))
        check(keyMax < frame, String(format: "every keystroke within one 120 Hz frame (%.2f ms)", keyMax))
        ok = openMax < frame * 2 && keyMax < frame
        return ok
    }
}

/// A bare LocalProcess on a pty, standing in for SwiftTermCore in the pre-warm self-test.
@MainActor
final class SpareTestCore: PtyHost.SpareCore, LocalProcessDelegate {
    private var process: LocalProcess!
    private(set) var output: [UInt8] = []
    private(set) var spawnMs = 0.0
    private(set) var adoptMs = 0.0
    var text: String { String(decoding: output, as: UTF8.self) }

    /// `home` swaps HOME (a scratch home with its own .zshrc and HISTFILE, for the history check).
    init(_ launch: Launch, home: String? = nil) {
        process = LocalProcess(delegate: self, dispatchQueue: .main)
        var sp = PtyHost.spawn(for: launch)
        if let home { sp.environment = sp.environment.map { $0.hasPrefix("HOME=") ? "HOME=" + home : $0 } }
        let t = BenchProbe.now()
        PtyHost.markDescriptorsCloseOnExec()
        process.startProcess(executable: sp.executable, args: sp.args, environment: sp.environment, execName: sp.execName, currentDirectory: sp.cwd)
        spawnMs = Double(BenchProbe.now() - t) / 1e6
    }

    var ptyMasterFd: Int32 { process.childfd }
    var shellPid: pid_t { process.shellPid }
    var isRunning: Bool { process.running }
    func type(_ text: String) { process.send(data: ArraySlice(Array(text.utf8))) }
    /// ZLE is up (raw mode): an interactive prompt is waiting.
    var atPrompt: Bool {
        var t = termios()
        return tcgetattr(process.childfd, &t) == 0 && t.c_lflag & tcflag_t(ICANON) == 0
    }
    func adoptSpare(_ launch: Launch, line: String) {
        let t = BenchProbe.now()
        process.send(data: ArraySlice(Array((line + "\r").utf8)))
        adoptMs = Double(BenchProbe.now() - t) / 1e6
    }
    func terminate() { PtyHost.terminate(shellPid: process.shellPid, grace: 1) }

    nonisolated func processTerminated(_ source: LocalProcess, exitCode: Int32?) {}
    nonisolated func dataReceived(slice: ArraySlice<UInt8>) {
        let bytes = Array(slice)
        MainActor.assumeIsolated { output += bytes }
    }
    nonisolated func getWindowSize() -> winsize { winsize(ws_row: 24, ws_col: 100, ws_xpixel: 0, ws_ypixel: 0) }
}
#endif

// MARK: - Removing worktrees

/// Every way a worktree can hold work, on made-up repositories, with a Trash of its own.
@MainActor
private func worktreeRemovals(root: String, app: String, sh: @escaping (String, String) -> (Int32, String), spin: @escaping (@escaping () -> Bool, Double) -> Bool, expect: (Bool, String) -> Void) {
    let fm = FileManager.default, was = TurnChanges.trash
    defer { TurnChanges.trash = was }
    final class Bin: @unchecked Sendable { var n = 0, full = false }
    let bin = Bin()
    TurnChanges.trash = { p in
        if bin.full { throw CocoaError(.fileWriteOutOfSpace) }
        bin.n += 1
        try FileManager.default.moveItem(atPath: p, toPath: root + "/bin\(bin.n)")
        return nil
    }
    func make(_ name: String) -> WorktreeInfo? {
        var made: Result<GitWorktree.Created, GitWorktree.WorktreeError>?
        GitWorktree.create(from: app, branch: name, autoSuffix: false) { made = $0 }
        _ = spin({ made != nil }, 30)
        if case .success(let c)? = made { return GitWorktree.info(forCwd: c.path) }
        return nil
    }
    func there(_ i: WorktreeInfo) -> Bool { fm.fileExists(atPath: i.path) }
    func branch(_ i: WorktreeInfo) -> Bool { !sh("git branch --list \(i.branch)", app).1.isEmpty }
    /// Asks; `said` is what the question said, `meanwhile` happens before the yes. The answer: nil removed, else why not.
    func offer(_ i: WorktreeInfo, session: GitWorktree.Closing? = nil, waits: Double = 5, inUse: @escaping @MainActor (WorktreeInfo, UUID?) -> Bool = { _, _ in false }, meanwhile: () -> Void = {}) -> (said: [String], end: String??) {
        var said: [String] = [], yes: (@MainActor () -> Void)?, end: String??
        GitWorktree.offerRemoval(i, session: session, ask: { q, y in said.append(q.message); yes = y }, inUse: inUse, waits: waits) { end = .some($0) }
        _ = spin({ yes != nil || end != nil }, 30)
        guard end == nil else { return (said, end) }
        meanwhile()
        for _ in 0..<3 where end == nil { let go = yes; yes = nil; go?(); _ = spin({ yes != nil || end != nil }, 40) }
        return (said, end)
    }
    guard let clean = make("t/clean") else { expect(false, "worktree made"); return }
    var o = offer(clean)
    expect(o.end == .some(nil) && !there(clean) && !branch(clean) && o.said == ["No commit is lost: every one is on another branch too. Its folder goes to the Trash."], "clean: asked, then gone (\(o))")

    // H2: committed after the merge
    if let i = make("t/after") {
        _ = sh("git commit -q --allow-empty -m one", i.path); _ = sh("git merge -q --no-ff -m merge t/after", app); _ = sh("git commit -q --allow-empty -m two", i.path)
        let tip = sh("git rev-parse HEAD", i.path).1.trimmingCharacters(in: .whitespacesAndNewlines)
        o = offer(i) { _ = sh("git commit -q --allow-empty -m three", i.path) }
        expect(o.said.count == 2 && o.said[0].hasPrefix("One commit is nowhere else and is gone for good") && o.said[1].hasPrefix("Two commits are nowhere else"), "after the merge: counted, and asked again when there is one more (\(o))")
        expect(o.end == .some(nil) && !branch(i) && !tip.isEmpty, "after the merge: gone only after that yes")
    }
    // H3: what git ignores, and what its settings keep quiet about
    if let i = make("t/hidden") {
        _ = sh("echo '.env\nbuild/' > .gitignore && git add .gitignore && git commit -qm ignore && git config status.showUntrackedFiles no && echo key > .env && mkdir build && echo x > build/x && echo n > new.txt && echo b >> a.txt", i.path)
        o = offer(i)
        _ = sh("git config --unset status.showUntrackedFiles", app)
        expect(o.said.first?.contains("two files not committed (a.txt, new.txt) and what git ignores (.env, build)") == true, "ignored and untracked files are named (\(o))")
        expect(o.end == .some(nil) && fm.fileExists(atPath: root + "/bin\(bin.n)/.env") && fm.fileExists(atPath: root + "/bin\(bin.n)/new.txt"), "and are in the Trash")
    }
    // H4: commits on no branch
    if let i = make("t/loose") {
        _ = sh("git checkout -q --detach && git commit -q --allow-empty -m loose", i.path)
        o = offer(i)
        expect(o.said.first?.hasPrefix("One commit is nowhere else") == true, "commits on no branch are counted (\(o))")
    }
    if let i = make("t/kept") {
        _ = sh("git commit -q --allow-empty -m kept && git branch t/copy", i.path)
        o = offer(i)
        expect(o.said.first?.hasPrefix("No commit is lost") == true && !sh("git branch --list t/copy", app).1.isEmpty, "commits another branch has aren't lost")
    }
    if let i = make("t/locked") {
        _ = sh("git worktree lock .", i.path); o = offer(i)
        expect(o.said.isEmpty && (o.end ?? nil)?.contains("locked") == true && there(i) && branch(i), "locked: left alone (\(o))")
        _ = sh("git worktree unlock '\(i.path)'", app)
    }
    // M3: a submodule's own commits, changes and ignored files
    if let i = make("t/module") {
        _ = sh("git init -q '\(root)/lib' && cd '\(root)/lib' && echo a > a && echo .env > .gitignore && git add . && git commit -qm lib", root)
        let add = sh("git -c protocol.file.allow=always submodule --quiet add '\(root)/lib' lib && git commit -qm module && git push -q . HEAD:refs/heads/t/module-copy", i.path)
        o = offer(i, meanwhile: { _ = sh("git commit -q --allow-empty -m one", i.path + "/lib") })
        expect(add.0 == 0 && o.said.first?.hasPrefix("No commit is lost") == true && o.said.count == 2 && o.said.last?.hasPrefix("One commit in the submodule lib was never pushed and is gone for good.") == true, "a submodule: a commit made in it meanwhile asks again (\(add) \(o))")
        expect(o.end == .some(nil) && !branch(i) && !there(i) && !sh("git worktree list", app).1.contains("t-module"), "a submodule: removed after that yes (\(o))")
    }
    if let i = make("t/inner") {
        _ = sh("git -c protocol.file.allow=always submodule --quiet add '\(root)/lib' libs/one && git commit -qm module", i.path)
        _ = sh("git checkout -q -b mine && echo b >> a && git commit -qam mine && echo c >> a && git stash -q && echo d >> a && echo key > .env && echo n > new", i.path + "/libs/one")
        guard case .can(let l) = GitWorktree.survey(i) else { expect(false, "a submodule with work in it can be read"); return }
        // The stash is two commits of git's own.
        expect(l.subs == [.init(path: "libs/one", commits: 3)] && Set(l.files) == ["libs/one/a", "libs/one/new"] && l.ignored == ["libs/one/.env"], "a submodule: branch, stash, changes and ignored files (\(l))")
        _ = sh("git submodule --quiet deinit -f libs/one", i.path)
        guard case .can(let after) = GitWorktree.survey(i) else { expect(false, "a submodule taken out can be read"); return }
        expect(after.subs == l.subs, "a submodule: taken out of the folder, its commits still count (\(after))")
    }
    if let i = make("t/both") {
        _ = sh("git commit -q --allow-empty -m both && git worktree add -q --force '\(root)/second' t/both", i.path)
        o = offer(i)
        expect(o.said.first?.contains("No commit is lost") == true && o.said.first?.contains("The branch stays") == true && o.end == .some(nil) && branch(i) && !there(i), "open elsewhere: the branch stays (\(o))")
    }
    if let i = make("t/full") {
        _ = sh("git commit -q --allow-empty -m full", i.path)
        bin.full = true; o = offer(i); bin.full = false
        expect((o.end ?? nil)?.contains("Trash") == true && there(i) && branch(i) && sh("git status", i.path).0 == 0, "a Trash that refuses: nothing happened (\(o))")
    }
    if let i = make("t/used") {
        o = offer(i, inUse: { _, _ in true })
        expect(o.said.isEmpty && (o.end ?? nil)?.contains("session is open") == true && there(i), "in use: not even asked (\(o))")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["60"]; p.currentDirectoryURL = URL(fileURLWithPath: i.path); try? p.run()
        o = offer(i)
        expect((o.end ?? nil)?.contains("sleep") == true && there(i), "a program in it: named, left alone (\(o))")
        p.terminate(); p.waitUntilExit()
        // The session it was asked from: still there because "Claude is still working" was answered with no.
        var closed = 0
        let id = UUID(), mine = GitWorktree.Closing(id: id, name: "Tides", close: { closed += 1 })
        o = offer(i, session: mine, waits: 1, inUse: { _, besides in besides != id })
        expect(closed == 1 && o.said.first?.contains("“Tides” closes first") == true && (o.end ?? nil)?.contains("still open") == true && there(i) && branch(i), "its session stays open: nothing removed (\(o))")
        var open = true
        let ends = GitWorktree.Closing(id: id, name: "Tides", close: { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { open = false } })
        o = offer(i, session: ends, inUse: { _, besides in besides != id && open })
        expect(o.end == .some(nil) && !open && !there(i), "its session ends: then removed (\(o))")
    }
    if let i = make("t/gone") {
        _ = sh("git commit -q --allow-empty -m gone", i.path); try? fm.removeItem(atPath: i.path)
        o = offer(i)
        expect(o.said.first == "One commit is nowhere else and is gone for good. Its folder isn’t there any more." && o.end == .some(nil) && !branch(i), "the folder went by itself: its commit is still named (\(o))")
    }
    expect(!sh("git worktree list", app).1.contains("t-clean") && sh("git status --porcelain", app).1.isEmpty, "the repository itself is untouched")
}
