import AppKit

/// The small terminal of the first run: the command as it is run, then what it really says. A real one, on the step's own
/// paper: Anthropic's installer and Claude Code's login run in it, and a code the browser shows is pasted into it. Nothing
/// typed or printed here is read, except the last line of an installer that failed.
@MainActor final class OnbTerminal: NSView, TerminalCoreDelegate {
    /// Its lines are 18 high, as in the design; there is room for five, which is what the installer says at the end.
    static let line: CGFloat = 18, least: CGFloat = line * 5 + DT.Space.s8 * 2
    static var font: NSFont { DT.font(.mono) }
    private let core: SwiftTermCore
    /// Ended by itself, with its exit code (nil: it was killed). Not after `stop`.
    var onEnd: ((Int32?) -> Void)?
    private(set) var isRunning = false
    private var inset: NSSize { NSSize(width: DT.Space.s12, height: DT.Space.s8) }

    init(_ command: String) {
        core = SwiftTermCore(theme: Self.theme(dark: false))
        super.init(frame: NSRect(x: 0, y: 0, width: 464, height: Self.least))
        let f = Self.font as CTFont
        core.terminalView.lineSpacing = Self.line / ceil(CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f))
        core.delegate = self
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(core.view)
        say("\u{1b}[90m$\u{1b}[39m \(command)\r\n")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Terminal: \(command)")
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private static func theme(dark: Bool) -> TerminalTheme {
        var t = DT.terminalTheme(dark: dark)
        t.font = font
        // the paper it stands on is a sheet's, not the window's
        t.background = NSColor(cgColor: ArtColours.of(dark: dark).pop) ?? t.background
        return t
    }

    /// Words of ours, shown as if printed.
    func say(_ text: String) { core.terminalView.feed(text: text) }
    /// Only the command is there while nothing has been printed: then it is as low as that line.
    private(set) var isShort = true
    var onGrow: (() -> Void)?
    var height: CGFloat { isShort && lines.count < 2 ? Self.line + DT.Space.s8 * 2 : Self.least }
    private var look: Timer?
    /// Looks whether something was printed, five times a second and only until something was.
    private func waitForWords() {
        look = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.isShort, self.isRunning else { t.invalidate(); return }
                if self.lines.count > 1 { self.isShort = false; t.invalidate(); self.onGrow?() }
            }
        }
    }
    /// What stands on it, without the empty lines at its foot.
    var lines: [String] {
        var l = core.visibleText().split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        while l.last?.isEmpty == true { l.removeLast() }
        return l
    }

    func run(_ spawn: PtyHost.Spawn) {
        isRunning = true
        layoutSubtreeIfNeeded()
        core.start(alone: spawn, cols: 60, rows: 5)
        waitForWords()
    }
    func stop() { onEnd = nil; guard isRunning else { return }; isRunning = false; core.terminate() }

    // MARK: The keyboard

    @discardableResult func focus() -> Bool { window?.makeFirstResponder(core.terminalView) ?? false }
    var hasKeyboard: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) ?? false }

    // MARK: Layout

    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        // Low, it shows only its first line; the terminal itself keeps its size, so nothing it holds moves when it grows.
        core.view.frame = NSRect(x: inset.width, y: inset.height, width: max(0, bounds.width - inset.width * 2), height: max(bounds.height, Self.least) - inset.height * 2)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { core.setAttached(false); return }
        dress()
        layoutSubtreeIfNeeded()
        core.setAttached(true)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); dress() }
    private func dress() { core.apply(Self.theme(dark: DT.isDark(effectiveAppearance))) }

    // MARK: TerminalCoreDelegate

    func terminal(_ core: TerminalCore, titleChanged title: String) {}
    func terminal(_ core: TerminalCore, directoryChanged path: String) {}
    func terminal(_ core: TerminalCore, statusChanged status: ClaudeStatus) {}
    func terminal(_ core: TerminalCore, notification: TerminalNotification) {}
    func terminal(_ core: TerminalCore, exited code: Int32?) {
        guard isRunning else { return }
        isRunning = false
        look?.invalidate()
        // its last words may still be on their way
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in MainActor.assumeIsolated { self?.onEnd?(code) } }
    }
}
