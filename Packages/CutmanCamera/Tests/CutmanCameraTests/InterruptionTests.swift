import Foundation
import Testing

@testable import CutmanCamera

/// Whatever cuts a recording, in the worst moment: the file so far is closed
/// and handed over once, or judged and said; the camera never stays stuck.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct InterruptionTests {
    nonisolated static let causes: [InterruptionCause] = [.phoneCall, .otherApp, .background, .heat, .noSpace, .failure]

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("int-\(UUID().uuidString)")
    private let outside = Outside()
    private let driver = FakeDriver(.twoLenses)

    private func opened() async throws -> CameraController {
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root), environment: outside.environment)
        camera.playableSeconds = { _ in 58 }
        await camera.open(camera: true, microphone: true)
        return camera
    }

    private var filesOnDisk: [String] { (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] }

    /// As the phone says it: iOS, the pressure, the space or the file.
    private func cut(_ camera: CameraController, _ cause: InterruptionCause) async {
        switch cause {
        case .phoneCall, .otherApp, .background: await camera.handle(.interrupted(cause))
        case .heat: await camera.handle(.pressure(.shutdown))
        case .noSpace:
            outside.freeBytes = SpaceBudget.reserve
            await camera.tick()
        case .failure: await camera.handle(.recordingFailed("disk"))
        }
    }

    private func waitFor(_ call: String) async throws {
        while !driver.calls.contains(call) { try await Task.sleep(for: .milliseconds(1)) }
    }

    /// Cut, with the file caught while it is being closed.
    private func closing(_ camera: CameraController, _ cause: InterruptionCause) async throws -> (Latch, Task<Void, Never>)
    {
        let latch = Latch()
        driver.closing = latch
        await camera.record(rotation: 90)
        let cutting = Task { await cut(camera, cause) }
        try await waitFor("closing")
        #expect(camera.state == .closing(cause))
        return (latch, cutting)
    }

    /// The recording is safe, once, and the operator can go on.
    private func expectSaved(_ camera: CameraController, _ cause: InterruptionCause?, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(outside.recorded.count == 1, sourceLocation: sourceLocation)
        #expect(outside.recorded.first?.state == .finished, sourceLocation: sourceLocation)
        #expect(
            camera.lastClosed == ClosedRecording(seconds: 60, files: 1, cause: cause), sourceLocation: sourceLocation)
        #expect(!camera.state.isClosing && camera.recordingSince == nil, sourceLocation: sourceLocation)
    }

    private func expectCanRecordAgain(_ camera: CameraController) async {
        driver.starts = .works
        driver.closing = nil
        driver.ends = .closed
        outside.freeBytes = 500_000_000_000
        await camera.handle(.pressure(.normal))
        await camera.handle(.interruptionEnded)
        #expect(!camera.isSessionInterrupted)
        await camera.open(camera: true, microphone: true)
        let before = outside.recorded.count
        await camera.record(rotation: 90)
        #expect(camera.state == .recording)
        await camera.stop()
        #expect(camera.state == .ready && outside.recorded.count == before + 1)
    }

    // MARK: - The table

    @Test(arguments: causes) func theFileSoFarIsSaved(_ cause: InterruptionCause) async throws {
        let camera = try await opened()
        await camera.record(rotation: 90)
        await cut(camera, cause)
        #expect(camera.state == .interrupted(cause))
        expectSaved(camera, cause)
        await expectCanRecordAgain(camera)
    }

    @Test(arguments: causes, [FakeDriver.Start.failsBeforeTheFile, .failsAfterTheFile])
    func startFails(_ cause: InterruptionCause, _ how: FakeDriver.Start) async throws {
        let camera = try await opened()
        await camera.record(rotation: 90)
        await cut(camera, cause)
        let before = filesOnDisk.sorted()
        outside.freeBytes = 500_000_000_000
        await camera.handle(.pressure(.normal))
        await camera.handle(.interruptionEnded)
        driver.starts = how
        await camera.record(rotation: 90)
        #expect(camera.startFailed && camera.state == .ready && camera.recordingSince == nil)
        #expect(camera.lastClosed == nil)
        #expect(filesOnDisk.sorted() == before, "no ghost to «recover» at the next launch")
        #expect(outside.recorded.count == 1)
        await expectCanRecordAgain(camera)
        #expect(!camera.startFailed)
    }

    @Test(arguments: causes) func theFileCannotBeClosedButPlays(_ cause: InterruptionCause) async throws {
        let camera = try await opened()
        driver.ends = .failed
        await camera.record(rotation: 90)
        await cut(camera, cause)
        #expect(camera.state == .interrupted(cause))
        #expect(outside.recorded.map(\.state) == [.finished])
        #expect(camera.lastClosed == ClosedRecording(seconds: 58, files: 1, cause: cause))
        await expectCanRecordAgain(camera)
    }

    @Test(arguments: causes) func aBrokenFileGoesNowhere(_ cause: InterruptionCause) async throws {
        let camera = try await opened()
        camera.playableSeconds = { _ in nil }
        driver.ends = .failed
        await camera.record(rotation: 90)
        await cut(camera, cause)
        #expect(outside.recorded.isEmpty)
        #expect(camera.lastClosed == ClosedRecording(seconds: 0, files: 0, cause: cause, problem: .damaged))
        #expect(try RecordingStore(root: root).forRegia.map(\.state) == [.broken])
        await expectCanRecordAgain(camera)
    }

    @Test(arguments: causes, [FakeDriver.End.empty, .missing])
    func anEmptyFileLeavesNoTrace(_ cause: InterruptionCause, _ end: FakeDriver.End) async throws {
        let camera = try await opened()
        driver.ends = end
        await camera.record(rotation: 90)
        await cut(camera, cause)
        #expect(camera.state == .interrupted(cause))
        #expect(outside.recorded.isEmpty && filesOnDisk.isEmpty)
        #expect(camera.lastClosed == ClosedRecording(seconds: 0, files: 0, cause: cause, problem: .empty))
        await expectCanRecordAgain(camera)
    }

    @Test(arguments: causes, causes)
    func anotherInterruptionWhileClosing(_ cause: InterruptionCause, _ second: InterruptionCause) async throws {
        let camera = try await opened()
        let (latch, cutting) = try await closing(camera, cause)
        let again = Task { await cut(camera, second) }
        try await Task.sleep(for: .milliseconds(5))
        latch.open()
        await cutting.value
        await again.value
        #expect(camera.state == .interrupted(cause), "the first one is why it stopped")
        expectSaved(camera, cause)
        #expect(driver.calls.filter { $0 == "closed" }.count == 1)
        await expectCanRecordAgain(camera)
    }

    @Test(arguments: causes) func theInterruptionEndsWhileClosing(_ cause: InterruptionCause) async throws {
        let camera = try await opened()
        let (latch, cutting) = try await closing(camera, cause)
        await camera.take(.interruptionEnded)
        #expect(camera.state == .closing(cause) && !camera.isSessionInterrupted)
        latch.open()
        await cutting.value
        #expect(camera.state == .interrupted(cause), "the operator still has to know")
        expectSaved(camera, cause)
        await expectCanRecordAgain(camera)
    }

    @Test(arguments: causes) func theSessionFailsWhileClosing(_ cause: InterruptionCause) async throws {
        let camera = try await opened()
        let (latch, cutting) = try await closing(camera, cause)
        let failing = Task { await camera.handle(.sessionFailed([])) }
        try await Task.sleep(for: .milliseconds(5))
        latch.open()
        await cutting.value
        await failing.value
        #expect(camera.state == .interrupted(cause))
        expectSaved(camera, cause)
        // «Riprendi» starts the dead session first.
        outside.freeBytes = 500_000_000_000
        await camera.handle(.pressure(.normal))
        await camera.handle(.interruptionEnded)
        await camera.record(rotation: 90)
        #expect(camera.state == .recording)
        #expect(driver.calls.suffix(3) == ["start", "opening", "record 90"])
        await camera.stop()
    }

    @Test(arguments: causes) func recordIsRefusedWhileClosingAndWhileIOSHoldsTheCamera(_ cause: InterruptionCause)
        async throws
    {
        let camera = try await opened()
        let (latch, cutting) = try await closing(camera, cause)
        await camera.record(rotation: 90)
        latch.open()
        await cutting.value
        await camera.handle(.interrupted(.otherApp))
        await camera.record(rotation: 90)
        #expect(camera.state == .interrupted(cause) && camera.isSessionInterrupted)
        #expect(driver.calls.filter { $0 == "record 90" }.count == 1)
        expectSaved(camera, cause)
        await expectCanRecordAgain(camera)
    }

    @Test(arguments: causes) func theScreenGoesAwayWhileClosing(_ cause: InterruptionCause) async throws {
        let camera = try await opened()
        let (latch, cutting) = try await closing(camera, cause)
        var isClosed = false
        let leaving = Task {
            await camera.close()
            isClosed = true
        }
        try await Task.sleep(for: .milliseconds(5))
        #expect(!isClosed, "the time iOS gives must last until the file is closed")
        latch.open()
        await leaving.value
        await cutting.value
        #expect(camera.state == .off && driver.calls.last == "stop")
        expectSaved(camera, cause)
        await expectCanRecordAgain(camera)
    }

    // MARK: - Around the table

    @Test func stoppedAndThenInterruptedWhileClosing() async throws {
        let camera = try await opened()
        let latch = Latch()
        driver.closing = latch
        await camera.record(rotation: 90)
        let stopping = Task { await camera.stop() }
        try await waitFor("closing")
        let call = Task { await camera.handle(.interrupted(.phoneCall)) }
        try await Task.sleep(for: .milliseconds(5))
        latch.open()
        await stopping.value
        await call.value
        expectSaved(camera, nil)
        #expect(camera.state == .interrupted(.phoneCall))
        await camera.handle(.interruptionEnded)
        #expect(camera.state == .ready, "nothing was cut: no card to close")
    }

    @Test func stoppedAndThenTheSessionFailsWhileClosing() async throws {
        let camera = try await opened()
        let latch = Latch()
        driver.closing = latch
        await camera.record(rotation: 90)
        let stopping = Task { await camera.stop() }
        try await waitFor("closing")
        let failing = Task { await camera.handle(.sessionFailed([])) }
        try await Task.sleep(for: .milliseconds(5))
        latch.open()
        await stopping.value
        await failing.value
        expectSaved(camera, nil)
        #expect(camera.state == .off, "nothing was cut: it comes back by itself")
        try await until { camera.state == .ready }
        #expect(outside.recorded.count == 1)
    }

    /// The file would go on by itself, with nobody to stop it.
    @Test(arguments: [true, false]) func cutWhileTheFileIsBeingOpened(works: Bool) async throws {
        let camera = try await opened()
        let latch = Latch()
        driver.opening = latch
        driver.starts = works ? .works : .failsAfterTheFile
        let recording = Task { await camera.record(rotation: 90) }
        try await waitFor("opening")
        let call = Task { await camera.handle(.interrupted(.phoneCall)) }
        try await Task.sleep(for: .milliseconds(5))
        latch.open()
        await recording.value
        await call.value
        #expect(!driver.isRecording)
        #expect(camera.state == .interrupted(.phoneCall))
        #expect(camera.startFailed == !works)
        if works {
            expectSaved(camera, .phoneCall)
        } else {
            #expect(filesOnDisk.isEmpty && outside.recorded.isEmpty)
            #expect(camera.lastClosed?.problem == .empty)
        }
    }

    /// Two quick taps on the format, then «Registra»: the size and the rate
    /// must not change under a file already open.
    @Test func recordWaitsForTheFormatJustChosen() async throws {
        let camera = try await opened()
        let latch = Latch()
        driver.configuring = latch
        let first = Task { await camera.change { $0.wantedFPS = 60 } }
        let second = Task { await camera.change { $0.wantedFPS = 120 } }
        try await Task.sleep(for: .milliseconds(5))
        let recording = Task { await camera.record(rotation: 90) }
        try await Task.sleep(for: .milliseconds(5))
        latch.open()
        _ = await (first.value, second.value)
        await recording.value
        #expect(camera.state == .recording && camera.active?.fps == 120)
        #expect(driver.calls.suffix(2) == ["opening", "record 90"], "\(driver.calls)")
        await camera.stop()
    }

    @Test func aLateFileErrorDoesNotTouchWhatComesNext() async throws {
        let camera = try await opened()
        await camera.record(rotation: 90)
        await camera.stop()
        await camera.handle(.recordingFailed("late"))
        #expect(camera.state == .ready)
        expectSaved(camera, nil)
    }

    /// `finish` cannot write its line on a full disk: the video is good.
    @Test func aFullDiskDoesNotHoldAGoodVideo() async throws {
        let camera = try await opened()
        await camera.record(rotation: 90)
        let sidecar = try #require(filesOnDisk.first { $0.hasSuffix(".json") })
        let path = root.appendingPathComponent(sidecar)
        // A folder in its place: the write fails as on a full disk.
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(
            at: path.appendingPathComponent("x"), withIntermediateDirectories: true)
        await camera.stop()
        expectSaved(camera, nil)
    }

    @Test func anInterruptionInReadyGoesAwayByItselfAlsoAfterACut() async throws {
        let camera = try await opened()
        await camera.record(rotation: 90)
        await camera.handle(.interrupted(.phoneCall))
        await camera.handle(.interruptionEnded)
        camera.dismissInterruption()
        #expect(camera.state == .ready)
        await camera.handle(.interrupted(.background))
        #expect(camera.state == .interrupted(.background) && camera.lastClosed == nil)
        await camera.handle(.interruptionEnded)
        #expect(camera.state == .ready)
    }

    @Test func dismissedWhileIOSStillHoldsTheCamera() async throws {
        let camera = try await opened()
        await camera.record(rotation: 90)
        await camera.handle(.interrupted(.phoneCall))
        camera.dismissInterruption()
        #expect(camera.state == .ready && camera.isSessionInterrupted)
        await camera.record(rotation: 90)
        #expect(camera.state == .ready, "a file without frames is never begun")
        await camera.handle(.interruptionEnded)
        await camera.record(rotation: 90)
        #expect(camera.state == .recording)
    }

    /// The copy of a long video takes minutes: the heat must still be heard.
    @Test func theGalleryCopyDoesNotDeafenTheCamera() async throws {
        let camera = try await opened()
        let copy = Latch()
        outside.copy = copy
        await camera.record(rotation: 90)
        driver.emit(.interrupted(.phoneCall))
        driver.emit(.interruptionEnded)
        while outside.recorded.isEmpty || camera.isSessionInterrupted { try await Task.sleep(for: .milliseconds(1)) }
        await camera.record(rotation: 90)
        driver.emit(.pressure(.shutdown))
        while camera.state != .interrupted(.heat) { try await Task.sleep(for: .milliseconds(1)) }
        copy.open()
        await camera.close()
        #expect(outside.recorded.count == 2)
    }

    @Test func openRightAfterCloseWins() async throws {
        let camera = try await opened()
        let closing = Task { await camera.close() }
        await Task.yield()
        await camera.open(camera: true, microphone: true)
        await closing.value
        #expect(camera.state == .ready)
        #expect(driver.calls.suffix(3) == ["stop", "wide 30", "start"])
    }

    @Test func theStabilizationIOSReallyUses() async throws {
        let camera = try await opened()
        #expect(camera.activeStabilization == .standard)
        driver.stabilization = .cinematic
        await camera.tick()
        #expect(camera.activeStabilization == .cinematic)
        driver.stabilization = .off
        await camera.change { $0.wantedFPS = 120 }
        #expect(camera.activeStabilization == .off)
        await camera.close()
        #expect(camera.activeStabilization == nil)
    }

    @Test func unreadableMemoryIsKeptAside() async throws {
        let damaged = Data("{ not json".utf8)
        outside.saved = damaged
        let camera = try await opened()
        await camera.change { $0.wantedFPS = 60 }
        #expect(outside.keptAside == [damaged])
        #expect(outside.saved != damaged)
        _ = try await opened()
        #expect(outside.keptAside.count == 1, "a good one is not")
    }
}
