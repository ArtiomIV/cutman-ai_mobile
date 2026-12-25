import Foundation

/// The six sliders of «Crea il tuo LUT», each -100...100. At 0 a slider does
/// nothing at all: the colours stay the same bits.
///
/// Every step is a curve that never goes back and keeps black and white where
/// they are: nothing clips, and a lighter grey never becomes a darker one. Only
/// temperature and tint give colour to a grey.
public struct LUTRecipe: Codable, Sendable, Equatable {
    public static let range = -100...100

    public var contrast = 0
    public var saturation = 0
    /// + is warmer.
    public var temperature = 0
    /// + is towards magenta, - towards green.
    public var tint = 0
    public var shadows = 0
    public var lights = 0

    public init() {}

    /// The sliders, in the order of the screen.
    public enum Slider: String, Sendable, CaseIterable, Identifiable {
        case contrast, saturation, temperature, tint, shadows, lights

        public var id: Self { self }

        public var name: String {
            switch self {
            case .contrast: String(localized: "Contrasto")
            case .saturation: String(localized: "Saturazione")
            case .temperature: String(localized: "Temperatura")
            case .tint: String(localized: "Tinta")
            case .shadows: String(localized: "Ombre")
            case .lights: String(localized: "Luci")
            }
        }
    }

    /// Outside the range = its end.
    public subscript(_ slider: Slider) -> Int {
        get { self[keyPath: Self.path(slider)] }
        set { self[keyPath: Self.path(slider)] = newValue.clamped(to: Self.range) }
    }

    private static func path(_ slider: Slider) -> WritableKeyPath<LUTRecipe, Int> {
        switch slider {
        case .contrast: \.contrast
        case .saturation: \.saturation
        case .temperature: \.temperature
        case .tint: \.tint
        case .shadows: \.shadows
        case .lights: \.lights
        }
    }

    /// Whether «Azzera» has something to do.
    public var isZero: Bool { self == LUTRecipe() }

    /// - Parameter base: the LUT to start from; `nil` = from the picture as it is.
    public func table(from base: CubeLUT? = nil) -> CubeLUT {
        if isZero, let base { return base }
        let color = curve
        guard let base else { return CubeLUT { color.apply($0) } }
        return CubeLUT { color.apply(base.color(for: $0)) }
    }

    private var curve: Curve {
        func unit(_ value: Int) -> Float { Float(value.clamped(to: Self.range)) / 100 }
        let warm = unit(temperature)
        let magenta = unit(tint)
        // Exponents, not gains: a gain over 1 would burn the lights.
        let powers = SIMD3(-0.35 * warm - 0.12 * magenta, 0.25 * magenta, 0.45 * warm - 0.12 * magenta)
        let saturation = unit(saturation)
        return Curve(
            contrast: unit(contrast) * 0.7, shadows: unit(shadows) * 0.9, lights: unit(lights) * 0.9,
            // To grey at -100, not to the edge of the colours at +100.
            saturation: saturation < 0 ? 1 + saturation : 1 + 0.8 * saturation,
            exponents: warm == 0 && magenta == 0
                ? nil : SIMD3(pow(2, powers.x), pow(2, powers.y), pow(2, powers.z)))
    }

    private struct Curve {
        var contrast: Float
        var shadows: Float
        var lights: Float
        var saturation: Float
        var exponents: SIMD3<Float>?

        func apply(_ input: SIMD3<Float>) -> SIMD3<Float> {
            var x = input
            let one = SIMD3<Float>.one
            if let exponents { x = SIMD3(pow(x.x, exponents.x), pow(x.y, exponents.y), pow(x.z, exponents.z)) }
            // Each of the three has a slope over 0 everywhere, for any slider:
            // 1 - 0.7, 1 - 0.9 and 1 - 0.9 at the least.
            if contrast != 0 { x += (x * x * (3 * one - 2 * x) - x) * contrast }
            if shadows != 0 { x += x * (one - x) * (one - x) * shadows }
            if lights != 0 { x += x * x * (one - x) * lights }
            guard saturation != 1 else { return x }
            let grey = BuiltInLUT.luma(x)
            let away = x - SIMD3(repeating: grey)
            guard saturation > 1 else { return SIMD3(repeating: grey) + away * saturation }
            // How far the first channel is from leaving 0...1. The nearer, the
            // less is added: it is never reached, and the hue stays (clipping
            // one channel would change it).
            var room = Float.infinity
            for i in 0..<3 {
                if away[i] > 1e-6 { room = min(room, max(1, (1 - grey) / away[i])) }
                if away[i] < -1e-6 { room = min(room, max(1, -grey / away[i])) }
            }
            return SIMD3(repeating: grey) + away * (1 + (saturation - 1) * (1 - 1 / room))
        }
    }
}

extension LUTRecipe {
    /// See `TolerantDecoding.swift`.
    public init(from decoder: any Decoder) throws {
        self.init()
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        self[.contrast] = saved.tolerant(.contrast, 0)
        self[.saturation] = saved.tolerant(.saturation, 0)
        self[.temperature] = saved.tolerant(.temperature, 0)
        self[.tint] = saved.tolerant(.tint, 0)
        self[.shadows] = saved.tolerant(.shadows, 0)
        self[.lights] = saved.tolerant(.lights, 0)
    }
}
