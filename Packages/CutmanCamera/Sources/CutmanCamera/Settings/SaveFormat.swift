import Foundation

/// «Qualità»: the file the operator keeps. The regia always receives Standard.
public enum SaveFormat: String, Codable, Sendable, CaseIterable {
    /// HEVC 8 bit Rec.709, with the LUT when «LUT nel video» is on.
    case standard
    /// HEVC 10 bit Apple Log, never a LUT.
    case log
    /// ProRes 422 HQ Apple Log.
    case logProRes
    /// `CameraSettings.custom`.
    case custom

    public var name: String {
        switch self {
        case .standard: "Standard"
        case .log: "Log"
        case .logProRes: "Log ProRes"
        case .custom: String(localized: "Personalizzato")
        }
    }

    public var detail: String {
        switch self {
        case .standard: String(localized: "Colori pronti, file leggero")
        case .log: String(localized: "Immagine piatta, per il montaggio")
        case .logProRes: String(localized: "Il massimo per il montaggio")
        case .custom: String(localized: "Codec, colore e bitrate li scegli tu")
        }
    }
}

/// «Personalizzato». Every choice stays where it was put, also while another
/// one makes it of no use.
public struct CustomFormat: Codable, Sendable {
    public var codec = CodecFamily.hevc
    public var proRes = ProResKind.plain
    public var colour = VideoColour.rec709
    /// Millions of bits a second.
    public var megabits = 60

    public static let megabits = 10...200
    /// «Bassa», «Media», «Alta», «Max».
    public static let stops = [15, 30, 60, 120]

    public init() {}

    /// See `TolerantDecoding.swift`.
    public init(from decoder: any Decoder) throws {
        self.init()
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        codec = saved.tolerant(.codec, codec)
        proRes = saved.tolerant(.proRes, proRes)
        colour = saved.tolerant(.colour, colour)
        megabits = saved.tolerant(.megabits, megabits)
    }

    public var file: FileFormat {
        switch codec {
        case .hevc: FileFormat(.hevc, colour, megabits: megabits.clamped(to: Self.megabits))
        case .h264: FileFormat(.h264, .rec709, megabits: megabits.clamped(to: Self.megabits))
        case .proRes: FileFormat(.proRes(proRes), colour)
        }
    }
}

extension CustomFormat: Equatable {
    /// By the file: a choice of no use now is not a change of a preset.
    public static func == (one: Self, other: Self) -> Bool { one.file == other.file }
}

extension CameraSettings {
    /// What the file the operator keeps is made of.
    public var fileFormat: FileFormat {
        switch saveFormat {
        case .standard: .standard
        case .log: .log
        case .logProRes: .logProRes
        case .custom: custom.file
        }
    }
}

/// «File»: where. Not in the presets: it depends on what is connected.
public enum SaveTarget: Codable, Sendable, Equatable {
    /// A drive, also when it is not connected now. The name is the one it had.
    case drive(id: String, name: String)
    case gallery
    case noCopy

    /// What «Copia in galleria», which this replaces, meant.
    public init(galleryCopy: Bool) { self = galleryCopy ? .gallery : .noCopy }

    public var name: String {
        switch self {
        case .drive(_, let name): name
        case .gallery: String(localized: "Galleria")
        case .noCopy: String(localized: "Solo regia")
        }
    }

    public var driveID: String? {
        if case .drive(let id, _) = self { id } else { nil }
    }
}
