#if DEBUG
import AppKit

/// The films of Settings going from page to page (Film.swift says how to run them), on made-up accounts and sessions.
@MainActor enum SettingsFilms {
    static var all: [Film.Scene] { pages }

    private static func scene(_ name: String, _ says: String, _ run: @escaping @MainActor (Film, SettingsSheet) -> Void) -> Film.Scene {
        Film.Scene(name, says, stage: .app) { f in
            SettingsSheet.sample = SettingsPreview.facts(busy: false, accounts: nil, set: "")
            AccountFiles.sample = SettingsPreview.files
            SettingsUsage.sample = ("214 MB", "0.3%")
            f.wc.desk?.sample = SideSample.make(busy: false)
            _ = SheetWarmup.now(f.wc)
            f.settle()
            f.wc.showSettings(.general)
            f.settle()
            guard let s = f.wc.currentPage as? SettingsSheet, let paper = MSheet.current?.surface.paper else { return f.fault("no Settings") }
            f.look(at: paper)
            run(f, s)
        }
    }

    private static let pages: [Film.Scene] = [
        scene("settings-pages", "Settings from page to page, by a click on the list: neighbours, far apart, the night, a slip, a page that comes late") { f, s in
            /// The pointer comes to the row and clicks a moment later, as a hand does.
            @MainActor func click(_ title: String, _ t: SettingsTab) {
                f.point(at: s.listRow(t)); f.wait(0.25)
                f.take(title, for: 0.6) { if let r = s.listRow(t) { f.click(r) } }
                f.expect("\(t.name) is open", s.tab == t)
            }
            click("General to Appearance", .appearance)
            click("and back", .general)
            click("General to Keep awake", .awake)
            click("Keep awake to Notifications", .notifications)
            click("to Configuration", .config)
            click("to Performance", .performance)
            click("Performance to General", .general)
        },
        scene("settings-story", "What's new: to its page and away, a version opened, folded, and turned round halfway") { f, s in
            f.point(at: s.listRow(.story)); f.wait(0.4)
            f.take("to What's new", for: 0.6) { if let r = s.listRow(.story) { f.click(r) } }
            @MainActor func row(_ i: Int) -> SettingsStoryRow? { let r = s.rowViews.compactMap { $0 as? SettingsStoryRow }; return r.indices.contains(i) ? r[i] : nil }
            s.scroll(to: 640); f.settle()
            f.take("a version opens", for: 0.5) { row(2)?.press.perform() }
            f.take("and folds", for: 0.5) { row(2)?.press.perform() }
            f.take("turned round halfway", for: 0.6, at: [(0.08, { row(2)?.press.perform() })]) { row(2)?.press.perform() }
            f.point(at: s.listRow(.general)); f.wait(0.3)
            f.take("away again", for: 0.6) { if let r = s.listRow(.general) { f.click(r) } }
            f.expect("the page came and went", s.tab == .general)
        },
        scene("settings-hurry", "Settings: turned back halfway, a key held down, a scrolled page, a hit of the search") { f, s in
            @MainActor func key(_ code: UInt16) {
                guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: f.window.windowNumber, context: nil, characters: code == 125 ? "\u{F701}" : "\u{F700}", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
                f.window.firstResponder?.keyDown(with: e)
            }
            f.window.makeFirstResponder(s.viewController.view)
            f.point(at: s.listRow(.appearance)); f.wait(0.25); f.point(at: nil)
            f.take("turned back halfway", for: 0.6, at: [(0.09, { s.show(.general) })]) { s.show(.appearance) }
            f.take("there, back and there again", for: 0.6, at: [(0.07, { s.show(.general) }), (0.13, { s.show(.appearance) })]) { s.show(.appearance) }
            f.take("three in a hurry", for: 0.6, at: [(0.07, { s.show(.awake) }), (0.14, { s.show(.sessions) })]) { s.show(.config) }
            s.show(.general); f.settle()
            f.take("↓ held down", for: 0.6, at: (1..<8).map { i in (Double(i) * 0.083, { key(125) }) }) { key(125) }
            f.expect("the last page is open", s.tab == .advanced)
            f.take("↑ held down, twice as fast", for: 0.6, at: (1..<8).map { i in (Double(i) * 0.04, { key(126) }) }) { key(126) }
            f.expect("the first page is open", s.tab == .general)
            f.pause = 0.06
            f.take("the main thread held up", for: 0.6, at: [(0.03, { usleep(60000) }), (0.12, { usleep(50000) })]) { s.show(.appearance) }
            f.pause = 0
            s.show(.appearance); f.settle(); s.scroll(to: 300); f.settle()
            f.take("from a scrolled page", for: 0.6) { s.show(.sessions) }
            f.take("to a row far down", for: 0.6) { s.show(.appearance, row: "motion") }
            f.take("and to the page below", for: 0.6) { s.show(.sessions) }
            f.take("before the pointer was ever there", for: 0.6) { s.show(.advanced) }
            // scrolled before the page stands: nothing of the old one may come to light below
            s.show(.config); f.settle()
            var both: [String] = []
            f.take("scrolled to its end meanwhile", for: 0.6, at: [0.05, 0.1, 0.15, 0.25, 0.35].map { t in (t, { s.scroll(to: 2000); both += s.strayRows() }) }) { s.show(.appearance) }
            f.expect("no row of the old page comes to light by scrolling", both.isEmpty, both.joined(separator: ", "))
            f.take("the same page again", for: 0.4) { s.show(.advanced) }
        },
    ]
}
#endif
