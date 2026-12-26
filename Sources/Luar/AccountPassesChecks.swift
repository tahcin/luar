#if DEBUG
import AppKit

// The passes as pictures, and what a picture can't show as checks. Made-up accounts, made-up home folders; nothing here
// runs in the app or touches a real account.
//
//   MOCHI_LOOK=akari Luar --component-png accounts <file.png> [--light] [--size 1440x900] [--accounts 4] [--busy] [--open studio] [--default studio] [--plan "Team, Premium seat at Acme"] [--turned]
//       [--adding "Nightly jobs"] [--ask] [--ring] [--moving 0.4] [--turning 0.4] [--window <picture of a window>]
//   CFFIXED_USER_HOME=<a made-up home> MOCHI_LOOK=mochi Luar --component-png accounts <file.png>      today's page
//   MOCHI_LOOK=akari Luar --component-png accounts <folder> --check      the tray: keys, pointer, order, turning, escape
//   CFFIXED_USER_HOME=<a made-up home> MOCHI_LOOK=akari MOCHI_SUPPORT_DIR=<scratch> Luar --component-png accounts live --debug-control
//       the sheet in the real window, on the accounts of that home, with `cat` in the place of Claude
//   Luar --page-window accounts --accounts-selftest --debug-control      the deeds, in made-up home folders (PassChecks)

@MainActor
enum PassSamples {
    /// The prototype's day, and its busy one.
    static func make(busy: Bool, _ n: Int? = nil) -> [PassFacts] {
        let day = Calendar.current.startOfDay(for: Date())
        func at(_ h: Int, _ m: Int) -> Date { day.addingTimeInterval(TimeInterval(h * 3600 + m * 60)) }
        func s(_ t: String, _ st: LanternState, _ p: String) -> PassSession { PassSession(title: t, state: st, place: p, tab: UUID()) }
        var all: [PassFacts] = [
            PassFacts(id: "work", name: "Work", crest: "whirl", email: "work@example.com", plan: "Max 20x", folder: "~/.claude-accounts/work", isDefault: true, usage: "38% used, lasts until its reset at 4:40 pm",
                      sessions: [s("Fix the flaky berth calendar test", .needs, "Harbor"), s("Queue uploads while offline", .working, "Harbor"), s("Retire the old button", .idle, "Kiln")]),
            PassFacts(id: "personal", name: "Personal", crest: "plum", email: "me@example.com", plan: "Pro", folder: "~/.claude", isPrimary: true, standing: .loggedOut(.expired), usage: "Shown once you are logged in",
                      sessions: [s("Photos over 20 MB never sync", .stopped, "Fieldnotes"), s("Draft the 2.4 release notes", .seen, "Fieldnotes")],
                      staysBecause: "This is Claude’s own folder, ~/.claude. Akari leaves it alone.", noSessionBecause: "Log in first"),
            PassFacts(id: "studio", name: "Studio", crest: "ginkgo", email: "studio@example.com", plan: "Max 5x", folder: "~/.claude-accounts/studio", standing: .early(at(17, 7), 18), usage: "77% used, runs out around 5:07 pm",
                      sessions: [s("Move every invoice to the 2027 tax rules without touching old ones", .working, "Ledger"), s("Export statements as CSV", .done, "Ledger")]),
            PassFacts(id: "spare", name: "Spare", crest: "moon", email: "spare@example.com", plan: "Pro", folder: "~/.claude-accounts/spare", standing: .out(until: at(21, 0)), usage: "Used up until 9:00 pm",
                      sessions: [s("Warm up the new sending domain", .resting, "Postbox")], noSessionBecause: "Out of usage until 9:00 pm"),
            PassFacts(id: "client", name: "Client", crest: "pine", email: "nora@client.example.com", plan: "Team, Tier 1 seat at Client", folder: "~/.claude-accounts/client", usage: "29% used, lasts until its reset at 6:05 pm"),
            PassFacts(id: "nightly", name: "Nightly jobs", crest: "feathers", email: "jobs@example.com", plan: "Max 20x", folder: "~/.claude-accounts/nightly-jobs", standing: .early(at(18, 20), 42), usage: "88% used, runs out around 6:20 pm",
                      sessions: (1...6).map { s("Load month \($0) from the old warehouse", .working, "Orchard") }),
            PassFacts(id: "research", name: "Research and writing", crest: "fan", email: "research@example.com", plan: "Max 5x", folder: "~/.claude-accounts/research", usage: "Not known yet"),
            PassFacts(id: "new1", name: "Fresh", crest: "shell", folder: "~/.claude-accounts/fresh", standing: .never, usage: "Shown once you are logged in", noSessionBecause: "Log in first"),
            PassFacts(id: "in", name: "Second", crest: "well", email: "", folder: "~/.claude-accounts/second", standing: .loggingIn(nil), usage: "Shown once you are logged in", noSessionBecause: "Log in first"),
            PassFacts(id: "ten", name: "Tenth", crest: "mountain", email: "ten@example.com", plan: "Pro", folder: "~/.claude-accounts/tenth", usage: "0% used, not started yet"),
        ]
        let now = at(14, 55), sunday = day.addingTimeInterval(2 * 86_400 + 9 * 3600)
        /// Five hours and week, percent and reset; nil: that window isn't known.
        func read(_ id: String, _ five: (Double, Date?)?, _ week: (Double, Date?)?, minutes: Double = 1) {
            guard let i = all.firstIndex(where: { $0.id == id }) else { return }
            let u = Usage(session: five.map { Limit(id: "session", label: "5-hour", percent: $0.0, resetsAt: $0.1) }, weekly: week.map { [Limit(id: "weekly", label: "Weekly", percent: $0.0, resetsAt: $0.1)] } ?? [], fetchedAt: now.addingTimeInterval(-minutes * 60))
            let p = UsageWindow.pair(u.droppingExpired(now: now), now: now)
            (all[i].five, all[i].week) = (p?.five, p?.week)
            all[i].when = u.asOf(now: now)
        }
        read("work", (38, at(16, 40)), (29, sunday))
        read("studio", (77, at(17, 25)), (52, at(33, 0)))
        read("spare", (100, at(21, 0)), (65, day.addingTimeInterval(5 * 86_400 + 9 * 3600)))
        read("client", (0, nil), (5, at(28, 30)))
        read("nightly", (88, at(19, 2)), (100, day.addingTimeInterval(3 * 86_400 + 4.5 * 3600)), minutes: 24)
        read("ten", (62, at(14, 30)), nil, minutes: 40)
        if let i = all.firstIndex(where: { $0.id == "research" }) { all[i].unread = "Claude Code had no number. Asked again at 3:40 pm." }
        return Array(all.prefix(n ?? (busy ? 7 : 4)))
    }

