import CryptoKit
import Foundation
import Testing

@testable import CutmanProtocol

@Suite("MobileAPIClient")
struct MobileAPIClientTests {
    static let sessionToken = Secret("example-session-token-000000000000000000000")
    static let uploadToken = Secret("example-upload-token-0000000000000000000000")
    static let pairingID = Secret("IOchUOj0IhECtmM6u589Xg")
    static let deviceID = "nZD7qyLolFzSogA0227i5w"
    static let uploadID = "3uLvTqFU_bQV6zczkl_1EQ"

    private func uploadRequest() throws -> UploadCreate {
        try ProtocolJSON.makeDecoder().decode(UploadCreate.self, from: TestResources.fixture("request_upload"))
    }

    // MARK: happy paths

    @Test("GET /health, no Authorization")
    func health() async throws {
        let (server, client) = StubServer.make { _ in .fixture("health") }
        let health = try await client.health()
        #expect(health.isCompatibleRegia)
        let request = try #require(server.recorded.first)
        #expect(request.method == "GET")
        #expect(request.path == "/m/v1/health")
        #expect(request.header("Authorization") == nil)
        #expect(request.header("Accept") == "application/json")
    }

    @Test("POST /pairing sends the documented body, no Authorization")
    func startPairing() async throws {
        let (server, client) = StubServer.make { _ in .fixture("pairing_started", status: 202) }
        let body = try ProtocolJSON.makeDecoder().decode(PairingRequest.self, from: TestResources.fixture("request_pairing"))
        let started = try await client.startPairing(body)
        #expect(started.matchCode == "4071")
        #expect(started.pairingID == Self.pairingID)
        #expect(started.status == .pending)
        let request = try #require(server.recorded.first)
        #expect(request.method == "POST" && request.path == "/m/v1/pairing")
        #expect(request.header("Authorization") == nil)
        #expect(request.header("Content-Type") == "application/json")
        #expect(try jsonEqual(try #require(request.body), try TestResources.fixture("request_pairing")))
    }

    @Test("GET /pairing/{pairing_id}, no Authorization")
    func pairingStatus() async throws {
        let (server, client) = StubServer.make { _ in .fixture("pairing_status_accepted") }
        let status = try await client.pairingStatus(pairingID: Self.pairingID)
        #expect(status.status == .accepted && status.deviceID == Self.deviceID)
        let request = try #require(server.recorded.first)
        #expect(request.path == "/m/v1/pairing/\(Self.pairingID.revealed)")
        #expect(request.header("Authorization") == nil)
    }

    @Test("challenge, signature and session in one call")
    func openSessionWithKey() async throws {
        let key = SoftwareDeviceKey()
        let publicKey = try P256.Signing.PublicKey(derRepresentation: key.publicKeyDER)
        let challenge = try ProtocolJSON.makeDecoder().decode(ChallengeOut.self, from: TestResources.fixture("challenge"))
        let (server, client) = StubServer.make { request in
            switch request.path {
            case "/m/v1/session/challenge":
                return .fixture("challenge")
            case "/m/v1/session":
                // The regia's check: the signature verifies over the documented message.
                guard let body = request.body,
                    let sent = try? ProtocolJSON.makeDecoder().decode(SessionRequest.self, from: body),
                    let der = Data(base64Encoded: sent.signature),
                    let signature = try? P256.Signing.ECDSASignature(derRepresentation: der),
                    let message = try? SessionMessage.build(nonceBase64: challenge.nonce, deviceID: sent.deviceID),
                    sent.challengeID == challenge.challengeID,
                    publicKey.isValidSignature(signature, for: message)
                else { return .fixture("error_signature_invalid", status: 401) }
                return .fixture("session")
            default:
                return .fixture("error_not_found", status: 404)
            }
        }
        let session = try await client.openSession(deviceID: Self.deviceID, key: key)
        #expect(session.sessionToken == Self.sessionToken)
        let requests = server.recorded
        #expect(requests.map(\.path) == ["/m/v1/session/challenge", "/m/v1/session"])
        #expect(requests.allSatisfy { $0.method == "POST" && $0.header("Authorization") == nil })
        #expect(try jsonEqual(try #require(requests[0].body), try TestResources.fixture("request_session_challenge")))
    }

