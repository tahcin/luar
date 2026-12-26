#if DEBUG
import AppKit

// The pictures and the short film in the readme: the app's own window, off screen, with a made-up day in it.
// scripts/public/pictures.sh runs it.
//
//   MOCHI_LOOK=akari MOCHI_SUPPORT_DIR=<scratch> <app> --component-png readme <folder> --debug-control --samples <json> [--light] [--film]
//
// Two accounts, work and private life: that is what several accounts are for.
@MainActor enum ReadmePictures {
    private struct Sample: Decodable {
        struct File: Decodable { var path: String; var add: Int; var del: Int }
        var key: String, title: String, project: String, branch: String?, lantern: String, wants: Bool, voice: String, elapsed: Double?, files: [File], ahead: Int, context: Double?, text: String
    }

    static func run(to folder: String, _ args: [String]) -> Never {
        let films = args.contains("--film"), light = args.contains("--light"), look = light ? "light" : "dark"
        guard Look.akari, MainWindowController.isTestInstance, !AppCopy.isInstalled, let i = args.firstIndex(of: "--samples"), i + 1 < args.count, let data = FileManager.default.contents(atPath: args[i + 1]),
              let all = try? JSONDecoder().decode([Sample].self, from: data) else { print("needs MOCHI_LOOK=akari, --debug-control and --samples <json>"); exit(2) }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        app.finishLaunching()
        DT.registerFonts()
        MMotion.movesOffscreen = true
        SwiftTermCore.useMetal = false   // the window server can't photograph a Metal layer of a window off every screen
        let panel = PanelSample(state: "working", busy: false, empty: false)
        let wc = MainWindowController.shared
        guard let w = wc.window as? MochiWindow, let akari = wc.akari else { exit(1) }
        w.snapshotMode = true
        w.setFrameAutosaveName("")
        w.setFrame(NSRect(x: -5000, y: -5000, width: films ? 1120 : 1440, height: films ? 700 : 900), display: false)

        var day = SideSample.make(busy: false, accounts: 1)
        day.accounts[0].crest = "whirl"
        day.accounts.append(.init(id: "private", name: "Private", crest: "ginkgo", used: 0.21, words: "Lasts until its reset"))
        for i in day.sessions.indices {
            if day.sessions[i].account != "work" { day.sessions[i].account = "private" }
            if day.sessions[i].face.state == .resting { day.sessions[i].face.state = .seen; day.sessions[i].face.line = "The records are in place"; day.sessions[i].face.word = "Done" }
        }
        var ids: [String: UUID] = [:]
        for s in all {
            let tab = wc.tabs.open(Launch(kind: .shell, cwd: NSTemporaryDirectory(), configDir: nil), account: nil, theme: wc.theme)
            tab.poseAsClaude = true
            let f = NSTemporaryDirectory() + "luar-readme-\(tab.id.uuidString.prefix(8)).txt"
            try? s.text.write(toFile: f, atomically: true, encoding: .utf8)
            tab.core.send("clear; cat '\(f)'; rm -f '\(f)'; read -rs\r")
            var facts = PaneFacts(id: tab.id, title: s.title, project: s.project, projectPath: "/tmp", branch: s.branch, lantern: LanternState(rawValue: s.lantern) ?? .idle, isShell: false, wantsYou: s.wants, voice: s.voice)
            facts.clock = s.elapsed.map { Date().addingTimeInterval(-$0) }
            facts.files = s.files.map { .init(path: $0.path, added: $0.add, removed: $0.del) }
            facts.counted = true; facts.ahead = s.ahead; facts.contextLeft = s.context
            facts.account = .init(id: "work", name: "Work", crest: "whirl", used: 0.38, standing: .fine, says: "Work")
            PaneKeeper.posed[tab.id] = facts
            ids[s.key] = tab.id
            // the same one in the sidebar
            if let i = day.sessions.firstIndex(where: { $0.face.title == s.title }) {
                let o = day.sessions[i].face
                var n = SessionFace(id: tab.id, title: o.title, state: o.state, line: o.line, since: o.since, subagents: o.subagents, word: o.word)
                n.beats = o.beats
                day.sessions[i].face = n
            }
        }
        guard let first = ids["work"], let second = ids["asks"] else { print("the samples need a \"work\" and an \"asks\""); exit(2) }
        func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func show(_ id: UUID) { wc.tabs.select(id); day.selected = id; akari.sample = day; wc.sync(); wc.pane.sidePanel.setContext(panel.context) }
        func face(_ id: UUID, _ change: (inout SideSession) -> Void) {
            if let i = day.sessions.firstIndex(where: { $0.face.id == id }) { change(&day.sessions[i]) }
            day.wantsYou = SessionFace.wantingYou(day.sessions.map(\.face))
        }
        wc.isOpen = true
        w.orderFrontRegardless()
        akari.change(glides: false) { $0.panelWanted = !films; $0.panelAsked = !films }
        show(first)
        wait(3.5)
        for p in wc.stage.panes { p.blocksOverlay.isHidden = true }
        // the window hands it the real session every time something changes
        for _ in 0..<20 { wc.pane.sidePanel.setContext(panel.context); wait(0.15) }
        // Not Overview: it speaks of the Mac it runs on.
        wc.pane.sidePanel.show("diff")
        for _ in 0..<20 { wc.pane.sidePanel.setContext(panel.context); wait(0.15) }
        for v in MainWindowController.terminalViews(in: w.contentView) { v.suspendsRenderingWhenNotVisible = false }
        wait(0.5)

        var ok = true
        if !films {
            akari.sidebar.reveal()
            wc.pane.sidePanel.setContext(panel.context)
            w.contentView?.layoutSubtreeIfNeeded()
            wait(0.4)
            ok = MainWindowController.capture(w, to: "\(folder)/window-\(look).png")
        } else {
            let frames = "\(folder)/frames-\(look)"
            try? FileManager.default.removeItem(atPath: frames)
            try? FileManager.default.createDirectory(atPath: frames, withIntermediateDirectories: true)
            face(second) { $0.face.state = .working; $0.face.line = "Reading the test"; $0.unseen = false }
            akari.sample = day
            wait(0.6)
            let film = Recorder(w, frames)
            // Two are at work. One of them needs an answer: its lantern lights up. Inbox puts it first; there it is.
            let steps: [(Double, () -> Void)] = [
                (1.2, { face(first) { $0.face.line = "Running the tests"; $0.face.beats += 1 }; akari.sample = day }),
                (1.4, { face(second) { $0.face.state = .needs; $0.face.line = "Wants to run the browser tests"; $0.face.word = "Needs you"; $0.unseen = true }; akari.sample = day }),
                (1.8, { akari.sidebar.top.views.selectedIndex = 1; akari.sidebar.top.onStyle?(.inbox) }),
                (1.5, { face(second) { $0.unseen = false }; show(second) }),
                (2.6, {}),
            ]
            for (after, act) in steps { film.roll(after); act() }
            film.roll(0.4)
            ok = film.finish()
        }
        for t in wc.tabs.tabs { t.core.terminate() }
        wait(0.3)
        panel.remove()
        exit(ok ? 0 : 1)
    }

