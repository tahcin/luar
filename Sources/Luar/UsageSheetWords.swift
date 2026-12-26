import Foundation

// What Usage says (new look): each account's five hours and week in words, and the news above them. Everything comes from
// the last reading (Usage) and the forecast (DataSpine). A number that is old says how old, one that isn't there
// isn't shown, and nothing is worked out that the forecast doesn't say.

struct UsageLine: Equatable, Identifiable {
    enum Standing: Equatable {
        /// The five hours last until their reset; run out this many minutes early; haven't begun.
        case lasts, early(Int), full
        /// Used up: the five hours, or the week.
        case out
        case loggedOut
        /// They have only just begun, so there is no telling.
        case tooSoon
        /// By what was read it should have run out since, and nobody has looked: no guide any more.
        case old
        case unknown
    }
    let id: String
    var name: String, plan: String, crest: String
    var standing: Standing
    /// Whole percent of the five hours that is used. nil: not known.
    var used: Int?
    /// Whole percent of the tighter of the two windows.
    var tight: Int? { [used, wholeWeek?.used].compactMap { $0 }.max() }
    /// When what holds it back resets: the five hours, or the week once that is used up.
    var resets: Date?
    /// Both windows as every screen says them. nil: nothing is known of the account, or it is logged out.
    var fiveHours: UsageWindow?, wholeWeek: UsageWindow?
    /// "Week 29% used, resets Sunday, 9:00 am", and the models of which more is used.
    var week: String?, weekTip: String?
    /// A sentence of its own, and the same in a few words for a list of many.
    var sentence: String, short: String
    var readAt: Date?
    /// "as of 3:10 am": from two minutes on, because sessions elsewhere use the same account. Said once for the whole sheet
    /// where that is possible (`settle`).
    var asOf: String?
    /// It is being asked again, while its last numbers stand.
    var isLooking = false
    static let saysAge: TimeInterval = 2 * 60

    /// What the sheet says once about all of them, "Updating" or "As of 3:10 am", and the lines without what is then said.
    /// Numbers from different times say so themselves.
    static func settle(_ lines: [UsageLine], now: Date = Date()) -> (lines: [UsageLine], label: String?) {
        let known = lines.filter { $0.used != nil && $0.standing != .old }, at = known.compactMap(\.readAt)
        let updating = known.contains(where: \.isLooking)
        guard updating || known.contains(where: { $0.asOf != nil }), let first = at.min(), let last = at.max() else { return (lines, nil) }
        guard updating || last.timeIntervalSince(first) <= 10 * 60 else { return (lines, nil) }
        return (lines.map { var l = $0; l.asOf = nil; return l }, updating ? "Updating" : "As of " + Forecast.clock(first, now: now))
    }

    var wants: Bool { switch standing { case .early, .loggedOut: return true; default: return false } }
    /// Can a session run on it now, as far as is known?
    var isFine: Bool { standing == .lasts || standing == .full }
    var isOld: Bool { standing == .old }

    @MainActor static func all(_ accounts: [Account], usage: [String: Usage], forecast: (String) -> Forecast, now: Date = Date()) -> [UsageLine] {
        let list = AccountPrefs.ordered(accounts)
        return list.map { a in
            make(id: a.id, name: a.displayName, plan: a.tier, crest: AccountPrefs.crest(for: a, in: accounts), signedIn: !a.email.isEmpty,
                 usage: usage[a.id], forecast: forecast(a.id), login: AccountLogin.problem(for: a), note: UsageLook.note(a.id), now: now)
        }
    }

