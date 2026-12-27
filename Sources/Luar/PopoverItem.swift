import AppKit
import Combine

// The menu bar item in the new look: the lantern as it stands for all of the app's sessions, with a number beside it.
//
//   resting   nothing works            outline, takes the menu bar's own colour
//   working   Claude works somewhere   solid
//   glowing   something wants you      orange
//
// It is a still picture that changes only when what it says does. Luar Preview's has a small "P" beside the lantern and
// its own tooltip, so that it can't be taken for the installed app's.

/// Settings › General, "Beside the menu bar lantern".
enum MenuBarShows: String, CaseIterable {
    /// `each`: every account's own, as the app before Luar always had it (whoever came from there has it).
    case count, used = "left", each, nothing
    static let key = "settings.menuBar"
    var title: String {
        switch self {
        case .count: return "How many need you"
        case .used: return "Percent used"
        case .each: return "Percent used, every account"
        case .nothing: return "Nothing"
        }
    }
    static var now: MenuBarShows {
        get { MenuBarShows(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .count }
        set {
            if newValue == .count { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
            LuarSettings.changed(key)
        }
    }
}

/// What the item says now; it is drawn again only when this changes.
struct StatusFacts: Equatable {
    var kind = Lantern.MenuBar.idle
    var text = ""
    /// What `text` says of a plan, 0 to 1.
    var used: Double?
    /// The number isn't fresh: paler, and the tooltip says when it was read.
    var isOld = false
    /// The Mac is kept awake by hand.
    var awake = false
    /// `each`: a crest and its number for every account, in their own order.
    struct Mark: Equatable { var crest: String, name: String, text: String, says = "", isPale = false
        /// What the number says, 0 to 1.
        var used: Double?
    }
    var marks: [Mark] = []
    var isPreview = AppCopy.isPreviewBundle
    var tip = ""
    var spoken = ""

    static let unknown = "–"
    /// Its picture can't be a template then, which macOS colours like everything else up there.
    var hasColours: Bool { kind == .glowing || marks.contains { !$0.isPale && ($0.used ?? 0) >= UsageWarmth.tells } }
    /// The numbers of the popover's card: one place knows them (UsageLine). Pale: read a while ago, or none.
    @MainActor static func marks(_ lines: [UsageLine]) -> [Mark] {
        lines.map { l in
            let used = l.standing == .loggedOut ? nil : l.used
            // The week can be used up while the five hours are not: nothing runs there either.
            let short = used == nil ? l.short : l.short.prefix(1).lowercased() + l.short.dropFirst()
            return Mark(crest: l.crest, name: l.name, text: used.map { "\($0)%" } ?? unknown, says: (used.map { "\($0)% used, " } ?? "") + short,
                        isPale: used == nil || l.isOld || (l.standing == .out && used != 100), used: used.map { Double($0) / 100 })
        }
    }

    static func name(isPreview: Bool) -> String { isPreview ? AppName.shown + " Preview" : AppName.shown }

    @MainActor static func make(waiting: Int, working: Int, shows: MenuBarShows, used: Int?, read: String? = nil, marks: [Mark] = [], awake: Bool, isPreview: Bool = AppCopy.isPreviewBundle) -> StatusFacts {
        var f = StatusFacts()
        f.kind = waiting > 0 ? .glowing : working > 0 ? .lit : .idle
        switch shows {
        case .count: f.text = waiting > 0 ? "\(waiting)" : ""
        case .used: f.text = used.map { "\($0)%" } ?? ""; f.used = used.map { Double($0) / 100 }
        case .each: f.marks = marks
        case .nothing: break
        }
        f.awake = awake
        f.isPreview = isPreview
        let name = Self.name(isPreview: isPreview)
        var says = waiting > 0 ? (waiting == 1 ? "1 session needs you" : "\(waiting) sessions need you") : working > 0 ? "\(working) at work" : "All quiet"
        if shows == .used, let used { says += ", \(used)% used" + (read.map { ", " + $0 } ?? ""); f.isOld = read != nil }
        if awake { says += ", keeping the Mac awake" }
        let each = f.marks.map { "\($0.name): \($0.says)" }
        f.tip = (["\(name): \(says)"] + each).joined(separator: "\n")
        f.spoken = (["\(name), \(says)"] + each).joined(separator: ". ")
        return f
    }
}

@MainActor
final class StatusLantern {
    private let button: NSStatusBarButton
    private let store: Store
    private var shown: (facts: StatusFacts, dark: Bool)?
    private var observers: [NSObjectProtocol] = []
    private var bag = Set<AnyCancellable>()
    private var appearance: NSKeyValueObservation?
    private var pending = false
    private var later: DispatchWorkItem?

    init(button: NSStatusBarButton, store: Store) {
        self.button = button
        self.store = store
        button.imagePosition = .imageLeading
        for n in [DataSpine.didChange, .settingsChanged, AccountPrefs.didChange, ProjectNames.didChange] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.lookSoon() } })
        }
        store.awake.objectWillChange.sink { [weak self] in self?.lookSoon() }.store(in: &bag)
        store.$usage.dropFirst().sink { [weak self] _ in self?.lookSoon() }.store(in: &bag)
        // The menu bar's own light or dark: it goes by the wallpaper, not by the app's theme.
        appearance = button.observe(\.effectiveAppearance) { [weak self] _, _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.look() } } }
        look()
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// Once per turn, after what was announced has happened.
    private func lookSoon() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.pending = false; self?.look() } }
    }

    private func look() {
        let faces = DataSpine.shared?.faces ?? []
        let usage = StartAccount.now(store).flatMap { store.usage[$0.id] }
        let used = usage?.session?.usedWhole
        var marks: [StatusFacts.Mark] = []
        if MenuBarShows.now == .each {
            let lines = PopoverFacts.lines(store)
            marks = StatusFacts.marks(lines)
            again(at: lines.compactMap(\.resets).filter { $0 > Date() }.min())
        } else { again(at: nil) }
        let f = StatusFacts.make(waiting: DataSpine.shared?.wantsYou ?? 0, working: faces.reduce(0) { $0 + ($1.state == .working && !$1.isShell ? 1 : 0) },
                                 shows: .now, used: used, read: usage?.readWords(), marks: marks, awake: store.awake.isOn)
        let dark = button.effectiveAppearance.isDarkArt
        // Only the glowing one and a number that is nearly used up have colours of their own; the others take the menu bar's.
        if let shown, shown.facts == f, shown.dark == dark || !f.hasColours { return }
        shown = (f, dark)
        button.image = Self.image(f, dark: dark)
        button.attributedTitle = Self.title(f)
        button.toolTip = f.tip
        button.setAccessibilityLabel(f.spoken)
    }

    /// Five hours that are over with nobody at work: the number goes without anybody telling it to.
    private func again(at date: Date?) {
        later?.cancel(); later = nil
        guard let date else { return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.look() } }
        later = w
        DispatchQueue.main.asyncAfter(deadline: .now() + date.timeIntervalSinceNow + 1, execute: w)
    }

    static func title(_ f: StatusFacts) -> NSAttributedString {
        f.text.isEmpty ? NSAttributedString() : NSAttributedString(string: " " + f.text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)].merging(f.isOld ? [.foregroundColor: NSColor.secondaryLabelColor] : (f.used ?? 0) >= UsageWarmth.tells ? [.foregroundColor: UsageWarmth.words(f.used ?? 0)] : [:]) { $1 })   // design-lint:allow macOS's menu bar has its own size
    }

    // MARK: The picture

    static let side: CGFloat = 18
    private static let tag = CGSize(width: 11, height: 12), cup: CGFloat = 14, crest: CGFloat = 15

    static func image(_ f: StatusFacts, dark: Bool) -> NSImage {
        let lit = f.hasColours, p = ArtColours.of(dark: dark), ink = lit ? p.ink : CGColor(gray: 0, alpha: 1)
        var w = side
        let tagX = w + 1
        if f.isPreview { w = tagX + tag.width }
        let cupX = w + 4
        if f.awake { w = cupX + cup }
        // They are part of the picture, so that macOS colours them like everything else in the menu bar.
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)   // design-lint:allow macOS's menu bar has its own size
        let marks = f.marks.enumerated().map { i, m in
            let line = MType.make(m.text, font), x = w + (i == 0 ? 6 : 9)
            w = x + crest + 3 + ceil(line.width)
            return (mark: m, line: line, x: x)
        }
        let size = CGSize(width: w, height: side), out = NSImage(size: size)
        for scale in [CGFloat(1), 2] {
            guard let cg = ArtCanvas.image(size, scale: scale, { c in
                var n = f.kind.state.numbers
                n.ink = 1; n.halo = 0
                c.saveGState()
                c.scaleBy(x: side / 16, y: side / 16)
                Lantern.paint(n, .s, Lantern.Paint(ink: ink, needs: p.needs, halo: p.needsSoft), c)
                c.restoreGState()
                if f.isPreview { mark(in: CGRect(origin: CGPoint(x: tagX, y: 3), size: tag), ink, c) }
                if f.awake { Art.paint("cup", in: CGRect(x: cupX, y: (side - cup) / 2, width: cup, height: cup), tint: ink, needs: p.needs, c) }
                for m in marks {
                    c.saveGState()
                    if m.mark.isPale { c.setAlpha(0.6) }
                    c.beginTransparencyLayer(auxiliaryInfo: nil)
                    Crest.paint(m.mark.crest, in: CGRect(x: m.x, y: (side - crest) / 2, width: crest, height: crest), tint: ink, c)
                    let used = m.mark.used ?? 0
                    c.setFillColor(lit && !m.mark.isPale && used >= UsageWarmth.tells ? UsageWarmth.wordColour(used, dark: dark) : ink)
                    c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                    c.textPosition = CGPoint(x: m.x + crest + 3, y: ((side + font.capHeight) / 2).rounded())
                    CTLineDraw(m.line.line, c)
                    c.endTransparencyLayer()
                    c.restoreGState()
                }
            }) else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            rep.size = size
            out.addRepresentation(rep)
        }
        out.isTemplate = !lit
        out.accessibilityDescription = f.spoken
        return out
    }

    /// Luar Preview's: a solid tag with a P cut out of it.
    private static func mark(in r: CGRect, _ ink: CGColor, _ c: CGContext) {
        c.setFillColor(ink)
        c.addPath(CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil))
        c.fillPath()
        let l = MType.make("P", .systemFont(ofSize: 9, weight: .heavy))   // design-lint:allow a letter drawn into an 18 pt picture
        c.saveGState()
        c.setBlendMode(.clear)
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        c.textPosition = CGPoint(x: r.midX - l.width / 2, y: r.midY + 3.2)
        CTLineDraw(l.line, c)
        c.restoreGState()
    }
}
