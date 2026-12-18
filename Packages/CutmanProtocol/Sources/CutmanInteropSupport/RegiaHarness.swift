import CryptoKit
import CutmanProtocol
import Foundation

/// The REAL regia, for the interop tests: cutman-ai's
/// `scripts/mobile_dev_server.py` (the real app, a throwaway evening, an
/// in-memory keyring), started by `scripts/mac-test.sh --interop`.
///
/// TESTS ONLY. This module is a separate product that only test targets
/// depend on; the app never links it.
///
/// The harness's JSON line arrives in the environment variable
/// `CUTMAN_INTEROP_HARNESS` (on the simulator through xcodebuild's
/// `TEST_RUNNER_` prefix). Without it the interop tests are skipped, so the
/// normal runs stay hermetic. With it, a malformed value FAILS the tests:
/// it is never a silent skip.
///
/// Two sides, as on a real evening:
/// - the regia's API (`main_url`, plain http, loopback only: the server
///   refuses any other address, and this type refuses a `main_url` that is
///   not `127.0.0.1`), used as the regia page uses it: «Collega telefono»,
///   «Accetta», «Scollega»;
/// - the phones' port, reached ONLY through the app's own code
///   (`PairingInvite`, `MobileAPIClient`, `SessionClient`), pinned to the
///   QR's `spki`.
public struct RegiaHarness: Sendable {
    public static let environmentKey = "CUTMAN_INTEROP_HARNESS"

    /// `http://127.0.0.1:<port>`: the regia's own API.
    public let mainURL: URL
    /// The phones' port (HTTPS, self-signed, pinned).
    public let lanPort: Int
    /// base64url(sha256(SPKI)) of the server's key, as the QR carries it.
    public let spki: String
    /// The evening the harness opened.
    public let eventID: String
    public let hosts: [String]
    /// The evening's ingest folder on this Mac: where a phone's delivered
    /// file lands (T16.8). The macOS tests and the simulator (a process of
    /// this Mac) read it to compare the delivered file with the source.
    public let ingestDirectory: URL

    /// Whether the environment asks for the interop tests.
    public static var isRequested: Bool {
        ProcessInfo.processInfo.environment[environmentKey].map { !$0.isEmpty } ?? false
    }

    /// The harness of the environment; throws if it is missing or malformed.
    public static func fromEnvironment() throws -> RegiaHarness {
        guard let line = ProcessInfo.processInfo.environment[environmentKey], !line.isEmpty else {
            throw HarnessError("\(environmentKey) is not set")
        }
        return try RegiaHarness(jsonLine: line)
    }

    public init(jsonLine: String) throws {
        guard let object = try? JSONSerialization.jsonObject(with: Data(jsonLine.utf8)) as? [String: Any],
            let main = object["main_url"] as? String, let url = URL(string: main),
            let port = object["lan_port"] as? Int, let spki = object["spki"] as? String,
            let eventID = object["event_id"] as? String, let hosts = object["hosts"] as? [String],
            let ingest = object["ingest_dir"] as? String
        else {
            throw HarnessError("the harness line is not the documented JSON")
        }
        // Only the loopback regia: these tests never talk to a real one.
        guard url.scheme == "http", url.host == "127.0.0.1", url.path.isEmpty || url.path == "/" else {
            throw HarnessError("main_url must be http://127.0.0.1:<port>")
        }
        guard (1...65535).contains(port), spki.utf8.count == 43, !eventID.isEmpty else {
            throw HarnessError("lan_port, spki or event_id out of shape")
        }
        guard ingest.hasPrefix("/") else {
            throw HarnessError("ingest_dir must be an absolute path")
        }
        self.mainURL = url
        self.lanPort = port
        self.spki = spki
        self.eventID = eventID
        self.hosts = hosts
        self.ingestDirectory = URL(fileURLWithPath: ingest, isDirectory: true)
    }

    // MARK: - The regia's API (as the regia page calls it)

    /// «Collega telefono»: a new QR (valid 2 minutes, once). Returns its text.
    public func openPairingWindow() async throws -> String {
        let state = try await call("POST", "/api/mobile/pairing")
        guard let window = state["window"] as? [String: Any], let uri = window["qr_uri"] as? String else {
            throw HarnessError("POST /api/mobile/pairing: no window.qr_uri")
        }
        return uri
    }

