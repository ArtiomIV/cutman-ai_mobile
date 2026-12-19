import Foundation

/// The result of `POST /uploads`.
public struct UploadOpenResult: Sendable, Equatable {
    public let upload: UploadOpened
    /// `201`: a new upload; `false` (`200`) for a resume or a recording
    /// already delivered.
    public let isNew: Bool

    public init(upload: UploadOpened, isNew: Bool) {
        self.upload = upload
        self.isNew = isNew
    }
}

/// Foreground calls to one address of the regia (`https://<host>:<port>/m/v1`).
///
/// - TLS: only the key with the QR's pin is accepted (`PinnedSessionDelegate`).
/// - Wi-Fi only, no cache, no cookies, no stored credentials, TLS 1.2+.
/// - No automatic retry: `POST /pairing` is not repeatable (PROTOCOL.md § 10);
///   retrying is the caller's decision (`SessionClient` retries its own,
///   repeatable calls once on `503 server_busy`).
/// - Part uploads are not here: they go through the background session of
///   CutmanTransfer.
public final class MobileAPIClient: Sendable {
    public let baseURL: URL
    private let session: URLSession
    private let pinDelegate: PinnedSessionDelegate?

    /// A client pinned to `pin` (the QR's `spki`).
    public convenience init(endpoint: MobileEndpoint, pin: String) {
        let delegate = PinnedSessionDelegate(evaluator: PinnedTrustEvaluator(expectedPin: pin))
        let session = URLSession(
            configuration: Self.makeSessionConfiguration(), delegate: delegate, delegateQueue: nil)
        self.init(baseURL: endpoint.baseURL, session: session, pinDelegate: delegate)
    }

    /// A client over a given session, NOT pinned: internal, for the tests
    /// (a `URLProtocol` stub). The only public way to build a client is the
    /// pinned `init(endpoint:pin:)`.
    convenience init(baseURL: URL, session: URLSession) {
        self.init(baseURL: baseURL, session: session, pinDelegate: nil)
    }

    private init(baseURL: URL, session: URLSession, pinDelegate: PinnedSessionDelegate?) {
        self.baseURL = baseURL
        self.session = session
        self.pinDelegate = pinDelegate
    }

    deinit {
        // A session keeps its delegate alive until it is invalidated.
        if pinDelegate != nil {
            session.finishTasksAndInvalidate()
        }
    }

