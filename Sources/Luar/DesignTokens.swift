import AppKit
import CoreText
import SwiftUI

/// The terminal window's look (spec 4, "Visual direction"): the Claude desktop app's Code tab, warm and
/// quiet. Values are the token table from the spec (bg-000…300, text-000/300/500, ~15% hairlines, clay,
/// link blue). Colours are dynamic NSColors, so anything drawn in draw(_:) picks the right variant for the
/// view's effective appearance by itself. Fonts are the system's own: SF Pro, SF Mono, and New York for
/// the occasional large title (never Anthropic's fonts).
///
/// Two looks (Look.swift). Every name picks its value once, when it is first used: `look(the old one's, paper's)`. Paper's
/// values, and the names only paper has (desk, sheet, ink, needs, add, cut …), are in DesignTokensPaper.swift.
enum DT {
    static func look<T>(_ old: @autoclosure () -> T, _ paper: @autoclosure () -> T) -> T { Look.paper ? paper() : old() }

    // MARK: Surfaces

    /// bg-100: window, main area, terminal card.
    static let bg = look(pair(0x262624, 0xFAF9F5), sheet)
    /// bg-000: cards, inputs, the launcher and inspector cards.
    static let panel = look(pair(0x30302E, 0xFFFFFF), pop)
    /// bg-200: raised areas and hover fills on bg-100.
    static let raised = look(pair(0x1F1E1D, 0xF5F4ED), sheet2)
    /// bg-200: the session sidebar, like the Claude app's.
    static let sidebar = look(pair(0x1F1E1D, 0xF5F4ED), desk)
    /// bg-300: the deepest well (code blocks, tracks).
    static let deepest = look(pair(0x141413, 0xF0EEE6), sheet2)
    /// bg-000: input fields and small chips.
    static let chip = look(pair(0x30302E, 0xFFFFFF), pop)

    // MARK: Lines

    /// Hairline: #1F1E1D / #DEDCD1 at ~15%.
    static let line = look(alphaPair(0xDEDCD1, 0.15, 0x1F1E1D, 0.15), rule)
    /// A slightly stronger hairline for outlines that must read on any surface.
    static let line2 = look(alphaPair(0xDEDCD1, 0.24, 0x1F1E1D, 0.24), slipHair)

    // MARK: Text

    /// text-000.
    static let text = look(pair(0xFAF9F5, 0x141413), ink)
    /// text-300.
    static let textSecondary = look(pair(0xC2C0B6, 0x3D3D3A), ink2)
    /// text-500.
    static let muted = look(pair(0x9C9A92, 0x73726C), ink3)

    // MARK: Buttons and fills

    /// Primary button: ink on paper, like the Claude app (text-000 fill, bg-000 label).
    static let primaryBg = look(pair(0xFAF9F5, 0x141413), ink)
    static let primaryFg = look(pair(0x1F1E1D, 0xFFFFFF), sheet)
    /// Selected row: a subtle ink wash, no border (the Claude app's sidebar).
    static let sel = Wash.selected.color
    /// Hovered row: half of the selection wash.
    static let hover = Wash.hover.color

    // MARK: Accent and status

    /// Brand accent (clay), both themes. On paper: ink, because its accent (`needs`) only ever says "this wants you".
    static let accent = look(NSColor(hex: 0xD97757), ink)
    /// Links and focus rings.
    static let link = look(NSColor(hex: 0x2C84DB), ink)
    static let focus = look(NSColor(hex: 0x2C84DB), ink)
    /// Waiting for you: the link blue.
    static let waiting = look(NSColor(hex: 0x2C84DB), needsDot)
    // Luar tells states apart by shape (lanterns, signs), so working and done are ink; green and red stay in code
    // (`add`, `cut`), and red elsewhere only on a button that destroys.
    /// Working: a warm amber that sits with clay.
    static let working = look(pair(0xE3A34B, 0xB86E0F), ink2)
    /// Done / added: a muted sage green.
    static let ok = look(pair(0x8DBF78, 0x4A8A42), ink2)
    /// Danger / removed.
    static let del = look(pair(0xDD5353, 0xB53333), cut)
    static let danger = look(pair(0xDD5353, 0xB53333), paper(\.danger))

