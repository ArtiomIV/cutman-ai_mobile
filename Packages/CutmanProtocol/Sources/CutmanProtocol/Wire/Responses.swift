import Foundation

// Response bodies of `/m/v1` (openapi.json `components.schemas`).
//
// - Unknown keys are ignored: within protocol v1 the server may add keys.
// - A nullable field is ALWAYS present in the server's JSON (as `null`):
//   these models decode it with `decode(T?.self, …)`, which fails when the
//   key is missing, and encode it as an explicit `null`. The synthesized
//   Codable would instead accept a missing key and omit `nil` on encode.
// - Enum values come from openapi.json, not only from the fixtures.

/// Status of a pairing request (`GET /pairing/{pairing_id}`).
public enum PairingStatus: String, Codable, Sendable, Equatable, CaseIterable {
    case pending
    case accepted
    case rejected
    case expired
}

/// Status of an upload on the regia (PROTOCOL.md § 8).
public enum UploadStatus: String, Codable, Sendable, Equatable, CaseIterable {
    /// Parts are missing.
    case receiving
    /// All parts are in; the regia is checking the whole file.
    case verifying
    /// The file is in the regia's evening: only now is the video "consegnato".
    case delivered
    /// See `UploadStatusOut.reason`; open a new upload of the same recording.
    case failed
    /// Cancelled by the phone or by the regia.
    case cancelled

    /// No further change will happen to the upload.
    public var isFinal: Bool {
        switch self {
        case .delivered, .failed, .cancelled: true
        case .receiving, .verifying: false
        }
    }
}

/// `GET /health`: is this a CutManAI regia, which protocol does it speak.
public struct HealthOut: Codable, Sendable, Equatable {
    public var service: String
    public var protocolVersions: [Int]
    public var serverVersion: String

    public init(service: String, protocolVersions: [Int], serverVersion: String) {
        self.service = service
        self.protocolVersions = protocolVersions
        self.serverVersion = serverVersion
    }

    /// PROTOCOL.md § 1: a regia the app can talk to answers `service ==
    /// "cutman"` with this build's protocol version in `protocol_versions`.
    public var isCompatibleRegia: Bool {
        service == "cutman" && protocolVersions.contains(ProtocolVersion.current)
    }

    enum CodingKeys: String, CodingKey {
        case service
        case protocolVersions = "protocol_versions"
        case serverVersion = "server_version"
    }
}

/// `POST /pairing`, 202: the request waits for the regia's «Accetta».
public struct PairingStarted: Codable, Sendable, Equatable {
    /// Secret handle of the request: whoever holds it can poll it.
    public var pairingID: Secret
    /// 4 digits the phone shows; the regia shows the same before accepting.
    public var matchCode: String
    public var status: PairingStatus
    public var expiresAt: Date

    public init(pairingID: Secret, matchCode: String, status: PairingStatus, expiresAt: Date) {
        self.pairingID = pairingID
        self.matchCode = matchCode
        self.status = status
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case pairingID = "pairing_id"
        case matchCode = "match_code"
        case status
        case expiresAt = "expires_at"
    }
}

/// `GET /pairing/{pairing_id}`.
public struct PairingStatusOut: Codable, Sendable, Equatable {
    public var status: PairingStatus
    /// Set only when `accepted`.
    public var deviceID: String?
    /// Only when `accepted`: the label in the evening open on the regia, or
    /// `nil` (no evening open, or no label chosen yet). Display only; the
    /// current label is always the one of `GET /me` (PROTOCOL.md § 4, § 7).
    public var label: String?

    public init(status: PairingStatus, deviceID: String?, label: String?) {
        self.status = status
        self.deviceID = deviceID
        self.label = label
    }

    enum CodingKeys: String, CodingKey {
        case status
        case deviceID = "device_id"
        case label
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(PairingStatus.self, forKey: .status)
        deviceID = try c.decode(String?.self, forKey: .deviceID)
        label = try c.decode(String?.self, forKey: .label)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status, forKey: .status)
        try c.encode(deviceID, forKey: .deviceID)
        try c.encode(label, forKey: .label)
    }
}

