import AppKit

// The new look's tokens (docs/redesign/prototype/tokens.css and the short list at the top of ui.css), value for
// value. DT's own names pick one of these when `Look.paper` is on (DesignTokens.swift); the names below are new and
// always have the new look's values, so a screen drawn for Luar can use them directly.
//
// What each is for:
//   desk, desk2        the window's ground and the sidebar; pressed on it
//   sheet, sheet2      the raised work area; a quiet area (a well) on it
//   pop                sheets, menus, toasts
//   ink … ink3         text, and its two quieter steps. ink4 is for decoration, never for words
//   needs…             the accent. It means "this wants you" and nothing else
//   add, cut           lines of code, and nothing else
//   danger             a button that destroys, in the moment it asks
//   warm               a plan's meter as it fills: amber, clay, red (`UsageWarmth`)

/// One theme's colours.
struct PaperTable {
    let desk, desk2, sheet, sheet2, pop, ink, ink2, ink3, ink4, edge, rule, hover, press: NSColor
    let needs, needsDot, needsSoft, add, addSoft, cut, cutSoft, danger, scrim: NSColor
    let hair, hairFloating, sel, onLamp: NSColor
    let heat, warm: [NSColor]

    static let light = PaperTable(
        desk: .init(hex: 0xEFEBE1), desk2: .init(hex: 0xE7E2D5), sheet: .init(hex: 0xFFFEFB), sheet2: .init(hex: 0xF8F5EE), pop: .init(hex: 0xFFFEFB),
        ink: .init(hex: 0x1B1A17), ink2: .init(hex: 0x57534A), ink3: .init(hex: 0x68635A), ink4: .init(hex: 0xBDB7A9),
        edge: .init(hex: 0xFFFFFF, alpha: 0), rule: .init(hex: 0x1B1A17, alpha: 0.08), hover: .init(hex: 0x1B1A17, alpha: 0.045), press: .init(hex: 0x1B1A17, alpha: 0.08),
        needs: .init(hex: 0xA3421B), needsDot: .init(hex: 0xD8602E), needsSoft: .init(hex: 0xF8E3D8),
        add: .init(hex: 0x3F6B43), addSoft: .init(hex: 0xE3EBDD), cut: .init(hex: 0x8E4A41), cutSoft: .init(hex: 0xF2E0DA), danger: .init(hex: 0xA3332B),
        scrim: .init(hex: 0x4A3E28, alpha: 0.16),
        hair: .init(hex: 0x1B1A17, alpha: 0.07), hairFloating: .init(hex: 0x1B1A17, alpha: 0.09), sel: .init(hex: 0xFFFEFB), onLamp: .init(hex: 0x1B1A17),
        heat: [0xEDE8DC, 0xF5D3C2, 0xEBA98C, 0xDB7F5B, 0xB9532F].map { NSColor(hex: $0) },
        warm: [0x8A6416, 0x9A5328, 0xB4321F].map { NSColor(hex: $0) })

    static let dark = PaperTable(
        desk: .init(hex: 0x161412), desk2: .init(hex: 0x292622), sheet: .init(hex: 0x24221E), sheet2: .init(hex: 0x302D28), pop: .init(hex: 0x353129),
        ink: .init(hex: 0xF4F0E6), ink2: .init(hex: 0xC2BBAC), ink3: .init(hex: 0xA09888), ink4: .init(hex: 0x5D574C),
        edge: .init(hex: 0xFFFAEB, alpha: 0.10), rule: .init(hex: 0xF4F0E6, alpha: 0.09), hover: .init(hex: 0xF4F0E6, alpha: 0.055), press: .init(hex: 0xF4F0E6, alpha: 0.10),
        needs: .init(hex: 0xF2A07C), needsDot: .init(hex: 0xEB7B4C), needsSoft: .init(hex: 0x4A2B1D),
        add: .init(hex: 0xA3C7A0), addSoft: .init(hex: 0x2A3528), cut: .init(hex: 0xDBA299), cutSoft: .init(hex: 0x412C28), danger: .init(hex: 0xF0938A),
        scrim: .init(hex: 0x000000, alpha: 0.42),
        hair: .init(hex: 0xFFFAEB, alpha: 0.08), hairFloating: .init(hex: 0xFFFAEB, alpha: 0.12), sel: .init(hex: 0x292622), onLamp: .init(hex: 0x1B1A17),
        heat: [0x302D27, 0x54301F, 0x87452A, 0xBC6340, 0xEE8E67].map { NSColor(hex: $0) },
        warm: [0xD2AC66, 0xC88668, 0xD95B4F].map { NSColor(hex: $0) })
}