    /// The terminal card: bg-100 in each theme (light terminal in light mode).
    static let termBg = look(pair(0x262624, 0xFAF9F5), sheet)
    /// Ink on the coloured account avatars and the accent tile, in both themes.
    static let onColor = look(NSColor(hex: 0x141413), NSColor(hex: 0x1B1A17))
    /// The launcher's backdrop over the window.
    static let scrim = look(NSColor(name: nil) { isDark($0) ? NSColor(hex: 0x0B0B0A, alpha: 0.5) : NSColor(hex: 0x141413, alpha: 0.18) }, paper(\.scrim))

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private static func pair(_ dark: UInt32, _ light: UInt32) -> NSColor {
        let d = NSColor(hex: dark), l = NSColor(hex: light)
        return NSColor(name: nil) { isDark($0) ? d : l }
    }

    private static func alphaPair(_ dark: UInt32, _ da: CGFloat, _ light: UInt32, _ la: CGFloat) -> NSColor {
        let d = NSColor(hex: dark, alpha: da), l = NSColor(hex: light, alpha: la)
        return NSColor(name: nil) { isDark($0) ? d : l }
    }

    /// The menu bar's account colours, so an account looks the same in both places.
    /// The account's colour, as chosen on the Accounts page (Luar-side preference).
    static func color(for account: Account) -> NSColor {
        AccountPrefs.color(for: account)
    }

    // MARK: Fonts

