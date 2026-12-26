import AVFoundation
import CutmanCamera
import SwiftUI
import UIKit

/// The camera's picture: the very frames that go to the file. They come as
/// the sensor makes them, landscape: the layer turns them.
struct CameraPreview: UIViewRepresentable {
    let engine: any PictureSource
    /// Clockwise degrees.
    let rotation: Int

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.rotation = rotation
        engine.show(on: view.video.sampleBufferRenderer)
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        guard view.rotation != rotation else { return }
        view.rotation = rotation
        view.setNeedsLayout()
    }

    final class PreviewView: UIView {
        let video = AVSampleBufferDisplayLayer()
        var rotation = 90

        override init(frame: CGRect) {
            super.init(frame: frame)
            video.videoGravity = .resizeAspect
            layer.addSublayer(video)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            let turned = rotation % 180 == 90
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video.bounds = CGRect(
                x: 0, y: 0, width: turned ? bounds.height : bounds.width, height: turned ? bounds.width : bounds.height)
            video.position = CGPoint(x: bounds.midX, y: bounds.midY)
            video.setAffineTransform(CGAffineTransform(rotationAngle: .pi * Double(rotation) / 180))
            CATransaction.commit()
        }
    }
}

/// Who has frames for a layer: the camera (or a false one, in the fixtures).
protocol PictureSource: AnyObject {
    func show(on renderer: AVSampleBufferVideoRenderer?)
}

extension CaptureEngine: PictureSource {}

/// The fingers on the picture: tap, long press, pinch.
struct PreviewTouches: UIViewRepresentable {
    let tapped: @MainActor (CGPoint) -> Void
    let held: @MainActor (CGPoint) -> Void
    let pinchBegan: @MainActor () -> Void
    let pinched: @MainActor (Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isAccessibilityElement = false
        let target = context.coordinator
        view.addGestureRecognizer(UITapGestureRecognizer(target: target, action: #selector(Coordinator.tap)))
        view.addGestureRecognizer(UILongPressGestureRecognizer(target: target, action: #selector(Coordinator.hold)))
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: target, action: #selector(Coordinator.pinch)))
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.touches = self
    }

    @MainActor
    final class Coordinator: NSObject {
        var touches: PreviewTouches

        init(_ touches: PreviewTouches) {
            self.touches = touches
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            touches.tapped(gesture.location(in: gesture.view))
        }

        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            if gesture.state == .began { touches.held(gesture.location(in: gesture.view)) }
        }

        @objc func pinch(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .began { touches.pinchBegan() }
            if gesture.state == .changed { touches.pinched(gesture.scale) }
        }
    }
}

extension PreviewGeometry {
    /// The sensor's frame; only its shape matters.
    static let sensor = CGSize(width: 3840, height: 2160)

    /// Where a point of the sensor is in the picture: the way back of
    /// `sensorPoint(at:)`.
    static func viewPoint(
        of place: SIMD2<Double>, in size: CGSize, rotation: Int, part: CGRect = PreviewGeometry.whole
    ) -> CGPoint {
        let point = SIMD2((place.x - part.minX) / part.width, (place.y - part.minY) / part.height)
        let shown: (x: Double, y: Double) =
            switch rotation {
            case 90: (1 - point.y, point.x)
            case 180: (1 - point.x, 1 - point.y)
            case 270: (point.y, 1 - point.x)
            default: (point.x, point.y)
            }
        return CGPoint(x: shown.x * size.width, y: shown.y * size.height)
    }
}
