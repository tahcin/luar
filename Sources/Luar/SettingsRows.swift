import AppKit

// How the settings look on their page (sheets.css, "Settings"): a name, one line about it and one control, 52 high, with a
// hairline between two of the same group; and the few that are pictures or tables. Every row reads its value when it is
// told to (`sync`), so a change from anywhere shows without building the page again.

@MainActor
class SettingsRowView: NSView, MOverhang {
    let entry: SettingsEntry
    unowned let page: SettingsSheet
    /// Laid out again: something in it opened or its words got longer.
    var onResize: (() -> Void)?
    var isFirst = true { didSet { needsDisplay = true } }

    init(_ entry: SettingsEntry, _ page: SettingsSheet) {
        self.entry = entry; self.page = page
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    /// How high it is at this width.
    func height(_ width: CGFloat) -> CGFloat { 0 }
    func sync() {}
    /// What is put on it a little later, when its page is made a piece at a time. Its height counts all of it from the start.
    var rest: [() -> Void] = []
    func takeRest() -> [() -> Void] { defer { rest = [] }; return rest }
    /// Its page is the open one, or no longer.
    func pageIsOpen(_ open: Bool) {}
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) ?? overEdge(point) }

    /// The highlight on the row you came for: it is there at once, holds, and goes slowly enough to be found.
    func flash(_ part: NSRect? = nil) {
        let wash = MLayerView(fill: DT.press, radius: DT.Radius.control)
        wash.frame = (part ?? bounds).insetBy(dx: part == nil ? -DT.Space.s12 : 0, dy: DT.Space.s2)
        addSubview(wash, positioned: .below, relativeTo: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak wash] in
            MainActor.assumeIsolated { if let wash { MMotion.fadeAway(wash, duration: DT.Motion.found) } }
        }
    }

    static func make(_ e: SettingsEntry, _ page: SettingsSheet) -> SettingsRowView {
        switch e.kind {
        case .theme: SettingsThemeCards(e, page)
        case .backdrop: SettingsBackdropCards(e, page)
        case .held: SettingsHeld(e, page)
        case .keys: SettingsKeysTable(e, page)
        case .usage: SettingsUsage(e, page)
        case .config: SettingsConfig(e, page)
        case .numbers: SettingsStoryNumbers(e, page)
        case .version(let v): SettingsStoryRow(e, page, v)
        default: SettingsLine(e, page)
        }
    }
}

// MARK: - The ordinary row

/// Name and help on the left, a quiet word and one control on the right.
@MainActor
final class SettingsLine: SettingsRowView {
    private let name: MWords, help: MWords, said: MWords
    private var control: NSView?
    private var body: MWords?, isOpen = false

    override init(_ e: SettingsEntry, _ page: SettingsSheet) {
        name = MWords(e.name, font: DT.font(.body, .medium))
        help = MWords("", font: DT.font(.footnote), color: DT.ink3)
        said = MWords("", font: DT.font(.footnote), color: DT.ink3, align: .right)
        super.init(e, page)
        [name, help, said].forEach(addSubview)
        build()
        sync()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        switch entry.kind {
        case .toggle(let get, let set):
            control = MToggle(isOn: get(), label: entry.name) { [weak self] on in set(on); self?.page.changed() }
        case .segments(let titles, let get, let set):
            control = MSegmented(titles, selected: get()) { [weak self] i in set(i); self?.page.changed() }
        case .pick:
            let b = MButton("", style: .pick)
            b.trailingSymbol = "chevron-down"
            b.accessibilityRoleValue = .popUpButton
            b.edgeAlignment = .trailing
            b.onClick = { [weak self, weak b] in if let self, let b { self.open(b) } }
            control = b
        case .words(let hint, let get, let set):
            let f = SettingsWords(placeholder: hint, text: get())
            f.field.setAccessibilityLabel(entry.name)
            f.onChange = { [weak self] s in set(s); self?.page.changed() }
            f.onSubmit = { [weak f] _ in f?.window?.makeFirstResponder(nil) }
            f.onLeave = { [weak self] in self?.sync() }
            control = f
        case .fact(_, let button) where button != nil:
            let b = MButton("", style: .secondary)
            b.onClick = { [weak b] in if let b { button?()?.run(b) } }
            control = b
        case .text:
            let b = MButton("Show", style: .ghost)
            b.edgeAlignment = .trailing
            b.onClick = { [weak self] in self?.fold() }
            control = b
        default: break
        }
        if let control { addSubview(control) }
    }

