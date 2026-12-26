import AppKit
import AVKit

// The line over the Preview page. Two views draw it from one model: today's header (PreviewHeader in Preview.swift) and
// the new look's bar below, which is one line without a ground: which file, and at the right what can be done with it.
// The page itself (PreviewPage) is the same for both.

enum PreviewAction {
    case back, forward, find, outline, openExternal, reveal, rendered, source, answer, answerPicker, loadImages
    // the new look's
    case editor, choose, more, newerAnswer
    // beside the tree in Files
    case changes, alone
    case close
}

struct PreviewModel: Equatable {
    var hasFile = false
    var name = ""
    var path = ""
    var canBack = false
    var canForward = false
    var hasToggle = false
    var source = false
    var canFind = false
    var findOpen = false
    var canOutline = false
    var outlineOpen = false
    // I1
    var isAnswer = false
    /// The "Rendered answer" button (a file is showing and the session has an answer), and its dot.
    var answerAvailable = false
    var answerBadge = false
    /// The earlier-answers picker on row 2.
    var canPick = false
    var pickerTitle = ""
    var pickerAttention = false
    /// The document has web images that aren't loaded.
    var canLoadImages = false
    /// New look: the file's path from the session's folder ("docs/release-2.4.md"), or what the answer is called.
    var place = ""
    /// New look: something an editor opens. A picture, a film or a PDF goes to its own app.
    var isText = true
    /// Beside the tree in Files: the tree chooses, so the name is only a name, with the marks of its row.
    var isBeside = false
    var marks = FileMarks.Facts()
    var isChanged = false
}

@MainActor protocol PreviewHead: NSView {
    var model: PreviewModel { get set }
    var onAction: ((PreviewAction) -> Void)? { get set }
    /// Where the outline and the earlier answers open.
    var outlineButton: NSView? { get }
    var pickerButton: NSView? { get }
}

// MARK: - The bar

/// `docs/release-2.4.md ⌄` at the left; at the right one thing the document offers, back and forward once there is
/// somewhere to go, … and the editor.
@MainActor final class PreviewBar: NSView, PreviewHead {
    var model = PreviewModel() { didSet { if model != oldValue { apply() } } }
    var onAction: ((PreviewAction) -> Void)?

    let choice = MButton("", style: .pick, symbol: "file")
    let more = MIconButton("more", label: "More for this file")
    private let offer = MButton("", style: .ghost)
    private let back = MIconButton("chevron.left", label: "Back"), forward = MIconButton("chevron.right", label: "Forward")
    private let editor = MIconButton("external", label: "Open in your editor")
    private let name = PreviewName()
    let close = MIconButton("close", label: "Close file")
    private var offers: (words: String, tip: String, action: PreviewAction)?

    var outlineButton: NSView? { model.canOutline ? more : nil }
    var pickerButton: NSView? { choice }
    /// The least the file's name keeps before the offer gives up its place; what it offers is in the menus too.
    private static let leastChoice = DT.Space.s48 * 3

