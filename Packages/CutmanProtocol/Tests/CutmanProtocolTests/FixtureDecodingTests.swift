import Foundation
import Testing

@testable import CutmanProtocol

/// One model per fixture of the server's contract (`Contract/fixtures`).
///
/// The table is exhaustive and exact: a fixture the server adds without an
/// entry here FAILS the suite, so the app cannot silently lag the contract.
enum FixtureTable {
    /// Decodes a fixture into its model and encodes the model back.
    struct Kind: Sendable {
        let typeName: String
        let roundTrip: @Sendable (Data) throws -> Data
    }

    static func kind<T: Codable & Sendable>(_ type: T.Type) -> Kind {
        Kind(typeName: String(describing: type)) { data in
            let value = try ProtocolJSON.makeDecoder().decode(T.self, from: data)
            return try ProtocolJSON.makeEncoder().encode(value)
        }
    }

    static let errorCodes: [String] = APIErrorCode.known.map(\.raw)

    static let table: [String: Kind] = {
        var table: [String: Kind] = [
            "challenge.json": kind(ChallengeOut.self),
            "health.json": kind(HealthOut.self),
            "me_assigned.json": kind(MeOut.self),
            "me_no_event.json": kind(MeOut.self),
            "me_not_assigned.json": kind(MeOut.self),
            "pairing_started.json": kind(PairingStarted.self),
            "pairing_status_accepted.json": kind(PairingStatusOut.self),
            "pairing_status_accepted_no_label.json": kind(PairingStatusOut.self),
            "pairing_status_expired.json": kind(PairingStatusOut.self),
            "pairing_status_pending.json": kind(PairingStatusOut.self),
            "pairing_status_rejected.json": kind(PairingStatusOut.self),
            "part_received.json": kind(PartReceived.self),
            "part_received_last.json": kind(PartReceived.self),
            "request_pairing.json": kind(PairingRequest.self),
            "request_session.json": kind(SessionRequest.self),
            "request_session_challenge.json": kind(ChallengeRequest.self),
            "request_upload.json": kind(UploadCreate.self),
            "session.json": kind(SessionOut.self),
            "unpaired.json": kind(Unpaired.self),
            "upload_already_delivered.json": kind(UploadOpened.self),
            "upload_cancelled.json": kind(UploadCancelled.self),
            "upload_created.json": kind(UploadOpened.self),
            "upload_resumed.json": kind(UploadOpened.self),
            "upload_verifying.json": kind(UploadOpened.self),
            "upload_status_cancelled.json": kind(UploadStatusOut.self),
            "upload_status_delivered.json": kind(UploadStatusOut.self),
            "upload_status_failed.json": kind(UploadStatusOut.self),
            "upload_status_receiving.json": kind(UploadStatusOut.self),
            "upload_status_verifying.json": kind(UploadStatusOut.self),
        ]
        // One error fixture per code this build knows: error_<code>.json.
        for code in errorCodes {
            table["error_\(code).json"] = kind(APIErrorBody.self)
        }
        return table
    }()
}

@Suite("Contract fixtures")
struct FixtureDecodingTests {
    @Test("every fixture has a model, and every model entry has a fixture")
    func tableMatchesTheFixtures() throws {
        let files = Set(try TestResources.fixtureNames())
        #expect(!files.isEmpty)
        let mapped = Set(FixtureTable.table.keys)
        let unmapped = files.subtracting(mapped).sorted()
        let stale = mapped.subtracting(files).sorted()
        #expect(unmapped.isEmpty, "fixtures without a Swift model: \(unmapped)")
        #expect(stale.isEmpty, "entries without a fixture (contract changed?): \(stale)")
    }

