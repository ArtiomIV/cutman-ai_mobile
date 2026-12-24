import CutmanProtocol
import Foundation

/// The phone and the regia, as «Connessione» and the pill on «Video» tell it.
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

    /// The pill's text on «Connessione».
    public var pillText: String {
        switch self {
        case .off: "Regia non in uso"
        case .notPaired: "Nessuna regia"
        case .checking: "Controllo la regia…"
        case .connected: "Collegato · Wi-Fi"
        case .notInEvening: "Non sei nella serata"
        case .noEvening: "Nessuna serata aperta"
        case .unreachable: "Non raggiungibile"
        case .regiaProblem: "La regia ha un problema"
        case .pairingLost: "Non più collegato"
        case .identityChanged: "Risponde un altro computer"
        }
    }

    /// The pill on «Video»: `CAM2 · Mestre 19/12 · collegato` when all is well.
    public var shortText: String {
        switch self {
        case .connected(let label, let eventName): "\(label) · \(eventName) · collegato"
        default: pillText
        }
    }

    public var role: ColorRole {
        switch self {
        case .connected: .delivered
        case .off, .notPaired, .checking, .noEvening: .neutral
        case .notInEvening, .unreachable, .regiaProblem, .pairingLost, .identityChanged: .stopped
        }
    }

    /// What it means and what to do, for every state but «connected».
    public var explanation: String? {
        switch self {
        case .off, .notPaired, .connected, .checking: nil
        case .notInEvening:
            "Non sei nella serata: in regia devono premere «Aggiungi» su questo telefono. I video restano in coda e partono da soli."
        case .noEvening:
            "In regia non c'è una serata aperta. I video restano in coda e partono quando la aprono."
        case .unreachable:
            "La regia non risponde. Telefono e PC devono stare sulla stessa rete Wi-Fi, e in regia la ricezione dai telefoni deve essere accesa."
        case .regiaProblem:
            "La regia ha risposto con un errore. Riprovo da solo tra poco."
        case .pairingLost:
            "La regia non riconosce più questo telefono. Inquadra un QR nuovo della regia."
        case .identityChanged:
            "All'indirizzo della regia risponde un altro computer: riprovo da solo. Se la regia è cambiata (reinstallata, o un altro PC), inquadra il suo QR."
        }
    }

    /// The paired phone must scan a QR again (the scan is the primary
    /// action). Another computer at the address is not that: the phone
    /// tries again by itself, the scan stays a secondary action.
    public var needsNewQR: Bool {
        self == .pairingLost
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
