import Foundation
import Photos

/// One video of the library, as the app lists it.
public struct LibraryVideo: Sendable, Hashable, Identifiable {
    /// PhotoKit's `localIdentifier`: stays on the phone.
    public let localIdentifier: String
    /// What the regia sees (`RecordingID`).
    public let recordingID: String
    public let creationDate: Date?
    /// Seconds.
    public let duration: TimeInterval
    /// Name of the ORIGINAL resource (e.g. `IMG_0412.MOV`); `nil` when the
    /// asset has no original video resource.
    public let originalFilename: String?
    /// Size of the original in bytes, when PhotoKit says it (see
    /// `OriginalResource.fileSize`); the size counted while reading wins.
    public let originalSize: Int64?
    /// The video was edited in Photos (trimmed, filters…). The app still
    /// sends the untouched original: the edits are NOT in what is sent.
    public let isEdited: Bool

    public var id: String { localIdentifier }

    public init(
        localIdentifier: String, creationDate: Date?, duration: TimeInterval, originalFilename: String?,
        originalSize: Int64?, isEdited: Bool
    ) {
        self.localIdentifier = localIdentifier
        self.recordingID = RecordingID.make(localIdentifier: localIdentifier)
        self.creationDate = creationDate
        self.duration = duration
        self.originalFilename = originalFilename
        self.originalSize = originalSize
        self.isEdited = isEdited
    }
}

/// Which resource of an asset is "the original" the app sends.
public enum OriginalResource {
    /// `.video` is the file as recorded. An edit in Photos (trim, filter,
    /// slow-motion ramp) adds `.fullSizeVideo` (the rendered result) and
    /// `.adjustmentData` but leaves `.video` untouched, so the app always
    /// sends the untrimmed, unedited recording. An asset without `.video`
    /// has no original to send.
    public static func pick(_ types: [PHAssetResourceType]) -> Int? {
        types.firstIndex(of: .video)
    }

    /// Edited in Photos: a rendered version or edit data sits next to the original.
    public static func isEdited(_ types: [PHAssetResourceType]) -> Bool {
        types.contains(.fullSizeVideo) || types.contains(.adjustmentData)
    }

    /// The resource's size in bytes. PhotoKit has NO public API for it: this
    /// reads the undocumented `fileSize` key, only after checking the object
    /// answers it (an unknown key would raise). Informational only: the
    /// preparation counts the bytes it actually reads.
    public static func fileSize(of resource: PHAssetResource) -> Int64? {
        guard resource.responds(to: NSSelectorFromString("fileSize")) else { return nil }
        if let number = resource.value(forKey: "fileSize") as? NSNumber {
            let size = number.int64Value
            return size > 0 ? size : nil
        }
        return nil
    }
}