    /// The QR window and the latest request, as the regia shows them.
    public func pairingState() async throws -> PairingState {
        let state = try await call("GET", "/api/mobile/pairing")
        let window = state["window"] as? [String: Any]
        let request = state["request"] as? [String: Any]
        return PairingState(
            windowOpen: window != nil,
            windowUsed: window?["used"] as? Bool,
            requestID: request?["request_id"] as? String,
            matchCode: request?["match_code"] as? String,
            requestStatus: request?["status"] as? String,
            deviceName: request?["device_name"] as? String)
    }

    /// «Accetta» with a label: with the evening open, the phone joins it.
    /// Returns the device id the regia gave.
    @discardableResult
    public func accept(requestID: String, label: String) async throws -> String {
        let answer = try await call(
            "POST", "/api/mobile/pairing/accept", body: ["request_id": requestID, "label": label])
        guard let device = answer["device"] as? [String: Any], let id = device["device_id"] as? String else {
            throw HarnessError("accept: no device.device_id")
        }
        return id
    }

    /// «Annulla» on the QR: the code stops working, an undecided request
    /// expires (a test cleans up what it left pending).
    public func closePairingWindow() async throws {
        _ = try await call("DELETE", "/api/mobile/pairing")
    }

    /// «Scollega»: the phone's sessions stop at once.
    public func revoke(deviceID: String) async throws {
        _ = try await call("POST", "/api/mobile/devices/\(deviceID)/revoke")
    }

    /// «Togli dalla serata»: the phone stays paired; its uploads are refused
    /// (`403 not_assigned`) until it is added again.
    public func removeFromEvening(deviceID: String) async throws {
        _ = try await call("DELETE", "/api/mobile/evening/devices/\(deviceID)")
    }

    /// «Aggiungi alla serata» with a label.
    public func addToEvening(deviceID: String, label: String) async throws {
        _ = try await call("POST", "/api/mobile/evening/devices", body: ["device_id": deviceID, "label": label])
    }

    /// The labels of the phones in the open evening, by device id.
    public func eveningLabels() async throws -> [String: String] {
        let evening = try await call("GET", "/api/mobile/evening")
        var labels: [String: String] = [:]
        for device in evening["devices"] as? [[String: Any]] ?? [] {
            if let id = device["device_id"] as? String, let label = device["label"] as? String {
                labels[id] = label
            }
        }
        return labels
    }

    /// The open evening's arrivals from the phones, as the regia lists
    /// them (`GET /api/mobile/uploads`, oldest first).
    public func uploads() async throws -> [RegiaUpload] {
        let answer = try await call("GET", "/api/mobile/uploads")
        guard let rows = answer["uploads"] as? [[String: Any]] else {
            throw HarnessError("GET /api/mobile/uploads: no uploads list")
        }
        return try rows.map { row in
            guard let id = row["upload_id"] as? String, let status = row["status"] as? String,
                let partCount = row["part_count"] as? Int, let received = row["received_count"] as? Int
            else { throw HarnessError("GET /api/mobile/uploads: a row out of shape") }
            return RegiaUpload(
                uploadID: id, deviceID: row["device_id"] as? String, label: row["label"] as? String,
                originalName: row["original_name"] as? String, finalName: row["final_name"] as? String,
                status: status, reason: row["reason"] as? String, receivedCount: received, partCount: partCount)
        }
    }

    /// The regia's row of one upload.
    public func upload(_ uploadID: String) async throws -> RegiaUpload {
        guard let row = try await uploads().first(where: { $0.uploadID == uploadID }) else {
            throw HarnessError("the regia does not list upload \(uploadID)")
        }
        return row
    }

    /// Lowercase hex SHA-256 of a file, read in 1 MiB chunks.
    public static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// One line of evidence in the test log (`interop evidence: ...`), so a
    /// run's log shows what was compared even after the harness's folder is gone.
    public static func evidence(_ line: String) {
        print("interop evidence: \(line)")
    }

    // MARK: - The whole pairing, through the app's own code

