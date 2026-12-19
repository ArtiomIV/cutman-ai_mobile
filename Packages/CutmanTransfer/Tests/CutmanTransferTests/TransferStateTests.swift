import Testing

@testable import CutmanTransfer

/// Every event, with one stop reason (the reason does not change the state).
let allTransferEvents: [TransferEvent] = [
    .startPreparation, .prepared, .uploadOpened, .delivered, .stop(.noEventOpen), .retry, .reprepare, .cancel,
]

/// The table, written independently of the implementation: (from, event) →
/// to. Every pair NOT listed must be refused.
let allowedTransitions: [TransferState: [TransferEvent: TransferState]] = [
    .toPrepare: [
        .startPreparation: .preparing,
        .stop(.noEventOpen): .stopped,
        .cancel: .cancelled,
    ],
    .preparing: [
        .prepared: .queued,
        .reprepare: .toPrepare,
        .stop(.noEventOpen): .stopped,
        .cancel: .cancelled,
    ],
    .queued: [
        .uploadOpened: .sending,
        .delivered: .delivered,
        .reprepare: .toPrepare,
        .stop(.noEventOpen): .stopped,
        .cancel: .cancelled,
    ],
    .sending: [
        .delivered: .delivered,
        .retry: .queued,
        .reprepare: .toPrepare,
        .stop(.noEventOpen): .stopped,
        .cancel: .cancelled,
    ],
    .stopped: [
        .retry: .queued,
        .reprepare: .toPrepare,
        .stop(.noEventOpen): .stopped,
        .cancel: .cancelled,
    ],
    .delivered: [:],
    .cancelled: [:],
]

struct TransitionPair: CustomTestStringConvertible, Sendable {
    let state: TransferState
    let event: TransferEvent
    var testDescription: String { "\(state.rawValue) + \(event)" }
}

let allTransitionPairs = TransferState.allCases.flatMap { state in allTransferEvents.map { TransitionPair(state: state, event: $0) } }

@Suite("Queue state machine (ARCHITETTURA § 5.4)")
struct TransferStateTests {
    @Test("every (state, event) pair: allowed ones land where the table says, the others are refused",
          arguments: allTransitionPairs)
    func everyPair(_ pair: TransitionPair) {
        let expected = allowedTransitions[pair.state]?[pair.event]
        do {
            let next = try pair.state.applying(pair.event)
            #expect(next == expected, "\(pair.testDescription) went to \(next)")
        } catch {
            #expect(expected == nil, "\(pair.testDescription) was refused")
            #expect(error == IllegalTransition(from: pair.state, event: pair.event))
        }
    }

    @Test("the table covers every state")
    func tableCoversEveryState() {
        #expect(Set(allowedTransitions.keys) == Set(TransferState.allCases))
    }

    @Test("every stop reason stops; the reason does not change the target")
    func everyStopReason() throws {
        for reason in StopReason.allCases {
            for state in [TransferState.toPrepare, .preparing, .queued, .sending, .stopped] {
                #expect(try state.applying(.stop(reason)) == .stopped)
            }
            #expect(throws: IllegalTransition.self) { try TransferState.delivered.applying(.stop(reason)) }
            #expect(throws: IllegalTransition.self) { try TransferState.cancelled.applying(.stop(reason)) }
        }
    }

    @Test("final states: delivered and cancelled, and nothing leaves them")
    func finalStates() {
        #expect(TransferState.allCases.filter(\.isFinal) == [.delivered, .cancelled])
        for event in allTransferEvents {
            #expect(throws: IllegalTransition.self) { try TransferState.delivered.applying(event) }
            #expect(throws: IllegalTransition.self) { try TransferState.cancelled.applying(event) }
        }
    }

    @Test("delivered is reachable only from queued («già ricevuto») and sending")
    func deliveredOnlyFromTheRegia() {
        let sources = TransferState.allCases.filter { (try? $0.applying(.delivered)) == .delivered }
        #expect(Set(sources) == [.queued, .sending])
    }

    @Test("persisted raw values never change")
    func rawValues() {
        #expect(TransferState.allCases.map(\.rawValue) == [
            "to_prepare", "preparing", "queued", "sending", "delivered", "stopped", "cancelled",
        ])
        // Every stop reason, pinned: a rename would strand stored items.
        let pinned: [StopReason: String] = [
            .noEventOpen: "no_event_open", .notAssigned: "not_assigned", .regiaUnreachable: "regia_unreachable",
            .regiaNotReady: "regia_not_ready", .eventChanged: "event_changed",
            .keychainUnavailable: "keychain_unavailable", .phoneSpaceLow: "phone_space_low",
            .originalInICloud: "original_in_icloud", .originalUnavailable: "original_unavailable",
            .phoneStorageError: "phone_storage_error", .fileTooLarge: "file_too_large",
            .formatNotAllowed: "format_not_allowed", .regiaDiskFull: "regia_disk_full", .uploadFailed: "upload_failed",
            .cancelledByRegia: "cancelled_by_regia", .pairingLost: "pairing_lost",
            .serverIdentityChanged: "server_identity_changed", .refused: "refused",
        ]
        #expect(Set(StopReason.allCases) == Set(pinned.keys), "a new reason must be pinned here")
        for reason in StopReason.allCases {
            #expect(reason.rawValue == pinned[reason])
            #expect(StopReason(rawValue: pinned[reason] ?? "") == reason)
        }
    }

    @Test("Italian labels for every state and reason")
    func labels() {
        #expect(TransferState.allCases.map(\.label) == [
            "Da preparare", "In preparazione", "In coda", "In invio", "Consegnato", "Fermo", "Annullato",
        ])
        for reason in StopReason.allCases {
            #expect(!reason.label.isEmpty)
        }
    }

    @Test("only waits on the regia clear by themselves")
    func waits() {
        #expect(Set(StopReason.allCases.filter(\.clearsByItself)) == [
            .noEventOpen, .notAssigned, .regiaUnreachable, .regiaNotReady, .eventChanged, .keychainUnavailable,
            .regiaDiskFull, .serverIdentityChanged,
        ])
        #expect(StopReason.allCases.filter { $0.clearsByItself && $0.needsNewParts }.isEmpty)
    }
}
