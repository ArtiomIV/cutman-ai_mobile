import CryptoKit
import CutmanProtocol
import Foundation
import Security
import Testing

/// The real Keychain, on the simulator, inside the app (macOS `swift test`
/// cannot rely on the login keychain). Each test uses its own service name
/// and removes what it wrote.
@Suite("Keychain secret store", .serialized)
struct KeychainSecretStoreTests {
    private func makeStore() -> KeychainSecretStore {
        KeychainSecretStore(service: "com.artiomivanov.cutmanai.tests.\(UUID().uuidString)")
    }

    @Test("set, read, overwrite and delete")
    func roundTrip() throws {
        let store = makeStore()
        defer { try? store.delete("token") }
        #expect(try store.data(for: "token") == nil)

        try store.set(Data("first".utf8), for: "token")
        #expect(try store.data(for: "token") == Data("first".utf8))

        try store.set("second", for: "token")
        #expect(try store.string(for: "token") == "second")

        try store.delete("token")
        #expect(try store.data(for: "token") == nil)
        // Deleting what is not there is not an error.
        try store.delete("token")
    }

    @Test("items are readable after the first unlock, on this device only")
    func accessibility() throws {
        let store = makeStore()
        defer { try? store.delete("session") }
        try store.set("value", for: "session")
        #expect(try store.accessibility(of: "session") == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
        // An overwrite keeps the same class.
        try store.set("other", for: "session")
        #expect(try store.accessibility(of: "session") == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
    }

    @Test("keys and services are separate")
    func separation() throws {
        let first = makeStore()
        let second = makeStore()
        defer {
            try? first.delete("a")
            try? first.delete("b")
            try? second.delete("a")
        }
        try first.set("1", for: "a")
        try first.set("2", for: "b")
        try second.set("3", for: "a")
        #expect(try first.string(for: "a") == "1")
        #expect(try first.string(for: "b") == "2")
        #expect(try second.string(for: "a") == "3")
    }

    @Test("keys by prefix: only this service's accounts, never values")
    func keysWithPrefix() throws {
        let store = makeStore()
        let other = makeStore()
        defer {
            for key in ["upload-token.b", "upload-token.a", "session"] { try? store.delete(key) }
            try? other.delete("upload-token.c")
        }
        #expect(try store.keys(withPrefix: "upload-token.").isEmpty)
        try store.set("1", for: "upload-token.b")
        try store.set("2", for: "upload-token.a")
        try store.set("3", for: "session")
        try other.set("4", for: "upload-token.c")
        #expect(try store.keys(withPrefix: "upload-token.") == ["upload-token.a", "upload-token.b"])
        #expect(try store.keys(withPrefix: "") == ["session", "upload-token.a", "upload-token.b"])
        try store.delete("upload-token.a")
        #expect(try store.keys(withPrefix: "upload-token.") == ["upload-token.b"])
    }

    @Test("the device key is created once and found again in the Keychain")
    func deviceKey() throws {
        let store = makeStore()
        defer { try? DeviceKeyStore.delete(from: store) }
        let key = try DeviceKeyStore.loadOrCreate(in: store)
        let again = try DeviceKeyStore.loadOrCreate(in: store)
        #expect(again.publicKeyDER == key.publicKeyDER)
        #expect(key.publicKeyDER.count == 91)
        // The simulator has a Secure Enclave when its Mac has one (T2 or
        // Apple silicon): then the key must live there.
        #expect((key is SecureEnclaveDeviceKey) == SecureEnclave.isAvailable)

        let message = Data("cutman-mobile-session-v1\n".utf8) + Data(repeating: 5, count: 32)
            + Data("nZD7qyLolFzSogA0227i5w".utf8)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: try again.sign(message))
        #expect(try P256.Signing.PublicKey(derRepresentation: key.publicKeyDER).isValidSignature(signature, for: message))
    }
}
