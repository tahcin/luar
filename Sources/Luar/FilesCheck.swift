#if DEBUG && !MOCHI_LEAN
import AppKit

/// The Files page used the way a person does, off screen, on the panel preview's own sample project:
///
///     MOCHI_LOOK=akari MOCHI_FILES_CHECK=<folder for pictures> <debug binary> --component-png panel <out.png> --page files
///
/// Clicks and keys are events sent to the preview's window. Not tried here, because it would open things on the screen:
/// a double click (the editor), Space on a file (Quick Look), and the menu's rows.
@MainActor enum FilesCheck {
    static let folder = ProcessInfo.processInfo.environment["MOCHI_FILES_CHECK"]
    private static var failed = 0, ran = false

    static func run(_ page: FilesPage) {
        guard let folder, !ran, let w = page.view.window, let sheet = page.view.subviews.first as? FilesSheet,
              let outline = find(FilesOutline.self, in: sheet), let search = find(MSearchField.self, in: sheet), let root = page.root else { return }
        ran = true
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func row(_ name: String) -> Int { (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? FileNode)?.name == name } ?? -1 }
        func cell(_ name: String) -> FileRow? { let r = row(name); return r < 0 ? nil : outline.view(atColumn: 0, row: r, makeIfNecessary: true) as? FileRow }
        func names() -> [String] { (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? FileNode)?.name } }
        func mouse(_ t: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func at(_ name: String, x: CGFloat = 80) -> NSPoint { let r = outline.rect(ofRow: row(name)); return outline.convert(NSPoint(x: x, y: r.midY), to: nil) }
        func click(_ p: NSPoint) { NSApp.postEvent(mouse(.leftMouseUp, p), atStart: false); w.sendEvent(mouse(.leftMouseDown, p)); wait(0.6) }
        func key(_ code: UInt16, _ s: String) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code)!
            w.firstResponder?.keyDown(with: e)
            wait(0.4)
        }
        func shot(_ name: String) { wait(0.3); picture(w, folder + "/" + name + ".png") }

        var opened: [String] = []
        let was = OpenRouter.showFile
        OpenRouter.showFile = { url, _ in opened.append(url.lastPathComponent) }
        defer { OpenRouter.showFile = was }

        check("changed folders start open", names().contains("queue.ts"), names())
        check("spoken: new file", cell("backoff.ts")?.accessibilityValue() as? String == "New, 5 added, touched by Claude", cell("backoff.ts")?.accessibilityValue() ?? "-")
        click(at("docs"))
        check("click opens a folder", names().contains("release-2.4.md"), names())
        check("a click takes the keyboard for the tree", w.firstResponder === outline)
        click(at("docs"))
        check("and closes it", !names().contains("release-2.4.md"))
        click(at("uploads"))
        check("a closed folder sums up", cell("uploads")?.accessibilityValue() as? String == "3 changed files, touched by Claude", cell("uploads")?.accessibilityValue() ?? "-")
        shot("folded")
        key(49, " ")
        check("Space opens a folder", names().contains("queue.ts"))
        click(NSPoint(x: outline.convert(NSPoint(x: 4, y: 0), to: nil).x, y: at("README.md").y))
        check("the margin is not a row", opened.isEmpty, opened)
        click(at("send.ts", x: 120))
        SecondClick.shared.cancel()
        check("one click previews", opened == ["send.ts"], opened)
        key(126, String(UnicodeScalar(NSUpArrowFunctionKey)!)); key(36, "\r")
        check("arrow and Return", opened == ["send.ts", "queue.ts"], opened)

        for (name, point) in [("row", at("queue.ts")), ("title", sheet.title.convert(NSPoint(x: 20, y: 17), to: nil)), ("blank", NSPoint(x: at("docs").x, y: 60))] {
            w.sendEvent(mouse(.rightMouseDown, point)); wait(0.4)
            check("menu: \(name)", MPopover.current != nil)
            shot("menu-\(name)")
            MPopover.current?.dismiss()
            wait(0.4)
        }

        let writer = outline.item(atRow: row("queue.ts")).flatMap { page.outlineView(outline, pasteboardWriterForItem: $0) } as? NSPasteboardItem
        check("drag carries the file", writer?.string(forType: .fileURL)?.hasSuffix("src/uploads/queue.ts") == true)

        page.focusFilter()
        check("⌘F puts the caret in the field", search.field.currentEditor() != nil)
        search.stringValue = "upl"; search.onChange?("upl"); wait(0.3)
        check("results are flat", names().contains("UploadTray.tsx") && !names().contains("src"), names())
        shot("find")
        search.onSubmit?("upl")
        check("Return opens the first result", opened.count == 3, opened)
        search.stringValue = ""; search.onChange?(""); wait(0.3)
        check("cleared: the tree is back as it was", names().contains("queue.ts") && names().contains("docs"), names())

        let button = sheet.touched.convert(NSPoint(x: 30, y: 14), to: nil)
        w.sendEvent(mouse(.leftMouseDown, button)); w.sendEvent(mouse(.leftMouseUp, button)); wait(0.4)
        check("only what Claude touched", names() == ["backoff.ts"], names())
        shot("touched")
        check("reveal clears the filter", page.reveal(path: root + "/docs/release-2.4.md") && names().contains("queue.ts") && names().contains("release-2.4.md") && !sheet.touched.isSelected)
        check("and selects", (outline.item(atRow: outline.selectedRow) as? FileNode)?.name == "release-2.4.md")

        try? "one\ntwo\n".write(toFile: root + "/src/uploads/later.ts", atomically: true, encoding: .utf8)
        wait(3)
        check("a new file appears with its lines", cell("later.ts")?.accessibilityValue() as? String == "New, 2 added", cell("later.ts")?.accessibilityValue() ?? "-")
        try? "one\ntwo\nthree\n".write(toFile: root + "/src/uploads/later.ts", atomically: true, encoding: .utf8)
        wait(3)
        check("its lines follow", cell("later.ts")?.accessibilityValue() as? String == "New, 3 added", cell("later.ts")?.accessibilityValue() ?? "-")

        // Hidden and shown again; then built anew, as when the panel was closed.
        click(at("src"))
        page.setVisible(false)
        let again = FilesPage()
        again.view.frame = page.view.bounds
        page.view.addSubview(again.view)
        again.setContext(SidePanelContext(cwd: root, isClaude: false)); again.setVisible(true); wait(1.5)
        let tree = find(FilesOutline.self, in: again.view)!
        check("a folder folded by hand stays folded", !(0..<tree.numberOfRows).contains { (tree.item(atRow: $0) as? FileNode)?.name == "uploads" })
        // what was looked for in one session doesn't stand there in the next
        let one = UUID(), other = UUID(), field = find(MSearchField.self, in: again.view)
        again.setContext(SidePanelContext(tabId: one, cwd: root, isClaude: true)); wait(0.3)
        field?.stringValue = "queue"; field?.onChange?("queue"); wait(0.3)
        again.setContext(SidePanelContext(tabId: one, cwd: root, isClaude: true)); wait(0.1)
        check("a search stays while the session does", field?.stringValue == "queue", field?.stringValue ?? "no field")
        again.setContext(SidePanelContext(tabId: other, cwd: root, isClaude: true)); wait(0.5)
        check("and goes with it", field?.stringValue == "" && tree.numberOfRows > 0, field?.stringValue ?? "no field")
        sheet.isHidden = true
        let base = (root as NSString).deletingLastPathComponent, long = base + "/a-project-with-quite-a-long-name-indeed"
        try? FileManager.default.createDirectory(atPath: long, withIntermediateDirectories: true)
        again.setContext(SidePanelContext(cwd: long, isClaude: false)); wait(1)
        shot("empty-folder")
        for i in 0..<60 { try? "x\n".write(toFile: long + "/file \(i).txt", atomically: true, encoding: .utf8) }
        wait(2)
        check("an empty folder fills", tree.numberOfRows == 60, tree.numberOfRows)
        tree.scrollRowToVisible(40)
        shot("scrolled")
        again.setContext(SidePanelContext(isClaude: false)); wait(0.5)
        shot("no-folder")
        again.setVisible(false); again.view.removeFromSuperview(); sheet.isHidden = false
        page.setVisible(true); wait(0.5)
        print(failed == 0 ? "files check: all right" : "files check: \(failed) failed")
    }

    private static func check(_ what: String, _ ok: Bool, _ got: Any = "") { if !ok { failed += 1 }; print(ok ? "  ok   \(what)" : "  FAIL \(what) \(got)") }
    private static func find<T: NSView>(_ t: T.Type, in v: NSView) -> T? {
        if let x = v as? T { return x }
        for s in v.subviews { if let x = find(t, in: s) { return x } }
        return nil
    }
    private static func picture(_ w: NSWindow, _ path: String) {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        w.displayIfNeeded()
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
              let shot = unsafeBitCast(f, to: Capture.self)(.null, 8, UInt32(w.windowNumber), 1)?.takeRetainedValue() else { return }
        try? NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
