import CutmanProtocol
import Foundation
import Testing

@Suite("In-memory secret store")
struct InMemorySecretStoreTests {
    @Test("keys by prefix, sorted, never values")
    func keysWithPrefix() throws {
        let store = InMemorySecretStore()
        #expect(try store.keys(withPrefix: "upload-token.").isEmpty)
        try store.set("1", for: "upload-token.b")
        try store.set("2", for: "upload-token.a")
        try store.set("3", for: "session")
        #expect(try store.keys(withPrefix: "upload-token.") == ["upload-token.a", "upload-token.b"])
        try store.delete("upload-token.b")
        #expect(try store.keys(withPrefix: "upload-token.") == ["upload-token.a"])
    }
}
