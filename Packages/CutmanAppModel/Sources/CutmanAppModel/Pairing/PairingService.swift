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

/// Why a pairing could not even start. Each case has its sentence.
public enum PairingFailure: Error, Sendable, Equatable {
    /// `POST /pairing` got no answer (the code may be spent).
    case unreachable
    /// No address of the QR answered `GET /health`: nothing was sent, the
    /// code is unused, so trying again is safe (the hotspot, § 3).
    case noAnswer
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
    /// The key of an earlier pairing is still in the Keychain and could not
    /// be deleted: it is never used again (PROTOCOL.md § 11.2).
    case oldKeyKept
    /// Anything else, with the regia's sentence when it gave one.
    case other(String)

    public var message: String {
        switch self {
        case .unreachable, .noAnswer:
            String(localized: "La regia non risponde. Telefono e PC devono stare sulla stessa rete Wi-Fi, e in regia la ricezione dai telefoni deve essere accesa.")
        case .identityMismatch:
            String(localized: "All'indirizzo del QR risponde un altro computer. In regia fai comparire un QR nuovo.")
        case .notARegia:
            String(localized: "All'indirizzo del QR non c'è una regia CutManAI compatibile: aggiorna l'app o la regia.")
        case .codeInvalid:
            String(localized: "Questo QR è già stato usato. In regia premi di nuovo «Collega telefono…».")
        case .windowClosed:
            String(localized: "In regia il QR non è più valido (dura 2 minuti). Fanne comparire uno nuovo.")
        case .keyUnavailable:
            String(localized: "Il telefono non ha potuto creare la sua chiave di sicurezza. Riavvia l'app e riprova.")
        case .oldKeyKept:
            String(localized: "La chiave del collegamento di prima non si è potuta cancellare e non la riuso. Riavvia il telefono e riprova.")
        case .other(let message): message
        }
    }

