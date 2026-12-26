import AppKit
import Darwin

// The account button at the sidebar's bottom and its menu (from Sidebar.swift).

// MARK: - Mochi's own footprint (account menu caption)

/// CPU and memory of this process, sampled only when the menu opens or updates, never on a timer.
@MainActor
enum SelfStats {
    private static var last: (cpu: Double, wall: Double)?
    private static var lastText = ""

    static func line() -> String {
        let now = Date().timeIntervalSince1970
        let cpu = cpuSeconds()
        let pct: Double
        if let last {
            // Shorter than a second is noise (and mostly this call's own work): keep the last reading.
            guard now - last.wall >= 1 else { return lastText }
            pct = (cpu - last.cpu) / (now - last.wall) * 100
        } else {
            let start = processStart() ?? now
            pct = now - start > 0 ? cpu / (now - start) * 100 : 0
        }
        last = (cpu, now)
        let cpuText = pct < 10 ? String(format: "%.1f%%", max(0, pct)) : String(format: "%.0f%%", pct)
        lastText = "\(cpuText) CPU · \(footprintMB()) MB"
        return lastText
    }

    private static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return s(u.ru_utime) + s(u.ru_stime)
    }

    private static func processStart() -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000
    }

    private static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }
}

// MARK: - Account menu button (collapsed V2 menu)

/// The bottom row: each account's avatar with a thin 5-hour usage ring, then a chevron. Opens the account
/// menu on release inside, like every other control (SW-19). Selected (wash) while the menu is open.
final class AccountMenuButton: MInteractiveView {
    struct Item: Equatable { var account: Account; var ring: Double }

    private var items: [Item]?
    private var avatars: [MAvatar] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        accessibilityRoleValue = .popUpButton
        accessibilityText = "Accounts, usage and settings"
        toolTip = "Usage, accounts and settings"
        isFocusable = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func reset() { items = nil }

    func apply(_ new: [Item]) {
        guard new != items else { return }
        if new.map(\.account) != items?.map(\.account) {
            avatars.forEach { $0.removeFromSuperview() }
            avatars = new.map { MAvatar($0.account, size: DT.Size.avatarSmall, ring: $0.ring) }
            avatars.forEach(addSubview)
            needsLayout = true
        } else {
            for (a, it) in zip(avatars, new) where a.ring != it.ring { a.ring = it.ring }
        }
        items = new
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        var x = DT.Space.s8
        for a in avatars {
            let s = a.intrinsicContentSize
            a.frame = NSRect(x: x, y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
            x += s.width + DT.Space.s4
        }
    }

    // Hover and press fade through the shared wash layer (DESIGN.md §3a); selection stays drawn.
    override func stateWash() -> DT.Wash? { looksPressed ? .pressed : isHovered && !isSelected ? .hover : nil }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds, radius = DT.Radius.control
        if isSelected { MDraw.shape(r, radius: radius, fill: DT.sel) }
        if !washIsLayer, let w = stateWash() { MDraw.shape(r, radius: radius, fill: w.color) }
        let ink = isHovered || isSelected ? DT.text : DT.muted
        let chevron = NSRect(x: r.width - DT.Space.s8 - DT.Size.leadingSlot, y: 0, width: DT.Size.leadingSlot, height: r.height)
        MDraw.symbol("chevron.up.chevron.down", config: DT.Icon.row, color: ink, in: chevron)
        // One account: its name beside the avatar. None: a gear and "Settings".
        var x = avatars.last.map { $0.frame.maxX + DT.Space.s8 } ?? DT.Space.s8
        var label: String?
        if avatars.isEmpty {
            MDraw.symbol("gearshape", config: DT.Icon.row, color: ink, in: NSRect(x: x, y: 0, width: DT.Size.leadingSlot, height: r.height))
            x += DT.Size.leadingSlot + DT.Space.s8
            label = "Settings"
        } else if let items, items.count == 1 {
            label = items[0].account.displayName
        }
        if let label {
            MDraw.text(label, in: NSRect(x: x, y: 0, width: max(0, chevron.minX - DT.Space.s8 - x), height: r.height), font: DT.font(.body), color: DT.text)
        }
        if showsFocus { MDraw.focusRing(r, radius: radius) }
    }
}

// MARK: - Account menu (expanded V2 menu)

