import Foundation

/// What the operator must know about where the video goes, before and during a
/// take.
public enum StorageNotice: Sendable, Equatable {
    /// Where the take goes instead of the drive.
    public enum Instead: Sendable, Equatable {
        case regia
        case gallery(FileFormat)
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
    case formatChanged(from: FileFormat, to: FileFormat, why: String)
    case keptInGallery
    /// - Parameter instead: what is recorded there; `nil` = ProRes all the same.
    case tooSlowForProRes(String, instead: FileFormat? = nil)
    // During, or at the end.
    /// The take waits for it: nothing is being recorded yet.
    case openingDrive
    case driveDidNotOpen
    /// - Parameters:
    ///   - seconds: of the file that can be played for sure.
    ///   - goesOn: the other file is still being recorded.
    case secondStopped(SecondFile.StopCause, FileFormat, seconds: Double, goesOn: Bool)
    /// The Log or the HDR cannot be converted: the file for the regia gets no
    /// pictures.
    /// - Parameter kept: the other file, which does.
    case standardMissing(kept: FileFormat?)
    case framesLost(Int, FileFormat)
    /// A file on the drive is still being closed.
    case stillWriting

    public var title: String {
        switch self {
        case .driveNotReady(.missing, _): String(localized: "Supporto non collegato")
        case .driveNotReady(.full, _): String(localized: "Supporto pieno")
        case .driveNotReady(.notAllowed, _): String(localized: "Supporto senza permesso")
        case .driveNotReady(.busy, _): String(localized: "Il supporto non risponde")
        case .driveNotReady(.notWritable, _): String(localized: "L'iPhone non può scrivere su questo supporto")
        case .formatChanged(let from, _, _): String(localized: "\(from.name) non disponibile")
        case .keptInGallery: String(localized: "Il video resta in galleria")
        case .tooSlowForProRes: String(localized: "Supporto troppo lento")
        case .openingDrive: String(localized: "Sto aprendo il supporto")
        case .driveDidNotOpen: String(localized: "Il supporto non si apre")
        case .standardMissing(nil): String(localized: "Il video è senza immagini")
        case .standardMissing: String(localized: "Il video Standard è senza immagini")
        case .framesLost(let count, _):
            count == 1
                ? String(localized: "Un fotogramma perso") : String(localized: "\(String(count)) fotogrammi persi")
        case .stillWriting: String(localized: "Il supporto sta ancora scrivendo")
        case .secondStopped(let cause, _, _, _):
            switch cause {
            case .disconnected: String(localized: "Supporto scollegato")
            case .full: String(localized: "Supporto pieno")
            case .tooSlow: String(localized: "Supporto troppo lento")
            case .phoneTooSlow: String(localized: "Il telefono non regge due file")
            case .failed: String(localized: "File interrotto da un errore")
            }
        }
    }

    public var detail: String {
        switch self {
        // These two may be found out as the take begins.
        case .driveNotReady(.busy, .regia), .driveNotReady(.notWritable, .regia):
            String(localized: "Il video va solo in regia, in Standard.")
        case .driveNotReady(.busy, .gallery(let format)), .driveNotReady(.notWritable, .gallery(let format)):
            String(localized: "Il video va in galleria, in \(format.name).")
        case .driveNotReady(_, .regia): String(localized: "Se registri adesso, il video va solo in regia, in Standard.")
        case .driveNotReady(_, .gallery(let format)): String(localized: "Se registri adesso, il video va in galleria, in \(format.name).")
        case .formatChanged(_, let to, let why):
            why + " " + String(localized: "Se registri adesso, il video si salva in \(to.name).")
        case .keptInGallery: String(localized: "Il file che salvi non va in regia: se registri adesso, ne resta una copia in galleria.")
        case .tooSlowForProRes(let reason, nil): reason
        case .tooSlowForProRes(let reason, let format?):
            reason + " " + String(localized: "Se registri adesso, il video si salva in \(format.name).")
        case .openingDrive: String(localized: "La ripresa parte appena è pronto.")
        case .driveDidNotOpen: String(localized: "La ripresa non è partita. Riprova, o scegli un altro posto dove salvare.")
        case .standardMissing(let kept):
            if let kept {
                String(localized: "Le immagini non si convertono. Il file \(kept.name) continua.")
            } else {
                String(localized: "Le immagini non si convertono. Ferma la ripresa e riprova.")
            }
        case .framesLost(let count, let format):
            count == 1
                ? String(localized: "Il tuo file \(format.name) ha perso 1 fotogramma.")
                : String(localized: "Il tuo file \(format.name) ha perso \(String(count)) fotogrammi.")
        case .stillWriting: String(localized: "Non staccarlo.")
        case .secondStopped(_, let format, let seconds, let goesOn):
            goesOn
                ? String(localized: "La ripresa continua. Il file \(format.name) si ferma a \(Self.clock(seconds)).")
                : String(localized: "La ripresa si è fermata. Il file \(format.name) è salvo fino a \(Self.clock(seconds)).")
        }
    }

    /// The same, about the take before the one on the screen.
    public var ofEarlierTake: (title: String, detail: String) {
        var detail = detail
        if case .secondStopped(_, let format, let seconds, _) = self {
            detail = String(localized: "Il file \(format.name) è salvo fino a \(Self.clock(seconds)).")
        }
        return (String(localized: "Ripresa precedente: \(title)"), detail)
    }

    /// «1:20».
    static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds.clamped(to: 0...359_999))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }
}
