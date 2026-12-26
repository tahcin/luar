import AppKit

// What the side panel's pages do with a lot of width (docs/redesign/HANDOVER.md, "Panel, wide"). A page goes by the width
// it really has, whether the panel fills the window or was dragged that far. Below these widths nothing changes.

/// From how wide a page takes its roomy shape, and until how narrow it keeps it. The two differ, so that an edge dragged
/// to and fro just there doesn't turn the page over and over.
struct PanelSpan: Equatable {
    let from: CGFloat, until: CGFloat
    func holds(_ width: CGFloat, _ was: Bool) -> Bool { width >= (was ? until : from) }

    /// The tree and the chosen file beside each other.
    static let files = PanelSpan(from: 780, until: 740)
    /// Overview and Tasks in two columns.
    static let columns = PanelSpan(from: 880, until: 840)
}

/// One thing to do in a moment; asking for another forgets the one before. So arrowing through a list loads the row you
/// stop at and none of those you pass.
@MainActor final class PanelLate {
    private var waiting: DispatchWorkItem?
    private(set) var ran = 0

    var isWaiting: Bool { waiting != nil }
    func ask(after seconds: TimeInterval, _ run: @escaping () -> Void) {
        cancel()
        guard seconds > 0 else { ran += 1; run(); return }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.waiting = nil; self?.ran += 1; run() } }
        waiting = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }
    func cancel() { waiting?.cancel(); waiting = nil }
}
