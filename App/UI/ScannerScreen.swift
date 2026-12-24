@preconcurrency import AVFoundation
import CutmanAppModel
import SwiftUI
import UIKit

/// The QR scanner (N4, second phone). It reads only QR codes; `AppModel`
/// decides whether one is a CutManAI pairing QR.
struct ScannerScreen: View {
    @Bindable var model: AppModel
    /// Off in fixtures: the state given stays.
    var checksCamera = true
    /// The camera screen gives the camera back first: one session at a time.
    var cameraIsFree: @MainActor () async -> Void = {}
    @Environment(\.openURL) private var openURL
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0x1B / 255, green: 0x1C / 255, blue: 0x21 / 255), Color(red: 0.04, green: 0.04, blue: 0.05)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()
            if model.cameraState == .ready {
                QRCameraView(
                    onCode: { model.scanned($0) },
                    onFailure: { model.cameraState = .unavailable }
                )
                .ignoresSafeArea()
                .accessibilityHidden(true)
            }
            if height == .compact, model.cameraState.message == nil {
                // Landscape: the frame in the middle of the picture, the words
                // and «Annulla» beside it.
                HStack(spacing: 24) {
                    frame
                    VStack(spacing: 18) {
                        words
                        refusal
                        cancel
                    }
                    .frame(maxWidth: 340)
                }
                .padding(.horizontal, 24)
            } else {
                VStack(spacing: 22) {
                    Spacer()
                    if let message = model.cameraState.message {
                        cameraProblem(message)
                    } else {
                        frame
                        words.padding(.horizontal, 40)
                        refusal
                    }
                    Spacer()
                    cancel.padding(.bottom, 24)
                }
            }
        }
        .accessibilityIdentifier("screen.scanner")
        .task {
            guard checksCamera else { return }
            await cameraIsFree()
            model.cameraState = await CameraAccess.state()
        }
    }

    private var frame: some View {
        RoundedRectangle(cornerRadius: 22)
            .strokeBorder(Palette.yellow, lineWidth: 3)
            .frame(width: 240, height: 240)
            .accessibilityHidden(true)
    }

    private var words: some View {
        Text("Inquadra il QR sullo schermo della regia")
            .font(.body)
            .multilineTextAlignment(.center)
            .foregroundStyle(Palette.text)
    }

    private var cancel: some View {
        Button("Annulla") { model.closeScanner() }
            .buttonStyle(CapsuleButtonStyle())
    }

    /// «Questo non è un QR di CutManAI», and the other refusals, in a fixed
    /// slot so the frame does not jump.
    private var refusal: some View {
        Text(model.scannerMessage ?? " ")
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(model.scannerMessage == nil ? Color.clear : Palette.red.opacity(0.85), in: Capsule())
            .opacity(model.scannerMessage == nil ? 0 : 1)
            .padding(.horizontal, 24)
            .accessibilityHidden(model.scannerMessage == nil)
            .accessibilityIdentifier("scanner.message")
    }

    private func cameraProblem(_ message: String) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "camera.fill")
                .font(.system(size: 40))
                .foregroundStyle(Palette.muted)
                .accessibilityHidden(true)
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            if model.cameraState == .denied {
                Button("Apri Impostazioni") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.primary)
            }
        }
        .padding(.horizontal, 32)
    }
}

/// The camera permission, as `CameraState`.
enum CameraAccess {
    static func state() async -> CameraState {
        guard AVCaptureDevice.default(for: .video) != nil else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .ready
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video) ? .ready : .denied
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }
}

/// The camera preview that reports every QR it reads.
struct QRCameraView: UIViewControllerRepresentable {
    let onCode: @MainActor (String) -> Void
    let onFailure: @MainActor () -> Void

    func makeUIViewController(context: Context) -> QRScannerController {
        let controller = QRScannerController()
        controller.onCode = onCode
        controller.onFailure = onFailure
        return controller
    }

    func updateUIViewController(_ controller: QRScannerController, context: Context) {
        controller.onCode = onCode
        controller.onFailure = onFailure
    }
}

/// `AVCaptureSession` is not Sendable; it is only started and stopped on
/// `queue`, never touched elsewhere after setup.
private final class SessionBox: @unchecked Sendable {
    let session = AVCaptureSession()
    /// One for every scanner: `cameraIsFree` waits on it.
    static let queue = DispatchQueue(label: "cutman.qr-camera")

    func start() {
        Self.queue.async { [session] in
            if !session.isRunning { ScannerCamera.open(session, on: Self.queue) }
        }
    }

    func stop() {
        Self.queue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }
}

final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: (@MainActor (String) -> Void)?
    var onFailure: (@MainActor () -> Void)?
    private let box = SessionBox()
    private var preview: AVCaptureVideoPreviewLayer?
    private var configured = false
    private let watcher = OrientationWatcher()

    /// After the session of a scanner just closed has really stopped.
    static func cameraIsFree() async {
        await withCheckedContinuation { continuation in
            SessionBox.queue.async { continuation.resume() }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let session = box.session
        guard let device = AVCaptureDevice.default(for: .video),
            let input = try? AVCaptureDeviceInput(device: device),
            session.canAddInput(input)
        else {
            onFailure?()
            return
        }
        session.addInput(input)
        ScannerCamera.configure(session)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            onFailure?()
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        preview = layer
        configured = true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
        turnPreview()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        watcher.watch(view.window?.windowScene) { [weak self] in self?.turnPreview() }
        turnPreview()
    }

    private func turnPreview() {
        let orientation = OrientationWatcher.orientation(of: view)
        guard orientation != .unknown, let connection = preview?.connection else { return }
        let angle = CGFloat(ScreenOrientation.rotation(orientation))
        if connection.isVideoRotationAngleSupported(angle), connection.videoRotationAngle != angle {
            connection.videoRotationAngle = angle
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if configured { box.start() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        box.stop()
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        let codes = metadataObjects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
        // The delegate queue is `.main`.
        MainActor.assumeIsolated {
            for code in codes { onCode?(code) }
        }
    }
}
