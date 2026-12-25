import CutmanCamera
import SwiftUI

/// The cards of the camera. The picture goes into `slot`, where a card has
/// room for it: there is one, live.
struct CameraCardView: View {
    let host: CameraHost
    let card: CameraHost.Card
    let layout: CameraLayout
    @Binding var slot: PicturePlace

    var body: some View {
        switch card {
        case .reading(let file):
            CardOver(isLandscape: layout.isLandscape, bottomInset: host.place.insets.bottom, identifier: "camera.card") {
                VStack(alignment: .leading, spacing: 14) {
                    CardTitle(text: String(localized: "Leggo il LUT"))
                    HStack(spacing: 12) {
                        ProgressView().tint(Palette.yellow)
                        Text("«\(file.name)»").font(.subheadline).foregroundStyle(Palette.muted).lineLimit(2)
                    }
                    Button("Annulla") { host.dismissCard() }.buttonStyle(.ghost)
                }
            }
        case .importing(let draft): ImportCard(host: host, draft: draft, layout: layout, slot: $slot)
        case .creating(let draft):
            if let controller = host.controller {
                CreateLUTView(host: host, controller: controller, draft: draft, layout: layout, slot: $slot)
            }
        case .newPreset:
            CardOver(isLandscape: layout.isLandscape, bottomInset: host.place.insets.bottom, identifier: "camera.card") {
                if let controller = host.controller {
                    NameCard(
                        title: String(localized: "Nuovo preset"), start: controller.book.proposedName,
                        detail: controller.book.current.longSummary(lutName: controller.lutName), action: String(localized: "Salva")
                    ) {
                        await host.createPreset(named: $0)
                    } close: {
                        host.dismissCard()
                    }
                }
            }
        case .refused(let reason):
            CardOver(isLandscape: layout.isLandscape, bottomInset: host.place.insets.bottom, identifier: "camera.card") {
                VStack(alignment: .leading, spacing: 14) {
                    CardTitle(text: String(localized: "Questo file non si può importare"))
                    Text(reason)
                        .font(.subheadline)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("card.reason")
                    CardButtons(cancel: String(localized: "Chiudi"), action: String(localized: "Scegli un altro file")) {
                        host.dismissCard()
                    } done: {
                        host.dismissCard()
                        host.pickLUT()
                    }
                }
            }
        }
    }
}

/// O17a.
private struct ImportCard: View {
    let host: CameraHost
    @Bindable var draft: LUTImport
    let layout: CameraLayout
    @Binding var slot: PicturePlace

    var body: some View {
        CardOver(isLandscape: layout.isLandscape, bottomInset: host.place.insets.bottom, identifier: "camera.card") {
            VStack(alignment: .leading, spacing: 14) {
                CardTitle(text: String(localized: "Importa LUT"))
                PictureSlot(place: $slot, state: host.controller?.state).frame(height: layout.isLandscape ? 116 : 150)
                VStack(alignment: .leading, spacing: 6) {
                    NameField(name: $draft.name, problem: draft.problem)
                    CardButtons(action: String(localized: "Importa e usa"), isBusy: draft.isSaving) {
                        host.dismissCard()
                    } done: {
                        Task { await host.saveImport() }
                    }
                }
            }
        }
    }
}
