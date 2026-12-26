import SwiftUI
import UIKit

/// Where everything goes, from the size of the screen and the window's
/// insets. Nothing depends on the state: the record button never moves
/// (sketches Q1, Q5).
struct CameraLayout: Equatable {
    static let recordSide = 76.0
    /// The room of the buttons, under the picture or at its side.
    static let band = 94.0
    private static let bar = 44.0
    static let toolsHeight = 58.0
    /// Of the screen, upright: 636 of the 844 points of the sketch S1.
    private static let sheetShare = 636.0 / 844

    let size: CGSize
    let isLandscape: Bool
    /// Turned with the camera's island on the right: the controls go to the
    /// other side, where the thumb is.
    let isMirrored: Bool
    /// The picture, 16:9 or 9:16, whole.
    let video: CGRect
    /// The picture alone on the screen: whole, as large as it fits, and where
    /// it was when it cannot grow.
    let cleanVideo: CGRect
    /// The record button with the ways to the sheets around it.
    let controls: CGRect
    let topBar: CGRect

    init(size: CGSize, insets: EdgeInsets, orientation: UIInterfaceOrientation) {
        self.size = size
        isLandscape = size.width > size.height
        if isLandscape {
            isMirrored = orientation == .landscapeLeft
            let island = max(insets.leading, insets.trailing)
            let width = max(0, min(size.height * 16 / 9, size.width - island - Self.band))
            let height = width * 9 / 16
            let top = (size.height - height) / 2
            let side = size.width - island - width
            video = CGRect(x: isMirrored ? side : island, y: top, width: width, height: height)
            controls = CGRect(x: isMirrored ? 0 : island + width, y: 0, width: side, height: size.height)
            topBar = CGRect(x: video.minX, y: top, width: width, height: Self.bar)
        } else {
            isMirrored = false
            let top = max(insets.top, 20)
            let width = max(0, min(size.width, (size.height - top) * 9 / 16))
            video = CGRect(x: (size.width - width) / 2, y: top, width: width, height: width * 16 / 9)
            // A small phone has no room under the picture: over it.
            let band = max(Self.band, size.height - video.maxY)
            controls = CGRect(x: 0, y: size.height - band, width: size.width, height: band)
            topBar = CGRect(x: 0, y: top, width: size.width, height: Self.bar)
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
        let bottom = isLandscape ? video.maxY : min(video.maxY, controls.minY)
        return CGRect(x: topBar.minX, y: topBar.maxY, width: topBar.width, height: bottom - topBar.maxY)
    }

    /// Of the tools of a phone lying down: a small one needs the room for what
    /// they open.
    var toolsWidth: Double { overlay.width < 620 ? 228 : 264 }

    /// What the take saves and where fits in the top bar, beside the rest;
    /// otherwise in a row of its own under it.
    var hasSignsInBar: Bool { isLandscape && topBar.width > 680 }

    /// The buttons lie over the picture.
    var isBandOverPicture: Bool { controls.intersection(video).height > 8 && !isLandscape }

    /// What the buttons leave free, with the island: a page in place of the
    /// picture.
    var page: CGRect {
        isLandscape
            ? CGRect(x: video.minX, y: 0, width: video.width, height: size.height)
            : CGRect(x: 0, y: topBar.minY, width: size.width, height: controls.minY - topBar.minY)
    }

    /// A sheet: at the bottom of a phone held upright, on the side of the thumb
    /// of one lying down. Its size depends on the screen alone, never on what it
    /// shows, and upright it never covers the time of the recording.
    func sheet(wide: Bool = false) -> CGRect {
        guard isLandscape else {
            let height = max(0, min((size.height * Self.sheetShare).rounded(), size.height - topBar.maxY - 8))
            return CGRect(x: 0, y: size.height - height, width: size.width, height: height)
        }
        let width = min(wide ? 640 : 400, size.width - 24)
        return CGRect(x: isMirrored ? 0 : size.width - width, y: 0, width: width, height: size.height)
    }
}

extension View {
    func place(_ rect: CGRect, alignment: Alignment = .center) -> some View {
        frame(width: max(0, rect.width), height: max(0, rect.height), alignment: alignment)
            .position(x: rect.midX, y: rect.midY)
    }
}