    /// SF Pro.
    /// SF Pro, scaled by Settings › General › interface text size.
    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: (size * LuarSettings.uiTextSize.scale).rounded(), weight: weight)
    }

    /// SF Mono.
    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    /// New York, for the occasional large title only. Falls back to SF Pro.
    /// On paper: Iowan Old Style, for every serif title, verdict and number (Bold), and for its own voice (Roman).
    static func serif(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        if Look.paper { return iowan(size, bold: weight.rawValue >= NSFont.Weight.medium.rawValue) }
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let d = base.fontDescriptor.withDesign(.serif) else { return base }
        return NSFont(descriptor: d, size: size) ?? base
    }

    /// Kept for callers; the UI now uses system fonts only, so there is nothing to register.
    static func registerFonts() {}

    // MARK: Terminal

    /// Terminal font size: ⌘+ / ⌘− / ⌘0, shared by every tab and remembered.
    static var terminalFontSize: CGFloat {
        get { CGFloat(UserDefaults.standard.object(forKey: "terminalFontSize") as? Double ?? 13) }
        set { UserDefaults.standard.set(Double(min(terminalFontSizes.upperBound, max(terminalFontSizes.lowerBound, newValue))), forKey: "terminalFontSize") }
    }
    static let terminalFontSizes: ClosedRange<CGFloat> = 9...28

    /// SF Mono on bg-100, with a 16-colour palette tuned to the warm neutrals. Light: every colour holds
    /// at least ~4.5:1 on #FAF9F5 (white is a mid grey, as in most light themes, so text drawn in it stays
    /// visible); bright black is text-500 so dim text reads like the app's muted text. Dark: soft,
    /// slightly warm hues on #262624, bright black is text-500 again.
    static func terminalTheme(dark: Bool) -> TerminalTheme {
        if Look.paper { return paperTerminal(dark: dark) }
        let hex: [UInt32] = dark
            ? [0x3A3936, 0xE5615C, 0x8DBF78, 0xE3A34B, 0x62A4E8, 0xC08AD6, 0x63BBBE, 0xC2C0B6,
               0x9C9A92, 0xF07E78, 0xA6D493, 0xF0C47C, 0x86BAF0, 0xD5A8E6, 0x88D2D4, 0xFAF9F5]
            : [0x2B2A27, 0xB53333, 0x3B7A34, 0x9A600B, 0x2369B8, 0x8A4A9C, 0x1F767C, 0x5E5D58,
               0x73726C, 0xC94848, 0x4E8C45, 0xAF7414, 0x2C84DB, 0xA061B2, 0x2D8A90, 0x9C9A92]
        return TerminalTheme(
            font: mono(terminalFontSize),
            background: NSColor(hex: dark ? 0x262624 : 0xFAF9F5),
            foreground: NSColor(hex: dark ? 0xFAF9F5 : 0x141413),
            cursor: NSColor(hex: dark ? 0xFAF9F5 : 0x141413),
            selection: dark ? NSColor(hex: 0x2C84DB, alpha: 0.36) : NSColor(hex: 0x2C84DB, alpha: 0.20),
            ansi: hex.map { NSColor(hex: $0) })
    }

    /// On paper: the sheet's exact colour, so the terminal and the paper around it are one surface. The colours are
    /// today's, except those that fell under 4.5:1 on white paper (the light theme's bright ones). Two are not for
    /// text and stay below it: black on the dark sheet and bright white on the light one, which programs use as grounds.
    private static func paperTerminal(dark: Bool) -> TerminalTheme {
        let t = dark ? PaperTable.dark : PaperTable.light
        let hex: [UInt32] = dark
            ? [0x3A3936, 0xE5615C, 0x8DBF78, 0xE3A34B, 0x62A4E8, 0xC08AD6, 0x63BBBE, 0xC2BBAC,
               0xA09888, 0xF07E78, 0xA6D493, 0xF0C47C, 0x86BAF0, 0xD5A8E6, 0x88D2D4, 0xF4F0E6]
            : [0x2B2A27, 0xB53333, 0x3B7A34, 0x9A600B, 0x2369B8, 0x8A4A9C, 0x1F767C, 0x57534A,
               0x68635A, 0xC94848, 0x478240, 0x9F6A12, 0x2676C4, 0x9A5BAC, 0x297F85, 0x8B8577]
        return TerminalTheme(font: terminalFont(), background: t.sheet, foreground: t.ink, cursor: t.ink,
                             selection: t.ink.withAlphaComponent(dark ? 0.22 : 0.14), ansi: hex.map { NSColor(hex: $0) })
    }

    static func terminalTheme(for appearance: NSAppearance) -> TerminalTheme {
        terminalTheme(dark: isDark(appearance))
    }
}

// MARK: - Scales (docs/DESIGN.md)
//
// Screens use these names, never raw numbers: scripts/design-lint.sh fails the build on a raw radius,
// colour, font size or spacing value outside this file and Components*.swift.

extension DT {
    /// The 4 pt spacing grid. Nothing else is a gap, inset or padding.
    enum Space {
        static let s4: CGFloat = 4
        static let s8: CGFloat = 8
        static let s12: CGFloat = 12
        static let s16: CGFloat = 16
        static let s24: CGFloat = 24
        static let s32: CGFloat = 32
        static let s48: CGFloat = 48
        /// Optical steps, inside parts only (on paper).
        static let s2: CGFloat = 2
        static let s6: CGFloat = 6
        /// A hairline: borders and dividers only, never a gap.
        static let hairline: CGFloat = 1
    }

    /// One corner shape per role (DESIGN.md "Shape language").
    enum Radius {
        /// Keycaps, file-status letter badges, checkboxes: anything under 20 pt tall.
        static let small: CGFloat = look(4, tile)
        /// On paper: key caps, checkboxes, icon buttons in rows.
        static let tile: CGFloat = 6
        /// Buttons, text and search fields, icon buttons, row and menu-row washes, segmented tracks.
        static let control: CGFloat = 8
        /// Cards, terminal panes, popovers, menus, sheets, toasts, banners.
        static let card: CGFloat = 12
        /// On paper: sheets, the window's papers, the prompt box. Menus, toasts and questions are `card`.
        static let sheet: CGFloat = look(12, 16)
        /// Heatmap cells and chart bars.
        static let mark: CGFloat = 2
        /// Chips, counters, progress bars, toggle tracks: half the height.
        static func pill(_ height: CGFloat) -> CGFloat { height / 2 }
        /// A shape nested inside another with `inset` padding keeps the corners parallel
        /// (segmented thumb: control − 2 = 6). The only way a derived radius may appear.
        static func concentric(_ outer: CGFloat, inset: CGFloat) -> CGFloat { max(0, outer - inset) }
    }

