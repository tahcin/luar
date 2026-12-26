import AppKit

// The right side of ⌘K: more about the chosen row. It is filled after the rows, on a later turn, and never in their way:
// what is known stands there at once, what has to be read comes into places that are kept for it, so nothing jumps.

/// One part of it, as a plain value: it is only built again when it says something else.
enum PaletteBlock: Equatable {
    struct Line: Equatable {
        enum Mark: Equatable { case none, dot, you, shell }
        var mark = Mark.none
        /// The first word stands out (what was done).
        var verb: String? = nil
        var text: String
        var added = 0, removed = 0
        /// More lines than one, up to three.
        var wraps = false
        var strong = false
    }
    enum Lead: Equatable { case lantern(LanternState), sign(SignState), drawing(String), icon(String), account(PaletteAccount) }
    case title(String, lead: Lead?)
    /// A project: its drawing at 32 beside two lines.
    case big(drawing: String, name: String, about: String)
    case lines([Line])
    case words(String)
    case question(String, command: String?, answers: Bool)
    case label(String)
    case row(String, lead: Lead, end: String)
    case fact(String, String?, mono: Bool = false, note: String? = nil, lead: Lead? = nil)
    case changes(String, files: Int?, added: Int, removed: Int)
    case context(String, Double?)
    /// A command: its drawing, name and one line, in the middle.
    case picture(String, large: Bool, name: String, about: String)
    /// An account under it.
    case share(PaletteAccount, plan: Bool)
    case drawings([String])
    /// Fourteen weeks of days.
    case days([Int])
    /// Belongs right under what comes before it.
    var sticks: Bool {
        switch self { case .row, .fact, .changes, .context: return true; default: return false }
    }
}

@MainActor final class PalettePreview: NSView {
    var onAct: ((Act) -> Void)?
    enum Act { case open, allow, deny }
    private(set) var blocks: [PaletteBlock] = []
    private var views: [NSView] = []
    /// The command is there in full: it may be answered from here.
    private(set) var showsWholeCommand = false

    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Preview")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// A quiet area on a sheet; in the dark it goes down, not up, or it could not be seen.
    static let ground = NSColor(name: nil) { DT.isDark($0) ? DT.sheet : DT.sheet2 }
    override func draw(_ dirtyRect: NSRect) { MDraw.shape(bounds, radius: DT.Radius.control, fill: Self.ground); MDraw.outline(bounds, radius: DT.Radius.control) }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    func show(_ new: [PaletteBlock]) {
        guard new != blocks else { return }
        blocks = new
        views.forEach { $0.removeFromSuperview() }
        views = []
        layOut()
    }
    override func setFrameSize(_ s: NSSize) {
        let new = s != frame.size
        super.setFrameSize(s)
        if new { views.forEach { $0.removeFromSuperview() }; views = []; layOut() }
    }

    // MARK: Building

    // The card's two lines again, from this ground's own edge: rows on the first, what is written on the second.
    private var inner: CGFloat { bounds.width - PaletteMeasure.edge * 2 }
    private var text: CGFloat { bounds.width - PaletteMeasure.ink * 2 }

    private func put(_ v: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
        v.frame = NSRect(x: x, y: y, width: w, height: h)
        addSubview(v)
        views.append(v)
    }

