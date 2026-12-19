import CryptoKit
import Foundation
import Testing

@testable import CutmanProtocol

/// A fake regia with sessions: each `POST /session` (with a valid signature)
/// issues a new token, `token-1`, `token-2`…; `/me` answers what `meReply`
/// says for the token it receives.
private final class SessionRegia: @unchecked Sendable {
    // @unchecked: every mutable field is touched only under `lock`.
    private let lock = NSLock()
    private var issued = 0
    private var meRule: @Sendable (String) -> (Int, String) = { _ in (200, "me_assigned") }
    /// Replies given first, in order, per path (then the normal ones).
    private var queued: [String: [Result<StubReply, URLError>]] = [:]
    let paired = SoftwareDeviceKey()

    func queue(_ path: String, _ replies: [Result<StubReply, URLError>]) {
        lock.withLock { queued["/m/v1" + path, default: []] += replies }
    }

    static func token(_ n: Int) -> String {
        let base = "token-\(n)-"
        return base + String(repeating: "x", count: 43 - base.count)
    }

    func setMeRule(_ rule: @escaping @Sendable (String) -> (Int, String)) {
        lock.withLock { meRule = rule }
    }

    var sessionsIssued: Int { lock.withLock { issued } }

    func handle(_ request: RecordedRequest) -> Result<StubReply, URLError> {
        let early: Result<StubReply, URLError>? = lock.withLock {
            guard var replies = queued[request.path], !replies.isEmpty else { return nil }
            let first = replies.removeFirst()
            queued[request.path] = replies
            return first
        }
        if let early { return early }
        switch request.path {
        case "/m/v1/session/challenge":
            return .fixture("challenge")
        case "/m/v1/session":
            guard let body = request.body,
                let sent = try? ProtocolJSON.makeDecoder().decode(SessionRequest.self, from: body),
                let der = Data(base64Encoded: sent.signature),
                let signature = try? P256.Signing.ECDSASignature(derRepresentation: der),
                let message = try? SessionMessage.build(
                    nonceBase64: "H7tKgLjXY7vhGONeCsVlLynttRnQyKzqDoW0ahO6DWI=", deviceID: sent.deviceID),
                let key = try? P256.Signing.PublicKey(derRepresentation: paired.publicKeyDER),
                key.isValidSignature(signature, for: message)
            else { return .fixture("error_signature_invalid", status: 401) }
            let n = lock.withLock {
                issued += 1
                return issued
            }
            return .json(#"{"session_token":"\#(Self.token(n))","expires_at":"2026-12-20T12:00:00Z"}"#, status: 200)
        case "/m/v1/me":
            let bearer = String((request.header("Authorization") ?? "").dropFirst("Bearer ".count))
            let (status, fixture) = lock.withLock { meRule }(bearer)
            return .fixture(fixture, status: status)
        default:
            return .fixture("error_not_found", status: 404)
        }
    }
}

@Suite("SessionClient: one silent re-auth, never a loop")
struct SessionClientTests {
    static let deviceID = "nZD7qyLolFzSogA0227i5w"

    private func make(store: (any SecretStore)? = nil, sleeps: SleepLog = SleepLog()) -> (
        SessionRegia, StubServer, SessionClient
    ) {
        let regia = SessionRegia()
        let (server, api) = StubServer.make { regia.handle($0) }
        return (
            regia, server,
            SessionClient(
                api: api, deviceID: Self.deviceID, key: regia.paired, store: store, busyRetryDelay: .seconds(3),
                sleep: { sleeps.record($0) })
        )
    }

    private func paths(_ server: StubServer) -> [String] {
        server.recorded.map { $0.path.replacingOccurrences(of: "/m/v1", with: "") }
    }

    @Test("the first call opens a session, the next ones reuse it")
    func opensOnce() async throws {
        let store = InMemorySecretStore()
        let (_, server, client) = make(store: store)
        _ = try await client.me()
        _ = try await client.me()
        #expect(paths(server) == ["/session/challenge", "/session", "/me", "/me"])
        #expect(server.recorded[2].header("Authorization") == "Bearer \(SessionRegia.token(1))")
        #expect(try store.string(for: SessionClient.tokenStorageKey) == SessionRegia.token(1))
    }