    /// Does everything to its own list, and remembers what was asked.
    final class Hands: PassHands {
        weak var view: PassesView?
        var facts: [PassFacts], asked: [String] = []
        init(_ f: [PassFacts], _ v: PassesView) { facts = f; view = v; v.hands = self; v.show(f) }
        private func change(_ id: String, _ body: (inout PassFacts) -> Void) {
            if let i = facts.firstIndex(where: { $0.id == id }) { body(&facts[i]) }
            view?.show(facts)
        }
        func rename(_ id: String, _ name: String) { asked.append("rename \(id) \(name)"); change(id) { $0.name = name } }
        func wear(_ id: String, crest: String) { asked.append("wear \(id) \(crest)"); change(id) { $0.crest = crest } }
        func colour(_ id: String, _ own: String) { asked.append("colour \(id) \(own)"); change(id) { $0.colour = own } }
        func makeDefault(_ id: String?) { asked.append("default \(id ?? "none")"); for i in facts.indices { facts[i].isDefault = facts[i].id == id }; view?.show(facts) }
        func arrange(_ ids: [String]) { asked.append("arrange " + ids.joined(separator: ",")); facts = ids.compactMap { id in facts.first { $0.id == id } } + facts.filter { !ids.contains($0.id) }; view?.show(facts) }
        func logIn(_ id: String) { asked.append("login \(id)") }
        func show(_ session: PassSession) { asked.append("show \(session.title)") }
        func newSession(_ id: String, from: NSView) { asked.append("session \(id)") }
        func usage(_ id: String) { asked.append("usage \(id)") }
        func manage(_ id: String) { asked.append("manage \(id)") }
        func finder(_ id: String) { asked.append("finder \(id)") }
        func remove(_ id: String, from: NSView) { asked.append("remove \(id)"); view?.openNext = view?.neighbour(of: id); facts.removeAll { $0.id == id }; view?.show(facts) }
        func beginAdding() { asked.append("begin"); facts.append(PassFacts(id: PassesView.draft, crest: "well", standing: .draft)); view?.show(facts); view?.open(PassesView.draft); view?.editName() }
        func add(_ name: String) -> String? { asked.append("add \(name)"); return name.isEmpty ? "Give it a name first" : name == "work" ? "~/.claude-accounts/work already exists." : nil }
        func stopAdding() { asked.append("stop"); facts.removeAll { $0.id == PassesView.draft }; view?.show(facts); view?.takeKeyboard() }
    }
}

@MainActor
enum PassSheet {
    static func present(_ v: PassesView, _ n: Int, in s: OverlaySheet.Stage, from: NSView?) -> MSheet {
        let box = SheetBox(content: v) { min(PassesView.height, $0) }
        return MSheet.present(box, in: s.window, width: PassesView.width(n), name: "Accounts", from: from)
    }

