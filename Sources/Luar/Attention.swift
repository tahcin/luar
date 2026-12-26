import AppKit
import Combine
import UserNotifications

// The attention layer (spec 5.2, 5.4, 6a, milestone M4): macOS notifications when a session finishes or
// needs input in a tab you aren't looking at, the dock badge, ⌘⇧A, and the "near the 5-hour limit"
// strip (docs/mock/Moments.dc.html, cards 02 and 03).
//
// No timers anywhere (spec 6a): everything runs off SessionStore's coalesced snapshots, window key
// changes and clicks. The badge is written at most four times a second and only when it changes.

// BEGIN AttentionPolicy — pure decisions, Foundation only (unit-tested by a harness outside the app).

enum AttentionPolicy {
    enum Reason: Equatable { case finished, needsInput, notification }

    /// At most one notification per session per this many seconds.
    static let coalesceInterval: TimeInterval = 10
    /// Badge writes at most four times a second (spec 6a).
    static let badgeInterval: TimeInterval = 0.25

    /// Post a macOS notification for this tab now? Never for a tab the user is looking at (the
    /// selected tab of the key window, or one showing in another pane), never twice within `coalesceInterval`, and never for a bare
    /// bell from a plain shell (tab completion rings it all the time).
    static func shouldNotify(tab: UUID, focusedTab: UUID?, lastPosted: Date?, now: Date,
                             isClaude: Bool, reason: Reason, hasText: Bool) -> Bool {
        decide(tab: tab, focusedTab: focusedTab, lastPosted: lastPosted, now: now, isClaude: isClaude,
               reason: reason, hasText: hasText) == .post
    }

    /// What to do with a session event (spec 9b.2: notifications grouped per session, no repeats):
    /// `post` a new alert (banner and sound); `collapse` it into the session's existing notification
    /// quietly (replaced in place, no sound, no banner) because the last alert for that session was
    /// under `coalesceInterval` ago; or `skip` it (the user is looking at that session, or a bare shell bell).
    enum Decision: Equatable { case post, collapse, skip }

    /// `onScreen`: the session shows in some pane of a visible Mochi window while Mochi is frontmost. That
    /// counts as seen for the banner and sound; its waiting mark in the sidebar stays (SessionStore's).
    static func decide(tab: UUID, focusedTab: UUID?, onScreen: Bool = false, lastPosted: Date?, now: Date,
                       isClaude: Bool, reason: Reason, hasText: Bool) -> Decision {
        if tab == focusedTab || onScreen { return .skip }
        if !isClaude && reason == .notification && !hasText { return .skip }
        if let last = lastPosted, now.timeIntervalSince(last) < coalesceInterval { return .collapse }
        return .post
    }

    /// The subtitle of a notification that collapsed `count` events (nil for one).
    static func collapsedSubtitle(count: Int) -> String? { count > 1 ? "\(count) updates" : nil }

    /// Title = the session's name. Body = what happened · project · account, e.g.
    /// "Claude finished · workshops · claude". The program's own OSC 9/99/777 text replaces the
    /// first part when it sent one.
    static func content(sessionName: String, project: String, account: String?, isClaude: Bool,
                        reason: Reason, text: String?) -> (title: String, body: String, what: String) {
        let what: String
        if let text, !text.trimmingCharacters(in: .whitespaces).isEmpty { what = text }
        else if !isClaude { what = "Wants your attention" }
        else {
            switch reason {
            case .finished: what = "Claude finished"
            case .needsInput, .notification: what = "Claude needs your input"
            }
        }
        let parts = [what, project] + (account.map { [$0] } ?? [])
        let title = sessionName.isEmpty ? project : sessionName
        return (title, parts.filter { !$0.isEmpty }.joined(separator: " · "), what)
    }

    /// The new look's words (docs/redesign/prototype): whose it is and how it stands, which session, what it wants or did.
    /// `sure`: `face` says the same as the event did, so its line is about this event and not the one before.
    struct Words: Equatable { var title, subtitle, body: String; var sure: Bool }
    static func words(_ face: SessionFace?, name: String, project: String, isClaude: Bool, reason: Reason, text: String?) -> Words {
        let said = text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        guard isClaude, face?.isShell != true else {
            return Words(title: name.isEmpty ? project : name, subtitle: name.isEmpty ? "" : project, body: said ?? "Something in this shell wants you to look", sure: true)
        }
        let title = face?.title ?? name, wants = reason != .finished || face?.wantsYou == true
        if wants {
            let sure = face?.wantsYou == true
            return Words(title: "\(project) needs you", subtitle: title, body: sure ? face!.line : said ?? "Claude is waiting for your answer", sure: sure)
        }
        let sure = face.map { $0.state == .done || $0.state == .seen } ?? false
        return Words(title: "\(project) is done", subtitle: title, body: sure ? face!.line : said ?? "Claude finished", sure: sure && face!.line != "Finished")
    }

    /// ⌘⇧A: the next waiting tab after `current` in sidebar order, wrapping around. `current` itself
    /// comes last, so pressing it on the only waiting tab stays put.
    static func nextWaiting(after current: UUID?, order: [UUID], waiting: Set<UUID>) -> UUID? {
        guard !order.isEmpty else { return nil }
        let start = current.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        for k in 0..<order.count {
            let id = order[(start + k) % order.count]
            if waiting.contains(id) { return id }
        }
        return nil
    }

    static func badgeLabel(count: Int) -> String? { count > 0 ? "\(count)" : nil }

