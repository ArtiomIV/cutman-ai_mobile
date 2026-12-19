import Foundation

/// The app's folder for part files: `<root>/<item id>/part-00000`, …
///
/// It lives in Application Support (never Caches or tmp: iOS may empty those
/// while a background transfer still reads the files) and is excluded from
/// backups: the parts are a temporary copy of a video the library already has.
public struct StagingArea: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// `Application Support/CutmanTransfer/staging` of the app.
    public static func applicationDefault() throws -> StagingArea {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return StagingArea(root: support.appendingPathComponent("CutmanTransfer/staging", isDirectory: true))
    }

    /// Creates the root (excluded from backup) if needed.
    public func prepareRoot() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    public func directory(for itemID: UUID) -> URL {
        root.appendingPathComponent(itemID.uuidString, isDirectory: true)
    }

    public static func partFileName(_ index: Int) -> String {
        "part-" + String(format: "%05d", index)
    }

    public func partURL(for itemID: UUID, index: Int) -> URL {
        directory(for: itemID).appendingPathComponent(Self.partFileName(index), isDirectory: false)
    }

    /// The indexes of the part files present for `itemID`.
    public func existingParts(for itemID: UUID) -> Set<Int> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory(for: itemID).path)) ?? []
        return Set(
            names.compactMap { name -> Int? in
                guard name.hasPrefix("part-"), name.count == 10 else { return nil }
                return Int(name.dropFirst(5))
            })
    }

    /// Deletes one part file; a missing file is not an error.
    public func removePart(for itemID: UUID, index: Int) {
        try? FileManager.default.removeItem(at: partURL(for: itemID, index: index))
    }

    /// Deletes every part file of `itemID`.
    public func removeAll(for itemID: UUID) {
        try? FileManager.default.removeItem(at: directory(for: itemID))
    }

    /// The item folders present on disk (to find leftovers of deleted items).
    public func itemIDsOnDisk() -> Set<UUID> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return Set(names.compactMap(UUID.init(uuidString:)))
    }

    /// Bytes of the files in `itemID`'s folder (the parts an earlier
    /// preparation left).
    public func bytesUsed(for itemID: UUID) -> Int64 {
        let folder = directory(for: itemID)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.reduce(Int64(0)) { sum, name in
            let size = try? FileManager.default.attributesOfItem(
                atPath: folder.appendingPathComponent(name).path)[.size] as? Int64
            return sum + (size ?? 0)
        }
    }

    /// Bytes used by every part file (shown in «Impostazioni»).
    public func bytesUsed() -> Int64 {
        guard
            let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }
}
