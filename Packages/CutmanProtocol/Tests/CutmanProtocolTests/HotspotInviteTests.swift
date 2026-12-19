import Foundation
import Testing

@testable import CutmanProtocol

/// The QR of «Hotspot regia» (PROTOCOL.md § 3, contract v1.2): `wifi_ssid`
/// and `wifi_pass`; unusable or repeated ones are ignored, never a reason to
/// refuse the QR (the LAN path must always work).
@Suite("Pairing QR with the regia's hotspot")
struct HotspotInviteTests {
    typealias T = PairingInviteTests

    /// As the server writes it (`mobile/fixtures/pairing_qr_hotspot.txt`,
    /// contract v1.2): only the hotspot's address, the keys after `name`.
    static func hotspotURI(ssid: String = "Regia%20CutManAI", pass: String = "esempio-password") -> String {
        "cutman://pair?v=1&host=192.168.137.1&port=8711&spki=\(T.spki)&code=\(T.code)&name=Regia%20CutManAI"
            + "&wifi_ssid=\(ssid)&wifi_pass=\(pass)"
    }

    @Test("the documented hotspot QR")
    func documented() throws {
        let invite = try PairingInvite(uri: Self.hotspotURI())
        #expect(invite.hosts == ["192.168.137.1"])
        let network = try #require(invite.network)
        #expect(network.ssid == "Regia CutManAI")
        #expect(network.passphrase.revealed == "esempio-password")
    }

    @Test("a QR without the keys parses as before: no network")
    func withoutNetwork() throws {
        for uri in T.serverURIs {
            #expect(try PairingInvite(uri: uri).network == nil)
        }
    }

    @Test("the password never shows when the invite or the network is printed")
    func redaction() throws {
        let invite = try PairingInvite(uri: Self.hotspotURI(pass: "segretissima-42"))
        let network = try #require(invite.network)
        for text in [
            String(describing: invite), String(reflecting: invite), String(describing: network),
            String(reflecting: network), "\(invite)", "\(network)",
        ] {
            #expect(!text.contains("segretissima"), "\(text)")
        }
        var dumped = ""
        dump(network, to: &dumped)
        dump(invite, to: &dumped)
        #expect(!dumped.contains("segretissima"))
        #expect(String(describing: network).contains("Regia CutManAI"), "the network's name may show")
    }

    @Test("one key without the other: the QR pairs, with no hotspot")
    func bothOrNeither() throws {
        let alone = try PairingInvite(uri: T.uri(["wifi_ssid": "Regia"]))
        #expect(alone.network == nil)
        #expect(alone.hosts == (try PairingInvite(uri: T.uri([:]))).hosts, "the LAN part is untouched")
        #expect(try PairingInvite(uri: T.uri(["wifi_pass": "esempio-password"])).network == nil)
    }

    @Test("a Wi-Fi key twice: the QR pairs, both Wi-Fi keys ignored (§ 3)")
    func atMostOnce() throws {
        for uri in [
            Self.hotspotURI() + "&wifi_ssid=Altra", Self.hotspotURI() + "&wifi_pass=esempio-password",
            Self.hotspotURI() + "&wifi_ssid=Regia%20CutManAI",
        ] {
            let invite = try PairingInvite(uri: uri)
            #expect(invite.network == nil)
            #expect(invite.hosts == ["192.168.137.1"], "the rest of the QR stays valid")
        }
    }

    @Test("other unknown keys are still refused")
    func unknownStillRefused() {
        #expect(throws: PairingInviteError.unknownParameter) {
            try PairingInvite(uri: Self.hotspotURI() + "&wifi_security=wpa3")
        }
        #expect(throws: PairingInviteError.unknownParameter) {
            try PairingInvite(uri: T.uri(["wifi": "x"]))
        }
    }

    @Test(
        "network names that are accepted",
        arguments: [
            "a", "Regia%20CutManAI", String(repeating: "x", count: 32), "Regia%20%F0%9F%A5%8A",  // 9 bytes, emoji
            String(repeating: "%C3%A8", count: 16),  // è × 16 = 32 bytes
        ])
    func validSSID(ssid: String) throws {
        #expect(try PairingInvite(uri: Self.hotspotURI(ssid: ssid)).network != nil)
    }

    @Test(
        "network names the phone cannot use: the QR pairs, the hotspot is ignored",
        arguments: [
            "", String(repeating: "x", count: 33), String(repeating: "%C3%A8", count: 16) + "x",  // 33 bytes
            "Regia%0A", "Regia%00", "%7F", "Regia%E2%80%AE",  // newline, NUL, DEL, bidi override
            "Regia%D8%9C",  // U+061C Arabic letter mark
        ])
    func invalidSSID(ssid: String) throws {
        let invite = try PairingInvite(uri: Self.hotspotURI(ssid: ssid))
        #expect(invite.network == nil)
        #expect(invite.hosts == ["192.168.137.1"] && invite.name == "Regia CutManAI")
    }

    @Test(
        "passwords that are accepted",
        arguments: [
            "12345678", String(repeating: "a", count: 63), "con%20spazi%20e%20%26", "~!%40%23%24%25%5E*()%2B%3D",
            String(repeating: "0123456789abcdef", count: 4), String(repeating: "ABCDEF01", count: 8),
        ])
    func validPassphrase(pass: String) throws {
        #expect(try PairingInvite(uri: Self.hotspotURI(pass: pass)).network != nil)
    }

    @Test(
        "passwords the phone cannot use: the QR pairs, the hotspot is ignored",
        arguments: [
            "", "1234567", String(repeating: "g", count: 64),  // 64 but not hex
            String(repeating: "0", count: 65), "password%0A", "password%C3%A8", "tab%09tab12",
        ])
    func invalidPassphrase(pass: String) throws {
        #expect(try PairingInvite(uri: Self.hotspotURI(pass: pass)).network == nil)
    }

    @Test("exactly 64 hex digits is a raw key, 63 printable characters a passphrase")
    func hexEdge() {
        #expect(HotspotNetwork.isValidPassphrase(String(repeating: "f", count: 64)))
        #expect(!HotspotNetwork.isValidPassphrase(String(repeating: "g", count: 64)))
        #expect(HotspotNetwork.isValidPassphrase(String(repeating: "g", count: 63)))
    }

    @Test("a plus stays a plus, as the server encodes a space as %20")
    func plus() throws {
        let network = try #require(try PairingInvite(uri: Self.hotspotURI(pass: "uno+due+tre")).network)
        #expect(network.passphrase.revealed == "uno+due+tre")
    }
}
