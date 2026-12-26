import AppKit

// New project in the new look (package 8; sheets.js `defs.newproject`): a sheet that is the beginning of the page the
// project will have. Its lantern hangs from the sheet's top edge with a drawing nobody uses yet, in grey ink until the
// project has a name; the name is written under it, large; then the prompt box with where it goes, its repository and
// the account. What it does is today's (`NewProject`): one folder, made in a place that exists, never a change to a
// folder that is already there. What was written is kept until the project is made or the sheet cancelled.
// Whoever has written what they want can start: a name is proposed from it (`ProjectName`), and what is written for a name
// goes over it. Without a task the project is made and its page opens; no session starts that nobody asked for.

@MainActor final class NewProjectPage: NSView {
    static let width: CGFloat = 640
    private static let pad: CGFloat = 40, foot: CGFloat = 80, lampSize: CGFloat = 148

    private enum Repo: String { case new, clone, none
        var words: String { self == .new ? "New repository" : self == .clone ? "Copy one from GitHub" : "No Git" }
    }
    private struct Starter { let name: String, project: String, icon: String, text: String }
    private static let starters = [
        Starter(name: "A small web app", project: "Small web app", icon: "p-cloud", text: "Set up a small web app with one page, a place to save things, and tests. Keep it simple and explain how to start it."),
        Starter(name: "A Mac app", project: "Mac app", icon: "p-house", text: "Set up a small Mac app in SwiftUI with one window and a menu bar item. Make sure it builds before you stop."),
        Starter(name: "A command line script", project: "Command line script", icon: "p-code", text: "Write a command line script in Python that takes a file and prints a short summary. Add a help text and two examples."),
    ]
    /// In the order they are offered; a new project never looks like an old one.
    private static let order = ["boat", "tree", "cup", "bike", "spark", "mail", "receipt", "flame", "folder", "house", "rocket", "leaf", "book", "flask", "mic", "camera", "cart", "game", "map", "code", "heart", "star", "paint", "music", "bug", "cloud", "lock", "chat", "tools", "film"].map { "p-" + $0 }

    private struct Draft {
        var name = "", drawing = "", picked = false, location = "", repo: Repo?, address = "", account: String?, words = "", pictures: [URL] = [], starter: Int?
    }
    private static var draft: Draft?
    #if DEBUG
    static func forget() { draft = nil }
    #endif
    private var d: Draft
    private let fresh: String

    private let world: PageWorld
    private(set) var locations: [String]
    private(set) var target = NewProject.Target.empty
    private(set) var busy = false
    private var failure: String?
    /// Create was pressed with nothing to go by.
    private var asked = false
    /// The name it gets when none is written: from the task, free where the folder goes.
    private(set) var proposal = ""
    private var proposing: DispatchWorkItem?
    /// The location is inside a repository: another one in it is rarely wanted.
    private var nested = false
    /// It is made: Claude starts there when there is something to do, otherwise its page opens. The host closes the sheet.
    var onStart: ((PageStart, _ folder: String, _ drawing: String, _ pinned: Bool, _ note: String?) -> Void)?
    /// It is there already and nothing was written: go to its page.
    var onOpen: ((_ folder: String) -> Void)?
    var onCancel: (() -> Void)?

    private let scroll = NSScrollView(), body = Body()
    private let lamp: ProjectLantern, hook = Lamp()
    let name = MWritingView.make(font: DT.display(), line: 40)
    let line = PageSentence(font: DT.font(.body), color: DT.ink3, align: .center, line: 18)
    let box = MPromptBox(placeholder: "What should Claude do first?")
    private let issue: IssueHold
    private var ideas: [PageRow] = []
    private let close = MSheet.closeButton()
    private lazy var cancel = MButton("Cancel", style: .ghost) { [weak self] in self?.leave() }
    private(set) lazy var create = MButton("Create project", style: .primary, shortcut: "⌘↩") { [weak self] in self?.submit() }
    private var address: MTextField?

