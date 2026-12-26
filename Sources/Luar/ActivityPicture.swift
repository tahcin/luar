import AppKit

// A year or month to keep or show somebody (Activity, "Save a picture"): the sentence, its numbers and the squares over the
// painted hills. Only counts are on it, no project and no account by name. It is saved where the person says, and nowhere else.

@MainActor
enum ActivityPicture {
    static let size = NSSize(width: 1200, height: 750)

    /// At twice its size, as PNG.
    static func make(title: String, line: String, numbers: [[(String, String)]], words: [String], history h: ActivityHistory, year: Int, month: Int, chosen: Bool, measure: ActivityMeasure, today: String, dark: Bool) -> Data? {
        guard let ap = NSAppearance(named: dark ? .darkAqua : .aqua) else { return nil }
        let v = Sheet(frame: NSRect(origin: .zero, size: size))
        v.appearance = ap
        v.hills = Hills.image(dark: dark)
        let head = MWords(title, font: DT.display()), under = MWords(line, font: DT.lead(), color: DT.ink2, line: 22), sign = MWords("Made with \(AppName.shown)", font: DT.font(.footnote), color: DT.ink2, align: .right)
        let grid = YearGrid(frame: .zero), x: CGFloat = 80, w = size.width - x * 2
        for s in [head, under, sign, grid] as [NSView] { v.addSubview(s) }
        var y: CGFloat = 76
        head.frame = NSRect(x: x, y: y, width: w, height: 40); y += 46
        under.frame = NSRect(x: x, y: y, width: w, height: 22); y += 50
        var nx = x
        for (n, t) in zip(numbers, words) {
            let b = BigNumber(n, t, loud: true), z = b.intrinsicContentSize
            v.addSubview(b)
            b.frame = NSRect(x: nx, y: y, width: z.width, height: z.height)
            nx += z.width + DT.Space.s48
        }
        y += BigNumber.height + 36
        grid.frame = NSRect(x: x, y: y, width: w, height: YearGrid.height(w))
        grid.isPicture = true
        grid.show(h.days, year: year, month: month, chosen: chosen, measure: measure, open: nil, first: h.first, today: today)
        sign.frame = NSRect(x: x, y: size.height - 44, width: w, height: 16)
        v.layoutSubtreeIfNeeded()
        guard let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        r.size = size
        ap.performAsCurrentDrawingAppearance { v.cacheDisplay(in: v.bounds, to: r) }
        return r.representation(using: .png, properties: [:])
    }

    private final class Sheet: NSView {
        var hills: CGImage?
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            (NSColor(cgColor: ArtColours.of(dark: effectiveAppearance.isDarkArt).hillSky) ?? DT.sheet).setFill(); bounds.fill()
            guard let hills else { return }
            // their foot is the picture's, and they are as wide
            let h = bounds.width * CGFloat(hills.height) / CGFloat(hills.width)
            hills.drawForPreview(in: CGRect(x: 0, y: bounds.height - h * 0.86, width: bounds.width, height: h))
        }
    }
}