    // MARK: 5-hour limit strip

    /// The strip shows at or above this share of the 5-hour window.
    static let limitShowPercent: Double = 90
    /// A dismissal without a known reset time lasts this long (one 5-hour window).
    static let limitDismissFallback: TimeInterval = 5 * 3600

    static func limitShouldShow(percent: Double?, dismissedUntil: Date?, now: Date) -> Bool {
        guard let percent, percent >= limitShowPercent else { return false }
        if let until = dismissedUntil, now < until { return false }
        return true
    }

    /// The other account to suggest: the lowest known 5-hour usage, and only if it's lower than the
    /// current account's. Returns an index into `others`.
    static func bestAlternative(current: Double?, others: [Double?]) -> Int? {
        var best: (i: Int, p: Double)?
        for (i, p) in others.enumerated() {
            guard let p else { continue }
            if best == nil || p < best!.p { best = (i, p) }
        }
        guard let best else { return nil }
        if let current, best.p >= current { return nil }
        return best.i
    }

    /// "38m left", "1h 5m left"; nil when the reset time is unknown.
    static func timeLeft(until reset: Date?, now: Date) -> String? {
        guard let reset else { return nil }
        let s = Int(reset.timeIntervalSince(now))
        if s < 60 { return "resetting" }
        let h = s / 3600, m = (s % 3600) / 60
        return (h > 0 ? "\(h)h \(m)m" : "\(m)m") + " left"
    }
}

// END AttentionPolicy

// MARK: - AttentionCenter

/// Notifications, dock badge, ⌘⇧A and clearing. The integrator creates one, calls `watch(window:)`
/// with the terminal window and sets `onOpenTab` to focus the window and tab.
///
/// It takes over `sessions.onAttention` (chaining any earlier closure), `tabs.onFocus`, and the
/// app-wide UNUserNotificationCenter delegate (Store's usage alerts then also show while Mochi is
/// frontmost; their clicks carry no tab and are ignored).
@MainActor
final class AttentionCenter: NSObject, UNUserNotificationCenterDelegate {
    /// A notification for this tab was clicked. Focus the window and select the tab.
    var onOpenTab: ((UUID) -> Void)?
    /// Sidebar order for ⌘⇧A (it depends on the grouping). Tab order when nil.
    var sidebarOrder: (() -> [UUID])?

    private let tabs: TabsModel
    private let sessions: SessionStore
    /// The debug binary has no bundle id; UNUserNotificationCenter crashes without one (as in Store).
    private let canNotify = Bundle.main.bundleIdentifier != nil
    /// Recent decisions, for the debug socket's `attention` command.
    private(set) var debugLog: [String] = []
    private func note(_ line: String) {
        debugLog.append("\(Fmt.time(Date())) \(line)")
        if debugLog.count > 30 { debugLog.removeFirst(debugLog.count - 30) }
    }
    var badgeForDebug: String? { badge }
    private var lastPosted: [UUID: Date] = [:]
    /// Events folded into each tab's current notification (1 = just the alert).
    private var eventCount: [UUID: Int] = [:]
    private var badge: String?
    private var badgePending = false
    private var lastBadgeWrite = Date.distantPast
    private var snapshotSink: AnyCancellable?
    private var windowObservers: [NSObjectProtocol] = []
    /// The terminal window (`watch(window:)`).
    private weak var window: NSWindow?

    /// Akari's own notices in the window, for what macOS would otherwise lay a banner over the app for.
    private lazy var notices = SessionNotices(open: { [weak self] in self?.onOpenTab?($0) }, inSight: { [weak self] in self?.isOnScreen($0) ?? false })

    nonisolated static let userInfoKey = "mochiTabId"
    /// Set on a notification the window already shows as its own: macOS keeps it in its list and plays the sound, but
    /// shows no banner.
    nonisolated static let shownKey = "mochiShownInWindow"
    static func identifier(for tab: UUID) -> String { "mochi.tab.\(tab.uuidString)" }

