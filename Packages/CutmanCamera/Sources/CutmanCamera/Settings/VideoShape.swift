import CoreGraphics
import Foundation

/// «Proporzioni»: the shape of the file, as it is watched.
public enum VideoShape: String, Codable, Sendable, CaseIterable, Identifiable {
    /// As the phone is held: 9:16 upright, 16:9 lying down.
    case auto
    case tall = "9:16"
    case wide = "16:9"
    /// Really cut: from the middle of the frame, all its short side.
    case fourFive = "4:5"
    case square = "1:1"

    public var id: Self { self }

    /// «4:5», «Auto».
    public var text: String { self == .auto ? CameraSettings.auto : rawValue }

    public var isCut: Bool { self == .fourFive || self == .square }

    /// Whether it wants the phone held one way: lying down or upright; `nil` =
    /// any.
    public var wantsLandscape: Bool? {
        switch self {
        case .wide: true
        case .tall: false
        case .auto, .fourFive, .square: nil
        }
    }

    /// Clockwise degrees that show the frame upright, for the file. The shape
    /// asked is always the one written: a 16:9 with the phone still upright is
    /// turned as the screen is.
    /// - Parameters:
    ///   - held: how the phone is held; `nil` = not known.
    ///   - screen: how the screen shows the frame.
    public func rotation(held: Int?, screen: Int) -> Int {
        guard let wantsLandscape else { return held ?? screen }
        for turn in [held, screen] {
            if let turn, Self.isUpright(turn) != wantsLandscape { return turn }
        }
        return wantsLandscape ? 0 : 90
    }

    static func isUpright(_ rotation: Int) -> Bool { rotation % 180 != 0 }

    /// What a file keeps of the sensor's frame; `nil` = all of it.
    /// - Parameter rotation: of the file. A 4:5 is one also with the phone
    ///   lying down: another part of the sensor.
    func crop(width: Int, height: Int, rotation: Int) -> FrameCrop? {
        let ratio: (width: Int, height: Int)
        switch self {
        case .auto, .tall, .wide: return nil
        case .square: ratio = (1, 1)
        case .fourFive: ratio = Self.isUpright(rotation) ? (5, 4) : (4, 5)
        }
        // Even, and from an even column: a sample of colour is two pixels wide.
        let kept = min(width, height * ratio.width / ratio.height) / 2 * 2
        return FrameCrop(x: (width - kept) / 4 * 2, width: kept, height: height)
    }

    /// The same, 0...1 of the frame: for the screen.
    public func part(rotation: Int) -> CGRect {
        let (width, height) = (VideoResolution.uhd4K.width, VideoResolution.uhd4K.height)
        guard let crop = crop(width: width, height: height, rotation: rotation) else {
            return PreviewGeometry.whole
        }
        return CGRect(x: Double(crop.x) / Double(width), y: 0, width: Double(crop.width) / Double(width), height: 1)
    }
}

/// Columns of the sensor's frame, in pixels; all its rows.
struct FrameCrop: Sendable, Equatable {
    var x: Int
    var width: Int
    var height: Int
}
