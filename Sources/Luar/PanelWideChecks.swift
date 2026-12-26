#if DEBUG && !MOCHI_LEAN
import AppKit

/// The side panel at every width, used the way a person does: part of `--component-png panel … --check`, or alone with
/// `--check-wide` instead (about half a minute).
@MainActor enum PanelWideChecks {
    static func run(_ panel: SidePanelController, _ sample: PanelSample, _ window: NSWindow, _ wait: (Double) -> Void) {
        func check(_ name: String, _ ok: Bool, _ why: Any = "") { PanelChecks.check(name, ok, why) }
        func all<V: NSView>(_ v: NSView, _ t: V.Type) -> [V] { v.subviews.flatMap { all($0, t) + (($0 as? V).map { [$0] } ?? []) } }
        func width(_ w: CGFloat) { panel.view.setFrameSize(NSSize(width: w, height: panel.view.frame.height)); panel.view.layoutSubtreeIfNeeded() }

        previewFiles(panel, sample, window, wait)

        // MARK: the rules
        var on = false, turns = 0
        for w in [700, 779, 780, 760, 741, 779, 745, 790, 739, 760, 779] as [CGFloat] { let now = PanelSpan.files.holds(w, on); if now != on { turns += 1; on = now } }
        check("a width that wavers at the threshold turns the page once each way", turns == 2 && !on, turns)
        check("the tree's width", [FilesSplit.width(0, in: 1100), FilesSplit.width(500, in: 1100), FilesSplit.width(500, in: 780), FilesSplit.width(100, in: 1100)] == [300, 500, 360, 220])
        let late = PanelLate()
        var got: [Int] = []
        for i in 1...5 { late.ask(after: 0.05) { got.append(i) } }
        wait(0.2)
        check("of five asked for only the last is done", got == [5] && !late.isWaiting, got)
        late.ask(after: 0.05) { got.append(6) }; late.ask(after: 0) { got.append(7) }; wait(0.15)
        check("one for now takes the place of one for later", got == [5, 7], got)

        // From tab to tab: how long until it is drawn, how it stands after, and that nothing moves by itself afterwards.
        for w in [518, 1440] as [CGFloat] {
            width(w)
            for round in 1...2 {
                var said: [String] = []
                for p in PanelPages.all().map(\.id) {
                    let t = CACurrentMediaTime()
                    panel.select(p); panel.view.layoutSubtreeIfNeeded(); window.displayIfNeeded(); CATransaction.flush()
                    said.append(p + String(format: " %.0f", (CACurrentMediaTime() - t) * 1000))
                    wait(0.5)
                }
                print("      tabs at \(Int(w)), round \(round), ms: " + said.joined(separator: ", "))
            }
        }
        // Where the reader is in each page stays while another is looked at.
        width(518)
        func scrolls(_ v: NSView) -> [NSScrollView] { all(v, NSScrollView.self).filter { !$0.isHiddenOrHasHiddenAncestor && ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 60 } }
        let high = panel.view.frame.height
        panel.view.setFrameSize(NSSize(width: 518, height: 300))
        for p in ["details", "diff", "files", "tasks"] {
            panel.select(p); wait(0.6)
            guard let s = scrolls(panel.page(p)!.view).first else { print("      \(p) has nothing to scroll"); continue }
            s.contentView.scroll(to: NSPoint(x: 0, y: 50)); s.reflectScrolledClipView(s.contentView); wait(0.1)
            panel.select(p == "files" ? "details" : "files"); wait(0.4); panel.select(p); wait(0.8)
            check("\(p): scrolled as it was, after another tab", abs(s.contentView.bounds.minY - 50) < 1.5, s.contentView.bounds.minY)
        }
        panel.view.setFrameSize(NSSize(width: 518, height: high))

        // MARK: two columns
        width(518); panel.select("details"); wait(1.2)
        let column = all(panel.view, PanelColumn.self).first
        check("Overview, narrow: one column", column?.isPaired == false)
        width(1100)
        check("wide: two", column?.isPaired == true)
        width(850)
        check("and still at 850, on the way back", column?.isPaired == true)
        width(518)
        check("narrow again", column?.isPaired == false)

        // MARK: Files
        panel.select("files"); wait(1.5)
        guard let page = panel.page("files") as? FilesPage, let sheet = page.view.subviews.first as? FilesSheet, let tree = all(sheet, FilesOutline.self).first,
              let search = all(sheet, MSearchField.self).first else { return check("the Files page", false) }
        func names() -> [String] { (0..<tree.numberOfRows).compactMap { (tree.item(atRow: $0) as? FileNode)?.name } }
        func row(_ n: String) -> Int { names().firstIndex(of: n) ?? -1 }
        func lit() -> String { (tree.item(atRow: tree.selectedRow) as? FileNode)?.name ?? "-" }
        func click(_ n: String) {
            let r = tree.rect(ofRow: row(n)), p = tree.convert(NSPoint(x: 90, y: r.midY), to: nil)
            func e(_ t: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
            NSApp.postEvent(e(.leftMouseUp), atStart: false); window.sendEvent(e(.leftMouseDown))
        }
        func key(_ code: UInt16, _ s: Int, _ pause: Double = 0) {
            let c = String(UnicodeScalar(s)!)
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!
            if window.firstResponder?.performKeyEquivalent(with: e) != true { window.sendEvent(e) }
            if pause > 0 { wait(pause) }
        }
        var opened: [String] = []
        let was = OpenRouter.showFile
        OpenRouter.showFile = { u, _ in opened.append(u.lastPathComponent) }
        check("narrow: only the tree", !sheet.isWide && !all(sheet, PreviewBar.self).contains { !$0.isHiddenOrHasHiddenAncestor })
        click("docs"); wait(0.5)
        let before = names()
        width(1100); wait(0.4)
        guard let file = page.fileBeside else { return check("the file's side", false) }
        check("wide: a place for the file, the tree as it was", sheet.isWide && names() == before && file.file == nil, names())
        click("queue.ts"); wait(0.5)
        check("a click shows the file beside the tree", file.file?.lastPathComponent == "queue.ts" && opened.isEmpty && window.firstResponder === tree, file.file?.lastPathComponent ?? "-")
        let reads = PreviewPage.reads.get()
        for _ in 0..<4 { key(125, NSDownArrowFunctionKey, 0.03) }
        wait(0.5)
        check("the arrow keys go past files without loading them", file.file?.lastPathComponent == lit() && PreviewPage.reads.get() - reads <= 1, [lit(), "\(PreviewPage.reads.get() - reads) read"])
        check("and stay in the tree", window.firstResponder === tree)
        click("queue.ts"); wait(0.4); key(36, 13, 0.4)
        check("Return: the keyboard is in the file", (window.firstResponder as? NSView)?.isDescendant(of: file.view) == true, window.firstResponder as Any)
        key(53, 27, 0.2)
        check("Escape: back in the tree", window.firstResponder === tree, window.firstResponder as Any)
        let here = lit()
        width(518); wait(0.2)
        check("narrow again: the same row, the same folders, the keyboard still there", !sheet.isWide && lit() == here && names() == before && window.firstResponder === tree, [lit()] + names())
        width(1440); wait(0.4)
        check("and wide: the same file", file.file?.lastPathComponent == here)

        // The edge between them.
        if let edge = all(sheet, ResizeEdge.self).first(where: { !$0.isHidden }) {
            func pull(_ dx: CGFloat, _ n: Int = 1, _ up: Bool = true) {
                let p = edge.convert(NSPoint(x: edge.bounds.midX, y: 300), to: nil)
                func e(_ t: NSEvent.EventType, _ x: CGFloat) -> NSEvent { NSEvent.mouseEvent(with: t, location: NSPoint(x: p.x + x, y: p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1)! }
                edge.mouseDown(with: e(.leftMouseDown, 0))
                if n == 2 { return }
                for k in 1...4 { edge.mouseDragged(with: e(.leftMouseDragged, dx * CGFloat(k) / 4)) }
                if up { edge.mouseUp(with: e(.leftMouseUp, dx)) }
            }
            pull(0, 2)
            let start = file.view.frame.minX
            pull(90); wait(0.4)
            check("the edge between them can be dragged", abs(file.view.frame.minX - start - 90) < 1.5 && tree.frame.width < file.view.frame.minX, [start, file.view.frame.minX])
            pull(900); wait(0.4)
            check("not further than its most", abs(file.view.frame.minX - FilesSplit.most) < 1.5, file.view.frame.minX)
            pull(0, 2); wait(0.4)
            check("a double click puts it back", abs(file.view.frame.minX - start) < 1.5, file.view.frame.minX)
        } else { check("an edge to drag", false) }
        let bar = all(file.view, PreviewBar.self).first
        bar?.close.onClick?(); wait(0.4)
        check("closed beside the tree: nothing chosen, the folders as they were", file.file == nil && tree.selectedRow < 0 && names() == before && !all(file.view, PreviewClosed.self).isEmpty, [lit()])
        width(700); wait(0.2); width(1440); wait(0.3)
        check("and it stays closed", file.file == nil)
        click(here); wait(0.4)

        page.focusFilter()
        search.stringValue = "ts"; search.onChange?("ts"); wait(0.5)
        check("what is found first shows", file.file?.lastPathComponent == lit() && names().count > 3, names())
        search.stringValue = ""; search.onChange?(""); wait(0.4)
        check("cleared without choosing: the file from before", file.file?.lastPathComponent == here && lit() == here, [file.file?.lastPathComponent ?? "-", lit()])
        search.stringValue = "picker"; search.onChange?("picker"); wait(0.2)
        _ = search.onMove?(1); wait(0.4)
        search.stringValue = ""; search.onChange?(""); wait(0.4)
        check("cleared after choosing: that file, found in the tree", file.file?.lastPathComponent == "PhotoPicker.tsx" && lit() == "PhotoPicker.tsx", [file.file?.lastPathComponent ?? "-", lit()])

        try? FileManager.default.removeItem(atPath: sample.root + "/src/uploads/types.ts"); wait(3)
        click("types.ts"); wait(0.5)
        check("a deleted file says so", all(file.view, MWords.self).contains { $0.text == "This file was deleted" } || all(file.view, MEmptyState.self).contains { !$0.isHidden && $0.accessibilityLabel()?.contains("deleted") == true })

        // MARK: Markdown, and the one web view the two pages share
        func js(_ m: MarkdownView?, _ s: String) -> String { var out = "nothing"; m?.evaluate(s) { out = $0 }; wait(0.3); return out }
        /// Off screen WebKit draws, and so looks, when it likes.
        func soon(_ m: MarkdownView?, _ s: String, _ want: String) -> String { var got = ""; for _ in 0..<12 { got = js(m, s); if got.hasPrefix(want) { break } }; return got }
        func text(_ v: NSView) -> MarkdownView? { all(v, MarkdownView.self).first }
        click("release-2.4.md"); wait(2.5)
        let rail = "document.documentElement.hasAttribute('data-rail') + ' ' + document.querySelectorAll('#rail a').length + ' ' + (document.querySelector('#rail .here') || {textContent: '-'}).textContent"
        let first = soon(text(file.view), rail, "true 4 -")
        check("Markdown beside the tree, with its outline", text(file.view)?.hasPage == true && first == "true 4 -", first)
        width(1100); wait(0.4)
        check("without room for it, none", soon(text(file.view), rail, "false").hasPrefix("false"))
        OpenRouter.showFile = was
        OpenRouter.showFile?(URL(fileURLWithPath: sample.root + "/README.md"), nil); wait(1.5)
        let preview = panel.page("preview")!
        check("Preview takes the web view", text(preview.view)?.hasPage == true && js(text(preview.view), "document.querySelector('h1').textContent") == "Harbor")
        panel.select("files"); wait(1.2)
        check("Files has it back, with its own document", js(text(file.view), "document.querySelector('h1').textContent") == "Quieter mornings")
        try? (0..<12).map { "## Part \($0)\n\n" + String(repeating: "Some words that go on for a while and wrap where the column ends. ", count: 12) + "\n" }.joined(separator: "\n")
            .write(toFile: sample.root + "/docs/long.md", atomically: true, encoding: .utf8)
        OpenRouter.showFile?(URL(fileURLWithPath: sample.root + "/docs/long.md"), nil); wait(1.2)
        _ = js(text(preview.view), "document.querySelectorAll('h2')[4].scrollIntoView(), 1")
        width(700); wait(0.4); width(1100); wait(0.4)
        let top = Double(js(text(preview.view), "document.querySelectorAll('h2')[4].getBoundingClientRect().top")) ?? 999
        check("wider and narrower: the reader stays at the same line", abs(top) < 40, top)
        _ = js(text(preview.view), "window.dispatchEvent(new Event('scroll')), 1")
        check("and the outline says where", soon(text(preview.view), rail, "true 12 Part 4") == "true 12 Part 4", js(text(preview.view), rail))
        width(1440)
    }

    /// Choosing a file under its name, closing it, and what comes back.
    private static func previewFiles(_ panel: SidePanelController, _ sample: PanelSample, _ window: NSWindow, _ wait: (Double) -> Void) {
        func check(_ name: String, _ ok: Bool, _ why: Any = "") { PanelChecks.check(name, ok, why) }
        func all<V: NSView>(_ v: NSView, _ t: V.Type) -> [V] { v.subviews.flatMap { all($0, t) + (($0 as? V).map { [$0] } ?? []) } }
        func key(_ code: UInt16, _ s: Int) {
            let c = String(UnicodeScalar(s)!)
            window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!)
        }
        // A big repository: three thousand Markdown files among thirty thousand.
        let root = sample.root, fm = FileManager.default
        for d in 0..<30 {
            try? fm.createDirectory(atPath: root + "/many/d\(d)", withIntermediateDirectories: true)
            for i in 0..<100 { fm.createFile(atPath: root + "/many/d\(d)/note\(i).md", contents: Data("# Note \(d) \(i)\n\nWords.\n".utf8)) }
        }
        defer { try? fm.removeItem(atPath: root + "/many") }
        panel.select("preview"); wait(2)
        guard let page = panel.page("preview") as? PreviewPage, let bar = all(page.view, PreviewBar.self).first else { return check("the Preview page", false) }
        page.open(URL(fileURLWithPath: root + "/docs/release-2.4.md"), line: nil); wait(2)
        var chooser: PreviewChooser? { MPopover.current?.content as? PreviewChooser }
        var times: [Double] = []
        for _ in 0..<5 {
            let t = CACurrentMediaTime()
            bar.choice.onClick?()
            window.displayIfNeeded(); CATransaction.flush()
            times.append((CACurrentMediaTime() - t) * 1000)
            guard chooser != nil else { return check("the list opens", false) }
            MPopover.current?.dismiss(); wait(0.3)
        }
        print("      the list, from click to drawn: " + times.map { String(format: "%.1f", $0) }.joined(separator: " ") + " ms")
        let t = CACurrentMediaTime()
        _ = (0..<3000).map { MMenuRow("note\($0).md", symbol: "file") {} }
        print("      three thousand rows, as it made them before: " + String(format: "%.0f ms", (CACurrentMediaTime() - t) * 1000))
        check("it is there in a frame or two", (times.dropFirst().min() ?? 99) < 25, times)

        bar.choice.onClick?(); wait(0.3)
        guard let list = chooser else { return check("the list", false) }
        check("its control looks pressed", bar.choice.menuIsOpen)
        check("the file that shows is ticked and lit", list.litForChecks == "release-2.4.md" && list.rowsForChecks.filter(\.isChecked).count == 1, list.litForChecks ?? "-")
        check("the project's Markdown is in it", list.rowsForChecks.contains { $0.title == "README.md" } && list.rowsForChecks.count <= 50, list.rowsForChecks.count)
        let size = list.frame.size
        list.fieldForChecks.stringValue = "queue"; list.fieldForChecks.onChange?("queue"); wait(0.1)
        check("typing finds any file", list.rowsForChecks.first?.title.hasPrefix("queue") == true && list.litForChecks == list.rowsForChecks.first?.title, list.rowsForChecks.map(\.title))
        list.fieldForChecks.stringValue = "zzzz"; list.fieldForChecks.onChange?("zzzz"); wait(0.1)
        check("and it keeps its size", list.frame.size == size && list.rowsForChecks.isEmpty, list.frame.size)
        list.fieldForChecks.stringValue = ""; list.fieldForChecks.onChange?("")
        for _ in 0..<list.rowsForChecks.count { _ = list.fieldForChecks.onMove?(1) }
        check("the arrows go round, and what is lit is in view", list.litForChecks != nil)
        for _ in 0..<3 { _ = list.fieldForChecks.onMove?(-1) }
        let seen = list.scrollForChecks.documentVisibleRect
        check("the last rows are scrolled to", list.rowsForChecks.first { $0.isHovered }.map { seen.insetBy(dx: 0, dy: -1).contains($0.frame) } == true, seen)
        key(53, 27); wait(0.3)
        check("Escape closes it, and the control is itself again", chooser == nil && !bar.choice.menuIsOpen)

        // Never an empty frame between two files.
        func blank() -> Bool { !all(page.view, PreviewCodeView.self).contains { !$0.isHiddenOrHasHiddenAncestor } && !all(page.view, MarkdownView.self).contains { $0.hasPage && ($0.subviews.last?.alphaValue ?? 0) > 0 } }
        var empty = 0
        for f in ["src/uploads/queue.ts", "README.md", "src/uploads/send.ts", "docs/release-2.4.md", "docs/offline-uploads.md"] {
            page.open(URL(fileURLWithPath: root + "/" + f), line: nil)
            for _ in 0..<40 { wait(0.01); if blank() { empty += 1 } }
        }
        check("from file to file something is always there", empty == 0, "\(empty) of 200 looks were empty")

        // Closed, and opened again where it was.
        let long = root + "/src/long.ts"
        try? (0..<400).map { "const line\($0) = \($0)" }.joined(separator: "\n").write(toFile: long, atomically: true, encoding: .utf8)
        page.open(URL(fileURLWithPath: long), line: nil); wait(0.6)
        all(page.view, PreviewCodeView.self).first?.scroll(toY: 2400); wait(0.2)
        bar.close.onClick?(); wait(0.4)
        let rows = all(page.view, PreviewClosed.self).first.map { all($0, MRow.self) } ?? []
        check("closed: nothing open, the last files as rows", page.file == nil && rows.contains { $0.title == "long.ts" } && rows.count <= 6 && bar.close.isHidden, rows.map(\.title))
        check("nothing on disk is touched", fm.fileExists(atPath: long))
        panel.select("details"); wait(0.3); panel.select("preview"); wait(0.6)
        check("and nothing comes by itself", page.file == nil)
        rows.first { $0.title == "long.ts" }?.perform(); wait(0.6)
        let y = all(page.view, PreviewCodeView.self).first?.scrollY ?? 0
        check("one click opens it where it was", page.file?.lastPathComponent == "long.ts" && abs(y - 2400) < 2, [page.file?.path ?? "-", "\(y)"])

        // Each session has its own.
        let mine = sample.context
        var other = mine
        other.tabId = UUID()
        panel.setContext(other); panel.select("preview"); wait(0.5)
        check("another session has nothing open", page.file == nil)
        page.open(URL(fileURLWithPath: root + "/README.md"), line: nil); wait(0.6)
        panel.setContext(mine); panel.select("preview"); wait(0.8)
        let back = all(page.view, PreviewCodeView.self).first?.scrollY ?? 0
        check("this one still has its file, where it was", page.file?.lastPathComponent == "long.ts" && abs(back - 2400) < 2, [page.file?.lastPathComponent ?? "-", "\(back)"])
        PreviewMemories.save()
        let kept = (UserDefaults.standard.dictionary(forKey: "akari.preview.sessions") ?? [:]).compactMapValues { PreviewMemory($0 as? [String: Any]) }
        check("written down for after a restart", kept[mine.tabId!.uuidString]?.open?.hasSuffix("/src/long.ts") == true && kept[other.tabId!.uuidString]?.open?.hasSuffix("/harbor/README.md") == true, kept)
        bar.close.onClick?(); wait(0.3)
    }
}
#endif
