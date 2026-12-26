import AppKit
import Darwin
import UserNotifications

/// A tiny lock box for handing a value across threads.
final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ value: T) { self.value = value }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
}

/// A line-based unix socket for driving the installed app from scripts and tests, off unless
/// `defaults write <bundle id> debugControl -bool YES`. Only this user can connect (0600 socket
/// in Luar's support folder). One command per connection; the reply is written and it closes.
///
///   printf 'tabs\n' | nc -U ~/Library/Application\ Support/Luar/control.sock
///
/// A `swift build` binary or anything started with `--debug-control` uses control-dev.sock instead.
///
/// Commands: open | closewin | panel <id> [width] | show <path|url> | tabs | shell <cwd> | claude <cwd> [configDir] | select <id> | send <id> <text>
///           (\n and \r in text are unescaped) | paste <id> <text> | text <id> | close <id> | alert [button]
///           | png <path> | stats | ptyd [list|stats|probe] | notice <id> [press] | dialog [n] | toast [press]
///           | resize: resize <w> <h> | frame | buffer <id> <path> | livedrag <from-w> <to-w> <ms> [period-ms] [sim] | winch [reset]
///           | R8: split [right|down] | closepane [n] | focus <n|left|right|id> | panes
/// <id> is any prefix of the tab's UUID, or "cur" for the selected tab.
@MainActor
enum DebugControl {
    /// The installed app and a `swift build` binary (no bundle id) each get their own socket, so a
    /// debug run never takes over the live app's.
    /// `--debug-control` (test instances, bundled or not) always uses the dev socket.
    /// LUAR_CONTROL_SOCK gives each parallel test instance its own socket.
    static let path = ProcessInfo.processInfo.environment["LUAR_CONTROL_SOCK"] ?? Paths.support.appendingPathComponent(
        Bundle.main.bundleIdentifier == nil || CommandLine.arguments.contains("--debug-control") ? "control-dev.sock" : "control.sock").path
    private static var source: DispatchSourceRead?

