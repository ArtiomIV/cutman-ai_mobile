import CutmanAppModel
import CutmanCamera
import Foundation

/// A sentence over the picture. One at a time, always in the same place.
struct CameraNotice: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        case good, warning, hot, bad
    }

    var tone: Tone
    var title: String
    var detail: String?
    /// «Collega»: opens «Connessione».
    var connects = false
    var action: Action?

    /// What its button does.
    enum Action: Equatable, Sendable {
        /// «Annulla»: the values of before the change of preset.
        case undo
    }

    var spoken: String { [title, detail].compactMap { $0 }.joined(separator: ". ") }

    /// What the choice depends on.
    struct Inputs {
        var startFailed = false
        var isSessionInterrupted = false
        var isTooHotForRate = false
        var fps = 30
        var isPausedForHeat = false
        var isRecording = false
        var space = SpaceBudget.Level.enough
        var message: CameraNotice?
        var battery: CameraNotice?
        var connection = ConnectionStatus.checking
        var waiting = 0
        var hasAudio = true
    }

    /// The most important one. The answer to an action comes before the
    /// lasting ones: it goes away by itself in a few seconds.
    static func current(_ s: Inputs) -> CameraNotice? {
        // What keeps «Registra» off explains a failed start better.
        let isBlocked = s.isSessionInterrupted || s.isTooHotForRate || s.space == .stop
        if s.startFailed, !isBlocked {
            return CameraNotice(
                tone: .bad, title: "La registrazione non è partita",
                detail: "Il file non si è aperto. Riprova; se succede ancora, chiudi e riapri l'app.")
        }
        if let message = s.message { return message }
        if s.isSessionInterrupted {
            return CameraNotice(
                tone: .bad, title: "Fotocamera occupata",
                detail: "La sta usando una chiamata o un'altra app. Torna da sola quando finisce.")
        }
        if s.isTooHotForRate {
            return CameraNotice(tone: .bad, title: "Telefono troppo caldo", detail: CameraWords.tooHot(fps: s.fps))
        }
        if s.space == .stop {
            return CameraNotice(
                tone: .bad, title: "Spazio finito", detail: "Non si può registrare: libera spazio sul telefono.")
        }
        if s.isPausedForHeat {
            return CameraNotice(
                tone: .hot, title: "Telefono caldo: invio in pausa",
                detail: s.isRecording
                    ? "La registrazione continua. L'invio riprende quando si raffredda."
                    : "Puoi registrare. L'invio riprende quando si raffredda.")
        }
        if case .warning(let minutes) = s.space {
            return CameraNotice(
                tone: .warning, title: minutes == 1 ? "Resta circa 1 minuto" : "Restano circa \(minutes) minuti",
                detail: "Poi la registrazione si ferma da sola e il video è salvo.")
        }
        if let battery = s.battery { return battery }
        // While recording the dot is enough (O16a).
        if !s.isRecording, let regia = regia(s.connection, waiting: s.waiting) { return regia }
        if !s.hasAudio {
            return CameraNotice(
                tone: .warning, title: "Video senza audio",
                detail: "Manca il permesso Microfono: Impostazioni › CutManAI.")
        }
        return nil
    }

    static func regia(_ connection: ConnectionStatus, waiting: Int) -> CameraNotice? {
        let title: String
        switch connection {
        case .connected, .checking: return nil
        case .noEvening: title = "Nessuna serata aperta in regia"
        case .notInEvening: title = "Non sei nella serata"
        default: title = "Regia non collegata"
        }
        let queue =
            switch waiting {
            case 0: "i video aspettano in coda."
            case 1: "1 video aspetta in coda."
            default: "\(waiting) video aspettano in coda."
            }
        return CameraNotice(tone: .bad, title: title, detail: "Registra pure: \(queue)", connects: true)
    }
}

/// The camera's sentences that depend on what happened.
enum CameraWords {
    static let photosMissing = "Manca il permesso Foto. I video partono lo stesso per la regia."

    static func tooHot(fps: Int) -> String {
        fps > 60
            ? "A \(fps) fps scalda troppo: passa a 60 fps, o aspetta che si raffreddi."
            : "Aspetta che si raffreddi per registrare."
    }

    /// `0,5x`, `1x`, `1,4x`.
    static func lens(_ zoom: Double) -> String {
        let tenths = Int((zoom * 10).rounded())
        return tenths % 10 == 0 ? "\(tenths / 10)x" : "\(tenths / 10),\(tenths % 10)x"
    }

    static func resolution(_ resolution: VideoResolution) -> String {
        resolution == .uhd4K ? "4K" : "1080p"
    }

    static func stabilization(_ mode: StabilizationMode) -> String {
        switch mode {
        case .off: "Spenta"
        case .standard: "Standard"
        case .cinematic: "Cinematica"
        case .cinematicExtended: "Cinematica estesa"
        }
    }

