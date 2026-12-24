import CutmanCamera
import SwiftUI

/// On the two sides of the line, in the middle of the picture (Q20-Q22).
struct ComparisonLabels: View {
    let comparison: Comparison

    var body: some View {
        HStack(spacing: 20) {
            label(comparison.left, Palette.text).frame(maxWidth: .infinity, alignment: .trailing)
            label(comparison.right, Palette.yellow).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 8)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(comparison.left), \(comparison.right)")
        .accessibilityIdentifier("camera.comparison")
    }

    private func label(_ text: String, _ color: Color) -> some View {
        Text(CameraWords.tight(text))
            .condensed(.callout)
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(Palette.glass, in: Capsule())
    }
}