    /// Fixed component heights and sizes.
    enum Size {
        /// Sidebar rows, panel rows, menu rows: one height everywhere.
        static var row: CGFloat { Look.paper ? step(26, 28, 30) : 32 }
        /// A line on a page, and a row with two lines.
        static var rowTall: CGFloat { step(34, 36, 38) }
        static var rowDouble: CGFloat { Look.paper ? step(44, 48, 52) : 48 }
        /// Buttons and text fields.
        static var control: CGFloat { Look.paper ? step(26, 28, 30) : 28 }
        /// The arrow in front of something that folds.
        static let fold: CGFloat = 12
        /// A control inside a row, and a section label.
        static var controlInRow: CGFloat { step(22, 24, 26) }
        /// Text fields: as high as buttons today, a step higher on paper.
        static var field: CGFloat { Look.paper ? step(30, 32, 34) : 28 }
        /// Toolbar icon buttons (square).
        static var iconButton: CGFloat { Look.paper ? step(26, 28, 30) : 28 }
        /// Icon buttons inside a row (square).
        static var iconButtonInRow: CGFloat { Look.paper ? step(22, 24, 26) : 24 }
        static let chip: CGFloat = look(22, 20)
        static let counter: CGFloat = 16
        static let keyCap: CGFloat = 18
        static var sectionHeader: CGFloat { Look.paper ? step(22, 24, 26) : 28 }
        static let paneHeader: CGFloat = 32
        static let headerBar: CGFloat = 52
        static let progress: CGFloat = 4
        static let toggleWidth: CGFloat = look(32, 34)
        static let toggleHeight: CGFloat = look(18, 20)
        static let checkbox: CGFloat = 16
        /// The leading slot of a row (icon, dot or avatar sits centred in it). Luar's holds a 20 pt drawing or ring.
        static let leadingSlot: CGFloat = look(16, 20)
        /// The leading slot of a menu row and a pane header.
        static let menuSlot: CGFloat = 16
        /// A session's lantern in a row, and the small one in pills.
        static let lantern: CGFloat = 18
        static let lanternSmall: CGFloat = 12
        /// The label column of a property row.
        static let propertyKey: CGFloat = 112
        static let statusDot: CGFloat = 8
        /// Avatars: in rows and chips, in headers and menus, on cards.
        static let avatarSmall: CGFloat = 16
        static let avatar: CGFloat = 20
        static let avatarLarge: CGFloat = 28
        static let focusRing: CGFloat = 2
    }

    /// The type scale: five sizes, three weights (regular, medium, semibold), plus SF Mono.
    /// `DT.font(.body)`; sizes follow Settings › interface text size.
    enum TextStyle {
        /// 11: counters, keycaps, chart axes.
        case caption
        /// 12: secondary row text, chips, section headers, metadata.
        case footnote
        /// 13: rows, buttons, fields, paragraphs. The default.
        case body
        /// 15: card and sheet section titles.
        case headline
        /// 22: page and sheet titles, big numbers. On paper: 28.
        case title
        /// SF Mono 12: code, paths in code context, diff lines.
        case mono
        /// SF Mono 11: small code labels.
        case monoCaption

