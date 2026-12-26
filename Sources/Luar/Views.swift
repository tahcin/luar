import SwiftUI

private func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight)
}

/// Laid out like macOS Control Center: no panel, just glass tiles floating over the desktop.
struct PopoverView: View {
    @EnvironmentObject var store: Store
    /// Tells the panel how big the content wants to be.
    var onSize: (CGSize) -> Void

    private let spacing: CGFloat = 10
    private var columns: Int { min(2, max(1, store.accounts.count)) }
    private var width: CGFloat { columns == 1 ? 290 : 560 }
    /// Leave room for the menu bar, the summary tile and the footer.
    private var maxGridHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 900
        return max(240, screen - 90)
    }

    var body: some View {
        GlassGroup(spacing: spacing) {
            VStack(spacing: spacing) {
                Summary()
                ScrollView(showsIndicators: false) {
                    cards.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if abs(store.gridHeight - $0) > 0.5 { store.gridHeight = $0 } }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(max(store.gridHeight, 1), maxGridHeight))
            }
            .padding(12)
        }
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Two tiles per row; each row is as tall as its tallest tile.
    private var cards: some View {
        let rows = stride(from: 0, to: store.accounts.count, by: columns).map {
            Array(store.accounts[$0..<min($0 + columns, store.accounts.count)])
        }
        return Grid(horizontalSpacing: spacing, verticalSpacing: spacing) {
            ForEach(rows, id: \.first?.id) { row in
                GridRow(alignment: .top) {
                    ForEach(row) { AccountTile(account: $0) }
                    if row.count < columns { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
                }
            }
        }
    }
}

// MARK: - Summary

/// One slim row: totals, refresh, and a menu for the rarely used actions.
private struct Summary: View {
    @EnvironmentObject var store: Store

    var body: some View {
        HStack(spacing: 8) {
            Text(AppName.shown).font(sans(13, .semibold))
            Text(totals).font(sans(11.5)).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
                .help("\(Fmt.compact(store.total(\.all).total)) all time\n" + Fmt.breakdown(store.total(\.all)))
            Spacer(minLength: 6)
            KeepAwakeButton(awake: store.awake)
            Button { store.refreshAll() } label: {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(spinning ? 360 : 0))
                    .animation(spinning ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default,
                               value: spinning)
            }
            .buttonStyle(IconButton())
            .help("Count the tokens again")
            Button { Actions.showAppMenu(store) } label: { Image(systemName: "ellipsis") }
                .buttonStyle(IconButton())
        }
        .padding(.leading, 16).padding(.trailing, 8).frame(height: 42)
        .tile(radius: 21)
    }

    /// Never animate in the hidden panel.
    private var spinning: Bool { store.refreshing && store.popoverOpen }

    private var totals: String {
        if store.scanningTokens && store.tokens.isEmpty { return "counting…" }
        return "\(Fmt.compact(store.total(\.today).total)) today · \(Fmt.compact(store.total(\.week).total)) this week"
    }
}

/// Keep the Mac awake, lid closed too, so sessions keep working. White when on, like Control Center.
private struct KeepAwakeButton: View {
    @ObservedObject var awake: AwakeController

    var body: some View {
        Button { awake.toggle() } label: {
            Image(systemName: awake.isOn ? "sun.max.fill" : awake.heat == .cutOff ? "thermometer.sun.fill" : "moon.zzz.fill")
                .foregroundStyle(awake.isOn ? Color(hex: 0xE8A33D) : awake.heat == .cutOff ? Color.red : Color.primary)
        }
        .buttonStyle(IconButton(on: awake.isOn))
        .help(help)
    }

    private var help: String {
        if awake.setupNeeded { return "Keep awake needs a one-time setup, see the readme" }
        if awake.isOn {
            let since = awake.onSince.map { " since \(Fmt.time($0))" } ?? ""
            let hot = awake.heat == .warm ? "\nYour Mac is warm. It switches off by itself if it gets too hot." : ""
            return "Keeping your Mac awake, lid closed too\(since). Click to let it sleep.\(hot)"
        }
        if awake.heat == .cutOff { return "Switched off because your Mac got too hot. Click to keep it awake again." }
        return "Keep your Mac awake, even with the lid closed, so sessions keep working"
    }
}

// MARK: - Account tile

