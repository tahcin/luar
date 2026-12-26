import Foundation

// Whether an account's Claude login still works, known before a prompt is typed into it.
//
// Claude Code itself is asked; the login is its own and never read here. Two things are put together:
// - what its sessions say: an answer, or fresh usage numbers (StatusLine.swift), mean the login works; "Login expired ·
//   Please run /login" at the end of a turn means it may not;
// - `claude auth status` (ClaudeAuth.swift): logged in or not, and when the login ends.
//
// One of these alone is usually not proof: one session can be left with an old login while the account's is fine, and
// Claude says "not logged in" too when it can't reach the keychain. A wrong "expired" is worse than none, so
// `LoginEvidence` says so only when the pieces agree, and anything that isn't an answer about the login changes nothing.

/// What the person has to fix with /login.
enum LoginProblem: String {
    case expired, signedOut

    /// Short enough for an account card.
    var title: String { self == .expired ? "Login expired" : "Signed out" }
}

/// What `claude auth status` said about an account.
enum LoginCheck: Equatable {
    /// Logged in. `ends`: the latest day the login is expected to last, where Claude Code knows it.
    case signedIn(ends: Date?)
    /// Not logged in. `certain`: it is an account that must have had a login.
    case signedOut(certain: Bool)
    /// No answer, or one that made no sense.
    case unknown
}

/// Claude's last word on an account, from the end of a transcript.
enum ClaudeAnswer: Equatable {
    case worked(Date)
    case loginExpired(Date)
}

// MARK: - Weighing the evidence

/// One account's evidence. A value with no clock and no I/O of its own, so the rules can be tested.
struct LoginEvidence: Equatable {
    /// Two looks, or two complaints, closer together than this are one.
    static let apart: TimeInterval = 60
    /// Claude renews a login a little before its end, so its complaint can come this much earlier.
    static let renewsEarly: TimeInterval = 5 * 60
    /// A login that ends this much later than the one known before is another login.
    static let another: TimeInterval = 3600

    private(set) var problem: LoginProblem?
    /// When Claude last said the login expired, and nothing since showed otherwise.
    private(set) var claudeSaid: Date?
    /// The first of its complaints, and whether there was one a while later with nothing working in between.
    private var firstSaid: Date?
    private var saidAgain = false
    private var workedAt = Date.distantPast
    /// When the login ends, as last heard.
    private(set) var ends: Date?
    /// The first look of a row of looks that found no login.
    private var signedOutSince: Date?
    /// Claude answered on this account although `auth status` had said it isn't logged in: it is logged in some way that
    /// can't be seen from here (a token in the shell's startup files), and that answer means nothing for it.
    private var hidden = false
    private var last: (check: LoginCheck, at: Date)?

    init(claudeSaid: Date? = nil, ends: Date? = nil) { self.claudeSaid = claudeSaid; self.ends = ends }

    static func == (a: Self, b: Self) -> Bool { a.problem == b.problem && a.claudeSaid == b.claudeSaid && a.ends == b.ends }

    mutating func heard(_ answer: ClaudeAnswer) {
        switch answer {
        case .worked(let at):
            workedAt = max(workedAt, at)
            guard at > claudeSaid ?? .distantPast, signedOutSince.map({ at > $0 }) ?? true else { return }
            problem = nil
            claudeSaid = nil
            (firstSaid, saidAgain) = (nil, false)
        case .loginExpired(let at):
            guard at > workedAt, at > claudeSaid ?? .distantPast else { return }
            let first = firstSaid ?? claudeSaid ?? at
            firstSaid = first
            if at.timeIntervalSince(first) >= Self.apart { saidAgain = true }
            claudeSaid = at
            // A look from after that moment settles it; otherwise the caller looks again.
            if let last, last.at >= at { saw(last.check, at: last.at) }
        }
    }

