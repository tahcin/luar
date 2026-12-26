#if DEBUG
import AppKit

// The other half of `--every-command`: everything on a surface that looks as if it could be pressed is found, brought into
// sight and clicked where it stands, each time on the surface as it opens. Afterwards something must be different: words on
// screen, a switch, a menu, a sheet, the keyboard's place, or something was asked of macOS. A menu that comes up has each of
// its lines pressed as well. A control that is off must say why. Nobody has to list the controls, so a new one is tried too.
//
//   MOCHI_LOOK=akari Luar --every-command press            every surface; press-settings, press-home, ... one of them
//   MOCHI_LOOK=akari Luar --every-command rows             the names of all rows end before their buttons (RowRoom.swift)
@MainActor
enum EverySweep {
    typealias C = EveryCommand

    enum Surface: String, CaseIterable {
        case home, project, header, overview, changes, files, preview, tasks, pull
        case settings1, settings2, settings3, accounts, usage, activity, newproject, palette, steps, sidebar, inbox, rail, menubar
    }

    /// Pressed on purpose without anything to see: what, and why that is right. Matched at the start of its signature.
    private static let quiet: [(String, String)] = [
        ("MRow ●", "the page that is already open"),
        ("Segment", "the choice that is already made"),
        ("SettingsCard ●", "the choice that is already made"),
        ("TourLamp ●", "the lantern that is already looked at"),
        ("TourTarget ●", "the stop where one is"),
        ("ChangeRow ●", "the file that is already shown"),
        ("Tab ●", "the page that is already open"),
    ]

    private static var wc: MainWindowController { C.wc }
    private static var w: MochiWindow { C.window }

    // MARK: The surfaces

    private struct Stage { let open: () -> Void; let root: () -> NSView? }
    private static func stages(_ s: Surface) -> [(String, Stage)] {
        func panel(_ id: String, _ more: @escaping () -> Void = {}) -> Stage {
            Stage(open: { C.put(.one); if wc.pane.sidePanel.currentId != id { wc.openPanelPage(id) }; wc.updateInspector(); more(); C.wait(0.35) }, root: { wc.panelOpen ? wc.pane.sidePanel.view : nil })
        }
        func sheet(_ id: String, _ more: @escaping () -> Void = {}) -> Stage {
            Stage(open: { C.put(.one); wc.presentSheet(id); C.wait(0.15); more() }, root: { wc.currentPage?.viewController.view ?? w.contentView.flatMap { HoverWalk.find(MSheet.self, in: $0) } })
        }
        func settings(_ t: [SettingsTab]) -> [(String, Stage)] {
            t.map { t in ("settings › " + t.rawValue, Stage(open: { C.put(.one); MochiSettings.resetEverything(); MochiSettings.theme = .light; wc.showSettings(t, row: nil); C.wait(0.15) },
                                                            root: { (wc.currentPage as? SettingsSheet)?.viewController.view })) }
        }
        switch s {
        case .home: return [("Home", Stage(open: { C.put(.home) }, root: { wc.akari?.page?.view }))]
        case .project: return [("the project's page", Stage(open: { C.put(.project); C.wait(0.3) }, root: { wc.akari?.page?.view }))]
        case .header: return [("a session's header and bar", Stage(open: { C.put(.panes) }, root: { wc.stage }))]
        case .overview: return [("Overview", panel("details"))]
        case .changes: return [("Changes", panel("diff") { (wc.pane.sidePanel.page("diff") as? ChangesPage)?.showAllForChecks(); C.wait(5) { C.words(wc.pane.sidePanel.view).contains { $0.contains("readme.md") } } })]
        case .files: return [("Files", panel("files") { C.wait(3) { C.words(wc.pane.sidePanel.view).contains { $0.contains("readme.md") } } })]
        case .preview: return [("Preview", panel("preview") { wc.showInPanel(URL(fileURLWithPath: EveryWorld.harbor + "/readme.md")); C.wait(0.4) })]
        case .tasks: return [("Tasks", panel("tasks"))]
        case .pull: return [("Pull request", panel("pr") { C.wait(0.5) })]
        case .settings1: return settings([.general, .appearance, .sessions])
        case .settings2: return settings([.notifications, .shortcuts, .awake, .performance])
        case .settings3: return settings([.config, .advanced, .story])
        case .accounts: return [("Accounts", sheet("accounts"))]
        case .usage: return [("Usage", sheet("usage"))]
        case .activity: return [("Activity", sheet("activity"))]
        case .newproject: return [("New project", Stage(open: { C.put(.one); wc.newProject(nil); C.wait(0.15) }, root: { w.contentView.flatMap { HoverWalk.find(NewProjectPage.self, in: $0) } }))]
        case .palette: return [("⌘K", Stage(open: { C.put(.one); wc.showLauncher(); C.wait(0.2) }, root: { wc.launcher }))]
        case .steps: return [("First steps", Stage(open: { C.put(.one); Welcome.show(); C.wait(0.3) }, root: { TourView.current }))]
        case .sidebar: return [("the sidebar", Stage(open: { C.put(.panes); C.wait(0.1) }, root: { wc.akari?.sidebar }))]
        case .inbox: return [("the inbox", Stage(open: { C.put(.panes); MochiSettings.sidebarIsInbox = true; C.wait(0.1) }, root: { wc.akari?.sidebar }))]
        case .rail: return [("the folded sidebar", Stage(open: { C.put(.panes); wc.setSidebarOpen(false); C.wait(0.1) }, root: { wc.akari?.sidebar }))]
        case .menubar: return []
        }
    }

