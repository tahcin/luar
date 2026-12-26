#if DEBUG
import AppKit

// Whether a row's words end before what comes up at its end when it is pointed at, measured in its picture: with a long name
// and without one, nothing may be different under a button, nor in the last points before it. Asked in the sidebar
// (`--component-png akari-side check`) and of every row on every page (`--every-command rows`), so nobody has to list them.
@MainActor
enum RowRoom {
    static let long = "Move every invoice and every single receipt of the last nine years over to the new rules without touching old ones"

    /// What stands at the row's end now and can be seen, in its coordinates.
    private static func ends(_ r: MRow) -> [(name: String, rect: NSRect)] {
        r.layoutSubtreeIfNeeded()
        return r.accessories.filter { !$0.isHiddenOrHasHiddenAncestor && $0.alphaValue > 0.05 && $0.bounds.width > 1 }.map { v in
            v.layoutSubtreeIfNeeded()
            return ((v as? MInteractiveView)?.accessibilityText ?? "\(type(of: v))", v.convert(v.bounds, to: r).intersection(r.bounds))
        }.filter { !$0.rect.isEmpty }
    }
    /// The grey of every pixel, two for a point, row by row.
    private static func picture(_ r: MRow) -> (px: [UInt8], w: Int, h: Int)? {
        r.layoutSubtreeIfNeeded()
        let w = Int(r.bounds.width * 2), h = Int(r.bounds.height * 2)
        guard w > 0, h > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = r.bounds.size
        r.cacheDisplay(in: r.bounds, to: rep)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0), let i = rep.cgImage else { return nil }
        c.setFillColor(gray: 0.5, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let d = c.data else { return nil }
        return (Array(UnsafeBufferPointer(start: d.assumingMemoryBound(to: UInt8.self), count: w * h)), w, h)
    }

    /// nil: nothing comes up at its end, or it has no name in words. Else what is wrong, or nothing. `point` puts the pointer
    /// on it and takes it away. The name is there before that and isn't touched afterwards: given to a row that is pointed at
    /// already, it finds its place by being new, and the fault was that it kept its old one.
    static func wrong(_ r: MRow, air: CGFloat = 4, _ point: (Bool) -> Void = { _ in }) -> [String]? {
        guard r.bounds.width > 40 else { return nil }
        let name = r.title, note = r.subtitle
        defer { point(false); r.title = name; r.subtitle = note }
        point(false)
        r.title = " "
        r.layoutSubtreeIfNeeded()
        point(true)
        guard !ends(r).isEmpty, let without = picture(r) else { return nil }
        point(false)
        r.title = long
        if note?.isEmpty == false { r.subtitle = long }
        r.layoutSubtreeIfNeeded()
        point(true)
        guard let with = picture(r), with.w == without.w, with.h == without.h else { return nil }
        // the row's coordinates go down, and so do a picture's rows
        var most = -1, bad: [String] = []
        let all = ends(r)
        func inked(_ x: Int, _ y: Int) -> Bool { abs(Int(with.px[y * with.w + x]) - Int(without.px[y * with.w + x])) > 10 }
        for y in 0..<with.h { for x in stride(from: with.w - 1, to: most, by: -1) where inked(x, y) { most = x; break } }
        guard most > 0 else { return ["its name isn't in the picture"] }
        for e in all {
            let from = max(0, Int((e.rect.minX - air) * 2)), to = min(with.w, Int(e.rect.maxX * 2)), top = max(0, Int(e.rect.minY * 2)), low = min(with.h, Int(e.rect.maxY * 2))
            var n = 0
            if from < to, top < low { for y in top..<low { for x in from..<to where inked(x, y) { n += 1 } } }
            if n > 0 { bad.append("\(n) points of the name lie under or against “\(e.name)” at \(Int(e.rect.minX)); the name ends at \(most / 2)") }
        }
        return bad
    }

    /// The other kinds that get something at their end, as Home, a project's page and Settings make them: a made-up day
    /// doesn't show each of them.
    static func others() -> [(name: String, row: MRow)] {
        let earlier = EarlierRow(), account = Account(index: 1, name: "made up", dir: URL(fileURLWithPath: "/demo/account"), isPrimary: false)
        earlier.show(PastSession(sessionId: "1", account: account, path: "/demo/1.jsonl", cwd: "/demo", modified: Date(), startedAt: nil, sizeBytes: 1, title: "Berths"), hidden: false, fresh: true, pinned: true, crest: "whirl", day: "12 Dec", hits: [])
        let file = MRow("Rules", detail: "2 KB") {}
        file.accessories = [MIconButton("pencil", label: "Open in the editor", size: .row), MIconButton("folder", label: "Show in Finder", size: .row)]
        file.accessoriesOnHover = true
        return [("a suggestion on Home", HomePage.idea(PageIdea(icon: "search", text: "Find it")) { _ in }),
                ("a session on a page", PageRow("Berths", note: "Harbor", end: .words("Finished 12m ago"), deeds: [MIconButton("split", label: "Split right", size: .row), MIconButton("close", label: "Close", size: .row)]) {}),
                ("an earlier session", earlier), ("a file in Settings", file)]
    }
}

extension EverySweep {
    /// `--every-command rows`: every row of a surface, pointed at with a long name in it.
    static func rows(_ s: Surface) {
        for (name, open, root) in places(s) {
            open()
            guard let root = root() else { C.check("\(name) opens", false); continue }
            var all: [MRow] = [], asked: [String: Int] = [:]
            HoverWalk.all(MRow.self, in: root, &all)
            for r in all where r.window != nil && r.bounds.width > 40 && !r.isHiddenOrHasHiddenAncestor {
                if let d = r.enclosingScrollView?.documentView { d.scrollToVisible(r.convert(r.bounds, to: d)); C.wait(0.03) }
                guard r.window != nil else { continue }
                guard let bad = RowRoom.wrong(r, { on in if r.window != nil { aim(on ? r : nil) }; C.wait(0.15) }) else { continue }
                asked["\(type(of: r))", default: 0] += 1
                C.check("\(name): “\(r.title)” (\(type(of: r))) ends before its buttons", bad.isEmpty, bad.joined(separator: "; "))
            }
            aim(nil)
            print("\(name): \(all.count) rows, with something at their end: \(asked.map { "\($0.key) \($0.value)" }.sorted().joined(separator: ", "))")
        }
    }
}
#endif