    mutating func saw(_ check: LoginCheck, at now: Date) {
        if check != .unknown { last = (check, now) }
        switch check {
        case .signedIn(let until):
            let isAnother = until.map { u in ends.map { u > $0.addingTimeInterval(Self.another) } ?? false } ?? false
            // There was none a moment ago: somebody has logged in again.
            let isBack = signedOutSince != nil || problem == .signedOut
            signedOutSince = nil
            hidden = false
            if let until { ends = until }
            if isAnother || isBack {
                problem = nil; claudeSaid = nil
                (firstSaid, saidAgain) = (nil, false)
            } else if let said = claudeSaid {
                // Claude's word, and either the login has reached its end or Claude has said it twice.
                if saidAgain || until.map({ $0 <= max(now, said.addingTimeInterval(Self.renewsEarly)) }) ?? false { problem = .expired }
            }
        case .signedOut(let certain):
            if let since = signedOutSince, workedAt > since { hidden = true }
            guard !hidden else { return }
            if claudeSaid != nil { signedOutSince = signedOutSince ?? now; problem = .expired; return }
            guard certain else { return }
            // Twice, a while apart: Claude may be renewing the login right now.
            if let since = signedOutSince {
                if now.timeIntervalSince(since) >= Self.apart { problem = problem ?? .signedOut }
            } else {
                signedOutSince = now
            }
        case .unknown:
            break
        }
    }

    /// No login was found once; a second look is what makes it certain.
    var wantsSecondLook: Bool { signedOutSince != nil && problem == nil && !hidden }
}

// MARK: - Per account

@MainActor
enum AccountLogin {
    /// Posted on the main queue when an account's problem appears or goes away.
    static let didChange = Notification.Name("MochiAccountLoginChanged")
    /// [accountId: seconds since 1970]: when Claude last said the login expired. A date, nothing else.
    private static let key = "accounts.loginExpiredSaid"
    /// The same for when each login ends, so that a new login is known as one also after a relaunch.
    private static let endsKey = "accounts.loginEnds"

    private static var evidence: [String: LoginEvidence] = [:]
    /// Previews and tests: problems shown without any evidence.
    static var staged: [String: LoginProblem] = [:]

    static func problem(for account: Account) -> LoginProblem? { staged[account.id] ?? evidence[account.id]?.problem }

    /// Something says this account's login may be dead: worth another look when its settings file changes.
    static func isInDoubt(_ id: String) -> Bool { evidence[id].map { $0.problem != nil || $0.claudeSaid != nil } ?? (saved(id, key) != nil) }
    static func wantsSecondLook(_ id: String) -> Bool { evidence[id]?.wantsSecondLook ?? false }

    static func saw(_ check: LoginCheck, for id: String, at now: Date = Date()) { change(id) { $0.saw(check, at: now) } }
    static func heard(_ answer: ClaudeAnswer, for id: String) { change(id) { $0.heard(answer) } }

    static func forget(_ id: String) {
        evidence[id] = nil
        save(id, nil, key)
        save(id, nil, endsKey)
    }

    private static func change(_ id: String, _ body: (inout LoginEvidence) -> Void) {
        let before = evidence[id] ?? LoginEvidence(claudeSaid: saved(id, key), ends: saved(id, endsKey))
        var after = before
        body(&after)
        evidence[id] = after
        if after.claudeSaid != before.claudeSaid { save(id, after.claudeSaid, key) }
        if after.ends != before.ends { save(id, after.ends, endsKey) }
        if after.problem != before.problem { NotificationCenter.default.post(name: didChange, object: nil) }
    }

    private static func saved(_ id: String, _ key: String) -> Date? {
        (UserDefaults.standard.dictionary(forKey: key)?[id] as? Double).map(Date.init(timeIntervalSince1970:))
    }

    private static func save(_ id: String, _ date: Date?, _ key: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        guard date != nil || all[id] != nil else { return }
        all[id] = date?.timeIntervalSince1970
        if all.isEmpty { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(all, forKey: key) }
    }
}

// MARK: - Claude's own words

/// Reads the end of transcripts. Off the main thread.
enum ClaudeAnswers {
    private static let window: UInt64 = 64 << 10
    private static let assistant = Data("\"assistant\"".utf8)