    /// Every place of a surface: its name, what opens it, and what is on it (`rows`).
    static func places(_ s: Surface) -> [(String, () -> Void, () -> NSView?)] { stages(s).map { ($0.0, $0.1.open, $0.1.root) } }
    static func aim(_ v: NSView?) { point(v) }

    static func play(_ s: Surface) {
        if s == .menubar { EveryPopover.play(); return }
        for (name, stage) in stages(s) { sweep(name, stage) }
    }

    // MARK: Finding

    private struct Thing { let name: String; let find: () -> MInteractiveView?; let hover: String? }

    /// What it is, in words that are the same the next time the surface opens.
    private static func signature(_ v: MInteractiveView) -> String {
        let t = (v as? MRow)?.title ?? (v as? MButton)?.title ?? ""
        let words = [t, v.accessibilityText ?? "", t.isEmpty && (v.accessibilityText ?? "").isEmpty ? C.words(v).joined(separator: " ").prefix(50).description : ""].filter { !$0.isEmpty }
        return "\(type(of: v)) \(v.isSelected ? "● " : "")\(Set(words).sorted().joined(separator: ", "))".replacingOccurrences(of: #"\d+ ?[smhd]\b|now|\d\d:\d\d"#, with: "#", options: .regularExpression)
    }
    private static func pressable(_ root: NSView) -> [MInteractiveView] {
        var all: [MInteractiveView] = []
        HoverWalk.all(MInteractiveView.self, in: root, &all)
        return all.filter { v in v.window != nil && v.bounds.width > 1 && v.bounds.height > 1 && (v.isActionable || !v.isEnabled) && v.effectiveAlpha > 0.05 }
    }
    private static func point(_ v: NSView?) {
        Film.pointer = v.map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) } ?? NSPoint(x: -100, y: -100)
        Hover.ask(in: w, .moved)
        C.wait(0.03)
    }
    private static func named(_ list: [MInteractiveView]) -> [(String, MInteractiveView)] {
        var seen: [String: Int] = [:]
        return list.map { v in let s = signature(v), n = seen[s, default: 0]; seen[s] = n + 1; return (n == 0 ? s : "\(s) (\(n + 1))", v) }
    }

    // MARK: Pressing

    /// All there is to see: the look without what only opens on the way, and every word in the window.
    static func sight() -> C.Sight {
        var l = C.look()
        l["all words"] = w.contentView.map { C.words($0).joined(separator: "¶") } ?? ""
        l["things"] = w.contentView.map { v in var a: [NSView] = []; HoverWalk.all(NSView.self, in: v, &a); return String(a.filter { !($0 is NSVisualEffectView) }.count) } ?? ""
        return l
    }
    private static func changed(_ a: C.Sight, _ b: C.Sight) -> Bool { a != b }

    /// What changes by the menu closing alone.
    private static let passing = ["menu", "all words", "things", "keyboard", "field", "chosen"]

    enum Hit { case clicked, covered(String), away }
    /// Brought into sight and clicked in its middle, as a hand would.
    static func click(_ v: NSView, right: Bool = false) -> Hit {
        if let s = v.enclosingScrollView, let d = s.documentView, !v.visibleRect.contains(v.bounds) {
            d.scrollToVisible(v.convert(v.bounds, to: d).insetBy(dx: 0, dy: -20)); C.wait(0.05)
        }
        // (a view that doesn't clip counts as visible beyond its own bounds)
        let r = v.visibleRect.intersection(v.bounds)
        guard r.width > 0, r.height > 0 else { return .away }
        point(v)
        let p = v.convert(NSPoint(x: r.midX, y: r.midY), to: nil), h = w.contentView!.frame.height
        let hit = R5UI.hit(p.x, h - p.y, w)
        // (a row of a table takes its clicks through the table)
        guard let hit, hit === v || hit.isDescendant(of: v) || hit is NSTableRowView && v.isDescendant(of: hit) else { return .covered(hit.map { "\(type(of: $0)) \($0.accessibilityLabel() ?? "")" } ?? "nothing") }
        R5UI.direct(p.x, h - p.y, w, clicks: 1, mods: [], right: right)
        return .clicked
    }

    private static func sweep(_ name: String, _ s: Stage) {
        s.open(); point(nil)
        guard let root = s.root() else { C.check("\(name) opens", false); return }
        if let i = CommandLine.arguments.firstIndex(of: "--shots") { _ = MainWindowController.capture(w, to: CommandLine.arguments[i + 1] + "/press-\(name.filter { $0.isLetter }).png") }
        var things: [Thing] = [], off: [(String, String)] = [], places: [String: Int] = [:], kinds: [String: MInteractiveView.Type] = [:]
        func again(_ key: String, _ hover: String?) -> MInteractiveView? {
            guard let root = s.root() else { return nil }
            if let hover { guard let r = named(pressable(root)).first(where: { $0.0 == hover })?.1 else { return nil }; point(r) }
            let now = named(pressable(root))
            // a choice that was made changes the button's words: then the one in its place
            return now.first { $0.0 == key }?.1 ?? places[key].flatMap { i in now.indices.contains(i) && type(of: now[i].1) == kinds[key]! ? now[i].1 : nil }
        }
        let first = named(pressable(root))
        for (i, f) in first.enumerated() { places[f.0] = i; kinds[f.0] = type(of: f.1) }
        for (key, v) in first {
            if !v.isEnabled { if (v.disabledReason ?? v.toolTip ?? "").isEmpty { off.append((key, "")) }; continue }
            things.append(Thing(name: key, find: { again(key, nil) }, hover: nil))
        }
        // what only comes under the pointer
        let known = Set(first.map(\.0))
        var more = Set<String>()
        for (key, v) in first where v is MRow {
            guard v.window != nil else { continue }
            point(v)
            guard let root = s.root() else { continue }
            for (k, x) in named(pressable(root)) where !known.contains(k) && x.isDescendant(of: v) && more.insert(k).inserted { things.append(Thing(name: k, find: { again(k, key) }, hover: key)) }
        }
        point(nil)
        // One that is off says why, beside it or as its tip.
        C.check("\(name): what is off says why", off.isEmpty, off.map(\.0).joined(separator: ", "))
        // And a press on it is answered at once, with that or with something better.
        for (key, v) in first where !v.isEnabled && !(v.disabledReason ?? v.toolTip ?? "").isEmpty {
            s.open(); point(nil); MTip.hide(); C.wait(0.05)
            guard let v = v.window != nil && !v.isEnabled ? v : again(key, nil), !v.isEnabled else { continue }
            let was = sight()
            guard case .clicked = click(v) else { continue }
            C.check("\(name): \(key) is off, and a press says why at once", MTip.said?.over === v || changed(was, sight()), "silence")
            MTip.hide()
        }
        if first.contains(where: { !$0.1.isEnabled }) { s.open(); point(nil) }
        print("\(name): \(things.count) things to press")
        for t in things {
            s.open()
            guard let v = t.find() else { if C.says { print("     \(name): \(t.name) isn't there every time") }; continue }
            press("\(name): \(t.name)", v, s, t)
        }
        // The same with the right button on every row: a menu, or it does nothing at all like the rest of macOS.
        for (key, v) in first where v is MRow {
            s.open()
            guard v.window != nil || again(key, nil) != nil, let v = again(key, nil) else { continue }
            if case .clicked = click(v, right: true) { C.wait(0.12); if let m = MPopover.current?.content as? MMenu { lines("\(name): right click on \(key)", m) { s.open(); if let v = again(key, nil) { _ = click(v, right: true); C.wait(0.12) } } } }
        }
        C.calm()
    }

    private static func press(_ what: String, _ v: MInteractiveView, _ s: Stage, _ t: Thing) {
        let was = sight()
        switch click(v) {
        case .covered(let by): C.check("\(what) can be clicked", false, "\(by) lies over it"); return
        case .away: C.check("\(what) can be brought into sight", false); return
        case .clicked: break
        }
        var now = was
        C.wait(0.9) { now = sight(); return changed(was, now) }
        let calm = quiet.first { t.name.hasPrefix($0.0) } != nil || (v as? PassView)?.isOpen == true
        C.check("\(what) does something", changed(was, now) || calm, "nothing changed")
        if C.says, changed(was, now) { print("       " + C.diff(was, now).prefix(260)) }
        if let m = MPopover.current?.content as? MMenu, was["menu"] != now["menu"] {
            lines(what, m) { s.open(); if let v = t.find() { _ = click(v); C.wait(0.12) } }
        }
    }

    /// Each line of an open menu, the menu opened anew every time.
    private static func lines(_ what: String, _ m: MMenu, _ open: () -> Void) {
        func rows(_ m: MMenu) -> [MMenuRow] { m.items.compactMap { if case .row(let r) = $0 { return r }; return nil } }
        let all = rows(m).map { (title: $0.title, on: $0.isEnabled, chosen: $0.isChecked, why: $0.toolTip ?? $0.detail ?? "") }
        for (i, r) in all.enumerated() {
            if !r.on { C.check("\(what) › \(r.title) is off and says why", !r.why.isEmpty); continue }
            open()
            guard let m = MPopover.current?.content as? MMenu, let row = rows(m).first(where: { $0.title == r.title }) ?? rows(m)[at: i] else { C.check("\(what) opens its menu each time", false); return }
            var was = sight(); for k in passing { was[k] = "" }
            let before = w.contentView.map { v -> String in MPopover.current?.isHidden = true; defer { MPopover.current?.isHidden = false }; return C.words(v).joined(separator: "¶") } ?? ""
            row.perform()
            var now = was
            func seen() -> Bool {
                now = sight()
                let words = now["all words"]
                for k in passing where k != "menu" { now[k] = "" }
                return changed(was, now) || (MPopover.current == nil && words != before)
            }
            C.wait(1.2, seen)
            C.check("\(what) › \(r.title) does something", seen() || r.chosen, "nothing changed")
            if C.says { print("       " + C.diff(was, now).prefix(260)) }
        }
    }
}

