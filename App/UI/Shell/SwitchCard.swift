import SwiftUI

/// A switch in a card of its own, with an icon (Q1reg, Q10).
struct SwitchCard<Icon: View>: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool
    @ViewBuilder let icon: Icon

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 12) {
                icon
                    .foregroundStyle(Palette.text)
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Palette.text)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(Palette.switchOn)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 60)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
    }
}