    private func open(_ b: MButton) {
        guard case .pick(let options, let set) = entry.kind else { return }
        let rows: [MMenu.Item] = options().enumerated().map { i, o in
            let r = MMenuRow(o.title, checked: o.on, enabled: o.why == nil) { [weak self] in set(i); self?.page.changed() }
            r.disabledReason = o.why
            if let a = o.account { r.leading = .view(Self.ring(a, 16)) } else if let i = o.icon { r.leading = .view(MMenuRow.picture(i)) }
            return .row(r)
        }
        let m = MMenu(rows)
        m.atLeast = b.bounds.width
        m.present(from: b, at: nil, lit: true, alignTrailing: true)
    }
    static func ring(_ a: SideAccount, _ size: CGFloat = 20) -> AccountRing {
        AccountRing(a.crest, name: a.name, used: a.used.map { CGFloat($0) } ?? AccountRing.unknown, tight: a.tight.map { CGFloat($0) }, standing: a.standing, spoken: a.words.isEmpty ? nil : a.words, size: size)
    }

    override func sync() {
        let why = entry.why()
        name.color = why == nil || entry.id == "heat" ? DT.ink : DT.ink3
        help.text = entry.help()
        var word = why ?? ""
        switch entry.kind {
        case .toggle(let get, _):
            let t = control as! MToggle
            if t.isOn != get() { t.isOn = get() }
        case .segments(_, let get, _):
            let s = control as! MSegmented
            if s.selectedIndex != get() { s.selectedIndex = get() }
        case .pick(let options, _):
            let b = control as! MButton, on = options().first(where: \.on)
            b.title = on?.title ?? "Choose"
            b.accessibilityText = "\(entry.name), \(b.title)"
            if let a = on?.account {
                if let r = b.lead as? AccountRing { r.show(crest: a.crest, name: a.name, used: a.used.map { CGFloat($0) } ?? AccountRing.unknown, tight: a.tight.map { CGFloat($0) }, standing: a.standing) } else { b.lead = Self.ring(a) }
            } else if let i = on?.icon, (b.lead as? ArtIcon)?.name != i { b.lead = ArtIcon(i, size: 16, tint: DT.ink2) }
        case .words(_, let get, _):
            // what is being written is left alone
            if let f = control as? SettingsWords, !f.isFocused, f.stringValue != get() { f.stringValue = get() }
        case .fact(let value, let button):
            if why == nil { word = value() }
            if let b = control as? MButton, let now = button?() { b.title = now.word; b.accessibilityText = "\(now.word), \(entry.name)" }
        case .text(let text):
            body?.text = text()
            (control as? MButton)?.title = isOpen ? "Hide" : "Show"
            (control as? MButton)?.accessibilityText = "\(isOpen ? "Hide" : "Show") \(entry.name.lowercased())"
        default: break
        }
        // what never changes says so in its help line already
        said.text = entry.id == "heat" ? "" : word
        if let c = control as? MInteractiveView { c.isEnabled = why == nil; c.disabledReason = why }
        needsLayout = true
        needsDisplay = true
    }

    private func fold() {
        guard case .text(let text) = entry.kind else { return }
        isOpen.toggle()
        if isOpen {
            let b = MWords(text(), font: DT.font(.mono), color: DT.ink2, maxWidth: max(1, bounds.width), line: 18)
            addSubview(b)
            body = b
            MMotion.appear(b)
        } else { body?.removeFromSuperview(); body = nil }
        sync()
        onResize?()
    }

