import Foundation

/// A control that iOS drives, or that stays where the operator put it.
public enum ManualValue<Value: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    case auto
    case fixed(Value)

    public var value: Value? {
        if case .fixed(let value) = self { return value }
        return nil
    }
}

public struct WhiteBalance: Codable, Sendable, Equatable {
    public var kelvin: Double
    public var tint: Double

    public init(kelvin: Double, tint: Double = 0) {
        self.kelvin = kelvin
        self.tint = tint
    }
}

/// Everything a preset holds. Not here on purpose: the lens and the gallery
/// copy (ARCHITETTURA § 8.1).
public struct CameraSettings: Codable, Sendable, Equatable {
    public var resolution: VideoResolution = .uhd4K
    /// What the operator chose; what is used depends on the lens.
    public var wantedFPS = 30
    public var stabilization: StabilizationMode = .standard
    public var antiflicker = true
    public var iso: ManualValue<Float> = .auto
    /// Seconds.
    public var shutter: ManualValue<Double> = .auto
    /// Lens position, 0 (near) to 1 (far).
    public var focus: ManualValue<Float> = .auto
    public var whiteBalance: ManualValue<WhiteBalance> = .auto
    /// `nil` = «Nessuno».
    public var lutID: String?
    /// 0...1.
    public var lutIntensity: Float = 1
    public var lutInVideo = true

    public init() {}

    static let topStabilizedFPS = 60

    /// The values to give to the sensor: inside the limits of the format. The
    /// stored settings do not change.
    public func fitted(to format: FormatCapability, fps: Int) -> CameraSettings {
        var fitted = self
        if case .fixed(let iso) = iso { fitted.iso = .fixed(iso.clamped(to: format.iso)) }
        if case .fixed(let shutter) = shutter {
            let longest = max(format.exposure.lowerBound, min(format.exposure.upperBound, 1 / Double(fps)))
            fitted.shutter = .fixed(shutter.clamped(to: format.exposure.lowerBound...longest))
        }
        if case .fixed(let focus) = focus { fitted.focus = .fixed(focus.clamped(to: 0...1)) }
        fitted.lutIntensity = lutIntensity.clamped(to: 0...1)
        if !format.stabilization.contains(stabilization) {
            fitted.stabilization = format.stabilization.contains(.standard) ? .standard : .off
        }
        // iOS offers it above 60 fps too, but loses frames (measured on an
        // iPhone 16 Pro Max, 4K and 1080p, LUT or not).
        if fps > Self.topStabilizedFPS { fitted.stabilization = .off }
        return fitted
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
