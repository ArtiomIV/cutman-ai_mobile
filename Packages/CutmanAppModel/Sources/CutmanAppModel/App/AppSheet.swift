import Foundation

/// What opens over the camera, which is the only screen (ARCHITETTURA § 8).
public enum AppSheet: String, CaseIterable, Identifiable, Sendable {
    case connections
    case transfers
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .connections: String(localized: "Connessioni")
        case .transfers: String(localized: "Invii")
        case .settings: String(localized: "Impostazioni")
        }
    }

    /// Accessibility identifier of the sheet (UI tests).
    public var screenIdentifier: String { "screen.\(rawValue)" }  // not translated: an identifier
}
