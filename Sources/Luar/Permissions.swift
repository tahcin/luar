import AppKit
import AVFoundation
import SwiftUI

/// Whether Mochi has Full Disk Access. macOS has no API to ask, so try to read a few paths only
/// Full Disk Access unlocks. Privacy denial fails with EPERM; plain Unix permissions fail with
/// EACCES and missing paths with ENOENT, and neither of those says anything about the grant.
enum FullDiskAccess {
    private static var probes: [(path: String, isDirectory: Bool)] {
        let home = NSHomeDirectory()
        return [
            ("\(home)/Library/Application Support/com.apple.TCC/TCC.db", false),
            ("\(home)/Library/Safari", true),
            ("\(home)/Library/Mail", true),
            ("\(home)/Library/Messages", true),
            ("/Library/Application Support/com.apple.TCC/TCC.db", false),
        ]
    }

    /// Cheap and synchronous: a few open() calls, nothing read or written.
    static var granted: Bool {
        var denied = false
        for probe in probes {
            switch canRead(probe.path, isDirectory: probe.isDirectory) {
            case true?: return true
            case false?: denied = true
            case nil: continue
            }
        }
        // Nothing to test against (no probe exists) is not proof of a missing grant, so don't nag.
        return !denied
    }

    /// Each probe's verdict, for the debug socket.
    static var report: String {
        probes.map { p in
            let r = canRead(p.path, isDirectory: p.isDirectory)
            return "\(r.map { $0 ? "readable" : "EPERM" } ?? "n/a(errno \(errno))") \(p.path)"
        }.joined(separator: "\n")
    }

    /// true = readable, false = blocked by privacy settings, nil = tells us nothing.
    private static func canRead(_ path: String, isDirectory: Bool) -> Bool? {
        if isDirectory {
            guard let dir = opendir(path) else { return errno == EPERM ? false : nil }
            defer { closedir(dir) }
            errno = 0
            if readdir(dir) == nil && errno == EPERM { return false }
            return true
        }
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return errno == EPERM ? false : nil }
        close(fd)
        return true
    }

    /// Hidden flags for testing from the installed bundle. Returns true when a flag handled the run.
    /// Launch with `open -n -W --stdout …` so Mochi, not the shell's terminal, is the app macOS asks about.
    static func runFlags(_ args: [String]) -> Bool {
        if args.contains("--check-fda") {
            print(granted ? "granted" : "missing")
            exit(granted ? 0 : 1)
        }
        if let i = args.firstIndex(of: "--fda-card-png"), i + 1 < args.count {
            MainActor.assumeIsolated { AccessCardView.render(to: args[i + 1], dark: args.contains("--dark")) }
            return true
        }
        return false
    }
}

/// Microphone access for Claude Code's voice input. Claude captures audio itself, but macOS asks about
/// the responsible app, Mochi, so the grant (and Info.plist's NSMicrophoneUsageDescription) is Mochi's.
enum Microphone {
    static var status: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }
    static var granted: Bool { status == .authorized }
    static var label: String { label(status) }
    static func label(_ s: AVAuthorizationStatus) -> String {
        switch s {
        case .authorized: "Allowed"
        case .denied, .restricted: "Off"
        default: "Not asked yet"
        }
    }

    /// What macOS said last. Asking takes it 45 to 90 ms each time, so a page asks behind its back and shows this.
    @MainActor private(set) static var known: AVAuthorizationStatus?
    /// `then`: only when the answer is another one than before.
    @MainActor static func look(_ then: @escaping @MainActor () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let s = status
            DispatchQueue.main.async { MainActor.assumeIsolated { if s != known { known = s; then() } } }
        }
    }

    /// Asks macOS (its "Mochi would like to access the microphone" prompt) the first time; after an
    /// answer, opens Privacy & Security › Microphone, since macOS won't ask again.
    static func requestOrOpen(then done: @escaping @MainActor () -> Void = {}) {
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { MainActor.assumeIsolated { done() } } }
        } else if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(u)
        }
    }
}

/// The one setup card for Full Disk Access (spec section 6). Shown once at first launch when the
/// grant is missing, and again in front of a session start if the grant has gone away since.
@MainActor
enum Permissions {
    private static let card = AccessCard()
    fileprivate static let shownKey = "fullDiskAccessCardShown"
    #if DEBUG
    /// Leaves a card of its own, off every screen, with something waiting. Whether that went on.
    static func leftWithoutTheGrant(goesOn: Bool, then: @escaping @MainActor (Bool) -> Void) { AccessCard.leave(goesOn: goesOn, then: then) }
    #endif

