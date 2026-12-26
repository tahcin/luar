import AppKit

/// `MOCHI_LOOK=akari Luar --component-png git <folder> [--light] [--size 518x800] [--only name,name]`: the Changes and
/// Pull request pages in every state with the prototype's sample data, on the panel's paper, one picture each.
/// `--check`: the engine's own checks (GitPagesCheck.swift). `--live <repository>`: the real page on a throwaway one.
@MainActor enum GitPagesSheet {
    static func run(to path: String, _ args: [String]) {
        #if MOCHI_LEAN
        print("Dev builds only."); exit(2)
        #else
        if args.contains("--check") { GitPagesCheck.run(path) }
        guard Look.akari else { print("The new look: run it with MOCHI_LOOK=akari."); exit(2) }
        func value(_ n: String) -> String? { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        let dark = !args.contains("--light"), size = (value("--size") ?? "518x800").split(separator: "x").compactMap { Double($0) }
        let only = value("--only").map { Set($0.split(separator: ",").map(String.init)) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let w = CGFloat(size[0]), h = CGFloat(size[1])
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -4000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = app.appearance
        window.orderFrontRegardless()
        for (name, make) in shots where only?.contains(name) ?? true {
            let paper = BoxView(fill: DT.sheet)
            paper.frame = NSRect(x: 0, y: 0, width: w, height: h)
            window.contentView = paper
            let v = make()
            v.frame = paper.bounds; v.autoresizingMask = [.width, .height]
            paper.addSubview(v)
            paper.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            if let c = v as? ChangesView, name.hasPrefix("part") { c.diffView.code.point(at: 0) }
            if let c = v as? ChangesView, name == "scrolled" { c.column.scroll.contentView.scroll(to: NSPoint(x: 0, y: 420)); c.column.scroll.reflectScrolledClipView(c.column.scroll.contentView) }
            paper.layoutSubtreeIfNeeded()
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * 2), pixelsHigh: Int(h * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            rep.size = paper.bounds.size
            paper.cacheDisplay(in: paper.bounds, to: rep)
            let file = "\(path)/\(name)-\(Int(w))x\(Int(h))-\(dark ? "dark" : "light").png"
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        }
        exit(0)
        #endif
    }

    #if !MOCHI_LEAN
    private static let shots: [(String, () -> NSView)] = [
        ("changes", { changes(csv()) }), ("commit", { changes(commit()) }), ("drafting", { changes(drafting()) }), ("part", { changes(part()) }),
        ("working", { changes(working()) }), ("undo", { changes(undo()) }), ("undone", { changes(undone()) }), ("push", { changes(toPush()) }),
        ("conflict", { changes(conflict(settled: 0)) }), ("settled", { changes(conflict(settled: 2)) }), ("trouble", { changes(trouble()) }),
        ("nothing", { changes(nothing()) }), ("still", { changes(still()) }), ("busy", { changes(busy()) }), ("scrolled", { changes(long()) }),
        ("pr", { board(.open(pr())) }), ("prbad", { board(.open(prBad())) }), ("merge", { board(.open(merge())) }), ("merged", { board(.open(merged())) }), ("draft", { board(draft()) }), ("nopr", { board(noPR()) }),
    ]
    private static func changes(_ s: ChangesScene) -> NSView { let v = ChangesView(); v.frame = NSRect(x: 0, y: 0, width: 518, height: 800); v.show(s); return v }
    private static func board(_ s: PRScene) -> NSView { let v = PRBoard(); v.frame = NSRect(x: 0, y: 0, width: 518, height: 800); v.show(s); return v }

    private static func file(_ p: String, _ a: Int, _ r: Int, new: Bool = false, staged: Bool = false) -> ChangesFile {
        ChangesFile(path: p, abs: "/tmp/" + p, kind: new ? .untracked : .modified, added: a, removed: r, staged: staged, unstaged: !staged)
    }
    /// "+4 text", "-8 text", " 41 text".
    private static func rows(_ s: String) -> [DiffRow] {
        s.components(separatedBy: "\n").map { l in
            let sign = l.first ?? " ", rest = l.dropFirst(), n = Int(rest.prefix { $0.isNumber }), t = String(rest.drop { $0.isNumber }.dropFirst())
            return DiffRow(kind: sign == "+" ? .add : sign == "-" ? .del : .context, text: t, old: sign == "-" ? n : nil, new: sign == "-" ? nil : n, anchor: n ?? 1)
        }
    }
    private static let csvRows = rows("""
    +1 import { formatMoney } from '../money'
    +2 import type { Statement } from './types'
    +3 
    +4 const COLUMNS = ['Date', 'Invoice', 'Client', 'Net', 'Tax', 'Total'] as const
    +5 
    +6 export function* toCsv(statement: Statement) {
    +7   yield row(COLUMNS)
    +8   for (const line of statement.lines) {
    +9     yield row([
    +10       line.date.toISOString().slice(0, 10),
    +11       line.invoice,
    +12       line.client.name,
    +13       formatMoney(line.net),
    +14       formatMoney(line.tax),
    +15       formatMoney(line.total),
    +16     ])
    +17   }
    +18 }
    """)
    private static let pageRows = rows("""
     41       <header className="statement-head">
     42         <h1>{statement.period}</h1>
    -43         <PrintButton />
    +43         <Menu label="Export">
    +44           <MenuItem onSelect={print}>Print</MenuItem>
    +45           <MenuItem onSelect={() => download(statement)}>CSV file</MenuItem>
    +46         </Menu>
     47       </header>
    """)
    private static let moneyRows = rows("""
     7 export function formatMoney(amount: Pence) {
    -8   return (amount / 100).toString()
    +8   return (amount / 100).toFixed(2)
     9 }
    """)
    private static let four = [file("src/statements/csv.ts", 64, 0, new: true), file("src/statements/StatementPage.tsx", 22, 5), file("src/statements/csv.test.ts", 38, 0, new: true), file("src/money.ts", 4, 3)]
    private static let no: (MButton) -> Void = { _ in }

    private static func csv() -> ChangesScene {
        var s = ChangesScene()
        s.body = .files; s.files = four; s.chosen = four[0].path; s.canAct = true
        s.switches = [(.turn, "This turn"), (.all, "Everything")]; s.which = .turn
        s.buttons = [.button("Commit…", .primary, run: no), .button("Push 3", .secondary, run: no), .space, .button("Undo turn", .ghost, run: no)]
        s.diff = ChangesDiff(path: four[0].path, parts: [ChangesPart(head: "New file", rows: csvRows, raw: Data(), scope: .unstaged, whole: true)])
        return s
    }
    private static func commit() -> ChangesScene {
        var s = csv()
        s.writing = true; s.ticked = Set(four.map(\.path))
        s.message = "Export statements as CSV\n\nAdd csv.ts\nUpdate StatementPage.tsx\nAdd csv.test.ts\nUpdate money.ts"
        s.said = .init(text: "", link: .init(word: "Write it again", run: {}))
        s.buttons = [.button("Commit 4 files", .primary, run: no), .button("Commit and push", .secondary, run: no), .space, .button("Cancel", .ghost, run: no)]
        return s
    }
    private static func drafting() -> ChangesScene {
        var s = commit()
        s.message = ""; s.placeholder = "Claude is writing a message…"; s.ticked = Set(four.map(\.path).dropLast())
        s.said = .init(text: "Claude is reading the changes", link: .init(word: "Write it yourself", run: {}))
        s.buttons[0] = .button("Commit 3 files", .primary, run: no)
        return s
    }
    private static func trouble() -> ChangesScene {
        var s = commit()
        s.said = .init(text: "The commit didn’t happen: ESLint found 2 errors in src/statements/StatementPage.tsx", link: .init(word: "Write it again", run: {}))
        return s
    }
    private static func part() -> ChangesScene {
        var s = csv()
        s.which = .all; s.switches.append((.branch, "Since main")); s.read = [four[0].path, four[2].path]
        s.files = four.map { var f = $0; if f.name == "money.ts" { f.staged = true }; return f }; s.chosen = four[1].path
        s.buttons = [.button("Commit…", .primary, run: no), .button("Push 3", .secondary, run: no), .button("Pull request…", .secondary, run: no)]
        s.commits = [ChangesCommit(sha: "1a2b3c4", subject: "Show the client name on a statement", added: 31, removed: 8), ChangesCommit(sha: "5d6e7f8", subject: "Sort lines by date", added: 6, removed: 2)]
        s.diff = ChangesDiff(path: four[1].path, parts: [ChangesPart(head: "StatementPage", rows: pageRows, raw: Data(), scope: .unstaged), ChangesPart(head: "formatMoney", rows: moneyRows, staged: true, raw: Data(), scope: .staged)])
        return s
    }
    private static func working() -> ChangesScene {
        var s = csv()
        s.canAct = false; s.why = "Wait until Claude has finished"
        s.files = [file("src/uploads/queue.ts", 48, 6), file("src/uploads/backoff.ts", 17, 0, new: true), file("src/uploads/send.ts", 12, 9)]
        s.chosen = "src/uploads/queue.ts"
        s.buttons = [.button("Commit…", .primary, why: s.why, run: no), .words("Claude is still editing")]
        s.diff = ChangesDiff(path: "src/uploads/queue.ts", parts: [ChangesPart(head: "class UploadQueue", rows: moneyRows, raw: Data(), scope: .unstaged)])
        return s
    }
    private static func busy() -> ChangesScene {
        var s = working()
        s.switches = [(.turn, "This turn"), (.all, "Everything"), (.branch, "Since main")]
        s.files = ["app/routes/harbours/berths/calendar/BerthCalendarWithDragAndDropAndOverlapWarnings.tsx", "app/routes/harbours/berths/calendar/index.tsx", "server/jobs/reminders/send-every-reminder-exactly-once.ts", "server/jobs/lock.ts", "db/migrations/20261225_add_berth_id_to_bookings.sql", "public/map.png", "package-lock.json", "docs/how-we-lock-a-job.md", "README.md"]
            .enumerated().map { i, p in var f = file(p, [1312, 4, 88, 31, 12, 0, 2204, 61, 2][i], [418, 4, 0, 7, 0, 0, 1987, 0, 1][i]); f.group = i > 6 ? .also : .claude; f.binary = i == 5; return f }
        s.read = [s.files[1].path, s.files[3].path]; s.chosen = s.files[0].path
        s.notes = ["2 more files changed during the turn and aren’t listed or undone."]
        s.diff?.path = s.files[0].path
        return s
    }
    private static func long() -> ChangesScene {
        var s = part()
        s.diff?.parts = (0..<12).map { i in ChangesPart(head: "part \(i + 1)", rows: pageRows, staged: i % 3 == 1, raw: Data(), scope: i % 3 == 1 ? .staged : .unstaged) }
        return s
    }
    private static func undo() -> ChangesScene {
        var s = ChangesScene()
        func check(_ p: String, created: Bool = false, caution: String? = nil, lost: String? = nil, also: Bool = false) -> TurnChanges.Check {
            var e = TurnChanges.Entry(path: "/p/" + p, backup: created ? nil : "/b/x")
            e.lost = lost; if also { e.group = .also }
            return .init(state: .init(entry: e, exists: true, added: 1, removed: 0, binary: false, unchanged: false, backupMissing: lost != nil, mtime: nil, digest: nil), changedSince: false, caution: caution)
        }
        let c = [check("src/statements/csv.ts", created: true), check("src/statements/StatementPage.tsx"), check("src/statements/csv.test.ts", created: true), check("src/money.ts", caution: "Edited after the turn ended"),
                 check("package-lock.json", caution: "Changed while Claude ran “npm install”", also: true), check("public/map.png", lost: "it was too large to copy", also: true)]
        s.body = .undo(.init(text: "Ticked files go back to how they were before it; new ones go to the Trash. You can put everything back afterwards. One also holds other changes, so it isn’t ticked. What else changed meanwhile may be your own work.",
                             checks: c, root: "/p", ticked: Set(c.prefix(3).map(\.state.entry.path)), notes: ["This folder is too large to watch, so changes made by shell commands aren’t undone."]))
        s.buttons = [.button("Undo 3 files", .ask, run: no), .button("Keep everything", .ghost, run: no)]
        return s
    }
    private static func undone() -> ChangesScene {
        var s = csv()
        s.body = .said(title: "This turn is undone", text: "Four files are as they were before it. Claude’s version is kept for a week.", buttons: [.button("Put back", .primary, run: no)], files: four.map { var f = $0; f.added = 0; f.removed = 0; return f })
        return s
    }
    private static func toPush() -> ChangesScene {
        var s = ChangesScene()
        s.body = .said(title: "Three commits to push", text: "Nothing is left to commit on feat/csv-export.", buttons: [.button("Push 3 commits", .primary, run: no), .button("Pull request…", .secondary, run: no)], files: [])
        s.commits = [ChangesCommit(sha: "9", subject: "Export statements as CSV", added: 128, removed: 8), ChangesCommit(sha: "1", subject: "Show the client name on a statement", added: 31, removed: 8), ChangesCommit(sha: "5", subject: "Sort lines by date", added: 6, removed: 2)]
        return s
    }
    /// A turn without edits in a large folder that git doesn't keep: the longest words a clean turn has.
    private static func still() -> ChangesScene {
        var s = ChangesScene()
        s.body = .empty(.scene("nothing-changed"), title: "No changes this turn", text: "Claude edited no files. This folder is too large to watch, so changes made by shell commands don’t show here.", button: nil)
        return s
    }
    private static func nothing() -> ChangesScene {
        var s = ChangesScene()
        s.body = .empty(.scene("clean-sheet"), title: "Nothing changed yet", text: "When Claude edits a file, you can read it here line by line.", button: nil)
        return s
    }
    private static func conflict(settled n: Int) -> ChangesScene {
        var s = ChangesScene()
        let part = ConflictParts.Part(mine: ["const res = await fetch(`/api/uploads/${upload.id}`, {", "  method: 'PUT',", "  body: upload.file,", "})"], theirs: ["return post('/api/uploads', body, {", "  signal: AbortSignal.timeout(30_000),", "})"], line: 12)
        s.chosen = "src/uploads/send.ts"
        s.body = .conflicts(.init(title: n == 0 ? "Two files disagree with main" : "Everything agrees again", text: n == 0 ? "Both sides changed the same lines. Choose for each, or let Claude read both and settle it." : "Your choices are ready to be committed as one merge.",
                                  buttons: [.button(n == 0 ? "Let Claude settle it" : "Finish the merge", .primary, run: no), .button("Stop the merge", .ghost, run: no)],
                                  files: [("src/uploads/send.ts", n > 0 ? .done : .idle, n > 0 ? "Yours" : nil), ("src/uploads/queue.ts", n > 0 ? .done : .idle, n > 0 ? "Both" : nil)],
                                  chosen: ConflictFile(path: "src/uploads/send.ts", xy: "UU", state: .parts([part])), keep: n > 0 ? .mine : nil, mine: "feat/offline-queue", theirs: "main", why: nil))
        return s
    }

    private static func pr() -> PRScene.Board {
        var b = PRScene.Board(verdict: "Waiting for review", title: "Export statements as CSV", number: 248, when: "5m ago", from: "feat/csv-export", to: "main",
                              body: "Adds an **Export** menu to the statement page with Print and CSV file.\n\nAmounts always have two decimals, and client names with commas are quoted, so the file opens cleanly in Numbers and Excel.")
        b.onRefresh = {}
        b.buttons = [.button("Merge…", .secondary, run: no), .words("Waiting for browser tests"), .space, .button("Open on GitHub", .secondary, run: no)]
        b.checks = [(.working, "Browser tests", "Running", nil), (.done, "Build", "48s", nil), (.done, "Lint", "19s", nil), (.done, "Unit tests", "1m 12s", nil), (.done, "Fits onto main", "", nil)]
        b.reviewers = [(.idle, "Priya", "Asked", nil), (.done, "Tomás", "Approved", nil)]
        return b
    }
    private static func prBad() -> PRScene.Board {
        var b = pr()
        b.verdict = "One check failed"
        b.failed = [.init(id: "x", name: "Browser tests", note: "2m 40s", isOpen: true, log: ["statement.spec.ts:31  exports a CSV", "Expected  \"statement-2026-12.csv\"", "Received  \"statement-2026-11.csv\"", "1 failed, 14 passed"],
                          buttons: [.button("Fix CI", .primary, small: true, run: no), .button("All of it on GitHub", .ghost, small: true, run: no)], onClick: {})]
        b.checks.removeFirst()
        b.buttons = [.button("Merge…", .secondary, run: no), .space, .button("Open on GitHub", .secondary, run: no)]
        b.threads = [.init(text: "Could this use the same money formatter as the page? Two of them will drift apart.", who: "Priya, on csv.ts, line 18", buttons: [.button("Address this", .secondary, small: true, run: no)], onPlace: {}),
                     .init(text: "The menu needs a label for VoiceOver.", who: "Tomás, on StatementPage.tsx, line 44", buttons: [.button("Address this", .secondary, small: true, run: no)], onPlace: {})]
        b.addressAll = .init(word: "Address all 2", run: {})
        return b
    }
    private static func merge() -> PRScene.Board {
        var b = pr()
        b.verdict = "Ready to merge"
        b.asks = "All checks passed, approved. The branch stays. This can’t be taken back from here."
        b.buttons = [.strong("Merge #248 into main?"), .space, .pick("Squash and merge", run: no), .button("Merge", .primary, run: no), .button("Not yet", .ghost, run: no)]
        return b
    }
    private static func merged() -> PRScene.Board {
        var b = pr()
        b.verdict = "Merged"; b.buttons = [.button("Open on GitHub", .secondary, run: no)]; b.settled = "2 comments settled"; b.checks[0] = (.done, "Browser tests", "2m 40s", nil)
        return b
    }
    private static func draft() -> PRScene {
        .writing(title: "Export statements as CSV", body: "Adds an Export menu to the statement page with Print and CSV file.\n\n- Amounts always have two decimals\n- Client names with commas are quoted\n\nTested with the March statement in Numbers and Excel.", from: "feat/csv-export", to: "main", waiting: false, can: true,
                 said: .init(text: "", link: .init(word: "Write it again", run: {})),
                 buttons: [.button("Push and create", .primary, run: no), .pick("Ready for review", run: no), .space, .button("Cancel", .ghost, run: no)])
    }
    private static func noPR() -> PRScene {
        .empty(.scene("not-shared"), title: "No pull request yet", text: "Share feat/csv-export when you are happy with it. You can read and change the text first.", button: .init(word: "Write a pull request", run: {}))
    }
    #endif
}
