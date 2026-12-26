import AppKit

// The New project sheet: name a project, and Mochi makes its folder and starts Claude in it.
//
// Before this, every way to start a session (⌘K, a project's +, the menu bar) needed a folder that already
// existed. Opened from the + beside "Projects" in the sidebar, "New project…" in ⌘K (a query carries over as the
// name), Shell › New Project… (⇧⌘N) and the menu bar popover's folder menu.
//
//   New project                                                     ×      MSheet title
//   [ Project name                                                  ]
//   Creates ~/Desktop/Personal/my-idea                                     what Return will do, or why it can't
//   ┌ Location                                  ~/Desktop/Personal ⌄ ┐
//   │ Git repository                                              () │
//   └ Keep in sidebar                                             () ┘
//   [ First prompt (optional)                                       ]
//   Run on                                                                 the launcher's account cards
//   ⇥ next field  ⌘1–4 account                [Cancel] [Create project ↵]
//
// Safety: an existing folder is never changed (no git init, no files written): Claude just starts there. The
// folder is made with one mkdir in a location that must exist, so a typo can't grow a tree of new folders.
// Remembered (UserDefaults): the location, and the two switches.

// MARK: - Rules and disk work

enum NewProject {
    enum Key {
        static let location = "newProjectLocation"
        static let git = "newProjectGit"
        static let pin = "newProjectPin"
    }

    /// The folder a typed name makes: ends trimmed, runs of whitespace become one hyphen (paths with spaces are a
    /// nuisance in a shell). Everything else stays as typed; the sheet shows the result while you type.
    static func folderName(_ typed: String) -> String {
        typed.split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }

    /// Why a folder can't have this name, or nil.
    static func problem(_ name: String) -> String? {
        if name.contains("/") || name.contains(":") { return "A name can’t contain / or :" }
        if name.hasPrefix(".") { return "A name can’t start with a dot" }
        if name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return "That name has a character folders can’t use" }
        if name.utf8.count > 255 { return "That name is too long" }
        return nil
    }

    enum Target: Equatable {
        case empty
        case invalid(String)
        /// Nothing there yet: it will be created.
        case create(String)
        /// A folder is already there: Claude starts in it, untouched.
        case existing(String)
        var path: String? {
            switch self {
            case .create(let p), .existing(let p): return p
            case .empty, .invalid: return nil
            }
        }
    }

    static func target(typed: String, location: String) -> Target {
        let name = folderName(typed)
        guard !name.isEmpty else { return .empty }
        if let p = problem(name) { return .invalid(p) }
        let fm = FileManager.default
        var dir: ObjCBool = false
        guard fm.fileExists(atPath: location, isDirectory: &dir), dir.boolValue else {
            return .invalid("\(Fmt.shortPath(location)) isn’t there any more. Pick another location.")
        }
        let path = (location as NSString).appendingPathComponent(name)
        guard fm.fileExists(atPath: path, isDirectory: &dir) else { return .create(path) }
        return dir.boolValue ? .existing(path) : .invalid("A file with that name is already there")
    }

    struct Failure: Error, Equatable { let text: String }

    /// Makes the folder (one level only) and, if asked, a git repository in it. Off the main thread.
    /// Success carries a note when the folder is fine but git wasn't. Fails if anything already has the name.
    static func make(_ path: String, git: Bool) -> Result<String?, Failure> {
        if let why = RealData.refusal(.changeFile, at: path) { return .failure(Failure(text: why)) }
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        } catch {
            return .failure(Failure(text: "Couldn’t create the folder: \(error.localizedDescription)"))
        }
        guard git else { return .success(nil) }
        guard Git.isInstalled else { return .success("Project created without a repository: git isn’t installed.") }
        let out = Git.run(["init", "-q", "-b", "main"], in: path, timeout: 15)
        if out.ok { GitTrust.allow(path); return .success(nil) }
        let why = String(decoding: out.err, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? "git init failed"
        return .success("Project created without a repository: \(why.replacingOccurrences(of: "fatal: ", with: ""))")
    }

    /// Folders that hold the user's projects, most projects first (ties keep the most recent first).
    static func locations(projects: [String], last: String?, limit: Int = 6) -> [String] {
        let home = Paths.home.path
        var count: [String: Int] = [:]
        var order: [String] = []
        for p in projects {
            let parent = (p as NSString).deletingLastPathComponent
            guard parent.count > 1, !home.hasPrefix(parent + "/"), !parent.hasSuffix("-worktrees"),
                  !LauncherRecents.isScratch(p) else { continue }
            if count[parent] == nil { order.append(parent) }
            count[parent, default: 0] += 1
        }
        var out = order.enumerated().sorted { a, b in
            let ca = count[a.element] ?? 0, cb = count[b.element] ?? 0
            return ca != cb ? ca > cb : a.offset < b.offset
        }.map(\.element)
        if let last {
            out.removeAll { $0 == last }
            out.insert(last, at: 0)
        }
        return out.isEmpty ? [home] : Array(out.prefix(limit))
    }
}