/// `POST /session/challenge`: the nonce to sign, valid 60 seconds, once.
public struct ChallengeOut: Codable, Sendable, Equatable {
    /// Opaque (PROTOCOL.md § 2): never checked, sent back as it came.
    public var challengeID: String
    /// 32 bytes that look random (the regia derives them), standard base64
    /// with padding.
    public var nonce: String
    public var expiresAt: Date

    public init(challengeID: String, nonce: String, expiresAt: Date) {
        self.challengeID = challengeID
        self.nonce = nonce
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case challengeID = "challenge_id"
        case nonce
        case expiresAt = "expires_at"
    }
}

/// `POST /session`: the session token (at most 16 hours).
public struct SessionOut: Codable, Sendable, Equatable {
    public var sessionToken: Secret
    public var expiresAt: Date

    public init(sessionToken: Secret, expiresAt: Date) {
        self.sessionToken = sessionToken
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case sessionToken = "session_token"
        case expiresAt = "expires_at"
    }
}

/// The evening open on the regia (`GET /me`).
public struct EventRef: Codable, Sendable, Equatable {
    /// Opaque: send it back in `POST /uploads`.
    public var eventID: String
    public var name: String

    public init(eventID: String, name: String) {
        self.eventID = eventID
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case eventID = "event_id"
        case name
    }
}

/// `GET /me`: who this phone is for the regia, and the evening open now.
public struct MeOut: Codable, Sendable, Equatable {
    public var deviceID: String
    public var deviceName: String
    /// The phone's label in the open evening (e.g. `CAM2`); `nil` when the
    /// phone is not in it. Chosen and checked by the regia (PROTOCOL.md § 7):
    /// the app only shows it, as it is, and never builds a name or a path
    /// from it.
    public var label: String?
    /// True when the phone is in the open evening.
    public var assigned: Bool
    /// `nil` when no evening is open on the regia.
    public var event: EventRef?

    public init(deviceID: String, deviceName: String, label: String?, assigned: Bool, event: EventRef?) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.label = label
        self.assigned = assigned
        self.event = event
    }

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case deviceName = "device_name"
        case label
        case assigned
        case event
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try c.decode(String.self, forKey: .deviceID)
        deviceName = try c.decode(String.self, forKey: .deviceName)
        label = try c.decode(String?.self, forKey: .label)
        assigned = try c.decode(Bool.self, forKey: .assigned)
        event = try c.decode(EventRef?.self, forKey: .event)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(deviceID, forKey: .deviceID)
        try c.encode(deviceName, forKey: .deviceName)
        try c.encode(label, forKey: .label)
        try c.encode(assigned, forKey: .assigned)
        try c.encode(event, forKey: .event)
    }
}

/// `POST /uploads`: 201 for a new upload, 200 for a resume or for a recording
/// already delivered.
public struct UploadOpened: Codable, Sendable, Equatable {
    public var uploadID: String
    /// Bearer for THIS upload's parts; a fresh one on every open or resume;
    /// `nil` when `delivered`.
    public var uploadToken: Secret?
    /// `receiving`, `verifying` or `delivered` (openapi.json).
    public var status: UploadStatus
    /// On a resume, the ORIGINAL part size: always use this one.
    public var partSize: Int64
    public var partCount: Int
    /// 0-based indexes of the parts already verified, ascending.
    public var receivedParts: [Int]

    public init(
        uploadID: String,
        uploadToken: Secret?,
        status: UploadStatus,
        partSize: Int64,
        partCount: Int,
        receivedParts: [Int]
    ) {
        self.uploadID = uploadID
        self.uploadToken = uploadToken
        self.status = status
        self.partSize = partSize
        self.partCount = partCount
        self.receivedParts = receivedParts
    }

