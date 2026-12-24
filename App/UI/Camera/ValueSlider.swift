import SwiftUI

/// A slider of the camera: its value in words, one step at a time for
/// VoiceOver, and who is told when the finger touches and leaves it.
struct ValueSlider: View {
    let name: String
    let value: Double
    var range: ClosedRange<Double> = 0...1
    /// Of VoiceOver; the finger is free.
    var step = 0.05
    /// The value as it is read.
    let text: String
    var touched: () -> Void = {}
    let moved: (Double) -> Void
    var left: () -> Void = {}
    /// Under the finger: the camera answers a moment later.
    @State private var held: Double?

    var body: some View {
        Slider(
            value: Binding(
                get: { min(max(held ?? value, range.lowerBound), range.upperBound) },
                set: { new in
                    held = new
                    moved(new)
                }),
            in: range
        ) { isTouched in
            if isTouched {
                touched()
            } else {
                held = nil
                left()
            }
        }
        .tint(Palette.yellow)
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(text)
        .accessibilityAdjustableAction { direction in
            let next = value + (direction == .increment ? step : -step)
            moved(min(max(next, range.lowerBound), range.upperBound))
        }
    }
}

/// ✕ of a panel.
struct CloseButton: View {
    let identifier: String
    let close: () -> Void

    var body: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(Palette.text)
                .frame(width: 44, height: 44)
                .background(Palette.background, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Chiudi")
        .accessibilityIdentifier(identifier)
    }
}

/// «Confronta», «Auto»: a round-ended button of a panel, full when it is on.
struct PanelPillStyle: ButtonStyle {
    var isOn = false
    /// It answers why it does nothing: it only looks off.
    var isDimmed = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.bold))
            .lineLimit(1)
            .foregroundStyle(isOn ? Palette.background : Palette.yellow)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(isOn ? Palette.yellow : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(isOn ? Palette.yellow : Palette.muted))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : isDimmed ? 0.45 : 1)
    }
}
