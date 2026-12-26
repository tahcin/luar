#if DEBUG
import AppKit

/// Every plan meter at every fill, and the checks of its colour (UsageWarmth.swift).
///
///     MOCHI_LOOK=akari <copy> --component-png meters <file.png> [--light]
///     … --component-png meters <folder> --check
@MainActor enum MetersPreview {
    static func run(to path: String, _ args: [String]) {
        guard Look.akari else { print("This shows the new look: run it with MOCHI_LOOK=akari."); exit(2) }
        if args.contains("--check") { check() }
        MOverlayPaint.forceDraw = false
        Calm.pretend = .reduced
        let app = NSApplication.shared, dark = !args.contains("--light")
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let stage = OverlaySheet.Stage(size: Sheet.size, dark: dark), sheet = Sheet(frame: NSRect(origin: .zero, size: Sheet.size))
        stage.root.addSubview(sheet)
        stage.wait(0.3)
        stage.capture(path)
        exit(0)
    }

    private struct Case { var name: String, used: CGFloat, tight: CGFloat? = nil, standing = AccountStanding.fine }
    private static let cases: [Case] = [
        .init(name: "0%", used: 0), .init(name: "40%", used: 0.4), .init(name: "60%", used: 0.6), .init(name: "75%", used: 0.75), .init(name: "85%", used: 0.85), .init(name: "95%", used: 0.95),
        .init(name: "used up", used: 1, standing: .out), .init(name: "77%, early", used: 0.77, standing: .early), .init(name: "20%, week 96%", used: 0.2, tight: 0.96),
        .init(name: "not known", used: AccountRing.unknown), .init(name: "logged out", used: 0, standing: .loggedOut),
    ]

