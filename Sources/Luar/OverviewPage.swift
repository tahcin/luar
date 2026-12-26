import AppKit

/// How the session stands, at a glance (docs/redesign/prototype/app.js, `VIEW.overview`): the verdict as the title,
/// Claude's last words, the facts as rows, the subagents, and what happened, newest first. In a wide panel the facts and the
/// subagents have a column of their own at the right.
@MainActor final class OverviewPage: SidePanelPage, PanelPosable {
    let pageId = "details", title = "Overview", symbolName = "home"
    var view: NSView { column }
    private let column = PanelColumn()
    private let verdict = MWords("", font: DT.verdict(), line: 34, balanced: true), prose = PanelProse()
    private lazy var rest = MLink("Read on", font: DT.font(.body)) { [weak self] in self?.prose.isWhole = true; self?.fill() }
    private let props = PanelStack(), helpers = HelperCord(), steps = PanelStack(), closing = MWords("", font: DT.font(.footnote), color: DT.ink3)
    private let helpersTitle = MSectionHeader("Subagents"), stepsTitle = MSectionHeader("What happened")
    private let moreHelpers = MWords("", font: DT.font(.footnote), color: DT.ink3)
    private lazy var account: MPropertyRow = {
        let r = MPropertyRow("Account") { [weak self] in self?.otherAccount() }
        r.opensMenu = true
        return r
    }()
    private let room = MPropertyRow("Context")
    private lazy var pull = MPropertyRow("Pull request") { [weak self] in self.flatMap { PanelUI.sidePanel(for: $0.column) }?.select("pr") }

    private var context = SidePanelContext(isClaude: false), visible = false, asked: UUID?
    private let meter = ResourceMeter()
    private var stepViews: [String: StepView] = [:]
    /// Opened or shut by hand, per step.
    private var chosen: [String: Bool] = [:]
    private var observers: [NSObjectProtocol] = []

    init() {
        meter.onChange = { [weak self] _ in self?.fillClosing(); self?.column.again() }
        verdict.setAccessibilityRole(.staticText)
        room.toolTip = "How much Claude can still keep in mind before it sums up what came before"
    }

