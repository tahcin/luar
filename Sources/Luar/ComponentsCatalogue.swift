// Compiled out of the shipped build (LUAR_LEAN, set by the release build; V15 footprint); dev and bench builds
// keep it.
#if LUAR_LEAN
import Foundation

enum DesignCatalogue {
    static func run(_ args: [String]) -> Bool {
        guard args.contains("--design-catalogue") else { return false }
        print("--design-catalogue isn't in this build (LUAR_LEAN): run it from a dev build")
        exit(2)
    }
}
#else
import AppKit

/// Every component in every state, light or dark, to one PNG (docs/screens/v0-catalogue-*.png). The design
/// review's reference sheet: one shape per role should be obvious at a glance.
///
///     Luar --design-catalogue <path> [--light]
@MainActor
enum DesignCatalogue {
    static func run(_ args: [String]) -> Bool {
        guard let i = args.firstIndex(of: "--design-catalogue"), i + 1 < args.count else { return false }
        let path = args[i + 1]
        MainActor.assumeIsolated {
            let ok = renderCatalogue(to: path, dark: !args.contains("--light"))
            exit(ok ? 0 : 1)
        }
        return true
    }

    static let width: CGFloat = 1560
    static let height: CGFloat = 1320

    @discardableResult
    static func renderCatalogue(to path: String, dark: Bool) -> Bool {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let root = CatalogueView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: width, height: height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = app.appearance
        window.backgroundColor = DT.bg
        window.contentView = root
        root.build()
        window.orderFrontRegardless()
        // No field may look focused unless its state says so.
        window.makeFirstResponder(nil)
        root.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        root.layoutSubtreeIfNeeded()
        root.display()
        guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return false }
        root.cacheDisplay(in: root.bounds, to: rep)
        return (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
    }
}

/// Lays components out by hand in columns of labelled sections.
@MainActor
private final class CatalogueView: NSView {
    override var isFlipped: Bool { true }

    private var x: CGFloat = 32
    private var y: CGFloat = 32
    private let colWidth: CGFloat = 470
    private let gutter: CGFloat = 32
    private var labels: [(String, NSRect, Bool)] = []

    private static let demoAccounts: [(String, NSColor)] = [("nora", NSColor(hex: 0xD97757)), ("claude", NSColor(hex: 0x6A9BCC)), ("work", NSColor(hex: 0x8DBF78))]

    override func draw(_ dirtyRect: NSRect) {
        DT.bg.setFill()
        bounds.fill()
        for (text, rect, isSection) in labels {
            MDraw.text(text, in: rect, font: isSection ? DT.font(.footnote, .semibold) : DT.font(.caption), color: isSection ? DT.text : DT.muted)
        }
    }

    // MARK: Layout helpers

    private func column(_ i: Int) { x = 32 + CGFloat(i) * (colWidth + gutter); y = 32 }

    private func section(_ title: String) {
        if y > 40 { y += DT.Space.s16 }
        labels.append((title, NSRect(x: x, y: y, width: colWidth, height: 16), true))
        y += 16 + DT.Space.s8
    }

    private func caption(_ text: String, at p: NSPoint, width: CGFloat = 80) {
        labels.append((text, NSRect(x: p.x, y: p.y, width: width, height: 14), false))
    }

    @discardableResult
    private func place(_ v: NSView, at p: NSPoint, size: NSSize? = nil) -> NSView {
        let s = size ?? v.fittingSize.nonZero(or: v.intrinsicContentSize)
        v.frame = NSRect(origin: p, size: s)
        addSubview(v)
        return v
    }

    /// A row of views with state captions above them.
    private func stateRow(_ items: [(String, NSView)], spacing: CGFloat = DT.Space.s12, height: CGFloat? = nil) {
        var cx = x
        var h: CGFloat = 0
        for (cap, v) in items {
            let s = v.intrinsicContentSize
            let w = max(s.width, 0)
            let cw = MDraw.size(cap, DT.font(.caption)).width
            // A state that would run past the column wraps to a second line instead of into the next column.
            if cx > x, cx + max(w, cw) > x + colWidth {
                y += 16 + h + DT.Space.s12
                cx = x
                h = 0
            }
            caption(cap, at: NSPoint(x: cx, y: y), width: max(w, cw))
            place(v, at: NSPoint(x: cx, y: y + 16), size: NSSize(width: w, height: s.height))
            cx += max(w, cw) + spacing
            h = max(h, s.height)
        }
        y += 16 + (height ?? h) + DT.Space.s12
    }

