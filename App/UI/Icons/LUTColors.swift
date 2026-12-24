import CutmanCamera
import SwiftUI

/// The three colours that stand for a LUT in its icon.
struct LUTColors: Equatable {
    let first: Color
    let second: Color
    let third: Color

    /// No LUT: empty circles.
    static let none = LUTColors(first: .clear, second: .clear, third: .clear)

    /// Of the LUT in use, by its id in the settings. One made or imported by
    /// the operator has the same three colours, whichever it is.
    static func of(lutID: String?) -> LUTColors {
        guard let lutID else { return .none }
        return switch BuiltInLUT(rawValue: lutID) {
        case .contrast: LUTColors(first: Palette.red, second: Palette.green, third: Palette.blue)
        case .warm: LUTColors(first: Color(hex: 0xFFB057), second: Palette.red, third: IconInk.yellow)
        case .cold: LUTColors(first: Color(hex: 0xA9C8FF), second: Palette.blue, third: Color(hex: 0x4FB7B0))
        case .blackAndWhite: LUTColors(first: Palette.text, second: Color(hex: 0x8D897E), third: Color(hex: 0x55565F))
        case nil: LUTColors(first: IconInk.yellow, second: Color(hex: 0xC65BB0), third: Palette.blue)
        }
    }
}