private struct AccountTile: View {
    let account: Account
    @EnvironmentObject var store: Store
    @Environment(\.theme) private var t

    var body: some View {
        let usage = store.usage[account.id]
        let sessions = store.sessions[account.id] ?? []
        let pct = usage?.session?.percent
        let stale = usage?.stale ?? true
        let expanded = store.expanded.contains(account.id)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Mascot(palette: account.palette, mood: store.mood(account), level: store.level(account),
                       laptop: store.isBusy(account), size: 72, animated: store.popoverOpen, seed: account.index, interactive: true)
                    .help(moodLine(store.mood(account)))

                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(account.name).font(sans(14, .semibold)).lineLimit(1)
                            .help([account.email, account.tier].filter { !$0.isEmpty }.joined(separator: " · "))
                        Spacer(minLength: 4)
                        if let usage, stale {
                            Text(Fmt.time(usage.fetchedAt))
                                .font(sans(9.5)).foregroundStyle(.tertiary)
                        }
                        Text(pct.map { "\(Int($0))%" } ?? "—")
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .foregroundStyle(stale ? AnyShapeStyle(.secondary) : AnyShapeStyle(t.severity(pct ?? 0)))
                            .monospacedDigit().contentTransition(.numericText())
                    }
                    .help(stale ? usage.map { "Read \(Fmt.ago($0.fetchedAt)). A new number comes with Claude's next answer in a session started here." } ?? "No number yet. It comes with the next session started here."
                                : "Share of the 5-hour limit used")

                    // Reset times tick every 30 s while the popover is open, never while it's hidden.
                    TimelineView(PeriodicWhileOpen(interval: 30, open: store.popoverOpen)) { _ in
                        VStack(spacing: 6) {
                            Meter(label: "5h", help: "5-hour limit",
                                  detail: usage?.session?.resetsAt.map(Fmt.short) ?? "",
                                  percent: pct ?? 0, accent: account.palette.accent)
                            ForEach(usage?.weekly ?? []) { w in
                                Meter(label: "7d", help: w.label,
                                      detail: w.resetsAt.map(Fmt.short) ?? "",
                                      percent: w.percent, accent: account.palette.accent)
                            }
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                Button { withAnimation(.smooth(duration: 0.25)) { store.toggleExpanded(account) } } label: {
                    HStack(spacing: 6) {
                        if sessions.isEmpty {
                            Text("No sessions").foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 3) {
                                ForEach(sessions.prefix(6)) { s in
                                    Circle().fill(s.isBusy ? account.palette.accent : Color.secondary.opacity(0.5))
                                        .frame(width: 6, height: 6)
                                }
                            }
                            Text(summary(sessions)).lineLimit(1)
                            Image(systemName: "chevron.down").font(sans(8.5, .bold)).foregroundStyle(.secondary)
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }
                        Spacer(minLength: 0)
                    }
                    .font(sans(11.5, .medium))
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(Capsule().fill(.primary.opacity(0.07)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(sessions.isEmpty)
                .help(store.tokens[account.id].map { "\(Fmt.compact($0.today.total)) tokens today, \(Fmt.compact($0.all.total)) all time" } ?? "")

                Button {
                    Actions.newSession(account, in: store.recentFolders.first ?? Paths.home.path)
                } label: { Image(systemName: "plus") }
                .buttonStyle(IconButton(on: true))
                .help("New session in \(Fmt.shortPath(store.recentFolders.first ?? Paths.home.path))")

                Button { Actions.showFolderMenu(account, recent: store.recentFolders) } label: { Image(systemName: "folder") }
                    .buttonStyle(IconButton())
                    .help("New session in another folder")
            }

            if expanded && !sessions.isEmpty {
                VStack(spacing: 2) {
                    ForEach(sessions) { s in
                        SessionRow(session: s, accent: account.palette.accent, mochiTab: store.mochiTab(for: s)) { tab in
                            store.closePopover()
                            MainWindowController.shared.present()
                            MainWindowController.shared.select(tab)
                        }
                    }
                }
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tile(radius: 26)
    }

    private func summary(_ s: [RunningSession]) -> String {
        let busy = s.filter(\.isBusy).count, idle = s.count - busy
        return [busy > 0 ? "\(busy) working" : nil, idle > 0 ? "\(idle) idle" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private func moodLine(_ m: Mood) -> String {
        switch m {
        case .happy: return "Rested and ready"
        case .working: return "Busy working"
        case .tired: return "Running low, nearly at the 5-hour limit"
        case .sleeping: return "Out of juice until the limit resets"
        }
    }
}

/// One line: short label, thin Control Center style track, reset time.
private struct Meter: View {
    let label: String
    let help: String
    let detail: String
    let percent: Double
    let accent: Color
    @Environment(\.theme) private var t

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(sans(10, .semibold)).foregroundStyle(.secondary).frame(width: 16, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.16))
                    Capsule()
                        .fill(percent >= 85 ? t.severity(percent) : accent)
                        .frame(width: max(percent > 0 ? 5 : 0, g.size.width * min(1, max(0, percent / 100))))
                }
            }
            .frame(height: 5)
            Text(detail).font(sans(10)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                .frame(minWidth: 30, alignment: .trailing)
        }
        .help("\(help) · \(Int(percent))% used" + (detail.isEmpty ? "" : " · resets \(detail)"))
    }
}

/// A session in the account's list. One running in Mochi's own window is a link to its tab (spec 5.5);
/// others reveal their folder on double-click.
private struct SessionRow: View {
    let session: RunningSession
    let accent: Color
    var mochiTab: UUID?
    var open: (UUID) -> Void = { _ in }
    /// @State is a macro the Command Line Tools can't expand; a tiny observable object does the same.
    @StateObject private var hover = HoverState()
    private var hovering: Bool { hover.on }