    init(tabs: TabsModel, sessions: SessionStore) {
        self.tabs = tabs
        self.sessions = sessions
        super.init()
        let previous = sessions.onAttention
        sessions.onAttention = { [weak self] s in
            previous?(s)
            self?.sessionWantsUser(s)
        }
        let previousFocus = tabs.onFocus
        tabs.onFocus = { [weak self] id in
            previousFocus?(id)
            // Seen: clear it, and let the next event for this session alert afresh.
            self?.removeDelivered(id)
            self?.notices.seen(id)
            self?.lastPosted[id] = nil
            self?.eventCount[id] = nil
            self?.owed[id] = nil
        }
        snapshotSink = sessions.$snapshot.sink { [weak self] _ in self?.scheduleBadge() }
        if canNotify {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            // Akari asks only when the person presses the button (NoticePermission).
            if !AppCopy.opensBehind, !Look.akari { center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in } }
        }
        scheduleBadge()
    }

    /// Follow the terminal window's key state: a tab only counts as seen while its window is key.
    func watch(window: NSWindow) {
        for o in windowObservers { NotificationCenter.default.removeObserver(o) }
        let nc = NotificationCenter.default
        windowObservers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
            nc.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated { self?.tabs.windowIsKey = window?.isKeyWindow ?? false }
            }
        }
        tabs.windowIsKey = window.isKeyWindow
        self.window = window
    }

    // MARK: ⌘⇧A

    /// The next tab waiting for you after `current`, in sidebar order (`order`, else `sidebarOrder`,
    /// else tab order), wrapping around.
    func nextWaitingTab(after current: UUID?, order: [UUID]? = nil) -> UUID? {
        let ids = order ?? sidebarOrder?() ?? tabs.tabs.map(\.id)
        let waiting = Set(tabs.tabs.filter { $0.state == .waiting }.map(\.id))
        return AttentionPolicy.nextWaiting(after: current, order: ids, waiting: waiting)
    }

    // MARK: Notifications

    /// The tab shows in a pane (split or not) of the terminal window, and the user can see it: Mochi is the
    /// active app and the window is neither minimized nor fully covered. Asked only when an event arrives.
    private func isOnScreen(_ id: UUID) -> Bool {
        guard let window, window.isVisible, !window.isMiniaturized,
              window.isKeyWindow || (NSApp.isActive && window.occlusionState.contains(.visible)) else { return false }
        return tabs.visibleTabIDs?().contains(id) ?? false
    }

    /// Akari: the person is in the app and its window is in sight, so the notice goes into the window.
    private var showsInWindow: Bool {
        guard Look.akari, let window, window.isVisible, !window.isMiniaturized else { return false }
        return window.isKeyWindow || (NSApp.isActive && window.occlusionState.contains(.visible))
    }

    private func sessionWantsUser(_ s: LiveSession) {
        guard let tab = tabs.tab(s.id) else { return }
        // TabsModel records why just before telling SessionStore; an older record is stale.
        let event = tab.lastAttention.flatMap { Date().timeIntervalSince($0.at) < 3 ? $0 : nil }
        let reason: AttentionPolicy.Reason
        switch event?.reason {
        case .needsInput: reason = .needsInput
        case .notification: reason = .notification
        // Without a word from the terminal the session itself says it: stopped on a question isn't done, and "Claude needs you"
        // and "Claude is done" are two switches in Settings.
        case .finished, nil: reason = s.blockedMidTurn ? .needsInput : .finished
        }
        guard MochiSettings.notifies(reason) else { return }   // Settings › Notifications
        let isClaude = s.isClaude || tab.isClaude
        let now = Date()
        let onScreen = isOnScreen(s.id)
        let decision = AttentionPolicy.decide(tab: s.id, focusedTab: tabs.focusedTabID, onScreen: onScreen, lastPosted: lastPosted[s.id],
                                              now: now, isClaude: isClaude, reason: reason, hasText: event?.text != nil)
        let c = AttentionPolicy.content(sessionName: s.name, project: s.projectName,
                                        account: isClaude ? s.account.displayName : nil, isClaude: isClaude,
                                        reason: reason, text: event?.text)
        let inWindow = decision != .skip && showsInWindow
        if inWindow { notices.show(s, reason: reason, text: c.what, again: decision == .collapse) }
        switch decision {
        case .skip:
            note("skip \(s.name) reason=\(reason) focused=\(tabs.focusedTabID == s.id) onScreen=\(onScreen)")
        case .collapse:
            let n = (eventCount[s.id] ?? 1) + 1
            eventCount[s.id] = n
            note("collapse \(s.name) reason=\(reason) count=\(n)")
            if Look.akari { say(s, isClaude, reason, event?.text, count: n, inWindow: inWindow) }
            else { post(tab: s.id, title: c.title, body: c.body, subtitle: AttentionPolicy.collapsedSubtitle(count: n), quiet: true, inWindow: inWindow) }
        case .post:
            note("post \(s.name) reason=\(reason)")
            lastPosted[s.id] = now
            eventCount[s.id] = 1
            if Look.akari { say(s, isClaude, reason, event?.text, count: 1, inWindow: inWindow) }
            else { post(tab: s.id, title: c.title, body: c.body, subtitle: nil, quiet: false, inWindow: inWindow) }
        }
    }

    // MARK: The new look's words

    /// Decided on, waiting for its words: what a session wants is read from its transcript a moment after the event.
    private struct Owed { let name, project: String; let isClaude: Bool; let reason: AttentionPolicy.Reason; let text: String?; let count: Int; let quiet, inWindow: Bool }
    private var owed: [UUID: Owed] = [:]
    private var owedWatch: NSObjectProtocol?
    /// How long a notification waits for them, at most.
    private static let wordsWait: TimeInterval = 1.2

    private func say(_ s: LiveSession, _ isClaude: Bool, _ reason: AttentionPolicy.Reason, _ text: String?, count: Int, inWindow: Bool) {
        let first = owed[s.id] == nil
        // One that is still waiting to be said takes the newer event's words, and stays as loud as it was.
        owed[s.id] = Owed(name: s.name, project: s.projectName, isClaude: isClaude, reason: reason, text: text, count: count, quiet: count > 1 && owed[s.id]?.quiet ?? true, inWindow: inWindow)
        if owedWatch == nil {
            owedWatch = NotificationCenter.default.addObserver(forName: DataSpine.didChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { guard let self else { return }; for id in self.owed.keys { self.settle(id, last: false) } }
            }
        }
        settle(s.id, last: false)
        if first, owed[s.id] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.wordsWait) { [weak self] in MainActor.assumeIsolated { self?.settle(s.id, last: true) } }
        }
    }

    private func settle(_ id: UUID, last: Bool) {
        guard let o = owed[id] else { return }
        let w = AttentionPolicy.words(DataSpine.shared?.face(id), name: o.name, project: o.project, isClaude: o.isClaude, reason: o.reason, text: o.text)
        guard w.sure || last else { return }
        owed[id] = nil
        if owed.isEmpty, let watch = owedWatch { NotificationCenter.default.removeObserver(watch); owedWatch = nil }
        // Closed or opened in the meantime: nothing to say.
        guard tabs.tab(id) != nil, !isOnScreen(id) else { return }
        let subtitle = [w.subtitle, AttentionPolicy.collapsedSubtitle(count: o.count) ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
        post(tab: id, title: w.title, body: w.body, subtitle: subtitle, quiet: o.quiet, inWindow: o.inWindow)
    }

    /// One notification per session: the same identifier replaces the older one in Notification Center and
    /// the thread groups them. `quiet` (a collapsed repeat) updates it in place without sound or banner.
    private func post(tab: UUID, title: String, body: String, subtitle: String?, quiet: Bool, inWindow: Bool) {
        guard canNotify else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        if let subtitle { c.subtitle = subtitle }
        c.sound = quiet || !MochiSettings.notifySound ? nil : .default
        c.interruptionLevel = quiet ? .passive : .active
        c.threadIdentifier = tab.uuidString
        c.userInfo = [Self.userInfoKey: tab.uuidString, Self.shownKey: inWindow]
        // One per tab: a newer one replaces the older in Notification Center.
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.identifier(for: tab), content: c, trigger: nil)) { error in
            guard let error else { return }
            let text = error.localizedDescription
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.note("post failed: \(text)") } }
        }
    }

    /// G2/G3 (PRWatch, GitPRPage.swift): a pull request's checks finished or a review arrived. One per pull
    /// request (`key`), replaced in place; a click opens the session it was shipped from, when there is one.
    func postGit(tab: UUID?, title: String, body: String, key: String) {
        note("git \(key): \(body)")
        let inWindow = showsInWindow
        if inWindow {
            var t = Toast(title, body, lead: .icon("pull-request"))
            t.key = "git." + key
            if let tab, let s = sessions.snapshot.session(tab) {
                t.lead = .project(s.projectKey)
                let open: () -> Void = { [weak self] in self?.onOpenTab?(tab) }
                t.action = ("Open", open); t.open = open
            }
            t.seconds = 6
            Toasts.show(t, in: window)
        }
        guard canNotify else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = MochiSettings.notifySound ? .default : nil
        c.threadIdentifier = "mochi.git.\(key)"
        c.userInfo = [Self.shownKey: inWindow]
        if let tab { c.userInfo[Self.userInfoKey] = tab.uuidString }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "mochi.git.\(key)", content: c, trigger: nil))
    }

    private func removeDelivered(_ tab: UUID) {
        guard canNotify else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.identifier(for: tab)])
    }

    // While Mochi is frontmost the session's tab still may not be the one shown: show a banner, unless
    // it's a collapsed repeat (list only). Nothing is ever posted for a tab that's on screen.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let quiet = notification.request.content.interruptionLevel == .passive
        if notification.request.content.userInfo[AttentionCenter.shownKey] as? Bool == true { completionHandler(quiet ? [.list] : [.list, .sound]); return }
        completionHandler(quiet ? [.list] : [.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let raw = response.notification.request.content.userInfo[Self.userInfoKey] as? String
        let isDefault = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        completionHandler()
        guard isDefault, let raw, let id = UUID(uuidString: raw) else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.tabs.tab(id) != nil else { return }
                self.onOpenTab?(id)
            }
        }
    }

    // MARK: Dock badge

    /// The one count moved (DataSpine.wantsYou), or the setting did.
    func badgeMoved() { scheduleBadge() }

    /// Snapshots already arrive at most four times a second; this keeps the badge to that too and
    /// reads the count once the snapshot has landed (@Published delivers before it sets).
    private func scheduleBadge() {
        guard !badgePending else { return }
        badgePending = true
        let wait = max(0, AttentionPolicy.badgeInterval - Date().timeIntervalSince(lastBadgeWrite))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated { self?.flushBadge() }
        }
    }

    private func flushBadge() {
        badgePending = false
        lastBadgeWrite = Date()
        let label = MochiSettings.dockBadge ? AttentionPolicy.badgeLabel(count: Look.akari ? DataSpine.shared?.wantsYou ?? 0 : tabs.tabs.filter { $0.state == .waiting }.count) : nil
        if label != badge {
            badge = label
            NSApp?.dockTile.badgeLabel = label
        }
        // Closed tabs leave no notifications behind.
        let open = Set(tabs.tabs.map(\.id))
        for id in lastPosted.keys where !open.contains(id) {
            lastPosted[id] = nil
            eventCount[id] = nil
            removeDelivered(id)
        }
    }
}