    private func states<T: MInteractiveView>(_ make: () -> T) -> [(String, NSView)] {
        let n = make()
        let h = make(); h.isHovered = true
        let p = make(); p.isPressed = true
        let f = make(); f.forceFocusRing = true
        let d = make(); d.isEnabled = false
        return [("Normal", n), ("Hover", h), ("Pressed", p), ("Focus", f), ("Disabled", d)]
    }

    private func demoAccount(_ i: Int) -> (String, NSColor) { Self.demoAccounts[i % Self.demoAccounts.count] }

    // MARK: Build

    func build() {
        column(0)
        section("Button: primary, secondary, ghost, danger (28 pt, 8 pt corners)")
        for (name, style) in [("primary", MButton.Style.primary), ("secondary", .secondary), ("ghost", .ghost), ("danger", .danger)] {
            let t = name == "danger" ? "Remove" : name == "primary" ? "Start" : name.capitalized
            stateRow(states { MButton(t, style: style) })
        }
        stateRow([("Symbol", MButton("New session", style: .primary, symbol: "plus")),
                  ("Shortcut", MButton("Start in claudes", style: .primary, shortcut: "↵")),
                  ("Selected ghost", { let b = MButton("Activity", style: .ghost, symbol: "calendar"); b.isSelected = true; return b }())])
        // The filter control the Files page uses: a 28 pt toggle button with a dot and a counter, beside a field.
        let filter = { (sel: Bool, hov: Bool) -> MToggleButton in
            let c = MToggleButton("Touched by Claude", dot: DT.accent) {}
            c.count = 3; c.isSelected = sel; c.isHovered = hov; return c
        }
        stateRow([("Filter toggle", filter(false, false)), ("Hover", filter(false, true)), ("Selected", filter(true, false))], spacing: DT.Space.s8)

        section("Icon button: toolbar 28 pt, row 24 pt (8 pt corners)")
        stateRow(states { MIconButton("sidebar.left", label: "Sidebar") } + [("Selected", { let b = MIconButton("sidebar.right", label: "Panel"); b.isSelected = true; return b }())])
        stateRow(states { MIconButton("plus", label: "New", size: .row) } + [("Badge", { let b = MIconButton("gauge.with.dots.needle.33percent", label: "Tasks"); b.badge = DT.ok; return b }())])

        section("Chip: full pill, 22 pt")
        let (n0, c0) = demoAccount(0)
        stateRow([("Status", MChip("Working", lead: .status(.working))),
                  ("Waiting", MChip("Waiting for you", lead: .status(.waiting))),
                  ("Account", AvatarChip(n0, c0)),
                  ("Symbol", MChip("main", lead: .symbol("arrow.triangle.branch")))], spacing: DT.Space.s8)
        stateRow([("Tag", MChip("Max 5x limits")),
                  ("Accent", MChip("Default", tone: .accent)),
                  ("Danger", MChip("Exited", tone: .danger)),
                  ("Outline", MChip("Team", tone: .outline))], spacing: DT.Space.s8)

        section("Counter (16 pt pill) and key cap (18 pt, 4 pt corners)")
        stateRow([("Neutral", MCounter(2)), ("Many", MCounter(128)), ("Attention", MCounter(3, tone: .attention)), ("Danger", MCounter(1, tone: .danger)),
                  ("⌘K", MKeyCap("⌘K")), ("esc", MKeyCap("esc")), ("↵", MKeyCap("↵")), ("⇧⌘D", MKeyCap("⇧⌘D"))], spacing: DT.Space.s12)

        section("Avatar: circle 16 / 20 / 28; usage ring (V2)")
        let (n1, c1) = demoAccount(1)
        stateRow([("16", MAvatar(initial: n0, color: c0, size: DT.Size.avatarSmall)),
                  ("20", MAvatar(initial: n1, color: c1, size: DT.Size.avatar)),
                  ("28", MAvatar(initial: n0, color: c0, size: DT.Size.avatarLarge)),
                  ("Ring 15%", MAvatar(initial: n0, color: c0, size: DT.Size.avatarLarge, ring: 0.15)),
                  ("Ring 62%", MAvatar(initial: n1, color: c1, size: DT.Size.avatarLarge, ring: 0.62)),
                  ("Ring 92%", MAvatar(initial: "w", color: NSColor(hex: 0x8DBF78), size: DT.Size.avatarLarge, ring: 0.92))], spacing: DT.Space.s16)

        section("Status dot (8 pt in the 16 pt slot)")
        stateRow([MStatus.working, .waiting, .idle, .shell, .exited, .done].map { ($0.label, MStatusDot($0) as NSView) }, spacing: DT.Space.s16)

        section("Progress bar (4 pt pill)")
        for (cap, v, tone) in [("Usage 15%", 0.15, MProgressBar.Tone.usage), ("Usage 62%", 0.62, .usage), ("Usage 92%", 0.92, .usage), ("Account colour", 0.4, .color(c1))] {
            caption(cap, at: NSPoint(x: x, y: y), width: 100)
            place(MProgressBar(v, tone: tone), at: NSPoint(x: x + 110, y: y + 5), size: NSSize(width: 240, height: DT.Size.progress))
            y += 20
        }

        section("Toggle, checkbox, segmented")
        stateRow([("Off", MToggle(isOn: false, label: "Off")), ("On", MToggle(isOn: true, label: "On")),
                  ("Focus", { let t = MToggle(isOn: true, label: "f"); t.forceFocusRing = true; return t }()),
                  ("Disabled", { let t = MToggle(isOn: false, label: "d"); t.isEnabled = false; return t }()),
                  ("Box", MCheckbox(isChecked: false, label: "a")), ("Checked", MCheckbox(isChecked: true, label: "b")),
                  ("Hover", { let c = MCheckbox(isChecked: false, label: "c"); c.isHovered = true; return c }())], spacing: DT.Space.s16)
        let seg = MSegmented(["Tokens", "Sessions", "Messages"], selected: 0)
        seg.segment(1).isHovered = true
        let seg2 = MSegmented(["System", "Light", "Dark"], selected: 2)
        seg2.segment(2).forceFocusRing = true
        stateRow([("Selected + hover", seg), ("Focus", seg2)], spacing: DT.Space.s16)

        // Column 2
        column(1)
        section("Text field and search field (28 pt, 8 pt corners)")
        let fields: [(String, MTextField)] = [
            ("Placeholder", MTextField(placeholder: "Account name")),
            ("Filled", MTextField(placeholder: "", text: "nora")),
            ("Focus", { let f = MTextField(placeholder: "", text: "claude-work"); f.forceFocusRing = true; return f }()),
            ("Disabled", { let f = MTextField(placeholder: "Read only"); f.isEnabled = false; return f }()),
            ("Search", MSearchField(placeholder: "Filter files")),
            ("Search, text", MSearchField(placeholder: "Filter files", text: "Sidebar")),
        ]
        for (cap, f) in fields {
            caption(cap, at: NSPoint(x: x, y: y + 7), width: 90)
            place(f, at: NSPoint(x: x + 100, y: y), size: NSSize(width: 260, height: DT.Size.control))
            y += DT.Size.control + DT.Space.s8
        }
        y += DT.Space.s4
        caption("Select", at: NSPoint(x: x, y: y + 7), width: 90)
        place(MSelect(["All accounts", "nora", "claude"]), at: NSPoint(x: x + 100, y: y), size: NSSize(width: 160, height: DT.Size.control))
        let hs = MSelect(["Last 12 months", "Last 30 days"]); hs.button_.isHovered = true
        place(hs, at: NSPoint(x: x + 272, y: y), size: NSSize(width: 160, height: DT.Size.control))
        y += DT.Size.control + DT.Space.s8

        section("Row: 32 pt, 16 pt slot, 8 pt wash (sidebar = panel = menu)")
        let list = MCard(fill: DT.sidebar, border: DT.line)
        place(list, at: NSPoint(x: x, y: y), size: NSSize(width: 300, height: 0))
        var ly: CGFloat = DT.Space.s8
        func addRow(_ r: NSView, height: CGFloat = DT.Size.row) {
            r.frame = NSRect(x: DT.Space.s8, y: ly, width: 300 - DT.Space.s16, height: height)
            list.addSubview(r)
            ly += height
        }
        let header = MSectionHeader("Projects", accessory: MIconButton("arrow.up.arrow.down", label: "Group", size: .row))
        addRow(header, height: DT.Size.sectionHeader)
        let proj = MRow("claudes", leading: .symbol("folder")) {}
        proj.titleWeight = .medium
        proj.accessories = [MIconButton("plus", label: "New session", size: .row), MIconButton("ellipsis", label: "More", size: .row)]
        proj.isHovered = true
        addRow(proj)
        let r1 = MRow("Luar terminal window", detail: "12m", leading: .status(.working)) {}
        r1.accessories = [AvatarChip.small(n1, c1)]
        r1.isSelected = true
        addRow(r1)
        let r2 = MRow("Garden opening video", detail: "2h", leading: .status(.waiting)) {}
        r2.accessories = [MCounter(1, tone: .attention)]
        addRow(r2)
        let r3 = MRow("zsh", subtitle: "~/Desktop/Projects", leading: .status(.shell)) {}
        r3.isPressed = true
        addRow(r3)
        let r4 = MRow("Explore · check slides", leading: .status(.done)) {}
        r4.indent = 1
        addRow(r4)
        addRow(MSectionHeader("Outside \(AppName.shown)"), height: DT.Size.sectionHeader)
        let r5 = MRow("personal-14", subtitle: "Claude app", leading: .status(.idle)) {}
        r5.isDimmed = true
        addRow(r5)
        let r6 = MRow("Keyboard focus", leading: .symbol("keyboard")) {}
        r6.forceFocusRing = true
        addRow(r6)
        let r7 = MRow("Disabled", leading: .symbol("nosign")) {}
        r7.isEnabled = false
        addRow(r7)
        list.frame.size.height = ly + DT.Space.s8
        // State key next to the list
        let keyX = x + 300 + DT.Space.s16
        for (i, t) in ["header + accessory", "hover (accessories show)", "selected", "attention counter", "pressed", "indent 1", "header", "dimmed (outside)", "focus ring", "disabled"].enumerated() {
            let rowY: CGFloat = [8, 36, 68, 100, 132, 164, 196, 224, 256, 288][i]
            caption(t, at: NSPoint(x: keyX, y: y + rowY + 9), width: 150)
        }
        y += list.frame.height + DT.Space.s12

        let dbl = MCard()
        place(dbl, at: NSPoint(x: x, y: y), size: NSSize(width: 300, height: MRow.doubleHeight + DT.Space.s16))
        let d = MRow("Fix wheel physics", subtitle: "roadside · nora · 2h ago", leading: .status(.idle)) {}
        d.style = .double
        d.accessories = [MButton("Resume", style: .secondary)]
        d.frame = NSRect(x: DT.Space.s8, y: DT.Space.s8, width: 300 - DT.Space.s16, height: MRow.doubleHeight)
        dbl.addSubview(d)
        caption(".double (record lists in cards only)", at: NSPoint(x: keyX, y: y + 24), width: 160)
        y += dbl.frame.height + DT.Space.s12

        section("Tab strip (side panel) and pane header (32 pt)")
        let strip = MTabStrip([.init(id: "details", title: "Details", symbol: "info.circle"), .init(id: "preview", title: "Preview", symbol: "eye"),
                               .init(id: "files", title: "Files", symbol: "folder"), .init(id: "diff", title: "Diff", symbol: "plus.forwardslash.minus"),
                               .init(id: "tasks", title: "Tasks", symbol: "gauge.with.dots.needle.33percent")],
                              selected: "files")
        strip.setBadge(DT.ok, for: "tasks")
        place(strip, at: NSPoint(x: x, y: y))
        y += DT.Size.paneHeader + DT.Space.s8
        let paneCard = MCard(fill: DT.termBg)
        place(paneCard, at: NSPoint(x: x, y: y), size: NSSize(width: colWidth - 20, height: DT.Size.paneHeader + 40))
        let ph = MPaneHeader("Luar terminal window", subtitle: "claudes", status: .working)
        ph.accessories = [AvatarChip(n1, c1), MIconButton("xmark", label: "Close pane", size: .row)]
        ph.frame = NSRect(x: 0, y: 0, width: colWidth - 20, height: DT.Size.paneHeader)
        paneCard.addSubview(ph)
        let mono = NSTextField(labelWithString: "❯ swift build")
        mono.font = DT.font(.mono)
        mono.textColor = DT.text
        mono.frame = NSRect(x: DT.Space.s16, y: DT.Size.paneHeader + DT.Space.s12, width: 200, height: 16)
        paneCard.addSubview(mono)
        y += paneCard.frame.height + DT.Space.s12

        section("Card (12 pt) with form rows, divider")
        let form = MCard()
        place(form, at: NSPoint(x: x, y: y), size: NSSize(width: colWidth - 20, height: 0))
        let theme = MFormRow(title: "Theme", detail: "System follows macOS.", control: MSegmented(["System", "Light", "Dark"]))
        let skip = MFormRow(title: "Skip permission prompts", detail: "Starts Claude with --dangerously-skip-permissions.", control: MToggle(isOn: true, label: "Skip"))
        let acct = MFormRow(title: "Default account", detail: nil, control: MSelect(["nora", "claude"]))
        let stack = NSStackView(views: [theme, MFormRow.separator(), skip, MFormRow.separator(), acct])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .width
        stack.translatesAutoresizingMaskIntoConstraints = false
        form.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: form.topAnchor), stack.leadingAnchor.constraint(equalTo: form.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: form.trailingAnchor), stack.widthAnchor.constraint(equalToConstant: colWidth - 20),
        ])
        form.layoutSubtreeIfNeeded()
        form.frame.size.height = stack.fittingSize.height
        y += form.frame.height + DT.Space.s12

        // Column 3
        column(2)
        section("Menu (pop-up, 4 pt padding: 8 pt rows in a 12 pt card)")
        let menu = MMenu([
            .header("nora · 15% of 5-hour"),
            .row(MMenuRow("New session", symbol: "plus", shortcut: "⌘N")),
            .row({ let r = MMenuRow("Open in Finder", symbol: "folder"); r.isHovered = true; return r }()),
            .row(MMenuRow("Resume a past session", symbol: "clock.arrow.circlepath", shortcut: "⌘R")),
            .separator,
            .row(MMenuRow("Group by project", checked: true)),
            .row(MMenuRow("Group by account")),
            .row(MMenuRow("Disabled action", symbol: "nosign", enabled: false)),
            .separator,
            .row(MMenuRow("Close session", symbol: "xmark", destructive: true)),
        ], width: 260)
        let menuSurface = MPopupSurface()
        let ms = menu.intrinsicContentSize
        let m = menuSurface.margin
        place(menuSurface, at: NSPoint(x: x - m, y: y - m), size: NSSize(width: ms.width + DT.Space.s8 + m * 2, height: ms.height + DT.Space.s8 + m * 2))
        menu.frame = NSRect(x: m + DT.Space.s4, y: m + DT.Space.s4, width: ms.width, height: ms.height)
        menuSurface.addSubview(menu)
        y += ms.height + DT.Space.s8 + DT.Space.s16

        section("Popover (pop-up, 12 pt padding)")
        let pop = MPopupSurface()
        place(pop, at: NSPoint(x: x - m, y: y - m), size: NSSize(width: 280 + m * 2, height: 92 + m * 2))
        let pw = 280 - DT.Space.s24
        let popRow = MRow("nora", detail: "62%", leading: .view(MAvatar(initial: n0, color: c0, size: DT.Size.avatarSmall)))
        popRow.frame = NSRect(x: m + DT.Space.s4, y: m + DT.Space.s4, width: 280 - DT.Space.s8, height: DT.Size.row)
        pop.addSubview(popRow)
        let bar = MProgressBar(0.62)
        bar.frame = NSRect(x: m + DT.Space.s12, y: m + DT.Space.s4 + DT.Size.row + DT.Space.s4, width: pw, height: DT.Size.progress)
        pop.addSubview(bar)
        let note = NSTextField(labelWithString: "5-hour limit · resets in 2h 10m")
        note.font = DT.font(.footnote)
        note.textColor = DT.muted
        note.frame = NSRect(x: m + DT.Space.s12, y: bar.frame.maxY + DT.Space.s8, width: pw, height: 16)
        pop.addSubview(note)
        y += 92 + DT.Space.s16

        section("Sheet (V3): centred, scrim, 52 pt header, close button")
        let sheetBack = MCard(fill: DT.scrim, border: nil)
        place(sheetBack, at: NSPoint(x: x, y: y), size: NSSize(width: colWidth - 20, height: 220))
        let sheet = MPopupSurface(margin: 24)
        sheet.frame = NSRect(x: 32 - 24, y: 24 - 24, width: colWidth - 20 - 64 + 48, height: 172 + 48)
        sheetBack.addSubview(sheet)
        let sh = MSheet.SheetHeader(title: "Settings")
        sh.frame = NSRect(x: 24, y: 24, width: colWidth - 20 - 64, height: DT.Size.headerBar)
        sheet.addSubview(sh)
        let sheetBody = MFormRow(title: "Interface text size", detail: "Sidebar, pages and panels.", control: MSelect(["Default", "Large"]))
        // The body starts on the title's line (MSheet.bodyInset); MFormRow adds its own 16 inside a card,
        // so a bare row in a sheet sits bodyInset − 16 in.
        sheetBody.frame = NSRect(x: 24 + MSheet.bodyInset - DT.Space.s16, y: 24 + DT.Size.headerBar,
                                 width: colWidth - 20 - 64 - (MSheet.bodyInset - DT.Space.s16) * 2, height: 64)
        sheet.addSubview(sheetBody)
        let foot = NSStackView(views: [MButton("Cancel", style: .secondary), MButton("Save", style: .primary)])
        foot.spacing = DT.Space.s8
        let fs = foot.fittingSize
        foot.frame = NSRect(x: 24 + colWidth - 20 - 64 - fs.width - DT.Space.s16, y: 24 + 172 - DT.Size.control - DT.Space.s16, width: fs.width, height: DT.Size.control)
        sheet.addSubview(foot)
        y += 220 + DT.Space.s12

        section("Toast (pop-up, 40 pt)")
        let toast = MPopupSurface()
        let tb = MToast.ToastBody(text: "Copied localhost:5173", symbol: "checkmark.circle", action: (title: "Open", handler: {}))
        let ts = tb.intrinsicContentSize
        place(toast, at: NSPoint(x: x - m, y: y - m), size: NSSize(width: ts.width + m * 2, height: ts.height + m * 2))
        tb.frame = NSRect(x: m, y: m, width: ts.width, height: ts.height)
        toast.addSubview(tb)
        y += ts.height + DT.Space.s16

        section("Empty state (in a card)")
        let emptyCard = MCard()
        place(emptyCard, at: NSPoint(x: x, y: y), size: NSSize(width: colWidth - 20, height: 200))
        let empty = MEmptyState(symbol: "eye", title: "Nothing to preview",
                                message: "⌘-click a path in the terminal, or pick a file in Files.", action: (title: "Open file…", handler: {}))
        empty.frame = emptyCard.bounds
        emptyCard.addSubview(empty)
        y += 200 + DT.Space.s12

        section("Logo (brand art)")
        stateRow([("28", MLogo(size: 28)), ("20", MLogo(size: 20))], spacing: DT.Space.s16)

        needsDisplay = true
    }
}