    static func startIfEnabled() {
        guard UserDefaults.standard.bool(forKey: "debugControl") || CommandLine.arguments.contains("--debug-control") else { return }
        // Tests keep real sessions cheap, e.g. LUAR_EXTRA_CLAUDE_ARGS="--model haiku".
        if let extra = ProcessInfo.processInfo.environment["LUAR_EXTRA_CLAUDE_ARGS"] {
            PtyHost.extraClaudeArgs = extra.split(separator: " ").map(String.init)
        }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            _ = path.utf8CString.withUnsafeBytes { raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(raw.count - 1))) }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0, listen(fd, 4) == 0 else { close(fd); return }
        chmod(path, 0o600)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        src.setEventHandler {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            MainActor.assumeIsolated { serve(client) }
        }
        src.resume()
        source = src
    }

    private static func serve(_ fd: Int32) {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        // Commands are one short line; read until newline or EOF.
        while !data.contains(10) {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        let reply = handle(line) + "\n"
        _ = reply.utf8CString.withUnsafeBytes { write(fd, $0.baseAddress, $0.count - 1) }
        close(fd)
    }

    private static func alertViews(_ wc: MainWindowController) -> [NSView] {
        func walk(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(walk) }
        return wc.window?.attachedSheet?.contentView.map(walk) ?? []
    }

    private static func alertButtons(_ wc: MainWindowController) -> [NSButton] { alertViews(wc).compactMap { $0 as? NSButton } }

    private static func alertText(_ wc: MainWindowController) -> String? {
        if let q = MAsk.current?.question { return [q.title, q.message, "[\(q.yes)]", "[\(q.no)]"].joined(separator: " | ") }
        guard wc.window?.attachedSheet != nil else { return nil }
        let texts = alertViews(wc).compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
        return (texts + alertButtons(wc).map { "[\($0.title)]" }).joined(separator: " | ")
    }

    private static func handle(_ line: String) -> String {
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
        guard let cmd = parts.first else { return "error: empty" }
        // Computed, so stats/version/fda don't create the window controller as a side effect.
        var wc: MainWindowController { MainWindowController.shared }
        func tab(_ key: String) -> TerminalTab? {
            key == "cur" ? wc.tabs.selected : wc.tabs.tabs.first { $0.id.uuidString.lowercased().hasPrefix(key.lowercased()) }
        }
        func unescape(_ s: String) -> String {
            s.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\r", with: "\r")
                .replacingOccurrences(of: "\\e", with: "\u{1B}").replacingOccurrences(of: "\\t", with: "\t")
        }
        switch cmd {
        case "open":
            wc.present(); return "ok"
        case "closewin":
            // V15: the red close button's path (sessions keep running, cores detach), for footprint runs.
            MainWindowController.existing?.window?.performClose(nil); return "ok"
        case "tabs":
            return wc.tabs.tabs.map { t in
                let sel = t.id == wc.tabs.selectedID ? "*" : " "
                let host = (t.core as? SwiftTermCore)?.helperSessionId != nil ? " host=helper" : ""
                return "\(sel) \(t.id.uuidString.prefix(8)) \(t.state) pid=\(t.core.shellPid)\(host) acct=\(t.account?.name ?? "-") \(t.shownTitle) [\(t.cwd)]"
            }.joined(separator: "\n")
        case "shell":
            wc.startShell(in: parts.count > 1 ? parts[1] : nil)
            return wc.tabs.selected.map { String($0.id.uuidString.prefix(8)) } ?? "pending"
        case "claude":
            guard parts.count > 1 else { return "error: claude <cwd> [configDir]" }
            let accounts = AccountDiscovery.discover()
            let account = parts.count > 2 ? accounts.first { $0.dir.path == parts[2] || $0.name == parts[2] } : accounts.first
            guard let account else { return "error: no such account" }
            wc.startSession(account: account, folder: parts[1])
            return wc.tabs.selected.map { String($0.id.uuidString.prefix(8)) } ?? "pending"
        case "select":
            guard parts.count > 1, let t = tab(parts[1]) else { return "error: no such tab" }
            wc.select(t.id); return "ok"
        case "send", "paste":
            guard parts.count > 2, let t = tab(parts[1]) else { return "error: \(cmd) <id> <text>" }
            if cmd == "send" { t.core.send(unescape(parts[2])) } else { t.core.paste(unescape(parts[2])) }
            return "ok"
        case "text":
            guard parts.count > 1, let t = tab(parts[1]) else { return "error: no such tab" }
            return t.core.visibleText()
        case "tscroll":
            // tscroll <id> [<position 0…1>|bottom] : scrolls the terminal, reports the V10 scroller state
            guard parts.count > 1, let t = tab(parts[1]), let core = t.core as? SwiftTermCore else { return "error: tscroll <id> [pos]" }
            return core.debugScroll(parts.count > 2 ? parts[2] : nil)
        case "close":
            guard parts.count > 1, let t = tab(parts[1]) else { return "error: no such tab" }
            wc.requestClose(t.id)
            return alertText(wc).map { "asks: " + $0 } ?? "ok"
        case "alert":
            // alert [button title]: the alert sheet on the window, or press one of its buttons
            guard parts.count > 1 else { return alertText(wc) ?? "none" }
            let title = parts.dropFirst().joined(separator: " ")
            if let a = MAsk.current { guard [a.question.yes, a.question.no].contains(title) else { return "error: no such button" }; a.answer(title == a.question.yes); return "ok" }
            guard let b = alertButtons(wc).first(where: { $0.title == title }) else { return "error: no such button" }
            b.performClick(nil); return "ok"
        case "png":
            guard parts.count > 1, let window = wc.window else { return "error: png <path>" }
            return MainWindowController.capture(window, to: parts[1]) ? "ok" : "error: capture failed"
        case "stats":
            return stats()
        case "ptyd":
            // M6: ptyd [list|stats|probe] — the luar-ptyd helper this instance uses (its own support folder).
            // The Outside Luar rows too: helper sessions must not show up there.
            let outside = MainWindowController.existing?.sessions.snapshot.outside.filter { !$0.ended }.map { "\($0.pid)" } ?? []
            return Ptyd.debug(parts.count > 1 ? parts[1] : "list") + "\noutside=[\(outside.joined(separator: ","))]"
        case "notice":
            // notice <id> [press]: the bar in the tab's pane (Resume, Restart…), and its action
            guard parts.count > 1, let t = tab(parts[1]) else { return "error: no such tab" }
            if parts.count > 2 { wc.resumeEnded(t.id); return "ok" }
            return t.notice.map { "\($0)" } ?? "none"
        case "dialog":
            // dialog [n]: the confirm card's words and buttons, or presses button n
            func find<T: NSView>(_ v: NSView?, _ type: T.Type) -> [T] { (v?.subviews ?? []).flatMap { ($0 as? T).map { [$0] } ?? find($0, type) } }
            guard let d = find(wc.window?.contentView, PageDialog.self).first else { return "none" }
            let buttons = find(d, MButton.self)
            if parts.count > 1 {
                guard let n = Int(parts[1]), buttons.indices.contains(n) else { return "error: no such button" }
                buttons[n].perform(); return "ok"
            }
            return (find(d, NSTextField.self).map(\.stringValue) + buttons.enumerated().map { "[\($0)] \($1.title)" }).joined(separator: "\n")
        case "toast":
            // toast [press]
            if Look.paper { return Toasts.debug(press: parts.count > 1) }
            if parts.count > 1, let b = MToast.current.flatMap({ $0.body.subviews.compactMap { $0 as? MButton }.first }) { b.perform(); return "ok" }
            return MToast.current?.body.text ?? "none"
        case "panel":
            // panel <details|preview|files|diff|tasks|pr> [width]
            guard parts.count > 1 else { return "error: panel <id> [width]" }
            wc.present()
            wc.showPanelPage(parts[1], width: parts.count > 2 ? Double(parts[2]) : nil)
            return "ok"
        case "show":
            // show <path or url>: the same route as a Cmd-click in the terminal
            guard parts.count > 1 else { return "error: show <path|url>" }
            let arg = parts.dropFirst().joined(separator: " ")
            if let u = URL(string: arg), u.scheme == "http" || u.scheme == "https" { OpenRouter.open(.web(u)) }
            else { OpenRouter.open(.file(URL(fileURLWithPath: (arg as NSString).expandingTildeInPath), line: nil)) }
            return "ok"
        case "demo":
            wc.present(); wc.loadDemo(); return "ok"
        case "attention":
            guard let a = MainWindowController.existing?.attention else { return "no window" }
            return "badge=\(a.badgeForDebug ?? "nil") dock=\(NSApp.dockTile.badgeLabel ?? "nil")\n" + a.debugLog.joined(separator: "\n")
        case "notif":
            // Notification permission as macOS reports it (badges need their own switch).
            guard Bundle.main.bundleIdentifier != nil else { return "unbundled" }
            let sem = DispatchSemaphore(value: 0)
            let box = Locked("timeout")
            UNUserNotificationCenter.current().getNotificationSettings { st in
                box.set("auth=\(st.authorizationStatus.rawValue) alert=\(st.alertSetting.rawValue) badge=\(st.badgeSetting.rawValue) sound=\(st.soundSetting.rawValue) style=\(st.alertStyle.rawValue)")
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 2)
            return box.get() + "  (settings: 2=enabled 1=disabled; style 0 none 1 banner 2 alert)"
        case "version":
            return buildStamp
        case "fda":
            return FullDiskAccess.report
        // resize: window resize tests (handleResize in ResizeCoordinator.swift)
        case "resize", "livedrag", "winch", "frame", "buffer":
            return handleResize(cmd, parts, wc)
        // R8: split panes (see handleR8 below)
        case "split", "closepane", "focus", "panes":
            return handleR8(cmd, parts, wc)
        // R3: drag a session into a split, unread shells (see handleR3 below)
        case "r3":
            return handleR3(parts, wc)
        // V8: many sessions (see handleV8 below)
        case "v8":
            return handleV8(parts, wc)
        // V3: sheets (see handleV3 below)
        case "sheet":
            return handleV3(parts, wc)
        // Spec 9c.3 T4: running subagents in the sidebar, background sessions (see handleSubagent below)
        case "subagent":
            return handleSubagent(parts, wc)
        // Spec 9c.3 T3: the project home sheet (ProjectHome.swift)
        case "projecthome":
            return ProjectHome.debug(Array(parts.dropFirst()), wc)
        // The New project sheet (NewProject.swift)
        case "newproject":
            return NewProjectContent.debug(Array(parts.dropFirst()), wc)
        // R5: interaction harness (see R5UI below)
        case "ui":
            return R5UI.handle(parts.dropFirst().joined(separator: " ").split(separator: " ").map(String.init), wc)
        default:
            return "error: unknown command \(cmd)"
        }
    }

    /// Cumulative CPU seconds, wakeups and memory for this process; callers diff two readings.
    private static func stats() -> String {
        var info = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        guard rc == 0 else { return "error: rusage" }
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let cpuNs = Double(info.ri_user_time + info.ri_system_time) * Double(tb.numer) / Double(tb.denom)
        return String(format: "cpu_s=%.3f idle_wakeups=%llu interrupt_wakeups=%llu footprint_mb=%.1f billed_energy=%llu",
                      cpuNs / 1e9, info.ri_pkg_idle_wkups, info.ri_interrupt_wkups,
                      Double(info.ri_phys_footprint) / 1_048_576, info.ri_billed_energy)
    }
}

