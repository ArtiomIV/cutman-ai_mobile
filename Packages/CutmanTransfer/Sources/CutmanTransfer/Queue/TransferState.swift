/// The state of one video in the phone's queue (ARCHITETTURA § 5.4).
///
/// ```
/// toPrepare ─▶ preparing ─▶ queued ─▶ sending ─▶ delivered
///      ▲            │          │  ▲       │
///      └─reprepare──┘          │  └retry──┤
///                              └──────────┴──▶ stopped(reason) ─retry/reprepare─▶ …
/// any state but delivered/cancelled ──cancel──▶ cancelled
/// ```
///
/// Raw values are persisted (SwiftData): never rename them.
public enum TransferState: String, Sendable, Codable, CaseIterable {
    /// «da preparare»: waiting for its parts to be written.
    case toPrepare = "to_prepare"
    /// «in preparazione»: the parts are being written.
    case preparing
    /// «in coda»: parts ready, upload not opened (or to be reopened).
    case queued
    /// «in invio»: upload open on the regia, parts travelling.
    case sending
    /// «consegnato»: the regia said `delivered`. Final.
    case delivered
    /// «fermo»: see the item's `StopReason`.
    case stopped
    /// «annullato». Final.
    case cancelled

    /// The Italian label of the state for the videomaker.
    public var label: String {
        switch self {
        case .toPrepare: "Da preparare"
        case .preparing: "In preparazione"
        case .queued: "In coda"
        case .sending: "In invio"
        case .delivered: "Consegnato"
        case .stopped: "Fermo"
        case .cancelled: "Annullato"
        }
    }

    /// No transition leaves a final state.
    public var isFinal: Bool {
        self == .delivered || self == .cancelled
    }
}

/// What can happen to a queued video.
public enum TransferEvent: Sendable, Hashable {
    /// Start writing the parts.
    case startPreparation
    /// Every part is written and hashed.
    case prepared
    /// `POST /uploads` answered `receiving` or `verifying`: parts may travel.
    case uploadOpened
    /// The regia said `delivered` (at the open, «già ricevuto», or after the check).
    case delivered
    /// Something stopped the item.
    case stop(StopReason)
    /// Try again with the parts on the phone: reopen (resume) the upload.
    case retry
    /// Throw the parts away and write them again (crash mid-preparation, part
    /// size imposed by a resumed upload, failed whole-file check, missing files).
    case reprepare
    /// The videomaker (or the regia) cancelled it.
    case cancel
}

/// A transition the state machine does not allow. Nothing was changed.
public struct IllegalTransition: Error, Sendable, Hashable {
    public let from: TransferState
    public let event: TransferEvent
}

extension TransferState {
    /// The state after `event`, or `IllegalTransition`. Pure: the whole
    /// transition table is here and the tests walk every pair.
    public func applying(_ event: TransferEvent) throws(IllegalTransition) -> TransferState {
        switch (self, event) {
        case (.toPrepare, .startPreparation): return .preparing
        case (.preparing, .prepared): return .queued
        case (.preparing, .reprepare): return .toPrepare
        case (.queued, .uploadOpened): return .sending
        case (.queued, .delivered), (.sending, .delivered): return .delivered
        case (.queued, .reprepare), (.sending, .reprepare), (.stopped, .reprepare): return .toPrepare
        case (.sending, .retry), (.stopped, .retry): return .queued
        case (.toPrepare, .stop), (.preparing, .stop), (.queued, .stop), (.sending, .stop), (.stopped, .stop):
            return .stopped
        case (.toPrepare, .cancel), (.preparing, .cancel), (.queued, .cancel), (.sending, .cancel),
            (.stopped, .cancel):
            return .cancelled
        default:
            throw IllegalTransition(from: self, event: event)
        }
    }
}

/// Why an item is «fermo». Raw values are persisted: never rename them.
public enum StopReason: String, Sendable, Codable, CaseIterable {
    // --- waiting: the condition is on the regia's side and clears by itself;
    //     the queue retries without the videomaker doing anything.
    /// `409 no_event_open`: no evening open on the regia.
    case noEventOpen = "no_event_open"
    /// `403 not_assigned`: the phone is not in the open evening.
    case notAssigned = "not_assigned"
    /// No answer from the regia (Wi-Fi, address, regia off).
    case regiaUnreachable = "regia_unreachable"
    /// `5xx` or `501 not_implemented`: the regia cannot take it now.
    case regiaNotReady = "regia_not_ready"
    /// The upload was opened in another evening than the one open now: the
    /// half-sent file stays in its evening and resumes when that evening is
    /// reopened. Sending it into the new evening is the videomaker's choice
    /// (`TransferCoordinator.resendInCurrentEvening`), never automatic.
    case eventChanged = "event_changed"
    /// The Keychain refused to save the upload token (e.g. before the first
    /// unlock): no part travels without it; the queue tries again later.
    case keychainUnavailable = "keychain_unavailable"

