import CutmanAppModel
import SwiftUI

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
