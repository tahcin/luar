// Compiled out of the shipped build, like the old catalogue (ComponentsCatalogue.swift).
#if MOCHI_LEAN
import Foundation
@MainActor enum PartsSheet {
    static func run(to path: String, _ args: [String]) { print("The parts page is in dev builds only."); exit(2) }
}
#else
import AppKit

/// Every part of the new look in every state, on one page laid out like docs/redesign/prototype/parts.html at 824 wide,
/// so that the two can be put side by side.
///
///     MOCHI_LOOK=akari .build/debug/Luar --component-png parts <file.png> [--light] [--scale 1|2]
///         --contrast     as with Increase Contrast on
///         --list <file>  where everything is (JSON), to compare with the prototype by measure
///         --layers       as the window server composes it on screen (this Mac's scale; dev builds)
///         --missing      icons that still have no drawing
///
///     … --component-png parts <folder> --check    moves, layers and cost, in a window nobody sees (either look)
@MainActor enum PartsSheet {
    static func run(to path: String, _ args: [String]) {
        #if DEBUG
        if args.contains("--check") { PartsChecks.run(path); return }
        #endif
        guard Look.akari else { print("The parts page shows the new look: run it with MOCHI_LOOK=akari."); exit(2) }
        func value(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let dark = !args.contains("--light"), scale = CGFloat(Double(value("--scale") ?? "2") ?? 2)
        if args.contains("--contrast") { HighContrast.forced = true }
        #if DEBUG
        if args.contains("--layers") { MOverlayPaint.forceDraw = false }
        #endif
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let page = Page(dark: dark)
        let window = Window(contentRect: NSRect(x: -6000, y: -9000, width: Page.width, height: 1000), styleMask: [.borderless], backing: .buffered, defer: false)
        window.scale = scale
        window.appearance = app.appearance
        window.backgroundColor = DT.sheet
        window.contentView = page
        page.build()
        page.frame.size.height = page.height
        window.setContentSize(page.frame.size)
        window.orderFrontRegardless()
        window.makeFirstResponder(nil)
        page.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        page.layoutSubtreeIfNeeded()
        let s = page.bounds.size
        #if DEBUG
        // What the window server shows instead of what draw(_:) draws: the shadows, slips, rings and washes are layers there.
        if args.contains("--layers") {
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { print("no capture"); exit(1) }
            let shot = unsafeBitCast(f, to: Capture.self)(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue()     // this window, without its frame
            guard let shot, let d = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]) else { print("no picture"); exit(1) }
            try? d.write(to: URL(fileURLWithPath: path))
            print("\(path) \(shot.width) x \(shot.height)")
            exit(0)
        }
        #endif
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(s.width * scale), pixelsHigh: Int(s.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB) else { exit(1) }
        rep.size = s
        page.cacheDisplay(in: page.bounds, to: rep)
        guard (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil else { exit(1) }
        print("\(path) \(rep.pixelsWide) x \(rep.pixelsHigh)")
        if let list = value("--list"), let d = try? JSONSerialization.data(withJSONObject: page.places, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: URL(fileURLWithPath: list)) }
        if args.contains("--missing") { print("no drawing for: \(MIcon.missing.sorted().joined(separator: ", "))") }
        exit(0)
    }

    /// Off every screen, at the scale the picture is taken at.
    private final class Window: NSWindow {
        var scale: CGFloat = 2
        override var backingScaleFactor: CGFloat { scale }
        override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
    }

    // MARK: The page

