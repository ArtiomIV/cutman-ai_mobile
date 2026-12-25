import Foundation

public enum CaptureError: Error, Sendable, Equatable {
    case noLens(String)
    case notSupported
    case cannotConfigure(String)
    /// This lens has no rate at this size.
    case noFrameRate
    case noMicrophone
    /// The session does not run after it was started.
    case notRunning
    case alreadyRecording
    /// The drive did not open, and there is no other file.
    case noFile
}

/// What the pipeline has done since the last reset.
public struct CaptureStats: Codable, Sendable, Equatable {
    public var frames = 0
    /// Lost before reaching the app (it was late).
    public var lateFrames = 0
    /// The same ones by the reason iOS gives.
    public var lateReasons: [String: Int] = [:]
    /// Reached the app, but the file being written could not take them.
    public var fileDropped = 0
    /// Frames the LUT failed on: they went on without it.
    public var renderErrors = 0
    public var renderSeconds = 0.0
    public var slowestRender = 0.0
    /// The whole work on a frame: LUT, file and screen.
    public var frameSeconds = 0.0
    public var slowestFrame = 0.0

    public init() {}
}

public struct ActiveCapture: Codable, Sendable, Equatable {
    public var lensID: String
    public var fps: Int
    public var resolution: VideoResolution
    /// What was asked of iOS; `activeStabilization()` says what it turned on.
    public var stabilization: StabilizationMode
    public var hasAudio: Bool
    /// Why there is no sound, when it was asked for.
    public var microphoneCauses: [ErrorCause] = []

    public init(
        lensID: String, fps: Int, resolution: VideoResolution, stabilization: StabilizationMode, hasAudio: Bool
    ) {
        self.lensID = lensID
        self.fps = fps
        self.resolution = resolution
        self.stabilization = stabilization
        self.hasAudio = hasAudio
    }
}

public enum CaptureEvent: Sendable, Equatable {
    case interrupted(InterruptionCause)
    case interruptionEnded
    case pressure(HeatLevel)
    /// A file of the running recording failed: the recording must stop.
    case recordingFailed(String)
    /// The session died. `isMicrophone` only when iOS says that it was the
    /// device of the sound.
    case sessionFailed([ErrorCause], isMicrophone: Bool = false)
    /// The left half of `.frozen` is live now, made from the frame of now; or
    /// it is not any more.
    case simulating(Bool)
}

public enum HeatLevel: String, Codable, Sendable {
    case normal, serious, critical, shutdown
}

/// The camera as `CameraController` drives it: the phone's (`CaptureEngine`)
/// or a fake in the tests.
public protocol CaptureDriving: Sendable {
    var capabilities: CameraCapabilities { get }
    var events: AsyncStream<CaptureEvent> { get }
    func configure(lens id: String, settings: CameraSettings, fps: Int, audio: Bool) async throws -> ActiveCapture
    /// Throws when the session does not run. One that iOS holds is said with
    /// `.interrupted`, also when it did before this.
    func start() async throws
    func stop() async
    /// Whether a frame came since the last `start`.
    func hasFrames() async -> Bool
    /// After a failure, never while recording: nothing of the session of before
    /// is used again.
    func reset() async
    /// See `CameraFailure.audioRoute`.
    func audioRoute() async -> [String]
    func setLUT(_ table: CubeLUT?, intensity: Float, inVideo: Bool) throws
    func startRecording(rotation: Int, take: Take) async throws
    func stopRecording() async -> TakeRecorder.Outcome
    /// Zoom inside the lens, 1 = the lens as it is. Returns the one applied.
    func setZoom(_ factor: Double) async -> Double
    /// Focus and exposure at a point of the sensor's frame (0...1, landscape);
    /// `nil` = back to automatic, on the whole frame.
    func focus(at point: SIMD2<Double>?, locked: Bool) async
    /// The stabilization iOS really turned on.
    func activeStabilization() async -> StabilizationMode
    /// Clockwise degrees (0, 90, 180, 270) that make a video level the way
    /// the phone is held now; `nil` = not known.
    func captureRotation() async -> Int?
    /// New ISO, shutter, focus or white on the format in use, without touching
    /// the session: at every step of a slider, also while recording.
    /// - Returns: false when it must be done with `configure`.
    func apply(_ settings: CameraSettings) async -> Bool
    /// The values of the sensor now; `nil` = not known.
    func readout() async -> CameraReadout?
    /// What the screen shows besides the frame of the file; from the next
    /// frame on.
    func setPreview(_ setup: PreviewSetup)
    /// The next frame, small and upright; `nil` when none comes.
    /// - Parameter rotation: clockwise degrees that show the frame upright.
    func smallFrame(rotation: Int) async -> SmallFrame?
    /// Measures the sound that goes to the file; off, nothing is measured.
    func setAudioMeter(_ on: Bool)
    /// One per channel the microphone gives; empty without sound.
    func audioLevels() -> [AudioLevel]
}

/// What a camera without a sensor does not have to write.
extension CaptureDriving {
    public func reset() async {}
    public func hasFrames() async -> Bool { true }
    public func audioRoute() async -> [String] { [] }
    public func apply(_ settings: CameraSettings) async -> Bool { false }
    public func readout() async -> CameraReadout? { nil }
    public func setPreview(_ setup: PreviewSetup) {}
    public func smallFrame(rotation: Int) async -> SmallFrame? { nil }
    public func setAudioMeter(_ on: Bool) {}
    public func audioLevels() -> [AudioLevel] { [] }
}
