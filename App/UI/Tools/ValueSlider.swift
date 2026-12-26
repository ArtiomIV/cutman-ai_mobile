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
    var track = SliderTrack.level
    /// Good places, 0 (left) to 1: a green sign over each.
    var marks: [Double] = []
    /// The value as it is read.
    let text: String
    var touched: () -> Void = {}
    let moved: (Double) -> Void
    var left: () -> Void = {}
    /// Under the finger: the camera answers a moment later.
    @State private var held: Double?

    var body: some View {
        TouchSlider(value: min(max(held ?? value, range.lowerBound), range.upperBound), range: range, track: track) {
            touched()
        } moved: { new in
            held = new
            moved(new)
        } left: {
            held = nil
            left()
        }
        .background { if track == .light { LightTrack() } }
        .frame(minHeight: 44)
        .overlay { if !marks.isEmpty { SliderMarks(places: marks) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(text)
        .accessibilityAdjustableAction { direction in
            let next = value + (direction == .increment ? step : -step)
            moved(min(max(next, range.lowerBound), range.upperBound))
        }
    }
}

/// Over the track, where the middle of the knob stops.
private struct SliderMarks: View {
    let places: [Double]

    var body: some View {
        GeometryReader { area in
            let room = area.size.width - SliderTrack.knob
            ForEach(places, id: \.self) { place in
                Capsule().fill(Palette.green)
                    .frame(width: 3, height: 8)
                    // Above the knob: it never hides one.
                    .position(x: SliderTrack.knob / 2 + room * place, y: area.size.height / 2 - 16)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The slider of UIKit: that of SwiftUI says «touched» once more when the
/// finger has just left it, and the picture would stay in two halves.
private struct TouchSlider: UIViewRepresentable {
    let value: Double
    let range: ClosedRange<Double>
    let track: SliderTrack
    let touched: () -> Void
    let moved: (Double) -> Void
    let left: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        track.dress(slider)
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
