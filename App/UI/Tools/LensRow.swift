import CutmanCamera
import SwiftUI

/// The lenses of this phone. While recording, those without the rate in use
/// are dimmed, and say why when touched.
struct LensRow: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        HStack(spacing: 0) {
            ForEach(controller.capabilities.lenses) { lens in
                let isOn = lens.id == controller.lensID
                let isAllowed = controller.canSelect(lens: lens.id)
                Button {
                    Task { await host.select(lens: lens.id) }
                } label: {
                    Text(CameraWords.lens(isOn ? lens.zoom * controller.zoom : lens.zoom))
                        .condensed(.body)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(isOn ? Palette.yellow : Palette.text)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .opacity(isAllowed ? 1 : 0.35)
                .accessibilityLabel("Obiettivo \(CameraWords.lens(lens.zoom))")
                .accessibilityHint(isAllowed
                        ? "" : String(localized: "Non arriva ai fotogrammi al secondo di questa registrazione"))
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6)
        .background(Palette.glass, in: Capsule())
    }
}

/// Focus and exposure, held where they are.
struct FocusLock: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        Button {
            Task { await host.toggleFocusLock() }
        } label: {
            LockIcon(isLocked: controller.isFocusLocked)
                .frame(width: 21, height: 21)
                .foregroundStyle(controller.isFocusLocked ? Palette.yellow : Palette.text)
                .frame(width: 44, height: 44)
                .background(Palette.glass, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(controller.state == .off)
        .accessibilityLabel(controller.isFixed(.focus)
                ? String(localized: "Blocca l'esposizione") : String(localized: "Blocca fuoco ed esposizione"))
        .accessibilityValue(controller.isFocusLocked ? String(localized: "Bloccati") : String(localized: "Automatici"))
        .accessibilityIdentifier("camera.lock")
    }
}