    @Test("every fixture decodes and re-encodes to the same JSON", arguments: FixtureTable.table.keys.sorted())
    func roundTrip(name: String) throws {
        let kind = try #require(FixtureTable.table[name])
        let original = try TestResources.fixture(name)
        let encoded = try kind.roundTrip(original)
        #expect(
            try jsonEqual(original, encoded),
            "\(name) as \(kind.typeName): \(String(decoding: encoded, as: UTF8.self))")
    }

    @Test("every error fixture carries a known code, the one in its file name")
    func errorFixturesHaveKnownCodes() throws {
        for name in try TestResources.fixtureNames() where name.hasPrefix("error_") {
            let body = try ProtocolJSON.makeDecoder().decode(APIErrorBody.self, from: TestResources.fixture(name))
            #expect(body.code.isKnown, "\(name): unknown code \(body.code.rawValue)")
            #expect("error_\(body.code.rawValue).json" == name)
            #expect(!body.message.isEmpty)
        }
    }

    /// The Italian on the screen is the one the regia has always sent: a
    /// sentence changed on one side only is found here.
    @Test("our sentence for every code is the regia's, word for word; an unknown code has none")
    func sentences() throws {
        for entry in APIErrorCode.known {
            let fixture = try TestResources.fixture("error_\(entry.raw)")
            let body = try ProtocolJSON.makeDecoder().decode(APIErrorBody.self, from: fixture)
            #expect(entry.code.sentence == body.message, "\(entry.raw)")
        }
        #expect(APIErrorCode.unknown("added_later").sentence == nil)
    }

    @Test("what an error shows: our sentence, the regia's for an unknown code, the generic one without a body")
    func shownSentence() {
        let known = APIError(httpStatus: 422, code: .validationError, message: "x")
        #expect(known.sentence == "Richiesta non valida: aggiorna l'app.")
        #expect(APIError(httpStatus: 409, code: .unknown("added_later"), message: "x").sentence == "x")
        let page = APIError.from(httpStatus: 400, body: Data("Bad Request".utf8))
        #expect(page.code == .validationError && page.sentence == APIError.genericMessage(httpStatus: 400))
    }

    @Test("times decode as UTC whole seconds")
    func times() throws {
        let challenge = try ProtocolJSON.makeDecoder().decode(
            ChallengeOut.self, from: TestResources.fixture("challenge"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let expected = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 20, minute: 1, second: 0)))
        #expect(challenge.expiresAt == expected)
        let encoded = try ProtocolJSON.makeEncoder().encode(challenge)
        #expect(String(decoding: encoded, as: UTF8.self).contains("\"expires_at\":\"2026-12-19T20:01:00Z\""))
    }

    @Test("typed values of the fixtures")
    func typedValues() throws {
        let decoder = ProtocolJSON.makeDecoder()
        let health = try decoder.decode(HealthOut.self, from: TestResources.fixture("health"))
        #expect(health.isCompatibleRegia)

        let accepted = try decoder.decode(PairingStatusOut.self, from: TestResources.fixture("pairing_status_accepted"))
        #expect(accepted.status == .accepted)
        #expect(accepted.deviceID == "nZD7qyLolFzSogA0227i5w")
        #expect(accepted.label == "CAM2")

        let noEvent = try decoder.decode(MeOut.self, from: TestResources.fixture("me_no_event"))
        #expect(noEvent.event == nil && noEvent.label == nil && !noEvent.assigned)

        let delivered = try decoder.decode(UploadOpened.self, from: TestResources.fixture("upload_already_delivered"))
        #expect(delivered.uploadToken == nil && delivered.status == .delivered)
        #expect(delivered.receivedParts == Array(0..<28))

        let failed = try decoder.decode(UploadStatusOut.self, from: TestResources.fixture("upload_status_failed"))
        #expect(failed.status == .failed && failed.status.isFinal)
        #expect(failed.reason == .checksumMismatch)

        let unpaired = try decoder.decode(Unpaired.self, from: TestResources.fixture("unpaired"))
        #expect(unpaired.deviceID == "nZD7qyLolFzSogA0227i5w" && unpaired.status == .revoked)

        let upload = try decoder.decode(UploadCreate.self, from: TestResources.fixture("request_upload"))
        #expect(upload.size == 1_873_412_096)
        #expect(Int64(upload.partCount) == (upload.size + upload.partSize - 1) / upload.partSize)
    }

    @Test("a missing nullable key fails: the server always sends it")
    func missingNullableKeyFails() throws {
        var object = try TestResources.fixtureObject("pairing_status_pending")
        object.removeValue(forKey: "label")
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) {
            try ProtocolJSON.makeDecoder().decode(PairingStatusOut.self, from: data)
        }

        var me = try TestResources.fixtureObject("me_no_event")
        me.removeValue(forKey: "event")
        #expect(throws: DecodingError.self) {
            try ProtocolJSON.makeDecoder().decode(MeOut.self, from: JSONSerialization.data(withJSONObject: me))
        }
    }

    @Test("nil encodes as an explicit null")
    func nilEncodesAsNull() throws {
        let status = PairingStatusOut(status: .pending, deviceID: nil, label: nil)
        let object = try #require(
            try JSONSerialization.jsonObject(with: ProtocolJSON.makeEncoder().encode(status)) as? [String: Any])
        #expect(object["device_id"] is NSNull)
        #expect(object["label"] is NSNull)
    }

    @Test("an unknown response key is ignored (responses may grow in v1)")
    func unknownKeysAreIgnored() throws {
        var object = try TestResources.fixtureObject("me_assigned")
        object["added_in_a_later_server"] = ["x": 1]
        let me = try ProtocolJSON.makeDecoder().decode(MeOut.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(me.label == "CAM2")
    }

    @Test("an unknown status value is refused")
    func unknownStatusIsRefused() throws {
        var unpaired = try TestResources.fixtureObject("unpaired")
        unpaired["status"] = "pending"
        #expect(throws: DecodingError.self) {
            try ProtocolJSON.makeDecoder().decode(Unpaired.self, from: JSONSerialization.data(withJSONObject: unpaired))
        }

        var object = try TestResources.fixtureObject("upload_status_receiving")
        object["status"] = "paused"
        #expect(throws: DecodingError.self) {
            try ProtocolJSON.makeDecoder().decode(
                UploadStatusOut.self, from: JSONSerialization.data(withJSONObject: object))
        }
    }

    @Test("the status enums are exactly openapi.json's")
    func enumsMatchOpenAPI() throws {
        let schemas = try #require((try TestResources.openAPI()["components"] as? [String: Any])?["schemas"] as? [String: Any])
        func values(_ schema: String, _ property: String) throws -> Set<String> {
            let props = try #require((schemas[schema] as? [String: Any])?["properties"] as? [String: Any])
            let field = try #require(props[property] as? [String: Any])
            if let constant = field["const"] as? String { return [constant] }
            return Set(try #require(field["enum"] as? [String]))
        }
        #expect(try values("PairingStatusOut", "status") == Set(PairingStatus.allCases.map(\.rawValue)))
        #expect(try values("UploadStatusOut", "status") == Set(UploadStatus.allCases.map(\.rawValue)))
        #expect(try values("PartReceived", "status") == Set(UploadStatus.allCases.map(\.rawValue)))
        #expect(try values("PairingRequest", "platform") == Set(DevicePlatform.allCases.map(\.rawValue)))
        #expect(try values("UploadOpened", "status").isSubset(of: Set(UploadStatus.allCases.map(\.rawValue))))
        #expect(try values("PairingStarted", "status") == ["pending"])
        #expect(try values("UploadCancelled", "status") == ["cancelled"])
        #expect(try values("Unpaired", "status") == Set(UnpairStatus.allCases.map(\.rawValue)))
        #expect(try values("HealthOut", "service") == ["cutman"])
    }

    @Test("every fixture has exactly the keys of its openapi.json schema", arguments: FixtureTable.table.keys.sorted())
    func fixtureKeysMatchSchema(name: String) throws {
        let kind = try #require(FixtureTable.table[name])
        let schemaName = kind.typeName == "APIErrorBody" ? "ErrorBody" : kind.typeName
        let schemas = try #require((try TestResources.openAPI()["components"] as? [String: Any])?["schemas"] as? [String: Any])
        let schema = try #require(schemas[schemaName] as? [String: Any], "no schema \(schemaName)")
        let properties = Set(try #require(schema["properties"] as? [String: Any]).keys)
        let required = Set(try #require(schema["required"] as? [String]))
        let keys = Set(try TestResources.fixtureObject(name).keys)
        #expect(keys == properties, "\(name) vs \(schemaName)")
        #expect(required == properties, "\(schemaName): every key is required (nullable ones included)")
    }

    /// PROTOCOL.md § 2: responses may grow (the models ignore unknown keys),
    /// requests are strict (the models write exactly the documented keys).
    @Test("responses are open, requests are closed, as the models assume")
    func extensibility() throws {
        let schemas = try #require((try TestResources.openAPI()["components"] as? [String: Any])?["schemas"] as? [String: Any])
        let requests: Set<String> = ["ChallengeRequest", "PairingRequest", "SessionRequest", "UploadCreate"]
        for (name, value) in schemas {
            let schema = try #require(value as? [String: Any])
            let open = try #require(schema["additionalProperties"] as? Bool, "\(name)")
            #expect(open == !requests.contains(name), "\(name): additionalProperties \(open)")
        }
    }

    @Test("the fixtures cover every status value")
    func statusCoverage() throws {
        let decoder = ProtocolJSON.makeDecoder()
        var pairing: Set<PairingStatus> = []
        var upload: Set<UploadStatus> = []
        for name in try TestResources.fixtureNames() {
            let data = try TestResources.fixture(name)
            if name.hasPrefix("pairing_status_") {
                pairing.insert(try decoder.decode(PairingStatusOut.self, from: data).status)
            } else if name.hasPrefix("upload_status_") {
                upload.insert(try decoder.decode(UploadStatusOut.self, from: data).status)
            }
        }
        #expect(pairing == Set(PairingStatus.allCases))
        #expect(upload == Set(UploadStatus.allCases))
    }

    @Test("every schema of openapi.json has a Swift model")
    func everySchemaHasAModel() throws {
        let schemas = try #require((try TestResources.openAPI()["components"] as? [String: Any])?["schemas"] as? [String: Any])
        let modelled: Set<String> = [
            "ChallengeOut", "ChallengeRequest", "ErrorBody", "EventRef", "HealthOut", "MeOut", "PairingRequest",
            "PairingStarted", "PairingStatusOut", "PartReceived", "SessionOut", "SessionRequest", "UploadCancelled",
            "Unpaired", "UploadCreate", "UploadOpened", "UploadStatusOut",
        ]
        #expect(Set(schemas.keys) == modelled)
    }
}
