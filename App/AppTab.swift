/// The four tabs of the app (ARCHITETTURA § 8). The camera tab arrives with M5.
enum AppTab: String, CaseIterable, Identifiable, Sendable {
    case videos
    case transfers
    case connection
    case settings

    var id: String { rawValue }

    /// Tab label shown to the user.
    var title: String {
        switch self {
        case .videos: "Video"
        case .transfers: "Trasferimenti"
        case .connection: "Connessione"
        case .settings: "Impostazioni"
        }
    }

    /// SF Symbol of the tab.
    var systemImage: String {
        switch self {
        case .videos: "film.stack"
        case .transfers: "arrow.up.circle"
        case .connection: "qrcode.viewfinder"
        case .settings: "gearshape"
        }
    }

    /// What the screen will hold, shown until it is built.
    var summary: String {
        switch self {
        case .videos:
            "Qui sceglierai i video dalla galleria e potrai accendere l'invio automatico."
        case .transfers:
            "Qui vedrai l'avanzamento di ogni video, con pausa, riprova e il motivo di ogni blocco."
        case .connection:
            "Qui collegherai il telefono alla regia inquadrando il codice QR."
        case .settings:
            "Qui troverai la modalità serata, lo spazio occupato e il comando per scollegare il telefono."
        }
    }

    /// Accessibility identifier of the screen content (UI tests). The tab bar
    /// buttons have none: on iOS 26 an identifier set inside `.tabItem` does
    /// not reach the UITabBar button, so UI tests find tabs by their label.
    var screenIdentifier: String { "screen.\(rawValue)" }
}
