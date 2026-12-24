import SwiftUI

extension EnvironmentValues {
    @Entry var iconsAreStill = false

    /// Off with Reduce Motion and under `iconsStill()`: every state is then
    /// told by shape and colour alone.
    var iconsMove: Bool { !iconsAreStill && !accessibilityReduceMotion }
}

extension View {
    /// Stops the icons inside, for a dimmed screen or a picture of them.
    func iconsStill(_ still: Bool = true) -> some View {
        environment(\.iconsAreStill, still)
    }

    /// Goes to a new value of `state` with `animation`, or at once when the
    /// icons are still.
    func iconAnimation(_ animation: Animation, value state: some Equatable) -> some View {
        modifier(IconAnimation(animation: animation, state: state))
    }

    /// Moves by `x`, `y` in units of the 24×24 grid.
    func gridShift(x: CGFloat = 0, y: CGFloat = 0) -> some View {
        modifier(GridShift(x: x, y: y))
    }

    /// Out and back once, each time `trigger` changes.
    func iconNudge(on trigger: some Equatable, scale: CGFloat = 1, shift: CGSize = .zero) -> some View {
        modifier(IconNudge(trigger: trigger, scale: scale, shift: shift))
    }
}

private struct IconAnimation<State: Equatable>: ViewModifier {
    let animation: Animation
    let state: State
    @Environment(\.iconsMove) private var iconsMove

    func body(content: Content) -> some View {
        content.animation(iconsMove ? animation : nil, value: state)
    }
}

private struct GridShift: GeometryEffect {
    var x: CGFloat
    var y: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(x, y) }
        set { (x, y) = (newValue.first, newValue.second) }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let scale = IconGrid.icon.scale(in: CGRect(origin: .zero, size: size))
        return ProjectionTransform(CGAffineTransform(translationX: x * scale, y: y * scale))
    }
}

private struct IconNudge<Trigger: Equatable>: ViewModifier {
    let trigger: Trigger
    let scale: CGFloat
    let shift: CGSize
    @Environment(\.iconsMove) private var iconsMove

    func body(content: Content) -> some View {
        if iconsMove {
            KeyframeAnimator(initialValue: 0.0, trigger: trigger) { amount in
                content
                    .scaleEffect(1 + (scale - 1) * amount)
                    .gridShift(x: shift.width * amount, y: shift.height * amount)
            } keyframes: { _ in
                CubicKeyframe(1, duration: 0.18)
                CubicKeyframe(0, duration: 0.27)
            }
        } else {
            content
        }
    }
}
