import AVFoundation
import CutmanAppModel
import CutmanCamera
import Foundation
import Testing

@testable import CutmanMobile

/// The scanner reads a QR with the plain automatic camera, whatever the
/// presets left on the device (T16.32).
@MainActor
@Suite("QR scanner: the automatic camera")
struct ScannerCameraTests {
    /// The device as a preset leaves it. Like iOS it refuses every change
    /// without the lock, and every mode it does not have.
    private final class Device: ScannerDevice {
        /// What a phone without it lacks.
        var isFixedFocus = false
        /// The locks refused before one is given.
        var refusals = 0
        private(set) var locks = 0
        private(set) var isLocked = false
        private(set) var mistakes = 0
        private(set) var colourChanges = 0

        func lockForConfiguration() throws {
            if refusals > 0 {
                refusals -= 1
                throw NSError(domain: AVFoundationErrorDomain, code: AVError.deviceInUseByAnotherApplication.rawValue)
            }
            locks += 1
            isLocked = true
        }
        func unlockForConfiguration() { isLocked = false }
        private func check(_ isAllowed: Bool = true) { if !isLocked || !isAllowed { mistakes += 1 } }

        var isAutoFocusRangeRestrictionSupported: Bool { !isFixedFocus }
        var autoFocusRangeRestriction = AVCaptureDevice.AutoFocusRangeRestriction.far { didSet { check(!isFixedFocus) } }
        var isFocusPointOfInterestSupported: Bool { !isFixedFocus }
        var focusPointOfInterest = CGPoint(x: 0.1, y: 0.9) { didSet { check(!isFixedFocus) } }
        func isFocusModeSupported(_ mode: AVCaptureDevice.FocusMode) -> Bool { !isFixedFocus }
        var focusMode = AVCaptureDevice.FocusMode.locked { didSet { check(!isFixedFocus) } }
        var isExposurePointOfInterestSupported: Bool { !isFixedFocus }
        var exposurePointOfInterest = CGPoint(x: 0.1, y: 0.9) { didSet { check(!isFixedFocus) } }
        func isExposureModeSupported(_ mode: AVCaptureDevice.ExposureMode) -> Bool { mode != .autoExpose }
        var exposureMode = AVCaptureDevice.ExposureMode.custom { didSet { check() } }
        private(set) var bias: Float = 1.5
        func setExposureTargetBias(_ bias: Float, completionHandler: (@Sendable (CMTime) -> Void)?) {
            check()
            self.bias = bias
        }
        func isWhiteBalanceModeSupported(_ mode: AVCaptureDevice.WhiteBalanceMode) -> Bool { true }
        var whiteBalanceMode = AVCaptureDevice.WhiteBalanceMode.locked { didSet { check() } }
        var minAvailableVideoZoomFactor: CGFloat { 1 }
        var videoZoomFactor: CGFloat = 4 { didSet { check() } }
        var activeVideoMinFrameDuration = CMTime(value: 1, timescale: 120) { didSet { check() } }
        var activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 120) { didSet { check() } }
        var activeColorSpace = AVCaptureColorSpace.HLG_BT2020 {
            didSet {
                check()
                colourChanges += 1
            }
        }