    private func layOut() {
        showsWholeCommand = false     // nothing drawn, nothing read
        guard bounds.width > 0, !blocks.isEmpty else { return }
        if case .picture = blocks[0] { centred(); return }
        let left = PaletteMeasure.edge, textLeft = PaletteMeasure.ink, floor = bounds.height - DT.Space.s12
        var y = DT.Space.s12
        for (i, b) in blocks.enumerated() {
            if i > 0 {
                var stuck = b.sticks && blocks[i - 1].sticks
                if case .label = blocks[i - 1] { stuck = true }
                if !stuck { y += DT.Space.s12 }
            }
            // What no longer fits is left out whole.
            let h: CGFloat
            switch b {
            case .title(let t, let lead):
                let dx: CGFloat = lead == nil ? 0 : 18 + DT.Space.s8
                let w = MWords(t, font: DT.font(.headline, .semibold))
                w.maxLines = 3
                h = w.size(within: text - dx).height
                if let lead { let v = Self.mark(lead, 18); put(v, textLeft, y + 1, 18, 18) }
                put(w, textLeft + dx, y, text - dx, h)
            case .big(let d, let name, let about):
                let m = MProjectMark(d, size: .tile), n = MWords(name, font: DT.font(.headline, .semibold)), a = MWords(about, font: DT.font(.footnote), color: DT.ink3)
                a.overflow = .middle
                h = 36
                put(m, textLeft, y + 2, 32, 32)
                put(n, textLeft + 32 + DT.Space.s12, y, text - 32 - DT.Space.s12, 20)
                put(a, textLeft + 32 + DT.Space.s12, y + 20, text - 32 - DT.Space.s12, 16)
            case .lines(let l):
                let v = PaletteLines(l)
                h = min(v.height(within: text), max(0, floor - y))
                put(v, textLeft, y, text, h)
            case .words(let t):
                let w = MWords(t, font: DT.font(.footnote), color: DT.ink3)
                h = w.size(within: text).height
                put(w, textLeft, y, text, h)
            case .question(let why, let command, let answers): h = question(why, command, answers, textLeft, y, floor)
            case .label(let t): h = DT.Size.sectionHeader; if y + h * 2 <= floor { put(MSectionHeader(t), left, y, inner, h) }
            case .row(let name, let lead, let end):
                h = DT.Size.row
                guard y + h <= floor else { break }
                let r = MRow(name, detail: end.isEmpty ? nil : end, leading: .view(Self.mark(lead, 18)))
                r.overflow = .dots
                put(r, left, y, inner, h)
            case .fact(let k, let v, let mono, let note, let lead):
                h = 28
                guard y + h <= floor else { break }
                let r = MPropertyRow(k, value: v, note: note, lead: lead.map { Self.mark($0, 20) }, small: true)
                if mono { r.valueFont = DT.font(.mono) }
                put(r, left, y, inner, h)
            case .changes(let k, let files, let a, let d):
                h = 28
                guard y + h <= floor else { break }
                let r = MPropertyRow(k, value: files.map { $0 == 0 ? "None" : $0 == 1 ? "1 file" : "\($0) files" }, small: true)
                if a + d > 0 { r.after = MChangeCount(added: a, removed: d) }
                put(r, left, y, inner, h)
            case .context(let k, let part):
                h = 28
                guard y + h <= floor else { break }
                let r = MPropertyRow(k, value: part.map { "\(Int(($0 * 100).rounded()))% left" }, small: true)
                if let part { r.lead = Self.bar(CGFloat(part), wants: part < 0.25) }
                put(r, left, y, inner, h)
            case .picture, .share, .drawings, .days: h = 0
            }
            y += h
        }
    }

    private func question(_ why: String, _ command: String?, _ answers: Bool, _ x: CGFloat, _ top: CGFloat, _ floor: CGFloat) -> CGFloat {
        var y = top
        let w = MWords(why, font: DT.font(.body))
        w.maxLines = 3
        let wh = w.size(within: text).height
        put(w, x, y, text, wh)
        y += wh + DT.Space.s8
        var whole = command != nil
        if let command {
            let code = MCodeBlock([(command, .plain)])
            code.ground = DT.pop
            code.canSelect = false
            code.breaksWords = false
            let full = code.height(within: text), most = max(MCodeBlock.line + DT.Space.s16, min(full, floor - y - DT.Size.control - DT.Space.s8 - 28 * 4))
            whole = full <= most
            code.clipsToBounds = true
            put(code, x, y, text, min(full, most))
            y += min(full, most) + DT.Space.s8
        }
        showsWholeCommand = whole
        // One that can't be read in full, or answered from here, is opened.
        let may = answers && whole
        let first = MButton(may ? "Allow once" : "Open", style: .primary) { [weak self] in self?.onAct?(may ? .allow : .open) }
        var bx = x
        for b in may ? [first, MButton("Deny", style: .ghost) { [weak self] in self?.onAct?(.deny) }] : [first] {
            let s = b.intrinsicContentSize
            put(b, bx, y, s.width, s.height)
            bx += s.width + DT.Space.s4
        }
        return y + DT.Size.control - top
    }

