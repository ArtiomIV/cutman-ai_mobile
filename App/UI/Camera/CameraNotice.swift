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
        tone: .bad, title: String(localized: "La registrazione non è partita"),
        detail: String(localized: "Il file non si è aperto. Riprova; se succede ancora, chiudi e riapri l'app."))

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
        /// A phone call has the microphone; it is over, and the sound is about to be back.
        var isInCall = false
        var isSoundComing = false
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
                tone: .bad, title: String(localized: "Fotocamera occupata"),
                detail: String(localized: "La sta usando una chiamata o un'altra app. Torna da sola quando finisce."))
        }
        if s.isTooHotForRate {
            return CameraNotice(tone: .bad, title: String(localized: "Telefono troppo caldo"), detail: CameraWords.tooHot(fps: s.fps))
        }
        if s.space == .stop {
            return CameraNotice(
                tone: .bad, title: String(localized: "Spazio finito"), detail: String(localized: "Non si può registrare: libera spazio sul telefono."))
        }
        if s.isPausedForHeat {
            return CameraNotice(
                tone: .hot, title: String(localized: "Telefono caldo: invio in pausa"),
                detail: s.isRecording
                    ? String(localized: "La registrazione continua. L'invio riprende quando si raffredda.")
                    : String(localized: "Puoi registrare. L'invio riprende quando si raffredda."))
        }
        if case .warning(let minutes) = s.space {
            return CameraNotice(
                tone: .warning, title: String(localized: "Restano circa \(minutes) minuti"),
                detail: String(localized: "Poi la registrazione si ferma da sola e il video è salvo."))
        }
        if let battery = s.battery { return battery }
        if let before = s.beforeTake { return before }
        if !s.hasAudio {
            if s.mayHear, s.isInCall {
                return CameraNotice(
                    tone: .warning, title: String(localized: "Telefonata in corso: senza audio"),
                    detail: s.isRecording
                        ? String(localized: "Il video che registri è muto.")
                        : String(localized: "Puoi registrare, ma il video è muto. L'audio torna dopo la chiamata."))
            }
            if s.mayHear, s.isSoundComing {
                return CameraNotice(
                    tone: .warning, title: String(localized: "Video senza audio"),
                    detail: s.isRecording
                        ? String(localized: "L'audio torna quando fermi questo video.")
                        : String(localized: "Riaccendo il microfono…"))
            }
            return CameraNotice(
                tone: .warning, title: String(localized: "Video senza audio"),
                detail: s.mayHear
                    ? String(localized: "Il microfono non si è acceso. Ci riprovo quando riapri l'app.")
                    : String(localized: "Manca il permesso Microfono: Impostazioni › CutManAI."))
        }
        return nil
    }
}

/// The camera's sentences that depend on what happened.
enum CameraWords {
    static let photosMissing = String(localized: "Manca il permesso Foto. I video partono lo stesso per la regia.")

    static let photosNeeded = String(localized: "Manca il permesso Foto: dallo in Impostazioni › CutManAI › Foto.")

    static let photosNeededThenCopied =
        String(localized: "Manca il permesso Foto: dallo in Impostazioni › CutManAI › Foto. Poi lo copio da solo.")

    /// Before recording, without the Photos permission.
    static func noPhotos(isSent: Bool) -> CameraNotice {
        isSent
            ? CameraNotice(tone: .warning, title: String(localized: "Senza copia in galleria"), detail: photosMissing)
            : CameraNotice(tone: .bad, title: String(localized: "I video restano solo nell'app"), detail: photosNeeded)
    }

    /// The gallery copy of a recording failed: the video is still in the app.
    static func copyFailed(isSent: Bool, hasPhotos: Bool) -> CameraNotice {
        if isSent {
            return CameraNotice(
                tone: .warning, title: String(localized: "Video salvato, ma non in galleria"),
                detail: hasPhotos
                    ? String(localized: "Parte lo stesso per la regia. Riprovo la copia alla prossima apertura dell'app.")
                    : photosMissing)
        }
        return CameraNotice(
            tone: .bad, title: String(localized: "Video salvato solo nell'app"),
            detail: hasPhotos
                ? String(localized: "La copia in galleria non è riuscita. La riprovo alla prossima apertura dell'app.")
                : photosNeededThenCopied)
    }

    static func onlyInApp(_ count: Int) -> String {
        String(localized: "\(count) video sono solo nell'app, non in galleria.")
    }

    static func tooHot(fps: Int) -> String {
        fps > 60
            ? String(localized: "A \(String(fps)) fps scalda troppo: passa a 60 fps, o aspetta che si raffreddi.")
            : String(localized: "Aspetta che si raffreddi per registrare.")
    }

    /// `0,5x`, `1x`, `1,4x`.
    static func lens(_ zoom: Double) -> String { ScreenFormat.decimal(tenths: Int((zoom * 10).rounded())) + "x" }

