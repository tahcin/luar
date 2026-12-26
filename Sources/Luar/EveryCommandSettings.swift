#if DEBUG
import AppKit

// Every row of Settings, changed the way a hand does it, and then what it is about is looked at: the terminal's caret, the
// command Claude is started with, the question before a busy session closes. Not whether the switch moved. Then the app is
// started again in the same home, and all of it must still be so. FAILS for a row without such a proof.
@MainActor enum EverySettings {
    typealias C = EveryCommand
    private static var wc: MainWindowController { C.wc }

    enum Proof {
        /// What it changes, read where it takes effect. Changes with the choice and comes back with it.
        case effect(String, () -> String)
        /// Its button does something that is seen (a press of `--every-command press` looks at that too).
        case button
        /// It can't be tried here; in the app it says so itself, or it is a fact without a control.
        case only(String)
    }

    private static func core(_ id: UUID?) -> SwiftTermCore? { id.flatMap { wc.tabs.tab($0)?.core as? SwiftTermCore } }
    /// Session b asks for something, and nobody looks at it: what comes up.
    private static func notice(_ from: String, _ to: String) -> String {
        guard let b = C.b else { return "no session" }
        Toasts.settleAll()
        if C.state(b) != "idle" { C.tell(b, "idle"); C.wait(4) { C.state(b) == "idle" } }
        C.tell(b, from); C.wait(4) { C.state(b) == (from == "busy" ? "working" : "idle") }
        C.wait(0.3); Toasts.settleAll()
        let heard = wc.attention?.debugLog.last ?? ""
        C.tell(b, to); C.wait(5) { C.state(b) == (to == "idle" ? "idle" : "asking") }
        // (a second one within ten seconds is folded into the first, which is as good as told)
        C.wait(1.2) { wc.attention?.debugLog.last ?? "" != heard }
        let said = wc.attention?.debugLog.last ?? "" == heard ? "silent" : "told"
        Toasts.settleAll()
        C.tell(b, "idle"); C.wait(4) { C.state(b) == "idle" }
        return said
    }

