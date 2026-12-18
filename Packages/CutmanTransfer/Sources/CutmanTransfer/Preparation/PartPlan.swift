/// Why a ``PartPlan`` could not be made.
public enum PartPlanError: Error, Equatable, Sendable {
    /// The file size was zero or negative: there is nothing to send.
    case fileSizeNotPositive(Int64)
    /// The part size was zero or negative.
    case partSizeNotPositive(Int64)
}

/// How a file is split into numbered parts (ARCHITETTURA § 5.1).
///
/// Every part has `partSize` bytes except the last one, which holds the
/// remainder. Part indices here are zero-based (`0..<partCount`); how they map
/// to the `{n}` of `PUT /uploads/{id}/parts/{n}` is fixed by the server
/// contract, not by this type.
public struct PartPlan: Sendable, Hashable {
    /// Default part size: 64 MiB ("about 64 MB" in ARCHITETTURA § 5.1).
    public static let defaultPartSize: Int64 = 64 * 1024 * 1024

    /// Size of the whole file in bytes, always greater than zero.
    public let fileSize: Int64
    /// Size of every part but the last, in bytes, always greater than zero.
    public let partSize: Int64
    /// Number of parts, always at least 1.
    public let partCount: Int

    /// Plans the parts of a file of `fileSize` bytes.
    ///
    /// - Throws: ``PartPlanError`` when either size is zero or negative.
    public init(fileSize: Int64, partSize: Int64 = PartPlan.defaultPartSize) throws(PartPlanError) {
        guard fileSize > 0 else { throw .fileSizeNotPositive(fileSize) }
        guard partSize > 0 else { throw .partSizeNotPositive(partSize) }
        self.fileSize = fileSize
        self.partSize = partSize
        // Division plus remainder check: `(size + part - 1) / part` overflows
        // for sizes close to Int64.max.
        let whole = fileSize / partSize
        self.partCount = Int(fileSize % partSize == 0 ? whole : whole + 1)
    }

    /// Byte range of the part at zero-based `index`, or `nil` when the index
    /// is outside `0..<partCount`.
    public func range(ofPart index: Int) -> Range<Int64>? {
        guard index >= 0, index < partCount else { return nil }
        let start = Int64(index) * partSize
        let end = index == partCount - 1 ? fileSize : start + partSize
        return start..<end
    }

    /// Byte ranges of all parts, in order. Together they cover the file once.
    public var ranges: [Range<Int64>] {
        (0..<partCount).compactMap { range(ofPart: $0) }
    }
}

extension PartPlan {
    /// The part sizes the server accepts in `POST /uploads`: 8 MiB to 256 MiB
    /// (openapi.json `UploadCreate.part_size`). A file smaller than 8 MiB
    /// still declares at least 8 MiB and travels as one short part.
    public static let contractPartSizes: ClosedRange<Int64> = (8 * 1024 * 1024)...(256 * 1024 * 1024)

    /// The largest file the server accepts: 20 GB (PROTOCOL.md § 8, `413 file_too_large`).
    public static let contractMaxFileSize: Int64 = 20_000_000_000

    /// Whether `POST /uploads` would accept this plan's sizes.
    public var fitsContract: Bool {
        Self.contractPartSizes.contains(partSize) && fileSize <= Self.contractMaxFileSize
    }

    /// Length of the part at zero-based `index`, or `nil` outside `0..<partCount`.
    public func length(ofPart index: Int) -> Int64? {
        range(ofPart: index).map { $0.upperBound - $0.lowerBound }
    }
}
