import Foundation

/// Which look the app wears (docs/redesign/BUILD-PLAN.md §2). Read once at launch: one run never mixes the two, and a
/// static value costs nothing to ask. Off unless set: `MOCHI_LOOK=akari` in the environment (`mochi` forces the old
/// look), or `defaults write <bundle id> look akari`. Luar has it on, and Luar Preview, the person's test copy.
enum Look {
    static let akari: Bool = {
        if let v = ProcessInfo.processInfo.environment["MOCHI_LOOK"], !v.isEmpty { return v == "akari" }
        if let v = UserDefaults.standard.string(forKey: "look") { return v == "akari" }
        return AppCopy.isPreviewBundle || AppIdentity.current == .luar
    }()
}

/// The app's name wherever a person reads it. What only programs read keeps its name (bundle ids, the folders on disk,
/// sockets, MOCHI_* variables, TERM_PROGRAM, log prefixes, the settings domain).
enum AppName {
    static let shown = Look.akari ? "Luar" : "Mochi"
}

/// Which copy of the app this process is. There is one Mac, one set of accounts and one installed app with live
/// sessions in it: whatever belongs to the Mac (its sleep, the login item) or to
/// the installed app's own files is done by the installed app only. What is used of a plan every copy shows: its own
/// sessions tell it (StatusLine.swift), nobody is asked.
enum AppCopy {
    /// Luar wherever it stands (SelfPlacement.swift), or Mochi.app in an Applications folder, started normally.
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
        case OldNames.mochiId where OldNames.exist: return Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent == "Applications" ? .installed : .test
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
