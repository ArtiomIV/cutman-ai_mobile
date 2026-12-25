import Foundation

/// The file system of a drive, as far as iOS tells.
public struct DriveVolume: Codable, Sendable, Equatable {
    /// In the words of iOS: «ExFAT».
    public var format: String?
    public var isReadOnly: Bool?
    public var maximumFileSize: Int?

    public init(format: String? = nil, isReadOnly: Bool? = nil, maximumFileSize: Int? = nil) {
        self.format = format
        self.isReadOnly = isReadOnly
        self.maximumFileSize = maximumFileSize
    }

    /// - Parameter file: also one that could not be made: then its folder, or
    ///   the one above, says it.
    /// - Returns: `nil` = the drive is not there. Never the phone's own file
    ///   systems, one of which is read-only.
    public init?(of file: URL) {
        func device(_ path: String) -> dev_t? {
            var info = stat()
            return stat(path, &info) == 0 ? info.st_dev : nil
        }
        // A fresh URL: resource values are cached per URL instance.
        var place = URL(fileURLWithPath: file.path)
        while device(place.path) == nil, place.path != "/" { place.deleteLastPathComponent() }
        guard let here = device(place.path), here != device("/"), here != device(NSHomeDirectory()) else { return nil }
        let values = try? place.resourceValues(forKeys: [
            .volumeLocalizedFormatDescriptionKey, .volumeIsReadOnlyKey, .volumeMaximumFileSizeKey,
        ])
        self.init(
            format: values?.volumeLocalizedFormatDescription, isReadOnly: values?.volumeIsReadOnly,
            maximumFileSize: values?.volumeMaximumFileSize)
    }

    /// iOS may say 0 for «none»: no file system in use stops below this.
    static let leastMaximum = 1_000_000_000

    /// It says a maximum, and it cannot be one.
    var hasOddMaximum: Bool { maximumFileSize.map { $0 < Self.leastMaximum } ?? false }

    /// Where a file must end and the next begin. FAT32 stops at 4 GB, exFAT
    /// and APFS never: there the operator's file is one, however long.
    var fileLimit: Int64 {
        guard let maximumFileSize, !hasOddMaximum else { return .max }
        return Int64(maximumFileSize - maximumFileSize / 20)
    }
}