private extension Array { subscript(at i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
private extension NSView {
    var effectiveAlpha: CGFloat { var a = alphaValue, v = superview; while let u = v { a *= u.alphaValue; v = u.superview }; return a }
}

/// The menu bar's popover: its card, and the menu its lantern opens with the right button.
@MainActor enum EveryPopover {
    static func play() {
        typealias C = EveryCommand
        C.put(.asking)
        guard let store = MainWindowController.store else { C.check("there is a store", false); return }
        // The menu, line by line
        let titles = PopoverMenu.make(store).items.filter { !$0.isSeparatorItem }.map(\.title)
        for t in titles {
            C.put(.one)
            guard let i = PopoverMenu.make(store).items.first(where: { $0.title == t }), let act = i.action else { continue }
            var was = EverySweep.sight(); was["menu tick"] = "\(i.state.rawValue)"
            _ = i.target?.perform(act)
            var now = was
            C.wait(1.5) { now = EverySweep.sight(); now["menu tick"] = "\(PopoverMenu.make(store).items.first { $0.title == t }?.state.rawValue ?? -1)"; return was != now }
            C.check("the lantern's menu › \(t) does something", was != now || t.hasPrefix("Open Luar"), "nothing changed")
            if C.says { print("       " + C.diff(was, now).prefix(260)) }
            if t.contains("folders in Terminal") { _ = PopoverMenu.make(store).items.first { $0.title == t }?.target?.perform(act) }
        }
        C.calm()

        // The card, with a session that asks, one that works and two accounts
        let w = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: PopoverCard.width, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        func card() -> PopoverCard {
            C.put(.asking)
            C.tell(C.b, "busy"); C.wait(3) { C.b.map { C.state($0) == "working" } ?? false }
            let c = PopoverCard(PopoverFacts.gather(store), isLow: false)
            c.onAct = { [weak c] a, from in PopoverPanel.does(a, from, store, c) { closed += 1 } }
            c.frame = NSRect(x: 0, y: 0, width: PopoverCard.width, height: c.height)
            w.contentView = c
            w.orderBack(nil)
            c.layoutSubtreeIfNeeded()
            return c
        }
        var closed = 0
        func things(_ c: PopoverCard) -> [MInteractiveView] { var a: [MInteractiveView] = []; HoverWalk.all(MInteractiveView.self, in: c, &a); return a.filter { $0.isActionable && $0.bounds.width > 1 } }
        let names = things(card()).map { "\(type(of: $0)) \($0.accessibilityText ?? ($0 as? MButton)?.title ?? "")" }
        print("the popover: \(names.count) things to press")
        for (i, name) in names.enumerated() {
            let c = card(), all = things(c)
            guard all.indices.contains(i) else { continue }
            guard all[i].isEnabled else { C.check("the popover: \(name) is off and says why", !(all[i].disabledReason ?? "").isEmpty); continue }
            // with the window closed, so that opening it is something to see
            C.window.performClose(nil); C.wait(0.05)
            let was = EverySweep.sight(), said = C.words(c), n = closed
            all[i].perform()
            C.wait(1.5) { EverySweep.sight() != was || C.words(c) != said }
            let now = EverySweep.sight()
            C.check("the popover: \(name) does something", now != was || C.words(c) != said, closed > n ? "it only closed" : "nothing changed")
            if C.says { print("       " + C.diff(was, now).prefix(260)) }
        }
        w.orderOut(nil)
        C.calm()
    }
}
#endif
