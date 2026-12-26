// How the disk image's window looks, made without opening it: no Finder, no screen, no downloads.
//
//   swiftc scripts/dmg-art.swift -o dmg-art
//   dmg-art paint <papers.json> <out.tiff> "<sentence>"     the picture behind the icons, from Luar's own "dawn" paper
//   dmg-art place <mounted volume> <picture in it> <app name>   writes .DS_Store: window size, icon size, places, picture
//   dmg-art read <.DS_Store>                                 what one says, to check the above against Finder's own
import AppKit

let size = CGSize(width: 640, height: 400), icon = 112.0
let places = (app: CGPoint(x: 176, y: 190), applications: CGPoint(x: 464, y: 190))
func stop(_ s: String) -> Never { FileHandle.standardError.write(Data(("dmg-art: " + s + "\n").utf8)); exit(1) }

// MARK: Painting

/// The exporter's paths (ComponentsArt.swift): hundredths, M absolute, l c q relative, z.
func path(_ s: String) -> CGPath {
    let out = CGMutablePath(), b = Array(s.utf8)
    var i = 0, cmd: UInt8 = 0, x = 0, y = 0, sx = 0, sy = 0
    func number() -> Int {
        while i < b.count, b[i] == 32 { i += 1 }
        var neg = false, n = 0
        if i < b.count, b[i] == 45 { neg = true; i += 1 }
        while i < b.count, b[i] >= 48, b[i] <= 57 { n = n * 10 + Int(b[i] - 48); i += 1 }
        return neg ? -n : n
    }
    func p(_ a: Int, _ c: Int) -> CGPoint { CGPoint(x: Double(a) / 100, y: Double(c) / 100) }
    while i < b.count {
        if b[i] == 122 { out.closeSubpath(); x = sx; y = sy; i += 1; continue }
        if b[i] >= 65 { cmd = b[i]; i += 1 }
        let start = i, v = (0..<(cmd == 99 ? 6 : cmd == 113 ? 4 : 2)).map { _ in number() }
        guard i > start else { stop("a path that isn't one") }
        switch cmd {
        case 77: x = v[0]; y = v[1]; sx = x; sy = y; out.move(to: p(x, y))
        case 108: x += v[0]; y += v[1]; out.addLine(to: p(x, y))
        case 99: out.addCurve(to: p(x + v[4], y + v[5]), control1: p(x + v[0], y + v[1]), control2: p(x + v[2], y + v[3])); x += v[4]; y += v[5]
        case 113: out.addQuadCurve(to: p(x + v[2], y + v[3]), control: p(x + v[0], y + v[1])); x += v[2]; y += v[3]
        default: stop("a path with \(cmd) in it")
        }
    }
    return out
}
func colour(_ hex: String) -> CGColor {
    let n = UInt32(hex.dropFirst(), radix: 16) ?? 0
    return CGColor(srgbRed: Double(n >> 16 & 255) / 255, green: Double(n >> 8 & 255) / 255, blue: Double(n & 255) / 255, alpha: 1)
}

