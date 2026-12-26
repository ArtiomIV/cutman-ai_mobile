import CutmanCamera
import SwiftUI

/// S12: the commands have turned for the shape and the phone has not yet; and
/// the way back.
struct TurnHint: View {
    let host: CameraHost

    var body: some View {
        if let shape = host.shapeToTurnFor {
            // Side by side they are too wide for a phone upright.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { content(shape) }
                VStack(spacing: 8) { content(shape) }
            }
        }
    }

    @ViewBuilder
    private func content(_ shape: VideoShape) -> some View {
        Text("Gira il telefono: adesso è \(shape.text)")
            .font(.subheadline)
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 18)
            .frame(minHeight: 36)
            .background(Palette.glass, in: Capsule())
            .fixedSize()
            .accessibilityIdentifier("camera.turn")
        Button("Torna ad Auto") { Task { await host.backToAutoShape() } }
            .buttonStyle(PanelPillStyle(fill: Palette.glass))
            .fixedSize()
            .accessibilityIdentifier("camera.autoShape")
    }
}
