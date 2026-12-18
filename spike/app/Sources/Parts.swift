// M0 spike (T16.2), THROWAWAY: splitting a stream into part files + sha256.
import CryptoKit
import Foundation
import Photos
import SwiftUI
import UniformTypeIdentifiers

/// Receives the bytes of a video in order and writes them as numbered part
/// files of `partSize` bytes, hashing each part and the whole stream.
final class PartWriter: @unchecked Sendable {
    let directory: URL
    let partSize: Int
    private let lock = NSLock()
    private var handle: FileHandle?
    private var part = 0
    private var inPart = 0
    private var partHasher = SHA256()
    private var fullHasher = SHA256()
    private var hashes: [String] = []
    private var total: Int64 = 0
    private var failure: (any Error)?

    init(directory: URL, partSize: Int) throws {
        self.directory = directory
        self.partSize = partSize
        try Paths.makeDirectory(directory)
    }

    var bytesWritten: Int64 { lock.withLock { total } }

    func append(_ data: Data) throws {
        try lock.withLock {
            if let failure { throw failure }
            do {
                var offset = data.startIndex
                while offset < data.endIndex {
                    if handle == nil { try openPart() }
                    let count = min(partSize - inPart, data.endIndex - offset)
                    let slice = data[offset..<(offset + count)]
                    try handle?.write(contentsOf: slice)
                    partHasher.update(data: slice)
                    fullHasher.update(data: slice)
                    inPart += count
                    total += Int64(count)
                    offset += count
                    if inPart == partSize { try closePart() }
                }
            } catch {
                failure = error
                throw error
            }
        }
    }

    /// Size, per-part sha256 (hex) and whole-file sha256 (hex).
    func finish() throws -> (size: Int64, partHashes: [String], sha256: String) {
        try lock.withLock {
            if let failure { throw failure }
            if handle != nil { try closePart() }
            return (total, hashes, fullHasher.finalize().hex)
        }
    }

    private func openPart() throws {
        let url = directory.appending(path: String(format: "%05d.part", part))
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: Paths.protection) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        handle = try FileHandle(forWritingTo: url)
        inPart = 0
        partHasher = SHA256()
    }

    private func closePart() throws {
        try handle?.close()
        handle = nil
        hashes.append(partHasher.finalize().hex)
        part += 1
        inPart = 0
    }
}

enum SourceError: LocalizedError {
    case empty
    case noOriginal(String)
    case iCloud

    var errorDescription: String? {
        switch self {
        case .empty: "Il file è vuoto"
        case .noOriginal(let detail): "Originale non trovato: \(detail)"
        case .iCloud: "L'originale è su iCloud e non è sul telefono"
        }
    }
}

/// The bytes to send: synthetic, a file, or a Photos asset's original resource.
enum Producer {
    /// Pseudo-random bytes (not compressible): one random 4 MB block, with the
    /// block's index written in its first bytes so no two blocks are equal.
    static func synthetic(bytes: Int64, into writer: PartWriter) throws {
        let blockSize = 4 * 1024 * 1024
        var generator = SystemRandomNumberGenerator()
        var block = [UInt8](repeating: 0, count: blockSize)
        for index in stride(from: 0, to: blockSize, by: 8) {
            withUnsafeBytes(of: generator.next() as UInt64) { raw in
                for offset in 0..<8 { block[index + offset] = raw[offset] }
            }
        }
        var written: Int64 = 0
        var counter: UInt64 = 0
        while written < bytes {
            try autoreleasepool {
                withUnsafeBytes(of: counter.bigEndian) { raw in
                    for offset in 0..<8 { block[offset] = raw[offset] }
                }
                let count = Int(min(Int64(blockSize), bytes - written))
                try writer.append(Data(block[0..<count]))
                written += Int64(count)
                counter += 1
            }
        }
    }

    static func file(_ url: URL, into writer: PartWriter) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        while true {
            let done = try autoreleasepool { () -> Bool in
                guard let chunk = try handle.read(upToCount: 8 * 1024 * 1024), !chunk.isEmpty else { return true }
                try writer.append(chunk)
                return false
            }
            if done { break }
        }
    }

    /// The asset's ORIGINAL video resource (`.video`, never re-encoded),
    /// streamed into the writer. iCloud downloads are not allowed: a video
    /// whose original is only in iCloud is reported, not waited for.
    static func asset(localIdentifier: String, into writer: PartWriter) async throws -> (name: String, detail: String) {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            throw SourceError.noOriginal("asset non accessibile (permesso galleria?)")
        }
        let resources = PHAssetResource.assetResources(for: asset)
        let kinds = resources.map { "\($0.type.rawValue):\($0.uniformTypeIdentifier)" }.joined(separator: " ")
        guard let original = resources.first(where: { $0.type == .video }) else {
            throw SourceError.noOriginal("nessuna risorsa .video (\(kinds))")
        }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            PHAssetResourceManager.default().requestData(
                for: original, options: options,
                dataReceivedHandler: { data in
                    try? writer.append(data)  // a write error is kept by the writer and rethrown by finish()
                },
                completionHandler: { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                })
        }
        let detail =
            "original resource \(original.uniformTypeIdentifier), \(asset.pixelWidth)x\(asset.pixelHeight), "
            + "\(String(format: "%.1f", asset.duration)) s, resources: \(kinds)"
        return (original.originalFilename, detail)
    }
}

/// PhotosPicker fallback (no library permission): the picker's own copy of
/// the file, with `preferredItemEncoding: .current` (no transcoding asked).
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let directory = FileManager.default.temporaryDirectory.appending(path: "picked", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let copy = directory.appending(path: received.file.lastPathComponent)
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}
