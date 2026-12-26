import AppKit
import AVKit
import ImageIO
import Quartz
import UniformTypeIdentifiers

// R1: the Preview page of the side panel (spec 9a). Shows one local file at a time:
//   - Markdown: rendered by MarkdownView (R1b), with a Rendered/Source toggle, an outline and find
//   - code and plain text: a read-only SF Mono text view with light syntax colouring and find
//   - images: our own zoomable view (pinch, ⌘+ ⌘− ⌘0, double-click, drag to pan)
//   - video and audio: AVPlayerView with its controls; ← → scrub, Space plays, never playing while hidden
//   - everything else (PDF, office documents, folders…): Quick Look
//
// Felt performance (spec 9b.6, 9b.7): opening a file puts its name in the header within the frame; type
// detection, reading, colouring and image decoding run on a utility queue. What was on screen stays until
// the new content is ready (a late-painting one, Quick Look, media or the web view, is swapped in once it
// has painted); a quiet skeleton shows only after `placeholderDelay` with nothing new. A live reload keeps
// what's on screen the same way.
//
// Cost (spec 6a): every content view is made when a file needs it and dropped when the file changes
// type or the page is hidden (Quick Look is closed, the player paused, the shared web view released
// after a short grace). The file is watched with FSWatch only while the page is on screen; coming back
// re-checks its modification date once. No timers.
//
// Keys while focus is inside the page: ⌘F find (Markdown and code), ⌘G / ⇧⌘G next / previous match,
// ⌘+ ⌘− ⌘0 zoom an image, Esc closes the find bar.
//
// I1 (spec 9c.4): the page also shows "Rendered answer": the selected session's latest qualifying Claude answer
// (RenderedAnswers.swift), drawn by the same MarkdownView with KaTeX for math, with Rendered | Source and an
// "earlier answers" picker. It is an entry in the page's history like a file (`Entry.answer`), so Back returns to
// the file that was showing. It never takes over a file the user is reading: a new answer then only badges the
// header's "Rendered answer" button. While the answer view is on screen it follows the latest answer in place,
// unless the reader has scrolled into the current one (then it stays, and the picker says a newer one is there).
//
// Web images in Markdown (README badges) aren't loaded: the page shows placeholders, and row 2 gets "Load images"
// while there are any. It counts for the document on screen until another one is shown (MarkdownView).

@MainActor
final class PreviewPage: SidePanelPage, SidePanelFocusable {
    let pageId = "preview"
    let title = "Preview"
    let symbolName = "eye"
    let view: NSView

    fileprivate enum Kind: String {
        case markdown, richText, code, image, quickLook, media, missing, unreadable
        /// Kinds with a rendered form and a text source.
        var hasSource: Bool { self == .markdown || self == .richText }
    }

    /// What's actually on screen for the current file.
    private enum Display: String { case empty, markdown, code, image, quickLook, media }

    private struct Entry: Equatable {
        var url: URL
        var line: Int?
        /// The rendered answer view (I1), not a file: `url` is only a marker.
        var answer = false
    }

    private static let answerEntry = Entry(url: URL(string: "mochi-answer:rendered")!, line: nil, answer: true)

    /// What identifies one version of a file on disk: an atomic save (rename over) changes the inode
    /// even when the time and size match.
    private struct FileStamp: Equatable, Sendable {
        var sec: Int, nsec: Int, size: Int64, inode: UInt64
    }

    /// What the background load hands back.
    private enum Payload {
        case none
        case markdown(String)
        case code(SyntaxColor.Result, wraps: Bool)
        case image(PreviewImage.Decoded)
        case unreadable
    }

    /// Beside the tree in Files: the page shows what is chosen there, and has no history, no menu of files and no answers.
    private let beside: PreviewBeside?
    /// The load that still counts: one that waits behind it isn't begun.
    private let wanted = Locked(0)
    #if DEBUG
    /// Files really read, for the checks.
    nonisolated static let reads = Locked(0)
    #endif
    private var focusesNext = false
    private let root = PreviewRootView()
    /// Today's header, or the new look's bar (PreviewBar.swift).
    private let header: PreviewHead = Look.akari ? PreviewBar() : PreviewHeader()
    private let findBar = PreviewFindBar()
    private let card = MCard(fill: DT.panel, border: DT.line)
    private let content = NSView()
    private let skeleton = PreviewSkeleton()
    private var emptyView: NSView?

    private var current: Entry?
    private var kind: Kind = .missing
    private var display: Display = .empty
    private var emptyMode: EmptyMode = .nothing
    private var showSource = false
    private var backStack: [Entry] = []
    private var forwardStack: [Entry] = []
    private static let maxHistory = 30
    private var visible = false
    private var watch: FSWatch?
    /// Modification time, size and file id at the last load, so spurious events and re-shows don't reload.
    private var stamp: FileStamp?
    private var generation = 0
    private var releaseWork: DispatchWorkItem?
    /// Nothing under ~150 ms: a file that loads faster never shows the skeleton (spec 9b.7).
    private static let placeholderDelay: TimeInterval = 0.15
    /// Quick Look has no "painted" signal: its view stays transparent this long over what was there.
    private static let quickLookSettle: TimeInterval = 0.12
    private var skeletonWork: DispatchWorkItem?
    /// Views of the previous display kept under a late-painting one until it has painted, so the card
    /// never goes empty in between; and the late view itself (Quick Look, player) while it's still clear.
    private var retiring: [NSView] = []
    private var lateView: NSView?
    private var lateWork: DispatchWorkItem?
    private var playerWatch: [NSKeyValueObservation] = []
    /// Seconds the shared web view outlives the page being hidden or a non-Markdown file being shown,
    /// so flipping between pages or files doesn't rebuild it.
    private static let webGrace: TimeInterval = 20
    private static let work = DispatchQueue(label: "mochi.preview", qos: .userInitiated)

    private var quickLook: QLPreviewView?
    private var looks: [(url: URL, state: Any)] = []
    private var playerView: PreviewPlayerView?
    private var code: PreviewCodeView?
    private var markdown: MarkdownView?
    private var image: PreviewImageView?
    private weak var outlinePopover: MPopover?
    /// Where to land after Source ↔ Rendered (QA A-11): the heading at the top of the old view (index among
    /// h1–h4, -1 above the first), else the scroll fraction. Applied once the new view has its content.
    private struct ViewAnchor { var heading: Int; var fraction: Double }
    private var pendingAnchor: ViewAnchor?
    private var anchorToken = 0

    fileprivate enum EmptyMode: Equatable { case nothing, closed([String], Bool), choose(URL?), deleted(URL), missing(URL), unreadable(URL), noRenderer, noAnswer }

    // I1: rendered answers.
    /// The answer picked from the "earlier answers" list (or held while the reader was scrolled), nil = the latest.
    private var answerPinned: String?
    /// A newer answer arrived while the reader was scrolled into the one on screen.
    private var newerAnswerWaiting = false
    /// The answer on screen (its id) and the session the answers belong to.
    private var shownAnswerId: String?
    private var answersTab: UUID?
    /// Bumped by every file open, so a deferred "show the unseen answer" never overrides one.
    private var fileOpens = 0
    private var answersWatch: NSObjectProtocol?
    // The new look: what the file menu lists beside the answers.
    private var context = SidePanelContext(isClaude: false)
    private let files = PreviewFiles()
    /// What the shown session has open, and had before (PreviewChooser.swift); beside the tree: the files chosen there.
    private var memory = PreviewMemory()
    /// Back and forward, of the sessions not shown.
    private var ways: [UUID: (back: [Entry], forward: [Entry])] = [:]
    /// Just opened, and not drawn yet: it opens where it was left. `spots`: how far down, for text.
    private var isFresh = false
    private var spots: [String: CGFloat] = [:]
    /// For a picture only.
    private var posedTouched: [String]?

    /// Scrolled past this into an answer counts as reading it (a new answer then waits).
    private static let readingScroll: Double = 24