// MARK: - R8 split panes (debug commands)

extension DebugControl {
    /// split [right|down]: same as ⌘D / ⇧⌘D. closepane [n]: the focused pane or pane n.
    /// focus <n|left|right|id>: pane index, neighbour, or a tab (prefix) to show/focus like the sidebar.
    /// panes: each pane (focused *, tab, attached, frame), overlap check, then every tab's attach state.
    fileprivate static func handleR8(_ cmd: String, _ parts: [String], _ wc: MainWindowController) -> String {
        let arg = parts.count > 1 ? parts[1] : nil
        switch cmd {
        case "split":
            wc.present()
            wc.split(arg == "down" ? .rows : .columns)
        case "closepane":
            wc.closePane(at: arg.flatMap { Int($0) } ?? wc.stage.focusedIndex)
        case "focus":
            guard let arg else { return "error: focus <n|left|right|id>" }
            if arg == "left" { wc.focusPane(-1) }
            else if arg == "right" { wc.focusPane(1) }
            else if let n = Int(arg), n < wc.stage.panes.count, arg.count == 1 {
                if let id = wc.stage.panes[n].tabID { wc.select(id) }
            } else if let t = wc.tabs.tabs.first(where: { $0.id.uuidString.lowercased().hasPrefix(arg.lowercased()) }) {
                wc.select(t.id)
            } else { return "error: no such pane or tab" }
        default:
            break
        }
        return wc.stage.debugDescription(tabs: wc.tabs) + "\n" + wc.debugAttachReport()
    }
}

// MARK: - R3 drag a session into a split, unread shells (debug commands)

