import CutmanCamera
import SwiftUI

/// «Proporzioni» (S2): each shape drawn, and what the chosen one does.
struct ShapeTiles: View {
    let host: CameraHost
    let selected: VideoShape

    var body: some View {
        HStack(spacing: 6) { ForEach(VideoShape.allCases, content: tile) }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        Text(note)
            .font(.footnote)
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("format.shape.note")
    }

    private func tile(_ shape: VideoShape) -> some View {
        let isOn = shape == selected
        let size = Self.size(shape)
        return Button {
            Task { await host.choose(shape: shape) }
        } label: {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: shape == .auto ? [4, 3] : []))
                    .frame(width: size.width, height: size.height)
                    .frame(height: 32)
                Text(shape.text).condensed(.callout).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(isOn ? Palette.yellow : Palette.text)
            .frame(maxWidth: .infinity, minHeight: 74)
            .background(Palette.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isOn ? Palette.yellow : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Proporzioni \(shape.text)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("shape.\(shape.rawValue)")
    }

    private static func size(_ shape: VideoShape) -> CGSize {
        switch shape {
        case .auto: CGSize(width: 24, height: 24)
        case .tall: CGSize(width: 18, height: 32)
        case .wide: CGSize(width: 32, height: 18)
        case .fourFive: CGSize(width: 24, height: 30)
        case .square: CGSize(width: 26, height: 26)
        }
    }

    private var note: String {
        switch selected {
        case .auto: String(localized: "Come tieni il telefono: 9:16 in piedi, 16:9 sdraiato.")
        case .tall: String(localized: "Lo schermo resta in verticale.")
        case .wide: String(localized: "Lo schermo si gira da solo: gira anche il telefono.")
        case .fourFive: String(localized: "Per il feed di Instagram. Il file esce già così.")
        case .square: String(localized: "Quadrato. Il file esce già così.")
        }
    }
}
