import AppKit

// Extra DT tokens that DesignTokens.swift doesn't have yet. Kept in their own file so the page builders
// don't collide with whoever edits DesignTokens.swift. Integrator: fold these into DT (State colours) and
// delete this file; the definitions are token definitions, hence the lint allow marks.
extension DT {
    /// A quiet tint of `base` at `alpha`, resolved per appearance (the base is itself a dynamic colour).
    private static func tint(_ base: NSColor, _ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { ap in
            var out = base
            ap.performAsCurrentDrawingAppearance { out = base.withAlphaComponent(alpha) } // design-lint:allow token definition
            return out
        }
    }

    /// Fill behind "added" marks: the git M/A badge, added diff lines. `ok` at 14%.
    static let okWash = look(tint(ok, 0.14), addSoft)
    /// Fill behind "changed" marks: the git modified/renamed badge. `working` at 14%.
    static let workingWash = look(tint(working, 0.14), press)
}
