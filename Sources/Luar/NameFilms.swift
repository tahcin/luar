import AppKit

// Their name on film (Film.swift): asked for on Home, changed, and said for the first time in the first run.
//   LUAR_LOOK=paper LUAR_SUPPORT_DIR=<scratch> Luar --film name-home|name-changes|name-first --debug-control [--light]
#if DEBUG
@MainActor enum NameFilms {
    private static func home(_ f: Film, _ set: (SampleWorld) -> Void = { _ in }) -> (HomePage, SampleWorld) {
        StartBox.forget()
        You.madeUp = "Mira Vale"
        let world = SampleWorld(busy: false)
        set(world)
        let p = HomePage(.home(project: nil), world: world)
        p.view.frame = f.root.bounds
        p.view.autoresizingMask = [.width, .height]
        f.root.addSubview(p.view)
        p.setVisible(true)
        f.settle()
        let c = p.parts.hello.convert(p.parts.hello.bounds, to: nil)
        f.crop = NSRect(x: c.minX - 24, y: f.window.contentView!.bounds.height - c.maxY - 28, width: c.width + 48, height: 116)
        return (p, world)
    }
    private static func key(_ f: Film, _ code: UInt16, _ s: String) {
        for down in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: down, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: f.window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) { f.window.sendEvent(e) }
        }
    }
    static let all: [Film.Scene] = [
        Film.Scene("name-home", "Home asks once, and greets them") { f in
            let (p, world) = home(f) { $0.asksName = true }
            f.wait(1.2)   // they read it first
            f.take("the question is pressed", for: 0.5) { if let q = p.parts.hello.parts.question { f.click(q) } }
            f.settle()
            f.take("Return", for: 0.6) { key(f, 36, "\r") }
            f.settle()
            f.expect("it greets them", p.parts.hello.said == "Good afternoon, Mira" && world.name == "Mira", p.parts.hello.said)
        },
        Film.Scene("name-changes", "Another name, a long one, none, and another hour") { f in
            let (p, world) = home(f) { $0.name = "Mira" }
            @MainActor func turn(_ title: String, _ change: @escaping @MainActor () -> Void) { f.take(title, for: 0.55) { change(); world.onChange?() }; f.settle() }
            turn("another name") { world.name = "Nilo" }
            turn("a long one: the line gets smaller") { world.name = "Maximiliana Theodora" }
            turn("and larger again") { world.name = "Mira" }
            turn("evening comes") { world.hour = 19 }
            turn("no name") { world.name = nil }
            turn("a name for the first time") { world.name = "Mira" }
            f.expect("it ends as it should", p.parts.hello.said == "Good evening, Mira" && p.parts.hello.size == 34, p.parts.hello.said)
        },
        Film.Scene("name-first", "They say their name in the first run", stage: .empty(NSSize(width: 1440, height: 900))) { f in
            let v = OnboardingView(OnbRun(OnbSample.facts(claude: false, logins: 0, projects: 0)), world: OnbSample())
            v.open(in: f.window)
            f.stands = 2   // the sign swings out, and the caret blinks
            f.settle(); f.wait(2.6)
            f.take("Begin", for: 1.5) { let t = CACurrentMediaTime(); v.walk(to: 1); print(String(format: "name-first | warming %.0f ms, then the step %.0f ms", OnboardingView.warmed * 1000, (CACurrentMediaTime() - t) * 1000)) }
            f.settle(); v.walk(to: 0); f.settle(); f.wait(0.5)
            f.take("Back, and again", for: 1.5) { v.walk(to: 1) }
            f.settle()
            for c in "Mira" { (f.window.firstResponder as? NSTextView)?.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)); f.wait(0.06) }
            f.take("Return", for: 1.4) { v.pressed(.go) }
            f.take("and on", for: 1.3) { }
            f.expect("the next step", v.run.here == .claude, v.run.here)
            v.close(); f.wait(0.2)
        },
    ]
}
#endif
