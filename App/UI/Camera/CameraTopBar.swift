import CutmanAppModel
import CutmanCamera
import SwiftUI

/// Label, time, stabilization, minutes left and format, on one line (Q1, Q5).
struct CameraTopBar: View {
    let host: CameraHost
    let controller: CameraController
    let layout: CameraLayout

    var body: some View {
        ZStack {
            HStack(spacing: 12) {
                label
                Spacer(minLength: 0)
                HStack(spacing: layout.isLandscape ? 12 : 8) {
                    if !host.hasMicrophone { microphone }
                    stabilization
                    minutes
                    format
                }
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
                .accessibilityLabel(controller.recordingSince == nil ? "Non registra" : "Registra da \(CameraWords.timer(seconds))")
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

    /// Upright there is room for it only when it matters.
    @ViewBuilder
    private var minutes: some View {
        if let left = controller.minutesLeft, layout.isLandscape || controller.space != .enough {
            Text(CameraWords.minutes(left))
                .fontWeight(.medium)
                .monospacedDigit()
                .foregroundStyle(spaceColor)
                .accessibilityLabel(CameraWords.minutesSpoken(left))
                .accessibilityIdentifier("camera.minutes")
        }
    }

    private var spaceColor: Color {
        switch controller.space {
        case .enough: Palette.text
        case .warning: Palette.yellow
        case .stop: Palette.red
        }
    }

    private var format: some View {
        let settings = controller.book.current
        let fps = controller.active?.fps ?? settings.wantedFPS
        let resolution = CameraWords.resolution(settings.resolution)
        return Button {
            host.isFormatOpen.toggle()
        } label: {
            Text("\(resolution) \(fps)")
                .monospacedDigit()
                .foregroundStyle(host.isFormatOpen ? Palette.yellow : Palette.text)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(host.isRecording || controller.state == .off)
        .fixedSize()
        .accessibilityLabel("Formato, \(resolution), \(fps) fps")
        .accessibilityHint(host.isRecording ? "Bloccato mentre registri" : "Obiettivo, risoluzione e fotogrammi")
        .accessibilityIdentifier("camera.format")
    }
}
