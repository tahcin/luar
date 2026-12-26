import AppKit

// The pointer's rules, tried on every list the app has: a made-up pointer that wanders, jumps and rests while the list
// under it scrolls, folds, filters, reloads and is covered. After every step the window is looked over from outside
// (`HoverWalk.look`), without asking `Hover`:
//
//   nothing is lit that the pointer isn't in, no two things are lit that don't lie in each other, and the row a click
//   would hit is the one that is lit.
//
//   MOCHI_LOOK=akari MOCHI_SUPPORT_DIR=<scratch> CFFIXED_USER_HOME=<scratch> Luar --film walk-\* --debug-control --to <folder>
//
// MOCHI_WALK=<seed>[,<steps>] walks another way; a fault names the seed, the step and what was done.
#if DEBUG
@MainActor
struct HoverWalk {
    let f: Film
    private(set) var seed: UInt64
    var steps = 220
    private var state: UInt64

    init(_ f: Film) {
        self.f = f
        let said = (ProcessInfo.processInfo.environment["MOCHI_WALK"] ?? "7").split(separator: ",").compactMap { UInt64($0) }
        seed = said.first ?? 7
        if said.count > 1 { steps = Int(said[1]) }
        state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
    }
    mutating func next(_ n: Int) -> Int {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return n <= 0 ? 0 : Int(state % UInt64(n))
    }

    typealias Act = (what: String, does: @MainActor () -> Void)

    /// `region`: where the pointer goes most of the time. `acts`: what happens to the list meanwhile.
    mutating func go(_ name: String, _ region: @escaping () -> NSView?, settle: Double = 0.03, lights: Bool = true, _ acts: [Act] = []) {
        var log: [String] = [], lit = 0, looked = 0, over: [String: Int] = [:]
        for i in 0..<steps {
            guard let v = region(), v.window != nil else { f.fault("\(name): nothing there at step \(i)"); return }
            let r = v.visibleRect
            let here = v.convert(Film.pointer ?? .zero, from: nil)
            var what = ""
            switch next(100) {
            case 0..<34:   // a small way
                let q = NSPoint(x: here.x + CGFloat(next(61) - 30), y: here.y + CGFloat(next(61) - 30))
                what = "moved"; f.point(at: v, r.contains(q) ? q : NSPoint(x: r.midX, y: r.midY))
            case 34..<55:  // so fast that only the ends are seen
                what = "jumped"; f.point(at: v, NSPoint(x: r.minX + CGFloat(next(max(1, Int(r.width)))), y: r.minY + CGFloat(next(max(1, Int(r.height))))))
            case 55..<62:
                what = "left the window"; f.point(at: nil)
            case 62..<86:  // the pointer rests, the list goes
                what = "scrolled \(scroll(v))"
            case 86..<89:  // several in one turn, like a flick
                for _ in 0..<5 { _ = scroll(v) }
                what = "flicked"
            default:
                if acts.isEmpty { continue }
                let a = acts[next(acts.count)]
                what = a.what; a.does()
            }
            log.append(what)
            f.wait(settle)
            looked += 1
            for bad in Self.look(f.window) {
                f.fault("\(name), seed \(seed), step \(i) (\(log.suffix(4).joined(separator: ", "))): \(bad)")
                return
            }
            if !Self.lit(f.window).isEmpty { lit += 1 }
            if let c = f.window.contentView, let p = Film.pointer, let h = c.hitTest(c.superview?.convert(p, from: nil) ?? p) { over["\(type(of: h))", default: 0] += 1 }
        }
        print("  \(name): \(looked) steps, something lit in \(lit); over \(over.sorted { $0.value > $1.value }.prefix(5).map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        if lit == 0, lights { f.fault("\(name): nothing was ever lit, the walk says nothing") }
    }

    private mutating func scroll(_ v: NSView) -> Int {
        let by = [-240, -90, -28, -7, 7, 28, 90, 240][next(8)]
        let p = Film.pointer ?? .zero
        let hit = f.window.contentView?.hitTest(f.window.contentView?.superview?.convert(p, from: nil) ?? p) ?? v
        var up: NSView? = hit
        while let u = up, !(u is PaletteList) { up = u.superview }
        if up is PaletteList, let c = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(by), wheel2: 0, wheel3: 0), let e = NSEvent(cgEvent: c) { up?.scrollWheel(with: e); return by }
        guard let s = hit.enclosingScrollView ?? Self.find(NSScrollView.self, in: v), let d = s.documentView else { return 0 }
        let c = s.contentView, i = s.contentInsets
        let most = max(-i.top, d.frame.height + i.bottom - c.bounds.height)
        c.scroll(to: NSPoint(x: c.bounds.minX, y: max(-i.top, min(most, c.bounds.minY + CGFloat(by)))))
        s.reflectScrolledClipView(c)
        return by
    }

