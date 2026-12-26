#if DEBUG
import AppKit

/// The films of everything that floats, and of buttons and choices (Film.swift says how to run them).
@MainActor enum OverlayFilms {
    static var all: [Film.Scene] { sheets + flash + palette + small + controls + DropFilms.all }

    private static func scene(_ name: String, _ says: String, _ run: @escaping @MainActor (Film, MainWindowController) -> Void) -> Film.Scene {
        Film.Scene(name, says, stage: .app) { f in run(f, f.wc) }
    }
    private static func find<V: NSView>(_ type: V.Type, in root: NSView?, _ ok: (V) -> Bool) -> V? {
        guard let root else { return nil }
        if let v = root as? V, ok(v) { return v }
        for s in root.subviews { if let v = find(type, in: s, ok) { return v } }
        return nil
    }
    private static func button(_ f: Film, _ name: String) -> MIconButton? {
        find(MIconButton.self, in: (f.wc?.desk?.sidebar) ?? f.root) { $0.accessibilityText?.hasPrefix(name) == true && !$0.isHidden }
    }
    private static func key(_ f: Film, _ code: UInt16, _ chars: String = "", _ mods: NSEvent.ModifierFlags = []) {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: f.window.windowNumber, context: nil,
                                       characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
        f.window.firstResponder?.keyDown(with: e)
    }
    private static func escape(_ f: Film) { MSheet.current?.escape() }
    private static func followSheet(_ f: Film) {
        f.followPaper("the paper") { MSheet.current?.surface.paper }
        f.followPaper("what is on it") { MSheet.current?.content }
    }
    /// How a control has to look when nothing is over it any more: there, in full, where it belongs, hovered when the pointer is on it.
    /// The buttons of a heading in the sidebar are pale until you point at it (`SideHeading`): away from the pointer that is how they rest.
    private static func whole(_ f: Film, _ v: NSView?, _ what: String, hovered: Bool? = nil) {
        guard let v, v.window != nil else { return f.expect("\(what): the control is there", false, "gone from the window") }
        let p = v.layer?.presentation()
        let ofHeading = find(SideHeading.self, in: f.wc?.desk?.sidebar) { h in h.others.contains { $0 === v } } != nil
        let rests = v.alphaValue == 1 || ofHeading && abs(v.alphaValue - 0.55) < 0.001 && (v as? MInteractiveView)?.isHovered == false
        f.expect("\(what): the control is there", rests && !v.isHiddenOrHasHiddenAncestor && abs(CGFloat(p?.opacity ?? Float(v.alphaValue)) - v.alphaValue) < 0.01 && v.layer?.mask == nil, "alpha \(v.alphaValue), \(p?.opacity ?? -1), hidden \(v.isHiddenOrHasHiddenAncestor)")
        if let hovered, let b = v as? MInteractiveView { f.expect("\(what): \(hovered ? "lit, the pointer is on it" : "not lit")", b.isHovered == hovered) }
        f.expect("\(what): no sheet is left", MSheet.current == nil)
    }

    /// What still moves, for looking into it.
    private static func moving(_ l: CALayer?) -> [String] {
        guard let l, !l.isHidden else { return [] }
        return (l.animationKeys() ?? []).map { "\($0) on \(l.delegate.map { "\(type(of: $0))" } ?? "a layer")" } + (l.sublayers ?? []).flatMap(moving)
    }
    /// The prototype's day in the sidebar, so that there is something to open from.
    private static func fill(_ f: Film) {
        f.wc.desk?.sample = SideSample.make(busy: false)
        // as in the app a moment after its window came up; LUAR_FILM_COLD=1: as it would be without that
        if ProcessInfo.processInfo.environment["LUAR_FILM_COLD"] == nil { _ = SheetWarmup.now(f.wc) }
        f.settle()
    }

    // MARK: Sheets

