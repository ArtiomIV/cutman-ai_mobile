import CutmanLibrary
import CutmanTransfer
import Foundation

/// The bytes of a library video for the transfer queue. The two packages do
/// not know each other (CLAUDE.md rule 3): the app joins them here.
struct PhotoChunkSource: ChunkSource {
    let localIdentifier: String
    let library: VideoLibrary

    init(localIdentifier: String, library: VideoLibrary = VideoLibrary()) {
        self.localIdentifier = localIdentifier
        self.library = library
    }

    func read(_ onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        do {
            try await library.readOriginal(of: localIdentifier, onChunk: onChunk)
        } catch let error as OriginalReadError {
            // Any other error is the consumer's own (`onChunk` threw it): it
            // passes through unchanged.
            switch error {
            case .notOnDevice: throw ChunkSourceError.notOnDevice
            // Stopped from outside (the end of a wake): not the video's fault.
            case .cancelled: throw ChunkSourceError.cancelled
            case .notFound, .failed: throw ChunkSourceError.unreadable
            }
        }
    }
}

extension NewTransfer {
    /// The queue entry of a library video.
    init(_ video: LibraryVideo, automatic: Bool) {
        self.init(
            recordingID: video.recordingID, assetID: video.localIdentifier,
            originalName: video.originalFilename ?? "video.mov", creationDate: video.creationDate,
            expectedSize: video.originalSize, automatic: automatic)
    }
}