    init(beside: PreviewBeside? = nil) {
        self.beside = beside
        view = root
        if let a = PreviewDebug.appearance { root.appearance = a }
        if Look.akari {
            findBar.isHidden = true
            for v in [content, header, findBar, fade] { root.addSubview(v) }
            root.onLayout = { [weak self] in self?.place() }
        } else {
            // The card sits on the 8 pt list inset at the left (Files, Diff, Tasks) and ends on the panel's one right edge,
            // 12 in, with 12 under it (SW-3, SW-7); the header runs full width.
            let cardHost = NSView()
            pin(card, in: cardHost, insets: NSEdgeInsets(top: 0, left: DT.Space.s8, bottom: SidePanel.cardInset, right: SidePanel.trailingInset))
            let column = NSStackView(views: [header, findBar, cardHost])
            column.orientation = .vertical
            column.alignment = .width
            column.spacing = DT.Space.s4
            column.setCustomSpacing(DT.Space.s8, after: header)   // 8 under the header, like Files, Diff and Tasks
            column.detachesHiddenViews = true
            cardHost.setContentHuggingPriority(.defaultLow, for: .vertical)
            card.setContentHuggingPriority(.defaultLow, for: .vertical)
            findBar.isHidden = true
            pin(column, in: root)
            // 4 pt inside the card's 12 pt corners: square content never pokes past the curve (no layer clip).
            let inset = DT.Space.s4
            pin(content, in: card, insets: NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset))
        }
        // Layers, so what's in the card crossfades when the skeleton or the old content gives way (MMotion).
        content.wantsLayer = true
        skeleton.wantsLayer = true
        pin(skeleton, in: content)
        skeleton.isHidden = true
        header.onAction = { [weak self] in self?.headerAction($0) }
        findBar.onSearch = { [weak self] q, dir in self?.find(q, dir) }
        findBar.onClose = { [weak self] in self?.closeFind() }
        root.onKeyEquivalent = { [weak self] e in self?.keyEquivalent(e) ?? false }
        guard beside == nil else { showEmpty(.choose(beside?.suggestion())); refreshHeader(); return }
        installDebugHook()
        answersWatch = NotificationCenter.default.addObserver(forName: .mochiRenderedAnswersChanged, object: nil, queue: .main) { [weak self] n in
            let arrived = n.userInfo?["arrived"] as? Bool ?? false
            MainActor.assumeIsolated { self?.answersChanged(arrived: arrived) }
        }
        answersTab = RenderedAnswers.shared.tabId
        showEmpty(.nothing)
        refreshHeader()
    }

    private let fade = PreviewFade(.top)

    /// The new look: the bar level with the other pages' first line, the find field under it while it is open, and the
    /// document on the rest of the paper. What scrolls away fades out just under the bar.
    private func place() {
        let w = root.bounds.width, bar = DT.Size.control
        // level with the other pages' first line; beside the tree with the middle of the folder's name
        header.frame = NSRect(x: 0, y: DT.Space.s8 + (beside == nil ? 0 : ((DT.line(DT.pageTitle().pointSize) - bar) / 2).rounded()), width: w, height: bar)
        var y = header.frame.maxY
        if !findBar.isHidden {
            findBar.frame = NSRect(x: 0, y: y + DT.Space.s8, width: w, height: DT.Size.field)
            y = findBar.frame.maxY
        }
        if current == nil { y = 0 }
        content.frame = NSRect(x: 0, y: y, width: w, height: max(0, root.bounds.height - y))
        fade.frame = NSRect(x: 0, y: y, width: w, height: DT.Space.s12)
        fade.isHidden = display != .markdown && display != .code
    }

    deinit {
        // The panel dropped this page (closed for good): release everything now, not after the grace.
        let ql = quickLook, md = markdown
        if let answersWatch { NotificationCenter.default.removeObserver(answersWatch) }
        MainActor.assumeIsolated {
            ql?.close()
            if !MarkdownView.isShown(elsewhereThan: md) { MarkdownView.releaseShared() }
        }
    }

    // MARK: SidePanelPage

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        if v {
            if Look.akari, beside == nil { files.look(in: context.cwd) }
            releaseWork?.cancel()
            releaseWork = nil
            warmList()
            // I1: the user brought Preview up (often from the dot on its icon): a rendered answer they haven't
            // seen shows, unless a file open lands in this same turn (OpenRouter shows the page, then the file).
            let opens = fileOpens
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.beside == nil, self.visible, opens == self.fileOpens else { return }
                    let ra = RenderedAnswers.shared
                    if ra.enabled, ra.latest != nil, self.current?.answer != true, ra.hasUnseen || self.current == nil, !self.memory.closed { self.showAnswer() }
                }
            }
            guard current != nil else { return }
            // Bring back what hiding released, and catch up with changes made while hidden (the stamp
            // is compared off the main thread inside load). A released web view leaves the last snapshot
            // (MarkdownView's poster) up meanwhile; without one the skeleton follows after its delay.
            let rebuild = needsRebuild()
            if rebuild { armSkeleton() }
            load(keepScroll: true, onlyIfChanged: !rebuild)
            startWatching()
        } else {
            stopWatching()
            if display == .markdown { MarkdownView.rememberScroll() }
            playerView?.player?.pause()
            outlinePopover?.dismiss()
            releaseQuickLook()
            scheduleWebRelease()
        }
        PreviewDebug.write(self)
    }

    /// "Focus Side Panel": the document takes the keyboard, to scroll, to select and for ⌘F. Today's look has none.
    func focusPrimary() -> Bool {
        guard Look.akari else { return false }
        switch display {
        case .markdown: markdown?.focus()
        case .code: code?.focus()
        case .media: view.window?.makeFirstResponder(playerView)
        case .image: image?.focus()
        case .quickLook: view.window?.makeFirstResponder(quickLook)
        case .empty: return false
        }
        return true
    }

    func setContext(_ context: SidePanelContext) {
        guard Look.akari else { return }
        let moved = context.cwd != self.context.cwd, was = self.context.tabId
        self.context = context
        if beside == nil, context.tabId != was { turn(from: was, to: context.tabId) }
        if beside == nil, visible, moved || files.root != context.cwd { files.look(in: context.cwd) }
        if moved { refreshHeader() }
    }

    // MARK: Opening

    /// Shows a local file (OpenRouter.showFile lands here). `line` jumps to and highlights that line.
    func open(_ url: URL, line: Int?) {
        fileOpens += 1
        let entry = Self.splitLineSuffix(Entry(url: url.standardizedFileURL, line: line))
        if let current, current.url == entry.url {
            self.current = entry
            if entry.line != nil, kind == .markdown, !showSource { showSource = true }
            load(keepScroll: entry.line == nil)
            return
        }
        if let current, beside == nil {
            backStack.append(current)
            if backStack.count > Self.maxHistory { backStack.removeFirst() }
        }
        forwardStack.removeAll()
        show(entry)
    }

    // MARK: Opened, closed, and remembered

    /// Another session: what it had open, or that nothing was.
    private func turn(from old: UUID?, to new: UUID?) {
        if let old { ways[old] = (backStack, forwardStack) }
        let way = new.flatMap { ways[$0] }
        backStack = way?.back ?? []; forwardStack = way?.forward ?? []
        memory = new.flatMap(PreviewMemories.of) ?? PreviewMemory()
        let next: Entry? = memory.open.map { $0 == PreviewMemory.answer ? Self.answerEntry : Entry(url: URL(fileURLWithPath: $0), line: nil) }
        answerPinned = nil
        newerAnswerWaiting = false
        guard let next else { empty(); return }
        if next.answer || next.url != current?.url { show(next) }
    }
    private func remember() {
        guard beside == nil, let tab = context.tabId else { return }
        PreviewMemories.keep(memory, for: tab)
    }
    /// How far down the reader is in what is about to go.
    private func leaveSpot() {
        guard let c = current else { return }
        if display == .markdown { MarkdownView.rememberScroll() }
        if display == .code, let code { spots[spot(c)] = code.scrollY }
    }
    private func spot(_ e: Entry) -> String { e.url.path + (showSource ? "#source" : "") }

    /// Takes the file off the page. It stays where it is on disk, and nothing comes in its place by itself.
    func close() {
        guard let c = current else { return }
        if let beside { leaveSpot(); beside.closed(); return }
        backStack.append(c)
        if backStack.count > Self.maxHistory { backStack.removeFirst() }
        forwardStack.removeAll()
        memory.open = nil
        memory.closed = true
        remember()
        MFocus.leaving(root)
        MMotion.crossfade(content)
        empty()
    }
    /// Nothing on the page.
    private func empty() {
        leaveSpot()
        current = nil
        generation += 1
        wanted.set(generation)
        focusesNext = false
        stamp = nil
        stopWatching()
        closeFind()
        showNothing()
        refreshHeader()
    }
    /// With nothing open: the last few files, else what the page is for.
    private func showNothing() {
        if let beside {
            let last = memory.recent.filter { beside.holds(URL(fileURLWithPath: $0)) }
            showEmpty(last.isEmpty ? .choose(beside.suggestion()) : .closed(Array(last.prefix(PreviewClosed.most)), false))
            return
        }
        let ra = RenderedAnswers.shared, answer = ra.enabled && ra.latest != nil
        showEmpty(memory.recent.isEmpty && !(answer && memory.closed) ? .nothing : .closed(Array(memory.recent.prefix(PreviewClosed.most)), answer))
    }

    // MARK: Beside the tree

    /// The file on the page, or on its way there.
    var file: URL? { current.flatMap { $0.answer ? nil : $0.url } }
    /// Nothing is chosen.
    func clear() {
        guard current != nil else { refreshBeside(); return }
        empty()
    }
    /// What the list knows about the file changed.
    func refreshBeside() {
        guard let beside else { return }
        if current == nil { showNothing() } else if kind == .missing, display == .empty, let u = file { showEmpty(beside.isDeleted(u) ? .deleted(u) : .missing(u)) }
        refreshHeader()
    }
    /// The keyboard goes to the document, as soon as it is there.
    func focusDocument() {
        if generation == landed { _ = focusPrimary() } else { focusesNext = true }
    }
    private var landed = 0

    /// "file.swift:120" or "file.swift:120:7" that reached here unparsed: split off the line by its
    /// shape alone (no disk access on the main thread); the load falls back to the literal name if only
    /// that exists.
    private static func splitLineSuffix(_ e: Entry) -> Entry {
        var parts = e.url.lastPathComponent.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 3, Int(parts[2]) != nil { parts.removeLast() }
        guard parts.count == 2, let n = Int(parts[1]), !parts[0].isEmpty else { return e }
        return Entry(url: e.url.deletingLastPathComponent().appendingPathComponent(String(parts[0])), line: e.line ?? n)
    }

    private func show(_ entry: Entry) {
        leaveSpot()
        current = entry
        isFresh = true
        stamp = nil
        MarkdownView.forgetWebImages()
        if !entry.answer {
            memory.recent = Array(([entry.url.path] + memory.recent.filter { $0 != entry.url.path }).prefix(PreviewMemory.mostRecent))
        }
        memory.open = entry.answer ? PreviewMemory.answer : entry.url.path
        memory.closed = false
        remember()
        if !entry.answer, beside == nil { FilesPage.noteActiveFile(entry.url) }   // Files' Reveal button selects what Preview shows
        // Opened at a line (e.g. "plan.md:42" in Claude's output): rendered kinds open in source.
        showSource = !entry.answer && entry.line != nil && Self.markdownExts.union(Self.richTextExts).contains(entry.url.pathExtension.lowercased())
        closeFind(keepBar: findBar.isHidden == false)
        load(keepScroll: false)
        if visible { startWatching() }
    }

    private func goBack() {
        guard let prev = backStack.popLast() else { return }
        if let current { forwardStack.append(current) }
        show(prev)
    }

    private func goForward() {
        guard let next = forwardStack.popLast() else { return }
        if let current { backStack.append(current) }
        show(next)
    }

    private func headerAction(_ action: PreviewAction) {
        switch action {
        case .back: goBack()
        case .forward: goForward()
        case .find: findBar.isHidden ? openFind() : closeFind()
        case .outline: toggleOutline()
        case .openExternal: if let c = current, !c.answer { SafeOpen.file(c.url) }
        case .answer: showAnswer()
        case .answerPicker: openAnswerPicker()
        case .newerAnswer: pickAnswer(nil)
        case .editor: if let c = current, !c.answer { Editor.openPreferred(c.url) }
        case .choose: if let b = header.pickerButton { chooseFrom(b) }
        case .more: openMore()
        case .close: close()
        case .changes: if let u = file { beside?.showChanges(u) }
        case .alone: if let u = file { beside?.openAlone(u) }
        case .loadImages: MarkdownView.loadWebImages()
        case .reveal:
            // Reveal in the Files page; ⌥ reveals in Finder instead.
            guard let c = current, !c.answer else { break }
            let url = c.url
            if NSEvent.modifierFlags.contains(.option) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            else { FilesPage.reveal(path: url.path, from: view) }
        case .rendered, .source:
            let wantSource = action == .source
            guard kind.hasSource, wantSource != showSource else { return }
            captureAnchor(toSource: wantSource)
            showSource = wantSource
            load(keepScroll: false)
        }
    }

    // MARK: The new look's menus

    /// The first list of all pays for its field, its drawings and the caret: that is done once, while nobody waits for it.
    private static var isWarm = false
    private func warmList() {
        guard Look.akari, beside == nil, !Self.isWarm else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.visible, !Self.isWarm, let w = self.view.window else { return }
                Self.isWarm = true
                let list = self.choices()
                list.setFrameSize(list.intrinsicContentSize)
                list.layoutSubtreeIfNeeded()
                if let rep = list.bitmapImageRepForCachingDisplay(in: list.bounds) { list.cacheDisplay(in: list.bounds, to: rep) }
                _ = w.fieldEditor(true, for: nil)
            }
        }
    }

    /// Everything the page can show, under `anchor`.
    private func chooseFrom(_ anchor: NSView) {
        if let b = anchor as? MInteractiveView { choices().present(from: b) }
        files.look(in: context.cwd)   // for the next time; this list stays as it opened
    }
    private func choices() -> PreviewChooser {
        let ra = RenderedAnswers.shared
        return PreviewMenus.choose(.init(
            root: context.cwd, current: current.flatMap { $0.answer ? nil : $0.url.path },
            touched: posedTouched ?? context.tabId.map { SessionTurns.shared.reading($0).files.map(\.path) } ?? [],
            markdown: files.root.map { r in files.markdown.map { r + "/" + $0 } } ?? [], recent: memory.recent,
            answers: ra.enabled ? ra.answers : [], shownAnswer: current?.answer == true ? shownAnswerId : nil, unseen: ra.enabled && ra.hasUnseen,
            open: { [weak self] in self?.open($0, line: nil) },
            answer: { [weak self] a in
                guard let self else { return }
                let latest = a.id == RenderedAnswers.shared.latest?.id
                if self.current?.answer != true { self.showAnswer() }
                self.pickAnswer(latest ? nil : a.id)
            },
            browse: { [weak self] in self?.chooseFile() }), in: files.index)
    }

    private func openMore() {
        guard let bar = header as? PreviewBar else { return }
        let menu = PreviewMenus.more(bar.model, finder: { [weak self] in
            if let c = self?.current, !c.answer { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
        }) { [weak self] in self?.headerAction($0) }
        menu.present(from: bar.more, alignTrailing: true)
    }

    /// Open file… from the empty state.
    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if let w = view.window {
            panel.beginSheetModal(for: w) { [weak self] r in
                guard r == .OK, let url = panel.url else { return }
                MainActor.assumeIsolated { self?.open(url, line: nil) }
            }
        } else if panel.runModal() == .OK, let url = panel.url { open(url, line: nil) }
    }

    // MARK: Loading

    private func wantedDisplay(_ kind: Kind) -> Display {
        guard current != nil else { return .empty }
        switch kind {
        case .missing, .unreadable: return .empty
        case .markdown: return showSource || !MarkdownView.isAvailable ? .code : .markdown
        case .richText: return showSource ? .code : .quickLook
        case .code: return .code
        case .image: return .image
        case .quickLook: return .quickLook
        case .media: return .media
        }
    }

    /// True when something the current display needs was released while hidden.
    private func needsRebuild() -> Bool {
        switch display {
        case .quickLook: return quickLook == nil
        case .markdown: return !MarkdownView.isAlive || markdown?.hasPage != true
        default: return false
        }
    }

    /// (Re)loads the current file. What's on screen stays until the new content is ready; a new file
    /// (`keepScroll` false) shows the skeleton only if that takes past `placeholderDelay`, `keepScroll`
    /// (live reloads and re-shows) never does. `onlyIfChanged` skips the reload when the file's stamp
    /// still matches (a re-show with nothing new).
    private func load(keepScroll: Bool, onlyIfChanged: Bool = false) {
        generation += 1
        let gen = generation, wanted = self.wanted
        wanted.set(gen)
        refreshHeader()
        guard let requested = current else { showNothing(); return }
        if requested.answer { loadAnswer(keepScroll: keepScroll, gen: gen); return }
        if !keepScroll { armSkeleton() }
        let showSource = self.showSource, oldStamp = stamp, fonts = SyntaxColor.fonts
        let rendererAvailable = MarkdownView.isAvailable
        Self.work.async { [weak self] in
            guard wanted.get() == gen else { return }   // another file was chosen while this one waited its turn
            // The literal name wins when it exists ("a:1" really can be a file name).
            var entry = requested
            let fm = FileManager.default
            if !fm.fileExists(atPath: entry.url.path), entry.line != nil {
                let literal = entry.url.deletingLastPathComponent()
                    .appendingPathComponent(entry.url.lastPathComponent + ":\(entry.line!)")
                if fm.fileExists(atPath: literal.path) { entry = Entry(url: literal, line: nil) }
            }
            let kind = Self.kind(for: entry.url)
            let newStamp = Self.stampNow(entry.url)
            if onlyIfChanged, let newStamp, Self.sameStamp(newStamp, oldStamp) {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, gen == self.generation else { return }
                        self.hideSkeleton()
                        // what is shown is this file as it is now
                        self.landed = gen
                        if self.focusesNext { self.focusesNext = false; _ = self.focusPrimary() }
                    }
                }
                return
            }
            guard wanted.get() == gen else { return }
            #if DEBUG
            Self.reads.set(Self.reads.get() + 1)
            #endif
            let payload: Payload
            switch kind {
            case .markdown where !showSource && rendererAvailable:
                let t = PreviewText.read(entry.url)
                payload = t.readable ? .markdown(t.string) : .unreadable
            case .markdown, .code, .richText where kind == .code || showSource:
                let t = PreviewText.read(entry.url)
                let lang = SyntaxLang.forFile(entry.url)
                payload = t.readable
                    ? .code(SyntaxColor.attributed(t, lang: lang, highlightLine: entry.line, fonts: fonts), wraps: lang.wraps)
                    : .unreadable
            case .image:
                payload = PreviewImage.decode(entry.url).map { .image($0) } ?? .unreadable
            default:
                payload = .none
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, gen == self.generation else { return }
                    if entry != requested { self.current = entry; self.refreshHeader() }
                    self.kind = kind
                    let isSame = newStamp.map { Self.sameStamp($0, self.stamp) } ?? true
                    self.stamp = newStamp
                    self.apply(payload, entry: entry, keepScroll: keepScroll && !self.isFresh, isSame: isSame)
                    self.landed = gen
                    if self.focusesNext { self.focusesNext = false; _ = self.focusPrimary() }
                }
            }
        }
    }

    /// `isSame`: the file on disk is the one that is shown.
    private func apply(_ payload: Payload, entry: Entry, keepScroll: Bool, isSame: Bool = true) {
        if case .unreadable = payload { kind = .unreadable }
        // A different file or view replaces what's there with a short crossfade; a live reload (keepScroll)
        // changes it in place.
        let want = wantedDisplay(kind)
        // The web view shows the new document in place, or fades in by itself over what was there.
        if !keepScroll, want != .markdown || !Look.akari { MMotion.crossfade(content) }
        refreshHeader()
        switch want {
        case .empty:
            switchDisplay(to: .empty)
            showEmpty(kind != .missing ? .unreadable(entry.url) : beside?.isDeleted(entry.url) == true ? .deleted(entry.url) : .missing(entry.url))
        case .quickLook:
            let fresh = quickLook == nil
            switchDisplay(to: .quickLook)
            let ql = ensureQuickLook()
            if keepScroll, (ql.previewItem as? NSURL) as URL? == entry.url { ql.refreshPreviewItem() }
            else {
                ql.previewItem = entry.url as NSURL
                if let s = looks.first(where: { $0.url == entry.url })?.state { ql.displayState = s }
            }
            if fresh || !retiring.isEmpty { holdUntilPainted(ql, after: Self.quickLookSettle) }
        case .media:
            if isSame, let pv = playerView, let asset = pv.player?.currentItem?.asset as? AVURLAsset, asset.url == entry.url {
                switchDisplay(to: .media)   // same media file: keep the player (and its position) as it is
                break
            }
            switchDisplay(to: .media)
            let pv = ensurePlayer()
            let item = AVPlayerItem(url: entry.url)
            (pv.superview as? PreviewMediaBox)?.follow(item)
            pv.player = AVPlayer(playerItem: item)
            holdUntilPlayable(pv, item)
        case .image:
            guard case .image(let decoded) = payload else { break }
            switchDisplay(to: .image)
            ensureImage().show(decoded, keepZoom: keepScroll)
        case .code:
            guard case .code(let styled, let wraps) = payload else { break }
            switchDisplay(to: .code)
            ensureCode().show(styled, wrap: wraps, keepScroll: keepScroll)
            if isFresh, entry.line == nil, pendingAnchor == nil, let y = spots[spot(entry)], y > 0 { content.layoutSubtreeIfNeeded(); code?.scroll(toY: y) }
            if !keepScroll { applyAnchor() }
            refindAfterReload(scrolls: !keepScroll)
        case .markdown:
            guard case .markdown(let text) = payload else { break }
            switchDisplay(to: .markdown)
            ensureMarkdown().show(markdown: text, file: entry.url, keepScroll: keepScroll, restores: isFresh, fromClaude: entry.answer)
        }
        isFresh = false
        PreviewDebug.write(self)
    }

    /// Puts the view for `d` in the card and drops the ones a different display no longer needs. When `d`
    /// paints late (Quick Look, media, the web view) the previous display's views stay under it until it
    /// has (`retiring`), so the card is never empty in between.
    private func switchDisplay(to d: Display) {
        settleLate()
        let late = display != d && (d == .quickLook || d == .media || d == .markdown)
        func drop(_ v: NSView) { if late { retiring.append(v) } else { v.removeFromSuperview() } }
        if d != .quickLook { releaseQuickLook() }
        if d != .media, let pv = playerView {
            playerWatch.removeAll()
            pv.player?.pause()
            pv.player = nil
            (pv.superview as? PreviewMediaBox)?.removeFromSuperview()
            pv.removeFromSuperview()
            playerView = nil
        }
        if d != .code, let c = code {
            drop(c)
            code = nil
        }
        if d != .image, let i = image {
            drop(i)
            image = nil
        }
        if d != .markdown {
            if let m = markdown { drop(m) }
            markdown = nil
            outlinePopover?.dismiss()
            // Keep the shared web view a little while in case the next file is Markdown again.
            if MarkdownView.isAlive { scheduleWebRelease() }
        } else {
            releaseWork?.cancel()
            releaseWork = nil
        }
        if d != .empty { emptyView?.isHidden = true }
        // The skeleton (if its delay passed) stays until a late display has painted; the rest hide it now.
        if !late, d != .markdown { hideSkeleton() }
        display = d
        // One card fill for Markdown, code and images (the deepest well is only for Markdown's `pre`).
        if d == .empty || d == .media || d == .quickLook, !findBar.isHidden { closeFind() }
        refreshHeader()
    }

    // MARK: Placeholder and late paint

    /// Shows the skeleton over whatever is there once `placeholderDelay` passes without content.
    private func armSkeleton() {
        guard skeletonWork == nil, skeleton.isHidden else { return }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.skeletonWork = nil
                self.skeleton.says = self.current.map { $0.answer ? "Opening the answer" : "Opening \($0.url.lastPathComponent)" } ?? "Opening it"
                self.content.addSubview(self.skeleton, positioned: .above, relativeTo: nil)
                self.skeleton.isHidden = false
                MMotion.appear(self.skeleton)
            }
        }
        skeletonWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.placeholderDelay, execute: w)
    }

    /// Hides the skeleton; `fade` lets it fade out over what's arriving under it (a web view fading in).
    private func hideSkeleton(fade: Bool = false) {
        skeletonWork?.cancel()
        skeletonWork = nil
        guard fade, !skeleton.isHidden, MMotion.canAnimate(skeleton) else { skeleton.isHidden = true; return }
        MMotion.disappear(skeleton) { [weak self] in
            // Hidden either way: a newer skeleton scheduled meanwhile shows it again after its own delay.
            self?.skeleton.isHidden = true
        }
    }

    /// `view` was just added over the previous display: keep it clear for `delay`, then swap it in.
    private func holdUntilPainted(_ view: NSView, after delay: TimeInterval) {
        lateView = view
        view.alphaValue = 0
        lateWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.settleLate() } }
        lateWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    /// A video or audio file: its view stays clear (no black box before the first frame) until the player
    /// can show something, or fails and shows its own error.
    private func holdUntilPlayable(_ pv: AVPlayerView, _ item: AVPlayerItem) {
        lateView = pv
        pv.alphaValue = 0
        let ready: () -> Void = { [weak self, weak pv] in
            MainActor.assumeIsolated { if let self, let pv, self.lateView === pv { self.settleLate() } }
        }
        playerWatch = [
            pv.observe(\.isReadyForDisplay) { v, _ in if v.isReadyForDisplay { ready() } },
            item.observe(\.status) { i, _ in
                // Audio never gets a first frame: playable is enough. A failure shows the player's own error.
                if i.status == .failed || (i.status == .readyToPlay && !i.tracks.contains { $0.assetTrack?.mediaType == .video }) { ready() }
            },
        ]
        // A player that never reports a first frame or a status still shows after a second (review v11 #1).
        lateWork?.cancel()
        let w = DispatchWorkItem { [weak self, weak pv] in
            MainActor.assumeIsolated { if let self, let pv, self.lateView === pv { self.settleLate() } }
        }
        lateWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.playableTimeout, execute: w)
    }
    private static let playableTimeout: TimeInterval = 1

    /// The late view paints now: swap it in, drop what was kept under it and the skeleton.
    private func settleLate(fadingIn: Bool = false) {
        lateWork?.cancel()
        lateWork = nil
        playerWatch.removeAll()
        let hadLate = lateView != nil
        // Quick Look and media swap in with a crossfade; the web view fades itself in (MarkdownView), so
        // what was under it goes after that, and the skeleton fades out with it.
        if hadLate { MMotion.crossfade(content) }
        lateView?.alphaValue = 1
        lateView = nil
        let old = retiring
        retiring.removeAll()
        if fadingIn, MMotion.canAnimate(content) {
            DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.slide) { for v in old { v.removeFromSuperview() } }
        } else {
            for v in old { v.removeFromSuperview() }
        }
        if hadLate || !old.isEmpty { hideSkeleton(fade: fadingIn) }
    }

    private func showEmpty(_ mode: EmptyMode) {
        if display != .empty { switchDisplay(to: .empty) }
        hideSkeleton()
        if mode == emptyMode, let emptyView { emptyView.isHidden = false; return }
        emptyMode = mode
        emptyView?.removeFromSuperview()
        let v: NSView = Look.akari ? emptyPaper(mode) : emptyCard(mode)
        // in the middle of the panel, as on the other pages: its head stands above this
        pin(v, in: content, insets: NSEdgeInsets(top: 0, left: 0, bottom: Look.akari ? SidePanel.head : 0, right: 0))
        emptyView = v
    }

    /// The new look: a drawing, what is so, and one plain line.
    private func emptyPaper(_ mode: EmptyMode) -> NSView {
        func short(_ url: URL) -> String { PreviewMenus.place(of: url.path, from: context.cwd) }
        let v: MEmptyState
        switch mode {
        case .nothing:
            let b = MButton("Choose a file")
            b.trailingSymbol = "chevron-down"
            b.accessibilityRoleValue = .popUpButton
            b.onClick = { [weak self, weak b] in if let b { self?.chooseFrom(b) } }
            v = MEmptyState(art: .scene("no-sessions"), title: "Nothing open yet",
                            message: "Hold ⌘ and click a file Claude mentions, and you can read it here.", button: b)
        case .closed(let paths, let answer):
            let ra = RenderedAnswers.shared
            var lines: [PreviewChooser.Line] = answer ? [.init(title: "Claude’s answer", detail: ra.hasUnseen ? "New" : Self.answerTime(ra.latest?.at), icon: "p-chat") { [weak self] in self?.showAnswer() }] : []
            lines += paths.map { p in
                let u = URL(fileURLWithPath: p)
                return .init(title: u.lastPathComponent, detail: PreviewMenus.folder(of: p, from: context.cwd)) { [weak self] in
                    if let b = self?.beside { b.choose(u) } else { self?.open(u, line: nil) }
                }
            }
            guard beside == nil else { return PreviewClosed("Choose a file", lines: lines, button: nil) }
            let b = MButton("Choose a file")
            b.trailingSymbol = "chevron-down"
            b.accessibilityRoleValue = .popUpButton
            b.onClick = { [weak self, weak b] in if let b { self?.chooseFrom(b) } }
            return PreviewClosed("Nothing open", lines: lines, button: b)
        case .choose(let u):
            v = MEmptyState(art: .scene("no-sessions"), title: "Choose a file", message: "It opens here, beside the list. The arrow keys go from one to the next.",
                            button: u.map { u in MButton("Show \(u.lastPathComponent)") { [weak self] in self?.beside?.choose(u) } })
        case .deleted(let u):
            v = MEmptyState(art: .scene("gone"), title: "This file was deleted", message: "\(short(u)) was still there at the last commit.",
                            button: MButton("Show what it held") { [weak self] in self?.beside?.showChanges(u) })
        case .missing(let url):
            let folder = url.deletingLastPathComponent(), there = FileManager.default.fileExists(atPath: folder.path)
            v = MEmptyState(art: .scene("gone"), title: "This file is gone",
                            message: "\(short(url)) \(there ? "may have been moved or renamed." : "isn’t there, and neither is its folder.")",
                            button: there ? MButton("Show its folder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) } : nil)
        case .unreadable(let url):
            v = MEmptyState(art: .scene("cant-show"), title: "This file can’t be shown here",
                            message: "It may be protected, or made for another app.",
                            button: MButton("Open in its own app") { SafeOpen.file(url) })
        case .noRenderer:
            v = MEmptyState(art: .scene("missing-tool"), title: "Markdown can’t be drawn right now", message: "A part of \(AppName.shown) is missing. The source is still readable.",
                            button: MButton("Show the source") { [weak self] in self?.headerAction(.source) })
        case .noAnswer:
            v = MEmptyState(art: .scene("no-sessions"), title: "No answer to show yet",
                            message: "When Claude answers with a table, math or a long structured reply, you can read it here.")
        }
        return v
    }

    private func emptyCard(_ mode: EmptyMode) -> MEmptyState {
        let v: MEmptyState
        switch mode {
        case .nothing, .closed, .choose, .deleted:
            v = MEmptyState(symbol: "eye", title: "Nothing to preview",
                            message: "⌘-click a path in the terminal, or pick a file in Files.",
                            action: ("Open file…", { [weak self] in self?.chooseFile() }))
        case .missing(let url):
            let folder = url.deletingLastPathComponent()
            let path = (url.path as NSString).abbreviatingWithTildeInPath
            if FileManager.default.fileExists(atPath: folder.path) {
                v = MEmptyState(symbol: "questionmark.folder", title: "File not found",
                                message: "\(path) isn't there any more. It may have been moved or renamed.",
                                action: ("Show folder", { NSWorkspace.shared.activateFileViewerSelecting([folder]) }))
            } else {
                v = MEmptyState(symbol: "questionmark.folder", title: "File not found",
                                message: "\(path) isn't there, and neither is its folder.",
                                action: ("Open file…", { [weak self] in self?.chooseFile() }))
            }
        case .unreadable(let url):
            v = MEmptyState(symbol: "exclamationmark.triangle", title: "Can't show this file",
                            message: "\(AppName.shown) couldn't read it. It may be protected, or in a format only another app opens.",
                            action: ("Open in default app", { SafeOpen.file(url) }))
        case .noRenderer:
            v = MEmptyState(symbol: "doc.richtext", title: "Markdown viewer unavailable",
                            message: "The bundled renderer wasn't found, so \(AppName.shown) can only show the source.",
                            action: ("Show source", { [weak self] in self?.headerAction(.source) }))
        case .noAnswer:
            v = MEmptyState(symbol: "text.bubble", title: "No rendered answer yet",
                            message: "When Claude answers in this session with a table, math or a long structured reply, it shows here rendered.",
                            action: nil)
        }
        return v
    }

    private func ensureQuickLook() -> QLPreviewView {
        if let quickLook { return quickLook }
        let ql: QLPreviewView = QLPreviewView(frame: content.bounds, style: .normal)
        ql.shouldCloseWithWindow = false
        let side = DT.look(0, SidePanel.rowInset)
        pin(ql, in: content, insets: NSEdgeInsets(top: DT.look(0, DT.Space.s12), left: side, bottom: side, right: side))
        if Look.akari {
            // Quick Look brings its own ground, white for a table or a web page.
            ql.wantsLayer = true
            ql.layer?.cornerRadius = DT.Radius.control
            ql.layer?.masksToBounds = true
        }
        quickLook = ql
        return ql
    }

    private func releaseQuickLook() {
        guard let ql = quickLook else { return }
        // A PDF's page and zoom, for when it is shown again.
        if Look.akari, let u = (ql.previewItem as? NSURL) as URL?, let s = ql.displayState { looks = Array((looks.filter { $0.url != u } + [(u, s)]).suffix(8)) }
        ql.close()
        ql.removeFromSuperview()
        quickLook = nil
    }

    private func ensurePlayer() -> AVPlayerView {
        if let playerView { return playerView }
        let pv = PreviewPlayerView()
        pv.controlsStyle = .inline
        pv.showsFullScreenToggleButton = false
        pv.allowsPictureInPicturePlayback = false
        pv.showsFrameSteppingButtons = false
        if Look.akari { pin(PreviewMediaBox(pv), in: content) } else { pin(pv, in: content) }
        playerView = pv
        return pv
    }

    private func ensureCode() -> PreviewCodeView {
        if let code { return code }
        let c = PreviewCodeView()
        pin(c, in: content)
        code = c
        return c
    }

    private func ensureImage() -> PreviewImageView {
        if let image { return image }
        let i = PreviewImageView()
        pin(i, in: content)
        image = i
        return i
    }

    private func ensureMarkdown() -> MarkdownView {
        if let markdown { return markdown }
        let m = MarkdownView()
        m.onRendered = { [weak self] in
            guard let self else { return }
            self.applyAnchor()
            self.settleLate(fadingIn: true)
            self.hideSkeleton(fade: true)
            self.refindAfterReload()
            self.refreshHeader()   // "Load images" follows what the page left out
            PreviewDebug.markdownRendered(self, m)
        }
        pin(m, in: content)
        markdown = m
        return m
    }

    /// One-shot release of the shared web view after the grace period (no repeating timer).
    private func scheduleWebRelease() {
        releaseWork?.cancel()
        guard MarkdownView.isAlive else { releaseWork = nil; return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                // Still needed on screen: keep it.
                self?.releaseWork = nil
                if let self, self.visible, self.display == .markdown { return }
                // The other page has it now, and lets it go itself.
                if MarkdownView.isShown(elsewhereThan: self?.markdown) { return }
                // A hidden Markdown page leaves its last snapshot up for the next show.
                let stillWanted: () -> Bool = { [weak self] in
                    guard let self else { return true }
                    return !(self.visible && self.display == .markdown)
                }
                if let self, self.display == .markdown, let md = self.markdown {
                    md.releaseLeavingPoster(stillWanted: stillWanted)
                } else {
                    MarkdownView.releaseShared()
                }
                if let self { PreviewDebug.write(self) }
            }
        }
        releaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (PreviewDebug.webGrace ?? Self.webGrace), execute: work)
    }

    // MARK: Rendered answers (I1)

    /// The answer the view shows: the one picked (or held), else the latest.
    private var shownAnswer: RenderedAnswer? {
        let ra = RenderedAnswers.shared
        guard ra.enabled else { return nil }
        if let p = answerPinned, let a = ra.answers.first(where: { $0.id == p }) { return a }
        return ra.latest
    }
    /// The text on screen for `shownAnswerId`, so an unrelated change (the unseen dot) doesn't re-render it.
    private var shownAnswerText: String?

    /// Shows the rendered answer view (the header's button, the dot on the Preview icon, or an empty page).
    private func showAnswer() {
        answerPinned = nil
        newerAnswerWaiting = false
        if current?.answer == true { load(keepScroll: false); return }
        if let current {
            backStack.append(current)
            if backStack.count > Self.maxHistory { backStack.removeFirst() }
        }
        forwardStack.removeAll()
        show(Self.answerEntry)
    }

    /// The pseudo file an answer is rendered as: its folder (the session's) resolves relative images, and its
    /// name keys the remembered scroll position per answer.
    private func answerDocURL(_ a: RenderedAnswer) -> URL {
        let folder = RenderedAnswers.shared.cwd ?? NSHomeDirectory()
        let name = "rendered-answer-" + String(a.id.suffix(16)).filter { $0.isLetter || $0.isNumber } + ".md"
        return URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name)
    }

    private func loadAnswer(keepScroll: Bool, gen: Int) {
        let ra = RenderedAnswers.shared
        guard let a = shownAnswer else {
            shownAnswerId = nil
            shownAnswerText = nil
            // Still reading a session's transcript for the first time: keep what's on screen until it lands.
            if ra.loaded || display == .empty { kind = .missing; showEmpty(.noAnswer) }
            refreshHeader()
            return
        }
        let keep = keepScroll && a.id == shownAnswerId
        shownAnswerId = a.id
        shownAnswerText = a.markdown
        kind = .markdown
        stamp = nil
        let entry = Entry(url: answerDocURL(a), line: nil, answer: true)
        let text = a.markdown
        if !showSource && MarkdownView.isAvailable {
            apply(.markdown(text), entry: entry, keepScroll: keep)
        } else {
            if !keep { armSkeleton() }
            let fonts = SyntaxColor.fonts
            Self.work.async { [weak self] in
                let styled = SyntaxColor.attributed(PreviewText.Loaded(string: text, truncated: false), lang: SyntaxLang.markdownLang,
                                                    highlightLine: nil, fonts: fonts)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, gen == self.generation else { return }
                        self.apply(.code(styled, wraps: true), entry: entry, keepScroll: keep)
                    }
                }
            }
        }
        if visible { ra.markSeen(a.id) }
        refreshHeader()
    }

    /// RenderedAnswers changed: another session, a new or updated answer, the setting, or the dot.
    private func answersChanged(arrived: Bool) {
        let ra = RenderedAnswers.shared
        if ra.tabId != answersTab {
            answersTab = ra.tabId
            answerPinned = nil
            newerAnswerWaiting = false
        }
        if !ra.enabled {
            // Switched off: the answer view goes, back to the file that was showing (or the empty page).
            backStack.removeAll { $0.answer }
            forwardStack.removeAll { $0.answer }
            answerPinned = nil
            newerAnswerWaiting = false
            shownAnswerId = nil
            shownAnswerText = nil
            if current?.answer == true {
                if let prev = backStack.popLast() { show(prev) } else { current = nil; memory.open = nil; remember(); load(keepScroll: false) }
            }
            refreshHeader()
            return
        }
        guard let c = current, c.answer else {
            refreshHeader()
            // A Preview page with nothing in it takes the answer in place.
            if visible, current == nil, ra.latest != nil { if memory.closed { showNothing() } else { showAnswer() } }
            return
        }
        guard visible, ra.loaded else { refreshHeader(); return }   // hidden: setVisible(true) reloads
        let target = shownAnswer
        if let t = target, t.id == shownAnswerId {
            // The same answer; reload only if its text changed (another block of the same message).
            if t.markdown != shownAnswerText { load(keepScroll: true) } else { refreshHeader() }
            return
        }
        if arrived, answerPinned == nil, let shown = shownAnswerId, ra.answers.contains(where: { $0.id == shown }) {
            // A newer answer while one is on screen: follow it, unless the reader is in the middle of this one.
            readerScroll { [weak self] y in
                guard let self, self.current?.answer == true, self.shownAnswerId == shown, self.answerPinned == nil else { return }
                if y > Self.readingScroll {
                    self.answerPinned = shown
                    self.newerAnswerWaiting = true
                    self.refreshHeader()
                } else {
                    self.load(keepScroll: false)
                }
            }
            return
        }
        load(keepScroll: false)
    }

    /// How far the reader has scrolled into what's on screen.
    private func readerScroll(_ done: @escaping (Double) -> Void) {
        switch display {
        case .markdown:
            guard let md = markdown else { done(0); return }
            md.scrollY { y in MainActor.assumeIsolated { done(y) } }
        case .code: done(Double(code?.scrollY ?? 0))
        default: done(0)
        }
    }

    private func openAnswerPicker() {
        let ra = RenderedAnswers.shared
        guard let anchor = header.pickerButton, !ra.answers.isEmpty else { return }
        let shown = shownAnswerId
        let newest = ra.answers.reversed()
        let rows: [MMenu.Item] = newest.enumerated().map { i, a in
            let row = MMenuRow(i == 0 ? "Latest · " + a.title : a.title, symbol: a.id == shown ? "checkmark" : nil) { [weak self] in
                self?.pickAnswer(i == 0 ? nil : a.id)
            }
            row.detail = Self.answerTime(a.at)
            return .row(row)
        }
        MMenu(rows, width: Self.pickerWidth).present(from: anchor)
    }
    private static let pickerWidth: CGFloat = 320

    private func pickAnswer(_ id: String?) {
        answerPinned = id
        newerAnswerWaiting = false
        load(keepScroll: false)
    }

    static func answerTime(_ d: Date?) -> String {
        guard let d else { return "" }
        return Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened)
            : d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    // MARK: Find (⌘F)

    private var canFind: Bool { display == .markdown || display == .code }

    private func openFind() {
        guard canFind else { return }
        findBar.isHidden = false
        findBar.focus()
        refreshHeader()
        if !findBar.query.isEmpty { find(findBar.query, 0) }
    }

    /// `keepBar`: a new file keeps the bar open (and searches it again once loaded).
    private func closeFind(keepBar: Bool = false) {
        markdown?.find("", direction: 0) { _, _ in }
        code?.clearFind()
        guard !keepBar, !findBar.isHidden else { return }
        findBar.isHidden = true
        findBar.setResult(count: 0, index: -1)
        refreshHeader()
        if display == .code { code?.focus() } else if display == .markdown { markdown?.focus() }
    }

    private func find(_ query: String, _ direction: Int, scrolls: Bool = true) {
        switch display {
        case .markdown:
            markdown?.find(query, direction: direction, scrolls: scrolls) { [weak self] count, index in
                self?.findBar.setResult(count: count, index: index)
            }
        case .code:
            let r = code?.find(query, direction: direction, scrolls: scrolls) ?? (0, -1)
            findBar.setResult(count: r.0, index: r.1)
        default:
            findBar.setResult(count: 0, index: -1)
        }
    }

    /// A live reload replaced the text: search it again in place (no jump).
    private func refindAfterReload(scrolls: Bool = false) {
        guard !findBar.isHidden, !findBar.query.isEmpty else { return }
        find(findBar.query, 0, scrolls: scrolls)
    }

    private func keyEquivalent(_ e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command || flags == [.command, .shift] {
            if chars == "f", flags == .command, canFind { openFind(); return true }
            if chars == "g", canFind, !findBar.isHidden { find(findBar.query, flags.contains(.shift) ? -1 : 1); return true }
            if display == .image, let image {
                switch chars {
                case "=", "+": image.zoom(by: 1.25); return true
                case "-": image.zoom(by: 0.8); return true
                case "0": image.fit(); return true
                default: break
                }
            }
        }
        if e.keyCode == 53, !findBar.isHidden { closeFind(); return true }   // Esc
        if e.keyCode == 53, let beside { beside.leave(); return true }
        return false
    }

    // MARK: Outline (Markdown)

    private func toggleOutline() {
        if let p = outlinePopover { p.dismiss(); return }
        guard display == .markdown, let md = markdown else { return }
        md.outline { [weak self] items in
            guard let self, self.display == .markdown, let anchor = self.header.outlineButton else { return }
            let list = PreviewOutlineList(items) { [weak self] id in
                self?.outlinePopover?.dismiss()
                self?.markdown?.jump(to: id)
            }
            self.outlinePopover = MPopover.present(list, from: anchor, width: PreviewOutlineList.width, inset: DT.Space.s4,
                                                   alignTrailing: true) { [weak self] in
                self?.outlinePopover = nil
                self?.refreshHeader()
            }
            self.refreshHeader()
        }
    }

    // MARK: Source ↔ Rendered position

    /// Notes what's at the top of the view being left, so the other view opens at the same place.
    private func captureAnchor(toSource: Bool) {
        anchorToken += 1
        pendingAnchor = nil
        let token = anchorToken
        if toSource, display == .markdown, let md = markdown {
            // The page answers within a frame; the source view applies it when it lands (or at once if it
            // already has).
            let js = "(function(){var hs=document.querySelectorAll('#doc h1, #doc h2, #doc h3, #doc h4'),i=-1;"
                + "for(var k=0;k<hs.length;k++){if(hs[k].getBoundingClientRect().top<=8)i=k;else break;}"
                + "var d=document.documentElement,r=d.scrollHeight-window.innerHeight;return i+'|'+(r>0?window.scrollY/r:0);})()"
            md.evaluate(js) { [weak self] out in
                MainActor.assumeIsolated {
                    guard let self, token == self.anchorToken else { return }
                    let parts = out.split(separator: "|")
                    guard parts.count == 2, let h = Int(parts[0]), let f = Double(parts[1]) else { return }
                    self.pendingAnchor = ViewAnchor(heading: h, fraction: f)
                    if self.display == .code { self.applyAnchor() }
                }
            }
        } else if !toSource, display == .code, let c = code {
            let top = c.topCharacter
            let heads = Self.headingOffsets(c.text)
            pendingAnchor = ViewAnchor(heading: (heads.lastIndex { $0 <= top }) ?? -1, fraction: c.scrollFraction)
        }
    }

    private func applyAnchor() {
        guard let a = pendingAnchor else { return }
        switch display {
        case .code:
            guard let c = code else { return }
            pendingAnchor = nil
            let heads = Self.headingOffsets(c.text)
            if a.heading >= 0, a.heading < heads.count { c.scroll(toCharacter: heads[a.heading]) } else { c.scroll(toFraction: a.fraction) }
        case .markdown:
            guard let md = markdown else { return }
            pendingAnchor = nil
            let js = "(function(){var hs=document.querySelectorAll('#doc h1, #doc h2, #doc h3, #doc h4'),i=\(a.heading);"
                + "if(i>=0&&i<hs.length){hs[i].scrollIntoView({block:'start'});return 1;}"
                + "var d=document.documentElement;window.scrollTo(0,\(a.fraction)*Math.max(0,d.scrollHeight-window.innerHeight));return 0;})()"
            md.evaluate(js) { _ in }
        default:
            pendingAnchor = nil
        }
    }

    /// Character offsets of the Markdown source's h1–h4 ATX headings, outside fenced code (what the
    /// rendered page's outline lists, in the same order).
    nonisolated static func headingOffsets(_ text: String) -> [Int] {
        var out: [Int] = []
        var fence: Substring?
        var offset = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            defer { offset += (line as Substring).utf16.count + 1 }
            let trimmed = line.drop { $0 == " " }
            guard line.count - trimmed.count <= 3 else { continue }
            if let f = fence {
                if trimmed.hasPrefix(f) { fence = nil }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { fence = trimmed.prefix(3); continue }
            let hashes = trimmed.prefix { $0 == "#" }.count
            guard (1...4).contains(hashes) else { continue }
            let rest = trimmed.dropFirst(hashes)
            if rest.isEmpty || rest.first == " " || rest.first == "\t" { out.append(offset) }
        }
        return out
    }

    // MARK: Live reload

    private func startWatching() {
        stopWatching()
        guard visible, current?.answer != true, let url = current?.url else { return }
        // FSEvents reports real paths (/private/tmp/…), and the file itself may not exist yet.
        let resolved = Self.realPath(url.deletingLastPathComponent().path) + "/" + url.lastPathComponent
        watch = FSWatch(directory: url.deletingLastPathComponent()) { [weak self] changed in
            MainActor.assumeIsolated {
                guard let self, self.visible, self.current?.url == url else { return }
                if let changed, !changed.contains(resolved), !changed.contains(url.path) { return }
                // The stamp is compared on the work queue, so a burst of events costs the main thread nothing.
                self.load(keepScroll: true, onlyIfChanged: self.kind != .missing)
            }
        }
    }

    private static func realPath(_ path: String) -> String {
        guard let r = realpath(path, nil) else { return path }
        defer { free(r) }
        return String(cString: r)
    }

    private func stopWatching() {
        watch?.stop()
        watch = nil
    }

    /// A fresh stat() of the file. Not URL resource values: NSURL caches those on the URL object and
    /// only drops the cache between main run-loop passes, so read on the work queue they kept returning
    /// the first load's date and size and every live reload was skipped (QA A-1).
    private nonisolated static func stampNow(_ url: URL) -> FileStamp? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return FileStamp(sec: Int(st.st_mtimespec.tv_sec), nsec: Int(st.st_mtimespec.tv_nsec),
                         size: Int64(st.st_size), inode: UInt64(st.st_ino))
    }

    private nonisolated static func sameStamp(_ a: FileStamp, _ b: FileStamp?) -> Bool { a == b }

    // MARK: Header

    #if DEBUG
    func refreshForChecks() { refreshHeader() }
    #endif
    private func refreshHeader() {
        var m = PreviewModel()
        m.canBack = !backStack.isEmpty
        m.canForward = !forwardStack.isEmpty
        let ra = RenderedAnswers.shared
        m.answerAvailable = beside == nil && ra.enabled && ra.latest != nil && current?.answer != true
        m.answerBadge = m.answerAvailable && ra.hasUnseen
        if let entry = current, entry.answer {
            m.hasFile = true
            m.isAnswer = true
            m.name = "Rendered answer"
            let a = shownAnswer
            m.path = a.map { [$0.reason.title, Self.answerTime($0.at)].filter { !$0.isEmpty }.joined(separator: " · ") } ?? ""
            m.hasToggle = true
            m.source = showSource
            m.canFind = canFind
            m.findOpen = !findBar.isHidden
            m.canOutline = display == .markdown
            m.outlineOpen = outlinePopover != nil
            m.canPick = ra.answers.count > 1
            m.pickerAttention = newerAnswerWaiting
            m.pickerTitle = newerAnswerWaiting ? "Newer answer" : answerPinned == nil ? "Latest" : (a.map { Self.answerTime($0.at) } ?? "Earlier")
        } else if let entry = current {
            m.hasFile = true
            m.name = entry.url.lastPathComponent
            var path = (entry.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            if let line = entry.line { path += " · line \(line)" }
            m.path = path
            // From the extension, not the last file's kind: the row never pops in or out as the content lands.
            let ext = entry.url.pathExtension.lowercased()
            m.hasToggle = Self.markdownExts.contains(ext) || Self.richTextExts.contains(ext)
            m.source = showSource
            m.canFind = canFind
            m.findOpen = !findBar.isHidden
            m.canOutline = display == .markdown
            m.outlineOpen = outlinePopover != nil
        }
        m.canLoadImages = display == .markdown && MarkdownView.canLoadWebImages
        if Look.akari, let entry = current {
            m.isText = entry.answer || display == .code || display == .markdown || m.hasToggle
            let at = entry.answer ? Self.answerTime(shownAnswer?.at) : ""
            m.place = entry.answer ? at.isEmpty ? "Claude’s answer" : "Claude’s answer, " + at : PreviewMenus.place(of: entry.url.path, from: context.cwd)
        }
        if let beside, let u = file { m.isBeside = true; m.marks = beside.marks(u); m.isChanged = beside.isChanged(u) && !beside.isDeleted(u) }
        header.model = m
        if Look.akari { root.needsLayout = true }
    }

    // MARK: Type detection

    nonisolated static let markdownExts: Set<String> = ["md", "markdown", "mdx", "mdown", "mkd"]
    /// Text formats Quick Look renders nicely; their source is one toggle away.
    fileprivate nonisolated static let richTextExts: Set<String> = ["svg", "html", "htm", "csv", "tsv"]

    /// Off the main thread: stats and may read the first 8 KB.
    fileprivate nonisolated static func kind(for url: URL) -> Kind {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return .missing }
        if isDir.boolValue { return .quickLook }
        let ext = url.pathExtension.lowercased()
        if markdownExts.contains(ext) { return .markdown }
        if richTextExts.contains(ext) { return .richText }
        // macOS takes every .ts and .mts for a film (MPEG transport stream); TypeScript is text.
        if Look.akari, SyntaxLang.byExtension[ext] != nil, !PreviewText.looksBinary(url) { return .code }
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: ext)
        if let t = type {
            if t.conforms(to: .audiovisualContent) { return .media }
            if t.conforms(to: .image), !t.conforms(to: .pdf) { return .image }
            for q: UTType in [.pdf, .rtf, .rtfd, .flatRTFD, .spreadsheet, .presentation, .archive,
                              .application, .font, .threeDContent, .webArchive] where t.conforms(to: q) {
                return .quickLook
            }
            if SyntaxLang.byExtension[ext] != nil || t.conforms(to: .sourceCode) || t.conforms(to: .plainText)
                || t.conforms(to: .json) || t.conforms(to: .xml) || t.conforms(to: .yaml) || t.conforms(to: .script) {
                return PreviewText.looksBinary(url) ? .quickLook : .code
            }
        }
        // Unknown (Makefile, LICENSE, .env, …): text if it reads as text.
        return PreviewText.looksBinary(url) ? .quickLook : .code
    }

    // MARK: Debug (MOCHI_PREVIEW_DEBUG_DIR)

    fileprivate var debugState: String {
        var lines = [
            "file=\(current?.url.path ?? "-") line=\(current?.line.map(String.init) ?? "-")",
            "kind=\(kind.rawValue) display=\(display.rawValue) source=\(showSource) visible=\(visible)",
            "quicklook=\(quickLook != nil) item=\((quickLook?.previewItem as? NSURL)?.lastPathComponent ?? "-")",
            "player=\(playerView != nil) rate=\(playerView?.player?.rate ?? -1) status=\(playerView?.player?.currentItem?.status.rawValue ?? -1)",
            "web=\(MarkdownView.isAlive) code=\(code != nil) image=\(image != nil) watching=\(watch != nil) releasePending=\(releaseWork != nil)",
            "back=\(backStack.count) forward=\(forwardStack.count) find=\(!findBar.isHidden)",
            "answerView=\(current?.answer == true) shownAnswer=\(shownAnswerId.map { String($0.suffix(6)) } ?? "-") pinned=\(answerPinned != nil) newerWaiting=\(newerAnswerWaiting) headerAnswerButton=\(header.model.answerAvailable) headerDot=\(header.model.answerBadge) picker=\(header.model.canPick ? header.model.pickerTitle : "-")",
            RenderedAnswers.shared.debugSummary,
        ]
        if let c = code { lines.append("codeChars=\(c.textLength) scrollY=\(Int(c.scrollY))") }
        if let i = image { lines.append("imageZoom=\(String(format: "%.2f", i.magnification))") }
        return lines.joined(separator: "\n")
    }

    /// Test instances only (`--debug-control`): drive find, outline, zoom and Quick Look without clicks.
    ///   DistributedNotificationCenter post "mochi.preview.debug" object "<pid>:<command>"
    /// Commands: find <text> | next | prev | closefind | outline | zoom <factor> | fit | ql <path> | dump
    /// | answer | answers <on|off> | pick <n|latest> (n = how many answers back) | back | source | rendered | scroll <y> | eval <js>
    /// (eval writes $TMPDIR/mochi-preview-eval.txt)
    /// (dump writes $TMPDIR/mochi-preview-dump.txt).
    private func installDebugHook() {
        guard CommandLine.arguments.contains("--debug-control") else { return }
        let me = "\(getpid()):"
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("mochi.preview.debug"), object: nil,
                                                            queue: .main) { [weak self] n in
            guard let obj = n.object as? String, obj.hasPrefix(me) else { return }
            let parts = obj.dropFirst(me.count).split(separator: " ", maxSplits: 1).map(String.init)
            MainActor.assumeIsolated {
                guard let self, let cmd = parts.first else { return }
                let arg = parts.count > 1 ? parts[1] : ""
                switch cmd {
                case "find": self.openFind(); self.findBar.setQuery(arg); self.find(arg, 0)
                case "next": self.find(self.findBar.query, 1)
                case "prev": self.find(self.findBar.query, -1)
                case "closefind": self.closeFind()
                case "outline": self.toggleOutline()
                case "zoom": self.image?.zoom(by: CGFloat(Double(arg) ?? 2))
                case "fit": self.image?.fit()
                case "ql": OpenRouter.quickLook([URL(fileURLWithPath: arg)], from: self.view)   // debug: never activates the app
                case "answer": self.showAnswer()
                case "answers": MochiSettings.renderedAnswers = arg != "off"   // the Settings switch
                case "pick": self.pickAnswer(arg.isEmpty || arg == "latest" ? nil : RenderedAnswers.shared.answers.reversed().dropFirst(Int(arg) ?? 0).first?.id)
                case "back": self.goBack()
                case "source": self.headerAction(.source)
                case "rendered": self.headerAction(.rendered)
                case "scroll": self.markdown?.scroll(to: Double(arg) ?? 0)
                case "eval":
                    self.markdown?.evaluate(arg) { out in
                        try? (out + "\n").write(toFile: NSTemporaryDirectory() + "mochi-preview-eval.txt", atomically: true, encoding: .utf8)
                    }
                case "dump":
                    let text = self.debugState + "\nfindResult=\(self.findBar.resultText) outlineOpen=\(self.outlinePopover != nil) qlOpen=\(OpenRouter.isQuickLookOpen)\n"
                    try? text.write(toFile: NSTemporaryDirectory() + "mochi-preview-dump.txt", atomically: true, encoding: .utf8)
                default: break
                }
            }
        }
    }

    fileprivate var contentForDebug: NSView { content }
    fileprivate var playerForDebug: AVPlayer? { playerView?.player }
    fileprivate var visibleForDebug: Bool { visible }
}

