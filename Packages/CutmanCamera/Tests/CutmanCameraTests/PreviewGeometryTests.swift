import CoreGraphics
import Testing

@testable import CutmanCamera

struct PreviewGeometryTests {
    private let sensor = CGSize(width: 3840, height: 2160)

    @Test func landscapeFillsTheHeight() {
        let shown = PreviewGeometry(frame: sensor, view: CGSize(width: 844, height: 390), rotation: 0)
        #expect(abs(shown.videoRect.width - 390 * 16 / 9) < 0.001 && shown.videoRect.height == 390)
        #expect(abs(shown.videoRect.midX - 422) < 0.001 && shown.videoRect.minY == 0)
        #expect(shown.sensorPoint(at: CGPoint(x: 422, y: 195)) == SIMD2(0.5, 0.5))
        #expect(shown.sensorPoint(at: CGPoint(x: 10, y: 195)) == nil, "the black band")
        #expect(shown.sensorPoint(at: CGPoint(x: 840, y: 195)) == nil)
    }

    @Test func portraitIsTurned() {
        let shown = PreviewGeometry(frame: sensor, view: CGSize(width: 390, height: 844), rotation: 90)
        #expect(shown.videoRect.width == 390 && abs(shown.videoRect.height - 390 * 16 / 9) < 0.001)
        #expect(shown.sensorPoint(at: CGPoint(x: 195, y: 10)) == nil)
        #expect(shown.sensorPoint(at: CGPoint(x: 195, y: 834)) == nil)
    }

    /// The four corners of the sensor, where `MovieWriter` puts them too.
    @Test(arguments: [0, 90, 180, 270, -90, 450])
    func cornersMatchTheFile(_ rotation: Int) throws {
        let turned = ((rotation % 360) + 360) % 180 == 90
        // As big as the picture: no bands.
        let view = turned ? CGSize(width: 2160, height: 3840) : sensor
        let shown = PreviewGeometry(frame: sensor, view: view, rotation: rotation)
        #expect(shown.videoRect == CGRect(origin: .zero, size: view))
        let file = MovieWriter.transform(rotation: rotation, width: 3840, height: 2160)
        for point in [SIMD2(0.0, 0.0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1), SIMD2(0.25, 0.75)] {
            let place = CGPoint(x: point.x * 3840, y: point.y * 2160).applying(file)
            let found = try #require(shown.sensorPoint(at: place))
            #expect(abs(found.x - point.x) < 1e-9 && abs(found.y - point.y) < 1e-9)
        }
    }

    @Test func noSizeYet() {
        let shown = PreviewGeometry(frame: sensor, view: .zero, rotation: 0)
        #expect(shown.videoRect == .zero && shown.sensorPoint(at: .zero) == nil)
    }
}
