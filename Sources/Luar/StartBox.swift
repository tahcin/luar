import AppKit

// The prompt box where a session begins: on Home and on a project's page (package 8; app.js `promptBox`, `submitPrompt`).
// MPromptBox is the paper; this knows where a session would start, on whose account and on which branch, turns a pasted
// GitHub issue link into the issue's line, takes pictures, and starts the session.
//
// Return sends. ⌘↩ starts a session with whatever is there, nothing included. What was written stays with its place
// (Home, each project) until it is sent, whatever else you open in between.

@MainActor final class StartBox: NSView, PanelFits {
    let box: MPromptBox
    private let note = PageSentence(font: DT.font(.footnote), line: DT.line(DT.TextStyle.footnote.size))
    private let world: PageWorld
    /// Home chooses the project here; on a project's page it is the page's own.
    private let choosesProject: Bool
    private(set) var project: String?
    /// Its height changed.
    var onHeight: (() -> Void)?
    /// Another project was chosen here.
    var onProject: ((String) -> Void)?
    /// The first run: asked when the message goes off, and what it gives back is called with the new session's lantern in
    /// the sidebar.
    var onStart: (() -> ((LanternView?) -> Void)?)?
    /// Why nothing can be sent yet, when the page says so itself.
    var held: String? { didSet { if held != oldValue { say() } } }

    /// What was written and chosen, kept while the page is away.
    private struct Draft {
        var words = "", pictures: [URL] = []
        var issue: IssueHold.Kept?
        var account: String?
    }
    private static var drafts: [String: Draft] = [:]
    private var draft = Draft()
    private var branch = ""
    private var naming: MTextField?
    private let issue: IssueHold
    private var began = false