/// A chip with an initial avatar for the catalogue (no real Account needed).
@MainActor
private final class AvatarChip: NSView {
    private let name: String
    private let color: NSColor
    private let small: Bool
    init(_ name: String, _ color: NSColor, small: Bool = false) {
        self.name = name
        self.color = color
        self.small = small
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    static func small(_ name: String, _ color: NSColor) -> AvatarChip { AvatarChip(name, color, small: true) }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        small ? NSSize(width: DT.Size.avatarSmall, height: DT.Size.avatarSmall)
            : NSSize(width: 3 + DT.Size.avatarSmall + DT.Space.s4 + 2 + MDraw.size(name, DT.font(.footnote, .medium)).width + DT.Space.s8, height: DT.Size.chip)
    }
    override func draw(_ dirtyRect: NSRect) {
        let a = DT.Size.avatarSmall
        if small { MAvatar.draw(initial: String(name.prefix(1)).uppercased(), color: color, in: bounds); return }
        MDraw.shape(bounds, radius: DT.Radius.pill(bounds.height), fill: DT.wash)
        MAvatar.draw(initial: String(name.prefix(1)).uppercased(), color: color, in: NSRect(x: 3, y: (bounds.height - a) / 2, width: a, height: a))
        MDraw.text(name, in: NSRect(x: 3 + a + 6, y: 0, width: bounds.width, height: bounds.height), font: DT.font(.footnote, .medium), color: DT.text)
    }
}

private extension NSSize {
    func nonZero(or other: NSSize) -> NSSize {
        NSSize(width: width > 0 ? width : max(0, other.width), height: height > 0 ? height : max(0, other.height))
    }
}
#endif
