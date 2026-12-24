/// What opens over the camera, which is the only screen (ARCHITETTURA § 8).
public enum AppSheet: String, CaseIterable, Identifiable, Sendable {
    case connections
    case transfers
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .connections: "Connessioni"
        case .transfers: "Invii"
        case .settings: "Impostazioni"
        }
    }

    /// Accessibility identifier of the sheet (UI tests).
    public var screenIdentifier: String { "screen.\(rawValue)" }
}
