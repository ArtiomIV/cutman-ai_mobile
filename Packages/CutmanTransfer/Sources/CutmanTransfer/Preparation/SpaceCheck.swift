import Foundation

/// Why preparing the parts of a video stopped.
public enum PreparationError: Error, Sendable, Equatable {
    /// The phone does not have room for the parts plus the margin.
    /// `needed` and `available` are bytes; `needed` is `nil` when the file's
    /// size was not known in advance (the disk filled up while writing).
    case notEnoughSpace(needed: Int64?, available: Int64?)
    /// The source delivered no byte at all.
    case emptySource
    /// The source failed (see `ChunkSourceError`).
    case source(ChunkSourceError)
    /// Writing a part file failed for another reason than a full disk.
    case writeFailed
    /// The writer was already finished or discarded.
    case writerClosed
}

/// Reads how many bytes the phone can still use.
public protocol FreeSpaceProbe: Sendable {
    /// Bytes available at the volume of `url`, `nil` when the system does not say.
    func availableBytes(at url: URL) -> Int64?
}

/// The real probe: `volumeAvailableCapacityForImportantUsage`, the figure
/// iOS uses for user-initiated work (it counts space iOS can purge).
public struct VolumeFreeSpace: FreeSpaceProbe {
    public init() {}

    public func availableBytes(at url: URL) -> Int64? {
        // The staging folder may not exist yet: ask its nearest existing parent.
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe = probe.deletingLastPathComponent()
        }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

/// The rule before preparing a video (ARCHITETTURA § 5.1): the parts are a
/// full copy of the file, so the phone needs the file's size plus a margin
/// of 1 GiB, which keeps the phone usable (and the camera recording, from M5).
public enum SpaceCheck {
    public static let margin: Int64 = 1024 * 1024 * 1024

    /// - Parameters:
    ///   - fileSize: the file's size when known in advance; `nil` checks the
    ///     margin only (the writer still stops cleanly if the disk fills up).
    ///   - alreadyOnDisk: bytes of this file's parts already written (an
    ///     earlier attempt): they need no new room.
    /// - Throws: `PreparationError.notEnoughSpace` when there is not enough
    ///   room, or when the system does not report the free space at all.
    public static func check(
        fileSize: Int64?, alreadyOnDisk: Int64 = 0, at url: URL, probe: any FreeSpaceProbe
    ) throws(PreparationError) {
        let toWrite = fileSize.map { max(0, $0 - max(0, alreadyOnDisk)) }
        let needed = (toWrite ?? 0) + margin
        guard let available = probe.availableBytes(at: url) else {
            throw .notEnoughSpace(needed: toWrite.map { $0 + margin }, available: nil)
        }
        guard available >= needed else {
            throw .notEnoughSpace(needed: toWrite.map { $0 + margin }, available: available)
        }
    }
}
