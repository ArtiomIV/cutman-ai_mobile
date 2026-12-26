import SwiftUI

/// One of the choices of a page, with what it means. One that cannot be made
/// stays, off, and says why.
struct ChoiceCard<Leading: View>: View {
    let title: String
    let detail: String
    /// In yellow, under the rest.
    var warning: String?
    /// In yellow, on the right.
    var value: String?
    /// In a card already: darker than it.
    var isInside = false
    let isOn: Bool
    var isOff = false
    let choose: () -> Void
    @ViewBuilder let leading: Leading

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 14) {
                leading.opacity(isDim ? 0.45 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        Text(title).font(.callout.weight(.semibold)).foregroundStyle(Palette.text)
                        if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(Palette.muted) }
                    }
                    .opacity(isDim ? 0.45 : 1)
                    if let warning { Text(warning).font(.footnote).foregroundStyle(Palette.yellow) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if let value {
                    Text(value).condensed(.subheadline, .medium).monospacedDigit().foregroundStyle(Palette.yellow).fixedSize()
                }
            }
            .padding(10)
            .frame(minHeight: 56)
            .background(isInside ? Palette.background : Palette.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(isOn ? Palette.yellow : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(ChoiceStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, detail, value ?? ""].filter { !$0.isEmpty }.joined(separator: ". "))
        .accessibilityValue(warning ?? "")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        // Outside the element: VoiceOver says it too.
        .disabled(isOff)
    }

    private var isDim: Bool { isOff && !isOn }
}

/// `.plain` would make also the reason too dark to read.
private struct ChoiceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}
