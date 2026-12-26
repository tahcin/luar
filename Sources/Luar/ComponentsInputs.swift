import AppKit

// Akari's places to write (docs/redesign/prototype/ui.css). One line in a form is MTextField, a search is MSearchField.
//
//   MTitleField("Name this project")          28 bold, no frame: the name of the thing the page is about
//   MWritingArea("Say what changed")             several lines on a quiet ground: a commit message, a pull request
//   MPromptBox()                              the box you talk to Claude from: Home, a project's page, New project

/// A text view that shows a placeholder, keeps a fixed line height and reports what happens to it.
@MainActor final class MWritingView: NSTextView, NSTextViewDelegate {
    var placeholder = "" { didSet { needsDisplay = true } }
    /// A step darker on Home and a project's page.
    var placeholderInk = DT.ink3 { didSet { needsDisplay = true } }
    /// Something was pasted or dropped: true when it was taken (a picture, a file) and is not to become words.
    var onPasteboard: ((NSPasteboard) -> Bool)? { didSet { if onPasteboard != nil { registerForDraggedTypes(ImageInput.dropTypes) } } }
    var onChange: ((String) -> Void)?
    var onFocus: ((Bool) -> Void)?
    /// Return without ⇧ (the prompt box sends with it). Return true when it was used.
    var onReturn: (() -> Bool)?
    var onCancel: (() -> Bool)?
    private(set) var line: CGFloat = 18
    private var owned: NSTextStorage?

    static func make(font: NSFont, line: CGFloat, ink: NSColor = DT.ink) -> MWritingView {
        let s = NSTextStorage(), l = NSLayoutManager(), c = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        s.addLayoutManager(l); l.addTextContainer(c)
        c.widthTracksTextView = true; c.lineFragmentPadding = 0
        let v = MWritingView(frame: .zero, textContainer: c)
        v.owned = s; v.line = line
        v.isRichText = false; v.importsGraphics = false; v.allowsUndo = true; v.drawsBackground = false; v.focusRingType = .none
        v.isAutomaticQuoteSubstitutionEnabled = false; v.isAutomaticDashSubstitutionEnabled = false; v.isAutomaticTextReplacementEnabled = false
        v.textContainerInset = .zero
        v.isVerticallyResizable = true; v.isHorizontallyResizable = false
        v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        v.insertionPointColor = DT.ink
        v.selectedTextAttributes = [.backgroundColor: DT.press]
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = line; p.maximumLineHeight = line
        v.font = font; v.textColor = ink; v.defaultParagraphStyle = p
        v.typingAttributes = [.font: font, .foregroundColor: ink, .paragraphStyle: p, .baselineOffset: MCodeBlock.lift(font, line)].merging(font.pointSize == 34 ? [.kern: -0.34] : [:]) { a, _ in a }
        v.delegate = v
        return v
    }
    /// The text, in the box's own type.
    var words: String {
        get { string }
        set { textStorage?.setAttributedString(NSAttributedString(string: newValue, attributes: typingAttributes)); needsDisplay = true }
    }
    var used: CGFloat {
        guard let l = layoutManager, let c = textContainer else { return line }
        l.ensureLayout(for: c)
        return max(line, l.usedRect(for: c).height)
    }
    func textDidChange(_ notification: Notification) { needsDisplay = true; onChange?(string) }
    func textView(_ v: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { return onReturn?() ?? false }
        if sel == #selector(NSResponder.cancelOperation(_:)) { return onCancel?() ?? false }
        // Tab leaves the box, as in a form
        if sel == #selector(NSResponder.insertTab(_:)) { window?.selectNextKeyView(nil); return true }
        if sel == #selector(NSResponder.insertBacktab(_:)) { window?.selectPreviousKeyView(nil); return true }
        return false
    }
    override func becomeFirstResponder() -> Bool { let ok = super.becomeFirstResponder(); if ok { onFocus?(true) }; return ok }
    override func resignFirstResponder() -> Bool { let ok = super.resignFirstResponder(); if ok { onFocus?(false) }; return ok }
    override func paste(_ sender: Any?) { if onPasteboard?(.general) != true { super.paste(sender) } }
    override func pasteAsPlainText(_ sender: Any?) { if onPasteboard?(.general) != true { super.pasteAsPlainText(sender) } }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { takes(sender) ? .copy : super.draggingEntered(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { takes(sender) ? .copy : super.draggingUpdated(sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { takes(sender) && onPasteboard?(sender.draggingPasteboard) == true || super.performDragOperation(sender) }
    private func takes(_ d: NSDraggingInfo) -> Bool {
        guard onPasteboard != nil else { return false }
        return ImageInput.hasImage(d.draggingPasteboard) || ImageInput.fileURLs(d.draggingPasteboard)?.isEmpty == false
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty, !placeholder.isEmpty, let f = font { MDraw.words(placeholder, in: NSRect(x: 0, y: 0, width: bounds.width, height: line), font: f, color: placeholderInk, line: line) }
    }
}

/// ui.css `ui-title`: the name of the thing a page is about, edited where it stands.
@MainActor final class MTitleField: NSView, NSTextFieldDelegate {
    let field: NSTextField = MInkField()
    var onChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?
    var stringValue: String { get { field.stringValue } set { field.stringValue = newValue } }

    init(_ placeholder: String, text: String = "") {
        super.init(frame: .zero)
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.contentType = .URL     // keeps AppKit's AutoFill off it (see MTextField)
        field.font = DT.pageTitle(); field.textColor = DT.ink; field.stringValue = text
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: DT.pageTitle(), .foregroundColor: DT.ink3])
        field.cell?.isScrollable = true; field.cell?.wraps = false
        field.delegate = self
        field.setAccessibilityLabel(placeholder)
        addSubview(field)
        setContentHuggingPriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 34) }
    override func layout() {
        super.layout()
        // the field keeps 2 pt at each side; its words start on the page's edge
        let h = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: -2, y: ((bounds.height - h) / 2).rounded() - ((window?.backingScaleFactor ?? 2) > 1 ? 0.5 : 0), width: bounds.width + 4, height: h)
    }
    func controlTextDidChange(_ obj: Notification) { onChange?(field.stringValue) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard sel == #selector(NSResponder.insertNewline(_:)), let onSubmit else { return false }
        onSubmit()
        return true
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }
}