    // MARK: Looking

    static func find<T: NSView>(_ t: T.Type, in v: NSView) -> T? {
        if let x = v as? T { return x }
        for s in v.subviews where !s.isHidden { if let x = find(t, in: s) { return x } }
        return nil
    }
    static func all<T: NSView>(_ t: T.Type, in v: NSView, _ out: inout [T]) {
        guard !v.isHidden, (v as? MOverlayHost)?.isDismissed != true else { return }     // one that is fading away is no longer there
        if let x = v as? T { out.append(x) }
        v.subviews.forEach { all(t, in: $0, &out) }
    }
    static func lit(_ w: NSWindow) -> [MInteractiveView] {
        var every: [MInteractiveView] = []
        if let c = w.contentView { all(MInteractiveView.self, in: c, &every) }
        return every.filter(\.isHovered)
    }

    static func look(_ w: NSWindow) -> [String] {
        guard let content = w.contentView else { return [] }
        let p = Film.pointer ?? NSPoint(x: -100, y: -100), on = lit(w)
        func say(_ v: NSView) -> String { "\(type(of: v)) \((v as? MRow)?.title ?? v.accessibilityLabel() ?? "")" }
        var bad: [String] = []
        for v in on {
            if v is MMenuRow { continue }   // the arrow keys may have lit it
            if !v.visibleRect.contains(v.convert(p, from: nil)) { bad.append("\(say(v)) is lit without the pointer in it") }
            if OverlayHover.covers(v) { bad.append("\(say(v)) is lit under something open") }
        }
        for (i, a) in on.enumerated() { for b in on[(i + 1)...] where !a.isDescendant(of: b) && !b.isDescendant(of: a) { bad.append("two are lit: \(say(a)) and \(say(b))") } }
        // What a click hits.
        var v = content.hitTest(content.superview?.convert(p, from: nil) ?? p)
        if let t = v as? NSTableView {
            let r = t.row(at: t.convert(p, from: nil))
            if r >= 0, let c = t.view(atColumn: 0, row: r, makeIfNecessary: false) as? MRow, c.bounds.contains(c.convert(p, from: nil)), !c.isHovered { bad.append("\(say(c)) is under the pointer and dark") }
        }
        while let x = v {
            if let c = x as? MRow, c.isEnabled, c.isActionable, c.lightsUp, !(c is MMenuRow), !c.isHovered { bad.append("\(say(c)) would be clicked and is dark") }
            v = x.superview
        }
        // ⌘K says itself which row is lit: the chosen one, and only that.
        var chosen: [PaletteRowView] = []
        all(PaletteRowView.self, in: content, &chosen)
        if chosen.filter(\.isSelected).count > 1 { bad.append("two rows of ⌘K are chosen") }
        var menu: [MMenuRow] = []
        all(MMenuRow.self, in: content, &menu)
        if menu.filter(\.isHovered).count > 1 { bad.append("two rows of a menu are lit") }
        var pressed: [MInteractiveView] = []
        all(MInteractiveView.self, in: content, &pressed)
        if !Film.buttonIsDown { for v in pressed where v.isPressed { bad.append("\(say(v)) stays pressed") } }
        return bad
    }
}

@MainActor
enum HoverFilms {
    static let all: [Film.Scene] = [files, filesPress, side, sideDeeds, changes, palette, sheets, menus, pages]