    private final class Body: NSView { override var isFlipped: Bool { true }; override var clipsToBounds: Bool { get { false } set {} } }
    /// The lantern as a button: it leans a little when pointed at, and opens the drawings.
    private final class Lamp: MInteractiveView {
        override var focusRadius: CGFloat? { DT.Radius.sheet }
        override func stateWash() -> DT.Wash? { nil }
        override func draw(_ dirtyRect: NSRect) { if showsFocus { MDraw.focusRing(bounds.insetBy(dx: 2, dy: 2), radius: DT.Radius.sheet) } }
        weak var lamp: NSView?
        override func hoverChanged() {
            super.hoverChanged()
            guard let l = lamp?.layer?.sublayers?.last, MMotion.canAnimate(self) else { return }
            let to: CGFloat = isHovered ? 2.5 * .pi / 180 : 0
            MMotion.run(l, "transform.rotation.z", from: isHovered ? 0 : 2.5 * .pi / 180, to: to, duration: DT.Motion.slide)
        }
    }

    init(world: PageWorld, name typed: String = "", account: Account? = nil, locations given: [String]? = nil) {
        self.world = world
        let last = UserDefaults.standard.string(forKey: NewProject.Key.location), used = Set(world.projects.map(\.drawing))
        locations = given ?? NewProject.locations(projects: world.projects.map(\.path), last: last)
        fresh = Self.order.first { !used.contains($0) } ?? ProjectFaces.shared.suggestion(for: typed)
        d = typed.isEmpty ? Self.draft ?? Draft() : Draft(name: typed)
        if d.location.isEmpty { d.location = locations[0] }
        if d.drawing.isEmpty { d.drawing = fresh }
        if let account { d.account = account.id }
        if !locations.contains(d.location) { locations.insert(d.location, at: 0) }
        lamp = ProjectLantern(d.drawing, name: "Its drawing", size: Self.lampSize)
        issue = IssueHold(box)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 570))
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.documentView = body
        scroll.automaticallyAdjustsContentInsets = false
        MScroll.install(scroll, endInset: DT.Space.s16, reserve: false)
        addSubview(scroll)
        for v in [lamp, hook, name, line, box] as [NSView] { body.addSubview(v) }
        for v in [cancel, create, close] as [NSView] { addSubview(v) }
        lamp.setAccessibilityElement(false)
        hook.lamp = lamp
        hook.accessibilityText = "Change its drawing"
        hook.toolTip = "Change its drawing"
        hook.opensMenu = true
        hook.onClick = { [weak self] in
            guard let self else { return }
            DrawingPicker.present(self.d.drawing, from: self.hook) { n in self.d.picked = true; self.d.drawing = n; self.sync() }
        }
        name.setAccessibilityLabel("Project name")
        name.words = d.name
        name.onChange = { [weak self] s in self?.renamed(s) }
        name.onReturn = { [weak self] in self?.window?.makeFirstResponder(self?.box.text); return true }
        name.onCancel = { [weak self] in self?.escape(); return true }
        create.plainKeys = true
        create.onRefused = { [weak self] in self?.submit() }
        box.showsSend = false
        box.least = 66
        box.takesPictures = true
        box.words = d.words
        box.pictures = d.pictures
        box.text.onCancel = { [weak self] in self?.escape(); return true }
        box.onChange = { [weak self] s in self?.wrote(s) }
        issue.onChange = { [weak self] _ in self?.proposeNow() }
        ideas = Self.starters.enumerated().map { i, s in
            let r = PageRow(s.name, lead: ArtIcon(s.icon, size: 20, tint: DT.ink3)) { [weak self] in self?.begin(with: i) }
            r.onPage = false
            r.isQuiet = true
            r.setAccessibilityHelp("Puts a first message in the box")
            body.addSubview(r)
            return r
        }
        NotificationCenter.default.addObserver(self, selector: #selector(accountsChanged), name: AccountLogin.didChange, object: nil)
        propose()
        setLocation(d.location)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    /// The caret in the name: before its first letter while there is none, after the last otherwise.
    func focus() {
        window?.makeFirstResponder(name)
        name.setSelectedRange(NSRange(location: name.string.utf16.count, length: 0))
    }
    @objc private func accountsChanged() { sync() }

    // MARK: What is chosen

    /// A repository each time, except inside another one. "No Git" is said for one project, and not kept for the next.
    private var wantsGit: Repo { d.repo ?? (nested ? .none : .new) }
    private var keeps: Bool { UserDefaults.standard.object(forKey: NewProject.Key.pin) as? Bool ?? true }
    private var chosen: PageAccount? { d.account == nil ? world.usable(own) : own }
    /// The one it belongs on, which may not be able to start anything now.
    private var own: PageAccount? {
        let all = world.accounts
        if let id = d.account { return all.first { $0.id == id } ?? all.first }
        return hold.account(all, at: nil) {
            let list = all.map(\.candidate), id = StartAccount.belongs(list) ?? StartAccount.pick(list)
            return all.first { $0.id == id }
        }
    }
    private var hold = StartHold()

    private func renamed(_ s: String) {
        if s.contains("\n") { name.words = s.replacingOccurrences(of: "\n", with: " ") }
        d.name = name.words
        failure = nil
        asked = false
        propose()
        sync()
    }
    /// The drawing its name brings to mind, until one was picked.
    private func dress() {
        guard !d.picked else { return }
        d.drawing = Faces.hinted(by: written.isEmpty ? proposal : written).first ?? d.starter.map { Self.starters[$0].icon } ?? fresh
    }
    private func wrote(_ s: String) {
        if issue.take(s) { return }
        d.words = s
        if let i = d.starter, s != Self.starters[i].text { d.starter = nil; for r in ideas { r.isSelected = false } }
        asked = false
        // While somebody writes, the name waits for a pause: it doesn't change with every letter.
        proposing?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.proposeNow() } }
        proposing = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
        sync()
    }

    // MARK: Its name

    private var written: String { d.name.trimmingCharacters(in: .whitespaces) }
    private func proposeNow() {
        guard !busy else { return }
        propose()
        sync()
    }
    private func propose() {
        proposing?.cancel(); proposing = nil
        var n = ""
        if written.isEmpty, wantsGit != .clone, hasTask {
            let room = inner - 2, fits: (String) -> Bool = { MType.line($0, DT.display()).width <= room }
            let idea = d.starter.map { Self.starters[$0] }, words = box.words.trimmingCharacters(in: .whitespacesAndNewlines)
            let from = idea.flatMap { $0.text == words ? $0.project : nil } ?? ProjectName.from(box.words, fits: fits) ?? issue.ref?.repo ?? "New project"
            n = NewProject.problem(NewProject.folderName(from)) == nil && fits(from) ? from : "New project"
            if taken(n) { n = free(beside: n) }
        }
        proposal = n
        dress()
    }
    private func taken(_ n: String) -> Bool { FileManager.default.fileExists(atPath: (d.location as NSString).appendingPathComponent(NewProject.folderName(n))) }
    private func begin(with i: Int) {
        let was = d.starter.map { Self.starters[$0].text }, now = box.words.trimmingCharacters(in: .whitespacesAndNewlines), text = Self.starters[i].text
        box.words = now.isEmpty || now == was ? text : now.contains(text) ? now : now + "\n\n" + text
        d.words = box.words
        d.starter = i
        for (n, r) in ideas.enumerated() { r.isSelected = n == i }
        propose()
        sync()
        window?.makeFirstResponder(box.text)
        box.text.setSelectedRange(NSRange(location: box.text.string.utf16.count, length: 0))
    }

    private func setLocation(_ p: String) {
        d.location = p
        if !locations.contains(p) { locations.insert(p, at: 0) }
        failure = nil
        nested = false
        propose()
        sync()
        GitWorktree.probeRepo(p) { [weak self] inside in
            guard let self, self.d.location == p, self.nested != inside else { return }
            self.nested = inside
            self.sync()
        }
    }

    // MARK: Menus

    private func pick(_ title: String, _ lead: NSView, _ what: String, _ open: @escaping (NSView) -> Void) -> MButton {
        let b = MButton(LauncherFormat.clipMiddle(title, 30), style: .pick)
        b.lead = lead
        b.trailingSymbol = "chevron-down"
        b.accessibilityRoleValue = .popUpButton
        b.accessibilityText = "\(what): \(title)"
        b.toolTip = what
        b.isEnabled = !busy
        b.disabledReason = busy ? "The project is being made" : nil
        b.onClick = { [weak b] in if let b { open(b) } }
        return b
    }
    private func item(_ title: String, _ detail: String? = nil, lead: NSView, on: Bool = false, why: String? = nil, tip: String? = nil, _ run: @escaping () -> Void) -> MMenu.Item {
        let m = MMenuRow(title, checked: on, enabled: why == nil, action: run)
        m.leading = .view(lead)
        m.detail = detail
        m.toolTip = why ?? tip
        return .row(m)
    }
    private func pickLocation(_ from: NSView) {
        var rows = locations.map { p in item(LauncherFormat.clipMiddle(Fmt.shortPath(p), 40), lead: MMenuRow.picture("folder"), on: p == d.location) { [weak self] in self?.setLocation(p) } }
        rows += [.separator, item("Choose a folder…", lead: MMenuRow.picture("search")) { [weak self] in self?.chooseLocation() },
                 item("Keep it in the sidebar", lead: MMenuRow.picture("sidebar"), on: keeps) { [weak self] in
                     guard let self else { return }
                     UserDefaults.standard.set(!self.keeps, forKey: NewProject.Key.pin)
                 }]
        MMenu(rows).present(from: from)
    }
    private func chooseLocation() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "Choose"; panel.message = "Where should the project folder go?"
        panel.directoryURL = URL(fileURLWithPath: d.location)
        panel.beginSheetModal(for: window) { [weak self] r in
            MainActor.assumeIsolated { if r == .OK, let u = panel.url { self?.setLocation(u.path) }; self?.focus() }
        }
    }
    private func pickRepo(_ from: NSView) {
        func choice(_ r: Repo, _ note: String, _ icon: String) -> MMenu.Item {
            item(r.words, note, lead: MMenuRow.picture(icon), on: wantsGit == r) { [weak self] in
                guard let self else { return }
                self.d.repo = r
                self.asked = false
                self.propose()
                self.sync()
                if r == .clone { self.address?.focus() }
            }
        }
        MMenu([choice(.new, "On main", "branch"), choice(.clone, "By its address", "copy"), choice(.none, "Just a folder", "folder")]).present(from: from)
    }
    private func pickAccount(_ from: NSView) {
        MMenu(world.accounts.map { a in item(a.name, a.why ?? a.words.map(StartBox.brief), lead: a.ring(), on: a.id == chosen?.id, why: a.why, tip: a.limits) { [weak self] in self?.d.account = a.id; self?.sync() } }).present(from: from)
    }

    // MARK: State to views

    /// "owner/name", or the whole address: what git is given, and the repository's own name.
    static func repository(_ s: String) -> (address: String, name: String)? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let ssh = t.hasPrefix("git@github.com:")
        if !ssh, t.range(of: #"^[\w.-]+/[\w.-]+$"#, options: .regularExpression) != nil { t = "https://github.com/" + t }
        guard IssueStart.githubSlug(t) != nil else { return nil }
        var parts = t.split(whereSeparator: { $0 == "/" || $0 == ":" }).suffix(2).map(String.init)
        guard parts.count == 2, parts.allSatisfy({ $0.range(of: #"^[\w.-]+$"#, options: .regularExpression) != nil && !$0.hasPrefix("-") }) else { return nil }
        if parts[1].hasSuffix(".git") { parts[1] = String(parts[1].dropLast(4)) }
        return ((ssh ? "git@github.com:" : "https://github.com/") + parts[0] + "/" + parts[1] + ".git", parts[1])
    }
    private var repo: (address: String, name: String)? { wantsGit == .clone ? Self.repository(d.address) : nil }

    /// The name it will have when nobody wrote one: the repository's own, or the one proposed.
    private var typed: String { written.isEmpty ? repo?.name ?? proposal : written }
    /// A free name beside one that is taken.
    private func free(beside s: String) -> String {
        var n = 2
        while taken("\(s) \(n)") { n += 1 }
        return "\(s) \(n)"
    }

    private var hasTask: Bool { !box.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !box.pictures.isEmpty || issue.ref != nil }

    private static let nameless = "Give it a name first"
    private var noAddress: String { d.address.isEmpty ? "Write the repository’s address below, such as owner/name." : "That isn’t the address of a repository on GitHub." }
    private var sentence: [PageSentence.Piece] {
        if busy { return [.text(wantsGit == .clone ? "Copying it from GitHub…" : "Creating it…")] }
        if let failure { return [.text(failure)] }
        guard let a = chosen else { return [.text("There is no Claude account here yet. "), .link("Add one", "accounts"), .text(".")] }
        if wantsGit == .clone, repo == nil, asked || hasTask || !typed.isEmpty || !d.address.isEmpty { return [.text(noAddress)] }
        switch target {
        case .empty: return [.text(asked ? Self.nameless + "." : "Its folder is named after it.")]
        case .invalid(let why): return [.text(why.hasSuffix(".") ? why : why + ".")]
        case .existing(let p):
            let known = world.projects.contains { $0.path == p }
            return [.whole(Fmt.shortPath(p)), .text(" already exists\(known ? " and is in your sidebar" : ""). "), .link("Use \(NewProject.folderName(free(beside: typed))) instead", "free")]
        case .create(let p):
            var s = wantsGit == .new ? " with a new Git repository" : wantsGit == .clone ? " from GitHub" : ""
            let other = own.flatMap { o in o.id != a.id ? o.why.map { "\(o.name) is \($0.prefix(1).lowercased() + $0.dropFirst())" } : nil }
            s += hasTask ? ", then starts Claude on \(a.name)" + (other.map { ", because " + $0 } ?? "") : s.isEmpty ? " and opens its page" : ", and opens its page"
            return [.text("Creates "), .whole(Fmt.shortPath(p)), .text(s + ".")]
        }
    }

    private func sync() {
        target = NewProject.target(typed: typed, location: d.location)
        let own = typed.isEmpty || !written.isEmpty
        name.placeholder = own ? "Name this project" : typed
        name.placeholderInk = own ? DT.ink3 : DT.ink2
        name.setAccessibilityPlaceholderValue(name.placeholder)
        lamp.icon = d.drawing
        lamp.inked = !typed.isEmpty
        line.pieces = sentence
        line.onLink = { [weak self] id, from in
            guard let self else { return }
            if id == "accounts" { self.world.sheet("accounts", from: from); return }
            self.name.words = self.free(beside: self.typed)
            self.renamed(self.name.words)
            self.focus()
        }
        var c: [NSView] = [pick(Fmt.shortPath(d.location), ArtIcon("folder", size: 16, tint: DT.ink2), "Where its folder goes") { [weak self] v in self?.pickLocation(v) },
                           pick(wantsGit.words, ArtIcon("branch", size: 16, tint: DT.ink2), "Git") { [weak self] v in self?.pickRepo(v) }]
        if let a = chosen { c.append(pick(a.name, a.ring(), "Account") { [weak self] v in self?.pickAccount(v) }) }
        let said = c.compactMap { ($0 as? MButton)?.accessibilityText } + ["\(chosen?.used ?? 0)\(busy)"]
        if said != shown { shown = said; box.choices = c }
        if wantsGit == .clone, address == nil {
            let f = MTextField(placeholder: "owner/name, or its address on GitHub", text: d.address)
            f.onChange = { [weak self] s in self?.d.address = s; self?.failure = nil; self?.sync() }
            f.onSubmit = { [weak self] _ in self?.focus() }
            f.onCancel = { [weak self] in self?.escape(); return true }
            body.addSubview(f)
            address = f
        } else if wantsGit != .clone, let f = address { f.removeFromSuperview(); address = nil }
        name.isEditable = !busy
        address?.isEnabled = !busy
        box.isBusy = busy
        if case .existing = target { create.title = hasTask ? "Start in this folder" : "Open project" } else { create.title = busy ? "Creating…" : "Create project" }
        create.isEnabled = canSubmit
        if canSubmit { create.disabledReason = nil }
        else if wantsGit == .clone, repo == nil, chosen != nil, !busy { create.disabledReason = noAddress }
        else if case .empty = target, chosen != nil, !busy { create.disabledReason = Self.nameless }
        else { create.disabledReason = sentence.map(\.words).joined() }
        d.pictures = box.pictures
        Self.draft = d.name.trimmingCharacters(in: .whitespaces).isEmpty && d.words.isEmpty && d.pictures.isEmpty ? nil : d
        again()
    }
    private var shown: [String] = []
    var canSubmit: Bool { !busy && target.path != nil && chosen != nil && (wantsGit != .clone || repo != nil) }

    // MARK: Create

    func submit() {
        guard !busy else { return }
        // the last words may not have become a name yet
        if proposing != nil { proposeNow() }
        guard canSubmit, let path = target.path, let a = chosen else { refuse(); return }
        var s = PageStart(project: path, account: a.account)
        s.words = box.words.trimmingCharacters(in: .whitespacesAndNewlines)
        s.pictures = box.pictures
        s.issue = issue.ref.map { ($0, issue.fetched) }
        if case .existing = target {
            if s.isEmpty { Self.draft = nil; onOpen?(path) } else { finish(s, path, note: nil) }
            return
        }
        busy = true
        failure = nil
        sync()
        let git = wantsGit == .new, from = repo?.address, location = d.location, called = typed
        Git.background({ () -> Result<String?, NewProject.Failure> in from.map { NewProject.clone($0, to: path, in: location) } ?? NewProject.make(path, git: git) }) { [weak self] r in
            guard let self else { return }
            self.busy = false
            switch r {
            case .failure(let e): self.failure = e.text; self.sync(); if self.window != nil { self.focus() }
            case .success(let note):
                ProjectNames.named(called, path)
                // closed meanwhile: the folder is there, but nothing starts behind the person's back
                guard self.window != nil else { return }
                self.finish(s, path, note: note)
            }
        }
    }
    /// Create was pressed and can't: the line says why, and the caret goes where it can be mended.
    private func refuse() {
        asked = true
        sync()
        if wantsGit == .clone, repo == nil, let address { address.focus() } else if chosen != nil { focus() }
        let what: NSView
        if case .empty = target { what = name } else { what = line }
        MMotion.sway(what)
        if what === name { MMotion.sway(line) }
        if let window { NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: line.pieces.map(\.words).joined(), .priority: NSAccessibilityPriorityLevel.high.rawValue]) }
    }
    private func finish(_ s: PageStart, _ path: String, note: String?) {
        UserDefaults.standard.set(d.location, forKey: NewProject.Key.location)
        let drawing = d.drawing
        Self.draft = nil
        onStart?(s, path, drawing, keeps, note)
    }
    private func leave() { Self.draft = nil; onCancel?() }
    /// The sheet's own Escape; what was written is kept.
    private func escape() { (MFocus.overlayHost(of: self) as? MSheet)?.escape() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let f = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard f == .command, MPopover.current == nil else { return super.performKeyEquivalent(with: event) }
        if event.keyCode == 36 || event.keyCode == 76 { submit(); return true }
        if let n = event.charactersIgnoringModifiers.flatMap(Int.init), n >= 1 {
            // ⌘1 to 9 never fall through to "go to session n" while the sheet is up
            let all = world.accounts
            if all.indices.contains(n - 1), all[n - 1].why == nil { d.account = all[n - 1].id; sync() } else { NSSound.beep() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Layout

    private var bodyHeight: CGFloat = 0
    private var inner: CGFloat { Self.width - Self.pad * 2 }

    /// How high the sheet wants to be.
    var preferredHeight: CGFloat { place(Self.width); return bodyHeight + Self.foot }

    private func again() {
        let was = bodyHeight
        place(Self.width)
        needsLayout = true
        guard was != 0, was != bodyHeight, window != nil else { return }
        (MFocus.overlayHost(of: self) as? MSheet)?.resize()
    }

    private func place(_ w: CGFloat) {
        let x = Self.pad, inner = w - x * 2, high = (Self.lampSize * 0.925), over: CGFloat = 400
        var y = DT.Space.s24
        lamp.frame = NSRect(x: 0, y: -over, width: w, height: over + y + high)
        hook.frame = NSRect(x: (w - Self.lampSize) / 2, y: y, width: Self.lampSize, height: high).integral
        y = (y + high).rounded() + DT.Space.s8
        // empty, the field is only as wide as its words, so the caret stands before the first letter
        let empty = name.string.isEmpty, wide = ceil(MType.line(name.placeholder, DT.display()).width) + 2
        let r = empty ? NSRect(x: ((w - wide) / 2).rounded(), y: y, width: wide, height: 40) : NSRect(x: x, y: y, width: inner, height: 40)
        name.alignment = empty ? .left : .center
        name.frame = r
        name.textContainer?.size = NSSize(width: r.width, height: .greatestFiniteMagnitude)
        let h = max(40, name.used)
        name.frame.size.height = h
        y += h + 2
        let lh = max(20, line.height(within: inner))
        line.frame = NSRect(x: x, y: y + (lh > 20 ? 0 : 1), width: inner, height: lh)
        y += lh + DT.Space.s24 + 1
        if let address {
            address.frame = NSRect(x: x, y: y, width: inner, height: DT.Size.field)
            y += DT.Size.field + DT.Space.s12
        }
        if box.frame.width != inner { box.frame.size.width = inner; box.layoutSubtreeIfNeeded() }
        box.frame = NSRect(x: x, y: y, width: inner, height: box.intrinsicContentSize.height)
        y = box.frame.maxY + DT.Space.s12
        for r in ideas { r.frame = NSRect(x: x + DT.Space.s8, y: y, width: inner - DT.Space.s16, height: DT.Size.rowTall); y += DT.Size.rowTall }
        bodyHeight = y + DT.Space.s16
    }
    override func layout() {
        super.layout()
        let w = bounds.width, foot = Self.foot
        scroll.frame = NSRect(x: 0, y: 0, width: w, height: max(0, bounds.height - foot))
        place(w)
        body.setFrameSize(NSSize(width: w, height: max(bodyHeight, scroll.frame.height)))
        let c = create.intrinsicContentSize, k = cancel.intrinsicContentSize, y = bounds.height - foot + DT.Space.s12
        create.frame = NSRect(x: w - Self.pad - c.width, y: y, width: c.width, height: c.height)
        cancel.frame = NSRect(x: create.frame.minX - DT.Space.s16 - k.width, y: y, width: k.width, height: k.height)
        let z = close.intrinsicContentSize
        close.frame = NSRect(x: w - DT.Space.s8 - z.width, y: DT.Space.s8, width: z.width, height: z.height)
    }
}

extension NewProject {
    /// Copies a repository from GitHub into a new folder. git asks for nothing here: it uses the logins it already has.
    static func clone(_ address: String, to path: String, in location: String) -> Result<String?, Failure> {
        if let why = RealData.refusal(.changeFile, at: path) { return .failure(Failure(text: why)) }
        guard Git.isInstalled else { return .failure(Failure(text: "git isn’t installed, so nothing can be copied from GitHub.")) }
        guard !FileManager.default.fileExists(atPath: path) else { return .failure(Failure(text: "Something with that name is already there.")) }
        let r = Git.run(["clone", "--quiet", "--", address, path], in: location, timeout: 900)
        if r.ok { GitTrust.allow(path); return .success(nil) }
        if r.timedOut { return .failure(Failure(text: "Copying took too long. Nothing was started.")) }
        let why = String(decoding: r.err, as: UTF8.self).split(separator: "\n").last { $0.hasPrefix("fatal:") || $0.hasPrefix("ERROR:") }.map(String.init) ?? "git couldn’t copy it"
        return .failure(Failure(text: "Couldn’t copy it: " + why.replacingOccurrences(of: "fatal: ", with: "").replacingOccurrences(of: "ERROR: ", with: "")))
    }
}

// MARK: - Opening it

extension MainWindowController {
    /// `showNewProject` in the new look. Asked for again while it is open: the caret goes back to the name.
    func showNewProjectPage(name: String, account: Account?, from: NSView?) {
        if sheetID == NewProjectContent.sheetID, let open = openSheet?.keep as? NewProjectPage { open.focus(); openSheet?.sheet?.answer(); return }
        let start = CACurrentMediaTime()
        let content = NewProjectPage(world: Pages.world(self), name: name, account: account)
        content.onCancel = { [weak self] in self?.dismissSheet() }
        content.onOpen = { [weak self] p in
            guard let self else { return }
            self.dismissSheet()
            if let page = Commands.hooks.project { page(p) } else { self.showProjectHome(p) }
        }
        content.onStart = { [weak self, weak content] s, folder, drawing, kept, note in
            guard let self else { return }
            ProjectFaces.shared.choose(drawing, for: folder)
            // kept, not pinned: pinning is the person's own
            if kept { EarlierBook.shared.add([.init(path: PinnedProjects.normalize(folder))]) }
            defer { if let note, let window = self.window { MToast.show(note, symbol: "exclamationmark.triangle", in: window, duration: 6) } }
            // nothing to do yet: its page, where the box waits for the first message
            if s.isEmpty { content?.onOpen?(folder); return }
            let flight = content.flatMap { PromptFlight(from: $0.box, words: s.words) }
            // `startSession` closes the sheet; the words go on from where they stood in it
            Pages.world(self).start(s) { why in if let why { Toasts.failed("The session didn’t start", why, in: self.window) } }
            flight?.go()
        }
        let box = SheetBox(content: content) { [weak content] max in min(max, content?.preferredHeight ?? max) }
        presentInSheet(id: NewProjectContent.sheetID, content: box, width: NewProjectPage.width, title: nil, name: "New project", keep: content, start: start, from: from) {}
        content.focus()
    }
}