// MARK: - Akari's notices about sessions

/// What a session wants, as a toast in the window: "Harbor needs you" with the exact command, or that it is done. It
/// follows the session while it shows (the command is known a moment after the question), and leaves as soon as the
/// matter is settled anywhere: opened, answered, gone on by itself, closed.
@MainActor final class SessionNotices {
    private struct Shown { var hadSaid = false; let wants: Bool; let since = Date() }
    private var shown: [UUID: Shown] = [:]
    private let open: (UUID) -> Void
    private var watch: NSObjectProtocol?
    /// How long the data may take to say the same as the event did.
    private static let grace: TimeInterval = 4
    static let wantsFor: TimeInterval = 20

    private let inSight: (UUID) -> Bool
    init(open: @escaping (UUID) -> Void, inSight: @escaping (UUID) -> Bool) { self.open = open; self.inSight = inSight }
    static func key(_ id: UUID) -> String { "session." + id.uuidString }

    /// `text`: what the event said, until the session's own line is known. `again`: right after another one.
    func show(_ s: LiveSession, reason: AttentionPolicy.Reason, text: String, again: Bool) {
        let face = DataSpine.shared?.face(s.id)
        let wants = face?.wantsYou == true || (reason == .needsInput && s.isClaude)
        // A second word about something that is done isn't worth another notice; a question always is.
        guard !again || wants || shown[s.id] != nil else { return }
        let path = s.projectKey, project = SessionStore.projectName(path), claude = s.isClaude && face?.isShell != true
        var t = claude ? Self.toast(face, id: s.id, name: face?.title ?? s.name, project: project, path: path, wants: wants, text: text, command: wants ? DataSpine.shared?.askedCommand(s.id) : nil)
                       : Toast(s.name, text, lead: .icon("terminal"))
        let id = s.id
        t.key = Self.key(id)
        let go: () -> Void = { [weak self] in self?.open(id) }
        t.action = ("Open", go)
        t.open = go
        t.ended = { [weak self] how in if how != .replaced { self?.shown[id] = nil; self?.rest() } }
        shown[id] = Shown(hadSaid: face.map { $0.wantsYou == wants && (wants || $0.state == .done) } ?? false, wants: wants)
        Toasts.show(t)
        if watch == nil {
            watch = NotificationCenter.default.addObserver(forName: DataSpine.didChange, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.follow() } }
        }
    }

    /// The words, from how the session stands.
    static func toast(_ face: SessionFace?, id: UUID, name: String, project: String, path: String, wants: Bool, text: String, command: String?) -> Toast {
        let said = face.flatMap { wants ? ($0.wantsYou ? $0 : nil) : ($0.state == .done || $0.state == .seen ? $0 : nil) }
        var t: Toast
        if wants {
            let state = said?.state == .stopped ? LanternState.stopped : .needs
            t = Toast("\(project) needs you", said?.line ?? text, lead: .project(path, state))
            t.command = command
            t.seconds = wantsFor
            t.urgent = true
            t.spoken = "\(project) needs you. \(name). " + (command.map { "Asks to run \($0)" } ?? said?.line ?? text)
        } else {
            t = Toast(name, "\(project): \(said?.line ?? "Finished")", lead: .project(path, .done))
            t.seconds = 6
            t.spoken = "\(name) is done. \(said?.line ?? "")"
        }
        return t
    }

    /// A session was opened: its notice goes, and that of any other one now in a pane beside it.
    func seen(_ id: UUID) {
        Toasts.settle(Self.key(id))
        if !shown.isEmpty { DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.follow() } } }
    }

    private func follow() {
        for id in shown.keys where inSight(id) { Toasts.settle(Self.key(id)) }
        guard let spine = DataSpine.shared else { return }
        for (id, was) in shown {
            let f = spine.face(id), key = Self.key(id)
            guard let f else { Toasts.settle(key); continue }
            guard !f.isShell else { continue }
            let same = was.wants ? f.wantsYou : f.state == .done
            if same {
                shown[id]?.hadSaid = true
                let command = was.wants ? spine.askedCommand(id) : nil
                Toasts.change(key) { t in
                    if was.wants { t.command = command; t.detail = f.line }
                    else if let i = t.detail.range(of: ": ") { t.detail = t.detail[..<i.upperBound] + f.line }
                }
            } else if was.hadSaid || Date().timeIntervalSince(was.since) > Self.grace { Toasts.settle(key) }
        }
    }
    private func rest() {
        guard shown.isEmpty, let w = watch else { return }
        NotificationCenter.default.removeObserver(w)
        watch = nil
    }
}

