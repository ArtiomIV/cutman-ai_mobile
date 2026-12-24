import SwiftUI
import UIKit

/// A line that moves while it is on the screen: without end, or for a few
/// passes. Core Animation draws it, outside the app: nothing runs here at
/// every frame, so it may go on while the camera records. Still, it is the
/// plain line.
struct LoopingLine: View {
    enum Motion: Equatable {
        /// Runs `distance` across, centred on the line, fading at the ends.
        /// After the passes it is gone, with no animation left.
        case run(distance: CGFloat, passes: Int)
        /// Rises through the line, fading at the ends.
        case rise
        /// Swings to the other shape and back.
        case swing(to: Path)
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

final class LoopingLineView: UIView, CAAnimationDelegate {
    static let animationKey = "icon.loop"

    private var line: IconLine
    private var motion: LoopingLine.Motion
    private var drawnSize: CGSize?
    private var hasRun = false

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
        hasRun = false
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
        // Seen only through its animation.
        if case .run = motion { alpha = 0 } else { alpha = 1 }
    }

    @objc func startAgain() {
        layer.removeAnimation(forKey: Self.animationKey)
        // A run is about one moment: a new size or a return never repeats it.
        guard window != nil, !bounds.isEmpty, !hasRun else { return }
        let loop = CAAnimationGroup()
        // Small and slow: half the usual frames are enough.
        loop.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        switch motion {
        case .run(let distance, let passes):
            hasRun = true
            loop.repeatCount = Float(passes)
            loop.delegate = self
            let half = distance * line.grid.scale(in: bounds) / 2
            loop.duration = 1.8
            loop.animations = [
                keyframes("transform.translation.x", [-half, half], at: [0, 1]),
                keyframes("opacity", [0, 1, 1, 0], at: [0, 0.15, 0.85, 1]),
            ]
        case .rise:
            let step = 4 * line.grid.scale(in: bounds)
            loop.duration = 1.4
            loop.animations = [
                keyframes("transform.translation.y", [step, 0, 0, -step], at: [0, 0.35, 0.7, 1], eased: true),
                keyframes("opacity", [0, 1, 1, 0], at: [0, 0.35, 0.7, 1], eased: true),
            ]
        case .swing(let other):
            loop.duration = 0.5
            loop.animations = [
                keyframes("path", [scaled(line.path), scaled(other), scaled(line.path)], at: [0, 0.5, 1], eased: true)
            ]
        }
        if !hasRun {
            loop.repeatCount = .infinity
            loop.isRemovedOnCompletion = false
        }
        // Without it a part lasts 0.25 s, whatever the group says.
        loop.animations?.forEach { $0.duration = loop.duration }
        layer.add(loop, forKey: Self.animationKey)
    }

    /// Nothing to do, but it must be here: Core Animation takes an ended run
    /// off the layer only when it has this to call (seen on iOS 26.3).
    nonisolated func animationDidStop(_ animation: CAAnimation, finished: Bool) {}

    private func scaled(_ path: Path) -> CGPath {
        path.applying(line.grid.transform(in: bounds)).cgPath
    }

    private func keyframes(_ key: String, _ values: [Any], at times: [Double], eased: Bool = false) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.keyTimes = times.map { NSNumber(value: $0) }
        if eased {
            animation.timingFunctions = times.dropFirst().map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
        }
        return animation
    }
}