    static func make(id: String, name: String, plan: String, crest: String, signedIn: Bool = true, usage u: Usage?, forecast: Forecast, login: LoginProblem? = nil, note: UsageNote? = nil, now: Date = Date()) -> UsageLine {
        var l = UsageLine(id: id, name: name, plan: plan, crest: crest, standing: .unknown, used: nil, resets: nil, week: nil, weekTip: nil, sentence: "", short: "", readAt: u?.fetchedAt)
        let clock = { (d: Date) in Forecast.clock(d, now: now) }, moment = { (d: Date) in Forecast.moment(d, now: now) }
        func say(_ s: Standing, _ long: String, _ short: String) { l.standing = s; l.sentence = long; l.short = short }
        /// No number: what is being done about it, or why there is none; else what there is to say.
        func unread(_ long: String, _ short: String) {
            switch note {
            case .looking: say(.unknown, "Looking.", "Looking")
            case .cannot(let why, let brief): say(.unknown, why, brief)
            case nil: say(.unknown, long, short)
            }
        }
        let old = u?.isOld(now: now) ?? true
        let age = u.map { Self.age(now.timeIntervalSince($0.fetchedAt)) } ?? ""

        if let u {
            (l.fiveHours, l.wholeWeek) = UsageWindow.pair(u, note: note, now: now).map { ($0.five, $0.week) } ?? (nil, nil)
            if let w = l.wholeWeek, w.used != nil { l.week = w.line }
            l.weekTip = UsageWindow.models(u).map { "This week also " + $0 }
            if let s = u.session, s.resetsAt.map({ $0 > now }) ?? true { l.used = s.usedWhole; l.resets = s.resetsAt }
        }

        var f = forecast
        // The forecast is worked out when a reading comes in; time has passed since. It holds until its window ends.
        switch f {
        case .lasts(let r) where r <= now, .out(let r) where r <= now: f = .unknown
        case .early(let m, let r) where r.addingTimeInterval(-Double(m) * 60) <= now: f = .unknown
        default: break
        }
        switch f {
        case .loggedOut:
            l.used = nil; l.resets = nil; l.week = nil; l.weekTip = nil; l.fiveHours = nil; l.wholeWeek = nil
            say(.loggedOut, login == .signedOut ? "Signed out of Claude." : "The login expired.", "Logged out")
        case .out(let until):
            // Which of the two it is: the five hours reset soon, the week in days.
            let byWeek = u?.session.map { $0.percent < 99.5 } ?? true
            l.used = byWeek ? l.used : 100; l.resets = until
            let minutes = Int((until.timeIntervalSince(now) / 60).rounded(.up))
            say(.out, (byWeek ? "The week is used up. Back " : "Out of usage. Back ") + moment(until) + (minutes < 24 * 60 ? ", in \(Forecast.short(minutes))." : "."), "Out until " + clock(until))
        case .early(let m, let reset):
            say(.early(m), "Runs out around \(clock(reset.addingTimeInterval(-Double(m) * 60))). Resets \(moment(reset)).", "Runs out \(Forecast.short(m)) early")
        case .lasts(let reset):
            say(.lasts, "Lasts until its reset \(moment(reset)).", "Lasts until \(clock(reset))")
        case .unknown:
            if u == nil {
                if signedIn { unread("No reading yet. It comes with the next session here.", "No reading yet") }
                else { say(.unknown, "Not logged in with a Claude plan.", "No Claude plan") }
            } else if let used = l.used {
                // Read long enough after it began to have said something, and what it said is over.
                let isOver = old && used > 0 && (l.resets.map { r in u.map { $0.fetchedAt.timeIntervalSince(r.addingTimeInterval(-Forecast.window)) >= Forecast.tooSoon } ?? false } ?? true)
                if isOver {
                    say(.old, "Read \(age) ago." + (note == .looking ? " Looking again." : l.resets.map { " Resets \(moment($0))." } ?? ""), "Read \(age) ago")
                } else if l.resets == nil, used == 0 {
                    say(.full, "Not started. Its five hours begin with the next message.", "Not started yet")
                } else {
                    say(.tooSoon, (l.resets.map { "Resets \(moment($0)). " } ?? "") + "Too early to say if it lasts.", l.resets.map { "Resets \(moment($0))" } ?? "Too early to say")
                }
            } else {
                unread(old || u?.fiveEnded == true ? "Started over since it was last read, \(age) ago." : "Claude gave no number for the five hours.", old || u?.fiveEnded == true ? "No reading since its reset" : "No number")
            }
        }
        if let u, l.used != nil {
            l.isLooking = note == .looking
            if l.standing != .old { l.asOf = u.asOf(now: now, from: saysAge) }
        }
        return l
    }

    /// "12 minutes", "2 hours", "3 days"
    static func age(_ s: TimeInterval) -> String {
        func n(_ v: Int, _ w: String) -> String { "\(v) \(w)\(v == 1 ? "" : "s")" }
        let m = max(1, Int(s / 60))
        return m < 60 ? n(m, "minute") : m < 48 * 60 ? n(m / 60, "hour") : n(m / 1440, "day")
    }

    /// Everything about it, for VoiceOver.
    var spoken: String {
        [name + (plan.isEmpty ? "" : ", \(plan)"), used.map { PlanShare.words(Double($0)) + (asOf.map { ", " + $0 } ?? "") }, sentence, week, weekTip].compactMap { $0 }.joined(separator: ". ").replacingOccurrences(of: "..", with: ".")
    }
}

/// The news first; if there is none, that is the news.
struct UsageNews: Equatable {
    var title: String, lead: String

    static func names(_ l: [UsageLine]) -> String {
        guard l.count <= 4 else { return "\(l.count) accounts" }
        return list(l.map(\.name))
    }
    static func list(_ n: [String]) -> String { n.count < 2 ? n.joined() : n.dropLast().joined(separator: ", ") + " and " + n[n.count - 1] }

