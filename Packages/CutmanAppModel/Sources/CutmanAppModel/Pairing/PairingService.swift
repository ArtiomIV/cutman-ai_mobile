import CutmanProtocol
import Foundation

/// A pairing request the regia received: its 4 digits and where it lives.
public struct PairingRequestSent: Sendable, Equatable {
    public let started: PairingStarted
    /// The address that answered (the one the app keeps talking to).
    public let endpoint: MobileEndpoint

    public init(started: PairingStarted, endpoint: MobileEndpoint) {
        self.started = started
        self.endpoint = endpoint
    }
}

/// Why a pairing could not even start. Each case has its Italian sentence.
public enum PairingFailure: Error, Sendable, Equatable {
    /// No address of the QR answered.
    case unreachable
    /// An address answered with another key than the QR's.
    case identityMismatch
    /// An address answered, but it is not a CutManAI regia of this protocol.
    case notARegia
    /// `403 pairing_invalid`: the code is wrong or already used.
    case codeInvalid
    /// `403 pairing_closed`: the regia is not showing a QR now.
    case windowClosed
    /// The phone's key could not be created.
    case keyUnavailable
    /// Anything else, with the regia's sentence when it gave one.
    case other(String)

    public var message: String {
        switch self {
        case .unreachable:
            "La regia non risponde. Telefono e PC devono stare sulla stessa rete Wi-Fi, e in regia la ricezione dai telefoni deve essere accesa."
        case .identityMismatch:
            "All'indirizzo del QR risponde un altro computer. In regia fai comparire un QR nuovo."
        case .notARegia:
            "All'indirizzo del QR non c'è una regia CutManAI compatibile: aggiorna l'app o la regia."
        case .codeInvalid:
            "Questo QR è già stato usato. In regia premi di nuovo «Collega telefono…»."
        case .windowClosed:
            "In regia il QR non è più valido (dura 2 minuti). Fanne comparire uno nuovo."
        case .keyUnavailable:
            "Il telefono non ha potuto creare la sua chiave di sicurezza. Riavvia l'app e riprova."
        case .other(let message): message
        }
    }

    /// The failure of `POST /pairing`.
    public init(_ error: MobileAPIError) {
        switch error {
        case .transport: self = .unreachable
        case .serverIdentityMismatch: self = .identityMismatch
        case .invalidResponse, .invalidArgument: self = .notARegia
        case .api(let api):
            switch api.code {
            case .pairingInvalid: self = .codeInvalid
            case .pairingClosed: self = .windowClosed
            default: self = .other(api.message)
            }
        }
    }
}

/// The phone's side of pairing (PROTOCOL.md § 4).
///
/// Untyped `throws` on purpose: a typed-throws async requirement called
/// through one existential and then another crashed the Swift 6.2 runtime
/// («freed pointer was not the last allocation»). The errors are still
/// exactly these: `start` throws `PairingFailure`, `status` `MobileAPIError`.
public protocol PairingService: Sendable {
    /// Finds the regia at the QR's addresses and sends `POST /pairing` ONCE,
    /// to the first address that is a compatible regia (never repeated, never
    /// to a second address: the code is single-use, § 10). Throws `PairingFailure`.
    func start(_ invite: PairingInvite) async throws -> PairingRequestSent
    /// `GET /pairing/{id}` at the address that took the request. Throws `MobileAPIError`.
    func status(of request: PairingRequestSent, pin: String) async throws -> PairingStatusOut
}

/// What the phone tells the regia about itself.
public struct DeviceDescription: Sendable, Equatable {
    public var name: String
    public var osVersion: String
    public var appVersion: String

    public init(name: String, osVersion: String, appVersion: String) {
        self.name = name
        self.osVersion = osVersion
        self.appVersion = appVersion
    }
}

/// The real pairing, over the pinned client of each address.
public actor LivePairingService: PairingService {
    private let key: any DeviceKey
    private let device: DeviceDescription
    private var clients: [MobileEndpoint: MobileAPIClient] = [:]

    public init(key: any DeviceKey, device: DeviceDescription) {
        self.key = key
        self.device = device
    }

    private func client(_ endpoint: MobileEndpoint, pin: String) -> MobileAPIClient {
        if let client = clients[endpoint] { return client }
        let client = MobileAPIClient(endpoint: endpoint, pin: pin)
        clients[endpoint] = client
        return client
    }

    public func start(_ invite: PairingInvite) async throws -> PairingRequestSent {
        var seen: PairingFailure = .unreachable
        for endpoint in invite.endpoints {
            let api = client(endpoint, pin: invite.spkiPin)
            do {
                let health = try await api.health()
                guard health.isCompatibleRegia else {
                    seen = .notARegia
                    continue
                }
            } catch {
                // This address does not lead to the regia: try the next one.
                if error == .serverIdentityMismatch { seen = .identityMismatch }
                continue
            }
            let request = PairingRequest(
                code: invite.code, deviceName: Self.safeName(device.name), publicKey: key.publicKeyBase64,
                platform: .ios, osVersion: device.osVersion, appVersion: device.appVersion)
            do {
                let started = try await api.startPairing(request)
                return PairingRequestSent(started: started, endpoint: endpoint)
            } catch {
                throw PairingFailure(error)
            }
        }
        throw seen
    }

    public func status(of request: PairingRequestSent, pin: String) async throws -> PairingStatusOut {
        try await client(request.endpoint, pin: pin).pairingStatus(pairingID: request.started.pairingID)
    }

    /// The phone's name without what the regia refuses (control characters,
    /// bidirectional overrides; PROTOCOL.md § 2), at most 64 characters.
    static func safeName(_ name: String) -> String {
        let bidi: Set<UInt32> = [0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069]
        let kept = name.unicodeScalars.filter {
            $0.properties.generalCategory != .control && !bidi.contains($0.value)
        }
        let text = String(String.UnicodeScalarView(kept.prefix(64))).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "iPhone" : text
    }
}
