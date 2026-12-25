import CutmanCamera
import SwiftUI

/// What helps the eye and is never in the video (O20): switched on one by one.
struct AidsPanel: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        let off = controller.areAidsOffForRate
        ToolPanel {
            // Above 60 fps the choice is kept for later.
            if off, let text = controller.aidsOffText { PanelWarning(text: text, identifier: "camera.aids.line") }
            HStack(spacing: 8) {
                aid(String(localized: "Fuoco"), \.peaking, isOff: off, help: String(localized: "Un contorno verde su quello che è nitido"), id: "camera.aids.focus") {
                    FocusIcon(isInFocus: $0)
                }
                aid("Zebra", \.zebra, isOff: off, help: String(localized: "Righe sulle zone troppo chiare"), id: "camera.aids.zebra") { _ in
                    PlainIcon(.zebra)
                }
                aid(String(localized: "Audio"), \.audio, isOff: false, help: String(localized: "I livelli del microfono"), id: "camera.aids.audio") { _ in
                    PlainIcon(.audio)
                }
            }
        }
    }

    private func aid(
        _ title: String, _ aid: WritableKeyPath<CameraAids, Bool>, isOff: Bool, help: String, id: String,
        @ViewBuilder icon: (Bool) -> some View
    ) -> some View {
        let isOn = controller.aids[keyPath: aid]
        return Button {
            controller.setAids { $0[keyPath: aid].toggle() }
        } label: {
            HStack(spacing: 8) {
                icon(isOn).frame(width: 23, height: 23)
                Text(title).condensed(.body).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(isOn ? Palette.background : Palette.text)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 60)
            .background(isOn ? Palette.yellow : Palette.card, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isOff ? 0.45 : 1)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? String(localized: "Acceso") : String(localized: "Spento"))
        .accessibilityHint(isOff ? controller.aidsOffText ?? help : help)
        .accessibilityIdentifier(id)
    }
}
