import AppKit

/// R5: pasting and dropping images and files onto a terminal. Decisions are pure functions of a
/// pasteboard (pass a private `NSPasteboard(name:)` in tests); writing temp images is the only I/O.
///
/// - Paste: an image with no plain text, while Claude Code is the program → Ctrl+V, and Claude reads
///   the clipboard image itself (it shows `[Image #1]`). Everything else is the normal text paste.
/// - Drop: file URLs → their shell-quoted paths, space-separated, pasted like Terminal/iTerm; image
///   data (from a browser, Preview, a screenshot thumbnail) → saved as a PNG under
///   ~/Library/Caches/Mochi/dropped/ and that path pasted; Claude turns a pasted image path into an
///   attachment.
enum ImageInput {
    enum PasteAction: Equatable {
        /// The library's own text paste.
        case text
        /// Send Ctrl+V to the program (Claude Code reads the clipboard image itself).
        case controlV
        /// Paste this text instead (a saved image's path).
        case paste(String)
    }

    /// Claude Code reads clipboard images on Ctrl+V. If a version ever stops doing that, flip this and
    /// pastes save the image under ~/Library/Caches/Mochi/pasted/ and paste its path instead.
    nonisolated(unsafe) static var claudeReadsClipboardImage = true

    static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, NSPasteboard.PasteboardType("public.jpeg"),
                                                            NSPasteboard.PasteboardType("public.heic")]

    static func hasPlainText(_ pb: NSPasteboard) -> Bool {
        guard let s = pb.string(forType: .string) else { return false }
        return !s.isEmpty
    }

    static func hasImage(_ pb: NSPasteboard) -> Bool {
        pb.availableType(from: imageTypes) != nil
    }

    /// What ⌘V should do. `claude` is true while Claude Code is the program in the tab.
    static func pasteAction(_ pb: NSPasteboard, claude: Bool) -> PasteAction {
        guard claude, !hasPlainText(pb), hasImage(pb) else { return .text }
        // A copied file in Finder carries its icon as TIFF and its URL: paste the path, not the icon.
        if let files = fileURLs(pb), !files.isEmpty { return .paste(quotedPaths(files)) }
        if claudeReadsClipboardImage { return .controlV }
        guard let url = saveImage(from: pb, folder: "pasted") else { return .text }
        return .paste(quotedPaths([url]))
    }

    // MARK: Drop

    static let dropTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string] + imageTypes

    /// The text a drop pastes, or nil to refuse it. Saving an image happens here.
    static func dropText(_ pb: NSPasteboard) -> String? {
        if let files = fileURLs(pb), !files.isEmpty { return quotedPaths(files) }
        if hasImage(pb), let url = saveImage(from: pb, folder: "dropped") { return quotedPaths([url]) }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           let u = urls.first, !u.isFileURL { return u.absoluteString }
        if let s = pb.string(forType: .string), !s.isEmpty { return s }
        return nil
    }

    static func canDrop(_ pb: NSPasteboard) -> Bool {
        pb.availableType(from: dropTypes) != nil
    }

    static func fileURLs(_ pb: NSPasteboard) -> [URL]? {
        pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    }

    /// Paths escaped the way Terminal.app does it (backslashes), space-separated, with a trailing space
    /// so the next word doesn't run into the last path.
    static func quotedPaths(_ urls: [URL]) -> String {
        urls.map { shellEscape($0.path) }.joined(separator: " ") + " "
    }

    static func shellEscape(_ s: String) -> String {
        let special = Set(" \t\n!\"#$&'()*,;<=>?[\\]^`{|}~")
        var out = ""
        for ch in s {
            if ch == "\n" { out += "'\n'"; continue }   // can't be backslash-escaped usefully
            if special.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    // MARK: Temp images

    static var cacheRoot: URL { Paths.caches }

    /// Images older than this are deleted when the next one is written.
    static let maxAge: TimeInterval = 7 * 24 * 3600

    /// Writes the pasteboard's image as a PNG in Caches/Mochi/<folder>/ and returns its URL.
    static func saveImage(from pb: NSPasteboard, folder: String, now: Date = Date()) -> URL? {
        guard let png = pngData(pb) else { return nil }
        return save(png: png, folder: folder, now: now)
    }

    static func pngData(_ pb: NSPasteboard) -> Data? {
        if let d = pb.data(forType: .png), !d.isEmpty { return d }
        for t in imageTypes where t != .png {
            if let d = pb.data(forType: t), let rep = NSBitmapImageRep(data: d),
               let png = rep.representation(using: .png, properties: [:]) { return png }
        }
        if let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) { return png }
        return nil
    }

    static func save(png: Data, folder: String, now: Date = Date()) -> URL? {
        let dir = cacheRoot.appendingPathComponent(folder, isDirectory: true)
        let fm = FileManager.default
        do { try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return nil }
        pruneOld(in: dir, now: now)
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        let name = "image-\(f.string(from: now))-\(UUID().uuidString.prefix(6).lowercased()).png"
        let url = dir.appendingPathComponent(name)
        // A screenshot can show anything: only this user reads it.
        guard fm.createFile(atPath: url.path, contents: png, attributes: [.posixPermissions: 0o600]) else { return nil }
        return url
    }

    /// Every folder of them, also those nothing is dropped into any more.
    static func pruneAll() {
        for d in (try? FileManager.default.contentsOfDirectory(at: cacheRoot, includingPropertiesForKeys: nil)) ?? [] { pruneOld(in: d) }
    }

    /// Deletes Mochi's own temp images older than `maxAge` (one directory listing, no timer).
    static func pruneOld(in dir: URL, now: Date = Date()) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                       options: [.skipsHiddenFiles]) else { return }
        for item in items where item.lastPathComponent.hasPrefix("image-") && item.pathExtension == "png" {
            let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(date) > maxAge { try? fm.removeItem(at: item) }
        }
    }
}
