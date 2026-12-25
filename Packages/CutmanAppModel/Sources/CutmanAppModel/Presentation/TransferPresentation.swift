import CutmanProtocol
import CutmanTransfer
import Foundation

/// Where a video is, as the videomaker sees it. Derived from the queue's
/// `TransferItem`: «in verifica» is not a queue state but a `sending` item
/// whose parts the regia has all confirmed (it is checking the whole file);
/// «aspetta la sua serata» is a stop for `event_changed`, shown apart
/// because nothing is wrong with it.
public enum TransferPhase: Sendable, Hashable {
    case toPrepare
    case preparing
    case queued
    /// `progress` 0...1: bytes of the parts the regia confirmed.
    case sending(progress: Double)
    case verifying
    case delivered(alreadyReceived: Bool)
    /// Opened in another evening: waits there with its parts.
    case waitingForItsEvening(eventID: String?)
    case stopped(StopReason)
    case cancelled

    /// `isHeld`: the regia is not in use. What goes on by itself later is «in
    /// coda», wherever it had got to.
    public init(_ item: TransferItem, isHeld: Bool = false) {
        switch item.state {
        case .preparing where isHeld, .sending where isHeld: self = .queued
        case .stopped where isHeld && item.stopReason != .eventChanged && item.stopReason?.clearsByItself == true:
            self = .queued
        case .toPrepare: self = .toPrepare
        case .preparing: self = .preparing
        case .queued: self = .queued
        case .sending:
            if item.plan != nil, item.missingParts.isEmpty {
                self = .verifying
            } else {
                self = .sending(progress: item.progress)
            }
        case .delivered: self = .delivered(alreadyReceived: item.alreadyReceived)
        case .cancelled: self = .cancelled
        case .stopped:
            let reason = item.stopReason ?? .refused
            self = reason == .eventChanged ? .waitingForItsEvening(eventID: item.eventID) : .stopped(reason)
        }
    }
}

/// What the videomaker can do on a row.
public enum TransferAction: String, Sendable, Hashable, CaseIterable {
    /// «Riprova»: send again now (the queue may also do it by itself).
    case retry
    /// «Manda in questa serata»: a video started in another evening goes
    /// into the one open now (the half upload stays in its evening).
    case resendHere
    /// «Togli»: out of the queue and off the list (cancelled on the regia
    /// when an upload is open). The video stays in the library.
    case remove

    public var title: String {
        switch self {
        case .retry: String(localized: "Riprova")
        case .resendHere: String(localized: "Manda in questa serata")
        case .remove: String(localized: "Togli")
        }
    }
}

/// A stop as the screens tell it: what happened, what to do, whether the
/// queue tries again by itself, which buttons apply.
public struct StopPresentation: Sendable, Hashable {
    /// «Fermo: …», short, on the row.
    public let headline: String
    /// What to do, or what will happen, in one or two sentences.
    public let advice: String
    public let retriesByItself: Bool
    public let actions: [TransferAction]

