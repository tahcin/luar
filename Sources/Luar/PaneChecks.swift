#if DEBUG
import AppKit
import SwiftTerm

/// `Luar --pane-check`: the rules of the grid and the room, the slips and the sentences, in a moment and without a window.
/// `MOCHI_LOOK=akari Luar --pane-png <folder> --samples <json> [--dark]`: panes as pictures, with real terminals in a window
/// that is never on screen. The samples say what each session is and what stands in its terminal.
@MainActor enum PaneChecks {
    static func run(_ args: [String]) -> Bool {
        if args.contains("--pane-check") { exit(check() && (!args.contains("--live") || live()) ? 0 : 1) }
        if let i = args.firstIndex(of: "--pane-png"), i + 1 < args.count, let j = args.firstIndex(of: "--samples"), j + 1 < args.count {
            PanePictures.run(to: args[i + 1], samples: args[j + 1], dark: args.contains("--dark"), only: args.firstIndex(of: "--only").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil })
            return true
        }
        return false
    }

    private static var failed = 0, passed = 0
    private static func ok(_ v: Bool, _ what: String) { if v { passed += 1 } else { failed += 1; print("FAILED " + what) } }

    static func ask(_ w: CGFloat, _ h: CGFloat = 900, panel: Bool = true, asked: Bool = false, folded: Bool = false, side: Bool = false) -> RoomAsk {
        RoomAsk(window: NSSize(width: w, height: h), folded: folded, sideAsked: side, sideWidth: w < 1080 ? 264 : 284, panelWanted: panel, panelAsked: asked,
                panelWidth: w >= 1600 ? 560 : w >= 1360 ? 518 : 400)
    }

    private static func check() -> Bool {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
        func grid(_ q: [[UUID]]) -> PaneGrid { PaneGrid(q) }
        func widths(_ g: PaneGrid, _ q: RoomAsk) -> (StageRoom, [CGRect]) { let r = StageRoom.decide(q, columns: g.columns.count, panes: g.panes.count); return (r, g.frames(in: r.sheet(q))) }

        // HANDOVER, "At 1440 (window 1384)", "At 1000 (window 976)", "At 1800 (window 1744)". Heights there are the prototype's.
        var (r, f) = widths(grid([[a], [b]]), ask(1384, 796))
        ok(!r.panel && !r.tuck && abs(f[0].width - 546) <= 1, "1384, two panes: 546 each (\(f[0].width))")
        (r, f) = widths(grid([[a], [b], [c]]), ask(1384, 796))
        ok(!r.panel && f.allSatisfy { abs($0.width - 363) <= 1 }, "1384, three: 363 each (\(f.map(\.width)))")
        (r, f) = widths(grid([[a, c], [b, d]]), ask(1384, 796))
        ok(!r.panel && f.allSatisfy { abs($0.width - 546) <= 1 && abs($0.height - 390) <= 1 }, "1384, four: 546 by 390 (\(f[0].size))")
        (r, f) = widths(grid([[a, c], [b, d]]), ask(1384, 796, asked: true))
        ok(r.panel && r.tuck && !r.solo && abs(f[0].width - 387) <= 13, "1384, four and the panel opened by hand: the sidebar folds, 387 each (\(f[0].width), panel \(r.panelWidth))")
        (r, f) = widths(grid([[a, c], [b, d]]), ask(976, 606))
        ok(!r.panel && r.tuck && !r.solo && f.allSatisfy { abs($0.width - 446) <= 1 && abs($0.height - 295) <= 1 }, "976, four: on the rail, 446 by 295 (\(f[0].size))")
        (r, f) = widths(grid([[a, c], [b, d]]), ask(1744, 996))
        ok(r.panel && !r.tuck && abs(f[0].width - 442) <= 1, "1744, four beside the panel: 442 (\(f[0].width))")

        // No pane is ever narrower than 360, at any width a window can have, however it is asked.
        var thin: [String] = []
        for w in stride(from: CGFloat(760), through: 2600, by: 7) {
            for g in [grid([[a]]), grid([[a], [b]]), grid([[a, b]]), grid([[a], [b], [c]]), grid([[a], [b, c]]), grid([[a, c], [b, d]])] {
                for bits in 0..<16 {
                    let q = ask(w, panel: bits & 1 > 0, asked: bits & 2 > 0, folded: bits & 4 > 0, side: bits & 8 > 0)
                    var g = g
                    g.fit(three: q.fitsThree, stack: q.fitsStack)
                    let r = StageRoom.decide(q, columns: g.columns.count, panes: g.panes.count), s = r.sheet(q)
                    let least = r.solo ? s.width : g.frames(in: s).map(\.width).min()!
                    if least < 360 { thin.append("\(w) \(g.columns.map(\.count)) \(bits): \(least)") }
                    if r.panel, r.panelWidth < 400 { thin.append("\(w) panel \(r.panelWidth)") }
                    if r.covers, !q.panelAsked || q.window.width - s.minX - 8 < 400 { thin.append("\(w) covered without being asked, or under 400") }
                    if r.panel, !r.covers, s.maxX + 8 + r.panelWidth > w - 8 + 0.5 { thin.append("\(w) the panel lies over a pane") }
                }
            }
        }
        ok(thin.isEmpty, "no pane under 360, no panel under 400, nothing covered: \(thin.count) cases, first \(thin.prefix(3))")

        // By hand it always opens: instead of the pane where they don't fit side by side, beside it from there on.
        for w in stride(from: CGFloat(760), through: 1400, by: 9) {
            for folded in [false, true] {
                let r = StageRoom.decide(ask(w, asked: true, folded: folded), columns: 1, panes: 1)
                ok(r.panel && r.covers == (w < 76 + 8 + 360 + 8 + 400), "asked for by hand it opens at \(w)")
            }
        }
        for w in stride(from: CGFloat(76 + 8 + 360 + 8 + 400), through: 1800, by: 11) {
            ok(StageRoom.decide(ask(w, asked: true), columns: 2, panes: 2).panel, "the panel opened by hand opens at \(w)")
        }
        var q = ask(976, asked: false); q.wantsYou = true
        ok(!StageRoom.decide(q, columns: 1, panes: 1).panel, "in a small window a question has the whole width")
        q.panelAsked = true
        ok(StageRoom.decide(q, columns: 1, panes: 1).panel, "unless the panel was opened by hand")
        q = ask(1384); q.isShell = true
        ok(!StageRoom.decide(q, columns: 1, panes: 1).panel && StageRoom.decide(q, columns: 2, panes: 2).panel == StageRoom.decide(ask(1384), columns: 2, panes: 2).panel, "a shell alone has no panel")
        q.panelAsked = true
        ok(StageRoom.decide(q, columns: 1, panes: 1).panel, "until it is asked for")

        // Where a session lands.
        func lands(_ g: PaneGrid, _ s: PaneGrid.Side, _ n: UUID, three: Bool = true, stack: Bool = true, _ want: [[UUID]], _ what: String) {
            let got = g.placing(e, s, of: n, three: three, stack: stack)
            ok(got.columns == want, "\(what): \(got.columns.map { $0.map { [a, b, c, d, e].firstIndex(of: $0)! } })")
        }
        lands(grid([[a]]), .right, a, [[a], [e]], "second, right")
        lands(grid([[a]]), .left, a, [[e], [a]], "second, left")
        lands(grid([[a]]), .below, a, [[a, e]], "second, below")
        lands(grid([[a]]), .above, a, [[e, a]], "second, above")
        lands(grid([[a], [b]]), .right, a, [[a], [e], [b]], "third, as a column")
        lands(grid([[a], [b]]), .right, a, three: false, [[a, e], [b]], "third, no room for three columns")
        lands(grid([[a], [b]]), .below, b, [[a], [b, e]], "third, below")
        lands(grid([[a, b]]), .below, b, [[a, b, e]], "three on top of each other")
        lands(grid([[a, b]]), .below, b, stack: false, [[a, b], [e]], "too low for three")
        lands(grid([[a, b], [c]]), .right, a, [[a, b], [c, e]], "fourth makes two by two")
        lands(grid([[a, b], [c]]), .above, c, [[a, b], [e, c]], "fourth, above the lone one")
        lands(grid([[a], [b], [c]]), .right, a, [[a, b], [e, c]], "fourth, from three columns")
        lands(grid([[a, b, c]]), .below, c, [[a, c], [b, e]], "fourth, from three stacked")
        lands(grid([[a, c], [b, d]]), .right, a, [[a, c], [b, d]], "a fifth goes nowhere")
        ok(grid([[a, c], [b, d]]).placing(a, .right, of: d, three: true, stack: true).panes.sorted { $0.uuidString < $1.uuidString } == [a, b, c, d].sorted { $0.uuidString < $1.uuidString }, "one of four moved is still four")

        var g = grid([[a], [b], [c]])
        g.fit(three: false, stack: true)
        ok(g.columns == [[a], [b, c]], "three columns become one and two")
        g.fit(three: true, stack: true)
        ok(g.columns == [[a], [b], [c]], "and three again")
        g = grid([[a, b, c]]); g.fit(three: true, stack: false)
        ok(g.columns == [[a, b], [c]], "three stacked become two columns")
        g = grid([[a, c], [b, d]]); g.remove([a])
        ok(g.columns == [[c], [b, d]] && g.widths == [1, 1], "closing leaves equal shares")
        g = grid([[a], [b]]); g.put(b, inPlaceOf: a)
        ok(g.columns == [[b], [a]], "two panes change places")
        g.put(e, inPlaceOf: b)
        ok(g.columns == [[e], [a]], "another takes a pane's place")

        // Dividers stop where a pane would get too small, and cover the gaps exactly.
        let box = CGRect(x: 0, y: 0, width: 1092, height: 780)
        g = grid([[a, c], [b, d]])
        g.drag(nil, 1, to: CGPoint(x: 10, y: 0), in: box)
        ok(abs(g.frames(in: box)[0].width - 360) <= 1, "a column stops at 360 (\(g.frames(in: box)[0].width))")
        g.drag(0, 1, to: CGPoint(x: 0, y: 900), in: box)
        ok(abs(g.frames(in: box)[1].height - 160) <= 1 && g.heights[1] == [1, 1], "a row stops at 160, and only in its own column")
        let fr = g.frames(in: box), dv = g.dividers(in: box)
        ok(dv.count == 3 && fr.reduce(0) { $0 + $1.width * $1.height } + dv.reduce(0) { $0 + $1.rect.width * $1.rect.height } == box.width * box.height, "panes and lines fill the sheet")
        g.equalize()
        ok(Set(g.frames(in: box).map(\.size.height)).count <= 2 && g.widths == [1, 1], "equal again")
        if let data = try? JSONEncoder().encode(g), let back = try? JSONDecoder().decode(PaneGrid.self, from: data) { ok(back == g, "the grid can be saved") } else { ok(false, "the grid can be saved") }

        // Sentences and slips.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func face(_ s: SessionFace.State, _ line: String = "", _ ago: TimeInterval = 0, word: String = "", shell: Bool = false) -> SessionFace {
            SessionFace(id: a, title: "T", state: s, line: line, since: now.addingTimeInterval(-ago), subagents: 0, isShell: shell, word: word)
        }
        func say(_ f: SessionFace) -> String { PaneFacts.voice(f, account: "Work", forecast: .unknown, now: now).words }
        ok(say(face(.done, "", 370)) == "Finished 6m ago" && say(face(.seen, "", 5)) == "Finished just now", "finished")
        ok(say(face(.seen, SessionFace.stoppedByYou, 5)) == "You stopped it just now", "stopped by the person, not finished")
        ok(say(face(.needs)) == "Waiting for your answer" && say(face(.working)) == "Claude is working" && say(face(.idle)) == "Ready for your next message", "waiting, working, ready")
        ok(say(face(.idle, "Shell", 700, shell: true)) == "Open for 11m", "a shell")
        ok(abs(PaneFacts.turns(now.addingTimeInterval(-370), now: now) - 50.5) < 0.01 && PaneFacts.turns(now.addingTimeInterval(-3700), now: now) > 3000, "said again when it reads differently")
        func slip(_ change: (inout PaneSlip.Asked) -> Void) -> PaneSlip? { var q = PaneSlip.Asked(face: face(.idle), accountName: "Work"); change(&q); return PaneSlip.of(q, now: now) }
        ok(slip { _ in } == nil, "nothing in the way")
        ok(slip { $0.loggedOut = true }?.button == "Log in to Work", "logged out")
        ok(slip { $0.loggedOut = true; $0.notice = .reconnecting }?.button == nil, "reconnecting comes first, and has no button")
        ok(slip { $0.face = face(.stopped, "Stopped: the connection was lost") }?.text == "The connection was lost.", "stopped")
        ok(slip { $0.face = face(.resting, word: "Out of usage"); $0.other = ("x", "Studio") }?.button == "New session on Studio", "out of usage")
        ok(slip { $0.near = 92 }?.text == "Work has used 92%." && slip { $0.near = 92 }?.dismissible == true, "nearly out")
        ok(slip { $0.near = 92; $0.face = face(.needs) } == nil, "never beside a question")
        ok(slip { $0.isClaude = false; $0.near = 99 } == nil, "never in a shell")
        ok(slip { $0.notice = .helperLost; $0.isClaude = false }?.button == "New shell", "a lost shell")
        ok(slip { $0.notice = .left }?.button == "Start again", "no conversation had begun: Claude can be started again")

        let line = #"{"type":"assistant","message":{"model":"claude-opus-4-1","usage":{"input_tokens":4,"cache_read_input_tokens":75996,"cache_creation_input_tokens":0}}}"#
        let side = #"{"type":"assistant","isSidechain":true,"message":{"model":"claude-opus-4-1","usage":{"input_tokens":4,"cache_read_input_tokens":1000}}}"#
        ok(SessionTurns.contextLeft(in: Data((line + "\n" + side + "\n").utf8)).map { abs($0 - 0.62) < 0.001 } == true, "context left, from Claude's own last answer")

        print(failed == 0 ? "ok: \(passed) checks" : "\(failed) of \(passed + failed) failed")
        return failed == 0
    }
}

