import CutmanCamera
import SwiftUI

/// On the two sides of the line, in the middle of the picture (Q20-Q22). On
/// the PRO panel the left says under it when it is a simulation: its room is
/// always there, the notices below do not move.
struct ComparisonLabels: View {
    let comparison: Comparison

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .trailing, spacing: 2) {
                label(comparison.left, Palette.text)
                if isAdjusting { simulation }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            label(comparison.right, Palette.yellow).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 8)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(comparison.left), \(comparison.right)")
        .accessibilityValue(comparison.isSimulated ? String(localized: "Simulazione") : "")
        .accessibilityIdentifier("camera.comparison")
    }

    private var isAdjusting: Bool {
        if case .adjusting = comparison.kind { true } else { false }
    }

    private var simulation: some View {
        Text("Simulazione")
            .condensed(.caption2)
            .foregroundStyle(Palette.text)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 1)
            .background(Palette.glass, in: Capsule())
            .opacity(comparison.isSimulated ? 1 : 0)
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