extension DebugControl {
    /// r3 drag <tab|cur> <pane> <left|right|top|bottom|replace>: shows the drop highlight a drag there would show.
    /// r3 drop <tab|cur> <pane> <zone>: the drop itself (same code as a real drop). r3 end: clears the highlight.
    /// r3 theme <light|dark>: this run's appearance (not saved). r3 key <on|off>: pretend the window is key (or not). r3 unread: each tab's "new output since last focused" flag.
    fileprivate static func handleR3(_ parts: [String], _ wc: MainWindowController) -> String {
        let words = parts.dropFirst().flatMap { $0.split(separator: " ").map(String.init) }
        guard let sub = words.first else { return "error: r3 <drag|drop|end|unread>" }
        switch sub {
        case "drag", "drop":
            guard words.count == 4, let pane = Int(words[2]), let zone = TerminalStage.DropZone(rawValue: words[3]),
                  let t = words[1] == "cur" ? wc.tabs.selected : wc.tabs.tabs.first(where: { $0.id.uuidString.lowercased().hasPrefix(words[1].lowercased()) })
            else { return "error: r3 \(sub) <tab|cur> <pane> <left|right|top|bottom|replace>" }
            let r = wc.stage.debugDrop(tabID: t.id, pane: pane, zone: zone, commit: sub == "drop")
            return r + "\n" + wc.stage.debugDescription(tabs: wc.tabs)
        case "end":
            wc.stage.debugClearHighlight()
            return "ok"
        case "theme":
            NSApp.appearance = words.count > 1 && words[1] == "light" ? NSAppearance(named: .aqua) : NSAppearance(named: .darkAqua)
            return "ok"
        case "key":
            // A test instance's window is never key, so nothing counts as focused: pretend it is (on) or isn't (off).
            wc.tabs.windowIsKey = words.count > 1 ? words[1] == "on" : nil
            return "windowIsKey=\(String(describing: wc.tabs.windowIsKey))"
        case "group":
            // r3 group: the sidebar's By project / By account toggle (⌃⌘G), for the row-reuse check (review r3 P1-1).
            wc.toggleGrouping(nil)
            return "ok"
        case "unread":
            return wc.tabs.tabs.map { "\($0.id.uuidString.prefix(8)) newOutput=\($0.hasNewOutput) \($0.displayTitle)" }.joined(separator: "\n")
        default:
            return "error: r3 <drag|drop|end|unread>"
        }
    }
}

// MARK: - V8 many sessions (debug commands)

extension DebugControl {
    /// v8 report | seen <id> | keys <text> | pri | gov | governor <warning|critical|normal> [now]
    ///    | echo <id> [n] | trim <lines> | relief | frames start | frames stop
    /// `governor … now` skips the input-idle wait. (Hibernation and its sleep/wake commands were removed.) `frames` brackets a flow with the Bench vsync monitor (worst frame, drops).
    fileprivate static func handleV8(_ parts: [String], _ wc: MainWindowController) -> String {
        let rest = parts.count > 1 ? parts[1] : ""
        let words = (rest + (parts.count > 2 ? " " + parts[2] : "")).split(separator: " ").map(String.init)
        guard let sub = words.first else { return "error: v8 <report|seen|keys|pri|gov|governor|echo|trim|relief|frames>" }
        let arg = words.count > 1 ? words[1] : nil
        func tab(_ key: String?) -> TerminalTab? {
            guard let key else { return nil }
            return key == "cur" ? wc.tabs.selected : wc.tabs.tabs.first { $0.id.uuidString.lowercased().hasPrefix(key.lowercased()) }
        }
        switch sub {
        case "report":
            return SessionResources.report(tabs: wc.tabs, sampler: v8Sampler)
        case "seen":
            // Test instances never get a key window, so nothing is ever "seen": clear a tab's waiting mark.
            guard let t = tab(arg) else { return "error: v8 seen <id>" }
            wc.sessions.clearAttention(tabId: t.id)
            return "ok"
        case "keys":
            // Real key events through NSApp.sendEvent (local monitors see them), to the window's first
            // responder. Letters, digits and spaces only.
            guard let window = wc.window, words.count > 1 else { return "error: v8 keys <text>" }
            let text = words.dropFirst().joined(separator: " ")
            var sent = 0
            for ch in text {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: String(ch),
                                                   charactersIgnoringModifiers: String(ch), isARepeat: false, keyCode: 0) else { continue }
                    NSApp.sendEvent(e)
                }
                sent += 1
            }
            return "sent \(sent) key(s); first responder: \(String(describing: type(of: window.firstResponder as Any)))"
        case "pri":
            return wc.tabs.priority?.debugState() ?? "no priority"
        case "gov":
            return wc.tabs.governor?.debugState() ?? "no governor"
        case "governor":
            guard let g = wc.tabs.governor, let level = arg.flatMap(MemoryGovernor.Level.init(rawValue:)) else {
                return "error: v8 governor <warning|critical|normal> [now]"
            }
            let t0 = CACurrentMediaTime()
            g.changed(level, source: "debug", now: words.contains("now"))
            return String(format: "ok (main %.2f ms)\n", (CACurrentMediaTime() - t0) * 1000) + g.debugState()
        case "echo":
            guard let t = tab(arg) else { return "error: v8 echo <id> [n]" }
            return v8Echo(t, n: words.count > 2 ? Int(words[2]) ?? 20 : 20)
        case "trim":
            guard let n = arg.flatMap(Int.init), n >= 100 else { return "error: v8 trim <lines>" }
            let before = SessionResources.ownFootprint()
            for t in wc.tabs.tabs { (t.core as? SwiftTermCore)?.terminalView.changeScrollback(n) }
            let freed = malloc_zone_pressure_relief(nil, 0)
            return "footprint \(SessionResources.bytes(before)) → \(SessionResources.bytes(SessionResources.ownFootprint())) (relief \(SessionResources.bytes(UInt64(freed))))"
        case "relief":
            let before = SessionResources.ownFootprint()
            let m0 = SessionResources.mallocStats()
            let freed = malloc_zone_pressure_relief(nil, 0)
            let m1 = SessionResources.mallocStats()
            return "footprint \(SessionResources.bytes(before)) → \(SessionResources.bytes(SessionResources.ownFootprint())); malloc held \(SessionResources.bytes(m0.allocated)) → \(SessionResources.bytes(m1.allocated)) (relief \(SessionResources.bytes(UInt64(freed))))"
        case "frames":
            if arg == "start" {
                guard let view = wc.window?.contentView else { return "error: no window" }
                v8Vsync = VsyncMonitor()
                v8Vsync?.start(on: view)
                // Main-thread busy chunks over one refresh, with sampled stacks (Bench's StallMonitor).
                if !v8StallInstalled { StallMonitor.shared.install(busyFrom: 0); v8StallInstalled = true }
                StallMonitor.shared.start(thresholdNs: 16_666_667, sample: true)
                return "ok"
            }
            guard let m = v8Vsync else { return "error: v8 frames start first" }
            v8Vsync = nil
            var out = m.stop().sorted { $0.key < $1.key }.map { "\($0.key)=\(String(format: "%.2f", $0.value))" }.joined(separator: " ")
            let stalls = StallMonitor.shared.stop().stalls.sorted { $0.durationNs > $1.durationNs }
            out += String(format: "\nmain stalls over one frame: %d, worst %.1f ms", stalls.count, Double(stalls.first?.durationNs ?? 0) / 1e6)
            let top = stalls.prefix(3)
            let syms = BenchSymbols.symbolicate(Set(top.flatMap { $0.samples.flatMap { $0 } }))
            for st in top {
                out += String(format: "\n  %.1f ms (%d samples): ", Double(st.durationNs) / 1e6, st.samples.count)
                    + BenchChild.summarize(st.samples, syms, limit: 6).joined(separator: " | ")
            }
            return out
        default:
            return "error: unknown v8 command \(sub)"
        }
    }

    private static let v8Sampler = CPUSampler()
    private static var v8Vsync: VsyncMonitor?
    private static var v8StallInstalled = false

    /// Keystroke → buffer latency in a Claude prompt: types "x" into the pty, waits for it to show on the
    /// input row, erases it. The run loop keeps turning meanwhile (a debug command; the UI never does this).
    private static func v8Echo(_ t: TerminalTab, n: Int) -> String {
        // A fresh session shows a placeholder in its input row; any readable input row will do.
        guard PromptProbe.inspect(t.core.visibleText()) != .unknown else { return "error: no Claude prompt on screen" }
        var lat: [Double] = []
        for _ in 0..<max(1, min(n, 100)) {
            let t0 = CACurrentMediaTime()
            t.core.send("x")
            while CACurrentMediaTime() - t0 < 1 {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.0005))
                if PromptProbe.inspect(t.core.visibleText()) == .typed("x") { lat.append((CACurrentMediaTime() - t0) * 1000); break }
            }
            t.core.send("\u{7f}")
            let t1 = CACurrentMediaTime()
            while CACurrentMediaTime() - t1 < 1 {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002))
                if PromptProbe.inspect(t.core.visibleText()) != .typed("x") { break }
            }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        guard !lat.isEmpty else { return "error: no echo seen" }
        let s = lat.sorted()
        return String(format: "n=%d median=%.1fms p95=%.1fms max=%.1fms (pty write → glyph in buffer)",
                      s.count, s[s.count / 2], s[min(s.count - 1, Int(Double(s.count) * 0.95))], s.last!)
    }
}

