#if DEBUG
import AppKit

/// "Bring in your sessions" on film (Film.swift says how to run them): the sheet coming, and its ending, where the lanterns
/// leave their string and become the projects' drawings in the sidebar. With the prototype's made-up sessions.
@MainActor enum BringFilms {
    static var all: [Film.Scene] {
        func open(_ f: Film) -> BringInView? { (f.wc.openSheet?.keep as? BringInSheet)?.page }
        func clean(_ f: Film) { BringInSheet.sample = nil; EarlierBook.shared.change { $0 = .init() }; BringIn.kept = [:]; f.wc.akari?.refresh(mine: true) }
        return [
            Film.Scene("bring", "Bring in your sessions opens and closes", stage: .app) { f in
                BringInSheet.sample = BringSample.facts("many")
                f.take("opens", for: 0.5) { Commands.run(.bringIn) }
                f.wait(0.3)
                f.take("a project is ticked off", for: 0.45) { if let v = open(f) { v.flip(v.pick.main[1].id) } }
                f.take("Escape", for: 0.45) { MSheet.current?.escape() }
                clean(f)
            },
            Film.Scene("bring-in", "The lanterns become the projects' drawings in the sidebar", stage: .app) { f in
                BringInSheet.sample = BringSample.facts("many")
                Commands.run(.bringIn, on: .init(from: f.wc.akari?.sidebar.searchButton)); f.wait(0.8)
                open(f)?.answered("Documents", true)
                f.wait(0.2)
                // 480 for each lantern, 22 apart
                f.stands = 0.48 + 6 * 0.022 + 0.12
                f.take("bring in 7 projects", for: 0.95) { open(f)?.bring() }
                f.wait(0.4)
                let rows = f.wc.akari?.sidebar.data.projects.filter { $0.path.hasPrefix("/demo/") } ?? []
                f.expect("seven rows, at full strength", rows.count == 7 && rows.allSatisfy { (f.wc.akari?.sidebar.mark(of: $0.path)?.row.layer?.presentation()?.opacity ?? 0) > 0.99 })
                f.expect("no lantern is left over", !(f.window.contentView?.subviews.contains { $0 is BringFlight } ?? true))
                clean(f)
            },
        ]
    }
}
#endif
