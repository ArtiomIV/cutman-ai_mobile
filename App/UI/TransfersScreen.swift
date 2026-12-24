import CutmanAppModel
import SwiftUI

/// «Trasferimenti» (N5, second and third phone): one row per video, with its
/// state, and for a stopped one the reason, what to do and the buttons.
struct TransfersScreen: View {
    let model: AppModel
    /// Shown as a sheet over the camera: how to leave it.
    var close: (() -> Void)?

    var body: some View {
        Screen(tab: .transfers, close: close) {
            let summary = model.summary
            StatusPill(text: summary.text, role: summary.role)
            if !model.usesRegia {
                note("La regia non è in uso: l'invio aspetta. Si riaccende in Connessione.", Palette.border)
                    .accessibilityIdentifier("transfers.off")
            } else if model.isSendingPausedForHeat {
                note(
                    "Invio in pausa: il telefono è caldo. Riprende da solo quando si raffredda.", Palette.orange
                )
                .accessibilityIdentifier("transfers.heat")
            }
            if !model.automaticVideos.isEmpty { automaticCard }
            if model.items.isEmpty {
                Text("Nessun video in lista. Sceglili nella scheda Video.")
                    .font(.subheadline)
                    .foregroundStyle(Palette.muted)
            }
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

extension TransfersScreen {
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

struct TransferRowView: View {
    let row: TransferRow
    let isBusy: Bool
    let perform: (TransferAction) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Card(border: row.highlighted ? row.role.color : Palette.border) {
            HStack(alignment: .top, spacing: 4) {
                summary
                if row.quietRemove { removeButton }
            }
            if let advice = row.advice {
                Text(advice)
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
            if !row.buttons.isEmpty {
                HStack(spacing: 8) {
                    ForEach(row.buttons, id: \.self) { action in
                        Button(action.title) { perform(action) }
                            .buttonStyle(.small)
                            .accessibilityLabel("\(action.title) \(row.name)")
                    }
                }
                .disabled(isBusy)
                .padding(.top, 2)
            }
        }
    }

    /// Thumbnail, name, size, state: one element for VoiceOver.
    private var summary: some View {
        HStack(alignment: .top, spacing: 12) {
            if !typeSize.isAccessibilitySize {
                Thumbnail(assetID: row.assetID)
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(row.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                    .truncationMode(.middle)
                if let size = row.sizeText {
                    Text(size)
                        .font(.footnote)
                        .foregroundStyle(Palette.muted)
                }
                Text(row.statusText)
                    .font(.subheadline)
                    .foregroundStyle(row.role.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let progress = row.progress {
                    ProgressView(value: progress)
                        .tint(row.progressRole.color)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityText)
    }

    /// «Togli» on an ordinary row (N5: no buttons under it).
    private var removeButton: some View {
        Button {
            perform(.remove)
        } label: {
            Image(systemName: "xmark")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.muted)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(isBusy)
        .padding(.top, -12)
        .padding(.trailing, -12)
        .accessibilityLabel("Togli \(row.name)")
    }
}
