import AppKit

/// What the Markdown page of the new look needs beside the names both looks share (Resources/Markdown/paper.css).
@MainActor enum PreviewInk {
    /// The page lies on the panel's sheet, so `panel` and `bg` are the sheet's colour here, not a card's.
    static func colours(dark: Bool) -> [String: NSColor] {
        [
            "bg": DT.sheet, "panel": DT.sheet, "paper": DT.sheet, "on-accent": DT.sheet, "well": DT.sheet2, "desk2": DT.desk2, "tick": DT.tick,
            "ink4": DT.ink4, "press": DT.press, "outline": DT.outline, "add-soft": DT.addSoft, "cut-soft": DT.cutSoft, "a": DT.danger,
            // tokens.css, --hill-sun: the peach of the evening, in both themes
            "sun": NSColor(cgColor: ArtColours.of(dark: dark).duskSun) ?? DT.sheet2,
        ]
    }

    /// Rendered Markdown keeps a scale of its own (ui.css, --t-read and --t-sub), a step down or up with the interface.
    static var sizes: [String: String] {
        func px(_ small: CGFloat, _ standard: CGFloat, _ large: CGFloat) -> String { "\(Int(DT.step(small, standard, large)))px" }
        return ["--fs-read": px(13, 14, 15), "--lh-read": px(21, 23, 25), "--fs-sub": px(16, 17, 19), "--lh-sub": px(23, 24, 26),
                "--lh-body": px(17, 18, 19), "--lh-mono": px(17, 18, 20)]
    }

    /// The painted paper under a note, once per theme, as a CSS image. The page may not read the art's own folder, and a
    /// picture this small travels with the colours.
    static func notePaper(dark: Bool) -> String {
        if let p = papers[dark] { return p }
        let size = CGSize(width: 704, height: 160)
        let image = ArtCanvas.image(size, scale: 2, opaque: true) { Strip.paintPaper("note", in: CGRect(origin: .zero, size: size), dark: dark, $0) }
        let data = image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.92]) }
        let css = data.map { "url(\"data:image/jpeg;base64,\($0.base64EncodedString())\")" } ?? "none"
        papers[dark] = css
        return css
    }
    private static var papers: [Bool: String] = [:]
}