// MARK: - Root view

/// The page's background, and the place its shortcuts are caught: only while the key focus is inside the
/// page, so ⌘F, ⌘+ and friends keep their usual meaning everywhere else.
private final class PreviewRootView: NSView {
    var onKeyEquivalent: ((NSEvent) -> Bool)?
    /// The new look places its parts itself.
    var onLayout: (() -> Void)?
    override var isFlipped: Bool { true }

    override func layout() { super.layout(); onLayout?() }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); onLayout?() }

    override func draw(_ dirtyRect: NSRect) {
        if Look.akari { return }   // the window's paper is behind it
        DT.bg.setFill()
        bounds.fill()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let fr = window?.firstResponder as? NSView, fr.isDescendant(of: self), onKeyEquivalent?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

// MARK: - Header

/// Row 1 (MPaneHeader): file name, folder, back / forward / find / open / reveal.
/// Row 2, for Markdown and other rendered text: Rendered | Source, and the outline toggle.
private final class PreviewHeader: NSView, PreviewHead {
    typealias Action = PreviewAction
    typealias Model = PreviewModel

    var model = Model() { didSet { if model != oldValue { apply() } } }
    var onAction: ((Action) -> Void)?

    private let pane = MPaneHeader("Preview")
    private let toolbar = NSView()
    private lazy var back = button("chevron.left", "Back", .back)
    private lazy var forward = button("chevron.right", "Forward", .forward)
    private lazy var findButton = button("magnifyingglass", "Find (⌘F)", .find)
    private lazy var openButton = button("arrow.up.forward.app", "Open in default app", .openExternal)
    private lazy var revealButton = button("folder", "Reveal in Files (⌥: in Finder)", .reveal)
    private lazy var outline = button("list.bullet.indent", "Outline", .outline)
    private lazy var answerButton = button("text.bubble", "Rendered answer", .answer)
    private lazy var picker: MButton = {
        let b = MButton("Latest", style: .ghost) { [weak self] in self?.onAction?(.answerPicker) }
        b.trailingSymbol = "chevron.down"
        b.toolTip = "Earlier answers"
        b.accessibilityRoleValue = .popUpButton
        return b
    }()
    /// "Load images", or only its icon where the panel is too narrow for the words.
    private lazy var loadImages: MButton = {
        let b = MButton("Load images", style: .ghost, symbol: "photo") { [weak self] in self?.onAction?(.loadImages) }
        b.toolTip = Self.loadImagesTip
        return b
    }()
    private lazy var loadImagesIcon = button("photo", Self.loadImagesTip, .loadImages)
    private static let loadImagesTip = "Load this document's images from the web"
    private lazy var segmented = MSegmented(["Rendered", "Source"]) { [weak self] i in
        self?.onAction?(i == 0 ? .rendered : .source)
    }

    /// The outline button, for anchoring its popover.
    var outlineButton: NSView? { model.canOutline ? outline : nil }
    /// The earlier-answers picker, for anchoring its menu.
    var pickerButton: NSView? { model.canPick ? picker : nil }

    /// The least the answers picker keeps before "Load images" gives up its words.
    private static let pickerRoom = DT.Space.s32 * 4

    private func button(_ symbol: String, _ label: String, _ action: Action) -> MIconButton {
        MIconButton(symbol, label: label, size: .row) { [weak self] in self?.onAction?(action) }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        pane.contentInset = SidePanel.contentInset
        addSubview(pane)   // the pane header's hairline, like Files, Diff and Tasks
        addSubview(toolbar)
        toolbar.addSubview(segmented)
        toolbar.addSubview(outline)
        toolbar.addSubview(picker)
        toolbar.addSubview(loadImages)
        toolbar.addSubview(loadImagesIcon)
        apply()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: DT.Size.paneHeader + (model.hasToggle ? DT.Space.s8 + DT.Size.control : 0))
    }

    private func apply() {
        pane.title = model.hasFile ? model.name : "Preview"
        pane.subtitle = model.hasFile && !model.path.isEmpty ? model.path : nil
        pane.subtitleIsPath = !model.isAnswer
        back.isEnabled = model.canBack
        forward.isEnabled = model.canForward
        findButton.isSelected = model.findOpen
        var acc: [NSView] = []
        // Always there, dimmed without history: the header keeps one shape from file to file (review r3 P3-5).
        acc += [back, forward]
        if model.canFind { acc.append(findButton) }
        if model.answerAvailable { acc.append(answerButton) }
        if model.hasFile && !model.isAnswer { acc += [openButton, revealButton] }
        let dot: NSColor? = model.answerBadge ? DT.accent : nil
        if answerButton.badge != dot { answerButton.badge = dot }
        answerButton.toolTip = model.answerBadge ? "Rendered answer (new)" : "Rendered answer"
        if acc.map(ObjectIdentifier.init) != pane.accessories.map(ObjectIdentifier.init) { pane.accessories = acc }
        pane.toolTip = model.hasFile && !model.isAnswer ? model.path : nil
        toolbar.isHidden = !model.hasToggle
        segmented.selectedIndex = model.source ? 1 : 0
        outline.isHidden = !model.canOutline
        outline.isSelected = model.outlineOpen
        picker.isHidden = !model.canPick
        if picker.title != model.pickerTitle { picker.title = model.pickerTitle }
        let lead = model.pickerAttention ? "arrow.up" : nil
        if picker.symbol != lead { picker.symbol = lead }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = DT.Size.paneHeader
        pane.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
        // The segmented row starts 8 under the hairline (like Files' filter row and Tasks' scope control).
        toolbar.frame = NSRect(x: 0, y: h + DT.Space.s8, width: bounds.width, height: DT.Size.control)
        let s = segmented.intrinsicContentSize
        segmented.frame = NSRect(x: DT.Space.s8, y: ((DT.Size.control - s.height) / 2).rounded(), width: s.width, height: s.height)
        let o = outline.intrinsicContentSize
        outline.frame = NSRect(x: bounds.width - SidePanel.trailingInset - o.width, y: ((DT.Size.control - o.height) / 2).rounded(), width: o.width, height: o.height)
        // The answers picker follows the segmented control, and gives way before the outline button.
        let p = picker.intrinsicContentSize
        let px = segmented.frame.maxX + DT.Space.s8
        var end = outline.isHidden ? bounds.width - SidePanel.trailingInset : outline.frame.minX - DT.Space.s4
        // "Load images" left of the outline button: in words when they fit beside a picker still wide enough to read.
        let words = loadImages.intrinsicContentSize, icon = loadImagesIcon.intrinsicContentSize
        let wide = end - words.width >= px + (picker.isHidden ? 0 : min(p.width, Self.pickerRoom) + DT.Space.s4)
        loadImages.isHidden = !model.canLoadImages || !wide
        loadImagesIcon.isHidden = !model.canLoadImages || wide
        if model.canLoadImages {
            let s = wide ? words : icon
            let f = NSRect(x: end - s.width, y: ((DT.Size.control - s.height) / 2).rounded(), width: s.width, height: s.height)
            if wide { loadImages.frame = f } else { loadImagesIcon.frame = f }
            end = f.minX - DT.Space.s4
        }
        let room = end - px
        picker.frame = NSRect(x: px, y: ((DT.Size.control - p.height) / 2).rounded(), width: max(0, min(p.width, room)), height: p.height)
    }
}

