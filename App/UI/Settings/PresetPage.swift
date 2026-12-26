import CutmanCamera
import SwiftUI

/// Q15: the presets with what is in them. The one in use says when the values
/// of now are not its own.
struct PresetPage: View {
    let host: CameraHost
    let controller: CameraController
    @State private var card: PageCard?

    private var book: PresetBook { controller.book }

    var body: some View {
        Group {
            if book.presets.isEmpty {
                Text("Nessun preset. Salva i valori di adesso.").font(.subheadline).foregroundStyle(Palette.muted)
            }
            ForEach(book.presets) { row($0) }
            if book.active != nil, book.isModified {
                ButtonPair {
                    Button("Torna al preset") { Task { await host.restore(.preset) } }
                        .buttonStyle(.ghost)
                        .accessibilityIdentifier("preset.revert")
                    Button("Salva nel preset") { Task { await host.savePreset() } }
                        .buttonStyle(.primary)
                        .accessibilityIdentifier("preset.save")
                }
            }
            IconButton(String(localized: "Nuovo preset dai valori di adesso"), .plus) { card = newPreset }
                .accessibilityIdentifier("preset.new")
        }
        .pageCard($card, host: host)
    }

    private func row(_ preset: CameraPreset) -> some View {
        let isOn = preset.id == book.activeID
        let isModified = isOn && book.isModified
        let refusal = controller.refusal(for: preset.settings)
        let values = CameraWords.values(preset.settings, lutName: controller.lutName)
        return HStack(spacing: 0) {
            Button {
                Task { await host.use(preset) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        LUTDot(lutID: preset.settings.lutID)
                        Text(preset.name).condensed(.title3).foregroundStyle(Palette.text).lineLimit(1)
                        if isModified { Text("modificato").condensed(.footnote, .medium).foregroundStyle(Palette.yellow) }
                    }
                    Text(values).font(.footnote).foregroundStyle(Palette.muted)
                    if isModified {
                        ForEach(book.differences(lutName: controller.lutName)) { difference in
                            Text(difference.text).font(.footnote).foregroundStyle(Palette.text)
                        }
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.vertical, 12)
                .padding(.leading, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(refusal == nil ? 1 : 0.45)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(preset.name)\(isModified ? String(localized: ", modificato") : ""). \(values)")
            .accessibilityValue(isModified ? book.differences(lutName: controller.lutName).map(\.text).joined(separator: ". ") : "")
            .accessibilityHint(refusal?.text ?? "")
            .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("preset.\(preset.name)")
            menu(preset)
        }
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isOn ? Palette.yellow : .clear, lineWidth: 2))
    }

    private func menu(_ preset: CameraPreset) -> some View {
        MoreMenu(name: preset.name) {
            Button("Rinomina", systemImage: "pencil") {
                card = .name(title: String(localized: "Rinomina il preset"), start: preset.name, detail: nil, action: String(localized: "Salva")) {
                    await host.rename(preset: preset, to: $0)
                }
            }
            Button("Duplica", systemImage: "plus.square.on.square") { Task { await host.duplicate(preset: preset) } }
            Button("Elimina", systemImage: "trash", role: .destructive) {
                card = .delete(
                    title: String(localized: "Eliminare il preset «\(preset.name)»?"),
                    text: String(localized: "I valori in uso adesso non cambiano, e nemmeno i video già registrati.")
                ) { await host.delete(preset: preset) }
            }
        }
    }

    /// O18a, from a page.
    private var newPreset: PageCard {
        .name(
            title: String(localized: "Nuovo preset"), start: book.proposedName,
            detail: book.current.longSummary(lutName: controller.lutName), action: String(localized: "Salva")
        ) { await host.createPreset(named: $0) }
    }
}