func paint(_ papers: String, _ to: String, _ sentence: String) {
    guard let d = FileManager.default.contents(atPath: papers), let all = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let dawn = (all["dawn"] as? [String: Any])?["light"] as? [String: Any],
          let sky = dawn["sky"] as? [String], let hills = dawn["hills"] as? [[String]], let whole = dawn["size"] as? [Double], let disc = dawn["disc"] as? [Any] else { stop("no dawn in \(papers)") }
    var reps: [NSBitmapImageRep] = []
    for scale in [1.0, 2.0] {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            .retagging(with: .sRGB)!
        rep.size = size
        let g = NSGraphicsContext(bitmapImageRep: rep)!, c = g.cgContext
        c.translateBy(x: 0, y: size.height); c.scaleBy(x: 1, y: -1)
        let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: sky.map(colour) as CFArray, locations: nil)!
        c.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        c.saveGState()
        // the painting's lower part, low enough that the names under the icons stand on the sky
        let k = size.width / whole[0]
        c.translateBy(x: 0, y: size.height - whole[1] * k + 96); c.scaleBy(x: k, y: k)
        if let x = disc[0] as? Double, let y = disc[1] as? Double, let r = disc[2] as? Double, let f = disc[3] as? String {
            c.setFillColor(colour(f)); c.fillEllipse(in: CGRect(x: x + 550 - r, y: y - 60 - r, width: 2 * r, height: 2 * r))
        }
        for h in hills { c.setFillColor(colour(h[1])); c.addPath(path(h[0])); c.fillPath() }
        c.restoreGState()
        // from one icon to the other: a cord, with a small arrow head
        let ink = CGColor(srgbRed: 0.106, green: 0.102, blue: 0.09, alpha: 0.62), y = places.app.y - 6
        c.setStrokeColor(ink); c.setLineWidth(2); c.setLineCap(.round); c.setLineJoin(.round)
        c.move(to: CGPoint(x: 268, y: y)); c.addCurve(to: CGPoint(x: 370, y: y), control1: CGPoint(x: 300, y: y + 13), control2: CGPoint(x: 340, y: y + 13)); c.strokePath()
        c.move(to: CGPoint(x: 360, y: y - 4)); c.addLine(to: CGPoint(x: 371, y: y - 0.5)); c.addLine(to: CGPoint(x: 365, y: y + 10)); c.strokePath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
        let base = NSFont.systemFont(ofSize: 19, weight: .regular), serif = base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 19) } ?? base
        let words = NSAttributedString(string: sentence, attributes: [.font: serif, .foregroundColor: NSColor(srgbRed: 0.106, green: 0.102, blue: 0.09, alpha: 0.86)])
        words.draw(at: CGPoint(x: (size.width - words.size().width) / 2, y: 44))
        NSGraphicsContext.restoreGraphicsState()
        reps.append(rep)
    }
    guard let tiff = NSBitmapImageRep.representationOfImageReps(in: reps, using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue]) else { stop("no picture") }
    do { try tiff.write(to: URL(fileURLWithPath: to)) } catch { stop("\(error)") }
}

// MARK: .DS_Store

extension Data {
    mutating func u32(_ v: Int) { append(contentsOf: [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)]) }
    mutating func word(_ s: String) { append(contentsOf: Array(s.utf8)) }
    mutating func pad(to n: Int) { if count < n { append(Data(count: n - count)) } }
}
struct Record { let file: String, code: String, type: String, value: Data }

/// Finder's file: a small store of blocks ("Bud1") with one table in it ("DSDB"), here a single page.
func store(_ records: [Record]) -> Data {
    let sorted = records.sorted { ($0.file.lowercased(), $0.code) < ($1.file.lowercased(), $1.code) }
    var page = Data(); page.u32(0); page.u32(sorted.count)
    for r in sorted {
        page.u32(r.file.utf16.count)
        for u in r.file.utf16 { page.append(contentsOf: [UInt8(u >> 8), UInt8(u & 255)]) }
        page.word(r.code); page.word(r.type)
        if r.type == "blob" { page.u32(r.value.count) }
        page.append(r.value)
    }
    guard page.count <= 4096 else { stop("too much for one page (\(page.count))") }
    // Addresses count from byte 4: the head at 0, the table's own head at 0x20, the list of blocks at 0x800, the page at 0x1000.
    let table = 0x20 | 5, root = 0x800 | 11, leaf = 0x1000 | 12
    var list = Data(); list.u32(3); list.u32(0)
    for b in [root, table, leaf] { list.u32(b) }
    list.pad(to: 8 + 256 * 4)
    list.u32(1); list.append(4); list.word("DSDB"); list.u32(1)
    // What is free, by size: 2 to the power of its place.
    for power in 0..<32 {
        let free: Int? = (6...10).contains(power) ? 1 << power : (13...30).contains(power) ? 1 << power : nil
        if let free { list.u32(1); list.u32(free) } else { list.u32(0) }
    }
    guard list.count <= 2048 else { stop("the list is too long") }
    var head = Data(); head.word("Bud1"); head.u32(0x800); head.u32(0x800); head.u32(0x800); head.append(contentsOf: [0, 0, 0x10, 0x0C, 0, 0, 0, 0x87, 0, 0, 0x20, 0x0B, 0, 0, 0, 0])
    var d = Data(); d.u32(1); d.append(head)
    d.pad(to: 4 + 0x20)
    d.u32(2); d.u32(0); d.u32(sorted.count); d.u32(1); d.u32(0x1000)
    d.pad(to: 4 + 0x800); d.append(list)
    d.pad(to: 4 + 0x1000); d.append(page)
    d.pad(to: 4 + 0x2000)
    return d
}