/// The same colours for the drawings (ComponentsArt and its neighbours), which paint with Core Graphics, and the paint of
/// the one landscape: the hills behind Home, by day and at night, and the evening on Usage.
struct ArtColours {
    let ink, ink2, ink3, ink4, desk, desk2, sheet, sheet2, pop, press, needs, needsSoft, accentText, onLamp: CGColor
    // needs is --needs-dot, accentText is --needs
    let hillSky, hillSun, hill1, hill2, hill3: CGColor
    /// The hills' day colours of tokens.css in both themes: Usage's evening stands on them.
    let duskSun, duskHill1, duskHill3: CGColor
    /// Along the horizon at night; there is no sun then.
    let hillEmber: CGColor?
    let hillGrain: CGFloat, hillShow: CGFloat

    /// `loud`: with Increase Contrast on, each quiet ink is the next one up, as in `DT.ink2` and `DT.ink3`.
    private init(_ t: PaperTable, loud: Bool, hills: [UInt32], dusk: [UInt32], ember: UInt32?, grain: CGFloat) {
        ink = t.ink.cgColor; ink2 = (loud ? t.ink : t.ink2).cgColor; ink3 = (loud ? t.ink2 : t.ink3).cgColor; ink4 = (loud ? t.ink3 : t.ink4).cgColor
        desk = t.desk.cgColor; desk2 = t.desk2.cgColor; sheet = t.sheet.cgColor; sheet2 = t.sheet2.cgColor; pop = t.pop.cgColor
        press = (loud ? t.ink.withAlphaComponent(0.3) : t.press).cgColor
        needs = t.needsDot.cgColor; needsSoft = t.needsSoft.cgColor; accentText = t.needs.cgColor; onLamp = t.onLamp.cgColor
        hillSky = Self.hex(hills[0]); hillSun = Self.hex(hills[1]); hill1 = Self.hex(hills[2]); hill2 = Self.hex(hills[3]); hill3 = Self.hex(hills[4])
        duskSun = Self.hex(dusk[0]); duskHill1 = Self.hex(dusk[1]); duskHill3 = Self.hex(dusk[2])
        hillEmber = ember.map { Self.hex($0) }; hillGrain = grain; hillShow = 0.75
    }
    private static func light(_ loud: Bool) -> ArtColours {
        ArtColours(.light, loud: loud, hills: [0xF6E6D6, 0xF9D9BE, 0xEFD6C6, 0xE9CCBB, 0xE3C3AF], dusk: [0xF9D9BE, 0xEFD6C6, 0xE3C3AF], ember: nil, grain: 0.4)
    }
    // the night of ui.css: its sky is the sheet itself
    private static func dark(_ loud: Bool) -> ArtColours {
        ArtColours(.dark, loud: loud, hills: [0x24221E, 0x24221E, 0x3B2C27, 0x1C1613, 0x1C1613], dusk: [0x5A3B2A, 0x3A2A22, 0x2A1F1A], ember: 0xC4683C, grain: 0.03)
    }
    static let light = light(false), dark = dark(false)
    private static let lightLoud = light(true), darkLoud = dark(true)

    /// The ink that stays dark in both themes: hoops seen against a lantern's own light.
    static let black = hex(0x1B1A17)
    static let white = hex(0xFFFFFF)
    static let moon = hex(0xE3D8C1), moonSeas = hex(0x1C1613, 0.13)

    static func of(dark: Bool) -> ArtColours { HighContrast.on ? (dark ? darkLoud : lightLoud) : dark ? .dark : .light }
    /// An NSColor that follows the appearance, for views built from these colours.
    static func dynamic(_ k: KeyPath<ArtColours, CGColor>) -> NSColor {
        NSColor(name: nil) { NSColor(cgColor: of(dark: $0.isDarkArt)[keyPath: k]) ?? .labelColor }
    }

    private static func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor { NSColor(hex: v, alpha: a).cgColor }
}

/// macOS "Increase contrast". Paper tells its parts apart by shade alone, so with it on every quiet step gets louder
/// and every surface an outline (`DT.outline`). Cached; when it changes, everything on screen is drawn again.
enum HighContrast {
    nonisolated(unsafe) private static var cached: Bool?
    nonisolated(unsafe) private static var observing = false
    /// `LUAR_CONTRAST=1`, the catalogue: as if it were on.
    nonisolated(unsafe) static var forced: Bool? = ProcessInfo.processInfo.environment["LUAR_CONTRAST"].map { $0 == "1" }