    static let proofs: [String: Proof] = [
        "newer": .only("a fact, and a link to it"),
        "news": .only("a test copy never asks GitHub about versions"),
        "bring": .button, "report": .button, "forget": .button,
        "login": .only("only the installed app opens at login"),
        "bar": .effect("the words beside the lantern", { StatusFacts.make(waiting: 2, working: 1, shows: .now, used: 40, awake: false).text }),
        "default": .effect("the account a new session starts on", { "\(AccountPrefs.defaultAccountId == nil ? "\(StartAccount.Rule.now)" : "chosen") " + (StartAccount.pick(StartAccount.candidates(wc.store.accounts, usage: wc.store.usage)) ?? "") }),
        "skip": .effect("the command Claude is started with", { PtyHost.claudeCommand(resume: nil).contains("--dangerously-skip-permissions") ? "skips" : "asks" }),
        "links": .effect("the app a link is handed to", { MochiSettings.openWebLink(URL(string: "https://example.com/x")!); return EveryHands.shared.log.last ?? "" }),
        "answers": .effect("whether answers are followed for Preview", { wc.select(C.a!); C.wait(0.1); wc.followRenderedAnswers(); return RenderedAnswers.shared.isFollowing ? "followed" : "not followed" }),
        "theme": .effect("light or dark, on screen", { C.brightness() > 0.5 ? "light" : "dark" }),
        "side": .effect("the sidebar", { wc.akari!.sidebar.style.rawValue }),
        "sort": .effect("the order projects are in", { DataSpine.shared!.order.sort.rawValue }),
        "backdrop": .effect("the painting behind the window", { HoverWalk.find(BackdropView.self, in: wc.akari!.frame)?.name ?? "none" }),
        "own": .effect("the dots on projects", { var m: [MProjectMark] = []; HoverWalk.all(MProjectMark.self, in: wc.akari!.sidebar, &m); return m.contains { $0.own != nil } ? "coloured" : "plain (\(OwnColour.on ? "on" : "off"), \(m.count) marks, \(m.filter { $0.project != nil }.count) with a project)" }),
        "size": .effect("the size of the window's words", { "\(DT.font(.body).pointSize)" }),
        "font": .effect("the terminal's type", { "\(core(C.a)?.terminalView.font.pointSize ?? 0)" }),
        "face": .effect("the terminal's typeface", { core(C.a)?.terminalView.font.familyName ?? "" }),
        "motion": .effect("whether things move", { Calm.on ? "still" : "moves" }),
        "keeprun": .effect("where a new session runs", { unsetenv("MOCHI_PTYD"); defer { setenv("MOCHI_PTYD", "0", 1) }; return Ptyd.available ? Ptyd.enabled ? "in the helper" : "in the app" : MochiSettings.keepSessionsRunning ? "in the helper (none here)" : "in the app" }),
        "restore": .effect("whether launch brings sessions back", { MochiSettings.restoreOnLaunch ? "back" : "gone" }),
        "undo": .effect("whether a closed session waits", {
            let id = C.openShell(EveryWorld.orchard)
            wc.akari?.close([id]); C.wait(0.1)
            defer { Toasts.settleAll() }
            return wc.tabs.parked.contains { $0.id == id } ? "waits" : "ended"
        }),
        "warn": .effect("whether closing a busy session asks", {
            C.tell(C.b, "busy"); C.wait(4) { C.state(C.b!) == "working" }
            let n = wc.tabs.tabs.count
            wc.requestClose(C.b!); C.wait(0.2)
            defer { MAsk.current?.answer(false); if wc.tabs.tabs.count < n { _ = wc.takeBack(C.b!) }; C.tell(C.b, "idle"); C.wait(4) { C.state(C.b!) == "idle" } }
            return MAsk.current != nil ? "asks" : "closes"
        }),
        "scroll": .effect("the lines a new session keeps", { "\(SwiftTermCore.scrollbackLines)" }),
        "cursor": .effect("the caret of a session that is open", { "\(core(C.shell)?.caretForChecks ?? "none")" }),
        "nwait": .effect("a notice when a session asks", { notice("busy", "waiting permission prompt") }),
        "ndone": .effect("a notice when a session is done", { notice("busy", "idle") }),
        "nlimit": .only("macOS's own notice; a test copy sends none"),
        "nsound": .only("macOS's own notice; a test copy sends none"),
        "nbadge": .effect("the number on the Dock icon", {
            C.tell(C.b, "waiting permission prompt"); C.wait(4) { C.state(C.b!) == "asking" && DataSpine.shared?.wantsYou == 1 }
            wc.attention?.badgeMoved(); C.wait(0.3)
            defer { C.tell(C.b, "idle"); C.wait(4) { C.state(C.b!) == "idle" }; Toasts.settleAll() }
            return wc.attention?.badgeForDebug ?? "none"
        }),
        "nperm": .button,
        "keys": .only("a table to read"),
        "awake": .only("only the installed app keeps the Mac awake"),
        "screen": .only("only the installed app keeps the Mac awake"),
        "rule": .only("a fact without a control"),
        "held": .only("a list of what works now"),
        "heat": .only("always on, and it says so"),
        "cfg": .button,
        "perf": .only("a fact without a control"),
        "low": .effect("whether hidden sessions run slower", { (wc.tabs.priority?.debugState() ?? "").contains("enabled=true") ? "slower" : "the same" }),
        "gov": .effect("whether memory is given back", { (wc.tabs.governor?.debugState() ?? "").contains("enabled=true") ? "given back" : "kept" }),
        "render": .effect("how the terminal in front is drawn", { core(C.a)?.terminalView.isUsingMetalRenderer == true ? "Metal" : "Core Graphics" }),
        "usage": .only("a test copy never asks Claude Code about usage"),
        "kept": .only("a fact without a control"),
        "disk": .button, "mic": .button, "logs": .button, "crash": .button, "data": .button, "version": .button, "copy": .button, "you": .only("words to write; the Settings check writes them"), "numbers": .only("a fact without a control"), "probes": .button, "sign": .button, "reset": .button,
    ]
    /// These set the stage for themselves with sessions; after a restart there are none.
    private static let staged: Set<String> = ["font", "face", "undo", "warn", "cursor", "nwait", "ndone", "nbadge", "render", "own", "answers"]

    private static func sheet(_ t: SettingsTab) -> SettingsSheet? {
        wc.showSettings(t, row: nil); C.wait(0.12)
        return wc.currentPage as? SettingsSheet
    }
    private static func row(_ id: String, _ t: SettingsTab) -> SettingsRowView? { sheet(t)?.rowViews.first { $0.entry.id == id } }
    private static func find<T: NSView>(_ k: T.Type, _ v: NSView) -> T? { HoverWalk.find(k, in: v) }