    private func centred() {
        var parts: [(NSView, NSSize, CGFloat)] = []
        for b in blocks {
            switch b {
            case .picture(let icon, let large, let name, let about):
                let z: CGFloat = large ? 44 : 32
                parts.append((ArtIcon(icon, size: z, tint: DT.ink), NSSize(width: z, height: z), 0))
                let n = MWords(name, font: DT.font(.headline, .semibold), align: .center), a = MWords(about, font: DT.font(.footnote), color: DT.ink3, align: .center, balanced: true)
                a.maxWidth = min(300, text)
                parts.append((n, NSSize(width: text, height: 20), DT.Space.s12))
                if !about.isEmpty { parts.append((a, NSSize(width: min(300, text), height: a.intrinsicContentSize.height), DT.Space.s4)) }
            case .share(let a, let plan):
                let v = PaletteShare(a, plan: plan)
                let first = parts.count <= 3
                parts.append((v, NSSize(width: 264, height: DT.Size.row), first ? DT.Space.s24 : 0))
            case .drawings(let d):
                let v = NSView(), w = CGFloat(d.count) * 40 - DT.Space.s8
                for (i, n) in d.enumerated() { let m = MProjectMark(n, size: .tile); m.frame = NSRect(x: CGFloat(i) * 40, y: 0, width: 32, height: 32); v.addSubview(m) }
                parts.append((v, NSSize(width: w, height: 32), DT.Space.s24))
            case .days(let d): parts.append((PaletteDays(d), PaletteDays.size, DT.Space.s24))
            default: break
            }
        }
        while parts.count > 3, parts.reduce(0, { $0 + $1.1.height + $1.2 }) > bounds.height - DT.Space.s32 { parts.removeLast() }
        var y = ((bounds.height - parts.reduce(0) { $0 + $1.1.height + $1.2 }) / 2).rounded()
        for (v, s, gap) in parts {
            y += gap
            put(v, ((bounds.width - s.width) / 2).rounded(), y, s.width, s.height)
            y += s.height
        }
    }

    static func mark(_ l: PaletteBlock.Lead, _ z: CGFloat) -> NSView {
        switch l {
        case .lantern(let s): return LanternView(s, size: 18)
        case .sign(let s): return MSign(s)
        case .drawing(let d): return MProjectMark(d, size: .line)
        case .icon(let n): return ArtIcon(n, size: 16, tint: DT.ink3)
        case .account(let a): return ring(a, z)
        }
    }
    static func ring(_ a: PaletteAccount, _ z: CGFloat) -> NSView {
        // Nothing is known about its usage: the crest alone.
        if a.used == nil, a.usable { return CrestView(a.crest, size: (z * 0.8).rounded(), label: a.account.displayName) }
        return AccountRing(a.crest, name: a.account.displayName, used: CGFloat(a.used ?? 0), tight: a.left.map { 1 - CGFloat($0) / 100 }, standing: a.standing, size: z)
    }
    static func bar(_ part: CGFloat, wants: Bool) -> NSView {
        let b = PaletteBar(part, wants: wants)
        b.frame.size = b.intrinsicContentSize
        return b
    }
}

/// A ticked bar of 84 in a line of facts.
@MainActor private final class PaletteBar: NSView {
    private let bar: MTickedBar
    init(_ part: CGFloat, wants: Bool) { bar = MTickedBar(part, word: "left", ticks: 14, wants: wants); super.init(frame: .zero); addSubview(bar) }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: 84, height: 12) }
    override func layout() { super.layout(); bar.frame = bounds }
}

