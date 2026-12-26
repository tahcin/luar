import AppKit

// A question that stands where it was asked (ui.css `ui-ask`; app.js, `confirmClose`): 272 wide, a title, a line or two,
// perhaps "Don't ask again", and two buttons. It grows out of the control that asked for it. The rest of the window stays
// as it is, without a scrim; a click there means no.

/// A question that stands in the way.
@MainActor struct Question {
    var title: String
    var message: String
    /// The button that does it, and the one that doesn't.
    var yes: String
    var no = "Cancel"
    /// It ends or throws away something: `yes` is red, and Return means no. False: `yes` is ink, and Return is yes.
    var destroys = true
    /// Shows "Don't ask again"; the answer is told with `yes`.
    var mayStop = false
}

/// Asks where it was asked. New look only.
@MainActor enum Ask {
    /// `view` nil or gone: in the middle of the window. `onYes` is told whether "Don't ask again" was ticked. Escape, a
    /// click outside and closing the window are no; a new question answers an open one with no.
    static func show(_ q: Question, from view: NSView?, in window: NSWindow? = nil, onNo: @escaping () -> Void = {}, onYes: @escaping (_ dontAskAgain: Bool) -> Void) {
        guard let w = view?.window ?? window ?? MainWindowController.existing?.window, w.contentView != nil else { onNo(); return }
        // the same one again before it was gone goes on from where it is
        let again = MAsk.shown.flatMap { $0.isDismissed && $0.asked === view && $0.question.title == q.title ? $0 : nil }
        MAsk.current?.answer(false)
        MPopover.current?.dismiss()
        let a = MAsk(q, anchor: view) { yes, stop in if yes { onYes(stop) } else { onNo() } }
        a.takeOver(again)
        a.attach(to: w)
        MAsk.shown = a
    }

    /// "Claude is still working": closing a session in the middle of something. Remembers "Don't ask again" itself
    /// (Settings, Sessions). Asks nothing when nothing would be cut short.
    static func beforeClosing(_ tab: TerminalTab, from view: NSView?, in window: NSWindow? = nil, close: @escaping () -> Void) {
        guard LuarSettings.warnBeforeClosingBusy, let busy = CloseCheck.busy(tab) else { close(); return }
        show(closing(busy), from: view, in: window) { stop in
            if stop { LuarSettings.warnBeforeClosingBusy = false }
            close()
        }
    }

    static func closing(_ b: CloseCheck.Busy) -> Question {
        switch b {
        case .claudeWorking:
            return Question(title: "Claude is still working", message: "Closing stops this turn. Files already changed stay as they are.", yes: "Stop and close", no: "Keep going", mayStop: true)
        case .claudeAsking:
            return Question(title: "Claude is waiting for you", message: "Closing ends the turn it is in, with its question unanswered. Files already changed stay as they are.",
                            yes: "Stop and close", no: "Keep it open", mayStop: true)
        case .command(let c):
            let name = c.count > 34 ? String(c.prefix(33)) + "…" : c
            return Question(title: "Something is still running", message: c == CloseCheck.unnamed ? "Closing stops the command in this shell." : "Closing stops “\(name)”.", yes: "Stop and close", no: "Keep it open", mayStop: true)
        }
    }
}

/// The question on the screen.
@MainActor final class MAsk: MOverlayHost {
    fileprivate(set) static weak var shown: MAsk?
    /// The open question; nil once it is answered.
    static var current: MAsk? { shown.flatMap { $0.isDismissed ? nil : $0 } }
    /// Another session comes to the front: a question belongs to the one it was asked in, so an open one is answered no.
    static func sessionChanged() { current?.answer(false) }
    static let width: CGFloat = 272

    let question: Question
    fileprivate weak var asked: NSView?
    /// Where it was asked from. Kept as a place: a row's × leaves with the pointer, which is on the question now.
    private var place: OriginPlace?
    private var told: ((Bool, Bool) -> Void)?
    private let card: Card
    private var above = false

    fileprivate init(_ q: Question, anchor: NSView?, _ told: @escaping (Bool, Bool) -> Void) {
        question = q
        asked = anchor
        place = anchor.map { OriginPlace($0) }
        self.told = told
        card = Card(q)
        super.init(content: card, scrim: false)
        card.yes.onClick = { [weak self] in self?.answer(true) }
        card.no.onClick = { [weak self] in self?.answer(false) }
        onDismiss = { [weak self] in self?.tell(false) }
        setAccessibilityElement(true)
        setAccessibilityRole(.sheet)
        setAccessibilitySubrole(.dialog)
        setAccessibilityModal(true)
        setAccessibilityLabel(q.title)
        setAccessibilityHelp(q.message)
    }
    required init?(coder: NSCoder) { fatalError() }

    func answer(_ yes: Bool) {
        guard !isDismissed else { return }
        let stop = card.tick?.isChecked ?? false, t = told
        told = nil
        dismiss()   // the keyboard is back where it was before anything happens
        t?(yes, yes && stop)
    }
    private func tell(_ yes: Bool) { let t = told; told = nil; t?(yes, false) }

    // MARK: Where