    static func run(to path: String, _ args: [String]) {
        // today's look: its page, on the accounts of a made-up home (CFFIXED_USER_HOME)
        if !Look.akari {
            guard Paths.home.path != getpwuid(getuid()).map({ String(cString: $0.pointee.pw_dir) }) else { print("needs CFFIXED_USER_HOME in a temporary folder"); exit(2) }
            let page = AccountsPage(env: MainPageEnvironment(store: Store(deferred: true), sessions: SessionStore()))
            page.setVisible(true)
            PreviewKit.render(page.viewController.view, size: page.preferredSheetSize, dark: !args.contains("--light"), to: path, settle: 1.5)
            withExtendedLifetime(page) {}
        }
        func value(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        MOverlayPaint.forceDraw = false
        Calm.pretend = .full
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        DT.registerFonts()
        if args.contains("--check") { PassTrayChecks.run(path) }
        if path == "live" { PassLiveChecks.run() }
        let dark = !args.contains("--light")
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let wh = (value("--size") ?? "1440x900").split(separator: "x").compactMap { Double($0) }
        let s = OverlaySheet.Stage(size: NSSize(width: wh[0], height: wh[1]), dark: dark, back: value("--window")), v = PassesView()
        var facts = PassSamples.make(busy: args.contains("--busy"), value("--accounts").flatMap(Int.init))
        if let d = value("--default") { for i in facts.indices { facts[i].isDefault = facts[i].id == d } }
        if let p = value("--plan"), let i = facts.firstIndex(where: { $0.id == value("--open") }) { facts[i].plan = p }
        let hands = PassSamples.Hands(facts, v)
        if let id = value("--open") { v.open(id, animated: false) }
        let sheet = present(v, facts.count, in: s, from: nil)
        s.wait(0.6)
        if let name = value("--adding") {
            hands.beginAdding()
            (s.window.firstResponder as? NSTextView)?.insertText(name, replacementRange: NSRange(location: NSNotFound, length: 0))
            s.wait(0.6)
        }
        if args.contains("--turned") { v.turn(); s.wait(0.6) }
        if args.contains("--ring") { KeyboardNav.begin(); if let p = v.passes.first(where: { !$0.isOpen }) { s.window.makeFirstResponder(p) }; s.wait(0.2) }
        if args.contains("--ask") {
            Ask.show(Question(title: "Remove Studio?", message: "Its folder ~/.claude-accounts/studio goes to the Trash, with its history and settings. Your Claude account itself stays as it is.", yes: "Remove"),
                     from: v.passes.first { $0.isOpen }?.removeButton, onYes: { _ in })
            s.wait(0.5)
        }
        // stopped on the way
        for (flag, act) in [("--moving", { v.open(value("--to") ?? "studio") }), ("--turning", { v.turn() })] as [(String, () -> Void)] {
            guard let part = value(flag).flatMap(Double.init), let l = s.root.layer else { continue }
            l.speed = 0; l.timeOffset = 0
            CATransaction.flush()
            act()
            CATransaction.flush()
            s.wait(0.05)
            l.timeOffset = DT.Motion.pass * part
            CATransaction.flush()
        }
        s.capture(path)
        withExtendedLifetime((hands, sheet)) {}
        exit(0)
    }
}

// MARK: - The tray at work

@MainActor
private enum PassTrayChecks {
    static func run(_ folder: String) -> Never {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var failed = 0, n = 0
        func check(_ ok: Bool, _ what: String, _ got: Any = "") { n += 1; if !ok { failed += 1; print("FAIL \(what) \(got)") } }
        // what would go on: held or repeating. (A window nobody can see soon stops hearing that the others have ended.)
        func still(_ l: CALayer) -> [String] {
            (l.animationKeys() ?? []).filter { k in l.animation(forKey: k).map { !$0.isRemovedOnCompletion || $0.repeatCount > 1 } ?? false } + (l.sublayers ?? []).flatMap { still($0) }
        }

        // Who stands where
        for n in 1...10 {
            for w: CGFloat in [664, 696, 752, 848] {
                for i in 0..<n {
                    let p = PassesView.plan(n, open: i, width: w, height: 452), f = p.slots.map(\.frame)
                    check(f.allSatisfy { $0.minX >= -PassesView.under && $0.maxX <= w + 0.5 }, "\(n) passes stay in a tray of \(w)", f)
                    check(p.slots.filter { $0.side == .open }.count == 1 && p.slots[i].side == .open, "one is open")
                    check(zip(f, f.dropFirst()).allSatisfy { $0.midX < $1.midX }, "in their order", f)
                    check(p.slots.filter { $0.side != .open }.allSatisfy { $0.seen >= 23 }, "a slip can be pointed at", (n, w, p.slots.map(\.seen)))
                }
            }
        }
        check((1...10).map { PassesView.width($0) } == [624, 720, 816, 912, 912, 912, 912, 912, 912, 912], "the sheet's widths")
        check(PassesView.plan(7, open: 2, width: 848, height: 452).slots.map(\.seen) == [48, 48, 560, 48, 48, 48, 48], "seven share 288")

        let s = OverlaySheet.Stage(size: NSSize(width: 1440, height: 900), dark: false), v = PassesView(), h = PassSamples.Hands(PassSamples.make(busy: false), v)
        let sheet = PassSheet.present(v, 4, in: s, from: nil), w = s.window
        v.takeKeyboard()
        s.wait(0.5)
        func pass(_ id: String) -> PassView { v.passes.first { $0.id == id }! }
        func key(_ code: UInt16, _ chars: String = "", _ mods: NSEvent.ModifierFlags = []) {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                           characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
            w.firstResponder?.keyDown(with: e)
        }
        func mouse(_ t: NSEvent.EventType, _ p: NSPoint) {
            let at = s.root.convert(p, to: nil)
            guard let e = NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            let hit = target ?? s.root.hitTest(s.root.superview!.convert(at, from: nil))
            switch t {
            case .leftMouseDown: target = hit; hit?.mouseDown(with: e)
            case .leftMouseDragged: hit?.mouseDragged(with: e)
            default: hit?.mouseUp(with: e); target = nil
            }
        }
        var target: NSView?
        func middle(_ id: String) -> NSPoint { let b = pass(id).bounds; return s.root.convert(NSPoint(x: b.midX, y: b.maxY - 60), from: pass(id)) }
        func click(_ p: NSPoint) { mouse(.leftMouseDown, p); mouse(.leftMouseUp, p) }
        func quiet(_ what: String) { let k = still(s.root.layer!); check(k.isEmpty, "\(what): nothing moves afterwards", k) }
        func ids() -> [String] { v.facts.map(\.id) }

        check(sheet.cardFrame().size == NSSize(width: 912, height: 536), "912 by 536", sheet.cardFrame())
        check(v.openID == "work" && w.firstResponder === pass("work"), "opens on the default, which has the keyboard", w.firstResponder ?? "nil")
        quiet("open")

        // From one to the next
        key(124)
        check(v.openID == "personal" && w.firstResponder === pass("personal"), "→ opens the next one")
        s.wait(0.1)
        let half = pass("personal").shown.width
        check(half > 88 && half < 560, "it widens on its way", half)
        key(123)
        check(v.openID == "work" && abs(pass("personal").shown.width - half) < 60, "turned round halfway, from where it was", (half, pass("personal").shown.width))
        s.wait(0.6)
        quiet("back again")
        key(123); check(v.openID == "work", "there is nothing before the first")
        click(middle("studio"))
        check(v.openID == "studio" && w.firstResponder === pass("studio"), "a click opens a slip")
        s.wait(0.5)

        // Turning over
        let open = pass("studio")
        click(s.root.convert(NSPoint(x: 100, y: 200), from: open))
        check(v.turned && open.isTurning, "a click on the crest turns it over")
        s.wait(0.1)
        v.turn(); check(!v.turned, "and back halfway")
        s.wait(0.5); quiet("turned back")
        v.turn(); s.wait(0.5)
        check(open.removeButton != nil, "its back has Remove"); quiet("turned")
        func find<T: NSView>(_ t: T.Type, in x: NSView? = nil, _ ok: (T) -> Bool = { _ in true }) -> T? {
            let x = x ?? v
            if x.isHidden { return nil }
            if let y = x as? T, ok(y) { return y }
            for c in x.subviews { if let y = find(t, in: c, ok) { return y } }
            return nil
        }
        find(CrestChoice.self) { $0.crest == "pine" }?.perform()
        check(h.asked.last == "wear studio pine", "a crest is chosen", h.asked)
        check(find(CrestChoice.self) { $0.crest == "plum" }?.isEnabled == false, "not one that somebody has")
        find(MButton.self) { $0.title == "New session…" }?.perform(); check(h.asked.last == "session studio", "a session from its back")
        check(sheet.onEscape?() == true && !v.turned && !sheet.isDismissed, "Escape turns it back")
        s.wait(0.5)
        check(sheet.onEscape?() == false, "and then has nothing left but to close")
        v.turn(); s.wait(0.4); v.open("work"); s.wait(0.5)
        check(!v.turned && find(FrontFace.self) != nil, "another pass opens with its front"); quiet("from the back to another")
        v.open("studio"); s.wait(0.5); v.turn(); s.wait(0.5); v.turn(); s.wait(0.1); v.open("work")
        check(find(RearFace.self) == nil, "another one while it still turns back: its back isn’t left standing over it")
        s.wait(0.5); quiet("from turning back to another")

        // Its name
        v.editName()
        (w.firstResponder as? NSTextView)?.insertText("Harbour works", replacementRange: NSRange(location: NSNotFound, length: 0))
        check(find(PassName.self)?.field.font?.pointSize == 28, "a long name is set smaller")
        check(sheet.onEscape?() == true && find(PassName.self)?.field.stringValue == "Work", "Escape puts the name back", find(PassName.self)?.field.stringValue ?? "")
        v.editName()
        (w.firstResponder as? NSTextView)?.insertText("Dock", replacementRange: NSRange(location: NSNotFound, length: 0))
        w.firstResponder?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        check(h.asked.last == "rename work Dock" && w.firstResponder === pass("work"), "Return keeps it", h.asked.last ?? "")

        // The default, and its stamp
        v.open("studio"); s.wait(0.5)
        find(MButton.self) { $0.title == "Start new sessions here" }?.perform()
        check(h.asked.last == "default studio" && find(StampView.self) { $0.kind == .startsHere } != nil, "stamped", h.asked.last ?? "")
        s.wait(0.5); quiet("stamped")
        find(MButton.self) { $0.title == PassFacts.wayBack }?.perform()
        check(h.asked.last == "default none" && find(StampView.self) { $0.kind == .startsHere } == nil && find(MButton.self) { $0.title == "Start new sessions here" } != nil, "the way back takes the stamp away", h.asked.last ?? "")
        find(MButton.self) { $0.title == "Start new sessions here" }?.perform(); s.wait(0.5); quiet("stamped again")
        for f in v.facts where f.standing != .draft {
            v.open(f.id); s.wait(0.4)
            let back = find(MButton.self, in: pass(f.id)) { $0.title == PassFacts.wayBack } != nil
            check(back == (f.isDefault && f.isIn), "the way back stands on the stamped pass only: \(f.name)", back)
            if f.five != nil { check((find(UsageWindowView.self, in: pass(f.id))?.frame.height ?? 0) > 0, "what is used stands on its pass: \(f.name)") }
        }
        v.open("studio"); s.wait(0.5)

        // Order
        key(123, "", .option)
        check(ids() == ["work", "studio", "personal", "spare"] && v.openID == "studio", "⌥← changes places", ids()); s.wait(0.5)
        let from = middle("work")
        mouse(.leftMouseDown, from)
        for i in 1...30 { mouse(.leftMouseDragged, NSPoint(x: from.x + CGFloat(i) * 26, y: from.y)); s.wait(0.01) }
        check(ids().first == "work" && pass("spare").shown.minX < pass("work").frame.minX, "carried along, the others make room")
        s.capture(folder + "/check-carried.png")
        mouse(.leftMouseUp, NSPoint(x: from.x + 780, y: from.y))
        check(ids() == ["studio", "personal", "spare", "work"] && h.asked.last == "arrange studio,personal,spare,work", "and stands where it was let go", (ids(), h.asked.last ?? ""))
        check(v.openID == "studio", "carrying opens nothing"); s.wait(0.5); quiet("carried")
        let back = middle("work")
        mouse(.leftMouseDown, back); mouse(.leftMouseDragged, NSPoint(x: back.x - 400, y: back.y))
        check(sheet.onEscape?() == true && ids().last == "work", "Escape puts it back")
        mouse(.leftMouseUp, back); s.wait(0.5)

        // One more, one less
        find(MButton.self) { $0.title == "Add account" }?.perform()
        s.wait(0.6)
        check(v.openID == PassesView.draft && sheet.cardFrame().width == 912, "a pass to fill in")
        check((w.firstResponder as? NSTextView)?.delegate as? NSView === find(PassName.self)?.field, "its name has the keyboard")
        (w.firstResponder as? NSTextView)?.insertText("work", replacementRange: NSRange(location: NSNotFound, length: 0))
        w.firstResponder?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        check(find(MWords.self) { $0.text.contains("already exists") } != nil, "what is wrong with the name is said on it")
        v.open("spare"); s.wait(0.6); v.open(PassesView.draft); s.wait(0.6)
        check(find(PassName.self)?.field.stringValue == "work", "what was written on it stays while another is looked at", find(PassName.self)?.field.stringValue ?? "")
        check(sheet.onEscape?() == true && !ids().contains(PassesView.draft), "Escape takes it away"); s.wait(0.6)
        v.open("personal"); s.wait(0.4)
        pass("personal").removeButton?.perform()
        h.remove("personal", from: v); s.wait(0.6)
        check(v.openID == "spare" && sheet.cardFrame().width == 816, "removed: its neighbour opens and the sheet narrows", (v.openID ?? "", sheet.cardFrame().width)); quiet("removed")

        // A small window
        w.setContentSize(NSSize(width: 760, height: 480)); s.root.frame.size = NSSize(width: 760, height: 480); s.wait(0.3)
        check(sheet.cardFrame().minX >= 16 && sheet.cardFrame().minY >= 16, "fits the smallest window", sheet.cardFrame())
        let turnButton = find(MButton.self) { $0.title == "Turn over" }!
        check(v.bounds.contains(v.convert(turnButton.bounds, from: turnButton)), "with its buttons")
        let gone = pass("work")
        check(gone.accessibilityRole() == .button && gone.accessibilityLabel()?.hasPrefix("Dock") == true, "a slip says whose it is", gone.accessibilityLabel() ?? "")
        check(gone.accessibilityCustomActions()?.isEmpty == false, "and can be moved with VoiceOver")

        print(failed == 0 ? "passes: all \(n) checks passed" : "passes: \(failed) of \(n) failed")
        exit(failed == 0 ? 0 : 1)
    }
}

// MARK: - In the real window

/// Only on a made-up home: it says so and stops when it finds the real one.
@MainActor
private enum PassLiveChecks {
    static func run() -> Never {
        let fm = FileManager.default, home = Paths.home
        guard Look.akari, MainWindowController.isTestInstance, !AppCopy.isInstalled, home.path.hasPrefix(NSTemporaryDirectory()) || ["/private/tmp/", "/tmp/"].contains(where: home.path.hasPrefix), home.path != getpwuid(getuid()).map({ String(cString: $0.pointee.pw_dir) }) else {
            print("needs MOCHI_LOOK=akari, --debug-control and CFFIXED_USER_HOME in a temporary folder (home is \(home.path))"); exit(2)
        }
        var failed = 0, n = 0
        func check(_ ok: Bool, _ what: String, _ got: Any = "") { n += 1; if !ok { failed += 1; print("FAIL \(what) \(got)") } }
        func wait(_ s: Double, _ done: () -> Bool = { false }) {
            let end = Date().addingTimeInterval(s)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        // three accounts: a team's, one that works, one that was never logged in
        func account(_ file: URL, _ dir: URL, _ o: [String: Any]?) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? JSONSerialization.data(withJSONObject: o.map { ["oauthAccount": $0] } ?? [:]).write(to: file)
        }
        let others = home.appendingPathComponent(".claude-accounts")
        account(home.appendingPathComponent(".claude.json"), home.appendingPathComponent(".claude"), ["emailAddress": "main@example.com", "organizationType": "claude_team", "organizationName": "Acme", "userRateLimitTier": "default_claude_max_5x"])
        account(others.appendingPathComponent("studio/.claude.json"), others.appendingPathComponent("studio"), ["emailAddress": "studio@example.com", "organizationType": "claude_max", "userRateLimitTier": "default_claude_max_20x"])
        account(others.appendingPathComponent("fresh/.claude.json"), others.appendingPathComponent("fresh"), nil)
        PtyHost.claudeCommandOverride = "stty raw -echo; cat -v"
        MMotion.movesOffscreen = true
        NSApplication.shared.appearance = NSAppearance(named: .aqua)
        let wc = MainWindowController.shared
        guard let w = wc.window as? MochiWindow, let akari = wc.akari else { print("no window"); exit(1) }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -4000, y: -4000, width: 1440, height: 900), display: false)
        wc.isOpen = true
        w.orderBack(nil)
        akari.shown(true)
        wc.sync()
        wait(0.3)
        func leave() -> Never {
            for t in wc.tabs.tabs + wc.tabs.parked where t.core.isRunning { t.core.terminate() }
            wait(0.5)
            print(failed == 0 ? "accounts live: all \(n) checks passed" : "accounts live: \(failed) of \(n) failed")
            exit(failed == 0 ? 0 : 1)
        }

