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
///
/// Resumable (T16.13, a preparation cut short by iOS): every full part is
/// recorded in `parts.json` once its file is on disk. A writer made with
/// `resume: true` keeps those parts: the source is read again from the
/// first byte (the whole file's hash needs every byte, and PhotoKit cannot
/// start in the middle), but a kept part's bytes are only hashed, not
/// written again, and checked against the recorded hash; the first one
/// that differs is written anew and every later one dropped.
public final class PartWriter: @unchecked Sendable {
    // @unchecked: all mutable state is touched only under `lock`.
    public let directory: URL
    public let partSize: Int64

    static let journalName = "parts.json"

    private struct Journal: Codable {
        let partSize: Int64
        let parts: [PreparedPart]
    }

    private let lock = NSLock()
    private var wholeHash = SHA256()
    private var partHash = SHA256()
    private var currentHandle: FileHandle?
    private var currentLength: Int64 = 0
    private var total: Int64 = 0
    private var parts: [PreparedPart] = []
    private var closed = false
    /// Parts of an earlier attempt still to be checked (`resume`).
    private var kept: [PreparedPart] = []
    /// The bytes of the kept part being checked (written only if it differs).
    private var checking = Data()
    private var resumed: Int64 = 0

    /// - Parameters:
    ///   - directory: the item's staging folder; created if missing.
    ///   - resume: keep the full parts an earlier writer recorded in this
    ///     folder; otherwise (and for anything not recorded) the folder is
    ///     emptied (a preparation starts from the first byte).
    public init(directory: URL, partSize: Int64 = PartPlan.defaultPartSize, resume: Bool = false)
        throws(PreparationError)
    {
        precondition(partSize > 0, "part size must be positive")
        self.directory = directory
        self.partSize = partSize
        let kept = resume ? Self.keptParts(in: directory, partSize: partSize) : []
        do {
            if kept.isEmpty {
                try? FileManager.default.removeItem(at: directory)
            } else {
                let keep = Set(kept.map { StagingArea.partFileName($0.index) } + [Self.journalName])
                for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
                where !keep.contains(name) {
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
                }
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw Self.map(error)
        }
        self.kept = kept
    }

    /// Bytes received so far.
    public var bytesWritten: Int64 {
        lock.withLock { total }
    }

    /// Bytes of this preparation that an earlier attempt had already
    /// written (checked, not written again).
    public var bytesResumed: Int64 {
        lock.withLock { resumed }
    }

    /// The full parts recorded in `directory`, in order from part 0, whose
    /// files are there with the recorded length (the rest is not trusted).
    private static func keptParts(in directory: URL, partSize: Int64) -> [PreparedPart] {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(journalName)),
            let journal = try? JSONDecoder().decode(Journal.self, from: data), journal.partSize == partSize
        else { return [] }
        var kept: [PreparedPart] = []
        for part in journal.parts {
            guard part.index == kept.count, part.length == partSize else { break }
            let url = directory.appendingPathComponent(StagingArea.partFileName(part.index))
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil
            guard size == partSize else { break }
            kept.append(part)
        }
        return kept
    }

    /// Appends the next chunk of the file.
    public func append(_ data: Data) throws(PreparationError) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { throw .writerClosed }
        var offset = data.startIndex
        while offset < data.endIndex {
            if parts.count < kept.count {
                offset = try checkKept(data, from: offset)
                continue
            }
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
        if parts.count < kept.count {
            // The source ended inside the parts kept: it is not the same file.
            dropKept(from: parts.count)
            if !checking.isEmpty {
                try writePart(checking, index: parts.count)
                parts.append(
                    PreparedPart(
                        index: parts.count, length: Int64(checking.count), sha256: Self.hex(partHash.finalize())))
                checking = Data()
            }
        }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.journalName))
        return PreparedFile(size: total, sha256: Self.hex(wholeHash.finalize()), partSize: partSize, parts: parts)
    }

    /// Stops and deletes every part file written so far.
    public func discard() {
        lock.withLock { failLocked() }
    }

    // MARK: - Under the lock

    /// Feeds the kept part being checked; returns where `data` goes on.
    private func checkKept(_ data: Data, from offset: Data.Index) throws(PreparationError) -> Data.Index {
        let part = kept[parts.count]
        let room = Int(part.length) - checking.count
        let end = data.index(offset, offsetBy: min(room, data.endIndex - offset))
        let slice = data[offset..<end]
        checking.append(slice)
        partHash.update(data: slice)
        wholeHash.update(data: slice)
        total += Int64(slice.count)
        guard checking.count == Int(part.length) else { return end }
        let digest = Self.hex(partHash.finalize())
        partHash = SHA256()
        if digest == part.sha256 {
            parts.append(part)
            resumed += part.length
        } else {
            // Not the bytes of the earlier attempt: written anew, and
            // nothing after it is trusted.
            dropKept(from: part.index)
            try writePart(checking, index: part.index)
            parts.append(PreparedPart(index: part.index, length: part.length, sha256: digest))
            try writeJournal()
        }
        checking = Data()
        return end
    }

    /// Forgets (and deletes) the kept parts from `index` on.
    private func dropKept(from index: Int) {
        for part in kept[index...] {
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent(StagingArea.partFileName(part.index)))
        }
        kept.removeSubrange(index...)
    }

    private func writePart(_ data: Data, index: Int) throws(PreparationError) {
        let url = directory.appendingPathComponent(StagingArea.partFileName(index), isDirectory: false)
        do {
            try data.write(to: url)
        } catch {
            failLocked()
            throw Self.map(error)
        }
    }

    /// Records the full parts on disk (after their files are synced).
    private func writeJournal() throws(PreparationError) {
        let full = parts.filter { $0.length == partSize }
        guard let data = try? JSONEncoder().encode(Journal(partSize: partSize, parts: full)) else { return }
        do {
            try data.write(to: directory.appendingPathComponent(Self.journalName), options: .atomic)
        } catch {
            failLocked()
            throw Self.map(error)
        }
    }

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
        let full = currentLength == partSize
        currentLength = 0
        if full { try writeJournal() }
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
