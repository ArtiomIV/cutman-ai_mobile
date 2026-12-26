import CoreGraphics
import simd

/// Where the picture is inside the view (aspect fit), and which point of the
/// sensor is under a finger. The picture is what the file keeps of the frame.
public struct PreviewGeometry: Sendable, Equatable {
    /// The picture, in the view's points; empty when either size is.
    public let videoRect: CGRect
    /// The whole frame at the same scale: beyond `videoRect` when a part of it
    /// is cut away.
    public let frameRect: CGRect
    private let rotation: Int
    private let part: CGRect

    /// Nothing is cut away.
    public static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// - Parameters:
    ///   - frame: the sensor's frame, landscape as it comes (3840 x 2160).
    ///   - view: the view it is shown in.
    ///   - rotation: clockwise degrees that show it upright: 0, 90, 180, 270.
    ///   - part: what is seen of the frame (`VideoShape.part`), from its middle.
    public init(frame: CGSize, view: CGSize, rotation: Int, part: CGRect = PreviewGeometry.whole) {
        let turn = ((rotation % 360) + 360) % 360
        self.rotation = turn
        self.part = part
        let isTurned = turn % 180 == 90
        func turned(_ size: CGSize) -> CGSize { isTurned ? CGSize(width: size.height, height: size.width) : size }
        let shown = turned(CGSize(width: frame.width * part.width, height: frame.height * part.height))
        guard shown.width > 0, shown.height > 0, view.width > 0, view.height > 0 else {
            videoRect = .zero
            frameRect = .zero
            return
        }
        let scale = min(view.width / shown.width, view.height / shown.height)
        let size = CGSize(width: shown.width * scale, height: shown.height * scale)
        videoRect = CGRect(
            x: (view.width - size.width) / 2, y: (view.height - size.height) / 2, width: size.width,
            height: size.height)
        let whole = turned(frame)
        frameRect = videoRect.insetBy(
            dx: (size.width - whole.width * scale) / 2, dy: (size.height - whole.height * scale) / 2)
    }

    /// 0...1 on the sensor's landscape frame, as `CameraController.focus`
    /// wants it; `nil` outside the picture (the black bands, and what the file
    /// does not keep).
    public func sensorPoint(at point: CGPoint) -> SIMD2<Double>? {
        guard videoRect.width > 0, videoRect.height > 0 else { return nil }
        let x = Double((point.x - videoRect.minX) / videoRect.width)
        let y = Double((point.y - videoRect.minY) / videoRect.height)
        guard (0...1).contains(x), (0...1).contains(y) else { return nil }
        // The inverse of `MovieWriter.transform`.
        let seen =
            switch rotation {
            case 90: SIMD2(y, 1 - x)
            case 180: SIMD2(1 - x, 1 - y)
            case 270: SIMD2(1 - y, x)
            default: SIMD2(x, y)
            }
        return SIMD2(part.minX + seen.x * part.width, part.minY + seen.y * part.height)
    }
}
