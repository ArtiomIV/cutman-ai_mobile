import SwiftUI

/// What a tool opens, over the picture: readable on white too.
struct ToolPanel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(Palette.glass, in: RoundedRectangle(cornerRadius: 20))
    }
}

/// A warning of a panel, over its controls: they do not move when it comes.
struct PanelWarning: View {
    let text: String
    let identifier: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Palette.yellow)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(identifier)
    }
}

/// A round-ended choice of a panel: full when it is on.
struct PanelPillStyle: ButtonStyle {
    var isOn = false
    /// It answers why it does nothing: it only looks off.
    var isDimmed = false
    var padding = 14.0
    /// On a card it needs a lighter ground than over the picture.
    var fill = Palette.card

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .condensed(.callout)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(isOn ? Palette.background : Palette.text)
            .padding(.horizontal, padding)
            .frame(minHeight: 44)
            .background(isOn ? Palette.yellow : fill, in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : isDimmed ? 0.45 : 1)
    }
}

/// Tiles side by side, no wider than they are: «+» comes right after the last.
struct TileRow<Content: View>: View {
    let corner: Double
    @ViewBuilder let content: Content
    @State private var width = 0.0

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content }
                .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
        }
        .frame(maxWidth: width == 0 ? nil : width)
        .clipShape(RoundedRectangle(cornerRadius: corner))
    }
}

/// «+» of a list.
struct PlusTile: View {
    var body: some View {
        PlainIcon(.plus)
            .frame(width: 20, height: 20)
            .foregroundStyle(Palette.text)
            .frame(minWidth: 44, maxHeight: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.text.opacity(0.4), lineWidth: 1.5))
            .contentShape(Rectangle())
    }
}

extension View {
    /// The letters of the camera: narrow and strong.
    func condensed(_ style: Font.TextStyle, _ weight: Font.Weight = .semibold) -> some View {
        font(.system(style, weight: weight)).fontWidth(.condensed)
    }
}
