/// Every route of `/m/v1` (openapi.json `paths`), with its authentication
/// (PROTOCOL.md § 6). A test checks this list against the contract both ways.
public enum MobileRoute: String, CaseIterable, Sendable {
    case health
    case startPairing
    case pairingStatus
    case challenge
    case openSession
    case me
    /// `DELETE /me` (contract v1.1, PROTOCOL.md § 11): the phone unpairs itself.
    case unpair
    case openUpload
    case putPart
    case uploadStatus
    case cancelUpload

    public enum Auth: Sendable, Equatable {
        /// No `Authorization` header.
        case none
        /// `Bearer <session_token>`.
        case session
        /// `Bearer <upload_token>` of that upload, or the session token.
        case uploadOrSession
    }

    public var method: String {
        switch self {
        case .health, .pairingStatus, .me, .uploadStatus: "GET"
        case .startPairing, .challenge, .openSession, .openUpload: "POST"
        case .putPart: "PUT"
        case .unpair, .cancelUpload: "DELETE"
        }
    }

    /// The path under `ProtocolVersion.basePath`, with openapi.json's
    /// placeholders.
    public var pathTemplate: String {
        switch self {
        case .health: "/health"
        case .startPairing: "/pairing"
        case .pairingStatus: "/pairing/{pairing_id}"
        case .challenge: "/session/challenge"
        case .openSession: "/session"
        case .me, .unpair: "/me"
        case .openUpload: "/uploads"
        case .putPart: "/uploads/{upload_id}/parts/{n}"
        case .uploadStatus, .cancelUpload: "/uploads/{upload_id}"
        }
    }

    public var auth: Auth {
        switch self {
        case .health, .startPairing, .pairingStatus, .challenge, .openSession: .none
        case .me, .unpair, .openUpload, .cancelUpload: .session
        case .putPart, .uploadStatus: .uploadOrSession
        }
    }
}
