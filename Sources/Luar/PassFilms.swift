#if DEBUG
import AppKit

/// Accounts: from one pass to the next, looked at picture by picture for a face that is there, goes and comes back
/// (Film.flicker). The passes move by themselves on Core Animation and are put to rest by a timer: whatever that timer or
/// the main thread is late by must not be seen. `MOCHI_FILM_WITHOUT` shows what it finds.
@MainActor enum PassFilms {
    static let all: [Film.Scene] = [3, 5].map { n in
        Film.Scene("passes-switch-\(n)", "\(n) accounts: from pass to pass, slowly, in a hurry, turned round, with the main thread held up", stage: .empty(NSSize(width: 1000, height: 640))) { f in
            let v = PassesView(), facts = PassSamples.make(busy: true, n), hands = PassSamples.Hands(facts, v), ids = facts.map(\.id), pass = DT.Motion.pass
            f.stands = 6
            MSheet.present(SheetBox(content: v) { min(PassesView.height, $0) }, in: f.window, width: PassesView.width(n), name: "Accounts", from: nil)
            f.settle()
            f.look(at: v)
            @MainActor func first() { v.open(ids[0]) }
            /// The main thread does something else, as when usage is read in or a session is drawn.
            @MainActor func busy(_ ms: UInt32) { usleep(ms * 1000) }
            /// Something about a closed pass that isn't written on it: everything is put in its place again, and nothing of it is seen.
            @MainActor func news(_ i: Int) { hands.facts[i].email += "."; v.show(hands.facts) }
            typealias More = [(Double, @MainActor () -> Void)]
            let ways: [(String, Int, Int, More)] = [
                ("to the neighbour", 0, 1, []), ("to the last", 0, n - 1, []), ("back to the first", n - 1, 0, []), ("from the middle to the last", 1, n - 1, []),
                ("one after the other", 0, 1, (2..<(n + 2)).map { i in (Double(i - 1) * 0.09, { v.open(ids[i % n]) }) }),
                ("turned round half way", 0, 1, [(pass * 0.4, first)]),
                ("there, back and there again", 0, 2, [(pass * 0.3, first), (pass * 0.55, { v.open(ids[2]) })]),
                ("another one just before it stands", 0, 1, [(pass - 0.012, { v.open(ids[2]) })]),
                ("another one just after", 0, 1, [(pass + 0.012, { v.open(ids[2]) })]),
                ("news in the middle", 0, 1, [(pass * 0.4, { news(2) })]),
            ]
            @MainActor func back(to i: Int) { v.open(ids[i]) }
            for (name, from, to, more) in ways {
                f.flicker(name + ", slowly", times: 1, slowly: 8, over: pass, for: 0.4, at: more, before: { back(to: from) }) { v.open(ids[to]) }
                f.flicker(name, times: more.isEmpty ? 4 : 3, over: pass, at: more, before: { back(to: from) }) { v.open(ids[to]) }
            }
            let held: [(String, More)] = [
                ("held up at the start", [(0.004, { busy(60) })]), ("held up at the end", [(pass - 0.03, { busy(80) })]),
                ("turned round, held up at the end", [(pass * 0.4, first), (pass * 1.4 - 0.03, { busy(80) })]),
                ("news as it stands, held up", [(pass - 0.03, { busy(60); news(0) })]),
            ]
            // (what was done last begins no movement here: it has to stand when the last movement does)
            for (name, more) in held {
                // (held up at the start it may only be sent off, and so begin, after that)
                let last = name.hasPrefix("turned") ? pass * 0.4 : name.hasSuffix("start") ? 0.06 : 0
                f.flicker(name, over: max(0.001, pass + last - more.last!.0), for: 0.3, at: more, before: { back(to: 0) }) { v.open(ids[1]) }
            }
            f.flicker("held up in the click itself", over: pass + 0.06, before: { back(to: 0) }) { v.open(ids[1]); busy(60) }
            f.expect("the one that was asked for is open", v.openID == ids[1])
            f.settle()
            // at rest nothing of the movement is left
            f.expect("nothing is held at rest", !v.passes.contains { $0.goes || Film.moving($0.layer) > 0 }, v.passes.filter { Film.moving($0.layer) > 0 }.map(\.id))
            MSheet.current?.dismiss()
            f.settle()
            withExtendedLifetime(hands) {}
        }
    }
}
#endif
