import AppKit

// The side panel's two Git pages, Changes and Pull request, in the look that is on, and the ways in. With Akari on the
// Ship sheet is gone: committing, pushing and opening a pull request happen at the top of these pages.

@MainActor
enum GitPages {
    static func changes() -> SidePanelPage { Look.akari ? ChangesPage() : DiffPage() }
    static func pullRequest() -> SidePanelPage { Look.akari ? PullRequestView() : PullRequestPage() }

    /// Once, when the window is made.
    static func install() {
        guard Look.akari else { return }
        Commands.hooks.ship = { tab, what in commit(tab, what) }
    }

    /// Selects the session, opens Changes and starts there.
    static func commit(_ tab: UUID?, _ what: Commands.Ship) {
        guard let page = open(tab) else { return }
        page.begin(what, for: tab ?? MainWindowController.existing?.tabs.selectedID)
    }

    /// Opens Changes at one file, named from the project's folder or in full.
    static func show(file: String, in tab: UUID? = nil) {
        DiffPage.requestFile = file
        open(tab)?.takeRequest()
    }

    @discardableResult private static func open(_ tab: UUID?) -> ChangesPage? {
        guard let wc = MainWindowController.existing else { return nil }
        if let tab, wc.tabs.selectedID != tab { wc.select(tab) }
        wc.openPanelPage("diff")
        wc.updateInspector()
        return wc.pane.sidePanel.page("diff") as? ChangesPage
    }
}
