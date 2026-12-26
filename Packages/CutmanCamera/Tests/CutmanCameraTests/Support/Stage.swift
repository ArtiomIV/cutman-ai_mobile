import AVFoundation
import Foundation
import Testing

@testable import CutmanCamera

/// What a second file told, from its own thread.
final class StageTold: @unchecked Sendable {
    // @unchecked: touched only under `lock`.
    private let lock = NSLock()
    private var list: [SecondFile.Stop] = []
    private var missing: [Bool] = []
    var stops: [SecondFile.Stop] { lock.withLock { list } }
    func add(_ stop: SecondFile.Stop) { lock.withLock { list.append(stop) } }
    /// How many times it was said that the regia gets no pictures.
    var standardMissing: Int { hasOther.count }
    /// Each time, whether the other file had them.
    var hasOther: [Bool] { lock.withLock { missing } }
    func addMissing(hasOther: Bool) { lock.withLock { missing.append(hasOther) } }
}

/// A take on real encoders, small and faster than real time, on a drive made
/// of a folder.
struct Stage {
    static let fps = 30
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("take-\(UUID().uuidString)")
    let store: RecordingStore
    let drives = FakeDrives()
    let told = StageTold()
    private let standard: CVPixelBuffer
    private let original: CVPixelBuffer
    private let hdr: CVPixelBuffer

    /// - Parameter noise: a Log as heavy as it can be.
    init(noise: Bool = false) throws {
        store = try RecordingStore(root: root)
        try drives.plug()
        standard = try frame([0.5, 0.5, 0.5])
        original = try logFrame([0.49, 0.49, 0.49])
        hdr = try hlgFrame([0.38, 0.38, 0.38])
        if noise {
            CVPixelBufferLockBaseAddress(original, [])
            defer { CVPixelBufferUnlockBaseAddress(original, []) }
            let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(original, 0)).assumingMemoryBound(to: UInt16.self)
            let count = CVPixelBufferGetBytesPerRowOfPlane(original, 0) * CVPixelBufferGetHeightOfPlane(original, 0) / 2
            for i in 0..<count { luma[i] = UInt16.random(in: 64...940) << 6 }
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func recorder(
        _ format: FileFormat, on target: SaveTarget = .drive(id: "T7", name: "Samsung T7"), usesRegia: Bool = true,
        mode: TakePlan.Mode = .together, shape: VideoShape = .auto, rotation: Int = 0
    ) throws -> TakeRecorder {
        let plan = TakePlan(
            format: format, target: target, now: SaveConditions(
                regia: usesRegia ? .byItself : .notInUse, hasDrives: true, phone: PhoneStorage(isLarge: true)),
            drives: drives.drives, mode: mode)
        let rates = FormatRates(nominal: 30_000_000, resolution: .hd1080, fps: Self.fps)
        let told = told
        var settings = CameraSettings()
        settings.shape = shape
        let take = Take(
            plan: plan, store: store, drives: drives, settings: settings, rates: rates, rotation: rotation,
            now: Date.init, secondStopped: { told.add($0) }, standardMissing: { told.addMissing(hasOther: $0) })
        return try TakeRecorder(take) { _ in
            MovieWriter.Format(
                width: 640, height: 360, fps: Self.fps, rotation: rotation,
                audio: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1])
        }
    }

    /// - Parameters:
    ///   - waits: for the encoders; the camera does not.
    ///   - converts: false = the Log cannot be made a Standard.
    ///   - isHDR: the camera gives HLG, not Log.
    func record(
        _ frames: Range<Int>, _ recorder: TakeRecorder, waits: Bool = true, converts: Bool = true,
        isHDR: Bool = false
    ) async throws {
        for index in frames {
            let deadline = Date().addingTimeInterval(20)
            while waits, !recorder.isReady, Date() < deadline { try await Task.sleep(for: .milliseconds(2)) }
            let seconds = Double(index) / Double(Self.fps)
            try recorder.append(
                standard: converts ? standard : nil, original: isHDR ? hdr : original,
                at: CMTime(value: CMTimeValue(index), timescale: 30))
            try recorder.append(audio: try sound(at: seconds, samples: 48_000 / Self.fps))
        }
    }

    /// As `CameraController` does with the files on the phone.
    func settle(_ outcome: TakeRecorder.Outcome) throws {
        for file in outcome.phone {
            guard case .success = file.result else { continue }
            try store.finish(try #require(UUID(uuidString: file.url.deletingPathExtension().lastPathComponent)))
        }
    }

    func onDrive() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: drives.folder("T7"), includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
