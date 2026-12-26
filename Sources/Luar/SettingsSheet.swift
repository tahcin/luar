import AppKit
import Combine

// Settings in the new look (sheets.js, `defs.settings`): the list of pages with its search on the left; on the right the
// page's painted strip, which shows what is set now, and its rows. What the rows are is in SettingsList, how they look in
// SettingsRows and SettingsConfig, what they know in SettingsFacts.
//
//   wc.showSettings(.appearance, row: "backdrop", from: view)     opens there, with that row lit for a moment
//
// It is as high as its page needs, 520 to 664; the top edge and the list never move. Nothing runs while it is closed;
// while it is open only the Performance page has a clock.

@MainActor
final class SettingsSheet: SheetPage {
    let pageId = "settings"
    let title = "Settings"
    let viewController = NSViewController()
    let env: MainPageEnvironment
    private(set) var now: SettingsFacts
    private(set) var tab: SettingsTab
    private var visible = false
    private var built = false
    private var pending = false, wantsNew = false
    private var observers: [NSObjectProtocol] = []
    private var awakeSink: AnyCancellable?

    /// Pictures and checks: shown instead of what there is.
    static var sample: SettingsFacts?
    private static let tabKey = "settings.lastSection"

    // The parts on screen
    private let root = Root()
    private let side = Side()
    private var find = MSearchField(placeholder: "Search")
    private let heading = MWords("Settings", font: DT.font(.headline, .semibold))
    private let list = SettingsScroll()
    private var listRows: [NSView] = []
    private let scroll = SettingsScroll()
    private let doc = Flat()
    private var leaf: SettingsLeaf?
    private let turn = SettingsTurn()
    private lazy var ahead = SettingsAhead(in: doc)
    /// Under the row of the page that is open; it goes along to the next.
    private let mark = MLayerView(fill: DT.Wash.selected.color)
    private let bar = Bar()
    private let close = MSheet.closeButton()

    // Search
    private struct Hit { var tab: SettingsTab, row: String?, name: String, sub: String, marks: [NSRange] = [], config: (group: String, title: String)? = nil }
    private var hits: [Hit] = []
    private var hit = 0
    private var query: String { find.stringValue.trimmingCharacters(in: .whitespaces) }

    // Claude Code config
    private var chosenAccount: String?
    var configAccount: String? { chosenAccount.flatMap { c in now.accounts.contains { $0.id == c } ? c : nil } ?? now.defaultAccount ?? now.accounts.first?.id }
    private(set) var openInConfig: (group: String, title: String)?

    static let width: CGFloat = 920, sideWidth: CGFloat = 216, stripHeight: CGFloat = 160, barHeight: CGFloat = 44
    static let most: CGFloat = 664
    var sheetWidth: CGFloat { Self.width }
    var sheetPlace: MSheet.Place { .steady(Self.most) }
    func sheetHeight(_ most: CGFloat) -> CGFloat {
        build()
        // One height for every page: the window behind a page must not move when you go to the next.
        return min(most, Self.most)
    }
    /// How wide a row is.
    var columnWidth: CGFloat { max(200, (scroll.bounds.width > 0 ? scroll.bounds.width : Self.width - Self.sideWidth) - DT.Space.s32 * 2) }

