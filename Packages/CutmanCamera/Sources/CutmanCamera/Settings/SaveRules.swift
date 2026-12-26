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

/// The storage of the phone, for ProRes: the sizes are Apple's
/// (support.apple.com/109041), read from the phone, not from its model.
public struct PhoneStorage: Sendable, Equatable {
    /// 256 GB or more. A phone of 256 GB says a little less than that.
    public var isLarge: Bool
    /// At least a tenth is free.
    public var hasRoomForProRes: Bool

    public init(isLarge: Bool, hasRoomForProRes: Bool = true) {
        self.isLarge = isLarge
        self.hasRoomForProRes = hasRoomForProRes
    }

    public init(totalBytes: Int64, freeBytes: Int64) {
        self.init(isLarge: totalBytes >= 200_000_000_000, hasRoomForProRes: freeBytes >= totalBytes / 10)
    }
}

/// What the choices of «Formato» and «File» depend on.
public struct SaveConditions: Sendable, Equatable {
    /// Not: whether it is connected now.
    public var regia: RegiaUse
    /// iOS gives them with this lens, resolution and rate.
    public var colours: Set<VideoColour>
    /// This iPhone writes them.
    public var codecs: Set<CodecFamily>
    /// This iPhone writes to external drives.
    public var hasDrives: Bool
    public var resolution: VideoResolution
    public var fps: Int
    public var phone: PhoneStorage

    public init(
        regia: RegiaUse, colours: Set<VideoColour> = Set(VideoColour.allCases),
        codecs: Set<CodecFamily> = Set(CodecFamily.allCases), hasDrives: Bool, resolution: VideoResolution = .uhd4K,
        fps: Int = 30, phone: PhoneStorage = PhoneStorage(isLarge: false)
    ) {
        self.regia = regia
        self.colours = colours
        self.codecs = codecs
        self.hasDrives = hasDrives
        self.resolution = resolution
        self.fps = fps
        self.phone = phone
    }
}

/// What is allowed with what: the reason under a choice that is off, `nil`
/// when it can be made.
public enum SaveRules {
    public static func refusal(_ format: FileFormat, _ now: SaveConditions) -> String? {
        if let reason = refusal(format.colour, now) ?? refusal(format.codec.family, now) { return reason }
        // Off only when no place takes it: «File» says the rest.
        return format.isProRes && !now.hasDrives ? proResOnThePhone(now) : nil
    }

    public static func refusal(_ colour: VideoColour, _ now: SaveConditions) -> String? {
        // The Standard is always there.
        guard colour != .rec709, !now.colours.contains(colour) else { return nil }
        return String(localized: "Non disponibile con questo obiettivo, risoluzione e FPS.")
    }

    public static func refusal(_ codec: CodecFamily, _ now: SaveConditions) -> String? {
        guard codec != .hevc, !now.codecs.contains(codec) else { return nil }
        return codec == .proRes
            ? String(localized: "Questo iPhone non registra in ProRes.")
            : String(localized: "Questo iPhone non registra in H.264 a \(now.resolution.text) \(String(now.fps)). Usa HEVC.")
    }

    public static func refusal(_ target: SaveTarget, for format: FileFormat, _ now: SaveConditions) -> String? {
        switch target {
        case .drive:
            now.hasDrives ? nil : String(localized: "Questo iPhone non registra su un supporto esterno.")
        case .gallery:
            format.isProRes ? proResOnThePhone(now) : nil
        case .noCopy:
            switch now.regia {
            case .notInUse: String(localized: "Senza la regia il video non resterebbe da nessuna parte.")
            case .byHand where format == .standard:
                String(localized: "L'invio automatico è spento: il video per la regia va in galleria.")
            case .byHand, .byItself:
                format == .standard ? nil : String(localized: "Solo con lo Standard: è il file che va in regia.")
            }
        }
    }

    /// Of ProRes on the phone at this size, 0 = none: 1080p up to 30 on the
    /// smaller ones, 1080p up to 60 and 4K up to 30 on the others.
    private static func topProRes(_ now: SaveConditions) -> Int {
        now.phone.isLarge ? (now.resolution == .uhd4K ? 30 : 60) : (now.resolution == .uhd4K ? 0 : 30)
    }

    /// «4K 30»: up to where the phone takes ProRes.
    public static func proResLimit(_ now: SaveConditions) -> String {
        let top = topProRes(now)
        return top == 0 ? "1080p 30" : "\(now.resolution.text) \(top)"
    }

    /// Why ProRes cannot stay on the phone, and what to do.
    private static func proResOnThePhone(_ now: SaveConditions) -> String? {
        guard now.fps > topProRes(now) else {
            guard !now.phone.hasRoomForProRes else { return nil }
            return now.hasDrives
                ? String(localized: "Per il ProRes serve libero almeno un decimo della memoria del telefono. Libera spazio, o usa un supporto esterno.")
                : String(localized: "Per il ProRes serve libero almeno un decimo della memoria del telefono. Libera spazio.")
        }
        let limit = proResLimit(now)
        return now.hasDrives
            ? String(localized: "Sul telefono il ProRes arriva a \(limit). Scendi a \(limit), o usa un supporto esterno.")
            : String(localized: "Sul telefono il ProRes arriva a \(limit). Scendi a \(limit).")
    }

    /// Why ProRes cannot go on a drive that was measured. Only above 4K 30,
    /// where Apple names a speed: below, a slow drive is only a warning.
    static func refusal(_ format: FileFormat, on speed: DriveSpeed?, _ now: SaveConditions) -> String? {
        guard case .proRes(let kind) = format.codec, DriveSpeed.apple(now.resolution, fps: now.fps) != nil else { return nil }
        return speed?.refusal(kind, now.resolution, fps: now.fps)
    }

    /// What is recorded in the place of what cannot be.
    static func instead(of format: FileFormat, _ now: SaveConditions) -> FileFormat {
        let lighter = format.withoutProRes
        return format.isProRes && refusal(lighter, now) == nil ? lighter : .standard
    }
}