    func setVisible(_ v: Bool) {
        guard v != visible else { return }
        visible = v
        meter.setVisible(v)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if v {
            observers = [DataSpine.didChange, PanelReader.didChange, SessionTurns.didChange].map { n in
                NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.fill() } }
            }
        }
        ask()
        fill()
    }

    func setContext(_ c: SidePanelContext) {
        let new = c.tabId != context.tabId
        context = c
        meter.setShellPid(c.session?.shellPid ?? 0)
        ask()
        if new { chosen = [:]; prose.letGo(); prose.isWhole = false; column.toTop() }
        fill()
    }

    /// The steps are worked out only for the session on screen.
    private func ask() {
        let want = visible && context.isClaude ? context.tabId : nil
        guard want != asked else { return }
        if let asked { PanelData.feeds?.doneWithSteps(asked) }
        asked = want
        if let want { PanelData.feeds?.askSteps(want) }
    }

    private func otherAccount() {
        guard let id = context.tabId else { return }
        PaneKeeper.accountMenu(id, from: account, trailing: false)
    }

    // MARK: Filling

    private func fill() {
        guard visible else { return }
        let s = context.session, face = PanelData.face(context.tabId), ended = s.map { $0.claudeSessionId != nil && !$0.isClaude } ?? false
        // Claude has no session of its own yet while it asks whether to trust the folder; the lantern knows better
        let isShell = !context.isClaude && !ended && face?.isShell ?? true
        let reading = context.tabId.flatMap { PanelData.feeds?.reading($0) }
        var says = isShell ? "A plain shell" : ended ? "Claude has ended here" : face?.line ?? "Starting Claude"
        // The start of a long answer, cut for a list, would stand over the same words in full.
        if !isShell, !ended, let said = reading?.said { says = FeedParser.title(for: says, said: said) ?? face?.word ?? says }
        if verdict.text != says { if !verdict.text.isEmpty { MMotion.crossfade(verdict) }; verdict.text = says }
        var blocks: [PanelColumn.Block] = [.text(verdict)]

        if !prose.isHeld { prose.markdown = ended ? "Its conversation is kept. You can go on with it on \(s?.account.displayName ?? "its account")." : isShell ? "" : FeedParser.rest(of: reading?.said ?? "", after: says) }
        if !prose.markdown.isEmpty {
            blocks.append(.text(prose, gap: DT.Space.s8))
            if prose.isCut { blocks.append(.text(rest, gap: DT.Space.s4)) }
        }

        if !isShell {
            fillProps(s)
            if !props.rows.isEmpty { blocks.append(.rows(props, gap: DT.Space.s16).aside) }
            let h = HelperCord.helpers(s)
            helpers.show(h.shown)
            if !h.shown.isEmpty {
                blocks += [.rows(helpersTitle, gap: DT.Space.s24).aside, .rows(helpers, gap: DT.Space.s4).aside]
                if h.more > 0 { moreHelpers.text = "\(h.more) more finished earlier"; blocks.append(.text(moreHelpers, gap: DT.Space.s4).aside) }
            }
            fillSteps(reading, s)
            if !steps.rows.isEmpty { blocks += [.rows(stepsTitle, gap: DT.Space.s24), .rows(steps, gap: DT.Space.s4)] }
        }
        fillClosing()
        if !closing.text.isEmpty { let b = PanelColumn.Block.text(closing, gap: DT.Space.s24); blocks.append(isShell ? b : b.aside) }
        column.set(blocks)
    }

    private func fillProps(_ s: LiveSession?) {
        var rows: [NSView] = []
        if let a = context.account {
            let forecast = PanelData.forecast(a), f = PaneKeeper.face(a, PanelData.usage(a)?.droppingExpired(), forecast)
            if let ring = account.lead as? AccountRing { ring.show(crest: f.crest, name: f.name, used: f.used ?? AccountRing.unknown, tight: f.tight, standing: f.standing, spoken: f.says) }
            else { let r = AccountRing(f.crest, name: f.name, used: f.used ?? AccountRing.unknown, tight: f.tight, standing: f.standing, spoken: f.says); r.setAccessibilityElement(false); account.lead = r }
            account.value = f.name
            var says = forecast.row()
            if case .lasts(let reset) = forecast { says = "Lasts until " + Forecast.clock(reset) }
            // Beside a list of accounts "18m early" is plain; alone on this page it isn't.
            if case .early = forecast, let row = says { says = "Runs out \(row)" }
            account.note = says ?? f.used.map { PlanShare.words(part: $0) }
            account.noteWants = forecast.wantsYou
            account.toolTip = f.says
            rows.append(account)
        }
        if let left = PanelReader.shared.contextLeft(s) {
            room.value = left > 0.5 ? "Plenty of room" : left > 0.35 ? "Room for a while" : "Claude will sum up soon"
            room.note = "\(Int((left * 100).rounded()))% left"
            rows.append(room)
        }
        if let cwd = s?.cwd, let pr = GitStatusCenter.shared.state(forCwd: cwd)?.pr {
            pull.value = "#\(pr.number)"
            pull.note = switch pr.state {
            case .merged: "Merged"
            case .closed: "Closed"
            case .draft: "Draft"
            case .open: pr.checks == .failing ? "A check failed" : pr.changesRequested ? "Changes asked for" : pr.checks == .pending ? "Checks are running" : pr.approved ? "Approved" : pr.checks == .passing ? "Checks passed" : "Open"
            }
            rows.append(pull)
        }
        if rows != props.rows { props.rows = rows }
    }

    private func fillSteps(_ r: FeedReading?, _ s: LiveSession?) {
        let list = StepView.Facts.of(r?.steps ?? [], in: s?.cwd ?? "")
        var next: [String: StepView] = [:]
        let views = list.enumerated().map { i, f -> StepView in
            let v = stepViews[f.id] ?? make(f)
            v.facts = f
            v.place(first: i == 0, last: i == list.count - 1)
            // Only an edit in progress opens by itself.
            let running = r?.steps.last { $0.id == f.id }?.state == .running
            v.open(!f.body.isEmpty && (chosen[f.id] ?? (i == 0 && running && f.added + f.removed > 0 && r?.said == nil)), animated: false)
            next[f.id] = v
            return v
        }
        if views != steps.rows {
            if Set(next.keys) != Set(stepViews.keys), !stepViews.isEmpty { MMotion.list(in: steps) { steps.rows = views; column.again() } } else { steps.rows = views }
        }
        stepViews = next
    }
    private func make(_ f: StepView.Facts) -> StepView {
        let v = StepView(f), id = f.id
        v.onToggle = { [weak self, weak v] on in
            guard let self, let v else { return }
            self.chosen[id] = on
            self.column.glide(inside: [self.steps]) { v.open(on, animated: true) }
        }
        return v
    }

    /// Since when it runs, and what it costs.
    private func fillClosing() {
        guard let s = context.session else { closing.text = ""; return }
        let since = s.claudeStartedAt ?? s.startedAt, ended = s.claudeSessionId != nil && !s.isClaude
        let day = Calendar.current.isDateInToday(since) ? "at \(Say.clock(since))" : since.formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "en_GB"))) + " at \(Say.clock(since))"
        var words = "Started \(day)"
        if let sum = PanelReader.shared.summary(s), sum.assistantMessages > 0 { words += ", \(Fmt.compact(InspectorModel.tokenCount(sum))) tokens so far" }
        words += "."
        if let r = meter.reading, let p = r.session, !ended, p.footprint > 0 {
            words += " Using \(Say.bytes(p.footprint).replacingOccurrences(of: " ", with: "\u{a0}"))" + (p.cpu >= 1 ? " and \(Int(p.cpu.rounded()))% of a core." : ".")
            var parts = [("Claude", p.footprint(.claude)), ("its tools", p.footprint(.tool)), ("the shell", p.footprint(.shell))].filter { $0.1 > 0 }.map { "\($0.0) \(Say.bytes($0.1))" }
            parts += p.servers.map { "\($0.name) \(Say.bytes($0.footprint))" }
            closing.toolTip = parts.joined(separator: ", ")
            if r.mac.pressure != .normal { words += r.mac.pressure == .critical ? " This Mac is very low on memory." : " This Mac is getting low on memory." }
        }
        closing.text = words
    }

    func pose(open: String?, find: String?) {
        if let open, let n = Int(open), let v = steps.rows.dropFirst(n).first as? StepView { v.onToggle?(true) }
    }
}
