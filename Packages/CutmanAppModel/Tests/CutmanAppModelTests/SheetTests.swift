import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

/// The camera is the only screen: what opens over it, and what a running
/// recording does not allow there.
@MainActor
@Suite("Over the camera")
struct SheetTests {
    @Test("the camera alone at launch, unless the regia is wanted and there is none")
    func atLaunch() throws {
        #expect(try Harness().model().sheet == nil, "never paired: only a camera")
        let paired = try Harness()
        try paired.savePairing()
        #expect(paired.model().sheet == nil)
        let wanted = try Harness()
        wanted.prefs.usesRegia = true
        #expect(wanted.model().sheet == .connections)
    }

    @Test("while recording neither the scanner nor «Modalità serata»: they would close the camera")
    func whileRecording() throws {
        let model = try Harness().model()
        model.isCameraRecording = true
        model.openScanner()
        #expect(!model.isScannerOpen && model.toast.current?.text == AppModel.notWhileRecording)
        model.toast.clear()
        model.setEveningMode(true)
        #expect(!model.isEveningMode && model.toast.current?.kind == .refused)
        model.isCameraRecording = false
        model.openScanner()
        model.setEveningMode(true)
        #expect(model.isScannerOpen && model.isEveningMode)
        model.isCameraRecording = true
        model.setEveningMode(false)
        #expect(!model.isEveningMode, "leaving it is always possible")
    }

    @Test("the arrow moves only while something goes to the regia")
    func sending() async throws {
        let h = try Harness()
        try h.savePairing()
        let model = h.model()
        await model.start(loop: false)
        #expect(!model.isSending)
        _ = try await h.seeds.queued()
        await model.reloadItems()
        #expect(!model.isSending, "waiting is not sending")
        _ = try await h.seeds.sending(confirmed: 1)
        await model.reloadItems()
        #expect(model.isSending)
        await model.setSendingPausedForHeat(true)
        #expect(!model.isSending)
        await model.setSendingPausedForHeat(false)
        #expect(model.isSending)
        await model.setUsesRegia(false)
        #expect(!model.isSending)
    }
}
