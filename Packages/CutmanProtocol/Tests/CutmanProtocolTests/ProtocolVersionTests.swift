import Testing

@testable import CutmanProtocol

@Suite("ProtocolVersion")
struct ProtocolVersionTests {
    @Test("current version is 1")
    func currentIsOne() {
        #expect(ProtocolVersion.current == 1)
    }

    @Test("base path follows the version")
    func basePath() {
        #expect(ProtocolVersion.basePath == "/m/v1")
        #expect(ProtocolVersion.basePath.hasPrefix("/"))
        #expect(!ProtocolVersion.basePath.hasSuffix("/"))
    }

    @Test("only the same version is compatible", arguments: [0, 2, -1, 100])
    func otherVersionsAreIncompatible(version: Int) {
        #expect(!ProtocolVersion.isCompatible(serverVersion: version))
    }

    @Test("the current version is compatible")
    func currentIsCompatible() {
        #expect(ProtocolVersion.isCompatible(serverVersion: ProtocolVersion.current))
    }
}
