/// A string that must never reach a log: a session or upload token, a
/// `pairing_id` (PROTOCOL.md § 4: whoever holds it can poll the pairing), the
/// QR's one-time `code`.
///
/// It travels on the wire as a plain JSON string, but every way Swift has of
/// printing a value (`description`, `debugDescription`, `dump`, the debugger's
/// mirror) shows `<redacted>`, also when the secret is a field of a larger
/// value. Read the real string only where it is needed, through `revealed`.
public struct Secret: Sendable, Hashable, Codable {
    /// The real value. Use it only to put it on the wire or in the Keychain.
    public let revealed: String

    public init(_ value: String) {
        revealed = value
    }

    public init(from decoder: any Decoder) throws {
        revealed = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(revealed)
    }
}

extension Secret: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    static let redacted = "<redacted>"

    public var description: String { Self.redacted }
    public var debugDescription: String { Self.redacted }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