    /// `regiaCode` and `regiaMessage`: what the regia said, as saved with the
    /// item. A code this build knows is told in the phone's language; without
    /// one (an item stopped by an earlier version, a newer regia) the saved
    /// sentence is shown as it is.
    public init(_ reason: StopReason, regiaCode: APIErrorCode? = nil, regiaMessage: String? = nil) {
        let regiaMessage = regiaCode?.sentence ?? regiaMessage
        retriesByItself = reason.clearsByItself
        switch reason {
        case .noEventOpen:
            headline = String(localized: "Fermo: nessuna serata aperta")
            advice = String(localized: "In regia non c'è una serata aperta. Riparte da solo quando la aprono.")
            actions = [.remove]
        case .notAssigned:
            headline = String(localized: "Fermo: non sei nella serata")
            advice = String(localized: "In regia devono premere «Aggiungi» su questo telefono. Riparte da solo.")
            actions = [.remove]
        case .regiaUnreachable:
            headline = String(localized: "Fermo: la regia non risponde")
            advice = String(localized: "Telefono e PC devono stare sulla stessa rete Wi-Fi. Riparte da solo.")
            actions = [.retry, .remove]
        case .regiaNotReady:
            headline = String(localized: "Fermo: la regia è occupata")
            advice = String(localized: "La regia non può ricevere adesso. Riparte da solo tra poco.")
            actions = [.retry, .remove]
        case .eventChanged:
            headline = String(localized: "Aspetta la sua serata")
            advice = String(localized: "È stato iniziato in un'altra serata. Riparte quando la riaprono, o mandalo in questa.")
            actions = [.resendHere, .remove]
        case .keychainUnavailable:
            headline = String(localized: "Fermo: telefono bloccato")
            advice = String(localized: "Il telefono non ha potuto salvare la chiave d'invio. Sbloccalo: riparte da solo.")
            actions = [.retry, .remove]
        case .regiaDiskFull:
            headline = String(localized: "Fermo: la regia ha poco spazio")
            advice = String(localized: "In regia devono liberare spazio sul disco. Riprovo da solo ogni pochi minuti.")
            actions = [.retry, .remove]
        case .phoneSpaceLow:
            headline = String(localized: "Fermo: poco spazio sul telefono")
            advice = String(localized: "Serve lo spazio del video più 1 GB. Libera spazio, poi premi Riprova.")
            actions = [.retry, .remove]
        case .originalInICloud:
            headline = String(localized: "Fermo: l'originale è su iCloud")
            advice = String(localized: "Il video non è sul telefono. Scaricalo in Foto con internet, poi premi Riprova.")
            actions = [.retry, .remove]
        case .originalUnavailable:
            headline = String(localized: "Fermo: il video non si legge")
            advice = String(localized: "Forse è stato cancellato dalla galleria. Premi Riprova o toglilo.")
            actions = [.retry, .remove]
        case .phoneStorageError:
            headline = String(localized: "Fermo: errore sul telefono")
            advice = String(localized: "Non si è potuta scrivere la copia temporanea. Premi Riprova.")
            actions = [.retry, .remove]
        case .fileTooLarge:
            headline = String(localized: "Fermo: video oltre i 20 GB")
            advice = String(localized: "La regia non accetta video così grandi. Toglilo dalla lista.")
            actions = [.remove]
        case .formatNotAllowed:
            headline = String(localized: "Fermo: formato non accettato")
            advice = String(localized: "La regia accetta solo video .mov, .mp4 e .m4v. Toglilo dalla lista.")
            actions = [.remove]
        case .uploadFailed:
            headline = String(localized: "Fermo: la regia ha rifiutato il file")
            advice = String(localized: "Il controllo del file in regia non è tornato. Premi Riprova: si rimanda da capo.")
            actions = [.retry, .remove]
        case .cancelledByRegia:
            headline = String(localized: "Fermo: annullato dalla regia")
            advice = String(localized: "In regia hanno annullato questo invio. Premi Riprova per rimandarlo.")
            actions = [.retry, .remove]
        case .pairingLost:
            headline = String(localized: "Fermo: telefono scollegato")
            advice = String(localized: "La regia non riconosce più questo telefono. In Connessioni inquadra un QR nuovo: poi riparte.")
            actions = [.remove]
        case .serverIdentityChanged:
            headline = String(localized: "Fermo: risponde un altro computer")
            advice =
                String(localized: "All'indirizzo della regia risponde un altro computer: riprovo da solo. Se la regia è cambiata, in Connessioni inquadra il suo QR.")
            actions = [.remove]
        case .refused:
            headline = String(localized: "Fermo: la regia ha rifiutato l'invio")
            if let regiaMessage, !regiaMessage.isEmpty {
                advice = String(localized: "\(regiaMessage) Premi Riprova; se si ripete, aggiorna l'app.")
            } else {
                advice = String(localized: "Premi Riprova; se si ripete, aggiorna l'app.")
            }
            actions = [.retry, .remove]
        }
    }
}

/// One row of «Invii».
public struct TransferRow: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let assetID: String
    public let name: String
    /// `1,8 GB`, when the size is known.
    public let sizeText: String?
    /// The state in one line: `In invio · 64 %`, `Fermo: …`, `Consegnato alla regia`.
    public let statusText: String
    public let role: ColorRole
    /// 0...1 while the parts travel or are checked, `nil` otherwise.
    public let progress: Double?
    /// Under the name: size and state, without what the ring already says.
    public let line: String
    /// What to do or what will happen, under the row.
    public let advice: String?
    public let actions: [TransferAction]
    /// The row's border is the role's colour (stopped rows stand out).
    public let highlighted: Bool
    /// The buttons under the row: only when the row waits for a decision
    /// (stopped, or waiting for its evening). An ordinary row has none (N5);
    /// its «Togli» is the small control beside the name (`quietRemove`).
    public var buttons: [TransferAction] {
        needsDecision ? actions : []
    }

    /// «Togli» as a small control beside the name.
    public var quietRemove: Bool {
        !needsDecision && actions.contains(.remove)
    }

    private var needsDecision: Bool {
        highlighted || actions.contains { $0 != .remove }
    }

    /// How much of the ring is drawn.
    public var ring: Double {
        progress ?? (role == .delivered ? 1 : 0)
    }

    /// `64 %`, only while it travels.
    public var percent: String? {
        role == .sending ? progress.map(ScreenFormat.percent) : nil
    }

    /// The whole row for VoiceOver.
    public var accessibilityText: String {
        var parts = [name, statusText]
        if let sizeText { parts.append(sizeText) }
        if let advice { parts.append(advice) }
        return parts.joined(separator: ", ")
    }
}

