import Foundation
import Testing

@testable import CutmanProtocol

@Suite("Pairing QR")
struct PairingInviteTests {
    static let spki = "vQ-5y23mUCK66RG90ohhfhcmzIZwW3-MGuMcanmELdU"
    static let code = "MvTGRHnB3KENZUU3IDGY9w"

    /// Built by the server's `cutman.mobile.qr.pairing_uri` (cutman-ai
    /// 263b997), byte for byte.
    static let serverURIs = [
        "cutman://pair?v=1&host=192.168.1.10&host=10.42.0.1&port=8711&spki=\(spki)&code=\(code)&name=Regia%20CutManAI",
        "cutman://pair?v=1&host=192.168.1.10&port=8711&spki=\(spki)&code=\(code)&name=Regia%20%26%20Co.%20%C3%A8%2B1",
        "cutman://pair?v=1&host=2001%3Adb8%3A%3A10&host=192.168.1.10&port=9000&spki=\(spki)&code=\(code)&name=Regia%20%F0%9F%A5%8A%20Martellago",
    ]

    /// The documented URI with one query value replaced (or removed with nil).
    static func uri(_ changes: [String: String?] = [:], extra: String = "") -> String {
        var fields: [(String, String)] = [
            ("v", "1"), ("host", "192.168.1.10"), ("host", "10.42.0.1"), ("port", "8711"),
            ("spki", spki), ("code", code), ("name", "Regia%20CutManAI"),
        ]
        for (key, value) in changes {
            if let index = fields.firstIndex(where: { $0.0 == key }) {
                fields.removeAll { $0.0 == key }
                if let value { fields.insert((key, value), at: index) }
            } else if let value {
                fields.append((key, value))
            }
        }
        return "cutman://pair?" + fields.map { "\($0.0)=\($0.1)" }.joined(separator: "&") + extra
    }

