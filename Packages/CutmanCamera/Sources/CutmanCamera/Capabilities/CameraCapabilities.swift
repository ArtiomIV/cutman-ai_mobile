import Foundation

/// The two sizes the camera records.
public enum VideoResolution: String, Codable, Sendable, CaseIterable {
    case uhd4K
    case hd1080

    /// As the sensor delivers it (landscape). A 9:16 video is the same frame
    /// with a rotation written in the file.
    public var width: Int { self == .uhd4K ? 3840 : 1920 }
    public var height: Int { self == .uhd4K ? 2160 : 1080 }
}

public enum StabilizationMode: String, Codable, Sendable, CaseIterable {
    case off, standard, cinematic, cinematicExtended
}

/// One format of one lens, as iOS declares it.
public struct FormatCapability: Codable, Sendable, Equatable {
    public var resolution: VideoResolution
    public var frameRates: [ClosedRange<Double>]
    public var iso: ClosedRange<Float>
    /// Seconds.
    public var exposure: ClosedRange<Double>
    public var stabilization: [StabilizationMode]

    public init(
        resolution: VideoResolution, frameRates: [ClosedRange<Double>], iso: ClosedRange<Float>,
        exposure: ClosedRange<Double>, stabilization: [StabilizationMode]
    ) {
        self.resolution = resolution
        self.frameRates = frameRates
        self.iso = iso
        self.exposure = exposure
        self.stabilization = stabilization
    }

    public func supports(fps: Int) -> Bool {
        // iOS declares e.g. 29.97...30.00003: a hundredth is the same rate.
        frameRates.contains { $0.lowerBound - 0.01 <= Double(fps) && Double(fps) <= $0.upperBound + 0.01 }
    }
}

/// A choice on the lens row: a physical camera, or a zoom factor at which the
/// sensor still has every pixel (the 2x of the 48 MP sensors).
public struct LensCapability: Codable, Sendable, Equatable, Identifiable {
    /// Stable on this phone, e.g. `wide` or `wide@2`.
    public var id: String
    /// 0.5, 1, 2, 5: what the button says.
    public var zoom: Double
    public var formats: [FormatCapability]
    /// Those in Apple Log; empty = this iPhone has none.
    public var logFormats: [FormatCapability]
    /// Those in HDR (HLG, 10 bit).
    public var hdrFormats: [FormatCapability]

    public init(
        id: String, zoom: Double, formats: [FormatCapability], logFormats: [FormatCapability] = [],
        hdrFormats: [FormatCapability] = []
    ) {
        self.id = id
        self.logFormats = logFormats
        self.hdrFormats = hdrFormats
        self.zoom = zoom
        self.formats = formats
    }

    public func has(_ colour: VideoColour, fps: Int, at resolution: VideoResolution) -> Bool {
        let formats =
            switch colour {
            case .rec709: formats
            case .hdr: hdrFormats
            case .log: logFormats
            }
        return formats.contains { $0.resolution == resolution && $0.supports(fps: fps) }
    }

    public func supports(fps: Int, at resolution: VideoResolution) -> Bool {
        has(.rec709, fps: fps, at: resolution)
    }
}

/// Why the frame rate in use is not the wanted one.
public enum FrameRateLimit: String, Sendable, Equatable {
    case lens
    /// The lens could, but not with a LUT on every frame (measured, § 8.1).
    case lut
}

public struct ResolvedFrameRate: Sendable, Equatable {
    public var fps: Int
    /// `nil` when the wanted rate is in use.
    public var limit: FrameRateLimit?

    public init(fps: Int, limit: FrameRateLimit?) {
        self.fps = fps
        self.limit = limit
    }
}

/// What THIS phone can do, read from iOS; no table of iPhone models. First the
/// lens, then the frame rates it allows.
public struct CameraCapabilities: Codable, Sendable, Equatable {
    /// The rates the app offers, when the lens has them.
    public static let offeredFrameRates = [25, 30, 50, 60, 120]

    public var lenses: [LensCapability]
    public var codecs: Set<CodecFamily>

    public init(lenses: [LensCapability], codecs: Set<CodecFamily> = Set(CodecFamily.allCases)) {
        self.codecs = codecs
        self.lenses = lenses.sorted { $0.zoom < $1.zoom }
    }

    public func lens(_ id: String) -> LensCapability? {
        lenses.first { $0.id == id }
    }

    /// The rates to show for a lens and a resolution, lowest first.
    public func frameRates(lens id: String, resolution: VideoResolution, lutLimit: Int? = nil) -> [Int] {
        guard let lens = lens(id) else { return [] }
        return Self.offeredFrameRates.filter {
            lens.supports(fps: $0, at: resolution) && $0 <= (lutLimit ?? .max)
        }
    }

    /// The rate to use for a wanted one: the same, or the highest below it.
    /// The wanted rate itself is never changed here, so it comes back with a
    /// lens that has it.
    /// - Returns: `nil` when the lens does not record at that resolution.
    public func resolve(
        wanted: Int, lens id: String, resolution: VideoResolution, lutLimit: Int? = nil
    ) -> ResolvedFrameRate? {
        let byLens = frameRates(lens: id, resolution: resolution)
        guard let best = byLens.last(where: { $0 <= wanted }) ?? byLens.first else { return nil }
        let allowed = frameRates(lens: id, resolution: resolution, lutLimit: lutLimit)
        guard let fps = allowed.last(where: { $0 <= best }) ?? allowed.first else { return nil }
        if fps != best { return ResolvedFrameRate(fps: fps, limit: .lut) }
        return ResolvedFrameRate(fps: fps, limit: fps == wanted ? nil : .lens)
    }

    /// While recording the frame rate is fixed: only the lenses that have it.
    public func canSwitch(to id: String, whileRecordingAt fps: Int, resolution: VideoResolution) -> Bool {
        lens(id)?.supports(fps: fps, at: resolution) ?? false
    }

    /// The format to use: the first with that size and rate. The caller lists
    /// only 8-bit SDR formats, the preferred one first.
    public func format(lens id: String, resolution: VideoResolution, fps: Int) -> FormatCapability? {
        lens(id)?.formats.first { $0.resolution == resolution && $0.supports(fps: fps) }
    }
}
