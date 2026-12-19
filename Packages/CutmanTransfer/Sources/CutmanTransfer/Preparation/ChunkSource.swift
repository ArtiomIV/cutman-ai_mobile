import Foundation

/// Where the bytes of a video come from: the photo library today
/// (CutmanLibrary, glued in by the app), the camera from M5. CutmanTransfer
/// does not know either (CLAUDE.md rule 3).
///
/// The source PUSHES the file in order, one chunk at a time, by calling
/// `onChunk` synchronously; it must not call it again before the previous
/// call returned. That is the back-pressure: PhotoKit's data handler has no
/// flow control, so the part writer runs inside it and a slow disk slows the
/// read instead of filling memory. When `onChunk` throws, the source stops
/// reading and rethrows that error.
public protocol ChunkSource: Sendable {
    func read(_ onChunk: @escaping @Sendable (Data) throws -> Void) async throws
}

/// Why a source could not deliver the file. A source throws these; any other
/// error is treated as `unreadable`.
public enum ChunkSourceError: Error, Sendable, Equatable {
    /// The original is only in iCloud and the phone may not download it
    /// (evening venues may have no internet).
    case notOnDevice
    /// The original is gone or cannot be read (deleted from the library,
    /// no original resource, PhotoKit failure).
    case unreadable
    /// The read was stopped from outside (the end of a background wake, a
    /// cancelled task): nothing is wrong with the video, it goes on later.
    case cancelled
}

/// A source over a file on disk, read in chunks of `chunkSize` bytes (the
/// camera's recordings, tests).
public struct FileChunkSource: ChunkSource {
    public let url: URL
    public let chunkSize: Int

    public init(url: URL, chunkSize: Int = 1024 * 1024) {
        self.url = url
        self.chunkSize = max(1, chunkSize)
    }

    public func read(_ onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ChunkSourceError.unreadable
        }
        defer { try? handle.close() }
        while true {
            let chunk: Data?
            do {
                chunk = try handle.read(upToCount: chunkSize)
            } catch {
                throw ChunkSourceError.unreadable
            }
            guard let chunk, !chunk.isEmpty else { return }
            try onChunk(chunk)
        }
    }
}
