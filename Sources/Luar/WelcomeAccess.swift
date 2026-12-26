import AppKit
import UserNotifications

// What the app asks macOS for, and how it asks in the new look: notifications (only ever from a button), and the card
// about Full Disk Access (Permissions.swift decides when it shows and notices when access is there).

/// Whether macOS lets us notify. Nothing here runs by itself: `look` when a screen needs to know, `ask` from a button.
@MainActor
enum NoticePermission {
    enum State { case notAsked, on, off }
    static let didChange = Notification.Name("AkariNoticePermission")
    /// As of the last `look`.
    private(set) static var now = State.notAsked { didSet { if now != oldValue { NotificationCenter.default.post(name: didChange, object: nil) } } }

    /// A test copy asks macOS for nothing (nor does a binary without a bundle, which can't): it pretends.
    static var pretends: Bool { Bundle.main.bundleIdentifier == nil || AppCopy.current == .test || AppCopy.opensBehind }

    static func look(then done: (@MainActor (State) -> Void)? = nil) {
        guard !pretends else { done?(now); return }
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let state: State = switch s.authorizationStatus {
            case .notDetermined: .notAsked
            case .denied: .off
            default: .on
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { now = state; done?(state) } }
        }
    }

    /// The person pressed the button. The first time macOS asks them; after a no it won't again, so System Settings opens.
    static func ask(then done: (@MainActor (State) -> Void)? = nil) {
        guard !pretends else { now = .on; done?(.on); return }
        look { state in
            switch state {
            case .on: done?(.on)
            case .off:
                openSettings()
                done?(.off)
            case .notAsked:
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { look(then: done) } }
                }
            }
        }
    }

    static func openSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let u = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") { NSWorkspace.shared.open(u) }
    }
}

// MARK: - Full Disk Access

/// The front door with its light on, what to do in three lines, and one button. The line at the foot changes by itself
/// once macOS says yes.
@MainActor
final class AccessPaper: NSView, MGrounded {
    var ground: Ground? { .paper }
    static let width: CGFloat = 440
    /// For somebody who has used an earlier app of ours.
    static let again = "macOS takes \(AppName.shown) for a new app and asks once more what you had allowed Mochi. With Full Disk Access, sessions can work in any folder, and macOS doesn’t ask about each one."
    private static let top: CGFloat = 132, side: CGFloat = 32
    private let door = ArtStrip("general")
    private let title = MWords("Let \(AppName.shown) open your projects", font: DT.verdict(), line: 34, balanced: true)
    private let text = MWords("With Full Disk Access, sessions can work in any folder, Desktop and Documents too. macOS asks only this once.", font: DT.font(.body), color: DT.ink2)
    private let steps: [(MWords, MWords)]
    private let voice = MWords.voice("Waiting for macOS")
    private let mic = MWords("Voice input needs the microphone, if you use it.", font: DT.font(.footnote), color: DT.ink3)
    private let allow: MButton, later: MButton, go: MButton
    var granted = false { didSet { voice.text = granted ? "Thank you. The door is open" : "Waiting for macOS"; go.isEnabled = !granted; go.disabledReason = granted ? "It is allowed already" : nil; needsLayout = true } }
    var micGranted = false { didSet { mic.text = micGranted ? "The microphone is allowed for voice input." : "Voice input needs the microphone, if you use it."; allow.isHidden = micGranted; needsLayout = true } }

    init(_ why: String? = nil, open: @escaping () -> Void, microphone: @escaping () -> Void, dismiss: @escaping () -> Void) {
        steps = ["Open Full Disk Access in System Settings", "Turn on \(AppName.shown)", "Come back here"].enumerated().map { i, s in
            (MWords("\(i + 1)", font: DT.iowan(15), color: DT.ink), MWords(s, font: DT.font(.body)))
        }
        go = MButton("Open System Settings", style: .primary, action: open)
        later = MButton("Not now", style: .ghost, action: dismiss)
        allow = MButton("Allow", style: .secondary, action: microphone)
        allow.inRow = true
        if let why { text.text = why }
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))
        for v in [door, title, text, voice, mic, allow, later, go] as [NSView] + steps.flatMap({ [$0.0, $0.1] }) { addSubview(v) }
        frame.size.height = arrange()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { DT.pop.setFill(); bounds.fill() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func layout() { super.layout(); arrange() }

    @discardableResult private func arrange() -> CGFloat {
        let w = Self.width, x = Self.side, room = w - x * 2
        door.frame = NSRect(x: 0, y: 0, width: w, height: Self.top)
        var y = Self.top + 24
        func put(_ v: MWords, _ gap: CGFloat) { let h = v.size(within: room).height; v.frame = NSRect(x: x, y: y, width: room, height: h); y += h + gap }
        put(title, 8)
        put(text, 16)
        for (n, s) in steps {
            n.frame = NSRect(x: x, y: y, width: 20, height: 20)
            s.frame = NSRect(x: x + 24, y: y + 1, width: room - 24, height: 18)
            y += 28
        }
        y += 12
        let a = allow.intrinsicContentSize
        mic.frame = NSRect(x: x, y: y + 4, width: room - (allow.isHidden ? 0 : a.width + 8), height: 16)
        allow.frame = NSRect(x: w - x - a.width, y: y, width: a.width, height: a.height)
        y += 24 + 24
        let g = go.intrinsicContentSize, l = later.intrinsicContentSize
        go.frame = NSRect(x: w - x - g.width, y: y, width: g.width, height: g.height)
        later.frame = NSRect(x: go.frame.minX - 8 - l.width, y: y, width: l.width, height: l.height)
        voice.frame = NSRect(x: x, y: y + (g.height - 18) / 2, width: max(0, later.frame.minX - x - 8), height: 18)
        return y + g.height + 24
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.keyCode == 36 || e.keyCode == 76, go.isEnabled { go.perform(); return true }
        if e.keyCode == 53 { later.perform(); return true }
        return super.performKeyEquivalent(with: e)
    }
}
