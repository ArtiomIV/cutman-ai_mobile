import Foundation
import Testing

/// Files of the test bundle (`Resources/`, copied whole by SwiftPM).
enum TestResources {
    static var root: URL {
        get throws {
            try #require(Bundle.module.url(forResource: "Resources", withExtension: nil))
        }
    }

    static var contract: URL {
        get throws { try root.appendingPathComponent("Contract") }
    }

    static var fixturesDirectory: URL {
        get throws { try contract.appendingPathComponent("fixtures") }
    }

    /// The names (`challenge.json`, …) of every fixture of the contract copy.
    static func fixtureNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: fixturesDirectory.path)
            .filter { $0.hasSuffix(".json") }
            .sorted()
    }

    static func fixture(_ name: String) throws -> Data {
        let file = name.hasSuffix(".json") ? name : name + ".json"
        return try Data(contentsOf: fixturesDirectory.appendingPathComponent(file))
    }

    static func fixtureObject(_ name: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: fixture(name)) as? [String: Any])
    }

    static func openAPI() throws -> [String: Any] {
        let data = try Data(contentsOf: contract.appendingPathComponent("openapi.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func protocolText() throws -> String {
        try String(contentsOf: contract.appendingPathComponent("PROTOCOL.md"), encoding: .utf8)
    }

    static func pinning(_ name: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("Pinning").appendingPathComponent(name))
    }

    /// The repository root, from this source file's path (only meaningful
    /// for `swift test` run inside a checkout).
    static let repositoryRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // Support
        .deletingLastPathComponent()  // CutmanProtocolTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // CutmanProtocol
        .deletingLastPathComponent()  // Packages
        .deletingLastPathComponent()  // repository root
}

/// JSON equality by meaning (key order, spacing, `\/` do not matter; a
/// missing key is NOT the same as `null`).
func jsonEqual(_ a: Data, _ b: Data) throws -> Bool {
    let x = try JSONSerialization.jsonObject(with: a, options: [.fragmentsAllowed]) as AnyObject
    let y = try JSONSerialization.jsonObject(with: b, options: [.fragmentsAllowed]) as AnyObject
    return x.isEqual(y)
}

/// Every way of printing a value, to check that a secret never shows.
func allRenderings(of value: Any) -> [String] {
    var dumped = ""
    dump(value, to: &dumped)
    return [String(describing: value), String(reflecting: value), "\(value)", dumped]
}