    /// «5600K»: over the picture there is little room.
    static func tight(_ text: String) -> String { text.replacingOccurrences(of: " K", with: "K") }

    static func resolution(_ resolution: VideoResolution) -> String {
        resolution == .uhd4K ? "4K" : "1080p"
    }

    /// «0,20 GB/min», «5,3 GB/min».
    static func weight(_ bytesPerMinute: Int64) -> String {
        let hundredths = max(1, Int((Double(bytesPerMinute) / 1e7).rounded()))
        let number =
            hundredths < 100
            ? ScreenFormat.decimal(hundredths: hundredths)
            : ScreenFormat.decimal(tenths: Int((Double(bytesPerMinute) / 1e8).rounded()))
        return "\(number) GB/min"
    }

    static func stabilization(_ mode: StabilizationMode) -> String {
        switch mode {
        case .off: String(localized: "Spenta")
        case .standard: "Standard"
        case .cinematic: String(localized: "Cinematica")
        case .cinematicExtended: String(localized: "Cinematica estesa")
        }
    }

    static func stabilizationHelp(_ mode: StabilizationMode) -> String {
        switch mode {
        case .off: String(localized: "Per il telefono sul treppiede.")
        case .standard: String(localized: "Toglie il tremolio della mano. Va bene quasi sempre.")
        case .cinematic: String(localized: "Più morbida quando ti muovi. Stringe un po'.")
        case .cinematicExtended: String(localized: "La più morbida. Stringe di più.")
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
        if left > day { return String(localized: "oltre 24 h") }
        return left < 100 ? "\(left) min" : String(format: "%d h %02d", left / 60, left % 60)
    }

    static func minutesSpoken(_ left: Int) -> String {
        if left > day { return String(localized: "Restano oltre 24 ore di registrazione") }
        return left == 1
            ? String(localized: "Resta 1 minuto di registrazione")
            : String(localized: "Restano \(String(left)) minuti di registrazione")
    }

    // MARK: - After a recording

    /// Where the video goes from here.
    private static func destination(_ connection: ConnectionStatus, isHot: Bool) -> String {
        if case .connected = connection {
            return isHot
                ? String(localized: "in coda: parte quando il telefono si raffredda")
                : String(localized: "in invio alla regia")
        }
        return String(localized: "in coda: parte quando la regia è collegata")
    }

    /// The operator pressed stop.
    static func saved(
        _ closed: ClosedRecording, connection: ConnectionStatus, isHot: Bool = false, copy: Bool
    ) -> CameraNotice {
        guard closed.files > 0 else {
            return CameraNotice(
                tone: .bad, title: String(localized: "Nessun video salvato"),
                detail: closed.problem == .damaged
                    ? connection == .off ? String(localized: "Il file non si può leggere.") : String(localized: "Il file non si può leggere: non è stato inviato.")
                    : String(localized: "La registrazione è durata troppo poco."))
        }
        if connection == .off {
            let place = copy ? String(localized: "va in galleria") : String(localized: "resta nell'app")
            return closed.problem == nil
                ? CameraNotice(tone: .good, title: String(localized: "Video salvato"), detail: "\(length(closed.seconds)) · \(place)")
                : CameraNotice(
                    tone: .warning, title: String(localized: "Video salvato solo in parte"),
                    detail: String(localized: "\(length(closed.seconds)): \(place). Il resto non si può leggere."))
        }
        let connected = if case .connected = connection { true } else { false }
        if closed.problem != nil {
            return CameraNotice(
                tone: .warning, title: String(localized: "Video salvato solo in parte"),
                detail: String(localized: "\(length(closed.seconds)) \(destination(connection, isHot: isHot)). Il resto non si può leggere."))
        }
        return CameraNotice(
            tone: .good, title: connected && !isHot
                ? String(localized: "Video salvato, in invio") : String(localized: "Video salvato, in coda"),
            detail: [
                !connected
                    ? String(localized: "Parte quando la regia è collegata")
                    : isHot ? String(localized: "Parte quando il telefono si raffredda") : length(closed.seconds),
                copy ? String(localized: "copia in galleria") : nil,
            ].compactMap { $0 }.joined(separator: " · "))
    }

    static func cutTitle(_ cause: InterruptionCause?) -> String {
        switch cause {
        case .phoneCall: String(localized: "Registrazione interrotta da una chiamata")
        case .otherApp: String(localized: "Registrazione interrotta da un'altra app")
        case .background: String(localized: "Registrazione interrotta: hai lasciato la camera")
        case .heat: String(localized: "Registrazione fermata: telefono troppo caldo")
        case .noSpace: String(localized: "Registrazione fermata: spazio finito")
        case .failure, nil: String(localized: "Registrazione interrotta da un errore")
        }
    }

    /// Only what is true of the files: a lost one is said to be lost. The
    /// regia is named only when it is in use.
    static func cutText(
        _ closed: ClosedRecording, connection: ConnectionStatus, isHot: Bool = false, copy: Bool = true
    ) -> String {
        guard closed.files > 0 else {
            return closed.problem == .damaged
                ? connection == .off ? String(localized: "Il video non si può leggere.") : String(localized: "Il video non si può leggere: non è stato inviato.")
                : String(localized: "Non c'è nessun video: si è fermata prima della prima immagine.")
        }
        if connection == .off {
            let one = closed.files == 1
            let place = copy ? (one ? String(localized: "va in galleria") : String(localized: "vanno in galleria")) : (one ? String(localized: "resta nell'app") : String(localized: "restano nell'app"))
            let safe =
                one
                ? String(localized: "Il video di \(length(closed.seconds)) è salvo e \(place).")
                : String(localized: "I \(String(closed.files)) video, \(length(closed.seconds)) in tutto, sono salvi e \(place).")
            return closed.problem == nil ? safe : String(localized: "\(safe) Un pezzo non si può leggere.")
        }
        let going = destination(connection, isHot: isHot)
        let safe =
            closed.files == 1
            ? String(localized: "Il video di \(length(closed.seconds)) è salvo ed è \(going).")
            : String(localized: "I \(String(closed.files)) video, \(length(closed.seconds)) in tutto, sono salvi e sono \(going).")
        return closed.problem == nil ? safe : String(localized: "\(safe) Un pezzo non si può leggere e non parte.")
    }

    // MARK: - Movies waiting for a copy

    static func freeButton(_ count: Int) -> String { String(localized: "Libera spazio: \(count) video già in regia") }

    static func freeTitle(_ count: Int) -> String { String(localized: "Cancellare \(count) video dal telefono?") }

    static func freed(_ count: Int) -> String { String(localized: "\(count) video cancellati dal telefono.") }

    static func freeText(_ count: Int) -> String {
        count == 1
            ? String(localized: "La regia l'ha già ricevuto, ma in galleria non c'è: resta solo in regia.")
            : String(localized: "La regia li ha già ricevuti, ma in galleria non ci sono: restano solo in regia.")
    }

    /// «4K 30 · Contrasto · Standard · ISO 640 · 1/100 · 50 Hz · 4500K»: what a
    /// preset is; after the ISO only what is fixed, and the antiflicker.
    static func values(_ settings: CameraSettings, lutName: (String?) -> String) -> String {
        var parts = [
            size(settings, fps: settings.wantedFPS),
            settings.lutID == nil
                ? String(localized: "Nessun LUT") : lutName(settings.lutID), stabilization(settings.stabilization),
            settings.iso.value == nil ? String(localized: "ISO auto") : "ISO \(CameraSettings.text(iso: settings.iso))",
        ]
        if settings.shutter.value != nil { parts.append(CameraSettings.text(shutter: settings.shutter)) }
        if let hertz = settings.antiflicker.text { parts.append(hertz) }
        if settings.focus.value != nil { parts.append(String(localized: "Fuoco \(CameraSettings.text(focus: settings.focus))")) }
        if settings.whiteBalance.value != nil { parts.append(tight(CameraSettings.text(white: settings.whiteBalance))) }
        if settings.fileFormat != .standard { parts.append(settings.fileFormat.fullName) }
        return parts.joined(separator: " · ")
    }

    /// «4K 30», «4K 30 · 4:5».
    static func size(_ settings: CameraSettings, fps: Int) -> String {
        "\(resolution(settings.resolution)) \(fps)" + (settings.shape == .auto ? "" : " · \(settings.shape.text)")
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
        let (zoom, size) = (self.lens(lens.zoom), self.resolution(resolution))
        return first.isEmpty
            ? String(localized: "Con \(zoom) in \(size) non c'è \(String(last)).")
            : String(localized: "Con \(zoom) in \(size) non ci sono \(first) e \(String(last)).")
    }

    /// «Il 5x arriva a 60 fps. Con 1x torna 120.»
    @MainActor
    static func lowerRate(_ controller: CameraController) -> String? {
        guard let active = controller.active, controller.frameRateLimit != nil,
            let lens = controller.capabilities.lens(active.lensID)
        else { return nil }
        let settings = controller.book.current
        let wanted = settings.wantedFPS
        let reach = String(localized: "Il \(self.lens(lens.zoom)) arriva a \(String(active.fps)) fps.")
        let back = controller.capabilities.lenses
            .filter { $0.supports(fps: wanted, at: settings.resolution) }
            .min { abs($0.zoom - 1) < abs($1.zoom - 1) }
        return back.map { String(localized: "\(reach) Con \(self.lens($0.zoom)) torna \(String(wanted)).") } ?? reach
    }
}