    init() {
        super.init(frame: .zero)
        choice.trailingSymbol = "chevron-down"
        choice.accessibilityRoleValue = .popUpButton
        more.accessibilityRoleValue = .popUpButton
        choice.onClick = { [weak self] in self?.onAction?(.choose) }
        offer.onClick = { [weak self] in if let a = self?.offers?.action { self?.onAction?(a) } }
        for (b, a) in [(back, PreviewAction.back), (forward, .forward), (more, .more)] { b.onClick = { [weak self] in self?.onAction?(a) } }
        editor.onClick = { [weak self] in self.map { $0.onAction?($0.model.isText ? .editor : .openExternal) } }
        close.onClick = { [weak self] in self?.onAction?(.close) }
        for v in [choice, name, close, offer, back, forward, more, editor] as [NSView] { addSubview(v) }
        apply()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private func apply() {
        // With nothing open the page itself says what to do.
        choice.isHidden = !model.hasFile || model.isBeside
        name.isHidden = !model.hasFile || !model.isBeside
        close.isHidden = !model.hasFile
        let shuts = model.isAnswer ? "Close answer" : "Close file"
        if close.toolTip != shuts { close.toolTip = shuts; close.accessibilityText = shuts }
        name.place = model.place
        name.facts = model.marks
        name.toolTip = model.path
        choice.symbol = model.isAnswer ? "p-chat" : "file"
        more.isHidden = !model.hasFile
        editor.isHidden = !model.hasFile || model.isAnswer
        let words = model.isText ? "Open in your editor" : "Open in its own app"
        if editor.toolTip != words { editor.toolTip = words; editor.accessibilityText = words }
        let moves = model.hasFile && (model.canBack || model.canForward)
        back.isHidden = !moves; forward.isHidden = !moves
        back.isEnabled = model.canBack; forward.isEnabled = model.canForward
        back.disabledReason = model.canBack ? nil : "This is the first one you opened"
        forward.disabledReason = model.canForward ? nil : "This is the last one you opened"
        offers = model.pickerAttention ? ("Newer answer", "Claude has answered again since this one", .newerAnswer)
            : model.answerBadge ? ("New answer", "Claude’s answer, easier to read here", .answer)
            : model.canLoadImages ? ("Load images", "Load this document’s images from the web", .loadImages)
            : model.isChanged ? ("Show changes", "What changed in it since the last commit", .changes) : nil
        if let offers { offer.title = offers.words; offer.toolTip = offers.tip }
        choice.toolTip = model.isAnswer ? nil : model.path
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = DT.Size.control, s = DT.Size.iconButton
        var right = bounds.width - SidePanel.rowInset
        for b in [editor, more, forward, back] where !b.isHidden {
            b.frame = NSRect(x: right - s, y: ((bounds.height - s) / 2).rounded(), width: s, height: s)
            right -= s
        }
        let w = offer.intrinsicContentSize.width, left = SidePanel.rowInset
        offer.isHidden = offers == nil || right - w - DT.Space.s4 - left < (model.hasFile ? Self.leastChoice : 0)
        if !offer.isHidden {
            offer.frame = NSRect(x: right - w, y: 0, width: w, height: h)
            right -= w
        }
        // The cross stands right behind the name: it closes the file, not the panel.
        let room = max(0, right - DT.Space.s4 - left - s)
        let end: CGFloat
        if model.isBeside {
            let w = name.fit(max(0, room - DT.Space.s8 * 2))
            name.frame = NSRect(x: SidePanel.textInset, y: 0, width: w, height: h)
            end = name.frame.maxX + DT.Space.s8
        } else {
            name(within: room)
            choice.frame = NSRect(x: left, y: 0, width: min(room, choice.intrinsicContentSize.width), height: h)
            end = choice.frame.maxX
        }
        close.frame = NSRect(x: end, y: ((bounds.height - s) / 2).rounded(), width: s, height: s)
    }

    /// The whole path where it fits, else as much of its end as does: a file is known by its name.
    private func name(within room: CGFloat) {
        let around = choice.intrinsicContentSize.width - MType.width(choice.title, DT.font(.body))
        var parts = model.place.split(separator: "/", omittingEmptySubsequences: false).map(String.init), title = model.place
        while !model.isAnswer, parts.count > 1, around + MType.width(title, DT.font(.body)) > room {
            parts.removeFirst()
            title = parts.count == 1 ? parts[0] : "…/" + parts.joined(separator: "/")
        }
        if choice.title != title { choice.title = title }
        let spoken = model.isAnswer ? model.place : "File: " + model.name + ", in " + model.path
        if choice.accessibilityText != spoken { choice.accessibilityText = spoken }
    }
}

// MARK: - Its two menus

/// The project's Markdown files, so that the menu opens at once: read in the background when the page comes up and again
/// whenever the menu has been opened.
@MainActor final class PreviewFiles {
    private(set) var root: String?
    /// From the root, the nearest first.
    private(set) var markdown: [String] = []
    /// Every file, to find one by its name.
    private(set) var index: FileIndex?
    private var reading = false

    func look(in folder: String?) {
        if folder != root { root = folder; markdown = []; index = nil }
        guard let folder, !reading else { return }
        reading = true
        Git.background({ Self.find(folder) }) { [weak self] found in
            guard let self else { return }
            self.reading = false
            if self.root == folder { self.markdown = found.markdown; self.index = found.index } else { self.look(in: self.root) }
        }
    }

    private nonisolated static func find(_ root: String) -> (markdown: [String], index: FileIndex) {
        // Outside git only the folder itself and its docs: it may be the home folder.
        let all = (GitTrust.wait(root) == nil ? Git.listFiles(root: root) : nil) ?? DirList.read(root).filter { !$0.isDir }.map(\.name) + DirList.read(root + "/docs").filter { !$0.isDir }.map { "docs/" + $0.name }
        func key(_ p: String) -> (Int, Int, String) { (p.filter { $0 == "/" }.count, p.lowercased() == "readme.md" ? 0 : 1, p.lowercased()) }
        let markdown = all.filter { PreviewPage.markdownExts.contains(($0 as NSString).pathExtension.lowercased()) }
            .map { ($0, key($0)) }.sorted { $0.1 < $1.1 }.map(\.0)
        return (markdown, FileIndex(paths: all))
    }
}

@MainActor enum PreviewMenus {
    /// What the page can show: Claude's answers, the files it touched, what was open before, the project's Markdown. All of
    /// it is in memory; no group is longer than a look, the field finds the rest.
    struct Choices {
        var root: String?
        var current: String?
        var touched: [String] = [], markdown: [String] = [], recent: [String] = []
        var answers: [RenderedAnswer] = []
        var shownAnswer: String?, unseen = false
        var open: (URL) -> Void, answer: (RenderedAnswer) -> Void, browse: () -> Void
    }

