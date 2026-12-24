import SwiftUI
import UIKit

extension EnvironmentValues {
    /// Where the text field is in its card.
    @Entry var cardField: Binding<CGRect?> = .constant(nil)
}

/// The name of a LUT or of a preset.
struct NameTextField: View {
    @Binding var name: String
    let isRefused: Bool
    @FocusState private var isWriting: Bool

    var body: some View {
        TextField("Nome", text: $name)
            .focused($isWriting)
            .submitLabel(.done)
            .onSubmit { isWriting = false }
            .autocorrectionDisabled()
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(isRefused ? Palette.red : isWriting ? Palette.yellow : Palette.strongBorder))
            .accessibilityIdentifier("card.name")
    }
}

/// Why a name was refused, or nothing.
struct NameProblem: View {
    let text: String?

    var body: some View {
        Group {
            if let text {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("card.problem")
            }
        }
        .onChange(of: text) { _, new in
            if let new { UIAccessibility.post(notification: .announcement, argument: new) }
        }
    }
}

/// The two in a card: the reason over the name, so what is under it stays.
struct NameField: View {
    @Binding var name: String
    let problem: String?
    @Environment(\.cardField) private var place

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NameProblem(text: problem)
            NameTextField(name: $name, isRefused: problem != nil)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("card")) } action: { place.wrappedValue = $0 }
    }
}