// MARK: - LimitBanner

/// Card 02: a banner over the terminal when the selected session's account is near its 5-hour limit.
/// "New session on <account> · N%" only starts a new session in the same folder on that account;
/// moving work between accounts is always the user's own action (spec 2, 8.3). "Dismiss" hides it for
/// that account until its window resets.
///
/// Built from components: the banner is an MCard (12 pt, raised fill, hairline), with MAvatar(20), the
/// title and time left, MProgressBar(.usage), and MButton primary + ghost. One row when it fits (64 pt);
/// in a narrow pane the buttons drop to a second row (96 pt).
///
/// Pure view: the integrator calls `update` when the selected tab or usage changes, and puts the view
/// in a vertical NSStackView above the terminal (the stack drops it while `isHidden`), with the card
/// margins of its column.
@MainActor
final class LimitBanner: MCard {
    static var showAtPercent: Double { AttentionPolicy.limitShowPercent }

    var onNewSession: ((Account) -> Void)?
    var onDismiss: (() -> Void)?
    /// The account the banner is about, while it's showing.
    private(set) var account: Account?
    private var alternative: Account?
    private var resetsAt: Date?
    private var avatar: MAvatar?
    /// account id → hidden until (that account's window reset). Lives as long as the app.
    static var dismissedUntil: [String: Date] = [:]

