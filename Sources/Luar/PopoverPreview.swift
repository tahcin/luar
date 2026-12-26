import AppKit

/// `LUAR_LOOK=paper Luar --component-png menubar <folder> [--light] [--only name,name]`: the menu bar item in every state,
/// the popover on a quiet, a normal and a busy day, the first steps' five cards and the card about access, with the
/// prototype's sample data. `--check`: what they say and what is asked of macOS, without pictures.
@MainActor enum PopoverPictures {
    static func run(to path: String, _ args: [String]) {
        #if LUAR_LEAN
        print("Dev builds only."); exit(2)
        #else
        guard Look.paper else { print("The new look: run it with LUAR_LOOK=paper."); exit(2) }
        if args.contains("--check") { exit(check() ? 0 : 1) }
        func value(_ n: String) -> String? { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let dark = !args.contains("--light"), only = value("--only").map { Set($0.split(separator: ",").map(String.init)) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        func shoot(_ name: String, _ size: NSSize, on ground: NSColor, _ place: (NSView) -> Void, settle: Double = 0.3) {
            guard only?.contains(name) ?? true else { return }
            let w = NSWindow(contentRect: NSRect(x: -6000, y: -4000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.appearance = app.appearance
            let back = Ground(ground)
            back.frame = NSRect(origin: .zero, size: size)
            w.contentView = back
            w.orderFrontRegardless()
            place(back)
            back.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(settle))
            back.layoutSubtreeIfNeeded()
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            rep.size = size
            back.cacheDisplay(in: back.bounds, to: rep)
            let file = "\(path)/15-\(name)-\(dark ? "dark" : "light").png"
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
            print(file)
            w.orderOut(nil)
        }
        for (name, facts, low) in days {
            let card = PopoverCard(facts, isLow: low)
            if name == "point" { card.point(at: "own") }
            let sheet = PopoverSheet(card), m = PopoverPanel.around
            shoot("popover-\(name)", NSSize(width: 372 + 80, height: card.height + 80), on: DT.desk2) { v in
                sheet.frame = NSRect(x: 40 - m.left, y: 24 - m.top, width: 372 + m.left + m.right, height: card.height + m.top + m.bottom)
                v.addSubview(sheet)
            }
        }
        let access = AccessPaper(open: {}, microphone: {}, dismiss: {})
        shoot("access", access.frame.size, on: DT.pop) { $0.addSubview(access) }
        items(path, dark: dark, only)
        exit(0)
        #endif
    }

    #if !LUAR_LEAN
    private final class Ground: NSView {
        let fill: NSColor
        init(_ f: NSColor) { fill = f; super.init(frame: .zero); wantsLayer = true }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { fill.setFill(); bounds.fill() }
    }

    /// Every state on a light or a dark menu bar, at the size it has and four times as large.
    private static func items(_ path: String, dark: Bool, _ only: Set<String>?) {
        guard only?.contains("item") ?? true else { return }
        let all = [(0, 0, false, false), (0, 2, false, false), (1, 2, false, false), (12, 5, true, false), (0, 0, false, true), (0, 2, true, true), (3, 2, false, true)].map { w, b, awake, preview in
            StatusFacts.make(waiting: w, working: b, shows: .count, used: 38, awake: awake, isPreview: preview)
        } + [StatusFacts.make(waiting: 0, working: 1, shows: .used, used: 38, awake: false, isPreview: false)]
        let size = CGSize(width: 1880, height: 136), ink: NSColor = dark ? .white : .black
        guard let cg = ArtCanvas.image(size, scale: 2, opaque: true, { c in
            c.setFillColor(NSColor(hex: dark ? 0x23262B : 0xE9ECF1).cgColor); c.fill(CGRect(origin: .zero, size: size))   // design-lint:allow a stand-in for macOS's menu bar
            for (k, y) in [(CGFloat(1), CGFloat(8)), (4, 50)] {
                var x: CGFloat = 16
                for f in all {
                    let img = StatusLantern.image(f, dark: dark), r = CGRect(x: x, y: y, width: img.size.width * k, height: img.size.height * k)
                    guard let rep = img.representations.last as? NSBitmapImageRep, let p = rep.cgImage else { continue }
                    c.saveGState()
                    c.translateBy(x: 0, y: r.minY + r.maxY); c.scaleBy(x: 1, y: -1)
                    if img.isTemplate { c.clip(to: r, mask: p.alphaMask ?? p); c.setFillColor(ink.cgColor); c.fill(r) } else { c.draw(p, in: r) }
                    c.restoreGState()
                    if !f.text.isEmpty {
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
                        MDraw.words(f.text, in: NSRect(x: r.maxX + 4 * k, y: y, width: 60 * k, height: r.height), font: .monospacedDigitSystemFont(ofSize: 12 * k, weight: .semibold), color: ink)   // design-lint:allow as the menu bar has it
                        NSGraphicsContext.restoreGraphicsState()
                    }
                    x += k == 1 ? 70 : 232
                }
            }
        }) else { return }
        let file = "\(path)/15-item-\(dark ? "dark" : "light").png"
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        print(file)
        each(path, dark: dark)
    }

    /// Every account's own number, for one, two, five and seven of them, at its size and larger.
    private static let marks = zip(["plum", "mountain", "moon", "fan", "ginkgo", "whirl", "pine"], [18, 69, nil, 100, 4, 52, 33] as [Int?]).map { c, n in
        StatusFacts.Mark(crest: c, name: c.capitalized, text: n.map { "\($0)%" } ?? StatusFacts.unknown, says: n.map { "\($0)% used" } ?? "Logged out", isPale: n == nil, used: n.map { Double($0) / 100 })
    }
    private static func each(_ path: String, dark: Bool) {
        let all = [(0, 0, 1, false), (0, 2, 2, false), (0, 1, 5, false), (2, 1, 5, false), (1, 1, 5, true), (0, 1, 7, false)].map { w, b, n, more in
            StatusFacts.make(waiting: w, working: b, shows: .each, used: nil, marks: Array(marks.prefix(n)), awake: more, isPreview: more)
        }
        let size = CGSize(width: 1400, height: CGFloat(all.count) * 64 + 16)
        guard let cg = ArtCanvas.image(size, scale: 2, opaque: true, { c in
            c.setFillColor(NSColor(hex: dark ? 0x23262B : 0xE9ECF1).cgColor); c.fill(CGRect(origin: .zero, size: size))   // design-lint:allow a stand-in for macOS's menu bar
            for (i, f) in all.enumerated() {
                let img = StatusLantern.image(f, dark: dark), y = 16 + CGFloat(i) * 64
                guard let rep = img.representations.last as? NSBitmapImageRep, let p = rep.cgImage else { continue }
                for (k, x) in [(CGFloat(1), CGFloat(16)), (2.4, 430)] {
                    let r = CGRect(x: x, y: y, width: img.size.width * k, height: img.size.height * k)
                    c.saveGState()
                    c.translateBy(x: 0, y: r.minY + r.maxY); c.scaleBy(x: 1, y: -1)
                    if img.isTemplate { c.clip(to: r, mask: p.alphaMask ?? p); c.setFillColor(CGColor(gray: dark ? 1 : 0, alpha: 1)); c.fill(r) } else { c.draw(p, in: r) }
                    c.restoreGState()
                }
            }
        }) else { return }
        let file = "\(path)/15-item-each-\(dark ? "dark" : "light").png"
        try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        print(file)
    }

    // MARK: Made-up days

    private typealias S = PopoverFacts.Session
    private typealias A = PopoverFacts.AccountLine
    private static let studio = A(id: "studio", name: "Studio", crest: "mountain", used: 0.69, standing: .early, line: "Runs out 18m early", tip: "ines@studio.example, Max\n5 hours: 69% used, resets at 6:40 pm")
    private static let own = A(id: "own", name: "Personal", crest: "plum", used: 0.18, line: "Lasts until 5:10 pm", tip: "ines@example.com, Pro")
    private static let ask = S(title: "Queue uploads while offline", project: "Harbor", line: "Wants to run the browser tests", age: "3m", state: .needs, command: "npx playwright test uploads/offline.spec.ts --project=webkit")
    private static let w1 = S(title: "Fix the flaky berth calendar", project: "Harbor", line: "Reading calendar.test.ts, 2 subagents", age: "12m", state: .working)
    private static let w2 = S(title: "Draft the autumn field notes", project: "Fieldnotes", line: "Editing autumn.md", age: "now", state: .working)
    static let days: [(String, PopoverFacts, Bool)] = [
        ("waits", PopoverFacts(waiting: [ask], working: [w1, w2], accounts: [studio, own], awake: .init()), false),
        ("work", PopoverFacts(working: [w1, w2], outside: 2, outsideBusy: 1, accounts: [studio, own], awake: .init(isOn: true, line: "Lid closed too, since 2:10 pm")), false),
        ("quiet", PopoverFacts(accounts: [own, A(id: "old", name: "Client", crest: "wave", used: nil, standing: .loggedOut, line: "Logged out")], awake: .init()), false),
        ("point", PopoverFacts(working: [w1], accounts: [studio, own], awake: .init()), false),
        ("busy", PopoverFacts(waiting: [
            S(title: "Move every invoice to the new numbering without breaking old links", project: "Ledger", line: "Wants to run a command", age: "26m", state: .needs,
              command: "psql \"$LEDGER_URL\" -v ON_ERROR_STOP=1 -c \"begin; update invoices set number = format('%s-%s', year, lpad(seq::text, 5, '0')) where number is null; commit;\""),
            S(title: "Harbour master's night view, second attempt", project: "Harbor", line: "Asks which of two layouts you prefer", age: "9m", state: .needs),
            S(title: "Translate the tide tables", project: "Tides", line: "Stopped: the connection was lost", age: "4m", state: .stopped)],
            working: (0..<5).map { S(title: ["Fix the flaky berth calendar", "Draft the autumn field notes", "Sort the archive", "Upgrade the map tiles", "Write the release notes"][$0], project: "Harbor", line: "Editing files", age: "\($0 + 2)m", state: .working) },
            outside: 1, accounts: [studio, own] + ["Client", "Teaching", "Atelier Nordlys Kopenhagen", "Lab", "Club"].enumerated().map { A(id: $1, name: $1, crest: ["wave", "crane", "maple", "whirl", "gate"][$0], used: 0.1 + CGFloat($0) * 0.17, standing: $0 == 1 ? .loggedOut : .fine, line: $0 == 1 ? "Logged out" : "Lasts until 7:30 pm") },
            awake: .init(line: "Switched off, your Mac got too hot", wants: true)), true),
    ]
    // MARK: Checks

    /// A click on the lantern reaches us twice, as a click elsewhere and as the button's press, in an order nobody promises.
    private static func lantern(_ expect: (String, Bool) -> Void) {
        enum E { case press, menu, outside, away }
        /// `on`: the watcher knows that it was on the lantern (its place is known).
        func play(_ clicks: [[E]], on: Bool, every: TimeInterval) -> [Bool] {
            var t = LanternTurn(), at: TimeInterval = 100, out: [Bool] = []
            for c in clicks {
                for e in c {
                    switch e {
                    case .press: _ = t.pressed(menu: false, at: at)
                    case .menu: _ = t.pressed(menu: true, at: at)
                    case .outside: _ = t.elsewhere(onLantern: on, at: at)
                    case .away: _ = t.elsewhere(onLantern: false, at: at + 0.02)
                    }
                }
                out.append(t.shown); at += every
            }
            return out
        }
        let ten = (0..<10).map { $0 % 2 == 0 }
        for (name, click) in [("heard as a click elsewhere first", [E.outside, .press]), ("the press first", [.press, .outside]), ("the press alone", [.press])] {
            for on in [true, false] {
                let place = on ? "" : ", its place unknown"
                expect("the lantern, \(name)\(place): one click opens, one closes", play([click, click, click], on: on, every: 1) == [true, false, true])
                expect("the lantern, \(name)\(place): ten quick ones end closed, each its turn", play(Array(repeating: click, count: 10), on: on, every: 0.3) == ten)
            }
        }
        expect("the card loses the keyboard with the same click: it closes, and stays closed", play([[.press], [.away, .press]], on: true, every: 1) == [true, false])
        expect("a click elsewhere closes it, and the next on the lantern opens it", play([[.press], [.outside], [.press]], on: false, every: 1) == [true, false, true])
        expect("a right click while it is open: the menu, and the card is gone", play([[.press], [.outside, .menu]], on: true, every: 1) == [true, false] && play([[.press], [.outside, .menu]], on: false, every: 1) == [true, false])
        var t = LanternTurn()
        _ = t.pressed(menu: false, at: 1); t.closed()
        expect("closed by Escape, the lantern opens it at once", t.pressed(menu: false, at: 1.1) == .open)
        // a lantern on two displays, one left of the other and lower
        let on = NSRect(x: 0, y: 0, width: 1440, height: 900), second = NSRect(x: -1920, y: -180, width: 1920, height: 1080), at = NSRect(x: 1200, y: 876, width: 40, height: 24)
        func hit(_ x: CGFloat, _ y: CGFloat) -> Bool { LanternTurn.isOn(NSPoint(x: x, y: y), at: at, on: on, displays: [on, second]) }
        expect("its place on every display", hit(1220, 890) && hit(1201, 876) && hit(-220, 890) && !hit(1100, 890) && !hit(1220, 860) && !hit(-300, 890))
    }

    private static func check() -> Bool {
        var ok = true
        func expect(_ what: String, _ yes: Bool) { print("\(yes ? "PASS" : "FAIL")  menubar: \(what)"); ok = ok && yes }
        func item(_ w: Int, _ b: Int, _ s: MenuBarShows = .count, preview: Bool = false) -> StatusFacts { .make(waiting: w, working: b, shows: s, used: 38, awake: false, isPreview: preview) }
        expect("rests, works, glows", item(0, 0).kind == .idle && item(0, 3).kind == .lit && item(1, 3).kind == .glowing)
        expect("no number when nothing waits", item(0, 3).text.isEmpty && item(2, 3).text == "2")
        expect("percent or nothing", item(2, 0, .used).text == "38%" && item(2, 0, .nothing).text.isEmpty)
        let few = Array(marks.prefix(5))
        let five = StatusFacts.make(waiting: 0, working: 1, shows: .each, used: nil, marks: few, awake: false, isPreview: false), wide = StatusLantern.image(five, dark: true).size.width
        expect("every account's own number beside the lantern, five of them in \(Int(wide)) points", wide > StatusLantern.image(item(0, 1), dark: true).size.width + 100 && wide < 300 && five.text.isEmpty)
        expect("and in the tooltip, a line each", five.tip.components(separatedBy: "\n").count == 6 && five.tip.contains("Mountain: 69% used"))
        let asks = StatusFacts.make(waiting: 1, working: 1, shows: .each, used: nil, marks: few, awake: false, isPreview: false)
        let calm = StatusFacts.make(waiting: 0, working: 1, shows: .each, used: nil, marks: few.filter { ($0.used ?? 0) < UsageWarmth.tells }, awake: false, isPreview: false)
        expect("the lantern still glows beside them", asks.kind == .glowing && !StatusLantern.image(asks, dark: false).isTemplate)
        expect("a number has a colour of its own only once it is high", StatusLantern.image(calm, dark: false).isTemplate && !StatusLantern.image(five, dark: false).isTemplate)
        expect("only the glowing one has its own colours", StatusLantern.image(item(0, 1), dark: true).isTemplate && !StatusLantern.image(item(1, 1), dark: true).isTemplate)
        expect("the preview's is wider and says so", StatusLantern.image(item(0, 0, preview: true), dark: true).size.width > StatusLantern.image(item(0, 0), dark: true).size.width && item(0, 0, preview: true).tip.hasPrefix(AppName.shown + " Preview"))
        lantern(expect)
        expect("the strip's words", PopoverFacts(working: [w1, w2]).verdict.title == "Two at work" && PopoverFacts().verdict.title == "All quiet")
        expect("outside sessions are not passed over", PopoverFacts(outside: 2, outsideBusy: 1).outsideLine == "2 sessions outside \(AppName.shown), 1 at work")

        func face(_ s: SessionFace.State, _ line: String) -> SessionFace { SessionFace(id: UUID(), title: "Queue uploads", state: s, line: line, since: Date(), subagents: 0, word: "") }
        func words(_ f: SessionFace?, _ r: AttentionPolicy.Reason, _ t: String? = nil, claude: Bool = true) -> AttentionPolicy.Words { AttentionPolicy.words(f, name: "queue", project: "Harbor", isClaude: claude, reason: r, text: t) }
        let ask = words(face(.needs, "Wants to run the tests"), .needsInput)
        expect("a question: whose, which, what", ask == .init(title: "Harbor needs you", subtitle: "Queue uploads", body: "Wants to run the tests", sure: true))
        expect("a question whose words aren't known yet waits for them", !words(face(.working, "Reading"), .needsInput).sure && words(face(.working, "Reading"), .needsInput).body == "Claude is waiting for your answer")
        expect("a finish", words(face(.done, "The draft is ready"), .finished) == .init(title: "Harbor is done", subtitle: "Queue uploads", body: "The draft is ready", sure: true))
        expect("a finish that stopped needs you", words(face(.stopped, "Stopped: the connection was lost"), .finished).title == "Harbor needs you")
        expect("a shell keeps its own words", words(nil, .notification, "Build finished", claude: false).body == "Build finished")

        expect("a test copy asks macOS for nothing", NoticePermission.pretends && !Welcome.isDue)
        NoticePermission.ask { expect("and its button still works", $0 == .on) }
        // Every control, pressed as VoiceOver and the keyboard press it.
        func all<T: NSView>(_ t: T.Type, in v: NSView) -> [T] { v.subviews.flatMap { (($0 as? T).map { [$0] } ?? []) + all(t, in: $0) } }
        func pressed(_ v: NSView, _ label: String) -> Bool { all(MInteractiveView.self, in: v).first { $0.accessibilityText == label && !$0.isHidden }.map { $0.perform(); return true } ?? false }
        let day = days[0].1, card = PopoverCard(day)
        var acts: [PopoverCard.Act] = []
        card.onAct = { act, _ in acts.append(act) }
        for l in ["Open Queue uploads while offline", "Usage", "New session", "Open \(AppName.shown)", "Settings and more", "New session on Studio"] { expect("the popover has “\(l)”", pressed(card, l)) }
        expect("and each says what was pressed", acts == [.session(day.waiting[0].id), .usage, .newSession, .open, .menu, .folders("studio")])
        let was = card.height
        card.show(days[2].1)
        expect("it shrinks to a quiet day and offers the login", card.height < was && pressed(card, "Log in") && acts.last == .logIn("old"))
        let long = PopoverCard(PopoverFacts(waiting: [S(title: "Long", project: "Ledger", line: "Wants to run a command", age: "1m", state: .needs, command: String(repeating: "word ", count: 600))]))
        expect("a very long command leaves room for the rest", long.height < 460)
        return ok
    }
    #endif
}

private extension CGImage {
    /// Its own shape as a mask.
    var alphaMask: CGImage? {
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return nil }
        c.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let a = c.makeImage(), let p = a.dataProvider else { return nil }
        return CGImage(maskWidth: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: a.bytesPerRow, provider: p, decode: [1, 0], shouldInterpolate: true)
    }
}
