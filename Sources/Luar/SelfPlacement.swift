import AppKit
import Security

/// Luar works from wherever it is opened, with the same data. From a disk image or a downloads folder that can't last (the
/// image is ejected, the folder tidied), so it offers once to move itself to Applications.
@MainActor
enum SelfPlacement {
    enum Place { case applications, diskImage, translocated, elsewhere }

    nonisolated static let place: Place = look(at: Bundle.main.bundleURL)

    nonisolated static func look(at app: URL) -> Place {
        // Gatekeeper runs a downloaded app that wasn't moved by hand from a hidden, read-only copy.
        if app.path.contains("/AppTranslocation/") { return .translocated }
        if app.deletingLastPathComponent().lastPathComponent == "Applications" { return .applications }
        var fs = statfs()
        guard statfs(app.path, &fs) == 0 else { return .elsewhere }
        return app.path.hasPrefix("/Volumes/") || fs.f_flags & UInt32(MNT_RDONLY) != 0 ? .diskImage : .elsewhere
    }

    private static let offeredKey = "placement.offered"

    /// After the first steps, once.
    static func offerLater() {
        guard AppIdentity.current == .luar, AppCopy.isInstalled, place != .applications, !UserDefaults.standard.bool(forKey: offeredKey) else { return }
        let next: () -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MainActor.assumeIsolated { offer() } } }
        guard Welcome.isDue else { next(); return }
        let before = Welcome.afterwards
        Welcome.afterwards = { before?(); next() }
    }

    private static func offer() {
        guard let wc = MainWindowController.existing, wc.isOpen, !wc.hasOverlay else { return }   // at the next start, then
        UserDefaults.standard.set(true, forKey: offeredKey)
        let there = target()
        let why = place == .diskImage ? "\(AppName.shown) is running from its disk image, and is gone when that is ejected." : "\(AppName.shown) isn’t in your Applications folder yet. There it is easy to find, and safe when you tidy up."
        if isOurs(there) {
            wc.ask("There is a \(AppName.shown) in Applications already", why + "\n\nOpen that one from now on? Your sessions come along.", [("Not Now", .ghost), ("Open That One", .primary)]) { if $0 == 1 { change(to: there) } }
            return
        }
        wc.ask("Move \(AppName.shown) to Applications?", why + "\n\nIt closes and opens again from there. Your sessions go on.", [("Not Now", .ghost), ("Move", .primary)]) {
            guard $0 == 1 else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let problem = put(original(), at: there)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if let problem { Toasts.failed("\(AppName.shown) couldn’t move itself", problem + " Drag it to Applications in the Finder.") } else { change(to: there) }
                    }
                }
            }
        }
    }

    /// /Applications, or the person's own where they may not write there.
    private static func target() -> URL {
        let all = URL(fileURLWithPath: "/Applications"), name = AppName.shown + ".app"
        return (FileManager.default.isWritableFile(atPath: all.path) ? all : Paths.home.appendingPathComponent("Applications")).appendingPathComponent(name)
    }
    private static func isOurs(_ app: URL) -> Bool { Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier }

    /// Where the app really is when Gatekeeper runs a copy of it (SecTranslocateCreateOriginalPathForURL, Security.framework).
    private nonisolated static func original() -> URL {
        let here = Bundle.main.bundleURL
        typealias Fn = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard place == .translocated, let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecTranslocateCreateOriginalPathForURL") else { return here }
        return unsafeBitCast(f, to: Fn.self)(here as CFURL, nil)?.takeRetainedValue() as URL? ?? here
    }

    /// Copies the app beside its place, checks its signature and renames it into place. nil when all went well. The one it was
    /// opened from stays. Off main.
    nonisolated static func put(_ app: URL, at there: URL) -> String? {
        let fm = FileManager.default, part = there.deletingLastPathComponent().appendingPathComponent("." + there.lastPathComponent + ".moving")
        if fm.fileExists(atPath: there.path) { return "Something named “\(there.lastPathComponent)” is there already." }
        try? fm.createDirectory(at: there.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: part)
        guard copyfile(app.path, part.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE)) == 0 else {
            let why = String(cString: strerror(errno))
            try? fm.removeItem(at: part)
            return why + "."
        }
        // The person has opened it, so macOS has asked about the download already. With the mark still on, it would run the
        // copy from a hidden folder again.
        removexattr(part.path, "com.apple.quarantine", XATTR_NOFOLLOW)
        for case let f as String in fm.enumerator(atPath: part.path) ?? .init() { removexattr(part.path + "/" + f, "com.apple.quarantine", XATTR_NOFOLLOW) }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(part as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), nil) == errSecSuccess else {
            try? fm.removeItem(at: part)
            return "The copy wasn’t complete."
        }
        guard rename(part.path, there.path) == 0 else { let why = String(cString: strerror(errno)); try? fm.removeItem(at: part); return why + "." }
        return nil
    }

    /// Quits this one, and opens the other as soon as it is gone (two at a time would open the same sessions).
    private static func change(to app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "n=0; while kill -0 \"$1\" 2>/dev/null; do n=$((n+1)); [ $n -gt 300 ] && exit; sleep 0.2; done; exec /usr/bin/open \"$2\"", "sh", String(getpid()), app.path]
        guard !AppIdentity.isRehearsal, (try? p.run()) != nil else { return }
        NSApp.terminate(nil)
    }
}
