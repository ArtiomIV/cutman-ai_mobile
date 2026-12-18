/// Version of the phone-to-regia protocol (`https://<regia>:8711/m/v1`).
///
/// The server answers `GET /health` with the protocol version it speaks; the app
/// talks to a server only when the major versions match.
public enum ProtocolVersion {
    /// The protocol version this build of the app speaks.
    public static let current = 1

    /// Path prefix of every route of this protocol version, e.g. `/m/v1`.
    public static let basePath = "/m/v\(current)"

    /// Whether the app can talk to a server that reports `serverVersion`.
    public static func isCompatible(serverVersion: Int) -> Bool {
        serverVersion == current
    }
}