    /// The prototype's little layout: a name of 112, then parts that wrap, 16 apart, standing on one line.
    final class Page: NSView {
        static let width: CGFloat = 824
        private static let left: CGFloat = 32, room: CGFloat = 568, column: CGFloat = 160
        let dark: Bool
        private(set) var height: CGFloat = 0
        private(set) var places: [[String: Any]] = []
        init(dark: Bool) { self.dark = dark; super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 1000)) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) { DT.sheet.setFill(); bounds.fill() }

        struct Part {
            var view: NSView?, name: String?, width: CGFloat?, height: CGFloat? = nil, breaks = false
        }
        /// A part with its state written under it. `wide`: 264, as rows and fields are.
        func part(_ name: String, _ v: NSView, wide: Bool = false) -> Part { Part(view: v, name: name, width: wide ? 264 : nil) }
        func bare(_ v: NSView, width: CGFloat? = nil, height: CGFloat? = nil) -> Part { Part(view: v, name: nil, width: width, height: height) }

        private func size(_ p: Part) -> NSSize {
            guard let v = p.view else { return .zero }
            var w = p.width ?? v.intrinsicContentSize.width
            if w == NSView.noIntrinsicMetric { w = 189 }                     // a browser's text field
            if v.frame.width != w { v.frame.size.width = w; v.layoutSubtreeIfNeeded() }
            return NSSize(width: w, height: p.height ?? v.intrinsicContentSize.height)
        }

        func section(_ title: String, _ parts: [Part]) {
            let label = MWords(title, font: DT.font(.body, .semibold), maxWidth: 112)
            label.frame = NSRect(origin: NSPoint(x: Self.left, y: height), size: label.intrinsicContentSize)
            addSubview(label)
            var y = height, line: [(Part, NSSize, NSSize)] = [], x: CGFloat = 0
            func flush() {
                guard !line.isEmpty else { return }
                let h = line.map(\.2.height).max() ?? 0
                var at = Self.column
                for (p, s, whole) in line {
                    if let v = p.view {
                        v.frame = NSRect(x: at, y: y + h - whole.height, width: s.width, height: s.height)
                        addSubview(v)
                        places.append(["section": title, "name": p.name ?? "", "x": v.frame.minX, "y": v.frame.minY, "w": s.width, "h": s.height])
                        if let n = p.name, !n.isEmpty {
                            let t = MWords(n, font: DT.font(.footnote), color: DT.ink3)
                            t.frame = NSRect(origin: NSPoint(x: at, y: v.frame.maxY + 6), size: t.intrinsicContentSize)
                            addSubview(t)
                        }
                    }
                    at += whole.width + 16
                }
                y += h + 16
                line = []; x = 0
            }
            for p in parts {
                if p.breaks { flush(); y += 16; continue }
                let s = size(p)
                var whole = s
                if let n = p.name {
                    whole.height += 6 + (n.isEmpty ? 0 : 16)
                    whole.width = max(s.width, n.isEmpty ? 0 : MType.line(n, DT.font(.footnote)).width)
                }
                if x > 0, x + whole.width > Self.room { flush() }
                line.append((p, s, whole))
                x += whole.width + 16
            }
            flush()
            height = max(y - 16, label.frame.maxY) + 24
        }

        // MARK: Everything on it

        private func states<V: MInteractiveView>(_ make: () -> V) -> [Part] {
            let n = make(), h = make(), p = make(), f = make(), d = make()
            h.isHovered = true; p.isPressed = true; f.forceFocusRing = true; d.isEnabled = false
            return [part("rest", n), part("hover", h), part("press", p), part("focus", f), part("disabled", d)]
        }
        private func row(_ style: MRow.Style) -> MRow {
            let r = MRow("Queue uploads while offline", subtitle: style == .double ? "Writing the retry timing" : nil, detail: "2m",
                         leading: style == .double ? .status(.working) : .view(LanternView(.seen, size: DT.Size.lantern))) {}
            r.style = style
            return r
        }
        private func rows(_ style: MRow.Style) -> [Part] {
            let selected = row(style)
            selected.isSelected = true
            return states { row(style) }.map { Part(view: $0.view, name: $0.name, width: 264) } + [part("selected", selected, wide: true)]
        }
        private func ring(_ used: CGFloat, _ how: AccountStanding = .fine, _ crest: String = "whirl", _ size: CGFloat = 20) -> AccountRing {
            AccountRing(crest, name: "Work", used: used, standing: how, size: size)
        }
        private func pick(_ title: String, _ lead: NSView? = nil) -> MButton {
            let b = MButton(title, style: .pick) {}
            b.trailingSymbol = "chevron-down"
            b.lead = lead
            return b
        }

        func build() {
            let title = MWords("Parts, \(dark ? "dark" : "light")", font: DT.pageTitle())
            title.frame = NSRect(origin: NSPoint(x: Self.left, y: 32), size: title.intrinsicContentSize)
            addSubview(title)
            height = 32 + 34 + 24

            section("Button, primary", states { MButton("Start", style: .primary) {} })
            section("Button, quiet", states { MButton("Review") {} })
            section("Button, plain", states { MButton("Show all", style: .ghost) {} })
            let small = MButton("Open") {}
            small.inRow = true
            section("Button, special", [part("inside a row", small), part("destroys, only where it asks", MButton("Stop and close", style: .ask) {})])

            let on = MIconButton("panel", label: "") {}, off = MIconButton("arrow-up", label: "", size: .send) {}
            on.isSelected = true; off.isEnabled = false
            section("Icon button", states { MIconButton("split", label: "") {} } + [part("on", on), part("in a row", MIconButton("close", label: "", size: .row) {}),
                                                                                       part("send", MIconButton("arrow-up", label: "", size: .send) {}), part("nothing to send", off)])
            let hover = MSearchField(placeholder: "Find a file"), focus = MSearchField(placeholder: "", text: "queue"), no = MSearchField(placeholder: "Find a file")
            hover.isHovered = true; focus.forceFocusRing = true; no.isEnabled = false; focus.hidesClear = true
            section("Field", [part("empty", MSearchField(placeholder: "Find a file")), part("hover", hover), part("focus", focus), part("disabled", no)])
            section("Big title field", [part("", MTitleField("", text: "Lanterns"), wide: true), part("empty", MTitleField("Name this project"), wide: true)])
            let area = MWritingArea("", text: "Queue uploads while offline")
            area.forceFocusRing = true
            section("Several lines", [part("empty", MWritingArea("Say what changed"), wide: true), part("focus", area, wide: true)])

            let box = MPromptBox()
            box.choices = [pick("Harbor", MProjectMark("p-map", size: .line)), pick("Work", ring(0.38))]
            section("Prompt box", [Part(view: box, name: "", width: 254)])
            let issue = MPromptBox(bare: true)
            issue.issue = (212, "Berth calendar shows the wrong day")
            section("Prompt box, with an issue", [bare(issue, width: 264)])
            section("Choice", states { pick("Harbor") })
            section("Row, one line", rows(.single))
            section("Row, two lines", rows(.double))
            section("Row on a page", [part("36 high", row(.tall), wide: true)])
            section("Row on the desk", [bare(DeskSample([row(.double), row(.double), row(.double)]), width: 288, height: 168)])
            section("Akari’s own voice", [part("how things stand, never a name", MWords.voice("Claude is working 2m 14s"))])
            let label = MSectionHeader("Running now")
            label.count = 2
            section("Section label", [Part(view: Shift(label, by: -8, size: NSSize(width: 110, height: DT.Size.sectionHeader)), name: "", width: nil)])
            let account = MPropertyRow("Account", value: "Work", note: "Lasts", lead: ring(0.38)) {}
            account.isHovered = true
            section("Property row", [part("rest", MPropertyRow("Branch", value: "feat/queue"), wide: true), part("hover, if it does something", account, wide: true)])

            let words = MTabBar([.init("o", "Overview"), .init("c", "Changes"), .init("f", "Files"), .init("t", "Tasks")])
            words.setCount(6, for: "c")
            words.tab("f")?.isHovered = true
            words.tab("t")?.forceFocusRing = true
            let folded = MTabBar([.init("p", "Projects", icon: "folder"), .init("i", "Inbox", icon: "inbox"), .init("s", "Search", icon: "search")], folds: true)
            folded.setCount(2, wants: true, for: "i")
            section("Tabs", [part("words", words), part("folded", folded)])

            func lantern(_ s: LanternState, _ z: CGFloat = DT.Size.lantern) -> NSView { LanternView(s, size: z) }
            section("State mark", [part("working", lantern(.working)), part("needs", lantern(.needs)), part("done", lantern(.done)), part("bad", lantern(.stopped)),
                                   part("failed", MSign(.failed)), part("up", MSign(.up)), part("idle", lantern(.idle)), part("paused", lantern(.resting)),
                                   part("shell", MSign(.shell)), part("done, seen", lantern(.seen))])
            section("In a session’s header", [LanternState.working, .needs, .done, .stopped, .idle, .resting].map { part("30, hung", LanternView($0, size: 30, hung: true)) })
            let every: [LanternState] = [.idle, .working, .needs, .stopped, .done, .resting]
            section("Four drawings of one", [12, 18, 30, 72].flatMap { z in every.map { s in bare(z == 12 ? LanternView(s, small: true) : lantern(s, z)) } + [Part(breaks: true)] })
            section("Without colour", LanternState.allCases.map { part($0.words, LanternView($0, size: 18, plain: true)) })
            section("Pill", [MPill(.working), MPill(.waiting), MPill(.done), StoppedPill.make(), MPill(.idle), StoppedPill.resting()].map { part("", $0) })

            let hot = MLink("localhost:5173") {}
            hot.isHovered = true
            section("Tag, count, key", [part("tag", MTag("Harbor")), part("count", MCounter(12)), part("wants you", MCounter(2, tone: .attention)), part("changes", MChangeCount(added: 48, removed: 6)),
                                        part("key", MKeyCap("⌘K")), part("link", MLink("localhost:5173") {}), part("link, hover", hot)])
            section("Account", [part("fine", ring(0.38, .fine, "whirl", 40)), part("runs out early: a notch", ring(0.77, .early, "ginkgo", 40)), part("at its limit", ring(1, .out, "moon", 40)),
                                part("logged out", ring(1, .loggedOut, "plum", 40))] + [48, 32, 28, 20].map { part("\(Int($0))", ring(0.38, .fine, "whirl", $0)) }
                                + [part("below 20: ring only", ring(0.38, .fine, "whirl", 16))])
            section("The ten crests", Crest.names.map { part(Crest.word($0), CrestView($0, size: 56)) })
            section("In a ring of 20", Crest.names.map { bare(ring(0.38, .fine, $0)) } + [Part(breaks: true)] + Crest.names.map { bare(CrestView($0, size: 16)) })
            section("Printed, on a pass", [part("264 on the open pass", CrestView("ginkgo", size: 160, printed: true))])
            section("Stamp", [part("default", Middle(StampView(.startsHere), NSSize(width: 126, height: 52))), part("on a slip", StampView(.slip("Default", wants: false))), part("logged out", Middle(StampView(.loggedOut), NSSize(width: 186, height: 54)))])
            section("Ticked bar", [part("", MTickedBar(0.38), wide: true), part("runs out early", MTickedBar(0.77, wants: true), wide: true)])
            section("Project drawing", [part("line", MProjectMark("p-map", size: .line)), part("list", MProjectMark("p-map")), part("beside two lines", MProjectMark("p-map", size: .tile))])
            func lamp(_ d: String, _ s: ProjectLanternState) -> NSView { let v = ProjectLantern(d, name: "", state: s, size: 132); return Middle(v, NSSize(width: 132, height: 122), inner: NSSize(width: 132, height: 132 * 0.925)) }
            section("A project’s lantern", [part("something wants you", lamp("p-map", .glowing)), part("a session works", lamp("p-book", .working)), part("nothing works here", lamp("p-boat", .plain))])

            section("Behind Home", [bare(HillsSample(), width: 560, height: 350), dark ? part("at the end of the greeting, dark only", MoonView()) : bare(MWords("at the end of the greeting, dark only", font: DT.font(.footnote), color: DT.ink3))])

            let menu = MMenu([.header("Sort projects"), .row(MMenuRow("Most recent", symbol: "clock", checked: true) {}), .row(MMenuRow("My own order", symbol: "pin") {}), .separator,
                              .row(MMenuRow("Close session", symbol: "close", shortcut: "⌘W") {}), .row(MMenuRow("Not now", enabled: false) {})], width: 200)
            if case .row(let r) = menu.items[1] { r.isHovered = true }
            section("Menu", [bare(OnPaper(menu, inset: DT.Space.s4, radius: DT.Radius.card))])
            section("Tooltip", [bare(MTip.still("Split (⌘\\)"))])
            section("Question", [bare(OnPaper(QuestionSample(), inset: 0, radius: DT.Radius.card))])

            let undo = MButton("Undo", symbol: "undo") {}
            section("Toast", [
                bare(OnPaper(ToastSample(MProjectMark("p-map", size: .tile), below: LanternView(.needs, size: DT.Size.lantern), "Harbor needs you", code: "npm run test:e2e", button: MButton("Allow once", style: .primary) {}), inset: 0, radius: DT.Radius.card)),
                bare(OnPaper(ToastSample(ArtIcon("close", tint: DT.ink), below: nil, "Session closed", detail: "Export statements as CSV", button: undo), inset: 0, radius: DT.Radius.card))])

            func toggle(_ on: Bool) -> MToggle { MToggle(isOn: on, label: "") }
            let th = toggle(true), tp = toggle(true), tf = toggle(true), td = toggle(true)
            th.isHovered = true; tp.isPressed = true; tf.forceFocusRing = true; td.isEnabled = false
            section("Toggle", [part("off", toggle(false)), part("on", toggle(true)), part("hover", th), part("press", tp), part("focus", tf), part("disabled", td)])
            let seg = MSegmented(["System", "Light", "Dark", "None"])
            seg.disabled = [3]
            seg.segment(1).isHovered = true
            section("Segmented choice", [bare(seg)])
            let ch = MCheckbox(label: "")
            ch.isHovered = true
            section("Checkbox", [part("", MCheckbox(label: "")), part("hover", ch), part("on", MCheckbox(isChecked: true, label: ""))])
            section("Code block", [part("", MCodeBlock([("$ npm test", .plain), ("await send(upload)", .removed), ("await this.store.put(upload)", .added)]))])
            let empty = MEmptyState(art: .scene("clean-sheet"), title: "Nothing changed yet", message: "When Claude edits a file, you can read it here line by line.", button: MButton("Open files") {})
            section("Empty state", [bare(empty, width: 332, height: 373)])
            section("Sheet", [bare(OnPaper(NSView(), inset: 0, radius: DT.Radius.sheet, size: NSSize(width: 240, height: 80)))])

            // parts of the app that the prototype has on its screens, not on this page
            let views = MSegmented([.init("Projects", icon: "folder"), .init("Inbox", icon: "inbox", tip: "Inbox: needs you, working, done")])
            views.setCount(2, wants: true, at: 1)
            let many = MSegmented([.init("Projects", icon: "folder"), .init("Inbox", icon: "inbox")], selected: 1)
            many.setCount(12, wants: true, at: 1)
            section("Icon switch, on the desk", [bare(OnDesk(views)), bare(OnDesk(many))])
            func header(_ s: MStatus, _ quiet: Bool) -> MPaneHeader { let h = MPaneHeader("Queue uploads while offline", subtitle: "Harbor", status: s); h.isInactive = quiet; return h }
            section("Pane header", [part("the one you are in", header(.working, false), wide: true), part("another one", header(.working, true), wide: true), part("another one that waits", header(.waiting, true), wide: true)])
            let long = MRow("Move every upload to the new queue and keep the order", subtitle: "Reading src/uploads/queue/retry-policy.ts", detail: "2m", leading: .status(.working)) {}
            long.style = .double
            section("A name too long", [part("fades over 12", long, wide: true)])
            section("Serif", [part("display, 34", MWords("Good evening", font: DT.display())), part("verdict, 28", MWords("Everything will last", font: DT.verdict())),
                              part("numbers, 28", MWords("1,204", font: DT.number())), part("", MWords("7,968", font: DT.number()))])
            height += 8
        }
    }

    // MARK: Samples: things built from the parts, as a screen would

    private final class OnDesk: MDesk {
        let inner: NSView
        init(_ v: NSView) { inner = v; super.init(frame: .zero); addSubview(v) }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize { let s = inner.intrinsicContentSize; return NSSize(width: s.width + 24, height: s.height + 24) }
        override func layout() { super.layout(); inner.frame = NSRect(origin: NSPoint(x: 12, y: 12), size: inner.intrinsicContentSize) }
        override func draw(_ dirtyRect: NSRect) { MDraw.shape(bounds, radius: DT.Radius.control, fill: DT.desk) }
    }
    /// The sidebar's ground with rows on it: at rest, under the pointer, selected.
    private final class DeskSample: MDesk {
        let rows: [MRow]
        init(_ rows: [MRow]) {
            self.rows = rows
            super.init(frame: .zero)
            rows.forEach(addSubview)
            rows[1].isHovered = true
            rows[2].isSelected = true
        }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ dirtyRect: NSRect) { MDraw.shape(bounds, radius: DT.Radius.control, fill: DT.desk) }
        override func layout() { super.layout(); for (i, r) in rows.enumerated() { r.frame = NSRect(x: 12, y: 12 + CGFloat(i) * 48, width: bounds.width - 24, height: 48) } }
    }
    /// Home's hills as they are painted, without the fade that lets them out of the page.
    private final class HillsSample: NSView {
        private lazy var picture = Hills.image(dark: effectiveAppearance.isDarkArt)
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            guard let picture else { return }
            MDraw.rounded(bounds, DT.Radius.card).addClip()
            let k = max(bounds.width / Hills.size.width, bounds.height / Hills.size.height), z = NSSize(width: Hills.size.width * k, height: Hills.size.height * k)
            NSImage(cgImage: picture, size: z).draw(in: NSRect(x: (bounds.width - z.width) / 2, y: (bounds.height - z.height) / 2, width: z.width, height: z.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
    /// A part whose own padding the prototype doesn't have.
    private final class Shift: NSView {
        let inner: NSView, by: CGFloat, whole: NSSize
        init(_ v: NSView, by: CGFloat, size: NSSize) { inner = v; self.by = by; whole = size; super.init(frame: .zero); addSubview(v) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { whole }
        override func layout() { super.layout(); inner.frame = NSRect(x: by, y: 0, width: bounds.width - by + 40, height: bounds.height) }
    }
    /// A part that takes more room than the prototype's page gives it: a stamp as it lies on its pass, turned.
    private final class Middle: NSView {
        let inner: NSView, whole: NSSize, own: NSSize
        init(_ v: NSView, _ s: NSSize, inner z: NSSize? = nil) { inner = v; whole = s; own = z ?? v.intrinsicContentSize; super.init(frame: .zero); addSubview(v) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { whole }
        override func layout() { super.layout(); inner.frame = NSRect(x: (bounds.width - own.width) / 2, y: (bounds.height - own.height) / 2, width: own.width, height: own.height) }
    }
    /// Something on floating paper.
    private final class OnPaper: MPaper {
        let content: NSView, inset: CGFloat, whole: NSSize?
        init(_ v: NSView, inset: CGFloat, radius: CGFloat, size: NSSize? = nil) {
            content = v; self.inset = inset; whole = size
            super.init(lift: .floating, radius: radius)
            addSubview(v)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize { let s = content.intrinsicContentSize; return whole ?? NSSize(width: s.width + inset * 2, height: s.height + inset * 2) }
        override func layout() { super.layout(); if bounds.width > inset * 2, bounds.height > inset * 2 { content.frame = bounds.insetBy(dx: inset, dy: inset) } }
    }
    private enum StoppedPill {
        @MainActor static func make() -> NSView { PillSample(.stopped, "Stopped", wants: true) }
        @MainActor static func resting() -> NSView { PillSample(.resting, "Out of usage", wants: false) }
    }
    /// Two states of a session that today's `MStatus` doesn't have.
    private final class PillSample: NSView {
        let state: LanternState, text: String, wants: Bool
        init(_ s: LanternState, _ t: String, wants: Bool) { state = s; text = t; self.wants = wants; super.init(frame: .zero) }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: 6 + 12 + 4 + ceil(MType.line(text, MChip.font).width) + 8, height: DT.Size.chip) }
        override func draw(_ dirtyRect: NSRect) {
            MChip.drawPill(bounds, tone: wants ? .danger : .neutral)
            MMark.paint(.lantern(state), in: NSRect(x: 6, y: 0, width: 12, height: bounds.height), size: 12, quiet: true)
            MDraw.words(text, in: NSRect(x: 22, y: 0, width: bounds.width - 22, height: bounds.height), font: MChip.font, color: wants ? DT.needs : DT.ink2)
        }
    }
    private final class QuestionSample: NSView {
        init() {
            super.init(frame: .zero)
            let t = MWords("Claude is still working", font: DT.font(.headline, .semibold)), p = MWords("Closing stops this turn. Files already changed stay as they are.", font: DT.font(.body), color: DT.ink2, maxWidth: 240)
            let box = MCheckbox(label: "Don’t ask again"), l = MWords("Don’t ask again", font: DT.font(.body), color: DT.ink2)
            let go = MButton("Keep going") {}, stop = MButton("Stop and close", style: .ask) {}
            var y: CGFloat = 16
            func put(_ v: NSView, _ x: CGFloat, _ y: CGFloat) { v.frame = NSRect(origin: NSPoint(x: x, y: y), size: v.intrinsicContentSize); addSubview(v) }
            put(t, 16, y); y += 20 + 4
            put(p, 16, y); y += p.intrinsicContentSize.height + 16
            put(box, 16, y + 1); put(l, 40, y); y += 18 + 16
            put(stop, 256 - stop.intrinsicContentSize.width, y); put(go, stop.frame.minX - 8 - go.intrinsicContentSize.width, y)
            whole = NSSize(width: 272, height: y + 28 + 16)
        }
        private var whole = NSSize.zero
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var intrinsicContentSize: NSSize { whole }
    }
    private final class ToastSample: NSView {
        let lead: NSView, below: NSView?, title: MWords, detail: MWords, button: MButton
        init(_ lead: NSView, below: NSView?, _ title: String, detail: String? = nil, code: String? = nil, button: MButton) {
            self.lead = lead; self.below = below; self.button = button
            self.title = MWords(title, font: DT.font(.body, .semibold))
            self.detail = code.map { MWords($0, font: DT.font(.mono), line: 18) } ?? MWords(detail ?? "", font: DT.font(.footnote), color: DT.ink3)
            super.init(frame: .zero)
            for v in [lead, below, self.title, self.detail, button].compactMap({ $0 }) { addSubview(v) }
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        private var leadHeight: CGFloat { 32 + (below == nil ? 0 : 18) }
        override var intrinsicContentSize: NSSize { NSSize(width: 340, height: max(60, max(leadHeight, 18 + detail.intrinsicContentSize.height) + 24)) }
        override func layout() {
            super.layout()
            let b = button.intrinsicContentSize, mid = bounds.height / 2, words = 18 + detail.intrinsicContentSize.height, z = lead.intrinsicContentSize
            lead.frame = NSRect(x: 12 + (32 - z.width) / 2, y: mid - leadHeight / 2 + (32 - z.height) / 2, width: z.width, height: z.height)
            below?.frame = NSRect(x: 12 + 7, y: mid - leadHeight / 2 + 32, width: 18, height: 18)
            button.frame = NSRect(x: bounds.width - 12 - b.width, y: (mid - b.height / 2).rounded(), width: b.width, height: b.height)
            title.frame = NSRect(x: 56, y: mid - words / 2, width: button.frame.minX - 12 - 56, height: 18)
            detail.frame = NSRect(x: 56, y: title.frame.maxY, width: title.frame.width, height: detail.intrinsicContentSize.height)
        }
    }
}
#endif
