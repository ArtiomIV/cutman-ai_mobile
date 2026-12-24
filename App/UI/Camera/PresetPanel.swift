import CutmanCamera
import SwiftUI

/// The presets over the picture (O7, O11): a tap puts one in use.
struct PresetPanel: View {
    let host: CameraHost
    let controller: CameraController
    let isLandscape: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(controller.book.active?.name ?? "Preset")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(host.presetState).font(.caption).foregroundStyle(Palette.muted)
                        .accessibilityIdentifier("camera.preset.state")
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if isLandscape {
                    save.fixedSize()
                    new.fixedSize()
                }
                CloseButton(identifier: "camera.preset.close") { host.panel = nil }
            }
            list
            if !isLandscape {
                HStack(spacing: 8) {
                    save
                    new
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(Palette.background.opacity(0.88), in: Rectangle())
    }

    private var save: some View {
        let canSave = controller.book.active != nil && controller.book.isModified
        return Button { Task { await host.savePreset() } } label: {
            Text("Salva nel preset").frame(maxWidth: isLandscape ? nil : .infinity)
        }
        .buttonStyle(PanelPillStyle(isOn: canSave))
        .disabled(!canSave)
        .opacity(canSave ? 1 : 0.45)
        .accessibilityIdentifier("camera.preset.save")
    }

    private var new: some View {
        Button { host.askNewPreset() } label: {
            Label("Nuovo preset", systemImage: "plus").frame(maxWidth: isLandscape ? nil : .infinity)
        }
        .buttonStyle(PanelPillStyle(isDimmed: host.isRecording))
        .accessibilityIdentifier("camera.preset.new")
    }

    private var list: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if controller.book.presets.isEmpty {
                        Text("Non c'è ancora nessun preset: «Nuovo preset» salva i valori di adesso con un nome.")
                            .font(.footnote)
                            .foregroundStyle(Palette.muted)
                            .frame(maxWidth: 320, alignment: .leading)
                    }
                    ForEach(controller.book.presets, content: tile)
                }
            }
            .onAppear { scroll.scrollTo(controller.book.activeID, anchor: .center) }
        }
        .frame(height: 54)
    }

    private func tile(_ preset: CameraPreset) -> some View {
        let isOn = preset.id == controller.book.activeID
        let refusal = controller.refusal(for: preset.settings)
        return Button {
            Task { await host.use(preset) }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(preset.name).font(.subheadline.weight(.bold)).foregroundStyle(Palette.text)
                Text(preset.settings.summary(lutName: controller.lutName)).font(.caption).foregroundStyle(Palette.muted)
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minWidth: 200, maxWidth: 300, minHeight: 54, maxHeight: 54, alignment: .leading)
            .overlay(
                RoundedRectangle(cornerRadius: 9).strokeBorder(isOn ? Palette.yellow : Palette.strongBorder, lineWidth: isOn ? 2 : 1))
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