    private static func shell(_ words: String, in folder: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", words]
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        p.standardOutput = nil; p.standardError = nil
        try? p.run(); p.waitUntilExit()
    }
    /// A project with folders in folders, a long list, long names and changes git can see.
    private static func project(_ at: String) {
        shell("""
        for d in alpha beta gamma delta; do mkdir -p $d/one/two; for i in $(seq 1 24); do echo $i > $d/file-$i.txt; echo $i > $d/one/part-$i.swift; done; echo x > $d/one/two/deep.md; done
        mkdir long; for i in $(seq 1 600); do echo $i > long/item-$i.txt; done
        echo x > 'a file with quite a long name that never fits into the width of the panel whatever you do.txt'
        git init -q . && git add -A && git -c user.name=x -c user.email=x@example.invalid commit -qm start
        echo more >> alpha/file-3.txt; echo new > beta/new.txt; rm gamma/file-2.txt
        """, in: at)
    }
    static func openFiles(_ f: Film) -> (page: FilesPage, tree: FilesOutline, search: MSearchField)? {
        let folder = WindowFilms.harbor
        project(folder)
        let id = f.wc.openTab(Launch(kind: .claude(resume: nil), cwd: folder, configDir: folder), account: nil)
        f.wc.select(id)
        f.wait(6) { f.wc.tabs.tab(id)?.core.shellPid ?? 0 > 0 }
        f.wc.openPanelPage("files")
        f.wait(3) { (f.wc.pane.sidePanel.page("files") as? FilesPage).flatMap { HoverWalk.find(FilesOutline.self, in: $0.view) }?.numberOfRows ?? 0 > 0 }
        f.wait(1)
        guard let page = f.wc.pane.sidePanel.page("files") as? FilesPage, let tree = HoverWalk.find(FilesOutline.self, in: page.view), let search = HoverWalk.find(MSearchField.self, in: page.view) else { f.fault("no Files page"); return nil }
        return (page, tree, search)
    }
    private static func node(_ t: FilesOutline, _ r: Int) -> FileNode? { r < 0 ? nil : t.item(atRow: r) as? FileNode }
    private static func row(_ t: FilesOutline, _ name: String) -> Int { (0..<t.numberOfRows).first { node(t, $0)?.name == name } ?? -1 }

    private static let files = Film.Scene("walk-files", "Files: the pointer wanders while the tree scrolls, folds, filters, changes", stage: .app) { f in
        guard let (page, tree, search) = openFiles(f) else { return }
        let folder = WindowFilms.harbor
        var walk = HoverWalk(f), made = 0
        @MainActor func under() -> FileNode? { node(tree, tree.row(at: tree.convert(Film.pointer ?? .zero, from: nil))) }
        @MainActor func find(_ s: String) { search.stringValue = s; search.onChange?(s) }
        walk.go("Files", { tree.enclosingScrollView }, [
            ("the folder under the pointer turned", { if let n = under(), n.isDir, !n.flat { tree.isItemExpanded(n) ? tree.collapseItem(n) : tree.expandItem(n) } }),
            ("a folder turned softly", { if let n = under(), n.isDir, !n.flat { NSAnimationContext.runAnimationGroup { $0.duration = DT.Motion.slide; tree.isItemExpanded(n) ? tree.animator().collapseItem(n) : tree.animator().expandItem(n) } } }),
            ("everything folded", { tree.collapseItem(nil, collapseChildren: true) }),
            ("the long one opened", { if row(tree, "long") >= 0 { tree.expandItem(tree.item(atRow: row(tree, "long"))) } }),
            ("reloaded", { tree.reloadData() }),
            ("files came", { made += 1; for i in 0..<3 { try? "x".write(toFile: folder + "/0-new-\(made)-\(i).txt", atomically: true, encoding: .utf8) }; f.wait(0.5) }),
            ("files went", { try? FileManager.default.removeItem(atPath: folder + "/0-new-\(made)-1.txt"); f.wait(0.5) }),
            ("searched", { find(["fi", "part", "item-5", "deep"][made % 4]) }),
            ("search cleared", { find("") }),
            ("a key went down", { tree.selectRowIndexes([min(tree.numberOfRows - 1, tree.selectedRow + 12)], byExtendingSelection: false); tree.scrollRowToVisible(tree.selectedRow) }),
            ("a menu opened", { page.menuForChecks(tree.row(at: tree.convert(Film.pointer ?? .zero, from: nil))) }),
            ("the menu closed", { MPopover.current?.dismiss() }),
            ("the panel folded", { f.wc.setPanelOpen(false); f.wait(0.4); f.wc.setPanelOpen(true); f.wait(0.4) }),
            ("the page changed and back", { f.wc.openPanelPage("diff"); f.wait(0.1); f.wc.openPanelPage("files"); f.wait(0.1) }),
        ])
    }

