import AppKit

// Commands as rows: a session's, a project's and the terminal's menu, and everything ⌘K can run. Names, icons, keys and
// reasons come from the list (Commands.swift); only which ones, and in what order, is decided here.

extension Commands {
    struct Row: Identifiable {
        let id: ID
        let title: String
        let icon: String
        /// The large drawing for ⌘K.
        let picture: String?
        /// "⇧⌘D".
        let key: String?
        /// What it is about, for ⌘K's second line: the session, the project, "Side panel".
        let detail: String?
        /// Why it can't be used now. A menu shows it as the tooltip, ⌘K as the second line.
        let why: String?
        let isOn: Bool
        let destroys: Bool
        /// Other words that find it.
        let words: String
        let choices: [Choice]
        let scope: Scope

        var isEnabled: Bool { why == nil }
        @MainActor func run() { Commands.run(id, on: scope) }
        @MainActor func run(_ choice: Choice) { Commands.run(choice, on: scope) }
    }

    enum Entry {
        case row(Row)
        case separator
        case header(String)
        var row: Row? { if case .row(let r) = self { return r }; return nil }
    }

    /// nil: there is no such command as things stand.
    static func row(_ id: ID, _ scope: Scope, _ f: Facts, detail: String? = nil) -> Row? {
        let c = self[id]
        guard c.exists?(f) ?? true else { return nil }
        return Row(id: id, title: title(id, f), icon: c.icon, picture: c.picture, key: c.key?.label, detail: detail, why: why(id, f), isOn: c.isOn?(f) ?? false,
                   destroys: c.destroys, words: c.words, choices: c.choices?(f) ?? [], scope: scope)
    }

    /// Groups of commands, with a line between two that have something in them.
    private static func entries(_ groups: [[ID]], _ scope: Scope, _ f: Facts) -> [Entry] {
        var out: [Entry] = []
        for g in groups {
            let rows = g.compactMap { row($0, scope, f) }
            if rows.isEmpty { continue }
            if !out.isEmpty { out.append(.separator) }
            out += rows.map(Entry.row)
        }
        return out
    }

    // MARK: Menus

    /// A session's menu: right-click and "…" on its row, or, with `inPane`, the "…" in its own header.
    static func forSession(_ id: UUID, inPane: Bool = false, from: NSView? = nil) -> [Entry] {
        let scope = Scope(session: id, from: from)
        return session(scope, facts(scope), inPane: inPane)
    }

    static func session(_ scope: Scope, _ f: Facts, inPane: Bool) -> [Entry] {
        guard let s = f.session else { return [] }
        var first: [ID] = inPane ? [] : [.open]
        if s.asking { first += [.allowOnce, .deny] }
        if s.resumable { first.append(.resume) }
        if s.working { first.append(.stop) }
        if (s.changes ?? 0) > 0 { first.append(.pageChanges) }
        first += [.splitRight, .splitDown]
        if inPane, f.panes > 1 { first.append(.closePane) }
        var middle: [ID] = [.rename]
        if s.isClaude, f.accounts.count > 1 { middle.append(.otherAccount) }
        if s.branch != nil { middle.append(.copyBranch) }
        if s.isClaude { middle += [.markSeen, .fullSpeed] }
        if !s.isClaude { middle.append(.newShell) }
        return entries([first, middle, [.project, .showInFinder, .removeWorktree], [.close]], scope, f)
    }

    /// A project's menu: right-click and "…" on its row, and, with `onPage`, the "…" on its page.
    static func forProject(_ path: String, onPage: Bool = false, from: NSView? = nil) -> [Entry] {
        let scope = Scope(project: path, from: from)
        return project(scope, facts(scope), onPage: onPage)
    }

    /// Its page has the pin beside the name: once is enough.
    static func project(_ scope: Scope, _ f: Facts, onPage: Bool) -> [Entry] {
        guard let p = f.project else { return [] }
        if p.missing { return entries([[.locate, .copyPath], (onPage ? [] : [.pin]) + [.rename], [.removeProject]], scope, f) }
        return entries([(onPage ? [] : [.open]) + [.newSession, .continueLast, .pastSessions, .newShell], (onPage ? [] : [.pin]) + [.rename, .sortProjects], [.showInFinder, .copyPath], [.removeProject]], scope, f)
    }

    /// Right-click in a session's terminal.
    static func forTerminal(_ id: UUID, from: NSView? = nil) -> [Entry] {
        let scope = Scope(session: id, from: from), f = facts(scope)
        return entries([[.copy, .paste], [.find, .clear], [.splitRight, .splitDown, .closePane]], scope, f)
    }