// MARK: - V3 sheets (debug commands)

extension DebugControl {
    /// sheet <settings|accounts|activity|usage|launcher|resume:/path>: opens it as the window does.
    /// sheet close: dismisses it. sheet: the open sheet's id. sheet timing: present → first draw of the last one.
    fileprivate static func handleV3(_ parts: [String], _ wc: MainWindowController) -> String {
        guard parts.count > 1 else {
            return "open=\(wc.sheetID ?? "none") launcher=\(wc.launcher != nil) last_released=\(wc.lastSheetReleased)"
        }
        switch parts[1] {
        case "close": wc.dismissSheet(); return "ok"
        case "timing": return wc.lastSheetTiming
        default:
            wc.present()
            wc.presentSheet(parts.dropFirst().joined(separator: " "))
            return "open=\(wc.sheetID ?? "none")"
        }
    }
}

// MARK: - T4 subagents (debug commands)

extension DebugControl {
    /// subagent [list]: the selected session's agents (running or not, as Details has them) and the watchers.
    /// subagent rows: the sidebar's subagent rows as drawn. subagent bg: background sessions.
    /// subagent attach <job>: opens a background session in a tab (`claude attach`).
    fileprivate static func handleSubagent(_ parts: [String], _ wc: MainWindowController) -> String {
        let arg = parts.count > 2 ? parts[2] : ""
        switch parts.count > 1 ? parts[1] : "list" {
        case "list":
            let s = wc.tabs.selectedID.flatMap { wc.sessions.snapshot.session($0) }
            let head = s.map { "session isClaude=\($0.isClaude) sid=\($0.claudeSessionId?.prefix(8) ?? "-") status=\($0.status) agents=\($0.agents.count)\n" }
                ?? "no session\n"
            return head + wc.sessions.debugSubagentWatchers() + "\n" + (s?.agents ?? []).enumerated().map { i, a in
                "\(i) \(a.id) running=\(a.running) failed=\(a.failed) \(SubagentInfo.compact(a.elapsed())) type=\(a.agentType) desc=\"\(a.description)\""
            }.joined(separator: "\n")
        case "rows": return wc.sidebarDebugAgentRows()
        case "bg":
            return wc.sessions.snapshot.outside.filter(\.isBackground)
                .map { "\($0.jobId ?? "") \($0.status) \($0.projectName) acct=\($0.account.name)" }.joined(separator: "\n")
        case "attach":
            guard let o = wc.sessions.snapshot.outside.first(where: { $0.isBackground && ($0.jobId ?? "").hasPrefix(arg) }) else { return "error: no bg \(arg)" }
            wc.attachBackground(o)
            return "attaching \(o.jobId ?? "")"
        default: return "error: subagent list|rows|bg|attach <job>"
        }
    }
}