    /// A label nobody else in the evening has (the tests share one evening).
    public static func uniqueLabel(_ prefix: String) -> String {
        "\(prefix)-\(UUID().uuidString.prefix(6))"
    }

    /// Scans a fresh QR (parsed by `PairingInvite`), asks to pair with
    /// `key` through a client pinned to the QR's `spki`, has the regia
    /// accept it with `label`, and polls until the phone learns its id.
    ///
    /// The tests share ONE evening, which holds at most 5 phones (the
    /// regia's default), and they run one at a time: so a pairing first
    /// takes the earlier tests' phones out of the evening («Togli dalla
    /// serata»; they stay paired). Only the phone paired now is in it.
    public func pair(key: any DeviceKey, deviceName: String, label: String) async throws -> PairedPhone {
        for deviceID in try await eveningLabels().keys {
            try await removeFromEvening(deviceID: deviceID)
        }
        let invite = try PairingInvite(uri: try await openPairingWindow())
        guard invite.spkiPin == spki, invite.port == lanPort, let endpoint = invite.endpoints.first else {
            throw HarnessError("the QR does not name the harness's port and pin")
        }
        let client = MobileAPIClient(endpoint: endpoint, pin: invite.spkiPin)
        let started = try await client.startPairing(
            PairingRequest(
                code: invite.code, deviceName: deviceName, publicKey: key.publicKeyBase64, platform: .ios,
                osVersion: "26.3", appVersion: "0.1.0"))
        let state = try await pairingState()
        guard let requestID = state.requestID, state.matchCode == started.matchCode,
            state.requestStatus == "pending"
        else {
            throw HarnessError("the regia does not show the phone's request with its match code")
        }
        try await accept(requestID: requestID, label: label)
        for _ in 0..<40 {
            let status = try await client.pairingStatus(pairingID: started.pairingID)
            switch status.status {
            case .accepted:
                guard let deviceID = status.deviceID else { throw HarnessError("accepted without a device_id") }
                return PairedPhone(
                    invite: invite, endpoint: endpoint, client: client, deviceID: deviceID, label: status.label,
                    matchCode: started.matchCode)
            case .pending:
                try await Task.sleep(for: .milliseconds(250))
            case .rejected, .expired:
                throw HarnessError("pairing ended as \(status.status)")
            }
        }
        throw HarnessError("pairing still pending after 10 s")
    }

    // MARK: - Transport of the regia's API

    private func call(_ method: String, _ path: String, body: [String: String]? = nil) async throws -> [String: Any] {
        guard let url = URL(string: mainURL.absoluteString + path) else { throw HarnessError("bad path \(path)") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw HarnessError("\(method) \(path): HTTP \(status) \(String(decoding: data.prefix(300), as: UTF8.self))")
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HarnessError("\(method) \(path): not a JSON object")
        }
        return object
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()
}

/// What the regia shows of the pairing (`GET /api/mobile/pairing`).
public struct PairingState: Sendable, Equatable {
    public let windowOpen: Bool
    /// `true` once a phone spent the QR's code.
    public let windowUsed: Bool?
    public let requestID: String?
    public let matchCode: String?
    public let requestStatus: String?
    public let deviceName: String?
}

/// One phone's upload as the regia lists it (`GET /api/mobile/uploads`).
public struct RegiaUpload: Sendable, Equatable {
    public let uploadID: String
    public let deviceID: String?
    public let label: String?
    public let originalName: String?
    /// The name the regia gave the file in `ingest/` (once it chose one).
    public let finalName: String?
    /// `receiving`, `verifying`, `delivered`, `failed`, `cancelled`.
    public let status: String
    public let reason: String?
    public let receivedCount: Int
    public let partCount: Int
}

/// A phone paired and accepted by the regia.
public struct PairedPhone: Sendable {
    public let invite: PairingInvite
    public let endpoint: MobileEndpoint
    /// Pinned to the QR's `spki`.
    public let client: MobileAPIClient
    public let deviceID: String
    /// The label the phone learnt from its poll.
    public let label: String?
    public let matchCode: String
}

public struct HarnessError: Error, CustomStringConvertible, Sendable {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }
}