        var size: CGFloat {
            if Look.paper { return paperSize }
            switch self {
            case .caption, .monoCaption: return 11
            case .footnote, .mono: return 12
            case .body: return 13
            case .headline: return 15
            case .title: return 22
            }
        }
        var isMono: Bool { self == .mono || self == .monoCaption }
        /// Luar's sizes have their own value per interface size (`step`), so nothing scales them again.
        private var paperSize: CGFloat {
            switch self {
            case .caption, .monoCaption: return step(11, 11, 12)
            case .footnote, .mono: return step(11, 12, 13)
            case .body: return step(12, 13, 14)
            case .headline: return step(14, 15, 17)
            case .title: return 28
            }
        }
    }

    /// A type-scale font. Weights other than regular, medium and semibold are not part of the scale.
    static func font(_ style: TextStyle, _ weight: NSFont.Weight = .regular) -> NSFont {
        if Look.paper { return style.isMono ? mono(style.size, weight) : .systemFont(ofSize: style.size, weight: weight) }
        return style.isMono ? mono((style.size * LuarSettings.uiTextSize.scale).rounded(), weight) : font(style.size, weight)
    }

    /// The type-scale font with tabular (fixed-width) digits, for numbers that tick: ages, elapsed times,
    /// counts, percentages (spec 9b.7, "Stable layout"). Cached: rows draw it on every redraw.
    static func tabular(_ style: TextStyle, _ weight: NSFont.Weight = .regular) -> NSFont {
        let base = font(style, weight)
        if style.isMono { return base }
        let key = "\(base.pointSize)-\(weight.rawValue)"
        if let f = tabularCache[key] { return f }
        let d = base.fontDescriptor.addingAttributes([
            .featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]],
        ])
        let f = NSFont(descriptor: d, size: base.pointSize) ?? base
        tabularCache[key] = f
        return f
    }
    nonisolated(unsafe) private static var tabularCache: [String: NSFont] = [:]

    /// New York for page and sheet titles (the only serif use).
    static func titleSerif(_ weight: NSFont.Weight = .medium) -> NSFont {
        if Look.paper { return verdict() }
        return serif((TextStyle.title.size * LuarSettings.uiTextSize.scale).rounded(), weight)
    }

    /// SF Symbols: one point size and weight per context.
    enum Icon {
        /// Leading icons in sidebar, panel and menu rows.
        static let row = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        /// Icon buttons in toolbars, pane headers and the tab strip.
        static let toolbar = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        /// Menu rows (MMenuRow).
        static let menu = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        /// Inside chips, buttons and fields.
        static let inline = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        /// Empty states.
        static let hero = NSImage.SymbolConfiguration(pointSize: 22, weight: .light)

        /// Luar's icons are drawings on a 16 grid (ComponentsIcons.swift): their size where a screen asks with one of
        /// the configurations above.
        static func points(_ config: NSImage.SymbolConfiguration) -> CGFloat {
            config === inline ? 14 : config === hero ? 28 : 16
        }

        static func image(_ name: String, _ config: NSImage.SymbolConfiguration, label: String? = nil) -> NSImage? {
            if Look.paper, let drawn = MIcon.template(name, size: points(config), label: label) { return drawn }
            return NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(config)
        }
    }

    /// Two elevations. Flat: fill + hairline. Pop-up: panel fill, line2 border and this one shadow.
    enum Elevation {
        case flat, popup

        /// The single pop-up shadow (menus, popovers, sheets, toasts). Drawn with NSShadow in draw(_:),
        /// so the view drawing it needs `popupMargin` of room around the card.
        static func popupShadow(dark: Bool) -> NSShadow {
            let s = NSShadow()
            s.shadowColor = NSColor(hex: 0x000000, alpha: dark ? 0.45 : 0.14)
            s.shadowBlurRadius = 24
            s.shadowOffset = NSSize(width: 0, height: -8)
            return s
        }
        static let popupMargin: CGFloat = look(32, Lift.room)
    }

    // MARK: State colours (derived from text-000, both themes)

    /// Pressed rows and buttons: a stronger ink wash than `sel`.
    static let pressed = Wash.pressed.color
    /// Chips, counters, segmented tracks, progress tracks: a quiet ink wash that reads on every surface.
    static let wash = look(alphaWash(0.075, 0.06), press)
    /// Accent-tinted fills (Default / Primary chips) and danger-tinted fills.
    static let accentWash = look(NSColor(hex: 0xD97757, alpha: 0.14), press)
    static let dangerWash = look(NSColor(name: nil) { isDark($0) ? NSColor(hex: 0xDD5353, alpha: 0.16) : NSColor(hex: 0xB53333, alpha: 0.10) }, cutSoft)
    /// Heatmap and chart intensity, level 0 (empty) to 4: clay over the theme's surface.
    static let heat: [NSColor] = Look.paper ? (0..<5).map { i in NSColor(name: nil) { (isDark($0) ? PaperTable.dark : .light).heat[i] } } : [line] + [0.24, 0.45, 0.68, 0.95].map { a in
        NSColor(name: nil) { ap in
            let base = isDark(ap) ? NSColor(hex: 0x262624) : NSColor(hex: 0xFAF9F5)
            return base.blended(withFraction: a, of: NSColor(hex: 0xD97757)) ?? NSColor(hex: 0xD97757)
        }
    }
    /// Toggle knob and anything that stays white in both themes (bg-000 light).
    static let knob = look(NSColor(hex: 0xFFFFFF), sheet)
    /// Disabled controls draw at this opacity.
    static let disabledAlpha: CGFloat = look(0.4, 0.42)

    private static func alphaWash(_ dark: CGFloat, _ light: CGFloat) -> NSColor {
        let d = NSColor(hex: 0xFAF9F5, alpha: dark), l = NSColor(hex: 0x141413, alpha: light)
        return NSColor(name: nil) { isDark($0) ? d : l }
    }

    /// The interaction washes as an ink and an opacity, so a component's wash layer can fade between
    /// states by animating opacity alone (DESIGN.md "Motion"). `color` is the same wash as one dynamic
    /// colour, for draw(_:) (off-screen renders, and the tokens above).
    enum Wash {
        case hover, selected, pressed
        /// On the primary (ink) button: the paper colour over the fill, so hover and press lighten it
        /// the way the old 90% / 80% fill did.
        case primaryHover, primaryPressed
        /// Luar's quiet button has a ground of its own; these lie over it. `askHover`: ink over a red button.
        case quietHover, quietPressed, askHover

        /// text-000 for the neutral washes, the primary label colour on the primary button.
        var ink: NSColor { self == .primaryHover || self == .primaryPressed ? DT.primaryFg : DT.text }

        func opacity(dark: Bool) -> CGFloat {
            if Look.paper { return paperOpacity(dark) }
            switch self {
            case .hover: return dark ? 0.04 : 0.035
            case .selected: return dark ? 0.075 : 0.065
            case .pressed: return dark ? 0.11 : 0.10
            case .primaryHover: return 0.1
            case .primaryPressed: return 0.2
            case .quietHover, .askHover: return Wash.hover.opacity(dark: dark)
            case .quietPressed: return Wash.pressed.opacity(dark: dark)
            }
        }

        /// The prototype's grounds: hover, press, and a button's own press (ink at 14%). Over a ground that is
        /// already there, only what is missing.
        private func paperOpacity(_ dark: Bool) -> CGFloat {
            let loud = HighContrast.on
            let hover: CGFloat = loud ? 0.09 : dark ? 0.055 : 0.045, press: CGFloat = loud ? 0.16 : dark ? 0.10 : 0.08, deep: CGFloat = loud ? 0.24 : 0.14
            switch self {
            case .hover: return hover
            case .selected, .pressed: return press
            case .quietHover: return 1 - (1 - press) / (1 - hover)
            case .quietPressed: return 1 - (1 - deep) / (1 - hover)
            case .primaryHover: return 0.16
            case .primaryPressed: return 0.26
            case .askHover: return 0.12
            }
        }

        /// The ink's two values (text-000, or the primary label), as in `text` and `primaryFg`.
        private func inkHex(dark: Bool) -> UInt32 {
            switch self {
            case .primaryHover, .primaryPressed: return dark ? 0x1F1E1D : 0xFFFFFF
            default: return dark ? 0xFAF9F5 : 0x141413
            }
        }

        var color: NSColor {
            if Look.paper {
                return NSColor(name: nil) { ap in
                    let dark = DT.isDark(ap), t = dark ? PaperTable.dark : .light
                    return (self == .primaryHover || self == .primaryPressed ? t.sheet : t.ink).withAlphaComponent(opacity(dark: dark))
                }
            }
            let d = NSColor(hex: inkHex(dark: true), alpha: opacity(dark: true))
            let l = NSColor(hex: inkHex(dark: false), alpha: opacity(dark: false))
            return NSColor(name: nil) { DT.isDark($0) ? d : l }
        }
    }
}