/// The queue's items, as the screens show them. Pure: every text and colour
/// here is checked by the tests for every state and stop reason.
public enum TransferPresenter {
    /// - Parameters:
    ///   - eventNames: names of the evenings seen in `/me`, by event id, to
    ///     say which evening a waiting video belongs to.
    ///   - isHeld: the regia is not in use (`TransferPhase`).
    public static func row(
        _ item: TransferItem, eventNames: [String: String] = [:], isHeld: Bool = false
    ) -> TransferRow {
        let phase = TransferPhase(item, isHeld: isHeld)
        let size = (item.size ?? item.expectedSize).map(ScreenFormat.bytes)
        func make(
            _ status: String, _ role: ColorRole, progress: Double? = nil, short: String? = nil,
            advice: String? = nil, actions: [TransferAction] = [], highlighted: Bool = false
        ) -> TransferRow {
            TransferRow(
                id: item.id, assetID: item.assetID, name: item.originalName, sizeText: size, statusText: status,
                role: role, progress: progress,
                line: [size, short ?? status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                advice: advice, actions: actions,
                highlighted: highlighted)
        }
        switch phase {
        case .toPrepare, .queued:
            return make(String(localized: "In coda"), .neutral, actions: [.remove])
        case .preparing:
            return make(String(localized: "Preparo la copia da inviare…"), .sending, actions: [.remove])
        case .sending(let progress):
            return make(
                String(localized: "In invio · \(ScreenFormat.percent(progress))"), .sending, progress: progress, short: "",
                actions: [.remove])
        case .verifying:
            return make(String(localized: "In verifica sulla regia…"), .verifying, progress: 1)
        case .delivered(let already):
            let status: String
            let short: String
            if let time = item.deliveredAt.map({ ScreenFormat.time($0) }) {
                status = already
                    ? String(localized: "Già in regia: consegnato alle \(time)")
                    : String(localized: "Consegnato alla regia alle \(time)")
                short = already
                    ? String(localized: "già in regia alle \(time)") : String(localized: "consegnato alle \(time)")
            } else {
                status = already
                    ? String(localized: "Già in regia: consegnato") : String(localized: "Consegnato alla regia")
                short = already ? String(localized: "già in regia") : String(localized: "consegnato")
            }
            return make(status, .delivered, short: short, actions: [.remove])
        case .cancelled:
            return make(String(localized: "Annullato"), .neutral, actions: [.remove])
        case .waitingForItsEvening(let eventID):
            let stop = StopPresentation(.eventChanged)
            let name = eventID.flatMap { eventNames[$0] }
            let status = name.map { "\(stop.headline) (\($0))" } ?? stop.headline
            return make(status, .neutral, advice: stop.advice, actions: stop.actions)
        case .stopped(let reason):
            let stop = StopPresentation(reason, regiaCode: item.stopCode, regiaMessage: item.stopMessage)
            return make(stop.headline, .stopped, advice: stop.advice, actions: stop.actions, highlighted: true)
        }
    }

    /// The line of «Modalità serata»: `2 video in invio · 64 %`, and the bar.
    public static func eveningLine(_ items: [TransferItem], isHeld: Bool = false) -> (text: String, progress: Double?) {
        let live = items.map { ($0, TransferPhase($0, isHeld: isHeld)) }
        let travelling = live.filter {
            switch $0.1 {
            case .preparing, .sending, .verifying: true
            default: false
            }
        }
        let stopped = live.filter { if case .stopped = $0.1 { true } else { false } }.count
        let queued = live.filter {
            switch $0.1 {
            case .toPrepare, .queued: true
            default: false
            }
        }.count
        if !travelling.isEmpty {
            var total: Int64 = 0
            var done = 0.0
            for (item, _) in travelling {
                let size = item.size ?? item.expectedSize ?? 0
                total += size
                done += Double(size) * (item.plan != nil && item.missingParts.isEmpty ? 1 : item.progress)
            }
            let fraction = total > 0 ? done / Double(total) : 0
            let percent = ScreenFormat.percent(fraction)
            return (
                travelling.count == 1
                    ? String(localized: "1 video in invio · \(percent)")
                    : String(localized: "\(String(travelling.count)) video in invio · \(percent)"), fraction
            )
        }
        if stopped > 0 {
            return (
                stopped == 1
                    ? String(localized: "1 video fermo: guarda Invii")
                    : String(localized: "\(String(stopped)) video fermi: guarda Invii"), nil
            )
        }
        if queued > 0 {
            return (queued == 1
                    ? String(localized: "1 video in coda") : String(localized: "\(String(queued)) video in coda"), nil)
        }
        let delivered = live.filter { if case .delivered = $0.1 { true } else { false } }.count
        return (delivered > 0
                ? String(localized: "Tutto consegnato") : String(localized: "Nessun video da inviare"), nil)
    }
}
