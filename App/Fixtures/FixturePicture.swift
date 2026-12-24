#if DEBUG
    import CoreGraphics
    import CoreVideo
    import CutmanCamera
    import Foundation
    import SwiftUI

    /// What the false camera is told to show.
    struct FixtureLook: Sendable {
        struct Light: Sendable, Equatable {
            var gain: Float = 1
            var kelvin: Float = 5000
        }

        var table: CubeLUT?
        var intensity: Float = 1
        var light = Light()
        var setup = PreviewSetup()
        /// The left half of a frozen comparison.
        var before = Light()
    }

    /// Two boxers in a ring, as in the sketches, through what the camera would
    /// do to them. Slow and simple: for screenshots.
    enum FixtureScene {
        struct Bitmap: Sendable {
            var width: Int
            var height: Int
            var pixels: [SIMD3<Float>]
        }

        static func draw(width: Int, height: Int) -> Bitmap {
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                guard
                    let context = CGContext(
                        data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { return }
                context.translateBy(x: 0, y: CGFloat(height))
                context.scaleBy(x: 1, y: -1)
                paint(context, CGSize(width: width, height: height))
            }
            let pixels = stride(from: 0, to: bytes.count, by: 4).map {
                SIMD3(Float(bytes[$0]), Float(bytes[$0 + 1]), Float(bytes[$0 + 2])) / 255
            }
            return Bitmap(width: width, height: height, pixels: pixels)
        }

        private static func paint(_ context: CGContext, _ size: CGSize) {
            func fill(_ rect: CGRect, _ r: Double, _ g: Double, _ b: Double, radius: Double = 0, round: Bool = false) {
                context.setFillColor(red: r, green: g, blue: b, alpha: 1)
                if round {
                    context.fillEllipse(in: rect)
                } else if radius > 0 {
                    context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                    context.fillPath()
                } else {
                    context.fill(rect)
                }
            }
            let (w, h) = (size.width, size.height)
            let floor = h * (w > h ? 0.64 : 0.5)
            fill(CGRect(origin: .zero, size: size), 0.09, 0.09, 0.17)
            for index in 0..<Int(w / 14) {
                let light = 0.2 + 0.08 * Double(index % 3)
                fill(
                    CGRect(x: Double(index) * 14, y: floor - h * 0.3 + Double(index % 4) * 7, width: 11, height: 11),
                    light, light * 0.85, light * 0.8, round: true)
            }
            for lamp in [0.2, 0.5, 0.8] { fill(CGRect(x: w * lamp - 14, y: h * 0.16, width: 28, height: 6), 1, 0.99, 0.94) }
            fill(CGRect(x: 0, y: floor, width: w, height: h - floor), 0.72, 0.68, 0.6)
            for (index, rope) in [(0.8, 0.8, 0.78), (0.85, 0.15, 0.12), (0.8, 0.8, 0.78)].enumerated() {
                fill(
                    CGRect(x: 0, y: floor - h * 0.25 + Double(index) * h * 0.08, width: w, height: 2.5), rope.0, rope.1,
                    rope.2)
            }
            let unit = min(w * (w > h ? 0.5 : 1.1), h) * 0.1
            for (side, skin, trunks) in [
                (-1.0, (0.75, 0.48, 0.32), (0.85, 0.12, 0.1)), (1.0, (0.5, 0.3, 0.2), (0.12, 0.3, 0.85)),
            ] {
                let x = w / 2 + side * unit * 1.7
                let top = floor - unit * 3
                fill(CGRect(x: x - unit / 2, y: top, width: unit, height: unit), skin.0, skin.1, skin.2, round: true)
                fill(
                    CGRect(x: x - unit * 0.7, y: top + unit, width: unit * 1.4, height: unit * 1.8), skin.0, skin.1, skin.2,
                    radius: 4)
                for leg in [-0.45, 0.45] {
                    fill(
                        CGRect(x: x + leg * unit - unit * 0.2, y: top + unit * 3.8, width: unit * 0.4, height: unit * 1.7),
                        skin.0, skin.1, skin.2, radius: 3)
                }
                fill(
                    CGRect(x: x - unit * 0.8, y: top + unit * 2.7, width: unit * 1.6, height: unit * 1.3), trunks.0,
                    trunks.1, trunks.2, radius: 4)
                fill(
                    CGRect(
                        x: w / 2 + side * unit * 0.35 - unit * 0.35, y: top + unit * 1.1, width: unit * 0.7,
                        height: unit * 0.7), trunks.0, trunks.1, trunks.2, round: true)
            }
        }

        private static func lit(_ pixel: SIMD3<Float>, _ light: FixtureLook.Light) -> SIMD3<Float> {
            let warm = (light.kelvin - 5000) / 12000
            return (pixel * light.gain * SIMD3(1 + warm, 1, 1 - warm)).clamped(lowerBound: .zero, upperBound: .one)
        }

        static func shown(_ scene: Bitmap, _ look: FixtureLook) -> CGImage? {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(scene.pixels.count * 4)
            func through(_ table: CubeLUT?, _ amount: Float, _ pixel: SIMD3<Float>) -> SIMD3<Float> {
                guard let table else { return pixel }
                return pixel + (table.color(for: pixel) - pixel) * amount
            }
            for y in 0..<scene.height {
                for x in 0..<scene.width {
                    let index = y * scene.width + x
                    let raw = scene.pixels[index]
                    let isLeft = x < scene.width / 2
                    var color: SIMD3<Float>
                    switch look.setup.split {
                    case .off: color = through(look.table, look.intensity, lit(raw, look.light))
                    case .lut: color = through(isLeft ? nil : look.table, look.intensity, lit(raw, look.light))
                    case .candidate(let table, let intensity):
                        color = through(isLeft ? nil : table, intensity, lit(raw, look.light))
                    case .frozen:
                        color = through(look.table, look.intensity, lit(raw, isLeft ? look.before : look.light))
                    }
                    if look.setup.zebra, lit(raw, look.light).min() > 0.55, (x + y) / 4 % 2 == 0 { color = .zero }
                    if look.setup.peaking, x + 1 < scene.width, y + 1 < scene.height {
                        let step = raw - scene.pixels[index + 1]
                        let down = raw - scene.pixels[index + scene.width]
                        if max(abs(step.x) + abs(step.y), abs(down.x) + abs(down.y)) > 0.25 { color = SIMD3(0.2, 1, 0.35) }
                    }
                    let out = color.clamped(lowerBound: .zero, upperBound: .one) * 255
                    bytes.append(contentsOf: [UInt8(out.x), UInt8(out.y), UInt8(out.z), 255])
                }
            }
            guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
            return CGImage(
                width: scene.width, height: scene.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: scene.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
                shouldInterpolate: true, intent: .defaultIntent)
        }

        /// The scene as the sensor would give it: lying down, in YCbCr.
        /// - Parameter rotation: clockwise degrees that show it upright.
        static func sensorFrame(rotation: Int, light: FixtureLook.Light) -> CVPixelBuffer? {
            let (w, h) = (384, 216)
            let isTurned = rotation % 180 == 90
            let scene = draw(width: isTurned ? h : w, height: isTurned ? w : h)
            var made: CVPixelBuffer?
            CVPixelBufferCreate(
                nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &made)
            guard let made, CVPixelBufferLockBaseAddress(made, []) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(made, []) }
            guard let luma = CVPixelBufferGetBaseAddressOfPlane(made, 0)?.assumingMemoryBound(to: UInt8.self),
                let chroma = CVPixelBufferGetBaseAddressOfPlane(made, 1)?.assumingMemoryBound(to: UInt8.self)
            else { return nil }
            let rows = (CVPixelBufferGetBytesPerRowOfPlane(made, 0), CVPixelBufferGetBytesPerRowOfPlane(made, 1))
            for y in 0..<h {
                for x in 0..<w {
                    let (column, row) =
                        switch rotation {
                        case 90: (h - 1 - y, x)
                        case 180: (w - 1 - x, h - 1 - y)
                        case 270: (y, w - 1 - x)
                        default: (x, y)
                        }
                    let c = lit(scene.pixels[row * scene.width + column], light)
                    let level = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
                    luma[y * rows.0 + x] = UInt8(16 + 219 * level)
                    if x % 2 == 0, y % 2 == 0 {
                        chroma[y / 2 * rows.1 + x] = UInt8(clamping: Int(128 + 224 * (c.z - level) / 1.8556))
                        chroma[y / 2 * rows.1 + x + 1] = UInt8(clamping: Int(128 + 224 * (c.x - level) / 1.5748))
                    }
                }
            }
            return made
        }
    }

    struct FixturePicture: View {
        let camera: FixtureCamera

        var body: some View {
            GeometryReader { proxy in
                TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                    Drawn(camera: camera, revision: camera.revision, isUpright: proxy.size.height > proxy.size.width)
                }
            }
            .accessibilityHidden(true)
        }

        private struct Drawn: View {
            let camera: FixtureCamera
            let revision: Int
            let isUpright: Bool
            @State private var image: CGImage?

            var body: some View {
                Color.black
                    .overlay { if let image { Image(decorative: image, scale: 1).resizable() } }
                    .task(id: "\(revision) \(isUpright)") {
                        let (look, isUpright) = (camera.look, isUpright)
                        image = await Task.detached {
                            FixtureScene.shown(
                                FixtureScene.draw(width: isUpright ? 270 : 480, height: isUpright ? 480 : 270), look)
                        }.value
                    }
            }
        }
    }
#endif
