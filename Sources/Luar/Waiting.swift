import AppKit

/// How long something has been waited for, so that a page never stands empty without a word: for a moment nothing (most answers
/// come sooner), then what it waits for, and after a while that it takes long and what can be done meanwhile.
@MainActor final class Waiting {
    enum Stage: Int { case moment, waits, long }
    private(set) var stage = Stage.moment
    private var due: DispatchWorkItem?
    private var key: String?
    private let onStage: () -> Void
    static let says: TimeInterval = 0.3, isLong: TimeInterval = 5

    init(_ onStage: @escaping () -> Void) { self.onStage = onStage }

    /// Something is waited for. Told again about the same thing it goes on counting.
    func begins(_ what: String = "") {
        guard key != what else { return }
        ends()
        key = what
        next(.waits, after: Self.says)
    }
    func ends() { due?.cancel(); due = nil; key = nil; stage = .moment }

    private func next(_ s: Stage, after: TimeInterval) {
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.key != nil else { return }
                self.due = nil
                self.stage = s
                if s == .waits { self.next(.long, after: Self.isLong - Self.says) }
                self.onStage()
            }
        }
        due = w
        DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: w)
    }
}
