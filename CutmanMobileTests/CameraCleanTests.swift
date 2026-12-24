import CutmanCamera
import Foundation
import Testing

@testable import CutmanMobile

/// Only the picture on the screen: what it hides comes back, what matters
/// brings it back by itself, and the recording never knows.
@MainActor
@Suite("Clean screen", .serialized)
struct CameraCleanTests {
    private typealias Looks = CameraLooksTests

    @Test("half the screen compared and the aids: away with the rest, and back with it")
    func whatWasOn() async throws {
        let rig = try await Looks.opened()
        await rig.host.choose(lut: BuiltInLUT.warm.rawValue)
        rig.controller.setAids {
            $0.peaking = true
            $0.zebra = true
        }
        rig.host.panel = .lut
        rig.host.toggleCompare()
        #expect(rig.camera.preview.split == .lut)
        rig.host.hideControls()
        #expect(rig.host.isClean && rig.host.panel == .lut)
        #expect(rig.controller.comparison == nil && rig.camera.preview.split == .off)
        #expect(!rig.camera.preview.peaking && !rig.camera.preview.zebra)
        #expect(rig.settings.lutID == BuiltInLUT.warm.rawValue, "the look stays")
        rig.host.showControls()
        #expect(!rig.host.isClean && rig.host.isComparing && rig.camera.preview.split == .lut)
        #expect(rig.camera.preview.peaking && rig.camera.preview.zebra)
    }

    @Test("a Kelvin just tapped: the still half does not come back")
    func adjusting() async throws {
        let rig = try await Looks.opened()
        rig.host.panel = .pro
        rig.host.use(kelvin: 3200)
        await rig.host.slid()
        #expect(rig.camera.preview.split == .frozen)
        rig.host.hideControls()
        #expect(rig.camera.preview.split == .off)
        rig.host.showControls()
        #expect(rig.camera.preview.split == .off && rig.controller.comparison == nil)
    }

    @Test("while recording: in and out, one recording; a call brings the card and the controls")
    func recording() async throws {
        let rig = try await Looks.opened()
        await rig.host.record()
        let since = rig.controller.recordingSince
        for _ in 0..<3 {
            rig.host.hideControls()
            #expect(rig.host.isClean && rig.controller.state == .recording)
            rig.host.showControls()
        }
        #expect(rig.controller.recordingSince == since && since != nil)
        rig.host.hideControls()
        rig.camera.happen(.interrupted(.phoneCall))
        await Looks.until("back by itself") { !rig.host.isClean && rig.host.cut != nil }
        #expect(rig.controller.isOnlyPicture == false)
    }

    @Test("only hot: it stays; too hot to record: back; asked again while it is, it stays")
    func heat() async throws {
        let rig = try await Looks.opened()
        rig.host.hideControls()
        rig.camera.happen(.pressure(.serious))
        await Looks.until("hot") { rig.controller.heat == .serious }
        await rig.host.beat()
        #expect(rig.host.isClean, "it records all the same")
        #expect(rig.host.lastingNotice?.tone == .hot, "said over the picture alone too")
        rig.camera.happen(.pressure(.shutdown))
        await Looks.until("too hot") { !rig.host.isClean }
        rig.host.hideControls()
        await rig.host.beat()
        #expect(rig.host.isClean, "it was known")
    }

    @Test("the space ends: back")
    func space() async throws {
        let free = Free()
        let rig = try await Looks.opened(freeSpace: { free.bytes })
        rig.host.hideControls()
        await rig.host.beat()
        #expect(rig.host.isClean)
        free.bytes = 10_000_000
        // It also reads the space again, now and not in five seconds.
        await rig.host.freeWaitingForCopy([])
        await rig.host.beat()
        #expect(rig.controller.space == .stop && !rig.host.isClean)
    }

    @Test("what is said meanwhile waits for the controls")
    func notices() async throws {
        let rig = try await Looks.opened()
        rig.host.hideControls()
        rig.host.tell(CameraNotice(tone: .warning, title: "Una cosa"))
        #expect(rig.host.message == nil)
        rig.host.showControls()
        #expect(rig.host.message?.title == "Una cosa")
    }

    @Test("not over a card, not under a sheet, not without the camera; closing it ends it")
    func when() async throws {
        let rig = try await Looks.opened()
        rig.host.createLUT()
        rig.host.hideControls()
        #expect(!rig.host.isClean)
        rig.host.dismissCard()
        rig.host.hideControls()
        #expect(rig.host.isClean)
        rig.host.showControls()
        rig.model.sheet = .transfers
        rig.host.hideControls()
        #expect(!rig.host.isClean)
        rig.model.sheet = nil
        rig.host.hideControls()
        #expect(rig.host.isClean)
        rig.model.isEveningMode = true
        await Looks.until("closed") { !rig.host.isOpen && !rig.host.isClean }
        rig.host.hideControls()
        #expect(!rig.host.isClean && !rig.controller.isOnlyPicture)
    }

    private final class Free: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int64 = 200_000_000_000
        var bytes: Int64 {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }
}