    /// Changes it by hand to another choice; `last`: the furthest one. nil: it can't be changed now.
    private static func turn(_ id: String, _ t: SettingsTab, to n: Int) -> Bool {
        guard let r = row(id, t) else { return false }
        switch r.entry.kind {
        case .toggle(let get, _): guard let s = find(MToggle.self, r), s.isEnabled else { return false }; if get() != (n == 1) { guard case .clicked = EverySweep.click(s) else { C.check("\(id): its switch can be clicked", false); return false } }
        case .segments: guard let s = find(MSegmented.self, r) else { return false }; var all: [MInteractiveView] = []; HoverWalk.all(MInteractiveView.self, in: s, &all); if all.indices.contains(n) { _ = EverySweep.click(all[n]) }
        case .theme, .backdrop: guard let c = (r as? SettingsCards)?.cards, c.indices.contains(n) else { return false }; _ = EverySweep.click(c[n])
        case .pick:
            guard let b = find(MButton.self, r), b.isEnabled else { return false }
            _ = EverySweep.click(b); C.wait(0.1)
            guard let m = MPopover.current?.content as? MMenu else { C.check("\(id): its choices open", false); return false }
            let rows = m.items.compactMap { i -> MMenuRow? in if case .row(let r) = i { return r }; return nil }
            guard rows.indices.contains(n) else { return false }
            rows[n].perform()
        default: return false
        }
        C.wait(0.15)
        return true
    }
    /// Which choices to take: there, and back.
    private static func choices(_ e: SettingsEntry) -> (other: Int, back: Int) {
        switch e.kind {
        case .toggle(let get, _): return get() ? (0, 1) : (1, 0)
        case .segments(_, let get, _): return get() == 0 ? (1, 0) : (0, 1)
        case .theme: return (2, 1)
        case .backdrop: return (2, 0)
        case .pick(let o, _): let at = o().firstIndex(where: \.on) ?? 0, n = o().count
            // (the last of "links" asks for an app, and "font" is long)
            return (e.id == "default" ? n - 1 : e.id == "links" || e.id == "face" ? min(at + 1, n - 1) : at == n - 1 ? 0 : e.id == "motion" ? 2 : at + 1, at)
        default: return (0, 0)
        }
    }

    static func play() {
        C.put(.panes)
        MochiSettings.resetEverything(); MochiSettings.theme = .light
        // The renderer is the point of one of them; elsewhere in here it stays off.
        SwiftTermCore.useMetal = false
        guard let first = sheet(.general) else { C.check("Settings opens", false); return }
        C.wait(3) { !SettingsFonts.families.isEmpty }
        let all = SettingsTab.allCases.flatMap { t in SettingsList.parts(t, first).flatMap(\.rows).map { (t, $0) } }
        let missing = all.map(\.1.id).filter { proofs[$0] == nil && !$0.hasPrefix("version ") }
        C.check("every row says how its effect is seen", missing.isEmpty, "no proof in EverySettings.proofs for \(missing.joined(separator: ", "))")
        var kept: [String: String] = [:]
        for (t, e) in all {
            guard case .effect(let seen, let look)? = proofs[e.id] else { continue }
            // looked at behind the sheet or without it, as it needs
            func now() -> String { if staged.contains(e.id) { wc.dismissSheet(); C.wait(0.05); wc.select(C.a!) }; return look() }
            C.ensure(.panes)
            let to = choices(e), was = now()
            guard turn(e.id, t, to: to.other) else { C.check("\(e.id): it can be changed", false, e.why() ?? "no reason"); continue }
            var got = was
            C.wait(1.2) { got = now(); return got != was || staged.contains(e.id) }
            C.check("\(e.name): \(seen) follows", got != was, "stays “\(was)”")
            guard turn(e.id, t, to: to.back) else { C.check("\(e.id): it can be changed back", false); continue }
            var again = got
            C.wait(1.2) { again = now(); return again == was || staged.contains(e.id) }
            C.check("\(e.name): and back", again == was, "“\(was)” became “\(again)”")
            // and once more: it stays like this for the next start
            _ = turn(e.id, t, to: to.other)
            C.wait(0.05)
            if ["warn", "undo"].contains(e.id) || !staged.contains(e.id) { kept[e.id] = now() } else if e.id == "font" || e.id == "face" || e.id == "cursor" { kept[e.id] = now() }
            if ["theme", "size", "motion", "undo", "warn"].contains(e.id) { _ = turn(e.id, t, to: to.back); kept[e.id] = now() }
        }
        try? JSONSerialization.data(withJSONObject: kept).write(to: URL(fileURLWithPath: EveryWorld.home + "/settings.json"))
        wc.dismissSheet()
        UserDefaults.standard.synchronize()
    }

    /// The next start, in the same home.
    static func after() {
        guard let d = FileManager.default.contents(atPath: EveryWorld.home + "/settings.json"), let kept = (try? JSONSerialization.jsonObject(with: d)) as? [String: String] else { C.check("something was kept", false); return }
        C.ensure(.panes)
        wc.select(C.a!)
        SwiftTermCore.useMetal = false
        for (id, was) in kept.sorted(by: { $0.key < $1.key }) {
            guard case .effect(let seen, let look)? = proofs[id] else { continue }
            let now = look()
            C.check("after a restart, \(id): \(seen)", now == was, "“\(was)” became “\(now)”")
        }
    }
}
#endif
