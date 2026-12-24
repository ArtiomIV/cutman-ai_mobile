import AVFoundation
import Foundation
import Testing

@testable import CutmanCamera

private final class Told: @unchecked Sendable {
    // @unchecked: touched only under `lock`.
    private let lock = NSLock()
    private var list: [SecondFile.Stop] = []
    var stops: [SecondFile.Stop] { lock.withLock { list } }
    func add(_ stop: SecondFile.Stop) { lock.withLock { list.append(stop) } }
}

private func until(_ isTrue: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(20)
    while !isTrue(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
    #expect(isTrue())
}

/// One second file by itself, on a place that opens when the test says so.
@Suite(.serialized, .timeLimit(.minutes(1))) struct SecondFileTests {
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("second-\(UUID().uuidString).mov")
    private let gate = DispatchSemaphore(value: 0)
    private let told = Told()

    private func file(opens: Bool = false, isOnDrive: Bool = true, endsWhenSlow: Bool = true) -> SecondFile {
        let (url, gate, told) = (url, gate, told)
        if opens { gate.signal() }
        return SecondFile(
            .init(
                format: .init(width: 640, height: 360, fps: 30, rotation: 0, content: .log), isOnDrive: isOnDrive,
                endsWhenSlow: endsWhenSlow,
                newFile: { _ in
                    gate.wait()
                    return ScopedFile(own: url)
                }, stopped: { told.add($0) }))
    }

    private func time(_ index: Int) -> CMTime { CMTime(value: CMTimeValue(index), timescale: 30) }

    /// Faster than the encoder, until so many frames are lost: how many it
    /// takes depends on how busy the computer is.
    /// - Returns: how many were given in all.
    private func feed(_ second: SecondFile, _ picture: CVPixelBuffer, from first: Int, untilLost lost: Int) -> Int {
        var next = first
        while second.dropped < lost, next < 5000 {
            second.append(picture, at: time(next))
            next += 1
        }
        #expect(second.dropped >= lost)
        return next
    }

    /// Two seconds to open, one frame lost at the wrong moment: the file goes
    /// on, and begins with the frames of when it opened.
    @Test func aFileThatOpensLateBeginsLate() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let second = file()
        let picture = try logFrame([0.5, 0.5, 0.5])
        for index in 0..<63 { second.append(picture, at: time(index)) }
        #expect(second.skipped == 60 && second.dropped == 0)
        gate.signal()
        try await until { second.isOpen }
        let given = feed(second, picture, from: 63, untilLost: 1)
        let outcomes = try #require(await second.finish(within: 20))
        let made = try #require(outcomes.first).result.get()
        #expect(told.stops.isEmpty)
        #expect(made.frames + second.dropped + second.skipped == given)
        #expect(made.seconds < (Double(given) - 59.5) / 30, "from the first of the three that waited")
    }

    /// They may be the camera's own, and it has few.
    @Test func framesAreNotHeldForADriveThatHangs() throws {
        let second = file()
        defer { gate.signal() }
        let frames = try (0..<120).map { _ in try logFrame([0.5, 0.5, 0.5], width: 64, height: 64) }
        let alone = frames.map { CFGetRetainCount($0) }
        func held() -> Int { zip(frames, alone).count { CFGetRetainCount($0) > $1 } }
        for (index, frame) in frames.enumerated() {
            second.append(frame, at: time(index))
            #expect(held() <= SecondFile.maxHeldBeforeOpening)
        }
        #expect(told.stops.map(\.cause) == [.tooSlow] && held() == 0)
        #expect(second.dropped + second.skipped <= 120)
    }

    /// The same when it is the end of the take that comes first.
    @Test func framesAreNotHeldAfterTheTake() async throws {
        let second = file()
        defer { gate.signal() }
        let picture = try logFrame([0.5, 0.5, 0.5], width: 64, height: 64)
        let alone = CFGetRetainCount(picture)
        second.append(picture, at: .zero)
        #expect(await second.finish(within: 0.05) == nil)
        #expect(CFGetRetainCount(picture) == alone && second.dropped == 1)
    }

    /// Nothing else to protect: a video with holes, and the holes are counted.
    @Test func theOnlyFileOfThePhoneGoesOn() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let second = file(isOnDrive: false, endsWhenSlow: false)
        let picture = try logFrame([0.5, 0.5, 0.5])
        for index in 0..<200 { second.append(picture, at: time(index)) }
        gate.signal()
        try await until { second.isOpen }
        let given = feed(second, picture, from: 200, untilLost: 31)
        #expect(second.stopped == nil)
        let made = try #require(await second.finish(within: 20)?.first).result.get()
        #expect(told.stops.isEmpty && made.frames + second.dropped + second.skipped == given)
    }

    /// Too slow to write may be too slow to close: only what is safe is
    /// promised, until the file is closed.
    @Test func tooSlowPromisesWhatIsSafe() async throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let second = file(opens: true)
        #expect(await second.opened())
        let picture = try logFrame([0.5, 0.5, 0.5])
        for index in 0..<45 {
            try await until { second.isReady }
            second.append(picture, at: time(index))
        }
        try await until { second.seconds > 1.46 }
        second.stop(.tooSlow)
        #expect(told.stops == [.init(cause: .tooSlow, seconds: 0)])
        _ = await second.finish(within: 20)
        #expect(told.stops.map(\.cause) == [.tooSlow, .tooSlow])
        #expect(abs(try #require(told.stops.last).seconds - 1.5) < 0.01 && second.stopped == told.stops.last)
    }
}

struct LaterTests {
    @Test func knownBeforeAndAfter() async {
        let later = Later<Int>()
        let waiting = Task { await later.get() }
        later.set(1)
        later.set(2)
        #expect(await waiting.value == 1)
        #expect(await later.get(within: 0) == 1)
    }

    @Test func notInTimeOrCancelled() async {
        let never = Later<Int>()
        #expect(await never.get(within: 0.01) == nil)
        let waiting = Task { await never.get() }
        waiting.cancel()
        #expect(await waiting.value == nil)
    }
}