// MARK: - Motion (spec 9b.7, docs/DESIGN.md "Motion")
//
// Motion answers the user or a state change, is short, runs on Core Animation (opacity and transform), and
// never runs at idle. These are the only durations, curves and distances; MMotion (ComponentsMotion.swift)
// applies them and honours Reduce Motion. scripts/design-lint.sh flags ad hoc ones elsewhere.

extension DT {
    enum Motion {
        /// 80 ms: hover wash in, press in.
        static let fast: TimeInterval = look(0.08, 0.12)
        /// 120 ms: hover wash out, pop-ups and toasts out, rows leaving.
        static let quick: TimeInterval = 0.12
        /// 160 ms: toggle knob, segmented thumb, tab indicator, status crossfades, rows arriving and moving.
        static let slide: TimeInterval = look(0.16, 0.18)
        /// 180 ms: sheets, popovers, menus and toasts in.
        static let enter: TimeInterval = 0.18
        /// Panels and the sidebar sliding and resizing: 220 ms today, a spring in the new look.
        static let panel: TimeInterval = look(0.22, 0.34)
        /// The sidebar folding and unfolding, with all that goes along: long enough to see the sheet travel over it, and with
        /// a softer start (`Travel.softly`). At 0.34 it had gone half its way after four pictures and read as a cut.
        static let fold: TimeInterval = 0.48
        /// Words that go under the sheet's edge on the way: how long they are seen going, and evenly, not at once.
        static let covered: TimeInterval = fold * 0.6
        static let covering = CAMediaTimingFunction(name: .easeInEaseOut)