    /// At launch: the card once, the first time access is missing. `force` shows it regardless.
    /// The probe (a few privacy-checked open() calls, each a TCC lookup) runs off the main thread, after
    /// the first window frame; the card follows when it says access is missing.
    static func atLaunch(force: Bool) {
        if force { card.show(); return }
        // The installed app is the one that has, or needs, the grant.
        guard AppCopy.isInstalled, !AppCopy.opensBehind else { return }
        guard !UserDefaults.standard.bool(forKey: shownKey) else { return }
        // Someone new in the new look isn't asked for the whole disk: macOS asks about each folder when it is chosen.
        if Look.akari, MochiSettings.isNewcomer { return }
        // The first steps come first; the card follows once they are closed.
        if Welcome.isDue { Welcome.afterwards = { atLaunch(force: false) }; return }
        DispatchQueue.global(qos: .utility).async {
            guard !FullDiskAccess.granted else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard !UserDefaults.standard.bool(forKey: shownKey) else { return }
                    UserDefaults.standard.set(true, forKey: shownKey)
                    card.show()
                }
            }
        }
    }

    /// Right after the move from Mochi, before any tab comes back: the card with a sentence why, and nothing else until it
    /// is closed. Counts as the card's one time.
    static func askBeforeTabs(_ why: String) {
        UserDefaults.standard.set(true, forKey: shownKey)
        card.showAlone(why)
    }

    /// M6: the session helper is the process macOS asks about once the Mochi that started it is gone. On
    /// this Mac it gets Mochi's Full Disk Access (it lives inside Mochi.app and is signed the same way), but
    /// if it ever reports the grant missing while Mochi has it, the same card shows once.
    static func helperReported(fda: String?) {
        guard fda == "missing", Bundle.main.bundleIdentifier != nil, !MainWindowController.isTestInstance,
              !UserDefaults.standard.bool(forKey: helperShownKey), FullDiskAccess.granted else { return }
        UserDefaults.standard.set(true, forKey: helperShownKey)
        card.show()
    }
    private static let helperShownKey = "ptydAccessCardShown"

    /// The safety net before starting a session: run now if access is there, otherwise show the card
    /// and run once access appears. Dismissing the card drops the request; in Luar it carries on without the grant.
    /// A `swift build` binary (no bundle id) isn't an app macOS grants access to; its children are
    /// attributed to whatever launched it, so the check says nothing there and is skipped. The preview does without
    /// the grant: macOS asks once per folder (Desktop) instead. So does someone new, whom the first run has told so, and in
    /// Luar whoever has seen the card and left it.
    static func ensureAccess(then run: @escaping @MainActor () -> Void) {
        if Bundle.main.bundleIdentifier == nil || AppIdentity.isRehearsal || AppCopy.current == .preview || Look.akari && MochiSettings.isNewcomer || FullDiskAccess.granted
            || AppIdentity.current == .luar && UserDefaults.standard.bool(forKey: shownKey) { run() } else { card.show(then: run) }
    }

    /// The same for a session in `folder`: macOS can block one folder although Full Disk Access is on
    /// (FolderAccess).
    static func ensureAccess(to folder: String, then run: @escaping @MainActor () -> Void) {
        ensureAccess { FolderAccess.ensure(folder, then: run) }
    }
}

@MainActor
private final class AccessCardModel: ObservableObject {
    @Published var granted = false
    @Published var micGranted = Microphone.granted
}

/// Owns the card's window and the once-a-second check, which only runs while the window is open.
@MainActor
private final class AccessCard: NSObject, NSWindowDelegate {
    private let model = AccessCardModel()
    private var window: NSWindow?
    /// The new look's card (WelcomeAccess.swift); the SwiftUI one is today's.
    private weak var paper: AccessPaper?
    private var timer: Timer?
    private var waiting: [@MainActor () -> Void] = []
    /// Access already there when the card opened (forced, for screenshots) isn't access "appearing".
    private var hadAccess = false
    /// Luar: "Not now" is an answer to the card, not to the session. It starts, macOS asks about its folder by itself, and
    /// the card isn't shown again. Today's look drops the session.
    private var goesOn = AppIdentity.current == .luar && Look.akari

    /// Why macOS asks, when it isn't the first time (the new look's card).
    private var why: String?