    /// The last thing Claude said in a transcript that bears on the login: a real answer, or "log in again".
    static func last(in path: String) -> ClaudeAnswer? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd(), size > 0 else { return nil }
        let start = size > window ? size - window : 0
        try? fh.seek(toOffset: start)
        guard let data = try? fh.readToEnd() else { return nil }
        for line in data.split(separator: 0x0A).reversed() where line.range(of: assistant) != nil {
            if let answer = parse(Data(line)) { return answer }
        }
        return nil
    }

    /// nil for anything that says nothing about the login. "Not logged in" is left out on purpose: Claude also says it
    /// when it can't reach the keychain, on accounts whose login is fine. `claude auth status` settles that case.
    static func parse(_ line: Data) -> ClaudeAnswer? {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], o["type"] as? String == "assistant",
              let at = ClaudeDate.parse(o["timestamp"] as? String), let msg = o["message"] as? [String: Any] else { return nil }
        if o["isApiErrorMessage"] as? Bool == true || o["error"] != nil {
            guard o["error"] as? String == "authentication_failed" else { return nil }
            let text = ((msg["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: " ") ?? "").lowercased()
            let dead = ["login expired", "login reached its time limit", "token revoked"].contains { text.contains($0) }
            return dead && text.contains("/login") ? .loginExpired(at) : nil
        }
        // "<synthetic>" lines are Claude Code's own, not an answer from the API.
        guard let model = msg["model"] as? String, !model.hasPrefix("<") else { return nil }
        return .worked(at)
    }

    /// The account's latest answer, from its few newest transcripts. Lists every project folder: once per launch, and only
    /// for an account whose login is gone or at its end.
    static func latest(for account: Account) -> ClaudeAnswer? {
        let fm = FileManager.default
        let root = account.dir.appendingPathComponent("projects")
        var newest: [(path: String, modified: Int)] = []
        for project in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            let dir = root.appendingPathComponent(project).path
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".jsonl") {
                var st = stat()
                if stat(dir + "/" + name, &st) == 0 { newest.append((dir + "/" + name, st.st_mtimespec.tv_sec)) }
            }
        }
        newest.sort { $0.modified > $1.modified }
        return newest.prefix(5).compactMap { last(in: $0.path) }.max { $0.at < $1.at }
    }
}

extension ClaudeAnswer {
    var at: Date {
        switch self { case .worked(let d), .loginExpired(let d): return d }
    }
}

// MARK: - Self-test (part of `--page-window accounts --accounts-selftest`)

