import CutmanInteropSupport
import Foundation
import Testing

@testable import CutmanProtocol

/// The app's protocol code against the REAL regia (cutman-ai's
/// `scripts/mobile_dev_server.py`): real TLS with the server's self-signed
/// key, the real pairing, session and `/me`. Opt-in: run by
/// `scripts/mac-test.sh --interop`, skipped otherwise (the normal run stays
/// hermetic). On macOS the device key is a software P-256 key.
@Suite(
    "Interop with the real regia (macOS)", .serialized, .timeLimit(.minutes(2)),
    .enabled(if: RegiaHarness.isRequested, "set CUTMAN_INTEROP_HARNESS (scripts/mac-test.sh --interop)"))
struct InteropTests {
    let regia: RegiaHarness

    init() throws {
        regia = try RegiaHarness.fromEnvironment()
    }

    private func client(pin: String) throws -> MobileAPIClient {
        let endpoint = try #require(MobileEndpoint(host: "127.0.0.1", port: regia.lanPort))
        return MobileAPIClient(endpoint: endpoint, pin: pin)
    }

    @Test("GET /health through the pinned client: a compatible regia")
    func health() async throws {
        let health = try await client(pin: regia.spki).health()
        #expect(health.isCompatibleRegia)
        #expect(health.protocolVersions.contains(1))
    }

    @Test("pair, accept, session, /me: assigned to the evening with its label")
    func pairSessionMe() async throws {
        let key = SoftwareDeviceKey()
        let label = RegiaHarness.uniqueLabel("MAC")
        let phone = try await regia.pair(key: key, deviceName: "Interop macOS", label: label)
        #expect(phone.invite.spkiPin == regia.spki)
        #expect(phone.invite.hosts == regia.hosts)
        #expect(phone.label == label, "the poll tells the phone its label")
        #expect(phone.matchCode.count == 4 && phone.matchCode.allSatisfy(\.isNumber), "4 digits (PROTOCOL.md § 4)")

        let store = InMemorySecretStore()
        let session = SessionClient(api: phone.client, deviceID: phone.deviceID, key: key, store: store)
        let me = try await session.me()
        #expect(me.deviceID == phone.deviceID)
        #expect(me.deviceName == "Interop macOS")
        #expect(me.assigned)
        #expect(me.label == label)
        #expect(me.event?.eventID == regia.eventID)
        #expect(await session.sessionOpenings == 1)
        #expect(store.keys == [SessionClient.tokenStorageKey], "the session token is kept in the store")
        // A second call reuses the session.
        _ = try await session.me()
        #expect(await session.sessionOpenings == 1)
        #expect(try await regia.eveningLabels()[phone.deviceID] == label)
    }