    private static let sheets: [Film.Scene] = [
        scene("sheet-plus", "New project out of the + beside Projects, and back") { f, wc in
            fill(f)
            guard let plus = button(f, "New project") else { return f.fault("no +") }
            f.crop = NSRect(x: 0, y: 0, width: 1060, height: 760)
            followSheet(f)
            f.point(at: plus); f.settle()
            f.take("opens", for: 0.65) { f.click(plus) }
            f.take("Escape, the pointer still on the +", for: 0.6, at: ProcessInfo.processInfo.environment["LUAR_FILM_NAMES"] == nil ? [] : [(0.27, { print(moving(f.window.contentView?.layer)) })]) { escape(f) }
            whole(f, plus, "Escape", hovered: true)
            f.click(plus); f.settle()
            f.take("the close button", for: 0.6) { if let x = find(MIconButton.self, in: MSheet.current, { $0.accessibilityText?.hasPrefix("Close") == true }) { f.click(x) } }
            whole(f, plus, "the close button", hovered: false)
            f.click(plus); f.settle()
            f.take("a click outside", for: 0.6) { f.click(f.window.contentView!, NSPoint(x: 330, y: 60)) }
            whole(f, plus, "a click outside", hovered: false)
            f.take("closed half way out", for: 0.6, at: [(0.07, { escape(f) })]) { f.click(plus) }
            whole(f, plus, "closed half way", hovered: true)
            f.take("opened again half way back", for: 0.65, at: [(0.35, { escape(f) }), (0.42, { f.click(plus) })]) { f.click(plus) }
            f.take("and closed, the pointer leaving and coming back", for: 0.6, at: [(0.04, { f.point(at: nil) }), (0.09, { f.point(at: plus) })]) { escape(f) }
            whole(f, plus, "opened twice", hovered: true)
            f.take("a double click", for: 0.65, at: [(0.12, { f.click(plus, clicks: 2) })]) { f.click(plus) }
            f.expect("a double click opens it", MSheet.current != nil)
            escape(f); f.settle(); whole(f, plus, "clicked twice")
        },
        scene("sheet-row", "A project's + and ⋯ on hover: what they opened goes back though they are gone") { f, wc in
            fill(f)
            guard let row = wc.desk?.sidebar.list.rows.first(where: { $0.key.hasPrefix("p:") })?.value as? SideProjectRow else { return f.fault("no row") }
            f.crop = NSRect(x: 0, y: 0, width: 1060, height: 760)
            followSheet(f)
            f.point(at: row); f.settle()
            guard let new = find(MIconButton.self, in: row, { $0.accessibilityText?.hasPrefix("New session") == true }) else { return f.fault("no + in the row") }
            f.take("opens from the row's +", for: 0.65) { f.point(at: new); wc.showNewProject(from: new) }
            f.point(at: nil)
            f.take("back, the pointer elsewhere", for: 0.6) { escape(f) }
            f.expect("the row's + is not left behind", !row.showsActs || row.isHovered)
            f.point(at: row); f.settle()
            if let new = find(MIconButton.self, in: row, { $0.accessibilityText?.hasPrefix("New session") == true }) { wc.showNewProject(from: new) }
            f.settle(); f.point(at: row)
            f.take("back, the pointer on the row", for: 0.6) { escape(f) }
            f.settle()
            f.expect("its buttons are there", find(MIconButton.self, in: row, { $0.accessibilityText?.hasPrefix("New session") == true }).map { !$0.isHiddenOrHasHiddenAncestor && $0.alphaValue == 1 } == true)
        },
    ] + [("usage", "Usage"), ("activity", "Activity"), ("settings", "Settings"), ("accounts", "Accounts"), ("newproject", "New project")].map { id, title in
        scene("sheet-" + id, "\(title): by a click, by key, and back") { f, wc in
            fill(f)
            guard let from = button(f, "Settings") ?? button(f, "New project") else { return f.fault("nothing to open it from") }
            f.crop = nil
            followSheet(f)
            @MainActor func open(_ v: NSView?) { if id == "newproject" { wc.showNewProject(from: v) } else { wc.presentSheet(id, from: v) } }
            f.take("the first time, by a click", for: 0.6) { open(from) }
            f.take("closes", for: 0.6) { escape(f); if MSheet.current != nil { MSheet.current?.dismiss() } }
            f.take("the second time", for: 0.65, again: { MSheet.current?.dismiss() }) { open(from) }
            MSheet.current?.dismiss(); f.settle()
            f.take("by key", for: 0.65, again: { MSheet.current?.dismiss() }) { open(nil) }
            f.take("closes by key", for: 0.35) { MSheet.current?.dismiss() }
            whole(f, from, title)
        }
    } + [
        scene("sheet-back", "Settings into Accounts, back again, and closed") { f, wc in
            fill(f)
            guard let from = button(f, "Settings") else { return f.fault("no Settings button") }
            followSheet(f)
            wc.presentSheet("settings", from: from); f.settle()
            f.take("Settings into Accounts", for: 0.65) { wc.presentSheet("accounts", filter: nil, inside: true) }
            f.take("back to Settings", for: 0.65) { MSheet.current?.backForChecks?.perform() }
            f.take("into Accounts, turned round on the way", for: 0.8, at: [(0.12, { MSheet.current?.backForChecks?.perform() })]) { wc.presentSheet("accounts", filter: nil, inside: true) }
            f.take("closes into the button Settings came from", for: 0.6) { MSheet.current?.dismiss() }
            whole(f, from, "after going there and back")
        },
        scene("sheet-next", "One sheet into the next, and into ⌘K") { f, wc in
            fill(f)
            guard let from = button(f, "Settings") else { return f.fault("no Settings button") }
            followSheet(f)
            wc.presentSheet("usage", from: from); f.settle()
            f.take("Usage into Accounts", for: 0.65) { wc.presentSheet("accounts") }
            f.take("into Settings before it is there", for: 0.65, at: [(0.08, { wc.presentSheet("settings") })]) { wc.presentSheet("usage") }
            f.take("into ⌘K, by key", for: 0.6) { wc.showLauncher() }
            f.take("⌘K into Activity", for: 0.65) { wc.presentSheet("activity") }
            f.take("closes into the control the first one came from", for: 0.6) { MSheet.current?.dismiss() }
            whole(f, from, "from sheet to sheet")
        },
        scene("sheet-height", "Pages of Settings: another height, another strip") { f, wc in
            fill(f)
            wc.showSettings(.general); f.settle()
            followSheet(f)
            f.follow("the close button") { find(MIconButton.self, in: MSheet.current, { $0.accessibilityText?.hasPrefix("Close") == true }) }
            @MainActor func to(_ t: SettingsTab) { (wc.currentPage as? SettingsSheet)?.show(t) }
            f.take("General to Performance", for: 0.6) { to(.performance) }
            f.take("to Appearance", for: 0.6) { to(.appearance) }
            f.take("two pages on in a hurry", for: 0.6, at: [(0.06, { to(.shortcuts) })]) { to(.awake) }
        },
    ]