    static func choose(_ c: Choices, in files: FileIndex?) -> PreviewChooser {
        var listed = Set<String>()
        let now = c.current.map { place(of: $0, from: c.root) }
        func isNow(_ p: String) -> Bool { now == place(of: p, from: c.root) }
        func group(_ title: String, _ paths: [String], _ most: Int) -> PreviewChooser.Group {
            var lines: [PreviewChooser.Line] = []
            for p in paths where lines.count < most && listed.insert(place(of: p, from: c.root)).inserted {
                lines.append(.init(title: (p as NSString).lastPathComponent, detail: folder(of: p, from: c.root), isShown: isNow(p)) { c.open(URL(fileURLWithPath: p)) })
            }
            return .init(title: title, lines: lines)
        }
        let answers = c.answers.suffix(6).reversed().enumerated().map { i, a in
            PreviewChooser.Line(title: a.title, detail: i == 0 && c.unseen ? "New" : PreviewPage.answerTime(a.at), icon: "p-chat", isShown: a.id == c.shownAnswer) { c.answer(a) }
        }
        // What is open is always in the list.
        var recent = c.recent
        if let now = c.current, !recent.contains(now) { recent.insert(now, at: 0) }
        let groups = [.init(title: "Claude’s answers", lines: answers), group("Changed by Claude", c.touched, 12), group("Opened before", recent, 8), group("Markdown", c.markdown, 24)]
        let search = files.map { FileSearch(index: $0, extra: nil) }, known = c.touched + c.recent
        return PreviewChooser(groups, find: { q in
            // Until the project has been read, what is known of it.
            let paths = search?.run(q) ?? known.filter { ($0 as NSString).lastPathComponent.localizedCaseInsensitiveContains(q) }
            return paths.prefix(40).map { p in
                let full = p.hasPrefix("/") ? p : (c.root ?? "") + "/" + p
                return .init(title: (full as NSString).lastPathComponent, detail: folder(of: full, from: c.root), isShown: isNow(full)) { c.open(URL(fileURLWithPath: full)) }
            }
        }, browse: c.browse)
    }

    /// "docs", or "~/Notes" for a file from elsewhere; nothing for one in the session's own folder.
    static func folder(of path: String, from root: String?) -> String {
        let place = place(of: path, from: root), dir = (place as NSString).deletingLastPathComponent
        return dir
    }
    static func place(of path: String, from root: String?) -> String {
        // macOS says one folder's name in two ways: /private/tmp and /tmp
        func bare(_ p: String) -> String { p.hasPrefix("/private/") ? String(p.dropFirst(8)) : p }
        if let root, bare(path).hasPrefix(bare(root) + "/") { return String(bare(path).dropFirst(bare(root).count + 1)) }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    /// Everything that is not worth a button of its own. (Closing has one, right behind the name.)
    static func more(_ m: PreviewModel, finder: @escaping () -> Void, _ act: @escaping (PreviewAction) -> Void) -> MMenu {
        var items: [MMenu.Item] = []
        func add(_ words: String, _ a: PreviewAction, key: String? = nil) { items.append(.row(MMenuRow(words, shortcut: key) { act(a) })) }
        if m.canFind { add(m.findOpen ? "Close find" : "Find in this file", .find, key: "⌘F") }
        if m.canOutline { add("Outline", .outline) }
        if m.hasToggle { add(m.source ? "Show it rendered" : "Show the source", m.source ? .rendered : .source) }
        if m.canLoadImages { add("Load images from the web", .loadImages) }
        if !m.isAnswer {
            if !items.isEmpty { items.append(.separator) }
            if m.isBeside { add("Open in Preview", .alone); if m.isChanged { add("Show changes", .changes) } } else { add("Show in Files", .reveal) }
            items.append(.row(MMenuRow("Show in Finder", action: finder)))
            if m.isText { add("Open in its own app", .openExternal) }
        }
        return MMenu(items, width: 220)
    }
}

// MARK: - A film or a recording

/// Lies on the paper as large as it is (a film never wider than the page), with round corners, instead of in a black box.
@MainActor final class PreviewMediaBox: NSView {
    private let player: AVPlayerView
    private var film = NSSize.zero { didSet { if film != oldValue { needsLayout = true } } }
    private var watch: NSKeyValueObservation?

    init(_ player: AVPlayerView) {
        self.player = player
        super.init(frame: .zero)
        player.wantsLayer = true
        player.layer?.cornerRadius = DT.Radius.control
        player.layer?.masksToBounds = true
        addSubview(player)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func follow(_ item: AVPlayerItem) {
        film = item.presentationSize
        watch = item.observe(\.presentationSize) { [weak self] i, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.film = i.presentationSize } }
        }
    }

    override func layout() {
        super.layout()
        let side = SidePanel.textInset, top = DT.Space.s12
        let room = NSSize(width: max(1, bounds.width - side * 2), height: max(1, bounds.height - top - side))
        var size = NSSize(width: room.width, height: DT.Space.s48)   // a recording is only its controls
        if film.width > 0, film.height > 0 {
            // The controls need some width of their own.
            let k = min(room.width / film.width, room.height / film.height, max(1, Self.least / film.width))
            size = NSSize(width: (film.width * k).rounded(), height: (film.height * k).rounded())
        }
        player.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: top, width: size.width, height: size.height)
    }
    private static let least = DT.Space.s48 * 7
}
