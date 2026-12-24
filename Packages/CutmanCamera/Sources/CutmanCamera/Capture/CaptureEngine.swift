#if os(iOS)
    import AVFoundation
    import Foundation

    /// The camera itself: session, LUT, screen, file.
    ///
    /// Two queues. `control` owns the session and the device; `frames` owns
    /// the recorder, the statistics and everything per frame. Neither ever
    /// waits for the other from inside a frame.
    public final class CaptureEngine: NSObject, CaptureDriving, @unchecked Sendable {
        // @unchecked: every stored property belongs to one of the two queues,
        // as written next to it.
        public let session = AVCaptureSession()
        public let events: AsyncStream<CaptureEvent>

        private let send: AsyncStream<CaptureEvent>.Continuation
        private let control = DispatchQueue(label: "cutman.camera.control")
        private let frames = DispatchQueue(label: "cutman.camera.frames", qos: .userInteractive)
        private let catalog = LensCatalog()
        private let router: FrameRouter
        private let meter = SharedAudioMeter()
        private let videoOutput = AVCaptureVideoDataOutput()
        private let audioOutput = AVCaptureAudioDataOutput()

        // control
        private var videoInput: AVCaptureDeviceInput?
        private var audioInput: AVCaptureDeviceInput?
        private var active: ActiveCapture?
        private var servo: ExposureServo?
        private var servoTimer: (any DispatchSourceTimer)?
        /// Exposure locked by the operator from this moment on.
        private var servoHoldsFrom: Date?
        /// The padlock: focus and exposure stay where the operator put them.
        private var isLocked = false
        /// The format in use, and the values the sensor has from the settings.
        private var capability: FormatCapability?
        private var fitted = CameraSettings()
        private var pressure: NSKeyValueObservation?
        /// Of the lens in use: a new one at every change of lens.
        private var rotation: AVCaptureDevice.RotationCoordinator?
        private var outputsAdded = false
        /// Zoom of the lens itself (2 for the crop of a 1x).
        private var baseZoom = 1.0

        // frames
        private var recorder: SegmentedRecorder?
        private var screen: AVSampleBufferVideoRenderer?
        /// Of the last picture shown: one that comes later than a newer one is
        /// not.
        private var lastShown = CMTime.zero
        private var stats = CaptureStats()
        private var failureSent = false

        public override init() {
            fatalError("use make()")
        }

        private init(router: FrameRouter) {
            self.router = router
            (events, send) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(32))
            super.init()
            observe()
        }

        public static func make() throws -> CaptureEngine {
            CaptureEngine(router: try FrameRouter())
        }

        public var capabilities: CameraCapabilities { catalog.capabilities }

        // MARK: - Session

        /// Applies lens, format, rate, stabilization and the manual values.
        /// The rate must be one the lens has (`CameraCapabilities.resolve`).
        public func configure(
            lens id: String, settings: CameraSettings, fps: Int, audio: Bool
        ) async throws -> ActiveCapture {
            try await onControl { engine in
                try engine.configureNow(lens: id, settings: settings, fps: fps, audio: audio)
            }
        }

        public func start() async {
            _ = try? await onControl { engine in
                if !engine.session.isRunning { engine.session.startRunning() }
            }
        }

        public func stop() async {
            _ = try? await onControl { engine in
                engine.servoTimer?.cancel()
                engine.servoTimer = nil
                if engine.session.isRunning { engine.session.stopRunning() }
            }
        }

        private func onControl<T: Sendable>(_ work: @escaping @Sendable (CaptureEngine) throws -> T) async throws -> T {
            try await withCheckedThrowingContinuation { continuation in
                control.async { continuation.resume(with: Result { try work(self) }) }
            }
        }

        private func configureNow(lens id: String, settings: CameraSettings, fps: Int, audio: Bool) throws
            -> ActiveCapture
        {
            guard let entry = catalog.entry(id) else { throw CaptureError.noLens(id) }
            guard
                let index = entry.lens.formats.firstIndex(where: {
                    $0.resolution == settings.resolution && $0.supports(fps: fps)
                })
            else { throw CaptureError.notSupported }
            let capability = entry.lens.formats[index]
            let fitted = settings.fitted(to: capability, fps: fps)
            let device = entry.device

            session.beginConfiguration()
            defer { session.commitConfiguration() }
            session.sessionPreset = .inputPriority
            session.automaticallyConfiguresCaptureDeviceForWideColor = false
            if videoInput?.device.uniqueID != device.uniqueID {
                let input = try AVCaptureDeviceInput(device: device)
                let old = videoInput
                if let old { session.removeInput(old) }
                guard session.canAddInput(input) else {
                    if let old { session.addInput(old) }
                    throw CaptureError.cannotConfigure("video input")
                }
                session.addInput(input)
                videoInput = input
                rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
                watchPressure(of: device)
            }
            try configureAudio(audio)
            try addOutputs()

            do {
                try device.lockForConfiguration()
            } catch {
                throw CaptureError.cannotConfigure("lock")
            }
            device.activeFormat = entry.formats[index]
            // 1/30 exactly may fall a hair outside «...30.00003»: the range's own end then.
            let duration = Self.frameDuration(fps: fps, in: entry.formats[index])
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.activeColorSpace = .sRGB
            if entry.formats[index].isVideoHDRSupported {
                device.automaticallyAdjustsVideoHDREnabled = false
                device.isVideoHDREnabled = false
            }
            device.videoZoomFactor = min(
                max(entry.deviceZoom, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            baseZoom = Double(entry.deviceZoom)
            isLocked = false
            applyFocus(fitted, to: device)
            applyWhite(fitted, to: device)
            device.unlockForConfiguration()

            if let connection = videoOutput.connection(with: .video), connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = fitted.stabilization.av
            }
            self.capability = capability
            self.fitted = fitted
            applyExposure(ExposureServo(settings: settings, format: capability, fps: fps), to: device)
            let result = ActiveCapture(
                lensID: id, fps: fps, resolution: settings.resolution, stabilization: fitted.stabilization,
                hasAudio: audioInput != nil)
            active = result
            return result
        }

        /// Only what is different: a new ISO must not undo a focus locked by hand.
        public func apply(_ settings: CameraSettings) async -> Bool {
            let done = try? await onControl { engine -> Bool in
                guard let active = engine.active, let capability = engine.capability,
                    let device = engine.videoInput?.device
                else { return false }
                let next = settings.fitted(to: capability, fps: active.fps)
                let before = engine.fitted
                if next.focus != before.focus || next.whiteBalance != before.whiteBalance {
                    guard (try? device.lockForConfiguration()) != nil else { return false }
                    if next.focus != before.focus { engine.applyFocus(next, to: device) }
                    if next.whiteBalance != before.whiteBalance { engine.applyWhite(next, to: device) }
                    device.unlockForConfiguration()
                }
                if next.iso != before.iso || next.shutter != before.shutter || next.antiflicker != before.antiflicker {
                    engine.applyExposure(ExposureServo(settings: settings, format: capability, fps: active.fps), to: device)
                }
                engine.fitted = next
                return true
            }
            return done ?? false
        }

        public func readout() async -> CameraReadout? {
            let read = try? await onControl { engine -> CameraReadout? in
                guard let device = engine.videoInput?.device, engine.session.isRunning else { return nil }
                let shutter = device.exposureDuration.seconds
                guard shutter.isFinite, shutter > 0 else { return nil }
                let values = device.temperatureAndTintValues(
                    for: Self.inRange(device.deviceWhiteBalanceGains, of: device))
                let now = CameraReadout(
                    iso: device.iso, shutter: shutter, lensPosition: device.lensPosition,
                    white: WhiteBalance(kelvin: Double(values.temperature), tint: Double(values.tint)))
                return now.isFinite ? now : nil
            }
            return read ?? nil
        }

        /// What iOS turned on, once the session runs.
        public func activeStabilization() async -> StabilizationMode {
            (try? await onControl { engine in
                engine.videoOutput.connection(with: .video).map { StabilizationMode($0.activeVideoStabilizationMode) }
                    ?? .off
            }) ?? .off
        }

        /// How the phone is held, for the file (`RotationCoordinator`).
        public func captureRotation() async -> Int? {
            let angle = try? await onControl { engine in
                engine.rotation.map { Int($0.videoRotationAngleForHorizonLevelCapture.rounded()) }
            }
            return angle ?? nil
        }

        /// ISO, shutter in seconds and distance from the metered target (EV).
        public func exposure() async -> (iso: Float, shutter: Double, offset: Float)? {
            let read = try? await onControl { engine -> [Double]? in
                guard let device = engine.videoInput?.device else { return nil }
                return [Double(device.iso), device.exposureDuration.seconds, Double(device.exposureTargetOffset)]
            }
            guard let values = read ?? nil else { return nil }
            return (Float(values[0]), values[1], Float(values[2]))
        }

        private static func frameDuration(fps: Int, in format: AVCaptureDevice.Format) -> CMTime {
            let exact = CMTime(value: 1, timescale: CMTimeScale(fps))
            let ranges = format.videoSupportedFrameRateRanges
            if ranges.contains(where: { $0.minFrameDuration <= exact && exact <= $0.maxFrameDuration }) { return exact }
            return ranges.map(\.minFrameDuration).min { abs($0.seconds - exact.seconds) < abs($1.seconds - exact.seconds) }
                ?? exact
        }

        private func configureAudio(_ wanted: Bool) throws {
            if !wanted {
                if let audioInput { session.removeInput(audioInput) }
                audioInput = nil
                return
            }
            guard audioInput == nil, let microphone = AVCaptureDevice.default(for: .audio),
                let input = try? AVCaptureDeviceInput(device: microphone), session.canAddInput(input)
            else { return }
            session.addInput(input)
            audioInput = input
        }

        private func addOutputs() throws {
            guard !outputsAdded else { return }
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ]
            // A frame that finds the previous one still at work waits its turn:
            // at 120 fps the time left is short, and a recording wants them all.
            videoOutput.alwaysDiscardsLateVideoFrames = false
            videoOutput.setSampleBufferDelegate(self, queue: frames)
            audioOutput.setSampleBufferDelegate(self, queue: frames)
            guard session.canAddOutput(videoOutput) else { throw CaptureError.cannotConfigure("video output") }
            session.addOutput(videoOutput)
            if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
            outputsAdded = true
        }

        // MARK: - Focus, exposure, white

        /// The device must be locked.
        private func applyFocus(_ settings: CameraSettings, to device: AVCaptureDevice) {
            switch settings.focus {
            case .fixed(let position) where device.isLockingFocusWithCustomLensPositionSupported:
                guard position.isFinite else { return }
                device.setFocusModeLocked(lensPosition: position.clamped(to: 0...1))
            default:
                applyAutoFocus(to: device)
            }
        }

        /// The device must be locked. `autoFocus` focuses once, then stays:
        /// that is the padlock.
        private func applyAutoFocus(to device: AVCaptureDevice) {
            let mode: AVCaptureDevice.FocusMode = isLocked ? .autoFocus : .continuousAutoFocus
            if device.isFocusModeSupported(mode) { device.focusMode = mode }
        }

        /// Gains out of range are an exception, not an error.
        private static func inRange(
            _ gains: AVCaptureDevice.WhiteBalanceGains, of device: AVCaptureDevice
        ) -> AVCaptureDevice.WhiteBalanceGains {
            let top = max(1, device.maxWhiteBalanceGain)
            return AVCaptureDevice.WhiteBalanceGains(
                redGain: gains.redGain.clamped(to: 1...top), greenGain: gains.greenGain.clamped(to: 1...top),
                blueGain: gains.blueGain.clamped(to: 1...top))
        }

        /// The device must be locked.
        private func applyWhite(_ settings: CameraSettings, to device: AVCaptureDevice) {
            switch settings.whiteBalance {
            case .fixed(let white) where device.isLockingWhiteBalanceWithCustomDeviceGainsSupported:
                guard white.isFinite else { return }
                let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                    temperature: Float(white.kelvin), tint: Float(white.tint))
                // `inRange` makes a gain that is not a number 1.
                device.setWhiteBalanceModeLocked(with: Self.inRange(device.deviceWhiteBalanceGains(for: values), of: device))
            default:
                if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                }
            }
        }

        private func applyExposure(_ servo: ExposureServo?, to device: AVCaptureDevice) {
            self.servo = servo
            // Locked by hand and then given another value: that one first,
            // then it stays again.
            servoHoldsFrom = isLocked ? Date().addingTimeInterval(1.5) : nil
            servoTimer?.cancel()
            servoTimer = nil
            guard servo != nil, device.isExposureModeSupported(.custom) else {
                let mode: AVCaptureDevice.ExposureMode = isLocked ? .autoExpose : .continuousAutoExposure
                guard device.isExposureModeSupported(mode), (try? device.lockForConfiguration()) != nil else { return }
                device.exposureMode = mode
                device.unlockForConfiguration()
                return
            }
            let timer = DispatchSource.makeTimerSource(queue: control)
            timer.schedule(deadline: .now(), repeating: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.exposureStep() }
            servoTimer = timer
            timer.resume()
        }

        private func exposureStep() {
            guard let servo, let device = videoInput?.device, session.isRunning else { return }
            if let servoHoldsFrom, Date() >= servoHoldsFrom { return }
            let now = device.exposureDuration.seconds
            let offset = device.exposureTargetOffset
            guard now > 0, now.isFinite, device.iso > 0, device.iso.isFinite, offset.isFinite else { return }
            let next = servo.step(iso: device.iso, shutter: now, offset: offset)
            guard let target = next ?? (device.exposureMode == .custom ? nil : (iso: device.iso, shutter: now)),
                target.iso.isFinite, target.shutter.isFinite, (try? device.lockForConfiguration()) != nil
            else { return }
            // The format's own limits: a hair outside is an exception.
            let format = device.activeFormat
            let duration = CMTime(seconds: target.shutter, preferredTimescale: 1_000_000_000)
            device.setExposureModeCustom(
                duration: min(max(duration, format.minExposureDuration), format.maxExposureDuration),
                iso: target.iso.clamped(to: format.minISO...format.maxISO), completionHandler: nil)
            device.unlockForConfiguration()
        }

        public func setZoom(_ factor: Double) async -> Double {
            let applied = try? await onControl { engine -> Double in
                guard factor.isFinite, let device = engine.videoInput?.device,
                    (try? device.lockForConfiguration()) != nil
                else { return 1 }
                defer { device.unlockForConfiguration() }
                let wanted = CGFloat(max(1, factor) * engine.baseZoom)
                let zoom = min(max(wanted, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
                device.videoZoomFactor = zoom
                return Double(zoom) / engine.baseZoom
            }
            return applied ?? 1
        }

        public func focus(at point: SIMD2<Double>?, locked: Bool) async {
            _ = try? await onControl { engine in
                guard let device = engine.videoInput?.device, (try? device.lockForConfiguration()) != nil else { return }
                defer { device.unlockForConfiguration() }
                let point = point ?? SIMD2(0.5, 0.5)
                guard point.x.isFinite, point.y.isFinite else { return }
                let place = CGPoint(x: point.x.clamped(to: 0...1), y: point.y.clamped(to: 0...1))
                let plan = TapPlan(
                    isFocusFixed: engine.fitted.focus != .auto && device.isLockingFocusWithCustomLensPositionSupported,
                    hasServo: engine.servo != nil, locked: locked)
                engine.isLocked = locked
                if plan.focus != .stays {
                    if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = place }
                    engine.applyAutoFocus(to: device)
                }
                if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = place }
                let exposure: AVCaptureDevice.ExposureMode
                switch plan.exposure {
                case .servo(let holds):
                    // The new point is metered first, then the values stay.
                    engine.servoHoldsFrom = holds ? Date().addingTimeInterval(1.5) : nil
                    return
                case .once: exposure = .autoExpose
                case .follows: exposure = .continuousAutoExposure
                }
                if device.isExposureModeSupported(exposure) { device.exposureMode = exposure }
            }
        }

        // MARK: - Screen and LUT

        /// The layer's renderer: it gets the same frames as the file.
        public func show(on renderer: AVSampleBufferVideoRenderer?) {
            let box = Unchecked(renderer)
            frames.async { self.screen = box.value }
        }

        public func setLUT(_ table: CubeLUT?, intensity: Float, inVideo: Bool) throws {
            try router.lut.setLUT(table, intensity: intensity)
            frames.async { self.router.lutInVideo = inVideo }
        }

        public func smallFrame(rotation: Int) async -> SmallFrame? { await router.smallFrame(rotation: rotation) }

        public func setAudioMeter(_ on: Bool) { meter.set(on) }

        public func audioLevels() -> [AudioLevel] { meter.levels }

        public func setPreview(_ setup: PreviewSetup) { router.setPreview(setup) }

        // MARK: - Recording

        /// - Parameters:
        ///   - rotation: clockwise degrees to show the frame upright.
        ///   - newFile: the URL of the next file (more than one only past the
        ///     regia's size limit); never called on the main thread.
        public func startRecording(
            rotation: Int, limit: Int64,
            newFile: @escaping @Sendable (_ index: Int) throws -> URL
        ) async throws {
            try await onControl { engine in
                guard let active = engine.active else { throw CaptureError.notSupported }
                let video = engine.videoOutput.recommendedVideoSettings(
                    forVideoCodecType: .hevc, assetWriterOutputFileType: .mov)
                let audio =
                    active.hasAudio ? engine.audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov) : nil
                let format = MovieWriter.Format(
                    width: active.resolution.width, height: active.resolution.height, fps: active.fps,
                    rotation: rotation, video: video, audio: audio)
                guard engine.frames.sync(execute: { engine.recorder == nil }) else {
                    throw CaptureError.alreadyRecording
                }
                // Opening a file takes longer than a frame lasts: here, where
                // no frame waits. `control` is serial, so no second start.
                let recorder = try SegmentedRecorder(limit: limit) { index in
                    try MovieWriter(url: try newFile(index), format: format)
                }
                engine.frames.sync {
                    engine.failureSent = false
                    engine.recorder = recorder
                }
            }
        }

        /// Closes the files. Empty when nothing was being recorded.
        public func stopRecording() async -> [SegmentedRecorder.Outcome] {
            let recorder: SegmentedRecorder? = await withCheckedContinuation { continuation in
                frames.async {
                    let running = self.recorder
                    self.recorder = nil
                    continuation.resume(returning: running)
                }
            }
            // Out of `frames` now: nobody else touches it.
            return await recorder?.finish() ?? []
        }

        public func currentStats(reset: Bool = false) async -> CaptureStats {
            await withCheckedContinuation { continuation in
                frames.async {
                    continuation.resume(returning: self.stats)
                    if reset { self.stats = CaptureStats() }
                }
            }
        }

        // MARK: - System

        private func observe() {
            let center = NotificationCenter.default
            center.addObserver(
                self, selector: #selector(wasInterrupted), name: AVCaptureSession.wasInterruptedNotification,
                object: session)
            center.addObserver(
                self, selector: #selector(interruptionEnded), name: AVCaptureSession.interruptionEndedNotification,
                object: session)
            center.addObserver(
                self, selector: #selector(runtimeError), name: AVCaptureSession.runtimeErrorNotification,
                object: session)
        }

        @objc private func wasInterrupted(_ note: Notification) {
            let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            let cause: InterruptionCause
            switch raw.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:)) {
            case .audioDeviceInUseByAnotherClient: cause = .phoneCall
            case .videoDeviceNotAvailableInBackground: cause = .background
            case .videoDeviceNotAvailableDueToSystemPressure: cause = .heat
            default: cause = .otherApp
            }
            send.yield(.interrupted(cause))
        }

        @objc private func interruptionEnded(_ note: Notification) {
            send.yield(.interruptionEnded)
        }

        @objc private func runtimeError(_ note: Notification) {
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            send.yield(.sessionFailed("\(error?.domain ?? "?") \(error?.code ?? 0)"))
        }

        private func watchPressure(of device: AVCaptureDevice) {
            pressure = device.observe(\.systemPressureState, options: [.initial, .new]) { [send] device, _ in
                let level: HeatLevel
                switch device.systemPressureState.level {
                case .serious: level = .serious
                case .critical: level = .critical
                case .shutdown: level = .shutdown
                default: level = .normal
                }
                send.yield(.pressure(level))
            }
        }
    }

    // MARK: - Frames

    extension CaptureEngine: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate
    {
        public func captureOutput(
            _ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection
        ) {
            if output === audioOutput {
                record { try $0.append(audio: sample) }
                meter.hear(sample)
                return
            }
            guard let original = CMSampleBufferGetImageBuffer(sample) else { return }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            let started = CACurrentMediaTime()
            let routed = router.route(original, isRecording: recorder != nil) { frame in
                record { try $0.append(frame, at: time) }
            } deliver: { [weak self] picture in
                guard let self else { return }
                self.frames.async { self.show(picture.value, at: time) }
            }
            if routed.renderFailed { stats.renderErrors += 1 }
            stats.frames += 1
            stats.renderSeconds += routed.renderSeconds
            stats.slowestRender = max(stats.slowestRender, routed.renderSeconds)
            stats.fileDropped = recorder?.dropped ?? 0
            if let screen = routed.screen { show(screen, at: time) }
            let whole = CACurrentMediaTime() - started
            stats.frameSeconds += whole
            stats.slowestFrame = max(stats.slowestFrame, whole)
        }

        public func captureOutput(
            _ output: AVCaptureOutput, didDrop sample: CMSampleBuffer, from connection: AVCaptureConnection
        ) {
            guard output === videoOutput else { return }
            stats.lateFrames += 1
            let reason = CMGetAttachment(
                sample, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
            stats.lateReasons[(reason as? String) ?? "unknown", default: 0] += 1
        }

        private func record(_ append: (SegmentedRecorder) throws -> Void) {
            guard let recorder, !failureSent else { return }
            do {
                try append(recorder)
            } catch {
                // Once: whoever listens stops the recording and keeps the file.
                failureSent = true
                send.yield(.recordingFailed("\(error)"))
            }
        }

        private func show(_ frame: CVPixelBuffer, at time: CMTime) {
            guard let screen, time > lastShown else { return }
            lastShown = time
            if screen.requiresFlushToResumeDecoding { screen.flush() }
            guard screen.isReadyForMoreMediaData else { return }
            var description: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: nil, imageBuffer: frame, formatDescriptionOut: &description)
            guard let description else { return }
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            CMSampleBufferCreateReadyWithImageBuffer(
                allocator: nil, imageBuffer: frame, formatDescription: description, sampleTiming: &timing,
                sampleBufferOut: &sample)
            guard let sample else { return }
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
                CFArrayGetCount(attachments) > 0
            {
                let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
                CFDictionarySetValue(
                    first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
            screen.enqueue(sample)
        }
    }
#endif
