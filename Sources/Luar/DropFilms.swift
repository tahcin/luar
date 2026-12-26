#if DEBUG
import AppKit

/// Everything that opens a menu, pressed the way people press, and
/// looked at after it has closed ("why does it stay highlighted?").
///
///     MOCHI_LOOK=akari MOCHI_SUPPORT_DIR=<scratch> CFFIXED_USER_HOME=<scratch> Luar --film drop-\* --debug-control --to <folder>
///
/// `drop-press-*` count the presses after which no menu stands. `drop-lights` compares every light in the window with how it
/// was before the menu opened. `MOCHI_DROP_ALL=1`: every control in every way (half an hour); without it the kinds that differ
/// get everything and the others the ways that matter most. `MOCHI_DROP_SAY=1` names each press without a menu.
@MainActor enum DropFilms {
    static let everything = ProcessInfo.processInfo.environment["MOCHI_DROP_ALL"] == "1"
    static let all: [Film.Scene] = [home, app, spots, lights, samples, moves, draws]

    // MARK: What opens a menu

    typealias Control = (name: String, find: @MainActor () -> MInteractiveView?, anew: (@MainActor () -> Void)?)

    static func name(_ v: NSView) -> String {
        let s = (v as? MIconButton)?.accessibilityText ?? (v as? MRow)?.title ?? (v as? MInteractiveView)?.accessibilityText ?? (v as? MButton)?.title ?? "\(type(of: v))"
        return String(s.prefix(30))
    }
    /// By how it looks, not by what it says of itself.
    static func looksLikeOne(_ v: MInteractiveView) -> Bool {
        if v.opensMenu || v.accessibilityRoleValue == .popUpButton { return true }
        if let b = v as? MButton { return b.style == .pick || b.trailingSymbol?.hasPrefix("chevron") == true && b.trailingSymbol?.contains("down") == true }
        if let b = v as? MIconButton { return b.symbol == "more" || b.symbol == "ellipsis" }
        return false
    }
    static func dropdowns(in v: NSView) -> [MInteractiveView] {
        var every: [MInteractiveView] = []
        HoverWalk.all(MInteractiveView.self, in: v, &every)
        // (a page of Settings that waits or is on its way out takes no clicks)
        return every.filter { looksLikeOne($0) && !$0.isShutAway && $0.isEnabled && $0.onClick != nil && !$0.isHiddenOrHasHiddenAncestor && $0.visibleRect.height > 8 }
    }
    private static func controls(_ root: NSView, anew: (@MainActor () -> Void)? = nil) -> [Control] {
        dropdowns(in: root).map { v in
            let n = name(v)
            guard anew != nil else { return (n, { [weak v] in v }, nil) }
            return (n, { [weak root] in root.flatMap { dropdowns(in: $0).first { name($0) == n } } }, anew)
        }
    }

    // MARK: Pressing

    @MainActor final class Count {
        let f: Film
        private var walk: HoverWalk
        var table: [(way: String, presses: Int, none: Int)] = []
        init(_ f: Film) { self.f = f; walk = HoverWalk(f) }
        func any(_ n: Int) -> Int { walk.next(n) }

        var isOpen: Bool { MPopover.current != nil }
        func shut() { MPopover.current?.dismiss(); f.wait(0.25) }

        func note(_ way: String, _ opened: Bool) {
            if let i = table.firstIndex(where: { $0.way == way }) { table[i].presses += 1; table[i].none += opened ? 0 : 1 } else { table.append((way, 1, opened ? 0 : 1)) }
        }
        func scroll(_ by: Int32, phase: Int64, momentum: Int64 = 0) {
            guard let w = f.window.contentView, let p = Film.pointer, let c = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: by, wheel2: 0, wheel3: 0) else { return }
            c.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            c.setIntegerValueField(CGEventField(rawValue: 99)!, value: phase)       // kCGScrollWheelEventScrollPhase
            c.setIntegerValueField(CGEventField(rawValue: 123)!, value: momentum)   // kCGScrollWheelEventMomentumPhase
            c.location = CGPoint(x: -20000, y: -20000)
            // (a scroll view off every screen can't take one)
            if let e = NSEvent(cgEvent: c), let h = w.hitTest(w.superview?.convert(p, from: nil) ?? p) as? MOverlayHost { h.scrollWheel(with: e) }
        }