        let all = wc.store.accounts
        func made(_ a: Account) -> Bool { [home.path, "/private" + home.path].contains { a.dir.path.hasPrefix($0 + "/") } }
        check(all.count == 3 && all.allSatisfy(made), "the accounts of the made-up home", all.map(\.dir.path))
        guard all.count == 3, all.allSatisfy(made) else { leave() }
        let studio = all[2], fresh = all[1]
        AccountPrefs.setOrder(all.map(\.id)); AccountPrefs.defaultAccountId = nil
        for a in all { AccountPrefs.setDisplayName(nil, for: a) }
        func tray() -> PassesView? { (wc.currentPage?.viewController as? PassesController)?.passes }
        func facts(_ a: Account) -> PassFacts? { tray()?.facts.first { $0.id == a.id } }

        wc.presentSheet("accounts", filter: ActivityFilter(accountId: studio.id), from: nil)
        check(tray()?.openID == studio.id, "the sheet opens on the account it was asked for", tray()?.openID ?? "nil")
        wait(0.8) { AccountProfiles.of(all[0].id) != nil }
        wait(0.3)
        check(MSheet.current?.cardFrame().size == NSSize(width: 816, height: 536), "as wide as three passes", MSheet.current?.cardFrame() ?? .zero)
        check((w.firstResponder as? PassView)?.id == studio.id, "its pass has the keyboard", w.firstResponder ?? "nil")
        check(facts(all[0])?.plan == "Team, Max 5x limits at Acme" && facts(studio)?.plan == "Max 20x", "plans from .claude.json", tray()?.facts.map(\.plan) ?? [])
        check(facts(fresh)?.standing == .never, "never logged in", facts(fresh)?.standing ?? .fine)
        check(tray()?.facts.contains(where: \.isDefault) == false && facts(all[0])?.staysBecause != nil, "nobody chose a default, so none is stamped, and Claude’s own folder stays")
        check(tray()?.add.isEnabled == false && tray()?.add.disabledReason == RealData.Act.addAccount.why, "a test copy says why it can’t add one")
        check(facts(studio)?.staysBecause == RealData.Act.removeAccount.why, "nor remove one", facts(studio)?.staysBecause ?? "nil")
        wc.presentSheet("accounts", filter: ActivityFilter(accountId: fresh.id), from: nil)
        check(tray()?.openID == fresh.id, "asked for again it goes to that pass")