func read(_ d: Data) -> [Record] {
    func u32(_ o: Int) -> Int { d[o..<(o + 4)].reduce(0) { $0 << 8 | Int($1) } }
    func text(_ o: Int, _ n: Int) -> String { String(decoding: d[o..<(o + n)], as: UTF8.self) }
    guard d.count > 36, text(4, 4) == "Bud1" else { stop("not a .DS_Store") }
    let root = 4 + u32(8), blocks = u32(root)
    func block(_ n: Int) -> Int { 4 + (u32(root + 8 + 4 * n) & ~31) }
    var toc = root + 8 + (blocks + 255) / 256 * 256 * 4
    let named = u32(toc); toc += 4
    var table = -1
    for _ in 0..<named { let n = Int(d[toc]); if text(toc + 1, n) == "DSDB" { table = u32(toc + 1 + n) }; toc += 5 + n }
    guard table >= 0 else { stop("no table") }
    var out: [Record] = []
    func page(_ n: Int) {
        var o = block(n); let next = u32(o), count = u32(o + 4); o += 8
        for _ in 0..<count {
            if next != 0 { page(u32(o)); o += 4 }
            let n = u32(o); o += 4
            let name = String(decoding: stride(from: o, to: o + n * 2, by: 2).map { UInt16(d[$0]) << 8 | UInt16(d[$0 + 1]) }, as: UTF16.self); o += n * 2
            let code = text(o, 4), type = text(o + 4, 4); o += 8
            var long = 4
            switch type { case "bool": long = 1; case "comp", "dutc": long = 8; case "blob": long = u32(o); o += 4; case "ustr": long = u32(o) * 2; o += 4; default: break }
            out.append(Record(file: name, code: code, type: type, value: d.subdata(in: o..<(o + long)))); o += long
        }
        if next != 0 { page(next) }
    }
    page(u32(block(table)))
    return out
}

func place(_ volume: String, _ picture: String, _ app: String) {
    let file = URL(fileURLWithPath: volume + "/" + picture)
    // Finder finds the picture by a bookmark; it has to be made while the image is mounted under its final name.
    guard var mark = try? file.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil) else { stop("no bookmark for \(file.path)") }
    // It also says on which disk the image was made. That is nobody's business: the disk's id and name are blanked.
    if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey]) {
        for (word, blank) in [(v.volumeUUIDString, "0"), (v.volumeName, "x")] {
            guard let word, word.utf8.count > 3 else { continue }
            let with = Data(word.utf8.map { $0 == 45 ? 45 : Array(blank.utf8)[0] })
            while let r = mark.range(of: Data(word.utf8)) { mark.replaceSubrange(r, with: with); if with == Data(word.utf8) { break } }
        }
    }
    var old = false
    guard let there = try? URL(resolvingBookmarkData: mark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &old), there.lastPathComponent == file.lastPathComponent else { stop("the bookmark doesn't lead to the picture") }
    func plist(_ o: Any) -> Data { try! PropertyListSerialization.data(fromPropertyList: o, format: .binary, options: 0) }
    func iloc(_ p: CGPoint) -> Data { var d = Data(); d.u32(Int(p.x)); d.u32(Int(p.y)); d.append(contentsOf: [255, 255, 255, 255, 255, 255, 0, 0]); return d }
    var view: [String: Any] = ["viewOptionsVersion": 1, "backgroundType": 2, "backgroundColorRed": 0.97, "backgroundColorGreen": 0.92, "backgroundColorBlue": 0.86, "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0,
                               "arrangeBy": "none", "showIconPreview": false, "showItemInfo": false, "labelOnBottom": true, "textSize": 13.0, "iconSize": icon, "scrollPositionX": 0.0, "scrollPositionY": 0.0]
    if let a = alias(volume: volume, file: picture) { view["backgroundImageAlias"] = a }
    // the title bar is part of the window's height
    let window: [String: Any] = ["ContainerShowSidebar": false, "ShowSidebar": false, "ShowStatusBar": false, "ShowPathbar": false, "ShowTabView": false, "ShowToolbar": false, "SidebarWidth": 0,
                                 "WindowBounds": "{{240, 260}, {\(Int(size.width)), \(Int(size.height) + 28)}}"]
    var one = Data(); one.u32(1)
    let d = store([Record(file: ".", code: "bwsp", type: "blob", value: plist(window)), Record(file: ".", code: "icvp", type: "blob", value: plist(view)), Record(file: ".", code: "pBBk", type: "blob", value: mark),
                   Record(file: ".", code: "vSrn", type: "long", value: one),
                   Record(file: app, code: "Iloc", type: "blob", value: iloc(places.app)), Record(file: "Applications", code: "Iloc", type: "blob", value: iloc(places.applications))])
    do { try d.write(to: URL(fileURLWithPath: volume + "/.DS_Store")) } catch { stop("\(error)") }
}

