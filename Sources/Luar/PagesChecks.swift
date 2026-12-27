import AppKit

#if DEBUG
/// What the pages do, off screen, with a made-up day; nothing of the person's is read or started
/// (`LUAR_LOOK=paper Luar --component-png pages check --debug-control`).
@MainActor
enum PagesChecks {
    static func run() -> Never {
        var failed = 0, n = 0
        func check(_ what: String, _ ok: Bool, _ got: Any = "") { n += 1; if !ok { failed += 1; print("FAIL \(what): \(got)") } }
        func wait(_ s: Double, _ done: () -> Bool = { false }) { let end = Date().addingTimeInterval(s); while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .aqua)
        DT.registerFonts()
        let before = Set(UserDefaults.standard.dictionaryRepresentation().keys)

        // Words
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 15))!
        func days(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }
        check("ago", [0, 1, 3, 8, 15, 70, 400].map { Say.ago(days($0), now) } == ["Just now", "Yesterday", "3 days ago", "Last week", "2 weeks ago", "2 months ago", "Last year"], [0, 1, 3, 8, 15, 70, 400].map { Say.ago(days($0), now) })
        check("quiet", Say.quiet(days(3), now) == "Quiet for 3 days." && Say.quiet(days(1), now) == "Quiet since yesterday.", Say.quiet(days(3), now))
        for (z, room) in [(CGFloat(34), CGFloat(559)), (34, 359)] {
            let short = HomeGreeting.fit("Good afternoon", "Mira", room), long = HomeGreeting.fit("Good afternoon", "Maximiliana Theodora", room), longest = HomeGreeting.fit("Good afternoon", String(repeating: "Maximiliana ", count: 3), room)
            check("a short name has its full size, in \(room)", short.size == z && short.line.all == "Good afternoon, Mira", short)
            check("a long one makes the line smaller or is left out, never cut", HomeGreeting.width(long.line, long.size) <= room && (long.line.rest.isEmpty ? long.size == 34 : long.size >= 26), long)
            check("the longest is left out", longest.line.all == "Good afternoon" && longest.size == 34, longest)
        }
        check("greetings", [3, 9, 13, 20].map(HomePage.greeting) == ["Still up?", "Good morning", "Good afternoon", "Good evening"])
        func said(_ p: [PageSentence.Piece]) -> String { p.map(\.words).joined() }
        check("home's line", said(HomePage.saying(.init(wants: 2, working: 2))) == "Two sessions need you, and two are working." && said(HomePage.saying(.init())) == "Nothing needs you, and nothing is running." && said(HomePage.saying(.init(wants: 1, working: 1))) == "One session needs you, and one is working.")
        check("thirty drawings in the offer", Set(PageIdeas.make(name: "x", changes: 0, broken: nil, pr: nil, fresh: true).map(\.icon)).isSubset(of: Faces.drawings))
        let three = PageIdeas.make(name: "harbor", changes: 4, broken: "Dev server", pr: nil, fresh: false)
        check("what is true comes first", three.count == 3 && three[0].text.contains("Dev server") && three[1].text.contains("4 files"), three.map(\.text))

        // A sentence that wraps keeps its links whole
        let s = PageSentence([.text("In "), .whole("~/Code/harbor"), .text(", "), .link("five things ran today", "a"), .text(" and "), .link("four files are not committed", "b"), .text(".")], font: DT.font(.footnote), align: .center, line: 16)
        s.frame = NSRect(x: 0, y: 0, width: 600, height: s.height(within: 600)); s.layoutSubtreeIfNeeded()
        check("one line when there is room", s.height(within: 600) == 16)
        let two = s.height(within: 260)
        s.frame = NSRect(x: 0, y: 0, width: 260, height: two); s.layoutSubtreeIfNeeded()
        check("more when there isn't, links inside", two >= 32 && s.subviews.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= 262 && $0.frame.maxY <= two + 2 }, s.subviews.map(\.frame))

        // What is sent, and what waits
        let who = SampleWorld(busy: false).accounts[0].account, ref = IssueRef(owner: "example", repo: "harbor", number: 212)
        let issue = GitHubIssue(ref: ref, title: "Wrong day in June", body: "Body", labels: [], comments: [])
        var p = PageStart(project: "/demo/harbor", account: who, words: "Do it")
        check("your own words are sent on", LiveWorld.prompt(p)?.send == true && LiveWorld.prompt(p)?.text == "Do it")
        p.issue = (ref, issue)
        check("an issue's text waits for you", LiveWorld.prompt(p)?.send == nil && LiveWorld.prompt(p)?.lead?.contains("#212") == true && LiveWorld.prompt(p)?.text.hasPrefix("Do it\n\n") == true)
        p.issue = (ref, nil)
        check("one that couldn't be read is a link", LiveWorld.prompt(p)?.text.contains(ref.url) == true)
        check("nothing written, nothing queued", LiveWorld.prompt(PageStart(project: "/", account: who)) == nil)
        let old = try? JSONDecoder().decode(FirstPrompt.Pending.self, from: Data(#"{"text":"a","label":"b","at":0}"#.utf8))
        check("prompts saved by an older version still open", old?.text == "a" && old?.send == nil)

        // Return only where the words stand
        let rule = String(repeating: "─", count: 20)
        func screen(_ l: [String], _ y: Int, _ x: Int, _ typed: String?) -> ClaudeScreen { ClaudeScreen(lines: l, cursor: (x, y), promptRow: typed == nil ? nil : y, typed: typed) }
        check("words in the box", screen([rule, "❯ Fix it", rule], 1, 8, "Fix it").wordsInBox == ["❯ Fix it"])
        check("two lines of them", screen([rule, "❯ Fix it", "  and test", rule], 2, 10, nil).wordsInBox?.count == 2)
        check("an empty box", screen([rule, "❯", rule], 1, 2, "").wordsInBox == nil)
        check("a hint is not words", screen([rule, "❯ Try \"fix\"", rule], 1, 5, "").wordsInBox == nil)
        check("a question is never answered", screen(["Allow this?", "❯ 1. Yes", "  2. No"], 1, 0, "1. Yes").wordsInBox == nil && screen([rule, "❯ 1. Yes", "  2. No", rule], 1, 0, "1. Yes").wordsInBox == nil)

        // The pages
        StartBox.forget()
        let world = SampleWorld(busy: false), w = PagesPreview.Off(contentRect: NSRect(x: -5000, y: -5000, width: 1148, height: 884), styleMask: [.borderless], backing: .buffered, defer: false)
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1148, height: 884))
        w.contentView = root
        w.orderBack(nil)
        func put(_ v: NSView, _ z: NSSize) { root.subviews.forEach { $0.removeFromSuperview() }; w.setContentSize(z); v.frame = NSRect(origin: .zero, size: z); root.addSubview(v); v.layoutSubtreeIfNeeded(); wait(0.05) }
        func all(_ v: NSView) -> [NSView] { v.subviews + v.subviews.flatMap(all) }
        func rows(_ v: NSView) -> [MRow] { all(v).compactMap { $0 is PageRow || $0 is EarlierRow ? $0 as? MRow : nil }.sorted { $0.convert($0.bounds, to: v).minY < $1.convert($1.bounds, to: v).minY } }

        let home = HomePage(.home(project: nil), world: world)
        put(home.view, NSSize(width: 1148, height: 884)); home.setVisible(true); wait(0.1)
        check("three ideas and three sessions", rows(home.view).count == 6, rows(home.view).count)
        check("never one that waits", !rows(home.view).contains { $0.title.contains("flaky") })
        // what to call them
        let hello = home.parts.hello
        check("nobody said: the greeting is what it always was", hello.said == "Good afternoon" && !hello.isAsking)
        You.madeUp = "Mira Vale"
        for z in [NSSize(width: 1148, height: 884), NSSize(width: 488, height: 464)] {
            let at = "\(Int(z.width)) wide"
            func apart() -> Bool { let v = hello.subviews.filter { !$0.isHidden && !($0 is HomeGreeting.Piece) }.map(\.frame); return v.enumerated().allSatisfy { i, a in a.maxX <= hello.bounds.width - 40 && a.maxY <= hello.frame.height + 4.5 && v[(i + 1)...].allSatisfy { !$0.intersects(a) } } }
            func key(_ c: UInt16, _ s: String) { if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: c) { w.sendEvent(e) }; wait(0.1) }
            world.asksName = true; world.name = nil; put(home.view, z); world.onChange?(); wait(0.1)
            check("\(at): the question, with a name for VoiceOver", hello.parts.question?.accessibilityLabel() == "What should I call you?" && hello.parts.cross?.accessibilityLabel() != nil && apart(), hello.frames)
            hello.parts.question?.perform(); wait(0.1)
            check("\(at): written in its place, begun with macOS’s name", hello.parts.field?.stringValue == "Mira" && hello.parts.field?.isFocused == true && apart(), hello.frames)
            world.onChange?(); wait(0.05)
            check("\(at): what happens meanwhile leaves the pen alone", hello.parts.field?.isFocused == true)
            key(53, "\u{1B}")
            check("\(at): Escape leaves the question", hello.parts.question != nil && hello.parts.field == nil && world.asksName)
            hello.parts.question?.perform(); wait(0.1); _ = home.focusFirst(); wait(0.1)
            check("\(at): going elsewhere without a word is no answer", hello.parts.question != nil && world.asksName && w.firstResponder === home.box.box.text, w.firstResponder ?? "")
            hello.parts.question?.perform(); wait(0.1)
            (w.firstResponder as? NSTextView)?.insertText("Nilo", replacementRange: NSRange(location: 0, length: 4)); _ = home.focusFirst(); wait(0.1)
            check("\(at): what was written is kept", world.name == "Nilo" && !world.asksName && hello.said == "Good afternoon, Nilo", hello.said)
            world.asksName = true; world.name = nil; world.onChange?(); wait(0.1); hello.parts.question?.perform(); wait(0.1); key(36, "\r")
            check("\(at): Return keeps it, and the box has the keyboard", world.name == "Mira" && hello.said == "Good afternoon, Mira" && w.firstResponder === home.box.box.text, hello.said)
            check("\(at): and it is one line again", hello.frame.height == 40, hello.frame)
            world.asksName = true; world.name = nil; world.onChange?(); wait(0.1); hello.parts.cross?.perform(); wait(0.1)
            check("\(at): the cross answers for good", !world.asksName && world.name == nil && hello.said == "Good afternoon" && !hello.isAsking)
        }
        // a question that is still there when evening comes
        world.asksName = true; world.name = nil; world.onChange?(); world.hour = 19; world.onChange?(); wait(0.05)
        check("evening comes: one question still", hello.said == "Good evening" && hello.subviews.filter { $0 is HomeGreeting.Question }.count == 1, hello.said)
        world.asksName = false; world.hour = 14; world.onChange?(); wait(0.05)
        // changed in Settings: seen once that is gone
        put(home.view, NSSize(width: 1148, height: 884))
        world.name = "Mira"; world.onChange?(); wait(0.05)
        MSheet.present(NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200)), in: w, width: 300, name: "Settings"); wait(0.1)
        world.name = "Nilo"; world.onChange?(); wait(0.05); world.name = "Nora"; world.onChange?(); wait(0.05)
        check("behind a sheet the greeting waits", hello.said == "Good afternoon, Mira" && MSheet.current != nil, hello.said)
        MSheet.current?.dismiss(); wait(1)
        check("and changes once the sheet has gone", hello.said == "Good afternoon, Nora" && MSheet.current == nil, hello.said)
        world.hour = 2; world.name = "Mira"; world.onChange?(); wait(0.05)
        check("at night", hello.said == "Still up, Mira?" && hello.subviews.contains { $0.accessibilityValue() as? String == "Still up, Mira?" }, hello.said)
        world.hour = 14; world.name = nil; world.onChange?(); put(home.view, NSSize(width: 1148, height: 884)); wait(0.05)
        check("the keyboard goes to the box", home.focusFirst() && w.firstResponder === home.box.box.text)
        let box = home.box.box
        for ch in "see github.com/example/harbor/issues/21" { box.text.insertText(String(ch), replacementRange: box.text.selectedRange()) }
        check("a link being typed is left alone", box.issue == nil, box.words)
        box.text.insertText(" ", replacementRange: box.text.selectedRange())
        check("until something follows it", box.issue?.number == 21 && box.words == "see", box.words)
        box.issue = nil; box.onLeaveIssueOut?()
        box.words = ""
        rows(home.view).first { $0.isQuiet }?.perform()
        check("an idea goes into the box", box.words == "Fix whatever makes the calendar test fail" && world.started.isEmpty, box.words)
        let last = box.words
        rows(home.view).filter(\.isQuiet).last?.perform()
        check("another idea takes its place", box.words != last && !box.words.contains(last) && !box.words.isEmpty, box.words)
        box.text.insertText(" now", replacementRange: NSRange(location: box.text.string.utf16.count, length: 0))
        rows(home.view).first { $0.isQuiet }?.perform()
        check("but never what somebody wrote", box.words.contains(" now\n"), box.words)
        box.words = ""; rows(home.view).first { $0.isQuiet }?.perform()
        world.refuse = "No room"
        box.onSend?(box.words); wait(0.05)
        check("what didn't start is still written there", box.words.hasPrefix("Fix") && !box.isBusy)
        world.refuse = nil
        box.onSend?(box.words); wait(0.05)
        check("sending starts it, once", world.started.count == 1 && world.started[0].project == "/demo/harbor" && world.started[0].words.hasPrefix("Fix") && box.words.isEmpty, world.started.count)
        box.onSend?(""); check("nothing written: nothing starts", world.started.count == 1)
        _ = box.onCommandReturn?(); check("⌘↩ starts a bare session", world.started.count == 2 && world.started[1].isEmpty)
        box.words = "kept"
        home.show(.home(project: "/demo/kiln"))
        check("words stay when the project changes", box.words == "kept" && home.box.project == "/demo/kiln")
        box.words = ""
        home.show(.home(project: "/demo/fieldnotes"))
        box.words = "go"; box.onSend?("go")
        check("a logged out account isn't used", world.started.last?.account.name == "Work", world.started.last?.account.name ?? "")
        box.words = String(repeating: "word ", count: 200); wait(0.05)
        check("it grows, to a point", box.frame.height > 200 && box.frame.height < 260, box.frame.height)
        box.words = ""; wait(0.05)
        home.setVisible(false)

        for (z, lamp) in [(NSSize(width: 1148, height: 884), 225), (NSSize(width: 728, height: 684), 168), (NSSize(width: 1508, height: 1084), 225), (NSSize(width: 446, height: 684), 168)] as [(NSSize, CGFloat)] {
            for place in [StagePlace.home(project: "/demo/harbor"), .project("/demo/harbor")] {
                let page = Pages.make(place, SampleWorld(busy: true))
                put(page.view, z); page.setVisible(true); wait(0.05)
                let corner = StageCorner.rect.insetBy(dx: -4, dy: -4)
                let hit = all(page.view).filter { v in (v is MInteractiveView || v is MWords || v is PageSentence) && !v.isHiddenOrHasHiddenAncestor && v.convert(v.bounds, to: page.view).intersects(corner) }
                check("the corner is free \(place) \(z)", hit.isEmpty, hit)
                check("nothing wider than the page \(z)", rows(page.view).allSatisfy { let r = $0.convert($0.bounds, to: page.view); return r.minX >= 16 && r.maxX <= z.width - 16 })
                if case .project = place { check("the lantern by height \(z)", all(page.view).contains { ($0 as? ProjectLantern)?.size == lamp }) }
                page.setVisible(false)
            }
        }

        let page = ProjectPage(.project("/demo/harbor"), world: world)
        put(page.view, NSSize(width: 1148, height: 884)); page.setVisible(true); wait(0.1)
        check("it watches its project", world.said.contains("watch /demo/harbor"))
        let was = rows(page.view)
        check("sessions, servers, two from before", was.map(\.title) == ["Fix the flaky berth calendar test", "Queue uploads while offline", "Dev server", "Tests, watching", "Let harbour masters move a booking", "Speed up the berth map"], was.map(\.title))
        world.onChange?(); wait(0.05)
        check("said again, it is the same rows", zip(rows(page.view), was).allSatisfy { $0 === $1 })
        // The pin at the end of its name
        let pin = page.pin
        func beside() -> Bool { let f = pin.frame, n = page.nameForFilm.frame; return f.minX > n.midX && f.maxX <= pin.superview!.bounds.width - PageMeasure.side && f.midY > n.minY && f.midY < n.maxY }
        check("pinned: filled, and a click unpins", pin.symbol == "pin-filled" && pin.toolTip == "Unpin" && pin.accessibilityLabel() == "Unpin" && beside(), pin.symbol)
        pin.perform(); wait(0.05)
        check("unpinned by a click: outlined, and a click pins", world.said.last == "unpin project /demo/harbor" && pin.symbol == "pin" && pin.toolTip == "Pin to the top" && pin.accessibilityLabel() == "Pin to the top", world.said.last ?? "")
        world.day.projects[world.day.projects.firstIndex { $0.path == "/demo/harbor" }!].pinned = true; world.onChange?(); wait(0.05)
        check("pinned elsewhere, it follows", pin.symbol == "pin-filled")
        check("the keyboard reaches it", pin.isFocusable && pin.acceptsFirstResponder)
        world.state = "moved"; world.onChange?(); wait(0.05)
        check("a folder that is gone can be unpinned too", pin.isEnabled && beside())
        world.state = ""; world.onChange?(); wait(0.05)
        for (name, z) in [("Orchard data pipeline and nightly imports", NSSize(width: 1148, height: 884)), (String(repeating: "A name that goes on and on ", count: 9), NSSize(width: 488, height: 464)), (String(repeating: "Unbroken", count: 20), NSSize(width: 676, height: 464))] {
            let named = SampleWorld(busy: false)
            named.day.projects[2].name = name
            let long = ProjectPage(.project(named.day.projects[2].path), world: named)
            put(long.view, z); long.setVisible(true); wait(0.05)
            let end = (long.nameForFilm as! MWords).end, n = long.nameForFilm.frame
            check("a long name takes two lines at most and ends before the pin", n.height <= 80 && n.midX + end.wide / 2 <= long.pin.frame.minX && long.pin.frame.maxX <= z.width - PageMeasure.side && long.pin.frame.midY > n.maxY - 40, (n, end, long.pin.frame))
            long.setVisible(false)
        }
        put(page.view, NSSize(width: 1148, height: 884))
        // Its name, written where it stands
        page.beginRename()
        if let f = page.fieldForChecks {
            check("the field lies on the name", abs(f.frame.minY - page.nameForFilm.frame.minY) <= 4 && f.frame.minX == page.nameForFilm.frame.minX && f.frame.size == page.nameForFilm.frame.size && f.string == page.title && page.pin.isHidden, (f.frame, page.nameForFilm.frame))
            /// The highest and the lowest row of pixels its letters touch, in points from the top of the page.
            func ink(_ v: NSView) -> [CGFloat] {
                guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return [] }
                v.cacheDisplay(in: v.bounds, to: r)
                let k = CGFloat(r.pixelsHigh) / v.bounds.height, rows = (0..<r.pixelsHigh).filter { y in (0..<r.pixelsWide).contains { (r.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 } }
                return [rows.first, rows.last].compactMap { $0.map { v.frame.minY + CGFloat($0) / k } }
            }
            f.setSelectedRange(NSRange(location: 0, length: 0)); f.insertionPointColor = .clear
            page.nameForFilm.isHidden = false
            let letters = (ink(f), ink(page.nameForFilm))
            page.nameForFilm.isHidden = true; f.insertionPointColor = DT.ink
            check("its letters stay where they were", letters.0.count == 2 && letters.1.count == 2 && zip(letters.0, letters.1).allSatisfy { abs($0 - $1) <= 0.5 }, letters)
            let line = page.box.frame.minY
            f.selectAll(nil); f.insertText(String(repeating: "A name that goes on and on ", count: 5), replacementRange: NSRange(location: NSNotFound, length: 0)); wait(0.05)
            check("a long one has the room it needs", f.frame.height >= f.used && f.frame.height > 40 && page.box.frame.minY >= f.frame.maxY && page.box.frame.minY != line, (f.frame, f.used, page.box.frame))
            f.selectAll(nil); f.insertText("Two\nlines", replacementRange: NSRange(location: NSNotFound, length: 0)); wait(0.05)
            check("it is one line, whatever was pasted", f.string == "Two lines", f.string)
            f.selectAll(nil); f.deleteBackward(nil); wait(0.05)
            check("empty, it says what the folder is called", f.placeholder == "harbor" && f.frame.width < page.nameForFilm.frame.width && abs(f.frame.midX - page.nameForFilm.frame.midX) <= 1, f.frame)
            world.onChange?(); wait(0.05)
            check("news doesn't take it away", page.isRenaming && f.superview != nil)
            f.insertText("Quay", replacementRange: NSRange(location: NSNotFound, length: 0)); f.doCommand(by: #selector(NSResponder.insertNewline(_:))); wait(0.05)
            check("Return keeps it", world.said.contains("rename project /demo/harbor Quay") && page.title == "Quay" && !page.isRenaming && !page.pin.isHidden && beside(), page.title)
            world.rename(project: "/demo/harbor", "Harbor"); wait(0.05)
        } else { check("the name can be written", false) }

        page.openForPicture("early"); wait(0.3)
        check("all from before, and a field to find one", rows(page.view).count == 9 && all(page.view).contains { $0 is MSearchField && !$0.isHiddenOrHasHiddenAncestor }, rows(page.view).count)
        if let f = all(page.view).compactMap({ $0 as? MSearchField }).first { f.stringValue = "tide"; f.onChange?("tide") }
        wait(0.05)
        check("found by a word of it", rows(page.view).filter { $0.title.contains("tide") }.count == 1 && !rows(page.view).contains { $0.title.contains("Speed up") })
        rows(page.view).first { $0.title.contains("tide") }?.perform()
        check("a click goes on with it", world.said.last == "resume Add tide times to the day view", world.said.last ?? "")
        page.show(.project("/demo/orchard")); wait(0.1)
        check("another project starts shut", !all(page.view).contains { $0 is MSearchField && !$0.isHiddenOrHasHiddenAncestor } && page.title.hasPrefix("Orchard"))
        page.show(.project("/demo/harbor")); wait(0.1)
        page.openForPicture("ran"); wait(0.3)
        check("what runs and what ran", rows(page.view).contains { $0.title == "Test browser" } && rows(page.view).contains { $0.title == "Build" })
        check("a server stands on the page once", rows(page.view).filter { $0.title == "Dev server" }.count == 1, rows(page.view).map(\.title))
        page.openForPicture("dev"); wait(0.3)
        check("a server opens to what it printed", all(page.view).contains { ($0 as? PageOutput)?.lines.contains("VITE v7.2.0  ready in 412 ms") == true })
        let stop = all(page.view).compactMap { $0 as? MIconButton }.first { $0.accessibilityText == "Stop" }
        stop?.perform(); wait(0.05)
        check("Stop stops it, and says so", world.said.last == "stop dev", world.said.last ?? "")
        page.setVisible(false)
        check("away, it watches nothing", world.said.last == "watch nothing" && world.onChange == nil)

        let busy = SampleWorld(busy: true), many = ProjectPage(.project("/demo/harbor"), world: busy)
        put(many.view, NSSize(width: 1148, height: 884)); many.setVisible(true); wait(0.1)
        check("six rows of what is alive at most", rows(many.view).count == 8 || rows(many.view).contains { $0.title.hasSuffix(" more") } == false, rows(many.view).map(\.title))
        many.setVisible(false)

        // At rest
        func moving(_ l: CALayer) -> Int { (l.animationKeys()?.count ?? 0) + (l.sublayers ?? []).reduce(0) { $0 + moving($1) } }
        put(home.view, NSSize(width: 1148, height: 884)); w.makeFirstResponder(nil); wait(0.8)
        func which(_ l: CALayer) -> [String] { (l.animationKeys() ?? []).map { "\($0) on \(l.delegate.map { "\(type(of: $0))" } ?? "a layer")" } + (l.sublayers ?? []).flatMap(which) }
        check("nothing moves at rest", home.view.layer.map(moving) ?? 0 == 0, home.view.layer.map(which) ?? [])

        var unread = ProjectFacts(path: "/demo/harbor", name: "Harbor"); unread.past = nil
        check("a project whose sessions are still looked up says so", said(ProjectPage.standing(unread, now, waits: true)) == "Looking up its sessions." && said(ProjectPage.standing(unread, now)) == " ")

        // New project
        let fm = FileManager.default, base = NSTemporaryDirectory() + "luar-pages-\(getpid())"
        try? fm.createDirectory(atPath: base + "/taken", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: base + "/taken-2", withIntermediateDirectories: true)
        func sheet(_ name: String = "") -> NewProjectPage { let s = NewProjectPage(world: world, name: name, locations: [base]); put(s, NSSize(width: 640, height: s.preferredHeight)); return s }
        var s1 = sheet()
        check("598 high, as designed", abs(s1.preferredHeight - 598) <= 1, s1.preferredHeight)
        check("no name, no button", !s1.canSubmit)
        ProjectName.check(check)
        // whoever has written what they want can start
        func press(_ v: NSView) {
            let p = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil), h = root.frame.height
            guard R5UI.hit(p.x, h - p.y, w) === v else { check("a press reaches \(v.accessibilityLabel() ?? "it")", false, R5UI.hit(p.x, h - p.y, w) ?? "nothing"); return }
            R5UI.direct(p.x, h - p.y, w, clicks: 1, mods: [], right: false)
        }
        func line(_ s: NewProjectPage) -> String { s.line.pieces.map(\.words).joined() }
        w.makeFirstResponder(s1.box.text)
        press(s1.create)
        check("nothing at all: a press on Create says what is missing, and the caret goes there", line(s1) == "Give it a name first." && w.firstResponder === s1.name, line(s1))
        check("and the button has it as its reason", s1.create.toolTip == "Give it a name first", s1.create.toolTip ?? "none")
        s1.name.insertText("T", replacementRange: NSRange(location: 0, length: 0))
        check("a letter written, and it can be made", s1.canSubmit && s1.create.isEnabled && line(s1).hasPrefix("Creates "), line(s1))
        s1.name.selectAll(nil); s1.name.insertText("", replacementRange: s1.name.selectedRange())
        check("taken away again, it asks for nothing yet", !s1.canSubmit && line(s1) == "Its folder is named after it.", line(s1))
        rows(s1).first { $0.title == "A small web app" }?.perform()
        check("a suggestion alone is enough", s1.canSubmit && s1.create.isEnabled && s1.name.string.isEmpty && s1.name.placeholder == "Small web app" && s1.target == .create(base + "/Small-web-app"), s1.name.placeholder)
        check("and the line says what will happen", line(s1).contains("Small-web-app") && line(s1).contains("then starts Claude on"), line(s1))
        s1.box.words = "Build me a tide clock for the kitchen"; wait(0.5)
        check("their own words name it", s1.proposal == "Tide clock" && s1.target == .create(base + "/Tide-clock"), s1.proposal)
        s1.box.words = "Something taken"; s1.box.words = "taken"
        check("not with every letter", s1.proposal == "Tide clock", s1.proposal)
        wait(0.5)
        check("a free one where the folder exists", s1.proposal == "Taken 3" && s1.target == .create(base + "/Taken-3"), s1.proposal)
        s1.name.insertText("Mine", replacementRange: NSRange(location: 0, length: 0))
        check("what is written for a name goes over it", s1.proposal.isEmpty && s1.target == .create(base + "/Mine"), s1.target)
        // "No Git" was said for another project once
        UserDefaults.standard.set(false, forKey: NewProject.Key.git); NewProjectPage.forget(); s1 = sheet("again")
        check("the next project has a repository again", line(s1).contains("with a new Git repository"), line(s1))
        UserDefaults.standard.removeObject(forKey: NewProject.Key.git)
        NewProjectPage.forget(); s1 = sheet(); s1.box.words = ""; wait(0.5)
        check("no words, no proposal", s1.proposal.isEmpty && !s1.canSubmit, s1.proposal)
        // pressed before the words have become a name
        var early: (PageStart, String)?
        s1.onStart = { a, b, _, _, _ in early = (a, b) }
        s1.box.words = "make a star chart"
        press(s1.create); wait(8) { early != nil }
        check("pressed at once after writing, it is made under that name and starts", early?.1 == base + "/Star-chart" && early?.0.words == "make a star chart", early?.1 ?? line(s1))
        // without a task no session starts, and the line doesn't promise one
        s1 = sheet("quiet")
        check("without a task the line says its page opens", line(s1).hasSuffix("opens its page.") && !line(s1).contains("Claude"), line(s1))
        early = nil; s1.onStart = { a, b, _, _, _ in early = (a, b) }
        s1.submit(); wait(8) { early != nil }
        check("and nothing is to be started", early?.1 == base + "/quiet" && early?.0.isEmpty == true, early?.1 ?? "nothing")
        s1 = sheet(String(repeating: "Harbor lights ", count: 7)); s1.layoutSubtreeIfNeeded()
        check("a very long name: its path stays on the sheet", s1.canSubmit && s1.line.widest <= s1.line.bounds.width + 1 && s1.line.widest > 300, [s1.line.widest, s1.line.bounds.width])
        s1 = sheet("a/b"); press(s1.create)
        check("a bad name, pressed: the line says why", line(s1).contains("can’t contain") && w.firstResponder === s1.name, line(s1))
        s1 = sheet("Tide pool")
        check("a name is enough", s1.canSubmit && s1.target == .create(base + "/Tide-pool"), s1.target)
        s1 = sheet("taken")
        check("a taken one opens what is there", s1.canSubmit && s1.target == .existing(base + "/taken"))
        check("and offers a free one", all(s1).compactMap { $0 as? MLink }.contains { $0.text == "Use taken-3 instead" }, all(s1).compactMap { ($0 as? MLink)?.text })
        s1 = sheet("a/b"); check("a bad name says why", !s1.canSubmit)
        s1 = sheet("made")
        var went: (PageStart, String, String)?
        s1.onStart = { went = ($0, $1, $2); _ = ($3, $4) }
        s1.box.words = "Begin"
        s1.submit(); wait(8) { went != nil }
        check("it is made, with a repository, and starts there", went?.1 == base + "/made" && went?.0.words == "Begin" && fm.fileExists(atPath: base + "/made/.git"), went?.1 ?? "nothing")
        func mode(_ p: String) -> Int { (try? fm.attributesOfItem(atPath: p)[.posixPermissions] as? Int) ?? -1 }
        check("as open as what a terminal makes, folder and repository", mode(base + "/made") == 0o777 & ~Int(FileMask.own) && mode(base + "/made/.git/HEAD") == 0o666 & ~Int(FileMask.own), [mode(base + "/made"), mode(base + "/made/.git/HEAD")])
        check("a repository's address", ["example/harbor", "https://github.com/example/Harbor.git", "git@github.com:example/harbor.git"].map { NewProjectPage.repository($0)?.address } == ["https://github.com/example/harbor.git", "https://github.com/example/Harbor.git", "git@github.com:example/harbor.git"])
        check("nothing else is given to git", ["ext::sh -c id", "--upload-pack=x/y", "https://evil.example/a/b", "file:///etc/x", "example/harbor; rm"].allSatisfy { NewProjectPage.repository($0) == nil })
        try? fm.removeItem(atPath: base)

        for k in Set(UserDefaults.standard.dictionaryRepresentation().keys).subtracting(before) where !k.hasPrefix("NS") && !k.hasPrefix("Apple") { UserDefaults.standard.removeObject(forKey: k) }
        print(failed == 0 ? "pages: all \(n) checks passed" : "pages: \(failed) of \(n) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
#endif
