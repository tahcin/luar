import Foundation

/// Taking over from an earlier app. There is none.
@MainActor
enum MoveFromMochi {
    static func atStart() {}
    static func afterLaunch() {}
    static func keepWhatTheyHad() {}
    nonisolated static var helperSockets: [String] { [] }
}
