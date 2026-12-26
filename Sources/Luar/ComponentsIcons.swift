import AppKit

// Akari's icons by name (the drawings are ComponentsArt's). Components take an icon as a string, as they always
// have: today an SF Symbol's name, in the new look one of `Art`'s ("branch", "chevron-down"). While screens are being
// rebuilt an old name still works: it is looked up here and the drawing for the same thing is used. A name with no
// drawing keeps its SF Symbol, and `MIcon.missing` remembers it, so the catalogue can print what is left.

@MainActor
enum MIcon {
    struct Drawn: Hashable { let name: String; var flipX = false, flipY = false }

    /// The drawing for a name, in the new look; nil: use the SF Symbol.
    static func drawn(_ name: String) -> Drawn? {
        guard Look.akari else { return nil }
        if let d = known[name] { return d }
        let d = map[name] ?? (Art.has(name) ? Drawn(name: name) : nil)
        if d == nil { missing.insert(name) }
        known[name] = .some(d)
        return d
    }
    private static var known: [String: Drawn?] = [:]
    private(set) static var missing: Set<String> = []

    /// A template image, for AppKit's own menus, image views and buttons.
    nonisolated static func template(_ name: String, size: CGFloat, label: String? = nil) -> NSImage? {
        MainActor.assumeIsolated {
            guard let d = drawn(name) else { return nil }
            let img = NSImage(size: NSSize(width: size, height: size), flipped: true) { r in
                guard let c = NSGraphicsContext.current?.cgContext else { return false }
                MainActor.assumeIsolated { paint(d, in: r, ink: CGColor(gray: 0, alpha: 1), c) }
                return true
            }
            img.isTemplate = true
            img.accessibilityDescription = label
            return img
        }
    }

    /// Into a context whose y goes down.
    static func paint(_ d: Drawn, in r: CGRect, ink: CGColor, _ c: CGContext) {
        c.saveGState()
        if d.flipX { c.translateBy(x: r.minX + r.maxX, y: 0); c.scaleBy(x: -1, y: 1) }
        if d.flipY { c.translateBy(x: 0, y: r.minY + r.maxY); c.scaleBy(x: 1, y: -1) }
        Art.paint(d.name, in: r, tint: ink, needs: ink, c)
        c.restoreGState()
    }

    private struct Key: Hashable { let drawn: Drawn; let size: CGFloat; let rgba: UInt32; let scale: Int }
    private static var pictures: [Key: NSImage] = [:]

