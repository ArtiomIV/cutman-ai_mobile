import Foundation

/// What the operator must know about where the video goes, before and during a
/// take.
public enum StorageNotice: Sendable, Equatable {
    /// Where the take goes instead of the drive.
    public enum Instead: Sendable, Equatable {
        case regia
        case gallery(SaveFormat)
    }

    public enum Unready: Sendable, Equatable {
        case missing, full, notAllowed
        /// It is there and does not answer.
        case busy
    }

    // Before.
    case driveNotReady(Unready, then: Instead)
    case formatChanged(from: SaveFormat, to: SaveFormat)
    case keptInGallery
    case tooSlowForProRes(String)
    // During, or at the end.
    /// The take waits for it: nothing is being recorded yet.
    case openingDrive
    case driveDidNotOpen
    /// - Parameters:
    ///   - seconds: of the file that can be played for sure.
    ///   - goesOn: the other file is still being recorded.
    case secondStopped(SecondFile.StopCause, SaveFormat, seconds: Double, goesOn: Bool)
    /// The Log cannot be converted: the file for the regia gets no pictures.
    /// - Parameter kept: the other file, which does.
    case standardMissing(kept: SaveFormat?)
    case framesLost(Int, SaveFormat)
    /// A file on the drive is still being closed.
    case stillWriting

    public var title: String {
        switch self {
        case .driveNotReady(.missing, _): "Chiavetta non collegata"
        case .driveNotReady(.full, _): "Chiavetta piena"
        case .driveNotReady(.notAllowed, _): "Chiavetta senza permesso"
        case .driveNotReady(.busy, _): "La chiavetta non risponde"
        case .formatChanged(let from, _): "\(from.name) non disponibile"
        case .keptInGallery: "Il video resta in galleria"
        case .tooSlowForProRes: "Chiavetta troppo lenta"
        case .openingDrive: "Sto aprendo la chiavetta"
        case .driveDidNotOpen: "La chiavetta non si apre"
        case .standardMissing: "La regia non riceve immagini"
        case .framesLost(let count, _): count == 1 ? "Un fotogramma perso" : "\(count) fotogrammi persi"
        case .stillWriting: "La chiavetta sta ancora scrivendo"
        case .secondStopped(let cause, _, _, _):
            switch cause {
            case .disconnected: "Chiavetta scollegata"
            case .full: "Chiavetta piena"
            case .tooSlow: "Chiavetta troppo lenta"
            case .phoneTooSlow: "Il telefono non regge due file"
            case .failed: "File interrotto da un errore"
            }
        }
    }

    public var detail: String {
        switch self {
        case .driveNotReady(.busy, .regia): "Il video va solo in regia, in Standard."
        case .driveNotReady(.busy, .gallery(let format)): "Il video va in galleria, in \(format.name)."
        case .driveNotReady(_, .regia): "Se registri adesso, il video va solo in regia, in Standard."
        case .driveNotReady(_, .gallery(let format)): "Se registri adesso, il video va in galleria, in \(format.name)."
        case .formatChanged(_, let to): "Se registri adesso, il video si salva in \(to.name)."
        case .keptInGallery: "Il file che salvi non va in regia: se registri adesso, ne resta una copia in galleria."
        case .tooSlowForProRes(let reason): reason
        case .openingDrive: "La ripresa parte appena è pronta."
        case .driveDidNotOpen: "La ripresa non è partita. Riprova, o scegli un altro posto dove salvare."
        case .standardMissing(let kept):
            "Le immagini Log non si convertono."
                + (kept.map { " Il file \($0.name) continua." } ?? " Ferma la ripresa e riprova.")
        case .framesLost(let count, let format):
            "Il tuo file \(format.name) ha perso \(count) \(count == 1 ? "fotogramma" : "fotogrammi")."
        case .stillWriting: "Non staccarla."
        case .secondStopped(_, let format, let seconds, let goesOn):
            goesOn
                ? "La ripresa per la regia continua. Il file \(format.name) si ferma a \(Self.clock(seconds))."
                : "La ripresa si è fermata. Il file \(format.name) è salvo fino a \(Self.clock(seconds))."
        }
    }

    /// «1:20».
    static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds.clamped(to: 0...359_999))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }
}