// MARK: - With real terminals

/// `--pane-check --live`: real shells in a window that is never on screen. Each says a letter for
/// every change of size it is told of, so a reflow too many can be counted from inside.
extension PaneChecks {
    fileprivate static func live() -> Bool {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        DT.registerFonts()
        failed = 0; passed = 0
        guard Look.akari else { return liveToday() }
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 1440, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        let desk = NSView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900)), stage = TerminalStage(emptyView: NSView()), tabs = TabsModel()
        window.contentView = desk
        desk.addSubview(stage)
        var q = ask(1440, 900, panel: false)
        stage.roomAsk = { q }
        stage.onFocusTab = { tabs.select($0) }
        tabs.onChange = { stage.apply(tabs: tabs, attached: true) }
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        /// As the window does it: ask, hold, place, glide, let go.
        func settle(_ change: () -> Void = {}) {
            let from = stage.paneFrames()
            change()
            SwiftTermCore.holdResizes(true)
            let r = stage.room(q), s = r.sheet(q)
            stage.frame = NSRect(x: s.minX, y: 900 - s.maxY, width: s.width, height: s.height)
            stage.needsLayout = true
            desk.layoutSubtreeIfNeeded()
            stage.glide(from: from, over: 0.2)
            wait(0.25)
            SwiftTermCore.holdResizes(false)
            wait(0.5)
        }
        let theme = DT.terminalTheme(dark: false)
        var ids: [UUID] = []
        for i in 0..<5 {
            let t = tabs.open(Launch(kind: .shell, cwd: NSTemporaryDirectory(), configDir: nil), account: nil, theme: theme)
            ids.append(t.id)
            PaneKeeper.posed[t.id] = PaneFacts(id: t.id, title: "Session \(i)", project: "Harbor", isShell: true, voice: "Open for 4m")
        }
        window.orderFrontRegardless()
        tabs.select(ids[0])
        settle()
        let limit = Date().addingTimeInterval(20)
        for id in ids { tabs.tab(id)?.core.send("PROMPT='% '; n=0; trap 'n=$((n+1))' WINCH; clear; echo ready\r") }
        repeat { wait(0.3) } while Date() < limit && !ids.allSatisfy { tabs.tab($0)?.core.visibleText().contains("ready") == true }
        ok(ids.allSatisfy { tabs.tab($0)?.core.visibleText().contains("ready") == true }, "five shells")
        func attached() -> [Int] { ids.indices.filter { tabs.tab(ids[$0])?.core.view.window != nil } }
        /// How many changes of size each has heard of so far.
        func heard(_ i: Int) -> Int {
            let c = tabs.tab(ids[i])!.core
            c.send("clear; echo \"<$n>\"\r")
            wait(0.35)
            let t = c.visibleText()
            guard let a = t.range(of: "<", options: .backwards), let b = t.range(of: ">", range: a.upperBound..<t.endIndex) else { return -1 }
            return Int(t[a.upperBound..<b.lowerBound]) ?? -1
        }
        func size(_ i: Int) -> NSSize { tabs.tab(ids[i])!.core.view.frame.size }
        wait(1.5)   // hidden ones take the pane's size
        ok(attached() == [0], "one pane, one terminal attached: \(attached())")
        let inset = stage.panes[0].view.bounds.height - size(0).height
        ok(inset == PaneMeasure.head + PaneMeasure.top + PaneMeasure.status + PaneMeasure.bottom && stage.panes[0].view.bounds.width - size(0).width == 32, "fixed insets (\(inset))")

        // Split: each terminal hears of one new size.
        var before = heard(0)
        settle { stage.split(with: ids[1], side: .right); tabs.select(ids[1]) }
        ok(attached() == [0, 1] && stage.focusedTabID == ids[1], "split right: \(attached())")
        ok(heard(0) - before == 1, "the pane that was there changes size once (\(heard(0) - before))")
        settle { stage.split(with: ids[2], side: .below); tabs.select(ids[2]) }
        ok(stage.grid.columns == [[ids[0]], [ids[1], ids[2]]] && attached() == [0, 1, 2], "split down in the right column")
        settle { stage.split(with: ids[3], side: .right, of: ids[0]); tabs.select(ids[3]) }
        ok(stage.grid.columns.map(\.count) == [2, 2] && attached() == [0, 1, 2, 3], "four, two by two")
        ok(!stage.canSplit, "four are the most")

        // What floats never resizes a terminal.
        before = heard(0)
        let was = size(0)
        var f = PaneKeeper.posed[ids[0]]!
        f.slip = PaneSlip(text: "Work is logged out.", button: "Log in", action: .logIn); f.files = [.init(path: "/tmp/a", added: 1, removed: 0)]; f.wantsYou = true
        PaneKeeper.posed[ids[0]] = f
        stage.paper?.refresh()
        let p0 = stage.panes[0]
        if let slip = p0.chrome.slip, let card = slip.superview {
            // Asked the way a click is: whatever answers has to be the slip or something on it, not the terminal.
            card.layoutSubtreeIfNeeded()
            let hit = card.hitTest(card.convert(NSPoint(x: slip.frame.midX, y: slip.frame.midY), to: card.superview))
            ok(hit?.isDescendant(of: slip) == true, "the slip lies over the terminal and takes clicks (\(hit.map { "\(type(of: $0))" } ?? "nil"))")
        } else { ok(false, "the slip is there") }
        p0.chrome.toggleEdited(); p0.chrome.showFind()
        wait(0.4)
        ok(p0.chrome.slip != nil && p0.chrome.edited != nil && p0.chrome.find != nil, "slip, files and find are there")
        ok(p0.chrome.find?.hasKeyboard == true, "find has the keyboard")
        ok(size(0) == was && heard(0) == before, "and the terminal under them heard nothing")
        p0.chrome.closeFind(focus: false); p0.chrome.fold()

        // A narrow window with the panel by hand: only the pane you are in, and the others come back.
        q = ask(900, 900, asked: true)
        settle()
        ok(stage.solo && attached().count == 1 && stage.panes.filter { !$0.view.isHidden }.count == 1, "no room: one pane shown, one attached (\(attached()))")
        settle { tabs.select(ids[1]) }
        ok(attached() == [1], "going to another one shows that one: \(attached())")
        q = ask(1440, 900, panel: false)
        settle()
        ok(!stage.solo && attached() == [0, 1, 2, 3], "and all four return")

        // Fold: one reflow for each.
        let two = [heard(0), heard(1)]
        q = ask(1440, 900, panel: false, folded: true)
        settle()
        ok([heard(0) - two[0], heard(1) - two[1]] == [1, 1], "a fold is one change of size for each")

        // Dropping: the tint shows what happens.
        settle { _ = stage.closePane(at: stage.panes.firstIndex { $0.tabID == ids[3] }!); if let s = stage.focusedTabID { tabs.select(s) } }
        ok(attached() == [0, 1, 2], "closing a pane keeps its session, detached: \(attached())")
        ok(tabs.tab(ids[3])?.core.isRunning == true, "and running")
        let r0 = stage.panes[0].view.frame, at = NSPoint(x: r0.midX, y: r0.maxY - 20)
        if let t = stage.paperTarget(at: at, tabID: ids[4]) {
            var to = NSRect.zero
            settle { _ = stage.paperDrop(tabID: ids[4], on: t.target) }
            to = stage.panes.first { $0.tabID == ids[4] }?.view.frame ?? .zero
            ok(abs(to.minX - t.target.rect.minX) <= 1 && abs(to.minY - t.target.rect.minY) <= 1 && abs(to.width - t.target.rect.width) <= 1 && abs(to.height - t.target.rect.height) <= 1, "it lands exactly on the tint: \(t.target.rect) \(to)")
        } else { ok(false, "a drop target") }
        // Swapping by selecting: the pane stays, its session changes.
        let kept = stage.panes[stage.focusedIndex]
        settle { tabs.select(ids[3]) }
        ok(stage.panes[stage.focusedIndex] === kept && kept.shownTabID == ids[3] && attached().count == 4, "another session takes the pane you are in")

        // Page and back.
        let keep = stage.keepGrid()
        settle { stage.clear(); stage.apply(tabs: tabs, attached: false) }
        ok(attached().isEmpty, "a page on the sheet: none attached")
        settle { stage.putGrid(keep); stage.apply(tabs: tabs, attached: true) }
        ok(stage.grid.columns == keep.grid.columns && attached().count == 4, "back as it was")
        tabs.close(ids[1])
        wait(0.2)
        ok(stage.grid.panes.count == (keep.grid.panes.contains(ids[1]) ? 3 : 4), "a closed session leaves the grid")
        ok(stage.paper?.isTicking == false, "nothing works, no clock")
        for t in tabs.tabs { t.core.terminate() }
        print(failed == 0 ? "ok: \(passed) live checks" : "\(failed) of \(passed + failed) live checks failed")
        return failed == 0
    }
}