    var body: some View {
        let row = HStack(spacing: 7) {
            Circle().fill(session.isBusy ? accent : Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
            Text(session.name).font(sans(11, .medium)).lineLimit(1)
            Spacer(minLength: 6)
            if mochiTab != nil && hovering {
                Image(systemName: "chevron.right").font(sans(9, .bold)).foregroundStyle(.secondary)
            } else {
                Text(Fmt.ago(session.startedAt).replacingOccurrences(of: " ago", with: ""))
                    .font(sans(10.5)).foregroundStyle(.tertiary).monospacedDigit()
            }
        }
        .padding(.horizontal, 10).frame(height: 24)
        .background(Capsule().fill(.primary.opacity(mochiTab != nil && hovering ? 0.1 : 0.05)))
        .contentShape(Capsule())

        if let tab = mochiTab {
            row
                .onHover { if hover.on != $0 { hover.on = $0 } }
                .onTapGesture { open(tab) }
                .help("\(Fmt.shortPath(session.cwd)) · \(session.isBusy ? "working" : "idle")\nClick to open its tab in \(AppName.shown)")
        } else {
            row
                .onTapGesture(count: 2) { Actions.revealInFinder(session.cwd) }
                .help("\(Fmt.shortPath(session.cwd)) · \(session.isBusy ? "working" : "idle")\nDouble-click to show in Finder")
        }
    }
}

private final class HoverState: ObservableObject { @Published var on = false }

/// Every `interval` seconds while the popover is open; a single entry (no wakeups) while it's hidden.
private struct PeriodicWhileOpen: TimelineSchedule {
    let interval: TimeInterval
    let open: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var next: Date? = startDate
        let step = open ? interval : nil
        return AnyIterator {
            guard let current = next else { return nil }
            next = step.map { current.addingTimeInterval($0) }
            return current
        }
    }
}

// MARK: - Styles

/// Off-screen previews can't draw Liquid Glass, so they switch it off.
enum Glass { @MainActor static var enabled = true }

/// A small round button; "on" is white like an enabled Control Center toggle.
private struct IconButton: ButtonStyle {
    var on = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(sans(11, .semibold))
            .foregroundStyle(on ? Color.black : Color.primary)
            .frame(width: 28, height: 28)
            .background(Circle().fill(on ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary.opacity(0.1))))
            .contentShape(Circle())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
    }
}

private struct GlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content
    var body: some View {
        if #available(macOS 26, *), Glass.enabled {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

private extension View {
    /// One Control Center module: Liquid Glass on macOS 26+, frosted material before that.
    @ViewBuilder func tile(radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26, *), Glass.enabled {
            glassEffect(.regular, in: shape)
        } else {
            background(shape.fill(.regularMaterial))
                .overlay(shape.strokeBorder(.white.opacity(0.12)))
        }
    }
}