// MARK: - The sheet's content

final class NewProjectContent: NSView {
    static let width = DT.Space.s32 * 20
    static let sheetID = "newproject"

    private let accounts: [Account]
    private let limits: [Limit?]
    private(set) var accountIdx = 0
    private(set) var locations: [String]
    private(set) var location: String
    private(set) var target = NewProject.Target.empty
    private(set) var busy = false
    /// Why the last try didn't work, in the status line until something is edited.
    private var failure: String?
    /// The user flipped the git switch: the location no longer decides it.
    private var gitTouched = false

    /// Starts Claude in the finished project. The host closes the sheet.
    var onStart: ((_ account: Account, _ folder: String) -> Void)?
    var onCancel: (() -> Void)?

    let name = MTextField(placeholder: "Project name")
    let prompt = MTextField(placeholder: "First prompt (optional)")
    private let card = MCard()
    private let locationButton = MButton("", style: .secondary)
    private(set) lazy var git = MToggle(isOn: Self.saved(NewProject.Key.git), label: "Git repository") { [weak self] on in
        self?.gitTouched = true
        UserDefaults.standard.set(on, forKey: NewProject.Key.git)
    }
    private(set) lazy var pin = MToggle(isOn: Self.saved(NewProject.Key.pin), label: "Keep in sidebar") { on in
        UserDefaults.standard.set(on, forKey: NewProject.Key.pin)
    }
    private var formRows: [NSView] = []
    private var rules: [NSView] = []
    private let runOn = MSectionHeader("Run on")
    private var cards: [LauncherAccountCard] = []
    private let hints = LauncherHints()
    private lazy var cancelButton = MButton("Cancel", style: .secondary) { [weak self] in self?.onCancel?() }
    private lazy var createButton = MButton("Create project", style: .primary, shortcut: "↵") { [weak self] in self?.submit() }

    private static func saved(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    init(data: LauncherData, name typed: String = "", account: Account? = nil) {
        accounts = data.accounts
        limits = accounts.map { data.fiveHour($0) }
        locations = NewProject.locations(projects: data.projects, last: UserDefaults.standard.string(forKey: NewProject.Key.location))
        location = locations[0]
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: DT.Space.s32 * 16))
        accountIdx = account.flatMap { a in accounts.firstIndex { $0.id == a.id } } ?? defaultAccount()