    /// `quick`: to look through the list, not to be shown.
    init(env: MainPageEnvironment, tab: SettingsTab? = nil, quick: Bool = false) {
        self.env = env
        now = Self.sample ?? .collect(env, quick: quick)
        self.tab = tab ?? UserDefaults.standard.string(forKey: Self.tabKey).flatMap(SettingsTab.init(section:)) ?? .general
        viewController.view = root
        root.page = self
        // the page just left is the one most often gone back to
        turn.onGone = { [weak self] l in if let self, self.visible, self.built { self.ahead.keep(l) } }
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    var isKept = false { didSet { if oldValue, !isKept, !visible { takeApart() } } }

    func setVisible(_ visible: Bool) {
        guard visible != self.visible else { return }
        self.visible = visible
        guard visible else {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            awakeSink = nil
            SettingsMiniature.forget()
            SettingsStoryRow.forget()
            // The rows' entries read the page, and the page holds its rows: neither would ever go. Taken apart once the
            // sheet is off the screen (4.8 MB were kept for every opening).
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { if !self.isKept { self.takeApart() } } }
            return
        }
        // back from a sheet that was opened from here: as it was left, with what has changed meanwhile
        if isKept, built { refresh() }
        build()
        if let leaf, !leaf.isWhole { makeRest(of: leaf, after: 0.012) }
        watch()
        SettingsMiniature.begin(SettingsCards.pictures(columnWidth, scale: root.window?.backingScaleFactor ?? 2, dark: root.effectiveAppearance.isDarkArt))
        SettingsLinks.load { [weak self] in self?.refresh() }
        SettingsFonts.load { [weak self] in self?.refresh() }
        NoticePermission.look { [weak self] _ in self?.refresh() }
        if tab == .config { readConfig() }
        if tab == .story { looked() }
        if tab == .advanced { readSignature(); askMicrophone() }
        (MFocus.overlayHost(of: root) as? MSheet)?.onEscape = { [weak self] in
            guard let self, !self.query.isEmpty else { return false }
            self.clearSearch()
            return true
        }
        // Keys belong to the page from the start: letters go to the search, arrows through the list.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { if let self, self.visible, let w = self.root.window, !(w.firstResponder is NSTextView) { w.makeFirstResponder(self.root) } }
        }
    }

    // MARK: Following what changes

    private func watch() {
        let nc = NotificationCenter.default
        for n in [Notification.Name.settingsChanged, .terminalFontChanged, AccountPrefs.didChange, DataSpine.didChange, ProjectOrderBook.didChange, NoticePermission.didChange] {
            observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] note in
                let size = note.userInfo?["key"] as? String == LuarSettings.Key.uiTextSize.rawValue
                MainActor.assumeIsolated { if size { self?.wantsNew = true }; self?.changed() }
            })
        }
        // back from System Settings
        observers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { SettingsFacts.askAgain(); NoticePermission.look { _ in self?.refresh() }; if self?.tab == .config { self?.readConfig() }; if self?.tab == .advanced { self?.askMicrophone() } }
        })
        awakeSink = env.store.awake.objectWillChange.sink { [weak self] _ in MainActor.assumeIsolated { self?.changed() } }
    }

    /// Something was changed, here or elsewhere: look at everything again, once this turn is over.
    func changed() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.pending = false; self?.refresh() } }
    }

    func refresh() {
        guard built else { return }
        now = Self.sample ?? .collect(env)
        if wantsNew { wantsNew = false; rebuild(); return }
        leaf?.sync()
        accountsRow?.leading = .view(accountFace)
        tone()
        settle()
    }

    // MARK: Building

    private func build() {
        guard !built else { return }
        built = true
        root.subviews.forEach { $0.removeFromSuperview() }
        [side, scroll, bar, close].forEach(root.addSubview)
        side.subviews.forEach { $0.removeFromSuperview() }
        let words = find.stringValue
        find = MSearchField(placeholder: "Search", text: words)
        find.ground = DT.pop
        find.iconInset = DT.Space.s8 + DT.Space.s2
        find.field.setAccessibilityLabel("Search settings")
        find.onChange = { [weak self] _ in self?.hit = 0; self?.fillList() }
        find.onSubmit = { [weak self] _ in self?.openHit() }
        find.onMove = { [weak self] d in self?.move(d) ?? false }
        heading.font = DT.font(.headline, .semibold)
        [heading, find, list].forEach(side.addSubview)
        turn.stop()
        ahead.clear()
        doc.subviews.forEach { $0.removeFromSuperview() }
        let new = SettingsLeaf(tab, self, later: growsOpen)
        growsOpen = false
        leaf = new
        doc.addSubview(new)
        new.isOpen = true
        scroll.documentView = doc
        scroll.onScroll = { [weak self] in self?.scrolled() }
        bar.alphaValue = 0
        bar.show(tab)
        layoutPage()
        fillList()
        tone()
    }
    private func takeApart() {
        guard !visible, built else { return }
        turn.stop()
        ahead.clear()
        leaf?.removeFromSuperview()
        leaf?.empty()
        leaf = nil
        built = false
    }
    private func rebuild() {
        // the row that was changed stays where it was: another text size makes the page a little longer or shorter
        let was = scroll.contentView.bounds.minY, high = scroll.documentView?.frame.height ?? 0
        built = false
        build()
        layout()
        settle()
        if was > 0, high > 0 { scroll(to: (was * (scroll.documentView?.frame.height ?? high) / high).rounded()) }
    }

    // MARK: Where everything stands

    private func layoutPage() {
        guard let leaf else { return }
        let w = max(1, scroll.bounds.width), room = scroll.bounds.height
        var h = leaf.place(w)
        // a page that is there but for a hair of the air under it doesn't scroll by that hair
        if h > room, h - DT.Space.s8 <= room { h = room }
        leaf.frame = NSRect(x: 0, y: 0, width: w, height: h)
        doc.frame = leaf.frame
        scrolled()
    }

    fileprivate func layout() {
        guard built else { return }
        let b = root.bounds, z = DT.Size.iconButton
        // longer than the sheet: while the paper is still on its way to a lower page, the column reaches its foot
        side.frame = NSRect(x: 0, y: 0, width: Self.sideWidth, height: b.height)
        let head = heading.intrinsicContentSize.height, field = DT.Size.field
        heading.frame = NSRect(x: DT.Space.s16, y: DT.Space.s16, width: Self.sideWidth - DT.Space.s32, height: head)
        find.frame = NSRect(x: DT.Space.s8, y: heading.frame.maxY + DT.Space.s12, width: Self.sideWidth - DT.Space.s16, height: field)
        let y = find.frame.maxY + DT.Space.s8
        list.frame = NSRect(x: DT.Space.s8, y: y, width: Self.sideWidth - DT.Space.s16, height: max(0, b.height - y))
        layoutList()
        let page = NSRect(x: Self.sideWidth, y: 0, width: max(0, b.width - Self.sideWidth), height: b.height)
        if scroll.frame != page { turn.stop(); ahead.clear(); scroll.frame = page; layoutPage() }
        bar.frame = NSRect(x: page.minX, y: 0, width: page.width, height: Self.barHeight)
        close.frame = NSRect(x: b.width - DT.Space.s8 - z, y: DT.Space.s8, width: z, height: z)
    }

    /// Something is higher or lower than it was: the page is laid out again and the sheet follows.
    func settle() {
        layoutPage()
        guard let sheet = MFocus.overlayHost(of: root) as? MSheet, visible else { return }
        sheet.resize()
    }

    /// The strip scrolls away under a bar with the page's name; the close button lies on whichever is there.
    private func scrolled() {
        let y = scroll.contentView.bounds.minY, under = y > Self.stripHeight - Self.barHeight
        if !isTurning { turn.follow(y); if y > 0 { makeWhole() } }
        if under != (bar.alphaValue > 0) {
            bar.alphaValue = under ? 1 : 0
            if under, !isTurning { MMotion.appear(bar, duration: DT.Motion.fast) }
        }
        tone(under)
    }
    /// On the strip the button has a plate of the sheet's paper; on the bar it is as on every other sheet.
    private func tone(_ under: Bool? = nil) { close.onArt = !(under ?? (bar.alphaValue > 0)) }

    // MARK: Going somewhere

    func show(_ to: SettingsTab, row: String? = nil) {
        let all = SettingsTab.allCases, way = all.firstIndex(of: to)! - all.firstIndex(of: tab)!
        let searched = !query.isEmpty
        if searched { find.stringValue = "" }
        tab = to
        if Self.sample == nil { UserDefaults.standard.set(to.rawValue, forKey: Self.tabKey) }
        guard built else { return }
        now = Self.sample ?? .collect(env)
        guard way != 0, let old = leaf else { leaf?.fill(); fillList(); scroll.toTop(); settle(); return arrived(to, row) }
        // on a sheet nobody has seen yet the page is simply there
        let moves = root.layer?.presentation() != nil && MMotion.canAnimate(root)
        if let w = root.window, let r = w.firstResponder as? NSView, r.isDescendant(of: old) { w.makeFirstResponder(root) }
        // What is seen of the old page stays where it is. One that is still going comes back as it was left.
        old.offset = scroll.contentView.bounds.minY
        old.isOpen = false
        var left: Bar?
        if bar.alphaValue > 0 { left = Bar(); left?.frame = bar.frame; left?.show(old.tab) }
        if let left { left.wantsLayer = true; root.addSubview(left, positioned: .above, relativeTo: bar) }
        let back = turn.leaf(to), made = back ?? (openInConfig == nil ? ahead.take(to) : nil), new = made ?? SettingsLeaf(to, self, later: true)
        leaf = new
        isTurning = true
        if new.superview == nil { doc.addSubview(new) }
        new.alphaValue = 1
        if made != nil { new.sync() }
        // Nobody saw it coming: its rows are made a few at a time, each few in a turn of their own, while the mist still
        // lies over them. For somebody who comes for one of them they are all there at once.
        if !new.isWhole { if moves, row == nil { if !turn.isMoving { new.goOnShortly() }; makeRest(of: new, after: 0.012) } else { new.finish() } }
        new.isOpen = true
        bar.show(to)
        if searched { fillList() } else { choose(moves: moves) }
        layoutPage()
        scroll.toTop()
        if back != nil, new.offset > 0 { scroll(to: new.offset) }
        isTurning = false
        arrived(to, row)
        new.offset = scroll.contentView.bounds.minY
        if moves, let clock = root.layer {
            turn.go(from: old, bar: left, to: new, bar: bar, down: way > 0, in: scroll, clock: clock)
        } else { turn.stop(); left?.removeFromSuperview(); old.removeFromSuperview() }
    }
    private var isTurning = false
    /// The sheet grows out of something, and is as good as transparent at first: its first page is made a few rows at a time
    /// too, so that what still moves goes on. Said before it is presented.
    var growsOpen = false
    /// `wait`: what was just asked for is drawn first, in a turn without any of these.
    private func makeRest(of l: SettingsLeaf, after wait: Double = 0.004) {
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self, weak l] in
            MainActor.assumeIsolated {
                guard let self, let l, self.leaf === l, !l.isWhole else { return }
                l.goOnShortly()
                self.layoutPage()
                self.makeRest(of: l)
            }
        }
    }
    /// Somebody wants all of the page now.
    private func makeWhole() { if let leaf, !leaf.isWhole { leaf.finish(); layoutPage() } }
    private func arrived(_ to: SettingsTab, _ row: String?) {
        tone()
        if to == .config { readConfig() }
        if to == .story { looked() }
        if to == .advanced { readSignature(); askMicrophone() }
        NSAccessibility.post(element: root, notification: .layoutChanged)
        if let row { point(at: row) }
    }

    private func point(at id: String) {
        guard let r = rowViews.first(where: { $0.entry.id == id }) else { return }
        root.layoutSubtreeIfNeeded()
        if let c = r as? SettingsConfig, let open = openInConfig {
            guard let at = c.reveal(open.group, open.title) else { return }
            layoutPage()
            scroll.show(c.convert(at, to: scroll.documentView))
            c.flash(at)
            openInConfig = nil
            return
        }
        if let v = r as? SettingsStoryRow {
            // its beginning a little below the bar, however much it has to say; the newest is what one sees anyway
            v.unfold()
            guard v !== rowViews.first(where: { $0 is SettingsStoryRow }) else { return scroll.toTop() }
            scroll(to: r.frame.minY + Self.stripHeight - Self.barHeight - DT.Space.s24)
            return r.flash(v.topLine)
        }
        scroll.show(r.convert(r.bounds, to: scroll.documentView))
        r.flash()
    }

    func goTo(_ session: UUID) { Commands.run(.open, on: .init(session: session, fromPalette: true)) }
    func say(_ title: String, _ detail: String = "") { Toasts.show(Toast(title, detail), in: root.window) }

    func askReset(from v: NSView) {
        Ask.show(Question(title: "Reset every setting?", message: "Your accounts, sessions and Claude’s files stay as they are.", yes: "Reset settings"), from: v) { [weak self] _ in
            LuarSettings.resetEverything()
            self?.wantsNew = true
            self?.changed()
            self?.say("Settings are back to how they came")
        }
    }

    // MARK: Claude Code config

    func showConfig(_ account: String) { chosenAccount = account; openInConfig = nil; refresh(); readConfig() }
    func readConfig() {
        guard Self.sample == nil, let id = configAccount, let a = env.store.accounts.first(where: { $0.id == id }) else { return }
        AccountFiles.load(a) { [weak self] new in
            guard let self, new || self.tab == .config, self.visible else { return }
            self.refresh()
        }
    }
    private func looked() {
        AfterUpdate.looked()
        if let r = listRow(.story) as? MRow, !r.accessories.isEmpty { r.accessories = []; r.accessibilityText = r.title }
    }
    private func askMicrophone() { if Self.sample == nil { Microphone.look { [weak self] in self?.refresh() } } }
    private func readSignature() { if Self.sample == nil { SettingsSignature.read { [weak self] in self?.refresh() } } }

    // MARK: The list

    private var accountsRow: MRow?
    private var accountFace: NSView {
        now.accounts.first { $0.id == (now.startsOn ?? now.defaultAccount) }.map { SettingsLine.ring($0) } ?? ArtIcon("people", size: 16, tint: DT.ink3)
    }

    private func fillList() {
        let doc = list.documentView ?? Flat()
        list.documentView = doc
        doc.subviews.forEach { $0.removeFromSuperview() }
        doc.addSubview(mark)
        mark.isHidden = !query.isEmpty
        listRows = []
        accountsRow = nil
        if query.isEmpty {
            hits = []
            for t in SettingsTab.allCases {
                let r = MRow(t.name, leading: .symbol(t.icon)) { [weak self] in self?.show(t) }
                r.isOnMark = true
                if t == .story, AfterUpdate.isUnread, t != tab { r.accessories = [Unread()]; r.accessibilityText = "\(t.name), not looked at yet" }
                r.isSelected = t == tab
                r.isFocusable = true
                r.onMouseHover = { [weak self] _ in if let self { self.ahead.prepare(t, self, after: DT.Motion.tipGap / 2) } }
                listRows.append(r)
            }
            listRows.append(Rule())
            let r = MRow("Accounts", leading: .view(accountFace)) { [weak self] in self?.env.showPage?("accounts", nil) }
            r.accessories = [Onward()]
            r.isFocusable = true
            accountsRow = r
            listRows.append(r)
        } else {
            hits = search(query)
            hit = max(0, min(hit, hits.count - 1))
            for (i, h) in hits.enumerated() {
                let r = MRow(h.name, subtitle: h.sub, leading: .symbol(h.tab.icon)) { [weak self] in self?.hit = i; self?.openHit() }
                r.style = .double
                r.titleHits = h.marks
                r.isSelected = i == hit
                listRows.append(r)
            }
            if hits.isEmpty { listRows.append(Nothing(query) { [weak self] in self?.clearSearch() }) }
        }
        listRows.forEach(doc.addSubview)
        layoutList()
        list.toTop()
    }
    private func layoutList() {
        let w = list.bounds.width
        var y: CGFloat = 0
        for v in listRows {
            let h = v is Rule ? DT.Space.s16 + 1 : v.intrinsicContentSize.height
            // the rule's own room swallows the gap before it
            if v is Rule { y -= DT.Space.s2 }
            v.frame = NSRect(x: 0, y: y, width: w, height: h)
            y += h + (v is Rule ? 0 : DT.Space.s2)
        }
        if let at = pageRow { mark.frame = at.frame }
        list.documentView?.frame = NSRect(x: 0, y: 0, width: w, height: y + DT.Space.s12)
        list.fade()
    }

    private var pageRow: NSView? { query.isEmpty && listRows.count > SettingsTab.allCases.count ? listRows[SettingsTab.allCases.firstIndex(of: tab)!] : nil }
    /// Another page is open: its row is marked.
    private func choose(moves: Bool) {
        for (t, r) in zip(SettingsTab.allCases, listRows) { (r as? MRow)?.isSelected = t == tab }
        guard let at = pageRow else { return }
        if moves, !MMotion.reduceMotion { MMotion.slide(mark, to: at.frame, duration: DT.Motion.page) } else { if moves { MMotion.crossfade(mark, duration: DT.Motion.quick) }; mark.frame = at.frame }
    }

    private func clearSearch() { find.stringValue = ""; hit = 0; fillList() }
    private func openHit() {
        guard hits.indices.contains(hit) else { return }
        let h = hits[hit]
        openInConfig = h.config
        clearSearch()
        show(h.tab, row: h.row)
        root.window?.makeFirstResponder(root)
    }
    /// The arrows: through what was found, else from page to page.
    @discardableResult
    private func move(_ d: Int) -> Bool {
        if !query.isEmpty {
            guard !hits.isEmpty else { return true }
            hit = (hit + d + hits.count) % hits.count
            for (i, r) in listRows.enumerated() { (r as? MRow)?.isSelected = i == hit }
            list.show(listRows[hit].frame)
            NSAccessibility.post(element: listRows[hit], notification: .selectedChildrenChanged)
            return true
        }
        let all = SettingsTab.allCases, i = all.firstIndex(of: tab)!, n = max(0, min(all.count - 1, i + d))
        if n != i {
            let had = root.window?.firstResponder is MRow
            show(all[n])
            if all.indices.contains(n + d) { ahead.prepare(all[n + d], self, after: 0.02) }
            if had { root.window?.makeFirstResponder(listRows[n]) }
        }
        return true
    }

    /// What people type for What's new.
    private static let storyWords = "what's new whats new versions changelog change log release notes history updates story about"
    /// Names first: a word that begins with what was typed, then one that holds it; then the other words for a setting.
    private func search(_ q: String) -> [Hit] {
        let terms = q.lowercased().split(separator: " ").map(String.init)
        func marks(_ s: String) -> (Int, [NSRange])? {
            let low = s.lowercased() as NSString
            var out: [NSRange] = [], score = 0
            for t in terms {
                let r = low.range(of: t)
                guard r.location != NSNotFound else { return nil }
                score += r.location == 0 ? 3 : low.substring(with: NSRange(location: r.location - 1, length: 1)) == " " ? 2 : 1
                out.append(r)
            }
            return (score, out)
        }
        func words(_ s: String) -> Bool { terms.allSatisfy { t in t.count > 1 && s.contains(t) } }
        var found: [(Int, Hit)] = []
        for t in SettingsTab.allCases {
            if let m = marks(t.name) { found.append((m.0 * 10 + 1, Hit(tab: t, row: nil, name: t.name, sub: "Page", marks: m.1))) }
            else if t == .story, words(Self.storyWords) { found.append((35, Hit(tab: t, row: nil, name: t.name, sub: "Page"))) }
            for r in SettingsList.parts(t, self).flatMap(\.rows) where r.isListed && r.shows() {
                if let m = marks(r.name) { found.append((m.0 * 10, Hit(tab: t, row: r.id, name: r.name, sub: t.name, marks: m.1))) }
                else if words(r.hidden) { found.append((terms.allSatisfy { r.words.contains($0) } ? 5 : 2, Hit(tab: t, row: r.id, name: r.name, sub: t.name))) }
            }
        }
        var out = found.enumerated().sorted { a, b in (b.element.0, a.offset) < (a.element.0, b.offset) }.prefix(9).map(\.element.1)
        // and what Claude Code reads, by name, for the account last looked at
        if out.count < 9, q.count > 2, let r = configAccount.flatMap(AccountFiles.last) {
            out += SettingsFile.find(r, terms).prefix(9 - out.count).map { f in
                Hit(tab: .config, row: "cfg", name: f.item.title, sub: f.line.name, marks: marks(f.item.title)?.1 ?? [], config: (f.line.id, f.item.title))
            }
        }
        return out
    }

    fileprivate func key(_ e: NSEvent) -> Bool {
        if e.keyCode == 125 || e.keyCode == 126 { return move(e.keyCode == 125 ? 1 : -1) }
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty, let c = e.characters, c.count == 1,
              c != " ", let u = c.unicodeScalars.first, u.value > 32, u.value < 0xF700, u.value != 127 else { return false }
        find.focus()
        find.stringValue += c
        find.field.currentEditor()?.selectedRange = NSRange(location: (find.stringValue as NSString).length, length: 0)
        hit = 0
        fillList()
        return true
    }

    /// For pictures and checks.
    func type(_ q: String) { find.stringValue = q; hit = 0; fillList() }
    var found: [(name: String, sub: String)] { hits.map { ($0.name, $0.sub) } }
    func takeFirst() { hit = 0; openHit() }
    func listRow(_ t: SettingsTab) -> NSView? { query.isEmpty ? listRows.first { ($0 as? MRow)?.title == t.name } : nil }
    #if DEBUG
    /// Pages on their way out that no longer lie where they were left.
    func strayRows() -> [String] { turn.stray(in: scroll) }
    #endif
    var isTurningPage: Bool { turn.isMoving }
    var openPages: [SettingsTab] { doc.subviews.compactMap { $0 as? SettingsLeaf }.filter { $0.alphaValue > 0.5 }.map(\.tab) }
    var keptPages: Int { doc.subviews.count }
    var scrolledTo: CGFloat { scroll.contentView.bounds.minY }
    /// Where the piece under the open page's row lies, or is going to.
    var marked: SettingsTab? { zip(SettingsTab.allCases, listRows).first { $1.frame == mark.frame }?.0 }
    var isListening: Bool { !observers.isEmpty || awakeSink != nil }
    var rowViews: [SettingsRowView] {
        makeWhole()
        root.layoutSubtreeIfNeeded()
        return leaf?.rows ?? []
    }
    func scroll(to y: CGFloat) { makeWhole(); scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, max(0, (scroll.documentView?.frame.height ?? 0) - scroll.bounds.height)))); scroll.reflectScrolledClipView(scroll.contentView); scrolled() }

    // MARK: Pieces

    fileprivate class Flat: NSView { override var isFlipped: Bool { true } }
    private final class Side: Flat {
        override func draw(_ dirtyRect: NSRect) { DT.quietSide.setFill(); bounds.fill() }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
    fileprivate final class Root: Flat {
        weak var page: SettingsSheet?
        override var acceptsFirstResponder: Bool { true }
        override func layout() { super.layout(); page?.layout() }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
        override func keyDown(with e: NSEvent) { if page?.key(e) != true { super.keyDown(with: e) } }
        override func draw(_ dirtyRect: NSRect) { DT.pop.setFill(); bounds.fill() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; page?.tone() }
    }
    private final class Rule: Flat {
        override func draw(_ dirtyRect: NSRect) { DT.rule.setFill(); NSRect(x: DT.Space.s8, y: DT.Space.s8, width: bounds.width - DT.Space.s16, height: 1).fill() }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
    /// A quiet dot: something here nobody has looked at.
    private final class Unread: Flat {
        override var intrinsicContentSize: NSSize { NSSize(width: 12, height: 16) }
        override func draw(_ dirtyRect: NSRect) { DT.ink2.setFill(); NSBezierPath(ovalIn: NSRect(x: 3, y: (bounds.height - 6) / 2, width: 6, height: 6)).fill() }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private final class Onward: Flat {
        override var intrinsicContentSize: NSSize { NSSize(width: 12, height: 16) }
        override func draw(_ dirtyRect: NSRect) { MDraw.icon("chevron-right", size: 12, color: DT.ink3, in: bounds) }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    /// The page's icon and name, once its strip has scrolled away.
    private final class Bar: Flat {
        private var tab = SettingsTab.general
        func show(_ t: SettingsTab) { tab = t; needsDisplay = true }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
        override func draw(_ dirtyRect: NSRect) {
            DT.pop.setFill(); bounds.fill()
            DT.rule.setFill(); NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
            let f = DT.font(.body, .semibold), w = ceil(MType.line(tab.name, f).width), x = ((bounds.width - w - 24) / 2).rounded()
            MDraw.icon(tab.icon, size: 16, color: DT.ink, in: NSRect(x: x, y: 0, width: 16, height: bounds.height))
            MDraw.words(tab.name, in: NSRect(x: x + 24, y: 0, width: w + 1, height: bounds.height), font: f, color: DT.ink)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { alphaValue > 0 ? super.hitTest(point) : nil }
    }
    private final class Nothing: Flat {
        private let art = ArtScene("nothing-found", width: 144), words: MWords, line: MWords, all: MButton
        init(_ q: String, _ clear: @escaping () -> Void) {
            words = MWords("Nothing by that name", font: DT.font(.body, .semibold), align: .center)
            line = MWords("No setting is called “\(q)”.", font: DT.font(.body), color: DT.ink2, align: .center, maxWidth: SettingsSheet.sideWidth - DT.Space.s32)
            all = MButton("Show every page", action: clear)
            super.init(frame: .zero)
            [art, words, line, all].forEach(addSubview)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: DT.Space.s16 + 96 + DT.Space.s16 + 18 + DT.Space.s4 + line.intrinsicContentSize.height + DT.Space.s16 + DT.Size.control) }
        override func layout() {
            super.layout()
            let w = bounds.width, h = line.intrinsicContentSize.height, b = all.intrinsicContentSize
            art.frame = NSRect(x: ((w - 144) / 2).rounded(), y: DT.Space.s16, width: 144, height: 96)
            words.frame = NSRect(x: 0, y: art.frame.maxY + DT.Space.s16, width: w, height: 18)
            line.frame = NSRect(x: DT.Space.s8, y: words.frame.maxY + DT.Space.s4, width: w - DT.Space.s16, height: h)
            all.frame = NSRect(x: ((w - b.width) / 2).rounded(), y: line.frame.maxY + DT.Space.s16, width: b.width, height: b.height)
        }
    }
}

// MARK: - The strip

/// The words on the left, the drawing on the right, and what the drawing says about how things are set.
@MainActor
final class SettingsStrip: NSView {
    let tab: SettingsTab
    let art: ArtStrip
    private let words = SettingsSheet.Flat(), paper = SettingsSheet.Flat(), scene = SettingsSheet.Flat(), hang = SettingsSheet.Flat()
    private let title: MWords, line: MWords, titleWide: CGFloat
    private var tail: ArtStrip?
    private var slip: Slip?

    init(_ tab: SettingsTab) {
        self.tab = tab
        art = ArtStrip(tab.rawValue)
        titleWide = tab == .notifications ? 240 : 296   // its lantern hangs further left than the others: on one line the words touch its light
        title = MWords(tab.title, font: DT.verdict(), maxWidth: titleWide, balanced: true)
        line = MWords("", font: DT.font(.body), color: DT.onScene, maxWidth: 296, balanced: true)
        super.init(frame: .zero)
        // the notice's shadow ends with the paper; the cat's tail doesn't
        paper.clipsToBounds = true
        addSubview(paper)
        paper.addSubview(scene)
        scene.addSubview(art)
        if tab == .awake {
            let t = ArtStrip("awake-tail")
            hang.clipsToBounds = true
            addSubview(hang)
            hang.addSubview(t)
            tail = t
            // night in both themes
            words.appearance = NSAppearance(named: .darkAqua)
        }
        scene.addSubview(words)
        words.addSubview(title)
        words.addSubview(line)
        title.setAccessibilityRole(.staticText)
        // they move apart from what is around them
        [self, scene, words].forEach { $0.wantsLayer = true }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var clipsToBounds: Bool { get { false } set {} }

    func show(_ now: SettingsFacts, _ page: SettingsSheet) {
        line.text = tab.line(now)
        switch tab {
        case .general: art.show { $0.lit = now.opensAtLogin; $0.crest = now.crest }
        case .sessions: art.show { $0.states = Array(now.states.prefix(6)) }
        case .notifications:
            let n = now.notice
            art.kind = n.kind
            art.show { $0.sound = LuarSettings.notifySound && n.slip != nil }
            if slip?.notice != n.slip {
                slip?.removeFromSuperview()
                slip = n.slip.map(Slip.init)
                if let slip { scene.addSubview(slip, positioned: .below, relativeTo: words); MMotion.appear(slip) }
            }
        case .story: art.many = Story.versions.count
        case .awake: let lit = now.awakeLine.lit; art.show { $0.lit = lit }; tail?.show { $0.lit = lit }
        case .config:
            let id = page.configAccount, r = id.flatMap(AccountFiles.last), a = now.accounts.first { $0.id == id }
            art.rolls = max(0, now.accounts.count - 1)
            art.show { $0.crest = a?.crest ?? now.crest; $0.lines = r.map { $0.opening.isEmpty ? ["# \(a?.name ?? "")", "Nothing here yet."] : $0.opening } ?? [" "] }
        default: break
        }
        needsLayout = true
    }
    override func layout() {
        super.layout()
        paper.frame = bounds
        scene.frame = bounds
        // The drawing stands at the right and begins 392 from its end. Where that isn't clear of the words (a small window) they
        // break earlier, and the drawing moves out over the edge until it is.
        let small = bounds.width < 704, wide: CGFloat = small ? 208 : 296, whole = DT.Space.s32 + wide + 392
        // The newest lantern is the point of What's new: there the drawing gets smaller instead.
        let shrinks = small && tab == .story, room = max(bounds.width, small && !shrinks ? whole : 0)
        art.share = shrinks ? min(1, (bounds.width - DT.Space.s32 - wide) / 364) : 1
        for (w, most) in [(title, min(wide, titleWide)), (line, wide)] where w.maxWidth != most { w.maxWidth = most }
        slip?.isHidden = room > bounds.width
        art.frame = NSRect(x: 0, y: 0, width: room, height: bounds.height)
        hang.frame = NSRect(x: room - 144 - 40, y: bounds.height, width: 40, height: 24)
        tail?.frame = hang.bounds
        let t = title.intrinsicContentSize.height, l = line.intrinsicContentSize.height, h = t + DT.Space.s4 + l
        words.frame = NSRect(x: DT.Space.s32, y: ((bounds.height - h) / 2).rounded(), width: wide, height: h)
        title.frame = NSRect(x: 0, y: 0, width: min(wide, titleWide), height: t)
        line.frame = NSRect(x: 0, y: h - l, width: wide, height: l)
        if let slip { let s = slip.size; slip.frame = NSRect(x: bounds.width - DT.Space.s24 - s.width, y: bounds.height - DT.Space.s16 - s.height, width: s.width, height: s.height) }
    }

    private var mist: CAGradientLayer?
    func play(_ p: [SettingsTurn.Pose], _ s: Score) {
        guard let l = scene.layer else { return }
        l.play("transform.translation.y", p.map(\.scene), s)
        l.play("opacity", p.map(\.painting), s)
        words.layer?.play("opacity", p.map(\.words), s)
        if let t = tail?.layer { t.play("transform.translation.y", p.map { -24 * $0.tail }, s) }
        guard p.contains(where: { $0.mist > 0 }) else { l.mask = nil; mist = nil; return }
        // the edge at which one painting goes over into the next
        let g = mist ?? CAGradientLayer(), h = Double(max(1, bounds.height))
        mist = g
        g.frame = CGRect(origin: .zero, size: bounds.size)
        g.startPoint = .zero; g.endPoint = CGPoint(x: 0, y: 1)
        g.colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1)]
        g.locations = [0, 0.0001]
        l.mask = g
        g.play("locations", p.map { [0, max(0.0001, $0.mist / h)] }, s)
    }
    func still() {
        for v in [scene, words, tail as NSView?] { v?.layer?.stopPlaying() }
        scene.layer?.mask = nil
        mist = nil
    }

    /// The notice as it will look.
    private final class Slip: MPaper {
        let notice: SettingsFacts.Notice
        private let lead: NSView, title: MWords, line: MWords
        init(_ n: SettingsFacts.Notice) {
            notice = n
            lead = n.account.map { SettingsLine.ring($0, 32) } ?? MProjectMark(n.drawing ?? "p-folder", size: .tile)
            title = MWords(n.title, font: DT.font(.body, .semibold))
            line = MWords(n.line, font: DT.font(.footnote), color: DT.ink3, maxWidth: 248 - 24 - 44)
            line.maxLines = 2
            super.init(lift: .floating, radius: DT.Radius.card)
            [lead, title, line].forEach(addSubview)
        }
        required init?(coder: NSCoder) { fatalError() }
        private var words: CGFloat { DT.line(title.font.pointSize) + line.intrinsicContentSize.height }
        var size: NSSize { NSSize(width: 248, height: max(60, words + DT.Space.s24)) }
        override func layout() {
            super.layout()
            let y = ((bounds.height - words) / 2).rounded(), h = DT.line(title.font.pointSize)
            lead.frame = NSRect(x: DT.Space.s12, y: (bounds.height - 32) / 2, width: 32, height: 32)
            title.frame = NSRect(x: 56, y: y, width: bounds.width - 68, height: h)
            line.frame = NSRect(x: 56, y: y + h, width: bounds.width - 68, height: line.intrinsicContentSize.height)
        }
    }
}

// MARK: - Scrolling

/// Scrolls without a bar in the way, and fades at its lower edge while there is more.
@MainActor
final class SettingsScroll: NSScrollView {
    var onScroll: (() -> Void)?
    private let more = More()
    private var watch: NSObjectProtocol?

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        verticalScrollElasticity = .allowed
        horizontalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
        MScroll.install(self, reserve: false)
        addSubview(more)
        contentView.postsBoundsChangedNotifications = true
        watch = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fade(); self?.onScroll?() }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let watch { NotificationCenter.default.removeObserver(watch) } }

    override func tile() { super.tile(); fade() }
    func fade() {
        let h: CGFloat = 40, all = documentView?.frame.height ?? 0
        more.frame = NSRect(x: 0, y: bounds.height - h, width: bounds.width, height: h)
        more.isHidden = contentView.bounds.maxY >= all - 2
    }
    func toTop() { contentView.scroll(to: .zero); reflectScrolledClipView(contentView) }
    /// Brings it to a little under the middle, as far as there is room.
    func show(_ r: NSRect) {
        let most = max(0, (documentView?.frame.height ?? 0) - bounds.height)
        contentView.scroll(to: NSPoint(x: 0, y: min(most, max(0, r.maxY - bounds.height * 0.7))))
        reflectScrolledClipView(contentView)
    }
    private final class More: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            var v = superview, ground = DT.pop
            while let x = v { if x.frame.width == SettingsSheet.sideWidth, x.superview is SettingsSheet.Root { ground = DT.quietSide }; v = x.superview }
            var c = ground
            effectiveAppearance.performAsCurrentDrawingAppearance { c = ground.usingColorSpace(.sRGB) ?? ground }
            DT.rising(c)?.draw(in: bounds, angle: 90)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    }
}

