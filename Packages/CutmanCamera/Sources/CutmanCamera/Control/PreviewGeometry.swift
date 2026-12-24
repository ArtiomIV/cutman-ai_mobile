import CoreGraphics
import simd

/// Where the picture is inside the view (aspect fit), and which point of the
/// sensor is under a finger.
public struct PreviewGeometry: Sendable, Equatable {
    /// The picture, in the view's points; empty when either size is.
    public let videoRect: CGRect
    private let rotation: Int

    /// - Parameters:
    ///   - frame: the sensor's frame, landscape as it comes (3840 x 2160).
    ///   - view: the view it is shown in.
    ///   - rotation: clockwise degrees that show it upright: 0, 90, 180, 270.
    public init(frame: CGSize, view: CGSize, rotation: Int) {
        let turn = ((rotation % 360) + 360) % 360
        self.rotation = turn
        let shown = turn % 180 == 90 ? CGSize(width: frame.height, height: frame.width) : frame
        guard shown.width > 0, shown.height > 0, view.width > 0, view.height > 0 else {
            videoRect = .zero
            return
        }
        let scale = min(view.width / shown.width, view.height / shown.height)
        let size = CGSize(width: shown.width * scale, height: shown.height * scale)
        videoRect = CGRect(
            x: (view.width - size.width) / 2, y: (view.height - size.height) / 2, width: size.width,
            height: size.height)
    }

    /// 0...1 on the sensor's landscape frame, as `CameraController.focus`
    /// wants it; `nil` outside the picture (the black bands).
    public func sensorPoint(at point: CGPoint) -> SIMD2<Double>? {
        guard videoRect.width > 0, videoRect.height > 0 else { return nil }
        let x = Double((point.x - videoRect.minX) / videoRect.width)
        let y = Double((point.y - videoRect.minY) / videoRect.height)
        guard (0...1).contains(x), (0...1).contains(y) else { return nil }
        // The inverse of `MovieWriter.transform`.
        switch rotation {
        case 90: return SIMD2(y, 1 - x)
        case 180: return SIMD2(1 - x, 1 - y)
        case 270: return SIMD2(1 - y, x)
        default: return SIMD2(x, y)
        }
    }
}
