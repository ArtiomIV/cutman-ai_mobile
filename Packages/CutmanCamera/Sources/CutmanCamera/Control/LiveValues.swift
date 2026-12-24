import Foundation
import Observation

/// What the sensor is doing now, whoever decides it: iOS or the operator.
public struct CameraReadout: Sendable, Equatable {
    public var iso: Float
    /// Seconds.
    public var shutter: Double
    /// 0 (near) to 1 (far).
    public var lensPosition: Float
    public var white: WhiteBalance

    public init(iso: Float, shutter: Double, lensPosition: Float, white: WhiteBalance) {
        self.iso = iso
        self.shutter = shutter
        self.lensPosition = lensPosition
        self.white = white
    }

    var isFinite: Bool { iso.isFinite && shutter.isFinite && lensPosition.isFinite && white.isFinite }
}

/// The four controls of the PRO panel.
public enum ManualControl: String, Sendable, CaseIterable {
    case iso, shutter, focus, whiteBalance
}

/// The values that change many times a second, apart from the controller: a
/// view that reads them does not redraw the rest of the screen.
@MainActor
@Observable
public final class LiveValues {
    /// `nil` when not asked (`CameraController.watchValues`) or not known.
    public internal(set) var readout: CameraReadout?
    /// One per channel: two only if the microphone gives stereo. Empty when
    /// the aid is off or there is no sound.
    public internal(set) var audio: [AudioLevel] = []

    /// The value to show for a control: «640», «1/100», «45 %», «5600 K».
    public func text(_ control: ManualControl) -> String {
        guard let readout else { return "–" }
        return readout.text(control)
    }
}

extension CameraReadout {
    public func text(_ control: ManualControl) -> String {
        switch control {
        case .iso: CameraSettings.text(iso: .fixed(iso))
        case .shutter: CameraSettings.text(shutter: shutter)
        case .focus: CameraSettings.text(lens: lensPosition)
        case .whiteBalance: CameraSettings.text(white: white)
        }
    }
}
