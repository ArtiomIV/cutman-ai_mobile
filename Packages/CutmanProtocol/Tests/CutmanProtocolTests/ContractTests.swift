import Foundation
import Testing

@testable import CutmanProtocol

@Suite("Contract copy")
struct ContractCopyTests {
    private static let contractDirectory = TestResources.repositoryRoot.appendingPathComponent("Contract")

    /// Relative paths of every file under `directory`.
    private func files(under directory: URL) throws -> [String: Data] {
        let base = directory.standardizedFileURL.path
        var result: [String: Data] = [:]
        let enumerator = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
        for case let url as URL in enumerator where !url.hasDirectoryPath {
            let path = url.standardizedFileURL.path
            result[String(path.dropFirst(base.count + 1))] = try Data(contentsOf: url)
        }
        return result
    }

    @Test("the test resources are the same files as Contract/")
    func resourcesMatchContract() throws {
        var contract = try files(under: Self.contractDirectory)
        #expect(contract.removeValue(forKey: "SOURCE") != nil, "Contract/SOURCE is missing")
        let resources = try files(under: TestResources.contract)
        let onlyInContract = Set(contract.keys).subtracting(resources.keys).sorted()
        let onlyInResources = Set(resources.keys).subtracting(contract.keys).sorted()
        #expect(onlyInContract.isEmpty, "only in Contract/: \(onlyInContract): run scripts/sync-contract.sh")
        #expect(onlyInResources.isEmpty, "only in the test resources: \(onlyInResources): run scripts/sync-contract.sh")
        for (name, data) in contract {
            #expect(resources[name] == data, "\(name) differs: run scripts/sync-contract.sh")
        }
    }

    @Test("Contract/SOURCE is a server commit")
    func sourceIsACommit() throws {
        let text = try String(
            contentsOf: Self.contractDirectory.appendingPathComponent("SOURCE"), encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(text.count == 40)
        #expect(text.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }

    @Test("the contract is protocol version 1")
    func protocolVersion() throws {
        let paths = try #require(try TestResources.openAPI()["paths"] as? [String: Any])
        #expect(paths.keys.allSatisfy { $0.hasPrefix(ProtocolVersion.basePath + "/") })
        #expect(try TestResources.protocolText().hasPrefix("# CutManAI Mobile protocol, version 1"))
    }
}

@Suite("Routes against openapi.json")
struct RouteContractTests {
    private func operations() throws -> [String: [String: Any]] {
        let paths = try #require(try TestResources.openAPI()["paths"] as? [String: [String: Any]])
        var result: [String: [String: Any]] = [:]
        for (path, methods) in paths {
            for (method, operation) in methods {
                result["\(method.uppercased()) \(path)"] = try #require(operation as? [String: Any])
            }
        }
        return result
    }

    @Test("MobileRoute lists exactly the contract's operations")
    func sameOperations() throws {
        let ours = Set(MobileRoute.allCases.map { "\($0.method) \(ProtocolVersion.basePath)\($0.pathTemplate)" })
        #expect(ours == Set(try operations().keys))
    }

    @Test("authentication of every route is the contract's", arguments: MobileRoute.allCases)
    func authentication(route: MobileRoute) throws {
        let operation = try #require(try operations()["\(route.method) \(ProtocolVersion.basePath)\(route.pathTemplate)"])
        let schemes = Set((operation["security"] as? [[String: Any]] ?? []).flatMap(\.keys))
        switch route.auth {
        case .none: #expect(schemes.isEmpty)
        case .session: #expect(schemes == ["SessionToken"])
        case .uploadOrSession: #expect(schemes == ["SessionToken", "UploadToken"])
        }
    }
}

@Suite("Error codes")
struct APIErrorCodeTests {
    /// `| 401 | `session_expired` | … |` rows of PROTOCOL.md § 9.
    private func documentedCodes() throws -> [(status: Int, code: String)] {
        let text = try TestResources.protocolText()
        let section = try #require(text.range(of: "## 9. Errors"))
        let end = text.range(of: "\n## ", range: section.upperBound..<text.endIndex)?.lowerBound ?? text.endIndex
        var rows: [(status: Int, code: String)] = []
        for line in text[section.upperBound..<end].split(separator: "\n") {
            let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 3, let status = Int(cells[0]), cells[1].hasPrefix("`") else { continue }
            rows.append((status, cells[1].trimmingCharacters(in: CharacterSet(charactersIn: "`"))))
        }
        return rows
    }

    @Test("the known codes are exactly PROTOCOL.md § 9, with their statuses")
    func knownCodesMatchProtocol() throws {
        let documented = try documentedCodes()
        #expect(documented.count == 25)
        #expect(documented.map(\.code) == APIErrorCode.known.map(\.raw))
        #expect(documented.map(\.status) == APIErrorCode.known.map(\.httpStatus))
    }

    @Test("raw values round-trip, unknown codes are kept as they are")
    func rawValues() {
        for entry in APIErrorCode.known {
            #expect(APIErrorCode(rawValue: entry.raw) == entry.code)
            #expect(entry.code.rawValue == entry.raw)
            #expect(entry.code.isKnown)
            #expect(entry.code.documentedHTTPStatus == entry.httpStatus)
        }
        let unknown = APIErrorCode(rawValue: "added_later")
        #expect(unknown == .unknown("added_later"))
        #expect(!unknown.isKnown)
        #expect(unknown.rawValue == "added_later")
        #expect(unknown.documentedHTTPStatus == nil)
        #expect(Set(APIErrorCode.known.map(\.raw)).count == APIErrorCode.known.count)
    }

    @Test("an unknown code decodes and is handled by its HTTP status")
    func unknownCodeDecodes() throws {
        let body = try ProtocolJSON.makeDecoder().decode(
            APIErrorBody.self, from: Data(#"{"code":"teapot","message":"Sono una teiera."}"#.utf8))
        #expect(body.code == .unknown("teapot"))
        #expect(APIError(httpStatus: 503, code: body.code, message: body.message).statusClass == .serverError)
        #expect(APIError(httpStatus: 418, code: body.code, message: body.message).statusClass == .clientError)
        #expect(APIError(httpStatus: 401, code: body.code, message: body.message).statusClass == .unauthorized)
        #expect(APIError(httpStatus: 409, code: body.code, message: body.message).statusClass == .conflict)
    }

    @Test("a body that is not the error shape gets the generic Italian message")
    func fallback() {
        let html = APIError.from(httpStatus: 502, body: Data("<html>Bad Gateway</html>".utf8))
        #expect(html.code == .unknown(""))
        #expect(!html.bodyWasErrorShape)
        #expect(html.message == "La regia ha un problema (errore 502): riprova tra poco.")
        #expect(html.statusClass == .serverError)

        let empty = APIError.from(httpStatus: 400, body: Data())
        #expect(!empty.bodyWasErrorShape)
        #expect(empty.message.contains("errore 400"))

        let wrongShape = APIError.from(httpStatus: 422, body: Data(#"{"detail":[{"msg":"x"}]}"#.utf8))
        #expect(!wrongShape.bodyWasErrorShape)
    }
}
