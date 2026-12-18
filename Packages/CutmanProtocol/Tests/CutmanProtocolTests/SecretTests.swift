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
        for (value, secret) in checks {
            for text in allRenderings(of: value) {
                #expect(!text.contains(secret), "\(type(of: value)): \(text)")
            }
        }
    }

    @Test("errors never carry a token or an id from the URL")
    func errorsAreClean() {
        let errors: [MobileAPIError] = [
            .api(APIError(httpStatus: 401, code: .tokenInvalid, message: "Accesso non valido: l'app si ricollega da sola.")),
            .transport(.timedOut), .invalidResponse(httpStatus: 200), .serverIdentityMismatch,
            .invalidArgument("id"),
        ]
        for error in errors {
            for text in allRenderings(of: error) + [error.localizedDescription] {
                #expect(!text.contains(Self.sessionToken))
                #expect(!text.contains("https://"))
            }
        }
    }
}
