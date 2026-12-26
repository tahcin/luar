import AppKit
import PtydProto

/// Whether macOS lets a session read its own folder, asked before the session starts.
///
/// Full Disk Access is not the whole answer. macOS also keeps an answer per app for Desktop, Documents and
/// Downloads, and a stale "no" there wins over Full Disk Access: on 2026-12-19 every tab in ~/Desktop failed with
/// "Operation not permitted" while FullDiskAccess (and System Settings) said all was well. Forgetting that one
/// answer (`tccutil reset`) fixed it at once, with nothing restarted.
enum FolderAccess {
    /// How long the main thread waits for the answer. A local folder takes well under a millisecond.
    private static let patience: TimeInterval = 0.05
    /// When a folder that doesn't answer (a dead server, a disk spinning up, macOS asking) gets a line about it,
    /// and when the start is given up.
    private static let slowAfter: TimeInterval = 1
    private static let giveUpAfter: TimeInterval = Ptyd.isTestInstance
        ? ProcessInfo.processInfo.environment["MOCHI_TEST_GIVE_UP"].flatMap(Double.init) ?? 30 : 30

    /// Test instances: a file listing folders to report as blocked (FolderProbe.read), and what to run in place of
    /// tccutil. Without the second, a test instance never resets anything.
    private static let testList = Ptyd.isTestInstance ? ProcessInfo.processInfo.environment["MOCHI_TEST_BLOCKED"] : nil
    private static let testTool = ProcessInfo.processInfo.environment["MOCHI_TEST_TCCUTIL"]

    /// A `swift build` binary isn't an app macOS keeps answers for: its folder access is its launcher's.
    private static var applies: Bool { Bundle.main.bundleIdentifier != nil || testList != nil }

    enum Verdict { case ok, blocked, missing }

    /// Reads a folder so that macOS asks about it now. Comes back when that is answered. Off main.
    static func touch(_ folder: String) { _ = FolderProbe.read((folder as NSString).expandingTildeInPath, blockedList: testList) }