    override var contentInset: NSEdgeInsets { NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16) }
    override var growPoint: NSPoint? {
        let c = cardFrame()
        guard let a = place?.rect(in: self) else { return NSPoint(x: c.midX, y: c.midY) }
        return NSPoint(x: min(max(a.midX, c.minX), c.maxX), y: above ? c.maxY : c.minY)
    }
    override func cardFrame() -> NSRect {
        let s = NSSize(width: Self.width, height: card.height(Self.width - 32) + 32)
        guard let a = place?.rect(in: self) else {
            return NSRect(x: ((bounds.width - s.width) / 2).rounded(), y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
        }
        let (r, up) = Beside.frame(s, at: a, in: bounds)
        above = up
        return r
    }

    // MARK: Keys

    /// Scrolling behind it doesn't answer it.
    override func scrollWheel(with event: NSEvent) {}

    override func keyDown(with event: NSEvent) { if !keys(event) { super.keyDown(with: event) } }
    /// Return is the safe answer (or the plain yes), unless Tab went to another button; Tab and the arrows go around.
    private func keys(_ e: NSEvent) -> Bool {
        switch e.keyCode {
        case 53: answer(false)
        case 36, 76: if !e.isARepeat { answer(!question.destroys) }     // not the Return that opened it
        case 48: go(e.modifierFlags.contains(.shift) ? -1 : 1)
        case 123, 126: go(-1)
        case 124, 125: go(1)
        default: return false
        }
        return true
    }
    private func go(_ by: Int) {
        let stops = card.stops
        let now = stops.firstIndex { window?.firstResponder === $0 }
        KeyboardNav.begin()
        window?.makeFirstResponder(stops[((now ?? (by > 0 ? -1 : 0)) + by + stops.count) % stops.count])
    }

    /// Opened, the keyboard is on the safe button, so VoiceOver starts there and Space presses it.
    override func attach(to window: NSWindow) {
        super.attach(to: window)
        // Asked by a key: the ring says which button Return is.
        if NSApp?.currentEvent?.type == .keyDown { KeyboardNav.begin() }
        let first = question.destroys ? card.no : card.yes
        window.makeFirstResponder(first)
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: question.title + ". " + question.message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: What is on it

    final class Card: NSView {
        let title: MWords, message: MWords, yes: MButton, no: MButton
        let tick: MCheckbox?
        private let tickWords: MWords?
        var stops: [NSView] { [tick, no, yes].compactMap { $0 } }

        init(_ q: Question) {
            title = MWords(q.title, font: DT.font(.headline, .semibold))
            message = MWords(q.message, font: DT.font(.body), color: DT.ink2)
            yes = MButton(q.yes, style: q.destroys ? .ask : .primary)
            no = MButton(q.no, style: .secondary)
            tick = q.mayStop ? MCheckbox(label: "Don’t ask again") : nil
            tickWords = q.mayStop ? MWords("Don’t ask again", font: DT.font(.body), color: DT.ink2) : nil
            super.init(frame: .zero)
            for v in [title, message, tick, tickWords, no, yes] as [NSView?] { if let v { addSubview(v) } }
            if let tickWords { tickWords.setAccessibilityElement(false) }
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }

        func height(_ w: CGFloat) -> CGFloat { place(w, only: true) }
        override func layout() { super.layout(); _ = place(bounds.width, only: false) }
        private func place(_ w: CGFloat, only measure: Bool) -> CGFloat {
            var y: CGFloat = 0
            func put(_ v: NSView, _ r: NSRect) { if !measure { v.frame = r } }
            let t = title.size(within: w), m = message.size(within: w)
            put(title, NSRect(x: 0, y: y, width: w, height: t.height)); y += t.height + 4
            put(message, NSRect(x: 0, y: y, width: w, height: m.height)); y += m.height + 16
            if let tick, let tickWords {
                let s = tick.intrinsicContentSize, k = tickWords.intrinsicContentSize, h = max(s.height, k.height)
                put(tick, NSRect(x: 0, y: y + ((h - s.height) / 2).rounded(), width: s.width, height: s.height))
                put(tickWords, NSRect(x: s.width + 8, y: y + ((h - k.height) / 2).rounded(), width: k.width, height: k.height))
                y += h + 16
            }
            let a = yes.intrinsicContentSize, b = no.intrinsicContentSize
            // side by side, or one over the other when the words are long
            if a.width + b.width + 8 <= w {
                put(yes, NSRect(x: w - a.width, y: y, width: a.width, height: a.height))
                put(no, NSRect(x: w - a.width - 8 - b.width, y: y, width: b.width, height: b.height))
                return y + a.height
            }
            put(no, NSRect(x: 0, y: y, width: w, height: b.height))
            put(yes, NSRect(x: 0, y: y + b.height + 8, width: w, height: a.height))
            return y + b.height + 8 + a.height
        }
        /// The words beside the tick are part of it.
        override func mouseUp(with event: NSEvent) {
            if let tick, let tickWords, tickWords.frame.insetBy(dx: -8, dy: -4).contains(convert(event.locationInWindow, from: nil)) { tick.perform() } else { super.mouseUp(with: event) }
        }
        override func mouseDown(with event: NSEvent) {}
    }
}
