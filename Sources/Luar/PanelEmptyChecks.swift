#if DEBUG && !MOCHI_LEAN
import AppKit

/// `--component-png panel x.png --empty --where bare --check-empty`: a page with nothing on it has its drawing in one place,
/// whichever page it is and however it came to it: opened, restored before the panel had a size, resized, left and come back
/// to, or one empty state after another. Tasks is the measure.
@MainActor enum PanelEmptyChecks {
    private static var failed = 0
    private static func check(_ what: String, _ ok: Bool, _ more: String = "") { print(ok ? "ok   " : "FAIL ", what, ok ? "" : more); if !ok { failed += 1 } }
    private static func all<T: NSView>(_ v: NSView, _ t: T.Type) -> [T] { v.isHidden ? [] : ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { all($0, t) } }
    /// The drawing, from the top left corner of the panel.
    private static func art(_ panel: NSView) -> (name: String, frame: NSRect)? {
        guard let a = all(panel, ArtScene.self).first else { return nil }
        var r = a.convert(a.bounds, to: panel)
        if !panel.isFlipped { r.origin.y = panel.bounds.height - r.maxY }
        return (a.name, r)
    }

    static func run(_ panel: SidePanelController, _ sample: PanelSample, _ window: NSWindow, _ wait: (Double) -> Void) -> Never {
        let paper = panel.view.superview!, pages = ["diff", "files", "preview", "pr"]
        func size(_ p: SidePanelController, _ w: CGFloat, _ h: CGFloat) {
            window.setContentSize(NSSize(width: w + 32, height: h + 32))
            paper.frame = NSRect(x: 16, y: 16, width: w, height: h)
            p.view.frame = paper.bounds
        }
        func settle(_ p: SidePanelController) {
            for _ in 0..<40 { wait(0.1); if art(p.view) != nil { break } }
            wait(0.5)
            window.layoutIfNeeded()
        }
        /// Where Tasks has it at this size.
        func measure(_ p: SidePanelController) -> NSRect { p.show("tasks"); settle(p); return art(p.view)?.frame ?? .zero }
        func same(_ what: String, _ p: SidePanelController, _ tasks: NSRect) {
            guard let a = art(p.view) else { return check(what + ": a drawing", false) }
            check("\(what): \(a.name), where Tasks has it", abs(a.frame.minY - tasks.minY) <= 1 && abs(a.frame.midX - tasks.midX) <= 1 && a.frame.size == tasks.size, "\(a.frame), Tasks \(tasks)")
            let under = all(p.view, MWords.self).map { w -> CGFloat in let q = w.convert(w.bounds, to: p.view); return (p.view.isFlipped ? q.minY : p.view.bounds.height - q.maxY) - a.frame.maxY }.filter { $0 >= 0 }.min() ?? -1
            check("\(what): its words 20 under it", abs(under - 20) <= 1, "\(under)")
        }

        for (w, h) in [(518, 884), (360, 700), (518, 520), (700, 1100)] as [(CGFloat, CGFloat)] {
            size(panel, w, h)
            let tasks = measure(panel)
            check("Tasks, \(Int(w)) by \(Int(h)): in the middle, of the one size", abs(tasks.midX - w / 2) <= 1 && tasks.width == 200, "\(tasks)")
            for p in pages { panel.show(p); settle(panel); same("\(p), \(Int(w)) by \(Int(h))", panel, tasks) }
        }
        // the name of a file that isn't there stands above the drawing and changes nothing about its place
        let tasks = measure(panel)
        panel.show("preview")
        OpenRouter.showFile?(URL(fileURLWithPath: sample.root + "/gone.txt"), nil)
        settle(panel); same("a file that is gone", panel, tasks)

        // As a launch does it: the page of last time is there before the panel has a size.
        panel.setVisible(false); panel.view.removeFromSuperview()
        for page in pages {
            let p = SidePanelController()
            p.register(PanelPages.all(changed: { _ in nil }))
            p.view.frame = .zero
            p.show(page)
            p.setContext(sample.context)
            p.setVisible(true)
            paper.addSubview(p.view)
            wait(0.8)
            size(p, 400, 807); settle(p)
            let before = art(p.view)
            let tall = measure(p)
            check("\(page), restored before there was a size: \(before?.name ?? "no drawing"), where Tasks has it", abs((before?.frame.minY ?? -99) - tall.minY) <= 1, "\(String(describing: before)), Tasks \(tall)")
            p.show(page); settle(p); same("\(page), come back to", p, tall)
            size(p, 440, 600); settle(p)
            let low = art(p.view)
            let lower = measure(p)
            check("\(page), resized: where Tasks has it", abs((low?.frame.minY ?? -99) - lower.minY) <= 1, "\(String(describing: low)), Tasks \(lower)")
            if page == "diff" || page == "pr" { after(p, page, lower, window, same) }
            p.setVisible(false); p.view.removeFromSuperview()
        }
        print(failed == 0 ? "all good" : "\(failed) failed")
        sample.remove()
        exit(failed == 0 ? 0 : 1)
    }

    /// One empty state after another, with fewer words and more, with a button, with the switches above and a line below.
    private static func after(_ p: SidePanelController, _ page: String, _ tasks: NSRect, _ window: NSWindow, _ same: (String, SidePanelController, NSRect) -> Void) {
        let texts = ["Short.", "When Claude edits a file, you can read it here line by line.", String(repeating: "Words that need more than the two lines there usually are. ", count: 4), "Short again."]
        p.show(page)
        window.layoutIfNeeded()
        for (i, t) in texts.enumerated() {
            let button = i % 2 == 1 ? ChangesScene.Button(word: "Look again", run: {}) : nil, name = i % 2 == 0 ? "nothing-changed" : "clean-sheet"
            if let v = all(p.view, ChangesView.self).first {
                for (what, switches, said) in [("alone", false, false), ("under the switches", true, false), ("with a line below", true, true), ("alone again", false, false)] {
                    var s = ChangesScene()
                    s.body = .empty(.scene(name), title: "State \(i)", text: t, button: button)
                    if switches { s.switches = [(.turn, "This turn"), (.all, "Everything")] }
                    if said { s.said = .init(text: "main is 3 commits behind.") }
                    v.show(s)
                    window.layoutIfNeeded()
                    same("Changes, empty state \(i) after another, \(what)", p, tasks)
                }
            } else if let v = all(p.view, PRBoard.self).first {
                v.show(.empty(.scene(name), title: "State \(i)", text: t, button: button))
                window.layoutIfNeeded()
                same("Pull request, empty state \(i) after another", p, tasks)
            } else { check("\(page): its view", false) }
        }
    }
}
#endif
