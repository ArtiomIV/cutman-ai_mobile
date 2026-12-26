import Foundation

/// A video the app recorded on an external drive, as the list shows it. Only
/// what `RecordingStore` knows is ever one: the drive itself is never listed.
public struct DriveVideo: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable {
        case ready
        /// It is ours, and nothing in it can be played.
        case unplayable
        /// Not to be touched now.
        case inUse(Use)
        /// Its drive is here and the file is not: only the note is left.
        case gone
        /// There is a file, and nobody can say it is still the one recorded.
        case changed
    }

    public enum Use: Sendable, Equatable {
        case writing, makingStandard
    }

    public let id: UUID
    public var driveName: String
    public var fileName: String
    public var startedAt: Date
    public var format: SaveFormat
    /// `nil` = not known.
    public var bytes: Int64?
    /// `nil` = not read yet.
    public var seconds: Double?
    public var state: State

    /// It can be deleted from the drive.
    public var isDeletable: Bool { state == .ready || state == .unplayable }
    /// Only the note about it can go, from the phone.
    public var isOnlyNote: Bool { state == .gone || state == .changed }
}

/// Why a video of a drive was not opened, or not deleted.
public enum DriveRefusal: Error, Sendable, Equatable {
    /// The camera records.
    case recording
    case inUse(DriveVideo.Use)
    case gone, changed
    /// Its drive is not connected (any more).
    case disconnected
    /// iOS, or the drive, does not let the app delete there.
    case notAllowed
    case failed
}

/// What became of the videos the operator wanted to delete.
public struct DriveDeletion: Sendable, Equatable {
    public struct Kept: Sendable, Equatable, Identifiable {
        public var video: DriveVideo
        public var why: DriveRefusal
        public var id: UUID { video.id }
    }

    public internal(set) var deleted: [DriveVideo] = []
    public internal(set) var kept: [Kept] = []

    public var freedBytes: Int64 { deleted.reduce(0) { $0 + ($1.bytes ?? 0) } }
}
