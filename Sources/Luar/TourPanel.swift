import AppKit

// The side panel in the tour: the app's head with its tabs, and four of its pages on the made-up session "Queue uploads
// while offline": the changed lines (ChangesView), the files, one of them rendered, and Claude's plan (PlanCord).

@MainActor final class TourPanel: NSView {
    private let day: TourDay
    private let head = PanelHead(), body = NSView()
    var onClose: (() -> Void)?, onWide: ((Bool) -> Void)?
    private(set) var page = "diff"
    private var views: [String: NSView] = [:]
    private var file = "docs/offline-uploads.md"
    private var chosen = "src/uploads/queue.ts", committed = false, read: Set<String> = []
    private var plan = 3
    private var pending: DispatchWorkItem?

    init(_ day: TourDay) {
        self.day = day
        super.init(frame: .zero)
        body.wantsLayer = true
        addSubview(body); addSubview(head)
        // only the head asks; the pages are made here
        head.setPages([("diff", "Changes", "diff"), ("files", "Files", "folder"), ("preview", "Preview", "file"), ("tasks", "Tasks", "checks")].map { p in
            PanelPageSpec(id: p.0, title: p.1, icon: p.2) { PlanPage() }
        }, selected: page)
        head.onSelect = { [weak self] id in self?.select(id) }
        head.close.onClick = { [weak self] in self?.head.isWide = false; self?.onClose?() }
        head.expand.onClick = { [weak self] in self?.widen() }
        head.setCount(.number(3), for: "diff")
        head.setCount(.part(plan, of: Self.steps.count), for: "tasks")
        show(way: 0)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        head.frame = NSRect(x: 0, y: 0, width: bounds.width, height: SidePanel.head)
        body.frame = NSRect(x: 0, y: SidePanel.head, width: bounds.width, height: max(0, bounds.height - SidePanel.head))
        views[page]?.frame = body.bounds
    }
    var stops: [NSView] { [head.tabs.tab(page)].compactMap { $0 } }
    func widen() { head.isWide.toggle(); onWide?(head.isWide) }
    func follow() {}
    func arrived() {}
    func stop() { pending?.cancel() }

