import CutmanAppModel
import SwiftUI

/// A video of «Invii» (Q1inv): its frame in the ring of its progress, how far it
/// is, and for a stopped one the reason, what to do and the buttons.
struct TransferRowView: View {
    let row: TransferRow
    let isBusy: Bool
    let perform: (TransferAction) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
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
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, row.quietRemove ? 0 : 14)
        .padding(.vertical, 10)
        .frame(minHeight: 60)
        .background(Palette.card, in: shape)
        .overlay(shape.strokeBorder(row.highlighted ? row.role.color : .clear, lineWidth: 1.5))
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 14) }

    /// One element for VoiceOver.
    private var summary: some View {
        HStack(spacing: 12) {
            ProgressRing(row: row)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.body.weight(.semibold))
                    .fontWidth(.condensed)
                    .foregroundStyle(Palette.text)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .truncationMode(.middle)
                Text(row.line)
                    .font(.caption)
                    .foregroundStyle(row.highlighted ? row.role.color : Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let percent = row.percent {
                Text(percent)
                    .font(.title3.weight(.semibold))
                    .fontWidth(.condensed)
                    .monospacedDigit()
                    .foregroundStyle(row.role.color)
                    .fixedSize()
            } else if row.role == .delivered {
                PlainIcon(.check)
                    .foregroundStyle(row.role.color)
                    .frame(width: 24, height: 24)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityText)
    }

    /// «Togli» on an ordinary row (N5: no buttons under it).
    private var removeButton: some View {
        Button {
            perform(.remove)
        } label: {
            PlainIcon(.close)
                .foregroundStyle(Palette.dim)
                .frame(width: 16, height: 16)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .padding(.vertical, -4)
        .accessibilityLabel("Togli \(row.name)")
    }
}

/// How much of it the regia has, around the video's first frame.
private struct ProgressRing: View {
    let row: TransferRow
    @Environment(\.accessibilityReduceMotion) private var isStill

    var body: some View {
        ZStack {
            Thumbnail(assetID: row.assetID)
                .clipShape(Circle())
                .padding(5)
            Circle().stroke(Palette.track, lineWidth: 3.5)
            Circle()
                .trim(from: 0, to: row.ring)
                .stroke(row.role.color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(isStill ? nil : .easeOut(duration: 0.4), value: row.ring)
        }
        .padding(1.75)
        .frame(width: 40, height: 40)
        .dynamicTypeSize(.large)
    }
}
