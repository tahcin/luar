import AppKit

// G7 (spec 9c): start a session from a GitHub issue.
//
// Pasting `https://github.com/<owner>/<repo>/issues/<n>` into ⌘K's search turns the palette into an issue
// preview (Launcher.swift): `gh issue view <url> --json title,body,labels,comments,url` runs off the main
// thread (read-only), and the repository is matched to local project folders by their git remote (read from
// `.git/config`, file reads only). Starting queues the issue as the session's first prompt (`FirstPrompt`):
// once Claude's input box is up and empty (ClaudeScreen), a one-line lead is typed ("Work on GitHub issue #7 in
// owner/repo: title") and the details follow through the paste path, so the input reads as a sentence plus
// Claude's "[Pasted text]" chip rather than the chip alone. Return is never pressed: the user reviews and sends.
// A new worktree (or a new project) is a new folder, so Claude asks whether to trust it first; the prompt waits
// for that, however long it takes. If Claude never gets there, the text lands on the clipboard with a toast
// saying so.

struct IssueRef: Equatable {
    var owner: String
    var repo: String
    var number: Int
    var url: String { "https://github.com/\(owner)/\(repo)/issues/\(number)" }
    /// "owner/repo", lowercased, as remotes are matched.
    var slug: String { "\(owner)/\(repo)".lowercased() }
}

struct GitHubIssue: Equatable {
    var ref: IssueRef
    var title: String
    var body: String
    var labels: [String]
    var comments: [(author: String, body: String)]

    static func == (a: GitHubIssue, b: GitHubIssue) -> Bool {
        a.ref == b.ref && a.title == b.title && a.body == b.body && a.labels == b.labels
            && a.comments.map { $0.author + "\u{0}" + $0.body } == b.comments.map { $0.author + "\u{0}" + $0.body }
    }
}

enum IssueStart {
    /// A GitHub issue link (with or without scheme, `www.`, a trailing slash, query or #fragment), else nil.
    static func parse(_ text: String) -> IssueRef? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count < 300, !s.contains(" ") else { return nil }
        for p in ["https://", "http://"] where s.lowercased().hasPrefix(p) { s = String(s.dropFirst(p.count)) }
        if s.lowercased().hasPrefix("www.") { s = String(s.dropFirst(4)) }
        guard s.lowercased().hasPrefix("github.com/") else { return nil }
        let parts = s.dropFirst("github.com/".count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4, parts[2] == "issues" else { return nil }
        let digits = parts[3].prefix { $0.isNumber }
        let ok = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard !parts[0].isEmpty, !parts[1].isEmpty, let n = Int(digits), n > 0,
              parts[0].unicodeScalars.allSatisfy(ok.contains), parts[1].unicodeScalars.allSatisfy(ok.contains) else { return nil }
        return IssueRef(owner: parts[0], repo: parts[1], number: n)
    }

    // MARK: Fetch (gh, read-only)

    enum Fetch: Equatable { case loading, loaded(GitHubIssue), failed(String) }

    @MainActor private static var cache: [String: (issue: GitHubIssue, at: Date)] = [:]