// MARK: - Find bar

/// Search field, "3 of 12", previous / next, close. Return = next, ⇧Return = previous, Esc closes.
private final class PreviewFindBar: NSView {
    var onSearch: ((String, Int) -> Void)?
    var onClose: (() -> Void)?
    private let field = MSearchField(placeholder: "Find in file")
    private let count = NSTextField(labelWithString: "")
    private lazy var prev = MIconButton("chevron.up", label: "Previous match (⇧⌘G)", size: .row) { [weak self] in self?.step(-1) }
    private lazy var next = MIconButton("chevron.down", label: "Next match (⌘G)", size: .row) { [weak self] in self?.step(1) }
    private lazy var close = MIconButton("xmark", label: "Close find (Esc)", size: .row) { [weak self] in self?.onClose?() }

    var query: String { field.stringValue }

    override init(frame: NSRect) {
        super.init(frame: frame)
        count.font = DT.font(.footnote)
        count.textColor = DT.muted
        count.alignment = .right
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        field.onChange = { [weak self] q in self?.onSearch?(q, 0) }
        field.onSubmit = { [weak self] _ in
            self?.step(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1)
        }
        field.onCancel = { [weak self] in self?.onClose?(); return true }
        let row = NSStackView(views: [field, count, prev, next, close])
        row.orientation = .horizontal
        row.spacing = DT.Space.s4
        row.edgeInsets = NSEdgeInsets(top: 0, left: DT.look(DT.Space.s8, SidePanel.rowInset), bottom: 0, right: DT.look(SidePanel.trailingInset, SidePanel.rowInset))   // the close button lines up with the header's icons
        row.setCustomSpacing(DT.Space.s8, after: field)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pin(row, in: self)
        setResult(count: 0, index: -1)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: DT.Size.paneHeader) }

    func focus() { field.focus() }

    /// For the debug hook.
    func setQuery(_ q: String) { field.stringValue = q }
    var resultText: String { count.stringValue }

    private func step(_ d: Int) {
        guard !query.isEmpty else { return }
        onSearch?(query, d)
    }

    func setResult(count n: Int, index: Int) {
        if query.isEmpty { count.stringValue = "" }
        else if n == 0 { count.stringValue = "No matches" }
        else { count.stringValue = "\(index + 1) of \(n >= PreviewFind.cap ? "\(PreviewFind.cap)+" : "\(n)")" }
        prev.isEnabled = n > 0
        next.isEnabled = n > 0
        prev.disabledReason = n > 0 ? nil : query.isEmpty ? "Write what to look for first" : "It isn’t in here"
        next.disabledReason = prev.disabledReason
    }
}

