import SwiftUI

/// Rows in one card, with `RowLine` between them (Q16, Q17).
struct RowsCard<Rows: View>: View {
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(spacing: 0) { rows }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct RowLine: View {
    var body: some View { Palette.border.frame(height: 1) }
}

/// An icon, a title, a value; the arrow when it opens something.
struct InfoRow<Icon: View>: View {
    let title: String
    var detail: String?
    let value: String
    var leadsOn = false
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: 23, height: 23)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    names.fixedSize()
                    Spacer(minLength: 0)
                    valueText.multilineTextAlignment(.trailing)
                }
                VStack(alignment: .leading, spacing: 2) {
                    names
                    valueText
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if leadsOn { PlainIcon(.forward).frame(width: 18, height: 18) }
        }
        .foregroundStyle(Palette.text)
        .padding(.vertical, 6)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var names: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.subheadline.weight(.semibold))
            if let detail { Text(detail).font(.caption).foregroundStyle(Palette.muted) }
        }
        .multilineTextAlignment(.leading)
    }

    private var valueText: some View {
        Text(value).condensed(.callout, .medium).foregroundStyle(Palette.yellow).lineLimit(2)
    }
}

/// A button of a page, with its icon.
struct IconButton: View {
    let title: String
    let icon: PlainIcon.Name
    let action: () -> Void

    init(_ title: String, _ icon: PlainIcon.Name, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                PlainIcon(icon).frame(width: 21, height: 21)
                Text(title)
            }
        }
        .buttonStyle(.ghost)
    }
}