    init(world: PageWorld, choosesProject: Bool) {
        self.world = world
        self.choosesProject = choosesProject
        box = MPromptBox()
        issue = IssueHold(box)
        super.init(frame: .zero)
        box.text.placeholderInk = DT.ink2
        box.takesPictures = true
        box.send.accessibilityText = "Start session"
        box.send.toolTip = "Start session (↩)"
        addSubview(box)
        addSubview(note)
        note.isHidden = true
        note.onLink = { [weak self] id, from in if id == "accounts" { self?.world.sheet("accounts", from: from) } }
        box.onChange = { [weak self] s in self?.typed(s) }
        box.onSend = { [weak self] _ in self?.start() }
        box.onCommandReturn = { [weak self] in self?.start(evenEmpty: true); return true }
        issue.onChange = { [weak self] new in self?.issueMoved(new) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    @discardableResult func focus() -> Bool { window?.makeFirstResponder(box.text) ?? false }

    /// Asked for while it is there already. The caret goes in, and a ring in ink stands around the paper for a moment: here.
    func answer() {
        if isUntouched { hold.letGo(); refresh() }
        focus()
        MHere.show(around: box.frame, in: self)
    }

    // MARK: Where

    /// The place it belongs to now; what was written for it before comes back.
    func show(_ project: String?) {
        if project != self.project || !began {
            if began { put(away: self.project) }
            began = true
            self.project = project
            let d = Self.drafts[key(project)] ?? Draft()
            // on Home the words stay when the project changes: they were written before it was chosen
            if choosesProject, !draft.words.isEmpty || issue.ref != nil || !box.pictures.isEmpty { draft.account = nil } else {
                draft = d
                // The words first: the issue's line tells what is in the box, and that was still the other project's.
                if box.words != d.words { box.words = d.words }
                draft = d
                issue.put(d.issue)
            }
            branch = ""
            elsewhere = nil
            endNaming()
            if box.words != draft.words { box.words = draft.words }
            if box.pictures != draft.pictures { box.pictures = draft.pictures }
            box.isBusy = starting.contains(key(project))
        }
        if isUntouched { hold.letGo() }
        refresh()
    }
    private func key(_ p: String?) -> String { choosesProject ? "home" : p ?? "" }
    private func put(away p: String?) {
        draft.pictures = box.pictures
        draft.issue = issue.kept
        Self.drafts[key(p)] = draft.words.isEmpty && draft.issue == nil && draft.pictures.isEmpty && draft.account == nil ? nil : draft
    }

    private static func treeKey(_ p: String) -> String { ProjectHomePage.worktreeKey(ProjectHomePage.standard(p)) }
    var inWorktree: Bool { project.map { UserDefaults.standard.bool(forKey: Self.treeKey($0)) && world.canWorktree($0) } ?? false }

    /// The account it belongs on, and the one it starts on: another when the first can't.
    private var own: PageAccount? {
        let all = world.accounts
        if let mine = draft.account.flatMap({ id in all.first { $0.id == id } }) { return mine }
        return hold.account(all, at: project) { project.flatMap(world.account) ?? all.first { $0.id == StartAccount.pick(all.map(\.candidate)) } ?? all.first }
    }
    /// The rule's account stays while somebody is here.
    private var hold = StartHold()
    /// Nothing is written or chosen in it.
    private var isUntouched: Bool { draft.account == nil && box.words.isEmpty && box.pictures.isEmpty && issue.ref == nil }
    private var chosen: PageAccount? { OnbHome.current?.hasNobody == true ? nil : world.usable(own) }

    // MARK: What it says

    /// Names, rings and branches as they are now. Nothing is rebuilt while it says the same.
    func refresh() {
        if !NSApp.isActive, isUntouched { hold.letGo() }
        let p = project.map(world.project), a = chosen, tree = inWorktree, trunk = project.flatMap(world.branch), note = project.flatMap(world.branchNote)
        let said = [p?.path, p?.name, p?.drawing, a?.id, a?.name, a?.crest, a.map { "\(Int($0.used * 100))\($0.standing)" }, tree ? "tree" : "", trunk, project.map(world.canWorktree) == true ? "repo" : "", branch, note, naming == nil ? "" : "naming", "\(DT.Size.control)"]
        // A name being written stands among them: made anew, it would lose the keyboard and half the name.
        if said != shown, naming?.window == nil {
            shown = said
            var c: [NSView] = []
            if choosesProject {
                c.append(pick(p?.name ?? (OnbHome.current == nil ? "Choose a project" : "Choose a folder"), MProjectMark(p?.drawing ?? "p-folder", size: .line), "Project") { [weak self] v in self?.pickProject(v) })
            }
            if let a { c.append(pick(a.name, a.ring(), "Account") { [weak self] v in self?.pickAccount(v) }) }
            if let naming { c.append(naming) } else if project != nil, choosesProject ? tree : trunk != nil || tree {
                let b = pick(tree ? (branch.isEmpty ? "New worktree" : branch) : "On " + LauncherFormat.clipMiddle(trunk ?? "main", 28), ArtIcon(tree ? "worktree" : "branch", size: 16, tint: DT.ink2), "Where it works") { [weak self] v in self?.pickTree(v) }
                b.toolTip = tree ? "Its own copy of the project, on a branch of its own" : note
                c.append(b)
            }
            box.choices = c
        }
        say()
    }
    private var shown: [String?] = []
    #if DEBUG
    /// As when an account's use has changed: its choices are made anew.
    func anewForChecks() { shown = []; refresh() }
    #endif

    private var picks: [String: MButton] = [:]
    private func pick(_ title: String, _ lead: NSView, _ what: String, _ open: @escaping (NSView) -> Void) -> MButton {
        // the same button with other words: made anew, a press on it or its open menu would have been for one that is gone
        let words = LauncherFormat.clipMiddle(title, 32), b = picks[what] ?? MButton(words, style: .pick)
        picks[what] = b
        if b.title != words { b.title = words }
        b.lead = lead
        b.toolTip = nil
        b.trailingSymbol = "chevron-down"
        b.accessibilityRoleValue = .popUpButton
        b.accessibilityText = "\(what): \(title)"
        b.onClick = { [weak b] in if let b { open(b) } }
        return b
    }

    /// The one quiet line under the box, when something about starting here needs saying.
    private func say() {
        var out: [PageSentence.Piece] = []
        var refuses: String?
        if let held { refuses = held }
        else if world.accounts.isEmpty {
            out = [.text("There is no Claude account here yet. "), .link("Add one", "accounts"), .text(".")]
            refuses = "Add a Claude account first"
        } else if project == nil { refuses = "Choose a project first" }
        else if missing { refuses = "The folder is not where it was" }
        else if let own, let why = own.why {
            if let to = chosen, to.id != own.id { out = [.text("\(own.name) is \(Self.inside(why)), so this starts on \(to.name).")] }
            else if own.standing == .loggedOut { out = [.text("\(own.name) is logged out, so Claude asks you to log in first.")] }
            else { out = [.text("\(own.name) is \(Self.inside(why)).")] }
        }
        if let t = issue.trouble { out = [.text(t)] } else if let e = elsewhere, out.isEmpty { out = [.text(e)] }
        note.pieces = out
        box.refuses = refuses
        let hide = out.isEmpty
        if note.isHidden != hide { note.isHidden = hide }
        let h = height(within: bounds.width)
        if h != told { told = h; onHeight?() }
    }
    private var told: CGFloat = 0
    /// The page says that its folder is gone.
    var missing = false { didSet { if missing != oldValue { say() } } }
    /// "Out of usage until 9:00 pm" inside a sentence.
    private static func inside(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }

    // MARK: Choosing

    private func item(_ title: String, _ detail: String? = nil, lead: NSView? = nil, on: Bool = false, why: String? = nil, tip: String? = nil, _ run: @escaping () -> Void) -> MMenu.Item {
        let m = MMenuRow(title, checked: on, enabled: why == nil, action: run)
        if let lead { m.leading = .view(lead) }
        if let detail { m.detail = detail }
        if let why = why ?? tip { m.toolTip = why }
        return .row(m)
    }

    private func pickProject(_ from: NSView) {
        // the ones you are likely to mean; ⌘K finds any
        var rows = world.projects.prefix(12).map { p in
            item(LauncherFormat.clipMiddle(p.name, 36), lead: MProjectMark(p.drawing, size: .line), on: p.path == project) { [weak self] in self?.choose(p.path) }
        }
        rows += (rows.isEmpty ? [] : [.separator]) + [item("New project…", Commands.key(.newProject), lead: MMenuRow.picture("plus")) { Commands.run(.newProject, on: .init(from: from)) },
                 item("Another folder…", lead: MMenuRow.picture("folder")) { [weak self] in self?.anotherFolder() }]
        MMenu(Array(rows)).present(from: from)
    }
    func choose(_ path: String) {
        byHand = true
        world.usual = path
        show(path)
        onProject?(path)
        focus()
    }
    private var byHand = false
    private func anotherFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.prompt = "Choose"
        panel.message = "Which folder should Claude work in?"
        panel.beginSheetModal(for: window) { [weak self] r in MainActor.assumeIsolated { if r == .OK, let u = panel.url { self?.choose(ProjectHome.project(forCwd: u.path)) } } }
    }

    private func pickAccount(_ from: NSView) {
        let now = chosen?.id
        var rows = world.accounts.map { a in
            item(a.name, a.why ?? a.words.map(Self.brief), lead: a.ring(), on: a.id == now, why: a.why, tip: a.limits) { [weak self] in
                self?.draft.account = a.id
                if let self, let p = self.project { self.world.picked(a, for: p) }
                self?.refresh()
                self?.focus()
            }
        }
        rows += [.separator, item("Accounts…", lead: MMenuRow.picture("people")) { [weak self] in self?.world.sheet("accounts", from: from) }]
        MMenu(rows).present(from: from)
    }
    /// "Lasts until its reset at 4:40 pm" is "Lasts until 4:40 pm" beside a name.
    static func brief(_ s: String) -> String {
        s.replacingOccurrences(of: "until its reset at ", with: "until ").replacingOccurrences(of: "until its reset on ", with: "until ").replacingOccurrences(of: "until its reset ", with: "until ").replacingOccurrences(of: " minutes before its reset", with: "m early").replacingOccurrences(of: " minute before its reset", with: "m early")
    }

    private func pickTree(_ from: NSView) {
        guard let project else { return }
        let tree = inWorktree, can = world.canWorktree(project)
        var rows = [item("On " + LauncherFormat.clipMiddle(world.branch(of: project) ?? "main", 28), "In its folder", lead: MMenuRow.picture("branch"), on: !tree) { [weak self] in self?.setTree(false) },
                    item("New worktree", "Its own copy", lead: MMenuRow.picture("worktree", enabled: can), on: tree && branch.isEmpty, why: can ? nil : "This folder isn't a git repository") { [weak self] in self?.branch = ""; self?.setTree(true) }]
        if can { rows += [.separator, item(branch.isEmpty ? "Name its branch…" : "Rename its branch…", lead: MMenuRow.picture("pencil")) { [weak self] in self?.nameBranch() }] }
        MMenu(rows).present(from: from)
    }
    func setTree(_ on: Bool) {
        guard let project else { return }
        UserDefaults.standard.set(on, forKey: Self.treeKey(project))
        refresh()
        focus()
    }
    /// The branch's name is written where the choice stood.
    private func nameBranch() {
        guard let project else { return }
        UserDefaults.standard.set(true, forKey: Self.treeKey(project))
        let f = BranchField(placeholder: "Name of the branch", text: branch)
        f.onSubmit = { [weak self] s in self?.branch = s.trimmingCharacters(in: .whitespaces); self?.endNaming(); self?.refresh(); self?.focus() }
        f.onCancel = { [weak self] in self?.endNaming(); self?.refresh(); self?.focus(); return true }
        f.onEnd = { [weak self, weak f] in
            guard let self, let f, self.naming === f else { return }
            self.branch = f.stringValue.trimmingCharacters(in: .whitespaces)
            self.endNaming(); self.refresh()
        }
        naming = f
        refresh()
        f.focus()
    }
    private func endNaming() { naming = nil }

    private final class BranchField: MTextField {
        var onEnd: (() -> Void)?
        private var began = false
        override var intrinsicContentSize: NSSize { NSSize(width: 220, height: DT.Size.control) }
        override func focusChanged() { if isFocused { began = true } else if began { began = false; DispatchQueue.main.async { [weak self] in self?.onEnd?() } } }
    }

    // MARK: Writing

    /// Words from a suggestion, after what is there.
    func add(_ words: String) {
        focus()
        let t = box.text, all = NSRange(location: 0, length: t.string.utf16.count)
        // Another suggestion takes the place of the last one, as long as nobody has changed its words; ⌘Z brings it back.
        let instead = t.string == suggested || t.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        t.insertText((instead ? "" : "\n") + words, replacementRange: instead ? all : NSRange(location: all.length, length: 0))
        suggested = instead ? words : nil
        t.scrollRangeToVisible(NSRange(location: t.string.utf16.count, length: 0))
    }

    /// The words of the last suggestion, while they are all there is.
    private var suggested: String?

    /// The first run's own message goes again, for what the person had written before.
    func replace(_ words: String) {
        box.words = words
        draft.words = words
        put(away: project)
    }

    private func typed(_ s: String) {
        if issue.take(s) { return }
        draft.words = s
        let h = height(within: bounds.width)
        if h != told { told = h; onHeight?() }
    }

    private func issueMoved(_ new: Bool) {
        draft.words = box.words
        refresh()
        guard new, let ref = issue.ref else { return }
        elsewhere = nil
        // whose issue it is: Home goes to that project by itself, a project's page says so when it is another's
        let here = project, known = choosesProject ? world.projects.map(\.path) : [here].compactMap { $0 }
        IssueStart.folders(for: ref.slug, among: known) { [weak self] found in
            guard let self, self.issue.ref == ref, self.project == here else { return }
            if let here, found.contains(here) { return }
            if self.choosesProject, !self.byHand, let to = found.first { self.show(to); self.onProject?(to); return }
            self.elsewhere = "The issue is in \(ref.owner)/\(ref.repo), which isn’t this project’s repository."
            self.say()
        }
    }
    private var elsewhere: String?

    // MARK: Starting

    /// The places whose session is just being made (a new worktree takes a while).
    private var starting = Set<String>()

    private func start(evenEmpty: Bool = false) {
        guard let project, let a = chosen, !box.isBusy, box.refuses == nil else { NSSound.beep(); return }
        endNaming()
        var s = PageStart(project: project, account: a.account)
        s.words = box.words.trimmingCharacters(in: .whitespacesAndNewlines)
        s.pictures = box.pictures
        s.issue = issue.ref.map { ($0, issue.fetched) }
        s.worktree = inWorktree
        s.branch = branch.isEmpty ? nil : branch
        guard evenEmpty || !s.isEmpty else { return }
        let from = key(project)
        starting.insert(from)
        box.isBusy = true
        if choosesProject { world.usual = project }
        let flight = PromptFlight(from: box, words: s.issue.map { i in "#\(i.ref.number) " + (i.fetched?.title ?? "") } ?? s.words), begun = onStart?()
        world.start(s) { [weak self] why in
            guard let self else { return }
            self.starting.remove(from)
            // The box may show another project by now, with words of its own.
            let here = self.key(self.project) == from
            if here { self.box.isBusy = false }
            if let why { Toasts.failed("The session didn’t start", why, in: self.window); return }
            Self.drafts[from] = nil
            guard here else { flight?.go(lantern: begun == nil); if let begun { Self.whenItsRowIsThere(begun) }; return }
            self.draft = Draft()
            self.hold.letGo()
            self.branch = ""; self.elsewhere = nil; self.byHand = false
            self.issue.put(nil); self.box.pictures = []; self.box.words = ""
            flight?.go(lantern: begun == nil)
            if let begun { Self.whenItsRowIsThere(begun) }
        }
    }
    /// The new session has its row in the sidebar a moment after it was started.
    private static func whenItsRowIsThere(_ then: @escaping (LanternView?) -> Void, tries: Int = 20) {
        let lantern = MainWindowController.existing.flatMap { wc in wc.tabs.selectedID.flatMap { wc.akari?.sidebar.lantern(of: $0) } }
        guard lantern == nil, tries > 0 else { then(lantern); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { whenItsRowIsThere(then, tries: tries - 1) } }
    }

    // MARK: Layout

    func height(within width: CGFloat) -> CGFloat {
        box.intrinsicContentSize.height + (note.pieces.isEmpty ? 0 : DT.Space.s8 + note.height(within: width - PageMeasure.words * 2))
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
    override func layout() {
        super.layout()
        // the words' height follows the width they have
        if box.frame.width != bounds.width { box.frame.size.width = bounds.width; box.layoutSubtreeIfNeeded(); let h = height(within: bounds.width); if h != told { told = h; DispatchQueue.main.async { [weak self] in self?.onHeight?() } } }
        let h = box.intrinsicContentSize.height
        box.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
        note.frame = NSRect(x: PageMeasure.words, y: h + DT.Space.s8, width: bounds.width - PageMeasure.words * 2, height: note.height(within: bounds.width - PageMeasure.words * 2))
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { put(away: project) } }

    #if DEBUG
    func sendForFilm() { start() }
    #endif
    /// For checks: as if nothing had ever been written.
    static func forget() { drafts = [:] }
}

// MARK: - A pasted issue

/// A GitHub issue link pasted into a prompt box: taken out of the words, read with `gh`, and shown as the issue's line
/// (Home, a project's page and New project).
@MainActor final class IssueHold {
    struct Kept { var ref: IssueRef; var fetched: GitHubIssue?; var trouble: String? }
    private(set) var kept: Kept?
    var ref: IssueRef? { kept?.ref }
    var fetched: GitHubIssue? { kept?.fetched }
    /// Why it couldn't be read. The session gets the link then.
    var trouble: String? { kept?.trouble }
    /// `true`: another issue than before.
    var onChange: ((Bool) -> Void)?
    private let box: MPromptBox
    private var length = 0

    init(_ box: MPromptBox) {
        self.box = box
        box.onLeaveIssueOut = { [weak self] in
            self?.kept = nil
            self?.onChange?(true)
            self?.box.window?.makeFirstResponder(self?.box.text)
        }
    }

    func put(_ k: Kept?) {
        kept = k
        show()
        if let k, k.fetched == nil, k.trouble == nil { fetch(k.ref) }
    }

    /// The words as they are now. true: there was a link in them; they come again without it.
    func take(_ s: String) -> Bool {
        let grew = s.utf16.count - length
        length = s.utf16.count
        // only a link that was pasted whole, or that something follows: while one is typed its number isn't finished
        guard kept == nil, s.contains("github.com/"), let hit = Self.find(in: s, whole: grew > 8) else { return false }
        kept = Kept(ref: hit.ref)
        length = hit.rest.utf16.count
        box.words = hit.rest
        show()
        fetch(hit.ref)
        onChange?(true)
        return true
    }

    static func find(in text: String, whole: Bool) -> (ref: IssueRef, rest: String)? {
        let ns = text as NSString
        guard let re = try? NSRegularExpression(pattern: #"(?:https?://)?(?:www\.)?github\.com/[\w.-]+/[\w.-]+/issues/\d+[^\s]*"#, options: .caseInsensitive),
              let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), whole || m.range.upperBound < ns.length,
              let ref = IssueStart.parse(ns.substring(with: m.range)) else { return nil }
        let rest = ns.replacingCharacters(in: m.range, with: "").replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return (ref, rest)
    }

    private func show() {
        guard let k = kept else { if box.issue != nil { box.issue = nil }; return }
        box.issue = (k.ref.number, k.fetched?.title ?? (k.trouble == nil ? "Reading it from GitHub" : "\(k.ref.owner)/\(k.ref.repo)"))
    }
    private func fetch(_ ref: IssueRef) {
        IssueStart.fetch(ref) { [weak self] r in
            guard let self, self.kept?.ref == ref else { return }
            switch r {
            case .loading: return
            case .loaded(let i): self.kept?.fetched = i
            case .failed(let why): self.kept?.trouble = (why.hasSuffix(".") ? why : why + ".") + " Claude gets the link instead."
            }
            self.show()
            self.onChange?(false)
        }
    }
}

// MARK: - The words travel

/// HANDOVER, "Home prompt sent": the words you wrote go from the box to where the terminal begins, and the lantern of the
/// send button to the session's header, in 320 ms. A picture of them, over the window, that lets every click through.
@MainActor final class PromptFlight {
    private let root: NSView, window: NSWindow
    private let from: NSRect, send: NSRect, words: String

    init?(from box: MPromptBox, words: String) {
        guard let w = box.window, let root = w.contentView, MMotion.canAnimate(box) else { return nil }
        window = w; self.root = root; self.words = words
        from = box.text.convert(box.text.visibleRect, to: root)
        send = box.send.convert(box.send.bounds, to: root)
    }

    private final class Sky: NSView, MStacked {
        var level: OverlayLevel { .toasts }
        override var isFlipped: Bool { true }
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
    }

    /// Once the session stands on the sheet. Nothing when it doesn't (macOS asked about the folder first).
    /// `lantern` false: another one is on its way already (the first message).
    func go(lantern: Bool = true) {
        DispatchQueue.main.async { [self] in
            guard let wc = MainWindowController.existing, wc.window === window, let id = wc.tabs.selectedID, let pane = wc.stage.paneFrames()[id] else { return }
            let sheet = root.convert(pane, from: nil), up = root.isFlipped
            let sky = Sky(frame: root.bounds)
            sky.wantsLayer = true
            root.stack(sky)
            func spot(_ x: CGFloat, _ below: CGFloat) -> NSPoint { NSPoint(x: sheet.minX + x, y: up ? sheet.minY + below : sheet.maxY - below) }
            @MainActor func fly(_ v: NSView, at r: NSRect, to p: NSPoint, scale: CGFloat) {
                v.frame = sky.convert(r, from: root)
                sky.addSubview(v)
                v.wantsLayer = true
                guard let l = v.layer else { return }
                let end = sky.convert(p, from: root), dx = end.x - v.frame.minX, dy = end.y - v.frame.minY
                // from its own corner, whatever the anchor
                var t = CATransform3DMakeTranslation(dx - v.frame.width * (1 - scale) * l.anchorPoint.x, dy - v.frame.height * (1 - scale) * (l.isGeometryFlipped || v.isFlipped ? l.anchorPoint.y : 1 - l.anchorPoint.y), 0)
                t = CATransform3DScale(t, scale, scale, 1)
                MMotion.run(l, "transform", from: CATransform3DIdentity, to: t, duration: DT.Motion.make)
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [1, 1, 0]; fade.keyTimes = [0, 0.9, 1]; fade.duration = DT.Motion.make
                l.opacity = 0
                l.add(fade, forKey: "flight.fade")
            }
            if !words.isEmpty {
                let w = MWords(words, font: DT.lead(), color: DT.ink, maxWidth: from.width, line: 22)
                w.maxLines = 6
                fly(w, at: from, to: spot(PaneMeasure.side + DT.Space.s16, PaneMeasure.head + DT.Space.s8), scale: 0.84)
            }
            let z = DT.Size.lantern
            if lantern { fly(LanternView(.working, size: z), at: NSRect(x: send.midX - z / 2, y: send.midY - z / 2, width: z, height: z), to: spot(PaneMeasure.side, DT.Space.s16 + 1), scale: 1.6) }
            DispatchQueue.main.asyncAfter(deadline: .now() + DT.Motion.make + 0.05) { sky.removeFromSuperview() }
        }
    }
}
