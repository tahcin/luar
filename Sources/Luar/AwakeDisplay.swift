import Foundation
import IOKit.pwr_mgt

/// Keeps the display on as well while something keeps the Mac awake (Settings, Keep awake; off by default). An ordinary
/// assertion like AutoAwake's: macOS drops it with the process. No timer: it follows the two things that keep the Mac
/// awake, and the setting. Both of those only ever hold in the installed app, so this does too.
@MainActor
final class AwakeDisplay {
    private var assertion: IOPMAssertionID = 0
    private(set) var isHolding = false
    private var manual = false, auto = false
    private var watch: NSObjectProtocol?

    static func wants(manual: Bool, auto: Bool, setting: Bool) -> Bool { setting && (manual || auto) }

    func follow(manual: Bool, auto: Bool) {
        self.manual = manual; self.auto = auto
        if watch == nil {
            watch = NotificationCenter.default.addObserver(forName: .mochiSettingsChanged, object: nil, queue: .main) { [weak self] n in
                guard n.userInfo?["key"] as? String == MochiSettings.Key.awakeDisplay.rawValue else { return }
                MainActor.assumeIsolated { self?.update() }
            }
        }
        update()
    }
    private func update() {
        let on = AppCopy.isInstalled && Self.wants(manual: manual, auto: auto, setting: MochiSettings.awakeDisplay)
        guard on != isHolding else { return }
        if on {
            let name = "\(AppName.shown) keeps the display on while the Mac is kept awake"
            isHolding = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                    name as CFString, &assertion) == kIOReturnSuccess
        } else {
            IOPMAssertionRelease(assertion)
            isHolding = false
        }
    }
}