    /// Draws an icon centred in `rect`, `size` large, from a small tinted picture that is kept (as `MDraw.symbol` does).
    static func draw(_ d: Drawn, size: CGFloat, color: NSColor, in rect: NSRect) {
        guard let g = NSGraphicsContext.current, let rgb = color.usingColorSpace(.sRGB) else { return }
        let t = g.cgContext.userSpaceToDeviceSpaceTransform
        let scale = max(1, min(4, Int(max(abs(t.a), abs(t.b)).rounded())))
        func q(_ v: CGFloat) -> UInt32 { UInt32(max(0, min(255, (v * 255).rounded()))) }
        let key = Key(drawn: d, size: size, rgba: q(rgb.redComponent) << 24 | q(rgb.greenComponent) << 16 | q(rgb.blueComponent) << 8 | q(rgb.alphaComponent), scale: scale)
        let picture: NSImage
        if let kept = pictures[key] { picture = kept } else {
            let s = CGSize(width: size, height: size)
            guard let cg = ArtCanvas.image(s, scale: CGFloat(scale), { c in
                // a pale ink is pale all over, also where two shapes of a drawing overlap
                c.setAlpha(rgb.alphaComponent)
                c.beginTransparencyLayer(auxiliaryInfo: nil)
                paint(d, in: CGRect(origin: .zero, size: s), ink: rgb.withAlphaComponent(1).cgColor, c)
                c.endTransparencyLayer()
            }) else { return }
            picture = NSImage(cgImage: cg, size: s)
            if pictures.count > 512 { pictures = [:] }
            pictures[key] = picture
        }
        let k = CGFloat(scale), r = NSRect(x: ((rect.midX - size / 2) * k).rounded(.down) / k, y: ((rect.midY - size / 2) * k).rounded(.down) / k, width: size, height: size)
        picture.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// SF Symbols this app asks for, and the drawing that says the same.
    private static let map: [String: Drawn] = {
        var m: [String: Drawn] = [
            "chevron.left": Drawn(name: "chevron-right", flipX: true), "chevron.up": Drawn(name: "chevron-down", flipY: true),
            "arrow.left": Drawn(name: "arrow-right", flipX: true), "arrow.uturn.forward": Drawn(name: "undo", flipX: true),
        ]
        let same: [String: [String]] = [
            "arrow-down": ["arrow.down"], "arrow-right": ["arrow.right"], "arrow-up": ["arrow.up"],
            "bell": ["bell", "bell.badge"], "bolt": ["bolt", "bolt.fill"],
            "branch": ["arrow.triangle.branch", "arrow.triangle.merge"], "calendar": ["calendar"], "chart": ["chart.bar"],
            "check": ["checkmark", "checkmark.circle", "checkmark.circle.fill"], "checks": ["checklist"],
            "chevron-down": ["chevron.down"], "chevron-right": ["chevron.right"],
            "clock": ["clock", "clock.arrow.circlepath", "hourglass"], "close": ["xmark", "xmark.circle", "xmark.circle.fill", "nosign"],
            "copy": ["doc.on.doc", "doc.on.clipboard"], "cup": ["cup.and.saucer", "cup.and.saucer.fill"],
            "diff": ["plus.forwardslash.minus"], "expand": ["arrow.left.and.right", "arrow.up.left.and.arrow.down.right"],
            "collapse": ["arrow.down.right.and.arrow.up.left"],
            "external": ["arrow.up.forward.app", "arrow.up.right", "arrow.up.right.square", "rectangle.portrait.and.arrow.right"],
            "file": ["doc", "doc.text", "doc.richtext", "text.alignleft", "eye"],
            "folder": ["folder", "folder.badge.plus", "folder.badge.questionmark", "questionmark.folder"],
            "gauge": ["gauge.with.dots.needle.33percent", "gauge", "cpu", "speedometer"], "globe": ["globe", "network", "network.slash", "safari"],
            "home": ["house"], "inbox": ["tray", "tray.and.arrow.down"], "key": ["key"], "keyboard": ["keyboard"], "link": ["link"],
            "moon": ["moon", "moon.zzz", "moon.fill"], "more": ["ellipsis"], "palette": ["paintpalette"], "panel": ["sidebar.right"],
            "pencil": ["pencil", "square.and.pencil"], "people": ["person.2"], "pin": ["pin", "pin.slash"], "pin-filled": ["pin.fill"],
            "play": ["play", "play.fill"], "plus": ["plus"], "pull-request": ["arrow.triangle.pull"], "restart": ["arrow.clockwise"],
            "search": ["magnifyingglass", "doc.text.magnifyingglass", "scope"], "server": ["server.rack"], "settings": ["gearshape"],
            "sidebar": ["sidebar.left"], "sort": ["arrow.up.arrow.down", "chevron.up.chevron.down"], "sparkle": ["sparkles", "sparkle"],
            "split": ["rectangle.split.2x1", "rectangle.split.3x1"], "split-down": ["rectangle.split.1x2"], "stop": ["stop", "stop.fill"], "sun": ["sun.max", "sun.max.fill"],
            "terminal": ["terminal"], "trash": ["trash"], "undo": ["arrow.uturn.backward"],
            "user": ["person", "person.crop.circle", "person.crop.circle.badge.plus", "person.crop.circle.badge.exclamationmark", "person.crop.circle.badge.clock", "creditcard"],
            "warning": ["exclamationmark.triangle", "exclamationmark.triangle.fill"], "wrench": ["wrench.and.screwdriver"],
            "p-chat": ["text.bubble"], "p-code": ["chevron.left.forwardslash.chevron.right"], "p-camera": ["photo"],
        ]
        for (drawing, symbols) in same { for s in symbols { m[s] = Drawn(name: drawing) } }
        return m
    }()
}

extension MDraw {
    /// An icon at its own size, centred in `rect`: 16 in buttons, rows and menus, 12 for chevrons. New look only; a name
    /// that has no drawing yet falls back to the SF Symbol at the same size.
    static func icon(_ name: String, size: CGFloat, color: NSColor, in rect: NSRect) {
        if let d = MIcon.drawn(name) { MIcon.draw(d, size: size, color: color, in: rect); return }
        symbol(name, config: size < 14 ? DT.Icon.inline : DT.Icon.row, color: color, in: rect)
    }
}
