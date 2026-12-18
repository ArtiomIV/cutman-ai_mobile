import Foundation

/// The session-authenticated routes, with the session handled for the
/// caller (PROTOCOL.md § 5-6):
///
/// - no session yet: open one (challenge + signature + `POST /session`);
/// - `401 token_invalid` or `401 session_expired` (expired, or the regia
///   closed or changed the evening): open ONE new session and retry the
///   call ONCE. A second failure is returned as it is: never a loop;
/// - `device_revoked` or `device_unknown`: the session is forgotten and the
///   error returned; the app must pair again;
/// - calls that fail together share one new session (no session storm);
/// - `503 server_busy` (more than 64 connections on the regia, § 1): ONE
///   retry after `busyRetryDelay`; a second refusal is returned. A
///   connection the regia closed while idle (§ 1: after 10 s) is retried
///   once at once. Never a loop;
/// - `challenge_expired` while opening a session: ONE new challenge (§ 5).
///
/// Every call made here is safe to repeat (PROTOCOL.md § 10): `GET /me`,
/// `POST /uploads` (idempotent per recording), `GET`/`DELETE /uploads/{id}`.
/// The challenge is always fresh, signed and sent at once: a challenge is
/// spent whatever the answer.
public actor SessionClient {
    /// Where the session token is kept in the `SecretStore`.
    public static let tokenStorageKey = "session-token"

    private let api: MobileAPIClient
    private let deviceID: String
    private let key: any DeviceKey
    private let store: (any SecretStore)?
    private var token: Secret?
    private var opening: Task<Result<Secret, MobileAPIError>, Never>?
    private var openedCount = 0
    private let busyRetryDelay: Duration
    private let sleep: @Sendable (Duration) async -> Void

    /// - Parameters:
    ///   - store: keeps the token across launches (the Keychain in the app);
    ///     `nil` keeps it in memory only.
    ///   - busyRetryDelay: the wait before the one retry after
    ///     `503 server_busy` («retry after a few seconds», § 1).
    ///   - sleep: how that wait is done (the tests record it).
    public init(
        api: MobileAPIClient, deviceID: String, key: any DeviceKey, store: (any SecretStore)? = nil,
        busyRetryDelay: Duration = .seconds(3),
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.api = api
        self.deviceID = deviceID
        self.key = key
        self.store = store
        self.busyRetryDelay = busyRetryDelay
        self.sleep = sleep
    }

    /// How many times this client started opening a session, successful or
    /// not (diagnostics and tests).
    public var sessionOpenings: Int { openedCount }

    // MARK: - Routes

    /// `GET /me`.
    public func me() async throws(MobileAPIError) -> MeOut {
        try await withSession { [api] token throws(MobileAPIError) in try await api.me(sessionToken: token) }
    }

    /// `POST /uploads`.
    public func openUpload(_ request: UploadCreate) async throws(MobileAPIError) -> UploadOpenResult {
        try await withSession { [api] token throws(MobileAPIError) in
            try await api.openUpload(request, sessionToken: token)
        }
    }

    /// `GET /uploads/{upload_id}` with the session token (with the upload
    /// token, call `MobileAPIClient.uploadStatus` directly).
    public func uploadStatus(uploadID: String) async throws(MobileAPIError) -> UploadStatusOut {
        try await withSession { [api] token throws(MobileAPIError) in
            try await api.uploadStatus(uploadID: uploadID, token: token)
        }
    }

    /// `DELETE /uploads/{upload_id}`.
    public func cancelUpload(uploadID: String) async throws(MobileAPIError) -> UploadCancelled {
        try await withSession { [api] token throws(MobileAPIError) in
            try await api.cancelUpload(uploadID: uploadID, sessionToken: token)
        }
    }

    /// Forgets the session (memory and store).
    public func forgetSession() {
        token = nil
        try? store?.delete(Self.tokenStorageKey)
    }

    // MARK: - Session handling

    private func withSession<T: Sendable>(
        _ call: (Secret) async throws(MobileAPIError) -> T
    ) async throws(MobileAPIError) -> T {
        let first = try await currentToken()
        do throws(MobileAPIError) {
            return try await Self.once(after: busyRetryDelay, sleep: sleep) { () throws(MobileAPIError) -> T in
                try await call(first)
            }
        } catch where Self.needsNewSession(error) {
            let fresh = try await newToken(replacing: first)
            do throws(MobileAPIError) {
                return try await Self.once(after: busyRetryDelay, sleep: sleep) { () throws(MobileAPIError) -> T in
                    try await call(fresh)
                }
            } catch {
                forgetIfDeviceGone(error)
                throw error
            }
        } catch {
            forgetIfDeviceGone(error)
            throw error
        }
    }

    private func currentToken() async throws(MobileAPIError) -> Secret {
        if let token { return token }
        if let stored = try? store?.string(for: Self.tokenStorageKey), !stored.isEmpty {
            token = Secret(stored)
            return Secret(stored)
        }
        return try await newToken(replacing: nil)
    }

    /// A new session, unless another call already replaced `old`.
    private func newToken(replacing old: Secret?) async throws(MobileAPIError) -> Secret {
        if let token, token != old { return token }
        let task: Task<Result<Secret, MobileAPIError>, Never>
        if let opening {
            task = opening
        } else {
            task = Task { [api, deviceID, key, busyRetryDelay, sleep] in
                do throws(MobileAPIError) {
                    let opened = try await Self.once(after: busyRetryDelay, sleep: sleep) {
                        () throws(MobileAPIError) -> SessionOut in
                        do throws(MobileAPIError) {
                            return try await api.openSession(deviceID: deviceID, key: key)
                        } catch where Self.isChallengeExpired(error) {
                            // Asked and signed at once, expired anyway: one new challenge.
                            return try await api.openSession(deviceID: deviceID, key: key)
                        }
                    }
                    return .success(opened.sessionToken)
                } catch {
                    return .failure(error)
                }
            }
            opening = task
            openedCount += 1
        }
        let result = await task.value
        if opening == task { opening = nil }
        switch result {
        case .success(let fresh):
            if token != fresh {
                token = fresh
                try? store?.set(fresh.revealed, for: Self.tokenStorageKey)
            }
            return fresh
        case .failure(let error):
            if token == old { token = nil }
            forgetIfDeviceGone(error)
            throw error
        }
    }

    /// Runs `call`; when the regia was busy (`503 server_busy`) waits `delay`
    /// and runs it ONE more time, and when it closed an idle connection runs
    /// it one more time at once. Whatever the second answer, it is returned.
    static func once<T: Sendable>(
        after delay: Duration, sleep: @Sendable (Duration) async -> Void,
        isolation: isolated (any Actor)? = #isolation,
        _ call: () async throws(MobileAPIError) -> T
    ) async throws(MobileAPIError) -> T {
        do throws(MobileAPIError) {
            return try await call()
        } catch where isServerBusy(error) {
            await sleep(delay)
            return try await call()
        } catch where error == .transport(.networkConnectionLost) {
            return try await call()
        }
    }

    static func isServerBusy(_ error: MobileAPIError) -> Bool {
        guard case .api(let api) = error else { return false }
        return api.code == .serverBusy
    }

    static func isChallengeExpired(_ error: MobileAPIError) -> Bool {
        guard case .api(let api) = error else { return false }
        return api.code == .challengeExpired
    }

    static func needsNewSession(_ error: MobileAPIError) -> Bool {
        guard case .api(let api) = error else { return false }
        return api.code == .tokenInvalid || api.code == .sessionExpired
    }

    private func forgetIfDeviceGone(_ error: MobileAPIError) {
        guard case .api(let api) = error, api.code == .deviceRevoked || api.code == .deviceUnknown else { return }
        forgetSession()
    }
}
