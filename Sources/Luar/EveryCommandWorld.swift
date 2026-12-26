#if DEBUG
import AppKit

// The made-up Mac that `--every-command` runs in (EveryCommand.swift): a home folder with two accounts, two projects and
// stand-ins for claude and gh, and hands that catch whatever would leave the app: Finder, the browser, the clipboard, macOS's
// panels and native menus, hiding, quitting, the Trash. What was caught is written down, so that a check can ask for it.

enum EveryWorld {
    static let homeKey = "EVERY_COMMAND_HOME"
    static var home: String { ProcessInfo.processInfo.environment[homeKey] ?? "" }
    static var harbor: String { home + "/Code/harbor" }
    static var orchard: String { home + "/Code/orchard" }
    /// Brought in from earlier, with no session open in it.
    static var ledger: String { home + "/Code/ledger" }
    /// Pinned, and not there.
    static var gone: String { home + "/Code/gone" }
    /// What the stand-ins were called with, a line each.
    static var claudeLog: String { read(home + "/claude.log") }
    static var ghLog: String { read(home + "/gh/log") }
    static func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

    static func make(_ home: String) {
        let fm = FileManager.default
        for d in ["/.claude/sessions", "/.claude/projects", "/.claude-accounts/work/sessions", "/.claude-accounts/work/projects", "/Code/harbor/src", "/Code/orchard", "/Code/ledger", "/.local/bin", "/gh", "/tmp", "/support", "/Library/Preferences", "/Desktop", "/say"] {
            try? fm.createDirectory(atPath: home + d, withIntermediateDirectories: true)
        }
        func write(_ p: String, _ s: String, _ mode: Int = 0o644) {
            try? s.write(toFile: home + p, atomically: true, encoding: .utf8)
            chmod(home + p, mode_t(mode))
        }
        write("/.claude.json", #"{"oauthAccount":{"emailAddress":"me@example.com","organizationType":"claude_max","organizationName":"Me"},"hasCompletedOnboarding":true,"projects":{"@HARBOR@":{"hasTrustDialogAccepted":true}}}"#.replacingOccurrences(of: "@HARBOR@", with: home + "/Code/harbor"))   // orchard isn't trusted: git waits there
        write("/.claude-accounts/work/.claude.json", #"{"oauthAccount":{"emailAddress":"work@example.com","organizationType":"claude_team","organizationName":"Harbour Works"},"hasCompletedOnboarding":true}"#)
        write("/.claude/CLAUDE.md", "# My rules\n\n- Plain words.\n")
        for f in ["/.zshenv", "/.zprofile", "/.zshrc"] { write(f, "export PATH=\"\(home)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin\"\nPS1='%~ %# '\n") }
        write("/.gitconfig", "[user]\n name = Test\n email = test@example.com\n[commit]\n gpgsign = false\n[init]\n defaultBranch = main\n[protocol \"file\"]\n allow = always\n")
        write("/.local/bin/claude", claude.replacingOccurrences(of: "@HOME@", with: home), 0o755)
        write("/.local/bin/gh", gh.replacingOccurrences(of: "@HOME@", with: home), 0o755)
        write("/Code/harbor/readme.md", "# Harbor\n\nA small thing.\n\nSee [the notes](notes.md) and [the site](https://example.com/harbor).\n")
        write("/Code/harbor/notes.md", "# Notes\n\none\ntwo\nthree\n")
        write("/Code/harbor/src/queue.ts", (1...30).map { "const line\($0) = \($0);" }.joined(separator: "\n") + "\n")
        write("/Code/orchard/readme.md", "# Orchard\n")
        for p in ["/Code/harbor", "/Code/orchard"] {
            git(home, home + p, "init", "-q", "-b", "main"); git(home, home + p, "add", "."); git(home, home + p, "commit", "-qm", "first")
        }
        git(home, home, "init", "-q", "--bare", "-b", "main", home + "/hub.git")
        git(home, home + "/Code/harbor", "remote", "add", "origin", home + "/hub.git")
        git(home, home + "/Code/harbor", "push", "-qu", "origin", "main")
    }

    @discardableResult static func git(_ home: String, _ dir: String, _ args: String...) -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir] + args
        p.environment = ["HOME": home, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1"]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        try? p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }

    /// Writes its sessions file as Claude Code does, draws a prompt, says on screen what it was sent, and takes a state
    /// ("busy", "waiting permission prompt", "idle", "end") from `~/say/<pid>`.
    private static let claude = #"""
    #!/usr/bin/python3
    import os, sys, json, time, uuid, select, tty, termios, calendar, subprocess, signal
    H = "@HOME@"
    a = sys.argv[1:]
    cfg = os.environ.get("CLAUDE_CONFIG_DIR") or H + "/.claude"
    open(H + "/claude.log", "a").write(json.dumps({"args": a, "cwd": os.getcwd(), "cfg": cfg, "tty": sys.stdin.isatty()}) + "\n")
    if "--version" in a: print("2.1.300 (Claude Code)"); sys.exit(0)
    if a[:2] == ["auth", "status"]: print(json.dumps({"loggedIn": True, "authMethod": "claude.ai"})); sys.exit(0)
    if a[:1] in (["auth"], ["mcp"], ["plugin"]): print("ok"); sys.exit(0)
    if not sys.stdin.isatty(): sys.stdin.read(); print("Say hello twice"); sys.exit(0)
    pid = os.getpid()
    sid = a[a.index("--resume") + 1] if "--resume" in a else str(uuid.uuid4())
    start = subprocess.run(["/bin/ps", "-o", "lstart=", "-p", str(pid)], capture_output=True, text=True, env={"TZ": "UTC", "LC_ALL": "C"}).stdout.strip()
    file = cfg + "/sessions/%d.json" % pid
    began = int(time.time() * 1000)
    state = "idle"; waits = None
    def note():
        now = int(time.time() * 1000)
        d = {"pid": pid, "sessionId": sid, "cwd": os.getcwd(), "startedAt": began, "procStart": start, "version": "2.1.300", "kind": "interactive", "entrypoint": "cli", "status": state, "updatedAt": now, "statusUpdatedAt": now}
        if waits: d["waitingFor"] = waits
        open(file + ".t", "w").write(json.dumps(d)); os.rename(file + ".t", file)
    folder = cfg + "/projects/" + "".join(c if c.isascii() and c.isalnum() else "-" for c in os.getcwd())
    os.makedirs(folder, exist_ok=True)
    talk = folder + "/" + sid + ".jsonl"
    def say(kind, text):
        t = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())
        m = {"role": kind, "content": text} if kind == "user" else {"role": kind, "id": "m" + uuid.uuid4().hex, "model": "claude-opus-5-6", "content": [{"type": "text", "text": text}], "usage": {"input_tokens": 100, "output_tokens": 50}}
        open(talk, "a").write(json.dumps({"type": kind, "uuid": str(uuid.uuid4()), "sessionId": sid, "cwd": os.getcwd(), "timestamp": t, "version": "2.1.300", "message": m}) + "\n")
    if not os.path.exists(talk): say("user", "Tidy the queue"); say("assistant", "Done. See `src/queue.ts` and [the site](https://example.com/harbor).")
    note()
    old = termios.tcgetattr(0); tty.setraw(0)
    signal.signal(signal.SIGHUP, lambda *_: (os.path.exists(file) and os.remove(file), os._exit(0)))
    rule = "\u2500" * 40; text = ""; got = []
    def draw():
        s = "\x1b[2J\x1b[H" + "".join("Line %d of what Claude has said\r\n" % i for i in range(1, 6))
        if state == "waiting" and waits == "permission prompt":
            s += "Bash command\r\n\r\n  rm notes.md\r\n\r\nDo you want to proceed?\r\n\u276f 1. Yes\r\n  2. No, and tell Claude what to do differently (esc)\r\n"
        else:
            if state == "busy": s += "\u2722 Working\u2026 (3s \u00b7 esc to interrupt)\r\n"
            s += "got " + " ".join(got[-3:]) + "\r\n" + rule + "\r\n\u276f " + text + "\r\n" + rule
        os.write(1, s.encode())
    draw()
    said = H + "/say/%d" % pid
    while True:
        r, _, _ = select.select([0], [], [], 0.05)
        if os.path.exists(said):
            w = open(said).read().split(" ", 1); os.remove(said)
            if w[0] == "end": break
            state = w[0]; waits = w[1] if len(w) > 1 else None
            note(); draw()
        if r:
            b = os.read(0, 65536)
            if not b: break
            got.append(repr(b)[2:-1].replace(" ", "_"))
            if b in (b"\x1b", b"\x1b[27u"):
                if state != "idle": state = "idle"; waits = None; note()
            elif b == b"\r":
                if state == "waiting": state = "busy"; waits = None; note()
                elif text.strip() == "/exit": break
                elif text: say("user", text); open(H + "/sent", "a").write(text + "\n"); text = ""
            elif not b.startswith(b"\x1b"): text += b.decode("utf-8", "ignore").replace("\r", " ")
            draw()
    termios.tcsetattr(0, termios.TCSADRAIN, old)
    if os.path.exists(file): os.remove(file)
    print("\r\nbye")
    """#

    private static let gh = #"""
    #!/bin/sh
    S="@HOME@/gh"; echo "$@" >> "$S/log"
    case "$1 $2" in
    "auth status") exit 0 ;;
    "pr create") echo open > "$S/pr"; echo "https://github.com/example/harbor/pull/7" ;;
    "pr merge") echo merged > "$S/pr" ;;
    "pr view") [ -f "$S/pr" ] || { echo "no pull requests found for branch" >&2; exit 1; }
      s=OPEN; grep -q merged "$S/pr" && s=MERGED
      echo "{\"number\":7,\"title\":\"Say hello twice\",\"state\":\"$s\",\"isDraft\":false,\"url\":\"https://github.com/example/harbor/pull/7\",\"headRefName\":\"main\",\"baseRefName\":\"main\",\"body\":\"Hello.\",\"mergeable\":\"MERGEABLE\",\"mergeStateStatus\":\"CLEAN\",\"reviewDecision\":\"\",\"additions\":2,\"deletions\":1,\"changedFiles\":1,\"author\":{\"login\":\"me\"},\"statusCheckRollup\":[],\"reviews\":[],\"comments\":[]}" ;;
    "pr checks") echo '[{"name":"Browser tests","state":"FAILURE","bucket":"fail","link":"https://github.com/example/harbor/actions/runs/11/job/22","workflow":"CI","description":"","startedAt":"2026-12-25T10:00:00Z","completedAt":"2026-12-25T10:02:00Z"}]' ;;
    "run view") printf 'Browser tests\tRun\tExpected 12\n' ;;
    "repo view") echo '{"mergeCommitAllowed":true,"squashMergeAllowed":true,"rebaseMergeAllowed":false,"viewerDefaultMergeMethod":"SQUASH"}' ;;
    *) exit 1 ;;
    esac
    """#
}

/// What the app asked of macOS. Nothing of it happens.
@MainActor final class EveryHands {
    static let shared = EveryHands()
    private(set) var log: [String] = []
    /// What macOS's own file panel answers next; nil: Cancel.
    var chosen: URL?
    /// The last native menu that would have come up.
    private(set) var menu: NSMenu?
    let board = NSPasteboard(name: NSPasteboard.Name("luar-every-command-\(getpid())"))
    func note(_ s: String) { log.append(s) }
    nonisolated static func say(_ s: String) {
        if Thread.isMainThread { MainActor.assumeIsolated { shared.note(s) } } else { DispatchQueue.main.async { MainActor.assumeIsolated { shared.note(s) } } }
    }

    private static func put(_ c: AnyClass, _ s: String, _ block: Any) {
        let sel = NSSelectorFromString(s)
        guard let m = class_getInstanceMethod(c, sel) else { print("no \(c).\(s) to catch"); return }
        // on the class itself, so that a superclass keeps its own
        class_replaceMethod(c, sel, imp_implementationWithBlock(block), method_getTypeEncoding(m))
    }

    func install() {
        typealias Done = @convention(block) (AnyObject?, NSError?) -> Void
        let say = Self.say
        let ws = NSWorkspace.self
        Self.put(ws, "openURL:", { _, u in say("open \(u.absoluteString)"); return true } as @convention(block) (AnyObject, NSURL) -> Bool)
        Self.put(ws, "openURL:configuration:completionHandler:", { _, u, _, _ in say("open \(u.absoluteString)") } as @convention(block) (AnyObject, NSURL, AnyObject, AnyObject?) -> Void)
        Self.put(ws, "openURLs:withApplicationAtURL:configuration:completionHandler:", { _, u, a, _, _ in
            say("open \((u as? [URL] ?? []).map(\.absoluteString).joined(separator: " ")) in \(a.lastPathComponent ?? "")")
        } as @convention(block) (AnyObject, NSArray, NSURL, AnyObject, AnyObject?) -> Void)
        Self.put(ws, "openApplicationAtURL:configuration:completionHandler:", { _, u, _, _ in say("start \(u.lastPathComponent ?? "")") } as @convention(block) (AnyObject, NSURL, AnyObject, AnyObject?) -> Void)
        Self.put(ws, "activateFileViewerSelectingURLs:", { _, u in say("finder \((u as? [URL] ?? []).map(\.path).joined(separator: " "))") } as @convention(block) (AnyObject, NSArray) -> Void)
        Self.put(ws, "selectFile:inFileViewerRootedAtPath:", { _, f, p in say("finder \(f ?? p)"); return true } as @convention(block) (AnyObject, NSString?, NSString) -> Bool)
        for (s, word) in [("hide:", "hide"), ("hideOtherApplications:", "hide others"), ("unhideAllApplications:", "show all"), ("terminate:", "quit"), ("arrangeInFront:", "arrange in front"), ("orderFrontStandardAboutPanel:", "about")] {
            Self.put(NSApplication.self, s, { _, _ in say(word) } as @convention(block) (AnyObject, AnyObject?) -> Void)
        }
        Self.put(NSApplication.self, "activateIgnoringOtherApps:", { _, _ in say("activate") } as @convention(block) (AnyObject, Bool) -> Void)
        for (s, word) in [("performMiniaturize:", "minimize"), ("performZoom:", "zoom"), ("toggleFullScreen:", "full screen")] {
            Self.put(MochiWindow.self, s, { _, _ in say(word) } as @convention(block) (AnyObject, AnyObject?) -> Void)
        }
        // Quick Look is a panel of macOS's own, on the person's screen
        if let q = NSClassFromString("QLPreviewPanel") {
            for s in ["makeKeyAndOrderFront:", "orderFront:"] { Self.put(q, s, { _, _ in say("quick look") } as @convention(block) (AnyObject, AnyObject?) -> Void) }
        }
        Self.put(NSMenu.self, "popUpMenuPositioningItem:atLocation:inView:", { m, _, _, _ in
            MainActor.assumeIsolated { EveryHands.shared.menu = m; EveryHands.shared.note("native menu \(m.items.filter { !$0.isSeparatorItem }.map(\.title).joined(separator: ", "))") }
            return true
        } as @convention(block) (NSMenu, AnyObject?, NSPoint, AnyObject?) -> Bool)
        // (NSOpenPanel is one of NSSavePanel)
        Self.put(NSSavePanel.self, "beginSheetModalForWindow:completionHandler:", { p, _, done in
            MainActor.assumeIsolated { EveryHands.shared.panel(p); done(EveryHands.shared.chosen == nil ? .cancel : .OK) }
        } as @convention(block) (NSSavePanel, NSWindow, @convention(block) (NSApplication.ModalResponse) -> Void) -> Void)
        Self.put(NSSavePanel.self, "beginWithCompletionHandler:", { p, done in
            MainActor.assumeIsolated { EveryHands.shared.panel(p); done(EveryHands.shared.chosen == nil ? .cancel : .OK) }
        } as @convention(block) (NSSavePanel, @convention(block) (NSApplication.ModalResponse) -> Void) -> Void)
        Self.put(NSSavePanel.self, "runModal", { p in
            MainActor.assumeIsolated { EveryHands.shared.panel(p); return (EveryHands.shared.chosen == nil ? NSApplication.ModalResponse.cancel : .OK).rawValue }
        } as @convention(block) (NSSavePanel) -> Int)
        Self.put(NSSavePanel.self, "URL", { _ in MainActor.assumeIsolated { EveryHands.shared.chosen as NSURL? } } as @convention(block) (AnyObject) -> NSURL?)
        Self.put(NSOpenPanel.self, "URLs", { _ in MainActor.assumeIsolated { (EveryHands.shared.chosen.map { [$0] } ?? []) as NSArray } } as @convention(block) (AnyObject) -> NSArray)
        Self.put(NSAlert.self, "runModal", { a in say("alert \(a.messageText)"); return NSApplication.ModalResponse.alertSecondButtonReturn.rawValue } as @convention(block) (NSAlert) -> Int)
        // the Trash is a folder of ours
        Self.put(FileManager.self, "trashItemAtURL:resultingItemURL:error:", { _, u, out, _ in
            let to = EveryWorld.home + "/trash-" + UUID().uuidString.prefix(8) + "-" + (u.lastPathComponent ?? "")
            guard (try? FileManager.default.moveItem(atPath: u.path ?? "", toPath: to)) != nil else { return false }
            out?.pointee = NSURL(fileURLWithPath: to)
            say("trash \(u.lastPathComponent ?? "")")
            return true
        } as @convention(block) (AnyObject, NSURL, AutoreleasingUnsafeMutablePointer<NSURL?>?, AnyObject?) -> Bool)
        // macOS isn't asked for the microphone
        if let c = NSClassFromString("AVCaptureDevice"), let m = class_getClassMethod(c, NSSelectorFromString("requestAccessForMediaType:completionHandler:")) {
            method_setImplementation(m, imp_implementationWithBlock({ _, _, done in say("ask for the microphone"); done(false) } as @convention(block) (AnyObject, NSString, @convention(block) (Bool) -> Void) -> Void))
        }
        // the person's clipboard stays theirs
        let sel = NSSelectorFromString("generalPasteboard"), ours = board
        if let m = class_getClassMethod(NSPasteboard.self, sel) {
            method_setImplementation(m, imp_implementationWithBlock({ _ in ours } as @convention(block) (AnyObject) -> NSPasteboard))
        }
        // nor is the word somebody last looked for in another app read or written over
        let named = NSSelectorFromString("pasteboardWithName:")
        if let m = class_getClassMethod(NSPasteboard.self, named) {
            typealias Named = @convention(c) (AnyObject, Selector, NSString) -> NSPasteboard
            let was = unsafeBitCast(method_getImplementation(m), to: Named.self)
            method_setImplementation(m, imp_implementationWithBlock({ c, n in was(c, named, n as String == NSPasteboard.Name.find.rawValue ? "luar-every-find-\(getpid())" as NSString : n) } as @convention(block) (AnyObject, NSString) -> NSPasteboard))
        }
    }
    private func panel(_ p: NSSavePanel) { note("panel \(p.message ?? "")") }
}
#endif
