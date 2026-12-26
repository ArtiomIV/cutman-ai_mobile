import CutmanAppModel
import SwiftUI

/// «Invii» (Q1inv, Q5inv): one row per video.
struct TransfersSheet: View {
    let model: AppModel

    /// What makes a row come, go or grow; not how far a video is.
    static func rows(_ model: AppModel) -> AnyHashable {
        [model.rows.map { [$0.id, $0.buttons, $0.advice] as [AnyHashable] }, model.usesRegia, model.isSendingPausedForHeat] as [AnyHashable]
    }

    var body: some View {
        if !model.usesRegia {
            note(String(localized: "La regia non è in uso: l'invio aspetta."), Palette.border)
                .accessibilityIdentifier("transfers.off")
        } else if model.isSendingPausedForHeat {
            note(String(localized: "Invio in pausa: il telefono è caldo. Riprende da solo quando si raffredda."), Palette.orange)
                .accessibilityIdentifier("transfers.heat")
        }
        if model.items.isEmpty {
            Text("Nessun video in lista.")
                .font(.subheadline)
                .foregroundStyle(Palette.muted)
        }
        ForEach(model.rows) { row in
            TransferRowView(row: row, isBusy: model.busy.contains(row.id)) { action in
                Task {
                    if action == .remove {
                        await model.requestRemove(row.id)
                    } else {
                        await model.perform(action, on: row.id)
                    }
                }
            }
            .modifier(RemovalQuestion(model: model, id: row.id))
        }
        if !model.automaticVideos.isEmpty { AutomaticVideosCard(model: model) }
    }

    private func note(_ text: String, _ border: Color) -> some View {
        Card(border: border) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The question of «Togli», on its own row: iOS 26 shows the dialog as a
/// popover from it.
private struct RemovalQuestion: ViewModifier {
    let model: AppModel
    let id: UUID

    func body(content: Content) -> some View {
        content.confirmationDialog(model.pendingRemoval?.text ?? "", isPresented: isAsked, titleVisibility: .visible) {
            // Read now: the dialog clears `pendingRemoval` as it closes.
            let deletes = model.pendingRemoval?.deletesVideo ?? false
            Button(deletes ? String(localized: "Elimina il video") : String(localized: "Togli"), role: .destructive) {
                Task { await model.confirmRemoval(id, deletesVideo: deletes) }
            }
            Button("Annulla", role: .cancel) {}
        } message: {
            Text(
                model.pendingRemoval?.deletesVideo ?? false
                    ? String(localized: "Non si può tornare indietro. Per tenerlo, permetti all'app di salvare in galleria e riprova.")
                    : String(localized: "In regia l'invio a metà viene annullato. Il video resta in galleria."))
        }
    }

    private var isAsked: Binding<Bool> {
        Binding(
            get: { model.pendingRemoval?.id == id },
            set: { shown in
                if !shown, model.pendingRemoval?.id == id { model.pendingRemoval = nil }
            })
    }
}

/// The videos «Invio automatico» queued, all taken out at once.
private struct AutomaticVideosCard: View {
    let model: AppModel

    var body: some View {
        let count = model.automaticVideos.count
        Card {
            Text("\(count) video messi in coda in automatico.")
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
}
