import CutmanCamera
import SwiftUI

/// «Ripristina», at the bottom of the sheet of the settings, upright and lying
/// down: two places to take all the values from.
struct RestoreCard: View {
    let host: CameraHost
    let controller: CameraController
    let close: () -> Void

    var body: some View {
        CardOver(isLandscape: false, bottomInset: host.place.insets.bottom, identifier: "restore.card") {
            VStack(alignment: .leading, spacing: 10) {
                CardTitle(text: String(localized: "Ripristina"))
                ForEach(RestoreChoice.all(controller)) { choice in
                    Button {
                        close()
                        Task { await host.restore(choice.id) }
                    } label: {
                        RestoreRow(choice: choice)
                    }
                    .buttonStyle(RestoreStyle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(choice.title). \(choice.values)")
                    .accessibilityValue(choice.reason ?? "")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("restore.\(choice.id)")
                    // Outside the element: VoiceOver says it too.
                    .disabled(choice.reason != nil)
                }
                Text("Preset e LUT salvati restano. Dopo puoi annullare.")
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Annulla", action: close).buttonStyle(.ghost).accessibilityIdentifier("card.cancel")
            }
        }
        .accessibilityAction(.escape, close)
    }
}

/// One of the two, with the values it puts back.
struct RestoreChoice: Identifiable {
    let id: PresetBook.Origin
    let title: String
    let values: String
    /// Why it cannot be made now; `nil` = it can.
    let reason: String?

    /// Without a preset in use, only the app's.
    @MainActor
    static func all(_ controller: CameraController) -> [RestoreChoice] {
        let book = controller.book
        func choice(_ origin: PresetBook.Origin, _ title: String) -> RestoreChoice? {
            book.settings(of: origin).map { settings in
                RestoreChoice(
                    id: origin, title: title, values: CameraWords.values(settings, lutName: controller.lutName),
                    reason: settings == book.current
                        ? String(localized: "Sono già i valori in uso.") : controller.refusal(for: settings)?.text)
            }
        }
        return [
            choice(.preset, String(localized: "Valori del preset «\(book.active?.name ?? "")»")),
            choice(.app, String(localized: "Valori di partenza dell'app")),
        ].compactMap { $0 }
    }
}

private struct RestoreRow: View {
    let choice: RestoreChoice

    /// The preset's, while it can be chosen.
    private var isFull: Bool { choice.id == .preset && choice.reason == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Group {
                Text(choice.title).font(.callout.weight(.semibold)).foregroundStyle(isFull ? Palette.background : Palette.text)
                Text(choice.values).font(.footnote).foregroundStyle(isFull ? Palette.background : Palette.muted)
            }
            .opacity(choice.reason == nil ? 1 : 0.45)
            if let reason = choice.reason { Text(reason).font(.footnote).foregroundStyle(Palette.yellow) }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .background(isFull ? Palette.yellow : Palette.card, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
    }
}

/// `.plain` would make also the reason too dark to read.
private struct RestoreStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}
