import Foundation

/// A LUT as the lists show it; the colours are in `LUTLibrary.table(_:)`.
public struct LUTItem: Sendable, Equatable, Identifiable {
    public enum Origin: String, Codable, Sendable {
        case builtIn, imported, created
    }

    /// What the settings and the presets keep (`CameraSettings.lutID`).
    public let id: String
    public let name: String
    public let origin: Origin
    /// `nil` for the built-in ones.
    public let addedAt: Date?
    /// The file is there but cannot be read: it does nothing on the picture;
    /// it can be renamed and deleted.
    public internal(set) var isDamaged = false

    /// Only these have the «···» menu.
    public var isEditable: Bool { origin != .builtIn }
    /// Only what was made here: an imported file is already the operator's.
    public var canExport: Bool { origin == .created && !isDamaged }

    /// The line under the name.
    public var originText: String {
        if isDamaged { return "File rovinato: eliminalo o importalo di nuovo" }
        return switch origin {
        case .builtIn: "Già nell'app"
        case .imported: "Importato da File"
        case .created: "Creato qui"
        }
    }

    static let builtIn = BuiltInLUT.allCases.map {
        LUTItem(id: $0.rawValue, name: $0.name, origin: .builtIn, addedAt: nil)
    }
}

/// Why a LUT was not imported, saved, renamed or deleted.
public enum LUTError: Error, Sendable, Equatable {
    /// iOS did not give the file.
    case unreadable
    /// Not a `.cube`, incomplete, or with something that is not a number.
    case damaged(CubeError)
    case oneDimensional
    /// Over 20 MB.
    case tooLarge
    /// More than 65 per side.
    case tooManyPoints(Int)
    case emptyName
    /// Longer than `LUTLibrary.maxNameLength`.
    case nameTooLong
    case nameTaken
    /// The app's own LUTs are not renamed nor deleted.
    case builtIn
    /// Only the LUTs made here are exported.
    case notCreatedHere
    case notFound
    /// The LUT is in the list, its file cannot be read.
    case damagedFile
    case diskFull
    case cannotWrite

    init(_ error: CubeError) {
        switch error {
        case .tooLarge: self = .tooLarge
        case .oneDimensional: self = .oneDimensional
        case .unsupportedSize(let size) where size > CubeLUT.sizes.upperBound: self = .tooManyPoints(size)
        default: self = .damaged(error)
        }
    }

    /// The reason, for the operator.
    /// - Parameter name: of the file or of the LUT it is about.
    public func explanation(for name: String) -> String {
        switch self {
        case .unreadable: "iOS non ha aperto «\(name)». Prova a sceglierlo di nuovo."
        case .damaged(.wrongCount(let expected, let found)) where found < expected:
            "«\(name)» è incompleto: mancano dei colori. Esportalo di nuovo dal programma con cui l'hai creato."
        case .damaged(.badLine(let line)):
            "«\(name)» è rovinato alla riga \(line). Esportalo di nuovo dal programma con cui l'hai creato."
        case .damaged: "«\(name)» non è un file .cube valido. Esportalo di nuovo dal programma con cui l'hai creato."
        case .oneDimensional: "«\(name)» è un LUT 1D. Serve un LUT 3D: scegli «3D» quando lo esporti."
        case .tooLarge: "«\(name)» supera 20 MB. Esportalo con 33 punti per lato."
        case .tooManyPoints(let size): "«\(name)» ha \(size) punti per lato, il massimo è 65. Esportalo con 33."
        case .emptyName: "Scrivi un nome."
        case .nameTooLong: "Il nome è troppo lungo: al massimo \(LUTLibrary.maxNameLength) caratteri."
        case .nameTaken: "C'è già un LUT «\(name)». Scegli un altro nome."
        case .builtIn: "«\(name)» fa parte dell'app: non si rinomina e non si elimina."
        case .notCreatedHere: "Si esportano solo i LUT creati qui: «\(name)» viene da un file."
        case .notFound: "«\(name)» non c'è più."
        case .damagedFile: "Il file di «\(name)» è rovinato. Eliminalo, poi importalo o crealo di nuovo."
        case .diskFull: "Spazio finito sul telefono: «\(name)» non è stato salvato. Libera spazio e riprova."
        case .cannotWrite: "Il telefono non ha salvato «\(name)». Riprova."
        }
    }
}