        // what is changed there is kept with the other preferences
        let hands = tray()?.hands
        hands?.rename(studio.id, "Atelier"); hands?.makeDefault(studio.id); hands?.wear(studio.id, crest: "fan"); hands?.arrange([studio.id, all[0].id, fresh.id])
        check(studio.displayName == "Atelier" && AccountPrefs.defaultAccountId == studio.id && AccountPrefs.crest(for: studio, in: all) == "fan" && AccountPrefs.ordered(all).first == studio, "name, default, crest and order are kept")
        check(tray()?.facts.first?.name == "Atelier" && tray()?.facts.first?.isDefault == true, "and shown at once")
        hands?.makeDefault(nil)
        check(AccountPrefs.defaultAccountId == nil && tray()?.facts.contains(where: \.isDefault) == false, "and given up again: no stamp")
        hands?.makeDefault(studio.id)
        wait(0.6)

        // the first login: a session opens for it, and its pass knows
        hands?.logIn(fresh.id)
        wait(6) { wc.tabs.tabs.contains { $0.core.shellPid > 0 } }
        check(wc.tabs.tabs.first?.account?.id == fresh.id && MSheet.current == nil, "Log in opens a session on it and the sheet makes room", wc.tabs.tabs.count)
        wait(2) { wc.sessions.snapshot.live.count == 1 }
        wc.presentSheet("accounts", filter: ActivityFilter(accountId: fresh.id), from: nil)
        wait(0.5)
        check(facts(fresh)?.standing == .loggingIn(wc.tabs.tabs.first?.id), "its login is under way", facts(fresh)?.standing ?? .fine)
        check(facts(fresh)?.sessions.count == 1, "its session is on its pass", facts(fresh)?.sessions ?? [])

