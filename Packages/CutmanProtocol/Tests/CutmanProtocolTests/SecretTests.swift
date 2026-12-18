import Foundation
import Testing

@testable import CutmanProtocol

@Suite("Secrets never print")
struct SecretTests {
    static let sessionToken = "example-session-token-000000000000000000000"
    static let uploadToken = "example-upload-token-0000000000000000000000"

    @Test("a Secret is redacted in every rendering, also inside other values")
    func redacted() {
        let secret = Secret("top-secret-value")
        for text in allRenderings(of: secret) + allRenderings(of: [secret]) + allRenderings(of: (1, secret)) {
            #expect(!text.contains("top-secret-value"), "\(text)")
        }
        #expect(secret.description == "<redacted>")
        #expect(secret.revealed == "top-secret-value")
    }

    @Test("a Secret is a plain JSON string on the wire")
    func wireFormat() throws {
        let data = try ProtocolJSON.makeEncoder().encode(["t": Secret("abc")])
        #expect(String(decoding: data, as: UTF8.self) == #"{"t":"abc"}"#)
        #expect(try ProtocolJSON.makeDecoder().decode([String: Secret].self, from: data)["t"]?.revealed == "abc")
    }

    @Test("decoded models with tokens never print them")
    func modelsAreRedacted() throws {
        let decoder = ProtocolJSON.makeDecoder()
        let session = try decoder.decode(SessionOut.self, from: TestResources.fixture("session"))
        let created = try decoder.decode(UploadOpened.self, from: TestResources.fixture("upload_created"))
        let started = try decoder.decode(PairingStarted.self, from: TestResources.fixture("pairing_started"))
        let request = try decoder.decode(PairingRequest.self, from: TestResources.fixture("request_pairing"))
        #expect(session.sessionToken.revealed == Self.sessionToken)
        #expect(created.uploadToken?.revealed == Self.uploadToken)

        let checks: [(Any, String)] = [
            (session, Self.sessionToken),
            (created, Self.uploadToken),
            (UploadOpenResult(upload: created, isNew: true), Self.uploadToken),
            (started, "IOchUOj0IhECtmM6u589Xg"),
            (request, "MvTGRHnB3KENZUU3IDGY9w"),
        ]
        // PairingRequest also keeps its public key out of every rendering, dump included.
        for text in allRenderings(of: request) {
            #expect(!text.contains(request.publicKey), "\(text)")
            #expect(text.contains("iPhone di Marco"))
        }
        for (value, secret) in checks {
            for text in allRenderings(of: value) {
                #expect(!text.contains(secret), "\(type(of: value)): \(text)")
            }
        }
    }

    /// Real failing calls, each made with a token and/or an id in the URL:
    /// none of them may show up in the error the caller gets.
    @Test("errors of real calls never carry a token, an id or the URL")
    func errorsAreClean() async throws {
        let pairingID = Secret("IOchUOj0IhECtmM6u589Xg")
        let uploadID = "3uLvTqFU_bQV6zczkl_1EQ"
        let (server, client) = StubServer.make { request in
            switch (request.method, request.path) {
            case ("GET", "/m/v1/pairing/\(pairingID.revealed)"): .failure(URLError(.timedOut))
            case ("GET", "/m/v1/me"): .fixture("error_token_invalid", status: 401)
            case ("GET", "/m/v1/uploads/\(uploadID)"): .fixture("error_upload_not_found", status: 404)
            case ("DELETE", "/m/v1/uploads/\(uploadID)"): .json("not json", status: 200)
            default: .json("<html>proxy</html>", status: 502)
            }
        }
        var errors: [MobileAPIError] = []
        func collect<T>(_ call: () async throws(MobileAPIError) -> T) async {
            do throws(MobileAPIError) {
                _ = try await call()
                Issue.record("expected an error")
            } catch {
                errors.append(error)
            }
        }
        await collect { () async throws(MobileAPIError) in try await client.pairingStatus(pairingID: pairingID) }
        await collect { () async throws(MobileAPIError) in try await client.me(sessionToken: Secret(Self.sessionToken)) }
        await collect { () async throws(MobileAPIError) in
            try await client.uploadStatus(uploadID: uploadID, token: Secret(Self.uploadToken))
        }
        await collect { () async throws(MobileAPIError) in
            try await client.cancelUpload(uploadID: uploadID, sessionToken: Secret(Self.sessionToken))
        }
        await collect { () async throws(MobileAPIError) in try await client.health() }

        // The calls really went out with the secrets on the wire...
        let sent = server.recorded
        #expect(sent.count == 5)
        #expect(sent.contains { $0.header("Authorization") == "Bearer \(Self.sessionToken)" })
        #expect(sent.contains { $0.header("Authorization") == "Bearer \(Self.uploadToken)" })
        // ...and failed in the expected ways.
        #expect(errors.first == .transport(.timedOut))
        #expect(errors.contains { if case .api(let e) = $0 { e.code == .tokenInvalid } else { false } })
        #expect(errors.contains(.invalidResponse(httpStatus: 200)))

        let forbidden = [Self.sessionToken, Self.uploadToken, pairingID.revealed, uploadID, "https://", server.host]
        for error in errors {
            for text in allRenderings(of: error) + [error.localizedDescription, "\(error as any Error)"] {
                for secret in forbidden {
                    #expect(!text.contains(secret), "\(secret) in \(text)")
                }
            }
        }
    }
}
