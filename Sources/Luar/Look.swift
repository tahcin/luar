import Foundation

/// Which look the app wears. `paper` is Luar's: sheets of paper on a desk, lanterns, drawn icons (docs/redesign). The other
/// one is from before it. Nothing in the app leads there any more, only `LUAR_LOOK=old` in the environment or
/// `defaults write <bundle id> look old`, for the checks that still need it; it will go. Read once at launch: one run never
/// mixes the two, and a static value costs nothing to ask.
enum Look {
    static let paper: Bool = {
        if let v = ProcessInfo.processInfo.environment["LUAR_LOOK"], !v.isEmpty { return v != "old" }
        return UserDefaults.standard.string(forKey: "look") != "old"
    }()
}

/// The app's name wherever a person reads it.
enum AppName {
    static let shown = "Luar"
}

/// Which copy of the app this process is. There is one Mac, one set of accounts and one installed app with live
/// sessions in it: whatever belongs to the Mac (its sleep, the login item) or to
/// the installed app's own files is done by the installed app only. What is used of a plan every copy shows: its own
/// sessions tell it (StatusLine.swift), nobody is asked.
enum AppCopy {
    /// Luar wherever it stands (SelfPlacement.swift), started normally.
    case installed
    /// Luar Preview (scripts/preview-app.sh): for the person to use like the real app, next to it.
    case preview
    /// Everything else: `--debug-control`, a `swift build` binary, a bundle that was only staged.
    case test

    static let isPreviewBundle = OldNames.exist && Bundle.main.bundleIdentifier == OldNames.previewId

    static let current: AppCopy = {
        if CommandLine.arguments.contains("--debug-control") { return .test }
        if isPreviewBundle { return .preview }
        switch Bundle.main.bundleIdentifier {
        case AppIdentity.luarId, AppIdentity.rehearsalId: return .installed
        default: return .test
        }
    }()

    static var isInstalled: Bool { current == .installed }

    /// Checking the preview from a script: its window opens behind the others without taking the keyboard, and it asks
    /// macOS for nothing.
    static let opensBehind = (isPreviewBundle || AppIdentity.isRehearsal) && CommandLine.arguments.contains("--behind")

    /// The session helper's file and process name.
    static var helperName: String { AppIdentity.current.helper }
}
