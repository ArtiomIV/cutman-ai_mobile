import SwiftUI
import UIKit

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
        TouchSlider(value: min(max(held ?? value, range.lowerBound), range.upperBound), range: range) {
            touched()
        } moved: { new in
            held = new
            moved(new)
        } left: {
            held = nil
            left()
        }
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

/// The slider of UIKit: that of SwiftUI says «touched» once more when the
/// finger has just left it, and the picture would stay in two halves.
private struct TouchSlider: UIViewRepresentable {
    let value: Double
    let range: ClosedRange<Double>
    let touched: () -> Void
    let moved: (Double) -> Void
    let left: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        slider.minimumTrackTintColor = UIColor(Palette.yellow)
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let target = context.coordinator
        slider.addTarget(target, action: #selector(Coordinator.began), for: .touchDown)
        slider.addTarget(target, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        slider.addTarget(target, action: #selector(Coordinator.ended), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.slider = self
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.isEnabled = context.environment.isEnabled
        // Under the finger it is where the finger is.
        if !slider.isTracking { slider.value = Float(value) }
    }

    /// Gone under the finger (the phone turned, another control): UIKit tells
    /// nobody that it left.
    static func dismantleUIView(_ slider: UISlider, coordinator: Coordinator) {
        coordinator.taken()
    }

    @MainActor
    final class Coordinator: NSObject {
        var slider: TouchSlider
        private var isTouched = false

        init(_ slider: TouchSlider) { self.slider = slider }

        @objc func began() {
            isTouched = true
            slider.touched()
        }

        @objc func changed(_ sender: UISlider) {
            // The last one may come after the finger left: no more «held».
            guard isTouched else { return }
            slider.moved(Double(sender.value))
        }

        @objc func ended() {
            isTouched = false
            slider.left()
        }

        func taken() {
            guard isTouched else { return }
            isTouched = false
            // SwiftUI is drawing: nothing it watches may change now.
            let left = slider.left
            Task { left() }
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
