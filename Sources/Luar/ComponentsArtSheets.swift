import AppKit

// Contact sheets of every drawing, for looking at them beside the prototype. Dev builds only, no window:
//
//   .build/debug/Luar --component-png art <folder>            every sheet, light and dark, at 1x and 2x
//   ... --only lanterns,crests                                 some of them
//   ... --list                                                 also writes <sheet>-<theme>.js: what stands where, which
//                                                              docs/redesign/art-sheets.html draws with the prototype
//   .build/debug/Luar --component-png art <folder> --check    the self-checks (nothing runs at rest, memory, cost)

@MainActor enum ArtSheets {
    static let names = ["lanterns", "icons", "drawings", "crests", "projects", "home", "scenes", "strips", "backdrops", "evening", "app-icon"]

    static func run(to path: String, _ args: [String]) {
        #if DEBUG
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if args.contains("--check") { ArtChecks.run(folder); return }
        let only = args.firstIndex(of: "--only").flatMap { $0 + 1 < args.count ? args[$0 + 1].split(separator: ",").map(String.init) : nil } ?? names
        for name in names where only.contains(name) {
            for dark in [false, true] {
                let s = Sheet(dark: dark)
                switch name {
                case "lanterns": lanterns(s)
                case "icons": icons(s)
                case "drawings": drawings(s)
                case "crests": crests(s)
                case "projects": projects(s)
                case "home": home(s)
                case "scenes": scenes(s)
                case "strips": strips(s)
                case "backdrops": backdrops(s)
                case "evening": evening(s)
                default: appIcon(s)
                }
                let theme = dark ? "dark" : "light"
                for scale in [1, 2] { write(s.image(CGFloat(scale)), folder.appendingPathComponent("\(name)-\(theme)@\(scale)x.png")) }
                if args.contains("--list"), let d = try? JSONSerialization.data(withJSONObject: ["w": s.width, "h": s.height, "dark": dark, "items": s.list], options: [.sortedKeys]) {
                    try? (Data("window.LIST=".utf8) + d).write(to: folder.appendingPathComponent("\(name)-\(theme).js"))
                }
            }
        }
        #else
        print("The contact sheets are in dev builds only.")
        #endif
    }

    #if DEBUG
    static func write(_ img: CGImage?, _ url: URL) {
        guard let img, let d = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { print("could not draw \(url.lastPathComponent)"); return }
        try? d.write(to: url)
        print("\(url.path) \(img.width) x \(img.height)")
    }

    /// A page of drawings: remembers what goes where, then paints it at any scale.
    final class Sheet {
        let dark: Bool, p: ArtColours, width: CGFloat = 1200
        var y: CGFloat = 40
        private(set) var list: [[String: Any]] = []
        private var paint: [(CGContext, CGFloat) -> Void] = []
        var height: CGFloat { (y + 40).rounded(.up) }
        init(dark: Bool) { self.dark = dark; p = .of(dark: dark) }