    @Test(
        "token_invalid or session_expired: one new session, one retry",
        arguments: [(401, "error_token_invalid"), (401, "error_session_expired")])
    func reauthenticatesOnce(status: Int, fixture: String) async throws {
        let (regia, server, client) = make()
        regia.setMeRule { token in token == SessionRegia.token(1) ? (status, fixture) : (200, "me_assigned") }
        let me = try await client.me()
        #expect(me.label == "CAM2")
        #expect(paths(server) == ["/session/challenge", "/session", "/me", "/session/challenge", "/session", "/me"])
        #expect(server.recorded.last?.header("Authorization") == "Bearer \(SessionRegia.token(2))")
        #expect(await client.sessionOpenings == 2)
    }

    @Test("a second refusal is returned, not retried again")
    func neverLoops() async throws {
        let (regia, server, client) = make()
        regia.setMeRule { _ in (401, "error_session_expired") }
        await #expect(
            throws: MobileAPIError.api(
                APIError(
                    httpStatus: 401, code: .sessionExpired,
                    message: "La sessione è scaduta: l'app ne apre una nuova da sola."))
        ) { try await client.me() }
        #expect(paths(server) == ["/session/challenge", "/session", "/me", "/session/challenge", "/session", "/me"])
        #expect(regia.sessionsIssued == 2)
    }

    @Test("DELETE /me: opens a session first; token_invalid gets one new session and the call again (§ 11)")
    func unpairOpensSession() async throws {
        let (regia, server, client) = make()
        regia.queue("/me", [.fixture("error_token_invalid", status: 401), .fixture("unpaired")])
        let unpaired = try await client.unpair()
        #expect(unpaired.status == .revoked)
        #expect(paths(server) == ["/session/challenge", "/session", "/me", "/session/challenge", "/session", "/me"])
        #expect(server.recorded[2].method == "DELETE" && server.recorded[5].method == "DELETE")
        #expect(server.recorded[5].header("Authorization") == "Bearer \(SessionRegia.token(2))")
    }

    @Test("DELETE /me answered device_revoked: returned, and the session forgotten")
    func unpairRevoked() async throws {
        let store = InMemorySecretStore()
        let (regia, _, client) = make(store: store)
        regia.queue("/me", [.fixture("error_device_revoked", status: 401)])
        do {
            _ = try await client.unpair()
            Issue.record("expected device_revoked")
        } catch {
            guard case .api(let api) = error else {
                Issue.record("not an API error: \(error)")
                return
            }
            #expect(api.code == .deviceRevoked)
        }
        #expect(try store.string(for: SessionClient.tokenStorageKey) == nil)
    }

    @Test("a stored token is used first, and replaced when refused")
    func storedToken() async throws {
        let store = InMemorySecretStore()
        try store.set("stale-token-from-yesterday-xxxxxxxxxxxxxxxx", for: SessionClient.tokenStorageKey)
        let (regia, server, client) = make(store: store)
        regia.setMeRule { token in token.hasPrefix("stale") ? (401, "error_token_invalid") : (200, "me_assigned") }
        _ = try await client.me()
        #expect(paths(server) == ["/me", "/session/challenge", "/session", "/me"])
        #expect(try store.string(for: SessionClient.tokenStorageKey) == SessionRegia.token(1))
    }

    @Test(
        "device revoked or unknown: no retry, the session is forgotten",
        arguments: [(401, "error_device_revoked"), (401, "error_device_unknown")])
    func deviceGone(status: Int, fixture: String) async throws {
        let store = InMemorySecretStore()
        let (regia, server, client) = make(store: store)
        regia.setMeRule { _ in (status, fixture) }
        do throws(MobileAPIError) {
            _ = try await client.me()
            Issue.record("expected an error")
        } catch {
            guard case .api(let api) = error else {
                Issue.record("not an API error: \(error)")
                return
            }
            #expect(api.code == .deviceRevoked || api.code == .deviceUnknown)
        }
        #expect(paths(server) == ["/session/challenge", "/session", "/me"])
        #expect(try store.data(for: SessionClient.tokenStorageKey) == nil)
    }

