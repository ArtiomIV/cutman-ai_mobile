import AVFoundation

/// The part of `AVCaptureDevice` the QR scanner sets.
protocol ScannerDevice: AnyObject {
    func lockForConfiguration() throws
    func unlockForConfiguration()
    var isAutoFocusRangeRestrictionSupported: Bool { get }
    var autoFocusRangeRestriction: AVCaptureDevice.AutoFocusRangeRestriction { get set }
    var isFocusPointOfInterestSupported: Bool { get }
    var focusPointOfInterest: CGPoint { get set }
    func isFocusModeSupported(_ mode: AVCaptureDevice.FocusMode) -> Bool
    var focusMode: AVCaptureDevice.FocusMode { get set }
    var isExposurePointOfInterestSupported: Bool { get }
    var exposurePointOfInterest: CGPoint { get set }
    func isExposureModeSupported(_ mode: AVCaptureDevice.ExposureMode) -> Bool
    var exposureMode: AVCaptureDevice.ExposureMode { get set }
    func setExposureTargetBias(_ bias: Float, completionHandler: (@Sendable (CMTime) -> Void)?)
    func isWhiteBalanceModeSupported(_ mode: AVCaptureDevice.WhiteBalanceMode) -> Bool
    var whiteBalanceMode: AVCaptureDevice.WhiteBalanceMode { get set }
    var minAvailableVideoZoomFactor: CGFloat { get }
    var videoZoomFactor: CGFloat { get set }
    var activeVideoMinFrameDuration: CMTime { get set }
    var activeVideoMaxFrameDuration: CMTime { get set }
    var activeColorSpace: AVCaptureColorSpace { get set }
}

extension AVCaptureDevice: ScannerDevice {}

extension ScannerDevice {
    /// The plain automatic camera: the device keeps what the presets left on
    /// it (a locked focus reads no QR), also for another session.
    /// - Returns: false when somebody else holds the device: nothing was set.
    func setAutomatic() -> Bool {
        guard (try? lockForConfiguration()) != nil else { return false }
        defer { unlockForConfiguration() }
        let middle = CGPoint(x: 0.5, y: 0.5)
        if isAutoFocusRangeRestrictionSupported { autoFocusRangeRestriction = .none }
        // The point is taken when the mode is set after it.
        if isFocusPointOfInterestSupported { focusPointOfInterest = middle }
        if isFocusModeSupported(.continuousAutoFocus) { focusMode = .continuousAutoFocus }
        if isExposurePointOfInterestSupported { exposurePointOfInterest = middle }
        if isExposureModeSupported(.continuousAutoExposure) { exposureMode = .continuousAutoExposure }
        setExposureTargetBias(0, completionHandler: nil)
        if isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { whiteBalanceMode = .continuousAutoWhiteBalance }
        videoZoomFactor = max(1, minAvailableVideoZoomFactor)
        // `invalid` = the default of the format.
        activeVideoMinFrameDuration = .invalid
        activeVideoMaxFrameDuration = .invalid
        // Every format has it. Not touched in vain: it stops a running session a moment.
        if activeColorSpace != .sRGB { activeColorSpace = .sRGB }
        return true
    }
}

/// Starts the scanner's session on an automatic camera. Used on one queue.
struct ScannerCamera {
    let device: any ScannerDevice
    let start: () -> Void
    let isRunning: () -> Bool
    /// Runs something a moment later, on the same queue.
    let later: (@escaping () -> Void) -> Void

    func open() {
        _ = device.setAutomatic()
        start()
        settle()
    }

    /// Again once the session runs: only now it has chosen its format. The
    /// device held by somebody else does not stop the scanner: it is asked
    /// until it answers.
    private func settle() {
        guard isRunning(), !device.setAutomatic() else { return }
        later { settle() }
    }
}

extension ScannerCamera {
    /// The session chooses the format (a preset takes it back from
    /// `inputPriority`); the colour space is set by `setAutomatic`.
    static func configure(_ session: AVCaptureSession) {
        session.sessionPreset = .high
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
    }

    /// On `queue`.
    static func open(_ session: AVCaptureSession, on queue: DispatchQueue) {
        guard let device = session.inputs.lazy.compactMap({ ($0 as? AVCaptureDeviceInput)?.device }).first else { return }
        ScannerCamera(
            device: device, start: session.startRunning, isRunning: { session.isRunning },
            later: {
                // Made on `queue` and run on it: it never crosses to another.
                nonisolated(unsafe) let work = $0
                queue.asyncAfter(deadline: .now() + 0.2) { work() }
            }
        ).open()
    }
}
