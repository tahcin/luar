import Foundation

// Which account a new session starts on: the one rule, for Home, a project's page, New project, ⌘K, a pane's "another
// account" and the menu bar. No other place of the new look decides it. (The old look keeps its own.)
//
//   Somebody chose a default:  the project's last account, else that default; one that is logged out or out of usage is
//                              passed over.
//   Nobody did, and
//     "the project's last":    the account the project had last, else the one used last anywhere, else the first one that can
//                              start. If the one it belongs on can't, the box says so and offers the next.
//     "most usage left":       the account with the most usage left, counting the tighter of its five hours and its week.
//
// Which of the two is a setting (`Rule`). Without a choice it is the project's last for somebody new, so that work and
// private life stay apart, and most usage left for everybody who used the app before there was a choice.
//
// Equal ones go by the sidebar's order. What was picked stays while somebody is at the box (`StartHold`).

enum StartAccount {
    enum Rule: String, CaseIterable {
        case last, most
        /// In Settings, without a full stop.
        var title: String { self == .last ? "The project’s last account" : "The one with most usage left" }
        /// At the end of "New sessions will start …".
        var place: String { self == .last ? "on the account the project had last" : "where most usage is left" }
        static var now: Rule { MochiSettings.startRule }
    }

    /// An account as the rule sees it, in the sidebar's order.
    struct Candidate: Equatable {
        var id: String
        /// Logged in and not out of usage, as far as is known.
        var canStart = true
        var isLoggedOut = false
        /// Whole percent; nil while nothing is known of it.
        var left: Int?
    }

    /// What is left of the tighter of the two windows, as the numbers on the screen have it. A window that ended since it
    /// was read is a new one. nil: nothing was ever read.
    static func left(_ usage: Usage?, now: Date = Date()) -> Int? {
        guard let u = usage?.droppingExpired(now: now) else { return nil }
        var used = u.weekly.filter { !$0.isOneModel }.map(\.usedWhole)
        if let s = u.session { used.append(s.usedWhole) } else if u.fiveEnded { used.append(0) }
        if used.isEmpty, u.weekEnded { used.append(0) }
        return used.max().map { 100 - $0 }
    }

    /// The one with the most left that can start now; those nothing is known of come after all others.
    static func most(_ all: [Candidate]) -> String? {
        var best: Candidate?
        for c in all where c.canStart && (best == nil || (c.left ?? -1) > (best?.left ?? -1)) { best = c }
        return best?.id
    }

    /// The account a session belongs on, whether or not it can start there now: with a chosen default, and by the project's
    /// last. nil: it belongs nowhere in particular. `anywhere`: the account used last in any project.
    static func belongs(_ all: [Candidate], chosen: String?, last: String?, rule: Rule = .most, anywhere: String? = nil) -> String? {
        func here(_ id: String?) -> String? { id.flatMap { id in all.contains { $0.id == id } ? id : nil } }
        if let chosen = here(chosen) { return here(last) ?? chosen }
        return rule == .last ? here(last) ?? here(anywhere) : nil
    }

    /// The account a session starts on. When none can: one that is logged in, else the first.
    static func pick(_ all: [Candidate], chosen: String?, last: String? = nil, rule: Rule = .most, anywhere: String? = nil) -> String? {
        func able(_ id: String?) -> String? { id.flatMap { id in all.contains { $0.id == id && $0.canStart } ? id : nil } }
        if let chosen, all.contains(where: { $0.id == chosen }), let id = able(last) ?? able(chosen) { return id }
        let next = rule == .last ? able(last) ?? able(anywhere) ?? all.first(where: \.canStart)?.id : most(all)
        return next ?? all.first { !$0.isLoggedOut }?.id ?? all.first?.id
    }

    // MARK: As it is set

    @MainActor static func belongs(_ all: [Candidate], last: String? = nil) -> String? {
        belongs(all, chosen: AccountPrefs.defaultAccountId, last: last, rule: .now, anywhere: LauncherDefaults.lastAnywhere)
    }
    @MainActor static func pick(_ all: [Candidate], last: String? = nil) -> String? {
        pick(all, chosen: AccountPrefs.defaultAccountId, last: last, rule: .now, anywhere: LauncherDefaults.lastAnywhere)
    }
    /// Another one that can take a session now; nil: none can.
    @MainActor static func other(_ all: [Candidate]) -> String? { pick(all).flatMap { id in all.contains { $0.id == id && $0.canStart } ? id : nil } }

    // MARK: The accounts there are

    @MainActor static func candidates(_ accounts: [Account], usage: [String: Usage], now: Date = Date()) -> [Candidate] {
        AccountPrefs.ordered(accounts).map { a in
            Candidate(id: a.id, canStart: Commands.unusable(a, now: now) == nil, isLoggedOut: AccountLogin.problem(for: a) != nil, left: left(usage[a.id], now: now))
        }
    }
    /// Where a session begun now, in no project in particular, would start.
    @MainActor static func now(_ store: Store) -> Account? {
        let id = pick(candidates(store.accounts, usage: store.usage))
        return store.accounts.first { $0.id == id }
    }
}

/// What the rule picked for a box, kept while somebody is at it: numbers that come in meanwhile don't change the account
/// under their hands. Another place, another default or rule, or `letGo` asks the rule again.
@MainActor struct StartHold {
    private var kept: (id: String, place: String?, by: String?)?

    mutating func letGo() { kept = nil }

    /// `pick`: what the rule says now. Nothing is kept before any number is there, so the first numbers may still decide.
    mutating func account(_ all: [PageAccount], at place: String?, _ pick: () -> PageAccount?) -> PageAccount? {
        let by = "\(StartAccount.Rule.now) \(AccountPrefs.defaultAccountId ?? "")"
        if let k = kept, k.place == place, k.by == by, let a = all.first(where: { $0.id == k.id }) { return a }
        let a = pick()
        kept = a.flatMap { a in all.contains { $0.roomLeft != nil } ? (a.id, place, by) : nil }
        return a
    }
}