    /// The window as it is on the (off-screen) screen, thirty times a second. `frames.txt` says how long each one stood,
    /// so a frame that came late doesn't make the film quicker.
    private final class Recorder {
        private let window: NSWindow, folder: String, queue = DispatchQueue(label: "readme.film"), start = CACurrentMediaTime()
        private var times: [Double] = []
        init(_ w: NSWindow, _ f: String) { window = w; folder = f }

        func roll(_ seconds: Double) {
            let end = CACurrentMediaTime() + seconds
            while CACurrentMediaTime() < end {
                let t = CACurrentMediaTime()
                shoot(t - start)
                RunLoop.main.run(until: Date().addingTimeInterval(max(0.004, 1.0 / 30 - (CACurrentMediaTime() - t))))
            }
        }
        private func shoot(_ t: Double) {
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
                  let i = unsafeBitCast(f, to: Capture.self)(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue() else { return }
            let n = times.count, path = "\(folder)/\(String(format: "%04d", n)).jpg"
            times.append(t)
            queue.async { try? NSBitmapImageRep(cgImage: i).representation(using: .jpeg, properties: [.compressionFactor: 0.95])?.write(to: URL(fileURLWithPath: path)) }
        }
        /// For ffmpeg's `concat`.
        func finish() -> Bool {
            queue.sync {}
            var list = "ffconcat version 1.0\n"
            for (n, t) in times.enumerated() { list += String(format: "file %04d.jpg\nduration %.4f\n", n, (n + 1 < times.count ? times[n + 1] : t + 1.0 / 30) - t) }
            print("\(times.count) frames in \(String(format: "%.1f", times.last ?? 0)) s")
            return times.count > 30 && (try? list.write(toFile: folder + "/frames.txt", atomically: true, encoding: .utf8)) != nil
        }
    }
}
#endif
