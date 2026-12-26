import AppKit

// The seam between the window and what stands in it (package 6; docs/redesign/WAVE-B.md, "Interfaces").
//
//   SheetFrame (SheetFrame.swift)   the desk, the sidebar, the sheet of paper, the panel's paper; who gets how much room
//   TerminalStage (package 7)       fills the sheet with one to four panes; says what fits (`room`)
//   SidePanelController (10)        fills the panel's paper
//   StagePage (package 8)           Home and a project's page: fills the sheet instead of the panes
//
// The frame sets frames, never constraints, and every change goes the same way: it asks `stage.room(ask)`, gives
// everything its final frame in one go while the terminals keep their grid, lets layers glide there from where they
// were, and lets go of the grid when the last glide ends. So one fold, split or panel change is one reflow.

// MARK: - How much room there is

/// What the window knows when it asks how everything fits (`room` in the prototype's app.js). In points.
struct RoomAsk: Equatable {
    /// The window's content.
    var window: NSSize
    /// The person folded the sidebar. Not: it is folded because the panes need the room.
    var folded = false
    /// They unfolded it by hand, so it stays.
    var sideAsked = false
    /// The sidebar's width when it isn't folded.
    var sideWidth: CGFloat
    /// They want the side panel, and whether they opened it by hand just now, so it gets its room.
    var panelWanted = false
    var panelAsked = false
    /// The width it would like.
    var panelWidth: CGFloat
    /// The session in the focused pane is a shell: it has no panel. It waits for an answer: in a small window that comes first.
    var isShell = false
    var wantsYou = false

    static let rail: CGFloat = 76
    static let gap: CGFloat = 8
    static let smallWindow: CGFloat = 1080
    static let sideMin: CGFloat = 264
    static let sideMax: CGFloat = 360

    var isSmall: Bool { window.width < Self.smallWindow }
    /// What the sheet and the panel share.
    func inner(folded: Bool) -> CGFloat { window.width - (folded ? Self.rail : sideWidth) - Self.gap }
    /// The sheet's height.
    var height: CGFloat { window.height - Self.gap * 2 }
}

/// What fits. Worked out from the grid every time, never kept.
struct StageRoom: Equatable {
    /// The panel stands beside the sheet.
    var panel = false
    /// The sidebar folds to make room (never set when the person folded it themselves).
    var tuck = false
    /// Only the pane you are in stays; the others return when there is room.
    var solo = false
    /// The window is too narrow for the panel beside a pane: opened by hand it stands instead of them, as if it filled the window.
    var covers = false
    var panelWidth: CGFloat = 0
}

// MARK: - Pages on the sheet

/// What stands on the sheet instead of the panes.
enum StagePlace: Equatable {
    case home(project: String?)
    case project(String)
}

/// A page on the sheet (package 8). The frame puts `view` on the paper, at its size, with nothing around it; it must keep
/// clear of the paper's round corners (16) itself, because nothing is clipped.
///
/// While the sidebar is folded, the button that brings it back stands in the sheet's top left corner on every page
///. The frame draws it, over the page, so no page can forget it: a page only keeps that corner free.
@MainActor
protocol StagePage: AnyObject {
    var view: NSView { get }
    var place: StagePlace { get }
    /// The window's title, and Back's name.
    var title: String { get }
    /// On the sheet and seen, or not: watch nothing while false.
    func setVisible(_ visible: Bool)
    /// Asked for again while it is there, with another project filled in.
    func show(_ place: StagePlace)
    /// Its prompt box takes the keyboard; false when there is none.
    func focusFirst() -> Bool
    /// It was asked for while it is there already: the caret goes into its box, and the box says "here".
    func answer()
    /// The unfold button came into `StageCorner.rect` or left it: whatever the page has in its top row starts at
    /// `StageCorner.after` then.
    func cornerTaken(_ taken: Bool)
}

extension StagePage { func answer() { _ = focusFirst() } }

/// Where the button stands that unfolds the sidebar: the same place and size in a session's header and on every page.
/// From the sheet's top left, y down.
@MainActor
enum StageCorner {
    static var rect: NSRect {
        let z = DT.Size.iconButton
        return NSRect(x: PaneMeasure.side, y: (PaneMeasure.head / 2 - z / 2).rounded(), width: z, height: z)
    }
    static var after: CGFloat { rect.maxX + DT.Space.s12 }
    /// Its middle in the sidebar beside it: there the button that folds comes to stand.
    static var besideRail: NSPoint { NSPoint(x: RoomAsk.rail + rect.midX, y: RoomAsk.gap + rect.midY) }
    /// While the sidebar folds or unfolds: how far the button that did it has to go, and which way. The one in the sidebar and
    /// the one on the sheet are then in one place of the window all the time, and the sheet's edge passes over them.
    static var trip: (by: CGSize, folds: Bool)?
}

extension StageCorner {
    /// The button on the sheet takes the way of the one in the sidebar. `riding`: how far what it lies in still is from its
    /// place, because it goes with the sheet's edge; `sheet`: how far that edge is. Unfolding, it has no place any more and goes
    /// at the end.
    static func travel(_ b: NSView, riding: CGFloat, sheet: CGFloat, over time: TimeInterval, key: String, gone: @escaping () -> Void) {
        guard let l = b.layer else { return }
        for p in ["position.x", "position.y"] { l.removeAnimation(forKey: "corner.stay" + p) }
        guard let trip else { MMotion.shift(l, "position.x", by: riding == 0 ? sheet : 0, over: time, key: key); return }
        l.removeAnimation(forKey: MMotion.opacityKey)
        let by = trip.folds ? CGSize(width: -trip.by.width, height: -trip.by.height) : trip.by
        MMotion.shift(l, "position.x", by: by.width - riding, over: time, key: key)
        MMotion.shift(l, "position.y", by: by.height, over: time, key: key)
        guard !trip.folds else { return }
        // its place is on the sheet, which has gone on: it stays behind, where the sidebar's own stands
        for (path, d) in [("position.x", sheet - trip.by.width), ("position.y", -trip.by.height)] {
            MMotion.run(l, path, from: Double(d), to: Double(d), duration: time, additive: true, hold: true, key: "corner.stay" + path)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + time) { MainActor.assumeIsolated { gone() } }
    }
}

/// Who makes the pages. Until package 8 sets this, Home is the empty state and a project opens its sheet.
@MainActor
enum StagePages {
    static var make: ((StagePlace) -> StagePage?)? { didSet { MainWindowController.existing?.pagesArrived() } }
}
