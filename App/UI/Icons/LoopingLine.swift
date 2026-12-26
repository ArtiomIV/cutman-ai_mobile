import SwiftUI
import UIKit

/// A line that moves without end while it is on the screen. Core Animation
/// draws it, outside the app: nothing runs here at every frame, so it may go on
/// while the camera records. Still, it is the plain line.
struct LoopingLine: View {
    enum Motion: Equatable {
        /// Rises through the line, fading at the ends.
        case rise
        /// Turns around the middle of the drawing.
        case turn
    }

    let line: IconLine
    let motion: Motion
    @Environment(\.iconsMove) private var iconsMove

    var body: some View {
        if iconsMove {
            // A tap goes through to the button around it.
            LoopingLayer(line: line, motion: motion).allowsHitTesting(false)
        } else {
            line
        }
    }
}

private struct LoopingLayer: UIViewRepresentable {
    let line: IconLine
    let motion: LoopingLine.Motion

    func makeUIView(context: Context) -> LoopingLineView {
        LoopingLineView(line: line, motion: motion)
    }

    func updateUIView(_ view: LoopingLineView, context: Context) {
        view.show(line, motion)
    }
}

final class LoopingLineView: UIView {
    nonisolated static let animationKey = "icon.loop"

    private var line: IconLine
    private var motion: LoopingLine.Motion
    private var drawnSize: CGSize?

    override class var layerClass: AnyClass { CAShapeLayer.self }
    private var shape: CAShapeLayer? { layer as? CAShapeLayer }

    init(line: IconLine, motion: LoopingLine.Motion) {
        self.line = line
        self.motion = motion
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        // iOS may drop the animations of an app in the background.
        NotificationCenter.default.addObserver(
            self, selector: #selector(startAgain), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("Made in code only")
    }

    func show(_ line: IconLine, _ motion: LoopingLine.Motion) {
        guard line != self.line || motion != self.motion else { return }
        self.line = line
        self.motion = motion
        drawnSize = nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard drawnSize != bounds.size else { return }
        drawnSize = bounds.size
        draw()
        startAgain()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // The layout starts it: once, with the size known.
        drawnSize = nil
        setNeedsLayout()
    }

    private func draw() {
        shape?.path = scaled(line.path)
        shape?.lineWidth = line.width * line.grid.scale(in: bounds)
        shape?.lineCap = .round
        shape?.lineJoin = .round
        shape?.fillColor = nil
        shape?.strokeColor = UIColor(line.ink ?? Palette.text).cgColor
    }

    @objc func startAgain() {
        layer.removeAnimation(forKey: Self.animationKey)
        guard window != nil, !bounds.isEmpty else { return }
        switch motion {
        case .rise:
            let step = 4 * line.grid.scale(in: bounds)
            layer.loop(
                1.4,
                [
                    .keyframes("transform.translation.y", [step, 0, 0, -step], at: [0, 0.35, 0.7, 1], eased: true),
                    .keyframes("opacity", [0, 1, 1, 0], at: [0, 0.35, 0.7, 1], eased: true),
                ])
        case .turn:
            layer.loop(1.1, [.keyframes("transform.rotation.z", [0, 2 * Double.pi], at: [0, 1])])
        }
    }

    private func scaled(_ path: Path) -> CGPath {
        path.applying(line.grid.transform(in: bounds)).cgPath
    }
}

extension CALayer {
    /// Without end, from `phase` seconds into it, or `delay` seconds from now.
    func loop(_ duration: Double, _ parts: [CAKeyframeAnimation], phase: Double = 0, delay: Double = 0) {
        let loop = CAAnimationGroup()
        // Small and slow: half the usual frames are enough.
        loop.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        loop.duration = duration
        loop.repeatCount = .infinity
        loop.isRemovedOnCompletion = false
        loop.timeOffset = phase
        if delay > 0 {
            loop.beginTime = convertTime(CACurrentMediaTime(), from: nil) + delay
            loop.fillMode = .backwards
        }
        // Without it a part lasts 0.25 s, whatever the group says.
        parts.forEach { $0.duration = duration }
        loop.animations = parts
        add(loop, forKey: LoopingLineView.animationKey)
    }
}

extension CAKeyframeAnimation {
    static func keyframes(_ key: String, _ values: [Any], at times: [Double], eased: Bool = false) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.keyTimes = times.map { NSNumber(value: $0) }
        if eased {
            animation.timingFunctions = times.dropFirst().map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
        }
        return animation
    }
}