    /// Twenty times each: `Luar --film flash`.
    private static let flash: [Film.Scene] = [
        scene("flash", "Nothing is seen whole before it has grown, twenty openings of each") { f, wc in
            fill(f)
            guard let from = button(f, "Settings") ?? button(f, "New project") else { return f.fault("nothing to open it from") }
            f.crop = NSRect(x: 0, y: 0, width: 1440, height: 900)
            for id in ["settings", "usage", "accounts", "newproject"] {
                f.again(id, { MSheet.current?.surface.paper }, open: { if id == "newproject" { wc.showNewProject(from: from) } else { wc.presentSheet(id, from: from) } }, close: { MSheet.current?.dismiss() })
            }
            f.settle()
            f.again("settings by key", times: 8, { MSheet.current?.surface.paper }, open: { wc.presentSheet("settings", from: nil) }, close: { MSheet.current?.dismiss() })
            f.settle()
            f.again("a menu", { MPopover.current?.surface }, open: { OverlaySheet.Demo.menu().present(from: from, at: nil, lit: true) }, close: { MPopover.current?.dismiss() })
        },
    ]

    // MARK: ⌘K

    private static let palette: [Film.Scene] = [
        scene("palette", "⌘K by key, by click, its second step") { f, wc in
            fill(f)
            wc.prewarmLauncher(); wc.parkLauncher(); f.wait(0.6)
            guard let from = wc.desk?.sidebar.top.search else { return f.fault("no Search in the sidebar") }
            f.followPaper("the paper") { MSheet.current?.surface.paper }
            f.take("by key", for: 0.35) { wc.showLauncher() }
            f.take("⌘K again", for: 0.35) { wc.showLauncher() }
            f.take("typed into", for: 0.35) { wc.showLauncher(); wc.launcher?.type("harbor") }
            f.forget()
            f.take("the second step", for: 0.65) { key2(wc) }
            f.take("back to the first", for: 0.6) { MSheet.current?.escape() }
            f.take("there and back in a hurry", for: 0.65, at: [(0.07, { MSheet.current?.escape() })]) { key2(wc) }
            MSheet.current?.dismiss(); f.settle()
            f.take("by a click", for: 0.65) { f.click(from) }
            f.take("closes", for: 0.6) { MSheet.current?.dismiss() }
            whole(f, from, "⌘K by a click")
            f.click(from); f.wait(0.3); wc.launcher?.type("harbor"); f.wait(0.2); key2(wc); f.settle()
            f.take("closes with the second card up", for: 0.6) { MSheet.current?.dismiss() }
            whole(f, from, "⌘K with its second card")
        },
    ]
    private static func key2(_ wc: MainWindowController) {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else { return }
        _ = wc.launcher?.palette?.shortcut(e)
    }