        locationButton.trailingSymbol = "chevron.down"
        locationButton.alignment = .left
        locationButton.accessibilityRoleValue = .popUpButton
        locationButton.onClick = { [weak self] in self?.openLocations() }
        formRows = [MFormRow(title: "Location", control: locationButton), MFormRow(title: "Git repository", control: git),
                    MFormRow(title: "Keep in sidebar", control: pin)]
        rules = [MFormRow.separator(), MFormRow.separator()]
        for v in formRows + rules { card.addSubview(v) }
        cards = accounts.enumerated().map { i, a in
            let c = LauncherAccountCard(account: a)
            c.limit = limits[i]
            c.isExhausted = exhausted(i)
            c.login = login(i)
            c.onClick = { [weak self] in self?.chooseAccount(i) }
            return c
        }
        NotificationCenter.default.addObserver(self, selector: #selector(loginsChanged), name: AccountLogin.didChange, object: nil)
        for v: NSView in [name, card, prompt, runOn, hints, cancelButton, createButton] + cards { addSubview(v) }

        name.stringValue = typed
        name.onChange = { [weak self] _ in self?.failure = nil; self?.sync() }
        name.onSubmit = { [weak self] _ in self?.submit() }
        prompt.onSubmit = { [weak self] _ in self?.submit() }
        // ⇥ goes between the two fields; the switches and cards have the pointer and ⌘1–9.
        name.field.nextKeyView = prompt.field
        prompt.field.nextKeyView = name.field
        setLocation(location)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// The caret at the end of the name (a name carried over from ⌘K is ready to edit).
    func focus() {
        name.focus()
        name.field.currentEditor()?.selectedRange = NSRange(location: name.stringValue.utf16.count, length: 0)
    }

    // MARK: Accounts

    private func exhausted(_ i: Int) -> Bool { (limits[i]?.percent ?? 0) >= 100 }
    private func login(_ i: Int) -> LoginProblem? { accounts.indices.contains(i) ? AccountLogin.problem(for: accounts[i]) : nil }

    /// An account's login expired or works again while the sheet is up.
    @objc private func loginsChanged() { sync() }

    /// The default from the Accounts page, else the account with the most known 5-hour headroom; never one that's out
    /// of usage or needs a login while another works.
    private func defaultAccount() -> Int {
        func usable(_ i: Int) -> Bool { !exhausted(i) && login(i) == nil }
        if let id = AccountPrefs.defaultAccountId, let i = accounts.firstIndex(where: { $0.id == id }), usable(i) { return i }
        let open = accounts.indices.filter(usable)
        let known = open.filter { limits[$0] != nil }
        return (known.isEmpty ? open : known).min { (limits[$0]?.percent ?? 0) < (limits[$1]?.percent ?? 0) }
            ?? accounts.indices.first { login($0) == nil } ?? 0
    }

    func chooseAccount(_ i: Int) {
        guard accounts.indices.contains(i), !busy else { return }
        accountIdx = i
        sync()
    }

    // MARK: Location

    func setLocation(_ path: String) {
        location = path
        failure = nil
        if !locations.contains(path) { locations.insert(path, at: 0) }
        locationButton.title = LauncherFormat.clipMiddle(Fmt.shortPath(path), 44)
        formRows.first?.needsLayout = true
        sync()
        // A repository inside another one is rarely wanted: the switch starts off there, until the user sets it.
        GitWorktree.probeRepo(path) { [weak self] inside in
            guard let self, self.location == path, !self.gitTouched else { return }
            self.git.isOn = Self.saved(NewProject.Key.git) && !inside
        }
    }

    private func openLocations() {
        guard !busy else { return }
        var items: [MMenu.Item] = locations.map { p in
            .row(MMenuRow(LauncherFormat.clipMiddle(Fmt.shortPath(p), 44), symbol: p == location ? "checkmark" : nil) { [weak self] in self?.setLocation(p) })
        }
        items += [.separator, .row(MMenuRow("Choose…", symbol: "folder") { [weak self] in self?.chooseLocation() })]
        MMenu(items, width: max(locationButton.bounds.width, DT.Size.row * 8)).present(from: locationButton, alignTrailing: true)
    }

    private func chooseLocation() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Where should the project folder go?"
        panel.directoryURL = URL(fileURLWithPath: location)
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                if response == .OK, let url = panel.url { self?.setLocation(url.path) }
                self?.focus()
            }
        }
    }

    // MARK: State → views

    var createTitle: String {
        if busy { return "Creating…" }
        if login(accountIdx) != nil { return "Continue to log in" }
        if case .existing = target { return "Start in this folder" }
        return "Create project"
    }
    var canSubmit: Bool { !busy && target.path != nil && accounts.indices.contains(accountIdx) }

    /// The line under the name: what Return will do, or what's in the way.
    var status: (text: String, isProblem: Bool) {
        if let failure { return (failure, true) }
        if accounts.isEmpty { return ("Add a Claude account first (Accounts, in the sidebar’s menu)", true) }
        switch target {
        case .empty: return ("Creates a folder in \(Fmt.shortPath(location))", false)
        case .invalid(let why): return (why, true)
        case .create(let p): return ("Creates \(Fmt.shortPath(p))", false)
        case .existing: return ("That folder already exists. Claude will start in it, and nothing in it changes.", false)
        }
    }

    private func sync() {
        target = NewProject.target(typed: name.stringValue, location: location)
        if createButton.title != createTitle { createButton.title = createTitle }
        createButton.isEnabled = canSubmit
        name.isEnabled = !busy
        prompt.isEnabled = !busy
        // An existing folder is left alone, so the git switch has nothing to do there.
        if case .existing = target { git.isEnabled = false } else { git.isEnabled = !busy }
        for (i, c) in cards.enumerated() { c.isChosen = i == accountIdx; c.login = login(i) }
        hints.items = [("⇥", "next field")] + (accounts.count > 1 ? [("⌘1–\(min(accounts.count, 9))", "account")] : [])
        needsLayout = true
        needsDisplay = true
    }

    // MARK: Create

    func submit() {
        guard canSubmit, let path = target.path else { NSSound.beep(); return }
        let account = accounts[accountIdx]
        if case .existing = target { finish(path, account: account, note: nil); return }
        busy = true
        failure = nil
        sync()
        let wantsGit = git.isOn
        Git.background({ NewProject.make(path, git: wantsGit) }) { [weak self] result in
            guard let self else { return }
            self.busy = false
            if case .failure(let e) = result { self.failure = e.text }
            self.sync()
            switch result {
            case .failure: if self.window != nil { self.focus() }
            case .success(let note):
                // Closed meanwhile: the folder is there, but nothing starts behind the user's back.
                guard self.window != nil else { return }
                self.finish(path, account: account, note: note)
            }
        }
    }

    private func finish(_ path: String, account: Account, note: String?) {
        UserDefaults.standard.set(location, forKey: NewProject.Key.location)
        if pin.isOn { PinnedProjects.pin(path) }
        let text = prompt.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { FirstPrompt.queue(text, label: "Your first prompt", for: path) }
        let window = self.window
        onStart?(account, path)
        if let note, let window { MToast.show(note, symbol: "exclamationmark.triangle", in: window, duration: 6) }
    }

    // MARK: Keys

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command, let n = event.charactersIgnoringModifiers.flatMap(Int.init), n >= 1 {
            // ⌘1–9 never falls through to "jump to session n" while the sheet is up.
            if accounts.indices.contains(n - 1) { chooseAccount(n - 1) } else { NSSound.beep() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Layout

    private var inset: CGFloat { MSheet.bodyInset }
    private var rowH: CGFloat { DT.Size.row + DT.Space.s16 }
    private var formH: CGFloat { rowH * CGFloat(formRows.count) + DT.Space.hairline * CGFloat(rules.count) }
    private var cardH: CGFloat { DT.Space.s12 * 2 + DT.Size.avatar + DT.Space.s8 * 2 + DT.Size.progress + DT.Space.s16 }
    private var columns: Int { cards.count == 4 ? 2 : max(1, min(cards.count, 3)) }
    private var cardRows: Int { (cards.count + columns - 1) / columns }
    private var accountsH: CGFloat {
        cards.isEmpty ? 0 : DT.Size.sectionHeader + CGFloat(cardRows) * cardH + CGFloat(cardRows - 1) * DT.Space.s8 + DT.Space.s16
    }
    private var statusTop: CGFloat { DT.Size.control + DT.Space.s8 }
    private var formTop: CGFloat { statusTop + DT.Space.s16 + DT.Space.s16 }
    private var promptTop: CGFloat { formTop + formH + DT.Space.s16 }
    private var accountsTop: CGFloat { promptTop + DT.Size.control + DT.Space.s12 }

    var preferredHeight: CGFloat { accountsTop + accountsH + DT.Size.headerBar }

    override func layout() {
        super.layout()
        let w = bounds.width, inner = w - inset * 2
        name.frame = NSRect(x: inset, y: 0, width: inner, height: DT.Size.control)
        card.frame = NSRect(x: inset, y: formTop, width: inner, height: formH)
        var y: CGFloat = 0
        for (i, r) in formRows.enumerated() {
            r.frame = NSRect(x: 0, y: y, width: inner, height: rowH)
            y += rowH
            guard rules.indices.contains(i) else { continue }
            rules[i].frame = NSRect(x: 0, y: y, width: inner, height: DT.Space.hairline)
            y += DT.Space.hairline
        }
        prompt.frame = NSRect(x: inset, y: promptTop, width: inner, height: DT.Size.control)
        runOn.isHidden = cards.isEmpty
        runOn.frame = NSRect(x: inset - DT.Space.s8, y: accountsTop, width: inner + DT.Space.s8 * 2, height: DT.Size.sectionHeader)
        let cw = ((inner - CGFloat(columns - 1) * DT.Space.s8) / CGFloat(columns)).rounded(.down)
        for (i, c) in cards.enumerated() {
            c.frame = NSRect(x: inset + CGFloat(i % columns) * (cw + DT.Space.s8),
                             y: accountsTop + DT.Size.sectionHeader + CGFloat(i / columns) * (cardH + DT.Space.s8), width: cw, height: cardH)
        }
        let top = bounds.height - DT.Size.headerBar, ch = DT.Size.control, by = top + (DT.Size.headerBar - ch) / 2
        let pw = createButton.intrinsicContentSize.width, xw = cancelButton.intrinsicContentSize.width
        createButton.frame = NSRect(x: w - inset - pw, y: by, width: pw, height: ch)
        cancelButton.frame = NSRect(x: createButton.frame.minX - DT.Space.s8 - xw, y: by, width: xw, height: ch)
        hints.frame = NSRect(x: inset, y: top, width: max(0, cancelButton.frame.minX - DT.Space.s16 - inset), height: DT.Size.headerBar)
    }

    override func draw(_ dirtyRect: NSRect) {
        let s = status
        MDraw.text(s.text, in: NSRect(x: inset, y: statusTop, width: bounds.width - inset * 2, height: DT.Space.s16),
                   font: DT.font(.footnote), color: s.isProblem ? DT.danger : DT.muted)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "New project. \(status.text)" }
}

// MARK: - Sidebar header accessory

/// Two row-size icon buttons side by side (a section header takes one accessory view).
final class MAccessoryPair: NSView {
    private let views: [NSView]
    init(_ views: [NSView]) {
        self.views = views
        super.init(frame: .zero)
        views.forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        let s = views.map(\.intrinsicContentSize)
        return NSSize(width: s.reduce(0) { $0 + $1.width } + DT.Space.s4 * CGFloat(max(0, s.count - 1)), height: s.map(\.height).max() ?? 0)
    }
    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for v in views {
            let s = v.intrinsicContentSize
            v.frame = NSRect(x: x, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
            x += s.width + DT.Space.s4
        }
    }
}

// MARK: - Debug socket

/// `newproject [open [name]] | name <text> | prompt <text> | location <path> | git on|off | pin on|off |
/// account <n> | create`: drives the open sheet in a test instance; no argument prints its state.
extension NewProjectContent {
    static func debug(_ args: [String], _ wc: MainWindowController) -> String {
        let rest = args.dropFirst().joined(separator: " ")
        if args.first == "open" { wc.showNewProject(name: rest) }
        guard let c = wc.newProject else { return "closed" }
        switch args.first {
        case nil, "open": break
        case "name": c.name.stringValue = rest; c.name.onChange?(rest)
        case "prompt": c.prompt.stringValue = rest
        case "location": c.setLocation((rest as NSString).expandingTildeInPath)
        case "git": c.git.isOn = rest == "on"; c.gitTouched = true
        case "pin": c.pin.isOn = rest == "on"
        case "account": c.chooseAccount((Int(rest) ?? 1) - 1)
        case "create": c.submit()
        case let other?: return "error: unknown \(other)"
        }
        return "status=\(c.status.text) button=\(c.createTitle) enabled=\(c.canSubmit) git=\(c.git.isOn)/\(c.git.isEnabled) pin=\(c.pin.isOn) "
            + "account=\(c.accountIdx) location=\(c.location) locations=\(c.locations)"
    }
}

// MARK: - Self-test (part of `--component-png launcher <path> --selftest`)

#if !MOCHI_LEAN
extension NewProject {
    @MainActor
    static func selfTest(_ check: (Bool, String) -> Void) {
        func expect(_ c: Bool, _ what: String) { check(c, "new project: " + what) }
        let fm = FileManager.default
        let root = NSTemporaryDirectory() + "mochi-newproject-" + UUID().uuidString
        defer { try? fm.removeItem(atPath: root) }
        try? fm.createDirectory(atPath: root, withIntermediateDirectories: true)

        expect(folderName("  my  new idea ") == "my-new-idea" && folderName("Foo_bar") == "Foo_bar", "spaces become hyphens, the rest stays")
        expect(folderName(" \t ").isEmpty && target(typed: "  ", location: root) == .empty, "blank name")
        expect(problem("a/b") != nil && problem("a:b") != nil && problem(".git") != nil && problem("..") != nil
               && problem(String(repeating: "x", count: 256)) != nil && problem("नमस्ते") == nil, "bad names are refused")
        expect(target(typed: "one", location: root) == .create(root + "/one"), "a free name creates")
        if case .invalid = target(typed: "one", location: root + "/gone") { expect(true, "a missing location is refused") } else { expect(false, "a missing location is refused") }

        expect(make(root + "/one", git: true) == .success(nil) && fm.fileExists(atPath: root + "/one/.git"), "makes the folder and a repository")
        expect(Git.run(["symbolic-ref", "--short", "HEAD"], in: root + "/one").text == "main\n", "on main")
        expect(make(root + "/two", git: false) == .success(nil) && !fm.fileExists(atPath: root + "/two/.git"), "no repository when off")
        expect(target(typed: "one", location: root) == .existing(root + "/one"), "a taken name offers the existing folder")
        if case .failure = make(root + "/one", git: true) { expect(true, "never remakes an existing folder") } else { expect(false, "never remakes an existing folder") }
        if case .failure = make(root + "/no/deep", git: false) { expect(!fm.fileExists(atPath: root + "/no"), "makes one level only") } else { expect(false, "makes one level only") }
        fm.createFile(atPath: root + "/file", contents: nil)
        if case .invalid = target(typed: "file", location: root) { expect(true, "a file in the way is refused") } else { expect(false, "a file in the way is refused") }

        let h = Paths.home.path
        let l = locations(projects: [h + "/Code/a", h + "/Personal/b", h + "/Personal/c", h, h + "/Personal/b-worktrees/x"], last: nil)
        expect(l == [h + "/Personal", h + "/Code"], "locations: most projects first, no worktree folders or /Users: \(l)")
        expect(locations(projects: [h + "/Code/a"], last: h + "/New") == [h + "/New", h + "/Code"], "the last location comes first")
        expect(locations(projects: [], last: nil) == [h], "home when there are no projects")
    }
}
#endif