/// The menu above the account button, on MPopover with MMenu's metrics (4 pt padding, 32 pt rows,
/// separators with 4 pt margins): each account with its 5-hour bar and reset time, the four sheets, Keep
/// awake as an inline toggle, and Mochi's own footprint as a caption. ↑ ↓ Return Esc.
final class AccountMenuView: NSView {
    struct AccountItem: Equatable { var account: Account; var percent: Double?; var reset: String?; var stale: Bool; var read: String? = nil; var login: LoginProblem? }
    struct Model: Equatable { var accounts: [AccountItem]; var awake: Bool; var stats: String; var current: String? }

    var onPick: ((String) -> Void)?
    var onToggleAwake: (() -> Void)?
    weak var host: MOverlayHost?

    private enum Part { case view(NSView, CGFloat), separator(MDivider) }
    private var parts: [Part] = []
    private var model: Model
    private var accountRows: [(row: MRow, meter: UsageMeter)] = []
    private var sheetRows: [String: MMenuRow] = [:]
    private let awakeToggle = MToggle(label: "Keep Mac awake")
    private let caption = CaptionLine()
    private var rows: [MRow] = []

    init(_ model: Model) {
        self.model = model
        super.init(frame: .zero)
        build()
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private func build() {
        subviews.forEach { $0.removeFromSuperview() }
        parts = []
        rows = []
        accountRows = []
        func add(_ v: NSView, _ h: CGFloat) { addSubview(v); parts.append(.view(v, h)); if let r = v as? MRow { rows.append(r) } }
        func separator() { let d = MDivider(); addSubview(d); parts.append(.separator(d)) }

        if !model.accounts.isEmpty {
            add(MSectionHeader("5-hour limit"), DT.Size.sectionHeader)
            for (i, item) in model.accounts.enumerated() {
                let meter = UsageMeter()
                let row = MRow(item.account.displayName, leading: .avatar(item.account)) { [weak self] in
                    guard let self else { return }
                    self.pick(self.model.accounts[i].login == nil ? "usage" : "accounts")   // where "Log in" is
                }
                row.hoverUsesSelection = true
                row.accessibilityRoleValue = .menuItem
                accountRows.append((row, meter))
                add(row, DT.Size.row)
            }
            separator()
        }
        let sheets: [(String, String, String, String?)] = [
            ("usage", "Usage…", "chart.bar", nil), ("accounts", "Accounts…", "person.2", nil),
            ("activity", "Activity…", "calendar", nil), ("settings", "Settings…", "gearshape", "⌘,"),
        ]
        for (id, title, symbol, key) in sheets { add(sheetRow(id, title, symbol, key), DT.Size.row) }
        separator()
        let awake = MMenuRow("Keep Mac awake", symbol: "moon") { [weak self] in self?.awakeToggle.perform() }
        awakeToggle.onChange = { [weak self] _ in self?.onToggleAwake?() }
        awakeToggle.isFocusable = false
        awake.accessories = [awakeToggle]
        add(awake, DT.Size.row)
        separator()
        add(caption, DT.Size.sectionHeader)
        update()
    }

    private func sheetRow(_ id: String, _ title: String, _ symbol: String, _ key: String?) -> MMenuRow {
        let r = MMenuRow(title, symbol: symbol, shortcut: key) { [weak self] in self?.pick(id) }
        sheetRows[id] = r
        return r
    }

    private func pick(_ id: String) {
        host?.dismiss()
        onPick?(id)
    }

    func apply(_ new: Model) {
        guard new != model else { return }
        let rebuild = new.accounts.map(\.account) != model.accounts.map(\.account)
        model = new
        if rebuild { build(); invalidateIntrinsicContentSize(); host?.needsLayout = true } else { update() }
    }

    private func update() {
        for (item, pair) in zip(model.accounts, accountRows) {
            // The bar and percentage are the row's only trailing content, so the bar can be long enough to
            // read (review r2 P2-12); the reset time and the sentence are in the tooltip.
            // An expired login says so in the bar's place, as quietly.
            if pair.row.detail != item.login?.title { pair.row.detail = item.login?.title }
            let accessories: [NSView] = item.login == nil ? [pair.meter] : []   // 4 from the row edge (§4, SW-13a)
            if pair.row.accessories != accessories { pair.row.accessories = accessories }
            if item.login != nil {
                pair.row.toolTip = "Log in again on the Accounts page"
                continue
            }
            let pct = item.percent.map { "\(Int($0.rounded()))% of the 5-hour limit used" } ?? "No usage data yet"
            let tip = [pct, item.percent == nil ? nil : item.read, item.reset.map { "resets in \($0)" }].compactMap { $0 }.joined(separator: ", ")
            if pair.row.toolTip != tip { pair.row.toolTip = tip }
            pair.meter.set(percent: item.percent, stale: item.stale)
        }
        if awakeToggle.isOn != model.awake { awakeToggle.isOn = model.awake }
        for (id, r) in sheetRows { r.isSelected = id == model.current }
        caption.text = model.stats
    }

    private static let separatorHeight = DT.Space.s8 + DT.Space.hairline

    override var intrinsicContentSize: NSSize {
        let h = parts.reduce(CGFloat(0)) { acc, p in
            switch p {
            case .view(_, let h): return acc + h
            case .separator: return acc + Self.separatorHeight
            }
        }
        return NSSize(width: NSView.noIntrinsicMetric, height: h)
    }

    override var fittingSize: NSSize { NSSize(width: frame.width, height: intrinsicContentSize.height) }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for p in parts {
            switch p {
            case .view(let v, let h):
                v.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
                y += h
            case .separator(let d):
                d.frame = NSRect(x: DT.Space.s8, y: y + DT.Space.s4, width: bounds.width - DT.Space.s16, height: DT.Space.hairline)
                y += Self.separatorHeight
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        let enabled = rows.filter(\.isEnabled)
        guard !enabled.isEmpty else { return super.keyDown(with: event) }
        let current = enabled.firstIndex { $0.isHovered }
        func highlight(_ i: Int) { for (j, r) in enabled.enumerated() { r.isHovered = j == i } }
        // One highlighted row: the pointer entering a row clears the keyboard's (finding 11).
        for r in rows where r.onMouseHover == nil {
            r.restsDark = { [weak self] in self?.rows.contains(where: \.isHovered) == true }
            r.onMouseHover = { [weak self] hovered in self?.rows.forEach { if $0 !== hovered { $0.isHovered = false } } }
        }
        switch event.keyCode {
        case 125: highlight((current.map { $0 + 1 } ?? 0) % enabled.count)
        case 126: highlight(((current ?? enabled.count) - 1 + enabled.count) % enabled.count)
        case 36, 76, 49: if let current { enabled[current].perform() }
        case 53: host?.dismiss()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { host?.dismiss() }
}

/// An account's 5-hour bar with its percentage, as a row accessory: MProgressBar (usage severity) and a
/// mono caption. Muted when the number is stale.
private final class UsageMeter: NSView {
    private let bar = MProgressBar(0)
    private var percent: Double?
    private var stale = true
    /// At least 64 pt, so a low percentage still reads as a bar rather than a dot.
    private static let barWidth = DT.Space.s32 * 2
    private static let labelWidth = DT.Space.s32

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(bar)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.barWidth + DT.Space.s8 + Self.labelWidth, height: DT.Size.counter) }

    func set(percent: Double?, stale: Bool) {
        guard percent != self.percent || stale != self.stale else { return }
        self.percent = percent
        self.stale = stale
        bar.value = (percent ?? 0) / 100
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        bar.frame = NSRect(x: 0, y: 0, width: Self.barWidth, height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let text = percent.map { "\(Int($0.rounded()))%" } ?? "–"
        MDraw.text(text, in: NSRect(x: bounds.width - Self.labelWidth, y: 0, width: Self.labelWidth, height: bounds.height),
                   font: DT.font(.monoCaption), color: stale || percent == nil ? DT.muted : DT.textSecondary, align: .right)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .progressIndicator }
    override func accessibilityValue() -> Any? { percent.map { Int($0.rounded()) } }
}

/// One muted caption line, 8 pt in (the menu's footprint readout).
private final class CaptionLine: NSView {
    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        MDraw.text(text, in: NSRect(x: DT.Space.s8, y: 0, width: bounds.width - DT.Space.s16, height: bounds.height),
                   font: DT.font(.caption), color: DT.muted)
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { text }
}