        enum Face { case hero, head, body, small }
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ f: Face = .small, centred w: CGFloat? = nil, _ colour: CGColor? = nil) {
            let font = f == .hero ? ArtFont.serif(28) : f == .head ? .systemFont(ofSize: 15, weight: .semibold) : .systemFont(ofSize: f == .body ? 13 : 12)
            let ink = colour ?? (f == .small ? p.ink3 : f == .body ? p.ink2 : p.ink)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor(cgColor: ink)!]))
            let x = w.map { x + ($0 - CTLineGetTypographicBounds(line, nil, nil, nil)) / 2 } ?? x
            let size = f == .hero ? 28 : f == .head ? 15 : f == .body ? 13 : 12
            list.append(["k": "text", "x": x, "y": y, "s": s, "size": size, "face": f == .hero ? "serif" : "sans", "weight": f == .hero || f == .head ? 600 : 400, "colour": hex(ink)])
            paint.append { c, _ in
                c.saveGState()
                c.translateBy(x: x, y: y + CGFloat(size)); c.scaleBy(x: 1, y: -1)
                c.setShouldSmoothFonts(false)
                c.textPosition = .zero
                CTLineDraw(line, c)
                c.restoreGState()
            }
        }
        private func hex(_ c: CGColor) -> String { "#" + (c.components ?? []).prefix(3).map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined() }
        func title(_ s: String, _ sub: String) { text(s, 40, y, .hero); text(sub, 40, y + 42, .body); y += 84 }
        func head(_ s: String) { y += 20; text(s, 40, y, .head); y += 32 }
        func box(_ r: CGRect, _ colour: KeyPath<ArtColours, CGColor>, name: String, radius: CGFloat) {
            list.append(["k": "box", "x": r.minX, "y": r.minY, "w": r.width, "h": r.height, "colour": name, "radius": radius])
            let f = p[keyPath: colour]
            paint.append { c, _ in c.setFillColor(f); c.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)); c.fillPath() }
        }
        /// One drawing in its own square (or `h` high), and what it is called for the prototype.
        func put(_ kind: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, h: CGFloat? = nil, _ about: [String: Any] = [:], _ draw: @escaping (CGContext, CGRect, CGFloat) -> Void) {
            let r = CGRect(x: x, y: y, width: w, height: h ?? w)
            list.append(about.merging(["k": kind, "x": x, "y": y, "w": w, "h": h ?? w]) { a, _ in a })
            paint.append { c, s in c.saveGState(); draw(c, r, s); c.restoreGState() }
        }
        func image(_ scale: CGFloat) -> CGImage? {
            ArtCanvas.image(CGSize(width: width, height: height), scale: scale, opaque: true) { c in
                c.setFillColor(p.sheet); c.fill(CGRect(x: 0, y: 0, width: width, height: height))
                for d in paint { d(c, scale) }
            }
        }
    }

    // MARK: The sheets

    private static func lantern(_ s: Sheet, _ n: LanternNumbers, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat, tier: Lantern.Tier? = nil, plain: Bool = false, _ about: [String: Any]) {
        let t = tier ?? .of(z), p = Lantern.Paint(ink: s.p.ink, needs: s.p.needs, halo: s.p.needsSoft, plain: plain)
        s.put("lantern", x, y, z, about.merging(["tier": ["xs", "s", "m", "l"][t.rawValue], "ink": plain]) { a, _ in a }) { c, r, _ in
            c.translateBy(x: r.minX, y: r.minY); c.scaleBy(x: z / 16, y: z / 16)
            Lantern.paint(n, t, p, c)
        }
    }
    static func lanterns(_ s: Sheet) {
        s.title("The lantern", "One for each session. It moves only when something changed, and it rests as a still picture.")
        let col: CGFloat = 1120 / 7, all = LanternState.allCases
        s.y += 8
        for (i, st) in all.enumerated() {
            lantern(s, st.numbers, 40 + col * CGFloat(i) + (col - 96) / 2, s.y, 96, ["state": st.rawValue])
            s.text(st == .seen ? "Done, seen" : st.words, 40 + col * CGFloat(i), s.y + 116, .body, centred: col)
        }
        s.y += 150
        s.head("Every size")
        for z in [CGFloat(64), 28, 20, 18, 16, 12] {
            s.text("\(Int(z))", 40, s.y + z / 2 - 8)
            for (i, st) in all.enumerated() { lantern(s, st.numbers, (40 + col * CGFloat(i) + (col - z) / 2).rounded(), s.y, z, ["state": st.rawValue]) }
            s.y += z + 18
        }
        s.head("Without colour")
        for z in [CGFloat(28), 16] {
            for (i, st) in all.enumerated() { lantern(s, st.numbers, (40 + col * CGFloat(i) + (col - z) / 2).rounded(), s.y, z, plain: true, ["state": st.rawValue]) }
            s.y += z + 18
        }
        s.head("The changes, twelve pictures of each")
        let ways: [(LanternState, LanternState, String)] = [(.idle, .working, "The flame catches"), (.working, .needs, "Needs you"), (.working, .stopped, "Stopped"), (.working, .done, "Done"), (.done, .seen, "Seen"), (.idle, .resting, "Folds up"), (.needs, .working, "Answered")]
        for (a, b, name) in ways {
            var c = LanternChange(from: a.numbers, to: b.numbers, began: 0, lasts: b.arrives)
            if b == .needs { c.tilt = (0, 0.32, 15, 0) } else if b == .stopped { c.tilt = (0, 0.28, -7, 0) }
            if b == .done { c.smoke = 0.09 }
            s.text(name, 40, s.y + 18)
            for i in 0..<12 {
                let u = Double(i) / 11, n = c.numbers(at: u * c.ends)
                // the prototype works its own numbers out, except for smoke, which has its own clock
                let about: [String: Any] = b == .done ? ["numbers": say(n)] : ["from": a.rawValue, "to": b.rawValue, "u": u]
                lantern(s, n, 190 + CGFloat(i) * 78, s.y, 40, about)
            }
            s.y += 58
        }
        s.text("The flame sways once", 40, s.y + 18)
        for i in 0..<12 {
            let c = LanternChange(from: LanternState.working.numbers, to: LanternState.working.numbers, sway: (0, 0.42, 0)), n = c.numbers(at: 0.42 * Double(i) / 11)
            lantern(s, n, 190 + CGFloat(i) * 78, s.y, 40, ["numbers": say(n)])
        }
        s.y += 58
        s.head("On a string")
        for (states, z, gap, sag) in [([LanternState.seen, .working, .idle, .working, .resting, .needs, .done, .stopped], CGFloat(96), CGFloat(30), CGFloat(34)), ([.working, .done, .needs, .idle, .working, .seen, .stopped, .resting], 20, 14, 3.2)] {
            let w = CGFloat(states.count) * (z + gap) + gap, x = ((1200 - w) / 2).rounded(), p = Lantern.Paint(ink: s.p.ink, needs: s.p.needs, halo: s.p.needsSoft, hung: true), ink = s.p.ink
            s.put("string", x, s.y, w, h: z + sag + z * 0.12 + 1, ["states": states.map(\.rawValue), "size": z, "gap": gap, "sag": sag]) { c, r, _ in
                c.translateBy(x: r.minX, y: r.minY)
                c.addPath(LanternString.stringPath(width: w, size: z, sag: sag)); c.setStrokeColor(ink.copy(alpha: 0.45)!); c.setLineWidth(LanternString.stringWidth(z)); c.setLineCap(.round); c.strokePath()
                for (st, at) in zip(states, LanternString.places(states.count, size: z, gap: gap, sag: sag)) {
                    c.saveGState(); c.translateBy(x: at.x, y: at.y); c.scaleBy(x: z / 16, y: z / 16)
                    Lantern.paint(st.numbers, .of(z), p, c)
                    c.restoreGState()
                }
            }
            s.y += (z + sag + 40).rounded()
        }
        s.head("In a session's header, on its cord")
        for (i, st) in all.enumerated() {
            let x = (40 + col * CGFloat(i) + (col - 30) / 2).rounded(), ink = s.p.ink, p = Lantern.Paint(ink: s.p.ink, needs: s.p.needs, halo: s.p.needsSoft, hung: true)
            s.put("cord", x, s.y, 30, h: 45, ["state": st.rawValue]) { c, r, scale in
                c.setFillColor(ink); c.fill(LanternView.cordRect(size: 30, cord: 15, at: r.origin, scale: scale))
                c.translateBy(x: r.minX, y: r.minY + 15); c.scaleBy(x: 30 / 16, y: 30 / 16)
                Lantern.paint(st.numbers, .m, p, c)
            }
        }
        s.y += 65
        s.head("Menu bar")
        for z in [CGFloat(16), 18] {
            s.box(CGRect(x: 40, y: s.y, width: 1120, height: 32), \.desk, name: "desk", radius: 9)
            s.text("\(Int(z))", 56, s.y + 8)
            for (i, k) in Lantern.MenuBar.allCases.enumerated() {
                let x = 200 + CGFloat(i) * 120, dark = s.dark, ink = s.p.ink
                s.put("bar", x, s.y + (32 - z) / 2, z, ["kind": k.rawValue]) { c, r, scale in
                    // what the menu bar gets, coloured the way macOS colours a template
                    let img = Lantern.menuBarImage(k, size: z, dark: dark)
                    guard let cg = img.representations.compactMap({ $0 as? NSBitmapImageRep }).first(where: { CGFloat($0.pixelsWide) == z * scale })?.cgImage else { return }
                    c.translateBy(x: 0, y: r.minY + r.maxY); c.scaleBy(x: 1, y: -1)
                    if img.isTemplate { c.beginTransparencyLayer(auxiliaryInfo: nil); c.draw(cg, in: r); c.setBlendMode(.sourceIn); c.setFillColor(ink); c.fill(r); c.endTransparencyLayer() } else { c.draw(cg, in: r) }
                }
                if k == .glowing { s.text("2", x + z + 4, s.y + 8, .body, s.p.ink) }
            }
            s.y += 42
        }
    }
    private static func say(_ n: LanternNumbers) -> [String: Any] {
        ["fold": n.fold, "flame": n.flame, "glow": n.glow, "halo": n.halo, "tear": n.tear, "tick": n.tick, "ribs": n.ribs, "ink": n.ink, "sway": n.sway, "tilt": n.tilt, "smoke": n.smoke]
    }

    private static func icon(_ s: Sheet, _ name: String, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat, _ state: ArtState = .normal, tint: KeyPath<ArtColours, CGColor> = \.ink, _ colour: String = "ink") {
        let t = s.p[keyPath: tint], n = s.p.needs
        s.put("icon", x, y, z, ["name": name, "state": ["", "selected", "disabled", "needs"][Int(state.rawValue)], "colour": colour]) { c, r, _ in Art.paint(name, in: r, state: state, tint: t, needs: n, c) }
    }
    static func icons(_ s: Sheet) {
        s.title("Icons", "Objects on a desk with a lamp at the upper left. Three drawings of each: up to 18, up to 32, and larger.")
        let ui = Art.names(.interface), w: CGFloat = 112
        for z in [CGFloat(16), 28] {
            for (i, n) in ui.enumerated() {
                let x = 40 + w * CGFloat(i % 10), y = s.y + CGFloat(i / 10) * (z + 34)
                icon(s, n, (x + (w - z) / 2).rounded(), y, z)
                s.text(n.replacingOccurrences(of: "-", with: " "), x, y + z + 6, .small, centred: w)
            }
            s.y += 6 * (z + 34) + 20
        }
        s.head("Every size")
        for z in [CGFloat(12), 14, 16, 20, 28, 40] {
            s.text("\(Int(z))", 40, s.y + z / 2 - 8)
            for (i, n) in ["home", "inbox", "search", "sidebar", "branch", "file", "terminal", "globe", "bell", "clock", "trash", "folder", "checks", "pin", "settings", "split"].enumerated() { icon(s, n, 100 + CGFloat(i) * 66, s.y, z) }
            s.y += z + 16
        }
        s.head("States")
        for (i, (name, st, tint, colour)) in [("Normal", ArtState.normal, \ArtColours.ink2, "ink-2"), ("Hover", .normal, \.ink, "ink"), ("Selected", .selected, \.ink, "ink"), ("Disabled", .disabled, \.ink2, "ink-2"), ("Needs you", .needs, \.ink, "ink")].enumerated() {
            let x = 40 + CGFloat(i) * 224
            for (j, n) in ["inbox", "folder", "checks", "terminal", "bell"].enumerated() { icon(s, n, x + CGFloat(j) * 36, s.y, j < 3 ? 18 : 28, st, tint: tint, colour) }
            s.text(name, x, s.y + 36, .body)
        }
        s.y += 60
    }
    static func drawings(_ s: Sheet) {
        s.title("Project drawings and commands", "The drawing alone tells projects apart. No colour and no tile.")
        let pr = Art.names(.projects)
        for (z, cols, gap) in [(CGFloat(64), 10, CGFloat(40)), (30, 15, 22), (18, 15, 16)] {
            let w = 1120 / CGFloat(cols)
            for (i, n) in pr.enumerated() {
                let x = 40 + w * CGFloat(i % cols), y = s.y + CGFloat(i / cols) * (z + gap)
                icon(s, n, (x + (w - z) / 2).rounded(), y, z)
                if z == 64 { s.text(String(n.dropFirst(2)).capitalized, x, y + z + 6, .small, centred: w) }
            }
            s.y += CGFloat((30 + cols - 1) / cols) * (z + gap) + 20
        }
        s.head("Commands")
        for z in [CGFloat(56), 24] {
            for (i, n) in Art.names(.commands).enumerated() {
                icon(s, n, (40 + 112 * CGFloat(i) + (112 - z) / 2).rounded(), s.y, z)
                if z == 56 { s.text(n.dropFirst(4).replacingOccurrences(of: "-", with: " ").capitalized, 40 + 112 * CGFloat(i), s.y + z + 8, .small, centred: 112) }
            }
            s.y += z + 44
        }
    }

    private static func crest(_ s: Sheet, _ n: String, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat, printed: Bool = false) {
        let t = s.p.ink
        s.put("crest", x, y, z, ["name": n, "print": printed]) { c, r, _ in Crest.paint(n, in: r, tint: t, printed: printed, c) }
    }
    static func crests(_ s: Sheet) {
        s.title("Crests and rings", "The crest says whose account it is. The ring says how much is used.")
        for (i, n) in Crest.names.enumerated() {
            let x = 40 + CGFloat(i % 5) * 224, y = s.y + CGFloat(i / 5) * 204
            crest(s, n, x + 32, y, 160)
            s.text(Crest.word(n), x, y + 170, .body, centred: 224)
        }
        s.y += 2 * 204
        s.head("Every size")
        for z in [CGFloat(64), 40, 30, 24, 20, 16] {
            s.text("\(Int(z))", 40, s.y + z / 2 - 8)
            for (i, n) in Crest.names.enumerated() { crest(s, n, (96 + 106 * CGFloat(i) + (106 - z) / 2).rounded(), s.y, z) }
            s.y += z + 18
        }
        s.head("Printed, on a pass")
        for (i, n) in ["plum", "pine", "feathers", "well"].enumerated() { crest(s, n, 40 + CGFloat(i) * 284, s.y, 264, printed: true) }
        s.y += 290
        s.head("Stamps")
        let pale = s.p.ink.copy(alpha: 0.16)!, colours = s.p
        s.put("crest", 40, s.y, 264, ["name": "moon", "print": true, "pale": true]) { c, r, _ in Crest.paint("moon", in: r, tint: pale, printed: true, c) }
        func stamp(_ k: StampView.Kind, _ x: CGFloat, _ y: CGFloat, _ about: [String: Any]) {
            let z = StampView.room(k)
            s.put("stamp", (x - z.width / 2).rounded(), (y - z.height / 2).rounded(), z.width, h: z.height, about) { c, r, _ in StampView.paint(k, in: r, colours, c) }
        }
        stamp(.loggedOut, 172, s.y + 132, ["class": "out", "html": "Logged out", "turn": -12])
        stamp(.startsHere, 456, s.y + 132, ["class": "", "html": "New sessions<br>start here", "turn": -5])
        stamp(.slip("Default", wants: false), 660, s.y + 132, ["class": "slip", "html": "Default", "turn": 0])
        stamp(.slip("Logged out", wants: true), 740, s.y + 132, ["class": "out slip", "html": "Logged out", "turn": 0])
        s.y += 290
        s.head("With what is used")
        let says: [(AccountStanding, CGFloat, String)] = [(.fine, 0.38, "Enough left"), (.fine, 0, "Not used"), (.early, 0.77, "Runs out early"), (.out, 1, "Out"), (.loggedOut, 0, "Logged out")]
        for z in [CGFloat(112), 40, 32, 24, 20, 16] {
            s.text("\(Int(z))", 40, s.y + z / 2 - 8)
            for (i, (st, used, _)) in says.enumerated() {
                let p = s.p, n = Crest.names[i]
                s.put("ring", (96 + 212 * CGFloat(i) + (212 - z) / 2).rounded(), s.y, z, ["crest": n, "left": 1 - used, "state": ["fine": "ok", "early": "low", "out": "out", "loggedOut": "expired"][st.rawValue]!]) { c, r, _ in
                    AccountRing.paint(n, in: r, used: used, standing: st, p, dark: s.dark, c)
                }
            }
            s.y += z + 18
        }
        for (i, (_, _, name)) in says.enumerated() { s.text(name, 96 + 212 * CGFloat(i), s.y, .body, centred: 212) }
        s.y += 24
    }

    static func projects(_ s: Sheet) {
        s.title("A project’s lantern", "Its drawing painted on paper, hung from the top edge of its page.")
        let p = s.p
        func hang(_ icon: String, _ st: ProjectLanternState, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat, cord: CGFloat) {
            s.put("lamp", x, y, z, h: z * 0.925, ["icon": icon, "state": st == .plain ? "rest" : st == .working ? "on" : "wants", "cord": cord]) { c, r, _ in
                c.setFillColor(st == .plain ? p.ink3 : p.ink)
                c.fill(CGRect(x: r.midX - 1, y: r.minY - cord, width: 2, height: cord + 9 * z / 168))
                ProjectLantern.paint(icon, state: st, in: r, p, c)
            }
        }
        s.y += 24
        for (i, st) in ProjectLanternState.allCases.enumerated() {
            let x = 40 + CGFloat(i) * 373
            hang(["p-boat", "p-map", "p-book"][i], st, x + 50, s.y + 24, 272, cord: 48)
            s.text(["Plain", "Working", "Glowing"][i], x, s.y + 300, .head, centred: 373)
        }
        s.y += 370
        s.head("New project: grey until it has a name")
        for (i, named) in [false, true].enumerated() {
            let x = 400 + CGFloat(i) * 252, ink = named ? p.ink : p.ink3
            s.put("lamp", x, s.y + 24, 148, h: 148 * 0.925, ["icon": "p-leaf", "state": "rest", "cord": 24, "named": named]) { c, r, _ in
                c.setFillColor(ink); c.fill(CGRect(x: r.midX - 1, y: r.minY - 24, width: 2, height: 24 + 9 * 148 / 168))
                ProjectLantern.paint("p-leaf", state: .plain, inked: named, in: r, p, c)
            }
        }
        s.y += 220
        for (i, n) in Art.names(.projects).enumerated() where i < 18 {
            hang(n, ProjectLanternState.allCases[(i + i / 6) % 3], 40 + CGFloat(i % 6) * 187 + 10, s.y + CGFloat(i / 6) * 190, 168, cord: 20)
        }
        s.y += 3 * 190
    }
    static func home(_ s: Sheet) {
        let p = s.p, dark = s.dark
        s.put("hills", 0, 0, 1200, h: 800) { c, r, _ in
            guard let img = Hills.image(dark: dark) else { return }
            let k = max(r.width / Hills.size.width, r.height / Hills.size.height), w = Hills.size.width * k, h = Hills.size.height * k
            c.clip(to: r)
            c.saveGState(); c.translateBy(x: 0, y: r.minY + r.maxY); c.scaleBy(x: 1, y: -1)
            c.draw(img, in: CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)); c.restoreGState()
            let g = CGGradient(colorsSpace: ArtCanvas.space, colors: [p.sheet.copy(alpha: 1 - p.hillShow)!, p.sheet] as CFArray, locations: [0, 1])!
            c.drawLinearGradient(g, start: CGPoint(x: 0, y: r.maxY), end: CGPoint(x: 0, y: r.maxY - r.height * 0.72), options: [.drawsAfterEndLocation])
        }
        if dark { let m = ArtPicture.named("moon"); s.put("moon", 760, 120, 40) { c, r, _ in MoonView.paint(m, in: r, c) } }
        s.y = 760
    }
    static func scenes(_ s: Sheet) {
        s.title("Drawings", "String, matches, wind and moths. The situation tells the joke.")
        let say = ["no-sessions": "Nothing hung yet", "no-projects": "Plenty of room", "nothing-changed": "Spot the difference", "all-done": "All done", "no-tasks": "Nothing to light", "no-pull-request": "Ready to go up", "something-broke": "Bad weather", "welcome": "Come in", "waiting": "Still working",
                   "clean-sheet": "Not a stroke yet", "empty-folder": "Only a moth", "not-shared": "Not carried over yet", "no-history": "No pictures in it", "nothing-found": "It got away", "git-waits": "The bar is down", "only-here": "No boat", "off-branch": "Fallen off", "elsewhere": "That way", "missing-tool": "Who has the hammer?", "signed-out": "Under the mat", "gone": "Over the hill", "cant-show": "Under a cloth", "no-accounts": "No stamp yet"]
        let all = ArtScene.names
        for (i, n) in all.enumerated() {
            let x = 40 + CGFloat(i % 3) * 373 + 6, y = s.y + CGFloat(i / 3) * 296, p = s.p, pic = ArtPicture.named(n), h = pic.map { 360 * $0.size.height / $0.size.width } ?? 240
            s.put("scene", x, y + 240 - h, 360, h: h, ["name": n]) { c, r, _ in pic?.paint(in: r, c, ArtPicture.ways(p)) }
            s.text(say[n] ?? n.replacingOccurrences(of: "-", with: " ").capitalized, x, y + 250, .head, centred: 360)
        }
        s.y += CGFloat((all.count + 2) / 3) * 296
    }
    static func strips(_ s: Sheet) {
        s.title("Settings, first steps and the popover", "Painted paper and one drawing, showing what is set now. The left half is for the words.")
        /// `name` as the prototype calls it; `file` when one of a family is meant.
        func strip(_ name: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ about: [String: Any], _ now: ArtMoment = ArtMoment(), file: String? = nil, paper: String? = nil) {
            let d = Strip.named(file ?? name), dark = s.dark, paper = paper ?? (Strip.hasPaper(name) ? name : nil)
            s.put("strip", x, y, w, h: h, about.merging(["name": name, "paper": paper ?? "", "crest": now.crest]) { a, _ in a }) { c, r, _ in
                c.clip(to: r)
                if let paper { Strip.paintPaper(paper, in: r, dark: dark, c) }
                d?.paint(in: r, now, dark: dark, c)
            }
        }
        let k: CGFloat = 544, h = (k * 160 / 704).rounded()
        var some = ArtMoment()
        some.states = [.working, .needs, .done, .idle, .working]
        let all: [(String, String?, [String: Any], ArtMoment)] = [("general", nil, [:], ArtMoment(crest: "plum")), ("general", nil, ["off": true], ArtMoment(lit: false, crest: "plum")), ("appearance", nil, [:], ArtMoment()), ("sessions", "sessions-5", ["states": some.states.map(\.rawValue)], some),
            ("notifications", "notifications-needs", ["kind": "needs"], ArtMoment()), ("notifications", "notifications-idle", ["kind": "idle", "hush": true], ArtMoment(sound: false)), ("shortcuts", nil, [:], ArtMoment()), ("awake", nil, [:], ArtMoment()), ("awake", nil, ["off": true], ArtMoment(lit: false)),
            ("config", "config-3", ["rolls": 3], ArtMoment(crest: "pine")), ("performance", nil, [:], ArtMoment()), ("advanced", nil, [:], ArtMoment()), ("story", "story-9", ["n": 9], ArtMoment())]
        for (i, (n, f, o, now)) in all.enumerated() { strip(n, 40 + CGFloat(i % 2) * 576, s.y + CGFloat(i / 2) * (h + 20), k, h, o, now, file: f) }
        s.y += CGFloat((all.count + 1) / 2) * (h + 20) + 10
        s.head("Onboarding")
        strip("onb-street", 40, s.y, 1120, (1120.0 * 190 / 2600).rounded(), [:])
        s.y += 100
        strip("onb-door", 40, s.y, 384, 360, ["n": 0, "off": true], ArtMoment(lit: false, crest: "whirl"), file: "onb-door-0")
        strip("onb-door", 616, s.y, 384, 360, ["n": 2], ArtMoment(crest: "whirl"), file: "onb-door-2")
        s.y += 380
        strip("onb-sound", 40, s.y, 520, 70, [:])
        s.y += 90
        s.head("Popover")
        strip("popover", 40, s.y, 372, 104, [:], paper: "notifications")
        strip("popover", 432, s.y, 372, 104, ["quiet": true], file: "popover-quiet", paper: "sessions")
        strip("note", 824, s.y, 336, 104, [:])
        s.text("Preview’s notes", 840, s.y + 14, .body)
        s.y += 124
        // whatever art.js has gained that this page has no place for
        let shown = Set(all.map(\.0) + ["onb-street", "onb-door", "onb-sound", "popover", "awake-tail", "colours"])
        for n in Art.json("strips.json").keys.sorted() where !shown.contains(where: { n == $0 || n.hasPrefix($0 + "-") }) { strip(n, 40, s.y, 704, 160, [:]); s.text(n, 760, s.y + 70); s.y += 180 }
    }
    static func backdrops(_ s: Sheet) {
        s.title("Backdrops", "Behind the window, off until chosen. In the window a veil of the desk lies over them.")
        let dark = s.dark
        for n in Strip.backdrops {
            s.put("backdrop", 40, s.y, 1120, h: 700, ["name": n]) { c, r, _ in Strip.paintPaper(n, in: r, dark: dark, c) }
            s.y += 720
        }
    }
    static func evening(_ s: Sheet) {
        s.title("The evening", "At the foot of Usage: what each account has left, burning down until its reset.")
        let dark = s.dark
        func clock(_ m: CGFloat) -> String { let t = 14 * 60 + 55 + Int(m); return "\((t / 60 - 1) % 12 + 1)\(t % 60 == 0 ? "" : String(format: ":%02d", t % 60)) pm" }
        let four = [EveningAccount(name: "Work", left: 0.62, reset: 250, resets: "7:05 pm", fate: .lasts), EveningAccount(name: "Studio", left: 0.23, reset: 160, resets: "5:35 pm", fate: .runsOut(142)),
                    EveningAccount(name: "Spare", left: 0, reset: 95, resets: "4:30 pm", fate: .atLimit), EveningAccount(name: "Personal", left: 0, reset: 999, resets: "", fate: .loggedOut)]
        let more = four.prefix(3) + [EveningAccount(name: "Nightly jobs and more", left: 0.8, reset: 330, resets: "8:25 pm", fate: .lasts), EveningAccount(name: "Client", left: 0.4, reset: 500, resets: "11:15 pm", fate: .lasts)]
        for (n, a) in [("four", four), ("five", Array(more))] {
            let h = UsageEvening.height(a.count, low: false)
            s.box(CGRect(x: 170, y: s.y, width: 860, height: h), \.pop, name: "pop", radius: 0)
            s.put("evening", 170, s.y, 860, h: h, ["name": n]) { c, r, _ in c.clip(to: r); c.translateBy(x: r.minX, y: r.minY); UsageEvening.paint(a, low: false, clock: clock, dark: dark, c) }
            s.y += h + 40
        }
    }
    static func appIcon(_ s: Sheet) {
        s.title("App icon", "At every size macOS asks for, beside the 1x and 2x files it is made of.")
        for (row, back) in [\ArtColours.desk, \ArtColours.ink4].enumerated() {
            s.box(CGRect(x: 40, y: s.y, width: 1120, height: 532), back, name: row == 0 ? "desk" : "ink-4", radius: 20)
            var x: CGFloat = 64
            for z in [CGFloat(512), 256, 128, 32, 16] {
                s.put("app-icon", x, s.y + 10 + (512 - z), z) { c, r, scale in
                    let two = scale > 1 ? "@2x" : "", file = Art.folder?.appendingPathComponent("AppIcon-Akari/icon_\(Int(z))x\(Int(z))\(two).png")
                    guard let file, let img = NSBitmapImageRep(data: (try? Data(contentsOf: file)) ?? Data())?.cgImage else { return }
                    c.interpolationQuality = .high
                    c.translateBy(x: 0, y: r.minY + r.maxY); c.scaleBy(x: 1, y: -1); c.draw(img, in: r)
                }
                x += z + 28
            }
            s.y += 552
        }
    }
    #endif
}
