import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Warm paper, ink and clay — resolved per color scheme and handed down through the environment.
struct Theme {
    let dark: Bool

    var bg: Color { Color(hex: dark ? 0x1F1E1D : 0xF0EEE6) }
    var card: Color { Color(hex: dark ? 0x2A2927 : 0xFAF9F5) }
    var rule: Color { Color(hex: dark ? 0x3B3A37 : 0xE0DCD0) }
    var ink: Color { Color(hex: dark ? 0xF0EEE6 : 0x141413) }
    var soft: Color { Color(hex: dark ? 0xA8A59B : 0x6B6962) }
    var faint: Color { Color(hex: dark ? 0x75736B : 0x9E9B91) }
    var track: Color { Color(hex: dark ? 0x353430 : 0xE8E5DB) }
    var sunk: Color { Color(hex: dark ? 0x232220 : 0xF0EEE6) }
    var olive: Color { Color(hex: dark ? 0xA3B585 : 0x5F7148) }

    func severity(_ pct: Double) -> Color {
        if pct >= 85 { return Color(hex: dark ? 0xE5735F : 0xBF4A38) }
        if pct >= 60 { return Color(hex: 0xD97757) }
        return ink
    }

    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme(dark: false)
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

struct ThemeRoot: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.environment(\.theme, Theme(dark: scheme == .dark))
    }
}

struct Palette: Hashable {
    let accent: Color
    let pale: Color

    static let all: [Palette] = [
        Palette(accent: Color(hex: 0xD97757), pale: Color(hex: 0xF3DDD2)), // clay
        Palette(accent: Color(hex: 0x6A9BCC), pale: Color(hex: 0xD8E5F1)), // sky
        Palette(accent: Color(hex: 0x8A9A5B), pale: Color(hex: 0xE1E6D2)), // olive
        Palette(accent: Color(hex: 0xC46686), pale: Color(hex: 0xF1D7E0)), // fig
        Palette(accent: Color(hex: 0x9590C9), pale: Color(hex: 0xE2E0F1)), // heather
        Palette(accent: Color(hex: 0xD4A27F), pale: Color(hex: 0xF3E5D8)), // kraft
    ]
}
