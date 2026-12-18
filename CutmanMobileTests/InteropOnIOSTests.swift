import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

/// The app's code against the REAL regia, from INSIDE the app process on the
/// simulator: App Transport Security as the app ships it
/// (`NSAllowsLocalNetworking` only) and the pinning of iOS's Security
/// framework against the regia's real self-signed certificate. The device
/// key is the app's own (`DeviceKeyStore`: the Secure Enclave when the
/// simulator has one, else the simulator-only software key).
///
/// Opt-in: `scripts/mac-test.sh --interop` passes the harness line as
/// `TEST_RUNNER_CUTMAN_INTEROP_HARNESS`; skipped otherwise.
@Suite(
    "Interop with the real regia (iOS, in the app)", .serialized, .timeLimit(.minutes(2)),
    .enabled(if: RegiaHarness.isRequested, "set CUTMAN_INTEROP_HARNESS (scripts/mac-test.sh --interop)"))
struct InteropOnIOSTests {
    let regia: RegiaHarness

    init() throws {
        regia = try RegiaHarness.fromEnvironment()
    }

    @Test("pair, accept, session, /me from the app process")
    func pairSessionMe() async throws {
        let key = try DeviceKeyStore.loadOrCreate(in: InMemorySecretStore())
        let label = RegiaHarness.uniqueLabel("IOS")
        let phone = try await regia.pair(key: key, deviceName: "Interop iOS", label: label)
        #expect(phone.label == label)

        let health = try await phone.client.health()
        #expect(health.isCompatibleRegia)

        let session = SessionClient(api: phone.client, deviceID: phone.deviceID, key: key)
        let me = try await session.me()
        #expect(me.deviceID == phone.deviceID)
        #expect(me.deviceName == "Interop iOS")
        #expect(me.assigned)
        #expect(me.label == label)
        #expect(me.event?.eventID == regia.eventID)
        #expect(await session.sessionOpenings == 1)

        // Upload routes are stubs on the regia today: the app's mapping.
        let create = UploadCreate(
            eventID: regia.eventID, recordingID: "pk1-interop-ios", originalName: "IMG_0003.MOV",
            size: 20 * 1024 * 1024 + 7, sha256: String(repeating: "cd", count: 32), partSize: 8 * 1024 * 1024,
            partCount: 3)
        do {
            _ = try await session.openUpload(create)
            Issue.record("POST /uploads answered 2xx")
        } catch {
            guard case .api(let api) = error else { throw error }
            #expect(api.httpStatus == 501 && api.code == .notImplemented)
            #expect(api.bodyWasErrorShape && !api.message.isEmpty)
            #expect(UploadRules.stopReason(for: error) == .regiaNotReady)
        }
        do {
            _ = try await session.uploadStatus(uploadID: String(repeating: "u", count: 22))
            Issue.record("a stub route answered 2xx")
        } catch {
            guard case .api(let api) = error else { throw error }
            #expect(api.httpStatus == 501 && api.code == .notImplemented)
            #expect(UploadRules.stopReason(for: error) == .regiaNotReady)
        }
        #expect(await session.sessionOpenings == 1, "a 501 is not a session problem")
    }

    @Test("a wrong pin is refused by iOS before any request: the QR's code is not spent")
    func wrongPin() async throws {
        let invite = try PairingInvite(uri: try await regia.openPairingWindow())
        let endpoint = try #require(invite.endpoints.first)
        let wrongPin = String(repeating: "A", count: 43)
        let key = try DeviceKeyStore.loadOrCreate(in: InMemorySecretStore())
        let request = PairingRequest(
            code: invite.code, deviceName: "Interop iOS wrong pin", publicKey: key.publicKeyBase64, platform: .ios,
            osVersion: "26.3", appVersion: "0.1.0")
        // The real code, under the wrong pin: refused in the TLS handshake.
        await #expect(throws: MobileAPIError.serverIdentityMismatch) {
            try await MobileAPIClient(endpoint: endpoint, pin: wrongPin).startPairing(request)
        }
        let state = try await regia.pairingState()
        #expect(state.windowOpen)
        #expect(state.windowUsed == false, "the QR's code was not spent")
        // The same code then pairs with the right pin.
        let started = try await MobileAPIClient(endpoint: endpoint, pin: invite.spkiPin).startPairing(request)
        #expect(started.status == .pending)
        #expect(try await regia.pairingState().matchCode == started.matchCode)
        try await regia.closePairingWindow()  // the request stays undecided: expire it
    }
}