    private final class Sheet: NSView {
        static let wide: CGFloat = 116, size = NSSize(width: 40 + wide * CGFloat(cases.count) + 40, height: 830)
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            guard let c = NSGraphicsContext.current?.cgContext else { return }
            let dark = effectiveAppearance.isDarkArt, p = ArtColours.of(dark: dark), names = Crest.names
            DT.desk.setFill(); bounds.fill()
            var y: CGFloat = 24
            func column(_ i: Int) -> CGFloat { 40 + Self.wide * (CGFloat(i) + 0.5) }
            for (ground, name) in [(DT.desk, "On the desk"), (DT.sheet, "On a page"), (DT.pop, "On a sheet")] {
                let first = ground == DT.desk, sizes: [CGFloat] = first ? [88, 40, 28, 20, 16] : [40, 20], high = sizes.reduce(56) { $0 + $1 + 16 }
                ground.setFill(); NSRect(x: 0, y: y, width: bounds.width, height: high).fill()
                MDraw.words(name, in: NSRect(x: 16, y: y + 4, width: 200, height: 16), font: DT.font(.footnote), color: DT.ink3)
                var at = y + 28
                for z in sizes {
                    for (i, k) in cases.enumerated() {
                        AccountRing.paint(names[i % names.count], in: CGRect(x: (column(i) - z / 2).rounded(), y: at, width: z, height: z), used: k.used, tight: k.tight, standing: k.standing, p, dark: dark, c)
                    }
                    at += z + 16
                }
                for (i, k) in cases.enumerated() { MDraw.words(k.name, in: NSRect(x: column(i) - Self.wide / 2, y: at - 4, width: Self.wide, height: 16), font: DT.font(.footnote), color: DT.ink2, align: .center) }
                y += high
            }
            y += 24
            for (i, used) in [0, 0.2, 0.4, 0.55, 0.6, 0.66, 0.7, 0.75, 0.8, 0.85, 0.9, 0.95, 1].enumerated() {
                let x = 40 + CGFloat(i % 4) * 310, top = y + CGFloat(i / 4) * 32, whole = Int((used * 100).rounded())
                UsageMarks.bar(whole, in: NSRect(x: x, y: top, width: 200, height: 12), isOld: false)
                MDraw.words("\(whole)% used", in: NSRect(x: x + 208, y: top - 2, width: 80, height: 16), font: DT.tabular(.footnote), color: UsageWarmth.words(used))
            }
        }
    }

    // MARK: Checks

    private static func check() -> Never {
        var failed = 0, n = 0
        func check(_ ok: Bool, _ what: String) { n += 1; if !ok { failed += 1; print("FAIL \(what)") } }
        func bright(_ c: CGColor) -> Double {
            let v = c.components!.prefix(3).map { x -> Double in x <= 0.04045 ? Double(x) / 12.92 : pow((Double(x) + 0.055) / 1.055, 2.4) }
            return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]
        }
        func contrast(_ a: CGColor, _ b: NSColor) -> Double { let x = bright(a), y = bright(b.usingColorSpace(.sRGB)!.cgColor); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }
        func apart(_ a: CGColor, _ b: CGColor) -> Double { zip(a.components!.prefix(3), b.components!.prefix(3)).map { abs(Double($0 - $1)) }.max()! }
        for (name, t, dark) in [("light", PaperTable.light, false), ("dark", PaperTable.dark, true)] {
            let all = (0...100).map { Double($0) / 100 }, way = all.map { UsageWarmth.colour($0, dark: dark, loud: false) }
            check(way.prefix(61).allSatisfy { apart($0, t.ink2.cgColor) < 0.004 }, "\(name): calm ink up to 60%")
            check(way.suffix(6).allSatisfy { apart($0, t.warm[2].cgColor) < 0.004 }, "\(name): red from 95%")
            check(zip(way, way.dropFirst()).allSatisfy { apart($0, $1) < 0.05 }, "\(name): no step that jumps, \(zip(way, way.dropFirst()).map { apart($0, $1) }.max()!)")
            for (ground, c) in [("desk", t.desk), ("page", t.sheet), ("sheet", t.pop)] {
                let low = way.map { contrast($0, c) }.min()!, words = all.map { contrast(UsageWarmth.wordColour($0, dark: dark), c) }.min()!
                check(low >= 3, "\(name), \(ground): a meter has 3:1, \(low)")
                check(words >= 4.5, "\(name), \(ground): words have 4.5:1, \(words)")
            }
            check(way.allSatisfy { apart($0, t.needsDot.cgColor) > 0.07 }, "\(name): never the accent, \(way.map { apart($0, t.needsDot.cgColor) }.min()!)")
        }
        let now = Date(), later = now.addingTimeInterval(3600)
        func usage(_ five: Double?, _ week: Double?, ended: Bool = false) -> Usage {
            Usage(session: five.map { Limit(id: "session", label: "5-hour", percent: $0, resetsAt: later) }, weekly: week.map { [Limit(id: "weekly", label: "Weekly", percent: $0, resetsAt: ended ? now.addingTimeInterval(-60) : later)] } ?? [], fetchedAt: now)
        }
        func tight(_ u: Usage?) -> Int? { UsageWarmth.tight(u, now: now).map { Int(($0 * 100).rounded()) } }
        check(tight(usage(20, 96)) == 96 && tight(usage(80, 30)) == 80, "the tighter of the two windows decides")
        check(tight(usage(20, 96, ended: true)) == 20, "a week that is over says nothing any more")
        check(UsageWarmth.why(used: 0.2, tight: 0.96) == "20% of 5 hours, 96% of the week", "a red ring with a short arc says why")
        check(UsageWarmth.why(used: 0.96, tight: 0.96) == nil && UsageWarmth.why(used: 0.2, tight: 0.4) == nil && UsageWarmth.why(used: nil, tight: nil) == nil, "any other says nothing more")
        check(UsageWarmth.why(used: -1, tight: 0.96) == "96% of the week", "five hours nobody knows aren't told")
        check(UsageWarmth.weight(0.8) == 1 && UsageWarmth.weight(1) == 1.25, "the arc grows only towards its end")
        let ring = AccountRing("plum", name: "Work", used: 0.2, tight: 0.96)
        check(ring.accessibilityLabel() == "Work, 20% of 5 hours, 96% of the week", "VoiceOver hears it too: \(ring.accessibilityLabel() ?? "nothing")")
        check(tight(nil) == nil, "nothing known, nothing said")
        check(StatusFacts.Mark(crest: "plum", name: "a", text: "40%", used: 0.4).used == 0.4 && !menu(0.4).hasColours && menu(0.9).hasColours && !menu(0.9, pale: true).hasColours, "in the menu bar only a number that is nearly used up has a colour")
        print("\(n - failed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
    private static func menu(_ used: Double, pale: Bool = false) -> StatusFacts {
        StatusFacts.make(waiting: 0, working: 0, shows: .each, used: nil, marks: [.init(crest: "plum", name: "a", text: "", isPale: pale, used: used)], awake: false, isPreview: false)
    }
}
#endif
