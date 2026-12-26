// Part of `--term-selftest guards` (a dev build only, like the rest of it).
#if !MOCHI_LEAN
import AppKit

/// Checks for interface behaviour that needs no session: what a second click does, how a panel slide turns round,
/// hover under open overlays, and web images in Markdown. One off-screen window, nothing fetched (the only hosts
/// named are under .invalid).
@MainActor
enum InterfaceChecks {
    static func run(_ check: (String, Bool) -> Void) async {
        secondClick(check)
        slide(check)
        #if DEBUG   // the made-up pointer (Film)
        hover(check)
        #endif
        imageRules(check)
        await markdownImages(check)
    }

    private static func window() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = PageFlippedView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        w.orderFrontRegardless()
        return w
    }

    // MARK: Files

    private static func secondClick(_ check: (String, Bool) -> Void) {
        let w = window(), other = window()
        defer { w.close(); other.close() }
        func event(_ type: NSEvent.EventType, _ clicks: Int, in win: NSWindow) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil,
                               eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        let s = SecondClick.shared
        var opened = 0
        s.expect(in: w) { opened += 1 }
        let down = s.handle(event(.leftMouseDown, 2, in: w)), up = s.handle(event(.leftMouseUp, 2, in: w))
        let third = s.handle(event(.leftMouseDown, 3, in: w))
        check("files-second-click-taken-once", !down && !up && !third && opened == 1)
        s.expect(in: w) { opened += 1 }
        let elsewhere = s.handle(event(.leftMouseDown, 1, in: w)), after = s.handle(event(.leftMouseUp, 1, in: w))
        check("files-other-click-passes", elsewhere && after && opened == 1)
        s.expect(in: w) { opened += 1 }
        check("files-other-window-passes", s.handle(event(.leftMouseDown, 2, in: other)) && opened == 1)
        s.cancel()
    }

    // MARK: Slides

    private static func slide(_ check: (String, Bool) -> Void) {
        var s = PaneSlide(opening: true, from: 1, layer: CALayer(), travel: -260, open: [], closed: [], crumb: 0, close: {})
        s.started = 10
        check("slide-opens-to-open", s.to == 0)
        check("slide-first-frame-is-start", s.shown(offset: 0, at: 10.005) == 1)
        check("slide-midway", s.shown(offset: -65, at: 10.1) == 0.25)
        check("slide-clamped", s.shown(offset: -400, at: 10.1) == 1 && s.shown(offset: 12, at: 10.1) == 0)
        check("slide-no-presentation", s.shown(offset: nil, at: 10.1) == 1)
        s.opening = false
        check("slide-closes-to-closed", s.to == 1)
    }

    // MARK: Hover

    #if DEBUG
    private static func hover(_ check: (String, Bool) -> Void) {
        let w = window()
        defer { w.close() }
        guard let root = w.contentView else { return }
        let behind = MRow("Behind") {}
        behind.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        root.addSubview(behind)
        Film.pointer = NSPoint(x: 400, y: 300)
        defer { Film.pointer = nil }
        Hover.ask(in: w, .moved)
        check("hover-with-nothing-open", behind.isHovered)

        let body = PageFlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let inside = MRow("Inside") {}
        inside.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        body.addSubview(inside)
        let sheet = MSheet.present(body, in: w, width: 400)
        check("hover-behind-sheet", OverlayHover.covers(behind) && !OverlayHover.covers(inside))
        check("hover-leaves-row-behind", !behind.isHovered)

        let menuRow = MMenuRow("Pick") {}
        let menu = MMenu([.row(menuRow)]).present(from: inside)
        check("hover-menu-over-sheet", OverlayHover.covers(inside) && OverlayHover.covers(behind) && !OverlayHover.covers(menuRow))
        menu?.dismiss()
        check("hover-back-in-sheet", !OverlayHover.covers(inside) && OverlayHover.covers(behind))

        let dialog = PageDialog.present(in: body, title: "Sure?", message: "", buttons: [("Cancel", .secondary)]) { _, _ in }
        check("hover-dialog-over-page", OverlayHover.covers(inside))
        dialog.removeFromSuperview()
        sheet.dismiss()
        Hover.ask(in: w, .moved)
        check("hover-returns-after-close", !OverlayHover.covers(behind) && behind.isHovered)
    }
    #endif

    // MARK: Web images

    private static func imageRules(_ check: (String, Bool) -> Void) {
        func target(_ s: String) -> String? {
            var c = URLComponents()
            c.scheme = WebImages.scheme
            c.host = "web"
            c.path = "/"
            c.queryItems = [URLQueryItem(name: "u", value: s)]
            return c.url.flatMap { WebImages.target(of: $0)?.text }
        }
        let badge = "https://badges.invalid/a/b.svg?x=1&y=a%20b"
        check("images-https", target(badge) == badge)
        check("images-refused", ["http://badges.invalid/a.png", "file:///etc/hosts", "https://me:pw@badges.invalid/a.png", "data:image/png,x", "https:///a.png"]
            .allSatisfy { target($0) == nil })
        check("images-types", WebImages.isImage(mime: "image/svg+xml") && !WebImages.isImage(mime: "text/html") && !WebImages.isImage(mime: nil))
    }

    private static func markdownImages(_ check: (String, Bool) -> Void) async {
        guard MarkdownView.isAvailable else { check("images-renderer", false); return }
        let w = window()
        let view = MarkdownView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        w.contentView?.addSubview(view)
        defer { MarkdownView.forgetWebImages(); MarkdownView.releaseShared(); w.close() }
        var renders = 0
        view.onRendered = { renders += 1 }
        func rendered(_ n: Int) async -> Bool {
            for _ in 0..<200 where renders < n { try? await Task.sleep(nanoseconds: 50_000_000) }
            return renders >= n
        }
        func page(_ js: String) async -> String {
            await withCheckedContinuation { c in view.evaluate(js) { c.resume(returning: $0) } }
        }
        let count = "[document.querySelectorAll('.mochi-img').length, document.querySelectorAll('img').length].join()"
        let one = "https://badges.invalid/one.svg", two = "https://badges.invalid/two.svg"
        let text = "# ![Logo](\(one)) Title\n\n[![Build](\(two))](https://example.invalid)\n\n![Old](http://badges.invalid/old.png)\n"
        let file = URL(fileURLWithPath: NSTemporaryDirectory() + "mochi-images-check.md")

        view.show(markdown: text, file: file, keepScroll: false)
        check("images-page-renders", await rendered(1))
        check("images-placeholders", await page(count) == "3,0")
        check("images-heading-text", await page("document.querySelector('h1').textContent.trim()") == "Title")
        check("images-off-by-default", MarkdownView.canLoadWebImages && !MarkdownView.mayLoadWebImage(one))
        MarkdownView.loadWebImages()
        check("images-after-click", await rendered(2) && MarkdownView.mayLoadWebImage(one) && MarkdownView.mayLoadWebImage(two) && !MarkdownView.canLoadWebImages)

        // Another document asks again, and an answer's click covers only what was there.
        let answer = URL(fileURLWithPath: NSTemporaryDirectory() + "mochi-images-answer.md")
        view.show(markdown: "![a](\(one))", file: answer, keepScroll: false, fromClaude: true)
        check("images-next-document-asks", await rendered(3) && !MarkdownView.mayLoadWebImage(one) && MarkdownView.canLoadWebImages)
        MarkdownView.loadWebImages()
        _ = await rendered(4)
        view.show(markdown: "![a](\(one)) ![b](\(two))", file: answer, keepScroll: true, fromClaude: true)
        check("images-answer-grew", await rendered(5) && MarkdownView.mayLoadWebImage(one) && !MarkdownView.mayLoadWebImage(two) && MarkdownView.canLoadWebImages)
    }
}
#endif