    static var on: Bool {
        if let forced { return forced }
        if let cached { return cached }
        let v = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        cached = v
        if !observing {
            observing = true
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { _ in
                let was = cached
                cached = nil
                guard was != on, Look.paper else { return }
                MainActor.assumeIsolated {
                    ArtCache.shared.empty()
                    func again(_ v: NSView) { v.viewDidChangeEffectiveAppearance(); v.needsDisplay = true; v.subviews.forEach(again) }
                    for w in NSApp.windows { if let v = w.contentView { again(v) } }
                }
            }
        }
        return v
    }
}

extension DT {
    /// A colour from the tables, following the appearance. `loud`: the one to use with Increase Contrast on.
    static func paper(_ k: KeyPath<PaperTable, NSColor>, loud: KeyPath<PaperTable, NSColor>? = nil, loudAlpha: CGFloat? = nil) -> NSColor {
        let l = PaperTable.light[keyPath: k], d = PaperTable.dark[keyPath: k]
        func up(_ t: PaperTable) -> NSColor {
            let c = t[keyPath: loud ?? k]
            return loudAlpha.map { c.withAlphaComponent($0) } ?? c
        }
        guard loud != nil || loudAlpha != nil else { return NSColor(name: nil) { isDark($0) ? d : l } }
        let ll = up(.light), dd = up(.dark)
        return NSColor(name: nil) { isDark($0) ? (HighContrast.on ? dd : d) : (HighContrast.on ? ll : l) }
    }

    // MARK: Surfaces
    static let desk = paper(\.desk)
    static let desk2 = paper(\.desk2)
    /// The ground of a ticked box. In the dark a step up from whatever it lies on: `desk2` is hardly there on a sheet.
    static let tick = NSColor(name: nil) { isDark($0) ? NSColor(hex: 0xF4F0E6, alpha: 0.13) : PaperTable.light.desk2 }
    static let sheet = paper(\.sheet)
    static let sheet2 = paper(\.sheet2)
    static let pop = paper(\.pop)

    /// Over the window behind a sheet. The window steps well back, its lanterns
    /// can still be told apart.
    static let veil = NSColor(name: nil) { ap in
        let dark = isDark(ap)
        return (dark ? PaperTable.dark : .light).scrim.withAlphaComponent(dark ? 0.54 : 0.3)
    }

    // MARK: Ink
    static let ink = paper(\.ink)
    static let ink2 = paper(\.ink2, loud: \.ink)
    static let ink3 = paper(\.ink3, loud: \.ink2)
    /// Decoration only (a switch that is off, ghost bars), never words.
    static let ink4 = paper(\.ink4, loud: \.ink3)
    /// The string the sidebar's lanterns hang on: `ink4` thinned with the desk.
    static let wire = NSColor(name: nil) { ap in
        let t = isDark(ap) ? PaperTable.dark : .light
        return t.desk.blended(withFraction: HighContrast.on ? 1 : 0.62, of: t.ink4) ?? t.ink4
    }
    /// Hairlines: only in dense tables, in menus and between split panes.
    static let rule = paper(\.rule, loud: \.ink, loudAlpha: 0.4)
    static let press = paper(\.press, loudAlpha: 0.16)
    static let hoverInk = paper(\.hover, loudAlpha: 0.09)
    /// The hairline of light along the top of raised paper, dark theme only.
    static let edge = paper(\.edge)
    /// Around paper: a slip, a card, something floating.
    static let hair = paper(\.hair, loud: \.ink, loudAlpha: 0.5)
    static let hairFloating = paper(\.hairFloating, loud: \.ink, loudAlpha: 0.6)
    static let slipHair = paper(\.press, loud: \.ink, loudAlpha: 0.6)
    /// Nothing, until Increase Contrast asks for an outline around a surface that is only a shade.
    static let outline = NSColor(name: nil) { ap in
        guard HighContrast.on else { return .clear }
        return (isDark(ap) ? PaperTable.dark : .light).ink3
    }
    /// The slip under what is selected on the desk.
    static let selected = paper(\.sel)

    /// The place something dragged will get, over whatever is there now.
    static let dropTint = NSColor(name: nil) { (isDark($0) ? PaperTable.dark : .light).desk.withAlphaComponent(0.84) }
    /// A ground that comes up out of nothing. In a drawing pass: it is the colour of that moment.
    static func rising(_ c: NSColor) -> NSGradient? { NSGradient(starting: c.withAlphaComponent(0), ending: c) }

    // MARK: Wants you
    /// Words in the accent (4.5:1 on paper and on `needsSoft`).
    static let needs = paper(\.needs)
    /// Shapes in the accent.
    static let needsDot = paper(\.needsDot)
    static let needsSoft = paper(\.needsSoft)

    // MARK: Code
    static let add = paper(\.add)
    static let addSoft = paper(\.addSoft)
    static let cut = paper(\.cut)
    static let cutSoft = paper(\.cutSoft)

