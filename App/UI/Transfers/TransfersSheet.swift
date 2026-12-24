import CutmanAppModel
import SwiftUI

/// «Invii»: one row per video, with its state, and for a stopped one the
/// reason, what to do and the buttons.
struct TransfersSheet: View {
    let model: AppModel

    var body: some View {
        Group {
            let summary = model.summary
            StatusPill(text: summary.text, role: summary.role)
            if !model.usesRegia {
                note("La regia non è in uso: l'invio aspetta. Si riaccende in Connessioni.", Palette.border)
                    .accessibilityIdentifier("transfers.off")
            } else if model.isSendingPausedForHeat {
                note(
                    "Invio in pausa: il telefono è caldo. Riprende da solo quando si raffredda.", Palette.orange
                )
                .accessibilityIdentifier("transfers.heat")
            }
            if !model.automaticVideos.isEmpty { automaticCard }
            if model.items.isEmpty {
                Text("Nessun video in lista.")
                    .font(.subheadline)
                    .foregroundStyle(Palette.muted)
            }
            PickFromGallery(model: model)
            ForEach(model.rows) { row in
                TransferRowView(row: row, isBusy: model.busy.contains(row.id)) { action in
                    if action == .remove {
                        Task { await model.requestRemove(row.id) }
                    } else {
                        Task { await model.perform(action, on: row.id) }
                    }
                }
                // On the row: iOS 26 shows the dialog as a popover from it.
                .confirmationDialog(
                    model.pendingRemoval?.text ?? "", isPresented: removalAsked(for: row.id), titleVisibility: .visible
                ) {
                    // Read now: the dialog clears `pendingRemoval` as it closes.
                    let deletes = model.pendingRemoval?.deletesVideo ?? false
                    Button(deletes ? "Elimina il video" : "Togli", role: .destructive) {
                        Task { await model.confirmRemoval(row.id, deletesVideo: deletes) }
                    }
                    Button("Annulla", role: .cancel) {}
                } message: {
                    Text(
                        model.pendingRemoval?.deletesVideo ?? false
                            ? "Non si può tornare indietro. Per tenerlo, permetti all'app di salvare in galleria e riprova."
                            : "In regia l'invio a metà viene annullato. Il video resta in galleria.")
                }
            }
        }
    }
}

extension TransfersSheet {
    private func note(_ text: String, _ border: Color) -> some View {
        Card(border: border) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The videos «Invio automatico» queued, all taken out at once.
    private var automaticCard: some View {
        let count = model.automaticVideos.count
        return Card {
            Text(count == 1 ? "1 video messo in coda in automatico." : "\(count) video messi in coda in automatico.")
                .font(.subheadline)
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            Button("Togli dalla coda") { model.askToRemoveAutomatic() }
                .buttonStyle(.small)
                .disabled(!model.busy.isEmpty)
                .accessibilityIdentifier("transfers.removeAutomatic")
        }
        .confirmationDialog(
            model.pendingAutomaticRemoval?.text ?? "",
            isPresented: Binding(
                get: { model.pendingAutomaticRemoval != nil },
                set: { if !$0 { model.pendingAutomaticRemoval = nil } }),
            titleVisibility: .visible, presenting: model.pendingAutomaticRemoval
        ) { question in
            Button("Togli dalla coda", role: .destructive) { Task { await model.removeAutomatic(question) } }
            Button("Annulla", role: .cancel) {}
        } message: { _ in
            Text(
                "Restano nella galleria del telefono. I video della camera di CutManAI e quelli scelti a mano non si toccano."
            )
        }
    }

    /// The question of «Togli» is shown on its own row only.
    fileprivate func removalAsked(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { model.pendingRemoval?.id == id },
            set: { shown in
                if !shown, model.pendingRemoval?.id == id { model.pendingRemoval = nil }
            })
    }
}
