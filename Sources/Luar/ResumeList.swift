import AppKit

/// The resume list (spec 5.3) as a launcher page: past sessions for one project across all accounts,
/// newest first, loaded off the main thread. Each row is the session's title (or first prompt) with the
/// prompt beside it, a "live" chip, the owning account's chip and a relative date. ↑↓ selects, ↵ resumes
/// on the owning account (or jumps to the open tab when it's already running in Mochi), esc goes back.
/// Typing filters. LauncherContent hosts it (`showResume(for:)` or `resumeProject:`).
@MainActor
final class ResumePage: LauncherPage {
    var onResume: ((_ account: Account, _ sessionId: String, _ folder: String) -> Void)?
    var onJump: ((_ tabId: UUID) -> Void)?
    var onBack: (() -> Void)?

    let folder: String
    private weak var data: LauncherData?
    private(set) var all: [PastSession]?
    private var keys: [[FuzzyText]] = []
    private var shown: [PastSession] = []

    init(data: LauncherData, folder: String) {
        self.data = data
        self.folder = folder
        super.init()
        rebuild(keepKey: nil)
        data.pastSessions(forProject: folder) { [weak self] list in
            guard let self else { return }
            self.all = list
            self.keys = list.map { s in [s.title ?? "", s.account.displayName, s.sessionId, s.firstPrompt ?? ""].map { FuzzyText($0) } }
            self.rebuild(keepKey: nil)
            self.onChange?()
        }
    }

    var isLoading: Bool { all == nil }
    private var project: String { SessionStore.projectName(folder) }

    override var placeholder: String { "Resume a session in \(project)…" }
    override var showsBack: Bool { true }
    // Esc is already the key cap at the top right, so the footer doesn't repeat it (review r1 P3-28), and ↵ is on
    // the primary button (review r3, r2 P3-23): the launcher's own hint wording, nothing the button already says.
    override var hints: [(String, String)] { [("↑↓", "select")] }
    override var cancelTitle: String { "Back" }

    override var naturalListHeight: CGFloat {
        let rows = all.map { max(2, $0.count) } ?? 8
        return DT.Size.sectionHeader + CGFloat(rows) * DT.Size.row
    }

    // MARK: model

    override func rebuild(keepKey: String?) {
        guard let all else { setItems([], select: -1); return }
        let needle = Fuzzy.prepare(query)
        if needle.isEmpty {
            shown = all
        } else {
            // Best match first, newest first among equals. Title, account, id: any match; the prompt
            // (last key) only tight ones.
            var hits: [(Int, Int)] = []
            for i in all.indices {
                let k = keys[i]
                var best: Int?
                for t in k.dropLast() { if let s = Fuzzy.score(needle, t) { best = max(best ?? .min, 10_000 + s) } }
                if best == nil, let s = Fuzzy.score(needle, k[k.count - 1], prose: true) { best = s }
                if let best { hits.append((i, best)) }
            }
            hits.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            shown = hits.map { all[$0.0] }
        }
        guard !shown.isEmpty else { setItems([], select: -1); return }
        var out: [LauncherItem] = [.header("Past sessions · \(project)", count: shown.count)]
        out += shown.map { .row(row($0)) }
        setItems(out, select: 1)
    }

    private func row(_ s: PastSession) -> LauncherRow {
        let prompt = LauncherFormat.oneLine(s.firstPrompt ?? "")
        let title = s.title.map(LauncherFormat.oneLine) ?? ""
        let live: String? = s.isLive ? (data?.tabId(forClaudeSession: s.sessionId) == nil ? "live elsewhere" : "live") : nil
        return LauncherRow(key: "r:" + s.path,
                           title: title.isEmpty ? (prompt.isEmpty ? s.sessionId : prompt) : title,
                           subtitle: !title.isEmpty && prompt != title && !prompt.isEmpty ? prompt : nil,
                           time: LauncherFormat.relative(s.modified),
                           lead: .symbol("clock.arrow.circlepath"), account: s.account, live: live)
    }

    override var emptyState: (symbol: String, title: String, message: String)? {
        guard let all else { return ("clock.arrow.circlepath", "Looking for past sessions", "Reading \(project)'s transcripts…") }
        if all.isEmpty { return ("clock.arrow.circlepath", "No past sessions yet", "Sessions you run in \(project) show up here.") }
        if shown.isEmpty { return ("magnifyingglass", "No matches", "No sessions match “\(query)”.") }
        return nil
    }

    private enum Pick { case resume(Account, String), jump(UUID), outside }

    private var selectedSession: PastSession? {
        let i = selected - 1   // item 0 is the header
        return shown.indices.contains(i) ? shown[i] : nil
    }

    private func pick(_ s: PastSession) -> Pick {
        if s.isLive {
            if let tab = data?.tabId(forClaudeSession: s.sessionId) { return .jump(tab) }
            return .outside
        }
        return .resume(s.account, s.sessionId)
    }

    override var primaryTitle: String {
        guard let s = selectedSession else { return "Resume" }
        switch pick(s) {
        case .resume(let a, _): return "Resume on \(LauncherFormat.clip(a.displayName, 16))"
        case .jump: return "Jump to tab"
        case .outside: return "Running outside \(AppName.shown)"
        }
    }

    override var primaryEnabled: Bool {
        guard let s = selectedSession else { return false }
        if case .outside = pick(s) { return false }
        return true
    }

    override func activate(clickCount: Int, force: Bool = false) {
        // A click selects; a double click, ↵ or ⌘N resumes.
        guard clickCount != 1 || force, let s = selectedSession else { return }
        switch pick(s) {
        case .resume(let a, let id): onResume?(a, id, folder)
        case .jump(let tab): onJump?(tab)
        case .outside: NSSound.beep()
        }
    }

    override func tab(_ step: Int) -> Bool { true }   // no account choice here: a transcript resumes where it lives

    override func cancel() -> Bool {
        onBack?()
        return true
    }
}