    /// Mochi's view, then the helper's: once the Mochi that started it is gone, the helper is the process macOS
    /// judges. Off main: a dead network volume never answers, not even to say whether the folder exists.
    private static func read(_ folder: String) -> Verdict {
        let mine = FolderProbe.read(folder, blockedList: testList)
        switch mine {
        case .blocked: return applies ? .blocked : .ok
        case .other:
            // Unreadable by plain Unix permissions is the shell's to explain; gone means HOME instead.
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: folder, isDirectory: &isDir) && isDir.boolValue ? .ok : .missing
        case .ok: return applies && Ptyd.enabled && Ptyd.folderAccess(folder) == .blocked ? .blocked : .ok
        }
    }

    /// Who waits for which folder. One look per folder at a time: ten tabs on a dead volume must not tie up ten
    /// threads that never come back.
    private static let looking = Locked<[String: [@Sendable (Verdict) -> Void]]>([:])
    private static let lookLock = NSLock()

    private static func look(_ folder: String, _ answer: @escaping @Sendable (Verdict) -> Void) {
        let path = (folder as NSString).expandingTildeInPath
        lookLock.lock()
        var all = looking.get()
        let first = all[path] == nil
        all[path, default: []].append(answer)
        looking.set(all)
        lookLock.unlock()
        guard first else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let v = read(path)
            lookLock.lock()
            var all = looking.get()
            let waiting = all.removeValue(forKey: path) ?? []
            looking.set(all)
            lookLock.unlock()
            for w in waiting { w(v) }
        }
    }

    /// The verdict if it comes at once. Otherwise nil, and `late` gets it on the main thread whenever it does.
    @MainActor
    static func check(_ folder: String, late: @escaping @MainActor (Verdict) -> Void) -> Verdict? {
        let state = Locked<(verdict: Verdict?, late: Bool)>((nil, false))
        let lock = NSLock()
        let sem = DispatchSemaphore(value: 0)
        look(folder) { v in
            lock.lock()
            let tooLate = state.get().late
            state.set((v, tooLate))
            lock.unlock()
            sem.signal()
            if tooLate { DispatchQueue.main.async { MainActor.assumeIsolated { late(v) } } }
        }
        _ = sem.wait(timeout: .now() + patience)
        lock.lock()
        defer { lock.unlock() }
        if let v = state.get().verdict { return v }
        state.set((nil, true))
        return nil
    }

    /// Runs `run` once the folder is known to be readable: in the same turn, as good as always. A folder that
    /// doesn't answer holds back only this start, never Mochi; a blocked one gets the explanation and the fix.
    @MainActor
    static func ensure(_ folder: String, then run: @escaping @MainActor () -> Void) {
        let answered = Locked(false), gaveUp = Locked(false)
        let name = (folder as NSString).lastPathComponent
        let now = check(folder) { v in
            guard !gaveUp.get() else { return }   // the person has been told it won't start
            answered.set(true)
            decide(v, folder, run)
        }
        if let now { decide(now, folder, run); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + min(slowAfter, giveUpAfter / 2)) {
            MainActor.assumeIsolated {
                guard !answered.get(), let w = MainWindowController.existing?.window else { return }
                MToast.show("Waiting for “\(name)” to answer. The session starts when it does.", symbol: "hourglass", in: w)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + giveUpAfter) {
            MainActor.assumeIsolated {
                guard !answered.get() else { return }
                gaveUp.set(true)
                guard let w = MainWindowController.existing?.window else { return }
                MToast.show("“\(name)” doesn’t answer, so the session wasn’t started.", symbol: "exclamationmark.triangle",
                            action: (title: "Retry", handler: { ensure(folder, then: run) }), in: w, duration: 20)
            }
        }
    }

    @MainActor
    private static func decide(_ v: Verdict, _ folder: String, _ run: @escaping @MainActor () -> Void) {
        if v == .blocked { explain(folder, afterReset: false, then: run) } else { run() }
    }

    // MARK: The fix

    /// The privacy answer macOS keeps for this folder by itself, if it is one of the three it has for every app.
    struct Service: Equatable {
        var name: String      // as System Settings calls it
        var tcc: String       // as tccutil calls it
    }

    static func service(for folder: String, home: String = NSHomeDirectory()) -> Service? {
        let path = (folder as NSString).expandingTildeInPath
        // A link into ~/Desktop is judged as ~/Desktop (and the home folder may itself be behind a link).
        func resolved(_ s: String) -> String { realpath(s, nil).map { p in defer { free(p) }; return String(cString: p) } ?? s }
        let real = resolved(path), homes = [home, resolved(home)]
        for (name, tcc) in [("Desktop", "SystemPolicyDesktopFolder"), ("Documents", "SystemPolicyDocumentsFolder"),
                            ("Downloads", "SystemPolicyDownloadsFolder")] {
            for p in [real, path] where homes.contains(where: { p == "\($0)/\(name)" || p.hasPrefix("\($0)/\(name)/") }) { return Service(name: name, tcc: tcc) }
        }
        return nil
    }

    /// Says which folder macOS is blocking and offers the fix. Nothing changes without a click.
    @MainActor
    static func explain(_ folder: String, afterReset: Bool, then run: @escaping @MainActor () -> Void) {
        let wc = MainWindowController.shared
        let shown = ((folder as NSString).expandingTildeInPath as NSString).abbreviatingWithTildeInPath
        let settings = { _ = NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!) }
        guard let service = service(for: folder), !afterReset else {
            wc.ask("macOS is \(afterReset ? "still " : "")blocking this folder",
                   Look.akari ? "A session in \(shown) would fail. In System Settings, under Files & Folders and under Full Disk Access, turn \(AppName.shown) on (or off and on again), then start the session again." :
                   "\(AppName.shown) isn’t allowed to read \(shown), so a session there would fail. In System Settings, under Files & Folders and under Full Disk Access, turn \(AppName.shown) on (or off and on again), then start the session again.",
                   [("Not Now", .ghost), ("Open Settings", .primary)]) { if $0 == 1 { settings() } }
            return
        }
        let id = Bundle.main.bundleIdentifier ?? AppIdentity.luarId
        wc.ask("macOS is blocking your \(service.name) folder",
               Look.akari ? "A session in \(shown) would fail. macOS keeps an answer of its own about \(service.name) for every app, and an old one is in the way, even with Full Disk Access.\n\nReset makes macOS forget that one answer for \(AppName.shown), and nothing else. It may then ask whether \(AppName.shown) can use your \(service.name) folder: choose Allow." :
               "\(AppName.shown) isn’t allowed to read \(shown), so a session there would fail. macOS keeps a separate \(service.name) answer for each app, and an old one can overrule Full Disk Access.\n\nReset makes macOS forget that one answer for \(AppName.shown) (tccutil reset \(service.tcc) \(id)). It changes no files, no other app and no running session. macOS may then ask whether \(AppName.shown) can use your \(service.name) folder: choose Allow.",
               [("Not Now", .ghost), ("Open Settings", .secondary), ("Reset Access", .primary)]) { pick in
            if pick == 1 { settings() }
            guard pick == 2 else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = reset(service, bundleId: id)
                NSLog("mochi: tccutil reset \(service.tcc) \(id): \(ok ? "done" : "failed")")
                look(folder) { v in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { if v == .blocked { explain(folder, afterReset: true, then: run) } else { run() } }
                    }
                }
            }
        }
    }

    private static func reset(_ s: Service, bundleId: String) -> Bool {
        // (The preview is used by a person, and only ever resets answers given to itself.)
        guard let tool = Ptyd.isTestInstance && AppCopy.current != .preview ? testTool : "/usr/bin/tccutil" else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["reset", s.tcc, bundleId]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}
