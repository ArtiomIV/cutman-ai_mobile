/// The fixed `code` of every non-2xx answer (PROTOCOL.md § 9).
///
/// The server may add codes: one this build does not know decodes as
/// `.unknown(raw)` and must be handled like the generic error of its HTTP
/// status (see `APIError.statusClass`).
public enum APIErrorCode: Sendable, Hashable {
    // 401: who is asking is not (or no longer) recognised
    case sessionExpired
    case deviceRevoked
    case deviceUnknown
    case tokenInvalid
    case signatureInvalid
    case challengeExpired
    // 403: recognised, but not allowed
    case notAssigned
    case pairingClosed
    case pairingInvalid
    // 404
    case uploadNotFound
    case pairingNotFound
    case notFound
    // 405
    case methodNotAllowed
    // 408: a request body went 30 s without a byte, or a JSON body was not
    // whole 30 s after the request head (connection closed)
    case requestTimeout
    // 409: the state on the regia does not allow it now
    case noEventOpen
    case eventChanged
    case uploadClosed
    // 413, 415
    case fileTooLarge
    case requestTooLarge
    case formatNotAllowed
    // 422
    case checksumMismatch
    case partOutOfRange
    case partSizeMismatch
    case validationError
    // 5xx
    case internalError
    case notImplemented
    case serverBusy
    case diskFull
    /// A code this build does not know (the raw string as received).
    case unknown(String)

    /// Every code of PROTOCOL.md § 9 with its HTTP status, in the order of
    /// that table.
    public static let known: [(code: APIErrorCode, raw: String, httpStatus: Int)] = [
        (.sessionExpired, "session_expired", 401),
        (.deviceRevoked, "device_revoked", 401),
        (.deviceUnknown, "device_unknown", 401),
        (.tokenInvalid, "token_invalid", 401),
        (.signatureInvalid, "signature_invalid", 401),
        (.challengeExpired, "challenge_expired", 401),
        (.notAssigned, "not_assigned", 403),
        (.pairingClosed, "pairing_closed", 403),
        (.pairingInvalid, "pairing_invalid", 403),
        (.uploadNotFound, "upload_not_found", 404),
        (.pairingNotFound, "pairing_not_found", 404),
        (.notFound, "not_found", 404),
        (.methodNotAllowed, "method_not_allowed", 405),
        (.requestTimeout, "request_timeout", 408),
        (.noEventOpen, "no_event_open", 409),
        (.eventChanged, "event_changed", 409),
        (.uploadClosed, "upload_closed", 409),
        (.fileTooLarge, "file_too_large", 413),
        (.requestTooLarge, "request_too_large", 413),
        (.formatNotAllowed, "format_not_allowed", 415),
        (.checksumMismatch, "checksum_mismatch", 422),
        (.partOutOfRange, "part_out_of_range", 422),
        (.partSizeMismatch, "part_size_mismatch", 422),
        (.validationError, "validation_error", 422),
        (.internalError, "internal_error", 500),
        (.notImplemented, "not_implemented", 501),
        (.serverBusy, "server_busy", 503),
        (.diskFull, "disk_full", 507),
    ]

    public init(rawValue: String) {
        self = Self.known.first { $0.raw == rawValue }?.code ?? .unknown(rawValue)
    }

    public var rawValue: String {
        if case .unknown(let raw) = self { return raw }
        // Every other case is in `known` (a test checks it).
        return Self.known.first { $0.code == self }?.raw ?? ""
    }

    /// The HTTP status the server documents for this code; `nil` for `.unknown`.
    public var documentedHTTPStatus: Int? {
        Self.known.first { $0.code == self }?.httpStatus
    }

    public var isKnown: Bool {
        if case .unknown = self { return false }
        return true
    }
}

extension APIErrorCode: Codable {
    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

extension APIErrorCode: CustomStringConvertible {
    public var description: String { rawValue }
}
