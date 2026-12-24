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
        case .retry: "Riprova"
        case .resendHere: "Manda in questa serata"
        case .remove: "Togli"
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

    public init(_ reason: StopReason, regiaMessage: String? = nil) {
        retriesByItself = reason.clearsByItself
        switch reason {
        case .noEventOpen:
            headline = "Fermo: nessuna serata aperta"
            advice = "In regia non c'è una serata aperta. Riparte da solo quando la aprono."
            actions = [.remove]
        case .notAssigned:
            headline = "Fermo: non sei nella serata"
            advice = "In regia devono premere «Aggiungi» su questo telefono. Riparte da solo."
            actions = [.remove]
        case .regiaUnreachable:
            headline = "Fermo: la regia non risponde"
            advice = "Telefono e PC devono stare sulla stessa rete Wi-Fi. Riparte da solo."
            actions = [.retry, .remove]
        case .regiaNotReady:
            headline = "Fermo: la regia è occupata"
            advice = "La regia non può ricevere adesso. Riparte da solo tra poco."
            actions = [.retry, .remove]
        case .eventChanged:
            headline = "Aspetta la sua serata"
            advice = "È stato iniziato in un'altra serata. Riparte quando la riaprono, o mandalo in questa."
            actions = [.resendHere, .remove]
        case .keychainUnavailable:
            headline = "Fermo: telefono bloccato"
            advice = "Il telefono non ha potuto salvare la chiave d'invio. Sbloccalo: riparte da solo."
            actions = [.retry, .remove]
        case .regiaDiskFull:
            headline = "Fermo: la regia ha poco spazio"
            advice = "In regia devono liberare spazio sul disco. Riprovo da solo ogni pochi minuti."
            actions = [.retry, .remove]
        case .phoneSpaceLow:
            headline = "Fermo: poco spazio sul telefono"
            advice = "Serve lo spazio del video più 1 GB. Libera spazio, poi premi Riprova."
            actions = [.retry, .remove]
        case .originalInICloud:
            headline = "Fermo: l'originale è su iCloud"
            advice = "Il video non è sul telefono. Scaricalo in Foto con internet, poi premi Riprova."
            actions = [.retry, .remove]
        case .originalUnavailable:
            headline = "Fermo: il video non si legge"
            advice = "Forse è stato cancellato dalla galleria. Premi Riprova o toglilo."
            actions = [.retry, .remove]
        case .phoneStorageError:
            headline = "Fermo: errore sul telefono"
            advice = "Non si è potuta scrivere la copia temporanea. Premi Riprova."
            actions = [.retry, .remove]
        case .fileTooLarge:
            headline = "Fermo: video oltre i 20 GB"
            advice = "La regia non accetta video così grandi. Toglilo dalla lista."
            actions = [.remove]
        case .formatNotAllowed:
            headline = "Fermo: formato non accettato"
            advice = "La regia accetta solo video .mov, .mp4 e .m4v. Toglilo dalla lista."
            actions = [.remove]
        case .uploadFailed:
            headline = "Fermo: la regia ha rifiutato il file"
            advice = "Il controllo del file in regia non è tornato. Premi Riprova: si rimanda da capo."
            actions = [.retry, .remove]
        case .cancelledByRegia:
            headline = "Fermo: annullato dalla regia"
            advice = "In regia hanno annullato questo invio. Premi Riprova per rimandarlo."
            actions = [.retry, .remove]
        case .pairingLost:
            headline = "Fermo: telefono scollegato"
            advice = "La regia non riconosce più questo telefono. In Connessioni inquadra un QR nuovo: poi riparte."
            actions = [.remove]
        case .serverIdentityChanged:
            headline = "Fermo: risponde un altro computer"
            advice =
                "All'indirizzo della regia risponde un altro computer: riprovo da solo. Se la regia è cambiata, in Connessioni inquadra il suo QR."
            actions = [.remove]
        case .refused:
            headline = "Fermo: la regia ha rifiutato l'invio"
            if let regiaMessage, !regiaMessage.isEmpty {
                advice = regiaMessage + " Premi Riprova; se si ripete, aggiorna l'app."
            } else {
                advice = "Premi Riprova; se si ripete, aggiorna l'app."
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
        role == .sending ? progress.map(ItalianFormat.percent) : nil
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
        let size = (item.size ?? item.expectedSize).map(ItalianFormat.bytes)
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
            return make("In coda", .neutral, actions: [.remove])
        case .preparing:
            return make("Preparo la copia da inviare…", .sending, actions: [.remove])
        case .sending(let progress):
            return make(
                "In invio · " + ItalianFormat.percent(progress), .sending, progress: progress, short: "",
                actions: [.remove])
        case .verifying:
            return make("In verifica sulla regia…", .verifying, progress: 1)
        case .delivered(let already):
            let when = item.deliveredAt.map { " alle " + ItalianFormat.time($0) } ?? ""
            return make(
                already ? "Già in regia: consegnato" + when : "Consegnato alla regia" + when, .delivered,
                short: (already ? "già in regia" : "consegnato") + when, actions: [.remove])
        case .cancelled:
            return make("Annullato", .neutral, actions: [.remove])
        case .waitingForItsEvening(let eventID):
            let stop = StopPresentation(.eventChanged)
            let name = eventID.flatMap { eventNames[$0] }
            let status = name.map { "\(stop.headline) (\($0))" } ?? stop.headline
            return make(status, .neutral, advice: stop.advice, actions: stop.actions)
        case .stopped(let reason):
            let stop = StopPresentation(reason, regiaMessage: item.stopMessage)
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
            return (ItalianFormat.count(travelling.count, "video in invio", "video in invio") + " · "
                + ItalianFormat.percent(fraction), fraction)
        }
        if stopped > 0 {
            return (ItalianFormat.count(stopped, "video fermo", "video fermi") + ": guarda Invii", nil)
        }
        if queued > 0 {
            return (ItalianFormat.count(queued, "video in coda", "video in coda"), nil)
        }
        let delivered = live.filter { if case .delivered = $0.1 { true } else { false } }.count
        return (delivered > 0 ? "Tutto consegnato" : "Nessun video da inviare", nil)
    }
}