    /// `asks`: the app looks by itself (UsageLook).
    static func make(_ lines: [UsageLine], asks: Bool = false, now: Date = Date()) -> UsageNews {
        guard !lines.isEmpty else { return .init(title: "No accounts yet", lead: "") }
        let early = lines.filter { if case .early = $0.standing { return true }; return false }, fine = lines.filter(\.isFine), out = lines.filter { $0.standing == .out }
        let gone = lines.filter { $0.standing == .loggedOut }, soon = lines.filter { $0.standing == .tooSoon }, dim = lines.filter { $0.standing == .old || $0.standing == .unknown }
        let next = out.compactMap(\.resets).min(), are = { (l: [UsageLine]) in l.count == 1 ? "is" : "are" }

        if lines.allSatisfy({ $0.short == "No Claude plan" }) { return .init(title: "Log in to see your usage", lead: "It shows what is used of a Claude plan. An API account is paid by use instead.") }

        let title: String
        var told: [UsageLine] = []
        if early.count == 1, case .early(let m) = early[0].standing { title = "\(early[0].name) runs out \(Forecast.long(m)) early" }
        else if !early.isEmpty { title = "\(names(early)) run out early" }
        else if fine.isEmpty, soon.isEmpty, dim.isEmpty { title = next.map { "Nothing can run until \(Forecast.clock($0, now: now))" } ?? "Log in to start" }
        else if !out.isEmpty { title = "\(names(out)) \(are(out)) out of usage"; told = out }
        else if fine.isEmpty, soon.isEmpty {
            let last = dim.filter { $0.used != nil }.compactMap(\.readAt).max()
            title = last.map { "Last read \(UsageLine.age(now.timeIntervalSince($0))) ago" } ?? (dim.contains { $0.short == "Looking" } ? "Looking" : "No reading yet")
        }
        else if fine.isEmpty { title = lines.count == 1 ? "The five hours have just begun" : "Too early to say" }
        else if dim.isEmpty, soon.isEmpty { title = "Everything will last" }
        else { title = "\(names(fine)) will last" }

        var lead: [String] = []
        let going = fine.filter { $0.standing == .lasts }, full = fine.filter { $0.standing == .full }
        if going.count == 1, let f = going.first, let r = f.resets { lead.append("\(f.name) lasts until \(Forecast.clock(r, now: now)).") }
        else if !going.isEmpty { lead.append("\(names(going)) last until their resets.") }
        if full.count == lines.count { lead.append("Nothing has been used yet.") } else if !full.isEmpty { lead.append("Nothing is used on \(names(full)).") }
        if !soon.isEmpty, soon.count < lines.count { lead.append("It is too early to say for \(names(soon)).") }
        if !early.isEmpty, !out.isEmpty, told.isEmpty { lead.append("\(names(out)) \(are(out)) out of usage.") }
        if !gone.isEmpty { lead.append("\(names(gone)) \(are(gone)) logged out.") }
        if !dim.isEmpty {
            if dim.allSatisfy({ $0.short == "Looking" }) { lead.append("\(AppName.shown) asks Claude Code what is used\(dim.count == lines.count ? "" : " on " + names(dim)).") }
            else if fine.count + early.count + out.count + soon.count > 0 { lead.append("There is no fresh number for \(names(dim)).") }
            else if !asks, lines.allSatisfy({ $0.readAt == nil }) { lead.append("Start a session on an account: its first answer brings the number.") }
            else if asks { lead.append("\(AppName.shown) asks Claude Code about once an hour, and when you open this.") }
            else { lead.append("New numbers come with Claude’s answers, in sessions started from \(AppName.shown).") }
        }
        return .init(title: title, lead: lead.filter { !$0.isEmpty }.joined(separator: " "))
    }
}

// MARK: - The evening

extension UsageLine {
    func evening(now: Date) -> EveningAccount {
        func away(_ d: Date?) -> CGFloat { d.map { CGFloat($0.timeIntervalSince(now) / 60) } ?? .greatestFiniteMagnitude }
        let reset = away(resets), fate: EveningAccount.Fate
        switch standing {
        case .lasts: fate = .lasts
        case .early(let m): fate = .runsOut(max(0, reset - CGFloat(m)))
        case .out: fate = .atLimit
        case .full: fate = .full
        case .loggedOut: fate = .loggedOut
        case .tooSoon: fate = .unknown("Too early to say")
        case .old, .unknown: fate = .unknown(readAt == nil ? "No reading yet" : "No fresh number")
        }
        return EveningAccount(name: name, left: 1 - CGFloat(used ?? 100) / 100, reset: min(reset, UsageEvening.span * 4), resets: resets.map(Self.time) ?? "", fate: fate, spoken: sentence)
    }
    /// The time alone, in the Mac's own style: "4:40 pm".
    static func time(_ d: Date) -> String { Forecast.clock(d, now: d) }
    /// An hour along the ground: "5 pm", "17:00".
    static func hour(_ d: Date) -> String {
        let s = time(d)
        return s.hasSuffix("m") ? s.replacingOccurrences(of: ":00", with: "") : s
    }
}

enum UsageMoment {
    /// "At 5:10 pm, Work and Client can run". `m`: minutes from now.
    static func say(_ all: [EveningAccount], at m: CGFloat, now: Date) -> String {
        let free = all.filter { UsageEvening.level($0, at: m) > 0.001 }.map(\.name)
        let who = free.isEmpty ? "nothing" : free.count == all.count && all.count > 1 ? "every account" : UsageNews.list(free)
        return (m < 3 ? "Now" : "At " + UsageLine.time(now.addingTimeInterval(Double(m) * 60))) + ", \(who) can run"
    }
}
