import SwiftUI

/// A sun. Its rays turn with the slider, an eighth of a turn at a time, so
/// they always stop upright. `position` from 0 to 1; `nil` is «Auto».
struct ISOIcon: View {
    let position: Double?

    var body: some View {
        IconStack {
            IconLine(path: .circle(12, 12, radius: 4))
            IconLine(path: Self.rays)
                .rotationEffect(.degrees(turn))
                .iconAnimation(.easeOut(duration: 0.3), value: turn)
        }
    }

    private var turn: Double { ((position ?? 0) * 8).rounded() * 45 }
    private static let rays = Path(
        svg: "M12 3.5v2M12 18.5v2M3.5 12h2M18.5 12h2M6 6l1.4 1.4M16.6 16.6L18 18M6 18l1.4-1.4M16.6 7.4L18 6")
}

/// The blades of a shutter: they turn as the time gets shorter. `position`
/// from 0 (longest) to 1 (shortest); `nil` is «Auto».
struct ShutterIcon: View {
    let position: Double?

    var body: some View {
        IconStack {
            IconLine(path: .circle(12, 12, radius: 8.6))
            IconLine(path: Self.blades)
                .rotationEffect(.degrees(35 * (position ?? 0)))
                .iconAnimation(.easeOut(duration: 0.25), value: position)
        }
    }

    private static let blades = Path(
        svg: "M12 3.4l3.6 7.2M20.2 9.4l-8 .8M18.6 17.6l-4.4-6.8M12 20.6l-3.6-7.2M3.8 14.6l8-.8M5.4 6.4l4.4 6.8")
}

/// The centre tightens when the picture is in focus.
struct FocusIcon: View {
    let isInFocus: Bool

    var body: some View {
        IconStack {
            IconLine(path: Self.corners)
            IconLine(path: .circle(12, 12, radius: 2.6))
                .scaleEffect(isInFocus ? 1 : 1.45)
                .iconAnimation(.easeOut(duration: 0.2), value: isInFocus)
        }
    }

    private static let corners = Path(
        svg: "M4 8.5V6a2 2 0 0 1 2-2h2.5M15.5 4H18a2 2 0 0 1 2 2v2.5M20 15.5V18a2 2 0 0 1-2 2h-2.5"
            // not translated: a drawing
            + "M8.5 20H6a2 2 0 0 1-2-2v-2.5")
}

/// A drop, half of it in the colour of the light: `Color.light(kelvin:)`.
struct KelvinIcon: View {
    let color: Color

    var body: some View {
        IconStack {
            IconLine(path: Path(svg: "M12 3.2c3.2 3.7 5.8 6.6 5.8 10.2a5.8 5.8 0 0 1-11.6 0c0-3.6 2.6-6.5 5.8-10.2z"))
            IconArea(path: Path(svg: "M12 3.2c3.2 3.7 5.8 6.6 5.8 10.2a5.8 5.8 0 0 1-5.8 5.8z"), ink: color)
        }
        .iconAnimation(.easeOut(duration: 0.25), value: color)
    }
}

extension Color {
    /// The colour of a light, for the drop and for the dots of the quick
    /// values; `nil` is «Auto», grey.
    static func light(kelvin: Double?) -> Color {
        guard let kelvin else { return Palette.muted }
        return switch kelvin {
        case ..<3600: Color(hex: 0xFF9A3D)
        case ..<4300: Color(hex: 0xFFC583)
        case ..<5000: Color(hex: 0xFFE3C2)
        case ..<6000: .white
        default: Color(hex: 0xA9C8FF)
        }
    }

    /// Written as in the drawings.
    init(hex: UInt32) {
        self.init(
            red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}
