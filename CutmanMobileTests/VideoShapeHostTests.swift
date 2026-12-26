import AVFoundation
import CutmanAppModel
import CutmanCamera
import Foundation
import SwiftUI
import Testing
import UIKit

@testable import CutmanMobile

/// «Proporzioni» inside the app (T16.43): the screen, the hint, what is seen
/// and the file.
@MainActor
@Suite("Shape of the video", .serialized)
struct VideoShapeHostTests {
    private struct Rig {
        let host: CameraHost
        let model: AppModel
        let camera: FixtureCamera
        let store: RecordingStore
    }

    /// - Parameter held: how the phone is, in degrees.
    private func opened(held: Int?) async throws -> Rig {
        let camera = FixtureCamera(now: { Date() })
        camera.held = held
        let model = Fixture.cameraReady.makeModel()
        let store = try RecordingStore(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("shape-\(UUID().uuidString)"))
        let host = CameraHost(
            model: model,
            parts: CameraParts(
                makeDriver: { camera }, makeLibrary: { nil }, store: store, saveCopy: { _ in true }, finishCopies: {},
                permissions: CameraPermissions(answer: { _ in .granted }, ask: { _ in }),
                memory: InMemoryKeyValueStore(), freeSpace: { 200_000_000_000 },
                battery: { BatteryReading(percent: 80, isCharging: false) }, isInFront: { true }, messageSeconds: 60))
        host.scene(isActive: true, isBackground: false)
        await host.settled()
        #expect(host.controller?.state == .ready)
        return Rig(host: host, model: model, camera: camera, store: store)
    }