    /// The issue from `gh`, on the main thread. A fetch in the last two minutes is reused.
    @MainActor
    static func fetch(_ ref: IssueRef, done: @escaping @MainActor (Fetch) -> Void) {
        if let hit = cache[ref.url], Date().timeIntervalSince(hit.at) < 120 { done(.loaded(hit.issue)); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = runGh(ref)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if case .loaded(let i) = result { cache[ref.url] = (i, Date()) }
                    done(result)
                }
            }
        }
    }

    private static func runGh(_ ref: IssueRef) -> Fetch {
        guard let gh = GitHub.executable else { return .failed("Install the GitHub CLI (gh) to start from issues.") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: gh)
        p.arguments = ["issue", "view", ref.url, "--json", "title,body,labels,comments,url"]
        var env = ProcessInfo.processInfo.environment
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return .failed("Couldn’t run gh.") }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20, execute: killer)
        let errData = Locked(Data())
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async { errData.set(err.fileHandleForReading.readDataToEndOfFile()); errDone.signal() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        errDone.wait()
        p.waitUntilExit()
        killer.cancel()
        guard p.terminationStatus == 0 else {
            let msg = String(decoding: errData.get(), as: UTF8.self).split(separator: "\n").first.map(String.init) ?? ""
            if msg.lowercased().contains("auth login") || msg.lowercased().contains("not logged") { return .failed("gh isn't signed in. Run gh auth login.") }
            return .failed(msg.isEmpty ? "gh couldn’t read issue #\(ref.number)." : msg.replacingOccurrences(of: "GraphQL: ", with: ""))
        }
        guard let issue = decode(data, ref: ref) else { return .failed("gh returned something unexpected.") }
        return .loaded(issue)
    }

    static func decode(_ data: Data, ref: IssueRef) -> GitHubIssue? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let title = o["title"] as? String else { return nil }
        let labels = (o["labels"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        let comments = (o["comments"] as? [[String: Any]] ?? []).compactMap { c -> (String, String)? in
            guard let body = c["body"] as? String else { return nil }
            return ((c["author"] as? [String: Any])?["login"] as? String ?? "someone", body)
        }
        return GitHubIssue(ref: ref, title: title, body: o["body"] as? String ?? "", labels: labels, comments: comments)
    }

    // MARK: The first prompt

    /// What goes into Claude's input: a one-line lead (typed) and the details (pasted): link, labels, body and
    /// comments, long ones cut.
    static func prompt(for i: GitHubIssue) -> (lead: String, details: String) {
        let full = fullPrompt(for: i)
        let cut = full.firstIndex(of: "\n") ?? full.endIndex
        let lead = String(full[..<cut]).filter { !$0.isNewline && !($0.asciiValue.map { $0 < 32 || $0 == 127 } ?? false) }
        return (lead, String(full[cut...]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func fullPrompt(for i: GitHubIssue) -> String {
        func clip(_ s: String, _ n: Int) -> String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\r\n", with: "\n")
            return t.count > n ? String(t.prefix(n)) + "…" : t
        }
        var out = "Work on GitHub issue #\(i.ref.number) in \(i.ref.owner)/\(i.ref.repo): \(i.title.trimmingCharacters(in: .whitespacesAndNewlines))\n\(i.ref.url)\n"
        if !i.labels.isEmpty { out += "Labels: \(i.labels.joined(separator: ", "))\n" }
        let body = clip(i.body, 6000)
        out += "\n" + (body.isEmpty ? "(No description.)" : body) + "\n"
        if !i.comments.isEmpty {
            out += "\nComments:\n"
            var room = 4000
            for c in i.comments where room > 0 {
                let text = clip(c.body, min(1500, room))
                out += "- @\(c.author): \(text)\n"
                room -= text.count
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Repository → local folder

    /// The folders among `candidates` whose git remote is `slug`, main work trees before linked
    /// worktrees, in the candidates' order. File reads on a background queue; result on the main thread.
    @MainActor
    static func folders(for slug: String, among candidates: [String], done: @escaping @MainActor ([String]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var main: [String] = [], linked: [String] = []
            for f in candidates {
                guard let r = remotes(of: f), r.slugs.contains(slug) else { continue }
                if r.linked { linked.append(f) } else { main.append(f) }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(main + linked) } }
        }
    }

    /// The GitHub owner/repo of every remote of `folder`'s repository, and whether `folder` is in a linked worktree.
    static func remotes(of folder: String) -> (slugs: Set<String>, linked: Bool)? {
        let fm = FileManager.default
        var dir = GitWorktree.clean(folder)
        while dir.count > 1 {
            let dotGit = dir + "/.git"
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit, isDirectory: &isDir) {
                var config = dotGit + "/config", linked = false
                if !isDir.boolValue {
                    guard let wt = GitWorktree.readWorktree(containing: dir) else { return nil }
                    config = wt.repo + "/.git/config"
                    linked = true
                }
                guard let text = try? String(contentsOfFile: config, encoding: .utf8) else { return nil }
                return (Set(remoteURLs(inConfig: text).compactMap(githubSlug)), linked)
            }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// `url = …` lines under `[remote "…"]` sections.
    static func remoteURLs(inConfig text: String) -> [String] {
        var inRemote = false
        var out: [String] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { inRemote = line.hasPrefix("[remote "); continue }
            guard inRemote, line.hasPrefix("url") else { continue }
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "url" { out.append(parts[1].trimmingCharacters(in: .whitespaces)) }
        }
        return out
    }

    /// "owner/repo" (lowercased) for a github.com remote in any of its forms: https, ssh, scp-like, git://.
    static func githubSlug(_ url: String) -> String? {
        var s = url.trimmingCharacters(in: .whitespaces)
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if let at = s.firstIndex(of: "@"), at < (s.firstIndex(of: "/") ?? s.endIndex) { s = String(s[s.index(after: at)...]) }
        guard s.lowercased().hasPrefix("github.com") else { return nil }
        s = String(s.dropFirst("github.com".count))
        if s.hasPrefix(":") { s = String(s.dropFirst()) }
        if s.hasPrefix("/") { s = String(s.dropFirst()) }
        if s.hasSuffix("/") { s = String(s.dropLast()) }
        if s.hasSuffix(".git") { s = String(s.dropLast(4)) }
        let parts = s.split(separator: "/")
        guard parts.count == 2 else { return nil }
        return parts.joined(separator: "/").lowercased()
    }
}

// MARK: - First prompt delivery

/// A prompt waiting for the next Claude session in a folder (MainWindow's start path has no prompt
/// argument): `queue` before starting, TabsModel.open `take`s it for the new tab and `deliver`s it.
///
/// From then on it belongs to that tab until Claude starts working there (it, or something else, was sent) or the
/// tab is closed. TabRestore saves it with the tab, so after a Mac restart it is offered again.
///
/// Mochi puts it in Claude's input; sending is the user's. The one exception is `send`: words the user wrote in Home's or
/// a project page's prompt box and sent there with Return. Those are sent on, once, by the Mochi they were written in.
/// What came from somewhere else (an issue's text) always waits for the user's own Return.
@MainActor
enum FirstPrompt {
    /// `lead` is typed (one line, no Return), then `text` is pasted after it.
    struct Pending: Codable, Equatable {
        var text: String
        var label: String
        var lead: String?
        var at: Date
        /// It is in Claude's input (or on the clipboard), not sent as far as Mochi knows.
        var offered: Bool? = nil
        /// What to say once it's in the input, for `/login` (queueLogin): offered once, never kept or put on the clipboard.
        var toast: String? = nil
        /// Pictures that go with it, by path: each pasted by itself, so that Claude attaches it.
        var pictures: [String]? = nil
        /// The user has sent it already, in the prompt box it was written in.
        var send: Bool? = nil
    }
    private static var pending: [String: Pending] = [:]
    /// How long a queued prompt waits for its session (the Full Disk Access card may come first).
    static let maxWait: TimeInterval = 600
    /// How often, and how long, a new session's screen is checked for Claude's empty input box.
    static let pollInterval: TimeInterval = 0.3
    /// Someone new has Claude's own first questions to answer first (its theme, its login): the first run gives them longer.
    static var readyTimeout: TimeInterval = 120
    /// The prompts tabs hold. `parked`: the tab shows Claude's trust question, so no polling and no time limit until
    /// TabsModel's start watch says the question is gone. `round` tells the polling that is under way from an
    /// earlier one (the tab was started over).
    private struct Held { var prompt: Pending; var parked = false; var round = 0 }
    private static var held: [UUID: Held] = [:]
    /// Where a prompt that couldn't be delivered goes. Tests use a private one.
    static var pasteboard: NSPasteboard = .general

    static func queue(_ text: String, label: String, lead: String? = nil, pictures: [String] = [], send: Bool = false, for folder: String) {
        pending[GitWorktree.clean(folder)] = Pending(text: text, label: label, lead: lead, at: Date(), pictures: pictures.isEmpty ? nil : pictures, send: send ? true : nil)
    }

    /// The next session in `folder` is on an account that needs a login: `/login` goes into Claude's input, not
    /// sent. A prompt queued for that session would only be wasted, so it waits on the clipboard.
    static func queueLogin(for folder: String) {
        let key = GitWorktree.clean(folder)
        var toast = "Press Return to log in."
        if let p = pending[key], p.toast == nil, Date().timeIntervalSince(p.at) < maxWait {
            pasteboard.clearContents()
            pasteboard.setString([p.lead, p.text].compactMap { $0 }.joined(separator: "\n"), forType: .string)
            toast += " \(p.label) is on the clipboard for after that."
        }
        pending[key] = Pending(text: "/login", label: "/login", lead: nil, at: Date(), toast: toast)
    }

    /// The prompt queued for a new Claude launch's folder, removed. Resumes never take one.
    static func take(for launch: Launch) -> Pending? {
        guard case .claude(resume: nil) = launch.kind else { return nil }
        let key = GitWorktree.clean(launch.cwd)
        guard let p = pending.removeValue(forKey: key), Date().timeIntervalSince(p.at) < maxWait else { return nil }
        return p
    }

    /// Waits for Claude's input box to be up and empty, then pastes `p` (no Return) and says so. Gives up when
    /// the tab goes away; after `readyTimeout` the text goes on the clipboard instead.
    static func deliver(_ p: Pending, to tab: TerminalTab) {
        let round = (held[tab.id]?.round ?? 0) + 1
        held[tab.id] = Held(prompt: p, round: round)
        held[tab.id]?.prompt.offered = nil
        poll(tab, round, since: Date())
    }

    private static func poll(_ tab: TerminalTab, _ round: Int, since started: Date) {
        DispatchQueue.main.asyncAfter(deadline: .now() + pollInterval) { [weak tab] in
            MainActor.assumeIsolated {
                // (Claude or its shell ended first: the tab keeps the prompt for when it is started again.)
                guard let tab, tab.exitCode == nil, let h = held[tab.id], h.round == round, h.prompt.offered != true else { return }
                let p = h.prompt
                let screen = ClaudeScreen.read(tab.core)
                if let screen, screen.asksTrust, tab.watchesStart { held[tab.id]?.parked = true; return }
                if let screen, screen.atEmptyPrompt {
                    for pic in p.pictures ?? [] { tab.core.paste(ImageInput.quotedPaths([URL(fileURLWithPath: pic)])) }
                    if let lead = p.lead, !lead.isEmpty { tab.core.send(lead + " ") }
                    if !p.text.isEmpty { tab.core.paste(p.text) }
                    offered(tab.id)
                    lastDelivered = (tab.id, p.label)
                    if p.send == true { sendOn(tab, round, p, since: Date(), was: nil); return }
                    if let w = tab.core.view.window ?? GitWorktree.hostWindow() {
                        MToast.show(p.toast ?? "\(p.label) is in Claude’s input. Review it, then press Return.", symbol: "text.bubble", in: w)
                    }
                    return
                }
                guard Date().timeIntervalSince(started) < readyTimeout else { toClipboard(p, "Claude wasn’t ready."); offered(tab.id); return }
                poll(tab, round, since: started)
            }
        }
    }

    /// Presses Return for the user once their words stand still in Claude's input box, and only there: a question that
    /// came up in between is never answered with it. When that doesn't happen within six seconds the words wait.
    private static func sendOn(_ tab: TerminalTab, _ round: Int, _ p: Pending, since: Date, was: [String]?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak tab] in
            MainActor.assumeIsolated {
                guard let tab, tab.exitCode == nil, let h = held[tab.id], h.round == round else { return }
                let now = ClaudeScreen.read(tab.core).flatMap { $0.wordsInBox }
                if let now, now == was { tab.core.send("\r"); return }
                guard Date().timeIntervalSince(since) < 6 else {
                    if let w = tab.core.view.window ?? GitWorktree.hostWindow() {
                        MToast.show("\(p.label) is in Claude’s input. Press Return to send it.", symbol: "text.bubble", in: w)
                    }
                    return
                }
                sendOn(tab, round, p, since: since, was: now)
            }
        }
    }

    /// Saved at once: a Mochi that restarts must not paste it a second time into a Claude that kept running.
    private static func offered(_ id: UUID) {
        if held[id]?.prompt.toast != nil { held[id] = nil } else { held[id]?.prompt.offered = true }
        if let wc = MainWindowController.existing { TabRestore.save(wc) }
    }

    // MARK: Across restarts

    /// The tab's prompt, for tabs.json.
    static func unsent(_ id: UUID) -> Pending? { held[id]?.prompt }

    /// A restored tab gets back the prompt saved with it. It is offered once Claude is up (`claudeStarted`).
    /// Hours may have passed, so it is only offered: nothing is sent by a Mochi it wasn't written in.
    static func restore(_ p: Pending, to id: UUID) {
        var p = p
        p.send = nil
        held[id] = Held(prompt: p, round: (held[id]?.round ?? 0) + 1)
    }

    /// Claude is starting in the tab, or (`running`) the tab shows one that has been running all along: that one
    /// still has the prompt in its input if it was put there.
    static func claudeStarted(in tab: TerminalTab, running: Bool) {
        guard let h = held[tab.id], !(running && h.prompt.offered == true) else { return }
        deliver(h.prompt, to: tab)
    }

    /// Claude started working: the prompt was sent, or the user went on without it. (Before it was offered, work is
    /// something else, such as a resumed turn.)
    static func claudeWorks(in id: UUID) {
        if held[id]?.prompt.offered == true { held[id] = nil }
    }

    private static func toClipboard(_ p: Pending, _ why: String) {
        guard p.toast == nil else { return }
        pasteboard.clearContents()
        pasteboard.setString([p.lead, p.text].compactMap { $0 }.joined(separator: "\n"), forType: .string)
        if let w = GitWorktree.hostWindow() { MToast.show("\(why) \(p.label) is on the clipboard.", symbol: "doc.on.clipboard", in: w) }
    }

    /// The trust question left the tab's screen. Answered yes: wait for the input box again, with the full time.
    /// Answered no: Claude is gone, so the text goes on the clipboard now.
    static func questionGone(_ tab: TerminalTab) {
        guard let h = held[tab.id], h.parked else { return }
        held[tab.id]?.parked = false
        if tab.exitCode != nil || (tab.core as? SwiftTermCore)?.claudeActive == false {
            toClipboard(h.prompt, "Claude closed.")
            offered(tab.id)
        } else {
            deliver(h.prompt, to: tab)
        }
    }

    /// The tab was closed.
    static func forget(_ id: UUID) { held[id] = nil }

    /// Tests: the last prompt pasted, by tab.
    private(set) static var lastDelivered: (tab: UUID, label: String)?
    static var debugPending: [String] { pending.keys.sorted() }
    static func isParked(_ id: UUID) -> Bool { held[id]?.parked == true }
}
