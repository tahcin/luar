import AppKit

// Text and search fields (house rules: Components.swift).

// MARK: - Text field and search field

/// A single-line input: 28 pt, 8 pt corners, bg-000 fill, hairline border; focused, the border becomes
/// the focus ring. The real NSTextField sits inside, borderless.
///
/// On paper (ui.css `ui-field`): 32 high on a quiet ground, a hairline under the pointer, 1.5 pt of ink while you write.
class MTextField: NSView, NSTextFieldDelegate, MHoverAware {
    let field = FocusField()
    var onChange: ((String) -> Void)?
    var onSubmit: ((String) -> Void)?
    /// Esc in the field (before the sheet or popover sees it). Return true if handled.
    var onCancel: (() -> Bool)?
    /// The arrow down (1) and up (-1), for a list that belongs to the field. Return true if handled.
    var onMove: ((Int) -> Bool)?
    /// On paper: what it stands on when that is itself the quiet ground (Settings' list).
    var ground = DT.sheet2 { didSet { needsDisplay = true } }
    var isEnabled = true { didSet { field.isEnabled = isEnabled; if Look.paper { field.alphaValue = isEnabled ? 1 : 0.5 }; needsDisplay = true } }
    var forceFocusRing = false { didSet { needsDisplay = true } }
    /// The filled style (search fields): a quiet wash, no outline at rest; the editing hairline only while
    /// it has keyboard focus (DESIGN.md §3b). The outlined style is for form inputs.
    var isFilled = false { didSet { needsDisplay = true } }
    fileprivate(set) var isFocused = false { didSet { needsDisplay = true; focusChanged() } }

    var stringValue: String {
        get { field.stringValue }
        set { field.stringValue = newValue; textChanged() }
    }

    init(placeholder: String = "", text: String = "") {
        super.init(frame: .zero)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        // An explicit, non-credential content type keeps AppKit's password / one-time-code AutoFill
        // heuristics off this field. Without it the first focus (the launcher's search on ⌘K) built a
        // Safari AutoFill window on the main thread: 40–70 ms, the worst stall in the launcher bench.
        field.contentType = .URL
        field.font = DT.font(.body)
        field.textColor = DT.text
        field.stringValue = text
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: DT.font(.body), .foregroundColor: DT.muted])
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.lineBreakMode = .byTruncatingTail
        field.delegate = self
        field.owner = self
        field.setAccessibilityLabel(placeholder)
        addSubview(field)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: DT.Size.field) }

    // NSTextField keeps 2 pt of its own at each side.
    var leadingInset: CGFloat { DT.look(DT.Space.s8, DT.Space.s12 - 2) }
    var trailingInset: CGFloat { DT.look(DT.Space.s8, DT.Space.s8 - 2) }

    /// On paper: the pointer is over it (forced by the catalogue).
    var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { if Look.paper { isHovered = p != nil && isEnabled } }

    /// The ground and edge of anything you type into.
    static func paintPaper(_ r: NSRect, focused: Bool, hovered: Bool, enabled: Bool, on ground: NSColor = DT.sheet2) {
        let radius = DT.Radius.control, ground = enabled ? ground : ground.withAlphaComponent(0.5)
        MDraw.shape(r, radius: radius, fill: ground)
        let w: CGFloat = focused ? 1.5 : 1
        guard focused || hovered || HighContrast.on else { return }
        (focused ? DT.ink : HighContrast.on ? DT.outline : DT.rule).setStroke()
        let p = MDraw.rounded(r.insetBy(dx: w / 2, dy: w / 2), radius - w / 2)
        p.lineWidth = w
        p.stroke()
    }

    override func layout() {
        super.layout()
        let h = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: leadingInset, y: ((bounds.height - h) / 2).rounded(), width: max(0, bounds.width - leadingInset - trailingInset), height: h)
    }

    func focusChanged() {}
    func textChanged() {}

    override func draw(_ dirtyRect: NSRect) {
        if Look.paper { Self.paintPaper(bounds, focused: isFocused || forceFocusRing, hovered: isHovered, enabled: isEnabled, on: ground); return }
        let r = bounds, radius = DT.Radius.control
        // Editing: the hairline darkens to a quiet neutral (the caret says the rest; the person found blue rings
        // ugly). The 2 pt focus ring only while navigating by keyboard (DESIGN.md §3).
        if isFilled {
            MDraw.shape(r, radius: radius, fill: DT.wash, stroke: isFocused ? DT.muted : nil)
        } else {
            MDraw.shape(r, radius: radius, fill: isEnabled ? DT.panel : DT.wash, stroke: isFocused ? DT.muted : DT.line2)
        }
        if forceFocusRing || (isFocused && KeyboardNav.active) { MDraw.focusRing(r, radius: radius) }
    }

    override func mouseDown(with event: NSEvent) { focus() }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    /// Puts the caret in the field on purpose (a click, ⌘F, the launcher opening, a dialog). Nothing else can:
    /// see FocusField.acceptsFirstResponder.
    @discardableResult
    func focus() -> Bool {
        field.focusRequested = true
        defer { field.focusRequested = false }
        return window?.makeFirstResponder(field) ?? false
    }

    func controlTextDidChange(_ obj: Notification) { textChanged(); onChange?(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { onSubmit?(field.stringValue); return onSubmit != nil }
        if sel == #selector(NSResponder.cancelOperation(_:)) { return onCancel?() ?? false }
        if sel == #selector(NSResponder.moveDown(_:)) { return onMove?(1) ?? false }
        if sel == #selector(NSResponder.moveUp(_:)) { return onMove?(-1) ?? false }
        return false
    }

    /// Tracks focus for the ring: becoming first responder hands off to the field editor.
    final class FocusField: NSTextField {
        weak var owner: MTextField?
        /// Set for the duration of MTextField.focus().
        var focusRequested = false
        /// Opening a panel or a window must never move the keyboard out of the terminal. So the field only takes focus when asked to, when
        /// clicked, or while the user is moving through controls with the keyboard (Tab) — never because
        /// AppKit picked it as the window's first key view.
        override var acceptsFirstResponder: Bool {
            guard super.acceptsFirstResponder, !isShutAway else { return false }
            if focusRequested || KeyboardNav.active { return true }
            switch NSApp.currentEvent?.type {
            case .leftMouseDown?, .rightMouseDown?, .otherMouseDown?: return true
            case .keyDown?: return NSApp.currentEvent?.keyCode == 48   // Tab
            default: return false
            }
        }
        override func resetCursorRects() { if !isShutAway { super.resetCursorRects() } }
        override func becomeFirstResponder() -> Bool {
            let ok = super.becomeFirstResponder()
            if ok { owner?.isFocused = true; Self.ink(currentEditor()) }
            return ok
        }
        /// Caret and selection in ink, as in the boxes one writes to Claude in: the system's are in its accent colour.
        static func ink(_ editor: NSText?) {
            guard Look.paper, let e = editor as? NSTextView else { return }
            e.insertionPointColor = DT.ink
            e.selectedTextAttributes = [.backgroundColor: DT.press]
        }
        override func textDidEndEditing(_ notification: Notification) {
            super.textDidEndEditing(notification)
            owner?.isFocused = false
        }
    }
}

