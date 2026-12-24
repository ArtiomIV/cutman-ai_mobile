import SwiftUI
import UIKit

/// Where everything goes, from the size of the screen and the window's
/// insets. Nothing depends on the state: the tab bar comes and goes, the
/// record button does not move (sketches O1, O6, O15).
struct CameraLayout: Equatable {
    static let recordSide = 72.0
    private static let tabBar = 49.0
    private static let column = 88.0

    let isLandscape: Bool
    /// Turned with the camera's island on the right: the controls go to the
    /// other side, where the thumb is.
    let isMirrored: Bool
    /// The picture, 16:9 or 9:16, whole.
    let video: CGRect
    /// The picture alone on the screen: whole, as large as it fits, and where
    /// it was when it cannot grow.
    let cleanVideo: CGRect
    /// The record button, with the queue and the settings around it.
    let controls: CGRect
    /// The strip with the back arrow; landscape only.
    let backStrip: CGRect
    let topBar: CGRect

    init(size: CGSize, insets: EdgeInsets, orientation: UIInterfaceOrientation) {
        isLandscape = size.width > size.height
        if isLandscape {
            isMirrored = orientation == .landscapeLeft
            let back = max(insets.leading, insets.trailing, 56)
            let width = max(0, min(size.height * 16 / 9, size.width - back - Self.column))
            let height = width * 9 / 16
            let top = (size.height - height) / 2
            let side = size.width - back - width
            video = CGRect(x: isMirrored ? side : back, y: top, width: width, height: height)
            controls = CGRect(x: isMirrored ? 0 : back + width, y: 0, width: side, height: size.height)
            backStrip = CGRect(x: isMirrored ? size.width - back : 0, y: 0, width: back, height: size.height)
            topBar = CGRect(x: video.minX, y: top, width: width, height: 44)
        } else {
            isMirrored = false
            let top = max(insets.top, 20)
            let bottom = size.height - insets.bottom - Self.tabBar
            let height = max(0, min(bottom - top, size.width * 16 / 9))
            let width = height * 9 / 16
            video = CGRect(x: (size.width - width) / 2, y: top, width: width, height: height)
            controls = CGRect(x: 0, y: video.maxY - 104, width: size.width, height: 104)
            backStrip = .zero
            topBar = CGRect(x: 0, y: top, width: size.width, height: 68)
        }
        let ratio = isLandscape ? 16.0 / 9 : 9.0 / 16
        let width = max(0, min(size.width, size.height * ratio))
        let height = width / ratio
        cleanVideo =
            width - video.width < 1
            ? video : CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    /// Of everything that lies over the picture.
    var overlay: CGRect {
        let bottom = isLandscape ? video.maxY : controls.minY
        return CGRect(x: topBar.minX, y: topBar.maxY, width: topBar.width, height: bottom - topBar.maxY)
    }
}

extension View {
    func place(_ rect: CGRect, alignment: Alignment = .center) -> some View {
        frame(width: max(0, rect.width), height: max(0, rect.height), alignment: alignment)
            .position(x: rect.midX, y: rect.midY)
    }
}