    /// The configuration of the pinned foreground session.
    public static func makeSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.allowsCellularAccess = false
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        // The regia closes a 17th connection from one address before TLS
        // (PROTOCOL.md § 1); the API calls of one phone need very few.
        configuration.httpMaximumConnectionsPerHost = 2
        return configuration
    }

    // MARK: - Routes

    /// `GET /health`: check `isCompatibleRegia` before anything else.
    /// - Parameter timeout: seconds before giving up (the pairing probes
    ///   every address of the QR at once with a short one); `nil` keeps the
    ///   session's 15 s.
    public func health(timeout: TimeInterval? = nil) async throws(MobileAPIError) -> HealthOut {
        try await send(.health, timeout: timeout, as: HealthOut.self).value
    }

    /// `POST /pairing`. Not repeatable: the QR code is single-use.
    public func startPairing(_ request: PairingRequest) async throws(MobileAPIError) -> PairingStarted {
        try await send(.startPairing, body: request, as: PairingStarted.self).value
    }

    /// `GET /pairing/{pairing_id}`: poll every 1-2 s while `pending`.
    public func pairingStatus(pairingID: Secret) async throws(MobileAPIError) -> PairingStatusOut {
        try await send(.pairingStatus, pathID: pairingID.revealed, as: PairingStatusOut.self).value
    }

    /// `POST /session/challenge`.
    public func challenge(deviceID: String) async throws(MobileAPIError) -> ChallengeOut {
        try await send(.challenge, body: ChallengeRequest(deviceID: deviceID), as: ChallengeOut.self).value
    }

    /// `POST /session` with the signed challenge.
    public func openSession(_ request: SessionRequest) async throws(MobileAPIError) -> SessionOut {
        try await send(.openSession, body: request, as: SessionOut.self).value
    }

    /// Challenge, signature, session: the whole of PROTOCOL.md § 5. Always a
    /// fresh challenge, signed and sent at once (the latest one received),
    /// its `challenge_id` sent back exactly as it came (opaque). Only a
    /// session that opens spends it; a restart of the regia invalidates it
    /// (`challenge_expired`). No retry here: `SessionClient` asks again once
    /// on `challenge_expired`.
    public func openSession(deviceID: String, key: any DeviceKey) async throws(MobileAPIError) -> SessionOut {
        let challenge = try await challenge(deviceID: deviceID)
        let signature: String
        do {
            signature = try SessionMessage.signature(nonceBase64: challenge.nonce, deviceID: deviceID, key: key)
        } catch SessionMessage.BuildError.invalidNonce {
            // The server's nonce is not 32 bytes of standard base64.
            throw .invalidResponse(httpStatus: 200)
        } catch SessionMessage.BuildError.invalidDeviceID {
            throw .invalidArgument("device id")
        } catch {
            throw .invalidArgument("signing failed")
        }
        return try await openSession(
            SessionRequest(deviceID: deviceID, challengeID: challenge.challengeID, signature: signature))
    }

    /// `GET /me`.
    public func me(sessionToken: Secret) async throws(MobileAPIError) -> MeOut {
        try await send(.me, bearer: sessionToken, as: MeOut.self).value
    }

    /// `DELETE /me` (contract v1.1, PROTOCOL.md § 11): «Scollega questo
    /// telefono». No body. Safe to repeat: once done, the same token answers
    /// `401 device_revoked`, which also means done.
    public func unpair(sessionToken: Secret) async throws(MobileAPIError) -> Unpaired {
        try await send(.unpair, bearer: sessionToken, as: Unpaired.self).value
    }

    /// `POST /uploads`: opens, or resumes, the upload of one recording.
    public func openUpload(_ request: UploadCreate, sessionToken: Secret) async throws(MobileAPIError)
        -> UploadOpenResult
    {
        let (upload, status) = try await send(.openUpload, body: request, bearer: sessionToken, as: UploadOpened.self)
        return UploadOpenResult(upload: upload, isNew: status == 201)
    }

    /// `GET /uploads/{upload_id}` with the upload token (or the session token).
    /// `timeout`: seconds before giving up (default: the session's 15 s).
    public func uploadStatus(uploadID: String, token: Secret, timeout: TimeInterval? = nil) async throws(MobileAPIError)
        -> UploadStatusOut
    {
        try await send(.uploadStatus, pathID: uploadID, bearer: token, timeout: timeout, as: UploadStatusOut.self).value
    }

    /// `DELETE /uploads/{upload_id}` (session token).
    public func cancelUpload(uploadID: String, sessionToken: Secret) async throws(MobileAPIError)
        -> UploadCancelled
    {
        try await send(.cancelUpload, pathID: uploadID, bearer: sessionToken, as: UploadCancelled.self).value
    }

    // MARK: - Transport

    static let partUploadsElsewhere = "part uploads belong to the background session"

    /// The `URLError` codes a refused server trust can end with.
    static let pinRejectionCodes: Set<URLError.Code> = [
        .cancelled, .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
        .serverCertificateHasBadDate, .serverCertificateNotYetValid,
    ]

    /// Builds the request of `route`. Internal so tests can inspect it.
    func makeRequest(
        _ route: MobileRoute,
        pathID: String? = nil,
        body: Data? = nil,
        bearer: Secret? = nil
    ) throws(MobileAPIError) -> URLRequest {
        var path = route.pathTemplate
        switch route {
        case .pairingStatus, .uploadStatus, .cancelUpload:
            // Ids go into the path: only the documented alphabet and length.
            guard let pathID, Base64URL.isID(pathID) else { throw .invalidArgument("id") }
            path = path.replacingOccurrences(of: route == .pairingStatus ? "{pairing_id}" : "{upload_id}", with: pathID)
        case .putPart:
            throw .invalidArgument(Self.partUploadsElsewhere)
        default:
            guard pathID == nil else { throw .invalidArgument("id") }
        }
        switch route.auth {
        case .none:
            guard bearer == nil else { throw .invalidArgument("token") }
        case .session, .uploadOrSession:
            guard let bearer, !bearer.revealed.isEmpty, bearer.revealed.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F })
            else { throw .invalidArgument("token") }
        }
        guard let url = URL(string: baseURL.absoluteString + path) else { throw .invalidArgument("url") }
        var request = URLRequest(url: url)
        request.httpMethod = route.method
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let bearer {
            request.setValue("Bearer \(bearer.revealed)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func send<Response: Decodable>(
        _ route: MobileRoute,
        pathID: String? = nil,
        body: (any Encodable)? = nil,
        bearer: Secret? = nil,
        timeout: TimeInterval? = nil,
        as type: Response.Type
    ) async throws(MobileAPIError) -> (value: Response, status: Int) {
        var bodyData: Data?
        if let body {
            do {
                bodyData = try ProtocolJSON.makeEncoder().encode(body)
            } catch {
                throw .invalidArgument("body")
            }
        }
        var request = try makeRequest(route, pathID: pathID, body: bodyData, bearer: bearer)
        if let timeout { request.timeoutInterval = timeout }

        let rejectionsBefore = pinDelegate?.rejectionCount ?? 0
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            let code = (error as? URLError)?.code ?? .unknown
            // A refused server trust ends the task as cancelled (or as a TLS
            // failure); the delegate's counter tells it apart from a cancel.
            if Self.pinRejectionCodes.contains(code), let pinDelegate,
                pinDelegate.rejectionCount > rejectionsBefore
            {
                throw .serverIdentityMismatch
            }
            throw .transport(code)
        }
        guard let http = response as? HTTPURLResponse else { throw .invalidResponse(httpStatus: nil) }
        guard (200..<300).contains(http.statusCode) else {
            throw .api(APIError.from(httpStatus: http.statusCode, body: data))
        }
        do {
            return (try ProtocolJSON.makeDecoder().decode(Response.self, from: data), http.statusCode)
        } catch {
            throw .invalidResponse(httpStatus: http.statusCode)
        }
    }
}