    /// Everything from the control leftwards, and what is left for the words.
    private func place(_ width: CGFloat) -> (control: NSSize, said: CGFloat, words: CGFloat) {
        let c = control.map { v -> NSSize in
            let s = v.intrinsicContentSize
            return s
        } ?? .zero
        let w = said.text.isEmpty ? 0 : said.intrinsicContentSize.width
        let bleed = (control as? MButton).map { $0.alignmentRectInsets.right } ?? 0
        let taken = max(0, c.width - bleed) + (w > 0 ? w + (c.width > 0 ? DT.Space.s12 : 0) : 0)
        return (c, w, max(120, width - taken - (taken > 0 ? DT.Space.s16 : 0)))
    }
    private func text(_ width: CGFloat) -> CGFloat { width > 0 && !help.text.isEmpty ? help.size(within: width).height : 0 }

    override func height(_ width: CGFloat) -> CGFloat {
        let p = place(width), line = isFirst ? 0 : DT.Space.hairline
        var h = max(52, DT.Space.s16 + line + DT.line(name.font.pointSize) + text(p.words))
        if let body { h += body.size(within: width).height + DT.Space.s12 }
        return h
    }

    override func layout() {
        super.layout()
        let w = bounds.width, p = place(w), line = isFirst ? 0 : DT.Space.hairline
        let whole = max(52, DT.Space.s16 + line + DT.line(name.font.pointSize) + text(p.words)), nh = DT.line(name.font.pointSize), th = text(p.words)
        let top = (line + (whole - line - nh - th) / 2).rounded(.down)
        name.frame = NSRect(x: 0, y: top, width: p.words, height: nh)
        help.frame = NSRect(x: 0, y: top + nh, width: p.words, height: th)
        // (the arrow of a choice has 2 of air at its right: it ends where a switch ends)
        let bleed = (control as? MButton).map { $0.alignmentRectInsets.right + ($0.style == .pick && $0.alignmentRectInsets.right > 0 ? DT.Space.s2 : 0) } ?? 0
        var x = w + bleed
        if let control {
            x -= p.control.width
            control.frame = NSRect(x: x, y: (line + (whole - line - p.control.height) / 2).rounded(.down), width: p.control.width, height: p.control.height)
            x -= DT.Space.s12
        }
        said.frame = NSRect(x: x - p.said, y: (line + (whole - line - 16) / 2).rounded(.down), width: p.said, height: said.intrinsicContentSize.height)
        body?.frame = NSRect(x: 0, y: whole, width: w, height: max(0, bounds.height - whole - DT.Space.s12))
    }
    override func draw(_ dirtyRect: NSRect) { if !isFirst { DT.rule.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill() } }
}

/// A field at the end of a row.
@MainActor
final class SettingsWords: MTextField {
    var onLeave: (() -> Void)?
    override var intrinsicContentSize: NSSize { NSSize(width: 200, height: DT.Size.field) }
    override func focusChanged() { if !isFocused { onLeave?() } }
}

// MARK: - Choices that are pictures

/// A picture, a tick and a name under it. The chosen one has a ring of ink around it.
@MainActor
final class SettingsCard: MInteractiveView {
    let title: String
    private let picture: CGFloat
    private let face: SettingsFace
    var onArrow: ((Int) -> Void)?

