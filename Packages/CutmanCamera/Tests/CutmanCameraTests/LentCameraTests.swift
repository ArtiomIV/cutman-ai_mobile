import Foundation
import Testing

@testable import CutmanCamera

/// The QR scanner uses the camera (T16.32): until it gives it back nobody
/// here touches it, then what the operator had chosen is put back.
@MainActor
struct LentCameraTests {
    private let driver = FakeDriver(.twoLenses)
    private let outside = Outside()

    private func opened() async throws -> CameraController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lent-\(UUID().uuidString)")
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root), environment: outside.environment)
        await camera.open(camera: true, microphone: true)
        return camera
    }

    /// Everything that may come late.
    private func everything(_ camera: CameraController) async {
        await camera.change { $0.iso = .fixed(800) }
        await camera.change { $0.wantedFPS = 60 }
        await camera.select(lens: "tele")
        await camera.setZoom(3)
        await camera.focus(at: SIMD2(0.2, 0.2), locked: true)
        for event: CaptureEvent in [
            .pressure(.serious), .interrupted(.otherApp), .interruptionEnded, .sessionFailed([]), .pressure(.normal),
        ] {
            driver.emit(event)
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("manual focus, scanner, camera: not touched meanwhile, then the preset again with its focus")
    func manualFocusThenScannerThenCamera() async throws {
        let camera = try await opened()
        await camera.change { $0.focus = .fixed(0.3) }
        await camera.close()
        await camera.lend()
        let calls = driver.calls
        #expect(calls.last == "stop")
        await everything(camera)
        #expect(driver.calls == calls)

        camera.takeBack()
        await camera.open(camera: true, microphone: true)
        #expect(camera.state == .ready)
        #expect(driver.calls.dropFirst(calls.count).prefix(3) == ["reset", "tele 60", "start"])
        #expect(driver.configured?.focus == .fixed(0.3))
        #expect(driver.configured?.iso == .fixed(800), "chosen while the scanner was open")
    }

    @Test("a change on its way when the scanner opens reaches the camera before it, never after")
    func onItsWay() async throws {
        let camera = try await opened()
        let latch = Latch()
        driver.configuring = latch
        let change = Task { await camera.change { $0.wantedFPS = 60 } }
        try await Task.sleep(for: .milliseconds(30))
        let lent = Task {
            await camera.close()
            await camera.lend()
        }
        try await Task.sleep(for: .milliseconds(30))
        latch.open()
        _ = await change.value
        await lent.value
        let calls = driver.calls
        #expect(calls.last == "stop")
        try await Task.sleep(for: .milliseconds(100))
        #expect(driver.calls == calls)
    }
}