    @Test("a failing session opening is returned, not retried")
    func openingFails() async throws {
        let regia = SessionRegia()
        let (server, api) = StubServer.make { regia.handle($0) }
        // Not the paired key: POST /session answers signature_invalid.
        let client = SessionClient(api: api, deviceID: Self.deviceID, key: SoftwareDeviceKey())
        await #expect(throws: MobileAPIError.self) { try await client.me() }
        #expect(paths(server) == ["/session/challenge", "/session"])
    }

    @Test("calls refused together share one new session")
    func sharedReauth() async throws {
        let (regia, _, client) = make()
        _ = try await client.me()  // session 1
        regia.setMeRule { token in token == SessionRegia.token(1) ? (401, "error_token_invalid") : (200, "me_assigned") }
        async let a = client.me()
        async let b = client.me()
        async let c = client.me()
        _ = try await (a, b, c)
        #expect(regia.sessionsIssued == 2)
    }

    @Test("503 server_busy: one delayed retry, after the busy delay")
    func busyOnce() async throws {
        let sleeps = SleepLog()
        let (regia, server, client) = make(sleeps: sleeps)
        regia.queue("/me", [.fixture("error_server_busy", status: 503)])
        let me = try await client.me()
        #expect(me.label == "CAM2")
        #expect(paths(server) == ["/session/challenge", "/session", "/me", "/me"])
        #expect(sleeps.waits == [.seconds(3)], "the retry waited the busy delay")
    }

    @Test("503 server_busy twice: the second is returned, never a loop")
    func busyTwice() async throws {
        let (regia, server, client) = make()
        regia.queue("/me", [.fixture("error_server_busy", status: 503), .fixture("error_server_busy", status: 503)])
        do throws(MobileAPIError) {
            _ = try await client.me()
            Issue.record("expected an error")
        } catch {
            guard case .api(let api) = error else {
                Issue.record("not an API error: \(error)")
                return
            }
            #expect(api.code == .serverBusy && api.httpStatus == 503)
        }
        #expect(paths(server) == ["/session/challenge", "/session", "/me", "/me"])
        // The session is kept: the next call goes straight to /me.
        _ = try await client.me()
        #expect(paths(server).last == "/me" && regia.sessionsIssued == 1)
    }

    @Test("server_busy while opening the session: the whole opening is retried once")
    func busyWhileOpening() async throws {
        let sleeps = SleepLog()
        let (regia, server, client) = make(sleeps: sleeps)
        regia.queue("/session/challenge", [.fixture("error_server_busy", status: 503)])
        _ = try await client.me()
        #expect(paths(server) == ["/session/challenge", "/session/challenge", "/session", "/me"])
        #expect(sleeps.waits == [.seconds(3)])
    }

    @Test("a connection the regia closed while idle: retried once at once")
    func idleConnectionClosed() async throws {
        let (regia, server, client) = make()
        regia.queue("/me", [.failure(URLError(.networkConnectionLost))])
        _ = try await client.me()
        #expect(paths(server) == ["/session/challenge", "/session", "/me", "/me"])
    }

    @Test("challenge_expired: one new challenge, signed at once; a second one is returned")
    func challengeExpired() async throws {
        let (regia, server, client) = make()
        regia.queue("/session", [.fixture("error_challenge_expired", status: 401)])
        _ = try await client.me()
        #expect(paths(server) == ["/session/challenge", "/session", "/session/challenge", "/session", "/me"])

        let (other, otherServer, otherClient) = make()
        other.queue(
            "/session",
            [.fixture("error_challenge_expired", status: 401), .fixture("error_challenge_expired", status: 401)])
        await #expect(throws: MobileAPIError.self) { try await otherClient.me() }
        #expect(paths(otherServer) == ["/session/challenge", "/session", "/session/challenge", "/session"])
    }

    @Test("the challenge_id is opaque: sent back exactly as it came")
    func opaqueChallengeID() async throws {
        let (regia, server, client) = make()
        let odd = "op.aque~ID/not-22+chars=="
        regia.queue(
            "/session/challenge",
            [
                .json(
                    #"{"challenge_id":"\#(odd)","nonce":"H7tKgLjXY7vhGONeCsVlLynttRnQyKzqDoW0ahO6DWI=","expires_at":"2026-12-20T12:00:00Z"}"#,
                    status: 200)
            ])
        _ = try await client.me()
        let body = try #require(server.recorded.first { $0.path == "/m/v1/session" }?.body)
        #expect(try ProtocolJSON.makeDecoder().decode(SessionRequest.self, from: body).challengeID == odd)
    }