        // in use: it asks, and doesn't remove
        let env = MainPageEnvironment(store: wc.store, sessions: wc.sessions)
        var said: [String] = []
        var work = AccountWork(env: env) { said.append($0 + ". " + $1) }
        let kept = RealData.home
        work.madeUp = (home, { _ in said.append("TRASHED"); return nil })
        RealData.home = "/nowhere"        // as the installed app would; its folder is made up
        work.remove(fresh, then: nil, from: nil, in: w, show: { _ in }, gone: { said.append("gone") })
        check(MAsk.current?.question.title == "fresh is in use" && MAsk.current?.question.destroys == false, "in use: it says so", MAsk.current?.question.title ?? "nothing")
        MAsk.current?.answer(false); wait(0.3)
        // not in use: asked, out of sight, and taken back
        work.remove(studio, then: "New sessions will start where most usage is left.", from: nil, in: w, show: { _ in }, gone: { said.append("gone") })
        check(MAsk.current?.question.title == "Remove Atelier?" && MAsk.current?.question.message.contains("New sessions will start where most usage is left.") == true, "asks, and says what changes", MAsk.current?.question.message ?? "")
        MAsk.current?.answer(true); wait(0.4)
        check(said == ["gone"] && AccountWork.leaving == [studio.id] && facts(studio) == nil, "out of sight", (said, tray()?.facts.map(\.name) ?? []))
        check(Toasts.debug(press: true) == "ok", "Undo is offered"); wait(0.5)
        check(AccountWork.leaving.isEmpty && facts(studio) != nil && !said.contains("TRASHED") && studio.displayName == "Atelier", "taken back: nothing had happened to it", said)
        // and not taken back
        work.remove(studio, then: "New sessions will start where most usage is left.", from: nil, in: w, show: { _ in }, gone: {})
        MAsk.current?.answer(true); wait(0.2)
        check(!said.contains("TRASHED"), "its folder is still there while it can be taken back")
        Toasts.settleAll(); wait(0.3)
        check(said.filter { $0 == "TRASHED" }.count == 1 && AccountPrefs.customName(for: studio) == nil && AccountPrefs.defaultAccountId == nil, "then it goes, once, and nobody is the default", said)
        RealData.home = kept
        leave()
    }
}

