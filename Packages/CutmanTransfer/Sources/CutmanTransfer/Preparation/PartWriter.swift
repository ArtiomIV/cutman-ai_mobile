import CryptoKit
import Foundation

/// One part file written by `PartWriter`.
public struct PreparedPart: Sendable, Hashable, Codable {
    /// Zero-based, as in `PUT /uploads/{id}/parts/{n}`.
    public let index: Int
    public let length: Int64
    /// SHA-256 of the part's bytes, lowercase hex (`X-Part-SHA256`).
    public let sha256: String
}

/// What `PartWriter.finish()` produced: the whole file's size and hash, and
/// its parts in order.
public struct PreparedFile: Sendable, Hashable {
    public let size: Int64
    /// SHA-256 of the whole file, lowercase hex (`POST /uploads` `sha256`).
    public let sha256: String
    public let partSize: Int64
    public let parts: [PreparedPart]

    /// The plan these parts follow (always valid: `size` > 0).
    public var plan: PartPlan {
        // `finish()` refuses an empty file, and `partSize` is positive.
        (try? PartPlan(fileSize: size, partSize: partSize))!
    }
}

/// Splits a pushed stream of chunks into numbered part files of `partSize`
/// bytes, computing in ONE pass the SHA-256 of every part and of the whole
/// file (ARCHITETTURA § 5.1). Nothing else is copied: the disk holds about 1x
/// the video, never a full export plus the parts.
///
/// The total size is counted, not trusted from the source: PhotoKit has no
/// public file-size API, so the plan is built from what was actually read.
///
/// Thread safety: `append` is called from the source's thread (PhotoKit's
/// serial queue); every method takes the same lock.
public final class PartWriter: @unchecked Sendable {
    // @unchecked: all mutable state is touched only under `lock`.
    public let directory: URL
    public let partSize: Int64

    private let lock = NSLock()
    private var wholeHash = SHA256()
    private var partHash = SHA256()
    private var currentHandle: FileHandle?
    private var currentLength: Int64 = 0
    private var total: Int64 = 0
    private var parts: [PreparedPart] = []
    private var closed = false

    /// - Parameter directory: the item's staging folder; created if missing,
    ///   and any part file already in it is removed (a preparation always
    ///   starts from the first byte).
    public init(directory: URL, partSize: Int64 = PartPlan.defaultPartSize) throws(PreparationError) {
        precondition(partSize > 0, "part size must be positive")
        self.directory = directory
        self.partSize = partSize
        do {
            try? FileManager.default.removeItem(at: directory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw Self.map(error)
        }
    }

    /// Bytes received so far.
    public var bytesWritten: Int64 {
        lock.withLock { total }
    }

    /// Appends the next chunk of the file.
    public func append(_ data: Data) throws(PreparationError) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { throw .writerClosed }
        var offset = data.startIndex
        while offset < data.endIndex {
            if currentHandle == nil {
                try openNextPart()
            }
            let room = Int(partSize - currentLength)
            let end = data.index(offset, offsetBy: min(room, data.endIndex - offset))
            let slice = data[offset..<end]
            do {
                try currentHandle?.write(contentsOf: slice)
            } catch {
                failLocked()
                throw Self.map(error)
            }
            partHash.update(data: slice)
            wholeHash.update(data: slice)
            currentLength += Int64(slice.count)
            total += Int64(slice.count)
            offset = end
            if currentLength == partSize {
                try closeCurrentPart()
            }
        }
    }

    /// Closes the last part and returns the result. The writer cannot be
    /// used afterwards.
    public func finish() throws(PreparationError) -> PreparedFile {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { throw .writerClosed }
        if currentHandle != nil {
            try closeCurrentPart()
        }
        closed = true
        guard total > 0 else {
            try? FileManager.default.removeItem(at: directory)
            throw .emptySource
        }
        return PreparedFile(size: total, sha256: Self.hex(wholeHash.finalize()), partSize: partSize, parts: parts)
    }

    /// Stops and deletes every part file written so far.
    public func discard() {
        lock.withLock { failLocked() }
    }

    // MARK: - Under the lock

    private func openNextPart() throws(PreparationError) {
        let url = directory.appendingPathComponent(StagingArea.partFileName(parts.count), isDirectory: false)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            failLocked()
            throw .writeFailed
        }
        do {
            currentHandle = try FileHandle(forWritingTo: url)
        } catch {
            failLocked()
            throw Self.map(error)
        }
        currentLength = 0
        partHash = SHA256()
    }

    private func closeCurrentPart() throws(PreparationError) {
        do {
            try currentHandle?.synchronize()
            try currentHandle?.close()
        } catch {
            failLocked()
            throw Self.map(error)
        }
        currentHandle = nil
        parts.append(PreparedPart(index: parts.count, length: currentLength, sha256: Self.hex(partHash.finalize())))
        currentLength = 0
    }

    private func failLocked() {
        try? currentHandle?.close()
        currentHandle = nil
        closed = true
        try? FileManager.default.removeItem(at: directory)
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// A full disk becomes `notEnoughSpace`; anything else `writeFailed`.
    static func map(_ error: any Error) -> PreparationError {
        let ns = error as NSError
        let outOfSpace =
            (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC))
            || ((ns.userInfo[NSUnderlyingErrorKey] as? NSError).map {
                $0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC)
            } ?? false)
        return outOfSpace ? .notEnoughSpace(needed: nil, available: nil) : .writeFailed
    }
}
