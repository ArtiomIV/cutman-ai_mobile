import CutmanAppModel
import CutmanCamera
import SwiftUI

/// Label, time, stabilization, what the take saves with the minutes left, and
/// format, on one line (Q1, Q5, P3).
struct CameraTopBar: View {
    let host: CameraHost
    let controller: CameraController
    let layout: CameraLayout

    var body: some View {
        let signs = TakeSigns(controller, isRoomy: layout.isLandscape)
        ZStack {
            HStack(spacing: 12) {
                label
                Spacer(minLength: 0)
                HStack(spacing: layout.isLandscape ? 12 : 8) {
                    if !host.hasMicrophone { microphone }
                    stabilization
                    if layout.hasSignsInBar || !signs.hasFiles { TakeSignsView(signs: signs, space: controller.space) }
                    format
                }
                // Never under the time.
                .minimumScaleFactor(0.7)
                .frame(maxWidth: layout.topBar.width / 2 - 56, alignment: .trailing)
            }
            timer
        }
        .font(.body.weight(.semibold))
        .fontWidth(.condensed)
        .foregroundStyle(Palette.text)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.glass)
    }

    /// Nothing when the regia is not in use: how it is doing is in the button
    /// of the connections.
    @ViewBuilder
    private var label: some View {
        if host.model.usesRegia, let label = host.label {
            Text(label)
                .font(.title3.weight(.bold))
                .foregroundStyle(Palette.yellow)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: layout.topBar.width * 0.3, alignment: .leading)
                .accessibilityLabel("Etichetta \(label)")
                .accessibilityIdentifier("camera.label")
        }
    }

    private var timer: some View {
        TimelineView(.periodic(from: controller.recordingSince ?? .now, by: 1)) { context in
            let seconds = controller.recordingSince.map { context.date.timeIntervalSince($0) } ?? 0
            Text(CameraWords.timer(seconds))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    controller.recordingSince == nil ? Color.clear : Palette.red, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel(controller.recordingSince == nil
                        ? String(localized: "Non registra")
                        : String(localized: "Registra da \(CameraWords.timer(seconds))"))
                .accessibilityIdentifier("camera.timer")
        }
    }

    private var microphone: some View {
        Image(systemName: "mic.slash.fill")
            .font(.footnote)
            .foregroundStyle(Palette.yellow)
            .accessibilityLabel("Video senza audio")
    }

    /// As iOS does it now; no icon while nobody knows.
    @ViewBuilder
    private var stabilization: some View {
        if let mode = controller.activeStabilization, controller.state != .off {
            StabilizationIcon(isOn: mode != .off)
                .frame(width: 20, height: 20)
                .accessibilityElement()
                .accessibilityLabel("Stabilizzazione \(CameraWords.stabilization(mode).lowercased())")
                .accessibilityIdentifier("camera.stabilization")
        }
    }

    private var format: some View {
        let settings = controller.book.current
        let fps = controller.active?.fps ?? settings.wantedFPS
        let resolution = CameraWords.resolution(settings.resolution)
        let shape = settings.shape == .auto ? nil : settings.shape.text
        let size = [shape, resolution].compactMap(\.self).joined(separator: ", ")
        return Button {
            host.isFormatOpen.toggle()
        } label: {
            HStack(spacing: 8) {
                if let shape { Text(shape).foregroundStyle(Palette.yellow) }
                Text("\(resolution) \(fps)")
                    .monospacedDigit()
                    .foregroundStyle(host.isFormatOpen ? Palette.yellow : Palette.text)
            }
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(host.isRecording || controller.state == .off)
        .fixedSize()
        .accessibilityLabel("Formato, \(size), \(String(fps)) fps")
        .accessibilityHint(host.isRecording
                ? String(localized: "Bloccato mentre registri")
                : String(localized: "Obiettivo, risoluzione e fotogrammi"))
        .accessibilityIdentifier("camera.format")
    }
}
