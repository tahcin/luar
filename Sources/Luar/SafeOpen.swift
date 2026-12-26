import AppKit
import UniformTypeIdentifiers

/// Opening what somebody else wrote: a path or a link out of a repository, a transcript or a program's output. A clone
/// carries no quarantine mark, so macOS asks nothing before it starts an app, a script or an installer from one. So:
/// links only to the web and to mail, and a file that would run is shown in Finder instead of opened.
enum SafeOpen {
    static func isLink(_ url: URL) -> Bool { ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") }

    /// Tests look here instead.
    nonisolated(unsafe) static var finder: @MainActor (URL, _ reveal: Bool) -> Void = { url, reveal in
        if reveal { NSWorkspace.shared.activateFileViewerSelecting([url]) } else { NSWorkspace.shared.open(url) }
    }

    /// A web address, in the default browser. Anything else does nothing.
    @MainActor static func web(_ url: URL) { if isLink(url) { finder(url, false) } }

    /// A file in its own app, or a folder in Finder. What would run, or stands for something else, is only shown.
    @MainActor static func file(_ url: URL) {
        guard url.isFileURL else { return web(url) }
        let shown = runs(url)
        finder(url, shown)
        if shown { Toasts.show(Toast("Shown in Finder", "\(url.lastPathComponent) could start something, so it isn’t opened from here.", lead: .icon("folder"))) }
    }

    /// Whether opening it could start something. In doubt it could.
    static func runs(_ url: URL) -> Bool {
        let real = url.resolvingSymlinksInPath()
        return one(url) || (real.path != url.path && one(real))
    }

    private static func one(_ url: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isAliasFileKey, .isSymbolicLinkKey, .isRegularFileKey, .contentTypeKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return true }
        let ext = url.pathExtension.lowercased()
        // A link's own name counts as well; where it leads is looked at by itself.
        if starts.contains(ext) { return true }
        if v.isSymbolicLink == true { return false }
        // A Finder alias can lead anywhere, also to an app on another disk.
        if v.isAliasFile == true { return true }
        if v.isDirectory == true {
            return v.isPackage == true || FileManager.default.fileExists(atPath: url.path + "/Contents/Info.plist") || FileManager.default.fileExists(atPath: url.path + "/Contents/MacOS")
        }
        guard v.isRegularFile == true, access(url.path, X_OK) != 0 else { return true }
        if let t = v.contentType, kinds.contains(where: { t.conforms(to: $0) }) { return true }
        // What a terminal, Script Editor or an installer would take, whatever it is called.
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url), let id = Bundle(url: app)?.bundleIdentifier?.lowercased() else { return false }
        return runners.contains(id)
    }

    private static let kinds: [UTType] = [.unixExecutable, .application, .applicationBundle, .shellScript, .appleScript, .osaScript, .osaScriptBundle,
                                          .diskImage, .internetLocation, .internetShortcut, .aliasFile, .bundle, .framework]
        + ["com.apple.installer-package-archive", "com.apple.terminal.shell-script", "com.apple.terminal.settings", "com.apple.mobileconfig"].compactMap { UTType($0) }
    /// By name, for a Mac on which no app has claimed the kind.
    private static let starts: Set<String> = [
        "app", "command", "tool", "terminal", "workflow", "action", "definition", "shortcut", "pkg", "mpkg", "dmg", "sparseimage", "sparsebundle", "iso", "img", "cdr", "smi", "toast",
        "webloc", "inetloc", "fileloc", "url", "ftploc", "afploc", "mailloc", "newsloc", "vncloc", "alias", "scpt", "scptd", "applescript", "osax", "jar", "jnlp", "class",
        "sh", "bash", "zsh", "fish", "csh", "tcsh", "ksh", "py", "pyc", "pyw", "out", "bin", "run", "exe", "msi", "bat", "com",
        "prefpane", "saver", "qlgenerator", "plugin", "bundle", "component", "kext", "mdimporter", "wdgt", "xpc", "appex", "dylib", "so",
        "mobileconfig", "configprofile", "provisionprofile", "itermcolors", "itermexport", "vsix", "code-workspace"]
    private static let runners: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.warp-stable", "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty", "com.github.wez.wezterm",
        "co.zeit.hyper", "org.tabby", "com.apple.scripteditor2", "com.apple.automator", "com.apple.automatorinstaller", "com.apple.automator.runner", "com.apple.installer", "com.apple.diskimagemounter", "com.apple.shortcuts", "com.apple.finder",
        "com.apple.systempreferences", "com.apple.systemsettings", "com.apple.javalauncher", "org.python.pythonlauncher"]
}