    private func until(_ what: Comment, _ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(25)) }
        #expect(condition(), what)
    }

    /// The next suites want the screen upright, and free.
    private func leave(_ rig: Rig) async {
        if rig.host.shape != .auto {
            rig.camera.held = 90
            await until("upright") { rig.host.held == 90 }
            await rig.host.choose(shape: .auto)
        }
        await until("free again") { ScreenOrientation.allowed == .allButUpsideDown }
        rig.model.isEveningMode = true
        await until("closed") { !rig.host.isOpen }
    }

    /// How the movie is watched, and its frames.
    private func movie(_ rig: Rig) async throws -> (shown: CGSize, frame: CGSize) {
        let item = try #require(rig.store.forRegia.first)
        let track = try #require(
            try await AVURLAsset(url: rig.store.movieURL(item.id)).loadTracks(withMediaType: .video).first)
        let (size, turn) = try await track.load(.naturalSize, .preferredTransform)
        let shown = size.applying(turn)
        return (CGSize(width: abs(shown.width), height: abs(shown.height)), size)
    }

    @Test("16:9 with the phone upright: the page closes, the screen turns, the hint stays until the phone is turned")
    func wide() async throws {
        let rig = try await opened(held: 90)
        rig.model.sheet = .settings
        rig.host.settingsPage = .format
        await rig.host.choose(shape: .wide)
        #expect(rig.model.sheet == nil && rig.host.panel == nil, "the camera has to be seen turning")
        await until("lying down") { ScreenOrientation.allowed == .landscape }
        await until("the hint") { rig.host.shapeToTurnFor == .wide }
        rig.host.screen(ScreenPlace(orientation: .landscapeRight))
        #expect(rig.host.shapeToTurnFor == .wide, "the screen turned, not the phone")
        rig.camera.held = 0
        await until("no hint") { rig.host.shapeToTurnFor == nil }
        rig.camera.held = 90
        await until("the hint again") { rig.host.shapeToTurnFor == .wide }
        await rig.host.backToAutoShape()
        #expect(rig.host.shape == .auto && rig.host.shapeToTurnFor == nil)
        await until("free") { ScreenOrientation.allowed == .allButUpsideDown }
        await leave(rig)
    }

    @Test("the shape asked is the one written, also with the phone still the other way", arguments: [VideoShape.wide, .tall])
    func written(shape: VideoShape) async throws {
        let rig = try await opened(held: shape == .wide ? 90 : 0)
        let kept: UIInterfaceOrientationMask = shape == .wide ? .landscape : .portrait
        let locked: UIInterfaceOrientationMask = shape == .wide ? .landscapeRight : .portrait
        let size = shape == .wide ? CGSize(width: 640, height: 360) : CGSize(width: 360, height: 640)
        rig.host.screen(ScreenPlace(orientation: shape == .wide ? .landscapeRight : .portrait))
        await rig.host.choose(shape: shape)
        await until("the hint") { rig.host.shapeToTurnFor == shape }
        await rig.host.toggleRecording()
        #expect(rig.host.isRecording && rig.host.shapeToTurnFor == nil, "nothing to do about it now")
        #expect(ScreenOrientation.allowed == locked, "held as it was at the start")
        await rig.host.toggleRecording()
        await until("its side, not free") { ScreenOrientation.allowed == kept }
        await until("closed") { rig.store.forRegia.first?.state == .finished }
        let movie = try await movie(rig)
        #expect(movie.shown == size)
        await leave(rig)
    }

    @Test("«Registra» while the screen still turns: kept on the side of the file")
    func recordedWhileItTurns() async throws {
        let rig = try await opened(held: 90)
        rig.host.screen(ScreenPlace(orientation: .portrait))
        await rig.host.choose(shape: .wide)
        await until("lying down") { ScreenOrientation.allowed == .landscape }
        await rig.host.toggleRecording()
        #expect(rig.host.isRecording && ScreenOrientation.allowed == .landscapeRight, "not both sides")
        await rig.host.toggleRecording()
        await until("closed") { rig.store.forRegia.first?.state == .finished }
        #expect(try await movie(rig).shown == CGSize(width: 640, height: 360))
        await leave(rig)
    }

    @Test("a sheet, the scanner and «modalità serata» turn as they want; the camera takes its side again")
    func others() async throws {
        let rig = try await opened(held: 0)
        rig.host.screen(ScreenPlace(orientation: .landscapeRight))
        await rig.host.choose(shape: .wide)
        func isKept(_ wanted: Bool, _ what: Comment) async {
            await until(what) { ScreenOrientation.allowed == (wanted ? .landscape : .allButUpsideDown) }
        }
        await isKept(true, "the camera")
        rig.model.sheet = .transfers
        await isKept(false, "a sheet")
        rig.model.sheet = nil
        await isKept(true, "the camera again")
        rig.host.scanner(isShown: true)
        await isKept(false, "the scanner")
        rig.host.scanner(isShown: false)
        await isKept(true, "back from the scanner")
        rig.model.isEveningMode = true
        await isKept(false, "«modalità serata»")
        rig.model.isEveningMode = false
        await until("open") { rig.host.controller?.state == .ready }
        await isKept(true, "back")
        await leave(rig)
    }

    /// Held, the screen, the file's frame, how it is watched, how much of the
    /// picture is seen.
    private static let cuts: [(VideoShape, Int, UIInterfaceOrientation, CGSize, CGSize, CGSize)] = [
        (.fourFive, 90, .portrait, CGSize(width: 450, height: 360), CGSize(width: 360, height: 450), CGSize(width: 1, height: 0.703125)),
        (.fourFive, 0, .landscapeRight, CGSize(width: 288, height: 360), CGSize(width: 288, height: 360), CGSize(width: 0.45, height: 1)),
        // With the turning of iOS locked: the file follows the hand, and what
        // is seen follows the file.
        (.fourFive, 0, .portrait, CGSize(width: 288, height: 360), CGSize(width: 288, height: 360), CGSize(width: 1, height: 0.45)),
        (.square, 180, .landscapeLeft, CGSize(width: 360, height: 360), CGSize(width: 360, height: 360), CGSize(width: 0.5625, height: 1)),
    ]

    @Test("4:5 and 1:1: what is seen is what is written", arguments: 0..<4)
    func cut(index: Int) async throws {
        let (shape, held, screen, frame, shown, seen) = Self.cuts[index]
        let rig = try await opened(held: held)
        rig.host.screen(ScreenPlace(orientation: screen))
        await rig.host.choose(shape: shape)
        await until("seen") { rig.host.held == held && rig.host.seenPart == seen }
        #expect(ScreenOrientation.allowed == .allButUpsideDown && rig.host.shapeToTurnFor == nil, "both ways are good")
        await rig.host.toggleRecording()
        #expect(rig.host.seenPart == seen)
        await rig.host.change { $0.shape = .auto }
        #expect(rig.host.shape == shape && rig.host.message?.detail?.contains("Proporzioni") == true, "refused, and said")
        await rig.host.toggleRecording()
        await until("closed") { rig.store.forRegia.first?.state == .finished }
        let movie = try await movie(rig)
        #expect(movie.frame == frame && movie.shown == shown)
        await leave(rig)
    }

    @Test("the square of the focus is where the finger was, in a picture that is cut", arguments: [0, 90, 180, 270])
    func focusSquare(rotation: Int) throws {
        for shape in [VideoShape.fourFive, .square] {
            let part = shape.part(rotation: rotation)
            let size = rotation % 180 == 90
                ? CGSize(width: 390, height: 390 * part.width * 16 / 9) : CGSize(width: 390 * part.width * 16 / 9, height: 390)
            let geometry = PreviewGeometry(frame: PreviewGeometry.sensor, view: size, rotation: rotation, part: part)
            let touch = CGPoint(x: 60, y: 120)
            let back = PreviewGeometry.viewPoint(
                of: try #require(geometry.sensorPoint(at: touch)), in: size, rotation: rotation, part: part)
            #expect(abs(back.x - touch.x) < 0.01 && abs(back.y - touch.y) < 0.01)
        }
    }

    @Test("the words: only for a shape that was chosen")
    func words() {
        var settings = CameraSettings()
        #expect(CameraWords.size(settings, fps: 30) == "4K 30")
        settings.shape = .fourFive
        #expect(CameraWords.size(settings, fps: 60) == "4K 60 · 4:5")
        #expect(CameraWords.values(settings) { $0 ?? "" }.hasPrefix("4K 30 · 4:5 · "))
    }
}