// MARK: - R5 interaction harness (debug commands)

/// ui <fr|at|click|dclick|rclick|drag|down|up|hover|key|find|dump|rc|outline|scroll|force|activate|kbnav>:
/// synthesised in-process mouse and key events (no Accessibility permission), first responder and hit-test
/// reports. Coordinates are window points from the top-left. From the r5 interaction sweep's harness.
@MainActor
enum R5UI {
    static var evNo = 100

    static func desc(_ v: NSView?) -> String {
        guard let v else { return "nil" }
        var s = String(describing: type(of: v))
        if (v as? MInteractiveView)?.isSelected == true { s += " SELECTED" }
        if let t = v.toolTip, !t.isEmpty { s += " tip=\"\(t.prefix(40))\"" }
        if let l = v.accessibilityLabel(), !l.isEmpty { s += " label=\"\(l.prefix(40))\"" }
        return s
    }

    static func topLeft(_ v: NSView, in w: NSWindow) -> NSRect {
        let r = v.convert(v.bounds, to: nil)
        let h = w.contentView!.frame.height
        return NSRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    static func winPoint(_ x: Double, _ y: Double, _ w: NSWindow) -> NSPoint {
        NSPoint(x: x, y: w.contentView!.frame.height - y)
    }

    static func hit(_ x: Double, _ y: Double, _ w: NSWindow) -> NSView? {
        let p = winPoint(x, y, w)
        guard let sv = w.contentView?.superview else { return nil }
        return sv.hitTest(sv.convert(p, from: nil))
    }

    static func mods(_ s: String?) -> NSEvent.ModifierFlags {
        var m: NSEvent.ModifierFlags = []
        for c in (s ?? "").split(separator: "+") {
            switch c { case "cmd": m.insert(.command); case "shift": m.insert(.shift); case "opt": m.insert(.option); case "ctrl": m.insert(.control); default: break }
        }
        return m
    }

    static func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double, _ w: NSWindow, clicks: Int = 1, mods: NSEvent.ModifierFlags = []) {
        evNo += 1
        guard let e = NSEvent.mouseEvent(with: type, location: winPoint(x, y, w), modifierFlags: mods,
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                         context: nil, eventNumber: evNo, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1) else { return }
        // NSWindow.sendEvent activates an inactive app on a mouse-down (_handleLeftMouseDownEvent): a test
        // instance must never take the person's focus, so deliver straight to the view under the point.
        guard NSApp.isActive else {
            guard let v = hit(x, y, w) else { return }
            switch type {
            case .leftMouseDown: v.mouseDown(with: e)
            case .leftMouseUp: v.mouseUp(with: e)
            case .leftMouseDragged: v.mouseDragged(with: e)
            case .rightMouseDown: v.rightMouseDown(with: e)
            case .rightMouseUp: v.rightMouseUp(with: e)
            case .mouseMoved: v.mouseMoved(with: e)
            default: break
            }
            return
        }
        w.sendEvent(e)
    }

