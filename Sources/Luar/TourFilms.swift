import AppKit

// The tour's movements on film (Film.swift):
//   LUAR_LOOK=paper LUAR_SUPPORT_DIR=<scratch> Luar --film tour-walk|tour-window|tour-lantern|tour-home --debug-control [--light]
#if DEBUG
@MainActor enum TourFilms {
    private static func open(_ f: Film, at s: TourStop) -> TourView {
        Tour.madeUp = TourFacts(claude: "2.1.358", accounts: 3, projects: 12)
        let v = TourView(at: s)
        v.open(in: f.window)
        v.show(Tour.madeUp!)
        f.settle()
        f.wait(0.7)
        return v
    }
    static let all: [Film.Scene] = [
        Film.Scene("tour-open", "First steps opens, and is left again") { f in
            Tour.madeUp = TourFacts(claude: "2.1.358", accounts: 3, projects: 12)
            f.stands = 1.8   // its first scene goes on by itself
            f.take("Open", for: 1.8) { let v = TourView(at: .lanterns); v.open(in: f.window); v.show(Tour.madeUp!) }
            f.wait(0.6)
            f.take("Escape", for: 0.4) { TourView.current?.escape() }
            f.wait(1)
            f.take("Open again, everything known by now", for: 1.8) { let v = TourView(at: .lanterns); v.open(in: f.window); v.show(Tour.madeUp!) }
            TourView.current?.escape(); f.wait(0.4)
        },
        Film.Scene("tour-walk", "From stop to stop", stage: .empty(NSSize(width: 1440, height: 900))) { f in
            let v = open(f, at: .lanterns)
            f.stands = 1.35   // a stop plays its scene as it comes: 0.7 to 1.25 s
            f.take("Next", for: 1.8) { v.walk(to: .many) }
            f.wait(0.8)
            f.take("Search over the same window", for: 1.8) { v.walk(to: .find) }
            f.wait(0.8)
            f.take("The side panel", for: 1.8) { v.walk(to: .see) }
            f.wait(0.8)
            f.take("Accounts", for: 1.8) { v.walk(to: .accounts) }
            f.wait(0.8)
            f.take("Back, turned round halfway", for: 1.8, at: [(0.18, { v.walk(to: .accounts) })]) { v.walk(to: .see) }
            v.leave(); f.wait(0.3)
        },
        Film.Scene("tour-lantern", "Answered: it goes on, and then it has finished", stage: .empty(NSSize(width: 1440, height: 900))) { f in
            let v = open(f, at: .lanterns)
            f.take("Yes", for: 0.6) { _ = v.sceneForChecks.piece?.typed("1") }
            f.wait(1.5)
            f.stands = 1.45
            f.take("Finished", for: 2.4) { }
            f.take("The torn one", for: 0.6) { _ = v.sceneForChecks.piece?.run(.nextWaiting) }
            v.leave(); f.wait(0.3)
        },
        Film.Scene("tour-window", "The small window", stage: .empty(NSSize(width: 1440, height: 900))) { f in
            let v = open(f, at: .many)
            guard let w = v.sceneForChecks.piece as? TourWindow else { return f.fault("no window") }
            f.take("Split", for: 0.6) { _ = w.day.split() }
            f.take("Split again", for: 0.6) { _ = w.day.split() }
            f.take("Close a pane", for: 0.6) { _ = w.run(.closePane) }
            f.take("Inbox", for: 0.6) { _ = w.run(.sidebarStyle) }
            f.take("Side panel", for: 0.6) { _ = w.run(.panel) }
            v.leave(); f.wait(0.3)
        },
    ]
}
#endif
