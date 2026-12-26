import AppKit

// Full pages in the main window (spec 9a R11–R13): Settings, Accounts, Activity. Shown in place of the
// terminal stage, reached from the sidebar footer and ⌘, . Like side panel pages, a page does no work
// while hidden: it stops watchers and reads its data again when shown.

@MainActor
protocol MainPage: AnyObject {
    /// "settings", "accounts", "activity".
    var pageId: String { get }
    var title: String { get }
    var viewController: NSViewController { get }
    func setVisible(_ visible: Bool)
    /// Activity filters (from an account's "View activity"); other pages ignore it.
    func apply(filter: ActivityFilter)
}

extension MainPage {
    func apply(filter: ActivityFilter) {}
}

/// On paper: a page that draws its sheet's own top, title and close button included (`MSheet.closeButton()`), and says how
/// large the sheet is. It changes its width with `MSheet.current?.resize(width:)`, its height by answering differently
/// and `resize()`.
@MainActor
protocol SheetPage: MainPage {
    var sheetWidth: CGFloat { get }
    /// `most`: what this window has room for.
    func sheetHeight(_ most: CGFloat) -> CGFloat
    var sheetPlace: MSheet.Place { get }
    /// Another sheet was opened from inside this one, which leads back here: it stays as it was left until then.
    var isKept: Bool { get set }
    /// How much of its top left the button that leads back takes, from the sheet's edge; 0: there is none.
    func makesRoom(forBack width: CGFloat)
}
extension SheetPage {
    var sheetPlace: MSheet.Place { .middle }
    var isKept: Bool { get { false } set {} }
    func makesRoom(forBack width: CGFloat) {}
}

/// A sheet that another one, opened from inside it, leads back to: its page as it was left, and where the caret stood.
@MainActor
final class SheetStep {
    let id: String, page: any SheetPage, box: SheetBox
    private weak var typed: NSView?
    init(_ id: String, _ page: any SheetPage, _ box: SheetBox) { self.id = id; self.page = page; self.box = box }

    func leaves(_ window: NSWindow?) {
        var r = window?.firstResponder as? NSView
        if let ed = r as? NSTextView, ed.isFieldEditor { r = ed.delegate as? NSView }
        typed = r?.isDescendant(of: box) == true ? r : nil
        page.isKept = true
    }
    func letGo() { page.isKept = false }
    /// The caret where it was; a field takes it only when it is asked by name.
    func returns(in window: NSWindow?) {
        letGo()
        guard let typed, typed.window === window else { return }
        guard let f = typed.superview as? MTextField else { window?.makeFirstResponder(typed); return }
        _ = f.focus()
        f.field.currentEditor()?.selectedRange = NSRange(location: f.stringValue.utf16.count, length: 0)
    }
}

/// What the pages share: the menu bar Store (accounts, usage, keep-awake) and the live sessions.
@MainActor
struct MainPageEnvironment {
    var store: Store
    var sessions: SessionStore?
    /// Opens a Luar tab (add-account flow, resume a session from Activity, …).
    var openTab: ((Launch, Account?) -> Void)?
    /// Switches the window to another page, e.g. Accounts → Activity filtered to one account.
    var showPage: ((String, _ filter: ActivityFilter?) -> Void)?
}

/// Activity filters, shared by the Activity page and an account's detail page.
struct ActivityFilter: Equatable {
    var accountId: String?
    var projectPath: String?
    var model: String?
    var from: Date?
    var to: Date?
}

/// `--page-window settings|accounts|activity`: the page alone in a plain window, for building and
/// testing it before it's mounted in the main window.
@MainActor
enum MainPagePreview {
    static func run(_ args: [String]) -> Bool {
        guard let i = args.firstIndex(of: "--page-window"), i + 1 < args.count else { return false }
        let name = args[i + 1]
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.regular)
            if args.contains("--light") { app.appearance = NSAppearance(named: .aqua) }
            if args.contains("--dark") { app.appearance = NSAppearance(named: .darkAqua) }
            DT.registerFonts()
            NSApp.mainMenu = MainMenu.make()
            let env = MainPageEnvironment(store: Store(), sessions: SessionStore())
            let page: MainPage
            switch name {
            case "settings": page = SettingsPage(env: env)
            case "accounts": page = AccountsPage(env: env)
            case "activity": page = ActivityPage(env: env)
            default: print("unknown page \(name)"); exit(2)
            }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.title = page.title
            window.contentViewController = page.viewController
            window.setContentSize(NSSize(width: 1100, height: 760))
            window.center()
            window.makeKeyAndOrderFront(nil)
            page.setVisible(true)
            // --png <path>: capture after the page settles, then exit (for screenshots).
            if let p = args.firstIndex(of: "--png"), p + 1 < args.count {
                let path = args[p + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    MainActor.assumeIsolated {
                        let v = page.viewController.view
                        if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                            v.cacheDisplay(in: v.bounds, to: rep)
                            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                        }
                        exit(0)
                    }
                }
            }
            withExtendedLifetime(page) { app.run() }
        }
        return true
    }
}