enum PreviewFind {
    /// Matches counted and highlighted at most (a one-letter query in a big file stays instant).
    static let cap = 2000
}

// MARK: - Skeleton

/// What a file shows in the frame it's opened, until its content is ready: a few quiet bars.
private final class PreviewSkeleton: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        DT.look(DT.panel, DT.sheet).setFill()
        bounds.fill()
        let pad = DT.look(DT.Space.s12, SidePanel.textInset), bar = DT.Space.s12, gap = DT.Space.s8
        let widths: [CGFloat] = [0.42, 0.9, 0.84, 0.66, 0.0, 0.88, 0.72]
        var y = DT.Space.s12
        if Look.akari { MDraw.words(says, in: NSRect(x: pad, y: y, width: max(0, bounds.width - pad * 2), height: 18), font: DT.font(.body), color: DT.ink3, line: 18); y += 18 + DT.Space.s12 }
        for w in Look.akari ? Array(widths.dropFirst()) : widths {
            if w > 0 {
                MDraw.shape(NSRect(x: pad, y: y, width: min(bounds.width - pad * 2, DT.look(.infinity, SidePanel.measure)) * w, height: bar), radius: DT.Radius.small, fill: DT.wash)
            }
            y += bar + gap
        }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .busyIndicator }
    override func accessibilityLabel() -> String? { DT.look("Loading", says) }
    /// What is being opened.
    var says = "Opening it" { didSet { if says != oldValue { needsDisplay = true } } }
}

// MARK: - Outline list

/// The Markdown outline in a popover: one MRow per heading (h1–h4, indented by level), scrolling past ten.
private final class PreviewOutlineList: NSView {
    static let width: CGFloat = DT.Size.row * 9
    private let scroll = NSScrollView()
    private let rows: [MRow]

    init(_ items: [MarkdownView.Heading], onPick: @escaping (String) -> Void) {
        if items.isEmpty {
            let r = MRow("No headings in this document")
            r.isDimmed = true
            rows = [r]
        } else {
            let top = items.map(\.level).min() ?? 1
            rows = items.map { h in
                let r = MRow(h.text) { onPick(h.id) }
                r.indent = min(3, h.level - top)
                r.titleWeight = h.level == top ? .medium : .regular
                return r
            }
        }
        super.init(frame: .zero)
        let doc = FlippedView()
        // Rows end at the clip, MScroll.reserve short of the knob (layout() follows the real clip width).
        // The document gets its size first: rows autoresize with it, and growing it from zero afterwards would
        // stretch every row by its whole width (titles then ran past the popover instead of truncating).
        let w = Self.width - DT.Space.s8 - MScroll.reserve
        doc.frame = NSRect(x: 0, y: 0, width: w, height: CGFloat(rows.count) * DT.Size.row)
        for (i, r) in rows.enumerated() {
            r.frame = NSRect(x: 0, y: CGFloat(i) * DT.Size.row, width: w, height: DT.Size.row)
            r.autoresizingMask = [.width]
            doc.addSubview(r)
        }
        self.doc = doc
        scroll.documentView = doc
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        MScroll.install(scroll)
        scroll.borderType = .noBorder
        pin(scroll, in: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var doc: NSView?

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.width - DT.Space.s8, height: CGFloat(min(rows.count, 10)) * DT.Size.row)
    }

    // Rows end at the clip, clear of the knob (MScroll.reserve).
    override func layout() {
        super.layout()
        let w = scroll.contentSize.width
        if let doc, w > 0, abs(doc.frame.width - w) > 0.5 {
            doc.setFrameSize(NSSize(width: w, height: doc.frame.height))
            for r in rows { r.needsDisplay = true }   // titles truncate again at the new width
        }
    }
    override var fittingSize: NSSize { intrinsicContentSize }

    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
}

