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

    static let kelvins = 2500.0...8000.0
    static let tints = -50.0...50.0

    var isFinite: Bool { kelvin.isFinite && tint.isFinite }

    /// See `TolerantDecoding.swift`.
    public init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        kelvin = try saved.decode(Double.self, forKey: .kelvin)
        tint = saved.tolerant(.tint, 0)
    }
}

/// Everything a preset holds. Not here on purpose: the lens and «File»
/// (ARCHITETTURA § 8.1).
public struct CameraSettings: Codable, Sendable, Equatable {
    public var resolution: VideoResolution = .uhd4K
    /// What the operator chose; what is used depends on the lens.
    public var wantedFPS = 30
    /// «Proporzioni»: a preset of before it is Auto.
    public var shape = VideoShape.auto
    public var stabilization: StabilizationMode = .standard
    public var antiflicker = Antiflicker.hz50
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
    /// «Qualità»: a preset of before it is Standard.
    public var saveFormat = SaveFormat.standard
    /// Kept also while `saveFormat` is another.
    public var custom = CustomFormat()

    public init() {}

    static let topStabilizedFPS = 60

    /// The values to give to the sensor: inside the limits of the format. The
    /// stored settings do not change.
    public func fitted(to format: FormatCapability, fps: Int) -> CameraSettings {
        finite.fittedNumbers(to: format, fps: fps)
    }

    /// Without what is not a number: it goes back to automatic. iOS closes the
    /// app for one of these, and JSON cannot hold them.
    var finite: CameraSettings {
        var clean = self
        if iso.value?.isFinite == false { clean.iso = .auto }
        if shutter.value?.isFinite == false { clean.shutter = .auto }
        if focus.value?.isFinite == false { clean.focus = .auto }
        if whiteBalance.value?.isFinite == false { clean.whiteBalance = .auto }
        if !lutIntensity.isFinite { clean.lutIntensity = 1 }
        return clean
    }

    private func fittedNumbers(to format: FormatCapability, fps: Int) -> CameraSettings {
        var fitted = self
        if case .fixed(let iso) = iso { fitted.iso = .fixed(iso.clamped(to: format.iso)) }
        if case .fixed(let shutter) = shutter {
            let longest = max(format.exposure.lowerBound, min(format.exposure.upperBound, 1 / Double(fps)))
            // By hand the antiflicker only warns (`AntiflickerState`).
            fitted.shutter = .fixed(shutter.clamped(to: format.exposure.lowerBound...longest))
        }
        if case .fixed(let focus) = focus { fitted.focus = .fixed(focus.clamped(to: 0...1)) }
        if case .fixed(let white) = whiteBalance {
            fitted.whiteBalance = .fixed(
                WhiteBalance(
                    kelvin: white.kelvin.clamped(to: WhiteBalance.kelvins), tint: white.tint.clamped(to: WhiteBalance.tints)))
        }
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

extension CameraSettings {
    /// See `TolerantDecoding.swift`. A new setting: its line goes here too.
    public init(from decoder: any Decoder) throws {
        self.init()
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        resolution = saved.tolerant(.resolution, resolution)
        wantedFPS = saved.tolerant(.wantedFPS, wantedFPS)
        shape = saved.tolerant(.shape, shape)
        stabilization = saved.tolerant(.stabilization, stabilization)
        antiflicker = saved.tolerant(.antiflicker, antiflicker)
        iso = saved.tolerant(.iso, iso)
        shutter = saved.tolerant(.shutter, shutter)
        focus = saved.tolerant(.focus, focus)
        whiteBalance = saved.tolerant(.whiteBalance, whiteBalance)
        lutID = saved.tolerant(.lutID, lutID)
        lutIntensity = saved.tolerant(.lutIntensity, lutIntensity)
        lutInVideo = saved.tolerant(.lutInVideo, lutInVideo)
        saveFormat = saved.tolerant(.saveFormat, saveFormat)
        custom = saved.tolerant(.custom, custom)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        // NaN is not equal to itself, and would come out of `max` untouched.
        guard self == self else { return range.lowerBound }
        return min(max(self, range.lowerBound), range.upperBound)
    }
}
