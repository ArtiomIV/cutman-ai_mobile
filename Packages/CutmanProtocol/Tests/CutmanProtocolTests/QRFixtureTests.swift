import Foundation
import Testing

@testable import CutmanProtocol

/// The QR texts exactly as the server writes them (`fixtures/pairing_qr*.txt`
/// of the contract, PROTOCOL.md § 3): the app reads each one.
@Suite("The server's QR texts (contract fixtures)")
struct QRFixtureTests {
    private func text(_ name: String) throws -> String {
        let url = try TestResources.fixturesDirectory.appendingPathComponent(name)
        let raw = try String(contentsOf: url, encoding: .utf8)
        // The file may end with a newline; the QR itself never does.
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test("every QR fixture of the contract parses")
    func everyFixtureParses() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: TestResources.fixturesDirectory.path)
            .filter { $0.hasPrefix("pairing_qr") && $0.hasSuffix(".txt") }
            .sorted()
        #expect(names == ["pairing_qr.txt", "pairing_qr_hotspot.txt"], "a new one gets its own test: \(names)")
        for name in names {
            #expect(throws: Never.self, "\(name)") { _ = try PairingInvite(uri: try text(name)) }
        }
    }

    @Test("pairing_qr.txt: two addresses, no Wi-Fi keys")
    func lanQR() throws {
        let invite = try PairingInvite(uri: try text("pairing_qr.txt"))
        #expect(invite.hosts == ["192.168.1.10", "192.168.137.1"])
        #expect(invite.port == 8711)
        #expect(invite.spkiPin == "example-spki-pin-00000000000000000000000000")
        #expect(invite.code.revealed == "MvTGRHnB3KENZUU3IDGY9w")
        #expect(invite.name == "Regia CutManAI")
        #expect(invite.network == nil)
        #expect(invite.endpoints.map(\.host) == ["192.168.1.10", "192.168.137.1"])
    }

    @Test("pairing_qr_hotspot.txt: the hotspot's address and its Wi-Fi keys")
    func hotspotQR() throws {
        let invite = try PairingInvite(uri: try text("pairing_qr_hotspot.txt"))
        #expect(invite.hosts == ["192.168.137.1"])
        #expect(invite.name == "Regia CutManAI")
        let network = try #require(invite.network)
        #expect(network.ssid == "Regia CutManAI")
        #expect(network.passphrase.revealed == "esempio-password")
        #expect(!String(describing: invite).contains("esempio-password"), "the password never prints")
    }
}