/// Usage and Accounts in small: an account, how much it has left or its plan.
@MainActor private final class PaletteShare: NSView {
    private let a: PaletteAccount, plan: Bool
    init(_ a: PaletteAccount, plan: Bool) {
        self.a = a; self.plan = plan
        super.init(frame: .zero)
        let r = PalettePreview.ring(a, 20), s = r.intrinsicContentSize
        r.frame = NSRect(x: (20 - s.width) / 2, y: (DT.Size.row - s.height) / 2, width: s.width, height: s.height)
        addSubview(r)
        setAccessibilityElement(true); setAccessibilityRole(.staticText); setAccessibilityLabel("\(a.account.displayName), \(end)")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    private var end: String { a.standing == .loggedOut ? "Logged out" : plan ? a.plan : a.percent ?? "Not known" }
    override func draw(_ dirtyRect: NSRect) {
        let h = bounds.height, last: CGFloat = 68, bar: CGFloat = plan ? 0 : 84 + DT.Space.s8
        MDraw.words(a.account.displayName, in: NSRect(x: 28, y: 0, width: bounds.width - 28 - last - bar, height: h), font: DT.font(.body), color: DT.ink)
        if !plan { MTickedBar.paint(CGFloat(a.standing == .loggedOut ? 0 : a.used ?? 0), ticks: 14, in: NSRect(x: bounds.width - last - bar, y: (h - 12) / 2, width: 84, height: 12), ofPlan: true) }
        MDraw.words(end, in: NSRect(x: bounds.width - last, y: 0, width: last, height: h), font: DT.tabular(.footnote), color: DT.ink3, align: .right)
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

/// Activity in small: a square a day, a column a week, in ink.
@MainActor private final class PaletteDays: NSView {
    private static let z: CGFloat = 12, gap: CGFloat = 3
    static let size = NSSize(width: 14 * (z + gap) - gap, height: 7 * (z + gap) - gap)
    private let days: [Int]
    init(_ d: [Int]) { days = d; super.init(frame: .zero); setAccessibilityElement(false) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        for (i, l) in days.enumerated() {
            (l == 0 ? DT.press : l == 1 ? DT.ink4 : l == 2 ? DT.ink3.blended(withFraction: 0.4, of: DT.ink4) ?? DT.ink3 : l == 3 ? DT.ink2 : DT.ink).setFill()
            MDraw.rounded(NSRect(x: CGFloat(i / 7) * (Self.z + Self.gap), y: CGFloat(i % 7) * (Self.z + Self.gap), width: Self.z, height: Self.z), Self.gap).fill()
        }
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

/// What a session did last, in the terminal's own hand: no frame, straight on the ground.
@MainActor final class PaletteLines: NSView {
    private let lines: [PaletteBlock.Line]
    private static let high: CGFloat = 18, indent: CGFloat = 18
    private var broken: (width: CGFloat, rows: [[String]])?

    init(_ l: [PaletteBlock.Line]) {
        lines = l
        super.init(frame: .zero)
        setAccessibilityElement(true); setAccessibilityRole(.staticText)
        setAccessibilityLabel(l.map { [$0.verb, $0.text].compactMap { $0 }.joined(separator: " ") }.joined(separator: ". "))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func rows(_ width: CGFloat) -> [[String]] {
        if let broken, broken.width == width { return broken.rows }
        let f = DT.font(.mono), out = lines.map { l -> [String] in
            guard l.wraps else { return [l.text] }
            let all = MWords.wrap(l.text, f, width - Self.indent)
            return all.count <= 3 ? all : Array(all.prefix(2)) + [all[2...].joined(separator: " ")]
        }
        broken = (width, out)
        return out
    }
    func height(within w: CGFloat) -> CGFloat { rows(w).reduce(0) { $0 + CGFloat($1.count) * Self.high } }

    override func draw(_ dirtyRect: NSRect) {
        let f = DT.font(.mono), w = bounds.width
        var y: CGFloat = 0
        for (l, r) in zip(lines, rows(w)) {
            switch l.mark {
            case .none: break
            case .dot: DT.ink4.setFill(); NSBezierPath(ovalIn: NSRect(x: 0, y: y + (Self.high - 7) / 2, width: 7, height: 7)).fill()
            case .you: MDraw.words("❯", in: NSRect(x: 0, y: y, width: Self.indent, height: Self.high), font: f, color: DT.ink3, line: Self.high)
            case .shell: MDraw.words("$", in: NSRect(x: 0, y: y, width: Self.indent, height: Self.high), font: f, color: DT.ink3, line: Self.high)
            }
            for t in r {
                var x = Self.indent
                let count = l.added + l.removed > 0 ? ceil(MChangeCount.width(l.added, l.removed)) + DT.Space.s8 : 0
                if let v = l.verb { x += ceil(MDraw.words(v + " ", in: NSRect(x: x, y: y, width: w - x, height: Self.high), font: f, color: DT.ink, line: Self.high)) }
                let used = MDraw.words(t, in: NSRect(x: x, y: y, width: max(0, w - x - count), height: Self.high), font: f, color: l.strong ? DT.ink : DT.ink2, line: Self.high)
                if count > 0 { MChangeCount.paint(l.added, l.removed, in: NSRect(x: x + ceil(used) + DT.Space.s8, y: y, width: count, height: Self.high)) }
                y += Self.high
            }
        }
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

// MARK: - What it says

@MainActor enum PaletteSays {
    /// Claude's words without the marks of a document, in one piece.
    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    static func steps(_ f: PaletteFacts, most: Int, said: Bool = true) -> [PaletteBlock.Line] {
        let room = said && f.said != nil ? most - 1 : most
        var out = f.steps.suffix(room).map { s -> PaletteBlock.Line in
            let cut = s.words.firstIndex(of: " ")
            return .init(mark: .dot, verb: cut.map { String(s.words[..<$0]) } ?? s.words, text: cut.map { String(s.words[s.words.index(after: $0)...]) } ?? "", added: s.added, removed: s.removed)
        }
        if said, let w = f.said { out.append(.init(text: plain(String(w.prefix(600))), wraps: true)) }
        return out
    }
    static func account(_ a: Account?, _ src: PaletteSource) -> PaletteAccount? { a.flatMap { a in src.accountFaces.first { $0.account.id == a.id } } }

    static func about(_ e: PaletteEntry, _ src: PaletteSource, small: Bool) -> [PaletteBlock] {
        switch e.kind {
        case .session(let s): return session(s, src, small)
        case .project(let p): return project(p, src)
        case .served(let s):
            return [.title(s.name, lead: .sign(s.isUp ? .up : .bad)), .lines([.init(mark: .shell, text: LauncherFormat.oneLine(s.command), wraps: true, strong: true)]),
                    .fact("Project", SessionStore.projectName(s.project), lead: .drawing(src.drawing(s.project))), .fact("Address", s.address ?? "None"),
                    .fact(s.isUp ? "Up for" : "Stopped", s.isUp ? e.end : nil), .fact("Started by", s.starter == .claude ? "Claude, in \(s.sessionName)" : s.sessionName)]
        case .past(let s):
            let f = src.facts(s), a = account(s.account, src)
            var out: [PaletteBlock] = [.title(e.name, lead: .lantern(.seen))]
            var lines: [PaletteBlock.Line] = []
            if let p = s.lastPrompt ?? s.firstPrompt { lines.append(.init(mark: .you, text: LauncherFormat.oneLine(p), wraps: true, strong: true)) }
            if let f { lines += steps(f, most: small ? 2 : 4) }
            if !lines.isEmpty { out.append(.lines(lines)) }
            out += [.fact("Project", SessionStore.projectName(GitWorktree.projectKey(for: s.cwd)), lead: .drawing(src.drawing(GitWorktree.projectKey(for: s.cwd)))),
                    .fact("Account", s.account.displayName, lead: a.map { .account($0) }), .fact("Last at work", LauncherFormat.relative(s.modified)), .fact("Ended with", f?.ended), .context("Context", f?.context)]
            if s.isLive, src.data.tabId(forClaudeSession: s.sessionId) == nil { out.append(.words("This session runs somewhere else right now, so it can’t be continued here as well.")) }
            return out
        case .outside(let o):
            let w = o.isBackground ? "It runs in the background. Opened here it goes on where it is." :
                o.ended ? "It ended \(PalettePage.whereabouts(o)). Continued here it goes on from where it stopped." :
                "It runs \(PalettePage.whereabouts(o)). \(AppName.shown) can see that it is there, not what it says."
            return [.title(e.name, lead: .lantern(o.lantern)), .words(w),
                    .fact("Project", SessionStore.projectName(GitWorktree.projectKey(for: o.cwd)), lead: .drawing(src.drawing(GitWorktree.projectKey(for: o.cwd)))),
                    .fact("Account", o.account.displayName, lead: account(o.account, src).map { .account($0) }), .fact(o.ended ? "Ended" : "Since", e.end)]
        case .command(let r): return command(r, src)
        case .setting(let s):
            return [.title(s.name, lead: nil)] + (s.help.isEmpty ? [] : [.words(s.help)]) + (s.now.isEmpty ? [] : [.fact("Now", s.now)]) + (s.sub == nil ? [.fact("On page", s.page)] : [])
        case .ask(let t, let p):
            return [.title("Start a session with it", lead: nil), .words("Opens a new session in \(SessionStore.projectName(p)) and sends this as the first message. You choose the account next."),
                    .lines([.init(mark: .you, text: t, wraps: true, strong: true)])]
        case .issue(let i, let f):
            var out: [PaletteBlock] = [.title(i.title, lead: nil), .words(i.body.isEmpty ? "The issue has no text." : String(plain(i.body).prefix(small ? 300 : 600)))]
            out += [.fact("Issue", "#\(i.ref.number)", note: "\(i.ref.owner)/\(i.ref.repo)"), .fact("Labels", i.labels.isEmpty ? "None" : i.labels.joined(separator: ", "))]
            if let f { out.append(.fact("Project", SessionStore.projectName(f), lead: .drawing(src.drawing(f)))) } else { out.append(.words("No project here has this repository. Choose the folder it is cloned in.")) }
            return out
        case .note: return [.title(e.name, lead: nil), .words(e.sub)]
        case .create(let n):
            return [.picture("cmd-new-project", large: true, name: "New project", about: n.isEmpty ? "A folder, a repository and a first message." : "Starts one called “\(n)”: a folder, a repository and a first message.")]
        case .choose: return [.picture("cmd-open-folder", large: true, name: "Choose folder", about: "Any folder on this Mac. You choose the account next.")]
        case .more(let g): return [.picture("search", large: false, name: e.name, about: "Everything in \(g) that fits.")]
        }
    }

    private static func session(_ s: PaletteSession, _ src: PaletteSource, _ small: Bool) -> [PaletteBlock] {
        let f = src.facts(s.face.id), asks = s.face.state == .needs
        if s.face.isShell {
            return [.title(s.face.title, lead: .sign(.shell)), .fact("Project", SessionStore.projectName(s.project), lead: .drawing(src.drawing(s.project))),
                    .fact("Folder", Fmt.shortPath(s.cwd), mono: true), branch(s.cwd, src, f.branch), .fact("Open for", s.face.age())]
        }
        var out: [PaletteBlock] = [.title(s.face.title, lead: .lantern(LanternState(rawValue: s.face.state.rawValue) ?? .idle))]
        let lines = steps(f, most: asks ? 3 : 5)
        if !lines.isEmpty { out.append(.lines(lines)) }
        if asks {
            out.append(.question(s.face.line, command: f.asked, answers: Commands.hooks.answer != nil && f.asked != nil))
        } else { out.append(.fact("Now", s.face.line)) }
        out += [branch(s.cwd, src, f.branch), .fact("Account", s.account?.displayName, lead: account(s.account, src).map { .account($0) }),
                .changes("Changes", files: f.files, added: f.added, removed: f.removed), .context("Context", f.context)]
        return out
    }

    /// The branch in a folder; outside a repository that is said, not left empty.
    private static func branch(_ folder: String, _ src: PaletteSource, _ known: String? = nil) -> PaletteBlock {
        if let known { return .fact("Branch", known, mono: true) }
        let git = src.git(folder), head = git ?? nil
        // git may not have looked: then nothing is known about it, and it is not "no repository"
        let waits = git != nil && head == nil && GitTrust.wait(folder) != nil
        return .fact("Branch", head?.displayBranch ?? (git == nil ? "Looking" : waits ? "Git waits until you trust it" : "Not a git repository"), mono: head != nil)
    }

    private static func project(_ p: String, _ src: PaletteSource) -> [PaletteBlock] {
        let all = src.accountFaces, git = src.git(p)
        var out: [PaletteBlock] = [.big(drawing: src.drawing(p), name: SessionStore.projectName(p), about: Fmt.shortPath(p))]
        let head = git ?? nil, waits = git != nil && head == nil && GitTrust.wait(p) != nil
        out.append(branch(p, src))
        if !all.isEmpty {
            let a = all[PalettePick.account(for: p, all, last: src.data.lastAccount(for: p))]
            out.append(.fact("Runs on", a.account.displayName, note: a.note, lead: .account(a)))
        }
        if git == nil { out.append(.fact("Changes", "Looking")) } else if !waits { out.append(.changes("Changes", files: head?.changes ?? 0, added: 0, removed: 0)) }
        let up = src.served.filter { $0.project == p }
        if !up.isEmpty {
            out.append(.label("Running now"))
            out += up.map { .row($0.name, lead: .sign($0.isUp ? .up : .bad), end: $0.address ?? "") }
        }
        func rank(_ s: PaletteSession) -> Int { switch s.face.state { case .needs: return 0; case .stopped: return 1; case .working: return 2; case .done: return 3; default: return 4 } }
        let mine = src.sessions.filter { $0.project == p && !$0.face.isShell }.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        out.append(.label(mine.isEmpty ? "No sessions open" : "Sessions"))
        out += mine.isEmpty ? [.words("⌘↩ starts one, ⌘R shows the past ones.")] : mine.map { .row($0.face.title, lead: .lantern(LanternState(rawValue: $0.face.state.rawValue) ?? .idle), end: $0.face.age()) }
        return out
    }

    private static func command(_ r: Commands.Row, _ src: PaletteSource) -> [PaletteBlock] {
        let name = r.title.replacingOccurrences(of: "…", with: "")
        var about = r.why ?? PalettePage.says[r.id] ?? (r.id.page != nil ? "Opens in the side panel" : r.detail.map { "For “\($0)”" } ?? "")
        if !about.isEmpty, !about.hasSuffix(".") { about += "." }
        var out: [PaletteBlock] = [.picture(r.picture ?? r.icon, large: r.picture != nil, name: name, about: about)]
        switch r.id {
        case .usage: out += src.accountFaces.map { .share($0, plan: false) }
        case .accounts: out += src.accountFaces.map { .share($0, plan: true) }
        case .activity: if let d = src.shades(), !d.isEmpty { out.append(.days(d)) }
        case .newProject: out.append(.drawings(src.projects.prefix(5).map(src.drawing)))
        default: break
        }
        return out
    }
}
