import Foundation

/// «Salva»: the file the operator keeps. The regia always receives Standard.
public enum SaveFormat: String, Codable, Sendable, CaseIterable {
    /// HEVC 8 bit Rec.709, with the LUT when «LUT nel video» is on.
    case standard
    /// HEVC 10 bit Apple Log, never a LUT.
    case log
    /// ProRes 422 HQ Apple Log, only on an external drive.
    case logProRes

    /// The sensor must give Apple Log.
    public var isLog: Bool { self != .standard }

    public var name: String {
        switch self {
        case .standard: "Standard"
        case .log: "Log"
        case .logProRes: "Log ProRes"
        }
    }

    public var detail: String {
        switch self {
        case .standard: String(localized: "Colori pronti, file leggero. Per pubblicare subito.")
        case .log: String(localized: "Immagine piatta, più margine sui colori. Per il montaggio.")
        case .logProRes: String(localized: "Il massimo per il montaggio. Circa 6 GB al minuto in 4K 30, solo su SSD.")
        }
    }
}

/// «Dove salvare». Not in the presets: it depends on what is connected.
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