    /// V11 #17: the last 5-hour limit seen per account (UserDefaults: id → [percent, reset time]). Until an
    /// account's usage arrives after launch, the banner goes by it, so a banner that was up at quit is in the
    /// first frame instead of popping in and shrinking the terminal. A limit past its reset is dropped as usual.
    private static let lastKey = "limitBannerLast"
    /// Off for the component preview, whose made-up accounts must not land in the saved list.
    var usesLastLimit = true
    private static var last: [String: [Double]] = UserDefaults.standard.dictionary(forKey: lastKey) as? [String: [Double]] ?? [:]

    private static func remember(_ limit: Limit, for account: String) {
        guard let reset = limit.resetsAt else { return }
        let entry = [limit.percent.rounded(), reset.timeIntervalSince1970.rounded()]
        guard last[account] != entry else { return }
        last[account] = entry
        UserDefaults.standard.set(last, forKey: lastKey)
    }

    private static func lastLimit(for account: String) -> Limit? {
        guard let e = last[account], e.count == 2 else { return nil }
        return Limit(id: "session", label: "5-hour", percent: e[0], resetsAt: Date(timeIntervalSince1970: e[1]))
    }

    /// Title ("nora is at 92%") and time left, drawn in draw(_:) on the text row.
    private var titleText = "" { didSet { needsDisplay = true } }
    private var timeText: String? { didSet { needsDisplay = true } }
    /// The time left takes the bar's severity colour, so a red bar never sits beside amber text (review r2 P3-24).
    private var timeColor = DT.textSecondary { didSet { needsDisplay = true } }
    private var titleFont: NSFont { DT.font(.body, .medium) }
    private var timeFont: NSFont { DT.font(.footnote, .medium) }
    private var titleRect = NSRect.zero
    private var timeRect = NSRect.zero
    private let bar = MProgressBar(0, tone: .usage)
    private lazy var newButton = MButton("New session", style: .primary) { [weak self] in self?.newSession() }
    private lazy var dismissButton = MButton("Dismiss", style: .ghost) { [weak self] in self?.dismiss() }
    private var twoRows = false