    // MARK: ⌘K

    /// What ⌘K finds that is a command, about the session behind it. The ones that can't be used now are there too, with
    /// their reason, after the others: typing a command's name never finds nothing. With an empty field show
    /// `paletteStart` only.
    static func forPalette() -> [Row] {
        let scope = Scope(fromPalette: true)
        return palette(scope, facts(scope))
    }

    static let paletteStart: [ID] = [.newSession, .newProject, .usage, .activity, .accounts, .theme, .settings, .firstSteps]

    static func palette(_ scope: Scope, _ f: Facts) -> [Row] {
        // Not in there: ⌘K itself, what only works on the text you are in, and going to a session (they are rows).
        let mine: Set<ID> = [.rename, .close, .splitRight, .splitDown, .closePane, .stop, .otherAccount, .commit, .commitAndPush, .push, .clear, .find,
                             .resume, .copyBranch, .fullSpeed, .markSeen, .removeWorktree]
        let project: Set<ID> = [.rename, .project, .continueLast, .pastSessions, .pin, .showInFinder, .copyPath, .newShell]
        let left: Set<ID> = [.removeProject, .palette, .findNext, .findPrevious, .open, .allowOnce, .deny, .locate, .minimize, .zoom, .bringAllToFront, .hide, .hideOthers,
                             .showAll, .closeWindow]
        let rows = all.compactMap { c -> Row? in
            if left.contains(c.id) || c.id.jump != nil || typed.contains(c.id) { return nil }
            let about = mine.contains(c.id) && (f.session != nil || c.id != .rename) ? f.session?.title : project.contains(c.id) ? f.project.map { SessionStore.projectName($0.path) }
                : c.id.page != nil ? "Side panel" : nil
            return row(c.id, scope, f, detail: about)
        }
        return rows.filter(\.isEnabled) + rows.filter { !$0.isEnabled }
    }

    private static let typed: Set<ID> = [.undo, .redo, .cut, .copy, .paste, .selectAll]

    // MARK: As a menu

    /// Opens rows as a menu from a control. A row with choices opens them as a second menu in the same place.
    @discardableResult
    static func present(_ entries: [Entry], from view: NSView, alignTrailing: Bool = false, width: CGFloat = DT.Size.row * 9, onDismiss: (() -> Void)? = nil) -> Bool {
        guard !entries.isEmpty else { return false }
        return MMenu(items(entries, from: view, alignTrailing: alignTrailing), width: width).present(from: view, alignTrailing: alignTrailing, onDismiss: onDismiss) != nil
    }

    static func items(_ entries: [Entry], from view: NSView, alignTrailing: Bool = false) -> [MMenu.Item] {
        entries.map { e in
            switch e {
            case .separator: return .separator
            case .header(let t): return .header(t)
            case .row(let r):
                let m = MMenuRow(r.title, shortcut: r.key, checked: r.isOn, destructive: r.destroys, enabled: r.isEnabled) { [weak view] in
                    guard !r.choices.isEmpty, let view else { r.run(); return }
                    choose(r, from: view, alignTrailing: alignTrailing)
                }
                if !r.isOn { m.leading = .view(MMenuRow.picture(r.icon, enabled: r.isEnabled)) }
                if Look.paper, !r.choices.isEmpty { m.more = { choices(r) } }
                explain(m, r.why)
                return .row(m)
            }
        }
    }

    private static func choose(_ r: Row, from view: NSView, alignTrailing: Bool) { choices(r).present(from: view, alignTrailing: alignTrailing) }

    private static func choices(_ r: Row) -> MMenu {
        let rows: [MMenu.Item] = r.choices.map { c in
            let m = MMenuRow(c.title, checked: c.isOn, enabled: c.why == nil) { r.run(c) }
            // the chosen one keeps its picture where the tick stands at the end
            if !c.isOn || Look.paper {
                if let a = c.account { m.leading = .avatar(a) } else if let icon = c.icon { m.leading = .view(MMenuRow.picture(icon, enabled: c.why == nil)) }
            }
            // An account that can't be used is worth a glance, not a wait.
            if let why = c.why { m.detail = why }
            explain(m, c.why)
            return .row(m)
        }
        return MMenu([.header(r.title.replacingOccurrences(of: "…", with: ""))] + rows, width: DT.Size.row * 10)
    }

    private static func explain(_ m: MMenuRow, _ why: String?) {
        guard let why else { return }
        m.toolTip = why
        m.setAccessibilityHelp(why)
    }
}
