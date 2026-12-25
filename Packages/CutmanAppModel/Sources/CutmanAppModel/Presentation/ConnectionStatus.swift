import CutmanProtocol
import Foundation

/// The phone and the regia, as «Connessioni» tells it.
/// Read from `GET /me` (PROTOCOL.md § 7), which is also what makes the phone
/// appear on the regia as «chiede di partecipare».
public enum ConnectionStatus: Sendable, Hashable {
    /// «Usa la regia» is off: nobody is asked.
    case off
    /// No pairing on this phone.
    case notPaired
    /// Paired; the first `/me` has not answered yet.
    case checking
    /// In the open evening, with its label there.
    case connected(label: String, eventName: String)
    /// The regia has an evening open but this phone is not in it: the
    /// operator must press «Aggiungi» (the app cannot join by itself).
    case notInEvening(eventName: String)
    /// No evening open on the regia: videos wait in the queue.
    case noEvening
    /// No answer from the regia (Wi-Fi, address, regia off, reception off).
    case unreachable
    /// The regia answers but has a problem (5xx, busy).
    case regiaProblem
    /// The regia does not know this phone any more (revoked, forgotten, or
    /// its key does not match): pair again.
    case pairingLost
    /// The server's TLS key is not the paired one: another computer at the
    /// regia's address (often for a while). The phone tries again by
    /// itself; a new QR only if the regia really changed.
    case identityChanged

    /// The status `GET /me` gives (an error included).
    public init(me result: Result<MeOut, MobileAPIError>) {
        switch result {
        case .success(let me):
            guard let event = me.event else {
                self = .noEvening
                return
            }
            if me.assigned {
                // `assigned` always comes with a label (PROTOCOL.md § 7).
                self = .connected(label: me.label ?? "—", eventName: event.name)
            } else {
                self = .notInEvening(eventName: event.name)
            }
        case .failure(let error):
            switch error {
            case .transport: self = .unreachable
            case .serverIdentityMismatch: self = .identityChanged
            case .invalidResponse, .invalidArgument: self = .regiaProblem
            case .api(let api):
                switch api.code {
                case .deviceRevoked, .deviceUnknown, .signatureInvalid: self = .pairingLost
                case .requestTimeout: self = .unreachable
                default: self = .regiaProblem
                }
            }
        }
    }

    /// In large, under the drawing of «Connessioni».
    public var headline: String {
        switch self {
        case .off: String(localized: "Solo camera")
        case .notPaired: String(localized: "Nessuna regia")
        case .checking, .unreachable: String(localized: "Cerco la regia")
        case .connected: String(localized: "Collegata")
        case .notInEvening: String(localized: "Non sei nella serata")
        case .noEvening: String(localized: "Nessuna serata aperta")
        case .regiaProblem: String(localized: "La regia ha un problema")
        case .pairingLost: String(localized: "Telefono scollegato dalla regia")
        case .identityChanged: String(localized: "Risponde un altro computer")
        }
    }

    public var role: ColorRole {
        switch self {
        case .connected: .delivered
        case .off, .notPaired, .checking, .noEvening: .neutral
        case .notInEvening, .unreachable, .regiaProblem, .pairingLost, .identityChanged: .stopped
        }
    }

    /// What it means and what to do.
    public var detail: String {
        switch self {
        case .off: String(localized: "I video restano nella galleria.")
        case .notPaired:
            String(localized: "In regia premi «Telefoni» › «Collega telefono…» e inquadra il QR. Telefono e PC sulla stessa rete Wi-Fi.")
        case .checking: String(localized: "Intanto puoi registrare.")
        case .connected(let label, let event): String(localized: "Sei \(label) · \(event)")
        case .notInEvening(let event):
            String(localized: "\(event): in regia devono premere «Aggiungi». I video aspettano in coda.")
        case .noEvening: String(localized: "I video aspettano in coda e partono quando la aprono.")
        case .unreachable:
            String(localized: "Intanto puoi registrare. Telefono e PC sulla stessa rete Wi-Fi, e in regia la ricezione dai telefoni accesa.")
        case .regiaProblem: String(localized: "Ha risposto con un errore. Riprovo da solo.")
        case .pairingLost: String(localized: "Non lo riconosce più: inquadra un QR nuovo.")
        case .identityChanged:
            String(localized: "All'indirizzo della regia c'è un altro PC: riprovo da solo. Se la regia è cambiata, inquadra il suo QR.")
        }
    }

    /// The scan is what to do now. Another computer at the address is not
    /// that: the phone tries again by itself.
    public var needsQR: Bool {
        self == .notPaired || self == .pairingLost
    }

    public var label: String? {
        if case .connected(let label, _) = self { return label }
        return nil
    }

    /// The open evening, when the regia said which.
    public var eventName: String? {
        switch self {
        case .connected(_, let name), .notInEvening(let name): name
        default: nil
        }
    }
}
