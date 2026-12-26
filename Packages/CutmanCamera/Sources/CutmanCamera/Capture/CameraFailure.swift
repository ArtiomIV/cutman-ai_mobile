import AVFoundation

/// Why the camera did not start, or died. For the small line on the screen, and
/// for whoever looks for the reason later with the phone on a cable: nothing
/// here leaves it by itself.
public struct CameraFailure: Codable, Sendable, Equatable {
    public enum Stage: String, Codable, Sendable {
        /// The app's own part, before any camera: Metal and the LUT.
        case engine
        /// Lens, format and values.
        case configure
        /// iOS said an error while the session was being started, or after.
        case start, runtime
        /// It does not run, and iOS said nothing.
        case notRunning
        /// It runs, and not one frame comes.
        case noFrames
        /// Only the sound: the picture goes on without it.
        case microphone
    }

    public var date: Date
    public var stage: Stage
    /// The error, then those under it. Of iOS only domain and code: its words
    /// may have a name in them.
    public var causes: [ErrorCause]
    var lens: String?
    var format: FileFormat?
    /// «3840x2160».
    var size: String?
    var fps: Int?
    var wantsMicrophone: Bool?
    /// The kind of every port of the sound («in MicrophoneBuiltIn», «out
    /// CarAudio»), never its name.
    var audioRoute: [String]?
    /// The app was in front, for iOS.
    var isInFront: Bool

    public init(date: Date = Date(), stage: Stage, causes: [ErrorCause], isInFront: Bool) {
        self.date = date
        self.stage = stage
        self.causes = causes.map(\.withoutNames)
        self.isInFront = isInFront
    }

    var isFromIOS: Bool { causes.contains { !$0.isOurs } }

    /// Nothing new to write down.
    func isSame(as other: CameraFailure?) -> Bool {
        guard let other else { return false }
        return stage == other.stage && causes == other.causes && lens == other.lens && format == other.format
            && size == other.size && fps == other.fps && wantsMicrophone == other.wantsMicrophone
    }

    /// «AVFoundation -11819», with the error under it when there is one.
    public var code: String {
        causes.isEmpty ? stage.rawValue : causes.prefix(2).map(\.short).joined(separator: " · ")
    }

    /// iOS says that another app has the camera.
    public var isInUseElsewhere: Bool {
        causes.contains {
            $0.domain == AVFoundationErrorDomain && $0.code == AVError.Code.deviceInUseByAnotherApplication.rawValue
        }
    }
}

public typealias CameraFailureLog = FailureLog<CameraFailure>

extension FailureLog where Entry == CameraFailure {
    /// - Parameter folder: the one of the recordings (`RecordingStore.root`).
    public init(folder: URL) { self.init(file: folder.appendingPathComponent("camera-failures.json")) }
}
