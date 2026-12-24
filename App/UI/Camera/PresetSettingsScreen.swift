import CutmanCamera
import SwiftUI

/// «Impostazioni › Camera › Preset» (O8, O18c, O19).
struct PresetSettingsScreen: View {
    let host: CameraHost
    let controller: CameraController
    @State private var card: PageCard?

    private var book: PresetBook { controller.book }

    var body: some View {
        SettingsColumns {
            now
            Button("Nuovo preset dai valori di adesso") { card = .newPreset(host, controller) }
                .buttonStyle(.ghost)
                .accessibilityIdentifier("preset.new")
        } right: {
            if !book.presets.isEmpty {
                Card {
                    ForEach(book.presets) { preset in
                        if preset.id != book.presets.first?.id { Divider().overlay(Palette.border) }
                        row(preset)
                    }
                }
            }
            Text(
                "Un preset tiene risoluzione, FPS, stabilizzazione, antisfarfallio, ISO, tempo, fuoco, Kelvin e LUT. "
                    + "Nel menu ···: rinomina, duplica, elimina."
            )
            .font(.footnote)
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
        .navigationTitle("Preset")
        .accessibilityIdentifier("screen.presets")
        .undoBar(host)
        .pageCard($card, host: host)
    }

    private var now: some View {
        Card {
            Text("In uso adesso").font(.footnote).foregroundStyle(Palette.muted)
            Text(book.active.map { $0.name + (book.isModified ? ", modificato" : "") } ?? "Nessun preset")
                .font(.headline)
                .foregroundStyle(Palette.text)
                .accessibilityIdentifier("preset.now")
            if book.active == nil {
                Text(book.current.longSummary(lutName: controller.lutName))
                    .font(.subheadline)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !book.isModified {
                Text("Uguale al preset salvato.").font(.subheadline).foregroundStyle(Palette.muted)
            }
            ForEach(book.differences(lutName: controller.lutName)) { difference in
                Text(difference.text)
                    .font(.subheadline)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if book.active != nil {
                ButtonPair {
                    Button("Salva nel preset") { Task { await host.savePreset() } }
                        .buttonStyle(.primary)
                        .accessibilityIdentifier("preset.save")
                    Button("Torna al preset") { Task { await host.revertPreset() } }
                        .buttonStyle(.ghost)
                        .accessibilityIdentifier("preset.revert")
                }
                .disabled(!book.isModified)
            }
        }
    }

    private func row(_ preset: CameraPreset) -> some View {
        let isOn = preset.id == book.activeID
        let refusal = controller.refusal(for: preset.settings)
        let summary = preset.settings.summary(lutName: controller.lutName)
        return HStack(spacing: 4) {
            Button {
                Task { await host.use(preset) }
            } label: {
                HStack(spacing: 12) {
                    ChoiceMark(isOn: isOn)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preset.name).foregroundStyle(Palette.text)
                        Text(summary).font(.footnote).foregroundStyle(Palette.muted)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(refusal == nil ? 1 : 0.45)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(preset.name). \(summary)")
            .accessibilityHint(refusal?.text ?? "")
            .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("preset.\(preset.name)")
            MoreMenu(name: preset.name) {
                Button("Rinomina", systemImage: "pencil") {
                    card = .name(title: "Rinomina il preset", start: preset.name, detail: nil, action: "Salva") {
                        await host.rename(preset: preset, to: $0)
                    }
                }
                Button("Duplica", systemImage: "plus.square.on.square") { Task { await host.duplicate(preset: preset) } }
                Button("Elimina", systemImage: "trash", role: .destructive) {
                    card = .delete(
                        title: "Eliminare il preset «\(preset.name)»?",
                        text: "I valori in uso adesso non cambiano, e nemmeno i video già registrati."
                    ) { await host.delete(preset: preset) }
                }
            }
        }
    }
}

extension PageCard {
    /// O18a, from a page.
    @MainActor
    static func newPreset(_ host: CameraHost, _ controller: CameraController) -> PageCard {
        .name(
            title: "Nuovo preset", start: controller.book.proposedName,
            detail: controller.book.current.longSummary(lutName: controller.lutName), action: "Salva"
        ) { await host.createPreset(named: $0) }
    }
}
