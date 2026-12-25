import Foundation

/// Why a drive did not take a file. For whoever looks for the reason later,
/// with the phone on a cable: nothing here leaves it by itself.
struct DriveFailure: Codable, Sendable, Equatable {
    enum Work: String, Codable, Sendable {
        case take, writeCheck, speedTest
    }

    enum Stage: String, Codable, Sendable {
        /// iOS gave no path.
        case newFile
        case create, write
        /// The writer of a movie: opened, fed, closed.
        case start, append, finish
        /// No error: the largest file it says it takes makes no sense.
        case sizeLimit
    }

    var date = Date()
    var work: Work
    var stage: Stage
    /// The error, then those under it.
    var causes: [ErrorCause] = []
    var format: SaveFormat?
    /// «3840x2160».
    var size: String?
    var fps: Int?
    /// `nil` = there was no path to ask about, or the drive was gone.
    var volume: DriveVolume?
}

/// The last ones, in a file on the phone.
struct DriveFailureLog: Sendable {
    static let most = 20
    /// Takes and tests write from their own queues.
    private static let lock = NSLock()

    let file: URL

    /// - Parameter folder: on the phone, not on the drive.
    init(folder: URL) { file = folder.appendingPathComponent("drive-failures.json") }

    /// The oldest first.
    var all: [DriveFailure] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([DriveFailure].self, from: Data(contentsOf: file))) ?? []
    }

    func add(_ failure: DriveFailure) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        Self.lock.withLock {
            try? encoder.encode((all + [failure]).suffix(Self.most)).write(to: file, options: .atomic)
        }
    }
}
