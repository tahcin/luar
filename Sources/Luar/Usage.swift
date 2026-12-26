import Foundation

struct Limit: Identifiable, Equatable {
    let id: String
    let label: String
    let percent: Double
    let resetsAt: Date?
    /// Set where a limit is shown on its own and its number isn't fresh.
    var readAt: Date? = nil

    /// What is used of it: 0 to 1, whole percent, and in words.
    var used: Double { PlanShare.part(percent) }
    var usedWhole: Int { PlanShare.whole(percent) }
    var usedWords: String { PlanShare.words(percent) }

    /// "Weekly · Opus": one model's own week, not the whole plan's.
    var isOneModel: Bool { label.contains(" · ") }
}

/// A share of a plan as the whole app says it: what is USED, like Claude's own /usage, for the five hours and the week.
/// Every number, bar, ring and sentence about a plan comes through here, so no two screens can count the other way round.
/// (A session's context is another thing: that says what is left.)
enum PlanShare {
    static func part(_ percent: Double) -> Double { min(1, max(0, percent / 100)) }
    static func whole(_ percent: Double) -> Int { Int((part(percent) * 100).rounded()) }
    /// "11% used"
    static func words(_ percent: Double) -> String { "\(whole(percent))% used" }
    static func words(part: Double) -> String { words(part * 100) }
}

/// What is used of a plan, as Claude Code last said it: to a session's status line (StatusLine.swift), or in the copy it
/// keeps for itself. The app asks nobody.
struct Usage: Equatable {
    var session: Limit?
    var weekly: [Limit] = []
    /// When these numbers were new, not when they were read from a file.
    var fetchedAt: Date
    /// The window that was read has ended since, and what was read of it is gone.
    var fiveEnded = false, weekEnded = false

    /// Numbers come with Claude's answers and from the quiet look (UsageLook). After this long they may no longer match
    /// what Claude Code shows, so whoever shows them says from when they are.
    static let freshFor: TimeInterval = 8 * 60

    func isOld(now: Date = Date()) -> Bool { now.timeIntervalSince(fetchedAt) > Self.freshFor }
    var stale: Bool { isOld() }

    /// A saved limit whose window has since reset says nothing about the new window.
    func droppingExpired(now: Date = Date()) -> Usage {
        var u = self
        if let s = u.session, let r = s.resetsAt, r <= now { u.session = nil; u.fiveEnded = true }
        if u.weekly.contains(where: { !$0.isOneModel && $0.resetsAt.map { $0 <= now } ?? false }) { u.weekEnded = true }
        u.weekly.removeAll { ($0.resetsAt.map { $0 <= now }) ?? false }
        return u
    }

    /// The next moment something here stops being true by itself: the numbers get old, a window resets.
    func changes(after now: Date) -> Date? {
        ([fetchedAt.addingTimeInterval(Self.freshFor), session?.resetsAt] + weekly.map(\.resetsAt)).compactMap { $0 }.filter { $0 > now }.min()
    }

    /// "read at 2:40 pm" for numbers that aren't fresh.
    func readWords(now: Date = Date()) -> String? { isOld(now: now) ? "read " + Forecast.moment(fetchedAt, now: now) : nil }

    /// "as of 2:40 pm", small beside numbers that aren't fresh.
    func asOf(now: Date = Date(), from: TimeInterval = Usage.freshFor) -> String? { now.timeIntervalSince(fetchedAt) >= from ? "as of " + Forecast.clock(fetchedAt, now: now) : nil }

    /// Beside an account's name: what its forecast says; without one, how old the number is or that there is none.
    static func words(_ usage: Usage?, _ forecast: Forecast, note: UsageNote? = nil, saysWhen: Bool = false, now: Date = Date()) -> String {
        if let said = forecast.line(now: now) { return said + (saysWhen && forecast != .loggedOut ? usage?.asOf(now: now).map { ", " + $0 } ?? "" : "") }
        guard let u = usage?.droppingExpired(now: now), u.session != nil else {
            switch note {
            case .looking: return "Looking"
            case .cannot(_, let short): return short
            case nil: return "Usage not known yet"
            }
        }
        if u.session?.resetsAt == nil, u.session?.usedWhole == 0 { return "Not started yet" }
        return u.readWords(now: now).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Too early to say if it lasts"
    }
}

/// The copy of its usage numbers Claude Code keeps in .claude.json, where there is one.
enum SavedUsage {
    static func read(_ account: Account) -> Usage? { read(config: AccountDiscovery.config(account.configFile)) }

    /// From an already parsed .claude.json.
    static func read(config json: [String: Any]?) -> Usage? {
        guard let cache = json?["cachedUsageUtilization"] as? [String: Any], let util = cache["utilization"] as? [String: Any],
              let ms = (cache["fetchedAtMs"] as? NSNumber)?.doubleValue, ms > 0
        else { return nil }
        // Somebody else has logged in since.
        if let whose = cache["accountUuid"] as? String, let now = (json?["oauthAccount"] as? [String: Any])?["accountUuid"] as? String, whose != now { return nil }
        return parse(util, fetchedAt: min(Date(), Date(timeIntervalSince1970: ms / 1000)))
    }

