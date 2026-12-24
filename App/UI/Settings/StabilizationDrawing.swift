import CutmanCamera
import SwiftUI

/// Two boxers that shake as the picture would, and what is left of it inside
/// the frame.
struct StabilizationDrawing: View {
    let mode: StabilizationMode
    let isOn: Bool
    @Environment(\.iconsMove) private var iconsMove

    private struct Look {
        /// Points, there and back.
        var shake: Double
        var seconds: Double
        var cut: Double
    }

    private var look: Look {
        switch mode {
        case .off: Look(shake: 5, seconds: 0.5, cut: 0)
        case .standard: Look(shake: 2, seconds: 1, cut: 5)
        case .cinematic: Look(shake: 1, seconds: 2.4, cut: 10)
        case .cinematicExtended: Look(shake: 0, seconds: 1, cut: 15)
        }
    }

    var body: some View {
        let look = look
        ZStack {
            if iconsMove, look.shake > 0 {
                boxers.keyframeAnimator(initialValue: CGSize.zero, repeating: true) { drawing, shift in
                    drawing.offset(shift)
                } keyframes: { _ in
                    KeyframeTrack(\.self) {
                        LinearKeyframe(CGSize(width: look.shake, height: -0.7 * look.shake), duration: 0.2 * look.seconds)
                        LinearKeyframe(CGSize(width: -look.shake, height: look.shake), duration: 0.25 * look.seconds)
                        LinearKeyframe(CGSize(width: 0.6 * look.shake, height: 0.8 * look.shake), duration: 0.25 * look.seconds)
                        LinearKeyframe(.zero, duration: 0.3 * look.seconds)
                    }
                }
            } else {
                boxers
            }
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(isOn ? Palette.yellow : Palette.text, lineWidth: 2)
                .frame(width: 96 - look.cut * 2.4, height: 56 - look.cut * 1.4)
        }
        .frame(width: 96, height: 56)
        .background(Palette.background)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    private var boxers: some View {
        ZStack {
            Path { path in
                for y in [24.0, 40.0] {
                    path.move(to: CGPoint(x: -8, y: y))
                    path.addLine(to: CGPoint(x: 104, y: y))
                }
            }
            .stroke(Palette.dim, lineWidth: 2)
            boxer(skin: Color(hex: 0xB27C5C), clothes: Color(hex: 0xC03A31)).position(x: 40, y: 27.5)
            boxer(skin: Color(hex: 0x8C5A41), clothes: Color(hex: 0x3563BE)).position(x: 56, y: 27.5)
        }
    }

    private func boxer(skin: Color, clothes: Color) -> some View {
        VStack(spacing: 1) {
            Circle().fill(skin).frame(width: 10, height: 10)
            RoundedRectangle(cornerRadius: 4).fill(clothes).frame(width: 10, height: 16)
        }
    }
}