    init() {
        super.init(fill: DT.raised, border: DT.line)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        for v: NSView in [bar, dismissButton, newButton] { addSubview(v) }
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var padX: CGFloat { DT.Space.s16 }
    private var padY: CGFloat { DT.Space.s12 }

    override var intrinsicContentSize: NSSize {
        let one = padY * 2 + DT.Size.control + DT.Space.s8 + DT.Size.progress
        let two = padY * 2 + DT.Size.avatar + DT.Space.s8 + DT.Size.progress + DT.Space.s12 + DT.Size.control
        return NSSize(width: NSView.noIntrinsicMetric, height: twoRows ? two : one)
    }

    /// Width of the text part (avatar, title, time) at its natural size.
    private var textWidth: CGFloat {
        DT.Size.avatar + DT.Space.s8 + MDraw.size(titleText, titleFont).width
            + (timeText.map { DT.Space.s8 + MDraw.size($0, timeFont).width } ?? 0)
    }

    private var buttonsWidth: CGFloat {
        (newButton.isHidden ? 0 : newButtonWidth(newTitle.long) + DT.Space.s8) + dismissButton.intrinsicContentSize.width
    }

    private func updateRows() {
        let need = padX * 2 + textWidth + DT.Space.s16 + buttonsWidth
        let two = bounds.width > 0 && bounds.width < need
        if two != twoRows { twoRows = two; invalidateIntrinsicContentSize() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateRows()
    }

    override func layout() {
        super.layout()
        updateRows()
        let w = bounds.width
        let rowH = twoRows ? DT.Size.avatar : DT.Size.control
        let rowMid = padY + rowH / 2
        let a = DT.Size.avatar
        avatar?.frame = NSRect(x: padX, y: (rowMid - a / 2).rounded(), width: a, height: a)

        // Buttons: primary rightmost, ghost to its left, 8 apart. The ghost button bleeds past the content
        // edge by its own padding, so its text (not its invisible frame) lines up with the avatar and bar.
        let ch = DT.Size.control
        let by = twoRows ? padY + rowH + DT.Space.s8 + DT.Size.progress + DT.Space.s12 : padY
        let dw = dismissButton.intrinsicContentSize.width
        let leftEdge = padX - DT.Space.s12
        var right = w - padX
        if !newButton.isHidden {
            // Never wider than what the ghost button leaves; a long title gives way to its short form
            // instead of truncating.
            let room = right - (leftEdge + dw + DT.Space.s8)
            let long = newTitle.long, short = newTitle.short
            let wanted = newButtonWidth(long)
            let title = wanted <= room ? long : short
            if newButton.title != title { newButton.title = title }
            let nw = min(newButton.intrinsicContentSize.width, room)
            newButton.frame = NSRect(x: right - nw, y: by, width: nw, height: ch)
            right -= nw + DT.Space.s8
        }
        dismissButton.frame = NSRect(x: max(leftEdge, right - dw), y: by, width: dw, height: ch)

        let textRight = twoRows ? w - padX : dismissButton.frame.minX - DT.Space.s16
        var x = padX + a + DT.Space.s8
        let timeW = timeText.map { MDraw.size($0, timeFont).width } ?? 0
        let titleW = max(0, min(MDraw.size(titleText, titleFont).width, textRight - x - (timeW > 0 ? timeW + DT.Space.s8 : 0)))
        titleRect = NSRect(x: x, y: padY, width: titleW, height: rowH)
        x += titleW + DT.Space.s8
        timeRect = NSRect(x: x, y: padY, width: max(0, min(timeW, textRight - x)), height: rowH)
        needsDisplay = true

        bar.frame = NSRect(x: padX, y: padY + rowH + DT.Space.s8, width: w - padX * 2, height: DT.Size.progress)
    }

    /// `account`/`usage`: the selected session's account (nil for a plain shell or no selection).
    /// `alternatives`: the other accounts and their usage, for the suggestion.
    func update(account: Account?, usage: Usage?, alternatives: [(account: Account, usage: Usage?)], now: Date = Date()) {
        var usage = usage
        if let account, usesLastLimit {
            if let s = usage?.session { Self.remember(s, for: account.id) }
            else if usage == nil, let cached = Self.lastLimit(for: account.id) { usage = Usage(session: cached, fetchedAt: .distantPast) }
        }
        let limit = usage?.droppingExpired(now: now).session
        guard let account,
              AttentionPolicy.limitShouldShow(percent: limit?.percent, dismissedUntil: Self.dismissedUntil[account.id], now: now),
              let limit else {
            self.account = nil
            isHidden = true
            return
        }
        self.account = account
        resetsAt = limit.resetsAt
        if avatar == nil || self.avatarAccountId != account.id {
            avatar?.removeFromSuperview()
            let v = MAvatar(account, size: DT.Size.avatar)
            addSubview(v)
            avatar = v
            avatarAccountId = account.id
        }
        titleText = "\(account.displayName) \(usage?.isOld(now: now) == true ? "was" : "is") at \(Int(limit.percent.rounded()))%"
        let left = AttentionPolicy.timeLeft(until: limit.resetsAt, now: now)
        timeText = left
        bar.value = min(1, max(0, limit.percent / 100))
        timeColor = MProgressBar.severityColor(bar.value)

        let others = alternatives.filter { $0.account.id != account.id }
        let pick = AttentionPolicy.bestAlternative(current: limit.percent,
                                                   others: others.map { $0.usage?.droppingExpired(now: now).session?.percent })
        if let pick {
            let alt = others[pick]
            alternative = alt.account
            let pct = alt.usage?.droppingExpired(now: now).session?.percent
            let suffix = pct.map { " · \(Int($0.rounded()))%" } ?? ""
            newTitle = ("New session on \(alt.account.displayName)" + suffix, "New on \(alt.account.displayName)" + suffix)
            newButton.title = newTitle.long
            newButton.isHidden = false
        } else {
            alternative = nil
            newButton.isHidden = true
        }
        setAccessibilityLabel(titleText + (left.map { ", \($0)" } ?? ""))
        if isHidden {
            isHidden = false
            MMotion.appear(self)   // a state change: it fades in where the layout puts it
        }
        updateRows()
        needsLayout = true
    }

    private var avatarAccountId: String?

    /// The suggestion button's title in full and short ("New on claude · 11%") for narrow banners.
    private var newTitle: (long: String, short: String) = ("", "")

    /// MButton's intrinsic width for a title: 12 pt padding either side around the body-medium text.
    private func newButtonWidth(_ title: String) -> CGFloat {
        ceil(DT.Space.s12 * 2 + MDraw.size(title, DT.font(.body, .medium)).width)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        MDraw.text(titleText, in: titleRect, font: titleFont, color: DT.text)
        if let timeText { MDraw.text(timeText, in: timeRect, font: timeFont, color: timeColor) }
    }

    /// Convenience: the same, with usage and the other accounts taken from Store.
    func update(account: Account?, store: Store, now: Date = Date()) {
        update(account: account, usage: account.flatMap { store.usage[$0.id] },
               alternatives: store.accounts.filter { AccountLogin.problem(for: $0) == nil }.map { ($0, store.usage[$0.id]) }, now: now)
    }

    private func newSession() {
        guard let alternative else { return }
        onNewSession?(alternative)
    }

    private func dismiss() {
        if let account {
            Self.dismissedUntil[account.id] = resetsAt ?? Date().addingTimeInterval(AttentionPolicy.limitDismissFallback)
        }
        account = nil
        isHidden = true
        onDismiss?()
    }
}

// MARK: - Preview

/// `--component-png attention <path> [--light]`: the limit banner over a terminal (card 02) and a
/// notification, waiting row and dock badge built from the real texts (card 03), 720×300. All
/// components: MCard, MAvatar, MProgressBar, MButton, MRow, MLogo, MCounter.
@MainActor
enum AttentionPreview {
    static func render(to path: String, dark: Bool) {
        let size = NSSize(width: 720, height: 300)
        let root = PreviewCanvas(frame: NSRect(origin: .zero, size: size))

        let nora = Account(index: 1, name: "nora", dir: URL(fileURLWithPath: "/tmp/mochi-preview/nora"), isPrimary: true)
        let claude = Account(index: 2, name: "claude", dir: URL(fileURLWithPath: "/tmp/mochi-preview/claude"), isPrimary: false)
        let now = Date()
        func usage(_ p: Double, _ minutes: Double) -> Usage {
            Usage(session: Limit(id: "session", label: "5-hour", percent: p, resetsAt: now.addingTimeInterval(minutes * 60 + 30)),
                  fetchedAt: now)
        }

        // Card 02: the banner over a terminal.
        let termCard = TerminalStandIn(lines: [
            ("● Bash(npm test -- wheels)", DT.font(.mono, .semibold), DT.text),
            ("  ⎿  12 passed", DT.font(.mono), DT.muted),
            ("✻ Writing the summary…", DT.font(.mono), DT.working),
        ])
        let banner = LimitBanner()
        banner.usesLastLimit = false
        banner.update(account: nora, usage: usage(92, 38), alternatives: [(nora, usage(92, 38)), (claude, usage(11, 250))], now: now)
        termCard.banner = banner

        // Card 03: a grouped notification, the waiting row, the dock badge.
        let side = MCard(fill: DT.sidebar, border: DT.line)
        let note = AttentionPolicy.content(sessionName: "Garden opening video", project: "workshops", account: "claude",
                                           isClaude: true, reason: .finished, text: nil)
        let noteCard = NotificationStandIn(title: note.title, subtitle: AttentionPolicy.collapsedSubtitle(count: 2), body: note.body)
        let wait = MRow("Garden opening video", detail: "2m", leading: .status(.waiting)) {}
        wait.isSelected = true
        wait.accessories = [MAvatar(claude, size: DT.Size.avatarSmall)]
        let dock = MLogo(size: DT.Space.s32 + DT.Space.s16)
        let badge = MCounter(1, tone: .danger)
        for v: NSView in [noteCard, wait, dock, badge] { side.addSubview(v) }

        root.addSubview(termCard)
        root.addSubview(side)
        root.onLayout = { b in
            let m = DT.Space.s24, gap = DT.Space.s24
            let cw = ((b.width - m * 2 - gap) / 2).rounded(.down)
            termCard.frame = NSRect(x: m, y: m, width: cw, height: b.height - m * 2)
            side.frame = NSRect(x: m + cw + gap, y: m, width: cw, height: b.height - m * 2)
            // The notification and the row share one inset (12), so their edges line up.
            let p = DT.Space.s12, iw = cw - p * 2
            noteCard.frame = NSRect(x: p, y: p, width: iw, height: noteCard.intrinsicContentSize.height)
            wait.frame = NSRect(x: p, y: noteCard.frame.maxY + DT.Space.s16, width: iw, height: DT.Size.row)
            let d = DT.Space.s32 + DT.Space.s16
            dock.frame = NSRect(x: (cw - d) / 2, y: side.frame.height - p - d, width: d, height: d)
            let bs = badge.intrinsicContentSize
            badge.frame = NSRect(x: dock.frame.maxX - bs.width / 2 - DT.Space.s4, y: dock.frame.minY - bs.height / 2 + DT.Space.s4, width: bs.width, height: bs.height)
        }
        PreviewKit.render(root, size: size, dark: dark, to: path)
    }
}

/// The preview's background: bg-100 with a layout callback.
private final class PreviewCanvas: NSView {
    var onLayout: ((NSRect) -> Void)?
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); onLayout?(bounds) }
    override func draw(_ dirtyRect: NSRect) { DT.bg.setFill(); bounds.fill() }
}