    static func parse(_ u: [String: Any], fetchedAt: Date) -> Usage {
        var usage = Usage(fetchedAt: fetchedAt)
        if let limits = u["limits"] as? [[String: Any]] {
            for (i, l) in limits.enumerated() {
                // No number is no reading, not nothing used.
                guard let pct = (l["percent"] as? NSNumber)?.doubleValue else { continue }
                let group = l["group"] as? String ?? ""
                let resets = ClaudeDate.parse(l["resets_at"] as? String)
                let model = ((l["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
                if group == "session" {
                    usage.session = Limit(id: "session", label: "5-hour", percent: pct, resetsAt: resets)
                } else {
                    let base = group == "weekly" ? "Weekly" : group.capitalized
                    usage.weekly.append(Limit(id: "\(group)-\(i)", label: model.map { "\(base) · \($0)" } ?? base,
                                              percent: pct, resetsAt: resets))
                }
            }
        } else {
            func window(_ name: String, _ id: String, _ label: String) -> Limit? {
                guard let w = u[name] as? [String: Any], let pct = (w["utilization"] as? NSNumber)?.doubleValue else { return nil }
                return Limit(id: id, label: label, percent: pct, resetsAt: ClaudeDate.parse(w["resets_at"] as? String))
            }
            usage.session = window("five_hour", "session", "5-hour")
            usage.weekly = window("seven_day", "weekly", "Weekly").map { [$0] } ?? []
        }
        return usage
    }
}

enum ClaudeDate {
    private static let iso = ISO8601DateFormatter()

    /// "2026-10-17T07:29:59.925242+00:00" — ISO8601DateFormatter chokes on 6 fractional digits, so drop them.
    static func parse(_ s: String?) -> Date? {
        guard let s else { return nil }
        let trimmed = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return iso.date(from: trimmed)
    }
}

// MARK: - The two windows of a plan

/// The five hours or the week of an account, as every screen says it: what is used, and when it resets. No other place
/// works out these words.
struct UsageWindow: Equatable {
    enum State: Equatable {
        case running
        /// Nothing used, and it has no end yet: it begins with the next message.
        case notStarted
        case usedUp
        /// It has reset since it was last read.
        case startedOver
        case unknown
    }
    var name: String
    var state = State.unknown
    /// Whole percent; nil while it isn't known.
    var used: Int?
    var resets: Date?
    /// "resets tomorrow, 5:30 am", "begins with your next message", "looking".
    var words = ""

    /// "Week 39% used, resets Sunday, 4:30 am"
    var line: String { [used.map { "\(name) \($0)% used" } ?? name, words].filter { !$0.isEmpty }.joined(separator: ", ") }

    static func resets(_ d: Date, now: Date) -> String { "resets " + Forecast.clock(d, now: now) }

    /// Both windows of an account. `usage` as it was read: a window that has ended since is told from one that was never
    /// known. nil: nothing at all is known of it.
    static func pair(_ usage: Usage?, note: UsageNote? = nil, now: Date = Date()) -> (five: UsageWindow, week: UsageWindow)? {
        guard let u = usage else { return nil }
        func make(_ name: String, _ l: Limit?, hadOne: Bool) -> UsageWindow {
            var w = UsageWindow(name: name)
            guard let l, l.resetsAt.map({ $0 > now }) ?? true else {
                w.state = l != nil || hadOne ? .startedOver : .unknown
                w.words = note == .looking ? "looking" : w.state == .startedOver ? "started over since it was read" : "not known yet"
                return w
            }
            w.used = l.usedWhole
            w.resets = l.resetsAt
            w.state = l.percent >= 99.5 ? .usedUp : l.usedWhole == 0 && l.resetsAt == nil ? .notStarted : .running
            w.words = l.resetsAt.map { resets($0, now: now) } ?? (w.state == .notStarted ? "begins with your next message" : "")
            return w
        }
        return (make("5 hours", u.session, hadOne: u.fiveEnded), make("Week", u.weekly.filter { !$0.isOneModel }.max { $0.percent < $1.percent }, hadOne: u.weekEnded))
    }

    /// Models of which more is used than of the whole week: "60% for Opus".
    static func models(_ usage: Usage?) -> String? {
        guard let u = usage else { return nil }
        let all = u.weekly.first { !$0.isOneModel }?.percent ?? 0
        let more = u.weekly.filter { $0.isOneModel && $0.percent > all }.sorted { $0.percent > $1.percent }
        return more.isEmpty ? nil : more.map { "\($0.usedWhole)% for " + ($0.label.components(separatedBy: " · ").last ?? $0.label) }.joined(separator: ", ")
    }
}
