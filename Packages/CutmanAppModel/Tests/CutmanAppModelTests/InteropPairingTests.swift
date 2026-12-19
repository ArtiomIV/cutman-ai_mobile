import CutmanInteropSupport
import CutmanProtocol
import CutmanTransfer
import Foundation
import Testing

@testable import CutmanAppModel

/// The app's pairing flow (the code behind «Inquadra il QR») against the
/// REAL regia: the QR it opens, «Accetta» pressed there, the record the flow
/// saves leading to a working session.
///
/// Opt-in: `scripts/mac-test.sh --interop`; skipped otherwise.
@Suite(
    "Interop: the app's pairing flow against the real regia (macOS)", .serialized, .timeLimit(.minutes(2)),
    .enabled(if: RegiaHarness.isRequested, "set CUTMAN_INTEROP_HARNESS (scripts/mac-test.sh --interop)"))
@MainActor
struct InteropPairingTests {
    @Test("QR → LivePairingService → «Accetta» in regia → accepted, record, session")
    func pairThroughTheFlow() async throws {
        let regia = try RegiaHarness.fromEnvironment()
        // The shared evening holds at most 5 phones: earlier tests' go out.
        for deviceID in try await regia.eveningLabels().keys {
            try await regia.removeFromEvening(deviceID: deviceID)
        }
        let invite = try PairingInvite(uri: try await regia.openPairingWindow())
        let key = TestKey()
        let service = LivePairingService(
            key: key, device: DeviceDescription(name: "Interop flusso", osVersion: "26.3", appVersion: "0.1.0"))
        let flow = PairingFlow(service: service, pollInterval: .milliseconds(300))
        let saved = Captured()
        flow.onAccepted = {
            saved.record = $0
            return true
        }
        flow.begin(invite)

        var shown: String?
        for _ in 0..<100 {
            if case .waiting(let code, _) = flow.phase {
                shown = code
                break
            }
            if case .failed(let message) = flow.phase {
                Issue.record("pairing failed: \(message)")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let code = try #require(shown, "the flow never showed the 4 digits")
        let state = try await regia.pairingState()
        #expect(state.matchCode == code, "the phone and the regia show the same number")
        #expect(state.deviceName == "Interop flusso")

        let label = RegiaHarness.uniqueLabel("FLOW")
        let deviceID = try await regia.accept(requestID: try #require(state.requestID), label: label)
        await flow.settle()
        #expect(flow.phase == .accepted(regiaName: invite.name, label: label))
        let record = try #require(saved.record)
        #expect(record.deviceID == deviceID)
        #expect(record.spkiPin == regia.spki)
        #expect(record.hosts.first == invite.hosts.first)

        // The saved record is enough to open a session and read /me.
        let endpoint = try #require(record.endpoint)
        let session = SessionClient(
            api: MobileAPIClient(endpoint: endpoint, pin: record.spkiPin), deviceID: record.deviceID, key: key)
        let me = try await session.me()
        #expect(me.assigned && me.label == label)
        #expect(ConnectionStatus(me: .success(me)) == .connected(label: label, eventName: me.event?.name ?? ""))
        RegiaHarness.evidence("app pairing flow: match code \(code) on both screens, accepted as \(label)")
    }
    @Test("the whole app: pair, «Scollega», pair again in the same run → the regia knows the new key")
    func unpairThenPairAgain() async throws {
        let regia = try RegiaHarness.fromEnvironment()
        for deviceID in try await regia.eveningLabels().keys {
            try await regia.removeFromEvening(deviceID: deviceID)
        }
        let seeds = try Seeds()
        let staging = StagingArea(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("interop-repair-\(UUID())"))
        let deps = AppDependencies.live(
            secrets: InMemorySecretStore(), store: seeds.store, staging: staging, videos: FakeVideos(),
            preferences: AppPreferences(store: InMemoryKeyValueStore()),
            device: DeviceDescription(name: "Interop ripresa", osVersion: "26.3", appVersion: "0.1.0"))
        let model = AppModel(dependencies: deps)
        await model.start(loop: false)
        defer { model.stop() }
        for round in 1...2 {
            let uri = try await regia.openPairingWindow()
            let invite = try PairingInvite(uri: uri)
            model.openScanner()
            model.scanned(uri)
            var waiting = false
            for _ in 0..<100 {
                if case .waiting = model.pairing.phase {
                    waiting = true
                    break
                }
                if case .failed(let message) = model.pairing.phase {
                    Issue.record("round \(round): pairing failed: \(message)")
                    return
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            try #require(waiting, "round \(round): the flow never showed the 4 digits")
            let state = try await regia.pairingState()
            let label = RegiaHarness.uniqueLabel("RE\(round)")
            try await regia.accept(requestID: try #require(state.requestID), label: label)
            await model.pairing.settle()
            #expect(model.pairing.phase == .accepted(regiaName: invite.name, label: label), "round \(round)")
            #expect(model.connection.label == label, "round \(round): \(model.connection)")
            if round == 1 {
                let old = try #require(model.record?.deviceID)
                await model.unpair()
                #expect(model.connection == .notPaired)
                // PROTOCOL.md § 11: the regia was told (DELETE /me): the phone
                // left the evening, its label is free, nothing kept to retry.
                #expect(model.pendingUnpairings.isEmpty, "DELETE /me answered: \(model.pendingUnpairings)")
                #expect(try await regia.eveningLabels()[old] == nil, "the old device left the evening")
                #expect(model.toast.current?.text.contains("anche in regia") == true, "\(String(describing: model.toast.current))")
            }
        }
        RegiaHarness.evidence("app: paired, «Scollega» (DELETE /me, label free), paired again; /me answers with the new key")
    }
}
