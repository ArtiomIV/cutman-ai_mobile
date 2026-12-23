import CutmanTransfer
import Foundation

/// The camera's recordings, as the queue needs them. The app implements it
/// over CutmanCamera's store; this package never sees the camera.
public protocol CameraRecordings: Sendable {
    /// Closed files that may be sent, oldest first. The model leaves out
    /// those already in the queue and those the user took out.
    func toSend() -> [NewTransfer]
    /// Whether the video can leave the queue without being lost: it is in
    /// the gallery (copied there now, if it was not) or it is not here.
    func secure(recordingID: String) async -> Bool
    /// The regia confirmed it: the original may go. Idempotent.
    func delivered(recordingID: String)
    /// Taken out of the queue. `deletingVideo` only after the user said yes.
    func removed(recordingID: String, deletingVideo: Bool)
}

/// No camera (tests, fixtures).
public struct NoCameraRecordings: CameraRecordings {
    public init() {}
    public func toSend() -> [NewTransfer] { [] }
    public func secure(recordingID: String) async -> Bool { true }
    public func delivered(recordingID: String) {}
    public func removed(recordingID: String, deletingVideo: Bool) {}
}

public enum CameraRecordingID {
    public static let prefix = "cam1-"
    static func isCamera(_ recordingID: String) -> Bool { recordingID.hasPrefix(prefix) }
}
