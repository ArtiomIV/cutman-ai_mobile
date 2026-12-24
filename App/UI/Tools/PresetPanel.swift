import CutmanCamera
import SwiftUI

/// The presets over the picture: a tap puts one in use.
struct PresetPanel: View {
    let host: CameraHost
    let controller: CameraController

    var body: some View {
        ToolPanel {
            // Over the cards: they do not move.
            if controller.book.active != nil, controller.book.isModified { modified }
            HStack(spacing: 8) {
                list
                Button { host.askNewPreset() } label: { PlusTile() }
                    .buttonStyle(.plain)
                    .opacity(host.isRecording ? 0.45 : 1)
                    .accessibilityLabel("Nuovo preset")
                    .accessibilityIdentifier("camera.preset.new")
            }
            .frame(height: 74)
        }
    }

    private var modified: some View {
        HStack(spacing: 10) {
            Text("«\(controller.book.active?.name ?? "")» modificato")
                .condensed(.callout)
                .foregroundStyle(Palette.yellow)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("camera.preset.state")
            Button("Salva nel preset") { Task { await host.savePreset() } }
                .buttonStyle(PanelPillStyle(isOn: true))
                .fixedSize()
                .accessibilityIdentifier("camera.preset.save")
        }
    }

    @ViewBuilder
    private var list: some View {
        if controller.book.presets.isEmpty {
            Text("Nessun preset. «+» salva i valori di adesso.")
                .font(.footnote)
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { ForEach(controller.book.presets, content: tile) }
                }
                .onAppear { scroll.scrollTo(controller.book.activeID, anchor: .center) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func tile(_ preset: CameraPreset) -> some View {
        let isOn = preset.id == controller.book.activeID
        let refusal = controller.refusal(for: preset.settings)
        return Button {
            Task { await host.use(preset) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(preset.name).condensed(.title3).foregroundStyle(Palette.text)
                HStack(spacing: 6) {
                    LUTDot(lutID: preset.settings.lutID)
                    Text("\(preset.settings.resolution.text) \(preset.settings.wantedFPS)")
                        .condensed(.subheadline, .medium)
                        .foregroundStyle(Palette.muted)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(minWidth: 92, maxWidth: 170, minHeight: 74, maxHeight: 74, alignment: .leading)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isOn ? Palette.yellow : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(refusal == nil ? 1 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(preset.name). \(preset.settings.summary(lutName: controller.lutName))")
        .accessibilityHint(refusal?.text ?? "")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("preset.\(preset.name)")
        .id(Optional(preset.id))
    }
}

/// The colour of a LUT, small; empty without one.
struct LUTDot: View {
    let lutID: String?

    var body: some View {
        Circle()
            .fill(LUTColors.of(lutID: lutID).first)
            .overlay(Circle().strokeBorder(lutID == nil ? Palette.muted : .clear, lineWidth: 1.5))
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }
}
