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
        /// It is there and refuses every file.
        case notWritable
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
        case .driveNotReady(.missing, _): "SSD non collegato"
        case .driveNotReady(.full, _): "SSD pieno"
        case .driveNotReady(.notAllowed, _): "SSD senza permesso"
        case .driveNotReady(.busy, _): "L'SSD non risponde"
        case .driveNotReady(.notWritable, _): "L'iPhone non può scrivere su questo SSD"
        case .formatChanged(let from, _): "\(from.name) non disponibile"
        case .keptInGallery: "Il video resta in galleria"
        case .tooSlowForProRes: "SSD troppo lento"
        case .openingDrive: "Sto aprendo l'SSD"
        case .driveDidNotOpen: "L'SSD non si apre"
        case .standardMissing: "Il video Standard è senza immagini"
        case .framesLost(let count, _): count == 1 ? "Un fotogramma perso" : "\(count) fotogrammi persi"
        case .stillWriting: "L'SSD sta ancora scrivendo"
        case .secondStopped(let cause, _, _, _):
            switch cause {
            case .disconnected: "SSD scollegato"
            case .full: "SSD pieno"
            case .tooSlow: "SSD troppo lento"
            case .phoneTooSlow: "Il telefono non regge due file"
            case .failed: "File interrotto da un errore"
            }
        }
    }

    public var detail: String {
        switch self {
        // These two may be found out as the take begins.
        case .driveNotReady(.busy, .regia), .driveNotReady(.notWritable, .regia):
            "Il video va solo in regia, in Standard."
        case .driveNotReady(.busy, .gallery(let format)), .driveNotReady(.notWritable, .gallery(let format)):
            "Il video va in galleria, in \(format.name)."
        case .driveNotReady(_, .regia): "Se registri adesso, il video va solo in regia, in Standard."
        case .driveNotReady(_, .gallery(let format)): "Se registri adesso, il video va in galleria, in \(format.name)."
        case .formatChanged(_, let to): "Se registri adesso, il video si salva in \(to.name)."
        case .keptInGallery: "Il file che salvi non va in regia: se registri adesso, ne resta una copia in galleria."
        case .tooSlowForProRes(let reason): reason
        case .openingDrive: "La ripresa parte appena è pronto."
        case .driveDidNotOpen: "La ripresa non è partita. Riprova, o scegli un altro posto dove salvare."
        case .standardMissing(let kept):
            "Le immagini Log non si convertono."
                + (kept.map { " Il file \($0.name) continua." } ?? " Ferma la ripresa e riprova.")
        case .framesLost(let count, let format):
            "Il tuo file \(format.name) ha perso \(count) \(count == 1 ? "fotogramma" : "fotogrammi")."
        case .stillWriting: "Non staccarlo."
        case .secondStopped(_, let format, let seconds, let goesOn):
            goesOn
                ? "La ripresa continua. Il file \(format.name) si ferma a \(Self.clock(seconds))."
                : "La ripresa si è fermata. Il file \(format.name) è salvo fino a \(Self.clock(seconds))."
        }
    }

    /// The same, about the take before the one on the screen.
    public var ofEarlierTake: (title: String, detail: String) {
        var detail = detail
        if case .secondStopped(_, let format, let seconds, _) = self {
            detail = "Il file \(format.name) è salvo fino a \(Self.clock(seconds))."
        }
        return ("Ripresa precedente: \(title)", detail)
    }

    /// «1:20».
    static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds.clamped(to: 0...359_999))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }
}