    /// What NSWindow.sendEvent does for a click in the key window: local monitors see it, the hit view
    /// becomes first responder if it accepts it during a mouse-down, then mouseDown / mouseUp (the up is
    /// queued first so a tracking loop such as NSTableView's can take it).
    static func direct(_ x: Double, _ y: Double, _ w: NSWindow, clicks: Int, mods: NSEvent.ModifierFlags, right: Bool) {
        guard let v = hit(x, y, w) else { return }
        evNo += 1
        func ev(_ t: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: t, location: winPoint(x, y, w), modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: w.windowNumber, context: nil, eventNumber: evNo, clickCount: clicks, pressure: 1)
        }
        guard let down = ev(right ? .rightMouseDown : .leftMouseDown), let up = ev(right ? .rightMouseUp : .leftMouseUp) else { return }
        KeyboardNav.observe(down)
        KeyboardNav.simulatingMouseDown = true
        if v.acceptsFirstResponder, w.firstResponder !== v { w.makeFirstResponder(v) }
        KeyboardNav.simulatingMouseDown = false
        if right { v.rightMouseDown(with: down); v.rightMouseUp(with: up); return }
        NSApp.postEvent(up, atStart: false)
        v.mouseDown(with: down)
        if NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) != nil { v.mouseUp(with: up) }
    }

    static func frs(_ w: NSWindow) -> String {
        var r = w.firstResponder
        var name = r.map { String(describing: type(of: $0)) } ?? "nil"
        if let ed = r as? NSTextView, ed.isFieldEditor, let d = ed.delegate as? NSView { name = "fieldEditor(\(desc(d.superview ?? d)))" ; r = d }
        else if let v = r as? NSView { name = desc(v) }
        return "firstResponder=\(name) key=\(w.isKeyWindow) appActive=\(NSApp.isActive)"
    }

    static func walk(_ v: NSView, _ depth: Int, _ out: inout [(NSView, Int)]) {
        out.append((v, depth))
        for s in v.subviews where !s.isHidden { walk(s, depth + 1, &out) }
    }

    static func handle(_ a: [String], _ wc: MainWindowController) -> String {
        guard let w = wc.window as? LuarWindow, let sub = a.first else { return "error: ui <fr|at|click|hover|key|type|find|dump|force>" }
        func d(_ i: Int) -> Double { i < a.count ? Double(a[i]) ?? 0 : 0 }
        switch sub {
        case "force": w.snapshotMode = a.count > 1 ? a[1] == "on" : true; return frs(w)
        case "kbnav": return "keyboardNavigating=\(KeyboardNav.active)"
        case "hide": NSApp.hide(nil); return "hidden=\(NSApp.isHidden)"
        // Never activate a test instance: it would take the person's keyboard focus (it did, once).
        case "activate": w.orderFrontRegardless(); return frs(w)
        case "fr": return frs(w)
        case "frame": return "content=\(w.contentView!.frame) win=\(w.frame)"
        case "at":
            var v = hit(d(1), d(2), w); var chain: [String] = []
            while let x = v, chain.count < 8 { chain.append(desc(x)); v = x.superview }
            return chain.joined(separator: "\n  < ")
        case "click", "dclick", "rclick":
            let x = d(1), y = d(2), m = mods(a.count > 3 ? a[3] : nil)
            let n = sub == "dclick" ? 2 : 1
            let target = desc(hit(x, y, w))
            if !NSApp.isActive {
                // An inactive app (screen locked, another app in front) drops in-process clicks in
                // NSWindow.sendEvent; deliver them the way the window would instead.
                for i in 1...n { direct(x, y, w, clicks: i, mods: m, right: sub == "rclick") }
            } else if sub == "rclick" { mouse(.rightMouseDown, x, y, w, mods: m); mouse(.rightMouseUp, x, y, w, mods: m) }
            else {
                for i in 1...n { mouse(.leftMouseDown, x, y, w, clicks: i, mods: m); mouse(.leftMouseUp, x, y, w, clicks: i, mods: m) }
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            return "clicked \(target)\n" + frs(w)
        case "drag":
            let x1 = d(1), y1 = d(2), x2 = d(3), y2 = d(4)
            if !NSApp.isActive {
                // Delivered straight to the view while inactive (no activation), and a view may start a drag or
                // tracking loop in mouseDown that waits for the rest: queue the moves and the up first, as
                // direct() does for clicks, or the instance hangs (QA round 1).
                guard let v = hit(x1, y1, w) else { return "no view at \(x1),\(y1)" }
                func ev(_ t: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent? {
                    evNo += 1
                    return NSEvent.mouseEvent(with: t, location: winPoint(x, y, w), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: evNo, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1)
                }
                guard let down = ev(.leftMouseDown, x1, y1) else { return frs(w) }
                for i in 1...6 { let t = Double(i) / 6; if let e = ev(.leftMouseDragged, x1 + (x2 - x1) * t, y1 + (y2 - y1) * t) { NSApp.postEvent(e, atStart: false) } }
                if let up = ev(.leftMouseUp, x2, y2) { NSApp.postEvent(up, atStart: false) }
                v.mouseDown(with: down)
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                return frs(w)
            }
            mouse(.leftMouseDown, x1, y1, w)
            for i in 1...6 { let t = Double(i) / 6; mouse(.leftMouseDragged, x1 + (x2 - x1) * t, y1 + (y2 - y1) * t, w) }
            mouse(.leftMouseUp, x2, y2, w)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            return frs(w)
        case "down": mouse(.leftMouseDown, d(1), d(2), w); return frs(w)
        case "up": mouse(.leftMouseUp, d(1), d(2), w); RunLoop.main.run(until: Date().addingTimeInterval(0.05)); return frs(w)
        case "hover":
            // The made-up pointer rests there from now on (`hover off`: nowhere), as a real one would.
            #if DEBUG
            if a.count < 3 { Film.pointer = a.count > 1 ? NSPoint(x: -100, y: -100) : nil } else { Film.pointer = winPoint(d(1), d(2), w) }
            Hover.ask(in: w, .moved)
            #endif
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            return "hover \(Hover.lit(in: w).map { desc($0) }.joined(separator: " | "))"
        case "key":
            // key <keyCode> [chars] [mods]
            let code = UInt16(a.count > 1 ? Int(a[1]) ?? 0 : 0)
            let chars = a.count > 2 && a[2] != "-" ? a[2].replacingOccurrences(of: "\\e", with: "\u{1B}").replacingOccurrences(of: "\\r", with: "\r") : ""
            let m = mods(a.count > 3 ? a[3] : nil)
            for t in [NSEvent.EventType.keyDown, .keyUp] {
                guard let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: m, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                               isARepeat: false, keyCode: code) else { continue }
                NSApp.sendEvent(e)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            return frs(w)
        case "type":
            // type <words>: as if typed into the field that has the keyboard (key events reach no text view while the app is inactive)
            guard let tv = w.firstResponder as? NSTextView else { return "error: no field has the keyboard, " + frs(w) }
            tv.insertText(a.dropFirst().joined(separator: " "), replacementRange: tv.selectedRange())
            return frs(w)
        case "find":
            let q = a.dropFirst().joined(separator: " ").lowercased()
            var all: [(NSView, Int)] = []
            walk(w.contentView!.superview ?? w.contentView!, 0, &all)
            var out: [String] = []
            for (v, _) in all {
                let hay = (desc(v) + " " + ((v as? MRow)?.title ?? "")).lowercased()
                if hay.contains(q) { out.append("\(desc(v))  frame(tl)=\(topLeft(v, in: w).integral)") }
            }
            return out.prefix(400).joined(separator: "\n")
        case "dump":
            let maxD = Int(a.count > 1 ? a[1] : "40") ?? 40
            var all: [(NSView, Int)] = []
            walk(w.contentView!.superview ?? w.contentView!, 0, &all)
            return all.filter { $0.0 is MInteractiveView || $0.0 is NSControl || $0.0 is MTextField || $0.0.acceptsFirstResponder }.prefix(maxD * 5).map {
                "\(String(repeating: " ", count: min($0.1, 12)))\(desc($0.0)) \(topLeft($0.0, in: w).integral) fr=\($0.0.acceptsFirstResponder)"
            }.joined(separator: "\n")
        case "rc":
            // responder chain of current first responder
            var r: NSResponder? = w.firstResponder; var out: [String] = []
            while let x = r, out.count < 14 { out.append(String(describing: type(of: x))); r = x.nextResponder }
            return out.joined(separator: " > ")
        case "outline":
            var all: [(NSView, Int)] = []
            walk(w.contentView!.superview ?? w.contentView!, 0, &all)
            guard let o = all.compactMap({ $0.0 as? NSOutlineView }).first else { return "no outline" }
            let row = Int(a.count > 1 ? a[1] : "0") ?? 0
            let op = a.count > 2 ? a[2] : "state"
            guard let item = o.item(atRow: row) else { return "no item" }
            switch op {
            case "collapse": o.collapseItem(item)
            case "collapsec": o.collapseItem(item, collapseChildren: true)
            case "expand": o.expandItem(item)
            case "async": DispatchQueue.main.async { o.collapseItem(item); FileHandle.standardError.write("R5UI async collapse -> \(o.isItemExpanded(item))\n".data(using: .utf8)!) }
            case "animator": o.animator().collapseItem(item)
            case "reload": o.reloadItem(item, reloadChildren: true); o.collapseItem(item)
            case "reloaddata": o.reloadData(); o.collapseItem(item)
            case "info": return "delegate=\(String(describing: o.delegate)) sel=\(o.selectedRow) autosave=\(o.autosaveExpandedItems) indent=\(o.indentationPerLevel) itemClass=\(type(of: item)) isNSObject=\(item is NSObject) numRows=\(o.numberOfRows)"
            default: break
            }
            return "row \(row) expanded=\(o.isItemExpanded(item)) rows=\(o.numberOfRows) expandable=\(o.isExpandable(item)) level=\(o.level(forItem: item))"
        case "scrollers":
            // scrollers: every visible scroll view in the app's windows, and whether its content keeps clear of the
            // knob's track (DESIGN.md §3 "Scroller"): clip vs frame, and the right-most edge any document subview reaches.
            var out: [String] = []
            for win in NSApp.windows where win.isVisible {
                guard let root = win.contentView?.superview ?? win.contentView else { continue }
                var all: [(NSView, Int)] = []
                walk(root, 0, &all)
                for case let sv as NSScrollView in all.map(\.0) {
                    guard sv.window != nil, sv.frame.width > 0, !sv.isHiddenOrHasHiddenAncestor else { continue }
                    let track = sv.bounds.maxX - MScroll.edgeInset - MScroll.hoverWidth
                    var reach: CGFloat = 0
                    if let doc = sv.documentView {
                        var subs: [(NSView, Int)] = []
                        walk(doc, 0, &subs)
                        for (v, _) in subs where v !== doc && v.frame.width > 0 {
                            let r = v.convert(v.bounds, to: sv).intersection(sv.convert(sv.contentView.bounds, from: sv.contentView))
                            if !r.isNull { reach = max(reach, r.maxX) }
                        }
                    }
                    let reserved = (sv.contentView as? MClipView)?.reserved ?? .zero
                    let doc = sv.documentView.map { String(describing: type(of: $0)) } ?? "-"
                    let overlay = MScroll.isOverlay(sv)
                    let ok = reach <= track + 0.5 || !overlay
                    out.append("\(ok ? "ok " : "BAD") win=\(win.className) doc=\(doc) w=\(Int(sv.frame.width)) clip=\(Int(sv.contentView.frame.width)) reserved=\(Int(reserved.width))x\(Int(reserved.height)) reach=\(Int(reach.rounded())) track=\(Int(track)) h=\(sv.hasHorizontalScroller) style=\(overlay ? "overlay" : "legacy")")
                }
            }
            return out.joined(separator: "\n")
        case "scroll":
            // scroll <classNameContains> <y|get>
            var all: [(NSView, Int)] = []
            walk(w.contentView!.superview ?? w.contentView!, 0, &all)
            let key = a.count > 1 ? a[1] : ""
            guard let sv = all.compactMap({ $0.0 as? NSScrollView }).first(where: { String(describing: $0.documentView.map { type(of: $0) }).contains(key) }) else { return "no scroll view for \(key)" }
            if a.count > 2, a[2] != "get", let y = Double(a[2]) {
                sv.contentView.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(sv.contentView)
            }
            return "offset=\(sv.contentView.bounds.origin.y) docH=\(sv.documentView?.frame.height ?? 0) viewH=\(sv.contentView.bounds.height)"
        default: return "error: unknown ui \(sub)"
        }
    }
}
