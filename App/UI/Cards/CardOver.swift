import SwiftUI

/// A card in front of the camera or of a page (O17, O18): at the bottom of a
/// phone held upright, in the middle of one lying down. It makes room for the
/// keyboard.
struct CardOver<Content: View>: View {
    let isLandscape: Bool
    /// Of the screen, under the buttons of a phone held upright.
    let bottomInset: Double
    var identifier = "card"  // not translated: an identifier
    @ViewBuilder let content: Content
    @State private var height = 0.0
    @State private var field: CGRect?

    var body: some View {
        GeometryReader { proxy in
            KeyboardReader { keyboard in
                let top = isLandscape ? max(0, (proxy.size.height - height) / 2) : max(0, proxy.size.height - height)
                ZStack(alignment: isLandscape ? .center : .bottom) {
                    Color.black.opacity(0.65).accessibilityHidden(true)
                    card(most: proxy.size.height)
                        .offset(y: -dodge(keyboard, top: top, in: proxy.size.height))
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .ignoresSafeArea()
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func card(most: Double) -> some View {
        ScrollView {
            content
                .environment(\.cardField, $field)
                .fixedSize(horizontal: false, vertical: true)
                .padding(20)
                .padding(.bottom, isLandscape ? 0 : bottomInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .coordinateSpace(name: "card")
                .onGeometryChange(for: Double.self) { $0.size.height } action: { height = min($0, most - 24) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: isLandscape ? 480 : .infinity, maxHeight: height == 0 ? nil : height)
        .background(Palette.sheet, in: shape)
        .overlay(shape.strokeBorder(Palette.border))
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(.isModal)
    }

    private var shape: UnevenRoundedRectangle {
        isLandscape
            ? UnevenRoundedRectangle(cornerRadii: .init(topLeading: 16, bottomLeading: 16, bottomTrailing: 16, topTrailing: 16))
            : UnevenRoundedRectangle(cornerRadii: .init(topLeading: 28, topTrailing: 28))
    }

    /// The whole card over the keyboard if it fits, at least the field if not.
    private func dodge(_ keyboard: Double, top: Double, in screen: Double) -> Double {
        KeyboardDodge.offset(
            top: top, height: height, field: field.map { $0.maxY }, keyboard: keyboard, screen: screen)
    }
}

struct CardTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.title3.weight(.semibold))
            .foregroundStyle(Palette.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// «Annulla» and what is about to be done.
struct CardButtons: View {
    var cancel = String(localized: "Annulla")
    let action: String
    var kind = CutmanButtonStyle.Kind.primary
    var isBusy = false
    let cancelled: () -> Void
    let done: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(cancel, action: cancelled)
                .buttonStyle(.ghost)
                .disabled(isBusy)
                .accessibilityIdentifier("card.cancel")
            Button(action: done) {
                if isBusy { ProgressView().tint(Palette.background) } else { Text(action) }
            }
            .buttonStyle(CutmanButtonStyle(kind: kind))
            .disabled(isBusy)
            .accessibilityLabel(isBusy ? String(localized: "Salvo") : action)
            .accessibilityIdentifier("card.done")
        }
    }
}
