#if DEBUG
import AppKit

/// The way back from a sheet to the one it was opened in (SheetHost, "The way back"). Runs with `settings live`; with
/// `--shots <folder>` it leaves a picture of each, light and dark.
@MainActor
enum SheetRowChecks {
    static func run(_ wc: MainWindowController, _ w: NSWindow, _ check: (String, Bool, String) -> Void, _ wait: (Double) -> Void) {
        func all<T: NSView>(_ t: T.Type) -> [T] { var out: [T] = []; if let s = MSheet.current { HoverWalk.all(t, in: s, &out) }; return out }
        func back() -> MButton? { MSheet.current?.backForChecks }
        func close() { MSheet.current?.dismiss(); wait(0.6) }
        func bracket() { if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "[", charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33) { _ = w.contentView?.performKeyEquivalent(with: e) }; wait(0.6) }
        /// At the top left, 8 from both edges, level with the ✕ and as high, and on nothing else.
        func stands(_ what: String) {
            guard let b = back(), let s = MSheet.current, let cross = all(MIconButton.self).first(where: { $0.accessibilityText?.hasPrefix("Close (Esc)") == true }) else { check("\(what): there is a way back", false, "no button"); return }
            let r = s.convert(b.bounds, from: b), x = s.convert(cross.bounds, from: cross), paper = s.cardFrame()
            check("\(what): 8 from the edges, level with the cross", abs(r.minX - paper.minX - 8) < 1 && abs(r.minY - paper.minY - 8) < 1 && abs(r.midY - x.midY) < 1, "\(r) \(x) \(paper)")
            var others: [NSView] = []
            others += all(MWords.self) as [NSView]
            others += all(MTextField.self) as [NSView]
            others += all(MInteractiveView.self).filter { $0 !== b && $0.frame.width <= 400 } as [NSView]
            func alpha(_ v: NSView) -> CGFloat { var a: CGFloat = 1, u: NSView? = v; while let x = u { a *= x.alphaValue; u = x.superview }; return a }
            func lies(_ v: NSView) -> Bool {
                if v.isHiddenOrHasHiddenAncestor || alpha(v) <= 0.05 || v.isDescendant(of: b) { return false }
                // (words centred in a line as wide as the sheet are only where they are written)
                var on: NSRect = v.bounds
                if let w = v as? MWords, w.align == .center { let wide = min(on.width, w.intrinsicContentSize.width); on = NSRect(x: on.midX - wide / 2, y: on.minY, width: wide, height: on.height) }
                if let w = v as? MWords, w.text.trimmingCharacters(in: .whitespaces).isEmpty { return false }
                let place: NSRect = s.convert(on, from: v)
                return place.insetBy(dx: 1, dy: 1).intersects(r)
            }
            let under: [NSView] = others.filter(lies)
            check("\(what): it lies on nothing", under.isEmpty, under.map { "\(type(of: $0)) \($0.frame)" }.joined(separator: ", "))
            check("\(what): VoiceOver names where it goes", b.accessibilityLabel() == "Back to \(b.title)" && b.toolTip == "Back to \(b.title) (⌘[)", b.accessibilityLabel() ?? "nothing")
        }
        func shot(_ name: String) {
            guard let i = CommandLine.arguments.firstIndex(of: "--shots"), i + 1 < CommandLine.arguments.count else { return }
            let was = MochiSettings.theme
            for t in [MochiSettings.Theme.light, .dark] { MochiSettings.theme = t; wait(0.4); _ = MainWindowController.capture(w, to: CommandLine.arguments[i + 1] + "/\(name)-\(t == .light ? "light" : "dark").png") }
            MochiSettings.theme = was; wait(0.3)
        }
        close()

