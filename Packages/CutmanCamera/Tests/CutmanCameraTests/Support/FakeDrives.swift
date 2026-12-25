import CoreMedia
import CoreVideo
import Foundation
import Testing

@testable import CutmanCamera

/// Drives made of folders: they come, go and fill up when the test says so.
final class FakeDrives: DriveProviding, @unchecked Sendable {
    // @unchecked: the mutable members are touched only under `lock`.
    private let lock = NSLock()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("drives-\(UUID().uuidString)")
    private var connected: [ExternalDrive] = []
    private var permission = DriveAccess.granted
    private var answer = true
    private var listeners: [AsyncStream<Void>.Continuation] = []
    private var given = 0
    private var scopes = (started: 0, stopped: 0)
    private var gates: [Hang: DispatchSemaphore] = [:]
    private var held = 0
    /// Where the files really go; a folder of ours by default.
    private var folders: [String: URL] = [:]
    private var broken: (any Error)?
    private var systems: [String: DriveVolume] = [:]
    let isSupported: Bool

    init(isSupported: Bool = true) { self.isSupported = isSupported }

    deinit { try? FileManager.default.removeItem(at: root) }

    func folder(_ id: String) -> URL { lock.withLock { folders[id] } ?? root.appendingPathComponent(id) }

    @discardableResult
    func plug(
        _ id: String = "T7", free: Int64 = 900_000_000_000, isRecommended: Bool = true, folder: URL? = nil
    ) throws -> ExternalDrive {
        let drive = ExternalDrive(id: id, name: "Samsung \(id)", freeBytes: free, isRecommended: isRecommended)
        lock.withLock {
            folders[id] = folder
            connected.removeAll { $0.id == id }
            connected.append(drive)
        }
        if folder == nil {
            try FileManager.default.createDirectory(at: self.folder(id), withIntermediateDirectories: true)
        }
        tell()
        return drive
    }

    func pull(_ id: String = "T7") {
        lock.withLock { connected.removeAll { $0.id == id } }
        tell()
    }

    /// What a drive that does not answer holds.
    enum Hang { case newFile, listing, closing }

    /// Until `release`.
    func hang(_ what: Hang = .newFile) { lock.withLock { gates[what] = DispatchSemaphore(value: 0) } }
    func release() {
        let all = lock.withLock {
            defer { gates = [:] }
            return gates.values
        }
        all.forEach { $0.signal() }
    }
    /// How many it holds.
    var waiting: Int { lock.withLock { held } }
    private func wait(at what: Hang) {
        guard let gate = lock.withLock({ gates[what] }) else { return }
        lock.withLock { held += 1 }
        gate.wait()
        lock.withLock { held -= 1 }
        // For whoever waits behind.
        gate.signal()
    }

    private func tell() { lock.withLock { listeners }.forEach { $0.yield() } }

    var access: DriveAccess {
        get { lock.withLock { permission } }
        set { lock.withLock { permission = newValue } }
    }
    /// What iOS answers instead of a path.
    var refusal: (any Error)? {
        get { lock.withLock { broken } }
        set { lock.withLock { broken = newValue } }
    }

    /// What iOS says of its file system.
    func describe(_ id: String = "T7", as volume: DriveVolume) { lock.withLock { systems[id] = volume } }
    func volume(at file: URL) -> DriveVolume? {
        let all = lock.withLock { systems }
        // Without words of its own, a real one: a disk image.
        return all.first { file.path.hasPrefix(folder($0.key).path) }?.value ?? DriveVolume(of: file)
    }

    /// The folder takes nothing: no permission, as the errors of the Mac say.
    func setLocked(_ isLocked: Bool, _ id: String = "T7") throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: isLocked ? 0o555 : 0o755], ofItemAtPath: folder(id).path)
    }

    /// Opened and closed accesses.
    var scoped: (started: Int, stopped: Int) { lock.withLock { scopes } }

    func requestAccess() async -> Bool {
        access = .granted
        return true
    }

    var drives: [ExternalDrive] {
        wait(at: .listing)
        return lock.withLock { connected }
    }

    func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in lock.withLock { listeners.append(continuation) } }
    }

    func newFile(on id: String, extension: String) throws -> ScopedFile {
        wait(at: .newFile)
        guard access == .granted else { throw DriveError.noPermission }
        guard drive(id) != nil else { throw DriveError.missing }
        if let refusal { throw refusal }
        let number = lock.withLock {
            given += 1
            return given
        }
        let url = folder(id).appendingPathComponent(String(format: "IMG_%04d.\(`extension`)", number))
        return ScopedFile(
            url,
            start: { _ in
                self.lock.withLock { self.scopes.started += 1 }
                return true
            },
            stop: { _ in
                self.wait(at: .closing)
                self.lock.withLock { self.scopes.stopped += 1 }
            })
    }
}

/// A frame as the camera gives it in Apple Log: 10 bit, BT.2020, one colour.
/// 4:2:2 is what the sensor's formats are; iOS may give 4:2:0 as well.
func logFrame(
    _ log: SIMD3<Float>, width: Int = 640, height: Int = 360,
    format: OSType = kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
) throws -> CVPixelBuffer {
    var made: CVPixelBuffer?
    let attributes: [CFString: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey: [String: Any](), kCVPixelBufferMetalCompatibilityKey: true,
    ]
    CVPixelBufferCreate(nil, width, height, format, attributes as CFDictionary, &made)
    let buffer = try #require(made)
    let y = log.x * 0.2627 + log.y * 0.678 + log.z * 0.0593
    let codes = [y * 876 + 64, (log.z - y) / 1.8814 * 896 + 512, (log.x - y) / 1.4746 * 896 + 512]
        .map { UInt16($0.rounded()) << 6 }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    for plane in 0...1 {
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane)).assumingMemoryBound(to: UInt16.self)
        let count = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane) / 2
        for i in 0..<count { base[i] = plane == 0 ? codes[0] : codes[1 + i % 2] }
    }
    for (key, value) in [
        (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020),
        (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020),
    ] { CVBufferSetAttachment(buffer, key, value, .shouldPropagate) }
    if #available(macOS 14.2, iOS 17.2, *) {
        CVBufferSetAttachment(
            buffer, kCVImageBufferLogTransferFunctionKey, kCVImageBufferLogTransferFunction_AppleLog, .shouldPropagate)
    }
    return buffer
}

/// Silence, as the microphone gives it: 48 kHz, one channel.
func sound(at seconds: Double, samples: Int = 1024) throws -> CMSampleBuffer {
    var description = AudioStreamBasicDescription(
        mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2,
        mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    var format: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(
        allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
        extensions: nil, formatDescriptionOut: &format)
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: samples * 2, blockAllocator: nil, customBlockSource: nil,
        offsetToData: 0, dataLength: samples * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    let data = try #require(block)
    CMBlockBufferFillDataBytes(with: 0, blockBuffer: data, offsetIntoDestination: 0, dataLength: samples * 2)
    var sample: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: data, formatDescription: try #require(format), sampleCount: samples,
        presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 48_000), packetDescriptions: nil,
        sampleBufferOut: &sample)
    return try #require(sample)
}
