import Foundation

/// A drive on the USB-C port, as iOS describes it.
public struct ExternalDrive: Sendable, Equatable, Identifiable {
    /// What the drive can be used for.
    public enum Fitness: Sendable, Equatable {
        case good
        /// iOS says so (`isNotRecommendedForCaptureUse`): allowed, with a warning.
        case slow
        case full
    }

    /// Kept free on a drive: the end of a file must always fit.
    public static let reserve = SpaceBudget.reserve

    public var id: String
    public var name: String
    /// `nil` = iOS cannot tell.
    public var freeBytes: Int64?
    public var isRecommended: Bool

    public init(id: String, name: String, freeBytes: Int64?, isRecommended: Bool) {
        self.id = id
        self.name = name
        self.freeBytes = freeBytes
        self.isRecommended = isRecommended
    }

    public var fitness: Fitness {
        if let freeBytes, freeBytes <= Self.reserve { return .full }
        return isRecommended ? .good : .slow
    }
}

public enum DriveAccess: Sendable, Equatable {
    case notAsked, denied, granted
}

public enum DriveError: Error, Sendable, Equatable {
    /// Not connected (any more).
    case missing
    case noPermission
    case full
    /// iOS gave no path for the next file.
    case noFile
}

/// The external drives: the phone's (`SystemDrives`) or a fake in the tests.
public protocol DriveProviding: Sendable {
    /// Whether this iPhone records on external drives at all.
    var isSupported: Bool { get }
    var access: DriveAccess { get }
    /// Asks the first time only; then it answers what was chosen.
    func requestAccess() async -> Bool
    /// Those connected now, with the free space of now.
    var drives: [ExternalDrive] { get }
    /// One element for every drive that comes or goes.
    func changes() -> AsyncStream<Void>
    /// A path for the next file: iOS gives the name, in the DCIM folder.
    func newFile(on id: String, extension: String) throws -> ScopedFile
    /// The file system of a file of `newFile`, made or not; its access open.
    func volume(at file: URL) -> DriveVolume?
}

extension DriveProviding {
    public func volume(at file: URL) -> DriveVolume? { DriveVolume(of: file) }

    public func drive(_ id: String) -> ExternalDrive? { drives.first { $0.id == id } }
}