#if !MOCHI_LEAN
extension LoginEvidence {
    /// The rules alone, on made-up times: no Claude Code, no files. Prints PASS/FAIL lines.
    static func selfTest() -> Bool {
        var ok = true
        func expect(_ name: String, _ cond: Bool) { print("\(cond ? "PASS" : "FAIL")  login: \(name)"); ok = ok && cond }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
        let later = at(20 * 1440)

        var e = LoginEvidence()
        e.saw(.signedIn(ends: later), at: at(0)); e.saw(.unknown, at: at(5)); e.saw(.signedIn(ends: nil), at: at(10))
        expect("logged in, or no answer, says nothing", e.problem == nil)
        e.saw(.signedIn(ends: at(5)), at: at(60))
        expect("a login past its expected end alone is not proof", e.problem == nil)

        e = LoginEvidence()
        e.saw(.signedIn(ends: later), at: at(0))
        e.heard(.loginExpired(at(1)))
        expect("Claude's word waits for a look", e.problem == nil && e.claudeSaid != nil)
        e.saw(.signedIn(ends: later), at: at(1.1))
        expect("one session's word against a login that is there is not proof", e.problem == nil)
        e.heard(.loginExpired(at(1.5)))
        expect("nor is the same trouble half a minute later", e.problem == nil)
        e.heard(.worked(at(3)))
        expect("another session's answer clears it", e.claudeSaid == nil)
        e.heard(.loginExpired(at(2)))
        expect("an older complaint doesn't bring it back", e.claudeSaid == nil)

        e = LoginEvidence()
        e.heard(.loginExpired(at(0))); e.saw(.signedIn(ends: later), at: at(0.1))
        e.heard(.loginExpired(at(10))); e.saw(.signedIn(ends: later), at: at(10.1))
        expect("said twice, with nothing working in between", e.problem == .expired)
        e.saw(.unknown, at: at(11)); e.saw(.signedIn(ends: later), at: at(12))
        expect("no answer, or the same login, doesn't clear it", e.problem == .expired)
        e.saw(.signedIn(ends: at(30 * 1440)), at: at(13))
        expect("a new login does", e.problem == nil && e.claudeSaid == nil)

        e = LoginEvidence()
        e.heard(.loginExpired(at(0))); e.saw(.signedIn(ends: at(-1)), at: at(0.1))
        expect("Claude's word and a login at its end", e.problem == .expired)
        e.heard(.worked(at(20)))
        expect("an answer clears it", e.problem == nil)

        e = LoginEvidence()
        e.heard(.loginExpired(at(0))); e.saw(.signedOut(certain: false), at: at(0.1))
        expect("Claude's word and no login", e.problem == .expired)
        e.saw(.signedIn(ends: later), at: at(9))
        expect("logged in again", e.problem == nil && e.claudeSaid == nil)

        e = LoginEvidence(claudeSaid: at(0), ends: at(-1))
        e.saw(.signedIn(ends: at(-1)), at: at(900))
        expect("known again after a relaunch", e.problem == .expired)
        e = LoginEvidence(claudeSaid: at(0), ends: at(-1))
        e.saw(.signedIn(ends: later), at: at(900))
        expect("and so is a login from meanwhile", e.problem == nil && e.claudeSaid == nil)

        e = LoginEvidence()
        e.saw(.signedOut(certain: false), at: at(0)); e.saw(.signedOut(certain: false), at: at(5))
        expect("an account that may never have had a login is left alone", e.problem == nil && !e.wantsSecondLook)
        e.saw(.signedOut(certain: true), at: at(10))
        expect("one look without a login is not signed out", e.problem == nil && e.wantsSecondLook)
        e.saw(.signedOut(certain: true), at: at(10.5))
        expect("nor two at once", e.problem == nil)
        e.saw(.signedOut(certain: true), at: at(12))
        expect("two apart are", e.problem == .signedOut && !e.wantsSecondLook)
        e.heard(.worked(at(8)))
        expect("an answer from before doesn't clear it", e.problem == .signedOut)
        e.heard(.worked(at(20)))
        expect("one from after does", e.problem == nil)
        e.saw(.signedOut(certain: true), at: at(30)); e.saw(.signedOut(certain: true), at: at(40))
        expect("an account that answers although it seems logged out is never said to be", e.problem == nil)

        func line(_ error: String?, _ text: String, model: String = "claude-opus-5-6") -> Data {
            var o: [String: Any] = ["type": "assistant", "timestamp": "2026-12-16T08:41:52.982Z",
                                    "message": ["model": model, "content": [["type": "text", "text": text]]]]
            if let error { o["error"] = error; o["isApiErrorMessage"] = true }
            return try! JSONSerialization.data(withJSONObject: o)
        }
        func isExpired(_ d: Data) -> Bool { if case .loginExpired? = ClaudeAnswers.parse(d) { return true }; return false }
        func worked(_ d: Data) -> Bool { if case .worked? = ClaudeAnswers.parse(d) { return true }; return false }
        expect("reads both of Claude's messages", isExpired(line("authentication_failed", "Login expired · Please run /login", model: "<synthetic>"))
               && isExpired(line("authentication_failed", "Login reached its time limit · Please run /login", model: "<synthetic>")))
        expect("“Not logged in” and other errors say nothing", ClaudeAnswers.parse(line("authentication_failed", "Not logged in · Please run /login")) == nil
               && ClaudeAnswers.parse(line("rate_limit", "Login expired · Please run /login")) == nil
               && ClaudeAnswers.parse(line(nil, "No response requested.", model: "<synthetic>")) == nil)
        expect("text about logins in an answer is an answer", worked(line(nil, "It says: Login expired · Please run /login")))
        return ok
    }
}
#endif
