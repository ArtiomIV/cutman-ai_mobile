import CutmanAppModel
import CutmanTransfer
import SwiftUI
import Testing
import UIKit

@testable import CutmanMobile

/// The drawing of «Connessioni» and what it is told (T16.48).
@MainActor
@Suite("Regia drawing", .serialized)
struct RegiaDrawingTests {
    private typealias Icons = IconTests
    private typealias Scene = RegiaDrawingView.Scene

    // MARK: - What it is told

    @Test("the connection and the queue become a state of the drawing")
    func link() async throws {
        let on = ConnectionStatus.connected(label: "CAM2", eventName: "Mestre 19/12")
        #expect(RegiaLink(on) == .connected)
        for off in [ConnectionStatus.off, .notPaired, .pairingLost] { #expect(RegiaLink(off) == .off, "\(off)") }
        for searching in [
            ConnectionStatus.checking, .unreachable, .regiaProblem, .noEvening, .notInEvening(eventName: "x"), .identityChanged,
        ] { #expect(RegiaLink(searching) == .searching, "\(searching)") }

        // The queue of the fixture: one delivered before, then one being
        // checked, one waiting, one at 64 %.
        let model = Fixture.pairedQueue.makeModel()
        for _ in 0..<200 where model.items.count < 4 { try await Task.sleep(for: .milliseconds(25)) }
        await model.start(loop: false)
        let sending = try #require(model.regiaSending)
        #expect(sending.number == 2 && sending.total == 3 && abs(sending.progress - 0.64) < 0.04)
        #expect(RegiaLink(model.connection, sending: sending) == .sending(sending.progress))
        #expect(RegiaLink(.unreachable, sending: sending) == .searching, "nothing leaves without the regia")
        #expect([Scene(.off), Scene(.searching), Scene(.connected), Scene(.sending(0.2))] == Scene.allCases)
        await model.setUsesRegia(false)
        #expect(model.regiaSending == nil && RegiaLink(model.connection) == .off)
    }

    // MARK: - Still

    @Test("still, each state is another picture: yellow only while it searches, green only when connected")
    func pictures() throws {
        var seen: Set<Data> = []
        for scene in Scene.allCases {
            let view = Self.view(scene, moves: false)
            let image = Self.photo(view)
            let pixels = try Icons.pixels(image)
            let green = pixels.filter(\.isGreen).count, yellow = pixels.filter(\.isYellow).count
            #expect((green > 200) == scene.isLinked, "\(scene): \(green)")
            #expect((yellow > 100) == (scene == .searching), "\(scene): \(yellow)")
            let png = try #require(image.pngData())
            #expect(seen.insert(png).inserted, "\(scene)")
            try Icons.save(png, "regia/\(scene)")
        }
        // Lower and wider, lying down: whole, in the middle.
        let low = Self.view(.sending, moves: false, size: CGSize(width: 356, height: 136))
        try Icons.save(#require(Self.photo(low).pngData()), "regia/low")
    }

    // MARK: - Motion

    @Test("only what the state asks for moves, only on the screen and only when the icons do")
    func loops() async throws {
        let counts: [(Scene, Int)] = [(.off, 0), (.searching, 4), (.connected, 7), (.sending, 10)]
        let window = try await Icons.onScreen(Color.black)
        defer { window.isHidden = true }
        for (scene, count) in counts {
            let view = Self.view(scene, moves: true)
            #expect(Self.loops(view) == 0, "\(scene), not on the screen")
            window.addSubview(view)
            #expect(Self.loops(view) == count, "\(scene)")
            view.show(scene, moves: false)
            #expect(Self.loops(view) == 0, "\(scene), still")
            view.show(scene, moves: true)
            #expect(Self.loops(view) == count, "\(scene), moving again")
            view.removeFromSuperview()
            #expect(Self.loops(view) == 0, "\(scene), the sheet closed")
        }
    }

    @Test("one ring at the moment of the connection, never at first sight or while a video starts")
    func burst() async throws {
        let window = try await Icons.onScreen(Color.black)
        defer { window.isHidden = true }
        let view = Self.view(.connected, moves: true)
        window.addSubview(view)
        #expect(!Self.bursts(view))
        view.show(.sending, moves: true)
        #expect(!Self.bursts(view))
        view.show(.searching, moves: true)
        #expect(!Self.bursts(view))
        view.show(.connected, moves: true)
        #expect(Self.bursts(view))
        for _ in 0..<120 where Self.bursts(view) { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!Self.bursts(view), "it goes away by itself")
        view.show(.off, moves: false)
        view.show(.connected, moves: false)
        #expect(!Self.bursts(view), "still")
    }

    @Test("while a video goes it really moves; one drawing for all the states")
    func film() async throws {
        let window = try await Icons.onScreen(Color.black)
        defer { window.isHidden = true }
        let view = Self.view(.connected, moves: true)
        view.center = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        window.addSubview(view)
        let layers = Self.layers(view.layer).count
        view.show(.sending, moves: true)
        try await Task.sleep(for: .seconds(1))
        var frames: Set<Data> = []
        for number in 0..<5 {
            let png = try Icons.photo(of: window)
            frames.insert(png)
            try Icons.save(png, "regia-film/\(number)")
            try await Task.sleep(for: .milliseconds(170))
        }
        #expect(frames.count > 2)
        #expect(Self.layers(view.layer).count == layers)
    }

    // MARK: - Tools

    private static func view(_ scene: Scene, moves: Bool, size: CGSize = CGSize(width: 366, height: 203)) -> RegiaDrawingView {
        let view = RegiaDrawingView(scene: scene, moves: moves)
        view.frame = CGRect(origin: .zero, size: size)
        view.layoutIfNeeded()
        return view
    }

    private static func photo(_ view: UIView) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { view.layer.render(in: $0.cgContext) }
    }

    private static func layers(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(layers) }

    private static func loops(_ view: UIView) -> Int {
        layers(view.layer).filter { $0.animation(forKey: LoopingLineView.animationKey) != nil }.count
    }

    private static func bursts(_ view: UIView) -> Bool {
        layers(view.layer).contains { $0.animation(forKey: RegiaDrawingView.burstKey) != nil }
    }
}
