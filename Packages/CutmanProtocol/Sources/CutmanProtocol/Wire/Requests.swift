import Foundation

// Request bodies of `/m/v1` (openapi.json `components.schemas`). The server
// is strict (PROTOCOL.md § 2): no unknown key, no type coercion, length
// limits. Every field here is required and non-null, so the synthesized
// `Encodable` writes exactly the documented keys.

/// The phone's platform, as `POST /pairing` declares it.
public enum DevicePlatform: String, Codable, Sendable, Equatable, CaseIterable {
    case ios
    case android
}

/// `POST /pairing`: the phone asks to be paired, with the QR's code.
public struct PairingRequest: Codable, Sendable, Equatable {
    /// The one-time code from the QR (`code=`).
    public var code: Secret
    public var deviceName: String
    /// DER SubjectPublicKeyInfo of the phone's P-256 key (91 bytes), standard
    /// base64 with padding.
    public var publicKey: String
    public var platform: DevicePlatform
    public var osVersion: String
    public var appVersion: String

    public init(
        code: Secret,
        deviceName: String,
        publicKey: String,
        platform: DevicePlatform,
        osVersion: String,
        appVersion: String
    ) {
        self.code = code
        self.deviceName = deviceName
        self.publicKey = publicKey
        self.platform = platform
        self.osVersion = osVersion
        self.appVersion = appVersion
    }

    enum CodingKeys: String, CodingKey {
        case code
        case deviceName = "device_name"
        case publicKey = "public_key"
        case platform
        case osVersion = "os_version"
        case appVersion = "app_version"
    }
}

/// `POST /session/challenge`.
public struct ChallengeRequest: Codable, Sendable, Equatable {
    public var deviceID: String

    public init(deviceID: String) {
        self.deviceID = deviceID
    }

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
    }
}

/// `POST /session`: the signed challenge.
public struct SessionRequest: Codable, Sendable, Equatable {
    public var deviceID: String
    public var challengeID: String
    /// DER ECDSA P-256/SHA-256 signature, standard base64 with padding.
    public var signature: String

    public init(deviceID: String, challengeID: String, signature: String) {
        self.deviceID = deviceID
        self.challengeID = challengeID
        self.signature = signature
    }

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case challengeID = "challenge_id"
        case signature
    }
}

/// `POST /uploads`: opens (or resumes) the upload of one recording.
public struct UploadCreate: Codable, Sendable, Equatable {
    public var eventID: String
    /// The phone's stable id of the recording (e.g. the PHAsset localIdentifier).
    public var recordingID: String
    public var originalName: String
    public var size: Int64
    /// SHA-256 of the whole file, lowercase hex.
    public var sha256: String
    public var partSize: Int64
    public var partCount: Int

    public init(
        eventID: String,
        recordingID: String,
        originalName: String,
        size: Int64,
        sha256: String,
        partSize: Int64,
        partCount: Int
    ) {
        self.eventID = eventID
        self.recordingID = recordingID
        self.originalName = originalName
        self.size = size
        self.sha256 = sha256
        self.partSize = partSize
        self.partCount = partCount
    }

    enum CodingKeys: String, CodingKey {
        case eventID = "event_id"
        case recordingID = "recording_id"
        case originalName = "original_name"
        case size
        case sha256
        case partSize = "part_size"
        case partCount = "part_count"
    }
}

extension PairingRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    // `code` is a `Secret` and redacts itself. These three renderings also
    // leave out the public key (not secret, but 120 characters of noise in a
    // log) and keep `dump` and the debugger's mirror in step with them.
    public var description: String {
        "PairingRequest(deviceName: \(deviceName), platform: \(platform.rawValue), code: \(code))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(
            self,
            children: ["deviceName": deviceName, "platform": platform.rawValue, "code": code],
            displayStyle: .struct)
    }
}
