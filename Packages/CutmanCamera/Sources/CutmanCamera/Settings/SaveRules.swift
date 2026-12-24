/// What the choices of «Salva» and «Dove salvare» depend on.
public struct SaveConditions: Sendable, Equatable {
    /// The operator uses the regia (not: it is connected now).
    public var usesRegia: Bool
    /// iOS gives Apple Log with this lens, resolution and rate.
    public var hasLog: Bool
    /// This iPhone writes to external drives.
    public var hasDrives: Bool

    public init(usesRegia: Bool, hasLog: Bool, hasDrives: Bool) {
        self.usesRegia = usesRegia
        self.hasLog = hasLog
        self.hasDrives = hasDrives
    }
}

/// What is allowed with what: the reason under a choice that is off, `nil`
/// when it can be made.
public enum SaveRules {
    public static func refusal(_ format: SaveFormat, _ now: SaveConditions) -> String? {
        if format.isLog, !now.hasLog { return "Non disponibile con questo obiettivo, risoluzione e FPS." }
        if format == .logProRes, !now.hasDrives { return "Si salva solo su chiavetta, e questo iPhone non le usa." }
        return nil
    }

    public static func refusal(_ target: SaveTarget, for format: SaveFormat, _ now: SaveConditions) -> String? {
        switch target {
        case .drive:
            now.hasDrives ? nil : "Questo iPhone non registra su una chiavetta."
        case .gallery:
            format == .logProRes ? "Il ProRes si salva solo su chiavetta." : nil
        case .noCopy:
            if format != .standard {
                "Solo quando il file salvato è lo stesso che va in regia."
            } else if !now.usesRegia {
                "Senza la regia il video non resterebbe da nessuna parte."
            } else {
                nil
            }
        }
    }
}
