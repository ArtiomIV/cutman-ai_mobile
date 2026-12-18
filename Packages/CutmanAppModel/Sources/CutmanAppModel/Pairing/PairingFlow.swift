import CutmanProtocol
import Foundation
import Observation

/// Where a pairing is (N4, third phone, and its outcomes).
public enum PairingPhase: Sendable, Hashable {
    /// Nothing going on.
    case idle
    /// Looking for the regia at the QR's addresses and sending the request.
    case connecting
    /// The regia has the request: both screens show `matchCode`; the
    /// operator presses «Accetta» before `expiresAt` (2 minutes).
    case waiting(matchCode: String, expiresAt: Date)
    /// Paired. `label` is the evening's label when «Accetta» gave one.
    case accepted(regiaName: String, label: String?)
    case rejected
    case expired
    /// Could not start, or broke off: the sentence says why.
    case failed(String)

    /// Still in progress (the screen offers «Annulla»).
    public var isActive: Bool {
        switch self {
        case .connecting, .waiting: true
        default: false
        }
    }

    /// The outcome's title and sentence, for the end states.
    public var outcome: (title: String, message: String, role: ColorRole)? {
        switch self {
        case .accepted(let name, let label):
            let place = label.map { "Nella serata sei \($0)." } ?? "In regia ti aggiungeranno alla serata."
            return ("Collegato", "Questo telefono è collegato a \(name). \(place)", .delivered)
        case .rejected:
            return ("Rifiutato", "In regia hanno rifiutato questo telefono. Se è un errore, inquadra un QR nuovo.", .stopped)
        case .expired:
            return ("Tempo scaduto", "In regia non hanno premuto «Accetta» in tempo (2 minuti). Inquadra un QR nuovo.", .stopped)
        case .failed(let message):
            return ("Collegamento non riuscito", message, .stopped)
        case .idle, .connecting, .waiting:
            return nil
        }
    }
}

/// The pairing, step by step: request (once), then poll `GET /pairing/{id}`
/// every `pollInterval` until the regia decides. The countdown runs on
/// `expires_at`, but only the regia's `expired` (or a request gone, `404`)
/// ends the wait; a network hiccup while polling just waits for the next poll,
/// until a grace period after `expires_at`.
@MainActor
@Observable
public final class PairingFlow {
    public private(set) var phase: PairingPhase

    @ObservationIgnored private let service: any PairingService
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let grace: TimeInterval
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    /// Called once with the record of an accepted pairing (it is saved and
    /// the session built there).
    @ObservationIgnored public var onAccepted: (@MainActor (PairingRecord) async -> Void)?

    public init(
        service: any PairingService,
        phase: PairingPhase = .idle,
        pollInterval: Duration = .milliseconds(1500),
        grace: TimeInterval = 15,
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.service = service
        self.phase = phase
        self.pollInterval = pollInterval
        self.grace = grace
        self.now = now
        self.sleep = sleep
    }

    /// Starts pairing with a scanned invite (any earlier attempt is dropped).
    public func begin(_ invite: PairingInvite) {
        task?.cancel()
        generation += 1
        let mine = generation
        phase = .connecting
        task = Task { [weak self] in
            await self?.run(invite, generation: mine)
        }
    }

    /// «Annulla»: stops waiting. The request stays on the regia until it
    /// expires; the operator sees it disappear in 2 minutes.
    public func cancel() {
        task?.cancel()
        task = nil
        generation += 1
        phase = .idle
    }

    /// Back to idle after an outcome was shown.
    public func dismiss() {
        guard !phase.isActive else { return }
        phase = .idle
    }

    /// Waits for the running attempt to end (tests).
    public func settle() async {
        await task?.value
    }

    private func isCurrent(_ mine: Int) -> Bool {
        mine == generation && !Task.isCancelled
    }

    private func run(_ invite: PairingInvite, generation mine: Int) async {
        let sent: PairingRequestSent
        do {
            sent = try await service.start(invite)
        } catch {
            let failure = error as? PairingFailure ?? .other("Collegamento non riuscito: riprova con un QR nuovo.")
            if isCurrent(mine) { phase = .failed(failure.message) }
            return
        }
        guard isCurrent(mine) else { return }
        let expiresAt = sent.started.expiresAt
        phase = .waiting(matchCode: sent.started.matchCode, expiresAt: expiresAt)
        while isCurrent(mine) {
            await sleep(pollInterval)
            guard isCurrent(mine) else { return }
            let status: PairingStatusOut
            do {
                status = try await service.status(of: sent, pin: invite.spkiPin)
            } catch {
                guard isCurrent(mine) else { return }
                switch error as? MobileAPIError ?? .transport(.unknown) {
                case .api(let api) where api.code == .pairingNotFound:
                    phase = .expired
                    return
                case .serverIdentityMismatch:
                    phase = .failed(PairingFailure.identityMismatch.message)
                    return
                default:
                    // The Wi-Fi hiccupped: poll again, until well past the end.
                    if now() > expiresAt.addingTimeInterval(grace) {
                        phase = .expired
                        return
                    }
                    continue
                }
            }
            guard isCurrent(mine) else { return }
            switch status.status {
            case .pending:
                if now() > expiresAt.addingTimeInterval(grace) {
                    phase = .expired
                    return
                }
            case .accepted:
                guard let deviceID = status.deviceID, !deviceID.isEmpty else {
                    phase = .failed("La regia ha accettato senza dare un'identità al telefono: aggiorna la regia.")
                    return
                }
                let others = invite.hosts.filter { $0 != sent.endpoint.host }
                let record = PairingRecord(
                    deviceID: deviceID, hosts: [sent.endpoint.host] + others, port: sent.endpoint.port,
                    spkiPin: invite.spkiPin, regiaName: invite.name, pairedAt: now())
                await onAccepted?(record)
                guard mine == generation else { return }
                phase = .accepted(regiaName: invite.name, label: status.label)
                return
            case .rejected:
                phase = .rejected
                return
            case .expired:
                phase = .expired
                return
            }
        }
    }
}