        var isAutomatic: Bool {
            exposureMode == .continuousAutoExposure && whiteBalanceMode == .continuousAutoWhiteBalance && bias == 0
                && videoZoomFactor == 1 && !activeVideoMinFrameDuration.isValid && !activeVideoMaxFrameDuration.isValid
                && activeColorSpace == .sRGB
                && (isFixedFocus
                    || focusMode == .continuousAutoFocus && autoFocusRangeRestriction == .none
                        && focusPointOfInterest == CGPoint(x: 0.5, y: 0.5)
                        && exposurePointOfInterest == CGPoint(x: 0.5, y: 0.5))
        }
    }

    /// The scanner's queue, one step at a time.
    private final class Session {
        var isRunning = false
        var starts = 0
        var waiting: [() -> Void] = []
        /// What the device was when the session started.
        var wasAutomatic = false

        @MainActor
        func scanner(_ device: Device) -> ScannerCamera {
            ScannerCamera(
                device: device,
                start: {
                    self.wasAutomatic = device.isAutomatic
                    self.starts += 1
                    self.isRunning = true
                }, isRunning: { self.isRunning }, later: { self.waiting.append($0) })
        }
        func step() { waiting.removeFirst()() }
    }

    @Test("a preset with everything fixed: automatic before the first frame, and again when it runs")
    func automatic() {
        let device = Device()
        let session = Session()
        session.scanner(device).open()
        #expect(session.wasAutomatic && device.isAutomatic)
        #expect(session.starts == 1 && session.waiting.isEmpty)
        #expect(device.locks == 2 && !device.isLocked && device.mistakes == 0)
        #expect(device.colourChanges == 1, "not touched in vain")
    }

    @Test("a device that cannot focus: what it has not is not asked")
    func fixedFocus() {
        let device = Device()
        device.isFixedFocus = true
        #expect(device.setAutomatic() && device.isAutomatic && device.mistakes == 0)
        #expect(device.focusMode == .locked)
    }

    @Test("the lock refused: the scanner starts all the same, and tries until it has it")
    func refusedLock() {
        let device = Device()
        device.refusals = 4
        let session = Session()
        session.scanner(device).open()
        #expect(session.starts == 1 && !device.isAutomatic && session.waiting.count == 1)
        session.step()
        #expect(!device.isAutomatic && session.waiting.count == 1)
        session.step()
        #expect(!device.isAutomatic && session.waiting.count == 1)
        session.step()
        #expect(device.isAutomatic && session.waiting.isEmpty && device.mistakes == 0)
    }

    @Test("the scanner closed meanwhile: no more tries, the camera has the device")
    func closedMeanwhile() {
        let device = Device()
        device.refusals = 2
        let session = Session()
        session.scanner(device).open()
        session.isRunning = false
        session.step()
        #expect(session.waiting.isEmpty && device.locks == 0)
    }

    @Test("the session chooses its format, and leaves the colours to the scanner")
    func session() {
        let session = AVCaptureSession()
        session.sessionPreset = .inputPriority
        ScannerCamera.configure(session)
        #expect(session.sessionPreset == .high)
        #expect(!session.automaticallyConfiguresCaptureDeviceForWideColor)
    }

    // MARK: - With the camera's screen

    private func opened() async throws -> (host: CameraHost, model: AppModel, camera: FixtureCamera) {
        let camera = FixtureCamera(now: { Date() })
        let model = Fixture.cameraReady.makeModel()
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("scan-\(UUID().uuidString)"))
        let host = CameraHost(
            model: model,
            parts: CameraParts(
                makeDriver: { camera }, store: store, saveCopy: { _ in true },
                permissions: CameraPermissions(answer: { _ in .granted }, ask: { _ in }), memory: InMemoryKeyValueStore(),
                freeSpace: { 200_000_000_000 }, battery: { BatteryReading(percent: 80, isCharging: false) }))
        host.scene(isActive: true, isBackground: false)
        await host.settled()
        return (host, model, camera)
    }

    private func reopened(_ host: CameraHost) async throws {
        for _ in 0..<200 where !host.isOpen { try await Task.sleep(for: .milliseconds(25)) }
        #expect(host.isOpen)
    }

    @Test("locked focus, scanner, camera: the screen gives the camera away, and takes it back with its focus")
    func throughTheHost() async throws {
        let (host, model, camera) = try await opened()
        await host.change { $0.focus = .fixed(0.3) }
        #expect(await camera.readout()?.lensPosition == 0.3)

        model.openScanner()
        await host.giveToScanner()
        #expect(!host.isOpen)
        let revision = camera.revision
        await host.change { $0.iso = .fixed(800) }
        for event: CaptureEvent in [.interrupted(.otherApp), .interruptionEnded, .pressure(.serious)] {
            camera.happen(event)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(await camera.readout() == nil && camera.revision == revision)

        model.closeScanner()
        host.scanner(isShown: false)
        try await reopened(host)
        #expect(await camera.readout()?.lensPosition == 0.3)
        #expect(await camera.readout()?.iso == 800)
    }

    @Test("the scanner gone before the camera was given: the camera works")
    func closedAtOnce() async throws {
        let (host, model, camera) = try await opened()
        model.openScanner()
        let given = Task { await host.giveToScanner() }
        await Task.yield()
        model.closeScanner()
        host.scanner(isShown: false)
        await given.value
        try await reopened(host)
        await host.change { $0.focus = .fixed(0.6) }
        #expect(await camera.readout()?.lensPosition == 0.6)
    }
}
