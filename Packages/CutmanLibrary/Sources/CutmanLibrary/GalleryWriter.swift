import Foundation
import Photos

/// Adds a video to the library: the safety copy of a camera recording. It
/// only adds; the app never deletes from the gallery (CLAUDE.md rule 7).
public struct GalleryWriter: Sendable {
    public enum Failure: Error, Sendable, Equatable {
        case notAllowed
        case failed(String)
    }

    public init() {}

    /// Copies the file into the library under `name`.
    /// - Parameter willSave: called with the new video's identifier before
    ///   the library commits it: who watches the library can already tell it
    ///   is a copy. If the commit fails, that identifier never exists.
    public func save(
        _ file: URL, name: String, created: Date, willSave: @escaping @Sendable (String) -> Void
    ) async throws(Failure) -> String {
        let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard access == .authorized || access == .limited else { throw .notAllowed }
        let box = Box()
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = name
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = created
                request.addResource(with: .video, fileURL: file, options: options)
                if let identifier = request.placeholderForCreatedAsset?.localIdentifier {
                    box.set(identifier)
                    willSave(identifier)
                }
            }
        } catch {
            throw .failed(error.localizedDescription)
        }
        guard let identifier = box.value else { throw .failed("no identifier") }
        return identifier
    }

    private final class Box: @unchecked Sendable {
        // @unchecked: `stored` is touched only under `lock`.
        private let lock = NSLock()
        private var stored: String?
        var value: String? { lock.withLock { stored } }
        func set(_ value: String) { lock.withLock { stored = value } }
    }
}