    /// A fake regia that knows one paired public key and checks the session
    /// request like the server: a malformed body is `422 validation_error`,
    /// a well-formed request whose signature does not verify with the paired
    /// key over the documented message is `401 signature_invalid`.
    private func sessionRegia(paired: P256.Signing.PublicKey) throws -> (StubServer, MobileAPIClient) {
        let challenge = try ProtocolJSON.makeDecoder().decode(ChallengeOut.self, from: TestResources.fixture("challenge"))
        return StubServer.make { request in
            if request.path == "/m/v1/session/challenge" { return .fixture("challenge") }
            guard request.path == "/m/v1/session", let body = request.body,
                let sent = try? ProtocolJSON.makeDecoder().decode(SessionRequest.self, from: body),
                sent.challengeID == challenge.challengeID,
                let der = Data(base64Encoded: sent.signature),
                let signature = try? P256.Signing.ECDSASignature(derRepresentation: der),
                let message = try? SessionMessage.build(nonceBase64: challenge.nonce, deviceID: sent.deviceID)
            else { return .fixture("error_validation_error", status: 422) }
            guard paired.isValidSignature(signature, for: message) else {
                return .fixture("error_signature_invalid", status: 401)
            }
            return .fixture("session")
        }
    }

    @Test("the paired key opens a session, another key gets signature_invalid")
    func openSessionWithWrongKey() async throws {
        let paired = SoftwareDeviceKey()
        let (server, client) = try sessionRegia(paired: P256.Signing.PublicKey(derRepresentation: paired.publicKeyDER))

        // Control: the same fake regia accepts the paired key.
        let session = try await client.openSession(deviceID: Self.deviceID, key: paired)
        #expect(session.sessionToken == Self.sessionToken)

        // Another key: a well-formed request (not a 422) whose signature does not verify.
        await #expect(
            throws: MobileAPIError.api(
                APIError(
                    httpStatus: 401, code: .signatureInvalid,
                    message: "La firma del telefono non è valida: inquadra di nuovo il QR."))
        ) {
            try await client.openSession(deviceID: Self.deviceID, key: SoftwareDeviceKey())
        }
        #expect(server.recorded.map(\.path) == [
            "/m/v1/session/challenge", "/m/v1/session", "/m/v1/session/challenge", "/m/v1/session",
        ])
    }

    @Test("a malformed session request is told apart from a wrong signature")
    func malformedSessionRequest() async throws {
        let (_, client) = try sessionRegia(paired: P256.Signing.PrivateKey().publicKey)
        let request = SessionRequest(deviceID: Self.deviceID, challengeID: "wo_wQb234725M2TtDcZE2g", signature: "not base64")
        do throws(MobileAPIError) {
            _ = try await client.openSession(request)
            Issue.record("expected an error")
        } catch {
            guard case .api(let api) = error else {
                Issue.record("not an API error: \(error)")
                return
            }
            #expect(api.code == .validationError && api.httpStatus == 422)
        }
    }

    @Test("GET /me sends the session token")
    func me() async throws {
        let (server, client) = StubServer.make { _ in .fixture("me_assigned") }
        let me = try await client.me(sessionToken: Self.sessionToken)
        #expect(me.event?.eventID == "20261219-martellago")
        let request = try #require(server.recorded.first)
        #expect(request.method == "GET" && request.path == "/m/v1/me")
        #expect(request.header("Authorization") == "Bearer \(Self.sessionToken.revealed)")
    }

    @Test("DELETE /me sends the session token and no body (contract v1.1)")
    func unpair() async throws {
        let (server, client) = StubServer.make { _ in .fixture("unpaired") }
        let unpaired = try await client.unpair(sessionToken: Self.sessionToken)
        #expect(unpaired == Unpaired(deviceID: Self.deviceID, status: .revoked))
        let request = try #require(server.recorded.first)
        #expect(request.method == "DELETE" && request.path == "/m/v1/me")
        #expect(request.header("Authorization") == "Bearer \(Self.sessionToken.revealed)")
        #expect(request.body == nil || request.body?.isEmpty == true)
        #expect(request.header("Content-Type") == nil)
    }

    @Test("DELETE /me answered device_revoked: the error, as for every route (the caller says «done»)")
    func unpairRevoked() async throws {
        let (_, client) = StubServer.make { _ in .fixture("error_device_revoked", status: 401) }
        do {
            _ = try await client.unpair(sessionToken: Self.sessionToken)
            Issue.record("expected device_revoked")
        } catch {
            guard case .api(let api) = error else {
                Issue.record("not an API error: \(error)")
                return
            }
            #expect(api.code == .deviceRevoked && api.httpStatus == 401)
        }
    }

    @Test("POST /uploads: 201 is a new upload, 200 a resume")
    func openUpload() async throws {
        let (server, client) = StubServer.make { _ in .fixture("upload_created", status: 201) }
        let created = try await client.openUpload(try uploadRequest(), sessionToken: Self.sessionToken)
        #expect(created.isNew)
        #expect(created.upload.uploadToken == Self.uploadToken)
        let request = try #require(server.recorded.first)
        #expect(request.method == "POST" && request.path == "/m/v1/uploads")
        #expect(request.header("Authorization") == "Bearer \(Self.sessionToken.revealed)")
        #expect(try jsonEqual(try #require(request.body), try TestResources.fixture("request_upload")))

        let (_, resuming) = StubServer.make { _ in .fixture("upload_resumed", status: 200) }
        let resumed = try await resuming.openUpload(try uploadRequest(), sessionToken: Self.sessionToken)
        #expect(!resumed.isNew)
        #expect(resumed.upload.receivedParts == [0, 1, 2, 3, 5, 6, 9])
    }

    @Test("GET /uploads/{id} with the upload token")
    func uploadStatus() async throws {
        let (server, client) = StubServer.make { _ in .fixture("upload_status_verifying") }
        let status = try await client.uploadStatus(uploadID: Self.uploadID, token: Self.uploadToken)
        #expect(status.status == .verifying && status.reason == nil)
        let request = try #require(server.recorded.first)
        #expect(request.method == "GET" && request.path == "/m/v1/uploads/\(Self.uploadID)")
        #expect(request.header("Authorization") == "Bearer \(Self.uploadToken.revealed)")
    }

    @Test("DELETE /uploads/{id} with the session token")
    func cancelUpload() async throws {
        let (server, client) = StubServer.make { _ in .fixture("upload_cancelled") }
        let cancelled = try await client.cancelUpload(uploadID: Self.uploadID, sessionToken: Self.sessionToken)
        #expect(cancelled.status == .cancelled)
        let request = try #require(server.recorded.first)
        #expect(request.method == "DELETE" && request.path == "/m/v1/uploads/\(Self.uploadID)")
        #expect(request.header("Authorization") == "Bearer \(Self.sessionToken.revealed)")
    }

    // MARK: errors

    @Test("every documented error maps to its code, status and message", arguments: APIErrorCode.known.map(\.raw))
    func documentedErrors(raw: String) async throws {
        let entry = try #require(APIErrorCode.known.first { $0.raw == raw })
        let body = try ProtocolJSON.makeDecoder().decode(APIErrorBody.self, from: TestResources.fixture("error_\(raw)"))
        let (_, client) = StubServer.make { _ in .fixture("error_\(raw)", status: entry.httpStatus) }
        do throws(MobileAPIError) {
            _ = try await client.me(sessionToken: Self.sessionToken)
            Issue.record("expected an error")
        } catch {
            #expect(error == .api(APIError(httpStatus: entry.httpStatus, code: entry.code, message: body.message)))
            guard case .api(let api) = error else { return }
            #expect(api.bodyWasErrorShape)
            #expect(api.code.isKnown)
        }
    }

    @Test("an unknown code keeps its status for generic handling")
    func unknownCode() async throws {
        let (_, client) = StubServer.make { _ in
            .json(#"{"code":"added_later","message":"Qualcosa di nuovo."}"#, status: 409)
        }
        do throws(MobileAPIError) {
            _ = try await client.health()
            Issue.record("expected an error")
        } catch {
            guard case .api(let api) = error else {
                Issue.record("not an API error: \(error)")
                return
            }
            #expect(api.code == .unknown("added_later"))
            #expect(api.statusClass == .conflict)
            #expect(api.message == "Qualcosa di nuovo.")
        }
    }

    @Test("a non-JSON error body falls back to a generic message", arguments: [500, 502, 503, 404, 408])
    func nonJSONError(status: Int) async throws {
        let (_, client) = StubServer.make { _ in
            .success(StubReply(status: status, body: Data("<html>oops</html>".utf8), contentType: "text/html"))
        }
        await #expect(
            throws: MobileAPIError.api(
                APIError(
                    httpStatus: status, code: .unknown(""), message: APIError.genericMessage(httpStatus: status),
                    bodyWasErrorShape: false))
        ) { try await client.health() }
    }

    @Test("PROTOCOL.md § 9: the plain-text 400 of an unparseable request is handled like validation_error")
    func plainText400() async throws {
        let (_, client) = StubServer.make { _ in
            .success(StubReply(status: 400, body: Data("Bad Request".utf8), contentType: "text/plain"))
        }
        do throws(MobileAPIError) {
            _ = try await client.health()
            Issue.record("expected an error")
        } catch {
            guard case .api(let api) = error else {
                Issue.record("not an API error: \(error)")
                return
            }
            #expect(api.code == .validationError)
            #expect(api.httpStatus == 400 && api.statusClass == .clientError)
            #expect(!api.bodyWasErrorShape)
            #expect(api.message == APIError.genericMessage(httpStatus: 400))
        }
    }

    @Test("PROTOCOL.md § 7: the label is shown as the regia gave it, never rewritten")
    func labelKeptAsIs() throws {
        let json = #"{"device_id":"nZD7qyLolFzSogA0227i5w","device_name":"x","label":"ＣＡＭ１","assigned":true,"event":null}"#
        let me = try ProtocolJSON.makeDecoder().decode(MeOut.self, from: Data(json.utf8))
        #expect(me.label == "ＣＡＭ１")
    }

    @Test("a 2xx body that is not the model is an invalid response")
    func invalidSuccessBody() async throws {
        let (_, client) = StubServer.make { _ in .json(#"{"service":"cutman"}"#, status: 200) }
        await #expect(throws: MobileAPIError.invalidResponse(httpStatus: 200)) { try await client.health() }
    }

    @Test("a network failure keeps only the URLError code")
    func transport() async throws {
        let (_, client) = StubServer.make { _ in .failure(URLError(.notConnectedToInternet)) }
        await #expect(throws: MobileAPIError.transport(.notConnectedToInternet)) {
            try await client.pairingStatus(pairingID: Self.pairingID)
        }
    }

    @Test("ids and tokens that cannot go on the wire are refused before sending")
    func invalidArguments() async throws {
        let (server, client) = StubServer.make { _ in .fixture("health") }
        await #expect(throws: MobileAPIError.invalidArgument("id")) {
            try await client.pairingStatus(pairingID: Secret("../../health"))
        }
        await #expect(throws: MobileAPIError.invalidArgument("id")) {
            try await client.uploadStatus(uploadID: "3uLvTqFU_bQV6zczkl_1E?", token: Self.uploadToken)
        }
        await #expect(throws: MobileAPIError.invalidArgument("id")) {
            try await client.cancelUpload(uploadID: "", sessionToken: Self.sessionToken)
        }
        await #expect(throws: MobileAPIError.invalidArgument("token")) {
            try await client.me(sessionToken: Secret("a\r\nX-Injected: 1"))
        }
        await #expect(throws: MobileAPIError.invalidArgument("token")) {
            try await client.me(sessionToken: Secret(""))
        }
        #expect(server.recorded.isEmpty)
    }

    @Test("part uploads are not part of the foreground client")
    func noPartUploads() {
        let client = MobileAPIClient(baseURL: URL(string: "https://10.0.0.1:8711/m/v1")!, session: .shared)
        #expect(throws: MobileAPIError.invalidArgument("part uploads belong to the background session")) {
            try client.makeRequest(.putPart, pathID: Self.uploadID, bearer: Self.uploadToken)
        }
    }

    @Test("the pinned session: Wi-Fi only, no cache, no cookies, TLS 1.2+")
    func sessionConfiguration() {
        let configuration = MobileAPIClient.makeSessionConfiguration()
        #expect(!configuration.allowsCellularAccess)
        #expect(!configuration.waitsForConnectivity)
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.tlsMinimumSupportedProtocolVersion == .TLSv12)
        #expect(configuration.httpMaximumConnectionsPerHost == 2, "far below the regia's 16 per address")
    }

    @Test("a pinned client points at the endpoint's base URL")
    func pinnedClient() throws {
        let endpoint = try #require(MobileEndpoint(host: "192.168.1.10", port: 8711))
        let client = MobileAPIClient(endpoint: endpoint, pin: "B9XlUiDXj-yn2GsyIgPaf3Acqd8gpTNeEE2mBhDSg8A")
        #expect(client.baseURL.absoluteString == "https://192.168.1.10:8711/m/v1")
        let request = try client.makeRequest(.uploadStatus, pathID: Self.uploadID, bearer: Self.uploadToken)
        #expect(request.url?.absoluteString == "https://192.168.1.10:8711/m/v1/uploads/\(Self.uploadID)")
    }
}
