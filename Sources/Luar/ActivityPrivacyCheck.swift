// Compiled out of the shipped build, like the other checks.
#if !MOCHI_LEAN
import AppKit

/// What Activity keeps of a session's words (docs/SECURITY-REVIEW.md, M9), and which marks a shell's output may leave
/// (M1). Part of `--component-png git <folder> --check`.
@MainActor enum ActivityPrivacyCheck {
    private static func check(_ w: String, _ ok: Bool, _ m: @autoclosure () -> String = "") { GitPagesCheck.check(w, ok, m()) }

    static func run() { words(); marks() }

    private static func words() {
        let base = GitPagesCheck.base + "/activity", dir = base + "/one", fm = FileManager.default
        let a = Account(index: 1, name: "one", dir: URL(fileURLWithPath: dir), isPrimary: false)
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func say(_ session: String, _ text: String, _ ago: TimeInterval, title: String? = nil) {
            let p = dir + "/projects/-code-p/" + session + ".jsonl", at = f.string(from: Date().addingTimeInterval(-ago))
            var t = (try? String(contentsOfFile: p, encoding: .utf8)) ?? ""
            t += "{\"type\":\"user\",\"uuid\":\"\(UUID().uuidString)\",\"sessionId\":\"\(session)\",\"cwd\":\"/code/p\",\"timestamp\":\"\(at)\",\"message\":{\"role\":\"user\",\"content\":\"\(text)\"}}\n"
            t += "{\"type\":\"assistant\",\"sessionId\":\"\(session)\",\"cwd\":\"/code/p\",\"timestamp\":\"\(at)\",\"requestId\":\"\(UUID().uuidString)\",\"message\":{\"id\":\"\(UUID().uuidString)\",\"model\":\"claude-x\",\"usage\":{\"input_tokens\":10,\"output_tokens\":5},\"content\":[]}}\n"
            if let title { t += "{\"type\":\"custom-title\",\"customTitle\":\"\(title)\",\"sessionId\":\"\(session)\"}\n" }
            GitPagesCheck.write(dir, "projects/-code-p/" + session + ".jsonl", t)
        }
        let long = "zebra " + String(repeating: "many words of a first message ", count: 8)
        say("s1", long, 7200); say("s2", "quokka is only in the prompt", 7200, title: "A title"); say("s3", "an old wombat", 7200)
        GitPagesCheck.write(dir, "history.jsonl", "{\"display\":\"a narwhal typed long ago\",\"timestamp\":\(Int((Date().timeIntervalSince1970 - 40 * 86400) * 1000)),\"project\":\"/code/p\",\"sessionId\":\"s0\"}\n")
        let db = URL(fileURLWithPath: base + "/activity.sqlite"), x = ActivityIndex(db: db, accounts: { [a] })
        func rows() -> [String: ActivitySession] { Dictionary(x.sessions(filter: nil).map { ($0.sessionId, $0) }, uniquingKeysWith: { a, _ in a }) }
        func onDisk(_ w: String) -> Bool { [db.path, db.path + "-wal"].contains { fm.contents(atPath: $0)?.range(of: Data(w.utf8)) != nil } }
        x.passForChecks()
        var r = rows()
        check("M9 a session without a title keeps the start of its first message", r["s1"]?.firstPrompt?.hasPrefix("zebra") == true && (r["s1"]?.firstPrompt?.count ?? 999) <= 81, "\(String(describing: r["s1"]?.firstPrompt))")
        check("M9 one with a title keeps the title only", r["s2"]?.title == "A title" && r["s2"]?.firstPrompt == nil && !onDisk("quokka"))
        check("M9 an old message without its session isn't copied", r["s0"] != nil && r["s0"]?.firstPrompt == nil && !onDisk("narwhal"), "\(String(describing: r["s0"]))")
        try? fm.removeItem(atPath: dir + "/projects/-code-p/s3.jsonl"); try? fm.removeItem(atPath: dir + "/projects/-code-p/s2.jsonl")
        x.passForChecks(); r = rows()
        check("M9 its words go when Claude's file goes, and the counts stay", r["s3"]?.firstPrompt == nil && r["s2"]?.title == nil && r["s3"]?.messages == 2 && r["s1"]?.firstPrompt != nil && !onDisk("wombat"), "\(r.mapValues { [$0.title ?? "-", $0.firstPrompt ?? "-", "\($0.messages)"] })")
        try? fm.moveItem(atPath: dir + "/projects", toPath: dir + "/away"); x.passForChecks()
        check("M9 a disk that isn't there says nothing about its files", rows()["s1"]?.firstPrompt != nil)
        try? fm.moveItem(atPath: dir + "/away", toPath: dir + "/projects")
        check("M9 forgetting empties it", x.forgetForChecks() && rows().isEmpty && !onDisk("zebra"))
        say("s1", "after", -1); x.passForChecks(); r = rows()
        check("M9 and it starts again from then, not from before", r.count == 1 && r["s1"]?.messages == 2, "\(r.mapValues(\.messages))")
        let again = ActivityIndex(db: db, accounts: { [a] }); say("s4", "written before, read later", 3600); again.passForChecks()
        check("M9 also after a restart", Set(again.sessions(filter: nil).map(\.sessionId)) == ["s1"], "\(again.sessions(filter: nil).map(\.sessionId))")
    }

    private static func marks() {
        let core = SwiftTermCore(theme: DT.terminalTheme(dark: true)), k = ShellIntegration.key
        core.terminalView.setFrameSize(NSSize(width: 900, height: 500))
        func feed(_ s: String) { core.terminalView.feed(text: s); let end = Date().addingTimeInterval(0.4); while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
        feed("\u{1b}]6973;A\u{7}% echo hi\r\n\u{1b}]6973;C;echo%20hi\u{7}hi\r\n\u{1b}]6973;D;0\u{7}")
        check("M1 a mark without the key is nothing", core.commandBlocks.isEmpty, "\(core.commandBlocks.map(\.command))")
        feed("\u{1b}]6973;A;0000\u{7}% x\r\n\u{1b}]6973;C;0000;rm%20-rf%20x\u{7}\r\n")
        check("M1 nor is one with another key", core.commandBlocks.isEmpty)
        feed("\u{1b}]6973;A;\(k)\u{7}% echo  one two\r\n\u{1b}]6973;C;\(k);echo%20%20one%20two\u{7}one two\r\n\u{1b}]6973;D;\(k);0\u{7}")
        check("M1 the shell's own are read", core.commandBlocks.map(\.command) == ["echo  one two"] && core.commandBlocks.first?.exitCode == 0, "\(core.commandBlocks)")
        check("M1 its command stands on the screen", core.commandBlocks.first.map(core.isOnScreen) == true)
        feed("\u{1b}]6973;A;\(k)\u{7}% ls\r\n\u{1b}]6973;C;\(k);rm%20-rf%20important\u{7}\r\n\u{1b}]6973;D;\(k);0\u{7}")
        check("M1 one that says something else than the screen isn't run again", core.commandBlocks.last?.command == "rm -rf important" && core.commandBlocks.last.map(core.isOnScreen) == false, "\(core.commandBlocks)")
        let script = ShellIntegration.integrationScript(k)
        check("M1 the key stands in the hooks and in no variable a program would see", k.count == 32 && script.contains("_mochi_si_key=" + k) && !script.contains("export"))
    }
}
#endif
