import CutmanProtocol
import Foundation

/// The session-authenticated routes the queue needs (PROTOCOL.md § 7-8).
/// `SessionClient` is the real one (it opens and renews the session); the
/// tests use a fake regia.
public protocol UploadServer: Sendable {
    /// `GET /me`: the evening open now and whether the phone is in it.
    func me() async throws(MobileAPIError) -> MeOut
    /// `POST /uploads`: opens or resumes an upload (idempotent per recording).
    func openUpload(_ request: UploadCreate) async throws(MobileAPIError) -> UploadOpenResult
    /// `GET /uploads/{id}`: the truth about an upload. `timeout`: at most
    /// this long for the request (nil: the client's own).
    func uploadStatus(uploadID: String, timeout: Duration?) async throws(MobileAPIError) -> UploadStatusOut
    /// `DELETE /uploads/{id}`.
    func cancelUpload(uploadID: String) async throws(MobileAPIError) -> UploadCancelled
}

extension SessionClient: UploadServer {}

/// Where the upload tokens live: the `SecretStore` (the Keychain in the app),
/// one entry per upload, removed when the upload ends.
public struct UploadTokenVault: Sendable {
    let store: any SecretStore

    public init(store: any SecretStore) {
        self.store = store
    }

    static func key(_ uploadID: String) -> String {
        "upload-token." + uploadID
    }

    public func token(for uploadID: String) -> Secret? {
        guard let text = try? store.string(for: Self.key(uploadID)), !text.isEmpty else { return nil }
        return Secret(text)
    }

    public func save(_ token: Secret, for uploadID: String) throws {
        try store.set(token.revealed, for: Self.key(uploadID))
    }

    public func remove(for uploadID: String) {
        try? store.delete(Self.key(uploadID))
    }

    /// The uploads that have a token stored (empty if the store cannot list).
    public func storedUploadIDs() -> [String] {
        let prefix = Self.key("")
        let keys = (try? store.keys(withPrefix: prefix)) ?? []
        return keys.map { String($0.dropFirst(prefix.count)) }
    }
}
