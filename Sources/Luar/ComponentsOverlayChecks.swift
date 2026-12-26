#if DEBUG
import AppKit

/// What floats over the window, in a window off every screen, as the window server composes it (dev builds).
///
///     MOCHI_LOOK=akari .build/debug/Luar --component-png overlays <file.png> --show <what> [--light] [--size 1440x900] [--back <picture of a window>]
///         toasts, toasts-fan, needs, done, undo, failed, long        the notices
///         ask, ask-command, ask-middle                               the question
///         menu, menu-low, menu-right, menu-pointer, menu-more        menus (menu-sheet: over a sheet)
///         sheet, second                                              a sheet, and its second card
///         opening:<0 to 1>                                           a sheet on its way out of its control
///         [--at x,y,w,h]                                             the control it comes from
///     … --component-png overlays <folder> --check                    movement, order, keyboard, focus, clocks
///     … --component-png overlays <folder> --clicks --debug-control   clicks on empty places (OverlayClicks.swift)
@MainActor enum OverlaySheet {
    static func run(to path: String, _ args: [String]) {
        guard Look.akari else { print("This shows the new look: run it with MOCHI_LOOK=akari."); exit(2) }
        func value(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        MOverlayPaint.forceDraw = false
        Calm.pretend = .full
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if args.contains("--clicks") { OverlayClicks.run(path) }
        if args.contains("--check") { OverlayChecks.run(path); return }
        let dark = !args.contains("--light")
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let wh = (value("--size") ?? "1440x900").split(separator: "x").compactMap { Double($0) }
        let at = value("--at")?.split(separator: ",").compactMap { Double($0) } ?? [24, 700, 264, 28]
        let stage = Stage(size: NSSize(width: wh[0], height: wh[1]), dark: dark, back: value("--back"))
        let control = stage.control(NSRect(x: at[0], y: at[1], width: at[2], height: at[3]))
        let show = value("--show") ?? "toasts"
        stage.wait(0.2)
        Demo.show(show, stage, control)
        if show.hasPrefix("opening") { stage.wait(0.15) } else { stage.wait(0.8) }
        stage.capture(path)
        exit(0)
    }

    final class Window: NSWindow {
        var pretendsKey = true
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { pretendsKey }
        override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
    }
    final class Root: NSView {
        var back: NSImage?
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            DT.desk.setFill(); bounds.fill()
            back?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    @MainActor final class Stage {
        let window: Window, root: Root
        init(size: NSSize, dark: Bool, back: String? = nil) {
            window = Window(contentRect: NSRect(x: -9000, y: -9000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            root = Root(frame: NSRect(origin: .zero, size: size))
            root.back = back.flatMap { NSImage(contentsOfFile: $0) }
            root.wantsLayer = true
            window.contentView = root
            window.orderFrontRegardless()
            MMotion.movesOffscreen = true
        }
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        /// Something to open from: nothing of its own when a picture lies behind.
        func control(_ r: NSRect) -> MButton {
            let b = MButton(root.back == nil ? "Usage" : "", style: root.back == nil ? .secondary : .ghost) {}
            b.frame = r
            root.addSubview(b)
            return b
        }
        func capture(_ path: String) {
            root.layoutSubtreeIfNeeded()
            CATransaction.flush()
            wait(0.05)
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
                  let shot = unsafeBitCast(f, to: Capture.self)(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue(),
                  let d = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]) else { print("no picture"); exit(1) }
            try? d.write(to: URL(fileURLWithPath: path))
            print("\(path) \(shot.width) x \(shot.height)")
        }
    }

    // MARK: Things to show (the prototype's words)

    @MainActor enum Demo {
        static func show(_ what: String, _ s: Stage, _ control: NSView) {
            let parts = what.split(separator: ":").map(String.init)
            func face(_ state: SessionFace.State, _ title: String, _ line: String) -> SessionFace {
                SessionFace(id: UUID(), title: title, state: state, line: line, since: Date(), subagents: 0, word: "")
            }
            // the drawings these two have in the prototype
            ProjectFaces.shared.choose("p-leaf", for: "/tmp/demo/fieldnotes")
            ProjectFaces.shared.choose("p-map", for: "/tmp/demo/harbor")
            func session(_ f: SessionFace, _ project: String, _ command: String? = nil) {
                var t = SessionNotices.toast(f, id: f.id, name: f.title, project: project.capitalized, path: "/tmp/demo/" + project, wants: f.wantsYou, text: "", command: command)
                t.action = ("Open", {}); t.open = {}
                Toasts.show(t, in: s.window)
            }
            switch parts[0] {
            case "toasts", "toasts-fan":
                session(face(.done, "Draft the field report", "The draft is ready to read"), "fieldnotes")
                s.wait(0.42)
                Toasts.undo("Session closed", "Export statements as CSV", in: s.window, undo: {})
                s.wait(0.42)
                session(face(.needs, "Fix the flaky tests", "Wants to run the browser tests"), "harbor", "npx playwright test --headed")
                if parts[0] == "toasts-fan" { s.wait(0.5); Toasts.stack(in: s.root)?.fan(true); Toasts.stack(in: s.root)?.cards.last?.showCross(true) }
            case "needs": session(face(.needs, "Fix the flaky tests", "Wants to run the browser tests"), "harbor", "npx playwright test --project=chromium tests/offline/queue.spec.ts --headed --repeat-each=20")
            case "done": session(face(.done, "Draft the field report", "The draft is ready to read, with three questions left open at the end of it for you"), "fieldnotes")
            case "undo": Toasts.undo("Session closed", "Export statements as CSV", in: s.window, undo: {})
            case "failed": Toasts.failed("Couldn’t merge", "The base branch was changed by somebody else", in: s.window)
            case "long": MToast.show("Something is running in this tab. Resume once it's back at the prompt.", symbol: "exclamationmark.triangle", in: s.window)
            case "ask": Ask.show(Ask.closing(.claudeWorking), from: control, onYes: { _ in })
            case "ask-command": Ask.show(Ask.closing(.command("npm run dev -- --port 5173 --host")), from: control, onYes: { _ in })
            case "ask-middle": Ask.show(Question(title: "Restart 3 sessions?", message: "Each ends and starts again in its own tab. Claude resumes its conversation.", yes: "Restart", destroys: false), from: nil, in: s.window, onYes: { _ in })
            case "menu", "menu-low", "menu-right": menu().present(from: control, at: nil, lit: true)
            case "menu-pointer": menu().present(from: control, at: control.convert(NSPoint(x: 90, y: 10), to: nil), lit: false)
            case "menu-more":
                let m = menu()
                m.present(from: control, at: nil, lit: true)
                s.wait(0.3)
                if case .row(let r) = m.items[5] { r.perform() }
            case "menu-sheet":
                let c = Content()
                MSheet.present(c, in: s.window, width: 640, name: "Usage", from: control)
                s.wait(0.4)
                menu().present(from: c.pick, at: nil, lit: true)
            case "sheet": MSheet.present(Content(), in: s.window, width: 860, name: "Usage", from: control)
            case "second":
                let sheet = MSheet.present(Content(), in: s.window, width: 860, name: "Usage", place: .palette, from: control)
                s.wait(0.4)
                sheet.step(to: Content(title: "Start in harbor"))
            case "opening":
                let l = s.root.layer!
                l.speed = 0; l.timeOffset = 0
                CATransaction.flush()
                MSheet.present(Content(), in: s.window, width: 860, name: "Usage", from: control)
                CATransaction.flush()
                s.wait(0.05)
                l.timeOffset = DT.Motion.sheet * (Double(parts.count > 1 ? parts[1] : "0.5") ?? 0.5)
                CATransaction.flush()
            default: print("nothing called \(what)"); exit(2)
            }
        }

        static func menu(_ picked: @escaping (String) -> Void = { _ in }) -> MMenu {
            func row(_ t: String, _ icon: String, _ key: String? = nil, off: Bool = false) -> MMenuRow {
                let m = MMenuRow(t, shortcut: key, enabled: !off) { picked(t) }
                m.leading = .view(MMenuRow.picture(icon, enabled: !off))
                return m
            }
            let more = row("New session on another account", "user")
            more.more = {
                MMenu([.header("New session on another account"), .row(MMenuRow("Work", checked: true) { picked("Work") }), .row(MMenuRow("Studio") { picked("Studio") }),
                       .row(MMenuRow("Personal", enabled: false))], width: 260)
            }
            return MMenu([.row(row("Review changes", "diff", "⌥⌘2")), .row(row("Split right…", "split", "⌘D")), .row(row("Split down…", "split", "⇧⌘D")), .separator,
                          .row(row("Rename…", "pencil", "⇧⌘R")), .row(more), .row(row("Copy branch name", "branch")), .row(row("Mark as unseen", "bell", off: true)), .separator,
                          .row(row("Open the project", "folder")), .row(row("Close session…", "close", "⌘W"))], width: 290)
        }

        /// Something like a sheet: a title, a sentence, rows, a control that opens a menu.
        final class Content: NSView {
            let title: MWords, line = MWords("Studio runs out at 4:02 pm. The others last until they reset.", font: DT.font(.body), color: DT.ink2)
            let pick = MButton("Work", style: .pick), close = MSheet.closeButton(), field = MTextField(placeholder: "Search")
            let rows: [MRow] = ["Work", "Studio", "Personal", "Spare"].map { MRow($0, detail: "38% used") {} }
            init(title t: String = "Studio runs out 18 minutes early") {
                title = MWords(t, font: DT.verdict())
                super.init(frame: .zero)
                pick.trailingSymbol = "chevron-down"
                for v in [title, line, pick, close, field] as [NSView] + rows { addSubview(v) }
            }
            required init?(coder: NSCoder) { fatalError() }
            override var isFlipped: Bool { true }
            override var fittingSize: NSSize { NSSize(width: frame.width, height: 460) }
            override func layout() {
                super.layout()
                let w = bounds.width
                title.frame = NSRect(x: 40, y: 40, width: w - 120, height: 34)
                line.frame = NSRect(x: 40, y: 82, width: w - 80, height: 18)
                close.frame = NSRect(x: w - 36, y: 8, width: 28, height: 28)
                field.frame = NSRect(x: 40, y: 124, width: 260, height: 32)
                pick.frame = NSRect(x: w - 40 - 84, y: 126, width: 84, height: 28)
                for (i, r) in rows.enumerated() { r.frame = NSRect(x: 32, y: 180 + CGFloat(i) * 40, width: w - 64, height: 36) }
            }
        }
    }
}

@MainActor private enum OverlayChecks {
    private static var failed = 0
    private static func check(_ ok: Bool, _ what: String) { print((ok ? "ok    " : "FAILED ") + what); if !ok { failed += 1 } }
    private static func moving(_ l: CALayer) -> Int { (l.animationKeys()?.count ?? 0) + (l.sublayers ?? []).reduce(0) { $0 + moving($1) } }

    private static func names(_ l: CALayer) -> [String] { (l.animationKeys() ?? []) + (l.sublayers ?? []).flatMap { names($0) } }

    static func run(_ folder: String) {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let s = OverlaySheet.Stage(size: NSSize(width: 1000, height: 700), dark: false), w = s.window, root = s.root
        // stands for the terminal: what the keyboard goes back to
        let field = MTextField(placeholder: "Terminal")
        field.frame = NSRect(x: 300, y: 40, width: 200, height: 32)
        root.addSubview(field)
        let control = s.control(NSRect(x: 40, y: 500, width: 120, height: 28))
        MFocus.returnToTerminal = { _ in field.focus() }
        field.focus()
        s.wait(0.3)
        func atHome() -> Bool { (w.firstResponder as? NSTextView)?.delegate as? NSView === field.field || w.firstResponder === field.field }
        func key(_ code: UInt16, _ chars: String = "", _ mods: NSEvent.ModifierFlags = []) {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                           characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
            w.firstResponder?.keyDown(with: e)
        }
        /// A window nobody can see soon stops hearing that animations ended.
        func settle(_ t: Double = 0.5) { s.wait(t) }

        // A sheet out of a control
        let content = OverlaySheet.Demo.Content()
        var closed = 0
        let sheet = MSheet.present(content, in: w, width: 640, name: "Usage", from: control) { closed += 1 }
        s.wait(0.03)
        let paper = sheet.surface.paper!, full = sheet.surface.cardRect
        let first = sheet.convert(paper.shown, from: sheet.surface)
        check(first.width < full.width * 0.8 && first.minX < 300, "a sheet grows from its control (\(Int(first.width)) of \(Int(full.width)) wide after a frame or two)")
        let page = content.superview!
        check(content.frame.size == full.size && page.frame.size == full.size, "for clicks and the keyboard its content stands in its place from the start")
        check(control.alphaValue == 1 && !control.isHidden, "the control stays where it is, under the veil")
        s.wait(0.05)
        let on = page.layer!.presentation()!, seen = page.superview!.layer!.presentation()!.bounds
        check(on.transform.m11 < 1 && abs(full.width * on.transform.m11 - seen.width) < 2 + seen.width * 0.5 && full.width * on.transform.m11 >= seen.width - 1 && full.height * on.transform.m11 >= seen.height - 1,
              "and is seen as large as the paper, never smaller (\(on.transform.m11) for \(seen.size))")
        settle()
        check(moving(root.layer!) == 0, "open, nothing moves \(names(root.layer!))")
        check(w.firstResponder === sheet, "the keyboard is in the sheet")
        content.field.focus()
        s.wait(0.05)
        check((w.firstResponder as? NSTextView)?.delegate as? NSView === content.field.field, "the keyboard is in its field")
        check(root.convert(content.bounds, from: content).minY >= 16, "at least 16 from the window's edge")
        field.focus()
        s.wait(0.05)
        check((w.firstResponder as? NSTextView)?.delegate as? NSView === content.field.field, "and comes back to where it was")
        check(!atHome(), "the keyboard can't go behind it")
        // half way back, and closed for good
        sheet.dismiss()
        check(atHome() && closed == 1, "closed: the keyboard is back at once")
        func hit(_ x: CGFloat, _ y: CGFloat) -> NSView? { root.hitTest(root.superview!.convert(NSPoint(x: x, y: y), from: root)) }
        check(hit(500, 350) === root, "and clicks go through")
        s.wait(0.06)
        let back = sheet.convert(paper.shown, from: sheet.surface)
        check(back.width < full.width && sheet.superview != nil, "it goes back the way it came (\(Int(back.width)))")
        settle()
        check(sheet.superview == nil && control.alphaValue == 1, "into the control, which is there again")

        // closed while it still opens
        let half = MSheet.present(OverlaySheet.Demo.Content(), in: w, width: 640, from: control)
        s.wait(0.05)
        half.dismiss()
        s.wait(0.12)
        check(half.superview == nil || half.surface.layer!.sublayers != nil, "turned round half way")
        settle(0.3)
        check(half.superview == nil && control.alphaValue == 1, "it is gone in as long as it had taken")

        // the person's +: opened again while the last one still goes back into it, by every way of closing
        for gap in [0.02, 0.06, 0.12] {
            for _ in 0..<2 { MSheet.present(OverlaySheet.Demo.Content(), in: w, width: 640, from: control); s.wait(0.1); MSheet.current?.dismiss(); s.wait(gap) }
            settle(0.5)
            check(control.alphaValue == 1 && !control.isHidden && control.layer?.presentation()?.opacity ?? 1 > 0.99 && control.layer?.mask == nil && MSheet.current == nil,
                  "opened twice, \(Int(gap * 1000)) ms after closing: the control is there afterwards (\(control.alphaValue))")
            control.alphaValue = 1
        }

        // one into the next
        let one = MSheet.present(OverlaySheet.Demo.Content(), in: w, width: 640, from: control)
        settle(0.35)
        let was = one.cardFrame()
        let two = MSheet.present(OverlaySheet.Demo.Content(title: "Accounts"), in: w, width: 860)
        check(one.isDismissed && MSheet.current === two && root.subviews.filter { ($0 as? MSheet)?.isDismissed == false }.count == 1, "one sheet at a time")
        s.wait(0.02)
        let start = two.convert(two.surface.paper!.shown, from: two.surface)
        check(start.width < 860 && start.width >= was.width - 1, "the next one's paper starts where the last one's was (\(Int(start.width)))")
        settle()
        check(one.superview == nil, "and the first one is gone")
        two.resize(width: 720)
        s.wait(0.03)
        check(two.cardFrame().width == 720 && two.surface.paper!.shown.width > 720, "another width: the paper goes there")
        settle(0.3)
        // Escape: the content first, then the second card, then the sheet
        var asked = 0
        two.onEscape = { asked += 1; return asked == 1 }
        key(53)
        check(asked == 1 && !two.isDismissed, "Escape is the content's first")
        two.step(to: OverlaySheet.Demo.Content(title: "Second"))
        settle(0.3)
        check(two.hasSecondCard && hit(500, 300)?.isDescendant(of: two) == true, "a second card")
        s.capture(folder + "/check-second.png")
        two.escape()
        check(!two.hasSecondCard && !two.isDismissed, "Escape takes the second card away")
        settle(0.3)
        two.escape()
        settle()
        check(MSheet.current == nil && control.alphaValue == 1 && atHome(), "then the sheet, into the control the first one came from")

        // by key
        let keyed = MSheet.present(OverlaySheet.Demo.Content(), in: w, width: 640, place: .palette, atOnce: true, stays: true)
        check(moving(keyed.layer!) == 0, "⌘K is there at once: nothing moves")
        check(keyed.cardFrame().minY == 77, "a tenth of the way down (\(keyed.cardFrame().minY))")
        keyed.dismiss()
        check(keyed.isHidden && keyed.superview != nil, "gone at once too, and it waits in the window")
        check(keyed.reopen(in: w, from: control, onDismiss: nil), "opened again by a click")
        s.wait(0.03)
        check(moving(keyed.layer!) > 0, "it grows from there")
        keyed.dismiss()
        settle()
        check(keyed.isHidden && control.alphaValue == 1, "and goes back")
        // closed with the second card up: by key, and by a click from half way out of its control
        func whole() -> Bool { !keyed.hasSecondCard && !keyed.surface.isHidden && CATransform3DIsIdentity(keyed.surface.layer!.transform) && keyed.content.superview?.isHidden == false }
        func cards() -> Int { keyed.subviews.filter { $0 is MPopupSurface }.count }
        for from in [nil, control] as [NSView?] {
            let how = from == nil ? "by key" : "by click"
            var told = 0
            _ = keyed.reopen(in: w, from: from, onDismiss: nil)
            settle(0.3)
            let inner = OverlaySheet.Demo.Content(title: "Second")
            keyed.step(to: inner) { told += 1 }
            settle(0.3)
            inner.field.focus()
            keyed.dismiss()
            check(atHome(), "\(how), closed with its second card up: the keyboard is back")
            if from != nil {
                s.wait(0.05)
                let c = keyed.subviews.compactMap { $0 as? MPopupSurface }.last!
                check(keyed.surface.isHidden && c.paper!.shown.width < c.cardRect.width, "the second card goes into the control, the first isn't seen (\(Int(c.paper!.shown.width)))")
            }
            settle()
            check(whole() && cards() == 1 && told == 0 && atHome() && control.alphaValue == 1, "\(how): only the first card is left, as it was")
            check(keyed.reopen(in: w, from: from, onDismiss: nil) && whole(), "\(how): it opens with its first card")
            settle(0.3)
            keyed.dismiss()
            settle(0.3)
        }
        keyed.removeFromSuperview()

        // Tooltips
        final class Foot: NSView, MTipSide { var tipSide = TipSide.above; override var isFlipped: Bool { true } }
        let foot = Foot(frame: NSRect(x: 0, y: 200, width: 1000, height: 100)), tipped = MIconButton("split", label: "Split") {}
        tipped.frame = NSRect(x: 500, y: 40, width: 28, height: 28)
        foot.addSubview(tipped); root.addSubview(foot)
        func tip() -> NSRect { root.subviews.compactMap { $0 as? MTip }.first?.frame ?? .zero }
        MTip.enter(tipped); s.wait(0.6)
        check(tip().maxY == 232, "a tooltip over its control where the place says so (\(tip()))")
        MTip.hide(); s.wait(0.5); foot.tipSide = .right; MTip.enter(tipped); s.wait(0.6)
        check(tip().minX == 536 && abs(tip().midY - 254) <= 1, "or beside it")
        MTip.hide(); s.wait(0.5); foot.tipSide = .below; MTip.enter(tipped); s.wait(0.6)
        check(tip().minY == 274, "else under it")
        MTip.hide(); foot.removeFromSuperview()

        // A question
        var answers: [String] = []
        func ask(_ q: Question? = nil) { Ask.show(q ?? Ask.closing(.claudeWorking), from: control, onNo: { answers.append("no") }, onYes: { answers.append($0 ? "yes, never again" : "yes") }) }
        ask()
        settle(0.3)
        let box = MAsk.current!, card = box.content as! MAsk.Card
        check(box.cardFrame().width == 272 && box.cardFrame().maxY < 500, "a question is 272 wide and stands over a control that has no room below (\(box.cardFrame()))")
        check(w.firstResponder === card.no, "the keyboard is on the safe answer")
        key(36, "\r")
        check(answers == ["no"] && MAsk.current == nil && atHome(), "Return: no, and the keyboard goes back")
        ask(); key(53)
        check(answers.last == "no" && answers.count == 2, "Escape: no")
        ask()
        let c2 = MAsk.current!.content as! MAsk.Card
        key(48, "\t")
        check(w.firstResponder === c2.yes, "Tab goes to the other button")
        key(48, "\t")
        check(w.firstResponder === c2.tick, "and round to the tick")
        key(49, " ")
        c2.yes.perform()
        check(answers.last == "yes, never again", "with the tick set, it is told")
        ask(); ask()
        check(answers.count == 4 && answers.last == "no" && root.subviews.filter { ($0 as? MAsk)?.isDismissed == false }.count == 1, "another question answers the first with no")
        MAsk.current?.clickedOutside()
        check(answers.count == 5, "a click outside: no")
        ask(Question(title: "Merge?", message: "", yes: "Merge", destroys: false)); key(36, "\r")
        check(answers.last == "yes", "Return is yes when nothing is lost")
        settle()

        // Menus
        var picked: [String] = []
        let menu = OverlaySheet.Demo.menu { picked.append($0) }
        menu.present(from: control, at: nil, lit: true)
        func lit(_ m: MMenu) -> [String] { m.items.compactMap { if case .row(let r) = $0, r.isHovered { return r.title }; return nil } }
        check(lit(menu) == ["Review changes"], "a menu opens with its first row lit")
        check(MPopover.current!.cardFrame().maxY == 495, "5 over its control when there is no room below (\(MPopover.current!.cardFrame()))")
        key(125); key(125); check(lit(menu) == ["Split down…"], "arrows move")
        key(8, "c"); check(lit(menu) == ["Copy branch name"], "a letter goes to the next row that begins with it")
        key(8, "c"); check(lit(menu) == ["Close session…"], "and to the one after")
        key(125); check(lit(menu) == ["Review changes"], "round to the first")
        key(45, "n"); key(124)
        let sub = MPopover.current?.content as? MMenu
        check(sub != nil && sub !== menu && lit(sub!) == ["Work"], "right arrow opens a row's choices, the chosen one lit")
        key(125); key(36, "\r")
        check(picked == ["Studio"] && MPopover.current == nil && atHome(), "Return picks and the keyboard goes back")
        let point = OverlaySheet.Demo.menu()
        point.present(from: control, at: NSPoint(x: 980, y: 690), lit: false)
        let f = MPopover.current!.cardFrame()
        check(f.maxX <= 992 && f.minY >= 8 && lit(point).isEmpty, "at the pointer, never outside the window (\(f))")
        key(48, "\t"); check(MPopover.current == nil, "Tab closes it")
        settle()

        // Pressed through accessibility (VoiceOver, Voice Control) its button opens it, closes it and opens it again.
        let chooser = MButton("Studio", style: .pick)
        chooser.trailingSymbol = "chevron-down"
        chooser.frame = NSRect(x: 300, y: 300, width: 100, height: 28)
        chooser.onClick = { [weak chooser] in if let chooser { MMenu([.row(MMenuRow("Studio") {}), .row(MMenuRow("Work") {})]).present(from: chooser) } }
        root.addSubview(chooser)
        func press() { _ = chooser.accessibilityPerformPress(); s.wait(0.1) }
        press(); check(MPopover.current != nil, "an accessibility press opens a menu")
        press(); check(MPopover.current == nil, "another one closes it")
        settle(); press(); check(MPopover.current != nil, "and the next opens it again")
        MPopover.current?.dismiss(); settle(); chooser.removeFromSuperview()

        // Notices
        field.focus()
        var ends: [String] = []
        func undo(_ n: String, _ key: String? = nil) { Toasts.undo(n, "", key: key, in: w, undo: { ends.append(n + " undone") }, kept: { ends.append(n + " kept") }) }
        undo("a")
        let stack = Toasts.stack(in: root)!
        check(atHome(), "a notice doesn't take the keyboard")
        check(stack.cards[0].frame.maxX == 976 && stack.cards[0].frame.maxY == 652, "24 from the right, 48 from the bottom")
        stack.cards[0].body0?.perform()
        check(ends.isEmpty, "its button is deaf at first")
        s.wait(0.55)
        stack.cards[0].body0?.perform()
        check(ends == ["a undone"] && stack.cards.isEmpty, "then it undoes")
        settle()
        undo("b"); undo("c", "k"); undo("d", "k")
        check(stack.cards.map(\.toast.title) == ["d", "b"] && ends.last == "c kept", "one per key")
        var plain = Toast("e"); plain.seconds = 0.6
        Toasts.show(plain, in: w)
        check(stack.cards.map(\.toast.title) == ["d", "b", "e"], "a plain one goes behind an Undo that is still running")
        stack.fan(true)
        settle(1)
        check(stack.cards.count == 3, "pointed at, no clock runs")
        s.capture(folder + "/check-fan.png")
        check(stack.cards[1].frame.maxY == stack.cards[0].frame.minY - 8, "and they stand on each other")
        let over = stack.cards[2]
        check(hit(over.frame.midX, over.frame.midY).map { $0.isDescendant(of: over) } == true, "each can be clicked")
        stack.fan(false)
        settle(2.2)
        check(stack.cards.count == 2, "then the short one goes after its last 1.8 seconds")
        // over a sheet, under a menu
        let under = MSheet.present(OverlaySheet.Demo.Content(), in: w, width: 860, from: control)
        settle(0.3)
        check(root.subviews.firstIndex(of: under)! < root.subviews.firstIndex(of: stack)!, "a sheet opens under them")
        let m2 = OverlaySheet.Demo.menu()
        m2.present(from: control, at: nil, lit: true)
        check(root.subviews.firstIndex(of: stack)! < root.subviews.firstIndex(of: MPopover.current!)!, "a menu over them")
        MPopover.current?.dismiss()
        under.dismiss()
        Toasts.settle("k")
        check(ends.last == "d kept" && stack.cards.map(\.toast.title) == ["b"], "settled elsewhere: it leaves")
        for i in 0..<6 { undo("n\(i)") }
        check(stack.cards.count == 5 && ends.contains("b kept"), "five at most, the oldest goes and is told")
        Toasts.settleAll()
        check(stack.cards.isEmpty && ends.filter { $0.hasPrefix("n") }.count == 6, "quitting ends them all, each told once")
        // Several closed one after the other, and the pointer happens to lie where the notices come up: each has its six
        // seconds and none waits for another. Only somebody who moves there holds them.
        settle()
        let real = Film.pointer
        Film.pointer = root.convert(NSPoint(x: 850, y: 630), to: nil); Hover.ask(in: w, .moved)
        let from = Date(); var gone: [TimeInterval] = []
        for i in 0..<3 { Toasts.undo("t\(i)", "", in: w, undo: {}, kept: { gone.append(Date().timeIntervalSince(from)) }); s.wait(0.4); Hover.ask(in: w, .changed) }
        let later = Toasts.stack(in: root)!
        check(!later.isFanned && later.cards.count == 3, "a pointer that lay there first holds nothing")
        s.wait(7)
        check(gone.count == 3 && gone.allSatisfy { $0 < 7.4 }, "after six seconds each is over (\(gone.map { ($0 * 10).rounded() / 10 }))")
        Toasts.undo("held", "", in: w, undo: {}, kept: { gone.append(0) }); s.wait(0.3)
        Film.pointer = root.convert(NSPoint(x: 846, y: 628), to: nil); Hover.ask(in: w, .moved); s.wait(0.1)
        check(Toasts.stack(in: root)?.isFanned == true, "moved there, the pointer holds it")
        s.wait(6.5)
        check(gone.count == 3, "for as long as it stays")
        Film.pointer = real; Hover.ask(in: w, .moved); s.wait(0.1)
        Toasts.settleAll(); settle()
        check(Toasts.split("Couldn't merge: gh failed.") == ("Couldn't merge", "Gh failed") && Toasts.split("Copied path") == ("Copied path", "")
              && Toasts.split("Waiting for “x” to answer. The session starts when it does.") == ("Waiting for “x” to answer", "The session starts when it does"), "one string becomes a title and a line")

        // Still
        settle(0.6)
        Calm.pretend = .reduced
        let calm = MSheet.present(OverlaySheet.Demo.Content(), in: w, width: 640, from: control)
        s.wait(0.03)
        check(calm.surface.paper!.shown == calm.surface.cardRect, "Movement reduced: a sheet only fades")
        calm.dismiss()
        settle()
        w.makeFirstResponder(nil)       // a caret blinks
        s.wait(0.1)
        check(MSheet.current == nil && moving(root.layer!) == 0, "at rest: no animation on any layer \(names(root.layer!)) \(MSheet.current == nil)")
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        let c0 = Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6
        s.wait(2)
        getrusage(RUSAGE_SELF, &u)
        let used = (Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 - c0) / 2 * 100
        check(used < 0.5, String(format: "at rest: %.2f%% processor", used))
        print(failed == 0 ? "all fine" : "\(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}

#if !MOCHI_LEAN
/// `MOCHI_LOOK=akari .build/debug/Luar --term-selftest overlays-live --debug-control`: today's sheets in the new host, in
/// the app's own window, far off screen. A plain shell in a made-up folder. `MOCHI_OVERLAY_SHOTS=<folder>` keeps pictures.
@MainActor enum OverlayLive {
    static func run(_ check: (String, Bool, [String: Any]) -> Void) async -> Bool {
        guard Look.akari, MainWindowController.isTestInstance, !AppCopy.isInstalled else { check("needs MOCHI_LOOK=akari and --debug-control", false, [:]); return false }
        func wait(_ s: Double, _ done: () -> Bool = { false }) async {
            let end = Date().addingTimeInterval(s)
            while !done(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        let base = TurnChanges.normalize(NSTemporaryDirectory() + "akari-overlays-\(getpid())"), fm = FileManager.default
        defer { try? fm.removeItem(atPath: base) }
        try? fm.createDirectory(atPath: base + "/harbor", withIntermediateDirectories: true)
        MOverlayPaint.forceDraw = false
        MMotion.movesOffscreen = true
        Calm.pretend = .full
        let wc = MainWindowController.shared
        guard let w = wc.window as? MochiWindow, let root = w.contentView else { return false }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -9000, y: -9000, width: 1440, height: 900), display: false)
        wc.isOpen = true
        w.orderFrontRegardless()
        await wait(0.5)
        let id = wc.openTab(Launch(kind: .shell, cwd: base + "/harbor", configDir: nil), account: nil)
        wc.select(id)
        let core = wc.tabs.tab(id)?.core as? SwiftTermCore
        await wait(10) { core?.shellPid ?? 0 > 0 }
        await wait(1)
        core?.focus()
        let terminal = w.firstResponder
        check("live-terminal-has-the-keyboard", terminal is MochiTerminalView, ["got": String(describing: terminal)])
        let shots = ProcessInfo.processInfo.environment["MOCHI_OVERLAY_SHOTS"]
        func shoot(_ name: String) {
            guard let shots else { return }
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
                  let i = unsafeBitCast(f, to: Capture.self)(.null, 8, UInt32(w.windowNumber), 1)?.takeRetainedValue() else { return }
            try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shots + "/" + name + ".png"))
        }
        // Something small in the window to open them from.
        let control = MButton("Open", style: .secondary) {}
        control.frame = NSRect(x: 40, y: 600, width: 60, height: 28)
        root.addSubview(control)
        wc.prewarmLauncher()
        wc.parkLauncher()
        await wait(0.5)
        var times: [String: String] = [:]
        for name in ["launcher", "usage", "activity", "settings", "accounts", "newproject", "project"] {
            func open(_ v: NSView?) {
                switch name {
                case "newproject": wc.showNewProject(from: v)
                case "project": wc.showProjectHome(base + "/harbor", from: v)
                default: wc.presentSheet(name, from: v)
                }
            }
            for v in [nil, control] as [NSView?] {
                let how = v == nil ? "key" : "click", t = CACurrentMediaTime()
                open(v)
                root.layoutSubtreeIfNeeded()
                w.displayIfNeeded()
                let ms = (CACurrentMediaTime() - t) * 1000
                times[name + " " + how] = String(format: "%.0f ms", ms)
                guard let sheet = MSheet.current, let paper = sheet.surface.paper else { check("live-\(name)-\(how)", false, ["sheet": "none"]); continue }
                let full = sheet.cardFrame()
                if v != nil { check("live-\(name)-grows", control.alphaValue == 1 && sheet.convert(paper.shown, from: sheet.surface).width <= full.width, [:]) }
                await wait(0.5)
                let b = sheet.bounds
                check("live-\(name)-\(how)", wc.sheetID != nil && full.minY >= 16 && full.maxY <= b.height - 16 && full.minX >= 16 && abs(full.midX - b.midX) <= 1,
                      ["frame": "\(full)", "in": "\(b.size)"])
                var inside = false
                if let f = w.firstResponder as? NSView { inside = f === sheet || ((f as? NSTextView)?.delegate as? NSView ?? f).isDescendant(of: sheet) }
                check("live-\(name)-\(how)-has-the-keyboard", inside, ["got": String(describing: w.firstResponder)])
                if v != nil { shoot(name) }
                if name == "launcher", v == nil { check("live-palette-stands-at-a-tenth", abs(full.minY - min(max(b.height * 0.11, 28), 110)) < 1, ["y": full.minY]) }
                sheet.escape()
                if !sheet.isDismissed { sheet.dismiss() }
                await wait(0.02)
                check("live-\(name)-\(how)-gives-it-back", w.firstResponder === terminal && wc.sheetID == nil && !wc.hasOverlay, ["got": String(describing: w.firstResponder)])
                // It goes back into its control for sheetOut, and is gone right after.
                func gone() -> Bool { MSheet.current == nil && control.alphaValue == 1 && (sheet.superview == nil || sheet.isHidden) }
                let since = CACurrentMediaTime()
                await wait(DT.Motion.sheetOut + 0.3, gone)
                check("live-\(name)-\(how)-is-gone", gone(), ["after": String(format: "%.2f s", CACurrentMediaTime() - since)])
            }
        }
        check("live-times", true, times)
        check("live-palette-still-parked", wc.launcherSheet != nil && wc.launcherSheet?.sheet.isHidden == true, [:])

        // From one to the next, ⌘K included, without a moment of none.
        wc.showLauncher(from: control); await wait(0.4)
        let first = MSheet.current
        wc.presentSheet("usage", from: nil); await wait(0.05)
        check("live-palette-into-usage", wc.sheetID == "usage" && wc.launcher == nil && MSheet.current !== first && root.subviews.filter { ($0 as? MSheet)?.isDismissed == false }.count == 1, [:])
        await wait(0.4)
        wc.showLauncher(); await wait(0.3)
        check("live-usage-into-palette", wc.sheetID == "launcher" && wc.launcher != nil && MSheet.current === first, [:])
        wc.showLauncher(resume: base + "/harbor"); await wait(0.3)
        check("live-palette-into-past-sessions", wc.sheetID?.hasPrefix("resume:") == true && wc.launcher != nil, ["id": wc.sheetID ?? "none"])
        wc.dismissSheet(); await wait(0.4)
        check("live-back-in-the-terminal", w.firstResponder === terminal && !wc.hasOverlay,
              ["got": String(describing: w.firstResponder), "launcher": wc.launcher != nil, "sheet": wc.sheetID ?? "none"])

        // The question, with a command that really runs.
        guard let tab = wc.tabs.tab(id) else { return false }
        var closed = 0
        Ask.beforeClosing(tab, from: control) { closed += 1 }
        check("live-an-idle-shell-closes-at-once", closed == 1 && MAsk.current == nil, ["busy": String(describing: CloseCheck.busy(tab))])
        core?.send("sleep 60\r")
        await wait(5) { CloseCheck.busy(tab) != nil }
        Ask.beforeClosing(tab, from: control) { closed += 1 }
        await wait(0.4)
        check("live-a-busy-one-asks", closed == 1 && MAsk.current?.question.message.contains("sleep 60") == true, ["says": MAsk.current?.question.message ?? "nothing"])
        shoot("ask")
        MAsk.current?.answer(true)
        check("live-and-closes-on-yes", closed == 2 && w.firstResponder === terminal, [:])

        // Notices, old and new.
        MToast.show("Copied path", symbol: "checkmark.circle", in: w)
        Toasts.undo("Session closed", "Export statements as CSV", undo: {}, kept: { closed += 1 })
        await wait(0.4)
        check("live-notices", Toasts.debug(press: false) == "Session closed / Export statements as CSV\nCopied path" && w.firstResponder === terminal, ["got": Toasts.debug(press: false)])
        shoot("notices")
        await wait(8) { closed == 3 }
        check("live-kept-after-six-seconds", closed == 3, [:])

        wc.tabs.close(id)
        control.removeFromSuperview()
        w.orderOut(nil)
        await wait(1)
        return true
    }
}
#endif
#endif
