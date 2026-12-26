import CutmanAppModel
import CutmanProtocol
import SwiftUI

/// Q17: the app, this phone and its regia.
struct PhonePage: View {
    @Bindable var model: AppModel
    let host: CameraHost

    private struct Shared: Identifiable {
        let url: URL
        var id: URL { url }
    }

    @State private var shared: Shared?
    @State private var isMaking = false

    var body: some View {
        RowsCard {
            InfoRow(title: String(localized: "Regia"), detail: regia, value: evening) { PlainIcon(.monitor) }
            RowLine()
            InfoRow(title: String(localized: "Rete"), value: String(localized: "Solo Wi-Fi")) { PlainIcon(.wifi) }
            RowLine()
            InfoRow(title: String(localized: "Copie temporanee"), value: ScreenFormat.bytes(model.stagingBytes)) { PlainIcon(.file) }
            RowLine()
            InfoRow(title: String(localized: "Versione"), detail: String(localized: "Protocollo \(String(ProtocolVersion.current))"), value: LiveComposition.appVersion) {
                PlainIcon(.info)
            }
            RowLine()
            Button(action: share) {
                InfoRow(
                    title: String(localized: "Registro errori"), detail: String(localized: "Fotocamera e supporto"),
                    value: isMaking ? String(localized: "Preparo…") : String(localized: "Condividi"), leadsOn: true
                ) {
                    PlainIcon(.file)
                }
            }
            .buttonStyle(.plain)
            .disabled(isMaking)
            .accessibilityIdentifier("settings.report")
        }
        .sheet(item: $shared) { ShareSheet(file: $0.url) }
        Text("Le copie temporanee si cancellano da sole quando la regia conferma.")
            .font(.footnote)
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
        if model.record != nil || model.isUnpairing { unpair }
    }

    private func share() {
        isMaking = true
        Task {
            shared = await host.makeReport().map(Shared.init)
            isMaking = false
        }
    }

    /// Name and address of the computer.
    private var regia: String? {
        model.record.map { [$0.regiaName, $0.hosts.first].compactMap { $0 }.joined(separator: " · ") }
    }

    private var evening: String {
        guard model.record != nil else { return String(localized: "Nessuna") }
        return [model.connection.label, model.connection.eventName].compactMap { $0 }.joined(separator: " · ")
    }

    private var unpair: some View {
        Button {
            model.isConfirmingUnpair = true
        } label: {
            HStack(spacing: 8) {
                if model.isUnpairing {
                    ProgressView().tint(Palette.danger)
                    Text("Scollego il telefono…")
                } else {
                    PlainIcon(.close).frame(width: 21, height: 21)
                    Text("Scollega questo telefono")
                }
            }
            .foregroundStyle(Palette.danger)
        }
        .buttonStyle(.ghost)
        .disabled(model.isUnpairing)
        // On the button: iOS 26 shows the dialog as a popover from it.
        .confirmationDialog(
            "Scollegare questo telefono?", isPresented: $model.isConfirmingUnpair, titleVisibility: .visible
        ) {
            Button("Scollega", role: .destructive) { Task { await model.unpair() } }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text(unpairMessage)
        }
        .accessibilityIdentifier("settings.unpair")
    }

    private var unpairMessage: String {
        let count = model.liveItemCount
        let forgets: String =
            String(localized: "Il telefono dimentica la regia e le sue chiavi, e lo dice alla regia, che libera la sua etichetta; per ricollegarlo serve un QR nuovo. I video in galleria restano.")
        guard count > 0 else { return forgets }
        let removed: String = String(localized: "\(count) video non ancora consegnati vengono tolti dalla lista.")
        return "\(removed) \(forgets)"
    }
}