extension PaneChecks {
    /// Today's look on the same stage: one direction, then two by two, with its own gaps, insets and drop zones.
    fileprivate static func liveToday() -> Bool {
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 1200, height: 800), styleMask: [.borderless], backing: .buffered, defer: false)
        let stage = TerminalStage(emptyView: NSView()), tabs = TabsModel()
        window.contentView = stage
        stage.onFocusTab = { tabs.select($0) }
        tabs.onChange = { stage.apply(tabs: tabs, attached: true) }
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        let ids = (0..<5).map { _ in tabs.open(Launch(kind: .shell, cwd: NSTemporaryDirectory(), configDir: nil), account: nil, theme: DT.terminalTheme(dark: false)).id }
        func attached() -> [Int] { ids.indices.filter { tabs.tab(ids[$0])?.core.view.window != nil } }
        func frames() -> [NSRect] { stage.layoutSubtreeIfNeeded(); return stage.panes.map(\.view.frame) }
        window.orderFrontRegardless()
        tabs.select(ids[0]); wait(0.6)
        ok(attached() == [0] && frames() == [NSRect(x: 0, y: 0, width: 1200, height: 800)], "one pane fills the stage")
        ok(tabs.tab(ids[0])!.core.view.frame == NSRect(x: 16, y: 12, width: 1172, height: 776), "its terminal's place: \(tabs.tab(ids[0])!.core.view.frame)")
        stage.insertPane(tabID: ids[1], axis: .columns); tabs.select(ids[1]); wait(0.4)
        ok(attached() == [0, 1] && frames() == [NSRect(x: 0, y: 0, width: 594, height: 800), NSRect(x: 606, y: 0, width: 594, height: 800)], "two columns, 12 apart: \(frames())")
        ok(tabs.tab(ids[0])!.core.view.frame == NSRect(x: 16, y: 40, width: 566, height: 748), "under a header of 32: \(tabs.tab(ids[0])!.core.view.frame)")
        stage.insertPane(tabID: ids[2], axis: .rows); tabs.select(ids[2]); wait(0.4)
        ok(attached() == [0, 1, 2] && Set(frames().map(\.minY)) == [0], "a third along the same direction")
        stage.insertPane(tabID: ids[3], axis: .columns); tabs.select(ids[3]); wait(0.4)
        ok(attached() == [0, 1, 2, 3] && stage.isGrid && frames().allSatisfy { $0.width == 594 && $0.height == 394 }, "a fourth makes the grid: \(frames())")
        ok(stage.dropTarget(at: NSPoint(x: 300, y: 200), tabID: ids[4])?.zone == .replace, "a full stage takes another's place")
        _ = stage.closePane(at: 3); if let f = stage.focusedTabID { tabs.select(f) }
        wait(0.3)
        ok(attached() == [0, 1, 2] && tabs.tab(ids[3])?.core.isRunning == true, "closing a pane keeps its session")
        stage.detachAll()
        ok(attached().isEmpty, "a closed window: none attached")
        for t in tabs.tabs { t.core.terminate() }
        print(failed == 0 ? "ok: \(passed) live checks of today's look" : "\(failed) of \(passed + failed) failed")
        return failed == 0
    }
}