    // MARK: Type

    /// Settings › interface text size, as the prototype's three steps: each size and height has its own value per
    /// step instead of one factor for all.
    static func step(_ small: CGFloat, _ standard: CGFloat, _ large: CGFloat) -> CGFloat {
        switch LuarSettings.uiTextSize {
        case .small: return small
        case .standard: return standard
        case .large: return large
        }
    }

    /// The height a line of `size` takes in the new look: every text is placed by it, as in the prototype.
    static func line(_ size: CGFloat) -> CGFloat {
        switch size {
        case 34: return 40
        case 28: return 34
        case 17: return 22
        case 15: return 20
        case 14: return 19
        case 13: return 18
        case 12: return 16
        case 11: return 14
        default: return (size * 1.3).rounded()
        }
    }

    /// The one serif. The prototype asks for "New York", which a browser can't reach by that name, so
    /// what the person saw and approved is the next in its list, Iowan Old Style. Every Mac has it. Its digits are all one
    /// width and one height, so numbers line up in columns as they are.
    static func iowan(_ size: CGFloat, bold: Bool = true) -> NSFont {
        if let f = NSFont(name: bold ? "IowanOldStyle-Bold" : "IowanOldStyle-Roman", size: size) { return f }
        let f = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        return f.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? f
    }

    /// 34, the one thing a page says first: Home's greeting, a project's name.
    static func display() -> NSFont { serif(34, .semibold) }
    /// 20 serif, plain: a question in the greeting's own hand, beside it.
    static func aside() -> NSFont { serif(20) }
    /// 28 serif: greetings and verdicts ("December was a good month").
    static func verdict() -> NSFont { serif(28, .semibold) }
    /// 28 sans: the name of a thing.
    static func pageTitle() -> NSFont { .systemFont(ofSize: 28, weight: .bold) }
    /// 28 serif: a large number. Its digits stand in columns.
    static func number() -> NSFont { serif(28, .bold) }
    /// 15 on a line of 22: what you write to Claude.
    static func lead(_ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: step(14, 15, 17), weight: weight) }
    /// 13 serif: how things stand, said by Luar itself. Never a name.
    static func voice() -> NSFont { serif(13) }

    // MARK: Raised paper

    /// A shadow in the prototype's terms: how far down, how soft, how dark.
    struct Shadow { let y, blur: CGFloat, light, dark: NSColor }

    /// How paper is raised: a hairline around it and two soft shadows, one near and one far.
    struct Lift {
        let near, far: Shadow
        let hair: NSColor
        /// The work area, the prompt box, a card of a ghost.
        static let sheet = Lift(near: Shadow(y: 1, blur: 2, light: .init(hex: 0x3C301C, alpha: 0.05), dark: .init(hex: 0, alpha: 0.3)),
                                far: Shadow(y: 6, blur: 20, light: .init(hex: 0x3C301C, alpha: 0.06), dark: .init(hex: 0, alpha: 0.25)),
                                hair: DT.hair, farDark: Shadow(y: 8, blur: 24, light: .clear, dark: .init(hex: 0, alpha: 0.25)))
        /// Whatever floats: sheets, menus, toasts, questions.
        static let floating = Lift(near: Shadow(y: 4, blur: 10, light: .init(hex: 0x3C301C, alpha: 0.08), dark: .init(hex: 0, alpha: 0.35)),
                                   far: Shadow(y: 24, blur: 60, light: .init(hex: 0x3C301C, alpha: 0.18), dark: .init(hex: 0, alpha: 0.5)),
                                   hair: DT.hairFloating, nearDark: Shadow(y: 6, blur: 14, light: .clear, dark: .init(hex: 0, alpha: 0.35)),
                                   farDark: Shadow(y: 28, blur: 70, light: .clear, dark: .init(hex: 0, alpha: 0.5)))

        private let nearDark, farDark: Shadow?
        private init(near: Shadow, far: Shadow, hair: NSColor, nearDark: Shadow? = nil, farDark: Shadow? = nil) {
            self.near = near; self.far = far; self.hair = hair; self.nearDark = nearDark; self.farDark = farDark
        }
        /// The two shadows for a theme, near first.
        func shadows(dark: Bool) -> [(y: CGFloat, blur: CGFloat, color: NSColor)] {
            let n = dark ? nearDark ?? near : near, f = dark ? farDark ?? far : far
            return [(n.y, n.blur, dark ? n.dark : n.light), (f.y, f.blur, dark ? f.dark : f.light)]
        }
        /// Room the shadows need around the paper when they are drawn instead of composited.
        static let room: CGFloat = 100
    }
}
