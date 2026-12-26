import AppKit

/// Renders a view to a PNG off screen, for design review of window components without clicking
/// around (`--component-png <name> <path> [--dark|--light]`). No Screen Recording permission needed.
@MainActor
enum PreviewKit {
    static func render(_ view: NSView, size: NSSize, dark: Bool, to path: String, settle: TimeInterval = 0.3) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        DT.registerFonts()
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = app.appearance
        window.backgroundColor = DT.bg
        window.contentView = view
        window.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        view.layoutSubtreeIfNeeded()
        view.display()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
        view.cacheDisplay(in: view.bounds, to: rep)
        let ok = (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
        exit(ok ? 0 : 1)
    }

    /// `--component-png <name> <path>`: each component file provides `<Name>Preview.render(to:dark:)`.
    static func run(_ args: [String]) -> Bool {
        guard let i = args.firstIndex(of: "--component-png"), i + 2 < args.count else { return false }
        let dark = !args.contains("--light")
        let path = args[i + 2]
        MainActor.assumeIsolated {
            switch args[i + 1] {
            case "sidebar": SidebarPreview.render(to: path, dark: dark)
            case "akari-side": AkariSidePreview.render(to: path, dark: dark)
            case "launcher": LauncherPreview.render(to: path, dark: dark)
            case "inspector": InspectorPreview.render(to: path, dark: dark)
            case "attention": AttentionPreview.render(to: path, dark: dark)
            case "art": ArtSheets.run(to: path, args)
            #if !MOCHI_LEAN
            case "panel": PanelPreview.run(to: path, args)
            #endif
            case "parts": PartsSheet.run(to: path, args)
            #if DEBUG
            case "pages": PagesPreview.run(to: path, args)
            case "onboarding": OnboardingPreview.run(to: path, args)
            case "tour": TourPreview.run(to: path, args)
            #endif
            #if DEBUG
            case "overlays": OverlaySheet.run(to: path, args)
            case "year": YearPreview.run(to: path, args)
            case "settings": SettingsPreview.run(to: path, args)
            case "meters": MetersPreview.run(to: path, args)
            case "news": NewsPreview.run(to: path, args)
            case "readme": ReadmePictures.run(to: path, args)
            case "accounts": PassSheet.run(to: path, args)
            case "bring": BringPreview.run(to: path, args)
            #endif
            case "git": GitPagesSheet.run(to: path, args)
            case "menubar": PopoverPictures.run(to: path, args)
            default: print("unknown component \(args[i + 1])"); exit(2)
            }
        }
        return true
    }
}