    /// `unreachable` when this phone has never reached a regia: most often
    /// iOS's «Rete locale» permission was refused at the first scan, and
    /// every address looks dead.
    public static let localNetworkMessage =
        String(localized: "Consenti «Rete locale» a CutManAI e riprova: Impostazioni › CutManAI › Rete locale. Telefono e PC devono stare sulla stessa rete Wi-Fi.")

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
            default: self = .other(Self.sentence(of: api))
            }
        }
    }

    /// The regia writes in Italian: in English its sentence is shown only for
    /// a code this build does not know.
    private static func sentence(of api: APIError) -> String {
        ScreenLanguage.current == .italian || !api.code.isKnown
            ? api.message : APIError.genericMessage(httpStatus: api.httpStatus)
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
    /// to a second address: the code is single-use, § 10). A result, not
    /// `throws`: awaited a few frames down (the hotspot, T16.22) the
    /// throwing form aborted the Swift 6.2 task allocator too.
    func start(_ invite: PairingInvite) async -> Result<PairingRequestSent, PairingFailure>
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

/// What one address of the regia answered to `GET /health`.
public enum HealthProbe: Sendable, Equatable {
    /// A CutManAI regia of this protocol, with the QR's key.
    case regia
    /// It answered, but it is not a compatible regia.
    case notARegia
    /// It answered with another key than the QR's.
    case identityMismatch
    /// No answer in time.
    case unreachable
}

/// The calls pairing makes at one address. Non-throwing on purpose (results,
/// not `throws`): typed throws through existentials crashed the Swift 6.2
/// runtime (see `PairingService`). `MobileAPIClient` is the live one.
public protocol PairingAPI: Sendable {
    func probe(timeout: TimeInterval) async -> HealthProbe
    func requestPairing(_ request: PairingRequest) async -> Result<PairingStarted, MobileAPIError>
    func status(pairingID: Secret) async -> Result<PairingStatusOut, MobileAPIError>
}

extension MobileAPIClient: PairingAPI {
    public func probe(timeout: TimeInterval) async -> HealthProbe {
        do {
            return try await health(timeout: timeout).isCompatibleRegia ? .regia : .notARegia
        } catch {
            return error == .serverIdentityMismatch ? .identityMismatch : .unreachable
        }
    }

    public func requestPairing(_ request: PairingRequest) async -> Result<PairingStarted, MobileAPIError> {
        do {
            return .success(try await startPairing(request))
        } catch {
            return .failure(error)
        }
    }

    public func status(pairingID: Secret) async -> Result<PairingStatusOut, MobileAPIError> {
        do {
            return .success(try await pairingStatus(pairingID: pairingID))
        } catch {
            return .failure(error)
        }
    }
}

/// Asks every address of a regia at once; the first one that is the regia
/// of the pin wins (a QR lists several addresses, most of them unreachable
/// from a given Wi-Fi: asking them one after the other took minutes).
public enum RegiaProbe {
    public static let timeout: TimeInterval = 3

    /// The first endpoint that answered as the regia, or why none did:
    /// another key beats not-a-regia beats no answer.
    public static func first(
        _ endpoints: [MobileEndpoint], timeout: TimeInterval = RegiaProbe.timeout,
        client: @escaping @Sendable (MobileEndpoint) -> any PairingAPI
    ) async -> Result<MobileEndpoint, PairingFailure> {
        guard !endpoints.isEmpty else { return .failure(.unreachable) }
        return await withTaskGroup(of: (MobileEndpoint, HealthProbe).self) { group in
            for endpoint in endpoints {
                group.addTask { (endpoint, await client(endpoint).probe(timeout: timeout)) }
            }
            var seen: PairingFailure = .unreachable
            for await (endpoint, probe) in group {
                switch probe {
                case .regia:
                    group.cancelAll()
                    return .success(endpoint)
                case .identityMismatch:
                    seen = .identityMismatch
                case .notARegia:
                    if seen != .identityMismatch { seen = .notARegia }
                case .unreachable:
                    break
                }
            }
            return .failure(seen)
        }
    }
}

/// The real pairing, over the pinned client of each address.
public actor LivePairingService: PairingService {
    private struct ClientKey: Hashable {
        let endpoint: MobileEndpoint
        let pin: String
    }

    private let key: any DeviceKey
    private let device: DeviceDescription
    private let makeClient: @Sendable (MobileEndpoint, String) -> any PairingAPI
    private let probeTimeout: TimeInterval
    /// One pinned client per (address, pin): after «Rigenera identità» the
    /// same address has a new pin, and the old client would refuse it.
    private var clients: [ClientKey: any PairingAPI] = [:]

    public init(
        key: any DeviceKey, device: DeviceDescription,
        makeClient: @escaping @Sendable (MobileEndpoint, String) -> any PairingAPI = {
            MobileAPIClient(endpoint: $0, pin: $1)
        },
        probeTimeout: TimeInterval = RegiaProbe.timeout
    ) {
        self.key = key
        self.device = device
        self.makeClient = makeClient
        self.probeTimeout = probeTimeout
    }

    private func client(_ endpoint: MobileEndpoint, pin: String) -> any PairingAPI {
        let id = ClientKey(endpoint: endpoint, pin: pin)
        if let client = clients[id] { return client }
        let client = makeClient(endpoint, pin)
        clients[id] = client
        return client
    }

    public func start(_ invite: PairingInvite) async -> Result<PairingRequestSent, PairingFailure> {
        var byEndpoint: [MobileEndpoint: any PairingAPI] = [:]
        for endpoint in invite.endpoints {
            byEndpoint[endpoint] = client(endpoint, pin: invite.spkiPin)
        }
        let table = byEndpoint
        let found = await RegiaProbe.first(invite.endpoints, timeout: probeTimeout) { endpoint in
            table[endpoint]!
        }
        let endpoint: MobileEndpoint
        switch found {
        case .success(let value): endpoint = value
        case .failure(let failure): return .failure(failure == .unreachable ? .noAnswer : failure)
        }
        let request = PairingRequest(
            code: invite.code, deviceName: Self.safeName(device.name), publicKey: key.publicKeyBase64,
            platform: .ios, osVersion: device.osVersion, appVersion: device.appVersion)
        // Once, to that address only: the code is single-use (§ 10).
        switch await client(endpoint, pin: invite.spkiPin).requestPairing(request) {
        case .success(let started): return .success(PairingRequestSent(started: started, endpoint: endpoint))
        case .failure(let error): return .failure(PairingFailure(error))
        }
    }

    public func status(of request: PairingRequestSent, pin: String) async throws -> PairingStatusOut {
        try await client(request.endpoint, pin: pin).status(pairingID: request.started.pairingID).get()
    }

    /// The phone's name without what the regia refuses (control characters,
    /// bidirectional overrides; PROTOCOL.md § 2), at most 64 characters.
    static func safeName(_ name: String) -> String {
        let bidi: Set<UInt32> = [
            0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069,
        ]
        let kept = name.unicodeScalars.filter {
            $0.properties.generalCategory != .control && !bidi.contains($0.value)
        }
        let text = String(String.UnicodeScalarView(kept.prefix(64))).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "iPhone" : text  // not translated: a name
    }
}