/// A terminal card (MCard on the terminal background) with the banner on top, inset 12, and a few lines.
private final class TerminalStandIn: MCard {
    var banner: LimitBanner? { didSet { oldValue?.removeFromSuperview(); if let banner { addSubview(banner) } } }
    private let lines: [(String, NSFont, NSColor)]
    init(lines: [(String, NSFont, NSColor)]) {
        self.lines = lines
        super.init(fill: DT.termBg, border: DT.line)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        guard let banner else { return }
        let m = DT.Space.s12
        banner.frame = NSRect(x: m, y: m, width: bounds.width - m * 2, height: DT.Size.row)
        banner.layoutSubtreeIfNeeded()
        banner.frame.size.height = banner.intrinsicContentSize.height
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        var y = (banner.map { $0.frame.maxY } ?? 0) + DT.Space.s16
        for (text, font, color) in lines {
            MDraw.text(text, in: NSRect(x: DT.Space.s16, y: y, width: bounds.width - DT.Space.s32, height: DT.Space.s24), font: font, color: color)
            y += DT.Space.s24
        }
    }
}

/// A macOS notification as the preview shows it: an MCard with the app's MLogo, title, the collapsed
/// count and the body.
private final class NotificationStandIn: MCard {
    private let title: String, subtitle: String?, body: String
    private let logo = MLogo(size: DT.Size.avatarLarge)
    init(title: String, subtitle: String?, body: String) {
        self.title = title
        self.subtitle = subtitle
        self.body = body
        super.init(fill: DT.panel, border: DT.line)
        addSubview(logo)
    }
    required init?(coder: NSCoder) { fatalError() }
    private var lineH: CGFloat { DT.Space.s16 + DT.Space.s4 }
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: DT.Space.s12 * 2 + lineH * (subtitle == nil ? 2 : 3))
    }
    override func layout() {
        super.layout()
        let s = DT.Size.avatarLarge
        logo.frame = NSRect(x: DT.Space.s12, y: DT.Space.s12, width: s, height: s)
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let x = DT.Space.s12 + DT.Size.avatarLarge + DT.Space.s12
        let w = bounds.width - x - DT.Space.s12
        var y = DT.Space.s12
        MDraw.text(title, in: NSRect(x: x, y: y, width: w, height: lineH), font: DT.font(.body, .semibold), color: DT.text)
        y += lineH
        if let subtitle {
            MDraw.text(subtitle, in: NSRect(x: x, y: y, width: w, height: lineH), font: DT.font(.body), color: DT.textSecondary)
            y += lineH
        }
        MDraw.text(body, in: NSRect(x: x, y: y, width: w, height: lineH), font: DT.font(.body), color: DT.muted)
    }
}
