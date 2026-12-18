import CutmanAppModel
import SwiftUI

/// «Trasferimenti» (N5, second and third phone): one row per video, with its
/// state, and for a stopped one the reason, what to do and the buttons.
struct TransfersScreen: View {
    let model: AppModel

    var body: some View {
        Screen(tab: .transfers) {
            let summary = model.summary
            StatusPill(text: summary.text, role: summary.role)
            if model.items.isEmpty {
                Text("Nessun video in lista. Sceglili nella scheda Video.")
                    .font(.subheadline)
                    .foregroundStyle(Palette.muted)
            }
            ForEach(model.rows) { row in
                TransferRowView(row: row, isBusy: model.busy.contains(row.id)) { action in
                    Task { await model.perform(action, on: row.id) }
                }
            }
        }
    }
}

struct TransferRowView: View {
    let row: TransferRow
    let isBusy: Bool
    let perform: (TransferAction) -> Void

    var body: some View {
        Card(border: row.highlighted ? row.role.color : Palette.border) {
            HStack(alignment: .top, spacing: 12) {
                Thumbnail(assetID: row.assetID)
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.name)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        if let size = row.sizeText {
                            Text(size)
                                .font(.footnote)
                                .foregroundStyle(Palette.muted)
                                .fixedSize()
                        }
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
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.accessibilityText)
            if let advice = row.advice {
                Text(advice)
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
            if !row.actions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(row.actions, id: \.self) { action in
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
}