    // MARK: Menus, questions, tips, notices

    private static func stand(_ f: Film, _ r: NSRect, _ v: NSView) { v.frame = r; f.root.addSubview(v) }
    private static let small: [Film.Scene] = [
        Film.Scene("menu", "A menu, its choices, closed and opened in a hurry", stage: .empty(NSSize(width: 520, height: 460))) { f in
            let b = MButton("More", style: .secondary)
            stand(f, NSRect(x: 40, y: 30, width: 70, height: 28), b)
            b.onClick = { OverlaySheet.Demo.menu().present(from: b, at: nil, lit: true) }
            f.follow("the button") { b }
            f.followPaper("the menu") { MPopover.current?.surface }
            f.take("opens") { f.click(b) }
            f.take("closes") { MPopover.current?.dismiss() }
            f.take("closed half way", for: 0.35, at: [(0.05, { MPopover.current?.dismiss() })]) { f.click(b) }
            f.take("twice in a hurry", for: 0.35, at: [(0.05, { MPopover.current?.dismiss() }), (0.09, { f.click(b) })]) { f.click(b) }
            f.take("a row's choices", for: 0.35) { if let m = MPopover.current?.content as? MMenu, case .row(let r) = m.items[5] { r.perform() } }
            f.take("picked", for: 0.35) { if let m = MPopover.current?.content as? MMenu, case .row(let r) = m.items[2] { r.perform() } }
        },
        Film.Scene("question", "A question at its control", stage: .empty(NSSize(width: 520, height: 360))) { f in
            let b = MIconButton("close", label: "Close session")
            stand(f, NSRect(x: 60, y: 40, width: 28, height: 28), b)
            b.onClick = { Ask.show(Ask.closing(.claudeWorking), from: b, onYes: { _ in }) }
            f.follow("the button") { b }
            f.followPaper("the question") { MAsk.current?.surface }
            f.take("asks") { f.click(b) }
            f.take("no") { MAsk.current?.answer(false) }
            f.take("answered while it opens", for: 0.35, at: [(0.06, { MAsk.current?.answer(false) })]) { f.click(b) }
            f.take("another one in its place", for: 0.6, at: [(0.2, { Ask.show(Question(title: "Merge into main?", message: "Four commits.", yes: "Merge", destroys: false), from: b, onYes: { _ in }) })]) { f.click(b) }
        },
        Film.Scene("popover", "The menu bar's card", stage: .empty(NSSize(width: 480, height: 620))) { f in
            let m = PopoverPanel.around, card = PopoverCard(PopoverPictures.days[1].1, isLow: false), sheet = PopoverSheet(card)
            stand(f, NSRect(x: 54 - m.left, y: 20 - m.top, width: PopoverCard.width + m.left + m.right, height: card.height + m.top + m.bottom), sheet)
            sheet.isHidden = true
            f.followPaper("the card") { sheet.isHidden ? nil : sheet }
            @MainActor func open(_ on: Bool) { if on { sheet.isHidden = false; sheet.open(true) } else { sheet.open(false) { sheet.isHidden = true } } }
            f.take("opens") { open(true) }
            f.take("closes") { open(false) }
            f.take("closed half way", for: 0.6, at: [(0.06, { open(false) })]) { open(true) }
        },
        Film.Scene("passes", "Accounts: another pass, in a hurry, turned over", stage: .empty(NSSize(width: 1240, height: 760))) { f in
            let b = MIconButton("settings", label: "Accounts"), v = PassesView(), facts = PassSamples.make(busy: false, 4), hands = PassSamples.Hands(facts, v)
            stand(f, NSRect(x: 20, y: 720, width: 28, height: 28), b)
            f.followPaper("the paper") { MSheet.current?.surface.paper }
            f.take("opens", for: 0.6) { MSheet.present(SheetBox(content: v) { min(PassesView.height, $0) }, in: f.window, width: PassesView.width(facts.count), name: "Accounts", from: b) }
            f.forget()
            f.follow("Work", changes: true) { v.passes.first { $0.id == "work" } }
            f.follow("Studio", changes: true) { v.passes.first { $0.id == "studio" } }
            f.take("another pass", for: 0.6) { v.open("studio") }
            f.take("two in a hurry", for: 0.6, at: [(0.09, { v.open("work") })]) { v.open("personal") }
            f.take("turned over", for: 0.6) { v.turn() }
            f.take("back, and over again half way", for: 0.6, at: [(0.12, { v.turn() })]) { v.turn() }
            f.forget()
            f.take("closes", for: 0.6) { MSheet.current?.dismiss() }
            withExtendedLifetime(hands) {}
        },
        Film.Scene("tip", "Tooltips: the first, along to the next, away", stage: .empty(NSSize(width: 520, height: 140))) { f in
            let bs = [("split", "Split (⌘\\)"), ("more", "More"), ("panel", "Show the side panel (⌥⌘B)")].enumerated().map { i, t in
                let b = MIconButton(t.0, label: t.1) {}
                stand(f, NSRect(x: 120 + CGFloat(i) * 60, y: 40, width: 28, height: 28), b)
                return b
            }
            f.follow("the tip", mayLeave: true) { (f.root.subviews.first { $0 is MTip } as? MTip)?.ground0 }
            f.settle(); f.point(at: bs[0]); f.wait(0.44)
            f.take("rested on the first", for: 0.35) {}
            f.take("along to the next two", for: 0.65, at: [(0.12, { f.point(at: bs[2]) })]) { f.point(at: bs[1]) }
            f.take("away", for: 0.6) { f.point(at: nil) }
            f.point(at: bs[0]); f.wait(0.8)
            f.take("away and at once to another", for: 0.65, at: [(0.12, { f.point(at: bs[1]) })]) { f.point(at: nil) }
        },
        Film.Scene("toast", "Notices: one, three, fanned out, away", stage: .empty(NSSize(width: 460, height: 360))) { f in
            var n = 0
            @MainActor func show(_ key: String? = nil) { n += 1; Toasts.undo("Session closed", "Number \(n), Export statements as CSV", key: key, in: f.window, undo: {}) }
            @MainActor func stack() -> ToastStack? { Toasts.stack(in: f.root) }
            f.followAll { Dictionary((stack()?.cards ?? []).map { ($0.toast.detail, $0.paper0) }, uniquingKeysWith: { a, _ in a }) }
            f.take("the first", for: 0.65) { show() }
            f.take("two more, 80 ms apart", for: 0.65, at: [(0.08, { show() })]) { show() }
            f.take("fans out", for: 0.6) { stack()?.fan(true) }
            f.take("and back, turned round", for: 0.65, at: [(0.08, { stack()?.fan(true) }), (0.16, { stack()?.fan(false) })]) { stack()?.fan(false) }
            f.take("the front one goes", for: 0.65) { if let c = stack()?.cards.first { stack()?.end(c, .dismissed) } }
            f.take("gone while the next arrives", for: 0.65, at: [(0.05, { if let c = stack()?.cards.last { stack()?.end(c, .dismissed) } })]) { show("k") }
            f.take("other words for the same", for: 0.6) { show("k") }
            f.take("all", for: 0.65) { stack()?.cards.forEach { stack()?.end($0, .dismissed) } }
        },
    ]

