import CutmanCamera
import SwiftUI

/// The modes this lens and format have, and the one that works now.
@MainActor
struct StabilizationChoice {
    let modes: [StabilizationMode]
    let used: StabilizationMode
    /// Why it is not the wanted one.
    let reason: String?

    init(_ controller: CameraController) {
        let settings = controller.book.current
        let fps = controller.usedFPS
        let format = controller.capabilities.format(lens: controller.lensID, resolution: settings.resolution, fps: fps)
        modes = StabilizationMode.allCases.filter { $0 == .off || format?.stabilization.contains($0) ?? false }
        used = format.map { settings.fitted(to: $0, fps: fps).stabilization } ?? .off
        if fps > 60 {
            reason = "A \(fps) fps si spegne da sola. Torna a 60 fps o meno."
        } else if used != settings.stabilization {
            reason = "«\(CameraWords.stabilization(settings.stabilization))» non c'è con questo obiettivo e questo formato."
        } else {
            reason = nil
        }
    }
}

/// Q12: each with a drawing of how much it shakes and how much it cuts.
struct StabilizationPage: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        let choice = StabilizationChoice(controller)
        VStack(spacing: 8) {
            ForEach(choice.modes, id: \.self) { mode in row(mode, isOn: mode == choice.used) }
        }
        .disabled(host.isRecording)
        // Nothing but the picture moves while it records.
        .iconsStill(host.isRecording)
        if let reason = choice.reason { SettingsNote(text: reason) }
        if host.isRecording { SettingsNote(text: "Bloccata mentre registri.") }
    }

    private func row(_ mode: StabilizationMode, isOn: Bool) -> some View {
        Button {
            Task { await host.change { $0.stabilization = mode } }
        } label: {
            HStack(spacing: 14) {
                StabilizationDrawing(mode: mode, isOn: isOn)
                VStack(alignment: .leading, spacing: 2) {
                    Text(CameraWords.stabilization(mode)).font(.callout.weight(.semibold)).foregroundStyle(Palette.text)
                    Text(CameraWords.stabilizationHelp(mode)).font(.footnote).foregroundStyle(Palette.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(minHeight: 76)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isOn ? Palette.yellow : .clear, lineWidth: 2))
            .contentShape(Rectangle())
            .opacity(host.isRecording && !isOn ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(CameraWords.stabilization(mode)). \(CameraWords.stabilizationHelp(mode))")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("stabilization.\(mode.rawValue)")
    }
}
