import CoreGraphics
import CoreVideo
import Foundation
import Testing

@testable import CutmanCamera

private func pixel(_ image: CGImage, x: Int, y: Int) throws -> SIMD3<Float> {
    let data = try #require(image.dataProvider?.data as Data?)
    let at = y * image.bytesPerRow + x * 4
    return SIMD3(Float(data[at]), Float(data[at + 1]), Float(data[at + 2])) / 255
}

struct SmallFrameTests {
    /// Four corners of four colours, as the sensor sees them.
    private let corners = [
        SIMD3<Float>(0.8, 0.2, 0.2), SIMD3(0.2, 0.7, 0.3), SIMD3(0.2, 0.3, 0.8), SIMD3(0.8, 0.8, 0.3),
    ]

    @Test(arguments: [0, 90, 180, 270]) func uprightAndInColour(rotation: Int) throws {
        let source = try frame(.zero)
        try fill(source, columns: 2, colours: corners)
        let small = try #require(SmallFrame(source, rotation: rotation))
        let turned = rotation % 180 == 90
        #expect(small.width == (turned ? 108 : 192) && small.height == (turned ? 192 : 108))
        let image = try #require(small.image(with: nil))
        #expect(image.width == small.width && image.height == small.height)
        // Clockwise: at 90 the bottom left of the sensor is the top left.
        let seen = try [(10, 10), (small.width - 10, 10), (10, small.height - 10), (small.width - 10, small.height - 10)]
            .map { try pixel(image, x: $0.0, y: $0.1) }
        let wanted: [Int] =
            switch rotation {
            case 90: [2, 0, 3, 1]
            case 180: [3, 2, 1, 0]
            case 270: [1, 3, 0, 2]
            default: [0, 1, 2, 3]
            }
        for (color, index) in zip(seen, wanted) { #expect(abs(color - corners[index]).max() < 0.02, "\(rotation)") }
    }

    @Test func throughATable() throws {
        let source = try frame(SIMD3(0.7, 0.2, 0.2))
        let small = try #require(SmallFrame(source, rotation: 0))
        let table = BuiltInLUT.cold.table
        let wanted = table.color(for: try color(of: source, x: 0, y: 0))
        #expect(abs(try pixel(#require(small.image(with: table)), x: 50, y: 50) - wanted).max() < 0.01)
    }

    @Test func onlyWhenAsked() async throws {
        let router = try FrameRouter()
        let source = try frame(SIMD3(0.7, 0.2, 0.2))
        #expect(await router.smallFrame(rotation: 0, timeout: 0.05) == nil, "no frame comes: it does not wait for ever")
        async let asked = router.smallFrame(rotation: 0, timeout: 20)
        let boxed = Unchecked(source)
        let feeding = Task {
            while !Task.isCancelled {
                _ = router.route(boxed.value, isRecording: false, write: { _ in }, deliver: { _ in })
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        #expect(await asked?.width == 192)
        feeding.cancel()
    }
}

@MainActor
struct ThumbnailControllerTests {
    @Test func onePerLUTWhileTheStripIsOpen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctl-\(UUID().uuidString)")
        let driver = FakeDriver(.twoLenses)
        driver.picture = SmallFrame(try frame(SIMD3(0.7, 0.2, 0.2)), rotation: 90)
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root), environment: Outside().environment)
        await camera.open(camera: true, microphone: true)
        #expect(driver.picturesAsked == 0 && camera.thumbnails.image(for: nil) == nil)
        camera.showThumbnails(true)
        for _ in 0..<500 where camera.thumbnails.image(for: nil) == nil { try await Task.sleep(for: .milliseconds(10)) }
        let all = [nil] + camera.luts.map(\.id)
        #expect(all.allSatisfy { camera.thumbnails.image(for: $0) != nil })
        #expect(driver.picturesAsked == 1, "about once a second")
        camera.showThumbnails(false)
        try await Task.sleep(for: .milliseconds(1300))
        #expect(driver.picturesAsked == 1)
        #expect(camera.thumbnails.image(for: nil) != nil, "no flash when the strip opens again")
        await camera.close()
        #expect(camera.thumbnails.image(for: nil) == nil)
    }

    private func opened(_ driver: FakeDriver) async throws -> CameraController {
        driver.picture = SmallFrame(try frame(SIMD3(0.7, 0.2, 0.2)), rotation: 90)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctl-\(UUID().uuidString)")
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root), environment: Outside().environment)
        await camera.open(camera: true, microphone: true)
        camera.showThumbnails(true)
        try await wait { camera.thumbnails.image(for: nil) != nil }
        return camera
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }

    /// The strip is still there when the app comes back.
    @Test func againAfterClosing() async throws {
        let driver = FakeDriver(.twoLenses)
        let camera = try await opened(driver)
        await camera.close()
        let asked = driver.picturesAsked
        try await Task.sleep(for: .milliseconds(1200))
        #expect(driver.picturesAsked == asked, "nothing while closed")
        await camera.open(camera: true, microphone: true)
        try await wait { camera.thumbnails.image(for: nil) != nil }
        camera.showThumbnails(false)
    }

    @Test func aFastRecordingKeepsTheLastOnes() async throws {
        let driver = FakeDriver(.twoLenses)
        let camera = try await opened(driver)
        await camera.change { $0.wantedFPS = 120 }
        await camera.record(rotation: 90)
        let asked = driver.picturesAsked
        try await Task.sleep(for: .milliseconds(2300))
        #expect(driver.picturesAsked == asked)
        #expect(camera.thumbnails.image(for: nil) != nil, "the last ones stay")
        #expect(camera.thumbnailsOffText == "Mentre registri a 120 fps le anteprime restano ferme.")
        await camera.stop()
        #expect(camera.thumbnailsOffText == nil)
        try await wait { driver.picturesAsked > asked }
        camera.showThumbnails(false)
    }
}