/// The old way to point at a file, which Finder reads too. Written by hand (version 2 of the alias record), so that it
/// says where the picture is in the image and nothing about the Mac that made it.
func alias(volume: String, file: String) -> Data? {
    var disk = stat(), folder = stat(), it = stat()
    let full = volume + "/" + file, parent = (full as NSString).deletingLastPathComponent
    guard stat(volume, &disk) == 0, stat(parent, &folder) == 0, stat(full, &it) == 0 else { return nil }
    let name = (volume as NSString).lastPathComponent, leaf = (file as NSString).lastPathComponent, holder = (parent as NSString).lastPathComponent
    func mac(_ t: timespec) -> Int { t.tv_sec + 2_082_844_800 }   // its clock begins in 1904
    func u16(_ d: inout Data, _ v: Int) { d.append(contentsOf: [UInt8(v >> 8 & 255), UInt8(v & 255)]) }
    func pascal(_ s: String, _ n: Int) -> Data { var d = Data([UInt8(min(s.utf8.count, n - 1))]); d.append(contentsOf: s.utf8.prefix(n - 1)); d.pad(to: n); return d }
    func wide(_ s: String) -> Data { var d = Data(); u16(&d, s.utf16.count); s.utf16.forEach { u16(&d, Int($0)) }; return d }
    var d = Data()
    u16(&d, 0); d.append(pascal(name, 28)); d.u32(mac(disk.st_birthtimespec)); d.word("H+"); u16(&d, 5)
    d.u32(Int(folder.st_ino)); d.append(pascal(leaf, 64)); d.u32(Int(it.st_ino)); d.u32(mac(it.st_birthtimespec))
    d.append(Data(count: 8)); u16(&d, 0xFFFF); u16(&d, 0xFFFF); d.append(Data(count: 16))
    func tag(_ n: Int, _ v: Data) { u16(&d, n); u16(&d, v.count); d.append(v); if v.count % 2 == 1 { d.append(0) } }
    tag(0, Data(holder.utf8)); tag(2, Data("\(name):\(holder):\0\(leaf)".utf8))
    tag(14, wide(leaf)); tag(15, wide(name)); tag(18, Data(("/" + file).utf8)); tag(19, Data(volume.utf8))
    u16(&d, 0xFFFF); u16(&d, 0)
    var out = Data(count: 4); u16(&out, d.count + 8); u16(&out, 2); out.append(d)
    // macOS has to read it the way it is meant
    guard let mark = CFURLCreateBookmarkDataFromAliasRecord(nil, out as CFData)?.takeRetainedValue() else { stop("macOS can't read the alias") }
    var old = false
    guard let u = try? URL(resolvingBookmarkData: mark as Data, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &old), u.resolvingSymlinksInPath().path == URL(fileURLWithPath: full).resolvingSymlinksInPath().path else { stop("the alias doesn't lead to the picture") }
    return out
}

let a = CommandLine.arguments
switch a.dropFirst().first {
case "paint" where a.count == 5: paint(a[2], a[3], a[4])
case "place" where a.count == 5: place(a[2], a[3], a[4])
case "read" where a.count == 3:
    guard let d = FileManager.default.contents(atPath: a[2]) else { stop("can't read \(a[2])") }
    for r in read(d) {
        var says = "\(r.value.count) bytes"
        if ["bwsp", "icvp"].contains(r.code), let p = try? PropertyListSerialization.propertyList(from: r.value, format: nil) as? [String: Any] { says = p.map { "\($0)=\($1 is Data ? "\(($1 as! Data).count) bytes" : "\($1)")" }.sorted().joined(separator: " ") }
        if r.code == "Iloc" { let v = [UInt8](r.value); says = "\(Int(v[2]) << 8 | Int(v[3])), \(Int(v[6]) << 8 | Int(v[7]))" }
        if r.code == "pBBk" { var old = false; says += (try? URL(resolvingBookmarkData: r.value, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &old)).map { " -> \($0.path)" } ?? " -> not found now" }
        print("\(r.file)  \(r.code) \(r.type)  \(says)")
    }
default: stop("paint, place or read")
}
