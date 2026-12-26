import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What the phone remembers of the videos on the drives, beside
/// `RecordingStore`: how each file is known again, how long it is, and one
/// picture of it.
final class DriveVideoNotes: @unchecked Sendable {
    // @unchecked: `notes` is touched only under `lock`.
    struct Note: Codable, Equatable {
        var mark: DriveFileMark
        /// Of the drive it was seen on, when there was no doubt.
        var driveID: String?
        var seconds: Double?
    }

    private let file: URL
    private let pictures: URL
    private let lock = NSLock()
    private var notes: [UUID: Note]

    /// - Parameters:
    ///   - folder: kept by iOS: without a note a file is known less well.
    ///   - pictures: iOS may empty it.
    init(folder: URL, pictures: URL) {
        file = folder.appendingPathComponent("drive-videos.json")
        self.pictures = pictures
        notes = (try? JSONDecoder().decode([UUID: Note].self, from: Data(contentsOf: file))) ?? [:]
    }

    subscript(id: UUID) -> Note? { lock.withLock { notes[id] } }

    func change(_ edit: (inout [UUID: Note]) -> Void) {
        lock.withLock {
            let before = notes
            edit(&notes)
            if notes != before { try? JSONEncoder().encode(notes).write(to: file, options: .atomic) }
        }
    }

    func forget(_ id: UUID) {
        change { $0[id] = nil }
        try? FileManager.default.removeItem(at: picture(id))
    }

    private func picture(_ id: UUID) -> URL { pictures.appendingPathComponent("\(id.uuidString).jpg") }

    func image(_ id: UUID) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(picture(id) as CFURL, nil) else { return nil }
        // Here, and not when the screen draws it.
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    func keep(_ image: CGImage, of id: UUID) {
        try? FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        guard
            let file = CGImageDestinationCreateWithURL(
                picture(id) as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(file)
    }
}
