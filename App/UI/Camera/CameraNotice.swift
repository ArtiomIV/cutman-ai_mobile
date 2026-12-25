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
    var action: Action?

    /// What its button does.
    enum Action: Equatable, Sendable {
        /// «Annulla»: the values of before the change of preset.
        case undo
    }

    static let notStarted = CameraNotice(
        tone: .bad, title: "La registrazione non è partita",
        detail: "Il file non si è aperto. Riprova; se succede ancora, chiudi e riapri l'app.")

    var spoken: String { [title, detail].compactMap { $0 }.joined(separator: ". ") }

    /// What the choice depends on.
    struct Inputs {
        var startFailed = false
        /// Why, when it was the drive; what a drive is doing; where the next
        /// take goes instead of there (`CameraHost+Storage`).
        var notStarted: CameraNotice?
        var closing: CameraNotice?
        var beforeTake: CameraNotice?
        var isSessionInterrupted = false
        var isTooHotForRate = false
        var fps = 30
        var isPausedForHeat = false
        var isRecording = false
        var space = SpaceBudget.Level.enough
        var message: CameraNotice?
        var battery: CameraNotice?
        var hasAudio = true
        /// The Microphone permission.
        var mayHear = true
    }

    /// `chosen`; while a file on the drive is being closed, none leaves out
    /// that it must not be unplugged.
    static func current(_ s: Inputs) -> CameraNotice? {
        guard let notice = chosen(s) else { return nil }
        return s.closing == nil || notice == s.closing ? notice : notice.withDoNotUnplug
    }

    var withDoNotUnplug: CameraNotice {
        var notice = self
        notice.detail = [detail, CameraWords.doNotUnplug].compactMap(\.self).joined(separator: " ")
        if tone == .good { notice.tone = .warning }
        return notice
    }

    /// The most important one. The answer to an action comes before the
    /// lasting ones: it goes away by itself in a few seconds. How the regia is
    /// doing is never here: the top bar says it, and nothing covers the picture.
    private static func chosen(_ s: Inputs) -> CameraNotice? {
        // What keeps «Registra» off explains a failed start better.
        let isBlocked = s.isSessionInterrupted || s.isTooHotForRate || s.space == .stop
        if s.startFailed, !isBlocked {
            return s.notStarted ?? .notStarted
        }
        if let message = s.message { return message }
        if let closing = s.closing { return closing }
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
        if let before = s.beforeTake { return before }
        if !s.hasAudio {
            return CameraNotice(
                tone: .warning, title: "Video senza audio",
                detail: s.mayHear
                    ? "Il microfono non si è acceso. Ci riprovo quando riapri l'app."
                    : "Manca il permesso Microfono: Impostazioni › CutManAI.")
        }
        return nil
    }
}

/// The camera's sentences that depend on what happened.
enum CameraWords {
    static let photosMissing = "Manca il permesso Foto. I video partono lo stesso per la regia."

    static let photosNeeded = "Manca il permesso Foto: dallo in Impostazioni › CutManAI › Foto."

    /// Before recording, without the Photos permission.
    static func noPhotos(isSent: Bool) -> CameraNotice {
        isSent
            ? CameraNotice(tone: .warning, title: "Senza copia in galleria", detail: photosMissing)
            : CameraNotice(tone: .bad, title: "I video restano solo nell'app", detail: photosNeeded)
    }

    /// The gallery copy of a recording failed: the video is still in the app.
    static func copyFailed(isSent: Bool, hasPhotos: Bool) -> CameraNotice {
        if isSent {
            return CameraNotice(
                tone: .warning, title: "Video salvato, ma non in galleria",
                detail: hasPhotos
                    ? "Parte lo stesso per la regia. Riprovo la copia alla prossima apertura dell'app." : photosMissing)
        }
        return CameraNotice(
            tone: .bad, title: "Video salvato solo nell'app",
            detail: hasPhotos
                ? "La copia in galleria non è riuscita. La riprovo alla prossima apertura dell'app."
                : photosNeeded + " Poi lo copio da solo.")
    }

    static func onlyInApp(_ count: Int) -> String {
        count == 1 ? "1 video è solo nell'app, non in galleria." : "\(count) video sono solo nell'app, non in galleria."
    }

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

