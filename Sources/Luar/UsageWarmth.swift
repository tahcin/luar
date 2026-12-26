import AppKit

// The colour of a plan's meters: calm ink while there is plenty, warmer as it fills, a clear red when it is used up.
// One function decides it for every ring, bar and lone number (docs/redesign/HANDOVER.md, "Usage in colour").
//
//   - What names a window or a number goes by that share. A ring stands for its account, so it goes by the tighter of the five
//     hours and the week; its arc stays the five hours.
//   - It goes by what is used, never by the forecast: that has the notch in the ring and its own words.
//   - It is never the only sign: the arc, the number and what VoiceOver says tell the same.
//   - The accent is not on this way. It says that something wants you.
//   - To a red-blind eye the red is nearly ink, so a ring's arc also grows a little thicker towards its end (`weight`).
enum UsageWarmth {
    /// Up to the first it is ink; at the others it has reached amber, clay and red.
    static let steps: [Double] = [0.60, 0.75, 0.86, 0.95]
    /// From here on a week that holds the account back is told where its bar isn't shown.
    static let tells = 0.75

    static func colour(_ used: Double, dark: Bool, loud: Bool = HighContrast.on) -> CGColor {
        let t = dark ? PaperTable.dark : .light
        return blend(used, [loud ? t.ink : t.ink2] + t.warm)
    }
    /// The same for words: a little nearer to the ink, for 4.5:1.
    static func wordColour(_ used: Double, dark: Bool, from calm: NSColor? = nil) -> CGColor {
        let t = dark ? PaperTable.dark : .light
        return blend(used, [calm ?? t.ink2] + t.warm.map { NSColor(cgColor: mix($0.cgColor, t.ink.cgColor, 0.3)) ?? $0 })
    }
    static func ink(_ used: Double) -> NSColor { NSColor(name: nil) { NSColor(cgColor: colour(used, dark: DT.isDark($0))) ?? .labelColor } }
    static func words(_ used: Double) -> NSColor { NSColor(name: nil) { NSColor(cgColor: wordColour(used, dark: DT.isDark($0))) ?? .labelColor } }

    /// How many times its width a ring's arc has: a quarter more from 95% on.
    static func weight(_ used: Double) -> Double { 1 + 0.25 * Travel.ease(used, 0.86, 0.95) }

    /// The week is what holds the account back, by enough to be seen.
    static func isWeek(used: Double?, tight: Double?) -> Bool { tight.map { $0 >= tells && $0 > (used ?? 0) + 0.05 } ?? false }
    /// Then a short arc is red: "20% of 5 hours, 96% of the week". nil: the arc says it itself.
    static func why(used: Double?, tight: Double?) -> String? {
        guard isWeek(used: used, tight: tight), let tight else { return nil }
        let week = "\(PlanShare.whole(tight * 100))% of the week"
        return used.map { $0 < 0 ? week : "\(PlanShare.whole($0 * 100))% of 5 hours, " + week } ?? week
    }

    /// The tighter of the five hours and the week, 0 to 1; nil while nothing is known.
    static func tight(_ usage: Usage?, now: Date = Date()) -> Double? { StartAccount.left(usage, now: now).map { 1 - Double($0) / 100 } }

    // MARK: Between two colours

    private static func blend(_ used: Double, _ way: [NSColor]) -> CGColor {
        guard let i = steps.lastIndex(where: { used > $0 }) else { return way[0].cgColor }
        guard i + 1 < way.count else { return way[way.count - 1].cgColor }
        return mix(way[i].cgColor, way[i + 1].cgColor, (used - steps[i]) / (steps[i + 1] - steps[i]))
    }
    /// As the eye goes from one to the other (Oklab). In plain red, green and blue the middle turns muddy.
    private static func mix(_ a: CGColor, _ b: CGColor, _ t: Double) -> CGColor {
        let x = lab(a), y = lab(b), k = min(1, max(0, t))
        return colour(lab: (0..<3).map { x[$0] + (y[$0] - x[$0]) * k })
    }
    private static func lab(_ c: CGColor) -> [Double] {
        let v = (c.converted(to: ArtCanvas.space, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]).map { c -> Double in
            let x = Double(c)
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let l = cbrt(0.4122214708 * v[0] + 0.5363325363 * v[1] + 0.0514459929 * v[2])
        let m = cbrt(0.2119034982 * v[0] + 0.6806995451 * v[1] + 0.1073969566 * v[2])
        let s = cbrt(0.0883024619 * v[0] + 0.2817188376 * v[1] + 0.6299787005 * v[2])
        return [0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s]
    }
    private static func colour(lab c: [Double]) -> CGColor {
        let l = pow(c[0] + 0.3963377774 * c[1] + 0.2158037573 * c[2], 3)
        let m = pow(c[0] - 0.1055613458 * c[1] - 0.0638541728 * c[2], 3)
        let s = pow(c[0] - 0.0894841775 * c[1] - 1.2914855480 * c[2], 3)
        func out(_ x: Double) -> CGFloat {
            let v = min(1, max(0, x))
            return CGFloat(v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055)
        }
        return CGColor(srgbRed: out(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                       green: out(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                       blue: out(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), alpha: 1)
    }
}