        // On paper (docs/redesign/HANDOVER.md, "Motion as built"). Whatever changes its place or size does it on the one spring
        // of ComponentsTravel.swift. Its times are until it stands; one sees it arrive at three quarters of that.

        /// A sheet out of its control, and back into it, which is clearly quicker: what one is done with shouldn't be waited
        /// for. A short way takes a fifth less.
        static let sheet: TimeInterval = 0.40
        static let sheetOut: TimeInterval = 0.34
        /// How much sooner than its size a sheet's place gets there as it opens. As it closes the place is behind, by
        /// `leadOut`: a size that hurried ahead at that speed would leap, more than a fifth of its way in one frame.
        static let lead: CGFloat = 1.2
        static let leadOut: CGFloat = 1.1
        /// The control giving a little as its sheet lands in it (to `pressScaleIcon` and back).
        static let lands: TimeInterval = 0.20
        /// A sheet asked for by a key, both ways: people who use keys want no show.
        static let key: TimeInterval = 0.16
        /// Where it starts from then.
        static let keyScale: CGFloat = 0.98
        /// How much of the way to its control a sheet is solid from; before that it comes out of nothing.
        static let solid = 0.22
        /// The second card of ⌘K over the first.
        static let step: TimeInterval = 0.28
        /// A sheet that takes another height.
        static let resize: TimeInterval = 0.28
        /// The painted scroll of Settings turned to another page.
        static let page: TimeInterval = 0.36
        /// A menu, a question, the menu bar's card, and how small they start.
        static let menu: TimeInterval = 0.22
        static let menuOut: TimeInterval = 0.2
        static let menuScale: CGFloat = 0.92
        /// A notice, and the others making room for it.
        static let notice: TimeInterval = 0.36
        static let noticeOut: TimeInterval = 0.28
        /// Another pass, and one that turns over.
        #if DEBUG
        static var pass: TimeInterval { 0.36 * FilmPace.slow }
        #else
        static let pass: TimeInterval = 0.36
        #endif

