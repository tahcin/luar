import AppKit

// When the first run shows, and which form of it (Onboarding.swift is the thing itself).
//
//   someone new                       the whole set-up, over the window, until a first session is started. Quitting halfway
//                                     opens the same step again
//   someone coming from the old look  the short form, once: what this is, and a first message. Nothing of theirs changes
//   "First steps" in the menu, ⌘K     the short form, and the four hints once more
//
// A test copy never shows it by itself, and does nothing on this Mac when it is asked for.

@MainActor
enum Welcome {
    // MARK: Once

    private static let shownKey = "akari.firstStepsShown", keptKey = "akari.onboarding"
    /// Not seen, or not finished, yet. A test copy and a preview that opens behind everything never show it by themselves.
    static var isDue: Bool { Look.akari && AppCopy.current != .test && !AppCopy.opensBehind && !UserDefaults.standard.bool(forKey: shownKey) }
    /// What waits until it has been seen (the card about Full Disk Access).
    static var afterwards: (() -> Void)?
    private static var waiting: NSObjectProtocol?
    private static var looking = false

    /// Once, after the window's first frame.
    static func atLaunch() {
        guard Look.akari else { return }
        Commands.hooks.firstSteps = { show() }
        Hints.start()
        guard isDue else { return }
        // Never used before: the window opens for it, once this Mac has been looked at.
        if MochiSettings.isNewcomer { setUp(); return }
        waiting = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { soon() }
        }
        soon()
    }
    /// A moment after the window came up, unless something is open over it.
    private static func soon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            MainActor.assumeIsolated {
                guard isDue, let wc = MainWindowController.existing, wc.isOpen, wc.window?.isKeyWindow == true, !wc.hasOverlay, MSheet.current == nil else { return }
                show(returning: true)
            }
        }
    }
    private static func stopWaiting() { if let w = waiting { NotificationCenter.default.removeObserver(w); waiting = nil } }

    // MARK: Showing it

    /// The short form. `from` is what the menu gives every sheet; this one is the window and grows out of nothing.
    static func show(from: NSView? = nil) { show(returning: false) }
    private static func show(returning: Bool) {
        guard Look.akari, OnboardingView.current == nil, TourView.current == nil else { return }
        let wc = MainWindowController.shared
        if !wc.isOpen { wc.present() }
        // It got as far as Home, and its lanterns still hang there: asked for again it goes back to its beginning from them.
        // With something else on the sheet the short form begins anew, and an unfinished set-up shows its Home.
        if let home = OnbHome.current {
            wc.dismissSheet()
            wc.dismissLauncher(focus: false)
            if home.hangs, home.string.window != nil, !home.string.isHiddenOrHasHiddenAncestor, !home.isTour, home.run.again || home.run.returning { home.back(); return }
            if home.isTour { Tour.open(in: wc, fromHome: home.hangs && home.string.window != nil && !home.string.isHiddenOrHasHiddenAncestor); return }
            // the set-up's own Home: the tour lies over it and comes back to it
            guard home.run.again || home.run.returning else { if wc.akari?.page !== home.page { _ = wc.akari?.firstHome(remembers: false) }; Tour.open(in: wc); return }
            home.end()
        }
        if AppCopy.current != .test { UserDefaults.standard.set(true, forKey: shownKey) }
        stopWaiting()
        guard returning else { Tour.open(in: wc); return }
        open(OnbRun(OnbFacts(), returning: true), LiveOnbWorld(), wc)
    }

    /// The whole set-up. Looks at this Mac first, so that the page never says what isn't so.
    static func setUp(_ given: OnbWorld? = nil) {
        let world = given ?? LiveOnbWorld()
        guard !looking, OnboardingView.current == nil else { return }
        looking = true
        world.look { f in
            looking = false
            let kept = UserDefaults.standard.dictionary(forKey: keptKey), wc = MainWindowController.shared
            let run = kept.map { OnbRun(f, kept: $0, chosen: world.project) } ?? OnbRun(f)
            if !wc.isOpen { wc.present() }
            // it had got as far as Home
            if run.here == .first { let home = OnbHome(run, world: world); _ = arrive(home, wc, world); home.hangs = true } else { open(run, world, wc) }
        }
    }

    static func open(_ run: OnbRun, _ world: OnbWorld, _ wc: MainWindowController, fromHome: Bool = false) {
        guard let window = wc.window else { return }
        wc.dismissSheet()
        wc.dismissLauncher(focus: false)
        let v = OnboardingView(run, world: world)
        v.frameBelow = wc.akari?.frame
        v.goHome = { home in arrive(home, wc, world) }
        v.onStep = { keep($0) }
        v.onTour = { Tour.open(in: wc, then: over) }
        v.onClose = {
            if let home = OnbHome.current { home.end(); Commands.run(.back) }
            if wc.tabs.selected != nil { wc.focusTerminal(nil) } else { _ = wc.akari?.page?.focusFirst() }
            over()
        }
        v.open(in: window, fromHome: fromHome)
    }
    private static func keep(_ r: OnbRun) { if !r.again, !r.returning, AppCopy.current != .test { UserDefaults.standard.set(r.kept, forKey: keptKey) } }

    /// Home with the row of lanterns over it.
    private static func arrive(_ home: OnbHome, _ wc: MainWindowController, _ world: OnbWorld) -> HomePage? {
        let short = home.run.again || home.run.returning
        home.onBack = { r in open(r, world, wc, fromHome: true) }
        home.onEnd = { _ in
            Hints.arm()
            if !short, AppCopy.current != .test { UserDefaults.standard.set(true, forKey: shownKey); UserDefaults.standard.removeObject(forKey: keptKey) }
            over()
        }
        if !short { FirstPrompt.readyTimeout = 30 * 60 }
        return wc.akari?.firstHome(remembers: short)
    }
    private static func over() { let next = afterwards; afterwards = nil; next?() }

    // MARK: Logging in from elsewhere

    /// Claude Code's own login, in a session of its own. The popover's "Log in" is this.
    static func logIn(_ a: Account) {
        MainWindowController.existing?.dismissSheet()
        FirstPrompt.queueLogin(for: Paths.home.path)
        MainWindowController.shared.startSession(account: a, folder: Paths.home.path)
    }
}
