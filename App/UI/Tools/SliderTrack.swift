import SwiftUI
import UIKit

/// How a slider looks: a yellow level, or the colours of the light (Q2).
enum SliderTrack {
    case level, light

    @MainActor
    func dress(_ slider: UISlider) {
        switch self {
        case .level:
            slider.setMinimumTrackImage(Self.bar(UIColor(Palette.yellow)), for: .normal)
            slider.setMaximumTrackImage(Self.bar(UIColor(Palette.strongBorder)), for: .normal)
            slider.setThumbImage(Self.knob(UIColor(Palette.yellow), ring: nil), for: .normal)
        case .light:
            slider.setMinimumTrackImage(Self.bar(.clear), for: .normal)
            slider.setMaximumTrackImage(Self.bar(.clear), for: .normal)
            slider.setThumbImage(Self.knob(UIColor(Palette.text), ring: UIColor(Palette.background)), for: .normal)
        }
    }

    static let height = 6.0
    static let knob = 24.0

    /// Where UIKit puts the middle of the knob, for a value from 0 to 1.
    @MainActor
    static func middle(of place: Double, in size: CGSize) -> Double {
        let bounds = CGRect(origin: .zero, size: size)
        return model.thumbRect(forBounds: bounds, trackRect: model.trackRect(forBounds: bounds), value: Float(place)).midX
    }

    @MainActor private static let model: UISlider = {
        let slider = UISlider()
        SliderTrack.level.dress(slider)
        return slider
    }()

    @MainActor
    private static func bar(_ color: UIColor) -> UIImage {
        let size = CGSize(width: height + 1, height: height)
        return UIGraphicsImageRenderer(size: size).image { _ in
            color.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: height / 2).fill()
        }.resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: height / 2, bottom: 0, right: height / 2))
    }

    @MainActor
    private static func knob(_ color: UIColor, ring: UIColor?) -> UIImage {
        let side = knob
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            let all = CGRect(x: 0, y: 0, width: side, height: side)
            color.setFill()
            UIBezierPath(ovalIn: all.insetBy(dx: ring == nil ? 2 : 0, dy: ring == nil ? 2 : 0)).fill()
            guard let ring else { return }
            ring.setFill()
            UIBezierPath(ovalIn: all.insetBy(dx: 2, dy: 2)).fill()
            color.setFill()
            UIBezierPath(ovalIn: all.insetBy(dx: 4, dy: 4)).fill()
        }
    }
}

/// From a warm lamp to a cold day, under the knob.
struct LightTrack: View {
    var body: some View {
        LinearGradient(
            colors: [Color(hex: 0xFF9A3D), Color(hex: 0xFFE3C2), .white, Color(hex: 0xA9C8FF)], startPoint: .leading,
            endPoint: .trailing
        )
        .frame(height: SliderTrack.height)
        .clipShape(Capsule())
    }
}
