#if DEBUG
import AppKit

/// `--component-png settings <folder> --check`: Settings in a window nobody sees, on made-up accounts and on the settings of
/// the copy that runs it.
@MainActor enum SettingsChecks {
    private static var failed = 0
    private static func check(_ name: String, _ ok: Bool, _ more: @autoclosure () -> String = "") {
        print("\(ok ? "PASS" : "FAIL")  \(name)\(ok ? "" : "  " + more())")
        if !ok { failed += 1 }
    }

    static func run(_ folder: String) {
        let stage = OverlaySheet.Stage(size: NSSize(width: 1384, height: 796), dark: false)
        let sheet = SettingsPreview.open(on: stage, .general)
        stage.wait(0.4)
        list(sheet)
        search(sheet, stage)
        pages(sheet, stage)
        scroll()
        turning(sheet, stage)
        controls(sheet, stage)
        keys(sheet, stage)
        story(sheet, stage)
        reset(sheet, stage)
        print(failed == 0 ? "all fine" : "\(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }

    private static func all(_ sheet: SettingsSheet) -> [(SettingsTab, SettingsEntry)] {
        SettingsTab.allCases.flatMap { t in SettingsList.parts(t, sheet).flatMap(\.rows).map { (t, $0) } }
    }

    /// Every stored setting has its row; the ones without say why.
    private static func list(_ sheet: SettingsSheet) {
        let rows = all(sheet), ids = rows.map(\.1.id)
        check("no two rows share an id", Set(ids).count == ids.count)
        let home: [MochiSettings.Key: String?] = [
            .theme: "theme", .uiTextSize: "size", .defaultAccount: "default", .startRule: "default", .skipPermissions: "skip", .asksFirst: "skip", .linkOpener: "links", .restoreOnLaunch: "restore", .keepSessionsRunning: "keeprun",
            .warnBeforeClosingBusy: "warn", .scrollbackLines: "scroll", .cursorBlink: "cursor", .notifyFinished: "ndone", .notifyWaiting: "nwait", .notifyLimitNear: "nlimit", .dockBadge: "nbadge",
            .preferMetal: "render", .backgroundPriority: "low", .memoryGovernor: "gov", .keepUsageFresh: "usage", .tellNewVersions: "news", .projectSort: "sort", .awakeWhileWorking: "awake", .movement: "motion", .ownColours: "own",
            .terminalFont: "face", .undoAfterClosing: "undo", .notifySound: "nsound", .awakeDisplay: "screen", .menuBar: "bar", .backdrop: "backdrop", .sidebarStyle: "side",
            // belongs to one session: its own menu has it
            .fullSpeedSessions: nil,
        ]
        for k in MochiSettings.Key.allCases {
            guard let row = home[k] else { check("\(k.rawValue) has a row", false, "nobody said where it is"); continue }
            if let row { check("\(k.rawValue) has a row", ids.contains(row), row) }
        }
        for id in ["you", "login", "answers", "font", "nperm", "heat", "disk", "mic", "logs", "crash", "data", "version", "copy", "sign", "probes", "reset", "keys", "cfg", "perf", "kept"] { check("today's \(id) is there", ids.contains(id)) }
        let gone = ["pause", "crash reports by", "update by itself", "50,000", "100,000"]
        check("the four that never come back are not there", !rows.contains { r in gone.contains { (r.1.name + r.1.hidden).lowercased().contains($0) } })
        check("every key of the commands has a place", SettingsKeys.missing.isEmpty, SettingsKeys.missing.map(\.rawValue).joined(separator: " "))
        check("keys are said together", SettingsKeys.keys((nil, [.nextSession, .previousSession])) == "⌥⌘↓↑" && SettingsKeys.keys((nil, Commands.ID.jumps)) == "⌘1–9")
        check("CLAUDE.md begins on the scroll", AccountFiles.opening("# My rules\n\n- Use **plain** words and never shout.\n") == ["# My rules", "Use plain words and", "never shout."])
        check("the display is only kept on with the Mac", AwakeDisplay.wants(manual: false, auto: true, setting: true) && !AwakeDisplay.wants(manual: false, auto: false, setting: true) && !AwakeDisplay.wants(manual: true, auto: true, setting: false))
    }

    /// What's new: the file says something of every version, a version opens in its place, and the notice comes once.
    private static func story(_ s: SettingsSheet, _ stage: OverlaySheet.Stage) {
        let all = Story.versions, sheet = SettingsPreview.open(on: stage, .general)
        stage.wait(0.3)
        check("every version is there and says what it changed", all.count >= 10 && all.allSatisfy { !$0.parts.isEmpty && !$0.name.isEmpty && !$0.line.isEmpty }, "\(all.count)")
        check("only the newest may be not out yet", all.dropFirst().allSatisfy { $0.at != nil })
        check("the first was the menu bar", all.last?.at == StoryVersion.clock("2026-10-17") && all.last?.days(until: Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 1))!) == 70)
        check("numbers are counted from the list", Story.numbers(all, now: Date()).contains { $0.word == "versions" && $0.value == all.count })
        check("no history says nothing", Story.numbers([], now: Date()).isEmpty && Story.read(Data("{}".utf8)).isEmpty && Story.read(Data()).isEmpty)
        let step = AfterUpdate.step
        check("told after an update", step("0.0.1", "0.0.2", true, false) == .tell && step("0.0.9", "0.0.10", true, false) == .tell)
        check("told to who had it before there was a notice", step(nil, "0.0.2", true, false) == .tell)
        check("not told to somebody new, nor when all was taken over just now", step(nil, "0.0.2", false, false) == .remember && step(nil, "0.0.2", true, true) == .remember)
        // What 0.0.1 left behind (its own program, run by scripts/move-test.py): no version anywhere, and 0.1 for a number.
        let left = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("left-\(getpid())"), new = left.appendingPathComponent("new")
        try? FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        for f in ["activity.sqlite", "earlier.json", "moved-settings.plist", "moved-tabs.json", "moved.json", "ptyd.log", "settings-before.plist", "tabs.json", "tokens-v1.json", "worktrees.json"] { try? Data("{}".utf8).write(to: left.appendingPathComponent(f)) }
        let keys: Set = ["accounts.crests", "akari.firstStepsShown", "akari.newcomer", "earlier.book", "moved.asksAboutNotices", "projects.drawings", "settings.menuBar", "settings.theme", "sidebarPinnedProjects", "terminalLastAccount"]
        check("0.0.1 with all it left: told once", step(nil, "0.0.2", AfterUpdate.wasUsed(left, keys.contains), false) == .tell)
        check("its files alone say it, and its settings alone", AfterUpdate.wasUsed(left) { _ in false } && AfterUpdate.wasUsed(new, keys.contains))
        check("an empty Mac is new, also with macOS's own settings in it", !AfterUpdate.wasUsed(new) { ["AppleLanguages", "akari.newcomer", "NSNavLastRootDirectory"].contains($0) })
        check("0.1, as 0.0.1 called itself, is never newer", Release("0.1") == nil && step("0.1", "0.0.2", true, false) == .tell && UpdateNotice.newest(in: Data(#"[{"tag_name":"0.1"},{"tag_name":"v0.1"}]"#.utf8), than: Release("0.0.2")!) == nil)
        try? FileManager.default.removeItem(at: left)
        check("never twice, and not for an older one put back", step("0.0.2", "0.0.2", true, false) == .nothing && step("0.0.3", "0.0.2", true, false) == .remember && step("0.0.2", "dev", true, false) == .nothing)

        UserDefaults.standard.set(true, forKey: "story.unread")
        sheet.type("x"); sheet.type(""); stage.wait(0.1)
        let row = sheet.listRow(.story) as? MRow
        check("after an update a dot stands beside it", row?.accessories.count == 1 && row?.accessibilityText?.contains("not looked at") == true)
        sheet.show(.story); stage.wait(0.3)
        check("and goes once it was opened", !AfterUpdate.isUnread && (sheet.listRow(.story) as? MRow)?.accessories.isEmpty == true)
        var rows: [SettingsStoryRow] { sheet.rowViews.compactMap { $0 as? SettingsStoryRow } }
        check("the newest lies open, the others are a line each", rows.count == all.count && rows[0].isOpen && rows.dropFirst().allSatisfy { !$0.isOpen && $0.frame.height == rows[1].frame.height })
        check("the newest can't be pressed, the others can, also with the keyboard", !rows[0].press.isActionable && rows.dropFirst().allSatisfy { $0.press.isActionable && $0.press.isFocusable && $0.press.acceptsFirstResponder || !KeyboardNav.active })
        let was = rows[2].frame.minY, shut = rows[1].frame.height
        stage.window.makeFirstResponder(rows[1].press)
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: stage.window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49) { rows[1].press.keyDown(with: e) }
        stage.wait(0.4)
        check("the space bar opens one in its place, and the rest makes room", rows[1].isOpen && rows[2].frame.minY > was + 100 && rows[1].press.isAccessibilityExpanded(), "\(rows[2].frame.minY - was)")
        rows[1].press.perform(); stage.wait(0.4)
        check("and folds it again", !rows[1].isOpen && rows[1].frame.height == shut && rows[2].frame.minY == was && !rows[1].press.isAccessibilityExpanded())
        for r in rows.dropFirst() { r.press.perform() }
        stage.wait(0.4)
        func words(_ v: NSView) -> [MWords] { (v as? MWords).map { [$0] } ?? v.subviews.flatMap(words) }
        let said = zip(rows, all).allSatisfy { r, v in Set(words(r).map(\.text)).isSuperset(of: v.added + v.changed + v.fixed + [v.line]) }
        check("all of them open say all they have to say", said && rows.allSatisfy(\.isOpen))
        sheet.show(.general); stage.wait(0.6)
        let first = all[3].id
        sheet.show(.story, row: first); stage.wait(0.6)
        check("opened at a version, it begins under the bar", rows.first { $0.entry.id == first }.map { r in r.isOpen && abs(SettingsSheet.stripHeight + r.frame.minY - sheet.scrolledTo - SettingsSheet.barHeight - 24) < 1 } == true, "\(sheet.scrolledTo)")
        MSheet.current?.escape(); stage.wait(1.3)
        check("closed, nothing stays open", SettingsStoryRow.open.isEmpty)
        MSheet.current?.escape(); stage.wait(0.3)
    }

    /// Words people use, and the row they mean (sheets.js, `KW`).
    private static func search(_ sheet: SettingsSheet, _ stage: OverlaySheet.Stage) {
        for (q, name) in [("name", "Your name"), ("call me", "Your name"), ("greeting", "Your name"), ("dark", "Theme"), ("night", "Theme"), ("inbox", "Sidebar"), ("wallpaper", "Backdrop"), ("moss", "Backdrop"), ("color", "Colour for projects and accounts"), ("zoom", "Interface text"),
                          ("font", "Terminal text"), ("monospace", "Terminal typeface"), ("animation", "Movement"), ("recent", "Sort projects"), ("browser", "Open web links in"), ("yolo", "Skip permission prompts"),
                          ("startup", "Open \(AppName.shown) when you log in"), ("menubar", "Beside the menu bar lantern"), ("background", "Keep sessions running when \(AppName.shown) quits"), ("relaunch", "Bring sessions back at launch"),
                          ("confirm", "Ask before closing a busy session"), ("scrollback", "Lines to keep"), ("caret", "Blinking cursor"), ("caffeine", "Keep the Mac awake"), ("clamshell", "Keep the Mac awake"),
                          ("display", "Keep the display on"), ("dock", "Number on the Dock icon"), ("silent", "Sound"), ("do not disturb", "Permission"), ("battery", "Keep the Mac awake"), ("gpu", "Drawing"),
                          ("version", "What’s new"), ("changelog", "What’s new"), ("what's new", "What’s new"), ("history", "What’s new"), ("update", "What’s new"), ("0.0.1", "0.0.1, Ready for every day"), ("folder access", "Full Disk Access"), ("voice", "Microphone"), ("console", "Log"), ("defaults", "Reset every setting"), ("hotkey", "Keyboard shortcuts"), ("mcp", "Instructions, skills and servers"),
                          ("ram", "Memory and processor"), ("unknown", "Keep usage up to date"), ("refresh", "Keep usage up to date"), ("limit", "An account runs low"), ("scroll", "Lines to keep"), ("shortcut", "Shortcuts")] {
            sheet.type(q)
            check("“\(q)” finds \(name)", sheet.found.contains { $0.name == name }, sheet.found.map(\.name).joined(separator: ", "))
        }
        sheet.type("version")
        check("“version” leads to What’s new before anything else", sheet.found.first?.name == "What’s new", "\(sheet.found.map(\.name))")
        sheet.type("invoice-rules")
        check("a skill is found by its name", sheet.found.first?.sub == "Skills")
        sheet.takeFirst()
        stage.wait(0.1)
        check("and it opens there", sheet.tab == .config && sheet.found.isEmpty)
        sheet.type("nothing like it")
        check("nothing found says so", sheet.found.isEmpty)
        check("a search never changes the height", ["", "e", "dark", "nothing like it"].allSatisfy { sheet.type($0); return sheet.sheetHeight(2000) == SettingsSheet.most })
        sheet.type("nothing like it")
        sheet.type("backdrop")
        sheet.takeFirst()
        stage.wait(0.1)
        check("a result opens its page", sheet.tab == .appearance)
        sheet.type("")
    }

    /// Every page: nothing over anything else, no words cut off, and one height for all of them: a long page
    /// scrolls to its end, a short one ends where it ends.
    private static func pages(_ sheet: SettingsSheet, _ stage: OverlaySheet.Stage) {
        for size in MochiSettings.TextSize.allCases {
            MochiSettings.uiTextSize = size
            stage.wait(0.1)
            for t in SettingsTab.allCases {
                sheet.show(t)
                stage.wait(0.05)
                let h = sheet.sheetHeight(2000), rows = sheet.rowViews
                check("\(t.rawValue), \(size.rawValue): as high as every page", h == SettingsSheet.most && sheet.sheetHeight(500) == 500, "\(h)")
                if let last = rows.last, let clip = last.enclosingScrollView?.contentView, let doc = clip.documentView {
                    let end = last.convert(last.bounds, to: doc).maxY, long = end > clip.bounds.height
                    check("\(t.rawValue), \(size.rawValue): \(long ? "scrolls to its end" : "ends cleanly")", long ? doc.frame.height >= end + 8 && doc.frame.height <= end + 64 : doc.frame.height <= clip.bounds.height + 0.5, "row ends \(end), page \(doc.frame.height), seen \(clip.bounds.height)")
                } else { check("\(t.rawValue), \(size.rawValue): is in a scroller", false) }
                var y: CGFloat = 0, over = false, cut: [String] = []
                for r in rows {
                    if r.frame.minY < y - 0.5 { over = true }
                    y = r.frame.maxY
                    func walk(_ v: NSView) {
                        if let w = v as? MWords, !v.isHidden, v.bounds.width + 0.5 < (w.maxWidth == nil ? w.intrinsicContentSize.width : 0), w.overflow == .dots { cut.append(w.text) }
                        v.subviews.forEach(walk)
                    }
                    walk(r)
                    for v in r.subviews where v is MInteractiveView || v is MSegmented { if v.frame.minX < 0 && !(v is MRow) || v.frame.maxY > r.bounds.maxY + 0.5 { over = true } }
                }
                check("\(t.rawValue), \(size.rawValue): everything has its place", !over && cut.isEmpty, "\(over) \(cut)")
            }
        }
        MochiSettings.uiTextSize = .standard
        stage.wait(0.1)
        sheet.show(.performance)
        SettingsUsage.sample = nil
        sheet.show(.general); sheet.show(.performance)
        stage.wait(0.1)
        let u = sheet.rowViews.compactMap { $0 as? SettingsUsage }.first
        check("the clock runs on Performance", u?.isMeasuring == true)
        sheet.show(.general)
        stage.wait(0.1)
        check("and stops when you leave it", u?.isMeasuring == false)
        SettingsUsage.sample = ("214 MB", "0.3%")
    }

    /// The movement from page to page, as numbers: never blank, never two pages to be read in one place, no gap in the painting.
    private static func scroll() {
        let high = Double(SettingsSheet.most - SettingsSheet.stripHeight), soft = SettingsTurn.mist, strip = Double(SettingsSheet.stripHeight)
        /// How strong a page is `y` below the strip.
        func seen(_ d: Double, _ y: Double) -> Double {
            let p = SettingsTurn.pose(d, calm: false), (top, all) = SettingsTurn.band(p.veil, high)
            return p.strength * max(0, min(1, (y - top) / soft, (top + all - y) / soft))
        }
        var double = 0.0, least = 1.0, gap = 0.0, fog = 0.0
        for i in 0...200 {
            let u = Double(i) / 200, up = -u, down = 1 - u, a = SettingsTurn.pose(up, calm: false), b = SettingsTurn.pose(down, calm: false)
            let ys = stride(from: 0.0, through: high, by: 8)
            double = max(double, ys.map { min(seen(up, $0), seen(down, $0)) }.max()!)
            least = min(least, ys.map { max(seen(up, $0), seen(down, $0)) }.max()!)
            // the lower scene is solid from below its mist; the upper one has to reach that far
            if down < 1, up > -1 { gap = max(gap, b.scene + b.mist - (a.scene + strip)) }
            fog = max(fog, b.mist)
        }
        check("two pages are never both to be read in one place", double < 0.35, "\(double)")
        check("some of the rows are always there in full", least > 0.95, "\(least)")
        check("the paintings meet without a gap", gap < 0.01, "\(gap)")
        check("the mist between them is there and stays small", fog > 20 && fog <= SettingsTurn.lap, "\(fog)")
        let rest = SettingsTurn.pose(0, calm: false)
        check("at rest nothing is moved or hidden", rest.scene == 0 && rest.rows == 0 && rest.tail == 0 && rest.mist == 0 && rest.veil == 0 && rest.painting * rest.words * rest.strength == 1)
        let far = [SettingsTurn.pose(1, calm: false), SettingsTurn.pose(-1, calm: false)]
        check("one place on it is out of sight", far.allSatisfy { abs($0.scene) == strip && $0.strength == 0 })
        let calm = stride(from: -1.0, through: 1, by: 0.05).map { SettingsTurn.pose($0, calm: true) }
        check("without movement nothing moves", calm.allSatisfy { $0.scene == 0 && $0.rows == 0 && $0.veil == 0 && $0.mist == 0 })
    }

    /// From page to page in the window: what is left behind afterwards.
    private static func turning(_ sheet: SettingsSheet, _ stage: OverlaySheet.Stage) {
        let was = (MMotion.movesOffscreen, Calm.pretend)
        MMotion.movesOffscreen = true; Calm.pretend = .full
        defer { (MMotion.movesOffscreen, Calm.pretend) = was }
        sheet.show(.general); stage.wait(0.6)
        for t in [SettingsTab.appearance, .awake, .sessions, .config, .general] { sheet.show(t); stage.wait(0.04) }
        check("the row of the page is marked at once", sheet.marked == .general)
        stage.wait(0.7)
        check("after five pages in a hurry one is open", sheet.openPages == [.general] && !sheet.isTurningPage)
        check("two others at most are kept for the next click", sheet.keptPages <= 3, "\(sheet.keptPages)")
        func moving(_ l: CALayer?) -> [String] { l.map { ($0.animationKeys() ?? []) + ($0.mask == nil ? [] : ["mask"]) + ($0.sublayers ?? []).flatMap(moving) } ?? [] }
        check("nothing of the movement stays", moving(sheet.viewController.view.layer).isEmpty, moving(sheet.viewController.view.layer).joined(separator: " "))
        sheet.show(.appearance); stage.wait(0.6)
        sheet.scroll(to: 200)
        sheet.show(.sessions); stage.wait(0.05)
        sheet.show(.appearance)
        check("back before it was gone, a page is as far scrolled as before", sheet.scrolledTo == 200, "\(sheet.scrolledTo)")
        stage.wait(0.6)
        sheet.show(.general); stage.wait(0.6); sheet.show(.appearance)
        check("later it begins at its top", sheet.scrolledTo == 0)
        stage.wait(0.6)
        sheet.show(.config); stage.wait(0.6)
        sheet.show(.appearance); stage.wait(0.08); sheet.scroll(to: 2000)
        check("scrolled before it stands, nothing of the old page comes along", sheet.strayRows().isEmpty, sheet.strayRows().joined(separator: ", "))
        stage.wait(0.6)
        Calm.pretend = .reduced
        sheet.show(.general); stage.wait(0.4)
        check("the same without movement", sheet.openPages == [.general] && moving(sheet.viewController.view.layer).isEmpty)
    }

    /// Each switch does what it says, at once, and goes back.
    private static func controls(_ sheet: SettingsSheet, _ stage: OverlaySheet.Stage) {
        sheet.show(.general); stage.wait(0.1)
        let you = sheet.rowViews.first { $0.entry.id == "you" }, f = you?.subviews.compactMap { $0 as? SettingsWords }.first
        f?.focus()
        (f?.field.currentEditor() as? NSTextView)?.insertText("Mira ", replacementRange: NSRange(location: 0, length: 0)); stage.wait(0.1)
        check("a name is kept as it is written, and the pen is left alone", You.name == "Mira" && f?.stringValue == "Mira " && You.hasAnswered, "\(You.name ?? "nil") \(f?.stringValue ?? "no field")")
        f?.window?.makeFirstResponder(nil); stage.wait(0.1)
        check("left, it stands there tidied", f?.stringValue == "Mira", f?.stringValue ?? "")
        for t in SettingsTab.allCases {
            sheet.show(t)
            stage.wait(0.05)
            for r in sheet.rowViews {
                func find<T: NSView>(_ v: NSView, _ k: T.Type) -> T? { v as? T ?? v.subviews.lazy.compactMap { find($0, k) }.first }
                guard case .toggle(let get, _) = r.entry.kind, r.entry.id != "login", let s = find(r, MToggle.self) else { continue }
                check("\(r.entry.id): the switch has its name", s.accessibilityText == r.entry.name)
                if r.entry.id == "heat" { check("heat can't be switched", !s.isEnabled); continue }
                let was = get()
                s.perform(); stage.wait(0.03)
                let after = get()
                s.perform(); stage.wait(0.03)
                check("\(r.entry.id): it switches and goes back", after != was && get() == was && s.isOn == was)
            }
        }
        sheet.show(.appearance)
        stage.wait(0.1)
        let cards = sheet.rowViews.compactMap { $0 as? SettingsCards }
        cards.first?.cards[2].perform(); stage.wait(0.05)
        check("Dark is dark at once", MochiSettings.theme == .dark && NSApp.appearance?.name == .darkAqua && cards.first?.cards[2].isSelected == true)
        cards.first?.cards[1].perform(); stage.wait(0.05)
        cards.last?.cards[3].perform(); stage.wait(0.05)
        check("Dusk is written where the window looks", UserDefaults.standard.string(forKey: "akari.backdrop") == "dusk")
        cards.last?.cards[0].perform(); stage.wait(0.05)
        check("and Plain clears it", MochiSettings.backdrop == nil)
        MochiSettings.terminalFontFamily = "Menlo"
        check("the terminal takes another face", DT.terminalTheme(dark: false).font.familyName == "Menlo")
        MochiSettings.terminalFontFamily = "Not Installed"
        check("and SF Mono when that one is gone", DT.terminalTheme(dark: false).font == DT.mono(DT.terminalFontSize))
        MochiSettings.terminalFontFamily = nil
        SettingsFonts.load {}
        for _ in 0..<40 where SettingsFonts.families.isEmpty { stage.wait(0.1) }
        check("other typefaces are found", SettingsFonts.families.contains("Menlo") && !SettingsFonts.families.contains { $0.contains("Emoji") }, SettingsFonts.families.joined(separator: ", "))
        let mark = MProjectMark("p-map")
        stage.root.addSubview(mark)
        mark.project = "/tmp/demo/harbor"
        check("no colour of its own unless asked", mark.own == nil)
        OwnColour.on = true
        check("a mark on screen gets its colour at once", mark.own != nil)
        check("two projects differ", OwnColour.name(project: "/tmp/demo/harbor") != OwnColour.name(project: "/tmp/demo/ledger"))
        OwnColour.on = false
        check("and loses it", mark.own == nil)
        mark.removeFromSuperview()
    }

    private static func keys(_ sheet: SettingsSheet, _ stage: OverlaySheet.Stage) {
        func press(_ code: UInt16, _ c: String) {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: stage.window.windowNumber, context: nil,
                                           characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) else { return }
            stage.window.firstResponder?.keyDown(with: e)
            stage.wait(0.05)
        }
        sheet.show(.general)
        stage.window.makeFirstResponder(sheet.viewController.view)
        press(125, "\u{F701}")
        check("↓ goes to the next page", sheet.tab == .appearance)
        press(126, "\u{F700}")
        check("↑ goes back", sheet.tab == .general)
        press(2, "d"); press(0, "a")
        check("letters go to the search", !sheet.found.isEmpty && stage.window.firstResponder is NSTextView, "\(sheet.found)")
        press(53, "\u{1B}")
        check("Esc clears the search first", sheet.found.isEmpty && MSheet.current != nil)
        press(53, "\u{1B}")
        check("and then closes", MSheet.current == nil)
    }

    /// The app's own window, off screen, with one shell: a choice reaches the window and the terminal behind the sheet.
    static func live() -> Never {
        guard MainWindowController.isTestInstance, !AppCopy.isInstalled else { print("needs --debug-control"); exit(2) }
        func wait(_ s: Double, _ done: () -> Bool = { false }) {
            let end = Date().addingTimeInterval(s)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        DT.registerFonts()
        MMotion.movesOffscreen = true
        Calm.pretend = nil
        SettingsSheet.install()
        let base = TurnChanges.normalize(NSTemporaryDirectory() + "akari-settings-\(getpid())")
        try? FileManager.default.createDirectory(atPath: base + "/harbor", withIntermediateDirectories: true)
        let wc = MainWindowController.shared
        guard let w = wc.window as? MochiWindow, let akari = wc.akari else { print("no window"); exit(1) }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -9000, y: -9000, width: 1440, height: 900), display: false)
        wc.isOpen = true
        w.orderBack(nil)
        akari.shown(true)
        wc.sync()
        let id = wc.openTab(Launch(kind: .shell, cwd: base + "/harbor", configDir: nil), account: nil)
        wc.select(id)
        let core = wc.tabs.tab(id)?.core as? SwiftTermCore
        wait(10) { core?.shellPid ?? 0 > 0 }
        wait(0.5)
        core?.focus()
        let terminal = w.firstResponder

        wc.showSettings(.appearance, row: "backdrop")
        wait(0.4)
        guard let sheet = wc.currentPage as? SettingsSheet else { print("no sheet"); exit(1) }
        check("opens at a page", sheet.tab == .appearance && MSheet.current != nil)
        check("the paper is 920 wide", MSheet.current?.cardFrame().width == 920, "\(MSheet.current?.cardFrame() ?? .zero)")
        let frame = MSheet.current?.cardFrame() ?? .zero
        var moved: [String] = []
        for t in SettingsTab.allCases { sheet.show(t); wait(0.12); if MSheet.current?.cardFrame() != frame { moved.append(t.rawValue) } }
        for q in ["e", "backdrop", "nothing like it", ""] { sheet.type(q); wait(0.12); if MSheet.current?.cardFrame() != frame { moved.append("search " + q) } }
        check("the paper stays where it is on every page and in a search", moved.isEmpty && frame.height == min(SettingsSheet.most, frame.height), moved.joined(separator: ", "))
        sheet.show(.appearance); wait(0.2)
        let cards = sheet.rowViews.compactMap { $0 as? SettingsCards }
        func behind() -> String? { func find(_ v: NSView) -> BackdropView? { v as? BackdropView ?? v.subviews.lazy.compactMap(find).first }; return find(akari.frame)?.name }
        cards.last?.cards[2].perform(); wait(0.1)
        check("a backdrop is behind the window at once", behind() == "moss", behind() ?? "none")
        cards.last?.cards[0].perform(); wait(0.1)
        check("and gone", behind() == nil)
        MochiSettings.sidebarIsInbox = true; wait(0.2)
        check("the sidebar is an inbox at once", akari.sidebar.style == .inbox && sheet.now.sideIsInbox)
        MochiSettings.sidebarIsInbox = false; wait(0.2)
        check("and projects again", akari.sidebar.style == .projects)
        MochiSettings.terminalFontSize = 16; MochiSettings.terminalFontFamily = "Menlo"; wait(0.2)
        check("the terminal has its new face and size", core?.terminalView.font.familyName == "Menlo" && core?.terminalView.font.pointSize == 16, "\(String(describing: core?.terminalView.font))")
        MochiSettings.terminalFontFamily = nil; MochiSettings.terminalFontSize = 13; wait(0.2)
        check("and its old one", core?.terminalView.font == DT.mono(DT.terminalFontSize) && DT.terminalFontSize == 13)
        cards.first?.cards[2].perform(); wait(0.2)
        check("dark everywhere", w.effectiveAppearance.isDarkArt)
        // This Mac's own Claude files, only read and only counted.
        if let id = sheet.configAccount {
            let from = CACurrentMediaTime()
            sheet.show(.config)
            wait(20) { AccountFiles.last(id) != nil }
            let ms = Int((CACurrentMediaTime() - from) * 1000)
            wait(0.2)
            let r = AccountFiles.last(id), lines = r.map(SettingsFile.lines)
            print("      read in \(ms) ms: \(lines.map { $0.0.count + $0.1.count } ?? 0) lines, \(lines.map { ($0.0 + $0.1).reduce(0) { $0 + $1.items.count } } ?? 0) things in them")
            check("an account's own files are read", lines?.0.count == 5 && sheet.rowViews.first is SettingsConfig)
            check("everything ClaudeConfig found is on the page", r.map { r in r.report.groups.filter { !$0.items.isEmpty && $0.id != "settings" && $0.id != "claudemd" && $0.id != "accounts" }.allSatisfy { g in (lines!.0 + lines!.1).contains { $0.id == g.id && $0.items.count == g.items.count } } } == true)
            sheet.show(.appearance); wait(0.1)
        }
        MochiSettings.uiTextSize = .large; wait(0.3)
        check("the sheet is built again at another size", sheet.rowViews.count > 5 && MSheet.current != nil)
        MochiSettings.resetEverything(); wait(0.3)
        check("reset reaches the window", MochiSettings.theme == .system && !sheet.now.sideIsInbox && behind() == nil)
        let t0 = CACurrentMediaTime()
        _ = PaletteHooks.settings?()
        let t1 = CACurrentMediaTime()
        let found = PaletteHooks.settings?() ?? []
        print(String(format: "      for ⌘K: %.1f ms, then %.1f ms", (t1 - t0) * 1000, (CACurrentMediaTime() - t1) * 1000))
        check("every setting is in ⌘K", found.count > 35 && found.contains { $0.name == "Movement" && $0.now == "Same as macOS" }, "\(found.count)")
        check("so is every account, by its name", !wc.store.accounts.isEmpty && wc.store.accounts.allSatisfy { a in found.contains { $0.name == a.displayName && $0.sub == "Account" } }, "\(found.filter { $0.sub != nil }.map(\.name))")
        MSheet.current?.escape(); wait(0.4)
        check("Esc closes it and the terminal has the keyboard", MSheet.current == nil && w.firstResponder === terminal, "\(String(describing: w.firstResponder))")
        found.first { $0.id == "scroll" }?.open(); wait(0.3)
        check("⌘K opens Settings at that row", (wc.currentPage as? SettingsSheet)?.tab == .sessions)
        SheetRowChecks.run(wc, w, { check($0, $1, $2) }, { wait($0) })
        Commands.hooks.shortcuts?(); wait(0.3)
        check("Keyboard shortcuts turns to its page", (wc.currentPage as? SettingsSheet)?.tab == .shortcuts)
        for (word, what) in [("⌘K", found.first { $0.id == "story" }?.open), ("About", Commands.hooks.story)] {
            wc.showSettings(.general); wait(0.2)
            what?(); wait(0.3)
            check("\(word) leads to What’s new", (wc.currentPage as? SettingsSheet)?.tab == .story)
        }
        let page = wc.currentPage as? SettingsSheet
        wc.dismissSheet(); wait(0.4)
        // an update, as it is met: the notice, the page, and nothing the next time
        func slips(_ v: NSView) -> [ToastCard] { (v as? ToastStack)?.cards ?? v.subviews.flatMap(slips) }
        func notices() -> [Toast] { (w.contentView.map(slips) ?? []).map(\.toast).filter { $0.title.hasPrefix("Updated to") } }
        let number = Story.versions.first?.number ?? ""
        UserDefaults.standard.set("0.0.1", forKey: AfterUpdate.key)
        Story.staged = number
        AfterUpdate.look(); AfterUpdate.start()
        check("not at once", notices().isEmpty && AfterUpdate.isUnread)
        wait(3) { !notices().isEmpty }
        check("after an update it says so", notices().first?.title == "Updated to \(number)" && UserDefaults.standard.string(forKey: AfterUpdate.key) == number, "\(notices().map(\.title))")
        notices().first?.action?.run(); wait(0.4)
        let news = wc.currentPage as? SettingsSheet
        check("and leads to what changed, which lies open", news?.tab == .story && news?.scrolledTo == 0 && !AfterUpdate.isUnread && news?.rowViews.compactMap { $0 as? SettingsStoryRow }.filter(\.isOpen).count == 1)
        wc.dismissSheet(); wait(0.4)
        Toasts.settle("updates"); wait(0.5)
        AfterUpdate.look(); AfterUpdate.start(); wait(1.5)
        check("the next time it says nothing", notices().isEmpty && !AfterUpdate.isUnread)
        Story.staged = nil
        UserDefaults.standard.removeObject(forKey: AfterUpdate.key)
        check("nothing is left open", MSheet.current == nil && page?.isListening == false)
        for t in wc.tabs.tabs + wc.tabs.parked where t.core.isRunning { t.core.terminate() }
        wait(0.4)
        try? FileManager.default.removeItem(atPath: base)
        print(failed == 0 ? "all fine" : "\(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }

    private static func reset(_ sheet: SettingsSheet, _ stage: OverlaySheet.Stage) {
        MochiSettings.theme = .dark; MochiSettings.backdrop = "moss"; MochiSettings.notifySound = false; Calm.movement = .full; OwnColour.on = true; MochiSettings.renderedAnswers = false; MochiSettings.terminalFontSize = 18
        You.answer("Mira")
        MochiSettings.resetEverything()
        check("reset forgets the name, and nobody asks again", You.name == nil && You.hasAnswered)
        UserDefaults.standard.removeObject(forKey: You.answeredKey)
        check("reset puts everything back", MochiSettings.theme == .system && MochiSettings.backdrop == nil && MochiSettings.notifySound && Calm.key == MochiSettings.Key.movement.rawValue
              && UserDefaults.standard.string(forKey: Calm.key) == nil && !OwnColour.on && MochiSettings.renderedAnswers && MochiSettings.terminalFontSize == 13)
        check("nothing is left behind", !UserDefaults.standard.dictionaryRepresentation().keys.contains { k in MochiSettings.Key.allCases.contains { $0.rawValue == k } })
    }
}
#endif