        func press(_ c: Control, whole: Bool = true) {
            guard let first = c.find() else { return f.fault("\(c.name): not there") }
            if first.enclosingScrollView != nil { first.scrollToVisible(first.bounds); f.wait(0.02) }
            func spot(_ v: NSView) -> NSPoint { NSPoint(x: v.bounds.minX + 1 + CGFloat(any(max(1, Int(v.bounds.width) - 2))), y: v.bounds.minY + 1 + CGFloat(any(max(1, Int(v.bounds.height) - 2)))) }
            func go(_ way: String, _ body: (MInteractiveView) -> Void) {
                guard let v = c.find() else { return f.fault("\(c.name), \(way): not there") }
                body(v)
                f.wait(0.03)
                if !isOpen, ProcessInfo.processInfo.environment["MOCHI_DROP_SAY"] != nil { print("    no menu: \(c.name), \(way)") }
                note(way, isOpen)
                shut()
            }
            for ms in [0, 1, 3, 5] { go("a tap, 0 to 5 ms") { f.press($0, spot($0)); if ms > 0 { f.wait(Double(ms) / 1000) }; f.release() } }
            for ms in [150, 450] { go("a slow press") { f.press($0, spot($0)); f.wait(Double(ms) / 1000); f.release() } }
            for by in 1...6 { for _ in 0..<2 { go("the finger slips 1 to 6 pt") { v in
                let a = Double(any(360)) * .pi / 180
                f.press(v, spot(v)); f.wait(0.02); f.drag(cos(a) * CGFloat(by), sin(a) * CGFloat(by)); f.release()
            } } }
            for d: Int32 in [0, 0, 1] { go("a second finger rests on the trackpad") { f.click($0); f.wait(0.02); self.scroll(d, phase: 128); self.scroll(0, phase: 8) } }
            guard whole || DropFilms.everything else { return }
            for ms in [70, 120, 180, 240] { go("a double tap") { f.click($0); f.wait(Double(ms) / 1000); f.click($0, clicks: 2) } }
            for ms in stride(from: 0, through: 250, by: 25) { go("again while it closes, 0 to 250 ms") { v in
                f.click(v); f.wait(0.25); MPopover.current?.dismiss(); if ms > 0 { f.wait(Double(ms) / 1000) }
                f.click(c.find() ?? v)
            } }
            for _ in 0..<3 { go("a list still rolling out as it is pressed") { f.click($0); for i in 0..<5 { f.wait(0.012); self.scroll(Int32(6 - i), phase: 0, momentum: 2) } } }
            if let anew = c.anew { for ms in [5, 60, 120] { go("made anew between press and release") { f.press($0, spot($0)); f.wait(Double(ms) / 2000); anew(); f.wait(Double(ms) / 2000); f.release() } } }
            go("right after another menu") { v in
                let other = MButton("Other", style: .secondary) {}
                other.opensMenu = true
                other.frame = NSRect(x: 300, y: 300, width: 60, height: 28)
                f.root.addSubview(other)
                OverlaySheet.Demo.menu().present(from: other, at: nil, lit: true)
                f.wait(0.2); MPopover.current?.dismiss(); f.wait(0.02)
                f.click(v); other.removeFromSuperview()
            }
            // asked to go
            f.click(c.find() ?? first); f.wait(0.45)
            if let v = c.find() { f.press(v); f.wait(0.05); f.release(); f.wait(0.03) }
            note("pressed again to close it: still open", !isOpen); shut()
        }

