import Foundation

/// The four LUTs in the app: computed by us, so there is no licence to track.
/// They cannot be deleted.
public enum BuiltInLUT: String, CaseIterable, Sendable {
    case contrast = "builtin.contrast"
    case warm = "builtin.warm"
    case cold = "builtin.cold"
    case blackAndWhite = "builtin.bw"

    /// As the operator reads it.
    public var name: String {
        switch self {
        case .contrast: String(localized: "Contrasto")
        case .warm: String(localized: "Caldo")
        case .cold: String(localized: "Freddo")
        case .blackAndWhite: String(localized: "Bianco e nero")
        }
    }

    /// Computed once.
    public var table: CubeLUT { Self.tables[self] ?? make() }

    private static let tables = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.make()) })

    private func make() -> CubeLUT {
        switch self {
        case .contrast:
            CubeLUT { color in
                let curved = Self.contrast(color, amount: 0.55)
                return Self.saturate(curved, by: 1.08)
            }
        case .warm:
            CubeLUT { color in
                Self.contrast(color, amount: 0.2) * SIMD3(1.06, 1.0, 0.88)
            }
        case .cold:
            CubeLUT { color in
                Self.contrast(color, amount: 0.2) * SIMD3(0.9, 1.0, 1.07)
            }
        case .blackAndWhite:
            CubeLUT { color in
                Self.contrast(SIMD3(repeating: Self.luma(color)), amount: 0.3)
            }
        }
    }

    /// Rec.709 weights.
    static func luma(_ color: SIMD3<Float>) -> Float {
        color.x * 0.2126 + color.y * 0.7152 + color.z * 0.0722
    }

    /// Towards an S curve that keeps black, white and mid grey.
    private static func contrast(_ color: SIMD3<Float>, amount: Float) -> SIMD3<Float> {
        let curve = color * color * (SIMD3(repeating: 3) - 2 * color)
        return color + (curve - color) * amount
    }

    private static func saturate(_ color: SIMD3<Float>, by factor: Float) -> SIMD3<Float> {
        let grey = SIMD3(repeating: luma(color))
        return grey + (color - grey) * factor
    }
}