    private static let filesPress = Film.Scene("walk-files-press", "Files: what is chosen, pressed and searched stays right", stage: .app) { f in
        guard let (page, tree, search) = openFiles(f) else { return }
        let folder = WindowFilms.harbor
        @MainActor func find(_ s: String) { search.stringValue = s; search.onChange?(s); f.wait(0.5) }
        @MainActor func chosen() -> String { node(tree, tree.selectedRow)?.name ?? "nothing" }
        @MainActor func key(_ code: UInt16, _ s: String) {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: f.window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) else { return }
            f.window.firstResponder?.keyDown(with: e); f.wait(0.35)
        }
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!), left = String(UnicodeScalar(NSLeftArrowFunctionKey)!), right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        // Keys
        f.window.makeFirstResponder(tree)
        tree.collapseItem(nil, collapseChildren: true)
        tree.selectRowIndexes([row(tree, "delta")], byExtendingSelection: false)
        key(124, right); f.expect("right opens a folder", tree.isItemExpanded(tree.item(atRow: row(tree, "delta"))))
        key(125, down); f.expect("down goes into it", chosen() == "one", chosen())
        key(123, left); f.expect("left goes to the folder it is in", chosen() == "delta", chosen())
        key(123, left); f.expect("and left again closes it", !tree.isItemExpanded(tree.item(atRow: row(tree, "delta"))))
        key(5, "g"); f.expect("a letter goes to the next name with it", chosen() == "gamma", chosen())
        f.wait(1.2)
        // Two quick clicks on a folder: open, closed
        let was = tree.isItemExpanded(tree.item(atRow: row(tree, "beta")))
        page.clickForChecks(row(tree, "beta"), twice: true); f.wait(0.5)
        f.expect("two quick clicks open a folder and close it", tree.isItemExpanded(tree.item(atRow: row(tree, "beta"))) == was)
        // A search and back
        tree.selectRowIndexes([row(tree, "gamma")], byExtendingSelection: false)
        find("part"); f.expect("a search chooses its first hit", tree.selectedRow == 0, tree.selectedRow)
        tree.selectRowIndexes([6], byExtendingSelection: false); tree.scrollRowToVisible(30); f.wait(0.1)
        let at = chosen(), y = tree.enclosingScrollView?.contentView.bounds.minY ?? 0
        try? "changed again".write(toFile: folder + "/alpha/one/part-4.swift", atomically: true, encoding: .utf8)
        f.wait(3)
        f.expect("git's news leave the chosen hit", chosen() == at && tree.selectedRow == 6, [chosen(), at])
        f.expect("and the place in the list", tree.enclosingScrollView?.contentView.bounds.minY == y, [tree.enclosingScrollView?.contentView.bounds.minY ?? -1, y])
        find(""); f.expect("cleared, what was chosen with a key is chosen", chosen() == "gamma" && tree.selectedRowIndexes.count == 1, chosen())
        // A chosen file is deleted: it stays, struck out, and chosen
        tree.expandItem(tree.item(atRow: row(tree, "alpha"))); f.wait(0.2)
        tree.selectRowIndexes([row(tree, "file-7.txt")], byExtendingSelection: false)
        try? FileManager.default.removeItem(atPath: folder + "/alpha/file-7.txt")
        f.wait(3.5)
        f.expect("a deleted file stays chosen", chosen() == "file-7.txt" && node(tree, tree.selectedRow)?.phantom == true, chosen())
        // The folder itself goes
        try? FileManager.default.moveItem(atPath: folder, toPath: folder + "-away"); f.wait(3)
        var words: [MWords] = []; HoverWalk.all(MWords.self, in: page.view, &words)
        f.expect("a folder that was moved away says so", words.contains { $0.text.contains("isn\u{2019}t there") }, [words.map(\.text), tree.numberOfRows])
        try? FileManager.default.moveItem(atPath: folder + "-away", toPath: folder); f.wait(3)
        f.expect("and comes back", tree.numberOfRows > 3 && !(tree.enclosingScrollView?.isHiddenOrHasHiddenAncestor ?? true), tree.numberOfRows)
    }

    // MARK: The sidebar

    private static func key(_ f: Film, _ code: UInt16, _ s: String = "") {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: f.window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) else { return }
        f.window.firstResponder?.keyDown(with: e)
    }

    private static let side = Film.Scene("walk-side", "Sidebar: the pointer wanders while sessions come, ask and change places", stage: .app) { f in
        guard let akari = f.wc.akari else { return }
        var d = SideSample.make(busy: true)
        akari.sample = d; f.wait(0.6)
        let bar = akari.sidebar
        f.window.setContentSize(NSSize(width: 1100, height: 620)); f.wait(0.5)
        var walk = HoverWalk(f)
        walk.go("Sidebar", { bar }, settle: 0.05, [
            ("one asks", { let i = d.sessions.count / 2; d.sessions[i].face.state = d.sessions[i].face.state == .needs ? .working : .needs; akari.sample = d }),
            ("projects change places", { d.projects.swapAt(1, d.projects.count - 1); akari.sample = d }),
            ("another view", { akari.setStyleForChecks() }),
            ("a project shut or opened", { if let r = bar.list.rows.values.compactMap({ $0 as? SideProjectRow }).first(where: { $0.isPointedAt }), let p = r.project?.path { r.onToggle?(p) } }),
            ("a session left", { if d.sessions.count > 6 { d.sessions.remove(at: 3) } else { d = SideSample.make(busy: true) }; akari.sample = d }),
            ("folded or unfolded", { f.wc.setSidebarOpen(!f.wc.sidebarOpen); f.wait(0.5) }),
        ])
    }

    private static let sideDeeds = Film.Scene("walk-side-deeds", "Sidebar: its buttons, menus, keys and carrying do what they say", stage: .app) { f in
        guard let akari = f.wc.akari else { return }
        let d = SideSample.make(busy: true)
        akari.sample = d; f.wait(0.6)
        let bar = akari.sidebar
        @MainActor func row(_ ok: (SideProjectRow) -> Bool = { _ in true }) -> SideProjectRow? { bar.list.rows.values.compactMap { $0 as? SideProjectRow }.sorted { $0.frame.minY < $1.frame.minY }.first(where: ok) }
        @MainActor func button(_ v: NSView, _ name: String) -> MIconButton? {
            var all: [MIconButton] = []; HoverWalk.all(MIconButton.self, in: v, &all)
            return all.first { $0.accessibilityText?.hasPrefix(name) == true }
        }
        guard let r = row() else { f.fault("no project"); return }
        f.point(at: r); f.wait(0.2)
        if let more = button(r, "More for") { f.click(more); f.wait(0.4); f.expect("⋯ opens the project's menu", MPopover.current?.content is MMenu); f.expect("and the row stays lit", r.holdsHover) } else { f.fault("no ⋯ on the row") }
        MPopover.current?.dismiss(); f.wait(0.4)
        f.point(at: nil); f.wait(0.2)
        f.expect("nothing is lit once the pointer has left", HoverWalk.lit(f.window).isEmpty, HoverWalk.lit(f.window))
        // Pressed, then the list hears news
        f.point(at: r); f.wait(0.2)
        if let more = button(r, "More for") {
            f.press(more)
            var n = d; n.sessions[1].face.state = .needs; akari.sample = n; f.wait(0.2)
            f.release(); f.wait(0.4)
            f.expect("a press survives news in the list", MPopover.current?.content is MMenu)
            MPopover.current?.dismiss(); f.wait(0.4)
        }
        akari.sample = d; f.wait(0.3)
        // A press that ends elsewhere, and one whose row goes
        if let s = bar.list.rows.values.compactMap({ $0 as? SideSessionRow }).filter({ !$0.isHidden && $0.visibleRect.height > 20 }).min(by: { $0.frame.minY < $1.frame.minY }) {
            var picked = 0
            let was = bar.onSelect
            bar.onSelect = { _, _ in picked += 1 }
            f.press(s); f.drag(0, 2); f.point(at: nil); f.release(); f.wait(0.1)
            f.expect("let go elsewhere, it does nothing", picked == 0 && !s.isPressed)
            f.press(s); s.isHidden = true; f.release(); s.isHidden = false; f.wait(0.1)
            f.expect("a row that went while pressed does nothing", picked == 0 && !s.isPressed)
            f.click(s); f.expect("a click does", picked == 1, picked)
            bar.onSelect = was
        }
        // Arrows go through every row, whatever is opened by them
        var seen: [String] = []
        let was = (bar.onSelect, bar.onProject)
        bar.onSelect = { _, _ in f.window.makeFirstResponder(nil); f.window.makeFirstResponder(bar.list) }
        bar.onProject = { _, _, _ in f.window.makeFirstResponder(nil); f.window.makeFirstResponder(bar.list) }
        f.point(at: nil)
        bar.focusList(); f.wait(0.1)
        for _ in 0..<60 { key(f, 126) }
        for _ in 0..<60 { if let c = bar.cursorForChecks, seen.last != c { seen.append(c) }; key(f, 125) }
        let rows = bar.list.rows.values.compactMap { $0 as? SideRow }.filter { !$0.isHidden && !$0.isGap }.count
        f.expect("↓ reaches every row once", Set(seen).count == seen.count && seen.count >= rows, [seen.count, rows])
        (bar.onSelect, bar.onProject) = was
    }

    // MARK: The other lists

    private static let changes = Film.Scene("walk-changes", "Changes: the pointer wanders over files and code while git changes", stage: .app) { f in
        guard openFiles(f) != nil else { return }
        let folder = WindowFilms.harbor
        f.wc.openPanelPage("diff"); f.wait(2.5)
        var n = 0
        var walk = HoverWalk(f)
        walk.go("Changes", { f.wc.pane.sidePanel.view }, settle: 0.04, [
            ("git changed", { n += 1; try? "x\ny \(n)\n".write(toFile: folder + "/delta/file-\(n % 9 + 1).txt", atomically: true, encoding: .utf8); f.wait(1.2) }),
            ("wide", { f.wc.setPanelWide(!f.wc.panelWide); f.wait(0.5) }),
        ])
    }

    private static let palette = Film.Scene("walk-palette", "⌘K: one row is chosen, by the hand or by a key", stage: .app) { f in
        let akari = f.wc.akari
        akari?.sample = SideSample.make(busy: true); f.wait(0.4)
        f.wc.showLauncher(); f.wait(0.8)
        var walk = HoverWalk(f), n = 0
        walk.go("⌘K", { f.wc.launcher.flatMap { HoverWalk.find(PaletteList.self, in: $0) } }, lights: false, [
            ("a letter", { n += 1; f.wc.launcher?.type(["s", "se", "o", ""][n % 4]) }),
            ("down", { _ = f.wc.launcher?.palette?.handle(#selector(NSResponder.moveDown(_:))) }),
            ("up", { _ = f.wc.launcher?.palette?.handle(#selector(NSResponder.moveUp(_:))) }),
            ("news", { f.wc.launcher?.palette?.reload() }),
        ])
    }

    private static let sheets = Film.Scene("walk-sheets", "Settings, Usage, Activity, Accounts: the pointer wanders over each", stage: .app) { f in
        var turn = 0
        for id in ["settings", "usage", "activity", "accounts"] {
            f.wc.presentSheet(id); f.wait(0.9)
            var walk = HoverWalk(f)
            walk.steps = 110
            walk.go(id, { MSheet.current?.content }, lights: false, id != "settings" ? [] : [
                ("another page", { turn += 1; f.wc.showSettings(SettingsTab.allCases[turn % SettingsTab.allCases.count]); f.wait(0.1) }),
            ])
            MSheet.current?.dismiss(); f.wait(0.6)
            f.point(at: nil); f.wait(0.1)
            f.expect("\(id): nothing stays lit behind it", HoverWalk.lit(f.window).isEmpty, HoverWalk.lit(f.window))
        }
    }

    private static let menus = Film.Scene("walk-menu", "A menu: the hand and the arrows take turns, one row is lit", stage: .empty(NSSize(width: 520, height: 460))) { f in
        let b = MButton("More", style: .secondary)
        b.frame = NSRect(x: 40, y: 30, width: 70, height: 28)
        f.root.addSubview(b)
        b.onClick = { OverlaySheet.Demo.menu().present(from: b, at: nil, lit: true) }
        f.click(b); f.wait(0.3)
        f.expect("the button is dark under its menu", !b.isHovered)
        var walk = HoverWalk(f)
        walk.go("Menu", { if MPopover.current == nil { b.onClick?() }; return MPopover.current?.content }, [
            ("down", { key(f, 125) }), ("up", { key(f, 126) }),
            ("closed", { MPopover.current?.dismiss() }),
        ])
        MPopover.current?.dismiss(); f.point(at: b); f.wait(0.3)
        f.expect("and lit again after it", b.isHovered)
    }

    private static let pages = Film.Scene("walk-pages", "Home and a project's page: the pointer wanders while it scrolls", stage: .app) { f in
        guard openFiles(f) != nil else { return }
        f.wc.setPanelOpen(false)
        for (name, place) in [("Project", StagePlace.project(WindowFilms.harbor)), ("Home", .home(project: nil))] {
            f.wc.akari?.show(place); f.wait(1.2)
            var walk = HoverWalk(f)
            walk.steps = 130
            walk.go(name, { f.wc.akari?.page?.view }, lights: false, [])
        }
    }
}
#endif