        func say(_ title: String) {
            print("  \(title)")
            for t in table { print("    \(t.way.padding(toLength: 46, withPad: " ", startingAt: 0)) \(String(format: "%4d", t.presses)) presses, \(t.none) wrong") }
            print("    in all \(table.reduce(0) { $0 + $1.presses }) presses, \(table.reduce(0) { $0 + $1.none }) wrong")
            for t in table where t.none > 0 { f.fault("\(t.way): \(t.none) of \(t.presses)") }
        }
    }

    /// Spots of a control that light up with it and where a click goes to something else. Every kind of control, not only these.
    static func dead(in root: NSView, _ f: Film) -> [String] {
        guard let content = f.window.contentView else { return [] }
        var every: [MInteractiveView] = [], out: [String] = []
        HoverWalk.all(MInteractiveView.self, in: root, &every)
        for v in every where !v.isShutAway && !(v is MListCell) && v.isEnabled && v.onClick != nil && !v.isHiddenOrHasHiddenAncestor && !OverlayHover.covers(v) {
            if v.enclosingScrollView != nil { v.scrollToVisible(v.bounds) }
            let r = v.visibleRect.intersection(v.bounds)
            var all = 0, bad: [NSPoint] = [], by = ""
            for y in stride(from: r.minY + 1, to: r.maxY, by: 3) { for x in stride(from: r.minX + 1, to: r.maxX, by: 3) {
                all += 1
                let p = v.convert(NSPoint(x: x, y: y), to: nil), h = content.hitTest(content.superview?.convert(p, from: nil) ?? p)
                if h?.isDescendant(of: v) != true, !(h is ResizeEdge) { bad.append(NSPoint(x: x, y: y)); by = h.map { "\(type(of: $0))" } ?? "nothing" }
            } }
            if let a = bad.map(\.x).min(), let b = bad.map(\.x).max(), let c = bad.map(\.y).min(), let d = bad.map(\.y).max(), bad.count * 50 > all {
                out.append("\(type(of: v)) “\(name(v))” \(Int(v.bounds.width))×\(Int(v.bounds.height)): \(bad.count * 100 / all) % dead, x \(Int(a))–\(Int(b)), y \(Int(c))–\(Int(d)), to \(by)")
            }
        }
        return out
    }

    private static let spots = Film.Scene("drop-spots", "Every spot of every control answers a click", stage: .app) { f in
        guard let _ = HoverFilms.openFiles(f) as (FilesPage, FilesOutline, MSearchField)?, let akari = f.wc.akari else { return f.fault("no app") }
        @MainActor func see(_ what: String, _ v: NSView?) { f.wait(0.1); guard let v else { return f.fault("\(what): not there") }; for d in dead(in: v, f) { f.fault("\(what): \(d)") } }
        see("the window", f.window.contentView)
        for id in ["details", "tasks", "diff", "pr"] { f.wc.openPanelPage(id); f.wait(0.8); see("the panel, \(id)", f.wc.pane.sidePanel.view) }
        if let p = preview(f) { see("Preview", p.view) }
        akari.show(.project(WindowFilms.harbor)); f.wait(0.8); see("a project’s page", akari.page?.view)
        akari.show(.home(project: nil)); f.wait(0.8); see("Home", akari.page?.view)
        for t in SettingsTab.allCases { f.wc.showSettings(t); f.wait(0.5); see("Settings, \(t.rawValue)", MSheet.current?.content) }
        f.wc.dismissSheet(); f.wait(0.4)
        for id in ["usage", "activity", "accounts"] { f.wc.presentSheet(id); f.wait(0.6); see(id, MSheet.current?.content); f.wc.dismissSheet(); f.wait(0.4) }
        f.wc.showNewProject(); f.wait(0.6); see("New project", MSheet.current?.content); f.wc.dismissSheet(); f.wait(0.4)
        f.wc.showLauncher(); f.wait(0.6); see("⌘K", MSheet.current?.content); f.wc.dismissSheet(); f.wait(0.4)
    }

    private static let home = Film.Scene("drop-press-home", "Home's box: each of its choices pressed in every way", stage: .empty(NSSize(width: 1148, height: 760))) { f in
        StartBox.forget()
        let page = HomePage(.home(project: "/demo/harbor"), world: SampleWorld(busy: true))
        page.view.frame = f.root.bounds
        f.root.addSubview(page.view)
        page.setVisible(true); f.wait(0.4)
        let c = Count(f), all = controls(page.view, anew: { page.box.anewForChecks(); page.view.layoutSubtreeIfNeeded() })
        f.expect("project and account", all.count >= 2, all.map(\.name))
        all.forEach { c.press($0) }
        c.say("Home: \(all.map(\.name).joined(separator: ", "))")
        page.setVisible(false)
    }

    private static let app = Film.Scene("drop-press-app", "Settings, the sidebar, the session, Preview and a project's page: every dropdown pressed in every way", stage: .app) { f in
        guard let (_, _, _) = HoverFilms.openFiles(f) as (FilesPage, FilesOutline, MSearchField)?, let akari = f.wc.akari else { return f.fault("no app") }
        let c = Count(f)
        var names: [String] = []
        @MainActor func go(_ all: [Control]) { for x in all { names.append(x.name); c.press(x, whole: names.count % 4 == 1) } }
        // the sidebar's ⋯ are there only for the pointer
        for r in akari.sidebar.list.rows.values where !r.isHidden {
            f.point(at: r); f.wait(0.15)
            go(controls(r).prefix(1).map { x in (x.name, { f.point(at: r); f.wait(0.05); return x.find() }, nil) })
        }
        f.point(at: nil)
        let head = controls(f.wc.stage)
        go(head)
        if let page = preview(f) { go(controls(page.view, anew: { page.refreshForChecks() })) }
        akari.show(.project(WindowFilms.harbor)); f.wait(0.8)
        if let v = akari.page?.view { go(controls(v)) }
        for t in SettingsTab.allCases {
            f.wc.showSettings(t); f.wait(0.5)
            if let s = MSheet.current { go(Array(controls(s.content).prefix(3))) }
        }
        f.wc.dismissSheet(); f.wait(0.4)
        for id in ["activity", "accounts"] { f.wc.presentSheet(id); f.wait(0.6); if let s = MSheet.current { go(controls(s.content)) }; f.wc.dismissSheet(); f.wait(0.4) }
        c.say("The app: \(names.joined(separator: ", "))")
        f.expect("every button that opened something says so", MPopover.unmarked.isEmpty, MPopover.unmarked)
    }
    static func preview(_ f: Film) -> PreviewPage? {
        f.wc.openPanelPage("preview"); f.wait(0.6)
        guard let page = f.wc.pane.sidePanel.page("preview") as? PreviewPage else { f.fault("no Preview"); return nil }
        try? "# One\n\nwords\n\n## Two\n\nmore\n".write(toFile: WindowFilms.harbor + "/notes.md", atomically: true, encoding: .utf8)
        for n in ["alpha/file-3.txt", "notes.md"] { page.open(URL(fileURLWithPath: WindowFilms.harbor + "/" + n), line: nil); f.wait(1) }
        return page
    }

    // MARK: The movement, and what a press can become

    /// On film: Home's account and a ⋯, on the release-like build.
    private static let moves = Film.Scene("drop-moves", "A menu opens as the button goes down, closes as it goes down again, and can be turned round", stage: .empty(NSSize(width: 1000, height: 640))) { f in
        StartBox.forget()
        let page = HomePage(.home(project: "/demo/harbor"), world: SampleWorld(busy: true))
        page.view.frame = f.root.bounds
        f.root.addSubview(page.view)
        page.setVisible(true); f.wait(0.6)
        let all = dropdowns(in: page.view)
        guard let b = all.first(where: { name($0).hasPrefix("Account") }), let first = all.first else { return f.fault("no choices") }
        f.crop = NSRect(x: 150, y: 120, width: 700, height: 500)
        // the first menu of all pays for its letters
        f.click(b); f.wait(0.5); MPopover.current?.dismiss(); f.wait(0.5)
        f.followPaper("the menu") { MPopover.current?.surface.paper }
        f.follow("the control") { b }
        f.point(at: b); f.settle()
        f.take("the button goes down", for: 0.45, at: [(0.11, { f.release() })], again: { MPopover.current?.dismiss() }) { f.press(b) }
        f.expect("it stands", MPopover.current != nil)
        f.take("and down again", for: 0.45, at: [(0.11, { f.release() })]) { f.press(b) }
        f.expect("closed, and the release doesn’t open it", MPopover.current == nil && !b.menuIsOpen)
        f.click(b); f.settle()
        f.take("turned round on its way out", for: 0.5, at: [(0.03, { f.release() }), (0.09, { f.press(b) }), (0.12, { f.release() })]) { f.press(b) }
        f.expect("it stands again", MPopover.current != nil)
        MPopover.current?.dismiss(); f.settle()
        f.take("turned round on its way in", for: 0.5, at: [(0.02, { f.release() }), (0.09, { MPopover.current?.escape() })]) { f.press(b) }
        f.take("the one beside it", for: 0.45) { f.click(first) }
        MPopover.current?.dismiss(); f.settle(); f.point(at: nil); f.settle()
        page.setVisible(false)
    }

    /// Not on film: what the press that opened it can become, at every height in the window, so that it opens under, over and on
    /// top of the pointer.
    private static let draws = Film.Scene("drop-draws", "Held, drawn onto a row, let go: chosen. A tap chooses nothing, wherever the menu opens", stage: .empty(NSSize(width: 420, height: 300))) { f in
        var chosen: [Int] = [], opened = 0
        let b = MButton("Choose", style: .pick)
        b.trailingSymbol = "chevron-down"
        b.onClick = { [weak b] in
            guard let b else { return }
            opened += 1
            MMenu((0..<8).map { i in .row(MMenuRow("Row \(i)", enabled: i != 3) { chosen.append(i) }) }).present(from: b)
        }
        f.root.addSubview(b)
        @MainActor func row(_ i: Int) -> NSView? { (MPopover.current?.content as? MMenu)?.items.enumerated().compactMap { n, x in if n == i, case .row(let r) = x { return r }; return nil }.first }
        @MainActor func shut() { MPopover.current?.dismiss(); f.wait(0.26); chosen = []; opened = 0 }
        var cases = 0
        for y in stride(from: 6, through: 266, by: 26) {
            b.frame = NSRect(x: 30, y: CGFloat(y), width: 90, height: 28)
            f.root.layoutSubtreeIfNeeded()
            func at(_ what: String) -> String { "\(what), the control at \(y)" }
            // taps and slow presses, with a slip
            for (ms, by) in [(2, 0), (60, 5), (140, 11), (700, 0), (700, 6), (150, 30)] as [(Int, CGFloat)] {
                cases += 1
                f.press(b); f.wait(Double(ms) / 1000)
                if by > 0 { f.drag(0, by) ; f.drag(0, 0) }
                f.release(); f.wait(0.05)
                f.expect(at("\(ms) ms, \(by) pt off: open, nothing chosen"), MPopover.current != nil && chosen.isEmpty && opened == 1, [chosen, opened])
                shut()
            }
            for i in [0, 5] {   // drawn onto a row
                cases += 1
                f.press(b); f.wait(0.25)
                guard let r = row(i) else { f.fault(at("no row")); shut(); continue }
                f.point(at: r); f.drag(0); f.wait(0.05)
                f.expect(at("the row under the pointer is lit, alone"), (r as? MRow)?.isHovered == true && HoverWalk.lit(f.window).filter { $0 is MMenuRow }.count == 1, HoverWalk.lit(f.window).map(name))
                f.release(); f.wait(0.05)
                f.expect(at("let go there it is chosen, once"), chosen == [i] && MPopover.current == nil, chosen)
                shut()
            }
            cases += 3
            f.press(b); f.wait(0.25); if let r = row(3) { f.point(at: r); f.drag(0); f.release(); f.wait(0.05) }
            f.expect(at("on one that is off: nothing"), chosen.isEmpty && MPopover.current != nil, chosen); shut()
            f.press(b); f.wait(0.25); f.point(at: f.root, NSPoint(x: 380, y: 150)); f.drag(0); f.release(); f.wait(0.05)
            f.expect(at("drawn away: closed, nothing chosen"), chosen.isEmpty && MPopover.current == nil, chosen); shut()
            f.press(b); f.wait(0.25); f.point(at: f.root, NSPoint(x: 380, y: 150)); f.drag(0); f.point(at: b); f.drag(0); f.release(); f.wait(0.05)
            f.expect(at("away and back on the control: open"), chosen.isEmpty && MPopover.current != nil, chosen); shut()
        }
        // an ordinary small button: the slip counts, a real way off doesn't; one that destroys has no such room
        for (style, by, want) in [(MButton.Style.secondary, 3, 1), (.secondary, 9, 0), (.danger, 3, 0), (.ask, 3, 0)] as [(MButton.Style, CGFloat, Int)] {
            var n = 0
            let o = MButton("Do it", style: style) { n += 1 }
            o.frame = NSRect(x: 200, y: 40, width: 60, height: 28); f.root.addSubview(o); cases += 1
            f.press(o, NSPoint(x: 30, y: 27)); f.drag(0, -by - 0.5); f.release()   // (the window counts from below)
            f.expect("\(style), let go \(by) under it: \(want)", n == want, n)
            o.removeFromSuperview()
        }
        // a scroll that somebody makes still closes it
        let c = Count(f)
        f.click(b); f.wait(0.3); c.scroll(4, phase: 1); c.scroll(9, phase: 2); f.wait(0.05)
        f.expect("a scroll closes it", MPopover.current == nil); shut()
        f.click(b); f.wait(0.3); c.scroll(9, phase: 0); f.wait(0.05)
        f.expect("so does a wheel", MPopover.current == nil); shut()
        print("  \(cases) presses")
    }

    // MARK: Lights

    /// Every light of every control behind what is open, as it is on the screen.
    static func look(_ w: NSWindow) -> [ObjectIdentifier: (NSView, String)] {
        var every: [MInteractiveView] = [], out: [ObjectIdentifier: (NSView, String)] = [:]
        for v in w.contentView?.subviews ?? [] where !(v is any MStacked) || v is MSheet { HoverWalk.all(MInteractiveView.self, in: v, &every) }
        for v in every {
            var on: [String] = []
            if v.menuIsOpen { on.append("menu open") }
            if v.isSelected { on.append("selected") }
            if v.isPressed { on.append("pressed") }
            if (v as? MRow)?.holdsHover == true { on.append("held") }
            if v.isHovered { on.append("hovered") }
            for l in v.subviews.compactMap({ $0 as? MLayerView }) where !l.isHidden { let o = l.layer?.strength ?? 0; if o > 0.004 { on.append(String(format: "%@ %.2f", l.fill == nil ? "ring" : "wash", o)) } }
            for s in v.subviews where !(s is MInteractiveView) && !(s is MLayerView) && s.layer != nil && !s.isHidden { let o = s.layer!.strength; if o < 0.996 || s.alphaValue < 1 { on.append(String(format: "%@ at %.2f", "\(type(of: s))", o)) } }
            if let t = v.layer?.presentation()?.transform, !CATransform3DIsIdentity(t) { on.append("shrunk") }
            for s in (v as? MRow)?.accessories ?? [] where s.isHidden { on.append("\(type(of: s)) away") }
            out[ObjectIdentifier(v)] = (v, on.joined(separator: ", "))
        }
        return out
    }
    static func differ(_ a: [ObjectIdentifier: (NSView, String)], _ b: [ObjectIdentifier: (NSView, String)]) -> [String] {
        b.compactMap { k, x in a[k].flatMap { $0.1 == x.1 ? nil : "\(type(of: x.0)) “\(name(x.0))”: [\($0.1)] → [\(x.1)]" } }.sorted()
    }

    /// What a menu was opened from, and how: by a click, or by a right click on a row.
    typealias Opener = (name: String, find: @MainActor () -> MInteractiveView?, open: @MainActor (MInteractiveView) -> Void)

    @MainActor final class Closing {
        let f: Film, outsides: [(String, NSView)]
        private var tried = 0, bad: [String: Set<String>] = [:]
        private let other = MButton("Other", style: .secondary) {}
        init(_ f: Film, _ outsides: [(String, NSView)]) { self.f = f; self.outsides = outsides; other.frame = NSRect(x: 500, y: 300, width: 60, height: 28); other.opensMenu = true }

        func away() { f.point(at: outsides[0].1); f.wait(0.02); f.point(at: nil) }
        func escape() { MPopover.current?.escape() }
        /// Beside whatever is open.
        func outside(_ v: NSView) {
            guard let m = MPopover.current else { return }
            if v.isHiddenOrHasHiddenAncestor || v.visibleRect.width < 60 { escape(); return }
            for y in stride(from: v.bounds.minY + 5, to: v.bounds.maxY, by: 40) { for x in stride(from: v.bounds.minX + 5, to: v.bounds.maxX, by: 30) {
                if !m.cardFrame().insetBy(dx: -4, dy: -4).contains(m.convert(NSPoint(x: x, y: y), from: v)) { f.press(v, NSPoint(x: x, y: y)); f.release(); return }
            } }
        }
        func right(_ v: MInteractiveView) {
            f.point(at: v, NSPoint(x: v.bounds.minX + 40, y: v.bounds.midY))
            guard let e = NSEvent.mouseEvent(with: .rightMouseDown, location: Film.pointer!, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: f.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            let c = f.window.contentView!
            guard let h = c.hitTest(c.superview?.convert(Film.pointer!, from: nil) ?? Film.pointer!) else { return }
            var list: NSView? = h
            while let x = list, !(x is FilesOutline || x is FilesTitle) { list = x.superview }
            if let list { _ = list.menu(for: e) } else { h.rightMouseDown(with: e); h.rightMouseUp(with: e) }
        }
        /// The row it stands in first: some are there only for the pointer.
        func point(at v: MInteractiveView, in row: NSView?) {
            if let up = row { f.point(at: up, NSPoint(x: up.bounds.minX + 40, y: up.bounds.midY)); f.wait(0.1) }
            f.point(at: v)
        }
        func note(_ still: [ObjectIdentifier: (NSView, String)], _ what: String, _ way: String) {
            tried += 1
            for d in differ(still, look(f.window)) { bad["\(what): \(d)", default: []].insert(way) }
        }

        func go(_ o: Opener, refresh: (@MainActor () -> Void)? = nil, change: (@MainActor () -> Void)? = nil, choose: ((MPopover) -> MInteractiveView?)? = nil, in row: NSView? = nil, whole: Bool = true) {
            var ways: [(String, @MainActor (MInteractiveView) -> Void)] = [
                ("Esc", { _ in self.escape() }),
                ("pressed again", { v in self.f.press(v); self.f.wait(0.03); self.f.release() }),
                ("the window went behind", { _ in NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: self.f.window) }),
                ("another menu", { _ in OverlaySheet.Demo.menu().present(from: self.other, at: nil, lit: true); self.f.wait(0.1); self.escape() }),
                ("the same again while it is open", { v in o.open(v); self.f.wait(0.1); while MPopover.current != nil { self.escape() } }),
                ("asked for again while it closes", { v in self.escape(); self.f.wait(0.08); o.open(o.find() ?? v); self.f.wait(0.05); self.escape() }),
                ("again, and again", { v in for ms in [30, 90, 150] { self.escape(); self.f.wait(Double(ms) / 1000); o.open(o.find() ?? v); self.f.wait(Double(ms) / 1000) }; while MPopover.current != nil { self.escape() } }),
            ]
            for (name, v) in outsides { ways.append(("a press on \(name)", { _ in self.outside(v) })) }
            if let refresh { ways.append(("refreshed while it is open", { _ in refresh(); self.f.wait(0.1); self.escape() })); ways.append(("refreshed as it closes", { _ in self.escape(); refresh() })) }
            if let change { ways.append(("something else shown meanwhile", { _ in change(); self.f.wait(0.3); self.escape() })) }
            if let choose { ways.append(("a row chosen", { _ in if let p = MPopover.current, let r = choose(p) { self.f.click(r) } else { self.f.fault("\(o.name): no row to choose"); self.escape() } })) }
            if !whole, !DropFilms.everything { ways = [ways[0], ways[1], ways[6]] }
            for (way, close) in ways { for leaves in [false, true] where !leaves || whole || way == "Esc" {
                away(); f.wait(0.25)
                guard let v = o.find() else { f.fault("\(o.name): not there"); return }
                f.root.addSubview(other)
                let still = look(f.window)
                point(at: v, in: row); f.wait(0.25)
                let hovered = look(f.window)
                o.open(v); f.wait(0.3)
                guard MPopover.current != nil else { f.fault("\(o.name): didn’t open for “\(way)”"); continue }
                if leaves { away(); f.wait(0.05) }
                if MPopover.current?.pointer == nil || v is MRow {
                    var up: NSView? = v, dark: [String] = v.window == nil ? ["gone from the window"] : []
                    while let x = up { if let o = x as? any MOpener, x === v || o.litForParts, !o.menuIsOpen { dark.append("\(type(of: x)) is dark") }; up = x.superview }
                    f.expect("\(o.name): it and its row are lit while it is open", dark.isEmpty, dark)
                }
                close(v); f.wait(0.5)
                if MPopover.current != nil { f.fault("\(o.name), \(way): still open"); MPopover.current?.dismiss(); f.wait(0.4) }
                // with the pointer still there: an ordinary hover and nothing more
                if !leaves, let again = o.find(), again === v { point(at: v, in: row); f.wait(0.25); note(hovered, "\(o.name), the pointer on it", way); tried -= 1 }
                away(); f.wait(0.3)
                note(still, o.name, way + (leaves ? ", the pointer elsewhere" : ""))
            } }
        }
        func say() {
            print("  \(tried) closings looked at")
            for (what, ways) in bad.sorted(by: { $0.key < $1.key }) { f.fault("\(what) (after: \(ways.sorted().joined(separator: "; ")))") }
            if bad.isEmpty { print("  nothing stays lit") }
        }
    }

    /// Home and a project's page with a made-up day: their rows have a menu for the right button and buttons that are there only
    /// for the pointer.
    private static let samples = Film.Scene("drop-lights-pages", "Home and a project’s page: their choices, their rows", stage: .empty(NSSize(width: 1148, height: 860))) { f in
        for place in [StagePlace.home(project: "/demo/harbor"), .project("/demo/harbor")] {
            StartBox.forget()
            let page = Pages.make(place, SampleWorld(busy: true))
            page.view.frame = f.root.bounds
            f.root.addSubview(page.view)
            page.setVisible(true); f.wait(0.6)
            let c = Closing(f, [("the page", page.view)])
            for b in dropdowns(in: page.view) { c.go((name(b), { [weak b] in b }, { v in f.click(v); f.wait(0.03) })) }
            var rows: [MRow] = [], had: Set<String> = []; HoverWalk.all(MRow.self, in: page.view, &rows)
            for r in rows where !had.contains("\(type(of: r))") && f.root.bounds.contains(r.convert(r.bounds, to: f.root)) {
                c.right(r); f.wait(0.2)
                let has = MPopover.current != nil
                MPopover.current?.dismiss(); f.wait(0.3)
                if has { had.insert("\(type(of: r))"); c.go(("right click on \(type(of: r)) “\(r.title.prefix(16))”", { [weak r] in r }, { c.right($0) })) }
            }
            print("  rows with a menu: \(had.sorted())")
            c.say()
            page.setVisible(false); page.view.removeFromSuperview()
        }
    }

    private static let lights = Film.Scene("drop-lights", "After it has closed nothing stays lit: every control, every way of closing", stage: .app) { f in
        guard let (page, tree, _) = HoverFilms.openFiles(f) as (FilesPage, FilesOutline, MSearchField)?, let akari = f.wc.akari else { return f.fault("no app") }
        let sidebar = akari.sidebar, c = Closing(f, [("the terminal", f.wc.stage), ("the sidebar", sidebar), ("the panel", f.wc.pane.sidePanel.view)])
        let click: @MainActor (MInteractiveView) -> Void = { v in f.click(v); f.wait(0.03) }
        // Files: its rows and its name (all of them in sight)
        tree.collapseItem(nil, collapseChildren: true); f.wait(0.4)
        @MainActor func cell(_ n: String) -> FileRow? { let r = (0..<tree.numberOfRows).first { (tree.item(atRow: $0) as? FileNode)?.name == n } ?? -1; if r >= 0 { tree.scrollRowToVisible(r) }; return r < 0 ? nil : tree.view(atColumn: 0, row: r, makeIfNecessary: true) as? FileRow }
        for n in ["beta", "a file with quite a long name that never fits into the width of the panel whatever you do.txt"] {
            c.go(("Files, right click on \(n.prefix(12))", { cell(n) }, { c.right($0) }), refresh: { tree.reloadData() }, change: { let a = tree.item(atRow: 0); tree.expandItem(a); f.wait(0.2); tree.collapseItem(a) })
        }
        if let title = HoverWalk.find(FilesTitle.self, in: page.view) { c.go(("Files, its name", { title }, { c.right($0) }), whole: false) }
        // a folder opened and closed
        for quick in [false, true] {
            c.away(); f.wait(0.3)
            let still = look(f.window)
            guard let r = cell("gamma") else { f.fault("no folder"); break }
            let row = tree.row(for: r)
            f.point(at: r); page.clickForChecks(row, twice: false); f.wait(quick ? 0.6 : 0.8); page.clickForChecks(row, twice: false); f.wait(0.6)
            c.away(); f.wait(0.4)
            c.note(still, "Files, a folder opened and closed", "clicked twice")
        }
        // Preview
        if let p = preview(f), let bar = HoverWalk.find(PreviewBar.self, in: p.view) {
            var n = 0
            let next: @MainActor () -> Void = { n += 1; p.open(URL(fileURLWithPath: WindowFilms.harbor + (n % 2 == 1 ? "/alpha/file-3.txt" : "/notes.md")), line: nil) }
            c.go(("Preview, the file’s name", { bar.choice }, click), refresh: { p.refreshForChecks() }, change: next) { ($0.content as? PreviewChooser)?.rowsForChecks.first { $0.title == "notes.md" } }
            p.open(URL(fileURLWithPath: WindowFilms.harbor + "/notes.md"), line: nil); f.wait(1)
            c.go(("Preview, ⋯", { bar.more }, click), refresh: { p.refreshForChecks() }, change: next)
            p.open(URL(fileURLWithPath: WindowFilms.harbor + "/notes.md"), line: nil); f.wait(1)
            c.go(("Preview, the outline", { bar.more }, { v in
                f.click(v); f.wait(0.3)
                var rows: [MMenuRow] = []; HoverWalk.all(MMenuRow.self, in: f.window.contentView!, &rows)
                if let r = rows.first(where: { $0.title == "Outline" }) { f.click(r); f.wait(0.5) }
            }), refresh: { p.refreshForChecks() })
        }
        // the sidebar, the session, a project's page, Settings
        var kinds: Set<String> = []
        for r in sidebar.list.rows.values.compactMap({ $0 as? SideRow }) where !r.isHidden && (kinds.insert("\(type(of: r))").inserted || everything) {
            c.go(("Sidebar, right click on \(r.title.prefix(16))", { r }, { c.right($0) }), whole: false)
            f.point(at: r); f.wait(0.2)
            if let b = dropdowns(in: r).first { c.go(("Sidebar, ⋯ of \(r.title.prefix(16))", { b }, { v in c.point(at: v, in: r); f.click(v); f.wait(0.03) }), in: r, whole: false) }
        }
        for h in sidebar.list.rows.values.compactMap({ $0 as? SideHeading }) where !h.isHidden {
            f.point(at: h); f.wait(0.2)
            if let b = dropdowns(in: h).first { c.go(("Sidebar, a heading’s ⋯", { b }, { v in c.point(at: v, in: h); f.click(v); f.wait(0.03) }), in: h, whole: false) }
        }
        for v in dropdowns(in: f.wc.stage) { c.go(("Session, \(name(v))", { [weak v] in v }, click), whole: false) }
        akari.show(.project(WindowFilms.harbor)); f.wait(0.8)
        if let v = akari.page?.view {
            for b in dropdowns(in: v) { c.go(("Project, \(name(b))", { [weak b] in b }, click), whole: false) }
            var rows: [MRow] = []; HoverWalk.all(MRow.self, in: v, &rows)
            for r in rows.prefix(2) { c.right(r); f.wait(0.2); let has = MPopover.current != nil; MPopover.current?.dismiss(); f.wait(0.3); if has { c.go(("Project, right click on \(r.title.prefix(16))", { [weak r] in r }, { c.right($0) })) } }
        }
        f.wc.showSettings(.sessions); f.wait(0.6)
        if let s = MSheet.current { for b in dropdowns(in: s.content).prefix(3) { c.go(("Settings, \(name(b))", { [weak b] in b }, click), whole: false) } }
        f.wc.dismissSheet(); f.wait(0.4)
        c.say()
    }
}
#endif