/// ui.css `ui-area`. It is as high as its words, from 72 up to `maxHeight`, and scrolls after that.
@MainActor final class MWritingArea: NSView, MHoverAware {
    let text: MWritingView
    private let scroll = NSScrollView()
    var maxHeight: CGFloat = 240
    var isEnabled = true { didSet { text.isEditable = isEnabled; text.alphaValue = isEnabled ? 1 : 0.5; needsDisplay = true } }
    var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
    var forceFocusRing = false { didSet { needsDisplay = true } }
    private var focused = false { didSet { needsDisplay = true } }
    static let least: CGFloat = 72

    init(_ placeholder: String, text words: String = "") {
        text = MWritingView.make(font: DT.font(.body), line: DT.line(DT.TextStyle.body.size))
        super.init(frame: .zero)
        text.placeholder = placeholder
        text.words = words
        text.setAccessibilityLabel(placeholder)
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.documentView = text
        MScroll.install(scroll, reserve: false)
        addSubview(scroll)
        text.onFocus = { [weak self] in self?.focused = $0 }
        text.onChange = { [weak self] _ in self?.invalidateIntrinsicContentSize() }
        setContentHuggingPriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: min(maxHeight, max(Self.least, text.used + DT.Space.s16))) }
    override func layout() {
        super.layout()
        guard bounds.width > DT.Space.s24, bounds.height > DT.Space.s16 else { return }     // an inset larger than the view has no place at all
        scroll.frame = bounds.insetBy(dx: DT.Space.s12, dy: DT.Space.s8)
        text.frame.size.width = scroll.contentSize.width
        text.minSize = scroll.contentSize
    }
    override func draw(_ dirtyRect: NSRect) { MTextField.paintPaper(bounds, focused: focused || forceFocusRing, hovered: isHovered, enabled: isEnabled) }
    override func mouseDown(with event: NSEvent) { if isEnabled { window?.makeFirstResponder(text) } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Hover.join(self) }
    func pointerIs(at p: NSPoint?) { isHovered = p != nil && isEnabled }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; text.needsDisplay = true }
}

