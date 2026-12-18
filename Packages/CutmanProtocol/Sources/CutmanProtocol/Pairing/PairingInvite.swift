import Foundation

/// The pairing QR, parsed (PROTOCOL.md § 3):
///
///     cutman://pair?v=1&host=192.168.1.10&host=10.42.0.1&port=8711&spki=<pin>&code=<code>&name=Regia%20CutManAI
///
/// The parser is strict: the QR is untrusted input (anyone can print one).
/// Every key but `host` appears exactly once, no unknown key, no userinfo,
/// path or fragment, and every value is checked to its exact format.
public struct PairingInvite: Sendable, Equatable {
    /// Addresses of the regia, in the QR's order (try them in this order).
    public let hosts: [String]
    public let port: Int
    /// base64url (no padding) of the sha256 of the server's SPKI: 32 bytes.
    public let spkiPin: String
    /// The one-time pairing code (16 bytes, base64url): valid 2 minutes, once.
    public let code: Secret
    /// The regia's display name.
    public let name: String

    /// Upper bounds against hostile QRs: a real one is ~200 characters.
    public static let maxURILength = 2048
    public static let maxHosts = 8
    /// Same limit as the server (`cutman.mobile.qr`), counted in Unicode
    /// scalars like Python's `len`.
    public static let maxNameLength = 64

    public init(uri: String) throws(PairingInviteError) {
        guard uri.utf8.count <= Self.maxURILength else { throw .tooLong }
        guard let components = URLComponents(string: uri) else { throw .malformed }
        guard components.scheme?.lowercased() == "cutman", components.host?.lowercased() == "pair" else {
            throw .notACutmanInvite
        }
        guard components.user == nil, components.password == nil, components.port == nil,
            components.path.isEmpty, components.fragment == nil
        else { throw .malformed }
        guard let items = components.queryItems, !items.isEmpty else { throw .missing("v") }

        var hosts: [String] = []
        var single: [String: String] = [:]
        for item in items {
            guard let value = item.value else { throw .malformed }
            switch item.name {
            case "host":
                hosts.append(value)
            case "v", "port", "spki", "code", "name":
                guard single[item.name] == nil else { throw .duplicate(item.name) }
                single[item.name] = value
            default:
                throw .unknownParameter
            }
        }

        guard let version = single["v"] else { throw .missing("v") }
        guard version == String(ProtocolVersion.current) else { throw .unsupportedVersion }

        guard !hosts.isEmpty else { throw .missing("host") }
        guard hosts.count <= Self.maxHosts else { throw .tooManyHosts }
        self.hosts = try hosts.map { host throws(PairingInviteError) in
            guard let normalized = HostAddress.normalize(host) else { throw .invalidHost }
            return normalized
        }

        guard let portText = single["port"] else { throw .missing("port") }
        guard let port = Self.parsePort(portText) else { throw .invalidPort }
        self.port = port

        guard let spki = single["spki"] else { throw .missing("spki") }
        guard Base64URL.decodeCanonical(spki)?.count == 32 else { throw .invalidPin }
        spkiPin = spki

        guard let code = single["code"] else { throw .missing("code") }
        guard Base64URL.decodeCanonical(code)?.count == 16 else { throw .invalidCode }
        self.code = Secret(code)

        guard let name = single["name"] else { throw .missing("name") }
        guard Self.isValidName(name) else { throw .invalidName }
        self.name = name
    }

    /// Where to reach the regia, one endpoint per host, in the QR's order.
    public var endpoints: [MobileEndpoint] {
        hosts.compactMap { MobileEndpoint(host: $0, port: port) }
    }

    /// Decimal 1...65535, no sign, no leading zero.
    static func parsePort(_ text: String) -> Int? {
        guard (1...5).contains(text.utf8.count), text.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
            text.first != "0", let port = Int(text), (1...65535).contains(port)
        else { return nil }
        return port
    }

    static func isValidName(_ name: String) -> Bool {
        let scalars = name.unicodeScalars
        guard (1...maxNameLength).contains(scalars.count) else { return false }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !scalars.contains { TextRules.isForbidden($0) }
    }
}

extension PairingInvite: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "PairingInvite(hosts: \(hosts), port: \(port), name: \(name), code: \(code))"
    }

    public var debugDescription: String { description }
}

/// Why a scanned QR is not a valid pairing invite.
public enum PairingInviteError: Error, Sendable, Equatable {
    /// Not a `cutman://pair` link (another app's QR).
    case notACutmanInvite
    /// A `cutman://pair` link for another protocol version.
    case unsupportedVersion
    case tooLong
    case malformed
    case missing(String)
    case duplicate(String)
    /// A key that protocol v1 does not define.
    case unknownParameter
    case tooManyHosts
    case invalidHost
    case invalidPort
    case invalidPin
    case invalidCode
    case invalidName
}

/// Characters the protocol refuses in visible text (PROTOCOL.md § 2): control
/// characters and bidirectional overrides.
enum TextRules {
    static let bidiControls: Set<UInt32> = [
        0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069,
    ]

    static func isForbidden(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control || bidiControls.contains(scalar.value)
    }
}

/// base64url without padding (PROTOCOL.md § 2).
enum Base64URL {
    private static let alphabet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Decodes only the canonical form: base64url alphabet, no padding, and
    /// re-encoding gives back the same text (no stray bits in the last char).
    static func decodeCanonical(_ text: String) -> Data? {
        guard !text.isEmpty, text.utf8.allSatisfy({ alphabet.contains($0) }), text.utf8.count % 4 != 1 else {
            return nil
        }
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        standard += String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: standard), encode(data) == text else { return nil }
        return data
    }

    /// True for the protocol's ids (22 chars) and tokens (43 chars).
    static func isID(_ text: String) -> Bool {
        text.utf8.count == 22 && text.utf8.allSatisfy { alphabet.contains($0) }
    }
}
