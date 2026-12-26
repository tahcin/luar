import Foundation

/// Names of earlier apps, and earlier names of what this one keeps. There are none.
enum OldNames {
    static let exist = false
    static let previewId = "", previewFolder = ""
    static let sessionVariables: [String] = []
    static func carryOver() {}
    static func worktreeIsOurs(_ d: Decoder) -> Bool? { nil }
    static func note(worktreeIsOurs ours: Bool, _ e: Encoder) throws {}
}
