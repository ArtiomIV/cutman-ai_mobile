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
/// start in the middle), but a kept part's bytes are compared with its
/// file as they come (streamed: no part is held in memory) and hashed,
/// not written again; from the first byte that differs the part is
/// written anew, and every later kept part is dropped. A part file whose
/// bytes are the source's is kept even if its recorded hash was stale.
/// The journal outlives `finish()`: the queue deletes it once the
/// prepared item is saved (`forgetJournal`), so a crash in between keeps
/// the parts.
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
    /// The file of the kept part being checked (`currentLength` of its
    /// bytes matched so far).
    private var verifyHandle: FileHandle?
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
            if currentHandle == nil, parts.count < kept.count {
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
                throw fail(error)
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
            let index = parts.count
            try? verifyHandle?.close()
            verifyHandle = nil
            if currentLength > 0 {
                // Its first bytes matched: the part ends there.
                do {
                    let handle = try FileHandle(forWritingTo: partURL(index))
                    try handle.truncate(atOffset: UInt64(currentLength))
                    try handle.synchronize()
                    try handle.close()
                } catch {
                    failLocked()
                    throw Self.map(error)
                }
                dropKept(from: index + 1)
                kept.removeSubrange(index...)
                parts.append(PreparedPart(index: index, length: currentLength, sha256: Self.hex(partHash.finalize())))
                currentLength = 0
            } else {
                dropKept(from: index)
            }
            try writeJournal()
        }
        return PreparedFile(size: total, sha256: Self.hex(wholeHash.finalize()), partSize: partSize, parts: parts)
    }

    /// Deletes the journal of `directory`: the queue calls it once the
    /// prepared item is saved (until then a relaunch keeps the parts).
    public static func forgetJournal(in directory: URL) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(journalName))
    }

    /// Stops and deletes every part file written so far.
    public func discard() {
        lock.withLock { failLocked() }
    }

    // MARK: - Under the lock

    /// Compares the next bytes with the kept part's file; returns where
    /// `data` goes on. At the first difference the part becomes the one
    /// being written (from the bytes matched so far).
    private func checkKept(_ data: Data, from offset: Data.Index) throws(PreparationError) -> Data.Index {
        let part = kept[parts.count]
        if verifyHandle == nil, currentLength == 0 {
            partHash = SHA256()
            verifyHandle = try? FileHandle(forReadingFrom: partURL(part.index))
        }
        let room = Int(part.length - currentLength)
        let end = data.index(offset, offsetBy: min(room, data.endIndex - offset))
        let slice = data[offset..<end]
        let onDisk = (try? verifyHandle?.read(upToCount: slice.count)) ?? nil
        guard let onDisk, onDisk == slice else {
            try rewriteKept(at: part.index)
            return offset  // the writing path takes the slice from here
        }
        partHash.update(data: slice)
        wholeHash.update(data: slice)
        currentLength += Int64(slice.count)
        total += Int64(slice.count)
        guard currentLength == part.length else { return end }
        try? verifyHandle?.close()
        verifyHandle = nil
        let digest = Self.hex(partHash.finalize())
        partHash = SHA256()
        currentLength = 0
        parts.append(PreparedPart(index: part.index, length: part.length, sha256: digest))
        resumed += part.length
        // The file is the source's bytes; a stale record is corrected.
        if digest != part.sha256 { try writeJournal() }
        return end
    }

    /// The kept part at `index` differs from the source from byte
    /// `currentLength` on: the later kept parts are dropped, and the part
    /// is written on from there (its first bytes matched, its hash runs on).
    private func rewriteKept(at index: Int) throws(PreparationError) {
        try? verifyHandle?.close()
        verifyHandle = nil
        dropKept(from: index + 1)
        kept.removeSubrange(index...)
        try writeJournal()
        let url = partURL(index)
        do {
            if !FileManager.default.fileExists(atPath: url.path) {
                guard currentLength == 0, FileManager.default.createFile(atPath: url.path, contents: nil) else {
                    failLocked()
                    throw PreparationError.writeFailed
                }
            }
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(currentLength))
            try handle.seekToEnd()
            currentHandle = handle
        } catch let error as PreparationError {
            throw error
        } catch {
            throw fail(error)
        }
    }

    /// Forgets (and deletes) the kept parts from `index` on.
    private func dropKept(from index: Int) {
        guard index < kept.count else { return }
        for part in kept[index...] {
            try? FileManager.default.removeItem(at: partURL(part.index))
        }
        kept.removeSubrange(index...)
    }

    private func partURL(_ index: Int) -> URL {
        directory.appendingPathComponent(StagingArea.partFileName(index), isDirectory: false)
    }

    /// Records the full parts on disk (after their files are synced).
    private func writeJournal() throws(PreparationError) {
        let full = parts.filter { $0.length == partSize }
        guard let data = try? JSONEncoder().encode(Journal(partSize: partSize, parts: full)) else { return }
        do {
            try data.write(to: directory.appendingPathComponent(Self.journalName), options: .atomic)
        } catch {
            throw fail(error)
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
            throw fail(error)
        }
        currentLength = 0
        partHash = SHA256()
    }

    private func closeCurrentPart() throws(PreparationError) {
        do {
            try currentHandle?.synchronize()
            try currentHandle?.close()
        } catch {
            throw fail(error)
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
        try? verifyHandle?.close()
        verifyHandle = nil
        closed = true
        try? FileManager.default.removeItem(at: directory)
    }

    /// A write that failed: a full disk keeps the full parts recorded in
    /// the journal (only the part being written goes), so the next try
    /// goes on from them; any other error empties the folder.
    private func fail(_ error: any Error) -> PreparationError {
        let mapped = Self.map(error)
        guard case .notEnoughSpace = mapped else {
            failLocked()
            return mapped
        }
        try? currentHandle?.close()
        currentHandle = nil
        try? verifyHandle?.close()
        verifyHandle = nil
        closed = true
        try? FileManager.default.removeItem(at: partURL(parts.count))
        return mapped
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
