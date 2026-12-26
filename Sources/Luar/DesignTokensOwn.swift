import AppKit

// The eight colours a project or an account can have of its own (tokens.css, `--own-…`): a small dot, and only while the
// person asked for them in Settings. Which one belongs to what is in OwnColour.swift.
extension DT {
    static let ownNames = ["clay", "sun", "moss", "sea", "sky", "iris", "rose", "stone"]
    private static let ownLight: [UInt32] = [0x8C6A56, 0xA98F3F, 0x7A945E, 0x578F89, 0x6488B2, 0x867AB6, 0xAD6881, 0x857F71]
    private static let ownDark: [UInt32] = [0xB08D78, 0xC4AC62, 0x9BB381, 0x7FB0AA, 0x8FAED3, 0xAAA0D2, 0xCB8FA4, 0xA59E8F]

    static func own(_ name: String, dark: Bool) -> CGColor {
        NSColor(hex: (dark ? ownDark : ownLight)[ownNames.firstIndex(of: name) ?? 0]).cgColor
    }
    static func own(_ name: String) -> NSColor {
        NSColor(name: nil) { NSColor(cgColor: own(name, dark: isDark($0))) ?? .clear }
    }

    /// The quiet column beside a sheet's page (sheets.css, `--quiet`): a step down from the sheet in both themes.
    static let quietSide = NSColor(name: nil) { isDark($0) ? PaperTable.dark.sheet : PaperTable.light.sheet2 }
    /// Small words on painted paper: a little darker than ink2, for 6.5:1 on every one of them.
    static let onScene = NSColor(name: nil) { ap in
        let t = isDark(ap) ? PaperTable.dark : .light
        return HighContrast.on ? t.ink : t.ink.blended(withFraction: 0.55, of: t.ink2) ?? t.ink
    }

    /// The terminal's face: SF Mono, or the family chosen in Settings while it is installed.
    static func terminalFont(_ size: CGFloat = terminalFontSize) -> NSFont {
        guard let family = MochiSettings.terminalFontFamily,
              let f = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size), f.familyName == family else { return mono(size) }
        return f
    }
}

extension DT.Motion {
    /// 700 ms: the highlight on what you came for goes, slowly enough to be found.
    static let found: TimeInterval = 0.7
}