// MARK: - The deeds, in made-up homes

/// Part of `--accounts-selftest`. Real folders in the temporary directory, a Trash of its own, accounts that don't exist.
@MainActor
enum PassChecks {
    static func run(_ env: MainPageEnvironment) -> Bool {
        var ok = true
        func expect(_ name: String, _ cond: Bool, _ got: Any = "") { print("\(cond ? "PASS" : "FAIL")  passes: \(name)\(cond ? "" : " \(got)")"); ok = ok && cond }
        let fm = FileManager.default, base = fm.temporaryDirectory.appendingPathComponent("mochi-passes-selftest-\(UUID().uuidString.prefix(8))"), home = base.appendingPathComponent("home"), bin = base.appendingPathComponent("trash")
        let root = home.appendingPathComponent(".claude-accounts"), main = home.appendingPathComponent(".claude"), realHome = RealData.home
        for u in [main, root.appendingPathComponent("studio"), root.appendingPathComponent("spare"), bin, base.appendingPathComponent("elsewhere")] { try? fm.createDirectory(at: u, withIntermediateDirectories: true) }
        try? Data("{}".utf8).write(to: main.appendingPathComponent("settings.json"))
        defer { RealData.home = realHome; try? fm.removeItem(at: base) }

        var said: [String] = [], opened: [Launch] = [], env = env
        env.openTab = { l, _ in opened.append(l) }
        var work = AccountWork(env: env) { said.append($0 + ": " + $1) }
        work.madeUp = (home, { u in let to = bin.appendingPathComponent(u.lastPathComponent); try fm.moveItem(at: u, to: to); return to })
        func account(_ n: String) -> Account { Account(index: 9, name: n, dir: root.appendingPathComponent(n), isPrimary: false) }
        let studio = account("studio"), spare = account("spare")
        func there(_ a: Account) -> Bool { fm.fileExists(atPath: a.dir.path) }

        // names
        expect("folder names", ["Nightly jobs", "  Café №1 ", "a/b..c", "काम", "!!", "-x-"].map(AccountWork.folderName) == ["nightly-jobs", "cafe-no1", "a-b..c", "kama", "", "x"]
               || ["Nightly jobs", "a/b..c", "!!", "-x-"].map(AccountWork.folderName) == ["nightly-jobs", "a-b..c", "", "x"], ["Nightly jobs", "  Café №1 ", "a/b..c", "काम", "!!", "-x-"].map(AccountWork.folderName))
        expect("no folder name leaves the accounts folder", ["../x", "..", ".", "/etc", ".hidden", "~"].allSatisfy { let f = AccountWork.folderName($0); return !f.contains("/") && !f.hasPrefix(".") })
        expect("a name that exists is refused", work.problem("studio")?.contains("already exists") == true && work.problem("fresh") == nil && work.problem("a b") != nil && work.problem("7") != nil)

        // a test copy on the real accounts (this home is the real one)
        RealData.home = home.path
        expect("a test copy adds nothing", work.whyNotAdd() == RealData.Act.addAccount.why && work.whyNotAdd(installed: true) == nil)
        work.add("fresh")
        expect("whatever asks for it", !there(account("fresh")) && opened.isEmpty && said.count == 1, said)
        expect("nor removes anything", work.whyNotRemove(studio) == .testCopy)
        work.finish(studio)
        expect("whatever asks for it", there(studio) && said.last?.contains(RealData.Act.removeAccount.why) == true, said)
        RealData.home = realHome

        // as the installed app would, in the made-up home
        said = []
        work.add("fresh")
        let link = root.appendingPathComponent("fresh/settings.json").path
        expect("adding makes the folder with the shared settings", (try? fm.destinationOfSymbolicLink(atPath: link)) == main.appendingPathComponent("settings.json").path, said)
        expect("and opens Claude in it", opened.count == 1 && opened.first?.configDir == root.appendingPathComponent("fresh").path)
        expect("Claude’s own folder stays", work.whyNotRemove(Account(index: 1, name: "main", dir: main, isPrimary: true)) == .primary && work.whyNotRemove(Account(index: 1, name: "main", dir: main, isPrimary: false)) == .primary)
        expect("and one outside", work.whyNotRemove(Account(index: 2, name: "x", dir: base.appendingPathComponent("elsewhere"), isPrimary: false)) == .outsideAccountsFolder)
        env.store.sessions[studio.id] = [RunningSession(pid: 1, name: "x", cwd: "/", status: "idle", startedAt: Date())]
        work.finish(studio)
        expect("one in use stays", there(studio) && said.count == 1 && work.inUse(studio) == 1, said)
        env.store.sessions[studio.id] = nil
        let was = AccountPrefs.defaultAccountId
        AccountPrefs.defaultAccountId = studio.id
        AccountPrefs.setDisplayName("Atelier", for: studio)
        work.finish(studio)
        expect("removed: its folder is in the Trash, whole", !there(studio) && fm.fileExists(atPath: bin.appendingPathComponent("studio").path) && said.count == 1, said)
        expect("its name is forgotten, and no other one becomes the default", AccountPrefs.customName(for: studio) == nil && AccountPrefs.defaultAccountId == nil)
        AccountPrefs.defaultAccountId = was
        work.finish(studio)
        expect("twice does no harm", there(spare) && said.count == 2, said)

        // words
        let now = Date(timeIntervalSince1970: 1_800_000_000), reset = now.addingTimeInterval(3600)
        func usage(_ p: Double, at: Date? = nil) -> Usage { Usage(session: Limit(id: "five", label: "5h", percent: p, resetsAt: reset), fetchedAt: at ?? Date()) }
        expect("what is used, lasting", PassFacts.used(usage(38), .fine, .lasts(reset: reset), now: now).hasPrefix("38% used, lasts until its reset at "))
        expect("running out", PassFacts.used(usage(77), .early(reset, 18), .early(minutes: 18, reset: reset), now: now).hasPrefix("77% used, runs out around "))
        expect("nothing left", PassFacts.used(usage(100), .out(until: reset), .out(until: reset), now: now).hasPrefix("Used up until "))
        expect("not known", PassFacts.used(nil, .fine, .unknown, now: now) == "Not known yet")
        expect("an old number says so", PassFacts.used(usage(38, at: Date().addingTimeInterval(-7200)), .fine, .unknown, now: now).hasPrefix("38% used, read "))
        expect("nothing about a login that is gone", PassFacts.used(usage(38), .loggedOut(.expired), .loggedOut, now: now) == "Shown once you are logged in")
        return ok
    }
}
#endif