/// What the picture tool reads.
private struct Sample: Decodable {
    struct File: Decodable { var path: String; var add: Int; var del: Int }
    struct Ring: Decodable { var name: String; var crest: String; var used: Double; var standing: String }
    var key: String, title: String, project: String, branch: String?, lantern: String, shell: Bool, wants: Bool
    var voice: String, elapsed: Double?, files: [File], ahead: Int, context: Double?, account: Ring?
    var slip: String?, button: String?, sign: String?, short: String?
    /// Printed in its terminal as it is.
    var text: String
}

@MainActor private enum PanePictures {
    static func run(to folder: String, samples: String, dark: Bool, only: String?) {
        guard Look.akari, let data = FileManager.default.contents(atPath: samples), let all = try? JSONDecoder().decode([Sample].self, from: data) else { print("needs MOCHI_LOOK=akari and readable samples"); exit(2) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.finishLaunching()
        DT.registerFonts()
        let theme = dark ? "dark" : "light"
        func shot(_ name: String, _ w: CGFloat, _ h: CGFloat, _ keys: [[String]], focus: Int = 0, panel: Bool = false, _ then: (TerminalStage) -> Void = { _ in }) {
            guard only == nil || name.contains(only!) else { return }
            let picked = keys.map { $0.compactMap { k in all.first { $0.key == k } } }
            picture(folder + "/7-\(name)-\(theme).png", w, h, picked, focus, panel, then)
        }
        shot("one-1440", 1440, 900, [["s-queue"]], panel: true)
        shot("one-1000", 1000, 700, [["s-queue"]])
        shot("busy-1440", 1440, 900, [["p0", "p2"], ["p1", "p3"]])
        shot("busy-1000", 1000, 700, [["p0", "p2"], ["p1", "p3"]])
        shot("busy-1800", 1800, 1100, [["p0", "p2"], ["p1", "p3"]], panel: true)
        shot("three-1440", 1440, 900, [["p0"], ["p1"], ["s-csv"]])
        shot("two-1000", 1000, 700, [["s-csv"], ["s-sync"]], focus: 1)
        shot("paused-1000", 1000, 700, [["s-domain"]])
        shot("stopped-1000", 1000, 700, [["s-sync"]])
        shot("ended-1000", 1000, 700, [["ended"]])
        shot("shell-1000", 1000, 700, [["shell"]])
        shot("shell-hover-1000", 1000, 700, [["shell"]]) { s in
            let o = s.panes[0].blocksOverlay
            o.setHover(blockID: o.core?.commandBlocks.first { $0.failed }?.id)
        }
        shot("shell-long-1000", 1000, 700, [["shell"]]) { s in
            let o = s.panes[0].blocksOverlay
            o.core?.send("seq 1 60; ls /not/here\r")
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            if let tabs = s.lastTabs { s.apply(tabs: tabs, attached: false); s.apply(tabs: tabs, attached: true) }
            o.setHover(blockID: o.stickyBlockID)
        }
        shot("shell-beside-1440", 1440, 900, [["shell"], ["s-csv"]])
        shot("edited-1000", 1000, 700, [["s-csv"]]) { $0.panes[0].chrome.toggleEdited() }
        shot("find-1000", 1000, 700, [["s-csv"]]) { s in s.showFind(); s.panes[0].chrome.find?.text = "Export"; s.panes[0].chrome.find?.say("3 of 4") }
        shot("tools-1440", 1440, 900, [["p0", "p2"], ["p1", "p3"]]) { s in s.panes[1].chrome.head.pointerInside = true; s.panes[2].chrome.head.pointerInside = true }
        shot("drop-1440", 1440, 900, [["p0"], ["p1"]]) { s in s.tint(for: UUID(), at: NSPoint(x: s.bounds.width * 0.75, y: s.bounds.height * 0.9)) }
        exit(0)
    }

    private static func ansi(_ s: Sample) -> String { s.text }

    private static func picture(_ path: String, _ w: CGFloat, _ h: CGFloat, _ columns: [[Sample]], _ focus: Int, _ panel: Bool, _ then: (TerminalStage) -> Void) {
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        let desk = Desk(frame: NSRect(x: 0, y: 0, width: w, height: h))
        window.contentView = desk
        let stage = TerminalStage(emptyView: NSView()), tabs = TabsModel()
        let q = RoomAsk(window: NSSize(width: w, height: h), sideWidth: w < 1080 ? 264 : 284, panelWanted: panel, panelWidth: w >= 1600 ? 560 : w >= 1360 ? 518 : 400)
        stage.roomAsk = { q }
        stage.onFocusTab = { tabs.select($0) }
        let theme = DT.terminalTheme(for: NSApp.effectiveAppearance)
        var ids: [[UUID]] = []
        for (c, col) in columns.enumerated() {
            ids.append([])
            for s in col {
                let real = s.key == "shell"
                let tab = tabs.open(Launch(kind: .shell, cwd: NSTemporaryDirectory(), configDir: nil), account: nil, theme: theme)
                tab.poseAsClaude = !s.shell
                let file = NSTemporaryDirectory() + "akari-pane-\(tab.id.uuidString.prefix(8)).txt"
                if real {
                    tab.core.send("PROMPT='harbor %% '; clear\r")
                    // One at a time, as a person would: typed ahead, zsh marks the lines it had to break.
                    for (i, line) in s.text.split(separator: "\n").enumerated() {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5 + Double(i) * 0.3) { [weak core = tab.core] in MainActor.assumeIsolated { core?.send(line + "\r") } }
                    }
                } else {
                    try? ansi(s).write(toFile: file, atomically: true, encoding: .utf8)
                    tab.core.send("clear; cat '\(file)'; rm -f '\(file)'; read -rs\r")
                }
                var f = PaneFacts(id: tab.id, title: s.title, project: s.project, projectPath: "/tmp", branch: s.branch, lantern: LanternState(rawValue: s.lantern) ?? .idle, isShell: s.shell, wantsYou: s.wants, voice: s.voice)
                f.clock = s.elapsed.map { Date().addingTimeInterval(-$0) }
                f.files = s.files.map { .init(path: $0.path, added: $0.add, removed: $0.del) }
                f.counted = true; f.ahead = s.ahead; f.contextLeft = s.context
                f.account = s.account.map { .init(id: $0.name, name: $0.name, crest: $0.crest, used: CGFloat($0.used), standing: AccountStanding(rawValue: $0.standing) ?? .fine, says: $0.name) }
                f.slip = s.slip.map { PaneSlip(text: $0, button: s.button, action: s.button == nil ? nil : .goOn, sign: s.sign == "account" ? .account : s.sign == "stopped" ? .stopped : .none, short: s.short) }
                PaneKeeper.posed[tab.id] = f
                ids[c].append(tab.id)
            }
        }
        let grid = PaneGrid(ids), all = grid.panes
        tabs.select(all[focus])
        stage.apply(tabs: tabs, attached: false)
        stage.putGrid(StageGrid(grid: grid, focused: all[focus]))
        let room = stage.room(q)
        let work = MPaper(lift: .sheet, fill: .sheet)
        work.frame = room.sheet(q)
        desk.addSubview(work)
        stage.frame = work.bounds
        work.addSubview(stage)
        if room.panel {
            let p = MPaper(lift: .sheet, fill: .sheet)
            p.frame = NSRect(x: w - 8 - room.panelWidth, y: 8, width: room.panelWidth, height: h - 16)
            desk.addSubview(p)
        }
        window.orderFrontRegardless()
        desk.layoutSubtreeIfNeeded()
        stage.apply(tabs: tabs, attached: true)
        desk.layoutSubtreeIfNeeded()
        let terms = MainWindowController.terminalViews(in: desk)
        for t in terms { t.suspendsRenderingWhenNotVisible = false; try? t.setUseMetal(false) }
        // Until every one has printed its sample (a login shell can take seconds).
        let marks = Dictionary(uniqueKeysWithValues: zip(all, columns.flatMap { $0 }).map { ($0, $1.key == "shell" ? "2026\nharbor" : $1.wants && $1.lantern == "needs" ? "what to do instead" : "accept edits on") })
        let limit = Date().addingTimeInterval(15)
        repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) } while Date() < limit && !tabs.tabs.allSatisfy { t in marks[t.id].map { t.core.visibleText().contains($0) } ?? true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        // As when you come back to a session: every terminal is drawn whole again. (Off screen it may hold on to an old frame.)
        stage.apply(tabs: tabs, attached: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        stage.apply(tabs: tabs, attached: true)
        desk.layoutSubtreeIfNeeded()
        for t in terms { t.suspendsRenderingWhenNotVisible = false }
        // The samples are printed by a shell; Claude's own screen has no command blocks.
        for p in stage.panes { if let id = p.tabID, PaneKeeper.posed[id]?.isShell == false { p.blocksOverlay.isHidden = true } }
        then(stage)
        // Off screen SwiftTerm can be a frame behind after the first round (MainWindowSnapshot).
        for _ in 0..<3 {
            // A picture can't be read from a Metal layer, and Metal may have come on since.
            for t in terms where t.isUsingMetalRenderer { try? t.setUseMetal(false) }
            for t in terms { t.requestRedraw(); t.needsDisplay = true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            for t in terms { t.displayIfNeeded() }
        }
        desk.layoutSubtreeIfNeeded()
        capture(desk, stage, to: path)
        print(stage.debugDescription(tabs: tabs))
        print(path)
        for t in tabs.tabs { t.core.terminate() }
        window.orderOut(nil)
    }

    /// The window's views, then each terminal over them, then what floats over the terminals.
    private static func capture(_ root: NSView, _ stage: TerminalStage, to path: String) {
        let scale: CGFloat = 2, size = root.bounds.size
        func rep(_ v: NSView) -> NSBitmapImageRep? {
            guard let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width * scale), pixelsHigh: Int(v.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
            r.size = v.bounds.size
            v.cacheDisplay(in: v.bounds, to: r)
            return r
        }
        let floats = stage.panes.flatMap { p -> [NSView] in [p.chrome.slip, p.chrome.edited, p.chrome.find].compactMap { $0 } } + [stage.dropTint].compactMap { $0 }
        let marks = stage.panes.map(\.blocksOverlay).filter { !$0.isHidden }
        (floats + marks).forEach { $0.isHidden = true }
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let base = rep(root) else { return }
        out.size = size
        (floats + marks).forEach { $0.isHidden = false; $0.layoutSubtreeIfNeeded() }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        func at(_ v: NSView, _ r: NSRect) -> NSRect { let f = v.convert(r, to: root); return NSRect(x: f.minX, y: size.height - f.maxY, width: f.width, height: f.height) }
        base.draw(in: NSRect(origin: .zero, size: size))
        for t in MainWindowController.terminalViews(in: root) {
            t.nativeBackgroundColor.setFill()
            if let host = t.superview { at(host, host.bounds).fill() }
            rep(t)?.draw(in: at(t, t.bounds), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        // The commands' marks lie over the terminal.
        for o in marks { rep(o)?.draw(in: at(o, o.bounds), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil) }
        for f in floats {
            // Room for its shadow: drawn in a holder larger than itself.
            let m: CGFloat = 60, holder = Holder(frame: NSRect(x: 0, y: 0, width: f.bounds.width + m * 2, height: f.bounds.height + m * 2)), home = f.superview, was = f.frame
            holder.appearance = root.effectiveAppearance
            let place = at(f, f.bounds)
            holder.addSubview(f)
            f.frame = NSRect(x: m, y: m, width: was.width, height: was.height)
            holder.layoutSubtreeIfNeeded()
            rep(holder)?.draw(in: place.insetBy(dx: -m, dy: -m), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            home?.addSubview(f)
            f.frame = was
        }
        for p in stage.panes where p.chrome.edited != nil { rep(p.chrome.status)?.draw(in: at(p.chrome.status, p.chrome.status.bounds), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil) }
        NSGraphicsContext.restoreGraphicsState()
        try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private final class Holder: NSView { override var isFlipped: Bool { true } }
    private final class Desk: NSView, MGrounded {
        var ground: Ground? { nil }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { DT.desk.setFill(); bounds.fill() }
    }
}
#endif