    // --- blocked: the videomaker (or the regia operator) must act.
    /// Not enough free space on the phone for the parts plus 1 GiB.
    case phoneSpaceLow = "phone_space_low"
    /// The original is only in iCloud and must not be downloaded at the venue.
    case originalInICloud = "original_in_icloud"
    /// The original cannot be read (deleted, no original resource).
    case originalUnavailable = "original_unavailable"
    /// Writing the part files failed for another reason than space.
    case phoneStorageError = "phone_storage_error"
    /// `413 file_too_large`: over 20 GB.
    case fileTooLarge = "file_too_large"
    /// `415 format_not_allowed`: not `.mov`, `.mp4`, `.m4v`.
    case formatNotAllowed = "format_not_allowed"
    /// `507 disk_full`: no room on the regia's disk. A wait too (it clears
    /// by itself), but a timed one: the queue tries again on its own after
    /// `TransferConfiguration.diskFullRetryDelays` (30 s, 60 s, then every
    /// 2 min), never sooner; «Riprova» is the manual shortcut. Declared here
    /// only to keep the order of `allCases`.
    case regiaDiskFull = "regia_disk_full"
    /// The regia refused the file (`failed`, e.g. whole-file `checksum_mismatch`)
    /// or a part kept failing: it must be prepared again.
    case uploadFailed = "upload_failed"
    /// The regia cancelled the upload.
    case cancelledByRegia = "cancelled_by_regia"
    /// `401 device_revoked` / `device_unknown`: pair the phone again.
    case pairingLost = "pairing_lost"
    /// The server's TLS key is not the paired one: the regia regenerated it
    /// (scan a new QR) or ANOTHER regia answers at the same address (a
    /// Windows hotspot is always 192.168.137.1). A wait: tried again by
    /// itself, the parts stay.
    case serverIdentityChanged = "server_identity_changed"
    /// Any other refusal (a bug or a newer server): see the message.
    case refused

    /// True when the queue retries by itself once the condition clears.
    public var clearsByItself: Bool {
        switch self {
        case .noEventOpen, .notAssigned, .regiaUnreachable, .regiaNotReady, .eventChanged, .keychainUnavailable,
            .regiaDiskFull, .serverIdentityChanged:
            true
        default: false
        }
    }

    /// True when retrying needs new part files (the old ones are gone or wrong).
    public var needsNewParts: Bool {
        switch self {
        case .uploadFailed, .phoneSpaceLow, .originalInICloud, .originalUnavailable, .phoneStorageError,
            .cancelledByRegia:
            true
        default: false
        }
    }

    /// The Italian sentence shown when the regia gave none.
    public var label: String {
        switch self {
        case .noEventOpen: "In regia non c'è una serata aperta: il video resta in coda."
        case .notAssigned: "Il telefono non è ancora nella serata: la regia deve aggiungerlo."
        case .regiaUnreachable: "La regia non risponde: controlla il Wi-Fi."
        case .regiaNotReady: "La regia non può ricevere adesso: riprovo tra poco."
        case .eventChanged:
            "Serata cambiata: il video riprende quando la regia riapre la sua serata, oppure rimandalo nella serata nuova."
        case .keychainUnavailable: "Il telefono non ha potuto salvare la chiave d'invio: riprovo tra poco."
        case .phoneSpaceLow: "Spazio insufficiente sul telefono."
        case .originalInICloud: "L'originale è su iCloud, non sul telefono."
        case .originalUnavailable: "L'originale non si può leggere."
        case .phoneStorageError: "Errore di scrittura sul telefono."
        case .fileTooLarge: "Il video supera il limite di 20 GB."
        case .formatNotAllowed: "Formato non accettato: solo .mov, .mp4, .m4v."
        case .regiaDiskFull: "Il disco della regia è pieno: riprovo da solo tra poco."
        case .uploadFailed: "La regia ha rifiutato il file: va rimandato."
        case .cancelledByRegia: "La regia ha annullato l'invio."
        case .pairingLost: "Il telefono non è più collegato: inquadra di nuovo il QR."
        case .serverIdentityChanged:
            "All'indirizzo della regia risponde un altro computer: riprovo da solo. Se la regia è cambiata, inquadra il suo QR."
        case .refused: "La regia ha rifiutato l'invio."
        }
    }
}