    static func stabilizationHelp(_ mode: StabilizationMode) -> String {
        switch mode {
        case .off: "Per il telefono sul treppiede."
        case .standard: "Toglie il tremolio della mano. Va bene quasi sempre."
        case .cinematic: "Più morbida quando ti muovi. L'inquadratura si stringe un po'."
        case .cinematicExtended: "La più morbida. L'inquadratura si stringe di più."
        }
    }

    /// `00:01:24`.
    static func timer(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds))
        return String(format: "%02d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
    }

    /// `01:23`, or `1:02:03`.
    static func length(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded()))
        return whole < 3600
            ? String(format: "%02d:%02d", whole / 60, whole % 60)
            : String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
    }

    static func regia(_ connection: ConnectionStatus) -> String {
        switch connection {
        case .connected: "Regia collegata"
        case .checking: "Cerco la regia…"
        case .noEvening: "Nessuna serata"
        case .notInEvening: "Non sei nella serata"
        default: "Regia non collegata"
        }
    }

    // MARK: - After a recording

    /// Where the video goes from here.
    private static func destination(_ connection: ConnectionStatus, isHot: Bool) -> String {
        if case .connected = connection {
            return isHot ? "in coda: parte quando il telefono si raffredda" : "in invio alla regia"
        }
        return "in coda: parte quando la regia è collegata"
    }

    /// The operator pressed stop.
    static func saved(
        _ closed: ClosedRecording, connection: ConnectionStatus, isHot: Bool = false, copy: Bool
    ) -> CameraNotice {
        guard closed.files > 0 else {
            return CameraNotice(
                tone: .bad, title: "Nessun video salvato",
                detail: closed.problem == .damaged
                    ? "Il file non si può leggere: non è stato inviato." : "La registrazione è durata troppo poco.")
        }
        let connected = if case .connected = connection { true } else { false }
        if closed.problem != nil {
            return CameraNotice(
                tone: .warning, title: "Video salvato solo in parte",
                detail: "\(length(closed.seconds)) \(destination(connection, isHot: isHot)). Il resto non si può leggere.")
        }
        return CameraNotice(
            tone: .good, title: connected && !isHot ? "Video salvato, in invio" : "Video salvato, in coda",
            detail: [
                !connected
                    ? "Parte quando la regia è collegata"
                    : isHot ? "Parte quando il telefono si raffredda" : length(closed.seconds),
                copy ? "copia in galleria" : nil,
            ].compactMap { $0 }.joined(separator: " · "))
    }

    static func cutTitle(_ cause: InterruptionCause?) -> String {
        switch cause {
        case .phoneCall: "Registrazione interrotta da una chiamata"
        case .otherApp: "Registrazione interrotta da un'altra app"
        case .background: "Registrazione interrotta: hai lasciato la camera"
        case .heat: "Registrazione fermata: telefono troppo caldo"
        case .noSpace: "Registrazione fermata: spazio finito"
        case .failure, nil: "Registrazione interrotta da un errore"
        }
    }

    /// Only what is true of the files: a lost one is said to be lost.
    static func cutText(_ closed: ClosedRecording, connection: ConnectionStatus, isHot: Bool = false) -> String {
        guard closed.files > 0 else {
            return closed.problem == .damaged
                ? "Il video non si può leggere: non è stato inviato."
                : "Non c'è nessun video: si è fermata prima della prima immagine."
        }
        let going = destination(connection, isHot: isHot)
        let safe =
            closed.files == 1
            ? "Il video di \(length(closed.seconds)) è salvo ed è \(going)."
            : "I \(closed.files) video, \(length(closed.seconds)) in tutto, sono salvi e sono \(going)."
        return closed.problem == nil ? safe : safe + " Un pezzo non si può leggere e non parte."
    }

    // MARK: - Movies waiting for a copy

    static func freeButton(_ count: Int) -> String { "Libera spazio: \(count) video già in regia" }

    static func freeTitle(_ count: Int) -> String { "Cancellare \(count) video dal telefono?" }

    static func freeText(_ count: Int) -> String {
        count == 1
            ? "La regia l'ha già ricevuto, ma in galleria non c'è: resta solo in regia."
            : "La regia li ha già ricevuti, ma in galleria non ci sono: restano solo in regia."
    }

    // MARK: - Lens and rate

    /// «Il 5x arriva a 60 fps. Con 1x torna 120.»
    @MainActor
    static func lowerRate(_ controller: CameraController) -> String? {
        guard let active = controller.active, controller.frameRateLimit != nil,
            let lens = controller.capabilities.lens(active.lensID)
        else { return nil }
        let settings = controller.book.current
        let wanted = settings.wantedFPS
        let reach = "Il \(self.lens(lens.zoom)) arriva a \(active.fps) fps."
        let back = controller.capabilities.lenses
            .filter { $0.supports(fps: wanted, at: settings.resolution) }
            .min { abs($0.zoom - 1) < abs($1.zoom - 1) }
        return back.map { "\(reach) Con \(self.lens($0.zoom)) torna \(wanted)." } ?? reach
    }
}