        // None of them stands empty without a word while the Mac takes its time
        Git.slowness = 3
        for id in ["usage", "activity", "accounts"] {
            wc.presentSheet(id); wait(0.5)
            let says = all(MWords.self).filter { !$0.isHiddenOrHasHiddenAncestor && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            check("\(id): half a second after it opened it says something", says.count > 1, says.map(\.text).joined(separator: ", "))
            close()
        }
        Git.slowness = 0

        // Settings to Accounts and back: the same page, at the same place, with the same search
        wc.showSettings(.shortcuts); wait(0.6)
        guard let settings = wc.currentPage as? SettingsSheet else { check("Settings", false, "not open"); return }
        check("Settings itself leads nowhere back", back() == nil && wc.sheetRow.isEmpty, "\(wc.sheetRow.map(\.id))")
        let scroll = all(NSScrollView.self).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
        scroll?.contentView.scroll(to: NSPoint(x: 0, y: 90)); if let scroll { scroll.reflectScrolledClipView(scroll.contentView) }
        wait(0.1)
        let at = scroll?.contentView.bounds.minY ?? -1
        check("a page that is scrolled", at == 90, "\(at)")
        all(MRow.self).first { $0.title == "Accounts" }?.perform(); wait(1.4)     // longer than Settings takes to fold itself away
        check("Settings into Accounts", wc.sheetID == "accounts" && back()?.title == "Settings", "\(wc.sheetID ?? "nothing") \(back()?.title ?? "no way back")")
        stands("Accounts"); shot("accounts-from-settings")
        back()?.perform(); wait(0.6)
        check("and back: the same page, where it was", wc.sheetID == "settings" && wc.currentPage === settings && settings.tab == .shortcuts && scroll?.contentView.bounds.minY == at && !settings.rowViews.isEmpty, "\(wc.sheetID ?? "nothing") \(scroll?.contentView.bounds.minY ?? -1)")
        check("which leads nowhere again", back() == nil && wc.sheetRow.isEmpty, "\(wc.sheetRow.map(\.id))")
        settings.type("sound"); wait(0.3)
        let found = settings.rowViews.count
        wc.presentSheet("accounts", filter: nil, inside: true); wait(1.4); bracket()
        let field = all(MSearchField.self).first
        check("⌘[ goes back too, and the search still stands there", wc.sheetID == "settings" && field?.stringValue == "sound" && settings.rowViews.count == found, "\(field?.stringValue ?? "no field")")
        close()
        check("closed, all of it is gone", MSheet.current == nil && wc.sheetRow.isEmpty && wc.openSheet == nil, "\(wc.sheetRow.map(\.id))")
        wait(1.2)
        check("and Settings has folded itself away", settings.rowViews.isEmpty, "\(settings.rowViews.count)")

        // An account's card to Usage and Activity, Usage to Activity: one at a time, never round and round
        wc.presentSheet("accounts"); wait(0.6)
        let who = wc.store.accounts.first?.id
        for id in ["usage", "activity"] {
            wc.presentSheet(id, filter: ActivityFilter(accountId: who), inside: true); wait(0.7)
            check("an account to \(id)", wc.sheetID == id && back()?.title == "Accounts", "\(wc.sheetID ?? "") \(back()?.title ?? "")")
            stands(id); shot(id + "-from-accounts")
            back()?.perform(); wait(0.6)
            check("and back to the account", wc.sheetID == "accounts" && back() == nil, wc.sheetID ?? "")
        }
        close()
        wc.showSettings(.general); wait(0.5)
        for id in ["accounts", "usage", "activity"] { wc.presentSheet(id, filter: nil, inside: true); wait(0.6) }
        check("three deep", wc.sheetRow.map(\.id) == ["settings", "accounts", "usage"] && back()?.title == "Usage", "\(wc.sheetRow.map(\.id))")
        bracket(); check("one back", wc.sheetID == "usage" && back()?.title == "Accounts", wc.sheetID ?? "")
        wc.presentSheet("settings", filter: nil, inside: true); wait(0.6)
        check("to one that is in the row: back to it, not a second one", wc.sheetID == "settings" && wc.sheetRow.isEmpty && back() == nil, "\(wc.sheetRow.map(\.id))")
        wc.presentSheet("accounts", filter: nil, inside: true); wait(0.4)
        MSheet.current?.escape(); wait(0.6)
        check("Escape closes all of it", MSheet.current == nil && wc.sheetRow.isEmpty, wc.sheetID ?? "")

        // Bring in, from its button in Settings
        wc.showSettings(.sessions); wait(0.5)
        let bring = all(MButton.self).first { $0.title == "Bring in…" }
        if let bring { Commands.run(.bringIn, on: .init(from: bring)) }; wait(0.8)
        check("Settings into Bring in", wc.sheetID == BringIn.sheet && back()?.title == "Settings", "\(wc.sheetID ?? "nothing"), the button \(bring == nil ? "isn't there" : "is there")")
        if wc.sheetID == BringIn.sheet { stands("Bring in"); shot("bring-in-from-settings"); back()?.perform(); wait(0.6) }
        check("and back", wc.sheetID == "settings", wc.sheetID ?? "")

        // Asked for by a key, from the sidebar or in ⌘K: it begins anew
        wc.presentSheet("accounts", filter: nil, inside: true); wait(0.4)
        wc.presentSheet("activity"); wait(0.6)
        check("by a key there is nothing to go back to", wc.sheetID == "activity" && back() == nil && wc.sheetRow.isEmpty, "\(wc.sheetRow.map(\.id))")
        close()
    }
}
#endif
