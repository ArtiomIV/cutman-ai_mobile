import CutmanCamera
import SwiftUI

/// The live picture with what is drawn on it, and the touches on it.
struct CameraPicture: View {
    let host: CameraHost
    let controller: CameraController
    let size: CGSize
    /// What a card shows of it; `nil` = all, over the screen.
    let room: CGSize?
    /// Where the bar over the picture ends.
    let lineTop: Double
    @State private var pinchStart = 1.0

    var body: some View {
        ZStack {
            if let engine = host.driver as? CaptureEngine {
                CameraPreview(engine: engine, rotation: host.rotation)
            }
            #if DEBUG
                if let camera = host.driver as? FixtureCamera {
                    if let layer = camera.layer {
                        CameraPreview(engine: layer, rotation: host.rotation)
                    } else {
                        FixturePicture(camera: camera)
                    }
                }
            #endif
            if controller.state == .off {
                // The last picture of before is not live: on a card it is not
                // there, here it is dark under the words.
                Color.black.opacity(room == nil ? 0.7 : 1)
                CameraOpening()
            }
            PreviewTouches(
                tapped: { focus($0, locked: false) }, held: { focus($0, locked: true) },
                pinchBegan: { pinchStart = controller.zoom }, pinched: { host.zoom(to: pinchStart * $0) })
            if let mark = host.focusMark, room == nil, !host.isClean { focusSquare(mark) }
            if let comparison = controller.comparison { split(comparison) }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    /// The picture is already split by the camera, in the middle: the line,
    /// from under the top bar, and in a card its labels.
    private func split(_ comparison: Comparison) -> some View {
        ZStack(alignment: .top) {
            Rectangle().fill(Palette.text).frame(width: 2).padding(.top, room == nil ? lineTop : 0)
            if let room {
                ComparisonLabels(comparison: comparison)
                    .frame(width: room.width, height: room.height, alignment: .top)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func focus(_ point: CGPoint, locked: Bool) {
        let geometry = PreviewGeometry(frame: PreviewGeometry.sensor, view: size, rotation: host.rotation)
        guard controller.state != .off, let place = geometry.sensorPoint(at: point) else { return }
        Task { await host.focus(at: place, locked: locked) }
    }

    private func focusSquare(_ mark: CameraHost.FocusMark) -> some View {
        let side = 80.0
        let point = PreviewGeometry.viewPoint(of: mark.point, in: size, rotation: host.rotation)
        let x = min(max(point.x, side / 2), size.width - side / 2)
        let y = min(max(point.y, side / 2), size.height - side / 2)
        return ZStack {
            Group {
                if mark.isLightOnly {
                    Image(systemName: "sun.max").font(.system(size: 34, weight: .medium)).foregroundStyle(Palette.yellow)
                } else {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.yellow, lineWidth: 2)
                }
            }
            .frame(width: side, height: side)
            .position(x: x, y: y)
            .accessibilityHidden(true)
            if controller.isFocusLocked {
                Text(mark.isLightOnly
                        ? String(localized: "Esposizione bloccata")
                        : String(localized: "Fuoco ed esposizione bloccati"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.yellow)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
                    .fixedSize()
                    // Whole and never behind the buttons at the bottom.
                    .position(
                        x: min(max(x, 125), size.width - 125),
                        y: y < size.height * 0.6 ? y + side / 2 + 20 : y - side / 2 - 20)
                    .accessibilityIdentifier("camera.focusLocked")
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.large)
        .allowsHitTesting(false)
    }
}

extension CGSize {
    /// The same shape, as large as it takes to fill `room`.
    func filling(_ room: CGSize?) -> CGSize {
        guard let room, width > 0, height > 0 else { return self }
        let scale = max(room.width / width, room.height / height)
        return CGSize(width: width * scale, height: height * scale)
    }
}