    @Test("the documented QR")
    func documented() throws {
        let invite = try PairingInvite(uri: Self.serverURIs[0])
        #expect(invite.hosts == ["192.168.1.10", "10.42.0.1"])
        #expect(invite.port == 8711)
        #expect(invite.spkiPin == Self.spki)
        #expect(invite.code.revealed == Self.code)
        #expect(invite.name == "Regia CutManAI")
        #expect(
            invite.endpoints.map(\.baseURL.absoluteString) == [
                "https://192.168.1.10:8711/m/v1", "https://10.42.0.1:8711/m/v1",
            ])
    }

    @Test("percent-encoding as the server writes it: %20 is a space, %2B a plus")
    func percentEncoding() throws {
        let invite = try PairingInvite(uri: Self.serverURIs[1])
        #expect(invite.name == "Regia & Co. è+1")
        // A literal "+" stays a plus (RFC 3986), never a space.
        #expect(try PairingInvite(uri: Self.uri(["name": "a+b"])).name == "a+b")
    }

    @Test("IPv6 hosts and another port, in the QR's order")
    func ipv6() throws {
        let invite = try PairingInvite(uri: Self.serverURIs[2])
        #expect(invite.hosts == ["2001:db8::10", "192.168.1.10"])
        #expect(invite.port == 9000)
        #expect(invite.name == "Regia 🥊 Martellago")
        #expect(
            invite.endpoints.map(\.baseURL.absoluteString) == [
                "https://[2001:db8::10]:9000/m/v1", "https://192.168.1.10:9000/m/v1",
            ])
        // IPv6 is normalized to its canonical text.
        let long = try PairingInvite(uri: Self.uri(["host": "2001%3A0DB8%3A0000%3A0000%3A0000%3A0000%3A0000%3A0010"]))
        #expect(long.hosts == ["2001:db8::10"])
    }

    @Test(
        "link-local IPv6 and zones are refused (the server never sends them)",
        arguments: ["fe80%3A%3A1", "fe80%3A%3A1%25en0", "FEBF%3A%3A1", "fe80%3A%3A1%2512", "2001%3Adb8%3A%3A10%25en0"])
    func linkLocal(host: String) {
        #expect(throws: PairingInviteError.invalidHost) { try PairingInvite(uri: Self.uri(["host": host])) }
    }

    @Test("the edge of fe80::/10")
    func linkLocalEdge() throws {
        // fec0:: is outside fe80::/10 (deprecated site-local, but not link-local).
        #expect(try PairingInvite(uri: Self.uri(["host": "fec0%3A%3A1"])).hosts == ["fec0::1"])
        #expect(try PairingInvite(uri: Self.uri(["host": "fe7f%3A%3A1"])).hosts == ["fe7f::1"])
    }

    @Test("a host name is accepted and lower-cased")
    func hostname() throws {
        let invite = try PairingInvite(uri: Self.uri(["host": "Regia-PC.local"]))
        #expect(invite.hosts == ["regia-pc.local"])
        #expect(invite.endpoints.first?.baseURL.absoluteString == "https://regia-pc.local:8711/m/v1")
    }

    @Test("the code never shows when the invite is printed")
    func redaction() throws {
        let invite = try PairingInvite(uri: Self.serverURIs[0])
        for text in allRenderings(of: invite) {
            #expect(!text.contains(Self.code), "\(text)")
        }
    }

    @Test(
        "links that are not a CutManAI pairing",
        arguments: [
            "https://pair?v=1",
            "cutman://unpair?v=1&host=1.2.3.4",
            "http://192.168.1.10:8711/m/v1/health",
            "CUTMAN-ish",
            "",
        ])
    func notAnInvite(uri: String) {
        #expect(throws: PairingInviteError.self) { try PairingInvite(uri: uri) }
    }

    @Test("wrong scheme or target is reported as such")
    func notCutman() {
        #expect(throws: PairingInviteError.notACutmanInvite) {
            try PairingInvite(uri: "https://pair?v=1&host=1.2.3.4")
        }
        #expect(throws: PairingInviteError.notACutmanInvite) {
            try PairingInvite(uri: "cutman://unpair?v=1&host=1.2.3.4")
        }
    }

    @Test("version")
    func version() {
        #expect(throws: PairingInviteError.unsupportedVersion) { try PairingInvite(uri: Self.uri(["v": "2"])) }
        #expect(throws: PairingInviteError.unsupportedVersion) { try PairingInvite(uri: Self.uri(["v": "01"])) }
        #expect(throws: PairingInviteError.missing("v")) { try PairingInvite(uri: Self.uri(["v": nil])) }
        #expect(throws: PairingInviteError.duplicate("v")) { try PairingInvite(uri: Self.uri(extra: "&v=1")) }
    }

    @Test(
        "hosts that are refused",
        arguments: [
            "192.168.1.300", "192.168.01.1", "1.2.3", "1.2.3.4.5", "1.2.3.4%3A80", "regia.local%2Fevil",
            "user%40192.168.1.10", "%5B%3A%3A1%5D", "-bad.host", "bad-.host", "a..b", "a%00b", "a%20b",
            "%C3%A8.local", "2001%3Adb8%3A%3A1%25", "1%3A2%3A3", "", "0x7f.1",
            String(repeating: "a", count: 64) + ".local",
        ])
    func invalidHost(host: String) {
        #expect(throws: PairingInviteError.invalidHost) { try PairingInvite(uri: Self.uri(["host": host])) }
    }

    @Test("host count")
    func hostCount() {
        #expect(throws: PairingInviteError.missing("host")) { try PairingInvite(uri: Self.uri(["host": nil])) }
        let many = (1...9).map { "&host=10.0.0.\($0)" }.joined()
        #expect(throws: PairingInviteError.tooManyHosts) { try PairingInvite(uri: Self.uri(["host": nil], extra: many)) }
        let eight = (1...8).map { "&host=10.0.0.\($0)" }.joined()
        #expect((try? PairingInvite(uri: Self.uri(["host": nil], extra: eight)))?.hosts.count == 8)
    }

    @Test("ports that are refused", arguments: ["0", "65536", "08711", "+8711", "-1", "87%2011", "", "8711.0", "999999"])
    func invalidPort(port: String) {
        #expect(throws: PairingInviteError.invalidPort) { try PairingInvite(uri: Self.uri(["port": port])) }
    }

    @Test("port limits")
    func portLimits() throws {
        #expect(try PairingInvite(uri: Self.uri(["port": "1"])).port == 1)
        #expect(try PairingInvite(uri: Self.uri(["port": "65535"])).port == 65535)
        #expect(throws: PairingInviteError.missing("port")) { try PairingInvite(uri: Self.uri(["port": nil])) }
        #expect(throws: PairingInviteError.duplicate("port")) { try PairingInvite(uri: Self.uri(extra: "&port=8711")) }
    }

    @Test(
        "pins that are refused",
        arguments: [
            String(spki.dropLast()),  // 42 characters
            spki + "A",  // 44 characters
            spki + "%3D",  // padding
            "vQ%2B5y23mUCK66RG90ohhfhcmzIZwW3-MGuMcanmELdU",  // "+" of standard base64
            "vQ-5y23mUCK66RG90ohhfhcmzIZwW3-MGuMcanmELdV",  // stray bits in the last character
            "",
        ])
    func invalidPin(pin: String) {
        #expect(throws: PairingInviteError.invalidPin) { try PairingInvite(uri: Self.uri(["spki": pin])) }
    }

    @Test(
        "codes that are refused",
        arguments: [
            String(code.dropLast()), code + "A", code + "%3D%3D", "not%2Fbase64url%2Fat%2Fall!!",
            "MvTGRHnB3KENZUU3IDGY9x",  // stray bits in the last character
            spki,  // 32 bytes, not 16
        ])
    func invalidCode(code: String) {
        #expect(throws: PairingInviteError.invalidCode) { try PairingInvite(uri: Self.uri(["code": code])) }
    }

    @Test(
        "names that are refused",
        arguments: [
            "", "%20%20", String(repeating: "x", count: 65), "a%0Ab", "a%09b", "a%7Fb",
            "IMG%E2%80%AEVOM",  // U+202E right-to-left override
            "a%E2%81%A6b",  // U+2066
            "a%E2%80%8Fb",  // U+200F
            "a%D8%9Cb",  // U+061C Arabic letter mark (the server's list too)
            "Regia%C2%85", "Regia%C2%9B",  // C1 controls (same cases as the server's test_mobile_qr.py)
        ])
    func invalidName(name: String) {
        #expect(throws: PairingInviteError.invalidName) { try PairingInvite(uri: Self.uri(["name": name])) }
    }

    @Test("name length is counted in Unicode scalars, like the server")
    func nameLength() throws {
        let sixtyFourEmoji = String(repeating: "%F0%9F%A5%8A", count: 64)
        #expect(try PairingInvite(uri: Self.uri(["name": sixtyFourEmoji])).name.unicodeScalars.count == 64)
        #expect(throws: PairingInviteError.invalidName) {
            try PairingInvite(uri: Self.uri(["name": sixtyFourEmoji + "x"]))
        }
    }

    @Test("structure")
    func structure() {
        #expect(throws: PairingInviteError.unknownParameter) { try PairingInvite(uri: Self.uri(extra: "&foo=bar")) }
        #expect(throws: PairingInviteError.malformed) { try PairingInvite(uri: Self.uri(extra: "#frag")) }
        #expect(throws: PairingInviteError.malformed) { try PairingInvite(uri: Self.uri(extra: "&host")) }
        #expect(throws: PairingInviteError.malformed) {
            try PairingInvite(uri: Self.uri().replacingOccurrences(of: "cutman://pair?", with: "cutman://me@pair?"))
        }
        #expect(throws: PairingInviteError.malformed) {
            try PairingInvite(uri: Self.uri().replacingOccurrences(of: "cutman://pair?", with: "cutman://pair:80?"))
        }
        #expect(throws: PairingInviteError.malformed) {
            try PairingInvite(uri: Self.uri().replacingOccurrences(of: "cutman://pair?", with: "cutman://pair/x?"))
        }
        #expect(throws: PairingInviteError.duplicate("spki")) { try PairingInvite(uri: Self.uri(extra: "&spki=\(Self.spki)")) }
        #expect(throws: PairingInviteError.duplicate("code")) { try PairingInvite(uri: Self.uri(extra: "&code=\(Self.code)")) }
        #expect(throws: PairingInviteError.duplicate("name")) { try PairingInvite(uri: Self.uri(extra: "&name=x")) }
        #expect(throws: PairingInviteError.missing("spki")) { try PairingInvite(uri: Self.uri(["spki": nil])) }
        #expect(throws: PairingInviteError.missing("code")) { try PairingInvite(uri: Self.uri(["code": nil])) }
        #expect(throws: PairingInviteError.missing("name")) { try PairingInvite(uri: Self.uri(["name": nil])) }
        #expect(throws: PairingInviteError.tooLong) {
            try PairingInvite(uri: Self.uri(["name": String(repeating: "x", count: 3000)]))
        }
    }

    @Test("endpoints from host and port")
    func endpoints() {
        #expect(MobileEndpoint(host: "10.0.0.1", port: 8711)?.baseURL.absoluteString == "https://10.0.0.1:8711/m/v1")
        #expect(MobileEndpoint(host: "::1", port: 8711)?.baseURL.absoluteString == "https://[::1]:8711/m/v1")
        #expect(MobileEndpoint(host: "10.0.0.1", port: 0) == nil)
        #expect(MobileEndpoint(host: "10.0.0.1/x", port: 8711) == nil)
        #expect(MobileEndpoint(host: "[::1]", port: 8711) == nil)
    }
}