// MARK: - Code view

/// Read-only text in SF Mono on the card. TextKit 1 with non-contiguous layout, so a long file
/// only lays out what's scrolled into view. Find highlights matches with temporary attributes (no
/// relayout) and selects the current one.
final class PreviewCodeView: NSView {
    private let scroll = NSScrollView()
    private let textView: PreviewTextView
    private var wraps = true
    private var matches: [NSRange] = []
    private var foundLast = (query: "", index: -1)
    private var matchQuery = ""
    private var matchIndex = -1
    private let fade = PreviewFade(.right)
    private var scrollTrailing: NSLayoutConstraint!

    private static let selection = NSColor(name: nil) { DT.terminalTheme(for: $0).selection }

    override init(frame: NSRect) {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0   // text starts 8 into the scroll view (+4 card inset = 12)
        layout.addTextContainer(container)
        textView = PreviewTextView(frame: .zero, textContainer: container)
        super.init(frame: frame)
        textView.isEditable = false
        textView.focusRingType = .none
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.drawsBackground = !Look.akari
        textView.backgroundColor = DT.panel
        textView.textColor = DT.text
        textView.font = DT.font(.mono)
        // No side inset: the scroll view starts 8 in, and on the right the clip already stops MScroll.reserve
        // short of the knob, so wrapped lines end 12 + 4 from the card edge instead of 8 more.
        textView.textContainerInset = Look.akari ? PreviewTextView.paperInset : NSSize(width: 0, height: DT.Space.s8)
        textView.isVerticallyResizable = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.selectedTextAttributes = [.backgroundColor: Self.selection]
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = !Look.akari
        scroll.backgroundColor = DT.panel
        MScroll.install(scroll, reserve: !Look.akari)
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        // Unwrapped lines run past the card: fade them out before the trailing edge instead of cutting a glyph
        // against it. The clip stops MScroll.reserve short of the scroll view's edge (the knob's band), so the last
        // 12 pt are clean fill and nothing is clipped mid-glyph at the edge (review r2 P3-18, r3); the fade ends
        // where the clip does.
        scrollTrailing = scroll.trailingAnchor.constraint(equalTo: trailingAnchor)
        fade.translatesAutoresizingMaskIntoConstraints = false
        addSubview(fade)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DT.look(DT.Space.s8, 0)),
            scrollTrailing,
            fade.topAnchor.constraint(equalTo: topAnchor),
            fade.bottomAnchor.constraint(equalTo: bottomAnchor),
            fade.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -MScroll.reserve),
            fade.widthAnchor.constraint(equalToConstant: DT.Space.s24),
        ])
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The fade shows only while there is more text to the right.
    @objc private func scrolled() {
        let clip = scroll.contentView.bounds
        fade.isHidden = Look.akari || wraps || textView.frame.width <= clip.width + 1 || clip.maxX >= textView.frame.width - 1
    }

    override func layout() {
        super.layout()
        fitWords()
        scrolled()
    }
    /// The new look: words that wrap are never wider than a page's words are, however wide the panel; code has all of it.
    /// The line at the top stays there when the wrapping changes.
    private func fitWords() {
        guard Look.akari else { return }
        let w = scroll.contentSize.width, plain = PreviewTextView.paperInset, over = wraps ? max(0, w - plain.width * 2 - SidePanel.measure) : 0
        let inset = NSSize(width: plain.width + (over / 2).rounded(.up), height: plain.height), measure = wraps ? w - inset.width * 2 : 0
        let turned = measure != fitted && fitted > 0 && measure > 0 && scrollY > 0, at = turned ? visibleCharacterStart() : 0
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        fitted = measure
        if turned { scroll(toCharacter: at) }
    }
    private var fitted: CGFloat = 0

    var textLength: Int { textView.textStorage?.length ?? 0 }
    var scrollY: CGFloat { scroll.contentView.bounds.origin.y }

    func focus() { window?.makeFirstResponder(textView) }

    func show(_ styled: SyntaxColor.Result, wrap: Bool, keepScroll: Bool) {
        let origin = scroll.contentView.bounds.origin
        setWrap(wrap)
        foundLast = (matchQuery, matchIndex)
        matches = []
        matchQuery = ""
        fitWords()
        textView.textStorage?.setAttributedString(styled.text)
        if Look.akari { textView.number(upTo: styled.end, lit: styled.highlightRange) }
        DispatchQueue.main.async { [weak self] in self?.scrolled() }
        // The file was written again: the line it was opened at stays lit, and the reader stays where they are.
        if keepScroll {
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        } else if let r = styled.highlightRange {
            // Centre the line, once the text view has grown to fit the new text.
            scroll.contentView.scroll(to: .zero)
            DispatchQueue.main.async { [weak self] in self?.centre(r) }
        } else {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    /// Finds `query` (case-insensitive). direction 0: (re)search, keeping the current match if it still
    /// exists; ±1: next / previous. Returns (count, current index).
    /// `scrolls` false: the text was replaced under the reader, who stays where they are.
    func find(_ query: String, direction: Int, scrolls: Bool = true) -> (Int, Int) {
        guard let lm = textView.layoutManager else { return (0, -1) }
        let ns = textView.string as NSString
        if query != matchQuery || direction == 0 {
            clearHighlights()
            matchQuery = query
            matches = []
            if !query.isEmpty {
                var r = NSRange(location: 0, length: ns.length)
                while matches.count < PreviewFind.cap {
                    let m = ns.range(of: query, options: [.caseInsensitive], range: r)
                    if m.location == NSNotFound { break }
                    matches.append(m)
                    r = NSRange(location: NSMaxRange(m), length: ns.length - NSMaxRange(m))
                }
            }
            for m in matches { lm.addTemporaryAttribute(.backgroundColor, value: DT.look(DT.accentWash, DT.press), forCharacterRange: m) }
            // Start at the first match at or below the top of the view.
            let top = visibleCharacterStart()
            matchIndex = matches.isEmpty ? -1 : !scrolls && foundLast.query == query && foundLast.index >= 0 ? min(foundLast.index, matches.count - 1) : (matches.firstIndex { $0.location >= top } ?? 0)
        } else if !matches.isEmpty {
            matchIndex = (matchIndex + direction + matches.count) % matches.count
        }
        if matchIndex >= 0 {
            let m = matches[matchIndex]
            if Look.akari {
                // The one you are at in ink, as in rendered Markdown, instead of the system's yellow bubble.
                mark(m, in: lm)
                if scrolls { textView.scrollRangeToVisible(m) }
                return (matches.count, matchIndex)
            }
            guard scrolls else { return (matches.count, matchIndex) }
            textView.setSelectedRange(m)
            textView.scrollRangeToVisible(m)
            if direction != 0 || query.count > 0 { textView.showFindIndicator(for: m) }
        }
        return (matches.count, matchIndex)
    }

    private var marked: NSRange?
    private func mark(_ m: NSRange, in lm: NSLayoutManager) {
        if let old = marked, NSMaxRange(old) <= textLength {
            lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: old)
            if matches.contains(old) { lm.addTemporaryAttribute(.backgroundColor, value: DT.press, forCharacterRange: old) }
        }
        marked = m
        lm.addTemporaryAttributes([.backgroundColor: DT.ink, .foregroundColor: DT.sheet], forCharacterRange: m)
    }

    func clearFind() {
        clearHighlights()
        matches = []
        matchQuery = ""
        matchIndex = -1
    }

    private func clearHighlights() {
        guard let lm = textView.layoutManager else { return }
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: textLength))
        if marked != nil { lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: textLength)); marked = nil }
    }

    /// The source text shown, and the character at the top of the visible area (Source ↔ Rendered).
    var text: String { textView.string }
    var topCharacter: Int { visibleCharacterStart() }

    var scrollFraction: Double {
        let range = textView.frame.height - scroll.contentView.bounds.height
        return range > 0 ? Double(scroll.contentView.bounds.minY / range) : 0
    }

    /// Puts the line holding character `c` at the top, once the text has laid out.
    func scroll(toCharacter c: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let lm = self.textView.layoutManager, c <= self.textLength else { return }
            let glyph = lm.glyphIndexForCharacter(at: c)
            lm.ensureLayout(forGlyphRange: NSRange(location: 0, length: min(lm.numberOfGlyphs, glyph + 1)))
            self.textView.sizeToFit()
            let rect = lm.lineFragmentRect(forGlyphAt: min(glyph, max(0, lm.numberOfGlyphs - 1)), effectiveRange: nil)
            let maxY = max(0, self.textView.frame.height - self.scroll.contentView.bounds.height)
            self.scroll.contentView.scroll(to: NSPoint(x: 0, y: min(maxY, max(0, rect.minY + self.textView.textContainerOrigin.y))))
            self.scroll.reflectScrolledClipView(self.scroll.contentView)
        }
    }

    func scroll(toFraction f: Double) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let lm = self.textView.layoutManager else { return }
            lm.ensureLayout(forGlyphRange: NSRange(location: 0, length: lm.numberOfGlyphs))
            self.textView.sizeToFit()
            let maxY = max(0, self.textView.frame.height - self.scroll.contentView.bounds.height)
            self.scroll.contentView.scroll(to: NSPoint(x: 0, y: (maxY * CGFloat(min(1, max(0, f)))).rounded()))
            self.scroll.reflectScrolledClipView(self.scroll.contentView)
        }
    }

    /// Back to where the reader was, at once.
    func scroll(toY y: CGFloat) {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return }
        let high = scroll.contentView.bounds.height
        lm.ensureLayout(forBoundingRect: NSRect(x: 0, y: 0, width: 10, height: y + high), in: tc)
        textView.sizeToFit()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, max(0, textView.frame.height - high))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func visibleCharacterStart() -> Int {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return 0 }
        let rect = scroll.contentView.bounds
        let g = lm.glyphIndex(for: NSPoint(x: 0, y: max(0, rect.minY - textView.textContainerOrigin.y)), in: tc)
        return lm.characterIndexForGlyph(at: g)
    }

    private func centre(_ r: NSRange) {
        guard let lm = textView.layoutManager, let tc = textView.textContainer, NSMaxRange(r) <= textLength else { return }
        let glyphs = lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
        lm.ensureLayout(forGlyphRange: NSRange(location: 0, length: NSMaxRange(glyphs)))
        textView.sizeToFit()
        let rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        let visible = scroll.contentView.bounds.height
        let maxY = max(0, textView.frame.height - visible)
        let y = min(maxY, max(0, rect.midY + textView.textContainerOrigin.y - visible / 2))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func setWrap(_ wrap: Bool) {
        guard wrap != wraps, let tc = textView.textContainer else { return }
        wraps = wrap
        scroll.hasHorizontalScroller = !wrap
        MScroll.install(scroll, reserve: !Look.akari)   // Mochi's knob for the scroller just added (and the bottom band with it)
        textView.isHorizontallyResizable = !wrap
        tc.widthTracksTextView = wrap
        if wrap {
            textView.autoresizingMask = [.width]
            tc.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
            textView.frame.size.width = scroll.contentSize.width
        } else {
            textView.autoresizingMask = []
            tc.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
    }
}

/// The code view's text. In the new look it brings its own margins and stands behind its line numbers, which are only
/// drawn: they aren't selected, copied or read out.
private final class PreviewTextView: NSTextView {
    /// Numbers end at 36 in a column 44 wide; two characters further the code begins (app.css, `.mw-l`).
    private static let column: CGFloat = 44, numbersEnd = column - DT.Space.s8
    private static let left = column + (("0" as NSString).size(withAttributes: [.font: DT.font(.mono)]).width * 2).rounded()
    /// Both sides together: the text begins at `left` and ends 24 before the edge.
    static let paperInset = NSSize(width: (left + SidePanel.textInset) / 2, height: DT.Space.s16)
    private var starts: [Int] = []
    private var lit: NSRange?

    /// The document begins where its clip does. A clip that changes its height while the text is being put in would push
    /// the text view off zero, and every place in it with it.
    override func setFrameOrigin(_ p: NSPoint) { super.setFrameOrigin(Look.akari ? .zero : p) }

    override var textContainerOrigin: NSPoint {
        Look.akari ? NSPoint(x: Self.left, y: Self.paperInset.height) : super.textContainerOrigin
    }

    /// Lines beginning before `end` get their number; the line someone jumped to a wash from edge to edge.
    func number(upTo end: Int, lit: NSRange?) {
        self.lit = lit
        let s = string as NSString
        starts = []
        var at = 0
        while at < min(end, s.length) { starts.append(at); at = NSMaxRange(s.lineRange(for: NSRange(location: at, length: 0))) }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if Look.akari { drawLines(dirtyRect) }
        super.draw(dirtyRect)
    }

    private func drawLines(_ dirty: NSRect) {
        guard let lm = layoutManager, let tc = textContainer, !starts.isEmpty else { return }
        let o = textContainerOrigin, seen = visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: dirty.offsetBy(dx: -o.x, dy: -o.y), in: tc)
        if let lit, lit.length > 0 {
            DT.press.setFill()
            lm.enumerateLineFragments(forGlyphRange: lm.glyphRange(forCharacterRange: lit, actualCharacterRange: nil)) { r, _, _, _, _ in
                NSRect(x: min(0, seen.minX), y: r.minY + o.y, width: max(self.bounds.width, seen.maxX), height: r.height).fill()
            }
        }
        let fonts = SyntaxColor.fonts, ink: [NSAttributedString.Key: Any] = [.font: fonts.code, .foregroundColor: DT.ink3]
        lm.enumerateLineFragments(forGlyphRange: glyphs) { r, _, _, g, _ in
            let c = lm.characterIndexForGlyph(at: g.location)
            // The line this fragment begins, if it does.
            var low = 0, high = self.starts.count
            while low < high { let mid = (low + high) / 2; if self.starts[mid] < c { low = mid + 1 } else { high = mid } }
            guard low < self.starts.count, self.starts[low] == c else { return }
            // Without options the rectangle's origin is the baseline: the one the code's own words stand on.
            let n = String(low + 1) as NSString, w = n.size(withAttributes: ink).width
            n.draw(with: NSRect(x: Self.numbersEnd - w, y: r.maxY + o.y + fonts.code.descender - fonts.lift, width: w, height: r.height), options: [], attributes: ink)
        }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

/// What runs out of sight fades into the ground: code at the card's right edge (today's look), and what has scrolled away
/// under the bar (the new one). Never takes clicks.
private final class PreviewFade: NSView {
    enum Side { case right, top }
    private let side: Side
    init(_ side: Side) { self.side = side; super.init(frame: .zero); if side == .top { wantsLayer = true } }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let ground = side == .top ? DT.sheet : DT.panel, clear = ground.withAlphaComponent(0)   // design-lint:allow gradient end: the ground at zero alpha
        // In a flipped view 90 degrees runs from the top down.
        if side == .top { NSGradient(starting: ground, ending: clear)?.draw(in: bounds, angle: 90) } else { NSGradient(starting: clear, ending: ground)?.draw(in: bounds, angle: 0) }
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

// MARK: - Image view

/// Decoding happens off the main thread with ImageIO: the image arrives as a CGImage ready to draw at
/// its point size (pixels at the file's DPI), capped at 8192 px on the long side. GIFs keep their
/// animation (decoded by NSImage, which plays them).
enum PreviewImage {
    struct Decoded: @unchecked Sendable {
        let image: NSImage
        let pointSize: NSSize
    }

    static let maxPixels = 8192

    static func decode(_ url: URL) -> Decoded? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0 else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let dpi = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        if CGImageSourceGetCount(src) > 1, UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .gif) == true,
           let img = NSImage(contentsOf: url) {
            return Decoded(image: img, pointSize: NSSize(width: pw, height: ph))
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(Double(maxPixels), max(pw, ph, 1)),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        // Retina screenshots (144 dpi) show at their point size, like Finder's Quick Look.
        let scale = dpi > 72 ? 72 / dpi : 1
        let size = NSSize(width: (Double(cg.width) * scale).rounded(), height: (Double(cg.height) * scale).rounded())
        return Decoded(image: NSImage(cgImage: cg, size: size), pointSize: size)
    }
}

/// Zoom and pan: pinch, ⌘+ ⌘− ⌘0 (fit), double-click toggles fit / 100%, drag to pan. Fits on open and
/// never enlarges a small image to fit. Small images sit centred.
final class PreviewImageView: NSView {
    private let scroll = NSScrollView()
    private let imageView = PannableImageView()
    private var fitted = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.contentView = CenteringClipView()
        scroll.documentView = imageView
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.02
        scroll.maxMagnification = 16
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        // A pannable canvas: the content is the picture itself, so no band (and the centring clip stays).
        MScroll.install(scroll, reserve: false)
        scroll.drawsBackground = !Look.akari
        scroll.backgroundColor = DT.panel
        scroll.borderType = .noBorder
        imageView.imageScaling = .scaleAxesIndependently
        imageView.animates = true
        imageView.onDoubleClick = { [weak self] p in self?.toggleZoom(at: p) }
        // The card already insets its content 4; 8 more puts the image on the same 12 pt line as the text.
        let gap = DT.look(DT.Space.s8, SidePanel.textInset)
        pin(scroll, in: self, insets: NSEdgeInsets(top: DT.look(gap, DT.Space.s12), left: gap, bottom: gap, right: gap))
        NotificationCenter.default.addObserver(self, selector: #selector(userMagnified), name: NSScrollView.didEndLiveMagnifyNotification, object: scroll)
    }

    required init?(coder: NSCoder) { fatalError() }

    var magnification: CGFloat { scroll.magnification }
    func focus() { window?.makeFirstResponder(imageView) }

    func show(_ d: PreviewImage.Decoded, keepZoom: Bool) {
        let sameSize = imageView.frame.size == d.pointSize
        imageView.image = d.image
        imageView.frame = NSRect(origin: .zero, size: d.pointSize)
        if !(keepZoom && sameSize) || fitted { fit() }
    }

    override func layout() {
        super.layout()
        if fitted { fit() }
    }

    /// The whole image in view, never above 100%.
    func fit() {
        fitted = true
        let size = imageView.frame.size, view = scroll.contentSize
        guard size.width > 0, size.height > 0, view.width > 0 else { return }
        let m = min(1, min(view.width / size.width, view.height / size.height))
        scroll.magnification = max(scroll.minMagnification, m)
    }

    func zoom(by factor: CGFloat) {
        fitted = false
        let clip = scroll.contentView.bounds
        scroll.setMagnification(scroll.magnification * factor, centeredAt: NSPoint(x: clip.midX, y: clip.midY))
    }

    private func toggleZoom(at p: NSPoint) {
        if fitted, scroll.magnification < 0.999 {
            fitted = false
            scroll.setMagnification(1, centeredAt: p)
        } else {
            fit()
        }
    }

    @objc private func userMagnified() { fitted = false }

    /// Keeps a document smaller than the view in its middle (the new look: at the top, where every other page begins).
    private final class CenteringClipView: NSClipView {
        override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
            var r = super.constrainBoundsRect(proposed)
            guard let doc = documentView else { return r }
            if doc.frame.width < r.width { r.origin.x = (doc.frame.width - r.width) / 2 }
            if doc.frame.height < r.height { r.origin.y = (doc.frame.height - r.height) / DT.look(2, isFlipped ? .infinity : 1) }
            return r
        }
    }

    /// The image itself: takes focus on click (so ⌘+ reaches the page), pans on drag.
    private final class PannableImageView: NSImageView {
        var onDoubleClick: ((NSPoint) -> Void)?
        private var dragStart: (NSPoint, NSPoint)?
        override var acceptsFirstResponder: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            if event.clickCount == 2 { onDoubleClick?(convert(event.locationInWindow, from: nil)); return }
            guard let clip = enclosingScrollView?.contentView else { return }
            dragStart = (event.locationInWindow, clip.bounds.origin)
            NSCursor.closedHand.push()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let (start, origin) = dragStart, let sv = enclosingScrollView else { return }
            let m = max(sv.magnification, 0.01)
            let dx = (event.locationInWindow.x - start.x) / m, dy = (event.locationInWindow.y - start.y) / m
            // The clip view isn't flipped against the window: dragging down shows what's above.
            let target = NSPoint(x: origin.x - dx, y: origin.y + (isFlipped ? dy : -dy))
            sv.contentView.scroll(to: sv.contentView.constrainBoundsRect(NSRect(origin: target, size: sv.contentView.bounds.size)).origin)
            sv.reflectScrolledClipView(sv.contentView)
        }

        override func mouseUp(with event: NSEvent) {
            if dragStart != nil { NSCursor.pop() }
            dragStart = nil
        }

        override func resetCursorRects() { addCursorRect(visibleRect, cursor: .openHand) }
    }
}