/// A bare field with the caret in ink.
final class MInkField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { MTextField.FocusField.ink(currentEditor()) }
        return ok
    }
}

/// A text field with a magnifying glass and a clear button; Esc clears it first. Filled style.
final class MSearchField: MTextField {
    private lazy var clear = MIconButton("xmark.circle.fill", label: "Clear", size: .row) { [weak self] in
        self?.stringValue = ""
        self?.onChange?("")
    }

    override init(placeholder: String = "Search", text: String = "") {
        super.init(placeholder: placeholder, text: text)
        isFilled = true
        clear.isFocusable = false
        addSubview(clear)
        onCancel = nil
        textChanged()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var leadingInset: CGFloat { DT.look(DT.Space.s8 + 16 + DT.Space.s4, DT.Space.s12 + 16 + DT.Space.s8 - 2) }
    override var trailingInset: CGFloat { DT.Size.iconButtonInRow + DT.Space.s4 }

    override func layout() {
        super.layout()
        let s = DT.Size.iconButtonInRow
        clear.frame = NSRect(x: bounds.width - s - DT.look(2, DT.Space.s4), y: (bounds.height - s) / 2, width: s, height: s)
    }

    /// Over a list its sign stands in line with the rows' own.
    var iconInset = DT.Space.s12 { didSet { needsDisplay = true } }
    /// No cross while it has words (the catalogue's still picture).
    var hidesClear = false { didSet { textChanged() } }
    override func textChanged() { clear.isHidden = hidesClear || field.stringValue.isEmpty }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if Look.paper {
            MDraw.icon("search", size: 16, color: isEnabled ? DT.ink3 : DT.ink3.withAlphaComponent(0.5), in: NSRect(x: iconInset, y: 0, width: 16, height: bounds.height))
            return
        }
        MDraw.symbol("magnifyingglass", config: DT.Icon.row, color: DT.muted,
                     in: NSRect(x: DT.Space.s8, y: 0, width: DT.Size.leadingSlot, height: bounds.height))
    }

    override func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)), !field.stringValue.isEmpty {
            stringValue = ""
            onChange?("")
            return true
        }
        return super.control(control, textView: textView, doCommandBy: sel)
    }
}