    enum CodingKeys: String, CodingKey {
        case uploadID = "upload_id"
        case uploadToken = "upload_token"
        case status
        case partSize = "part_size"
        case partCount = "part_count"
        case receivedParts = "received_parts"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uploadID = try c.decode(String.self, forKey: .uploadID)
        uploadToken = try c.decode(Secret?.self, forKey: .uploadToken)
        status = try c.decode(UploadStatus.self, forKey: .status)
        partSize = try c.decode(Int64.self, forKey: .partSize)
        partCount = try c.decode(Int.self, forKey: .partCount)
        receivedParts = try c.decode([Int].self, forKey: .receivedParts)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(uploadID, forKey: .uploadID)
        try c.encode(uploadToken, forKey: .uploadToken)
        try c.encode(status, forKey: .status)
        try c.encode(partSize, forKey: .partSize)
        try c.encode(partCount, forKey: .partCount)
        try c.encode(receivedParts, forKey: .receivedParts)
    }
}

/// `PUT /uploads/{upload_id}/parts/{n}`: the part is verified and stored.
public struct PartReceived: Codable, Sendable, Equatable {
    public var uploadID: String
    public var part: Int
    public var status: UploadStatus
    public var receivedCount: Int
    public var partCount: Int

    public init(uploadID: String, part: Int, status: UploadStatus, receivedCount: Int, partCount: Int) {
        self.uploadID = uploadID
        self.part = part
        self.status = status
        self.receivedCount = receivedCount
        self.partCount = partCount
    }

    enum CodingKeys: String, CodingKey {
        case uploadID = "upload_id"
        case part
        case status
        case receivedCount = "received_count"
        case partCount = "part_count"
    }
}

/// `GET /uploads/{upload_id}`.
public struct UploadStatusOut: Codable, Sendable, Equatable {
    public var uploadID: String
    public var status: UploadStatus
    public var partCount: Int
    public var receivedParts: [Int]
    /// When `failed`: the error code of the cause (e.g. `checksum_mismatch`).
    public var reason: APIErrorCode?

    public init(uploadID: String, status: UploadStatus, partCount: Int, receivedParts: [Int], reason: APIErrorCode?) {
        self.uploadID = uploadID
        self.status = status
        self.partCount = partCount
        self.receivedParts = receivedParts
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey {
        case uploadID = "upload_id"
        case status
        case partCount = "part_count"
        case receivedParts = "received_parts"
        case reason
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uploadID = try c.decode(String.self, forKey: .uploadID)
        status = try c.decode(UploadStatus.self, forKey: .status)
        partCount = try c.decode(Int.self, forKey: .partCount)
        receivedParts = try c.decode([Int].self, forKey: .receivedParts)
        reason = try c.decode(APIErrorCode?.self, forKey: .reason)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(uploadID, forKey: .uploadID)
        try c.encode(status, forKey: .status)
        try c.encode(partCount, forKey: .partCount)
        try c.encode(receivedParts, forKey: .receivedParts)
        try c.encode(reason, forKey: .reason)
    }
}

/// `status` of `DELETE /me`: the one value the contract defines (`const`).
public enum UnpairStatus: String, Codable, Sendable, Equatable, CaseIterable {
    case revoked
}

/// `DELETE /me` (contract v1.1, PROTOCOL.md § 11): the phone unpaired itself;
/// the regia revoked it, as its own «Scollega» does.
public struct Unpaired: Codable, Sendable, Equatable {
    public var deviceID: String
    public var status: UnpairStatus

    public init(deviceID: String, status: UnpairStatus) {
        self.deviceID = deviceID
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case status
    }
}

/// `DELETE /uploads/{upload_id}`.
public struct UploadCancelled: Codable, Sendable, Equatable {
    public var uploadID: String
    public var status: UploadStatus

    public init(uploadID: String, status: UploadStatus) {
        self.uploadID = uploadID
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case uploadID = "upload_id"
        case status
    }
}