/// ui.css `ui-prompt`: raised paper with what you want to say in 15, choices below it at the left and the send button at
/// the right. The page gives it its choices and what sending does; the box is only the part.
@MainActor final class MPromptBox: MPaper {
    let text: MWritingView
    /// The choices under the words: `MButton(style: .pick)` for a project, an account, a branch.
    /// One that stays is left in its place: it may be pressed or have its menu open.
    var choices: [NSView] = [] {
        didSet {
            for v in oldValue where !choices.contains(where: { $0 === v }) { v.removeFromSuperview() }
            for v in choices where v.superview !== self { addSubview(v) }
            needsLayout = true
        }
    }
    /// Only the words, without the row of choices and the send button.
    let bare: Bool
    let send = MIconButton("arrow-up", label: "Send (↩)", size: .send)
    var onSend: ((String) -> Void)?
    var onChange: ((String) -> Void)?
    /// A GitHub issue that was pasted: its title stands where the link was.
    var issue: (number: Int, title: String)? { didSet { showIssue() } }
    var onLeaveIssueOut: (() -> Void)?
    /// Pictures that go with the words, as small prints above them. Set `takesPictures` and they can be pasted and
    /// dropped; any other file becomes its path, as in the terminal.
    var pictures: [URL] = [] { didSet { if pictures != oldValue { showPictures() } } }
    var takesPictures = false { didSet { text.onPasteboard = takesPictures ? { [weak self] pb in self?.take(pb) == true } : nil } }
    /// ⌘↩, whatever is written: a session without a first prompt, or New project's Create.
    var onCommandReturn: (() -> Bool)?
    /// Being started: nothing can be sent twice.
    var isBusy = false { didSet { if isBusy != oldValue { text.isEditable = !isBusy; judge(text.words) } } }
    private var prints: [Print] = []
    private let scroll = NSScrollView()
    private var issueLine: IssueLine?
    private let glow = MLayerView(border: NSColor(name: nil) { (DT.isDark($0) ? PaperTable.dark : .light).ink.withAlphaComponent(HighContrast.on ? 1 : 0.26) }, radius: DT.Radius.sheet + 1)
    static let line: CGFloat = 22, least: CGFloat = 44, most: CGFloat = 160

