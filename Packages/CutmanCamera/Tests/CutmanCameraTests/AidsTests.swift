import AVFoundation
import Foundation
import Testing

@testable import CutmanCamera

struct AudioMeterTests {
    /// A piece of sound with these samples, `channels` of them mixed.
    private func sound<Sample>(_ samples: [Sample], channels: UInt32, isFloat: Bool, apart: Bool = false) throws
        -> CMSampleBuffer
    {
        let bytes = UInt32(MemoryLayout<Sample>.size)
        var format = AudioStreamBasicDescription(
            mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: (isFloat ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger) | kAudioFormatFlagIsPacked
                | (apart ? kAudioFormatFlagIsNonInterleaved : 0),
            mBytesPerPacket: apart ? bytes : bytes * channels, mFramesPerPacket: 1,
            mBytesPerFrame: apart ? bytes : bytes * channels, mChannelsPerFrame: channels, mBitsPerChannel: bytes * 8,
            mReserved: 0)
        var description: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &format, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &description)
        let data = samples.withUnsafeBytes { Data($0) }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        let filled = try #require(block)
        _ = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(
                with: $0.baseAddress!, blockBuffer: filled, offsetIntoDestination: 0, dataLength: data.count)
        }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: filled, formatDescription: try #require(description),
            sampleCount: samples.count / Int(channels), presentationTimeStamp: .zero, packetDescriptions: nil,
            sampleBufferOut: &sample)
        return try #require(sample)
    }

    @Test func everyFormatOfAMicrophone() throws {
        let whole = try sound([Int16(100), -16384, 3277, 200], channels: 2, isFloat: false)
        #expect(AudioMeter.peaks(whole).map { ($0 * 100).rounded() } == [10, 50])
        let real = try sound([Float(0.1), -0.5, 0.2, .nan], channels: 2, isFloat: true)
        #expect(AudioMeter.peaks(real) == [0.2, 0.5])
        let apart = try sound([Float(0.1), -0.2, 0.5, 0.4], channels: 2, isFloat: true, apart: true)
        #expect(AudioMeter.peaks(apart) == [0.2, 0.5])
        #expect(AudioMeter.peaks(try sound([Int32.min, 0], channels: 1, isFloat: false)) == [1])
        #expect(AudioMeter.peaks(try sound([1.0, 0.5] as [Double], channels: 1, isFloat: true)).isEmpty)
    }

    @Test func upAtOnceDownSlowly() {
        var meter = AudioMeter()
        #expect(meter.levels.isEmpty)
        meter.add([0.5, 0], seconds: 0.02)
        #expect(Swift.abs(meter.levels[0].decibels + 6.02) < 0.01)
        #expect(meter.levels[1] == AudioLevel(decibels: -60, isClipping: false))
        #expect(meter.levels[1].fraction == 0 && Swift.abs(meter.levels[0].fraction - 0.9) < 0.01)
        for _ in 0..<50 { meter.add([0, 0], seconds: 0.02) }
        #expect(Swift.abs(meter.levels[0].decibels + 26.02) < 0.1, "20 dB in a second")
        meter.add([0.25, 0], seconds: 0.02)
        #expect(Swift.abs(meter.levels[0].decibels + 12.04) < 0.01)
        meter.add([0.1], seconds: 0.02)
        #expect(meter.levels.count == 1, "another microphone")
    }

    @Test func theRedStaysLongEnoughToBeSeen() {
        var meter = AudioMeter()
        meter.add([1, 0.9], seconds: 0.02)
        #expect(meter.levels.map(\.isClipping) == [true, false])
        for _ in 0..<70 { meter.add([0.1, 0.1], seconds: 0.02) }
        #expect(meter.levels[0].isClipping)
        for _ in 0..<10 { meter.add([0.1, 0.1], seconds: 0.02) }
        #expect(!meter.levels[0].isClipping)
    }

    @Test func offItDoesNotListen() throws {
        let meter = SharedAudioMeter()
        let loud = try sound([Int16.max, .max], channels: 2, isFloat: false)
        meter.hear(loud)
        #expect(meter.levels.isEmpty)
        meter.set(true)
        meter.hear(loud)
        #expect(meter.levels.count == 2)
        meter.set(false)
        #expect(meter.levels.isEmpty)
    }
}

@MainActor
struct AidsControllerTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctl-\(UUID().uuidString)")
    private let outside = Outside()
    private let driver = FakeDriver(.twoLenses)

    private func opened() async throws -> CameraController {
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root), environment: outside.environment)
        await camera.open(camera: true, microphone: true)
        return camera
    }

    @Test func eachOnItsOwnAndRemembered() async throws {
        let camera = try await opened()
        try await camera.use { try $0.create(named: "Ring") }
        camera.setAids { $0.zebra = true }
        #expect(driver.previews.last?.zebra == true && driver.previews.last?.peaking == false)
        #expect(!camera.book.isModified, "not of the preset")
        await camera.close()
        let again = try await opened()
        #expect(again.aids.zebra && !again.aids.peaking && !again.aids.audio)
        #expect(driver.previews.last?.zebra == true, "drawn from the opening")
    }

    @Test func at120TheyWaitAndSayWhy() async throws {
        let camera = try await opened()
        camera.setAids { ($0.peaking, $0.zebra) = (true, true) }
        await camera.change { $0.wantedFPS = 120 }
        #expect(driver.previews.last?.peaking == false && driver.previews.last?.zebra == false)
        #expect(camera.areAidsOffForRate && camera.aids.peaking)
        #expect(camera.aidsOffText == "A 120 fps fuoco e zebra sono spenti. Tornano a 60 fps o meno.")
        await camera.change { $0.wantedFPS = 60 }
        #expect(driver.previews.last?.peaking == true && camera.aidsOffText == nil)
    }

    @Test func theLevelsOnlyWhileAskedAndOpen() async throws {
        let camera = try await opened()
        driver.levels = [AudioLevel(decibels: -12, isClipping: false), AudioLevel(decibels: -3, isClipping: true)]
        #expect(!driver.metering)
        camera.setAids { $0.audio = true }
        for _ in 0..<200 where camera.live.audio.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(camera.live.audio == driver.levels)
        await camera.close()
        #expect(!driver.metering && camera.live.audio.isEmpty)
        await camera.open(camera: true, microphone: true)
        #expect(driver.metering, "still chosen")
        camera.setAids { $0.audio = false }
        #expect(!driver.metering && camera.live.audio.isEmpty)
    }
}