    func showAlone(_ why: String) {
        self.why = why
        show()
        if AppIdentity.isRehearsal {   // where nobody sees it, and not for long
            window?.setFrameOrigin(NSPoint(x: -6000, y: -4000))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in MainActor.assumeIsolated { self?.window?.close() } }
        }
        if let window { NSApp.runModal(for: window) }
        self.why = nil
    }

    func show(then run: (@MainActor () -> Void)? = nil) {
        if let run { waiting.append(run) }
        NSApp.activate(ignoringOtherApps: true)
        if let window { window.makeKeyAndOrderFront(nil); return }

        model.granted = false
        hadAccess = FullDiskAccess.granted
        let window: NSWindow
        if Look.akari {
            let p = AccessPaper(why, open: { Self.openSettings() }, microphone: { [weak self] in Microphone.requestOrOpen { self?.paper?.micGranted = Microphone.granted } },
                                dismiss: { [weak self] in self?.window?.close() })
            p.micGranted = Microphone.granted
            window = NSWindow(contentRect: p.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = p
            paper = p
        } else {
            let view = AccessCardView(model: model, openSettings: { Self.openSettings() }, dismiss: { [weak self] in self?.window?.close() })
            let host = NSHostingController(rootView: view)
            host.sizingOptions = [.preferredContentSize]
            window = NSWindow(contentViewController: host)
        }
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = AppName.shown
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.isMovableByWindowBackground = true
        window.backgroundColor = DT.bg
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func check() {
        if model.micGranted != Microphone.granted { model.micGranted = Microphone.granted; paper?.micGranted = Microphone.granted }
        guard FullDiskAccess.granted else { hadAccess = false; return }
        guard !hadAccess else { return }
        timer?.invalidate()
        timer = nil
        model.granted = true
        paper?.granted = true
        // Leave "Access granted" up for a moment so the change is seen, then get out of the way.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak window] in window?.close() }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        if let window, NSApp.modalWindow === window { NSApp.stopModal() }
        window = nil
        // Granted: carry on with whatever was waiting. "Not now": see `goesOn`.
        if goesOn, !waiting.isEmpty { remember() }
        let runs = model.granted || goesOn ? waiting : []
        waiting = []
        DispatchQueue.main.async { runs.forEach { $0() } }
    }
    private func remember() {
        #if DEBUG
        if isCheck { return }
        #endif
        UserDefaults.standard.set(true, forKey: Permissions.shownKey)
    }
    #if DEBUG
    private var isCheck = false
    static func leave(goesOn: Bool, then: @escaping @MainActor (Bool) -> Void) {
        let c = AccessCard(), w = NSWindow(contentRect: NSRect(x: -6000, y: -4000, width: 100, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        var ran = false
        c.isCheck = true
        c.goesOn = goesOn
        c.waiting = [{ ran = true }]
        w.isReleasedWhenClosed = false
        w.delegate = c
        c.window = w
        w.close()
        DispatchQueue.main.async { MainActor.assumeIsolated { withExtendedLifetime(c) { then(ran) } } }
    }
    #endif

    private static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - The card

/// Card 01: lock tile and title, three steps, the button, and a status line that flips by itself. DT's
/// tokens through the SwiftUI bridge: New York title, SF Pro body, a 12 pt steps card with 32 pt rows, a
/// 28 pt primary button, the waiting blue while it waits and sage once access is granted.
private struct AccessCardView: View {
    @ObservedObject var model: AccessCardModel
    var openSettings: () -> Void
    var dismiss: () -> Void

    private static let width = DT.Size.row * 11 + DT.Space.s8
    private let steps = ["Open Full Disk Access", "Turn on \(AppName.shown)", "Come back here. \(AppName.shown) notices by itself."]

    var body: some View {
        let card = RoundedRectangle(cornerRadius: DT.Radius.card, style: .continuous)
        let control = RoundedRectangle(cornerRadius: DT.Radius.control, style: .continuous)
        VStack(alignment: .leading, spacing: DT.Space.s16) {
            Image(systemName: "lock.fill")
                .font(DT.swiftFont(.body, .semibold))
                .foregroundStyle(DT.color(DT.onColor))
                .frame(width: DT.Size.avatarLarge, height: DT.Size.avatarLarge)
                .background(control.fill(DT.color(DT.accent)))
            VStack(alignment: .leading, spacing: DT.Space.s8) {
                Text("Let \(AppName.shown) open your projects").font(DT.swiftTitle()).foregroundStyle(DT.color(DT.text))
                Text("macOS asks once. With Full Disk Access, sessions can open projects anywhere, Desktop and Documents included.")
                    .font(DT.swiftFont(.body)).foregroundStyle(DT.color(DT.muted))
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                    if i > 0 { Rectangle().fill(DT.color(DT.line)).frame(height: DT.Space.hairline) }
                    HStack(spacing: DT.Space.s8) {
                        Text("\(i + 1)").monospacedDigit().foregroundStyle(DT.color(DT.muted))
                            .frame(width: DT.Size.leadingSlot, alignment: .center)
                        Text(step).foregroundStyle(DT.color(DT.textSecondary))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, DT.Space.s8)
                    .frame(height: DT.Size.row)
                }
            }
            .font(DT.swiftFont(.body))
            .padding(.vertical, DT.Space.s4)
            .background(card.fill(DT.color(DT.panel)))
            .overlay(card.strokeBorder(DT.color(DT.line), lineWidth: DT.Space.hairline))
            // Optional: Claude's voice input needs the microphone, and macOS asks Mochi for it.
            HStack(spacing: DT.Space.s8) {
                Image(systemName: model.micGranted ? "checkmark" : "mic")
                    .foregroundStyle(DT.color(model.micGranted ? DT.ok : DT.muted))
                    .frame(width: DT.Size.leadingSlot)
                Text(model.micGranted ? "Microphone allowed for voice input" : "Voice input needs the microphone (optional)")
                    .font(DT.swiftFont(.footnote)).foregroundStyle(DT.color(DT.muted))
                Spacer(minLength: 0)
                if !model.micGranted {
                    Button(action: { Microphone.requestOrOpen { [weak model] in model?.micGranted = Microphone.granted } }) {
                        Text("Allow")
                            .font(DT.swiftFont(.body, .medium))
                            .foregroundStyle(DT.color(DT.text))
                            .padding(.horizontal, DT.Space.s12)
                            .frame(height: DT.Size.control)
                            .contentShape(control)
                    }
                    .buttonStyle(GhostButton())
                    .padding(.trailing, -DT.Space.s12)
                }
            }
            Button(action: openSettings) {
                Text("Open Full Disk Access")
                    .font(DT.swiftFont(.body, .medium))
                    .foregroundStyle(DT.color(DT.primaryFg))
                    .frame(maxWidth: .infinity, minHeight: DT.Size.control)
                    .background(control.fill(DT.color(DT.primaryBg)))
                    .contentShape(control)
            }
            .buttonStyle(PrimaryButton())
            .keyboardShortcut(.defaultAction)
            HStack(spacing: DT.Space.s8) {
                Circle().fill(DT.color(model.granted ? DT.ok : DT.waiting))
                    .frame(width: DT.Size.statusDot, height: DT.Size.statusDot)
                Text(model.granted ? "Access granted" : "Waiting for permission…")
                    .font(DT.swiftFont(.footnote))
                    .foregroundStyle(DT.color(model.granted ? DT.text : DT.muted))
                Spacer()
                Button(action: dismiss) {
                    Text("Not now")
                        .font(DT.swiftFont(.body, .medium))
                        .foregroundStyle(DT.color(DT.text))
                        .padding(.horizontal, DT.Space.s12)
                        .frame(height: DT.Size.control)
                        .contentShape(control)
                }
                .buttonStyle(GhostButton())
                .keyboardShortcut(.cancelAction)
                // The label, not the button's 12 pt padding, ends on the primary button's right edge
                // (MButton.edgeAlignment = .trailing; review r2 P3-25).
                .padding(.trailing, -DT.Space.s12)
            }
        }
        .padding(DT.Space.s24)
        .padding(.top, DT.Space.s8)
        .frame(width: Self.width, alignment: .leading)
        .background(DT.color(DT.bg))
        .transaction { $0.animation = nil }
    }

    static func render(to path: String, dark: Bool) {
        let view = AccessCardView(model: AccessCardModel(), openSettings: {}, dismiss: {})
            .environment(\.colorScheme, dark ? .dark : .light)
        IconRenderer.write(view, scale: 2, to: path)
    }
}

/// MButton(.ghost)'s look: no fill at rest, the hover wash, the pressed wash; 8 pt corners.
private struct GhostButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { GhostButtonBody(configuration: configuration) }
}

private struct GhostButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @StateObject private var hover = AccessHover()

    var body: some View {
        let wash: NSColor? = configuration.isPressed ? DT.pressed : hover.on ? DT.hover : nil
        configuration.label
            .background(RoundedRectangle(cornerRadius: DT.Radius.control, style: .continuous).fill(wash.map(DT.color) ?? Color.clear))
            .onHover { if hover.on != $0 { hover.on = $0 } }
    }
}

private final class AccessHover: ObservableObject { @Published var on = false }

/// DESIGN.md §3 primary states: 90% on hover, 80% pressed.
private struct PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { PrimaryButtonBody(configuration: configuration) }
}

private struct PrimaryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @StateObject private var hover = AccessHover()

    var body: some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.8 : hover.on ? 0.9 : 1)
            .onHover { if hover.on != $0 { hover.on = $0 } }
    }
}