// MARK: - Media

/// AVPlayerView with its inline controls, plus keys once clicked: ← / → scrub 5 s (⌥: 1 s), Space plays
/// or pauses.
private final class PreviewPlayerView: AVPlayerView {
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard let p = player else { return super.keyDown(with: event) }
        let step: Double = event.modifierFlags.contains(.option) ? 1 : 5
        switch event.keyCode {
        case 123, 124:
            let now = p.currentTime().seconds.isFinite ? p.currentTime().seconds : 0
            var t = now + (event.keyCode == 123 ? -step : step)
            if let d = p.currentItem?.duration.seconds, d.isFinite { t = min(t, d) }
            p.seek(to: CMTime(seconds: max(0, t), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        case 49:
            if p.rate == 0 { p.play() } else { p.pause() }
        default:
            super.keyDown(with: event)
        }
    }
}

// MARK: - Quick Look panel (Space)

/// The system Quick Look panel for a list's selection (OpenRouter.quickLook). It sits in the key window's
/// responder chain (right after the window), which is how QLPreviewPanel finds its controller.
@MainActor
final class QuickLookBridge: NSResponder, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookBridge()
    private var urls: [URL] = []
    private var index = 0

    var isOpen: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    func toggle(_ urls: [URL], index: Int, window: NSWindow?) {
        if isOpen { QLPreviewPanel.shared().orderOut(nil); return }
        guard !urls.isEmpty, let window else { return }
        self.urls = urls
        self.index = max(0, min(urls.count - 1, index))
        if window.nextResponder !== self {
            nextResponder = window.nextResponder
            window.nextResponder = self
        }
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.updateController()
        // No key window in the chain yet (the app just activated, a test instance): take control directly.
        if panel.dataSource == nil {
            panel.dataSource = self
            panel.delegate = self
        }
        // orderFront, not makeKey: the list keeps the keyboard, so arrows move its selection.
        panel.orderFront(nil)
        panel.reloadData()
        panel.currentPreviewItemIndex = self.index
    }

    func follow(_ urls: [URL], index: Int) {
        guard isOpen, !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.urls = urls
        self.index = max(0, min(urls.count - 1, index))
        panel.reloadData()
        panel.currentPreviewItemIndex = self.index
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { urls.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated { urls.indices.contains(index) ? urls[index] as NSURL : nil }
    }
}

// MARK: - Reading text

enum PreviewText {
    static let maxBytes = 2 << 20
    static let maxLines = 5_000

    struct Loaded {
        var string: String
        var truncated: Bool
        var readable = true
    }

    /// Up to 2 MB and 5,000 lines of the file, decoded as UTF-8 (lossy).
    static func read(_ url: URL) -> Loaded {
        guard let h = try? FileHandle(forReadingFrom: url) else { return Loaded(string: "", truncated: false, readable: false) }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: maxBytes + 1)) ?? Data()
        var truncated = data.count > maxBytes
        var s = String(decoding: data.prefix(maxBytes), as: UTF8.self)
        var lines = 0
        var cut: String.Index?
        for i in s.utf8.indices where s.utf8[i] == 10 {
            lines += 1
            if lines == maxLines { cut = i; break }
        }
        if let cut, s.utf8.index(after: cut) < s.endIndex {
            s = String(s[..<cut])
            truncated = true
        }
        return Loaded(string: s, truncated: truncated)
    }

    /// A NUL in the first 8 KB, or bytes that aren't UTF-8, means binary.
    static func looksBinary(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: 8192)) ?? Data()
        if data.contains(0) { return true }
        if data.isEmpty { return false }
        // Allow a multi-byte sequence cut off at the end of the sample.
        for trim in 0..<4 where data.count > trim {
            if String(data: data.dropLast(trim), encoding: .utf8) != nil { return false }
        }
        return true
    }
}

// MARK: - Syntax colouring

struct SyntaxLang {
    var keywords: Set<String> = []
    var lineComments: [String] = []
    var blockComments: [(String, String)] = []
    var quotes: Set<UInt16> = [34, 39]          // " '
    var multilineQuotes: Set<UInt16> = []       // e.g. ` in JS, Go
    var tripleQuotes = false                    // """ (Swift, Python, Kotlin)
    var types = true                            // Capitalised identifiers coloured as types
    var markup = false                          // <tags> (HTML/XML)
    var markdown = false
    var wraps = false                           // soft-wrap long lines (prose) instead of scrolling

    static let plain = SyntaxLang(quotes: [], types: false, wraps: true)

    private static func kw(_ s: String) -> Set<String> { Set(s.split(separator: " ").map(String.init)) }

    static let swift = SyntaxLang(keywords: kw("actor any as associatedtype async await break case catch class continue default defer deinit do dynamic else enum extension fallthrough false fileprivate final for func get guard if import in indirect init inout internal is lazy let mutating nil nonisolated open operator override private protocol public repeat rethrows return self Self set some static struct subscript super switch throw throws true try typealias unowned var weak where while willSet didSet @MainActor @escaping @objc @available @discardableResult"),
                                  lineComments: ["//"], blockComments: [("/*", "*/")], quotes: [34], tripleQuotes: true)
    static let js = SyntaxLang(keywords: kw("abstract as async await break case catch class const constructor continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface keyof let namespace new null of private protected public readonly return set static super switch this throw true try type typeof undefined var void while with yield"),
                               lineComments: ["//"], blockComments: [("/*", "*/")], quotes: [34, 39, 96], multilineQuotes: [96])
    static let python = SyntaxLang(keywords: kw("False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda match case nonlocal not or pass raise return self try while with yield"),
                                   lineComments: ["#"], tripleQuotes: true)
    static let go = SyntaxLang(keywords: kw("break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var"),
                               lineComments: ["//"], blockComments: [("/*", "*/")], quotes: [34, 39, 96], multilineQuotes: [96])
    static let rust = SyntaxLang(keywords: kw("as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while"),
                                 lineComments: ["//"], blockComments: [("/*", "*/")], quotes: [34])
    static let cFamily = SyntaxLang(keywords: kw("auto bool break case catch char class const constexpr continue default delete do double else enum explicit extern false float for friend goto if inline int long namespace new nullptr operator private protected public register return short signed sizeof static struct switch template this throw true try typedef typename union unsigned using virtual void volatile while #include #define #ifdef #ifndef #endif #if #else #pragma #import @interface @implementation @end @property @class @protocol self nil YES NO"),
                                    lineComments: ["//"], blockComments: [("/*", "*/")])
    static let jvm = SyntaxLang(keywords: kw("abstract as break case catch class companion const continue data default do else enum extends false final finally for fun if implements import in interface internal is lateinit new null object open override package private protected public return sealed static super switch this throw throws true try val var void when while"),
                                lineComments: ["//"], blockComments: [("/*", "*/")], tripleQuotes: true)
    static let ruby = SyntaxLang(keywords: kw("alias and begin break case class def defined? do else elsif end ensure false for if in module next nil not or redo require rescue retry return self super then true undef unless until when while yield"),
                                 lineComments: ["#"])
    static let shell = SyntaxLang(keywords: kw("if then else elif fi for while until do done case esac in function return local export source alias unset set echo exit break continue true false"),
                                  lineComments: ["#"], types: false)
    static let sql = SyntaxLang(keywords: kw("select from where and or not insert into values update set delete create table index view drop alter add primary key foreign references join left right inner outer on group by order having limit offset as distinct null is in like between case when then else end union all exists default unique SELECT FROM WHERE AND OR NOT INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE INDEX VIEW DROP ALTER ADD PRIMARY KEY FOREIGN REFERENCES JOIN LEFT RIGHT INNER OUTER ON GROUP BY ORDER HAVING LIMIT OFFSET AS DISTINCT NULL IS IN LIKE BETWEEN CASE WHEN THEN ELSE END UNION ALL EXISTS DEFAULT UNIQUE"),
                                lineComments: ["--"], blockComments: [("/*", "*/")], types: false)
    static let config = SyntaxLang(keywords: kw("true false null yes no on off"), lineComments: ["#"], types: false)
    static let ini = SyntaxLang(keywords: kw("true false yes no on off"), lineComments: ["#", ";"], types: false)
    static let json = SyntaxLang(keywords: kw("true false null"), quotes: [34], types: false)
    static let css = SyntaxLang(keywords: kw("important media import from to keyframes supports"), blockComments: [("/*", "*/")], types: false)
    static let lua = SyntaxLang(keywords: kw("and break do else elseif end false for function goto if in local nil not or repeat return then true until while"),
                                lineComments: ["--"])
    static let markupLang = SyntaxLang(blockComments: [("<!--", "-->")], quotes: [34, 39], types: false, markup: true)
    static let markdownLang = SyntaxLang(quotes: [], types: false, markdown: true, wraps: true)

    static let byExtension: [String: SyntaxLang] = {
        var m: [String: SyntaxLang] = [:]
        func add(_ lang: SyntaxLang, _ exts: String) { for e in exts.split(separator: " ") { m[String(e)] = lang } }
        add(.swift, "swift")
        add(.js, "js jsx mjs cjs ts tsx mts cts")
        add(.python, "py pyi pyw")
        add(.go, "go")
        add(.rust, "rs")
        add(.cFamily, "c h cc cpp cxx hpp hh m mm cs zig")
        add(.jvm, "java kt kts scala groovy gradle dart")
        add(.ruby, "rb rake gemspec")
        add(.shell, "sh bash zsh fish command")
        add(.sql, "sql")
        add(.config, "yml yaml toml conf cfg properties env dockerfile mk make cmake nix")
        add(.ini, "ini")
        add(.json, "json jsonc json5 jsonl ndjson")
        add(.css, "css scss sass less")
        add(.lua, "lua")
        add(.markupLang, "xml plist html htm svg vue xib storyboard entitlements")
        add(.markdownLang, "md markdown mdx mdown mkd")
        add(.plain, "txt text log")
        return m
    }()

    static func forFile(_ url: URL) -> SyntaxLang {
        let name = url.lastPathComponent.lowercased()
        if let l = byExtension[url.pathExtension.lowercased()] { return l }
        if ["makefile", "gnumakefile", "dockerfile", "containerfile", "gemfile", "rakefile", "podfile", "brewfile", "procfile"].contains(name) {
            return name.hasSuffix("file") && name != "makefile" && name != "gnumakefile" && name != "dockerfile" && name != "containerfile" ? .ruby : .config
        }
        if name.hasPrefix(".") && (name.hasSuffix("rc") || name.hasSuffix("profile") || name.hasPrefix(".env")) { return .shell }
        if name == ".gitignore" || name == ".gitattributes" || name == ".editorconfig" { return .config }
        return .plain
    }
}

enum SyntaxColor {
    struct Result {
        var text: NSAttributedString
        /// The requested line's character range, highlighted and scrolled to.
        var highlightRange: NSRange?
        /// Where the file's own text ends (a note may follow it).
        var end = 0
    }

    /// The type a file is set in, resolved on the main thread. `line` and `lift`: the new look's fixed line height, and how
    /// far up the words go to stand in its middle.
    struct Fonts: @unchecked Sendable {
        let code, bold, italic, note: NSFont
        var line: CGFloat?, lift: CGFloat = 0
    }
    @MainActor static var fonts: Fonts {
        let code = DT.font(.mono), bold = DT.font(.mono, .semibold), note = DT.font(.caption)
        guard Look.akari else { return Fonts(code: code, bold: bold, italic: code, note: note) }
        let italic = NSFont(descriptor: code.fontDescriptor.withSymbolicTraits(.italic), size: code.pointSize) ?? code
        let line = DT.step(DT.Space.s16 + 1, MCodeBlock.line, DT.Space.s16 + DT.Space.s4)
        return Fonts(code: code, bold: bold, italic: italic, note: DT.font(.footnote), line: line, lift: MCodeBlock.lift(code, line))
    }

