import AVKit
import SwiftUI

/// The buttons of the phone do what the red one does (T16.44).
extension CameraHost {
    var buttonMoment: ButtonMoment {
        ButtonMoment(
            isInFront: isInFront && card == nil && !isPickingLUT, isBusy: isStarting || isClosing,
            isRecording: controller?.state == .recording, canRecord: canRecord)
    }

    var listensToButtons: Bool { buttons.listens(at: buttonMoment, on: parts.phoneButtons) }

    @discardableResult
    func hear(_ button: RecordButtons.Button, _ phase: ButtonPresses.Phase) -> Task<Void, Never>? {
        guard let act = presses.hear(button, phase, buttons.act(button, at: buttonMoment, on: parts.phoneButtons)) else { return nil }
        parts.journal?.add("button \(button): \(act)")
        return Task { await toggleRecording() }
    }
}

/// Behind the whole camera screen, which is never made again: no turn, sheet or
/// closing of the camera takes the listening away. Draws nothing.
struct ButtonsListener: View {
    let host: CameraHost

    var body: some View {
        ButtonsReader(isOn: host.listensToButtons) { host.hear($0, $1) }
            .accessibilityHidden(true)
    }
}

private struct ButtonsReader: UIViewRepresentable {
    let isOn: Bool
    let heard: @MainActor (RecordButtons.Button, ButtonPresses.Phase) -> Void

    func makeUIView(context: Context) -> ButtonsView { ButtonsView() }

    func updateUIView(_ view: ButtonsView, context: Context) {
        view.heard = heard
        view.listen(isOn)
    }
}

/// iOS sends it the presses only while the app uses the camera.
final class ButtonsView: UIView {
    var heard: (@MainActor (RecordButtons.Button, ButtonPresses.Phase) -> Void)?

    init() {
        super.init(frame: .zero)
        guard #available(iOS 17.2, *) else { return }
        // The click of an AirPod: the screen answers, and nothing sounds near
        // the microphone. The buttons of the phone have no sound.
        if #available(iOS 26, *) { AVCaptureEventInteraction.defaultCaptureSoundDisabled = true }
        let interaction = AVCaptureEventInteraction(primary: Self.handler(.others, self), secondary: Self.handler(.volumeUp, self))
        interaction.isEnabled = false
        addInteraction(interaction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Made in code only")
    }

    var isListening: Bool {
        guard #available(iOS 17.2, *) else { return false }
        return interactions.contains { ($0 as? AVCaptureEventInteraction)?.isEnabled == true }
    }

    func listen(_ on: Bool) {
        guard #available(iOS 17.2, *) else { return }
        for case let interaction as AVCaptureEventInteraction in interactions where interaction.isEnabled != on {
            interaction.isEnabled = on
        }
    }

    /// Apple does not say on which thread it is called.
    @available(iOS 17.2, *)
    nonisolated private static func handler(_ button: RecordButtons.Button, _ view: ButtonsView) -> (AVCaptureEvent) -> Void {
        { [weak view] event in
            let phase: ButtonPresses.Phase
            switch event.phase {
            case .began: phase = .began
            case .ended: phase = .ended
            case .cancelled: phase = .cancelled
            @unknown default: return
            }
            Task { @MainActor [weak view] in view?.heard?(button, phase) }
        }
    }
}