// MARK: - Ways in

extension MainWindowController {
    /// Settings at a page, and at one of its rows, which lights up for a moment.
    func showSettings(_ tab: SettingsTab, row: String? = nil, from: NSView? = nil) {
        presentSheet("settings", filter: nil, from: from)
        (currentPage as? SettingsSheet)?.show(tab, row: row)
    }
}

@MainActor
extension SettingsSheet {
    /// Once at launch, new look only: Help › Keyboard shortcuts, and every setting by its name in ⌘K.
    static func install() {
        Commands.hooks.shortcuts = { (MainWindowController.existing ?? MainWindowController.shared).showSettings(.shortcuts) }
        Commands.hooks.story = { (MainWindowController.existing ?? MainWindowController.shared).showStory() }
        PaletteHooks.settings = {
            guard let wc = MainWindowController.existing else { return [] }
            let page = SettingsSheet(env: MainPageEnvironment(store: wc.store, sessions: wc.sessions), quick: true)
            let unknown = ["login", "disk", "mic"]
            // an account is found by its name, and opens as its own card
            let people = wc.store.accounts.map { a in
                PaletteSetting(id: "account." + a.id, name: a.displayName, page: "Accounts", icon: "people", words: "account login plan crest usage", help: "Its usage, plan, crest and login.", sub: "Account",
                               open: { [weak wc] in wc?.presentSheet("accounts", filter: ActivityFilter(accountId: a.id), from: nil) })
            }
            // under the name people look for it by
            let news = PaletteSetting(id: "story", name: SettingsTab.story.name, page: "Settings", icon: SettingsTab.story.icon, words: "version versions changelog change log release notes history update updates about story", help: "Every version, and what it changed.", now: Story.mine,
                                      open: { [weak wc] in wc?.showStory() })
            return people + [news] + SettingsTab.allCases.flatMap { t in
                SettingsList.parts(t, page).flatMap(\.rows).filter { $0.isListed && !$0.isVersion && $0.shows() }.map { r in
                    PaletteSetting(id: r.id, name: r.name, page: t.name, icon: t.icon, words: r.words, help: r.help(), now: unknown.contains(r.id) ? "" : r.value, open: { [weak wc] in wc?.showSettings(t, row: r.id) })
                }
            }
        }
    }
}

extension SettingsEntry {
    /// How it is set, in a word.
    var value: String {
        switch kind {
        case .toggle(let get, _): return get() ? "On" : "Off"
        case .pick(let o, _): return o().first(where: \.on)?.title ?? ""
        case .segments(let s, let get, _): return s[get()]
        case .fact(let v, _): return v()
        default: return ""
        }
    }
}
