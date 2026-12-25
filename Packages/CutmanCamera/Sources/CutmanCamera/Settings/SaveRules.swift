import Foundation

/// What becomes of the Standard of a take. The files depend on whether the
/// regia is in use, the sending on «Invio automatico».
public enum RegiaUse: Sendable, Equatable {
    /// No Standard is made for it.
    case notInUse
    /// It goes to the gallery, for the operator to pick it there.
    case byHand
    case byItself
}

/// What the choices of «Salva» and «Dove salvare» depend on.
public struct SaveConditions: Sendable, Equatable {
    /// Not: whether it is connected now.
    public var regia: RegiaUse
    /// iOS gives Apple Log with this lens, resolution and rate.
    public var hasLog: Bool
    /// This iPhone writes to external drives.
    public var hasDrives: Bool

    public init(regia: RegiaUse, hasLog: Bool, hasDrives: Bool) {
        self.regia = regia
        self.hasLog = hasLog
        self.hasDrives = hasDrives
    }
}

/// What is allowed with what: the reason under a choice that is off, `nil`
/// when it can be made.
public enum SaveRules {
    public static func refusal(_ format: SaveFormat, _ now: SaveConditions) -> String? {
        if format.isLog, !now.hasLog { return String(localized: "Non disponibile con questo obiettivo, risoluzione e FPS.") }
        if format == .logProRes, !now.hasDrives { return String(localized: "Si salva solo su un SSD, e questo iPhone non lo usa.") }
        return nil
    }

    public static func refusal(_ target: SaveTarget, for format: SaveFormat, _ now: SaveConditions) -> String? {
        switch target {
        case .drive:
            now.hasDrives ? nil : String(localized: "Questo iPhone non registra su un disco esterno.")
        case .gallery:
            format == .logProRes ? String(localized: "Il ProRes si salva solo su SSD.") : nil
        case .noCopy:
            if format != .standard {
                String(localized: "Solo quando il file salvato è lo stesso che va in regia.")
            } else {
                switch now.regia {
                case .notInUse: String(localized: "Senza la regia il video non resterebbe da nessuna parte.")
                case .byHand: String(localized: "L'invio automatico è spento: il video per la regia va in galleria.")
                case .byItself: nil
                }
            }
        }
    }
}