    @Test("a wrong pin is refused before any request: the QR's code is not spent")
    func wrongPin() async throws {
        let invite = try PairingInvite(uri: try await regia.openPairingWindow())
        let endpoint = try #require(invite.endpoints.first)
        // The pin of another key (any 32 bytes): the regia's real key does not match.
        let wrongPin = Data(repeating: 0xA5, count: 32).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        #expect(wrongPin != regia.spki)
        let key = SoftwareDeviceKey()
        let request = PairingRequest(
            code: invite.code, deviceName: "Interop wrong pin", publicKey: key.publicKeyBase64, platform: .ios,
            osVersion: "26.3", appVersion: "0.1.0")
        await #expect(throws: MobileAPIError.serverIdentityMismatch) {
            try await MobileAPIClient(endpoint: endpoint, pin: wrongPin).startPairing(request)
        }
        await #expect(throws: MobileAPIError.serverIdentityMismatch) {
            try await MobileAPIClient(endpoint: endpoint, pin: wrongPin).health()
        }
        // Nothing reached the regia: the window's code is still unused...
        let state = try await regia.pairingState()
        #expect(state.windowOpen)
        #expect(state.windowUsed == false)
        // ...and the same code works with the right pin.
        let started = try await MobileAPIClient(endpoint: endpoint, pin: regia.spki).startPairing(request)
        #expect(started.status == .pending)
        #expect(try await regia.pairingState().matchCode == started.matchCode)
        try await regia.closePairingWindow()  // the request stays undecided: expire it
    }

    @Test("an invalid stored session: ONE new session, the call retried once")
    func invalidSessionReauth() async throws {
        let key = SoftwareDeviceKey()
        let phone = try await regia.pair(
            key: key, deviceName: "Interop stale session", label: RegiaHarness.uniqueLabel("MAC"))
        let store = InMemorySecretStore()
        // A token of the right shape that the regia never issued (as after a
        // restart of the regia, or a token from an older session).
        let stale = String(repeating: "A", count: 43)
        try store.set(stale, for: SessionClient.tokenStorageKey)
        // The session's client records every exchange (path, bearer, status),
        // so the test sees the stale token really go out and come back 401.
        let recorder = RecordingPinnedDelegate(pin: regia.spki)
        let urlSession = URLSession(
            configuration: MobileAPIClient.makeSessionConfiguration(), delegate: recorder, delegateQueue: nil)
        defer { urlSession.finishTasksAndInvalidate() }
        let recorded = MobileAPIClient(baseURL: phone.endpoint.baseURL, session: urlSession)
        let session = SessionClient(api: recorded, deviceID: phone.deviceID, key: key, store: store)

        // The stale token alone: a token the regia does not know is token_invalid.
        do {
            _ = try await phone.client.me(sessionToken: Secret(stale))
            Issue.record("a token the regia never issued was accepted")
        } catch {
            guard case .api(let api) = error else { throw error }
            #expect(api.httpStatus == 401)
            #expect(api.code == .tokenInvalid)
        }

        let me = try await session.me()
        #expect(me.deviceID == phone.deviceID)
        #expect(await session.sessionOpenings == 1, "exactly one new session")
        let saved = try #require(try store.string(for: SessionClient.tokenStorageKey))
        #expect(saved != stale, "the new token replaced the stale one")

        // Exactly: /me with the stale token -> 401, a new session, /me with the new token -> 200.
        let exchanges = recorder.exchanges
        let meCalls = exchanges.filter { $0.path.hasSuffix("/me") }
        try #require(meCalls.count == 2, "\(exchanges.map(\.summary))")
        #expect(meCalls[0].bearer == stale && meCalls[0].status == 401, "the stale token was tried first")
        #expect(meCalls[1].bearer == saved && meCalls[1].status == 200, "then the new session's token")
        #expect(
            exchanges.map(\.path).map { $0.replacingOccurrences(of: "/m/v1", with: "") }
                == ["/me", "/session/challenge", "/session", "/me"],
            "\(exchanges.map(\.summary))")
    }

    @Test("a phone the regia revoked: device_revoked, the session forgotten")
    func revoked() async throws {
        let key = SoftwareDeviceKey()
        let phone = try await regia.pair(
            key: key, deviceName: "Interop revoked", label: RegiaHarness.uniqueLabel("MAC"))
        let store = InMemorySecretStore()
        let session = SessionClient(api: phone.client, deviceID: phone.deviceID, key: key, store: store)
        #expect(try await session.me().assigned)

        try await regia.revoke(deviceID: phone.deviceID)

        do {
            _ = try await session.me()
            Issue.record("a revoked phone still reads /me")
        } catch {
            guard case .api(let api) = error else { throw error }
            #expect(api.httpStatus == 401)
            #expect(api.code == .deviceRevoked)
        }
        #expect(store.keys.isEmpty, "the session token is forgotten")
        // A new session is refused too (the challenge route checks the device).
        do {
            _ = try await phone.client.openSession(deviceID: phone.deviceID, key: key)
            Issue.record("a revoked phone opened a session")
        } catch {
            guard case .api(let api) = error else { throw error }
            #expect(api.code == .deviceRevoked)
        }
        #expect(try await regia.eveningLabels()[phone.deviceID] == nil, "out of the evening")
    }

    @Test("DELETE /me (contract v1.1): revoked at once, the label free, a repeat answers device_revoked")
    func unpairItself() async throws {
        let key = SoftwareDeviceKey()
        let label = RegiaHarness.uniqueLabel("MAC")
        let phone = try await regia.pair(key: key, deviceName: "Interop unpair", label: label)
        let session = SessionClient(api: phone.client, deviceID: phone.deviceID, key: key)
        #expect(try await session.me().label == label)
        let token = try await phone.client.openSession(deviceID: phone.deviceID, key: key).sessionToken

        let unpaired = try await phone.client.unpair(sessionToken: token)
        #expect(unpaired == Unpaired(deviceID: phone.deviceID, status: .revoked))
        #expect(try await regia.eveningLabels()[phone.deviceID] == nil, "the label is free at once")

        // § 11: a repeat (a lost answer) says device_revoked, which also means done.
        do {
            _ = try await phone.client.unpair(sessionToken: token)
            Issue.record("a repeated DELETE /me answered 2xx")
        } catch {
            guard case .api(let api) = error else { throw error }
            #expect(api.httpStatus == 401 && api.code == .deviceRevoked)
        }
        // The other session of the phone ended too, and so did the challenge.
        await #expect(throws: MobileAPIError.self) { try await session.me() }
        do {
            _ = try await phone.client.openSession(deviceID: phone.deviceID, key: key)
            Issue.record("an unpaired phone opened a session")
        } catch {
            guard case .api(let api) = error else { throw error }
            #expect(api.code == .deviceRevoked)
        }
    }

    @Test("upload routes on the real regia: 201, resume 200 with a new token, GET with either token, DELETE, refusals")
    func uploadRoutes() async throws {
        let key = SoftwareDeviceKey()
        let phone = try await regia.pair(
            key: key, deviceName: "Interop uploads", label: RegiaHarness.uniqueLabel("MAC"))
        let session = SessionClient(api: phone.client, deviceID: phone.deviceID, key: key)
        let partSize: Int64 = 8 * 1024 * 1024
        let create = UploadCreate(
            eventID: regia.eventID, recordingID: "pk1-interop-routes-\(UUID().uuidString.prefix(8))",
            originalName: "IMG_0001.MOV", size: 2 * partSize + 7, sha256: String(repeating: "ab", count: 32),
            partSize: partSize, partCount: 3)

        // 201: a new upload, nothing received yet, its own token.
        let opened = try await session.openUpload(create)
        #expect(opened.isNew)
        #expect(opened.upload.status == .receiving)
        #expect(opened.upload.receivedParts.isEmpty)
        #expect(opened.upload.partSize == partSize && opened.upload.partCount == 3)
        let uploadID = opened.upload.uploadID
        let firstToken = try #require(opened.upload.uploadToken)

        // 200: the same recording resumes the same upload with a NEW token.
        let resumed = try await session.openUpload(create)
        #expect(!resumed.isNew)
        #expect(resumed.upload.uploadID == uploadID)
        #expect(resumed.upload.status == .receiving)
        let secondToken = try #require(resumed.upload.uploadToken)
        #expect(secondToken != firstToken)

        // GET with the session and with both upload tokens (the earlier one stays valid).
        let bySession = try await session.uploadStatus(uploadID: uploadID)
        #expect(bySession.status == .receiving && bySession.receivedParts.isEmpty && bySession.partCount == 3)
        #expect(bySession.reason == nil)
        #expect(try await phone.client.uploadStatus(uploadID: uploadID, token: firstToken).status == .receiving)
        #expect(try await phone.client.uploadStatus(uploadID: uploadID, token: secondToken).status == .receiving)
        let listed = try await regia.upload(uploadID)
        #expect(listed.deviceID == phone.deviceID)
        #expect(listed.status == "receiving" && listed.finalName == nil && listed.partCount == 3)

        // DELETE: cancelled, and the same answer again.
        #expect(try await session.cancelUpload(uploadID: uploadID).status == .cancelled)
        #expect(try await session.cancelUpload(uploadID: uploadID).status == .cancelled)
        // The upload token still READS the final state after the end.
        #expect(try await phone.client.uploadStatus(uploadID: uploadID, token: firstToken).status == .cancelled)
        #expect(try await regia.upload(uploadID).status == "cancelled")
        // A cancelled upload does not block the recording: 201, a new upload.
        let again = try await session.openUpload(create)
        #expect(again.isNew && again.upload.uploadID != uploadID)
        #expect(try await session.cancelUpload(uploadID: again.upload.uploadID).status == .cancelled)

        // Refusals, each with the contract's status and code.
        func expectRefusal(
            _ status: Int, _ code: APIErrorCode, _ call: () async throws(MobileAPIError) -> Void
        ) async {
            do {
                try await call()
                Issue.record("expected \(status) \(code.rawValue), got 2xx")
            } catch {
                guard case .api(let api) = error else {
                    Issue.record("expected \(status) \(code.rawValue), got \(error)")
                    return
                }
                #expect(api.httpStatus == status && api.code == code, "\(api.httpStatus) \(api.code.rawValue)")
                #expect(api.bodyWasErrorShape && !api.message.isEmpty)
            }
        }
        await expectRefusal(404, .uploadNotFound) { () throws(MobileAPIError) in
            _ = try await session.uploadStatus(uploadID: String(repeating: "u", count: 22))
        }
        await expectRefusal(404, .uploadNotFound) { () throws(MobileAPIError) in
            _ = try await session.cancelUpload(uploadID: String(repeating: "u", count: 22))
        }
        var heic = create
        heic.recordingID += "-heic"
        heic.originalName = "IMG_0001.HEIC"
        await expectRefusal(415, .formatNotAllowed) { () throws(MobileAPIError) in _ = try await session.openUpload(heic) }
        var huge = create
        huge.recordingID += "-huge"
        huge.size = 20_000_000_001
        huge.partSize = 256 * 1024 * 1024
        huge.partCount = Int((huge.size + huge.partSize - 1) / huge.partSize)
        await expectRefusal(413, .fileTooLarge) { () throws(MobileAPIError) in _ = try await session.openUpload(huge) }
        var otherEvening = create
        otherEvening.eventID = "not-this-evening"
        await expectRefusal(409, .eventChanged) { () throws(MobileAPIError) in
            _ = try await session.openUpload(otherEvening)
        }
        var wrongCount = create
        wrongCount.partCount = 4
        await expectRefusal(422, .validationError) { () throws(MobileAPIError) in
            _ = try await session.openUpload(wrongCount)
        }
        #expect(await session.sessionOpenings == 1, "no refusal is a session problem")
    }
}

