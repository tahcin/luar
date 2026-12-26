import AppKit

// The folder and the tray of the sidebar's switch, looked at closely (Film.swift says how to run it). Also the check that at
// rest they are the plain drawings, in the window server's own picture.
#if DEBUG
@MainActor
enum LiveIconFilms {
    static let all: [Film.Scene] = [
        Film.Scene("side-style-icons", "The folder and the tray, six times as large and as they are, on the desk and on a painting", stage: .empty(size)) { f in
            let a = Board(painted: false), b = Board(painted: true)
            a.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height / 2)
            b.frame = NSRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2)
            for v in [a, b] { f.root.addSubview(v) }
            f.settle()
            @MainActor func pick(_ i: Int) { for v in [a, b] { v.pick(i) } }
            @MainActor func shapes(_ l: CALayer?) -> Int { (l is CAShapeLayer ? 1 : 0) + (l?.sublayers ?? []).reduce(0) { $0 + shapes($1) } }
            @MainActor func rest(_ when: String) {
                f.settle(); f.wait(0.1)
                for v in [a, b] {
                    let d = f.worst(v.alive, v.plain)
                    print("  \(when), \(v.painted ? "on a painting" : "on the desk"): the largest difference to the plain icons is \(d) of 255")
                    f.expect("\(when): the icons at rest are the plain ones", d == 0, d)
                    f.expect("\(when): nothing is left of the movement", shapes(v.layer) == 0, shapes(v.layer))
                }
            }
            rest("before anything")
            f.take("to the inbox", for: 0.45) { pick(1) }
            rest("the inbox chosen")
            f.take("and back", for: 0.45) { pick(0) }
            rest("the projects chosen")
            f.take("turned round while the sheet falls", for: 0.45, at: [(0.13, { pick(0) })]) { pick(1) }
            rest("turned round")
            pick(1); f.settle()
            f.take("turned round while the folder is open", for: 0.45, at: [(0.13, { pick(1) })]) { pick(0) }
            pick(0); f.settle()
            f.take("three times quickly", for: 0.45, at: [(0.07, { pick(0) }), (0.14, { pick(1) })]) { pick(1) }
            rest("three times quickly")
            pick(0); f.settle()
            let was = Calm.pretend
            Calm.pretend = .reduced
            f.take("Movement reduced: only the ink", for: 0.3) { pick(1) }
            Calm.pretend = was
        },
    ]
    private static let size = NSSize(width: 350, height: 352)

    /// The live switch, a plain one under it, and the live icons and the rail's button large.
    private final class Board: NSView {
        let painted: Bool
        let alive = MSegmented([.init("Projects", icon: "folder", lives: true), .init("Inbox", icon: "inbox", lives: true)])
        let plain = MSegmented([.init("Projects", icon: "folder"), .init("Inbox", icon: "inbox")])
        let rail = MIconButton("folder", label: "")
        private let large = [LiveIcon("folder", ink: DT.ink), LiveIcon("inbox"), LiveIcon("folder", ink: DT.ink)].map(Large.init)
        private lazy var picture = Hills.image(dark: effectiveAppearance.isDarkArt)
        init(painted: Bool) {
            self.painted = painted
            super.init(frame: .zero)
            rail.livesIn = ["folder", "inbox"]
            for v in [alive, plain, rail] as [NSView] + large { addSubview(v) }
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func layout() {
            super.layout()
            let z = alive.intrinsicContentSize
            // the third large one is the rail's: folder and tray in one place
            for (i, l) in large.enumerated() { l.frame = NSRect(x: 4 + CGFloat(i) * 116, y: 22, width: 104, height: 104) }
            alive.frame = NSRect(x: 12, y: 140, width: z.width, height: z.height)
            plain.frame = NSRect(x: 92, y: 140, width: z.width, height: z.height)
            rail.frame = NSRect(x: 264, y: 140, width: 28, height: 28)
        }
        override func draw(_ dirtyRect: NSRect) {
            DT.desk.setFill(); bounds.fill()
            guard painted, let picture, let c = NSGraphicsContext.current?.cgContext else { return }
            c.saveGState(); c.clip(to: bounds); c.setAlpha(1)
            picture.drawForPreview(in: CGRect(x: -400, y: -470, width: 1120, height: 700))
            c.restoreGState()
        }
        func pick(_ i: Int) {
            alive.selectedIndex = i
            plain.selectedIndex = i
            large[0].icon.set(ink: i == 0 ? DT.ink : DT.ink2, i == 0 ? .plays : .rests)
            large[1].icon.set(ink: i == 1 ? DT.ink : DT.ink2, i == 1 ? .plays : .rests)
            large[2].icon.turn(into: i == 0 ? "folder" : "inbox", order: ["folder", "inbox"])
            rail.symbol = i == 0 ? "folder" : "inbox"
        }
        private final class Large: NSView {
            let icon: LiveIcon
            init(_ i: LiveIcon) { icon = i; super.init(frame: .zero); wantsLayer = true; addSubview(i) }
            required init?(coder: NSCoder) { fatalError() }
            override var isFlipped: Bool { true }
            override func layout() { super.layout(); icon.frame = NSRect(x: 0, y: 0, width: 16, height: 16); layer?.sublayerTransform = CATransform3DMakeScale(6.5, 6.5, 1) }
        }
    }
}
#endif