    // MARK: Buttons and choices

    private static let controls: [Film.Scene] = [
        Film.Scene("button", "Hover, press, let go beside it, off, focus", stage: .empty(NSSize(width: 420, height: 90))) { f in
            let a = MButton("Create project", style: .primary) {}, b = MButton("Cancel", style: .secondary) {}, c = MButton("Later", style: .ghost) {}, d = MIconButton("plus", label: "New") {}
            var x: CGFloat = 20
            for v in [a, b, c, d] as [NSView] { let s = v.intrinsicContentSize; stand(f, NSRect(x: x, y: 30, width: s.width, height: s.height), v); x += s.width + 16 }
            for (n, v) in [("primary", a), ("secondary", b), ("ghost", c), ("icon", d)] as [(String, NSView)] { f.follow(n) { v } }
            for (n, v) in [("primary", a), ("secondary", b), ("ghost", c), ("icon", d)] as [(String, MInteractiveView)] {
                f.take("\(n): over it, pressed, let go", for: 0.35, at: [(0.18, { f.press(v) }), (0.36, { f.release() })]) { f.point(at: v) }
            }
            f.take("pressed, let go beside it", for: 0.35, at: [(0.12, { f.drag(0, 60) }), (0.2, { f.release(); f.hover() })]) { f.press(a) }
            f.expect("it is itself again", !a.isPressed && !a.isHovered)
            f.take("off and on", for: 0.3, at: [(0.2, { a.isEnabled = true; d.isEnabled = true })]) { a.isEnabled = false; d.isEnabled = false }
        },
        Film.Scene("choice", "A switch, a tick, a choice of three", stage: .empty(NSSize(width: 460, height: 90))) { f in
            let t = MToggle(isOn: false, label: "Keep awake"), k = MCheckbox(label: "Don’t ask again"), s = MSegmented(["Light", "Dark", "Same as macOS"])
            var x: CGFloat = 20
            for v in [t, k, s] as [NSView] { let z = v.intrinsicContentSize; stand(f, NSRect(x: x, y: 30, width: z.width, height: z.height), v); x += z.width + 24 }
            f.root.layoutSubtreeIfNeeded(); f.wait(0.2)
            f.follow("the piece of paper", mayLeave: true) { s.subviews.first }
            f.take("the switch, on", for: 0.35, at: [(0.12, { f.release() })]) { f.press(t) }
            f.take("off, and on before it is", for: 0.35, at: [(0.06, { t.perform() })]) { t.perform() }
            f.take("the tick", for: 0.3) { f.click(k) }
            f.take("from the first to the third", for: 0.35) { f.click(s.segment(2)) }
            f.take("to the second and back in a hurry", for: 0.35, at: [(0.06, { f.click(s.segment(2)) })]) { f.click(s.segment(1)) }
        },
    ]
}
#endif
