import AppKit

// Where the panel's pages get how a session stands: DataSpine in the app, a stand-in in PanelPreview.
@MainActor enum PanelData {
    struct StandIn {
        var feeds: SessionFeeds
        var face: (UUID) -> SessionFace?
        var forecast: Forecast
        var usage: Usage?
    }
    static var standIn: StandIn?

    static var feeds: SessionFeeds? { standIn?.feeds ?? DataSpine.shared?.feeds }
    static func face(_ id: UUID?) -> SessionFace? { id.flatMap { id in standIn.map { $0.face(id) } ?? DataSpine.shared?.face(id) } }
    static func forecast(_ account: Account) -> Forecast { standIn?.forecast ?? DataSpine.shared?.forecast(account.id) ?? .unknown }
    static func usage(_ account: Account) -> Usage? { standIn.map(\.usage) ?? MainWindowController.existing?.store.usage[account.id] }
}