        /// The press on a button (`pressScale`), down and back. Hover is `fast`, most small changes `slide`.
        static let press: TimeInterval = 0.10
        static let release: TimeInterval = 0.18
        /// How far a pressed button and icon button shrink.
        static let pressScale: CGFloat = 0.97
        /// The most a control gives under the finger, in points. By its scale alone a wide button gave 3.4 and went two of them
        /// from one picture to the next.
        static let pressMost: CGFloat = 2.5
        static let pressScaleIcon: CGFloat = 0.94
        /// The tooltip going to the next button.
        static let tip: TimeInterval = 0.2
        /// How long the pointer rests before the first tooltip, and how soon after one the next comes at once.
        static let tipWait: TimeInterval = 0.5
        /// How long a reason stands that nobody points at.
        static let tipSaid: TimeInterval = 3
        static let tipStays: TimeInterval = 0.3
        /// How long a tooltip survives the gap between two buttons.
        static let tipGap: TimeInterval = 0.13
        /// A row to its new place.
        static let move: TimeInterval = 0.28
        /// How long a new row waits while the others make room for it.
        static let makeRoom: TimeInterval = 0.06
        /// A tab's ground, a ring.
        static let slow: TimeInterval = 0.26
        /// A pill opening; a row to another group, a sheet becoming a page.
        static let open: TimeInterval = 0.3
        static let make: TimeInterval = 0.36
        /// One list going aside for another (Projects and Inbox), and the choice above them with it. `soft`: its curve, near to
        /// the spring's, for a transition of Core Animation's that takes no spring.
        static let turn: TimeInterval = 0.28
        static let soft = CAMediaTimingFunction(controlPoints: 0.35, 0.05, 0.1, 1)

        /// How far a sheet or toast rises as it fades in.
        static let rise: CGFloat = 8
        /// How far a popover or menu travels from its anchor as it fades in.
        static let nudge: CGFloat = 4
        /// How long an inline confirmation (the check mark after Copy) stays before it settles back.
        static let confirmHold: TimeInterval = 1

        /// The standard ease-out: quick start, long gentle settle. Everything that enters or changes state.
        static let standard = look(CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1), CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1))
        /// The exit: gathers speed as it leaves, so dismissals feel quicker than arrivals.
        static let exit = look(CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1), standard)

        /// A critically damped spring (damping = 2·√(stiffness·mass), no overshoot): visibly settled in
        /// about 160 ms. Thumbs and knobs that slide between positions.
        struct Spring { let mass: CGFloat; let stiffness: CGFloat; let damping: CGFloat }
        static let spring = Spring(mass: 1, stiffness: 1600, damping: 80)
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

// MARK: - SwiftUI bridge (menu bar popover, Full Disk Access card)

extension DT {
    /// A DT colour for SwiftUI; dynamic, so it follows the view's colour scheme.
    static func color(_ c: NSColor) -> Color { Color(nsColor: c) }

    /// A type-scale font for SwiftUI.
    static func swiftFont(_ style: TextStyle, _ weight: Font.Weight = .regular) -> Font {
        let size = Look.paper ? style.size : (style.size * LuarSettings.uiTextSize.scale).rounded()
        return style.isMono ? .system(size: size, weight: weight, design: .monospaced) : .system(size: size, weight: weight)
    }

    /// New York at the title size, for SwiftUI.
    static func swiftTitle(_ weight: Font.Weight = .medium) -> Font {
        if Look.paper { return Font(verdict() as CTFont) }
        return .system(size: (TextStyle.title.size * LuarSettings.uiTextSize.scale).rounded(), weight: weight, design: .serif)
    }
}