    init(_ title: String, picture: CGFloat, shows: SettingsMiniature.Kind) {
        self.title = title; self.picture = picture
        face = SettingsFace(shows)
        super.init(frame: .zero)
        accessibilityText = title
        accessibilityRoleValue = .radioButton
        addSubview(face)
    }
    required init?(coder: NSCoder) { fatalError() }
    static func height(_ picture: CGFloat) -> CGFloat { picture + DT.Space.s8 + DT.line(DT.font(.body).pointSize) }
    override var pressScale: CGFloat { DT.Motion.pressScale }
    override var focusRadius: CGFloat? { DT.Radius.control }
    override var clipsToBounds: Bool { get { false } set {} }
    override func accessibilityValue() -> Any? { isSelected ? 1 : 0 }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 126: onArrow?(-1)
        case 124, 125: onArrow?(1)
        default: super.keyDown(with: event)
        }
    }

    private lazy var ring: MLayerView = { let r = MLayerView(border: DT.ink, radius: DT.Radius.control + 4); r.borderWidth = 2; addSubview(r); return r }()
    override func selectionChanged() { syncRing() }
    override func hoverChanged() { super.hoverChanged(); syncRing() }
    override func layout() { super.layout(); face.frame = NSRect(x: 0, y: 0, width: bounds.width, height: picture); syncRing() }
    /// 2 clear, then 2 of ink when it is chosen, 1.5 of the palest under the pointer.
    private func syncRing() {
        ring.isHidden = !isSelected && !isHovered
        ring.border = isSelected ? DT.ink : DT.ink4
        ring.borderWidth = isSelected ? 2 : 1.5
        let out: CGFloat = isSelected ? 4 : 3.5
        ring.radius = DT.Radius.control + out - 1
        ring.frame = NSRect(x: 0, y: 0, width: bounds.width, height: picture).insetBy(dx: -out, dy: -out)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        shrinkForPress()
        let line = DT.line(DT.font(.body).pointSize), t = NSRect(x: 0, y: picture + DT.Space.s8 + (line - 16) / 2, width: 16, height: 16)
        if isSelected {
            DT.ink.setFill(); NSBezierPath(ovalIn: t).fill()
            MDraw.icon("check", size: 12, color: DT.pop, in: t)
        } else {
            DT.ink3.setStroke()
            let p = NSBezierPath(ovalIn: t.insetBy(dx: 0.625, dy: 0.625)); p.lineWidth = 1.25; p.stroke()
        }
        MDraw.words(title, in: NSRect(x: 24, y: picture + DT.Space.s8, width: max(0, bounds.width - 24), height: line), font: DT.font(.body), color: DT.ink)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// The picture on a card. Its soft shadows take a while to draw, 5 ms each: on screen that is done on another thread, once
/// for as long as Settings is open.
@MainActor
private final class SettingsFace: NSView {
    private let kind: SettingsMiniature.Kind
    private var shown: SettingsMiniature.Key?
    init(_ k: SettingsMiniature.Kind) {
        kind = k
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var wantsUpdateLayer: Bool { true }
    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { needsDisplay = true } }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsDisplay = true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func updateLayer() {
        guard bounds.width > 1, bounds.height > 1, let layer else { return }
        let k = SettingsMiniature.Key(kind, bounds.size, scale: window?.backingScaleFactor ?? 2, dark: effectiveAppearance.isDarkArt)
        guard k != shown else { return }
        layer.contentsScale = k.scale
        if let s = SettingsMiniature.picture(k, wait: !MMotion.canAnimate(self), { [weak self] s in
            guard let self, self.shown != k, let layer = self.layer else { return }
            // plain paper until now
            if self.shown == nil { MMotion.appear(self, duration: DT.Motion.fast) }
            self.shown = k; layer.contents = s
        }) { shown = k; layer.contents = s }
    }
    /// Only for `cacheDisplay`.
    override func draw(_ dirtyRect: NSRect) { SettingsMiniature.paint(kind, in: bounds, dark: effectiveAppearance.isDarkArt) }
}

/// Cards beside one another, 16 apart.
@MainActor
class SettingsCards: SettingsRowView {
    var cards: [SettingsCard] = []
    var picture: CGFloat { 0 }
    var chosen: Int { 0 }
    func choose(_ i: Int) {}

    func fill(_ all: [(title: String, shows: SettingsMiniature.Kind)]) {
        cards = all.enumerated().map { i, x in
            let c = SettingsCard(x.title, picture: picture, shows: x.shows)
            c.onClick = { [weak self] in self?.pick(i) }
            c.onArrow = { [weak self] d in
                guard let self else { return }
                let n = (i + d + self.cards.count) % self.cards.count
                self.window?.makeFirstResponder(self.cards[n])
                self.pick(n)
            }
            addSubview(c)
            return c
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(entry.name)
        sync()
    }
    private func pick(_ i: Int) { guard i != chosen else { return }; choose(i); page.changed() }
    override func sync() { for (i, c) in cards.enumerated() { c.isSelected = i == chosen } }
    override func height(_ width: CGFloat) -> CGFloat { DT.Space.s8 + SettingsCard.height(picture) + DT.Space.s4 }
    private static func wide(_ room: CGFloat, _ n: Int) -> CGFloat { let n = CGFloat(max(1, n)); return (room - DT.Space.s16 * (n - 1)) / n }
    /// Every picture there is, in a column this wide.
    static func pictures(_ room: CGFloat, scale: CGFloat, dark: Bool) -> [SettingsMiniature.Key] {
        func all(_ k: [SettingsMiniature.Kind], _ high: CGFloat) -> [SettingsMiniature.Key] {
            k.map { SettingsMiniature.Key($0, CGSize(width: wide(room, k.count).rounded(), height: high), scale: scale, dark: dark) }
        }
        return all(LuarSettings.Theme.allCases.map { .theme($0) }, SettingsThemeCards.high) + all(SettingsBackdropCards.names.map { .backdrop($0) }, SettingsBackdropCards.high)
    }
    override func layout() {
        super.layout()
        let w = Self.wide(bounds.width, cards.count)
        for (i, c) in cards.enumerated() { c.frame = NSRect(x: ((w + DT.Space.s16) * CGFloat(i)).rounded(), y: DT.Space.s8, width: w.rounded(), height: SettingsCard.height(picture)) }
    }
}

@MainActor
final class SettingsThemeCards: SettingsCards {
    static let high: CGFloat = 122
    override var picture: CGFloat { Self.high }
    override init(_ e: SettingsEntry, _ page: SettingsSheet) {
        super.init(e, page)
        fill(zip(["Same as macOS", "Light", "Dark"], LuarSettings.Theme.allCases).map { ($0, .theme($1)) })
    }
    required init?(coder: NSCoder) { fatalError() }
    override var chosen: Int { LuarSettings.Theme.allCases.firstIndex(of: LuarSettings.theme) ?? 0 }
    override func choose(_ i: Int) { LuarSettings.theme = LuarSettings.Theme.allCases[i]; LuarSettings.applyTheme() }
}

@MainActor
final class SettingsBackdropCards: SettingsCards {
    static let names: [String?] = [nil] + Strip.backdrops, high: CGFloat = 88
    override var picture: CGFloat { Self.high }
    override init(_ e: SettingsEntry, _ page: SettingsSheet) {
        super.init(e, page)
        fill(Self.names.map { ($0?.capitalized ?? "Plain", .backdrop($0)) })
    }
    required init?(coder: NSCoder) { fatalError() }
    override var chosen: Int { Self.names.firstIndex(of: LuarSettings.backdrop) ?? 0 }
    override func choose(_ i: Int) { LuarSettings.backdrop = Self.names[i] }
}

/// The small windows on the cards (sheets.js, `miniWin`): the real colours of each theme, whatever the app wears now.
enum SettingsMiniature {
    enum Kind: Hashable, Sendable { case theme(LuarSettings.Theme), backdrop(String?) }
    struct Key: Hashable, Sendable {
        let kind: Kind, size: CGSize, scale: CGFloat, dark: Bool
        init(_ k: Kind, _ z: CGSize, scale s: CGFloat, dark d: Bool) {
            kind = k; size = z; scale = s
            if case .backdrop = k { dark = d } else { dark = false }   // a theme's window has its own colours in both
        }
    }

    // MARK: Painted once

    @MainActor private static var kept: [Key: IOSurface] = [:]
    @MainActor private static var waiting: [Key: [@MainActor (IOSurface) -> Void]] = [:]
    @MainActor private static var isWanted = false
    /// One after the other: the papers are large.
    private static let beside = DispatchQueue(label: "settings.cards", qos: .userInitiated)

    /// The picture for a card, or nil and `then` once it is painted. `wait`: nobody sees it come, so it is painted here.
    @MainActor static func picture(_ k: Key, wait: Bool, _ then: @escaping @MainActor (IOSurface) -> Void) -> IOSurface? {
        if let s = kept[k] { return s }
        if wait { return surface(k) }
        if waiting[k] != nil { waiting[k]!.append(then); return nil }
        waiting[k] = [then]
        beside.async {
            let s = surface(k)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let all = waiting.removeValue(forKey: k) ?? []
                    guard let s else { return }
                    if isWanted { kept[k] = s }
                    all.forEach { $0(s) }
                }
            }
        }
        return nil
    }
    private static func surface(_ k: Key) -> IOSurface? {
        ArtCanvas.surface(k.size, scale: k.scale) { c in
            let was = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
            paint(k.kind, in: CGRect(origin: .zero, size: k.size), dark: k.dark, pixels: k.scale)
            NSGraphicsContext.current = was
        }
    }
    /// The sheet closed.
    @MainActor static func forget() { isWanted = false; kept = [:] }
    /// The sheet opened: all seven are painted before somebody turns to Appearance.
    @MainActor static func begin(_ all: [Key]) {
        isWanted = true
        for k in all { _ = picture(k, wait: false) { _ in } }
    }

    // MARK: Painting, on any thread

    /// `pixels` to a point, where the drawing doesn't know it by itself: a shadow is as soft as it is told in those.
    static func paint(_ kind: Kind, in r: NSRect, dark: Bool, pixels: CGFloat = 1) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        rounded(r, DT.Radius.control).addClip()
        switch kind {
        case .theme(let t): theme(t, in: r, pixels)
        case .backdrop(let n): backdrop(n, in: r, dark: dark, pixels)
        }
    }
    private static func rounded(_ r: NSRect, _ k: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: k, yRadius: k) }
    private static func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ c: NSColor, _ h: CGFloat = 4) { c.setFill(); rounded(NSRect(x: x, y: y, width: w, height: h), h / 2).fill() }
    private static func dot(_ x: CGFloat, _ y: CGFloat, _ c: NSColor, _ z: CGFloat = 5) { c.setFill(); NSBezierPath(ovalIn: NSRect(x: x, y: y, width: z, height: z)).fill() }

    private static func theme(_ t: LuarSettings.Theme, in r: NSRect, _ px: CGFloat) {
        let near = t == .dark ? PaperTable.dark : .light
        window(near, dark: t == .dark, in: r, px)
        guard t == .system else { return }
        NSGraphicsContext.saveGraphicsState()
        let half = NSBezierPath()
        half.move(to: NSPoint(x: r.minX + r.width * 0.56, y: r.minY)); half.line(to: NSPoint(x: r.maxX, y: r.minY))
        half.line(to: NSPoint(x: r.maxX, y: r.maxY)); half.line(to: NSPoint(x: r.minX + r.width * 0.44, y: r.maxY)); half.close()
        half.addClip()
        window(.dark, dark: true, in: r, px)
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func lifted(_ r: NSRect, _ radius: CGFloat, _ fill: NSColor, dark: Bool, _ px: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        let s = NSShadow(), l = DT.Lift.sheet.shadows(dark: dark)[1]
        s.shadowColor = l.color; s.shadowBlurRadius = l.blur * px; s.shadowOffset = NSSize(width: 0, height: -l.y * px)
        s.set()
        fill.setFill(); rounded(r, radius).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func window(_ p: PaperTable, dark: Bool, in r: NSRect, _ px: CGFloat) {
        p.desk2.setFill(); r.fill()
        let w = NSRect(x: r.minX + 14, y: r.minY + 14, width: r.width - 28, height: 168), side = (w.width * 0.34).rounded()
        lifted(w, DT.Radius.control, p.desk, dark: dark, px)
        for i in 0..<3 { dot(w.minX + 7 + CGFloat(i) * 8, w.minY + 8, p.ink4) }
        let line = side - 14, done = p.ink3
        var y = w.minY + 21
        for (inner, on, mark, long) in [(false, false, nil, 0.46), (true, true, p.ink, 0.58), (true, false, p.needsDot, 0.42), (false, false, nil, 0.38), (true, false, done, 0.52)] as [(Bool, Bool, NSColor?, CGFloat)] {
            if on { p.desk2.setFill(); rounded(NSRect(x: w.minX + 7, y: y, width: line, height: 12), 3).fill() }
            let x = w.minX + 7 + (inner ? 11 : 4)
            if let mark { dot(x, y + 3.5, mark) } else { p.ink3.setFill(); rounded(NSRect(x: x, y: y + 2.5, width: 7, height: 7), 2).fill() }
            bar(x + (mark == nil ? 11 : 9), y + 4, (line - (inner ? 15 : 8)) * long, p.ink4)
            y += 14
        }
        let m = NSRect(x: w.minX + side, y: w.minY + 5, width: w.width - side - 5, height: w.height - 10)
        lifted(m, 5, p.sheet, dark: dark, px)
        words(p, m.insetBy(dx: 10, dy: 9), [0.34, 0.78, 0.62, 0.70])
    }
    private static func words(_ p: PaperTable, _ r: NSRect, _ long: [CGFloat]) {
        var y = r.minY
        for (i, l) in long.enumerated() {
            bar(r.minX, y, r.width * l, i == 0 ? p.ink2 : p.ink4.withAlphaComponent(DT.look(1, p.ink4.alphaComponent) * 0.55), i == 0 ? 5 : 4)
            y += i == 0 ? 13 : 10
        }
    }

    /// The painted paper as it is seen: beside and below the work, with a corner of the sheet on it.
    private static func backdrop(_ name: String?, in r: NSRect, dark: Bool, _ px: CGFloat) {
        let p = dark ? PaperTable.dark : .light
        p.desk.setFill(); r.fill()
        if let name, let c = NSGraphicsContext.current?.cgContext, let image = BackdropView.image(name, dark: dark, size: Hills.size, scale: 0.25) {
            // as high as 128% of the card, its left and lower part
            let h = r.height * 1.28, w = h * Hills.size.width / Hills.size.height
            let at = CGRect(x: r.minX, y: r.minY + (r.height - h) * 0.78, width: max(w, r.width), height: h)
            image.drawFlipped(in: at, c)
        }
        let m = NSRect(x: r.minX + r.width * 0.54, y: r.minY + r.height * 0.2, width: r.width * 0.46 + 12, height: r.height * 0.64)
        lifted(m, DT.Radius.tile, p.sheet, dark: dark, px)
        words(p, NSRect(x: m.minX + 10, y: m.minY + 9, width: m.width - 32, height: 0), [0.46, 0.82])
    }
}

// MARK: - What keeps the Mac up

/// The sessions at work, three at most; a click goes there.
@MainActor
final class SettingsHeld: SettingsRowView {
    private let rows: [MRow]
    override init(_ e: SettingsEntry, _ page: SettingsSheet) {
        let all = page.now.working
        rows = all.prefix(3).map { w in
            let r = MRow(w.title, detail: "\(w.project), \(w.age)", leading: .view(LanternView(.working, size: DT.Size.lantern))) { [weak page] in page?.goTo(w.id) }
            r.isFocusable = true
            return r
        }
        super.init(e, page)
        rows.forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func sync() { for (r, w) in zip(rows, page.now.working) { r.detail = "\(w.project), \(w.age)" } }
    override func height(_ width: CGFloat) -> CGFloat { CGFloat(rows.count) * DT.Size.row }
    override func layout() {
        super.layout()
        for (i, r) in rows.enumerated() { r.frame = NSRect(x: -DT.Space.s8, y: CGFloat(i) * DT.Size.row, width: bounds.width + DT.Space.s16, height: DT.Size.row) }
    }
}

// MARK: - Keys

@MainActor
final class SettingsKeysTable: SettingsRowView {
    /// One name and its keys, read as one.
    private final class Line: NSView {
        let name: String, keys: String
        init(_ l: SettingsKeys.Line) {
            name = SettingsKeys.name(l); keys = SettingsKeys.keys(l)
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            let f = DT.tabular(.body), w = ceil(MType.line(keys, f).width)
            MDraw.words(keys, in: NSRect(x: bounds.width - w, y: 0, width: w, height: bounds.height), font: f, color: DT.ink3)
            MDraw.words(name, in: NSRect(x: 0, y: 0, width: max(0, bounds.width - w - DT.Space.s12), height: bounds.height), font: DT.font(.body), color: DT.ink)
        }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
        override func accessibilityValue() -> Any? { "\(name), \(keys)" }
    }
    private let parts: [(head: MWords, lines: [Line])]
    override init(_ e: SettingsEntry, _ page: SettingsSheet) {
        parts = SettingsKeys.groups.map { g in
            let shown = g.lines.filter { !SettingsKeys.keys($0).isEmpty }
            return (MWords(g.title, font: DT.font(.body, .semibold)), shown.map(Line.init))
        }
        super.init(e, page)
        rest = parts.map { p in { [unowned self] in addSubview(p.head); p.lines.forEach(addSubview) } }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Two columns, 48 apart; the parts go down them in turn, 32 apart.
    private func walk(_ width: CGFloat, _ put: (NSView, NSRect) -> Void) -> CGFloat {
        let w = ((width - DT.Space.s48) / 2).rounded(.down), head = DT.line(DT.font(.body).pointSize)
        var y: CGFloat = 0
        for pair in stride(from: 0, to: parts.count, by: 2) {
            var tall: CGFloat = 0
            for c in 0..<2 where pair + c < parts.count {
                let p = parts[pair + c], x = CGFloat(c) * (w + DT.Space.s48)
                put(p.head, NSRect(x: x, y: y, width: w, height: head))
                var at = y + head + DT.Space.s8
                for l in p.lines { put(l, NSRect(x: x, y: at, width: w, height: DT.Size.row)); at += DT.Size.row }
                tall = max(tall, at - y)
            }
            y += tall + DT.Space.s32
        }
        return max(0, y - DT.Space.s32)
    }
    override func height(_ width: CGFloat) -> CGFloat { walk(width) { _, _ in } }
    override func layout() { super.layout(); _ = walk(bounds.width) { $0.frame = $1 } }
}

// MARK: - What the app uses

/// "Luar is using 214 MB of memory and 0.3% of the processor." Measured every two seconds, and only while its
/// page is open.
@MainActor
final class SettingsUsage: SettingsRowView {
    private var timer: Timer?
    var isMeasuring: Bool { timer != nil }
    private var last: (cpu: UInt64, at: TimeInterval)?
    private var memory = "", processor = ""
    private let small = MWords("Measured every two seconds while this page is open.", font: DT.font(.footnote), color: DT.ink3)
    /// Pictures.
    static var sample: (memory: String, processor: String)?

    override init(_ e: SettingsEntry, _ page: SettingsSheet) {
        super.init(e, page)
        addSubview(small)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func pageIsOpen(_ open: Bool) {
        timer?.invalidate(); timer = nil; last = nil
        guard open else { return }
        measure()
        guard Self.sample == nil else { return }
        // The first share of the processor needs two looks.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in MainActor.assumeIsolated { if self?.timer != nil { self?.measure() } } }
        let t = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.measure() } }
        t.tolerance = 0.5
        timer = t
    }
    private func measure() {
        if let s = Self.sample { (memory, processor) = (s.memory, s.processor) } else {
            guard let u = ProcessStats.usage(getpid()) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if let last, now > last.at { processor = String(format: "%.1f%%", max(0, Double(u.cpuNs &- last.cpu) / 1e9 / (now - last.at) * 100)) }
            memory = ByteCountFormatter.string(fromByteCount: Int64(u.footprint), countStyle: .memory)
            last = (u.cpuNs, now)
        }
        setAccessibilityValue(words.map(\.0).joined())
        needsDisplay = true
    }
    private var words: [(String, Bool)] {
        [("\(AppName.shown) is using ", false), (memory, true), (" of memory", false)] + (processor.isEmpty ? [(".", false)] : [(" and ", false), (processor, true), (" of the processor.", false)])
    }
    private var line: CGFloat { 22 }
    override func height(_ width: CGFloat) -> CGFloat { line + DT.Space.s4 + small.intrinsicContentSize.height }
    override func layout() { super.layout(); small.frame = NSRect(x: 0, y: line + DT.Space.s4, width: bounds.width, height: small.intrinsicContentSize.height) }
    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        for (s, strong) in words {
            let f = DT.lead(strong ? .semibold : .regular)
            x += MDraw.words(s, in: NSRect(x: x, y: 0, width: max(0, bounds.width - x), height: line), font: f, color: DT.ink)
        }
    }
}