    init(placeholder: String = "What should Claude do?", bare: Bool = false) {
        text = MWritingView.make(font: DT.lead(), line: Self.line)
        self.bare = bare
        super.init(lift: .sheet, fill: .pop, radius: DT.Radius.sheet)
        text.placeholder = placeholder
        text.setAccessibilityLabel(placeholder)
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.documentView = text
        MScroll.install(scroll, reserve: false)
        glow.isHidden = true
        for v in [glow, scroll] as [NSView] { addSubview(v) }
        if !bare { addSubview(send) }
        send.isEnabled = false
        send.disabledReason = "Write what Claude should do first"
        send.onClick = { [weak self] in self?.submit() }
        text.onFocus = { [weak self] on in
            guard let self else { return }
            self.glow.isHidden = !on
            if on { MMotion.appear(self.glow, duration: DT.Motion.slide) }
        }
        text.onChange = { [weak self] s in self?.changed(s) }
        text.onReturn = { [weak self] in
            guard let self, self.showsSend, NSApp.currentEvent?.modifierFlags.contains(.shift) != true else { return false }
            self.submit()
            return true
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    var words: String { get { text.words } set { text.words = newValue; changed(newValue) } }
    private func judge(_ s: String) {
        send.isEnabled = !isBusy && refuses == nil && (issue != nil || !pictures.isEmpty || !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        send.disabledReason = refuses ?? (isBusy ? "It is being started" : "Write what Claude should do first")
    }
    private func changed(_ s: String) {
        judge(s)
        invalidateIntrinsicContentSize()
        needsLayout = true
        onChange?(s)
    }
    private func submit() { if send.isEnabled { onSend?(text.words) } else if !isBusy { send.refuse() } }
    /// New project has a button of its own that says what it does: no send button, and Return starts a new line.
    var showsSend = true { didSet { send.isHidden = !showsSend; invalidateIntrinsicContentSize(); needsLayout = true } }
    private var barHeight: CGFloat { showsSend ? DT.Size.field : DT.Size.control }
    /// Why nothing can be sent from here at all.
    var refuses: String? { didSet { if refuses != oldValue { judge(text.words) } } }

    private func take(_ pb: NSPasteboard) -> Bool {
        let kinds: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"]
        if let files = ImageInput.fileURLs(pb), !files.isEmpty {
            let shown = files.filter { kinds.contains($0.pathExtension.lowercased()) }, other = files.filter { !shown.contains($0) }
            pictures += shown.filter { !pictures.contains($0) }
            if !other.isEmpty { text.insertText(ImageInput.quotedPaths(other), replacementRange: text.selectedRange()) }
            return true
        }
        guard !ImageInput.hasPlainText(pb), ImageInput.hasImage(pb), let u = ImageInput.saveImage(from: pb, folder: "pasted") else { return false }
        pictures.append(u)
        return true
    }
    private func showPictures() {
        prints.forEach { $0.removeFromSuperview() }
        prints = pictures.enumerated().map { i, u in Print(u, i + 1) { [weak self] in self?.pictures.removeAll { $0 == u } } }
        prints.forEach(addSubview)
        changed(text.words)
    }

    /// One picture, 48 square, with a cross that comes up under the pointer.
    private final class Print: MInteractiveView {
        static let side: CGFloat = 48
        private let out: MIconButton
        private var image: NSImage?
        init(_ url: URL, _ n: Int, leave: @escaping () -> Void) {
            out = MIconButton("close", label: "Leave the picture out", size: .row, action: leave)
            out.iconSize = 12
            super.init(frame: .zero)
            accessibilityText = "Picture \(n), \(url.lastPathComponent)"
            accessibilityRoleValue = .image
            isFocusable = false
            out.alphaValue = 0
            addSubview(out)
            // a small copy, read off the main thread: a photo from a phone is many megabytes
            DispatchQueue.global(qos: .userInitiated).async {
                let o = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 192] as CFDictionary
                let small = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, o) }
                DispatchQueue.main.async { [weak self] in
                    self?.image = small.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
                    self?.needsDisplay = true
                }
            }
            NotificationCenter.default.addObserver(self, selector: #selector(keys), name: KeyboardNav.didChange, object: nil)
        }
        required init?(coder: NSCoder) { fatalError() }
        @objc private func keys() { out.alphaValue = isHovered || KeyboardNav.active ? 1 : 0 }
        override func hoverChanged() { super.hoverChanged(); keys() }
        override func stateWash() -> DT.Wash? { nil }
        override func layout() { super.layout(); let s = out.intrinsicContentSize; out.frame = NSRect(x: bounds.width - s.width, y: 0, width: s.width, height: s.height) }
        override func draw(_ dirtyRect: NSRect) {
            let p = MDraw.rounded(bounds, DT.Radius.control)
            NSGraphicsContext.saveGraphicsState()
            p.addClip()
            DT.sheet2.setFill(); bounds.fill()
            if let image, image.size.width > 0, image.size.height > 0 {
                let k = max(bounds.width / image.size.width, bounds.height / image.size.height), z = NSSize(width: image.size.width * k, height: image.size.height * k)
                image.draw(in: NSRect(x: bounds.midX - z.width / 2, y: bounds.midY - z.height / 2, width: z.width, height: z.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            NSGraphicsContext.restoreGraphicsState()
            MDraw.shape(bounds, radius: DT.Radius.control, fill: nil, stroke: DT.hair)
        }
    }
    private func showIssue() {
        issueLine?.removeFromSuperview()
        issueLine = issue.map { IssueLine($0.number, $0.title) { [weak self] in self?.issue = nil; self?.onLeaveIssueOut?() } }
        if let issueLine { addSubview(issueLine) }
        changed(text.words)
    }

    private var printsTop: CGFloat { DT.Space.s16 + (issueLine == nil ? 0 : DT.Size.controlInRow + DT.Space.s4) }
    private var top: CGFloat { printsTop + (prints.isEmpty ? 0 : Print.side + DT.Space.s12) }
    /// The least height of the words, and the most: a first message for a new project gets a line more.
    var least = MPromptBox.least { didSet { invalidateIntrinsicContentSize(); needsLayout = true } }
    private var wordsHeight: CGFloat { min(Self.most, max(least, text.used)) }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: top + wordsHeight + (bare ? 0 : DT.Space.s4 + barHeight) + DT.Space.s12)
    }
    override func layout() {
        super.layout()
        let left = DT.Space.s16, right = bounds.width - DT.Space.s12
        glow.frame = bounds.insetBy(dx: -1, dy: -1)
        issueLine?.frame = NSRect(x: left, y: DT.Space.s16, width: right - left, height: DT.Size.controlInRow)
        for (i, p) in prints.enumerated() { p.frame = NSRect(x: left + CGFloat(i) * (Print.side + DT.Space.s8), y: printsTop, width: Print.side, height: Print.side) }
        scroll.frame = NSRect(x: left, y: top, width: right - left, height: wordsHeight)
        text.frame.size.width = scroll.contentSize.width
        text.minSize = scroll.contentSize
        guard !bare else { return }
        let row = NSRect(x: left - DT.Space.s8, y: top + wordsHeight + DT.Space.s4, width: right - left + DT.Space.s8, height: barHeight)
        let s = send.intrinsicContentSize
        send.frame = NSRect(x: row.maxX - s.width, y: row.minY, width: s.width, height: s.height)
        var x = row.minX
        for c in choices {
            let z = c.intrinsicContentSize
            c.frame = NSRect(x: x, y: row.minY + ((row.height - z.height) / 2).rounded(), width: min(z.width, max(0, (showsSend ? send.frame.minX - DT.Space.s4 : row.maxX) - x)), height: z.height)
            x += z.width + DT.Space.s4
        }
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(text) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 36, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, window?.firstResponder === text, onCommandReturn?() == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    private final class IssueLine: NSView {
        let number: Int, title: String
        private let out: MIconButton
        init(_ number: Int, _ title: String, leave: @escaping () -> Void) {
            self.number = number; self.title = title
            out = MIconButton("close", label: "Leave the issue out", size: .row, action: leave)
            out.iconSize = 12
            super.init(frame: .zero)
            addSubview(out)
            setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Issue \(number), \(title)")
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func layout() { super.layout(); let s = out.intrinsicContentSize; out.frame = NSRect(x: min(titleEnd + DT.Space.s8, bounds.width - s.width), y: 0, width: s.width, height: s.height) }
        private var numberWidth: CGFloat { ceil(MType.line("#\(number)", DT.lead()).width) }
        private var titleEnd: CGFloat { numberWidth + DT.Space.s8 + ceil(MType.line(title, DT.lead(.medium)).width) }
        override func draw(_ dirtyRect: NSRect) {
            MDraw.words("#\(number)", in: NSRect(x: 0, y: 0, width: numberWidth + 1, height: bounds.height), font: DT.lead(), color: DT.ink3, line: 22)
            let x = numberWidth + DT.Space.s8
            MDraw.words(title, in: NSRect(x: x, y: 0, width: out.frame.minX - DT.Space.s8 - x, height: bounds.height), font: DT.lead(.medium), color: DT.ink, line: 22)
        }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}