    /// «5600K»: over the picture there is little room.
    static func tight(_ text: String) -> String { text.replacingOccurrences(of: " K", with: "K") }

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
        case .cinematic: "Più morbida quando ti muovi. Stringe un po'."
        case .cinematicExtended: "La più morbida. Stringe di più."
        }
    }

    /// Of the recording in progress: the second is counted when it is over.
    static func timer(_ seconds: Double) -> String { clock(Int(max(0, seconds))) }

    /// `01:23`, or `1:02:03`.
    static func length(_ seconds: Double) -> String { clock(Int(max(0, seconds).rounded())) }

    private static func clock(_ whole: Int) -> String {
        whole < 3600
            ? String(format: "%02d:%02d", whole / 60, whole % 60)
            : String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
    }

    private static let day = 24 * 60

    /// «42 min», «3 h 20»: how long it can still record.
    static func minutes(_ left: Int) -> String {
        if left > day { return "oltre 24 h" }
        return left < 100 ? "\(left) min" : String(format: "%d h %02d", left / 60, left % 60)
    }

    static func minutesSpoken(_ left: Int) -> String {
        if left > day { return "Restano oltre 24 ore di registrazione" }
        return left == 1 ? "Resta 1 minuto di registrazione" : "Restano \(left) minuti di registrazione"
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
                    ? connection == .off ? "Il file non si può leggere." : "Il file non si può leggere: non è stato inviato."
                    : "La registrazione è durata troppo poco.")
        }
        if connection == .off {
            let place = copy ? "va in galleria" : "resta nell'app"
            return closed.problem == nil
                ? CameraNotice(tone: .good, title: "Video salvato", detail: "\(length(closed.seconds)) · \(place)")
                : CameraNotice(
                    tone: .warning, title: "Video salvato solo in parte",
                    detail: "\(length(closed.seconds)): \(place). Il resto non si può leggere.")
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

    /// Only what is true of the files: a lost one is said to be lost. The
    /// regia is named only when it is in use.
    static func cutText(
        _ closed: ClosedRecording, connection: ConnectionStatus, isHot: Bool = false, copy: Bool = true
    ) -> String {
        guard closed.files > 0 else {
            return closed.problem == .damaged
                ? connection == .off ? "Il video non si può leggere." : "Il video non si può leggere: non è stato inviato."
                : "Non c'è nessun video: si è fermata prima della prima immagine."
        }
        if connection == .off {
            let one = closed.files == 1
            let place = copy ? (one ? "va in galleria" : "vanno in galleria") : (one ? "resta nell'app" : "restano nell'app")
            let safe =
                one
                ? "Il video di \(length(closed.seconds)) è salvo e \(place)."
                : "I \(closed.files) video, \(length(closed.seconds)) in tutto, sono salvi e \(place)."
            return closed.problem == nil ? safe : safe + " Un pezzo non si può leggere."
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

    /// «4K 30 · Contrasto · Standard · ISO 640 · 1/100 · 4500K»: what a preset
    /// is, with only what is fixed after the ISO.
    static func values(_ settings: CameraSettings, lutName: (String?) -> String) -> String {
        var parts = [
            "\(resolution(settings.resolution)) \(settings.wantedFPS)",
            settings.lutID == nil ? "Nessun LUT" : lutName(settings.lutID), stabilization(settings.stabilization),
            settings.iso.value == nil ? "ISO auto" : "ISO \(CameraSettings.text(iso: settings.iso))",
        ]
        if settings.shutter.value != nil { parts.append(CameraSettings.text(shutter: settings.shutter)) }
        if settings.focus.value != nil { parts.append("Fuoco \(CameraSettings.text(focus: settings.focus))") }
        if settings.whiteBalance.value != nil { parts.append(tight(CameraSettings.text(white: settings.whiteBalance))) }
        if settings.saveFormat.isLog { parts.append(settings.saveFormat.name) }
        return parts.joined(separator: " · ")
    }

    // MARK: - Lens and rate

    /// Why some rates are struck out: «Con 5x in 4K non c'è 120.»
    @MainActor
    static func missingRates(_ controller: CameraController) -> String? {
        let resolution = controller.book.current.resolution
        let here = controller.frameRates
        let missing = CameraCapabilities.offeredFrameRates.filter { fps in
            !here.contains(fps) && controller.capabilities.lenses.contains { $0.supports(fps: fps, at: resolution) }
        }
        guard let last = missing.last, let lens = controller.capabilities.lens(controller.lensID) else { return nil }
        let first = missing.dropLast().map(String.init).joined(separator: ", ")
        let which = first.isEmpty ? "non c'è \(last)" : "non ci sono \(first) e \(last)"
        return "Con \(self.lens(lens.zoom)) in \(self.resolution(resolution)) \(which)."
    }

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