    private static let order = ["diff", "files", "preview", "tasks"]
    func select(_ id: String) {
        guard Self.order.contains(id) else { NSSound.beep(); return }
        guard id != page else { return }
        let way: CGFloat = Self.order.firstIndex(of: id)! > Self.order.firstIndex(of: page)! ? 1 : -1
        views[page]?.isHidden = true
        page = id
        head.tabs.selectedID = id
        show(way: way)
        pending?.cancel()
        // the plan goes on once, while it is being looked at
        if id == "tasks", plan == 3 {
            let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { guard let self, self.page == "tasks" else { return }; self.plan = 4; self.head.setCount(.part(4, of: Self.steps.count), for: "tasks"); self.fillTasks(animated: true) } }
            pending = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4 * OnbClock.slow, execute: w)
        }
    }
    private func show(way: CGFloat) {
        let v = views[page] ?? make(page)
        if v.superview == nil { body.addSubview(v); views[page] = v }
        v.wantsLayer = true
        v.isHidden = false
        v.frame = body.bounds
        if way != 0, MMotion.canAnimate(self) { MMotion.appear(v, duration: DT.Motion.quick); if !Calm.on { MMotion.arriveFrom(v, dx: way * DT.Space.s6, duration: DT.Motion.quick) } }
    }
    private func make(_ id: String) -> NSView {
        switch id {
        case "diff": let v = ChangesView(); changes(v); return v
        case "files": let c = PanelColumn(); files(c); return c
        case "preview": let c = PanelColumn(); preview(c); return c
        default: let c = PanelColumn(); c.set([.text(title), .rows(cord, gap: DT.Space.s12)]); fillTasks(animated: false); return c
        }
    }

    // MARK: Changes

    private func changes(_ v: ChangesView) {
        v.onChoose = { [weak self, weak v] p in guard let self, let v else { return }; let was = self.chosen; self.chosen = p; v.show(self.scene, way: (Self.at(p) > Self.at(was) ? 1 : -1)) }
        v.onRead = { [weak self, weak v] p in guard let self, let v else { return }; self.read.formSymmetricDifference([p]); v.show(self.scene) }
        v.diffView.onEditor = { [weak self] in if let w = self?.window { MToast.show("Here it would open in your editor", symbol: "external", in: w) } }
        v.diffView.onMore = { [weak self, weak v] from in
            MMenu([.row(MMenuRow("Show in Preview", symbol: "file") { self?.open(self?.chosen ?? "") }), .row(MMenuRow("Mark as read", symbol: "check") { if let self { v?.onRead?(self.chosen) } })]).present(from: from, alignTrailing: true)
        }
        v.show(scene)
    }
    private static let changed: [(String, Int, Int)] = [("src/uploads/queue.ts", 15, 6), ("src/uploads/backoff.ts", 5, 0), ("src/uploads/send.ts", 2, 0)]
    private static func at(_ p: String) -> Int { changed.firstIndex { $0.0 == p } ?? 0 }
    private var scene: ChangesScene {
        var s = ChangesScene()
        let again: () -> Void = { [weak self] in if let self, let v = self.views["diff"] as? ChangesView { v.show(self.scene) } }
        if committed {
            s.body = .said(title: "Committed", text: "Three files, on feat/offline-queue. In a real project the commit is yours, made by git.",
                           buttons: [.button("Take it back", .secondary) { [weak self] _ in self?.committed = false; self?.head.setCount(.number(3), for: "diff"); again() }], files: [])
            return s
        }
        s.body = .files
        s.files = Self.changed.map { ChangesFile(path: $0.0, abs: "/demo/harbor/" + $0.0, added: $0.1, removed: $0.2) }
        s.chosen = chosen
        s.read = read
        s.buttons = [.button("Commit", .primary) { [weak self] _ in self?.committed = true; self?.head.setCount(nil, for: "diff"); again() }]
        s.diff = ChangesDiff(path: chosen, parts: Self.diff(chosen))
        return s
    }
    private static func diff(_ p: String) -> [ChangesPart] {
        let text: [String: [(String, String)]] = [
            "src/uploads/queue.ts": [("export class UploadQueue", """
             export class UploadQueue {
            -  private waiting: Upload[] = []
            +  private draining = false
            +
            +  constructor(private store: Store) {}
             
               async add(upload: Upload) {
            -    this.waiting.push(upload)
            -    await send(upload)
            +    await this.store.put({ ...upload, tries: 0 })
            +    void this.drain()
               }
            """), ("drain()", """
             
            -  get size() {
            -    return this.waiting.length
            -  }
            +  private async drain() {
            +    if (this.draining) return
            +    this.draining = true
            +    for (const upload of await this.store.waiting()) {
            +      await send(upload).catch(() => backoff(upload.tries + 1))
            +    }
            +    this.draining = false
            +  }
             }
            """)],
            "src/uploads/backoff.ts": [("New file", """
            +/** Wait a little longer after every failure. */
            +export function backoff(tries: number): number {
            +  const step = Math.min(60_000, 1_000 * 2 ** tries)
            +  return step / 2 + Math.random() * (step / 2)
            +}
            """)],
            "src/uploads/send.ts": [("send(upload: Upload)", """
               return res.json()
             }
            +
            +export const offline = () => !navigator.onLine
            """)],
        ]
        var old = p.hasSuffix("queue.ts") ? 10 : p.hasSuffix("send.ts") ? 6 : 1, new = p.hasSuffix("queue.ts") ? 12 : old
        return (text[p] ?? []).map { head, body in
            ChangesPart(head: head, rows: body.split(separator: "\n", omittingEmptySubsequences: false).map { l in
                let t = String(l.dropFirst())
                switch l.first {
                case "+": defer { new += 1 }; return DiffRow(kind: .add, text: t, old: nil, new: new, anchor: new)
                case "-": defer { old += 1 }; return DiffRow(kind: .del, text: t, old: old, new: nil, anchor: new)
                default: defer { old += 1; new += 1 }; return DiffRow(kind: .context, text: t, old: old, new: new, anchor: new)
                }
            })
        }
    }

    // MARK: Files and one of them

    private var shut: Set<String> = []
    private func files(_ c: PanelColumn) {
        let tree: [(String, [(String, Bool)])] = [("docs", [("offline-uploads.md", false)]), ("src/uploads", [("backoff.ts", true), ("queue.ts", true), ("send.ts", true), ("types.ts", false)]), ("test", [("calendar.spec.ts", false)])]
        let stack = PanelStack()
        var rows: [NSView] = []
        for (dir, names) in tree {
            let isShut = shut.contains(dir)
            let d = MRow(dir, leading: .view(ArtIcon("folder", size: 16, tint: DT.ink2))) { [weak self, weak c] in
                guard let self, let c else { return }
                if self.shut.remove(dir) == nil { self.shut.insert(dir) }
                self.files(c)
            }
            d.accessibilityText = "\(dir), \(isShut ? "closed" : "open")"
            rows.append(d)
            for (n, new) in names where !isShut {
                let r = MRow(n, detail: new ? "changed" : nil, leading: .view(ArtIcon("file", size: 16, tint: DT.ink3))) { [weak self] in self?.open(dir + "/" + n) }
                r.slotInset = DT.Space.s24
                rows.append(r)
            }
        }
        stack.rows = rows
        c.set([.text(MWords("Harbor", font: DT.verdict())), .rows(stack, gap: DT.Space.s12)])
    }
    private func open(_ f: String) {
        file = f
        (views["preview"] as? PanelColumn).map(preview)
        select("preview")
    }
    private static let text = """
    When the marina’s wifi drops, uploads **wait on the device** and go out by themselves once it is back.

    ## What happens to a photo

    1. It is kept in the device store, so a restart loses nothing.
    2. Harbor tries to send it, and waits a little longer after every failure, up to a minute.
    3. Once it is sent, it leaves the store.

    ## Good to know

    - Nothing is ever sent twice
    - `queue.ts` holds the queue, `backoff.ts` the waiting
    """
    private func preview(_ c: PanelColumn) {
        if file.hasSuffix(".md") {
            let p = PanelProse()
            p.isWhole = true
            p.markdown = Self.text
            p.isWhole = true
            c.set([.text(MWords("Offline uploads", font: DT.verdict())), .text(p, gap: DT.Space.s12)])
        } else {
            let rows = Self.diff(file).flatMap(\.rows).filter { $0.kind != .del }
            let code = ChangesCode()
            code.show(ChangesDiff(path: file, parts: [ChangesPart(head: file, rows: rows.isEmpty ? [DiffRow(kind: .context, text: "export {}", old: 1, new: 1, anchor: 1)] : rows.map { var r = $0; r.kind = .context; return r })]), canAct: false, why: nil)
            c.set([.text(MWords((file as NSString).lastPathComponent, font: DT.verdict())), .edge(TourCode(code), gap: DT.Space.s12)])
        }
    }

    // MARK: Tasks

    private let cord = PlanCord()
    private static let steps = ["Find every place that uploads directly", "Keep waiting uploads on the device", "Send again with growing gaps", "Tell people what is waiting", "Test going offline and back"]
    private func fillTasks(animated: Bool) {
        cord.show(Self.steps.enumerated().map { i, t in .init(text: t, status: i < plan ? .completed : i == plan ? .inProgress : .pending) }, state: .working, line: plan < 4 ? "Writing the tray’s words" : "Running the tests", beats: plan, animated: animated)
        title.text = plan < 4 ? "Two steps to go" : "One step to go"
        (views["tasks"] as? PanelColumn)?.again()
    }
    private lazy var title = MWords("Two steps to go", font: DT.verdict())
}

/// Code as high as its lines.
@MainActor private final class TourCode: NSView, PanelFits {
    private let code: ChangesCode
    init(_ c: ChangesCode) { code = c; super.init(frame: .zero); addSubview(c) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    func height(within width: CGFloat) -> CGFloat { code.height }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); code.frame = bounds }
}
