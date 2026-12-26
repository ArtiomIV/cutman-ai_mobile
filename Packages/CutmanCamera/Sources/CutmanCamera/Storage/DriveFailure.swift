import Foundation

/// Why a drive did not take a file. For whoever looks for the reason later,
/// with the phone on a cable: nothing here leaves it by itself.
struct DriveFailure: Codable, Sendable, Equatable {
    enum Work: String, Codable, Sendable {
        case take, writeCheck, speedTest, delete
    }

    enum Stage: String, Codable, Sendable {
        /// iOS gave no path.
        case newFile
        case create, write
        /// The writer of a movie: opened, fed, closed.
        case start, append, finish
        /// A video the operator wanted to delete.
        case delete
        /// No error: the largest file it says it takes makes no sense.
        case sizeLimit
    }

    var date = Date()
    var work: Work
    var stage: Stage
    /// The error, then those under it.
    var causes: [ErrorCause] = []
    var format: FileFormat?
    /// «3840x2160».
    var size: String?
    var fps: Int?
    /// `nil` = there was no path to ask about, or the drive was gone.
    var volume: DriveVolume?
}

typealias DriveFailureLog = FailureLog<DriveFailure>

extension FailureLog where Entry == DriveFailure {
    /// - Parameter folder: on the phone, not on the drive.
    init(folder: URL) { self.init(file: folder.appendingPathComponent("drive-failures.json")) }
}
