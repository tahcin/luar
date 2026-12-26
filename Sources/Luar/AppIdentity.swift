import Foundation
import ServiceManagement

/// Which app this is on the Mac, by its bundle id. Everything that belongs to one app and not to the others follows from
/// it: the folders its data lies in, the names of its two helpers, its helper's socket. (The settings domain and the
/// login item are the bundle id's own.)
enum AppIdentity {
    /// The old app, and while there is one, every build without a bundle.
    case mochi
    case luar
    /// The person's test copy next to either of them.
    case preview

    /// Luar's bundle id, the one place in the code it is written (scripts/luar/Info.plist has to say the same: the
    /// scripts check it). Once somebody has Luar it can't change any more without moving their data and asking macOS's
    /// questions again.
    static let luarId = "app.luar.mac"
    /// Luar in a rehearsal. Settings always lie in the real home folder, whatever a test says, so they need a domain of
    /// their own; and nothing of the Mac's (its sleep, the login item, permissions) is touched.
    static let rehearsalId = luarId + ".rehearsal"
    static let isRehearsal = Bundle.main.bundleIdentifier == rehearsalId

    static let current: AppIdentity = switch Bundle.main.bundleIdentifier {
    case luarId, rehearsalId: .luar
    case OldNames.previewId where OldNames.exist: .preview
    default: OldNames.exist ? .mochi : .luar
    }

    /// The folder in Application Support and in Caches.
    var folder: String { switch self { case .mochi: OldNames.mochiFolder; case .luar: "Luar"; case .preview: OldNames.previewFolder } }
    /// The program that keeps the sessions, its file and process name. Each app has its own, so that nothing that looks
    /// for one app's by name can find another's.
    var helper: String { switch self { case .mochi: "mochi-ptyd"; case .luar: "luar-ptyd"; case .preview: "luar-preview-ptyd" } }
    /// The status line of the sessions it starts (StatusLine.swift).
    var statusHelper: String { self == .luar ? "luar-status" : "mochi-status" }

    // MARK: From a script

    /// `--login-item off|status` (scripts/back-to-mochi.sh: only the app itself can take its login item away), and
    /// `--about-this-copy`: what this copy takes itself for. Starts nothing.
    static func runFlags(_ args: [String]) -> Bool {
        if let i = args.firstIndex(of: "--login-item") {
            guard AppCopy.isInstalled, !isRehearsal else { print("only the installed app has a login item"); return true }
            if i + 1 < args.count, args[i + 1] == "off" { try? SMAppService.mainApp.unregister() }
            print(SMAppService.mainApp.status == .enabled ? "on" : "off")
            return true
        }
        // scripts/move-test.py: the copying of SelfPlacement, into a folder of the rehearsal's.
        if isRehearsal, let i = args.firstIndex(of: "--put-into"), i + 1 < args.count {
            print(SelfPlacement.put(Bundle.main.bundleURL, at: URL(fileURLWithPath: args[i + 1])) ?? "done")
            return true
        }
        guard args.contains("--about-this-copy") else { return false }
        print("""
        id \(Bundle.main.bundleIdentifier ?? "none")
        app \(current) copy \(AppCopy.current) new-look \(Look.akari) name \(AppName.shown)
        stands \(SelfPlacement.place)
        data \(Paths.support.path)
        caches \(Paths.caches.path)
        helper \(Ptyd.executable ?? "none")
        socket \(Ptyd.baseSocketPath) test-helper \(Ptyd.isTestInstance)
        claude \(MochiSettings.permissionFlags.joined(separator: " "))
        status \(StatusLine.bundled?.path ?? "none")
        """)
        return true
    }
}