    private enum Role { case keyword, string, comment, number, type, tag, heading }

    // The terminal's ANSI palette (DT.terminalTheme), the same colours as the Markdown page's highlight.js.
    private static let themes = (dark: DT.terminalTheme(dark: true), light: DT.terminalTheme(dark: false))
    private static func ansi(_ i: Int) -> NSColor {
        NSColor(name: nil) { DT.isDark($0) ? themes.dark.ansi[i] : themes.light.ansi[i] }
    }
    private static let colors: [Role: NSColor] = [
        .keyword: ansi(5), .string: ansi(2), .comment: DT.muted, .number: ansi(3), .type: ansi(6), .tag: ansi(1), .heading: ansi(4),
    ]
    private static let lineHighlight = DT.accentWash

    /// The new look sets code in ink, by weight and slant instead of colour (app.css, .k1 to .k4).
    private static func ink(_ role: Role, _ f: Fonts) -> [NSAttributedString.Key: Any]? {
        switch role {
        case .keyword, .tag: return [.foregroundColor: DT.ink2, .font: f.bold]
        case .heading: return [.font: f.bold]
        case .string: return [.foregroundColor: DT.ink2]
        case .comment: return [.foregroundColor: DT.ink3, .font: f.italic]
        case .number, .type: return nil
        }
    }
    /// Keywords by grammar, but they read as names and values: bold, they would be all one sees.
    private static let quiet: Set<String> = ["this", "self", "Self", "super", "true", "false", "True", "False", "null", "nil", "None", "undefined", "yes", "no", "on", "off", "YES", "NO", "NULL"]

    /// Fonts come from the caller (the main thread resolves the type scale).
    static func attributed(_ loaded: PreviewText.Loaded, lang: SyntaxLang, highlightLine: Int?, fonts: Fonts) -> Result {
        let font = fonts.code, headingFont = fonts.bold, noteFont = fonts.note
        let para = NSMutableParagraphStyle()
        if let line = fonts.line { para.minimumLineHeight = line; para.maximumLineHeight = line } else { para.lineHeightMultiple = 1.12 }
        para.lineBreakMode = lang.wraps ? .byWordWrapping : .byClipping
        para.tabStops = []
        para.defaultTabInterval = 4 * ("0" as NSString).size(withAttributes: [.font: font]).width
        let out = NSMutableAttributedString(string: loaded.string, attributes: [.font: font, .foregroundColor: DT.text, .paragraphStyle: para])
        let ns = loaded.string as NSString
        out.beginEditing()
        if Look.akari {
            out.addAttribute(.baselineOffset, value: fonts.lift, range: NSRange(location: 0, length: ns.length))
            for (range, role) in tokens(Array(loaded.string.utf16), lang: lang) {
                if role == .keyword, quiet.contains(ns.substring(with: range)) { continue }
                if let a = ink(role, fonts) { out.addAttributes(a, range: range) }
            }
        } else { for (range, role) in tokens(Array(loaded.string.utf16), lang: lang) {
            out.addAttribute(.foregroundColor, value: colors[role]!, range: range)
            if role == .heading { out.addAttribute(.font, value: headingFont, range: range) }
        } }
        var hl: NSRange?
        if let line = highlightLine, line >= 1 {
            var start = 0, n = 1
            while n < line, start < ns.length {
                let r = ns.lineRange(for: NSRange(location: start, length: 0))
                start = NSMaxRange(r)
                n += 1
            }
            if n == line, start <= ns.length {
                let r = ns.lineRange(for: NSRange(location: min(start, ns.length), length: 0))
                if !Look.akari { out.addAttribute(.backgroundColor, value: lineHighlight, range: r) }   // the text view draws it from edge to edge
                hl = r
            }
        }
        out.endEditing()
        if loaded.truncated, Look.akari {
            out.append(NSAttributedString(string: "\n\nOnly the first \(PreviewText.maxLines.formatted()) lines or 2 MB are shown here. Your editor has the rest.\n",
                                          attributes: [.font: noteFont, .foregroundColor: DT.ink3, .paragraphStyle: para]))
        } else if loaded.truncated {
            out.append(NSAttributedString(string: "\n\n— Showing the first \(PreviewText.maxLines.formatted()) lines / 2 MB. Open in the default app for the rest. —\n",
                                          attributes: [.font: noteFont, .foregroundColor: DT.muted, .paragraphStyle: para]))
        }
        return Result(text: out, highlightRange: hl, end: ns.length)
    }

    private static func isIdentStart(_ c: UInt16) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 64 || c == 35 || c == 36 || c > 127
    }
    private static func isIdent(_ c: UInt16) -> Bool {
        isIdentStart(c) || (c >= 48 && c <= 57)
    }
    private static func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }

    private static func at(_ u: [UInt16], _ i: Int, _ token: [UInt16]) -> Bool {
        guard i + token.count <= u.count else { return false }
        for k in 0..<token.count where u[i + k] != token[k] { return false }
        return true
    }

    private static func tokens(_ u: [UInt16], lang: SyntaxLang) -> [(NSRange, Role)] {
        if lang.markdown { return markdownTokens(u) }
        var out: [(NSRange, Role)] = []
        let n = u.count
        let lineTokens = lang.lineComments.map { Array($0.utf16) }
        let blocks = lang.blockComments.map { (Array($0.0.utf16), Array($0.1.utf16)) }
        var i = 0
        var afterLT = false   // markup: the identifier right after "<" or "</" is a tag name
        func emit(_ s: Int, _ e: Int, _ r: Role) { if e > s { out.append((NSRange(location: s, length: e - s), r)) } }

        scan: while i < n {
            let c = u[i]
            // Line comments ("#" only at a word boundary, so "a#b" and "$#" stay code).
            for t in lineTokens where at(u, i, t) {
                if t == [35], i > 0, !(u[i - 1] == 32 || u[i - 1] == 9 || u[i - 1] == 10) { continue }
                var e = i
                while e < n && u[e] != 10 { e += 1 }
                emit(i, e, .comment)
                i = e
                continue scan
            }
            for (open, close) in blocks where at(u, i, open) {
                var e = i + open.count
                while e < n && !at(u, e, close) { e += 1 }
                e = min(n, e + close.count)
                emit(i, e, .comment)
                i = e
                continue scan
            }
            if lang.quotes.contains(c) {
                // Triple-quoted strings.
                if lang.tripleQuotes, c == 34 || c == 39, at(u, i, [c, c, c]) {
                    var e = i + 3
                    while e < n && !at(u, e, [c, c, c]) { e += u[e] == 92 ? 2 : 1 }
                    e = min(n, e + 3)
                    emit(i, e, .string)
                    i = e
                    continue
                }
                // In markup, a quote outside a tag is just text.
                let multiline = lang.multilineQuotes.contains(c)
                var e = i + 1
                while e < n && u[e] != c && (multiline || u[e] != 10) { e += u[e] == 92 ? 2 : 1 }
                e = min(n, e + 1)
                emit(i, e, .string)
                i = e
                continue
            }
            if lang.markup && c == 60 {  // <
                afterLT = true
                i += 1
                if i < n && (u[i] == 47 || u[i] == 63 || u[i] == 33) { i += 1 }  // </ <? <!
                continue
            }
            if isDigit(c) && (i == 0 || !isIdent(u[i - 1])) && !lang.markup {
                var e = i + 1
                while e < n && (isIdent(u[e]) || u[e] == 46) && !(u[e] == 46 && e + 1 < n && u[e + 1] == 46) { e += 1 }
                emit(i, e, .number)
                i = e
                continue
            }
            if isIdentStart(c) {
                var e = i + 1
                while e < n && (isIdent(u[e]) || (lang.markup && (u[e] == 45 || u[e] == 58))) { e += 1 }
                if lang.markup {
                    if afterLT { emit(i, e, .tag) }
                    afterLT = false
                    i = e
                    continue
                }
                let word = String(utf16CodeUnits: Array(u[i..<e]), count: e - i)
                if lang.keywords.contains(word) {
                    emit(i, e, .keyword)
                } else if lang.types, u[i] >= 65 && u[i] <= 90 {
                    emit(i, e, .type)
                }
                i = e
                continue
            }
            if lang.markup && c != 32 { afterLT = false }
            i += 1
        }
        return out
    }

    /// Markdown source: headings, fenced and inline code, blockquotes, link targets.
    private static func markdownTokens(_ u: [UInt16]) -> [(NSRange, Role)] {
        var out: [(NSRange, Role)] = []
        let n = u.count
        var i = 0
        var inFence = false
        while i < n {
            var e = i
            while e < n && u[e] != 10 { e += 1 }
            var s = i
            while s < e && (u[s] == 32 || u[s] == 9) { s += 1 }
            let line = NSRange(location: i, length: e - i)
            if at(u, s, Array("```".utf16)) || at(u, s, Array("~~~".utf16)) {
                out.append((line, .string))
                inFence.toggle()
            } else if inFence {
                out.append((line, .string))
            } else if s < e && u[s] == 35 {
                out.append((line, .heading))
            } else if s < e && u[s] == 62 {
                out.append((line, .comment))
            } else {
                // Inline `code` and ](link) targets.
                var k = s
                while k < e {
                    if u[k] == 96 {
                        var j = k + 1
                        while j < e && u[j] != 96 { j += 1 }
                        if j < e { out.append((NSRange(location: k, length: j - k + 1), .string)); k = j + 1; continue }
                    } else if u[k] == 93, k + 1 < e, u[k + 1] == 40 {
                        var j = k + 2
                        while j < e && u[j] != 41 { j += 1 }
                        if j < e { out.append((NSRange(location: k + 1, length: j - k), .comment)); k = j + 1; continue }
                    }
                    k += 1
                }
                // List markers.
                if s + 1 < e, (u[s] == 45 || u[s] == 42 || u[s] == 43), u[s + 1] == 32 {
                    out.append((NSRange(location: s, length: 1), .tag))
                }
            }
            i = e + 1
        }
        return out
    }
}

// MARK: - Debug hooks (test instances only)

/// MOCHI_PREVIEW_DEBUG_DIR=<dir>: after each load writes <dir>/state.txt (what's shown, which views
/// exist, player rate), and after each Markdown render <dir>/markdown-<dark|light>.png from the web
/// view's own snapshot (WKWebView doesn't appear in cacheDisplay captures).
/// MOCHI_PREVIEW_APPEARANCE=light|dark forces the page's appearance. MOCHI_PREVIEW_WEB_GRACE=<s>
/// shortens the web view's release grace. MOCHI_PREVIEW_PLAY=1 starts media playing when opened.
@MainActor
enum PreviewDebug {
    private static let env = ProcessInfo.processInfo.environment
    static let dir: URL? = env["MOCHI_PREVIEW_DEBUG_DIR"].map { URL(fileURLWithPath: $0) }
    static let appearance: NSAppearance? = env["MOCHI_PREVIEW_APPEARANCE"].flatMap {
        $0 == "light" ? NSAppearance(named: .aqua) : $0 == "dark" ? NSAppearance(named: .darkAqua) : nil
    }
    static let webGrace: TimeInterval? = env["MOCHI_PREVIEW_WEB_GRACE"].flatMap(Double.init)
    private static var renders = 0

    static func write(_ page: PreviewPage) {
        guard let dir else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if env["MOCHI_PREVIEW_PLAY"] == "1", page.visibleForDebug, let p = page.playerForDebug, p.rate == 0 {
            p.play()
        }
        try? (page.debugState + "\n").write(to: dir.appendingPathComponent("state.txt"), atomically: true, encoding: .utf8)
        // The card as drawn (code view, empty state); Quick Look and AVKit draw out of process.
        let v = page.contentForDebug
        if v.bounds.width > 0, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("card.png"))
        }
    }

    static func markdownRendered(_ page: PreviewPage, _ view: MarkdownView) {
        guard let dir else { return }
        renders += 1
        write(page)
        let theme = DT.isDark(view.effectiveAppearance) ? "dark" : "light"
        view.scrollY { y in
            var state = (try? String(contentsOf: dir.appendingPathComponent("state.txt"), encoding: .utf8)) ?? ""
            state += "markdownRenders=\(renders) webScrollY=\(Int(y))\n"
            try? state.write(to: dir.appendingPathComponent("state.txt"), atomically: true, encoding: .utf8)
        }
        // Give WebKit a moment to paint the new content before snapshotting it (debug only).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { view.snapshot { image in
            guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { return }
            try? png.write(to: dir.appendingPathComponent("markdown-\(theme).png"))
        } }
    }
}

// MARK: - Pictures (PanelPreview)

#if !MOCHI_LEAN
extension PreviewPage: PanelPosable {
    /// `--open files | more | outline | source | check`, `--find words`.
    func pose(open: String?, find words: String?) {
        switch open {
        case "files":
            // the stand-in session has no file history to read them from
            posedTouched = context.cwd.map { r in ["queue.ts", "backoff.ts", "send.ts"].map { r + "/src/uploads/" + $0 } }
            chooseFrom(header.pickerButton ?? view)
        case "more": openMore()
        case "outline": toggleOutline()
        case "source": headerAction(.source)
        case "close": close()
        case "check": check()
        default: break
        }
        // Off screen WebKit doesn't keep its layers painted: its own picture of the page lies over them.
        for t in stride(from: 0.5, through: 3, by: 0.5) {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in MainActor.assumeIsolated { self?.markdown?.poseStill() } }
        }
        if let words { openFind(); findBar.setQuery(words); find(words, 0) }
    }

    /// `MOCHI_PREVIEW_WEB_GRACE=0.5 … --open check`: what the page does over time, on the stand-in project.
    private func check() {
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func say(_ name: String, _ ok: Bool) { print(ok ? "ok    \(name)" : "WRONG \(name)") }
        guard let root = context.cwd, let bar = header as? PreviewBar else { print("no session"); return }
        let doc = URL(fileURLWithPath: root + "/docs/release-2.4.md"), code = URL(fileURLWithPath: root + "/src/uploads/queue.ts")
        open(doc, line: nil); wait(2.5)
        say("Markdown is rendered", display == .markdown && MarkdownView.isAlive)
        open(code, line: 12); wait(1)
        say("TypeScript is text, at its line", display == .code && self.code?.text.contains("UploadQueue") == true && bar.choice.title == "src/uploads/queue.ts")
        try? "const changed = 1\n".write(to: code, atomically: true, encoding: .utf8); wait(2)
        say("a change on disk shows", self.code?.text == "const changed = 1\n")
        find("CHANGED", 0)
        say("find counts", findBar.resultText.isEmpty && self.code?.find("CHANGED", direction: 0).0 == 1)
        self.code?.clearFind()
        goBack(); wait(1.5)
        say("back", display == .markdown && !forwardStack.isEmpty)
        headerAction(.source); wait(1)
        say("source", display == .code && self.code?.text.hasPrefix("# Quieter") == true)
        headerAction(.rendered); wait(1.5)
        var heads = 0
        markdown?.outline { heads = $0.count }
        var scripts = "", look = ""
        markdown?.evaluate("document.querySelectorAll('script').length + ''") { scripts = $0 }
        markdown?.evaluate("document.documentElement.dataset.look + document.querySelectorAll('.call, mark').length") { look = $0 }
        wait(0.5)
        say("rendered again, with its outline", display == .markdown && heads == 5)
        say("notes and marked words", look == "akari2")
        say("no script but the page's own", scripts == "4")
        setVisible(false); wait(2)
        say("hidden: the web view is gone", !MarkdownView.isAlive && watch == nil)
        setVisible(true); wait(2.5)
        say("shown again", MarkdownView.isAlive && display == .markdown)
        open(URL(fileURLWithPath: root + "/docs/none.md"), line: nil); wait(0.6)
        say("a file that is gone", display == .empty && emptyView?.isHidden == false)
        openFind()
        say("no find where there is nothing to find", findBar.isHidden)
    }
}
#endif