/// A pinned session delegate that also records every request of its
/// session: path, bearer token and, once finished, HTTP status (tests only).
/// `didCreateTask` is the hook URLSession calls for the async `data(for:)`
/// tasks too (their completion is not reported to the session delegate);
/// the status is read from the task afterwards.
private final class RecordingPinnedDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    // @unchecked: `tasks` is touched only under `lock`.
    struct Exchange: Sendable {
        let path: String
        let bearer: String?
        let status: Int?

        var summary: String { "\(path) \(status.map(String.init) ?? "-")" }
    }

    private let evaluator: PinnedTrustEvaluator
    private let lock = NSLock()
    private var tasks: [URLSessionTask] = []

    init(pin: String) {
        evaluator = PinnedTrustEvaluator(expectedPin: pin)
    }

    /// The requests so far, in creation order (read once they finished).
    var exchanges: [Exchange] {
        lock.withLock { tasks }.map { task in
            let request = task.originalRequest
            let authorization = request?.value(forHTTPHeaderField: "Authorization")
            let bearer = authorization.flatMap { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil }
            return Exchange(
                path: request?.url?.path ?? "", bearer: bearer,
                status: (task.response as? HTTPURLResponse)?.statusCode)
        }
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        lock.withLock { tasks.append(task) }
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let decision = evaluator.evaluate(
            authenticationMethod: challenge.protectionSpace.authenticationMethod,
            serverTrust: challenge.protectionSpace.serverTrust)
        completionHandler(decision.disposition, decision.credential)
    }
}