    @Test("other errors are returned as they are, the session kept")
    func otherErrors() async throws {
        let (regia, server, client) = make()
        regia.setMeRule { _ in (500, "error_internal_error") }
        await #expect(throws: MobileAPIError.self) { try await client.me() }
        regia.setMeRule { _ in (200, "me_assigned") }
        _ = try await client.me()
        #expect(paths(server) == ["/session/challenge", "/session", "/me", "/me"])
    }

    @Test("one slot per pairing: two regie in one store never read each other's token")
    func tokenSlots() async throws {
        let keyA = SessionClient.tokenStorageKey(deviceID: Self.deviceID, pin: String(repeating: "A", count: 43))
        let keyB = SessionClient.tokenStorageKey(deviceID: Self.deviceID, pin: String(repeating: "B", count: 43))
        let otherDevice = SessionClient.tokenStorageKey(deviceID: "other", pin: String(repeating: "A", count: 43))
        #expect(keyA != keyB && keyA != otherDevice && keyA.hasPrefix(SessionClient.tokenStorageKey + "."))
        #expect(!keyA.contains(Self.deviceID), "no identifier in clear")

        let store = InMemorySecretStore()
        try store.set("token-of-regia-B-xxxxxxxxxxxxxxxxxxxxxxxxxx", for: keyB)
        let regiaA = SessionRegia()
        let (serverA, apiA) = StubServer.make { regiaA.handle($0) }
        let clientA = SessionClient(api: apiA, deviceID: Self.deviceID, key: regiaA.paired, store: store, tokenKey: keyA)
        _ = try await clientA.me()
        #expect(
            serverA.recorded.allSatisfy { !($0.header("Authorization") ?? "").contains("regia-B") },
            "B's token never goes to A")
        #expect(try store.string(for: keyA) == SessionRegia.token(1))
        #expect(try store.string(for: keyB) == "token-of-regia-B-xxxxxxxxxxxxxxxxxxxxxxxxxx", "B's slot untouched")
    }

    @Test("a closed client makes no call and never touches the store again")
    func closed() async throws {
        let store = InMemorySecretStore()
        let (regia, server, client) = make(store: store)
        _ = try await client.me()
        let before = server.recorded.count
        await client.close()
        try store.set("token-of-the-next-pairing-xxxxxxxxxxxxxxxxx", for: SessionClient.tokenStorageKey)
        regia.setMeRule { _ in (401, "error_token_invalid") }
        await #expect(throws: MobileAPIError.transport(.cancelled)) { try await client.me() }
        await #expect(throws: MobileAPIError.transport(.cancelled)) { try await client.cancelUpload(uploadID: "U" + String(repeating: "a", count: 21)) }
        #expect(server.recorded.count == before, "no request at all")
        #expect(try store.string(for: SessionClient.tokenStorageKey) == "token-of-the-next-pairing-xxxxxxxxxxxxxxxxx")
        #expect(await client.isClosed)
    }

    @Test("a detached client keeps its token in memory but no longer writes the store")
    func detached() async throws {
        let store = InMemorySecretStore()
        let (regia, server, client) = make(store: store)
        _ = try await client.me()
        await client.detachStore()
        try store.delete(SessionClient.tokenStorageKey)
        _ = try await client.me()
        #expect(server.recorded.last?.header("Authorization") == "Bearer \(SessionRegia.token(1))")
        regia.setMeRule { token in token == SessionRegia.token(1) ? (401, "error_token_invalid") : (200, "me_assigned") }
        _ = try await client.me()
        #expect(try store.string(for: SessionClient.tokenStorageKey) == nil, "the new token is not written")
    }
}

/// The waits a `SessionClient` asked for (none really slept).
final class SleepLog: @unchecked Sendable {
    // @unchecked: `recorded` is touched only under `lock`.
    private let lock = NSLock()
    private var recorded: [Duration] = []

    var waits: [Duration] { lock.withLock { recorded } }

    func record(_ delay: Duration) {
        lock.withLock { recorded.append(delay) }
    }
}
