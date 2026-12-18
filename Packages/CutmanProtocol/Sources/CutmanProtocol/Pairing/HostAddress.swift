import Foundation

/// Validation of a regia address from the QR: an IPv4 address, an IPv6
/// address (optionally with a zone, `fe80::1%en0`), or a DNS host name.
/// Never a path, a port, userinfo or brackets.
enum HostAddress {
    enum Kind: Equatable {
        case ipv4
        case ipv6
        case hostname
    }

    /// The canonical form of `text`, or `nil` when it is not an address.
    static func normalize(_ text: String) -> String? {
        classify(text)?.normalized
    }

    static func kind(of text: String) -> Kind? {
        classify(text)?.kind
    }

    private static func classify(_ text: String) -> (kind: Kind, normalized: String)? {
        guard !text.isEmpty, text.utf8.count <= 253, text.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F }) else {
            return nil
        }
        if text.contains(":") {
            return ipv6(text).map { (.ipv6, $0) }
        }
        let isDottedNumeric = text.utf8.allSatisfy { $0 == UInt8(ascii: ".") || (0x30...0x39).contains($0) }
        if isDottedNumeric {
            return ipv4(text).map { (.ipv4, $0) }
        }
        return hostname(text).map { (.hostname, $0) }
    }

    /// Four decimal octets 0-255, no leading zeros (no octal surprises).
    private static func ipv4(_ text: String) -> String? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        for part in parts {
            guard (1...3).contains(part.count), part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber),
                part == "0" || part.first != "0", let value = Int(part), value <= 255
            else { return nil }
        }
        return text
    }

    private static func ipv6(_ text: String) -> String? {
        let pieces = text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        let address = String(pieces[0])
        var zone: String?
        if pieces.count == 2 {
            let candidate = pieces[1]
            guard (1...15).contains(candidate.count),
                candidate.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0)) })
            else { return nil }
            zone = String(candidate)
        }
        var raw = in6_addr()
        guard inet_pton(AF_INET6, address, &raw) == 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &raw, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
        let canonical = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return zone.map { "\(canonical)%\($0)" } ?? canonical
    }

    /// RFC 1123 labels of letters, digits and hyphens; the last label is not
    /// all digits (that would be a malformed IPv4 address).
    private static func hostname(_ text: String) -> String? {
        let lowered = text.lowercased()
        let labels = lowered.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            guard (1...63).contains(label.utf8.count), label.first != "-", label.last != "-",
                label.utf8.allSatisfy({
                    (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == UInt8(ascii: "-")
                })
            else { return nil }
        }
        guard let last = labels.last, !last.allSatisfy(\.isNumber) else { return nil }
        return lowered
    }
}

/// One address of the regia: `https://<host>:<port>/m/v1`.
public struct MobileEndpoint: Sendable, Equatable, Hashable {
    public let host: String
    public let port: Int
    /// The protocol's base URL, e.g. `https://192.168.1.10:8711/m/v1`.
    public let baseURL: URL

    /// `nil` when `host` is not an IPv4/IPv6 address or host name, or the
    /// port is out of range.
    public init?(host: String, port: Int) {
        guard (1...65535).contains(port), let normalized = HostAddress.normalize(host),
            let kind = HostAddress.kind(of: normalized)
        else { return nil }
        let authorityHost: String
        switch kind {
        case .ipv6:
            // RFC 6874: brackets, and the zone's "%" percent-encoded.
            authorityHost = "[" + normalized.replacingOccurrences(of: "%", with: "%25") + "]"
        case .ipv4, .hostname:
            authorityHost = normalized
        }
        guard let url = URL(string: "https://\(authorityHost):\(port)\(ProtocolVersion.basePath)") else {
            return nil
        }
        self.host = normalized
        self.port = port
        baseURL = url
    }
}
