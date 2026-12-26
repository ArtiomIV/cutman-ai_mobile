import CoreGraphics
import Foundation

/// The picture on which every LUT is shown: two gloves that meet over the
/// ring. Ours, drawn here. It holds what a LUT changes most: skin light and
/// dark, red, blue, white, the lamps and the dark of the hall.
enum LUTDrawing {
    /// Of the drawing, in its own units.
    private static let sheet = CGSize(width: 120, height: 80)
    /// Pixels: sharp on a tile 128 points wide at 3x.
    static let width = 384
    static let height = 256

    /// R, G, B and a byte that means nothing, by rows from the top.
    static func pixels() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let space,
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: space, bitmapInfo: layout)
            else { return }
            // From the top, as it was drawn.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: CGFloat(width) / sheet.width, y: -CGFloat(height) / sheet.height)
            paint(Brush(context: context))
        }
        return bytes
    }

    /// The drawing through a LUT; `nil` = as it is.
    static func image(_ pixels: [UInt8], through table: CubeLUT?) -> CGImage? {
        var bytes = pixels
        if let table {
            // Most pixels are like the one before.
            var last: (from: SIMD3<UInt8>, to: SIMD3<UInt8>)?
            for at in stride(from: 0, to: bytes.count, by: 4) {
                let from = SIMD3(bytes[at], bytes[at + 1], bytes[at + 2])
                if last?.from != from {
                    let shown = (table.color(for: SIMD3<Float>(from) / 255) * 255).rounded(.toNearestOrAwayFromZero)
                    last = (from, SIMD3<UInt8>(shown.clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 255))))
                }
                if let to = last?.to { (bytes[at], bytes[at + 1], bytes[at + 2]) = (to.x, to.y, to.z) }
            }
        }
        guard let space, let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: layout), provider: provider, decode: nil, shouldInterpolate: true,
            intent: .defaultIntent)
    }

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)
    private static let layout = CGImageAlphaInfo.noneSkipLast.rawValue

    // MARK: - The drawing

    private static func paint(_ brush: Brush) {
        brush.fill(CGRect(origin: .zero, size: sheet), 0x1B1E2B)
        // The hall, and the light of the lamps.
        brush.fill([(22, 0), (0, 52), (0, 0)], 0x33405F)
        brush.fill([(98, 0), (120, 52), (120, 0)], 0x33405F)
        brush.fill([(44, 0), (76, 0), (98, 80), (22, 80)], 0x4A5270, alpha: 0.55)
        for (x, y, radius) in [(34, 6, 4), (60, 4, 5), (86, 6, 4)] as [(CGFloat, CGFloat, CGFloat)] {
            brush.dot(x, y, radius, 0xFFF6DC)
        }
        // The floor and the ropes.
        brush.fill(CGRect(x: 0, y: 62, width: 120, height: 18), 0xBDB6A4)
        brush.fill(CGRect(x: 0, y: 62, width: 120, height: 3), 0x8D897E)
        for (y, color) in [(24, 0xD8D4C8), (50, 0xD8D4C8), (37, 0xC03A31)] as [(CGFloat, Int)] {
            brush.line([(0, y), (120, y)], color, width: 1.6)
        }
        // Two fists, one the mirror of the other.
        fist(brush, skin: 0xC68B66, glove: 0xD23A30, light: 0xF58A7C, dark: 0x8E211B)
        brush.context.saveGState()
        brush.context.translateBy(x: sheet.width, y: 0)
        brush.context.scaleBy(x: -1, y: 1)
        fist(brush, skin: 0x7A4B34, glove: 0x2F62C4, light: 0x8FB4FF, dark: 0x183A80)
        brush.context.restoreGState()
        // The blow.
        for stroke in [[(60, 14), (60, 21)], [(51, 17), (54, 22)], [(69, 17), (66, 22)]] as [[(CGFloat, CGFloat)]] {
            brush.line(stroke, 0xF1CB55, width: 2.4, cap: .round)
        }
    }

    /// From the left.
    private static func fist(_ brush: Brush, skin: Int, glove: Int, light: Int, dark: Int) {
        brush.fill([(-4, 58), (18, 45), (26, 58), (4, 74), (-4, 74)], skin)
        brush.fill([(15, 43), (24, 38), (34, 55), (25, 61)], 0xECEAE4)
        let shape = CGMutablePath()
        shape.move(to: CGPoint(x: 24, y: 38))
        shape.addCurve(to: CGPoint(x: 49, y: 25), control1: CGPoint(x: 27, y: 26), control2: CGPoint(x: 39, y: 21))
        shape.addCurve(to: CGPoint(x: 58, y: 45), control1: CGPoint(x: 58, y: 28), control2: CGPoint(x: 60, y: 37))
        shape.addCurve(to: CGPoint(x: 39, y: 57), control1: CGPoint(x: 56, y: 54), control2: CGPoint(x: 48, y: 58))
        shape.addLine(to: CGPoint(x: 32, y: 55))
        shape.closeSubpath()
        brush.fill(shape, glove)
        let shine = CGMutablePath()
        shine.move(to: CGPoint(x: 30, y: 34))
        shine.addCurve(to: CGPoint(x: 47, y: 28), control1: CGPoint(x: 34, y: 28), control2: CGPoint(x: 41, y: 26))
        brush.line(shine, light, width: 3, cap: .round)
        let thumb = CGMutablePath()
        thumb.move(to: CGPoint(x: 38, y: 44))
        thumb.addCurve(to: CGPoint(x: 52, y: 46), control1: CGPoint(x: 43, y: 41), control2: CGPoint(x: 50, y: 42))
        thumb.addCurve(to: CGPoint(x: 43, y: 52), control1: CGPoint(x: 53, y: 50), control2: CGPoint(x: 48, y: 52))
        brush.line(thumb, dark, width: 2.2, cap: .round)
    }

    /// Flat colours, written as in the sketch: 0xRRGGBB.
    private struct Brush {
        let context: CGContext

        private func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(
                srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: alpha)
        }

        private func path(_ points: [(CGFloat, CGFloat)]) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            return path
        }

        func fill(_ path: CGPath, _ hex: Int, alpha: CGFloat = 1) {
            context.setFillColor(color(hex, alpha))
            context.addPath(path)
            context.fillPath()
        }

        func fill(_ points: [(CGFloat, CGFloat)], _ hex: Int, alpha: CGFloat = 1) { fill(path(points), hex, alpha: alpha) }
        func fill(_ rect: CGRect, _ hex: Int) { fill(CGPath(rect: rect, transform: nil), hex) }

        func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ hex: Int) {
            let box = CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)
            fill(CGPath(ellipseIn: box, transform: nil), hex)
        }

        func line(_ path: CGPath, _ hex: Int, width: CGFloat, cap: CGLineCap = .butt) {
            context.setStrokeColor(color(hex))
            context.setLineWidth(width)
            context.setLineCap(cap)
            context.addPath(path)
            context.strokePath()
        }

        func line(_ points: [(CGFloat, CGFloat)], _ hex: Int, width: CGFloat, cap: CGLineCap = .butt) {
            line(path(points), hex, width: width, cap: cap)
        }
    }
}
